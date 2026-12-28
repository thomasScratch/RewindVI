// Verified GTA VI build 1794606036 (Xbox Series 1.0.2.1) native hashes and thin typed wrappers.
// Attribution: GTA VI NativeDB from ScriptHook VI (https://github.com/modpapi/scripthook-vi),
// licensed under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).
//
// Intentionally OMITTED faulting natives on build 1794606036:
//   - VEHICLE::GET_CLOSEST_VEHICLE (0xC9BAE7E4AD0BA2FC)
//   - VEHICLE::GET_RANDOM_VEHICLE_IN_SPHERE
//   - MISC::GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD (0x9CE61954D5D63565)
#pragma once

#include <cstdint>

#include "vicehook_abi.h"

namespace rw::nat {

using vh::Any;
using vh::Entity;
using vh::Hash;
using vh::Object;
using vh::Ped;
using vh::Vector3;
using vh::Vehicle;

namespace AUDIO {
inline void CANCEL_ALL_POLICE_REPORTS() noexcept {
    vh::invoke<void>(0x898F4E904B06F050ull);
}
}  // namespace AUDIO

namespace CAM {
inline int CREATE_CAMERA(Hash camHash, BOOL active) noexcept {
    return vh::invoke<int>(0x15B993B9A8320786ull, camHash, active);
}
inline int CREATE_CAMERA_WITH_PARAMS(Hash camHash, Vector3 pos, Vector3 rot, float fov, BOOL active, int rotOrder = 2) noexcept {
    return vh::invoke<int>(0xD81D29F467466460ull, camHash, pos, rot, fov, active, rotOrder);
}
inline void DESTROY_CAM(int cam, BOOL thisScriptCheck = FALSE) noexcept {
    vh::invoke<void>(0x2802AEBAB1981F49ull, cam, thisScriptCheck);
}
inline BOOL DOES_CAM_EXIST(int cam) noexcept {
    return vh::invoke<BOOL>(0x89B028FBEAC52BA8ull, cam);
}
inline Vector3 GET_CAM_COORD(int cam) noexcept {
    return vh::invoke<Vector3>(0xD560FCBB94ED0EE3ull, cam);
}
inline float GET_CAM_FOV(int cam) noexcept {
    return vh::invoke<float>(0xF594F09F7EFE2CD5ull, cam);
}
inline Vector3 GET_CAM_ROT(int cam, int rotOrder = 2) noexcept {
    return vh::invoke<Vector3>(0xDAB18776640694A8ull, cam, rotOrder);
}
inline Vector3 GET_FINAL_RENDERED_CAM_COORD() noexcept {
    return vh::invoke<Vector3>(0x13D4BE90ACAD1FDAull);
}
inline float GET_FINAL_RENDERED_CAM_FOV() noexcept {
    return vh::invoke<float>(0xE1AF7095FB508868ull);
}
inline Vector3 GET_FINAL_RENDERED_CAM_ROT(int rotOrder = 2) noexcept {
    return vh::invoke<Vector3>(0x7A22D9359FD97A42ull, rotOrder);
}
inline Vector3 GET_GAMEPLAY_CAM_COORD() noexcept {
    return vh::invoke<Vector3>(0xF467A691A6ACDFDFull);
}
inline float GET_GAMEPLAY_CAM_FOV() noexcept {
    return vh::invoke<float>(0x311391AF095691A5ull);
}
inline float GET_GAMEPLAY_CAM_RELATIVE_HEADING() noexcept {
    return vh::invoke<float>(0xFB7667553B540AC9ull);
}
inline float GET_GAMEPLAY_CAM_RELATIVE_PITCH() noexcept {
    return vh::invoke<float>(0x57FC07D866552144ull);
}
inline Vector3 GET_GAMEPLAY_CAM_ROT(int rotOrder = 2) noexcept {
    return vh::invoke<Vector3>(0xA7D6A859FDAD2D4Aull, rotOrder);
}
inline BOOL IS_CAM_ACTIVE(int cam) noexcept {
    return vh::invoke<BOOL>(0xE7EF47199C103381ull, cam);
}
inline BOOL IS_CAM_RENDERING(int cam) noexcept {
    return vh::invoke<BOOL>(0x3AC92C60BBEA0759ull, cam);
}
inline BOOL IS_FIRST_PERSON_CAMERA_ACTIVE(BOOL p0 = TRUE, BOOL p1 = FALSE, BOOL p2 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xE391F2AC5DB3E2CBull, p0, p1, p2);
}
inline BOOL IS_GAMEPLAY_CAM_RENDERING() noexcept {
    return vh::invoke<BOOL>(0xB7CB1BED799F158Eull);
}
inline BOOL IS_SCREEN_FADED_IN() noexcept {
    return vh::invoke<BOOL>(0x0430B50DC8065BD9ull);
}
inline BOOL IS_SCREEN_FADED_OUT() noexcept {
    return vh::invoke<BOOL>(0x20D007B80AB8D37Full);
}
inline void RENDER_SCRIPT_CAMS(BOOL render, BOOL ease, int easeTimeMs, BOOL p3 = TRUE, BOOL p4 = FALSE, int p5 = 0) noexcept {
    vh::invoke<void>(0x1B6BD1B0CCD7EE98ull, render, ease, easeTimeMs, p3, p4, p5);
}
inline void SET_CAM_ACTIVE(int cam, BOOL active) noexcept {
    vh::invoke<void>(0x9EC7FF3778D6A435ull, cam, active);
}
inline void SET_CAM_ACTIVE_WITH_INTERP(int camTo, int camFrom, int durationMs, int easeLoc, int easeRot) noexcept {
    vh::invoke<void>(0x783E537074EA51D6ull, camTo, camFrom, durationMs, easeLoc, easeRot);
}
inline void SET_CAM_CONTROLS_MINI_MAP_HEADING(int cam, BOOL toggle) noexcept {
    vh::invoke<void>(0x59FFED67E470C31Aull, cam, toggle);
}
inline void SET_CAM_COORD(int cam, Vector3 pos, BOOL p2 = FALSE) noexcept {
    vh::invoke<void>(0x611B6219061182BEull, cam, pos, p2);
}
inline void SET_CAM_FAR_CLIP(int cam, float farClip) noexcept {
    vh::invoke<void>(0x09CFDEEEA1CD7E84ull, cam, farClip);
}
inline void SET_CAM_FOV(int cam, float fov) noexcept {
    vh::invoke<void>(0x77262BD6D89991A6ull, cam, fov);
}
inline void SET_CAM_MOTION_BLUR_STRENGTH(int cam, float strength) noexcept {
    vh::invoke<void>(0x9BE7E061BA0276ECull, cam, strength);
}
inline void SET_CAM_NEAR_CLIP(int cam, float nearClip) noexcept {
    vh::invoke<void>(0x8D59EC9B56DBFD7Dull, cam, nearClip);
}
inline void SET_CAM_PARAMS(int cam, Vector3 pos, Vector3 rot, float fov, int duration, int graphPos, int graphRot, int rotOrder, BOOL p8 = FALSE, BOOL p9 = FALSE) noexcept {
    vh::invoke<void>(0x47C2B2F55B844000ull, cam, pos, rot, fov, duration, graphPos, graphRot, rotOrder, p8, p9);
}
inline void SET_CAM_ROT(int cam, Vector3 rot, int rotOrder = 2, BOOL p3 = FALSE) noexcept {
    vh::invoke<void>(0xF52878E69C20597Eull, cam, rot, rotOrder, p3);
}
inline void STOP_CAM_SHAKING(int cam, BOOL p1 = TRUE) noexcept {
    vh::invoke<void>(0x8F99EB4F48733B4Bull, cam, p1);
}
inline void STOP_GAMEPLAY_CAM_SHAKING(BOOL p0 = TRUE) noexcept {
    vh::invoke<void>(0x6F049A061F21BC2Dull, p0);
}
inline void STOP_RENDERING_SCRIPT_CAMS_USING_CATCH_UP(BOOL render, float distance, int blendType, BOOL p3 = FALSE) noexcept {
    vh::invoke<void>(0x30F1AEAC73838008ull, render, distance, blendType, p3);
}
}  // namespace CAM

namespace CLOCK {
inline int GET_CLOCK_DAY_OF_MONTH() noexcept { return vh::invoke<int>(0x3ABB7F5A20D02869ull); }
inline int GET_CLOCK_HOURS() noexcept { return vh::invoke<int>(0x3D4E6E6637D30DF7ull); }
inline int GET_CLOCK_MINUTES() noexcept { return vh::invoke<int>(0x47DC2440B1E9DDCEull); }
inline int GET_CLOCK_MONTH() noexcept { return vh::invoke<int>(0x86154E53D2BB1703ull); }
inline int GET_CLOCK_SECONDS() noexcept { return vh::invoke<int>(0x9D4A0F7F49EFE541ull); }
inline int GET_CLOCK_YEAR() noexcept { return vh::invoke<int>(0x73B5B7451EC9235Dull); }
inline int GET_MILLISECONDS_PER_GAME_MINUTE() noexcept { return vh::invoke<int>(0x9AFE13AD1B3472EDull); }
inline void PAUSE_CLOCK(BOOL toggle, BOOL p1 = FALSE) noexcept { vh::invoke<void>(0x6D40C881B2E5A6F3ull, toggle, p1); }
inline void SET_CLOCK_DATE(int day, int month, int year) noexcept { vh::invoke<void>(0xA9D6BE1DFD52CF6Dull, day, month, year); }
inline void SET_CLOCK_TIME(int hour, int minute, int second, BOOL p3 = FALSE) noexcept { vh::invoke<void>(0x04D21127C5AD3A60ull, hour, minute, second, p3); }
inline int VI_GET_CLOCK_EPOCH_SECONDS() noexcept { return vh::invoke<int>(0xED1BC94D87027417ull); }
}  // namespace CLOCK

namespace ENTITY {
inline void APPLY_FORCE_TO_ENTITY(Entity e, int forceFlags, Vector3 force, Vector3 offset, int boneIndex, BOOL isDirRel, BOOL ignoreUpVec, BOOL isForceRel, BOOL p8, BOOL p9) noexcept {
    vh::invoke<void>(0xCCC0F63B0EA170A2ull, e, forceFlags, force, offset, boneIndex, isDirRel, ignoreUpVec, isForceRel, p8, p9);
}
inline void APPLY_FORCE_TO_ENTITY_CENTER_OF_MASS(Entity e, int forceType, Vector3 force, BOOL p3, BOOL isDirRel, BOOL isForceRel, BOOL p6) noexcept {
    vh::invoke<void>(0xACCB24C8CE258313ull, e, forceType, force, p3, isDirRel, isForceRel, p6);
}
inline void ATTACH_ENTITY_TO_ENTITY(Entity e1, Entity e2, int boneIndex, Vector3 pos, Vector3 rot, BOOL p5, BOOL useSoftPinning, BOOL collision, BOOL isPed, int rotOrder = 2) noexcept {
    vh::invoke<void>(0x54F86920946442C7ull, e1, e2, boneIndex, pos, rot, p5, useSoftPinning, collision, isPed, rotOrder);
}
inline void CLEAR_ENTITY_LAST_DAMAGE_ENTITY(Entity e) noexcept {
    vh::invoke<void>(0xB23102F044E65382ull, e);
}
inline void DELETE_ENTITY(Entity* e) noexcept {
    if (e != nullptr) vh::invoke<void>(0x42E65B68B32C7387ull, e);
}
inline void DETACH_ENTITY(Entity e, BOOL dynamic = TRUE, BOOL collision = TRUE) noexcept {
    vh::invoke<void>(0x4071352C9B321629ull, e, dynamic, collision);
}
inline BOOL DOES_ENTITY_BELONG_TO_THIS_SCRIPT(Entity e) noexcept {
    return vh::invoke<BOOL>(0x341ECCCD9DD4E67Full, e);
}
inline BOOL DOES_ENTITY_EXIST(Entity e) noexcept {
    return vh::invoke<BOOL>(0xD1F0E9882BD42914ull, e);
}
inline BOOL DOES_ENTITY_HAVE_PHYSICS(Entity e) noexcept {
    return vh::invoke<BOOL>(0x4D5F4AE35AED4C0Eull, e);
}
inline void FORCE_ENTITY_AI_AND_ANIMATION_UPDATE(Entity e, BOOL p1 = TRUE) noexcept {
    vh::invoke<void>(0xC2B0E577B36169B8ull, e, p1);
}
inline void FREEZE_ENTITY_POSITION(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x294E68AB82610485ull, e, toggle);
}
inline int GET_ENTITY_ALPHA(Entity e) noexcept {
    return vh::invoke<int>(0xB050D415E44AFE9Dull, e);
}
inline Entity GET_ENTITY_ATTACHED_TO(Entity e) noexcept {
    return vh::invoke<Entity>(0x75A99B7EA928EC77ull, e);
}
inline int GET_ENTITY_BONE_INDEX_BY_NAME(Entity e, int boneNameHash) noexcept {
    return vh::invoke<int>(0x3893EDB145357016ull, e, boneNameHash);
}
inline BOOL GET_ENTITY_COLLISION_DISABLED(Entity e) noexcept {
    return vh::invoke<BOOL>(0xF0BA562555D0522Cull, e);
}
inline Vector3 GET_ENTITY_COORDS(Entity e, BOOL alive = TRUE) noexcept {
    return vh::invoke<Vector3>(0x6C660BB25792A0F9ull, e, alive);
}
inline Vector3 GET_ENTITY_FORWARD_VECTOR(Entity e) noexcept {
    return vh::invoke<Vector3>(0xA44F6468DBED263Full, e);
}
inline float GET_ENTITY_HEADING(Entity e) noexcept {
    return vh::invoke<float>(0x91D0AAF83DCF226Aull, e);
}
inline int GET_ENTITY_HEALTH(Entity e) noexcept {
    return vh::invoke<int>(0x158C3F087DC97878ull, e);
}
inline float GET_ENTITY_HEIGHT_ABOVE_GROUND(Entity e, BOOL p1 = FALSE) noexcept {
    return vh::invoke<float>(0x5F709C16F2C4A451ull, e, p1);
}
inline int GET_ENTITY_LOD_DIST(Entity e) noexcept {
    return vh::invoke<int>(0xD56B797C20DBF2F3ull, e);
}
inline int GET_ENTITY_MAX_HEALTH(Entity e, BOOL p1 = FALSE) noexcept {
    return vh::invoke<int>(0x92E8F3C3EA28A89Full, e, p1);
}
inline Hash GET_ENTITY_MODEL(Entity e) noexcept {
    return vh::invoke<Hash>(0x6DEF2C9A2589560Cull, e);
}
inline Hash GET_ENTITY_POPULATION_TYPE(Entity e) noexcept {
    return vh::invoke<Hash>(0x492847A4521D779Dull, e);
}
inline Hash GET_ENTITY_PROOFS(Entity e) noexcept {
    return vh::invoke<Hash>(0x05EF7715930F2528ull, e);
}
inline Vector3 GET_ENTITY_ROTATION(Entity e, int rotOrder = 2) noexcept {
    return vh::invoke<Vector3>(0x3CD34B701F635079ull, e, rotOrder);
}
inline float GET_ENTITY_SPEED(Entity e) noexcept {
    return vh::invoke<float>(0x5ACC207E04945AEFull, e);
}
inline float GET_ENTITY_SUBMERGED_LEVEL(Entity e) noexcept {
    return vh::invoke<float>(0xC02617CEB5883C08ull, e);
}
inline Hash GET_ENTITY_TYPE(Entity e) noexcept {
    return vh::invoke<Hash>(0x5B994B1F68096953ull, e);
}
inline BOOL GET_IS_ANIMAL(Entity e) noexcept {
    return vh::invoke<BOOL>(0x0BAB99D665EFF0E3ull, e);
}
inline Vector3 GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS(Entity e, Vector3 pos) noexcept {
    return vh::invoke<Vector3>(0xD3651963B68394E5ull, e, pos);
}
inline Vector3 GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS(Entity e, Vector3 off) noexcept {
    return vh::invoke<Vector3>(0x4F1ED7B7E7660CD7ull, e, off);
}
inline Vector3 GET_WORLD_POSITION_OF_ENTITY_BONE(Entity e, int boneIndex) noexcept {
    return vh::invoke<Vector3>(0xCB97E35A7D305AF1ull, e, boneIndex);
}
inline BOOL HAS_COLLISION_LOADED_AROUND_ENTITY(Entity e) noexcept {
    return vh::invoke<BOOL>(0xAD4630A3414E9FF6ull, e);
}
inline BOOL HAS_COLLISION_LOADED_AROUND_POSITION(Vector3 pos) noexcept {
    return vh::invoke<BOOL>(0xEC63BA54940423B9ull, pos);
}
inline BOOL IS_ENTITY_AN_OBJECT(Entity e) noexcept {
    return vh::invoke<BOOL>(0x5C8A0210F5D85AB9ull, e);
}
inline BOOL IS_ENTITY_ATTACHED(Entity e) noexcept {
    return vh::invoke<BOOL>(0x40A63F48119529C5ull, e);
}
inline BOOL IS_ENTITY_A_MISSION_ENTITY(Entity e) noexcept {
    return vh::invoke<BOOL>(0xB24B442EEC7E6F09ull, e);
}
inline BOOL IS_ENTITY_A_PED(Entity e) noexcept {
    return vh::invoke<BOOL>(0xD225B15A307E896Eull, e);
}
inline BOOL IS_ENTITY_A_VEHICLE(Entity e) noexcept {
    return vh::invoke<BOOL>(0xA03313B33C26950Bull, e);
}
inline BOOL IS_ENTITY_DEAD(Entity e) noexcept {
    return vh::invoke<BOOL>(0x18AFB44582A4E077ull, e);
}
inline BOOL IS_ENTITY_IN_AIR(Entity e) noexcept {
    return vh::invoke<BOOL>(0xB68DFF497791C813ull, e);
}
inline BOOL IS_ENTITY_IN_WATER(Entity e) noexcept {
    return vh::invoke<BOOL>(0x53BB98DC221A3EDAull, e);
}
inline BOOL IS_ENTITY_ON_SCREEN(Entity e) noexcept {
    return vh::invoke<BOOL>(0x272487E09EC3EA2Aull, e);
}
inline BOOL IS_ENTITY_STATIC(Entity e) noexcept {
    return vh::invoke<BOOL>(0x5F09479E79B97520ull, e);
}
inline BOOL IS_ENTITY_VISIBLE(Entity e) noexcept {
    return vh::invoke<BOOL>(0x805BFB3500369134ull, e);
}
inline void RESET_ENTITY_ALPHA(Entity e) noexcept {
    vh::invoke<void>(0xB88626548BB4610Bull, e);
}
inline void SET_ENTITY_ALPHA(Entity e, int alpha, BOOL skin) noexcept {
    vh::invoke<void>(0xE2618458F20896D4ull, e, alpha, skin);
}
inline void SET_ENTITY_ANGULAR_VELOCITY(Entity e, Vector3 vel) noexcept {
    vh::invoke<void>(0x6C024422F1CAC1EAull, e, vel);
}
inline void SET_ENTITY_AS_MISSION_ENTITY(Entity e, BOOL p1 = TRUE, BOOL p2 = TRUE) noexcept {
    vh::invoke<void>(0xF7D1A79123E63D77ull, e, p1, p2);
}
inline void SET_ENTITY_AS_NO_LONGER_NEEDED(Entity* e) noexcept {
    if (e != nullptr) vh::invoke<void>(0xE9D4698BB68E2D07ull, e);
}
inline void SET_ENTITY_CAN_BE_DAMAGED(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x46F179E0F2F92ADDull, e, toggle);
}
inline void SET_ENTITY_COLLISION(Entity e, BOOL toggle, BOOL keepPhysics, BOOL p3 = FALSE) noexcept {
    vh::invoke<void>(0xF6BAC47309907DF6ull, e, toggle, keepPhysics, p3);
}
inline void SET_ENTITY_COMPLETELY_DISABLE_COLLISION(Entity e, BOOL toggle, BOOL keepPhysics) noexcept {
    vh::invoke<void>(0xB7EC78A51FA7F137ull, e, toggle, keepPhysics);
}
inline void SET_ENTITY_COORDS(Entity e, Vector3 pos, BOOL alive = FALSE, BOOL deadFlag = FALSE, BOOL ragdollFlag = FALSE, BOOL clearArea = FALSE, float p6 = 0.0f) noexcept {
    vh::invoke<void>(0xF9F5FD94F97BC258ull, e, pos, alive, deadFlag, ragdollFlag, clearArea, p6);
}
inline void SET_ENTITY_COORDS_NO_OFFSET(Entity e, Vector3 pos, BOOL xAxis = FALSE, BOOL yAxis = FALSE, BOOL zAxis = FALSE, float p5 = 0.0f) noexcept {
    vh::invoke<void>(0x53E25C7ADC65CCAEull, e, pos, xAxis, yAxis, zAxis, p5);
}
inline void SET_ENTITY_DYNAMIC(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x09931CBB0403BB8Cull, e, toggle);
}
inline void SET_ENTITY_HAS_GRAVITY(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x5EF7C058F31248D7ull, e, toggle);
}
inline void SET_ENTITY_HEADING(Entity e, float heading) noexcept {
    vh::invoke<void>(0xBA3B9AE430D463F9ull, e, heading);
}
inline void SET_ENTITY_HEALTH(Entity e, int health, Entity instigator = Entity{}, BOOL p3 = FALSE, BOOL p4 = FALSE) noexcept {
    vh::invoke<void>(0x742054EA53D89812ull, e, health, instigator, p3, p4);
}
inline void SET_ENTITY_INVINCIBLE(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x3BD903475A3C78C9ull, e, toggle);
}
inline void SET_ENTITY_LOAD_COLLISION_FLAG(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x12B7F8D164611CE5ull, e, toggle);
}
inline void SET_ENTITY_LOD_DIST(Entity e, int dist) noexcept {
    vh::invoke<void>(0x58378840A04BF80Full, e, dist);
}
inline void SET_ENTITY_MAX_HEALTH(Entity e, int value) noexcept {
    vh::invoke<void>(0x7A68274AE9918309ull, e, value);
}
inline void SET_ENTITY_MAX_SPEED(Entity e, float speed) noexcept {
    vh::invoke<void>(0x92685101D5F8B3BFull, e, speed);
}
inline void SET_ENTITY_NO_COLLISION_ENTITY(Entity e1, Entity e2, BOOL thisFrameOnly) noexcept {
    vh::invoke<void>(0x7DDC3C721FC840F9ull, e1, e2, thisFrameOnly);
}
inline void SET_ENTITY_PROOFS(Entity e, int proofs, BOOL p2) noexcept {
    vh::invoke<void>(0x9076F4470511F663ull, e, proofs, p2);
}
inline void SET_ENTITY_ROTATION(Entity e, Vector3 rot, int rotOrder = 2, BOOL p3 = TRUE) noexcept {
    vh::invoke<void>(0x0121BBE16337CEB2ull, e, rot, rotOrder, p3);
}
inline void SET_ENTITY_SHOULD_FREEZE_WAITING_ON_COLLISION(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x09FD360B8BF34B0Cull, e, toggle);
}
inline void SET_ENTITY_VELOCITY(Entity e, Vector3 vel) noexcept {
    vh::invoke<void>(0x91692E90E3664484ull, e, vel);
}
inline void SET_ENTITY_VISIBLE(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x37B27ED0E86B4B03ull, e, toggle);
}
inline void SET_OBJECT_AS_NO_LONGER_NEEDED(Object* obj) noexcept {
    if (obj != nullptr) vh::invoke<void>(0xA45A5C19C51DD214ull, obj);
}
inline void SET_PED_AS_NO_LONGER_NEEDED(Ped* ped) noexcept {
    if (ped != nullptr) vh::invoke<void>(0xC9AB631CDA6A22BDull, ped);
}
inline void SET_VEHICLE_AS_NO_LONGER_NEEDED(Vehicle* veh) noexcept {
    if (veh != nullptr) vh::invoke<void>(0xBE729DC69D64058Bull, veh);
}
inline void STOP_ENTITY_ANIM(Entity e, int animDict, int animName, float p3) noexcept {
    vh::invoke<void>(0x79216EA6879A6E26ull, e, animDict, animName, p3);
}
inline BOOL _GET_IS_BIRD(Entity e) noexcept {
    return vh::invoke<BOOL>(0x9ED3B6563CB95AB9ull, e);
}
inline BOOL _IS_ENTITY_FROZEN(Entity e) noexcept {
    return vh::invoke<BOOL>(0xA848BFF0F7C2B682ull, e);
}
inline void _SET_ENTITY_COORDS_AND_HEADING(Entity e, Vector3 pos, float heading, BOOL p3 = FALSE, BOOL p4 = FALSE, float p5 = 0.0f) noexcept {
    vh::invoke<void>(0x41ED1695DFC41002ull, e, pos, heading, p3, p4, p5);
}
inline void _SET_ENTITY_COORDS_AND_HEADING_NO_OFFSET(Entity e, Vector3 pos, float heading, BOOL p3 = FALSE, BOOL p4 = FALSE, float p5 = 0.0f) noexcept {
    vh::invoke<void>(0xA3DF0FC3F6E71CA9ull, e, pos, heading, p3, p4, p5);
}
inline void _SET_ENTITY_DISABLE_FIRE(Entity e, BOOL toggle) noexcept {
    vh::invoke<void>(0x9D8C4DD8A91F8CA2ull, e, toggle);
}
inline void _SET_ENTITY_FADE_IN(Entity e) noexcept {
    vh::invoke<void>(0xBBFB173656E19306ull, e);
}
inline void _SET_ENTITY_LIGHTS_ENABLED(Entity e, BOOL enabled) noexcept {
    vh::invoke<void>(0xE2F865451423ED79ull, e, enabled);
}
}  // namespace ENTITY

namespace EVENT {
inline BOOL IS_SHOCKING_EVENT_IN_SPHERE(int eventType, Vector3 pos, float radius) noexcept {
    return vh::invoke<BOOL>(0xF9F29CAB624B81E9ull, eventType, pos, radius);
}
inline void REMOVE_ALL_SHOCKING_EVENTS(BOOL p0) noexcept {
    vh::invoke<void>(0xD546F23B2B85E973ull, p0);
}
inline void REMOVE_ALL_SHOCKING_EVENTS_OF_TYPE(Hash eventType, BOOL p1) noexcept {
    vh::invoke<void>(0xAC7B6F4BEE778C22ull, eventType, p1);
}
inline BOOL REMOVE_SHOCKING_EVENT(int eventId) noexcept {
    return vh::invoke<BOOL>(0xAC5CBAA61744C33Dull, eventId);
}
inline void SUPPRESS_SHOCKING_EVENTS_NEXT_FRAME() noexcept {
    vh::invoke<void>(0xB1B1B1967B66B052ull);
}
}  // namespace EVENT

namespace FIRE {
inline void ADD_EXPLOSION(Vector3 pos, int explosionType, float damageScale, BOOL isAudible, BOOL isInvisible, float cameraShake) noexcept {
    vh::invoke<void>(0x6256DACF8290A709ull, pos, explosionType, damageScale, isAudible, isInvisible, cameraShake);
}
inline int GET_NUMBER_OF_FIRES_IN_RANGE(Vector3 pos, float radius) noexcept {
    return vh::invoke<int>(0x0519E1F7069E8439ull, pos, radius);
}
inline BOOL IS_ENTITY_ON_FIRE(Entity e) noexcept {
    return vh::invoke<BOOL>(0x31DA83C1E4283C8Eull, e);
}
inline BOOL IS_EXPLOSION_ACTIVE_IN_AREA(int explosionType, Vector3 minPos, Vector3 maxPos) noexcept {
    return vh::invoke<BOOL>(0x4005500F26917D51ull, explosionType, minPos, maxPos);
}
inline BOOL IS_EXPLOSION_IN_SPHERE(int explosionType, Vector3 pos, float radius) noexcept {
    return vh::invoke<BOOL>(0x27D3446F29D227B9ull, explosionType, pos, radius);
}
inline void START_ENTITY_FIRE(Entity e, float p1, int p2, int p3) noexcept {
    vh::invoke<void>(0x5BB297DD3B238BE7ull, e, p1, p2, p3);
}
inline void STOP_ENTITY_FIRE(Entity e, BOOL p1 = TRUE, BOOL p2 = TRUE) noexcept {
    vh::invoke<void>(0x3BF3E1677C6F8AE2ull, e, p1, p2);
}
inline void STOP_FIRE_IN_RANGE(Vector3 pos, float radius) noexcept {
    vh::invoke<void>(0x42BDE8F724C70DB8ull, pos, radius);
}
}  // namespace FIRE

namespace GRAPHICS {
inline void ANIMPOSTFX_STOP_ALL() noexcept {
    vh::invoke<void>(0xB39B02DE99A9F5F2ull);
}
inline void CLEAR_TIMECYCLE_MODIFIER() noexcept {
    vh::invoke<void>(0x29CB6E04F1C0B50Dull);
}
inline void REMOVE_DECALS_FROM_OBJECT(Object obj) noexcept {
    vh::invoke<void>(0x1FFECEBF04768D45ull, obj);
}
inline void REMOVE_DECALS_FROM_VEHICLE(Vehicle veh) noexcept {
    vh::invoke<void>(0x28D1EA2EEAD34512ull, veh);
}
inline void REMOVE_DECALS_IN_RANGE(Vector3 pos, float range) noexcept {
    vh::invoke<void>(0xFD6FD4BF7921A605ull, pos, range);
}
inline void REMOVE_PARTICLE_FX_IN_RANGE(Vector3 pos, float range) noexcept {
    vh::invoke<void>(0x359DC497784A6FA1ull, pos, range);
}
inline void SET_TIMECYCLE_MODIFIER_STRENGTH(float strength) noexcept {
    vh::invoke<void>(0x3AB3C0C80248B363ull, strength);
}
inline void WASH_DECALS_FROM_VEHICLE(Vehicle veh, float washAmount) noexcept {
    vh::invoke<void>(0x4DBA312A4981EA48ull, veh, washAmount);
}
inline Hash _ANIMPOSTFX_GET_STACKHASH(int index) noexcept {
    return vh::invoke<Hash>(0x6E0032647BD3336Bull, index);
}
inline BOOL _ANIMPOSTFX_IS_STACKHASH_PLAYING(Hash stackHash) noexcept {
    return vh::invoke<BOOL>(0x651F95D81107C58Aull, stackHash);
}
inline void _ANIMPOSTFX_PLAY_TAG(Hash tagHash) noexcept {
    vh::invoke<void>(0x4750A74C6472A2B3ull, tagHash);
}
inline void _ANIMPOSTFX_STOP_STACKHASH_POSTFX(Hash stackHash) noexcept {
    vh::invoke<void>(0x0A91EC79125A3413ull, stackHash);
}
inline void _ANIMPOSTFX_STOP_TAG(int tag) noexcept {
    vh::invoke<void>(0xABE54678528B3DD5ull, tag);
}
inline float _GET_ASPECT_RATIO() noexcept {
    return vh::invoke<float>(0xF9F0FE6C20641BA6ull);
}
}  // namespace GRAPHICS

namespace INVENTORY {
inline int INVENTORY_GET_CHILDREN_IN_SLOT_COUNT(int inventoryId, void* guid, Hash slotId) noexcept {
    return vh::invoke<int>(0x60C53ABAFCC11B47ull, inventoryId, guid, slotId);
}
inline BOOL INVENTORY_GET_GUID_FROM_ITEMID(int inventoryId, void* inGuid, Hash itemId, Hash slotId, void* outGuid) noexcept {
    return vh::invoke<BOOL>(0xE7A37576779202C1ull, inventoryId, inGuid, itemId, slotId, outGuid);
}
inline BOOL INVENTORY_GET_INVENTORY_ITEM(int inventoryId, void* guid, void* outItem, BOOL p3) noexcept {
    return vh::invoke<BOOL>(0x3B546F7668FF1710ull, inventoryId, guid, outItem, p3);
}
inline int _INVENTORY_EQUIP_ITEM_WITH_GUID(int inventoryId, void* guid, BOOL equipped, Hash p3 = 0) noexcept {
    return vh::invoke<int>(0x7AD89F2F8CBCEE1Dull, inventoryId, guid, equipped, p3);
}
inline int _INVENTORY_GET_INVENTORY_ID_FROM_PED(Ped ped) noexcept {
    return vh::invoke<int>(0x5C09919CEC2DCB5Dull, ped);
}
inline BOOL _INVENTORY_GET_INVENTORY_ITEM_CHILD(int inventoryId, void* parentGuid, int index, void* outItem) noexcept {
    return vh::invoke<BOOL>(0xD4C7C4BB3265B7A0ull, inventoryId, parentGuid, index, outItem);
}
inline int _INVENTORY_GET_INVENTORY_ITEM_COUNT_WITH_GUID(int inventoryId, void* guid, BOOL p2) noexcept {
    return vh::invoke<int>(0xFDC7DDEE3681F2DCull, inventoryId, guid, p2);
}
inline int _INVENTORY_GET_INVENTORY_ITEM_COUNT_WITH_ITEMID(int inventoryId, Hash itemId, BOOL p2) noexcept {
    return vh::invoke<int>(0x0368842118780FA2ull, inventoryId, itemId, p2);
}
inline BOOL _INVENTORY_GET_INVENTORY_ITEM_EQUIPPED_IN_SLOT(int inventoryId, void* guid, Hash slotId, int p3, void* outItem) noexcept {
    return vh::invoke<BOOL>(0x4DA0A53541FEDA8Eull, inventoryId, guid, slotId, p3, outItem);
}
}  // namespace INVENTORY

namespace LAW {
inline BOOL ARE_WITNESSES_ACTIVE(Entity player) noexcept {
    return vh::invoke<BOOL>(0xD7790B74961E7E88ull, player);
}
inline int GET_WANTED_SCORE(Entity player) noexcept {
    return vh::invoke<int>(0xB7E09B7422A029FEull, player);
}
inline BOOL IS_LAW_INCIDENT_ACTIVE(Entity player, int p1 = 0, BOOL p2 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xEA75345552BFE39Cull, player, p1, p2);
}
inline float _GET_TIME_SINCE_LAST_SEEN_BY_LAW(Entity player, int p1 = 0, BOOL p2 = FALSE) noexcept {
    return vh::invoke<float>(0xE206F7AA8E825DD7ull, player, p1, p2);
}
inline BOOL _HAS_PLAYER_BEEN_FOUND_BY_LAW_ACTIVE_SEARCH(Entity player, int p1 = 0, BOOL p2 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xAD75FD1766BA5C1Dull, player, p1, p2);
}
}  // namespace LAW

namespace MISC {
inline void CLEAR_AREA(Vector3 pos, float radius, int flags) noexcept {
    vh::invoke<void>(0x15882A4EC477D569ull, pos, radius, flags);
}
inline void CLEAR_OVERRIDE_WEATHER() noexcept {
    vh::invoke<void>(0x9001C33C7F5C670Eull);
}
inline void CLEAR_WEATHER_TYPE_PERSIST() noexcept {
    vh::invoke<void>(0xECE1B51627A201A3ull);
}
inline void GET_CURR_WEATHER_STATE(Hash* curr, Hash* next, float* blend) noexcept {
    vh::invoke<void>(0xCBD0EB0DF539864Dull, curr, next, blend);
}
inline int GET_FRAME_COUNT() noexcept { return vh::invoke<int>(0x030EFF3E882056A7ull); }
inline float GET_FRAME_TIME() noexcept { return vh::invoke<float>(0xEB31C3C7A18DFDD6ull); }
inline int GET_GAME_TIMER() noexcept { return vh::invoke<int>(0x582C0998B0981713ull); }
inline Hash GET_HASH_KEY(const char* s) noexcept { return vh::invoke<Hash>(0x36D40BF6D8EA1B16ull, s); }
inline float GET_RAIN_LEVEL() noexcept { return vh::invoke<float>(0x3ECFDDB46CE4A0B3ull); }
inline float GET_SNOW_LEVEL() noexcept { return vh::invoke<float>(0xBE41E8F6E1A28D8Full); }
inline int GET_SYSTEM_TIME() noexcept { return vh::invoke<int>(0xE81CA5834180DDABull); }
inline float GET_SYSTEM_TIME_STEP() noexcept { return vh::invoke<float>(0x51C501E3C0CE8D01ull); }
inline float GET_WIND_SPEED() noexcept { return vh::invoke<float>(0xFBEEAF5B004818B1ull); }
inline void SET_CURR_WEATHER_STATE(Hash curr, Hash next, float blend, BOOL p3 = FALSE) noexcept {
    vh::invoke<void>(0x5E2192A205C1C357ull, curr, next, blend, p3);
}
inline void SET_GAME_PAUSED(BOOL toggle) noexcept { vh::invoke<void>(0xD74E21B50513F772ull, toggle); }
inline void SET_RAIN(float level) noexcept { vh::invoke<void>(0xD97CF029E6C203FAull, level); }
inline void SET_THIS_SCRIPT_CAN_BE_PAUSED(BOOL toggle) noexcept { vh::invoke<void>(0x860915E7CDEAC891ull, toggle); }
inline void SET_TIME_SCALE(float scale) noexcept { vh::invoke<void>(0xAF7AB7A9697D509Full, scale); }
inline void SET_WEATHER_TYPE(Hash weather, BOOL p1, BOOL p2, BOOL p3, float p4, BOOL p5, BOOL p6) noexcept {
    vh::invoke<void>(0x01F6A4A5A6E8B0E5ull, weather, p1, p2, p3, p4, p5, p6);
}
inline void SET_WIND_DIRECTION(float direction) noexcept { vh::invoke<void>(0xA0A82DD5D52BBF6Eull, direction); }
inline void SET_WIND_SPEED(float speed) noexcept { vh::invoke<void>(0x23FB56602FF3D27Dull, speed); }
inline void SHOOT_SINGLE_BULLET_BETWEEN_COORDS(Vector3 from, Vector3 to, int damage, BOOL p3, Hash weaponHash, Entity owner, BOOL audible, float speed, BOOL invisible = FALSE) noexcept {
    vh::invoke<void>(0x389F90D37989AB34ull, from, to, damage, p3, weaponHash, owner, audible, speed, invisible);
}
inline int _GET_GAME_TIMER_NON_SCALED_CLIPPED() noexcept {
    return vh::invoke<int>(0xDEFC528DB7C473ABull);
}
}  // namespace MISC

namespace OBJECT {
inline void DELETE_OBJECT(Object* obj) noexcept {
    if (obj != nullptr) vh::invoke<void>(0x78DD3D9C6CE6EBD9ull, obj);
}
inline BOOL DOES_PICKUP_EXIST(Entity pickup) noexcept {
    return vh::invoke<BOOL>(0x52BF8B2E503E358Aull, pickup);
}
inline void FIX_OBJECT_FRAGMENT(Object obj) noexcept {
    vh::invoke<void>(0xB83742EA063E97ECull, obj);
}
inline float GET_OBJECT_FRAGMENT_DAMAGE_HEALTH(Object obj, BOOL p1, BOOL p2) noexcept {
    return vh::invoke<float>(0x6472FA69490402F8ull, obj, p1, p2);
}
inline BOOL HAS_OBJECT_BEEN_BROKEN(Object obj, BOOL p1 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xB633BC1D754048F3ull, obj, p1);
}
inline BOOL PLACE_OBJECT_ON_GROUND_PROPERLY(Object obj, BOOL p1 = TRUE, BOOL p2 = FALSE) noexcept {
    return vh::invoke<BOOL>(0x11DF055CA757AF15ull, obj, p1, p2);
}
inline void REMOVE_PICKUP(Entity pickup) noexcept {
    vh::invoke<void>(0x5132D54DCD772753ull, pickup);
}
inline void SET_ACTIVATE_OBJECT_PHYSICS_AS_SOON_AS_IT_IS_UNFROZEN(Object obj, BOOL toggle) noexcept {
    vh::invoke<void>(0x106F150ABF9EC807ull, obj, toggle);
}
}  // namespace OBJECT

namespace PAD {
inline void DISABLE_CONTROL_ACTION(int padIndex, Hash control, BOOL disable = TRUE) noexcept {
    vh::invoke<void>(0xF863094301664992ull, padIndex, control, disable);
}
inline void ENABLE_CONTROL_ACTION(int padIndex, Hash control, BOOL enable = TRUE) noexcept {
    vh::invoke<void>(0xA29B3EAACAEDDFDAull, padIndex, control, enable);
}
inline float GET_CONTROL_NORMAL(int padIndex, Hash control) noexcept {
    return vh::invoke<float>(0xACD84A9C13C36472ull, padIndex, control);
}
inline BOOL IS_CONTROL_JUST_PRESSED(int padIndex, Hash control) noexcept {
    return vh::invoke<BOOL>(0xE224B6D0A7FBE8EFull, padIndex, control);
}
inline BOOL IS_CONTROL_JUST_RELEASED(int padIndex, Hash control) noexcept {
    return vh::invoke<BOOL>(0x62C7BE19AF06BFDAull, padIndex, control);
}
inline BOOL IS_CONTROL_PRESSED(int padIndex, Hash control) noexcept {
    return vh::invoke<BOOL>(0x6A8DA5B50C5DE432ull, padIndex, control);
}
inline void SET_INPUT_EXCLUSIVE(int padIndex, Hash control) noexcept {
    vh::invoke<void>(0x11D6124E121B891Aull, padIndex, control);
}
}  // namespace PAD

namespace PED {
inline void CLEAR_PED_BLOOD_DAMAGE(Ped ped) noexcept { vh::invoke<void>(0x5A5BA7E8701DD98Aull, ped); }
inline void CLEAR_PED_ENV_DIRT(Ped ped) noexcept { vh::invoke<void>(0x597BAD5A9A7A26AAull, ped); }
inline void CLEAR_PED_WETNESS(Ped ped) noexcept { vh::invoke<void>(0x255BC181638DF889ull, ped); }
inline void DELETE_PED(Ped* ped) noexcept {
    if (ped != nullptr) vh::invoke<void>(0x066C9A3A33F10EBFull, ped);
}
inline void FORCE_PED_AI_AND_ANIMATION_UPDATE(Ped ped, BOOL p1 = FALSE, BOOL p2 = FALSE) noexcept {
    vh::invoke<void>(0xEDB7D5E5DDF7BC7Full, ped, p1, p2);
}
inline void FORCE_PED_TO_OPEN_PARACHUTE(Ped ped) noexcept { vh::invoke<void>(0xF4B8DDDEE91BD17Full, ped); }
inline Vector3 GET_PED_BONE_COORDS(Ped ped, int boneId, Vector3 offset = Vector3{}) noexcept {
    return vh::invoke<Vector3>(0xBF1794B1E83F8039ull, ped, boneId, offset);
}
inline int GET_PED_BONE_INDEX(Ped ped, int boneTag) noexcept {
    return vh::invoke<int>(0x41A551CEC0BD72F7ull, ped, boneTag);
}
inline int GET_PED_MAX_HEALTH(Ped ped) noexcept { return vh::invoke<int>(0x17CDB10CB8FF5BE9ull, ped); }
inline Hash GET_PED_MONEY(Ped ped) noexcept { return vh::invoke<Hash>(0x45784518C096EBA4ull, ped); }
inline int GET_PED_PARACHUTE_STATE(Ped ped) noexcept { return vh::invoke<int>(0x833686498630267Dull, ped); }
inline Hash GET_PED_RELATIONSHIP_GROUP_HASH(Ped ped) noexcept { return vh::invoke<Hash>(0x9D26A0FB82422FB7ull, ped); }
inline int GET_SEAT_PED_IS_USING(Ped ped) noexcept { return vh::invoke<int>(0xDDD5FF1AB18934A8ull, ped); }
inline Vehicle GET_VEHICLE_PED_IS_USING(Ped ped, BOOL includeEntering = FALSE) noexcept {
    return vh::invoke<Vehicle>(0xE5D157829F6B52FEull, ped, includeEntering);
}
inline BOOL IS_PED_A_PLAYER(Ped ped) noexcept { return vh::invoke<BOOL>(0x73934974EDACB3CBull, ped); }
inline BOOL IS_PED_BEING_JACKED(Ped ped) noexcept { return vh::invoke<BOOL>(0x20E676EC65B6801Dull, ped); }
inline BOOL IS_PED_DEAD_OR_DYING(Ped ped, BOOL checkInjury = TRUE) noexcept {
    return vh::invoke<BOOL>(0x7736AFC7CCE82124ull, ped, checkInjury);
}
inline BOOL IS_PED_FATALLY_INJURED(Ped ped) noexcept { return vh::invoke<BOOL>(0xA912A57F27C6BAF8ull, ped); }
inline BOOL IS_PED_HUMAN(Ped ped) noexcept { return vh::invoke<BOOL>(0x566D8862467FF9E2ull, ped); }
inline BOOL IS_PED_IN_ANY_VEHICLE(Ped ped, BOOL atGetIn = FALSE, BOOL p2 = FALSE, BOOL p3 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xE2DA35F466854298ull, ped, atGetIn, p2, p3);
}
inline BOOL IS_PED_IN_PARACHUTE_FREE_FALL(Ped ped) noexcept { return vh::invoke<BOOL>(0xF0E3EDFF82317425ull, ped); }
inline BOOL IS_PED_IN_VEHICLE(Ped ped, Vehicle veh, BOOL atGetIn = FALSE, BOOL p3 = FALSE, BOOL p4 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xD86446245C11B5F8ull, ped, veh, atGetIn, p3, p4);
}
inline BOOL IS_PED_MALE(Ped ped) noexcept { return vh::invoke<BOOL>(0x8B7745B99260A055ull, ped); }
inline BOOL IS_PED_MODEL(Ped ped, Hash model) noexcept { return vh::invoke<BOOL>(0xCA75A408362AA4E5ull, ped, model); }
inline BOOL IS_PED_ON_FOOT(Ped ped) noexcept { return vh::invoke<BOOL>(0x4C80A64DFE011982ull, ped); }
inline BOOL IS_PED_RAGDOLL(Ped ped) noexcept { return vh::invoke<BOOL>(0xA7E3A4AAB81B1688ull, ped); }
inline BOOL IS_PED_SITTING_IN_ANY_VEHICLE(Ped ped) noexcept { return vh::invoke<BOOL>(0x124601077D955A79ull, ped); }
inline BOOL IS_PED_SITTING_IN_VEHICLE(Ped ped, Vehicle veh) noexcept { return vh::invoke<BOOL>(0x86DCF03D57F755E2ull, ped, veh); }
inline void KNOCK_PED_OFF_VEHICLE(Ped ped) noexcept { vh::invoke<void>(0x83D657BEBA443458ull, ped); }
inline void RESET_PED_LAST_VEHICLE(Ped ped) noexcept { vh::invoke<void>(0x9572274444721730ull, ped); }
inline void RESURRECT_PED(Ped ped) noexcept { vh::invoke<void>(0x74639FCA8E43717Cull, ped); }
inline void REVIVE_INJURED_PED(Ped ped) noexcept { vh::invoke<void>(0x773266317275327Cull, ped); }
inline void SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(Ped ped, BOOL toggle) noexcept {
    vh::invoke<void>(0x9268240B607556B2ull, ped, toggle);
}
inline void SET_BLOCKING_OF_NON_TEMPORARY_EVENTS_FOR_AMBIENT_PEDS_THIS_FRAME(BOOL toggle) noexcept {
    vh::invoke<void>(0xBB7A09AC66EE0B5Dull, toggle);
}
inline void SET_CREATE_RANDOM_COPS(BOOL toggle) noexcept { vh::invoke<void>(0xFDB2AC92EFD1974Dull, toggle); }
inline void SET_PED_CAN_BE_KNOCKED_OFF_VEHICLE(Ped ped, int state) noexcept {
    vh::invoke<void>(0xE4B883B7859ACA96ull, ped, state);
}
inline void SET_PED_CAN_RAGDOLL(Ped ped, BOOL toggle) noexcept {
    vh::invoke<void>(0xA95AB1D54ED7C88Full, ped, toggle);
}
inline void SET_PED_DENSITY_MULTIPLIER_THIS_FRAME(float mult) noexcept {
    vh::invoke<void>(0x20E10293D13ADD21ull, mult);
}
inline void SET_PED_DESIRED_HEADING(Ped ped, float heading) noexcept {
    vh::invoke<void>(0xD557018F55A58131ull, ped, heading);
}
inline void SET_PED_GRAVITY(Ped ped, BOOL toggle) noexcept { vh::invoke<void>(0x495269F5600BB849ull, ped, toggle); }
inline void SET_PED_INTO_VEHICLE(Ped ped, Vehicle veh, int seatIndex) noexcept {
    vh::invoke<void>(0x61E3F9C208A4F29Dull, ped, veh, seatIndex);
}
inline void SET_PED_KEEP_TASK(Ped ped, BOOL toggle) noexcept { vh::invoke<void>(0xF043FD1068E2C789ull, ped, toggle); }
inline void SET_PED_MAX_HEALTH(Ped ped, int value) noexcept { vh::invoke<void>(0xB0CBE62C0A09C873ull, ped, value); }
inline void SET_PED_MONEY(Ped ped, int amount) noexcept { vh::invoke<void>(0x797B3E4A563769F1ull, ped, amount); }
inline void SET_PED_PLAYS_HEAD_ON_HORN_ANIM_WHEN_DIES_IN_VEHICLE(Ped ped, BOOL toggle) noexcept {
    vh::invoke<void>(0x58A512C26B26B40Eull, ped, toggle);
}
inline void SET_PED_RELATIONSHIP_GROUP_HASH(Ped ped, Hash groupHash) noexcept {
    vh::invoke<void>(0x7D62226D37F58B53ull, ped, groupHash);
}
inline void SET_SCENARIO_PED_DENSITY_MULTIPLIER_THIS_FRAME(float mult) noexcept {
    vh::invoke<void>(0x5E3FC76785AA9EBCull, mult);
}
inline BOOL _GET_IS_PED_IN_DISPUTE_WITH_PED(Ped ped, Ped target) noexcept {
    return vh::invoke<BOOL>(0xEDFEB46DCCEAAF4Dull, ped, target);
}
}  // namespace PED

namespace PERSCHAR {
inline int VI_GET_PERSCHAR_CHARACTER_HASH(Entity persChar) noexcept {
    return vh::invoke<int>(0xE14D40F7F7B2B95Dull, persChar);
}
}  // namespace PERSCHAR

namespace PHYSICS {
inline void ACTIVATE_PHYSICS(Entity e) noexcept { vh::invoke<void>(0x0F1DF8CF8EFCEE52ull, e); }
inline void SET_DISABLE_BREAKING(Entity e, BOOL toggle) noexcept { vh::invoke<void>(0x9DF182A4A313E57Bull, e, toggle); }
inline void SET_DISABLE_FRAG_DAMAGE(Entity e, BOOL toggle) noexcept { vh::invoke<void>(0xDE3E9304FE45C512ull, e, toggle); }
}  // namespace PHYSICS

namespace PLAYER {
inline void CLEAR_PLAYER_WANTED_LEVEL(Entity player) noexcept { vh::invoke<void>(0x6D738559B1B46693ull, player); }
inline void DISABLE_PLAYER_FIRING(Any player, BOOL toggle = TRUE) noexcept {
    vh::invoke<void>(0x2A060376D68F6D60ull, player, toggle);
}
inline int GET_MAX_WANTED_LEVEL() noexcept { return vh::invoke<int>(0x1D4867B52FB3052Eull); }
inline Vehicle GET_PLAYERS_LAST_VEHICLE() noexcept { return vh::invoke<Vehicle>(0xF4F4E615D069188Dull); }
inline int GET_PLAYER_INDEX() noexcept { return vh::invoke<int>(0x26A8372BB81C7A4Full); }
inline Ped GET_PLAYER_PED(int playerId) noexcept { return vh::invoke<Ped>(0x2DFE46C8D8A0DAA1ull, playerId); }
inline int GET_PLAYER_WANTED_LEVEL(Entity player) noexcept { return vh::invoke<int>(0xF6740262543ACD06ull, player); }
inline BOOL IS_PLAYER_BEING_ARRESTED(Entity player, BOOL atArresting) noexcept {
    return vh::invoke<BOOL>(0x9C3A7C8B37E7C516ull, player, atArresting);
}
inline BOOL IS_PLAYER_DEAD(int playerId) noexcept { return vh::invoke<BOOL>(0x98670C68D163C034ull, playerId); }
inline BOOL IS_PLAYER_FREE_AIMING(int playerId) noexcept { return vh::invoke<BOOL>(0xB41E31626C906982ull, playerId); }
inline BOOL IS_PLAYER_PLAYING(int playerId) noexcept { return vh::invoke<BOOL>(0x93551A734004CA67ull, playerId); }
inline Ped PLAYER_PED_ID() noexcept { return vh::invoke<Ped>(0x6471F11FF69D8A77ull); }
inline void RESET_PLAYER_ARREST_STATE(Entity player) noexcept { vh::invoke<void>(0x3CE0E8AFED6E86CEull, player); }
inline void SET_ALL_RANDOM_PEDS_FLEE_THIS_FRAME(Entity player) noexcept {
    vh::invoke<void>(0xD0E214F52A3E6759ull, player);
}
inline void SET_EVERYONE_IGNORE_PLAYER(Entity player, BOOL toggle) noexcept {
    vh::invoke<void>(0x76DA47ADCB9CF589ull, player, toggle);
}
inline void SET_MAX_WANTED_LEVEL(int maxWanted) noexcept { vh::invoke<void>(0x11DC91E6D75B42D3ull, maxWanted); }
inline void SET_POLICE_IGNORE_PLAYER(Entity player, BOOL toggle) noexcept {
    vh::invoke<void>(0x3CDC5451252F7504ull, player, toggle);
}
inline void VI_RAISE_PLAYER_WANTED_LEVEL(Entity player, int level) noexcept {
    vh::invoke<void>(0x88C97E5E37D82C5Full, player, level);
}
inline void _SET_DISABLE_PLAYER_WANTED_LEVEL(Entity player, BOOL disabled) noexcept {
    vh::invoke<void>(0xC6E004E4798B2EC7ull, player, disabled);
}
}  // namespace PLAYER

namespace POPULATION {
inline void DISABLE_AMBIENT_ROAD_POPULATION(BOOL p0, BOOL p1) noexcept {
    vh::invoke<void>(0x577DA37A39233D5Cull, p0, p1);
}
inline void ENABLE_AMBIENT_ROAD_POPULATION() noexcept { vh::invoke<void>(0x1ADD715E436F420Bull); }
}  // namespace POPULATION

namespace SHAPETEST {
inline Hash GET_SHAPE_TEST_RESULT(int handle, BOOL* hit, Vector3* endCoords, Vector3* surfaceNormal, Entity* entityHit, BOOL p5 = FALSE) noexcept {
    return vh::invoke<Hash>(0xAEF704E212175383ull, handle, hit, endCoords, surfaceNormal, entityHit, p5);
}
inline int START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE(Vector3 from, Vector3 to, int flags, Entity ignore, int p4 = 7) noexcept {
    return vh::invoke<int>(0x5CE1AA79C886F927ull, from, to, flags, ignore, p4);
}
inline int START_SHAPE_TEST_BOX(Vector3 pos, Vector3 dim, Vector3 rot, int rotOrder, int flags, Entity ignore, int p6 = 7) noexcept {
    return vh::invoke<int>(0x3BBFE2E701B99E9Dull, pos, dim, rot, rotOrder, flags, ignore, p6);
}
inline int START_SHAPE_TEST_CAPSULE(Vector3 from, Vector3 to, float radius, int flags, Entity ignore, int p5 = 7) noexcept {
    return vh::invoke<int>(0x7075537FD7A862E4ull, from, to, radius, flags, ignore, p5);
}
inline int START_SHAPE_TEST_LOS_PROBE(Vector3 from, Vector3 to, int flags, Entity ignore, int p4 = 7) noexcept {
    return vh::invoke<int>(0xC22B06F181160A27ull, from, to, flags, ignore, p4);
}
inline int START_SHAPE_TEST_SWEPT_SPHERE(Vector3 from, Vector3 to, float radius, int flags, Entity ignore, int p5 = 7) noexcept {
    return vh::invoke<int>(0xF608CDCF55A4837Cull, from, to, radius, flags, ignore, p5);
}
}  // namespace SHAPETEST

namespace STATS {
inline BOOL STAT_ID_GET_FLOAT(const void* statId, float* outVal) noexcept {
    return vh::invoke<BOOL>(0x63953AB228519363ull, statId, outVal);
}
inline BOOL STAT_ID_GET_INT(const void* statId, int32_t* outVal) noexcept {
    return vh::invoke<BOOL>(0x37FD10C1898043D5ull, statId, outVal);
}
inline BOOL STAT_ID_SET_FLOAT(const void* statId, float val) noexcept {
    return vh::invoke<BOOL>(0xEF3A1097B7E42095ull, statId, val);
}
inline BOOL STAT_ID_SET_INT(const void* statId, int32_t val) noexcept {
    return vh::invoke<BOOL>(0x6A19A1115B220A20ull, statId, val);
}
inline void _STAT_ID_INCREMENT_FLOAT(const void* statId, float delta) noexcept {
    vh::invoke<void>(0x5C29F6C6B5B81C71ull, statId, delta);
}
inline void _STAT_ID_INCREMENT_INT(const void* statId, int32_t delta) noexcept {
    vh::invoke<void>(0xFB320DA195FE7B16ull, statId, delta);
}
}  // namespace STATS

namespace STREAMING {
inline void CLEAR_FOCUS() noexcept { vh::invoke<void>(0x1B6C104179335083ull); }
inline BOOL HAS_MODEL_LOADED(Hash model) noexcept { return vh::invoke<BOOL>(0x622A2E49ED7C4747ull, model); }
inline BOOL IS_MODEL_A_PED(Hash model) noexcept { return vh::invoke<BOOL>(0x292E82253C0F6216ull, model); }
inline BOOL IS_MODEL_A_VEHICLE(Hash model) noexcept { return vh::invoke<BOOL>(0xD21824F5CAB09D98ull, model); }
inline BOOL IS_MODEL_IN_CDIMAGE(Hash model) noexcept { return vh::invoke<BOOL>(0x8E930071290C4928ull, model); }
inline BOOL IS_MODEL_VALID(Hash model) noexcept { return vh::invoke<BOOL>(0xF848F103C6D37271ull, model); }
inline BOOL IS_PLAYER_SWITCH_IN_PROGRESS() noexcept { return vh::invoke<BOOL>(0xAD6886E212DF34E0ull); }
inline void REQUEST_COLLISION_AT_COORD(Vector3 pos) noexcept { vh::invoke<void>(0x9D5FCC36F5C8DF0Eull, pos); }
inline void REQUEST_MODEL(Hash model, BOOL p1 = FALSE) noexcept { vh::invoke<void>(0x9DB903CF05D701C5ull, model, p1); }
inline void SET_FOCUS_ENTITY(Entity e) noexcept { vh::invoke<void>(0x70B42CF66AA5122Aull, e); }
inline void SET_FOCUS_POS_AND_VEL(Vector3 pos, Vector3 vel) noexcept { vh::invoke<void>(0x99BABF1DDA091077ull, pos, vel); }
inline void SET_MODEL_AS_NO_LONGER_NEEDED(Hash model) noexcept { vh::invoke<void>(0xD742B065B5269106ull, model); }
inline BOOL _IS_MODEL_AN_OBJECT(Hash model) noexcept { return vh::invoke<BOOL>(0xF3059961D8B11E46ull, model); }
}  // namespace STREAMING

namespace TASK {
inline void CLEAR_PED_SECONDARY_TASK(Ped ped) noexcept { vh::invoke<void>(0x06DF28F8E8931309ull, ped); }
inline void CLEAR_PED_TASKS(Ped ped, BOOL p1 = TRUE, BOOL p2 = FALSE) noexcept {
    vh::invoke<void>(0xE9500D321E10C3EDull, ped, p1, p2);
}
inline void CLEAR_PED_TASKS_IMMEDIATELY(Ped ped, BOOL p1 = TRUE, BOOL p2 = FALSE) noexcept {
    vh::invoke<void>(0x834CDF67555CB075ull, ped, p1, p2);
}
inline Hash GET_ACTIVE_VEHICLE_MISSION_TYPE(Vehicle veh) noexcept {
    return vh::invoke<Hash>(0x1A12B354ACB51459ull, veh);
}
inline BOOL GET_IS_TASK_ACTIVE(Ped ped, int taskIndex) noexcept {
    return vh::invoke<BOOL>(0x3855BEAA4F89FCCEull, ped, taskIndex);
}
inline int GET_SCRIPT_TASK_STATUS(Ped ped, Hash taskHash, BOOL p2 = TRUE) noexcept {
    return vh::invoke<int>(0x79CD772A880E4147ull, ped, taskHash, p2);
}
inline BOOL IS_PED_GETTING_UP(Ped ped) noexcept { return vh::invoke<BOOL>(0x0D0FF113D58B1E2Aull, ped); }
inline BOOL IS_PED_IN_WRITHE(Ped ped) noexcept { return vh::invoke<BOOL>(0xD91829BF21492ADEull, ped); }
inline BOOL IS_PED_RUNNING(Ped ped) noexcept { return vh::invoke<BOOL>(0xE890D75D3AD79003ull, ped); }
inline BOOL IS_PED_SPRINTING(Ped ped) noexcept { return vh::invoke<BOOL>(0xD3F03E97A81BA832ull, ped); }
inline BOOL IS_PED_STILL(Ped ped) noexcept { return vh::invoke<BOOL>(0x1070FE7F53D6DAC1ull, ped); }
inline BOOL IS_PED_WALKING(Ped ped) noexcept { return vh::invoke<BOOL>(0xD464F8E521B3E7B4ull, ped); }
inline void TASK_FLYING_CIRCLE(Ped ped, float speed, Vector3 center, float radius, float p4) noexcept {
    vh::invoke<void>(0x404713338D66876Cull, ped, speed, center, radius, p4);
}
inline void TASK_FLY_AWAY(Ped ped, Entity target) noexcept {
    vh::invoke<void>(0xA5C3D6831795AC84ull, ped, target);
}
inline void TASK_LEAVE_ANY_VEHICLE(Ped ped, int delayMs = 0, int flags = 0) noexcept {
    vh::invoke<void>(0xC090DDB8AFB2AB20ull, ped, delayMs, flags);
}
inline void TASK_PARACHUTE(Ped ped, BOOL giveParachute = TRUE, BOOL instant = FALSE) noexcept {
    vh::invoke<void>(0x68117E542D0E3AC3ull, ped, giveParachute, instant);
}
inline void TASK_PAUSE(Ped ped, int durationMs) noexcept { vh::invoke<void>(0x4F356FBD18C5D992ull, ped, durationMs); }
inline void TASK_SET_BLOCKING_OF_NON_TEMPORARY_EVENTS(Ped ped, BOOL toggle) noexcept {
    vh::invoke<void>(0x677CE2966F2DEA9Eull, ped, toggle);
}
inline void TASK_SKY_DIVE(Ped ped, BOOL instant = FALSE) noexcept {
    vh::invoke<void>(0x1AC94F5F9FE8C930ull, ped, instant);
}
inline void TASK_STAND_STILL(Ped ped, int durationMs) noexcept {
    vh::invoke<void>(0x126CE6A66E641EC1ull, ped, durationMs);
}
inline void TASK_VEHICLE_DRIVE_TO_COORD(Ped ped, Vehicle veh, Vector3 pos, float speed, int p4, Hash vehModel, int drivingStyle, float stopRange, float straightLineDist) noexcept {
    vh::invoke<void>(0x9A6288581D5D55D0ull, ped, veh, pos, speed, p4, vehModel, drivingStyle, stopRange, straightLineDist);
}
inline void TASK_VEHICLE_DRIVE_WANDER(Ped ped, Vehicle veh, float speed, Hash drivingStyle = 0x104083u, BOOL p4 = FALSE) noexcept {
    vh::invoke<void>(0x62CC82FFB7FEBD6Aull, ped, veh, speed, drivingStyle, p4);
}
inline void TASK_VEHICLE_TEMP_ACTION(Ped ped, Vehicle veh, int action, int durationMs) noexcept {
    vh::invoke<void>(0x4CC61ED63BD62311ull, ped, veh, action, durationMs);
}
inline void TASK_WANDER_STANDARD(Ped ped, float p1 = 0.0f, int p2 = 0) noexcept {
    vh::invoke<void>(0xD8B095E444631F88ull, ped, p1, p2);
}
inline void TASK_WARP_PED_INTO_VEHICLE(Ped ped, Vehicle veh, int seatIndex) noexcept {
    vh::invoke<void>(0xEE3A097B6582F6EBull, ped, veh, seatIndex);
}
inline void _CLEAR_VEHICLE_TASKS(Vehicle veh) noexcept { vh::invoke<void>(0x7283AAD6EBE439B3ull, veh); }
inline void _CLEAR_VEHICLE_TASKS_SECONDARY(Vehicle veh) noexcept { vh::invoke<void>(0xF5A0B2E8145DF7E1ull, veh); }
}  // namespace TASK

namespace VEHICLE {
inline void BRING_VEHICLE_TO_HALT(Vehicle veh, float dist, int duration, BOOL p3, BOOL p4 = FALSE) noexcept {
    vh::invoke<void>(0x61CD95DFD9F4170Full, veh, dist, duration, p3, p4);
}
inline void DELETE_VEHICLE(Vehicle* veh) noexcept {
    if (veh != nullptr) vh::invoke<void>(0x73B58F071DF56F62ull, veh);
}
inline void EXPLODE_VEHICLE(Vehicle veh, BOOL isAudible, BOOL isInvisible, Entity p3 = Entity{}) noexcept {
    vh::invoke<void>(0x13A896288A231261ull, veh, isAudible, isInvisible, p3);
}
inline Ped GET_DRIVER_OF_VEHICLE(Vehicle veh) noexcept { return vh::invoke<Ped>(0x9C8175D8D69C4A3Eull, veh); }
inline Ped GET_LAST_PED_IN_VEHICLE_SEAT(Vehicle veh, int seatIndex) noexcept {
    return vh::invoke<Ped>(0x011502588BA7C4E6ull, veh, seatIndex);
}
inline Ped GET_PED_IN_VEHICLE_SEAT(Vehicle veh, int seatIndex) noexcept {
    return vh::invoke<Ped>(0x8F49AC9944BF22DDull, veh, seatIndex);
}
inline float GET_VEHICLE_BODY_HEALTH(Vehicle veh) noexcept { return vh::invoke<float>(0x81CC3E91BDEEC47Aull, veh); }
inline float GET_VEHICLE_DIRT_LEVEL(Vehicle veh) noexcept { return vh::invoke<float>(0x08DEC77710F86AAAull, veh); }
inline float GET_VEHICLE_DOOR_ANGLE_RATIO(Vehicle veh, int doorIndex) noexcept {
    return vh::invoke<float>(0x098A5D55219FEBD4ull, veh, doorIndex);
}
inline int GET_VEHICLE_DOOR_LOCK_STATUS(Vehicle veh) noexcept { return vh::invoke<int>(0xB0DB962C379802EBull, veh); }
inline float GET_VEHICLE_ENGINE_HEALTH(Vehicle veh) noexcept { return vh::invoke<float>(0xBC4DDF7E6F240053ull, veh); }
inline float GET_VEHICLE_ESTIMATED_MAX_SPEED(Vehicle veh) noexcept {
    return vh::invoke<float>(0x6EAD60F401AD0CBBull, veh);
}
inline int GET_VEHICLE_MAX_NUMBER_OF_PASSENGERS(Vehicle veh) noexcept {
    return vh::invoke<int>(0xEA19D1F9563AA0E3ull, veh);
}
inline int GET_VEHICLE_MODEL_NUMBER_OF_SEATS(Hash model) noexcept {
    return vh::invoke<int>(0x00C5E83C65A878C9ull, model);
}
inline int GET_VEHICLE_NUMBER_OF_PASSENGERS(Vehicle veh) noexcept {
    return vh::invoke<int>(0x8832864DA60C0E9Aull, veh);
}
inline float GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS(Vehicle veh) noexcept {
    return vh::invoke<float>(0x44D7211106D733B8ull, veh);
}
inline int GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS(Vehicle veh) noexcept {
    return vh::invoke<int>(0x0C94A506AA60A6C2ull, veh);
}
inline float GET_VEHICLE_PETROL_TANK_HEALTH(Vehicle veh) noexcept {
    return vh::invoke<float>(0x92AF6741E1A564CAull, veh);
}
inline BOOL GET_VEHICLE_TYRES_CAN_BURST(Vehicle veh) noexcept {
    return vh::invoke<BOOL>(0x04A118052839F2CCull, veh);
}
inline BOOL IS_THIS_MODEL_A_BOAT(Hash model) noexcept { return vh::invoke<BOOL>(0xA48BC4EA86630383ull, model); }
inline BOOL IS_THIS_MODEL_A_CAR(Hash model) noexcept { return vh::invoke<BOOL>(0x53852E42645E00E9ull, model); }
inline BOOL IS_THIS_MODEL_A_HELI(Hash model) noexcept { return vh::invoke<BOOL>(0x6241EB3F464A92E9ull, model); }
inline BOOL IS_THIS_MODEL_A_JETSKI(Hash model) noexcept { return vh::invoke<BOOL>(0xB9874E62FB539C94ull, model); }
inline BOOL IS_THIS_MODEL_A_PLANE(Hash model) noexcept { return vh::invoke<BOOL>(0x535078529427C5E3ull, model); }
inline BOOL IS_THIS_MODEL_A_QUADBIKE(Hash model) noexcept { return vh::invoke<BOOL>(0xEAFCEB0E8164EABFull, model); }
inline BOOL IS_THIS_MODEL_A_TRAIN(Hash model) noexcept { return vh::invoke<BOOL>(0x3E120E8B03F73707ull, model); }
inline BOOL IS_VEHICLE_ALARM_ACTIVATED(Vehicle veh) noexcept { return vh::invoke<BOOL>(0xBADBA0A62170658Bull, veh); }
inline BOOL IS_VEHICLE_DRIVEABLE(Vehicle veh, BOOL p1 = FALSE, BOOL p2 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xF09D8C864792D64Eull, veh, p1, p2);
}
inline BOOL IS_VEHICLE_MODEL(Vehicle veh, Hash model) noexcept {
    return vh::invoke<BOOL>(0x385DDBAAFFBA5AB1ull, veh, model);
}
inline BOOL IS_VEHICLE_SEAT_FREE(Vehicle veh, int seatIndex) noexcept {
    return vh::invoke<BOOL>(0x355B131B1FAD3E4Eull, veh, seatIndex);
}
inline BOOL IS_VEHICLE_SIREN_AUDIO_ON(Vehicle veh) noexcept { return vh::invoke<BOOL>(0xC32047AEEAF9E21Bull, veh); }
inline BOOL IS_VEHICLE_SIREN_ON(Vehicle veh) noexcept { return vh::invoke<BOOL>(0x2BD8340A7E0612F6ull, veh); }
inline BOOL IS_VEHICLE_STOPPED(Vehicle veh) noexcept { return vh::invoke<BOOL>(0x8CECADBE873CCEE5ull, veh); }
inline BOOL IS_VEHICLE_TYRE_BURST(Vehicle veh, int wheelId, BOOL completely = FALSE) noexcept {
    return vh::invoke<BOOL>(0x0522993D57192214ull, veh, wheelId, completely);
}
inline BOOL IS_VEHICLE_WINDOW_INTACT(Vehicle veh, int windowIndex) noexcept {
    return vh::invoke<BOOL>(0xC1FA4ED3F186EF59ull, veh, windowIndex);
}
inline BOOL IS_VEHICLE_WRECKED(Vehicle veh) noexcept { return vh::invoke<BOOL>(0x3F617F44825B0699ull, veh); }
inline void MODIFY_VEHICLE_TOP_SPEED(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0x8B353295CA526C73ull, veh, value);
}
inline void REMOVE_VEHICLE_WINDOW(Vehicle veh, int windowIndex) noexcept {
    vh::invoke<void>(0xEA0D220E8BA0EA5Dull, veh, windowIndex);
}
inline void RESET_VEHICLE_WHEELS(Vehicle veh, BOOL p1 = FALSE) noexcept {
    vh::invoke<void>(0x2D591A002FDD2F1Dull, veh, p1);
}
inline void ROLL_DOWN_WINDOW(Vehicle veh, int windowIndex) noexcept {
    vh::invoke<void>(0x295C2A6C00FD3840ull, veh, windowIndex);
}
inline void ROLL_UP_WINDOW(Vehicle veh, int windowIndex) noexcept {
    vh::invoke<void>(0xDA11EA31D6B94BA3ull, veh, windowIndex);
}
inline void SET_DISABLE_RANDOM_TRAINS_THIS_FRAME(BOOL toggle) noexcept {
    vh::invoke<void>(0x178990082BD779FCull, toggle);
}
inline void SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(float mult) noexcept {
    vh::invoke<void>(0xC729E2B501205689ull, mult);
}
inline void SET_RANDOM_BOATS(BOOL toggle) noexcept { vh::invoke<void>(0xB1C924780BB2BB92ull, toggle); }
inline void SET_RANDOM_TRAINS(BOOL toggle) noexcept { vh::invoke<void>(0x817D5675EEA93911ull, toggle); }
inline void SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(float mult) noexcept {
    vh::invoke<void>(0x6F1E15F3E06E2BBBull, mult);
}
inline void SET_TRAIN_CRUISE_SPEED(Vehicle train, float speed) noexcept {
    vh::invoke<void>(0x169486C3FEFDE14Dull, train, speed);
}
inline void SET_TRAIN_SPEED(Vehicle train, float speed) noexcept {
    vh::invoke<void>(0x0833504420459440ull, train, speed);
}
inline void SET_VEHICLE_ALARM(Vehicle veh, BOOL state) noexcept {
    vh::invoke<void>(0xAF1B44ADE11A2AB3ull, veh, state);
}
inline void SET_VEHICLE_BODY_HEALTH(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0x0D73985FAA33551Bull, veh, value);
}
inline void SET_VEHICLE_CAN_BE_VISIBLY_DAMAGED(Vehicle veh, BOOL state) noexcept {
    vh::invoke<void>(0x17EEABE3B407ECE5ull, veh, state);
}
inline void SET_VEHICLE_CAN_BREAK(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x4B9B99EE3A1262A6ull, veh, toggle);
}
inline void SET_VEHICLE_CHEAT_POWER_INCREASE(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0xAD41E5E73182066Bull, veh, value);
}
inline void SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME(float mult) noexcept {
    vh::invoke<void>(0x03D84ECC9F9C8B14ull, mult);
}
inline void SET_VEHICLE_DIRT_LEVEL(Vehicle veh, float dirtLevel) noexcept {
    vh::invoke<void>(0x116EA2F58A73CB9Full, veh, dirtLevel);
}
inline void SET_VEHICLE_DOORS_LOCKED(Vehicle veh, int lockStatus) noexcept {
    vh::invoke<void>(0xF8A2AA2669087595ull, veh, lockStatus);
}
inline void SET_VEHICLE_DOORS_SHUT(Vehicle veh, BOOL closeInstantly = TRUE) noexcept {
    vh::invoke<void>(0xA4EE0DA55B00329Bull, veh, closeInstantly);
}
inline void SET_VEHICLE_DOOR_BROKEN(Vehicle veh, int doorIndex, BOOL deleteDoor = TRUE) noexcept {
    vh::invoke<void>(0x5E39287F699930DFull, veh, doorIndex, deleteDoor);
}
inline void SET_VEHICLE_DOOR_OPEN(Vehicle veh, int doorIndex, BOOL loose = FALSE, BOOL openInstantly = FALSE) noexcept {
    vh::invoke<void>(0x5B98DBEDAAF31C6Dull, veh, doorIndex, loose, openInstantly);
}
inline void SET_VEHICLE_DOOR_SHUT(Vehicle veh, int doorIndex, BOOL closeInstantly = TRUE) noexcept {
    vh::invoke<void>(0xE02F15F695C3DB46ull, veh, doorIndex, closeInstantly);
}
inline void SET_VEHICLE_ENGINE_HEALTH(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0x74B9AB107423A466ull, veh, value);
}
inline void SET_VEHICLE_ENGINE_ON(Vehicle veh, BOOL value, BOOL instantly, BOOL noAutoTurnOn = FALSE) noexcept {
    vh::invoke<void>(0x3465D18749B305EBull, veh, value, instantly, noAutoTurnOn);
}
inline void SET_VEHICLE_EXPLODES_ON_HIGH_EXPLOSION_DAMAGE(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x989E1E5C5BFD6C63ull, veh, toggle);
}
inline void SET_VEHICLE_FIXED(Vehicle veh) noexcept { vh::invoke<void>(0x562E51A9867EED7Dull, veh); }
inline void SET_VEHICLE_FORWARD_SPEED(Vehicle veh, float speed, BOOL p2 = FALSE) noexcept {
    vh::invoke<void>(0x60ED09180606D50Bull, veh, speed, p2);
}
inline void SET_VEHICLE_FULLBEAM(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x9408EC238C9C66B2ull, veh, toggle);
}
inline void SET_VEHICLE_GRAVITY(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x588ADBCC60B33179ull, veh, toggle);
}
inline void SET_VEHICLE_HANDBRAKE(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x3B1668EF6E41AE51ull, veh, toggle);
}
inline void SET_VEHICLE_HAS_BEEN_OWNED_BY_PLAYER(Vehicle veh, BOOL owned) noexcept {
    vh::invoke<void>(0x12C6863A44A5C057ull, veh, owned);
}
inline void SET_VEHICLE_HAS_STRONG_AXLES(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x5BA55E03DADDAC37ull, veh, toggle);
}
inline void SET_VEHICLE_INTERIORLIGHT(Vehicle veh, BOOL state) noexcept {
    vh::invoke<void>(0x0A0EB658A09199B2ull, veh, state);
}
inline void SET_VEHICLE_IS_STOLEN(Vehicle veh, BOOL isStolen) noexcept {
    vh::invoke<void>(0x200DA36593CD037Eull, veh, isStolen);
}
inline void SET_VEHICLE_KEEP_ENGINE_ON_WHEN_ABANDONED(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x17C5DC7CEAB64580ull, veh, toggle);
}
inline void SET_VEHICLE_LIGHTS(Vehicle veh, int state) noexcept {
    vh::invoke<void>(0x6AD351829D60F5F1ull, veh, state);
}
inline void SET_VEHICLE_LOD_MULTIPLIER(Vehicle veh, float mult) noexcept {
    vh::invoke<void>(0x615133F0A0A1D4E4ull, veh, mult);
}
inline BOOL SET_VEHICLE_ON_GROUND_PROPERLY(Vehicle veh, BOOL p1 = FALSE, int p2 = 0, BOOL p3 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xFE1F80AD8D9CCCDAull, veh, p1, p2, p3);
}
inline void SET_VEHICLE_PETROL_TANK_HEALTH(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0x1C4136B3954D6E71ull, veh, value);
}
inline void SET_VEHICLE_SIREN(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x1B9107B9A2DDFF65ull, veh, toggle);
}
inline void SET_VEHICLE_STEER_BIAS(Vehicle veh, float value) noexcept {
    vh::invoke<void>(0x1611B03C7B2551EEull, veh, value);
}
inline void SET_VEHICLE_STRONG(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x36077FC254CEAAEAull, veh, toggle);
}
inline void SET_VEHICLE_TYRES_CAN_BURST(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0xCAEF901A142F5B16ull, veh, toggle);
}
inline void SET_VEHICLE_TYRE_BURST(Vehicle veh, int index, BOOL onRim, float p3 = 1000.0f) noexcept {
    vh::invoke<void>(0x7EBEF0D1E7E88C8Dull, veh, index, onRim, p3);
}
inline void SET_VEHICLE_TYRE_FIXED(Vehicle veh, int index) noexcept {
    vh::invoke<void>(0xE96DF8FD94B93678ull, veh, index);
}
inline void SET_VEHICLE_UNDRIVEABLE(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x8EC5D56B9177B454ull, veh, toggle);
}
inline void SET_VEHICLE_WHEELS_CAN_BREAK(Vehicle veh, BOOL enabled) noexcept {
    vh::invoke<void>(0xFD8A04887C6EC83Bull, veh, enabled);
}
inline void SET_VEHICLE_WHEELS_CAN_BREAK_OFF_WHEN_BLOW_UP(Vehicle veh, BOOL toggle) noexcept {
    vh::invoke<void>(0x8654434E3B9D386Cull, veh, toggle);
}
inline void STOP_BRINGING_VEHICLE_TO_HALT(Vehicle veh) noexcept {
    vh::invoke<void>(0x0225E7D183F9CCF4ull, veh);
}
inline BOOL _IS_VEHICLE_DOOR_BROKEN(Vehicle veh, int doorIndex) noexcept {
    return vh::invoke<BOOL>(0xFD52CBFD168644A9ull, veh, doorIndex);
}
}  // namespace VEHICLE

namespace WEAPON {
inline Hash GET_BEST_PED_WEAPON(Ped ped, BOOL p1 = FALSE, BOOL p2 = FALSE) noexcept {
    return vh::invoke<Hash>(0x7477751D7B7C1671ull, ped, p1, p2);
}
inline BOOL GET_CURRENT_PED_WEAPON(Ped ped, Hash* outWeapon, int attachPoint = 0, BOOL p3 = FALSE) noexcept {
    return vh::invoke<BOOL>(0x465FE2ABC5781BB4ull, ped, outWeapon, attachPoint, p3);
}
inline int GET_MAX_AMMO_IN_CLIP(Ped ped, Hash weapon) noexcept {
    return vh::invoke<int>(0x15769D055C723003ull, ped, weapon);
}
inline int GET_AMMO_BY_TYPE(Ped ped, Hash ammoType) noexcept {
    return vh::invoke<int>(0xAA86B93EC62DDFCEull, ped, ammoType);
}
inline int GET_PED_AMMO_BY_TYPE(Ped ped, Hash ammoType) noexcept {
    return vh::invoke<int>(0xAA86B93EC62DDFCEull, ped, ammoType);
}
inline Hash GET_PED_AMMO_TYPE_FROM_WEAPON(Ped ped, Hash weapon) noexcept {
    return vh::invoke<Hash>(0xCD94608B80152C74ull, ped, weapon);
}
inline BOOL HAS_PED_GOT_WEAPON(Ped ped, Hash weapon, int p2 = 0, BOOL p3 = FALSE) noexcept {
    return vh::invoke<BOOL>(0x770BD74372134FD0ull, ped, weapon, p2, p3);
}
inline BOOL SET_AMMO_IN_CLIP(Ped ped, Hash weapon, int ammo) noexcept {
    return vh::invoke<BOOL>(0x29A34B68232D56CBull, ped, weapon, ammo);
}
inline void SET_AMMO_BY_TYPE(Ped ped, Hash ammoType, int ammo, Hash addReason = 0) noexcept {
    vh::invoke<void>(0xEE189281A02E1E0Full, ped, ammoType, ammo, addReason);
}
inline void SET_PED_AMMO_BY_TYPE(Ped ped, Hash ammoType, int ammo, Hash addReason = 0) noexcept {
    vh::invoke<void>(0xEE189281A02E1E0Full, ped, ammoType, ammo, addReason);
}
inline void SET_CURRENT_PED_WEAPON(Ped ped, Hash weapon, BOOL equipNow, int attachPoint = 0, BOOL p4 = FALSE, BOOL p5 = FALSE, int p6 = 0) noexcept {
    vh::invoke<void>(0xAB6883F352096D4Dull, ped, weapon, equipNow, attachPoint, p4, p5, p6);
}
inline void SET_CURRENT_PED_WEAPON_BY_GUID(Ped ped, const void* guid, BOOL equipNow, int attachPoint = 0, BOOL p4 = FALSE, BOOL p5 = FALSE, int p6 = 0) noexcept {
    vh::invoke<void>(0xC2A86DC7ED046A01ull, ped, guid, equipNow, attachPoint, p4, p5, p6);
}
inline void SET_PED_CURRENT_WEAPON_VISIBLE(Ped ped, BOOL visible, BOOL deselect, BOOL p3 = TRUE) noexcept {
    vh::invoke<void>(0x0212658FF8DA5B33ull, ped, visible, deselect, p3);
}
inline void _HIDE_PED_WEAPONS(Ped ped, int p1 = 2, BOOL p2 = TRUE) noexcept {
    vh::invoke<void>(0x21C39C1303337791ull, ped, p1, p2);
}
inline Hash _GET_CURRENT_AMMO_TYPE_FROM_GUID(Ped ped, const void* guid) noexcept {
    return vh::invoke<Hash>(0xA9A929595062E985ull, ped, guid);
}
inline int _GET_AMMO_IN_PED_WEAPON_FROM_GUID(Ped ped, const void* guid) noexcept {
    return vh::invoke<int>(0xDE0AE69BB7DC0EC5ull, ped, guid);
}
inline BOOL GET_PED_WEAPON_GUID_AT_ATTACH_POINT(Ped ped, void* outGuid, int attachPoint, BOOL p3 = FALSE) noexcept {
    return vh::invoke<BOOL>(0xA71ADD9A96D61DDEull, ped, outGuid, attachPoint, p3);
}
inline BOOL _GET_AMMO_IN_CLIP_BY_INVENTORY_UID(Ped ped, int* outAmmo, const void* guid) noexcept {
    return vh::invoke<BOOL>(0x767F0AE99870FF7Aull, ped, outAmmo, guid);
}

// Raw 8-byte-cell templates for GUID weapon natives when callers pass custom pointer/integer cell layouts.
template <typename A1, typename A2>
inline BOOL raw_0xA71ADD9A96D61DDE(Entity p0, A1 p1, A2 p2, BOOL p3) noexcept {
    return vh::invoke<BOOL>(0xA71ADD9A96D61DDEull, p0, p1, p2, p3);
}
template <typename A1, typename A2>
inline BOOL raw_0x29A34B68232D56CB(Entity p0, A1 p1, A2 p2) noexcept {
    return vh::invoke<BOOL>(0x29A34B68232D56CBull, p0, p1, p2);
}
template <typename A1, typename A2>
inline BOOL raw_0x767F0AE99870FF7A(Entity p0, A1 p1, A2 p2) noexcept {
    return vh::invoke<BOOL>(0x767F0AE99870FF7Aull, p0, p1, p2);
}
}  // namespace WEAPON

namespace UNNAMED {
inline BOOL VI_APPLY_ITEM_TO_PED(Ped ped, uint64_t low, int high, BOOL p3 = TRUE) noexcept {
    return vh::invoke<BOOL>(0x33E80177B03DA5B6ull, ped, low, high, p3);
}
inline void _0xD91AA37E72B91618(Ped ped, uint32_t item) noexcept {
    vh::invoke<void>(0xD91AA37E72B91618ull, ped, item);
}
// Unnamed dispute-end native on build 1794606036.
inline void _0xD26887942AEDDDC6(Ped ped) noexcept {
    vh::invoke<void>(0xD26887942AEDDDC6ull, ped);
}
}  // namespace UNNAMED

}  // namespace rw::nat
