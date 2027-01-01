#include "particles.h"

#include <algorithm>
#include <atomic>
#include <bitset>
#include <chrono>
#include <cstring>
#include <deque>
#include <unordered_map>
#include <vector>

#include "game_mem.h"

namespace rw::particles {
namespace {

// Build 1.0.2.1 (1794606036) particle cloud & effect RVAs.
constexpr uintptr_t kShowRva = 0x51259D0;
constexpr uintptr_t kSeeRva = 0x5125A50;
constexpr uintptr_t kDrawRva = 0x50E1E20;
constexpr uintptr_t kModulesRva = 0x126950;

constexpr uintptr_t kSpawnRva = 0x4EBD500;
constexpr uintptr_t kUpdateRva = 0x4FD2F00;
constexpr uintptr_t kBirthRva = 0x4AD8E20;
constexpr uintptr_t kEffectRva = 0x511D60;
constexpr uintptr_t kDestroyRva = 0x397570;
constexpr uintptr_t kMakeRva = 0x17F570;

constexpr uintptr_t kRequestRva = 0x4EBD530;
constexpr uintptr_t kAppendRva = 0x4FD37C0;
constexpr uintptr_t kFillRva = 0x55A5BA0;
constexpr uintptr_t kKillRva = 0x397460;
constexpr uintptr_t kStopRva = 0x70C80;
constexpr uintptr_t kCloudOfRva = 0x4ED1510;

// Global tables.
constexpr uintptr_t kBuffersRva = 0x6DCC390;
constexpr uintptr_t kLastListRva = 0x6DCC3A0;
constexpr uintptr_t kThisListRva = 0x6DCC3A4;
constexpr uintptr_t kCloudPoolRva = 0xA92EA40;
constexpr uintptr_t kCloudGensRva = 0xA92EA28;
constexpr uintptr_t kEffectPoolRva = 0xA92EA38;
constexpr uintptr_t kEffectGensRva = 0xA92EA20;

// Prologue checks.
constexpr uint8_t kShowPrologue[8] = {0x48, 0x8B, 0x05, 0xD9, 0xE0, 0x81, 0x05, 0x0F};
constexpr uint8_t kSeePrologue[7] = {0x48, 0x83, 0xEC, 0x48, 0x48, 0x83, 0x3D};
constexpr uint8_t kDrawPrologue[12] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kModulesPrologue[12] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0x48, 0x81};
constexpr uint8_t kSpawnPrologue[12] = {0x56, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x89, 0xCE, 0x45, 0x84, 0xC9, 0x75};
constexpr uint8_t kUpdatePrologue[12] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kBirthPrologue[12] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kEffectPrologue[12] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kDestroyPrologue[12] = {0x56, 0x48, 0x83, 0xEC, 0x40, 0x31, 0xC0, 0x48, 0x89, 0xCE, 0x48, 0x89};
constexpr uint8_t kMakePrologue[12] = {0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x85, 0xC9, 0x0F, 0x84};

// Struct offsets & capacities.
constexpr size_t kCloudSize = 0x590;
constexpr size_t kCloudRuleOff = 0x90;
constexpr size_t kCloudPlaceOff = 0x230;
constexpr size_t kCloudBoxOff = 0x240;
constexpr size_t kCloudTypeOff = 0x380;
constexpr size_t kCloudListOff = 0x390;
constexpr size_t kCloudReservedOff = kCloudListOff + 0x18;
constexpr size_t kCloudFirstIdOff = 0x3DC;
constexpr size_t kCloudLastIdOff = 0x3E4;

constexpr size_t kPointSize = 0xB0;
constexpr size_t kPointIdOff = 0x8C;
constexpr int kMaxPoints = 5952;
constexpr int kModuleChunk = 256;

constexpr size_t kRuleCloudCountOff = 0x40;
constexpr size_t kRuleNamesOff = 0x40;
constexpr size_t kRuleGpuByteOff = 0x80;
constexpr int kMaxEffectClouds = 32;

constexpr size_t kEffectSize = 0x10A0;
constexpr size_t kEffectPoolCap = 512;
constexpr size_t kInUseBitsOff = 0x400;
constexpr size_t kEffectPhaseOff = 0x2C3;
constexpr size_t kEffectHiddenOff = 0xC57;
constexpr size_t kEffectCloudHandleBase = 0x08;
constexpr size_t kEffectCloudHandleStride = 12;

constexpr size_t kFreeEffectHeadroom = 64;
constexpr size_t kMaxHeld = 96;
constexpr size_t kHardMaxHeld = 112;
constexpr double kHistorySec = 15.5;
constexpr double kSampleIntervalSec = 1.0 / 32.0;
constexpr double kEvictProtectSec = 4.0;

struct Slice {
    size_t offset;
    size_t size;
};

// Pointer-free state slices copied verbatim per effect & cloud frame.
constexpr Slice kEffectSlices[] = {
    {0x190, 0x100},
    {0x2A0, 0x28},
    {0x2F0, 0x10},
    {0x360, 0x4},
    {0x3C0, 0x4},
    {0xC3C, 0x4},
};
constexpr size_t kPhaseStateOffset = 0x100 + (kEffectPhaseOff - 0x2A0);
static_assert(kPhaseStateOffset == 0x123, "Packed phase byte offset mismatch");

constexpr Slice kCloudSlices[] = {
    {0x60, 0x18},
    {0x200, 0x74},
    {0x3AC, 0x2C},
};

struct Point {
    uint8_t bytes[kPointSize];
};
static_assert(sizeof(Point) == kPointSize, "Particle point size must be 0xB0");

struct Vec4 {
    float v[4];
};

struct CloudFrame {
    double t = 0.0;
    std::vector<Point> points;
};

struct CloudTrack {
    uint16_t generation = 0;
    int peakPoints = 0;
    std::deque<CloudFrame> frames;
};

struct EffectFrame {
    double t = 0.0;
    std::vector<uint8_t> state;
};

struct EffectTrack {
    uint16_t generation = 0;
    bool doomed = false;
    bool undone = false;
    int shownPhase = -1;
    bool ended = false;
    double endAt = -1.0;
    double lastSeen = 0.0;
    std::deque<EffectFrame> frames;
};

struct HeldEntry {
    double since = 0.0;
    int peakPoints = 0;
    bool evict = false;
};

struct PointBatch {
    Point* first;
    int count;
};

using SpawnFn = void (*)(uint8_t* cloud, void* effect, float dt, bool paused);
using UpdateFn = void (*)(uint8_t* cloud, void* effect, void* scratch, float dt);
using EffectFn = void (*)(uint8_t* effect, float dt, void* a, void* b);
using EffectCallFn = void (*)(uint8_t* effect);
using CloudCallFn = void (*)(uint8_t* cloud);
using CloudOfFn = uint8_t* (*)(uint32_t handle);
using RequestFn = void (*)(void* list, int extra);
using AppendFn = void (*)(void* list, const void* point);
using FillFn = void (*)(void* list);
using DrawFn = void (*)(void* rule, void* effect, uint8_t* cloud, void* box);
using ModulesFn = void (*)(void* rule, void* effect, uint8_t* cloud, void* scratch,
                           float dt, PointBatch* batch, uint16_t flags, bool still);
using MakeFn = uint64_t (*)(uint8_t* rule, uint32_t owner);

uint8_t* g_game = nullptr;
rw::mem::Hook g_spawnHook{};
rw::mem::Hook g_updateHook{};
rw::mem::Hook g_birthHook{};
rw::mem::Hook g_effectHook{};
rw::mem::Hook g_destroyHook{};
rw::mem::Hook g_makeHook{};

rw::mem::CritSec g_lock{};
std::unordered_map<uint8_t*, CloudTrack> g_clouds;
std::unordered_map<uint8_t*, EffectTrack> g_effects;
std::unordered_map<uint8_t*, HeldEntry> g_held;

std::atomic<bool> g_enabled{true};
std::atomic<bool> g_hasPendingKills{false};
std::atomic<double> g_now{0.0};
std::atomic<double> g_target{0.0};
std::atomic<bool> g_rewinding{false};
std::atomic<int> g_emitters{0};
std::atomic<int> g_points{0};
std::atomic<int> g_gpu{0};
std::atomic<int> g_restored{0};
std::atomic<int> g_clipped{0};
std::atomic<int> g_evicted{0};

Stats g_last{};
size_t g_bytes = 0;
double g_worstMs = 0.0;

template <typename T>
inline T& fieldAt(void* base, size_t offset) noexcept {
    return *reinterpret_cast<T*>(static_cast<uint8_t*>(base) + offset);
}

inline void subtractFrameBytes(const CloudFrame& frame) noexcept {
    const size_t n = frame.points.size() * sizeof(Point);
    g_bytes = (n <= g_bytes) ? (g_bytes - n) : 0;
}

inline Point* bufferPoints(uint8_t* cloud, uintptr_t listIndexRva, int* outCount) noexcept {
    const int which = fieldAt<int32_t>(g_game, listIndexRva);
    if (which < 0 || which > 1) {
        *outCount = 0;
        return nullptr;
    }
    Point* poolBuf = fieldAt<Point*>(g_game, kBuffersRva + static_cast<size_t>(which) * sizeof(void*));
    if (poolBuf == nullptr) {
        *outCount = 0;
        return nullptr;
    }
    *outCount = fieldAt<int32_t>(cloud, kCloudListOff + 8 + static_cast<size_t>(which) * 4);
    const int baseIdx = fieldAt<int32_t>(cloud, kCloudListOff + static_cast<size_t>(which) * 4);
    return poolBuf + baseIdx;
}

inline const Point* prevFramePoints(uint8_t* cloud, int* outCount) noexcept {
    return bufferPoints(cloud, kLastListRva, outCount);
}

inline uint16_t cloudGeneration(uint8_t* cloud) noexcept {
    uint8_t* pool = fieldAt<uint8_t*>(g_game, kCloudPoolRva);
    const uint16_t* gens = fieldAt<const uint16_t*>(g_game, kCloudGensRva);
    if (pool == nullptr || gens == nullptr || cloud < pool) {
        return 0;
    }
    const size_t idx = static_cast<size_t>(cloud - pool) / kCloudSize;
    return gens[idx];
}

inline uint16_t effectGeneration(uint8_t* effect) noexcept {
    uint8_t* pool = fieldAt<uint8_t*>(g_game, kEffectPoolRva);
    const uint16_t* gens = fieldAt<const uint16_t*>(g_game, kEffectGensRva);
    if (pool == nullptr || gens == nullptr || effect < pool) {
        return 0;
    }
    const size_t idx = static_cast<size_t>(effect - pool) / kEffectSize;
    return gens[idx];
}

inline int effectsInUse() noexcept {
    if (g_game == nullptr) {
        return 0;
    }
    const uint8_t* gens = fieldAt<const uint8_t*>(g_game, kEffectGensRva);
    if (gens == nullptr) {
        return 0;
    }
    const auto* bits = reinterpret_cast<const uint64_t*>(gens + kInUseBitsOff);
    size_t count = 0;
    for (size_t i = 0; i < kEffectPoolCap / 64; ++i) {
        count += std::bitset<64>(bits[i]).count();
    }
    return static_cast<int>(count);
}

size_t effectSliceBytes(uint8_t* effect) noexcept {
    size_t total = 0;
    for (const Slice& s : kEffectSlices) total += s.size;
    void* rule = fieldAt<void*>(effect, 0);
    if (rule == nullptr) return total;
    const int numClouds = std::min<int>(fieldAt<uint16_t>(rule, kRuleCloudCountOff), kMaxEffectClouds);
    size_t cloudBytes = 0;
    for (const Slice& s : kCloudSlices) cloudBytes += s.size;
    return total + static_cast<size_t>(std::max(0, numClouds)) * cloudBytes;
}

template <typename Fn>
void visitEffectSlices(uint8_t* effect, Fn&& fn) {
    for (const Slice& s : kEffectSlices) {
        fn(effect + s.offset, s.size);
    }
    void* rule = fieldAt<void*>(effect, 0);
    if (rule == nullptr) {
        return;
    }
    const int numClouds = std::min<int>(fieldAt<uint16_t>(rule, kRuleCloudCountOff), kMaxEffectClouds);
    auto cloudOfFn = reinterpret_cast<CloudOfFn>(g_game + kCloudOfRva);
    for (int i = 0; i < numClouds; ++i) {
        const uint32_t handle = fieldAt<uint32_t>(effect, kEffectCloudHandleBase + static_cast<size_t>(i) * kEffectCloudHandleStride);
        uint8_t* cloud = cloudOfFn(handle);
        if (cloud != nullptr && fieldAt<int32_t>(cloud, kCloudTypeOff) == 1) {
            g_gpu.fetch_add(1, std::memory_order_relaxed);
        }
        for (const Slice& s : kCloudSlices) {
            fn(cloud != nullptr ? cloud + s.offset : nullptr, s.size);
        }
    }
}

// Caller holds g_lock.
int effectPeakPointsLocked(uint8_t* effect) noexcept {
    void* rule = fieldAt<void*>(effect, 0);
    if (rule == nullptr) {
        return 0;
    }
    const int numClouds = std::min<int>(fieldAt<uint16_t>(rule, kRuleCloudCountOff), kMaxEffectClouds);
    auto cloudOfFn = reinterpret_cast<CloudOfFn>(g_game + kCloudOfRva);
    int total = 0;
    for (int i = 0; i < numClouds; ++i) {
        const uint32_t handle = fieldAt<uint32_t>(effect, kEffectCloudHandleBase + static_cast<size_t>(i) * kEffectCloudHandleStride);
        uint8_t* cloud = cloudOfFn(handle);
        if (cloud == nullptr || fieldAt<int32_t>(cloud, kCloudTypeOff) == 1) {
            continue;
        }
        const auto it = g_clouds.find(cloud);
        if (it != g_clouds.end() && it->second.generation == cloudGeneration(cloud)) {
            total += it->second.peakPoints;
        }
    }
    return total;
}

size_t countActiveHeldLocked() noexcept {
    size_t active = 0;
    for (const auto& kv : g_held) {
        if (!kv.second.evict) {
            ++active;
        }
    }
    return active;
}

size_t dynamicHeldCapLocked() noexcept {
    const size_t used = static_cast<size_t>(std::max(0, effectsInUse()));
    const size_t held = countActiveHeldLocked();
    const size_t others = used > held ? used - held : 0;
    if (others + kFreeEffectHeadroom >= kEffectPoolCap) {
        return 0;
    }
    return std::min(kMaxHeld, kEffectPoolCap - kFreeEffectHeadroom - others);
}

// Evicts sparsest held effects first (tie-breaking by oldest `since`) when pool headroom shrinks.
void trimHeldLocked() noexcept {
    const size_t cap = dynamicHeldCapLocked();
    size_t active = countActiveHeldLocked();
    while (active > cap) {
        auto victim = g_held.end();
        for (auto it = g_held.begin(); it != g_held.end(); ++it) {
            if (it->second.evict) {
                continue;
            }
            if (victim == g_held.end() ||
                it->second.peakPoints < victim->second.peakPoints ||
                (it->second.peakPoints == victim->second.peakPoints && it->second.since < victim->second.since)) {
                victim = it;
            }
        }
        if (victim == g_held.end()) {
            break;
        }
        victim->second.evict = true;
        --active;
        g_evicted.fetch_add(1, std::memory_order_relaxed);
    }
}

// Caller holds g_lock.
const CloudFrame* lookupFrameLocked(uint8_t* cloud) noexcept {
    const auto it = g_clouds.find(cloud);
    if (it == g_clouds.end() || it->second.generation != cloudGeneration(cloud)) {
        return nullptr;
    }
    const auto& frames = it->second.frames;
    const double target = g_target.load(std::memory_order_acquire);
    const auto next = std::upper_bound(
        frames.begin(), frames.end(), target,
        [](double t, const CloudFrame& f) noexcept { return t < f.t; });
    return (next == frames.begin()) ? nullptr : &*(next - 1);
}

void recordCloud(uint8_t* cloud) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    const auto t0 = std::chrono::steady_clock::now();
    int count = 0;
    const Point* pts = prevFramePoints(cloud, &count);
    if (pts == nullptr) {
        count = 0;
    }
    count = std::clamp(count, 0, kMaxPoints);

    const double now = g_now.load(std::memory_order_acquire);
    const uint16_t gen = cloudGeneration(cloud);

    rw::mem::CritGuard guard(g_lock);
    // Re-check under g_lock so disable() cannot race with recording or re-allocation.
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    g_emitters.fetch_add(1, std::memory_order_relaxed);
    g_points.fetch_add(count, std::memory_order_relaxed);
    CloudTrack& track = g_clouds[cloud];
    if (track.generation != gen) {
        for (const CloudFrame& f : track.frames) {
            subtractFrameBytes(f);
        }
        track.frames.clear();
        track.generation = gen;
        track.peakPoints = 0;
    }
    if (count > track.peakPoints) {
        track.peakPoints = count;
    }
    if (!track.frames.empty() && now - track.frames.back().t < kSampleIntervalSec) {
        return;
    }

    CloudFrame frame{};
    frame.t = now;
    if (count > 0 && pts != nullptr) {
        frame.points.assign(pts, pts + count);
        g_bytes += static_cast<size_t>(count) * sizeof(Point);
    }
    track.frames.push_back(std::move(frame));
    while (!track.frames.empty() && track.frames.front().t < now - kHistorySec) {
        subtractFrameBytes(track.frames.front());
        track.frames.pop_front();
    }

    const double elapsedMs = std::chrono::duration<double, std::milli>(
                                 std::chrono::steady_clock::now() - t0)
                                 .count();
    g_worstMs = std::max(g_worstMs, elapsedMs);
}

// Flip GPU-only spark/ember/explosion clouds to CPU so they participate in rewind capture.
uint64_t onMake(uint8_t* rule, uint32_t owner) {
    auto origFn = reinterpret_cast<MakeFn>(g_makeHook.orig);
    if (!g_enabled.load(std::memory_order_acquire)) {
        return origFn != nullptr ? origFn(rule, owner) : 0;
    }
    if (rule != nullptr && rule[kRuleGpuByteOff] == 1) {
        for (int i = 0; i < 2; ++i) {
            const char* name = fieldAt<const char*>(rule, kRuleNamesOff + static_cast<size_t>(i) * sizeof(const char*));
            if (name != nullptr &&
                (std::strstr(name, "exp_") != nullptr ||
                 std::strstr(name, "spark") != nullptr ||
                 std::strstr(name, "ember") != nullptr)) {
                rule[kRuleGpuByteOff] = 0;
                break;
            }
        }
    }
    return origFn != nullptr ? origFn(rule, owner) : 0;
}

void onEffect(uint8_t* effect, float dt, void* a, void* b) {
    bool shouldKill = false;
    bool shouldStop = false;

    if (!g_enabled.load(std::memory_order_acquire)) {
        // Drain any effects that were held before disable so engine pool slots are returned promptly.
        if (effect != nullptr && g_hasPendingKills.load(std::memory_order_acquire)) {
            rw::mem::CritGuard guard(g_lock);
            const auto heldIt = g_held.find(effect);
            if (heldIt != g_held.end() && heldIt->second.evict) {
                shouldKill = true;
                g_held.erase(heldIt);
                if (g_held.empty()) {
                    std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
                    g_hasPendingKills.store(false, std::memory_order_release);
                }
            }
        }
        if (shouldKill && g_game != nullptr) {
            reinterpret_cast<EffectCallFn>(g_game + kKillRva)(effect);
        }
        auto origFn = reinterpret_cast<EffectFn>(g_effectHook.orig);
        if (origFn != nullptr) {
            origFn(effect, dt, a, b);
        }
        return;
    }

    if (effect != nullptr) {
        const uint16_t gen = effectGeneration(effect);
        rw::mem::CritGuard guard(g_lock);
        if (!g_enabled.load(std::memory_order_acquire)) {
            const auto heldIt = g_held.find(effect);
            if (heldIt != g_held.end() && heldIt->second.evict) {
                shouldKill = true;
                g_held.erase(heldIt);
                if (g_held.empty()) {
                    std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
                    g_hasPendingKills.store(false, std::memory_order_release);
                }
            }
        } else if (g_rewinding.load(std::memory_order_acquire)) {
            dt = 0.0f;
            const auto it = g_effects.find(effect);
            if (it != g_effects.end() && it->second.generation == gen) {
                EffectTrack& track = it->second;
                const uint8_t phase = effect[kEffectPhaseOff];
                if (phase >= 2 && static_cast<int>(phase) != track.shownPhase) {
                    if (track.shownPhase >= 0) {
                        track.endAt = 0.0;  // Owner stopped it during rewind: stop immediately on resume.
                    }
                    track.ended = true;
                }
                const double target = g_target.load(std::memory_order_acquire);
                const auto next = std::upper_bound(
                    track.frames.begin(), track.frames.end(), target,
                    [](double t, const EffectFrame& f) noexcept { return t < f.t; });
                if (next != track.frames.begin()) {
                    const std::vector<uint8_t>& packed = (next - 1)->state;
                    size_t cursor = 0;
                    visitEffectSlices(effect, [&](uint8_t* dst, size_t len) noexcept {
                        if (dst != nullptr && cursor + len <= packed.size()) {
                            std::memcpy(dst, packed.data() + cursor, len);
                        }
                        cursor += len;
                    });
                    track.shownPhase = static_cast<int>(effect[kEffectPhaseOff]);
                }
            }
        } else {
            const auto heldIt = g_held.find(effect);
            if (heldIt != g_held.end() && heldIt->second.evict) {
                shouldKill = true;
            } else {
                const double now = g_now.load(std::memory_order_acquire);
                EffectTrack& track = g_effects[effect];
                if (track.generation != gen) {
                    track = EffectTrack{};
                    track.generation = gen;
                }
                track.lastSeen = now;
                shouldKill = track.doomed;
                track.doomed = false;
                if (track.endAt >= 0.0 && now >= track.endAt) {
                    track.endAt = -1.0;
                    shouldStop = (effect[kEffectPhaseOff] == 1);
                }
                if (!shouldKill && (track.frames.empty() || now - track.frames.back().t >= kSampleIntervalSec)) {
                    EffectFrame frame{};
                    frame.t = now;
                    frame.state.reserve(effectSliceBytes(effect));
                    visitEffectSlices(effect, [&](uint8_t* src, size_t len) {
                        if (src != nullptr) {
                            frame.state.insert(frame.state.end(), src, src + len);
                        } else {
                            frame.state.resize(frame.state.size() + len, 0);
                        }
                    });
                    track.frames.push_back(std::move(frame));
                    while (!track.frames.empty() && track.frames.front().t < now - kHistorySec) {
                        track.frames.pop_front();
                    }
                }
            }
        }
    }

    if (shouldKill) {
        reinterpret_cast<EffectCallFn>(g_game + kKillRva)(effect);
    } else if (shouldStop) {
        reinterpret_cast<EffectCallFn>(g_game + kStopRva)(effect);
    }

    auto origFn = reinterpret_cast<EffectFn>(g_effectHook.orig);
    if (origFn != nullptr) {
        origFn(effect, dt, a, b);
    }
}

void onDestroy(uint8_t* effect) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        if (effect != nullptr && g_hasPendingKills.load(std::memory_order_acquire)) {
            rw::mem::CritGuard guard(g_lock);
            g_held.erase(effect);
            if (g_held.empty()) {
                std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
                g_hasPendingKills.store(false, std::memory_order_release);
            }
        }
        auto origFn = reinterpret_cast<EffectCallFn>(g_destroyHook.orig);
        if (origFn != nullptr) {
            origFn(effect);
        }
        return;
    }
    if (effect != nullptr) {
        rw::mem::CritGuard guard(g_lock);
        if (!g_enabled.load(std::memory_order_acquire)) {
            g_held.erase(effect);
            if (g_held.empty()) {
                std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
                g_hasPendingKills.store(false, std::memory_order_release);
            }
        } else if (g_rewinding.load(std::memory_order_acquire)) {
            return;
        } else {
        const double now = g_now.load(std::memory_order_acquire);
        const auto heldIt = g_held.find(effect);
        const auto effIt = g_effects.find(effect);
        if (effIt != g_effects.end() && effIt->second.undone &&
            effIt->second.generation == effectGeneration(effect)) {
            // Never keep undone effects alive; otherwise their lights linger.
            g_held.erase(effect);
            g_effects.erase(effIt);
        } else if (heldIt != g_held.end()) {
            if (!heldIt->second.evict && now - heldIt->second.since < kHistorySec) {
                return;
            }
            g_held.erase(heldIt);
            g_effects.erase(effect);
        } else {
            const int peak = effectPeakPointsLocked(effect);
            if (peak <= 0) {
                g_effects.erase(effect);
            } else {
                const size_t cap = dynamicHeldCapLocked();
                const size_t active = countActiveHeldLocked();
                if (active < cap) {
                    g_held.emplace(effect, HeldEntry{now, peak, false});
                    return;
                }
                // Evict sparsest/oldest held entry (protecting richer effects < 4 s old).
                auto victim = g_held.end();
                for (auto cand = g_held.begin(); cand != g_held.end(); ++cand) {
                    if (cand->second.evict) {
                        continue;
                    }
                    if (cand->second.peakPoints > peak && now - cand->second.since < kEvictProtectSec) {
                        continue;
                    }
                    if (victim == g_held.end() ||
                        cand->second.peakPoints < victim->second.peakPoints ||
                        (cand->second.peakPoints == victim->second.peakPoints &&
                         cand->second.since < victim->second.since)) {
                        victim = cand;
                    }
                }
                if (victim != g_held.end() && g_held.size() < kHardMaxHeld) {
                    victim->second.evict = true;
                    g_held.emplace(effect, HeldEntry{now, peak, false});
                    g_evicted.fetch_add(1, std::memory_order_relaxed);
                    return;
                }
                g_effects.erase(effect);
            }
        }
        }
    }

    auto origFn = reinterpret_cast<EffectCallFn>(g_destroyHook.orig);
    if (origFn != nullptr) {
        origFn(effect);
    }
}

void onSpawn(uint8_t* cloud, void* effect, float dt, bool paused) {
    if (!g_enabled.load(std::memory_order_acquire) || !g_rewinding.load(std::memory_order_acquire)) {
        auto origFn = reinterpret_cast<SpawnFn>(g_spawnHook.orig);
        if (origFn != nullptr) {
            origFn(cloud, effect, dt, paused);
        }
        return;
    }
    int have = 0;
    int want = 0;
    (void)prevFramePoints(cloud, &have);
    {
        rw::mem::CritGuard guard(g_lock);
        if (const CloudFrame* f = lookupFrameLocked(cloud)) {
            want = static_cast<int>(f->points.size());
        }
    }
    reinterpret_cast<RequestFn>(g_game + kRequestRva)(cloud + kCloudListOff, std::max(want - have, 0));
}

void onUpdate(uint8_t* cloud, void* effect, void* scratch, float dt) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        auto origFn = reinterpret_cast<UpdateFn>(g_updateHook.orig);
        if (origFn != nullptr) {
            origFn(cloud, effect, scratch, dt);
        }
        return;
    }
    if (!g_rewinding.load(std::memory_order_acquire)) {
        recordCloud(cloud);
        auto origFn = reinterpret_cast<UpdateFn>(g_updateHook.orig);
        if (origFn != nullptr) {
            origFn(cloud, effect, scratch, dt);
        }
        return;
    }

    int have = 0;
    (void)prevFramePoints(cloud, &have);
    const int room = std::max(0, have + fieldAt<int32_t>(cloud, kCloudReservedOff));
    {
        rw::mem::CritGuard guard(g_lock);
        const CloudFrame* f = lookupFrameLocked(cloud);
        if (f == nullptr) {
            return;
        }
        const int count = std::min(room, static_cast<int>(f->points.size()));
        g_restored.fetch_add(count, std::memory_order_relaxed);
        g_clipped.fetch_add(static_cast<int>(f->points.size()) - count, std::memory_order_relaxed);
        auto appendFn = reinterpret_cast<AppendFn>(g_game + kAppendRva);
        for (int i = 0; i < count; ++i) {
            appendFn(cloud + kCloudListOff, &f->points[static_cast<size_t>(i)]);
        }
    }

    void* rule = fieldAt<void*>(cloud, kCloudRuleOff);
    if (rule == nullptr) {
        return;
    }
    int count = 0;
    Point* pts = bufferPoints(cloud, kThisListRva, &count);
    if (pts == nullptr || count <= 0) {
        return;
    }
    auto modulesFn = reinterpret_cast<ModulesFn>(g_game + kModulesRva);
    for (int i = 0; i < count; i += kModuleChunk) {
        PointBatch batch{pts + i, std::min(count - i, kModuleChunk)};
        modulesFn(rule, effect, cloud, scratch, 0.0f, &batch, 0, true);
    }
}

void onBirth(uint8_t* cloud, void* effect, void* scratch, float dt) {
    if (!g_enabled.load(std::memory_order_acquire) || !g_rewinding.load(std::memory_order_acquire)) {
        auto origFn = reinterpret_cast<UpdateFn>(g_birthHook.orig);
        if (origFn != nullptr) {
            origFn(cloud, effect, scratch, dt);
        }
        return;
    }

    reinterpret_cast<FillFn>(g_game + kFillRva)(cloud + kCloudListOff);
    {
        rw::mem::CritGuard guard(g_lock);
        uint32_t firstId = ~0u;
        uint32_t lastId = 0u;
        if (const CloudFrame* f = lookupFrameLocked(cloud)) {
            for (const Point& p : f->points) {
                uint32_t id = 0;
                std::memcpy(&id, p.bytes + kPointIdOff, sizeof(id));
                if (id != ~0u) {
                    firstId = std::min(firstId, id);
                    lastId = std::max(lastId, id);
                }
            }
        }
        const int which = fieldAt<int32_t>(g_game, kThisListRva);
        if (which == 0 || which == 1) {
            fieldAt<uint32_t>(cloud, kCloudFirstIdOff + static_cast<size_t>(which) * 4) = firstId;
            fieldAt<uint32_t>(cloud, kCloudLastIdOff + static_cast<size_t>(which) * 4) = lastId;
        }
    }

    void* rule = fieldAt<void*>(cloud, kCloudRuleOff);
    if (effect != nullptr && fieldAt<uint8_t>(effect, kEffectHiddenOff) == 0 && rule != nullptr) {
        reinterpret_cast<DrawFn>(g_game + kDrawRva)(rule, effect, cloud, cloud + kCloudBoxOff);
    }
    Vec4& boxMin = fieldAt<Vec4>(cloud, kCloudBoxOff);
    Vec4& boxMax = fieldAt<Vec4>(cloud, kCloudBoxOff + sizeof(Vec4));
    if (boxMin.v[0] > boxMax.v[0]) {
        const Vec4 place = fieldAt<Vec4>(cloud, kCloudPlaceOff);
        boxMin = place;
        boxMax = place;
    }
    reinterpret_cast<CloudCallFn>(g_game + kSeeRva)(cloud);
    reinterpret_cast<CloudCallFn>(g_game + kShowRva)(cloud);
}

bool installHook(rw::mem::Hook& hook, uintptr_t rva, const uint8_t* prologue, void* detour) noexcept {
    if (hook.installRva(rva, prologue, 12, detour)) {
        return true;
    }
    rw::mem::logf("Rewind: particles hook failed at game+0x%llX", static_cast<unsigned long long>(rva));
    return false;
}

}  // namespace

bool install() {
    if (g_makeHook.active) {
        return true;
    }
    if (!rw::mem::isBuildSupported()) {
        return false;
    }
    const uintptr_t base = rw::mem::base();
    const size_t size = rw::mem::imageSize();
    if (base == 0 || size <= kCloudPoolRva + sizeof(void*)) {
        return false;
    }

    if (!rw::mem::checkPrologue(kShowRva, kShowPrologue, sizeof(kShowPrologue)) ||
        !rw::mem::checkPrologue(kSeeRva, kSeePrologue, sizeof(kSeePrologue)) ||
        !rw::mem::checkPrologue(kDrawRva, kDrawPrologue, sizeof(kDrawPrologue)) ||
        !rw::mem::checkPrologue(kModulesRva, kModulesPrologue, sizeof(kModulesPrologue))) {
        return false;
    }

    g_game = reinterpret_cast<uint8_t*>(base);
    const bool ok =
        installHook(g_spawnHook, kSpawnRva, kSpawnPrologue, reinterpret_cast<void*>(&onSpawn)) &&
        installHook(g_updateHook, kUpdateRva, kUpdatePrologue, reinterpret_cast<void*>(&onUpdate)) &&
        installHook(g_birthHook, kBirthRva, kBirthPrologue, reinterpret_cast<void*>(&onBirth)) &&
        installHook(g_effectHook, kEffectRva, kEffectPrologue, reinterpret_cast<void*>(&onEffect)) &&
        installHook(g_destroyHook, kDestroyRva, kDestroyPrologue, reinterpret_cast<void*>(&onDestroy)) &&
        installHook(g_makeHook, kMakeRva, kMakePrologue, reinterpret_cast<void*>(&onMake));
    if (!ok) {
        uninstall();
        return false;
    }
    return true;
}

void uninstall() {
    g_rewinding.store(false, std::memory_order_release);
    g_makeHook.remove();
    g_destroyHook.remove();
    g_effectHook.remove();
    g_birthHook.remove();
    g_updateHook.remove();
    g_spawnHook.remove();

    rw::mem::CritGuard guard(g_lock);
    std::unordered_map<uint8_t*, CloudTrack>().swap(g_clouds);
    std::unordered_map<uint8_t*, EffectTrack>().swap(g_effects);
    std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
    g_hasPendingKills.store(false, std::memory_order_release);
    g_bytes = 0;
    g_worstMs = 0.0;
    g_last = Stats{};
    g_now.store(0.0, std::memory_order_release);
    g_target.store(0.0, std::memory_order_release);
    g_emitters.store(0, std::memory_order_relaxed);
    g_points.store(0, std::memory_order_relaxed);
    g_gpu.store(0, std::memory_order_relaxed);
    g_restored.store(0, std::memory_order_relaxed);
    g_clipped.store(0, std::memory_order_relaxed);
    g_evicted.store(0, std::memory_order_relaxed);
    g_game = nullptr;
}

bool isInstalled() noexcept {
    return g_makeHook.active;
}

void setEnabled(bool enabled) noexcept {
    if (enabled) {
        if (g_enabled.load(std::memory_order_acquire)) {
            return;
        }
        {
            rw::mem::CritGuard guard(g_lock);
            std::unordered_map<uint8_t*, CloudTrack>().swap(g_clouds);
            std::unordered_map<uint8_t*, EffectTrack>().swap(g_effects);
            g_bytes = 0;
            g_worstMs = 0.0;
            g_last = Stats{};
            g_hasPendingKills.store(!g_held.empty(), std::memory_order_release);
        }
        g_enabled.store(true, std::memory_order_release);
        return;
    }

    g_rewinding.store(false, std::memory_order_release);
    g_enabled.store(false, std::memory_order_release);
    rw::mem::CritGuard guard(g_lock);
    std::unordered_map<uint8_t*, CloudTrack>().swap(g_clouds);
    std::unordered_map<uint8_t*, EffectTrack>().swap(g_effects);
    for (auto& kv : g_held) {
        kv.second.since = -kHistorySec * 2.0;
        kv.second.evict = true;
    }
    if (g_held.empty()) {
        std::unordered_map<uint8_t*, HeldEntry>().swap(g_held);
        g_hasPendingKills.store(false, std::memory_order_release);
    } else {
        g_hasPendingKills.store(true, std::memory_order_release);
    }
    g_bytes = 0;
    g_worstMs = 0.0;
    g_last = Stats{};
    g_now.store(0.0, std::memory_order_release);
    g_target.store(0.0, std::memory_order_release);
    g_emitters.store(0, std::memory_order_relaxed);
    g_points.store(0, std::memory_order_relaxed);
    g_gpu.store(0, std::memory_order_relaxed);
    g_restored.store(0, std::memory_order_relaxed);
    g_clipped.store(0, std::memory_order_relaxed);
    g_evicted.store(0, std::memory_order_relaxed);
}

bool isEnabled() noexcept {
    return g_enabled.load(std::memory_order_acquire);
}

bool isRewinding() noexcept {
    return g_rewinding.load(std::memory_order_acquire);
}

void clock(double now) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    rw::mem::CritGuard guard(g_lock);
    const bool rewinding = g_rewinding.load(std::memory_order_acquire);
    if (!rewinding) {
        for (auto it = g_effects.begin(); it != g_effects.end();) {
            if (g_held.find(it->first) == g_held.end() &&
                ((it->second.frames.empty() && !it->second.undone) ||
                 it->second.lastSeen < now - kHistorySec)) {
                it = g_effects.erase(it);
            } else {
                ++it;
            }
        }
        trimHeldLocked();
    }

    const int activeHeld = static_cast<int>(countActiveHeldLocked());
    g_last = Stats{
        g_emitters.exchange(0, std::memory_order_relaxed),
        g_points.exchange(0, std::memory_order_relaxed),
        g_gpu.exchange(0, std::memory_order_relaxed),
        static_cast<int>(g_clouds.size()),
        g_bytes,
        g_restored.exchange(0, std::memory_order_relaxed),
        g_clipped.exchange(0, std::memory_order_relaxed),
        g_worstMs,
        effectsInUse(),
        activeHeld,
        g_evicted.exchange(0, std::memory_order_relaxed),
    };
    g_now.store(now, std::memory_order_release);
    if (rewinding) {
        return;
    }

    for (auto it = g_clouds.begin(); it != g_clouds.end();) {
        if (it->second.frames.empty() || it->second.frames.back().t < now - kHistorySec) {
            for (const CloudFrame& f : it->second.frames) {
                subtractFrameBytes(f);
            }
            it = g_clouds.erase(it);
        } else {
            ++it;
        }
    }
}

void rewindTo(double target) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    g_target.store(target, std::memory_order_release);
    g_rewinding.store(true, std::memory_order_release);
}

void resume() {
    if (!g_rewinding.load(std::memory_order_acquire)) {
        return;
    }
    rw::mem::CritGuard guard(g_lock);
    const double target = g_target.load(std::memory_order_acquire);

    for (auto& kv : g_clouds) {
        CloudTrack& track = kv.second;
        while (!track.frames.empty() && track.frames.back().t > target) {
            subtractFrameBytes(track.frames.back());
            track.frames.pop_back();
        }
    }
    for (auto& kv : g_effects) {
        EffectTrack& track = kv.second;
        const bool hadFrames = !track.frames.empty();
        // Preserve original stop timestamp so restored looping/exhaust effects end again on cue.
        if (track.ended && track.endAt < 0.0 && hadFrames) {
            const auto stopped = std::find_if(
                track.frames.begin(), track.frames.end(),
                [target](const EffectFrame& f) noexcept {
                    return f.t > target && f.state.size() > kPhaseStateOffset &&
                           f.state[kPhaseStateOffset] >= 2;
                });
            track.endAt = (stopped == track.frames.end()) ? track.frames.back().t : stopped->t;
        }
        track.ended = false;
        track.shownPhase = -1;
        while (!track.frames.empty() && track.frames.back().t > target) {
            track.frames.pop_back();
        }
        track.doomed = hadFrames && track.frames.empty();
        if (track.doomed) {
            track.undone = true;
            track.lastSeen = target;
        }
    }
    for (auto it = g_held.begin(); it != g_held.end();) {
        if (it->second.since > target) {
            it = g_held.erase(it);
        } else {
            it->second.evict = false;
            ++it;
        }
    }

    g_now.store(target, std::memory_order_release);
    g_rewinding.store(false, std::memory_order_release);
}

void clear() {
    rw::mem::CritGuard guard(g_lock);
    g_clouds.clear();
    g_effects.clear();
    for (auto& kv : g_held) {
        kv.second.since = -kHistorySec * 2.0;
        kv.second.evict = true;
    }
    g_bytes = 0;
}

Stats stats() {
    rw::mem::CritGuard guard(g_lock);
    return g_last;
}

}  // namespace rw::particles
