// Explosion freeze, birth tracking, post-cursor cancellation, and fire-check crash guard.
// Clean-room implementation for Xbox Series 1.0.2.1 (build 1794606036).
#pragma once

#include <cstdint>

#include "game_mem.h"

namespace rw::explosions {

bool install();
void uninstall();
bool isInstalled() noexcept;
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;
bool isRewinding();

void clock(double now);
void rewind();
// Pops blast positions born after `since` (at most `cap` items); each birth is reported once.
int lit(double since, rw::Vector3* out, int cap);
// Resumes from `target`: blasts born after `target` are flagged to end on their next update,
// surviving blasts recover their elapsed ms capped to initial lifetime. Returns undone count.
int resume(double target);
void clear();
int crashesAvoided() noexcept;

}  // namespace rw::explosions
