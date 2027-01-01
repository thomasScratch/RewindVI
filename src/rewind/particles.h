// CPU particle & effect recorder/replayer for rewind playback.
// Clean-room implementation for Xbox Series 1.0.2.1 (build 1794606036).
// Engine particle simulation runs on worker threads; every entry point is thread-safe.
#pragma once

#include <cstddef>
#include <cstdint>

namespace rw::particles {

struct Stats {
    int emitters = 0;
    int points = 0;
    int gpuEmitters = 0;
    int kept = 0;
    size_t bytes = 0;
    int restored = 0;
    int clipped = 0;
    double worstMs = 0.0;
    int effects = 0;
    int held = 0;
    int evicted = 0;
};

bool install();
void uninstall();
bool isInstalled() noexcept;
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;
bool isRewinding() noexcept;

void clock(double now);
void rewindTo(double target);
void resume();
void clear();
Stats stats();

}  // namespace rw::particles
