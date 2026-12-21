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
	-- Verify zero poisoned aliases & exact verified hex hashes (+ world/streaming/switch hashes non-nil)
	assert_eq(H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD, "0x9CE61954D5D63565", "GET_GROUND_Z hash intact")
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

	for i = 1, #Natives.MENU_FALLBACK_BLOCKED_CONTROLS do
		local h = Natives.MENU_FALLBACK_BLOCKED_CONTROLS[i]
		assert_eq(allowed_set[h], nil, string.format("fallback blocked 0x%08X does not overlap allowed", h))
	end

	-- Normal path: DISABLE_ALL on groups 0 & 2, ENABLE on group 0 for all 12 look+move controls
	m.reset_calls()
	assert_eq(Natives.block_game_controls_except_look_move(), true, "normal control block ok")
	assert_eq(m.count(H.DISABLE_ALL_CONTROL_ACTIONS), 2, "DISABLE_ALL called for groups 0 and 2")
	assert_eq(m.calls[1].hash, H.DISABLE_ALL_CONTROL_ACTIONS, "first call DISABLE_ALL")
	assert_eq(m.calls[1].args[1], 0, "first DISABLE_ALL group 0 (PLAYER)")
	assert_eq(m.calls[2].hash, H.DISABLE_ALL_CONTROL_ACTIONS, "second call DISABLE_ALL")
	assert_eq(m.calls[2].args[1], 2, "second DISABLE_ALL group 2 (FRONTEND)")
	assert_eq(m.count(H.DISABLE_CONTROL_ACTION), 0, "no fallback DISABLE_CONTROL when DISABLE_ALL succeeds")
	assert_eq(m.count(H.ENABLE_CONTROL_ACTION), #Natives.MENU_ALLOWED_CONTROLS, "ENABLE called for all 12 allowed controls")
	for i = 3, #m.calls do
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
	nat_env.vise.native.call = orig_call

	-- Thin wrappers reject negative/non-int control hashes cleanly
	assert_eq(Natives.disable_control_action(0, -1, false), false, "negative control rejected")
	assert_eq(Natives.enable_control_action(0, 1.5, true), false, "fractional control rejected")
	m.reset_calls()
	assert_eq(Natives.disable_all_controls(0), true, "disable_all_controls wrapper ok")
	assert_eq(Natives.disable_control_action(0, 0x07CE1E61, false), true, "disable_control_action wrapper ok")
	assert_eq(Natives.enable_control_action(0, 0xA987235F, true), true, "enable_control_action wrapper ok")
end)

print(string.format("test_natives PASS (%d assertions passed, %d failed)", passed, failed))
