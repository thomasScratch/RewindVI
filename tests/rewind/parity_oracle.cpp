// Differential side-by-side parity oracle comparing src/rewind/ against Tenet-VI reference headers.
//
// Compile ONLY when supplying a local read-only Tenet-VI checkout via tools/test_rewind_parity.ps1:
//   g++ -std=c++17 -O2 -Wall -Wextra -Werror -DNOMINMAX -I<RepoRoot> -I<TenetDir>/src -I<TenetDir>/SDK/inc ...
// Never copies Tenet-VI source code into this repository; only compares outputs on identical inputs.

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include "src/rewind/audio.h"
#include "src/rewind/timeline.h"

// Resolved from -I <TenetDir>/src and -I <TenetDir>/SDK/inc.
#include "audio.h"
#include "timeline.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <memory>
#include <random>
#include <vector>

// Stubs required by Tenet-VI's src/audio.cpp when linked for RingBuffer comparison.
extern "C" uint32_t getGameVersion() { return 0; }
extern "C" void* getGameImage(size_t*) { return nullptr; }
extern "C" int hookInstall(HMODULE, void*, void*, void**, const void*, int) { return 0; }

static_assert(sizeof(rw::Entity) == sizeof(::Entity), "Entity layout mismatch");
static_assert(sizeof(rw::Vector3) == sizeof(::Vector3), "Vector3 layout mismatch");

namespace {

constexpr float kTol = 1e-5f;
constexpr double kDTol = 1e-9;

int g_checks = 0;
int g_failed = 0;

void fail(const char* what, int idx, double got, double want) {
    ++g_failed;
    if (g_failed <= 30) {
        std::printf("PARITY FAIL  %s [vec=%d]: rw=%.9g vs tenet=%.9g\n", what, idx, got, want);
    }
}

void cmpBool(const char* what, int idx, bool a, bool b) {
    ++g_checks;
    if (a != b) fail(what, idx, a ? 1.0 : 0.0, b ? 1.0 : 0.0);
}

void cmpInt(const char* what, int idx, int64_t a, int64_t b) {
    ++g_checks;
    if (a != b) fail(what, idx, static_cast<double>(a), static_cast<double>(b));
}

void cmpFloat(const char* what, int idx, float a, float b, float tol = kTol) {
    ++g_checks;
    if (std::isnan(a) != std::isnan(b) || std::fabs(a - b) > tol) {
        fail(what, idx, a, b);
    }
}

void cmpDouble(const char* what, int idx, double a, double b, double tol = kDTol) {
    ++g_checks;
    if (std::isnan(a) != std::isnan(b) || std::fabs(a - b) > tol) {
        fail(what, idx, a, b);
    }
}

void cmpVec(const char* what, int idx, const rw::Vector3& a, const ::Vector3& b, float tol = kTol) {
    cmpFloat(what, idx, a.x, b.x, tol);
    cmpFloat(what, idx, a.y, b.y, tol);
    cmpFloat(what, idx, a.z, b.z, tol);
}

void cmpAngleVec(const char* what, int idx, const rw::Vector3& a, const ::Vector3& b, float tol = kTol) {
    cmpFloat(what, idx, std::remainder(a.x - b.x, rw::kTwoPi), 0.0f, tol);
    cmpFloat(what, idx, std::remainder(a.y - b.y, rw::kTwoPi), 0.0f, tol);
    cmpFloat(what, idx, std::remainder(a.z - b.z, rw::kTwoPi), 0.0f, tol);
}

rw::Vector3 toRwVec(const ::Vector3& v) __attribute__((unused));
rw::Vector3 toRwVec(const ::Vector3& v) { return rw::Vector3{v.x, v.y, v.z, 0.0f}; }
::Vector3 toRefVec(const rw::Vector3& v) { return ::Vector3{v.x, v.y, v.z, 0.0f}; }

void copyStatePair(std::mt19937& rng, double t, bool isVehicle, bool rails,
                   rw::State& rs, ::State& ts) {
    std::uniform_real_distribution<float> posDist(-200.0f, 200.0f);
    std::uniform_real_distribution<float> rotDist(-3.5f, 3.5f);
    std::uniform_real_distribution<float> health01(0.0f, 1.0f);
    std::uniform_real_distribution<float> health1k(0.0f, 1000.0f);
    std::uniform_real_distribution<float> doorDist(0.0f, 1.0f);
    std::uniform_int_distribution<int> bitDist(0, 63);
    std::uniform_int_distribution<int> coin(0, 9);

    rs = rw::State{};
    ts = ::State{};
    rs.t = ts.t = t;
    rs.isVehicle = ts.isVehicle = isVehicle;
    rs.rails = ts.rails = rails;
    rs.dead = ts.dead = (coin(rng) == 0);
    rs.since = ts.since = (coin(rng) == 0);
    rs.pos = rw::Vector3{posDist(rng), posDist(rng), posDist(rng), 0.0f};
    ts.pos = toRefVec(rs.pos);
    rs.rot = rw::Vector3{rotDist(rng), rotDist(rng), rotDist(rng), 0.0f};
    ts.rot = toRefVec(rs.rot);

    const bool use1000 = (coin(rng) < 5);
    rs.body = ts.body = use1000 ? health1k(rng) : health01(rng);
    rs.engine = ts.engine = use1000 ? health1k(rng) : health01(rng);
    rs.tank = ts.tank = use1000 ? health1k(rng) : health01(rng);
    rs.tyres = ts.tyres = static_cast<uint16_t>(bitDist(rng));
    rs.doors = ts.doors = static_cast<uint16_t>(bitDist(rng));
    rs.windows = ts.windows = static_cast<uint16_t>(bitDist(rng));
    rs.brokenParts = ts.brokenParts = static_cast<uint16_t>(coin(rng) % 4);
    rs.groups = ts.groups = static_cast<int16_t>((coin(rng) % 6) - 1);
    rs.loosenParts = ts.loosenParts = doorDist(rng);

    rs.wheelCount = ts.wheelCount = isVehicle ? 4 : 0;
    for (int i = 0; i < 4; ++i) {
        const float sp = rotDist(rng);
        const float spd = posDist(rng) * 0.2f;
        rs.wheels[i] = {sp, spd};
        ts.wheels[i] = {sp, spd};
    }
    for (int i = 0; i < rw::kDoorCount; ++i) {
        const float d = doorDist(rng);
        rs.door[i] = ts.door[i] = d;
    }
}

void cmpState(const char* what, int idx, const rw::State& a, const ::State& b) {
    cmpDouble(what, idx, a.t, b.t);
    cmpBool(what, idx, a.isVehicle, b.isVehicle);
    cmpBool(what, idx, a.dead, b.dead);
    cmpVec(what, idx, a.pos, b.pos);
    cmpAngleVec(what, idx, a.rot, b.rot);
    cmpVec(what, idx, a.vel, b.vel);
    cmpInt(what, idx, a.brokenParts, b.brokenParts);
    cmpInt(what, idx, a.groups, b.groups);
    cmpInt(what, idx, a.tyres, b.tyres);
    cmpInt(what, idx, a.doors, b.doors);
    cmpInt(what, idx, a.windows, b.windows);
    for (int i = 0; i < a.wheelCount; ++i) {
        cmpFloat(what, idx, a.wheels[i].spin, b.wheels[i].spin);
        cmpFloat(what, idx, a.wheels[i].speed, b.wheels[i].speed);
    }
    for (int i = 0; i < rw::kDoorCount; ++i) {
        cmpFloat(what, idx, a.door[i], b.door[i]);
    }
}

void runEulerQuatAndGimbal(std::mt19937& rng) {
    std::uniform_real_distribution<float> ang(-3.14f, 3.14f);
    std::uniform_real_distribution<float> pos(-50.0f, 50.0f);
    std::uniform_real_distribution<float> frac(0.0f, 1.0f);
    std::uniform_real_distribution<float> dtDist(0.01f, 0.5f);

    for (int i = 0; i < 600; ++i) {
        // Inject gimbal-lock pitches on every 10th vector.
        const float pitch = (i % 10 == 0) ? ((i % 20 == 0) ? 1.5707963f : -1.5707963f) : ang(rng);
        const rw::Vector3 rA{pitch, ang(rng), ang(rng), 0.0f};
        const rw::Vector3 rB{ang(rng), ang(rng), ang(rng), 0.0f};
        const float f = frac(rng);
        const float dt = dtDist(rng);

        cmpVec("turnBetween", i, rw::turnBetween(rA, rB, f), ::turnBetween(toRefVec(rA), toRefVec(rB), f));
        cmpVec("spinBetween", i, rw::spinBetween(rA, rB, dt), ::spinBetween(toRefVec(rA), toRefVec(rB), dt));

        const rw::Quat qa = rw::turnOf(rA);
        const ::Quat qref = ::turnOf(toRefVec(rA));
        cmpFloat("turnOf.x", i, qa.x, qref.x);
        cmpFloat("turnOf.y", i, qa.y, qref.y);
        cmpFloat("turnOf.z", i, qa.z, qref.z);
        cmpFloat("turnOf.w", i, qa.w, qref.w);

        const float qArr[4] = {qa.x, qa.y, qa.z, qa.w};
        cmpVec("eulerFromQuat", i, rw::eulerFromQuat(qArr), ::eulerFromQuat(qArr));

        // Build orthonormal 3x4 bases and verify eulerFromMatrix, basisTurned, relative.
        float matA[16]{};
        float matB[16]{};
        const auto fillMat = [](const rw::Vector3& rot, const rw::Vector3& p, float m[16]) {
            const rw::Quat q = rw::turnOf(rot);
            const rw::Vector3 ex = rw::turned(q, rw::Vector3{1, 0, 0, 0});
            const rw::Vector3 ey = rw::turned(q, rw::Vector3{0, 1, 0, 0});
            const rw::Vector3 ez = rw::turned(q, rw::Vector3{0, 0, 1, 0});
            m[0] = ex.x; m[1] = ex.y; m[2] = ex.z; m[3] = 0;
            m[4] = ey.x; m[5] = ey.y; m[6] = ey.z; m[7] = 0;
            m[8] = ez.x; m[9] = ez.y; m[10] = ez.z; m[11] = 0;
            m[12] = p.x; m[13] = p.y; m[14] = p.z; m[15] = 0;
        };
        const rw::Vector3 pA{pos(rng), pos(rng), pos(rng), 0.0f};
        const rw::Vector3 pB{pos(rng), pos(rng), pos(rng), 0.0f};
        fillMat(rA, pA, matA);
        fillMat(rB, pB, matB);

        cmpVec("eulerFromMatrix", i, rw::eulerFromMatrix(matA), ::eulerFromMatrix(matA));
        cmpBool("basisTurned", i, rw::basisTurned(matA, matB), ::basisTurned(matA, matB));
        const rw::Mount rm = rw::relative(matA, matB);
        const ::Mount tm = ::relative(matA, matB);
        cmpVec("relative.pos", i, rm.pos, tm.pos);
        cmpVec("relative.rot", i, rm.rot, tm.rot);
    }
}

void runTrajectoriesAndTeleports(std::mt19937& rng) {
    std::uniform_real_distribution<double> stepDist(0.03, 0.25);
    std::uniform_real_distribution<float> moveDist(-4.0f, 4.0f);
    std::uniform_real_distribution<float> rotStep(-1.4f, 1.4f);
    std::uniform_real_distribution<float> frac(0.0f, 1.0f);
    std::uniform_int_distribution<int> jumpCoin(0, 14);

    for (int trial = 0; trial < 80; ++trial) {
        rw::Timeline rwTl;
        ::Timeline refTl;
        const rw::Entity rwE{static_cast<uint64_t>(trial + 1), 1};
        const ::Entity refE{static_cast<uint64_t>(trial + 1), 1};
        const bool isVeh = (trial % 2 == 0);
        const bool isRail = (trial % 8 == 0);

        double t = 0.0;
        rw::Vector3 curPos{0, 0, 0, 0};
        rw::Vector3 curRot{0, 0, 0, 0};
        for (int k = 0; k < 40; ++k) {
            const double dt = (jumpCoin(rng) == 0 && isVeh) ? 4.5 : stepDist(rng);
            t += dt;
            if (jumpCoin(rng) == 0) {
                // Teleport or fast droveOff jump.
                curPos.x += (trial % 3 == 0) ? 400.0f : 120.0f;
            } else {
                curPos.x += moveDist(rng);
                curPos.y += moveDist(rng);
                curPos.z += moveDist(rng) * 0.25f;
            }
            curRot.x += rotStep(rng);
            curRot.y += rotStep(rng) * 0.5f;
            curRot.z += rotStep(rng);

            rw::State rs;
            ::State ts;
            copyStatePair(rng, t, isVeh, isRail, rs, ts);
            rs.pos = curPos;
            ts.pos = toRefVec(curPos);
            rs.rot = curRot;
            ts.rot = toRefVec(curRot);
            rwTl.add(rwE, rs);
            refTl.add(refE, ts);
        }

        const double tMax = t + 1.5;
        for (int q = 0; q < 25; ++q) {
            const double qt = -0.5 + frac(rng) * (tMax + 0.5);
            const auto ra = rwTl.at(rwE, qt);
            const auto ta = refTl.at(refE, qt);
            cmpBool("timeline.at.has_value", trial * 100 + q, ra.has_value(), ta.has_value());
            if (ra && ta) {
                cmpState("timeline.at", trial * 100 + q, *ra, *ta);
            }
            cmpVec("timeline.spinAt", trial * 100 + q,
                   rw::Timeline::spinAt(*rwTl.track(rwE), qt),
                   ::Timeline::spinAt(refTl.tracks().at(refE), qt));
        }

        const double cutAt = t * 0.6;
        rwTl.cut(cutAt);
        refTl.cut(cutAt);
        cmpBool("timeline.cut.exists", trial, rwTl.last(rwE) != nullptr, refTl.last(refE) != nullptr);
        if (rwTl.last(rwE) && refTl.last(refE)) {
            cmpDouble("timeline.cut.last_t", trial, rwTl.last(rwE)->t, refTl.last(refE)->t);
        }
    }
}

void runStandUpAndRepairAndRest(std::mt19937& rng) {
    std::uniform_real_distribution<float> ang(-3.14f, 3.14f);
    std::uniform_real_distribution<float> bonePos(-2.0f, 2.0f);
    std::uniform_real_distribution<float> frac(0.0f, 1.0f);

    for (int i = 0; i < 400; ++i) {
        // standUp with random multi-bone ragdoll poses (including kUnread slots).
        rw::State rs;
        ::State ts;
        copyStatePair(rng, 1.0, false, false, rs, ts);
        auto rp = std::make_shared<rw::Pose>();
        auto tp = std::make_shared<::Pose>();
        for (int b = 0; b < 5; ++b) {
            if (b == 3) {
                rp->bones.push_back(rw::kUnread);
                tp->bones.push_back(::kUnread);
                continue;
            }
            const rw::Quat q = rw::turnOf(rw::Vector3{ang(rng), ang(rng), ang(rng), 0.0f});
            const int16_t qx = static_cast<int16_t>(std::lround(q.x * 32767.0f));
            const int16_t qy = static_cast<int16_t>(std::lround(q.y * 32767.0f));
            const int16_t qz = static_cast<int16_t>(std::lround(q.z * 32767.0f));
            const int16_t qw = static_cast<int16_t>(std::lround(q.w * 32767.0f));
            const float px = bonePos(rng), py = bonePos(rng), pz = bonePos(rng);
            rp->bones.push_back(rw::Bone{{qx, qy, qz, qw}, {px, py, pz}, {4096, 4096, 4096}});
            tp->bones.push_back(::Bone{{qx, qy, qz, qw}, {px, py, pz}, {4096, 4096, 4096}});
        }
        rs.pose = rp;
        ts.pose = tp;
        const float heading = ang(rng);
        const float lift = 0.2f + frac(rng) * 1.2f;
        rw::standUp(rs, heading, lift);
        ::standUp(ts, heading, lift);
        cmpVec("standUp.pos", i, rs.pos, ts.pos);
        cmpVec("standUp.rot", i, rs.rot, ts.rot);
        for (size_t b = 0; b < rs.pose->bones.size(); ++b) {
            for (int k = 0; k < 4; ++k) {
                cmpInt("standUp.bone.q", i * 10 + static_cast<int>(b),
                       rs.pose->bones[b].q[k], ts.pose->bones[b].q[k]);
            }
            for (int k = 0; k < 3; ++k) {
                cmpFloat("standUp.bone.p", i * 10 + static_cast<int>(b),
                         rs.pose->bones[b].p[k], ts.pose->bones[b].p[k]);
            }
        }

        // repairFor on both 0..1 and 0..1000 scales.
        rw::State rThen, rNow;
        ::State tThen, tNow;
        copyStatePair(rng, 1.0, true, false, rThen, tThen);
        copyStatePair(rng, 2.0, true, false, rNow, tNow);
        if (i % 2 == 0) {
            // Keep same scale on both sides.
            rThen.body = tThen.body = frac(rng) * 1000.0f;
            rNow.body = tNow.body = frac(rng) * 1000.0f;
            rThen.engine = tThen.engine = rNow.engine = tNow.engine = 1000.0f;
            rThen.tank = tThen.tank = rNow.tank = tNow.tank = 1000.0f;
        } else {
            rThen.body = tThen.body = frac(rng);
            rNow.body = tNow.body = frac(rng);
            rThen.engine = tThen.engine = rNow.engine = tNow.engine = 1.0f;
            rThen.tank = tThen.tank = rNow.tank = tNow.tank = 1.0f;
        }
        const rw::Repair rr = rw::repairFor(rThen, rNow);
        const ::Repair tr = ::repairFor(tThen, tNow);
        cmpBool("repairFor.any", i, rr.any, tr.any);
        cmpBool("repairFor.whole", i, rr.whole, tr.whole);
        cmpInt("repairFor.fixTyres", i, rr.fixTyres, tr.fixTyres);
        cmpInt("repairFor.burstTyres", i, rr.burstTyres, tr.burstTyres);
        cmpInt("repairFor.dropDoors", i, rr.dropDoors, tr.dropDoors);
        cmpInt("repairFor.dropWindows", i, rr.dropWindows, tr.dropWindows);

        // harderBefore, wholerBefore, atRest.
        rw::State rMid;
        ::State tMid;
        copyStatePair(rng, 1.5, true, false, rMid, tMid);
        const std::deque<rw::State> rTrack{rThen, rMid, rNow};
        const std::deque<::State> tTrack{tThen, tMid, tNow};
        cmpBool("harderBefore", i, rw::harderBefore(rTrack, rMid, rNow.body), ::harderBefore(tTrack, tMid, tNow.body));
        cmpBool("wholerBefore", i, rw::wholerBefore(rTrack, rMid), ::wholerBefore(tTrack, tMid));
        cmpBool("atRest", i, rw::atRest(rTrack), ::atRest(tTrack));
    }
}

void runShotsFramingMarksBurns(std::mt19937& rng) {
    std::uniform_real_distribution<float> pos(-100.0f, 100.0f);
    std::uniform_real_distribution<float> ang(-3.14f, 3.14f);
    std::uniform_real_distribution<float> fov(30.0f, 90.0f);
    std::uniform_real_distribution<double> tDist(0.0, 20.0);

    std::deque<rw::Shot> rShots;
    std::deque<::Shot> tShots;
    double curT = 0.0;
    for (int i = 0; i < 60; ++i) {
        curT += 0.25;
        const rw::Vector3 p{i % 15 == 0 ? 500.0f : pos(rng) * 0.1f, pos(rng) * 0.1f, pos(rng) * 0.1f, 0.0f};
        const rw::Vector3 r{ang(rng), ang(rng), ang(rng), 0.0f};
        const float f = fov(rng);
        rShots.push_back(rw::Shot{curT, p, r, f});
        tShots.push_back(::Shot{curT, toRefVec(p), toRefVec(r), f});
    }
    for (int i = 0; i < 200; ++i) {
        const double qt = tDist(rng);
        const rw::Shot rs = rw::shotAt(rShots, qt);
        const ::Shot ts = ::shotAt(tShots, qt);
        cmpVec("shotAt.pos", i, rs.pos, ts.pos);
        cmpVec("shotAt.rot", i, rs.rot, ts.rot);
        cmpFloat("shotAt.fov", i, rs.fov, ts.fov);

        const rw::Vector3 eye{pos(rng), pos(rng), pos(rng), 0.0f};
        const rw::Vector3 look{ang(rng), ang(rng), ang(rng), 0.0f};
        const rw::Vector3 mid{pos(rng), pos(rng), pos(rng), 0.0f};
        const rw::Vector3 rf = rw::framing(eye, look, mid);
        const ::Vector3 tf = ::framing(toRefVec(eye), toRefVec(look), toRefVec(mid));
        cmpVec("framing", i, rf, tf);
        cmpVec("cameraFor", i, rw::cameraFor(rf, look, mid), ::cameraFor(tf, toRefVec(look), toRefVec(mid)));
    }

    std::vector<rw::GroundMark> rMarks;
    std::vector<::GroundMark> tMarks;
    for (int i = 0; i < 50; ++i) {
        const float x = static_cast<float>(i);
        const double born = 2.0 + i * 0.2;
        rMarks.push_back({x, 1.0f, 2.0f, born});
        tMarks.push_back({x, 1.0f, 2.0f, born});
    }
    rw::Burn rBurn{};
    ::Burn tBurn{};
    for (int i = 0; i < 200; ++i) {
        const float x = static_cast<float>(i % 60);
        const double qt = tDist(rng);
        cmpBool("markUndone", i, rw::markUndone(rMarks, x, 1.0f, 2.0f, qt),
                ::markUndone(tMarks, x, 1.0f, 2.0f, qt));
        const uint16_t gen = static_cast<uint16_t>((i / 40) + 1);
        rw::seeBurn(rBurn, gen, qt);
        ::seeBurn(tBurn, gen, qt);
        cmpBool("burnUndone", i, rw::burnUndone(rBurn, gen, qt - 0.5),
                ::burnUndone(tBurn, gen, qt - 0.5));
        cmpBool("burnUndone.other", i, rw::burnUndone(rBurn, static_cast<uint16_t>(gen + 1), qt + 0.5),
                ::burnUndone(tBurn, static_cast<uint16_t>(gen + 1), qt + 0.5));
    }
}

void runAudioRingBufferParity(std::mt19937& rng) {
    std::uniform_real_distribution<float> sampleDist(-1.0f, 1.0f);
    std::uniform_int_distribution<uint32_t> chunkDist(1, 350);

    for (int trial = 0; trial < 20; ++trial) {
        const uint32_t ch = (trial % 3 == 0) ? 1u : ((trial % 3 == 1) ? 2u : 6u);
        const uint32_t rate = (trial % 2 == 0) ? 1000u : 2000u;
        const double secs = (trial % 2 == 0) ? 1.0 : 1.5;

        rw::audio::RingBuffer rwRb;
        ::audio::RingBuffer refRb;
        rwRb.init(rate, ch, secs);
        refRb.init(rate, ch, secs);

        // Random chunked writes (including wrap-arounds past capacity).
        for (int w = 0; w < 12; ++w) {
            const uint32_t frames = (w == 11 && trial % 4 == 0) ? (rate * 2u) : chunkDist(rng);
            std::vector<float> buf(static_cast<size_t>(frames) * ch);
            for (float& s : buf) s = sampleDist(rng);
            rwRb.pushFloat(buf.data(), frames);
            refRb.pushFloat(buf.data(), frames);
            cmpDouble("audio.recordedSeconds.push", trial * 100 + w,
                      rwRb.recordedSeconds(), refRb.recordedSeconds());
        }

        rwRb.startRewind();
        refRb.startRewind();
        for (int p = 0; p < 8; ++p) {
            const uint32_t frames = chunkDist(rng);
            std::vector<float> rwOut(static_cast<size_t>(frames) * ch, 7.0f);
            std::vector<float> refOut(static_cast<size_t>(frames) * ch, 7.0f);
            const uint32_t rwGot = rwRb.pullReversedFloat(rwOut.data(), frames);
            const uint32_t refGot = refRb.pullReversedFloat(refOut.data(), frames);
            cmpInt("audio.pull.count", trial * 100 + p, rwGot, refGot);
            for (size_t i = 0; i < rwOut.size(); ++i) {
                cmpFloat("audio.pull.sample", trial * 100 + p, rwOut[i], refOut[i]);
            }
        }

        rwRb.stopRewind();
        refRb.stopRewind();
        cmpDouble("audio.recordedSeconds.stop", trial, rwRb.recordedSeconds(), refRb.recordedSeconds());
        cmpInt("audio.resumeFadeLeft", trial, rwRb.resumeFadeLeft(), refRb.resumeFadeLeft());

        std::vector<float> rwLive(400u * ch, 0.75f);
        std::vector<float> refLive(400u * ch, 0.75f);
        rwRb.applyResumeFade(rwLive.data(), 400u);
        refRb.applyResumeFade(refLive.data(), 400u);
        cmpInt("audio.resumeFadeLeft.after", trial, rwRb.resumeFadeLeft(), refRb.resumeFadeLeft());
        for (size_t i = 0; i < rwLive.size(); ++i) {
            cmpFloat("audio.resumeFade.sample", trial, rwLive[i], refLive[i]);
        }

        rwRb.clear();
        refRb.clear();
        cmpDouble("audio.recordedSeconds.clear", trial, rwRb.recordedSeconds(), refRb.recordedSeconds());
    }
}

}  // namespace

int main() {
    std::mt19937 rng(0x52573631u);  // fixed seed ("RW61") for deterministic parity CI

    runEulerQuatAndGimbal(rng);
    runTrajectoriesAndTeleports(rng);
    runStandUpAndRepairAndRest(rng);
    runShotsFramingMarksBurns(rng);
    runAudioRingBufferParity(rng);

    std::printf("parity_oracle: %d checks, %d failed\n", g_checks, g_failed);
    return g_failed == 0 ? 0 : 1;
}
