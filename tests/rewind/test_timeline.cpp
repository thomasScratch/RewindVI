// Offline pure C++17 unit tests for src/rewind/timeline.h & timeline.cpp (zero Windows dependency).
#include "timeline.h"

#include <cmath>
#include <cstdio>
#include <limits>
#include <memory>
#include <vector>

namespace {

int g_failed = 0;
int g_passed = 0;

void check(const char* name, bool ok) {
    if (ok) {
        ++g_passed;
    } else {
        ++g_failed;
        std::printf("FAIL  %s\n", name);
    }
}

bool near(double a, double b, double eps = 0.001) {
    return std::fabs(a - b) < eps;
}

rw::State makeState(double t, float x, float heading, bool dead = false) {
    rw::State s;
    s.t = t;
    s.pos.x = x;
    s.rot.z = heading;
    s.dead = dead;
    return s;
}

rw::State makeCar(float body, float engine = 1000.0f, float tank = 1000.0f,
                  uint16_t tyres = 0, uint16_t doors = 0, uint16_t windows = 0, bool dead = false) {
    rw::State s;
    s.isVehicle = true;
    s.body = body;
    s.engine = engine;
    s.tank = tank;
    s.tyres = tyres;
    s.doors = doors;
    s.windows = windows;
    s.dead = dead;
    return s;
}

rw::State makeCar01(float body, float engine = 1.0f, float tank = 1.0f,
                    uint16_t tyres = 0, uint16_t doors = 0, uint16_t windows = 0, bool dead = false) {
    return makeCar(body, engine, tank, tyres, doors, windows, dead);
}

void basisOf(const rw::Vector3& rot, float out[12]) {
    const rw::Quat q = rw::turnOf(rot);
    const auto rotAxis = [&](float vx, float vy, float vz, float dst[4]) {
        const rw::Vector3 r = rw::turned(q, rw::Vector3{vx, vy, vz});
        dst[0] = r.x;
        dst[1] = r.y;
        dst[2] = r.z;
        dst[3] = 0.0f;
    };
    rotAxis(1.0f, 0.0f, 0.0f, out + 0);
    rotAxis(0.0f, 1.0f, 0.0f, out + 4);
    rotAxis(0.0f, 0.0f, 1.0f, out + 8);
}

}  // namespace

int main() {
    using namespace rw;

    const Entity a{9, 1};
    const Entity b{2, 1};
    const Entity c{4, 1};

    // Core track interpolation, wrap-around, lifecycle, velocity derivation.
    {
        Timeline t;
        check("empty: at returns nullopt", !t.at(a, 0.0));
        check("empty: oldest/newest empty", !t.oldest() && !t.newest());

        t.add(a, makeState(0.0, 0.0f, 3.1f));
        t.add(a, makeState(0.5, 10.0f, -3.1f));
        t.add(b, makeState(0.1, 5.0f, 0.0f));
        t.add(b, makeState(0.6, 5.0f, 0.0f, true));
        t.add(c, makeState(0.5, 7.0f, 0.0f));

        check("midpoint position blended", t.at(a, 0.25) && near(t.at(a, 0.25)->pos.x, 5.0));
        check("heading wraps short way across pi",
              t.at(a, 0.25) && std::fabs(std::remainder(t.at(a, 0.25)->rot.z - 3.14159f, kTwoPi)) < 0.01);
        check("alive until exact death timestamp",
              t.at(b, 0.59) && !t.at(b, 0.59)->dead && t.at(b, 0.6) && t.at(b, 0.6)->dead);
        check("absent before first sample without since", !t.at(c, 0.25));
        check("absent after kGone beyond last sample", !t.at(a, 5.0));
        check("velocity derived from position delta", t.at(a, 0.5) && near(t.at(a, 0.5)->vel.x, 20.0));
        check("oldest and newest timestamps",
              t.oldest() && near(*t.oldest(), 0.0) && t.newest() && near(*t.newest(), 0.6));
        check("track lookup matches last",
              t.track(a) && t.track(a)->size() == 2 && t.last(a) && near(t.last(a)->pos.x, 10.0));
    }

    // turnBetween endpoints and midpoint.
    {
        const Vector3 standing{0.2f, -0.3f, 1.0f};
        const Vector3 flat{-1.4f, 0.6f, -2.5f};
        const Vector3 same0 = turnBetween(standing, flat, 0.0f);
        const Vector3 same1 = turnBetween(standing, flat, 1.0f);
        const Vector3 half = turnBetween(Vector3{0.0f, 0.0f, 0.0f}, Vector3{1.5f, 0.0f, 0.0f}, 0.5f);
        check("turnBetween preserves endpoints",
              near(same0.x, standing.x) && near(same0.y, standing.y) && near(same0.z, standing.z) &&
              near(same1.x, flat.x) && near(same1.y, flat.y) && near(same1.z, flat.z));
        check("turnBetween midpoint pitches cleanly",
              near(half.x, 0.75) && near(half.y, 0.0) && near(half.z, 0.0));
    }

    // Teleports and out-of-range gaps vs vehicles driving out of reach.
    {
        Timeline jump;
        jump.add(a, makeState(0.0, 0.0f, 0.0f));
        jump.add(a, makeState(0.5, 500.0f, 0.0f));
        check("teleport is not blended", jump.at(a, 0.25) && near(jump.at(a, 0.25)->pos.x, 0.0));
        check("teleport yields zero velocity", jump.last(a) && near(jump.last(a)->vel.x, 0.0));

        Timeline away;
        away.add(a, makeState(0.0, 0.0f, 0.0f));
        away.add(a, makeState(8.0, 20.0f, 0.0f));
        check("ped out of range not dragged across gap",
              !away.at(a, 4.0) && away.at(a, 0.5) && near(away.at(a, 0.5)->pos.x, 0.0));

        Timeline road;
        State near0 = makeCar(1000.0f);
        State far8 = makeCar(1000.0f);
        near0.t = 0.0;
        far8.t = 8.0;
        far8.pos.x = 320.0f;
        road.add(a, near0);
        road.add(a, far8);
        check("vehicle driving out of reach blends across gap",
              road.at(a, 4.0) && near(road.at(a, 4.0)->pos.x, 160.0) &&
              road.at(a, 0.5) && near(road.at(a, 0.5)->pos.x, 20.0));

        State put = makeCar(1000.0f);
        put.t = 9.0;
        put.pos.x = 5000.0f;
        road.add(a, put);
        check("teleported vehicle is not dragged across",
              road.at(a, 8.5) && near(road.at(a, 8.5)->pos.x, 320.0));

        // Trains (rails=true) do not use droveOff bridging across >kGone gaps.
        Timeline train;
        State tr0 = makeCar(1000.0f);
        State tr8 = makeCar(1000.0f);
        tr0.t = 0.0;
        tr0.rails = true;
        tr8.t = 8.0;
        tr8.rails = true;
        tr8.pos.x = 120.0f;
        train.add(a, tr0);
        train.add(a, tr8);
        check("rail vehicle does not droveOff-bridge long gap", !train.at(a, 4.0));

        check("moved threshold ped vs fast vehicle",
              moved(makeState(0.0, 0.0f, 0.0f), makeState(1.0, 29.9f, 0.0f)) &&
              !moved(makeState(0.0, 0.0f, 0.0f), makeState(1.0, 30.1f, 0.0f)) &&
              moved(near0, far8) &&
              !moved(far8, put));
    }

    // closeTo, rename, forget, clear, since, trim, cut.
    {
        Timeline street;
        for (int i = 0; i <= 10; ++i) {
            street.add(b, makeState(i, i * 40.0f, 0.0f));
            street.add(c, makeState(i, 100.0f, 0.0f));
        }
        const auto close = Timeline::closeTo(*street.track(c), *street.track(b), 50.0f);
        check("closeTo finds entry and exit times",
              close && near(close->first, 2.0) && near(close->second, 3.0));
        check("closeTo returns nullopt when never within reach",
              !Timeline::closeTo(*street.track(c), *street.track(b), 10.0f));
        street.rename(c, a);
        check("rename transfers history",
              !street.last(c) && street.last(a) && street.at(a, 5.0) && near(street.at(a, 5.0)->pos.x, 100.0));
        street.forget(a);
        check("forget erases track", !street.last(a) && street.last(b));
        street.clear();
        check("clear empties all tracks", street.tracks().empty());

        Timeline bin;
        State still = makeState(9.0, 1.0f, 0.0f);
        still.since = true;
        bin.add(a, still);
        bin.add(a, makeState(9.1, 2.0f, 0.0f));
        check("since object retains resting state earlier",
              bin.at(a, 3.0) && near(bin.at(a, 3.0)->pos.x, 1.0));

        Timeline longRun;
        for (int i = 0; i <= 600; ++i) {
            longRun.add(a, makeState(i * 0.05, static_cast<float>(i), 0.0f));
        }
        check("timeline keeps 15 s rolling window",
              near(longRun.tracks().at(a).front().t, 15.0) && longRun.at(a, 15.01).has_value());
        longRun.cut(20.0);
        check("cut discards undone future", longRun.last(a) && longRun.last(a)->t <= 20.0);
        longRun.trim(36.0);
        check("trim removes stale entities", !longRun.last(a));
    }

    // Breakage proximity, part groups, bones & pose blending, standUp.
    {
        State whole = makeState(1.0, 0.0f, 0.0f);
        State broken = makeState(1.25, 0.0f, 0.0f);
        broken.brokenParts = 1;
        Timeline crash;
        crash.add(a, whole);
        crash.add(a, broken);
        const auto& hit = crash.tracks().at(a);
        check("brokeNear matches nearby breakage window",
              Timeline::brokeNear(hit, Vector3{3.0f, 0.0f, 0.0f}, 1.1));
        check("lostGroups detects drop and ignores unknowns",
              lostGroups(4, 1) && !lostGroups(4, 6) && !lostGroups(-1, 1) && !lostGroups(4, -1));
        check("brokeNear rejects far position",
              !Timeline::brokeNear(hit, Vector3{30.0f, 0.0f, 0.0f}, 1.1));
        check("brokeNear rejects distant time",
              !Timeline::brokeNear(hit, Vector3{3.0f, 0.0f, 0.0f}, 5.0));

        State loose = whole;
        loose.isVehicle = true;
        whole.isVehicle = true;
        whole.loosenParts = 1.0f;
        loose.loosenParts = 0.8f;
        check("loosenParts drop triggers whole repair",
              repairFor(whole, loose).whole && !repairFor(loose, whole).whole);
        State looseZero = whole;
        looseZero.loosenParts = 0.0f;
        check("loosenParts sentinel 0.0 on intact vehicle skips false SET_VEHICLE_FIXED",
              !repairFor(whole, looseZero).any && !repairFor(whole, looseZero).whole);

        // Pose & bone blending (including opposite hemisphere sign flip, unread bones, layout mismatch).
        auto p = std::make_shared<Pose>();
        auto q = std::make_shared<Pose>();
        p->bones = {{{0, 0, 0, 32767}, {0.0f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        q->bones = {{{0, 0, -32767, 0}, {2.0f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        State x = makeState(0.0, 0.0f, 0.0f);
        State y = makeState(0.1, 0.0f, 0.0f);
        x.pose = p;
        y.pose = q;
        Timeline bones;
        bones.add(a, x);
        bones.add(a, y);
        const Bone mid = bones.at(a, 0.05)->pose->bones[0];
        check("bone blends midpoint position and half-turn quat",
              near(mid.p[0], 1.0) &&
              std::abs(std::abs(mid.q[2]) - 23170) < 3 &&
              std::abs(std::abs(mid.q[3]) - 23170) < 3);

        q->layout = 1;
        check("pose layout mismatch avoids blending",
              near(bones.at(a, 0.09)->pose->bones[0].p[0], 2.0));

        std::vector<Bone> ba = {kUnread, {{0, 0, 0, 32767}, {1.0f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        std::vector<Bone> bb = {{{0, 0, 0, 32767}, {5.0f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        std::vector<Bone> bout;
        blendBones(ba, bb, 0.5f, bout);
        check("blendBones handles unread and mismatched lengths",
              bout.size() == 1 && !unread(bout[0]) && near(bout[0].p[0], 5.0));

        // standUp preserves world-space bone location and clears locals.
        State lying = makeState(0.0, 0.0f, 0.0f);
        auto lyingPose = std::make_shared<Pose>();
        lyingPose->bones = {{{0, 0, 0, 32767}, {0.0f, 0.2f, 1.0f}, {4096, 4096, 4096}}, kUnread};
        lyingPose->locals = lyingPose->bones;
        lying.pose = lyingPose;
        lying.pos.z = 0.2f;
        lying.rot = Vector3{1.5707963f, 0.0f, 1.0f};
        standUp(lying, 0.4f, 0.8f);
        const Bone& up = lying.pose->bones[0];
        const float wx = up.p[0] * std::cos(0.4f) - up.p[1] * std::sin(0.4f);
        const float wy = up.p[0] * std::sin(0.4f) + up.p[1] * std::cos(0.4f);
        check("standUp keeps bones in world space and keeps kUnread",
              near(lying.pos.z, 1.0) && lying.rot.x == 0.0f &&
              near(wx, std::sin(1.0f)) && near(wy, -std::cos(1.0f)) &&
              near(up.p[2] + lying.pos.z, 0.4) &&
              unread(lying.pose->bones[1]) &&
              lying.pose->locals.empty());

        State noPose = makeState(0.0, 0.0f, 1.2f);
        noPose.pos.z = 0.5f;
        standUp(noPose, 0.3f, 0.7f);
        check("standUp safe with null pose",
              near(noPose.pos.z, 1.2) && noPose.rot.z == 0.3f && !noPose.pose);
    }

    // repairFor (0..1000 and 0..1 scales), harderBefore, wholerBefore, atRest.
    {
        check("1000-scale: scratch ignored", !repairFor(makeCar(900.0f), makeCar(899.5f)).any);
        check("1000-scale: clean car crash is whole", repairFor(makeCar(1000.0f), makeCar(700.0f)).whole);
        const Repair small = repairFor(makeCar(600.0f, 1000.0f, 1000.0f, 1),
                                       makeCar(550.0f, 1000.0f, 1000.0f, 3));
        check("1000-scale: knock on old wreck preserves old dents",
              small.any && !small.whole && small.fixTyres == 2);
        const Repair big = repairFor(makeCar(900.0f, 1000.0f, 1000.0f, 1, 4, 2),
                                     makeCar(300.0f, 1000.0f, 1000.0f, 3, 5, 6));
        check("1000-scale: big crash keeps prior damage masks",
              big.whole && big.burstTyres == 1 && big.dropDoors == 4 && big.dropWindows == 2);
        check("1000-scale: explosion triggers whole repair",
              repairFor(makeCar(200.0f), makeCar(200.0f, 1000.0f, 1000.0f, 0, 0, 0, true)).whole);
        check("1000-scale: dead-then requires no repair",
              !repairFor(makeCar(0.0f, 0.0f, 0.0f, 0, 0, 0, true),
                         makeCar(0.0f, 0.0f, 0.0f, 0, 0, 0, true)).any);

        check("0..1: scratch ignored", !repairFor(makeCar01(0.90f), makeCar01(0.8995f)).any);
        check("0..1: clean car crash is whole", repairFor(makeCar01(1.0f), makeCar01(0.70f)).whole);
        const Repair small01 = repairFor(makeCar01(0.60f, 1.0f, 1.0f, 1),
                                         makeCar01(0.55f, 1.0f, 1.0f, 3));
        check("0..1: knock on old wreck preserves old dents",
              small01.any && !small01.whole && small01.fixTyres == 2);
        const Repair big01 = repairFor(makeCar01(0.90f, 1.0f, 1.0f, 1, 4),
                                       makeCar01(0.30f, 1.0f, 1.0f, 3, 5));
        check("0..1: big crash keeps prior broken parts",
              big01.whole && big01.burstTyres == 1 && big01.dropDoors == 4);
        const Repair engOnly = repairFor(makeCar01(1.0f, 0.90f), makeCar01(1.0f, 0.80f));
        check("0..1: engine-only hit is any without whole", engOnly.any && !engOnly.whole);
        const Repair tankOnly = repairFor(makeCar01(1.0f, 1.0f, 0.95f), makeCar01(1.0f, 1.0f, 0.80f));
        check("0..1: tank-only hit is any without whole", tankOnly.any && !tankOnly.whole);
        State bClean = makeCar01(1.0f);
        State bBumper = makeCar01(1.0f);
        bBumper.brokenParts = 1;
        check("0..1: broken bumper triggers whole repair at body 1.0",
              repairFor(bClean, bBumper).whole);

        std::deque<State> hits{makeCar01(1.0f), makeCar01(0.86f), makeCar01(0.85f)};
        for (int i = 0; i < 3; ++i) hits[i].t = static_cast<double>(i);
        check("harderBefore defers dents to larger earlier hit",
              harderBefore(hits, hits[1], 0.85f) && !harderBefore(hits, hits[0], 0.85f));
        hits[1].brokenParts = 1;
        hits[2].brokenParts = 2;
        check("wholerBefore detects earlier intact state (brokenParts)",
              wholerBefore(hits, hits[1]) && !wholerBefore(hits, hits[0]));

        std::deque<State> grp{makeState(0.0, 0.0f, 0.0f), makeState(1.0, 0.0f, 0.0f)};
        grp[0].groups = 5;
        grp[1].groups = 3;
        check("wholerBefore detects earlier intact state (lostGroups)",
              wholerBefore(grp, grp[1]) && !wholerBefore(grp, grp[0]));

        std::deque<State> parked{hits[0], hits[0]};
        const bool restsNoPose = atRest(parked);
        parked[1].pos.x += 0.1f;
        check("atRest detects stillness and movement", restsNoPose && !atRest(parked));

        auto pA = std::make_shared<Pose>();
        auto pB = std::make_shared<Pose>();
        pA->bones = {{{0, 0, 0, 32767}, {0.0f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        pB->bones = {{{50, 0, 0, 32767}, {0.002f, 0.0f, 0.0f}, {4096, 4096, 4096}}};
        std::deque<State> posed{hits[0], hits[0]};
        posed[0].pose = pA;
        posed[1].pose = pB;
        check("atRest tolerates small bone jitter", atRest(posed));
        pB->bones[0].q[0] = 61;
        check("atRest flags bone rotation drift > 60", !atRest(posed));
        pB->bones[0].q[0] = 0;
        pB->bones[0].p[0] = 0.006f;
        check("atRest flags bone position drift >= 0.005", !atRest(posed));
    }

    // Wheels, doors, spinBetween, spinAt, broken objects, relative, Euler/quat/gimbal, basisTurned.
    {
        State w0 = makeCar01(1.0f);
        State w1 = makeCar01(1.0f);
        w0.t = 0.0;
        w1.t = 1.0;
        w0.wheelCount = 2;
        w1.wheelCount = 2;
        w0.wheels[0] = {3.1f, 10.0f};
        w1.wheels[0] = {-3.1f, 20.0f};
        Timeline wt;
        wt.add(a, w0);
        wt.add(a, w1);
        const State wMid = *wt.at(a, 0.5);
        check("wheel spin wraps short way past pi",
              std::fabs(std::remainder(wMid.wheels[0].spin - 3.14159f, kTwoPi)) < 0.01 &&
              near(wMid.wheels[0].speed, 15.0));

        State shut = makeCar01(1.0f);
        State open = makeCar01(1.0f);
        shut.t = 0.0;
        open.t = 1.0;
        open.door[0] = 0.8f;
        Timeline doors;
        doors.add(a, shut);
        doors.add(a, open);
        check("door angle interpolates smoothly",
              near(doors.at(a, 0.5)->door[0], 0.4) && doors.at(a, 0.0)->door[0] == 0.0f);

        const Vector3 turned = spinBetween(Vector3{0.0f, 0.0f, 3.1f}, Vector3{0.0f, 0.0f, -3.0f}, 0.1f);
        const Vector3 tipped = spinBetween(Vector3{0.0f, 0.0f, 1.5707963f}, Vector3{0.2f, 0.0f, 1.5707963f}, 0.1f);
        check("spinBetween takes short way around Z",
              std::fabs(turned.z - 1.8318f) < 0.01f && std::fabs(turned.x) < 0.01f);
        check("spinBetween reports tipping in world axes",
              std::fabs(tipped.y - 2.0f) < 0.01f && std::fabs(tipped.x) < 0.01f);
        check("spinBetween zero dt returns zero",
              spinBetween(Vector3{0.0f, 0.0f, 0.0f}, Vector3{0.0f, 0.0f, 1.0f}, 0.0f).z == 0.0f);

        Timeline spinTrack;
        spinTrack.add(a, makeState(0.0, 0.0f, 0.0f));
        spinTrack.add(a, makeState(0.1, 0.0f, 0.5f));
        spinTrack.add(a, makeState(1.0, 0.0f, 2.0f));
        check("spinAt computes rate within 0.5 s and zeroes wider gaps",
              near(Timeline::spinAt(*spinTrack.track(a), 0.05).z, 5.0, 0.02) &&
              Timeline::spinAt(*spinTrack.track(a), 0.5).z == 0.0f &&
              Timeline::spinAt(*spinTrack.track(a), 5.0).z == 0.0f);

        State post = makeState(0.0, 0.0f, 0.0f);
        State stump = makeState(0.1, 0.0f, 0.0f);
        post.isObject = true;
        stump.isObject = true;
        post.since = true;
        stump.brokenParts = 1;
        Timeline fence;
        fence.add(a, post);
        fence.add(a, stump);
        check("broken object whole earlier and brokeNear scoped",
              !fence.at(a, 0.05)->brokenParts && !fence.at(a, -3.0)->brokenParts &&
              Timeline::brokeNear(fence.tracks().at(a), Vector3{1.0f, 0.0f, 0.0f}, 0.1) &&
              !Timeline::brokeNear(fence.tracks().at(a), Vector3{1.0f, 0.0f, 0.0f}, 5.0));

        // Multi-piece sign partial breaks.
        State s0 = makeState(1.0, 0.0f, 0.0f);
        State s1 = makeState(1.5, 0.0f, 0.0f);
        State s2 = makeState(2.0, 0.0f, 0.0f);
        s0.isObject = s1.isObject = s2.isObject = true;
        s0.since = true;
        s1.brokenParts = 1;
        s2.brokenParts = 2;
        Timeline sign;
        sign.add(a, s0);
        sign.add(a, s1);
        sign.add(a, s2);
        check("multi-piece sign tracks incremental breaks",
              sign.at(a, 0.5)->brokenParts == 0 &&
              sign.at(a, 1.7)->brokenParts == 1 &&
              sign.at(a, 2.0)->brokenParts == 2);

        const float truck[16] = {0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 10, 0, 0, 0};
        const float co = std::cos(0.3f);
        const float si = std::sin(0.3f);
        const float load[16] = {-si, co, 0, 0, -co, -si, 0, 0, 0, 0, 1, 0, 12, 0, 1, 0};
        const Mount m = relative(truck, load);
        check("relative load position", near(m.pos.x, 0.0) && near(m.pos.y, -2.0) && near(m.pos.z, 1.0));
        check("relative load rotation", near(m.rot.x, 0.0) && near(m.rot.y, 0.0) && near(m.rot.z, 0.3));

        const Vector3 sampleRot{0.42f, -0.75f, 1.93f};
        float matA[12]{};
        float matB[12]{};
        basisOf(sampleRot, matA);
        basisOf(eulerFromMatrix(matA), matB);
        check("eulerFromMatrix round-trips order-2 basis", !basisTurned(matA, matB, 0.99999f));

        const Quat sampleQ = turnOf(sampleRot);
        const float qArr[4] = {sampleQ.x, sampleQ.y, sampleQ.z, sampleQ.w};
        basisOf(eulerFromQuat(qArr), matB);
        check("eulerFromQuat round-trips order-2 basis", !basisTurned(matA, matB, 0.99999f));

        const Vector3 gimbalRot{1.5707963f, 0.0f, 1.1f};
        basisOf(gimbalRot, matA);
        basisOf(eulerFromMatrix(matA), matB);
        check("eulerFromMatrix handles gimbal lock", !basisTurned(matA, matB, 0.99999f));

        basisOf(Vector3{0.0f, 0.0f, 0.0f}, matA);
        basisOf(Vector3{0.03f, 0.0f, 0.0f}, matB);
        check("basisTurned detects small tilt", basisTurned(matA, matB));
        basisOf(Vector3{0.005f, 0.0f, 0.0f}, matB);
        check("basisTurned ignores tiny jitter", !basisTurned(matA, matB));
    }

    // Camera shots & framing, seen intervals, finite/direction checks, marks & burns.
    {
        std::deque<Shot> emptyShots;
        check("shotAt empty deque returns default Shot", shotAt(emptyShots, 1.0).fov == 0.0f);

        const std::deque<Shot> shots{
            {1.0, {0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 3.0f}, 50.0f},
            {2.0, {2.0f, 0.0f, 0.0f}, {0.0f, 0.0f, -3.0f}, 60.0f},
            {3.0, {90.0f, 0.0f, 0.0f}, {}, 60.0f},
        };
        const Shot half = shotAt(shots, 1.5);
        check("shotAt interpolates pos/fov and turns short way",
              std::fabs(half.pos.x - 1.0f) < 1e-4f &&
              std::fabs(half.fov - 55.0f) < 1e-3f &&
              std::fabs(half.rot.z) > 3.1f);
        check("shotAt does not interpolate across camera cut",
              shotAt(shots, 2.9).pos.x == 2.0f &&
              shotAt(shots, 0.0).pos.x == 0.0f &&
              shotAt(shots, 9.0).pos.x == 90.0f);

        const Vector3 eye{3.0f, -4.0f, 2.0f};
        const Vector3 look{-0.2f, 0.0f, 0.7f};
        const Vector3 target{1.0f, 2.0f, 0.5f};
        const Vector3 framed = framing(eye, look, target);
        const Vector3 same = cameraFor(framed, look, target);
        const Vector3 round = cameraFor(framed, Vector3{0.1f, 0.0f, 2.9f}, target);
        check("cameraFor preserves eye when unchanged", distance(same, eye) < 1e-4f);
        check("cameraFor orbits at fixed distance and framing",
              std::fabs(distance(round, target) - distance(eye, target)) < 1e-4f &&
              distance(framing(round, Vector3{0.1f, 0.0f, 2.9f}, target), framed) < 1e-4f);

        std::vector<Seen> seen;
        for (double t = 1.0; t < 2.0; t += 0.05) see(seen, 7, t);
        see(seen, 7, 5.0);
        check("seen merges contiguous intervals and separates gaps",
              seen.size() == 2 && !wasThere(seen, 7, 0.9) && wasThere(seen, 7, 1.5) &&
              !wasThere(seen, 7, 3.0) && wasThere(seen, 7, 5.0) && !wasThere(seen, 8, 1.5));

        const float good[4] = {1.0f, 2.0f, 3.0f, std::numeric_limits<float>::quiet_NaN()};
        const float endless[3] = {1.0f, std::numeric_limits<float>::infinity(), 3.0f};
        check("allFinite rejects NaN and Inf",
              allFinite(good, 3) && !allFinite(good, 4) && !allFinite(endless, 3));

        const std::vector<GroundMark> marks = {{1.0f, 2.0f, 3.0f, 10.0}};
        check("markUndone checks born time and unknown marks",
              markUndone(marks, 1.0f, 2.0f, 3.0f, 9.0) &&
              !markUndone(marks, 1.0f, 2.0f, 3.0f, 11.0) &&
              markUndone(marks, 4.0f, 2.0f, 3.0f, 11.0));

        Burn burnt;
        seeBurn(burnt, 3, 10.0);
        seeBurn(burnt, 3, 12.0);
        const bool aged = burnUndone(burnt, 3, 9.0) && !burnUndone(burnt, 3, 11.0);
        const bool other = burnUndone(burnt, 4, 11.0);
        seeBurn(burnt, 4, 20.0);
        check("burnUndone tracks first sighting per generation",
              aged && other && burnUndone(burnt, 4, 19.0) && !burnUndone(burnt, 4, 21.0));
        check("burnKey distinguishes slot and generation",
              burnKey(5, 1) != burnKey(5, 2) && burnKey(5, 1) != burnKey(6, 1));

        const float ahead[3] = {0.0f, 1.0f, 0.0f};
        const float nowhere[3] = {0.0f, 0.0f, 0.0f};
        check("isDirection rejects zero and non-finite vectors",
              isDirection(ahead) && !isDirection(nowhere) && !isDirection(endless));
    }

    std::printf("test_timeline: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
