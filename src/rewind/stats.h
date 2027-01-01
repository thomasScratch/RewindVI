// Rewinds game stat writes (LIFO undo journal) and 4 Hz progression/relationship/heat snapshots.
//
// HONEST CAVEAT (from Tenet-VI v0.8.7 README):
//   Criminal Profile and Relationship rewind remain experimental / reported as not working
//   in-game despite passing offline unit tests. Treat these fields as best-effort and verify
//   build-1794606036 offsets in-game before relying on them.
#pragma once

#include <cstdint>

namespace rw::stats {

struct StatId {
    uint32_t a = 0;
    uint32_t b = 0;
    uint32_t c = 0;
};

struct Detours {
    using WriteIntFn = void (*)(const StatId*, const int32_t*, const uint64_t*);
    using WriteFloatFn = void (*)(const StatId*, const float*, const uint64_t*);
    using ReadIntFn = int32_t (*)(const StatId*);
    using ReadFloatFn = float (*)(const StatId*);

    WriteIntFn setInt = nullptr;
    WriteIntFn incInt = nullptr;
    WriteFloatFn setFloat = nullptr;
    WriteFloatFn incFloat = nullptr;
};

bool install() noexcept;
void uninstall() noexcept;
bool isInstalled() noexcept;
void setEnabled(bool enabled) noexcept;
bool isEnabled() noexcept;

void clock(double now) noexcept;
void recordWorld(double now);
void clear() noexcept;
// Discards journal entries and world snapshots strictly after `cursor` without replaying them.
void cut(double cursor) noexcept;
// Undoes all stat mutations, progression score table changes, relationship shifts, and newly
// raised police heat tier strictly after `cursor`. Returns count of reverted operations.
int rewindTo(double cursor);

// Offline unit-test seam for parity testing without requiring RWX patch jumps or ViceHook.dll.
Detours getDetours() noexcept;
void setOriginalsForTest(Detours::WriteIntFn setInt,
                         Detours::WriteIntFn incInt,
                         Detours::WriteFloatFn setFloat,
                         Detours::WriteFloatFn incFloat,
                         Detours::ReadIntFn getInt = nullptr,
                         Detours::ReadFloatFn getFloat = nullptr) noexcept;
void resetForTest() noexcept;

}  // namespace rw::stats
