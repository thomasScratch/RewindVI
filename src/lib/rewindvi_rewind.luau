--!nonstrict
-- rewindvi_rewind.luau — Unified pure-Luau rewind engine modeled on Tenet-VI's Timeline/playback algorithms.
-- Clean-room Luau implementation using ViceHook natives ONLY (zero memory hooks, zero GPL-3.0 code, zero HX dupes).
-- Single unified world+player timeline via rewindvi_ringbuf (no rewind_mode / world_stream_enabled split).
-- UTF-8 without BOM.

local M = {}

local K_GONE = 1.0
local K_STARTUP_SETTLE_S = 4.0
local K_MIN_ENTER_SPAN_S = 0.2
local K_TELEPORT_RESET_M = 100.0
local K_MAX_DT = 0.1
local K_SCAN_INTERVAL_S = 0.40
local K_DEFAULT_SCAN_RADIUS = 120.0
local K_MIN_SCAN_RADIUS = 20.0
local K_MAX_SCAN_RADIUS = 250.0
local K_DEFAULT_MAX_PER_KIND = 48
local K_HARD_MAX_PER_KIND = 64
local K_MAX_TOTAL_TRACKED = 96
local K_HEAP_SOFT_KB = 8192.0
local K_HEAP_HARD_KB = 11264.0
local K_RESET_LOG_THROTTLE_S = 2.0
local K_LOADOUT_INTERVAL_S = 0.05
local K_MOMENT_INTERVAL_S = 0.25
local K_TRIM_INTERVAL_S = 0.50
local K_DMG_CACHE_INTERVAL_S = 0.25
local K_SAMPLE_CLOSE_DIST = 45.0
local K_SAMPLE_MID_DIST = 100.0
local K_SAMPLE_FAR_DIST = 200.0
local K_SAMPLE_CLOSE_S = 0.05
local K_SAMPLE_MID_S = 0.12
local K_SAMPLE_FAR_S = 0.30
local K_SAMPLE_REST_S = 0.40
local K_BUDGET_OBJ_MS = 1.0
local K_BUDGET_CLOSE_MS = 1.0
local K_BUDGET_FAR_MIN_MS = 1.0
local K_FALLBACK_PASS_CAP = 64
local K_MAX_SEEN_AMMO = 24
local K_COMBO_LOADOUT_CLAMP_S = 0.05
local K_REWIND_TIME_SCALE = 0.1
local K_STRIDE_MID_DIST = 80.0
local K_STRIDE_FAR_DIST = 130.0
local K_MAX_FIX_TRIES = 20
local K_MAX_REVIVE_TRIES = 20
local K_MAX_SEAT_TRIES = 20
local K_FIRE_RADIUS_LARGE = 15.0
local K_FIRE_RADIUS_EXIT = 5.0
local K_FIRE_DEDUPE_M = 1.0
local K_MAX_PUT_OUT = 64
local K_DECAL_REVIVE_RADIUS = 2.0
local K_DOOR_EPS = 0.03
local K_POS_EPS = 0.01
local K_ROT_EPS = 0.005
local K_WANTED_POLL_S = 0.1
local K_PUSH_DURATION_S = 0.15
local K_START_DURATION_S = 1.5
local K_START_INTERVAL_S = 0.2
local K_DEAF_DURATION_S = 0.4
local K_CALM_DURATION_S = 1.0
local K_DEFAULT_MAX_WANTED = 5
local K_CAM_EASE_OUT_MS = 700
local K_DEFAULT_SCRIPTED_CAM = 0x019286A9
local K_WEAPON_UNARMED = 0xA2719263
local K_DRIVE_STYLE_VI = 0x104083
local K_MAX_TYRE_IDX = 7
local K_MAX_DOOR_IDX = 7
local K_MAX_DOOR_ANGLE_IDX = 5
local K_MAX_WIN_IDX = 7
local K_HP_MIN_VALID = -4000.0
local K_HP_MAX_VALID = 10000.0
local K_DENORMAL_EPS = 1e-6
local K_ENT_TYPE_PED = 1
local K_ENT_TYPE_VEH = 2
local K_ENT_TYPE_OBJ = 3
local K_WANDER_RADIUS = 10.0
local K_WANDER_LENGTH = 10
local K_DRIVE_WANDER_SPEED = 15.0
local K_DEFAULT_FOV = 50.0
local K_CAM_NEAR_CLIP = 0.1

local band, bor, lshift = bit32.band, bit32.bor, bit32.lshift
local m_abs, m_clamp, m_floor, m_max, m_min, m_sqrt = math.abs, math.clamp, math.floor, math.max, math.min, math.sqrt
local m_pi, m_deg, m_rad = math.pi, math.deg, math.rad
local TWO_PI = 2.0 * m_pi
local b_create, b_writeu8, b_readu32, b_writeu32, b_tostring = buffer.create, buffer.writeu8, buffer.readu32, buffer.writeu32, buffer.tostring
local s_byte = string.byte

local HEX_LUT = table.create(256, -1)
for c = 48, 57 do HEX_LUT[c + 1] = c - 48 end
for c = 65, 70 do HEX_LUT[c + 1] = c - 55 end
for c = 97, 102 do HEX_LUT[c + 1] = c - 87 end

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function safe_num(x: any, fallback: number): number
	if is_finite(x) then
		return x
	end
	return fallback
end

local function wrap_rad(a: number): number
	if not is_finite(a) then
		return 0.0
	end
	return ((a + m_pi) % TWO_PI) - m_pi
end

local function dist3(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = bx - ax, by - ay, bz - az
	return m_sqrt(dx * dx + dy * dy + dz * dz)
end

local function dist3_sq(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = bx - ax, by - ay, bz - az
	return dx * dx + dy * dy + dz * dz
end

local function same_transform(
	ax: number, ay: number, az: number, arx: number, ary: number, arz: number,
	bx: number, by: number, bz: number, brx: number, bry: number, brz: number
): boolean
	return m_abs(bx - ax) < K_POS_EPS
		and m_abs(by - ay) < K_POS_EPS
		and m_abs(bz - az) < K_POS_EPS
		and m_abs(wrap_rad(brx - arx)) < K_ROT_EPS
		and m_abs(wrap_rad(bry - ary)) < K_ROT_EPS
		and m_abs(wrap_rad(brz - arz)) < K_ROT_EPS
end

local function expected_ent_type(kind: string): number
	if kind == "veh" then
		return K_ENT_TYPE_VEH
	elseif kind == "obj" then
		return K_ENT_TYPE_OBJ
	end
	return K_ENT_TYPE_PED
end

local function copy_damage(d: any): any
	if d == nil then
		return nil
	end
	local da = {}
	if type(d.door_angles) == "table" then
		for i = 0, K_MAX_DOOR_ANGLE_IDX do
			da[i] = safe_num(d.door_angles[i], 0.0)
		end
	end
	local sw = {}
	if type(d.switches) == "table" then
		sw.engine = d.switches.engine == true
		sw.siren = d.switches.siren == true
		sw.alarm = d.switches.alarm == true
		sw.lock = if is_finite(d.switches.lock) then m_floor(d.switches.lock) else nil
	end
	return {
		body = safe_num(d.body, 0.0),
		engine = safe_num(d.engine, 0.0),
		tank = safe_num(d.tank, 0.0),
		dirt = safe_num(d.dirt, 0.0),
		health = safe_num(d.health, 0.0),
		tyres = if is_finite(d.tyres) then m_floor(d.tyres) else 0,
		doors = if is_finite(d.doors) then m_floor(d.doors) else 0,
		windows = if is_finite(d.windows) then m_floor(d.windows) else 0,
		broken_parts = if is_finite(d.broken_parts) then m_floor(d.broken_parts) else 0,
		loosen_parts = safe_num(d.loosen_parts, 1.0),
		dead = d.dead == true,
		door_angles = da,
		switches = sw,
		has_body = d.has_body == true,
		has_engine = d.has_engine == true,
		has_tank = d.has_tank == true,
		has_health = d.has_health == true,
		has_dirt = d.has_dirt == true,
	}
end

local function detect_health_scale(peak: number): number
	return if is_finite(peak) and peak > 2.0 then 1000.0 else 1.0
end

local repair_scratch = {
	any = false,
	whole = false,
	scale = 1.0,
	fix_tyres = 0,
	rebreak_tyres = 0,
	rebreak_doors = 0,
	rebreak_windows = 0,
}

local function fallback_repair_for(then_s: any, now_s: any): any
	local peak = m_max(
		safe_num(then_s and then_s.engine, 0.0),
		safe_num(now_s and now_s.engine, 0.0),
		safe_num(then_s and then_s.body, 0.0),
		safe_num(now_s and now_s.body, 0.0),
		safe_num(then_s and then_s.tank, 0.0),
		safe_num(now_s and now_s.tank, 0.0)
	)
	local scale = detect_health_scale(peak)
	local out = repair_scratch
	out.any = false
	out.whole = false
	out.scale = scale
	out.fix_tyres = 0
	out.rebreak_tyres = 0
	out.rebreak_doors = 0
	out.rebreak_windows = 0
	if then_s == nil or now_s == nil or then_s.dead == true then
		return out
	end
	local t_tyres = if is_finite(then_s.tyres) then m_floor(then_s.tyres) else 0
	local n_tyres = if is_finite(now_s.tyres) then m_floor(now_s.tyres) else 0
	local t_doors = if is_finite(then_s.doors) then m_floor(then_s.doors) else 0
	local n_doors = if is_finite(now_s.doors) then m_floor(now_s.doors) else 0
	local t_wins = if is_finite(then_s.windows) then m_floor(then_s.windows) else 0
	local n_wins = if is_finite(now_s.windows) then m_floor(now_s.windows) else 0
	local new_tyres = band(n_tyres, bit32.bnot(t_tyres))
	local new_doors = band(n_doors, bit32.bnot(t_doors))
	local new_wins = band(n_wins, bit32.bnot(t_wins))
	local bp_up = is_finite(then_s.broken_parts) and is_finite(now_s.broken_parts) and now_s.broken_parts > then_s.broken_parts
	local loosen_dropped = is_finite(then_s.loosen_parts) and is_finite(now_s.loosen_parts) and (then_s.loosen_parts - now_s.loosen_parts) > 0.01
	local lost = (safe_num(then_s.body, 0.0) - safe_num(now_s.body, 0.0)) / scale
	local before = (scale - safe_num(then_s.body, scale)) / scale
	local eng_drop = (safe_num(then_s.engine, 0.0) - safe_num(now_s.engine, 0.0)) / scale
	local tank_drop = (safe_num(then_s.tank, 0.0) - safe_num(now_s.tank, 0.0)) / scale
	local whole = (now_s.dead == true) or (new_doors ~= 0) or (new_wins ~= 0) or bp_up or loosen_dropped or (lost > 0.01 and lost >= before)
	out.whole = whole
	out.any = whole or (new_tyres ~= 0) or (lost > 0.01) or (eng_drop > 0.01) or (tank_drop > 0.01)
	if whole then
		out.rebreak_tyres, out.rebreak_doors, out.rebreak_windows = t_tyres, t_doors, t_wins
	else
		out.fix_tyres = new_tyres
	end
	return out
end

local function make_out_state()
	return {
		mover = nil, is_veh = false, model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0,
		qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0,
		heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0,
		wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0,
		clock_day = 1, clock_mon = 0, clock_yr = 2026,
		is_discont = false, used_lerp = false,
	}
end

local function fill_zero_vel_copy(dst: any, src: any)
	dst.mover, dst.is_veh, dst.model_u32 = src.mover, src.is_veh, src.model_u32
	dst.px, dst.py, dst.pz = src.px, src.py, src.pz
	dst.qx, dst.qy, dst.qz, dst.qw = src.qx, src.qy, src.qz, src.qw
	dst.heading = src.heading
	dst.vx, dst.vy, dst.vz = 0.0, 0.0, 0.0
	dst.wx, dst.wy, dst.wz = 0.0, 0.0, 0.0
	dst.clock_valid = src.clock_valid
	dst.clock_h, dst.clock_m, dst.clock_s = src.clock_h, src.clock_m, src.clock_s
	dst.clock_day, dst.clock_mon, dst.clock_yr = src.clock_day, src.clock_mon, src.clock_yr
	dst.is_discont, dst.used_lerp = src.is_discont, src.used_lerp
end

function M.new(deps: any)
	assert(type(deps) == "table", "rewindvi_rewind.new: deps table required")
	local natives = deps.natives
	local math3d = deps.math3d
	local timeline = deps.ringbuf
	assert(natives ~= nil and timeline ~= nil, "rewindvi_rewind.new: natives and ringbuf required")
	local cfg = deps.cfg or {}
	local log_fn = deps.log
	local on_world_scan = deps.on_world_scan
	local yield_frame = deps.yield_frame
	local H = natives.H or {}
	local cal = natives.cal or {}

	local speeds = (type(cfg.rewind_speeds) == "table" and #cfg.rewind_speeds > 0) and cfg.rewind_speeds or { 0.5, 1.0, 2.0, 4.0 }
	local speed_idx = m_clamp(m_floor(safe_num(cfg.rewind_speed_idx, 2)), 1, #speeds)

	local has_os_clock = type(os) == "table" and type(os.clock) == "function"
	local function wall_ms(): number
		if not has_os_clock then
			return -1.0
		end
		local ok, t = pcall(os.clock)
		if ok and is_finite(t) then
			return t * 1000.0
		end
		return -1.0
	end

	local _cg_fn: any = if type(getfenv) == "function" then (getfenv(0) :: any).collectgarbage else nil
	local has_gc = (type(_cg_fn) == "function")
	local has_gcinfo = (type(gcinfo) == "function")
	local function heap_kb(): number
		if has_gc then
			local ok, kb = pcall(_cg_fn, "count")
			if ok and is_finite(kb) then
				return kb
			end
		end
		if has_gcinfo then
			local ok, kb = pcall(gcinfo)
			if ok and is_finite(kb) then
				return kb
			end
		end
		return 0.0
	end

	local function step_gc()
		if has_gc then
			pcall(_cg_fn, "step", 64)
		end
	end

	local ringbuf_mod = deps.ringbuf_mod
	if ringbuf_mod == nil then
		local ok1, m1 = pcall(require, "rewindvi_ringbuf")
		if ok1 and type(m1) == "table" then
			ringbuf_mod = m1
		else
			local ok2, m2 = pcall(require, "./rewindvi_ringbuf")
			if ok2 and type(m2) == "table" then
				ringbuf_mod = m2
			end
		end
	end

	local function emit_log(msg: string)
		if type(log_fn) == "function" then
			pcall(log_fn, msg)
		end
	end

	local function has_native(key: string): boolean
		local hash = H[key]
		if type(hash) ~= "string" or #hash == 0 then
			return false
		end
		if type(natives.is_hash_blocked) == "function" and natives.is_hash_blocked(hash) then
			return false
		end
		return true
	end

	local function ncall(key: string, sig: string, ...: any): (boolean, any, any, any)
		local hash = H[key]
		if type(hash) ~= "string" or #hash == 0 then
			return false, nil, nil, nil
		end
		return natives.safe_call(hash, sig, ...)
	end

	local function valid_ent(h: any): boolean
		return h ~= nil and natives.valid_entity(h) == true
	end

	local function model_matches(h: any, expected_model: number): boolean
		if expected_model == 0 then
			return true
		end
		local ok_m, cur_m = natives.get_model(h)
		return ok_m == true and is_finite(cur_m) and cur_m == expected_model
	end

	local hex_buf = b_create(16)
	local wep_buf = b_create(4)

	local function decode_handle(raw: any): string?
		if type(raw) ~= "string" then
			return nil
		end
		local len = #raw
		if len == 16 then
			for i = 1, 16 do
				if s_byte(raw, i) ~= 0 then
					return raw
				end
			end
			return nil
		end
		if len ~= 32 then
			return nil
		end
		local nonzero = false
		for i = 1, 16 do
			local hi = HEX_LUT[s_byte(raw, i * 2 - 1) + 1]
			local lo = HEX_LUT[s_byte(raw, i * 2) + 1]
			if hi < 0 or lo < 0 then
				return nil
			end
			local v = lshift(hi, 4) + lo
			if v ~= 0 then
				nonzero = true
			end
			b_writeu8(hex_buf, i - 1, v)
		end
		if not nonzero then
			return nil
		end
		return b_tostring(hex_buf)
	end

	local tl_repair_for = (type(timeline.repair_for) == "function") and timeline.repair_for
		or (ringbuf_mod ~= nil and type(ringbuf_mod.repair_for) == "function" and ringbuf_mod.repair_for)
		or fallback_repair_for
	local function call_repair_for(then_s: any, now_s: any): any
		return tl_repair_for(then_s, now_s)
	end

	local tl_harder_before = (type(timeline.harder_before) == "function") and timeline.harder_before
		or (ringbuf_mod ~= nil and type(ringbuf_mod.harder_before) == "function" and ringbuf_mod.harder_before)
		or nil
	local function call_harder_before(tr: any, target_s: any, cur_dents: number): boolean
		if tl_harder_before ~= nil then
			return tl_harder_before(tr, target_s, cur_dents) == true
		end
		if tr == nil or target_s == nil or tr.samples == nil or tr.head > tr.tail then
			return false
		end
		local peak = safe_num(target_s.body, 0.0)
		for i = tr.head, tr.tail do
			local s = tr.samples[i]
			if s.t >= target_s.t then break end
			if is_finite(s.body) and s.body > peak then peak = s.body end
		end
		local scale = detect_health_scale(peak)
		local thr = m_max(0.01 * scale, m_max(0.0, cur_dents))
		for i = tr.head, tr.tail do
			local s = tr.samples[i]
			if s.t >= target_s.t then break end
			if is_finite(s.body) and (s.body - safe_num(target_s.body, 0.0)) > thr then
				return true
			end
		end
		return false
	end

	local tl_wholer_before = (type(timeline.wholer_before) == "function") and timeline.wholer_before
		or (ringbuf_mod ~= nil and type(ringbuf_mod.wholer_before) == "function" and ringbuf_mod.wholer_before)
		or nil
	local function call_wholer_before(tr: any, target_s: any): boolean
		if tl_wholer_before ~= nil then
			return tl_wholer_before(tr, target_s) == true
		end
		if tr == nil or target_s == nil or not is_finite(target_s.t) or tr.samples == nil or tr.head > tr.tail then
			return false
		end
		for i = tr.head, tr.tail do
			local s = tr.samples[i]
			if s.t >= target_s.t then
				break
			end
			if is_finite(s.broken_parts) and is_finite(target_s.broken_parts) and s.broken_parts < target_s.broken_parts then
				return true
			end
			if is_finite(s.broken_groups) and is_finite(target_s.broken_groups) and s.broken_groups < target_s.broken_groups then
				return true
			end
			if is_finite(s.loosen_parts) and is_finite(target_s.loosen_parts) and s.loosen_parts > target_s.loosen_parts + 0.01 then
				return true
			end
			if target_s.broken == true and s.broken == false then
				return true
			end
		end
		return false
	end

	local tl_is_still = (type(timeline.is_still) == "function") and timeline.is_still
		or (ringbuf_mod ~= nil and type(ringbuf_mod.is_still) == "function" and ringbuf_mod.is_still)
		or nil
	local function call_is_still(s: any): boolean
		if tl_is_still ~= nil then
			return tl_is_still(s) == true
		end
		if s == nil then return true end
		local vx, vy, vz = safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0)
		return (vx * vx + vy * vy + vz * vz) < 0.0025
	end

	local function read_rot_rad(ent: any): (boolean, number, number, number)
		local ok_r, rx, ry, rz = natives.get_rotation(ent, 2)
		if not (ok_r and is_finite(rx) and is_finite(ry) and is_finite(rz)) then
			return false, 0.0, 0.0, 0.0
		end
		if cal.rot_is_deg == true then
			return true, m_rad(rx), m_rad(ry), m_rad(rz)
		end
		return true, rx, ry, rz
	end

	local function write_rot_rad(ent: any, rx: number, ry: number, rz: number)
		if not (is_finite(rx) and is_finite(ry) and is_finite(rz)) then
			return
		end
		if cal.rot_is_deg == true then
			natives.set_rotation(ent, m_deg(rx), m_deg(ry), m_deg(rz), 2, true)
		else
			natives.set_rotation(ent, rx, ry, rz, 2, true)
		end
	end

	local function read_health_guarded(key: string, veh: any, cal_key: string?): (boolean, number)
		local mode = (cal_key ~= nil) and cal[cal_key] or false
		if mode == true then
			local ok_i, vi = ncall(key, "h->i32", veh)
			if not ok_i or not is_finite(vi) then
				return false, 0.0
			end
			if m_abs(vi) > 100000 then
				if cal_key ~= nil then cal[cal_key] = false end
				local ok_f, vf = ncall(key, "h->f32", veh)
				if not ok_f or not is_finite(vf) or vf < K_HP_MIN_VALID or vf > K_HP_MAX_VALID then
					return false, 0.0
				end
				if vf ~= 0.0 and m_abs(vf) < K_DENORMAL_EPS then
					return false, 0.0
				end
				return true, vf
			end
			if vi < K_HP_MIN_VALID or vi > K_HP_MAX_VALID then
				return false, 0.0
			end
			return true, vi
		end
		local ok_f, vf = ncall(key, "h->f32", veh)
		if not ok_f or not is_finite(vf) then
			return false, 0.0
		end
		if vf ~= 0.0 and m_abs(vf) < K_DENORMAL_EPS then
			if cal_key ~= nil then
				local ok_i, vi = ncall(key, "h->i32", veh)
				if ok_i and is_finite(vi) and vi >= K_HP_MIN_VALID and vi <= K_HP_MAX_VALID then
					cal[cal_key] = true
					return true, vi
				end
			end
			return false, 0.0
		end
		if vf < K_HP_MIN_VALID or vf > K_HP_MAX_VALID then
			return false, 0.0
		end
		return true, vf
	end

	local function get_ped_vehicle_checked(ped: any): any
		local v = natives.get_vehicle_using(ped)
		if v ~= nil and valid_ent(v) then
			return v
		end
		return nil
	end

	local function find_ped_seat(ped: any, veh: any): number
		if veh == nil or not has_native("GET_PED_IN_VEHICLE_SEAT") then
			return -1
		end
		for seat = -1, 6 do
			local ok_s, occ = ncall("GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, seat)
			if ok_s and occ == ped then
				return seat
			end
		end
		return -1
	end

	local function is_entity_frozen_live(ent: any): boolean
		if not has_native("_IS_ENTITY_FROZEN") then
			return false
		end
		local ok_f, fz = ncall("_IS_ENTITY_FROZEN", "h->b", ent)
		return ok_f and fz == true
	end

	local function read_entity_type(ent: any): number?
		if has_native("GET_ENTITY_TYPE") then
			local ok_t, tid = ncall("GET_ENTITY_TYPE", "h->u32", ent)
			if ok_t and is_finite(tid) and tid >= 1 and tid <= 3 then
				return m_floor(tid)
			end
		end
		if has_native("IS_ENTITY_A_VEHICLE") then
			local ok_v, is_v = ncall("IS_ENTITY_A_VEHICLE", "h->b", ent)
			if ok_v and is_v == true then return K_ENT_TYPE_VEH end
		end
		if has_native("IS_ENTITY_A_PED") then
			local ok_p, is_p = ncall("IS_ENTITY_A_PED", "h->b", ent)
			if ok_p and is_p == true then return K_ENT_TYPE_PED end
		end
		if has_native("IS_ENTITY_AN_OBJECT") then
			local ok_o, is_o = ncall("IS_ENTITY_AN_OBJECT", "h->b", ent)
			if ok_o and is_o == true then return K_ENT_TYPE_OBJ end
		end
		return nil
	end

	local function is_dead_live(ent: any, kind: string): boolean
		if kind == "ped" and has_native("IS_PED_DEAD_OR_DYING") then
			local ok_d, d = ncall("IS_PED_DEAD_OR_DYING", "h,b->b", ent, true)
			if ok_d then
				return d == true
			end
		end
		return natives.is_dead(ent) == true
	end

	local function screen_faded_out(): boolean
		if not has_native("IS_SCREEN_FADED_OUT") then
			return false
		end
		local ok_f, faded = ncall("IS_SCREEN_FADED_OUT", "->b")
		return ok_f and faded == true
	end

	local function read_tyres_mask(veh: any): number
		local mask = 0
		local ok_any, any_burst = ncall("IS_VEHICLE_ANY_TYRE_BURST", "h->b", veh)
		if not (ok_any and any_burst == false) then
			for w = 0, K_MAX_TYRE_IDX do
				local ok_t, burst = ncall("IS_VEHICLE_TYRE_BURST", "h,i32,b->b", veh, w, false)
				if ok_t and burst == true then
					mask = bor(mask, lshift(1, w))
				end
			end
		end
		return mask
	end

	local self = {
		enabled = (cfg.rewind_enabled ~= false),
		rewinding = false,
		active = false,
		t_cursor = 0.0,
		t_clock = 0.0,
		t_began = 0.0,
		speed_idx = speed_idx,
		self_ped = nil :: any,
		self_mover = nil :: any,
		self_is_veh = false,
		self_model = 0,
		player_ped = nil :: any,
		player_model = 0,
		seat_now = nil :: any,
		combo_clamp_t = 0.0,
		script_cam = nil :: any,
		cam_active = false,
		last_used_lerp = false,
		last_is_discont = false,
		world_no_source_logged = false,
	}

	local has_last_pos = false
	local last_px, last_py, last_pz = 0.0, 0.0, 0.0
	local last_loadout_t = -1e9
	local last_moment_t = -1e9
	local last_scan_t = -1e9
	local last_trim_t = -1e9
	local world_scan_seq = 0
	local world_last_recv_seq = 0
	local far_turn = 1
	local frame_idx = 0
	local wanted_poll_acc = K_WANTED_POLL_S
	local post_exit_t = 0.0
	local deaf_until = 0.0
	local calm_until = 0.0
	local calm_active = false
	local saved_max_wanted: number? = nil
	local last_target_stars = -1

	local last_player_veh: any = nil
	local tracked: { [any]: any } = {}
	local tracked_list: { any } = {}
	local wheels_protected: { [any]: boolean } = {}
	local dmg_cache: { [any]: any } = {}
	local seen_ammo_types: { number } = {}
	local seen_ammo_set: { [number]: boolean } = {}

	if type(cfg.ammo_types) == "table" then
		for i = 1, #cfg.ammo_types do
			local at = cfg.ammo_types[i]
			if is_finite(at) and at ~= 0 and not seen_ammo_set[at] and #seen_ammo_types < K_MAX_SEEN_AMMO then
				seen_ammo_set[at] = true
				seen_ammo_types[#seen_ammo_types + 1] = at
			end
		end
	end

	local active_list: { any } = {}
	local whole: { [any]: boolean } = {}
	local put_out: { any } = {}
	local deaf: { [any]: any } = {}
	local push_queue: { any } = {}
	local start_queue: { any } = {}

	-- Pre-allocated zero-alloc scratch tables for hot record/apply/exit loops (distinct roles -> zero aliasing).
	local rec_sample: any = {}
	local rec_door_angles: { [number]: number } = { [0] = 0.0, [1] = 0.0, [2] = 0.0, [3] = 0.0, [4] = 0.0, [5] = 0.0 }
	local rec_switches: any = { engine = false, siren = false, alarm = false, lock = nil }
	local rec_shot: any = { t = 0.0, px = 0.0, py = 0.0, pz = 0.0, rx = 0.0, ry = 0.0, rz = 0.0, fov = K_DEFAULT_FOV }
	local rec_ammo: { [number]: number } = {}
	local rec_loadout: any = { t = 0.0, weapon = 0, ammo = rec_ammo, clip = nil }
	local rec_moment: any = { t = 0.0, h = nil, m = nil, s = nil, day = nil, month = nil, year = nil, stars = nil, score = nil }
	local apply_player_out: any = {}
	local apply_ent_out: any = {}
	local apply_veh_out: any = {}
	local exit_ped_out: any = {}
	local exit_veh_out: any = {}
	local exit_obj_out: any = {}
	local look_back_out: any = {}
	local shot_out: any = {}
	local lo_out: any = { ammo = {} }
	local mom_out: any = {}
	local pinned_keys: { [any]: boolean } = {}
	local pass_objs: { any } = {}
	local pass_close: { any } = {}
	local pass_far: { any } = {}
	local pass_stale: { any } = {}
	local prune_stale: { any } = {}
	local ingest_pool: { any } = {}
	local ingest_cands: { any } = {}
	local enter_veh_entries: { any } = {}
	local enter_obj_entries: { any } = {}
	local enter_ped_entries: { any } = {}
	local exit_veh_entries: { any } = {}
	local last_reset_log_reason = ""
	local last_reset_log_s = -1e9

	local function max_total_tracked(): number
		local h = (type(timeline.get_horizon_s) == "function") and timeline:get_horizon_s() or 15.0
		if h > 40.0 then
			return 48
		elseif h > 20.0 then
			return 64
		end
		return K_MAX_TOTAL_TRACKED
	end

	local function prune_side_maps(player_ped: any?, cur_veh: any?)
		table.clear(prune_stale)
		local sn = 0
		for h in dmg_cache do
			if h ~= cur_veh and tracked[h] == nil and not timeline:has(h) then
				sn += 1
				prune_stale[sn] = h
			end
		end
		for i = 1, sn do
			dmg_cache[prune_stale[i]] = nil
		end

		table.clear(prune_stale)
		sn = 0
		for h in wheels_protected do
			if h ~= cur_veh and tracked[h] == nil and not timeline:has(h) then
				sn += 1
				prune_stale[sn] = h
			end
		end
		for i = 1, sn do
			wheels_protected[prune_stale[i]] = nil
		end

		table.clear(prune_stale)
		sn = 0
		for h in tracked do
			if h ~= player_ped and h ~= cur_veh and not valid_ent(h) then
				sn += 1
				prune_stale[sn] = h
			end
		end
		if sn > 0 then
			for i = 1, sn do
				local h = prune_stale[i]
				tracked[h] = nil
				if not timeline:has(h) then
					dmg_cache[h] = nil
					wheels_protected[h] = nil
				end
			end
			table.clear(tracked_list)
			local tn = 0
			for _, info in tracked do
				tn += 1
				tracked_list[tn] = info
			end
		end
	end

	local function cap_tracked_list()
		local cap = max_total_tracked()
		if #tracked_list <= cap then
			return
		end
		table.sort(tracked_list, function(a, b)
			local a_obj = (a.kind == "obj") and 1 or 0
			local b_obj = (b.kind == "obj") and 1 or 0
			if a_obj ~= b_obj then
				return a_obj > b_obj
			end
			return safe_num(a.dist, 0.0) < safe_num(b.dist, 0.0)
		end)
		for i = cap + 1, #tracked_list do
			local info = tracked_list[i]
			tracked[info.handle] = nil
			if not timeline:has(info.handle) then
				dmg_cache[info.handle] = nil
				wheels_protected[info.handle] = nil
			end
			tracked_list[i] = nil
		end
	end

	local out_state = make_out_state()
	local zero_vel_state = make_out_state()
	self.out_state = out_state

	local hud_stats = {
		rewinding = false,
		t_clock = 0.0,
		t_cursor = 0.0,
		cursor_age_s = 0.0,
		buffer_span_s = 0.0,
		horizon_s = 15.0,
		player_samples = 0,
		world_tracks = 0,
		total_samples = 0,
		active_count = 0,
		speed_idx = speed_idx,
		speed_mult = speeds[speed_idx],
		tracked_count = 0,
		deaf_count = 0,
		push_queue_count = 0,
		start_queue_count = 0,
		calm_active = false,
		cam_active = false,
	}

	local function protect_wheels_once(veh: any)
		if veh == nil or wheels_protected[veh] then
			return
		end
		wheels_protected[veh] = true
		ncall("SET_VEHICLE_WHEELS_CAN_BREAK", "h,b->", veh, false)
	end

	local function rebuild_tracked_list()
		table.clear(tracked_list)
		local n = 0
		for _, info in tracked do
			n += 1
			tracked_list[n] = info
		end
	end

	local function track_ammo_type(hash_u32: number)
		if not is_finite(hash_u32) or hash_u32 == 0 or hash_u32 == K_WEAPON_UNARMED then
			return
		end
		if seen_ammo_set[hash_u32] or #seen_ammo_types >= K_MAX_SEEN_AMMO then
			return
		end
		seen_ammo_set[hash_u32] = true
		seen_ammo_types[#seen_ammo_types + 1] = hash_u32
	end

	local function put_out_fire(x: number, y: number, z: number, radius: number)
		if not (is_finite(x) and is_finite(y) and is_finite(z)) then
			return
		end
		for i = 1, #put_out do
			local p = put_out[i]
			if dist3_sq(x, y, z, p.x, p.y, p.z) <= K_FIRE_DEDUPE_M * K_FIRE_DEDUPE_M then
				return
			end
		end
		if #put_out < K_MAX_PUT_OUT then
			put_out[#put_out + 1] = { x = x, y = y, z = z, r = radius }
		end
		ncall("STOP_FIRE_IN_RANGE", "v3,f32->", x, y, z, radius)
	end

	local function read_veh_damage(veh: any, t_now: number, force_full: boolean): any
		local cache = dmg_cache[veh]
		if cache == nil then
			cache = {
				valid = false,
				bucket = -1,
				data = copy_damage({}),
			}
			dmg_cache[veh] = cache
		end
		local prev = cache.data
		local bh_ok, bh = read_health_guarded("GET_VEHICLE_BODY_HEALTH", veh, nil)
		local eh_ok, eh = read_health_guarded("GET_VEHICLE_ENGINE_HEALTH", veh, "eng_hp_is_int")
		local th_ok, th = read_health_guarded("GET_VEHICLE_PETROL_TANK_HEALTH", veh, "petrol_hp_is_int")
		local bp_ok, bp = ncall("GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS", "h->i32", veh)
		local lp_ok, lp = ncall("GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS", "h->f32", veh)
		local hp_ok, hp = natives.get_health(veh)
		local dead = is_dead_live(veh, "veh")

		local body = bh_ok and bh or prev.body
		local engine = eh_ok and eh or prev.engine
		local tank = th_ok and th or prev.tank
		local broken_parts = (bp_ok and is_finite(bp) and bp >= 0) and m_floor(bp) or prev.broken_parts
		local loosen_parts = (lp_ok and is_finite(lp)) and lp or prev.loosen_parts
		local health = (hp_ok and is_finite(hp)) and hp or prev.health
		local bucket = m_floor(t_now / K_DMG_CACHE_INTERVAL_S)

		local need_full = force_full
			or (not cache.valid)
			or (bucket ~= cache.bucket)
			or (dead ~= prev.dead)
			or (m_abs(body - prev.body) > 0.01)
			or (broken_parts ~= prev.broken_parts)
			or (m_abs(loosen_parts - prev.loosen_parts) > 0.01)

		local door_angles = prev.door_angles
		local switches = prev.switches

		if need_full then
			local tyres = read_tyres_mask(veh)
			local ok_nd, ndoors = ncall("GET_NUMBER_OF_VEHICLE_DOORS", "h->i32", veh)
			local d_lim = (ok_nd and is_finite(ndoors) and ndoors > 0) and m_max(K_MAX_DOOR_ANGLE_IDX, m_min(K_MAX_DOOR_IDX, m_floor(ndoors) - 1)) or K_MAX_DOOR_ANGLE_IDX
			local doors = 0
			for d = 0, K_MAX_DOOR_ANGLE_IDX do
				door_angles[d] = 0.0
			end
			for d = 0, d_lim do
				local ok_db, db = ncall("IS_VEHICLE_DOOR_BROKEN", "h,i32->b", veh, d)
				if ok_db and db == true then
					doors = bor(doors, lshift(1, d))
				end
				if d <= K_MAX_DOOR_ANGLE_IDX then
					local ok_da, da = ncall("GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", veh, d)
					if ok_da and is_finite(da) then
						door_angles[d] = m_clamp(da, 0.0, 1.0)
					end
				end
			end
			local windows = 0
			local ok_aw, all_win = ncall("ARE_ALL_VEHICLE_WINDOWS_INTACT", "h->b", veh)
			if not (ok_aw and all_win == true) then
				for wi = 0, K_MAX_WIN_IDX do
					local ok_wi, intact = ncall("IS_VEHICLE_WINDOW_INTACT", "h,i32->b", veh, wi)
					if ok_wi and intact == false then
						windows = bor(windows, lshift(1, wi))
					end
				end
			end
			local ok_dt, dt_val = ncall("GET_VEHICLE_DIRT_LEVEL", "h->f32", veh)
			if ok_dt and is_finite(dt_val) then
				prev.dirt = m_clamp(dt_val, 0.0, 15.0)
				prev.has_dirt = true
			end
			local ok_er, eng_on = ncall("GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", veh)
			local ok_sr, siren_on = ncall("IS_VEHICLE_SIREN_ON", "h->b", veh)
			local ok_al, alarm_on = ncall("IS_VEHICLE_ALARM_ACTIVATED", "h->b", veh)
			local ok_lk, lock_st = ncall("GET_VEHICLE_DOOR_LOCK_STATUS", "h->i32", veh)
			switches.engine = ok_er and eng_on == true or false
			switches.siren = ok_sr and siren_on == true or false
			switches.alarm = ok_al and alarm_on == true or false
			switches.lock = (ok_lk and is_finite(lock_st)) and m_floor(lock_st) or nil
			prev.tyres = tyres
			prev.doors = doors
			prev.windows = windows
			cache.valid = true
			cache.bucket = bucket
		end

		-- Mutate cache.data in place (zero per-tick table allocation!).
		prev.body = body
		prev.engine = engine
		prev.tank = tank
		prev.health = health
		prev.broken_parts = broken_parts
		prev.loosen_parts = loosen_parts
		prev.dead = dead
		prev.has_body = bh_ok or prev.has_body
		prev.has_engine = eh_ok or prev.has_engine
		prev.has_tank = th_ok or prev.has_tank
		prev.has_health = hp_ok or prev.has_health
		return prev
	end

	local function build_sample(ent: any, kind: string, model_u32: number, t_now: number, is_player: boolean, veh_override: any?, force_full_dmg: boolean?, is_player_veh: boolean?): any
		local ok_p, px, py, pz = natives.get_coords(ent, true)
		if not ok_p then
			return nil
		end
		local ok_r, rx, ry, rz = read_rot_rad(ent)
		if not ok_r then
			rx, ry, rz = 0.0, 0.0, 0.0
		end
		local s = rec_sample
		s.t = t_now
		s.kind = is_player and "player" or kind
		s.model = model_u32
		s.px, s.py, s.pz = px, py, pz
		s.rx, s.ry, s.rz = rx, ry, rz
		s.is_veh = (kind == "veh")
		s.is_obj = (kind == "obj")
		s.is_player_veh = (is_player_veh == true)
		s.dead = is_dead_live(ent, kind)
		s.health = nil
		s.body, s.engine, s.tank, s.dirt = nil, nil, nil, nil
		s.tyres, s.doors, s.windows = nil, nil, nil
		s.broken_parts, s.loosen_parts, s.broken = nil, nil, nil
		s.door_angles, s.switches, s.engine_on = nil, nil, nil
		s.has_body, s.has_engine, s.has_tank, s.has_dirt = nil, nil, nil, nil
		s.down, s.vehicle, s.seat = nil, nil, nil

		local ok_hp, hp = natives.get_health(ent)
		if ok_hp and is_finite(hp) then
			s.health = hp
		end
		if kind == "veh" then
			local dmg = read_veh_damage(ent, t_now, force_full_dmg == true)
			s.body = dmg.body
			s.engine = dmg.engine
			s.tank = dmg.tank
			s.dirt = dmg.dirt
			s.tyres = dmg.tyres
			s.doors = dmg.doors
			s.windows = dmg.windows
			s.broken_parts = dmg.broken_parts
			s.loosen_parts = dmg.loosen_parts
			s.dead = dmg.dead
			for d = 0, K_MAX_DOOR_ANGLE_IDX do
				rec_door_angles[d] = safe_num(dmg.door_angles[d], 0.0)
			end
			s.door_angles = rec_door_angles
			rec_switches.engine = dmg.switches.engine == true
			rec_switches.siren = dmg.switches.siren == true
			rec_switches.alarm = dmg.switches.alarm == true
			rec_switches.lock = dmg.switches.lock
			s.switches = rec_switches
			s.engine_on = dmg.switches.engine == true
			s.has_body = dmg.has_body
			s.has_engine = dmg.has_engine
			s.has_tank = dmg.has_tank
			s.has_dirt = dmg.has_dirt
		elseif kind == "ped" then
			s.down = natives.is_ped_ragdoll(ent) == true
			local v = (veh_override ~= nil) and veh_override or get_ped_vehicle_checked(ent)
			if v ~= nil and v ~= ent then
				s.vehicle = v
				s.seat = find_ped_seat(ent, v)
			else
				s.vehicle = nil
				s.seat = -1
			end
		elseif kind == "obj" then
			local broken = false
			if has_native("HAS_OBJECT_BEEN_BROKEN") then
				local ok_b, brk = ncall("HAS_OBJECT_BEEN_BROKEN", "h,b->b", ent, false)
				if ok_b then
					broken = brk == true
				end
			end
			s.broken = broken
			s.broken_parts = broken and 1 or 0
		end
		return s
	end

	local function record_shot(t_now: number)
		local px, py, pz, rx, ry, rz, fov = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, K_DEFAULT_FOV
		local ok_c, cx, cy, cz = ncall("GET_FINAL_RENDERED_CAM_COORD", "->v3")
		if ok_c and is_finite(cx) and is_finite(cy) and is_finite(cz) then
			px, py, pz = cx, cy, cz
		else
			local ok_gc, gx, gy, gz = natives.get_cam_coord()
			if not ok_gc then return end
			px, py, pz = gx, gy, gz
		end
		local ok_r, r0, r1, r2 = ncall("GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
		if ok_r and is_finite(r0) and is_finite(r1) and is_finite(r2) then
			rx, ry, rz = r0, r1, r2
		else
			local ok_gr, g0, g1, g2 = natives.get_cam_rot(2)
			if ok_gr then rx, ry, rz = g0, g1, g2 end
		end
		if cal.rot_is_deg == true then
			rx, ry, rz = m_rad(rx), m_rad(ry), m_rad(rz)
		end
		local ok_f, cfov = ncall("GET_FINAL_RENDERED_CAM_FOV", "->f32")
		if ok_f and is_finite(cfov) and cfov > 1.0 then
			fov = cfov
		end
		if type(timeline.push_shot) == "function" then
			rec_shot.t = t_now
			rec_shot.px, rec_shot.py, rec_shot.pz = px, py, pz
			rec_shot.rx, rec_shot.ry, rec_shot.rz = rx, ry, rz
			rec_shot.fov = fov
			timeline:push_shot(rec_shot)
		end
	end

	local function record_loadout(ped: any, t_now: number)
		local weapon = 0
		if has_native("GET_CURRENT_PED_WEAPON") then
			b_writeu32(wep_buf, 0, 0)
			local ok_w = ncall("GET_CURRENT_PED_WEAPON", "h,sbuf,i32,b->b", ped, wep_buf, 0, false)
			if ok_w then
				weapon = b_readu32(wep_buf, 0)
				track_ammo_type(weapon)
			end
		end
		table.clear(rec_ammo)
		if has_native("GET_PED_AMMO_BY_TYPE") then
			for i = 1, #seen_ammo_types do
				local at = seen_ammo_types[i]
				local ok_a, cnt = ncall("GET_PED_AMMO_BY_TYPE", "h,u32->i32", ped, at)
				if ok_a and is_finite(cnt) and cnt >= 0 then
					rec_ammo[at] = m_floor(cnt)
				end
			end
		end
		if type(timeline.push_loadout) == "function" then
			rec_loadout.t = t_now
			rec_loadout.weapon = weapon
			rec_loadout.clip = nil
			timeline:push_loadout(rec_loadout)
		end
	end

	local function record_moment(ped: any, t_now: number)
		local m = rec_moment
		m.t = t_now
		m.h, m.m, m.s = nil, nil, nil
		m.day, m.month, m.year = nil, nil, nil
		m.stars, m.score = nil, nil
		local ok_hms, ch, cm, cs = natives.get_clock_hms()
		if ok_hms then
			m.h, m.m, m.s = m_floor(ch), m_floor(cm), m_floor(cs)
		end
		local ok_dmy, cd, cmo, cy = natives.get_clock_dmy()
		if ok_dmy then
			m.day, m.month, m.year = m_floor(cd), m_floor(cmo), m_floor(cy)
		end
		local ok_wl, stars = ncall("GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
		if ok_wl and is_finite(stars) and stars >= 0 then
			m.stars = m_floor(stars)
		end
		local ok_ws, score = ncall("GET_WANTED_SCORE", "h->i32", ped)
		if ok_ws and is_finite(score) and score >= 0 then
			m.score = m_floor(score)
		end
		if type(timeline.push_moment) == "function" then
			timeline:push_moment(m)
		end
	end

	local function release_deaf_peds()
		for ent, info in deaf do
			if valid_ent(ent) and model_matches(ent, info.model) then
				ncall("SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ent, false)
			end
		end
		table.clear(deaf)
	end

	local function restore_wanted_calm(ped: any?)
		if not calm_active then
			return
		end
		local target_max = saved_max_wanted or K_DEFAULT_MAX_WANTED
		ncall("SET_MAX_WANTED_LEVEL", "i32->", target_max)
		local p = ped or self.self_ped or self.player_ped
		if p ~= nil and valid_ent(p) then
			ncall("_SET_DISABLE_PLAYER_WANTED_LEVEL", "h,b->", p, false)
		end
		calm_active = false
		saved_max_wanted = nil
	end

	local function give_view_back(destroy_cam: boolean?)
		if self.cam_active then
			ncall("RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, true, K_CAM_EASE_OUT_MS, true, false, 0)
			if self.script_cam ~= nil then
				ncall("SET_CAM_ACTIVE", "i32,b->", self.script_cam, false)
			end
			self.cam_active = false
		end
		if destroy_cam and self.script_cam ~= nil then
			ncall("DESTROY_CAM", "i32,b->", self.script_cam, false)
			self.script_cam = nil
		end
	end

	local function clear_ephemeral()
		table.clear(active_list)
		table.clear(whole)
		table.clear(put_out)
		table.clear(push_queue)
		table.clear(start_queue)
		frame_idx = 0
		wanted_poll_acc = K_WANTED_POLL_S
		last_target_stars = -1
		deaf_until = 0.0
		calm_until = 0.0
		post_exit_t = 0.0
	end

	local function apply_loadout_at(t_q: number)
		if self.self_ped == nil or not valid_ent(self.self_ped) or type(timeline.loadout_at) ~= "function" then
			return
		end
		local lo = timeline:loadout_at(t_q, lo_out)
		if lo == nil then
			return
		end
		if type(lo.ammo) == "table" and has_native("SET_PED_AMMO_BY_TYPE") then
			for at, cnt in lo.ammo do
				if is_finite(at) and is_finite(cnt) and cnt >= 0 then
					ncall("SET_PED_AMMO_BY_TYPE", "h,u32,i32,u32->", self.self_ped, m_floor(at), m_floor(cnt), 0)
				end
			end
		end
		local wep = if is_finite(lo.weapon) then m_floor(lo.weapon) else 0
		if wep == 0 or wep == K_WEAPON_UNARMED then
			ncall("_HIDE_PED_WEAPONS", "h,i32,b->", self.self_ped, 2, true)
		else
			local can_equip = true
			if has_native("HAS_PED_GOT_WEAPON") then
				local ok_h, has = ncall("HAS_PED_GOT_WEAPON", "h,u32,i32,b->b", self.self_ped, wep, 0, false)
				if ok_h and has == false then
					can_equip = false
				end
			end
			if can_equip then
				ncall("SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", self.self_ped, wep, true, 0, false, false, 0)
			end
		end
	end

	local function apply_wanted_and_clock(cursor: number, force_wanted: boolean)
		if type(timeline.moment_at) ~= "function" then
			return
		end
		local mom = timeline:moment_at(cursor, mom_out)
		if mom == nil then
			return
		end
		if is_finite(mom.h) and is_finite(mom.m) and is_finite(mom.s) then
			local ok_ch, cur_h = ncall("GET_CLOCK_HOURS", "->i32")
			if (not ok_ch) or (is_finite(cur_h) and mom.h <= cur_h) then
				natives.set_clock_time(m_floor(mom.h), m_floor(mom.m), m_floor(mom.s), false)
			end
		end
		if force_wanted or wanted_poll_acc >= K_WANTED_POLL_S then
			wanted_poll_acc = 0.0
			local target_stars = if is_finite(mom.stars) then m_max(0, m_floor(mom.stars)) else nil
			if target_stars ~= nil and self.self_ped ~= nil and valid_ent(self.self_ped) then
				last_target_stars = target_stars
				local ok_wl, live_stars = ncall("GET_PLAYER_WANTED_LEVEL", "h->i32", self.self_ped)
				local cur_stars = (ok_wl and is_finite(live_stars)) and m_floor(live_stars) or 0
				if target_stars == 0 and cur_stars > 0 then
					if not calm_active then
						local ok_mx, mx = ncall("GET_MAX_WANTED_LEVEL", "->i32")
						saved_max_wanted = (ok_mx and is_finite(mx)) and m_floor(mx) or K_DEFAULT_MAX_WANTED
						ncall("SET_MAX_WANTED_LEVEL", "i32->", 0)
						ncall("_SET_DISABLE_PLAYER_WANTED_LEVEL", "h,b->", self.self_ped, true)
						calm_active = true
					end
					ncall("CLEAR_PLAYER_WANTED_LEVEL", "h->", self.self_ped)
					ncall("CANCEL_ALL_POLICE_REPORTS", "->")
				elseif target_stars > cur_stars then
					restore_wanted_calm(self.self_ped)
					ncall("VI_RAISE_PLAYER_WANTED_LEVEL", "h,i32->", self.self_ped, target_stars)
				end
			end
		end
	end

	local function apply_camera(cursor: number, player_s: any)
		if player_s == nil then
			return
		end
		local crossed = (player_s.vehicle ~= self.seat_now)
		if not crossed and not self.cam_active then
			return
		end
		if not (has_native("CREATE_CAMERA") and has_native("RENDER_SCRIPT_CAMS") and has_native("SET_CAM_COORD") and has_native("SET_CAM_ROT")) then
			return
		end
		if not self.cam_active and has_native("IS_GAMEPLAY_CAM_RENDERING") then
			local ok_gp, gp_render = ncall("IS_GAMEPLAY_CAM_RENDERING", "->b")
			if ok_gp and gp_render == false then
				return
			end
		end
		local shot = (type(timeline.shot_at) == "function") and timeline:shot_at(cursor, shot_out) or nil
		if shot == nil then
			return
		end
		if self.script_cam == nil then
			local ok_c, cam_id = ncall("CREATE_CAMERA", "u32,b->i32", K_DEFAULT_SCRIPTED_CAM, true)
			if not ok_c or not is_finite(cam_id) then
				return
			end
			self.script_cam = cam_id
			ncall("SET_CAM_NEAR_CLIP", "i32,f32->", cam_id, K_CAM_NEAR_CLIP)
		end
		local cam = self.script_cam
		ncall("SET_CAM_COORD", "i32,v3,b->", cam, shot.px, shot.py, shot.pz, false)
		local rx, ry, rz = shot.rx, shot.ry, shot.rz
		if cal.rot_is_deg == true then
			rx, ry, rz = m_deg(rx), m_deg(ry), m_deg(rz)
		end
		ncall("SET_CAM_ROT", "i32,v3,i32,b->", cam, rx, ry, rz, 2, false)
		ncall("SET_CAM_FOV", "i32,f32->", cam, safe_num(shot.fov, K_DEFAULT_FOV))
		if not self.cam_active then
			ncall("SET_CAM_ACTIVE", "i32,b->", cam, true)
			ncall("RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
			self.cam_active = true
		end
	end

	local function set_frozen_cached(a: any, want: boolean)
		if a.live.frozen ~= want then
			natives.freeze(a.handle, want)
			a.live.frozen = want
		end
	end

	local function write_veh_health(veh: any, s: any, scale: number)
		if s.health ~= nil and is_finite(s.health) then
			natives.set_health(veh, s.health, nil, false, false)
		end
		if s.has_engine ~= false and is_finite(s.engine) and s.engine >= K_HP_MIN_VALID and s.engine <= K_HP_MAX_VALID then
			ncall("SET_VEHICLE_ENGINE_HEALTH", "h,f32->", veh, s.engine)
		end
		if s.has_body ~= false and is_finite(s.body) and s.body >= K_HP_MIN_VALID and s.body <= K_HP_MAX_VALID then
			ncall("SET_VEHICLE_BODY_HEALTH", "h,f32->", veh, s.body)
		end
		if s.has_tank ~= false and is_finite(s.tank) and s.tank >= K_HP_MIN_VALID and s.tank <= K_HP_MAX_VALID then
			ncall("SET_VEHICLE_PETROL_TANK_HEALTH", "h,f32->", veh, s.tank)
		end
		local _ = scale
	end

	local function sync_veh_switches_and_doors(a: any, s: any)
		local e = a.handle
		local live = a.live
		local dmg = live.damage
		if dmg ~= nil and type(s.switches) == "table" then
			local lsw = dmg.switches
			local tsw = s.switches
			if tsw.engine ~= lsw.engine then
				ncall("SET_VEHICLE_ENGINE_ON", "h,b,b,b->", e, tsw.engine == true, true, false)
				lsw.engine = tsw.engine == true
			end
			if tsw.siren ~= lsw.siren then
				ncall("SET_VEHICLE_SIREN", "h,b->", e, tsw.siren == true)
				lsw.siren = tsw.siren == true
			end
			if tsw.alarm ~= lsw.alarm then
				ncall("SET_VEHICLE_ALARM", "h,b->", e, tsw.alarm == true)
				lsw.alarm = tsw.alarm == true
			end
			if tsw.lock ~= nil and tsw.lock ~= lsw.lock then
				ncall("SET_VEHICLE_DOORS_LOCKED", "h,i32->", e, m_floor(tsw.lock))
				lsw.lock = m_floor(tsw.lock)
			end
		end
		if dmg ~= nil and type(s.door_angles) == "table" then
			local doors_mask = if is_finite(s.doors) then m_floor(s.doors) else 0
			for d = 0, K_MAX_DOOR_ANGLE_IDX do
				if band(doors_mask, lshift(1, d)) == 0 then
					local target_a = m_clamp(safe_num(s.door_angles[d], 0.0), 0.0, 1.0)
					local cur_a = safe_num(dmg.door_angles[d], -1.0)
					if cur_a < 0.0 or m_abs(target_a - cur_a) >= K_DOOR_EPS then
						if target_a < K_DOOR_EPS then
							ncall("SET_VEHICLE_DOOR_SHUT", "h,i32,b->", e, d, true)
						else
							ncall("SET_VEHICLE_DOOR_CONTROL", "h,i32,i32,f32->", e, d, 0, target_a)
						end
						dmg.door_angles[d] = target_a
					end
				end
			end
		end
	end

	local function apply_vehicle(a: any, tr: any, s: any)
		local e = a.handle
		local live = a.live
		if live.damage ~= nil then
			local rep = call_repair_for(s, live.damage)
			if rep.any or rep.whole then
				if a.fix_tries < K_MAX_FIX_TRIES then
					a.fix_tries += 1
					local cur_dents = m_max(0.0, safe_num(s.body, 0.0) - safe_num(live.damage.body, 0.0))
					local harder = (not live.dead) and call_harder_before(tr, s, cur_dents)
					if rep.whole and (live.dead or not harder) then
						local was_dead_or_eng = live.dead or (live.damage.has_engine and live.damage.engine <= 0.0)
						ncall("STOP_ENTITY_FIRE", "h,b,b->", e, true, true)
						put_out_fire(s.px, s.py, s.pz, K_FIRE_RADIUS_LARGE)
						ncall("SET_VEHICLE_FIXED", "h->", e)
						whole[e] = true
						if was_dead_or_eng and has_native("SET_VEHICLE_UNDRIVEABLE") then
							ncall("SET_VEHICLE_UNDRIVEABLE", "h,b->", e, false)
						end
						for w = 0, K_MAX_TYRE_IDX do
							if band(rep.rebreak_tyres, lshift(1, w)) ~= 0 then
								ncall("SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", e, w, false, 1000.0)
							end
						end
						for d = 0, K_MAX_DOOR_IDX do
							if band(rep.rebreak_doors, lshift(1, d)) ~= 0 then
								ncall("SET_VEHICLE_DOOR_BROKEN", "h,i32,b->", e, d, true)
							end
						end
						for wi = 0, K_MAX_WIN_IDX do
							if band(rep.rebreak_windows, lshift(1, wi)) ~= 0 then
								ncall("SMASH_VEHICLE_WINDOW", "h,i32->", e, wi)
							end
						end
						if s.has_dirt ~= false and is_finite(s.dirt) then
							ncall("SET_VEHICLE_DIRT_LEVEL", "h,f32->", e, s.dirt)
						end
						write_veh_health(e, s, rep.scale)
						-- Eagerly update live.damage so 1-frame getter lag never re-triggers repair.
						live.damage.body = safe_num(s.body, live.damage.body)
						live.damage.engine = safe_num(s.engine, live.damage.engine)
						live.damage.tank = safe_num(s.tank, live.damage.tank)
						live.damage.dirt = safe_num(s.dirt, live.damage.dirt)
						live.damage.health = safe_num(s.health, live.damage.health)
						live.damage.tyres = rep.rebreak_tyres
						live.damage.doors = rep.rebreak_doors
						live.damage.windows = rep.rebreak_windows
						live.damage.broken_parts = if is_finite(s.broken_parts) then m_floor(s.broken_parts) else live.damage.broken_parts
						live.damage.loosen_parts = safe_num(s.loosen_parts, live.damage.loosen_parts)
						live.damage.dead = s.dead == true
						live.dead = s.dead == true
						a.repaired = true
						for d = 0, K_MAX_DOOR_ANGLE_IDX do
							live.damage.door_angles[d] = -1.0
						end
					elseif rep.fix_tyres ~= 0 or (s.has_engine ~= false and safe_num(s.engine, 0.0) > live.damage.engine) or (s.has_body ~= false and safe_num(s.body, 0.0) > live.damage.body) or (s.has_tank ~= false and safe_num(s.tank, 0.0) > live.damage.tank) then
						local fixed_any_tyre = false
						for w = 0, K_MAX_TYRE_IDX do
							if band(rep.fix_tyres, lshift(1, w)) ~= 0 then
								ncall("SET_VEHICLE_TYRE_FIXED", "h,i32->", e, w)
								fixed_any_tyre = true
							end
						end
						if s.has_engine ~= false and safe_num(s.engine, 0.0) > live.damage.engine then
							ncall("STOP_ENTITY_FIRE", "h,b,b->", e, true, true)
							put_out_fire(s.px, s.py, s.pz, K_FIRE_RADIUS_LARGE)
							ncall("SET_VEHICLE_ENGINE_HEALTH", "h,f32->", e, s.engine)
							live.damage.engine = s.engine
						end
						if s.has_body ~= false and safe_num(s.body, 0.0) > live.damage.body then
							ncall("SET_VEHICLE_BODY_HEALTH", "h,f32->", e, s.body)
							live.damage.body = s.body
						end
						if s.has_tank ~= false and safe_num(s.tank, 0.0) > live.damage.tank then
							ncall("SET_VEHICLE_PETROL_TANK_HEALTH", "h,f32->", e, s.tank)
							live.damage.tank = s.tank
						end
						if fixed_any_tyre then
							live.damage.tyres = band(live.damage.tyres, bit32.bnot(rep.fix_tyres))
						end
						a.repaired = true
					end
				end
			end
		end

		sync_veh_switches_and_doors(a, s)
		set_frozen_cached(a, true)

		local is_player_veh = (e == self.self_mover and self.self_is_veh)
		if is_player_veh or (not a.has_applied) or not same_transform(live.px, live.py, live.pz, live.rx, live.ry, live.rz, s.px, s.py, s.pz, s.rx, s.ry, s.rz) then
			natives.set_coords_no_offset(e, s.px, s.py, s.pz, false, false, false, -1.0)
			write_rot_rad(e, s.rx, s.ry, s.rz)
			live.px, live.py, live.pz = s.px, s.py, s.pz
			live.rx, live.ry, live.rz = s.rx, s.ry, s.rz
			a.has_applied = true
		end
	end

	local function apply_object(a: any, tr: any, s: any)
		local e = a.handle
		local live = a.live
		local want_broken_parts = if is_finite(s.broken_parts) then m_floor(s.broken_parts) else 0
		local is_more_damaged = (live.broken_parts > want_broken_parts) or (live.broken == true and s.broken ~= true)
		if is_more_damaged and not call_wholer_before(tr, s) then
			ncall("FIX_OBJECT_FRAGMENT", "h->", e)
			whole[e] = true
			live.broken_parts = want_broken_parts
			live.broken = (s.broken == true)
		end
		set_frozen_cached(a, true)
		if (not a.has_applied) or not same_transform(live.px, live.py, live.pz, live.rx, live.ry, live.rz, s.px, s.py, s.pz, s.rx, s.ry, s.rz) then
			natives.set_coords_no_offset(e, s.px, s.py, s.pz, false, false, false, -1.0)
			write_rot_rad(e, s.rx, s.ry, s.rz)
			live.px, live.py, live.pz = s.px, s.py, s.pz
			live.rx, live.ry, live.rz = s.rx, s.ry, s.rz
			a.has_applied = true
		end
	end

	local function apply_ped(a: any, s: any)
		local e = a.handle
		local live = a.live
		local is_player = (e == self.self_ped)

		-- Dead NPC revive: place coords + rot BEFORE RESURRECT_PED + REVIVE_INJURED_PED!
		if (not is_player) and (s.dead ~= true) and is_dead_live(e, "ped") and a.revive_tries < K_MAX_REVIVE_TRIES then
			a.revive_tries += 1
			ncall("REMOVE_DECALS_IN_RANGE", "v3,f32->", s.px, s.py, s.pz, K_DECAL_REVIVE_RADIUS)
			natives.set_coords_no_offset(e, s.px, s.py, s.pz, false, false, false, -1.0)
			write_rot_rad(e, s.rx, s.ry, s.rz)
			ncall("RESURRECT_PED", "h->", e)
			ncall("REVIVE_INJURED_PED", "h->", e)
			if is_finite(s.health) then
				natives.set_health(e, s.health, nil, false, false)
			end
			ncall("CLEAR_PED_BLOOD_DAMAGE", "h->", e)
			ncall("CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", e, false, false)
			live.dead = false
			a.revived = true
			a.has_applied = false
		end

		-- Seat / unseat transitions (vehicles were already moved earlier in active_list).
		local cur_veh = get_ped_vehicle_checked(e)
		if s.vehicle ~= nil and valid_ent(s.vehicle) then
			if cur_veh ~= s.vehicle and a.seat_tries < K_MAX_SEAT_TRIES then
				a.seat_tries += 1
				set_frozen_cached(a, false)
				ncall("SET_PED_INTO_VEHICLE", "h,h,i32->", e, s.vehicle, is_finite(s.seat) and m_floor(s.seat) or -1)
				a.has_applied = false
				return
			end
			if cur_veh == s.vehicle then
				return
			end
		elseif cur_veh ~= nil and a.seat_tries < K_MAX_SEAT_TRIES then
			a.seat_tries += 1
			set_frozen_cached(a, false)
			ncall("SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", e, s.px, s.py, s.pz - 1.0, false, false, false, false, -1.0)
			a.has_applied = false
			return
		end

		-- Clear ragdoll when rewinding back before a fall.
		if (s.dead ~= true) and (s.down ~= true) and natives.is_ped_ragdoll(e) then
			ncall("CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", e, false, false)
			a.has_applied = false
		end

		-- Keep player health synced (prevents low-HP screen tint while rewinding).
		if is_player and (s.dead ~= true) and is_finite(s.health) then
			local ok_hp, cur_hp = natives.get_health(e)
			if (not ok_hp) or cur_hp ~= s.health then
				if ok_hp and s.health > cur_hp then
					ncall("CLEAR_PED_BLOOD_DAMAGE", "h->", e)
				end
				natives.set_health(e, s.health, nil, false, false)
			end
		end

		set_frozen_cached(a, true)

		if is_player then
			natives.set_coords_no_offset(e, s.px, s.py, s.pz, false, false, false, -1.0)
			write_rot_rad(e, s.rx, s.ry, s.rz)
			live.px, live.py, live.pz = s.px, s.py, s.pz
			live.rx, live.ry, live.rz = s.rx, s.ry, s.rz
			a.has_applied = true
		else
			a.stood += 1
			local allow_skip = (a.stood % 8) ~= 0
			if (not allow_skip) or (not a.has_applied) or not same_transform(live.px, live.py, live.pz, live.rx, live.ry, live.rz, s.px, s.py, s.pz, s.rx, s.ry, s.rz) then
				natives.set_coords_no_offset(e, s.px, s.py, s.pz, false, false, false, -1.0)
				write_rot_rad(e, s.rx, s.ry, s.rz)
				live.px, live.py, live.pz = s.px, s.py, s.pz
				live.rx, live.ry, live.rz = s.rx, s.ry, s.rz
				a.has_applied = true
			end
		end
	end

	local function update_out_state(cursor: number, player_s: any)
		local use_s = player_s
		local use_mover = self.self_ped
		local use_is_veh = false
		local use_model = self.player_model
		if player_s ~= nil and player_s.vehicle ~= nil and valid_ent(player_s.vehicle) then
			local vs = timeline:at(player_s.vehicle, cursor, nil, apply_veh_out)
			if vs ~= nil then
				use_s = vs
				use_mover = player_s.vehicle
				use_is_veh = true
				use_model = if is_finite(vs.model) then m_floor(vs.model) else 0
			end
		end
		out_state.mover = use_mover
		out_state.is_veh = use_is_veh
		out_state.model_u32 = use_model
		if use_s ~= nil then
			out_state.px = safe_num(use_s.px, 0.0)
			out_state.py = safe_num(use_s.py, 0.0)
			out_state.pz = safe_num(use_s.pz, 0.0)
			local rx, ry, rz = safe_num(use_s.rx, 0.0), safe_num(use_s.ry, 0.0), safe_num(use_s.rz, 0.0)
			local qx, qy, qz, qw = math3d.euler_to_quat(rx, ry, rz, false)
			out_state.qx, out_state.qy, out_state.qz, out_state.qw = qx, qy, qz, qw
			out_state.heading = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
			out_state.vx = safe_num(use_s.vx, 0.0)
			out_state.vy = safe_num(use_s.vy, 0.0)
			out_state.vz = safe_num(use_s.vz, 0.0)
			out_state.wx = safe_num(use_s.wx, 0.0)
			out_state.wy = safe_num(use_s.wy, 0.0)
			out_state.wz = safe_num(use_s.wz, 0.0)
		end
		local mom = (type(timeline.moment_at) == "function") and timeline:moment_at(cursor, mom_out) or nil
		if mom ~= nil and is_finite(mom.h) and is_finite(mom.m) and is_finite(mom.s) and is_finite(mom.day) and is_finite(mom.month) and is_finite(mom.year) then
			out_state.clock_valid = true
			out_state.clock_h, out_state.clock_m, out_state.clock_s = m_floor(mom.h), m_floor(mom.m), m_floor(mom.s)
			out_state.clock_day, out_state.clock_mon, out_state.clock_yr = m_floor(mom.day), m_floor(mom.month), m_floor(mom.year)
		else
			out_state.clock_valid = false
		end
		out_state.is_discont = false
		out_state.used_lerp = false
	end

	local function apply(cursor: number, flush_all: boolean): (boolean, string?)
		local ped = self.self_ped
		if ped == nil or not valid_ent(ped) then
			return false, "player_lost"
		end
		if not model_matches(ped, self.player_model) then
			return false, "player_model_mismatch"
		end
		local player_s = timeline:at(ped, cursor, nil, apply_player_out)
		if player_s == nil then
			return false, "player_no_sample"
		end

		-- Dynamic ped <-> vehicle mover tracking (no abort when player enters/exits vehicle!).
		if player_s.vehicle ~= nil and valid_ent(player_s.vehicle) then
			self.self_mover = player_s.vehicle
			self.self_is_veh = true
		else
			self.self_mover = ped
			self.self_is_veh = false
		end

		frame_idx += 1
		local ppx, ppy, ppz = safe_num(player_s.px, 0.0), safe_num(player_s.py, 0.0), safe_num(player_s.pz, 0.0)

		-- active_list is strictly ordered: vehicles -> objects -> peds.
		for i = 1, #active_list do
			local a = active_list[i]
			if a.alive then
				local e = a.handle
				if not valid_ent(e) or not model_matches(e, a.model) then
					if e == ped then
						return false, "player_lost_or_mismatch"
					end
					a.alive = false
				else
					local every = 1
					if (not flush_all) and e ~= ped and e ~= player_s.vehicle and a.kind ~= "proj" then
						local d = dist3(ppx, ppy, ppz, a.live.px, a.live.py, a.live.pz)
						if d > K_STRIDE_FAR_DIST then
							every = 3
						elseif d > K_STRIDE_MID_DIST then
							every = 2
						end
					end
					if every == 1 or ((frame_idx + i) % every) == 0 then
						local s = timeline:at(e, cursor, nil, apply_ent_out)
						if s ~= nil then
							if a.kind == "veh" then
								apply_vehicle(a, timeline:get_track(e), s)
							elseif a.kind == "obj" then
								apply_object(a, timeline:get_track(e), s)
							else
								apply_ped(a, s)
							end
						end
					end
				end
			end
		end

		apply_loadout_at(m_min(cursor, self.combo_clamp_t))
		apply_wanted_and_clock(cursor, flush_all)
		apply_camera(cursor, player_s)
		update_out_state(cursor, player_s)
		return true, nil
	end

	local function look_once_more()
		local player_ped = self.player_ped
		local player_veh = (player_ped ~= nil) and get_ped_vehicle_checked(player_ped) or nil
		for i = 1, #tracked_list do
			local info = tracked_list[i]
			local h = info.handle
			if h ~= player_ped and h ~= player_veh and valid_ent(h) and model_matches(h, info.model) then
				local tr = timeline:get_track(h)
				if tr ~= nil then
					local should_sample = false
					if info.kind == "veh" then
						should_sample = true
					elseif is_finite(tr.last_seen_t) and (self.t_clock - tr.last_seen_t) <= K_GONE then
						should_sample = true
					end
					if should_sample then
						local ok_p, px, py, pz = natives.get_coords(h, true)
						if ok_p then
							local skip_static = false
							if info.kind == "obj" and tr.head <= tr.tail then
								local last_s = if type(timeline.track_back) == "function"
									then timeline:track_back(h, look_back_out)
									elseif tr.samples ~= nil then tr.samples[tr.tail]
									else nil
								if last_s ~= nil and dist3(last_s.px, last_s.py, last_s.pz, px, py, pz) < K_POS_EPS then
									skip_static = true
								end
							end
							if not skip_static then
								local sample = build_sample(h, info.kind, info.model, self.t_clock, false, nil, false)
								if sample ~= nil then
									timeline:add(h, sample)
									info.last_sample_t = self.t_clock
								end
							end
						end
					end
				end
			end
		end
	end

	local function sample_tracked_entities(player_ped: any, player_veh: any, px: number, py: number, pz: number)
		local n = #tracked_list
		if n == 0 then
			return
		end
		table.clear(pass_objs)
		table.clear(pass_close)
		table.clear(pass_far)
		table.clear(pass_stale)
		local on, cn, fn, sn = 0, 0, 0, 0
		for i = 1, n do
			local info = tracked_list[i]
			local h = info.handle
			if h == player_ped or h == player_veh then
				continue
			end
			if not valid_ent(h) or not model_matches(h, info.model) then
				sn += 1
				pass_stale[sn] = h
			else
				local ok_ep, ex, ey, ez = natives.get_coords(h, true)
				if not ok_ep then
					continue
				end
				local d = dist3(px, py, pz, ex, ey, ez)
				info.dist = d
				if info.kind == "obj" then
					on += 1
					pass_objs[on] = info
				elseif d <= K_SAMPLE_CLOSE_DIST then
					cn += 1
					pass_close[cn] = info
				elseif d <= K_SAMPLE_FAR_DIST then
					fn += 1
					pass_far[fn] = info
				end
			end
		end
		if sn > 0 then
			for i = 1, sn do
				local h = pass_stale[i]
				tracked[h] = nil
				dmg_cache[h] = nil
				wheels_protected[h] = nil
			end
			rebuild_tracked_list()
		end

		local function maybe_sample(info: any, interval: number)
			if (self.t_clock - info.last_sample_t) < interval and info.last_sample_t >= 0.0 then
				return false
			end
			local sample = build_sample(info.handle, info.kind, info.model, self.t_clock, false, nil, false, false)
			if sample ~= nil then
				timeline:add(info.handle, sample)
				info.last_sample_t = self.t_clock
				return true
			end
			return false
		end

		-- Pass 0: tracked objects (own budget so crowds never starve props).
		local t0 = wall_ms()
		local done0 = 0
		for i = 1, on do
			if done0 >= K_FALLBACK_PASS_CAP then break end
			if t0 >= 0.0 and done0 > 0 and (wall_ms() - t0) >= K_BUDGET_OBJ_MS then break end
			local info = pass_objs[i]
			local resting = (type(timeline.at_rest) == "function") and timeline:at_rest(info.handle) == true
			local interval = resting and K_SAMPLE_REST_S or K_SAMPLE_CLOSE_S
			if maybe_sample(info, interval) then
				done0 += 1
			end
		end

		-- Pass 1: close peds/vehicles (<= 45 m, 20 Hz).
		local t1 = wall_ms()
		local done1 = 0
		for i = 1, cn do
			if done1 >= K_FALLBACK_PASS_CAP then break end
			if t1 >= 0.0 and done1 > 0 and (wall_ms() - t1) >= K_BUDGET_CLOSE_MS then break end
			if maybe_sample(pass_close[i], K_SAMPLE_CLOSE_S) then
				done1 += 1
			end
		end
		local p1_elapsed = (t1 >= 0.0) and m_max(0.0, wall_ms() - t1) or 0.0

		-- Pass 2: mid (45-100 m, 0.12 s) and far (100-200 m, 0.30 s) round-robin.
		if fn > 0 then
			if far_turn > fn then
				far_turn = 1
			end
			local far_budget = m_max(K_BUDGET_CLOSE_MS - p1_elapsed, K_BUDGET_FAR_MIN_MS)
			local t2 = wall_ms()
			local done2 = 0
			local visited = 0
			local idx = far_turn
			while visited < fn and done2 < K_FALLBACK_PASS_CAP do
				if t2 >= 0.0 and done2 > 0 and (wall_ms() - t2) >= far_budget then break end
				local info = pass_far[idx]
				local interval = (info.dist <= K_SAMPLE_MID_DIST) and K_SAMPLE_MID_S or K_SAMPLE_FAR_S
				if maybe_sample(info, interval) then
					done2 += 1
				end
				idx = (idx % fn) + 1
				visited += 1
			end
			far_turn = idx
		end
	end

	local function ingest_kind(raw_list: any, kind: string, max_n: number, player_ped: any, player_veh: any, px: number, py: number, pz: number, has_pos: boolean): number
		if type(raw_list) ~= "table" or max_n <= 0 then
			return 0
		end
		local exp_type = expected_ent_type(kind)
		table.clear(ingest_cands)
		local cn = 0
		for i = 1, #raw_list do
			local h = decode_handle(raw_list[i])
			if h ~= nil and h ~= player_ped and h ~= player_veh and valid_ent(h) then
				local tid = read_entity_type(h)
				if tid == nil or tid == exp_type then
					local ok_m, mod = natives.get_model(h)
					if ok_m and is_finite(mod) and mod ~= 0 then
						local d2 = 0.0
						if has_pos then
							local ok_p, ex, ey, ez = natives.get_coords(h, true)
							if not ok_p then
								continue
							end
							d2 = dist3_sq(px, py, pz, ex, ey, ez)
						end
						local prio = 0
						if kind == "obj" then
							if tracked[h] ~= nil then
								prio = 3
							else
								local broken = false
								if has_native("HAS_OBJECT_BEEN_BROKEN") then
									local ok_b, brk = ncall("HAS_OBJECT_BEEN_BROKEN", "h,b->b", h, false)
									broken = ok_b and brk == true
								end
								local ok_v, vx, vy, vz = natives.get_speed_vector(h, false)
								local moving = ok_v and ((vx * vx + vy * vy + vz * vz) > 0.0025)
								if broken or moving then
									prio = 2
								end
							end
						elseif tracked[h] ~= nil then
							prio = 1
						end
						cn += 1
						local slot = ingest_pool[cn]
						if slot == nil then
							slot = { h = nil, mod = 0, d2 = 0.0, prio = 0 }
							ingest_pool[cn] = slot
						end
						slot.h, slot.mod, slot.d2, slot.prio = h, mod, d2, prio
						ingest_cands[cn] = slot
					end
				end
			end
		end
		table.sort(ingest_cands, function(a, b)
			if a.prio ~= b.prio then
				return a.prio > b.prio
			end
			return a.d2 < b.d2
		end)
		local added = 0
		local limit = m_min(cn, max_n)
		for i = 1, limit do
			local c = ingest_cands[i]
			local existing = tracked[c.h]
			if existing == nil then
				tracked[c.h] = {
					handle = c.h,
					kind = kind,
					model = c.mod,
					last_sample_t = -1.0,
					dist = m_sqrt(c.d2),
				}
				if kind == "veh" then
					protect_wheels_once(c.h)
				end
				added += 1
			elseif existing.model ~= c.mod or existing.kind ~= kind then
				existing.model = c.mod
				existing.kind = kind
				existing.last_sample_t = -1.0
				dmg_cache[c.h] = nil
				wheels_protected[c.h] = nil
				if kind == "veh" then
					protect_wheels_once(c.h)
				end
			end
		end
		return added
	end

	-- ---- Public API ----

	function self:reset_history(reason: string?)
		if not self.enabled then
			if type(timeline.release) == "function" then
				timeline:release()
			end
			return
		end
		local _, _, total = timeline:counts()
		local had_data = (total > 0) or (#tracked_list > 0)
		if reason ~= nil and #reason > 0 and had_data then
			local now_s = wall_ms() * 0.001
			if reason ~= last_reset_log_reason or now_s < 0.0 or (now_s - last_reset_log_s) >= K_RESET_LOG_THROTTLE_S then
				last_reset_log_reason = reason
				last_reset_log_s = (now_s >= 0.0) and now_s or 0.0
				emit_log("[RewindVI][RW] reset_history: " .. reason)
			end
		end
		timeline:reset()
		table.clear(tracked)
		table.clear(tracked_list)
		table.clear(wheels_protected)
		table.clear(dmg_cache)
		table.clear(active_list)
		table.clear(whole)
		table.clear(put_out)
		table.clear(push_queue)
		table.clear(start_queue)
		has_last_pos = false
		self.player_ped = nil
		self.player_model = 0
		last_player_veh = nil
		self.t_began = self.t_clock
		last_loadout_t = -1e9
		last_moment_t = -1e9
		last_scan_t = -1e9
		last_trim_t = -1e9
		far_turn = 1
	end

	function self:set_speed_idx(idx: number): number
		if not is_finite(idx) then
			return speeds[self.speed_idx]
		end
		self.speed_idx = m_clamp(m_floor(idx), 1, #speeds)
		return speeds[self.speed_idx]
	end

	function self:step_speed(delta: number): number
		return self:set_speed_idx(self.speed_idx + safe_num(delta, 0))
	end

	function self:get_speed_idx(): number
		return self.speed_idx
	end

	function self:get_speed_mult(): number
		return speeds[self.speed_idx]
	end

	function self:is_enabled(): boolean
		return self.enabled == true
	end

	function self:set_enabled(on: boolean): boolean
		local want = (on == true)
		local prev = (self.enabled == true)
		cfg.rewind_enabled = want
		if want == prev then
			if not want and type(timeline.release) == "function" then
				local _, _, tot = timeline:counts()
				local bytes = if type(timeline.memory_bytes) == "function" then timeline:memory_bytes() else 0
				if tot > 0 or bytes > 0 then
					timeline:release()
				end
			end
			return self.enabled
		end
		if not want then
			if self.rewinding then
				pcall(self.force_cleanup, self)
			else
				pcall(give_view_back, true)
				pcall(restore_wanted_calm, self.self_ped or self.player_ped)
				pcall(release_deaf_peds)
				clear_ephemeral()
			end
			self.enabled = false
			-- Drop transient tracking maps and release packed ringbuf slabs so GC frees everything.
			tracked = {}
			tracked_list = {}
			wheels_protected = {}
			dmg_cache = {}
			active_list = {}
			whole = {}
			put_out = {}
			deaf = {}
			push_queue = {}
			start_queue = {}
			table.clear(pinned_keys)
			table.clear(pass_objs)
			table.clear(pass_close)
			table.clear(pass_far)
			table.clear(pass_stale)
			table.clear(prune_stale)
			table.clear(ingest_pool)
			table.clear(ingest_cands)
			table.clear(enter_veh_entries)
			table.clear(enter_obj_entries)
			table.clear(enter_ped_entries)
			table.clear(exit_veh_entries)
			table.clear(apply_player_out)
			table.clear(apply_ent_out)
			table.clear(apply_veh_out)
			table.clear(exit_ped_out)
			table.clear(exit_veh_out)
			table.clear(exit_obj_out)
			table.clear(look_back_out)
			table.clear(shot_out)
			if lo_out.ammo ~= nil then
				table.clear(lo_out.ammo)
			end
			table.clear(mom_out)
			has_last_pos = false
			self.self_ped = nil
			self.self_mover = nil
			self.self_is_veh = false
			self.self_model = 0
			self.player_ped = nil
			self.player_model = 0
			self.seat_now = nil
			last_player_veh = nil
			self.t_began = self.t_clock
			last_loadout_t = -1e9
			last_moment_t = -1e9
			last_scan_t = -1e9
			last_trim_t = -1e9
			far_turn = 1
			if type(timeline.release) == "function" then
				timeline:release()
			elseif type(timeline.reset) == "function" then
				timeline:reset()
			end
		else
			self.enabled = true
			has_last_pos = false
			self.t_began = self.t_clock
			last_loadout_t = -1e9
			last_moment_t = -1e9
			last_scan_t = -1e9
			last_trim_t = -1e9
			far_turn = 1
		end
		return self.enabled
	end

	function self:is_rewinding(): boolean
		return self.rewinding
	end

	function self:get_clock_s(): number
		return self.t_clock
	end

	function self:get_cursor_age_s(): number
		if not self.rewinding then
			return 0.0
		end
		return m_max(0.0, self.t_clock - self.t_cursor)
	end

	function self:get_hud_stats(): any
		local p_samples, w_tracks, total = timeline:counts()
		local deaf_n = 0
		for _ in deaf do deaf_n += 1 end
		hud_stats.rewinding = self.rewinding
		hud_stats.t_clock = self.t_clock
		hud_stats.t_cursor = self.t_cursor
		hud_stats.cursor_age_s = self:get_cursor_age_s()
		hud_stats.buffer_span_s = timeline:buffer_span_s(self.player_ped)
		hud_stats.horizon_s = (type(timeline.get_horizon_s) == "function") and timeline:get_horizon_s() or 15.0
		hud_stats.player_samples = p_samples
		hud_stats.world_tracks = w_tracks
		hud_stats.total_samples = total
		hud_stats.active_count = #active_list
		hud_stats.speed_idx = self.speed_idx
		hud_stats.speed_mult = speeds[self.speed_idx]
		hud_stats.tracked_count = #tracked_list
		hud_stats.deaf_count = deaf_n
		hud_stats.push_queue_count = #push_queue
		hud_stats.start_queue_count = #start_queue
		hud_stats.calm_active = calm_active
		hud_stats.cam_active = self.cam_active
		return hud_stats
	end

	function self:on_world_entities(veh_list: any, ped_list: any, obj_list: any, seq: number?, player_ped: any?): number
		if (not self.enabled) or self.rewinding then
			return 0
		end
		if is_finite(seq) and seq > 0 then
			local s = m_floor(seq)
			if s < world_last_recv_seq then
				return 0
			end
			world_last_recv_seq = s
		end
		-- Soft heap backpressure: stop admitting new world tracks above 8 MiB.
		if heap_kb() > K_HEAP_SOFT_KB then
			return 0
		end
		local ped = player_ped or self.player_ped
		local pveh = (ped ~= nil and valid_ent(ped)) and get_ped_vehicle_checked(ped) or nil
		local max_total = max_total_tracked()
		local max_n = m_clamp(m_floor(safe_num(cfg.world_max_entities, K_DEFAULT_MAX_PER_KIND)), 1, m_min(K_HARD_MAX_PER_KIND, max_total))
		local added = 0
		added += ingest_kind(obj_list, "obj", max_n, ped, pveh, last_px, last_py, last_pz, has_last_pos)
		added += ingest_kind(veh_list, "veh", max_n, ped, pveh, last_px, last_py, last_pz, has_last_pos)
		added += ingest_kind(ped_list, "ped", max_n, ped, pveh, last_px, last_py, last_pz, has_last_pos)
		if added > 0 then
			rebuild_tracked_list()
			cap_tracked_list()
		end
		return added
	end

	function self:record_tick(
		dt: number,
		_segment_id: number?,
		player_ped: any,
		mover: any?,
		is_veh: boolean?,
		discont: boolean?,
		bm_jump: boolean?,
		_frozen_bound: boolean?
	): boolean
		if (not self.enabled) or self.rewinding then
			return false
		end
		local safe_dt = is_finite(dt) and m_clamp(dt, 0.0, K_MAX_DT) or 0.0
		self.t_clock += safe_dt

		if player_ped == nil or not valid_ent(player_ped) then
			self:reset_history("invalid_player")
			return false
		end
		if is_dead_live(player_ped, "ped") then
			self:reset_history("player_dead")
			return false
		end
		if screen_faded_out() then
			self:reset_history("screen_faded_out")
			return false
		end
		if self.player_ped ~= nil and player_ped ~= self.player_ped then
			self:reset_history("player_changed")
		elseif discont == true or bm_jump == true then
			self:reset_history(bm_jump == true and "bm_jump" or "discont")
		end

		local ok_pp, px, py, pz = natives.get_coords(player_ped, true)
		if not ok_pp then
			self:reset_history("player_coords_failed")
			return false
		end
		if has_last_pos and dist3(last_px, last_py, last_pz, px, py, pz) > K_TELEPORT_RESET_M then
			self:reset_history("player_teleport")
		end

		local ok_pm, pmod = natives.get_model(player_ped)
		self.player_ped = player_ped
		self.player_model = (ok_pm and is_finite(pmod)) and m_floor(pmod) or 0
		has_last_pos = true
		last_px, last_py, last_pz = px, py, pz

		local cur_veh = nil
		if is_veh == true and mover ~= nil and mover ~= player_ped and valid_ent(mover) then
			cur_veh = mover
		else
			cur_veh = get_ped_vehicle_checked(player_ped)
		end
		self.self_ped = player_ped
		self.self_mover = cur_veh or player_ped
		self.self_is_veh = (cur_veh ~= nil)

		if cur_veh ~= nil then
			last_player_veh = cur_veh
		elseif last_player_veh ~= nil and tracked[last_player_veh] == nil and valid_ent(last_player_veh) then
			local ok_lm, lmod = natives.get_model(last_player_veh)
			if ok_lm and is_finite(lmod) and lmod ~= 0 then
				tracked[last_player_veh] = {
					handle = last_player_veh,
					kind = "veh",
					model = m_floor(lmod),
					last_sample_t = self.t_clock,
					dist = 0.0,
				}
				protect_wheels_once(last_player_veh)
				rebuild_tracked_list()
			end
		end
		-- Every frame: player ped, player's current vehicle (is_player_veh=true for 320-cap), camera shot.
		if cur_veh ~= nil then
			protect_wheels_once(cur_veh)
			local ok_vm, vmod = natives.get_model(cur_veh)
			local vs = build_sample(cur_veh, "veh", (ok_vm and is_finite(vmod)) and m_floor(vmod) or 0, self.t_clock, false, nil, false, true)
			if vs ~= nil then
				timeline:add(cur_veh, vs)
			end
		end
		local ps = build_sample(player_ped, "ped", self.player_model, self.t_clock, true, cur_veh, false, false)
		if ps ~= nil then
			timeline:add(player_ped, ps)
		end
		record_shot(self.t_clock)

		-- Reuse pinned_keys scratch for heap backpressure and periodic trim.
		table.clear(pinned_keys)
		pinned_keys[player_ped] = true
		if cur_veh ~= nil then
			pinned_keys[cur_veh] = true
		end

		local cur_heap = heap_kb()
		local mem_pressure = cur_heap > K_HEAP_SOFT_KB
		if mem_pressure then
			if type(timeline.evict_farthest) == "function" then
				timeline:evict_farthest(8, pinned_keys, px, py, pz)
			end
			prune_side_maps(player_ped, cur_veh)
			if cur_heap > K_HEAP_HARD_KB then
				step_gc()
			end
		end

		-- Fixed intervals: loadout (0.05 s) and moments (0.25 s).
		if last_loadout_t < -1e8 or (self.t_clock - last_loadout_t) >= K_LOADOUT_INTERVAL_S then
			last_loadout_t = self.t_clock
			record_loadout(player_ped, self.t_clock)
		end
		if last_moment_t < -1e8 or (self.t_clock - last_moment_t) >= K_MOMENT_INTERVAL_S then
			last_moment_t = self.t_clock
			record_moment(player_ped, self.t_clock)
		end

		-- World scan every 0.40 s (skipped under soft heap backpressure; NOT gated on world_stream_enabled!).
		if (not mem_pressure) and (last_scan_t < -1e8 or (self.t_clock - last_scan_t) >= K_SCAN_INTERVAL_S) then
			last_scan_t = self.t_clock
			local radius = m_clamp(safe_num(cfg.world_scan_radius, K_DEFAULT_SCAN_RADIUS), K_MIN_SCAN_RADIUS, K_MAX_SCAN_RADIUS)
			local max_per_kind = m_clamp(m_floor(safe_num(cfg.world_max_entities, K_DEFAULT_MAX_PER_KIND)), 1, m_min(K_HARD_MAX_PER_KIND, max_total_tracked()))
			local vw = (vise ~= nil and type(vise) == "table") and vise.world or nil
			if type(vw) == "table" and type(vw.get_all_vehicles) == "function" then
				local ok_v, vlist = pcall(vw.get_all_vehicles)
				local plist, olist = nil, nil
				if type(vw.get_all_peds) == "function" then
					local ok_p, rp = pcall(vw.get_all_peds)
					if ok_p then plist = rp end
				end
				if type(vw.get_all_objects) == "function" then
					local ok_o, ro = pcall(vw.get_all_objects)
					if ok_o then olist = ro end
				end
				if ok_v then
					self.world_no_source_logged = false
					self:on_world_entities(vlist, plist, olist, nil, player_ped)
				end
			elseif type(on_world_scan) == "function" then
				self.world_no_source_logged = false
				world_scan_seq += 1
				pcall(on_world_scan, world_scan_seq, px, py, pz, radius, max_per_kind, max_per_kind, max_per_kind)
			elseif not self.world_no_source_logged then
				self.world_no_source_logged = true
				emit_log("[RewindVI][RW] world scan source unavailable (no vise.world / on_world_scan)")
			end
		end

		-- 3-pass sampling budgets (objects, close, mid/far round-robin).
		sample_tracked_entities(player_ped, cur_veh, px, py, pz)

		-- Trim timeline every 0.50 s and prune side maps so stale handles never leak.
		if last_trim_t < -1e8 or (self.t_clock - last_trim_t) >= K_TRIM_INTERVAL_S then
			last_trim_t = self.t_clock
			timeline:trim(self.t_clock, pinned_keys, px, py, pz)
			prune_side_maps(player_ped, cur_veh)
		end

		return true
	end

	function self:enter(_segment_id: number?, player_ped: any, mover: any?, is_veh: boolean?): (boolean, string?)
		if not self.enabled then
			return false, "rewind_disabled"
		end
		if self.rewinding then
			return false, "already_rewinding"
		end
		if player_ped == nil or not valid_ent(player_ped) then
			return false, "invalid_player"
		end
		if is_dead_live(player_ped, "ped") then
			return false, "player_dead"
		end
		if self.player_ped ~= nil and player_ped ~= self.player_ped then
			return false, "player_changed"
		end
		local oldest = timeline:oldest_t(player_ped)
		if oldest == nil or (self.t_clock - oldest) < K_MIN_ENTER_SPAN_S then
			return false, "insufficient_history"
		end

		clear_ephemeral()
		-- Release any stale deaf/calm from a previous incomplete cycle before building fresh active set.
		release_deaf_peds()
		restore_wanted_calm(player_ped)

		look_once_more()

		self.rewinding = true
		self.active = true
		self.t_cursor = self.t_clock
		self.combo_clamp_t = self.t_clock - K_COMBO_LOADOUT_CLAMP_S
		self.self_ped = player_ped
		local pveh = get_ped_vehicle_checked(player_ped)
		if pveh == nil and is_veh == true and mover ~= nil and mover ~= player_ped and valid_ent(mover) then
			pveh = mover
		end
		self.seat_now = pveh
		self.self_mover = pveh or player_ped
		self.self_is_veh = (pveh ~= nil)
		local ok_pm, pmod = natives.get_model(player_ped)
		self.player_model = (ok_pm and is_finite(pmod)) and m_floor(pmod) or self.player_model
		self.self_model = self.player_model

		ncall("SET_ENTITY_INVINCIBLE", "h,b->", player_ped, true)

		-- Build flat active_list strictly ordered: VEHICLES FIRST, then objects, then peds.
		table.clear(enter_veh_entries)
		table.clear(enter_obj_entries)
		table.clear(enter_ped_entries)
		local keys = timeline:track_keys()
		for i = 1, #keys do
			local h = keys[i]
			local tr = timeline:get_track(h)
			if tr ~= nil and tr.head <= tr.tail and valid_ent(h) then
				local kind = (tr.kind == "player") and "ped" or tr.kind
				if kind ~= "veh" and kind ~= "obj" then
					kind = "ped"
				end
				local expected_mod = (is_finite(tr.model)) and m_floor(tr.model) or 0
				if model_matches(h, expected_mod) then
					local gf = is_entity_frozen_live(h)
					local ok_p, ex, ey, ez = natives.get_coords(h, true)
					local ok_r, rx, ry, rz = read_rot_rad(h)
					local live: any = {
						frozen = gf,
						dead = is_dead_live(h, kind),
						px = ok_p and ex or 0.0,
						py = ok_p and ey or 0.0,
						pz = ok_p and ez or 0.0,
						rx = ok_r and rx or 0.0,
						ry = ok_r and ry or 0.0,
						rz = ok_r and rz or 0.0,
						damage = nil,
						broken = false,
						broken_parts = 0,
					}
					if kind == "veh" then
						live.damage = copy_damage(read_veh_damage(h, self.t_clock, true))
						live.dead = live.damage.dead
					elseif kind == "obj" then
						if has_native("HAS_OBJECT_BEEN_BROKEN") then
							local ok_b, brk = ncall("HAS_OBJECT_BEEN_BROKEN", "h,b->b", h, false)
							if ok_b then live.broken = brk == true end
						end
						live.broken_parts = live.broken and 1 or 0
					elseif h ~= player_ped and not live.dead then
						ncall("SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", h, true)
						deaf[h] = { handle = h, model = expected_mod }
					end
					local entry = {
						handle = h,
						kind = kind,
						model = expected_mod,
						game_frozen = gf,
						alive = true,
						live = live,
						stood = 0,
						fix_tries = 0,
						revive_tries = 0,
						seat_tries = 0,
						repaired = false,
						revived = false,
						has_applied = false,
					}
					if kind == "veh" then
						enter_veh_entries[#enter_veh_entries + 1] = entry
					elseif kind == "obj" then
						enter_obj_entries[#enter_obj_entries + 1] = entry
					else
						enter_ped_entries[#enter_ped_entries + 1] = entry
					end
				end
			end
		end
		for i = 1, #enter_veh_entries do active_list[#active_list + 1] = enter_veh_entries[i] end
		for i = 1, #enter_obj_entries do active_list[#active_list + 1] = enter_obj_entries[i] end
		for i = 1, #enter_ped_entries do active_list[#active_list + 1] = enter_ped_entries[i] end
		table.clear(enter_veh_entries)
		table.clear(enter_obj_entries)
		table.clear(enter_ped_entries)

		update_out_state(self.t_cursor, timeline:at(player_ped, self.t_cursor, nil, apply_player_out))
		return true, nil
	end

	function self:tick(dt: number, speed_mult: number?): (boolean, string?)
		if (not self.enabled) or (not self.rewinding) then
			return false, "not_rewinding"
		end
		local ped = self.self_ped
		if ped == nil or not valid_ent(ped) then
			return false, "player_lost"
		end
		if not model_matches(ped, self.player_model) then
			return false, "player_model_mismatch"
		end
		local oldest = timeline:oldest_t(ped)
		if oldest == nil then
			return false, "no_history"
		end

		local safe_dt = (is_finite(dt) and dt >= 0.0) and dt or 0.0
		local mult = (is_finite(speed_mult) and (speed_mult :: number) > 0.0) and (speed_mult :: number) or speeds[self.speed_idx]
		self.t_cursor = m_max(self.t_cursor - safe_dt * mult, oldest)
		wanted_poll_acc += safe_dt

		-- World slow-time + event suppression + zero spawn density + cam shake suppression every frame.
		natives.set_time_scale(K_REWIND_TIME_SCALE)
		ncall("SUPPRESS_SHOCKING_EVENTS_NEXT_FRAME", "->")
		ncall("SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
		ncall("SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
		ncall("SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
		ncall("SET_PED_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
		ncall("STOP_GAMEPLAY_CAM_SHAKING", "b->", true)

		return apply(self.t_cursor, false)
	end

	function self:exit(stay_frozen: boolean?, timestop_ref: any?, preserve_velocity: boolean?): (boolean, any)
		if not self.rewinding then
			return false, out_state
		end
		local stay = (stay_frozen == true)
		local keep_vel = if preserve_velocity ~= nil then preserve_velocity == true else (cfg.preserve_velocity ~= false)
		local ts_mode = (timestop_ref ~= nil and type(timestop_ref.get_mode) == "function") and timestop_ref:get_mode() or "all"
		local keep_player_frozen = stay and (ts_mode ~= "world_only")
		local ped = self.self_ped

		-- Final full flush (all = true) so distant strided entities land on exact t_cursor.
		apply(self.t_cursor, true)

		-- Configure object physics wake flag BEFORE thawing.
		for i = 1, #active_list do
			local a = active_list[i]
			if a.alive and a.kind == "obj" and valid_ent(a.handle) and model_matches(a.handle, a.model) then
				local s = timeline:at(a.handle, self.t_cursor, nil, exit_obj_out)
				ncall("SET_ACTIVATE_OBJECT_PHYSICS_AS_SOON_AS_IT_IS_UNFROZEN", "h,b->", a.handle, not call_is_still(s))
			end
		end

		-- let_go: restore camera, invincibility, time scale, and thaw non-game_frozen entities.
		give_view_back(false)
		if ped ~= nil and valid_ent(ped) then
			ncall("SET_ENTITY_INVINCIBLE", "h,b->", ped, false)
		end
		if not stay then
			natives.set_time_scale(1.0)
		end
		for i = 1, #active_list do
			local a = active_list[i]
			if a.alive and (not a.game_frozen) and valid_ent(a.handle) and model_matches(a.handle, a.model) then
				local skip_unfreeze = keep_player_frozen and (a.handle == ped or a.handle == self.self_mover)
				if not skip_unfreeze then
					natives.freeze(a.handle, false)
					a.live.frozen = false
				end
			end
		end

		-- Critical WAIT(0) thaw-before-velocity yield so physics accepts velocity writes!
		if (not keep_player_frozen) and type(yield_frame) == "function" then
			pcall(yield_frame)
		end

		ncall("REMOVE_ALL_SHOCKING_EVENTS", "b->", false)
		for i = 1, #put_out do
			local p = put_out[i]
			ncall("STOP_FIRE_IN_RANGE", "v3,f32->", p.x, p.y, p.z, p.r)
		end
		apply_loadout_at(self.t_cursor)

		table.clear(exit_veh_entries)

		-- Pass 1: vehicles (fire/health/engine/vel), unseated peds (health/vel/wander), non-still objects (vel).
		for i = 1, #active_list do
			local a = active_list[i]
			if a.alive and valid_ent(a.handle) and model_matches(a.handle, a.model) then
				local e = a.handle
				if a.kind == "veh" then
					local s = timeline:at(e, self.t_cursor, nil, exit_veh_out)
					if s ~= nil then
						exit_veh_entries[#exit_veh_entries + 1] = a
						if a.repaired and s.dead ~= true then
							ncall("STOP_ENTITY_FIRE", "h,b,b->", e, true, true)
							put_out_fire(s.px, s.py, s.pz, K_FIRE_RADIUS_EXIT)
							if s.has_engine ~= false and is_finite(s.engine) then
								local ok_eh, eh = read_health_guarded("GET_VEHICLE_ENGINE_HEALTH", e, "eng_hp_is_int")
								if (not ok_eh) or eh < s.engine then
									ncall("SET_VEHICLE_ENGINE_HEALTH", "h,f32->", e, s.engine)
								end
							end
							if s.has_tank ~= false and is_finite(s.tank) then
								local ok_th, th = read_health_guarded("GET_VEHICLE_PETROL_TANK_HEALTH", e, "petrol_hp_is_int")
								if (not ok_th) or th < s.tank then
									ncall("SET_VEHICLE_PETROL_TANK_HEALTH", "h,f32->", e, s.tank)
								end
							end
							if s.has_body ~= false and is_finite(s.body) then
								local ok_bh, bh = read_health_guarded("GET_VEHICLE_BODY_HEALTH", e, nil)
								if (not ok_bh) or bh < s.body then
									ncall("SET_VEHICLE_BODY_HEALTH", "h,f32->", e, s.body)
								end
							end
						end
						if s.dead ~= true and (s.engine_on == true or (type(s.switches) == "table" and s.switches.engine == true)) then
							ncall("SET_VEHICLE_ENGINE_ON", "h,b,b,b->", e, true, true, false)
							start_queue[#start_queue + 1] = {
								handle = e,
								model = a.model,
								until_t = K_START_DURATION_S,
								next_t = K_START_INTERVAL_S,
							}
						end
						if (not a.game_frozen) then
							local is_player_veh = (e == self.self_mover and self.self_is_veh)
							local should_restore_vel = is_player_veh and (not keep_player_frozen) or ((not is_player_veh) and (not stay))
							if should_restore_vel then
								local vx, vy, vz, wx, wy, wz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
								if (not is_player_veh) or keep_vel then
									vx, vy, vz = math3d.safe_exit_vel(safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), 0.0, false)
									wx, wy, wz = math3d.safe_exit_vel(safe_num(s.wx, 0.0), safe_num(s.wy, 0.0), safe_num(s.wz, 0.0), safe_num(s.wx, 0.0), safe_num(s.wy, 0.0), safe_num(s.wz, 0.0), 0.0, false)
								end
								natives.set_mover_velocity(e, true, vx, vy, vz, wx, wy, wz)
								if m_sqrt(vx * vx + vy * vy) > 2.0 then
									push_queue[#push_queue + 1] = {
										handle = e,
										model = a.model,
										vx = vx, vy = vy, vz = vz,
										until_t = K_PUSH_DURATION_S,
									}
								end
							end
						end
					end
				elseif a.kind == "ped" then
					local s = timeline:at(e, self.t_cursor, nil, (e == ped) and exit_ped_out or apply_ent_out)
					if s ~= nil then
						if s.dead ~= true and is_finite(s.health) then
							local ok_hp, cur_hp = natives.get_health(e)
							if (not ok_hp) or cur_hp < s.health then
								ncall("CLEAR_PED_BLOOD_DAMAGE", "h->", e)
								natives.set_health(e, s.health, nil, false, false)
							end
						end
						if (not a.game_frozen) and s.vehicle == nil then
							local is_player = (e == ped)
							local should_restore_vel = is_player and (not keep_player_frozen) or ((not is_player) and (not stay))
							if should_restore_vel then
								local vx, vy, vz = 0.0, 0.0, 0.0
								if (not is_player) or keep_vel then
									vx, vy, vz = math3d.safe_exit_vel(safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), 0.0, false)
								end
								natives.set_mover_velocity(e, false, vx, vy, vz, 0.0, 0.0, 0.0)
							end
						end
						if a.revived and s.dead ~= true then
							if s.vehicle ~= nil and valid_ent(s.vehicle) and (s.seat == nil or s.seat == -1) then
								ncall("TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,u32,b->", e, s.vehicle, K_DRIVE_WANDER_SPEED, K_DRIVE_STYLE_VI, false)
							elseif s.vehicle == nil then
								ncall("TASK_WANDER_STANDARD", "h,f32,i32->", e, K_WANDER_RADIUS, K_WANDER_LENGTH)
							end
						end
					end
				elseif a.kind == "obj" then
					local s = timeline:at(e, self.t_cursor, nil, exit_obj_out)
					if s ~= nil and (not stay) and (not a.game_frozen) and not call_is_still(s) then
						local vx, vy, vz = math3d.safe_exit_vel(safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0), 0.0, false)
						local wx, wy, wz = math3d.safe_exit_vel(safe_num(s.wx, 0.0), safe_num(s.wy, 0.0), safe_num(s.wz, 0.0), safe_num(s.wx, 0.0), safe_num(s.wy, 0.0), safe_num(s.wz, 0.0), 0.0, false)
						natives.set_mover_velocity(e, false, vx, vy, vz, wx, wy, wz)
						ncall("SET_ENTITY_ANGULAR_VELOCITY", "h,v3->", e, wx, wy, wz)
					end
				end
			end
		end

		-- Pass 2: SET_VEHICLE_FORWARD_SPEED after occupants are seated when moving straight.
		if not keep_player_frozen then
			for i = 1, #exit_veh_entries do
				local a = exit_veh_entries[i]
				local e = a.handle
				if (not a.game_frozen) and valid_ent(e) and model_matches(e, a.model) then
					local is_player_veh = (e == self.self_mover and self.self_is_veh)
					local should_restore_fwd = (is_player_veh or (not stay)) and ((not is_player_veh) or keep_vel)
					if should_restore_fwd then
						local s = timeline:at(e, self.t_cursor, nil, exit_veh_out)
						if s ~= nil then
							local vx, vy, vz = safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0)
							local speed = m_sqrt(vx * vx + vy * vy + vz * vz)
							if speed > 2.0 and m_abs(vz) < 2.0 then
								local ok_f, fx, fy, fz = natives.get_forward_vector(e)
								if ok_f then
									local fwd_speed = vx * fx + vy * fy + vz * fz
									if fwd_speed > 2.0 and fwd_speed > 0.9 * speed then
										ncall("SET_VEHICLE_FORWARD_SPEED", "h,f32,b->", e, fwd_speed, false)
									end
								end
							end
						end
					end
				end
			end
		end
		table.clear(exit_veh_entries)

		-- Refresh out_state (keep raw velocity; zero only in anchor copy when keep_vel == false).
		update_out_state(self.t_cursor, (ped ~= nil) and timeline:at(ped, self.t_cursor, nil, exit_ped_out) or nil)

		if stay and timestop_ref ~= nil then
			local anchor_state = out_state
			if not keep_vel then
				fill_zero_vel_copy(zero_vel_state, out_state)
				anchor_state = zero_vel_state
			end
			if type(timestop_ref.update_anchor) == "function" then
				pcall(timestop_ref.update_anchor, timestop_ref, anchor_state)
			end
			if type(timestop_ref.is_active) == "function" and timestop_ref:is_active() and type(timestop_ref.refreeze_world) == "function" then
				pcall(timestop_ref.refreeze_world, timestop_ref)
			end
		end

		-- Cut undone future across timeline and aux histories; sync clock back to cursor.
		-- Reset sampling/cache cooldowns so multi-rewind recording resumes immediately (never frozen for Δs).
		timeline:cut(self.t_cursor)
		self.t_clock = self.t_cursor
		self.t_began = m_min(self.t_began, self.t_cursor)
		last_loadout_t = -1e9
		last_moment_t = -1e9
		last_scan_t = -1e9
		last_trim_t = -1e9
		for i = 1, #tracked_list do
			tracked_list[i].last_sample_t = -1.0
		end
		for _, dc in dmg_cache do
			dc.bucket = -1
		end
		prune_side_maps(ped, self.self_is_veh and self.self_mover or nil)
		self.rewinding = false
		self.active = false

		-- Arm post-exit timers.
		post_exit_t = 0.0
		deaf_until = K_DEAF_DURATION_S
		local mom = (type(timeline.moment_at) == "function") and timeline:moment_at(self.t_cursor, mom_out) or nil
		local target_stars = (mom ~= nil and is_finite(mom.stars)) and m_floor(mom.stars) or last_target_stars
		if calm_active then
			if target_stars == 0 then
				calm_until = K_CALM_DURATION_S
			else
				restore_wanted_calm(ped)
				calm_until = 0.0
			end
		else
			calm_until = 0.0
		end

		table.clear(active_list)
		table.clear(whole)
		table.clear(put_out)
		has_last_pos = false
		if ped ~= nil and valid_ent(ped) then
			local ok_p, px, py, pz = natives.get_coords(ped, true)
			if ok_p then
				has_last_pos = true
				last_px, last_py, last_pz = px, py, pz
			end
		end
		return true, out_state
	end

	function self:post_exit_step(dt: number)
		if (not self.enabled) or self.rewinding then
			return
		end
		local safe_dt = (is_finite(dt) and dt > 0.0) and dt or 0.0
		post_exit_t += safe_dt

		-- Retry velocity push queue (0.15 s).
		for i = #push_queue, 1, -1 do
			local item = push_queue[i]
			if post_exit_t >= item.until_t or not valid_ent(item.handle) or not model_matches(item.handle, item.model) then
				table.remove(push_queue, i)
			else
				local ok_v, vx, vy = natives.get_speed_vector(item.handle, false)
				local target_xy = m_sqrt(item.vx * item.vx + item.vy * item.vy)
				local cur_xy = ok_v and m_sqrt(vx * vx + vy * vy) or 0.0
				if cur_xy < 0.5 * target_xy then
					ncall("SET_ENTITY_VELOCITY", "h,v3->", item.handle, item.vx, item.vy, item.vz)
				end
			end
		end

		-- Retry engine start queue (1.5 s, every 0.2 s).
		for i = #start_queue, 1, -1 do
			local item = start_queue[i]
			if post_exit_t >= item.until_t or not valid_ent(item.handle) or not model_matches(item.handle, item.model) or is_dead_live(item.handle, "veh") then
				table.remove(start_queue, i)
			elseif post_exit_t >= item.next_t then
				ncall("SET_VEHICLE_ENGINE_ON", "h,b,b,b->", item.handle, true, true, false)
				item.next_t = post_exit_t + K_START_INTERVAL_S
			end
		end

		-- Keep clearing shocking events until deaf window (0.4 s) expires, then unmute peds.
		if next(deaf) ~= nil then
			ncall("REMOVE_ALL_SHOCKING_EVENTS", "b->", false)
			if post_exit_t >= deaf_until then
				release_deaf_peds()
			end
		end

		-- Restore wanted cap & re-enable wanted level after calm window (1.0 s).
		if calm_active and post_exit_t >= calm_until then
			restore_wanted_calm(self.player_ped)
		end
	end

	function self:force_cleanup()
		pcall(give_view_back, true)
		if self.self_ped ~= nil and valid_ent(self.self_ped) then
			pcall(ncall, "SET_ENTITY_INVINCIBLE", "h,b->", self.self_ped, false)
		end
		pcall(natives.set_time_scale, 1.0)
		pcall(restore_wanted_calm, self.self_ped or self.player_ped)
		pcall(release_deaf_peds)
		for i = 1, #active_list do
			local a = active_list[i]
			if a.alive and (not a.game_frozen) and valid_ent(a.handle) and model_matches(a.handle, a.model) then
				pcall(natives.freeze, a.handle, false)
				a.live.frozen = false
			end
		end
		clear_ephemeral()
		self.rewinding = false
		self.active = false
	end

	if (not self.enabled) and type(timeline.release) == "function" then
		timeline:release()
	end

	return self
end

return M
