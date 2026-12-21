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
	RESET_TIME_SCALE_EFFECTS = "0xE682DACD61620579", -- "->"
	GET_FRAME_TIME = "0xEB31C3C7A18DFDD6", -- "->f32" (scaled! never use as real dt)
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	PAUSE_CLOCK = "0x6D40C881B2E5A6F3", -- "b,b->"
	SET_CLOCK_TIME = "0x04D21127C5AD3A60", -- "i32,i32,i32,b->"
	GET_CLOCK_HOURS = "0x3D4E6E6637D30DF7", -- "->i32"
	GET_CLOCK_MINUTES = "0x47DC2440B1E9DDCE", -- "->i32"
	GET_CLOCK_SECONDS = "0x9D4A0F7F49EFE541", -- "->i32"
	GET_CLOCK_DAY_OF_MONTH = "0x3ABB7F5A20D02869", -- "->i32"
	GET_CLOCK_MONTH = "0x86154E53D2BB1703", -- "->i32"
	GET_CLOCK_YEAR = "0x73B5B7451EC9235D", -- "->i32"
	SET_CLOCK_DATE = "0xA9D6BE1DFD52CF6D", -- "i32,i32,i32->"

	-- Jason Focus (Dead Eye / Special Ability)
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

	-- Peds, Tasks & Vehicles
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE", -- "h,b->h"
	IS_PED_ON_FOOT = "0x4C80A64DFE011982", -- "h->b"
	IS_PED_RAGDOLL = "0xA7E3A4AAB81B1688", -- "h->b"
	CLEAR_PED_TASKS = "0xE9500D321E10C3ED", -- "h,b,b->"
	CLEAR_PED_TASKS_IMMEDIATELY = "0x834CDF67555CB075", -- "h,b,b->" (hex: dup name)
	TASK_LEAVE_VEHICLE = "0x5B6F41FD2C24319E", -- "h,h,i32,h,u64,i32->" (ambiguous! verify in-game)
	SET_VEHICLE_FORWARD_SPEED = "0x60ED09180606D50B", -- "h,f32,b->"
	SET_VEHICLE_GRAVITY = "0x588ADBCC60B33179", -- "h,b->"
	GET_VEHICLE_BODY_HEALTH = "0x81CC3E91BDEEC47A", -- "h->f32"
	SET_VEHICLE_BODY_HEALTH = "0x0D73985FAA33551B", -- "h,f32->"
	GET_VEHICLE_ENGINE_HEALTH = "0xBC4DDF7E6F240053", -- "h->f32"
	SET_VEHICLE_ENGINE_HEALTH = "0x74B9AB107423A466", -- "h,f32->"
	IS_VEHICLE_TYRE_BURST = "0x0522993D57192214", -- "h,i32,b->b"
	IS_VEHICLE_ANY_TYRE_BURST = "0xF6EEA69D3C3FC26A", -- "h->b"
	SET_VEHICLE_TYRE_BURST = "0x7EBEF0D1E7E88C8D", -- "h,i32,b,f32->"
	SET_VEHICLE_TYRE_FIXED = "0xE96DF8FD94B93678", -- "h,i32->"
	SET_VEHICLE_FIXED = "0x562E51A9867EED7D", -- "h->"
	GET_CLOSEST_VEHICLE = "0xC9BAE7E4AD0BA2FC", -- "v3,f32,u32,i32->h"
	GET_RANDOM_VEHICLE_IN_SPHERE = "0x9BF5426069120B2A", -- "v3,f32,u64,i32->h"

	-- World, Streaming, Interior & Camera (read-only)
	GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD = "0x9CE61954D5D63565", -- "v3,sbuf,sbuf->b"
	REQUEST_COLLISION_AT_COORD = "0x9D5FCC36F5C8DF0E", -- "v3->"
	NEW_LOAD_SCENE_START_SPHERE = "0x40D0E830AEC0755A", -- "v3,f32,i32->b"
	NEW_LOAD_SCENE_STOP = "0x63C1863CA574FEE6", -- "->" (hex: dup name)
	GET_INTERIOR_FROM_ENTITY = "0xA89B909E4BE89767", -- "h->i32"
	IS_PLAYER_SWITCH_IN_PROGRESS = "0xAD6886E212DF34E0", -- "->b"
	GET_GAMEPLAY_CAM_COORD = "0xF467A691A6ACDFDF", -- "->v3"
	GET_GAMEPLAY_CAM_ROT = "0xA7D6A859FDAD2D4A", -- "i32->v3"
	GET_GAMEPLAY_CAM_RELATIVE_HEADING = "0xFB7667553B540AC9", -- "->f32"
	GET_GAMEPLAY_CAM_RELATIVE_PITCH = "0x57FC07D866552144", -- "->f32"

	-- Controls / Input blocking (menu open guard; call by hex hash in hot loops)
	DISABLE_ALL_CONTROL_ACTIONS = "0xEF835089D65467A5", -- "i32->" (VH unnamed, RVA 0x4BC9550; external name not in VH table)
	DISABLE_CONTROL_ACTION = "0xF863094301664992", -- "i32,u32,b->" (VH verified-high, RVA 0x4BC94F0)
	ENABLE_CONTROL_ACTION = "0xA29B3EAACAEDDFDA", -- "i32,u32,b->" (VH verified-high, RVA 0x4BC9A60)
}

-- GTA VI PAD:: input group indices (RAGE standard: 0 = PLAYER_CONTROL, 2 = FRONTEND_CONTROL)
M.PAD_GROUP_PLAYER = 0
M.PAD_GROUP_FRONTEND = 2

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

-- Pre-allocated fallback list used ONLY if DISABLE_ALL_CONTROL_ACTIONS(0) errors.
-- Excludes all camera look and walking hashes above.
M.MENU_FALLBACK_BLOCKED_CONTROLS = {
	-- Gameplay hashes from live vi_emotes.luau (build 1.0.2.1)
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
	0x4CF871D0, -- INPUT_PHONE
	0x0F39B3D4, -- INPUT_SELECT_RADAR_MODE
	0xB73BCA77, -- INPUT_CONTEXT
	0xF19BE385, -- INPUT_CONTEXT_SECONDARY
	0xF6BB7378, -- interact (vi_emotes)
	0xDB096B85, -- INPUT_DUCK / LS (vi_emotes)
	0x7F8D09B8, -- RS (vi_emotes)
	-- Additional RDR2 JOAAT hashes (sprint, pause/cancel, vehicle exit/throttle/brake)
	0x8FFC75D6, -- INPUT_SPRINT
	0xD82E0BD2, -- INPUT_FRONTEND_PAUSE
	0x4A903C11, -- INPUT_FRONTEND_PAUSE_ALTERNATE
	0x308588E6, -- INPUT_GAME_MENU_CANCEL (B/Circle)
	0xFEFAB9B4, -- INPUT_VEH_EXIT
	0x5B9FD4E2, -- INPUT_VEH_ACCELERATE
	0x6E1F639B, -- INPUT_VEH_BRAKE
}

-- Minimal frontend fallback used ONLY if DISABLE_ALL_CONTROL_ACTIONS(2) errors.
M.MENU_FALLBACK_FRONTEND_BLOCKED = {
	0xD82E0BD2, -- INPUT_FRONTEND_PAUSE
	0x4A903C11, -- INPUT_FRONTEND_PAUSE_ALTERNATE
	0x308588E6, -- INPUT_GAME_MENU_CANCEL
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
	use_world_stream = true,
	probe_done = false,
	probe_build = 0,
}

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
	return pcall(vise.native.call, hash, sig, ...)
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
		or k == "use_world_stream"
		or k == "probe_done"
	then
		return type(v) == "boolean"
	end
	return false
end

local function apply_calibration(src: any): (number, number)
	if type(src) ~= "table" then
		return 0, 0
	end
	local dst = M.cal
	local applied = 0
	local rejected = 0
	for k, _ in dst do
		if k ~= "focus_audio_mode" then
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
	if src.focus_audio_mode ~= nil then
		if validate_cal_field("focus_audio_mode", src.focus_audio_mode) then
			dst.focus_audio_mode = src.focus_audio_mode
			applied += 1
		else
			rejected += 1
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

local MENU_ALLOWED_CONTROLS = M.MENU_ALLOWED_CONTROLS
local MENU_FALLBACK_BLOCKED_CONTROLS = M.MENU_FALLBACK_BLOCKED_CONTROLS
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

-- Per-frame control guard while Settings menu is open (zero heap allocations).
-- Disables all player & frontend controls (0 & 2), then re-enables ONLY camera look & walking on group 0.
-- Safe to stop calling on close/panic/error/unload because RAGE resets control overrides each frame.
function M.block_game_controls_except_look_move(): boolean
	if not is_available() then
		return false
	end
	local ok_p = safe_call(H.DISABLE_ALL_CONTROL_ACTIONS, "i32->", PAD_GROUP_PLAYER)
	if not ok_p then
		local any_fb = false
		for i = 1, #MENU_FALLBACK_BLOCKED_CONTROLS do
			if safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_PLAYER, MENU_FALLBACK_BLOCKED_CONTROLS[i], false) then
				any_fb = true
			end
		end
		ok_p = any_fb
	end
	local ok_f = safe_call(H.DISABLE_ALL_CONTROL_ACTIONS, "i32->", PAD_GROUP_FRONTEND)
	if not ok_f then
		for i = 1, #MENU_FALLBACK_FRONTEND_BLOCKED do
			safe_call(H.DISABLE_CONTROL_ACTION, "i32,u32,b->", PAD_GROUP_FRONTEND, MENU_FALLBACK_FRONTEND_BLOCKED[i], false)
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

return M
