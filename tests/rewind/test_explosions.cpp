// Offline unit tests for src/rewind/explosions.h & explosions.cpp using fake memory + hooks.
#include "explosions.h"
#include "game_mem.h"
#include "vicehook_abi.h"

#include <cstdint>
#include <cstdio>
#include <cstring>

namespace {

int g_passed = 0;
int g_failed = 0;

void check(const char* name, bool ok) {
    if (ok) {
        ++g_passed;
    } else {
        ++g_failed;
        std::printf("FAIL  %s\n", name);
    }
}

uint8_t* g_game = nullptr;
constexpr size_t kGameSize = 0x5100000u;
constexpr uintptr_t kUpdateRva = 0xF03270u;
constexpr uintptr_t kFireCheckRva = 0x1FD4C30u;
constexpr uintptr_t kPedCompRva = 0x4F013E0u;
constexpr uintptr_t kPedSubRva = 0x4F01450u;
constexpr uintptr_t kAttachInitRva = 0x4F92F10u;
constexpr uintptr_t kAttachGetRva = 0x5042180u;
constexpr uintptr_t kAttachAtRva = 0x4F92F40u;
constexpr uintptr_t kAttachReleaseRva = 0x50422A0u;

constexpr uint8_t kUpdatePrologue[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0x48, 0x83
};
constexpr uint8_t kFireCheckPrologue[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53
};
constexpr uint8_t kPedCompPrologue[12] = {
    0x48, 0x83, 0xEC, 0x28, 0xE8, 0x17, 0x00, 0x00, 0x00, 0x48, 0x8D, 0x48
};

using UpdateFn = void (*)(uint8_t*, float, uint32_t);
using FireCheckFn = bool (*)(void*, uint8_t*);

UpdateFn g_updateDetour = nullptr;
FireCheckFn g_fireDetour = nullptr;
int g_nextHookId = 1;
int g_updates = 0;
int g_fireOrigCalls = 0;
int g_attachReleased = 0;
uint8_t g_fakeChild[0x100]{};
uint8_t g_fakeAttachList[0x20]{};
uint8_t g_fakePedComp[0x40]{};

int32_t& leftMs(uint8_t* e) {
    return *reinterpret_cast<int32_t*>(e + 0x111C);
}

void fakeOrigUpdate(uint8_t* e, float dt, uint32_t) {
    ++g_updates;
    leftMs(e) -= static_cast<int32_t>(dt * 1000.0f + 0.5f);
}

bool fakeOrigFireCheck(void*, uint8_t*) {
    ++g_fireOrigCalls;
    return true;
}

uint8_t* fakePedComp(uint32_t key) {
    return key == 2u ? g_fakePedComp : nullptr;
}

void* fakePedSub(void*) {
    return g_fakePedComp;  // non-null triggers crash-guard path
}

void fakeAttachInit(void*, void*) {}
uint8_t* fakeAttachGet(void*) { return g_fakeAttachList; }
uint8_t* fakeAttachAt(uint32_t, void*, uint32_t) { return g_fakeChild; }
void fakeAttachRelease(void*) { ++g_attachReleased; }

void putJump(size_t rva, void* fn) {
    uint8_t code[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};
    std::memcpy(code + 2, &fn, 8);
    std::memcpy(g_game + rva, code, sizeof(code));
}

BOOL fakeMemRead(const void* addr, void* out, size_t size) {
    std::memcpy(out, addr, size);
    return TRUE;
}

BOOL fakeMemWrite(void* addr, const void* in, size_t size) {
    std::memcpy(addr, in, size);
    return TRUE;
}

uint32_t fakeGameVersion() { return static_cast<uint32_t>(rw::vh::kSupportedBuild); }

void* fakeGameImage(size_t* size) {
    if (size != nullptr) *size = kGameSize;
    return g_game;
}

int fakeHookInstall(HMODULE, void* target, void* detour, void** original, const void*, int) {
    const uintptr_t rva = reinterpret_cast<uintptr_t>(target) - reinterpret_cast<uintptr_t>(g_game);
    if (rva == kUpdateRva) {
        g_updateDetour = reinterpret_cast<UpdateFn>(detour);
        *original = reinterpret_cast<void*>(&fakeOrigUpdate);
        return g_nextHookId++;
    }
    if (rva == kFireCheckRva) {
        g_fireDetour = reinterpret_cast<FireCheckFn>(detour);
        *original = reinterpret_cast<void*>(&fakeOrigFireCheck);
        return g_nextHookId++;
    }
    return 0;
}

BOOL fakeHookRemove(int) { return TRUE; }

}  // namespace

int main() {
    using namespace rw;

    g_game = static_cast<uint8_t*>(
        VirtualAlloc(nullptr, kGameSize, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE));
    if (g_game == nullptr) {
        std::printf("FAIL  VirtualAlloc failed\n");
        return 1;
    }

    vh::Api api{};
    api.getGameVersion = &fakeGameVersion;
    api.getGameImage = &fakeGameImage;
    api.memRead = &fakeMemRead;
    api.memWrite = &fakeMemWrite;
    api.hookInstall = &fakeHookInstall;
    api.hookRemove = &fakeHookRemove;
    vh::setApiForTest(api);

    // 1. Wrong prologue must fail install cleanly.
    check("install rejects mismatched prologue", !explosions::install() && !explosions::isInstalled());

    // Stamp valid prologues and install.
    std::memcpy(g_game + kUpdateRva, kUpdatePrologue, sizeof(kUpdatePrologue));
    std::memcpy(g_game + kFireCheckRva, kFireCheckPrologue, sizeof(kFireCheckPrologue));
    std::memcpy(g_game + kPedCompRva, kPedCompPrologue, sizeof(kPedCompPrologue));
    check("install succeeds with valid prologues", explosions::install() && explosions::isInstalled());

    // Redirect helper RVAs after prologue checks for fire-check guard test.
    putJump(kPedCompRva, reinterpret_cast<void*>(&fakePedComp));
    putJump(kPedSubRva, reinterpret_cast<void*>(&fakePedSub));
    putJump(kAttachInitRva, reinterpret_cast<void*>(&fakeAttachInit));
    putJump(kAttachGetRva, reinterpret_cast<void*>(&fakeAttachGet));
    putJump(kAttachAtRva, reinterpret_cast<void*>(&fakeAttachAt));
    putJump(kAttachReleaseRva, reinterpret_cast<void*>(&fakeAttachRelease));

    // 2. Mirror Tenet-VI explosions_test.cpp scenario.
    static uint8_t a[0x1200]{};
    static uint8_t b[0x1200]{};
    static uint8_t c[0x1200]{};
    static uint8_t d[0x1200]{};

    leftMs(a) = 3000;
    *reinterpret_cast<float*>(b + 0x60) = 7.0f;
    leftMs(b) = 3000;

    double t = 10.0;
    for (int i = 0; i < 20; ++i, t += 0.1) {
        explosions::clock(t);
        g_updateDetour(a, 0.1f, 0);
        if (i >= 10) {
            g_updateDetour(b, 0.1f, 1);
        }
    }
    check("active blast lifetimes tick down", leftMs(a) == 1000 && leftMs(b) == 2000);

    // Blast d ended just before rewind; game recycled/freed its memory to 77.
    leftMs(d) = 150;
    g_updateDetour(d, 0.1f, 3);
    leftMs(d) = 77;

    explosions::rewind();
    check("isRewinding true during rewind", explosions::isRewinding());
    const int updatesBefore = g_updates;
    g_updateDetour(a, 0.1f, 0);
    g_updateDetour(b, 0.1f, 1);
    leftMs(c) = 500;
    g_updateDetour(c, 0.1f, 2);
    check("updates frozen during rewind", g_updates == updatesBefore && leftMs(a) == 1000);

    Vector3 marks[4]{};
    check("lit reports blasts born after 10.5 once",
          explosions::lit(10.5, marks, 4) == 2 &&
          marks[1].x == 7.0f &&
          explosions::lit(10.5, marks, 4) == 0);

    check("resume undoes b and c", explosions::resume(10.5) == 2);
    check("isRewinding false after resume", !explosions::isRewinding());
    check("freed blast d left untouched (UAF guard)", leftMs(d) == 77);
    check("surviving blast a recovers elapsed ms", leftMs(a) >= 2390 && leftMs(a) <= 2410);

    g_updateDetour(a, 0.1f, 0);
    g_updateDetour(b, 0.1f, 1);
    g_updateDetour(c, 0.1f, 2);
    check("undone blasts flagged over while survivor continues",
          a[0x1128] == 0 && b[0x1128] == 1 && c[0x1128] == 1);

    // Slot b reused for a new explosion.
    b[0x1128] = 0;
    leftMs(b) = 700;
    explosions::clock(10.6);
    g_updateDetour(b, 0.1f, 1);
    check("reused blast slot ticks cleanly", b[0x1128] == 0 && leftMs(b) == 600);

    // 3. Fire-check null-deref guard always releases attach iterator and skips crashing call.
    if (g_fireDetour != nullptr) {
        static uint8_t nonPed[0x100]{};
        *reinterpret_cast<uint32_t*>(nonPed + 0x9C) = 1u;  // pedComp -> null
        *reinterpret_cast<uint32_t*>(g_fakeChild + 0x9C) = 2u;  // pedComp -> non-null + pedSub -> non-null
        *reinterpret_cast<uint32_t*>(g_fakeAttachList + 0x0C) = 1u;
        void* childPtr = g_fakeChild;
        std::memcpy(g_fakeAttachList + 0x10, &childPtr, sizeof(childPtr));

        const bool res = g_fireDetour(nullptr, nonPed);
        check("fire-check guard blocks null-deref and releases iterator",
              !res && g_attachReleased == 1 && g_fireOrigCalls == 0 &&
              explosions::crashesAvoided() == 1);
    } else {
        check("fire-check detour installed", false);
    }

    // 4. setEnabled(false) releases state and passes update/fire-check hooks straight through.
    {
        explosions::rewind();
        explosions::setEnabled(false);
        check("setEnabled(false) exits rewind and disables module",
              !explosions::isEnabled() && !explosions::isRewinding());
        const int updBefore = g_updates;
        leftMs(a) = 500;
        g_updateDetour(a, 0.1f, 0);
        check("disabled onUpdate passes through untouched", g_updates == updBefore + 1 && leftMs(a) == 400);
        if (g_fireDetour != nullptr) {
            static uint8_t nonPed[0x100]{};
            *reinterpret_cast<uint32_t*>(nonPed + 0x9C) = 1u;
            const int origBefore = g_fireOrigCalls;
            const int relBefore = g_attachReleased;
            check("disabled fire-check passes straight through",
                  g_fireDetour(nullptr, nonPed) && g_fireOrigCalls == origBefore + 1 &&
                  g_attachReleased == relBefore);
        }
        Vector3 tmpMarks[2]{};
        check("disabled lit returns 0 and resume returns 0",
              explosions::lit(0.0, tmpMarks, 2) == 0 && explosions::resume(0.0) == 0);
        explosions::setEnabled(true);
        explosions::clock(20.0);
        leftMs(c) = 800;
        g_updateDetour(c, 0.1f, 2);
        explosions::rewind();
        check("re-enabled explosions track fresh history",
              explosions::isEnabled() && explosions::lit(19.0, tmpMarks, 2) == 1);
    }

    explosions::uninstall();
    check("uninstall clears state", !explosions::isInstalled() && explosions::crashesAvoided() == 0);

    vh::resetForTest();
    VirtualFree(g_game, 0, MEM_RELEASE);
    g_game = nullptr;

    std::printf("test_explosions: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
