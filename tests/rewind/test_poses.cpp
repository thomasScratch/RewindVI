// Offline unit tests for src/rewind/poses.h & poses.cpp against a fake skeleton layout.
#include "game_mem.h"
#include "poses.h"
#include "vicehook_abi.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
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

constexpr int kBones = 3;
constexpr size_t kImgSize = 0x6000000u;

constexpr uintptr_t kEntityOf = 0x4372D0u;
constexpr uintptr_t kSkeletonOf = 0x4E258A0u;
constexpr uintptr_t kPass = 0x4DA5740u;
constexpr uintptr_t kPostPass = 0x4EECDC0u;
constexpr uintptr_t kWheels = 0x4E2A0D0u;
constexpr uintptr_t kPoseJob = 0x48AB3F0u;
constexpr uintptr_t kCopyJob = 0x48ADB00u;
constexpr uintptr_t kClothJob = 0x48B0590u;

constexpr uint8_t kSigEntityOf[13] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x38};
constexpr uint8_t kSigSkeletonOf[9] = {
    0x56, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x89, 0xCE, 0xE8};
constexpr uint8_t kSigPass[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kSigPostPass[12] = {
    0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x78, 0xC5, 0xF8, 0x29};
constexpr uint8_t kSigWheels[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53, 0xB8, 0xA0};
constexpr uint8_t kSigPoseJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x56, 0x57, 0x53, 0x48, 0x83, 0xEC, 0x30, 0x48};
constexpr uint8_t kSigCopyJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};
constexpr uint8_t kSigClothJob[12] = {
    0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x56, 0x57, 0x55, 0x53};

uint8_t* g_img = nullptr;
float g_rows[(2 * (kBones + 2) + 1) * 12 + 8]{};
uint8_t g_skeleton[0x200]{};
uint8_t g_part[0x80]{};
uint8_t g_partExtra[0x80]{};
uint8_t g_ped[0x40]{};
float g_animation = 0.0f;
float g_clothStepSeen = 0.0f;
int g_nextHookId = 1;

void (*g_passDetour)(uint8_t*, void*, void*) = nullptr;
void (*g_postDetour)(void*, float, void*) = nullptr;
void (*g_wheelsDetour)(uint8_t*) = nullptr;
uint8_t (*g_poseJobDetour)(uint8_t*) = nullptr;
uint8_t (*g_copyJobDetour)(uint8_t*) = nullptr;
uint8_t (*g_clothDetour)(uint8_t*) = nullptr;

float* boneRow(int i) { return g_rows + (kBones + 1 + i) * 12; }
float* localRow(int i) { return g_rows + i * 12; }

void fakePass(uint8_t* skel, void*, void*) {
    const int n = *reinterpret_cast<int*>(skel + 0x1D8);
    for (int i = 0; i < n; ++i) {
        const float row[12] = {
            0.0f, 0.0f, 0.0f, 1.0f,
            g_animation, static_cast<float>(i), 0.0f, 0.0f,
            1.05f, 1.05f, 1.05f, 0.0f,
        };
        std::memcpy(g_rows + i * 12, row, sizeof(row));
        std::memcpy(g_rows + (n + 1 + i) * 12, row, sizeof(row));
    }
}

void fakePostPass(void*, float, void*) {
    boneRow(2)[4] = 99.0f;
}

void fakeTurnWheels(uint8_t*) {
    boneRow(0)[4] = 77.0f;
}

uint8_t fakePoseJob(uint8_t* job) {
    g_passDetour(*reinterpret_cast<uint8_t**>(job + 0x30),
                 *reinterpret_cast<void**>(job + 0x28),
                 *reinterpret_cast<void**>(job + 0x38));
    return 1;
}

uint8_t fakeCopyJob(uint8_t* job) {
    std::memcpy(*reinterpret_cast<void**>(job + 0x28),
                *reinterpret_cast<void**>(job + 0x30),
                *reinterpret_cast<uint32_t*>(job + 0x50));
    return 1;
}

uint8_t fakeClothJob(uint8_t* job) {
    g_clothStepSeen = *reinterpret_cast<float*>(job + 0x48);
    return 1;
}

void* fakeEntityOf(void*) { return g_ped; }
void* fakeSkeletonOf(void*) { return g_skeleton; }

void putJump(size_t rva, void* fn) {
    uint8_t code[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};
    std::memcpy(code + 2, &fn, 8);
    std::memcpy(g_img + rva, code, sizeof(code));
}

BOOL fakeMemRead(const void* addr, void* out, size_t size) {
    std::memcpy(out, addr, size);
    return TRUE;
}
BOOL fakeMemWrite(void* addr, const void* in, size_t size) {
    std::memcpy(addr, in, size);
    return TRUE;
}
uint32_t fakeGameVersion() { return static_cast<uint32_t>(rw::vh::kSupportedBuild); }
void* fakeGameImage(size_t* size) {
    if (size != nullptr) *size = kImgSize;
    return g_img;
}
int fakeHookInstall(HMODULE, void* target, void* detour, void** original, const void*, int) {
    const uintptr_t rva = static_cast<uint8_t*>(target) - g_img;
    if (rva == kPass) {
        g_passDetour = reinterpret_cast<void (*)(uint8_t*, void*, void*)>(detour);
        *original = reinterpret_cast<void*>(&fakePass);
        return g_nextHookId++;
    }
    if (rva == kPostPass) {
        g_postDetour = reinterpret_cast<void (*)(void*, float, void*)>(detour);
        *original = reinterpret_cast<void*>(&fakePostPass);
        return g_nextHookId++;
    }
    if (rva == kWheels) {
        g_wheelsDetour = reinterpret_cast<void (*)(uint8_t*)>(detour);
        *original = reinterpret_cast<void*>(&fakeTurnWheels);
        return g_nextHookId++;
    }
    if (rva == kPoseJob) {
        g_poseJobDetour = reinterpret_cast<uint8_t (*)(uint8_t*)>(detour);
        *original = reinterpret_cast<void*>(&fakePoseJob);
        return g_nextHookId++;
    }
    if (rva == kCopyJob) {
        g_copyJobDetour = reinterpret_cast<uint8_t (*)(uint8_t*)>(detour);
        *original = reinterpret_cast<void*>(&fakeCopyJob);
        return g_nextHookId++;
    }
    if (rva == kClothJob) {
        g_clothDetour = reinterpret_cast<uint8_t (*)(uint8_t*)>(detour);
        *original = reinterpret_cast<void*>(&fakeClothJob);
        return g_nextHookId++;
    }
    return 0;
}
BOOL fakeHookRemove(int) { return TRUE; }

}  // namespace

int main() {
    using namespace rw;

    g_img = static_cast<uint8_t*>(
        VirtualAlloc(nullptr, kImgSize, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE));
    if (g_img == nullptr) {
        std::printf("FAIL  VirtualAlloc failed\n");
        return 1;
    }

    vh::Api api{};
    api.getGameVersion = &fakeGameVersion;
    api.getGameImage = &fakeGameImage;
    api.memRead = &fakeMemRead;
    api.memWrite = &fakeMemWrite;
    api.hookInstall = &fakeHookInstall;
    api.hookRemove = &fakeHookRemove;
    vh::setApiForTest(api);

    // Bad prologues fail install cleanly.
    check("install rejects bad prologues", !poses::install());

    std::memcpy(g_img + kEntityOf, kSigEntityOf, sizeof(kSigEntityOf));
    std::memcpy(g_img + kSkeletonOf, kSigSkeletonOf, sizeof(kSigSkeletonOf));
    std::memcpy(g_img + kPass, kSigPass, sizeof(kSigPass));
    std::memcpy(g_img + kPostPass, kSigPostPass, sizeof(kSigPostPass));
    std::memcpy(g_img + kWheels, kSigWheels, sizeof(kSigWheels));
    std::memcpy(g_img + kPoseJob, kSigPoseJob, sizeof(kSigPoseJob));
    std::memcpy(g_img + kCopyJob, kSigCopyJob, sizeof(kSigCopyJob));
    std::memcpy(g_img + kClothJob, kSigClothJob, sizeof(kSigClothJob));

    check("install succeeds with valid prologues", poses::install());

    putJump(kEntityOf, reinterpret_cast<void*>(&fakeEntityOf));
    putJump(kSkeletonOf, reinterpret_cast<void*>(&fakeSkeletonOf));

    void* rowsPtr = g_rows;
    void* partPtr = g_part;
    std::memcpy(g_skeleton, &rowsPtr, 8);
    *reinterpret_cast<int*>(g_skeleton + 0x14) = 1;
    std::memcpy(g_skeleton + 0x18, &partPtr, 8);
    *reinterpret_cast<int*>(g_skeleton + 0x1D8) = kBones;
    *reinterpret_cast<int*>(g_skeleton + 0x1D0) = kBones;
    *reinterpret_cast<uint16_t*>(g_part + 0x6C) = kBones;
    static int16_t parents[kBones] = {-1, 0, 1};
    void* parentsPtr = parents;
    std::memcpy(g_part + 0x40, &parentsPtr, 8);
    auto* map = reinterpret_cast<int16_t*>(g_rows + (2 * kBones + 1) * 12);
    for (int i = 0; i < kBones; ++i) map[i] = static_cast<int16_t>(i);

    const Entity ped{1, 1};
    g_ped[0x30] = 3;

    // 1. Read pose, override animation, verify post-pass & drift tracking & wheel pass.
    g_animation = 5.0f;
    g_passDetour(g_skeleton, nullptr, nullptr);
    boneRow(1)[0] = 1.0f;
    boneRow(1)[3] = 0.0f;
    const auto pose = poses::read(ped);
    check("read captures 3-bone pose", pose && pose->bones.size() == kBones);

    g_animation = 9.0f;
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("unheld animation updates bone row", boneRow(1)[4] == 9.0f);

    poses::hold(ped, pose, 1.0f);
    poses::show();
    g_passDetour(g_skeleton, nullptr, nullptr);
    g_postDetour(nullptr, 0.016f, nullptr);
    poses::watch(ped);
    check("drift reports zero off when held",
          poses::drift().find("1 compared, 0 off") != std::string::npos);

    boneRow(2)[4] += 1.0f;
    poses::watch(ped);
    check("drift reports 1 m error on bone 2",
          poses::drift().find("1 off by over 1 cm, 1 rows (first 2), worst 1.000") != std::string::npos);
    boneRow(2)[4] -= 1.0f;

    check("held pose preserves bone pos, rot, scale, and locals after post-pass",
          boneRow(1)[4] == 5.0f && boneRow(1)[0] > 0.999f && boneRow(1)[3] < 0.001f &&
          boneRow(2)[4] == 5.0f && boneRow(2)[5] == 2.0f &&
          boneRow(1)[8] > 1.049f && boneRow(1)[8] < 1.051f && localRow(1)[4] == 5.0f);

    static uintptr_t wheels[2] = {0, 0x100007u};
    g_wheelsDetour(reinterpret_cast<uint8_t*>(wheels));
    check("wheel pass preserves held bone 0", boneRow(0)[4] == 5.0f);

    // 2. Partial unread bone left to animation; blend weight 0.5.
    boneRow(2)[0] = boneRow(2)[1] = boneRow(2)[2] = boneRow(2)[3] = 0.0f;
    const auto partial = poses::read(ped);
    check("unread bone detected cleanly", partial && unread(partial->bones[2]) && !unread(partial->bones[1]));
    poses::hold(ped, partial, 1.0f);
    poses::show();
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("partial pose keeps valid bones and yields unread bone",
          boneRow(1)[4] == 5.0f && boneRow(2)[4] == 9.0f);

    poses::hold(ped, pose, 0.5f);
    poses::show();
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("weight 0.5 blends position and quaternion",
          boneRow(1)[4] == 7.0f && boneRow(1)[0] > 0.7f && boneRow(1)[0] < 0.71f);

    // 3. Higher-LOD pose on lower-LOD skeleton; lower-LOD pose on higher-LOD skeleton; stranger layout.
    (void)poses::stats();  // reset counters
    poses::hold(ped, pose, 1.0f);
    poses::show();
    *reinterpret_cast<int*>(g_skeleton + 0x1D8) = 2;
    auto* map2 = reinterpret_cast<int16_t*>(g_rows + (2 * 2 + 1) * 12);
    map2[0] = -1;
    map2[1] = 0;
    map2[2] = 1;
    g_passDetour(g_skeleton, nullptr, nullptr);
    const poses::Stats lodStats = poses::stats();
    auto bone2 = [](int i) { return g_rows + (2 + 1 + i) * 12; };
    check("higher-LOD pose remaps onto lower-LOD skeleton",
          bone2(0)[4] == 5.0f && bone2(0)[0] > 0.999f &&
          bone2(1)[4] == 5.0f && bone2(1)[5] == 2.0f &&
          lodStats.remapped == 1 && lodStats.otherLayout == 0);

    const auto coarse = std::make_shared<Pose>(*pose);
    coarse->bones.pop_back();
    coarse->locals.pop_back();
    coarse->boneIds = std::make_shared<const std::vector<uint16_t>>(std::vector<uint16_t>{0, 1});
    poses::hold(ped, coarse, 1.0f);
    poses::show();
    *reinterpret_cast<int*>(g_skeleton + 0x1D8) = kBones;
    map[0] = 0;
    map[1] = 1;
    map[2] = 2;
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("coarse pose remaps and carries extra bone along body",
          boneRow(0)[4] == 5.0f && boneRow(1)[4] == 5.0f && boneRow(1)[0] > 0.999f &&
          std::fabs(boneRow(2)[4] - 5.0f) < 0.01f && poses::stats().remapped == 1);

    const auto stranger = std::make_shared<Pose>(*coarse);
    stranger->boneIds = std::make_shared<const std::vector<uint16_t>>(std::vector<uint16_t>{0xFFFF, 0xFFFF});
    poses::hold(ped, stranger, 1.0f);
    poses::show();
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("unmatched layout yields to animation",
          boneRow(1)[4] == 9.0f && poses::stats().otherLayout == 1);

    // 4. Extra attached prop part shifts partsHash while part 0 still remaps and prop follows body.
    void* partExtraPtr = g_partExtra;
    *reinterpret_cast<int*>(g_skeleton + 0x14) = 2;
    std::memcpy(g_skeleton + 0x18 + 8, &partExtraPtr, 8);
    *reinterpret_cast<uint16_t*>(g_partExtra + 0x6C) = 1;
    *reinterpret_cast<int*>(g_skeleton + 0x1D8) = kBones + 1;
    auto* mapExtra = reinterpret_cast<int16_t*>(g_rows + (2 * (kBones + 1) + 1) * 12);
    for (int i = 0; i < kBones + 1; ++i) mapExtra[i] = static_cast<int16_t>(i);
    poses::hold(ped, pose, 1.0f);
    poses::show();
    g_passDetour(g_skeleton, nullptr, nullptr);
    auto boneExtra = [](int i) { return g_rows + (kBones + 1 + 1 + i) * 12; };
    check("extra attached part keeps part 0 and rides nearest bone",
          boneExtra(1)[4] == 5.0f && boneExtra(1)[0] > 0.999f &&
          poses::stats().remapped == 1 &&
          std::fabs(boneExtra(3)[4] - 5.0f) < 0.01f && std::fabs(boneExtra(3)[5] - 3.0f) < 0.01f);

    // Reset skeleton to 1 part and clear held pose.
    *reinterpret_cast<int*>(g_skeleton + 0x14) = 1;
    *reinterpret_cast<int*>(g_skeleton + 0x1D8) = kBones;
    poses::show();
    map[0] = 0;
    map[1] = 1;
    map[2] = 2;
    g_passDetour(g_skeleton, nullptr, nullptr);
    check("cleared hold returns control to animation", boneRow(1)[4] == 9.0f);

    // 5. Direct apply writes frozen skeleton immediately.
    poses::applyDirect(ped, pose);
    check("applyDirect writes bone pose immediately",
          boneRow(1)[4] == 5.0f && boneRow(1)[0] > 0.999f);

    // 6. Cloth frame, copy job, shadow skeleton, and clothTime scaling.
    const float root[12] = {0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 1, 0};
    std::memcpy(boneRow(-1), root, sizeof(root));
    float frame[kBones * 8 + 4]{};
    std::memset(frame, 0xFF, sizeof(frame));
    uint16_t places[kBones * 6]{};
    for (int i = 0; i < kBones; ++i) {
        places[i * 6] = static_cast<uint16_t>(i * 8);
        places[i * 6 + 1] = static_cast<uint16_t>(i * 8 + 4);
    }
    for (int i = 0; i < kBones * 8; ++i) frame[i] = 0.0f;
    places[2 * 6] = kBones * 8;

    poses::hold(ped, pose, 1.0f);
    poses::show();
    g_passDetour(g_skeleton, frame, places);
    check("cloth frame receives posed parent-space transforms",
          std::fabs(frame[0] - 5.0f) < 0.01f &&
          std::fabs(frame[8 + 1] - 1.0f / 1.05f) < 0.01f &&
          frame[12] > 0.999f && std::fabs(frame[20]) > 0.999f &&
          *reinterpret_cast<uint32_t*>(frame + kBones * 8) == 0xFFFFFFFFu);

    uint8_t pj[0x60]{};
    uint8_t cj[0x60]{};
    float copy[kBones * 8 + 4]{};
    const auto setPtr = [](uint8_t* job, size_t at, const void* v) { std::memcpy(job + at, &v, 8); };
    setPtr(pj, 0x28, frame);
    setPtr(pj, 0x30, g_skeleton);
    setPtr(pj, 0x38, places);
    setPtr(pj, 0x40, &pj);
    check("poseJob executes cleanly", g_poseJobDetour(pj) == 1);

    for (int i = 0; i < kBones * 8; ++i) frame[i] = 0.0f;
    setPtr(cj, 0x28, copy);
    setPtr(cj, 0x30, frame);
    setPtr(cj, 0x58, &pj);
    cj[0x40] = 1;
    *reinterpret_cast<uint32_t*>(cj + 0x50) = sizeof(copy);
    check("copyJob preserves held pose even after animation clears frame",
          g_copyJobDetour(cj) == 1 && std::fabs(copy[0] - 5.0f) < 0.01f &&
          frame[0] == 0.0f && *reinterpret_cast<uint32_t*>(copy + kBones * 8) == 0xFFFFFFFFu);

    uint8_t layout[0x40]{};
    uint8_t wear[0x60]{};
    *reinterpret_cast<uint32_t*>(layout + 0x34) = sizeof(copy);
    for (int i = 0; i < kBones * 8; ++i) copy[i] = 0.0f;
    setPtr(wear, 0x28, copy);
    setPtr(wear, 0x30, layout);
    setPtr(wear, 0x58, &pj);
    for (int i = 0; i < kBones * 12; ++i) g_rows[i] = (i % 12 == 3) ? 1.0f : 0.0f;
    (void)poses::drift();
    check("clothJob uses held shadow skeleton",
          g_clothDetour(wear) == 1 && std::fabs(copy[0] - 5.0f) < 0.01f &&
          poses::drift().find("copies 1, laid out otherwise 0") != std::string::npos);

    *reinterpret_cast<uint32_t*>(layout + 0x34) = 32u;
    copy[0] = 0.0f;
    check("clothJob leaves mismatched layout untouched",
          g_clothDetour(wear) == 1 && copy[0] == 0.0f &&
          poses::drift().find("laid out otherwise 1 (32 bytes") != std::string::npos);

    uint8_t cloth[0x60]{};
    float& step = *reinterpret_cast<float*>(cloth + 0x48);
    step = 0.0016f;
    poses::clothTime(0.1f);
    check("clothTime scales step by 1/speed and restores original",
          g_clothDetour(cloth) == 1 && std::fabs(g_clothStepSeen - 0.016f) < 1e-5f && step == 0.0016f);
    step = 0.016f;
    check("clothTime clamps step below 1/30 s", g_clothDetour(cloth) == 1 && g_clothStepSeen < 0.034f);
    poses::clothTime(1.0f);
    check("clothTime 1.0 restores unscaled step", g_clothDetour(cloth) == 1 && g_clothStepSeen == 0.016f);

    poses::uninstall();
    vh::resetForTest();
    VirtualFree(g_img, 0, MEM_RELEASE);
    g_img = nullptr;

    std::printf("test_poses: %d passed, %d failed\n", g_passed, g_failed);
    return g_failed == 0 ? 0 : 1;
}
