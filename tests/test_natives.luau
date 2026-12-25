--!nonstrict
-- tests/test_natives.luau — Offline unit tests for src/lib/rewindvi_natives.luau.
-- Covers apply_calibration validation, set_mover_velocity ped vs veh,
-- clear_all_timecycle_overrides retaining failed clears, and reset_focus_safety.
-- Run with: .\tools\bin\luau.exe tests\test_natives.luau

local Natives = require("../src/lib/rewindvi_natives")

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
	return string.format("N_%014d", id)
end

local H = Natives.H

local function with_mock(fn: (m: any) -> ())
	local nat_env = getfenv(Natives.valid_entity)
	local saved_vise = nat_env.vise
	local saved_cal = {}
	for k, v in Natives.cal do
		saved_cal[k] = v
	end
	for k in Natives._active_tc_vars do
		Natives._active_tc_vars[k] = nil
	end

	local m = {
		valid = {},
		calls = {},
		fwd = { 0.0, 1.0, 0.0 },
		tc_clear_behavior = {}, -- [var] = "ok" | "false" | "error"
	}

	function m.reset_calls()
		table.clear(m.calls)
	end

	function m.count(hash: string): number
		local n = 0
		for i = 1, #m.calls do
			if m.calls[i].hash == hash then
				n += 1
			end
		end
		return n
	end

	function m.last_call(hash: string): any
		for i = #m.calls, 1, -1 do
			if m.calls[i].hash == hash then
				return m.calls[i]
			end
		end
		return nil
	end

	nat_env.vise = {
		native = {
			handle_valid = function(h: any): boolean
				return type(h) == "string" and #h == 16 and m.valid[h] == true
			end,
			call = function(hash: string, sig: string, ...: any): any
				local args = { ... }
				table.insert(m.calls, { hash = hash, sig = sig, args = args })
				if hash == H.DOES_ENTITY_EXIST then
					return m.valid[args[1]] == true
				elseif hash == H.GET_ENTITY_FORWARD_VECTOR then
					return m.fwd[1], m.fwd[2], m.fwd[3]
				elseif hash == H.VISE_SET_TC_VAR then
					return true
				elseif hash == H.VISE_CLEAR_TC_VAR then
					local beh = m.tc_clear_behavior[args[1]] or "ok"
					if beh == "error" then
						error("clear tc var failed")
					elseif beh == "false" then
						return false
					end
					return true
				end
				return nil
			end,
		},
	}

	local ok, err = pcall(fn, m)

	nat_env.vise = saved_vise
	for k, v in saved_cal do
		Natives.cal[k] = v
	end
	for k in Natives._active_tc_vars do
		Natives._active_tc_vars[k] = nil
	end
	if not ok then
		error(err, 0)
	end
end

-- 1. apply_calibration valid fields + invalid field rejection
with_mock(function(_m)
	local a, r = Natives.apply_calibration("not_a_table")
	assert_eq(a, 0, "non-table applied 0")
	assert_eq(r, 0, "non-table rejected 0")

	a, r = Natives.apply_calibration({
		s_stop = 0.02,
		clock_unit = "us",
		focus_slot = 2,
		focus_m_max = 1.5,
		focus_mult_ok = true,
		focus_pin_mode = "charge",
		focus_deactivate_mode = "disabled",
		focus_audio_mode = 4,
		quat_order = "wxyz",
		rot_is_deg = true,
		heading_is_deg = true,
		rotvel_is_angular = false,
		col_disable_arg = true,
		vel_set_mode = "forward_proj",
		use_world_stream = false,
		probe_done = true,
		probe_build = 1794606036,
	})
	assert_eq(a, 17, "all 17 valid calibration fields applied")
	assert_eq(r, 0, "zero rejected on valid calibration")
	assert_near(Natives.cal.s_stop, 0.02, 1e-6, "s_stop updated")
	assert_eq(Natives.cal.clock_unit, "us", "clock_unit updated")
	assert_eq(Natives.cal.focus_slot, 2, "focus_slot updated")
	assert_near(Natives.cal.focus_m_max, 1.5, 1e-6, "focus_m_max updated")
	assert_eq(Natives.cal.focus_audio_mode, 4, "focus_audio_mode updated")
	assert_eq(Natives.cal.vel_set_mode, "forward_proj", "vel_set_mode updated")

	-- Reject every invalid type / out-of-range value while preserving valid fields
	a, r = Natives.apply_calibration({
		s_stop = 1.5,
		clock_unit = "ns",
		focus_slot = 8,
		focus_m_max = 0.0,
		focus_mult_ok = "yes",
		focus_pin_mode = "bogus",
		focus_deactivate_mode = "kill",
		focus_audio_mode = 1.5,
		quat_order = "zyxw",
		rot_is_deg = 1,
		heading_is_deg = "true",
		rotvel_is_angular = 0,
		col_disable_arg = {},
		vel_set_mode = "magic",
		use_world_stream = "no",
		probe_done = 1,
		probe_build = -5,
	})
	assert_eq(a, 0, "zero invalid fields applied")
	assert_eq(r, 17, "all 17 invalid fields rejected")
	assert_near(Natives.cal.s_stop, 0.02, 1e-6, "s_stop preserved")
	assert_eq(Natives.cal.clock_unit, "us", "clock_unit preserved")
	assert_eq(Natives.cal.focus_slot, 2, "focus_slot preserved")
	assert_eq(Natives.cal.focus_audio_mode, 4, "focus_audio_mode preserved")
	assert_eq(Natives.cal.vel_set_mode, "forward_proj", "vel_set_mode preserved")

	-- Edge numeric checks: NaN, negative, fractional slot
	_, r = Natives.apply_calibration({ s_stop = 0 / 0, focus_slot = -1, focus_m_max = math.huge, focus_audio_mode = 0 / 0 })
	assert_eq(r, 4, "NaN / -1 / +Inf rejected")
end)

-- 2. set_mover_velocity: ped vs vehicle, zero-speed dual clear, forward_proj, none
with_mock(function(m)
	local ped = make_handle(1)
	local veh = make_handle(2)
	m.valid[ped] = true
	m.valid[veh] = true

	-- Invalid / non-finite / none mode
	assert_eq(Natives.set_mover_velocity(make_handle(999), true, 1, 2, 3), false, "invalid entity returns false")
	assert_eq(Natives.set_mover_velocity(veh, true, 0 / 0, 0, 0), false, "NaN velocity returns false")
	Natives.cal.vel_set_mode = "none"
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(veh, true, 5, 6, 7, 1, 2, 3), false, "none mode returns false")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 0, "none mode skips SET_ENTITY_VELOCITY")

	-- Ped in entity_vel: NO angular vel, NO forward speed
	Natives.cal.vel_set_mode = "entity_vel"
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(ped, false, 3, 4, 5, 1, 2, 3), true, "ped non-zero ok")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 1, "ped calls SET_ENTITY_VELOCITY")
	assert_eq(m.count(H.SET_ENTITY_ANGULAR_VELOCITY), 0, "ped does NOT call SET_ENTITY_ANGULAR_VELOCITY")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 0, "ped does NOT call SET_VEHICLE_FORWARD_SPEED")

	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(ped, false, 0, 0, 0, 0, 0, 0), true, "ped zero ok")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 1, "ped zero calls SET_ENTITY_VELOCITY")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 0, "ped zero skips SET_VEHICLE_FORWARD_SPEED")
	assert_eq(m.count(H.SET_ENTITY_ANGULAR_VELOCITY), 0, "ped zero skips angular vel")

	-- Vehicle in entity_vel non-zero: linear + angular
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(veh, true, 10, 20, 0, 0.1, 0.2, 0.3), true, "veh entity_vel non-zero ok")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 1, "veh calls SET_ENTITY_VELOCITY")
	assert_eq(m.count(H.SET_ENTITY_ANGULAR_VELOCITY), 1, "veh calls SET_ENTITY_ANGULAR_VELOCITY")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 0, "veh non-zero entity_vel skips forward_speed")

	-- Vehicle in entity_vel zero: BOTH forward_speed(0) AND entity_vel(0,0,0)
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(veh, true, 0, 0, 0, 0, 0, 0), true, "veh entity_vel zero ok")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 1, "veh zero calls SET_ENTITY_VELOCITY")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 1, "veh zero calls SET_VEHICLE_FORWARD_SPEED")
	assert_near(m.last_call(H.SET_VEHICLE_FORWARD_SPEED).args[2], 0.0, 1e-6, "forward speed arg == 0.0")

	-- Vehicle in forward_proj non-zero: projects onto forward vector
	Natives.cal.vel_set_mode = "forward_proj"
	m.fwd = { 0.6, 0.8, 0.0 }
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(veh, true, 10.0, 5.0, 2.0, 0.1, 0.2, 0.3), true, "veh forward_proj ok")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 1, "forward_proj calls SET_VEHICLE_FORWARD_SPEED")
	assert_near(m.last_call(H.SET_VEHICLE_FORWARD_SPEED).args[2], 10.0, 1e-6, "dot((10,5,2),(0.6,0.8,0)) == 10.0")
	assert_eq(m.count(H.SET_ENTITY_ANGULAR_VELOCITY), 1, "forward_proj applies angular vel on veh")

	-- Vehicle in forward_proj zero: BOTH forward_speed(0) AND entity_vel(0,0,0)
	m.reset_calls()
	assert_eq(Natives.set_mover_velocity(veh, true, 0, 0, 0), true, "veh forward_proj zero ok")
	assert_eq(m.count(H.SET_VEHICLE_FORWARD_SPEED), 1, "forward_proj zero calls SET_VEHICLE_FORWARD_SPEED")
	assert_eq(m.count(H.SET_ENTITY_VELOCITY), 1, "forward_proj zero calls SET_ENTITY_VELOCITY")
end)

-- 3. clear_timecycle_var_override & clear_all_timecycle_overrides retain failed clears
with_mock(function(m)
	assert_eq(Natives.set_timecycle_var_override(0, 1.0), false, "reject var_u32 == 0")
	assert_eq(Natives.set_timecycle_var_override(0x1111, 0 / 0), false, "reject NaN value")
	assert_eq(Natives.set_timecycle_var_override(0x1111, 0.0), true, "set 0x1111")
	assert_eq(Natives.set_timecycle_var_override(0x2222, 0.5), true, "set 0x2222")
	assert_eq(Natives.set_timecycle_var_override(0x3333, 1.0), true, "set 0x3333")
	Natives._active_tc_vars[0] = true -- corrupt entry should be purged

	m.tc_clear_behavior[0x1111] = "ok"
	m.tc_clear_behavior[0x2222] = "false"
	m.tc_clear_behavior[0x3333] = "error"

	local cleared, remaining = Natives.clear_all_timecycle_overrides()
	assert_eq(cleared, 1, "cleared 1 succeeding var")
	assert_eq(remaining, 2, "retained 2 failed vars")
	assert_eq(Natives._active_tc_vars[0x1111], nil, "0x1111 removed after clear ok")
	assert_eq(Natives._active_tc_vars[0x2222], true, "0x2222 retained after false")
	assert_eq(Natives._active_tc_vars[0x3333], true, "0x3333 retained after error")
	assert_eq(Natives._active_tc_vars[0], nil, "corrupt key 0 purged")

	-- Retry once 0x2222/0x3333 recover
	m.tc_clear_behavior[0x2222] = "ok"
	m.tc_clear_behavior[0x3333] = "ok"
	cleared, remaining = Natives.clear_all_timecycle_overrides()
	assert_eq(cleared, 2, "retry cleared remaining 2")
	assert_eq(remaining, 0, "0 remaining after retry")
end)

-- 4. reset_focus_safety + handle_valid / valid_entity edge cases
with_mock(function(m)
	local ped = make_handle(5)
	m.valid[ped] = true
	Natives.cal.focus_slot = 99 -- invalid -> clamps to 0
	Natives.cal.focus_audio_mode = nil
	Natives.set_timecycle_var_override(0x4444, 0.2)
	m.reset_calls()

	Natives.reset_focus_safety(ped)
	assert_eq(m.count(H.RESET_SPECIAL_ABILITY_MULTIPLIER), 1, "resets multiplier")
	assert_eq(m.count(H.SPECIAL_ABILITY_SET_DISABLED), 1, "clears disabled flag")
	assert_eq(m.last_call(H.SPECIAL_ABILITY_SET_DISABLED).args[2], 0, "invalid slot clamped to 0")
	assert_eq(m.last_call(H.SPECIAL_ABILITY_SET_DISABLED).args[3], false, "disabled=false")
	assert_eq(m.count(H.DEACTIVATE_AUDIO_SLOWMO_MODE), 0, "skips audio deactivate when mode nil")
	assert_eq(Natives._active_tc_vars[0x4444], nil, "clears active timecycle overrides")

	Natives.cal.focus_slot = 1
	Natives.cal.focus_audio_mode = 3
	m.reset_calls()
	Natives.reset_focus_safety(ped)
	assert_eq(m.last_call(H.SPECIAL_ABILITY_SET_DISABLED).args[2], 1, "valid slot 1 used")
	assert_eq(m.count(H.DEACTIVATE_AUDIO_SLOWMO_MODE), 1, "calls audio deactivate when mode finite int")
	assert_eq(m.last_call(H.DEACTIVATE_AUDIO_SLOWMO_MODE).args[1], 3, "audio mode arg == 3")

	-- handle_valid edge cases
	assert_eq(Natives.handle_valid(nil), false, "nil handle invalid")
	assert_eq(Natives.handle_valid("short"), false, "short string invalid")
	assert_eq(Natives.handle_valid(string.rep("\0", 16)), false, "zeroed 16-byte handle invalid")
	assert_eq(Natives.handle_valid(ped), true, "valid mock handle true")
	assert_eq(Natives.valid_entity(make_handle(999)), false, "non-existent entity false")
end)

-- 5. Menu control blocking: DISABLE_ALL(0 & 2) + ENABLE(0, look/move ONLY), zero overlap, fallback path
with_mock(function(m)
	-- Verify exact DB-checked hashes + promoted rewind/timestop hashes + faulting-hash registry
	assert_eq(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, "0x9CE61954D5D63565", "GET_GROUND_Z hash intact")
	assert_true(Natives.FAULTING_HASHES[H.GET_CLOSEST_VEHICLE] ~= nil, "GET_CLOSEST_VEHICLE marked faulting")
	assert_true(Natives.FAULTING_HASHES[H.GET_RANDOM_VEHICLE_IN_SPHERE] ~= nil, "GET_RANDOM_VEHICLE_IN_SPHERE marked faulting")
	assert_true(Natives.FAULTING_HASHES[H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD] ~= nil, "GET_GROUND_Z marked faulting")
	assert_eq(H.TASK_LEAVE_ANY_VEHICLE, "0xC090DDB8AFB2AB20", "TASK_LEAVE_ANY_VEHICLE promoted")
	assert_eq(H.VI_GET_PLAYER_CHARACTER_HASH, "0x6BB683FC651CCE47", "VI_GET_PLAYER_CHARACTER_HASH promoted")
	assert_eq(H.SET_VEHICLE_STEER_BIAS, "0x1611B03C7B2551EE", "SET_VEHICLE_STEER_BIAS promoted")
	assert_eq(H.SET_ENTITY_ALPHA, "0xE2618458F20896D4", "SET_ENTITY_ALPHA promoted")
	assert_eq(H.RESET_ENTITY_ALPHA, "0xB88626548BB4610B", "RESET_ENTITY_ALPHA promoted")
	assert_eq(H.SET_PED_MOVE_RATE_OVERRIDE, "0x5AF5C62EF7A407F0", "SET_PED_MOVE_RATE_OVERRIDE promoted")
	assert_eq(H.CLEAR_PED_MOVE_RATE_OVERRIDE, "0xA61F8F084BE6748A", "CLEAR_PED_MOVE_RATE_OVERRIDE promoted")
	assert_eq(Natives.cal.rewind_wheel_spin_ok, true, "cal.rewind_wheel_spin_ok default true")
	assert_eq(Natives.cal.eng_hp_is_int, nil, "cal.eng_hp_is_int default nil")
	assert_eq(Natives.cal.petrol_hp_is_int, nil, "cal.petrol_hp_is_int default nil")
	assert_eq(H.REQUEST_COLLISION_AT_COORD, "0x9D5FCC36F5C8DF0E", "REQUEST_COLLISION hash intact")
	assert_eq(H.NEW_LOAD_SCENE_START_SPHERE, "0x40D0E830AEC0755A", "NEW_LOAD_SCENE_START_SPHERE hash intact")
	assert_eq(H.NEW_LOAD_SCENE_STOP, "0x63C1863CA574FEE6", "NEW_LOAD_SCENE_STOP hash intact")
	assert_eq(H.GET_INTERIOR_FROM_ENTITY, "0xA89B909E4BE89767", "GET_INTERIOR_FROM_ENTITY hash intact")
	assert_eq(H.IS_PLAYER_SWITCH_IN_PROGRESS, "0xAD6886E212DF34E0", "IS_PLAYER_SWITCH_IN_PROGRESS hash intact")
	assert_eq(H.DISABLE_ALL_CONTROL_ACTIONS, "0xEF835089D65467A5", "DISABLE_ALL hex hash exact")
	assert_eq(H.DISABLE_CONTROL_ACTION, "0xF863094301664992", "DISABLE_CONTROL hex hash exact")
	assert_eq(H.ENABLE_CONTROL_ACTION, "0xA29B3EAACAEDDFDA", "ENABLE_CONTROL hex hash exact")

	local allowed_set: { [number]: boolean } = {}
	for i = 1, #Natives.MENU_ALLOWED_CONTROLS do
		local h = Natives.MENU_ALLOWED_CONTROLS[i]
		assert_eq(allowed_set[h], nil, string.format("no duplicate allowed hash 0x%08X", h))
		allowed_set[h] = true
	end
	assert_eq(#Natives.MENU_ALLOWED_CONTROLS, 12, "12 allowed look+move controls")
	assert_eq(allowed_set[0xA987235F], true, "INPUT_LOOK_LR allowed")
	assert_eq(allowed_set[0xD2047988], true, "INPUT_LOOK_UD allowed")
	assert_eq(allowed_set[0x4D8FB4C1], true, "INPUT_MOVE_LR allowed")
	assert_eq(allowed_set[0xFDA83190], true, "INPUT_MOVE_UD allowed")
	-- Critical blocked controls must NEVER be in allowed list
	assert_eq(allowed_set[0x8FFC75D6], nil, "INPUT_SPRINT NOT allowed")
	assert_eq(allowed_set[0x07CE1E61], nil, "INPUT_ATTACK NOT allowed")
	assert_eq(allowed_set[0xF84FA74F], nil, "INPUT_AIM NOT allowed")
	assert_eq(allowed_set[0xD9D0E1C0], nil, "INPUT_JUMP NOT allowed")
	assert_eq(allowed_set[0xDB096B85], nil, "INPUT_DUCK NOT allowed")
	assert_eq(allowed_set[0xAC4BD4F1], nil, "INPUT_OPEN_WHEEL_MENU NOT allowed")
	assert_eq(allowed_set[0xD82E0BD2], nil, "INPUT_FRONTEND_PAUSE NOT allowed")
	assert_eq(allowed_set[0x308588E6], nil, "INPUT_GAME_MENU_CANCEL NOT allowed")
	assert_eq(allowed_set[0xFEFAB9B4], nil, "INPUT_VEH_EXIT NOT allowed")
	assert_eq(allowed_set[0x5B9FD4E2], nil, "INPUT_VEH_ACCELERATE NOT allowed")
	assert_eq(allowed_set[0x6E1F639B], nil, "INPUT_VEH_BRAKE NOT allowed")

	local blocked_set: { [number]: boolean } = {}
	for i = 1, #Natives.MENU_FALLBACK_BLOCKED_CONTROLS do
		local h = Natives.MENU_FALLBACK_BLOCKED_CONTROLS[i]
		assert_eq(allowed_set[h], nil, string.format("fallback blocked 0x%08X does not overlap allowed", h))
		assert_eq(blocked_set[h], nil, string.format("no duplicate fallback blocked hash 0x%08X", h))
		blocked_set[h] = true
	end
	assert_eq(#Natives.MENU_FALLBACK_BLOCKED_CONTROLS, 84, "84 fallback blocked controls")
	assert_eq(Natives.MENU_FALLBACK_RELATED_COUNT, 52, "52 related-safe phone/dpad/frontend entries")
	assert_eq(blocked_set[0x4CF871D0], true, "INPUT_PHONE blocked")
	assert_eq(blocked_set[0x68F04D71], true, "INPUT_PHONE_UP blocked")
	assert_eq(blocked_set[0x911CB09E], true, "INPUT_GAME_MENU_UP blocked")
	assert_eq(blocked_set[0x0DC15ADD], true, "INPUT_SCRIPT_PAD_UP blocked")
	assert_eq(blocked_set[0x6319DB71], true, "INPUT_FRONTEND_UP blocked")

	-- Normal path: DISABLE_ALL on groups 0 & 2 + critical phone/dpad explicit disables on 0 & 2 + ENABLE 12 look+move on 0
	m.reset_calls()
	assert_eq(Natives.block_game_controls_except_look_move(), true, "normal control block ok")
	assert_eq(m.count(H.DISABLE_ALL_CONTROL_ACTIONS), 2, "DISABLE_ALL called for groups 0 and 2")
	assert_eq(m.calls[1].hash, H.DISABLE_ALL_CONTROL_ACTIONS, "first call DISABLE_ALL")
	assert_eq(m.calls[1].args[1], 0, "first DISABLE_ALL group 0 (PLAYER)")
	assert_eq(m.count(H.DISABLE_CONTROL_ACTION), #Natives.MENU_CRITICAL_PHONE_DPAD * 2, "critical phone/dpad disabled explicitly on groups 0 and 2 even when DISABLE_ALL succeeds")
	assert_eq(m.count(H.ENABLE_CONTROL_ACTION), #Natives.MENU_ALLOWED_CONTROLS, "ENABLE called for all 12 allowed controls")
	local en_start = #m.calls - #Natives.MENU_ALLOWED_CONTROLS + 1
	for i = en_start, #m.calls do
		assert_eq(m.calls[i].hash, H.ENABLE_CONTROL_ACTION, "re-enable call hash")
		assert_eq(m.calls[i].sig, "i32,u32,b->", "ENABLE sig exact")
		assert_eq(m.calls[i].args[1], 0, "ENABLE group 0 (PLAYER)")
		assert_eq(m.calls[i].args[3], true, "ENABLE p2=true")
	end

	-- Fallback path: DISABLE_ALL throws -> uses DISABLE_CONTROL_ACTION on gameplay + frontend lists, still enables look+move
	local nat_env = getfenv(Natives.valid_entity)
	local orig_call = nat_env.vise.native.call
	nat_env.vise.native.call = function(hash: string, sig: string, ...: any): any
		if hash == H.DISABLE_ALL_CONTROL_ACTIONS then
			error("disable_all unsupported")
		end
		return orig_call(hash, sig, ...)
	end
	m.reset_calls()
	assert_eq(Natives.block_game_controls_except_look_move(), true, "fallback control block ok")
	assert_eq(m.count(H.DISABLE_CONTROL_ACTION), #Natives.MENU_FALLBACK_BLOCKED_CONTROLS + #Natives.MENU_FALLBACK_FRONTEND_BLOCKED, "fallback disables all gameplay + frontend hashes")
	assert_eq(m.count(H.ENABLE_CONTROL_ACTION), #Natives.MENU_ALLOWED_CONTROLS, "fallback still enables all 12 look+move controls")
	-- Verify phone/dpad use disable_related=true while VEH_ACCELERATE uses disable_related=false
	local saw_phone_rel = false
	local saw_accel_norel = false
	for i = 1, #m.calls do
		if m.calls[i].hash == H.DISABLE_CONTROL_ACTION then
			if m.calls[i].args[1] == 0 and m.calls[i].args[2] == 0x4CF871D0 and m.calls[i].args[3] == true then
				saw_phone_rel = true
			elseif m.calls[i].args[1] == 0 and m.calls[i].args[2] == 0x5B9FD4E2 and m.calls[i].args[3] == false then
				saw_accel_norel = true
			end
		end
	end
	assert_eq(saw_phone_rel, true, "INPUT_PHONE uses disable_related=true")
	assert_eq(saw_accel_norel, true, "INPUT_VEH_ACCELERATE uses disable_related=false")
	nat_env.vise.native.call = orig_call

	-- Thin wrappers reject negative/non-int control hashes cleanly
	assert_eq(Natives.disable_control_action(0, -1, false), false, "negative control rejected")
	assert_eq(Natives.enable_control_action(0, 1.5, true), false, "fractional control rejected")
	m.reset_calls()
	assert_eq(Natives.disable_all_controls(0), true, "disable_all_controls wrapper ok")
	assert_eq(Natives.disable_control_action(0, 0x07CE1E61, false), true, "disable_control_action wrapper ok")
	assert_eq(Natives.enable_control_action(0, 0xA987235F, true), true, "enable_control_action wrapper ok")
end)

-- 6. Bookmark restore post-action helpers & verified Xbox 1.0.2.1 hashes
with_mock(function(m)
	local ped = make_handle(21)
	local veh = make_handle(22)
	m.valid[ped] = true
	m.valid[veh] = true

	-- Verify exact DB-checked hashes (and confirm STOP_ENTITY_FIRE collision alias is NOT present)
	assert_eq(H.SET_VEHICLE_FIXED, "0x562E51A9867EED7D", "SET_VEHICLE_FIXED exact")
	assert_eq(H.SET_VEHICLE_DIRT_LEVEL, "0x116EA2F58A73CB9F", "SET_VEHICLE_DIRT_LEVEL exact")
	assert_eq(H.SET_VEHICLE_TYRE_FIXED, "0xE96DF8FD94B93678", "SET_VEHICLE_TYRE_FIXED exact")
	assert_eq(H.GET_PED_MAX_HEALTH, "0x17CDB10CB8FF5BE9", "GET_PED_MAX_HEALTH exact")
	assert_eq(H.GET_ENTITY_MAX_HEALTH, "0x92E8F3C3EA28A89F", "GET_ENTITY_MAX_HEALTH exact")
	assert_eq(H.SET_ENTITY_HEALTH, "0x742054EA53D89812", "SET_ENTITY_HEALTH exact")
	assert_eq(H.CLEAR_PLAYER_WANTED_LEVEL, "0x6D738559B1B46693", "CLEAR_PLAYER_WANTED_LEVEL exact")
	assert_eq(H.GET_PLAYER_WANTED_LEVEL, "0xF6740262543ACD06", "GET_PLAYER_WANTED_LEVEL exact")
	assert_eq(H.VI_RAISE_PLAYER_WANTED_LEVEL, "0x88C97E5E37D82C5F", "VI_RAISE_PLAYER_WANTED_LEVEL exact")
	assert_eq(H.RESTORE_PED_STAMINA, "0x76405DE098A97F2F", "RESTORE_PED_STAMINA exact")
	assert_eq(H.STOP_FIRE_IN_RANGE, "0x42BDE8F724C70DB8", "STOP_FIRE_IN_RANGE exact")
	assert_eq(H.STOP_ENTITY_FIRE, nil, "aliased STOP_ENTITY_FIRE omitted")
	assert_eq(H.SET_VEHICLE_ON_GROUND_PROPERLY, "0xFE1F80AD8D9CCCDA", "SET_VEHICLE_ON_GROUND_PROPERLY exact")
	assert_eq(H.GET_ENTITY_UPRIGHT_VALUE, "0xAE9F3C41A9C67419", "GET_ENTITY_UPRIGHT_VALUE exact")

	local nat_env = getfenv(Natives.valid_entity)
	local orig_call = nat_env.vise.native.call
	local veh_eng = 300.0
	local veh_body = 400.0
	local veh_any_burst = true
	local wanted_stars = 3
	local ped_max_hp = 200
	local ground_ok = false
	local upright = -0.8
	nat_env.vise.native.call = function(hash: string, sig: string, ...: any): any
		local args = { ... }
		if hash == H.GET_VEHICLE_ENGINE_HEALTH then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return veh_eng
		elseif hash == H.GET_VEHICLE_BODY_HEALTH then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return veh_body
		elseif hash == H.IS_VEHICLE_ANY_TYRE_BURST then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return veh_any_burst
		elseif hash == H.GET_PED_MAX_HEALTH then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return ped_max_hp
		elseif hash == H.GET_ENTITY_MAX_HEALTH then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return 250
		elseif hash == H.GET_PLAYER_WANTED_LEVEL then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return wanted_stars
		elseif hash == H.GET_ENTITY_COORDS then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return 10.0, 20.0, 30.0
		elseif hash == H.SET_VEHICLE_ON_GROUND_PROPERLY then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return ground_ok
		elseif hash == H.GET_ENTITY_UPRIGHT_VALUE then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return upright
		elseif hash == H.GET_ENTITY_ROTATION then table.insert(m.calls, { hash = hash, sig = sig, args = args }); return 180.0, 5.0, 90.0
		end
		return orig_call(hash, sig, ...)
	end

	m.reset_calls()
	assert_eq(Natives.repair_vehicle_full(veh), true, "repair_vehicle_full ok")
	assert_eq(m.count(H.SET_VEHICLE_FIXED), 1, "calls SET_VEHICLE_FIXED")
	assert_eq(m.count(H.SET_VEHICLE_ENGINE_HEALTH), 1, "restores engine health < 1000")
	assert_eq(m.count(H.SET_VEHICLE_BODY_HEALTH), 1, "restores body health < 1000")
	assert_eq(m.count(H.SET_VEHICLE_DIRT_LEVEL), 1, "cleans dirt level")
	assert_eq(m.count(H.SET_VEHICLE_TYRE_FIXED), 8, "fixes all 8 tyres when burst")

	m.reset_calls()
	assert_eq(Natives.heal_player(ped), true, "heal_player ok")
	assert_eq(m.last_call(H.SET_ENTITY_HEALTH).args[2], 200, "heals to GET_PED_MAX_HEALTH")

	ped_max_hp = 0
	m.reset_calls()
	assert_eq(Natives.heal_player(ped), true, "heal_player falls back to GET_ENTITY_MAX_HEALTH")
	assert_eq(m.last_call(H.SET_ENTITY_HEALTH).args[2], 250, "heals to fallback max health 250")

	m.reset_calls()
	assert_eq(Natives.clear_wanted(ped), true, "clear_wanted ok")
	assert_eq(m.count(H.CLEAR_PLAYER_WANTED_LEVEL), 1, "calls CLEAR_PLAYER_WANTED_LEVEL")
	assert_eq(m.count(H.VI_RAISE_PLAYER_WANTED_LEVEL), 1, "fallback zeroes wanted when still > 0")

	m.reset_calls()
	assert_eq(Natives.refill_stamina(ped), true, "refill_stamina ok")
	assert_eq(m.last_call(H.RESTORE_PED_STAMINA).args[2], 1.0, "restores stamina fraction 1.0")

	Natives.cal.focus_slot = 0
	Natives.cal.focus_m_max = 100.0
	Natives.cal.focus_pin_mode = "meter"
	m.reset_calls()
	assert_eq(Natives.refill_focus(ped), true, "refill_focus ok")
	assert_eq(m.last_call(H.SET_SPECIAL_ABILITY_METER).args[3], 100.0, "refills focus meter to m_max")

	m.reset_calls()
	assert_eq(Natives.extinguish_fire_around(veh, 10.0), true, "extinguish_fire_around ok")
	assert_eq(m.count(H.STOP_FIRE_IN_RANGE), 1, "calls STOP_FIRE_IN_RANGE")
	assert_near(m.last_call(H.STOP_FIRE_IN_RANGE).args[4], 10.0, 1e-6, "uses requested radius")

	m.reset_calls()
	assert_eq(Natives.flip_vehicle_upright(veh), true, "flip_vehicle_upright fallback ok")
	assert_eq(m.count(H.SET_VEHICLE_ON_GROUND_PROPERLY), 1, "calls SET_VEHICLE_ON_GROUND_PROPERLY")
	assert_eq(m.count(H.SET_ENTITY_ROTATION), 1, "fallback levels upside-down vehicle")
	assert_near(m.last_call(H.SET_ENTITY_ROTATION).args[4], 90.0, 1e-6, "preserves yaw rz=90")

	-- Invalid handle guards return false with zero native writes
	m.reset_calls()
	assert_eq(Natives.repair_vehicle_full(make_handle(999)), false, "repair invalid false")
	assert_eq(Natives.heal_player(make_handle(999)), false, "heal invalid false")
	assert_eq(Natives.clear_wanted(make_handle(999)), false, "clear_wanted invalid false")
	assert_eq(Natives.refill_stamina(make_handle(999)), false, "refill_stamina invalid false")
	assert_eq(Natives.refill_focus(make_handle(999)), false, "refill_focus invalid false")
	assert_eq(Natives.extinguish_fire_around(make_handle(999)), false, "extinguish invalid false")
	assert_eq(Natives.flip_vehicle_upright(make_handle(999)), false, "flip invalid false")

	nat_env.vise.native.call = orig_call
end)

-- 7. Faulting-hash unconditional block + per-hash circuit breaker + native_fail_count
with_mock(function(m)
	Natives.reset_native_faults()
	assert_eq(Natives.get_native_fail_count(), 0, "fail count starts 0")
	m.reset_calls()

	-- Live-faulting hashes MUST NEVER invoke vise.native.call!
	local ok_gz, err_gz = Natives.safe_call(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, "v3,sbuf,sbuf->b", 0, 0, 10, Natives.bufs.ground_z, Natives.bufs.ground_n)
	assert_eq(ok_gz, false, "faulting GET_GROUND_Z blocked")
	assert_eq(err_gz, "faulting_hash_blocked", "explicit faulting_hash_blocked error")
	local ok_cv = Natives.safe_call(H.GET_CLOSEST_VEHICLE, "v3,f32,u32,i32->h", 0, 0, 0, 10.0, 0, 0)
	assert_eq(ok_cv, false, "faulting GET_CLOSEST_VEHICLE blocked")
	local ok_rv = Natives.safe_call(H.GET_RANDOM_VEHICLE_IN_SPHERE, "v3,f32,u64,i32->h", 0, 0, 0, 10.0, 0, 0)
	assert_eq(ok_rv, false, "faulting GET_RANDOM_VEHICLE_IN_SPHERE blocked")
	assert_eq(#m.calls, 0, "zero underlying native calls issued for faulting hashes")
	assert_eq(Natives.get_native_fail_count(), 3, "counted 1 blocked event per distinct faulting hash")
	-- Repeat hit does not spam fail count
	Natives.safe_call(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, "v3,sbuf,sbuf->b", 0, 0, 10, Natives.bufs.ground_z, Natives.bufs.ground_n)
	assert_eq(Natives.get_native_fail_count(), 3, "repeat faulting hit does not inflate count")
	assert_eq(Natives.is_hash_blocked(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD), true, "is_hash_blocked true")

	-- Dynamic circuit breaker opens after 3 CONSECUTIVE faults; success resets the streak.
	local nat_env = getfenv(Natives.valid_entity)
	local orig_call = nat_env.vise.native.call
	local thrown_calls = 0
	local flaky_calls = 0
	local flaky_fail = true
	nat_env.vise.native.call = function(hash: string, sig: string, ...: any): any
		if hash == "0xDEADBEEF00000001" then
			thrown_calls += 1
			error("boom")
		elseif hash == "0xDEADBEEF00000002" then
			flaky_calls += 1
			if flaky_fail then
				error("transient")
			end
			return 42
		end
		return orig_call(hash, sig, ...)
	end
	-- 2 faults -> 1 success -> 2 faults MUST stay enabled!
	flaky_fail = true
	assert_eq(Natives.safe_call("0xDEADBEEF00000002", "->"), false, "flaky fault 1")
	assert_eq(Natives.safe_call("0xDEADBEEF00000002", "->"), false, "flaky fault 2")
	assert_eq(Natives.is_hash_blocked("0xDEADBEEF00000002"), false, "2 faults do not trip breaker")
	flaky_fail = false
	local ok_fl, val_fl = Natives.safe_call("0xDEADBEEF00000002", "->")
	assert_eq(ok_fl, true, "flaky recovery succeeds")
	assert_eq(val_fl, 42, "flaky recovery returns value")
	assert_eq(Natives.get_hash_fail_counts()["0xDEADBEEF00000002"], 0, "success resets consecutive streak")
	flaky_fail = true
	assert_eq(Natives.safe_call("0xDEADBEEF00000002", "->"), false, "flaky fault 3 after reset")
	assert_eq(Natives.safe_call("0xDEADBEEF00000002", "->"), false, "flaky fault 4 after reset")
	assert_eq(Natives.is_hash_blocked("0xDEADBEEF00000002"), false, "2 faults -> 1 success -> 2 faults stays enabled")
	assert_eq(flaky_calls, 5, "all 5 flaky calls executed")

	-- 3 consecutive faults DO trip the circuit breaker.
	for _ = 1, 5 do
		Natives.safe_call("0xDEADBEEF00000001", "->")
	end
	assert_eq(thrown_calls, 3, "circuit-breaker stopped calling after 3 consecutive faults")
	assert_eq(Natives.is_hash_blocked("0xDEADBEEF00000001"), true, "circuit-breaker marked hash blocked")
	assert_eq(Natives.get_native_fail_count(), 10, "native_fail_count tracks 3 static + 4 flaky + 3 consecutive faults")

	-- Optional calibration booleans eng_hp_is_int / petrol_hp_is_int / rewind_wheel_spin_ok
	local app, rej = Natives.apply_calibration({ rewind_wheel_spin_ok = false, eng_hp_is_int = true, petrol_hp_is_int = false })
	assert_eq(app, 3, "new rewind calibration fields applied")
	assert_eq(rej, 0, "zero rejected")
	assert_eq(Natives.cal.rewind_wheel_spin_ok, false, "rewind_wheel_spin_ok updated")
	assert_eq(Natives.cal.eng_hp_is_int, true, "eng_hp_is_int updated")
	assert_eq(Natives.cal.petrol_hp_is_int, false, "petrol_hp_is_int updated")
	_, rej = Natives.apply_calibration({ rewind_wheel_spin_ok = "bad", eng_hp_is_int = 1, petrol_hp_is_int = 0 })
	assert_eq(rej, 3, "invalid rewind calibration types rejected")

	nat_env.vise.native.call = orig_call
	Natives.reset_native_faults()
	assert_eq(Natives.get_native_fail_count(), 0, "reset_native_faults clears counter")
end)

print(string.format("test_natives PASS (%d assertions passed, %d failed)", passed, failed))
