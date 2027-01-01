--!nonstrict
-- rewindvi_natives.luau
-- Verified GTA VI (build 1794606036) native hashes, pre-allocated sbuf scratch,
-- calibration state, timecycle override tracker, and guarded kinematic helpers.
-- Hot-loop calls use 64-bit hex hashes to skip ViceLuau's 6,829-name lower_bound.
-- NOTE: Poisoned aliases and unverified cutscene names are intentionally omitted.

local M = {}

-- Verified native call targets (checked against docs/natives/hand-curated-timevi.md
-- and tools/search_natives.py on Xbox Series 1.0.2.1 build 1794606036).
M.H = {
	-- Global Time, Slow Motion & Clock
	SET_TIME_SCALE = "0xAF7AB7A9697D509F", -- "f32->"
	GET_SCRIPT_TIME_SCALE = "0xAC6FA54338A21472", -- "->f32"
	GET_MAIN_TIME_WARP = "0xA2BA141A894AAF2E", -- "->f32"
	RESET_TIME_SCALE_EFFECTS = "0xE682DACD61620579", -- "->"
	SET_GAME_PAUSED = "0xD74E21B50513F772", -- "b->"
	SET_THIS_SCRIPT_CAN_BE_PAUSED = "0x860915E7CDEAC891", -- "b->"
	GET_ID_OF_THIS_THREAD = "0x9410969FAAADA3CB", -- "->i32"
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_TIME = "0xEB31C3C7A18DFDD6", -- "->f32" (scaled! never use as real dt)
	GET_SYSTEM_TIME_STEP = "0x51C501E3C0CE8D01", -- "->f32"
	GET_SYSTEM_TIME = "0xE81CA5834180DDAB", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	PAUSE_CLOCK = "0x6D40C881B2E5A6F3", -- "b,b->"
	SET_MS_PER_GAME_MINUTE = "0xB7253097FB1124C7", -- "i32->"
	GET_MS_PER_GAME_MINUTE = "0x9AFE13AD1B3472ED", -- "->i32"
	SET_WEATHER_TYPE_FROZEN = "0x247EEB5028B53208", -- "b->"
	GET_WEATHER_TYPE_FROZEN = "0x538F38AD956F1774", -- "->b"
	SET_CLOCK_TIME = "0x04D21127C5AD3A60", -- "i32,i32,i32,b->"
	GET_CLOCK_HOURS = "0x3D4E6E6637D30DF7", -- "->i32"
	GET_CLOCK_MINUTES = "0x47DC2440B1E9DDCE", -- "->i32"
	GET_CLOCK_SECONDS = "0x9D4A0F7F49EFE541", -- "->i32"
	GET_CLOCK_DAY_OF_MONTH = "0x3ABB7F5A20D02869", -- "->i32"
	GET_CLOCK_MONTH = "0x86154E53D2BB1703", -- "->i32"
	GET_CLOCK_YEAR = "0x73B5B7451EC9235D", -- "->i32"
	SET_CLOCK_DATE = "0xA9D6BE1DFD52CF6D", -- "i32,i32,i32->"

	-- Jason Focus (Dead Eye / Special Ability)
	VI_GET_PLAYER_CHARACTER_HASH = "0x6BB683FC651CCE47", -- "i32->i32" (0 -> Jason 0x072B3FF4, Lucia 0xD058819F, 0 swapped)
	IS_SPECIAL_ABILITY_ACTIVE = "0x82569A0F4E9DDC34", -- "h,i32->b" (ped handle, slot)
	IS_SPECIAL_ABILITY_ENABLED = "0xA062B76B21937A68", -- "h,i32->b" (ped handle, slot)
	SPECIAL_ABILITY_SET_ACTIVATE = "0xD4EA5753445EBFF9", -- "h,i32->"
	SPECIAL_ABILITY_SET_DISABLED = "0x10FE878A519C8447", -- "h,i32,b->" (alias _SPECIAL_ABILITY_DEACTIVATE)
	VI_GET_SPECIAL_ABILITY_AMOUNT = "0xCB46515410D66217", -- "h,i32->f32"
	SET_SPECIAL_ABILITY_METER = "0x74C5D2DAF356C98E", -- "h,i32,f32->"
	VI_CHARGE_SPECIAL_ABILITY = "0x8C63A2329E25363C", -- "h,i32,f32,b,b->"
	VI_FILL_SPECIAL_ABILITY_PART = "0xFBAEC2554BC03245", -- "h,i32,i32->"
	VI_RESET_SPECIAL_ABILITY = "0x5C6F8422C801AE63", -- "h,i32->"
	SET_SPECIAL_ABILITY_MULTIPLIER = "0x7CFBFA5CE1F132D0", -- "f32->"
	RESET_SPECIAL_ABILITY_MULTIPLIER = "0xA124491FF5466661", -- "->"
	SET_DEAD_EYE_AURA_BY_HASH = "0xD7A5B49889717E51", -- "h,i32,u32->"
	DISABLE_INTERACTIVE_FOCUS_PRESET = "0xBDA0EE0E3985B6EF", -- "i32,i32->"
	CLEAR_INTERACTIVE_FOCUS = "0x39D4C7A1A4BE6172", -- "i32->"
	GET_DEADEYE_DEPLETION_DELAY = "0x97A994169AF43049", -- "->i32"
	GET_PLAYER_INDEX = "0x26A8372BB81C7A4F", -- "->i32" (alias PLAYER_ID; returns 0 SP)

	-- FX, Audio & Timecycle
	ANIMPOSTFX_STOP_ALL = "0xB39B02DE99A9F5F2", -- "->"
	ANIMPOSTFX_IS_STACKHASH_PLAYING = "0x651F95D81107C58A", -- "u32->b"
	ANIMPOSTFX_STOP_STACKHASH = "0x0A91EC79125A3413", -- "u32->"
	CLEAR_TIMECYCLE_MODIFIER = "0x29CB6E04F1C0B50D", -- "->"
	GET_TIMECYCLE_MODIFIER_INDEX = "0x6C1D4C2C58FAC6BD", -- "->i32"
	SET_TIMECYCLE_MODIFIER_STRENGTH = "0x3AB3C0C80248B363", -- "f32->"
	SET_TRANSITION_OUT_OF_TIMECYCLE = "0xDF26AA2B44938F80", -- "f32->"
	DEACTIVATE_AUDIO_SLOWMO_MODE = "0x4CD9D3A92239CA2A", -- "i32->"
	ACTIVATE_AUDIO_SLOWMO_MODE = "0x45D148872FEFFA2D", -- "i32->"
	VISE_SET_TC_VAR = "VISE::_SET_TIMECYCLE_VAR_OVERRIDE", -- "u32,f32->b"
	VISE_CLEAR_TC_VAR = "VISE::_CLEAR_TIMECYCLE_VAR_OVERRIDE", -- "u32->b"
	VISE_GET_TC_VAR = "VISE::_GET_TIMECYCLE_VAR", -- "u32->f32"

	-- Entities, Transforms & Physics
	PLAYER_PED_ID = "0x6471F11FF69D8A77", -- "->h"
	DOES_ENTITY_EXIST = "0xD1F0E9882BD42914", -- "h->b"
	IS_ENTITY_DEAD = "0x18AFB44582A4E077", -- "h->b"
	GET_ENTITY_MODEL = "0x6DEF2C9A2589560C", -- "h->u32"
	IS_ENTITY_A_VEHICLE = "0xA03313B33C26950B", -- "h->b"
	IS_ENTITY_A_PED = "0xD225B15A307E896E", -- "h->b"
	GET_ENTITY_FORWARD_VECTOR = "0xA44F6468DBED263F", -- "h->v3"
	GET_ENTITY_COORDS = "0x6C660BB25792A0F9", -- "h,b->v3"
	SET_ENTITY_COORDS = "0xF9F5FD94F97BC258", -- "h,v3,b,b,b,b,f32->"
	SET_ENTITY_COORDS_NO_OFFSET = "0x53E25C7ADC65CCAE", -- "h,v3,b,b,b,f32->"
	GET_ENTITY_HEADING = "0x91D0AAF83DCF226A", -- "h->f32"
	SET_ENTITY_HEADING = "0xBA3B9AE430D463F9", -- "h,f32->"
	GET_ENTITY_ROTATION = "0x3CD34B701F635079", -- "h,i32->v3"
	SET_ENTITY_ROTATION = "0x0121BBE16337CEB2", -- "h,v3,i32,b->"
	GET_ENTITY_QUATERNION = "0x2EDAE1E0ED4ED0A7", -- "h,sbuf,sbuf,sbuf,sbuf->"
	GET_ENTITY_SPEED = "0x5ACC207E04945AEF", -- "h->f32"
	GET_ENTITY_SPEED_VECTOR = "0x95BE623A0D24F67E", -- "h,b->v3"
	GET_ENTITY_ROTATION_VELOCITY = "0x9749C5EA51F1FB46", -- "h->v3"
	SET_ENTITY_VELOCITY = "0x91692E90E3664484", -- "h,v3->"
	SET_ENTITY_ANGULAR_VELOCITY = "0x6C024422F1CAC1EA", -- "h,v3->"
	FREEZE_ENTITY_POSITION = "0x294E68AB82610485", -- "h,b->"
	SET_ENTITY_COMPLETELY_DISABLE_COLLISION = "0xB7EC78A51FA7F137", -- "h,b,b->"
	HAS_COLLISION_LOADED_AROUND_ENTITY = "0xAD4630A3414E9FF6", -- "h->b"
	HAS_COLLISION_LOADED_AROUND_POSITION = "0xEC63BA54940423B9", -- "v3->b"
	GET_ENTITY_HEALTH = "0x158C3F087DC97878", -- "h->i32"
	SET_ENTITY_HEALTH = "0x742054EA53D89812", -- "h,i32,h,b,b->" (7 cells)
	GET_ENTITY_MAX_HEALTH = "0x92E8F3C3EA28A89F", -- "h,b->i32" (verified-high, 3 cells)
	GET_ENTITY_UPRIGHT_VALUE = "0xAE9F3C41A9C67419", -- "h->f32" (verified-medium: 1.0 standing, <0 upside down)

	-- Peds, Tasks & Vehicles
	GET_PED_MAX_HEALTH = "0x17CDB10CB8FF5BE9", -- "h->i32" (corroborated, 2 cells)
	RESTORE_PED_STAMINA = "0x76405DE098A97F2F", -- "h,f32->" (guide, live 2026-11-26: refills sprint stamina)
	CLEAR_PLAYER_WANTED_LEVEL = "0x6D738559B1B46693", -- "h->" (verified-medium, player ped handle)
	GET_PLAYER_WANTED_LEVEL = "0xF6740262543ACD06", -- "h->i32" (verified-medium, player ped handle)
	VI_RAISE_PLAYER_WANTED_LEVEL = "0x88C97E5E37D82C5F", -- "h,i32->" (inferred-medium, live: (ped, 0) clears stars)
	IS_ENTITY_ON_FIRE = "0x31DA83C1E4283C8E", -- "h->b" (corroborated)
	STOP_FIRE_IN_RANGE = "0x42BDE8F724C70DB8", -- "v3,f32->" (corroborated, 3 cells)
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE", -- "h,b->h"
	GET_VEHICLE_PED_IS_ENTERING = "0x27C85A0306D96E51", -- "h,b->h"
	GET_PED_LAST_VEHICLE_ALT = "0x1BAF6545A8D34CFD", -- "h->h" (gated on IS_PED_IN_ANY_VEHICLE)
	IS_PED_IN_ANY_VEHICLE = "0xE2DA35F466854298", -- "h,b,b,b->b"
	IS_PED_EXITING_TRANSPORT = "0x9FEA8FB799F9C643", -- "h,h->b"
	IS_PED_ENTERING_TRANSPORT = "0xF403FF699E619C67", -- "h,h,b->b"
	IS_PED_JUMPING_OUT_OF_VEHICLE = "0xDFBB49C9BCC22001", -- "h->b"
	TASK_LEAVE_ANY_VEHICLE = "0xC090DDB8AFB2AB20", -- "h,i32,i32->" (ped, delayMs, flags)
	IS_PED_ON_FOOT = "0x4C80A64DFE011982", -- "h->b"
	IS_PED_RAGDOLL = "0xA7E3A4AAB81B1688", -- "h->b"
	IS_PED_WALKING = "0xD464F8E521B3E7B4", -- "h->b"
	IS_PED_RUNNING = "0xE890D75D3AD79003", -- "h->b"
	GET_PED_DESIRED_MOVE_BLEND_RATIO = "0x357AEC127AE82B59", -- "h->f32"
	FORCE_PED_AI_AND_ANIMATION_UPDATE = "0xEDB7D5E5DDF7BC7F", -- "h,b,b->"
	FORCE_INSTANT_LEG_IK_SETUP = "0x0592F83B12C38952", -- "h->"
	SET_FORCE_FOOTSTEP_UPDATE = "0x8132D53686975CF3", -- "h,i32->"
	SET_PED_MOVE_RATE_OVERRIDE = "0x5AF5C62EF7A407F0", -- "h,f32->"
	CLEAR_PED_MOVE_RATE_OVERRIDE = "0xA61F8F084BE6748A", -- "h->"
	SET_ENTITY_ALPHA = "0xE2618458F20896D4", -- "h,i32,b->"
	RESET_ENTITY_ALPHA = "0xB88626548BB4610B", -- "h->"
	SET_ENTITY_HAS_GRAVITY = "0x5EF7C058F31248D7", -- "h,b->"
	CLEAR_PED_TASKS = "0xE9500D321E10C3ED", -- "h,b,b->"
	CLEAR_PED_TASKS_IMMEDIATELY = "0x834CDF67555CB075", -- "h,b,b->" (hex: dup name)
	TASK_LEAVE_VEHICLE = "0x5B6F41FD2C24319E", -- "h,h,i32,h,u64,i32->" (ambiguous! prefer TASK_LEAVE_ANY_VEHICLE)
	SET_VEHICLE_FORWARD_SPEED = "0x60ED09180606D50B", -- "h,f32,b->"
	SET_VEHICLE_GRAVITY = "0x588ADBCC60B33179", -- "h,b->"
	GET_IS_VEHICLE_ENGINE_RUNNING = "0xD33613CFE552CF8A", -- "h->b"
	SET_VEHICLE_ENGINE_ON = "0x3465D18749B305EB", -- "h,b,b,b->"
	GET_VEHICLE_PETROL_TANK_HEALTH = "0x92AF6741E1A564CA", -- "h->f32" (DB says INT -> auto-guarded)
	SET_VEHICLE_PETROL_TANK_HEALTH = "0x1C4136B3954D6E71", -- "h,f32->"
	GET_VEHICLE_BODY_HEALTH = "0x81CC3E91BDEEC47A", -- "h->f32"
	SET_VEHICLE_BODY_HEALTH = "0x0D73985FAA33551B", -- "h,f32->"
	GET_VEHICLE_ENGINE_HEALTH = "0xBC4DDF7E6F240053", -- "h->f32"
	SET_VEHICLE_ENGINE_HEALTH = "0x74B9AB107423A466", -- "h,f32->"
	GET_VEHICLE_DIRT_LEVEL = "0x08DEC77710F86AAA", -- "h->f32"
	SET_VEHICLE_DIRT_LEVEL = "0x116EA2F58A73CB9F", -- "h,f32->" (corroborated, 3 cells)
	GET_NUMBER_OF_VEHICLE_DOORS = "0x187C68171888220C", -- "h->i32"
	IS_VEHICLE_DOOR_BROKEN = "0xFD52CBFD168644A9", -- "h,i32->b"
	IS_VEHICLE_DOOR_DAMAGED = "0x1CCF9BB8A9653CFA", -- "h,i32->b"
	GET_VEHICLE_DOOR_ANGLE_RATIO = "0x098A5D55219FEBD4", -- "h,i32->f32"
	SET_VEHICLE_DOOR_BROKEN = "0x5E39287F699930DF", -- "h,i32,b->"
	SET_VEHICLE_DOOR_SHUT = "0xE02F15F695C3DB46", -- "h,i32,b->"
	SET_VEHICLE_DOOR_CONTROL = "0x457EB1302A80EF14", -- "h,i32,i32,f32->"
	ARE_ALL_VEHICLE_WINDOWS_INTACT = "0x5BC35F59B5296BF2", -- "h->b"
	IS_VEHICLE_WINDOW_INTACT = "0xC1FA4ED3F186EF59", -- "h,i32->b"
	SMASH_VEHICLE_WINDOW = "0x6E20D1C36CF323AE", -- "h,i32->"
	ARE_ALL_VEHICLE_BUMPERS_INTACT = "0xF775565A7369F548", -- "h->b"
	GET_IS_LEFT_VEHICLE_HEADLIGHT_DAMAGED = "0x91C3DD274DB23C2B", -- "h->b"
	GET_IS_RIGHT_VEHICLE_HEADLIGHT_DAMAGED = "0xBC956B2BF73179A5", -- "h->b"
	GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS = "0x0C94A506AA60A6C2", -- "h->i32"
	GET_VEHICLE_PERMANENT_DEFORMATION = "0x67DBA2EBEC606795", -- "h->f32"
	IS_VEHICLE_WHEEL_DESTROYED = "0xD1B461FC37233075", -- "h,u64->b"
	GET_VEHICLE_STEERING_ANGLE = "0x44C7D18B3358FD04", -- "h->f32"
	SET_VEHICLE_STEER_BIAS = "0x1611B03C7B2551EE", -- "h,f32->"
	IS_VEHICLE_ON_ALL_WHEELS = "0xD69AB11FF2A2EE6A", -- "h->b"
	SET_VEHICLE_ON_GROUND_PROPERLY = "0xFE1F80AD8D9CCCDA", -- "h,b,i32,b->b" (corroborated, 5 cells)
	IS_VEHICLE_TYRE_BURST = "0x0522993D57192214", -- "h,i32,b->b"
	IS_VEHICLE_ANY_TYRE_BURST = "0xF6EEA69D3C3FC26A", -- "h->b"
	SET_VEHICLE_TYRE_BURST = "0x7EBEF0D1E7E88C8D", -- "h,i32,b,f32->"
	SET_VEHICLE_TYRE_FIXED = "0xE96DF8FD94B93678", -- "h,i32->"
	SET_VEHICLE_FIXED = "0x562E51A9867EED7D", -- "h->"
	-- LIVE-FAULTING 0xC0000005 on build 1794606036 (listed in M.FAULTING_HASHES; blocked in safe_call!):
	GET_CLOSEST_VEHICLE = "0xC9BAE7E4AD0BA2FC", -- "v3,f32,u32,i32->h" [FAULTS 0xC0000005 read 0x8]
	GET_RANDOM_VEHICLE_IN_SPHERE = "0x9BF5426069120B2A", -- "v3,f32,u64,i32->h" [FAULTS 0xC0000005 read 0x650]

	-- World, Streaming, Interior & Camera
	-- LIVE-FAULTING 0xC0000005 on build 1794606036 (listed in M.FAULTING_HASHES; blocked in safe_call!):
	GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD = "0x9CE61954D5D63565", -- "v3,sbuf,sbuf->b" [FAULTS 0xC0000005 read 0xFFFFFFFFFFFFFFFF]
	REQUEST_COLLISION_AT_COORD = "0x9D5FCC36F5C8DF0E", -- "v3->"
	NEW_LOAD_SCENE_START_SPHERE = "0x40D0E830AEC0755A", -- "v3,f32,i32->b"
	NEW_LOAD_SCENE_STOP = "0x63C1863CA574FEE6", -- "->" (hex: dup name)
	SET_FOCUS_POS_AND_VEL = "0x99BABF1DDA091077", -- "v3,v3->"
	CLEAR_FOCUS = "0x1B6C104179335083", -- "->"
	GET_INTERIOR_FROM_ENTITY = "0xA89B909E4BE89767", -- "h->i32"
	IS_PLAYER_SWITCH_IN_PROGRESS = "0xAD6886E212DF34E0", -- "->b"
	GET_GAMEPLAY_CAM_COORD = "0xF467A691A6ACDFDF", -- "->v3"
	GET_GAMEPLAY_CAM_ROT = "0xA7D6A859FDAD2D4A", -- "i32->v3"
	GET_GAMEPLAY_CAM_FOV = "0x311391AF095691A5", -- "->f32"
	GET_GAMEPLAY_CAM_RELATIVE_HEADING = "0xFB7667553B540AC9", -- "->f32"
	GET_GAMEPLAY_CAM_RELATIVE_PITCH = "0x57FC07D866552144", -- "->f32"
	GET_FINAL_RENDERED_CAM_COORD = "0x13D4BE90ACAD1FDA", -- "->v3"
	GET_FINAL_RENDERED_CAM_ROT = "0x7A22D9359FD97A42", -- "i32->v3"
	STOP_GAMEPLAY_CAM_SHAKING = "0x6F049A061F21BC2D", -- "b->"
	CREATE_CAMERA = "0x15B993B9A8320786", -- "u32,b->i32" (joaat DEFAULT_SCRIPTED_CAMERA = 0x019286A9)
	DESTROY_CAM = "0x2802AEBAB1981F49", -- "i32,b->"
	DOES_CAM_EXIST = "0x89B028FBEAC52BA8", -- "i32->b"
	SET_CAM_ACTIVE = "0x9EC7FF3778D6A435", -- "i32,b->"
	IS_CAM_RENDERING = "0x3AC92C60BBEA0759", -- "i32->b"
	RENDER_SCRIPT_CAMS = "0x1B6BD1B0CCD7EE98", -- "b,b,i32,b,b,i32->"
	SET_CAM_COORD = "0x611B6219061182BE", -- "i32,v3,b->"
	SET_CAM_ROT = "0xF52878E69C20597E", -- "i32,v3,i32,b->"
	SET_CAM_FOV = "0x77262BD6D89991A6", -- "i32,f32->"
	SET_CAM_MOTION_BLUR_STRENGTH = "0x9BE7E061BA0276EC", -- "i32,f32->"
	POINT_CAM_AT_COORD = "0xE3C5BF3D6B74C6CB", -- "i32,v3->"
	STOP_CAM_SHAKING = "0x8F99EB4F48733B4B", -- "i32,b->"
	IS_SCREEN_FADED_OUT = "0x20D007B80AB8D37F", -- "->b" (corroborated)

	-- Controls / Input blocking (menu open guard; call by hex hash in hot loops)
	DISABLE_ALL_CONTROL_ACTIONS = "0xEF835089D65467A5", -- "i32->" (VH unnamed, RVA 0x4BC9550; external name not in VH table)
	DISABLE_CONTROL_ACTION = "0xF863094301664992", -- "i32,u32,b->" (VH verified-high, RVA 0x4BC94F0)
	ENABLE_CONTROL_ACTION = "0xA29B3EAACAEDDFDA", -- "i32,u32,b->" (VH verified-high, RVA 0x4BC9A60)
	GET_CONTROL_UNBOUND_NORMAL = "0x13ADF63AA47B2F63", -- "i32,u32->f32"

	-- Rewind natives (build 1794606036; hashes verified from modpapi/scripthook-vi NativeDB, CC BY 4.0)
	-- Entity
	_IS_ENTITY_FROZEN = "0xA848BFF0F7C2B682", -- "h->b" (guide; IS_ENTITY_FROZEN absent)
	GET_ENTITY_TYPE = "0x5B994B1F68096953", -- "h->u32" (corroborated; Hash return: 1=ped, 2=veh, 3=obj)
	SET_ENTITY_VISIBLE = "0x37B27ED0E86B4B03", -- "h,b->" (corroborated; 2 params on GTA VI)
	SET_ENTITY_INVINCIBLE = "0x3BD903475A3C78C9", -- "h,b->" (verified-medium)
	SET_ENTITY_COLLISION = "0xF6BAC47309907DF6", -- "h,b,b,b->" (corroborated; ent, toggle, keepPhysics, p3)
	DETACH_ENTITY = "0x4071352C9B321629", -- "h,b,b->" (corroborated; ent, dynamic, collision)
	ATTACH_ENTITY_TO_ENTITY = "0x54F86920946442C7", -- "h,h,i32,v3,v3,b,b,b,b,i32->" (corroborated; 14 cells)
	SET_ENTITY_AS_MISSION_ENTITY = "0xF7D1A79123E63D77", -- "h,b,b->" (corroborated; ent, p1, p2)
	DELETE_ENTITY = "0x42E65B68B32C7387", -- "sbuf->" (corroborated; Any = Entity* 16B handle buf)
	IS_ENTITY_AN_OBJECT = "0x5C8A0210F5D85AB9", -- "h->b" (corroborated)
	IS_ENTITY_ATTACHED = "0x40A63F48119529C5", -- "h->b" (corroborated)
	GET_ENTITY_ATTACHED_TO = "0x75A99B7EA928EC77", -- "h->h" (corroborated)
	IS_ENTITY_A_MISSION_ENTITY = "0xB24B442EEC7E6F09", -- "h->b" (corroborated)
	SET_ENTITY_AS_NO_LONGER_NEEDED = "0xE9D4698BB68E2D07", -- "sbuf->" (corroborated; Any = Entity* 16B handle buf)
	STOP_ENTITY_FIRE = "0x3BF3E1677C6F8AE2", -- "h,b,b->" (corroborated; distinct from SET_ENTITY_COLLISION 0xF6BAC47309907DF6; pass true,true)

	-- Ped
	RESURRECT_PED = "0x74639FCA8E43717C", -- "h->" (corroborated)
	REVIVE_INJURED_PED = "0x773266317275327C", -- "h->" (corroborated)
	CLEAR_PED_BLOOD_DAMAGE = "0x5A5BA7E8701DD98A", -- "h->" (corroborated)
	CLEAR_PED_SECONDARY_TASK = "0x06DF28F8E8931309", -- "h->" (corroborated)
	SET_PED_INTO_VEHICLE = "0x61E3F9C208A4F29D", -- "h,h,i32->" (corroborated; ped, veh, seat; -1=driver)
	GET_PED_IN_VEHICLE_SEAT = "0x8F49AC9944BF22DD", -- "h,i32->h" (corroborated; veh, seat)
	SET_BLOCKING_OF_NON_TEMPORARY_EVENTS = "0x9268240B607556B2", -- "h,b->" (corroborated)
	SET_PED_CAN_RAGDOLL = "0xA95AB1D54ED7C88F", -- "h,b->" (corroborated)
	IS_PED_DEAD_OR_DYING = "0x7736AFC7CCE82124", -- "h,b->b" (corroborated)
	TASK_WANDER_STANDARD = "0xD8B095E444631F88", -- "h,f32,i32->" (corroborated)
	TASK_VEHICLE_DRIVE_WANDER = "0x62CC82FFB7FEBD6A", -- "h,h,f32,u32,b->" (corroborated; GTA VI driving style 0x104083)
	SET_PED_AS_NO_LONGER_NEEDED = "0xC9AB631CDA6A22BD", -- "sbuf->" (corroborated; Any = Entity* 16B handle buf)

	-- Events, Density & Screen
	SUPPRESS_SHOCKING_EVENTS_NEXT_FRAME = "0xB1B1B1967B66B052", -- "->" (corroborated)
	REMOVE_ALL_SHOCKING_EVENTS = "0xD546F23B2B85E973", -- "b->" (corroborated)
	REMOVE_DECALS_IN_RANGE = "0xFD6FD4BF7921A605", -- "v3,f32->" (corroborated)
	SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME = "0x03D84ECC9F9C8B14", -- "f32->" (corroborated)
	SET_PED_DENSITY_MULTIPLIER_THIS_FRAME = "0x20E10293D13ADD21", -- "f32->" (inferred-medium)
	SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME = "0x6F1E15F3E06E2BBB", -- "f32->" (corroborated)
	SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME = "0xC729E2B501205689", -- "f32->" (corroborated)
	IS_SCREEN_FADED_OUT = "0x20D007B80AB8D37F", -- "->b" (corroborated)

	-- Vehicle
	SET_VEHICLE_UNDRIVEABLE = "0x8EC5D56B9177B454", -- "h,b->" (corroborated; guard if missing driveable component)
	SET_VEHICLE_WHEELS_CAN_BREAK = "0xFD8A04887C6EC83B", -- "h,b->" (corroborated)
	GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS = "0x44D7211106D733B8", -- "h->f32" (inferred-medium; 1.0=intact, drops when loosened; no setter)
	SET_VEHICLE_SIREN = "0x1B9107B9A2DDFF65", -- "h,b->" (inferred-high; shares hash only with unnamed alias _0x1B9107B9A2DDFF65)
	IS_VEHICLE_SIREN_ON = "0x2BD8340A7E0612F6", -- "h->b" (inferred-medium)
	SET_VEHICLE_ALARM = "0xAF1B44ADE11A2AB3", -- "h,b->" (inferred-medium)
	IS_VEHICLE_ALARM_ACTIVATED = "0xBADBA0A62170658B", -- "h->b" (inferred-medium)
	SET_VEHICLE_DOORS_LOCKED = "0xF8A2AA2669087595", -- "h,i32->" (corroborated)
	GET_VEHICLE_DOOR_LOCK_STATUS = "0xB0DB962C379802EB", -- "h->i32" (corroborated)
	SET_VEHICLE_HANDBRAKE = "0x3B1668EF6E41AE51", -- "h,b->" (corroborated)
	SET_VEHICLE_KEEP_ENGINE_ON_WHEN_ABANDONED = "0x17C5DC7CEAB64580", -- "h,b->" (corroborated)
	SET_VEHICLE_AS_NO_LONGER_NEEDED = "0xBE729DC69D64058B", -- "sbuf->" (corroborated; Any = Entity* 16B handle buf)

	-- Object
	HAS_OBJECT_BEEN_BROKEN = "0xB633BC1D754048F3", -- "h,b->b" (corroborated)
	FIX_OBJECT_FRAGMENT = "0xB83742EA063E97EC", -- "h->" (corroborated)
	SET_ACTIVATE_OBJECT_PHYSICS_AS_SOON_AS_IT_IS_UNFROZEN = "0x106F150ABF9EC807", -- "h,b->" (corroborated)

	-- Wanted / Law
	GET_MAX_WANTED_LEVEL = "0x1D4867B52FB3052E", -- "->i32" (corroborated)
	SET_MAX_WANTED_LEVEL = "0x11DC91E6D75B42D3", -- "i32->" (verified-high)
	_SET_DISABLE_PLAYER_WANTED_LEVEL = "0xC6E004E4798B2EC7", -- "h,b->" (guide; player ped handle)
	CANCEL_ALL_POLICE_REPORTS = "0x898F4E904B06F050", -- "->" (corroborated)
	GET_WANTED_SCORE = "0xB7E09B7422A029FE", -- "h->i32" (corroborated)

	-- Weapon / Loadout
	GET_CURRENT_PED_WEAPON = "0x465FE2ABC5781BB4", -- "h,sbuf,i32,b->b" (corroborated; p1=Hash* 4B out-param)
	SET_CURRENT_PED_WEAPON = "0xAB6883F352096D4D", -- "h,u32,b,i32,b,b,i32->" (corroborated; ped, weapon, equipNow, 0, false, false, 0)
	HAS_PED_GOT_WEAPON = "0x770BD74372134FD0", -- "h,u32,i32,b->b" (corroborated)
	_HIDE_PED_WEAPONS = "0x21C39C1303337791", -- "h,i32,b->" (guide; (ped, 2, true) for empty hands — WEAPON_UNARMED is a no-op)
	GET_PED_AMMO_BY_TYPE = "0xAA86B93EC62DDFCE", -- "h,u32->i32" (corroborated)
	SET_PED_AMMO_BY_TYPE = "0xEE189281A02E1E0F", -- "h,u32,i32,u32->" (corroborated; ped, ammoType, ammo, p3)
	-- Omitted mistyped GUID natives (raw build-1794606036 sigs, unsafe if called with u32/Hash):
	--   GET_PED_WEAPON_GUID_AT_ATTACH_POINT 0xA71ADD9A96D61DDE: raw "h,sbuf,i32,b->b" (p1 is 16B outGuid*, mistyped as int)
	--   SET_AMMO_IN_CLIP                    0x29A34B68232D56CB: raw "h,sbuf,i32->b"   (p1 is 16B guid*, mistyped as Hash)
	--   _GET_AMMO_IN_CLIP_BY_INVENTORY_UID  0x767F0AE99870FF7A: raw "h,sbuf,sbuf->b"  (p1=i32* outClip, p2=16B guid*; GET_AMMO_IN_CLIP absent)

	-- Camera
	CREATE_CAMERA = "0x15B993B9A8320786", -- "u32,b->i32" (corroborated)
	DESTROY_CAM = "0x2802AEBAB1981F49", -- "i32,b->" (corroborated)
	SET_CAM_ACTIVE = "0x9EC7FF3778D6A435", -- "i32,b->" (corroborated)
	SET_CAM_COORD = "0x611B6219061182BE", -- "i32,v3,b->" (corroborated; extra trailing BOOL p2 on GTA VI)
	SET_CAM_ROT = "0xF52878E69C20597E", -- "i32,v3,i32,b->" (corroborated; cam, rot, order=2, p3=false)
	SET_CAM_FOV = "0x77262BD6D89991A6", -- "i32,f32->" (corroborated)
	SET_CAM_NEAR_CLIP = "0x8D59EC9B56DBFD7D", -- "i32,f32->" (corroborated)
	RENDER_SCRIPT_CAMS = "0x1B6BD1B0CCD7EE98", -- "b,b,i32,b,b,i32->" (corroborated; render, ease, easeTimeMs, p3, p4, p5)
	IS_GAMEPLAY_CAM_RENDERING = "0xB7CB1BED799F158E", -- "->b" (corroborated)
	GET_FINAL_RENDERED_CAM_COORD = "0x13D4BE90ACAD1FDA", -- "->v3" (corroborated)
	GET_FINAL_RENDERED_CAM_ROT = "0x7A22D9359FD97A42", -- "i32->v3" (corroborated)
	GET_FINAL_RENDERED_CAM_FOV = "0xE1AF7095FB508868", -- "->f32" (corroborated)
	STOP_GAMEPLAY_CAM_SHAKING = "0x6F049A061F21BC2D", -- "b->" (corroborated)
	IS_LOOK_INVERTED = "0xED7FFEF28849EDAC", -- "->b" (corroborated)
}

-- GTA VI PAD:: input group indices (RAGE standard: 0 = PLAYER_CONTROL, 2 = FRONTEND_CONTROL)
M.PAD_GROUP_PLAYER = 0
M.PAD_GROUP_FRONTEND = 2
M.DEFAULT_SCRIPTED_CAMERA_HASH = 0x019286A9

-- Pre-allocated allowlist kept ENABLED while the settings menu is open: camera look + walking ONLY.
-- Core LR/UD hashes verified against live vi_emotes.luau on build 1.0.2.1 (and match RDR2 JOAAT);
-- directional *_ONLY sub-hashes match RDR2 JOAAT and should be confirmed in-game on build 1.0.2.1.
-- Sprint, jump, crouch/duck, combat, weapon wheel, vehicle throttle/brake, phone, interact, pause, etc. stay blocked.
M.MENU_ALLOWED_CONTROLS = {
	-- Camera look (mouse + right stick)
	0xA987235F, -- INPUT_LOOK_LR (vi_emotes verified + JOAAT)
	0xD2047988, -- INPUT_LOOK_UD (vi_emotes verified + JOAAT)
	0xC0651D40, -- INPUT_LOOK_UP_ONLY (RDR2 JOAAT; verify in-game)
	0x8ED92E16, -- INPUT_LOOK_DOWN_ONLY (RDR2 JOAAT; verify in-game)
	0x08F8BC6D, -- INPUT_LOOK_LEFT_ONLY (RDR2 JOAAT; verify in-game)
	0xA1EB1353, -- INPUT_LOOK_RIGHT_ONLY (RDR2 JOAAT; verify in-game)
	-- Walking / movement (WASD + left stick)
	0x4D8FB4C1, -- INPUT_MOVE_LR (vi_emotes verified + JOAAT)
	0xFDA83190, -- INPUT_MOVE_UD (vi_emotes verified + JOAAT)
	0x8FD015D8, -- INPUT_MOVE_UP_ONLY (RDR2 JOAAT; verify in-game)
	0xD27782E3, -- INPUT_MOVE_DOWN_ONLY (RDR2 JOAAT; verify in-game)
	0x7065027D, -- INPUT_MOVE_LEFT_ONLY (RDR2 JOAAT; verify in-game)
	0xB4E465B4, -- INPUT_MOVE_RIGHT_ONLY (RDR2 JOAAT; verify in-game)
}

-- Pre-allocated fallback list matching RewindVI_INI.asi RVI_MENU_BLOCKED_PLAYER_CTRL (84 hashes).
-- Zero overlap with MENU_ALLOWED_CONTROLS. Entries 1..52 also run on group 2 (FRONTEND_CONTROL).
-- First 52 entries are phone/cellphone/game_menu/script_pad/frontend (safe for disable_related=true).
M.MENU_FALLBACK_BLOCKED_CONTROLS = {
	-- Phone (Arrow Up maps to D-pad Up = Phone in VODKA!)
	0x4CF871D0, -- INPUT_PHONE (vi_emotes verified + JOAAT)
	0x68F04D71, -- INPUT_PHONE_UP
	0x03136198, -- INPUT_PHONE_DOWN
	0x7CDDBE3E, -- INPUT_PHONE_LEFT
	0xA1A6ECB5, -- INPUT_PHONE_RIGHT
	0xB5380F59, -- INPUT_PHONE_SELECT
	0x4FA6140C, -- INPUT_PHONE_CANCEL
	0x977E4D98, -- INPUT_PHONE_OPTION
	0x3D192A64, -- INPUT_PHONE_EXTRA_OPTION
	0xBDE29C83, -- INPUT_PHONE_CAMERA_FOCUS_LOCK
	0xD2EE3B1E, -- INPUT_CELLPHONE_UP
	0x82196002, -- INPUT_CELLPHONE_DOWN
	0x3ABBE990, -- INPUT_CELLPHONE_LEFT
	0xD25EFDCD, -- INPUT_CELLPHONE_RIGHT
	0xDC264018, -- INPUT_CELLPHONE_SELECT
	0xDD833287, -- INPUT_CELLPHONE_CANCEL
	-- D-pad / Game Menu (verified live in vi_emotes.luau)
	0x911CB09E, -- INPUT_GAME_MENU_UP
	0x4403F97F, -- INPUT_GAME_MENU_DOWN
	0xAD7FCC5B, -- INPUT_GAME_MENU_LEFT
	0x65F9EC5B, -- INPUT_GAME_MENU_RIGHT
	0x43DBF61F, -- INPUT_GAME_MENU_ACCEPT
	0x308588E6, -- INPUT_GAME_MENU_CANCEL
	0xFBD7B3E6, -- INPUT_GAME_MENU_OPTION
	0xD596CFB0, -- INPUT_GAME_MENU_EXTRA_OPTION
	0xCBD5B26E, -- INPUT_GAME_MENU_TAB_LEFT
	0x110AD1D2, -- INPUT_GAME_MENU_TAB_RIGHT
	-- Script Pad / Script Buttons (verified live in vi_emotes.luau)
	0x0DC15ADD, -- INPUT_SCRIPT_PAD_UP
	0xB1DA5574, -- INPUT_SCRIPT_PAD_DOWN
	0x1AF81D9E, -- INPUT_SCRIPT_PAD_LEFT
	0x82A9B758, -- INPUT_SCRIPT_PAD_RIGHT
	0x37933367, -- INPUT_SCRIPT_RDOWN
	0x22A3B800, -- INPUT_SCRIPT_RRIGHT
	0xA4DB0458, -- INPUT_SCRIPT_RLEFT
	0x771D6E13, -- INPUT_SCRIPT_RUP
	0xE624C062, -- INPUT_SCRIPT_LB
	0x91E9231C, -- INPUT_SCRIPT_RB
	0x2B314A1E, -- INPUT_SCRIPT_LT
	0x26E9CD17, -- INPUT_SCRIPT_RT
	-- Frontend (verified live in vi_emotes.luau + pause)
	0x6319DB71, -- INPUT_FRONTEND_UP
	0x05CA7C52, -- INPUT_FRONTEND_DOWN
	0xA65EBAB4, -- INPUT_FRONTEND_LEFT
	0xDEB34313, -- INPUT_FRONTEND_RIGHT
	0xC7B5340A, -- INPUT_FRONTEND_ACCEPT
	0x156F7119, -- INPUT_FRONTEND_CANCEL
	0x6DB8C62F, -- INPUT_FRONTEND_X
	0x7C0162C0, -- INPUT_FRONTEND_Y
	0xE885EF16, -- INPUT_FRONTEND_LB
	0x17BEC168, -- INPUT_FRONTEND_RB
	0x51104035, -- INPUT_FRONTEND_LT
	0x6FED71BC, -- INPUT_FRONTEND_RT
	0xD82E0BD2, -- INPUT_FRONTEND_PAUSE
	0x4A903C11, -- INPUT_FRONTEND_PAUSE_ALTERNATE
	-- Gameplay / Vehicle (disable_related=false so shared WASD/look keys are untouched)
	0xAC4BD4F1, -- INPUT_OPEN_WHEEL_MENU (LB/L1)
	0xDE794E3E, -- INPUT_COVER (RB/R1)
	0xE30CD707, -- INPUT_RELOAD (B/Circle)
	0xB2F377E8, -- INPUT_MELEE_ATTACK (B/Circle)
	0xCEFD9220, -- INPUT_ENTER (Y/Triangle)
	0x07CE1E61, -- INPUT_ATTACK (RT/LMB)
	0xF84FA74F, -- INPUT_AIM (LT/RMB)
	0xD9D0E1C0, -- INPUT_JUMP
	0xD0842EDF, -- INPUT_SELECT_NEXT_WEAPON
	0xF78D7337, -- INPUT_SELECT_PREV_WEAPON
	0x972F8D1E, -- INPUT_CHARACTER_WHEEL
	0x0F39B3D4, -- INPUT_SELECT_RADAR_MODE
	0xB73BCA77, -- INPUT_CONTEXT
	0xF19BE385, -- INPUT_CONTEXT_SECONDARY
	0xF6BB7378, -- INPUT_INTERACT_POS (vi_emotes)
	0xDB096B85, -- INPUT_DUCK / LS (vi_emotes)
	0x7F8D09B8, -- INPUT_NEXT_CAMERA / RS (vi_emotes)
	0x8FFC75D6, -- INPUT_SPRINT
	0xCF8A4ECA, -- INPUT_REVEAL_HUD
	0xE31C6A41, -- INPUT_MAP
	0xFEFAB9B4, -- INPUT_VEH_EXIT
	0x5B9FD4E2, -- INPUT_VEH_ACCELERATE
	0x6E1F639B, -- INPUT_VEH_BRAKE
	0x4915AC0A, -- INPUT_VEH_RADIO_WHEEL
	0x22E0F7E7, -- INPUT_VEH_NEXT_RADIO
	0x9785CE13, -- INPUT_VEH_PREV_RADIO
	0x63A0D258, -- INPUT_VEH_HORN
	0x65D24C98, -- INPUT_VEH_HANDBRAKE
	0xF1301666, -- INPUT_VEH_HEADLIGHT
	0xD3D76761, -- INPUT_VEH_CIN_CAM
	0x26E9DC00, -- vi_emotes live LT
	0x8CC9CD42, -- vi_emotes live RT
}

-- Safe subset for disable_related=true on group 0 (phone/cellphone/game_menu/script_pad/frontend).
M.MENU_FALLBACK_RELATED_COUNT = 52

-- Critical phone + D-pad + pause hashes disabled explicitly even if DISABLE_ALL_CONTROL_ACTIONS returns without error
-- (0xEF835089D65467A5 is VH-conf: unnamed, so Luau fallback must not trust it alone).
M.MENU_CRITICAL_PHONE_DPAD = {
	0x4CF871D0, -- INPUT_PHONE
	0x68F04D71, -- INPUT_PHONE_UP
	0x03136198, -- INPUT_PHONE_DOWN
	0x7CDDBE3E, -- INPUT_PHONE_LEFT
	0xA1A6ECB5, -- INPUT_PHONE_RIGHT
	0xB5380F59, -- INPUT_PHONE_SELECT
	0x4FA6140C, -- INPUT_PHONE_CANCEL
	0x911CB09E, -- INPUT_GAME_MENU_UP
	0x4403F97F, -- INPUT_GAME_MENU_DOWN
	0xAD7FCC5B, -- INPUT_GAME_MENU_LEFT
	0x65F9EC5B, -- INPUT_GAME_MENU_RIGHT
	0x0DC15ADD, -- INPUT_SCRIPT_PAD_UP
	0xB1DA5574, -- INPUT_SCRIPT_PAD_DOWN
	0x1AF81D9E, -- INPUT_SCRIPT_PAD_LEFT
	0x82A9B758, -- INPUT_SCRIPT_PAD_RIGHT
	0x6319DB71, -- INPUT_FRONTEND_UP
	0x05CA7C52, -- INPUT_FRONTEND_DOWN
	0xA65EBAB4, -- INPUT_FRONTEND_LEFT
	0xDEB34313, -- INPUT_FRONTEND_RIGHT
	0xD82E0BD2, -- INPUT_FRONTEND_PAUSE
	0x4A903C11, -- INPUT_FRONTEND_PAUSE_ALTERNATE
	0x308588E6, -- INPUT_GAME_MENU_CANCEL
}

-- Frontend fallback used ONLY if DISABLE_ALL_CONTROL_ACTIONS(2) errors (covers phone/dpad/game_menu/frontend/pause).
M.MENU_FALLBACK_FRONTEND_BLOCKED = {
	0x4CF871D0, -- INPUT_PHONE
	0x68F04D71, -- INPUT_PHONE_UP
	0x03136198, -- INPUT_PHONE_DOWN
	0x7CDDBE3E, -- INPUT_PHONE_LEFT
	0xA1A6ECB5, -- INPUT_PHONE_RIGHT
	0xB5380F59, -- INPUT_PHONE_SELECT
	0x4FA6140C, -- INPUT_PHONE_CANCEL
	0x911CB09E, -- INPUT_GAME_MENU_UP
	0x4403F97F, -- INPUT_GAME_MENU_DOWN
	0xAD7FCC5B, -- INPUT_GAME_MENU_LEFT
	0x65F9EC5B, -- INPUT_GAME_MENU_RIGHT
	0x43DBF61F, -- INPUT_GAME_MENU_ACCEPT
	0x308588E6, -- INPUT_GAME_MENU_CANCEL
	0x6319DB71, -- INPUT_FRONTEND_UP
	0x05CA7C52, -- INPUT_FRONTEND_DOWN
	0xA65EBAB4, -- INPUT_FRONTEND_LEFT
	0xDEB34313, -- INPUT_FRONTEND_RIGHT
	0xC7B5340A, -- INPUT_FRONTEND_ACCEPT
	0x156F7119, -- INPUT_FRONTEND_CANCEL
	0xD82E0BD2, -- INPUT_FRONTEND_PAUSE
	0x4A903C11, -- INPUT_FRONTEND_PAUSE_ALTERNATE
}

-- Runtime calibration defaults (mutated in-place by apply_calibration / rewindvi_probe).
M.cal = {
	s_stop = 0.0,
	clock_unit = "ms",
	focus_slot = 0,
	focus_m_max = 1.0,
	focus_mult_ok = false,
	focus_pin_mode = "meter", -- "meter" | "charge" | "part"
	focus_deactivate_mode = "reset", -- "disabled" | "deactivate" | "toggle" | "reset"
	focus_audio_mode = nil, -- integer mode id if verified, else nil
	quat_order = "xyzw", -- "xyzw" | "wxyz"
	rot_is_deg = false,
	heading_is_deg = false,
	rotvel_is_angular = true,
	col_disable_arg = false, -- polarity for disabled arg in (ent, col, keepPhys)
	vel_set_mode = "entity_vel", -- "entity_vel" | "forward_proj" | "none"
	rewind_wheel_spin_ok = true,
	eng_hp_is_int = nil, -- auto-detected boolean by rewindvi_rewind
	petrol_hp_is_int = nil, -- auto-detected boolean by rewindvi_rewind
	probe_done = false,
	probe_build = 0,
}

-- Hashes proven to fault 0xC0000005 on Xbox Series 1.0.2.1 build 1794606036 (ViceHook.log:123-136,330-331).
-- safe_call() blocks these unconditionally and logs once so they are NEVER called silently.
local NATIVE_FAIL_TRIP_COUNT = 3
M.FAULTING_HASHES = {
	["0xC9BAE7E4AD0BA2FC"] = "GET_CLOSEST_VEHICLE (0xC0000005 read 0x8 on 1794606036)",
	["0x9BF5426069120B2A"] = "GET_RANDOM_VEHICLE_IN_SPHERE (0xC0000005 read 0x650 on 1794606036)",
	["0x9CE61954D5D63565"] = "GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD (0xC0000005 read 0xFFFFFFFFFFFFFFFF on 1794606036)",
}

local native_fail_count = 0
local hash_fail_counts: { [string]: number } = {}
local hash_disabled: { [string]: boolean } = {}
local hash_logged_once: { [string]: boolean } = {}

local function log_native_once(hash: string, msg: string)
	if hash_logged_once[hash] then
		return
	end
	hash_logged_once[hash] = true
	if vise ~= nil and type(vise.log) == "function" then
		pcall(vise.log, msg)
	end
end

function M.get_native_fail_count(): number
	return native_fail_count
end

function M.get_hash_fail_counts(): { [string]: number }
	return hash_fail_counts
end

function M.is_hash_blocked(hash: any): boolean
	if type(hash) ~= "string" then
		return false
	end
	return M.FAULTING_HASHES[hash] ~= nil or hash_disabled[hash] == true
end

function M.reset_native_faults()
	native_fail_count = 0
	for k in hash_fail_counts do
		hash_fail_counts[k] = nil
	end
	for k in hash_disabled do
		hash_disabled[k] = nil
	end
	for k in hash_logged_once do
		hash_logged_once[k] = nil
	end
end

-- Pre-allocated sbuf scratch buffers (allocated ONCE at module load; zero per-tick alloc).
local q0 = buffer.create(8)
local q1 = buffer.create(8)
local q2 = buffer.create(8)
local q3 = buffer.create(8)
local ground_z = buffer.create(8)
local ground_n = buffer.create(32)

M.bufs = {
	q0 = q0,
	q1 = q1,
	q2 = q2,
	q3 = q3,
	ground_z = ground_z,
	ground_n = ground_n,
}

-- Track active VISE timecycle overrides so clear_all_timecycle_overrides() never passes 0
-- and always cleans up every var we set (compensating for Host::fail skipping on_unload).
local active_tc_vars: { [number]: boolean } = {}
M._active_tc_vars = active_tc_vars

local H = M.H

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function is_int(x: any): boolean
	return is_finite(x) and math.floor(x) == x
end

local VALID_CLOCK_UNIT: { [string]: boolean } = { ms = true, us = true }
local VALID_FOCUS_PIN_MODE: { [string]: boolean } = { meter = true, charge = true, part = true }
local VALID_FOCUS_DEACT_MODE: { [string]: boolean } = { reset = true, disabled = true, deactivate = true, toggle = true }
local VALID_QUAT_ORDER: { [string]: boolean } = { xyzw = true, wxyz = true }
local VALID_VEL_SET_MODE: { [string]: boolean } = { entity_vel = true, forward_proj = true, none = true }

local function is_available(): boolean
	return vise ~= nil and vise.native ~= nil and type(vise.native.call) == "function"
end
M.is_available = is_available

local function handle_valid(h: any): boolean
	if type(h) ~= "string" or #h ~= 16 then
		return false
	end
	if vise ~= nil and vise.native ~= nil and type(vise.native.handle_valid) == "function" then
		return vise.native.handle_valid(h) == true
	end
	for i = 1, 16 do
		if string.byte(h, i) ~= 0 then
			return true
		end
	end
	return false
end
M.handle_valid = handle_valid

local function call(hash: string, sig: string, ...: any): ...any
	return vise.native.call(hash, sig, ...)
end
M.call = call

local function safe_call(hash: string, sig: string, ...: any): (boolean, any, any, any)
	if not is_available() then
		return false, nil, nil, nil
	end
	local fault_reason = M.FAULTING_HASHES[hash]
	if fault_reason ~= nil then
		if not hash_logged_once[hash] then
			native_fail_count += 1
			hash_fail_counts[hash] = (hash_fail_counts[hash] or 0) + 1
			log_native_once(hash, "[RewindVI][NAT] blocked faulting hash " .. hash .. ": " .. fault_reason)
		end
		return false, "faulting_hash_blocked", nil, nil
	end
	if hash_disabled[hash] then
		return false, "hash_circuit_open", nil, nil
	end
	local ok, r1, r2, r3 = pcall(vise.native.call, hash, sig, ...)
	if not ok then
		native_fail_count += 1
		local c = (hash_fail_counts[hash] or 0) + 1
		hash_fail_counts[hash] = c
		log_native_once(hash, "[RewindVI][NAT] fail " .. tostring(hash) .. ": " .. tostring(r1))
		if c >= NATIVE_FAIL_TRIP_COUNT then
			hash_disabled[hash] = true
			if vise ~= nil and type(vise.log) == "function" then
				pcall(vise.log, "[RewindVI][NAT] circuit-breaker opened for " .. tostring(hash) .. " after " .. tostring(c) .. " consecutive faults")
			end
		end
		return false, r1, nil, nil
	end
	-- Reset consecutive fault counter on success so transient bad-handle errors never disable a live native.
	if hash_fail_counts[hash] ~= nil and hash_fail_counts[hash] ~= 0 then
		hash_fail_counts[hash] = 0
	end
	return true, r1, r2, r3
end
M.safe_call = safe_call

local function valid_entity(h: any): boolean
	if not handle_valid(h) then
		return false
	end
	local ok, exists = safe_call(H.DOES_ENTITY_EXIST, "h->b", h)
	return ok and exists == true
end
M.valid_entity = valid_entity

local function validate_cal_field(k: string, v: any): boolean
	if k == "s_stop" then
		return is_finite(v) and v >= 0.0 and v <= 1.0
	elseif k == "clock_unit" then
		return type(v) == "string" and VALID_CLOCK_UNIT[v] == true
	elseif k == "focus_slot" then
		return is_int(v) and v >= 0 and v <= 7
	elseif k == "focus_m_max" then
		return is_finite(v) and v > 0.0
	elseif k == "focus_pin_mode" then
		return type(v) == "string" and VALID_FOCUS_PIN_MODE[v] == true
	elseif k == "focus_deactivate_mode" then
		return type(v) == "string" and VALID_FOCUS_DEACT_MODE[v] == true
	elseif k == "focus_audio_mode" then
		return is_int(v)
	elseif k == "quat_order" then
		return type(v) == "string" and VALID_QUAT_ORDER[v] == true
	elseif k == "vel_set_mode" then
		return type(v) == "string" and VALID_VEL_SET_MODE[v] == true
	elseif k == "probe_build" then
		return is_int(v) and v >= 0
	elseif
		k == "focus_mult_ok"
		or k == "rot_is_deg"
		or k == "heading_is_deg"
		or k == "rotvel_is_angular"
		or k == "col_disable_arg"
		or k == "rewind_wheel_spin_ok"
		or k == "eng_hp_is_int"
		or k == "petrol_hp_is_int"
		or k == "probe_done"
	then
		return type(v) == "boolean"
	end
	return false
end

local OPTIONAL_CAL_KEYS = { "focus_audio_mode", "eng_hp_is_int", "petrol_hp_is_int" }

local function apply_calibration(src: any): (number, number)
	if type(src) ~= "table" then
		return 0, 0
	end
	local dst = M.cal
	local applied = 0
	local rejected = 0
	for k, _ in dst do
		if k ~= "focus_audio_mode" and k ~= "eng_hp_is_int" and k ~= "petrol_hp_is_int" then
			local v = src[k]
			if v ~= nil then
				if validate_cal_field(k, v) then
					dst[k] = v
					applied += 1
				else
					rejected += 1
				end
			end
		end
	end
	for i = 1, #OPTIONAL_CAL_KEYS do
		local k = OPTIONAL_CAL_KEYS[i]
		local v = src[k]
		if v ~= nil then
			if validate_cal_field(k, v) then
				dst[k] = v
				applied += 1
			else
				rejected += 1
			end
		end
	end
	return applied, rejected
end
M.apply_calibration = apply_calibration

-- ---- Timecycle overrides (VISE built-in; never pass 0!) --------------------------------

function M.set_timecycle_var_override(var_u32: number, val: number): boolean
	if type(var_u32) ~= "number" or var_u32 == 0 or not is_finite(val) then
		return false
	end
	local ok, res = safe_call(H.VISE_SET_TC_VAR, "u32,f32->b", var_u32, val)
	if ok and res == true then
		active_tc_vars[var_u32] = true
		return true
	end
	return false
end

function M.clear_timecycle_var_override(var_u32: number): boolean
	if type(var_u32) ~= "number" or var_u32 == 0 or not is_finite(var_u32) then
		return false
	end
	local ok, res = safe_call(H.VISE_CLEAR_TC_VAR, "u32->b", var_u32)
	if ok and res == true then
		active_tc_vars[var_u32] = nil
		return true
	end
	return false
end

function M.get_timecycle_var(var_u32: number): (boolean, number)
	if type(var_u32) ~= "number" or var_u32 == 0 then
		return false, 0
	end
	local ok, res = safe_call(H.VISE_GET_TC_VAR, "u32->f32", var_u32)
	if ok and is_finite(res) then
		return true, res
	end
	return false, 0
end

function M.clear_all_timecycle_overrides(): (number, number)
	local cleared = 0
	local remaining = 0
	for var_u32, _ in active_tc_vars do
		if type(var_u32) == "number" and var_u32 ~= 0 and is_finite(var_u32) then
			local ok, res = safe_call(H.VISE_CLEAR_TC_VAR, "u32->b", var_u32)
			if ok and res == true then
				active_tc_vars[var_u32] = nil
				cleared += 1
			else
				remaining += 1
			end
		else
			active_tc_vars[var_u32] = nil
		end
	end
	return cleared, remaining
end

-- Aliases matching feature-module convenience names (zero extra overhead).
M.set_timecycle_override = M.set_timecycle_var_override
M.clear_timecycle_override = M.clear_timecycle_var_override

-- ---- Quaternion & fallback Euler helpers -----------------------------------------------

local function euler_to_quat_fallback(rx: number, ry: number, rz: number, is_deg: boolean): (number, number, number, number)
	if is_deg then
		local d2r = math.pi / 180.0
		rx *= d2r
		ry *= d2r
		rz *= d2r
	end
	-- GTA rotOrder = 2 (Z * X * Y intrinsic / YXZ extrinsic fallback)
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = math.cos(hx), math.sin(hx)
	local cy, sy = math.cos(hy), math.sin(hy)
	local cz, sz = math.cos(hz), math.sin(hz)
	local qw = cz * cx * cy - sz * sx * sy
	local qx = cz * sx * cy - sz * cx * sy
	local qy = cz * cx * sy + sz * sx * cy
	local qz = sz * cx * cy + cz * sx * sy
	local n = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
	if not is_finite(n) or n < 1e-8 then
		return 0, 0, 0, 1
	end
	local inv = 1.0 / n
	return qx * inv, qy * inv, qz * inv, qw * inv
end

-- Reads raw un-reordered quaternion slots (a, b, c, d) from pre-allocated sbufs.
function M.get_quat_raw_slots(ent: any): (boolean, number, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 0, 0, 1
	end
	buffer.writef32(q0, 0, 0)
	buffer.writef32(q1, 0, 0)
	buffer.writef32(q2, 0, 0)
	buffer.writef32(q3, 0, 0)
	local ok = safe_call(H.GET_ENTITY_QUATERNION, "h,sbuf,sbuf,sbuf,sbuf->", ent, q0, q1, q2, q3)
	if not ok then
		return false, 0, 0, 0, 1
	end
	local a = buffer.readf32(q0, 0)
	local b = buffer.readf32(q1, 0)
	local c = buffer.readf32(q2, 0)
	local d = buffer.readf32(q3, 0)
	if not (is_finite(a) and is_finite(b) and is_finite(c) and is_finite(d)) then
		return false, 0, 0, 0, 1
	end
	local n2 = a * a + b * b + c * c + d * d
	if n2 < 1e-4 or n2 > 4.0 then
		return false, 0, 0, 0, 1
	end
	return true, a, b, c, d
end

-- Returns (qx, qy, qz, qw, ok, from_quat_native).
-- Uses M.cal.quat_order for GET_ENTITY_QUATERNION; falls back to GET_ENTITY_ROTATION(ent, 2).
function M.get_quat_safe(ent: any, math3d: any): (number, number, number, number, boolean, boolean)
	local ok, a, b, c, d = M.get_quat_raw_slots(ent)
	if ok then
		local qx, qy, qz, qw
		if M.cal.quat_order == "wxyz" then
			qw, qx, qy, qz = a, b, c, d
		else
			qx, qy, qz, qw = a, b, c, d
		end
		if math3d ~= nil and type(math3d.quat_normalize) == "function" then
			qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)
		else
			local inv = 1.0 / math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
			qx, qy, qz, qw = qx * inv, qy * inv, qz * inv, qw * inv
		end
		return qx, qy, qz, qw, true, true
	end

	if not valid_entity(ent) then
		return 0, 0, 0, 1, false, false
	end
	local rok, rx, ry, rz = safe_call(H.GET_ENTITY_ROTATION, "h,i32->v3", ent, 2)
	if not (rok and is_finite(rx) and is_finite(ry) and is_finite(rz)) then
		return 0, 0, 0, 1, false, false
	end
	local qx, qy, qz, qw
	if math3d ~= nil and type(math3d.euler_to_quat) == "function" then
		qx, qy, qz, qw = math3d.euler_to_quat(rx, ry, rz, M.cal.rot_is_deg)
	else
		qx, qy, qz, qw = euler_to_quat_fallback(rx, ry, rz, M.cal.rot_is_deg)
	end
	return qx, qy, qz, qw, true, false
end

-- ---- Ground probe (sbuf aligned; ALWAYS pass local z_target + 2.0, never 1000.0!) -------

function M.get_ground_z_and_normal(x: number, y: number, z: number): (boolean, number, number, number, number)
	if not (is_finite(x) and is_finite(y) and is_finite(z)) then
		return false, 0, 0, 0, 1
	end
	buffer.writef32(ground_z, 0, 0)
	buffer.fill(ground_n, 0, 0, 32)
	local ok, found = safe_call(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, "v3,sbuf,sbuf->b", x, y, z, ground_z, ground_n)
	if not (ok and found == true) then
		return false, 0, 0, 0, 1
	end
	local gz = buffer.readf32(ground_z, 0)
	local nx = buffer.readf32(ground_n, 0)
	local ny = buffer.readf32(ground_n, 4)
	local nz = buffer.readf32(ground_n, 8)
	if not is_finite(gz) then
		return false, 0, 0, 0, 1
	end
	if not (is_finite(nx) and is_finite(ny) and is_finite(nz)) then
		nx, ny, nz = 0, 0, 1
	end
	return true, gz, nx, ny, nz
end
M.get_ground_z = M.get_ground_z_and_normal

-- ---- Mover velocity restore (supports entity_vel & forward_proj fallback) --------------

function M.set_mover_velocity(
	ent: any,
	is_veh: boolean,
	vx: number,
	vy: number,
	vz: number,
	wx: number?,
	wy: number?,
	wz: number?
): boolean
	if not valid_entity(ent) then
		return false
	end
	if not (is_finite(vx) and is_finite(vy) and is_finite(vz)) then
		return false
	end
	local is_zero = (vx == 0.0 and vy == 0.0 and vz == 0.0)
	local mode = M.cal.vel_set_mode
	local ok_lin = false
	if mode == "none" then
		return false
	elseif is_veh == true and mode == "forward_proj" then
		if is_zero then
			local ok_f = safe_call(H.SET_VEHICLE_FORWARD_SPEED, "h,f32,b->", ent, 0.0, false)
			local ok_e = safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, 0.0, 0.0, 0.0)
			ok_lin = ok_f or ok_e
		else
			local fok, fx, fy, fz = safe_call(H.GET_ENTITY_FORWARD_VECTOR, "h->v3", ent)
			if fok and is_finite(fx) and is_finite(fy) and is_finite(fz) then
				local v_fwd = vx * fx + vy * fy + vz * fz
				ok_lin = safe_call(H.SET_VEHICLE_FORWARD_SPEED, "h,f32,b->", ent, v_fwd, false)
			else
				ok_lin = safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, vx, vy, vz)
			end
		end
	else
		ok_lin = safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, vx, vy, vz)
		if is_veh == true and is_zero then
			local ok_f = safe_call(H.SET_VEHICLE_FORWARD_SPEED, "h,f32,b->", ent, 0.0, false)
			ok_lin = ok_lin or ok_f
		end
	end
	if is_veh == true and wx ~= nil and wy ~= nil and wz ~= nil and is_finite(wx) and is_finite(wy) and is_finite(wz) then
		safe_call(H.SET_ENTITY_ANGULAR_VELOCITY, "h,v3->", ent, wx, wy, wz)
	end
	return ok_lin
end

-- ---- Thin typed wrappers (all hot-path calls use hex hashes!) --------------------------

function M.player_ped(): any
	local ok, h = safe_call(H.PLAYER_PED_ID, "->h")
	if ok and handle_valid(h) then
		return h
	end
	return nil
end

function M.get_vehicle_using(ped: any): any
	if not valid_entity(ped) then
		return nil
	end
	local ok, v = safe_call(H.GET_VEHICLE_PED_IS_USING, "h,b->h", ped, false)
	if ok and valid_entity(v) then
		return v
	end
	return nil
end

function M.is_dead(ent: any): boolean
	if not valid_entity(ent) then
		return true
	end
	local ok, dead = safe_call(H.IS_ENTITY_DEAD, "h->b", ent)
	return ok and dead == true
end

function M.is_vehicle(ent: any): boolean
	if not valid_entity(ent) then
		return false
	end
	local ok, res = safe_call(H.IS_ENTITY_A_VEHICLE, "h->b", ent)
	return ok and res == true
end

function M.is_ped(ent: any): boolean
	if not valid_entity(ent) then
		return false
	end
	local ok, res = safe_call(H.IS_ENTITY_A_PED, "h->b", ent)
	return ok and res == true
end

function M.get_model(ent: any): (boolean, number)
	if not valid_entity(ent) then
		return false, 0
	end
	local ok, m = safe_call(H.GET_ENTITY_MODEL, "h->u32", ent)
	if ok and is_finite(m) then
		return true, m
	end
	return false, 0
end

function M.get_coords(ent: any, alive: boolean?): (boolean, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 0, 0
	end
	local ok, x, y, z = safe_call(H.GET_ENTITY_COORDS, "h,b->v3", ent, if alive == nil then true else alive)
	if ok and is_finite(x) and is_finite(y) and is_finite(z) then
		return true, x, y, z
	end
	return false, 0, 0, 0
end

function M.set_coords_no_offset(
	ent: any,
	x: number,
	y: number,
	z: number,
	p2: boolean?,
	p3: boolean?,
	p4: boolean?,
	p5: number?
): boolean
	if not valid_entity(ent) or not (is_finite(x) and is_finite(y) and is_finite(z)) then
		return false
	end
	local ok = safe_call(
		H.SET_ENTITY_COORDS_NO_OFFSET,
		"h,v3,b,b,b,f32->",
		ent,
		x,
		y,
		z,
		if p2 == nil then false else p2,
		if p3 == nil then false else p3,
		if p4 == nil then false else p4,
		if p5 == nil then -1.0 else p5
	)
	return ok
end

function M.get_heading(ent: any): (boolean, number)
	if not valid_entity(ent) then
		return false, 0
	end
	local ok, h = safe_call(H.GET_ENTITY_HEADING, "h->f32", ent)
	if ok and is_finite(h) then
		return true, h
	end
	return false, 0
end

function M.set_heading(ent: any, heading: number): boolean
	if not valid_entity(ent) or not is_finite(heading) then
		return false
	end
	return (safe_call(H.SET_ENTITY_HEADING, "h,f32->", ent, heading))
end

function M.get_rotation(ent: any, order: number?): (boolean, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 0, 0
	end
	local ok, rx, ry, rz = safe_call(H.GET_ENTITY_ROTATION, "h,i32->v3", ent, if order == nil then 2 else order)
	if ok and is_finite(rx) and is_finite(ry) and is_finite(rz) then
		return true, rx, ry, rz
	end
	return false, 0, 0, 0
end

function M.set_rotation(ent: any, rx: number, ry: number, rz: number, order: number?, p3: boolean?): boolean
	if not valid_entity(ent) or not (is_finite(rx) and is_finite(ry) and is_finite(rz)) then
		return false
	end
	return (safe_call(
		H.SET_ENTITY_ROTATION,
		"h,v3,i32,b->",
		ent,
		rx,
		ry,
		rz,
		if order == nil then 2 else order,
		if p3 == nil then true else p3
	))
end

function M.get_speed(ent: any): (boolean, number)
	if not valid_entity(ent) then
		return false, 0
	end
	local ok, spd = safe_call(H.GET_ENTITY_SPEED, "h->f32", ent)
	if ok and is_finite(spd) then
		return true, spd
	end
	return false, 0
end

function M.get_speed_vector(ent: any, relative: boolean?): (boolean, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 0, 0
	end
	local ok, vx, vy, vz = safe_call(H.GET_ENTITY_SPEED_VECTOR, "h,b->v3", ent, if relative == nil then false else relative)
	if ok and is_finite(vx) and is_finite(vy) and is_finite(vz) then
		return true, vx, vy, vz
	end
	return false, 0, 0, 0
end

function M.get_rot_velocity(ent: any): (boolean, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 0, 0
	end
	local ok, wx, wy, wz = safe_call(H.GET_ENTITY_ROTATION_VELOCITY, "h->v3", ent)
	if ok and is_finite(wx) and is_finite(wy) and is_finite(wz) then
		return true, wx, wy, wz
	end
	return false, 0, 0, 0
end

function M.get_forward_vector(ent: any): (boolean, number, number, number)
	if not valid_entity(ent) then
		return false, 0, 1, 0
	end
	local ok, fx, fy, fz = safe_call(H.GET_ENTITY_FORWARD_VECTOR, "h->v3", ent)
	if ok and is_finite(fx) and is_finite(fy) and is_finite(fz) then
		return true, fx, fy, fz
	end
	return false, 0, 1, 0
end

function M.freeze(ent: any, frozen: boolean): boolean
	if not valid_entity(ent) then
		return false
	end
	return (safe_call(H.FREEZE_ENTITY_POSITION, "h,b->", ent, frozen))
end

function M.set_collision(ent: any, enabled: boolean, keep_physics: boolean?): boolean
	if not valid_entity(ent) then
		return false
	end
	local arg_enabled = if enabled then not M.cal.col_disable_arg else M.cal.col_disable_arg
	return (safe_call(
		H.SET_ENTITY_COMPLETELY_DISABLE_COLLISION,
		"h,b,b->",
		ent,
		arg_enabled,
		if keep_physics == nil then true else keep_physics
	))
end

function M.set_vehicle_gravity(veh: any, enabled: boolean): boolean
	if not valid_entity(veh) then
		return false
	end
	return (safe_call(H.SET_VEHICLE_GRAVITY, "h,b->", veh, enabled))
end

function M.set_time_scale(scale: number): boolean
	if not is_finite(scale) then
		return false
	end
	return (safe_call(H.SET_TIME_SCALE, "f32->", scale))
end

function M.get_script_time_scale(): (boolean, number)
	local ok, s = safe_call(H.GET_SCRIPT_TIME_SCALE, "->f32")
	if ok and is_finite(s) then
		return true, s
	end
	return false, 1.0
end

function M.reset_time_scale_effects(): boolean
	return (safe_call(H.RESET_TIME_SCALE_EFFECTS, "->"))
end

function M.get_frame_count(): (boolean, number)
	local ok, fc = safe_call(H.GET_FRAME_COUNT, "->i32")
	if ok and is_finite(fc) then
		return true, fc
	end
	return false, 0
end

function M.set_game_paused(paused: boolean): boolean
	return (safe_call(H.SET_GAME_PAUSED, "b->", paused == true))
end

function M.set_this_script_can_be_paused(can_pause: boolean): boolean
	return (safe_call(H.SET_THIS_SCRIPT_CAN_BE_PAUSED, "b->", can_pause == true))
end

function M.get_id_of_this_thread(): (boolean, number)
	local ok, tid = safe_call(H.GET_ID_OF_THIS_THREAD, "->i32")
	if ok and is_int(tid) then
		return true, tid
	end
	return false, 0
end

function M.get_game_timer(): (boolean, number)
	local ok, t = safe_call(H.GET_GAME_TIMER, "->i32")
	if ok and is_finite(t) then
		return true, t
	end
	return false, 0
end

function M.get_frame_time(): (boolean, number)
	local ok, ft = safe_call(H.GET_FRAME_TIME, "->f32")
	if ok and is_finite(ft) then
		return true, ft
	end
	return false, 0.0
end

function M.get_system_time_step(): (boolean, number)
	local ok, st = safe_call(H.GET_SYSTEM_TIME_STEP, "->f32")
	if ok and is_finite(st) then
		return true, st
	end
	return false, 0.0
end

function M.get_system_time(): (boolean, number)
	local ok, st = safe_call(H.GET_SYSTEM_TIME, "->i32")
	if ok and is_finite(st) then
		return true, st
	end
	return false, 0
end

function M.get_main_time_warp(): (boolean, number)
	local ok, tw = safe_call(H.GET_MAIN_TIME_WARP, "->f32")
	if ok and is_finite(tw) then
		return true, tw
	end
	return false, 1.0
end

function M.set_weather_type_frozen(frozen: boolean): boolean
	return (safe_call(H.SET_WEATHER_TYPE_FROZEN, "b->", frozen == true))
end

function M.get_weather_type_frozen(): (boolean, boolean)
	local ok, frozen = safe_call(H.GET_WEATHER_TYPE_FROZEN, "->b")
	if ok and type(frozen) == "boolean" then
		return true, frozen
	end
	return false, false
end

function M.set_ms_per_game_minute(ms: number): boolean
	if not is_finite(ms) or ms < 0 then
		return false
	end
	return (safe_call(H.SET_MS_PER_GAME_MINUTE, "i32->", math.floor(ms)))
end

function M.get_ms_per_game_minute(): (boolean, number)
	local ok, ms = safe_call(H.GET_MS_PER_GAME_MINUTE, "->i32")
	if ok and is_finite(ms) then
		return true, ms
	end
	return false, 0
end

function M.stop_gameplay_cam_shaking(immediate: boolean?): boolean
	return (safe_call(H.STOP_GAMEPLAY_CAM_SHAKING, "b->", immediate == true))
end

function M.pause_clock(paused: boolean, p2: boolean?): boolean
	return (safe_call(H.PAUSE_CLOCK, "b,b->", paused, if p2 == nil then false else p2))
end

function M.get_clock_hms(): (boolean, number, number, number)
	local ok1, h = safe_call(H.GET_CLOCK_HOURS, "->i32")
	local ok2, m = safe_call(H.GET_CLOCK_MINUTES, "->i32")
	local ok3, s = safe_call(H.GET_CLOCK_SECONDS, "->i32")
	if ok1 and ok2 and ok3 and is_finite(h) and is_finite(m) and is_finite(s) then
		return true, h, m, s
	end
	return false, 0, 0, 0
end

function M.get_clock_dmy(): (boolean, number, number, number)
	local ok1, d = safe_call(H.GET_CLOCK_DAY_OF_MONTH, "->i32")
	local ok2, mo = safe_call(H.GET_CLOCK_MONTH, "->i32")
	local ok3, y = safe_call(H.GET_CLOCK_YEAR, "->i32")
	if ok1 and ok2 and ok3 and is_finite(d) and is_finite(mo) and is_finite(y) then
		return true, d, mo, y
	end
	return false, 1, 1, 2026
end

function M.set_clock_time(h: number, m: number, s: number, p3: boolean?): boolean
	return (safe_call(H.SET_CLOCK_TIME, "i32,i32,i32,b->", h, m, s, if p3 == nil then false else p3))
end

function M.set_clock_date(d: number, mo: number, y: number): boolean
	return (safe_call(H.SET_CLOCK_DATE, "i32,i32,i32->", d, mo, y))
end

function M.get_health(ent: any): (boolean, number)
	if not valid_entity(ent) then
		return false, 0
	end
	local ok, hp = safe_call(H.GET_ENTITY_HEALTH, "h->i32", ent)
	if ok and is_finite(hp) then
		return true, hp
	end
	return false, 0
end

function M.set_health(ent: any, hp: number, instigator: any?, p3: boolean?, p4: boolean?): boolean
	if not valid_entity(ent) or not is_finite(hp) then
		return false
	end
	return (safe_call(
		H.SET_ENTITY_HEALTH,
		"h,i32,h,b,b->",
		ent,
		math.floor(hp + 0.5),
		if handle_valid(instigator) then instigator else nil,
		if p3 == nil then false else p3,
		if p4 == nil then false else p4
	))
end

function M.get_interior(ent: any): (boolean, number)
	if not valid_entity(ent) then
		return false, 0
	end
	local ok, id = safe_call(H.GET_INTERIOR_FROM_ENTITY, "h->i32", ent)
	if ok and is_finite(id) then
		return true, id
	end
	return false, 0
end

function M.is_player_switch_in_progress(): boolean
	local ok, res = safe_call(H.IS_PLAYER_SWITCH_IN_PROGRESS, "->b")
	return ok and res == true
end

function M.is_ped_on_foot(ped: any): boolean
	if not valid_entity(ped) then
		return false
	end
	local ok, res = safe_call(H.IS_PED_ON_FOOT, "h->b", ped)
	return ok and res == true
end

function M.is_ped_ragdoll(ped: any): boolean
	if not valid_entity(ped) then
		return false
	end
	local ok, res = safe_call(H.IS_PED_RAGDOLL, "h->b", ped)
	return ok and res == true
end

function M.has_collision_loaded(ent: any): boolean
	if not valid_entity(ent) then
		return false
	end
	local ok, res = safe_call(H.HAS_COLLISION_LOADED_AROUND_ENTITY, "h->b", ent)
	return ok and res == true
end

function M.request_collision(x: number, y: number, z: number): boolean
	if not (is_finite(x) and is_finite(y) and is_finite(z)) then
		return false
	end
	return (safe_call(H.REQUEST_COLLISION_AT_COORD, "v3->", x, y, z))
end

function M.load_scene_start_sphere(x: number, y: number, z: number, radius: number, flags: number?): boolean
	if not (is_finite(x) and is_finite(y) and is_finite(z) and is_finite(radius)) then
		return false
	end
	local ok, res = safe_call(H.NEW_LOAD_SCENE_START_SPHERE, "v3,f32,i32->b", x, y, z, radius, if flags == nil then 0 else flags)
	return ok and res == true
end

function M.load_scene_stop(): boolean
	return (safe_call(H.NEW_LOAD_SCENE_STOP, "->"))
end

function M.get_cam_coord(): (boolean, number, number, number)
	local ok, x, y, z = safe_call(H.GET_GAMEPLAY_CAM_COORD, "->v3")
	if ok and is_finite(x) and is_finite(y) and is_finite(z) then
		return true, x, y, z
	end
	return false, 0, 0, 0
end

function M.get_cam_rot(mode: number?): (boolean, number, number, number)
	local ok, rx, ry, rz = safe_call(H.GET_GAMEPLAY_CAM_ROT, "i32->v3", if mode == nil then 2 else mode)
	if ok and is_finite(rx) and is_finite(ry) and is_finite(rz) then
		return true, rx, ry, rz
	end
	return false, 0, 0, 0
end

function M.get_cam_rel_heading(): (boolean, number)
	local ok, h = safe_call(H.GET_GAMEPLAY_CAM_RELATIVE_HEADING, "->f32")
	if ok and is_finite(h) then
		return true, h
	end
	return false, 0
end

function M.get_cam_rel_pitch(): (boolean, number)
	local ok, p = safe_call(H.GET_GAMEPLAY_CAM_RELATIVE_PITCH, "->f32")
	if ok and is_finite(p) then
		return true, p
	end
	return false, 0
end

function M.get_gameplay_cam_fov(): (boolean, number)
	local ok, fov = safe_call(H.GET_GAMEPLAY_CAM_FOV, "->f32")
	if ok and is_finite(fov) then
		return true, fov
	end
	return false, 50.0
end

function M.get_final_rendered_cam_coord(): (boolean, number, number, number)
	local ok, x, y, z = safe_call(H.GET_FINAL_RENDERED_CAM_COORD, "->v3")
	if ok and is_finite(x) and is_finite(y) and is_finite(z) then
		return true, x, y, z
	end
	return false, 0, 0, 0
end

function M.get_final_rendered_cam_rot(order: number?): (boolean, number, number, number)
	local ok, rx, ry, rz = safe_call(H.GET_FINAL_RENDERED_CAM_ROT, "i32->v3", if order == nil then 2 else order)
	if ok and is_finite(rx) and is_finite(ry) and is_finite(rz) then
		return true, rx, ry, rz
	end
	return false, 0, 0, 0
end

function M.does_cam_exist(cam: number): boolean
	if not is_int(cam) then
		return false
	end
	local ok, exists = safe_call(H.DOES_CAM_EXIST, "i32->b", cam)
	return ok and exists == true
end

function M.is_cam_rendering(cam: number): boolean
	if not is_int(cam) then
		return false
	end
	local ok, rendering = safe_call(H.IS_CAM_RENDERING, "i32->b", cam)
	return ok and rendering == true
end

function M.is_screen_faded_out(): (boolean, boolean)
	local ok, faded = safe_call(H.IS_SCREEN_FADED_OUT, "->b")
	if ok and type(faded) == "boolean" then
		return true, faded
	end
	return false, false
end

function M.set_cam_active(cam: number, active: boolean): boolean
	if not is_int(cam) then
		return false
	end
	return (safe_call(H.SET_CAM_ACTIVE, "i32,b->", cam, active == true))
end

function M.destroy_cam(cam: number, this_script_only: boolean?): boolean
	if not is_int(cam) then
		return false
	end
	return (safe_call(H.DESTROY_CAM, "i32,b->", cam, if this_script_only == nil then true else this_script_only == true))
end

function M.render_script_cams(
	render: boolean,
	ease: boolean?,
	ease_time: number?,
	p3: boolean?,
	p4: boolean?,
	p5: number?
): boolean
	return (safe_call(
		H.RENDER_SCRIPT_CAMS,
		"b,b,i32,b,b,i32->",
		render == true,
		ease == true,
		if is_int(ease_time) then ease_time else 0,
		if p3 == nil then true else p3 == true,
		p4 == true,
		if is_int(p5) then p5 else 0
	))
end

function M.set_focus_pos_and_vel(x: number, y: number, z: number, vx: number?, vy: number?, vz: number?): boolean
	if not (is_finite(x) and is_finite(y) and is_finite(z)) then
		return false
	end
	return (safe_call(
		H.SET_FOCUS_POS_AND_VEL,
		"v3,v3->",
		x,
		y,
		z,
		if is_finite(vx) then vx else 0.0,
		if is_finite(vy) then vy else 0.0,
		if is_finite(vz) then vz else 0.0
	))
end

function M.clear_focus(): boolean
	return (safe_call(H.CLEAR_FOCUS, "->"))
end

function M.get_control_unbound_normal(pad_idx: number?, control_u32: number): (boolean, number)
	if not is_int(control_u32) or control_u32 < 0 then
		return false, 0.0
	end
	local g = if is_int(pad_idx) then pad_idx else M.PAD_GROUP_PLAYER
	local ok, val = safe_call(H.GET_CONTROL_UNBOUND_NORMAL, "i32,u32->f32", g, control_u32)
	if ok and is_finite(val) then
		return true, val
	end
	return false, 0.0
end

local MENU_ALLOWED_CONTROLS = M.MENU_ALLOWED_CONTROLS
local MENU_FALLBACK_BLOCKED_CONTROLS = M.MENU_FALLBACK_BLOCKED_CONTROLS
local MENU_FALLBACK_RELATED_COUNT = M.MENU_FALLBACK_RELATED_COUNT
local MENU_CRITICAL_PHONE_DPAD = M.MENU_CRITICAL_PHONE_DPAD
local MENU_FALLBACK_FRONTEND_BLOCKED = M.MENU_FALLBACK_FRONTEND_BLOCKED
local PAD_GROUP_PLAYER = M.PAD_GROUP_PLAYER
local PAD_GROUP_FRONTEND = M.PAD_GROUP_FRONTEND

function M.disable_all_controls(pad_idx: number?): boolean
	local g = if is_int(pad_idx) then pad_idx else PAD_GROUP_PLAYER
	return (safe_call(H.DISABLE_ALL_CONTROL_ACTIONS, "i32->", g))
end

function M.disable_control_action(pad_idx: number, control_u32: number, disable_related: boolean?): boolean
	if not is_int(control_u32) or control_u32 < 0 then
		return false
	end
	local g = if is_int(pad_idx) then pad_idx else PAD_GROUP_PLAYER
	return (safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", g, control_u32, disable_related == true))
end

function M.enable_control_action(pad_idx: number, control_u32: number, enable_related: boolean?): boolean
	if not is_int(control_u32) or control_u32 < 0 then
		return false
	end
	local g = if is_int(pad_idx) then pad_idx else PAD_GROUP_PLAYER
	return (safe_call(H.ENABLE_CONTROL_ACTION, "i32,u32,b->", g, control_u32, if enable_related == nil then true else enable_related == true))
end

-- Luau fallback control guard while Settings menu is open (zero heap allocations).
-- NOTE: ViceLuau ticks at ~20-34 Hz on a 60 FPS game, so RewindVI_INI.asi handles the real
-- per-frame lock via blockGameInput + blockGameKey + PAD::* when present. This fallback
-- explicitly blocks phone/dpad/frontend hashes even if DISABLE_ALL_CONTROL_ACTIONS (VH unnamed)
-- returns without error, and always re-enables ONLY camera look & walking on group 0.
function M.block_game_controls_except_look_move(): boolean
	if not is_available() then
		return false
	end
	local ok_p = safe_call(H.DISABLE_ALL_CONTROL_ACTIONS, "i32->", PAD_GROUP_PLAYER)
	if not ok_p then
		local any_fb = false
		for i = 1, #MENU_FALLBACK_BLOCKED_CONTROLS do
			local rel = (i <= MENU_FALLBACK_RELATED_COUNT)
			if safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_PLAYER, MENU_FALLBACK_BLOCKED_CONTROLS[i], rel) then
				any_fb = true
			end
		end
		ok_p = any_fb
	else
		for i = 1, #MENU_CRITICAL_PHONE_DPAD do
			safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_PLAYER, MENU_CRITICAL_PHONE_DPAD[i], true)
		end
	end
	local ok_f = safe_call(H.DISABLE_ALL_CONTROL_ACTIONS, "i32->", PAD_GROUP_FRONTEND)
	if not ok_f then
		for i = 1, #MENU_FALLBACK_FRONTEND_BLOCKED do
			safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_FRONTEND, MENU_FALLBACK_FRONTEND_BLOCKED[i], true)
		end
	else
		for i = 1, #MENU_CRITICAL_PHONE_DPAD do
			safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_FRONTEND, MENU_CRITICAL_PHONE_DPAD[i], true)
		end
	end
	for i = 1, #MENU_ALLOWED_CONTROLS do
		safe_call(H.ENABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_PLAYER, MENU_ALLOWED_CONTROLS[i], true)
	end
	return ok_p
end

function M.reset_focus_safety(ped: any?)
	safe_call(H.RESET_SPECIAL_ABILITY_MULTIPLIER, "->")
	if ped ~= nil and valid_entity(ped) then
		local slot = if is_int(M.cal.focus_slot) and M.cal.focus_slot >= 0 and M.cal.focus_slot <= 7 then M.cal.focus_slot else 0
		safe_call(H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, slot, false)
	end
	local audio_mode = M.cal.focus_audio_mode
	if is_int(audio_mode) then
		safe_call(H.DEACTIVATE_AUDIO_SLOWMO_MODE, "i32->", audio_mode)
	end
	M.clear_all_timecycle_overrides()
end

-- ---- Bookmark Restore Post-Action Helpers (all guarded + pcall!) -----------------------

function M.repair_vehicle_full(veh: any): boolean
	if not valid_entity(veh) then
		return false
	end
	local ok_fix = safe_call(H.SET_VEHICLE_FIXED, "h->", veh)
	local ok_eh, eh = safe_call(H.GET_VEHICLE_ENGINE_HEALTH, "h->f32", veh)
	if (not ok_eh) or (not is_finite(eh)) or eh < 1000.0 then
		safe_call(H.SET_VEHICLE_ENGINE_HEALTH, "h,f32->", veh, 1000.0)
	end
	local ok_bh, bh = safe_call(H.GET_VEHICLE_BODY_HEALTH, "h->f32", veh)
	if (not ok_bh) or (not is_finite(bh)) or bh < 1000.0 then
		safe_call(H.SET_VEHICLE_BODY_HEALTH, "h,f32->", veh, 1000.0)
	end
	safe_call(H.SET_VEHICLE_DIRT_LEVEL, "h,f32->", veh, 0.0)
	local ok_any, any_burst = safe_call(H.IS_VEHICLE_ANY_TYRE_BURST, "h->b", veh)
	if (not ok_any) or any_burst == true then
		for i = 0, 7 do
			safe_call(H.SET_VEHICLE_TYRE_FIXED, "h,i32->", veh, i)
		end
	end
	return ok_fix
end

function M.heal_player(ped: any): boolean
	if not valid_entity(ped) then
		return false
	end
	local ok_m, max_hp = safe_call(H.GET_PED_MAX_HEALTH, "h->i32", ped)
	if not (ok_m and is_finite(max_hp) and max_hp > 0 and max_hp <= 100000) then
		ok_m, max_hp = safe_call(H.GET_ENTITY_MAX_HEALTH, "h,b->i32", ped, false)
	end
	if not (ok_m and is_finite(max_hp) and max_hp > 0 and max_hp <= 100000) then
		return false
	end
	return M.set_health(ped, max_hp, nil, false, false)
end

function M.clear_wanted(ped: any): boolean
	if not valid_entity(ped) then
		return false
	end
	local ok = safe_call(H.CLEAR_PLAYER_WANTED_LEVEL, "h->", ped)
	local ok_w, stars = safe_call(H.GET_PLAYER_WANTED_LEVEL, "h->i32", ped)
	if (not ok) or (ok_w and is_finite(stars) and stars > 0) then
		local ok2 = safe_call(H.VI_RAISE_PLAYER_WANTED_LEVEL, "h,i32->", ped, 0)
		ok = ok or ok2
	end
	return ok
end

function M.refill_stamina(ped: any): boolean
	if not valid_entity(ped) then
		return false
	end
	return (safe_call(H.RESTORE_PED_STAMINA, "h,f32->", ped, 1.0))
end

function M.refill_focus(ped: any, m_max_hint: number?): boolean
	if not valid_entity(ped) then
		return false
	end
	local slot = M.cal.focus_slot
	if not (is_int(slot) and slot >= 0 and slot <= 7) then
		return false
	end
	local target = if is_finite(m_max_hint) and (m_max_hint :: number) > 0 then (m_max_hint :: number) else M.cal.focus_m_max
	if not (is_finite(target) and target > 0) then
		return false
	end
	local pin_mode = M.cal.focus_pin_mode or "meter"
	if pin_mode == "charge" then
		local ok_r, cur = safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, slot)
		if ok_r and is_finite(cur) then
			local delta = math.max(0.0, target - cur)
			if delta <= 0.0 then
				return true
			end
			return (safe_call(H.VI_CHARGE_SPECIAL_ABILITY, "h,i32,f32,b,b->", ped, slot, delta, true, true))
		end
		return false
	elseif pin_mode == "part" then
		return (safe_call(H.VI_FILL_SPECIAL_ABILITY_PART, "h,i32,i32->", ped, slot, math.max(1, math.floor(target))))
	end
	local ok_m = safe_call(H.SET_SPECIAL_ABILITY_METER, "h,i32,f32->", ped, slot, target)
	if ok_m then
		return true
	end
	local ok_r, cur = safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, slot)
	if ok_r and is_finite(cur) then
		local delta = math.max(0.0, target - cur)
		if delta <= 0.0 then
			return true
		end
		if safe_call(H.VI_CHARGE_SPECIAL_ABILITY, "h,i32,f32,b,b->", ped, slot, delta, true, true) then
			return true
		end
	end
	return (safe_call(H.VI_FILL_SPECIAL_ABILITY_PART, "h,i32,i32->", ped, slot, math.max(1, math.floor(target))))
end

function M.extinguish_fire_around(ent: any, radius: number?): boolean
	if not valid_entity(ent) then
		return false
	end
	local ok_c, x, y, z = M.get_coords(ent, true)
	if not ok_c then
		return false
	end
	local r = if is_finite(radius) and (radius :: number) > 0 then (radius :: number) else 8.0
	return (safe_call(H.STOP_FIRE_IN_RANGE, "v3,f32->", x, y, z, r))
end

function M.flip_vehicle_upright(veh: any): boolean
	if not valid_entity(veh) then
		return false
	end
	local ok_g, placed = safe_call(H.SET_VEHICLE_ON_GROUND_PROPERLY, "h,b,i32,b->b", veh, false, 0, false)
	local ok_u, upright = safe_call(H.GET_ENTITY_UPRIGHT_VALUE, "h->f32", veh)
	local still_tilted = (not ok_g) or (placed == false) or (ok_u and is_finite(upright) and upright < 0.3)
	if still_tilted then
		local ok_r, _rx, _ry, rz = M.get_rotation(veh, 2)
		if ok_r and is_finite(rz) then
			return M.set_rotation(veh, 0.0, 0.0, rz, 2, true)
		end
	end
	return ok_g
end

return M
