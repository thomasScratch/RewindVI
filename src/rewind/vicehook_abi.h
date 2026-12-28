// Dynamic ViceHook ABI loader for MinGW-w64 (no MSVC ViceHook.lib linkage).
// Supports ViceHook 0.28.1+ with graceful nullable pointers for 0.29.2+/0.31.0+ exports.
// SDK struct layouts & signatures match ViceHook SDK (MIT, SDK/inc/main.h, types.h, nativecaller.h).
#pragma once

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <type_traits>

namespace rw {

#ifndef RW_BASIC_TYPES_DEFINED
#define RW_BASIC_TYPES_DEFINED

using Any = uint64_t;
using Hash = uint32_t;

#pragma pack(push, 1)
struct Entity {
    uint64_t a = 0;
    uint64_t b = 0;

    bool valid() const noexcept { return a != 0 || b != 0; }
    bool operator==(const Entity& o) const noexcept { return a == o.a && b == o.b; }
    bool operator!=(const Entity& o) const noexcept { return !(*this == o); }
    bool operator<(const Entity& o) const noexcept { return a != o.a ? a < o.a : b < o.b; }
};

using Ped = Entity;
using Vehicle = Entity;
using Object = Entity;

struct Vector3 {
    float x = 0.0f;
    float y = 0.0f;
    float z = 0.0f;
    float _w = 0.0f;
};
#pragma pack(pop)

static_assert(sizeof(Entity) == 16, "Entity must match ViceHook 2-cell ABI (16 bytes)");
static_assert(sizeof(Vector3) == 16, "Vector3 must match ViceHook 2-cell ABI (16 bytes)");

#endif  // RW_BASIC_TYPES_DEFINED

namespace vh {

using rw::Any;
using rw::Entity;
using rw::Hash;
using rw::Object;
using rw::Ped;
using rw::Vector3;
using rw::Vehicle;

constexpr int kSupportedBuild = 1794606036;  // Xbox Series 1.0.2.1 PE timestamp

constexpr int kWorldPeds = 0;
constexpr int kWorldVehicles = 1;
constexpr int kWorldObjects = 2;
constexpr int kWorldPickups = 3;

enum WorldKind : int {
    WorldPeds = kWorldPeds,
    WorldVehicles = kWorldVehicles,
    WorldObjects = kWorldObjects,
    WorldPickups = kWorldPickups,
};

constexpr uint32_t kBlockKeyboard = 1u;
constexpr uint32_t kBlockPadNav = 2u;
constexpr uint32_t kBlockMouse = 4u;
constexpr uint32_t kBlockMousePointer = 8u;

// Optional ViceHook 0.31.0+ holdGamePad extra masks (combined with XINPUT_GAMEPAD_* bits).
constexpr uint32_t kPadMaskLT = 0x10000u;
constexpr uint32_t kPadMaskRT = 0x20000u;
constexpr uint32_t kPadMaskLeftStick = 0x40000u;
constexpr uint32_t kPadMaskRightStick = 0x80000u;

constexpr int kPadXbox = 1;
constexpr int kPadPlayStation = 2;
constexpr int kPadOther = 3;

constexpr int kItemAction = 0;
constexpr int kItemToggle = 1;
constexpr int kItemChoice = 2;
constexpr int kItemSlider = 3;
constexpr int kItemLink = 4;
constexpr int kItemInfo = 5;

#pragma pack(push, 1)
struct PadState {
    uint16_t buttons = 0;
    uint8_t leftTrigger = 0;
    uint8_t rightTrigger = 0;
    int16_t thumbLX = 0;
    int16_t thumbLY = 0;
    int16_t thumbRX = 0;
    int16_t thumbRY = 0;
};
static_assert(sizeof(PadState) == 12, "PadState must match VhPad (12 bytes)");

struct WornPiece {
    uint32_t item = 0;
    uint32_t category = 0;
};
static_assert(sizeof(WornPiece) == 8, "WornPiece must match VhWornPiece (8 bytes)");

struct WornKey {
    uint32_t item = 0;
    uint32_t category = 0;
    uint8_t key[12] = {};
    uint32_t hasKey = 0;
};
static_assert(sizeof(WornKey) == 24, "WornKey must match VhWornKey (24 bytes)");

struct WheelInfo {
    float radius = 0.0f;
    float rotationSpeed = 0.0f;
    float load = 0.0f;
    float driveShare = 0.0f;
    uint32_t driven = 0;
};
static_assert(sizeof(WheelInfo) == 20, "WheelInfo must match VhWheel (20 bytes)");

struct AmmoInfo {
    uint32_t weapon = 0;
    int32_t magazineSize = 0;
    int32_t rounds = 0;
    int32_t total = 0;
};
static_assert(sizeof(AmmoInfo) == 16, "AmmoInfo must match VhAmmo (16 bytes)");
#pragma pack(pop)

using ScriptMain = void (*)();
using UnloadHandler = void (*)();
using KeyboardHandler = void (*)(DWORD key, WORD repeats, BYTE scanCode, BOOL isExtended,
                                 BOOL isWithAlt, BOOL wasDownBefore, BOOL isUpNow);
using EventHandler = void (*)(const char* name, const char* json, void* ctx);
using MenuCallback = void (*)(int page, int item, int value, void* ctx);

struct MenuItem {
    uint32_t size = sizeof(MenuItem);
    int kind = 0;
    const char* label = nullptr;
    const char* options = nullptr;
    int value = 0;
    int min = 0;
    int max = 0;
    int step = 0;
    int link = 0;
    MenuCallback callback = nullptr;
    void* ctx = nullptr;
};

struct Api {
    // Scripts & lifecycle
    void (*scriptRegister)(HMODULE module, ScriptMain main) = nullptr;
    void (*scriptRegisterAdditionalThread)(HMODULE module, ScriptMain main) = nullptr;
    void (*scriptUnregister)(HMODULE module) = nullptr;
    void (*scriptWait)(DWORD ms) = nullptr;
    void (*unloadHandlerRegister)(HMODULE module, UnloadHandler handler) = nullptr;

    // Natives
    BOOL (*nativeExists)(uint64_t id) = nullptr;
    void (*nativeInit)(uint64_t id) = nullptr;
    void (*nativePush64)(uint64_t cell) = nullptr;
    uint64_t* (*nativeCall)() = nullptr;

    // Input
    void (*keyboardHandlerRegister)(KeyboardHandler handler) = nullptr;
    void (*keyboardHandlerUnregister)(KeyboardHandler handler) = nullptr;
    void (*blockGameInput)(uint32_t what) = nullptr;
    void (*blockGameKey)(int vk) = nullptr;
    BOOL (*getPadState)(PadState* out) = nullptr;
    int (*getPadKind)() = nullptr;
    BOOL (*holdGamePad)(HMODULE module, const char* owner, uint32_t mask) = nullptr;  // 0.31.0+

    // Overlay
    void (*drawRect)(float x, float y, float w, float h, uint32_t rgba) = nullptr;
    void (*drawLine)(float x1, float y1, float x2, float y2, float width, uint32_t rgba) = nullptr;
    void (*drawText)(const char* utf8, float x, float y, float size, uint32_t rgba, int align) = nullptr;
    void (*drawTextFont)(const char* utf8, float x, float y, float size, uint32_t rgba, int align, int font) = nullptr;
    float (*getTextWidth)(const char* utf8, float size) = nullptr;
    void (*showNotification)(const char* utf8) = nullptr;

    // Game build, memory & hooks
    uint32_t (*getGameVersion)() = nullptr;
    int (*getGameBuildName)(char* out, int cap) = nullptr;
    int (*getHookFeature)(const char* name) = nullptr;
    uint32_t (*getHookVersion)() = nullptr;
    void (*logLine)(const char* utf8) = nullptr;
    void* (*getGameBase)() = nullptr;
    void* (*getGameImage)(size_t* size) = nullptr;
    BOOL (*memRead)(const void* address, void* out, size_t size) = nullptr;
    BOOL (*memWrite)(void* address, const void* in, size_t size) = nullptr;
    int (*hookInstall)(HMODULE module, void* target, void* detour, void** original,
                       const void* expected, int expectedSize) = nullptr;
    BOOL (*hookRemove)(int id) = nullptr;
    void* (*patternFind)(const char* pattern, int* count) = nullptr;

    // World & spawning
    int (*worldGetAll)(int kind, Entity* out, int cap) = nullptr;
    BOOL (*poolCapacity)(int kind, int* used, int* max) = nullptr;
    BOOL (*scriptSpawnCount)(int kind, int* count, int* limit) = nullptr;
    BOOL (*spawnObject)(uint64_t modelKey, Vector3 pos, Object* out) = nullptr;
    BOOL (*spawnVehicle)(uint64_t modelKey, Vector3 pos, float heading, Vehicle* out) = nullptr;
    BOOL (*spawnPed)(uint64_t modelKey, Vector3 pos, float heading, Ped* out) = nullptr;

    // Vehicle parts & wheels
    int (*getVehicleParts)(Vehicle vehicle, uint32_t* out, int cap) = nullptr;
    BOOL (*addVehiclePart)(Vehicle vehicle, uint32_t part) = nullptr;
    BOOL (*removeVehiclePart)(Vehicle vehicle, uint32_t part) = nullptr;
    int (*vehicleWheels)(Ped vehicle, WheelInfo* out, int cap) = nullptr;  // 0.29.2+

    // Named game fields
    int (*gameFieldInfo)(const char* name, char* out, int cap) = nullptr;
    BOOL (*gameFieldGet)(Entity e, const char* name, double* value) = nullptr;
    BOOL (*gameFieldSet)(Entity e, const char* name, double value) = nullptr;

    // Outfits, worn pieces & ammo
    uint32_t (*outfitSave)(Ped ped) = nullptr;
    BOOL (*outfitApply)(Ped ped, uint32_t outfit) = nullptr;
    void (*outfitRelease)(uint32_t outfit) = nullptr;
    int (*pedWorn)(Ped ped, WornPiece* out, int cap) = nullptr;
    BOOL (*pedWornRemove)(Ped ped, uint32_t item) = nullptr;
    BOOL (*pedWornRemoveCategories)(Ped ped, const uint32_t* categories, int count) = nullptr;
    int (*pedWornKeys)(Ped ped, WornKey* out, int cap) = nullptr;    // 0.29.2+
    BOOL (*pedWornEquip)(Ped ped, const uint8_t* key) = nullptr;     // 0.29.2+
    int (*pedAmmo)(Ped ped, AmmoInfo* out, int cap) = nullptr;       // 0.29.2+
    BOOL (*pedAmmoSet)(Ped ped, uint32_t weapon, int rounds, int total) = nullptr;  // 0.29.2+

    // Events & menu registry
    int (*eventSubscribe)(HMODULE module, const char* name, EventHandler handler, void* ctx) = nullptr;
    BOOL (*eventUnsubscribe)(int id) = nullptr;
    BOOL (*eventEmit)(const char* name, const char* json) = nullptr;
    int (*menuPageAdd)(HMODULE module, const char* title) = nullptr;
    int (*menuItemAdd)(int page, const MenuItem* item) = nullptr;
    BOOL (*menuItemSet)(int page, int item, int value) = nullptr;
    BOOL (*menuPageOpen)(int page) = nullptr;
};

inline Api& api() noexcept {
    static Api g_api{};
    return g_api;
}

inline HMODULE& selfModule() noexcept {
    static HMODULE g_self = nullptr;
    return g_self;
}

inline bool& initializedFlag() noexcept {
    static bool g_initialized = false;
    return g_initialized;
}

namespace detail {
template <typename Fn>
inline void loadProc(HMODULE mod, const char* name, Fn& out) noexcept {
    out = reinterpret_cast<Fn>(reinterpret_cast<void*>(GetProcAddress(mod, name)));
}
}  // namespace detail

inline bool init(HMODULE self = nullptr) noexcept {
    if (self != nullptr) {
        selfModule() = self;
    }
    HMODULE mod = GetModuleHandleW(L"ViceHook.dll");
    if (mod == nullptr) {
        initializedFlag() = false;
        return false;
    }

    Api loaded{};
    detail::loadProc(mod, "scriptRegister", loaded.scriptRegister);
    detail::loadProc(mod, "scriptRegisterAdditionalThread", loaded.scriptRegisterAdditionalThread);
    detail::loadProc(mod, "scriptUnregister", loaded.scriptUnregister);
    detail::loadProc(mod, "scriptWait", loaded.scriptWait);
    detail::loadProc(mod, "unloadHandlerRegister", loaded.unloadHandlerRegister);

    detail::loadProc(mod, "nativeExists", loaded.nativeExists);
    detail::loadProc(mod, "nativeInit", loaded.nativeInit);
    detail::loadProc(mod, "nativePush64", loaded.nativePush64);
    detail::loadProc(mod, "nativeCall", loaded.nativeCall);

    detail::loadProc(mod, "keyboardHandlerRegister", loaded.keyboardHandlerRegister);
    detail::loadProc(mod, "keyboardHandlerUnregister", loaded.keyboardHandlerUnregister);
    detail::loadProc(mod, "blockGameInput", loaded.blockGameInput);
    detail::loadProc(mod, "blockGameKey", loaded.blockGameKey);
    detail::loadProc(mod, "getPadState", loaded.getPadState);
    detail::loadProc(mod, "getPadKind", loaded.getPadKind);
    detail::loadProc(mod, "holdGamePad", loaded.holdGamePad);

    detail::loadProc(mod, "drawRect", loaded.drawRect);
    detail::loadProc(mod, "drawLine", loaded.drawLine);
    detail::loadProc(mod, "drawText", loaded.drawText);
    detail::loadProc(mod, "drawTextFont", loaded.drawTextFont);
    detail::loadProc(mod, "getTextWidth", loaded.getTextWidth);
    detail::loadProc(mod, "showNotification", loaded.showNotification);

    detail::loadProc(mod, "getGameVersion", loaded.getGameVersion);
    detail::loadProc(mod, "getGameBuildName", loaded.getGameBuildName);
    detail::loadProc(mod, "getHookFeature", loaded.getHookFeature);
    detail::loadProc(mod, "getHookVersion", loaded.getHookVersion);
    detail::loadProc(mod, "logLine", loaded.logLine);
    detail::loadProc(mod, "getGameBase", loaded.getGameBase);
    detail::loadProc(mod, "getGameImage", loaded.getGameImage);
    detail::loadProc(mod, "memRead", loaded.memRead);
    detail::loadProc(mod, "memWrite", loaded.memWrite);
    detail::loadProc(mod, "hookInstall", loaded.hookInstall);
    detail::loadProc(mod, "hookRemove", loaded.hookRemove);
    detail::loadProc(mod, "patternFind", loaded.patternFind);

    detail::loadProc(mod, "worldGetAll", loaded.worldGetAll);
    detail::loadProc(mod, "poolCapacity", loaded.poolCapacity);
    detail::loadProc(mod, "scriptSpawnCount", loaded.scriptSpawnCount);
    detail::loadProc(mod, "spawnObject", loaded.spawnObject);
    detail::loadProc(mod, "spawnVehicle", loaded.spawnVehicle);
    detail::loadProc(mod, "spawnPed", loaded.spawnPed);

    detail::loadProc(mod, "getVehicleParts", loaded.getVehicleParts);
    detail::loadProc(mod, "addVehiclePart", loaded.addVehiclePart);
    detail::loadProc(mod, "removeVehiclePart", loaded.removeVehiclePart);
    detail::loadProc(mod, "vehicleWheels", loaded.vehicleWheels);

    detail::loadProc(mod, "gameFieldInfo", loaded.gameFieldInfo);
    detail::loadProc(mod, "gameFieldGet", loaded.gameFieldGet);
    detail::loadProc(mod, "gameFieldSet", loaded.gameFieldSet);

    detail::loadProc(mod, "outfitSave", loaded.outfitSave);
    detail::loadProc(mod, "outfitApply", loaded.outfitApply);
    detail::loadProc(mod, "outfitRelease", loaded.outfitRelease);
    detail::loadProc(mod, "pedWorn", loaded.pedWorn);
    detail::loadProc(mod, "pedWornRemove", loaded.pedWornRemove);
    detail::loadProc(mod, "pedWornRemoveCategories", loaded.pedWornRemoveCategories);
    detail::loadProc(mod, "pedWornKeys", loaded.pedWornKeys);
    detail::loadProc(mod, "pedWornEquip", loaded.pedWornEquip);
    detail::loadProc(mod, "pedAmmo", loaded.pedAmmo);
    detail::loadProc(mod, "pedAmmoSet", loaded.pedAmmoSet);

    detail::loadProc(mod, "eventSubscribe", loaded.eventSubscribe);
    detail::loadProc(mod, "eventUnsubscribe", loaded.eventUnsubscribe);
    detail::loadProc(mod, "eventEmit", loaded.eventEmit);
    detail::loadProc(mod, "menuPageAdd", loaded.menuPageAdd);
    detail::loadProc(mod, "menuItemAdd", loaded.menuItemAdd);
    detail::loadProc(mod, "menuItemSet", loaded.menuItemSet);
    detail::loadProc(mod, "menuPageOpen", loaded.menuPageOpen);

    api() = loaded;
    const bool ok = loaded.scriptRegister != nullptr &&
                    loaded.scriptUnregister != nullptr &&
                    loaded.scriptWait != nullptr &&
                    loaded.nativeInit != nullptr &&
                    loaded.nativePush64 != nullptr &&
                    loaded.nativeCall != nullptr &&
                    loaded.logLine != nullptr;
    initializedFlag() = ok;
    return ok;
}

inline void resetForTest() noexcept {
    api() = Api{};
    initializedFlag() = false;
}

inline void setApiForTest(const Api& fake, bool markInit = true) noexcept {
    api() = fake;
    initializedFlag() = markInit;
}

inline bool isReady() noexcept { return initializedFlag(); }
inline bool hasHoldGamePad() noexcept { return api().holdGamePad != nullptr; }
inline bool hasPedWornKeys() noexcept { return api().pedWornKeys != nullptr && api().pedWornEquip != nullptr; }
inline bool hasMemOps() noexcept { return api().memRead != nullptr && api().memWrite != nullptr; }
inline bool hasHookOps() noexcept { return api().hookInstall != nullptr && api().hookRemove != nullptr; }

inline bool isValidGamePtr(uintptr_t p) noexcept {
    return p >= 0x10000u && p < 0x0000800000000000ull;
}

inline void logLine(const char* utf8) noexcept {
    if (utf8 != nullptr && api().logLine != nullptr) {
        api().logLine(utf8);
    }
}

inline void wait(DWORD ms) noexcept {
    if (api().scriptWait != nullptr) {
        api().scriptWait(ms);
    }
}

inline void scriptRegister(HMODULE mod, ScriptMain main) noexcept {
    if (api().scriptRegister != nullptr) api().scriptRegister(mod, main);
}

inline void scriptRegisterAdditionalThread(HMODULE mod, ScriptMain main) noexcept {
    if (api().scriptRegisterAdditionalThread != nullptr) api().scriptRegisterAdditionalThread(mod, main);
}

inline void scriptUnregister(HMODULE mod) noexcept {
    if (api().scriptUnregister != nullptr) api().scriptUnregister(mod);
}

inline void unloadHandlerRegister(HMODULE mod, UnloadHandler handler) noexcept {
    if (api().unloadHandlerRegister != nullptr) api().unloadHandlerRegister(mod, handler);
}

inline void keyboardHandlerRegister(KeyboardHandler handler) noexcept {
    if (api().keyboardHandlerRegister != nullptr) api().keyboardHandlerRegister(handler);
}

inline void keyboardHandlerUnregister(KeyboardHandler handler) noexcept {
    if (api().keyboardHandlerUnregister != nullptr) api().keyboardHandlerUnregister(handler);
}

inline BOOL nativeExists(uint64_t id) noexcept {
    return api().nativeExists != nullptr ? api().nativeExists(id) : FALSE;
}

inline void nativeInit(uint64_t id) noexcept {
    if (api().nativeInit != nullptr) api().nativeInit(id);
}

inline void nativePush64(uint64_t cell) noexcept {
    if (api().nativePush64 != nullptr) api().nativePush64(cell);
}

inline uint64_t* nativeCall() noexcept {
    return api().nativeCall != nullptr ? api().nativeCall() : nullptr;
}

template <typename T>
inline void push(const T& v) noexcept {
    static_assert(sizeof(T) <= 16, "ViceHook native argument must fit in 1 or 2 8-byte cells");
    if constexpr (std::is_same_v<T, bool>) {
        nativePush64(v ? 1ull : 0ull);
    } else if constexpr (sizeof(T) <= 8) {
        uint64_t cell = 0;
        std::memcpy(&cell, &v, sizeof(T));
        nativePush64(cell);
    } else {
        uint64_t cells[2] = {0, 0};
        std::memcpy(cells, &v, sizeof(T));
        nativePush64(cells[0]);
        nativePush64(cells[1]);
    }
}

template <typename R, typename... Args>
inline R invoke(uint64_t id, Args... args) noexcept {
    if (api().nativeInit == nullptr || api().nativePush64 == nullptr || api().nativeCall == nullptr) {
        if constexpr (!std::is_void_v<R>) {
            return R{};
        } else {
            return;
        }
    }
    api().nativeInit(id);
    (push(args), ...);
    uint64_t* ret = api().nativeCall();
    if constexpr (!std::is_void_v<R>) {
        R out{};
        if (ret != nullptr) {
            if constexpr (std::is_same_v<R, bool>) {
                out = (ret[0] & 0xFFu) != 0;
            } else {
                static_assert(std::is_trivially_copyable_v<R>, "Native return must be trivially copyable");
                static_assert(sizeof(R) <= 16 * sizeof(uint64_t), "Native return exceeds cell buffer");
                std::memcpy(static_cast<void*>(&out), ret, sizeof(R));
            }
        }
        return out;
    }
}

inline uint32_t getGameVersion() noexcept {
    return api().getGameVersion != nullptr ? api().getGameVersion() : 0u;
}

inline uint32_t getHookVersion() noexcept {
    return api().getHookVersion != nullptr ? api().getHookVersion() : 0u;
}

inline void* getGameBase() noexcept {
    return api().getGameBase != nullptr ? api().getGameBase() : nullptr;
}

inline void* getGameImage(size_t* size) noexcept {
    if (api().getGameImage != nullptr) return api().getGameImage(size);
    if (size != nullptr) *size = 0;
    return nullptr;
}

inline BOOL memRead(const void* address, void* out, size_t size) noexcept {
    return api().memRead != nullptr ? api().memRead(address, out, size) : FALSE;
}

inline BOOL memWrite(void* address, const void* in, size_t size) noexcept {
    return api().memWrite != nullptr ? api().memWrite(address, in, size) : FALSE;
}

inline int hookInstall(HMODULE module, void* target, void* detour, void** original,
                       const void* expected, int expectedSize) noexcept {
    return api().hookInstall != nullptr
               ? api().hookInstall(module, target, detour, original, expected, expectedSize)
               : 0;
}

inline BOOL hookRemove(int id) noexcept {
    return api().hookRemove != nullptr ? api().hookRemove(id) : FALSE;
}

inline int worldGetAll(int kind, Entity* out, int cap) noexcept {
    return api().worldGetAll != nullptr ? api().worldGetAll(kind, out, cap) : -1;
}

inline BOOL poolCapacity(int kind, int* used, int* max) noexcept {
    return api().poolCapacity != nullptr ? api().poolCapacity(kind, used, max) : FALSE;
}

inline BOOL scriptSpawnCount(int kind, int* count, int* limit) noexcept {
    return api().scriptSpawnCount != nullptr ? api().scriptSpawnCount(kind, count, limit) : FALSE;
}

inline BOOL spawnObject(uint64_t modelKey, Vector3 pos, Object* out) noexcept {
    return api().spawnObject != nullptr ? api().spawnObject(modelKey, pos, out) : FALSE;
}

inline BOOL spawnVehicle(uint64_t modelKey, Vector3 pos, float heading, Vehicle* out) noexcept {
    return api().spawnVehicle != nullptr ? api().spawnVehicle(modelKey, pos, heading, out) : FALSE;
}

inline BOOL spawnPed(uint64_t modelKey, Vector3 pos, float heading, Ped* out) noexcept {
    return api().spawnPed != nullptr ? api().spawnPed(modelKey, pos, heading, out) : FALSE;
}

inline int getVehicleParts(Vehicle vehicle, uint32_t* out, int cap) noexcept {
    return api().getVehicleParts != nullptr ? api().getVehicleParts(vehicle, out, cap) : -1;
}

inline BOOL addVehiclePart(Vehicle vehicle, uint32_t part) noexcept {
    return api().addVehiclePart != nullptr ? api().addVehiclePart(vehicle, part) : FALSE;
}

inline BOOL removeVehiclePart(Vehicle vehicle, uint32_t part) noexcept {
    return api().removeVehiclePart != nullptr ? api().removeVehiclePart(vehicle, part) : FALSE;
}

inline BOOL getPadState(PadState* out) noexcept {
    if (api().getPadState != nullptr) return api().getPadState(out);
    if (out != nullptr) *out = PadState{};
    return FALSE;
}

inline void blockGameInput(uint32_t what) noexcept {
    if (api().blockGameInput != nullptr) api().blockGameInput(what);
}

inline void blockGameKey(int vk) noexcept {
    if (api().blockGameKey != nullptr) api().blockGameKey(vk);
}

inline BOOL holdGamePad(HMODULE module, const char* owner, uint32_t mask) noexcept {
    return api().holdGamePad != nullptr ? api().holdGamePad(module, owner, mask) : FALSE;
}

inline BOOL gameFieldGet(Entity e, const char* name, double* value) noexcept {
    return api().gameFieldGet != nullptr ? api().gameFieldGet(e, name, value) : FALSE;
}

inline BOOL gameFieldSet(Entity e, const char* name, double value) noexcept {
    return api().gameFieldSet != nullptr ? api().gameFieldSet(e, name, value) : FALSE;
}

inline uint32_t outfitSave(Ped ped) noexcept {
    return api().outfitSave != nullptr ? api().outfitSave(ped) : 0u;
}

inline BOOL outfitApply(Ped ped, uint32_t outfit) noexcept {
    return api().outfitApply != nullptr ? api().outfitApply(ped, outfit) : FALSE;
}

inline void outfitRelease(uint32_t outfit) noexcept {
    if (api().outfitRelease != nullptr) api().outfitRelease(outfit);
}

inline int pedWorn(Ped ped, WornPiece* out, int cap) noexcept {
    return api().pedWorn != nullptr ? api().pedWorn(ped, out, cap) : -1;
}

inline BOOL pedWornRemove(Ped ped, uint32_t item) noexcept {
    return api().pedWornRemove != nullptr ? api().pedWornRemove(ped, item) : FALSE;
}

inline BOOL pedWornRemoveCategories(Ped ped, const uint32_t* categories, int count) noexcept {
    return api().pedWornRemoveCategories != nullptr
               ? api().pedWornRemoveCategories(ped, categories, count)
               : FALSE;
}

inline int pedWornKeys(Ped ped, WornKey* out, int cap) noexcept {
    return api().pedWornKeys != nullptr ? api().pedWornKeys(ped, out, cap) : -1;
}

inline BOOL pedWornEquip(Ped ped, const uint8_t* key) noexcept {
    return api().pedWornEquip != nullptr ? api().pedWornEquip(ped, key) : FALSE;
}

inline void drawRect(float x, float y, float w, float h, uint32_t rgba) noexcept {
    if (api().drawRect != nullptr) api().drawRect(x, y, w, h, rgba);
}

inline void drawLine(float x1, float y1, float x2, float y2, float width, uint32_t rgba) noexcept {
    if (api().drawLine != nullptr) api().drawLine(x1, y1, x2, y2, width, rgba);
}

inline void drawText(const char* utf8, float x, float y, float size, uint32_t rgba, int align) noexcept {
    if (api().drawText != nullptr) api().drawText(utf8, x, y, size, rgba, align);
}

inline void drawTextFont(const char* utf8, float x, float y, float size, uint32_t rgba, int align, int font) noexcept {
    if (api().drawTextFont != nullptr) api().drawTextFont(utf8, x, y, size, rgba, align, font);
}

inline float getTextWidth(const char* utf8, float size) noexcept {
    return api().getTextWidth != nullptr ? api().getTextWidth(utf8, size) : 0.0f;
}

inline void showNotification(const char* utf8) noexcept {
    if (api().showNotification != nullptr) api().showNotification(utf8);
}

inline int eventSubscribe(HMODULE module, const char* name, EventHandler handler, void* ctx) noexcept {
    return api().eventSubscribe != nullptr ? api().eventSubscribe(module, name, handler, ctx) : 0;
}

inline BOOL eventUnsubscribe(int id) noexcept {
    return api().eventUnsubscribe != nullptr ? api().eventUnsubscribe(id) : FALSE;
}

inline BOOL eventEmit(const char* name, const char* json) noexcept {
    return api().eventEmit != nullptr ? api().eventEmit(name, json) : FALSE;
}

inline int menuPageAdd(HMODULE module, const char* title) noexcept {
    return api().menuPageAdd != nullptr ? api().menuPageAdd(module, title) : 0;
}

inline int menuItemAdd(int page, const MenuItem* item) noexcept {
    return api().menuItemAdd != nullptr ? api().menuItemAdd(page, item) : -1;
}

inline BOOL menuItemSet(int page, int item, int value) noexcept {
    return api().menuItemSet != nullptr ? api().menuItemSet(page, item, value) : FALSE;
}

inline BOOL menuPageOpen(int page) noexcept {
    return api().menuPageOpen != nullptr ? api().menuPageOpen(page) : FALSE;
}

}  // namespace vh
}  // namespace rw
