--!strict
-- rewindvi_math3d.luau — Quantization, quaternion math, clamped Hermite, Barry-Goldman CR, and safe exit velocity.
-- Exact parity with tools/math_analysis.py (v3). Zero heap/table allocations in all hot functions.
-- UTF-8 without BOM.

local M = {}

M.VEL_MAX = 200.0
M.ANG_VEL_MAX = 16.0
M.ACCEL_GUARD = 60.0
M.COS_DEFLECT_45 = math.cos(math.rad(45.0))
M.SLERP_DOT_NLERP = 0.9995

local VEL_MAX = 200.0
local ANG_VEL_MAX = 16.0
local ACCEL_GUARD = 60.0
local COS_DEFLECT_45 = M.COS_DEFLECT_45
local SLERP_DOT_NLERP = 0.9995
local INV_SQRT2 = 1.0 / math.sqrt(2.0)
local DEFAULT_OMEGA_DEADBAND = 0.005
local HUGE_COORD = 1e9

local function is_finite(x: number): boolean
	return x == x and x ~= math.huge and x ~= -math.huge
end

local function clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

local function luau_round(x: number): number
	if not is_finite(x) then
		return 0
	end
	local r = math.round(x)
	if r == 0 then
		return 0
	end
	return r
end

local function vec3_finite(x: number, y: number, z: number): boolean
	return is_finite(x)
		and is_finite(y)
		and is_finite(z)
		and math.abs(x) < HUGE_COORD
		and math.abs(y) < HUGE_COORD
		and math.abs(z) < HUGE_COORD
end

M.is_finite = is_finite
M.clamp = clamp
M.luau_round = luau_round

function M.pack_vel_i16(v: number): number
	if not is_finite(v) then
		return 0
	end
	local c = clamp(v, -VEL_MAX, VEL_MAX)
	return clamp(luau_round((c / VEL_MAX) * 32767.0), -32767, 32767)
end

function M.unpack_vel_i16(q: number): number
	if not is_finite(q) then
		return 0.0
	end
	return (q / 32767.0) * VEL_MAX
end

function M.pack_angvel_i16(w: number): number
	if not is_finite(w) then
		return 0
	end
	local c = clamp(w, -ANG_VEL_MAX, ANG_VEL_MAX)
	return clamp(luau_round((c / ANG_VEL_MAX) * 32767.0), -32767, 32767)
end

function M.unpack_angvel_i16(q: number): number
	if not is_finite(q) then
		return 0.0
	end
	return (q / 32767.0) * ANG_VEL_MAX
end

function M.vec3_dot(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	return ax * bx + ay * by + az * bz
end

function M.vec3_len(ax: number, ay: number, az: number): number
	return math.sqrt(ax * ax + ay * ay + az * az)
end

function M.vec3_lerp(
	ax: number,
	ay: number,
	az: number,
	bx: number,
	by: number,
	bz: number,
	u: number
): (number, number, number)
	return ax + (bx - ax) * u, ay + (by - ay) * u, az + (bz - az) * u
end

local function quat_normalize(qx: number, qy: number, qz: number, qw: number): (number, number, number, number)
	if not (is_finite(qx) and is_finite(qy) and is_finite(qz) and is_finite(qw)) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local n2 = qx * qx + qy * qy + qz * qz + qw * qw
	if not (is_finite(n2) and n2 > 0.0) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local n = math.sqrt(n2)
	return qx / n, qy / n, qz / n, qw / n
end

M.quat_normalize = quat_normalize

local function quant_s3_comp(v: number): number
	local cl = clamp(v, -INV_SQRT2, INV_SQRT2)
	return clamp(luau_round((cl / INV_SQRT2) * 511.0) + 511, 0, 1022)
end

-- Symmetric odd-level smallest-three quaternion packing (2-bit idx + 3x10-bit [-511..+511] -> [0..1022]).
-- 1,023 levels -> 1,022 intervals; exact 0.0 -> 511 gives 0.0 deg identity / neg_identity / boundary_pair drift.
function M.quat_pack_s3(qx: number, qy: number, qz: number, qw: number): number
	local x, y, z, w = quat_normalize(qx, qy, qz, qw)
	local idx = 0
	local max_abs = math.abs(x)
	local qmax = x

	local ay = math.abs(y)
	if ay > max_abs then
		idx = 1
		max_abs = ay
		qmax = y
	end
	local az = math.abs(z)
	if az > max_abs then
		idx = 2
		max_abs = az
		qmax = z
	end
	local aw = math.abs(w)
	if aw > max_abs then
		idx = 3
		qmax = w
	end

	local sign = if qmax < 0.0 then -1.0 else 1.0
	local a, b, c
	if idx == 0 then
		a, b, c = y * sign, z * sign, w * sign
	elseif idx == 1 then
		a, b, c = x * sign, z * sign, w * sign
	elseif idx == 2 then
		a, b, c = x * sign, y * sign, w * sign
	else
		a, b, c = x * sign, y * sign, z * sign
	end

	local qa = quant_s3_comp(a)
	local qb = quant_s3_comp(b)
	local qc = quant_s3_comp(c)
	return bit32.bor(bit32.lshift(idx, 30), bit32.lshift(qa, 20), bit32.lshift(qb, 10), qc)
end

function M.quat_unpack_s3(packed: number): (number, number, number, number)
	if not is_finite(packed) then
		return 0.0, 0.0, 0.0, 1.0
	end
	local idx = bit32.band(bit32.rshift(packed, 30), 3)
	local a = (bit32.band(bit32.rshift(packed, 20), 0x3FF) - 511) / 511.0 * INV_SQRT2
	local b = (bit32.band(bit32.rshift(packed, 10), 0x3FF) - 511) / 511.0 * INV_SQRT2
	local c = (bit32.band(packed, 0x3FF) - 511) / 511.0 * INV_SQRT2
	local missing = math.sqrt(math.max(0.0, 1.0 - (a * a + b * b + c * c)))
	if idx == 0 then
		return quat_normalize(missing, a, b, c)
	elseif idx == 1 then
		return quat_normalize(a, missing, b, c)
	elseif idx == 2 then
		return quat_normalize(a, b, missing, c)
	end
	return quat_normalize(a, b, c, missing)
end

function M.quat_slerp(
	x0: number,
	y0: number,
	z0: number,
	w0: number,
	x1: number,
	y1: number,
	z1: number,
	w1: number,
	u: number
): (number, number, number, number)
	local uc = if is_finite(u) then clamp(u, 0.0, 1.0) else 0.0
	local ax, ay, az, aw = quat_normalize(x0, y0, z0, w0)
	local bx, by, bz, bw = quat_normalize(x1, y1, z1, w1)
	local d = ax * bx + ay * by + az * bz + aw * bw
	if d < 0.0 then
		bx, by, bz, bw = -bx, -by, -bz, -bw
		d = -d
	end
	if d > SLERP_DOT_NLERP then
		return quat_normalize(
			ax + (bx - ax) * uc,
			ay + (by - ay) * uc,
			az + (bz - az) * uc,
			aw + (bw - aw) * uc
		)
	end
	if d > 1.0 then
		d = 1.0
	end
	local theta = math.acos(d)
	local sin_theta = math.sin(theta)
	if sin_theta < 1e-8 then
		return quat_normalize(
			ax + (bx - ax) * uc,
			ay + (by - ay) * uc,
			az + (bz - az) * uc,
			aw + (bw - aw) * uc
		)
	end
	local s0 = math.sin((1.0 - uc) * theta) / sin_theta
	local s1 = math.sin(uc * theta) / sin_theta
	return quat_normalize(
		ax * s0 + bx * s1,
		ay * s0 + by * s1,
		az * s0 + bz * s1,
		aw * s0 + bw * s1
	)
end

function M.quat_angle_deg(
	x0: number,
	y0: number,
	z0: number,
	w0: number,
	x1: number,
	y1: number,
	z1: number,
	w1: number
): number
	local ax, ay, az, aw = quat_normalize(x0, y0, z0, w0)
	local bx, by, bz, bw = quat_normalize(x1, y1, z1, w1)
	local d = math.abs(ax * bx + ay * by + az * bz + aw * bw)
	if d > 1.0 then
		d = 1.0
	end
	return math.deg(2.0 * math.acos(d))
end

-- GTA rotOrder=2 (intrinsic Z-X-Y: R = Rz(rz) * Rx(rx) * Ry(ry)), matching q_from_euler_zxy in tools/math_analysis.py.
function M.euler_to_quat(rx: number, ry: number, rz: number, is_deg: boolean?): (number, number, number, number)
	if not (is_finite(rx) and is_finite(ry) and is_finite(rz)) then
		return 0.0, 0.0, 0.0, 1.0
	end
	if is_deg then
		rx = math.rad(rx)
		ry = math.rad(ry)
		rz = math.rad(rz)
	end
	local cx, sx = math.cos(rx * 0.5), math.sin(rx * 0.5)
	local cy, sy = math.cos(ry * 0.5), math.sin(ry * 0.5)
	local cz, sz = math.cos(rz * 0.5), math.sin(rz * 0.5)
	return quat_normalize(
		cz * sx * cy - sz * cx * sy,
		cz * cx * sy + sz * sx * cy,
		sz * cx * cy + cz * sx * sy,
		cz * cx * cy - sz * sx * sy
	)
end

-- Exact inverse of euler_to_quat (rotOrder=2, R = Rz(rz) * Rx(rx) * Ry(ry)).
function M.quat_to_euler(qx: number, qy: number, qz: number, qw: number, is_deg: boolean?): (number, number, number)
	local x, y, z, w = quat_normalize(qx, qy, qz, qw)
	local sx = 2.0 * (y * z + x * w)
	local rx, ry, rz
	if sx >= 1.0 - 1e-6 then
		rx = math.pi * 0.5
		ry = 0.0
		rz = math.atan2(2.0 * (x * y + z * w), 1.0 - 2.0 * (y * y + z * z))
	elseif sx <= -1.0 + 1e-6 then
		rx = -math.pi * 0.5
		ry = 0.0
		rz = math.atan2(2.0 * (x * y + z * w), 1.0 - 2.0 * (y * y + z * z))
	else
		rx = math.asin(clamp(sx, -1.0, 1.0))
		ry = math.atan2(2.0 * (y * w - x * z), 1.0 - 2.0 * (x * x + y * y))
		rz = math.atan2(2.0 * (z * w - x * y), 1.0 - 2.0 * (x * x + z * z))
	end
	if is_deg then
		return math.deg(rx), math.deg(ry), math.deg(rz)
	end
	return rx, ry, rz
end

-- GTA heading (yaw around +Z, forward = +Y at identity rotation).
function M.heading_from_quat(qx: number, qy: number, qz: number, qw: number, is_deg: boolean?): number
	local x, y, z, w = quat_normalize(qx, qy, qz, qw)
	local fx = 2.0 * (x * y - z * w)
	local fy = 1.0 - 2.0 * (x * x + z * z)
	local h
	if fx * fx + fy * fy < 1e-12 then
		h = math.atan2(2.0 * (x * y + z * w), 1.0 - 2.0 * (y * y + z * z))
	else
		h = math.atan2(-fx, fy)
	end
	if is_deg then
		return math.deg(h)
	end
	return h
end

-- World-frame angular velocity fallback from two RAW UNQUANTIZED quaternions over dt = h.
-- NEVER feed s3-packed quaternions here (quantization noise amplifies up to 0.323 rad/s @ 33.7 Hz).
function M.omega_fd(
	x0: number,
	y0: number,
	z0: number,
	w0: number,
	x1: number,
	y1: number,
	z1: number,
	w1: number,
	h: number,
	deadband_rad_s: number?
): (number, number, number)
	if not (is_finite(h) and h > 1e-6) then
		return 0.0, 0.0, 0.0
	end
	local ax, ay, az, aw = quat_normalize(x0, y0, z0, w0)
	local bx, by, bz, bw = quat_normalize(x1, y1, z1, w1)
	-- dq = q1 * conj(q0)
	local cx, cy, cz, cw = -ax, -ay, -az, aw
	local dx, dy, dz, dw = quat_normalize(
		bw * cx + bx * cw + by * cz - bz * cy,
		bw * cy - bx * cz + by * cw + bz * cx,
		bw * cz + bx * cy - by * cx + bz * cw,
		bw * cw - bx * cx - by * cy - bz * cz
	)
	if dw < 0.0 then
		dx, dy, dz, dw = -dx, -dy, -dz, -dw
	end
	local s = math.sqrt(dx * dx + dy * dy + dz * dz)
	if s < 1e-7 then
		return 0.0, 0.0, 0.0
	end
	local angle = 2.0 * math.atan2(s, dw)
	local db = if deadband_rad_s ~= nil then deadband_rad_s else DEFAULT_OMEGA_DEADBAND
	if angle / h < db then
		return 0.0, 0.0, 0.0
	end
	local scale = angle / (s * h)
	return dx * scale, dy * scale, dz * scale
end

-- Hardened rotation-invariant 2D/3D discontinuity guard (math-analysis.md §4.1, exact parity with math_analysis.py).
function M.should_fallback_lerp(
	p0x: number,
	p0y: number,
	p0z: number,
	v0x: number,
	v0y: number,
	v0z: number,
	p1x: number,
	p1y: number,
	p1z: number,
	v1x: number,
	v1y: number,
	v1z: number,
	h: number
): boolean
	if not (is_finite(h) and h > 1e-9 and vec3_finite(p0x, p0y, p0z) and vec3_finite(p1x, p1y, p1z) and vec3_finite(v0x, v0y, v0z) and vec3_finite(v1x, v1y, v1z)) then
		return true
	end

	-- 0. Rotation-invariant vector acceleration guard (~6.1 g) — catches diagonal grazing wall scrapes.
	local dvx = v1x - v0x
	local dvy = v1y - v0y
	local dvz = v1z - v0z
	if math.sqrt(dvx * dvx + dvy * dvy + dvz * dvz) / h > ACCEL_GUARD then
		return true
	end

	local dpx = p1x - p0x
	local dpy = p1y - p0y
	local dpz = p1z - p0z
	local chord_s = math.sqrt(dpx * dpx + dpy * dpy + dpz * dpz) / h
	local s0 = math.sqrt(v0x * v0x + v0y * v0y + v0z * v0z)
	local s1 = math.sqrt(v1x * v1x + v1y * v1y + v1z * v1z)

	-- 1. Angle deflection > 45 deg
	if s0 > 0.2 and s1 > 0.2 then
		local dot = v0x * v1x + v0y * v1y + v0z * v1z
		if dot < COS_DEFLECT_45 * s0 * s1 then
			return true
		end
	end

	-- 2. Per-axis monotonicity / sign reversal or velocity opposing displacement
	if v0x * v1x < -1e-4 or (math.abs(v0x) > 0.1 and v0x * dpx < -1e-4) or (math.abs(v1x) > 0.1 and v1x * dpx < -1e-4) then
		return true
	end
	if v0y * v1y < -1e-4 or (math.abs(v0y) > 0.1 and v0y * dpy < -1e-4) or (math.abs(v1y) > 0.1 and v1y * dpy < -1e-4) then
		return true
	end
	if v0z * v1z < -1e-4 or (math.abs(v0z) > 0.1 and v0z * dpz < -1e-4) or (math.abs(v1z) > 0.1 and v1z * dpz < -1e-4) then
		return true
	end

	-- 3. Speed mismatch vs chord speed
	local max_s = if s0 > s1 then s0 else s1
	local lim_max = chord_s * 2.5
	if lim_max < 2.0 then
		lim_max = 2.0
	end
	if max_s > lim_max then
		return true
	end

	local lim_diff = chord_s * 1.5
	if lim_diff < 8.0 then
		lim_diff = 8.0
	end
	if math.abs(s0 - s1) > lim_diff then
		return true
	end

	return false
end

-- Returns: (x, y, z, used_lerp)
function M.hermite_clamped_v3(
	p0x: number,
	p0y: number,
	p0z: number,
	v0x: number,
	v0y: number,
	v0z: number,
	p1x: number,
	p1y: number,
	p1z: number,
	v1x: number,
	v1y: number,
	v1z: number,
	h: number,
	u: number
): (number, number, number, boolean)
	if not (is_finite(h) and h > 1e-9 and is_finite(u) and vec3_finite(p0x, p0y, p0z) and vec3_finite(p1x, p1y, p1z) and vec3_finite(v0x, v0y, v0z) and vec3_finite(v1x, v1y, v1z)) then
		if vec3_finite(p1x, p1y, p1z) then
			return p1x, p1y, p1z, true
		end
		return 0.0, 0.0, 0.0, true
	end

	local uc = clamp(u, 0.0, 1.0)
	if M.should_fallback_lerp(p0x, p0y, p0z, v0x, v0y, v0z, p1x, p1y, p1z, v1x, v1y, v1z, h) then
		return p0x + (p1x - p0x) * uc, p0y + (p1y - p0y) * uc, p0z + (p1z - p0z) * uc, true
	end

	local u2 = uc * uc
	local u3 = u2 * uc
	local h00 = 2.0 * u3 - 3.0 * u2 + 1.0
	local h10 = (u3 - 2.0 * u2 + uc) * h
	local h01 = -2.0 * u3 + 3.0 * u2
	local h11 = (u3 - u2) * h
	return
		h00 * p0x + h10 * v0x + h01 * p1x + h11 * v1x,
		h00 * p0y + h10 * v0y + h01 * p1y + h11 * v1y,
		h00 * p0z + h10 * v0z + h01 * p1z + h11 * v1z,
		false
end

local function seg_lerp_v3(
	ax: number,
	ay: number,
	az: number,
	bx: number,
	by: number,
	bz: number,
	ka: number,
	kb: number,
	tc: number
): (number, number, number)
	local denom = kb - ka
	if math.abs(denom) < 1e-6 then
		return bx, by, bz
	end
	local s = (tc - ka) / denom
	return ax + (bx - ax) * s, ay + (by - ay) * s, az + (bz - az) * s
end

-- Non-uniform time-parameterized Catmull-Rom (Barry-Goldman pyramid) with < 10 ms micro-frame guard.
function M.catmull_time_v3(
	p0x: number,
	p0y: number,
	p0z: number,
	t0: number,
	p1x: number,
	p1y: number,
	p1z: number,
	t1: number,
	p2x: number,
	p2y: number,
	p2z: number,
	t2: number,
	p3x: number,
	p3y: number,
	p3z: number,
	t3: number,
	t: number
): (number, number, number)
	if not (is_finite(t1) and is_finite(t2) and is_finite(t) and vec3_finite(p1x, p1y, p1z) and vec3_finite(p2x, p2y, p2z)) then
		if vec3_finite(p2x, p2y, p2z) then
			return p2x, p2y, p2z
		end
		return 0.0, 0.0, 0.0
	end

	local h = t2 - t1
	if not (is_finite(h) and h > 1e-6) then
		return p2x, p2y, p2z
	end
	local u = clamp((t - t1) / h, 0.0, 1.0)

	-- Micro-frame spike guard (< 10 ms adjacent frame causes huge extrapolated tangent)
	if not (is_finite(t0) and is_finite(t3) and vec3_finite(p0x, p0y, p0z) and vec3_finite(p3x, p3y, p3z)) then
		return p1x + (p2x - p1x) * u, p1y + (p2y - p1y) * u, p1z + (p2z - p1z) * u
	end
	if (t1 - t0) < 0.010 or (t3 - t2) < 0.010 then
		return p1x + (p2x - p1x) * u, p1y + (p2y - p1y) * u, p1z + (p2z - p1z) * u
	end

	local tc = t1 + u * h
	local a1x, a1y, a1z = seg_lerp_v3(p0x, p0y, p0z, p1x, p1y, p1z, t0, t1, tc)
	local a2x, a2y, a2z = seg_lerp_v3(p1x, p1y, p1z, p2x, p2y, p2z, t1, t2, tc)
	local a3x, a3y, a3z = seg_lerp_v3(p2x, p2y, p2z, p3x, p3y, p3z, t2, t3, tc)
	local b1x, b1y, b1z = seg_lerp_v3(a1x, a1y, a1z, a2x, a2y, a2z, t0, t2, tc)
	local b2x, b2y, b2z = seg_lerp_v3(a2x, a2y, a2z, a3x, a3y, a3z, t1, t3, tc)
	return seg_lerp_v3(b1x, b1y, b1z, b2x, b2y, b2z, t1, t2, tc)
end

-- Safe forward velocity restoration on Rewind exit.
-- Normal interval: linear blend lerp(v0, v1, u). Discontinuity interval: snap to pre/post side.
-- NEVER uses hermite_vel (which reverses to -4/-10 m/s on dead stops).
function M.safe_exit_vel(
	v0x: number,
	v0y: number,
	v0z: number,
	v1x: number,
	v1y: number,
	v1z: number,
	u: number,
	is_discontinuity: boolean
): (number, number, number)
	local uc = if is_finite(u) then clamp(u, 0.0, 1.0) else 0.0
	if not (vec3_finite(v0x, v0y, v0z) and vec3_finite(v1x, v1y, v1z)) then
		return 0.0, 0.0, 0.0
	end
	if is_discontinuity then
		if uc < 0.5 then
			return v0x, v0y, v0z
		end
		return v1x, v1y, v1z
	end
	return v0x + (v1x - v0x) * uc, v0y + (v1y - v0y) * uc, v0z + (v1z - v0z) * uc
end

return M
