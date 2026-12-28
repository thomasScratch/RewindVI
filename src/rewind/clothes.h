// Captures and restores the player's worn outfit pieces and wardrobe equipped GUIDs.
// Stages async asset loads so all missing pieces swap together in a single frame (zero flicker).
// Clean-room implementation for GTA VI build 1794606036 (Xbox Series 1.0.2.1).
// Metaped/wardrobe layouts attributed to Kerosene (MIT, nvianin & arcalone).
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <vector>

#include "vicehook_abi.h"

namespace rw::clothes {

struct Piece {
    uint32_t item = 0;
    uint32_t category = 0;
    std::array<uint8_t, 12> key{};  // zeros when asset key is not yet known

    bool operator==(const Piece& o) const noexcept {
        return item == o.item && category == o.category;
    }
    bool operator!=(const Piece& o) const noexcept { return !(*this == o); }
};

struct Owned {
    uint32_t item = 0;
    uint32_t slot = 0;
    std::array<uint64_t, 2> id{};
    bool worn = false;
};

struct Look {
    std::vector<Piece> pieces;
    std::vector<std::array<uint64_t, 2>> worn;
};

bool install() noexcept;
void uninstall() noexcept;
bool isInstalled() noexcept;

std::vector<Piece> pieces(Ped player);
std::vector<Owned> wardrobe(Ped player);
// Returns the cached Look pointer while worn pieces remain unchanged and unsettled.
std::shared_ptr<const Look> read(Ped player, double t);
void forget() noexcept;
// Advances async loading and single-shot swap toward `then`.
// Caller must keep `then` alive at the same address across calls until done.
bool goTo(Ped player, const Look& then, double t);
bool done() noexcept;

}  // namespace rw::clothes
