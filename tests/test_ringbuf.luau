--!nonstrict
-- tests/test_ringbuf.luau — Offline unit & memory-budget tests for packed-buffer rewindvi_ringbuf.luau.
-- Run with: .\tools\bin\luau.exe tests\test_ringbuf.luau

local TimelineMod = require("../src/lib/rewindvi_ringbuf")
local Math3D = require("../src/lib/rewindvi_math3d")

local passed = 0
local failed = 0

local function assert_eq(got: any, exp: any, msg: string)
	if got ~= exp then
		failed += 1
		error(string.format("FAIL: %s (got=%s, expected=%s)", msg, tostring(got), tostring(exp)), 2)
	end
	passed += 1
end

local function assert_near(got: number, exp: number, eps: number, msg: string)
	if math.abs(got - exp) > eps then
		failed += 1
		error(string.format("FAIL: %s (got=%.6f, expected=%.6f, eps=%.6f)", msg, got, exp, eps), 2)
	end
	passed += 1
end

local function assert_true(cond: boolean, msg: string)
	if not cond then
		failed += 1
		error("FAIL: " .. msg, 2)
	end
	passed += 1
end

local function assert_false(cond: boolean, msg: string)
	if cond then
		failed += 1
		error("FAIL: " .. msg, 2)
	end
	passed += 1
end

local function test_constants_and_sample_interval()
	assert_eq(TimelineMod.DEFAULT_HORIZON_S, 15.0, "DEFAULT_HORIZON_S")
	assert_eq(TimelineMod.DEFAULT_MAX_TRACKS, 96, "DEFAULT_MAX_TRACKS")
	assert_eq(TimelineMod.K_GONE, 1.0, "K_GONE")
	assert_eq(TimelineMod.K_FASTEST, 90.0, "K_FASTEST")
	assert_eq(TimelineMod.K_TELEPORT, 30.0, "K_TELEPORT")
	assert_eq(TimelineMod.K_SAMPLE_CLOSE, 0.05, "K_SAMPLE_CLOSE")
	assert_eq(TimelineMod.K_SAMPLE_MID, 0.12, "K_SAMPLE_MID")
	assert_eq(TimelineMod.K_SAMPLE_FAR, 0.30, "K_SAMPLE_FAR")
	assert_eq(TimelineMod.K_SAMPLE_REST, 0.40, "K_SAMPLE_REST")
	assert_eq(TimelineMod.K_MAX_SHOTS, 320, "K_MAX_SHOTS")
	assert_eq(TimelineMod.K_MAX_MOMENTS, 128, "K_MAX_MOMENTS")
	assert_eq(TimelineMod.K_MAX_LOADOUT, 320, "K_MAX_LOADOUT")
	assert_eq(TimelineMod.K_MAX_PLAYER_SAMPLES, 320, "K_MAX_PLAYER_SAMPLES")
	assert_eq(TimelineMod.K_MAX_ENTITY_SAMPLES, 160, "K_MAX_ENTITY_SAMPLES")
	assert_eq(TimelineMod.K_MAX_OBJ_SAMPLES, 64, "K_MAX_OBJ_SAMPLES")
	assert_eq(TimelineMod.SAMPLE_STRIDE, 112, "SAMPLE_STRIDE == 112")

	assert_eq(TimelineMod.sample_interval(10, true, true), 0.40, "object at rest")
	assert_eq(TimelineMod.sample_interval(10, true, false), 0.05, "moving object")
	assert_eq(TimelineMod.sample_interval(150, true, false), 0.05, "moving object ignores distance")
	assert_eq(TimelineMod.sample_interval(0, false, false), 0.05, "close entity 0m")
	assert_eq(TimelineMod.sample_interval(45, false, false), 0.05, "close entity 45m")
	assert_eq(TimelineMod.sample_interval(45.1, false, false), 0.12, "mid entity 45.1m")
	assert_eq(TimelineMod.sample_interval(100, false, false), 0.12, "mid entity 100m")
	assert_eq(TimelineMod.sample_interval(100.1, false, false), 0.30, "far entity 100.1m")
	assert_eq(TimelineMod.sample_interval(0 / 0, false, false), 0.05, "NaN distance defaults close")

	local tl = TimelineMod.new()
	assert_eq(tl:get_horizon_s(), 15.0, "default horizon")
	tl:set_horizon_s(1.0)
	assert_eq(tl:get_horizon_s(), 2.0, "horizon clamped min 2.0")
	tl:set_horizon_s(99.0)
	assert_eq(tl:get_horizon_s(), 60.0, "horizon clamped max 60.0")
	tl:set_horizon_s(0 / 0)
	assert_eq(tl:get_horizon_s(), 60.0, "horizon ignores NaN")
	tl:set_horizon_s(20.0)
	assert_eq(tl:get_horizon_s(), 20.0, "horizon set valid")

	local ps, wt, tot = tl:counts()
	assert_eq(ps, 0, "empty player_samples")
	assert_eq(wt, 0, "empty world_tracks")
	assert_eq(tot, 0, "empty total_samples")
	assert_eq(tl:oldest_t(), nil, "empty oldest_t")
	assert_eq(tl:newest_t(), nil, "empty newest_t")
	assert_eq(tl:buffer_span_s(), 0.0, "empty buffer_span_s")
	assert_true(tl:memory_bytes() < 8192, "empty aux buffer footprint < 8 KiB")
end

local function test_packed_roundtrip_and_ring_wrap_grow()
	local tl = TimelineMod.new({ horizon_s = 15.0 })
	local car_handle = "veh_handle_16b__"
	-- Push vehicle sample with every packed field populated
	tl:add(car_handle, {
		t = 10.123456789,
		kind = "veh",
		model = 0xDEADBEEF,
		px = 123.5, py = -45.25, pz = 18.75,
		rx = 0.1, ry = -0.2, rz = 1.5,
		is_veh = true,
		dead = false,
		health = 875.0,
		engine = 0.85,
		body = 0.72,
		tank = 0.91,
		dirt = 7.5,
		tyres = 0x55,
		doors = 0x2A,
		windows = 0xC3,
		broken_parts = 3,
		broken_groups = 1,
		loosen_parts = 0.65,
		rail_speed = 12.25,
		is_rail = true,
		switches = { engine = true, siren = true, alarm = false, lights = true, handbrake = true, lock = 4 },
		door_angles = { [0] = 0.0, [1] = 0.25, [2] = 0.5, [3] = 0.75, [4] = 1.0, [5] = 0.1 },
	})
	local s = tl:at(car_handle, 10.123456789)
	assert_true(s ~= nil, "packed veh sample read back")
	assert_near(s.t, 10.123456789, 1e-12, "f64 timestamp exact")
	assert_eq(s.kind, "veh", "kind veh")
	assert_eq(s.model, 0xDEADBEEF, "u32 model exact")
	assert_near(s.px, 123.5, 1e-5, "px")
	assert_near(s.py, -45.25, 1e-5, "py")
	assert_near(s.pz, 18.75, 1e-5, "pz")
	assert_near(s.rx, 0.1, 1e-5, "rx")
	assert_near(s.ry, -0.2, 1e-5, "ry")
	assert_near(s.rz, 1.5, 1e-5, "rz")
	assert_true(s.is_veh, "is_veh true")
	assert_true(s.is_rail, "is_rail true")
	assert_false(s.dead, "dead false")
	assert_near(s.health, 875.0, 1e-4, "health")
	assert_near(s.engine, 0.85, 1e-5, "engine")
	assert_near(s.body, 0.72, 1e-5, "body")
	assert_near(s.tank, 0.91, 1e-5, "tank")
	assert_near(s.dirt, 7.5, 0.001, "dirt u16")
	assert_eq(s.tyres, 0x55, "tyres mask")
	assert_eq(s.doors, 0x2A, "doors mask")
	assert_eq(s.windows, 0xC3, "windows mask")
	assert_eq(s.broken_parts, 3, "broken_parts")
	assert_eq(s.broken_groups, 1, "broken_groups")
	assert_near(s.loosen_parts, 0.65, 1e-5, "loosen_parts")
	assert_near(s.rail_speed, 12.25, 1e-5, "rail_speed")
	assert_true(s.switches.engine, "switch engine")
	assert_true(s.switches.siren, "switch siren")
	assert_false(s.switches.alarm, "switch alarm")
	assert_true(s.switches.lights, "switch lights")
	assert_true(s.switches.handbrake, "switch handbrake")
	assert_eq(s.switches.lock, 4, "switch lock")
	assert_near(s.door_angles[0], 0.0, 0.005, "door_angle 0")
	assert_near(s.door_angles[1], 0.25, 0.005, "door_angle 1")
	assert_near(s.door_angles[2], 0.5, 0.005, "door_angle 2")
	assert_near(s.door_angles[3], 0.75, 0.005, "door_angle 3")
	assert_near(s.door_angles[4], 1.0, 0.005, "door_angle 4")
	assert_near(s.door_angles[5], 0.1, 0.005, "door_angle 5")

	-- Seated ped with interned vehicle handle & negative seat (-1 driver)
	tl:add("ped_seated", { t = 10.0, kind = "ped", model = 42, px = 1, py = 2, pz = 3, vehicle = car_handle, seat = -1, down = true })
	local out_ped = {}
	local sp = tl:at("ped_seated", 10.0, nil, out_ped)
	assert_eq(sp, out_ped, "at() populates caller out_tbl")
	assert_eq(sp.vehicle, car_handle, "interned vehicle handle roundtrip")
	assert_eq(sp.seat, -1, "i8 seat -1 roundtrip")
	assert_true(sp.down, "down flag roundtrip")
	assert_eq(sp.door_angles, nil, "no stale door_angles on ped")
	assert_eq(sp.switches, nil, "no stale switches on ped")

	-- Force ring_head wrap-around BEFORE grow (exact binary dt=0.25: cap=16, push 12, expire via horizon, then wrap & grow!)
	local tl_wrap = TimelineMod.new({ horizon_s = 2.0 })
	for i = 0, 11 do
		tl_wrap:add("w", { t = i * 0.25, kind = "veh", model = 7, px = i, py = 0, pz = 0 })
	end
	for i = 12, 50 do
		tl_wrap:add("w", { t = i * 0.25, kind = "veh", model = 7, px = i, py = 0, pz = 0 })
	end
	local trw = tl_wrap:get_track("w")
	assert_eq(tl_wrap:track_len("w"), trw.len, "track_len matches")
	assert_true(trw.head <= trw.tail, "head<=tail non-empty contract")
	assert_near(tl_wrap:track_back("w").px, 50.0, 1e-5, "back preserved after wrap")
	assert_near(tl_wrap:track_front("w").px, 42.0, 1e-5, "bracket front preserved after wrap (42*0.25==10.5)")

	-- Trigger grow across wrapped ring_head (54 samples -> cap grows 16 -> 32 -> 64)
	tl_wrap:set_horizon_s(15.0)
	for i = 51, 95 do
		tl_wrap:add("w", { t = i * 0.25, kind = "veh", model = 7, px = i, py = 0, pz = 0 })
	end
	local trw2 = tl_wrap:get_track("w")
	assert_true(trw2.cap >= 64, "ring grew past 16 -> 64+")
	assert_near(tl_wrap:at("w", 12.0).px, 48.0, 1e-4, "grown wrapped ring bsearch exact")
	assert_near(tl_wrap:at("w", 23.75).px, 95.0, 1e-4, "grown wrapped ring newest exact")
end

local function test_horizon_bracket_and_caps()
	local tl = TimelineMod.new({ horizon_s = 10.0 })
	for i = 0, 499 do
		local t = i * 0.25
		tl:add("p", { t = t, kind = "player", model = 1, px = t * 2.0, py = 0, pz = 0, rx = 0, ry = 0, rz = 0 })
	end
	local tr = tl:get_track("p")
	assert_true(tr ~= nil, "player track exists")
	local newest = 499 * 0.25
	local cutoff = newest - 10.0
	local oldest = tl:oldest_t("p") :: number
	local after_oldest = tl:at("p", cutoff)
	assert_true(oldest <= cutoff, "oldest straddles or hits cutoff")
	assert_true(after_oldest ~= nil, "sample available at exact horizon cutoff")
	assert_true(tr.cap <= 64, "horizon-trimmed player stayed compact (<=64)")

	-- Confirm player cap = 320, entity cap = 160, obj cap = 64
	local tl2 = TimelineMod.new({ horizon_s = 60.0 })
	for i = 0, 400 do
		local t = i * 0.05
		tl2:add("p", { t = t, kind = "player", model = 1, px = t, py = 0, pz = 0 })
		tl2:add("v", { t = t, kind = "veh", model = 2, px = t, py = 0, pz = 0 })
		tl2:add("o", { t = t, kind = "obj", model = 3, px = t, py = 0, pz = 0 })
	end
	local ps2, wt2, tot2 = tl2:counts()
	assert_eq(ps2, 320, "player capped at 320")
	assert_eq(wt2, 2, "two world tracks")
	assert_eq(tl2:track_len("v"), 160, "veh capped at 160")
	assert_eq(tl2:track_len("o"), 64, "obj capped at 64")
	assert_eq(tot2, 320 + 160 + 64, "total_samples exact")
	assert_near(tl2:newest_t("p") :: number, 400 * 0.05, 1e-6, "newest intact after cap")
end

local function test_unified_horizon_and_handle_reuse_and_rename()
	local tl = TimelineMod.new({ horizon_s = 5.0 })
	tl:add("p", { t = 0.0, kind = "player", model = 10, px = 0, py = 0, pz = 0, rx = 0, ry = 0, rz = 0 })
	tl:add("v1", { t = 0.0, kind = "veh", model = 200, px = 5, py = 0, pz = 0, rx = 0, ry = 0, rz = 0 })
	tl:add("p", { t = 2.0, kind = "player", model = 10, px = 4, py = 0, pz = 0, rx = 0, ry = 0, rz = 0 })
	tl:add("v1", { t = 2.0, kind = "veh", model = 200, px = 15, py = 0, pz = 0, rx = 0, ry = 0, rz = 0 })

	local vp = tl:at("v1", 2.0)
	assert_near(vp.vx, 5.0, 1e-5, "derived linear vx == (15-5)/2")

	tl:set_owner_meta("v1", { owner = "hero", plate = "VI" })
	assert_true(tl:rename("v1", "v2"), "rename v1->v2")
	assert_false(tl:has("v1"), "old key gone")
	assert_true(tl:has("v2"), "new key exists")
	assert_eq(tl:get_owner_meta("v2").plate, "VI", "meta preserved across rename")
	assert_near(tl:at("v2", 1.0).px, 10.0, 1e-5, "samples preserved across rename")

	-- Handle reuse: different non-nil model resets track!
	tl:add("v2", { t = 3.0, kind = "veh", model = 999, px = 100, py = 0, pz = 0 })
	local tr = tl:get_track("v2")
	assert_eq(tr.model, 999, "model updated on reuse")
	assert_eq(tr.len, 1, "track reset to 1 sample on model change")
	assert_eq(tr.first_seen_t, 3.0, "first_seen_t reset on reuse")
	assert_eq(tl:at("v2", 3.0).vx, 0.0, "no bogus vel across handle reuse")

	-- Nil model does NOT reset track
	tl:add("v2", { t = 3.5, kind = "veh", model = nil, px = 105, py = 0, pz = 0 })
	assert_eq(tr.model, 999, "nil model preserves track model")
	assert_eq(tr.len, 2, "nil model does not reset track")
	assert_near(tl:at("v2", 3.5).vx, 10.0, 1e-5, "vel derived normally when model nil")

	local ps, wt, tot = tl:counts()
	assert_eq(ps, 2, "player samples 2")
	assert_eq(wt, 1, "world tracks 1")
	assert_eq(tot, 4, "total samples 4")

	-- Reset player track to kind="veh" clears player_key
	tl:add("p", { t = 4.0, kind = "veh", model = 10, px = 0, py = 0, pz = 0 })
	local ps2, wt2, tot2 = tl:counts()
	assert_eq(ps2, 0, "player_key cleared when kind changed from player")
	assert_eq(wt2, 2, "both tracks now counted as world")
	assert_eq(tot2, 3, "total samples updated after reset")

	assert_true(tl:forget("v2"), "forget existing")
	assert_false(tl:forget("v2"), "forget missing returns false")
	assert_eq(tl:buffer_span_s(), 0.0, "single sample span 0")
	local keys = tl:track_keys()
	assert_eq(#keys, 1, "track_keys len 1")
	assert_eq(keys[1], "p", "remaining key p")

	tl:clear_all()
	assert_eq(tl:oldest_t(), nil, "clear_all empties tracks")
	assert_eq(#tl:track_keys(), 0, "clear_all zero keys")
end

local function test_at_edges_since_kgone_and_drove_off_vs_ped_gap()
	local tl = TimelineMod.new({ horizon_s = 15.0, k_gone = 1.0 })

	tl:add("ped1", { t = 1.0, kind = "ped", model = 1, px = 0, py = 0, pz = 0 })
	tl:add("ped1", { t = 3.0, kind = "ped", model = 1, px = 2, py = 0, pz = 0 })
	assert_eq(tl:at("ped1", 0.5), nil, "before front without since returns nil")
	assert_true(tl:at("ped1", 1.0) ~= nil, "at exact front returns sample")
	assert_eq(tl:at("ped1", 2.0), nil, "ped gap 2.0s > k_gone returns nil")
	assert_true(tl:at("ped1", 3.5) ~= nil, "k_gone hold within 1.0s returns back")
	assert_eq(tl:at("ped1", 4.5), nil, "past k_gone returns nil")

	tl:add("obj1", { t = 2.0, kind = "obj", model = 5, since = true, px = 1, py = 2, pz = 3 })
	local before_obj = tl:at("obj1", 0.5)
	assert_true(before_obj ~= nil, "since=true returns front before front.t")
	assert_near(before_obj.px, 1.0, 1e-6, "since front px")

	tl:add("car1", { t = 1.0, kind = "veh", is_veh = true, model = 10, px = 0, py = 0, pz = 0 })
	tl:add("car1", { t = 3.0, kind = "veh", is_veh = true, model = 10, px = 60, py = 0, pz = 0 })
	local drove = tl:at("car1", 2.0)
	assert_true(drove ~= nil, "drove_off blends across gap > k_gone")
	assert_near(drove.px, 30.0, 1e-5, "drove_off midpoint px == 30")

	tl:add("train1", { t = 1.0, kind = "veh", is_veh = true, is_rail = true, model = 20, px = 0, py = 0, pz = 0 })
	tl:add("train1", { t = 3.0, kind = "veh", is_veh = true, is_rail = true, model = 20, px = 60, py = 0, pz = 0 })
	assert_eq(tl:at("train1", 2.0), nil, "rail vehicle gap returns nil")

	tl:add("car2", { t = 1.0, kind = "veh", is_veh = true, model = 10, px = 0, py = 0, pz = 0 })
	tl:add("car2", { t = 3.0, kind = "veh", is_veh = true, model = 10, px = 300, py = 0, pz = 0 })
	assert_eq(tl:at("car2", 2.0), nil, "teleported vehicle gap returns nil")

	assert_true(tl:at("ped1", 2.0, 2.5) ~= nil, "custom k_gone allows wider gap")
end

local function test_moved_math_quat_parity_and_blend_state()
	assert_true(TimelineMod.moved({ t = 0, px = 0, py = 0, pz = 0 }, { t = 0.05, px = 30, py = 0, pz = 0 }), "30m ped OK")
	assert_false(TimelineMod.moved({ t = 0, px = 0, py = 0, pz = 0 }, { t = 0.05, px = 30.1, py = 0, pz = 0 }), "30.1m ped teleport")
	assert_true(TimelineMod.moved({ t = 0, is_veh = true, px = 0, py = 0, pz = 0 }, { t = 1.0, is_veh = true, px = 90, py = 0, pz = 0 }), "90m/s veh OK")
	assert_false(TimelineMod.moved({ t = 0, is_veh = true, px = 0, py = 0, pz = 0 }, { t = 1.0, is_veh = true, px = 90.1, py = 0, pz = 0 }), "90.1m/s veh teleport")
	assert_false(TimelineMod.moved({ t = 0, px = 0 / 0, py = 0, pz = 0 }, { t = 1.0, px = 0, py = 0, pz = 0 }), "NaN moved false")

	local cases = {
		{ 0.0, 0.0, 0.0 },
		{ 0.2, 0.3, 0.4 },
		{ -0.5, 1.1, -2.3 },
		{ math.pi * 0.5, 0.4, -0.7 },
		{ -math.pi * 0.5, -0.2, 1.2 },
	}
	for _, c in cases do
		local rx, ry, rz = c[1], c[2], c[3]
		local qx, qy, qz, qw = TimelineMod.euler_to_quat_zxy(rx, ry, rz)
		local mx, my, mz, mw = Math3D.euler_to_quat(rx, ry, rz, false)
		assert_near(qx, mx, 1e-6, "euler_to_quat qx parity")
		assert_near(qy, my, 1e-6, "euler_to_quat qy parity")
		assert_near(qz, mz, 1e-6, "euler_to_quat qz parity")
		assert_near(qw, mw, 1e-6, "euler_to_quat qw parity")

		local erx, ery, erz = TimelineMod.quat_to_euler_zxy(qx, qy, qz, qw)
		local mrx, mry, mrz = Math3D.quat_to_euler(qx, qy, qz, qw, false)
		assert_near(erx, mrx, 1e-5, "quat_to_euler rx parity")
		assert_near(ery, mry, 1e-5, "quat_to_euler ry parity")
		assert_near(erz, mrz, 1e-5, "quat_to_euler rz parity")
	end

	local _, _, tz = TimelineMod.turn_between(0, 0, math.pi - 0.1, 0, 0, -math.pi + 0.1, 0.5)
	assert_near(math.abs(tz), math.pi, 1e-4, "turn_between wraps cleanly through +-pi")

	local wx, wy, wz = TimelineMod.spin_between(0, 0, 0.1, 0, 0, 0.6, 0.25)
	assert_near(wx, 0.0, 1e-5, "spin_between wx 0")
	assert_near(wy, 0.0, 1e-5, "spin_between wy 0")
	assert_near(wz, 2.0, 1e-4, "spin_between wz +2 rad/s")
	local sx0, sy0, sz0 = TimelineMod.spin_between(0, 0, 0, 0, 0, 1.0, 0.0)
	assert_eq(sx0 + sy0 + sz0, 0.0, "spin_between dt=0 guard")

	local a = {
		t = 1.0, px = 0, py = 0, pz = 0, rx = 0, ry = 0, rz = 3.0,
		dead = false, tyres = 0x01, doors = 0x02,
		door_angles = { [0] = 0.0, [1] = 1.0 },
		wheels = { { spin = 3.0, speed = 10.0 } },
	}
	local b = {
		t = 1.5, px = 10, py = 20, pz = 0, rx = 0, ry = 0, rz = -3.0,
		dead = true, tyres = 0x0F, doors = 0x0F,
		door_angles = { [0] = 0.8, [1] = 0.0 },
		wheels = { { spin = -3.0, speed = 20.0 } },
	}
	local out_b = {}
	local mid = TimelineMod.blend_state(a, b, 0.5, out_b)
	assert_eq(mid, out_b, "blend_state reuses out_tbl")
	assert_eq(mid.dead, false, "discrete dead copied from older")
	assert_eq(mid.tyres, 0x01, "discrete tyres mask copied from older")
	assert_eq(mid.doors, 0x02, "discrete doors mask copied from older")
	assert_near(mid.px, 5.0, 1e-6, "blend px")
	assert_near(mid.py, 10.0, 1e-6, "blend py")
	local mid_diff = math.abs(((mid.rz - math.pi + math.pi) % (2 * math.pi)) - math.pi)
	assert_near(mid_diff, 0.0, 1e-4, "wrapped Euler fast path across +-pi")
	assert_near(mid.door_angles[0], 0.4, 1e-6, "door_angles blended")
	assert_near(mid.wheels[1].speed, 15.0, 1e-6, "wheel speed blended")
	local spin_diff = math.abs(((mid.wheels[1].spin - math.pi + math.pi) % (2 * math.pi)) - math.pi)
	assert_near(spin_diff, 0.0, 1e-4, "wheel spin wrapped")
	mid.door_angles[0] = 0.99
	mid.wheels[1].speed = 99.0
	assert_eq(a.door_angles[0], 0.0, "older door_angles unmutated")
	assert_eq(a.wheels[1].speed, 10.0, "older wheels unmutated")

	local mid_big = TimelineMod.blend_state({ t = 1.0, px = 0, py = 0, pz = 0, rx = 0, ry = 0, rz = 0.0 }, { t = 1.5, px = 0, py = 0, pz = 0, rx = 0, ry = 0, rz = 1.2 }, 0.5)
	assert_near(mid_big.rz, 0.6, 1e-4, "quat fallback blend midpoint")

	local mid_tp = TimelineMod.blend_state(a, { t = 1.1, px = 100, py = 0, pz = 0, rx = 0, ry = 0, rz = 0, dead = true }, 0.5)
	assert_eq(mid_tp.px, 0, "blend_state refuses teleport")
	assert_eq(mid_tp.dead, false, "blend_state returns older on teleport")

	-- NaN/Inf guards
	local qnx, qny, qnz, qnw = TimelineMod.euler_to_quat_zxy(0 / 0, math.huge, -math.huge)
	assert_eq(qnw, 1.0, "NaN euler_to_quat identity w")
	assert_eq(qnx + qny + qnz, 0.0, "NaN euler_to_quat identity xyz")
	local rnx, rny, rnz = TimelineMod.quat_to_euler_zxy(0 / 0, 0, 0, 0)
	assert_eq(rnx + rny + rnz, 0.0, "NaN quat_to_euler zero")
	local tl_nan = TimelineMod.new()
	assert_false(tl_nan:add("x", { t = 0 / 0, px = 0, py = 0, pz = 0 }), "NaN t rejected")
	assert_true(tl_nan:add("x", { t = 1.0, px = 0 / 0, py = math.huge, pz = -math.huge, rx = 0 / 0 }), "NaN pos sanitized")
	local sx = tl_nan:at("x", 1.0)
	assert_eq(sx.px + sx.py + sx.pz + sx.rx, 0.0, "sanitized NaN/Inf pos/rot")
end

local function test_repair_for_and_harder_wholer_and_at_rest()
	assert_eq(TimelineMod.health_scale(0.95), 1.0, "scale 0..1")
	assert_eq(TimelineMod.health_scale(2.0), 1.0, "scale boundary 2.0 -> 1.0")
	assert_eq(TimelineMod.health_scale(2.01), 1000.0, "scale >2.0 -> 1000.0")
	assert_eq(TimelineMod.health_scale(1000.0), 1000.0, "scale 1000")

	local r1 = TimelineMod.repair_for(
		{ body = 0.9, engine = 1.0, tank = 1.0, tyres = 0x01, doors = 0x00, windows = 0x00, broken_parts = 0, loosen_parts = 1.0 },
		{ body = 0.9, engine = 1.0, tank = 1.0, tyres = 0x05, doors = 0x00, windows = 0x00, broken_parts = 0, loosen_parts = 1.0 }
	)
	assert_eq(r1.scale, 1.0, "r1 scale 1.0")
	assert_true(r1.any, "r1 any true")
	assert_false(r1.whole, "r1 whole false (tyre only)")
	assert_eq(r1.fix_tyres, 0x04, "r1 fix only newly burst tyre bit 2")

	local r2 = TimelineMod.repair_for(
		{ body = 0.85, engine = 0.9, tank = 1.0, tyres = 0x01, doors = 0x02, windows = 0x04, broken_parts = 1, loosen_parts = 1.0 },
		{ body = 0.85, engine = 0.9, tank = 1.0, tyres = 0x03, doors = 0x02, windows = 0x04, broken_parts = 1, loosen_parts = 0.5 }
	)
	assert_true(r2.whole, "r2 loosen_parts drop triggers whole")
	assert_eq(r2.rebreak_tyres, 0x01, "r2 rebreak pre-existing tyre")
	assert_eq(r2.rebreak_doors, 0x02, "r2 rebreak pre-existing door")
	assert_eq(r2.rebreak_windows, 0x04, "r2 rebreak pre-existing window")
	assert_eq(r2.fix_tyres, 0, "r2 fix_tyres 0 when whole")

	local r3 = TimelineMod.repair_for(
		{ body = 700, engine = 900, tank = 1000, tyres = 0, doors = 0, windows = 0 },
		{ body = 650, engine = 900, tank = 1000, tyres = 0, doors = 0, windows = 0 }
	)
	assert_eq(r3.scale, 1000.0, "r3 scale 1000")
	assert_true(r3.any, "r3 any true")
	assert_false(r3.whole, "r3 lost=0.05 < before=0.30 -> not whole")

	local r4 = TimelineMod.repair_for(
		{ body = 900, engine = 900, tank = 1000, tyres = 0x08, doors = 0, windows = 0 },
		{ body = 700, engine = 900, tank = 1000, tyres = 0x08, doors = 0, windows = 0 }
	)
	assert_true(r4.whole, "r4 lost=0.20 >= before=0.10 -> whole")
	assert_eq(r4.rebreak_tyres, 0x08, "r4 rebreak pre-existing tyre")

	local r_dead = TimelineMod.repair_for({ dead = true, body = 100, engine = 0 }, { dead = true, body = 0, engine = 0 })
	assert_false(r_dead.any, "no repair if then_s.dead")

	-- Packed-buffer harder_before / wholer_before / at_rest
	local tl = TimelineMod.new()
	tl:add("v", { t = 0.0, kind = "veh", model = 1, px = 0, py = 0, pz = 0, body = 1.0, broken_parts = 0, loosen_parts = 1.0 })
	tl:add("v", { t = 1.0, kind = "veh", model = 1, px = 0, py = 0, pz = 0, body = 0.5, broken_parts = 1, loosen_parts = 0.7 })
	tl:add("v", { t = 2.0, kind = "veh", model = 1, px = 0, py = 0, pz = 0, body = 0.4, broken_parts = 2, loosen_parts = 0.4 })
	local tr = tl:get_track("v")
	assert_true(TimelineMod.harder_before(tr, { t = 1.5, body = 0.5 }, 0.1), "harder hit before t=1.5 defers fix")
	assert_false(TimelineMod.harder_before(tr, { t = 1.5, body = 0.5 }, 0.6), "current dent larger than earlier -> fix now")
	assert_false(TimelineMod.harder_before(tr, { t = 0.0, body = 1.0 }, 0.1), "nothing cleaner before t=0")
	assert_true(TimelineMod.wholer_before(tr, { t = 1.5, broken_parts = 1, loosen_parts = 0.7 }), "wholer before t=1.5")
	assert_false(TimelineMod.wholer_before(tr, { t = 0.0, broken_parts = 0, loosen_parts = 1.0 }), "nothing wholer before t=0")

	tl:add("o", { t = 0.0, kind = "obj", model = 7, px = 0, py = 0, pz = 0, rx = 0, ry = 0, rz = 0, broken = false, broken_parts = 0 })
	tl:add("o", { t = 0.5, kind = "obj", model = 7, px = 0.002, py = 0.001, pz = 0.0, rx = 0.001, ry = 0, rz = 0, broken = false, broken_parts = 0 })
	assert_true(tl:at_rest("o"), "object at_rest within 0.005")
	tl:add("o", { t = 1.0, kind = "obj", model = 7, px = 0.002, py = 0.001, pz = 0.0, rx = 0.001, ry = 0, rz = 0, broken = true, broken_parts = 1 })
	assert_false(tl:at_rest("o"), "broken_parts change breaks at_rest")
	assert_true(TimelineMod.wholer_before(tl:get_track("o"), { t = 1.0, broken = true, broken_parts = 1 }), "object wholer before break")
	assert_true(TimelineMod.is_still({ vx = 0.01, vy = 0.02, vz = 0.0 }), "is_still < 0.05")
	assert_false(TimelineMod.is_still({ vx = 0.05, vy = 0.0, vz = 0.0 }), "is_still >= 0.05 false")
end

local function test_aux_histories_shot_cut_and_multi_rewind_cut()
	local tl = TimelineMod.new({ horizon_s = 10.0 })
	tl:add("p", { t = 1.0, kind = "player", model = 1, px = 0, py = 0, pz = 0 })
	tl:add("p", { t = 2.0, kind = "player", model = 1, px = 2, py = 0, pz = 0 })
	tl:add("p", { t = 3.0, kind = "player", model = 1, px = 4, py = 0, pz = 0 })
	tl:add("p", { t = 4.0, kind = "player", model = 1, px = 6, py = 0, pz = 0 })
	tl:add("v_late", { t = 3.5, kind = "veh", model = 9, px = 9, py = 0, pz = 0 })

	tl:push_moment({ t = 1.0, h = 23, m = 59, s = 0, day = 31, month = 12, year = 2026, stars = 0, score = 0 })
	tl:push_moment({ t = 3.0, h = 0, m = 0, s = 5, day = 1, month = 1, year = 2027, stars = 2, score = 150 })
	assert_eq(tl:moment_at(2.5).stars, 0, "moment_at 2.5 picks t=1.0")
	assert_eq(tl:moment_at(3.5).stars, 2, "moment_at 3.5 picks t=3.0")
	assert_eq(tl:moment_at(3.5).year, 2027, "moment_at year u16")
	assert_eq(tl:moment_at(3.5).score, 150, "moment_at score i32")

	local WEP_PISTOL = 0x1B06D571
	local WEP_RIFLE = 0xBFEFFF6D
	local ammo = { [0x743D4F54] = 24, [0x9206D463] = 90 }
	tl:push_loadout({ t = 1.0, weapon = WEP_PISTOL, ammo = ammo, clip = 12 })
	ammo[0x743D4F54] = 999
	tl:push_loadout({ t = 3.0, weapon = WEP_RIFLE, ammo = ammo, clip = 30 })
	local lo1 = tl:loadout_at(2.0)
	assert_eq(lo1.weapon, WEP_PISTOL, "loadout_at 2.0 weapon u32")
	assert_eq(lo1.clip, 12, "loadout_at 2.0 clip")
	assert_eq(lo1.ammo[0x743D4F54], 24, "push_loadout packed ammo isolated")
	lo1.ammo[0x743D4F54] = 0
	assert_eq(tl:loadout_at(2.0).ammo[0x743D4F54], 24, "loadout_at re-reads intact buffer")

	tl:push_shot({ t = 1.0, px = 0, py = 0, pz = 2, rx = 0, ry = 0, rz = 0, fov = 50 })
	tl:push_shot({ t = 2.0, px = 4, py = 0, pz = 2, rx = 0, ry = 0, rz = 0.4, fov = 60 })
	tl:push_shot({ t = 3.0, px = 20, py = 0, pz = 2, rx = 0, ry = 0, rz = 1.0, fov = 45 })
	local sh_mid = tl:shot_at(1.5)
	assert_near(sh_mid.px, 2.0, 1e-5, "shot_at blends under 8m")
	assert_near(sh_mid.fov, 55.0, 1e-5, "shot_at blends fov")
	assert_near(sh_mid.rz, 0.2, 1e-5, "shot_at blends rz")
	local sh_cut = tl:shot_at(2.5)
	assert_near(sh_cut.px, 4.0, 1e-5, "shot_at refuses blend > 8m (returns before)")
	assert_near(sh_cut.fov, 60.0, 1e-5, "shot_at cut keeps before fov")

	local removed = tl:cut(2.2)
	assert_eq(removed, 3, "cut removed 2 player samples + 1 v_late sample")
	assert_false(tl:has("v_late"), "empty track dropped after cut")
	assert_near(tl:newest_t("p") :: number, 2.0, 1e-6, "player newest == 2.0 after cut")
	assert_eq(tl:moment_at(4.0).stars, 0, "future moment discarded by cut")
	assert_eq(tl:loadout_at(4.0).weapon, WEP_PISTOL, "future loadout discarded by cut")
	assert_near(tl:shot_at(4.0).px, 4.0, 1e-5, "future shot discarded by cut")

	tl:add("p", { t = 2.5, kind = "player", model = 1, px = 10, py = 0, pz = 0 })
	tl:add("p", { t = 3.0, kind = "player", model = 1, px = 12, py = 0, pz = 0 })
	tl:cut(2.6)
	assert_near(tl:newest_t("p") :: number, 2.5, 1e-6, "2nd cut works cleanly")
	assert_near(tl:at("p", 2.5).px, 10.0, 1e-5, "new branch sample preserved")
end

local function test_trim_evict_farthest_and_veh_id_prune()
	local tl = TimelineMod.new({ horizon_s = 10.0, max_tracks = 3 })
	tl:add("p", { t = 20.0, kind = "player", model = 1, px = 0, py = 0, pz = 0, vehicle = "old_car_h" })
	tl:add("expired", { t = 5.0, kind = "veh", model = 2, px = 1, py = 0, pz = 0 })
	tl:add("far", { t = 19.0, kind = "veh", model = 3, px = 150, py = 0, pz = 0 })
	tl:add("mid", { t = 19.0, kind = "veh", model = 4, px = 50, py = 0, pz = 0 })
	tl:add("pinned_far", { t = 19.0, kind = "veh", model = 5, px = 500, py = 0, pz = 0 })

	tl:push_moment({ t = 8.0, stars = 1 })
	tl:push_moment({ t = 9.5, stars = 2 })
	tl:push_loadout({ t = 8.0, weapon = 1 })
	tl:push_loadout({ t = 9.5, weapon = 2 })
	tl:push_shot({ t = 8.0, px = 1, py = 0, pz = 0, fov = 50 })
	tl:push_shot({ t = 9.5, px = 2, py = 0, pz = 0, fov = 50 })

	local evicted = tl:trim(20.0, { p = true, pinned_far = true }, 0, 0, 0)
	assert_eq(evicted, 2, "dropped expired + farthest non-pinned")
	assert_false(tl:has("expired"), "expired track dropped")
	assert_false(tl:has("far"), "non-pinned farthest track evicted")
	assert_true(tl:has("pinned_far"), "pinned far track preserved")
	assert_true(tl:has("p"), "pinned player preserved")
	assert_true(tl:has("mid"), "closer track preserved")
	assert_eq(tl:moment_at(8.0).stars, 2, "expired moment trimmed")
	assert_eq(tl:loadout_at(8.0).weapon, 2, "expired loadout trimmed")
	assert_near(tl:shot_at(8.0).px, 2.0, 1e-5, "expired shot trimmed")

	-- Direct evict_farthest respects pinned keys
	local ev2 = tl:evict_farthest(1, { p = true, pinned_far = true }, 0, 0, 0)
	assert_eq(ev2, 1, "evict_farthest evicted 1 non-pinned")
	assert_false(tl:has("mid"), "mid evicted by evict_farthest")
	assert_true(tl:has("pinned_far"), "pinned_far protected from evict_farthest")

	-- veh_id pruning releases unreferenced vehicle handles
	assert_eq(tl.veh_id_count, 1, "1 interned vehicle handle before expiry")
	tl:trim(40.0)
	assert_eq(tl.veh_id_count, 0, "interned vehicle handles pruned to 0 when empty")
end

local function test_15s_stress_memory_budget()
	pcall(collectgarbage, "collect")
	local tl = TimelineMod.new({ horizon_s = 15.0, max_tracks = 96 })
	local sample = {
		t = 0.0, kind = "player", model = 100,
		px = 0.0, py = 0.0, pz = 10.0,
		rx = 0.0, ry = 0.0, rz = 0.0,
		is_veh = false, dead = false, health = 200.0,
		engine = 0.9, body = 0.85, tank = 1.0, dirt = 2.0,
		tyres = 0, doors = 0, windows = 0, broken_parts = 0, loosen_parts = 1.0,
		switches = { engine = true, siren = false, alarm = false, lights = true, handbrake = false, lock = 0 },
		door_angles = { [0] = 0.0, [1] = 0.0, [2] = 0.0, [3] = 0.0, [4] = 0.0, [5] = 0.0 },
	}
	local shot = { t = 0.0, px = 0.0, py = -5.0, pz = 12.0, rx = 0.0, ry = 0.0, rz = 0.0, fov = 50.0 }
	local mom = { t = 0.0, h = 12, m = 30, s = 0, day = 1, month = 1, year = 2027, stars = 1, score = 50 }
	local lo = { t = 0.0, weapon = 0x1B06D571, clip = 12, ammo = { [0x743D4F54] = 120, [0x9206D463] = 60 } }

	-- 15 s player at 25 Hz (375 samples -> capped at 320) + 96 NPC/veh/obj tracks at 10 Hz (150 samples each)
	local kinds = table.create(96)
	for k = 1, 96 do
		kinds[k] = if k <= 32 then "veh" elseif k <= 64 then "ped" else "obj"
	end
	for tick = 0, 374 do
		local t = tick * 0.04
		sample.t = t
		sample.kind = "player"
		sample.is_veh = false
		sample.px = t * 5.0
		tl:add("player", sample)
		shot.t = t
		shot.px = sample.px
		tl:push_shot(shot)
		if tick % 5 == 0 then
			lo.t = t
			tl:push_loadout(lo)
		end
		if tick % 6 == 0 then
			mom.t = t
			tl:push_moment(mom)
		end
		-- 10 Hz world tracks: every 2.5 ticks -> push on ticks hitting 0.1s cadence (150 samples total)
		if tick % 5 == 0 or tick % 5 == 2 then
			for k = 1, 96 do
				local kd = kinds[k]
				sample.kind = kd
				sample.is_veh = (kd == "veh")
				sample.model = 1000 + k
				sample.px = k * 2.0 + t
				tl:add(k, sample)
			end
		end
	end

	pcall(collectgarbage, "collect")
	local buf_bytes = tl:memory_bytes()
	local ok_gc, vm_kb = pcall(collectgarbage, "count")
	local ps, wt, tot = tl:counts()
	assert_eq(ps, 320, "stress player capped at 320")
	assert_eq(wt, 96, "stress 96 world tracks")
	assert_true(tot > 10000, "stress recorded > 10k samples")
	assert_true(buf_bytes < 2 * 1024 * 1024, string.format("buffer bytes < 2 MiB (got %d B)", buf_bytes))
	if ok_gc and type(vm_kb) == "number" then
		assert_true(vm_kb < 3072, string.format("VM heap < 3072 KB (got %.1f KB)", vm_kb))
	end
	print(string.format("stress_15s: ps=%d wt=%d total=%d buf=%.1f KiB vm=%.1f KiB", ps, wt, tot, buf_bytes / 1024.0, (ok_gc and type(vm_kb) == "number") and vm_kb or -1))
end

local function test_release_and_lazy_realloc()
	local tl = TimelineMod.new({ horizon_s = 15.0, max_tracks = 16 })
	tl:add("p", { t = 1.0, kind = "player", model = 1, px = 1, py = 2, pz = 3, vehicle = "veh_a" })
	tl:add("v", { t = 1.0, kind = "veh", model = 2, px = 4, py = 5, pz = 6 })
	tl:push_moment({ t = 1.0, h = 12, m = 0, s = 0, day = 1, month = 1, year = 2027, stars = 1, score = 10 })
	tl:push_loadout({ t = 1.0, weapon = 0x1B06D571, clip = 12, ammo = { [0x743D4F54] = 50 } })
	tl:push_shot({ t = 1.0, px = 1, py = 2, pz = 4, rx = 0, ry = 0, rz = 0, fov = 50 })
	assert_true(tl:memory_bytes() > 0, "populated timeline holds bytes")

	tl:release()
	local ps, wt, tot = tl:counts()
	assert_eq(ps, 0, "release zeroes player samples")
	assert_eq(wt, 0, "release zeroes world tracks")
	assert_eq(tot, 0, "release zeroes total samples")
	assert_eq(tl:memory_bytes(), 0, "release zeroes memory_bytes")
	assert_eq(tl:oldest_t(), nil, "release clears oldest_t")
	assert_eq(tl:newest_t(), nil, "release clears newest_t")
	assert_eq(tl:buffer_span_s(), 0.0, "release zeroes buffer_span_s")
	assert_eq(tl:at("p", 1.0), nil, "release clears track lookup")
	assert_eq(tl:moment_at(1.0), nil, "release clears moments")
	assert_eq(tl:loadout_at(1.0), nil, "release clears loadout")
	assert_eq(tl:shot_at(1.0), nil, "release clears shots")
	assert_eq(tl.veh_id_count, 0, "release clears veh_id map")
	assert_eq(tl.ammo_count, 0, "release clears ammo map")

	-- Safe idempotent calls while released
	assert_eq(tl:trim(10.0), 0, "trim safe on released ringbuf")
	assert_eq(tl:cut(5.0), 0, "cut safe on released ringbuf")
	tl:release()
	assert_eq(tl:memory_bytes(), 0, "repeated release stays 0 bytes")

	-- Lazy re-allocation on subsequent pushes
	tl:add("p", { t = 2.0, kind = "player", model = 1, px = 9, py = 8, pz = 7 })
	tl:push_moment({ t = 2.0, stars = 3 })
	tl:push_loadout({ t = 2.0, weapon = 0xBFEFFF6D, clip = 30, ammo = { [0x743D4F54] = 90 } })
	tl:push_shot({ t = 2.0, px = 9, py = 8, pz = 10, rx = 0, ry = 0, rz = 0, fov = 55 })
	assert_true(tl:memory_bytes() > 0, "subsequent pushes lazily re-allocate")
	assert_near(tl:at("p", 2.0).px, 9.0, 1e-5, "re-allocated track reads back")
	assert_eq(tl:moment_at(2.0).stars, 3, "re-allocated moment reads back")
	assert_eq(tl:loadout_at(2.0).weapon, 0xBFEFFF6D, "re-allocated loadout reads back")
	assert_near(tl:shot_at(2.0).fov, 55.0, 1e-5, "re-allocated shot reads back")
end

test_constants_and_sample_interval()
test_packed_roundtrip_and_ring_wrap_grow()
test_horizon_bracket_and_caps()
test_unified_horizon_and_handle_reuse_and_rename()
test_at_edges_since_kgone_and_drove_off_vs_ped_gap()
test_moved_math_quat_parity_and_blend_state()
test_repair_for_and_harder_wholer_and_at_rest()
test_aux_histories_shot_cut_and_multi_rewind_cut()
test_trim_evict_farthest_and_veh_id_prune()
test_15s_stress_memory_budget()
test_release_and_lazy_realloc()

print(string.format("test_ringbuf PASS (%d assertions passed, %d failed)", passed, failed))
