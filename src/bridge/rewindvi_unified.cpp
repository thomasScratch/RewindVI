// Unified single-ASI entry point merging src/bridge (C11) and src/rewind (C++17)
// into one ViceHook plugin: build\RewindVI.asi.
// Compiled exclusively with -DRWVI_UNIFIED_BUILD.

#include <atomic>

#include "../rewind/rewind_main.h"

extern "C" {
void rvi_sc_detach_safe(void);
void rvi_unified_inflight_enter(void);
void rvi_unified_inflight_leave(void);
LONG rvi_unified_inflight_count(void);
void rvi_unified_mark_stopping(void);
bool rvi_unified_is_stopping(void);
bool rvi_unified_attach(HMODULE hMod);
void rvi_unified_register_standalone(HMODULE hMod, void (*unload_fn)(void));
void rvi_unified_script_main(void);
void rvi_unified_unload(void);
void rvi_unified_unsubscribe_all(void);
void rvi_unified_reset_vm(void);
void rvi_unified_script_unregister(HMODULE hMod);
void rvi_unified_delete_cs_if_idle(void);
}

namespace {

std::atomic<bool> g_bridge_attached{false};
std::atomic<bool> g_rw_attached{false};
std::atomic<bool> g_scripts_registered{false};
std::atomic<bool> g_kb_registered{false};
std::atomic<bool> g_registered_via_rw{false};

void combinedOnKey(DWORD key, WORD repeats, BYTE scanCode, BOOL isExtended,
                   BOOL isWithAlt, BOOL wasDownBefore, BOOL isUpNow) {
    if (rvi_unified_is_stopping()) {
        return;
    }
    rvi_unified_inflight_enter();
    if (!rvi_unified_is_stopping() && g_rw_attached.load(std::memory_order_acquire)) {
        rw::main::onKey(key, repeats, scanCode, isExtended, isWithAlt, wasDownBefore, isUpNow);
    }
    rvi_unified_inflight_leave();
}

void combinedUnload() {
    rvi_unified_mark_stopping();
    const bool rwOk = g_rw_attached.load(std::memory_order_acquire);
    if (rwOk) {
        rw::main::markStopping();
    }
    if (g_bridge_attached.load(std::memory_order_acquire)) {
        rvi_unified_unload();
    }
    if (rwOk) {
        rvi_unified_inflight_enter();
        rw::main::unload();
        rvi_unified_inflight_leave();
    }
}

}  // namespace

extern "C" BOOL APIENTRY DllMain(HMODULE hMod, DWORD reason, LPVOID lpReserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hMod);

        const bool brOk = rvi_unified_attach(hMod);
        const bool rwOk = rw::main::initForUnified(hMod);
        g_bridge_attached.store(brOk, std::memory_order_release);
        g_rw_attached.store(rwOk, std::memory_order_release);

        if (rwOk) {
            rw::vh::scriptRegister(hMod, rw::main::scriptMain);
            if (brOk) {
                rw::vh::scriptRegisterAdditionalThread(hMod, rvi_unified_script_main);
            }
            rw::vh::scriptRegisterAdditionalThread(hMod, rw::main::makeGhosts);
            for (int i = 0; i < 4; ++i) {
                rw::vh::scriptRegisterAdditionalThread(hMod, rw::main::makeCars);
            }
            for (int i = 0; i < 4; ++i) {
                rw::vh::scriptRegisterAdditionalThread(hMod, rw::main::makeDrivers);
            }
            rw::vh::unloadHandlerRegister(hMod, combinedUnload);
            rw::vh::keyboardHandlerRegister(combinedOnKey);
            g_kb_registered.store(true, std::memory_order_release);
            g_registered_via_rw.store(true, std::memory_order_release);
            g_scripts_registered.store(true, std::memory_order_release);
        } else if (brOk) {
            rvi_unified_register_standalone(hMod, combinedUnload);
            g_registered_via_rw.store(false, std::memory_order_release);
            g_scripts_registered.store(true, std::memory_order_release);
        }
    } else if (reason == DLL_PROCESS_DETACH) {
        rvi_unified_mark_stopping();
        const bool brOk = g_bridge_attached.load(std::memory_order_acquire);
        const bool rwOk = g_rw_attached.load(std::memory_order_acquire);
        if (rwOk) {
            rw::main::markStopping();
        }
        // Loader-lock safe: flips g_sc_frozen = 0 + CAS restores eff_ts only.
        rvi_sc_detach_safe();

        if (lpReserved == nullptr) {
            if (brOk) {
                rvi_unified_unsubscribe_all();
            }
            if (rwOk) {
                rw::main::unsubscribeIpc();
            }
            if (brOk) {
                rvi_unified_reset_vm();
            }
            if (g_kb_registered.exchange(false, std::memory_order_acq_rel)) {
                rw::vh::keyboardHandlerUnregister(combinedOnKey);
            }
            if (g_scripts_registered.exchange(false, std::memory_order_acq_rel)) {
                if (g_registered_via_rw.load(std::memory_order_acquire)) {
                    rw::vh::scriptUnregister(hMod);
                } else if (brOk) {
                    rvi_unified_script_unregister(hMod);
                }
            }
            // Drain unified g_inflight (covers bridge + rewind IPC + key + script callbacks).
            for (int wait = 0; wait < 500 && rvi_unified_inflight_count() != 0; ++wait) {
                Sleep(1u);
            }
            if (rwOk) {
                rw::main::detachTeardown();
            }
            rvi_unified_delete_cs_if_idle();
        }
    }
    return TRUE;
}
