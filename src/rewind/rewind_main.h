// Native rewind coordinator interface, IPC schemas, and pure JSON codec declarations.
// Clean-room implementation for ViceHook 0.28.1+ (MinGW-w64 g++ C++17, zero D3D12 FX).
#pragma once

#include <cstddef>
#include <cstdint>

#include "vicehook_abi.h"

namespace rw::main {

constexpr int kIpcVersion = 1;
constexpr float kCamNearClip = 0.05f;
constexpr double kMinSpeedMult = 0.25;
constexpr double kMaxSpeedMult = 4.0;
constexpr double kMinHorizonS = 2.0;
constexpr double kMaxHorizonS = 60.0;
constexpr double kDefaultHorizonS = 15.0;

constexpr const char* kEventReady = "rewindvi:rw_ready";
constexpr const char* kEventState = "rewindvi:rw_state";
constexpr const char* kEventCmd = "rewindvi:rw_cmd";
constexpr const char* kEventPing = "rewindvi:rw_ping";

struct Config {
    double speedMult = 1.0;
    double horizonS = kDefaultHorizonS;
    bool standaloneInput = true;
    bool enabled = true;
    bool audioEnabled = true;
    bool cameraEnabled = true;
};

enum class CmdKind : int {
    None = 0,
    Ping,
    Start,
    Stop,
    Speed,
    Config,
    Reset,
    Panic,
};

struct Cmd {
    CmdKind kind = CmdKind::None;
    bool hasSpeed = false;
    double speed = 1.0;
    bool hasHorizon = false;
    double horizonS = kDefaultHorizonS;
    bool hasStandaloneInput = false;
    bool standaloneInput = true;
    bool hasEnabled = false;
    bool enabled = true;
    bool hasAudio = false;
    bool audio = true;
    bool hasCamera = false;
    bool camera = true;
};

struct ReadyInfo {
    int ver = kIpcVersion;
    int build = vh::kSupportedBuild;
    bool supported = false;
    bool audio = false;
    bool explosions = false;
    bool particles = false;
    bool poses = false;
    bool world = false;
    bool tasks = false;
    bool police = false;
    bool clothes = false;
    bool stats = false;
};

struct StateTelemetry {
    bool rewinding = false;
    int active = 0;
    int tracks = 0;
    double spanS = 0.0;
    double cursorAgeS = 0.0;
    double speed = 1.0;
    int reborn = 0;
    int ghosts = 0;
    int explosions = 0;
    int particles = 0;
    double audioS = 0.0;
    const char* err = "";
};

// Bounded zero-allocation JSON parser/formatters matching ViceHook event bus payloads.
bool parseCmdJson(const char* json, size_t maxLen, Cmd& out) noexcept;
size_t formatReadyJson(const ReadyInfo& info, char* out, size_t cap) noexcept;
size_t formatStateJson(const StateTelemetry& st, char* out, size_t cap) noexcept;

// Script entry points & lifecycle (used by DllMain and optional test harnesses).
void scriptMain();
void makeGhosts();
void makeCars();
void makeDrivers();
void unload();
void onKey(DWORD key, WORD repeats, BYTE scanCode, BOOL isExtended,
           BOOL isWithAlt, BOOL wasDownBefore, BOOL isUpNow);
void onDllAttach(HMODULE module) noexcept;
void onDllDetach(HMODULE module) noexcept;

// Unified single-ASI lifecycle hooks (zero duplicate registrations or DllMain).
bool initForUnified(HMODULE module) noexcept;
void markStopping() noexcept;
void unsubscribeIpc() noexcept;
void detachTeardown() noexcept;

}  // namespace rw::main
