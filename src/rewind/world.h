// World pools, moving/breaking objects, projectiles, bullets, vehicle components, marks, burns,
// and runtime crash/fade/fragment hooks for GTA VI build 1794606036.
#pragma once

#include <cstdint>
#include <vector>

#include "timeline.h"
#include "vicehook_abi.h"

namespace rw::world {

constexpr uint32_t kNoRef = 0x1FFFFu;

struct Near {
    Entity e;
    float distSq = 0.0f;
};

struct Moved {
    Entity e;
    Vector3 before;
    Vector3 beforeRot;
    double born = -1.0;
    Mount mount;
    uint16_t broken = 0;
    int16_t groups = -1;
    bool isFragment = false;
    Entity owner;
    uint32_t ownerRef = kNoRef;
};

struct BulletSeg {
    uintptr_t key = 0;
    Vector3 start;
    Vector3 end;
};

// Installs/removes bullet-dtor, detached-fragment, stand-in fade, speaker guard, and cloth VEH filter.
bool install();
void uninstall();
// Disables world hooks/capture and frees tracking & scratch buffers (or re-arms them).
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;

// Scans ped/vehicle/object pools around `here` (falls back to vh::worldGetAll when build/pool unavailable).
// Only vehicles allocate new script handles (budgeted to preserve handle-pool headroom). Script thread.
int around(int kind, const Vector3& here, float radius, Near* out, int cap);

// Tracks loose objects within `radius` that moved, rotated, broke, detached, or spawned as fragments.
// Call every frame during recording to preserve upright pre-impact poses. Script thread.
int movedObjects(const Vector3& here, float radius, double clock, Moved* out, int cap);

// Fragment damage, visibility, skeleton reset, and parent ownership helpers.
int objectBrokenCount(const Entity& e);
int16_t objectGroups(const Entity& e);
void showBroken(const Entity& e);
void resetObjectSkeleton(const Entity& e);
bool fragmentOwner(const Entity& e, Entity* outOwner, uint32_t* outRef);
bool setVisible(const Entity& e, int reason, bool visible, bool networked);
bool fixEntityByRef(uint32_t packedRef);

// Active projectiles and live/recently-destroyed bullet flight segments. Script thread.
int projectiles(const Vector3& here, float radius, Entity* out, int cap);
int bullets(const Vector3& here, float radius, BulletSeg* out, int cap);

// Train rail speed pointer (+0x1A4, m/s); null for non-rail entities.
float* railSpeed(const Entity& e);

// Stand-in fade override (forces fade[1] = 1.0f while enabled).
void swapStandInsAtOnce(bool on);

// Vehicle engine, fuel, driveable guard, lights, and cosmetic parts helpers.
bool engineOn(const Entity& e);
float fuel(const Entity& e);
uint32_t mendEngine(const Entity& e, float targetFuel);
bool hasDriveable(const Entity& e);

bool lightsOn(const Entity& e);
bool hasLights(const Entity& e);
void setLights(const Entity& e, bool on, bool keep);

std::vector<uint32_t> partsOf(const Entity& car);
// Waits up to 1500 ms for hasLights(made), then syncs parts starting at index 1 (skips body). Script fiber only.
void dress(const Entity& made, const std::vector<uint32_t>& parts);

// Vehicle wheel spin (rad) and angular speed (rad/s) read/write.
int readWheels(const Entity& e, WheelState* out, int cap);
void writeWheels(const Entity& e, const WheelState* in, int count, bool writeSpeed);

// Screen PostFX hashes, ground decal marks, and fire burn records.
int screenEffects(uint32_t* out, int cap);
void rememberMarks(double clock);
int undoMarks(double cursor);
void watchBurns(double clock);
int undoBurns(double cursor, const std::vector<Vector3>* aroundPts = nullptr, float radius = 0.0f);

// Pool telemetry and guard counters (counters reset on read).
bool handlePool(int* used, int* capacity);
int handlesMade();
int badSounds();
int badCloth();

}  // namespace rw::world
