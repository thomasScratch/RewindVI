#include "timeline.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>

namespace rw {

bool allFinite(const float* v, int n) noexcept {
    if (v == nullptr || n < 0) return false;
    for (int i = 0; i < n; ++i) {
        if (!std::isfinite(v[i])) return false;
    }
    return true;
}

bool isDirection(const float* v) noexcept {
    return allFinite(v, 3) && (v[0] * v[0] + v[1] * v[1] + v[2] * v[2] > 1e-6f);
}

float distance(const Vector3& a, const Vector3& b) noexcept {
    const float dx = a.x - b.x;
    const float dy = a.y - b.y;
    const float dz = a.z - b.z;
    return std::sqrt(dx * dx + dy * dy + dz * dz);
}

float angleDelta(float from, float to) noexcept {
    return std::remainder(to - from, kTwoPi);
}

Quat operator*(const Quat& a, const Quat& b) noexcept {
    return Quat{
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

Quat about(float x, float y, float z, float angle) noexcept {
    const float half = angle * 0.5f;
    const float s = std::sin(half);
    return Quat{x * s, y * s, z * s, std::cos(half)};
}

// RAGE rotation order 2 (ZXY): Rz(z) * Rx(x) * Ry(y).
Quat turnOf(const Vector3& rot) noexcept {
    return about(0.0f, 0.0f, 1.0f, rot.z) *
           about(1.0f, 0.0f, 0.0f, rot.x) *
           about(0.0f, 1.0f, 0.0f, rot.y);
}

Vector3 turned(const Quat& q, const Vector3& v) noexcept {
    const Quat conj{-q.x, -q.y, -q.z, q.w};
    const Quat r = q * Quat{v.x, v.y, v.z, 0.0f} * conj;
    return Vector3{r.x, r.y, r.z};
}

Vector3 eulerFromMatrix(const float* m) noexcept {
    const float sx = std::clamp(m[6], -1.0f, 1.0f);
    const float rx = std::asin(sx);
    if (std::fabs(sx) < 0.9999f) {
        return Vector3{rx, std::atan2(-m[2], m[10]), std::atan2(-m[4], m[5])};
    }
    return Vector3{rx, 0.0f, std::atan2(m[1], m[0])};
}

Vector3 eulerFromQuat(const float q[4]) noexcept {
    const float x = q[0];
    const float y = q[1];
    const float z = q[2];
    const float w = q[3];
    const float m[12] = {
        1.0f - 2.0f * (y * y + z * z), 2.0f * (x * y + w * z),        2.0f * (x * z - w * y),        0.0f,
        2.0f * (x * y - w * z),        1.0f - 2.0f * (x * x + z * z), 2.0f * (y * z + w * x),        0.0f,
        2.0f * (x * z + w * y),        2.0f * (y * z - w * x),        1.0f - 2.0f * (x * x + y * y), 0.0f,
    };
    return eulerFromMatrix(m);
}

bool basisTurned(const float* a, const float* b, float minCos) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* x = a + row * 4;
        const float* y = b + row * 4;
        if (x[0] * y[0] + x[1] * y[1] + x[2] * y[2] < minCos) {
            return true;
        }
    }
    return false;
}

Mount relative(const float* parent, const float* child) noexcept {
    const auto dot3 = [](const float* a, const float* b) noexcept -> float {
        return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    };
    const float d[3] = {child[12] - parent[12], child[13] - parent[13], child[14] - parent[14]};
    float r[3][3]{};
    float p[3]{};
    for (int k = 0; k < 3; ++k) {
        const float* axis = parent + k * 4;
        p[k] = dot3(d, axis);
        for (int i = 0; i < 3; ++i) {
            r[i][k] = dot3(child + i * 4, axis);
        }
    }
    Mount out;
    out.pos = Vector3{p[0], p[1], p[2]};
    out.rot = Vector3{
        std::asin(std::clamp(r[1][2], -1.0f, 1.0f)),
        std::atan2(-r[0][2], r[2][2]),
        std::atan2(-r[1][0], r[1][1]),
    };
    return out;
}

Vector3 turnBetween(const Vector3& a, const Vector3& b, float f) noexcept {
    const Quat qa = turnOf(a);
    const Quat qb = turnOf(b);
    const float dot = qa.x * qb.x + qa.y * qb.y + qa.z * qb.z + qa.w * qb.w;
    const float wb = dot < 0.0f ? -f : f;
    const float wa = 1.0f - f;
    Quat q{
        qa.x * wa + qb.x * wb,
        qa.y * wa + qb.y * wb,
        qa.z * wa + qb.z * wb,
        qa.w * wa + qb.w * wb,
    };
    const float norm = std::sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (norm < 1e-4f) {
        return f < 0.5f ? a : b;
    }
    q = {q.x / norm, q.y / norm, q.z / norm, q.w / norm};
    return Vector3{
        std::asin(std::clamp(2.0f * (q.y * q.z + q.w * q.x), -1.0f, 1.0f)),
        std::atan2(2.0f * (q.w * q.y - q.x * q.z), 1.0f - 2.0f * (q.x * q.x + q.y * q.y)),
        std::atan2(2.0f * (q.w * q.z - q.x * q.y), 1.0f - 2.0f * (q.x * q.x + q.z * q.z)),
    };
}

Vector3 spinBetween(const Vector3& a, const Vector3& b, float dt) noexcept {
    if (dt <= 0.0f) return Vector3{};
    const Quat qa = turnOf(a);
    const Quat delta = turnOf(b) * Quat{-qa.x, -qa.y, -qa.z, qa.w};
    const float vecLen = std::sqrt(delta.x * delta.x + delta.y * delta.y + delta.z * delta.z);
    if (vecLen < 1e-5f) return Vector3{};
    const float angle = std::remainder(2.0f * std::atan2(vecLen, delta.w), kTwoPi);
    const float scale = angle / (vecLen * dt);
    return Vector3{delta.x * scale, delta.y * scale, delta.z * scale};
}

Shot mix(const Shot& a, const Shot& b, float f) noexcept {
    Shot out;
    out.t = a.t + (b.t - a.t) * f;
    out.pos = Vector3{
        a.pos.x + (b.pos.x - a.pos.x) * f,
        a.pos.y + (b.pos.y - a.pos.y) * f,
        a.pos.z + (b.pos.z - a.pos.z) * f,
    };
    out.rot = turnBetween(a.rot, b.rot, f);
    out.fov = a.fov + (b.fov - a.fov) * f;
    return out;
}

Shot shotAt(const std::deque<Shot>& shots, double t) noexcept {
    if (shots.empty()) return Shot{};
    const auto it = std::lower_bound(shots.begin(), shots.end(), t,
                                     [](const Shot& s, double at) noexcept { return s.t < at; });
    if (it == shots.begin()) return *it;
    if (it == shots.end()) return shots.back();
    const Shot& prev = *std::prev(it);
    if (distance(prev.pos, it->pos) > 8.0f) return prev;
    const double span = it->t - prev.t;
    if (span <= 0.0) return prev;
    return mix(prev, *it, static_cast<float>((t - prev.t) / span));
}

Vector3 framing(const Vector3& pos, const Vector3& rot, const Vector3& middle) noexcept {
    const Quat q = turnOf(rot);
    return turned(Quat{-q.x, -q.y, -q.z, q.w},
                  Vector3{middle.x - pos.x, middle.y - pos.y, middle.z - pos.z});
}

Vector3 cameraFor(const Vector3& framed, const Vector3& rot, const Vector3& middle) noexcept {
    const Vector3 off = turned(turnOf(rot), framed);
    return Vector3{middle.x - off.x, middle.y - off.y, middle.z - off.z};
}

bool markUndone(const std::vector<GroundMark>& marks, float x, float y, float z, double t) noexcept {
    for (const GroundMark& m : marks) {
        if (m.x == x && m.y == y && m.z == z) {
            return m.born > t;
        }
    }
    return true;
}

void seeBurn(Burn& b, uint16_t made, double t) noexcept {
    if (b.made != made) {
        b.made = made;
        b.born = t;
    }
}

bool burnUndone(const Burn& b, uint16_t made, double t) noexcept {
    return b.made != made || b.born > t;
}

void see(std::vector<Seen>& seen, uint32_t what, double t) {
    for (Seen& s : seen) {
        if (s.what == what && (t - s.to) < 0.2) {
            s.to = t;
            return;
        }
    }
    seen.push_back(Seen{what, t, t});
}

bool wasThere(const std::vector<Seen>& seen, uint32_t what, double t) noexcept {
    return std::any_of(seen.begin(), seen.end(), [what, t](const Seen& s) noexcept {
        return s.what == what && t >= s.from && t <= s.to + 0.2;
    });
}

void standUp(State& s, float heading, float lift) {
    const Quat delta = turnOf(Vector3{s.rot.x, s.rot.y, s.rot.z - heading});
    const Quat deltaConj{-delta.x, -delta.y, -delta.z, delta.w};
    s.rot = Vector3{0.0f, 0.0f, heading};
    s.pos.z += lift;
    if (!s.pose) return;

    auto updated = std::make_shared<Pose>(*s.pose);
    updated->locals.clear();
    for (Bone& b : updated->bones) {
        if (unread(b)) continue;
        const Quat p = delta * Quat{b.p[0], b.p[1], b.p[2], 0.0f} * deltaConj;
        const Quat q = delta * Quat{
            b.q[0] / 32767.0f,
            b.q[1] / 32767.0f,
            b.q[2] / 32767.0f,
            b.q[3] / 32767.0f,
        };
        b.p[0] = p.x;
        b.p[1] = p.y;
        b.p[2] = p.z - lift;
        b.q[0] = static_cast<int16_t>(std::lround(std::clamp(q.x, -1.0f, 1.0f) * 32767.0f));
        b.q[1] = static_cast<int16_t>(std::lround(std::clamp(q.y, -1.0f, 1.0f) * 32767.0f));
        b.q[2] = static_cast<int16_t>(std::lround(std::clamp(q.z, -1.0f, 1.0f) * 32767.0f));
        b.q[3] = static_cast<int16_t>(std::lround(std::clamp(q.w, -1.0f, 1.0f) * 32767.0f));
    }
    s.pose = std::move(updated);
}

void blendBones(const std::vector<Bone>& a, const std::vector<Bone>& b, float f, std::vector<Bone>& out) {
    const size_t n = std::min(a.size(), b.size());
    out.resize(n);
    const float wa = 1.0f - f;
    for (size_t i = 0; i < n; ++i) {
        const Bone& x = a[i];
        const Bone& y = b[i];
        if (unread(x) || unread(y)) {
            out[i] = unread(x) ? y : x;
            continue;
        }
        float dot = 0.0f;
        for (int k = 0; k < 4; ++k) {
            dot += static_cast<float>(x.q[k]) * static_cast<float>(y.q[k]);
        }
        const float sign = dot < 0.0f ? -1.0f : 1.0f;
        float q[4]{};
        float lenSq = 0.0f;
        for (int k = 0; k < 4; ++k) {
            q[k] = static_cast<float>(x.q[k]) * wa + static_cast<float>(y.q[k]) * (f * sign);
            lenSq += q[k] * q[k];
        }
        const float len = std::sqrt(lenSq);
        if (len > 0.0f) {
            const float inv = 32767.0f / len;
            for (int k = 0; k < 4; ++k) {
                out[i].q[k] = static_cast<int16_t>(std::lround(q[k] * inv));
            }
        } else {
            for (int k = 0; k < 4; ++k) {
                out[i].q[k] = x.q[k];
            }
        }
        for (int k = 0; k < 3; ++k) {
            out[i].p[k] = x.p[k] + (y.p[k] - x.p[k]) * f;
            out[i].s[k] = static_cast<int16_t>(
                std::lround(static_cast<float>(x.s[k]) + (static_cast<float>(y.s[k]) - static_cast<float>(x.s[k])) * f));
        }
    }
}

Pose blendPose(const Pose& a, const Pose& b, float f) {
    if (a.layout != b.layout || a.bones.size() != b.bones.size()) {
        return f < 0.5f ? a : b;
    }
    Pose out;
    out.layout = a.layout;
    out.partsHash = a.partsHash;
    out.boneIds = a.boneIds;
    out.parts = a.parts;
    blendBones(a.bones, b.bones, f, out.bones);
    if (a.locals.size() == a.bones.size() && b.locals.size() == b.bones.size()) {
        blendBones(a.locals, b.locals, f, out.locals);
    }
    return out;
}

bool moved(const State& older, const State& newer) noexcept {
    const float dist = distance(older.pos, newer.pos);
    return dist <= kTeleport || (older.isVehicle && dist <= kFastest * static_cast<float>(newer.t - older.t));
}

State blend(const State& older, const State& newer, float f) {
    State out = older;
    if (!moved(older, newer)) return out;
    if (older.pose && newer.pose) {
        out.pose = std::make_shared<Pose>(blendPose(*older.pose, *newer.pose, f));
    }
    out.pos.x += (newer.pos.x - older.pos.x) * f;
    out.pos.y += (newer.pos.y - older.pos.y) * f;
    out.pos.z += (newer.pos.z - older.pos.z) * f;
    if (older.isVehicle && older.wheelCount > 0 && older.wheelCount == newer.wheelCount) {
        const uint8_t n = std::min<uint8_t>(older.wheelCount, 8);
        for (uint8_t i = 0; i < n; ++i) {
            out.wheels[i].spin = older.wheels[i].spin + angleDelta(older.wheels[i].spin, newer.wheels[i].spin) * f;
            out.wheels[i].speed = older.wheels[i].speed + (newer.wheels[i].speed - older.wheels[i].speed) * f;
        }
    }
    for (int i = 0; i < kDoorCount; ++i) {
        out.door[i] = older.door[i] + (newer.door[i] - older.door[i]) * f;
    }
    const float dx = angleDelta(older.rot.x, newer.rot.x);
    const float dy = angleDelta(older.rot.y, newer.rot.y);
    const float dz = angleDelta(older.rot.z, newer.rot.z);
    if (std::fabs(dx) > 1.0f || std::fabs(dy) > 1.0f || std::fabs(dz) > 1.0f) {
        out.rot = turnBetween(older.rot, newer.rot, f);
        return out;
    }
    out.rot.x += dx * f;
    out.rot.y += dy * f;
    out.rot.z += dz * f;
    return out;
}

Repair repairFor(const State& then, const State& now) noexcept {
    Repair r;
    if (then.dead) return r;

    const float peak = std::max({then.body, now.body, then.engine, now.engine, then.tank, now.tank});
    const float scale = peak > 2.0f ? 1000.0f : 1.0f;
    const float bodyLost = (then.body - now.body) / scale;
    const float priorDamage = std::max(1.0f - then.body / scale, 0.0f);

    const uint16_t newTyres = static_cast<uint16_t>(now.tyres & ~then.tyres);
    const uint16_t newDoors = static_cast<uint16_t>(now.doors & ~then.doors);
    const uint16_t newWindows = static_cast<uint16_t>(now.windows & ~then.windows);
    const bool partLost = now.brokenParts > then.brokenParts ||
                          (now.loosenParts > 0.01f && now.loosenParts < then.loosenParts - 0.01f);

    r.whole = now.dead || newDoors != 0 || newWindows != 0 || partLost ||
              (bodyLost > 0.01f && bodyLost >= priorDamage);
    r.any = r.whole || newTyres != 0 || bodyLost > 0.01f ||
            (then.engine - now.engine) / scale > 0.01f ||
            (then.tank - now.tank) / scale > 0.01f;
    if (r.whole) {
        r.burstTyres = then.tyres;
        r.dropDoors = then.doors;
        r.dropWindows = then.windows;
    } else {
        r.fixTyres = newTyres;
    }
    return r;
}

bool harderBefore(const std::deque<State>& track, const State& then, float nowBody) noexcept {
    float best = then.body;
    for (const State& s : track) {
        if (s.t < then.t) {
            best = std::max(best, s.body);
        }
    }
    const float scale = best > 2.0f ? 1000.0f : 1.0f;
    return (best - then.body) > std::max(then.body - nowBody, 0.01f * scale);
}

bool wholerBefore(const std::deque<State>& track, const State& then) noexcept {
    return std::any_of(track.begin(), track.end(), [&then](const State& s) noexcept {
        return s.t < then.t && (s.brokenParts < then.brokenParts || lostGroups(s.groups, then.groups));
    });
}

bool atRest(const std::deque<State>& track) noexcept {
    if (track.size() < 2) return false;
    const State& a = track[track.size() - 2];
    const State& b = track.back();
    if (a.brokenParts != b.brokenParts || a.groups != b.groups ||
        distance(a.pos, b.pos) > 0.005f || distance(a.rot, b.rot) > 0.005f ||
        static_cast<bool>(a.pose) != static_cast<bool>(b.pose)) {
        return false;
    }
    if (!a.pose) return true;
    if (a.pose->bones.size() != b.pose->bones.size()) return false;
    return std::equal(a.pose->bones.begin(), a.pose->bones.end(), b.pose->bones.begin(),
                      [](const Bone& x, const Bone& y) noexcept {
                          for (int k = 0; k < 4; ++k) {
                              if (std::abs(static_cast<int>(x.q[k]) - static_cast<int>(y.q[k])) > 60) {
                                  return false;
                              }
                          }
                          return std::fabs(x.p[0] - y.p[0]) < 0.005f &&
                                 std::fabs(x.p[1] - y.p[1]) < 0.005f &&
                                 std::fabs(x.p[2] - y.p[2]) < 0.005f;
                      });
}

void Timeline::clear() { std::map<Entity, Track, EntityOrder>().swap(tracks_); }

void Timeline::forget(const Entity& e) { tracks_.erase(e); }

const Timeline::Track* Timeline::track(const Entity& e) const noexcept {
    const auto it = tracks_.find(e);
    return it == tracks_.end() ? nullptr : &it->second;
}

const State* Timeline::last(const Entity& e) const noexcept {
    const auto it = tracks_.find(e);
    return (it == tracks_.end() || it->second.empty()) ? nullptr : &it->second.back();
}

void Timeline::add(const Entity& e, State s) {
    Track& tr = tracks_[e];
    if (!tr.empty() && s.t > tr.back().t) {
        const State& prev = tr.back();
        const float dt = static_cast<float>(s.t - prev.t);
        if (moved(prev, s)) {
            s.vel = Vector3{
                (s.pos.x - prev.pos.x) / dt,
                (s.pos.y - prev.pos.y) / dt,
                (s.pos.z - prev.pos.z) / dt,
            };
        }
    }
    const double cutoff = s.t - kHistorySeconds;
    tr.push_back(std::move(s));
    while (tr.size() > 2 && tr[1].t <= cutoff) {
        tr.pop_front();
    }
}

void Timeline::cut(double t) {
    for (auto it = tracks_.begin(); it != tracks_.end();) {
        while (!it->second.empty() && it->second.back().t > t) {
            it->second.pop_back();
        }
        it = it->second.empty() ? tracks_.erase(it) : std::next(it);
    }
}

void Timeline::rename(const Entity& from, const Entity& to) {
    auto node = tracks_.extract(from);
    if (node.empty()) return;
    node.key() = to;
    tracks_.erase(to);
    tracks_.insert(std::move(node));
}

void Timeline::trim(double now) {
    const double cutoff = now - kHistorySeconds;
    for (auto it = tracks_.begin(); it != tracks_.end();) {
        it = (it->second.empty() || it->second.back().t < cutoff) ? tracks_.erase(it) : std::next(it);
    }
}

std::optional<State> Timeline::at(const Entity& e, double t) const {
    const auto it = tracks_.find(e);
    return it == tracks_.end() ? std::nullopt : at(it->second, t);
}

std::optional<double> Timeline::oldest() const noexcept {
    std::optional<double> result;
    for (const auto& kv : tracks_) {
        if (kv.second.empty()) continue;
        const double t = kv.second.front().t;
        if (!result || t < *result) result = t;
    }
    return result;
}

std::optional<double> Timeline::newest() const noexcept {
    std::optional<double> result;
    for (const auto& kv : tracks_) {
        if (kv.second.empty()) continue;
        const double t = kv.second.back().t;
        if (!result || t > *result) result = t;
    }
    return result;
}

std::optional<State> Timeline::at(const Track& track, double t) {
    if (track.empty()) return std::nullopt;
    const auto next = std::upper_bound(track.begin(), track.end(), t,
                                       [](double v, const State& s) noexcept { return v < s.t; });
    if (next == track.begin()) {
        return track.front().since ? std::optional<State>(track.front()) : std::nullopt;
    }
    const State& older = *std::prev(next);
    const bool droveOff = next != track.end() && older.isVehicle && !older.rails && moved(older, *next);
    if (next == track.end() || (next->t - older.t > kGone && !droveOff)) {
        return (t - older.t > kGone) ? std::nullopt : std::optional<State>(older);
    }
    const double span = next->t - older.t;
    if (span <= 0.0) return older;
    return blend(older, *next, static_cast<float>((t - older.t) / span));
}

Vector3 Timeline::spinAt(const Track& track, double t) noexcept {
    const auto next = std::upper_bound(track.begin(), track.end(), t,
                                       [](double v, const State& s) noexcept { return v < s.t; });
    if (next == track.begin() || next == track.end()) return Vector3{};
    const State& prev = *std::prev(next);
    const double dt = next->t - prev.t;
    if (dt <= 0.0 || dt > 0.5) return Vector3{};
    return spinBetween(prev.rot, next->rot, static_cast<float>(dt));
}

bool Timeline::brokeNear(const Track& track, const Vector3& at, double t) noexcept {
    for (size_t i = 1; i < track.size(); ++i) {
        const State& a = track[i - 1];
        const State& b = track[i];
        if (b.t < t - 1.0 || a.t > t + 1.0) continue;
        const bool event = b.brokenParts > a.brokenParts ||
                           lostGroups(a.groups, b.groups) ||
                           (b.dead && !a.dead);
        if (event && distance(b.pos, at) < 10.0f) {
            return true;
        }
    }
    return false;
}

std::optional<std::pair<double, double>> Timeline::closeTo(const Track& track, const Track& me, float reach) noexcept {
    std::optional<std::pair<double, double>> range;
    auto mine = me.begin();
    for (const State& s : track) {
        while (mine != me.end() && mine->t < s.t) {
            ++mine;
        }
        if (mine == me.end()) break;
        if (distance(s.pos, mine->pos) > reach) continue;
        if (!range) {
            range = std::make_pair(s.t, s.t);
        } else {
            range->second = s.t;
        }
    }
    return range;
}

}  // namespace rw
