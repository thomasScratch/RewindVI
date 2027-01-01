--!nonstrict
-- rewindvi_ringbuf.luau — Pure-Luau packed-buffer unified per-entity timeline.
-- Clean-room Luau re-implementation of Tenet-VI's Timeline algorithms (zero game/native calls):
--   - Growable packed Luau `buffer` ring slabs (112 B/sample, f64 timestamp, zero per-sample tables).
--   - Single unified horizon across player, peds, vehicles, objects, projectiles, and aux histories.
--   - Handle-reuse reset when entity model/kind changes; bracket preservation across horizon cutoffs.
--   - Gap rule with drove_off exception for moving non-rail vehicles; teleport guard M.moved().
--   - Hierarchical vehicle damage helpers (auto 0..1 vs 0..1000 health scale, inverted loosen_parts).
--   - Order-2 ZXY Euler/quaternion interpolation with wrapped Euler fast-path and NaN/Inf guards.
--   - Zero-alloc hot paths: add(), push_*(), at(key,t,kg,out?), moment_at(t,out?), loadout_at(t,out?), shot_at(t,out?).
--     NOTE: When `out_tbl` is omitted, lookup methods return a reused internal scratch table.
-- UTF-8 without BOM.

local M = {}

M.DEFAULT_HORIZON_S = 15.0
M.MIN_HORIZON_S = 2.0
M.MAX_HORIZON_S = 60.0
M.DEFAULT_MAX_TRACKS = 96
M.MIN_MAX_TRACKS = 1
M.HARD_MAX_TRACKS = 128
M.K_GONE = 1.0
M.K_FASTEST = 90.0
M.K_TELEPORT = 30.0
M.K_SAMPLE_CLOSE = 0.05
M.K_SAMPLE_MID = 0.12
M.K_SAMPLE_FAR = 0.30
M.K_SAMPLE_REST = 0.40
M.K_MAX_SHOTS = 320
M.K_MAX_MOMENTS = 128
M.K_MAX_LOADOUT = 320
M.K_MAX_PLAYER_SAMPLES = 320
M.K_MAX_ENTITY_SAMPLES = 160
M.K_MAX_OBJ_SAMPLES = 64
M.K_MAX_TRACK_SAMPLES = 320
M.K_MAX_AMMO_TYPES = 24
M.SAMPLE_STRIDE = 112
M.SHOT_STRIDE = 40
M.MOMENT_STRIDE = 24
M.LOADOUT_STRIDE = 120

local INIT_PLAYER_CAP = 32
local INIT_ENTITY_CAP = 16
local INIT_SHOT_CAP = 32
local INIT_MOMENT_CAP = 16
local INIT_LOADOUT_CAP = 16
local K_AUX_GRACE_S = 1.0
local K_SHOT_CUT_DIST = 8.0
local K_AT_REST_EPS = 0.005
local K_STILL_SPEED_SQ = 0.05 * 0.05
local K_EULER_LERP_MAX = 1.0
local K_MIN_DT = 1e-4
local K_GIMBAL_SIN = 0.9999
local K_DIST_CLOSE = 45.0
local K_DIST_MID = 100.0
local K_DIRT_MAX = 15.0
local K_MAX_VEH_ID = 65535
local TWO_PI = 2.0 * math.pi
local MOD32 = 0x100000000

-- Sample byte offsets (112 B, 8-byte aligned for f64 t)
local OFF_T = 0
local OFF_PX, OFF_PY, OFF_PZ = 8, 12, 16
local OFF_RX, OFF_RY, OFF_RZ = 20, 24, 28
local OFF_VX, OFF_VY, OFF_VZ = 32, 36, 40
local OFF_WX, OFF_WY, OFF_WZ = 44, 48, 52
local OFF_HEALTH, OFF_ENGINE, OFF_BODY, OFF_TANK = 56, 60, 64, 68
local OFF_LOOSEN, OFF_RAIL_SPEED = 72, 76
local OFF_FLAGS, OFF_MODEL = 80, 84
local OFF_BROKEN_PARTS, OFF_BROKEN_GROUPS = 88, 92
local OFF_VEH_ID, OFF_DIRT_U16 = 96, 98
local OFF_SEAT, OFF_TYRES, OFF_DOORS, OFF_WINDOWS, OFF_SWITCHES = 100, 101, 102, 103, 104
local OFF_DOOR_ANGLES = 105 -- 6 * u8 [105..110], pad 111

-- Sample flag bits
local F_IS_VEH = 0x00000001
local F_IS_OBJ = 0x00000002
local F_IS_RAIL = 0x00000004
local F_IS_PROJ = 0x00000008
local F_SINCE = 0x00000010
local F_DEAD = 0x00000020
local F_DOWN = 0x00000040
local F_BROKEN = 0x00000080
local F_ENGINE_ON = 0x00000100
local F_HAS_HEALTH = 0x00000200
local F_HAS_ENGINE = 0x00000400
local F_HAS_BODY = 0x00000800
local F_HAS_TANK = 0x00001000
local F_HAS_DIRT = 0x00002000
local F_HAS_BROKEN_PARTS = 0x00004000
local F_HAS_BROKEN_GROUPS = 0x00008000
local F_HAS_LOOSEN_PARTS = 0x00010000
local F_HAS_RAIL_SPEED = 0x00020000
local F_HAS_SWITCHES = 0x00040000
local F_HAS_DOOR_ANGLES = 0x00080000
local F_HAS_TYRES = 0x00100000
local F_HAS_DOORS_MASK = 0x00200000
local F_HAS_WINDOWS = 0x00400000
local F_HAS_LOCK = 0x00800000
local F_KIND_SHIFT = 24
local F_KIND_MASK = 0x07
local F_LOCK_SHIFT = 27
local F_LOCK_MASK = 0x0F

-- Switch byte bits
local SW_ENGINE = 0x01
local SW_SIREN = 0x02
local SW_ALARM = 0x04
local SW_LIGHTS = 0x08
local SW_HANDBRAKE = 0x10

-- Kind codes
local KIND_NONE, KIND_PLAYER, KIND_PED, KIND_VEH, KIND_OBJ, KIND_PROJ = 0, 1, 2, 3, 4, 5
local KIND_TO_NAME = {
	[KIND_PLAYER] = "player",
	[KIND_PED] = "ped",
	[KIND_VEH] = "veh",
	[KIND_OBJ] = "obj",
	[KIND_PROJ] = "proj",
}

-- Moment presence bits
local MF_H, MF_M, MF_S, MF_DAY, MF_MONTH, MF_YEAR, MF_STARS, MF_SCORE = 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80
-- Loadout presence bits
local LF_HAS_WEAPON = 0x01000000
local LF_HAS_CLIP = 0x02000000

local m_abs, m_asin, m_atan2 = math.abs, math.asin, math.atan2
local m_cos, m_floor, m_huge = math.cos, math.floor, math.huge
local m_max, m_min, m_pi, m_sin, m_sqrt = math.max, math.min, math.pi, math.sin, math.sqrt
local band, bor, bnot, lshift, rshift = bit32.band, bit32.bor, bit32.bnot, bit32.lshift, bit32.rshift
local b_create, b_copy, b_len = buffer.create, buffer.copy, buffer.len
local b_readu8, b_readi8, b_readu16, b_readu32, b_readi32, b_readf32, b_readf64 =
	buffer.readu8, buffer.readi8, buffer.readu16, buffer.readu32, buffer.readi32, buffer.readf32, buffer.readf64
local b_writeu8, b_writei8, b_writeu16, b_writeu32, b_writei32, b_writef32, b_writef64 =
	buffer.writeu8, buffer.writei8, buffer.writeu16, buffer.writeu32, buffer.writei32, buffer.writef32, buffer.writef64

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= m_huge and x ~= -m_huge
end

local function safe_num(x: any, fallback: number): number
	return if is_finite(x) then x else fallback
end

local function clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

local function wrap_rad(a: number): number
	if not is_finite(a) then
		return 0.0
	end
	return ((a + m_pi) % TWO_PI) - m_pi
end

local function norm_u32(x: any): number
	if not is_finite(x) then
		return 0
	end
	return m_floor(x) % MOD32
end

local function clamp_u8(x: any): number
	if not is_finite(x) then
		return 0
	end
	local v = m_floor(x)
	return if v < 0 then 0 elseif v > 255 then 255 else v
end

local function clamp_i8(x: any): number
	if not is_finite(x) then
		return -1
	end
	local v = m_floor(x)
	return if v < -128 then -128 elseif v > 127 then 127 else v
end

local function clamp_i32(x: any): number
	if not is_finite(x) then
		return 0
	end
	local v = m_floor(x)
	return if v < -2147483648 then -2147483648 elseif v > 2147483647 then 2147483647 else v
end

local function encode_kind(kind: any): number
	if kind == "player" then return KIND_PLAYER
	elseif kind == "ped" then return KIND_PED
	elseif kind == "veh" then return KIND_VEH
	elseif kind == "obj" then return KIND_OBJ
	elseif kind == "proj" then return KIND_PROJ
	end
	return KIND_NONE
end

local function track_caps_for(kind: any, is_player_veh: boolean?): (number, number)
	if kind == "player" or is_player_veh == true then
		return INIT_PLAYER_CAP, M.K_MAX_PLAYER_SAMPLES
	elseif kind == "obj" then
		return INIT_ENTITY_CAP, M.K_MAX_OBJ_SAMPLES
	end
	return INIT_ENTITY_CAP, M.K_MAX_ENTITY_SAMPLES
end

local function is_veh_state(s: any): boolean
	return s ~= nil and (s.is_veh == true or s.kind == "veh")
end

local function moved_scalars(
	at: number, apx: number, apy: number, apz: number, a_veh: boolean,
	bt: number, bpx: number, bpy: number, bpz: number, b_veh: boolean
): boolean
	if not (is_finite(at) and is_finite(bt)
		and is_finite(apx) and is_finite(apy) and is_finite(apz)
		and is_finite(bpx) and is_finite(bpy) and is_finite(bpz)) then
		return false
	end
	local dx, dy, dz = bpx - apx, bpy - apy, bpz - apz
	local dist_sq = dx * dx + dy * dy + dz * dz
	if not is_finite(dist_sq) then
		return false
	end
	if dist_sq <= M.K_TELEPORT * M.K_TELEPORT then
		return true
	end
	if a_veh or b_veh then
		local max_d = M.K_FASTEST * m_abs(bt - at)
		return max_d > 0.0 and dist_sq <= max_d * max_d
	end
	return false
end

local function shallow_copy_into(src: any, dst: any)
	for k in dst do
		dst[k] = nil
	end
	for k, v in src do
		dst[k] = v
	end
end

local function quat_norm(qx: number, qy: number, qz: number, qw: number): (number, number, number, number)
	if not (is_finite(qx) and is_finite(qy) and is_finite(qz) and is_finite(qw)) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local n2 = qx * qx + qy * qy + qz * qz + qw * qw
	if not (is_finite(n2) and n2 > 0.0) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local inv = 1.0 / m_sqrt(n2)
	return qx * inv, qy * inv, qz * inv, qw * inv
end

-- RAGE order-2 intrinsic Z-X-Y Euler (radians): R = Rz(rz) * Rx(rx) * Ry(ry).
-- Matches rewindvi_math3d.euler_to_quat(..., false).
function M.euler_to_quat_zxy(rx: number, ry: number, rz: number): (number, number, number, number)
	if not (is_finite(rx) and is_finite(ry) and is_finite(rz)) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = m_cos(hx), m_sin(hx)
	local cy, sy = m_cos(hy), m_sin(hy)
	local cz, sz = m_cos(hz), m_sin(hz)
	return quat_norm(
		cz * sx * cy - sz * cx * sy,
		cz * cx * sy + sz * sx * cy,
		sz * cx * cy + cz * sx * sy,
		cz * cx * cy - sz * sx * sy
	)
end

-- Exact inverse of euler_to_quat_zxy with gimbal-lock guard at |sx| >= 0.9999.
function M.quat_to_euler_zxy(qx: number, qy: number, qz: number, qw: number): (number, number, number)
	local x, y, z, w = quat_norm(qx, qy, qz, qw)
	local sx = 2.0 * (y * z + x * w)
	if sx >= K_GIMBAL_SIN then
		return m_pi * 0.5, 0.0, m_atan2(2.0 * (x * y + z * w), 1.0 - 2.0 * (y * y + z * z))
	elseif sx <= -K_GIMBAL_SIN then
		return -m_pi * 0.5, 0.0, m_atan2(2.0 * (x * y + z * w), 1.0 - 2.0 * (y * y + z * z))
	end
	return m_asin(clamp(sx, -1.0, 1.0)),
		m_atan2(2.0 * (y * w - x * z), 1.0 - 2.0 * (x * x + y * y)),
		m_atan2(2.0 * (z * w - x * y), 1.0 - 2.0 * (x * x + z * z))
end

-- Shortest-hemisphere normalized quaternion lerp converted back to order-2 ZXY Euler (radians).
function M.turn_between(
	ax: number, ay: number, az: number,
	bx: number, by: number, bz: number,
	f: number
): (number, number, number)
	local fc = clamp(safe_num(f, 0.0), 0.0, 1.0)
	local sax, say, saz = safe_num(ax, 0.0), safe_num(ay, 0.0), safe_num(az, 0.0)
	local sbx, sby, sbz = safe_num(bx, sax), safe_num(by, say), safe_num(bz, saz)
	local qax, qay, qaz, qaw = M.euler_to_quat_zxy(sax, say, saz)
	local qbx, qby, qbz, qbw = M.euler_to_quat_zxy(sbx, sby, sbz)
	if qax * qbx + qay * qby + qaz * qbz + qaw * qbw < 0.0 then
		qbx, qby, qbz, qbw = -qbx, -qby, -qbz, -qbw
	end
	local u = 1.0 - fc
	local qx = qax * u + qbx * fc
	local qy = qay * u + qby * fc
	local qz = qaz * u + qbz * fc
	local qw = qaw * u + qbw * fc
	local n2 = qx * qx + qy * qy + qz * qz + qw * qw
	if not is_finite(n2) or n2 < 1e-8 then
		if fc < 0.5 then
			return sax, say, saz
		end
		return sbx, sby, sbz
	end
	local inv = 1.0 / m_sqrt(n2)
	return M.quat_to_euler_zxy(qx * inv, qy * inv, qz * inv, qw * inv)
end

-- World-frame angular velocity (rad/s) from order-2 ZXY Euler endpoints over dt.
function M.spin_between(
	ax: number, ay: number, az: number,
	bx: number, by: number, bz: number,
	dt: number
): (number, number, number)
	if not (is_finite(dt) and dt > K_MIN_DT) then
		return 0.0, 0.0, 0.0
	end
	if not (is_finite(ax) and is_finite(ay) and is_finite(az) and is_finite(bx) and is_finite(by) and is_finite(bz)) then
		return 0.0, 0.0, 0.0
	end
	local qax, qay, qaz, qaw = M.euler_to_quat_zxy(ax, ay, az)
	local qbx, qby, qbz, qbw = M.euler_to_quat_zxy(bx, by, bz)
	local cx, cy, cz, cw = -qax, -qay, -qaz, qaw
	local dx, dy, dz, dw = quat_norm(
		qbw * cx + qbx * cw + qby * cz - qbz * cy,
		qbw * cy - qbx * cz + qby * cw + qbz * cx,
		qbw * cz + qbx * cy - qby * cx + qbz * cw,
		qbw * cw - qbx * cx - qby * cy - qbz * cz
	)
	if dw < 0.0 then
		dx, dy, dz, dw = -dx, -dy, -dz, -dw
	end
	local vlen = m_sqrt(dx * dx + dy * dy + dz * dz)
	if not is_finite(vlen) or vlen < 1e-5 then
		return 0.0, 0.0, 0.0
	end
	local angle = wrap_rad(2.0 * m_atan2(vlen, dw))
	local s = angle / (vlen * dt)
	if not is_finite(s) then
		return 0.0, 0.0, 0.0
	end
	return dx * s, dy * s, dz * s
end

-- Teleport guard: true when displacement is within 30 m, or within 90 m/s * dt for vehicles.
function M.moved(a: any, b: any): boolean
	if a == nil or b == nil then
		return false
	end
	return moved_scalars(a.t, a.px, a.py, a.pz, is_veh_state(a), b.t, b.px, b.py, b.pz, is_veh_state(b))
end

function M.health_scale(peak: number): number
	return if is_finite(peak) and peak > 2.0 then 1000.0 else 1.0
end

function M.is_still(s: any): boolean
	if s == nil then
		return true
	end
	local vx, vy, vz = safe_num(s.vx, 0.0), safe_num(s.vy, 0.0), safe_num(s.vz, 0.0)
	return (vx * vx + vy * vy + vz * vz) < K_STILL_SPEED_SQ
end

function M.sample_interval(dist_m: number, is_object: boolean?, is_at_rest: boolean?): number
	if is_object then
		return if is_at_rest then M.K_SAMPLE_REST else M.K_SAMPLE_CLOSE
	end
	if not is_finite(dist_m) or dist_m <= K_DIST_CLOSE then
		return M.K_SAMPLE_CLOSE
	elseif dist_m <= K_DIST_MID then
		return M.K_SAMPLE_MID
	end
	return M.K_SAMPLE_FAR
end

-- Hierarchical vehicle damage decision comparing target historical state `then_s` vs live state `now_s`.
-- Auto-detects 0..1 (GTA VI) vs 0..1000 (legacy) health scale. `loosen_parts` is inverted (1.0 intact -> drops).
function M.repair_for(then_s: any, now_s: any): any
	local peak = m_max(
		safe_num(then_s and then_s.engine, 0.0),
		safe_num(now_s and now_s.engine, 0.0),
		safe_num(then_s and then_s.body, 0.0),
		safe_num(now_s and now_s.body, 0.0),
		safe_num(then_s and then_s.tank, 0.0),
		safe_num(now_s and now_s.tank, 0.0)
	)
	local scale = M.health_scale(peak)
	local out = {
		any = false,
		whole = false,
		scale = scale,
		fix_tyres = 0,
		rebreak_tyres = 0,
		rebreak_doors = 0,
		rebreak_windows = 0,
	}
	if then_s == nil or now_s == nil or then_s.dead == true then
		return out
	end

	local then_tyres = if is_finite(then_s.tyres) then m_floor(then_s.tyres) else 0
	local now_tyres = if is_finite(now_s.tyres) then m_floor(now_s.tyres) else 0
	local then_doors = if is_finite(then_s.doors) then m_floor(then_s.doors) else 0
	local now_doors = if is_finite(now_s.doors) then m_floor(now_s.doors) else 0
	local then_windows = if is_finite(then_s.windows) then m_floor(then_s.windows) else 0
	local now_windows = if is_finite(now_s.windows) then m_floor(now_s.windows) else 0

	local new_tyres = band(now_tyres, bnot(then_tyres))
	local new_doors = band(now_doors, bnot(then_doors))
	local new_windows = band(now_windows, bnot(then_windows))
	local bp_up = is_finite(then_s.broken_parts) and is_finite(now_s.broken_parts)
		and now_s.broken_parts > then_s.broken_parts
	local loosen_dropped = is_finite(then_s.loosen_parts) and is_finite(now_s.loosen_parts)
		and (then_s.loosen_parts - now_s.loosen_parts) > 0.01

	local lost, before = 0.0, 0.0
	if is_finite(then_s.body) and is_finite(now_s.body) then
		lost = (then_s.body - now_s.body) / scale
		before = (scale - then_s.body) / scale
	end
	local engine_drop = if is_finite(then_s.engine) and is_finite(now_s.engine) then (then_s.engine - now_s.engine) / scale else 0.0
	local tank_drop = if is_finite(then_s.tank) and is_finite(now_s.tank) then (then_s.tank - now_s.tank) / scale else 0.0

	local whole = (now_s.dead == true)
		or (new_doors ~= 0)
		or (new_windows ~= 0)
		or bp_up
		or loosen_dropped
		or (lost > 0.01 and lost >= before)

	out.whole = whole
	out.any = whole or (new_tyres ~= 0) or (lost > 0.01) or (engine_drop > 0.01) or (tank_drop > 0.01)
	if whole then
		out.rebreak_tyres = then_tyres
		out.rebreak_doors = then_doors
		out.rebreak_windows = then_windows
	else
		out.fix_tyres = new_tyres
	end
	return out
end

-- True if any sample strictly before `target_s.t` is cleaner than `target_s` by more than `current_dents`
-- (same body health scale as sample.body; pass `target_s.body - live.body` or 0). Works on packed buffer tracks & mock tables.
function M.harder_before(track: any, target_s: any, current_dents: number?): boolean
	if track == nil or target_s == nil or not is_finite(target_s.t) or not is_finite(target_s.body) then
		return false
	end
	local target_t = target_s.t
	local target_body = target_s.body
	local dents = m_max(0.0, safe_num(current_dents, 0.0))

	if track.buf ~= nil and track.len ~= nil then
		local len = track.len
		if len == 0 then
			return false
		end
		local buf = track.buf
		local cap = track.cap
		local rhead = track.ring_head
		local peak = target_body
		for i = 0, len - 1 do
			local off = ((rhead + i) % cap) * M.SAMPLE_STRIDE
			if b_readf64(buf, off + OFF_T) >= target_t then
				break
			end
			if band(b_readu32(buf, off + OFF_FLAGS), F_HAS_BODY) ~= 0 then
				local sb = b_readf32(buf, off + OFF_BODY)
				if is_finite(sb) and sb > peak then
					peak = sb
				end
			end
		end
		local thr = m_max(0.01 * M.health_scale(peak), dents)
		for i = 0, len - 1 do
			local off = ((rhead + i) % cap) * M.SAMPLE_STRIDE
			if b_readf64(buf, off + OFF_T) >= target_t then
				break
			end
			if band(b_readu32(buf, off + OFF_FLAGS), F_HAS_BODY) ~= 0 then
				local sb = b_readf32(buf, off + OFF_BODY)
				if is_finite(sb) and (sb - target_body) > thr then
					return true
				end
			end
		end
		return false
	end

	-- Legacy table fallback for mock tracks
	local samples = track.samples
	if samples == nil or track.head > track.tail then
		return false
	end
	local peak = target_body
	for i = track.head, track.tail do
		local s = samples[i]
		if s.t >= target_t then break end
		if is_finite(s.body) and s.body > peak then peak = s.body end
	end
	local thr = m_max(0.01 * M.health_scale(peak), dents)
	for i = track.head, track.tail do
		local s = samples[i]
		if s.t >= target_t then break end
		if is_finite(s.body) and (s.body - target_body) > thr then
			return true
		end
	end
	return false
end

-- True if any sample strictly before `target_s.t` was more intact. Works on packed buffer tracks & mock tables.
function M.wholer_before(track: any, target_s: any): boolean
	if track == nil or target_s == nil or not is_finite(target_s.t) then
		return false
	end
	local target_t = target_s.t
	local t_bp = is_finite(target_s.broken_parts) and target_s.broken_parts or nil
	local t_bg = is_finite(target_s.broken_groups) and target_s.broken_groups or nil
	local t_lp = is_finite(target_s.loosen_parts) and target_s.loosen_parts or nil
	local t_brk = (target_s.broken == true)

	if track.buf ~= nil and track.len ~= nil then
		local len = track.len
		if len == 0 then
			return false
		end
		local buf = track.buf
		local cap = track.cap
		local rhead = track.ring_head
		for i = 0, len - 1 do
			local off = ((rhead + i) % cap) * M.SAMPLE_STRIDE
			if b_readf64(buf, off + OFF_T) >= target_t then
				break
			end
			local flags = b_readu32(buf, off + OFF_FLAGS)
			if t_bp ~= nil and band(flags, F_HAS_BROKEN_PARTS) ~= 0 and b_readf32(buf, off + OFF_BROKEN_PARTS) < t_bp then
				return true
			end
			if t_bg ~= nil and band(flags, F_HAS_BROKEN_GROUPS) ~= 0 and b_readf32(buf, off + OFF_BROKEN_GROUPS) < t_bg then
				return true
			end
			if t_lp ~= nil and band(flags, F_HAS_LOOSEN_PARTS) ~= 0 and b_readf32(buf, off + OFF_LOOSEN) > t_lp + 0.01 then
				return true
			end
			if t_brk and band(flags, F_BROKEN) == 0 then
				return true
			end
		end
		return false
	end

	local samples = track.samples
	if samples == nil or track.head > track.tail then
		return false
	end
	for i = track.head, track.tail do
		local s = samples[i]
		if s.t >= target_t then break end
		if t_bp ~= nil and is_finite(s.broken_parts) and s.broken_parts < t_bp then return true end
		if t_bg ~= nil and is_finite(s.broken_groups) and s.broken_groups < t_bg then return true end
		if t_lp ~= nil and is_finite(s.loosen_parts) and s.loosen_parts > t_lp + 0.01 then return true end
		if t_brk and s.broken == false then return true end
	end
	return false
end

local function blend_rot(
	ax: number, ay: number, az: number,
	bx: number, by: number, bz: number,
	fc: number
): (number, number, number)
	local sax, say, saz = safe_num(ax, 0.0), safe_num(ay, 0.0), safe_num(az, 0.0)
	local sbx, sby, sbz = safe_num(bx, sax), safe_num(by, say), safe_num(bz, saz)
	local dx = wrap_rad(sbx - sax)
	local dy = wrap_rad(sby - say)
	local dz = wrap_rad(sbz - saz)
	if m_abs(dx) <= K_EULER_LERP_MAX and m_abs(dy) <= K_EULER_LERP_MAX and m_abs(dz) <= K_EULER_LERP_MAX then
		return sax + dx * fc, say + dy * fc, saz + dz * fc
	end
	return M.turn_between(sax, say, saz, sbx, sby, sbz, fc)
end

-- Blends two bracketed Lua state tables into `out_tbl` (or a fresh table if omitted).
-- Discrete flags stay from `older`. Guards teleport jumps via M.moved() and sanitizes NaN/Inf.
function M.blend_state(older: any, newer: any, f: number, out_tbl: any?): any
	if older == nil then
		return nil
	end
	local out = if out_tbl ~= nil then out_tbl else {}
	local saved_da = out._da
	local saved_sw = out._sw
	shallow_copy_into(older, out)
	if saved_da ~= nil then out._da = saved_da end
	if saved_sw ~= nil then out._sw = saved_sw end

	if type(older.door_angles) == "table" then
		local da = out._da or {}
		out._da = da
		shallow_copy_into(older.door_angles, da)
		out.door_angles = da
	end
	if type(older.doors) == "table" then
		local dm = {}
		shallow_copy_into(older.doors, dm)
		out.doors = dm
	end
	if type(older.switches) == "table" then
		local sw = out._sw or {}
		out._sw = sw
		shallow_copy_into(older.switches, sw)
		out.switches = sw
	end
	if type(older.wheels) == "table" then
		local ws = {}
		for i, w in older.wheels do
			if type(w) == "table" then
				local nw = {}
				shallow_copy_into(w, nw)
				ws[i] = nw
			else
				ws[i] = w
			end
		end
		out.wheels = ws
	end

	if newer == nil or not M.moved(older, newer) then
		return out
	end
	local fc = clamp(safe_num(f, 0.0), 0.0, 1.0)
	local ot = safe_num(older.t, 0.0)
	out.t = ot + (safe_num(newer.t, ot) - ot) * fc

	if is_finite(older.px) and is_finite(newer.px) then out.px = older.px + (newer.px - older.px) * fc end
	if is_finite(older.py) and is_finite(newer.py) then out.py = older.py + (newer.py - older.py) * fc end
	if is_finite(older.pz) and is_finite(newer.pz) then out.pz = older.pz + (newer.pz - older.pz) * fc end
	if is_finite(older.vx) and is_finite(newer.vx) then out.vx = older.vx + (newer.vx - older.vx) * fc end
	if is_finite(older.vy) and is_finite(newer.vy) then out.vy = older.vy + (newer.vy - older.vy) * fc end
	if is_finite(older.vz) and is_finite(newer.vz) then out.vz = older.vz + (newer.vz - older.vz) * fc end
	if is_finite(older.rx) or is_finite(older.ry) or is_finite(older.rz) then
		out.rx, out.ry, out.rz = blend_rot(older.rx, older.ry, older.rz, newer.rx, newer.ry, newer.rz, fc)
	end
	if is_finite(older.rail_speed) and is_finite(newer.rail_speed) then
		out.rail_speed = older.rail_speed + (newer.rail_speed - older.rail_speed) * fc
	end
	if type(older.doors) == "table" and type(newer.doors) == "table" then
		for k, av in older.doors do
			local bv = newer.doors[k]
			if is_finite(av) and is_finite(bv) then
				out.doors[k] = av + (bv - av) * fc
			end
		end
	end
	if type(older.door_angles) == "table" and type(newer.door_angles) == "table" then
		for k, av in older.door_angles do
			local bv = newer.door_angles[k]
			if is_finite(av) and is_finite(bv) then
				out.door_angles[k] = av + (bv - av) * fc
			end
		end
	end
	if type(older.wheels) == "table" and type(newer.wheels) == "table" then
		for i, aw in older.wheels do
			local bw = newer.wheels[i]
			if type(aw) == "table" and type(bw) == "table" then
				local ow = out.wheels[i]
				if is_finite(aw.speed) and is_finite(bw.speed) then
					ow.speed = aw.speed + (bw.speed - aw.speed) * fc
				end
				if is_finite(aw.spin) and is_finite(bw.spin) then
					ow.spin = aw.spin + wrap_rad(bw.spin - aw.spin) * fc
				end
			end
		end
	end
	return out
end

-- ---- Packed Ring Helpers ----

local function make_ring(init_cap: number, max_cap: number, stride: number)
	return {
		buf = b_create(init_cap * stride) :: buffer?,
		init_cap = init_cap,
		cap = init_cap,
		max_cap = max_cap,
		stride = stride,
		ring_head = 0,
		len = 0,
	}
end

local function release_ring(r: any)
	if r == nil then
		return
	end
	r.buf = nil
	r.cap = 0
	r.ring_head = 0
	r.len = 0
end

local function ring_bytes(r: any): number
	return if r ~= nil and r.buf ~= nil then b_len(r.buf) else 0
end

local function ring_grow(r: any): number
	local old_cap = r.cap
	if old_cap >= r.max_cap then
		return 0
	end
	local new_cap = m_min(old_cap * 2, r.max_cap)
	local stride = r.stride
	local new_buf = b_create(new_cap * stride)
	local len = r.len
	if len > 0 then
		local rhead = r.ring_head
		local first = m_min(len, old_cap - rhead)
		b_copy(new_buf, 0, r.buf, rhead * stride, first * stride)
		local rem = len - first
		if rem > 0 then
			b_copy(new_buf, first * stride, r.buf, 0, rem * stride)
		end
	end
	r.buf = new_buf
	r.cap = new_cap
	r.ring_head = 0
	return (new_cap - old_cap) * stride
end

local function ring_slot_off(r: any, logical_idx: number): number
	return ((r.ring_head + logical_idx) % r.cap) * r.stride
end

local function ring_pop_front(r: any)
	if r.len <= 0 then
		return
	end
	r.ring_head = (r.ring_head + 1) % r.cap
	r.len -= 1
	if r.len == 0 then
		r.ring_head = 0
	end
end

local function ring_pop_back(r: any)
	if r.len <= 0 then
		return
	end
	r.len -= 1
	if r.len == 0 then
		r.ring_head = 0
	end
end

local function ring_bsearch_bracket(r: any, t_cursor: number): (number, number)
	local buf = r.buf
	local cap = r.cap
	local rhead = r.ring_head
	local stride = r.stride
	local lo = 0
	local hi = r.len - 1
	while hi - lo > 1 do
		local mid = m_floor((lo + hi) * 0.5)
		if b_readf64(buf, ((rhead + mid) % cap) * stride) <= t_cursor then
			lo = mid
		else
			hi = mid
		end
	end
	return ((rhead + lo) % cap) * stride, ((rhead + hi) % cap) * stride
end

local function intern_veh(self: any, h: any): number
	if h == nil then
		return 0
	end
	local existing = self.veh_id_by_handle[h]
	if existing ~= nil then
		return existing
	end
	local id: number
	local free_n = self.veh_free_n
	if free_n > 0 then
		id = self.veh_free_ids[free_n]
		self.veh_free_ids[free_n] = nil
		self.veh_free_n = free_n - 1
	else
		if self.veh_next_id >= K_MAX_VEH_ID then
			return 0
		end
		self.veh_next_id += 1
		id = self.veh_next_id
	end
	self.veh_id_by_handle[h] = id
	self.veh_handle_by_id[id] = h
	self.veh_id_count += 1
	return id
end

local function prune_veh_ids(self: any)
	if self.veh_id_count == 0 then
		return
	end
	if self.track_count == 0 then
		table.clear(self.veh_id_by_handle)
		table.clear(self.veh_handle_by_id)
		table.clear(self.veh_free_ids)
		self.veh_free_n = 0
		self.veh_next_id = 0
		self.veh_id_count = 0
		return
	end
	local used = {}
	for _, tr in self.tracks do
		local buf, cap, rhead, len = tr.buf, tr.cap, tr.ring_head, tr.len
		for i = 0, len - 1 do
			local vid = b_readu16(buf, ((rhead + i) % cap) * M.SAMPLE_STRIDE + OFF_VEH_ID)
			if vid ~= 0 then
				used[vid] = true
			end
		end
	end
	for id, h in self.veh_handle_by_id do
		if not used[id] then
			self.veh_handle_by_id[id] = nil
			self.veh_id_by_handle[h] = nil
			self.veh_free_n += 1
			self.veh_free_ids[self.veh_free_n] = id
			self.veh_id_count -= 1
		end
	end
end

local function pack_sample(self: any, buf: buffer, off: number, s: any, t: number, vx: number, vy: number, vz: number, wx: number, wy: number, wz: number)
	local flags = lshift(band(encode_kind(s.kind), F_KIND_MASK), F_KIND_SHIFT)
	if s.is_veh == true or s.kind == "veh" then flags = bor(flags, F_IS_VEH) end
	if s.is_obj == true or s.kind == "obj" then flags = bor(flags, F_IS_OBJ) end
	if s.is_rail == true or s.rails == true then flags = bor(flags, F_IS_RAIL) end
	if s.is_proj == true or s.kind == "proj" then flags = bor(flags, F_IS_PROJ) end
	if s.since == true then flags = bor(flags, F_SINCE) end
	if s.dead == true then flags = bor(flags, F_DEAD) end
	if s.down == true then flags = bor(flags, F_DOWN) end
	if s.broken == true then flags = bor(flags, F_BROKEN) end
	if s.engine_on == true then flags = bor(flags, F_ENGINE_ON) end

	local health, engine, body, tank = 0.0, 0.0, 0.0, 0.0
	if is_finite(s.health) and s.has_health ~= false then health = s.health; flags = bor(flags, F_HAS_HEALTH) end
	if is_finite(s.engine) and s.has_engine ~= false then engine = s.engine; flags = bor(flags, F_HAS_ENGINE) end
	if is_finite(s.body) and s.has_body ~= false then body = s.body; flags = bor(flags, F_HAS_BODY) end
	if is_finite(s.tank) and s.has_tank ~= false then tank = s.tank; flags = bor(flags, F_HAS_TANK) end

	local dirt_u16 = 0
	if is_finite(s.dirt) and s.has_dirt ~= false then
		dirt_u16 = m_floor(clamp(s.dirt, 0.0, K_DIRT_MAX) * (65535.0 / K_DIRT_MAX) + 0.5)
		flags = bor(flags, F_HAS_DIRT)
	end

	local bp, bg, lp, rspd = 0.0, 0.0, 1.0, 0.0
	if is_finite(s.broken_parts) then bp = s.broken_parts; flags = bor(flags, F_HAS_BROKEN_PARTS) end
	if is_finite(s.broken_groups) then bg = s.broken_groups; flags = bor(flags, F_HAS_BROKEN_GROUPS) end
	if is_finite(s.loosen_parts) then lp = s.loosen_parts; flags = bor(flags, F_HAS_LOOSEN_PARTS) end
	if is_finite(s.rail_speed) then rspd = s.rail_speed; flags = bor(flags, F_HAS_RAIL_SPEED) end

	local tyres, doors_m, wins = 0, 0, 0
	if is_finite(s.tyres) then tyres = clamp_u8(s.tyres); flags = bor(flags, F_HAS_TYRES) end
	if is_finite(s.doors) then doors_m = clamp_u8(s.doors); flags = bor(flags, F_HAS_DOORS_MASK) end
	if is_finite(s.windows) then wins = clamp_u8(s.windows); flags = bor(flags, F_HAS_WINDOWS) end

	local sw_byte = 0
	if type(s.switches) == "table" then
		flags = bor(flags, F_HAS_SWITCHES)
		local sw = s.switches
		if sw.engine == true then sw_byte = bor(sw_byte, SW_ENGINE); flags = bor(flags, F_ENGINE_ON) end
		if sw.siren == true then sw_byte = bor(sw_byte, SW_SIREN) end
		if sw.alarm == true then sw_byte = bor(sw_byte, SW_ALARM) end
		if sw.lights == true then sw_byte = bor(sw_byte, SW_LIGHTS) end
		if sw.handbrake == true then sw_byte = bor(sw_byte, SW_HANDBRAKE) end
		if is_finite(sw.lock) then
			local lk = clamp(m_floor(sw.lock), 0, F_LOCK_MASK)
			flags = bor(flags, F_HAS_LOCK, lshift(lk, F_LOCK_SHIFT))
		end
	end

	local has_da = type(s.door_angles) == "table"
	if has_da then
		flags = bor(flags, F_HAS_DOOR_ANGLES)
		local da = s.door_angles
		for d = 0, 5 do
			local v = da[d]
			b_writeu8(buf, off + OFF_DOOR_ANGLES + d, if is_finite(v) then m_floor(clamp(v, 0.0, 1.0) * 255.0 + 0.5) else 0)
		end
	else
		for d = 0, 5 do
			b_writeu8(buf, off + OFF_DOOR_ANGLES + d, 0)
		end
	end

	b_writef64(buf, off + OFF_T, t)
	b_writef32(buf, off + OFF_PX, safe_num(s.px, 0.0))
	b_writef32(buf, off + OFF_PY, safe_num(s.py, 0.0))
	b_writef32(buf, off + OFF_PZ, safe_num(s.pz, 0.0))
	b_writef32(buf, off + OFF_RX, safe_num(s.rx, 0.0))
	b_writef32(buf, off + OFF_RY, safe_num(s.ry, 0.0))
	b_writef32(buf, off + OFF_RZ, safe_num(s.rz, 0.0))
	b_writef32(buf, off + OFF_VX, safe_num(vx, 0.0))
	b_writef32(buf, off + OFF_VY, safe_num(vy, 0.0))
	b_writef32(buf, off + OFF_VZ, safe_num(vz, 0.0))
	b_writef32(buf, off + OFF_WX, safe_num(wx, 0.0))
	b_writef32(buf, off + OFF_WY, safe_num(wy, 0.0))
	b_writef32(buf, off + OFF_WZ, safe_num(wz, 0.0))
	b_writef32(buf, off + OFF_HEALTH, health)
	b_writef32(buf, off + OFF_ENGINE, engine)
	b_writef32(buf, off + OFF_BODY, body)
	b_writef32(buf, off + OFF_TANK, tank)
	b_writef32(buf, off + OFF_LOOSEN, lp)
	b_writef32(buf, off + OFF_RAIL_SPEED, rspd)
	b_writeu32(buf, off + OFF_FLAGS, flags)
	b_writeu32(buf, off + OFF_MODEL, norm_u32(s.model))
	b_writef32(buf, off + OFF_BROKEN_PARTS, bp)
	b_writef32(buf, off + OFF_BROKEN_GROUPS, bg)
	b_writeu16(buf, off + OFF_VEH_ID, intern_veh(self, s.vehicle))
	b_writeu16(buf, off + OFF_DIRT_U16, dirt_u16)
	b_writei8(buf, off + OFF_SEAT, clamp_i8(s.seat))
	b_writeu8(buf, off + OFF_TYRES, tyres)
	b_writeu8(buf, off + OFF_DOORS, doors_m)
	b_writeu8(buf, off + OFF_WINDOWS, wins)
	b_writeu8(buf, off + OFF_SWITCHES, sw_byte)
	b_writeu8(buf, off + 111, 0)
end

local function ensure_subtables(out: any)
	if out._da == nil then
		out._da = { [0] = 0.0, [1] = 0.0, [2] = 0.0, [3] = 0.0, [4] = 0.0, [5] = 0.0 }
	end
	if out._sw == nil then
		out._sw = { engine = false, siren = false, alarm = false, lights = false, handbrake = false, lock = nil }
	end
end

local function unpack_sample_into(self: any, buf: buffer, off: number, out: any): any
	local flags = b_readu32(buf, off + OFF_FLAGS)
	local kind_code = band(rshift(flags, F_KIND_SHIFT), F_KIND_MASK)
	out.t = b_readf64(buf, off + OFF_T)
	out.kind = KIND_TO_NAME[kind_code]
	out.model = b_readu32(buf, off + OFF_MODEL)
	out.px = b_readf32(buf, off + OFF_PX)
	out.py = b_readf32(buf, off + OFF_PY)
	out.pz = b_readf32(buf, off + OFF_PZ)
	out.rx = b_readf32(buf, off + OFF_RX)
	out.ry = b_readf32(buf, off + OFF_RY)
	out.rz = b_readf32(buf, off + OFF_RZ)
	out.vx = b_readf32(buf, off + OFF_VX)
	out.vy = b_readf32(buf, off + OFF_VY)
	out.vz = b_readf32(buf, off + OFF_VZ)
	out.wx = b_readf32(buf, off + OFF_WX)
	out.wy = b_readf32(buf, off + OFF_WY)
	out.wz = b_readf32(buf, off + OFF_WZ)

	out.is_veh = band(flags, F_IS_VEH) ~= 0
	out.is_obj = band(flags, F_IS_OBJ) ~= 0
	out.is_rail = band(flags, F_IS_RAIL) ~= 0
	out.rails = out.is_rail
	out.is_proj = band(flags, F_IS_PROJ) ~= 0
	out.since = band(flags, F_SINCE) ~= 0
	out.dead = band(flags, F_DEAD) ~= 0
	out.down = band(flags, F_DOWN) ~= 0
	out.broken = band(flags, F_BROKEN) ~= 0
	out.engine_on = band(flags, F_ENGINE_ON) ~= 0

	local has_h = band(flags, F_HAS_HEALTH) ~= 0
	local has_e = band(flags, F_HAS_ENGINE) ~= 0
	local has_b = band(flags, F_HAS_BODY) ~= 0
	local has_t = band(flags, F_HAS_TANK) ~= 0
	local has_d = band(flags, F_HAS_DIRT) ~= 0
	out.has_health, out.health = has_h, if has_h then b_readf32(buf, off + OFF_HEALTH) else nil
	out.has_engine, out.engine = has_e, if has_e then b_readf32(buf, off + OFF_ENGINE) else nil
	out.has_body, out.body = has_b, if has_b then b_readf32(buf, off + OFF_BODY) else nil
	out.has_tank, out.tank = has_t, if has_t then b_readf32(buf, off + OFF_TANK) else nil
	out.has_dirt, out.dirt = has_d, if has_d then b_readu16(buf, off + OFF_DIRT_U16) * (K_DIRT_MAX / 65535.0) else nil

	out.broken_parts = if band(flags, F_HAS_BROKEN_PARTS) ~= 0 then b_readf32(buf, off + OFF_BROKEN_PARTS) else nil
	out.broken_groups = if band(flags, F_HAS_BROKEN_GROUPS) ~= 0 then b_readf32(buf, off + OFF_BROKEN_GROUPS) else nil
	out.loosen_parts = if band(flags, F_HAS_LOOSEN_PARTS) ~= 0 then b_readf32(buf, off + OFF_LOOSEN) else nil
	out.rail_speed = if band(flags, F_HAS_RAIL_SPEED) ~= 0 then b_readf32(buf, off + OFF_RAIL_SPEED) else nil

	local vid = b_readu16(buf, off + OFF_VEH_ID)
	out.vehicle = if vid ~= 0 then self.veh_handle_by_id[vid] else nil
	out.seat = b_readi8(buf, off + OFF_SEAT)
	out.tyres = if band(flags, F_HAS_TYRES) ~= 0 then b_readu8(buf, off + OFF_TYRES) else nil
	out.doors = if band(flags, F_HAS_DOORS_MASK) ~= 0 then b_readu8(buf, off + OFF_DOORS) else nil
	out.windows = if band(flags, F_HAS_WINDOWS) ~= 0 then b_readu8(buf, off + OFF_WINDOWS) else nil

	ensure_subtables(out)
	if band(flags, F_HAS_SWITCHES) ~= 0 then
		local swb = b_readu8(buf, off + OFF_SWITCHES)
		local sw = out._sw
		sw.engine = band(swb, SW_ENGINE) ~= 0
		sw.siren = band(swb, SW_SIREN) ~= 0
		sw.alarm = band(swb, SW_ALARM) ~= 0
		sw.lights = band(swb, SW_LIGHTS) ~= 0
		sw.handbrake = band(swb, SW_HANDBRAKE) ~= 0
		sw.lock = if band(flags, F_HAS_LOCK) ~= 0 then band(rshift(flags, F_LOCK_SHIFT), F_LOCK_MASK) else nil
		out.switches = sw
	else
		out.switches = nil
	end
	if band(flags, F_HAS_DOOR_ANGLES) ~= 0 then
		local da = out._da
		for d = 0, 5 do
			da[d] = b_readu8(buf, off + OFF_DOOR_ANGLES + d) * (1.0 / 255.0)
		end
		out.door_angles = da
	else
		out.door_angles = nil
	end
	return out
end

local function blend_from_buf_into(self: any, buf: buffer, off_a: number, off_b: number, f: number, out: any): any
	unpack_sample_into(self, buf, off_a, out)
	local fa = b_readu32(buf, off_a + OFF_FLAGS)
	local fb = b_readu32(buf, off_b + OFF_FLAGS)
	local ta = out.t
	local tb = b_readf64(buf, off_b + OFF_T)
	local bpx, bpy, bpz = b_readf32(buf, off_b + OFF_PX), b_readf32(buf, off_b + OFF_PY), b_readf32(buf, off_b + OFF_PZ)
	if not moved_scalars(ta, out.px, out.py, out.pz, band(fa, F_IS_VEH) ~= 0, tb, bpx, bpy, bpz, band(fb, F_IS_VEH) ~= 0) then
		return out
	end
	local fc = clamp(safe_num(f, 0.0), 0.0, 1.0)
	out.t = ta + (tb - ta) * fc
	out.px = out.px + (bpx - out.px) * fc
	out.py = out.py + (bpy - out.py) * fc
	out.pz = out.pz + (bpz - out.pz) * fc
	out.vx = out.vx + (b_readf32(buf, off_b + OFF_VX) - out.vx) * fc
	out.vy = out.vy + (b_readf32(buf, off_b + OFF_VY) - out.vy) * fc
	out.vz = out.vz + (b_readf32(buf, off_b + OFF_VZ) - out.vz) * fc
	out.rx, out.ry, out.rz = blend_rot(
		out.rx, out.ry, out.rz,
		b_readf32(buf, off_b + OFF_RX), b_readf32(buf, off_b + OFF_RY), b_readf32(buf, off_b + OFF_RZ),
		fc
	)
	if out.rail_speed ~= nil and band(fb, F_HAS_RAIL_SPEED) ~= 0 then
		out.rail_speed = out.rail_speed + (b_readf32(buf, off_b + OFF_RAIL_SPEED) - out.rail_speed) * fc
	end
	if out.door_angles ~= nil and band(fb, F_HAS_DOOR_ANGLES) ~= 0 then
		local da = out._da
		for d = 0, 5 do
			local bv = b_readu8(buf, off_b + OFF_DOOR_ANGLES + d) * (1.0 / 255.0)
			da[d] = da[d] + (bv - da[d]) * fc
		end
	end
	return out
end

local Timeline = {}
Timeline.__index = Timeline

function M.new(opts: any?)
	local horizon_s = M.DEFAULT_HORIZON_S
	local max_tracks = M.DEFAULT_MAX_TRACKS
	local k_gone = M.K_GONE
	local math3d = nil
	if type(opts) == "table" then
		if is_finite(opts.horizon_s) then
			horizon_s = clamp(opts.horizon_s, M.MIN_HORIZON_S, M.MAX_HORIZON_S)
		end
		if is_finite(opts.max_tracks) and opts.max_tracks >= M.MIN_MAX_TRACKS then
			max_tracks = clamp(m_floor(opts.max_tracks), M.MIN_MAX_TRACKS, M.HARD_MAX_TRACKS)
		end
		if is_finite(opts.k_gone) and opts.k_gone > 0.0 then
			k_gone = opts.k_gone
		end
		math3d = opts.math3d
	end
	return setmetatable({
		horizon_s = horizon_s,
		max_tracks = max_tracks,
		k_gone = k_gone,
		math3d = math3d,
		tracks = {},
		track_count = 0,
		total_samples = 0,
		track_buf_bytes = 0,
		player_key = nil,
		veh_id_by_handle = {},
		veh_handle_by_id = {},
		veh_free_ids = {},
		veh_free_n = 0,
		veh_next_id = 0,
		veh_id_count = 0,
		ammo_id_by_key = {},
		ammo_key_by_id = {},
		ammo_count = 0,
		moments = make_ring(INIT_MOMENT_CAP, M.K_MAX_MOMENTS, M.MOMENT_STRIDE),
		loadout = make_ring(INIT_LOADOUT_CAP, M.K_MAX_LOADOUT, M.LOADOUT_STRIDE),
		shots = make_ring(INIT_SHOT_CAP, M.K_MAX_SHOTS, M.SHOT_STRIDE),
		_at_out = {},
		_front_out = {},
		_back_out = {},
		_moment_out = {},
		_loadout_out = { ammo = {} },
		_shot_out = {},
	}, Timeline)
end

function Timeline:set_horizon_s(s: number)
	if is_finite(s) then
		self.horizon_s = clamp(s, M.MIN_HORIZON_S, M.MAX_HORIZON_S)
	end
end

function Timeline:get_horizon_s(): number
	return self.horizon_s
end

function Timeline:reset()
	self.tracks = {}
	self.track_count = 0
	self.total_samples = 0
	self.track_buf_bytes = 0
	self.player_key = nil
	table.clear(self.veh_id_by_handle)
	table.clear(self.veh_handle_by_id)
	table.clear(self.veh_free_ids)
	self.veh_free_n = 0
	self.veh_next_id = 0
	self.veh_id_count = 0
	table.clear(self.ammo_id_by_key)
	table.clear(self.ammo_key_by_id)
	self.ammo_count = 0
	self.moments = make_ring(INIT_MOMENT_CAP, M.K_MAX_MOMENTS, M.MOMENT_STRIDE)
	self.loadout = make_ring(INIT_LOADOUT_CAP, M.K_MAX_LOADOUT, M.LOADOUT_STRIDE)
	self.shots = make_ring(INIT_SHOT_CAP, M.K_MAX_SHOTS, M.SHOT_STRIDE)
end

Timeline.clear_all = Timeline.reset

-- Drop all track maps, interning maps, and packed buffer slabs so GC frees everything.
-- Subsequent pushes lazily re-allocate fresh buffers.
function Timeline:release()
	self.tracks = {}
	self.track_count = 0
	self.total_samples = 0
	self.track_buf_bytes = 0
	self.player_key = nil
	self.veh_id_by_handle = {}
	self.veh_handle_by_id = {}
	self.veh_free_ids = {}
	self.veh_free_n = 0
	self.veh_next_id = 0
	self.veh_id_count = 0
	self.ammo_id_by_key = {}
	self.ammo_key_by_id = {}
	self.ammo_count = 0
	release_ring(self.moments)
	release_ring(self.loadout)
	release_ring(self.shots)
	table.clear(self._at_out)
	table.clear(self._front_out)
	table.clear(self._back_out)
	table.clear(self._moment_out)
	if self._loadout_out ~= nil and self._loadout_out.ammo ~= nil then
		table.clear(self._loadout_out.ammo)
	end
	table.clear(self._shot_out)
end

local function reset_track_contents(self: any, tr: any, kind: any, model: any, is_player_veh: boolean?, t: number)
	self.total_samples -= tr.len
	self.track_buf_bytes -= tr.cap * M.SAMPLE_STRIDE
	local init_cap, max_cap = track_caps_for(kind, is_player_veh)
	tr.kind = kind
	tr.model = model
	tr.buf = b_create(init_cap * M.SAMPLE_STRIDE)
	tr.cap = init_cap
	tr.max_cap = max_cap
	tr.stride = M.SAMPLE_STRIDE
	tr.ring_head = 0
	tr.len = 0
	tr.head = 1
	tr.tail = 0
	tr.meta = nil
	tr.first_seen_t = t
	tr.last_seen_t = t
	self.track_buf_bytes += init_cap * M.SAMPLE_STRIDE
end

function Timeline:add(key: any, state: any): boolean
	if key == nil or type(state) ~= "table" or not is_finite(state.t) then
		return false
	end
	local t = state.t
	local px = safe_num(state.px, 0.0)
	local py = safe_num(state.py, 0.0)
	local pz = safe_num(state.pz, 0.0)
	local rx = safe_num(state.rx, 0.0)
	local ry = safe_num(state.ry, 0.0)
	local rz = safe_num(state.rz, 0.0)
	local s_kind = state.kind
	local s_model = state.model
	if s_kind == "player" then
		self.player_key = key
	end

	local tr = self.tracks[key]
	if tr == nil then
		local init_cap, max_cap = track_caps_for(s_kind, state.is_player_veh)
		tr = {
			key = key,
			kind = s_kind,
			model = s_model,
			buf = b_create(init_cap * M.SAMPLE_STRIDE),
			cap = init_cap,
			max_cap = max_cap,
			stride = M.SAMPLE_STRIDE,
			ring_head = 0,
			len = 0,
			head = 1,
			tail = 0,
			meta = nil,
			first_seen_t = t,
			last_seen_t = t,
		}
		self.tracks[key] = tr
		self.track_count += 1
		self.track_buf_bytes += init_cap * M.SAMPLE_STRIDE
	else
		local model_changed = s_model ~= nil and tr.model ~= nil and tr.model ~= s_model
		local kind_changed = s_kind ~= nil and tr.kind ~= nil and tr.kind ~= s_kind
		if model_changed or kind_changed then
			if self.player_key == key and s_kind ~= "player" then
				self.player_key = nil
			end
			reset_track_contents(self, tr, s_kind, s_model, state.is_player_veh, t)
		else
			if tr.model == nil and s_model ~= nil then tr.model = s_model end
			if tr.kind == nil and s_kind ~= nil then tr.kind = s_kind end
			if state.is_player_veh == true and tr.max_cap < M.K_MAX_PLAYER_SAMPLES then
				tr.max_cap = M.K_MAX_PLAYER_SAMPLES
			end
		end
	end

	local buf = tr.buf
	-- Keep timestamps strictly increasing for binary search (handles same-t refreshes).
	while tr.len > 0 do
		local back_off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
		if b_readf64(buf, back_off + OFF_T) >= t then
			ring_pop_back(tr)
			self.total_samples -= 1
		else
			break
		end
	end

	-- Backward finite-difference linear & angular velocity (zero allocations).
	local vx, vy, vz, wx, wy, wz = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
	if tr.len > 0 then
		local prev_off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
		local prev_t = b_readf64(buf, prev_off + OFF_T)
		local dt = t - prev_t
		if dt > K_MIN_DT then
			local ppx, ppy, ppz = b_readf32(buf, prev_off + OFF_PX), b_readf32(buf, prev_off + OFF_PY), b_readf32(buf, prev_off + OFF_PZ)
			local prev_veh = band(b_readu32(buf, prev_off + OFF_FLAGS), F_IS_VEH) ~= 0
			local cur_veh = state.is_veh == true or s_kind == "veh"
			if moved_scalars(prev_t, ppx, ppy, ppz, prev_veh, t, px, py, pz, cur_veh) then
				vx = (px - ppx) / dt
				vy = (py - ppy) / dt
				vz = (pz - ppz) / dt
				local prx, pry, prz = b_readf32(buf, prev_off + OFF_RX), b_readf32(buf, prev_off + OFF_RY), b_readf32(buf, prev_off + OFF_RZ)
				wx, wy, wz = M.spin_between(prx, pry, prz, rx, ry, rz, dt)
			end
		end
	elseif t < tr.first_seen_t then
		tr.first_seen_t = t
	end

	-- Always preserve a bracket sample straddling the horizon cutoff BEFORE growing.
	local cutoff = t - self.horizon_s
	while tr.len > 1 do
		local sec_off = ((tr.ring_head + 1) % tr.cap) * M.SAMPLE_STRIDE
		if b_readf64(buf, sec_off + OFF_T) <= cutoff then
			ring_pop_front(tr)
			self.total_samples -= 1
		else
			break
		end
	end

	if tr.len >= tr.cap then
		if tr.cap < tr.max_cap then
			self.track_buf_bytes += ring_grow(tr)
			buf = tr.buf
		else
			ring_pop_front(tr)
			self.total_samples -= 1
		end
	end

	local write_off = ((tr.ring_head + tr.len) % tr.cap) * M.SAMPLE_STRIDE
	pack_sample(self, buf, write_off, state, t, vx, vy, vz, wx, wy, wz)
	tr.len += 1
	self.total_samples += 1
	tr.head = 1
	tr.tail = tr.len
	tr.last_seen_t = t
	return true
end

function Timeline:get_track(key: any): any
	return if key ~= nil then self.tracks[key] else nil
end

function Timeline:track_len(key: any): number
	local tr = if key ~= nil then self.tracks[key] else nil
	return if tr ~= nil then tr.len else 0
end

function Timeline:track_front(key: any, out_tbl: any?): any
	local tr = if key ~= nil then self.tracks[key] else nil
	if tr == nil or tr.len == 0 then
		return nil
	end
	return unpack_sample_into(self, tr.buf, tr.ring_head * M.SAMPLE_STRIDE, out_tbl or self._front_out)
end

function Timeline:track_back(key: any, out_tbl: any?): any
	local tr = if key ~= nil then self.tracks[key] else nil
	if tr == nil or tr.len == 0 then
		return nil
	end
	local off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
	return unpack_sample_into(self, tr.buf, off, out_tbl or self._back_out)
end

function Timeline:has(key: any): boolean
	return key ~= nil and self.tracks[key] ~= nil
end

function Timeline:track_keys(): { any }
	local out = {}
	local n = 0
	for k in self.tracks do
		n += 1
		out[n] = k
	end
	return out
end

function Timeline:forget(key: any): boolean
	if key == nil then
		return false
	end
	local tr = self.tracks[key]
	if tr == nil then
		return false
	end
	self.total_samples -= tr.len
	self.track_buf_bytes -= tr.cap * M.SAMPLE_STRIDE
	self.tracks[key] = nil
	self.track_count -= 1
	if self.player_key == key then
		self.player_key = nil
	end
	return true
end

function Timeline:rename(from_key: any, to_key: any): boolean
	if from_key == nil or to_key == nil or from_key == to_key then
		return false
	end
	local tr = self.tracks[from_key]
	if tr == nil then
		return false
	end
	if self.tracks[to_key] ~= nil then
		self:forget(to_key)
	end
	self.tracks[from_key] = nil
	tr.key = to_key
	self.tracks[to_key] = tr
	if self.player_key == from_key then
		self.player_key = to_key
	end
	return true
end

function Timeline:set_owner_meta(key: any, meta: any): boolean
	if key == nil then
		return false
	end
	local tr = self.tracks[key]
	if tr == nil then
		return false
	end
	tr.meta = meta
	return true
end

function Timeline:get_owner_meta(key: any): any
	local tr = if key ~= nil then self.tracks[key] else nil
	return if tr ~= nil then tr.meta else nil
end

function Timeline:evict_farthest(count: number, pinned_keys: any?, px: number?, py: number?, pz: number?): number
	local need = if is_finite(count) then m_floor(count) else 0
	if need <= 0 or self.track_count == 0 then
		return 0
	end
	local use_dist = is_finite(px) and is_finite(py) and is_finite(pz)
	local cands = {}
	local cn = 0
	for k, tr in self.tracks do
		if not (pinned_keys and pinned_keys[k]) then
			local dist_sq = 0.0
			if use_dist and tr.len > 0 then
				local off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
				local buf = tr.buf
				local dx = b_readf32(buf, off + OFF_PX) - (px :: number)
				local dy = b_readf32(buf, off + OFF_PY) - (py :: number)
				local dz = b_readf32(buf, off + OFF_PZ) - (pz :: number)
				dist_sq = dx * dx + dy * dy + dz * dz
			end
			cn += 1
			cands[cn] = { key = k, dist_sq = dist_sq, last_seen_t = tr.last_seen_t }
		end
	end
	if cn == 0 then
		return 0
	end
	table.sort(cands, function(a, b)
		if use_dist and a.dist_sq ~= b.dist_sq then
			return a.dist_sq > b.dist_sq
		end
		if a.last_seen_t ~= b.last_seen_t then
			return a.last_seen_t < b.last_seen_t
		end
		return tostring(a.key) < tostring(b.key)
	end)
	local limit = m_min(need, cn)
	for i = 1, limit do
		self:forget(cands[i].key)
	end
	return limit
end

local function trim_aux_front(r: any, cutoff: number)
	local buf = r.buf
	if buf == nil or r.len == 0 then
		return
	end
	local stride = r.stride
	while r.len > 0 do
		if b_readf64(buf, r.ring_head * stride) < cutoff then
			ring_pop_front(r)
		else
			break
		end
	end
end

function Timeline:trim(t_now: number, pinned_keys: any?, px: number?, py: number?, pz: number?): number
	if not is_finite(t_now) then
		return 0
	end
	local cutoff = t_now - self.horizon_s
	local drop_keys = nil
	local drop_n = 0
	for k, tr in self.tracks do
		local expired = tr.len == 0
		if not expired then
			local back_off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
			expired = b_readf64(tr.buf, back_off + OFF_T) < cutoff
		end
		if expired then
			if drop_keys == nil then drop_keys = {} end
			drop_n += 1
			drop_keys[drop_n] = k
		end
	end
	if drop_keys ~= nil then
		for i = 1, drop_n do
			self:forget(drop_keys[i])
		end
	end

	local aux_cutoff = cutoff - K_AUX_GRACE_S
	trim_aux_front(self.moments, aux_cutoff)
	trim_aux_front(self.loadout, aux_cutoff)
	trim_aux_front(self.shots, aux_cutoff)

	local evicted = drop_n
	if self.track_count > self.max_tracks then
		evicted += self:evict_farthest(self.track_count - self.max_tracks, pinned_keys, px, py, pz)
	end
	prune_veh_ids(self)
	return evicted
end

local function cut_aux_back(r: any, t_cursor: number)
	local buf = r.buf
	if buf == nil or r.len == 0 then
		return
	end
	local stride = r.stride
	while r.len > 0 do
		local off = ((r.ring_head + r.len - 1) % r.cap) * stride
		if b_readf64(buf, off) > t_cursor then
			ring_pop_back(r)
		else
			break
		end
	end
end

function Timeline:cut(t_cursor: number): number
	if not is_finite(t_cursor) then
		return 0
	end
	local removed = 0
	local empty_keys = nil
	local en = 0
	for k, tr in self.tracks do
		local buf = tr.buf
		while tr.len > 0 do
			local off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
			if b_readf64(buf, off + OFF_T) > t_cursor then
				ring_pop_back(tr)
				self.total_samples -= 1
				removed += 1
			else
				break
			end
		end
		if tr.len == 0 then
			if empty_keys == nil then empty_keys = {} end
			en += 1
			empty_keys[en] = k
		else
			tr.tail = tr.len
			local last_t = b_readf64(buf, ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE + OFF_T)
			tr.last_seen_t = last_t
			if tr.first_seen_t > last_t then
				tr.first_seen_t = last_t
			end
		end
	end
	if empty_keys ~= nil then
		for i = 1, en do
			self:forget(empty_keys[i])
		end
	end

	cut_aux_back(self.moments, t_cursor)
	cut_aux_back(self.loadout, t_cursor)
	cut_aux_back(self.shots, t_cursor)
	prune_veh_ids(self)
	return removed
end

function Timeline:oldest_t(player_key: any?): number?
	if player_key ~= nil then
		local tr = self.tracks[player_key]
		if tr == nil or tr.len == 0 then
			return nil
		end
		return b_readf64(tr.buf, tr.ring_head * M.SAMPLE_STRIDE + OFF_T)
	end
	local best: number? = nil
	for _, tr in self.tracks do
		if tr.len > 0 then
			local t = b_readf64(tr.buf, tr.ring_head * M.SAMPLE_STRIDE + OFF_T)
			if best == nil or t < best then
				best = t
			end
		end
	end
	return best
end

function Timeline:newest_t(player_key: any?): number?
	if player_key ~= nil then
		local tr = self.tracks[player_key]
		if tr == nil or tr.len == 0 then
			return nil
		end
		return b_readf64(tr.buf, ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE + OFF_T)
	end
	local best: number? = nil
	for _, tr in self.tracks do
		if tr.len > 0 then
			local t = b_readf64(tr.buf, ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE + OFF_T)
			if best == nil or t > best then
				best = t
			end
		end
	end
	return best
end

-- Lookup state at `t_cursor` into `out_tbl` (or reused internal scratch table when omitted).
function Timeline:at(key: any, t_cursor: number, k_gone: number?, out_tbl: any?): any
	if key == nil or not is_finite(t_cursor) then
		return nil
	end
	local tr = self.tracks[key]
	if tr == nil or tr.len == 0 then
		return nil
	end
	local buf = tr.buf
	local out = out_tbl or self._at_out
	local front_off = tr.ring_head * M.SAMPLE_STRIDE
	local front_t = b_readf64(buf, front_off + OFF_T)
	if t_cursor <= front_t then
		if t_cursor == front_t or band(b_readu32(buf, front_off + OFF_FLAGS), F_SINCE) ~= 0 then
			return unpack_sample_into(self, buf, front_off, out)
		end
		return nil
	end
	local back_off = ((tr.ring_head + tr.len - 1) % tr.cap) * M.SAMPLE_STRIDE
	local back_t = b_readf64(buf, back_off + OFF_T)
	local gap = if is_finite(k_gone) and (k_gone :: number) > 0.0 then (k_gone :: number) else self.k_gone
	if t_cursor >= back_t then
		if (t_cursor - back_t) <= gap then
			return unpack_sample_into(self, buf, back_off, out)
		end
		return nil
	end

	local off_a, off_b = ring_bsearch_bracket(tr, t_cursor)
	local ta = b_readf64(buf, off_a + OFF_T)
	if t_cursor == ta then
		return unpack_sample_into(self, buf, off_a, out)
	end
	local tb = b_readf64(buf, off_b + OFF_T)
	local dt = tb - ta
	if dt > gap then
		local fa = b_readu32(buf, off_a + OFF_FLAGS)
		local fb = b_readu32(buf, off_b + OFF_FLAGS)
		local is_veh = band(fa, F_IS_VEH) ~= 0 or band(fb, F_IS_VEH) ~= 0
		local is_rail = band(fa, F_IS_RAIL) ~= 0 or band(fb, F_IS_RAIL) ~= 0
		local drove_off = is_veh and (not is_rail) and moved_scalars(
			ta, b_readf32(buf, off_a + OFF_PX), b_readf32(buf, off_a + OFF_PY), b_readf32(buf, off_a + OFF_PZ), is_veh,
			tb, b_readf32(buf, off_b + OFF_PX), b_readf32(buf, off_b + OFF_PY), b_readf32(buf, off_b + OFF_PZ), is_veh
		)
		if not drove_off then
			return nil
		end
	end
	local f = if dt > 1e-6 then clamp((t_cursor - ta) / dt, 0.0, 1.0) else 0.0
	return blend_from_buf_into(self, buf, off_a, off_b, f, out)
end

function Timeline:at_rest(key: any): boolean
	local tr = if key ~= nil then self.tracks[key] else nil
	if tr == nil or tr.len < 2 then
		return false
	end
	local buf, cap, rhead = tr.buf, tr.cap, tr.ring_head
	local off_a = ((rhead + tr.len - 2) % cap) * M.SAMPLE_STRIDE
	local off_b = ((rhead + tr.len - 1) % cap) * M.SAMPLE_STRIDE
	local fa = b_readu32(buf, off_a + OFF_FLAGS)
	local fb = b_readu32(buf, off_b + OFF_FLAGS)
	local ha_bp = band(fa, F_HAS_BROKEN_PARTS) ~= 0
	local hb_bp = band(fb, F_HAS_BROKEN_PARTS) ~= 0
	if ha_bp ~= hb_bp or (ha_bp and b_readf32(buf, off_a + OFF_BROKEN_PARTS) ~= b_readf32(buf, off_b + OFF_BROKEN_PARTS)) then
		return false
	end
	local ha_bg = band(fa, F_HAS_BROKEN_GROUPS) ~= 0
	local hb_bg = band(fb, F_HAS_BROKEN_GROUPS) ~= 0
	if ha_bg ~= hb_bg or (ha_bg and b_readf32(buf, off_a + OFF_BROKEN_GROUPS) ~= b_readf32(buf, off_b + OFF_BROKEN_GROUPS)) then
		return false
	end
	if m_abs(b_readf32(buf, off_b + OFF_PX) - b_readf32(buf, off_a + OFF_PX)) > K_AT_REST_EPS
		or m_abs(b_readf32(buf, off_b + OFF_PY) - b_readf32(buf, off_a + OFF_PY)) > K_AT_REST_EPS
		or m_abs(b_readf32(buf, off_b + OFF_PZ) - b_readf32(buf, off_a + OFF_PZ)) > K_AT_REST_EPS then
		return false
	end
	if m_abs(wrap_rad(b_readf32(buf, off_b + OFF_RX) - b_readf32(buf, off_a + OFF_RX))) > K_AT_REST_EPS
		or m_abs(wrap_rad(b_readf32(buf, off_b + OFF_RY) - b_readf32(buf, off_a + OFF_RY))) > K_AT_REST_EPS
		or m_abs(wrap_rad(b_readf32(buf, off_b + OFF_RZ) - b_readf32(buf, off_a + OFF_RZ))) > K_AT_REST_EPS then
		return false
	end
	return true
end

local function aux_prepare_write(r: any, t: number, horizon_s: number): (buffer, number)
	if r.buf == nil or r.cap <= 0 then
		local init_cap = r.init_cap or 16
		r.buf = b_create(init_cap * r.stride)
		r.cap = init_cap
		r.ring_head = 0
		r.len = 0
	end
	local buf, stride = r.buf, r.stride
	while r.len > 0 do
		local back_off = ((r.ring_head + r.len - 1) % r.cap) * stride
		if b_readf64(buf, back_off) >= t then
			ring_pop_back(r)
		else
			break
		end
	end
	local cutoff = t - horizon_s - K_AUX_GRACE_S
	while r.len > 1 do
		local sec_off = ((r.ring_head + 1) % r.cap) * stride
		if b_readf64(buf, sec_off) <= cutoff then
			ring_pop_front(r)
		else
			break
		end
	end
	if r.len >= r.cap then
		if r.cap < r.max_cap then
			ring_grow(r)
			buf = r.buf
		else
			ring_pop_front(r)
		end
	end
	local off = ((r.ring_head + r.len) % r.cap) * stride
	r.len += 1
	return buf, off
end

-- ---- Moments (24 B/slot) ----
-- +0 f64 t, +8 i32 score, +12 u16 year, +14 u8 h, +15 u8 m, +16 u8 s, +17 u8 day, +18 u8 month, +19 u8 stars, +20 u8 flags

function Timeline:push_moment(m: any): boolean
	if type(m) ~= "table" or not is_finite(m.t) then
		return false
	end
	local buf, off = aux_prepare_write(self.moments, m.t, self.horizon_s)
	local flags = 0
	if is_finite(m.h) then flags = bor(flags, MF_H) end
	if is_finite(m.m) then flags = bor(flags, MF_M) end
	if is_finite(m.s) then flags = bor(flags, MF_S) end
	if is_finite(m.day) then flags = bor(flags, MF_DAY) end
	if is_finite(m.month) then flags = bor(flags, MF_MONTH) end
	if is_finite(m.year) then flags = bor(flags, MF_YEAR) end
	if is_finite(m.stars) then flags = bor(flags, MF_STARS) end
	if is_finite(m.score) then flags = bor(flags, MF_SCORE) end
	b_writef64(buf, off, m.t)
	b_writei32(buf, off + 8, clamp_i32(m.score))
	b_writeu16(buf, off + 12, clamp(m_floor(safe_num(m.year, 0)), 0, 65535))
	b_writeu8(buf, off + 14, clamp_u8(m.h))
	b_writeu8(buf, off + 15, clamp_u8(m.m))
	b_writeu8(buf, off + 16, clamp_u8(m.s))
	b_writeu8(buf, off + 17, clamp_u8(m.day))
	b_writeu8(buf, off + 18, clamp_u8(m.month))
	b_writeu8(buf, off + 19, clamp_u8(m.stars))
	b_writeu8(buf, off + 20, flags)
	return true
end

function Timeline:moment_at(t_cursor: number, out_tbl: any?): any
	local r = self.moments
	if not is_finite(t_cursor) or r.buf == nil or r.len == 0 then
		return nil
	end
	local buf, stride = r.buf, r.stride
	local off: number
	local front_off = r.ring_head * stride
	local back_off = ((r.ring_head + r.len - 1) % r.cap) * stride
	if t_cursor <= b_readf64(buf, front_off) then
		off = front_off
	elseif t_cursor >= b_readf64(buf, back_off) then
		off = back_off
	else
		off = ring_bsearch_bracket(r, t_cursor)
	end
	local out = out_tbl or self._moment_out
	local flags = b_readu8(buf, off + 20)
	out.t = b_readf64(buf, off)
	out.h = if band(flags, MF_H) ~= 0 then b_readu8(buf, off + 14) else nil
	out.m = if band(flags, MF_M) ~= 0 then b_readu8(buf, off + 15) else nil
	out.s = if band(flags, MF_S) ~= 0 then b_readu8(buf, off + 16) else nil
	out.day = if band(flags, MF_DAY) ~= 0 then b_readu8(buf, off + 17) else nil
	out.month = if band(flags, MF_MONTH) ~= 0 then b_readu8(buf, off + 18) else nil
	out.year = if band(flags, MF_YEAR) ~= 0 then b_readu16(buf, off + 12) else nil
	out.stars = if band(flags, MF_STARS) ~= 0 then b_readu8(buf, off + 19) else nil
	out.score = if band(flags, MF_SCORE) ~= 0 then b_readi32(buf, off + 8) else nil
	return out
end

-- ---- Loadout (120 B/slot) ----
-- +0 f64 t, +8 u32 weapon, +12 i32 clip, +16 u32 mask (b0..23 ammo present, b24 has_wep, b25 has_clip), +20..115 24*i32 ammo

function Timeline:push_loadout(lo: any): boolean
	if type(lo) ~= "table" or not is_finite(lo.t) then
		return false
	end
	local buf, off = aux_prepare_write(self.loadout, lo.t, self.horizon_s)
	local mask = 0
	local wep = 0
	if lo.weapon ~= nil then
		mask = bor(mask, LF_HAS_WEAPON)
		wep = norm_u32(lo.weapon)
	end
	local clip = 0
	if is_finite(lo.clip) then
		mask = bor(mask, LF_HAS_CLIP)
		clip = clamp_i32(lo.clip)
	end
	for i = 0, M.K_MAX_AMMO_TYPES - 1 do
		b_writei32(buf, off + 20 + i * 4, 0)
	end
	if type(lo.ammo) == "table" then
		local id_map = self.ammo_id_by_key
		local key_map = self.ammo_key_by_id
		for k, cnt in lo.ammo do
			if is_finite(cnt) then
				local aid = id_map[k]
				if aid == nil and self.ammo_count < M.K_MAX_AMMO_TYPES then
					aid = self.ammo_count + 1
					self.ammo_count = aid
					id_map[k] = aid
					key_map[aid] = k
				end
				if aid ~= nil then
					mask = bor(mask, lshift(1, aid - 1))
					b_writei32(buf, off + 20 + (aid - 1) * 4, clamp_i32(cnt))
				end
			end
		end
	end
	b_writef64(buf, off, lo.t)
	b_writeu32(buf, off + 8, wep)
	b_writei32(buf, off + 12, clip)
	b_writeu32(buf, off + 16, mask)
	return true
end

function Timeline:loadout_at(t_cursor: number, out_tbl: any?): any
	local r = self.loadout
	if not is_finite(t_cursor) or r.buf == nil or r.len == 0 then
		return nil
	end
	local buf, stride = r.buf, r.stride
	local off: number
	local front_off = r.ring_head * stride
	local back_off = ((r.ring_head + r.len - 1) % r.cap) * stride
	if t_cursor <= b_readf64(buf, front_off) then
		off = front_off
	elseif t_cursor >= b_readf64(buf, back_off) then
		off = back_off
	else
		off = ring_bsearch_bracket(r, t_cursor)
	end
	local out = out_tbl or self._loadout_out
	local ammo = out.ammo
	if ammo == nil then
		ammo = {}
		out.ammo = ammo
	else
		table.clear(ammo)
	end
	local mask = b_readu32(buf, off + 16)
	out.t = b_readf64(buf, off)
	out.weapon = if band(mask, LF_HAS_WEAPON) ~= 0 then b_readu32(buf, off + 8) else nil
	out.clip = if band(mask, LF_HAS_CLIP) ~= 0 then b_readi32(buf, off + 12) else nil
	local key_map = self.ammo_key_by_id
	for aid = 1, self.ammo_count do
		if band(mask, lshift(1, aid - 1)) ~= 0 then
			ammo[key_map[aid]] = b_readi32(buf, off + 20 + (aid - 1) * 4)
		end
	end
	return out
end

-- ---- Shots (40 B/slot) ----
-- +0 f64 t, +8 f32 px,py,pz, rx,ry,rz, fov, +36 pad

function Timeline:push_shot(sh: any): boolean
	if type(sh) ~= "table" or not is_finite(sh.t) then
		return false
	end
	local buf, off = aux_prepare_write(self.shots, sh.t, self.horizon_s)
	b_writef64(buf, off, sh.t)
	b_writef32(buf, off + 8, safe_num(sh.px, 0.0))
	b_writef32(buf, off + 12, safe_num(sh.py, 0.0))
	b_writef32(buf, off + 16, safe_num(sh.pz, 0.0))
	b_writef32(buf, off + 20, safe_num(sh.rx, 0.0))
	b_writef32(buf, off + 24, safe_num(sh.ry, 0.0))
	b_writef32(buf, off + 28, safe_num(sh.rz, 0.0))
	b_writef32(buf, off + 32, safe_num(sh.fov, 50.0))
	return true
end

local function unpack_shot_into(buf: buffer, off: number, out: any): any
	out.t = b_readf64(buf, off)
	out.px = b_readf32(buf, off + 8)
	out.py = b_readf32(buf, off + 12)
	out.pz = b_readf32(buf, off + 16)
	out.rx = b_readf32(buf, off + 20)
	out.ry = b_readf32(buf, off + 24)
	out.rz = b_readf32(buf, off + 28)
	out.fov = b_readf32(buf, off + 32)
	return out
end

function Timeline:shot_at(t_cursor: number, out_tbl: any?): any
	local r = self.shots
	if not is_finite(t_cursor) or r.buf == nil or r.len == 0 then
		return nil
	end
	local buf, stride = r.buf, r.stride
	local out = out_tbl or self._shot_out
	local front_off = r.ring_head * stride
	if t_cursor <= b_readf64(buf, front_off) then
		return unpack_shot_into(buf, front_off, out)
	end
	local back_off = ((r.ring_head + r.len - 1) % r.cap) * stride
	if t_cursor >= b_readf64(buf, back_off) then
		return unpack_shot_into(buf, back_off, out)
	end
	local off_a, off_b = ring_bsearch_bracket(r, t_cursor)
	unpack_shot_into(buf, off_a, out)
	local dx = b_readf32(buf, off_b + 8) - out.px
	local dy = b_readf32(buf, off_b + 12) - out.py
	local dz = b_readf32(buf, off_b + 16) - out.pz
	local dist_sq = dx * dx + dy * dy + dz * dz
	-- Refuse to blend across camera cuts (> 8.0 m); snap to `before`.
	if not is_finite(dist_sq) or dist_sq > K_SHOT_CUT_DIST * K_SHOT_CUT_DIST then
		return out
	end
	local ta = out.t
	local tb = b_readf64(buf, off_b)
	local dt = tb - ta
	local fc = if dt > 1e-6 then clamp((t_cursor - ta) / dt, 0.0, 1.0) else 0.0
	out.t = ta + dt * fc
	out.px = out.px + dx * fc
	out.py = out.py + dy * fc
	out.pz = out.pz + dz * fc
	out.rx, out.ry, out.rz = blend_rot(
		out.rx, out.ry, out.rz,
		b_readf32(buf, off_b + 20), b_readf32(buf, off_b + 24), b_readf32(buf, off_b + 28),
		fc
	)
	out.fov = out.fov + (b_readf32(buf, off_b + 32) - out.fov) * fc
	return out
end

-- Returns: (player_samples, world_tracks, total_samples)
function Timeline:counts(): (number, number, number)
	local player_samples = 0
	local world_tracks = self.track_count
	local pk = self.player_key
	if pk ~= nil then
		local ptr = self.tracks[pk]
		if ptr ~= nil then
			player_samples = ptr.len
			world_tracks -= 1
		end
	end
	return player_samples, world_tracks, self.total_samples
end

function Timeline:buffer_span_s(player_key: any?): number
	local o = self:oldest_t(player_key)
	local n = self:newest_t(player_key)
	if o == nil or n == nil then
		return 0.0
	end
	return m_max(0.0, n - o)
end

function Timeline:memory_bytes(): number
	return self.track_buf_bytes + ring_bytes(self.moments) + ring_bytes(self.loadout) + ring_bytes(self.shots)
end

return M
