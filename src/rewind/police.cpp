// Clean-room implementation of wanted stars, chase score, per-force recognition records,
// and active sighting rewind for GTA VI build 1794606036.
// Record layout and level hash table credited to Kerosene / Gamen0ut (MIT).
#include "police.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <vector>

#include "game_mem.h"
#include "natives_min.h"

namespace rw::police {
namespace {

constexpr size_t kMinImageSize = 0xABBF000u;

// Build 1794606036 RVAs & offsets.
constexpr size_t kPedOf = 0x526E340u;   // Ped-only lookup
constexpr size_t kLawOf = 0x4F68B80u;
constexpr size_t kKnownOf = 0xC7FF90u;
constexpr size_t kChaseOf = 0x52FB8A0u;
constexpr size_t kLock = 0x92C73E8u;
constexpr size_t kEnter = 0x4B40u;
constexpr size_t kLeave = 0x4D9DAB0u;

constexpr uint8_t kKnownPrologue[8] = {0xB8u, 0x11u, 0x05u, 0x00u, 0x00u, 0x48u, 0x8Du, 0x15u};

constexpr size_t kEntIdOff = 0x9Cu;
constexpr size_t kTableOff = 0x58u;
constexpr size_t kBucketStride = 0x110u;
constexpr size_t kBucketSlots = 16u;
constexpr size_t kMaxBuckets = 64u;
constexpr size_t kMaxListItems = 8u;
constexpr int kMaxRecords = 16;

constexpr size_t kScoreOff = 0x5F28u;
constexpr size_t kChasesOff = 0x56F0u;
constexpr size_t kChaseScoreOff = 0xB1F0u;

constexpr uint32_t kLevelTag = 0x6B1418B5u;
constexpr uint32_t kLevelHashes[6] = {
    0xDCE6E966u, 0xB846A9F9u, 0x79899614u,
    0x622EEB4Eu, 0x5D81EFFBu, 0x9326A70Cu,
};

constexpr double kRaiseWaitSec = 0.4;

using PedOfFn = uintptr_t (*)(const Entity*);
using CompOfFn = uintptr_t (*)(uint32_t);
using ChaseOfFn = uintptr_t (*)(uint32_t, int);
using LockFn = void (*)(uintptr_t);

uintptr_t g_game = 0;
double g_raisedAt = -1.0;

struct LiveRecord {
    uint32_t force = 0;
    uintptr_t addr = 0;
};

struct LawLock {
    uintptr_t lockAddr = 0;
    LockFn leaveFn = nullptr;

    explicit LawLock(uintptr_t game) noexcept
        : lockAddr(game + kLock),
          leaveFn(reinterpret_cast<LockFn>(game + kLeave)) {
        reinterpret_cast<LockFn>(game + kEnter)(lockAddr);
    }

    ~LawLock() noexcept {
        leaveFn(lockAddr);
    }

    LawLock(const LawLock&) = delete;
    LawLock& operator=(const LawLock&) = delete;
};

bool validPtr(uintptr_t p) noexcept {
    return vh::isValidGamePtr(p);
}

int decodeLevel(uint32_t hash) noexcept {
    for (int i = 0; i < 6; ++i) {
        if (kLevelHashes[i] == hash) return i + 1;
    }
    return 0;
}

uintptr_t lookupComponent(Ped player, size_t compRva) noexcept {
    if (g_game == 0) return 0;
    uintptr_t pedPtr = 0;
    const PedOfFn fnPed = reinterpret_cast<PedOfFn>(g_game + kPedOf);
    if (!mem::guardedCall([fnPed, &player, &pedPtr]() noexcept {
            pedPtr = fnPed(&player);
        })) {
        return 0;
    }
    if (!validPtr(pedPtr)) return 0;

    uint32_t entId = 0;
    if (!mem::readVal<uint32_t>(pedPtr + kEntIdOff, entId)) return 0;

    uintptr_t compPtr = 0;
    const CompOfFn fnComp = reinterpret_cast<CompOfFn>(g_game + compRva);
    if (!mem::guardedCall([fnComp, entId, &compPtr]() noexcept {
            compPtr = fnComp(entId);
        })) {
        return 0;
    }
    return validPtr(compPtr) ? compPtr : 0;
}

uintptr_t lookupChase(uint32_t chaseId) noexcept {
    if (g_game == 0) return 0;
    uintptr_t chase = 0;
    const ChaseOfFn fnChase = reinterpret_cast<ChaseOfFn>(g_game + kChaseOf);
    if (!mem::guardedCall([fnChase, chaseId, &chase]() noexcept {
            chase = fnChase(chaseId, 0);
        })) {
        return 0;
    }
    return validPtr(chase) ? chase : 0;
}

template <typename Fn>
void walkHashTable(uintptr_t tableAddr, Fn&& fn) noexcept {
    uint32_t bucketCount = 0;
    uintptr_t firstBucket = 0;
    if (!mem::readVal<uint32_t>(tableAddr, bucketCount) ||
        !mem::readPtr(tableAddr + 8u, firstBucket)) {
        return;
    }
    if (!validPtr(firstBucket) || bucketCount > kMaxBuckets) return;

    uint8_t bucketBuf[kBucketStride]{};
    for (uint32_t b = 0; b < bucketCount; ++b) {
        const uintptr_t bAddr = firstBucket + static_cast<size_t>(b) * kBucketStride;
        if (!mem::readBytes(reinterpret_cast<const void*>(bAddr), bucketBuf, kBucketStride)) {
            continue;
        }
        for (size_t i = 0; i < kBucketSlots; ++i) {
            if (bucketBuf[i] >= 0x80) continue;
            uint32_t key = 0;
            uintptr_t val = 0;
            std::memcpy(&key, bucketBuf + 16u + i * 16u, sizeof(key));
            std::memcpy(&val, bucketBuf + 24u + i * 16u, sizeof(val));
            if (validPtr(val)) {
                fn(key, val);
            }
        }
    }
}

int gatherLiveRecords(Ped player, LiveRecord* out) noexcept {
    const uintptr_t knownComp = lookupComponent(player, kKnownOf);
    if (knownComp == 0) return 0;

    int found = 0;
    walkHashTable(knownComp + kTableOff, [&](uint32_t, uintptr_t forcesTable) noexcept {
        if (found >= kMaxRecords) return;
        walkHashTable(forcesTable, [&](uint32_t force, uintptr_t listPtr) noexcept {
            if (found >= kMaxRecords) return;
            uint32_t count = 0;
            uintptr_t itemsPtr = 0;
            if (!mem::readVal<uint32_t>(listPtr + 4u, count) ||
                !mem::readPtr(listPtr + 8u, itemsPtr)) {
                return;
            }
            if (!validPtr(itemsPtr)) return;
            const uint32_t limit = std::min<uint32_t>(count, static_cast<uint32_t>(kMaxListItems));
            for (uint32_t i = 0; i < limit && found < kMaxRecords; ++i) {
                uintptr_t recAddr = 0;
                if (!mem::readPtr(itemsPtr + static_cast<size_t>(i) * sizeof(uintptr_t), recAddr)) {
                    continue;
                }
                if (!validPtr(recAddr)) continue;
                uint32_t tag = 0;
                if (mem::readVal<uint32_t>(recAddr + kLevel + 4u, tag) && tag == kLevelTag) {
                    out[found++] = LiveRecord{force, recAddr};
                }
            }
        });
    });
    return found;
}

bool writeSlice(uintptr_t recAddr, const Record& src, size_t from, size_t to) noexcept {
    return mem::writeBytes(reinterpret_cast<void*>(recAddr + from), src.bytes.data() + from, to - from);
}

void writeSightings(uintptr_t lawComp, const std::array<uint8_t, kSightings * kSightingSlice>& seen) noexcept {
    for (size_t c = 0; c < kSightings; ++c) {
        const uintptr_t dst = lawComp + kChasesOff + c * kSighting + kSeenFrom;
        mem::writeBytes(reinterpret_cast<void*>(dst), seen.data() + c * kSightingSlice, kSightingSlice);
    }
}

}  // namespace

bool install() noexcept {
    g_game = 0;
    g_raisedAt = -1.0;
    if (!mem::isBuildSupported()) return false;
    const size_t sz = mem::imageSize();
    const uintptr_t img = mem::base();
    if (img == 0 || sz < kMinImageSize) return false;
    if (!mem::checkPrologue(kKnownOf, kKnownPrologue, sizeof(kKnownPrologue))) return false;
    g_game = img;
    return true;
}

void uninstall() noexcept {
    g_game = 0;
    g_raisedAt = -1.0;
}

bool isInstalled() noexcept {
    return g_game != 0;
}

int level(const Record& r) noexcept {
    uint32_t hash = 0;
    std::memcpy(&hash, r.bytes.data() + kLevel, sizeof(hash));
    return decodeLevel(hash);
}

bool hasRecords(const Known& k) noexcept {
    return !k.records.empty();
}

bool hasRecords(const std::shared_ptr<const Known>& k) noexcept {
    return k != nullptr && !k->records.empty();
}

std::shared_ptr<const Known> read(Ped player) {
    if (g_game == 0) return nullptr;

    auto snap = std::make_shared<Known>();
    snap->stars = nat::PLAYER::GET_PLAYER_WANTED_LEVEL(player);
    snap->inSight = snap->stars > 0 &&
                    nat::LAW::_GET_TIME_SINCE_LAST_SEEN_BY_LAW(player, 0, FALSE) < 1.0f;

    const uintptr_t lawComp = lookupComponent(player, kLawOf);
    if (lawComp == 0) return nullptr;

    {
        const LawLock guard(g_game);
        mem::readVal<int32_t>(lawComp + kScoreOff, snap->score);

        LiveRecord live[kMaxRecords]{};
        const int n = gatherLiveRecords(player, live);
        for (int i = 0; i < n; ++i) {
            uint32_t lvlHash = 0;
            if (!mem::readVal<uint32_t>(live[i].addr + kLevel, lvlHash)) continue;
            if (decodeLevel(lvlHash) == 0) continue;

            Record rec{};
            rec.force = live[i].force;
            if (mem::readBytes(reinterpret_cast<const void*>(live[i].addr), rec.bytes.data(), kRecordEnd)) {
                snap->records.push_back(rec);
            }
        }

        for (size_t c = 0; c < kSightings; ++c) {
            const uintptr_t src = lawComp + kChasesOff + c * kSighting + kSeenFrom;
            mem::readBytes(reinterpret_cast<const void*>(src),
                           snap->seen.data() + c * kSightingSlice, kSightingSlice);
        }
    }
    return snap;
}

void forget() noexcept {
    g_raisedAt = -1.0;
}

void clearAndCancel(Ped player) noexcept {
    nat::PLAYER::CLEAR_PLAYER_WANTED_LEVEL(player);
    nat::AUDIO::CANCEL_ALL_POLICE_REPORTS();
}

void calm(Ped player, bool suppress) noexcept {
    const BOOL flag = suppress ? TRUE : FALSE;
    nat::PLAYER::SET_POLICE_IGNORE_PLAYER(player, flag);
    nat::PLAYER::_SET_DISABLE_PLAYER_WANTED_LEVEL(player, flag);
    if (suppress) {
        nat::AUDIO::CANCEL_ALL_POLICE_REPORTS();
    }
}

bool goTo(Ped player, const Known& then) {
    if (g_game == 0) return true;
    const uintptr_t lawComp = lookupComponent(player, kLawOf);
    if (lawComp == 0) return true;

    const double nowSec = std::chrono::duration<double>(
                              std::chrono::steady_clock::now().time_since_epoch())
                              .count();
    const int curStars = nat::PLAYER::GET_PLAYER_WANTED_LEVEL(player);
    int topLevel = 0;
    int missing = 0;

    {
        const LawLock guard(g_game);
        LiveRecord live[kMaxRecords]{};
        const int liveCount = gatherLiveRecords(player, live);
        bool used[kMaxRecords]{};

        for (const Record& targetRec : then.records) {
            topLevel = std::max(topLevel, level(targetRec));
            int match = -1;
            for (int i = 0; i < liveCount; ++i) {
                if (!used[i] && live[i].force == targetRec.force) {
                    match = i;
                    break;
                }
            }
            if (match < 0) {
                ++missing;
                continue;
            }
            used[match] = true;
            writeSlice(live[match].addr, targetRec, kLook, kPairs);
            writeSlice(live[match].addr, targetRec, kPairs + 4u, kPairs + 8u);
            writeSlice(live[match].addr, targetRec, kLevel, kRecordEnd);
        }

        const uint32_t zeroLevel = 0;
        for (int i = 0; i < liveCount; ++i) {
            if (!used[i]) {
                mem::writeVal<uint32_t>(live[i].addr + kLevel, zeroLevel);
            }
        }
        writeSightings(lawComp, then.seen);
    }

    if (nowSec - g_raisedAt < kRaiseWaitSec) return false;

    const int wantStars = missing > 0 ? std::max(then.stars, topLevel) : then.stars;
    if (curStars == wantStars && missing == 0) {
        if (wantStars > 0) {
            int32_t curScore = 0;
            if (mem::readVal<int32_t>(lawComp + kScoreOff, curScore) && curScore != then.score) {
                const int32_t targetScore = static_cast<int32_t>(then.score);
                mem::writeVal<int32_t>(lawComp + kScoreOff, targetScore);
                uint32_t chaseId = 0;
                if (mem::readVal<uint32_t>(lawComp + kChasesOff, chaseId)) {
                    const uintptr_t chase = lookupChase(chaseId);
                    if (chase != 0) {
                        mem::writeVal<int32_t>(chase + kChaseScoreOff, targetScore);
                    }
                }
            }
        }
        return true;
    }

    if (curStars > wantStars || wantStars == 0) {
        clearAndCancel(player);
    }
    if (wantStars > 0) {
        nat::PLAYER::VI_RAISE_PLAYER_WANTED_LEVEL(player, wantStars);
    }
    if (wantStars > 0 || missing > 0) {
        g_raisedAt = nowSec;
    }
    return false;
}

}  // namespace rw::police
