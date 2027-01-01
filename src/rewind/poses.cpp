// Clean-room implementation of skeleton pose capture, per-part LOD remap, wheel/post-pass
// override, and shadow-skeleton cloth frame synchronization (build 1794606036).
#include "poses.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <unordered_map>
#include <vector>

#include "game_mem.h"
#include "vicehook_abi.h"

namespace rw::poses {
namespace {

// ---- Build 1794606036 RVAs ----
constexpr uintptr_t kEntityOf = 0x4372D0;
constexpr uintptr_t kSkeletonOf = 0x4E258A0;
constexpr uintptr_t kPass = 0x4DA5740;
constexpr uintptr_t kPostPass = 0x4EECDC0;
constexpr uintptr_t kWheels = 0x4E2A0D0;
constexpr uintptr_t kPoseJob = 0x48AB3F0;
constexpr uintptr_t kCopyJob = 0x48ADB00;
constexpr uintptr_t kClothJob = 0x48B0590;

// ---- Skeleton & job layout offsets ----
constexpr size_t kSkelHeadSize = 0x1E0;
constexpr size_t kSkelPartsOff = 0x14;
constexpr size_t kSkelPartArrOff = 0x18;
constexpr size_t kSkelWornParentsOff = 0x198;
constexpr size_t kSkelOwnBonesOff = 0x1D0;
constexpr size_t kSkelCountOff = 0x1D8;
constexpr size_t kPartParentsOff = 0x40;
constexpr size_t kPartBonesOff = 0x6C;
constexpr size_t kRowBytes = 48;
constexpr size_t kRowFloats = kRowBytes / sizeof(float);

constexpr size_t kPoseJobFrameOff = 0x28;
constexpr size_t kPoseJobSkelOff = 0x30;
constexpr size_t kPoseJobPlacesOff = 0x38;
constexpr size_t kPoseJobOwnerOff = 0x40;

constexpr size_t kCopyJobToOff = 0x28;
constexpr size_t kCopyJobFromOff = 0x30;
constexpr size_t kCopyJobPlainOff = 0x40;
constexpr size_t kCopyJobBytesOff = 0x50;
constexpr size_t kCopyJobOwnerOff = 0x58;

constexpr size_t kClothJobFrameOff = 0x28;
constexpr size_t kClothJobLayoutOff = 0x30;
constexpr size_t kClothJobStepOff = 0x48;
constexpr size_t kClothJobOwnerOff = 0x58;
constexpr size_t kLayoutBytesOff = 0x34;

constexpr int kMaxBones = 1024;
constexpr int kMaxParts = 47;
constexpr uint16_t kNoBone = 0xFFFFu;
constexpr float kScalePack = 4096.0f;
constexpr float kLongestClothStep = 1.0f / 30.0f;

// ---- Prologue byte signatures ----
constexpr uint8_t kSigEntityOf[13] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38};
constexpr uint8_t kSigSkeletonOf[9] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x89, 0xCE, 0xE8};
constexpr uint8_t kSigPass[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kSigPostPass[12] = {
    0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x78, 0xC5, 0xF8, 0x29};
constexpr uint8_t kSigWheels[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0xB8, 0xA0};
constexpr uint8_t kSigPoseJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x30, 0x48};
constexpr uint8_t kSigCopyJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kSigClothJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};

using EntityOfFn = uint8_t* (*)(const Entity*);
using SkeletonOfFn = uint8_t* (*)(void*);
using PassFn = void (*)(uint8_t*, void*, void*);
using PostPassFn = void (*)(void*, float, void*);
using WheelsFn = void (*)(uint8_t*);
using JobFn = uint8_t (*)(uint8_t*);

// Shadow skeleton holding the posed state so clothes/hair never read an overwritten animation skeleton.
struct ShadowSkel {
    alignas(8) uint8_t head[kSkelHeadSize]{};
    std::vector<float> memory;
    INIT_ONCE once = INIT_ONCE_STATIC_INIT;
    uint8_t* srcSkeleton = nullptr;
    const Pose* srcPose = nullptr;
    bool ok = false;
};

struct Held {
    std::shared_ptr<const Pose> pose;
    float weight = 0.0f;
    bool ped = false;
    std::shared_ptr<ShadowSkel> worn;
};

struct FrameOwner {
    uint8_t* skeleton = nullptr;
    const uint16_t* places = nullptr;
    void* frame = nullptr;
    uint32_t bytes = 0;
};

struct DriftReport {
    int frames = 0;
    int compared = 0;
    int off = 0;
    int worstBone = 0;
    float worst = 0.0f;
    Bone want;
    Bone got;
    int bad[kMaxBones]{};
};

using Table = std::unordered_map<const uint8_t*, Held>;

std::atomic<uintptr_t> g_gameBase{0};
mem::Hook g_passHook{};
mem::Hook g_postPassHook{};
mem::Hook g_wheelsHook{};
mem::Hook g_poseJobHook{};
mem::Hook g_copyJobHook{};
mem::Hook g_clothJobHook{};

mem::SrwLock g_lock;
Table g_next;
Table g_shown;
std::atomic<bool> g_enabled{true};
std::atomic<bool> g_any{false};

mem::CritSec g_ownersLock;
std::unordered_map<const void*, FrameOwner> g_owners;

mem::CritSec g_cacheLock;
std::unordered_map<uint64_t, std::shared_ptr<const std::vector<uint16_t>>> g_boneIdCache;
std::unordered_map<uint64_t, std::shared_ptr<const std::vector<PartRef>>> g_partCache;

std::atomic<float> g_clothSpeed{1.0f};
std::atomic<float> g_clothGot{0.0f};
std::atomic<float> g_clothGave{0.0f};
std::atomic<int> g_clothJobs{0};
std::atomic<int> g_clothSources{0};
std::atomic<int> g_clothSame{0};
std::atomic<int> g_clothCopies{0};
std::atomic<int> g_clothOther{0};
std::atomic<int> g_clothBytes{0};
std::atomic<int> g_bodyBytes{0};
std::atomic<int> g_clothWrong{0};
std::atomic<int> g_clothMost{0};

std::atomic<int> g_passes{0};
std::atomic<int> g_applied{0};
std::atomic<int> g_remapped{0};
std::atomic<int> g_other{0};
std::atomic<int> g_wheeled{0};
std::atomic<int> g_followed{0};
std::atomic<int> g_framed{0};
std::atomic<int> g_copied{0};

DriftReport g_drift{};
thread_local uint8_t* t_lastSkeleton = nullptr;

template <typename T>
inline T loadPod(const void* ptr) noexcept {
    T val{};
    std::memcpy(&val, ptr, sizeof(T));
    return val;
}

template <typename T>
inline void storePod(void* ptr, const T& val) noexcept {
    std::memcpy(ptr, &val, sizeof(T));
}

inline float* localsOf(const uint8_t* skeleton) noexcept {
    return loadPod<float*>(skeleton);
}

inline float* objectRowsOf(const uint8_t* skeleton, int count) noexcept {
    return localsOf(skeleton) + static_cast<size_t>(count + 1) * kRowFloats;
}

inline const uint16_t* boneMapOf(const uint8_t* skeleton, int count) noexcept {
    return reinterpret_cast<const uint16_t*>(
        reinterpret_cast<const uint8_t*>(localsOf(skeleton)) + static_cast<size_t>(2 * count + 1) * kRowBytes);
}

inline int16_t packQuat(float v) noexcept {
    return static_cast<int16_t>(std::lround(std::clamp(v, -1.0f, 1.0f) * 32767.0f));
}

inline int16_t packScale(float v) noexcept {
    return static_cast<int16_t>(std::lround(std::clamp(v, -7.9f, 7.9f) * kScalePack));
}

inline bool validRow(const float* row) noexcept {
    for (int k = 0; k < 11; ++k) {
        if (k != 7 && !std::isfinite(row[k])) return false;
    }
    const float q2 = row[0] * row[0] + row[1] * row[1] + row[2] * row[2] + row[3] * row[3];
    if (q2 < 0.25f || q2 > 2.0f) return false;
    if (std::fabs(row[4]) > 100.0f || std::fabs(row[5]) > 100.0f || std::fabs(row[6]) > 100.0f) {
        return false;
    }
    return true;
}

int readPartsUnsafe(const uint8_t* skeleton, PartRef* outParts, int* outPartCount, uint32_t* outPartsHash) noexcept {
    const int parts = loadPod<int>(skeleton + kSkelPartsOff);
    int totalBones = 0;
    int written = 0;
    uint32_t h = (2166136261u ^ static_cast<uint32_t>(parts)) * 16777619u;
    for (int i = 0; i < parts && i < kMaxParts; ++i) {
        const uint8_t* part = loadPod<const uint8_t*>(skeleton + kSkelPartArrOff + static_cast<size_t>(i) * 8u);
        if (part == nullptr) continue;
        const uint16_t n = loadPod<uint16_t>(part + kPartBonesOff);
        const uintptr_t p = reinterpret_cast<uintptr_t>(part);
        h = (h ^ static_cast<uint32_t>(p) ^ static_cast<uint32_t>(p >> 32)) * 16777619u;
        h = (h ^ n) * 16777619u;
        if (outParts != nullptr && totalBones <= 4096 && written < kMaxParts) {
            outParts[written++] = PartRef{p, static_cast<uint16_t>(totalBones), n};
        }
        totalBones += n;
    }
    if (outPartCount != nullptr) *outPartCount = written;
    *outPartsHash = h;
    return std::min(totalBones, 4096);
}

uint32_t layoutHashOf(const uint16_t* map, int bones) noexcept {
    uint32_t h = 2166136261u;
    for (int i = 0; i < bones; ++i) {
        h = (h ^ map[i]) * 16777619u;
    }
    return h;
}

uint8_t* skeletonUnsafe(uintptr_t img, const Entity* e, bool* outPed) noexcept {
    uint8_t* ent = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
    if (outPed != nullptr) {
        *outPed = (ent != nullptr && ent[0x30] == 3);
    }
    return (ent != nullptr) ? reinterpret_cast<SkeletonOfFn>(img + kSkeletonOf)(ent) : nullptr;
}

uint8_t* skeletonGuarded(const Entity& e, bool* outPed = nullptr) noexcept {
    const uintptr_t img = g_gameBase.load(std::memory_order_acquire);
    if (img == 0) return nullptr;
    uint8_t* skel = nullptr;
    bool isPed = false;
    const bool ok = mem::guardedCall([img, &e, &skel, &isPed]() noexcept {
        skel = skeletonUnsafe(img, &e, &isPed);
    });
    if (outPed != nullptr) *outPed = ok && isPed;
    return ok ? skel : nullptr;
}

int copyBonesRaw(const Entity& e, Bone* outObj, Bone* outLoc, uint16_t* rowToBone,
                 PartRef* outParts, int* outPartCount, uint32_t* outLayout, uint32_t* outPartsHash) noexcept {
    const uintptr_t img = g_gameBase.load(std::memory_order_acquire);
    if (img == 0) return 0;
    int result = 0;
    mem::guardedCall([&]() noexcept {
        uint8_t* skel = skeletonUnsafe(img, &e, nullptr);
        if (skel == nullptr) return;
        const int count = loadPod<int>(skel + kSkelCountOff);
        if (count <= 0 || count > kMaxBones || localsOf(skel) == nullptr) return;

        const int bones = readPartsUnsafe(skel, outParts, outPartCount, outPartsHash);
        const uint16_t* map = boneMapOf(skel, count);
        *outLayout = layoutHashOf(map, bones);

        for (int i = 0; i < count; ++i) {
            rowToBone[i] = kNoBone;
        }
        for (int b = 0; b < bones; ++b) {
            const uint16_t r = map[b];
            if (r < static_cast<uint16_t>(count)) {
                rowToBone[r] = static_cast<uint16_t>(b);
            }
        }

        const float* obj = objectRowsOf(skel, count);
        const float* loc = localsOf(skel);
        for (int i = 0; i < count; ++i, obj += kRowFloats, loc += kRowFloats) {
            if (!validRow(obj) || !validRow(loc)) {
                outObj[i] = kUnread;
                outLoc[i] = kUnread;
                continue;
            }
            outObj[i] = Bone{
                {packQuat(obj[0]), packQuat(obj[1]), packQuat(obj[2]), packQuat(obj[3])},
                {obj[4], obj[5], obj[6]},
                {packScale(obj[8]), packScale(obj[9]), packScale(obj[10])}};
            outLoc[i] = Bone{
                {packQuat(loc[0]), packQuat(loc[1]), packQuat(loc[2]), packQuat(loc[3])},
                {loc[4], loc[5], loc[6]},
                {packScale(loc[8]), packScale(loc[9]), packScale(loc[10])}};
        }
        result = count;
    });
    return result;
}

inline Quat quatOfRow(const float* row) noexcept {
    return Quat{row[0], row[1], row[2], row[3]};
}

inline Quat conj(const Quat& q) noexcept {
    return Quat{-q.x, -q.y, -q.z, q.w};
}

inline void transformRow(float* row, const Quat& turn, const Quat& q, float x, float y, float z,
                         const float* origin) noexcept {
    const Quat p = turn * Quat{x, y, z, 0.0f} * conj(turn);
    const Quat t = turn * q;
    row[0] = t.x;
    row[1] = t.y;
    row[2] = t.z;
    row[3] = t.w;
    row[4] = p.x + origin[0];
    row[5] = p.y + origin[1];
    row[6] = p.z + origin[2];
}

inline void blendRow(float* row, const Bone& b, float weight, float qScale) noexcept {
    if (unread(b)) return;
    float dot = 0.0f;
    for (int k = 0; k < 4; ++k) {
        dot += row[k] * static_cast<float>(b.q[k]);
    }
    const float side = (dot < 0.0f) ? -qScale : qScale;
    float lenSq = 0.0f;
    for (int k = 0; k < 4; ++k) {
        row[k] = row[k] * (1.0f - weight) + static_cast<float>(b.q[k]) * side;
        lenSq += row[k] * row[k];
    }
    const float len = std::sqrt(lenSq);
    if (len > 0.0f) {
        for (int k = 0; k < 4; ++k) {
            row[k] /= len;
        }
    }
    for (int k = 0; k < 3; ++k) {
        row[4 + k] += (b.p[k] - row[4 + k]) * weight;
        const float targetScale = static_cast<float>(b.s[k]) / kScalePack;
        row[8 + k] += (targetScale - row[8 + k]) * weight;
    }
}

void leaveBody(float* base, int count, const uint16_t* srcForRow, uint16_t* nearest) noexcept {
    constexpr float kZero[3] = {0.0f, 0.0f, 0.0f};
    for (int r = 0; r < count; ++r) {
        nearest[r] = kNoBone;
        float* row = base + static_cast<size_t>(r) * kRowFloats;
        if (srcForRow[r] != kNoBone || !validRow(row)) continue;

        float bestDistSq = 1e9f;
        for (int n = 0; n < count; ++n) {
            const float* other = base + static_cast<size_t>(n) * kRowFloats;
            if (srcForRow[n] == kNoBone || !validRow(other)) continue;
            const float dx = other[4] - row[4];
            const float dy = other[5] - row[5];
            const float dz = other[6] - row[6];
            const float d2 = dx * dx + dy * dy + dz * dz;
            if (d2 < bestDistSq) {
                bestDistSq = d2;
                nearest[r] = static_cast<uint16_t>(n);
            }
        }
        if (nearest[r] == kNoBone) continue;
        const float* anchor = base + static_cast<size_t>(nearest[r]) * kRowFloats;
        transformRow(row, conj(quatOfRow(anchor)), quatOfRow(row),
                     row[4] - anchor[4], row[5] - anchor[5], row[6] - anchor[6], kZero);
    }
}

int followBody(float* base, int count, const uint16_t* nearest) noexcept {
    int followed = 0;
    for (int r = 0; r < count; ++r) {
        if (nearest[r] == kNoBone) continue;
        float* row = base + static_cast<size_t>(r) * kRowFloats;
        const float* anchor = base + static_cast<size_t>(nearest[r]) * kRowFloats;
        transformRow(row, quatOfRow(anchor), quatOfRow(row), row[4], row[5], row[6], anchor + 4);
        ++followed;
    }
    return followed;
}

bool applyHeldUnsafe(uint8_t* skeleton, const Pose* pose, float weight, bool countStats) noexcept {
    if (skeleton == nullptr || pose == nullptr) return false;
    const int count = loadPod<int>(skeleton + kSkelCountOff);
    if (count <= 0 || count > kMaxBones || localsOf(skeleton) == nullptr) return false;

    PartRef curParts[kMaxParts]{};
    int curPartCount = 0;
    uint32_t curPartsHash = 0;
    const int bones = readPartsUnsafe(skeleton, curParts, &curPartCount, &curPartsHash);
    const uint16_t* map = boneMapOf(skeleton, count);
    const float qScale = weight / 32767.0f;
    float* objBase = objectRowsOf(skeleton, count);
    float* locBase = localsOf(skeleton);
    const bool hasLocals = (pose->locals.size() == pose->bones.size());

    if (count == static_cast<int>(pose->bones.size()) &&
        curPartsHash == pose->partsHash &&
        layoutHashOf(map, bones) == pose->layout) {
        if (countStats) g_applied.fetch_add(1, std::memory_order_relaxed);
        float* row = objBase;
        for (const Bone& b : pose->bones) {
            blendRow(row, b, weight, qScale);
            row += kRowFloats;
        }
        if (hasLocals) {
            float* lrow = locBase;
            for (const Bone& b : pose->locals) {
                blendRow(lrow, b, weight, qScale);
                lrow += kRowFloats;
            }
        }
        return true;
    }

    // Per-part fallback handles LOD changes as well as added/removed props and weapons.
    if (pose->boneIds && pose->parts && pose->boneIds->size() == pose->bones.size()) {
        uint16_t recBoneToRow[4096];
        const auto& recParts = *pose->parts;
        int recTotalBones = 0;
        for (const PartRef& rp : recParts) {
            recTotalBones = std::max<int>(recTotalBones, static_cast<int>(rp.startBone) + rp.boneCount);
        }
        recTotalBones = std::min(recTotalBones, 4096);
        for (int b = 0; b < recTotalBones; ++b) {
            recBoneToRow[b] = kNoBone;
        }
        const auto& ids = *pose->boneIds;
        for (size_t i = 0; i < ids.size(); ++i) {
            if (ids[i] < static_cast<uint16_t>(recTotalBones)) {
                recBoneToRow[ids[i]] = static_cast<uint16_t>(i);
            }
        }

        uint16_t srcForRow[kMaxBones];
        for (int r = 0; r < count; ++r) {
            srcForRow[r] = kNoBone;
        }
        int rowsMatched = 0;
        for (int cp = 0; cp < curPartCount; ++cp) {
            const PartRef& cur = curParts[cp];
            const PartRef* rec = nullptr;
            for (const PartRef& rp : recParts) {
                if (rp.ptr == cur.ptr && rp.boneCount == cur.boneCount) {
                    rec = &rp;
                    break;
                }
            }
            if (rec == nullptr) continue;
            for (int lb = 0; lb < cur.boneCount; ++lb) {
                const int curBid = static_cast<int>(cur.startBone) + lb;
                if (curBid >= bones) break;
                const uint16_t curRow = map[curBid];
                if (curRow >= static_cast<uint16_t>(count)) continue;
                const int recBid = static_cast<int>(rec->startBone) + lb;
                const uint16_t recRow = (recBid < recTotalBones) ? recBoneToRow[recBid] : kNoBone;
                if (recRow == kNoBone || srcForRow[curRow] != kNoBone) continue;
                srcForRow[curRow] = recRow;
                ++rowsMatched;
            }
        }

        if (rowsMatched > 0) {
            uint16_t nearest[kMaxBones];
            leaveBody(objBase, count, srcForRow, nearest);
            for (int r = 0; r < count; ++r) {
                const uint16_t src = srcForRow[r];
                if (src == kNoBone) continue;
                blendRow(objBase + static_cast<size_t>(r) * kRowFloats, pose->bones[src], weight, qScale);
                if (hasLocals) {
                    blendRow(locBase + static_cast<size_t>(r) * kRowFloats, pose->locals[src], weight, qScale);
                }
            }
            const int followed = followBody(objBase, count, nearest);
            if (countStats) {
                g_applied.fetch_add(1, std::memory_order_relaxed);
                g_remapped.fetch_add(1, std::memory_order_relaxed);
                g_followed.fetch_add(followed, std::memory_order_relaxed);
            }
            return true;
        }
    }

    if (countStats) g_other.fetch_add(1, std::memory_order_relaxed);
    return false;
}

int totalBonesOfUnsafe(const uint8_t* skeleton) noexcept {
    const int parts = loadPod<int>(skeleton + kSkelPartsOff);
    int bones = 0;
    for (int i = 0; i < parts && i < kMaxParts; ++i) {
        const uint8_t* part = loadPod<const uint8_t*>(skeleton + kSkelPartArrOff + static_cast<size_t>(i) * 8u);
        if (part != nullptr) {
            bones += loadPod<uint16_t>(part + kPartBonesOff);
        }
    }
    return bones;
}

int parentOfUnsafe(const uint8_t* skeleton, int boneId) noexcept {
    const int own = loadPod<int>(skeleton + kSkelOwnBonesOff);
    const int16_t* list = nullptr;
    if (boneId < own) {
        const uint8_t* part0 = loadPod<const uint8_t*>(skeleton + kSkelPartArrOff);
        if (part0 == nullptr) return -2;
        list = loadPod<const int16_t*>(part0 + kPartParentsOff);
        return (list != nullptr) ? list[boneId] : -2;
    }
    list = loadPod<const int16_t*>(skeleton + kSkelWornParentsOff);
    return (list != nullptr) ? list[boneId - own] : -2;
}

void workOutLocalsUnsafe(uint8_t* skeleton) noexcept {
    const int count = loadPod<int>(skeleton + kSkelCountOff);
    if (count <= 0 || count > kMaxBones) return;
    const int bones = totalBonesOfUnsafe(skeleton);
    const uint16_t* map = boneMapOf(skeleton, count);
    float* objBase = objectRowsOf(skeleton, count);
    float* locBase = localsOf(skeleton);

    for (int b = 0; b < bones; ++b) {
        if (map[b] >= static_cast<uint16_t>(count)) continue;
        const int parent = parentOfUnsafe(skeleton, b);
        if (parent < -1 || parent >= bones) continue;
        if (parent >= 0 && map[parent] >= static_cast<uint16_t>(count)) continue;

        const float* p = (parent < 0)
                             ? (objBase - kRowFloats)
                             : (objBase + static_cast<size_t>(map[parent]) * kRowFloats);
        const float* o = objBase + static_cast<size_t>(map[b]) * kRowFloats;
        if (!validRow(p) || !validRow(o)) continue;
        if (std::fabs(p[8]) < 0.01f || std::fabs(p[9]) < 0.01f || std::fabs(p[10]) < 0.01f) continue;

        const Quat undo = conj(quatOfRow(p));
        const Quat relTurn = undo * quatOfRow(o);
        const Quat relPos = undo * Quat{o[4] - p[4], o[5] - p[5], o[6] - p[6], 0.0f} * quatOfRow(p);
        const float turn[4] = {relTurn.x, relTurn.y, relTurn.z, relTurn.w};
        const float place[3] = {relPos.x / p[8], relPos.y / p[9], relPos.z / p[10]};

        float* loc = locBase + static_cast<size_t>(map[b]) * kRowFloats;
        std::memcpy(loc, turn, sizeof(turn));
        std::memcpy(loc + 4, place, sizeof(place));
    }
}

void fillFrameUnsafe(const uint8_t* skeleton, float* frame, const uint16_t* places, uint32_t bytes) noexcept {
    const int count = loadPod<int>(skeleton + kSkelCountOff);
    if (count <= 0 || count > kMaxBones || frame == nullptr || places == nullptr) return;
    const int bones = totalBonesOfUnsafe(skeleton);
    const uint16_t* map = boneMapOf(skeleton, count);
    const float* locBase = localsOf(skeleton);

    const auto writeSlot = [&](uint16_t at, const float* vals, size_t nbytes) noexcept {
        if ((at & 0x8000u) != 0u) return;
        if (static_cast<uint64_t>(at) * 4u + 16u > bytes) return;
        if (loadPod<uint32_t>(frame + at) == 0xFFFFFFFFu) return;
        std::memcpy(frame + at, vals, nbytes);
    };

    for (int b = 0; b < bones; ++b) {
        if (map[b] >= static_cast<uint16_t>(count)) continue;
        const float* l = locBase + static_cast<size_t>(map[b]) * kRowFloats;
        if (!validRow(l)) continue;
        writeSlot(places[b * 6], l + 4, 12u);
        writeSlot(places[b * 6 + 1], l, 16u);
    }
}

void tellClothesRaw(uint8_t* skeleton, float* frame, const uint16_t* places) noexcept {
    mem::guardedCall([skeleton, frame, places]() noexcept {
        workOutLocalsUnsafe(skeleton);
        fillFrameUnsafe(skeleton, frame, places, 0xFFFFFFFFu);
        g_framed.fetch_add(1, std::memory_order_relaxed);
    });
}

size_t skeletonFloatsRaw(const uint8_t* skeleton) noexcept {
    size_t floats = 0;
    mem::guardedCall([skeleton, &floats]() noexcept {
        const int count = loadPod<int>(skeleton + kSkelCountOff);
        const int parts = loadPod<int>(skeleton + kSkelPartsOff);
        if (count <= 0 || count > kMaxBones || parts <= 0 || parts > kMaxParts) return;
        size_t bones = 0;
        for (int i = 0; i < parts; ++i) {
            const uint8_t* part = loadPod<const uint8_t*>(skeleton + kSkelPartArrOff + static_cast<size_t>(i) * 8u);
            if (part == nullptr) return;
            bones += loadPod<uint16_t>(part + kPartBonesOff);
        }
        floats = static_cast<size_t>(2 * count + 1) * kRowFloats + (bones + 1u) / 2u;
    });
    return floats;
}

bool makeShadowRaw(const uint8_t* skeleton, const Pose* pose, uint8_t* head, float* memory, size_t floats) noexcept {
    bool okBuild = false;
    const bool ok = mem::guardedCall([skeleton, pose, head, memory, floats, &okBuild]() noexcept {
        std::memcpy(head, skeleton, kSkelHeadSize);
        const float* srcMem = localsOf(skeleton);
        if (srcMem == nullptr) return;
        std::memcpy(memory, srcMem, floats * sizeof(float));
        storePod<float*>(head, memory);

        const int count = loadPod<int>(head + kSkelCountOff);
        const int parts = loadPod<int>(head + kSkelPartsOff);
        if (count <= 0 || count > kMaxBones || parts <= 0 || parts > kMaxParts) return;
        size_t bones = 0;
        for (int i = 0; i < parts; ++i) {
            const uint8_t* part = loadPod<const uint8_t*>(head + kSkelPartArrOff + static_cast<size_t>(i) * 8u);
            if (part == nullptr) return;
            bones += loadPod<uint16_t>(part + kPartBonesOff);
        }
        const size_t expected = static_cast<size_t>(2 * count + 1) * kRowFloats + (bones + 1u) / 2u;
        if (expected != floats) return;
        if (!applyHeldUnsafe(head, pose, 1.0f, false)) return;
        workOutLocalsUnsafe(head);
        okBuild = true;
    });
    return ok && okBuild;
}

BOOL WINAPI initShadowOnce(PINIT_ONCE, PVOID param, PVOID*) {
    auto* shadow = static_cast<ShadowSkel*>(param);
    const size_t floats = skeletonFloatsRaw(shadow->srcSkeleton);
    if (floats == 0) return TRUE;
    shadow->memory.resize(floats);
    shadow->ok = makeShadowRaw(shadow->srcSkeleton, shadow->srcPose, shadow->head, shadow->memory.data(), floats);
    return TRUE;
}

bool isHeldPed(const uint8_t* skeleton) noexcept {
    mem::SharedLock lock(g_lock);
    const auto it = g_shown.find(skeleton);
    return it != g_shown.end() && it->second.ped && it->second.weight >= 1.0f;
}

std::shared_ptr<ShadowSkel> shadowOf(uint8_t* skeleton) {
    Held held;
    {
        mem::SharedLock lock(g_lock);
        const auto it = g_shown.find(skeleton);
        if (it == g_shown.end() || !it->second.ped || it->second.weight < 1.0f) return nullptr;
        held = it->second;
    }
    if (!held.worn) return nullptr;
    InitOnceExecuteOnce(&held.worn->once, &initShadowOnce, held.worn.get(), nullptr);
    return held.worn->ok ? held.worn : nullptr;
}

void fillFrameGuarded(const uint8_t* skeleton, const uint16_t* places, float* to, uint32_t bytes) noexcept {
    mem::guardedCall([skeleton, places, to, bytes]() noexcept {
        fillFrameUnsafe(skeleton, to, places, bytes);
        g_copied.fetch_add(1, std::memory_order_relaxed);
    });
}

bool tellOwner(const FrameOwner& owner, void* to, uint32_t bytes) {
    const auto shadow = (owner.skeleton != nullptr) ? shadowOf(owner.skeleton) : nullptr;
    if (shadow) {
        fillFrameGuarded(shadow->head, owner.places, static_cast<float*>(to), bytes);
        return true;
    }
    return false;
}

int wrongBonesRaw(const uint8_t* skeleton, const uint16_t* places, const float* frame, uint32_t bytes) noexcept {
    int wrong = 0;
    mem::guardedCall([skeleton, places, frame, bytes, &wrong]() noexcept {
        const int count = loadPod<int>(skeleton + kSkelCountOff);
        if (count <= 0 || count > kMaxBones || places == nullptr || frame == nullptr) return;
        const int bones = totalBonesOfUnsafe(skeleton);
        const uint16_t* map = boneMapOf(skeleton, count);
        const float* locBase = localsOf(skeleton);

        const auto readable = [&](uint16_t at) noexcept {
            return (at & 0x8000u) == 0u &&
                   static_cast<uint64_t>(at) * 4u + 16u <= bytes &&
                   loadPod<uint32_t>(frame + at) != 0xFFFFFFFFu;
        };

        for (int b = 0; b < bones; ++b) {
            if (map[b] >= static_cast<uint16_t>(count)) continue;
            const float* l = locBase + static_cast<size_t>(map[b]) * kRowFloats;
            if (!validRow(l)) continue;
            const uint16_t placeAt = places[b * 6];
            const uint16_t turnAt = places[b * 6 + 1];
            bool off = false;
            if (readable(placeAt)) {
                for (int k = 0; k < 3; ++k) {
                    if (std::fabs(frame[placeAt + k] - l[4 + k]) > 0.01f) off = true;
                }
            }
            if (readable(turnAt)) {
                float dot = 0.0f;
                for (int k = 0; k < 4; ++k) {
                    dot += frame[turnAt + k] * l[k];
                }
                if (std::fabs(dot) < 0.996f) off = true;
            }
            if (off) ++wrong;
        }
    });
    return wrong;
}

void dressCloth(uint8_t* job) {
    void* ownerPtr = nullptr;
    float* frame = nullptr;
    const uint8_t* layout = nullptr;
    uint32_t bytes = 0;
    const bool readOk = mem::guardedCall([job, &ownerPtr, &frame, &layout]() noexcept {
        ownerPtr = loadPod<void*>(job + kClothJobOwnerOff);
        frame = loadPod<float*>(job + kClothJobFrameOff);
        layout = loadPod<const uint8_t*>(job + kClothJobLayoutOff);
    });
    if (!readOk || frame == nullptr || layout == nullptr) return;

    FrameOwner fo{};
    {
        mem::CritGuard lock(g_ownersLock);
        const auto it = g_owners.find(ownerPtr);
        if (it != g_owners.end()) fo = it->second;
    }

    const auto shadow = (fo.skeleton != nullptr) ? shadowOf(fo.skeleton) : nullptr;
    if (!shadow) return;
    if (!mem::guardedCall([layout, &bytes]() noexcept { bytes = loadPod<uint32_t>(layout + kLayoutBytesOff); })) {
        return;
    }

    if (frame != fo.frame && bytes != fo.bytes) {
        g_clothOther.fetch_add(1, std::memory_order_relaxed);
        g_clothBytes.store(static_cast<int>(bytes), std::memory_order_relaxed);
        g_bodyBytes.store(static_cast<int>(fo.bytes), std::memory_order_relaxed);
        return;
    }
    if (frame == fo.frame) {
        g_clothSame.fetch_add(1, std::memory_order_relaxed);
    } else {
        g_clothCopies.fetch_add(1, std::memory_order_relaxed);
    }

    const int wrong = wrongBonesRaw(shadow->head, fo.places, frame, bytes);
    if (wrong > 0) g_clothWrong.fetch_add(1, std::memory_order_relaxed);
    int most = g_clothMost.load(std::memory_order_relaxed);
    while (wrong > most && !g_clothMost.compare_exchange_weak(most, wrong, std::memory_order_relaxed)) {
    }
    fillFrameGuarded(shadow->head, fo.places, frame, bytes);
}

uint8_t* skeletonOfWheelsRaw(uint8_t* wheels) noexcept {
    const uintptr_t img = g_gameBase.load(std::memory_order_acquire);
    if (img == 0 || wheels == nullptr) return nullptr;
    uint8_t* skel = nullptr;
    mem::guardedCall([img, wheels, &skel]() noexcept {
        const uintptr_t raw = loadPod<uintptr_t>(wheels + 8u) & ~uintptr_t(0xFu);
        if (raw != 0) {
            skel = reinterpret_cast<SkeletonOfFn>(img + kSkeletonOf)(reinterpret_cast<void*>(raw));
        }
    });
    return skel;
}

// ---- Hook detours ----

uint8_t onPoseJob(uint8_t* job) {
    if (g_enabled.load(std::memory_order_acquire) && g_any.load(std::memory_order_acquire)) {
        uint8_t* skeleton = nullptr;
        const uint16_t* places = nullptr;
        void* frame = nullptr;
        void* ownerPtr = nullptr;
        if (mem::guardedCall([job, &skeleton, &places, &frame, &ownerPtr]() noexcept {
                skeleton = loadPod<uint8_t*>(job + kPoseJobSkelOff);
                places = loadPod<const uint16_t*>(job + kPoseJobPlacesOff);
                frame = loadPod<void*>(job + kPoseJobFrameOff);
                ownerPtr = loadPod<void*>(job + kPoseJobOwnerOff);
            }) && skeleton != nullptr && isHeldPed(skeleton)) {
            mem::CritGuard lock(g_ownersLock);
            if (g_any.load(std::memory_order_acquire)) {
                FrameOwner& fo = g_owners[ownerPtr];
                const uint32_t keepBytes = (fo.skeleton == skeleton) ? fo.bytes : 0u;
                fo = FrameOwner{skeleton, places, frame, keepBytes};
            }
        }
    }
    auto orig = reinterpret_cast<JobFn>(g_poseJobHook.orig);
    return orig != nullptr ? orig(job) : 0;
}

uint8_t onCopyJob(uint8_t* job) {
    auto orig = reinterpret_cast<JobFn>(g_copyJobHook.orig);
    if (orig == nullptr) return 0;
    if (!g_enabled.load(std::memory_order_acquire) || !g_any.load(std::memory_order_acquire)) {
        return orig(job);
    }

    const void* ownerPtr = nullptr;
    void* to = nullptr;
    void* from = nullptr;
    uint32_t bytes = 0;
    bool plain = false;
    if (!mem::guardedCall([job, &ownerPtr, &to, &from, &bytes, &plain]() noexcept {
            ownerPtr = loadPod<const void*>(job + kCopyJobOwnerOff);
            to = loadPod<void*>(job + kCopyJobToOff);
            from = loadPod<void*>(job + kCopyJobFromOff);
            bytes = loadPod<uint32_t>(job + kCopyJobBytesOff);
            plain = job[kCopyJobPlainOff] != 0u;
        })) {
        return orig(job);
    }

    FrameOwner fo{};
    {
        mem::CritGuard lock(g_ownersLock);
        const auto it = g_owners.find(ownerPtr);
        if (it != g_owners.end()) {
            if (plain) it->second.bytes = bytes;
            fo = it->second;
        }
    }

    if (!plain && fo.frame != nullptr && from == fo.frame && tellOwner(fo, fo.frame, 0xFFFFFFFFu)) {
        g_clothSources.fetch_add(1, std::memory_order_relaxed);
    }
    const uint8_t done = orig(job);
    if (plain && to != nullptr && to != fo.frame) {
        tellOwner(fo, to, bytes);
    }
    return done;
}

uint8_t onClothJob(uint8_t* job) {
    auto orig = reinterpret_cast<JobFn>(g_clothJobHook.orig);
    if (orig == nullptr) return 0;
    if (!g_enabled.load(std::memory_order_acquire)) {
        return orig(job);
    }
    if (g_any.load(std::memory_order_acquire)) {
        dressCloth(job);
    }

    const float speed = g_clothSpeed.load(std::memory_order_acquire);
    float was = 0.0f;
    if (speed <= 0.0f || speed >= 1.0f ||
        !mem::guardedCall([job, &was]() noexcept { was = loadPod<float>(job + kClothJobStepOff); }) ||
        !(was > 0.0f) || was > kLongestClothStep) {
        return orig(job);
    }

    const float scaled = std::min(was / speed, kLongestClothStep);
    g_clothGot.store(was, std::memory_order_relaxed);
    g_clothGave.store(scaled, std::memory_order_relaxed);
    g_clothJobs.fetch_add(1, std::memory_order_relaxed);
    mem::guardedCall([job, scaled]() noexcept { storePod<float>(job + kClothJobStepOff, scaled); });
    const uint8_t done = orig(job);
    mem::guardedCall([job, was]() noexcept { storePod<float>(job + kClothJobStepOff, was); });
    return done;
}

void onPass(uint8_t* skeleton, void* frame, void* places) {
    t_lastSkeleton = nullptr;
    auto orig = reinterpret_cast<PassFn>(g_passHook.orig);
    if (orig != nullptr) {
        orig(skeleton, frame, places);
    }
    if (!g_enabled.load(std::memory_order_acquire)) return;
    g_passes.fetch_add(1, std::memory_order_relaxed);
    if (!g_any.load(std::memory_order_acquire)) return;

    Held held;
    {
        mem::SharedLock lock(g_lock);
        const auto it = g_shown.find(skeleton);
        if (it == g_shown.end()) return;
        held = it->second;
    }

    bool applied = false;
    mem::guardedCall([skeleton, &held, &applied]() noexcept {
        applied = applyHeldUnsafe(skeleton, held.pose.get(), held.weight, true);
    });
    if (!applied) return;

    t_lastSkeleton = skeleton;
    if (held.ped && held.weight >= 1.0f && frame != nullptr && places != nullptr) {
        tellClothesRaw(skeleton, static_cast<float*>(frame), static_cast<const uint16_t*>(places));
    }
}

void onPostPass(void* animComp, float dt, void* ctx) {
    uint8_t* skel = t_lastSkeleton;
    t_lastSkeleton = nullptr;
    auto orig = reinterpret_cast<PostPassFn>(g_postPassHook.orig);
    if (orig != nullptr) {
        orig(animComp, dt, ctx);
    }
    if (skel == nullptr || !g_enabled.load(std::memory_order_acquire) || !g_any.load(std::memory_order_acquire)) return;

    Held held;
    {
        mem::SharedLock lock(g_lock);
        const auto it = g_shown.find(skel);
        if (it == g_shown.end()) return;
        held = it->second;
    }
    mem::guardedCall([skel, &held]() noexcept {
        applyHeldUnsafe(skel, held.pose.get(), held.weight, false);
    });
}

void onWheels(uint8_t* wheels) {
    auto orig = reinterpret_cast<WheelsFn>(g_wheelsHook.orig);
    if (orig != nullptr) {
        orig(wheels);
    }
    if (!g_enabled.load(std::memory_order_acquire) || !g_any.load(std::memory_order_acquire)) return;

    uint8_t* skel = skeletonOfWheelsRaw(wheels);
    if (skel == nullptr) return;
    Held held;
    {
        mem::SharedLock lock(g_lock);
        const auto it = g_shown.find(skel);
        if (it == g_shown.end()) return;
        held = it->second;
    }
    bool applied = false;
    mem::guardedCall([skel, &held, &applied]() noexcept {
        applied = applyHeldUnsafe(skel, held.pose.get(), held.weight, false);
    });
    if (applied) {
        g_wheeled.fetch_add(1, std::memory_order_relaxed);
    }
}

}  // namespace

bool install() {
    uninstall();
    if (!mem::isBuildSupported()) return false;
    const uintptr_t img = mem::base();
    if (img == 0) return false;
    if (!mem::checkPrologue(kEntityOf, kSigEntityOf, sizeof(kSigEntityOf)) ||
        !mem::checkPrologue(kSkeletonOf, kSigSkeletonOf, sizeof(kSigSkeletonOf))) {
        return false;
    }

    g_gameBase.store(img, std::memory_order_release);
    if (!g_passHook.installRva(kPass, kSigPass, sizeof(kSigPass), reinterpret_cast<void*>(&onPass))) {
        g_gameBase.store(0, std::memory_order_release);
        return false;
    }

    g_postPassHook.installRva(kPostPass, kSigPostPass, sizeof(kSigPostPass),
                              reinterpret_cast<void*>(&onPostPass));
    g_wheelsHook.installRva(kWheels, kSigWheels, sizeof(kSigWheels),
                            reinterpret_cast<void*>(&onWheels));
    if (g_poseJobHook.installRva(kPoseJob, kSigPoseJob, sizeof(kSigPoseJob),
                                 reinterpret_cast<void*>(&onPoseJob))) {
        g_copyJobHook.installRva(kCopyJob, kSigCopyJob, sizeof(kSigCopyJob),
                                 reinterpret_cast<void*>(&onCopyJob));
    }
    if (!g_clothJobHook.installRva(kClothJob, kSigClothJob, sizeof(kSigClothJob),
                                   reinterpret_cast<void*>(&onClothJob))) {
        mem::logf("Rewind: cloth job hook unavailable");
    }
    return true;
}

void releaseBuffers() noexcept {
    g_any.store(false, std::memory_order_release);
    t_lastSkeleton = nullptr;
    {
        mem::UniqueLock lock(g_lock);
        Table().swap(g_shown);
        Table().swap(g_next);
    }
    {
        mem::CritGuard lock(g_ownersLock);
        std::unordered_map<const void*, FrameOwner>().swap(g_owners);
    }
    {
        mem::CritGuard lock(g_cacheLock);
        std::unordered_map<uint64_t, std::shared_ptr<const std::vector<uint16_t>>>().swap(g_boneIdCache);
        std::unordered_map<uint64_t, std::shared_ptr<const std::vector<PartRef>>>().swap(g_partCache);
    }
    g_clothSpeed.store(1.0f, std::memory_order_release);
    g_drift = DriftReport{};
}

void uninstall() {
    g_any.store(false, std::memory_order_release);
    g_clothJobHook.remove();
    g_copyJobHook.remove();
    g_poseJobHook.remove();
    g_wheelsHook.remove();
    g_postPassHook.remove();
    g_passHook.remove();
    g_gameBase.store(0, std::memory_order_release);
    releaseBuffers();
}

void setEnabled(bool enabled) noexcept {
    if (enabled) {
        g_enabled.store(true, std::memory_order_release);
        return;
    }
    g_enabled.store(false, std::memory_order_release);
    releaseBuffers();
}

bool isEnabled() noexcept {
    return g_enabled.load(std::memory_order_acquire);
}

void clothTime(float speed) {
    if (!g_enabled.load(std::memory_order_acquire)) return;
    g_clothSpeed.store(speed, std::memory_order_release);
}

std::shared_ptr<const Pose> read(const Entity& e) {
    if (!g_passHook.active || !g_enabled.load(std::memory_order_acquire)) return nullptr;
    static thread_local Bone objBones[kMaxBones];
    static thread_local Bone locBones[kMaxBones];
    static thread_local uint16_t rowToBone[kMaxBones];
    static thread_local PartRef parts[kMaxParts];

    auto pose = std::make_shared<Pose>();
    int partCount = 0;
    const int count = copyBonesRaw(e, objBones, locBones, rowToBone, parts, &partCount,
                                   &pose->layout, &pose->partsHash);
    if (count <= 0) return nullptr;
    pose->bones.assign(objBones, objBones + count);
    pose->locals.assign(locBones, locBones + count);
    {
        mem::CritGuard lock(g_cacheLock);
        const uint64_t boneKey = (static_cast<uint64_t>(pose->layout) << 16) | static_cast<uint16_t>(count);
        const auto bit = g_boneIdCache.find(boneKey);
        if (bit != g_boneIdCache.end()) {
            pose->boneIds = bit->second;
        } else {
            if (g_boneIdCache.size() >= 512u) g_boneIdCache.clear();
            auto ids = std::make_shared<std::vector<uint16_t>>(rowToBone, rowToBone + count);
            g_boneIdCache.emplace(boneKey, ids);
            pose->boneIds = std::move(ids);
        }

        const uint64_t partKey = (static_cast<uint64_t>(pose->partsHash) << 8) | static_cast<uint8_t>(partCount);
        const auto pit = g_partCache.find(partKey);
        if (pit != g_partCache.end()) {
            pose->parts = pit->second;
        } else {
            if (g_partCache.size() >= 512u) g_partCache.clear();
            auto vec = std::make_shared<std::vector<PartRef>>(parts, parts + partCount);
            g_partCache.emplace(partKey, vec);
            pose->parts = std::move(vec);
        }
    }
    return pose;
}

void hold(const Entity& e, std::shared_ptr<const Pose> pose, float weight) {
    if (!g_passHook.active || !g_enabled.load(std::memory_order_acquire) || !pose) return;
    bool ped = false;
    uint8_t* skel = skeletonGuarded(e, &ped);
    if (skel != nullptr) {
        std::shared_ptr<ShadowSkel> shadow;
        if (ped && weight >= 1.0f) {
            shadow = std::make_shared<ShadowSkel>();
            shadow->srcSkeleton = skel;
            shadow->srcPose = pose.get();
        }
        g_next[skel] = Held{std::move(pose), weight, ped, std::move(shadow)};
    }
}

void applyDirect(const Entity& e, const std::shared_ptr<const Pose>& pose) {
    if (!g_passHook.active || !g_enabled.load(std::memory_order_acquire) || !pose) return;
    uint8_t* skel = skeletonGuarded(e);
    if (skel == nullptr) return;
    const Pose* rawPose = pose.get();
    mem::guardedCall([skel, rawPose]() noexcept {
        applyHeldUnsafe(skel, rawPose, 1.0f, true);
    });
}

void show() {
    if (!g_enabled.load(std::memory_order_acquire)) return;
    bool any = false;
    {
        mem::UniqueLock lock(g_lock);
        g_shown.swap(g_next);
        g_next.clear();
        any = !g_shown.empty();
        g_any.store(any, std::memory_order_release);
    }
    if (!any) {
        mem::CritGuard owners(g_ownersLock);
        g_owners.clear();
    }
}

void watch(const Entity& e) {
    const uint8_t* skel = skeletonGuarded(e);
    std::shared_ptr<const Pose> want;
    {
        mem::SharedLock lock(g_lock);
        const auto it = g_shown.find(skel);
        if (skel == nullptr || it == g_shown.end() || it->second.weight < 1.0f) return;
        want = it->second.pose;
    }

    ++g_drift.frames;
    const auto got = read(e);
    if (!got || !want->boneIds || got->layout != want->layout || got->bones.size() != want->bones.size()) {
        return;
    }
    ++g_drift.compared;
    bool off = false;
    for (size_t i = 0; i < got->bones.size(); ++i) {
        const Bone& a = want->bones[i];
        const Bone& b = got->bones[i];
        if (unread(a) || unread(b)) continue;
        const float dx = a.p[0] - b.p[0];
        const float dy = a.p[1] - b.p[1];
        const float dz = a.p[2] - b.p[2];
        const float d = std::sqrt(dx * dx + dy * dy + dz * dz);
        if (d > 0.01f) {
            off = true;
            ++g_drift.bad[i];
        }
        if (d > g_drift.worst) {
            g_drift.worst = d;
            g_drift.worstBone = (*got->boneIds)[i];
            g_drift.want = a;
            g_drift.got = b;
        }
    }
    if (off) ++g_drift.off;
}

std::string drift() {
    int rows = 0;
    int first = -1;
    for (int i = 0; i < kMaxBones; ++i) {
        if (g_drift.bad[i] > 0) {
            ++rows;
            if (first < 0) first = i;
        }
    }
    const DriftReport& d = g_drift;
    char text[720];
    std::snprintf(
        text, sizeof(text),
        "%d frames, %d compared, %d off by over 1 cm, %d rows (first %d), worst %.3f m bone %d "
        "wanted %.2f %.2f %.2f got %.2f %.2f %.2f; cloth worked out %d times, last step %.5f s "
        "made %.5f; its frames: body's %d, copies %d, laid out otherwise %d (%d bytes, body %d), "
        "sources told %d, wrong %d (up to %d bones)",
        d.frames, d.compared, d.off, rows, first, static_cast<double>(d.worst), d.worstBone,
        static_cast<double>(d.want.p[0]), static_cast<double>(d.want.p[1]), static_cast<double>(d.want.p[2]),
        static_cast<double>(d.got.p[0]), static_cast<double>(d.got.p[1]), static_cast<double>(d.got.p[2]),
        g_clothJobs.exchange(0, std::memory_order_relaxed),
        static_cast<double>(g_clothGot.load(std::memory_order_relaxed)),
        static_cast<double>(g_clothGave.load(std::memory_order_relaxed)),
        g_clothSame.exchange(0, std::memory_order_relaxed),
        g_clothCopies.exchange(0, std::memory_order_relaxed),
        g_clothOther.exchange(0, std::memory_order_relaxed),
        g_clothBytes.load(std::memory_order_relaxed),
        g_bodyBytes.load(std::memory_order_relaxed),
        g_clothSources.exchange(0, std::memory_order_relaxed),
        g_clothWrong.exchange(0, std::memory_order_relaxed),
        g_clothMost.exchange(0, std::memory_order_relaxed));
    g_drift = DriftReport{};
    return text;
}

Stats stats() {
    return Stats{
        g_passes.exchange(0, std::memory_order_relaxed),
        g_applied.exchange(0, std::memory_order_relaxed),
        g_remapped.exchange(0, std::memory_order_relaxed),
        g_other.exchange(0, std::memory_order_relaxed),
        g_wheeled.exchange(0, std::memory_order_relaxed),
        g_followed.exchange(0, std::memory_order_relaxed),
        g_framed.exchange(0, std::memory_order_relaxed),
        g_copied.exchange(0, std::memory_order_relaxed),
    };
}

}  // namespace rw::poses
