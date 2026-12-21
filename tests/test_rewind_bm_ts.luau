--!nonstrict
-- tests/test_rewind_bm_ts.luau — Offline unit tests for ringbuf, rewind, timestop, and bookmark.
-- Covers defects #3, #8, #9, #10, #11, #13 (ERROR.md #6), #15, #18, #19, #20, #21, #22, #25, #30.
-- Run with: .\tools\bin\luau.exe tests\test_rewind_bm_ts.luau

local Math3d = require("../src/lib/rewindvi_math3d")
local Clock = require("../src/lib/rewindvi_clock")
local Natives = require("../src/lib/rewindvi_natives")
local RingBuf = require("../src/lib/rewindvi_ringbuf")
local Rewind = require("../src/lib/rewindvi_rewind")
local TimeStop = require("../src/lib/rewindvi_timestop")
local Bookmark = require("../src/lib/rewindvi_bookmark")

local passed = 0
local failed = 0

local function assert_eq(got: any, exp: any, msg: string)
	if got ~= exp then
		failed += 1
		error(string.format("FAIL: %s (got=%s, expected=%s)", msg, tostring(got), tostring(exp)), 2)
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

local function assert_near(got: number, exp: number, eps: number, msg: string)
	if math.abs(got - exp) > eps then
		failed += 1
		error(string.format("FAIL: %s (got=%.6f, expected=%.6f)", msg, got, exp), 2)
	end
	passed += 1
end

local function make_handle(id: number): string
	return string.format("E_%014d", id)
end

local H = Natives.H

local MOD_FNS = { Clock.now_seconds, Natives.valid_entity, Rewind.new, TimeStop.new, Bookmark.new }

local function with_world(fn: (w: any) -> ())
	local saved_envs = {}
	for i = 1, #MOD_FNS do
		local e = getfenv(MOD_FNS[i])
		saved_envs[i] = { env = e, vise = e.vise }
	end
	local saved_cal = {}
	for k, v in Natives.cal do
		saved_cal[k] = v
	end

	local w = {
		ents = {},
		calls = {},
		storage = {},
		storage_set_mode = "ok", -- "ok" | "false" | "error"
		clock_hms_ok = true,
		clock_dmy_ok = true,
		clock_h = 12, clock_m = 30, clock_s = 15,
		clock_day = 5, clock_mon = 6, clock_yr = 2026,
		any_tyre_burst = false, -- boolean | "error"
		tyre_burst = {},
		sphere_vehicles = {},
		ground_local_ok = true,
		ground_local_z = 10.0,
		ground_high_ok = false,
		ground_high_z = 0.0,
		col_loaded = false,
		load_scene_ok = true,
		fail_set_coords = false,
		time_scale = 1.0,
		clock_paused = false,
		clock_set_count = 0,
		load_scene_stop_count = 0,
		now_ms = 5000.0,
		logs = {},
	}

	function w.add_ent(id: number, model_u32: number, is_veh: boolean, x: number, y: number, z: number)
		local h = make_handle(id)
		w.ents[h] = {
			exists = true,
			model = model_u32,
			is_veh = is_veh,
			x = x, y = y, z = z,
			rx = 0.0, ry = 0.0, rz = 0.0,
			heading = 0.0,
			vx = 0.0, vy = 0.0, vz = 0.0,
			wx = 0.0, wy = 0.0, wz = 0.0,
			frozen = false,
			col_enabled = true,
			grav_enabled = true,
			interior = 0,
			hp = 100,
			body_hp = 1000.0,
			eng_hp = 1000.0,
			dead = false,
			mut_calls = 0,
		}
		return h
	end

	function w.reset_calls()
		table.clear(w.calls)
		w.clock_set_count = 0
		w.load_scene_stop_count = 0
	end

	function w.count(hash: string, ent: any?): number
		local n = 0
		for i = 1, #w.calls do
			local c = w.calls[i]
			if c.hash == hash and (ent == nil or c.args[1] == ent) then
				n += 1
			end
		end
		return n
	end

	function w.last_call(hash: string, ent: any?): any
		for i = #w.calls, 1, -1 do
			local c = w.calls[i]
			if c.hash == hash and (ent == nil or c.args[1] == ent) then
				return c
			end
		end
		return nil
	end

	local mock_vise = {
		perf = {
			now_ms = function() return w.now_ms end,
		},
		log = function(msg: string)
			table.insert(w.logs, tostring(msg))
		end,
		storage = {
			get = function(k: string)
				return w.storage[k]
			end,
			set = function(k: string, v: any)
				if w.storage_set_mode == "error" then
					error("storage quota exceeded")
				elseif w.storage_set_mode == "false" then
					return false
				end
				w.storage[k] = v
				return true
			end,
			remove = function(k: string)
				w.storage[k] = nil
				return true
			end,
		},
		native = {
			handle_valid = function(h: any): boolean
				return type(h) == "string" and #h == 16 and w.ents[h] ~= nil
			end,
			call = function(hash: string, sig: string, ...: any): any
				local args = { ... }
				table.insert(w.calls, { hash = hash, sig = sig, args = args })
				local e = w.ents[args[1]]
				if hash == H.DOES_ENTITY_EXIST then
					return e ~= nil and e.exists == true
				elseif hash == H.GET_ENTITY_MODEL then
					return e and e.model or 0
				elseif hash == H.IS_ENTITY_DEAD then
					return e == nil or e.dead == true
				elseif hash == H.IS_PED_RAGDOLL then
					return false
				elseif hash == H.GET_ENTITY_COORDS then
					if e then return e.x, e.y, e.z end
					return 0, 0, 0
				elseif hash == H.SET_ENTITY_COORDS_NO_OFFSET then
					if w.fail_set_coords then error("set coords failed") end
					if e then e.x, e.y, e.z = args[2], args[3], args[4] end
					return nil
				elseif hash == H.GET_ENTITY_QUATERNION then
					-- Write identity quaternion into sbufs
					buffer.writef32(args[2], 0, 0.0)
					buffer.writef32(args[3], 0, 0.0)
					buffer.writef32(args[4], 0, 0.0)
					buffer.writef32(args[5], 0, 1.0)
					return nil
				elseif hash == H.GET_ENTITY_ROTATION then
					if e then return e.rx, e.ry, e.rz end
					return 0, 0, 0
				elseif hash == H.SET_ENTITY_ROTATION then
					if e then e.rx, e.ry, e.rz = args[2], args[3], args[4] end
					return nil
				elseif hash == H.GET_ENTITY_HEADING then
					return e and e.heading or 0.0
				elseif hash == H.SET_ENTITY_HEADING then
					if e then e.heading = args[2] end
					return nil
				elseif hash == H.GET_ENTITY_SPEED_VECTOR then
					if e then return e.vx, e.vy, e.vz end
					return 0, 0, 0
				elseif hash == H.GET_ENTITY_ROTATION_VELOCITY then
					if e then return e.wx, e.wy, e.wz end
					return 0, 0, 0
				elseif hash == H.GET_ENTITY_FORWARD_VECTOR then
					return 0.0, 1.0, 0.0
				elseif hash == H.SET_ENTITY_VELOCITY then
					if e then e.vx, e.vy, e.vz = args[2], args[3], args[4] end
					return nil
				elseif hash == H.SET_ENTITY_ANGULAR_VELOCITY then
					if e then e.wx, e.wy, e.wz = args[2], args[3], args[4] end
					return nil
				elseif hash == H.SET_VEHICLE_FORWARD_SPEED then
					if e and args[2] == 0.0 then e.vx, e.vy, e.vz = 0.0, 0.0, 0.0 end
					return nil
				elseif hash == H.FREEZE_ENTITY_POSITION then
					if e then e.frozen = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == H.SET_ENTITY_COMPLETELY_DISABLE_COLLISION then
					if e then e.col_enabled = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == H.SET_VEHICLE_GRAVITY then
					if e then e.grav_enabled = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == H.GET_ENTITY_HEALTH then
					return e and e.hp or 0
				elseif hash == H.SET_ENTITY_HEALTH then
					if e then e.hp = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_BODY_HEALTH then
					return e and e.body_hp or 1000.0
				elseif hash == H.SET_VEHICLE_BODY_HEALTH then
					if e then e.body_hp = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_ENGINE_HEALTH then
					return e and e.eng_hp or 1000.0
				elseif hash == H.SET_VEHICLE_ENGINE_HEALTH then
					if e then e.eng_hp = args[2] end
					return nil
				elseif hash == H.IS_VEHICLE_ANY_TYRE_BURST then
					if w.any_tyre_burst == "error" then error("tyre any error") end
					return w.any_tyre_burst
				elseif hash == H.IS_VEHICLE_TYRE_BURST then
					local m = w.tyre_burst[args[1]]
					return m ~= nil and m[args[2]] == true
				elseif hash == H.GET_CLOSEST_VEHICLE then
					return w.sphere_vehicles[1]
				elseif hash == H.GET_RANDOM_VEHICLE_IN_SPHERE then
					return w.sphere_vehicles[2]
				elseif hash == H.GET_INTERIOR_FROM_ENTITY then
					return e and e.interior or 0
				elseif hash == H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD then
					local pz = args[3]
					if pz > 20.0 then
						if w.ground_high_ok then
							buffer.writef32(args[4], 0, w.ground_high_z)
							return true
						end
						return false
					end
					if w.ground_local_ok then
						buffer.writef32(args[4], 0, w.ground_local_z)
						return true
					end
					return false
				elseif hash == H.GET_CLOCK_HOURS then
					if not w.clock_hms_ok then error("hms fail") end
					return w.clock_h
				elseif hash == H.GET_CLOCK_MINUTES then
					if not w.clock_hms_ok then error("hms fail") end
					return w.clock_m
				elseif hash == H.GET_CLOCK_SECONDS then
					if not w.clock_hms_ok then error("hms fail") end
					return w.clock_s
				elseif hash == H.GET_CLOCK_DAY_OF_MONTH then
					if not w.clock_dmy_ok then error("dmy fail") end
					return w.clock_day
				elseif hash == H.GET_CLOCK_MONTH then
					if not w.clock_dmy_ok then error("dmy fail") end
					return w.clock_mon
				elseif hash == H.GET_CLOCK_YEAR then
					if not w.clock_dmy_ok then error("dmy fail") end
					return w.clock_yr
				elseif hash == H.SET_CLOCK_DATE or hash == H.SET_CLOCK_TIME then
					w.clock_set_count += 1
					return nil
				elseif hash == H.PAUSE_CLOCK then
					w.clock_paused = args[1]
					return nil
				elseif hash == H.SET_TIME_SCALE then
					w.time_scale = args[1]
					return nil
				elseif hash == H.HAS_COLLISION_LOADED_AROUND_ENTITY then
					return w.col_loaded
				elseif hash == H.NEW_LOAD_SCENE_START_SPHERE then
					return w.load_scene_ok
				elseif hash == H.NEW_LOAD_SCENE_STOP then
					w.load_scene_stop_count += 1
					return nil
				elseif hash == H.GET_GAMEPLAY_CAM_RELATIVE_HEADING or hash == H.GET_GAMEPLAY_CAM_RELATIVE_PITCH then
					return 0.0
				end
				return nil
			end,
		},
	}

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = mock_vise
	end
	Natives.cal.s_stop = 0.0
	Natives.cal.clock_unit = "ms"
	Natives.cal.quat_order = "xyzw"
	Natives.cal.rot_is_deg = true
	Natives.cal.heading_is_deg = true
	Natives.cal.rotvel_is_angular = true
	Natives.cal.col_disable_arg = false
	Natives.cal.vel_set_mode = "entity_vel"
	Natives.cal.use_world_stream = true

	local ok, err = pcall(fn, w)

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = saved_envs[i].vise
	end
	for k, v in saved_cal do
		Natives.cal[k] = v
	end
	if not ok then
		error(err, 0)
	end
end

-- 1. Defect #8: world_max_entities < 16 & == 0
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local cfg = { world_stream_enabled = true, world_max_entities = 2, world_scan_radius = 80.0 }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg })

	local c1 = w.add_ent(1, 0x101, true, 0, 0, 0)
	local c2 = w.add_ent(2, 0x102, true, 5, 0, 0)
	local c3 = w.add_ent(3, 0x103, true, 10, 0, 0)

	local s1 = rb:world_acquire(c1, 0x101, 10, 2)
	local s2 = rb:world_acquire(c2, 0x102, 20, 2)
	local s3 = rb:world_acquire(c3, 0x103, 30, 2)
	assert_true(s1 >= 1 and s1 <= 2, "slot 1 within max_slots=2")
	assert_true(s2 >= 1 and s2 <= 2, "slot 2 within max_slots=2")
	assert_eq(s3, s1, "3rd acquire evicts LRU slot inside 1..2 (never spills to 3)")
	assert_eq(rb.world_slots[3].active, false, "slot 3 remains unused")

	-- Re-acquire c1, then shrink cfg.world_max_entities to 0 mid-rewind
	rb:clear_all()
	rb:world_acquire(c1, 0x101, 10, 2)
	rb:world_acquire(c2, 0x102, 20, 2)
	local ped = w.add_ent(99, 0x999, false, 0, 0, 0)
	rw:record_tick(100, 0.033, 1, ped, ped, false, false, false)
	rw:record_tick(133, 0.033, 1, ped, ped, false, false, false)
	rw:enter(133, 1, ped, false)
	rw:tick(0.033, 1.0, 1000)
	assert_eq(w.ents[c1].col_enabled, false, "c1 mutated during rewind")

	cfg.world_max_entities = 0
	rw:tick(0.033, 1.0, 1000)
	assert_eq(w.ents[c1].col_enabled, true, "setting world_max_entities=0 restores c1 collision mid-rewind")
	assert_eq(w.ents[c1].grav_enabled, true, "setting world_max_entities=0 restores c1 gravity mid-rewind")
	assert_eq(rw.active_mutated[2].active, false, "mutated slot 1 cleared")

	rw:exit(false)
	-- Zero world discovery when world_max_entities == 0
	w.reset_calls()
	w.sphere_vehicles[1] = c3
	rw:record_tick(200, 0.033, 1, ped, ped, false, false, false)
	assert_eq(w.count(H.GET_CLOSEST_VEHICLE), 0, "no sphere scan when world_max_entities == 0")
end)

-- 2. Defect #9: self_mover model mismatch abort + orphaned world car restored mid-rewind
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local cfg = { world_stream_enabled = true, world_max_entities = 16, preserve_velocity = true }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg })

	local player_car = w.add_ent(1, 0xAAA, true, 0, 0, 0)
	local w1 = w.add_ent(2, 0xB01, true, 10, 0, 0)
	local w2 = w.add_ent(3, 0xB02, true, 20, 0, 0)
	rb:world_acquire(w1, 0xB01, 100, 16)
	rb:world_acquire(w2, 0xB02, 100, 16)
	rw:record_tick(100, 0.033, 1, nil, player_car, true, false, false)
	rw:record_tick(133, 0.033, 1, nil, player_car, true, false, false)

	-- Enter rewind and tick once so both w1 and w2 are mutated
	assert_eq(rw:enter(133, 1, player_car, true), true, "rewind enter ok")
	assert_eq(rw:tick(0.016, 1.0, 1000), true, "rewind tick 1 ok")
	assert_eq(w.ents[w1].col_enabled, false, "w1 mutated")
	assert_eq(w.ents[w2].col_enabled, false, "w2 mutated")

	-- Orphan w2 by changing its model -> next tick must restore w2 mutated slot while keeping w1
	w.ents[w2].model = 0xDEAD
	assert_eq(rw:tick(0.010, 1.0, 1000), true, "rewind tick 2 survives orphaned world car")
	assert_eq(rw.active_mutated[3].active, false, "orphaned w2 active_mutated cleared")
	assert_eq(w.ents[w1].col_enabled, false, "valid w1 remains mutated")

	-- Also test orphan via missing k0 (w1 absent in older world snapshot)
	rb:world_release(1)
	rw:tick(0.005, 1.0, 1000)
	assert_eq(rw.active_mutated[2].active, false, "released w1 slot cleared")
	assert_eq(w.ents[w1].col_enabled, true, "released w1 collision restored")
	assert_eq(w.ents[w1].grav_enabled, true, "released w1 gravity restored")

	-- Self mover model mismatch aborts tick returning false without moving entity
	w.ents[player_car].x = 999.0
	w.ents[player_car].model = 0xCCCC
	assert_eq(rw:tick(0.010, 1.0, 1000), false, "self_mover model mismatch returns false")
	assert_near(w.ents[player_car].x, 999.0, 1e-6, "mismatched self_mover was NOT teleported")
	rw:force_cleanup()
end)

-- 3. Defect #13 (ERROR.md #6) & #3: preserve_velocity=false zeroes player ONLY, World keeps ev;
--    exit(true, ts, false) calls refreeze_world and passes zeroed anchor copy without mutating out_state
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local cfg = { world_stream_enabled = true, world_max_entities = 16, preserve_velocity = false, time_stop_freeze_world = true }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg })
	local ts = TimeStop.new({ natives = Natives, math3d = Math3d, ringbuf = rb, cfg = cfg })

	local pcar = w.add_ent(1, 0x111, true, 0, 0, 0)
	local wcar = w.add_ent(2, 0x222, true, 20, 0, 0)
	local pcar_e = w.ents[pcar]; pcar_e.vx = 18.0; pcar_e.vy = 2.0
	local wcar_e = w.ents[wcar]; wcar_e.vx = 12.0; wcar_e.vy = -3.0
	rb:world_acquire(wcar, 0x222, 100, 16)
	rw:record_tick(100, 0.033, 1, nil, pcar, true, false, false)
	w.ents[pcar].x = 0.6; w.ents[wcar].x = 20.4
	rw:record_tick(133, 0.033, 1, nil, pcar, true, false, false)
	w.ents[pcar].x = 1.2; w.ents[wcar].x = 20.8
	rw:record_tick(166, 0.033, 1, nil, pcar, true, false, false)

	rw:enter(166, 1, pcar, true)
	rw:tick(0.033, 1.0, 1000) -- cursor = 133 (not oldest so world ev is valid)
	w.reset_calls()
	local ok, out_st = rw:exit(false, nil, false)
	assert_eq(ok, true, "exit(false, nil, false) ok")
	assert_near(w.ents[pcar].vx, 0.0, 1e-6, "player vx zeroed when preserve_velocity=false")
	assert_near(w.ents[pcar].vy, 0.0, 1e-6, "player vy zeroed when preserve_velocity=false")
	assert_near(w.ents[wcar].vx, 12.0, 0.25, "world car vx preserved even when preserve_velocity=false")
	assert_near(w.ents[wcar].vy, -3.0, 0.25, "world car vy preserved even when preserve_velocity=false")
	assert_true(out_st.vx > 10.0, "out_state retains raw rewound vx")

	-- Now test exit(true, ts, false) with active TimeStop (s_stop > 0)
	Natives.cal.s_stop = 0.02
	rb:clear_all()
	rb:world_acquire(wcar, 0x222, 200, 16)
	w.ents[pcar].vx = 15.0; w.ents[wcar].vx = 10.0
	rw:record_tick(200, 0.033, 1, nil, pcar, true, false, false)
	rw:record_tick(233, 0.033, 1, nil, pcar, true, false, false)
	assert_eq(ts:enter(nil, pcar, true), true, "ts enter with s_stop=0.02")
	assert_eq(ts.world_frozen_count, 1, "ts froze 1 world car")

	rw:enter(233, 1, pcar, true)
	rw:tick(0.016, 1.0, 1000)
	w.reset_calls()
	local ok_f, out_f = rw:exit(true, ts, false)
	assert_eq(ok_f, true, "exit(true, ts, false) ok")
	assert_eq(w.ents[wcar].frozen, true, "refreeze_world re-froze tracked world car")
	assert_near(ts:get_anchor().vx, 0.0, 1e-6, "ts anchor vx zeroed when preserve_velocity=false")
	assert_true(out_f.vx > 10.0, "rw out_state NOT mutated by zeroed anchor copy")
	ts:exit(false)
end)

-- 4. Defect #15: IS_VEHICLE_ANY_TYRE_BURST short-circuit + fallback + sphere scan throttling
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { world_stream_enabled = true, world_max_entities = 16 } })
	local car = w.add_ent(1, 0x101, true, 0, 0, 0)

	-- any_tyre_burst == false -> 0 per-wheel calls
	w.any_tyre_burst = false
	rw:record_tick(100, 0.033, 1, nil, car, true, false, false)
	assert_eq(w.count(H.IS_VEHICLE_ANY_TYRE_BURST), 1, "any_tyre_burst queried")
	assert_eq(w.count(H.IS_VEHICLE_TYRE_BURST), 0, "short-circuit skips all per-wheel queries")

	-- any_tyre_burst == true -> runs 8 per-wheel queries and records tyre_mask
	w.reset_calls()
	w.any_tyre_burst = true
	w.tyre_burst[car] = { [1] = true, [4] = true }
	rw:record_tick(133, 0.033, 1, nil, car, true, false, false)
	assert_eq(w.count(H.IS_VEHICLE_TYRE_BURST), 8, "per-wheel queries run when any_tyre_burst==true")
	local sp = {}
	assert_eq(rb:find_sparse_at_or_before(0, 0, 1, 133, sp), true, "sparse tyre row pushed")
	assert_eq(sp.tyre_mask, bit32.bor(bit32.lshift(1, 1), bit32.lshift(1, 4)), "tyre_mask bits 1 & 4 set")

	-- any_tyre_burst error -> gracefully falls back to per-wheel queries
	w.reset_calls()
	w.any_tyre_burst = "error"
	rw:record_tick(166, 0.033, 1, nil, car, true, false, false)
	assert_eq(w.count(H.IS_VEHICLE_TYRE_BURST), 8, "fallback runs per-wheel when any_tyre_burst errors")

	-- Sphere scan throttling: 17 ticks total -> ticks 1, 9, 17 scan (3 scans)
	w.reset_calls()
	w.any_tyre_burst = false
	for i = 1, 14 do
		rw:record_tick(166 + i * 33, 0.033, 1, nil, car, true, false, false)
	end
	-- Total ticks recorded so far = 3 + 14 = 17 => scans ran on tick 1, 9, 17 (2 inside this 14-tick loop)
	assert_eq(w.count(H.GET_CLOSEST_VEHICLE), 2, "sphere scans throttled to every 8 ticks (ticks 9 & 17)")
end)

-- 5. Defect #18: clock_valid = false skips bogus clock push & clock writes
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local cfg = { world_stream_enabled = false }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg })
	local ts = TimeStop.new({ natives = Natives, math3d = Math3d, ringbuf = rb, cfg = cfg })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)

	w.clock_hms_ok = false
	rw:record_tick(100, 0.033, 1, ped, ped, false, false, false)
	rw:record_tick(133, 0.033, 1, ped, ped, false, false, false)
	local clk_sp = {}
	assert_eq(rb:find_sparse_clock_at_or_before(1, 133, clk_sp), false, "no bogus EV_CLOCK pushed on failed clock read")

	assert_eq(ts:enter(ped, ped, false), true, "ts enters with failed clock")
	assert_eq(ts.anchor.clock_valid, false, "ts anchor.clock_valid == false")
	w.reset_calls()
	ts:exit(true)
	assert_eq(w.clock_set_count, 0, "ts:exit does NOT write bogus clock date/time")

	-- update_anchor respects clock_valid=false and backward-compat nil w/ all 6 fields
	ts:enter(ped, ped, false)
	ts:update_anchor({ px = 1, py = 2, pz = 3, clock_valid = false, clock_h = 1, clock_m = 2, clock_s = 3, clock_day = 1, clock_mon = 1, clock_yr = 2026 })
	assert_eq(ts.anchor.clock_valid, false, "update_anchor honors clock_valid=false")
	ts:update_anchor({ px = 1, py = 2, pz = 3, clock_h = 10, clock_m = 20, clock_s = 30, clock_day = 2, clock_mon = 3, clock_yr = 2026 })
	assert_eq(ts.anchor.clock_valid, true, "update_anchor accepts legacy nil clock_valid with 6 finite fields")
	ts:exit(false)
end)

-- 6. Defect #19: rw:force_cleanup doesn't touch unmutated world cars
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { world_stream_enabled = true, world_max_entities = 16 } })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local untouched = w.add_ent(2, 0x202, true, 50, 0, 0)
	rb:world_acquire(untouched, 0x202, 100, 16)
	rw:record_tick(100, 0.033, 1, ped, ped, false, false, false)
	rw:record_tick(133, 0.033, 1, ped, ped, false, false, false)
	rw:enter(133, 1, ped, false) -- ped mutated, untouched car NOT mutated yet (tick not run)
	w.ents[untouched].mut_calls = 0
	rw:force_cleanup()
	assert_eq(w.ents[untouched].mut_calls, 0, "force_cleanup does NOT touch unmutated world car")
	assert_eq(w.ents[ped].col_enabled, true, "force_cleanup restores mutated ped collision")
	assert_eq(w.ents[ped].frozen, false, "force_cleanup unfreezes mutated ped")
end)

-- 7. Defect #20: on-foot ped frozen during rewind; vehicle left unfrozen
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { world_stream_enabled = false } })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local car = w.add_ent(2, 0x202, true, 5, 0, 0)
	rw:record_tick(100, 0.033, 1, ped, ped, false, false, false)
	rw:record_tick(133, 0.033, 1, ped, ped, false, false, false)
	rw:enter(133, 1, ped, false)
	assert_eq(w.ents[ped].frozen, true, "on-foot ped frozen during rewind")
	rw:exit(false)

	rw:record_tick(200, 0.033, 2, nil, car, true, false, false)
	rw:record_tick(233, 0.033, 2, nil, car, true, false, false)
	rw:enter(233, 2, car, true)
	assert_eq(w.ents[car].frozen, false, "vehicle NOT frozen during rewind")
	rw:exit(false)
end)

-- 8. Defect #25: segment-boundary sparse lookup at u >= 0.5
with_world(function(w)
	local clock = Clock.new({ unit = "ms", now_s = 0.0 })
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { world_stream_enabled = false } })
	local car = w.add_ent(1, 0x101, true, 0, 0, 0)

	w.ents[car].hp = 420
	rw:record_tick(100, 0.033, 1, nil, car, true, false, false)
	w.ents[car].hp = 999
	rw:record_tick(200, 0.033, 2, nil, car, true, true, true)

	assert_eq(rb:bracket_segment(1, 2, 170, 200), 1, "bracket_segment returns seg0 when t_cursor < t1")
	assert_eq(rb:bracket_segment(1, 2, 200, 200), 2, "bracket_segment returns seg1 when t_cursor >= t1")

	rw:enter(200, 2, car, true)
	rw:tick(0.030, 1.0, 1000) -- cursor = 170 (u = 0.7 >= 0.5 across seg 1 -> seg 2)
	assert_eq(w.ents[car].hp, 420, "sparse lookup across segment boundary at u=0.7 applied seg1 hp=420")
	rw:exit(false)
end)

-- 9. Bookmark defects #10, #11, #21, #22, #30
with_world(function(w)
	local cfg = { bookmark_slot = 0, preserve_velocity = true, bookmark_distant_m = 120.0, bookmark_timeout_s = 5.0 }
	local bm = Bookmark.new(Natives, Math3d, cfg)
	local car = w.add_ent(1, 0x555, true, 0, 0, 10.0)
	w.ents[car].vx = 14.0; w.ents[car].interior = 0

	-- Defect #22: storage write failure keeps in-memory slot + appends warning + returns ok_persisted=false
	w.storage_set_mode = "false"
	local ok_mem, msg, ok_pers = bm:save(0, nil, car, true)
	assert_eq(ok_mem, true, "save keeps slot in memory when storage returns false")
	assert_eq(ok_pers, false, "save reports ok_persisted=false")
	assert_true(string.find(msg, "not persisted", 1, true) ~= nil, "save appends not persisted warning")
	assert_eq(bm:has_slot(0), true, "slot 0 usable in memory")

	-- can_start_restore checks
	local can_ok, can_err = bm:can_start_restore(0)
	assert_eq(can_ok, true, "can_start_restore valid slot true")
	assert_eq(can_err, nil, "can_start_restore err nil")
	can_ok, can_err = bm:can_start_restore(3)
	assert_eq(can_ok, false, "can_start_restore empty slot false")
	assert_eq(can_err, "empty_slot", "empty_slot err")
	can_ok, can_err = bm:can_start_restore(99)
	assert_eq(can_ok, false, "can_start_restore invalid slot false")
	assert_eq(can_err, "invalid_slot", "invalid_slot err")
	bm._slots["4"] = { x = 0 / 0, y = 0, z = 0 }
	can_ok, can_err = bm:can_start_restore(4)
	assert_eq(can_ok, false, "can_start_restore corrupt coords false")
	assert_eq(can_err, "corrupt_coords", "corrupt_coords err")

	-- Defect #10: rec.interior vs origin interior
	w.ground_local_ok = false
	w.ground_high_ok = true
	w.ground_high_z = 25.0
	bm._slots["0"].interior = 5 -- indoor bookmark, even though car origin interior == 0
	w.ents[car].interior = 0
	w.reset_calls()
	local res, _ = bm:start_restore(0, nil, car, true, 1.0, cfg)
	assert_eq(res, "instant", "indoor instant restore ok")
	assert_eq(w.count(H.GET_INTERIOR_FROM_ENTITY), 0, "uses rec.interior instead of origin GET_INTERIOR_FROM_ENTITY")
	assert_near(w.ents[car].z, 10.0, 1e-6, "indoor rec.interior=5 does NOT lift to 25.0")

	bm._slots["0"].interior = 0 -- outdoor bookmark lifts safely (capped <= 2.0)
	bm._slots["0"].ground_z_offset = 1.5
	bm:start_restore(0, nil, car, true, 2.0, cfg)
	assert_near(w.ents[car].z, 26.5, 1e-6, "outdoor rec.interior=0 lifts safely")

	bm._slots["0"].interior = nil -- legacy missing rec.interior falls back to GET_INTERIOR_FROM_ENTITY
	w.reset_calls()
	bm:start_restore(0, nil, car, true, 3.0, cfg)
	assert_eq(w.count(H.GET_INTERIOR_FROM_ENTITY), 1, "legacy nil rec.interior falls back to native")

	-- Defect #21: instant set_coords failure -> ("error", "teleport_failed")
	w.fail_set_coords = true
	res, msg = bm:start_restore(0, nil, car, true, 4.0, cfg)
	assert_eq(res, "error", "instant set_coords fail returns error")
	assert_eq(msg, "teleport_failed", "instant fail reason teleport_failed")
	w.fail_set_coords = false

	-- Defect #21: distant NEW_LOAD_SCENE_START_SPHERE failure -> rollback/unfreeze/("error","stream_start_failed")
	bm._slots["0"].x = 500.0
	w.ents[car].x = 0.0; w.ents[car].vx = 9.0
	w.load_scene_ok = false
	res, msg = bm:start_restore(0, nil, car, true, 5.0, cfg)
	assert_eq(res, "error", "distant load_scene fail returns error")
	assert_eq(msg, "stream_start_failed", "distant fail reason stream_start_failed")
	assert_eq(w.ents[car].frozen, false, "distant start failure unfreezes mover")
	assert_near(w.ents[car].vx, 9.0, 1e-6, "distant start failure restores live velocity")
	assert_eq(bm:is_streaming(), false, "stream inactive after start failure")

	-- Defect #11: tick_restore invalid mover / model mismatch returns (true, false, false)
	w.load_scene_ok = true
	res = bm:start_restore(0, nil, car, true, 10.0, cfg)
	assert_eq(res, "streaming", "distant restore starts streaming")
	can_ok, can_err = bm:can_start_restore(0)
	assert_eq(can_ok, false, "can_start_restore blocked while streaming")
	assert_eq(can_err, "already_streaming", "already_streaming err")
	w.ents[car].model = 0x9999 -- model mismatch while streaming
	local done, timed_out, ok_tp = bm:tick_restore(0.05, nil, car, true, 10.05)
	assert_eq(done, true, "model mismatch done=true")
	assert_eq(timed_out, false, "model mismatch timed_out=false")
	assert_eq(ok_tp, false, "model mismatch ok=false (NOT tp_done!)")
	assert_eq(w.ents[car].frozen, true, "did NOT unfreeze mismatched model handle")
	w.ents[car].model = 0x555
	w.ents[car].frozen = false

	-- Timeout rollback restores live pre-teleport velocity even when preserve_velocity=false
	cfg.preserve_velocity = false
	w.ents[car].x = 0.0; w.ents[car].vx = 22.0
	res = bm:start_restore(0, nil, car, true, 20.0, cfg)
	assert_eq(res, "streaming", "timeout test streaming")
	done, timed_out, ok_tp = bm:tick_restore(0.05, nil, car, true, 25.1)
	assert_eq(done, true, "timeout done=true")
	assert_eq(timed_out, true, "timeout timed_out=true")
	assert_eq(ok_tp, false, "timeout ok=false")
	assert_near(w.ents[car].x, 0.0, 1e-6, "timeout rolled back x")
	assert_near(w.ents[car].vx, 22.0, 1e-6, "timeout restored live pre-teleport vx")
	assert_eq(w.ents[car].frozen, false, "timeout unfroze mover")
end)

-- 10. TimeStop defects #30: repin orientation + update_anchor old-mover unfreeze + refreeze_world guards
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local cfg = { time_stop_freeze_world = true, world_max_entities = 16 }
	local ts = TimeStop.new({ natives = Natives, math3d = Math3d, ringbuf = rb, cfg = cfg })
	local ped = w.add_ent(1, 0x101, false, 0.0, 0.0, 5.0)
	local car = w.add_ent(2, 0x202, true, 2.0, 0.0, 5.0)
	local wcar = w.add_ent(3, 0x303, true, 20.0, 0.0, 5.0)
	rb:world_acquire(wcar, 0x303, 100, 16)

	Natives.cal.s_stop = 0.0
	assert_eq(ts:enter(ped, ped, false), true, "ts enter on ped")
	assert_eq(ts:refreeze_world(), 0, "refreeze_world no-ops when s_stop == 0")

	-- Drift > 0.01 repins coords AND orientation AND freeze
	w.ents[ped].x = 0.5
	w.reset_calls()
	assert_eq(ts:tick(0.033), true, "ts tick repin ok")
	assert_eq(ts.repin_count, 1, "repin_count incremented")
	assert_eq(w.count(H.SET_ENTITY_COORDS_NO_OFFSET, ped), 1, "repin sets coords")
	assert_eq(w.count(H.SET_ENTITY_ROTATION, ped), 1, "repin sets rotation")
	assert_eq(w.count(H.SET_ENTITY_HEADING, ped), 1, "repin sets heading for ped")
	assert_eq(w.count(H.FREEZE_ENTITY_POSITION, ped), 1, "repin re-freezes")

	-- update_anchor replacing mover unfreezes old mover first
	assert_eq(w.ents[ped].frozen, true, "old mover ped frozen before replace")
	ts:update_anchor({ mover = car, is_veh = true, model_u32 = 0x202, px = 2.0, py = 0.0, pz = 5.0 })
	assert_eq(w.ents[ped].frozen, false, "old mover ped unfrozen when replaced in update_anchor")
	assert_eq(w.ents[car].frozen, true, "new mover car frozen")
	ts:exit(false)

	-- refreeze_world with s_stop > 0 skips model-mismatched cars
	Natives.cal.s_stop = 0.01
	assert_eq(ts:enter(nil, car, true), true, "ts enter car with s_stop=0.01")
	assert_eq(ts.world_frozen_count, 1, "world_frozen_count == 1")
	w.ents[wcar].frozen = false
	assert_eq(ts:refreeze_world(), 1, "refreeze_world refreezes matching wcar")
	assert_eq(w.ents[wcar].frozen, true, "wcar refrozen")
	w.ents[wcar].frozen = false
	w.ents[wcar].model = 0xBAD
	assert_eq(ts:refreeze_world(), 0, "refreeze_world skips mismatched model")
	assert_eq(w.ents[wcar].frozen, false, "mismatched wcar untouched")
	ts:force_cleanup()
end)

print(string.format("test_rewind_bm_ts PASS (%d assertions passed, %d failed)", passed, failed))
