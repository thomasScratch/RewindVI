#include "audio.h"

#include <algorithm>
#include <cstring>

namespace rw::audio {
namespace {

// Build 1.0.2.1 (1794606036) final per-channel float32 copy into Windows Spatial Audio.
constexpr uintptr_t kCopyChannelRva = 0x5267620;
constexpr uintptr_t kOutputCallRva0 = 0x43AE06C;
constexpr uintptr_t kOutputCallRva1 = 0x43AE4BE;
constexpr uint8_t kCopyPrologue[12] = {
    0x41, 0x57, 0x41, 0x56, 0x56, 0x57, 0x55, 0x53, 0x48, 0x83, 0xEC, 0x58
};

using CopyChannelFn = void (*)(void* stream, float* outBuf, uint32_t byteCount, uint32_t channel);

struct Track {
    rw::mem::SpinLock lock;
    RingBuffer ring;
};

rw::mem::Hook g_copyHook{};
uintptr_t g_gameBase = 0;
Track g_tracks[kMaxStreams][kMaxChannels];
std::atomic<void*> g_streams[kMaxStreams]{};
std::atomic<bool> g_enabled{true};
std::atomic<bool> g_rewinding{false};
std::atomic<uint32_t> g_seenChannels{0};
std::atomic<int> g_callbacks{0};

template <typename Fn>
void forEachTrack(Fn&& fn) noexcept {
    for (int s = 0; s < kMaxStreams; ++s) {
        for (uint32_t c = 0; c < kMaxChannels; ++c) {
            rw::mem::SpinGuard guard(g_tracks[s][c].lock);
            fn(g_tracks[s][c].ring);
        }
    }
}

void processOutput(void* stream, float* outBuf, uint32_t byteCount, uint32_t channel) noexcept {
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    if (outBuf == nullptr || byteCount < 4u || (byteCount & 3u) != 0u) {
        return;
    }
    const uint32_t frames = byteCount / 4u;

    const int slot = streamSlot(g_streams, stream);
    if (slot < 0 || channel >= kMaxChannels) {
        if (g_rewinding.load(std::memory_order_acquire)) {
            std::memset(outBuf, 0, byteCount);
        }
        return;
    }

    Track& track = g_tracks[slot][channel];
    rw::mem::SpinGuard guard(track.lock);
    // Re-check under the track lock so setEnabled(false) cannot race with ring init/access.
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    g_callbacks.fetch_add(1, std::memory_order_relaxed);

    uint32_t prev = g_seenChannels.load(std::memory_order_relaxed);
    while (channel + 1u > prev &&
           !g_seenChannels.compare_exchange_weak(prev, channel + 1u, std::memory_order_relaxed)) {
    }

    if (!g_rewinding.load(std::memory_order_acquire)) {
        if (!track.ring.ready()) {
            track.ring.init(kSampleRate, 1, kRingSeconds);
        }
        track.ring.pushFloat(outBuf, frames);
        if (track.ring.resumeFadeLeft() > 0) {
            track.ring.applyResumeFade(outBuf, frames);
        }
    } else {
        track.ring.pullReversedFloat(outBuf, frames);
    }
}

__attribute__((noinline))
void onCopyChannel(void* stream, float* outBuf, uint32_t byteCount, uint32_t channel) {
    auto origFn = reinterpret_cast<CopyChannelFn>(g_copyHook.orig);
    if (origFn != nullptr) {
        origFn(stream, outBuf, byteCount, channel);
    }
    if (!g_enabled.load(std::memory_order_acquire)) {
        return;
    }

    const uintptr_t caller = reinterpret_cast<uintptr_t>(__builtin_return_address(0));
    const uintptr_t callerRva = caller - g_gameBase;

    // Ignore intermediate mix-input copies; only tap the final spatial-audio output sites.
    if (callerRva != kOutputCallRva0 && callerRva != kOutputCallRva1) {
        return;
    }
    processOutput(stream, outBuf, byteCount, channel);
}

void resetState() noexcept {
    g_rewinding.store(false, std::memory_order_release);
    for (int s = 0; s < kMaxStreams; ++s) {
        g_streams[s].store(nullptr, std::memory_order_release);
    }
    g_seenChannels.store(0, std::memory_order_relaxed);
    g_callbacks.store(0, std::memory_order_relaxed);
    forEachTrack([](RingBuffer& r) noexcept { r.reset(); });
}

}  // namespace

int streamSlot(std::atomic<void*> (&slots)[kMaxStreams], void* stream) noexcept {
    for (int i = 0; i < kMaxStreams; ++i) {
        void* cur = slots[i].load(std::memory_order_acquire);
        if (cur == stream) {
            return i;
        }
        if (cur == nullptr) {
            if (slots[i].compare_exchange_strong(cur, stream,
                                                 std::memory_order_acq_rel,
                                                 std::memory_order_acquire) ||
                cur == stream) {
                return i;
            }
        }
    }
    return -1;
}

void RingBuffer::init(uint32_t sampleRate, uint32_t channels, double seconds) {
    rate_ = sampleRate;
    channels_ = channels;
    const double clampedSec = std::max(1.0, seconds);
    capFrames_ = static_cast<uint32_t>(clampedSec * static_cast<double>(sampleRate));
    if (capFrames_ == 0 || channels_ == 0) {
        reset();
        return;
    }
    data_.assign(static_cast<size_t>(capFrames_) * channels_, 0.0f);
    clear();
}

void RingBuffer::reset() noexcept {
    std::vector<float>().swap(data_);
    rate_ = 0;
    channels_ = 0;
    capFrames_ = 0;
    clear();
}

void RingBuffer::clear() noexcept {
    writePos_ = 0;
    readPos_ = 0;
    avail_ = 0;
    rewindAvail_ = 0;
    fadeInDone_ = 0;
    resumeFade_ = 0;
}

void RingBuffer::pushFloat(const float* samples, uint32_t frames) noexcept {
    if (samples == nullptr || capFrames_ == 0 || channels_ == 0 || frames == 0) {
        return;
    }
    const size_t ch = static_cast<size_t>(channels_);
    if (frames >= capFrames_) {
        const size_t skip = static_cast<size_t>(frames - capFrames_) * ch;
        const size_t total = static_cast<size_t>(capFrames_) * ch;
        std::memcpy(data_.data(), samples + skip, total * sizeof(float));
        writePos_ = capFrames_;
        avail_ = capFrames_;
        return;
    }
    const uint32_t head = static_cast<uint32_t>(writePos_ % capFrames_);
    const uint32_t firstChunk = std::min(frames, capFrames_ - head);
    std::memcpy(data_.data() + static_cast<size_t>(head) * ch,
                samples,
                static_cast<size_t>(firstChunk) * ch * sizeof(float));
    if (firstChunk < frames) {
        const uint32_t tailChunk = frames - firstChunk;
        std::memcpy(data_.data(),
                    samples + static_cast<size_t>(firstChunk) * ch,
                    static_cast<size_t>(tailChunk) * ch * sizeof(float));
    }
    writePos_ += frames;
    avail_ = std::min(capFrames_, avail_ + frames);
}

void RingBuffer::startRewind() noexcept {
    readPos_ = writePos_;
    rewindAvail_ = avail_;
    fadeInDone_ = 0;
    resumeFade_ = 0;
}

uint32_t RingBuffer::pullReversedFloat(float* out, uint32_t frames) noexcept {
    if (out == nullptr || capFrames_ == 0 || channels_ == 0 || frames == 0) {
        return 0;
    }
    uint32_t nonSilent = 0;
    for (uint32_t f = 0; f < frames; ++f) {
        float* dst = out + static_cast<size_t>(f) * channels_;
        if (rewindAvail_ == 0 || readPos_ == 0) {
            for (uint32_t c = 0; c < channels_; ++c) {
                dst[c] = 0.0f;
            }
            continue;
        }
        --readPos_;
        --rewindAvail_;
        const uint32_t idx = static_cast<uint32_t>(readPos_ % capFrames_);
        const float* src = data_.data() + static_cast<size_t>(idx) * channels_;

        float gain = 1.0f;
        if (fadeInDone_ < kFadeFrames) {
            gain = std::min(gain, static_cast<float>(fadeInDone_) / static_cast<float>(kFadeFrames));
        }
        if (rewindAvail_ < kFadeFrames) {
            gain = std::min(gain, static_cast<float>(rewindAvail_) / static_cast<float>(kFadeFrames));
        }
        ++fadeInDone_;

        for (uint32_t c = 0; c < channels_; ++c) {
            dst[c] = src[c] * gain;
        }
        ++nonSilent;
    }
    return nonSilent;
}

void RingBuffer::stopRewind() noexcept {
    // Trim the undone future from the ring buffer so resumed audio aligns with the timeline cut.
    writePos_ = readPos_;
    avail_ = rewindAvail_;
    resumeFade_ = kFadeFrames;
}

void RingBuffer::applyResumeFade(float* samples, uint32_t frames) noexcept {
    if (samples == nullptr || resumeFade_ == 0 || channels_ == 0) {
        return;
    }
    for (uint32_t f = 0; f < frames && resumeFade_ > 0; ++f) {
        const float gain = 1.0f - static_cast<float>(resumeFade_) / static_cast<float>(kFadeFrames);
        --resumeFade_;
        float* dst = samples + static_cast<size_t>(f) * channels_;
        for (uint32_t c = 0; c < channels_; ++c) {
            dst[c] *= gain;
        }
    }
}

bool install() {
    if (g_copyHook.active) {
        return true;
    }
    if (!rw::mem::isBuildSupported() || rw::mem::imageSize() <= kCopyChannelRva + 16) {
        return false;
    }
    if (!rw::mem::checkPrologue(kCopyChannelRva, kCopyPrologue, sizeof(kCopyPrologue))) {
        return false;
    }

    resetState();
    g_gameBase = rw::mem::base();

    // Pre-allocate stream 0 tracks before enabling the hook so the audio thread never allocates for it.
    if (g_enabled.load(std::memory_order_acquire)) {
        for (uint32_t c = 0; c < kMaxChannels; ++c) {
            rw::mem::SpinGuard guard(g_tracks[0][c].lock);
            g_tracks[0][c].ring.init(kSampleRate, 1, kRingSeconds);
        }
    }

    if (!g_copyHook.installRva(kCopyChannelRva, kCopyPrologue, sizeof(kCopyPrologue),
                               reinterpret_cast<void*>(&onCopyChannel))) {
        g_gameBase = 0;
        resetState();
        return false;
    }
    return true;
}

void uninstall() {
    g_rewinding.store(false, std::memory_order_release);
    g_copyHook.remove();
    g_gameBase = 0;
    resetState();
}

bool isInstalled() noexcept {
    return g_copyHook.active;
}

void setEnabled(bool enabled) noexcept {
    if (enabled) {
        if (g_enabled.load(std::memory_order_acquire)) {
            return;
        }
        resetState();
        if (g_copyHook.active) {
            for (uint32_t c = 0; c < kMaxChannels; ++c) {
                rw::mem::SpinGuard guard(g_tracks[0][c].lock);
                g_tracks[0][c].ring.init(kSampleRate, 1, kRingSeconds);
            }
        }
        g_enabled.store(true, std::memory_order_release);
        return;
    }
    // Block new callbacks before acquiring each track lock and freeing ring storage.
    g_enabled.store(false, std::memory_order_release);
    resetState();
}

bool isEnabled() noexcept {
    return g_enabled.load(std::memory_order_acquire);
}

size_t allocatedBytes() noexcept {
    size_t total = 0;
    forEachTrack([&total](RingBuffer& r) noexcept { total += r.allocatedBytes(); });
    return total;
}

void startRewind() {
    if (!g_copyHook.active || !g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    forEachTrack([](RingBuffer& r) noexcept { r.startRewind(); });
    g_rewinding.store(true, std::memory_order_release);
}

void stopRewind() {
    if (!g_copyHook.active) {
        return;
    }
    const bool was = g_rewinding.exchange(false, std::memory_order_acq_rel);
    if (!was) {
        return;
    }
    forEachTrack([](RingBuffer& r) noexcept { r.stopRewind(); });
}

void clear() {
    if (!g_copyHook.active || !g_enabled.load(std::memory_order_acquire)) {
        return;
    }
    forEachTrack([](RingBuffer& r) noexcept { r.clear(); });
}

bool isRewinding() noexcept {
    return g_rewinding.load(std::memory_order_acquire);
}

Stats stats() {
    Stats s{};
    s.sampleRate = static_cast<int>(kSampleRate);
    s.bitsPerSample = 32;
    if (!g_enabled.load(std::memory_order_acquire)) {
        return s;
    }
    s.channels = static_cast<int>(g_seenChannels.load(std::memory_order_relaxed));
    {
        rw::mem::SpinGuard guard(g_tracks[0][0].lock);
        s.secondsRecorded = g_tracks[0][0].ring.recordedSeconds();
    }
    for (int i = 0; i < kMaxStreams; ++i) {
        if (g_streams[i].load(std::memory_order_acquire) != nullptr) {
            ++s.streams;
        }
    }
    s.callbacks = g_callbacks.exchange(0, std::memory_order_relaxed);
    return s;
}

void processChannelForTest(void* stream, float* outBuf, uint32_t byteCount, uint32_t channel) noexcept {
    processOutput(stream, outBuf, byteCount, channel);
}

}  // namespace rw::audio
