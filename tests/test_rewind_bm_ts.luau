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
		wheel_destroyed = {},
		eng_hp_mode = "f32", -- "f32" | "i32_bits" | "error"
		petrol_hp_mode = "f32", -- "f32" | "i32_bits" | "error"
		body_hp_error = false,
		get_model_error = {},
		ped_state = {},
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
			ent_grav = true,
			alpha = 255,
			steer_angle = 0.0,
			steer_bias = 0.0,
			move_rate = 1.0,
			eng_on = true,
			on_wheels = true,
			ragdoll = false,
			interior = 0,
			hp = 100,
			body_hp = 1000.0,
			eng_hp = 1000.0,
			petrol_hp = 1000.0,
			dirt = 0.0,
			bumpers_intact = true,
			broken_off = 0,
			doors_broken = {},
			doors_damaged = {},
			door_angles = {},
			windows_broken = {},
			dead = false,
			mut_calls = 0,
			fwd_speed_last = 0.0,
			fixed_count = 0,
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
					if w.get_model_error[args[1]] then error("get_model fail") end
					return e and e.model or 0
				elseif hash == H.IS_ENTITY_DEAD then
					return e == nil or e.dead == true
				elseif hash == H.IS_PED_RAGDOLL then
					return e ~= nil and e.ragdoll == true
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
					if e then
						e.fwd_speed_last = args[2]
						if args[2] == 0.0 then e.vx, e.vy, e.vz = 0.0, 0.0, 0.0 end
					end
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
				elseif hash == "0x5EF7C058F31248D7" then -- SET_ENTITY_HAS_GRAVITY
					if e then e.ent_grav = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == "0xE2618458F20896D4" then -- SET_ENTITY_ALPHA
					if e then e.alpha = args[2] end
					return nil
				elseif hash == "0xB88626548BB4610B" then -- RESET_ENTITY_ALPHA
					if e then e.alpha = 255 end
					return nil
				elseif hash == "0x44C7D18B3358FD04" then -- GET_VEHICLE_STEERING_ANGLE
					return e and e.steer_angle or 0.0
				elseif hash == "0x1611B03C7B2551EE" then -- SET_VEHICLE_STEER_BIAS
					if e then e.steer_bias = args[2] end
					return nil
				elseif hash == "0xD69AB11FF2A2EE6A" then -- IS_VEHICLE_ON_ALL_WHEELS
					return e ~= nil and e.on_wheels == true
				elseif hash == "0x5AF5C62EF7A407F0" then -- SET_PED_MOVE_RATE_OVERRIDE
					if e then e.move_rate = args[2] end
					return nil
				elseif hash == "0xA61F8F084BE6748A" then -- CLEAR_PED_MOVE_RATE_OVERRIDE
					if e then e.move_rate = 1.0 end
					return nil
				elseif hash == "0xD33613CFE552CF8A" then -- GET_IS_VEHICLE_ENGINE_RUNNING
					return e ~= nil and e.eng_on == true
				elseif hash == "0x3465D18749B305EB" then -- SET_VEHICLE_ENGINE_ON
					if e then e.eng_on = args[2] end
					return nil
				elseif hash == "0x92AF6741E1A564CA" then -- GET_VEHICLE_PETROL_TANK_HEALTH
					if w.petrol_hp_mode == "error" then error("petrol read fail") end
					local pv = e and e.petrol_hp or 1000.0
					if w.petrol_hp_mode == "i32_bits" then
						if sig == "h->i32" then return math.floor(pv) end
						local tmp = buffer.create(4); buffer.writei32(tmp, 0, math.floor(pv)); return buffer.readf32(tmp, 0)
					end
					return pv
				elseif hash == "0x1C4136B3954D6E71" then -- SET_VEHICLE_PETROL_TANK_HEALTH
					if e then e.petrol_hp = args[2] end
					return nil
				elseif hash == "0x08DEC77710F86AAA" then -- GET_VEHICLE_DIRT_LEVEL
					return e and e.dirt or 0.0
				elseif hash == H.SET_VEHICLE_DIRT_LEVEL then
					if e then e.dirt = args[2] end
					return nil
				elseif hash == "0x187C68171888220C" then -- GET_NUMBER_OF_VEHICLE_DOORS
					return 6
				elseif hash == "0xFD52CBFD168644A9" then -- IS_VEHICLE_DOOR_BROKEN
					return e ~= nil and e.doors_broken[args[2]] == true
				elseif hash == "0x1CCF9BB8A9653CFA" then -- IS_VEHICLE_DOOR_DAMAGED
					return e ~= nil and e.doors_damaged[args[2]] == true
				elseif hash == "0x098A5D55219FEBD4" then -- GET_VEHICLE_DOOR_ANGLE_RATIO
					return (e and e.door_angles[args[2]]) or 0.0
				elseif hash == "0x5E39287F699930DF" then -- SET_VEHICLE_DOOR_BROKEN
					if e then e.doors_broken[args[2]] = true end
					return nil
				elseif hash == "0xE02F15F695C3DB46" then -- SET_VEHICLE_DOOR_SHUT
					if e then e.door_angles[args[2]] = 0.0 end
					return nil
				elseif hash == "0x457EB1302A80EF14" then -- SET_VEHICLE_DOOR_CONTROL
					if e then e.door_angles[args[2]] = args[4] end
					return nil
				elseif hash == "0x5BC35F59B5296BF2" then -- ARE_ALL_VEHICLE_WINDOWS_INTACT
					if e == nil then return true end
					for _, broken in pairs(e.windows_broken) do if broken then return false end end
					return true
				elseif hash == "0xC1FA4ED3F186EF59" then -- IS_VEHICLE_WINDOW_INTACT
					return e == nil or e.windows_broken[args[2]] ~= true
				elseif hash == "0x6E20D1C36CF323AE" then -- SMASH_VEHICLE_WINDOW
					if e then e.windows_broken[args[2]] = true end
					return nil
				elseif hash == "0xF775565A7369F548" then -- ARE_ALL_VEHICLE_BUMPERS_INTACT
					return e == nil or e.bumpers_intact ~= false
				elseif hash == "0x0C94A506AA60A6C2" then -- GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS
					return e and e.broken_off or 0
				elseif hash == "0xD1B461FC37233075" then -- IS_VEHICLE_WHEEL_DESTROYED
					return w.wheel_destroyed[args[1]] ~= nil and w.wheel_destroyed[args[1]][args[2]] == true
				elseif hash == H.SET_VEHICLE_FIXED then
					if e then
						e.fixed_count += 1
						e.body_hp, e.eng_hp, e.petrol_hp = 1000.0, 1000.0, 1000.0
						e.bumpers_intact, e.broken_off = true, 0
						table.clear(e.doors_broken); table.clear(e.doors_damaged); table.clear(e.door_angles); table.clear(e.windows_broken)
						w.tyre_burst[args[1]] = nil; w.wheel_destroyed[args[1]] = nil
					end
					return nil
				elseif hash == H.GET_ENTITY_HEALTH then
					return e and e.hp or 0
				elseif hash == H.SET_ENTITY_HEALTH then
					if e then e.hp = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_BODY_HEALTH then
					if w.body_hp_error then error("body read fail") end
					return e and e.body_hp or 1000.0
				elseif hash == H.SET_VEHICLE_BODY_HEALTH then
					if e then e.body_hp = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_ENGINE_HEALTH then
					if w.eng_hp_mode == "error" then error("eng read fail") end
					local ev = e and e.eng_hp or 1000.0
					if w.eng_hp_mode == "i32_bits" then
						if sig == "h->i32" then return math.floor(ev) end
						local tmp = buffer.create(4); buffer.writei32(tmp, 0, math.floor(ev)); return buffer.readf32(tmp, 0)
					end
					return ev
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
				elseif hash == "0xE5D157829F6B52FE" then -- GET_VEHICLE_PED_IS_USING
					local ps = w.ped_state[args[1]]
					if ps then
						return if args[2] then ps.veh_last else ps.veh_cur
					end
					return nil
				elseif hash == "0x27C85A0306D96E51" then -- GET_VEHICLE_PED_IS_ENTERING
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_ent or nil
				elseif hash == "0x1BAF6545A8D34CFD" then -- GET_PED_LAST_VEHICLE_ALT
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_alt or nil
				elseif hash == "0xE2DA35F466854298" then -- IS_PED_IN_ANY_VEHICLE
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.in_any == true
				elseif hash == "0x9FEA8FB799F9C643" then -- IS_PED_EXITING_TRANSPORT
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.exiting == args[2]
				elseif hash == "0xF403FF699E619C67" then -- IS_PED_ENTERING_TRANSPORT
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.entering == args[2]
				elseif hash == "0xDFBB49C9BCC22001" then -- IS_PED_JUMPING_OUT_OF_VEHICLE
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.jumping == true
				elseif hash == "0xC090DDB8AFB2AB20" then -- TASK_LEAVE_ANY_VEHICLE
					return nil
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
	assert_eq(w.ents[pcar].frozen, true, "stay_frozen keeps player car frozen in all mode")
	local unfroze_pcar = false
	for i = 1, #w.calls do
		local c = w.calls[i]
		if c.hash == H.FREEZE_ENTITY_POSITION and c.args[1] == pcar and c.args[2] == false then
			unfroze_pcar = true
		end
	end
	assert_eq(unfroze_pcar, false, "exit(true, ts) skips unfreezing self_mover in all mode")
	assert_eq(w.ents[wcar].frozen, true, "refreeze_world re-froze tracked world car")
	assert_near(ts:get_anchor().vx, 0.0, 1e-6, "ts anchor vx zeroed when preserve_velocity=false")
	assert_true(out_f.vx > 10.0, "rw out_state NOT mutated by zeroed anchor copy")
	ts:exit(false)
end)

-- 4. Defect #15: IS_VEHICLE_ANY_TYRE_BURST short-circuit + fallback + ZERO faulting sphere calls + on_world_scan throttling
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local scan_count = 0
	local rw = Rewind.new({
		natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb,
		cfg = { rewind_mode = "world", world_stream_enabled = true, world_max_entities = 32 },
		on_world_scan = function(_seq, _px, _py, _pz, _r, _mv, _mp, _mo)
			scan_count += 1
			return true
		end,
	})
	local car = w.add_ent(1, 0x101, true, 0, 0, 0)

	-- any_tyre_burst == false -> 0 per-wheel burst calls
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

	-- ZERO faulting sphere native calls; on_world_scan throttled to every 10 ticks (ticks 1, 11, 21)
	w.reset_calls()
	w.any_tyre_burst = false
	for i = 1, 18 do
		rw:record_tick(166 + i * 33, 0.033, 1, nil, car, true, false, false)
	end
	assert_eq(w.count(H.GET_CLOSEST_VEHICLE), 0, "ZERO faulting GET_CLOSEST_VEHICLE calls")
	assert_eq(w.count(H.GET_RANDOM_VEHICLE_IN_SPHERE), 0, "ZERO faulting GET_RANDOM_VEHICLE_IN_SPHERE calls")
	-- Total ticks recorded = 3 + 18 = 21 => scans fired on ticks 1, 11, 21 (3 total)
	assert_eq(scan_count, 3, "on_world_scan throttled to every 10 ticks (ticks 1, 11, 21)")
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

-- 7. On-foot ped anim mode ("kinematic_vel" unfreezes + no-gravity vs "frozen" freezes); vehicle left unfrozen
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { rewind_mode = "player", rewind_anim_mode = "kinematic_vel", world_stream_enabled = false } })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local car = w.add_ent(2, 0x202, true, 5, 0, 0)
	w.ents[ped].vx = 3.0; w.ents[ped].vy = 1.0
	rw:record_tick(100, 0.033, 1, ped, ped, false, false, false)
	w.ents[ped].x = 0.1
	rw:record_tick(133, 0.033, 1, ped, ped, false, false, false)
	rw:enter(133, 1, ped, false)
	assert_eq(w.ents[ped].frozen, false, "kinematic_vel ped NOT frozen during rewind")
	assert_eq(w.ents[ped].ent_grav, false, "kinematic_vel ped entity gravity disabled during rewind")
	rw:tick(0.016, 1.5, 1000)
	assert_true(w.ents[ped].vx < -4.0, "ped fed negative horizontal playback velocity for walk/run anim")
	assert_near(w.ents[ped].vz, 0.0, 1e-6, "ped playback vz kept 0.0")
	assert_near(w.ents[ped].move_rate, 1.5, 1e-5, "ped move rate scaled to rewind speed")
	assert_true(w.count("0xEDB7D5E5DDF7BC7F", ped) >= 1, "FORCE_PED_AI_AND_ANIMATION_UPDATE invoked")
	assert_true(w.count("0x0592F83B12C38952", ped) >= 1, "FORCE_INSTANT_LEG_IK_SETUP invoked")
	assert_true(w.count("0x8132D53686975CF3", ped) >= 1, "SET_FORCE_FOOTSTEP_UPDATE invoked")
	rw:exit(false, nil, true)
	assert_eq(w.ents[ped].ent_grav, true, "ped entity gravity restored on exit")
	assert_near(w.ents[ped].move_rate, 1.0, 1e-5, "ped move rate cleared on exit")
	assert_near(w.ents[ped].vx, 3.0, 0.05, "ped exit restored +vx (never -vx)")

	-- Ragdoll ped stays frozen until pre-ragdoll
	w.ents[ped].ragdoll = true
	rw:record_tick(200, 0.033, 2, ped, ped, false, false, false)
	rw:record_tick(233, 0.033, 2, ped, ped, false, false, false)
	rw:enter(233, 2, ped, false)
	assert_eq(w.ents[ped].frozen, true, "ragdoll ped frozen during rewind")
	rw:exit(false)
	assert_eq(w.ents[ped].frozen, false, "ragdoll ped unfrozen on exit")

	-- Legacy "frozen" anim_mode freezes on-foot ped
	rw:set_anim_mode("frozen")
	w.ents[ped].ragdoll = false
	rw:record_tick(300, 0.033, 3, ped, ped, false, false, false)
	rw:record_tick(333, 0.033, 3, ped, ped, false, false, false)
	rw:enter(333, 3, ped, false)
	assert_eq(w.ents[ped].frozen, true, "explicit frozen anim_mode freezes on-foot ped")
	rw:exit(false)

	-- Vehicle left unfrozen with steer bias + reverse wheel spin, restored on exit
	rw:set_anim_mode("kinematic_vel")
	w.ents[car].steer_angle = 0.45; w.ents[car].vy = 20.0
	rw:record_tick(400, 0.033, 4, nil, car, true, false, false)
	w.ents[car].y = 0.66
	rw:record_tick(433, 0.033, 4, nil, car, true, false, false)
	rw:enter(433, 4, car, true)
	assert_eq(w.ents[car].frozen, false, "vehicle NOT frozen during rewind")
	rw:tick(0.016, 1.0, 1000)
	assert_near(w.ents[car].steer_bias, 0.45, 0.02, "vehicle steer bias replayed during rewind")
	assert_near(w.ents[car].fwd_speed_last, -20.0, 0.2, "vehicle reverse forward-speed spins wheels backward")
	rw:exit(false, nil, true)
	assert_near(w.ents[car].steer_bias, 0.0, 1e-6, "vehicle steer bias reset to 0.0 on exit")
	assert_near(w.ents[car].vy, 20.0, 0.2, "vehicle exit restored +vy (never -vy)")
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

	bm._slots["0"].interior = 0 -- outdoor bookmark: faulting GET_GROUND_Z (0x9CE61954D5D63565) is blocked by M.FAULTING_HASHES so z stays safe at 10.0
	bm._slots["0"].ground_z_offset = 1.5
	w.reset_calls()
	bm:start_restore(0, nil, car, true, 2.0, cfg)
	assert_eq(w.count(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD), 0, "faulting GET_GROUND_Z never called via vise.native.call")
	assert_near(w.ents[car].z, 10.0, 1e-6, "outdoor rec.interior=0 keeps safe saved z when GET_GROUND_Z blocked")

	bm._slots["0"].interior = nil -- legacy missing rec.interior falls back to GET_INTERIOR_FROM_ENTITY (still gated if local probe fails)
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

-- 11. TimeStop Option 1 thin-client contract: bridge capability gate, heartbeat payload, stats/watchdog, car-exit grace, mode switch, panic eject, and mode 1 ("all") compat
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local wf_msgs = {}
	local slowmo_scale = 1.0
	local cfg = {
		time_stop_mode = "world_only",
		time_stop_freeze_world = true,
		world_max_entities = 16,
		world_freeze_radius = 0.0,
		world_freeze_objects = true,
		world_freeze_pickups = true,
		world_freeze_weather = true,
		world_freeze_density = true,
		world_freeze_dynamic = false,
	}
	local ts = TimeStop.new({
		natives = Natives,
		math3d = Math3d,
		ringbuf = rb,
		cfg = cfg,
		on_world_freeze = function(payload)
			local copy = {}
			for k, v in payload do
				copy[k] = v
			end
			table.insert(wf_msgs, copy)
			return true
		end,
		get_slowmo_scale = function()
			return slowmo_scale
		end,
	})

	local player = w.add_ent(10, 0xA001, false, 0.0, 0.0, 5.0)
	local pveh = w.add_ent(11, 0xB001, true, 0.0, 0.0, 5.0)
	local npc_car = w.add_ent(12, 0xB002, true, 15.0, 0.0, 5.0)
	w.ents[player].vx = 5.0
	w.ents[pveh].vx = 14.0; w.ents[pveh].wx = 0.2
	w.ents[npc_car].vx = 22.0
	w.ped_state[player] = { veh_cur = pveh, veh_last = pveh, in_any = true }

	local function to_hex(h: string): string
		local out = {}
		for i = 1, #h do
			out[i] = string.format("%02x", string.byte(h, i))
		end
		return table.concat(out)
	end

	-- A. Missing bridge capability (or ver < 1) refuses world_only cleanly with zero silent fallback
	assert_eq(ts:has_world_freeze_bridge(), false, "bridge initially unavailable")
	local ok_nb, err_nb = ts:enter(player, pveh, true)
	assert_eq(ok_nb, false, "world_only enter refused without bridge")
	assert_eq(err_nb, "world_freeze_bridge_required", "exact refusal reason without bridge")
	assert_eq(#wf_msgs, 0, "no control message emitted without bridge capability")
	ts:set_bridge_capability(true, 0)
	assert_eq(ts:has_world_freeze_bridge(), false, "ver < 1 still refused")

	-- Also verify live all -> world_only switch refuses without bridge and keeps player frozen
	cfg.time_stop_mode = "all"
	assert_eq(ts:enter(player, pveh, true), true, "all enter ok without bridge")
	assert_eq(w.ents[pveh].frozen, true, "player veh frozen in all mode")
	assert_eq(ts:set_mode("world_only", player, pveh, pveh, true), false, "all->world_only refused without bridge")
	assert_eq(ts:get_mode(), "all", "mode stayed all after refused switch")
	assert_eq(w.ents[pveh].frozen, true, "player veh remained frozen after refused switch")
	ts:exit(false)

	-- B. Enable bridge capability ver=1 -> enter sends active=true payload with LE 32-char hex handles & radius=0
	cfg.time_stop_mode = "world_only"
	ts:set_bridge_capability(true, 1)
	assert_eq(ts:has_world_freeze_bridge(), true, "bridge ready at ver=1")
	w.time_scale = 0.4
	assert_eq(ts:enter(player, pveh, true), true, "world_only enter ok with bridge")
	assert_eq(ts:get_mode(), "world_only", "mode is world_only")
	assert_near(w.time_scale, 1.0, 1e-6, "world_only keeps SET_TIME_SCALE(1.0)")
	assert_eq(w.ents[player].frozen, false, "player ped NEVER frozen in world_only")
	assert_eq(w.ents[pveh].frozen, false, "player vehicle NEVER frozen in world_only")
	assert_eq(#wf_msgs, 1, "enter emitted 1 world_freeze message")
	local m1 = wf_msgs[1]
	assert_eq(m1.active, true, "payload active=true")
	assert_near(m1.radius, 0.0, 1e-6, "payload radius=0 (full loaded pool)")
	assert_eq(m1.freeze_objects, true, "payload freeze_objects=true")
	assert_eq(m1.freeze_pickups, true, "payload freeze_pickups=true")
	assert_eq(m1.player_ped, to_hex(player), "payload player_ped is LE 32-char hex")
	assert_eq(m1.player_veh, to_hex(pveh), "payload player_veh is LE 32-char hex")
	assert_near(m1.slowmo_scale, 1.0, 1e-6, "payload slowmo_scale=1.0")

	-- C. 150 ms heartbeat + update_anchor no-op + on_world_freeze_stats updates
	ts:update_anchor({ mover = player, is_veh = false, px = 1, py = 2, pz = 5, vx = 99 })
	assert_eq(w.ents[player].frozen, false, "update_anchor never freezes player in world_only")
	ts:on_world_freeze_stats({ ok = true, active = true, seq = 1, veh = 18, ped = 42, obj = 9, pkp = 3, scan_us = 215, watchdog = false, err = "" })
	assert_eq(ts.wo_veh_count, 18, "wo_veh_count updated from stats")
	assert_eq(ts.wo_ped_count, 42, "wo_ped_count updated from stats")
	assert_eq(ts.wo_obj_count, 9, "wo_obj_count updated from stats")
	assert_eq(ts.wo_pkp_count, 3, "wo_pkp_count updated from stats")
	assert_eq(ts.wo_scan_us, 215, "wo_scan_us updated from stats")
	assert_eq(ts:refreeze_world(), 72, "refreeze_world sends heartbeat and returns total 4-pool count")
	local prev_n = #wf_msgs
	assert_eq(ts:tick(0.05, player, pveh, pveh, true), true, "tick below 150ms heartbeat ok")
	assert_eq(#wf_msgs, prev_n, "no extra heartbeat before 150ms")
	w.time_scale = 0.25
	assert_eq(ts:tick(0.16, player, pveh, pveh, true), true, "tick at >=150ms emits heartbeat")
	assert_eq(#wf_msgs, prev_n + 1, "heartbeat sent at >=150ms")
	assert_near(w.time_scale, 1.0, 1e-6, "world_only tick re-asserts SET_TIME_SCALE(1.0)")

	-- D. Car-exit grace: exiting/jumping/fallback alt keeps player_veh exempt through exit + clamp(2.5/scale, 2.5, 6.0)s
	slowmo_scale = 0.5 -- expected grace = 5.0 s
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	assert_eq(ts:tick(0.16, player, nil, player, false), true, "exiting tick ok")
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh stays exempt during exit animation")
	assert_near(wf_msgs[#wf_msgs].slowmo_scale, 0.5, 1e-6, "heartbeat forwards live slowmo_scale=0.5")
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false }
	assert_eq(ts:tick(0.16, player, nil, player, false), true, "first post-exit tick starts 5.0s grace")
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh stays exempt when post-exit grace starts")
	assert_eq(ts:tick(4.0, player, nil, player, false), true, "post-exit within 5.0s grace ok")
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh stays exempt at 4.0s < 5.0s grace")
	assert_eq(ts:tick(1.5, player, nil, player, false), true, "post-exit past 5.0s grace ok")
	assert_eq(wf_msgs[#wf_msgs].player_veh, "", "player_veh cleared after 5.5s > 5.0s grace")

	-- Probe fallback: veh_cur nil + IS_PED_IN_ANY_VEHICLE=true uses 0x1BAF6545A8D34CFD
	w.ped_state[player] = { veh_cur = nil, veh_alt = npc_car, veh_last = npc_car, in_any = true }
	assert_eq(ts:tick(0.16, player, nil, player, false), true, "alt-vehicle probe tick ok")
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(npc_car), "0x1BAF6545A8D34CFD fallback exempts occupied vehicle")

	-- Watchdog expiry causes tick to return (false, "world_freeze_watchdog")
	ts:on_world_freeze_stats({ ok = false, active = false, watchdog = true, err = "watchdog" })
	local ok_wd, err_wd = ts:tick(0.016, player, nil, player, false)
	assert_eq(ok_wd, false, "watchdog expiry stops world_only tick")
	assert_eq(err_wd, "world_freeze_watchdog", "watchdog exact error string")
	assert_eq(ts:exit(true), true, "exit after watchdog ok")
	assert_eq(wf_msgs[#wf_msgs].active, false, "exit emitted active=false")
	assert_eq(ts.wo_veh_count + ts.wo_ped_count + ts.wo_obj_count + ts.wo_pkp_count, 0, "stats cleared on exit")

	-- E. Live switch world_only <-> all with bridge ready
	slowmo_scale = 1.0
	w.ped_state[player] = { veh_cur = pveh, veh_last = pveh, in_any = true }
	cfg.time_stop_mode = "world_only"
	assert_eq(ts:enter(player, pveh, true), true, "re-enter world_only for switch test")
	assert_eq(ts:set_mode("all", player, pveh, pveh, true), true, "live switch world_only->all ok")
	assert_eq(ts:get_mode(), "all", "mode switched to all")
	assert_eq(wf_msgs[#wf_msgs].active, false, "switching to all released C world_freeze engine")
	assert_eq(w.ents[pveh].frozen, true, "all mode froze player vehicle")
	assert_near(w.time_scale, 0.0, 1e-6, "all mode set s_stop=0.0")
	assert_eq(ts:set_mode("world_only", player, pveh, pveh, true), true, "live switch all->world_only ok")
	assert_eq(ts:get_mode(), "world_only", "mode switched back to world_only")
	assert_eq(wf_msgs[#wf_msgs].active, true, "switching back sent active=true")
	assert_eq(w.ents[pveh].frozen, false, "player vehicle unfrozen on switch back to world_only")
	assert_near(w.ents[pveh].vx, 14.0, 1e-6, "player vehicle velocity restored on switch back")
	assert_near(w.time_scale, 1.0, 1e-6, "world_only restored time_scale=1.0")

	-- F. force_cleanup() emits active=false; force_cleanup(true) ejects ONLY when mid-transition
	w.reset_calls()
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false }
	ts:force_cleanup(true)
	assert_eq(wf_msgs[#wf_msgs].active, false, "force_cleanup emitted active=false")
	assert_eq(w.count("0xC090DDB8AFB2AB20", player), 0, "panic cleanup does NOT eject when not mid-transition")

	assert_eq(ts:enter(player, pveh, true), true, "enter for panic eject test")
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	w.reset_calls()
	ts:force_cleanup(true)
	local eject_call = w.last_call("0xC090DDB8AFB2AB20", player)
	assert_true(eject_call ~= nil, "panic cleanup ejects wedged mid-exit player via 0xC090DDB8AFB2AB20")
	assert_eq(eject_call.args[2], 0, "eject arg2 == 0")
	assert_eq(eject_call.args[3], 16, "eject arg3 == flag 16 (warp out)")

	-- G. Mode 1 ("all") backward compat: mid-exit freezes VEHICLE (not ped!) + world_slots when s_stop > 0
	rb:clear_all()
	local slot_car = w.add_ent(20, 0xC001, true, 12.0, 0.0, 5.0)
	w.ents[slot_car].vx = 8.0
	rb:world_acquire(slot_car, 0xC001, 100, 16)
	cfg.time_stop_mode = "all"
	Natives.cal.s_stop = 0.02
	w.ents[pveh].x = 0.0; w.ents[pveh].vx = 19.0; w.ents[pveh].frozen = false
	w.ents[player].frozen = false
	w.ents[slot_car].frozen = false
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	assert_eq(ts:enter(player, player, false), true, "mode 1 all mid-exit enter ok")
	assert_eq(ts:get_mode(), "all", "mode 1 is all")
	assert_eq(w.ents[pveh].frozen, true, "mode 1 mid-exit freezes vehicle instead of ped")
	assert_eq(w.ents[player].frozen, false, "mode 1 mid-exit does NOT freeze ped separately")
	assert_eq(w.ents[slot_car].frozen, true, "mode 1 freezes world_slots car")
	assert_near(w.time_scale, 0.02, 1e-6, "mode 1 applies s_stop")
	ts:exit(true)
	assert_eq(w.ents[pveh].frozen, false, "mode 1 unfreezes player vehicle")
	assert_near(w.ents[pveh].vx, 19.0, 1e-6, "mode 1 restores player vehicle velocity")
	assert_eq(w.ents[slot_car].frozen, false, "mode 1 unfreezes world_slots car")
	assert_near(w.time_scale, 1.0, 1e-6, "mode 1 restores time_scale 1.0")
	assert_eq(w.clock_paused, false, "mode 1 unpauses clock")
end)

-- 12. Bookmark restore post-actions: run strictly on success (instant + distant settled), never on fail/timeout/abort
with_world(function(w)
	local post_log: { string } = {}
	local spy_natives = setmetatable({
		repair_vehicle_full = function(veh) table.insert(post_log, "repair:" .. tostring(veh)); return true end,
		heal_player = function(ped) table.insert(post_log, "heal:" .. tostring(ped)); return true end,
		clear_wanted = function(ped) table.insert(post_log, "wanted:" .. tostring(ped)); return true end,
		refill_stamina = function(ped) table.insert(post_log, "stamina:" .. tostring(ped)); return true end,
		refill_focus = function(ped) table.insert(post_log, "focus:" .. tostring(ped)); return true end,
		extinguish_fire_around = function(ent, _r) table.insert(post_log, "fire:" .. tostring(ent)); return true end,
		flip_vehicle_upright = function(veh) table.insert(post_log, "flip:" .. tostring(veh)); return true end,
	}, { __index = Natives })

	local cfg = {
		bookmark_slot = 0,
		preserve_velocity = true,
		bookmark_distant_m = 120.0,
		bookmark_timeout_s = 5.0,
		bm_post_repair_vehicle = true,
		bm_post_heal_player = true,
		bm_post_clear_wanted = false,
		bm_post_refill_stamina = false,
		bm_post_refill_focus = false,
		bm_post_extinguish_fire = false,
		bm_post_flip_upright = false,
	}
	local bm = Bookmark.new(spy_natives, Math3d, cfg)
	local ped = w.add_ent(31, 0x101, false, 0.0, 0.0, 10.0)
	local car = w.add_ent(32, 0x202, true, 0.0, 0.0, 10.0)
	assert_eq(bm:save(0, ped, car, true), true, "post-action bm save ok")

	-- A. Instant restore with default toggles (repair + heal only)
	table.clear(post_log)
	local res = bm:start_restore(0, ped, car, true, 1.0, cfg)
	assert_eq(res, "instant", "instant restore ok")
	assert_eq(#post_log, 2, "only 2 default post-actions executed")
	assert_eq(post_log[1], "repair:" .. car, "repaired player vehicle")
	assert_eq(post_log[2], "heal:" .. ped, "healed player ped")

	-- B. Instant restore with all 7 enabled
	cfg.bm_post_clear_wanted = true
	cfg.bm_post_refill_stamina = true
	cfg.bm_post_refill_focus = true
	cfg.bm_post_extinguish_fire = true
	cfg.bm_post_flip_upright = true
	table.clear(post_log)
	res = bm:start_restore(0, ped, car, true, 2.0, cfg)
	assert_eq(res, "instant", "instant restore all 7 ok")
	assert_eq(#post_log, 8, "all 7 post-actions fired (fire runs on mover + ped)")
	assert_eq(post_log[1], "fire:" .. car, "fire extinguished on mover first")
	assert_eq(post_log[2], "fire:" .. ped, "fire extinguished on ped")
	assert_eq(post_log[3], "flip:" .. car, "vehicle flipped upright before repair")
	assert_eq(post_log[4], "repair:" .. car, "vehicle repaired")
	assert_eq(post_log[5], "heal:" .. ped, "player healed")
	assert_eq(post_log[6], "wanted:" .. ped, "wanted cleared")
	assert_eq(post_log[7], "stamina:" .. ped, "stamina refilled")
	assert_eq(post_log[8], "focus:" .. ped, "focus refilled")

	-- C. Instant teleport failure -> ZERO post-actions
	table.clear(post_log)
	w.fail_set_coords = true
	res = bm:start_restore(0, ped, car, true, 3.0, cfg)
	w.fail_set_coords = false
	assert_eq(res, "error", "instant fail returns error")
	assert_eq(#post_log, 0, "zero post-actions on instant failure")

	-- D. Distant start failure -> ZERO post-actions
	bm._slots["0"].x = 500.0
	w.ents[car].x = 0.0
	w.load_scene_ok = false
	table.clear(post_log)
	res = bm:start_restore(0, ped, car, true, 4.0, cfg)
	w.load_scene_ok = true
	assert_eq(res, "error", "distant start fail returns error")
	assert_eq(#post_log, 0, "zero post-actions on distant start failure")

	-- E. Distant timeout rollback -> ZERO post-actions
	w.col_loaded = false
	table.clear(post_log)
	res = bm:start_restore(0, ped, car, true, 10.0, cfg)
	assert_eq(res, "streaming", "distant timeout started")
	local done, timed_out, ok_tp = bm:tick_restore(0.1, ped, car, true, 15.5)
	assert_eq(done, true, "timeout done")
	assert_eq(timed_out, true, "timeout flag true")
	assert_eq(ok_tp, false, "timeout ok false")
	assert_eq(#post_log, 0, "zero post-actions on timeout rollback")

	-- F. Distant abort (model mismatch) -> ZERO post-actions
	table.clear(post_log)
	res = bm:start_restore(0, ped, car, true, 20.0, cfg)
	assert_eq(res, "streaming", "distant abort test started")
	w.ents[car].model = 0xDEAD
	done, timed_out, ok_tp = bm:tick_restore(0.1, ped, car, true, 20.1)
	w.ents[car].model = 0x202
	w.ents[car].frozen = false
	assert_eq(done and not timed_out and not ok_tp, true, "abort result exact")
	assert_eq(#post_log, 0, "zero post-actions on abort/model mismatch")

	-- G. Distant settled success -> post-actions fire strictly AFTER settle (not on start!)
	table.clear(post_log)
	bm._slots["0"].x = 500.0
	w.ents[car].x = 0.0
	w.col_loaded = true
	res = bm:start_restore(0, ped, car, true, 30.0, cfg)
	assert_eq(res, "streaming", "distant settle test started")
	assert_eq(#post_log, 0, "zero post-actions while still streaming")
	bm:tick_restore(0.1, ped, car, true, 30.1)
	assert_eq(#post_log, 0, "zero post-actions before settle min ticks/time")
	done, timed_out, ok_tp = bm:tick_restore(0.1, ped, car, true, 30.2)
	assert_eq(done and not timed_out and ok_tp, true, "distant settled cleanly")
	assert_eq(#post_log, 8, "all 7 post-actions executed strictly on distant settle success")

	-- H. On-foot restore skips vehicle actions (repair & flip)
	cfg.bm_post_repair_vehicle = true
	cfg.bm_post_flip_upright = true
	table.clear(post_log)
	bm._slots["0"].x = 0.0
	w.ents[ped].x = 0.0
	res = bm:start_restore(0, ped, ped, false, 40.0, cfg)
	assert_eq(res, "instant", "on-foot instant restore ok")
	for i = 1, #post_log do
		assert_true(string.sub(post_log[i], 1, 7) ~= "repair:", "on-foot skips repair")
		assert_true(string.sub(post_log[i], 1, 5) ~= "flip:", "on-foot skips flip")
	end
end)

-- 13. ERROR.md 3.1: Engine health read-failure / i32-bit-pattern auto-detect + valid_mask never breaks engine!
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { rewind_mode = "player" } })
	local car = w.add_ent(50, 0xE001, true, 0.0, 0.0, 0.0)
	w.ents[car].body_hp = 950.0; w.ents[car].eng_hp = 900.0; w.ents[car].petrol_hp = 850.0; w.ents[car].eng_on = true

	-- Case A: engine + petrol reads fail -> VALID_ENG/VALID_PETROL unset -> NEVER write 0.0 or trigger SET_VEHICLE_FIXED!
	w.eng_hp_mode = "error"; w.petrol_hp_mode = "error"
	rw:record_tick(100, 0.033, 1, nil, car, true, false, false)
	rw:record_tick(133, 0.033, 1, nil, car, true, false, false)
	local sp_a = {}
	assert_eq(rb:find_sparse_at_or_before(0, 0, 1, 133, sp_a), true, "sparse row written")
	assert_eq(bit32.band(sp_a.valid_mask, RingBuf.VALID_ENG), 0, "VALID_ENG == 0 on failed read")
	assert_eq(bit32.band(sp_a.valid_mask, RingBuf.VALID_PETROL), 0, "VALID_PETROL == 0 on failed read")
	assert_eq(bit32.band(sp_a.valid_mask, RingBuf.VALID_BODY), RingBuf.VALID_BODY, "VALID_BODY == 1")
	w.reset_calls()
	rw:enter(133, 1, car, true)
	rw:tick(0.033, 1.0, 1000)
	assert_eq(w.count(H.SET_VEHICLE_ENGINE_HEALTH, car), 0, "failed engine read NEVER calls SET_VEHICLE_ENGINE_HEALTH(0.0)")
	assert_eq(w.count(H.SET_VEHICLE_FIXED, car), 0, "failed engine read NEVER falsely triggers SET_VEHICLE_FIXED")
	assert_near(w.ents[car].eng_hp, 900.0, 1e-4, "engine hp untouched")
	rw:exit(false)

	-- Case B: GET_VEHICLE_ENGINE_HEALTH & PETROL return integer 900/850 bit-pattern (denormal ~1e-42 when read as f32!)
	-- Reset dynamic native circuit-breaker faults after Case A's injected read errors.
	Natives.reset_native_faults()
	rb:clear_all()
	Natives.cal.eng_hp_is_int = nil; Natives.cal.petrol_hp_is_int = nil
	w.eng_hp_mode = "i32_bits"; w.petrol_hp_mode = "i32_bits"
	rw:record_tick(200, 0.033, 2, nil, car, true, false, false)
	assert_eq(Natives.cal.eng_hp_is_int, true, "auto-detected eng_hp_is_int=true from denormal")
	assert_eq(Natives.cal.petrol_hp_is_int, true, "auto-detected petrol_hp_is_int=true from denormal")
	w.ents[car].eng_hp = 120.0; w.ents[car].eng_on = false
	rw:record_tick(450, 0.033, 2, nil, car, true, false, false)
	rw:enter(450, 2, car, true)
	rw:tick(0.250, 1.0, 1000) -- rewind to t=200
	assert_near(w.ents[car].eng_hp, 900.0, 1e-4, "engine hp restored to 900.0 (not 1.4e-42!)")
	assert_near(w.ents[car].petrol_hp, 850.0, 1e-4, "petrol hp restored to 850.0")
	assert_eq(w.ents[car].eng_on, true, "running engine state restored")
	rw:exit(false)
	Natives.cal.eng_hp_is_int = nil; Natives.cal.petrol_hp_is_int = nil
end)

-- 14. ERROR.md 3.1: BeamNG-style detached door fly-back + re-attach + alpha hide + surviving damage preserved
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local function to_hex(h: string): string
		local out = {}
		for i = 1, #h do out[i] = string.format("%02x", string.byte(h, i)) end
		return table.concat(out)
	end
	local cfg = { rewind_mode = "world", world_stream_enabled = true, world_max_entities = 32, world_scan_radius = 85.0 }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg })

	local car = w.add_ent(60, 0xF001, true, 0.0, 0.0, 0.0)
	local door_prop = w.add_ent(61, 0xD00D, false, 1.0, 0.0, 0.5)
	w.ents[car].body_hp = 820.0; w.ents[car].eng_hp = 910.0; w.ents[car].door_angles[0] = 0.0

	-- t=100, 133: intact car (no detached door yet)
	rw:record_tick(100, 0.033, 1, nil, car, true, false, false)
	rw:record_tick(133, 0.033, 1, nil, car, true, false, false)

	-- t=200: door 1 rips off + window 2 smashes + broken_off=1 + detached prop flying at (3,0,0.5) -> (9,0,0.5)
	w.ents[car].body_hp = 600.0
	w.ents[car].doors_broken[1] = true
	w.ents[car].windows_broken[2] = true
	w.ents[car].broken_off = 1
	w.ents[car].door_angles[0] = 0.65
	w.ents[door_prop].x = 3.0; w.ents[door_prop].vx = 18.0
	rw:record_tick(200, 0.033, 1, nil, car, true, false, false)
	-- Bridge delivers detached door prop!
	assert_eq(rw:on_world_entities({}, {}, { to_hex(door_prop) }, 1, car), 1, "detached door prop acquired")
	rw:record_tick(233, 0.033, 1, nil, car, true, false, false)
	w.ents[door_prop].x = 9.0; w.ents[door_prop].vx = 16.0
	rw:record_tick(266, 0.033, 1, nil, car, true, false, false)

	-- Enter rewind at t=266
	rw:enter(266, 1, car, true)
	-- Step back to t=250: door prop must fly smoothly backward toward car (visible, alpha=255!)
	rw:tick(0.016, 1.0, 1000)
	assert_eq(w.ents[door_prop].alpha, 255, "flying detached door prop stays visible mid-flight")
	assert_true(w.ents[door_prop].x > 3.0 and w.ents[door_prop].x < 9.0, "detached door prop interpolates back smoothly")
	assert_near(w.ents[car].door_angles[0], 0.65, 0.02, "door 0 hinge angle replayed smoothly")

	-- Step back past t_detach to t=133: intact door restored ONCE + surviving body_hp=820/eng_hp=910 preserved + prop hidden!
	w.reset_calls()
	rw:tick(0.117, 1.0, 1000)
	assert_eq(w.ents[car].fixed_count, 1, "SET_VEHICLE_FIXED fired once at detach boundary")
	assert_eq(w.ents[car].doors_broken[1], nil, "door 1 restored intact")
	assert_eq(w.ents[car].windows_broken[2], nil, "window 2 restored intact")
	assert_near(w.ents[car].body_hp, 820.0, 1e-3, "surviving body_hp=820 preserved after fix")
	assert_near(w.ents[car].eng_hp, 910.0, 1e-3, "surviving eng_hp=910 preserved after fix")
	assert_near(w.ents[car].door_angles[0], 0.0, 0.05, "door 0 shut again at t=133")
	assert_eq(w.ents[door_prop].alpha, 0, "detached prop alpha-hidden at exact re-attach instant")

	-- Exit restores alpha=255 on prop cleanly!
	rw:exit(false)
	assert_eq(w.ents[door_prop].alpha, 255, "detached prop alpha reset to 255 on exit")
end)

-- 15. ERROR.md 3.2: player vs world rewind modes (clock + world entities + live switch)
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local function to_hex(h: string): string
		local out = {}
		for i = 1, #h do out[i] = string.format("%02x", string.byte(h, i)) end
		return table.concat(out)
	end
	local scans = 0
	local cfg = { rewind_mode = "player", world_stream_enabled = true, world_max_entities = 32, world_scan_radius = 85.0 }
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = cfg, on_world_scan = function() scans += 1 end })

	local pcar = w.add_ent(70, 0x1111, true, 0, 0, 0)
	local npc_ped = w.add_ent(71, 0x2222, false, 8, 0, 0)
	w.ents[npc_ped].vx = 2.5
	w.clock_h = 10; w.clock_m = 0
	rw:record_tick(100, 0.033, 1, nil, pcar, true, false, false)
	w.clock_h = 12; w.clock_m = 30
	rw:record_tick(133, 0.033, 1, nil, pcar, true, false, false)
	assert_eq(scans, 0, "player mode performs zero world scans")
	assert_eq(rw:on_world_entities({}, { to_hex(npc_ped) }, {}, 1, pcar), 0, "player mode ignores world_entities")
	w.reset_calls()
	rw:enter(133, 1, pcar, true)
	rw:tick(0.033, 1.0, 1000)
	assert_eq(w.clock_set_count, 0, "player mode does NOT rewind world clock")
	rw:exit(false)

	-- Switch to world mode: tracks ped + rewinds clock + restores ped exit velocity with is_veh=false!
	rb:clear_all()
	rw:set_mode("world")
	w.clock_h = 10; w.clock_m = 0
	rw:record_tick(200, 0.033, 2, nil, pcar, true, false, false)
	assert_eq(scans, 1, "world mode emits on_world_scan")
	assert_eq(rw:on_world_entities({}, { to_hex(npc_ped) }, {}, 1, pcar), 1, "world mode tracks nearby ped")
	rw:record_tick(233, 0.033, 2, nil, pcar, true, false, false)
	w.ents[npc_ped].x = 8.1; w.clock_h = 14; w.clock_m = 0
	rw:record_tick(266, 0.033, 2, nil, pcar, true, false, false)
	w.reset_calls()
	rw:enter(266, 2, pcar, true)
	rw:tick(0.033, 1.0, 1000) -- cursor = 233
	assert_true(w.clock_set_count >= 1, "world mode rewinds world clock")
	assert_eq(w.ents[npc_ped].ent_grav, false, "world ped rewound with kinematic_vel (no gravity)")
	assert_eq(w.ents[npc_ped].frozen, false, "world ped NOT frozen")
	-- Live switch world -> player mid-rewind restores mutated world ped immediately
	rw:set_mode("player")
	assert_eq(w.ents[npc_ped].ent_grav, true, "switching world -> player restores world ped gravity mid-rewind")
	assert_eq(w.ents[npc_ped].move_rate, 1.0, "switching world -> player clears world ped move rate")
	rw:exit(false)
end)

-- 16. Regression test (#12): passing Clock instance instead of clock_mod fails loudly!
with_world(function(_w)
	local rb = RingBuf.new(Clock.u32_diff)
	local ok_bad = pcall(function()
		Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock.new({ unit = "ms" }), ringbuf = rb, cfg = {} })
	end)
	assert_eq(ok_bad, false, "passing clock instance instead of module fails loudly at Rewind.new")
end)

-- 17. Fail-closed model_matches (#12): get_model error skips entity mutation during rewind
with_world(function(w)
	local rb = RingBuf.new(Clock.u32_diff)
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock, ringbuf = rb, cfg = { rewind_mode = "player" } })
	local car = w.add_ent(80, 0xABCD, true, 0, 0, 0)
	rw:record_tick(100, 0.033, 1, nil, car, true, false, false)
	w.ents[car].x = 5.0
	rw:record_tick(133, 0.033, 1, nil, car, true, false, false)
	rw:enter(133, 1, car, true)
	w.get_model_error[car] = true
	w.ents[car].x = 50.0
	assert_eq(rw:tick(0.033, 1.0, 1000), false, "get_model error fails closed returning false")
	assert_near(w.ents[car].x, 50.0, 1e-6, "car NOT moved when get_model failed")
	rw:force_cleanup()
end)

print(string.format("test_rewind_bm_ts PASS (%d assertions passed, %d failed)", passed, failed))
