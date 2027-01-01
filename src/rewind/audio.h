// Live output audio reversal during rewind.
// Clean-room implementation for Xbox Series 1.0.2.1 (build 1794606036).
// Captures a rolling 16 s per-stream, per-channel float32 PCM ring buffer at the
// final spatial-audio channel copy and plays it in reverse while rewinding.
#pragma once

#include <atomic>
#include <cstdint>
#include <vector>

#include "game_mem.h"

namespace rw::audio {

constexpr int kMaxStreams = 4;
constexpr uint32_t kSampleRate = 48000;
constexpr uint32_t kMaxChannels = 12;
constexpr double kRingSeconds = 16.0;
constexpr uint32_t kFadeFrames = 256;  // ~5.33 ms @ 48 kHz

// Assigns or retrieves a stable slot [0, kMaxStreams) for a distinct stream handle.
// Returns -1 when all stream slots are occupied.
int streamSlot(std::atomic<void*> (&slots)[kMaxStreams], void* stream) noexcept;

// Pure float32 PCM ring buffer (exposed for offline unit tests).
class RingBuffer {
public:
    void init(uint32_t sampleRate, uint32_t channels, double seconds = kRingSeconds);
    void reset() noexcept;  // Releases storage
    void clear() noexcept;  // Drops recorded history without deallocating

    void pushFloat(const float* samples, uint32_t frames) noexcept;
    void startRewind() noexcept;
    // Writes up to `frames` reversed samples into `out` (zero-filling once exhausted).
    // Returns the number of non-silent history frames produced.
    uint32_t pullReversedFloat(float* out, uint32_t frames) noexcept;
    // Discards the undone future after readPos_ and arms the resume fade ramp.
    void stopRewind() noexcept;
    // Applies the 0 -> 1 resume fade ramp to live output frames after exiting rewind.
    void applyResumeFade(float* samples, uint32_t frames) noexcept;

    bool ready() const noexcept { return rate_ != 0; }
    uint32_t sampleRate() const noexcept { return rate_; }
    uint32_t channels() const noexcept { return channels_; }
    uint32_t capacityFrames() const noexcept { return capFrames_; }
    size_t allocatedBytes() const noexcept { return data_.capacity() * sizeof(float); }
    double recordedSeconds() const noexcept {
        return rate_ != 0 ? static_cast<double>(avail_) / static_cast<double>(rate_) : 0.0;
    }
    uint32_t resumeFadeLeft() const noexcept { return resumeFade_; }

private:
    std::vector<float> data_;
    uint32_t rate_ = 0;
    uint32_t channels_ = 0;
    uint32_t capFrames_ = 0;
    uint64_t writePos_ = 0;
    uint64_t readPos_ = 0;
    uint32_t avail_ = 0;
    uint32_t rewindAvail_ = 0;
    uint32_t fadeInDone_ = 0;
    uint32_t resumeFade_ = 0;
};

struct Stats {
    int sampleRate = 0;
    int channels = 0;
    int bitsPerSample = 0;
    double secondsRecorded = 0.0;
    int callbacks = 0;
    int streams = 0;
};

bool install();
void uninstall();
bool isInstalled() noexcept;
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;
size_t allocatedBytes() noexcept;
void startRewind();
void stopRewind();
void clear();
bool isRewinding() noexcept;
Stats stats();

// Offline seam: routes a simulated output-channel copy directly through the live track table.
void processChannelForTest(void* stream, float* outBuf, uint32_t byteCount, uint32_t channel) noexcept;

}  // namespace rw::audio
