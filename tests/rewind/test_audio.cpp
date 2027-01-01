// Offline unit tests for src/rewind/audio.h & audio.cpp (RingBuffer, stream slots, channel seam).
#include "audio.h"
#include "game_mem.h"
#include "vicehook_abi.h"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <vector>

namespace {

int g_passed = 0;
int g_failed = 0;

void check(const char* name, bool ok) {
    if (ok) {
        ++g_passed;
    } else {
        ++g_failed;
        std::printf("FAIL  %s\n", name);
    }
}

bool approxEq(double a, double b, double eps = 0.001) {
    return std::fabs(a - b) < eps;
}

}  // namespace

int main() {
    using namespace rw::audio;

    // 1. Mirror Tenet-VI audio_test.cpp: stereo ramp, reverse pull, fade-in, stopRewind trim, resume fade.
    {
        RingBuffer rb;
        rb.init(1000, 2, 1.0);
        check("init configures ready buffer",
              rb.ready() && rb.sampleRate() == 1000 && rb.channels() == 2 && rb.capacityFrames() == 1000);

        std::vector<float> in(800 * 2);
        for (int f = 0; f < 800; ++f) {
            in[static_cast<size_t>(f) * 2 + 0] = static_cast<float>(f);
            in[static_cast<size_t>(f) * 2 + 1] = -static_cast<float>(f);
        }
        rb.pushFloat(in.data(), 800);
        check("recordedSeconds matches pushed frames", approxEq(rb.recordedSeconds(), 0.8));

        rb.startRewind();
        std::vector<float> out(500 * 2, 999.0f);
        const uint32_t got = rb.pullReversedFloat(out.data(), 500);
        check("pullReversedFloat returns 500 history frames", got == 500);
        check("fade-in starts at zero", std::fabs(out[0]) < 1e-4f && std::fabs(out[1]) < 1e-4f);
        check("reversed frame 300 matches original frame 499",
              std::fabs(out[300 * 2 + 0] - 499.0f) < 0.01f &&
              std::fabs(out[300 * 2 + 1] + 499.0f) < 0.01f);

        rb.stopRewind();
        check("stopRewind discards undone future", approxEq(rb.recordedSeconds(), 0.3));
        check("stopRewind arms 256-frame resume fade", rb.resumeFadeLeft() == kFadeFrames);

        std::vector<float> live(300 * 2, 1.0f);
        rb.applyResumeFade(live.data(), 300);
        check("resume fade ramps 0 -> 1 over 256 frames",
              live[0] < 0.01f && live[256 * 2] > 0.99f && rb.resumeFadeLeft() == 0);
    }

    // 2. Overflow push (>= capacity) and chunked wrap-around across ring boundary.
    {
        RingBuffer rb;
        rb.init(1000, 2, 1.0);

        std::vector<float> big(1500 * 2);
        for (int f = 0; f < 1500; ++f) {
            big[static_cast<size_t>(f) * 2 + 0] = static_cast<float>(f);
            big[static_cast<size_t>(f) * 2 + 1] = 1.0f;
        }
        rb.pushFloat(big.data(), 1500);
        check("overflow push caps recordedSeconds at 1.0", approxEq(rb.recordedSeconds(), 1.0));
        rb.startRewind();
        std::vector<float> tail(400 * 2);
        check("overflow pull returns 400", rb.pullReversedFloat(tail.data(), 400) == 400);
        check("overflow reversed frame 300 matches original 1199",
              std::fabs(tail[300 * 2] - 1199.0f) < 0.01f);

        // Chunked wrap: push 700, then push 600 (wraps past 1000, keeping frames 300..1299).
        rb.clear();
        check("clear drops recordedSeconds to 0", approxEq(rb.recordedSeconds(), 0.0));
        std::vector<float> c1(700 * 2);
        std::vector<float> c2(600 * 2);
        for (int f = 0; f < 700; ++f) {
            c1[static_cast<size_t>(f) * 2 + 0] = static_cast<float>(f);
            c1[static_cast<size_t>(f) * 2 + 1] = -static_cast<float>(f);
        }
        for (int f = 0; f < 600; ++f) {
            c2[static_cast<size_t>(f) * 2 + 0] = static_cast<float>(700 + f);
            c2[static_cast<size_t>(f) * 2 + 1] = -static_cast<float>(700 + f);
        }
        rb.pushFloat(c1.data(), 700);
        rb.pushFloat(c2.data(), 600);
        check("chunked wrap caps at 1.0 s", approxEq(rb.recordedSeconds(), 1.0));
        rb.startRewind();
        std::vector<float> wrapped(800 * 2);
        check("chunked wrap pull returns 800", rb.pullReversedFloat(wrapped.data(), 800) == 800);
        check("chunked wrap frame 300 matches 999", std::fabs(wrapped[300 * 2] - 999.0f) < 0.01f);
        check("chunked wrap frame 700 matches 599 across seam", std::fabs(wrapped[700 * 2] - 599.0f) < 0.01f);

        // Pull past remaining 200 frames: tail fades to zero and remaining frames are exact 0.
        std::vector<float> exhaust(400 * 2, 123.0f);
        const uint32_t rest = rb.pullReversedFloat(exhaust.data(), 400);
        check("exhaustion returns exact remaining 200 frames", rest == 200);
        check("tail fade ends near zero and past end is zeroed",
              std::fabs(exhaust[199 * 2]) < 1.0f && exhaust[200 * 2] == 0.0f && exhaust[399 * 2] == 0.0f);

        rb.reset();
        check("reset releases storage and clears ready", !rb.ready() && rb.capacityFrames() == 0);
    }

    // 3. Exact capacity push and zero/null safety.
    {
        RingBuffer rb;
        rb.init(1000, 1, 1.0);
        std::vector<float> exact(1000);
        for (int f = 0; f < 1000; ++f) exact[static_cast<size_t>(f)] = static_cast<float>(f);
        rb.pushFloat(exact.data(), 1000);
        check("exact capacity push fills ring", approxEq(rb.recordedSeconds(), 1.0));
        rb.pushFloat(nullptr, 50);
        check("null push is ignored", approxEq(rb.recordedSeconds(), 1.0));
        rb.startRewind();
        std::vector<float> out(400);
        check("exact capacity pull returns 400", rb.pullReversedFloat(out.data(), 400) == 400);
        check("exact capacity frame 300 matches 699", std::fabs(out[300] - 699.0f) < 0.01f);
        check("zero-frame pull returns 0", rb.pullReversedFloat(out.data(), 0) == 0);
    }

    // 4. streamSlot isolation across kMaxStreams + overflow returns -1.
    {
        std::atomic<void*> known[kMaxStreams]{};
        int s[kMaxStreams + 1]{};
        check("streamSlot maps distinct pointers and reuses existing",
              streamSlot(known, &s[0]) == 0 &&
              streamSlot(known, &s[1]) == 1 &&
              streamSlot(known, &s[0]) == 0 &&
              streamSlot(known, &s[2]) == 2 &&
              streamSlot(known, &s[3]) == 3 &&
              streamSlot(known, &s[4]) == -1);
    }

    // 5. Module install rejection on unsupported build + live processChannelForTest seam.
    {
        rw::mem::TestOps badOps{};
        badOps.fakeBase = 0x100000u;
        badOps.fakeSize = 0x6000000u;
        badOps.fakeBuild = 999u;
        rw::mem::setTestOps(badOps);
        check("install rejects unsupported build", !install() && !isInstalled());
        rw::mem::clearTestOps();

        int s0 = 0;
        std::vector<float> ch(600, 2.0f);
        processChannelForTest(&s0, ch.data(), static_cast<uint32_t>(ch.size() * sizeof(float)), 0);
        // Invalid byteCount (<4 or misaligned) ignored safely.
        processChannelForTest(&s0, ch.data(), 3u, 0);
        processChannelForTest(&s0, ch.data(), 6u, 0);
        const Stats st = stats();
        check("processChannelForTest records callbacks/channels/streams",
              st.callbacks == 1 && st.channels >= 1 && st.streams >= 1 && st.secondsRecorded > 0.01);
        check("allocatedBytes reflects active 48 kHz 16 s ring",
              allocatedBytes() == static_cast<size_t>(kSampleRate * kRingSeconds) * sizeof(float));

        // Disabling releases ring storage and turns callbacks into no-op pass-throughs.
        setEnabled(false);
        check("setEnabled(false) frees audio ring storage",
              !isEnabled() && allocatedBytes() == 0 && stats().secondsRecorded == 0.0 && stats().callbacks == 0);
        std::vector<float> pass(128, 3.25f);
        processChannelForTest(&s0, pass.data(), static_cast<uint32_t>(pass.size() * sizeof(float)), 0);
        check("disabled processChannelForTest passes through without realloc",
              pass[0] == 3.25f && pass[127] == 3.25f && allocatedBytes() == 0 && stats().callbacks == 0);

        // Re-enabling lazily allocates again on fresh history.
        setEnabled(true);
        check("setEnabled(true) re-enables cleanly", isEnabled() && allocatedBytes() == 0);
        processChannelForTest(&s0, ch.data(), static_cast<uint32_t>(ch.size() * sizeof(float)), 0);
        check("re-enabled audio lazily reallocates and records",
              allocatedBytes() == static_cast<size_t>(kSampleRate * kRingSeconds) * sizeof(float) &&
              stats().secondsRecorded > 0.01);

        // Concurrent audio-thread writes vs disable/enable toggles (Win32 CreateThread avoids winpthread).
        struct ThreadCtx {
            std::atomic<bool> stop{false};
            int streamToken = 0;
        } ctx;
        auto threadProc = [](LPVOID param) -> DWORD {
            auto* c = static_cast<ThreadCtx*>(param);
            float buf[64]{};
            for (int i = 0; i < 64; ++i) buf[i] = 1.0f;
            while (!c->stop.load(std::memory_order_acquire)) {
                processChannelForTest(&c->streamToken, buf, sizeof(buf), 0);
            }
            return 0;
        };
        HANDLE worker = CreateThread(nullptr, 0, threadProc, &ctx, 0, nullptr);
        check("concurrent stress worker started", worker != nullptr);
        if (worker != nullptr) {
            for (int i = 0; i < 25; ++i) {
                setEnabled(false);
                setEnabled(true);
            }
            setEnabled(false);
            ctx.stop.store(true, std::memory_order_release);
            WaitForSingleObject(worker, 5000);
            CloseHandle(worker);
        }
        check("post-stress disabled state stays freed with zero leak",
              !isEnabled() && allocatedBytes() == 0 && stats().callbacks == 0);

        setEnabled(true);
        uninstall();
    }

    rw::mem::clearTestOps();
    rw::vh::resetForTest();

    std::printf("test_audio: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
