// Clean-room outfit and wardrobe rewind implementation for GTA VI build 1794606036.
// Replaces MSVC __try/__except with rw::mem safe reads and guards ViceHook 0.28.1's missing
// pedWornKeys/pedWornEquip exports gracefully.
// Metaped/wardrobe layouts credited to Kerosene (MIT, nvianin & arcalone).
#include "clothes.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>

#include "game_mem.h"
#include "natives_min.h"

namespace rw::clothes {
namespace {

constexpr size_t kMinImageSize = 0xABBF000u;

// Build 1794606036 RVAs & prologue checks for rewind path (test-bench wear() RVAs omitted).
constexpr size_t kPedOf = 0x526E340u;
constexpr size_t kLookOf = 0xFE83B0u;
constexpr size_t kKeyOf = 0x1A67930u;
constexpr size_t kLoaded = 0x19E4DD0u;
constexpr size_t kLoad = 0x7A0E80u;

constexpr uint8_t kPedOfBytes[6] = {0x56u, 0x48u, 0x83u, 0xECu, 0x20u, 0xE8u};
constexpr uint8_t kLookOfBytes[8] = {0x89u, 0xC8u, 0x25u, 0x00u, 0x00u, 0x3Eu, 0x00u, 0x3Du};
constexpr uint8_t kKeyOfBytes[11] = {0x56u, 0x57u, 0x55u, 0x53u, 0x48u, 0x83u, 0xECu, 0x28u, 0x44u, 0x89u, 0xC0u};
constexpr uint8_t kLoadedBytes[9] = {0x56u, 0x57u, 0x48u, 0x83u, 0xECu, 0x28u, 0x48u, 0x89u, 0xCEu};
constexpr uint8_t kLoadBytes[9] = {0x56u, 0x57u, 0x48u, 0x83u, 0xECu, 0x78u, 0x4Cu, 0x89u, 0xC8u};

constexpr uint32_t kCharacterHash = 0x4F31C2D3u;
constexpr uint32_t kWardrobeHash = 0x350BCC77u;
constexpr uint32_t kWardrobeSlotHash = 0x3DABBFA7u;
constexpr uint32_t kManHash = 0x28B9713Fu;
constexpr uint32_t kWomanHash = 0xF31883A7u;
constexpr uint32_t kLuciaHash = 0xD058819Fu;
constexpr uint32_t kDefaultBodyHash = 0xF6A70676u;

constexpr uint32_t kMaxPieces = 256u;
constexpr double kSettleSec = 2.0;
constexpr double kPatienceSec = 6.0;
constexpr double kReaskSec = 1.0;
constexpr double kStaySec = 1.0;
constexpr double kSwapWaitSec = 0.4;
constexpr int kMaxSwaps = 4;

struct LoadCallback {
    const void* data = nullptr;
    uintptr_t run = 0;
    uintptr_t copy = 0;
    uintptr_t destroy = 0;
};

struct alignas(16) AssetKey {
    uint8_t bytes[16]{};
};

struct alignas(16) InvNode {
    uint8_t raw[128]{};

    uint32_t u32(size_t off) const noexcept {
        uint32_t v = 0;
        std::memcpy(&v, raw + off, sizeof(v));
        return v;
    }
    uint32_t item() const noexcept { return u32(0x10u); }
    uint32_t childCount() const noexcept { return u32(0x38u); }
    bool hasParent() const noexcept {
        return (u32(0x14u) | u32(0x18u) | u32(0x1Cu) | u32(0x20u)) != 0u;
    }
    void* idPtr() noexcept { return raw; }
    const void* idPtr() const noexcept { return raw; }
};

struct SwapState {
    const Look* target = nullptr;
    double startedAt = 0.0;
    double askedAt = -10.0;
    double matchedSince = 0.0;
    double swappedAt = -10.0;
    int swaps = 0;
    bool finished = true;
};

using PedOfFn = uintptr_t (*)(const Entity*);
using LookOfFn = uintptr_t (*)(uint32_t);
using KeyOfFn = uint8_t* (*)(uint8_t*, uint32_t, uint32_t, uint32_t);
using LoadedFn = uint8_t (*)(const uint8_t*);
using LoadFn = void* (*)(uint8_t*, const uint8_t*, uint32_t, const float*, const LoadCallback*, const LoadCallback*);

uintptr_t g_game = 0;
std::shared_ptr<const Look> g_cachedLook;
double g_recheckAt = 0.0;
double g_lastWardrobeAt = -10.0;
bool g_wardrobeSlow = false;
double g_lastSlowLogAt = -10.0;
uint32_t g_lastClosets = 0u;
uint32_t g_lastScanned = 0u;
SwapState g_swap{};

constexpr double kSlowWardrobeMs = 10.0;
constexpr double kSlowWardrobeCooldownSec = 2.0;
constexpr double kSlowLogCooldownSec = 2.0;

inline bool directRead() noexcept {
    return mem::testOps().read == nullptr;
}

double steadySeconds() noexcept {
    return std::chrono::duration<double>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

uintptr_t lookupPed(Ped ped) noexcept {
    if (g_game == 0) return 0;
    uintptr_t ptr = 0;
    const PedOfFn fn = reinterpret_cast<PedOfFn>(g_game + kPedOf);
    if (!mem::guardedCall([fn, &ped, &ptr]() noexcept { ptr = fn(&ped); })) {
        return 0;
    }
    return vh::isValidGamePtr(ptr) ? ptr : 0;
}

int readPiecesDirect(uintptr_t pedPtr, Piece* out) noexcept {
    int written = 0;
    const uintptr_t game = g_game;
    const bool ok = mem::guardedCall([game, pedPtr, out, &written]() noexcept {
        uint32_t entId = 0;
        std::memcpy(&entId, reinterpret_cast<const void*>(pedPtr + 0x9Cu), sizeof(entId));
        const LookOfFn fnLook = reinterpret_cast<LookOfFn>(game + kLookOf);
        const uintptr_t lookPtr = fnLook(entId);
        if (!vh::isValidGamePtr(lookPtr)) return;

        uint32_t count = 0;
        std::memcpy(&count, reinterpret_cast<const void*>(lookPtr + 0x160u), sizeof(count));
        if (count > kMaxPieces) return;

        for (uint32_t i = 0; i < count; ++i) {
            uintptr_t groupPtr = 0;
            std::memcpy(&groupPtr,
                        reinterpret_cast<const void*>(lookPtr + 0x168u + static_cast<size_t>(i / 3u) * sizeof(uintptr_t)),
                        sizeof(groupPtr));
            if (!vh::isValidGamePtr(groupPtr)) return;

            const uintptr_t entryAddr = groupPtr + static_cast<size_t>(i % 3u) * 0x28u;
            uintptr_t metaPtr = 0;
            uintptr_t recPtr = 0;
            std::memcpy(&metaPtr, reinterpret_cast<const void*>(entryAddr), sizeof(metaPtr));
            std::memcpy(&recPtr, reinterpret_cast<const void*>(entryAddr + 8u), sizeof(recPtr));
            if (!vh::isValidGamePtr(metaPtr)) return;

            Piece p{};
            std::memcpy(&p.item, reinterpret_cast<const void*>(metaPtr + 0x50u), sizeof(p.item));
            std::memcpy(&p.category, reinterpret_cast<const void*>(metaPtr + 0x54u), sizeof(p.category));

            if (vh::isValidGamePtr(recPtr) && p.item != 0u) {
                uint8_t cand[12]{};
                for (size_t off = 0; off <= 0x20u; off += 4u) {
                    std::memcpy(cand, reinterpret_cast<const void*>(recPtr + off), sizeof(cand));
                    uint32_t recItem = 0;
                    std::memcpy(&recItem, cand, sizeof(recItem));
                    if (recItem == p.item && cand[11] == 0xFF) {
                        std::memcpy(p.key.data(), cand, sizeof(cand));
                        break;
                    }
                }
            }
            out[i] = p;
        }
        written = static_cast<int>(count);
    });
    return ok ? written : 0;
}

int readPiecesSafe(uintptr_t pedPtr, Piece* out) noexcept {
    if (directRead()) {
        return readPiecesDirect(pedPtr, out);
    }

    uint32_t entId = 0;
    if (!mem::readVal<uint32_t>(pedPtr + 0x9Cu, entId)) return 0;

    uintptr_t lookPtr = 0;
    const LookOfFn fnLook = reinterpret_cast<LookOfFn>(g_game + kLookOf);
    if (!mem::guardedCall([fnLook, entId, &lookPtr]() noexcept { lookPtr = fnLook(entId); })) {
        return 0;
    }
    if (!vh::isValidGamePtr(lookPtr)) return 0;

    uint32_t count = 0;
    if (!mem::readVal<uint32_t>(lookPtr + 0x160u, count) || count > kMaxPieces) return 0;

    for (uint32_t i = 0; i < count; ++i) {
        uintptr_t groupPtr = 0;
        if (!mem::readPtr(lookPtr + 0x168u + static_cast<size_t>(i / 3u) * sizeof(uintptr_t), groupPtr) ||
            !vh::isValidGamePtr(groupPtr)) {
            return 0;
        }
        const uintptr_t entryAddr = groupPtr + static_cast<size_t>(i % 3u) * 0x28u;
        uintptr_t metaPtr = 0;
        uintptr_t recPtr = 0;
        if (!mem::readPtr(entryAddr, metaPtr) ||
            !mem::readPtr(entryAddr + 8u, recPtr) ||
            !vh::isValidGamePtr(metaPtr)) {
            return 0;
        }

        Piece p{};
        if (!mem::readVal<uint32_t>(metaPtr + 0x50u, p.item) ||
            !mem::readVal<uint32_t>(metaPtr + 0x54u, p.category)) {
            return 0;
        }

        if (vh::isValidGamePtr(recPtr) && p.item != 0u) {
            uint8_t cand[12]{};
            for (size_t off = 0; off <= 0x20u; off += 4u) {
                if (!mem::readBytes(reinterpret_cast<const void*>(recPtr + off), cand, sizeof(cand))) {
                    break;
                }
                uint32_t recItem = 0;
                std::memcpy(&recItem, cand, sizeof(recItem));
                if (recItem == p.item && cand[11] == 0xFF) {
                    std::memcpy(p.key.data(), cand, sizeof(cand));
                    break;
                }
            }
        }
        out[i] = p;
    }
    return static_cast<int>(count);
}

AssetKey resolveKey(Ped player, const Piece& p) noexcept {
    AssetKey out{};
    std::memcpy(out.bytes, p.key.data(), 12u);
    if (p.key[11] == 0xFF || g_game == 0) {
        return out;
    }

    const uintptr_t pedPtr = lookupPed(player);
    uint32_t bodyHash = 0;
    if (pedPtr != 0) {
        if (directRead()) {
            mem::guardedCall([pedPtr, &bodyHash]() noexcept {
                uintptr_t modelInfo = 0;
                std::memcpy(&modelInfo, reinterpret_cast<const void*>(pedPtr + 0x20u), sizeof(modelInfo));
                if (vh::isValidGamePtr(modelInfo)) {
                    std::memcpy(&bodyHash, reinterpret_cast<const void*>(modelInfo + 0x264u), sizeof(bodyHash));
                }
            });
        } else {
            uintptr_t modelInfo = 0;
            if (mem::readPtr(pedPtr + 0x20u, modelInfo) && vh::isValidGamePtr(modelInfo)) {
                mem::readVal<uint32_t>(modelInfo + 0x264u, bodyHash);
            }
        }
    }
    const uint32_t bodyFlag = (bodyHash != 0u && bodyHash != kDefaultBodyHash) ? 1u : 0u;
    const KeyOfFn fnKey = reinterpret_cast<KeyOfFn>(g_game + kKeyOf);
    mem::guardedCall([fnKey, &out, item = p.item, bodyFlag]() noexcept {
        fnKey(out.bytes, item, bodyFlag, 0u);
    });
    out.bytes[10] = 0x0Fu;  // near + far LOD
    return out;
}

bool isKeyLoaded(const AssetKey& key) noexcept {
    if (g_game == 0) return false;
    uint8_t ok = 0;
    const LoadedFn fnLoaded = reinterpret_cast<LoadedFn>(g_game + kLoaded);
    if (!mem::guardedCall([fnLoaded, &key, &ok]() noexcept {
            ok = fnLoaded(key.bytes);
        })) {
        return false;
    }
    return ok != 0;
}

void requestLoad(const AssetKey& key) noexcept {
    if (g_game == 0) return;
    alignas(16) uint8_t out[16]{};
    alignas(16) float origin[4]{};
    const LoadCallback emptyCbs[2]{};
    const LoadFn fnLoad = reinterpret_cast<LoadFn>(g_game + kLoad);
    mem::guardedCall([fnLoad, &out, &key, &origin, &emptyCbs]() noexcept {
        fnLoad(out, key.bytes, 0u, origin, &emptyCbs[0], &emptyCbs[1]);
    });
}

int inventoryBag(Ped ped) noexcept {
    return nat::INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED(ped);
}

bool readChild(int bag, InvNode& parent, uint32_t idx, InvNode& out) noexcept {
    out = InvNode{};
    return nat::INVENTORY::_INVENTORY_GET_INVENTORY_ITEM_CHILD(
               bag, parent.idPtr(), static_cast<int>(idx), out.idPtr()) != FALSE;
}

void setWardrobeEquipped(int bag, const std::array<uint64_t, 2>& id, bool equipped) noexcept {
    alignas(16) uint64_t guid[4] = {id[0], id[1], 0u, 0u};
    nat::INVENTORY::_INVENTORY_EQUIP_ITEM_WITH_GUID(bag, guid, equipped ? TRUE : FALSE, 0u);
}

bool containsPiece(const std::vector<Piece>& list, const Piece& p) noexcept {
    return std::find(list.begin(), list.end(), p) != list.end();
}

void applyWardrobeState(Ped player, const Look& then) {
    const int bag = inventoryBag(player);
    if (bag == -1) return;

    const std::vector<Owned> owned = wardrobe(player);
    auto isWanted = [&then](const Owned& o) noexcept {
        return std::find(then.worn.begin(), then.worn.end(), o.id) != then.worn.end();
    };
    for (const Owned& o : owned) {
        if (o.worn && !isWanted(o)) {
            setWardrobeEquipped(bag, o.id, false);
        }
    }
    for (const Owned& o : owned) {
        if (!o.worn && isWanted(o)) {
            setWardrobeEquipped(bag, o.id, true);
        }
    }
}

}  // namespace

bool install() noexcept {
    g_game = 0;
    forget();
    if (!mem::isBuildSupported()) return false;
    if (mem::base() == 0 || mem::imageSize() < kMinImageSize) return false;

    const struct Check {
        size_t rva;
        const uint8_t* bytes;
        size_t len;
    } checks[] = {
        {kPedOf, kPedOfBytes, sizeof(kPedOfBytes)},
        {kLookOf, kLookOfBytes, sizeof(kLookOfBytes)},
        {kKeyOf, kKeyOfBytes, sizeof(kKeyOfBytes)},
        {kLoaded, kLoadedBytes, sizeof(kLoadedBytes)},
        {kLoad, kLoadBytes, sizeof(kLoadBytes)},
    };
    for (const Check& c : checks) {
        if (!mem::checkPrologue(c.rva, c.bytes, c.len)) return false;
    }

    g_game = mem::base();
    return true;
}

void uninstall() noexcept {
    g_game = 0;
    forget();
}

bool isInstalled() noexcept {
    return g_game != 0;
}

std::vector<Piece> pieces(Ped player) {
    std::vector<Piece> out;
    if (g_game != 0) {
        const uintptr_t pedPtr = lookupPed(player);
        if (pedPtr == 0) return out;
        Piece buf[kMaxPieces]{};
        const int n = readPiecesSafe(pedPtr, buf);
        if (n > 0) {
            out.assign(buf, buf + n);
        }
        return out;
    }

    // ViceHook 0.28.1 lacks pedWornKeys (added in 0.29.2); guard gracefully.
    if (vh::hasPedWornKeys()) {
        vh::WornKey keys[kMaxPieces]{};
        const int n = vh::pedWornKeys(player, keys, static_cast<int>(kMaxPieces));
        if (n > 0) {
            out.reserve(static_cast<size_t>(n));
            for (int i = 0; i < n; ++i) {
                Piece p{};
                p.item = keys[i].item;
                p.category = keys[i].category;
                if (keys[i].hasKey != 0u) {
                    std::memcpy(p.key.data(), keys[i].key, 12u);
                }
                out.push_back(p);
            }
        }
    }
    return out;
}

bool samePieceSet(const std::vector<Piece>& a, const std::vector<Piece>& b) {
    if (a.size() != b.size()) return false;
    if (a == b) return true;
    auto less = [](const Piece& x, const Piece& y) noexcept {
        return x.category != y.category ? x.category < y.category : x.item < y.item;
    };
    std::vector<Piece> sa = a;
    std::vector<Piece> sb = b;
    std::sort(sa.begin(), sa.end(), less);
    std::sort(sb.begin(), sb.end(), less);
    return sa == sb;
}

std::vector<Owned> wardrobe(Ped player) {
    g_lastClosets = 0u;
    g_lastScanned = 0u;
    std::vector<Owned> out;
    const int bag = inventoryBag(player);
    if (bag == -1) return out;

    alignas(16) uint64_t zeroGuid[4]{};
    alignas(16) uint64_t guid[4]{};
    if (!nat::INVENTORY::INVENTORY_GET_GUID_FROM_ITEMID(bag, zeroGuid, kWardrobeHash, kWardrobeSlotHash, guid)) {
        return out;
    }

    InvNode root{};
    for (int depth = 0; depth < 8; ++depth) {
        root = InvNode{};
        if (!nat::INVENTORY::INVENTORY_GET_INVENTORY_ITEM(bag, guid, root.idPtr(), FALSE)) {
            return out;
        }
        if (!root.hasParent()) break;
        std::memcpy(guid, root.raw + 0x14u, 16u);
    }

    const uint32_t charHash = static_cast<uint32_t>(nat::PERSCHAR::VI_GET_PERSCHAR_CHARACTER_HASH(player));
    const uint32_t expectedBody = (charHash == kLuciaHash) ? kWomanHash : kManHash;

    InvNode character{};
    InvNode closet{};
    InvNode entry{};
    const uint32_t charLimit = std::min<uint32_t>(root.childCount(), 64u);
    for (uint32_t i = 0; i < charLimit; ++i) {
        if (!readChild(bag, root, i, character) || character.item() != kCharacterHash) continue;
        const uint32_t closetLimit = std::min<uint32_t>(character.childCount(), 256u);
        for (uint32_t j = 0; j < closetLimit; ++j) {
            if (!readChild(bag, character, j, closet) || closet.item() != kWardrobeHash) continue;
            ++g_lastClosets;
            bool belongsToPlayer = false;
            const uint32_t itemLimit = std::min<uint32_t>(closet.childCount(), 8192u);
            out.reserve(std::min<uint32_t>(itemLimit, 256u));
            for (uint32_t k = 0; k < itemLimit; ++k) {
                ++g_lastScanned;
                if (!readChild(bag, closet, k, entry)) continue;
                const uint32_t itemId = entry.item();
                if (itemId == kManHash || itemId == kWomanHash) {
                    if (itemId == expectedBody) {
                        belongsToPlayer = true;
                    } else if (!belongsToPlayer) {
                        break;  // Wrong character's closet; skip remaining items.
                    }
                    continue;  // body marker is never toggled off
                }
                Owned o{};
                o.item = itemId;
                o.slot = entry.u32(0x24u);
                o.worn = entry.raw[0x28u] != 0;
                std::memcpy(o.id.data(), entry.raw, 16u);
                out.push_back(o);
            }
            if (belongsToPlayer) return out;
            out.clear();
        }
    }
    return out;
}

std::shared_ptr<const Look> read(Ped player, double t) {
    const double t0 = steadySeconds();
    std::vector<Piece> now = pieces(player);
    const double t1 = steadySeconds();
    const double piecesMs = (t1 - t0) * 1000.0;
    if (now.empty()) return g_cachedLook;

    const bool changed = !g_cachedLook || !samePieceSet(now, g_cachedLook->pieces);
    if (!changed && (g_recheckAt == 0.0 || t < g_recheckAt)) {
        if (piecesMs >= kSlowWardrobeMs && t1 - g_lastSlowLogAt >= kSlowLogCooldownSec) {
            g_lastSlowLogAt = t1;
            mem::logf("Rewind: slow clothes::read pieces=%.1fms (n=%llu) wardrobe=0.0ms (cached)",
                      piecesMs, static_cast<unsigned long long>(now.size()));
        }
        return g_cachedLook;
    }

    const bool first = !g_cachedLook;
    const bool cooldownOk = first || !g_wardrobeSlow ||
                            t < g_lastWardrobeAt || (t - g_lastWardrobeAt) >= kSlowWardrobeCooldownSec;
    if (!cooldownOk) {
        auto look = std::make_shared<Look>();
        look->pieces = std::move(now);
        look->worn = g_cachedLook->worn;
        g_recheckAt = g_lastWardrobeAt + kSlowWardrobeCooldownSec;
        g_cachedLook = std::move(look);
        return g_cachedLook;
    }

    auto look = std::make_shared<Look>();
    look->pieces = std::move(now);
    const double w0 = steadySeconds();
    const std::vector<Owned> owned = wardrobe(player);
    const double w1 = steadySeconds();
    const double wardrobeMs = (w1 - w0) * 1000.0;
    for (const Owned& o : owned) {
        if (o.worn) {
            look->worn.push_back(o.id);
        }
    }
    g_lastWardrobeAt = t;
    g_wardrobeSlow = (wardrobeMs >= kSlowWardrobeMs);
    g_recheckAt = changed ? (t + kSettleSec) : 0.0;

    if (piecesMs + wardrobeMs >= kSlowWardrobeMs && w1 - g_lastSlowLogAt >= kSlowLogCooldownSec) {
        g_lastSlowLogAt = w1;
        mem::logf("Rewind: slow clothes::read pieces=%.1fms (n=%llu) wardrobe=%.1fms (closets=%u scanned=%u owned=%llu worn=%llu reason=%s)",
                  piecesMs, static_cast<unsigned long long>(look->pieces.size()), wardrobeMs,
                  g_lastClosets, g_lastScanned,
                  static_cast<unsigned long long>(owned.size()),
                  static_cast<unsigned long long>(look->worn.size()),
                  first ? "first" : (changed ? "change" : "recheck"));
    }
    g_cachedLook = std::move(look);
    return g_cachedLook;
}

void forget() noexcept {
    g_swap = SwapState{};
    g_cachedLook.reset();
    g_recheckAt = 0.0;
    g_lastWardrobeAt = -10.0;
    g_wardrobeSlow = false;
    g_lastClosets = 0u;
    g_lastScanned = 0u;
}

bool done() noexcept {
    return g_swap.finished || g_swap.target == nullptr;
}

bool goTo(Ped player, const Look& then, double t) {
    const bool useFallbackEquip = (g_game == 0 && vh::hasPedWornKeys());
    if ((g_game == 0 && !useFallbackEquip) || then.pieces.empty()) {
        g_swap.finished = true;
        return true;
    }

    if (g_swap.target != &then) {
        g_swap = SwapState{};
        g_swap.target = &then;
        g_swap.startedAt = t;
        g_swap.finished = false;
        applyWardrobeState(player, then);
    }
    if (g_swap.finished) return true;

    const std::vector<Piece> now = pieces(player);
    if (now.empty()) return false;

    std::vector<AssetKey> missingKeys;
    bool anyMissing = false;
    bool allReady = true;
    const bool shouldReask = (t - g_swap.askedAt) >= kReaskSec;

    for (const Piece& wanted : then.pieces) {
        if (containsPiece(now, wanted)) continue;
        anyMissing = true;
        AssetKey key = resolveKey(player, wanted);
        if (useFallbackEquip) {
            if (key.bytes[11] == 0xFF) {
                missingKeys.push_back(key);
            }
            continue;
        }
        missingKeys.push_back(key);
        if (isKeyLoaded(key)) continue;
        allReady = false;
        if (shouldReask) {
            requestLoad(key);
        }
    }
    if (shouldReask) {
        g_swap.askedAt = t;
    }

    const bool exactMatch = !anyMissing &&
                            std::all_of(now.begin(), now.end(), [&then](const Piece& cur) noexcept {
                                return containsPiece(then.pieces, cur);
                            });

    if (!exactMatch) {
        g_swap.matchedSince = 0.0;
    } else if (g_swap.matchedSince == 0.0) {
        g_swap.matchedSince = t;
    }

    const bool fallbackNoKeys = useFallbackEquip && anyMissing && missingKeys.empty();
    const bool heldLongEnough = exactMatch && (t - g_swap.matchedSince) >= kStaySec;
    const bool exhaustedSwaps = (g_swap.swaps >= kMaxSwaps) && ((t - g_swap.swappedAt) >= kSwapWaitSec);
    const bool timedOut = (t - g_swap.startedAt) > kPatienceSec;
    g_swap.finished = heldLongEnough || exhaustedSwaps || timedOut || fallbackNoKeys;

    if (exactMatch || g_swap.finished) {
        return g_swap.finished;
    }
    if (!allReady || (t - g_swap.swappedAt) < kSwapWaitSec) {
        return false;
    }

    // Apply all removals and additions together in one frame to avoid undressed flicker.
    for (const Piece& cur : now) {
        if (!containsPiece(then.pieces, cur)) {
            if (useFallbackEquip) {
                vh::pedWornRemove(player, cur.item);
            } else {
                nat::UNNAMED::_0xD91AA37E72B91618(player, cur.item);
            }
        }
    }
    for (const AssetKey& key : missingKeys) {
        if (useFallbackEquip) {
            vh::pedWornEquip(player, key.bytes);
        } else {
            uint64_t low = 0;
            uint32_t high = 0;
            std::memcpy(&low, key.bytes, sizeof(low));
            std::memcpy(&high, key.bytes + 8u, sizeof(high));
            nat::UNNAMED::VI_APPLY_ITEM_TO_PED(player, low, static_cast<int>(high), TRUE);
        }
    }
    ++g_swap.swaps;
    g_swap.swappedAt = t;
    return false;
}

}  // namespace rw::clothes
