// Clean-room implementation of ped task and CVehicleIntelligence capture/restore (build 1794606036).
#include "tasks.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>

#include "game_mem.h"

namespace rw::tasks {
namespace {

// ---- Build 1794606036 RVAs ----
constexpr uintptr_t kEntityOf = 0x4372D0;
constexpr uintptr_t kTaskComp = 0x4DA10F0;
constexpr uintptr_t kGiveTask = 0x1A5F680;
constexpr uintptr_t kTaskPool = 0xAB56668;
constexpr uintptr_t kPureCall = 0x5F40510;

constexpr uintptr_t kVehIntelComp = 0x4FE39F0;
constexpr uintptr_t kSetVehTask = 0x12129F0;
constexpr uintptr_t kClearVehT0 = 0x56B8B70;
constexpr uintptr_t kClearVehT3 = 0x3797B0;
constexpr uintptr_t kResetVehCtrl = 0x56B8E60;

// ---- Offsets & safety caps ----
constexpr size_t kEntType = 0x30;
constexpr size_t kEntEcsKey = 0x9C;
constexpr size_t kPedRootsOff = 0xA80;
constexpr size_t kPedRunningOff = 0x350;
constexpr size_t kPedRunningCountOff = 0x3B8;
constexpr int kPedSlots = 6;
constexpr uint32_t kScriptTaskType = 0xFCu;

constexpr size_t kVehTree0Off = 0x78;
constexpr size_t kVehTree3Off = 0x90;

// Game task pool holds 2500 entries; stay well clear of exhaustion.
constexpr int kMostHeld = 700;
constexpr uint32_t kPoolLimit = 1700;

// ---- Prologue signatures ----
constexpr uint8_t kSigEntityOf[13] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38};
constexpr uint8_t kSigTaskComp[12] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x06, 0x00};
constexpr uint8_t kSigGiveTask[16] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54,
    0x56, 0x57, 0x55, 0x53, 0x48, 0x83, 0xEC, 0x78};
constexpr uint8_t kSigVehIntelComp[13] = {
    0x89, 0xC8, 0x25, 0x00, 0x00, 0x3E, 0x00, 0x3D, 0x00, 0x00, 0x04, 0x00, 0x75};
constexpr uint8_t kSigSetVehTask[13] = {
    0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x30, 0x48, 0x83, 0x3A, 0x00, 0x48, 0x89};
constexpr uint8_t kSigClearVehT0[13] = {
    0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x20, 0xF6, 0x41, 0x08, 0x01, 0x75, 0x16};
constexpr uint8_t kSigClearVehT3[13] = {
    0x56, 0x57, 0x48, 0x83, 0xEC, 0x28, 0xF6, 0x41, 0x08, 0x01, 0x75, 0x2E, 0x48};
constexpr uint8_t kSigResetVehCtrl[13] = {
    0x56, 0x57, 0x48, 0x83, 0xEC, 0x38, 0x48, 0x83, 0xE1, 0xF0, 0x8B, 0x89, 0x9C};

struct TaskPool {
    uint8_t* items = nullptr;
    uint32_t stride = 0;
    uint32_t capacity = 0;
    uint32_t used = 0;
};

using EntityOfFn = uint8_t* (*)(const Entity*);
using CompOfKeyFn = uint8_t* (*)(uint32_t);
using GiveTaskFn = void (*)(const Entity*, void*, uint32_t, float, float, bool, bool, bool, bool);
using CloneFn = void* (*)(void*);
using DeleteFn = void (*)(void*, uint32_t);
using SetVehTaskFn = bool (*)(uint8_t*, void**);
using ClearVehT0Fn = void (*)(uint8_t*, bool);
using ClearVehT3Fn = void (*)(uint8_t*);
using ResetVehCtrlFn = void (*)(uint8_t*);

std::atomic<int> g_held{0};
std::atomic<bool> g_abandoned{false};

template <typename T>
inline T loadPod(const void* ptr) noexcept {
    T val{};
    std::memcpy(&val, ptr, sizeof(T));
    return val;
}

// Per-image tri-state prologue cache (0=unchecked, 1=ok, 2=bad).
// Bypassed when offline testOps are active so tests mutating fake images never observe stale flags.
struct PrologueCache {
    uintptr_t img = 0;
    size_t sz = 0;
    uint8_t taskFns = 0;
    uint8_t vehIntelFns = 0;
};

PrologueCache g_pcache{};

inline bool cacheAvailable() noexcept {
    const auto& ops = mem::testOps();
    return ops.fakeBase == 0 && ops.read == nullptr;
}

uintptr_t taskGame() noexcept {
    if (cacheAvailable() && g_pcache.img != 0 && g_pcache.sz != 0 && g_pcache.taskFns != 0) {
        return (g_pcache.taskFns == 1u) ? g_pcache.img : 0u;
    }
    if (!mem::isBuildSupported()) return 0;
    const uintptr_t img = mem::base();
    const size_t sz = mem::imageSize();
    if (img == 0 || sz == 0) return 0;

    const bool ok = mem::checkPrologue(kEntityOf, kSigEntityOf, sizeof(kSigEntityOf)) &&
                    mem::checkPrologue(kTaskComp, kSigTaskComp, sizeof(kSigTaskComp)) &&
                    mem::checkPrologue(kGiveTask, kSigGiveTask, sizeof(kSigGiveTask));
    if (cacheAvailable()) {
        if (g_pcache.img != img || g_pcache.sz != sz) {
            g_pcache = PrologueCache{};
            g_pcache.img = img;
            g_pcache.sz = sz;
        }
        g_pcache.taskFns = ok ? 1u : 2u;
    }
    return ok ? img : 0u;
}

bool vehIntelReady(uintptr_t img) noexcept {
    if (img == 0) return false;
    if (cacheAvailable() && g_pcache.img == img && g_pcache.sz != 0 && g_pcache.vehIntelFns != 0) {
        return g_pcache.vehIntelFns == 1u;
    }
    const bool ok = mem::checkPrologue(kVehIntelComp, kSigVehIntelComp, sizeof(kSigVehIntelComp)) &&
                    mem::checkPrologue(kSetVehTask, kSigSetVehTask, sizeof(kSigSetVehTask)) &&
                    mem::checkPrologue(kClearVehT0, kSigClearVehT0, sizeof(kSigClearVehT0)) &&
                    mem::checkPrologue(kClearVehT3, kSigClearVehT3, sizeof(kSigClearVehT3)) &&
                    mem::checkPrologue(kResetVehCtrl, kSigResetVehCtrl, sizeof(kSigResetVehCtrl));
    if (cacheAvailable()) {
        const size_t sz = mem::imageSize();
        if (g_pcache.img != img || g_pcache.sz != sz) {
            g_pcache = PrologueCache{};
            g_pcache.img = img;
            g_pcache.sz = sz;
        }
        g_pcache.vehIntelFns = ok ? 1u : 2u;
    }
    return ok;
}

uint32_t hashSubtasksUnsafe(const uint8_t* task, int depth) noexcept {
    if (task == nullptr || depth > 4) return 0;
    const uint32_t d0 = loadPod<uint32_t>(task + 0xD0);
    uint32_t h = (d0 & 0x7FFu) * 0x9E3779B1u;
    const int n = loadPod<int>(task + 0x68);
    if (n <= 0 || n > 8) return h;
    for (int i = 0; i < n; ++i) {
        const uint8_t* sub = loadPod<const uint8_t*>(task + 0x20u + static_cast<size_t>(i) * 8u);
        if (sub != nullptr) {
            h = h * 31u + hashSubtasksUnsafe(sub, depth + 1);
        }
    }
    return h;
}

void destroyTask(void* task) noexcept {
    if (task == nullptr) return;
    mem::guardedCall([task]() noexcept {
        const uintptr_t vtbl = loadPod<uintptr_t>(task);
        if (!vh::isValidGamePtr(vtbl)) return;
        const DeleteFn dtor = loadPod<DeleteFn>(reinterpret_cast<const void*>(vtbl));
        if (dtor != nullptr) {
            dtor(task, 1u);
        }
    });
}

void* cloneTask(uintptr_t img, uint8_t* task) noexcept {
    if (img == 0 || task == nullptr) return nullptr;
    void* copy = nullptr;
    const bool ok = mem::guardedCall([img, task, &copy]() noexcept {
        const TaskPool* pool = loadPod<const TaskPool*>(reinterpret_cast<const void*>(img + kTaskPool));
        if (pool == nullptr || pool->used > kPoolLimit || pool->items == nullptr) return;

        const uintptr_t tAddr = reinterpret_cast<uintptr_t>(task);
        const uintptr_t begin = reinterpret_cast<uintptr_t>(pool->items);
        const size_t span = static_cast<size_t>(pool->stride) * pool->capacity;
        if (tAddr < begin || tAddr - begin >= span) return;

        const uintptr_t vtbl = loadPod<uintptr_t>(task);
        if (!vh::isValidGamePtr(vtbl)) return;
        const uintptr_t cloneAddr = loadPod<uintptr_t>(reinterpret_cast<const void*>(vtbl + 4u * sizeof(void*)));
        if (cloneAddr == 0 || cloneAddr == img + kPureCall) return;

        copy = reinterpret_cast<CloneFn>(cloneAddr)(task);
    });
    return ok ? copy : nullptr;
}

std::shared_ptr<void> wrapCopy(void* task) {
    if (task == nullptr) return {};
    g_held.fetch_add(1, std::memory_order_relaxed);
    return std::shared_ptr<void>(task, [](void* ptr) {
        if (!g_abandoned.load(std::memory_order_acquire)) {
            destroyTask(ptr);
            g_held.fetch_sub(1, std::memory_order_relaxed);
        }
    });
}

bool readPedRaw(uintptr_t img, const Entity* e, Doing* out) noexcept {
    bool found = false;
    Doing tmp{};
    const bool ok = mem::guardedCall([img, e, &found, &tmp]() noexcept {
        uint8_t* ped = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (ped == nullptr || ped[kEntType] != 3) return;
        const uint8_t* comp = reinterpret_cast<CompOfKeyFn>(img + kTaskComp)(loadPod<uint32_t>(ped + kEntEcsKey));
        if (comp == nullptr) return;

        for (int slot = 0; slot < kPedSlots; ++slot) {
            const uint8_t* root = loadPod<const uint8_t*>(comp + kPedRootsOff + static_cast<size_t>(slot) * 8u);
            if (root == nullptr) continue;
            tmp.root = reinterpret_cast<uintptr_t>(root);
            tmp.serial = loadPod<uint32_t>(root + 0x08);
            tmp.type = static_cast<uint16_t>(loadPod<uint32_t>(root + 0xD0) & 0x7FFu);
            tmp.slot = static_cast<int8_t>(slot);
            break;
        }
        if (tmp.slot < 0) return;

        const int count = loadPod<int>(comp + kPedRunningCountOff);
        for (int i = 0; i < count && i < 26; ++i) {
            const uint32_t entry = loadPod<uint32_t>(comp + kPedRunningOff + static_cast<size_t>(i) * 4u);
            if (((entry >> 12) & 0xFu) == 0u && static_cast<int>((entry >> 8) & 0xFu) == tmp.slot) {
                tmp.chain += (entry >> 16) * 0x9E3779B1u;
            }
        }
        found = true;
    });
    if (ok && found) {
        *out = tmp;
        return true;
    }
    return false;
}

bool readVehicleRaw(uintptr_t img, const Entity* e, VehicleDoing* out) noexcept {
    bool found = false;
    VehicleDoing tmp{};
    const bool ok = mem::guardedCall([img, e, &found, &tmp]() noexcept {
        uint8_t* veh = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (veh == nullptr || veh[kEntType] != 2) return;
        const uint8_t* comp = reinterpret_cast<CompOfKeyFn>(img + kVehIntelComp)(loadPod<uint32_t>(veh + kEntEcsKey));
        if (comp == nullptr || (comp[0x08] & 1u) != 0u) return;

        const uint8_t* tree0 = loadPod<const uint8_t*>(comp + kVehTree0Off);
        if (tree0 != nullptr) {
            const int active = loadPod<int>(tree0 + 0x10);
            const int count = loadPod<int>(tree0 + 0x50);
            if (active >= 0 && active < count && count <= 12) {
                const uint8_t* task = loadPod<const uint8_t*>(tree0 + 0x20u + static_cast<size_t>(active) * 8u);
                if (task != nullptr) {
                    tmp.primary.root = reinterpret_cast<uintptr_t>(task);
                    tmp.primary.serial = loadPod<uint32_t>(task + 0x08);
                    tmp.primary.type = static_cast<uint16_t>(loadPod<uint32_t>(task + 0xD0) & 0x7FFu);
                    tmp.primary.slot = static_cast<int8_t>(active);
                    tmp.primary.chain = hashSubtasksUnsafe(task, 0);
                }
            }
        }

        const uint8_t* tree3 = loadPod<const uint8_t*>(comp + kVehTree3Off);
        if (tree3 != nullptr) {
            const int active = loadPod<int>(tree3 + 0x10);
            const int count = loadPod<int>(tree3 + 0x50);
            if (active >= 0 && active < count && count <= 12) {
                const uint8_t* task3 = loadPod<const uint8_t*>(tree3 + 0x20u + static_cast<size_t>(active) * 8u);
                if (task3 != nullptr) {
                    tmp.tempType = static_cast<uint16_t>(loadPod<uint32_t>(task3 + 0xD0) & 0x7FFu);
                    tmp.tempSerial = loadPod<uint32_t>(task3 + 0x08);
                }
            }
        }
        found = true;
    });
    if (ok && found) {
        *out = tmp;
        return true;
    }
    return false;
}

bool givePedRaw(uintptr_t img, const Entity* e, void* task) noexcept {
    return mem::guardedCall([img, e, task]() noexcept {
        reinterpret_cast<GiveTaskFn>(img + kGiveTask)(
            e, task, kScriptTaskType, 0.0f, 0.0f, false, false, false, false);
    });
}

bool clearVehT3Raw(uintptr_t img, const Entity* e) noexcept {
    bool cleared = false;
    const bool ok = mem::guardedCall([img, e, &cleared]() noexcept {
        uint8_t* veh = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (veh == nullptr || veh[kEntType] != 2) return;
        uint8_t* comp = reinterpret_cast<CompOfKeyFn>(img + kVehIntelComp)(loadPod<uint32_t>(veh + kEntEcsKey));
        if (comp == nullptr || (comp[0x08] & 1u) != 0u) return;
        reinterpret_cast<ClearVehT3Fn>(img + kClearVehT3)(comp);
        cleared = true;
    });
    return ok && cleared;
}

bool clearVehT0Raw(uintptr_t img, const Entity* e) noexcept {
    bool cleared = false;
    const bool ok = mem::guardedCall([img, e, &cleared]() noexcept {
        uint8_t* veh = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (veh == nullptr || veh[kEntType] != 2) return;
        uint8_t* comp = reinterpret_cast<CompOfKeyFn>(img + kVehIntelComp)(loadPod<uint32_t>(veh + kEntEcsKey));
        if (comp == nullptr || (comp[0x08] & 1u) != 0u) return;
        reinterpret_cast<ClearVehT0Fn>(img + kClearVehT0)(comp, true);
        cleared = true;
    });
    return ok && cleared;
}

bool setVehTaskRaw(uintptr_t img, const Entity* e, void* task) noexcept {
    bool setOk = false;
    const bool ok = mem::guardedCall([img, e, task, &setOk]() noexcept {
        uint8_t* veh = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (veh == nullptr || veh[kEntType] != 2) {
            destroyTask(task);
            return;
        }
        void* slot = task;
        setOk = reinterpret_cast<SetVehTaskFn>(img + kSetVehTask)(veh, &slot);
    });
    return ok && setOk;
}

void resetVehCtrlRaw(uintptr_t img, const Entity* e) noexcept {
    mem::guardedCall([img, e]() noexcept {
        uint8_t* veh = reinterpret_cast<EntityOfFn>(img + kEntityOf)(e);
        if (veh != nullptr && veh[kEntType] == 2) {
            reinterpret_cast<ResetVehCtrlFn>(img + kResetVehCtrl)(veh);
        }
    });
}

}  // namespace

bool same(const Doing& a, const Doing& b) noexcept {
    return a.slot == b.slot && a.root == b.root && a.serial == b.serial && a.type == b.type;
}

Doing read(const Entity& e, const Doing* before, bool wantCopy) {
    const uintptr_t img = taskGame();
    if (img == 0) return {};
    Doing d;
    if (!readPedRaw(img, &e, &d)) return {};
    if (before != nullptr && same(*before, d)) {
        d.copy = before->copy;
    }
    if (!d.copy && wantCopy && g_held.load(std::memory_order_relaxed) < kMostHeld) {
        if (void* copy = cloneTask(img, reinterpret_cast<uint8_t*>(d.root))) {
            d.copy = wrapCopy(copy);
        }
    }
    return d;
}

bool give(const Entity& e, const Doing& then) {
    const uintptr_t img = taskGame();
    if (img == 0 || !then.copy) return false;
    void* fresh = cloneTask(img, static_cast<uint8_t*>(then.copy.get()));
    if (fresh == nullptr) return false;
    if (!givePedRaw(img, &e, fresh)) {
        destroyTask(fresh);
        return false;
    }
    return true;
}

VehicleDoing readVehicle(const Entity& e, const VehicleDoing* before, bool wantCopy) {
    const uintptr_t img = taskGame();
    if (!vehIntelReady(img)) return {};
    VehicleDoing vd;
    if (!readVehicleRaw(img, &e, &vd)) return {};
    if (vd.primary.root != 0) {
        if (before != nullptr && same(before->primary, vd.primary)) {
            vd.primary.copy = before->primary.copy;
        }
        if (!vd.primary.copy && wantCopy && g_held.load(std::memory_order_relaxed) < kMostHeld) {
            if (void* copy = cloneTask(img, reinterpret_cast<uint8_t*>(vd.primary.root))) {
                vd.primary.copy = wrapCopy(copy);
            }
        }
    }
    return vd;
}

bool restoreVehicle(const Entity& e, const VehicleDoing& then, bool forceFresh) {
    const uintptr_t img = taskGame();
    if (!vehIntelReady(img)) return false;
    VehicleDoing current;
    if (!readVehicleRaw(img, &e, &current)) return false;

    bool changed = false;
    if (current.tempType != 0 &&
        (then.tempType == 0 || current.tempType != then.tempType || current.tempSerial != then.tempSerial)) {
        changed |= clearVehT3Raw(img, &e);
    }

    const bool primaryDiff = !same(current.primary, then.primary) || current.primary.chain != then.primary.chain;
    if (then.primary.copy) {
        if (primaryDiff || changed || forceFresh) {
            if (void* fresh = cloneTask(img, static_cast<uint8_t*>(then.primary.copy.get()))) {
                changed |= setVehTaskRaw(img, &e, fresh);
            }
        }
    } else if (then.primary.slot < 0 && current.primary.slot >= 0) {
        changed |= clearVehT0Raw(img, &e);
    }

    if (changed) {
        resetVehCtrlRaw(img, &e);
    }
    return changed;
}

int held() noexcept { return g_held.load(std::memory_order_relaxed); }
void abandon() noexcept {
    g_abandoned.store(true, std::memory_order_release);
    g_pcache = PrologueCache{};
}

}  // namespace rw::tasks
