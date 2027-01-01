--!nonstrict
-- tests/test_rewind_bm_ts.luau — Offline unit tests for unified rewind, timestop, and bookmark.
-- Covers Tenet-VI-style unified rewind invariants + Bookmark & TimeStop regression suites.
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

local function to_hex(h: string): string
	local out = table.create(#h)
	for i = 1, #h do
		out[i] = string.format("%02x", string.byte(h, i))
	end
	return table.concat(out)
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
		storage_set_mode = "ok",
		clock_hms_ok = true,
		clock_dmy_ok = true,
		clock_h = 12, clock_m = 30, clock_s = 15,
		clock_day = 5, clock_mon = 6, clock_yr = 2026,
		screen_faded_out = false,
		gameplay_cam_rendering = true,
		cam_x = 0.0, cam_y = -4.0, cam_z = 2.0,
		cam_rx = 0.0, cam_ry = 0.0, cam_rz = 0.0,
		cam_fov = 50.0,
		next_cam_id = 100,
		cams = {},
		wanted_level = 0,
		wanted_score = 0,
		max_wanted_level = 5,
		wanted_disabled = false,
		any_tyre_burst = false,
		tyre_burst = {},
		wheel_destroyed = {},
		eng_hp_mode = "f32",
		petrol_hp_mode = "f32",
		body_hp_error = false,
		get_model_error = {},
		ped_state = {},
		ped_weapons = {},
		ped_ammo = {},
		ped_owned = {},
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
		shocking_suppressed = 0,
		shocking_removed = 0,
		police_reports_cancelled = 0,
		cam_shake_stopped = 0,
		density = { veh = 1.0, rand_veh = 1.0, parked_veh = 1.0, ped = 1.0 },
		now_ms = 5000.0,
		logs = {},
		yield_count = 0,
		events = {},
		ignore_vel_while_frozen = false,
	}

	function w.add_ent(id: number, model_u32: number, is_veh: boolean, x: number, y: number, z: number, kind_override: string?)
		local h = make_handle(id)
		local kind = kind_override or (is_veh and "veh" or "ped")
		w.ents[h] = {
			exists = true,
			model = model_u32,
			is_veh = (kind == "veh"),
			kind = kind,
			x = x, y = y, z = z,
			rx = 0.0, ry = 0.0, rz = 0.0,
			heading = 0.0,
			vx = 0.0, vy = 0.0, vz = 0.0,
			wx = 0.0, wy = 0.0, wz = 0.0,
			fx = 0.0, fy = 1.0, fz = 0.0,
			frozen = false,
			invincible = false,
			blocking_events = false,
			col_enabled = true,
			grav_enabled = true,
			ent_grav = true,
			alpha = 255,
			steer_angle = 0.0,
			steer_bias = 0.0,
			move_rate = 1.0,
			eng_on = true,
			siren_on = false,
			alarm_on = false,
			lock_status = 0,
			undriveable = false,
			wheels_can_break = true,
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
			loosen_parts = 1.0,
			doors_broken = {},
			doors_damaged = {},
			door_angles = {},
			windows_broken = {},
			dead = false,
			broken = false,
			phys_on_unfreeze = nil,
			vehicle = nil,
			seat = -1,
			mut_calls = 0,
			fwd_speed_last = 0.0,
			fixed_count = 0,
			obj_fixed_count = 0,
			hidden_weapons = false,
		}
		return h
	end

	function w.reset_calls()
		table.clear(w.calls)
		table.clear(w.events)
		w.clock_set_count = 0
		w.load_scene_stop_count = 0
		w.shocking_suppressed = 0
		w.shocking_removed = 0
		w.police_reports_cancelled = 0
		w.cam_shake_stopped = 0
		w.yield_count = 0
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

	function w.first_idx(hash: string, ent: any?): number?
		for i = 1, #w.calls do
			local c = w.calls[i]
			if c.hash == hash and (ent == nil or c.args[1] == ent) then
				return i
			end
		end
		return nil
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
		perf = { now_ms = function() return w.now_ms end },
		log = function(msg: string) table.insert(w.logs, tostring(msg)) end,
		storage = {
			get = function(k: string) return w.storage[k] end,
			set = function(k: string, v: any)
				if w.storage_set_mode == "error" then error("storage quota exceeded")
				elseif w.storage_set_mode == "false" then return false end
				w.storage[k] = v
				return true
			end,
			remove = function(k: string) w.storage[k] = nil; return true end,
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
				elseif hash == H.GET_ENTITY_TYPE then
					if e == nil then return 0 end
					if e.kind == "ped" then return 1 elseif e.kind == "veh" then return 2 elseif e.kind == "obj" then return 3 end
					return 0
				elseif hash == H.IS_ENTITY_A_VEHICLE then
					return e ~= nil and e.kind == "veh"
				elseif hash == H.IS_ENTITY_A_PED then
					return e ~= nil and e.kind == "ped"
				elseif hash == H.IS_ENTITY_AN_OBJECT then
					return e ~= nil and e.kind == "obj"
				elseif hash == H.GET_ENTITY_MODEL then
					if w.get_model_error[args[1]] then error("get_model fail") end
					return e and e.model or 0
				elseif hash == H.IS_ENTITY_DEAD or hash == H.IS_PED_DEAD_OR_DYING then
					return e == nil or e.dead == true
				elseif hash == H.IS_SCREEN_FADED_OUT then
					return w.screen_faded_out
				elseif hash == H.IS_PED_RAGDOLL then
					return e ~= nil and e.ragdoll == true
				elseif hash == H.GET_ENTITY_COORDS then
					if e then return e.x, e.y, e.z end
					return 0, 0, 0
				elseif hash == H.SET_ENTITY_COORDS_NO_OFFSET then
					if w.fail_set_coords then error("set coords failed") end
					if e then e.x, e.y, e.z = args[2], args[3], args[4] end
					return nil
				elseif hash == H.SET_ENTITY_COORDS then
					if e then
						e.x, e.y, e.z = args[2], args[3], args[4]
						e.vehicle = nil
					end
					return nil
				elseif hash == H.GET_ENTITY_QUATERNION then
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
					if e then return e.fx, e.fy, e.fz end
					return 0.0, 1.0, 0.0
				elseif hash == H.SET_ENTITY_VELOCITY then
					if e and (not w.ignore_vel_while_frozen or not e.frozen) then
						e.vx, e.vy, e.vz = args[2], args[3], args[4]
					end
					return nil
				elseif hash == H.SET_ENTITY_ANGULAR_VELOCITY then
					if e and (not w.ignore_vel_while_frozen or not e.frozen) then
						e.wx, e.wy, e.wz = args[2], args[3], args[4]
					end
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
				elseif hash == H._IS_ENTITY_FROZEN then
					return e ~= nil and e.frozen == true
				elseif hash == H.SET_ENTITY_INVINCIBLE then
					if e then e.invincible = args[2] end
					return nil
				elseif hash == H.SET_BLOCKING_OF_NON_TEMPORARY_EVENTS then
					if e then e.blocking_events = args[2] end
					return nil
				elseif hash == H.SET_ENTITY_COMPLETELY_DISABLE_COLLISION then
					if e then e.col_enabled = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == H.SET_VEHICLE_GRAVITY then
					if e then e.grav_enabled = args[2]; e.mut_calls += 1 end
					return nil
				elseif hash == H.SET_VEHICLE_WHEELS_CAN_BREAK then
					if e then e.wheels_can_break = args[2] end
					return nil
				elseif hash == H.SET_VEHICLE_UNDRIVEABLE then
					if e then e.undriveable = args[2] end
					return nil
				elseif hash == H.STOP_ENTITY_FIRE then
					return nil
				elseif hash == H.STOP_FIRE_IN_RANGE then
					return nil
				elseif hash == H.REMOVE_DECALS_IN_RANGE then
					return nil
				elseif hash == H.RESURRECT_PED then
					if e then e.dead = false end
					return nil
				elseif hash == H.REVIVE_INJURED_PED then
					if e then e.dead = false end
					return nil
				elseif hash == H.CLEAR_PED_BLOOD_DAMAGE then
					return nil
				elseif hash == H.CLEAR_PED_TASKS_IMMEDIATELY then
					if e then e.ragdoll = false end
					return nil
				elseif hash == H.TASK_WANDER_STANDARD or hash == H.TASK_VEHICLE_DRIVE_WANDER then
					return nil
				elseif hash == H.SET_PED_INTO_VEHICLE then
					if e then
						e.vehicle = args[2]
						e.seat = args[3]
					end
					return nil
				elseif hash == H.GET_PED_IN_VEHICLE_SEAT then
					for h, pe in w.ents do
						if pe.kind == "ped" and pe.vehicle == args[1] and pe.seat == args[2] then
							return h
						end
					end
					return nil
				elseif hash == H.HAS_OBJECT_BEEN_BROKEN then
					return e ~= nil and e.broken == true
				elseif hash == H.FIX_OBJECT_FRAGMENT then
					if e then
						e.broken = false
						e.obj_fixed_count += 1
					end
					return nil
				elseif hash == H.SET_ACTIVATE_OBJECT_PHYSICS_AS_SOON_AS_IT_IS_UNFROZEN then
					if e then e.phys_on_unfreeze = args[2] end
					return nil
				elseif hash == H.SUPPRESS_SHOCKING_EVENTS_NEXT_FRAME then
					w.shocking_suppressed += 1
					return nil
				elseif hash == H.REMOVE_ALL_SHOCKING_EVENTS then
					w.shocking_removed += 1
					return nil
				elseif hash == H.CANCEL_ALL_POLICE_REPORTS then
					w.police_reports_cancelled += 1
					return nil
				elseif hash == H.SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME then
					w.density.veh = args[1]; return nil
				elseif hash == H.SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME then
					w.density.rand_veh = args[1]; return nil
				elseif hash == H.SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME then
					w.density.parked_veh = args[1]; return nil
				elseif hash == H.SET_PED_DENSITY_MULTIPLIER_THIS_FRAME then
					w.density.ped = args[1]; return nil
				elseif hash == H.STOP_GAMEPLAY_CAM_SHAKING then
					w.cam_shake_stopped += 1; return nil
				elseif hash == H.GET_PLAYER_WANTED_LEVEL then
					return w.wanted_level
				elseif hash == H.GET_WANTED_SCORE then
					return w.wanted_score
				elseif hash == H.GET_MAX_WANTED_LEVEL then
					return w.max_wanted_level
				elseif hash == H.SET_MAX_WANTED_LEVEL then
					w.max_wanted_level = args[1]; return nil
				elseif hash == H._SET_DISABLE_PLAYER_WANTED_LEVEL then
					w.wanted_disabled = args[2]; return nil
				elseif hash == H.CLEAR_PLAYER_WANTED_LEVEL then
					w.wanted_level = 0; return nil
				elseif hash == H.VI_RAISE_PLAYER_WANTED_LEVEL then
					w.wanted_level = args[2]; return nil
				elseif hash == H.GET_CURRENT_PED_WEAPON then
					local wep = w.ped_weapons[args[1]] or 0
					buffer.writeu32(args[2], 0, wep)
					return wep ~= 0
				elseif hash == H.HAS_PED_GOT_WEAPON then
					local owned = w.ped_owned[args[1]]
					if owned == nil then return true end
					return owned[args[2]] == true
				elseif hash == H.SET_CURRENT_PED_WEAPON then
					w.ped_weapons[args[1]] = args[2]
					if e then e.hidden_weapons = false end
					return nil
				elseif hash == H._HIDE_PED_WEAPONS then
					w.ped_weapons[args[1]] = 0
					if e then e.hidden_weapons = true end
					return nil
				elseif hash == H.GET_PED_AMMO_BY_TYPE then
					local am = w.ped_ammo[args[1]]
					return (am and am[args[2]]) or 0
				elseif hash == H.SET_PED_AMMO_BY_TYPE then
					if w.ped_ammo[args[1]] == nil then w.ped_ammo[args[1]] = {} end
					w.ped_ammo[args[1]][args[2]] = args[3]
					return nil
				elseif hash == H.GET_FINAL_RENDERED_CAM_COORD or hash == H.GET_GAMEPLAY_CAM_COORD then
					return w.cam_x, w.cam_y, w.cam_z
				elseif hash == H.GET_FINAL_RENDERED_CAM_ROT or hash == H.GET_GAMEPLAY_CAM_ROT then
					return w.cam_rx, w.cam_ry, w.cam_rz
				elseif hash == H.GET_FINAL_RENDERED_CAM_FOV then
					return w.cam_fov
				elseif hash == H.IS_GAMEPLAY_CAM_RENDERING then
					return w.gameplay_cam_rendering
				elseif hash == H.CREATE_CAMERA then
					local id = w.next_cam_id
					w.next_cam_id += 1
					w.cams[id] = { active = false, x = 0, y = 0, z = 0, rx = 0, ry = 0, rz = 0, fov = 50, near = 0.1 }
					return id
				elseif hash == H.DESTROY_CAM then
					w.cams[args[1]] = nil; return nil
				elseif hash == H.SET_CAM_ACTIVE then
					if w.cams[args[1]] then w.cams[args[1]].active = args[2] end
					return nil
				elseif hash == H.SET_CAM_COORD then
					if w.cams[args[1]] then w.cams[args[1]].x, w.cams[args[1]].y, w.cams[args[1]].z = args[2], args[3], args[4] end
					return nil
				elseif hash == H.SET_CAM_ROT then
					if w.cams[args[1]] then w.cams[args[1]].rx, w.cams[args[1]].ry, w.cams[args[1]].rz = args[2], args[3], args[4] end
					return nil
				elseif hash == H.SET_CAM_FOV then
					if w.cams[args[1]] then w.cams[args[1]].fov = args[2] end
					return nil
				elseif hash == H.SET_CAM_NEAR_CLIP then
					if w.cams[args[1]] then w.cams[args[1]].near = args[2] end
					return nil
				elseif hash == H.RENDER_SCRIPT_CAMS then
					return nil
				elseif hash == H.GET_IS_VEHICLE_ENGINE_RUNNING then
					return e ~= nil and e.eng_on == true
				elseif hash == H.SET_VEHICLE_ENGINE_ON then
					if e then e.eng_on = args[2] end
					return nil
				elseif hash == H.IS_VEHICLE_SIREN_ON then
					return e ~= nil and e.siren_on == true
				elseif hash == H.SET_VEHICLE_SIREN then
					if e then e.siren_on = args[2] end
					return nil
				elseif hash == H.IS_VEHICLE_ALARM_ACTIVATED then
					return e ~= nil and e.alarm_on == true
				elseif hash == H.SET_VEHICLE_ALARM then
					if e then e.alarm_on = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_DOOR_LOCK_STATUS then
					return e and e.lock_status or 0
				elseif hash == H.SET_VEHICLE_DOORS_LOCKED then
					if e then e.lock_status = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_PETROL_TANK_HEALTH then
					if w.petrol_hp_mode == "error" then error("petrol read fail") end
					local pv = e and e.petrol_hp or 1000.0
					if w.petrol_hp_mode == "i32_bits" then
						if sig == "h->i32" then return math.floor(pv) end
						local tmp = buffer.create(4); buffer.writei32(tmp, 0, math.floor(pv)); return buffer.readf32(tmp, 0)
					end
					return pv
				elseif hash == H.SET_VEHICLE_PETROL_TANK_HEALTH then
					if e then e.petrol_hp = args[2] end
					return nil
				elseif hash == H.GET_VEHICLE_DIRT_LEVEL then
					return e and e.dirt or 0.0
				elseif hash == H.SET_VEHICLE_DIRT_LEVEL then
					if e then e.dirt = args[2] end
					return nil
				elseif hash == H.GET_NUMBER_OF_VEHICLE_DOORS then
					return 6
				elseif hash == H.IS_VEHICLE_DOOR_BROKEN then
					return e ~= nil and e.doors_broken[args[2]] == true
				elseif hash == H.IS_VEHICLE_DOOR_DAMAGED then
					return e ~= nil and e.doors_damaged[args[2]] == true
				elseif hash == H.GET_VEHICLE_DOOR_ANGLE_RATIO then
					return (e and e.door_angles[args[2]]) or 0.0
				elseif hash == H.SET_VEHICLE_DOOR_BROKEN then
					if e then e.doors_broken[args[2]] = true end
					return nil
				elseif hash == H.SET_VEHICLE_DOOR_SHUT then
					if e then e.door_angles[args[2]] = 0.0 end
					return nil
				elseif hash == H.SET_VEHICLE_DOOR_CONTROL then
					if e then e.door_angles[args[2]] = args[4] end
					return nil
				elseif hash == H.ARE_ALL_VEHICLE_WINDOWS_INTACT then
					if e == nil then return true end
					for _, broken in pairs(e.windows_broken) do if broken then return false end end
					return true
				elseif hash == H.IS_VEHICLE_WINDOW_INTACT then
					return e == nil or e.windows_broken[args[2]] ~= true
				elseif hash == H.SMASH_VEHICLE_WINDOW then
					if e then e.windows_broken[args[2]] = true end
					return nil
				elseif hash == H.ARE_ALL_VEHICLE_BUMPERS_INTACT then
					return e == nil or e.bumpers_intact ~= false
				elseif hash == H.GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS then
					return e and e.broken_off or 0
				elseif hash == H.GET_VEHICLE_NUM_OF_BROKEN_LOOSEN_PARTS then
					return e and e.loosen_parts or 1.0
				elseif hash == H.IS_VEHICLE_WHEEL_DESTROYED then
					return w.wheel_destroyed[args[1]] ~= nil and w.wheel_destroyed[args[1]][args[2]] == true
				elseif hash == H.SET_VEHICLE_FIXED then
					if e then
						e.fixed_count += 1
						local peak = math.max(e.body_hp, e.eng_hp, e.petrol_hp)
						local sc = (peak > 2.0) and 1000.0 or 1.0
						e.body_hp, e.eng_hp, e.petrol_hp = sc, sc, sc
						e.bumpers_intact, e.broken_off, e.loosen_parts = true, 0, 1.0
						table.clear(e.doors_broken); table.clear(e.doors_damaged); table.clear(e.door_angles); table.clear(e.windows_broken)
						w.tyre_burst[args[1]] = nil; w.wheel_destroyed[args[1]] = nil
					end
					return nil
				elseif hash == H.SET_VEHICLE_TYRE_BURST then
					if w.tyre_burst[args[1]] == nil then w.tyre_burst[args[1]] = {} end
					w.tyre_burst[args[1]][args[2]] = true
					return nil
				elseif hash == H.SET_VEHICLE_TYRE_FIXED then
					if w.tyre_burst[args[1]] then w.tyre_burst[args[1]][args[2]] = nil end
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
				elseif hash == H.GET_INTERIOR_FROM_ENTITY then
					return e and e.interior or 0
				elseif hash == H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD then
					local pz = args[3]
					if pz > 20.0 then
						if w.ground_high_ok then buffer.writef32(args[4], 0, w.ground_high_z); return true end
						return false
					end
					if w.ground_local_ok then buffer.writef32(args[4], 0, w.ground_local_z); return true end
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
				elseif hash == H.SET_CLOCK_DATE then
					w.clock_set_count += 1; return nil
				elseif hash == H.SET_CLOCK_TIME then
					w.clock_h, w.clock_m, w.clock_s = args[1], args[2], args[3]
					w.clock_set_count += 1; return nil
				elseif hash == H.PAUSE_CLOCK then
					w.clock_paused = args[1]; return nil
				elseif hash == H.SET_TIME_SCALE then
					w.time_scale = args[1]; return nil
				elseif hash == H.HAS_COLLISION_LOADED_AROUND_ENTITY then
					return w.col_loaded
				elseif hash == H.NEW_LOAD_SCENE_START_SPHERE then
					return w.load_scene_ok
				elseif hash == H.NEW_LOAD_SCENE_STOP then
					w.load_scene_stop_count += 1; return nil
				elseif hash == H.GET_GAMEPLAY_CAM_RELATIVE_HEADING or hash == H.GET_GAMEPLAY_CAM_RELATIVE_PITCH then
					return 0.0
				elseif hash == H.GET_VEHICLE_PED_IS_USING then
					local ps = w.ped_state[args[1]]
					if ps then return if args[2] then ps.veh_last else ps.veh_cur end
					return e and e.vehicle or nil
				elseif hash == H.GET_VEHICLE_PED_IS_ENTERING then
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_ent or nil
				elseif hash == H.GET_PED_LAST_VEHICLE_ALT then
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_alt or nil
				elseif hash == H.IS_PED_IN_ANY_VEHICLE then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.in_any == true
				elseif hash == H.IS_PED_EXITING_TRANSPORT then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.exiting == args[2]
				elseif hash == H.IS_PED_ENTERING_TRANSPORT then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.entering == args[2]
				elseif hash == H.IS_PED_JUMPING_OUT_OF_VEHICLE then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.jumping == true
				elseif hash == H.TASK_LEAVE_ANY_VEHICLE then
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
	Natives.cal.rot_is_deg = false
	Natives.cal.heading_is_deg = false
	Natives.cal.rotvel_is_angular = true
	Natives.cal.col_disable_arg = false
	Natives.cal.vel_set_mode = "entity_vel"
	Natives.cal.rewind_wheel_spin_ok = true
	Natives.cal.eng_hp_is_int = nil
	Natives.cal.petrol_hp_is_int = nil
	Natives.reset_native_faults()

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

-- ============================================================================
-- UNIFIED REWIND TESTS (T1 - T10)
-- ============================================================================

-- T1: Unified constructor (clock optional, no dual-mode API, HUD stats & speed controls)
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	assert_eq(rw.get_mode, nil, "no get_mode dual-mode API")
	assert_eq(rw.set_mode, nil, "no set_mode dual-mode API")
	assert_eq(rw:is_rewinding(), false, "initially not rewinding")
	assert_near(rw:get_clock_s(), 0.0, 1e-9, "initial clock 0")
	assert_eq(rw:set_speed_idx(4), 4.0, "speed idx 4 -> 4.0x")
	assert_eq(rw:step_speed(-1), 2.0, "step_speed -1 -> 2.0x")
	assert_eq(rw:get_speed_idx(), 3, "speed idx is 3")
	assert_near(rw:get_speed_mult(), 2.0, 1e-9, "speed mult 2.0")
	local st = rw:get_hud_stats()
	assert_eq(st.rewinding, false, "hud stats rewinding=false")
	assert_near(st.horizon_s, 15.0, 1e-6, "hud stats horizon_s=15")

	-- Passing clock instance also succeeds (no longer throws)
	local rw2 = Rewind.new({ natives = Natives, math3d = Math3d, clock = Clock.new({ unit = "ms" }), ringbuf = tl, cfg = {} })
	assert_true(rw2 ~= nil, "clock instance accepted gracefully")

	-- Invalid player fails enter cleanly
	local ok_e, err_e = rw:enter(1, nil, nil, false)
	assert_eq(ok_e, false, "enter nil player fails")
	assert_eq(err_e, "invalid_player", "explicit invalid_player error")
	local _ = w
end)

-- T2: Capture guards (invalid/dead/faded/player change/discont/bm_jump/teleport > 100 m) + dt clamp + frozen_bound
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local p1 = w.add_ent(1, 0x101, false, 0, 0, 0)
	local p2 = w.add_ent(2, 0x102, false, 0, 0, 0)

	-- dt clamped to 0.1
	assert_eq(rw:record_tick(0.5, 1, p1, p1, false, false, false, false), true, "record p1 tick 1")
	assert_near(rw:get_clock_s(), 0.1, 1e-6, "dt clamped to 0.1 s")
	assert_eq(rw:record_tick(0.05, 1, p1, p1, false, false, false, false), true, "record p1 tick 2")
	local ps = tl:counts()
	assert_eq(ps, 2, "2 player samples recorded")

	-- frozen_bound does NOT reset history
	rw:record_tick(0.05, 1, p1, p1, false, false, false, true)
	assert_eq((tl:counts()), 3, "frozen_bound keeps history intact")

	-- discont resets history
	rw:record_tick(0.05, 2, p1, p1, false, true, false, false)
	assert_eq((tl:counts()), 1, "discont resets history and records fresh sample")

	-- bm_jump resets history
	rw:record_tick(0.05, 2, p1, p1, false, false, false, false)
	assert_eq((tl:counts()), 2, "2 samples before bm_jump")
	rw:record_tick(0.05, 3, p1, p1, false, false, true, false)
	assert_eq((tl:counts()), 1, "bm_jump resets history")

	-- teleport > 100 m resets history
	w.ents[p1].x = 150.0
	rw:record_tick(0.05, 3, p1, p1, false, false, false, false)
	assert_eq((tl:counts()), 1, "teleport >100 m resets history")

	-- player entity changed resets history
	rw:record_tick(0.05, 3, p2, p2, false, false, false, false)
	assert_eq(tl:has(p1), false, "old player track cleared on entity change")
	assert_eq(tl:has(p2), true, "new player track started")

	-- screen faded out resets history and returns false
	w.screen_faded_out = true
	assert_eq(rw:record_tick(0.05, 3, p2, p2, false, false, false, false), false, "faded out returns false")
	assert_eq((tl:counts()), 0, "faded out clears history")
	w.screen_faded_out = false

	-- dead player resets history and blocks enter (no post-death rewind!)
	rw:record_tick(0.1, 4, p2, p2, false, false, false, false)
	rw:record_tick(0.1, 4, p2, p2, false, false, false, false)
	rw:record_tick(0.1, 4, p2, p2, false, false, false, false)
	w.ents[p2].dead = true
	local ok_dead, err_dead = rw:enter(4, p2, p2, false)
	assert_eq(ok_dead, false, "enter dead player rejected")
	assert_eq(err_dead, "player_dead", "explicit player_dead error")
	assert_eq(rw:record_tick(0.05, 4, p2, p2, false, false, false, false), false, "dead player record returns false")
	assert_eq((tl:counts()), 0, "dead player resets history")
end)

-- T3: World scan cadence, handle decoding, type check, object priority, wheels_can_break(false), 3-pass budgets
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local scans = {}
	local rw = Rewind.new({
		natives = Natives, math3d = Math3d, ringbuf = tl,
		cfg = { world_max_entities = 2, world_scan_radius = 120.0 },
		on_world_scan = function(seq, px, py, pz, r, mv, mp, mo)
			table.insert(scans, { seq = seq, px = px, py = py, pz = pz, r = r, mv = mv, mp = mp, mo = mo })
		end,
	})
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local pveh = w.add_ent(2, 0x201, true, 0, 0, 0)
	w.ents[ped].vehicle = pveh
	local v_near = w.add_ent(3, 0x202, true, 10, 0, 0)
	local v_far = w.add_ent(4, 0x203, true, 120, 0, 0)
	local v_mid = w.add_ent(5, 0x204, true, 60, 0, 0)
	local obj_static = w.add_ent(6, 0x301, false, 5, 0, 0, "obj")
	local obj_moving = w.add_ent(7, 0x302, false, 20, 0, 0, "obj")
	w.ents[obj_moving].vx = 3.0
	local obj_broken = w.add_ent(8, 0x303, false, 30, 0, 0, "obj")
	w.ents[obj_broken].broken = true

	-- First tick triggers scan #1
	rw:record_tick(0.1, 1, ped, pveh, true, false, false, false)
	assert_eq(#scans, 1, "scan fired on first tick without world_stream_enabled")
	assert_eq(w.ents[pveh].wheels_can_break, false, "player veh wheels_can_break set false")

	-- Not before 0.4 s after first scan (at t=0.1 -> next scan due at t=0.5)
	rw:record_tick(0.1, 1, ped, pveh, true, false, false, false) -- t=0.2
	rw:record_tick(0.1, 1, ped, pveh, true, false, false, false) -- t=0.3
	rw:record_tick(0.1, 1, ped, pveh, true, false, false, false) -- t=0.4
	assert_eq(#scans, 1, "scan throttled before 0.4 s elapsed")
	rw:record_tick(0.1, 1, ped, pveh, true, false, false, false) -- t=0.5
	assert_eq(#scans, 2, "scan fired again at +0.4 s")

	-- Feed mixed hex/raw handles, wrong type (ped in veh list), player & pveh (must skip!)
	local added = rw:on_world_entities(
		{ to_hex(ped), pveh, to_hex(v_far), v_near, to_hex(v_mid) },
		{ to_hex(v_near) }, -- wrong entity type in ped list
		{ to_hex(obj_static), to_hex(obj_moving), obj_broken },
		1, ped
	)
	-- max_n=2 per kind: picks v_near + v_mid (nearest), obj_moving + obj_broken (prioritized over static!), 0 peds (wrong type)
	assert_eq(added, 4, "2 nearest veh + 2 prioritized objs ingested")
	assert_eq(w.ents[v_near].wheels_can_break, false, "tracked veh wheels_can_break set false")
	assert_eq(w.count(H.SET_VEHICLE_WHEELS_CAN_BREAK, v_near), 1, "wheels_can_break called once")

	-- Re-ingesting same vehicles does not call SET_VEHICLE_WHEELS_CAN_BREAK again
	rw:on_world_entities({ v_near }, {}, {}, 2, ped)
	assert_eq(w.count(H.SET_VEHICLE_WHEELS_CAN_BREAK, v_near), 1, "wheels_can_break still called once")

	-- Advance 0.5 s in 0.05 s steps: obj_moving & obj_broken & v_near sampled frequently, v_mid at 0.12 s
	for _ = 1, 10 do
		w.ents[obj_moving].x += 0.15
		rw:record_tick(0.05, 1, ped, pveh, true, false, false, false)
	end
	assert_true(tl:has(v_near), "v_near tracked in timeline")
	assert_true(tl:has(v_mid), "v_mid tracked in timeline")
	assert_true(tl:has(obj_moving), "obj_moving prioritized and tracked")
	assert_true(tl:has(obj_broken), "obj_broken prioritized and tracked")
	assert_eq(tl:has(obj_static), false, "obj_static skipped behind priority objs")
	assert_eq(tl:has(v_far), false, "v_far skipped behind nearer vehs")
end)

-- T4: Enter validation, vehicle-first ordering, game_frozen preservation, mute deaf peds
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local npc = w.add_ent(2, 0x102, false, 5, 0, 0)
	local car = w.add_ent(3, 0x201, true, 10, 0, 0)
	local prop = w.add_ent(4, 0x301, false, 12, 0, 0, "obj")
	w.ents[prop].frozen = true -- mission-frozen prop!

	rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	local ok_short, err_short = rw:enter(1, ped, ped, false)
	assert_eq(ok_short, false, "enter < 0.2 s span rejected")
	assert_eq(err_short, "insufficient_history", "explicit insufficient_history error")

	rw:on_world_entities({ car }, { npc }, { prop }, 1, ped)
	for _ = 1, 5 do
		rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	end
	w.reset_calls()
	local ok_en, err_en = rw:enter(1, ped, ped, false)
	assert_eq(ok_en, true, "enter ok >= 0.2 s span")
	assert_eq(err_en, nil, "no enter error")
	assert_eq(w.ents[ped].invincible, true, "player made invincible on enter")
	assert_eq(w.ents[npc].blocking_events, true, "living NPC muted on enter")
	assert_eq(w.ents[ped].blocking_events, false, "player NOT muted on enter")

	-- Verify ordering: vehicles -> objects -> peds via first tick call sequence
	w.reset_calls()
	local ok_t, err_t = rw:tick(0.05, 1.0)
	assert_eq(ok_t, true, "tick ok")
	assert_eq(err_t, nil, "no tick error")
	local i_car = w.first_idx(H.SET_ENTITY_COORDS_NO_OFFSET, car)
	local i_prop = w.first_idx(H.SET_ENTITY_COORDS_NO_OFFSET, prop)
	local i_ped = w.first_idx(H.SET_ENTITY_COORDS_NO_OFFSET, ped)
	assert_true(i_car ~= nil and i_prop ~= nil and i_ped ~= nil, "all entity kinds positioned")
	assert_true(i_car < i_prop and i_prop < i_ped, "vehicles positioned BEFORE objects BEFORE peds")

	-- Exit leaves game_frozen prop frozen!
	rw:exit(false, nil, true)
	assert_eq(w.ents[prop].frozen, true, "game_frozen prop NOT thawed on exit")
	assert_eq(w.ents[car].frozen, false, "non-game_frozen car thawed on exit")
	assert_eq(w.ents[ped].invincible, false, "player invincibility cleared on exit")
	rw:post_exit_step(0.45)
	assert_eq(w.ents[npc].blocking_events, false, "NPC unmuted after 0.4 s post-exit")
end)

-- T5: Speed unclamped, world slow/suppress/density/camshake, stride + flush, fail-closed player vs NPC skip, ped<->veh dynamic mover
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local car = w.add_ent(2, 0x201, true, 0, 0, 0)
	local far_car = w.add_ent(3, 0x202, true, 160, 0, 0)
	local dead_npc = w.add_ent(4, 0x102, false, 8, 0, 0)

	rw:on_world_entities({ car, far_car }, { dead_npc }, {}, 1, ped)
	for i = 0, 10 do
		local x = i * 1.0
		w.ents[far_car].x = 160.0 + i * 1.0
		if i >= 5 then
			w.ents[ped].vehicle = car
			w.ents[car].x = x
			w.ents[ped].x = x
			rw:record_tick(0.1, 1, ped, car, true, false, false, false)
		else
			w.ents[ped].vehicle = nil
			w.ents[ped].x = x
			w.ents[car].x = x
			rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
		end
	end

	rw:enter(1, ped, car, true)
	assert_eq(rw.self_is_veh, true, "entered in vehicle")
	assert_eq(rw.self_mover, car, "self_mover is car")

	-- speed_mult = 4.0 (NO [0.25, 2.5] clamp!) moves cursor by 0.4 s
	local ok_t, err_t = rw:tick(0.1, 4.0)
	assert_eq(ok_t, true, "tick 4.0x ok")
	assert_eq(err_t, nil, "no error")
	assert_near(rw:get_cursor_age_s(), 0.4, 1e-4, "cursor moved 0.4 s at 4.0x (unclamped)")
	assert_near(w.time_scale, 0.1, 1e-6, "SET_TIME_SCALE(0.1) applied during rewind")
	assert_eq(w.shocking_suppressed, 1, "shocking events suppressed")
	assert_near(w.density.veh, 0.0, 1e-6, "veh density 0")
	assert_near(w.density.rand_veh, 0.0, 1e-6, "rand veh density 0")
	assert_near(w.density.parked_veh, 0.0, 1e-6, "parked veh density 0")
	assert_near(w.density.ped, 0.0, 1e-6, "ped density 0")
	assert_eq(w.cam_shake_stopped, 1, "cam shake stopped")

	-- Remove NPC mid-rewind: tick continues safely!
	w.ents[dead_npc].exists = false
	-- Cross vehicle -> on-foot boundary (cursor moves back 0.4 s to age 0.8 s, where ped is on foot!)
	local ok_t2 = rw:tick(0.1, 4.0)
	assert_eq(ok_t2, true, "vanished NPC skipped and ped->veh->ped boundary did NOT abort")
	assert_eq(rw.self_is_veh, false, "self_is_veh updated dynamically to false")
	assert_eq(rw.self_mover, ped, "self_mover updated dynamically to ped")

	-- Exit flushes far_car even if strided on last tick
	rw:exit(false, nil, true)
	assert_near(w.ents[far_car].x, 162.0, 0.25, "far_car flushed to exact t_cursor on exit (all=true)")

	-- Re-enter and simulate player model mismatch -> fail-closed (false, reason)!
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
	rw:enter(1, ped, ped, false)
	w.ents[ped].model = 0xBAD
	local ok_bad, err_bad = rw:tick(0.05, 1.0)
	assert_eq(ok_bad, false, "player model mismatch returns false")
	assert_true(err_bad ~= nil, "player model mismatch returns explicit reason")
	rw:force_cleanup()
end)

-- T6: Vehicle 0..1 health scale, inverted loosen_parts, eager live.damage, re-break pre-existing damage, i32 bits safety, door diff
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local car = w.add_ent(2, 0x201, true, 0, 0, 0)
	w.ents[ped].vehicle = car

	-- 0..1 GTA VI health scale with pre-existing burst tyre 3, broken door 1, smashed window 2
	w.ents[car].body_hp = 0.80
	w.ents[car].eng_hp = 0.90
	w.ents[car].petrol_hp = 0.95
	w.ents[car].dirt = 4.0
	w.ents[car].loosen_parts = 1.0
	w.ents[car].broken_off = 0
	w.ents[car].door_angles[0] = 0.0
	w.any_tyre_burst = true
	w.tyre_burst[car] = { [3] = true }
	w.ents[car].doors_broken[1] = true
	w.ents[car].windows_broken[2] = true
	for _ = 1, 4 do
		rw:record_tick(0.1, 1, ped, car, true, false, false, false)
	end

	-- Crash at t=0.5: loosen_parts drops 1.0 -> 0.4, body drops to 0.3, new door 0 opened & tyre 0 burst
	w.ents[car].body_hp = 0.30
	w.ents[car].eng_hp = 0.20
	w.ents[car].loosen_parts = 0.4
	w.ents[car].broken_off = 1
	w.tyre_burst[car][0] = true
	w.ents[car].doors_broken[0] = true
	w.ents[car].door_angles[0] = 0.5
	rw:record_tick(0.1, 1, ped, car, true, false, false, false)

	rw:enter(1, ped, car, true)
	w.reset_calls()
	rw:tick(0.3, 1.0) -- rewind to t=0.2 (0..1 scale, loosen_parts=1.0 -> whole repair!)
	assert_eq(w.ents[car].fixed_count, 1, "SET_VEHICLE_FIXED fired once on loosen_parts drop")
	assert_true(w.count(H.STOP_ENTITY_FIRE, car) >= 1, "STOP_ENTITY_FIRE called on repair")
	local stop_fire_call = w.last_call(H.STOP_ENTITY_FIRE, car)
	assert_eq(stop_fire_call.args[2], true, "STOP_ENTITY_FIRE p1=true")
	assert_eq(stop_fire_call.args[3], true, "STOP_ENTITY_FIRE p2=true")
	assert_true(w.count(H.STOP_FIRE_IN_RANGE) == 1, "deduped STOP_FIRE_IN_RANGE(15m) called once")
	assert_eq(w.tyre_burst[car][3], true, "pre-existing burst tyre 3 re-burst")
	assert_eq(w.tyre_burst[car][0], nil, "new burst tyre 0 healed")
	assert_eq(w.ents[car].doors_broken[1], true, "pre-existing broken door 1 re-broken")
	assert_eq(w.ents[car].doors_broken[0], nil, "new broken door 0 healed")
	assert_eq(w.ents[car].windows_broken[2], true, "pre-existing broken window 2 re-smashed")
	assert_near(w.ents[car].body_hp, 0.80, 1e-3, "0..1 body_hp restored to 0.80")
	assert_near(w.ents[car].dirt, 4.0, 1e-3, "dirt level restored")

	-- Next tick must NOT re-trigger SET_VEHICLE_FIXED (eager live.damage update!)
	rw:tick(0.05, 1.0)
	assert_eq(w.ents[car].fixed_count, 1, "eager live.damage prevents duplicate SET_VEHICLE_FIXED")
	rw:exit(false, nil, true)

	-- Int-bit denormal auto-detect + failed read safety
	Natives.reset_native_faults()
	Natives.cal.eng_hp_is_int = nil
	Natives.cal.petrol_hp_is_int = nil
	w.eng_hp_mode = "error"
	w.petrol_hp_mode = "error"
	w.ents[car].eng_hp = 900.0
	w.ents[car].body_hp = 950.0
	rw:record_tick(0.1, 1, ped, car, true, true, false, false)
	rw:record_tick(0.1, 1, ped, car, true, false, false, false)
	rw:record_tick(0.1, 1, ped, car, true, false, false, false)
	w.reset_calls()
	rw:enter(1, ped, car, true)
	rw:tick(0.1, 1.0)
	assert_eq(w.count(H.SET_VEHICLE_ENGINE_HEALTH, car), 0, "failed engine read never writes 0.0")
	assert_near(w.ents[car].eng_hp, 900.0, 1e-3, "engine hp untouched on read failure")
	rw:exit(false, nil, true)

	Natives.reset_native_faults()
	w.eng_hp_mode = "i32_bits"
	w.petrol_hp_mode = "i32_bits"
	w.ents[car].eng_hp = 850.0
	w.ents[car].petrol_hp = 800.0
	rw:record_tick(0.1, 1, ped, car, true, true, false, false)
	assert_eq(Natives.cal.eng_hp_is_int, true, "auto-detected eng_hp_is_int=true")
	assert_eq(Natives.cal.petrol_hp_is_int, true, "auto-detected petrol_hp_is_int=true")

	-- harder_before + door hinge < 0.03 skip / shut / control
	w.eng_hp_mode = "f32"
	w.petrol_hp_mode = "f32"
	w.any_tyre_burst = false
	table.clear(w.ents[car].doors_broken)
	table.clear(w.ents[car].windows_broken)
	w.ents[car].broken_off = 0
	w.ents[car].loosen_parts = 1.0
	w.ents[car].body_hp = 1000.0
	w.ents[car].eng_hp = 1000.0
	w.ents[car].petrol_hp = 1000.0
	w.ents[car].door_angles[0] = 0.0
	rw:record_tick(0.1, 2, ped, car, true, true, false, false) -- t_0: clean 1000
	w.ents[car].body_hp = 750.0
	w.ents[car].door_angles[0] = 0.6
	rw:record_tick(0.1, 2, ped, car, true, false, false, false) -- t_1: mid hit 750
	rw:record_tick(0.1, 2, ped, car, true, false, false, false) -- t_2: mid hit 750
	w.ents[car].body_hp = 700.0
	w.ents[car].door_angles[0] = 0.01 -- < 0.03 -> DOOR_SHUT
	rw:record_tick(0.1, 2, ped, car, true, false, false, false) -- t_3: slightly worse 700
	rw:enter(2, ped, car, true)
	w.reset_calls()
	rw:tick(0.15, 1.0) -- rewind to mid hit 750: cleaner 1000 exists before it -> defers whole SET_VEHICLE_FIXED!
	assert_eq(w.count(H.SET_VEHICLE_FIXED, car), 0, "harder_before defers premature SET_VEHICLE_FIXED")
	assert_near(w.ents[car].door_angles[0], 0.6, 0.05, "door control opened door 0 to ~0.6")
	w.reset_calls()
	rw:tick(0.005, 1.0) -- tiny step: door angle change < 0.03 -> skipped
	assert_eq(w.count(H.SET_VEHICLE_DOOR_CONTROL, car), 0, "door diff < 0.03 skipped")
	assert_eq(w.count(H.SET_VEHICLE_DOOR_SHUT, car), 0, "door shut not spammed when diff < 0.03")
	rw:tick(0.25, 1.0) -- rewind all the way to clean 1000
	assert_near(w.ents[car].door_angles[0], 0.0, 1e-4, "door 0 shut when ratio < 0.03")
	rw:exit(false, nil, true)
end)

-- T7: Object repair (FIX_OBJECT_FRAGMENT) + still physics wake flag
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local obj_still = w.add_ent(2, 0x301, false, 4, 0, 0, "obj")
	local obj_move = w.add_ent(3, 0x302, false, 8, 0, 0, "obj")
	w.ents[obj_move].vx = 5.0

	rw:on_world_entities({}, {}, { obj_still, obj_move }, 1, ped)
	for i = 1, 4 do
		w.ents[obj_move].x = 8.0 + i * 0.5
		rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
	end
	w.ents[obj_still].broken = true
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)

	rw:enter(1, ped, ped, false)
	rw:tick(0.25, 1.0)
	assert_eq(w.ents[obj_still].obj_fixed_count, 1, "FIX_OBJECT_FRAGMENT repaired broken object")
	assert_eq(w.ents[obj_still].broken, false, "object unbroken")
	rw:exit(false, nil, true)
	assert_eq(w.ents[obj_still].phys_on_unfreeze, false, "still object sleeps on wake")
	assert_eq(w.ents[obj_move].phys_on_unfreeze, true, "moving object activates physics on wake")
end)

-- T8: Dead NPC revive ordering (coords/rot BEFORE resurrect/revive!), seat/unseat, wander 0x104083, ragdoll clear, player heal
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = {} })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local npc = w.add_ent(2, 0x102, false, 6, 0, 0)
	local car = w.add_ent(3, 0x201, true, 12, 0, 0)
	local drv = w.add_ent(4, 0x103, false, 12, 0, 0)
	w.ents[drv].vehicle = car
	w.ents[drv].seat = -1
	w.ents[ped].hp = 100
	w.ents[npc].hp = 100
	w.ents[drv].hp = 100

	rw:on_world_entities({ car }, { npc, drv }, {}, 1, ped)
	for _ = 1, 4 do
		rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
	end
	-- Kill both NPCs, injure player, trigger ragdoll on player, unseat driver
	w.ents[npc].dead = true; w.ents[npc].hp = 0; w.ents[npc].x = 20.0
	w.ents[drv].dead = true; w.ents[drv].hp = 0; w.ents[drv].vehicle = nil
	w.ents[ped].hp = 40; w.ents[ped].ragdoll = true
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)

	rw:enter(1, ped, ped, false)
	w.reset_calls()
	rw:tick(0.3, 1.0)
	local i_dec = w.first_idx(H.REMOVE_DECALS_IN_RANGE)
	local i_pos = w.first_idx(H.SET_ENTITY_COORDS_NO_OFFSET, npc)
	local i_rot = w.first_idx(H.SET_ENTITY_ROTATION, npc)
	local i_res = w.first_idx(H.RESURRECT_PED, npc)
	local i_rev = w.first_idx(H.REVIVE_INJURED_PED, npc)
	assert_true(i_dec ~= nil and i_pos ~= nil and i_rot ~= nil and i_res ~= nil and i_rev ~= nil, "revive sequence called")
	assert_true(i_dec < i_pos and i_pos < i_res and i_rot < i_res and i_res < i_rev, "coords+rot strictly BEFORE resurrect+revive")
	assert_eq(w.ents[npc].dead, false, "NPC revived")
	assert_eq(w.ents[drv].vehicle, car, "revived driver re-seated into car")
	assert_eq(w.ents[ped].hp, 100, "player health restored during rewind")
	assert_true(w.count(H.CLEAR_PED_BLOOD_DAMAGE, ped) >= 1, "player blood damage cleared")
	assert_true(w.count(H.CLEAR_PED_TASKS_IMMEDIATELY, ped) >= 1, "ragdoll cleared when pre-fall")

	w.reset_calls()
	rw:exit(false, nil, true)
	assert_true(w.count(H.TASK_WANDER_STANDARD, npc) == 1, "revived on-foot NPC given TASK_WANDER_STANDARD")
	local dw = w.last_call(H.TASK_VEHICLE_DRIVE_WANDER, drv)
	assert_true(dw ~= nil, "revived driver given TASK_VEHICLE_DRIVE_WANDER")
	assert_eq(dw.args[4], 0x104083, "GTA VI driving style 0x104083 used")

	-- Ped unseat via SET_ENTITY_COORDS(z - 1.0)
	local passenger = w.add_ent(5, 0x104, false, 12, 0, 5.0)
	w.ents[passenger].vehicle = nil
	rw:record_tick(0.1, 2, ped, ped, false, true, false, false) -- fresh segment before tracking passenger
	rw:on_world_entities({ car }, { passenger }, {}, 2, ped)
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	w.ents[passenger].vehicle = car
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	rw:enter(2, ped, ped, false)
	w.reset_calls()
	rw:tick(0.25, 1.0)
	local unseat = w.last_call(H.SET_ENTITY_COORDS, passenger)
	assert_true(unseat ~= nil, "seated ped unseated via SET_ENTITY_COORDS")
	assert_near(unseat.args[4], 4.0, 1e-4, "unseat z = pz - 1.0")
	assert_eq(w.ents[passenger].vehicle, nil, "passenger unseated")
	rw:exit(false, nil, true)
end)

-- T9: Loadout combo clamp + _HIDE_PED_WEAPONS, wanted calm/raise, clock midnight guard, camera seat boundary
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, cfg = { ammo_types = { 0x5555 } } })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local car = w.add_ent(2, 0x201, true, 0, 0, 0)

	w.ped_weapons[ped] = 0 -- unarmed initially
	w.ped_ammo[ped] = { [0x5555] = 42 }
	w.wanted_level = 0
	w.clock_h = 10; w.clock_m = 0; w.clock_s = 0
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)
	rw:record_tick(0.1, 1, ped, ped, false, false, false, false)

	-- Later: equip weapon + wanted 3 + enter car + advance clock to 11:00
	w.ped_weapons[ped] = 0x1B06D571
	w.ped_ammo[ped][0x5555] = 10
	w.wanted_level = 3
	w.ents[ped].vehicle = car
	w.clock_h = 11
	rw:record_tick(0.1, 1, ped, car, true, false, false, false)
	rw:record_tick(0.1, 1, ped, car, true, false, false, false)

	rw:enter(1, ped, car, true)
	w.reset_calls()
	-- Tick 0.4 s back into unarmed / 0-star / on-foot state (crosses seat boundary!)
	rw:tick(0.4, 1.0)
	assert_eq(w.ents[ped].hidden_weapons, true, "_HIDE_PED_WEAPONS called for empty hands")
	assert_eq(w.ped_ammo[ped][0x5555], 42, "ammo by type restored to 42")
	assert_eq(w.wanted_level, 0, "wanted cleared to 0")
	assert_eq(w.max_wanted_level, 0, "max wanted lowered to 0 during calm")
	assert_eq(w.wanted_disabled, true, "wanted disabled during calm")
	assert_true(w.police_reports_cancelled >= 1, "police reports cancelled")
	assert_eq(rw.cam_active, true, "scripted cam activated on seat boundary crossing")

	-- Midnight-mismatch guard: if live clock wrapped to 09:00 < moment 10:00, do NOT set clock
	w.clock_h = 9
	w.reset_calls()
	rw:tick(0.05, 1.0)
	assert_eq(w.count(H.SET_CLOCK_TIME), 0, "midnight-mismatch guard skipped SET_CLOCK_TIME when then.h > cur.h")

	-- Exit releases cam and restores calm after 1.0 s
	rw:exit(false, nil, true)
	assert_eq(rw.cam_active, false, "scripted cam released on exit")
	assert_eq(w.max_wanted_level, 0, "calm held immediately after exit")
	rw:post_exit_step(1.05)
	assert_eq(w.max_wanted_level, 5, "max wanted restored after 1.0 s calm window")
	assert_eq(w.wanted_disabled, false, "wanted re-enabled after 1.0 s calm window")

	-- Loadout combo_clamp_t = t_clock - 0.05 ignores weapon change on trigger frame
	w.ped_weapons[ped] = 0x1B06D571
	w.wanted_level = 0
	rw:record_tick(0.1, 2, ped, ped, false, true, false, false)
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	rw:record_tick(0.1, 2, ped, ped, false, false, false, false)
	w.ped_weapons[ped] = 0x99999999 -- spurious LB+RB trigger-frame swap
	rw:record_tick(0.04, 2, ped, ped, false, false, false, false)
	rw:enter(2, ped, ped, false)
	w.reset_calls()
	rw:tick(0.0, 1.0) -- cursor == t_clock, clamped loadout uses t_clock - 0.05
	assert_eq(w.ped_weapons[ped], 0x1B06D571, "combo_clamp_t prevented trigger-frame weapon swap")
	rw:exit(false, nil, true)
end)

-- T10: WAIT(0) thaw-before-velocity, preserve_velocity, straight fwd speed, stay_frozen TS anchor, cut() multi-rewind, cooldown reset, push/start queues, force_cleanup
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local yielded_after_thaw = false
	local scan_n = 0
	local car = w.add_ent(2, 0x201, true, 0, 0, 0)
	local rw = Rewind.new({
		natives = Natives, math3d = Math3d, ringbuf = tl,
		cfg = { preserve_velocity = true },
		on_world_scan = function() scan_n += 1 end,
		yield_frame = function()
			w.yield_count += 1
			if w.ents[car].frozen == false then
				yielded_after_thaw = true
			end
		end,
	})
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local npc_car = w.add_ent(3, 0x202, true, 10, 0, 0)
	w.ents[ped].vehicle = car
	w.ents[car].fx = 0.0; w.ents[car].fy = 1.0; w.ents[car].fz = 0.0
	w.ents[npc_car].fx = 0.0; w.ents[npc_car].fy = 1.0; w.ents[npc_car].fz = 0.0
	w.ignore_vel_while_frozen = true

	rw:on_world_entities({ npc_car }, {}, {}, 1, ped)
	-- Use exact binary dt = 0.0625 s (< K_MAX_DT=0.1) so IEEE 754 cut(0.5) and velocities are exact.
	for i = 0, 12 do
		w.ents[car].y = i * 0.75 -- vy = 12 m/s straight along +Y
		w.ents[ped].y = i * 0.75
		w.ents[npc_car].y = i * 0.625 -- vy = 10 m/s straight along +Y
		rw:record_tick(0.0625, 1, ped, car, true, false, false, false)
	end

	-- A. Normal exit: thaw -> WAIT(0) -> velocity + fwd_speed
	rw:enter(1, ped, car, true)
	rw:tick(0.3125, 1.0) -- cursor = 0.5 exact (from 0.8125)
	w.reset_calls()
	local ok_x, out_s = rw:exit(false, nil, false) -- preserve_velocity = false zeroes player ONLY!
	assert_eq(ok_x, true, "exit ok")
	assert_eq(w.yield_count, 1, "WAIT(0) yield called once before velocity writes")
	assert_eq(yielded_after_thaw, true, "entities were thawed BEFORE WAIT(0)")
	assert_near(w.ents[car].vy, 0.0, 1e-4, "player car vy zeroed when preserve_velocity=false")
	assert_near(w.ents[npc_car].vy, 10.0, 0.25, "world car vy preserved even when preserve_velocity=false")
	assert_near(w.ents[npc_car].fwd_speed_last, 10.0, 0.25, "SET_VEHICLE_FORWARD_SPEED applied for straight motion")
	assert_true(out_s.vy > 10.0, "out_state retains raw rewound vy")

	-- Verify future was cut (multi-rewind integrity)
	assert_near(tl:newest_t(ped), 0.5, 1e-6, "timeline:cut discarded undone future > t_cursor")

	-- Push retry & engine start retry queues
	w.ents[npc_car].vy = 0.0
	w.ents[npc_car].eng_on = false
	rw:post_exit_step(0.05)
	assert_near(w.ents[npc_car].vy, 10.0, 0.25, "push_queue retried velocity within 0.15 s")
	rw:post_exit_step(0.25)
	assert_eq(w.ents[npc_car].eng_on, true, "start_queue restarted stalled engine")

	-- Multi-rewind cooldown reset: very next record_tick immediately scans & resamples npc_car (no Δs freeze!)
	local scans_before = scan_n
	rw:record_tick(0.0625, 1, ped, car, true, false, false, false) -- t = 0.5625
	assert_eq(scan_n, scans_before + 1, "world scan fires immediately after rewind exit (cooldowns reset)")
	assert_near(tl:newest_t(npc_car), 0.5625, 1e-6, "tracked npc_car sampled immediately after rewind exit")

	-- B. stay_frozen with TimeStop updates zeroed anchor copy without mutating out_state
	local ts = TimeStop.new({ natives = Natives, math3d = Math3d, ringbuf = { world_slots = {} }, cfg = { time_stop_mode = "all" } })
	assert_eq(ts:enter(ped, car, true), true, "ts enter")
	rw:enter(1, ped, car, true)
	rw:tick(0.1875, 1.0) -- cursor = 0.375 (car vy = 12 m/s > 10 m/s)
	local ok_f, out_f = rw:exit(true, ts, false)
	assert_eq(ok_f, true, "stay_frozen exit ok")
	assert_near(ts:get_anchor().vy, 0.0, 1e-4, "ts anchor vy zeroed when preserve_velocity=false")
	assert_true(out_f.vy > 10.0, "rw out_state NOT mutated by zeroed anchor copy")
	ts:exit(false)

	-- C. force_cleanup unconditionally restores invincibility, time scale, deaf, calm, cam, freeze
	local npc_fc = w.add_ent(99, 0x109, false, 3, 0, 0)
	local prop_gf = w.add_ent(100, 0x309, false, 4, 0, 0, "obj")
	w.ents[prop_gf].frozen = true
	rw:on_world_entities({}, { npc_fc }, { prop_gf }, 9, ped)
	rw:record_tick(0.0625, 1, ped, car, true, false, false, false)
	rw:record_tick(0.0625, 1, ped, car, true, false, false, false)
	rw:enter(1, ped, car, true)
	rw:tick(0.05, 1.0)
	assert_eq(w.ents[npc_fc].blocking_events, true, "npc_fc muted during rewind")
	rw:force_cleanup()
	assert_eq(rw:is_rewinding(), false, "force_cleanup clears rewinding")
	assert_eq(w.ents[ped].invincible, false, "force_cleanup clears invincibility")
	assert_near(w.time_scale, 1.0, 1e-6, "force_cleanup restores time scale 1.0")
	assert_eq(w.ents[car].frozen, false, "force_cleanup thaws non-game_frozen car")
	assert_eq(w.ents[prop_gf].frozen, true, "force_cleanup leaves game_frozen prop frozen")
	assert_eq(w.ents[npc_fc].blocking_events, false, "force_cleanup unmutes deaf ped")
end)

-- T11: Zero-alloc OOM defenses — reset_history log suppression, side-map pruning, horizon-scaled tracked cap, packed-buffer look_once_more
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 60.0, math3d = Math3d })
	local rw = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl, ringbuf_mod = RingBuf, cfg = { world_max_entities = 64 } })
	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)

	-- Repeated reset_history on empty timeline produces ZERO log spam
	table.clear(w.logs)
	for _ = 1, 5 do
		rw:reset_history("screen_faded_out")
	end
	assert_eq(#w.logs, 0, "empty reset_history produces zero log spam")

	-- Tracked cap scales down to <= 48 when horizon_s > 40 s (protecting ~16 MiB VM cap)
	local veh_hexes = {}
	for i = 1, 60 do
		local v = w.add_ent(100 + i, 0x200 + i, true, i * 1.0, 0, 0)
		veh_hexes[i] = to_hex(v)
	end
	rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	rw:on_world_entities(veh_hexes, {}, {}, 1, ped)
	assert_true(rw:get_hud_stats().tracked_count <= 48, "tracked_count capped <= 48 at horizon_s=60")

	-- Despawn all 60 temp vehicles and trigger trim -> side maps pruned cleanly
	for i = 1, 60 do
		w.ents[make_handle(100 + i)].exists = false
	end
	for _ = 1, 12 do
		rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	end
	assert_eq(rw:get_hud_stats().tracked_count, 0, "despawned temp vehicles pruned from tracked_list")

	-- look_once_more() on packed-buffer Timeline with a static object (no tr.samples crash!)
	local obj = w.add_ent(500, 0x305, false, 2, 0, 0, "obj")
	rw:on_world_entities({}, {}, { obj }, 2, ped)
	for _ = 1, 6 do
		rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	end
	local ok_en, err_en = rw:enter(1, ped, ped, false)
	assert_eq(ok_en, true, "enter with packed-buffer object track ok")
	assert_eq(err_en, nil, "no enter error on packed-buffer look_once_more")
	rw:exit(false, nil, true)
end)

-- T12: rewind_enabled disable/release/skip/exit-active/re-enable & anim_mode removal
with_world(function(w)
	local tl = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local scan_n = 0
	local rw = Rewind.new({
		natives = Natives, math3d = Math3d, ringbuf = tl, ringbuf_mod = RingBuf,
		cfg = { rewind_enabled = true },
		on_world_scan = function() scan_n += 1 end,
	})
	assert_eq(rw.get_anim_mode, nil, "get_anim_mode removed")
	assert_eq(rw.set_anim_mode, nil, "set_anim_mode removed")
	assert_eq(rw:is_enabled(), true, "rewind enabled by default")

	local ped = w.add_ent(1, 0x101, false, 0, 0, 0)
	local npc = w.add_ent(2, 0x102, false, 5, 0, 0)
	local car = w.add_ent(3, 0x201, true, 10, 0, 0)
	local prop_gf = w.add_ent(4, 0x301, false, 12, 0, 0, "obj")
	w.ents[prop_gf].frozen = true

	rw:on_world_entities({ car }, { npc }, { prop_gf }, 1, ped)
	for _ = 1, 6 do
		rw:record_tick(0.05, 1, ped, ped, false, false, false, false)
	end
	assert_true(tl:memory_bytes() > 0, "ringbuf allocated bytes before disable")
	assert_true(scan_n >= 1, "world_scan ran while enabled")

	-- Disable while idle: frees slabs & stops all recording/scanning/world ingest
	rw:set_enabled(false)
	assert_eq(rw:is_enabled(), false, "is_enabled false after disable")
	assert_eq(tl:memory_bytes(), 0, "ringbuf memory_bytes == 0 after disable")
	local ps0, wt0, tot0 = tl:counts()
	assert_eq(ps0 + wt0 + tot0, 0, "ringbuf counts == 0 after disable")
	assert_eq(rw:get_hud_stats().tracked_count, 0, "tracked_count == 0 after disable")

	local scans_when_off = scan_n
	assert_eq(rw:record_tick(0.05, 1, ped, ped, false, false, false, false), false, "record_tick skipped while disabled")
	assert_eq(scan_n, scans_when_off, "world_scan skipped while disabled")
	assert_eq(rw:on_world_entities({ car }, { npc }, {}, 2, ped), 0, "on_world_entities skipped while disabled")
	local ok_dis, err_dis = rw:enter(1, ped, ped, false)
	assert_eq(ok_dis, false, "enter rejected while disabled")
	assert_eq(err_dis, "rewind_disabled", "enter returns rewind_disabled")
	rw:post_exit_step(0.5)
	rw:reset_history("still_disabled")
	assert_eq(tl:memory_bytes(), 0, "reset_history while disabled does NOT re-allocate buffers")

	-- Re-enable: resumes recording cleanly with fresh lazy buffers
	rw:set_enabled(true)
	assert_eq(rw:is_enabled(), true, "is_enabled true after re-enable")
	assert_eq(rw:record_tick(0.1, 2, ped, ped, false, false, false, false), true, "record_tick resumes after re-enable")
	assert_true(scan_n > scans_when_off, "world_scan resumes after re-enable")
	assert_true(tl:memory_bytes() > 0, "ringbuf lazily re-allocated after re-enable")

	-- Record enough to enter rewind, then disable while actively REWINDING
	rw:on_world_entities({ car }, { npc }, { prop_gf }, 3, ped)
	for _ = 1, 5 do
		rw:record_tick(0.05, 2, ped, ped, false, false, false, false)
	end
	assert_eq(rw:enter(2, ped, ped, false), true, "entered rewind before disable-mid-rewind")
	assert_eq(rw:tick(0.05, 1.0), true, "ticked rewind before disable-mid-rewind")
	assert_eq(w.ents[ped].invincible, true, "player invincible during active rewind")
	assert_eq(w.ents[npc].blocking_events, true, "npc muted during active rewind")
	rw:set_enabled(false)
	assert_eq(rw:is_rewinding(), false, "disable exits active rewind")
	assert_eq(w.ents[ped].invincible, false, "disable clears player invincibility")
	assert_near(w.time_scale, 1.0, 1e-6, "disable restores time_scale 1.0")
	assert_eq(w.ents[car].frozen, false, "disable thaws non-game_frozen car")
	assert_eq(w.ents[prop_gf].frozen, true, "disable keeps game_frozen prop frozen")
	assert_eq(w.ents[npc].blocking_events, false, "disable unmutes npc")
	assert_eq(tl:memory_bytes(), 0, "disable mid-rewind frees ringbuf bytes to 0")
	assert_eq(rw:get_hud_stats().total_samples, 0, "disable mid-rewind clears total_samples to 0")

	-- Constructing disabled immediately leaves ringbuf released at 0 bytes
	local tl_off = RingBuf.new({ horizon_s = 15.0, math3d = Math3d })
	local rw_off = Rewind.new({ natives = Natives, math3d = Math3d, ringbuf = tl_off, cfg = { rewind_enabled = false } })
	assert_eq(rw_off:is_enabled(), false, "constructed disabled")
	assert_eq(tl_off:memory_bytes(), 0, "constructed disabled releases ringbuf immediately")
end)

-- ============================================================================
-- BOOKMARK & TIMESTOP REGRESSION TESTS
-- ============================================================================

-- BM 1: Bookmark defects #10, #11, #21, #22, #30
with_world(function(w)
	local cfg = { bookmark_slot = 0, preserve_velocity = true, bookmark_distant_m = 120.0, bookmark_timeout_s = 5.0 }
	local bm = Bookmark.new(Natives, Math3d, cfg)
	local car = w.add_ent(1, 0x555, true, 0, 0, 10.0)
	w.ents[car].vx = 14.0; w.ents[car].interior = 0

	w.storage_set_mode = "false"
	local ok_mem, msg, ok_pers = bm:save(0, nil, car, true)
	assert_eq(ok_mem, true, "save keeps slot in memory when storage returns false")
	assert_eq(ok_pers, false, "save reports ok_persisted=false")
	assert_true(string.find(msg, "not persisted", 1, true) ~= nil, "save appends not persisted warning")
	assert_eq(bm:has_slot(0), true, "slot 0 usable in memory")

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

	w.ground_local_ok = false
	w.ground_high_ok = true
	w.ground_high_z = 25.0
	bm._slots["0"].interior = 5
	w.ents[car].interior = 0
	w.reset_calls()
	local res, _ = bm:start_restore(0, nil, car, true, 1.0, cfg)
	assert_eq(res, "instant", "indoor instant restore ok")
	assert_eq(w.count(H.GET_INTERIOR_FROM_ENTITY), 0, "uses rec.interior instead of origin GET_INTERIOR_FROM_ENTITY")
	assert_near(w.ents[car].z, 10.0, 1e-6, "indoor rec.interior=5 does NOT lift to 25.0")

	bm._slots["0"].interior = 0
	bm._slots["0"].ground_z_offset = 1.5
	w.reset_calls()
	bm:start_restore(0, nil, car, true, 2.0, cfg)
	assert_eq(w.count(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD), 0, "faulting GET_GROUND_Z never called")
	assert_near(w.ents[car].z, 10.0, 1e-6, "outdoor rec.interior=0 keeps safe saved z")

	bm._slots["0"].interior = nil
	w.reset_calls()
	bm:start_restore(0, nil, car, true, 3.0, cfg)
	assert_eq(w.count(H.GET_INTERIOR_FROM_ENTITY), 1, "legacy nil rec.interior falls back to native")

	w.fail_set_coords = true
	res, msg = bm:start_restore(0, nil, car, true, 4.0, cfg)
	assert_eq(res, "error", "instant set_coords fail returns error")
	assert_eq(msg, "teleport_failed", "instant fail reason teleport_failed")
	w.fail_set_coords = false

	bm._slots["0"].x = 500.0
	w.ents[car].x = 0.0; w.ents[car].vx = 9.0
	w.load_scene_ok = false
	res, msg = bm:start_restore(0, nil, car, true, 5.0, cfg)
	assert_eq(res, "error", "distant load_scene fail returns error")
	assert_eq(msg, "stream_start_failed", "distant fail reason stream_start_failed")
	assert_eq(w.ents[car].frozen, false, "distant start failure unfreezes mover")
	assert_near(w.ents[car].vx, 9.0, 1e-6, "distant start failure restores live velocity")
	assert_eq(bm:is_streaming(), false, "stream inactive after start failure")

	w.load_scene_ok = true
	res = bm:start_restore(0, nil, car, true, 10.0, cfg)
	assert_eq(res, "streaming", "distant restore starts streaming")
	can_ok, can_err = bm:can_start_restore(0)
	assert_eq(can_ok, false, "can_start_restore blocked while streaming")
	assert_eq(can_err, "already_streaming", "already_streaming err")
	w.ents[car].model = 0x9999
	local done, timed_out, ok_tp = bm:tick_restore(0.05, nil, car, true, 10.05)
	assert_eq(done, true, "model mismatch done=true")
	assert_eq(timed_out, false, "model mismatch timed_out=false")
	assert_eq(ok_tp, false, "model mismatch ok=false")
	assert_eq(w.ents[car].frozen, true, "did NOT unfreeze mismatched model handle")
	w.ents[car].model = 0x555
	w.ents[car].frozen = false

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

-- TS 1: TimeStop defect #30: repin orientation + update_anchor old-mover unfreeze + refreeze_world guards
with_world(function(w)
	local ped = w.add_ent(1, 0x101, false, 0.0, 0.0, 5.0)
	local car = w.add_ent(2, 0x202, true, 2.0, 0.0, 5.0)
	local wcar = w.add_ent(3, 0x303, true, 20.0, 0.0, 5.0)
	local mock_rb = { world_slots = { { active = true, handle = wcar, model_u32 = 0x303 } } }
	local cfg = { time_stop_freeze_world = true, world_max_entities = 16 }
	local ts = TimeStop.new({ natives = Natives, math3d = Math3d, ringbuf = mock_rb, cfg = cfg })

	Natives.cal.s_stop = 0.0
	assert_eq(ts:enter(ped, ped, false), true, "ts enter on ped")
	assert_eq(ts:refreeze_world(), 0, "refreeze_world no-ops when s_stop == 0")

	w.ents[ped].x = 0.5
	w.reset_calls()
	assert_eq(ts:tick(0.033), true, "ts tick repin ok")
	assert_eq(ts.repin_count, 1, "repin_count incremented")
	assert_eq(w.count(H.SET_ENTITY_COORDS_NO_OFFSET, ped), 1, "repin sets coords")
	assert_eq(w.count(H.SET_ENTITY_ROTATION, ped), 1, "repin sets rotation")
	assert_eq(w.count(H.SET_ENTITY_HEADING, ped), 1, "repin sets heading for ped")
	assert_eq(w.count(H.FREEZE_ENTITY_POSITION, ped), 1, "repin re-freezes")

	assert_eq(w.ents[ped].frozen, true, "old mover ped frozen before replace")
	ts:update_anchor({ mover = car, is_veh = true, model_u32 = 0x202, px = 2.0, py = 0.0, pz = 5.0 })
	assert_eq(w.ents[ped].frozen, false, "old mover ped unfrozen when replaced in update_anchor")
	assert_eq(w.ents[car].frozen, true, "new mover car frozen")
	ts:exit(false)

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

-- TS 2: TimeStop Option 1 thin-client contract
with_world(function(w)
	local slot_car = w.add_ent(20, 0xC001, true, 12.0, 0.0, 5.0)
	local mock_rb = { world_slots = { { active = true, handle = slot_car, model_u32 = 0xC001 } } }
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
		ringbuf = mock_rb,
		cfg = cfg,
		on_world_freeze = function(payload)
			local copy = {}
			for k, v in payload do copy[k] = v end
			table.insert(wf_msgs, copy)
			return true
		end,
		get_slowmo_scale = function() return slowmo_scale end,
	})

	local player = w.add_ent(10, 0xA001, false, 0.0, 0.0, 5.0)
	local pveh = w.add_ent(11, 0xB001, true, 0.0, 0.0, 5.0)
	local npc_car = w.add_ent(12, 0xB002, true, 15.0, 0.0, 5.0)
	w.ents[player].vx = 5.0
	w.ents[pveh].vx = 14.0; w.ents[pveh].wx = 0.2
	w.ents[npc_car].vx = 22.0
	w.ents[slot_car].vx = 8.0
	w.ped_state[player] = { veh_cur = pveh, veh_last = pveh, in_any = true }

	assert_eq(ts:has_world_freeze_bridge(), false, "bridge initially unavailable")
	local ok_nb, err_nb = ts:enter(player, pveh, true)
	assert_eq(ok_nb, false, "world_only enter refused without bridge")
	assert_eq(err_nb, "world_freeze_bridge_required", "exact refusal reason without bridge")
	ts:set_bridge_capability(true, 0)
	assert_eq(ts:has_world_freeze_bridge(), false, "ver < 1 still refused")

	cfg.time_stop_mode = "all"
	assert_eq(ts:enter(player, pveh, true), true, "all enter ok without bridge")
	assert_eq(w.ents[pveh].frozen, true, "player veh frozen in all mode")
	assert_eq(ts:set_mode("world_only", player, pveh, pveh, true), false, "all->world_only refused without bridge")
	assert_eq(ts:get_mode(), "all", "mode stayed all after refused switch")
	ts:exit(false)

	cfg.time_stop_mode = "world_only"
	ts:set_bridge_capability(true, 1)
	assert_eq(ts:has_world_freeze_bridge(), true, "bridge ready at ver=1")
	w.time_scale = 0.4
	assert_eq(ts:enter(player, pveh, true), true, "world_only enter ok with bridge")
	assert_near(w.time_scale, 1.0, 1e-6, "world_only keeps SET_TIME_SCALE(1.0)")
	assert_eq(w.ents[player].frozen, false, "player ped NEVER frozen in world_only")
	assert_eq(wf_msgs[1].player_ped, to_hex(player), "payload player_ped is LE 32-char hex")
	assert_eq(wf_msgs[1].player_veh, to_hex(pveh), "payload player_veh is LE 32-char hex")

	ts:on_world_freeze_stats({ ok = true, active = true, seq = 1, veh = 18, ped = 42, obj = 9, pkp = 3, scan_us = 215, watchdog = false, err = "" })
	assert_eq(ts:refreeze_world(), 72, "refreeze_world returns total 4-pool count")
	local prev_n = #wf_msgs
	assert_eq(ts:tick(0.05, player, pveh, pveh, true), true, "tick below 150ms heartbeat ok")
	assert_eq(#wf_msgs, prev_n, "no extra heartbeat before 150ms")
	assert_eq(ts:tick(0.16, player, pveh, pveh, true), true, "tick at >=150ms emits heartbeat")
	assert_eq(#wf_msgs, prev_n + 1, "heartbeat sent at >=150ms")

	slowmo_scale = 0.5
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	ts:tick(0.16, player, nil, player, false)
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh exempt during exit")
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false }
	ts:tick(0.16, player, nil, player, false)
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh exempt at grace start")
	ts:tick(4.0, player, nil, player, false)
	assert_eq(wf_msgs[#wf_msgs].player_veh, to_hex(pveh), "player_veh exempt at 4.0s < 5.0s")
	ts:tick(1.5, player, nil, player, false)
	assert_eq(wf_msgs[#wf_msgs].player_veh, "", "player_veh cleared after 5.5s > 5.0s")

	ts:on_world_freeze_stats({ ok = false, active = false, watchdog = true, err = "watchdog" })
	local ok_wd, err_wd = ts:tick(0.016, player, nil, player, false)
	assert_eq(ok_wd, false, "watchdog expiry stops world_only tick")
	assert_eq(err_wd, "world_freeze_watchdog", "watchdog exact error string")
	assert_eq(ts:exit(true), true, "exit after watchdog ok")

	slowmo_scale = 1.0
	w.ped_state[player] = { veh_cur = pveh, veh_last = pveh, in_any = true }
	cfg.time_stop_mode = "world_only"
	assert_eq(ts:enter(player, pveh, true), true, "re-enter world_only")
	assert_eq(ts:set_mode("all", player, pveh, pveh, true), true, "world_only->all ok")
	assert_eq(w.ents[pveh].frozen, true, "all mode froze player vehicle")
	assert_eq(ts:set_mode("world_only", player, pveh, pveh, true), true, "all->world_only ok")
	assert_eq(w.ents[pveh].frozen, false, "player vehicle unfrozen on switch back")

	assert_eq(ts:enter(player, pveh, true), true, "enter for panic eject test")
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	w.reset_calls()
	ts:force_cleanup(true)
	local eject_call = w.last_call(H.TASK_LEAVE_ANY_VEHICLE, player)
	assert_true(eject_call ~= nil, "panic cleanup ejects wedged mid-exit player")
	assert_eq(eject_call.args[3], 16, "eject arg3 == flag 16")

	cfg.time_stop_mode = "all"
	Natives.cal.s_stop = 0.02
	w.ents[pveh].vx = 19.0; w.ents[pveh].frozen = false
	w.ents[player].frozen = false
	w.ents[slot_car].frozen = false
	w.ped_state[player] = { veh_cur = nil, veh_last = pveh, in_any = false, exiting = pveh }
	assert_eq(ts:enter(player, player, false), true, "mode 1 all mid-exit enter ok")
	assert_eq(w.ents[pveh].frozen, true, "mode 1 mid-exit freezes vehicle instead of ped")
	assert_eq(w.ents[slot_car].frozen, true, "mode 1 freezes world_slots car")
	ts:exit(true)
	assert_eq(w.ents[pveh].frozen, false, "mode 1 unfreezes player vehicle")
	assert_near(w.ents[pveh].vx, 19.0, 1e-6, "mode 1 restores player vehicle velocity")
end)

-- BM 2: Bookmark restore post-actions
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

	table.clear(post_log)
	assert_eq(bm:start_restore(0, ped, car, true, 1.0, cfg), "instant", "instant restore ok")
	assert_eq(#post_log, 2, "only 2 default post-actions executed")

	cfg.bm_post_clear_wanted = true
	cfg.bm_post_refill_stamina = true
	cfg.bm_post_refill_focus = true
	cfg.bm_post_extinguish_fire = true
	cfg.bm_post_flip_upright = true
	table.clear(post_log)
	bm:start_restore(0, ped, car, true, 2.0, cfg)
	assert_eq(#post_log, 8, "all 7 post-actions fired")

	table.clear(post_log)
	w.fail_set_coords = true
	assert_eq(bm:start_restore(0, ped, car, true, 3.0, cfg), "error", "instant fail returns error")
	w.fail_set_coords = false
	assert_eq(#post_log, 0, "zero post-actions on instant failure")

	table.clear(post_log)
	bm._slots["0"].x = 500.0
	w.ents[car].x = 0.0
	w.col_loaded = true
	assert_eq(bm:start_restore(0, ped, car, true, 30.0, cfg), "streaming", "distant settle started")
	assert_eq(#post_log, 0, "zero post-actions while streaming")
	bm:tick_restore(0.1, ped, car, true, 30.1)
	assert_eq(#post_log, 0, "zero post-actions before settle min")
	local done, timed_out, ok_tp = bm:tick_restore(0.1, ped, car, true, 30.2)
	assert_eq(done and not timed_out and ok_tp, true, "distant settled cleanly")
	assert_eq(#post_log, 8, "all 7 post-actions executed strictly on settle success")

	table.clear(post_log)
	bm._slots["0"].x = 0.0
	w.ents[ped].x = 0.0
	assert_eq(bm:start_restore(0, ped, ped, false, 40.0, cfg), "instant", "on-foot instant restore ok")
	for i = 1, #post_log do
		assert_true(string.sub(post_log[i], 1, 7) ~= "repair:", "on-foot skips repair")
		assert_true(string.sub(post_log[i], 1, 5) ~= "flip:", "on-foot skips flip")
	end
end)

print(string.format("test_rewind_bm_ts PASS (%d assertions passed, %d failed)", passed, failed))
