// Main native rewind coordinator and DLL entry point.
// Clean-room C++17 re-implementation for GTA VI build 1794606036 (Xbox Series 1.0.2.1),
// targeting MinGW-w64 g++ 16.2.0 and ViceHook 0.28.1+ (zero MSVC-only syntax, zero D3D12 FX).
#include "rewind_main.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "audio.h"
#include "clothes.h"
#include "explosions.h"
#include "game_mem.h"
#include "natives_min.h"
#include "particles.h"
#include "police.h"
#include "poses.h"
#include "stats.h"
#include "tasks.h"
#include "timeline.h"
#include "world.h"

namespace rw::main {

namespace {

using namespace rw::nat;

// ---- Tuning & coordinator constants ----

constexpr double kSampleClose = 0.05;     // 20 Hz <= 45 m & moved objects
constexpr double kSampleMid = 0.12;       // ~8 Hz 45..100 m
constexpr double kSampleFar = 0.30;       // ~3 Hz 100..200 m
constexpr float kCloseRadius = 45.0f;
constexpr float kMidRadius = 100.0f;
constexpr float kThirdRadius = 130.0f;    // every 3rd frame beyond 130 m
constexpr float kPoseRadius = 80.0f;      // bone capture & every-2nd-frame playback threshold
constexpr double kSampleRest = 0.4;       // resting objects (< kGone)
constexpr double kListSeconds = 0.5;      // neighborhood refresh period
constexpr double kDamageSeconds = 0.25;   // vehicle damage/switch polling period
constexpr double kBudgetMs = 1.0;         // recording pass budget (objects, close)
constexpr double kFarBudgetMs = 1.0;      // minimum recording pass budget for distant pool
constexpr double kHoldSeconds = 0.3;      // pad LB+RB hold threshold
constexpr double kTogether = 0.25;        // pad LB+RB chord window
constexpr double kEaseSeconds = 0.25;     // post-rewind bone ease duration
constexpr double kSlowEase = 0.8;         // pose ease when released still down
constexpr float kRadius = 200.0f;         // actor/vehicle scan radius
constexpr float kObjectRadius = 80.0f;    // moved-object scan radius
constexpr float kWorldSpeed = 0.1f;       // slowed world scale during rewind
constexpr float kRailLimit = 600.0f;      // train rail speed clamp (m/s)
constexpr int kTries = 20;                // max retries for stubborn natives
constexpr float kSamePlace = 0.05f;
constexpr float kStillMove = 0.01f;       // skip redundant frozen transforms
constexpr float kStillTurn = 0.005f;
constexpr float kStanding = 0.97f;
constexpr float kKeepFallDrop = 0.35f;
constexpr double kUpSeconds = 0.5;
constexpr float kCarReach = 4.0f;
constexpr float kCarAhead = 0.15f;
constexpr float kFireRadius = 15.0f;
constexpr float kScorchRadius = 8.0f;
constexpr float kBloodRadius = 2.0f;
constexpr double kPushSeconds = 0.15;
constexpr double kStartSeconds = 1.5;
constexpr double kPoliceSeconds = 0.25;
constexpr double kPoliceStep = 0.1;
constexpr double kPoliceHold = 1.5;
constexpr double kCalmSeconds = 1.0;
constexpr double kWatchSeconds = 30.0;
constexpr double kWipeStep = 0.2;
constexpr double kWipeSeconds = 3.0;
constexpr float kCarMoves = 2.0f;
constexpr Hash kDriveStyle = 0x104083u;
constexpr float kDoorMoved = 0.03f;
constexpr uint32_t kTintFx = 0u;
constexpr Hash kScriptCamHash = 0x019286A9u;  // DEFAULT_SCRIPTED_CAMERA
constexpr double kViewBlend = 0.4;
constexpr float kStickRest = 0.24f;
constexpr float kLookAround = 2.8f;
constexpr float kLookUp = 1.7f;
constexpr int kViewBackMs = 700;
constexpr float kRoadRadius = 120.0f;
constexpr double kEarlySpawn = 0.6;
constexpr size_t kMostReborn = 88;
constexpr float kKeepBack = 700.0f;
constexpr float kKeepLess = 180.0f;
constexpr double kSettleSeconds = 4.0;
constexpr double kDeafSeconds = 0.4;
constexpr float kFreshDrive = 80.0f;
constexpr double kNotYet = 0.5;
constexpr int kTyres = 8;
constexpr int kDoors = kDoorCount;
constexpr int kWindows = 8;
constexpr double kStateEmitInterval = 0.10;  // ~10 Hz telemetry
constexpr size_t kMaxDeadProjs = 8;
constexpr size_t kMaxCmdQueue = 32;
constexpr size_t kMaxJsonInput = 4096;

constexpr uint16_t kPadStart = 0x0010u;
constexpr uint16_t kPadLB = 0x0100u;
constexpr uint16_t kPadRB = 0x0200u;
constexpr uint16_t kPadL3R3Unused = 0x0C00u;  // bits reserved for XInput padding (never suppress right stick)

// GTA VI PAD:: control hashes suppressed during ViceHook 0.28.1 fallback rewind hold.
// Intentionally excludes camera look (INPUT_LOOK_*) and pause (INPUT_FRONTEND_PAUSE*).
constexpr int kPadGroupPlayer = 0;
constexpr Hash kRewindBlockedControls[] = {
    0x4D8FB4C1u,  // INPUT_MOVE_LR
    0xFDA83190u,  // INPUT_MOVE_UD
    0x8FD015D8u,  // INPUT_MOVE_UP_ONLY
    0xD27782E3u,  // INPUT_MOVE_DOWN_ONLY
    0x7065027Du,  // INPUT_MOVE_LEFT_ONLY
    0xB4E465B4u,  // INPUT_MOVE_RIGHT_ONLY
    0xAC4BD4F1u,  // INPUT_OPEN_WHEEL_MENU (LB)
    0xDE794E3Eu,  // INPUT_COVER (RB)
    0xE30CD707u,  // INPUT_RELOAD
    0xB2F377E8u,  // INPUT_MELEE_ATTACK
    0xCEFD9220u,  // INPUT_ENTER
    0x07CE1E61u,  // INPUT_ATTACK (RT)
    0xF84FA74Fu,  // INPUT_AIM (LT)
    0xD9D0E1C0u,  // INPUT_JUMP
    0xD0842EDFu,  // INPUT_SELECT_NEXT_WEAPON
    0xF78D7337u,  // INPUT_SELECT_PREV_WEAPON
    0x972F8D1Eu,  // INPUT_CHARACTER_WHEEL
    0xB73BCA77u,  // INPUT_CONTEXT
    0xF19BE385u,  // INPUT_CONTEXT_SECONDARY
    0xDB096B85u,  // INPUT_DUCK
    0x8FFC75D6u,  // INPUT_SPRINT
    0x4CF871D0u,  // INPUT_PHONE
    0xFEFAB9B4u,  // INPUT_VEH_EXIT
    0x5B9FD4E2u,  // INPUT_VEH_ACCELERATE
    0x6E1F639Bu,  // INPUT_VEH_BRAKE
    0x63A0D258u,  // INPUT_VEH_HORN
    0x65D24C98u,  // INPUT_VEH_HANDBRAKE
    0xF1301666u,  // INPUT_VEH_HEADLIGHT
    0x4915AC0Au,  // INPUT_VEH_RADIO_WHEEL
    0x26E9DC00u,  // live LT
    0x8CC9CD42u,  // live RT
    0xE624C062u,  // INPUT_SCRIPT_LB
    0x91E9231Cu,  // INPUT_SCRIPT_RB
    0x2B314A1Eu,  // INPUT_SCRIPT_LT
    0x26E9CD17u,  // INPUT_SCRIPT_RT
};

// ---- Internal structs ----

struct SwitchDef {
    int (*read)(Entity);
    void (*write)(Entity, int);
};

constexpr int kLightsSwitch = 4;
const SwitchDef kSwitchDefs[kSwitches] = {
    {[](Entity e) -> int { return world::engineOn(e) ? 1 : 0; },
     [](Entity e, int on) { VEHICLE::SET_VEHICLE_ENGINE_ON(e, on != 0, TRUE, FALSE); }},
    {[](Entity e) -> int { return VEHICLE::IS_VEHICLE_SIREN_ON(e) != FALSE ? 1 : 0; },
     [](Entity e, int on) { VEHICLE::SET_VEHICLE_SIREN(e, on != 0); }},
    {[](Entity e) -> int { return VEHICLE::IS_VEHICLE_ALARM_ACTIVATED(e) != FALSE ? 1 : 0; },
     [](Entity e, int on) { VEHICLE::SET_VEHICLE_ALARM(e, on != 0); }},
    {[](Entity e) -> int { return VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS(e); },
     [](Entity e, int lock) { VEHICLE::SET_VEHICLE_DOORS_LOCKED(e, lock); }},
    {[](Entity e) -> int { return world::lightsOn(e) ? 1 : 0; },
     [](Entity e, int on) { world::setLights(e, on != 0, true); }},
};

struct Around {
    Entity e;
    int kind = 0;
    float distSq = 0.0f;
};

struct Live {
    bool isVehicle = false;
    bool isObject = false;
    bool isProjectile = false;
    bool frozen = false;
    bool gameFrozen = false;
    bool revived = false;
    bool gone = false;
    bool hidden = false;
    int reviveTries = 0;
    int fixTries = 0;
    int seatTries = 0;
    bool repaired = false;
    unsigned stood = 0;
    unsigned every = 1;
    bool lit = false;
    float dents = 0.0f;
    bool reborn = false;
    bool mounted = false;
    bool debris = false;
    Entity owner;
    State damage;
    bool hasApplied = false;
    Vector3 lastPos;
    Vector3 lastRot;
};

struct Active {
    Entity e;
    const Timeline::Track* track = nullptr;
    Live live;
};

struct CarLook {
    uint64_t model = 0;
    uint64_t driver = 0;
    std::vector<uint32_t> parts;
    double looked = 0.0;
};

struct Reborn {
    const Timeline::Track* track = nullptr;
    Entity was;
    double from = 0.0;
    double to = 0.0;
    Vehicle car;
    Ped driver;
    bool asked = false;
    bool askedDriver = false;
    bool wantsDriver = false;
    bool over = false;
};

struct Moment {
    double t = 0.0;
    int hours = 0;
    int minutes = 0;
    int seconds = 0;
    std::shared_ptr<const police::Known> police;
    std::shared_ptr<const clothes::Look> clothes;
};

struct AmmoCount {
    Hash type = 0;
    int total = 0;
};

struct Loadout {
    double t = 0.0;
    Hash weapon = 0;
    Hash ammoType = 0;
    uint32_t guid[4]{};
    bool hasGuid = false;
    int clip = -1;
    std::vector<AmmoCount> ammos;
};

struct BulletTrack {
    uintptr_t key = 0;
    double tStart = 0.0;
    double tEnd = 0.0;
    Vector3 start;
    Vector3 end;
    bool decalCleared = false;
};

struct GhostProj {
    Entity obj;
    const Timeline::Track* track = nullptr;
    bool visible = false;
    bool asked = false;
    bool failed = false;
};

struct BrokenRef {
    uint32_t ref = world::kNoRef;
    double t = 0.0;
    bool fixed = false;
};

struct Ease {
    std::shared_ptr<const Pose> pose;
    double left = 0.0;
    double total = 0.0;
};

struct Push {
    Entity e;
    Vector3 vel;
};

struct StartEngine {
    Entity e;
    float fuel = -1.0f;
    double again = 0.0;
};

// ---- Minimal zero-dependency JSON parser helpers ----

struct JsonCur {
    const char* s = nullptr;
    size_t len = 0;
    size_t pos = 0;
};

void jSkipWs(JsonCur& c) noexcept {
    while (c.pos < c.len) {
        const char ch = c.s[c.pos];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') ++c.pos;
        else break;
    }
}

bool jHex4(JsonCur& c, uint32_t& out) noexcept {
    if (c.len - c.pos < 4) return false;
    uint32_t v = 0;
    for (int i = 0; i < 4; ++i) {
        const char ch = c.s[c.pos + static_cast<size_t>(i)];
        uint32_t d = 0;
        if (ch >= '0' && ch <= '9') d = static_cast<uint32_t>(ch - '0');
        else if (ch >= 'a' && ch <= 'f') d = static_cast<uint32_t>(10 + ch - 'a');
        else if (ch >= 'A' && ch <= 'F') d = static_cast<uint32_t>(10 + ch - 'A');
        else return false;
        v = (v << 4u) | d;
    }
    c.pos += 4;
    out = v;
    return true;
}

bool jParseString(JsonCur& c, char* dst, size_t cap, bool capture) noexcept {
    jSkipWs(c);
    if (c.pos >= c.len || c.s[c.pos] != '"') return false;
    ++c.pos;
    size_t outLen = 0;
    if (capture && dst != nullptr && cap > 0) dst[0] = '\0';
    while (c.pos < c.len) {
        const unsigned char ch = static_cast<unsigned char>(c.s[c.pos++]);
        if (ch == '"') {
            if (capture && dst != nullptr && cap > 0) dst[outLen] = '\0';
            return true;
        }
        if (ch < 0x20u) return false;
        char decoded = static_cast<char>(ch);
        if (ch == '\\') {
            if (c.pos >= c.len) return false;
            const char esc = c.s[c.pos++];
            switch (esc) {
                case '"':  decoded = '"'; break;
                case '\\': decoded = '\\'; break;
                case '/':  decoded = '/'; break;
                case 'b':  decoded = '\b'; break;
                case 'f':  decoded = '\f'; break;
                case 'n':  decoded = '\n'; break;
                case 'r':  decoded = '\r'; break;
                case 't':  decoded = '\t'; break;
                case 'u': {
                    uint32_t cp = 0;
                    if (!jHex4(c, cp) || cp == 0) return false;
                    decoded = cp < 0x80u ? static_cast<char>(cp) : '?';
                    break;
                }
                default: return false;
            }
        }
        if (capture && dst != nullptr && outLen + 1 < cap) {
            dst[outLen++] = decoded;
        }
    }
    return false;
}

bool jMatchLit(JsonCur& c, const char* lit, size_t n) noexcept {
    if (c.len - c.pos < n || std::memcmp(c.s + c.pos, lit, n) != 0) return false;
    c.pos += n;
    return true;
}

bool jParseBool(JsonCur& c, bool& out) noexcept {
    jSkipWs(c);
    if (jMatchLit(c, "true", 4)) {
        out = true;
        return true;
    }
    if (jMatchLit(c, "false", 5)) {
        out = false;
        return true;
    }
    return false;
}

bool jParseNumber(JsonCur& c, double& out) noexcept {
    jSkipWs(c);
    if (c.pos >= c.len) return false;
    char buf[64];
    size_t n = 0;
    const size_t start = c.pos;
    if (c.s[c.pos] == '-') ++c.pos;
    if (c.pos >= c.len) return false;
    if (c.s[c.pos] == '0') {
        ++c.pos;
    } else if (c.s[c.pos] >= '1' && c.s[c.pos] <= '9') {
        while (c.pos < c.len && c.s[c.pos] >= '0' && c.s[c.pos] <= '9') ++c.pos;
    } else {
        return false;
    }
    if (c.pos < c.len && c.s[c.pos] == '.') {
        ++c.pos;
        if (c.pos >= c.len || c.s[c.pos] < '0' || c.s[c.pos] > '9') return false;
        while (c.pos < c.len && c.s[c.pos] >= '0' && c.s[c.pos] <= '9') ++c.pos;
    }
    if (c.pos < c.len && (c.s[c.pos] == 'e' || c.s[c.pos] == 'E')) {
        ++c.pos;
        if (c.pos < c.len && (c.s[c.pos] == '+' || c.s[c.pos] == '-')) ++c.pos;
        if (c.pos >= c.len || c.s[c.pos] < '0' || c.s[c.pos] > '9') return false;
        while (c.pos < c.len && c.s[c.pos] >= '0' && c.s[c.pos] <= '9') ++c.pos;
    }
    n = c.pos - start;
    if (n == 0 || n >= sizeof(buf)) return false;
    std::memcpy(buf, c.s + start, n);
    buf[n] = '\0';
    char* end = nullptr;
    const double val = std::strtod(buf, &end);
    if (end != buf + n || !std::isfinite(val)) return false;
    out = val;
    return true;
}

bool jSkipValue(JsonCur& c, int depth) noexcept {
    if (depth > 16) return false;
    jSkipWs(c);
    if (c.pos >= c.len) return false;
    const char ch = c.s[c.pos];
    if (ch == '"') return jParseString(c, nullptr, 0, false);
    if (ch == 't') return jMatchLit(c, "true", 4);
    if (ch == 'f') return jMatchLit(c, "false", 5);
    if (ch == 'n') return jMatchLit(c, "null", 4);
    if (ch == '-' || (ch >= '0' && ch <= '9')) {
        double dummy = 0.0;
        return jParseNumber(c, dummy);
    }
    if (ch == '[') {
        ++c.pos;
        jSkipWs(c);
        if (c.pos < c.len && c.s[c.pos] == ']') {
            ++c.pos;
            return true;
        }
        for (;;) {
            if (!jSkipValue(c, depth + 1)) return false;
            jSkipWs(c);
            if (c.pos >= c.len) return false;
            if (c.s[c.pos] == ']') { ++c.pos; return true; }
            if (c.s[c.pos] != ',') return false;
            ++c.pos;
        }
    }
    if (ch == '{') {
        ++c.pos;
        jSkipWs(c);
        if (c.pos < c.len && c.s[c.pos] == '}') {
            ++c.pos;
            return true;
        }
        for (;;) {
            if (!jParseString(c, nullptr, 0, false)) return false;
            jSkipWs(c);
            if (c.pos >= c.len || c.s[c.pos] != ':') return false;
            ++c.pos;
            if (!jSkipValue(c, depth + 1)) return false;
            jSkipWs(c);
            if (c.pos >= c.len) return false;
            if (c.s[c.pos] == '}') { ++c.pos; return true; }
            if (c.s[c.pos] != ',') return false;
            ++c.pos;
        }
    }
    return false;
}

bool jAppendEscaped(const char* src, char* dst, size_t cap, size_t& pos) noexcept {
    if (src == nullptr) return true;
    for (const char* p = src; *p != '\0'; ++p) {
        const unsigned char ch = static_cast<unsigned char>(*p);
        if (ch == '"' || ch == '\\') {
            if (pos + 2 >= cap) return false;
            dst[pos++] = '\\';
            dst[pos++] = static_cast<char>(ch);
        } else if (ch >= 0x20u) {
            if (pos + 1 >= cap) return false;
            dst[pos++] = static_cast<char>(ch);
        }
    }
    dst[pos] = '\0';
    return true;
}

// ---- Coordinator state ----

HMODULE g_module = nullptr;
std::atomic<bool> g_key{false};
std::atomic<bool> g_unloading{false};

Config g_cfg{};
std::atomic<bool> g_enabled{true};
std::atomic<bool> g_standaloneInput{true};
bool g_ipcHeld = false;
const char* g_lastErr = "";

mem::CritSec g_cmdLock;
std::deque<Cmd> g_cmdQueue;
int g_subCmd = 0;
int g_subPing = 0;

ReadyInfo g_ready{};
double g_lastStateEmit = 0.0;
bool g_lastEmittedRewinding = false;

Timeline g_timeline;
std::deque<Moment> g_moments;
std::deque<Loadout> g_loadout;
double g_comboAt = 1e18;
std::deque<BulletTrack> g_bullets;
std::vector<GhostProj> g_ghosts;
std::atomic<unsigned> g_ghostRound{0};
std::vector<BrokenRef> g_brokenRefs;
int g_staticMended = 0;
int g_staticUnseen = 0;
std::vector<Hash> g_seenAmmoTypes;
std::vector<Around> g_around;
std::vector<Vector3> g_putOut;
std::set<Entity, EntityOrder> g_whole;
std::map<Entity, CarLook, EntityOrder> g_looks;
std::vector<Reborn> g_reborn;
std::vector<std::pair<Vehicle, Ped>> g_kept;
std::vector<Entity> g_deaf;
std::vector<Entity> g_newcomers;
double g_deafUntil = 0.0;
double g_began = 0.0;
int g_strangers = 0;
int g_notCome = 0;
int g_forgot = 0;
int g_forgave = 0;
std::set<Entity, EntityOrder> g_hung;
std::set<Entity, EntityOrder> g_heldProjs;
std::vector<uint64_t> g_driverModels;
std::vector<Active> g_active;
std::map<Entity, Ease, EntityOrder> g_easing;
std::vector<Push> g_push;
std::vector<StartEngine> g_starts;
double g_startUntil = 0.0;
double g_pushUntil = 0.0;
float g_worstJump = 0.0f;
uint32_t g_noStart = 0;
std::shared_ptr<const police::Known> g_police;
double g_policeUntil = 0.0;
int g_starCap = -1;
double g_calmUntil = 0.0;
double g_watchUntil = 0.0;
double g_letGoAt = 0.0;
double g_wipeUntil = 0.0;
std::shared_ptr<const clothes::Look> g_clothes;
Timeline g_falls;
std::set<Entity, EntityOrder> g_apart;
Ped g_player;
int g_undone = 0;
int g_projUndone = 0;
int g_bulletsDrawn = 0;
std::deque<Shot> g_shots;
std::vector<Seen> g_effects;
int g_effectsUndone = 0;
int g_marksUndone = 0;
int g_burnsUndone = 0;
Shot g_viewFrom{};
double g_viewSince = -1.0;
Entity g_seatNow;
int g_cam = -1;
double g_cursor = 0.0;
double g_clock = 0.0;
double g_sampleMs = 0.0;
double g_worstMs = 0.0;
double g_applyMs = 0.0;
double g_worstApplyMs = 0.0;
std::atomic<bool> g_rewinding{false};
bool g_smoke = false;
bool g_bones = false;
bool g_blasts = false;
bool g_worldHook = false;
bool g_audio = false;
bool g_stats = false;
bool g_policeOk = false;
bool g_clothesOk = false;
bool g_supported = false;

double g_objLooked = -1.0;
double g_recLooked = -1.0;
size_t g_closeTurn = 0;
size_t g_farTurn = 0;
int g_notComeLogged = 0;
int g_repairLogged = 0;
int g_strangersLogged = 0;
unsigned g_applyFrame = 0;
double g_undoEffectsAt = 0.0;
double g_goPoliceAt = 0.0;
double g_wipeMarksAt = 0.0;
double g_removeStrangersAt = 0.0;
double g_deafenAt = 0.0;
double g_padHeld = 0.0;
bool g_padCombo = false;
double g_padAlone = 0.0;
Vector3 g_camRot{};
Vector3 g_camFirst{};
float g_camReach = 1.0f;
double g_camLast = 0.0;

// ---- Small helpers ----

double nowSeconds() noexcept {
    using namespace std::chrono;
    return duration<double>(steady_clock::now().time_since_epoch()).count();
}

float distSq3(const Vector3& a, const Vector3& b) noexcept {
    const float dx = a.x - b.x;
    const float dy = a.y - b.y;
    const float dz = a.z - b.z;
    return dx * dx + dy * dy + dz * dz;
}

bool seated(Ped ped, Vehicle veh) noexcept {
    return veh.valid() && PED::IS_PED_SITTING_IN_VEHICLE(ped, veh) != FALSE;
}

uint64_t entityModelKey(Entity e) noexcept {
    return vh::invoke<uint64_t>(0x6DEF2C9A2589560Cull, e);
}

bool getHeldWeaponGuid(Ped ped, uint32_t outGuid[4]) noexcept {
    std::memset(outGuid, 0, 16);
    if (!WEAPON::raw_0xA71ADD9A96D61DDE(ped, reinterpret_cast<Any>(outGuid), 0, FALSE)) {
        return false;
    }
    return (outGuid[0] | outGuid[1] | outGuid[2] | outGuid[3]) != 0u;
}

bool setWeaponClipByGuid(Ped ped, const uint32_t guid[4], int clip) noexcept {
    uint32_t copy[4];
    std::memcpy(copy, guid, 16);
    return WEAPON::raw_0x29A34B68232D56CB(ped, reinterpret_cast<Any>(copy), clip) != FALSE;
}

bool isLookInverted() noexcept {
    return vh::invoke<BOOL>(0xED7FFEF28849EDACull) != FALSE;
}

int getTimecycleModifierIndex() noexcept {
    return vh::invoke<int>(0x6C1D4C2C58FAC6BDull);
}

double sampleInterval(const Around& a) noexcept {
    if (a.kind == vh::kWorldObjects || a.distSq <= kCloseRadius * kCloseRadius) return kSampleClose;
    if (a.distSq <= kMidRadius * kMidRadius) return kSampleMid;
    return kSampleFar;
}

bool samePoseTransform(const Live& live, const Vector3& pos, const Vector3& rot) noexcept {
    if (!live.hasApplied) return false;
    if (distSq3(live.lastPos, pos) > kStillMove * kStillMove) return false;
    return std::fabs(angleDelta(live.lastRot.x, rot.x)) <= kStillTurn &&
           std::fabs(angleDelta(live.lastRot.y, rot.y)) <= kStillTurn &&
           std::fabs(angleDelta(live.lastRot.z, rot.z)) <= kStillTurn;
}

bool isStill(const State& s) noexcept {
    return std::hypot(s.vel.x, s.vel.y, s.vel.z) < 0.05f;
}

double oldestTime() noexcept {
    const auto* tr = g_timeline.track(g_player);
    const double raw = (tr == nullptr || tr->empty()) ? g_clock : tr->front().t;
    return std::max(raw, g_clock - g_cfg.horizonS);
}

double clampHorizon(double h) noexcept {
    return std::clamp(h, kMinHorizonS, kMaxHorizonS);
}

double clampSpeed(double s) noexcept {
    return std::clamp(s, kMinSpeedMult, kMaxSpeedMult);
}

void trimToHorizon() {
    const double cutoff = g_clock - g_cfg.horizonS;
    if (g_cfg.horizonS < kHistorySeconds) {
        g_timeline.trim(cutoff + kHistorySeconds);
    }
    while (!g_shots.empty() && g_shots.front().t < cutoff - 0.5) g_shots.pop_front();
    while (!g_loadout.empty() && g_loadout.front().t < cutoff - 1.0) g_loadout.pop_front();
    while (!g_moments.empty() && g_moments.front().t < cutoff - 1.0) g_moments.pop_front();
    while (!g_bullets.empty() && g_bullets.front().tEnd < cutoff - 0.5) g_bullets.pop_front();
}

// ---- IPC event emission & command queue ----

void emitReady() noexcept {
    char buf[384];
    if (formatReadyJson(g_ready, buf, sizeof(buf)) > 0) {
        vh::eventEmit(kEventReady, buf);
    }
}

void emitState(bool force) noexcept {
    const double t = nowSeconds();
    const bool rew = g_rewinding.load(std::memory_order_acquire);
    if (!force && rew == g_lastEmittedRewinding && t - g_lastStateEmit < kStateEmitInterval) {
        return;
    }
    g_lastStateEmit = t;
    g_lastEmittedRewinding = rew;

    StateTelemetry st{};
    st.rewinding = rew;
    st.active = static_cast<int>(g_active.size());
    st.tracks = static_cast<int>(g_timeline.tracks().size());
    const double old = oldestTime();
    st.spanS = std::max(0.0, g_clock - old);
    st.cursorAgeS = rew ? std::max(0.0, g_clock - g_cursor) : 0.0;
    st.speed = g_cfg.speedMult;
    st.reborn = static_cast<int>(std::count_if(g_reborn.begin(), g_reborn.end(),
                                              [](const Reborn& r) { return !r.over && r.car.valid(); }));
    st.ghosts = static_cast<int>(g_ghosts.size());
    st.explosions = static_cast<int>(g_putOut.size());
    st.particles = g_smoke ? particles::stats().points : 0;
    st.audioS = g_audio ? audio::stats().secondsRecorded : 0.0;
    st.err = g_lastErr;

    char buf[512];
    if (formatStateJson(st, buf, sizeof(buf)) > 0) {
        vh::eventEmit(kEventState, buf);
    }
}

void onEventCmd(const char*, const char* json, void*) {
    if (json == nullptr) return;
    Cmd cmd{};
    if (!parseCmdJson(json, kMaxJsonInput, cmd) || cmd.kind == CmdKind::None) return;
    mem::CritGuard lock(g_cmdLock);
    if (g_cmdQueue.size() < kMaxCmdQueue) {
        g_cmdQueue.push_back(cmd);
    }
}

void onEventPing(const char*, const char*, void*) {
    Cmd cmd{};
    cmd.kind = CmdKind::Ping;
    mem::CritGuard lock(g_cmdLock);
    if (g_cmdQueue.size() < kMaxCmdQueue) {
        g_cmdQueue.push_back(cmd);
    }
}

void subscribeIpc() noexcept {
    if (g_subCmd == 0) {
        g_subCmd = vh::eventSubscribe(g_module, kEventCmd, &onEventCmd, nullptr);
    }
    if (g_subPing == 0) {
        g_subPing = vh::eventSubscribe(g_module, kEventPing, &onEventPing, nullptr);
    }
}

void unsubscribeIpc() noexcept {
    if (g_subCmd != 0) {
        vh::eventUnsubscribe(g_subCmd);
        g_subCmd = 0;
    }
    if (g_subPing != 0) {
        vh::eventUnsubscribe(g_subPing);
        g_subPing = 0;
    }
}

// ---- Loadout & world recording ----

void recordLoadout() {
    if (!g_loadout.empty() && g_clock - g_loadout.back().t < kSampleClose) return;
    Loadout lo;
    lo.t = g_clock;
    lo.weapon = vh::invoke<Hash>(0xA8FED2547BDA3A0Full, g_player);  // _GET_PED_CURRENT_HELD_WEAPON
    if (lo.weapon != 0) {
        lo.ammoType = WEAPON::GET_PED_AMMO_TYPE_FROM_WEAPON(g_player, lo.weapon);
        if (lo.ammoType != 0 &&
            std::find(g_seenAmmoTypes.begin(), g_seenAmmoTypes.end(), lo.ammoType) == g_seenAmmoTypes.end() &&
            g_seenAmmoTypes.size() < 24) {
            g_seenAmmoTypes.push_back(lo.ammoType);
        }
        lo.hasGuid = getHeldWeaponGuid(g_player, lo.guid);
        int clip = 0;
        if (lo.hasGuid &&
            WEAPON::raw_0x767F0AE99870FF7A(g_player, reinterpret_cast<Any>(&clip),
                                           reinterpret_cast<Any>(lo.guid))) {
            lo.clip = clip;
        }
    }
    lo.ammos.reserve(g_seenAmmoTypes.size());
    for (const Hash at : g_seenAmmoTypes) {
        lo.ammos.push_back({at, WEAPON::GET_PED_AMMO_BY_TYPE(g_player, at)});
    }
    g_loadout.push_back(std::move(lo));
    while (!g_loadout.empty() && g_loadout.front().t < g_clock - g_cfg.horizonS - 1.0) {
        g_loadout.pop_front();
    }
}

void applyLoadout(double cursor) {
    if (g_loadout.empty()) return;
    cursor = std::min(cursor, g_comboAt - 0.05);
    const auto next = std::upper_bound(g_loadout.begin(), g_loadout.end(), cursor,
                                       [](double t, const Loadout& l) { return t < l.t; });
    const Loadout& then = next == g_loadout.begin() ? g_loadout.front() : *(next - 1);
    for (const AmmoCount& a : then.ammos) {
        if (a.type == 0) continue;
        if (WEAPON::GET_PED_AMMO_BY_TYPE(g_player, a.type) != a.total) {
            WEAPON::SET_PED_AMMO_BY_TYPE(g_player, a.type, a.total, 0);
        }
    }
    Hash held = vh::invoke<Hash>(0xA8FED2547BDA3A0Full, g_player);
    if (then.weapon != 0 && then.weapon != held && WEAPON::HAS_PED_GOT_WEAPON(g_player, then.weapon, 0, FALSE)) {
        WEAPON::SET_CURRENT_PED_WEAPON(g_player, then.weapon, TRUE, 0, FALSE, FALSE, 0);
        held = then.weapon;
    } else if (then.weapon == 0 && held != 0) {
        WEAPON::_HIDE_PED_WEAPONS(g_player, 2, TRUE);
    }
    if (then.clip >= 0 && then.hasGuid && then.weapon != 0 && then.weapon == held) {
        int curClip = -1;
        uint32_t guidCopy[4];
        std::memcpy(guidCopy, then.guid, 16);
        if (WEAPON::raw_0x767F0AE99870FF7A(g_player, reinterpret_cast<Any>(&curClip),
                                           reinterpret_cast<Any>(guidCopy)) &&
            curClip != then.clip) {
            setWeaponClipByGuid(g_player, then.guid, then.clip);
        }
    }
}

void readDamage(Entity e, State& s) {
    s.engine = VEHICLE::GET_VEHICLE_ENGINE_HEALTH(e);
    s.body = VEHICLE::GET_VEHICLE_BODY_HEALTH(e);
    s.tank = VEHICLE::GET_VEHICLE_PETROL_TANK_HEALTH(e);
    s.fuel = world::fuel(e);
    s.dirt = VEHICLE::GET_VEHICLE_DIRT_LEVEL(e);
    s.brokenParts = static_cast<uint16_t>(std::max(0, VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS(e)));
    s.loosenParts = VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS(e);
    for (int i = 0; i < kSwitches; ++i) s.switches[i] = kSwitchDefs[i].read(e);
    s.tyres = s.doors = s.windows = 0;
    for (int i = 0; i < kTyres; ++i) {
        s.tyres |= static_cast<uint16_t>((VEHICLE::IS_VEHICLE_TYRE_BURST(e, i, FALSE) ? 1u : 0u) << i);
    }
    for (int i = 0; i < kDoors; ++i) {
        s.doors |= static_cast<uint16_t>((VEHICLE::_IS_VEHICLE_DOOR_BROKEN(e, i) ? 1u : 0u) << i);
    }
    for (int i = 0; i < kWindows; ++i) {
        s.windows |= static_cast<uint16_t>((VEHICLE::IS_VEHICLE_WINDOW_INTACT(e, i) ? 0u : 1u) << i);
    }
}

uint16_t readObjectBroken(Entity e) {
    const int n = world::objectBrokenCount(e);
    const int base = n >= 0 ? n : (OBJECT::HAS_OBJECT_BEEN_BROKEN(e, FALSE) != FALSE ? 1 : 0);
    return static_cast<uint16_t>(base + (ENTITY::IS_ENTITY_VISIBLE(e) == FALSE ? 1 : 0));
}

void mendObject(Entity e) {
    OBJECT::FIX_OBJECT_FRAGMENT(e);
    world::resetObjectSkeleton(e);
    if (ENTITY::IS_ENTITY_VISIBLE(e)) return;
    world::showBroken(e);
    ENTITY::SET_ENTITY_COLLISION(e, TRUE, FALSE, FALSE);
}

State readEntityState(Entity e, int kind, float dSq, bool asKnown = false,
                      const Vector3* knownPos = nullptr) {
    const bool isVehicle = (kind == vh::kWorldVehicles);
    const State* before = g_timeline.last(e);
    State s;
    s.t = g_clock;
    s.isVehicle = isVehicle;
    s.pos = knownPos != nullptr ? *knownPos : ENTITY::GET_ENTITY_COORDS(e, TRUE);
    s.rot = ENTITY::GET_ENTITY_ROTATION(e, 2);
    s.dead = ENTITY::IS_ENTITY_DEAD(e) != FALSE;

    if (asKnown && before != nullptr && kind != vh::kWorldObjects && !before->down && !before->since &&
        before->dead == s.dead && g_clock - before->t <= kGone && dSq > kPoseRadius * kPoseRadius) {
        State same = *before;
        same.t = s.t;
        same.pos = s.pos;
        same.rot = s.rot;
        return same;
    }

    s.health = ENTITY::GET_ENTITY_HEALTH(e);
    s.isObject = (kind == vh::kWorldObjects);
    if (s.isObject) {
        s.brokenParts = readObjectBroken(e);
        s.groups = world::objectGroups(e);
        if (g_bones && dSq <= kPoseRadius * kPoseRadius) s.pose = poses::read(e);
        return s;
    }

    if (g_bones && dSq <= kPoseRadius * kPoseRadius) s.pose = poses::read(e);

    if (isVehicle) {
        if (const float* spd = world::railSpeed(e)) {
            s.rails = true;
            s.railSpeed = *spd;
        }
        for (int i = 0; i < kDoors; ++i) s.door[i] = VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO(e, i);
        if (dSq <= kMidRadius * kMidRadius) {
            s.wheelCount = static_cast<uint8_t>(world::readWheels(e, s.wheels, 8));
        }
        const float body = VEHICLE::GET_VEHICLE_BODY_HEALTH(e);
        const uint16_t broken = static_cast<uint16_t>(std::max(0, VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS(e)));
        const float loosen = VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS(e);
        const bool sameDmg = before != nullptr && before->body == body && before->brokenParts == broken &&
                             std::fabs(before->loosenParts - loosen) < 0.01f && before->dead == s.dead &&
                             (asKnown || std::floor(before->t / kDamageSeconds) == std::floor(s.t / kDamageSeconds));
        if (sameDmg) {
            s.engine = before->engine;
            s.body = before->body;
            s.tank = before->tank;
            s.dirt = before->dirt;
            s.fuel = before->fuel;
            s.brokenParts = before->brokenParts;
            s.loosenParts = before->loosenParts;
            s.tyres = before->tyres;
            s.doors = before->doors;
            s.windows = before->windows;
            const bool refreshSwitches = asKnown && (g_clock - before->t >= kDamageSeconds);
            for (int i = 0; i < kSwitches; ++i) {
                s.switches[i] = refreshSwitches ? kSwitchDefs[i].read(e) : before->switches[i];
            }
        } else {
            readDamage(e, s);
        }
        if (!s.dead && !s.rails) {
            s.vehDoing = tasks::readVehicle(e, before != nullptr ? &before->vehDoing : nullptr,
                                            dSq <= kMidRadius * kMidRadius);
        }
        return s;
    }

    s.bird = ENTITY::_GET_IS_BIRD(e) != FALSE;
    s.flying = s.bird && !s.dead && ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND(e, FALSE) > 0.7f;
    if (e != g_player && !s.dead) {
        s.doing = tasks::read(e, before != nullptr ? &before->doing : nullptr, dSq <= kMidRadius * kMidRadius);
        s.cross = dSq <= kMidRadius * kMidRadius && PED::_GET_IS_PED_IN_DISPUTE_WITH_PED(e, g_player) != FALSE;
        s.jacked = PED::IS_PED_BEING_JACKED(e) != FALSE ||
                   (before != nullptr && before->jacked && s.doing.slot >= 0 && s.doing.slot < 3 &&
                    tasks::same(before->doing, s.doing));
    }
    if (e == g_player) {
        s.parachute = static_cast<int8_t>(PED::GET_PED_PARACHUTE_STATE(e));
        s.freeFall = PED::IS_PED_IN_PARACHUTE_FREE_FALL(e) != FALSE;
    }
    if (g_falls.last(e) != nullptr) {
        s.down = true;
        s.lying = s.pos;
    } else if (!s.flying && !s.freeFall && s.parachute < 0 && (s.down = (PED::IS_PED_RAGDOLL(e) != FALSE))) {
        s.lying = s.pos;
        const float lift = std::clamp(kStanding - ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND(e, FALSE), 0.0f, kStanding);
        standUp(s, before != nullptr ? before->rot.z : s.rot.z, lift);
    }

    const Vehicle veh = PED::GET_VEHICLE_PED_IS_USING(e, FALSE);
    if (!seated(e, veh)) return s;
    if (before != nullptr && before->vehicle == veh && VEHICLE::GET_PED_IN_VEHICLE_SEAT(veh, before->seat) == e) {
        s.vehicle = veh;
        s.seat = before->seat;
        return s;
    }
    for (int seat = -1; seat < 8; ++seat) {
        if (VEHICLE::GET_PED_IN_VEHICLE_SEAT(veh, seat) != e) continue;
        s.vehicle = veh;
        s.seat = seat;
        break;
    }
    return s;
}

void lookAround(const Vector3& here) {
    static world::Near nearBuf[1024];
    static Entity fallbackBuf[1024];
    g_around.clear();
    const float radiusSq = kRadius * kRadius;
    for (const auto& [e, track] : g_timeline.tracks()) {
        if (track.empty() || !track.back().isObject || track.back().isProjectile) continue;
        const float d2 = distSq3(track.back().pos, here);
        if (d2 <= radiusSq) g_around.push_back({e, vh::kWorldObjects, d2});
    }
    for (const int kind : {vh::kWorldVehicles, vh::kWorldPeds}) {
        int count = world::around(kind, here, kRadius, nearBuf, 1024);
        if (count >= 0) {
            for (int i = 0; i < count; ++i) {
                const Entity e = nearBuf[i].e;
                if (e == g_player) continue;
                if (kind == vh::kWorldVehicles && ENTITY::IS_ENTITY_ATTACHED(e) && world::railSpeed(e) == nullptr) {
                    g_hung.insert(e);
                    continue;
                }
                g_around.push_back({e, kind, nearBuf[i].distSq});
            }
        } else {
            count = std::min(vh::worldGetAll(kind, fallbackBuf, 1024), 1024);
            for (int i = 0; i < count; ++i) {
                const Entity e = fallbackBuf[i];
                if (e == g_player) continue;
                const float d2 = distSq3(ENTITY::GET_ENTITY_COORDS(e, TRUE), here);
                if (d2 > radiusSq) continue;
                if (kind == vh::kWorldVehicles && ENTITY::IS_ENTITY_ATTACHED(e) && world::railSpeed(e) == nullptr) {
                    g_hung.insert(e);
                    continue;
                }
                g_around.push_back({e, kind, d2});
            }
        }
    }
    std::sort(g_around.begin(), g_around.end(),
              [](const Around& a, const Around& b) { return a.distSq < b.distSq; });
}

void lookForObjects(const Vector3& here) {
    static world::Moved movedBuf[128];
    const double before = g_objLooked;
    g_objLooked = g_clock;
    const int count = world::movedObjects(here, kObjectRadius, g_clock, movedBuf, 128);
    for (int i = 0; i < count; ++i) {
        const world::Moved& m = movedBuf[i];
        if (m.isFragment && (m.ownerRef & world::kNoRef) != world::kNoRef && !m.owner.valid()) {
            const bool seen = std::any_of(g_brokenRefs.begin(), g_brokenRefs.end(),
                                          [&](const BrokenRef& b) { return b.ref == m.ownerRef; });
            if (!seen && g_brokenRefs.size() < 128) g_brokenRefs.push_back({m.ownerRef, g_clock, false});
        }
        const Entity e = m.e;
        const float d2 = distSq3(m.before, here);
        if (const State* last = g_timeline.last(e)) {
            if (last->isProjectile || g_clock - last->t < kSampleClose) continue;
            const auto* tr = g_timeline.track(e);
            if (tr != nullptr && before > last->t && atRest(*tr)) {
                State still = *last;
                still.t = before;
                g_timeline.add(e, still);
            }
            g_timeline.add(e, readEntityState(e, vh::kWorldObjects, d2));
            continue;
        }
        State s = readEntityState(e, vh::kWorldObjects, d2);
        State still = s;
        still.t = (before >= 0.0 && before < g_clock) ? std::max(before, g_clock - 0.5) : g_clock - 0.01;
        still.pos = m.before;
        still.rot = m.beforeRot;
        still.pose = nullptr;
        still.since = true;
        still.brokenParts = m.broken;
        still.groups = m.groups;
        still.isFragment = m.isFragment;
        still.owner = m.owner;
        if (m.mount.on.valid()) {
            still.mount = m.mount;
        } else if (m.isFragment) {
            still.t = std::min(m.born >= 0.0 ? m.born : g_clock, s.t - 0.01);
            still.born = true;
        } else if (m.born >= 0.0 && g_clock - m.born <= kGone) {
            still.t = std::min(m.born, s.t - 0.01);
            still.born = true;
        }
        g_timeline.add(e, still);
        g_timeline.add(e, s);
        g_around.insert(g_around.begin(), {e, vh::kWorldObjects, d2});
    }
    g_brokenRefs.erase(
        std::remove_if(g_brokenRefs.begin(), g_brokenRefs.end(),
                       [](const BrokenRef& b) { return b.t < g_clock - g_cfg.horizonS - 1.0; }),
        g_brokenRefs.end());
}

void recordProjectiles(const Vector3& here) {
    static Entity projBuf[512];
    const int count = world::projectiles(here, kRadius, projBuf, 512);
    for (int i = 0; i < count; ++i) {
        const Entity e = projBuf[i];
        if (!ENTITY::DOES_ENTITY_EXIST(e)) continue;
        const State* before = g_timeline.last(e);
        if (vh::invoke<BOOL>(0x12D3576537BEEAC2ull, e) != FALSE) {  // IS_ENTITY_ATTACHED_TO_ANY_PED
            g_heldProjs.insert(e);
            const auto* tr = g_timeline.track(e);
            if (before != nullptr && before->isProjectile && tr != nullptr && !tr->empty() &&
                g_clock - tr->front().t < 0.15) {
                g_timeline.forget(e);
            }
            continue;
        }
        if (before == nullptr || !before->isProjectile) {
            if (ENTITY::IS_ENTITY_ATTACHED(e) && g_heldProjs.count(e) == 0) continue;
            g_timeline.forget(e);
            before = nullptr;
        }
        State s = readEntityState(e, vh::kWorldObjects, kPoseRadius * kPoseRadius + 1.0f);
        s.isProjectile = true;
        s.modelKey = (before != nullptr && before->modelKey != 0) ? before->modelKey : entityModelKey(e);
        g_timeline.add(e, std::move(s));
    }
}

void recordBullets(const Vector3& here) {
    static world::BulletSeg segBuf[64];
    const int count = world::bullets(here, 120.0f, segBuf, 64);
    for (int i = 0; i < count; ++i) {
        const world::BulletSeg& seg = segBuf[i];
        bool merged = false;
        for (auto it = g_bullets.rbegin(); it != g_bullets.rend(); ++it) {
            if (g_clock - it->tEnd > 0.15) break;
            if (it->key == seg.key && distance(it->end, seg.start) < 35.0f) {
                it->end = seg.end;
                it->tEnd = g_clock;
                merged = true;
                break;
            }
        }
        if (!merged) g_bullets.push_back({seg.key, g_clock, g_clock, seg.start, seg.end, false});
    }
    while (g_bullets.size() > 512 ||
           (!g_bullets.empty() && g_bullets.front().tEnd < g_clock - g_cfg.horizonS - 0.5)) {
        g_bullets.pop_front();
    }
}

Shot screenNow() noexcept {
    return {g_clock, CAM::GET_FINAL_RENDERED_CAM_COORD(), CAM::GET_FINAL_RENDERED_CAM_ROT(2),
            CAM::GET_FINAL_RENDERED_CAM_FOV()};
}

uint64_t driverModelOf(const Entity& car) {
    const Ped drv = VEHICLE::GET_PED_IN_VEHICLE_SEAT(car, -1);
    if (!drv.valid() || drv == g_player) return 0;
    const uint64_t model = entityModelKey(drv);
    if (model != 0 && std::find(g_driverModels.begin(), g_driverModels.end(), model) == g_driverModels.end()) {
        if (g_driverModels.size() >= 12) g_driverModels.erase(g_driverModels.begin());
        g_driverModels.push_back(model);
    }
    return model;
}

constexpr double kSlowStageMs = 50.0;
constexpr double kSlowRecordMs = 100.0;
constexpr double kSlowLogCooldownS = 2.0;

void logSlowStage(const char* name, double ms, double& lastLog, double now, double thresh = kSlowStageMs) noexcept {
    if (ms > thresh && now - lastLog >= kSlowLogCooldownS) {
        lastLog = now;
        mem::logf("Rewind: slow record stage %s=%.1fms", name, ms);
    }
}

void rememberLooks() {
    static double lastPartsLog = -10.0;
    int readCount = 0;
    for (const Around& a : g_around) {
        if (a.distSq > kRoadRadius * kRoadRadius || readCount == 3) break;
        if (a.kind != vh::kWorldVehicles) continue;
        const State* last = g_timeline.last(a.e);
        const auto known = g_looks.find(a.e);
        if (last == nullptr ||
            (known != g_looks.end() &&
             (known->second.driver != 0 || last->switches[0] == 0 || g_clock - known->second.looked < 0.5)) ||
            !ENTITY::DOES_ENTITY_EXIST(a.e)) {
            continue;
        }
        if (known != g_looks.end()) {
            known->second.driver = driverModelOf(a.e);
            known->second.looked = g_clock;
        } else {
            const uint64_t model = entityModelKey(a.e);
            const uint64_t driver = driverModelOf(a.e);
            const double pt0 = nowSeconds();
            std::vector<uint32_t> parts = world::partsOf(a.e);
            const double pt1 = nowSeconds();
            const double partsMs = (pt1 - pt0) * 1000.0;
            if (partsMs > kSlowStageMs && pt1 - lastPartsLog >= kSlowLogCooldownS) {
                lastPartsLog = pt1;
                mem::logf("Rewind: slow partsOf=%.1fms", partsMs);
            }
            g_looks[a.e] = {model, driver, std::move(parts), g_clock};
            VEHICLE::SET_VEHICLE_WHEELS_CAN_BREAK(a.e, FALSE);
        }
        ++readCount;
    }
}

void clearAllHistory() {
    g_timeline.clear();
    g_shots.clear();
    g_brokenRefs.clear();
    g_loadout.clear();
    g_bullets.clear();
    g_moments.clear();
    g_effects.clear();
    g_around.clear();
    g_hung.clear();
    g_heldProjs.clear();
    g_looks.clear();
    g_objLooked = -1.0;
    g_recLooked = -1.0;
    g_closeTurn = 0;
    g_farTurn = 0;
    if (g_smoke) particles::clear();
    if (g_audio) audio::clear();
    if (g_stats) stats::clear();
    if (g_blasts) explosions::clear();
    police::forget();
    clothes::forget();
}

void record() {
    struct StageStat {
        const char* name;
        double sum = 0.0;
        double max = 0.0;
        int count = 0;
    };
    static StageStat stageStats[14] = {
        {"state"},   {"fx"},      {"loadout"}, {"stats"}, {"proj"},
        {"bullets"}, {"around"},  {"moments"}, {"objects"},
        {"pass0"},   {"pass1"},   {"pass2"},   {"looks"}, {"total"},
    };
    static double lastSummary = -1.0;
    static double lastSlowLog[14] = {
        -10.0, -10.0, -10.0, -10.0, -10.0, -10.0, -10.0,
        -10.0, -10.0, -10.0, -10.0, -10.0, -10.0, -10.0,
    };
    auto addStage = [&](int idx, double ms, double now, double thresh = kSlowStageMs) noexcept {
        stageStats[idx].sum += ms;
        if (ms > stageStats[idx].max) stageStats[idx].max = ms;
        ++stageStats[idx].count;
        logSlowStage(stageStats[idx].name, ms, lastSlowLog[idx], now, thresh);
    };
    const double start = nowSeconds();
    if (lastSummary < 0.0) lastSummary = start;
    const State me = readEntityState(g_player, vh::kWorldPeds, 0.0f);
    const State* before = g_timeline.last(g_player);
    if (before != nullptr && distance(before->pos, me.pos) > 100.0f) {
        clearAllHistory();
    }
    if (g_timeline.last(g_player) == nullptr) g_began = g_clock;
    g_timeline.add(g_player, me);
    if (me.vehicle.valid() && ENTITY::DOES_ENTITY_EXIST(me.vehicle)) {
        g_timeline.add(me.vehicle, readEntityState(me.vehicle, vh::kWorldVehicles, 0.0f));
    }
    const double tState = nowSeconds();
    addStage(0, (tState - start) * 1000.0, tState);

    while (!g_shots.empty() &&
           (g_shots.back().t >= g_clock || g_shots.front().t < g_clock - g_cfg.horizonS - 0.5)) {
        if (g_shots.back().t >= g_clock) g_shots.pop_back();
        else g_shots.pop_front();
    }
    g_shots.push_back(screenNow());

    uint32_t fxBuf[32];
    for (int i = world::screenEffects(fxBuf, 32); i-- > 0;) see(g_effects, fxBuf[i], g_clock);
    if (getTimecycleModifierIndex() >= 0) see(g_effects, kTintFx, g_clock);
    g_effects.erase(
        std::remove_if(g_effects.begin(), g_effects.end(),
                       [&](const Seen& e) { return e.to < g_clock - g_cfg.horizonS - 0.5; }),
        g_effects.end());
    const double tFx = nowSeconds();
    addStage(1, (tFx - tState) * 1000.0, tFx);

    recordLoadout();
    const double tLoadout = nowSeconds();
    addStage(2, (tLoadout - tFx) * 1000.0, tLoadout);

    if (g_stats) stats::recordWorld(g_clock);
    const double tStats = nowSeconds();
    addStage(3, (tStats - tLoadout) * 1000.0, tStats);

    recordProjectiles(me.pos);
    const double tProj = nowSeconds();
    addStage(4, (tProj - tStats) * 1000.0, tProj);

    recordBullets(me.pos);
    const double tBullets = nowSeconds();
    addStage(5, (tBullets - tProj) * 1000.0, tBullets);

    if (g_recLooked > g_clock || g_clock - g_recLooked >= kListSeconds || g_around.empty()) {
        g_recLooked = g_clock;
        lookAround(me.pos);
        g_timeline.trim(g_clock);
        trimToHorizon();
        for (auto it = g_looks.begin(); it != g_looks.end();) {
            it = g_timeline.last(it->first) != nullptr ? std::next(it) : g_looks.erase(it);
        }
        for (auto it = g_heldProjs.begin(); it != g_heldProjs.end();) {
            it = ENTITY::DOES_ENTITY_EXIST(*it) ? std::next(it) : g_heldProjs.erase(it);
        }
    }
    const double tAround = nowSeconds();
    addStage(6, (tAround - tBullets) * 1000.0, tAround);

    if (g_moments.empty() || g_clock - g_moments.back().t >= kPoliceSeconds) {
        g_moments.push_back({g_clock,
                             CLOCK::GET_CLOCK_HOURS(),
                             CLOCK::GET_CLOCK_MINUTES(),
                             CLOCK::GET_CLOCK_SECONDS(),
                             g_policeOk ? police::read(g_player) : nullptr,
                             g_clothesOk ? clothes::read(g_player, g_clock) : nullptr});
        while (!g_moments.empty() && g_moments.front().t < g_clock - g_cfg.horizonS - 1.0) {
            g_moments.pop_front();
        }
    }
    const double tMoments = nowSeconds();
    addStage(7, (tMoments - tAround) * 1000.0, tMoments);

    lookForObjects(me.pos);
    const double tObjects = nowSeconds();
    addStage(8, (tObjects - tMoments) * 1000.0, tObjects);

    // Pass 0: tracked objects (dedicated 1 ms budget).
    const double objStart = nowSeconds();
    for (const Around& a : g_around) {
        if (a.kind != vh::kWorldObjects) continue;
        if ((nowSeconds() - objStart) * 1000.0 >= kBudgetMs) break;
        const auto* tr = g_timeline.track(a.e);
        if (tr != nullptr && !tr->empty() && tr->back().isProjectile) continue;
        if (tr != nullptr && !tr->empty() &&
            g_clock - tr->back().t < (atRest(*tr) ? kSampleRest : kSampleClose)) {
            continue;
        }
        if (!ENTITY::DOES_ENTITY_EXIST(a.e)) continue;
        g_timeline.add(a.e, readEntityState(a.e, a.kind, a.distSq));
    }
    const double tPass0 = nowSeconds();
    addStage(9, (tPass0 - tObjects) * 1000.0, tPass0);

    // Pass 1: close entities (<= 45 m) at 20 Hz, round-robin so g_around[0] never starves nearby cars when dt >= 50 ms.
    const double closeStart = nowSeconds();
    const float closeSq = kCloseRadius * kCloseRadius;
    size_t closeEnd = 0;
    while (closeEnd < g_around.size() && g_around[closeEnd].distSq <= closeSq) {
        ++closeEnd;
    }
    for (size_t i = 0; i < closeEnd && (nowSeconds() - closeStart) * 1000.0 < kBudgetMs; ++i) {
        const Around& a = g_around[g_closeTurn++ % closeEnd];
        if (a.kind == vh::kWorldObjects) continue;
        const State* last = g_timeline.last(a.e);
        if ((last != nullptr && g_clock - last->t < kSampleClose) || !ENTITY::DOES_ENTITY_EXIST(a.e)) {
            continue;
        }
        g_timeline.add(a.e, readEntityState(a.e, a.kind, a.distSq));
    }
    const double tPass1 = nowSeconds();
    addStage(10, (tPass1 - tPass0) * 1000.0, tPass1);

    // Pass 2: round-robin medium & distant entities (at least 1 ms budget).
    const size_t rest = g_around.size() > closeEnd ? g_around.size() - closeEnd : 0;
    const double farMs = std::max(kBudgetMs - (nowSeconds() - closeStart) * 1000.0, kFarBudgetMs);
    const double farStart = nowSeconds();
    for (size_t i = 0; i < rest && (nowSeconds() - farStart) * 1000.0 < farMs; ++i) {
        const Around& a = g_around[closeEnd + (g_farTurn++ % rest)];
        if (a.kind == vh::kWorldObjects) continue;
        const State* last = g_timeline.last(a.e);
        if ((last != nullptr && g_clock - last->t < sampleInterval(a)) || !ENTITY::DOES_ENTITY_EXIST(a.e)) {
            continue;
        }
        g_timeline.add(a.e, readEntityState(a.e, a.kind, a.distSq));
    }
    const double tPass2 = nowSeconds();
    addStage(11, (tPass2 - tPass1) * 1000.0, tPass2);

    rememberLooks();
    const double tEnd = nowSeconds();
    const double looksMs = (tEnd - tPass2) * 1000.0;
    stageStats[12].sum += looksMs;
    if (looksMs > stageStats[12].max) stageStats[12].max = looksMs;
    ++stageStats[12].count;
    if (looksMs > kSlowStageMs && tEnd - lastSlowLog[12] >= kSlowLogCooldownS) {
        lastSlowLog[12] = tEnd;
        mem::logf("Rewind: slow rememberLooks=%.1fms", looksMs);
    }
    const double ms = (tEnd - start) * 1000.0;
    addStage(13, ms, tEnd, kSlowRecordMs);
    if (tEnd - lastSummary >= 10.0) {
        auto avg = [](const StageStat& st) noexcept -> double {
            return st.count > 0 ? st.sum / static_cast<double>(st.count) : 0.0;
        };
        mem::logf(
            "Rewind: rec10s n=%d state=%.1f/%.1f fx=%.1f/%.1f loadout=%.1f/%.1f stats=%.1f/%.1f "
            "proj=%.1f/%.1f bullets=%.1f/%.1f around=%.1f/%.1f moments=%.1f/%.1f objects=%.1f/%.1f "
            "pass0=%.1f/%.1f pass1=%.1f/%.1f pass2=%.1f/%.1f looks=%.1f/%.1f total=%.1f/%.1f ms",
            stageStats[13].count,
            avg(stageStats[0]), stageStats[0].max, avg(stageStats[1]), stageStats[1].max,
            avg(stageStats[2]), stageStats[2].max, avg(stageStats[3]), stageStats[3].max,
            avg(stageStats[4]), stageStats[4].max, avg(stageStats[5]), stageStats[5].max,
            avg(stageStats[6]), stageStats[6].max, avg(stageStats[7]), stageStats[7].max,
            avg(stageStats[8]), stageStats[8].max, avg(stageStats[9]), stageStats[9].max,
            avg(stageStats[10]), stageStats[10].max, avg(stageStats[11]), stageStats[11].max,
            avg(stageStats[12]), stageStats[12].max, avg(stageStats[13]), stageStats[13].max);
        for (StageStat& st : stageStats) {
            st.sum = 0.0;
            st.max = 0.0;
            st.count = 0;
        }
        lastSummary = tEnd;
    }
    g_sampleMs = g_sampleMs * 0.95 + ms * 0.05;
    g_worstMs = std::max(g_worstMs, ms);
}

// ---- Rewind entity helpers ----

void freezeEntity(const Entity& e, Live& live, bool on) noexcept {
    if (live.frozen == on) return;
    ENTITY::FREEZE_ENTITY_POSITION(e, on ? TRUE : FALSE);
    live.frozen = on;
}

void setTransform(const Entity& e, const Vector3& pos, const Vector3& rot, Live& live, bool allowSkip) noexcept {
    if (allowSkip && live.frozen && samePoseTransform(live, pos, rot)) return;
    ENTITY::SET_ENTITY_COORDS_NO_OFFSET(e, pos, FALSE, FALSE, FALSE, 0.0f);
    ENTITY::SET_ENTITY_ROTATION(e, rot, 2, TRUE);
    live.lastPos = pos;
    live.lastRot = rot;
    live.hasApplied = true;
}

void setRailSpeed(const Entity& e, float speed) noexcept {
    if (float* v = world::railSpeed(e)) {
        v[0] = v[1] = v[3] = v[4] = speed;
    }
}

void applyTrain(const Entity& e, const State& s) noexcept {
    const float dt = MISC::GET_FRAME_TIME();
    if (dt <= 0.0f) return;
    const Vector3 here = ENTITY::GET_ENTITY_COORDS(e, TRUE);
    const Vector3 ahead = ENTITY::GET_ENTITY_FORWARD_VECTOR(e);
    const float along = (s.pos.x - here.x) * ahead.x + (s.pos.y - here.y) * ahead.y + (s.pos.z - here.z) * ahead.z;
    const float proj = (s.vel.x * ahead.x + s.vel.y * ahead.y + s.vel.z * ahead.z) * s.railSpeed;
    const float facing = proj < 0.0f ? -1.0f : 1.0f;
    setRailSpeed(e, std::clamp(along * facing / dt, -kRailLimit, kRailLimit));
}

int putDoors(Entity e, const State& s, const float* before) noexcept {
    int movedCount = 0;
    for (int i = 0; i < kDoors; ++i) {
        if (((s.doors >> i) & 1u) != 0u) continue;
        if (before != nullptr && before[i] < kDoorMoved && s.door[i] < kDoorMoved) continue;
        if (std::fabs(VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO(e, i) - s.door[i]) < kDoorMoved) continue;
        if (s.door[i] < kDoorMoved) {
            VEHICLE::SET_VEHICLE_DOOR_SHUT(e, i, TRUE);
        } else {
            vh::invoke<void>(0x457EB1302A80EF14ull, e, i, 0, s.door[i]);  // SET_VEHICLE_DOOR_CONTROL
        }
        ++movedCount;
    }
    return movedCount;
}

void applyVehicle(Entity e, const State& s, Live& live, const Timeline::Track& track) {
    const State current = live.damage;
    State dented = current;
    dented.body = live.dents;
    Repair repair = repairFor(s, current);
    const Repair all = repairFor(s, dented);
    if (all.whole && (current.dead || !harderBefore(track, s, live.dents))) {
        repair = all;
    } else if (repair.whole) {
        repair = {};
        repair.any = true;
        repair.fixTyres = static_cast<uint16_t>(current.tyres & ~s.tyres);
    }

    if (repair.any && (!repair.whole || live.fixTries++ < kTries)) {
        live.repaired = true;
        FIRE::STOP_ENTITY_FIRE(e, TRUE, TRUE);
        if (repair.whole) {
            VEHICLE::SET_VEHICLE_FIXED(e);
            g_whole.insert(e);
            if (world::hasDriveable(e)) VEHICLE::SET_VEHICLE_UNDRIVEABLE(e, FALSE);
            for (int i = 0; i < kTyres; ++i) {
                if (((repair.burstTyres >> i) & 1u) != 0u) VEHICLE::SET_VEHICLE_TYRE_BURST(e, i, FALSE, 1000.0f);
            }
            for (int i = 0; i < kDoors; ++i) {
                if (((repair.dropDoors >> i) & 1u) != 0u) VEHICLE::SET_VEHICLE_DOOR_BROKEN(e, i, TRUE);
            }
            for (int i = 0; i < kWindows; ++i) {
                if (((repair.dropWindows >> i) & 1u) != 0u) VEHICLE::REMOVE_VEHICLE_WINDOW(e, i);
            }
            VEHICLE::SET_VEHICLE_DIRT_LEVEL(e, s.dirt);
        }
        for (int i = 0; i < kTyres; ++i) {
            if (((repair.fixTyres >> i) & 1u) != 0u) VEHICLE::SET_VEHICLE_TYRE_FIXED(e, i);
        }
        ENTITY::SET_ENTITY_HEALTH(e, s.health, Entity{}, FALSE, FALSE);
        VEHICLE::SET_VEHICLE_ENGINE_HEALTH(e, s.engine);
        VEHICLE::SET_VEHICLE_BODY_HEALTH(e, s.body);
        VEHICLE::SET_VEHICLE_PETROL_TANK_HEALTH(e, s.tank);
        if (repair.whole && g_repairLogged < 24) {
            ++g_repairLogged;
            mem::logf(
                "Rewind: vehicle repaired, body %.2f->%.2f eng %.2f->%.2f tank %.2f->%.2f "
                "dead %d->%d broken %u->%u loose %.2f->%.2f tyres %x->%x doors %x->%x win %x->%x",
                current.body, s.body, current.engine, s.engine, current.tank, s.tank,
                current.dead ? 1 : 0, s.dead ? 1 : 0,
                static_cast<unsigned>(current.brokenParts), static_cast<unsigned>(s.brokenParts),
                current.loosenParts, s.loosenParts,
                static_cast<unsigned>(current.tyres), static_cast<unsigned>(s.tyres),
                static_cast<unsigned>(current.doors), static_cast<unsigned>(s.doors),
                static_cast<unsigned>(current.windows), static_cast<unsigned>(s.windows));
        }
        live.damage.dead = s.dead;
        live.damage.body = std::max(live.damage.body, s.body);
        live.damage.engine = std::max(live.damage.engine, s.engine);
        live.damage.tank = std::max(live.damage.tank, s.tank);
        live.damage.tyres &= s.tyres;
        if (repair.whole) {
            live.dents = s.body;
            live.damage.dirt = s.dirt;
            live.damage.doors = s.doors;
            live.damage.windows = s.windows;
            live.damage.brokenParts = s.brokenParts;
            live.damage.loosenParts = s.loosenParts;
        }
    }

    if (s.switches[kLightsSwitch] != 0 && !live.lit) {
        live.damage.switches[kLightsSwitch] = 0;
    }
    for (int i = 0; i < kSwitches; ++i) {
        if (live.damage.switches[i] == s.switches[i]) continue;
        if (i == 0 && s.switches[0] != 0) world::mendEngine(e, s.fuel);
        kSwitchDefs[i].write(e, s.switches[i]);
        live.lit |= (i == kLightsSwitch);
        live.damage.switches[i] = s.switches[i];
    }

    putDoors(e, s, live.damage.door);
    std::copy_n(s.door, kDoors, live.damage.door);
    if (s.rails) {
        applyTrain(e, s);
        return;
    }
    freezeEntity(e, live, true);
    if (s.wheelCount > 0) world::writeWheels(e, s.wheels, s.wheelCount, false);
    if (s.pose) poses::applyDirect(e, s.pose);
    setTransform(e, s.pos, s.rot, live, true);
}

void heal(Entity e, int health) noexcept {
    if (ENTITY::GET_ENTITY_HEALTH(e) < health) PED::CLEAR_PED_BLOOD_DAMAGE(e);
    ENTITY::SET_ENTITY_HEALTH(e, health, Entity{}, FALSE, FALSE);
}

void showView(double cursor, const Entity& seat, const Vector3& middle) {
    if (!g_cfg.cameraEnabled || g_shots.empty()) return;
    if (g_viewSince < 0.0) {
        if (seat == g_seatNow || !CAM::IS_GAMEPLAY_CAM_RENDERING()) return;
        g_viewFrom = screenNow();
        if (g_cam < 0 || !CAM::DOES_CAM_EXIST(g_cam)) {
            g_cam = CAM::CREATE_CAMERA_WITH_PARAMS(kScriptCamHash, g_viewFrom.pos, g_viewFrom.rot, g_viewFrom.fov, TRUE, 2);
        }
        if (!CAM::DOES_CAM_EXIST(g_cam)) return;
        CAM::SET_CAM_NEAR_CLIP(g_cam, kCamNearClip);
        CAM::SET_CAM_ACTIVE(g_cam, TRUE);
        CAM::RENDER_SCRIPT_CAMS(TRUE, FALSE, 0, TRUE, FALSE, 0);
        g_viewSince = g_camLast = nowSeconds();
        g_camRot = {g_viewFrom.rot.x, 0.0f, g_viewFrom.rot.z};
        g_camFirst = framing(g_viewFrom.pos, g_camRot, middle);
        g_camReach = 1.0f;
    }

    const double tNow = nowSeconds();
    const float f = static_cast<float>(std::min((tNow - g_viewSince) / kViewBlend, 1.0));
    const float k = f * f * (3.0f - 2.0f * f);
    const Shot then = shotAt(g_shots, cursor);
    Shot shot = mix(g_viewFrom, then, k);
    const float dt = static_cast<float>(std::clamp(tNow - g_camLast, 0.0, 0.1));
    g_camLast = tNow;

    vh::PadState pad{};
    vh::getPadState(&pad);
    const float rx = static_cast<float>(pad.thumbRX) / 32767.0f;
    const float ry = static_cast<float>(pad.thumbRY) / 32767.0f;
    const float push = std::min(std::sqrt(rx * rx + ry * ry), 1.0f);
    if (push > kStickRest) {
        const float rate = (push - kStickRest) / (1.0f - kStickRest) * dt / push;
        g_camRot.z -= rx * rate * kLookAround;
        g_camRot.x = std::clamp(g_camRot.x + (isLookInverted() ? -ry : ry) * rate * kLookUp, -1.2f, 0.9f);
    }

    const Vector3 its = framing(then.pos, then.rot, middle);
    const Vector3 framed{g_camFirst.x + (its.x - g_camFirst.x) * k,
                         g_camFirst.y + (its.y - g_camFirst.y) * k,
                         g_camFirst.z + (its.z - g_camFirst.z) * k};
    shot.rot = g_camRot;
    shot.pos = cameraFor(framed, g_camRot, middle);

    float open = 1.0f;
    const int probe = SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE(
        middle, shot.pos, 1, seat.valid() ? seat : g_player, 7);
    alignas(16) uint8_t hitBuf[16]{};
    alignas(16) float endBuf[4]{};
    alignas(16) float normalBuf[4]{};
    alignas(16) Entity hitEnt{};
    if (probe != 0 &&
        SHAPETEST::GET_SHAPE_TEST_RESULT(probe,
                                          reinterpret_cast<BOOL*>(hitBuf),
                                          reinterpret_cast<Vector3*>(endBuf),
                                          reinterpret_cast<Vector3*>(normalBuf),
                                          &hitEnt,
                                          FALSE) == 2u &&
        hitBuf[0] != 0) {
        const float whole = distance(middle, shot.pos);
        const float clear = distance(middle, Vector3{endBuf[0], endBuf[1], endBuf[2]});
        if (std::isfinite(clear) && whole > 0.1f) {
            open = std::clamp((clear - 0.25f) / whole, 0.1f, 1.0f);
        }
    }

    g_camReach = std::min(open, g_camReach + dt * 1.5f);
    shot.pos = {middle.x + (shot.pos.x - middle.x) * g_camReach,
                middle.y + (shot.pos.y - middle.y) * g_camReach,
                middle.z + (shot.pos.z - middle.z) * g_camReach};
    CAM::SET_CAM_COORD(g_cam, shot.pos, FALSE);
    CAM::SET_CAM_ROT(g_cam, shot.rot, 2, FALSE);
    CAM::SET_CAM_FOV(g_cam, shot.fov);
}

void undoEffects(double cursor) {
    const double tNow = nowSeconds();
    if (tNow - g_undoEffectsAt < 0.1) return;
    g_undoEffectsAt = tNow;
    uint32_t fxBuf[32];
    for (int i = world::screenEffects(fxBuf, 32); i-- > 0;) {
        if (!wasThere(g_effects, fxBuf[i], cursor)) {
            GRAPHICS::_ANIMPOSTFX_STOP_STACKHASH_POSTFX(fxBuf[i]);
            ++g_effectsUndone;
        }
    }
    if (getTimecycleModifierIndex() >= 0 && !wasThere(g_effects, kTintFx, cursor)) {
        GRAPHICS::CLEAR_TIMECYCLE_MODIFIER();
        ++g_effectsUndone;
    }
}

void giveViewBack() noexcept {
    if (g_viewSince < 0.0) return;
    g_viewSince = -1.0;
    CAM::RENDER_SCRIPT_CAMS(FALSE, TRUE, kViewBackMs, TRUE, FALSE, 0);
}

void applyPed(Entity e, const State& s, Live& live) {
    if (e == g_player && !s.dead && ENTITY::GET_ENTITY_HEALTH(e) != s.health) {
        heal(e, s.health);
    }
    if (!s.dead && e != g_player && ENTITY::IS_ENTITY_DEAD(e) && live.reviveTries++ < kTries) {
        GRAPHICS::REMOVE_DECALS_IN_RANGE(ENTITY::GET_ENTITY_COORDS(e, TRUE), kBloodRadius);
        ENTITY::SET_ENTITY_COORDS_NO_OFFSET(e, s.pos, FALSE, FALSE, FALSE, 0.0f);
        ENTITY::SET_ENTITY_ROTATION(e, s.rot, 2, TRUE);
        PED::RESURRECT_PED(e);
        PED::REVIVE_INJURED_PED(e);
        ENTITY::SET_ENTITY_HEALTH(e, s.health, Entity{}, FALSE, FALSE);
        PED::CLEAR_PED_BLOOD_DAMAGE(e);
        TASK::CLEAR_PED_TASKS_IMMEDIATELY(e, FALSE, FALSE);
        live.revived = true;
        live.hasApplied = false;
    }
    if (s.vehicle.valid() && ENTITY::DOES_ENTITY_EXIST(s.vehicle)) {
        if (!seated(e, s.vehicle) && live.seatTries++ < kTries) {
            freezeEntity(e, live, false);
            PED::SET_PED_INTO_VEHICLE(e, s.vehicle, s.seat);
            live.hasApplied = false;
        }
        return;
    }
    if (PED::IS_PED_IN_ANY_VEHICLE(e, FALSE, FALSE, FALSE) && live.seatTries++ < kTries) {
        ENTITY::SET_ENTITY_COORDS(e, Vector3{s.pos.x, s.pos.y, s.pos.z - 1.0f},
                                  FALSE, FALSE, FALSE, FALSE, -1.0f);
        live.hasApplied = false;
        return;
    }
    if (!s.dead && !s.down && !s.flying && !s.freeFall && s.parachute < 0 && PED::IS_PED_RAGDOLL(e)) {
        TASK::CLEAR_PED_TASKS_IMMEDIATELY(e, FALSE, FALSE);
        live.hasApplied = false;
    }
    freezeEntity(e, live, true);
    setTransform(e, s.pos, s.rot, live, e != g_player && (++live.stood % 8u) != 0u);
}

bool pieceOut(const Entity& owner, double cursor) noexcept {
    return std::any_of(g_active.begin(), g_active.end(), [&](const Active& p) {
        return p.live.debris && !p.live.gone && p.live.owner == owner &&
               p.track != nullptr && !p.track->empty() && p.track->front().t < cursor;
    });
}

void applyObject(Entity e, const State& s, Live& live, const Timeline::Track& track, double cursor) {
    if (ENTITY::IS_ENTITY_ATTACHED(e)) {
        if (!live.isProjectile || distance(s.pos, ENTITY::GET_ENTITY_COORDS(e, TRUE)) < 0.3f) return;
        ENTITY::DETACH_ENTITY(e, FALSE, FALSE);
    }
    if (live.hidden) {
        ENTITY::SET_ENTITY_VISIBLE(e, TRUE);
        live.hidden = false;
    }
    if ((live.damage.brokenParts > s.brokenParts || lostGroups(s.groups, live.damage.groups)) &&
        !live.debris && !wholerBefore(track, s) && !pieceOut(e, cursor)) {
        mendObject(e);
        live.damage.brokenParts = s.brokenParts;
        live.damage.groups = s.groups;
        live.repaired = true;
        live.hasApplied = false;
        g_whole.insert(e);
    }
    freezeEntity(e, live, true);
    if (live.hasApplied) g_worstJump = std::max(g_worstJump, distance(live.lastPos, s.pos));
    setTransform(e, s.pos, s.rot, live, !live.isProjectile);
    if (s.pose) poses::applyDirect(e, s.pose);
}

void remount(const Active& a, Live& live) noexcept {
    const Mount& m = a.track->front().mount;
    if (!ENTITY::DOES_ENTITY_EXIST(m.on)) return;
    freezeEntity(a.e, live, false);
    ENTITY::ATTACH_ENTITY_TO_ENTITY(a.e, m.on, m.bone, m.pos, m.rot, FALSE, FALSE, TRUE, FALSE, 2);
    live.mounted = true;
}

void pushOn() {
    if (g_push.empty()) return;
    for (const Push& p : g_push) {
        if (ENTITY::DOES_ENTITY_EXIST(p.e) &&
            ENTITY::GET_ENTITY_SPEED(p.e) < 0.5f * std::hypot(p.vel.x, p.vel.y)) {
            ENTITY::SET_ENTITY_VELOCITY(p.e, p.vel);
        }
    }
    if (g_clock >= g_pushUntil) g_push.clear();
}

void startEngines() {
    if (g_starts.empty()) return;
    for (StartEngine& s : g_starts) {
        if (g_clock < s.again || !ENTITY::DOES_ENTITY_EXIST(s.e) ||
            ENTITY::IS_ENTITY_DEAD(s.e) || world::engineOn(s.e)) {
            continue;
        }
        s.again = g_clock + 0.2;
        g_noStart |= world::mendEngine(s.e, s.fuel);
        VEHICLE::SET_VEHICLE_ENGINE_ON(s.e, TRUE, TRUE, FALSE);
    }
    if (g_clock < g_startUntil) return;
    int stalled = 0;
    for (const StartEngine& s : g_starts) {
        if (ENTITY::DOES_ENTITY_EXIST(s.e) && !world::engineOn(s.e)) ++stalled;
    }
    mem::logf("Rewind: %llu engines looked after (reasons lifted %x), %d still stalled",
              static_cast<unsigned long long>(g_starts.size()), g_noStart, stalled);
    g_noStart = 0;
    g_starts.clear();
}

const Moment* momentAt(double cursor) noexcept {
    for (auto it = g_moments.rbegin(); it != g_moments.rend(); ++it) {
        if (it->t <= cursor) return &*it;
    }
    return g_moments.empty() ? nullptr : &g_moments.front();
}

void goPolice(const std::shared_ptr<const police::Known>& then) {
    if (!g_policeOk || !then) return;
    const double tNow = nowSeconds();
    if (tNow - g_goPoliceAt < kPoliceStep) return;
    g_goPoliceAt = tNow;
    police::goTo(g_player, *then);
}

void calm() noexcept {
    if (g_starCap >= 0) return;
    const int cap = PLAYER::GET_MAX_WANTED_LEVEL();
    if (cap <= 0) return;
    g_starCap = cap;
    g_calmUntil = g_clock + kCalmSeconds;
    police::calm(g_player, true);
    PLAYER::SET_MAX_WANTED_LEVEL(0);
}

void endCalm() noexcept {
    if (g_starCap < 0) return;
    police::calm(g_player, false);
    PLAYER::SET_MAX_WANTED_LEVEL(g_starCap);
    g_starCap = -1;
}

void watchPolice() noexcept {
    if (g_starCap >= 0) {
        if (g_clock < g_calmUntil) PLAYER::CLEAR_PLAYER_WANTED_LEVEL(g_player);
        else endCalm();
    }
    if (g_clock >= g_watchUntil) return;
    const int stars = PLAYER::GET_PLAYER_WANTED_LEVEL(g_player);
    if (stars == 0) return;
    g_watchUntil = 0.0;
    mem::logf("Rewind: %d stars came %.1f s after letting go without any", stars, g_clock - g_letGoAt);
}

void putOutFire(const Vector3& at) {
    FIRE::STOP_FIRE_IN_RANGE(at, kFireRadius);
    for (const Vector3& p : g_putOut) {
        if (distance(p, at) < 1.0f) return;
    }
    g_putOut.push_back(at);
}

void wipeMarks() {
    const double tNow = nowSeconds();
    if (tNow - g_wipeMarksAt < kWipeStep) return;
    g_wipeMarksAt = tNow;
    for (const Vector3& at : g_putOut) GRAPHICS::REMOVE_DECALS_IN_RANGE(at, kScorchRadius);
    if (g_rewinding.load(std::memory_order_acquire)) {
        g_marksUndone += world::undoMarks(g_cursor);
        g_burnsUndone += world::undoBurns(g_cursor);
    } else {
        world::undoBurns(g_wipeUntil - kWipeSeconds, &g_putOut, kScorchRadius);
    }
}

void stepBulletsAndGhosts(double cursor) {
    // No D3D12 / 2D overlay tracers (effect omitted cleanly); still clear impact decals
    // and move respawned 3D ghost projectile props back along their recorded flight arc.
    for (BulletTrack& b : g_bullets) {
        if (cursor <= b.tEnd && !b.decalCleared) {
            GRAPHICS::REMOVE_DECALS_IN_RANGE(b.end, 0.45f);
            b.decalCleared = true;
            ++g_bulletsDrawn;
        }
    }
    for (GhostProj& g : g_ghosts) {
        if (g.track == nullptr || g.track->empty()) continue;
        const double tFirst = g.track->front().t;
        const double tLast = g.track->back().t;
        const double span = tLast - tFirst;
        const double tMin = span < 0.15 ? tLast - 0.15 : tFirst;
        const bool inFlight = cursor >= tMin && cursor <= tLast;
        const auto s = inFlight ? Timeline::at(*g.track, std::clamp(cursor, tFirst, tLast)) : std::nullopt;
        if (!s) {
            if (g.obj.valid() && g.visible && ENTITY::DOES_ENTITY_EXIST(g.obj)) {
                ENTITY::SET_ENTITY_VISIBLE(g.obj, FALSE);
                g.visible = false;
            }
            continue;
        }
        if (g.obj.valid() && ENTITY::DOES_ENTITY_EXIST(g.obj)) {
            if (!g.visible) {
                ENTITY::SET_ENTITY_VISIBLE(g.obj, TRUE);
                g.visible = true;
            }
            ENTITY::SET_ENTITY_COORDS_NO_OFFSET(g.obj, s->pos, FALSE, FALSE, FALSE, 0.0f);
            ENTITY::SET_ENTITY_ROTATION(g.obj, s->rot, 2, TRUE);
        }
    }
}

bool unborn(const Active& a, double cursor) noexcept {
    if (a.live.debris && a.live.owner.valid() && g_whole.count(a.live.owner) > 0) return true;
    return (a.live.isProjectile || a.live.debris) && a.track != nullptr && !a.track->empty() &&
           cursor < a.track->front().t;
}

template <class Fn>
void withRiders(Vehicle car, Fn&& each) {
    for (int seat = -1; seat < 8; ++seat) {
        const Ped rider = VEHICLE::GET_PED_IN_VEHICLE_SEAT(car, seat);
        if (rider.valid() && rider != g_player) each(rider);
    }
    for (const Entity& e : g_hung) {
        if (ENTITY::DOES_ENTITY_EXIST(e) && ENTITY::GET_ENTITY_ATTACHED_TO(e) == car) each(e);
    }
    each(car);
}

void removeEntity(Entity e) noexcept {
    if (!ENTITY::DOES_ENTITY_EXIST(e)) return;
    if (ENTITY::IS_ENTITY_ATTACHED(e)) ENTITY::DETACH_ENTITY(e, FALSE, FALSE);
    ENTITY::SET_ENTITY_AS_MISSION_ENTITY(e, TRUE, TRUE);
    ENTITY::DELETE_ENTITY(&e);
}

bool isKept(const Entity& e) noexcept {
    return std::any_of(g_kept.begin(), g_kept.end(),
                       [&](const std::pair<Vehicle, Ped>& k) { return k.first == e; });
}

void giveBack(float reach) {
    const Vector3 here = g_player.valid() ? ENTITY::GET_ENTITY_COORDS(g_player, TRUE) : Vector3{};
    g_kept.erase(std::remove_if(g_kept.begin(), g_kept.end(), [&](const std::pair<Vehicle, Ped>& k) {
        const bool exists = ENTITY::DOES_ENTITY_EXIST(k.first) != FALSE;
        if (exists && reach > 0.0f && distance(ENTITY::GET_ENTITY_COORDS(k.first, TRUE), here) < reach) {
            return false;
        }
        Entity car = k.first;
        Entity drv = k.second;
        if (drv.valid() && ENTITY::DOES_ENTITY_EXIST(drv)) ENTITY::SET_PED_AS_NO_LONGER_NEEDED(&drv);
        if (exists) ENTITY::SET_VEHICLE_AS_NO_LONGER_NEEDED(&car);
        return true;
    }), g_kept.end());
}

void hearAgain() {
    for (const Entity& e : g_deaf) {
        if (ENTITY::DOES_ENTITY_EXIST(e)) PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(e, FALSE);
    }
    g_deaf.clear();
}

bool notCome(const Active& a, double cursor) noexcept {
    if (a.track == nullptr || a.track->empty()) return false;
    const State& first = a.track->front();
    return a.live.isVehicle && !first.rails && first.t - cursor >= kNotYet &&
           first.t >= g_began + kSettleSeconds && g_hung.count(a.e) == 0 &&
           ENTITY::DOES_ENTITY_EXIST(a.e) &&
           distance(ENTITY::GET_ENTITY_COORDS(a.e, TRUE), ENTITY::GET_ENTITY_COORDS(g_player, TRUE)) < kRadius &&
           (!ENTITY::IS_ENTITY_A_MISSION_ENTITY(a.e) || isKept(a.e)) &&
           !a.live.reborn && !seated(g_player, a.e);
}

void removeReborn(Reborn& r) noexcept {
    r.over = true;
    if (r.driver.valid()) removeEntity(r.driver);
    if (r.car.valid()) removeEntity(r.car);
}

void findReborn() {
    g_reborn.clear();
    const auto* me = g_timeline.track(g_player);
    if (me == nullptr || me->empty()) return;
    for (const auto& [e, look] : g_looks) {
        const auto* tr = g_timeline.track(e);
        if (tr == nullptr || tr->empty() || look.model == 0 || g_hung.count(e) > 0 || ENTITY::DOES_ENTITY_EXIST(e)) {
            continue;
        }
        const State& last = tr->back();
        if (last.dead || last.rails) continue;
        const auto close = Timeline::closeTo(*tr, *me, kRoadRadius);
        if (!close) continue;
        Reborn r;
        r.track = tr;
        r.was = e;
        r.from = close->first;
        r.to = close->second;
        r.wantsDriver = look.driver != 0 ||
                        (!g_driverModels.empty() &&
                         std::any_of(tr->begin(), tr->end(), [](const State& s) {
                             return s.switches[0] != 0 || std::hypot(s.vel.x, s.vel.y) > kCarMoves;
                         }));
        r.askedDriver = !r.wantsDriver;
        g_reborn.push_back(r);
    }
    std::sort(g_reborn.begin(), g_reborn.end(),
              [](const Reborn& a, const Reborn& b) { return a.to > b.to; });
}

void dropReborn(double cursor) {
    size_t alive = g_kept.size();
    size_t nextCount = 0;
    for (const Reborn& r : g_reborn) {
        if (!r.over && r.car.valid()) ++alive;
        if (!r.over && !r.asked && r.from < cursor - kEarlySpawn) ++nextCount;
    }
    for (Reborn& r : g_reborn) {
        if (r.over || !r.car.valid() || nextCount == 0 || alive + 8 <= kMostReborn || cursor >= r.from - kNotYet) {
            continue;
        }
        --alive;
        removeReborn(r);
    }
}

void removeStrangers(const Vector3& here) {
    static world::Near found[1024];
    VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(0.0f);
    VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(0.0f);
    VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(0.0f);
    const double tNow = nowSeconds();
    if (tNow - g_removeStrangersAt < 0.1 || g_cursor < g_began + kSettleSeconds) return;
    g_removeStrangersAt = tNow;
    const int count = world::around(vh::kWorldVehicles, here, kRadius, found, 1024);
    for (int i = 0; i < count; ++i) {
        const Entity e = found[i].e;
        if (g_timeline.last(e) != nullptr || g_hung.count(e) > 0 || world::railSpeed(e) != nullptr ||
            ENTITY::IS_ENTITY_A_MISSION_ENTITY(e) || seated(g_player, e)) {
            continue;
        }
        if (g_strangersLogged < 6) {
            ++g_strangersLogged;
            mem::logf("Rewind: stranger removed veh=%llx d=%.1f cur=%.2f began=%.2f",
                      static_cast<unsigned long long>(e.b),
                      std::sqrt(std::max(0.0f, found[i].distSq)),
                      g_cursor, g_began);
        }
        withRiders(e, removeEntity);
        ++g_strangers;
    }
}

void deafenNewcomers(const Vector3& here) {
    static world::Near found[1024];
    const double tNow = nowSeconds();
    if (tNow - g_deafenAt < 0.2) return;
    g_deafenAt = tNow;
    const int count = world::around(vh::kWorldPeds, here, kRadius, found, 1024);
    for (int i = 0; i < count; ++i) {
        const Entity e = found[i].e;
        if (e == g_player || std::find(g_deaf.begin(), g_deaf.end(), e) != g_deaf.end() ||
            ENTITY::IS_ENTITY_A_MISSION_ENTITY(e) ||
            vh::invoke<BOOL>(0x0FCD5772D974C514ull, e) != FALSE) {  // _GET_BLOCKING_OF_NON_TEMPORARY_EVENTS
            continue;
        }
        PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(e, TRUE);
        g_deaf.push_back(e);
        g_newcomers.push_back(e);
    }
}

void mendOwner(Entity owner, double cursor) {
    if (!owner.valid() || g_whole.count(owner) > 0 || !ENTITY::DOES_ENTITY_EXIST(owner) ||
        ENTITY::IS_ENTITY_A_VEHICLE(owner) || pieceOut(owner, cursor)) {
        return;
    }
    mendObject(owner);
    g_whole.insert(owner);
    ++g_staticMended;
    if (!ENTITY::IS_ENTITY_VISIBLE(owner)) ++g_staticUnseen;
}

void findDebris() {
    static Entity allObjs[4096];
    static std::set<uint64_t> knownPieceModels;
    int exact = 0;
    std::vector<Active*> newborn;
    std::set<Entity, EntityOrder> fresh;
    for (Active& a : g_active) {
        if (!a.live.isObject || a.live.isProjectile) continue;
        if (a.live.debris) {
            ++exact;
            fresh.insert(a.e);
        } else if (a.track != nullptr && !a.track->empty() && a.track->front().born) {
            newborn.push_back(&a);
            fresh.insert(a.e);
        }
    }
    int found = 0;
    if (!newborn.empty()) {
        std::multimap<uint64_t, Vector3> older;
        const int count = std::min(vh::worldGetAll(vh::kWorldObjects, allObjs, 4096), 4096);
        for (int i = 0; i < count; ++i) {
            if (fresh.count(allObjs[i]) == 0) {
                older.emplace(entityModelKey(allObjs[i]), ENTITY::GET_ENTITY_COORDS(allObjs[i], TRUE));
            }
        }
        for (Active* a : newborn) {
            const State& birth = a->track->front();
            const uint64_t model = entityModelKey(a->e);
            float nearest = 1e9f;
            bool sameModel = false;
            for (const Active& v : g_active) {
                if (!v.live.isVehicle &&
                    (!v.live.isObject || v.live.isProjectile ||
                     (v.track != nullptr && !v.track->empty() && v.track->front().born))) {
                    continue;
                }
                if (v.track == nullptr || !Timeline::brokeNear(*v.track, birth.pos, birth.t)) continue;
                const auto then = Timeline::at(*v.track, birth.t);
                const float d = then ? distance(then->pos, birth.pos) : 1e8f;
                const bool its = (entityModelKey(v.e) == model);
                if ((!v.live.isVehicle && !its) ||
                    static_cast<int>(its) < static_cast<int>(sameModel) ||
                    (its == sameModel && d >= nearest)) {
                    continue;
                }
                sameModel = its;
                nearest = d;
                a->live.owner = v.e;
            }
            const auto range = older.equal_range(model);
            const bool ofMap = std::any_of(range.first, range.second, [&](const auto& o) {
                return distance(o.second, birth.pos) < 5.0f;
            });
            if (nearest > 1e8f || (ofMap && !sameModel && knownPieceModels.count(model) == 0)) continue;
            a->live.debris = true;
            knownPieceModels.insert(model);
            ++found;
        }
    }
    if (exact > 0 || !newborn.empty()) {
        mem::logf("Rewind: %d exact fragments + %d of %llu new objects are debris",
                  exact, found, static_cast<unsigned long long>(newborn.size()));
    }
}

struct LookStats {
    int looked = 0;
    int ped = 0;
    int veh = 0;
    int obj = 0;
    int farFast = 0;
    int full = 0;
    int skip = 0;
};

LookStats lookOnceMore() {
    LookStats st;
    const Vector3 here = ENTITY::GET_ENTITY_COORDS(g_player, TRUE);
    for (const auto& [e, track] : g_timeline.tracks()) {
        if (track.empty()) {
            ++st.skip;
            continue;
        }
        const State& last = track.back();
        if (last.isProjectile || last.t >= g_clock ||
            (!last.isVehicle && g_clock - last.t > kGone) ||
            g_hung.count(e) > 0 || !ENTITY::DOES_ENTITY_EXIST(e)) {
            ++st.skip;
            continue;
        }
        const Vector3 at = ENTITY::GET_ENTITY_COORDS(e, TRUE);
        if (last.isObject && distance(last.pos, at) < 0.01f) {
            ++st.skip;
            continue;
        }
        const float d2 = distSq3(at, here);
        const int kind = last.isVehicle ? vh::kWorldVehicles
                         : (last.isObject ? vh::kWorldObjects : vh::kWorldPeds);
        const bool asKnown = d2 > kCloseRadius * kCloseRadius;
        if (asKnown && kind != vh::kWorldObjects && !last.down && !last.since &&
            g_clock - last.t <= kGone && d2 > kPoseRadius * kPoseRadius) {
            ++st.farFast;
        } else {
            ++st.full;
        }
        if (last.isVehicle) ++st.veh;
        else if (last.isObject) ++st.obj;
        else ++st.ped;
        g_timeline.add(e, readEntityState(e, kind, d2, asKnown, &at));
        ++st.looked;
    }
    return st;
}

void clearGhosts() {
    for (GhostProj& g : g_ghosts) {
        if (!g.obj.valid() || !ENTITY::DOES_ENTITY_EXIST(g.obj)) continue;
        Entity e = g.obj;
        ENTITY::DELETE_ENTITY(&e);
    }
    g_ghosts.clear();
    g_ghostRound.fetch_add(1u, std::memory_order_acq_rel);
    g_strangers = 0;
    g_notCome = 0;
    g_notComeLogged = 0;
    g_strangersLogged = 0;
}

void keepFalls(const std::vector<std::pair<Active*, State>>& there, double cursor) {
    for (const auto& [a, s] : there) {
        const Entity& e = a->e;
        if (!s.down || s.flying || s.freeFall || s.parachute >= 0 || s.vehicle.valid() ||
            !ENTITY::DOES_ENTITY_EXIST(e) || PED::IS_PED_RAGDOLL(e)) {
            continue;
        }
        const float drop = s.pos.z - s.lying.z;
        if (!s.dead && drop < kKeepFallDrop) continue;
        State first = s;
        first.t = cursor;
        g_falls.add(e, first);
        double up = 0.0;
        for (const State& next : *a->track) {
            if (next.t <= cursor) continue;
            if (next.vehicle.valid() || (up > 0.0 && (next.down || next.t > up + kUpSeconds))) break;
            if (!next.down && up == 0.0) up = next.t;
            g_falls.add(e, next);
            if (next.dead && distance(next.pos, a->track->back().pos) < kSamePlace) break;
        }
        ENTITY::FREEZE_ENTITY_POSITION(e, TRUE);
        if (e != g_player) ENTITY::SET_ENTITY_COLLISION(e, FALSE, FALSE, FALSE);
    }
}

void endFall(const Entity& e) noexcept {
    ENTITY::FREEZE_ENTITY_POSITION(e, FALSE);
    if (e != g_player) ENTITY::SET_ENTITY_COLLISION(e, TRUE, FALSE, FALSE);
}

void playFalls() {
    std::vector<Entity> over;
    const Vehicle car = g_falls.tracks().empty() ? Vehicle{} : PED::GET_VEHICLE_PED_IS_USING(g_player, FALSE);
    const Vector3 carAt = car.valid() ? ENTITY::GET_ENTITY_COORDS(car, TRUE) : Vector3{};
    const float reach = car.valid() ? kCarReach + ENTITY::GET_ENTITY_SPEED(car) * kCarAhead : 0.0f;
    for (const auto& [e, track] : g_falls.tracks()) {
        if (track.empty()) {
            over.push_back(e);
            continue;
        }
        const State& end = track.back();
        const bool exists = ENTITY::DOES_ENTITY_EXIST(e) != FALSE;
        const auto s = (exists && g_clock < end.t) ? Timeline::at(track, g_clock) : std::nullopt;
        const bool close = s && e != g_player && car.valid() && distance(carAt, s->pos) < reach;
        if (!close) g_apart.insert(e);
        const bool interrupted = s && e != g_player &&
                                 ((close && g_apart.count(e) > 0) ||
                                  (!s->dead && ENTITY::GET_ENTITY_HEALTH(e) < s->health - 2));
        if (!s || interrupted) {
            over.push_back(e);
            if (!exists) continue;
            endFall(e);
            const double seconds = interrupted ? kEaseSeconds : (end.down && !end.dead ? kSlowEase : kEaseSeconds);
            const auto& pose = (interrupted && s->pose) ? s->pose : end.pose;
            if (pose) g_easing[e] = {pose, seconds, seconds};
            continue;
        }
        if (s->dead && e != g_player && !ENTITY::IS_ENTITY_DEAD(e)) {
            ENTITY::SET_ENTITY_HEALTH(e, 0, Entity{}, FALSE, FALSE);
        }
        ENTITY::SET_ENTITY_COORDS_NO_OFFSET(e, s->pos, FALSE, FALSE, FALSE, 0.0f);
        ENTITY::SET_ENTITY_ROTATION(e, s->rot, 2, TRUE);
        if (s->pose) poses::hold(e, s->pose, 1.0f);
    }
    for (const Entity& e : over) {
        g_falls.forget(e);
        g_apart.erase(e);
    }
}

void stopFalls() {
    for (const auto& [e, track] : g_falls.tracks()) {
        (void)track;
        if (ENTITY::DOES_ENTITY_EXIST(e)) endFall(e);
    }
    g_falls.clear();
    g_apart.clear();
}

void easePoses(double dt) {
    for (auto it = g_easing.begin(); it != g_easing.end();) {
        Ease& e = it->second;
        e.left -= dt;
        if (e.left <= 0.0 || !ENTITY::DOES_ENTITY_EXIST(it->first)) {
            it = g_easing.erase(it);
            continue;
        }
        poses::hold(it->first, e.pose, static_cast<float>(e.left / e.total));
        ++it;
    }
}

// ---- Input handling (ViceHook 0.28.1 & 0.31.0+ compatible) ----

void suppressRewindControlsFallback() noexcept {
    vh::blockGameInput(vh::kBlockKeyboard | vh::kBlockPadNav);
    if (g_cfg.standaloneInput) vh::blockGameKey(VK_NEXT);
    PLAYER::DISABLE_PLAYER_FIRING(PLAYER::GET_PLAYER_INDEX(), TRUE);
    for (Hash action : kRewindBlockedControls) {
        PAD::DISABLE_CONTROL_ACTION(kPadGroupPlayer, action, TRUE);
    }
}

void suppressComboControlsFallback() noexcept {
    vh::blockGameInput(vh::kBlockPadNav);
    PAD::DISABLE_CONTROL_ACTION(kPadGroupPlayer, 0xAC4BD4F1u, TRUE);  // INPUT_OPEN_WHEEL_MENU (LB)
    PAD::DISABLE_CONTROL_ACTION(kPadGroupPlayer, 0xDE794E3Eu, TRUE);  // INPUT_COVER (RB)
    PAD::DISABLE_CONTROL_ACTION(kPadGroupPlayer, 0xE624C062u, TRUE);  // INPUT_SCRIPT_LB
    PAD::DISABLE_CONTROL_ACTION(kPadGroupPlayer, 0x91E9231Cu, TRUE);  // INPUT_SCRIPT_RB
}

bool inputsHeld(double dt) noexcept {
    const bool rew = g_rewinding.load(std::memory_order_acquire);
    if (!g_cfg.enabled) {
        g_padHeld = 0.0;
        g_padCombo = false;
        g_padAlone = 0.0;
        return false;
    }

    if (!g_cfg.standaloneInput) {
        g_padHeld = 0.0;
        g_padCombo = false;
        g_padAlone = 0.0;
        if (!rew) g_comboAt = 1e18;
        if (rew) {
            if (vh::hasHoldGamePad()) {
                const uint32_t mask = (0xFFFFu & ~kPadStart & ~kPadL3R3Unused) |
                                      vh::kPadMaskLT | vh::kPadMaskRT | vh::kPadMaskLeftStick;
                vh::holdGamePad(g_module, "RewindVI", mask);
            } else {
                suppressRewindControlsFallback();
            }
        }
        return g_ipcHeld;
    }

    vh::PadState pad{};
    vh::getPadState(&pad);
    const bool lb = (pad.buttons & kPadLB) != 0;
    const bool rb = (pad.buttons & kPadRB) != 0;
    if (!lb && !rb) {
        g_padCombo = false;
        g_padAlone = 0.0;
        if (!rew && !g_ipcHeld) g_comboAt = 1e18;
    } else if (!g_padCombo) {
        g_padCombo = lb && rb && g_padAlone <= kTogether;
        if (g_padCombo) g_comboAt = g_clock - g_padAlone;
        else g_padAlone += dt;
    }

    if (rew) {
        if (vh::hasHoldGamePad()) {
            const uint32_t mask = (0xFFFFu & ~kPadStart & ~kPadL3R3Unused) |
                                  vh::kPadMaskLT | vh::kPadMaskRT | vh::kPadMaskLeftStick;
            vh::holdGamePad(g_module, "RewindVI", mask);
        } else {
            suppressRewindControlsFallback();
        }
    } else if (g_padCombo) {
        if (vh::hasHoldGamePad()) {
            vh::holdGamePad(g_module, "RewindVI", kPadLB | kPadRB);
        } else {
            suppressComboControlsFallback();
        }
    }

    g_padHeld = (g_padCombo && lb && rb) ? (g_padHeld + dt) : 0.0;
    return g_ipcHeld || g_key.load(std::memory_order_acquire) || g_padHeld >= kHoldSeconds;
}

// ---- Core state transitions ----

void letGo() {
    stopFalls();
    clearGhosts();
    if (g_audio) audio::stopRewind();
    if (!g_rewinding.load(std::memory_order_acquire)) return;
    g_rewinding.store(false, std::memory_order_release);
    world::swapStandInsAtOnce(false);
    giveViewBack();
    for (Active& a : g_active) {
        if (a.live.gone || !ENTITY::DOES_ENTITY_EXIST(a.e)) continue;
        if (a.live.hidden) {
            ENTITY::SET_ENTITY_VISIBLE(a.e, TRUE);
            a.live.hidden = false;
        }
        if (a.live.lit) world::setLights(a.e, world::lightsOn(a.e), false);
        if (!a.live.gameFrozen) freezeEntity(a.e, a.live, false);
    }
    for (Reborn& r : g_reborn) {
        if (!r.over) removeReborn(r);
    }
    g_reborn.clear();
    if (g_bones) poses::show();
    if (g_smoke) particles::resume();
    if (g_blasts) g_undone = explosions::resume(g_cursor);
    if (g_player.valid()) ENTITY::SET_ENTITY_INVINCIBLE(g_player, FALSE);
    if (g_bones) poses::clothTime(1.0f);
    MISC::SET_TIME_SCALE(1.0f);
}

void startRewind() {
    const double began = nowSeconds();
    const LookStats ls = lookOnceMore();
    const double seen = nowSeconds();

    g_whole.clear();
    g_putOut.clear();
    g_active.clear();
    g_staticMended = 0;
    g_staticUnseen = 0;
    g_repairLogged = 0;
    for (BrokenRef& br : g_brokenRefs) br.fixed = false;
    clearGhosts();
    stopFalls();
    g_easing.clear();
    g_policeUntil = 0.0;
    endCalm();
    g_watchUntil = 0.0;
    g_wipeUntil = 0.0;
    police::forget();
    clothes::forget();
    g_push.clear();
    g_starts.clear();

    g_rewinding.store(true, std::memory_order_release);
    world::swapStandInsAtOnce(true);
    if (g_audio && g_cfg.audioEnabled) audio::startRewind();

    g_applyMs = 0.0;
    g_worstApplyMs = 0.0;
    g_projUndone = 0;
    g_bulletsDrawn = 0;
    g_worstJump = 0.0f;
    g_effectsUndone = 0;
    g_marksUndone = 0;
    g_burnsUndone = 0;
    world::rememberMarks(g_clock);

    const State* me = g_timeline.last(g_player);
    const Vector3 here = me != nullptr ? me->pos : ENTITY::GET_ENTITY_COORDS(g_player, TRUE);
    g_seatNow = me != nullptr ? me->vehicle : Entity{};
    ENTITY::SET_ENTITY_INVINCIBLE(g_player, TRUE);

    int peds = 0;
    int vehicles = 0;
    int vehiclesGone = 0;
    int posed = 0;
    int objects = 0;
    struct DeadProj {
        const Timeline::Track* track = nullptr;
        double tEnd = 0.0;
    };
    std::vector<DeadProj> deadProjs;
    g_active.reserve(g_timeline.tracks().size());

    for (const bool wantVehicles : {true, false}) {
        for (const auto& [e, track] : g_timeline.tracks()) {
            if (track.empty()) continue;
            const State& back = track.back();
            if (back.isVehicle != wantVehicles) continue;
            if (back.isObject) ++objects;
            else if (back.isVehicle) ++vehicles;
            else ++peds;
            if (back.pose) ++posed;
            const bool fresh = (back.t == g_clock);
            if (!fresh && !ENTITY::DOES_ENTITY_EXIST(e)) {
                if (back.isVehicle) ++vehiclesGone;
                if (back.isProjectile && back.modelKey != 0) deadProjs.push_back({&track, back.t});
                continue;
            }
            Active a;
            a.e = e;
            a.track = &track;
            a.live.isVehicle = back.isVehicle;
            a.live.isObject = back.isObject;
            a.live.isProjectile = back.isProjectile;
            a.live.gameFrozen = ENTITY::_IS_ENTITY_FROZEN(e) != FALSE;
            a.live.damage.dead = fresh ? back.dead : (ENTITY::IS_ENTITY_DEAD(e) != FALSE);
            if (back.isVehicle) {
                const bool known = fresh && distSq3(back.pos, here) > kCloseRadius * kCloseRadius;
                if (known) a.live.damage = back;
                else readDamage(e, a.live.damage);
                a.live.dents = a.live.damage.body;
                if (!known) {
                    for (int i = 0; i < kDoors; ++i) {
                        a.live.damage.door[i] = VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO(e, i);
                    }
                }
            } else if (back.isObject) {
                a.live.damage.brokenParts = readObjectBroken(e);
                a.live.damage.groups = world::objectGroups(e);
                if (!back.isProjectile && track.front().isFragment) {
                    a.live.debris = true;
                    a.live.owner = track.front().owner;
                }
            }
            if (!back.isVehicle && !back.isObject && e != g_player &&
                vh::invoke<BOOL>(0x0FCD5772D974C514ull, e) == FALSE) {
                PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(e, TRUE);
                g_deaf.push_back(e);
            }
            g_active.push_back(std::move(a));
        }
    }

    findDebris();
    g_cursor = g_clock;
    giveBack(kKeepLess);
    findReborn();

    if (!deadProjs.empty()) {
        std::sort(deadProjs.begin(), deadProjs.end(),
                  [](const DeadProj& a, const DeadProj& b) { return a.tEnd > b.tEnd; });
        const size_t lim = std::min(deadProjs.size(), kMaxDeadProjs);
        for (size_t i = 0; i < lim; ++i) {
            g_ghosts.push_back({Entity{}, deadProjs[i].track, false, false, false});
        }
    }

    int late = 0;
    for (const Around& a : g_around) {
        if (a.kind == vh::kWorldObjects) continue;
        const State* last = g_timeline.last(a.e);
        if ((last == nullptr || g_clock - last->t > kGone) && ENTITY::DOES_ENTITY_EXIST(a.e)) {
            ++late;
        }
    }
    mem::logf("Rewind: start %.1f s, %llu live (%d ped, %d veh, %d obj, %d posed, %d veh gone, %llu reborn, %llu ghosts, late %d, look %d [ped=%d veh=%d obj=%d far=%d full=%d skip=%d] in %.1f ms, total %.1f ms)",
              g_clock - oldestTime(),
              static_cast<unsigned long long>(g_active.size()),
              peds, vehicles, objects, posed, vehiclesGone,
              static_cast<unsigned long long>(g_reborn.size()),
              static_cast<unsigned long long>(g_ghosts.size()),
              late, ls.looked, ls.ped, ls.veh, ls.obj, ls.farFast, ls.full, ls.skip,
              (seen - began) * 1000.0, (nowSeconds() - began) * 1000.0);
    emitState(true);
}

void apply(double cursor, bool all = false) {
    const double start = nowSeconds();
    g_cursor = cursor;
    dropReborn(cursor);
    ++g_applyFrame;
    const auto shown = g_timeline.at(g_player, cursor);

    for (size_t idx = 0; idx < g_active.size(); ++idx) {
        Active& a = g_active[idx];
        if (a.live.gone || a.live.mounted || (!all && ((g_applyFrame + idx) % a.live.every) != 0)) {
            continue;
        }
        if (a.track == nullptr || a.track->empty()) continue;
        if (a.track->front().mount.on.valid() && cursor <= a.track->front().t && ENTITY::DOES_ENTITY_EXIST(a.e)) {
            remount(a, a.live);
            if (a.live.mounted) continue;
        }
        const bool skip = unborn(a, cursor) || (a.live.reborn && cursor > a.track->back().t);
        const auto s = skip ? std::nullopt : Timeline::at(*a.track, cursor);
        if (!s) {
            if (unborn(a, cursor)) {
                if (!ENTITY::DOES_ENTITY_EXIST(a.e)) {
                    a.live.gone = true;
                    continue;
                }
                freezeEntity(a.e, a.live, true);
                if (a.live.debris) mendOwner(a.live.owner, cursor);
                if (!a.live.hidden) {
                    ENTITY::SET_ENTITY_VISIBLE(a.e, FALSE);
                    a.live.hidden = true;
                }
            } else if (!a.live.hidden && notCome(a, cursor)) {
                if (g_notComeLogged < 12) {
                    ++g_notComeLogged;
                    const State& first = a.track->front();
                    const State& last = a.track->back();
                    mem::logf("Rewind: notCome removed veh=%llx first=%.2f last=%.2f cur=%.2f began=%.2f n=%llu body=%.2f->%.2f",
                              static_cast<unsigned long long>(a.e.b),
                              first.t, last.t, cursor, g_began,
                              static_cast<unsigned long long>(a.track->size()),
                              first.body, last.body);
                }
                withRiders(a.e, removeEntity);
                a.live.gone = true;
                ++g_notCome;
            }
            continue;
        }
        if (!ENTITY::DOES_ENTITY_EXIST(a.e)) {
            a.live.gone = true;
            continue;
        }
        const float d2 = (shown && !a.live.isProjectile) ? distSq3(s->pos, shown->pos) : 0.0f;
        a.live.every = d2 > kThirdRadius * kThirdRadius ? 3u : (d2 > kPoseRadius * kPoseRadius ? 2u : 1u);
        if (s->down && !a.live.frozen && PED::IS_PED_RAGDOLL(a.e) &&
            distance(s->lying, ENTITY::GET_ENTITY_COORDS(a.e, TRUE)) < kSamePlace) {
            continue;
        }
        if (a.live.isVehicle) applyVehicle(a.e, *s, a.live, *a.track);
        else if (a.live.isObject) applyObject(a.e, *s, a.live, *a.track, cursor);
        else applyPed(a.e, *s, a.live);

        if (a.e == g_player) showView(cursor, s->vehicle, s->pos);
        if (g_bones && s->pose) poses::hold(a.e, s->pose, 1.0f);
    }

    for (BrokenRef& br : g_brokenRefs) {
        if (!br.fixed && cursor <= br.t) {
            if (world::fixEntityByRef(br.ref)) ++g_staticMended;
            br.fixed = true;
        }
    }

    if (g_bones) poses::show();
    applyLoadout(cursor);
    if (const Moment* then = momentAt(cursor)) {
        goPolice(then->police);
        g_clothes = then->clothes;
        if (g_clothesOk && g_clothes) clothes::goTo(g_player, *g_clothes, nowSeconds());
    }
    if (shown) {
        removeStrangers(shown->pos);
        deafenNewcomers(shown->pos);
    }
    stepBulletsAndGhosts(cursor);
    if (g_smoke) particles::rewindTo(cursor);
    if (g_blasts) {
        explosions::rewind();
        Vector3 marks[32];
        for (int i = explosions::lit(cursor, marks, 32); i-- > 0;) {
            GRAPHICS::REMOVE_DECALS_IN_RANGE(marks[i], kScorchRadius);
            putOutFire(marks[i]);
        }
    }
    wipeMarks();
    CAM::STOP_GAMEPLAY_CAM_SHAKING(TRUE);
    undoEffects(cursor);
    EVENT::SUPPRESS_SHOCKING_EVENTS_NEXT_FRAME();

    const double ms = (nowSeconds() - start) * 1000.0;
    g_applyMs = g_applyMs * 0.9 + ms * 0.1;
    g_worstApplyMs = std::max(g_worstApplyMs, ms);
}

bool forgive(const Ped& e) noexcept {
    if (!PED::_GET_IS_PED_IN_DISPUTE_WITH_PED(e, g_player)) return false;
    UNNAMED::_0xD26887942AEDDDC6(e);
    ++g_forgave;
    return true;
}

bool resumePedTask(const Active& a, const State& s, double cursor) {
    if (g_falls.last(a.e) != nullptr) return false;
    if (s.jacked || a.track->back().jacked) {
        TASK::CLEAR_PED_TASKS_IMMEDIATELY(a.e, FALSE, FALSE);
        if (s.vehicle.valid() && ENTITY::DOES_ENTITY_EXIST(s.vehicle)) {
            PED::SET_PED_INTO_VEHICLE(a.e, s.vehicle, s.seat);
        }
        if (s.jacked) return false;
    }
    const tasks::Doing cur = tasks::read(a.e, nullptr, false);
    if (s.vehicle.valid()) {
        const auto car = g_timeline.at(s.vehicle, cursor);
        if (car && !car->rails && std::hypot(car->vel.x, car->vel.y) > kCarMoves && s.seat == -1) {
            VEHICLE::SET_VEHICLE_ENGINE_ON(s.vehicle, TRUE, TRUE, FALSE);
        }
    }
    if (!a.live.revived && !PED::IS_PED_HUMAN(a.e)) return false;
    if (!a.live.revived && ENTITY::IS_ENTITY_A_MISSION_ENTITY(a.e)) return false;
    const bool forgiven = !s.cross && forgive(a.e);
    const bool reacts = cur.slot >= 0 && cur.slot < 3 && (forgiven || !tasks::same(cur, s.doing));
    if (!a.live.revived && !s.doing.copy) {
        if (reacts) {
            TASK::CLEAR_PED_TASKS(a.e, TRUE, FALSE);
            ++g_forgot;
        }
        return false;
    }
    if (!a.live.revived && !forgiven && tasks::same(cur, s.doing) && cur.chain == s.doing.chain) return false;
    if (cur.slot >= 0 && cur.slot < 3) TASK::CLEAR_PED_TASKS(a.e, TRUE, FALSE);
    TASK::CLEAR_PED_SECONDARY_TASK(a.e);
    const bool given = tasks::give(a.e, s.doing);
    if (!given && a.live.revived) {
        if (!s.vehicle.valid()) {
            TASK::TASK_WANDER_STANDARD(a.e, 10.0f, 10);
        } else if (s.seat == -1) {
            TASK::TASK_VEHICLE_DRIVE_WANDER(a.e, s.vehicle, 15.0f, kDriveStyle, FALSE);
        }
    }
    return given;
}

void finishRewind(double cursor) {
    std::vector<std::pair<Active*, State>> there;
    std::vector<Entity> removeProj;
    there.reserve(g_active.size());
    const Vector3 here = ENTITY::GET_ENTITY_COORDS(g_player, TRUE);
    std::vector<Reborn> kept;
    int lost = 0;
    const size_t wanted = g_reborn.size();
    const size_t madeCars = static_cast<size_t>(std::count_if(
        g_reborn.begin(), g_reborn.end(), [](const Reborn& r) { return r.car.valid(); }));
    const size_t madeDrivers = static_cast<size_t>(std::count_if(
        g_reborn.begin(), g_reborn.end(), [](const Reborn& r) { return r.driver.valid(); }));
    const size_t driven = static_cast<size_t>(std::count_if(
        g_reborn.begin(), g_reborn.end(), [](const Reborn& r) { return r.car.valid() && r.wantsDriver; }));

    for (Active& a : g_active) {
        if (a.live.isVehicle && !a.live.reborn && !ENTITY::DOES_ENTITY_EXIST(a.e)) {
            if (const auto s = Timeline::at(*a.track, cursor)) {
                if (distance(s->pos, here) < kRoadRadius) ++lost;
            }
        }
        if (a.live.gone || a.live.mounted) continue;
        if (unborn(a, cursor)) {
            removeProj.push_back(a.e);
            continue;
        }
        if (a.live.reborn) {
            const auto r = std::find_if(g_reborn.begin(), g_reborn.end(),
                                        [&](const Reborn& x) { return x.car == a.e; });
            auto s = Timeline::at(*a.track, cursor);
            if (!s && cursor < a.track->front().t) s = a.track->front();
            if (r == g_reborn.end() || r->over || !s || cursor > a.track->back().t ||
                (r->wantsDriver && (!r->driver.valid() || !ENTITY::DOES_ENTITY_EXIST(r->driver)))) {
                continue;
            }
            if (!a.live.hasApplied) applyVehicle(a.e, *s, a.live, *a.track);
            r->over = true;
            kept.push_back(*r);
            there.push_back({&a, std::move(*s)});
            continue;
        }
        if (auto s = Timeline::at(*a.track, cursor)) there.push_back({&a, std::move(*s)});
    }

    // Remove reborn cars overlapping any existing vehicle at cursor.
    int inTheWay = 0;
    for (auto it = kept.begin(); it != kept.end();) {
        const auto mine = std::find_if(there.begin(), there.end(),
                                       [&](const auto& t) { return t.first->e == it->car; });
        const bool taken = mine != there.end() &&
                           std::any_of(there.begin(), there.end(), [&](const auto& t) {
                               return t.first != mine->first && t.second.isVehicle &&
                                      g_hung.count(t.first->e) == 0 &&
                                      distance(t.second.pos, mine->second.pos) < 2.0f;
                           });
        if (!taken) {
            ++it;
            continue;
        }
        removeReborn(*it);
        there.erase(mine);
        it = kept.erase(it);
        ++inTheWay;
    }
    int hpUsed = 0;
    int hpCap = 0;
    world::handlePool(&hpUsed, &hpCap);
    mem::logf("Rewind: cars notCome=%d strangers=%d inTheWay=%d lost=%d reborn=%llu/%llu drivers=%llu/%llu stay=%llu handles=%d/%d",
              g_notCome, g_strangers, inTheWay, lost,
              static_cast<unsigned long long>(madeCars), static_cast<unsigned long long>(wanted),
              static_cast<unsigned long long>(madeDrivers), static_cast<unsigned long long>(driven),
              static_cast<unsigned long long>(kept.size()), hpUsed, hpCap);

    for (const auto& [a, s] : there) {
        if (s.isObject && ENTITY::DOES_ENTITY_EXIST(a->e)) {
            OBJECT::SET_ACTIVATE_OBJECT_PHYSICS_AS_SOON_AS_IT_IS_UNFROZEN(a->e, !isStill(s));
        }
    }
    g_marksUndone += world::undoMarks(cursor);
    g_burnsUndone += world::undoBurns(cursor);

    // CRITICAL Tenet-VI sequencing invariant: unfreeze -> WAIT(0) -> apply velocity & AI.
    letGo();
    vh::wait(0);
    if (g_unloading.load(std::memory_order_acquire) || !g_player.valid() || !ENTITY::DOES_ENTITY_EXIST(g_player)) {
        g_active.clear();
        g_around.clear();
        return;
    }

    EVENT::REMOVE_ALL_SHOCKING_EVENTS(FALSE);
    for (const Vector3& at : g_putOut) FIRE::STOP_FIRE_IN_RANGE(at, kFireRadius);
    for (Entity e : removeProj) {
        if (!ENTITY::DOES_ENTITY_EXIST(e)) continue;
        removeEntity(e);
        ++g_projUndone;
    }
    applyLoadout(cursor);
    while (g_loadout.size() > 1 && g_loadout.back().t > cursor) g_loadout.pop_back();
    while (!g_bullets.empty() && g_bullets.back().tStart > cursor) g_bullets.pop_back();
    for (BulletTrack& b : g_bullets) b.decalCleared = false;

    int doors = 0;
    int switched = 0;
    int revived = 0;
    int stillDead = 0;
    int fixed = 0;
    int stillWrecked = 0;
    int unseated = 0;
    int mended = 0;
    int sent = 0;
    g_easing.clear();
    keepFalls(there, cursor);

    for (const auto& [a, s] : there) {
        const Entity& e = a->e;
        const Live& live = a->live;
        if (!ENTITY::DOES_ENTITY_EXIST(e)) continue;
        const bool dead = ENTITY::IS_ENTITY_DEAD(e) != FALSE;
        if (g_bones && s.pose && g_falls.last(e) == nullptr) {
            g_easing[e] = {s.pose, kEaseSeconds, kEaseSeconds};
        }
        if (s.isObject) {
            if (live.repaired) ++mended;
        } else if (s.isVehicle) {
            if (s.rails) setRailSpeed(e, s.railSpeed);
            if (s.wheelCount > 0) world::writeWheels(e, s.wheels, s.wheelCount, true);
            doors += putDoors(e, s, nullptr);
            if (live.repaired && !s.dead) {
                FIRE::STOP_ENTITY_FIRE(e, TRUE, TRUE);
                FIRE::STOP_FIRE_IN_RANGE(s.pos, 5.0f);
                if (VEHICLE::GET_VEHICLE_ENGINE_HEALTH(e) < s.engine) VEHICLE::SET_VEHICLE_ENGINE_HEALTH(e, s.engine);
                if (VEHICLE::GET_VEHICLE_PETROL_TANK_HEALTH(e) < s.tank) VEHICLE::SET_VEHICLE_PETROL_TANK_HEALTH(e, s.tank);
                if (VEHICLE::GET_VEHICLE_BODY_HEALTH(e) < s.body) VEHICLE::SET_VEHICLE_BODY_HEALTH(e, s.body);
            }
            if (!s.dead && s.switches[0] != 0 && (live.repaired || !world::engineOn(e))) {
                g_noStart |= world::mendEngine(e, s.fuel);
                g_starts.push_back({e, s.fuel, 0.0});
            }
            for (int i = 0; i < kSwitches; ++i) {
                if (i == kLightsSwitch || s.dead || kSwitchDefs[i].read(e) == s.switches[i]) continue;
                kSwitchDefs[i].write(e, s.switches[i]);
                ++switched;
            }
            if (live.lit) world::setLights(e, s.switches[kLightsSwitch] != 0, false);
            if (live.repaired) {
                if (dead && !s.dead) ++stillWrecked;
                else ++fixed;
            }
        } else if (!s.dead && !dead) {
            if (ENTITY::GET_ENTITY_HEALTH(e) < s.health) heal(e, s.health);
            const int curPara = e == g_player ? PED::GET_PED_PARACHUTE_STATE(e) : -1;
            if (s.flying) {
                ENTITY::SET_ENTITY_COORDS_NO_OFFSET(e, s.pos, FALSE, FALSE, FALSE, 0.0f);
                const float hSpeed = std::sqrt(s.vel.x * s.vel.x + s.vel.y * s.vel.y);
                Vector3 dir = hSpeed > 0.5f ? Vector3{s.vel.x / hSpeed, s.vel.y / hSpeed, 0.0f}
                                            : ENTITY::GET_ENTITY_FORWARD_VECTOR(e);
                const float dLen = std::sqrt(dir.x * dir.x + dir.y * dir.y);
                if (dLen > 0.01f) { dir.x /= dLen; dir.y /= dLen; }
                else dir = Vector3{1.0f, 0.0f, 0.0f};
                const Vector3 dest{s.pos.x + dir.x * 60.0f, s.pos.y + dir.y * 60.0f, s.pos.z + 2.0f};
                vh::invoke<void>(0x6258DFBD29303D2Aull, e, std::clamp(hSpeed, 4.0f, 15.0f), dest, FALSE, FALSE);  // TASK_FLY_TO_COORD
                ENTITY::SET_ENTITY_VELOCITY(e, Vector3{s.vel.x, s.vel.y, std::max(s.vel.z, 0.5f)});
            } else if ((s.parachute == 1 || s.parachute == 2) && curPara < 1) {
                TASK::TASK_PARACHUTE(e, TRUE, TRUE);
                PED::FORCE_PED_TO_OPEN_PARACHUTE(e);
            } else if ((s.freeFall || s.parachute == 0) && curPara >= 1) {
                TASK::CLEAR_PED_TASKS_IMMEDIATELY(e, FALSE, FALSE);
            } else if (e != g_player) {
                if (live.revived) ++revived;
                if (resumePedTask(*a, s, cursor)) ++sent;
            }
        } else if (!s.dead) {
            ++stillDead;
        }

        if (s.vehicle.valid()) {
            if (!seated(e, s.vehicle)) ++unseated;
        } else if (!live.gameFrozen && !s.rails && !s.flying &&
                   g_falls.last(e) == nullptr && !(s.isObject && isStill(s))) {
            ENTITY::SET_ENTITY_VELOCITY(e, s.vel);
            if (s.isObject || s.isVehicle) {
                ENTITY::SET_ENTITY_ANGULAR_VELOCITY(e, Timeline::spinAt(*a->track, cursor));
            }
            if (s.isVehicle && std::hypot(s.vel.x, s.vel.y) > kCarMoves) g_push.push_back({e, s.vel});
        }
    }

    // Second pass: restore vehicle AI trees AFTER peds are seated/resumed.
    const Vehicle playerCar = PED::GET_VEHICLE_PED_IS_USING(g_player, FALSE);
    for (const auto& [a, s] : there) {
        const Entity& e = a->e;
        if (!s.isVehicle || s.dead || s.rails || a->live.reborn || e == playerCar ||
            !ENTITY::DOES_ENTITY_EXIST(e) || ENTITY::IS_ENTITY_DEAD(e)) {
            continue;
        }
        if (ENTITY::IS_ENTITY_A_MISSION_ENTITY(e) && !isKept(e)) continue;
        const float speed = std::hypot(s.vel.x, s.vel.y);
        const bool forceFresh = a->live.repaired || (speed > kCarMoves && distance(s.pos, here) < kFreshDrive);
        tasks::restoreVehicle(e, s.vehDoing, forceFresh);
        if (speed > kCarMoves) {
            const Vector3 fwd = ENTITY::GET_ENTITY_FORWARD_VECTOR(e);
            const float fwdSpeed = s.vel.x * fwd.x + s.vel.y * fwd.y;
            if (fwdSpeed > kCarMoves && fwdSpeed > 0.9f * speed && std::fabs(s.vel.z) < 2.0f) {
                VEHICLE::SET_VEHICLE_FORWARD_SPEED(e, fwdSpeed, FALSE);
            }
        }
    }

    for (const Reborn& r : kept) {
        if (!ENTITY::DOES_ENTITY_EXIST(r.car)) continue;
        const auto s = Timeline::at(*r.track, cursor);
        if (r.driver.valid() && ENTITY::DOES_ENTITY_EXIST(r.driver)) {
            if (!seated(r.driver, r.car)) PED::SET_PED_INTO_VEHICLE(r.driver, r.car, -1);
            VEHICLE::SET_VEHICLE_HANDBRAKE(r.car, FALSE);
            VEHICLE::SET_VEHICLE_ENGINE_ON(r.car, TRUE, TRUE, FALSE);
            const float speed = s ? std::hypot(s->vel.x, s->vel.y) : 0.0f;
            if (speed > kCarMoves) VEHICLE::SET_VEHICLE_FORWARD_SPEED(r.car, speed, FALSE);
            TASK::TASK_VEHICLE_DRIVE_WANDER(r.driver, r.car, std::max(speed, 12.0f), kDriveStyle, FALSE);
        }
        g_kept.emplace_back(r.car, r.driver);
    }

    for (const Entity& e : g_newcomers) {
        if (!ENTITY::DOES_ENTITY_EXIST(e) || ENTITY::IS_ENTITY_DEAD(e)) continue;
        const int slot = tasks::read(e, nullptr, false).slot;
        if (slot >= 0 && slot < 3) {
            TASK::CLEAR_PED_TASKS(e, TRUE, FALSE);
            ++g_forgot;
        }
        forgive(e);
    }
    g_newcomers.clear();

    g_deafUntil = cursor + kDeafSeconds;
    g_pushUntil = cursor + kPushSeconds;
    g_startUntil = cursor + kStartSeconds;

    bool calmNext = false;
    while (g_moments.size() > 1 && g_moments.back().t > cursor) g_moments.pop_back();
    if (!g_moments.empty()) {
        const Moment& then = g_moments.back();
        g_police = then.police;
        g_policeUntil = cursor + kPoliceHold;
        calmNext = g_policeOk && g_police && g_police->stars == 0 && g_police->records.empty();
        g_clothes = then.clothes;
        if (then.hours <= CLOCK::GET_CLOCK_HOURS()) {
            CLOCK::SET_CLOCK_TIME(then.hours, then.minutes, then.seconds, FALSE);
        }
    }

    const int statsUndone = g_stats ? stats::rewindTo(cursor) : 0;
    mem::logf("Rewind: end %.1f s back, revived %d (stillDead %d), fixed %d (stillWrecked %d), unseated %d, mended %d, tasks %d (%d held), doors %d, switches %d, stats %d, explosions %d, proj %d, marks %d, burns %d, kept %llu, forgot %d, forgave %d, apply %.2f ms (worst %.2f)",
              g_clock - cursor, revived, stillDead, fixed, stillWrecked, unseated,
              mended + g_staticMended, sent, tasks::held(),
              doors, switched, statsUndone, g_undone, g_projUndone, g_marksUndone, g_burnsUndone,
              static_cast<unsigned long long>(g_kept.size()), g_forgot, g_forgave,
              g_applyMs, g_worstApplyMs);
    g_forgot = 0;
    g_forgave = 0;

    g_active.clear();
    g_around.clear();
    g_brokenRefs.erase(
        std::remove_if(g_brokenRefs.begin(), g_brokenRefs.end(),
                       [&](const BrokenRef& b) { return b.t > cursor; }),
        g_brokenRefs.end());
    for (BrokenRef& br : g_brokenRefs) br.fixed = false;

    g_timeline.cut(cursor);
    for (const Reborn& r : kept) {
        g_timeline.rename(r.was, r.car);
        if (auto look = g_looks.extract(r.was); !look.empty()) {
            look.key() = r.car;
            g_looks.insert(std::move(look));
        }
    }
    g_clock = cursor;
    g_wipeUntil = cursor + kWipeSeconds;
    if (calmNext) {
        calm();
        g_letGoAt = cursor;
        g_watchUntil = cursor + kWatchSeconds;
    }
    g_effects.erase(
        std::remove_if(g_effects.begin(), g_effects.end(),
                       [&](const Seen& e) { return e.from > cursor; }),
        g_effects.end());
    for (Seen& e : g_effects) e.to = std::min(e.to, cursor);
    emitState(true);
}

void releaseAllMemory() {
    const size_t audioBytes = audio::allocatedBytes();
    const size_t particleBytes = g_smoke ? particles::stats().bytes : 0u;
    const size_t trackCount = g_timeline.tracks().size();

    g_timeline.clear();
    g_falls.clear();
    std::deque<Moment>().swap(g_moments);
    std::deque<Loadout>().swap(g_loadout);
    std::deque<BulletTrack>().swap(g_bullets);
    std::vector<GhostProj>().swap(g_ghosts);
    g_ghostRound.fetch_add(1u, std::memory_order_acq_rel);
    std::vector<BrokenRef>().swap(g_brokenRefs);
    std::vector<Hash>().swap(g_seenAmmoTypes);
    std::vector<Around>().swap(g_around);
    std::vector<Vector3>().swap(g_putOut);
    std::set<Entity, EntityOrder>().swap(g_whole);
    std::map<Entity, CarLook, EntityOrder>().swap(g_looks);
    std::vector<Reborn>().swap(g_reborn);
    std::vector<std::pair<Vehicle, Ped>>().swap(g_kept);
    std::vector<Entity>().swap(g_deaf);
    std::vector<Entity>().swap(g_newcomers);
    std::set<Entity, EntityOrder>().swap(g_hung);
    std::set<Entity, EntityOrder>().swap(g_heldProjs);
    std::vector<uint64_t>().swap(g_driverModels);
    std::vector<Active>().swap(g_active);
    std::map<Entity, Ease, EntityOrder>().swap(g_easing);
    std::vector<Push>().swap(g_push);
    std::vector<StartEngine>().swap(g_starts);
    g_police.reset();
    g_clothes.reset();
    std::set<Entity, EntityOrder>().swap(g_apart);
    std::deque<Shot>().swap(g_shots);
    std::vector<Seen>().swap(g_effects);

    g_objLooked = -1.0;
    g_recLooked = -1.0;
    g_closeTurn = 0;
    g_farTurn = 0;
    g_policeUntil = 0.0;
    g_watchUntil = 0.0;
    g_wipeUntil = 0.0;
    g_deafUntil = 0.0;
    g_pushUntil = 0.0;
    g_startUntil = 0.0;
    g_began = g_clock;
    g_cursor = g_clock;
    g_sampleMs = 0.0;
    g_worstMs = 0.0;
    g_applyMs = 0.0;
    g_worstApplyMs = 0.0;
    g_notCome = 0;
    g_strangers = 0;
    g_notComeLogged = 0;
    g_strangersLogged = 0;
    g_repairLogged = 0;
    g_forgot = 0;
    g_forgave = 0;
    g_noStart = 0;
    g_lastErr = "";

    police::forget();
    clothes::forget();
    audio::setEnabled(false);
    particles::setEnabled(false);
    explosions::setEnabled(false);
    poses::setEnabled(false);
    stats::setEnabled(false);
    world::setEnabled(false);

    mem::logf("Rewind: disabled — released memory (audio=%.2f MiB, particles=%.2f MiB, tracks=%llu)",
              static_cast<double>(audioBytes) / (1024.0 * 1024.0),
              static_cast<double>(particleBytes) / (1024.0 * 1024.0),
              static_cast<unsigned long long>(trackCount));
}

void applyEnabled(bool enabled) {
    if (enabled == g_cfg.enabled) return;
    if (!enabled) {
        g_cfg.enabled = false;
        g_enabled.store(false, std::memory_order_release);
        g_ipcHeld = false;
        g_key.store(false, std::memory_order_release);
        g_padHeld = 0.0;
        g_padCombo = false;
        g_padAlone = 0.0;
        g_comboAt = 1e18;
        // Restore any active rewind / transient world modifications before freeing buffers.
        letGo();
        hearAgain();
        giveBack(0.0f);
        endCalm();
        releaseAllMemory();
        return;
    }

    g_cfg.enabled = true;
    g_ipcHeld = false;
    g_key.store(false, std::memory_order_release);
    g_objLooked = -1.0;
    g_recLooked = -1.0;
    g_closeTurn = 0;
    g_farTurn = 0;
    g_began = g_clock;
    g_cursor = g_clock;
    g_lastErr = "";
    audio::setEnabled(true);
    particles::setEnabled(true);
    explosions::setEnabled(true);
    poses::setEnabled(true);
    stats::setEnabled(true);
    world::setEnabled(true);
    g_enabled.store(true, std::memory_order_release);
    mem::logf("Rewind: enabled — subsystems re-armed (fresh history)");
}

void processCmdQueue() {
    std::deque<Cmd> local;
    {
        mem::CritGuard lock(g_cmdLock);
        local.swap(g_cmdQueue);
    }
    for (const Cmd& c : local) {
        switch (c.kind) {
            case CmdKind::Ping:
                emitReady();
                emitState(true);
                break;
            case CmdKind::Start:
                if (c.hasSpeed) g_cfg.speedMult = clampSpeed(c.speed);
                if (c.hasHorizon) {
                    g_cfg.horizonS = clampHorizon(c.horizonS);
                    trimToHorizon();
                }
                if (g_cfg.enabled) g_ipcHeld = true;
                break;
            case CmdKind::Stop:
                g_ipcHeld = false;
                break;
            case CmdKind::Speed:
                if (c.hasSpeed) g_cfg.speedMult = clampSpeed(c.speed);
                emitState(true);
                break;
            case CmdKind::Config:
                if (c.hasSpeed) g_cfg.speedMult = clampSpeed(c.speed);
                if (c.hasHorizon) {
                    g_cfg.horizonS = clampHorizon(c.horizonS);
                    trimToHorizon();
                }
                if (c.hasStandaloneInput) {
                    g_cfg.standaloneInput = c.standaloneInput;
                    g_standaloneInput.store(c.standaloneInput, std::memory_order_release);
                }
                if (c.hasEnabled) {
                    applyEnabled(c.enabled);
                }
                if (c.hasAudio) g_cfg.audioEnabled = c.audio;
                if (c.hasCamera) g_cfg.cameraEnabled = c.camera;
                emitState(true);
                break;
            case CmdKind::Reset:
                g_ipcHeld = false;
                letGo();
                g_active.clear();
                clearAllHistory();
                g_lastErr = "";
                emitState(true);
                break;
            case CmdKind::Panic:
                g_ipcHeld = false;
                g_key.store(false, std::memory_order_release);
                letGo();
                hearAgain();
                endCalm();
                g_active.clear();
                g_lastErr = "";
                emitState(true);
                break;
            case CmdKind::None:
                break;
        }
    }
}

}  // namespace

// ---- Public JSON codec ----

bool parseCmdJson(const char* json, size_t maxLen, Cmd& out) noexcept {
    out = Cmd{};
    if (json == nullptr || maxLen == 0) return false;
    size_t len = 0;
    while (len < maxLen && json[len] != '\0') ++len;
    if (len == 0 || len == maxLen) return false;

    JsonCur c{json, len, 0};
    jSkipWs(c);
    if (c.pos >= c.len || c.s[c.pos] != '{') return false;
    ++c.pos;
    jSkipWs(c);
    if (c.pos < c.len && c.s[c.pos] == '}') return false;

    char cmdStr[32]{};
    bool hasCmd = false;
    for (;;) {
        char key[32]{};
        if (!jParseString(c, key, sizeof(key), true)) return false;
        jSkipWs(c);
        if (c.pos >= c.len || c.s[c.pos] != ':') return false;
        ++c.pos;
        jSkipWs(c);

        if (std::strcmp(key, "cmd") == 0) {
            if (!jParseString(c, cmdStr, sizeof(cmdStr), true)) return false;
            hasCmd = true;
        } else if (std::strcmp(key, "speed") == 0) {
            double v = 1.0;
            if (!jParseNumber(c, v)) return false;
            out.hasSpeed = true;
            out.speed = clampSpeed(v);
        } else if (std::strcmp(key, "horizon_s") == 0) {
            double v = kDefaultHorizonS;
            if (!jParseNumber(c, v)) return false;
            out.hasHorizon = true;
            out.horizonS = clampHorizon(v);
        } else if (std::strcmp(key, "standalone_input") == 0) {
            bool b = true;
            if (!jParseBool(c, b)) return false;
            out.hasStandaloneInput = true;
            out.standaloneInput = b;
        } else if (std::strcmp(key, "enabled") == 0) {
            bool b = true;
            if (!jParseBool(c, b)) return false;
            out.hasEnabled = true;
            out.enabled = b;
        } else if (std::strcmp(key, "audio") == 0) {
            bool b = true;
            if (!jParseBool(c, b)) return false;
            out.hasAudio = true;
            out.audio = b;
        } else if (std::strcmp(key, "camera") == 0) {
            bool b = true;
            if (!jParseBool(c, b)) return false;
            out.hasCamera = true;
            out.camera = b;
        } else {
            if (!jSkipValue(c, 1)) return false;
        }

        jSkipWs(c);
        if (c.pos >= c.len) return false;
        if (c.s[c.pos] == '}') {
            ++c.pos;
            break;
        }
        if (c.s[c.pos] != ',') return false;
        ++c.pos;
    }

    jSkipWs(c);
    if (c.pos != c.len || !hasCmd) return false;

    if (std::strcmp(cmdStr, "ping") == 0) out.kind = CmdKind::Ping;
    else if (std::strcmp(cmdStr, "start") == 0) out.kind = CmdKind::Start;
    else if (std::strcmp(cmdStr, "stop") == 0) out.kind = CmdKind::Stop;
    else if (std::strcmp(cmdStr, "speed") == 0) out.kind = CmdKind::Speed;
    else if (std::strcmp(cmdStr, "config") == 0) out.kind = CmdKind::Config;
    else if (std::strcmp(cmdStr, "reset") == 0) out.kind = CmdKind::Reset;
    else if (std::strcmp(cmdStr, "panic") == 0) out.kind = CmdKind::Panic;
    else return false;

    return true;
}

size_t formatReadyJson(const ReadyInfo& info, char* out, size_t cap) noexcept {
    if (out == nullptr || cap == 0) return 0;
    const int n = std::snprintf(
        out, cap,
        "{\"ver\":%d,\"build\":%d,\"supported\":%s,"
        "\"audio\":%s,\"explosions\":%s,\"particles\":%s,"
        "\"poses\":%s,\"world\":%s,\"tasks\":%s,"
        "\"police\":%s,\"clothes\":%s,\"stats\":%s}",
        info.ver,
        info.build,
        info.supported ? "true" : "false",
        info.audio ? "true" : "false",
        info.explosions ? "true" : "false",
        info.particles ? "true" : "false",
        info.poses ? "true" : "false",
        info.world ? "true" : "false",
        info.tasks ? "true" : "false",
        info.police ? "true" : "false",
        info.clothes ? "true" : "false",
        info.stats ? "true" : "false");
    if (n <= 0 || static_cast<size_t>(n) >= cap) {
        out[0] = '\0';
        return 0;
    }
    return static_cast<size_t>(n);
}

size_t formatStateJson(const StateTelemetry& st, char* out, size_t cap) noexcept {
    if (out == nullptr || cap == 0) return 0;
    const int prefixLen = std::snprintf(
        out, cap,
        "{\"rewinding\":%s,\"active\":%d,\"tracks\":%d,"
        "\"span_s\":%.3f,\"cursor_age_s\":%.3f,\"speed\":%.3f,"
        "\"reborn\":%d,\"ghosts\":%d,\"explosions\":%d,"
        "\"particles\":%d,\"audio_s\":%.3f,\"err\":\"",
        st.rewinding ? "true" : "false",
        st.active,
        st.tracks,
        std::isfinite(st.spanS) ? st.spanS : 0.0,
        std::isfinite(st.cursorAgeS) ? st.cursorAgeS : 0.0,
        std::isfinite(st.speed) ? st.speed : 1.0,
        st.reborn,
        st.ghosts,
        st.explosions,
        st.particles,
        std::isfinite(st.audioS) ? st.audioS : 0.0);
    if (prefixLen <= 0 || static_cast<size_t>(prefixLen) + 3 >= cap) {
        out[0] = '\0';
        return 0;
    }
    size_t pos = static_cast<size_t>(prefixLen);
    if (!jAppendEscaped(st.err, out, cap - 2, pos)) {
        out[0] = '\0';
        return 0;
    }
    if (pos + 2 >= cap) {
        out[0] = '\0';
        return 0;
    }
    out[pos++] = '"';
    out[pos++] = '}';
    out[pos] = '\0';
    return pos;
}

// ---- Script fibers & lifecycle ----

void onKey(DWORD key, WORD, BYTE, BOOL, BOOL, BOOL, BOOL isUp) {
    if (key == VK_NEXT && g_enabled.load(std::memory_order_acquire) &&
        g_standaloneInput.load(std::memory_order_acquire)) {
        g_key.store(isUp == FALSE, std::memory_order_release);
    }
}

void makeGhosts() {
    while (!g_unloading.load(std::memory_order_acquire)) {
        vh::wait(0);
        if (!g_rewinding.load(std::memory_order_acquire)) continue;
        for (size_t i = 0; i < g_ghosts.size(); ++i) {
            if (g_ghosts[i].asked || g_ghosts[i].track == nullptr || g_ghosts[i].track->empty()) continue;
            g_ghosts[i].asked = true;
            const unsigned round = g_ghostRound.load(std::memory_order_acquire);
            const State& last = g_ghosts[i].track->back();
            Object obj{};
            const bool made = vh::spawnObject(last.modelKey, last.pos, &obj) != FALSE && obj.valid();
            if (made) {
                ENTITY::SET_ENTITY_COLLISION(obj, FALSE, FALSE, FALSE);
                ENTITY::FREEZE_ENTITY_POSITION(obj, TRUE);
                ENTITY::SET_ENTITY_VISIBLE(obj, FALSE);
            }
            if (round != g_ghostRound.load(std::memory_order_acquire) ||
                g_unloading.load(std::memory_order_acquire)) {
                if (made) ENTITY::DELETE_ENTITY(&obj);
                break;
            }
            g_ghosts[i].obj = obj;
            g_ghosts[i].failed = !made;
        }
    }
}

void makeCars() {
    while (!g_unloading.load(std::memory_order_acquire)) {
        vh::wait(0);
        if (!g_rewinding.load(std::memory_order_acquire)) continue;
        const size_t alive = static_cast<size_t>(std::count_if(
            g_reborn.begin(), g_reborn.end(),
            [](const Reborn& r) { return !r.over && r.car.valid(); }));
        if (alive + g_kept.size() >= kMostReborn) continue;
        const auto next = std::find_if(g_reborn.begin(), g_reborn.end(), [](const Reborn& r) {
            return !r.asked && !r.over && r.from < g_cursor - kEarlySpawn;
        });
        if (next == g_reborn.end()) continue;
        const size_t i = static_cast<size_t>(next - g_reborn.begin());
        next->asked = true;
        const auto its = g_looks.find(next->was);
        if (its == g_looks.end() || next->track == nullptr || next->track->empty()) continue;
        const CarLook look = its->second;
        const Timeline::Track* const track = next->track;
        const unsigned round = g_ghostRound.load(std::memory_order_acquire);
        const Vector3 at = track->back().pos;
        Vehicle made{};
        const bool ok = vh::spawnVehicle(look.model, Vector3{at.x, at.y, at.z - 40.0f},
                                         track->back().rot.z * 57.29578f, &made) != FALSE &&
                        made.valid();
        if (round != g_ghostRound.load(std::memory_order_acquire) ||
            !g_rewinding.load(std::memory_order_acquire) ||
            g_unloading.load(std::memory_order_acquire)) {
            if (ok) removeEntity(made);
            continue;
        }
        if (!ok) {
            for (Reborn& r : g_reborn) r.asked = true;
            mem::logf("Rewind: a car could not be respawned; skipping remaining");
            continue;
        }
        ENTITY::FREEZE_ENTITY_POSITION(made, TRUE);
        world::dress(made, look.parts);
        if (round != g_ghostRound.load(std::memory_order_acquire) ||
            !g_rewinding.load(std::memory_order_acquire) ||
            g_unloading.load(std::memory_order_acquire)) {
            removeEntity(made);
            continue;
        }
        g_reborn[i].car = made;
        Active a;
        a.e = made;
        a.track = track;
        a.live.isVehicle = true;
        a.live.reborn = true;
        a.live.frozen = true;
        readDamage(made, a.live.damage);
        a.live.dents = a.live.damage.body;
        g_active.insert(g_active.begin(), std::move(a));
    }
}

void makeDrivers() {
    while (!g_unloading.load(std::memory_order_acquire)) {
        vh::wait(0);
        if (!g_rewinding.load(std::memory_order_acquire)) continue;
        const auto next = std::find_if(g_reborn.begin(), g_reborn.end(), [](const Reborn& r) {
            return r.car.valid() && !r.askedDriver && !r.over;
        });
        if (next == g_reborn.end()) continue;
        const size_t i = static_cast<size_t>(next - g_reborn.begin());
        next->askedDriver = true;
        const auto its = g_looks.find(next->was);
        if (its == g_looks.end() || next->track == nullptr || next->track->empty()) continue;
        if (its->second.driver == 0 && g_driverModels.empty()) continue;
        const unsigned round = g_ghostRound.load(std::memory_order_acquire);
        const Vector3 at = next->track->back().pos;
        const uint64_t model = its->second.driver != 0
                                   ? its->second.driver
                                   : g_driverModels[i % g_driverModels.size()];
        Ped made{};
        const bool ok = vh::spawnPed(model, Vector3{at.x, at.y, at.z - 40.0f}, 0.0f, &made) != FALSE &&
                        made.valid();
        if (!ok) {
            mem::logf("Rewind: a driver could not be respawned");
            continue;
        }
        if (round != g_ghostRound.load(std::memory_order_acquire) ||
            !g_rewinding.load(std::memory_order_acquire) ||
            g_reborn[i].over ||
            g_unloading.load(std::memory_order_acquire)) {
            removeEntity(made);
            continue;
        }
        PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(made, TRUE);
        g_deaf.push_back(made);
        PED::SET_PED_INTO_VEHICLE(made, g_reborn[i].car, -1);
        g_reborn[i].driver = made;
    }
}

void unload() {
    g_unloading.store(true, std::memory_order_release);
    unsubscribeIpc();
    letGo();
    hearAgain();
    giveBack(0.0f);
    endCalm();
    if (g_cam >= 0 && CAM::DOES_CAM_EXIST(g_cam)) {
        CAM::DESTROY_CAM(g_cam, FALSE);
        g_cam = -1;
    }
    stats::uninstall();
    audio::uninstall();
    explosions::uninstall();
    particles::uninstall();
    poses::uninstall();
    clothes::uninstall();
    police::uninstall();
    world::uninstall();
    mem::shutdownVeh();
    g_active.clear();
    g_falls.clear();
    g_timeline.clear();
}

void scriptMain() {
    g_supported = mem::isBuildSupported();
    if (g_supported) {
        g_bones = poses::install();
        g_smoke = particles::install();
        g_policeOk = police::install();
        g_clothesOk = clothes::install();
        g_blasts = explosions::install();
        g_worldHook = world::install();
        g_audio = audio::install();
        g_stats = stats::install();
    }

    g_ready.ver = kIpcVersion;
    g_ready.build = vh::kSupportedBuild;
    g_ready.supported = g_supported;
    g_ready.audio = g_audio;
    g_ready.explosions = g_blasts;
    g_ready.particles = g_smoke;
    g_ready.poses = g_bones;
    g_ready.world = g_worldHook;
    g_ready.tasks = g_supported;
    g_ready.police = g_policeOk;
    g_ready.clothes = g_clothesOk;
    g_ready.stats = g_stats;

    subscribeIpc();
    emitReady();

    mem::logf("RewindVI_Rewind: loaded build=%d supported=%d holdGamePad=%d bones=%d smoke=%d blasts=%d world=%d audio=%d stats=%d police=%d clothes=%d",
              vh::kSupportedBuild, g_supported ? 1 : 0, vh::hasHoldGamePad() ? 1 : 0,
              g_bones ? 1 : 0, g_smoke ? 1 : 0, g_blasts ? 1 : 0, g_worldHook ? 1 : 0,
              g_audio ? 1 : 0, g_stats ? 1 : 0, g_policeOk ? 1 : 0, g_clothesOk ? 1 : 0);

    double last = nowSeconds();
    double cursor = 0.0;
    double gaveBack = 0.0;

    while (!g_unloading.load(std::memory_order_acquire)) {
        vh::wait(0);
        const double t = nowSeconds();
        const double dt = std::clamp(t - last, 0.0, 0.1);
        last = t;

        processCmdQueue();
        if (!g_cfg.enabled) {
            g_ipcHeld = false;
            g_padHeld = 0.0;
            g_padCombo = false;
            g_padAlone = 0.0;
            emitState(false);
            continue;
        }

        const Ped me = PLAYER::PLAYER_PED_ID();
        const bool unfit = !me.valid() || ENTITY::IS_ENTITY_DEAD(me) || CAM::IS_SCREEN_FADED_OUT();
        if (unfit || me != g_player) {
            g_ipcHeld = false;
            letGo();
            g_active.clear();
            clearAllHistory();
            g_policeUntil = 0.0;
            endCalm();
            g_watchUntil = 0.0;
            g_wipeUntil = 0.0;
            g_starts.clear();
            g_clothes = nullptr;
            g_player = me;
            emitState(false);
            if (unfit) continue;
        }

        const bool held = inputsHeld(dt);
        if (!g_rewinding.load(std::memory_order_acquire)) {
            g_clock += dt;
            if (g_smoke) particles::clock(g_clock);
            world::watchBurns(g_clock);
            if (g_blasts) explosions::clock(g_clock);
            if (g_stats) stats::clock(g_clock);
            easePoses(dt);
            playFalls();
            pushOn();
            startEngines();
            if (!g_deaf.empty()) {
                EVENT::REMOVE_ALL_SHOCKING_EVENTS(FALSE);
                if (g_clock >= g_deafUntil) hearAgain();
            }
            if (t - gaveBack > 1.0) {
                giveBack(kKeepBack);
                gaveBack = t;
            }
            if (g_clock < g_policeUntil) goPolice(g_police);
            watchPolice();
            if (g_clock < g_wipeUntil) wipeMarks();
            if (g_clothesOk && g_clothes && clothes::goTo(g_player, *g_clothes, t)) g_clothes = nullptr;
            if (g_bones) poses::show();
            record();
            emitState(false);
            if (!held || g_clock - oldestTime() < 0.2) continue;
            startRewind();
            cursor = g_clock;
            last = nowSeconds();
            continue;
        }

        if (!held) {
            apply(cursor, true);
            finishRewind(cursor);
            last = nowSeconds();
            continue;
        }

        cursor = std::max(cursor - dt * g_cfg.speedMult, oldestTime());
        if (g_bones) poses::clothTime(kWorldSpeed);
        MISC::SET_TIME_SCALE(kWorldSpeed);
        if (g_smoke) particles::clock(g_clock);
        if (g_blasts) explosions::clock(g_clock);
        apply(cursor);
        emitState(false);
    }
}

void onDllAttach(HMODULE module) noexcept {
    g_module = module;
    if (vh::init(module)) {
        vh::scriptRegister(module, scriptMain);
        vh::scriptRegisterAdditionalThread(module, makeGhosts);
        for (int i = 0; i < 4; ++i) {
            vh::scriptRegisterAdditionalThread(module, makeCars);
        }
        for (int i = 0; i < 4; ++i) {
            vh::scriptRegisterAdditionalThread(module, makeDrivers);
        }
        vh::unloadHandlerRegister(module, unload);
        vh::keyboardHandlerRegister(onKey);
    }
}

void onDllDetach(HMODULE module) noexcept {
    g_unloading.store(true, std::memory_order_release);
    unsubscribeIpc();
    world::uninstall();
    poses::uninstall();
    particles::uninstall();
    explosions::uninstall();
    audio::uninstall();
    stats::uninstall();
    police::uninstall();
    clothes::uninstall();
    mem::shutdownVeh();
    vh::keyboardHandlerUnregister(onKey);
    tasks::abandon();
    vh::scriptUnregister(module);
}

}  // namespace rw::main

#ifndef RW_UNIT_TEST
extern "C" BOOL APIENTRY DllMain(HMODULE module, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(module);
        rw::main::onDllAttach(module);
    } else if (reason == DLL_PROCESS_DETACH) {
        rw::main::onDllDetach(module);
    }
    return TRUE;
}
#endif
