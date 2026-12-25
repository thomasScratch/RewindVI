--!nonstrict
-- rewindvi_rewind.luau: Format C-v2 BeamNG-style dual-mode rewind (player | world).
-- Zero per-tick heap allocations; zero faulting sphere natives (uses vise.world / C bridge
-- worldGetAll feed); guarded f32/i32 vehicle engine/petrol health reads + valid_mask so
-- failed reads NEVER corrupt engines to 0.0; detached part fly-back + alpha hide at t_detach;
-- kinematic velocity + steering + door hinge + ped IK/move-rate rewind animation (no levitation);
-- omega_fd strictly from RAW unquantized quats BEFORE s3 packing; exit restores +v/+w.

local M = {}

local MAX_WORLD = 32
local MAX_MUTATED = MAX_WORLD + 1
local MAX_TYRE_IDX = 7
local MAX_DOOR_IDX = 7
local MAX_DOOR_ANGLE_IDX = 5
local MAX_WIN_IDX = 7
local WORLD_SCAN_INTERVAL = 10
local DETACHED_OBJ_RADIUS = 45.0
local DEFAULT_SCAN_RADIUS = 85.0
local STEER_MAX_RAD = 2.0
local GAIT_MAX_MS = 20.0
local PLAYBACK_FWD_CLAMP = 60.0
local HP_MIN_VALID = -4000.0
local HP_MAX_VALID = 10000.0
local DENORMAL_EPS = 1e-6

local ENT_KIND_VEH = 0
local ENT_KIND_PED = 1
local ENT_KIND_OBJ = 2

local HDR_FROZEN_BOUND, HDR_BM_JUMP, HDR_DISCONT = 0x01, 0x02, 0x04
local ST_EXISTS, ST_IN_VEH, ST_RAGDOLL, ST_DISCONT, ST_VEL_OK, ST_QUAT_OK = 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020
local ST_KIND_SHIFT = 6
local ST_DETACHED_PART = 0x0100
local ST_ENGINE_ON = 0x0200
local ST_GROUNDED_HINT = 0x0400
local ST_HIDDEN_REATTACHED = 0x0800
local ST_NIBBLE_SHIFT = 12

local SELF_EXT_STEER_OK = 0x0001
local SELF_EXT_GAIT_OK = 0x0004
local SELF_EXT_WALK = 0x0008
local SELF_EXT_RUN = 0x0010
local SELF_EXT_ON_WHEELS = 0x0040
local SELF_EXT_ENGINE_ON = 0x0080

local MODE_IN_VEH = 0x0001
local MODE_RAGDOLL = 0x0002
local MODE_WRECKED = 0x0004
local MODE_DEAD = 0x0008
local MODE_ENGINE_ON = 0x0010
local MODE_BUMPERS_BROKEN = 0x0020
local MODE_HEAD_L_DMG = 0x0040
local MODE_HEAD_R_DMG = 0x0080
local MODE_DEFORMED = 0x0100
local MODE_BROKEN_DOORS = 0x0200
local MODE_BROKEN_WINDOWS = 0x0400

local VALID_BODY = 0x01
local VALID_ENG = 0x02
local VALID_PETROL = 0x04
local VALID_ENT_HP = 0x08
local VALID_TYRES = 0x10
local VALID_DOORS = 0x20
local VALID_WINDOWS = 0x40
local VALID_EXT = 0x80

-- Verified GTA VI (build 1794606036) fallback hex hashes for natives not yet wired in rewindvi_natives.luau.
-- Cross-checked against docs/natives/index.json; ZERO poisoned aliases; ZERO faulting sphere/ground natives.
local HX = {
	GET_IS_VEHICLE_ENGINE_RUNNING = "0xD33613CFE552CF8A", -- "h->b"
	SET_VEHICLE_ENGINE_ON = "0x3465D18749B305EB", -- "h,b,b,b->"
	GET_VEHICLE_PETROL_TANK_HEALTH = "0x92AF6741E1A564CA", -- "h->f32" (DB says returns INT -> auto-guarded!)
	SET_VEHICLE_PETROL_TANK_HEALTH = "0x1C4136B3954D6E71", -- "h,f32->"
	GET_VEHICLE_DIRT_LEVEL = "0x08DEC77710F86AAA", -- "h->f32"
	SET_VEHICLE_DIRT_LEVEL = "0x116EA2F58A73CB9F", -- "h,f32->"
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
	SET_ENTITY_ALPHA = "0xE2618458F20896D4", -- "h,i32,b->"
	RESET_ENTITY_ALPHA = "0xB88626548BB4610B", -- "h->"
	SET_ENTITY_HAS_GRAVITY = "0x5EF7C058F31248D7", -- "h,b->"
	FORCE_PED_AI_AND_ANIMATION_UPDATE = "0xEDB7D5E5DDF7BC7F", -- "h,b,b->"
	FORCE_INSTANT_LEG_IK_SETUP = "0x0592F83B12C38952", -- "h->"
	SET_FORCE_FOOTSTEP_UPDATE = "0x8132D53686975CF3", -- "h,i32->"
	SET_PED_MOVE_RATE_OVERRIDE = "0x5AF5C62EF7A407F0", -- "h,f32->"
	CLEAR_PED_MOVE_RATE_OVERRIDE = "0xA61F8F084BE6748A", -- "h->"
	IS_PED_WALKING = "0xD464F8E521B3E7B4", -- "h->b"
	IS_PED_RUNNING = "0xE890D75D3AD79003", -- "h->b"
	GET_PED_DESIRED_MOVE_BLEND_RATIO = "0x357AEC127AE82B59", -- "h->f32"
}

local band, bor, bnot, lshift, rshift = bit32.band, bit32.bor, bit32.bnot, bit32.lshift, bit32.rshift
local m_abs, m_clamp, m_floor, m_round, m_sqrt = math.abs, math.clamp, math.floor, math.round, math.sqrt
local b_create, b_writeu8, b_tostring = buffer.create, buffer.writeu8, buffer.tostring
local s_byte = string.byte

-- Pre-allocated zero-alloc hex nibble lookup table (0..255 -> 0..15 or -1).
local HEX_LUT = table.create(256, -1)
for c = 48, 57 do HEX_LUT[c + 1] = c - 48 end -- '0'..'9'
for c = 65, 70 do HEX_LUT[c + 1] = c - 55 end -- 'A'..'F'
for c = 97, 102 do HEX_LUT[c + 1] = c - 87 end -- 'a'..'f'

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function normalize_rewind_mode(cfg: any): string
	if type(cfg) == "table" then
		if cfg.rewind_mode == "player" or cfg.rewind_mode == "world" then
			return cfg.rewind_mode
		end
		if cfg.world_stream_enabled == false then
			return "player"
		end
	end
	return "world"
end

local function normalize_anim_mode(cfg: any): string
	if type(cfg) == "table" and cfg.rewind_anim_mode == "frozen" then
		return "frozen"
	end
	return "kinematic_vel"
end

local function pack_steer_i16(rad: number): number
	if not is_finite(rad) then return 0 end
	return m_clamp(m_round((m_clamp(rad, -STEER_MAX_RAD, STEER_MAX_RAD) / STEER_MAX_RAD) * 32767.0), -32767, 32767)
end

local function unpack_steer_i16(q: number): number
	if not is_finite(q) then return 0.0 end
	return (q / 32767.0) * STEER_MAX_RAD
end

local function pack_gait_i16(v: number): number
	if not is_finite(v) then return 0 end
	return m_clamp(m_round((m_clamp(v, -GAIT_MAX_MS, GAIT_MAX_MS) / GAIT_MAX_MS) * 32767.0), -32767, 32767)
end

local function pack_steer_nibble(rad: number): number
	if not is_finite(rad) then return 8 end
	return m_clamp(m_round(rad / STEER_MAX_RAD * 7.0) + 8, 1, 15)
end

local function unpack_steer_nibble(n: number): number
	if n <= 0 then return 0.0 end
	return ((n - 8) / 7.0) * STEER_MAX_RAD
end

local function make_ent()
	return {
		t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0,
		px = 0.0, py = 0.0, pz = 0.0, quat_s3 = 0,
		vx = 0, vy = 0, vz = 0, wx = 0, wy = 0, wz = 0,
		slot_tag = 0, slot_id = 0, slot_gen = 0, state_flags = 0, ent_kind = ENT_KIND_VEH,
		steer_i16 = 0, wheel_phase_u16 = 0, gait_i16 = 0, self_ext_flags = 0,
	}
end

local function make_sparse()
	return {
		t_stamp = 0, segment_id = 0, slot_id = 0, ev_flags = 0, slot_gen = 0, ent_kind = ENT_KIND_VEH,
		mode_flags = 0, body_hp = 0.0, engine_hp = 0.0, petrol_hp = 0.0, ent_hp = 0, tyre_mask = 0,
		model_u32 = 0, clock_date_packed = 0, clock_h = 0, clock_m = 0, clock_s = 0,
		clock_day = 1, clock_mon = 0, clock_yr = 2026,
		valid_mask = 0, door_broken_mask = 0, door_damaged_mask = 0, window_broken_mask = 0,
		broken_off_count = 0, dirt_u8 = 0,
		door_angle_0 = 0, door_angle_1 = 0, door_angle_2 = 0, door_angle_3 = 0, door_angle_4 = 0, door_angle_5 = 0,
	}
end

local function make_ext()
	return {
		ent_kind = ENT_KIND_VEH, petrol_hp = 0.0, valid_mask = 0,
		door_broken_mask = 0, door_damaged_mask = 0, window_broken_mask = 0,
		broken_off_count = 0, dirt_u8 = 0,
		door_angle_0 = 0, door_angle_1 = 0, door_angle_2 = 0, door_angle_3 = 0, door_angle_4 = 0, door_angle_5 = 0,
	}
end

local function make_apply_cache()
	return {
		last_sp_t = -1, last_sp_seg = -1,
		last_tyre = -1, last_door_broken = -1, last_door_damaged = -1,
		last_win_broken = -1, last_broken_off = -1, last_bumpers_broken = false,
		last_eng_on = -1, last_dirt_u8 = -1,
		last_da_valid = false,
		da0 = 0, da1 = 0, da2 = 0, da3 = 0, da4 = 0, da5 = 0,
	}
end

local function reset_apply_cache(c: any)
	c.last_sp_t, c.last_sp_seg = -1, -1
	c.last_tyre, c.last_door_broken, c.last_door_damaged = -1, -1, -1
	c.last_win_broken, c.last_broken_off, c.last_bumpers_broken = -1, -1, false
	c.last_eng_on, c.last_dirt_u8 = -1, -1
	c.last_da_valid = false
	c.da0, c.da1, c.da2, c.da3, c.da4, c.da5 = 0, 0, 0, 0, 0, 0
end

local function get_door_angle_field(sp: any, d: number): number
	if d == 0 then return sp.door_angle_0
	elseif d == 1 then return sp.door_angle_1
	elseif d == 2 then return sp.door_angle_2
	elseif d == 3 then return sp.door_angle_3
	elseif d == 4 then return sp.door_angle_4
	elseif d == 5 then return sp.door_angle_5 end
	return 0
end

local function set_door_angle_field(ext: any, d: number, v: number)
	if d == 0 then ext.door_angle_0 = v
	elseif d == 1 then ext.door_angle_1 = v
	elseif d == 2 then ext.door_angle_2 = v
	elseif d == 3 then ext.door_angle_3 = v
	elseif d == 4 then ext.door_angle_4 = v
	elseif d == 5 then ext.door_angle_5 = v end
end

local function get_cached_da(c: any, d: number): number
	if d == 0 then return c.da0
	elseif d == 1 then return c.da1
	elseif d == 2 then return c.da2
	elseif d == 3 then return c.da3
	elseif d == 4 then return c.da4
	elseif d == 5 then return c.da5 end
	return 0
end

local function set_cached_da(c: any, d: number, v: number)
	if d == 0 then c.da0 = v
	elseif d == 1 then c.da1 = v
	elseif d == 2 then c.da2 = v
	elseif d == 3 then c.da3 = v
	elseif d == 4 then c.da4 = v
	elseif d == 5 then c.da5 = v end
end

function M.new(deps: any)
	local natives, math3d, clock, rb = deps.natives, deps.math3d, deps.clock, deps.ringbuf
	assert(type(clock) == "table" and type(clock.u32_diff) == "function" and type(clock.u32_sub_scaled) == "function",
		"rewindvi_rewind.new: deps.clock must be rewindvi_clock module (not instance)")
	local cfg = deps.cfg or {}
	local on_world_scan = deps.on_world_scan
	local log_fn = deps.log
	local H, cal = natives.H, natives.cal
	local speeds = cfg.rewind_speeds or { 0.5, 1.0, 2.0, 4.0 }
	local speed_idx = m_clamp(cfg.rewind_speed_idx or 2, 1, #speeds)

	local function resolve_hash(key: string): string
		return H[key] or HX[key]
	end

	local H_ENG_RUN = resolve_hash("GET_IS_VEHICLE_ENGINE_RUNNING")
	local H_SET_ENG_ON = resolve_hash("SET_VEHICLE_ENGINE_ON")
	local H_GET_PETROL = resolve_hash("GET_VEHICLE_PETROL_TANK_HEALTH")
	local H_SET_PETROL = resolve_hash("SET_VEHICLE_PETROL_TANK_HEALTH")
	local H_GET_DIRT = resolve_hash("GET_VEHICLE_DIRT_LEVEL")
	local H_SET_DIRT = resolve_hash("SET_VEHICLE_DIRT_LEVEL")
	local H_NUM_DOORS = resolve_hash("GET_NUMBER_OF_VEHICLE_DOORS")
	local H_DOOR_BROKEN = resolve_hash("IS_VEHICLE_DOOR_BROKEN")
	local H_DOOR_DMG = resolve_hash("IS_VEHICLE_DOOR_DAMAGED")
	local H_DOOR_ANG = resolve_hash("GET_VEHICLE_DOOR_ANGLE_RATIO")
	local H_SET_DOOR_BRK = resolve_hash("SET_VEHICLE_DOOR_BROKEN")
	local H_SET_DOOR_SHUT = resolve_hash("SET_VEHICLE_DOOR_SHUT")
	local H_SET_DOOR_CTRL = resolve_hash("SET_VEHICLE_DOOR_CONTROL")
	local H_ALL_WIN_OK = resolve_hash("ARE_ALL_VEHICLE_WINDOWS_INTACT")
	local H_WIN_INTACT = resolve_hash("IS_VEHICLE_WINDOW_INTACT")
	local H_SMASH_WIN = resolve_hash("SMASH_VEHICLE_WINDOW")
	local H_ALL_BMP_OK = resolve_hash("ARE_ALL_VEHICLE_BUMPERS_INTACT")
	local H_HL_L_DMG = resolve_hash("GET_IS_LEFT_VEHICLE_HEADLIGHT_DAMAGED")
	local H_HL_R_DMG = resolve_hash("GET_IS_RIGHT_VEHICLE_HEADLIGHT_DAMAGED")
	local H_BROKEN_OFF = resolve_hash("GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS")
	local H_DEFORM = resolve_hash("GET_VEHICLE_PERMANENT_DEFORMATION")
	local H_WHEEL_DEST = resolve_hash("IS_VEHICLE_WHEEL_DESTROYED")
	local H_GET_STEER = resolve_hash("GET_VEHICLE_STEERING_ANGLE")
	local H_SET_STEER = resolve_hash("SET_VEHICLE_STEER_BIAS")
	local H_ON_WHEELS = resolve_hash("IS_VEHICLE_ON_ALL_WHEELS")
	local H_SET_ALPHA = resolve_hash("SET_ENTITY_ALPHA")
	local H_RESET_ALPHA = resolve_hash("RESET_ENTITY_ALPHA")
	local H_SET_ENT_GRAV = resolve_hash("SET_ENTITY_HAS_GRAVITY")
	local H_FORCE_PED_ANIM = resolve_hash("FORCE_PED_AI_AND_ANIMATION_UPDATE")
	local H_FORCE_LEG_IK = resolve_hash("FORCE_INSTANT_LEG_IK_SETUP")
	local H_FORCE_FOOTSTEP = resolve_hash("SET_FORCE_FOOTSTEP_UPDATE")
	local H_SET_MOVE_RATE = resolve_hash("SET_PED_MOVE_RATE_OVERRIDE")
	local H_CLR_MOVE_RATE = resolve_hash("CLEAR_PED_MOVE_RATE_OVERRIDE")
	local H_IS_WALK = resolve_hash("IS_PED_WALKING")
	local H_IS_RUN = resolve_hash("IS_PED_RUNNING")
	local H_GET_MBR = resolve_hash("GET_PED_DESIRED_MOVE_BLEND_RATIO")

	local self = {
		active = false, t_cursor = 0, speed_idx = speed_idx,
		mode = normalize_rewind_mode(cfg),
		anim_mode = normalize_anim_mode(cfg),
		self_mover = nil, self_is_veh = false, self_model_u32 = 0,
		last_player_veh = nil, world_scan_tick = 0,
		world_scan_seq = 0, world_last_recv_seq = 0,
		world_clamped_oldest = false, last_used_lerp = false, last_is_discont = false,
		last_self_clk_t = -1, last_self_clk_seg = -1,
		self_wheel_phase = 0,
		world_no_source_logged = false,
		last_world_has_damaged_veh = false,
		last_self_has_damage = false,
	}

	local prev_self_valid, prev_self_t, prev_self_seg = false, 0, -1
	local prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw = 0.0, 0.0, 0.0, 1.0
	local last_record_t = 0
	local last_record_px, last_record_py, last_record_pz = 0.0, 0.0, 0.0

	-- Zero-alloc scratch buffer for decoding 32-char LE hex handles.
	local hex_buf = b_create(16)

	local function decode_handle_zero_alloc(raw: any): string?
		if type(raw) ~= "string" then return nil end
		local len = #raw
		if len == 16 then
			for i = 1, 16 do
				if s_byte(raw, i) ~= 0 then return raw end
			end
			return nil
		end
		if len ~= 32 then return nil end
		local nonzero = false
		for i = 1, 16 do
			local hi = HEX_LUT[s_byte(raw, i * 2 - 1) + 1]
			local lo = HEX_LUT[s_byte(raw, i * 2) + 1]
			if hi < 0 or lo < 0 then return nil end
			local v = lshift(hi, 4) + lo
			if v ~= 0 then nonzero = true end
			b_writeu8(hex_buf, i - 1, v)
		end
		if not nonzero then return nil end
		return b_tostring(hex_buf)
	end

	local prev_world = table.create(MAX_WORLD)
	local active_mutated = table.create(MAX_MUTATED)
	local world_exit_vel = table.create(MAX_WORLD)
	local world_e0, world_e1 = table.create(MAX_WORLD), table.create(MAX_WORLD)
	local slot_to_e0, slot_to_e1 = table.create(MAX_WORLD), table.create(MAX_WORLD)
	local w_cache = table.create(MAX_WORLD)
	local ws_valid, ws_model, ws_kind = table.create(MAX_WORLD), table.create(MAX_WORLD), table.create(MAX_WORLD)
	local self_cache = make_apply_cache()
	for i = 1, MAX_WORLD do
		prev_world[i] = { valid = false, t_stamp = 0, seg_id = -1, gen = -1, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0 }
		world_exit_vel[i] = { valid = false, handle = nil, model_u32 = 0, gen = 0, ent_kind = ENT_KIND_VEH, vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0 }
		world_e0[i], world_e1[i] = make_ent(), make_ent()
		slot_to_e0[i], slot_to_e1[i] = 0, 0
		w_cache[i] = make_apply_cache()
		ws_valid[i], ws_model[i], ws_kind[i] = false, 0, ENT_KIND_VEH
	end
	for i = 1, MAX_MUTATED do
		active_mutated[i] = {
			active = false, handle = nil, model_u32 = 0, ent_kind = ENT_KIND_VEH,
			col_off = false, grav_off = false, grav_ent_off = false,
			frozen = false, steer_set = false, move_rate_set = false, alpha_off = false,
		}
	end
	self.active_mutated = active_mutated

	local s0, s1 = make_ent(), make_ent()
	local wh0 = { t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0, reserved = 0 }
	local wh1 = { t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0, reserved = 0 }
	local self_sp, self_clk, world_sp = make_sparse(), make_sparse(), make_sparse()
	local sp_ext, w_sp_ext = make_ext(), make_ext()
	local brk_s, brk_w = {}, {}
	local out_state = {
		mover = nil, is_veh = false, model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0, heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0, clock_day = 1, clock_mon = 0, clock_yr = 2026,
		is_discont = false, used_lerp = false,
	}
	local anchor_zero_vel_state = {
		mover = nil, is_veh = false, model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0, heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0, clock_day = 1, clock_mon = 0, clock_yr = 2026,
		is_discont = false, used_lerp = false,
	}
	self.out_state = out_state

	local function get_tps(override: number?): number
		if override and override > 0 then return override end
		if clock.ticks_per_sec and clock.ticks_per_sec > 0 then return clock.ticks_per_sec end
		return (cal.clock_unit == "us") and 1000000 or 1000
	end

	local function reset_prev_quats()
		prev_self_valid, prev_self_seg = false, -1
		for i = 1, MAX_WORLD do prev_world[i].valid, prev_world[i].seg_id = false, -1 end
	end

	local function reset_sparse_caches()
		self.last_self_clk_t, self.last_self_clk_seg = -1, -1
		reset_apply_cache(self_cache)
		for i = 1, MAX_WORLD do reset_apply_cache(w_cache[i]) end
	end

	-- Fail-closed model identity check (#12): returns false if expected_model ~= 0 and get_model fails or mismatches.
	local function model_matches(h: any, expected_model: number): boolean
		if expected_model == 0 then return true end
		local ok_m, cur_m = natives.get_model(h)
		return ok_m and cur_m == expected_model
	end

	local function resolve_mode_effective(): string
		if cfg.rewind_mode == "player" or cfg.rewind_mode == "world" then
			self.mode = cfg.rewind_mode
		elseif cfg.world_stream_enabled == false then
			self.mode = "player"
		end
		return self.mode
	end

	local function resolve_anim_effective(): string
		if cfg.rewind_anim_mode == "frozen" or cfg.rewind_anim_mode == "kinematic_vel" then
			self.anim_mode = cfg.rewind_anim_mode
		end
		return self.anim_mode
	end

	local function resolve_max_world(): number
		if resolve_mode_effective() ~= "world" then return 0 end
		if cfg.world_stream_enabled == false or cal.use_world_stream == false then return 0 end
		local raw = (cfg.world_max_entities ~= nil and is_finite(cfg.world_max_entities)) and m_floor(cfg.world_max_entities) or MAX_WORLD
		if raw <= 0 then return 0 end
		return (raw > MAX_WORLD) and MAX_WORLD or raw
	end

	-- Direct-arg guarded restore (zero closure allocation).
	local function safe_restore_handle(
		h: any, model_u32: number, allow_unknown_model: boolean,
		do_col: boolean, do_veh_grav: boolean, do_ent_grav: boolean,
		do_unfreeze: boolean, do_steer: boolean, do_move_rate: boolean, do_alpha: boolean
	)
		if h == nil or not natives.valid_entity(h) then return end
		if (not allow_unknown_model) and (not model_matches(h, model_u32)) then return end
		if do_alpha then natives.safe_call(H_RESET_ALPHA, "h->", h) end
		if do_steer then natives.safe_call(H_SET_STEER, "h,f32->", h, 0.0) end
		if do_move_rate then natives.safe_call(H_CLR_MOVE_RATE, "h->", h) end
		if do_col then pcall(natives.set_collision, h, true, true) end
		if do_veh_grav then pcall(natives.set_vehicle_gravity, h, true) end
		if do_ent_grav then natives.safe_call(H_SET_ENT_GRAV, "h,b->", h, true) end
		if do_unfreeze then pcall(natives.freeze, h, false) end
	end

	local function restore_mut(m: any, skip_unfreeze: boolean?)
		if m.active and m.handle ~= nil then
			local do_unfreeze = m.frozen and (skip_unfreeze ~= true)
			safe_restore_handle(
				m.handle, m.model_u32, false,
				m.col_off, m.grav_off and m.ent_kind == ENT_KIND_VEH, m.grav_ent_off,
				do_unfreeze, m.steer_set, m.move_rate_set, m.alpha_off
			)
		end
		m.active, m.handle, m.model_u32, m.ent_kind = false, nil, 0, ENT_KIND_VEH
		m.col_off, m.grav_off, m.grav_ent_off = false, false, false
		m.frozen, m.steer_set, m.move_rate_set, m.alpha_off = false, false, false, false
	end

	local function restore_all_mut(skip_self_unfreeze: boolean?)
		restore_mut(active_mutated[1], skip_self_unfreeze)
		for i = 2, MAX_MUTATED do restore_mut(active_mutated[i], false) end
	end

	local function ensure_mut(idx: number, h: any, model_u32: number, ent_kind: number, want_frozen: boolean, want_ent_grav_off: boolean, want_alpha_off: boolean)
		local m = active_mutated[idx]
		if m.active and m.handle ~= h then restore_mut(m, false) end
		m.active, m.handle, m.model_u32, m.ent_kind = true, h, model_u32, ent_kind
		if not m.col_off then natives.set_collision(h, false, true); m.col_off = true end
		if ent_kind == ENT_KIND_VEH then
			if not m.grav_off then natives.set_vehicle_gravity(h, false); m.grav_off = true end
		elseif want_ent_grav_off ~= m.grav_ent_off then
			natives.safe_call(H_SET_ENT_GRAV, "h,b->", h, not want_ent_grav_off)
			m.grav_ent_off = want_ent_grav_off
		end
		if want_frozen ~= m.frozen then natives.freeze(h, want_frozen); m.frozen = want_frozen end
		if want_alpha_off and not m.alpha_off then
			natives.safe_call(H_SET_ALPHA, "h,i32,b->", h, 0, false)
			m.alpha_off = true
		elseif (not want_alpha_off) and m.alpha_off then
			natives.safe_call(H_RESET_ALPHA, "h->", h)
			m.alpha_off = false
		end
	end

	-- Guarded health reader with IEEE denormal auto-detect for GET_VEHICLE_ENGINE_HEALTH & PETROL_TANK_HEALTH
	-- (build 1794606036 DB flags both as "returns INT": reading int 1000 as f32 yields 1.4e-42 ~= 0.0!).
	local function read_health_guarded(hash: string, veh: any, cal_key: string?): (boolean, number)
		local mode = (cal_key ~= nil) and cal[cal_key] or false
		if mode == true then
			local ok_i, vi = natives.safe_call(hash, "h->i32", veh)
			if not ok_i or not is_finite(vi) then return false, 0.0 end
			if m_abs(vi) > 100000 then
				-- Raw float bit pattern (e.g. 0x447A0000 for 1000.0): switch permanently to f32.
				if cal_key ~= nil then cal[cal_key] = false end
				local ok_f, vf = natives.safe_call(hash, "h->f32", veh)
				if not ok_f or not is_finite(vf) or vf < HP_MIN_VALID or vf > HP_MAX_VALID then return false, 0.0 end
				if vf ~= 0.0 and m_abs(vf) < DENORMAL_EPS then return false, 0.0 end
				return true, vf
			end
			if vi < HP_MIN_VALID or vi > HP_MAX_VALID then return false, 0.0 end
			return true, vi
		end
		local ok_f, vf = natives.safe_call(hash, "h->f32", veh)
		if not ok_f or not is_finite(vf) then return false, 0.0 end
		if vf ~= 0.0 and m_abs(vf) < DENORMAL_EPS then
			if cal_key ~= nil then
				local ok_i, vi = natives.safe_call(hash, "h->i32", veh)
				if ok_i and is_finite(vi) and vi >= HP_MIN_VALID and vi <= HP_MAX_VALID then
					cal[cal_key] = true
					return true, vi
				end
			end
			return false, 0.0
		end
		if vf < HP_MIN_VALID or vf > HP_MAX_VALID then return false, 0.0 end
		return true, vf
	end

	local function read_tyre_mask(veh: any): (boolean, number)
		local mask = 0
		local any_ok = false
		local ok_any, any_burst = natives.safe_call(H.IS_VEHICLE_ANY_TYRE_BURST, "h->b", veh)
		if ok_any and any_burst == false then
			any_ok = true
		else
			for w = 0, MAX_TYRE_IDX do
				local ok_t, burst = natives.safe_call(H.IS_VEHICLE_TYRE_BURST, "h,i32,b->b", veh, w, false)
				if ok_t then
					any_ok = true
					if burst == true then mask = bor(mask, lshift(1, w)) end
				end
			end
		end
		for w = 0, MAX_TYRE_IDX do
			local ok_d, dest = natives.safe_call(H_WHEEL_DEST, "h,u64->b", veh, w)
			if ok_d then
				any_ok = true
				if dest == true then mask = bor(mask, lshift(1, w + 8)) end
			end
		end
		return any_ok, mask
	end

	local function read_veh_vitals_into(veh: any, ext: any): (number, number, number, boolean, number, number)
		local vmask = 0
		local extra_mode = 0
		local bh_ok, bh = read_health_guarded(H.GET_VEHICLE_BODY_HEALTH, veh, nil)
		if bh_ok then vmask = bor(vmask, VALID_BODY) else bh = 0.0 end

		local eh_ok, eh = read_health_guarded(H.GET_VEHICLE_ENGINE_HEALTH, veh, "eng_hp_is_int")
		if eh_ok then vmask = bor(vmask, VALID_ENG) else eh = 0.0 end

		local ph_ok, ph = read_health_guarded(H_GET_PETROL, veh, "petrol_hp_is_int")
		if ph_ok then vmask = bor(vmask, VALID_PETROL) else ph = 0.0 end

		local t_ok, tmask = read_tyre_mask(veh)
		if t_ok then vmask = bor(vmask, VALID_TYRES) else tmask = 0 end

		local ok_er, eng_on = natives.safe_call(H_ENG_RUN, "h->b", veh)
		if ok_er and eng_on == true then extra_mode = bor(extra_mode, MODE_ENGINE_ON) end

		local ok_bmp, bmp_intact = natives.safe_call(H_ALL_BMP_OK, "h->b", veh)
		if ok_bmp and bmp_intact == false then extra_mode = bor(extra_mode, MODE_BUMPERS_BROKEN) end

		local ok_hll, hll_dmg = natives.safe_call(H_HL_L_DMG, "h->b", veh)
		if ok_hll and hll_dmg == true then extra_mode = bor(extra_mode, MODE_HEAD_L_DMG) end
		local ok_hlr, hlr_dmg = natives.safe_call(H_HL_R_DMG, "h->b", veh)
		if ok_hlr and hlr_dmg == true then extra_mode = bor(extra_mode, MODE_HEAD_R_DMG) end

		local door_broken, door_dmg = 0, 0
		local doors_ok = false
		local ok_nd, ndoors = natives.safe_call(H_NUM_DOORS, "h->i32", veh)
		local door_limit = (ok_nd and is_finite(ndoors) and ndoors > 0) and math.max(MAX_DOOR_ANGLE_IDX, math.min(MAX_DOOR_IDX, m_floor(ndoors) - 1)) or MAX_DOOR_ANGLE_IDX
		for d = 0, MAX_DOOR_ANGLE_IDX do set_door_angle_field(ext, d, 0) end
		for d = 0, door_limit do
			local ok_db, db = natives.safe_call(H_DOOR_BROKEN, "h,i32->b", veh, d)
			if ok_db then
				doors_ok = true
				if db == true then door_broken = bor(door_broken, lshift(1, d)) end
			end
			local ok_dd, dd = natives.safe_call(H_DOOR_DMG, "h,i32->b", veh, d)
			if ok_dd then
				doors_ok = true
				if dd == true then door_dmg = bor(door_dmg, lshift(1, d)) end
			end
			if d <= MAX_DOOR_ANGLE_IDX then
				local ok_da, da = natives.safe_call(H_DOOR_ANG, "h,i32->f32", veh, d)
				if ok_da and is_finite(da) then
					doors_ok = true
					set_door_angle_field(ext, d, m_clamp(m_round(da * 255.0), 0, 255))
				end
			end
		end
		if doors_ok then vmask = bor(vmask, VALID_DOORS) end
		if door_broken ~= 0 then extra_mode = bor(extra_mode, MODE_BROKEN_DOORS) end

		local win_broken = 0
		local win_ok = false
		local ok_aw, all_win = natives.safe_call(H_ALL_WIN_OK, "h->b", veh)
		if ok_aw and all_win == true then
			win_ok = true
		else
			for wi = 0, MAX_WIN_IDX do
				local ok_wi, intact = natives.safe_call(H_WIN_INTACT, "h,i32->b", veh, wi)
				if ok_wi then
					win_ok = true
					if intact == false then win_broken = bor(win_broken, lshift(1, wi)) end
				end
			end
		end
		if win_ok then vmask = bor(vmask, VALID_WINDOWS) end
		if win_broken ~= 0 then extra_mode = bor(extra_mode, MODE_BROKEN_WINDOWS) end

		local broken_off, dirt_u8 = 0, 0
		local ext_ok = false
		local ok_bo, bo = natives.safe_call(H_BROKEN_OFF, "h->i32", veh)
		if ok_bo and is_finite(bo) and bo >= 0 then
			ext_ok = true
			broken_off = m_clamp(m_floor(bo), 0, 255)
		end
		local ok_df, df = natives.safe_call(H_DEFORM, "h->f32", veh)
		if ok_df and is_finite(df) and df > 0.01 then
			ext_ok = true
			extra_mode = bor(extra_mode, MODE_DEFORMED)
		end
		local ok_dt, dirt = natives.safe_call(H_GET_DIRT, "h->f32", veh)
		if ok_dt and is_finite(dirt) then
			ext_ok = true
			dirt_u8 = m_clamp(m_round((dirt / 15.0) * 255.0), 0, 255)
		end
		if ext_ok then vmask = bor(vmask, VALID_EXT) end

		ext.ent_kind = ENT_KIND_VEH
		ext.petrol_hp = ph
		ext.valid_mask = vmask
		ext.door_broken_mask = door_broken
		ext.door_damaged_mask = door_dmg
		ext.window_broken_mask = win_broken
		ext.broken_off_count = broken_off
		ext.dirt_u8 = dirt_u8

		local dead = natives.is_dead(veh)
		local wrecked = dead or (eh_ok and eh <= 0.0) or (bh_ok and bh <= 0.0)
		if wrecked then extra_mode = bor(extra_mode, MODE_WRECKED) end
		if dead then extra_mode = bor(extra_mode, MODE_DEAD) end
		return bh, eh, tmask, dead, extra_mode, vmask
	end

	local function apply_tyre_mask(veh: any, mask: number, cache: any)
		local prev = cache.last_tyre
		if mask == prev then return end
		for w = 0, MAX_TYRE_IDX do
			local bit = lshift(1, w)
			local want = band(mask, bit) ~= 0
			if prev < 0 or ((band(prev, bit) ~= 0) ~= want) then
				local ok_t, cur = natives.safe_call(H.IS_VEHICLE_TYRE_BURST, "h,i32,b->b", veh, w, false)
				if ok_t then
					if want and not cur then
						natives.safe_call(H.SET_VEHICLE_TYRE_BURST, "h,i32,b,f32->", veh, w, false, 1000.0)
					elseif (not want) and cur then
						natives.safe_call(H.SET_VEHICLE_TYRE_FIXED, "h,i32->", veh, w)
					end
				end
			end
		end
		cache.last_tyre = mask
	end

	local function apply_door_angles(veh: any, sp: any, cache: any)
		if band(sp.valid_mask, VALID_DOORS) == 0 then return end
		for d = 0, MAX_DOOR_ANGLE_IDX do
			if band(sp.door_broken_mask, lshift(1, d)) == 0 then
				local au = get_door_angle_field(sp, d)
				if (not cache.last_da_valid) or m_abs(au - get_cached_da(cache, d)) >= 10 then
					if au <= 12 then
						natives.safe_call(H_SET_DOOR_SHUT, "h,i32,b->", veh, d, true)
					else
						natives.safe_call(H_SET_DOOR_CTRL, "h,i32,i32,f32->", veh, d, 0, au / 255.0)
					end
					set_cached_da(cache, d, au)
				end
			end
		end
		cache.last_da_valid = true
	end

	local function apply_orient(ent: any, ent_kind: number, qx: number, qy: number, qz: number, qw: number): number
		local rx, ry, rz = math3d.quat_to_euler(qx, qy, qz, qw, cal.rot_is_deg == true)
		if is_finite(rx) and is_finite(ry) and is_finite(rz) then natives.set_rotation(ent, rx, ry, rz, 2, true) end
		local hd = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		if ent_kind == ENT_KIND_PED and is_finite(hd) then natives.set_heading(ent, hd) end
		return hd
	end

	local function apply_sparse(ent: any, ent_kind: number, sp: any, cache: any)
		local vm = sp.valid_mask
		if ent_kind == ENT_KIND_VEH then
			local dead = natives.is_dead(ent)
			local cbh_ok, cbh = read_health_guarded(H.GET_VEHICLE_BODY_HEALTH, ent, nil)
			local ceh_ok, ceh = read_health_guarded(H.GET_VEHICLE_ENGINE_HEALTH, ent, "eng_hp_is_int")
			local cur_wrecked = dead or (ceh_ok and ceh <= 0.0) or (cbh_ok and cbh <= 0.0)
			local want_wrecked = band(sp.mode_flags, MODE_WRECKED) ~= 0
			local want_bumpers_broken = band(sp.mode_flags, MODE_BUMPERS_BROKEN) ~= 0

			-- Detect physical part-loss reversal (BeamNG: intact part restored at exact t_detach!).
			local door_restored = band(vm, VALID_DOORS) ~= 0 and cache.last_door_broken >= 0
				and band(cache.last_door_broken, bnot(sp.door_broken_mask)) ~= 0
			local win_restored = band(vm, VALID_WINDOWS) ~= 0 and cache.last_win_broken >= 0
				and band(cache.last_win_broken, bnot(sp.window_broken_mask)) ~= 0
			local part_reattached = band(vm, VALID_EXT) ~= 0 and cache.last_broken_off >= 0
				and sp.broken_off_count < cache.last_broken_off
			local bumper_restored = cache.last_bumpers_broken and (not want_bumpers_broken)
			local wheel_restored = band(vm, VALID_TYRES) ~= 0 and cache.last_tyre >= 0
				and band(rshift(cache.last_tyre, 8), bnot(rshift(sp.tyre_mask, 8))) ~= 0

			if (cur_wrecked and not want_wrecked) or door_restored or win_restored or part_reattached or bumper_restored or wheel_restored then
				natives.safe_call(H.SET_VEHICLE_FIXED, "h->", ent)
				cache.last_tyre = -1
				cache.last_door_broken = -1
				cache.last_win_broken = -1
				cache.last_da_valid = false
				cache.last_dirt_u8 = -1
			end

			-- STRICTLY guard health writes with valid_mask so a failed read NEVER zeroes an engine!
			if band(vm, VALID_BODY) ~= 0 and is_finite(sp.body_hp) and sp.body_hp >= HP_MIN_VALID and sp.body_hp <= HP_MAX_VALID then
				natives.safe_call(H.SET_VEHICLE_BODY_HEALTH, "h,f32->", ent, sp.body_hp)
			end
			if band(vm, VALID_ENG) ~= 0 and is_finite(sp.engine_hp) and sp.engine_hp >= HP_MIN_VALID and sp.engine_hp <= HP_MAX_VALID then
				if sp.engine_hp > 0.0 or want_wrecked then
					natives.safe_call(H.SET_VEHICLE_ENGINE_HEALTH, "h,f32->", ent, sp.engine_hp)
				end
			end
			if band(vm, VALID_PETROL) ~= 0 and is_finite(sp.petrol_hp) and sp.petrol_hp >= HP_MIN_VALID and sp.petrol_hp <= HP_MAX_VALID then
				natives.safe_call(H_SET_PETROL, "h,f32->", ent, sp.petrol_hp)
			end
			if band(vm, VALID_TYRES) ~= 0 then
				apply_tyre_mask(ent, sp.tyre_mask, cache)
			end
			if band(vm, VALID_DOORS) ~= 0 then
				local prev_db = cache.last_door_broken
				if prev_db ~= sp.door_broken_mask then
					for d = 0, MAX_DOOR_IDX do
						local bit = lshift(1, d)
						if band(sp.door_broken_mask, bit) ~= 0 and (prev_db < 0 or band(prev_db, bit) == 0) then
							natives.safe_call(H_SET_DOOR_BRK, "h,i32,b->", ent, d, true)
						end
					end
					cache.last_door_broken = sp.door_broken_mask
				end
				cache.last_door_damaged = sp.door_damaged_mask
				apply_door_angles(ent, sp, cache)
			end
			if band(vm, VALID_WINDOWS) ~= 0 then
				local prev_wb = cache.last_win_broken
				if prev_wb ~= sp.window_broken_mask then
					for wi = 0, MAX_WIN_IDX do
						local bit = lshift(1, wi)
						if band(sp.window_broken_mask, bit) ~= 0 and (prev_wb < 0 or band(prev_wb, bit) == 0) then
							natives.safe_call(H_SMASH_WIN, "h,i32->", ent, wi)
						end
					end
					cache.last_win_broken = sp.window_broken_mask
				end
			end
			if band(vm, VALID_EXT) ~= 0 then
				cache.last_broken_off = sp.broken_off_count
				if cache.last_dirt_u8 ~= sp.dirt_u8 then
					natives.safe_call(H_SET_DIRT, "h,f32->", ent, (sp.dirt_u8 / 255.0) * 15.0)
					cache.last_dirt_u8 = sp.dirt_u8
				end
			end
			cache.last_bumpers_broken = want_bumpers_broken
			local want_eng = (band(sp.mode_flags, MODE_ENGINE_ON) ~= 0) and 1 or 0
			if cache.last_eng_on ~= want_eng then
				natives.safe_call(H_SET_ENG_ON, "h,b,b,b->", ent, want_eng == 1, true, false)
				cache.last_eng_on = want_eng
			end
		end
		if band(vm, VALID_ENT_HP) ~= 0 and (sp.ent_hp > 0 or band(sp.mode_flags, MODE_DEAD) ~= 0) then
			natives.set_health(ent, sp.ent_hp, nil, false, false)
		end
	end

	local function try_acquire_world(h: any, mover: any, t_stamp: number, max_w: number, ent_kind: number, is_detached: boolean)
		if max_w <= 0 or h == nil or h == mover then return end
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			if ws and ws.active and ws.handle == h then
				ws.last_seen_t = t_stamp
				if is_detached then ws.is_detached = true end
				return
			end
		end
		if not natives.valid_entity(h) then return end
		local ok_m, mod = natives.get_model(h)
		if not ok_m or mod == 0 then return end
		local sid = rb:world_acquire(h, mod, t_stamp, max_w, ent_kind, is_detached)
		if sid and sid >= 1 and sid <= max_w then
			local ws = rb.world_slots[sid]
			if ws then
				ws_valid[sid], ws_model[sid], ws_kind[sid] = true, mod, ent_kind
				if prev_world[sid].gen ~= ws.gen then prev_world[sid].valid, prev_world[sid].gen = false, ws.gen end
			end
		end
	end

	local function ingest_pool_list(raw_list: any, ent_kind: number, cap_n: number, mover: any, t_stamp: number, max_w: number, radius: number, px: number, py: number, pz: number, has_pos: boolean)
		if type(raw_list) ~= "table" or cap_n <= 0 or max_w <= 0 then return end
		local r_use = (ent_kind == ENT_KIND_OBJ) and math.min(radius, DETACHED_OBJ_RADIUS) or radius
		local r2 = r_use * r_use
		local taken = 0
		for i = 1, #raw_list do
			if taken >= cap_n then break end
			local h = decode_handle_zero_alloc(raw_list[i])
			if h ~= nil and h ~= mover and natives.valid_entity(h) then
				local in_range = true
				local is_det = false
				if has_pos then
					local ok_p, ex, ey, ez = natives.get_coords(h, true)
					if not ok_p then
						in_range = false
					else
						local dx, dy, dz = ex - px, ey - py, ez - pz
						in_range = (dx * dx + dy * dy + dz * dz) <= r2
					end
				end
				if in_range then
					if ent_kind == ENT_KIND_OBJ then
						-- Track objects that are actively moving (flying detached bumper/door/prop) or near a damaged car.
						local ok_v, vx, vy, vz = natives.get_speed_vector(h, false)
						local moving = ok_v and ((vx * vx + vy * vy + vz * vz) > 0.04)
						is_det = moving or self.last_world_has_damaged_veh or self.last_self_has_damage
						if not is_det then
							in_range = false
						end
					end
				end
				if in_range then
					try_acquire_world(h, mover, t_stamp, max_w, ent_kind, is_det)
					taken += 1
				end
			end
		end
	end

	function self:on_world_entities(veh_list: any, ped_list: any, obj_list: any, seq: number?, self_mover: any?): number
		if self.active then return 0 end
		local max_w = resolve_max_world()
		if max_w <= 0 then return 0 end
		if type(seq) == "number" and is_finite(seq) and seq > 0 then
			local s = m_floor(seq)
			if s < self.world_last_recv_seq then return 0 end
			self.world_last_recv_seq = s
		end
		local mover = self_mover or self.self_mover
		local radius = is_finite(cfg.world_scan_radius) and cfg.world_scan_radius or DEFAULT_SCAN_RADIUS
		-- Balanced slot budgets so vehicles, peds, AND detached objects all rewind together within max_w.
		local obj_cap = math.max(2, m_floor(max_w * 0.25))
		local ped_cap = math.max(2, m_floor(max_w * 0.30))
		local veh_cap = math.max(1, max_w - obj_cap - ped_cap)
		local t_now = last_record_t
		local before_ok = 0
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			if ws and ws.active then before_ok += 1 end
		end
		ingest_pool_list(obj_list, ENT_KIND_OBJ, obj_cap, mover, t_now, max_w, radius, last_record_px, last_record_py, last_record_pz, true)
		ingest_pool_list(veh_list, ENT_KIND_VEH, veh_cap, mover, t_now, max_w, radius, last_record_px, last_record_py, last_record_pz, true)
		ingest_pool_list(ped_list, ENT_KIND_PED, ped_cap, mover, t_now, max_w, radius, last_record_px, last_record_py, last_record_pz, true)
		local after_ok = 0
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			if ws and ws.active then after_ok += 1 end
		end
		return math.max(0, after_ok - before_ok)
	end

	local function update_world_discovery(mover: any, is_veh: boolean, px: number, py: number, pz: number, t_stamp: number, max_w: number)
		for i = max_w + 1, MAX_WORLD do
			local ws = rb.world_slots[i]
			ws_valid[i], ws_model[i], ws_kind[i] = false, 0, ENT_KIND_VEH
			if ws and ws.active then
				rb:world_release(i)
				prev_world[i].valid = false
			end
		end
		if is_veh then
			self.last_player_veh = mover
		elseif self.last_player_veh ~= nil then
			try_acquire_world(self.last_player_veh, mover, t_stamp, max_w, ENT_KIND_VEH, false)
		end
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			ws_valid[i], ws_model[i], ws_kind[i] = false, 0, ENT_KIND_VEH
			if ws and ws.active then
				local ok = ws.handle ~= nil and ws.handle ~= mover and natives.valid_entity(ws.handle) and model_matches(ws.handle, ws.model_u32)
				if ok then
					ws_valid[i], ws_model[i], ws_kind[i] = true, ws.model_u32, ws.ent_kind or ENT_KIND_VEH
				else
					rb:world_release(i)
					prev_world[i].valid = false
				end
			end
		end

		self.world_scan_tick += 1
		if (self.world_scan_tick % WORLD_SCAN_INTERVAL) ~= 1 then return end

		local radius = is_finite(cfg.world_scan_radius) and cfg.world_scan_radius or DEFAULT_SCAN_RADIUS
		-- Primary source 1: direct vise.world enumerators if exposed by runtime.
		local vw = (vise ~= nil and type(vise) == "table") and vise.world or nil
		if type(vw) == "table" and type(vw.get_all_vehicles) == "function" then
			local ok_v, vlist = pcall(vw.get_all_vehicles)
			local plist, olist = nil, nil
			if type(vw.get_all_peds) == "function" then
				local ok_p, res_p = pcall(vw.get_all_peds)
				if ok_p then plist = res_p end
			end
			if type(vw.get_all_objects) == "function" then
				local ok_o, res_o = pcall(vw.get_all_objects)
				if ok_o then olist = res_o end
			end
			if ok_v then
				self.world_no_source_logged = false
				self:on_world_entities(vlist, plist, olist, nil, mover)
			end
			return
		end

		-- Primary source 2: C bridge worldGetAll scan callback (ZERO faulting sphere natives!).
		if type(on_world_scan) == "function" then
			self.world_no_source_logged = false
			self.world_scan_seq += 1
			local obj_cap = math.max(2, m_floor(max_w * 0.25))
			local ped_cap = math.max(2, m_floor(max_w * 0.30))
			local veh_cap = math.max(1, max_w - obj_cap - ped_cap)
			pcall(on_world_scan, self.world_scan_seq, px, py, pz, radius, veh_cap, ped_cap, obj_cap)
			return
		end

		if not self.world_no_source_logged then
			self.world_no_source_logged = true
			if type(log_fn) == "function" then
				pcall(log_fn, "[RewindVI][RW] world pool source unavailable (no vise.world / on_world_scan)")
			end
		end
	end

	local function compute_angvel(ent: any, p_ok: boolean, p_t: number, p_seg: number, p_gen: number, gen: number, pqx: number, pqy: number, pqz: number, pqw: number, qx: number, qy: number, qz: number, qw: number, t_stamp: number, seg: number, discont: boolean, dt: number, tps: number): (number, number, number)
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(ent)
			return ok_w and rwx or 0.0, ok_w and rwy or 0.0, ok_w and rwz or 0.0
		end
		if p_ok and p_gen == gen and p_seg == seg and (not discont) and dt > 1e-4 then
			local h_s = dt
			local diff_t = clock.u32_diff(t_stamp, p_t)
			if diff_t > 0 then
				local dt_u = diff_t / tps
				if dt_u > 1e-4 and dt_u <= 0.250 then h_s = dt_u end
			end
			-- Strictly raw unquantized quats BEFORE quat_pack_s3!
			return math3d.omega_fd(pqx, pqy, pqz, pqw, qx, qy, qz, qw, h_s)
		end
		return 0.0, 0.0, 0.0
	end

	local function interp_pair(a: any, b: any, u: number, h_s: number, same_seg: boolean, is_jump: boolean, is_disc: boolean)
		local v0x, v0y, v0z = math3d.unpack_vel_i16(a.vx), math3d.unpack_vel_i16(a.vy), math3d.unpack_vel_i16(a.vz)
		local v1x, v1y, v1z = math3d.unpack_vel_i16(b.vx), math3d.unpack_vel_i16(b.vy), math3d.unpack_vel_i16(b.vz)
		local w0x, w0y, w0z = math3d.unpack_angvel_i16(a.wx), math3d.unpack_angvel_i16(a.wy), math3d.unpack_angvel_i16(a.wz)
		local w1x, w1y, w1z = math3d.unpack_angvel_i16(b.wx), math3d.unpack_angvel_i16(b.wy), math3d.unpack_angvel_i16(b.wz)
		local px, py, pz, used_lerp
		if is_jump then
			if u < 0.5 then px, py, pz = a.px, a.py, a.pz else px, py, pz = b.px, b.py, b.pz end
			used_lerp = true
		elseif is_disc then
			px, py, pz = math3d.vec3_lerp(a.px, a.py, a.pz, b.px, b.py, b.pz, u)
			used_lerp = true
		else
			px, py, pz, used_lerp = math3d.hermite_clamped_v3(a.px, a.py, a.pz, v0x, v0y, v0z, b.px, b.py, b.pz, v1x, v1y, v1z, h_s, u)
		end
		local q0x, q0y, q0z, q0w = math3d.quat_unpack_s3(a.quat_s3)
		local q1x, q1y, q1z, q1w = math3d.quat_unpack_s3(b.quat_s3)
		local qx, qy, qz, qw
		if not same_seg then
			if u < 0.5 then qx, qy, qz, qw = q0x, q0y, q0z, q0w else qx, qy, qz, qw = q1x, q1y, q1z, q1w end
		else
			qx, qy, qz, qw = math3d.quat_slerp(q0x, q0y, q0z, q0w, q1x, q1y, q1z, q1w, u)
		end
		local snap_vel = is_disc or (used_lerp == true)
		local vx, vy, vz = math3d.safe_exit_vel(v0x, v0y, v0z, v1x, v1y, v1z, u, snap_vel)
		local wx, wy, wz = math3d.safe_exit_vel(w0x, w0y, w0z, w1x, w1y, w1z, u, snap_vel)
		return px, py, pz, qx, qy, qz, qw, vx, vy, vz, wx, wy, wz, used_lerp == true
	end

	local function apply_playback_anim(
		mut_idx: number, ent: any, ent_kind: number, is_ragdoll: boolean,
		vx: number, vy: number, vz: number, speed_mult: number, steer_rad: number
	)
		local m = active_mutated[mut_idx]
		if resolve_anim_effective() ~= "kinematic_vel" then
			natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, 0.0, 0.0, 0.0)
			return
		end
		local r = m_clamp(speed_mult, 0.25, 2.5)
		if ent_kind == ENT_KIND_VEH then
			if is_finite(steer_rad) then
				natives.safe_call(H_SET_STEER, "h,f32->", ent, m_clamp(steer_rad, -1.0, 1.0))
				m.steer_set = true
			end
			if cal.rewind_wheel_spin_ok ~= false then
				local ok_f, fx, fy, fz = natives.get_forward_vector(ent)
				if ok_f then
					local v_fwd = m_clamp(-(vx * fx + vy * fy + vz * fz) * r, -PLAYBACK_FWD_CLAMP, PLAYBACK_FWD_CLAMP)
					natives.safe_call(H.SET_VEHICLE_FORWARD_SPEED, "h,f32,b->", ent, v_fwd, false)
				else
					natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, 0.0, 0.0, 0.0)
				end
			else
				natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, 0.0, 0.0, 0.0)
			end
		elseif ent_kind == ENT_KIND_PED and (not is_ragdoll) then
			local hspd = m_sqrt(vx * vx + vy * vy)
			-- Drive locomotion blend tree smoothly with horizontal playback velocity & rate override (Z=0 prevents drift).
			natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, -vx * r, -vy * r, 0.0)
			if hspd > 0.25 then
				natives.safe_call(H_SET_MOVE_RATE, "h,f32->", ent, r)
				m.move_rate_set = true
				natives.safe_call(H_FORCE_PED_ANIM, "h,b,b->", ent, false, false)
				natives.safe_call(H_FORCE_LEG_IK, "h->", ent)
				natives.safe_call(H_FORCE_FOOTSTEP, "h,i32->", ent, 1)
			elseif m.move_rate_set then
				natives.safe_call(H_CLR_MOVE_RATE, "h->", ent)
				m.move_rate_set = false
			end
		else
			natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ent, 0.0, 0.0, 0.0)
		end
	end

	function self:set_speed_idx(idx: number): number
		self.speed_idx = m_clamp(idx, 1, #speeds)
		return speeds[self.speed_idx]
	end
	function self:step_speed(delta: number): number return self:set_speed_idx(self.speed_idx + delta) end
	function self:get_speed_idx(): number return self.speed_idx end
	function self:get_speed_mult(): number return speeds[self.speed_idx] end
	function self:get_mode(): string return resolve_mode_effective() end
	function self:set_mode(mode: string): string
		if mode == "player" or mode == "world" then
			self.mode = mode
			cfg.rewind_mode = mode
			if mode == "player" then
				for sid = 1, MAX_WORLD do
					restore_mut(active_mutated[sid + 1], false)
					world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil
				end
			end
		end
		return self.mode
	end
	function self:get_anim_mode(): string return resolve_anim_effective() end
	function self:set_anim_mode(mode: string): string
		if mode == "kinematic_vel" or mode == "frozen" then
			self.anim_mode = mode
			cfg.rewind_anim_mode = mode
		end
		return self.anim_mode
	end
	function self:get_cursor_age_s(ticks_per_sec: number?): number
		if not self.active then return 0.0 end
		local newest = rb:self_newest_t()
		if newest == nil then return 0.0 end
		local age = clock.u32_diff(newest, self.t_cursor)
		return (age > 0) and (age / get_tps(ticks_per_sec)) or 0.0
	end

	function self:record_tick(t_stamp: number, dt: number, segment_id: number, ped: any, mover: any, is_veh: boolean, discont: boolean, bm_jump: boolean, frozen_bound: boolean?): boolean
		if self.active or not natives.valid_entity(mover) then
			if not self.active then prev_self_valid = false end
			return false
		end
		local ok_p, px, py, pz = natives.get_coords(mover, true)
		if not ok_p then prev_self_valid = false; return false end

		last_record_t = t_stamp
		last_record_px, last_record_py, last_record_pz = px, py, pz
		self.self_mover = mover

		local tps = get_tps(nil)
		local qx, qy, qz, qw, q_ok = natives.get_quat_safe(mover, math3d)
		qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)
		local v_ok, vx, vy, vz = natives.get_speed_vector(mover, false)
		if not v_ok then vx, vy, vz = 0.0, 0.0, 0.0 end
		local wx, wy, wz = compute_angvel(mover, prev_self_valid, prev_self_t, prev_self_seg, 0, 0, prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw, qx, qy, qz, qw, t_stamp, segment_id, discont, dt, tps)
		prev_self_valid, prev_self_t, prev_self_seg = true, t_stamp, segment_id
		prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw = qx, qy, qz, qw

		local is_ragdoll = (not is_veh) and ped ~= nil and natives.is_ped_ragdoll(ped)
		local self_kind = is_veh and ENT_KIND_VEH or ENT_KIND_PED
		local steer_i16, gait_i16, self_ext_flags = 0, 0, 0
		if is_veh then
			local ok_st, steer = natives.safe_call(H_GET_STEER, "h->f32", mover)
			if ok_st and is_finite(steer) then
				steer_i16 = pack_steer_i16(steer)
				self_ext_flags = bor(self_ext_flags, SELF_EXT_STEER_OK)
			end
			local ok_ow, ow = natives.safe_call(H_ON_WHEELS, "h->b", mover)
			if ok_ow and ow == true then self_ext_flags = bor(self_ext_flags, SELF_EXT_ON_WHEELS) end
			local spd_h = m_sqrt(vx * vx + vy * vy)
			self.self_wheel_phase = (self.self_wheel_phase + m_floor(spd_h * dt * 512.0)) % 65536
		else
			local ok_mbr, mbr = natives.safe_call(H_GET_MBR, "h->f32", mover)
			if ok_mbr and is_finite(mbr) then
				gait_i16 = pack_gait_i16(mbr)
				self_ext_flags = bor(self_ext_flags, SELF_EXT_GAIT_OK)
			end
			local ok_wk, wk = natives.safe_call(H_IS_WALK, "h->b", mover)
			if ok_wk and wk == true then self_ext_flags = bor(self_ext_flags, SELF_EXT_WALK) end
			local ok_rn, rn = natives.safe_call(H_IS_RUN, "h->b", mover)
			if ok_rn and rn == true then self_ext_flags = bor(self_ext_flags, SELF_EXT_RUN) end
		end

		local ok_m, model_u32 = natives.get_model(mover)
		local ok_eh, ent_hp = natives.get_health(mover)
		local body_hp, eng_hp, tyre_mask, veh_dead, veh_mode, vmask = 0.0, 0.0, 0, false, 0, 0
		if is_veh then
			body_hp, eng_hp, tyre_mask, veh_dead, veh_mode, vmask = read_veh_vitals_into(mover, sp_ext)
			if band(veh_mode, MODE_ENGINE_ON) ~= 0 then self_ext_flags = bor(self_ext_flags, SELF_EXT_ENGINE_ON) end
			self.last_self_has_damage = (sp_ext.broken_off_count > 0) or (sp_ext.door_broken_mask ~= 0) or (band(veh_mode, MODE_BUMPERS_BROKEN) ~= 0)
		else
			sp_ext.ent_kind = ENT_KIND_PED
			sp_ext.petrol_hp, sp_ext.valid_mask = 0.0, 0
			sp_ext.door_broken_mask, sp_ext.door_damaged_mask, sp_ext.window_broken_mask = 0, 0, 0
			sp_ext.broken_off_count, sp_ext.dirt_u8 = 0, 0
			self.last_self_has_damage = false
		end
		if ok_eh and is_finite(ent_hp) then
			vmask = bor(vmask, VALID_ENT_HP)
			sp_ext.valid_mask = vmask
		else
			ent_hp = 0
		end

		local hdr_flags = (frozen_bound and HDR_FROZEN_BOUND or 0) + (bm_jump and HDR_BM_JUMP or 0) + (discont and HDR_DISCONT or 0)
		local st_flags = ST_EXISTS + (is_veh and ST_IN_VEH or 0) + (is_ragdoll and ST_RAGDOLL or 0)
			+ (discont and ST_DISCONT or 0) + (v_ok and ST_VEL_OK or 0) + (q_ok and ST_QUAT_OK or 0)
			+ lshift(self_kind, ST_KIND_SHIFT)
			+ ((band(veh_mode, MODE_ENGINE_ON) ~= 0) and ST_ENGINE_ON or 0)
			+ ((band(self_ext_flags, SELF_EXT_ON_WHEELS) ~= 0 or not is_veh) and ST_GROUNDED_HINT or 0)
		rb:push_self(
			t_stamp, segment_id, hdr_flags, px, py, pz, math3d.quat_pack_s3(qx, qy, qz, qw),
			math3d.pack_vel_i16(vx), math3d.pack_vel_i16(vy), math3d.pack_vel_i16(vz),
			math3d.pack_angvel_i16(wx), math3d.pack_angvel_i16(wy), math3d.pack_angvel_i16(wz),
			st_flags, 0, steer_i16, self.self_wheel_phase, gait_i16, self_ext_flags
		)

		local is_dead = (ped ~= nil and natives.is_dead(ped)) or veh_dead
		local mode = (is_veh and MODE_IN_VEH or 0) + (is_ragdoll and MODE_RAGDOLL or 0) + (is_dead and MODE_DEAD or 0) + veh_mode
		local is_world_mode = resolve_mode_effective() == "world"
		if is_world_mode then
			local ok_hms, ch, cm, cs = natives.get_clock_hms()
			local ok_dmy, cd, cmo, cy = natives.get_clock_dmy()
			if ok_hms and ok_dmy then
				rb:maybe_push_sparse(t_stamp, segment_id, 0, 0, mode, body_hp, eng_hp, ent_hp, tyre_mask, ok_m and model_u32 or 0, ch, cm, cs, cd, cmo, cy, sp_ext)
			else
				rb:maybe_push_sparse(t_stamp, segment_id, 0, 0, mode, body_hp, eng_hp, ent_hp, tyre_mask, ok_m and model_u32 or 0, nil, nil, nil, nil, nil, nil, sp_ext)
			end
		else
			-- Player mode: do NOT record or rewind the world clock.
			rb:maybe_push_sparse(t_stamp, segment_id, 0, 0, mode, body_hp, eng_hp, ent_hp, tyre_mask, ok_m and model_u32 or 0, nil, nil, nil, nil, nil, nil, sp_ext)
		end

		local max_w = resolve_max_world()
		if max_w > 0 then
			update_world_discovery(mover, is_veh, px, py, pz, t_stamp, max_w)
			local any_dmg_veh = false
			rb:begin_world_tick(t_stamp, segment_id, hdr_flags)
			for sid = 1, max_w do
				local ws = rb.world_slots[sid]
				if ws and ws.active and ws_valid[sid] and ws.handle ~= nil and ws.handle ~= mover then
					local wh = ws.handle
					local wmodel = ws_model[sid]
					local wkind = ws_kind[sid]
					local ok_wp, wpx, wpy, wpz = natives.get_coords(wh, true)
					if ok_wp then
						local wqx, wqy, wqz, wqw, wq_ok = natives.get_quat_safe(wh, math3d)
						wqx, wqy, wqz, wqw = math3d.quat_normalize(wqx, wqy, wqz, wqw)
						local wv_ok, wvx, wvy, wvz = natives.get_speed_vector(wh, false)
						if not wv_ok then wvx, wvy, wvz = 0.0, 0.0, 0.0 end
						local pw = prev_world[sid]
						local wwx, wwy, wwz = compute_angvel(wh, pw.valid, pw.t_stamp, pw.seg_id, pw.gen, ws.gen, pw.qx, pw.qy, pw.qz, pw.qw, wqx, wqy, wqz, wqw, t_stamp, segment_id, discont, dt, tps)
						pw.valid, pw.t_stamp, pw.seg_id, pw.gen, pw.qx, pw.qy, pw.qz, pw.qw = true, t_stamp, segment_id, ws.gen, wqx, wqy, wqz, wqw

						local nibble = 0
						local wst_extra = 0
						local wbv, wev, wtyres, wdead, wmode_extra, wvm = 0.0, 0.0, 0, false, 0, 0
						local w_rag = false
						if wkind == ENT_KIND_VEH then
							local ok_ws, wst = natives.safe_call(H_GET_STEER, "h->f32", wh)
							if ok_ws and is_finite(wst) then nibble = pack_steer_nibble(wst) end
							wbv, wev, wtyres, wdead, wmode_extra, wvm = read_veh_vitals_into(wh, w_sp_ext)
							if band(wmode_extra, MODE_ENGINE_ON) ~= 0 then wst_extra = bor(wst_extra, ST_ENGINE_ON) end
							if w_sp_ext.broken_off_count > 0 or w_sp_ext.door_broken_mask ~= 0 or band(wmode_extra, MODE_BUMPERS_BROKEN) ~= 0 then
								any_dmg_veh = true
							end
						elseif wkind == ENT_KIND_PED then
							w_rag = natives.is_ped_ragdoll(wh)
							wdead = natives.is_dead(wh)
							local hspd = m_sqrt(wvx * wvx + wvy * wvy)
							nibble = w_rag and 4 or ((hspd > 5.0) and 3 or ((hspd > 2.2) and 2 or ((hspd > 0.25) and 1 or 0)))
							w_sp_ext.ent_kind = ENT_KIND_PED
							w_sp_ext.petrol_hp, w_sp_ext.valid_mask = 0.0, 0
							w_sp_ext.door_broken_mask, w_sp_ext.door_damaged_mask, w_sp_ext.window_broken_mask = 0, 0, 0
							w_sp_ext.broken_off_count, w_sp_ext.dirt_u8 = 0, 0
						else
							w_sp_ext.ent_kind = ENT_KIND_OBJ
							w_sp_ext.petrol_hp, w_sp_ext.valid_mask = 0.0, 0
							w_sp_ext.door_broken_mask, w_sp_ext.door_damaged_mask, w_sp_ext.window_broken_mask = 0, 0, 0
							w_sp_ext.broken_off_count, w_sp_ext.dirt_u8 = 0, 0
						end
						local ok_weh, went_hp = natives.get_health(wh)
						if ok_weh and is_finite(went_hp) then
							wvm = bor(wvm, VALID_ENT_HP)
							w_sp_ext.valid_mask = wvm
						else
							went_hp = 0
						end
						local wst = ST_EXISTS + ((wkind == ENT_KIND_VEH) and ST_IN_VEH or 0) + (w_rag and ST_RAGDOLL or 0)
							+ (discont and ST_DISCONT or 0) + (wv_ok and ST_VEL_OK or 0) + (wq_ok and ST_QUAT_OK or 0)
							+ lshift(wkind, ST_KIND_SHIFT) + (ws.is_detached and ST_DETACHED_PART or 0)
							+ wst_extra + lshift(nibble, ST_NIBBLE_SHIFT)
						rb:write_world_entity(
							sid, ws.gen, wpx, wpy, wpz, math3d.quat_pack_s3(wqx, wqy, wqz, wqw),
							math3d.pack_vel_i16(wvx), math3d.pack_vel_i16(wvy), math3d.pack_vel_i16(wvz),
							math3d.pack_angvel_i16(wwx), math3d.pack_angvel_i16(wwy), math3d.pack_angvel_i16(wwz), wst
						)
						local wmode = ((wkind == ENT_KIND_VEH) and MODE_IN_VEH or 0) + (w_rag and MODE_RAGDOLL or 0) + (wdead and MODE_DEAD or 0) + wmode_extra
						rb:maybe_push_sparse(t_stamp, segment_id, sid, ws.gen, wmode, wbv, wev, went_hp, wtyres, wmodel, nil, nil, nil, nil, nil, nil, w_sp_ext)
					end
				end
			end
			self.last_world_has_damaged_veh = any_dmg_veh
			rb:commit_world_tick()
		else
			self.last_world_has_damaged_veh = false
		end
		return true
	end

	function self:enter(_now_t_stamp: number, _seg_id: number, mover: any, is_veh: boolean): boolean
		local self_n = rb:counts()
		local newest_t = rb:self_newest_t()
		if self_n < 2 or newest_t == nil or not natives.valid_entity(mover) then return false end
		self.t_cursor, self.self_mover, self.self_is_veh = newest_t, mover, is_veh == true
		local ok_m, mod = natives.get_model(mover)
		self.self_model_u32 = ok_m and mod or 0
		self.world_clamped_oldest, self.last_used_lerp, self.last_is_discont = false, false, false
		reset_prev_quats(); reset_sparse_caches()

		local ok_p, px, py, pz = natives.get_coords(mover, true)
		local qx, qy, qz, qw = natives.get_quat_safe(mover, math3d)
		local ok_v, vx, vy, vz = natives.get_speed_vector(mover, false)
		local wx, wy, wz = 0.0, 0.0, 0.0
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(mover)
			if ok_w then wx, wy, wz = rwx, rwy, rwz end
		end
		local is_world_mode = resolve_mode_effective() == "world"
		local ok_hms, ch, cm, cs = false, 0, 0, 0
		local ok_dmy, cd, cmo, cy = false, 1, 0, 2026
		if is_world_mode then
			ok_hms, ch, cm, cs = natives.get_clock_hms()
			ok_dmy, cd, cmo, cy = natives.get_clock_dmy()
		end
		out_state.mover, out_state.is_veh, out_state.model_u32 = mover, self.self_is_veh, self.self_model_u32
		out_state.px, out_state.py, out_state.pz = ok_p and px or 0.0, ok_p and py or 0.0, ok_p and pz or 0.0
		out_state.qx, out_state.qy, out_state.qz, out_state.qw = math3d.quat_normalize(qx, qy, qz, qw)
		out_state.heading = math3d.heading_from_quat(out_state.qx, out_state.qy, out_state.qz, out_state.qw, cal.heading_is_deg == true)
		out_state.vx, out_state.vy, out_state.vz = ok_v and vx or 0.0, ok_v and vy or 0.0, ok_v and vz or 0.0
		out_state.wx, out_state.wy, out_state.wz = wx, wy, wz
		out_state.clock_valid = (ok_hms == true and ok_dmy == true)
		if out_state.clock_valid then
			out_state.clock_h, out_state.clock_m, out_state.clock_s = ch, cm, cs
			out_state.clock_day, out_state.clock_mon, out_state.clock_yr = cd, cmo, cy
		end
		out_state.is_discont, out_state.used_lerp = false, false

		local self_kind = self.self_is_veh and ENT_KIND_VEH or ENT_KIND_PED
		local is_ragdoll = (not self.self_is_veh) and natives.is_ped_ragdoll(mover)
		local use_frozen_anim = (resolve_anim_effective() == "frozen")
		local want_freeze = (not self.self_is_veh) and (use_frozen_anim or is_ragdoll)
		local want_ent_grav_off = (not self.self_is_veh) and (not want_freeze)
		ensure_mut(1, mover, self.self_model_u32, self_kind, want_freeze, want_ent_grav_off, false)
		self.active = true
		return true
	end

	function self:tick(dt: number, speed_mult: number?, ticks_per_sec: number?): boolean
		if not self.active then return false end
		local self_n, world_n = rb:counts()
		local oldest_t, newest_t = rb:self_oldest_t(), rb:self_newest_t()
		if self_n < 2 or oldest_t == nil or newest_t == nil then return false end

		local rate = speed_mult or speeds[self.speed_idx]
		local tps = get_tps(ticks_per_sec)
		local t_new = clock.u32_sub_scaled(self.t_cursor, rate, dt, tps)
		if clock.u32_diff(t_new, oldest_t) < 0 then t_new = oldest_t
		elseif clock.u32_diff(t_new, newest_t) > 0 then t_new = newest_t end
		self.t_cursor = t_new

		local ok_b, idx0, idx1, u = rb:find_self_bracket(t_new, brk_s)
		if not ok_b then return false end
		rb:read_self_slot(idx0, s0); rb:read_self_slot(idx1, s1)

		local same_seg = s0.segment_id == s1.segment_id
		local is_jump = (not same_seg) or (band(s1.flags, HDR_BM_JUMP) ~= 0)
		local h_diff = clock.u32_diff(s1.t_stamp, s0.t_stamp)
		local h_s = (h_diff > 0) and (h_diff / tps) or 0.0
		local is_disc = is_jump or band(s0.state_flags, ST_DISCONT) ~= 0 or band(s1.state_flags, ST_DISCONT) ~= 0 or band(s0.flags, HDR_DISCONT) ~= 0 or band(s1.flags, HDR_DISCONT) ~= 0 or h_s <= 0.0 or h_s > 0.250
		local px, py, pz, qx, qy, qz, qw, vx, vy, vz, wx, wy, wz, used_lerp = interp_pair(s0, s1, u, h_s, same_seg, is_jump, is_disc)
		self.last_used_lerp, self.last_is_discont = used_lerp, is_disc

		local steer_rad = 0.0
		if self.self_is_veh then
			local st0 = (band(s0.self_ext_flags, SELF_EXT_STEER_OK) ~= 0) and unpack_steer_i16(s0.steer_i16) or 0.0
			local st1 = (band(s1.self_ext_flags, SELF_EXT_STEER_OK) ~= 0) and unpack_steer_i16(s1.steer_i16) or 0.0
			steer_rad = st0 + (st1 - st0) * u
		end
		local self_ragdoll = (not self.self_is_veh) and (band((u < 0.5 and s0.state_flags or s1.state_flags), ST_RAGDOLL) ~= 0)
		local self_kind = self.self_is_veh and ENT_KIND_VEH or ENT_KIND_PED
		local is_world_mode = resolve_mode_effective() == "world"

		local mover = self.self_mover
		local heading = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		if mover ~= nil and natives.valid_entity(mover) then
			-- Fail-closed self_mover model identity guard (#12).
			if not model_matches(mover, self.self_model_u32) then
				return false
			end
			local use_frozen_anim = (resolve_anim_effective() == "frozen")
			local want_freeze = (not self.self_is_veh) and (use_frozen_anim or self_ragdoll)
			local want_ent_grav_off = (not self.self_is_veh) and (not want_freeze)
			ensure_mut(1, mover, self.self_model_u32, self_kind, want_freeze, want_ent_grav_off, false)
			natives.set_coords_no_offset(mover, px, py, pz, false, false, false, -1.0)
			heading = apply_orient(mover, self_kind, qx, qy, qz, qw)
			apply_playback_anim(1, mover, self_kind, self_ragdoll, vx, vy, vz, rate, steer_rad)

			local seg_use = rb:bracket_segment(s0.segment_id, s1.segment_id, t_new, s1.t_stamp)
			if rb:find_sparse_at_or_before(0, 0, seg_use, t_new, self_sp) then
				if self_sp.t_stamp ~= self_cache.last_sp_t or self_sp.segment_id ~= self_cache.last_sp_seg then
					apply_sparse(mover, self_kind, self_sp, self_cache)
					self_cache.last_sp_t, self_cache.last_sp_seg = self_sp.t_stamp, self_sp.segment_id
				end
			end
			if is_world_mode and rb:find_sparse_clock_at_or_before(seg_use, t_new, self_clk) then
				if self_clk.t_stamp ~= self.last_self_clk_t or self_clk.segment_id ~= self.last_self_clk_seg then
					natives.set_clock_date(self_clk.clock_day, self_clk.clock_mon, self_clk.clock_yr)
					natives.set_clock_time(self_clk.clock_h, self_clk.clock_m, self_clk.clock_s, false)
					out_state.clock_valid = true
					out_state.clock_h, out_state.clock_m, out_state.clock_s = self_clk.clock_h, self_clk.clock_m, self_clk.clock_s
					out_state.clock_day, out_state.clock_mon, out_state.clock_yr = self_clk.clock_day, self_clk.clock_mon, self_clk.clock_yr
					self.last_self_clk_t, self.last_self_clk_seg = self_clk.t_stamp, self_clk.segment_id
				end
			end
		end

		out_state.mover, out_state.is_veh, out_state.model_u32 = mover, self.self_is_veh, self.self_model_u32
		out_state.px, out_state.py, out_state.pz, out_state.qx, out_state.qy, out_state.qz, out_state.qw, out_state.heading = px, py, pz, qx, qy, qz, qw, heading
		out_state.vx, out_state.vy, out_state.vz, out_state.wx, out_state.wy, out_state.wz = vx, vy, vz, wx, wy, wz
		out_state.is_discont, out_state.used_lerp = is_disc, used_lerp

		local max_w = resolve_max_world()
		if max_w <= 0 then
			for sid = 1, MAX_WORLD do
				restore_mut(active_mutated[sid + 1], false)
				world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil
			end
		elseif world_n >= 2 then
			local w_oldest = rb:world_oldest_t()
			if w_oldest ~= nil then
				local clamp_old = clock.u32_diff(t_new, w_oldest) <= 0
				self.world_clamped_oldest = clamp_old
				local w_q = clamp_old and w_oldest or t_new
				local w_ok, wi0, wi1, wu = rb:find_world_bracket(w_q, brk_w)
				if w_ok then
					rb:read_world_header(wi0, wh0); rb:read_world_header(wi1, wh1)
					for s = 1, MAX_WORLD do slot_to_e0[s], slot_to_e1[s], world_exit_vel[s].valid = 0, 0, false end
					for k = 1, math.min(MAX_WORLD, wh0.entity_count) do
						rb:read_world_entity(wi0, k - 1, world_e0[k])
						local sid = world_e0[k].slot_id
						if sid >= 1 and sid <= MAX_WORLD then slot_to_e0[sid] = k end
					end
					for k = 1, math.min(MAX_WORLD, wh1.entity_count) do
						rb:read_world_entity(wi1, k - 1, world_e1[k])
						local sid = world_e1[k].slot_id
						if sid >= 1 and sid <= MAX_WORLD then slot_to_e1[sid] = k end
					end
					local w_same = wh0.segment_id == wh1.segment_id
					local w_jump = (not w_same) or (band(wh1.flags, HDR_BM_JUMP) ~= 0)
					local wh_d = clock.u32_diff(wh1.t_stamp, wh0.t_stamp)
					local wh_s = (wh_d > 0) and (wh_d / tps) or 0.0
					local w_hd = w_jump or band(wh0.flags, HDR_DISCONT) ~= 0 or band(wh1.flags, HDR_DISCONT) ~= 0 or wh_s <= 0.0 or wh_s > 0.250
					local w_seg = rb:bracket_segment(wh0.segment_id, wh1.segment_id, w_q, wh1.t_stamp)
					local use_frozen_anim = (resolve_anim_effective() == "frozen")
					for sid = 1, MAX_WORLD do
						local applied = false
						local k0 = (sid <= max_w) and slot_to_e0[sid] or 0
						local k1 = (sid <= max_w) and slot_to_e1[sid] or 0
						local ws = (sid <= max_w) and rb:world_get(sid) or nil
						if k0 ~= 0 and ws and ws.active then
							local e0 = world_e0[k0]
							if ws.gen == e0.slot_gen and ws.handle ~= nil and ws.handle ~= mover and natives.valid_entity(ws.handle) and model_matches(ws.handle, ws.model_u32) then
								local e1 = (k1 ~= 0) and world_e1[k1] or nil
								local wkind = e0.ent_kind or ws.ent_kind or ENT_KIND_VEH
								local wpx, wpy, wpz, wqx, wqy, wqz, wqw, wvx, wvy, wvz, wwx, wwy, wwz
								local w_steer = 0.0
								local w_rag = band(e0.state_flags, ST_RAGDOLL) ~= 0
								if (not clamp_old) and e1 ~= nil and e1.slot_gen == e0.slot_gen then
									local wd = w_hd or band(e0.state_flags, ST_DISCONT) ~= 0 or band(e1.state_flags, ST_DISCONT) ~= 0
									wpx, wpy, wpz, wqx, wqy, wqz, wqw, wvx, wvy, wvz, wwx, wwy, wwz = interp_pair(e0, e1, wu, wh_s, w_same, w_jump, wd)
									if wkind == ENT_KIND_VEH then
										local n0 = band(rshift(e0.state_flags, ST_NIBBLE_SHIFT), 0x0F)
										local n1 = band(rshift(e1.state_flags, ST_NIBBLE_SHIFT), 0x0F)
										w_steer = unpack_steer_nibble(n0) + (unpack_steer_nibble(n1) - unpack_steer_nibble(n0)) * wu
									end
									if wu >= 0.5 then w_rag = band(e1.state_flags, ST_RAGDOLL) ~= 0 end
								else
									wpx, wpy, wpz = e0.px, e0.py, e0.pz
									wqx, wqy, wqz, wqw = math3d.quat_unpack_s3(e0.quat_s3)
									wvx, wvy, wvz = math3d.unpack_vel_i16(e0.vx), math3d.unpack_vel_i16(e0.vy), math3d.unpack_vel_i16(e0.vz)
									wwx, wwy, wwz = math3d.unpack_angvel_i16(e0.wx), math3d.unpack_angvel_i16(e0.wy), math3d.unpack_angvel_i16(e0.wz)
									if wkind == ENT_KIND_VEH then
										w_steer = unpack_steer_nibble(band(rshift(e0.state_flags, ST_NIBBLE_SHIFT), 0x0F))
									end
								end
								local w_want_freeze = clamp_old or (wkind == ENT_KIND_OBJ) or (wkind == ENT_KIND_PED and (use_frozen_anim or w_rag))
								local w_want_ent_grav_off = (wkind ~= ENT_KIND_VEH) and (not w_want_freeze)
								ensure_mut(sid + 1, ws.handle, ws.model_u32, wkind, w_want_freeze, w_want_ent_grav_off, false)
								natives.set_coords_no_offset(ws.handle, wpx, wpy, wpz, false, false, false, -1.0)
								apply_orient(ws.handle, wkind, wqx, wqy, wqz, wqw)
								if not clamp_old then
									apply_playback_anim(sid + 1, ws.handle, wkind, w_rag, wvx, wvy, wvz, rate, w_steer)
								end
								if (wkind == ENT_KIND_VEH or wkind == ENT_KIND_PED) and rb:find_sparse_at_or_before(sid, ws.gen, w_seg, w_q, world_sp) then
									local wc = w_cache[sid]
									if world_sp.t_stamp ~= wc.last_sp_t or world_sp.segment_id ~= wc.last_sp_seg then
										apply_sparse(ws.handle, wkind, world_sp, wc)
										wc.last_sp_t, wc.last_sp_seg = world_sp.t_stamp, world_sp.segment_id
									end
								end
								local ev = world_exit_vel[sid]
								ev.valid, ev.handle, ev.model_u32, ev.gen, ev.ent_kind = not clamp_old, ws.handle, ws.model_u32, ws.gen, wkind
								ev.vx, ev.vy, ev.vz, ev.wx, ev.wy, ev.wz = wvx, wvy, wvz, wwx, wwy, wwz
								applied = true
							end
						elseif k0 == 0 and ws and ws.active and ws.is_detached and ws.ent_kind == ENT_KIND_OBJ and ws.handle ~= nil then
							-- BeamNG Layer 1: detached part did not exist yet at t_cursor (re-attached to vehicle!).
							-- Hide duplicate prop smoothly while the intact part appears on the vehicle.
							if natives.valid_entity(ws.handle) and model_matches(ws.handle, ws.model_u32) then
								ensure_mut(sid + 1, ws.handle, ws.model_u32, ENT_KIND_OBJ, true, false, true)
								applied = true
							end
						end
						if not applied then
							restore_mut(active_mutated[sid + 1], false)
						end
					end
				end
			end
		end
		return true
	end

	-- preserve_velocity (optional): defaults to (cfg.preserve_velocity ~= false).
	-- Affects ONLY the player mover; world entities always keep their rewound velocity.
	function self:exit(stay_frozen: boolean, timestop_ref: any?, preserve_velocity: boolean?): (boolean, any)
		local keep_vel = if preserve_velocity ~= nil then preserve_velocity == true else (cfg.preserve_velocity ~= false)
		local ts_mode = (timestop_ref ~= nil and type(timestop_ref.get_mode) == "function") and timestop_ref:get_mode() or "all"
		local skip_self_unfreeze = (stay_frozen == true) and (timestop_ref ~= nil) and (ts_mode ~= "world_only")
		pcall(rb.truncate_after, rb, self.t_cursor)
		restore_all_mut(skip_self_unfreeze)

		if stay_frozen and timestop_ref ~= nil then
			if timestop_ref.is_active and timestop_ref:is_active() and timestop_ref.refreeze_world then
				pcall(timestop_ref.refreeze_world, timestop_ref)
			end
			local anchor_state = out_state
			if not keep_vel then
				anchor_zero_vel_state.mover = out_state.mover
				anchor_zero_vel_state.is_veh = out_state.is_veh
				anchor_zero_vel_state.model_u32 = out_state.model_u32
				anchor_zero_vel_state.px, anchor_zero_vel_state.py, anchor_zero_vel_state.pz = out_state.px, out_state.py, out_state.pz
				anchor_zero_vel_state.qx, anchor_zero_vel_state.qy, anchor_zero_vel_state.qz, anchor_zero_vel_state.qw = out_state.qx, out_state.qy, out_state.qz, out_state.qw
				anchor_zero_vel_state.heading = out_state.heading
				anchor_zero_vel_state.vx, anchor_zero_vel_state.vy, anchor_zero_vel_state.vz = 0.0, 0.0, 0.0
				anchor_zero_vel_state.wx, anchor_zero_vel_state.wy, anchor_zero_vel_state.wz = 0.0, 0.0, 0.0
				anchor_zero_vel_state.clock_valid = out_state.clock_valid
				anchor_zero_vel_state.clock_h, anchor_zero_vel_state.clock_m, anchor_zero_vel_state.clock_s = out_state.clock_h, out_state.clock_m, out_state.clock_s
				anchor_zero_vel_state.clock_day, anchor_zero_vel_state.clock_mon, anchor_zero_vel_state.clock_yr = out_state.clock_day, out_state.clock_mon, out_state.clock_yr
				anchor_zero_vel_state.is_discont, anchor_zero_vel_state.used_lerp = out_state.is_discont, out_state.used_lerp
				anchor_state = anchor_zero_vel_state
			end
			pcall(timestop_ref.update_anchor, timestop_ref, anchor_state)
		else
			if self.self_mover ~= nil and natives.valid_entity(self.self_mover) and model_matches(self.self_mover, self.self_model_u32) then
				if keep_vel then
					pcall(natives.set_mover_velocity, self.self_mover, self.self_is_veh, out_state.vx, out_state.vy, out_state.vz, out_state.wx, out_state.wy, out_state.wz)
				else
					pcall(natives.set_mover_velocity, self.self_mover, self.self_is_veh, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
				end
			end
			for sid = 1, MAX_WORLD do
				local ev = world_exit_vel[sid]
				if ev.valid and ev.handle ~= nil and ev.handle ~= self.self_mover then
					if rb:world_match(sid, ev.gen, ev.model_u32, ev.handle) and natives.valid_entity(ev.handle) and model_matches(ev.handle, ev.model_u32) then
						pcall(natives.set_mover_velocity, ev.handle, ev.ent_kind == ENT_KIND_VEH, ev.vx, ev.vy, ev.vz, ev.wx, ev.wy, ev.wz)
					end
				end
				ev.valid, ev.handle = false, nil
			end
		end
		for sid = 1, MAX_WORLD do world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil end
		self.active, self.world_clamped_oldest = false, false
		reset_prev_quats(); reset_sparse_caches()
		return true, out_state
	end

	function self:force_cleanup()
		local was_active = self.active
		local self_mut_active = active_mutated[1].active
		local self_mut_handle = active_mutated[1].handle
		pcall(restore_all_mut, false)
		for sid = 1, MAX_WORLD do
			world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil
		end
		if (was_active or self_mut_active) and self.self_mover ~= nil and self.self_mover ~= self_mut_handle then
			pcall(safe_restore_handle, self.self_mover, self.self_model_u32, false, true, self.self_is_veh, not self.self_is_veh, true, self.self_is_veh, not self.self_is_veh, false)
		end
		self.active, self.world_clamped_oldest = false, false
		reset_prev_quats(); reset_sparse_caches()
	end

	return self
end

return M
