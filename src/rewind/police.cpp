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
constexpr double kSlowPoliceMs = 10.0;
constexpr double kSlowLogCooldownSec = 2.0;

using PedOfFn = uintptr_t (*)(const Entity*);
using CompOfFn = uintptr_t (*)(uint32_t);
using ChaseOfFn = uintptr_t (*)(uint32_t, int);
using LockFn = void (*)(uintptr_t);

uintptr_t g_game = 0;
double g_raisedAt = -1.0;
double g_lastSlowLogAt = -10.0;

inline bool directRead() noexcept {
    return mem::testOps().read == nullptr;
}

inline bool directWrite() noexcept {
    return mem::testOps().write == nullptr;
}

double steadySeconds() noexcept {
    return std::chrono::duration<double>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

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

bool lookupEntId(Ped player, uint32_t& outEntId) noexcept {
    if (g_game == 0) return false;
    uintptr_t pedPtr = 0;
    const PedOfFn fnPed = reinterpret_cast<PedOfFn>(g_game + kPedOf);
    if (!mem::guardedCall([fnPed, &player, &pedPtr]() noexcept {
            pedPtr = fnPed(&player);
        })) {
        return false;
    }
    if (!validPtr(pedPtr)) return false;

    if (directRead()) {
        uint32_t entId = 0;
        if (!mem::guardedCall([pedPtr, &entId]() noexcept {
                std::memcpy(&entId, reinterpret_cast<const void*>(pedPtr + kEntIdOff), sizeof(entId));
            })) {
            return false;
        }
        outEntId = entId;
        return true;
    }
    return mem::readVal<uint32_t>(pedPtr + kEntIdOff, outEntId);
}

uintptr_t lookupCompById(uint32_t entId, size_t compRva) noexcept {
    if (g_game == 0) return 0;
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

template <typename T>
inline T loadPod(uintptr_t addr) noexcept {
    T v{};
    std::memcpy(&v, reinterpret_cast<const void*>(addr), sizeof(T));
    return v;
}

// Unsafe POD walker: caller must run inside mem::guardedCall with directRead() == true.
template <typename Fn>
void walkHashTableUnsafe(uintptr_t tableAddr, uint32_t& bucketsWalked, Fn&& fn) noexcept {
    const uint32_t bucketCount = loadPod<uint32_t>(tableAddr);
    const uintptr_t firstBucket = loadPod<uintptr_t>(tableAddr + 8u);
    if (!validPtr(firstBucket) || bucketCount > kMaxBuckets) return;

    for (uint32_t b = 0; b < bucketCount; ++b) {
        ++bucketsWalked;
        const uintptr_t bAddr = firstBucket + static_cast<size_t>(b) * kBucketStride;
        const uint8_t* marks = reinterpret_cast<const uint8_t*>(bAddr);
        for (size_t i = 0; i < kBucketSlots; ++i) {
            if (marks[i] >= 0x80) continue;
            const uint32_t key = loadPod<uint32_t>(bAddr + 16u + i * 16u);
            const uintptr_t val = loadPod<uintptr_t>(bAddr + 24u + i * 16u);
            if (validPtr(val)) {
                fn(key, val);
            }
        }
    }
}

int gatherLiveRecordsUnsafe(uintptr_t game, uint32_t entId, LiveRecord* out, uint32_t& bucketsWalked) noexcept {
    const CompOfFn fnKnown = reinterpret_cast<CompOfFn>(game + kKnownOf);
    const uintptr_t knownComp = fnKnown(entId);
    if (!validPtr(knownComp)) return 0;

    int found = 0;
    walkHashTableUnsafe(knownComp + kTableOff, bucketsWalked, [&](uint32_t, uintptr_t forcesTable) noexcept {
        if (found >= kMaxRecords) return;
        walkHashTableUnsafe(forcesTable, bucketsWalked, [&](uint32_t force, uintptr_t listPtr) noexcept {
            if (found >= kMaxRecords) return;
            const uint32_t count = loadPod<uint32_t>(listPtr + 4u);
            const uintptr_t itemsPtr = loadPod<uintptr_t>(listPtr + 8u);
            if (!validPtr(itemsPtr)) return;
            const uint32_t limit = std::min<uint32_t>(count, static_cast<uint32_t>(kMaxListItems));
            for (uint32_t i = 0; i < limit && found < kMaxRecords; ++i) {
                const uintptr_t recAddr = loadPod<uintptr_t>(itemsPtr + static_cast<size_t>(i) * sizeof(uintptr_t));
                if (!validPtr(recAddr)) continue;
                if (loadPod<uint32_t>(recAddr + kLevel + 4u) == kLevelTag) {
                    out[found++] = LiveRecord{force, recAddr};
                }
            }
        });
    });
    return found;
}

template <typename Fn>
void walkHashTableTest(uintptr_t tableAddr, uint32_t& bucketsWalked, Fn&& fn) noexcept {
    uint32_t bucketCount = 0;
    uintptr_t firstBucket = 0;
    if (!mem::readVal<uint32_t>(tableAddr, bucketCount) ||
        !mem::readPtr(tableAddr + 8u, firstBucket)) {
        return;
    }
    if (!validPtr(firstBucket) || bucketCount > kMaxBuckets) return;

    uint8_t bucketBuf[kBucketStride]{};
    for (uint32_t b = 0; b < bucketCount; ++b) {
        ++bucketsWalked;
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

int gatherLiveRecordsTest(uint32_t entId, LiveRecord* out, uint32_t& bucketsWalked) noexcept {
    const uintptr_t knownComp = lookupCompById(entId, kKnownOf);
    if (knownComp == 0) return 0;

    int found = 0;
    walkHashTableTest(knownComp + kTableOff, bucketsWalked, [&](uint32_t, uintptr_t forcesTable) noexcept {
        if (found >= kMaxRecords) return;
        walkHashTableTest(forcesTable, bucketsWalked, [&](uint32_t force, uintptr_t listPtr) noexcept {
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

bool writeSliceTest(uintptr_t recAddr, const Record& src, size_t from, size_t to) noexcept {
    return mem::writeBytes(reinterpret_cast<void*>(recAddr + from), src.bytes.data() + from, to - from);
}

void writeSightingsTest(uintptr_t lawComp, const std::array<uint8_t, kSightings * kSightingSlice>& seen) noexcept {
    for (size_t c = 0; c < kSightings; ++c) {
        const uintptr_t dst = lawComp + kChasesOff + c * kSighting + kSeenFrom;
        mem::writeBytes(reinterpret_cast<void*>(dst), seen.data() + c * kSightingSlice, kSightingSlice);
    }
}

void writeSliceUnsafe(uintptr_t recAddr, const uint8_t* srcBytes, size_t from, size_t to) noexcept {
    std::memcpy(reinterpret_cast<void*>(recAddr + from), srcBytes + from, to - from);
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

    const double t0 = steadySeconds();
    auto snap = std::make_shared<Known>();
    snap->stars = nat::PLAYER::GET_PLAYER_WANTED_LEVEL(player);
    snap->inSight = snap->stars > 0 &&
                    nat::LAW::_GET_TIME_SINCE_LAST_SEEN_BY_LAW(player, 0, FALSE) < 1.0f;

    uint32_t entId = 0;
    if (!lookupEntId(player, entId)) return nullptr;
    const uintptr_t lawComp = lookupCompById(entId, kLawOf);
    if (lawComp == 0) return nullptr;

    const double tLock0 = steadySeconds();
    uint32_t bucketsWalked = 0;
    int kept = 0;
    if (directRead()) {
        int32_t score = 0;
        uint32_t recForces[kMaxRecords]{};
        uint8_t recBytes[kMaxRecords][kRecordEnd]{};
        uint8_t seenBuf[kSightings * kSightingSlice]{};
        {
            const LawLock guard(g_game);
            const uintptr_t game = g_game;
            mem::guardedCall([game, lawComp, entId, &score, &recForces, &recBytes,
                              &seenBuf, &kept, &bucketsWalked]() noexcept {
                score = loadPod<int32_t>(lawComp + kScoreOff);
                LiveRecord live[kMaxRecords]{};
                const int n = gatherLiveRecordsUnsafe(game, entId, live, bucketsWalked);
                for (int i = 0; i < n; ++i) {
                    const uint32_t lvlHash = loadPod<uint32_t>(live[i].addr + kLevel);
                    if (decodeLevel(lvlHash) == 0) continue;
                    recForces[kept] = live[i].force;
                    std::memcpy(recBytes[kept], reinterpret_cast<const void*>(live[i].addr), kRecordEnd);
                    ++kept;
                }
                for (size_t c = 0; c < kSightings; ++c) {
                    const uintptr_t src = lawComp + kChasesOff + c * kSighting + kSeenFrom;
                    std::memcpy(seenBuf + c * kSightingSlice, reinterpret_cast<const void*>(src), kSightingSlice);
                }
            });
        }
        snap->score = score;
        snap->records.reserve(static_cast<size_t>(kept));
        for (int i = 0; i < kept; ++i) {
            Record rec{};
            rec.force = recForces[i];
            std::memcpy(rec.bytes.data(), recBytes[i], kRecordEnd);
            snap->records.push_back(rec);
        }
        std::memcpy(snap->seen.data(), seenBuf, sizeof(seenBuf));
    } else {
        const LawLock guard(g_game);
        mem::readVal<int32_t>(lawComp + kScoreOff, snap->score);

        LiveRecord live[kMaxRecords]{};
        const int n = gatherLiveRecordsTest(entId, live, bucketsWalked);
        for (int i = 0; i < n; ++i) {
            uint32_t lvlHash = 0;
            if (!mem::readVal<uint32_t>(live[i].addr + kLevel, lvlHash)) continue;
            if (decodeLevel(lvlHash) == 0) continue;

            Record rec{};
            rec.force = live[i].force;
            if (mem::readBytes(reinterpret_cast<const void*>(live[i].addr), rec.bytes.data(), kRecordEnd)) {
                snap->records.push_back(rec);
                ++kept;
            }
        }

        for (size_t c = 0; c < kSightings; ++c) {
            const uintptr_t src = lawComp + kChasesOff + c * kSighting + kSeenFrom;
            mem::readBytes(reinterpret_cast<const void*>(src),
                           snap->seen.data() + c * kSightingSlice, kSightingSlice);
        }
    }

    const double tEnd = steadySeconds();
    const double totalMs = (tEnd - t0) * 1000.0;
    if (totalMs >= kSlowPoliceMs && tEnd - g_lastSlowLogAt >= kSlowLogCooldownSec) {
        g_lastSlowLogAt = tEnd;
        mem::logf("Rewind: slow police::read total=%.1fms (natives=%.1fms lock=%.1fms buckets=%u records=%d)",
                  totalMs, (tLock0 - t0) * 1000.0, (tEnd - tLock0) * 1000.0, bucketsWalked, kept);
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
    uint32_t entId = 0;
    if (!lookupEntId(player, entId)) return true;
    const uintptr_t lawComp = lookupCompById(entId, kLawOf);
    if (lawComp == 0) return true;

    const double nowSec = steadySeconds();
    const int curStars = nat::PLAYER::GET_PLAYER_WANTED_LEVEL(player);
    int topLevel = 0;
    int missing = 0;

    if (directRead() && directWrite()) {
        const size_t recCount = std::min<size_t>(then.records.size(), static_cast<size_t>(kMaxRecords));
        uint32_t targetForces[kMaxRecords]{};
        const uint8_t* targetPtrs[kMaxRecords]{};
        for (size_t i = 0; i < recCount; ++i) {
            topLevel = std::max(topLevel, level(then.records[i]));
            targetForces[i] = then.records[i].force;
            targetPtrs[i] = then.records[i].bytes.data();
        }
        const uint8_t* seenPtr = then.seen.data();
        const uintptr_t game = g_game;
        {
            const LawLock guard(g_game);
            mem::guardedCall([game, lawComp, entId, recCount, &targetForces, &targetPtrs,
                              seenPtr, &missing]() noexcept {
                LiveRecord live[kMaxRecords]{};
                uint32_t dummyBuckets = 0;
                const int liveCount = gatherLiveRecordsUnsafe(game, entId, live, dummyBuckets);
                bool used[kMaxRecords]{};

                for (size_t ti = 0; ti < recCount; ++ti) {
                    int match = -1;
                    for (int i = 0; i < liveCount; ++i) {
                        if (!used[i] && live[i].force == targetForces[ti]) {
                            match = i;
                            break;
                        }
                    }
                    if (match < 0) {
                        ++missing;
                        continue;
                    }
                    used[match] = true;
                    writeSliceUnsafe(live[match].addr, targetPtrs[ti], kLook, kPairs);
                    writeSliceUnsafe(live[match].addr, targetPtrs[ti], kPairs + 4u, kPairs + 8u);
                    writeSliceUnsafe(live[match].addr, targetPtrs[ti], kLevel, kRecordEnd);
                }

                const uint32_t zeroLevel = 0;
                for (int i = 0; i < liveCount; ++i) {
                    if (!used[i]) {
                        std::memcpy(reinterpret_cast<void*>(live[i].addr + kLevel), &zeroLevel, sizeof(zeroLevel));
                    }
                }
                for (size_t c = 0; c < kSightings; ++c) {
                    const uintptr_t dst = lawComp + kChasesOff + c * kSighting + kSeenFrom;
                    std::memcpy(reinterpret_cast<void*>(dst), seenPtr + c * kSightingSlice, kSightingSlice);
                }
            });
        }
        for (size_t i = recCount; i < then.records.size(); ++i) {
            topLevel = std::max(topLevel, level(then.records[i]));
            ++missing;
        }
    } else {
        const LawLock guard(g_game);
        LiveRecord live[kMaxRecords]{};
        uint32_t dummyBuckets = 0;
        const int liveCount = gatherLiveRecordsTest(entId, live, dummyBuckets);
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
            writeSliceTest(live[match].addr, targetRec, kLook, kPairs);
            writeSliceTest(live[match].addr, targetRec, kPairs + 4u, kPairs + 8u);
            writeSliceTest(live[match].addr, targetRec, kLevel, kRecordEnd);
        }

        const uint32_t zeroLevel = 0;
        for (int i = 0; i < liveCount; ++i) {
            if (!used[i]) {
                mem::writeVal<uint32_t>(live[i].addr + kLevel, zeroLevel);
            }
        }
        writeSightingsTest(lawComp, then.seen);
    }

    if (nowSec - g_raisedAt < kRaiseWaitSec) return false;

    const int wantStars = missing > 0 ? std::max(then.stars, topLevel) : then.stars;
    if (curStars == wantStars && missing == 0) {
        if (wantStars > 0) {
            if (directRead() && directWrite()) {
                const int32_t targetScore = static_cast<int32_t>(then.score);
                uint32_t chaseId = 0;
                bool needChase = false;
                mem::guardedCall([lawComp, targetScore, &chaseId, &needChase]() noexcept {
                    const int32_t curScore = loadPod<int32_t>(lawComp + kScoreOff);
                    if (curScore != targetScore) {
                        std::memcpy(reinterpret_cast<void*>(lawComp + kScoreOff), &targetScore, sizeof(targetScore));
                        chaseId = loadPod<uint32_t>(lawComp + kChasesOff);
                        needChase = true;
                    }
                });
                if (needChase) {
                    const uintptr_t chase = lookupChase(chaseId);
                    if (chase != 0) {
                        mem::guardedCall([chase, targetScore]() noexcept {
                            std::memcpy(reinterpret_cast<void*>(chase + kChaseScoreOff), &targetScore, sizeof(targetScore));
                        });
                    }
                }
            } else {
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
