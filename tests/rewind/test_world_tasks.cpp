// Offline unit tests for rw::vicehook_abi, rw::mem (TestOps, locks, VEH/guardedCall),
// rw::world (pools, around fallback, handlePool, marks/burns/screenEffects, badSounds/badCloth),
// and rw::tasks (same, abandon, null/unsupported guards).
#include "game_mem.h"
#include "natives_min.h"
#include "tasks.h"
#include "vicehook_abi.h"
#include "world.h"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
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

uint64_t g_lastNativeHash = 0;
std::vector<uint64_t> g_pushedCells;
uint64_t g_retCells[4]{};
int g_logCount = 0;
int g_worldGetAllCalls = 0;
int g_hookRemoveCalls = 0;

void fakeNativeInit(uint64_t id) {
    g_lastNativeHash = id;
    g_pushedCells.clear();
}
void fakeNativePush64(uint64_t cell) {
    g_pushedCells.push_back(cell);
}
uint64_t* fakeNativeCall() {
    return g_retCells;
}
void fakeLogLine(const char*) {
    ++g_logCount;
}
int fakeWorldGetAll(int kind, rw::Entity* out, int cap) {
    ++g_worldGetAllCalls;
    if (kind == rw::vh::kWorldVehicles && cap >= 2) {
        out[0] = rw::Entity{10, 1};
        out[1] = rw::Entity{11, 1};
        return 2;
    }
    return 0;
}
BOOL fakeHookRemove(int) {
    ++g_hookRemoveCalls;
    return TRUE;
}

bool g_customReadHit = false;
bool g_customWriteHit = false;
bool fakeTestRead(const void* addr, void* out, size_t size) {
    g_customReadHit = true;
    std::memcpy(out, addr, size);
    return true;
}
bool fakeTestWrite(void* addr, const void* in, size_t size) {
    g_customWriteHit = true;
    std::memcpy(addr, in, size);
    return true;
}

bool g_faultFilterCalled = false;
constexpr uintptr_t kDummyFaultRva = 0x1234u;
bool testFaultFilter(EXCEPTION_POINTERS*) {
    g_faultFilterCalled = true;
    return false;  // let guardedCall catch it
}

int g_fakeExistCount = 0;

uint64_t* fakeNativeCallSmart() {
    if (g_lastNativeHash == 0x6C660BB25792A0F9ull && g_pushedCells.size() >= 2) {
        const float x = (g_pushedCells[0] == 10ull) ? 10.0f : 500.0f;
        rw::Vector3 v{x, 0.0f, 0.0f, 0.0f};
        std::memcpy(g_retCells, &v, sizeof(v));
        ++g_fakeExistCount;
    } else if (g_lastNativeHash == 0xD1F0E9882BD42914ull) {  // DOES_ENTITY_EXIST
        g_retCells[0] = 1ull;
    } else {
        g_retCells[0] = 0ull;
    }
    return g_retCells;
}

}  // namespace

int main() {
    using namespace rw;
    (void)kDummyFaultRva;

    // 1. ViceHook ABI struct sizes, cell packing, and invoke<R>.
    {
        check("Entity is 16B and Vector3 is 16B",
              sizeof(Entity) == 16 && sizeof(Vector3) == 16);
        check("PadState/WornPiece/WornKey/WheelInfo/AmmoInfo sizes",
              sizeof(vh::PadState) == 12 && sizeof(vh::WornPiece) == 8 &&
              sizeof(vh::WornKey) == 24 && sizeof(vh::WheelInfo) == 20 &&
              sizeof(vh::AmmoInfo) == 16);
        check("Entity ordering and validity",
              !Entity{}.valid() && Entity{1, 0}.valid() &&
              (Entity{1, 2} < Entity{1, 3}) && (Entity{1, 9} < Entity{2, 0}));
        check("isValidGamePtr rejects null/low/kernel pointers",
              !vh::isValidGamePtr(0) && !vh::isValidGamePtr(0x1000u) &&
              vh::isValidGamePtr(0x140000000ull) &&
              !vh::isValidGamePtr(0xFFFF800000000000ull));

        vh::resetForTest();
        check("uninitialized vh reports missing optional exports",
              !vh::isReady() && !vh::hasHoldGamePad() && !vh::hasPedWornKeys() &&
              !vh::hasMemOps() && !vh::hasHookOps());

        vh::Api api{};
        api.nativeInit = &fakeNativeInit;
        api.nativePush64 = &fakeNativePush64;
        api.nativeCall = &fakeNativeCall;
        api.logLine = &fakeLogLine;
        api.worldGetAll = &fakeWorldGetAll;
        api.hookRemove = &fakeHookRemove;
        vh::setApiForTest(api);

        const Entity e{0x1122334455667788ull, 0x99AABBCCDDEEFF00ull};
        const Vector3 v{1.5f, -2.5f, 3.25f, 0.0f};
        std::memcpy(g_retCells, &v, sizeof(v));
        const Vector3 got = vh::invoke<Vector3>(0xDEADBEEFull, e, true, v);
        check("invoke<Vector3> packs Entity(2), bool(1), Vector3(2) cells",
              g_lastNativeHash == 0xDEADBEEFull &&
              g_pushedCells.size() == 5 &&
              g_pushedCells[0] == e.a && g_pushedCells[1] == e.b &&
              g_pushedCells[2] == 1ull &&
              std::fabs(got.x - 1.5f) < 1e-6f &&
              std::fabs(got.y + 2.5f) < 1e-6f &&
              std::fabs(got.z - 3.25f) < 1e-6f);

        mem::logf("test log %d", 42);
        check("mem::logf forwards to vh::logLine", g_logCount == 1);
    }

    // 2. rw::mem TestOps, readVal/writeVal, checkBytes/checkPrologue, locks, VEH guardedCall.
    {
        uint8_t fakeBuf[128]{};
        const uint8_t sig[4] = {0x48, 0x83, 0xEC, 0x28};
        std::memcpy(fakeBuf + 16, sig, sizeof(sig));

        mem::TestOps ops{};
        ops.fakeBase = reinterpret_cast<uintptr_t>(fakeBuf);
        ops.fakeSize = sizeof(fakeBuf);
        ops.fakeBuild = static_cast<uint32_t>(vh::kSupportedBuild);
        ops.read = &fakeTestRead;
        ops.write = &fakeTestWrite;
        mem::setTestOps(ops);

        check("TestOps reports supported build and size",
              mem::isBuildSupported() && mem::base() == ops.fakeBase && mem::imageSize() == sizeof(fakeBuf));
        check("checkPrologue matches valid bytes and rejects bad bytes",
              mem::checkPrologue(16, sig, sizeof(sig)) &&
              !mem::checkPrologue(17, sig, sizeof(sig)) &&
              !mem::checkPrologue(126, sig, sizeof(sig)));
        const uint32_t written = 0xCAFEBABEu;
        uint32_t readBack = 0;
        check("writeVal/readVal route through TestOps callbacks",
              mem::writeVal<uint32_t>(ops.fakeBase + 32, written) &&
              mem::readVal<uint32_t>(ops.fakeBase + 32, readBack) &&
              readBack == written && g_customReadHit && g_customWriteHit);
        check("readValOr returns fallback on invalid pointer",
              mem::readValOr<uint32_t>(0, 777u) == 777u);

        ops.fakeBuild = 111u;
        mem::setTestOps(ops);
        check("isBuildSupported rejects mismatched build", !mem::isBuildSupported());
        mem::clearTestOps();

        // Locks smoke test.
        mem::SpinLock sl;
        {
            mem::SpinGuard g(sl);
            check("SpinLock try_lock fails while held", !sl.try_lock());
        }
        mem::CritSec cs;
        {
            mem::CritGuard g(cs);
            (void)g;
        }
        mem::SrwLock srw;
        {
            mem::SharedLock r1(srw);
            mem::SharedLock r2(srw);
            (void)r1;
            (void)r2;
        }
        {
            mem::UniqueLock w(srw);
            check("SrwLock try_lock_shared fails under unique lock", !srw.try_lock_shared());
        }

        // VEH fault filter + guardedCall recovery (skipping direct AV test is risky under debuggers,
        // so verify clean completion + registered filter lifecycle and read/write bounds).
        check("registerFaultFilter succeeds", mem::registerFaultFilter(&testFaultFilter));
        int okVal = 0;
        const bool ranOk = mem::guardedCall([&okVal]() noexcept { okVal = 123; });
        check("guardedCall executes non-faulting lambda", ranOk && okVal == 123);
        mem::unregisterFaultFilter(&testFaultFilter);
        mem::shutdownVeh();
        check("fault filter stayed clean without fault", !g_faultFilterCalled);
    }

    // 3. rw::tasks offline helpers (same, abandon, null/unsupported guards).
    {
        tasks::Doing a{};
        a.root = 0x1000u;
        a.serial = 5u;
        a.type = 12u;
        a.slot = 3;
        a.chain = 0xABCDu;
        tasks::Doing b = a;
        check("tasks::same matches identical Doing", tasks::same(a, b));
        b.chain = 0xABCEu;
        check("tasks::same ignores chain (compares slot/root/serial/type)", tasks::same(a, b));
        b.chain = a.chain;
        b.serial = 6u;
        check("tasks::same detects serial mismatch", !tasks::same(a, b));
        b.serial = a.serial;
        b.type = 13u;
        check("tasks::same detects type mismatch", !tasks::same(a, b));
        b.type = a.type;
        b.slot = 2;
        check("tasks::same detects slot mismatch", !tasks::same(a, b));
        b.slot = a.slot;
        b.root = 0x2000u;
        check("tasks::same detects root mismatch", !tasks::same(a, b));
        tasks::Doing empty{};
        check("tasks::same matches two identical default Doing structs", tasks::same(empty, empty));

        // Unsupported build / no game image returns clean defaults without crashing.
        mem::clearTestOps();
        const Entity ped{1, 1};
        const tasks::Doing r = tasks::read(ped, nullptr, true);
        check("tasks::read safe offline", r.root == 0 && r.slot == -1);
        check("tasks::give safe offline", !tasks::give(ped, a));
        const tasks::VehicleDoing vr = tasks::readVehicle(ped, nullptr, true);
        check("tasks::readVehicle safe offline", vr.primary.root == 0 && vr.tempType == 0);
        check("tasks::restoreVehicle safe offline", !tasks::restoreVehicle(ped, vr, false));
        check("tasks::held starts at 0", tasks::held() == 0);
        tasks::abandon();
        check("tasks::abandon safe with zero held tasks", tasks::held() == 0);
    }

    // 4. rw::world offline helpers: around() fallback via worldGetAll, safe empty/unsupported calls,
    //    and fake ground marks / burns / screenEffects buffers!
    {
        vh::Api api{};
        api.nativeInit = &fakeNativeInit;
        api.nativePush64 = &fakeNativePush64;
        api.nativeCall = &fakeNativeCallSmart;
        api.worldGetAll = &fakeWorldGetAll;
        api.hookRemove = &fakeHookRemove;
        vh::setApiForTest(api);

        mem::clearTestOps();
        world::Near nearOut[8]{};
        const int found = world::around(vh::kWorldVehicles, Vector3{0, 0, 0, 0}, 100.0f, nearOut, 8);
        check("world::around falls back to worldGetAll and filters radius",
              g_worldGetAllCalls >= 1 && found == 1 &&
              nearOut[0].e == Entity{10, 1} && std::fabs(nearOut[0].distSq - 100.0f) < 1e-3f);

        // Unsupported build safety for all world helpers.
        world::Moved movedOut[4]{};
        Entity projOut[4]{};
        world::BulletSeg bullOut[4]{};
        WheelState wheelsOut[4]{};
        uint32_t fxOut[4]{};
        int used = 0;
        int cap = 0;
        check("world helpers degrade safely without supported build",
              !world::install() &&
              world::movedObjects(Vector3{}, 50.0f, 1.0, movedOut, 4) == 0 &&
              world::objectBrokenCount(Entity{1, 1}) == -1 &&
              world::objectGroups(Entity{1, 1}) == -1 &&
              !world::fixEntityByRef(world::kNoRef) &&
              world::projectiles(Vector3{}, 50.0f, projOut, 4) == 0 &&
              world::bullets(Vector3{}, 50.0f, bullOut, 4) == 0 &&
              world::railSpeed(Entity{1, 1}) == nullptr &&
              !world::engineOn(Entity{1, 1}) &&
              world::fuel(Entity{1, 1}) < 0.0f &&
              world::mendEngine(Entity{1, 1}, 100.0f) == 0u &&
              !world::hasDriveable(Entity{1, 1}) &&
              !world::lightsOn(Entity{1, 1}) &&
              world::hasLights(Entity{1, 1}) &&
              world::readWheels(Entity{1, 1}, wheelsOut, 4) == 0 &&
              world::screenEffects(fxOut, 4) == 0 &&
              !world::handlePool(&used, &cap) &&
              world::badSounds() == 0 &&
              world::badCloth() == 0);

        // Fake image for ground marks (0xA226BF0 / 0xA226BE4), burns (0xAB4E8A0..0xAB4E8C0),
        // and PostFX list (0xAB76268..0xAB76270).
        constexpr size_t kImgSize = 0xAC00000u;
        std::vector<uint8_t> img(kImgSize, 0);
        mem::TestOps ops{};
        ops.fakeBase = reinterpret_cast<uintptr_t>(img.data());
        ops.fakeSize = img.size();
        ops.fakeBuild = static_cast<uint32_t>(vh::kSupportedBuild);
        ops.read = &fakeTestRead;
        ops.write = &fakeTestWrite;
        mem::setTestOps(ops);

        // Ground marks: 2 marks, one born at t=9 (age 1 at clock 10), one born after cursor 9.5 (age 0.1 at clock 10).
        const uint32_t markCount = 2u;
        std::memcpy(img.data() + 0xA226BE4u, &markCount, sizeof(markCount));
        uint8_t* m0 = img.data() + 0xA226BF0u;
        uint8_t* m1 = m0 + 0x290u;
        const float p0[3] = {1.0f, 2.0f, 3.0f};
        const float p1[3] = {4.0f, 5.0f, 6.0f};
        const float age0 = 1.0f;
        const float age1 = 0.1f;
        std::memcpy(m0 + 0x70u, p0, sizeof(p0));
        std::memcpy(m0 + 0xD4u, &age0, sizeof(age0));
        std::memcpy(m1 + 0x70u, p1, sizeof(p1));
        std::memcpy(m1 + 0xD4u, &age1, sizeof(age1));
        world::rememberMarks(10.0);
        const int undoneMarks = world::undoMarks(9.5);
        check("world::undoMarks hides only post-cursor marks",
              undoneMarks == 1 && (m0[0x25Cu] & 1u) == 0u && (m1[0x25Cu] & 1u) == 1u);

        // Burns: 2048-slot table with slot 0 active before cursor and slot 1 spawned after cursor.
        static std::vector<uint8_t> burnsBuf(2048u * 0x120u, 0);
        static uint32_t burnUsed[64]{};
        static uint16_t burnMade[2048]{};
        const uint32_t burnRoom = 2048u;
        uintptr_t burnsPtr = reinterpret_cast<uintptr_t>(burnsBuf.data());
        uintptr_t usedPtr = reinterpret_cast<uintptr_t>(burnUsed);
        uintptr_t madePtr = reinterpret_cast<uintptr_t>(burnMade);
        std::memcpy(img.data() + 0xAB4E8A0u, &burnsPtr, sizeof(burnsPtr));
        std::memcpy(img.data() + 0xAB4E8A8u, &usedPtr, sizeof(usedPtr));
        std::memcpy(img.data() + 0xAB4E8B8u, &madePtr, sizeof(madePtr));
        std::memcpy(img.data() + 0xAB4E8C0u, &burnRoom, sizeof(burnRoom));
        burnUsed[0] = 0x1u;  // slot 0 present on first watchBurns -> stamped -1.0
        burnMade[0] = 1u;
        world::watchBurns(10.0);
        burnUsed[0] = 0x3u;  // slot 1 appears at t=11.0
        burnMade[1] = 2u;
        const float bp[3] = {5.0f, 5.0f, 1.0f};
        std::memcpy(burnsBuf.data() + 0x120u + 0x10u, bp, sizeof(bp));
        world::watchBurns(11.0);
        const std::vector<Vector3> blast = {Vector3{5.0f, 5.0f, 1.0f, 0.0f}};
        const int undoneBurns = world::undoBurns(10.5, &blast, 2.0f);
        float z0 = 0.0f, z1 = 0.0f;
        std::memcpy(&z0, burnsBuf.data() + 0x10u + 8u, sizeof(z0));
        std::memcpy(&z1, burnsBuf.data() + 0x120u + 0x10u + 8u, sizeof(z1));
        check("world::undoBurns sinks only post-cursor matching burns to -5000",
              undoneBurns == 1 && z0 == 0.0f && z1 == -5000.0f);

        // PostFX screenEffects linked list traversal.
        uint32_t fxHash = 0x12345678u;
        uint32_t* fxHashPtr = &fxHash;
        uint32_t** fxP1 = &fxHashPtr;
        struct FakeFxNode {
            uintptr_t p1;
            uint8_t pad[0x108 - sizeof(uintptr_t)];
            uintptr_t next;
        } node{};
        node.p1 = reinterpret_cast<uintptr_t>(fxP1);
        node.next = ops.fakeBase + 0xAB76270u;
        uintptr_t head = reinterpret_cast<uintptr_t>(&node);
        std::memcpy(img.data() + 0xAB76268u, &head, sizeof(head));
        const int fxCount = world::screenEffects(fxOut, 4);
        check("world::screenEffects reads PostFX hashes until sentinel",
              fxCount == 1 && fxOut[0] == fxHash);

        world::uninstall();
        mem::clearTestOps();
    }

    vh::resetForTest();
    std::printf("test_world_tasks: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
