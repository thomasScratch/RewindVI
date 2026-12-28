// Captures and restores what law enforcement knows about the player: wanted stars, chase score,
// per-force recognition records (red stars: look, vehicle, area, level, timer), and active sightings.
// Clean-room implementation for GTA VI build 1794606036 (Xbox Series 1.0.2.1).
// Record layout and level hashes attributed to Kerosene (MIT, Gamen0ut).
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

#include "vicehook_abi.h"

namespace rw::police {

constexpr size_t kLook = 0x10;
constexpr size_t kPairs = 0xC0;
constexpr size_t kLevel = 0xD0;
constexpr size_t kRecordEnd = 0x118;

constexpr size_t kSightings = 3;
constexpr size_t kSighting = 0x1E0;
constexpr size_t kSeenFrom = 0x20;
constexpr size_t kSeenTo = 0x130;
constexpr size_t kSightingSlice = kSeenTo - kSeenFrom;  // 0x110

struct Record {
    uint32_t force = 0;
    std::array<uint8_t, kRecordEnd> bytes{};
};

struct Known {
    int stars = 0;
    int score = 0;
    bool inSight = false;
    std::vector<Record> records;
    std::array<uint8_t, kSightings * kSightingSlice> seen{};
};

bool install() noexcept;
void uninstall() noexcept;
bool isInstalled() noexcept;

std::shared_ptr<const Known> read(Ped player);
int level(const Record& r) noexcept;  // 1..6, or 0 if inactive/unknown
bool hasRecords(const Known& k) noexcept;
bool hasRecords(const std::shared_ptr<const Known>& k) noexcept;
void forget() noexcept;
// Advances player wanted level, score, recognition records and sightings toward `then`.
// Returns true once converged (or when unavailable).
bool goTo(Ped player, const Known& then);

// Helpers for clearing active wanted alerts and toggling wanted suppression during rewind.
void clearAndCancel(Ped player) noexcept;
void calm(Ped player, bool suppress) noexcept;

}  // namespace rw::police
