// Pure C++17 rewind timeline: zero game calls, zero Windows dependency.
// Stores per-entity history over the last 15 s and reconstructs blended/repaired state at any cursor.
#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <map>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

namespace rw {

#ifndef RW_BASIC_TYPES_DEFINED
#define RW_BASIC_TYPES_DEFINED

using Any = uint64_t;
using Hash = uint32_t;

#pragma pack(push, 1)
struct Entity {
    uint64_t a = 0;
    uint64_t b = 0;

    bool valid() const noexcept { return a != 0 || b != 0; }
    bool operator==(const Entity& o) const noexcept { return a == o.a && b == o.b; }
    bool operator!=(const Entity& o) const noexcept { return !(*this == o); }
    bool operator<(const Entity& o) const noexcept { return a != o.a ? a < o.a : b < o.b; }
};

using Ped = Entity;
using Vehicle = Entity;
using Object = Entity;

struct Vector3 {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float _w = 0.0f;
};
#pragma pack(pop)

static_assert(sizeof(Entity) == 16, "Entity must match ViceHook 2-cell ABI (16 bytes)");
static_assert(sizeof(Vector3) == 16, "Vector3 must match ViceHook 2-cell ABI (16 bytes)");

#endif  // RW_BASIC_TYPES_DEFINED

#ifndef RW_TASKS_TYPES_DEFINED
#define RW_TASKS_TYPES_DEFINED
namespace tasks {

struct Doing {
    uintptr_t root = 0;
    uint32_t serial = 0;
    uint16_t type = 0;
    int8_t slot = -1;
    uint32_t chain = 0;
    std::shared_ptr<void> copy;
};

struct VehicleDoing {
    Doing primary;
    uint16_t tempType = 0;
    uint32_t tempSerial = 0;
};

}  // namespace tasks
#endif  // RW_TASKS_TYPES_DEFINED

constexpr double kHistorySeconds = 15.0;
constexpr double kGone = 1.0;
constexpr float kFastest = 90.0f;
constexpr float kTeleport = 30.0f;
constexpr int kDoorCount = 6;
constexpr int kSwitches = 5;
constexpr float kTwoPi = 6.28318530717958647692f;

// Packed skeleton bone: quat x 32767, translation in metres, scale x 4096.
struct Bone {
    int16_t q[4] = {0, 0, 0, 32767};
    float p[3] = {0.0f, 0.0f, 0.0f};
    int16_t s[3] = {4096, 4096, 4096};
};

constexpr Bone kUnread{{0, 0, 0, 0}, {0.0f, 0.0f, 0.0f}, {0, 0, 0}};

inline bool unread(const Bone& b) noexcept {
    return b.q[0] == 0 && b.q[1] == 0 && b.q[2] == 0 && b.q[3] == 0;
}

struct PartRef {
    uintptr_t ptr = 0;
    uint16_t startBone = 0;
    uint16_t boneCount = 0;
};

struct Pose {
    uint32_t layout = 0;
    uint32_t partsHash = 0;
    std::vector<Bone> bones;
    std::vector<Bone> locals;
    std::shared_ptr<const std::vector<uint16_t>> boneIds;
    std::shared_ptr<const std::vector<PartRef>> parts;
};

struct WheelState {
    float spin = 0.0f;
    float speed = 0.0f;
};

struct Mount {
    Entity on;
    int bone = 0;
    Vector3 pos;
    Vector3 rot;
};

struct State {
    double t = 0.0;
    bool isVehicle = false;
    bool isObject = false;
    bool isProjectile = false;
    bool dead = false;
    bool bird = false;
    bool flying = false;
    bool freeFall = false;
    int8_t parachute = -1;
    bool since = false;
    bool born = false;
    bool isFragment = false;
    Entity owner;
    uint64_t modelKey = 0;
    Vector3 pos;
    Vector3 rot;
    Vector3 vel;
    int health = 0;
    bool jacked = false;
    bool cross = false;
    bool down = false;
    Vector3 lying;
    std::shared_ptr<const Pose> pose;
    Entity vehicle;
    int seat = 0;
    bool rails = false;
    float railSpeed = 0.0f;
    float engine = 0.0f;
    float body = 0.0f;
    float tank = 0.0f;
    float dirt = 0.0f;
    float fuel = -1.0f;
    uint16_t tyres = 0;
    uint16_t doors = 0;
    uint16_t windows = 0;
    uint16_t brokenParts = 0;
    int16_t groups = -1;
    float loosenParts = 0.0f;
    uint8_t wheelCount = 0;
    WheelState wheels[8]{};
    float door[kDoorCount]{};
    int switches[kSwitches]{};
    tasks::Doing doing;
    tasks::VehicleDoing vehDoing;
    Mount mount;
};

struct EntityOrder {
    bool operator()(const Entity& a, const Entity& b) const noexcept { return a < b; }
};

struct Quat {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float w = 1.0f;
};

struct Shot {
    double t = 0.0;
    Vector3 pos;
    Vector3 rot;
    float fov = 0.0f;
};

struct GroundMark {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    double born = 0.0;
};

struct Burn {
    uint16_t made = 0;
    double born = 0.0;
};

struct Seen {
    uint32_t what = 0;
    double from = 0.0;
    double to = 0.0;
};

struct Repair {
    bool any = false;
    bool whole = false;
    uint16_t fixTyres = 0;
    uint16_t burstTyres = 0;
    uint16_t dropDoors = 0;
    uint16_t dropWindows = 0;
};

// Numeric & vector helpers.
bool allFinite(const float* v, int n) noexcept;
bool isDirection(const float* v) noexcept;
inline bool entityLess(const Entity& a, const Entity& b) noexcept { return a < b; }
float distance(const Vector3& a, const Vector3& b) noexcept;
float angleDelta(float from, float to) noexcept;

// Quaternion & ZXY (order 2) Euler helpers.
Quat operator*(const Quat& a, const Quat& b) noexcept;
Quat about(float x, float y, float z, float angle) noexcept;
Quat turnOf(const Vector3& rot) noexcept;
Vector3 turned(const Quat& q, const Vector3& v) noexcept;
Vector3 eulerFromMatrix(const float* m) noexcept;
Vector3 eulerFromQuat(const float q[4]) noexcept;
bool basisTurned(const float* a, const float* b, float minCos = 0.9998f) noexcept;
Mount relative(const float* parent, const float* child) noexcept;
Vector3 turnBetween(const Vector3& a, const Vector3& b, float f) noexcept;
Vector3 spinBetween(const Vector3& a, const Vector3& b, float dt) noexcept;

// Camera framing helpers.
Shot mix(const Shot& a, const Shot& b, float f) noexcept;
Shot shotAt(const std::deque<Shot>& shots, double t) noexcept;
Vector3 framing(const Vector3& pos, const Vector3& rot, const Vector3& middle) noexcept;
Vector3 cameraFor(const Vector3& framed, const Vector3& rot, const Vector3& middle) noexcept;

// Ground marks, burns & screen effect tracking.
bool markUndone(const std::vector<GroundMark>& marks, float x, float y, float z, double t) noexcept;
inline uint64_t burnKey(uint32_t slot, uint16_t made) noexcept {
    return (static_cast<uint64_t>(made) << 32) | static_cast<uint64_t>(slot);
}
void seeBurn(Burn& b, uint16_t made, double t) noexcept;
bool burnUndone(const Burn& b, uint16_t made, double t) noexcept;
void see(std::vector<Seen>& seen, uint32_t what, double t);
bool wasThere(const std::vector<Seen>& seen, uint32_t what, double t) noexcept;

// Pose & state reconstruction.
void standUp(State& s, float heading, float lift);
void blendBones(const std::vector<Bone>& a, const std::vector<Bone>& b, float f, std::vector<Bone>& out);
Pose blendPose(const Pose& a, const Pose& b, float f);
inline Pose blend(const Pose& a, const Pose& b, float f) { return blendPose(a, b, f); }
bool moved(const State& older, const State& newer) noexcept;
State blend(const State& older, const State& newer, float f);

// Damage, repair & rest checks.
inline bool lostGroups(int before, int now) noexcept { return now >= 0 && now < before; }
Repair repairFor(const State& then, const State& now) noexcept;
bool harderBefore(const std::deque<State>& track, const State& then, float nowBody) noexcept;
bool wholerBefore(const std::deque<State>& track, const State& then) noexcept;
bool atRest(const std::deque<State>& track) noexcept;

class Timeline {
public:
    using Track = std::deque<State>;

    void clear();
    void forget(const Entity& e);
    const std::map<Entity, Track, EntityOrder>& tracks() const noexcept { return tracks_; }
    const Track* track(const Entity& e) const noexcept;
    const State* last(const Entity& e) const noexcept;

    void add(const Entity& e, State s);
    void cut(double t);
    void rename(const Entity& from, const Entity& to);
    void trim(double now);

    std::optional<State> at(const Entity& e, double t) const;
    std::optional<double> oldest() const noexcept;
    std::optional<double> newest() const noexcept;

    static std::optional<State> at(const Track& track, double t);
    static Vector3 spinAt(const Track& track, double t) noexcept;
    static bool brokeNear(const Track& track, const Vector3& at, double t) noexcept;
    static std::optional<std::pair<double, double>> closeTo(const Track& track, const Track& me, float reach) noexcept;

private:
    std::map<Entity, Track, EntityOrder> tracks_;
};

}  // namespace rw
