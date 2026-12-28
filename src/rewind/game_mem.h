// Safe game memory, MinGW-compatible hook wrapper, Win32 RAII locks, chained VEH fault filters,
// TLS-scoped guardedCall (setjmp/longjmp instead of MSVC __try/__except), logging, and offline test seam.
#pragma once

#include <atomic>
#include <csetjmp>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <type_traits>
#include <vector>

#include "vicehook_abi.h"

namespace rw::mem {

// Offline test seam: when fakeBase != 0 (or read/write callbacks are non-null), memory operations
// target the test harness instead of ViceHook/game memory.
struct TestOps {
    uintptr_t fakeBase = 0;
    size_t fakeSize = 0;
    uint32_t fakeBuild = 0;
    bool (*read)(const void* addr, void* out, size_t size) = nullptr;
    bool (*write)(void* addr, const void* in, size_t size) = nullptr;
};

inline TestOps& testOps() noexcept {
    static TestOps g_ops{};
    return g_ops;
}

inline void setTestOps(const TestOps& ops) noexcept { testOps() = ops; }
inline void clearTestOps() noexcept { testOps() = TestOps{}; }

// ---- Zero-dependency Win32 / atomic RAII locks ----

class SpinLock {
public:
    SpinLock() noexcept = default;
    SpinLock(const SpinLock&) = delete;
    SpinLock& operator=(const SpinLock&) = delete;

    void lock() noexcept {
        while (flag_.test_and_set(std::memory_order_acquire)) {
            YieldProcessor();
        }
    }

    bool try_lock() noexcept {
        return !flag_.test_and_set(std::memory_order_acquire);
    }

    void unlock() noexcept {
        flag_.clear(std::memory_order_release);
    }

private:
    std::atomic_flag flag_ = ATOMIC_FLAG_INIT;
};

class CritSec {
public:
    CritSec() noexcept { InitializeCriticalSection(&cs_); }
    ~CritSec() noexcept { DeleteCriticalSection(&cs_); }
    CritSec(const CritSec&) = delete;
    CritSec& operator=(const CritSec&) = delete;

    void lock() noexcept { EnterCriticalSection(&cs_); }
    bool try_lock() noexcept { return TryEnterCriticalSection(&cs_) != FALSE; }
    void unlock() noexcept { LeaveCriticalSection(&cs_); }

private:
    CRITICAL_SECTION cs_{};
};

class SrwLock {
public:
    SrwLock() noexcept = default;
    SrwLock(const SrwLock&) = delete;
    SrwLock& operator=(const SrwLock&) = delete;

    void lock_shared() noexcept { AcquireSRWLockShared(&lock_); }
    bool try_lock_shared() noexcept { return TryAcquireSRWLockShared(&lock_) != FALSE; }
    void unlock_shared() noexcept { ReleaseSRWLockShared(&lock_); }

    void lock() noexcept { AcquireSRWLockExclusive(&lock_); }
    bool try_lock() noexcept { return TryAcquireSRWLockExclusive(&lock_) != FALSE; }
    void unlock() noexcept { ReleaseSRWLockExclusive(&lock_); }

private:
    SRWLOCK lock_ = SRWLOCK_INIT;
};

class SharedLock {
public:
    explicit SharedLock(SrwLock& lock) noexcept : lock_(&lock) { lock_->lock_shared(); }
    ~SharedLock() noexcept {
        if (lock_ != nullptr) lock_->unlock_shared();
    }
    SharedLock(const SharedLock&) = delete;
    SharedLock& operator=(const SharedLock&) = delete;

    void unlock() noexcept {
        if (lock_ != nullptr) {
            lock_->unlock_shared();
            lock_ = nullptr;
        }
    }

private:
    SrwLock* lock_ = nullptr;
};

class UniqueLock {
public:
    explicit UniqueLock(SrwLock& lock) noexcept : lock_(&lock) { lock_->lock(); }
    ~UniqueLock() noexcept {
        if (lock_ != nullptr) lock_->unlock();
    }
    UniqueLock(const UniqueLock&) = delete;
    UniqueLock& operator=(const UniqueLock&) = delete;

    void unlock() noexcept {
        if (lock_ != nullptr) {
            lock_->unlock();
            lock_ = nullptr;
        }
    }

private:
    SrwLock* lock_ = nullptr;
};

class SpinGuard {
public:
    explicit SpinGuard(SpinLock& lock) noexcept : lock_(&lock) { lock_->lock(); }
    ~SpinGuard() noexcept {
        if (lock_ != nullptr) lock_->unlock();
    }
    SpinGuard(const SpinGuard&) = delete;
    SpinGuard& operator=(const SpinGuard&) = delete;

private:
    SpinLock* lock_ = nullptr;
};

class CritGuard {
public:
    explicit CritGuard(CritSec& lock) noexcept : lock_(&lock) { lock_->lock(); }
    ~CritGuard() noexcept {
        if (lock_ != nullptr) lock_->unlock();
    }
    CritGuard(const CritGuard&) = delete;
    CritGuard& operator=(const CritGuard&) = delete;

private:
    CritSec* lock_ = nullptr;
};

// ---- Chained single VEH + TLS guardedCall (replaces MSVC __try/__except) ----

// Return true if the filter handled the fault (e.g. redirected Rip).
using FaultFilter = bool (*)(EXCEPTION_POINTERS* ep);

constexpr size_t kMaxFaultFilters = 8;

struct GuardFrame {
    jmp_buf env{};
    GuardFrame* prev = nullptr;
    uintptr_t safeRsp = 0;
    DWORD faultCode = 0;
    uintptr_t faultAddr = 0;
    volatile bool active = false;
};

struct VehState {
    std::atomic<PVOID> handle{nullptr};
    std::atomic<FaultFilter> filters[kMaxFaultFilters]{};
};

inline VehState& vehState() noexcept {
    static VehState g_veh{};
    return g_veh;
}

inline GuardFrame*& tlsGuardTop() noexcept {
    static thread_local GuardFrame* t_top = nullptr;
    return t_top;
}

extern "C" [[noreturn]] inline void rwGuardTrampoline(GuardFrame* frame) noexcept {
    std::longjmp(frame->env, 1);
}

inline LONG CALLBACK vehDispatch(EXCEPTION_POINTERS* ep) noexcept {
    if (ep == nullptr || ep->ExceptionRecord == nullptr || ep->ContextRecord == nullptr) {
        return EXCEPTION_CONTINUE_SEARCH;
    }

    const DWORD code = ep->ExceptionRecord->ExceptionCode;
    if (code != EXCEPTION_ACCESS_VIOLATION && code != EXCEPTION_IN_PAGE_ERROR) {
        return EXCEPTION_CONTINUE_SEARCH;
    }

    // 1. Registered domain filters run first (e.g., world's kInZoneFault RIP redirect).
    VehState& state = vehState();
    for (size_t i = 0; i < kMaxFaultFilters; ++i) {
        FaultFilter fn = state.filters[i].load(std::memory_order_acquire);
        if (fn != nullptr && fn(ep)) {
            return EXCEPTION_CONTINUE_EXECUTION;
        }
    }

    // 2. TLS-scoped guardedCall recovery: exit VEH cleanly onto a fresh aligned stack frame below GuardFrame.
    GuardFrame* top = tlsGuardTop();
    if (top != nullptr && top->active) {
        top->active = false;
        top->faultCode = code;
        top->faultAddr = reinterpret_cast<uintptr_t>(ep->ExceptionRecord->ExceptionAddress);
        tlsGuardTop() = top->prev;

        CONTEXT* ctx = ep->ContextRecord;
        ctx->Rcx = reinterpret_cast<DWORD64>(top);
        ctx->Rsp = static_cast<DWORD64>(top->safeRsp);
        ctx->Rip = reinterpret_cast<DWORD64>(&rwGuardTrampoline);
        return EXCEPTION_CONTINUE_EXECUTION;
    }

    return EXCEPTION_CONTINUE_SEARCH;
}

inline bool ensureVehInstalled() noexcept {
    VehState& state = vehState();
    if (state.handle.load(std::memory_order_acquire) != nullptr) {
        return true;
    }
    PVOID installed = AddVectoredExceptionHandler(1, &vehDispatch);
    if (installed == nullptr) {
        return false;
    }
    PVOID expected = nullptr;
    if (!state.handle.compare_exchange_strong(expected, installed,
                                              std::memory_order_acq_rel,
                                              std::memory_order_acquire)) {
        RemoveVectoredExceptionHandler(installed);
    }
    return true;
}

inline bool registerFaultFilter(FaultFilter fn) noexcept {
    if (fn == nullptr || !ensureVehInstalled()) {
        return false;
    }
    VehState& state = vehState();
    for (size_t i = 0; i < kMaxFaultFilters; ++i) {
        if (state.filters[i].load(std::memory_order_acquire) == fn) {
            return true;
        }
    }
    for (size_t i = 0; i < kMaxFaultFilters; ++i) {
        FaultFilter expected = nullptr;
        if (state.filters[i].compare_exchange_strong(expected, fn,
                                                     std::memory_order_acq_rel,
                                                     std::memory_order_acquire)) {
            return true;
        }
    }
    return false;
}

inline void unregisterFaultFilter(FaultFilter fn) noexcept {
    if (fn == nullptr) return;
    VehState& state = vehState();
    for (size_t i = 0; i < kMaxFaultFilters; ++i) {
        FaultFilter expected = fn;
        state.filters[i].compare_exchange_strong(expected, nullptr,
                                                 std::memory_order_acq_rel,
                                                 std::memory_order_acquire);
    }
}

inline void shutdownVeh() noexcept {
    VehState& state = vehState();
    for (size_t i = 0; i < kMaxFaultFilters; ++i) {
        state.filters[i].store(nullptr, std::memory_order_release);
    }
    PVOID h = state.handle.exchange(nullptr, std::memory_order_acq_rel);
    if (h != nullptr) {
        RemoveVectoredExceptionHandler(h);
    }
}

// Executes fn() inside a fault-guarded region catching ACCESS_VIOLATION / IN_PAGE_ERROR.
// IMPORTANT: fn must not hold live C++ objects with non-trivial destructors across a fault (use POD helpers only).
// Returns true if fn() completed without faulting, false if a fault was caught and recovered.
template <typename Fn>
__attribute__((noinline)) inline bool guardedCall(Fn&& fn) noexcept {
    if (!ensureVehInstalled()) {
        return false;
    }
    GuardFrame frame{};
    const uintptr_t frameLow = reinterpret_cast<uintptr_t>(&frame);
    // Place trampoline stack safely below GuardFrame (jmp_buf is 256 B on x64) with MS x64 entry alignment (Rsp % 16 == 8).
    frame.safeRsp = ((frameLow - 0x100u) & ~uintptr_t(0xFu)) - 8u;
    frame.prev = tlsGuardTop();
    frame.active = true;
    tlsGuardTop() = &frame;

    if (setjmp(frame.env) == 0) {
        fn();
        frame.active = false;
        tlsGuardTop() = frame.prev;
        return true;
    }
    return false;
}

// ---- Logging ----

inline void logf(const char* fmt, ...) noexcept __attribute__((format(printf, 1, 2)));
inline void logf(const char* fmt, ...) noexcept {
    if (fmt == nullptr || vh::api().logLine == nullptr) {
        return;
    }
    char buf[1024];
    va_list args;
    va_start(args, fmt);
    const int n = std::vsnprintf(buf, sizeof(buf), fmt, args);
    va_end(args);
    if (n >= 0) {
        buf[sizeof(buf) - 1] = '\0';
        vh::logLine(buf);
    }
}

// ---- Game image & safe memory helpers ----

inline uintptr_t base() noexcept {
    const TestOps& ops = testOps();
    if (ops.fakeBase != 0) {
        return ops.fakeBase;
    }
    size_t sz = 0;
    void* img = vh::getGameImage(&sz);
    if (img != nullptr) {
        return reinterpret_cast<uintptr_t>(img);
    }
    return reinterpret_cast<uintptr_t>(vh::getGameBase());
}

inline size_t imageSize() noexcept {
    const TestOps& ops = testOps();
    if (ops.fakeBase != 0) {
        return ops.fakeSize;
    }
    size_t sz = 0;
    (void)vh::getGameImage(&sz);
    return sz;
}

inline bool isBuildSupported() noexcept {
    const TestOps& ops = testOps();
    if (ops.fakeBase != 0) {
        const uint32_t ver = ops.fakeBuild != 0 ? ops.fakeBuild : static_cast<uint32_t>(vh::kSupportedBuild);
        return ver == static_cast<uint32_t>(vh::kSupportedBuild) && ops.fakeSize > 0;
    }
    return vh::getGameVersion() == static_cast<uint32_t>(vh::kSupportedBuild) &&
           base() != 0 && imageSize() > 0;
}

inline bool readBytes(const void* addr, void* out, size_t size) noexcept {
    if (size == 0) return true;
    if (addr == nullptr || out == nullptr || size > (64u * 1024u * 1024u)) return false;

    const TestOps& ops = testOps();
    if (ops.read != nullptr) {
        return ops.read(addr, out, size);
    }
#ifdef RW_UNIT_TEST
    if (ops.fakeBase != 0) {
        return guardedCall([addr, out, size]() noexcept { std::memcpy(out, addr, size); });
    }
#endif
    if (vh::api().memRead != nullptr) {
        return vh::api().memRead(addr, out, size) != FALSE;
    }
    if (ops.fakeBase != 0) {
        return guardedCall([addr, out, size]() noexcept { std::memcpy(out, addr, size); });
    }
    return false;
}

inline bool writeBytes(void* addr, const void* in, size_t size) noexcept {
    if (size == 0) return true;
    if (addr == nullptr || in == nullptr || size > (64u * 1024u * 1024u)) return false;

    const TestOps& ops = testOps();
    if (ops.write != nullptr) {
        return ops.write(addr, in, size);
    }
#ifdef RW_UNIT_TEST
    if (ops.fakeBase != 0) {
        return guardedCall([addr, in, size]() noexcept { std::memcpy(addr, in, size); });
    }
#endif
    if (vh::api().memWrite != nullptr) {
        return vh::api().memWrite(addr, in, size) != FALSE;
    }
    if (ops.fakeBase != 0) {
        return guardedCall([addr, in, size]() noexcept { std::memcpy(addr, in, size); });
    }
    return false;
}

template <typename T>
inline bool readVal(uintptr_t addr, T& out) noexcept {
    static_assert(std::is_trivially_copyable_v<T>, "readVal requires trivially copyable T");
    if (!vh::isValidGamePtr(addr)) return false;
    return readBytes(reinterpret_cast<const void*>(addr), &out, sizeof(T));
}

template <typename T>
inline T readValOr(uintptr_t addr, T fallback = T{}) noexcept {
    T out{};
    return readVal(addr, out) ? out : fallback;
}

template <typename T>
inline bool writeVal(uintptr_t addr, const T& val) noexcept {
    static_assert(std::is_trivially_copyable_v<T>, "writeVal requires trivially copyable T");
    if (!vh::isValidGamePtr(addr)) return false;
    return writeBytes(reinterpret_cast<void*>(addr), &val, sizeof(T));
}

inline bool readPtr(uintptr_t addr, uintptr_t& out) noexcept {
    return readVal<uintptr_t>(addr, out);
}

inline bool checkBytes(uintptr_t addr, const uint8_t* expected, size_t n) noexcept {
    if (expected == nullptr || n == 0 || !vh::isValidGamePtr(addr)) return false;
    if (n <= 64) {
        uint8_t buf[64]{};
        return readBytes(reinterpret_cast<const void*>(addr), buf, n) &&
               std::memcmp(buf, expected, n) == 0;
    }
    std::vector<uint8_t> buf(n);
    return readBytes(reinterpret_cast<const void*>(addr), buf.data(), n) &&
           std::memcmp(buf.data(), expected, n) == 0;
}

inline bool checkPrologue(uintptr_t rva, const uint8_t* expected, size_t n) noexcept {
    const uintptr_t img = base();
    const size_t sz = imageSize();
    if (img == 0 || sz == 0 || rva >= sz || n > sz - rva) return false;
    return checkBytes(img + rva, expected, n);
}

// ---- Inline detour wrapper ----

struct Hook {
    uintptr_t target = 0;
    void* orig = nullptr;
    int id = 0;
    bool active = false;

    bool install(uintptr_t absTarget, const uint8_t* prologue, size_t n, void* detour) noexcept {
        if (active) remove();
        if (absTarget == 0 || detour == nullptr || vh::api().hookInstall == nullptr) return false;
        if (prologue != nullptr && (n == 0 || n > 64)) return false;
        if (prologue != nullptr && !checkBytes(absTarget, prologue, n)) return false;

        // Write straight into member `orig` so worker threads hitting the freshly enabled detour
        // inside hookInstall observe the trampoline instead of nullptr.
        orig = nullptr;
        const int hookId = vh::hookInstall(
            vh::selfModule(),
            reinterpret_cast<void*>(absTarget),
            detour,
            &orig,
            prologue,
            static_cast<int>(n));
        if (hookId <= 0) {
            orig = nullptr;
            return false;
        }
        target = absTarget;
        id = hookId;
        active = true;
        return true;
    }

    bool installRva(uintptr_t rva, const uint8_t* prologue, size_t n, void* detour) noexcept {
        if (!isBuildSupported()) return false;
        const uintptr_t img = base();
        const size_t sz = imageSize();
        if (img == 0 || rva >= sz || n > sz - rva) return false;
        return install(img + rva, prologue, n, detour);
    }

    bool remove() noexcept {
        if (!active || id <= 0) {
            active = false;
            id = 0;
            orig = nullptr;
            target = 0;
            return false;
        }
        const bool ok = vh::hookRemove(id) != FALSE;
        active = false;
        id = 0;
        orig = nullptr;
        target = 0;
        return ok;
    }
};

}  // namespace rw::mem
