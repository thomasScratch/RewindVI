// Offline unit tests for src/rewind/stats.h & stats.cpp (stat undo journal + world/progression rollback).
#include "game_mem.h"
#include "stats.h"
#include "vicehook_abi.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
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

int32_t g_statInt = 10;
float g_statFloat = 1.5f;
double g_rel = 90.0;
double g_heat = 0.0;

void origSetInt(const rw::stats::StatId*, const int32_t* v, const uint64_t*) {
    g_statInt = *v;
}
void origIncInt(const rw::stats::StatId*, const int32_t* d, const uint64_t*) {
    g_statInt = static_cast<int32_t>(static_cast<uint32_t>(g_statInt) + static_cast<uint32_t>(*d));
}
void origSetFloat(const rw::stats::StatId*, const float* v, const uint64_t*) {
    g_statFloat = *v;
}
void origIncFloat(const rw::stats::StatId*, const float* d, const uint64_t*) {
    g_statFloat += *d;
}
int32_t readInt(const rw::stats::StatId*) { return g_statInt; }
float readFloat(const rw::stats::StatId*) { return g_statFloat; }

BOOL fakeFieldGet(rw::Entity, const char* name, double* value) {
    if (std::strcmp(name, "relationship.value") == 0) {
        *value = g_rel;
        return TRUE;
    }
    if (std::strcmp(name, "police.heat_tier") == 0) {
        *value = g_heat;
        return TRUE;
    }
    return FALSE;
}

BOOL fakeFieldSet(rw::Entity, const char* name, double value) {
    if (std::strcmp(name, "relationship.value") == 0) {
        g_rel = value;
        return TRUE;
    }
    if (std::strcmp(name, "police.heat_tier") == 0) {
        g_heat = value;
        return TRUE;
    }
    return FALSE;
}

bool fakeRead(const void* addr, void* out, size_t size) {
    std::memcpy(out, addr, size);
    return true;
}

bool fakeWrite(void* addr, const void* in, size_t size) {
    std::memcpy(addr, in, size);
    return true;
}

}  // namespace

int main() {
    using namespace rw;

    // Wire fake ViceHook field callbacks & memory seam (no RWX needed).
    vh::Api api{};
    api.gameFieldGet = &fakeFieldGet;
    api.gameFieldSet = &fakeFieldSet;
    vh::setApiForTest(api);

    // Build minimal fake progression score table layout:
    //   gameImage[0xA94B7A8] -> mgr; mgr[0x140] -> sub; sub[0x28] -> {count=1, ptr=group0}.
    // Using a heap-backed fake image buffer mapped only at the needed pointers via TestOps.
    static uint8_t g_fakeMgr[0x200]{};
    static uint8_t g_fakeSub[0x100]{};
    static uint8_t g_fakeGroup[0x90]{};
    constexpr size_t kImgSize = 0xB000000u;
    static std::vector<uint8_t> g_fakeImage;
    g_fakeImage.resize(kImgSize, 0);

    auto writePtrAt = [](uint8_t* base, size_t off, const void* target) {
        const uintptr_t p = reinterpret_cast<uintptr_t>(target);
        std::memcpy(base + off, &p, sizeof(p));
    };
    writePtrAt(g_fakeImage.data(), 0xA94B7A8u, g_fakeMgr);
    writePtrAt(g_fakeMgr, 0x140u, g_fakeSub);
    const uint32_t groupCount = 1u;
    std::memcpy(g_fakeSub + 0x28u, &groupCount, sizeof(groupCount));
    writePtrAt(g_fakeSub, 0x28u + 8u, g_fakeGroup);
    // Mark slots 1..15 unused (0x80), slot 0 active with score = 12.
    std::memset(g_fakeGroup, 0x80, 16);
    g_fakeGroup[0] = 0x01;
    const int32_t initScore = 12;
    std::memcpy(g_fakeGroup + 0x10u + 4u, &initScore, sizeof(initScore));

    mem::TestOps ops{};
    ops.fakeBase = reinterpret_cast<uintptr_t>(g_fakeImage.data());
    ops.fakeSize = g_fakeImage.size();
    ops.fakeBuild = static_cast<uint32_t>(vh::kSupportedBuild);
    ops.read = &fakeRead;
    ops.write = &fakeWrite;
    mem::setTestOps(ops);

    stats::setOriginalsForTest(&origSetInt, &origIncInt, &origSetFloat, &origIncFloat,
                               &readInt, &readFloat);
    const stats::Detours d = stats::getDetours();
    check("detours exposed", d.setInt && d.incInt && d.setFloat && d.incFloat);

    // 1. Core Tenet-VI stats_test.cpp scenario: rampage mutations + relationship + heat + progression score.
    {
        g_statInt = 10;
        g_statFloat = 1.5f;
        g_rel = 90.0;
        g_heat = 0.0;
        std::memcpy(g_fakeGroup + 0x10u + 4u, &initScore, sizeof(initScore));

        const stats::StatId id{1, 2, 3};
        const uint64_t fl = 1;
        stats::clock(1.0);
        stats::recordWorld(1.0);

        stats::clock(2.0);
        const int32_t inc = 5;
        d.incInt(&id, &inc, &fl);
        check("incInt applied", g_statInt == 15);
        const int32_t psycho = 99;
        d.setInt(&id, &psycho, &fl);
        check("setInt applied", g_statInt == 99);
        const float fInc = 2.5f;
        d.incFloat(&id, &fInc, &fl);
        check("incFloat applied", std::fabs(g_statFloat - 4.0f) < 0.001f);
        g_rel = 72.0;
        g_heat = 2.0;
        const int32_t newScore = 77;
        std::memcpy(g_fakeGroup + 0x10u + 4u, &newScore, sizeof(newScore));
        stats::recordWorld(2.0);

        const int undone = stats::rewindTo(1.5);
        int32_t scoreAfter = 0;
        std::memcpy(&scoreAfter, g_fakeGroup + 0x10u + 4u, sizeof(scoreAfter));
        check("rewindTo reverted 3 stat writes + rel + heat + score", undone == 6);
        check("statInt restored to 10", g_statInt == 10);
        check("statFloat restored to 1.5", std::fabs(g_statFloat - 1.5f) < 0.001f);
        check("relationship restored to 90", std::fabs(g_rel - 90.0) < 0.01);
        check("heat restored to 0", g_heat < 0.5);
        check("progression score restored to 12", scoreAfter == 12);
    }

    // 2. setFloat, no-op writes, NaN/Inf ignored, LIFO ordering, replay guard.
    {
        stats::clear();
        g_statInt = 50;
        g_statFloat = 3.25f;
        const stats::StatId id{4, 5, 6};
        const uint64_t fl = 2;

        stats::clock(5.0);
        const float sameF = 3.25f;
        d.setFloat(&id, &sameF, &fl);  // no change -> not logged
        const float nanF = std::numeric_limits<float>::quiet_NaN();
        const float infF = std::numeric_limits<float>::infinity();
        d.incFloat(&id, &nanF, &fl);
        d.incFloat(&id, &infF, &fl);
        const int32_t zeroI = 0;
        d.incInt(&id, &zeroI, &fl);

        g_statFloat = 3.25f;  // restore after NaN/Inf forwarding to naive fake
        const float targetF = 8.5f;
        d.setFloat(&id, &targetF, &fl);
        const int32_t v1 = 60;
        d.setInt(&id, &v1, &fl);
        const int32_t delta = 7;
        d.incInt(&id, &delta, &fl);
        check("LIFO state before rewind", g_statInt == 67 && std::fabs(g_statFloat - 8.5f) < 1e-4f);

        const int undone = stats::rewindTo(4.0);
        check("only real finite writes undone", undone == 3);
        check("LIFO restored exact initial values", g_statInt == 50 && std::fabs(g_statFloat - 3.25f) < 1e-4f);

        // Second rewind does nothing (replaying guard prevented re-logging).
        check("second rewind has zero entries left", stats::rewindTo(0.0) == 0);
    }

    // 3. INT32_MIN negation safety (no signed UB) & cut() discards without replay.
    {
        stats::clear();
        g_statInt = 0;
        const stats::StatId id{7, 8, 9};
        const uint64_t fl = 1;
        stats::clock(10.0);
        const int32_t minVal = std::numeric_limits<int32_t>::min();
        d.incInt(&id, &minVal, &fl);
        check("incInt INT32_MIN applied", g_statInt == minVal);
        check("rewindTo INT32_MIN reverts cleanly", stats::rewindTo(9.0) == 1 && g_statInt == 0);

        stats::clock(11.0);
        const int32_t add = 42;
        d.incInt(&id, &add, &fl);
        stats::cut(10.5);
        check("cut discards future entry without replaying", stats::rewindTo(9.0) == 0 && g_statInt == 42);
    }

    // 4. 4 Hz world snapshot throttle & clear().
    {
        stats::clear();
        g_rel = 100.0;
        g_heat = 0.0;
        stats::recordWorld(20.0);
        g_rel = 50.0;
        stats::recordWorld(20.1);  // throttled (< 0.25 s)
        stats::recordWorld(20.3);  // accepted (>= 0.25 s)
        g_rel = 20.0;
        check("rewind to 20.15 restores 20.0 snapshot", stats::rewindTo(20.15) >= 1 && std::fabs(g_rel - 100.0) < 0.01);

        // Log cap sanity: push > 4096 entries and ensure bounded rewind.
        stats::clear();
        g_statInt = 0;
        const stats::StatId id{10, 11, 12};
        const uint64_t fl = 1;
        const int32_t one = 1;
        stats::clock(30.0);
        for (int i = 0; i < 4200; ++i) {
            d.incInt(&id, &one, &fl);
        }
        const int cappedUndone = stats::rewindTo(29.0);
        check("undo log bounded at 4096 entries", cappedUndone == 4096);
    }

    // 5. setEnabled(false) clears/frees journal and makes detours O(1) pass-throughs.
    {
        stats::setOriginalsForTest(&origSetInt, &origIncInt, &origSetFloat, &origIncFloat,
                                   &readInt, &readFloat);
        const stats::Detours dd = stats::getDetours();
        const stats::StatId id{20, 21, 22};
        const uint64_t fl = 1;
        g_statInt = 10;
        stats::clock(40.0);
        const int32_t five = 5;
        dd.incInt(&id, &five, &fl);
        stats::setEnabled(false);
        check("setEnabled(false) disables stats module", !stats::isEnabled());
        dd.incInt(&id, &five, &fl);
        check("disabled detour forwards without logging", g_statInt == 20 && stats::rewindTo(0.0) == 0);
        stats::setEnabled(true);
        check("prior history cleared on disable", stats::rewindTo(0.0) == 0);
        stats::clock(41.0);
        dd.incInt(&id, &five, &fl);
        check("re-enabled stats records and rewinds fresh",
              stats::isEnabled() && g_statInt == 25 && stats::rewindTo(40.5) == 1 && g_statInt == 20);
    }

    // 6. Unsupported build refuses install cleanly.
    {
        stats::resetForTest();
        mem::TestOps badOps = ops;
        badOps.fakeBuild = 12345u;
        mem::setTestOps(badOps);
        check("install rejects unsupported build", !stats::install());
    }

    stats::resetForTest();
    mem::clearTestOps();
    vh::resetForTest();

    std::printf("test_stats: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
