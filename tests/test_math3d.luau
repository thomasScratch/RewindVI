--!nonstrict
-- Offline unit tests for src/lib/rewindvi_math3d.luau
-- Run: .\tools\bin\luau.exe tests\test_math3d.luau

local M = require("../src/lib/rewindvi_math3d")

local INV_SQRT2 = 1.0 / math.sqrt(2.0)

local passed = 0
local function check(cond: boolean, msg: string)
	if not cond then
		error("FAIL: " .. msg, 2)
	end
	passed += 1
end

local function approx(a: number, b: number, eps: number, msg: string)
	if math.abs(a - b) > eps then
		error(string.format("FAIL: %s (got %.12g, expected %.12g, diff %.3e > %.3e)", msg, a, b, math.abs(a - b), eps), 2)
	end
	passed += 1
end

local function qmul(ax, ay, az, aw, bx, by, bz, bw)
	return
		aw * bx + ax * bw + ay * bz - az * by,
		aw * by - ax * bz + ay * bw + az * bx,
		aw * bz + ax * by - ay * bx + az * bw,
		aw * bw - ax * bx - ay * by - az * bz
end

local function vdist(ax, ay, az, bx, by, bz)
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- 1. Constants
check(M.VEL_MAX == 200.0, "VEL_MAX")
check(M.ANG_VEL_MAX == 16.0, "ANG_VEL_MAX")
check(M.ACCEL_GUARD == 60.0, "ACCEL_GUARD")
approx(M.COS_DEFLECT_45, math.cos(math.rad(45.0)), 1e-15, "COS_DEFLECT_45")
check(M.SLERP_DOT_NLERP == 0.9995, "SLERP_DOT_NLERP")

-- 2. Scalar helpers & luau_round parity
check(M.is_finite(0) and M.is_finite(-123.45), "is_finite finite")
check(not M.is_finite(0 / 0) and not M.is_finite(math.huge) and not M.is_finite(-math.huge), "is_finite non-finite")
check(M.clamp(-5, 0, 10) == 0 and M.clamp(5, 0, 10) == 5 and M.clamp(15, 0, 10) == 10, "clamp")
check(M.luau_round(0.5) == 1 and M.luau_round(-0.5) == -1, "luau_round half-away-from-zero")
check(M.luau_round(2.5) == 3 and M.luau_round(-2.5) == -3, "luau_round 2.5/-2.5")
check(M.luau_round(0 / 0) == 0 and M.luau_round(math.huge) == 0 and M.luau_round(-math.huge) == 0, "luau_round non-finite -> 0")

-- 3. vec3 helpers
approx(M.vec3_dot(1, 2, 3, 4, -5, 6), 12, 1e-12, "vec3_dot")
approx(M.vec3_len(3, 4, 12), 13, 1e-12, "vec3_len")
do
	local x, y, z = M.vec3_lerp(0, 10, -2, 10, 20, 6, 0.25)
	approx(x, 2.5, 1e-12, "vec3_lerp x")
	approx(y, 12.5, 1e-12, "vec3_lerp y")
	approx(z, 0.0, 1e-12, "vec3_lerp z")
end

-- 4. int16 vel / angvel packing
check(M.pack_vel_i16(0) == 0, "pack_vel_i16 zero")
check(M.pack_vel_i16(200) == 32767 and M.pack_vel_i16(999) == 32767, "pack_vel_i16 +sat")
check(M.pack_vel_i16(-200) == -32767 and M.pack_vel_i16(-999) == -32767, "pack_vel_i16 -sat")
check(M.pack_vel_i16(0 / 0) == 0 and M.pack_vel_i16(math.huge) == 0 and M.pack_vel_i16(-math.huge) == 0, "pack_vel_i16 non-finite -> 0")
approx(M.unpack_vel_i16(M.pack_vel_i16(45.123)), 45.123, 0.00306, "vel_i16 max err <= 0.00305 m/s")
approx(M.unpack_vel_i16(M.pack_vel_i16(-123.456)), -123.456, 0.00306, "vel_i16 neg max err")

check(M.pack_angvel_i16(0) == 0, "pack_angvel_i16 zero")
check(M.pack_angvel_i16(16) == 32767 and M.pack_angvel_i16(50) == 32767, "pack_angvel_i16 +sat")
check(M.pack_angvel_i16(-16) == -32767 and M.pack_angvel_i16(-50) == -32767, "pack_angvel_i16 -sat")
check(M.pack_angvel_i16(0 / 0) == 0 and M.pack_angvel_i16(math.huge) == 0, "pack_angvel_i16 non-finite -> 0")
approx(M.unpack_angvel_i16(M.pack_angvel_i16(6.1234)), 6.1234, 0.000245, "angvel_i16 max err <= 0.000244 rad/s")

-- 5. quat_normalize
do
	local x, y, z, w = M.quat_normalize(0, 0, 0, 0)
	check(x == 0 and y == 0 and z == 0 and w == 1, "quat_normalize zero -> identity")
	x, y, z, w = M.quat_normalize(0 / 0, 0, 0, 1)
	check(x == 0 and y == 0 and z == 0 and w == 1, "quat_normalize NaN -> identity")
	x, y, z, w = M.quat_normalize(0, 3, 0, 4)
	approx(x, 0, 1e-12, "quat_normalize x")
	approx(y, 0.6, 1e-12, "quat_normalize y")
	approx(z, 0, 1e-12, "quat_normalize z")
	approx(w, 0.8, 1e-12, "quat_normalize w")
end

-- 6. quat_pack_s3 / quat_unpack_s3 adversarial & Monte Carlo parity
do
	local RIGOROUS_BOUND = 0.27665
	local function s3_err(qx, qy, qz, qw)
		local p = M.quat_pack_s3(qx, qy, qz, qw)
		check(p >= 0 and p <= 0xFFFFFFFF and math.floor(p) == p, "s3 packed is u32")
		local ux, uy, uz, uw = M.quat_unpack_s3(p)
		check(M.is_finite(ux) and M.is_finite(uy) and M.is_finite(uz) and M.is_finite(uw), "s3 unpack finite")
		return M.quat_angle_deg(qx, qy, qz, qw, ux, uy, uz, uw)
	end

	check(s3_err(0, 0, 0, 1) == 0.0, "s3 identity == 0.0 deg")
	check(s3_err(0, 0, 0, -1) == 0.0, "s3 neg_identity == 0.0 deg")
	check(s3_err(INV_SQRT2, INV_SQRT2, 0, 0) == 0.0, "s3 exact_boundary_pair == 0.0 deg")
	check(s3_err(0.5, 0.5, 0.5, 0.5) <= 0.182, "s3 exact_boundary_quad <= 0.182 deg")

	-- Exercise all 4 largest-component indices, both signs
	for idx = 0, 3 do
		for _, sgn in { -1, 1 } do
			local q = { 0.1, 0.1, 0.1, 0.1 }
			q[idx + 1] = 0.9 * sgn
			check(s3_err(q[1], q[2], q[3], q[4]) <= RIGOROUS_BOUND, "s3 idx=" .. idx .. " sgn=" .. sgn)
		end
	end

	-- Gimbal +/-90 deg & tiny angle
	local gx, gy, gz, gw = M.euler_to_quat(math.pi / 2, 0.3, 1.1)
	check(s3_err(gx, gy, gz, gw) <= RIGOROUS_BOUND, "s3 gimbal +90")
	gx, gy, gz, gw = M.euler_to_quat(-math.pi / 2, -0.7, 2.4)
	check(s3_err(gx, gy, gz, gw) <= RIGOROUS_BOUND, "s3 gimbal -90")
	check(s3_err(5e-6, 0, 0, 1) <= 0.001, "s3 tiny 1e-5")

	-- Corner adversary (matches math_analysis.py:462)
	local step = INV_SQRT2 / 511.0
	local c_hi = 361.4999 * step
	local c_lo = 360.4999 * step
	local cw = math.sqrt(math.max(0.0, 1.0 - (2 * c_hi * c_hi + c_lo * c_lo)))
	local cerr = s3_err(c_hi, c_hi, c_lo, cw)
	check(cerr <= RIGOROUS_BOUND, "s3 corner adversary <= 0.27665 deg (got " .. cerr .. ")")
	check(cerr > 0.27, "s3 corner adversary near theoretical worst-case")

	-- NaN input & NaN packed
	check(s3_err(0 / 0, 0, 0, 1) == 0.0, "s3 pack NaN -> identity")
	local ux, uy, uz, uw = M.quat_unpack_s3(0 / 0)
	check(ux == 0 and uy == 0 and uz == 0 and uw == 1, "s3 unpack NaN -> identity")

	-- 20,000 deterministic Shoemake-uniform SO(3) samples
	local state = 20261221
	local function rand()
		state = (state * 1664525 + 1013904223) % 4294967296
		return state / 4294967296.0
	end
	local sum_err = 0.0
	local max_err = 0.0
	local N = 20000
	for _ = 1, N do
		local u1, u2, u3 = rand(), rand(), rand()
		local s1, s2 = math.sqrt(1.0 - u1), math.sqrt(u1)
		local t1, t2 = 2.0 * math.pi * u2, 2.0 * math.pi * u3
		local e = s3_err(s1 * math.sin(t1), s1 * math.cos(t1), s2 * math.sin(t2), s2 * math.cos(t2))
		sum_err += e
		if e > max_err then
			max_err = e
		end
	end
	check(max_err <= RIGOROUS_BOUND, "s3 20k MC max <= 0.27665 deg (got " .. max_err .. ")")
	local mean_err = sum_err / N
	check(mean_err > 0.07 and mean_err < 0.10, "s3 20k MC mean ~ 0.084 deg (got " .. mean_err .. ")")
end

-- 7. quat_slerp
do
	-- Non-unit input guard
	local sx, sy, sz, sw = M.quat_slerp(0, 0, 0, 2, 0, 0, 0, 1, 0.5)
	check(M.quat_angle_deg(sx, sy, sz, sw, 0, 0, 0, 1) == 0.0, "slerp non-unit guard == 0.0 deg")

	-- Antipodal dot < 0 takes shortest arc (10 deg, not 350 deg)
	local ang = math.rad(10.0)
	local q1x, q1y, q1z, q1w = -math.sin(ang * 0.5), 0, 0, -math.cos(ang * 0.5)
	local mx, my, mz, mw = M.quat_slerp(0, 0, 0, 1, q1x, q1y, q1z, q1w, 0.5)
	approx(M.quat_angle_deg(0, 0, 0, 1, mx, my, mz, mw), 5.0, 1e-6, "slerp antipodal shortest path 5 deg")

	-- NLERP boundary 0.9995 vs exact SLERP
	local theta_thr = math.acos(0.9995)
	local bx, bw = math.sin(theta_thr), math.cos(theta_thr)
	local max_nlerp_err = 0.0
	for k = 1, 49 do
		local u = k / 50.0
		-- Force NLERP via slightly higher dot
		local t2 = math.acos(0.999501)
		local n0, n1, n2, n3 = M.quat_slerp(0, 0, 0, 1, math.sin(t2), 0, 0, math.cos(t2), u)
		-- Exact SLERP at same angle
		local ex, ew = math.sin(u * t2), math.cos(u * t2)
		local e = M.quat_angle_deg(n0, n1, n2, n3, ex, 0, 0, ew)
		if e > max_nlerp_err then
			max_nlerp_err = e
		end
	end
	check(max_nlerp_err < 0.0001, "slerp NLERP boundary err < 0.0001 deg (got " .. max_nlerp_err .. ")")

	-- SLERP just below boundary (0.9995 -> exact acos branch)
	local cx, cy, cz, cw = M.quat_slerp(0, 0, 0, 1, bx, 0, 0, bw, 0.5)
	approx(M.quat_angle_deg(cx, cy, cz, cw, math.sin(theta_thr * 0.5), 0, 0, math.cos(theta_thr * 0.5)), 0.0, 1e-6, "slerp exact branch at 0.9995")

	-- u clamping & NaN
	local c0x, c0y, c0z, c0w = M.quat_slerp(0, 0, 0, 1, bx, 0, 0, bw, -2.0)
	approx(M.quat_angle_deg(c0x, c0y, c0z, c0w, 0, 0, 0, 1), 0.0, 1e-9, "slerp clamp u < 0")
	local c1x, c1y, c1z, c1w = M.quat_slerp(0, 0, 0, 1, bx, 0, 0, bw, 2.0)
	approx(M.quat_angle_deg(c1x, c1y, c1z, c1w, bx, 0, 0, bw), 0.0, 1e-9, "slerp clamp u > 1")
	local nax, nay, naz, naw = M.quat_slerp(0, 0, 0, 1, bx, 0, 0, bw, 0 / 0)
	approx(M.quat_angle_deg(nax, nay, naz, naw, 0, 0, 0, 1), 0.0, 1e-9, "slerp NaN u safe")
end

-- 8. euler_to_quat / quat_to_euler / heading_from_quat round-trip
do
	local cases = {
		{ 0.0, 0.0, 0.0 },
		{ 0.3, -0.2, 1.0 },
		{ -0.45, 0.65, -2.3 },
		{ 0.9, 1.2, 2.9 },
		{ math.pi * 0.5, 0.3, 1.1 },
		{ -math.pi * 0.5, -0.7, 2.4 },
	}
	for i, c in cases do
		local qx, qy, qz, qw = M.euler_to_quat(c[1], c[2], c[3], false)
		local rx, ry, rz = M.quat_to_euler(qx, qy, qz, qw, false)
		local q2x, q2y, q2z, q2w = M.euler_to_quat(rx, ry, rz, false)
		check(M.quat_angle_deg(qx, qy, qz, qw, q2x, q2y, q2z, q2w) < 1e-4, "euler<->quat round-trip case " .. i)

		-- Degrees overload
		local dqx, dqy, dqz, dqw = M.euler_to_quat(math.deg(c[1]), math.deg(c[2]), math.deg(c[3]), true)
		check(M.quat_angle_deg(qx, qy, qz, qw, dqx, dqy, dqz, dqw) < 1e-6, "euler_to_quat deg overload " .. i)
		local drx, dry, drz = M.quat_to_euler(qx, qy, qz, qw, true)
		approx(drx, math.deg(rx), 1e-6, "quat_to_euler deg x " .. i)
		approx(dry, math.deg(ry), 1e-6, "quat_to_euler deg y " .. i)
		approx(drz, math.deg(rz), 1e-6, "quat_to_euler deg z " .. i)
	end

	-- Heading matches yaw (rz)
	for _, yaw_deg in { 0, 45, -45, 90, -135, 170, -170 } do
		local qx, qy, qz, qw = M.euler_to_quat(12.0, -7.0, yaw_deg, true)
		approx(M.heading_from_quat(qx, qy, qz, qw, true), yaw_deg, 1e-6, "heading_from_quat deg " .. yaw_deg)
		approx(M.heading_from_quat(qx, qy, qz, qw, false), math.rad(yaw_deg), 1e-8, "heading_from_quat rad " .. yaw_deg)
	end
end

-- 9. omega_fd exact recovery, deadband, and s3 noise warning check
do
	local ax, ay, az = 0.2, -0.5, 0.8426
	local wt_x, wt_y, wt_z = ax * 6.0, ay * 6.0, az * 6.0
	local h = 1.0 / 25.0
	local th = 6.0 * h
	local s = math.sin(th * 0.5)
	local dqx, dqy, dqz, dqw = ax * s, ay * s, az * s, math.cos(th * 0.5)
	local q0x, q0y, q0z, q0w = M.euler_to_quat(0.3, -0.2, 1.0)
	local q1x, q1y, q1z, q1w = qmul(dqx, dqy, dqz, dqw, q0x, q0y, q0z, q0w)

	local wx, wy, wz = M.omega_fd(q0x, q0y, q0z, q0w, q1x, q1y, q1z, q1w, h)
	local err_raw = vdist(wx, wy, wz, wt_x, wt_y, wt_z)
	check(err_raw < 1e-4, "omega_fd raw quat err < 1e-4 (got " .. err_raw .. ")")

	-- Antipodal q1 gives identical omega_fd
	local nwx, nwy, nwz = M.omega_fd(q0x, q0y, q0z, q0w, -q1x, -q1y, -q1z, -q1w, h)
	approx(vdist(wx, wy, wz, nwx, nwy, nwz), 0.0, 1e-12, "omega_fd antipodal invariant")

	-- Quantized s3 input exhibits noticeable error (demonstrates raw-before-pack requirement)
	local sq0x, sq0y, sq0z, sq0w = M.quat_unpack_s3(M.quat_pack_s3(q0x, q0y, q0z, q0w))
	local sq1x, sq1y, sq1z, sq1w = M.quat_unpack_s3(M.quat_pack_s3(q1x, q1y, q1z, q1w))
	local swx, swy, swz = M.omega_fd(sq0x, sq0y, sq0z, sq0w, sq1x, sq1y, sq1z, sq1w, h)
	check(vdist(swx, swy, swz, wt_x, wt_y, wt_z) > 0.01, "omega_fd on s3-packed quats amplifies noise")

	-- Deadband default 0.005 rad/s
	local slow_ang = 0.003 * 0.05
	local sx, sy, sz = M.omega_fd(0, 0, 0, 1, 0, 0, math.sin(slow_ang * 0.5), math.cos(slow_ang * 0.5), 0.05)
	check(sx == 0 and sy == 0 and sz == 0, "omega_fd default deadband suppresses 0.003 rad/s")
	sx, sy, sz = M.omega_fd(0, 0, 0, 1, 0, 0, math.sin(slow_ang * 0.5), math.cos(slow_ang * 0.5), 0.05, 0.0)
	approx(sz, 0.003, 1e-6, "omega_fd deadband=0 passes 0.003 rad/s")

	-- Tiny h / NaN
	local zx, zy, zz = M.omega_fd(0, 0, 0, 1, 0, 0, 0.1, 0.99, 1e-7)
	check(zx == 0 and zy == 0 and zz == 0, "omega_fd tiny h -> 0")
end

-- 10. hermite_clamped_v3 exactness + all 4 guards + oblique & diagonal sweeps
do
	-- Constant exactness
	local x, y, z, used = M.hermite_clamped_v3(1, 2, 10, 0, 0, 0, 1, 2, 10, 0, 0, 0, 1.0, 0.37)
	check(used == false, "hermite constant does not fallback")
	approx(vdist(x, y, z, 1, 2, 10), 0.0, 1e-12, "hermite constant exact")

	-- Parabolic arc exactness (matches math_analysis.py self_test)
	local h = 0.05
	local p1x, p1y, p1z = 40.0 * h, 0.0, 14.0 * h - 0.5 * 9.81 * h * h
	local v1x, v1y, v1z = 40.0, 0.0, 14.0 - 9.81 * h
	local tm = 0.021
	x, y, z, used = M.hermite_clamped_v3(0, 0, 0, 40, 0, 14, p1x, p1y, p1z, v1x, v1y, v1z, h, tm / h)
	check(used == false, "hermite parabolic arc uses Hermite")
	approx(vdist(x, y, z, 40 * tm, 0, 14 * tm - 0.5 * 9.81 * tm * tm), 0.0, 1e-12, "hermite parabolic exact")

	-- highway_brake smooth check (0 trips over 6s @ 25 Hz)
	do
		local a, t_stop = -9.8, 45.0 / 9.8
		local function hb(t)
			if t <= t_stop then
				return 45.0 * t + 0.5 * a * t * t, 45.0 + a * t
			end
			return 45.0 * t_stop + 0.5 * a * t_stop * t_stop, 0.0
		end
		for i = 0, 149 do
			local t0 = i * 0.04
			local t1 = t0 + 0.04
			local hx0, hv0 = hb(t0)
			local hx1, hv1 = hb(t1)
			local px, py, pz, lerp_used = M.hermite_clamped_v3(hx0, 0, 0, hv0, 0, 0, hx1, 0, 0, hv1, 0, 0, 0.04, 0.5)
			check(not lerp_used, "highway_brake smooth interval " .. i)
			local gt_x = hb(t0 + 0.02)
			approx(px, gt_x, 0.005, "highway_brake accuracy " .. i)
			check(py == 0 and pz == 0, "highway_brake y/z zero")
		end
	end

	-- Isolated Guard (0): accel > 60 m/s^2
	check(M.should_fallback_lerp(0, 0, 0, 10, 0, 0, 0.575, 0, 0, 13.1, 0, 0, 0.05) == true, "guard 0: 62 m/s^2 triggers")
	check(M.should_fallback_lerp(0, 0, 0, 10, 0, 0, 0.57, 0, 0, 12.8, 0, 0, 0.05) == false, "guard 0: 56 m/s^2 passes")

	-- Isolated Guard (1): angle deflection > 45 deg (keep ||dv||/h <= 60 m/s^2!)
	-- speed = 1.0, angle = 50 deg, h = 0.05 -> ||dv|| = 0.845, ||dv||/h = 16.9 <= 60!
	-- Let's choose p1 along mid-vector so axis reversal/opposing displacement doesn't fire (both x,y positive)
	local a50 = math.rad(50.0)
	local v0x, v0y = math.cos(math.rad(10)), math.sin(math.rad(10))
	local v1x2, v1y2 = math.cos(math.rad(10) + a50), math.sin(math.rad(10) + a50)
	check(M.should_fallback_lerp(0, 0, 0, v0x, v0y, 0, (v0x + v1x2) * 0.025, (v0y + v1y2) * 0.025, 0, v1x2, v1y2, 0, 0.05) == true, "guard 1: >45 deg deflection triggers")

	-- Isolated Guard (2): per-axis reversal / opposing displacement (x, y, z)
	check(M.should_fallback_lerp(0, 0, 0, 0.5, 0, 0, 0.0, 0, 0, -0.5, 0, 0, 0.05) == true, "guard 2: x sign reversal")
	check(M.should_fallback_lerp(0, 0, 0, 0, 0.5, 0, 0, 0.0, 0, 0, -0.5, 0, 0.05) == true, "guard 2: y sign reversal")
	check(M.should_fallback_lerp(0, 0, 0, 0, 0, 0.5, 0, 0, 0.0, 0, 0, -0.5, 0.05) == true, "guard 2: z sign reversal")
	check(M.should_fallback_lerp(0, 0, 0, 0.5, 0, 0, -0.01, 0, 0, 0.5, 0, 0, 0.05) == true, "guard 2: v0 opposes dp")

	-- Isolated Guard (3): speed mismatch vs chord speed
	-- max(s0,s1)=2.5 > max(2.0, 2.5*0.2=0.5), ||dv||/h = 0 <= 60!
	check(M.should_fallback_lerp(0, 0, 0, 2.5, 0, 0, 0.01, 0, 0, 2.5, 0, 0, 0.05) == true, "guard 3a: max_s > 2.5*chord_s")
	-- |s0-s1| = 9.0 > max(8.0, 1.5*5.0=8.0), h=0.2 -> ||dv||/h = 45 <= 60!
	check(M.should_fallback_lerp(0, 0, 0, 1.0, 0, 0, 1.0, 0, 0, 10.0, 0, 0, 0.2) == true, "guard 3b: |s0-s1| > max(8, 1.5*chord_s)")

	-- All 6 oblique / 90-deg / reversal crash cases at 20.2 Hz -> EXACT 0.00 mm overshoot
	local hw = 1.0 / 20.2
	local crash_cases = {
		deflect_90deg = { { 40, 0, 0 }, { 0, 40, 0 } },
		scrape_oblique = { { 30, 30, 0 }, { -1.5, 30, 0 } },
		bounce_oblique_m9 = { { 30, 30, 0 }, { -9.0, 30, 0 } },
		bounce_oblique_m15 = { { 30, 30, 0 }, { -15.0, 30, 0 } },
		bounce_oblique_m25 = { { 30, 30, 0 }, { -25.0, 30, 0 } },
		slow_reversal_1_9 = { { 1.9, 0, 0 }, { -1.9, 0, 0 } },
	}
	local phases = { 0.01, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95 }
	for name, pair in crash_cases do
		local v0, v1 = pair[1], pair[2]
		local max_over = 0.0
		for _, ph in phases do
			local p0x, p0y = -v0[1] * hw * ph, -v0[2] * hw * ph
			local p1x, p1y = v1[1] * hw * (1.0 - ph), v1[2] * hw * (1.0 - ph)
			check(M.should_fallback_lerp(p0x, p0y, 0, v0[1], v0[2], 0, p1x, p1y, 0, v1[1], v1[2], 0, hw), "crash guard triggers: " .. name)
			for k = 1, 49 do
				local cx, _, _, fb = M.hermite_clamped_v3(p0x, p0y, 0, v0[1], v0[2], 0, p1x, p1y, 0, v1[1], v1[2], 0, hw, k / 50.0)
				check(fb == true, "crash uses lerp: " .. name)
				if cx > max_over then
					max_over = cx
				end
			end
		end
		check(max_over <= 0.0, name .. " overshoot == 0.00 mm (got " .. (max_over * 1000) .. " mm)")
	end

	-- Diagonal wall sweep (exact parity with tools/math_analysis.py:699-725)
	local max_pen = 0.0
	for _, wall_deg in { 5, 20, 35, 45, 60, 75, 85 } do
		local wn = math.rad(wall_deg)
		local nx, ny = -math.cos(wn), -math.sin(wn)
		local tx, ty = -ny, nx
		for _, speed in { 20.0, 40.0, 60.0 } do
			for _, inc_deg in { 5, 10, 20, 30, 40 } do
				local ia = math.rad(inc_deg)
				local vn_in = -speed * math.sin(ia)
				local vt = speed * math.cos(ia)
				for _, e in { 0.0, 0.3, 0.8 } do
					local v0x, v0y = vn_in * nx + vt * tx, vn_in * ny + vt * ty
					local vn_out = -vn_in * e
					local v1x, v1y = vn_out * nx + vt * tx, vn_out * ny + vt * ty
					for _, ph in { 0.05, 0.25, 0.5, 0.75, 0.95 } do
						local p0x, p0y = -v0x * hw * ph, -v0y * hw * ph
						local p1x, p1y = v1x * hw * (1.0 - ph), v1y * hw * (1.0 - ph)
						for k = 1, 29 do
							local px, py = M.hermite_clamped_v3(p0x, p0y, 0, v0x, v0y, 0, p1x, p1y, 0, v1x, v1y, 0, hw, k / 30.0)
							local pen = -(px * nx + py * ny)
							if pen > max_pen then
								max_pen = pen
							end
						end
					end
				end
			end
		end
	end
	check(max_pen * 1000.0 < 15.0, "diagonal wall sweep max pen < 15 mm (got " .. (max_pen * 1000.0) .. " mm)")

	-- Non-finite / h <= 0 guards
	local fx, fy, fz, ff = M.hermite_clamped_v3(0, 0, 0, 1, 0, 0, 5, 6, 7, 1, 0, 0, 0, 0.5)
	check(ff == true and fx == 5 and fy == 6 and fz == 7, "hermite h==0 returns p1 with used_lerp=true")
	fx, fy, fz, ff = M.hermite_clamped_v3(0 / 0, 0, 0, 1, 0, 0, 5, 6, 7, 1, 0, 0, 0.05, 0.5)
	check(ff == true and fx == 5 and fy == 6 and fz == 7, "hermite NaN p0 returns p1 safely")
end

-- 11. catmull_time_v3 (smooth + micro-frame guard < 10 ms)
do
	-- Exact on linear motion
	local x, y, z = M.catmull_time_v3(0, 0, 0, 0.0, 1, 2, 3, 0.05, 2, 4, 6, 0.10, 3, 6, 9, 0.15, 0.075)
	approx(vdist(x, y, z, 1.5, 3.0, 4.5), 0.0, 1e-12, "catmull_time linear exact")

	-- Passes through p1 at t1 and p2 at t2 on curved arc
	local ax, ay, az = M.catmull_time_v3(0, 0, 0, 0.0, 1, 1, 0, 0.05, 2, 0.5, 1, 0.10, 3, 2, 2, 0.15, 0.05)
	approx(vdist(ax, ay, az, 1, 1, 0), 0.0, 1e-12, "catmull_time hits p1")
	ax, ay, az = M.catmull_time_v3(0, 0, 0, 0.0, 1, 1, 0, 0.05, 2, 0.5, 1, 0.10, 3, 2, 2, 0.15, 0.10)
	approx(vdist(ax, ay, az, 2, 0.5, 1), 0.0, 1e-12, "catmull_time hits p2")

	-- Micro-frame guard (< 10 ms before t1 -> strict Lerp(p1, p2, 0.5))
	local lx, ly, lz = M.catmull_time_v3(-100, 50, 0, 0.045, 0, 0, 0, 0.050, 10, 0, 0, 0.100, 20, -30, 0, 0.150, 0.075)
	approx(vdist(lx, ly, lz, 5, 0, 0), 0.0, 1e-12, "catmull_time micro-frame t1-t0<10ms falls back to Lerp")

	-- Micro-frame guard (< 10 ms after t2 -> strict Lerp(p1, p2, 0.5))
	lx, ly, lz = M.catmull_time_v3(-10, 50, 0, 0.000, 0, 0, 0, 0.050, 10, 0, 0, 0.100, 200, -300, 0, 0.105, 0.075)
	approx(vdist(lx, ly, lz, 5, 0, 0), 0.0, 1e-12, "catmull_time micro-frame t3-t2<10ms falls back to Lerp")

	-- Tiny span guard
	lx, ly, lz = M.catmull_time_v3(0, 0, 0, 0.0, 1, 2, 3, 0.05, 4, 5, 6, 0.05, 7, 8, 9, 0.10, 0.05)
	approx(vdist(lx, ly, lz, 4, 5, 6), 0.0, 1e-12, "catmull_time h<=1e-6 returns p2")

	-- Non-finite p0 falls back to Lerp
	lx, ly, lz = M.catmull_time_v3(0 / 0, 0, 0, 0.0, 0, 0, 0, 0.05, 10, 0, 0, 0.10, 20, 0, 0, 0.15, 0.075)
	approx(vdist(lx, ly, lz, 5, 0, 0), 0.0, 1e-12, "catmull_time NaN p0 falls back to Lerp")
end

-- 12. safe_exit_vel
do
	-- Normal lerp
	local vx, vy, vz = M.safe_exit_vel(40, 0, 0, 20, 10, -4, 0.25, false)
	approx(vx, 35.0, 1e-12, "safe_exit_vel normal lerp x")
	approx(vy, 2.5, 1e-12, "safe_exit_vel normal lerp y")
	approx(vz, -1.0, 1e-12, "safe_exit_vel normal lerp z")

	-- Clamps u
	vx = M.safe_exit_vel(40, 0, 0, 20, 0, 0, -1.0, false)
	approx(vx, 40.0, 1e-12, "safe_exit_vel clamps u < 0")
	vx = M.safe_exit_vel(40, 0, 0, 20, 0, 0, 2.0, false)
	approx(vx, 20.0, 1e-12, "safe_exit_vel clamps u > 1")

	-- Discontinuity snap (never +18.5 wall slam, never -4/-10 reversal)
	vx, vy, vz = M.safe_exit_vel(40, 0, 0, -3, 0, 0, 0.2, true)
	check(vx == 40 and vy == 0 and vz == 0, "safe_exit_vel discontinuity u<0.5 snaps to v0 (+40)")
	vx, vy, vz = M.safe_exit_vel(40, 0, 0, -3, 0, 0, 0.499, true)
	check(vx == 40 and vy == 0 and vz == 0, "safe_exit_vel discontinuity u=0.499 snaps to v0")
	vx, vy, vz = M.safe_exit_vel(40, 0, 0, -3, 0, 0, 0.5, true)
	check(vx == -3 and vy == 0 and vz == 0, "safe_exit_vel discontinuity u=0.5 snaps to v1 (-3)")
	vx, vy, vz = M.safe_exit_vel(40, 0, 0, -3, 0, 0, 0.8, true)
	check(vx == -3 and vy == 0 and vz == 0, "safe_exit_vel discontinuity u=0.8 snaps to v1 (-3)")

	-- Non-finite safe
	vx, vy, vz = M.safe_exit_vel(0 / 0, 0, 0, 10, 0, 0, 0.5, false)
	check(vx == 0 and vy == 0 and vz == 0, "safe_exit_vel NaN -> 0")

	-- Confirm hermite_vel is NOT exported
	check((M :: any).hermite_vel == nil, "hermite_vel must NOT be exported")
end

print(string.format("OK: test_math3d.luau passed (%d assertions).", passed))
