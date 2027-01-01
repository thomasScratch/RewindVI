// Clean-room implementation of stat mutation undo log and progression/relationship/heat rollback
// for GTA VI build 1794606036. Replaces MSVC __try/__except with rw::mem safe reads/writes and
// TLS guardedCall.
//
// HONEST CAVEAT (from Tenet-VI v0.8.7 README):
//   Criminal Profile and Relationship rewind remain experimental / reported as not working
//   in-game despite passing offline unit tests. Verify offsets live in-game.
#include "stats.h"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <deque>
#include <vector>

#include "game_mem.h"
#include "timeline.h"

namespace rw::stats {
namespace {

// Build 1794606036 RVAs & prologue signatures.
constexpr size_t kSetIntRva = 0x330CC10u;
constexpr size_t kIncIntRva = 0x330C9C0u;
constexpr size_t kSetFloatRva = 0x330CD20u;
constexpr size_t kIncFloatRva = 0x330CAE0u;
constexpr size_t kGetIntRva = 0xCA3610u;
constexpr size_t kGetFloatRva = 0xAFF980u;
constexpr size_t kProgressionGlobalRva = 0xA94B7A8u;

constexpr uint8_t kWritePrologue[12] = {
    0x41u, 0x56u, 0x56u, 0x57u, 0x53u, 0x48u, 0x83u, 0xECu, 0x28u, 0x49u, 0x89u, 0xC9u,
};
constexpr uint8_t kGetPrologue[5] = {0x56u, 0x48u, 0x83u, 0xECu, 0x20u};

constexpr size_t kMaxLogEntries = 4096u;
constexpr double kWorldIntervalSec = 0.25;  // 4 Hz
constexpr double kExtraMarginSec = 1.0;
constexpr int kMaxScoreSlots = 64;
constexpr size_t kScoreTableOffsets[3] = {0x28u, 0x38u, 0x48u};
constexpr size_t kGroupStride = 0x90u;
constexpr uint32_t kMaxGroups = 16u;

enum class StatOp : uint8_t { SetInt, IncInt, SetFloat, IncFloat };

struct LogEntry {
    double t = 0.0;
    StatOp op = StatOp::SetInt;
    StatId id{};
    int32_t iVal = 0;   // previous value for SetInt, delta for IncInt
    float fVal = 0.0f;  // previous value for SetFloat, delta for IncFloat
    uint64_t flags = 1u;
};

struct ScoreSlot {
    uintptr_t addr = 0;
    int32_t val = 0;
};

struct WorldSnap {
    double t = 0.0;
    bool hasRel = false;
    double relValue = 0.0;
    bool hasHeat = false;
    double heatTier = 0.0;
    std::vector<ScoreSlot> scores;
};

using WriteIntFn = Detours::WriteIntFn;
using WriteFloatFn = Detours::WriteFloatFn;
using ReadIntFn = Detours::ReadIntFn;
using ReadFloatFn = Detours::ReadFloatFn;

uintptr_t g_game = 0;
mem::Hook g_hookSetInt{};
mem::Hook g_hookIncInt{};
mem::Hook g_hookSetFloat{};
mem::Hook g_hookIncFloat{};

WriteIntFn g_origSetInt = nullptr;
WriteIntFn g_origIncInt = nullptr;
WriteFloatFn g_origSetFloat = nullptr;
WriteFloatFn g_origIncFloat = nullptr;
ReadIntFn g_testGetInt = nullptr;
ReadFloatFn g_testGetFloat = nullptr;
bool g_hasGetInt = false;
bool g_hasGetFloat = false;
bool g_installed = false;

mem::CritSec g_lock{};
std::deque<LogEntry> g_log;
std::deque<WorldSnap> g_world;
std::atomic<double> g_now{0.0};
std::atomic<bool> g_enabled{true};
std::atomic<bool> g_replaying{false};

void releaseBuffers() noexcept {
    g_replaying.store(false, std::memory_order_release);
    mem::CritGuard guard(g_lock);
    std::deque<LogEntry>().swap(g_log);
    std::deque<WorldSnap>().swap(g_world);
}

bool readOldInt(const StatId* id, int32_t* out) noexcept {
    if (id == nullptr || out == nullptr) return false;
    if (g_testGetInt != nullptr) {
        *out = g_testGetInt(id);
        return true;
    }
    if (g_game == 0 || !g_hasGetInt) return false;
    const ReadIntFn fn = reinterpret_cast<ReadIntFn>(g_game + kGetIntRva);
    int32_t val = 0;
    if (!mem::guardedCall([fn, id, &val]() noexcept { val = fn(id); })) {
        return false;
    }
    *out = val;
    return true;
}

bool readOldFloat(const StatId* id, float* out) noexcept {
    if (id == nullptr || out == nullptr) return false;
    if (g_testGetFloat != nullptr) {
        const float val = g_testGetFloat(id);
        if (!std::isfinite(val)) return false;
        *out = val;
        return true;
    }
    if (g_game == 0 || !g_hasGetFloat) return false;
    const ReadFloatFn fn = reinterpret_cast<ReadFloatFn>(g_game + kGetFloatRva);
    float val = 0.0f;
    if (!mem::guardedCall([fn, id, &val]() noexcept { val = fn(id); })) {
        return false;
    }
    if (!std::isfinite(val)) return false;
    *out = val;
    return true;
}

void appendLog(const LogEntry& entry) {
    mem::CritGuard guard(g_lock);
    if (!g_enabled.load(std::memory_order_acquire)) return;
    g_log.push_back(entry);
    const double cutoff = entry.t - kHistorySeconds - kExtraMarginSec;
    while (g_log.size() > kMaxLogEntries || (!g_log.empty() && g_log.front().t < cutoff)) {
        g_log.pop_front();
    }
}

void detourSetInt(const StatId* id, const int32_t* val, const uint64_t* flags) {
    if (g_enabled.load(std::memory_order_acquire) &&
        !g_replaying.load(std::memory_order_acquire) && id != nullptr && val != nullptr) {
        int32_t oldVal = 0;
        if (readOldInt(id, &oldVal) && oldVal != *val) {
            appendLog(LogEntry{
                g_now.load(std::memory_order_relaxed),
                StatOp::SetInt,
                *id,
                oldVal,
                0.0f,
                flags != nullptr ? *flags : 1ull,
            });
        }
    }
    if (g_origSetInt != nullptr) {
        g_origSetInt(id, val, flags);
    }
}

void detourIncInt(const StatId* id, const int32_t* delta, const uint64_t* flags) {
    if (g_enabled.load(std::memory_order_acquire) &&
        !g_replaying.load(std::memory_order_acquire) && id != nullptr && delta != nullptr && *delta != 0) {
        appendLog(LogEntry{
            g_now.load(std::memory_order_relaxed),
            StatOp::IncInt,
            *id,
            *delta,
            0.0f,
            flags != nullptr ? *flags : 1ull,
        });
    }
    if (g_origIncInt != nullptr) {
        g_origIncInt(id, delta, flags);
    }
}

void detourSetFloat(const StatId* id, const float* val, const uint64_t* flags) {
    if (g_enabled.load(std::memory_order_acquire) &&
        !g_replaying.load(std::memory_order_acquire) && id != nullptr && val != nullptr && std::isfinite(*val)) {
        float oldVal = 0.0f;
        if (readOldFloat(id, &oldVal) && std::fabs(oldVal - *val) > 1e-6f) {
            appendLog(LogEntry{
                g_now.load(std::memory_order_relaxed),
                StatOp::SetFloat,
                *id,
                0,
                oldVal,
                flags != nullptr ? *flags : 1ull,
            });
        }
    }
    if (g_origSetFloat != nullptr) {
        g_origSetFloat(id, val, flags);
    }
}

void detourIncFloat(const StatId* id, const float* delta, const uint64_t* flags) {
    if (g_enabled.load(std::memory_order_acquire) &&
        !g_replaying.load(std::memory_order_acquire) && id != nullptr && delta != nullptr &&
        std::isfinite(*delta) && std::fabs(*delta) > 1e-6f) {
        appendLog(LogEntry{
            g_now.load(std::memory_order_relaxed),
            StatOp::IncFloat,
            *id,
            0,
            *delta,
            flags != nullptr ? *flags : 1ull,
        });
    }
    if (g_origIncFloat != nullptr) {
        g_origIncFloat(id, delta, flags);
    }
}

int readScoreTables(uintptr_t gameBase, ScoreSlot* out, int cap) noexcept {
    if (gameBase == 0 || mem::imageSize() < kProgressionGlobalRva + sizeof(uintptr_t)) {
        return 0;
    }

    if (mem::testOps().read == nullptr) {
        int count = 0;
        mem::guardedCall([gameBase, out, cap, &count]() noexcept {
            uintptr_t mgr = 0;
            std::memcpy(&mgr, reinterpret_cast<const void*>(gameBase + kProgressionGlobalRva), sizeof(mgr));
            if (!vh::isValidGamePtr(mgr)) return;
            uintptr_t sub = 0;
            std::memcpy(&sub, reinterpret_cast<const void*>(mgr + 0x140u), sizeof(sub));
            if (!vh::isValidGamePtr(sub)) return;

            for (size_t off : kScoreTableOffsets) {
                if (count >= cap) break;
                uint32_t groups = 0;
                uintptr_t baseAddr = 0;
                std::memcpy(&groups, reinterpret_cast<const void*>(sub + off), sizeof(groups));
                std::memcpy(&baseAddr, reinterpret_cast<const void*>(sub + off + 8u), sizeof(baseAddr));
                if (!vh::isValidGamePtr(baseAddr) || groups == 0u || groups > kMaxGroups) {
                    continue;
                }
                for (uint32_t g = 0; g < groups && count < cap; ++g) {
                    const uintptr_t grpAddr = baseAddr + static_cast<size_t>(g) * kGroupStride;
                    const uint8_t* grp = reinterpret_cast<const uint8_t*>(grpAddr);
                    for (int i = 0; i < 16 && count < cap; ++i) {
                        if (grp[i] == 0x80) continue;
                        const size_t valOff = 0x10u + static_cast<size_t>(i) * 8u + 4u;
                        int32_t val = 0;
                        std::memcpy(&val, grp + valOff, sizeof(val));
                        out[count++] = ScoreSlot{grpAddr + valOff, val};
                    }
                }
            }
        });
        return count;
    }

    uintptr_t mgr = 0;
    if (!mem::readPtr(gameBase + kProgressionGlobalRva, mgr) || !vh::isValidGamePtr(mgr)) {
        return 0;
    }
    uintptr_t sub = 0;
    if (!mem::readPtr(mgr + 0x140u, sub) || !vh::isValidGamePtr(sub)) {
        return 0;
    }

    int count = 0;
    uint8_t grpBuf[kGroupStride]{};
    for (size_t off : kScoreTableOffsets) {
        if (count >= cap) break;
        uint32_t groups = 0;
        uintptr_t baseAddr = 0;
        if (!mem::readVal<uint32_t>(sub + off, groups) ||
            !mem::readPtr(sub + off + 8u, baseAddr)) {
            continue;
        }
        if (!vh::isValidGamePtr(baseAddr) || groups == 0u || groups > kMaxGroups) {
            continue;
        }
        for (uint32_t g = 0; g < groups && count < cap; ++g) {
            const uintptr_t grpAddr = baseAddr + static_cast<size_t>(g) * kGroupStride;
            if (!mem::readBytes(reinterpret_cast<const void*>(grpAddr), grpBuf, kGroupStride)) {
                continue;
            }
            for (int i = 0; i < 16 && count < cap; ++i) {
                if (grpBuf[i] == 0x80) continue;
                const size_t valOff = 0x10u + static_cast<size_t>(i) * 8u + 4u;
                int32_t val = 0;
                std::memcpy(&val, grpBuf + valOff, sizeof(val));
                out[count++] = ScoreSlot{grpAddr + valOff, val};
            }
        }
    }
    return count;
}

bool restoreScoreSlot(const ScoreSlot& slot) noexcept {
    if (!vh::isValidGamePtr(slot.addr)) return false;
    if (mem::testOps().read == nullptr && mem::testOps().write == nullptr) {
        bool wrote = false;
        const bool ok = mem::guardedCall([&slot, &wrote]() noexcept {
            int32_t cur = 0;
            std::memcpy(&cur, reinterpret_cast<const void*>(slot.addr), sizeof(cur));
            if (cur == slot.val) return;
            std::memcpy(reinterpret_cast<void*>(slot.addr), &slot.val, sizeof(slot.val));
            wrote = true;
        });
        return ok && wrote;
    }
    int32_t cur = 0;
    if (!mem::readVal<int32_t>(slot.addr, cur) || cur == slot.val) return false;
    return mem::writeVal<int32_t>(slot.addr, slot.val);
}

}  // namespace

bool install() noexcept {
    uninstall();
    if (!mem::isBuildSupported()) return false;
    const uintptr_t img = mem::base();
    if (img == 0) return false;

    g_game = img;
    g_hasGetInt = mem::checkPrologue(kGetIntRva, kGetPrologue, sizeof(kGetPrologue));
    g_hasGetFloat = mem::checkPrologue(kGetFloatRva, kGetPrologue, sizeof(kGetPrologue));

    const bool ok1 = g_hookSetInt.installRva(kSetIntRva, kWritePrologue, sizeof(kWritePrologue),
                                             reinterpret_cast<void*>(&detourSetInt));
    const bool ok2 = g_hookIncInt.installRva(kIncIntRva, kWritePrologue, sizeof(kWritePrologue),
                                             reinterpret_cast<void*>(&detourIncInt));
    const bool ok3 = g_hookSetFloat.installRva(kSetFloatRva, kWritePrologue, sizeof(kWritePrologue),
                                               reinterpret_cast<void*>(&detourSetFloat));
    const bool ok4 = g_hookIncFloat.installRva(kIncFloatRva, kWritePrologue, sizeof(kWritePrologue),
                                               reinterpret_cast<void*>(&detourIncFloat));

    if (ok1) g_origSetInt = reinterpret_cast<WriteIntFn>(g_hookSetInt.orig);
    if (ok2) g_origIncInt = reinterpret_cast<WriteIntFn>(g_hookIncInt.orig);
    if (ok3) g_origSetFloat = reinterpret_cast<WriteFloatFn>(g_hookSetFloat.orig);
    if (ok4) g_origIncFloat = reinterpret_cast<WriteFloatFn>(g_hookIncFloat.orig);

    g_installed = ok1 || ok2 || ok3 || ok4;
    if (!g_installed) {
        g_game = 0;
        g_hasGetInt = false;
        g_hasGetFloat = false;
    }
    return g_installed;
}

void uninstall() noexcept {
    g_hookSetInt.remove();
    g_hookIncInt.remove();
    g_hookSetFloat.remove();
    g_hookIncFloat.remove();
    g_origSetInt = nullptr;
    g_origIncInt = nullptr;
    g_origSetFloat = nullptr;
    g_origIncFloat = nullptr;
    g_testGetInt = nullptr;
    g_testGetFloat = nullptr;
    g_hasGetInt = false;
    g_hasGetFloat = false;
    g_game = 0;
    g_installed = false;
    releaseBuffers();
}

bool isInstalled() noexcept {
    return g_installed;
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

void clock(double now) noexcept {
    if (!g_enabled.load(std::memory_order_acquire)) return;
    g_now.store(now, std::memory_order_relaxed);
}

void recordWorld(double now) {
    if (!g_enabled.load(std::memory_order_acquire)) return;
    {
        mem::CritGuard guard(g_lock);
        if (!g_world.empty() && (now - g_world.back().t) < kWorldIntervalSec) {
            return;
        }
    }

    WorldSnap snap{};
    snap.t = now;
    double v = 0.0;
    if (vh::gameFieldGet(Entity{}, "relationship.value", &v)) {
        snap.hasRel = true;
        snap.relValue = v;
    }
    if (vh::gameFieldGet(Entity{}, "police.heat_tier", &v)) {
        snap.hasHeat = true;
        snap.heatTier = v;
    }
    if (g_game != 0) {
        ScoreSlot buf[kMaxScoreSlots]{};
        const int n = readScoreTables(g_game, buf, kMaxScoreSlots);
        if (n > 0) {
            snap.scores.assign(buf, buf + n);
        }
    }

    mem::CritGuard guard(g_lock);
    if (!g_enabled.load(std::memory_order_acquire)) return;
    if (!g_world.empty() && (now - g_world.back().t) < kWorldIntervalSec) {
        return;
    }
    g_world.push_back(std::move(snap));
    const double cutoff = now - kHistorySeconds - kExtraMarginSec;
    while (!g_world.empty() && g_world.front().t < cutoff) {
        g_world.pop_front();
    }
}

void clear() noexcept {
    mem::CritGuard guard(g_lock);
    g_log.clear();
    g_world.clear();
}

void cut(double cursor) noexcept {
    mem::CritGuard guard(g_lock);
    while (!g_log.empty() && g_log.back().t > cursor) {
        g_log.pop_back();
    }
    while (!g_world.empty() && g_world.back().t > cursor) {
        g_world.pop_back();
    }
}

int rewindTo(double cursor) {
    if (!g_enabled.load(std::memory_order_acquire)) return 0;
    int undone = 0;
    std::vector<LogEntry> toUndo;
    {
        mem::CritGuard guard(g_lock);
        while (!g_log.empty() && g_log.back().t > cursor) {
            toUndo.push_back(g_log.back());
            g_log.pop_back();
        }
    }

    g_replaying.store(true, std::memory_order_release);
    for (const LogEntry& e : toUndo) {
        switch (e.op) {
            case StatOp::SetInt:
                if (g_origSetInt != nullptr) {
                    g_origSetInt(&e.id, &e.iVal, &e.flags);
                    ++undone;
                }
                break;
            case StatOp::IncInt:
                if (g_origIncInt != nullptr) {
                    const int32_t neg = static_cast<int32_t>(0u - static_cast<uint32_t>(e.iVal));
                    g_origIncInt(&e.id, &neg, &e.flags);
                    ++undone;
                }
                break;
            case StatOp::SetFloat:
                if (g_origSetFloat != nullptr) {
                    g_origSetFloat(&e.id, &e.fVal, &e.flags);
                    ++undone;
                }
                break;
            case StatOp::IncFloat:
                if (g_origIncFloat != nullptr) {
                    const float neg = -e.fVal;
                    g_origIncFloat(&e.id, &neg, &e.flags);
                    ++undone;
                }
                break;
        }
    }
    g_replaying.store(false, std::memory_order_release);

    WorldSnap then{};
    bool hasWorld = false;
    {
        mem::CritGuard guard(g_lock);
        while (g_world.size() > 1u && g_world.back().t > cursor) {
            g_world.pop_back();
        }
        if (!g_world.empty()) {
            then = g_world.back();
            hasWorld = true;
        }
    }

    if (hasWorld) {
        double cur = 0.0;
        if (then.hasRel && vh::gameFieldGet(Entity{}, "relationship.value", &cur) &&
            std::fabs(cur - then.relValue) > 0.5) {
            if (vh::gameFieldSet(Entity{}, "relationship.value", then.relValue)) {
                ++undone;
            }
        }
        if (then.hasHeat && then.heatTier < 0.5 &&
            vh::gameFieldGet(Entity{}, "police.heat_tier", &cur) && cur >= 0.5) {
            if (vh::gameFieldSet(Entity{}, "police.heat_tier", 0.0)) {
                ++undone;
            }
        }
        for (const ScoreSlot& slot : then.scores) {
            if (restoreScoreSlot(slot)) {
                ++undone;
            }
        }
    }
    return undone;
}

Detours getDetours() noexcept {
    return Detours{&detourSetInt, &detourIncInt, &detourSetFloat, &detourIncFloat};
}

void setOriginalsForTest(WriteIntFn setInt,
                         WriteIntFn incInt,
                         WriteFloatFn setFloat,
                         WriteFloatFn incFloat,
                         ReadIntFn getInt,
                         ReadFloatFn getFloat) noexcept {
    g_origSetInt = setInt;
    g_origIncInt = incInt;
    g_origSetFloat = setFloat;
    g_origIncFloat = incFloat;
    g_testGetInt = getInt;
    g_testGetFloat = getFloat;
    g_hasGetInt = (getInt != nullptr);
    g_hasGetFloat = (getFloat != nullptr);
    g_game = mem::base();
    g_installed = true;
}

void resetForTest() noexcept {
    uninstall();
    g_now.store(0.0, std::memory_order_relaxed);
}

}  // namespace rw::stats
