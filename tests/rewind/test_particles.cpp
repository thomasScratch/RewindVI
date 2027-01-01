// Offline unit tests for src/rewind/particles.h & particles.cpp against a fake particle engine.
#include "game_mem.h"
#include "particles.h"
#include "vicehook_abi.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <map>
#include <vector>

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

uint8_t* g_img = nullptr;
constexpr size_t kImgSize = 0xB000000u;

constexpr uintptr_t kShowRva = 0x51259D0u;
constexpr uintptr_t kSeeRva = 0x5125A50u;
constexpr uintptr_t kDrawRva = 0x50E1E20u;
constexpr uintptr_t kModulesRva = 0x126950u;

constexpr uintptr_t kSpawnRva = 0x4EBD500u;
constexpr uintptr_t kUpdateRva = 0x4FD2F00u;
constexpr uintptr_t kBirthRva = 0x4AD8E20u;
constexpr uintptr_t kEffectRva = 0x511D60u;
constexpr uintptr_t kDestroyRva = 0x397570u;
constexpr uintptr_t kMakeRva = 0x17F570u;

constexpr uintptr_t kRequestRva = 0x4EBD530u;
constexpr uintptr_t kAppendRva = 0x4FD37C0u;
constexpr uintptr_t kFillRva = 0x55A5BA0u;
constexpr uintptr_t kKillRva = 0x397460u;
constexpr uintptr_t kStopRva = 0x70C80u;
constexpr uintptr_t kCloudOfRva = 0x4ED1510u;

constexpr uintptr_t kBuffersRva = 0x6DCC390u;
constexpr uintptr_t kLastListRva = 0x6DCC3A0u;
constexpr uintptr_t kThisListRva = 0x6DCC3A4u;
constexpr uintptr_t kCloudPoolRva = 0xA92EA40u;
constexpr uintptr_t kCloudGensRva = 0xA92EA28u;
constexpr uintptr_t kEffectPoolRva = 0xA92EA38u;
constexpr uintptr_t kEffectGensRva = 0xA92EA20u;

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

template <typename T>
T& at(void* base, size_t off) {
    return *reinterpret_cast<T*>(static_cast<uint8_t*>(base) + off);
}

struct FakePoint {
    float prev[4];
    float pos[4];
    uint8_t rest[0xB0 - 32];

    float& age() { return *reinterpret_cast<float*>(reinterpret_cast<uint8_t*>(this) + 0x1C); }
    uint32_t& id() { return at<uint32_t>(this, 0x8C); }
    uint32_t id() const {
        uint32_t v = 0;
        std::memcpy(&v, rest + (0x8C - 32), sizeof(v));
        return v;
    }
};
static_assert(sizeof(FakePoint) == 0xB0, "FakePoint size mismatch");

struct FakeBatch {
    FakePoint* first;
    int count;
};

std::map<size_t, void*> g_detours;
int g_nextHookId = 1;
int g_newPerFrame = 3;
int g_draws = 0;
int g_shows = 0;
int g_sees = 0;
float g_boxSeen = -1.0f;
int g_destroyed = 0;
int g_killed = 0;
int g_stopped = 0;
float g_lastDt = -1.0f;
int g_litCount = 0;
uint8_t* g_activeCloud = nullptr;
uint8_t g_frameEffect[0x10A0]{};

uint8_t* listOf(uint8_t* c) { return c + 0x390; }

FakePoint* slotOf(uint8_t* c, int which, int i) {
    return at<FakePoint*>(g_img, kBuffersRva + static_cast<size_t>(which) * 8) +
           at<int>(listOf(c), static_cast<size_t>(which) * 4) + i;
}

void fakeAppend(void* l, const void* p) {
    const int w = at<int>(g_img, kThisListRva);
    int& count = at<int>(l, 8 + static_cast<size_t>(w) * 4);
    FakePoint* dst = at<FakePoint*>(g_img, kBuffersRva + static_cast<size_t>(w) * 8) +
                     at<int>(l, static_cast<size_t>(w) * 4) + count++;
    std::memcpy(dst, p, sizeof(FakePoint));
}

void fakeRequest(void* l, int n) { at<int>(l, 0x18) = n; }
void fakeFill(void*) {}

void fakeDraw(void*, void*, uint8_t* c, float* box) {
    ++g_draws;
    box[0] = static_cast<float>(at<int>(c + 0x390, 8 + static_cast<size_t>(at<int>(g_img, kThisListRva)) * 4));
    box[4] = 9999.0f;
}

void fakeSee(uint8_t* c) {
    ++g_sees;
    g_boxSeen = at<float>(c, 0x240);
}

void fakeShow(uint8_t*) {
    if (g_sees == g_shows + 1) {
        ++g_shows;
    }
}

void fakeSpawn(uint8_t* c, void*, float, bool) {
    fakeRequest(listOf(c), g_newPerFrame);
}

void fakeUpdate(uint8_t* c, void*, void*, float dt) {
    const int w = at<int>(g_img, kLastListRva);
    const int n = at<int>(listOf(c), 8 + static_cast<size_t>(w) * 4);
    for (int i = 0; i < n; ++i) {
        FakePoint p = *slotOf(c, w, i);
        p.age() += dt;
        p.pos[0] += dt * 2.0f;
        if (p.age() < 1.0f) {
            fakeAppend(listOf(c), &p);
        }
    }
}

void fakeBirth(uint8_t* c, void*, void*, float) {
    static uint32_t nextId = 0;
    for (int i = 0; i < g_newPerFrame; ++i) {
        FakePoint p{};
        p.id() = ++nextId;
        fakeAppend(listOf(c), &p);
    }
}

void fakeDestroyEffect(uint8_t*) { ++g_destroyed; }
void fakeKillEffect(uint8_t*) { ++g_killed; }
void fakeStopEffect(uint8_t* e) {
    ++g_stopped;
    e[0x2C3] = 2;
}
void fakeUpdateEffect(uint8_t* e, float dt, void*, void*) {
    g_lastDt = dt;
    at<float>(e, 0xC3C) += dt;
}
void fakeModules(void*, void*, uint8_t*, void*, float dt, FakeBatch* batch, uint16_t, bool still) {
    check("modules called with dt=0, still=true, count<=256",
          dt == 0.0f && still && batch != nullptr && batch->count <= 256);
    if (batch != nullptr) {
        g_litCount += batch->count;
    }
}
uint64_t fakeMake(uint8_t* rule, uint32_t) { return rule != nullptr ? rule[0x80] : 9u; }
uint8_t* fakeCloudOf(uint32_t) { return g_activeCloud; }

void putJump(size_t rva, void* fn) {
    uint8_t code[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};
    std::memcpy(code + 2, &fn, 8);
    std::memcpy(g_img + rva, code, sizeof(code));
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
    if (size != nullptr) *size = kImgSize;
    return g_img;
}
int fakeHookInstall(HMODULE, void* target, void* detour, void** original, const void*, int) {
    const size_t rva = static_cast<uint8_t*>(target) - g_img;
    g_detours[rva] = detour;
    switch (rva) {
        case kSpawnRva: *original = reinterpret_cast<void*>(&fakeSpawn); break;
        case kUpdateRva: *original = reinterpret_cast<void*>(&fakeUpdate); break;
        case kBirthRva: *original = reinterpret_cast<void*>(&fakeBirth); break;
        case kEffectRva: *original = reinterpret_cast<void*>(&fakeUpdateEffect); break;
        case kDestroyRva: *original = reinterpret_cast<void*>(&fakeDestroyEffect); break;
        case kMakeRva: *original = reinterpret_cast<void*>(&fakeMake); break;
        default: return 0;
    }
    return g_nextHookId++;
}
BOOL fakeHookRemove(int) { return TRUE; }

void runFrame(uint8_t* c, float dt) {
    std::swap(at<int>(g_img, kLastListRva), at<int>(g_img, kThisListRva));
    const int w = at<int>(g_img, kThisListRva);
    const int l = at<int>(g_img, kLastListRva);
    reinterpret_cast<void (*)(uint8_t*, void*, float, bool)>(g_detours[kSpawnRva])(c, g_frameEffect, dt, false);
    at<int>(listOf(c), static_cast<size_t>(w) * 4) = 0;
    at<int>(listOf(c), 8 + static_cast<size_t>(w) * 4) = 0;
    at<float>(c, 0x240) = 9e9f;
    at<float>(c, 0x250) = -9e9f;
    const int room = at<int>(listOf(c), 8 + static_cast<size_t>(l) * 4) + at<int>(listOf(c), 0x18);
    reinterpret_cast<void (*)(uint8_t*, void*, void*, float)>(g_detours[kUpdateRva])(c, g_frameEffect, nullptr, dt);
    reinterpret_cast<void (*)(uint8_t*, void*, void*, float)>(g_detours[kBirthRva])(c, g_frameEffect, nullptr, dt);
    check("particle write stays within reserved room", at<int>(listOf(c), 8 + static_cast<size_t>(w) * 4) <= room);
}

std::vector<FakePoint> readPoints(uint8_t* c) {
    const int w = at<int>(g_img, kThisListRva);
    FakePoint* base = slotOf(c, w, 0);
    return {base, base + at<int>(listOf(c), 8 + static_cast<size_t>(w) * 4)};
}

}  // namespace

int main() {
    using namespace rw;

    g_img = static_cast<uint8_t*>(
        VirtualAlloc(nullptr, kImgSize, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE));
    if (g_img == nullptr) {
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

    static FakePoint buffers[2][5952]{};
    static uint8_t cloudPool[0x590 * 4]{};
    static uint16_t cloudGens[4] = {1, 1, 1, 1};
    static uint8_t effectPool[0x10A0 * 112]{};
    static uint8_t effectGensBuf[0x440]{};  // 512 x uint16_t generations + 64 B in-use bitmask at +0x400
    auto* effectGens = reinterpret_cast<uint16_t*>(effectGensBuf);
    effectGens[0] = 1;
    effectGens[1] = 1;
    for (int i = 2; i < 112; ++i) effectGens[i] = 1;

    at<void*>(g_img, kBuffersRva) = buffers[0];
    at<void*>(g_img, kBuffersRva + 8) = buffers[1];
    at<int>(g_img, kThisListRva) = 1;
    at<void*>(g_img, kCloudPoolRva) = cloudPool;
    at<void*>(g_img, kCloudGensRva) = cloudGens;
    at<void*>(g_img, kEffectPoolRva) = effectPool;
    at<void*>(g_img, kEffectGensRva) = effectGens;

    // Wrong prologues must fail install cleanly.
    check("install rejects bad prologues", !particles::install() && !particles::isInstalled());

    // Stamp valid prologues and install.
    std::memcpy(g_img + kShowRva, kShowPrologue, sizeof(kShowPrologue));
    std::memcpy(g_img + kSeeRva, kSeePrologue, sizeof(kSeePrologue));
    std::memcpy(g_img + kDrawRva, kDrawPrologue, sizeof(kDrawPrologue));
    std::memcpy(g_img + kModulesRva, kModulesPrologue, sizeof(kModulesPrologue));
    std::memcpy(g_img + kSpawnRva, kSpawnPrologue, sizeof(kSpawnPrologue));
    std::memcpy(g_img + kUpdateRva, kUpdatePrologue, sizeof(kUpdatePrologue));
    std::memcpy(g_img + kBirthRva, kBirthPrologue, sizeof(kBirthPrologue));
    std::memcpy(g_img + kEffectRva, kEffectPrologue, sizeof(kEffectPrologue));
    std::memcpy(g_img + kDestroyRva, kDestroyPrologue, sizeof(kDestroyPrologue));
    std::memcpy(g_img + kMakeRva, kMakePrologue, sizeof(kMakePrologue));
    check("install succeeds with valid prologues", particles::install() && particles::isInstalled());

    // Redirect helper calls after prologue checks.
    putJump(kRequestRva, reinterpret_cast<void*>(&fakeRequest));
    putJump(kAppendRva, reinterpret_cast<void*>(&fakeAppend));
    putJump(kFillRva, reinterpret_cast<void*>(&fakeFill));
    putJump(kShowRva, reinterpret_cast<void*>(&fakeShow));
    putJump(kSeeRva, reinterpret_cast<void*>(&fakeSee));
    putJump(kDrawRva, reinterpret_cast<void*>(&fakeDraw));
    putJump(kModulesRva, reinterpret_cast<void*>(&fakeModules));
    putJump(kCloudOfRva, reinterpret_cast<void*>(&fakeCloudOf));
    putJump(kKillRva, reinterpret_cast<void*>(&fakeKillEffect));
    putJump(kStopRva, reinterpret_cast<void*>(&fakeStopEffect));

    uint8_t* cloud = cloudPool + 0x590;
    static uint8_t rule[0x80]{};
    at<void*>(cloud, 0x90) = rule;
    g_activeCloud = cloud;

    // 1. Record 100 frames alive + 40 frames dying, then rewind 139 -> 50 and verify bit-exact restore.
    std::map<int, std::vector<FakePoint>> truth;
    for (int i = 0; i < 100; ++i) {
        particles::clock(i * 0.04);
        truth[i] = readPoints(cloud);
        runFrame(cloud, 0.04f);
    }
    g_newPerFrame = 0;
    for (int i = 100; i < 140; ++i) {
        particles::clock(i * 0.04);
        truth[i] = readPoints(cloud);
        runFrame(cloud, 0.04f);
    }
    check("particles die out before rewind", readPoints(cloud).empty());

    bool replayExact = true;
    for (int i = 139; i >= 50; --i) {
        particles::rewindTo(i * 0.04 + 0.001);
        runFrame(cloud, 0.04f);
        const std::vector<FakePoint> got = readPoints(cloud);
        const int w = at<int>(g_img, kThisListRva);
        const bool litOk = (g_litCount == static_cast<int>(got.size()));
        g_litCount = 0;
        const bool drawOk = (g_shows == 140 - i && g_draws == g_shows &&
                             g_boxSeen == static_cast<float>(truth[i].size()));
        const bool idsOk = got.empty()
                               ? (at<uint32_t>(cloud, 0x3DC + static_cast<size_t>(w) * 4) == ~0u)
                               : (at<uint32_t>(cloud, 0x3DC + static_cast<size_t>(w) * 4) == got.front().id() &&
                                  at<uint32_t>(cloud, 0x3E4 + static_cast<size_t>(w) * 4) == got.back().id());
        const bool bytesOk = got.empty() ||
                             std::memcmp(got.data(), truth[i].data(), got.size() * sizeof(FakePoint)) == 0;
        if (!litOk || !drawOk || !idsOk || !bytesOk || got.size() != truth[i].size()) {
            replayExact = false;
            break;
        }
    }
    check("dead particles rewind bit-exact with draw/see/show/id bounds", replayExact);

    particles::resume();
    g_newPerFrame = 3;
    runFrame(cloud, 0.04f);
    check("resume continues particle simulation from cursor", readPoints(cloud).size() == truth[51].size());

    // Generation bump invalidates old cloud history.
    cloudGens[1]++;
    particles::rewindTo(1.0);
    runFrame(cloud, 0.04f);
    check("reused cloud generation ignores stale history", readPoints(cloud).empty());
    particles::resume();

    // 2. Effect lifecycle: held past finish, restored during rewind, undone effect killed & never held.
    uint8_t* eff = effectPool;
    uint8_t* late = effectPool + 0x10A0;
    at<uint16_t>(rule, 0x40) = 1;
    at<void*>(eff, 0) = rule;
    at<void*>(late, 0) = rule;
    const auto updateEff = reinterpret_cast<void (*)(uint8_t*, float, void*, void*)>(g_detours[kEffectRva]);
    const auto destroyEff = reinterpret_cast<void (*)(uint8_t*)>(g_detours[kDestroyRva]);

    g_newPerFrame = 3;
    for (int i = 0; i <= 100; ++i) {
        particles::clock(100.0 + i * 0.04);
        if (i < 4) runFrame(cloud, 0.04f);
        at<float>(cloud, 0x60) = at<float>(cloud, 0x250) = static_cast<float>(i);
        updateEff(eff, 0.04f, nullptr, nullptr);
        if (i > 80) updateEff(late, 0.04f, nullptr, nullptr);
    }
    eff[0x2C3] = 3;
    at<float>(cloud, 0x250) = 0.0f;
    destroyEff(eff);
    check("finished CPU effect held instead of destroyed", g_destroyed == 0 && particles::stats().held == 0);
    particles::clock(104.1);
    check("stats reports 1 held effect", particles::stats().held == 1);

    particles::rewindTo(102.001);
    updateEff(eff, 0.04f, nullptr, nullptr);
    check("rewound effect restores phase, bounds, and elapsed time with dt=0",
          g_lastDt == 0.0f && eff[0x2C3] == 0 &&
          at<float>(cloud, 0x60) == 50.0f && at<float>(cloud, 0x250) == 50.0f &&
          at<float>(eff, 0xC3C) > 1.99f && at<float>(eff, 0xC3C) < 2.01f);
    particles::resume();

    updateEff(late, 0.04f, nullptr, nullptr);
    check("undone effect killed once on resume", g_killed == 1);
    updateEff(late, 0.04f, nullptr, nullptr);
    check("undone effect not killed twice", g_killed == 1);
    destroyEff(late);
    check("undone effect destroyed immediately", g_destroyed == 1);

    g_destroyed = 0;
    particles::clock(103.0);
    check("held effect born after rewind pruned", particles::stats().held == 0);
    destroyEff(eff);
    particles::clock(118.0);
    destroyEff(eff);
    check("held effect retained within 15.5 s window", g_destroyed == 0);
    particles::clock(119.0);
    destroyEff(eff);
    check("held effect released after 15.5 s window", g_destroyed == 1);

    // 3. Exhaust/looping effect preserves stop time across rewind; owner stop during rewind stops on resume.
    uint8_t* exhaust = effectPool + 0x10A0 * 2;
    uint8_t* tyre = effectPool + 0x10A0 * 3;
    static uint8_t noClouds[0x80]{};
    at<void*>(exhaust, 0) = noClouds;
    at<void*>(tyre, 0) = noClouds;
    exhaust[0x2C3] = 1;
    tyre[0x2C3] = 1;
    for (int i = 0; i <= 50; ++i) {
        particles::clock(150.0 + i * 0.04);
        if (i == 25) exhaust[0x2C3] = 2;
        updateEff(exhaust, 0.04f, nullptr, nullptr);
        updateEff(tyre, 0.04f, nullptr, nullptr);
    }
    particles::rewindTo(150.5);
    updateEff(exhaust, 0.04f, nullptr, nullptr);
    updateEff(tyre, 0.04f, nullptr, nullptr);
    check("exhaust and tyre restored to playing phase", exhaust[0x2C3] == 1 && tyre[0x2C3] == 1);
    tyre[0x2C3] = 2;
    updateEff(tyre, 0.04f, nullptr, nullptr);
    check("owner stop during rewind stays playing until resume", tyre[0x2C3] == 1);
    particles::resume();
    updateEff(exhaust, 0.04f, nullptr, nullptr);
    updateEff(tyre, 0.04f, nullptr, nullptr);
    check("tyre stops immediately on resume while exhaust continues",
          g_stopped == 1 && tyre[0x2C3] == 2 && exhaust[0x2C3] == 1);
    particles::clock(151.1);
    updateEff(exhaust, 0.04f, nullptr, nullptr);
    check("exhaust stops again at original 151 s cue", g_stopped == 2 && exhaust[0x2C3] == 2);

    // 4. Full effect pool headroom guard (64/512 reserved).
    std::memset(effectGensBuf + 0x400, 0xFF, 64);
    particles::clock(152.0);
    check("effectsInUse sees full 512-slot pool", particles::stats().effects == 512);
    g_newPerFrame = 3;
    runFrame(cloud, 0.04f);
    runFrame(cloud, 0.04f);
    uint8_t* fire = effectPool + 0x10A0 * 4;
    at<void*>(fire, 0) = rule;
    const int destroyedFull = g_destroyed;
    destroyEff(fire);
    check("full pool refuses holding finished effect", g_destroyed == destroyedFull + 1);
    std::memset(effectGensBuf + 0x400, 0, 64);

    // 5. Empty/GPU-only effect released immediately; saturation evicts oldest/sparsest at 96 cap.
    static uint8_t emptyRule[0x80]{};
    at<uint16_t>(emptyRule, 0x40) = 0;
    uint8_t* emptyEff = effectPool + 0x10A0 * 5;
    at<void*>(emptyEff, 0) = emptyRule;
    particles::clock(200.0);
    const int destroyedEmpty = g_destroyed;
    destroyEff(emptyEff);
    check("empty effect released immediately", g_destroyed == destroyedEmpty + 1);

    g_newPerFrame = 5;
    particles::clock(201.0);
    runFrame(cloud, 0.04f);
    particles::clock(201.1);
    runFrame(cloud, 0.04f);
    for (int i = 0; i < 96; ++i) {
        uint8_t* slot = effectPool + 0x10A0 * static_cast<size_t>(10 + i);
        at<void*>(slot, 0) = rule;
        particles::clock(202.0 + i * 0.01);
        destroyEff(slot);
    }
    particles::clock(203.0);
    check("held pool reaches cap of 96", particles::stats().held == 96);
    uint8_t* rich = effectPool + 0x10A0 * 106;
    at<void*>(rich, 0) = rule;
    const int destroyedBefore = g_destroyed;
    destroyEff(rich);
    check("97th rich CPU effect kept via eviction", g_destroyed == destroyedBefore);
    destroyEff(effectPool + 0x10A0 * 10);
    check("evicted oldest entry released on next destroy", g_destroyed == destroyedBefore + 1);
    particles::clock(203.1);
    const particles::Stats satStats = particles::stats();
    check("saturation reports 1 evicted and 96 held", satStats.evicted == 1 && satStats.held == 96);

    // 6. GPU -> CPU flip for sparks/embers/explosions while leaving rain on GPU.
    const auto makeCloud = reinterpret_cast<uint64_t (*)(uint8_t*, uint32_t)>(g_detours[kMakeRva]);
    static uint8_t sparks[0x90]{};
    static uint8_t rain[0x90]{};
    sparks[0x80] = 1;
    rain[0x80] = 1;
    at<const char*>(sparks, 0x48) = "exp_grd_grenade_spark_mid";
    at<const char*>(rain, 0x40) = "ent_amb_rain";
    check("makeCloud flips spark/exp rule to CPU and leaves rain on GPU",
          makeCloud(sparks, 0) == 0 && makeCloud(rain, 0) == 1 && makeCloud(nullptr, 0) == 9);

    // 7. setEnabled(false) clears/frees history, drains held effects, and passes hooks straight through;
    //    setEnabled(true) resumes recording cleanly from empty history.
    {
        const int killedBefore = g_killed;
        const int destroyedBeforeDis = g_destroyed;
        particles::setEnabled(false);
        check("setEnabled(false) clears stats and disables module",
              !particles::isEnabled() && !particles::isRewinding() &&
              particles::stats().bytes == 0 && particles::stats().kept == 0);

        sparks[0x80] = 1;
        check("disabled makeCloud passes through without flipping GPU byte",
              makeCloud(sparks, 0) == 1 && sparks[0x80] == 1);

        // Held effect from section 5 is evicted/killed on next onEffect while disabled.
        updateEff(rich, 0.04f, nullptr, nullptr);
        check("disabled onEffect kills previously held effect", g_killed == killedBefore + 1);
        destroyEff(rich);
        check("disabled onDestroy passes straight through", g_destroyed == destroyedBeforeDis + 1);

        // Cloud updates while disabled must not record or allocate.
        particles::clock(300.0);
        runFrame(cloud, 0.04f);
        check("disabled onUpdate records zero bytes", particles::stats().bytes == 0);

        particles::setEnabled(true);
        particles::clock(301.0);
        runFrame(cloud, 0.04f);
        particles::clock(301.1);
        check("re-enabled particles resume fresh recording",
              particles::isEnabled() && particles::stats().kept == 1 && particles::stats().bytes > 0);
    }

    particles::clear();
    particles::uninstall();
    check("uninstall clears installed state", !particles::isInstalled() && !particles::isRewinding());

    vh::resetForTest();
    VirtualFree(g_img, 0, MEM_RELEASE);
    g_img = nullptr;

    std::printf("test_particles: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
