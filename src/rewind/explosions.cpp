#include "explosions.h"

#include <algorithm>
#include <atomic>
#include <deque>
#include <unordered_map>

namespace rw::explosions {
namespace {

// Build 1.0.2.1 (1794606036) explosion update and fire-check crash-guard RVAs.
constexpr uintptr_t kUpdateRva = 0xF03270;
constexpr uint8_t kUpdatePrologue[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0x48, 0x83
};

constexpr uintptr_t kFireCheckRva = 0x1FD4C30;
constexpr uint8_t kFireCheckPrologue[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53
};

constexpr uintptr_t kPedCompRva = 0x4F013E0;
constexpr uint8_t kPedCompPrologue[12] = {
    0x48, 0x83, 0xEC, 0x28, 0xE8, 0x17, 0x00, 0x00, 0x00, 0x48, 0x8D, 0x48
};
constexpr uintptr_t kPedSubRva = 0x4F01450;
constexpr uintptr_t kAttachInitRva = 0x4F92F10;
constexpr uintptr_t kAttachGetRva = 0x5042180;
constexpr uintptr_t kAttachAtRva = 0x4F92F40;
constexpr uintptr_t kAttachReleaseRva = 0x50422A0;

// Struct offsets.
constexpr size_t kPosOff = 0x60;          // float[3] world position
constexpr size_t kLeftOff = 0x111C;       // int32_t remaining ms
constexpr size_t kOverOff = 0x1128;       // uint8_t flag to end blast right after update
constexpr size_t kEntityKeyOff = 0x9C;    // uint32_t component lookup id
constexpr size_t kAttachCountOff = 0x0C;  // uint32_t (low byte = element count)
constexpr size_t kAttachItemsOff = 0x10;  // void* entry array
constexpr double kBirthWindowSec = 16.0;
constexpr double kReuseGapSec = 0.5;
constexpr int kRewindEnterFrameJump = 10;
constexpr int kStaleFrameLimit = 2;

using UpdateFn = void (*)(uint8_t* explosion, float dt, uint32_t index);
using FireCheckFn = bool (*)(void* mgr, uint8_t* entity);
using PedCompFn = uint8_t* (*)(uint32_t entityId);
using PedSubFn = void* (*)(void* pedComp);
using AttachInitFn = void (*)(void* iter16, void* entity);
using AttachGetFn = uint8_t* (*)(void* iter16);
using AttachAtFn = uint8_t* (*)(uint32_t count, void* entries, uint32_t index);
using AttachReleaseFn = void (*)(void* iter16);

struct Record {
    double born = 0.0;
    double seen = 0.0;
    int32_t initialLeft = 0;
    int32_t lastLeft = 0;
    bool undone = false;
    int lastFrame = 0;
};

struct Birth {
    double t = 0.0;
    rw::Vector3 pos{};
};

uintptr_t g_gameBase = 0;
rw::mem::Hook g_updateHook{};
rw::mem::Hook g_fireHook{};
rw::mem::CritSec g_lock{};
std::unordered_map<uint8_t*, Record> g_known;
std::deque<Birth> g_births;
std::atomic<bool> g_enabled{true};
std::atomic<int> g_crashesAvoided{0};
double g_now = 0.0;
bool g_rewinding = false;
int g_frame = 0;

void releaseBuffers() noexcept {
    rw::mem::CritGuard guard(g_lock);
    std::unordered_map<uint8_t*, Record>().swap(g_known);
    std::deque<Birth>().swap(g_births);
    g_now = 0.0;
    g_rewinding = false;
    g_frame = 0;
}

bool readLeft(const uint8_t* explosion, int32_t& out) noexcept {
    return rw::mem::readVal<int32_t>(reinterpret_cast<uintptr_t>(explosion) + kLeftOff, out);
}

bool writeLeft(uint8_t* explosion, int32_t value) noexcept {
    return rw::mem::writeVal<int32_t>(reinterpret_cast<uintptr_t>(explosion) + kLeftOff, value);
}

uint8_t* lookupPedComp(uint8_t* entity) noexcept {
    uint32_t key = 0;
    if (!rw::mem::readVal<uint32_t>(reinterpret_cast<uintptr_t>(entity) + kEntityKeyOff, key)) {
        return nullptr;
    }
    auto fn = reinterpret_cast<PedCompFn>(g_gameBase + kPedCompRva);
    return fn(key);
}

// Guards a build 1.0.2.1 null-deref at +0x1FD4CFE when a non-ped entity carries an
// attached ped child whose sub-object from kPedSub is non-null.
bool onFireCheck(void* mgr, uint8_t* entity) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        auto origFn = reinterpret_cast<FireCheckFn>(g_fireHook.orig);
        return origFn != nullptr ? origFn(mgr, entity) : false;
    }
    if (entity != nullptr && g_gameBase != 0) {
        uint32_t entityKey = 0;
        const bool haveKey = rw::mem::readVal<uint32_t>(
            reinterpret_cast<uintptr_t>(entity) + kEntityKeyOff, entityKey);
        auto pedCompFn = reinterpret_cast<PedCompFn>(g_gameBase + kPedCompRva);
        if (haveKey && pedCompFn(entityKey) == nullptr) {
            alignas(16) uint8_t iter[16] = {};
            reinterpret_cast<AttachInitFn>(g_gameBase + kAttachInitRva)(iter, entity);
            uint8_t* list = reinterpret_cast<AttachGetFn>(g_gameBase + kAttachGetRva)(iter);
            bool wouldFault = false;
            if (list != nullptr) {
                uint32_t rawCount = 0;
                uintptr_t entries = 0;
                if (rw::mem::readVal<uint32_t>(reinterpret_cast<uintptr_t>(list) + kAttachCountOff, rawCount) &&
                    rw::mem::readPtr(reinterpret_cast<uintptr_t>(list) + kAttachItemsOff, entries)) {
                    const uint32_t n = rawCount & 0xFFu;
                    auto attachAtFn = reinterpret_cast<AttachAtFn>(g_gameBase + kAttachAtRva);
                    auto pedSubFn = reinterpret_cast<PedSubFn>(g_gameBase + kPedSubRva);
                    for (uint32_t i = 0; i < n; ++i) {
                        uint8_t* child = attachAtFn(rawCount, reinterpret_cast<void*>(entries), i);
                        if (child == nullptr) {
                            continue;
                        }
                        uint8_t* comp = lookupPedComp(child);
                        if (comp != nullptr && pedSubFn(comp) != nullptr) {
                            wouldFault = true;
                            break;
                        }
                    }
                }
            }
            // Always release the attachment iterator to prevent leaking its lock.
            reinterpret_cast<AttachReleaseFn>(g_gameBase + kAttachReleaseRva)(iter);
            if (wouldFault) {
                g_crashesAvoided.fetch_add(1, std::memory_order_relaxed);
                return false;
            }
        }
    }

    auto origFn = reinterpret_cast<FireCheckFn>(g_fireHook.orig);
    return origFn != nullptr ? origFn(mgr, entity) : false;
}

void onUpdate(uint8_t* explosion, float dt, uint32_t index) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        auto origFn = reinterpret_cast<UpdateFn>(g_updateHook.orig);
        if (origFn != nullptr) {
            origFn(explosion, dt, index);
        }
        return;
    }
    if (explosion == nullptr) {
        return;
    }

    int32_t curLeft = 0;
    if (!readLeft(explosion, curLeft)) {
        return;
    }

    {
        rw::mem::CritGuard guard(g_lock);
        if (g_enabled.load(std::memory_order_acquire)) {
            const auto [it, added] = g_known.try_emplace(explosion);
            Record& rec = it->second;
            bool isNew = false;

            // Engine recycles finished explosion slots; detect reuse via lifetime jump or idle gap.
            if (added || (!rec.undone && (curLeft > rec.lastLeft || g_now - rec.seen > kReuseGapSec))) {
                rec = Record{g_now, g_now, curLeft, curLeft, false, g_frame};
                isNew = true;
            }
            if (isNew && !g_rewinding) {
                float pos[3] = {};
                (void)rw::mem::readBytes(explosion + kPosOff, pos, sizeof(pos));
                g_births.push_back(Birth{g_now, rw::Vector3{pos[0], pos[1], pos[2], 0.0f}});
                while (!g_births.empty() && g_births.front().t < g_now - kBirthWindowSec) {
                    g_births.pop_front();
                }
            }
            rec.seen = g_now;
            rec.lastFrame = g_frame;

            if (g_rewinding) {
                return;
            }
            if (rec.undone) {
                const uint8_t doneFlag = 1;
                (void)rw::mem::writeVal<uint8_t>(reinterpret_cast<uintptr_t>(explosion) + kOverOff, doneFlag);
                g_known.erase(it);
                return;
            }
        }
    }

    auto origFn = reinterpret_cast<UpdateFn>(g_updateHook.orig);
    if (origFn != nullptr) {
        origFn(explosion, dt, index);
    }

    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    int32_t afterLeft = 0;
    const bool haveAfter = readLeft(explosion, afterLeft);
    rw::mem::CritGuard guard(g_lock);
    if (haveAfter && g_enabled.load(std::memory_order_acquire)) {
        if (const auto it = g_known.find(explosion); it != g_known.end()) {
            it->second.lastLeft = afterLeft;
        }
    }
}

}  // namespace

bool install() {
    if (g_updateHook.active) {
        return true;
    }
    if (!rw::mem::isBuildSupported()) {
        return false;
    }
    const uintptr_t base = rw::mem::base();
    const size_t size = rw::mem::imageSize();
    if (base == 0 || size <= kUpdateRva + 16) {
        return false;
    }
    if (!rw::mem::checkPrologue(kUpdateRva, kUpdatePrologue, sizeof(kUpdatePrologue))) {
        return false;
    }

    g_gameBase = base;
    if (size > kAttachReleaseRva + 16 &&
        rw::mem::checkPrologue(kPedCompRva, kPedCompPrologue, sizeof(kPedCompPrologue))) {
        (void)g_fireHook.installRva(kFireCheckRva, kFireCheckPrologue, sizeof(kFireCheckPrologue),
                                    reinterpret_cast<void*>(&onFireCheck));
    }

    if (!g_updateHook.installRva(kUpdateRva, kUpdatePrologue, sizeof(kUpdatePrologue),
                                 reinterpret_cast<void*>(&onUpdate))) {
        g_fireHook.remove();
        g_gameBase = 0;
        return false;
    }
    return true;
}

void uninstall() {
    g_updateHook.remove();
    g_fireHook.remove();
    g_gameBase = 0;
    g_crashesAvoided.store(0, std::memory_order_relaxed);
    releaseBuffers();
}

bool isInstalled() noexcept {
    return g_updateHook.active;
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

bool isRewinding() {
    rw::mem::CritGuard guard(g_lock);
    return g_rewinding;
}

void clock(double now) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    rw::mem::CritGuard guard(g_lock);
    g_now = now;
}

void rewind() {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    rw::mem::CritGuard guard(g_lock);
    // Jumping by 10 on entry immediately marks blasts untouched since before rewind as stale.
    g_frame += g_rewinding ? 1 : kRewindEnterFrameJump;
    g_rewinding = true;
}

int lit(double since, rw::Vector3* out, int cap) {
    if (!g_enabled.load(std::memory_order_acquire) || out == nullptr || cap <= 0) {
        return 0;
    }
    rw::mem::CritGuard guard(g_lock);
    int count = 0;
    while (count < cap && !g_births.empty() && g_births.back().t > since) {
        out[count++] = g_births.back().pos;
        g_births.pop_back();
    }
    return count;
}

int resume(double target) {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return 0;
    }
    rw::mem::CritGuard guard(g_lock);
    if (!g_rewinding) {
        return 0;
    }
    g_rewinding = false;
    int undone = 0;
    const int deltaMs = static_cast<int>((g_now - target) * 1000.0);

    for (auto it = g_known.begin(); it != g_known.end();) {
        Record& rec = it->second;
        // UAF guard: if the game stopped ticking this slot, its memory may already be recycled or freed.
        if (g_frame - rec.lastFrame > kStaleFrameLimit) {
            it = g_known.erase(it);
            continue;
        }
        if (rec.born > target) {
            rec.undone = true;
            ++undone;
        } else {
            const int32_t nextLeft = std::min(rec.initialLeft, rec.lastLeft + deltaMs);
            rec.lastLeft = nextLeft;
            (void)writeLeft(it->first, nextLeft);
        }
        rec.seen = target;
        ++it;
    }
    g_now = target;
    return undone;
}

void clear() {
    rw::mem::CritGuard guard(g_lock);
    g_known.clear();
    g_births.clear();
    g_now = 0.0;
    g_rewinding = false;
    g_frame = 0;
}

int crashesAvoided() noexcept {
    return g_crashesAvoided.load(std::memory_order_relaxed);
}

}  // namespace rw::explosions
