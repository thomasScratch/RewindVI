// Deep-copy capture and restore of ped tasks and CVehicleIntelligence trees (build 1794606036).
#pragma once

#include <cstdint>

#include "timeline.h"

namespace rw::tasks {

// Doing and VehicleDoing are defined in timeline.h (guarded by RW_TASKS_TYPES_DEFINED).

bool same(const Doing& a, const Doing& b) noexcept;

// Reads ped E's active priority task (slot 0..5). Reuses `before->copy` when same(). Script thread.
Doing read(const Entity& e, const Doing* before, bool wantCopy);

// Clones `then.copy` and assigns it to ped E in script slot 3 (kScriptTask = 0xFC). Script thread.
bool give(const Entity& e, const Doing& then);

// Reads vehicle E's CVehicleIntelligence trees (T0 primary driving mission + T3 temporary override). Script thread.
VehicleDoing readVehicle(const Entity& e, const VehicleDoing* before, bool wantCopy);

// Clears unwanted T3 override and restores or refreshes T0. Returns true if anything was changed. Script thread.
bool restoreVehicle(const Entity& e, const VehicleDoing& then, bool forceFresh);

// Live deep-cloned task count across peds and vehicles.
int held() noexcept;

// Call on DLL_PROCESS_DETACH so remaining shared_ptr deleters never invoke game destructors.
void abandon() noexcept;

}  // namespace rw::tasks
