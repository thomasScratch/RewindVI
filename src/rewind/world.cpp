// Clean-room implementation of world pools, object/fragment tracking, projectiles, bullets,
// vehicle subsystems, marks/burns, and runtime hooks for GTA VI build 1794606036.
#include "world.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

#include "game_mem.h"
#include "natives_min.h"

namespace rw::world {
namespace {

// ---- Build 1794606036 RVAs ----
constexpr uintptr_t kPedPool = 0xABB6918;
constexpr uintptr_t kVehiclePool = 0xABBE8C8;
constexpr uintptr_t kObjectPool = 0xABBE2E8;
constexpr uintptr_t kHandlePool = 0x98F84A0;
constexpr uintptr_t kHandlePoolRef = 0xD3BB32;
constexpr uintptr_t kProjectilePool = 0x99AAF70;
constexpr uintptr_t kProjectilePoolRef = 0x256896E;
constexpr uintptr_t kBulletCount = 0x95874F8;
constexpr uintptr_t kBulletList = 0x95871D8;
constexpr uintptr_t kBulletRef = 0x253D017;
constexpr uintptr_t kBulletDtor = 0x1206FC0;

constexpr uintptr_t kEntityOf = 0x4372D0;
constexpr uintptr_t kHandleOf = 0x2A6520;
constexpr uintptr_t kPlaceOf = 0x3501B0;
constexpr uintptr_t kAttachOf = 0x4DE6250;
constexpr uintptr_t kTrainOf = 0x5EF460;
constexpr uintptr_t kWheelComp = 0x515D910;
constexpr uintptr_t kEngineOf = 0x50572A0;
constexpr uintptr_t kDriveableOf = 0xF7490;
constexpr uintptr_t kObjPhysComp = 0x4DD11E0;
constexpr uintptr_t kResolveRef = 0x4DE7C70;
constexpr uintptr_t kFixFrag = 0x2BF83F0;
constexpr uintptr_t kFragSkeleton = 0x51E6CF0;
constexpr uintptr_t kResetSkeleton = 0x12F6B30;
constexpr uintptr_t kExtensionsOf = 0x4E3BFA0;
constexpr uintptr_t kFindExtension = 0x4E8F430;
constexpr uintptr_t kHiddenId = 0x92AB4D4;
constexpr uintptr_t kMaskRead = 0xB19CD9;
constexpr uintptr_t kLightsOf = 0x4E9DBE0;
constexpr uintptr_t kLightGroup = 0x6BEE0;
constexpr uintptr_t kSetLights = 0x6C4F0;

constexpr uintptr_t kFragMgr = 0x9FE6500;
constexpr uintptr_t kPieceEnqueue = 0x167C10;
constexpr uintptr_t kPieceUpdate = 0x50225D0;
constexpr uintptr_t kStandInFade = 0xA9A070;
constexpr uintptr_t kSpeakers = 0x1B330;
constexpr uintptr_t kInZoneFault = 0x5068E66;
constexpr uintptr_t kInZoneEnd = 0x5068BDB;

constexpr uintptr_t kEffects = 0xAB76268;
constexpr uintptr_t kEffectsEnd = 0xAB76270;
constexpr size_t kEffectNext = 0x108;

constexpr uintptr_t kMarks = 0xA226BF0;
constexpr uintptr_t kMarkCount = 0xA226BE4;
constexpr size_t kMarkStride = 0x290;
constexpr size_t kMarkPlace = 0x70;
constexpr size_t kMarkClass = 0xC7;
constexpr size_t kMarkAge = 0xD4;
constexpr size_t kMarkFlags = 0x25C;
constexpr uint32_t kMaxMarks = 4096;

constexpr uintptr_t kBurns = 0xAB4E8A0;
constexpr uintptr_t kBurnUsed = 0xAB4E8A8;
constexpr uintptr_t kBurnMade = 0xAB4E8B8;
constexpr uintptr_t kBurnRoom = 0xAB4E8C0;
constexpr size_t kBurnStride = 0x120;
constexpr size_t kBurnPlace = 0x10;
constexpr size_t kBurnBounds = 0xD0;
constexpr size_t kBurnFlags = 0xB4;
constexpr uint8_t kBurnOfMap = 0x80;
constexpr uint32_t kMaxBurns = 2048;
constexpr float kSunkZ = -5000.0f;

// ---- Struct offsets & constants ----
constexpr size_t kEntType = 0x30;
constexpr size_t kEntFragInst = 0x38;
constexpr size_t kEntMatrix = 0x40;
constexpr size_t kEntEcsKey = 0x9C;
constexpr size_t kObjFlags = 0xB0;
constexpr size_t kVehicleType = 0xFA;
constexpr size_t kObjExtFlags = 0x101;
constexpr size_t kSetVisibleVtbl = 0x1E0;
constexpr size_t kHiddenMaskOff = 0x08;
constexpr uint32_t kObjBrokenBit = 0x02u;
constexpr uint32_t kObjFragBit = 0x10u;
constexpr uint32_t kObjPosedMask = 0x01000010u;
constexpr uint8_t kObjFragPieceBit = 0x40u;

constexpr size_t kRailSpeedsOff = 0x1A4;
constexpr size_t kEngineFlagsOff = 0x10;
constexpr size_t kTankCountOff = 0xC4;
constexpr size_t kTanksOff = 0xC8;
constexpr size_t kTankStride = 0x14;
constexpr size_t kEngineCountOff = 0xEC;
constexpr size_t kEnginesOff = 0xF0;
constexpr size_t kEngineStride = 0x120;
constexpr size_t kEngineDeadOff = 0xED;

constexpr size_t kReasonsOff = 0xF74;
constexpr size_t kReasonsToComeOff = 0xF78;
constexpr size_t kFirstReasonOff = 0xF7C;
constexpr size_t kReasonsKeptOff = 0xF80;
constexpr uint32_t kNoStartMask = 0x5FFu;
constexpr uint32_t kEngineReasonsMask = 0xCu;
constexpr uint32_t kNoReasonVal = 0xBu;

constexpr size_t kGroupsOnOff = 0x20;
constexpr size_t kGroupCountOff = 0x6C;
constexpr uint64_t kHeadlightsHash = 0xE3A0BAC9C6A2C4F2ull;

constexpr size_t kWheelCountOff = 0x94;
constexpr size_t kWheelArrayOff = 0x98;
constexpr size_t kWheelSpeedOff = 0x14;
constexpr size_t kWheelSpinOff = 0x1280;

constexpr size_t kFragMgrQueueOff = 0x198;
constexpr size_t kQueueCountOff = 0x74;
constexpr size_t kQueueItemsOff = 0x78;
constexpr size_t kPieceFirstOff = 0x450;
constexpr size_t kPieceNextOff = 0x438;
constexpr size_t kPieceParentOff = 0x468;
constexpr size_t kPieceInstOff = 0x100;
constexpr size_t kPieceTicketOff = 0x510;
constexpr size_t kPieceRefusedOff = 0x518;
constexpr size_t kPieceFlagsOff = 0x51A;
constexpr size_t kInstEntityOff = 0x48;
constexpr uint8_t kWantsObjectBit = 0x20u;
constexpr uint8_t kRefusedBit = 0x01u;
constexpr int kMaxPiecesWalk = 512;

constexpr int kHandleFind = 0;
constexpr int kHandleMake = 2;
constexpr int kMaxMadePerCall = 24;
constexpr int kFallbackMaxMade = 400;
constexpr uint32_t kMinFreeHandles = 128;

// ---- Prologue / reference byte signatures ----
constexpr uint8_t kSigHandlePoolRef[7] = {0x48, 0x8B, 0x0D, 0x67, 0xC9, 0xBB, 0x08};
constexpr uint8_t kSigProjectileRef[10] = {0x48, 0x8B, 0x05, 0xFB, 0x25, 0x44, 0x07, 0x31, 0xDB, 0x48};
constexpr uint8_t kSigBulletRef[10] = {0x48, 0x63, 0x05, 0xDA, 0xA4, 0x04, 0x07, 0x48, 0x85, 0xC0};
constexpr uint8_t kSigMaskRead[19] = {
    0xE8, 0xC2, 0x22, 0x32, 0x04, 0x8B, 0x15, 0xF0, 0x17, 0x79,
    0x08, 0x48, 0x89, 0xC1, 0xE8, 0x44, 0x57, 0x37, 0x04};
constexpr uint8_t kSigEntityOf[13] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38};
constexpr uint8_t kSigHandleOf[9] = {0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38};
constexpr uint8_t kSigTrainOf[8] = {0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D};
constexpr uint8_t kSigWheelComp[12] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x04, 0x00};
constexpr uint8_t kSigEngineOf[12] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x04, 0x00};
constexpr uint8_t kSigDriveableOf[5] = {0xB8, 0x11, 0x05, 0x00, 0x00};
constexpr uint8_t kSigObjPhysComp[12] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x08, 0x00};
constexpr uint8_t kSigResolveRef[12] = {
    0x89, 0xCA, 0x81, 0xE2, 0xFF, 0xFF, 0x01, 0x00, 0x81, 0xFA, 0xFF, 0xFF};
constexpr uint8_t kSigFixFrag[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x89, 0xCE, 0xE8, 0xF3, 0xD4, 0x22};
constexpr uint8_t kSigFragSkeleton[12] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x89, 0xCE, 0xE8, 0xF3, 0xEB, 0xC3};
constexpr uint8_t kSigResetSkeleton[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x53, 0x48, 0x63, 0x41};
constexpr uint8_t kSigLightsOf[12] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x04, 0x00};
constexpr uint8_t kSigLightGroup[4] = {0x56, 0x44, 0x8B, 0x0D};
constexpr uint8_t kSigSetLights[16] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54,
    0x56, 0x57, 0x55, 0x53, 0x48, 0x81, 0xEC, 0x18};
constexpr uint8_t kSigPieceEnqueue[12] = {
    0x56, 0x57, 0x48, 0x83, 0xEC, 0x28, 0x44, 0x8B, 0x49, 0x74, 0x44, 0x3B};
constexpr uint8_t kSigPieceUpdate[12] = {
    0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38, 0xC5, 0xF8, 0x29};
constexpr uint8_t kSigStandInFade[12] = {
    0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x68, 0xC5, 0x78, 0x29};
constexpr uint8_t kSigSpeakers[12] = {
    0x56, 0x57, 0x53, 0x48, 0x81, 0xEC, 0x20, 0x01, 0x00, 0x00, 0x48, 0x8D};
constexpr uint8_t kSigBulletDtor[12] = {
    0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x28, 0x48, 0x89, 0xCE};
constexpr uint8_t kSigInZoneFault[12] = {
    0xC5, 0xFA, 0x10, 0x5C, 0x94, 0x10, 0xC5, 0xE2, 0x5E, 0x1C, 0x94, 0xC5};

// ---- Game structs ----
struct GamePool {
    uint8_t* items = nullptr;
    uint32_t stride = 0;
    uint32_t capacity = 0;
    uint32_t used = 0;
    uint32_t reserved = 0;
    uint64_t pages = 0;
    uint64_t freeHead = 0;
    uint32_t* slots = nullptr;
    uint32_t mask = 0;
};
static_assert(sizeof(GamePool) == 0x38, "GamePool layout must match 56 bytes");

struct ObjectTrack {
    uint32_t slot = 0;
    bool around = false;
    uint16_t broken = 0;
    int16_t groups = -1;
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float mat[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
    double born = -1.0;
    uint8_t* on = nullptr;
    Mount mount;
};

// ---- Function pointer aliases ----
using EntityOfFn = uint8_t* (*)(const Entity*);
using HandleOfFn = void (*)(void*, uint64_t*, int);
using PlaceOfFn = void (*)(void*, float*, int);
using CompOfKeyFn = uint8_t* (*)(uint32_t);
using ResolveRefFn = uint8_t* (*)(uint32_t);
using FixFragFn = void (*)(void*);
using FragSkelFn = uint8_t* (*)(void*);
using ResetSkelFn = void (*)(void*);
using ExtensionsOfFn = void* (*)(uint8_t*);
using FindExtFn = uint8_t* (*)(void*, uint32_t);
using SetVisFn = void (*)(uint8_t*, int, bool, bool);
using LightGroupFn = uint32_t (*)(uint32_t);
using SetLightsFn = void (*)(uint8_t*, const uint64_t*, uint8_t, uint8_t, uint8_t, uint8_t,
                             uint32_t, uint32_t, void*, uint8_t);
using PieceEnqueueFn = void (*)(uint8_t*, uint8_t*);
using PieceUpdateFn = uint8_t (*)(uint8_t*, float, uint32_t);
using StandInFadeFn = bool (*)(void*, float*);
using SpeakersFn = void (*)(void*, const float*);
using BulletDtorFn = void (*)(uint8_t*);

// ---- Global module state ----
std::atomic<uintptr_t> g_gameBase{0};
std::atomic<bool> g_enabled{true};
std::atomic<int> g_made{0};
std::atomic<bool> g_swapAtOnce{false};
std::atomic<int> g_badCloth{0};
std::atomic<int> g_badSounds{0};
bool g_faultFilterInstalled = false;

mem::Hook g_pieceHook{};
mem::Hook g_standInHook{};
mem::Hook g_speakersHook{};
mem::Hook g_bulletHook{};

mem::CritSec g_bulletLock;
std::vector<BulletSeg> g_capturedBullets;

struct PendingNear {
    uint8_t* item;
    float distSq;
};

double g_lastLooked = -1.0;
std::vector<ObjectTrack> g_lastObjects;
std::vector<GroundMark> g_marks;
std::vector<uint32_t> g_slotBuf;
std::vector<PendingNear> g_pending;
std::vector<uint8_t*> g_parentsToEmit;
std::vector<BulletSeg> g_drainedBullets;
Burn g_burns[kMaxBurns]{};
bool g_burnsKnown = false;

void releaseBuffers() noexcept {
    g_swapAtOnce.store(false, std::memory_order_release);
    {
        mem::CritGuard lock(g_bulletLock);
        std::vector<BulletSeg>().swap(g_capturedBullets);
    }
    g_lastLooked = -1.0;
    std::vector<ObjectTrack>().swap(g_lastObjects);
    std::vector<GroundMark>().swap(g_marks);
    std::vector<uint32_t>().swap(g_slotBuf);
    std::vector<PendingNear>().swap(g_pending);
    std::vector<uint8_t*>().swap(g_parentsToEmit);
    std::vector<BulletSeg>().swap(g_drainedBullets);
    for (auto& b : g_burns) {
        b = Burn{};
    }
    g_burnsKnown = false;
}

// ---- Safe pod reading helpers & prologue cache ----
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

inline bool useDirectRead() noexcept {
    return mem::testOps().read == nullptr;
}

// Per-image tri-state prologue cache (0=unchecked, 1=ok, 2=bad).
// Bypassed entirely when offline testOps are active so tests mutating fake images never observe stale flags.
struct PrologueCache {
    uintptr_t img = 0;
    size_t sz = 0;
    uint8_t entityOf = 0;
    uint8_t handleAndPlace = 0;
    uint8_t fragRefFns = 0;
    uint8_t fragFixFns = 0;
    uint8_t handlePoolRef = 0;
    uint8_t projectilePoolRef = 0;
    uint8_t bulletRef = 0;
    uint8_t maskRead = 0;
    uint8_t trainOf = 0;
    uint8_t wheelComp = 0;
    uint8_t engineOf = 0;
    uint8_t driveableOf = 0;
    uint8_t lightsFns = 0;
};

PrologueCache g_pcache{};

void resetPrologueCache() noexcept {
    g_pcache = PrologueCache{};
}

inline bool cacheAvailable() noexcept {
    const auto& ops = mem::testOps();
    return ops.fakeBase == 0 && ops.read == nullptr;
}

template <typename CheckFn>
inline bool cachedCheck(uint8_t& slot, uintptr_t img, size_t sz, CheckFn&& check) noexcept {
    if (!cacheAvailable()) {
        return check();
    }
    if (g_pcache.img != img || g_pcache.sz != sz) {
        g_pcache = PrologueCache{};
        g_pcache.img = img;
        g_pcache.sz = sz;
    }
    if (slot == 0) {
        slot = check() ? 1u : 2u;
    }
    return slot == 1u;
}

inline uintptr_t supportedGame(size_t* outSize = nullptr) noexcept {
    if (cacheAvailable() && g_pcache.img != 0 && g_pcache.sz != 0) {
        if (outSize != nullptr) *outSize = g_pcache.sz;
        return g_pcache.img;
    }
    if (!mem::isBuildSupported()) {
        if (outSize != nullptr) *outSize = 0;
        return 0;
    }
    const uintptr_t img = mem::base();
    const size_t sz = mem::imageSize();
    if (outSize != nullptr) *outSize = sz;
    if (img == 0 || sz == 0) return 0;
    if (cacheAvailable() && (g_pcache.img != img || g_pcache.sz != sz)) {
        g_pcache = PrologueCache{};
        g_pcache.img = img;
        g_pcache.sz = sz;
    }
    return img;
}

inline bool hasEntityOf(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kEntityOf + sizeof(kSigEntityOf)) return false;
    return cachedCheck(g_pcache.entityOf, img, sz, []() noexcept {
        return mem::checkPrologue(kEntityOf, kSigEntityOf, sizeof(kSigEntityOf));
    });
}

inline bool hasHandleAndPlace(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kHandleOf + sizeof(kSigHandleOf) || sz <= kPlaceOf + 8) return false;
    return cachedCheck(g_pcache.handleAndPlace, img, sz, []() noexcept {
        return mem::checkPrologue(kHandleOf, kSigHandleOf, sizeof(kSigHandleOf));
    });
}

inline bool hasFragRefFns(uintptr_t img, size_t sz) noexcept {
    if (img == 0) return false;
    return cachedCheck(g_pcache.fragRefFns, img, sz, []() noexcept {
        return mem::checkPrologue(kObjPhysComp, kSigObjPhysComp, sizeof(kSigObjPhysComp)) &&
               mem::checkPrologue(kResolveRef, kSigResolveRef, sizeof(kSigResolveRef));
    });
}

inline bool hasFragFixFns(uintptr_t img, size_t sz) noexcept {
    if (img == 0) return false;
    return cachedCheck(g_pcache.fragFixFns, img, sz, []() noexcept {
        return mem::checkPrologue(kFixFrag, kSigFixFrag, sizeof(kSigFixFrag)) &&
               mem::checkPrologue(kFragSkeleton, kSigFragSkeleton, sizeof(kSigFragSkeleton)) &&
               mem::checkPrologue(kResetSkeleton, kSigResetSkeleton, sizeof(kSigResetSkeleton));
    });
}

inline bool hasHandlePoolRef(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kHandlePool + sizeof(uintptr_t) ||
        sz <= kHandlePoolRef + sizeof(kSigHandlePoolRef)) {
        return false;
    }
    return cachedCheck(g_pcache.handlePoolRef, img, sz, []() noexcept {
        return mem::checkPrologue(kHandlePoolRef, kSigHandlePoolRef, sizeof(kSigHandlePoolRef));
    });
}

inline bool hasProjectilePoolRef(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kProjectilePool + 8 || sz <= kProjectilePoolRef + sizeof(kSigProjectileRef)) {
        return false;
    }
    return cachedCheck(g_pcache.projectilePoolRef, img, sz, []() noexcept {
        return mem::checkPrologue(kProjectilePoolRef, kSigProjectileRef, sizeof(kSigProjectileRef));
    });
}

inline bool hasBulletRef(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kBulletCount + 8 || sz <= kBulletRef + sizeof(kSigBulletRef)) {
        return false;
    }
    return cachedCheck(g_pcache.bulletRef, img, sz, []() noexcept {
        return mem::checkPrologue(kBulletRef, kSigBulletRef, sizeof(kSigBulletRef));
    });
}

inline bool hasMaskRead(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kMaskRead + sizeof(kSigMaskRead)) return false;
    return cachedCheck(g_pcache.maskRead, img, sz, []() noexcept {
        return mem::checkPrologue(kMaskRead, kSigMaskRead, sizeof(kSigMaskRead));
    });
}

inline bool hasTrainOf(uintptr_t img, size_t sz) noexcept {
    if (img == 0 || sz <= kTrainOf + sizeof(kSigTrainOf)) return false;
    return cachedCheck(g_pcache.trainOf, img, sz, []() noexcept {
        return mem::checkPrologue(kTrainOf, kSigTrainOf, sizeof(kSigTrainOf));
    });
}

inline bool hasWheelComp(uintptr_t img, size_t sz) noexcept {
    if (img == 0) return false;
    return cachedCheck(g_pcache.wheelComp, img, sz, []() noexcept {
        return mem::checkPrologue(kWheelComp, kSigWheelComp, sizeof(kSigWheelComp));
    });
}

inline bool hasEngineOf(uintptr_t img, size_t sz) noexcept {
    if (img == 0) return false;
    return cachedCheck(g_pcache.engineOf, img, sz, []() noexcept {
        return mem::checkPrologue(kEngineOf, kSigEngineOf, sizeof(kSigEngineOf));
    });
}

inline bool hasDriveableOf(uintptr_t img, size_t sz) noexcept {
    if (img == 0) return false;
    return cachedCheck(g_pcache.driveableOf, img, sz, []() noexcept {
        return mem::checkPrologue(kDriveableOf, kSigDriveableOf, sizeof(kSigDriveableOf));
    });
}

constexpr uint32_t kMaxPoolCapacity = 262144u;

inline bool readPoolAt(uintptr_t img, size_t sz, uintptr_t rva, GamePool* out) noexcept {
    if (img == 0 || out == nullptr) return false;
    if (rva >= sz || sz - rva < sizeof(uintptr_t)) return false;

    uintptr_t poolPtr = 0;
    GamePool p{};
    if (useDirectRead()) {
        bool got = false;
        const bool ok = mem::guardedCall([img, rva, &poolPtr, &p, &got]() noexcept {
            std::memcpy(&poolPtr, reinterpret_cast<const void*>(img + rva), sizeof(poolPtr));
            if (!vh::isValidGamePtr(poolPtr)) return;
            std::memcpy(&p, reinterpret_cast<const void*>(poolPtr), sizeof(p));
            got = true;
        });
        if (!ok || !got) return false;
    } else {
        if (!mem::readPtr(img + rva, poolPtr) || !vh::isValidGamePtr(poolPtr)) return false;
        if (!mem::readBytes(reinterpret_cast<const void*>(poolPtr), &p, sizeof(p))) return false;
    }

    if (!vh::isValidGamePtr(reinterpret_cast<uintptr_t>(p.items)) ||
        !vh::isValidGamePtr(reinterpret_cast<uintptr_t>(p.slots))) {
        return false;
    }
    if (p.stride < 0x10u || p.stride > 0x4000u) return false;
    if (p.capacity == 0 || p.capacity > 65536u) return false;
    if (p.mask == 0 || p.used > p.capacity) return false;
    *out = p;
    return true;
}

inline bool readSlotsBulk(const GamePool& pool, std::vector<uint32_t>& outBuf) noexcept {
    if (pool.slots == nullptr || pool.capacity == 0 || pool.capacity > kMaxPoolCapacity) {
        return false;
    }
    outBuf.resize(pool.capacity);
    return mem::readBytes(pool.slots, outBuf.data(),
                          static_cast<size_t>(pool.capacity) * sizeof(uint32_t));
}

inline bool readPool(uintptr_t img, size_t sz, int kind, GamePool* out) noexcept {
    const uintptr_t rva = (kind == vh::kWorldPeds)       ? kPedPool
                        : (kind == vh::kWorldVehicles)   ? kVehiclePool
                                                         : kObjectPool;
    return readPoolAt(img, sz, rva, out);
}

inline bool readHandlePool(uintptr_t img, size_t sz, GamePool* out) noexcept {
    if (!hasHandlePoolRef(img, sz)) {
        return false;
    }
    return readPoolAt(img, sz, kHandlePool, out);
}

int makeAllowance(uintptr_t img, size_t sz) noexcept {
    GamePool hp{};
    if (readHandlePool(img, sz, &hp)) {
        const uint32_t reserve = std::max(kMinFreeHandles, hp.capacity / 4u);
        if (hp.used + reserve >= hp.capacity) return 0;
        const uint32_t avail = hp.capacity - reserve - hp.used;
        return static_cast<int>(std::min<uint32_t>(avail, static_cast<uint32_t>(kMaxMadePerCall)));
    }
    const int curMade = g_made.load(std::memory_order_relaxed);
    return (curMade < kFallbackMaxMade)
               ? std::min(kMaxMadePerCall, kFallbackMaxMade - curMade)
               : 0;
}

// ---- Unsafe POD helpers (call ONLY inside rw::mem::guardedCall) ----

inline bool placeOfUnsafe(uintptr_t img, uint8_t* item, int kind, const Vector3& here,
                          float radiusSq, float* outDistSq) noexcept {
    if (kind == vh::kWorldPeds && item[kEntType] != 3) return false;
    alignas(16) float pos[4] = {};
    reinterpret_cast<PlaceOfFn>(img + kPlaceOf)(item, pos, 1);
    const float dx = pos[0] - here.x;
    const float dy = pos[1] - here.y;
    const float dz = pos[2] - here.z;
    const float d2 = dx * dx + dy * dy + dz * dz;
    if (d2 <= radiusSq) {
        *outDistSq = d2;
        return true;
    }
    return false;
}

inline bool handleOfUnsafe(uintptr_t img, uint8_t* item, int mode, Entity* out) noexcept {
    alignas(16) uint64_t h[2] = {0, 0};
    reinterpret_cast<HandleOfFn>(img + kHandleOf)(item, h, mode);
    if (h[0] != 0 && h[1] != 0 && h[0] != ~0ull && h[1] != ~0ull) {
        out->a = h[0];
        out->b = h[1];
        return true;
    }
    return false;
}

inline bool resolveOneUnsafe(uintptr_t img, uint8_t* item, int kind, const Vector3& here,
                             float radiusSq, bool mayMake, Entity* out, bool* outMade) noexcept {
    float d2 = 0.0f;
    if (!placeOfUnsafe(img, item, kind, here, radiusSq, &d2)) return false;
    if (handleOfUnsafe(img, item, kHandleFind, out)) {
        *outMade = false;
        return true;
    }
    if (mayMake && handleOfUnsafe(img, item, kHandleMake, out)) {
        *outMade = true;
        return true;
    }
    return false;
}

// Assumes caller is already inside guardedCall.
uint16_t fragBrokenCountUnsafe(const uint8_t* item) noexcept {
    uint16_t broken = (loadPod<uint32_t>(item + kObjFlags) & kObjBrokenBit) ? 1u : 0u;
    if (!(loadPod<uint32_t>(item + kObjFlags) & kObjFragBit)) return broken;

    const uint8_t* fragInst = loadPod<const uint8_t*>(item + kEntFragInst);
    if (fragInst == nullptr) return broken;
    const uint8_t* cache = loadPod<const uint8_t*>(fragInst + 0x170);
    if (cache == nullptr) return broken;
    const uint8_t* typePhys = loadPod<const uint8_t*>(fragInst + 0x1A8);
    const int16_t totalGroups = (typePhys != nullptr) ? loadPod<int16_t>(typePhys + 0x34) : 0;
    const int16_t cacheGroups = loadPod<int16_t>(cache + 0x154);
    const int16_t count = std::min<int16_t>(std::min<int16_t>(totalGroups, cacheGroups), 128);
    if (count <= 0) return broken;

    const uint8_t* groups = loadPod<const uint8_t*>(cache + 0x158);
    const uint16_t* status = loadPod<const uint16_t*>(cache + 0x180);
    if (groups == nullptr || status == nullptr) return broken;

    uint16_t missing = 0;
    for (int16_t i = 0; i < count; ++i) {
        const int16_t child = loadPod<int16_t>(groups + static_cast<size_t>(i) * 24u + 8u);
        if (child < 0 || child >= 512 || status[child] == 0xFFFFu) {
            ++missing;
        }
    }
    return static_cast<uint16_t>(broken + missing);
}

int16_t fragGroupsUnsafe(const uint8_t* item) noexcept {
    if (!(loadPod<uint32_t>(item + kObjFlags) & kObjFragBit)) return -1;
    const uint8_t* fragInst = loadPod<const uint8_t*>(item + kEntFragInst);
    if (fragInst == nullptr) return -1;
    const uint8_t* cache = loadPod<const uint8_t*>(fragInst + 0x170);
    return (cache != nullptr) ? loadPod<int16_t>(cache + 0x154) : -1;
}

bool bentUnsafe(uintptr_t img, uint8_t* item, bool canFix) noexcept {
    if (!canFix) return false;
    if ((loadPod<uint32_t>(item + kObjFlags) & kObjPosedMask) != kObjPosedMask) return false;
    const uint8_t* skel = reinterpret_cast<FragSkelFn>(img + kFragSkeleton)(item);
    if (skel == nullptr) return false;

    const int models = loadPod<int>(skel + 0x14);
    const int bones = loadPod<int>(skel + 0x1D8);
    const uint8_t* now = loadPod<const uint8_t*>(skel + 0x00);
    if (now == nullptr || models <= 0 || models > 8 || bones <= 0 || bones > 128) return false;

    const int16_t* which = reinterpret_cast<const int16_t*>(now + static_cast<size_t>(bones) * 96u + 0x30u);
    for (int i = 0; i < models; ++i) {
        const uint8_t* model = loadPod<const uint8_t*>(skel + 0x18u + static_cast<size_t>(i) * 8u);
        if (model == nullptr) return false;
        const int count = static_cast<int>(loadPod<uint16_t>(model + 0x6C));
        const uint8_t* made = loadPod<const uint8_t*>(model + 0x28);
        if (count < 0 || count > 512 || (count > 0 && made == nullptr)) return false;

        for (int k = 0; k < count; ++k, ++which, made += 0x50) {
            const int16_t idx = *which;
            if (idx < 0 || idx >= bones) continue;
            float a[12]{};
            float b[12]{};
            std::memcpy(a, now + static_cast<size_t>(idx) * 48u, sizeof(a));
            std::memcpy(b, made, sizeof(b));
            for (int c = 0; c < 12; ++c) {
                if (std::fabs(a[c] - b[c]) > 0.03f) return true;
            }
        }
    }
    return false;
}

inline bool handleOfRaw(uintptr_t img, uint8_t* item, int mode, Entity* out) noexcept {
    bool got = false;
    const bool ok = mem::guardedCall([img, item, mode, out, &got]() noexcept {
        got = handleOfUnsafe(img, item, mode, out);
    });
    return ok && got;
}

inline bool looseAtUnsafe(uintptr_t img, uint8_t* item, const Vector3& here, float radiusSq, bool canFix,
                          float outPlace[4], float outMat[12], uint16_t* outBroken, bool* outIsFrag) noexcept {
    if (item[kEntType] != 4) return false;
    reinterpret_cast<PlaceOfFn>(img + kPlaceOf)(item, outPlace, 1);
    const float dx = outPlace[0] - here.x;
    const float dy = outPlace[1] - here.y;
    const float dz = outPlace[2] - here.z;
    if (!(dx * dx + dy * dy + dz * dz <= radiusSq)) return false;
    std::memcpy(outMat, item + kEntMatrix, 48u);
    const uint16_t bent = bentUnsafe(img, item, canFix) ? 1u : 0u;
    *outBroken = static_cast<uint16_t>(fragBrokenCountUnsafe(item) + bent);
    *outIsFrag = (item[kObjExtFlags] & kObjFragPieceBit) != 0;
    return true;
}

inline uint8_t* fragParentUnsafe(uintptr_t img, uint8_t* item, bool canResolve, uint32_t* outRef) noexcept {
    *outRef = kNoRef;
    if (!canResolve) return nullptr;
    uint8_t* c0a = reinterpret_cast<CompOfKeyFn>(img + kObjPhysComp)(loadPod<uint32_t>(item + kEntEcsKey));
    if (c0a == nullptr) return nullptr;
    const uint32_t ref = loadPod<uint32_t>(c0a + 0x27C);
    if ((ref & kNoRef) == kNoRef) return nullptr;
    *outRef = ref;
    return reinterpret_cast<ResolveRefFn>(img + kResolveRef)(ref);
}

inline uint8_t* fragParentRaw(uintptr_t img, uint8_t* item, bool canResolve, uint32_t* outRef) noexcept {
    *outRef = kNoRef;
    if (!canResolve) return nullptr;
    uint8_t* parent = nullptr;
    uint32_t refOut = kNoRef;
    const bool ok = mem::guardedCall([img, item, &parent, &refOut]() noexcept {
        parent = fragParentUnsafe(img, item, true, &refOut);
    });
    if (!ok) {
        *outRef = kNoRef;
        return nullptr;
    }
    *outRef = refOut;
    return parent;
}

inline uint8_t entityTypeUnsafe(const uint8_t* ent) noexcept {
    return (ent != nullptr) ? ent[kEntType] : 0;
}

inline uint8_t entityTypeRaw(const uint8_t* ent) noexcept {
    uint8_t type = 0;
    mem::guardedCall([ent, &type]() noexcept { type = entityTypeUnsafe(ent); });
    return type;
}

inline bool attachedUnsafe(uintptr_t img, uint8_t* item, uint8_t** outOn, Mount* outMount) noexcept {
    *outOn = nullptr;
    uint8_t* comp = reinterpret_cast<CompOfKeyFn>(img + kAttachOf)(loadPod<uint32_t>(item + kEntEcsKey));
    if (comp == nullptr || comp[0x14C] == 0) {
        return false;
    }
    uint8_t* holder = loadPod<uint8_t*>(comp + 0x10);
    if (holder == nullptr) return true;
    const uint8_t htype = holder[kEntType];
    if (htype != 2 && htype != 3 && htype != 4) return true;
    if (htype == 3) {
        float pos[3]{};
        float q[4]{};
        std::memcpy(pos, comp + 0xD0, sizeof(pos));
        std::memcpy(q, comp + 0xE0, sizeof(q));
        if (!allFinite(pos, 3) || !allFinite(q, 4)) {
            return true;
        }
        *outOn = holder;
        outMount->bone = loadPod<int32_t>(comp + 0xC0);
        outMount->pos = Vector3{pos[0], pos[1], pos[2], 0.0f};
        outMount->rot = eulerFromQuat(q);
    } else {
        alignas(16) float parentMat[16]{};
        alignas(16) float childMat[16]{};
        std::memcpy(parentMat, holder + kEntMatrix, sizeof(parentMat));
        std::memcpy(childMat, item + kEntMatrix, sizeof(childMat));
        *outOn = holder;
        *outMount = relative(parentMat, childMat);
    }
    return true;
}

inline int extractBulletSegsUnsafe(uint8_t* bullet, BulletSeg* out, int cap) noexcept {
    if (bullet == nullptr) return 0;
    int segs = loadPod<int>(bullet + 0x1F0);
    if (segs <= 0) return 0;
    if (segs > 16) segs = 16;
    int found = 0;
    for (int r = 0; r < segs && found < cap; ++r) {
        const uint8_t* seg = loadPod<const uint8_t*>(bullet + 0x170u + static_cast<size_t>(r) * 8u);
        if (seg == nullptr) continue;
        float e[3]{};
        float s[3]{};
        std::memcpy(e, seg, sizeof(e));
        std::memcpy(s, seg + 0x10, sizeof(s));
        if (!allFinite(s, 3) || !allFinite(e, 3)) continue;
        const float dx = e[0] - s[0];
        const float dy = e[1] - s[1];
        const float dz = e[2] - s[2];
        const float lenSq = dx * dx + dy * dy + dz * dz;
        if (lenSq < 0.01f || lenSq > 500.0f * 500.0f) continue;
        const uintptr_t key = reinterpret_cast<uintptr_t>(bullet) ^ (static_cast<uintptr_t>(r) * 0x9E3779B9ull);
        out[found++] = BulletSeg{key, Vector3{s[0], s[1], s[2], 0.0f}, Vector3{e[0], e[1], e[2], 0.0f}};
    }
    return found;
}

int extractBulletSegsRaw(uint8_t* bullet, BulletSeg* out, int cap) noexcept {
    int found = 0;
    mem::guardedCall([bullet, out, cap, &found]() noexcept {
        found = extractBulletSegsUnsafe(bullet, out, cap);
    });
    return found;
}

uint8_t* engineCompUnsafe(uintptr_t img, const Entity* e) noexcept {
    uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
    if (item == nullptr || item[kEntType] != 2) return nullptr;
    return reinterpret_cast<CompOfKeyFn>(img + kEngineOf)(loadPod<uint32_t>(item + kEntEcsKey));
}

float fuelUnsafe(const uint8_t* comp) noexcept {
    if (comp == nullptr) return -1.0f;
    const uint32_t count = loadPod<uint32_t>(comp + kTankCountOff);
    const uint8_t* tanks = loadPod<const uint8_t*>(comp + kTanksOff);
    if (count == 0 || count > 8 || tanks == nullptr) return -1.0f;
    float sum = 0.0f;
    for (uint32_t i = 0; i < count; ++i) {
        sum += loadPod<float>(tanks + static_cast<size_t>(i) * kTankStride + 4u);
    }
    return std::isfinite(sum) ? sum : -1.0f;
}

uint8_t* lightsCompUnsafe(uintptr_t img, const Entity* e) noexcept {
    uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
    if (item == nullptr || item[kEntType] != 2) return nullptr;
    return reinterpret_cast<CompOfKeyFn>(img + kLightsOf)(loadPod<uint32_t>(item + kEntEcsKey));
}

uint8_t* wheelCompUnsafe(uintptr_t img, const Entity* e) noexcept {
    uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
    if (item == nullptr || item[kEntType] != 2) return nullptr;
    return reinterpret_cast<CompOfKeyFn>(img + kWheelComp)(loadPod<uint32_t>(item + kEntEcsKey));
}

void resetSkeletonUnsafe(uintptr_t img, uint8_t* ent) noexcept {
    uint8_t* skel = reinterpret_cast<FragSkelFn>(img + kFragSkeleton)(ent);
    if (skel != nullptr) {
        reinterpret_cast<ResetSkelFn>(img + kResetSkeleton)(skel);
    }
}

inline void resolveFragParentUnsafe(uintptr_t img, uint8_t* item, bool canResolve, int allowance,
                                      int& made, int& madeDelta, Moved& outEntry,
                                      uint8_t** parentsBuf, int& parentsCount, int parentsCap) noexcept {
    uint32_t ownerRef = kNoRef;
    uint8_t* ownerEnt = fragParentUnsafe(img, item, canResolve, &ownerRef);
    outEntry.ownerRef = ownerRef;
    const uint8_t otype = entityTypeUnsafe(ownerEnt);
    if (otype == 2 || otype == 4) {
        if (!handleOfUnsafe(img, ownerEnt, kHandleFind, &outEntry.owner) && otype == 4 && made < allowance) {
            if (handleOfUnsafe(img, ownerEnt, kHandleMake, &outEntry.owner)) {
                ++made;
                ++madeDelta;
            }
        }
        if (otype == 4 && parentsCount < parentsCap) {
            parentsBuf[parentsCount++] = ownerEnt;
        }
    }
}

// ---- Hook callbacks ----

void onBulletDtor(uint8_t* bullet) {
    if (g_enabled.load(std::memory_order_acquire)) {
        BulletSeg tmp[16]{};
        const int n = extractBulletSegsRaw(bullet, tmp, 16);
        if (n > 0) {
            mem::CritGuard lock(g_bulletLock);
            if (g_enabled.load(std::memory_order_acquire) && g_capturedBullets.size() < 256u) {
                g_capturedBullets.insert(g_capturedBullets.end(), tmp, tmp + n);
            }
        }
    }
    auto orig = reinterpret_cast<BulletDtorFn>(g_bulletHook.orig);
    if (orig != nullptr) {
        orig(bullet);
    }
}

void askForPieces(uint8_t* entry) noexcept {
    const uintptr_t img = g_gameBase.load(std::memory_order_acquire);
    if (img == 0 || entry == nullptr) return;
    mem::guardedCall([img, entry]() noexcept {
        bool want = false;
        uint8_t* piece = loadPod<uint8_t*>(entry + kPieceFirstOff);
        for (int i = 0; piece != nullptr && i < kMaxPiecesWalk; ++i) {
            const uint8_t* inst = loadPod<const uint8_t*>(piece + kPieceInstOff);
            const void* parent = loadPod<const void*>(piece + kPieceParentOff);
            if (inst != nullptr && parent != nullptr && loadPod<const void*>(inst + kInstEntityOff) == nullptr &&
                loadPod<int>(piece + kPieceTicketOff) == -1 &&
                (piece[kPieceRefusedOff] & kRefusedBit) == 0 &&
                (piece[kPieceFlagsOff] & kWantsObjectBit) == 0) {
                piece[kPieceFlagsOff] |= kWantsObjectBit;
                want = true;
            }
            piece = loadPod<uint8_t*>(piece + kPieceNextOff);
        }
        if (!want) return;

        uint8_t* fragRoot = loadPod<uint8_t*>(reinterpret_cast<const void*>(img + kFragMgr));
        uint8_t* mgr = (fragRoot != nullptr) ? loadPod<uint8_t*>(fragRoot + kFragMgrQueueOff) : nullptr;
        if (mgr == nullptr) return;

        const uint32_t count = loadPod<uint32_t>(mgr + kQueueCountOff);
        uint8_t** items = loadPod<uint8_t**>(mgr + kQueueItemsOff);
        if (items != nullptr && count <= 4096u) {
            for (uint32_t i = 0; i < count; ++i) {
                if (items[i] == entry) return;
            }
        }
        reinterpret_cast<PieceEnqueueFn>(img + kPieceEnqueue)(mgr, entry);
    });
}

uint8_t onPieceUpdate(uint8_t* entry, float dt, uint32_t flag) {
    auto orig = reinterpret_cast<PieceUpdateFn>(g_pieceHook.orig);
    if (orig == nullptr) return 0;
    const uint8_t alive = orig(entry, dt, flag);
    if (g_enabled.load(std::memory_order_acquire) && (alive & 1u) != 0) {
        askForPieces(entry);
    }
    return alive;
}

bool onStandInFade(void* instances, float* fade) {
    if (g_swapAtOnce.load(std::memory_order_acquire) && fade != nullptr) {
        fade[1] = 1.0f;
    }
    auto orig = reinterpret_cast<StandInFadeFn>(g_standInHook.orig);
    return orig != nullptr ? orig(instances, fade) : false;
}

void onSpeakers(void* out, const float* from) {
    auto orig = reinterpret_cast<SpeakersFn>(g_speakersHook.orig);
    if (orig == nullptr) return;
    if (!g_enabled.load(std::memory_order_acquire) || (from != nullptr && isDirection(from))) {
        orig(out, from);
        return;
    }
    g_badSounds.fetch_add(1, std::memory_order_relaxed);
    alignas(16) static const float kAhead[4] = {0.0f, 1.0f, 0.0f, 0.0f};
    orig(out, kAhead);
}

bool onInZoneFault(EXCEPTION_POINTERS* ep) noexcept {
    const uintptr_t img = g_gameBase.load(std::memory_order_acquire);
    if (img == 0 || ep == nullptr || ep->ExceptionRecord == nullptr || ep->ContextRecord == nullptr) {
        return false;
    }
    if (ep->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION) {
        return false;
    }
    if (ep->ContextRecord->Rip != static_cast<DWORD64>(img + kInZoneFault)) {
        return false;
    }
    const uintptr_t outPtr = static_cast<uintptr_t>(ep->ContextRecord->R8);
    if (vh::isValidGamePtr(outPtr)) {
        *reinterpret_cast<float*>(outPtr) = 0.0f;
    }
    ep->ContextRecord->Rip = static_cast<DWORD64>(img + kInZoneEnd);
    g_badCloth.fetch_add(1, std::memory_order_relaxed);
    return true;
}

// ---- Fallback worldGetAll scan when build or pool is unavailable ----
int aroundFallback(int kind, const Vector3& here, float radius, Near* out, int cap) {
    if (out == nullptr || cap <= 0) return -1;
    std::vector<Entity> all(2048);
    const int total = vh::worldGetAll(kind, all.data(), static_cast<int>(all.size()));
    if (total < 0) return -1;
    const float radiusSq = radius * radius;
    int found = 0;
    for (int i = 0; i < total && found < cap; ++i) {
        const Vector3 pos = nat::ENTITY::GET_ENTITY_COORDS(all[static_cast<size_t>(i)], TRUE);
        const float dx = pos.x - here.x;
        const float dy = pos.y - here.y;
        const float dz = pos.z - here.z;
        const float d2 = dx * dx + dy * dy + dz * dz;
        if (d2 <= radiusSq) {
            out[found++] = Near{all[static_cast<size_t>(i)], d2};
        }
    }
    return found;
}

template <typename Fn>
int eachMark(Fn&& fn) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (img == 0 || sz <= kMarks) return 0;

    int removed = 0;
    mem::guardedCall([img, &removed, &fn]() noexcept {
        uint32_t count = loadPod<uint32_t>(reinterpret_cast<const void*>(img + kMarkCount));
        if (count > kMaxMarks) count = kMaxMarks;
        for (uint32_t i = 0; i < count; ++i) {
            uint8_t* m = reinterpret_cast<uint8_t*>(img + kMarks + static_cast<size_t>(i) * kMarkStride);
            if (loadPod<const void*>(m) != nullptr) continue;
            if ((m[kMarkClass] & 0xFEu) == 2u) continue;
            if ((m[kMarkFlags] & 1u) != 0u) continue;
            float p[3]{};
            std::memcpy(p, m + kMarkPlace, sizeof(p));
            const float age = loadPod<float>(m + kMarkAge);
            if (fn(p[0], p[1], p[2], age)) {
                m[kMarkFlags] |= 1u;
                ++removed;
            }
        }
    });
    return removed;
}

template <typename Fn>
void eachBurn(Fn&& fn) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (img == 0 || sz <= kBurnRoom + sizeof(uint32_t)) return;

    uint32_t room = 0;
    uintptr_t burnsAddr = 0;
    uintptr_t usedAddr = 0;
    uintptr_t madeAddr = 0;
    if (useDirectRead()) {
        bool valid = false;
        const bool ok = mem::guardedCall([img, &room, &burnsAddr, &usedAddr, &madeAddr, &valid]() noexcept {
            std::memcpy(&room, reinterpret_cast<const void*>(img + kBurnRoom), sizeof(room));
            if (room != kMaxBurns) return;
            std::memcpy(&burnsAddr, reinterpret_cast<const void*>(img + kBurns), sizeof(burnsAddr));
            std::memcpy(&usedAddr, reinterpret_cast<const void*>(img + kBurnUsed), sizeof(usedAddr));
            std::memcpy(&madeAddr, reinterpret_cast<const void*>(img + kBurnMade), sizeof(madeAddr));
            valid = vh::isValidGamePtr(burnsAddr) && vh::isValidGamePtr(usedAddr) && vh::isValidGamePtr(madeAddr);
        });
        if (!ok || !valid) return;
    } else {
        if (!mem::readVal<uint32_t>(img + kBurnRoom, room) || room != kMaxBurns) return;
        if (!mem::readPtr(img + kBurns, burnsAddr) || !vh::isValidGamePtr(burnsAddr) ||
            !mem::readPtr(img + kBurnUsed, usedAddr) || !vh::isValidGamePtr(usedAddr) ||
            !mem::readPtr(img + kBurnMade, madeAddr) || !vh::isValidGamePtr(madeAddr)) {
            return;
        }
    }

    mem::guardedCall([burnsAddr, usedAddr, madeAddr, &fn]() noexcept {
        uint8_t* burns = reinterpret_cast<uint8_t*>(burnsAddr);
        const uint32_t* used = reinterpret_cast<const uint32_t*>(usedAddr);
        const uint16_t* made = reinterpret_cast<const uint16_t*>(madeAddr);
        for (uint32_t w = 0; w < kMaxBurns / 32u; ++w) {
            uint32_t bits = used[w];
            if (bits == 0u) continue;
            const uint32_t baseIdx = w * 32u;
            for (uint32_t b = 0; b < 32u && bits != 0u; ++b, bits >>= 1u) {
                if ((bits & 1u) == 0u) continue;
                const uint32_t i = baseIdx + b;
                uint8_t* burn = burns + static_cast<size_t>(i) * kBurnStride;
                if ((burn[kBurnFlags] & kBurnOfMap) != 0u) continue;
                fn(burn, g_burns[i], made[i]);
            }
        }
    });
}

}  // namespace

bool install() {
    uninstall();
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (img == 0 || sz <= kBulletCount + 8) return false;

    g_gameBase.store(img, std::memory_order_release);

    if (sz > kFragMgr + 8 && mem::checkPrologue(kPieceEnqueue, kSigPieceEnqueue, sizeof(kSigPieceEnqueue))) {
        g_pieceHook.installRva(kPieceUpdate, kSigPieceUpdate, sizeof(kSigPieceUpdate),
                               reinterpret_cast<void*>(&onPieceUpdate));
    }
    if (!g_standInHook.installRva(kStandInFade, kSigStandInFade, sizeof(kSigStandInFade),
                                  reinterpret_cast<void*>(&onStandInFade))) {
        mem::logf("Rewind: stand-in fade hook unavailable");
    }
    if (!g_speakersHook.installRva(kSpeakers, kSigSpeakers, sizeof(kSigSpeakers),
                                   reinterpret_cast<void*>(&onSpeakers))) {
        mem::logf("Rewind: speaker direction guard unavailable");
    }
    if (sz > kInZoneFault + sizeof(kSigInZoneFault) &&
        mem::checkPrologue(kInZoneFault, kSigInZoneFault, sizeof(kSigInZoneFault))) {
        g_faultFilterInstalled = mem::registerFaultFilter(&onInZoneFault);
    }
    if (!g_faultFilterInstalled) {
        mem::logf("Rewind: cloth zone fault guard unavailable");
    }

    const bool bulletOk = g_bulletHook.installRva(kBulletDtor, kSigBulletDtor, sizeof(kSigBulletDtor),
                                                  reinterpret_cast<void*>(&onBulletDtor));
    if (!bulletOk) {
        mem::logf("Rewind: bullet dtor hook unavailable");
    }
    return bulletOk;
}

void uninstall() {
    g_swapAtOnce.store(false, std::memory_order_release);
    if (g_faultFilterInstalled) {
        mem::unregisterFaultFilter(&onInZoneFault);
        g_faultFilterInstalled = false;
    }
    g_bulletHook.remove();
    g_speakersHook.remove();
    g_standInHook.remove();
    g_pieceHook.remove();
    g_gameBase.store(0, std::memory_order_release);
    resetPrologueCache();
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

int around(int kind, const Vector3& here, float radius, Near* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    GamePool pool{};
    if (img == 0 || !hasHandleAndPlace(img, sz) || !readPool(img, sz, kind, &pool)) {
        return aroundFallback(kind, here, radius, out, cap);
    }

    const bool direct = useDirectRead();
    if (!direct && !readSlotsBulk(pool, g_slotBuf)) {
        return aroundFallback(kind, here, radius, out, cap);
    }

    const float radiusSq = radius * radius;
    const int allowance = (kind == vh::kWorldVehicles) ? makeAllowance(img, sz) : 0;
    g_pending.clear();
    if (allowance > 0) {
        if (g_pending.capacity() < pool.capacity) g_pending.reserve(std::min<uint32_t>(pool.capacity, 512u));
        g_pending.resize(pool.capacity);
    }

    const uint32_t* slots = direct ? pool.slots : g_slotBuf.data();
    PendingNear* pendingData = (allowance > 0) ? g_pending.data() : nullptr;
    const uint32_t pendingCap = (allowance > 0) ? static_cast<uint32_t>(g_pending.size()) : 0u;
    int found = 0;
    uint32_t pendingCount = 0;
    uint32_t nextIdx = 0;

    while (nextIdx < pool.capacity && found < cap) {
        const bool ok = mem::guardedCall([&]() noexcept {
            for (; nextIdx < pool.capacity && found < cap; ) {
                const uint32_t i = nextIdx++;
                if ((slots[i] & pool.mask) != pool.mask) continue;

                uint8_t* item = pool.items + static_cast<size_t>(i) * pool.stride;
                float d2 = 0.0f;
                if (!placeOfUnsafe(img, item, kind, here, radiusSq, &d2)) continue;

                Entity e;
                if (handleOfUnsafe(img, item, kHandleFind, &e)) {
                    out[found++] = Near{e, d2};
                } else if (pendingData != nullptr && pendingCount < pendingCap) {
                    pendingData[pendingCount++] = PendingNear{item, d2};
                }
            }
        });
        (void)ok;  // On fault, nextIdx already advanced past the faulting slot.
    }

    if (pendingCount > 0 && found < cap) {
        g_pending.resize(pendingCount);
        const size_t want = std::min<size_t>(pendingCount, static_cast<size_t>(allowance));
        std::partial_sort(g_pending.begin(), g_pending.begin() + static_cast<ptrdiff_t>(want), g_pending.end(),
                          [](const PendingNear& a, const PendingNear& b) { return a.distSq < b.distSq; });
        int madeDelta = 0;
        size_t pi = 0;
        while (pi < want && found < cap && madeDelta < allowance) {
            mem::guardedCall([&]() noexcept {
                for (; pi < want && found < cap && madeDelta < allowance; ) {
                    const size_t idx = pi++;
                    Entity e;
                    if (!handleOfUnsafe(img, g_pending[idx].item, kHandleMake, &e)) continue;
                    out[found++] = Near{e, g_pending[idx].distSq};
                    ++madeDelta;
                }
            });
        }
        if (madeDelta > 0) {
            g_made.fetch_add(madeDelta, std::memory_order_relaxed);
        }
    }
    return found;
}

int movedObjects(const Vector3& here, float radius, double clock, Moved* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    GamePool pool{};
    if (img == 0 || !hasHandleAndPlace(img, sz) || !readPool(img, sz, vh::kWorldObjects, &pool)) {
        return 0;
    }

    const bool direct = useDirectRead();
    if (!direct && !readSlotsBulk(pool, g_slotBuf)) {
        return 0;
    }

    const bool followed = (g_lastLooked >= 0.0 && clock > g_lastLooked && (clock - g_lastLooked) < 0.5);
    if (clock < g_lastLooked) {
        for (ObjectTrack& tr : g_lastObjects) {
            tr.around = false;
        }
    }
    g_lastLooked = clock;
    g_lastObjects.resize(pool.capacity);

    const int parentsCap = std::max(cap, 64);
    g_parentsToEmit.resize(static_cast<size_t>(parentsCap));

    const bool canResolve = hasFragRefFns(img, sz);
    const bool canFix = hasFragFixFns(img, sz);
    const int allowance = makeAllowance(img, sz);
    const float radiusSq = radius * radius;
    const float parentRadiusSq = (radius * 1.5f) * (radius * 1.5f);

    const uint32_t* slots = direct ? pool.slots : g_slotBuf.data();
    ObjectTrack* lastObjs = g_lastObjects.data();
    uint8_t** parentsBuf = g_parentsToEmit.data();
    int found = 0;
    int made = 0;
    int madeDelta = 0;
    int parentsCount = 0;
    uint32_t nextIdx = 0;

    // Batched guarded scan: 1 setjmp for the entire pool under normal execution; skips only the faulting slot if a fault occurs.
    while (nextIdx < pool.capacity) {
        mem::guardedCall([&]() noexcept {
            for (; nextIdx < pool.capacity; ) {
                const uint32_t i = nextIdx++;
                const uint32_t flags = slots[i];
                if ((flags & pool.mask) != pool.mask) {
                    lastObjs[i] = ObjectTrack{};
                    continue;
                }

                uint8_t* item = pool.items + static_cast<size_t>(i) * pool.stride;
                const ObjectTrack before = lastObjs[i];
                alignas(16) float at[4]{};
                float mat[12]{};
                uint16_t broken = 0;
                bool isFrag = false;
                const bool isAround = looseAtUnsafe(img, item, here, radiusSq, canFix, at, mat, &broken, &isFrag);

                ObjectTrack cur{};
                cur.slot = flags;
                cur.around = isAround;
                cur.broken = broken;
                cur.groups = isAround ? fragGroupsUnsafe(item) : static_cast<int16_t>(-1);
                if (cur.groups < 0 && before.slot == flags) {
                    cur.groups = before.groups;
                }
                cur.x = at[0];
                cur.y = at[1];
                cur.z = at[2];
                if (isAround) {
                    std::memcpy(cur.mat, mat, sizeof(mat));
                }
                cur.born = (before.slot == flags) ? before.born : (followed ? clock : -1.0);
                lastObjs[i] = cur;

                if (!isAround) continue;
                const bool hangs = attachedUnsafe(img, item, &lastObjs[i].on, &lastObjs[i].mount);
                if (hangs || found >= cap) continue;

                const bool freshSlot = !before.around || before.slot != flags;
                if (freshSlot) {
                    if (!followed || (!isFrag && broken == 0)) continue;
                    bool isNew = false;
                    if (!resolveOneUnsafe(img, item, vh::kWorldObjects, here, radiusSq, made < allowance,
                                          &out[found].e, &isNew)) {
                        lastObjs[i] = before;
                        continue;
                    }
                    out[found].before = Vector3{at[0], at[1], at[2], 0.0f};
                    out[found].beforeRot = eulerFromMatrix(mat);
                    out[found].born = isFrag ? clock : -1.0;
                    out[found].broken = isFrag ? broken : static_cast<uint16_t>(0);
                    out[found].groups = -1;
                    out[found].mount = Mount{};
                    out[found].isFragment = isFrag;
                    out[found].owner = Entity{};
                    out[found].ownerRef = kNoRef;
                    if (isFrag) {
                        resolveFragParentUnsafe(img, item, canResolve, allowance, made, madeDelta,
                                                out[found], parentsBuf, parentsCount, parentsCap);
                    }
                    ++found;
                    if (isNew) {
                        ++made;
                        ++madeDelta;
                    }
                    continue;
                }

                const float dx = at[0] - before.x;
                const float dy = at[1] - before.y;
                const float dz = at[2] - before.z;
                const bool posMoved = (dx * dx + dy * dy + dz * dz) >= (0.015f * 0.015f);
                const bool rotMoved = basisTurned(before.mat, mat);
                const bool brokeMore = (broken > before.broken) || lostGroups(before.groups, lastObjs[i].groups);
                const bool unmounted = (before.on != nullptr);
                if (!unmounted && !brokeMore && !posMoved && !rotMoved) continue;

                bool isNew = false;
                if (!resolveOneUnsafe(img, item, vh::kWorldObjects, here, radiusSq, made < allowance,
                                      &out[found].e, &isNew)) {
                    lastObjs[i] = before;
                    continue;
                }
                out[found].before = Vector3{before.x, before.y, before.z, 0.0f};
                out[found].beforeRot = eulerFromMatrix(before.mat);
                out[found].born = isFrag ? before.born : ((before.born >= 0.0) ? before.born : -1.0);
                out[found].broken = before.broken;
                out[found].groups = before.groups;
                out[found].mount = Mount{};
                out[found].isFragment = isFrag;
                out[found].owner = Entity{};
                out[found].ownerRef = kNoRef;
                if (isFrag) {
                    resolveFragParentUnsafe(img, item, canResolve, allowance, made, madeDelta,
                                            out[found], parentsBuf, parentsCount, parentsCap);
                }
                if (before.on != nullptr && followed) {
                    bool gotHolder = handleOfUnsafe(img, before.on, kHandleFind, &out[found].mount.on);
                    if (!gotHolder && made < allowance &&
                        handleOfUnsafe(img, before.on, kHandleMake, &out[found].mount.on)) {
                        gotHolder = true;
                        ++made;
                        ++madeDelta;
                    }
                    if (gotHolder) {
                        out[found].mount.bone = before.mount.bone;
                        out[found].mount.pos = before.mount.pos;
                        out[found].mount.rot = before.mount.rot;
                    }
                }
                ++found;
                if (isNew) {
                    ++made;
                    ++madeDelta;
                }
            }
        });
    }

    if (parentsCount > 0 && found < cap) {
        const uintptr_t itemsBase = reinterpret_cast<uintptr_t>(pool.items);
        int pi = 0;
        while (pi < parentsCount && found < cap) {
            mem::guardedCall([&]() noexcept {
                for (; pi < parentsCount && found < cap; ) {
                    uint8_t* ownerEnt = parentsBuf[pi++];
                    const uintptr_t ownerAddr = reinterpret_cast<uintptr_t>(ownerEnt);
                    if (ownerAddr < itemsBase) continue;
                    const size_t diff = static_cast<size_t>(ownerAddr - itemsBase);
                    if (diff % pool.stride != 0) continue;
                    const uint32_t idx = static_cast<uint32_t>(diff / pool.stride);
                    if (idx >= pool.capacity) continue;

                    const uint32_t flags = slots[idx];
                    if ((flags & pool.mask) != pool.mask) continue;

                    Entity pe;
                    if (!handleOfUnsafe(img, ownerEnt, kHandleFind, &pe)) {
                        if (made >= allowance || !handleOfUnsafe(img, ownerEnt, kHandleMake, &pe)) continue;
                        ++made;
                        ++madeDelta;
                    }
                    bool dup = false;
                    for (int k = 0; k < found; ++k) {
                        if (out[k].e == pe) {
                            dup = true;
                            break;
                        }
                    }
                    if (dup) continue;

                    alignas(16) float at[4]{};
                    float mat[12]{};
                    uint16_t broken = 0;
                    bool isFrag = false;
                    if (!looseAtUnsafe(img, ownerEnt, here, parentRadiusSq, canFix, at, mat, &broken, &isFrag)) {
                        continue;
                    }

                    const bool haveLast = lastObjs[idx].around && lastObjs[idx].slot == flags;
                    out[found].e = pe;
                    out[found].before = haveLast
                                            ? Vector3{lastObjs[idx].x, lastObjs[idx].y, lastObjs[idx].z, 0.0f}
                                            : Vector3{at[0], at[1], at[2], 0.0f};
                    out[found].beforeRot = eulerFromMatrix(haveLast ? lastObjs[idx].mat : mat);
                    out[found].born = -1.0;
                    out[found].broken = 0;
                    out[found].groups = -1;
                    out[found].mount = Mount{};
                    out[found].isFragment = false;
                    out[found].owner = Entity{};
                    out[found].ownerRef = kNoRef;
                    ++found;
                }
            });
        }
    }

    if (madeDelta > 0) {
        g_made.fetch_add(madeDelta, std::memory_order_relaxed);
    }
    return found;
}

int objectBrokenCount(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz)) return -1;
    const bool canFix = hasFragFixFns(img, sz);
    int result = 0;
    mem::guardedCall([img, &e, canFix, &result]() noexcept {
        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item == nullptr || item[kEntType] != 4) return;
        const uint16_t bent = bentUnsafe(img, item, canFix) ? 1u : 0u;
        result = static_cast<int>(fragBrokenCountUnsafe(item) + bent);
    });
    return result;
}

int16_t objectGroups(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz)) return -1;
    int16_t result = -1;
    mem::guardedCall([img, &e, &result]() noexcept {
        const uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item != nullptr && item[kEntType] == 4) {
            result = fragGroupsUnsafe(item);
        }
    });
    return result;
}

void showBroken(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasMaskRead(img, sz)) {
        return;
    }
    mem::guardedCall([img, &e]() noexcept {
        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item == nullptr || item[kEntType] != 4) return;
        void* exts = reinterpret_cast<ExtensionsOfFn>(img + kExtensionsOf)(item);
        if (exts == nullptr) return;
        const uint32_t hiddenId = loadPod<uint32_t>(reinterpret_cast<const void*>(img + kHiddenId));
        const uint8_t* hidden = reinterpret_cast<FindExtFn>(img + kFindExtension)(exts, hiddenId);
        if (hidden == nullptr) return;
        const uint32_t mask = loadPod<uint32_t>(hidden + kHiddenMaskOff);
        const uintptr_t vtbl = loadPod<uintptr_t>(item);
        if (!vh::isValidGamePtr(vtbl)) return;
        const SetVisFn setVis = loadPod<SetVisFn>(reinterpret_cast<const void*>(vtbl + kSetVisibleVtbl));
        if (setVis == nullptr) return;
        for (int reason = 0; reason < 32; ++reason) {
            if (((mask >> reason) & 1u) == 0u) {
                setVis(item, reason, true, false);
            }
        }
    });
}

void resetObjectSkeleton(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasFragFixFns(img, sz)) return;
    mem::guardedCall([img, &e]() noexcept {
        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item != nullptr && item[kEntType] == 4) {
            resetSkeletonUnsafe(img, item);
        }
    });
}

bool fragmentOwner(const Entity& e, Entity* outOwner, uint32_t* outRef) {
    if (outOwner != nullptr) *outOwner = Entity{};
    if (outRef != nullptr) *outRef = kNoRef;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasFragRefFns(img, sz)) return false;

    uint8_t* item = nullptr;
    mem::guardedCall([img, &e, &item]() noexcept {
        uint8_t* ent = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (ent != nullptr && ent[kEntType] == 4) {
            item = ent;
        }
    });
    if (item == nullptr) return false;

    uint32_t ref = kNoRef;
    uint8_t* ownerEnt = fragParentRaw(img, item, true, &ref);
    if (ref == kNoRef) return false;
    if (outRef != nullptr) *outRef = ref;
    if (outOwner != nullptr && hasHandleAndPlace(img, sz) && ownerEnt != nullptr) {
        const uint8_t otype = entityTypeRaw(ownerEnt);
        if (otype == 2 || otype == 4) {
            handleOfRaw(img, ownerEnt, kHandleFind, outOwner);
        }
    }
    return true;
}

bool setVisible(const Entity& e, int reason, bool visible, bool networked) {
    if (reason < 0 || reason >= 32) return false;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz)) return false;
    bool called = false;
    const bool ok = mem::guardedCall([img, &e, reason, visible, networked, &called]() noexcept {
        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item == nullptr) return;
        const uintptr_t vtbl = loadPod<uintptr_t>(item);
        if (!vh::isValidGamePtr(vtbl)) return;
        const SetVisFn fn = loadPod<SetVisFn>(reinterpret_cast<const void*>(vtbl + kSetVisibleVtbl));
        if (fn == nullptr) return;
        fn(item, reason, visible, networked);
        called = true;
    });
    return ok && called;
}

bool fixEntityByRef(uint32_t packedRef) {
    if ((packedRef & kNoRef) == kNoRef) return false;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasFragRefFns(img, sz) || !hasFragFixFns(img, sz)) return false;
    bool fixed = false;
    const bool ok = mem::guardedCall([img, packedRef, &fixed]() noexcept {
        uint8_t* ent = reinterpret_cast<ResolveRefFn>(img + kResolveRef)(packedRef);
        if (ent == nullptr || (loadPod<uint32_t>(ent + kObjFlags) & kObjFragBit) == 0u) return;
        if (fragBrokenCountUnsafe(ent) == 0u) return;
        reinterpret_cast<FixFragFn>(img + kFixFrag)(ent);
        resetSkeletonUnsafe(img, ent);
        fixed = true;
    });
    return ok && fixed;
}

int projectiles(const Vector3& here, float radius, Entity* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasHandleAndPlace(img, sz) || !hasProjectilePoolRef(img, sz)) {
        return 0;
    }

    GamePool pool{};
    if (!readPoolAt(img, sz, kProjectilePool, &pool)) return 0;

    const bool direct = useDirectRead();
    if (!direct && !readSlotsBulk(pool, g_slotBuf)) return 0;

    const float radiusSq = radius * radius;
    const int allowance = makeAllowance(img, sz);
    const uint32_t* slots = direct ? pool.slots : g_slotBuf.data();
    int found = 0;
    int madeDelta = 0;
    uint32_t nextIdx = 0;

    while (nextIdx < pool.capacity && found < cap) {
        mem::guardedCall([&]() noexcept {
            for (; nextIdx < pool.capacity && found < cap; ) {
                const uint32_t i = nextIdx++;
                if ((slots[i] & pool.mask) != pool.mask) continue;
                const uint8_t* slotItem = pool.items + static_cast<size_t>(i) * pool.stride;
                const uintptr_t rawEnt = loadPod<uintptr_t>(slotItem + 8u);
                uint8_t* ent = reinterpret_cast<uint8_t*>(rawEnt & ~uintptr_t(0xFu));
                if (ent == nullptr) continue;

                float d2 = 0.0f;
                if (!placeOfUnsafe(img, ent, vh::kWorldObjects, here, radiusSq, &d2)) continue;
                Entity e;
                if (handleOfUnsafe(img, ent, kHandleFind, &e)) {
                    out[found++] = e;
                } else if (madeDelta < allowance && handleOfUnsafe(img, ent, kHandleMake, &e)) {
                    out[found++] = e;
                    ++madeDelta;
                }
            }
        });
    }
    if (madeDelta > 0) {
        g_made.fetch_add(madeDelta, std::memory_order_relaxed);
    }
    return found;
}

int bullets(const Vector3& here, float radius, BulletSeg* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    const float radiusSq = radius * radius;
    int found = 0;

    {
        g_drainedBullets.clear();
        {
            mem::CritGuard lock(g_bulletLock);
            g_drainedBullets.swap(g_capturedBullets);
        }
        for (const BulletSeg& seg : g_drainedBullets) {
            if (found >= cap) break;
            const float dx = seg.start.x - here.x;
            const float dy = seg.start.y - here.y;
            const float dz = seg.start.z - here.z;
            if (dx * dx + dy * dy + dz * dz <= radiusSq) {
                out[found++] = seg;
            }
        }
    }

    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (found >= cap || !hasBulletRef(img, sz)) {
        return found;
    }

    int count = 0;
    uint8_t* list[256]{};
    if (useDirectRead()) {
        const bool ok = mem::guardedCall([img, &count, &list]() noexcept {
            std::memcpy(&count, reinterpret_cast<const void*>(img + kBulletCount), sizeof(count));
            if (count <= 0) return;
            if (count > 256) count = 256;
            std::memcpy(list, reinterpret_cast<const void*>(img + kBulletList),
                        static_cast<size_t>(count) * sizeof(uint8_t*));
        });
        if (!ok || count <= 0) return found;
    } else {
        if (!mem::readVal<int>(img + kBulletCount, count) || count <= 0) return found;
        if (count > 256) count = 256;
        if (!mem::readBytes(reinterpret_cast<const void*>(img + kBulletList), list,
                            static_cast<size_t>(count) * sizeof(uint8_t*))) {
            return found;
        }
    }

    int bi = 0;
    while (bi < count && found < cap) {
        mem::guardedCall([&]() noexcept {
            for (; bi < count && found < cap; ) {
                BulletSeg tmp[16]{};
                const int n = extractBulletSegsUnsafe(list[bi++], tmp, 16);
                for (int r = 0; r < n && found < cap; ++r) {
                    const float dx = tmp[r].start.x - here.x;
                    const float dy = tmp[r].start.y - here.y;
                    const float dz = tmp[r].start.z - here.z;
                    if (dx * dx + dy * dy + dz * dz <= radiusSq) {
                        out[found++] = tmp[r];
                    }
                }
            }
        });
    }
    return found;
}

float* railSpeed(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasTrainOf(img, sz)) {
        return nullptr;
    }
    float* result = nullptr;
    mem::guardedCall([img, &e, &result]() noexcept {
        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item == nullptr || item[kEntType] != 2) return;
        const uint8_t vtype = item[kVehicleType];
        if (vtype < 12 || vtype > 14) return;
        uint8_t* train = reinterpret_cast<CompOfKeyFn>(img + kTrainOf)(loadPod<uint32_t>(item + kEntEcsKey));
        if (train != nullptr) {
            result = reinterpret_cast<float*>(train + kRailSpeedsOff);
        }
    });
    return result;
}

void swapStandInsAtOnce(bool on) {
    g_swapAtOnce.store(on, std::memory_order_release);
}

bool engineOn(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasEngineOf(img, sz)) {
        return false;
    }
    bool on = false;
    mem::guardedCall([img, &e, &on]() noexcept {
        const uint8_t* comp = engineCompUnsafe(img, &e);
        if (comp != nullptr && (comp[kEngineFlagsOff] & (4u | 8u)) != 0u) {
            on = true;
        }
    });
    return on;
}

float fuel(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasEngineOf(img, sz)) {
        return -1.0f;
    }
    float result = -1.0f;
    mem::guardedCall([img, &e, &result]() noexcept { result = fuelUnsafe(engineCompUnsafe(img, &e)); });
    return result;
}

uint32_t mendEngine(const Entity& e, float targetFuel) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasEngineOf(img, sz) || !hasDriveableOf(img, sz)) {
        return 0;
    }
    uint32_t lifted = 0;
    mem::guardedCall([img, &e, targetFuel, &lifted]() noexcept {
        uint8_t* comp = engineCompUnsafe(img, &e);
        if (comp != nullptr) {
            const uint32_t engines = loadPod<uint32_t>(comp + kEngineCountOff);
            const uint32_t tanks = loadPod<uint32_t>(comp + kTankCountOff);
            uint8_t* engineArr = loadPod<uint8_t*>(comp + kEnginesOff);
            uint8_t* tankArr = loadPod<uint8_t*>(comp + kTanksOff);
            if (engineArr != nullptr && engines <= 8u) {
                for (uint32_t i = 0; i < engines; ++i) {
                    engineArr[static_cast<size_t>(i) * kEngineStride + kEngineDeadOff] = 0u;
                }
            }
            if (tankArr != nullptr && tanks <= 8u) {
                const float curFuel = fuelUnsafe(comp);
                float missing = targetFuel - curFuel;
                for (uint32_t i = 0; i < tanks && missing > 0.0f; ++i) {
                    uint8_t* t = tankArr + static_cast<size_t>(i) * kTankStride;
                    const float cap = loadPod<float>(t);
                    float level = loadPod<float>(t + 4u);
                    const float add = std::min(missing, cap - level);
                    if (add > 0.0f) {
                        level += add;
                        storePod<float>(t + 4u, level);
                        missing -= add;
                    }
                }
            }
        }

        uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item == nullptr || item[kEntType] != 2) return;
        uint8_t* drv = reinterpret_cast<CompOfKeyFn>(img + kDriveableOf)(loadPod<uint32_t>(item + kEntEcsKey));
        if (drv == nullptr || drv[kReasonsKeptOff] != 1u) return;

        uint32_t toCome = loadPod<uint32_t>(drv + kReasonsToComeOff);
        toCome &= ~kEngineReasonsMask;
        storePod<uint32_t>(drv + kReasonsToComeOff, toCome);

        uint32_t reasons = loadPod<uint32_t>(drv + kReasonsOff);
        const uint32_t cleared = reasons & kNoStartMask;
        if (cleared == 0u) return;
        reasons &= ~kNoStartMask;
        storePod<uint32_t>(drv + kReasonsOff, reasons);
        storePod<uint32_t>(drv + kFirstReasonOff, kNoReasonVal);
        lifted = cleared;
    });
    return lifted;
}

bool hasDriveable(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasDriveableOf(img, sz)) {
        return false;
    }
    bool has = false;
    mem::guardedCall([img, &e, &has]() noexcept {
        const uint8_t* item = reinterpret_cast<EntityOfFn>(img + kEntityOf)(&e);
        if (item != nullptr && item[kEntType] == 2) {
            has = reinterpret_cast<CompOfKeyFn>(img + kDriveableOf)(loadPod<uint32_t>(item + kEntEcsKey)) != nullptr;
        }
    });
    return has;
}

static bool hasLightsFns(uintptr_t img, size_t sz) noexcept {
    if (!hasEntityOf(img, sz)) return false;
    return cachedCheck(g_pcache.lightsFns, img, sz, []() noexcept {
        return mem::checkPrologue(kLightsOf, kSigLightsOf, sizeof(kSigLightsOf)) &&
               mem::checkPrologue(kLightGroup, kSigLightGroup, sizeof(kSigLightGroup)) &&
               mem::checkPrologue(kSetLights, kSigSetLights, sizeof(kSigSetLights));
    });
}

bool lightsOn(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasLightsFns(img, sz)) return false;
    bool on = false;
    mem::guardedCall([img, &e, &on]() noexcept {
        const uint8_t* lights = lightsCompUnsafe(img, &e);
        const uint32_t group = reinterpret_cast<LightGroupFn>(img + kLightGroup)(static_cast<uint32_t>(kHeadlightsHash));
        if (lights != nullptr && group < 64u) {
            on = ((loadPod<uint64_t>(lights + kGroupsOnOff) >> group) & 1ull) != 0ull;
        }
    });
    return on;
}

bool hasLights(const Entity& e) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasLightsFns(img, sz)) return true;
    bool ready = true;
    mem::guardedCall([img, &e, &ready]() noexcept {
        const uint8_t* lights = lightsCompUnsafe(img, &e);
        ready = (lights == nullptr) || (loadPod<uint32_t>(lights + kGroupCountOff) != 0u);
    });
    return ready;
}

void setLights(const Entity& e, bool on, bool keep) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasLightsFns(img, sz)) return;
    mem::guardedCall([img, &e, on, keep]() noexcept {
        uint8_t* lights = lightsCompUnsafe(img, &e);
        if (lights == nullptr) return;
        alignas(16) uint8_t cb[0x70]{};
        const uint64_t groupHash = kHeadlightsHash;
        reinterpret_cast<SetLightsFn>(img + kSetLights)(
            lights, &groupHash, 4u, on ? 1u : 0u, 1u, keep ? 1u : 0u, 0u, 0u, cb, 0u);
    });
}

std::vector<uint32_t> partsOf(const Entity& car) {
    uint32_t parts[256]{};
    const int n = std::clamp(vh::getVehicleParts(car, parts, 256), 0, 256);
    return std::vector<uint32_t>(parts, parts + n);
}

void dress(const Entity& made, const std::vector<uint32_t>& parts) {
    const ULONGLONG deadline = GetTickCount64() + 1500ull;
    while (nat::ENTITY::DOES_ENTITY_EXIST(made) && !hasLights(made) && GetTickCount64() < deadline) {
        vh::wait(0);
    }
    if (parts.empty() || !nat::ENTITY::DOES_ENTITY_EXIST(made)) return;
    const std::vector<uint32_t> current = partsOf(made);
    const auto contains = [](const std::vector<uint32_t>& list, uint32_t p) {
        return std::find(list.begin(), list.end(), p) != list.end();
    };
    // Index 0 is the vehicle body part; leave it untouched so plain-spawned police/taxi bodies remain visible.
    for (size_t i = 1; i < current.size(); ++i) {
        if (!contains(parts, current[i])) {
            vh::removeVehiclePart(made, current[i]);
        }
    }
    for (size_t i = 1; i < parts.size(); ++i) {
        if (!contains(current, parts[i])) {
            vh::addVehiclePart(made, parts[i]);
        }
    }
}

int readWheels(const Entity& e, WheelState* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasWheelComp(img, sz)) {
        return 0;
    }
    int count = 0;
    mem::guardedCall([img, &e, out, cap, &count]() noexcept {
        uint8_t* wc = wheelCompUnsafe(img, &e);
        if (wc == nullptr) return;
        const int n = loadPod<int>(wc + kWheelCountOff);
        uint8_t* const* arr = loadPod<uint8_t* const*>(wc + kWheelArrayOff);
        if (n <= 0 || n > 16 || arr == nullptr) return;
        const int take = std::min(n, cap);
        for (int i = 0; i < take; ++i) {
            const uint8_t* w = arr[i];
            if (w == nullptr) return;
            const float spin = loadPod<float>(w + kWheelSpinOff);
            const float speed = loadPod<float>(w + kWheelSpeedOff);
            if (!std::isfinite(spin) || !std::isfinite(speed)) return;
            out[i] = WheelState{spin, speed};
        }
        count = take;
    });
    return count;
}

void writeWheels(const Entity& e, const WheelState* in, int count, bool writeSpeed) {
    if (in == nullptr || count <= 0) return;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (!hasEntityOf(img, sz) || !hasWheelComp(img, sz)) {
        return;
    }
    mem::guardedCall([img, &e, in, count, writeSpeed]() noexcept {
        uint8_t* wc = wheelCompUnsafe(img, &e);
        if (wc == nullptr) return;
        const int n = loadPod<int>(wc + kWheelCountOff);
        uint8_t* const* arr = loadPod<uint8_t* const*>(wc + kWheelArrayOff);
        if (n <= 0 || n > 16 || arr == nullptr) return;
        const int take = std::min(n, count);
        for (int i = 0; i < take; ++i) {
            uint8_t* w = arr[i];
            if (w == nullptr) continue;
            storePod<float>(w + kWheelSpinOff, in[i].spin);
            if (writeSpeed) {
                storePod<float>(w + kWheelSpeedOff, in[i].speed);
            }
        }
    });
}

int screenEffects(uint32_t* out, int cap) {
    if (out == nullptr || cap <= 0) return 0;
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    if (img == 0 || sz <= kEffectsEnd) return 0;

    int found = 0;
    const uintptr_t endSentinel = img + kEffectsEnd;
    mem::guardedCall([img, endSentinel, out, cap, &found]() noexcept {
        const uint8_t* fx = loadPod<const uint8_t*>(reinterpret_cast<const void*>(img + kEffects));
        while (fx != nullptr && reinterpret_cast<uintptr_t>(fx) != endSentinel && found < cap) {
            const uintptr_t p1 = loadPod<uintptr_t>(fx);
            if (!vh::isValidGamePtr(p1)) break;
            const uintptr_t p2 = loadPod<uintptr_t>(reinterpret_cast<const void*>(p1));
            if (!vh::isValidGamePtr(p2)) break;
            out[found++] = loadPod<uint32_t>(reinterpret_cast<const void*>(p2));
            fx = loadPod<const uint8_t*>(fx + kEffectNext);
        }
    });
    return found;
}

void rememberMarks(double clock) {
    static GroundMark scratch[kMaxMarks];
    int n = 0;
    eachMark([&](float x, float y, float z, float age) noexcept {
        if (n < static_cast<int>(kMaxMarks)) {
            scratch[n++] = GroundMark{x, y, z, clock - age};
        }
        return false;
    });
    g_marks.assign(scratch, scratch + n);
}

int undoMarks(double cursor) {
    return eachMark([&](float x, float y, float z, float) noexcept {
        return markUndone(g_marks, x, y, z, cursor);
    });
}

void watchBurns(double clock) {
    const double stamp = g_burnsKnown ? clock : -1.0;
    eachBurn([stamp](uint8_t*, Burn& b, uint16_t made) noexcept {
        seeBurn(b, made, stamp);
    });
    g_burnsKnown = true;
}

int undoBurns(double cursor, const std::vector<Vector3>* aroundPts, float radius) {
    int undone = 0;
    const float radiusSq = radius * radius;
    eachBurn([&](uint8_t* burn, Burn& b, uint16_t made) noexcept {
        float pos[3]{};
        std::memcpy(pos, burn + kBurnPlace, sizeof(pos));
        if (pos[2] == kSunkZ || !burnUndone(b, made, cursor)) return;
        bool wanted = (aroundPts == nullptr);
        if (!wanted) {
            for (const Vector3& pt : *aroundPts) {
                const float dx = pos[0] - pt.x;
                const float dy = pos[1] - pt.y;
                const float dz = pos[2] - pt.z;
                if (dx * dx + dy * dy + dz * dz <= radiusSq) {
                    wanted = true;
                    break;
                }
            }
        }
        if (!wanted) return;
        storePod<float>(burn + kBurnPlace + 8u, kSunkZ);
        storePod<float>(burn + kBurnBounds + 8u, kSunkZ);
        ++undone;
    });
    return undone;
}

bool handlePool(int* used, int* capacity) {
    size_t sz = 0;
    const uintptr_t img = supportedGame(&sz);
    GamePool hp{};
    if (img == 0 || !readHandlePool(img, sz, &hp)) return false;
    if (used != nullptr) *used = static_cast<int>(hp.used);
    if (capacity != nullptr) *capacity = static_cast<int>(hp.capacity);
    return true;
}

int handlesMade() { return g_made.load(std::memory_order_relaxed); }
int badSounds() { return g_badSounds.exchange(0, std::memory_order_relaxed); }
int badCloth() { return g_badCloth.exchange(0, std::memory_order_relaxed); }

}  // namespace rw::world
