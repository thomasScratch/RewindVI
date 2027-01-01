// Skeleton pose capture and double-buffered animation/wheel/cloth override (build 1794606036).
#pragma once

#include <memory>
#include <string>

#include "timeline.h"

namespace rw::poses {

struct Stats {
    int passes = 0;
    int applied = 0;
    int remapped = 0;
    int otherLayout = 0;
    int wheeled = 0;
    int followed = 0;
    int framed = 0;
    int copied = 0;
};

// Installs required kPass hook and optional kPostPass, kWheels, kPoseJob/kCopyJob, kClothJob hooks.
bool install();
// Removes all installed hooks and clears held pose tables and caches.
void uninstall();
// Disables pose hooks/capture and frees held skeletons and caches (or re-arms them).
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;

// Reads E's current object-space and parent-space skeleton rows; null if unavailable. Script thread.
std::shared_ptr<const Pose> read(const Entity& e);

// Queues POSE for E with blend WEIGHT (1 = full override, 0 = none). Takes effect on next show(). Script thread.
void hold(const Entity& e, std::shared_ptr<const Pose> pose, float weight);

// Writes POSE straight into E's skeleton buffer (for frozen vehicles bypassing kPass). Script thread.
void applyDirect(const Entity& e, const std::shared_ptr<const Pose>& pose);

// Atomically swaps queued poses into the live table used by animation worker hooks.
void show();

// Compensates cloth simulation dt when the game clock runs at SPEED (e.g. 0.1x during rewind).
void clothTime(float speed);

// Records drift of E's live skeleton vs its held pose (call before hold() on script thread).
void watch(const Entity& e);
std::string drift();

// Returns and resets counters accumulated since the previous stats() call.
Stats stats();

}  // namespace rw::poses
