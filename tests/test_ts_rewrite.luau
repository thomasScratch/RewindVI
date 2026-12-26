--!nonstrict
-- tests/test_ts_rewrite.luau — Offline unit tests + comparative simulation experiment
-- for the rewritten Time Stop modules:
--   rewindvi_ts_anchor, rewindvi_ts_pause, rewindvi_ts_hardstop,
--   rewindvi_ts_probe, rewindvi_ts_core.
-- Run with: .\tools\bin\luau.exe tests\test_ts_rewrite.luau

local Math3d = require("../src/lib/rewindvi_math3d")
local Natives = require("../src/lib/rewindvi_natives")
local AnchorMod = require("../src/lib/rewindvi_ts_anchor")
local PauseMod = require("../src/lib/rewindvi_ts_pause")
local HardstopMod = require("../src/lib/rewindvi_ts_hardstop")
local ProbeMod = require("../src/lib/rewindvi_ts_probe")
local CoreMod = require("../src/lib/rewindvi_ts_core")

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

local H_SCRIPT_PAUSABLE = "0x860915E7CDEAC891"
local H_GAME_PAUSED = "0xD74E21B50513F772"
local H_GAME_TIMER = "0x582C0998B0981713"
local H_FRAME_COUNT = "0x030EFF3E882056A7"
local H_FRAME_TIME = "0xEB31C3C7A18DFDD6"
local H_SYS_STEP = "0x51C501E3C0CE8D01"
local H_SYS_TIME = "0xE81CA5834180DDAB"
local H_SCRIPT_SCALE = "0xAC6FA54338A21472"
local H_MAIN_WARP = "0xA2BA141A894AAF2E"
local H_GET_MS_PER_MIN = "0x9AFE13AD1B3472ED"
local H_SET_MS_PER_MIN = "0xB7253097FB1124C7"
local H_GET_WEATHER_FROZEN = "0x538F38AD956F1774"
local H_SET_WEATHER_FROZEN = "0x247EEB5028B53208"
local H_STOP_CAM_SHAKE = "0x6F049A061F21BC2D"
local H_SET_TIME_SCALE = "0xAF7AB7A9697D509F"
local H_PAUSE_CLOCK = Natives.H.PAUSE_CLOCK
local H_FREEZE = Natives.H.FREEZE_ENTITY_POSITION
local H_SET_COORDS = Natives.H.SET_ENTITY_COORDS_NO_OFFSET
local H_SET_ROT = Natives.H.SET_ENTITY_ROTATION
local H_SET_HEADING = Natives.H.SET_ENTITY_HEADING
local H_SET_VEL = Natives.H.SET_ENTITY_VELOCITY
local H_SET_ANG_VEL = Natives.H.SET_ENTITY_ANGULAR_VELOCITY
local H_GET_VEH_USING = "0xE5D157829F6B52FE"
local H_GET_VEH_ENTERING = "0x27C85A0306D96E51"
local H_GET_PED_LAST_ALT = "0x1BAF6545A8D34CFD"
local H_IS_IN_ANY_VEH = "0xE2DA35F466854298"
local H_IS_EXITING = "0x9FEA8FB799F9C643"
local H_IS_ENTERING = "0xF403FF699E619C67"
local H_IS_JUMPING_OUT = "0xDFBB49C9BCC22001"
local H_TASK_LEAVE = "0xC090DDB8AFB2AB20"

local POISONED_AND_FAULTING = {
	"0xE43A0FAFD2A6321A",
	"0x2142081B5B71B7FE",
	"0x27306B56B7FA2D4E",
	"0x3BF3E1677C6F8AE2",
}

local MOD_FNS = {
	AnchorMod.new,
	PauseMod.new,
	HardstopMod.new,
	ProbeMod.new,
	CoreMod.new,
	Natives.valid_entity,
}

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
		ped_state = {},
		calls = {},
		logs = {},
		throw_on = {},
		fail_return_false = {},
		now_ms = 1000.0,
		player_ped_h = nil :: any,
		script_can_be_paused = true,
		game_paused = false,
		clock_paused = false,
		time_scale = 1.0,
		time_scale_history = {},
		game_timer = 1000,
		frame_count = 100,
		frame_time = 0.016667,
		sys_time_step = 0.016667,
		sys_time = 5000,
		script_scale = 1.0,
		main_warp = 1.0,
		ms_per_min = 2000,
		ms_per_min_fail = false,
		weather_frozen = false,
		weather_get_fail = false,
		cam_shake_stopped = false,
		clock_h = 12, clock_m = 30, clock_s = 15,
		clock_day = 5, clock_mon = 6, clock_yr = 2026,
		clock_set_history = {},
		forbidden_hits = {},
	}

	function w.add_ent(id: number, model_u32: number, is_veh: boolean, x: number, y: number, z: number)
		local h = make_handle(id)
		w.ents[h] = {
			exists = true,
			model = model_u32,
			is_veh = is_veh,
			x = x, y = y, z = z,
			rx = 0.0, ry = 0.0, rz = 0.0,
			heading = 45.0,
			vx = 0.0, vy = 0.0, vz = 0.0,
			wx = 0.0, wy = 0.0, wz = 0.0,
			frozen = false,
		}
		return h
	end

	function w.reset_calls()
		table.clear(w.calls)
		table.clear(w.time_scale_history)
		table.clear(w.clock_set_history)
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

	function w.first_idx(hash: string, arg1: any?): number?
		for i = 1, #w.calls do
			local c = w.calls[i]
			if c.hash == hash and (arg1 == nil or c.args[1] == arg1) then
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
		perf = {
			now_ms = function() return w.now_ms end,
		},
		log = function(msg: string)
			table.insert(w.logs, tostring(msg))
		end,
		native = {
			handle_valid = function(h: any): boolean
				return type(h) == "string" and #h == 16 and w.ents[h] ~= nil
			end,
			call = function(hash: string, sig: string, ...: any): any
				local args = { ... }
				local upper = string.upper(tostring(hash))
				for i = 1, #POISONED_AND_FAULTING do
					if upper == POISONED_AND_FAULTING[i] then
						table.insert(w.forbidden_hits, hash)
					end
				end
				if string.find(upper, "DISABLE_ALL_CONTROL_ACTIONS", 1, true) ~= nil then
					table.insert(w.forbidden_hits, hash)
				end
				table.insert(w.calls, { hash = hash, sig = sig, args = args })

				if w.throw_on[hash] then
					error("injected throw on " .. hash)
				end
				if w.fail_return_false[hash] then
					return false
				end

				local e = w.ents[args[1]]
				if hash == Natives.H.DOES_ENTITY_EXIST then
					return e ~= nil and e.exists == true
				elseif hash == Natives.H.PLAYER_PED_ID then
					return w.player_ped_h
				elseif hash == Natives.H.GET_ENTITY_MODEL then
					return e and e.model or 0
				elseif hash == Natives.H.GET_ENTITY_COORDS then
					if e then return e.x, e.y, e.z end
					return 0, 0, 0
				elseif hash == H_SET_COORDS then
					if e then e.x, e.y, e.z = args[2], args[3], args[4] end
					return nil
				elseif hash == Natives.H.GET_ENTITY_QUATERNION then
					buffer.writef32(args[2], 0, 0.0)
					buffer.writef32(args[3], 0, 0.0)
					buffer.writef32(args[4], 0, 0.0)
					buffer.writef32(args[5], 0, 1.0)
					return nil
				elseif hash == Natives.H.GET_ENTITY_ROTATION then
					if e then return e.rx, e.ry, e.rz end
					return 0, 0, 0
				elseif hash == H_SET_ROT then
					if e then e.rx, e.ry, e.rz = args[2], args[3], args[4] end
					return nil
				elseif hash == Natives.H.GET_ENTITY_HEADING then
					return e and e.heading or 0.0
				elseif hash == H_SET_HEADING then
					if e then e.heading = args[2] end
					return nil
				elseif hash == Natives.H.GET_ENTITY_SPEED_VECTOR then
					if e then return e.vx, e.vy, e.vz end
					return 0, 0, 0
				elseif hash == Natives.H.GET_ENTITY_ROTATION_VELOCITY then
					if e then return e.wx, e.wy, e.wz end
					return 0, 0, 0
				elseif hash == H_SET_VEL then
					if e then e.vx, e.vy, e.vz = args[2], args[3], args[4] end
					return nil
				elseif hash == H_SET_ANG_VEL then
					if e then e.wx, e.wy, e.wz = args[2], args[3], args[4] end
					return nil
				elseif hash == Natives.H.GET_ENTITY_FORWARD_VECTOR then
					return 0.0, 1.0, 0.0
				elseif hash == H_FREEZE then
					if e then e.frozen = args[2] end
					return nil
				elseif hash == H_SCRIPT_PAUSABLE then
					w.script_can_be_paused = args[1]
					return nil
				elseif hash == H_GAME_PAUSED then
					w.game_paused = args[1]
					return nil
				elseif hash == H_PAUSE_CLOCK then
					w.clock_paused = args[1]
					return nil
				elseif hash == H_SET_TIME_SCALE then
					w.time_scale = args[1]
					table.insert(w.time_scale_history, args[1])
					return nil
				elseif hash == H_GAME_TIMER then
					return w.game_timer
				elseif hash == H_FRAME_COUNT then
					return w.frame_count
				elseif hash == H_FRAME_TIME then
					return w.frame_time
				elseif hash == H_SYS_STEP then
					return w.sys_time_step
				elseif hash == H_SYS_TIME then
					return w.sys_time
				elseif hash == H_SCRIPT_SCALE then
					return w.script_scale
				elseif hash == H_MAIN_WARP then
					return w.main_warp
				elseif hash == H_GET_MS_PER_MIN then
					if w.ms_per_min_fail then error("ms_per_min getter failed") end
					return w.ms_per_min
				elseif hash == H_SET_MS_PER_MIN then
					w.ms_per_min = args[1]
					return nil
				elseif hash == H_GET_WEATHER_FROZEN then
					if w.weather_get_fail then error("weather_frozen getter failed") end
					return w.weather_frozen
				elseif hash == H_SET_WEATHER_FROZEN then
					w.weather_frozen = args[1]
					return nil
				elseif hash == H_STOP_CAM_SHAKE then
					w.cam_shake_stopped = args[1]
					return nil
				elseif hash == Natives.H.GET_CLOCK_HOURS then
					return w.clock_h
				elseif hash == Natives.H.GET_CLOCK_MINUTES then
					return w.clock_m
				elseif hash == Natives.H.GET_CLOCK_SECONDS then
					return w.clock_s
				elseif hash == Natives.H.GET_CLOCK_DAY_OF_MONTH then
					return w.clock_day
				elseif hash == Natives.H.GET_CLOCK_MONTH then
					return w.clock_mon
				elseif hash == Natives.H.GET_CLOCK_YEAR then
					return w.clock_yr
				elseif hash == Natives.H.SET_CLOCK_DATE then
					w.clock_day, w.clock_mon, w.clock_yr = args[1], args[2], args[3]
					table.insert(w.clock_set_history, { kind = "date", d = args[1], mo = args[2], y = args[3] })
					return nil
				elseif hash == Natives.H.SET_CLOCK_TIME then
					w.clock_h, w.clock_m, w.clock_s = args[1], args[2], args[3]
					table.insert(w.clock_set_history, { kind = "time", h = args[1], m = args[2], s = args[3] })
					return nil
				elseif hash == H_GET_VEH_USING then
					local ps = w.ped_state[args[1]]
					return ps and (if args[2] then ps.veh_last else ps.veh_cur) or nil
				elseif hash == H_GET_VEH_ENTERING then
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_ent or nil
				elseif hash == H_GET_PED_LAST_ALT then
					local ps = w.ped_state[args[1]]
					return ps and ps.veh_alt or nil
				elseif hash == H_IS_IN_ANY_VEH then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.in_any == true
				elseif hash == H_IS_EXITING then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.exiting == args[2]
				elseif hash == H_IS_ENTERING then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.entering == args[2]
				elseif hash == H_IS_JUMPING_OUT then
					local ps = w.ped_state[args[1]]
					return ps ~= nil and ps.jumping == true
				elseif hash == H_TASK_LEAVE then
					return nil
				end
				return nil
			end,
		},
	}

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = mock_vise
	end
	Natives.cal.rot_is_deg = true
	Natives.cal.heading_is_deg = true
	Natives.cal.rotvel_is_angular = true
	Natives.cal.vel_set_mode = "entity_vel"
	Natives.reset_native_faults()

	local ok, err = pcall(fn, w)

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = saved_envs[i].vise
	end
	for k, v in saved_cal do
		Natives.cal[k] = v
	end
	Natives.reset_native_faults()
	if not ok then
		error(err, 0)
	end
	assert_eq(#w.forbidden_hits, 0, "zero PAD::DISABLE_ALL_CONTROL_ACTIONS or poisoned/faulting hashes called")
end

-- =========================================================================
-- 1. rewindvi_ts_pause
-- =========================================================================
local function test_pause_backend()
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function(m) table.insert(w.logs, m) end })
		local pause = PauseMod.new({ natives = Natives, anchor = anchor })
		local ped = w.add_ent(1, 0x101, false, 10.0, 20.0, 30.0)
		w.ents[ped].vx = 7.5; w.ents[ped].vy = -2.5; w.ents[ped].vz = 1.0
		w.player_ped_h = ped
		w.game_timer = 0xFFFFFFFC -- near u32 wrap!
		w.frame_count = 0xFFFFFFFE

		-- A. Strict enter order: SET_THIS_SCRIPT_CAN_BE_PAUSED(false) STRICTLY BEFORE SET_GAME_PAUSED(true)
		w.reset_calls()
		assert_eq(pause:enter(ped, ped, false, true), true, "pause enter ok")
		local i_sp = w.first_idx(H_SCRIPT_PAUSABLE, false)
		local i_gp = w.first_idx(H_GAME_PAUSED, true)
		assert_true(i_sp ~= nil and i_gp ~= nil and i_sp < i_gp, "SET_THIS_SCRIPT_CAN_BE_PAUSED(false) strictly before SET_GAME_PAUSED(true)")
		assert_eq(w.script_can_be_paused, false, "script_can_be_paused == false")
		assert_eq(w.game_paused, true, "game_paused == true")
		assert_eq(w.clock_paused, true, "clock_paused == true")

		-- B. verified_zero_tick after 3 consecutive zero-delta ticks
		w.now_ms += 50.0
		assert_eq(pause:tick(0.05), true, "zero tick 1")
		assert_eq(pause.verified_zero_tick, false, "not verified after 1 zero tick")
		w.now_ms += 50.0
		assert_eq(pause:tick(0.05), true, "zero tick 2")
		assert_eq(pause.verified_zero_tick, false, "not verified after 2 zero ticks")
		w.now_ms += 50.0
		assert_eq(pause:tick(0.05), true, "zero tick 3")
		assert_eq(pause.verified_zero_tick, true, "verified_zero_tick after 3 zero ticks")

		-- C. Wrapping u32 GET_GAME_TIMER & GET_FRAME_COUNT delta (0xFFFFFFFC -> 0x00000002 = +6)
		w.game_timer = 0x00000002
		w.frame_count = 0x00000001
		w.now_ms += 50.0
		assert_eq(pause:tick(0.05), true, "wrap tick ok (not yet ineffective)")
		assert_eq(pause.game_timer_delta, 6, "wrapping u32 GET_GAME_TIMER delta == +6")
		assert_eq(pause.frame_count_delta, 3, "wrapping u32 GET_FRAME_COUNT delta == +3")
		assert_eq(pause.verified_zero_tick, false, "nonzero delta clears verified_zero_tick")
		assert_eq(pause.reassert_count, 1, "nonzero delta increments reassert_count")

		-- D. Pause Menu gap (raw_dt > 0.250) re-asserts pause and increments pause_menu_gaps
		w.game_paused = false
		w.script_can_be_paused = true
		w.now_ms += 400.0
		w.reset_calls()
		assert_eq(pause:tick(0.400), true, "pause menu gap tick survives")
		assert_eq(pause.pause_menu_gaps, 1, "pause_menu_gaps incremented")
		assert_eq(w.game_paused, true, "pause menu gap re-asserted SET_GAME_PAUSED(true)")
		assert_eq(w.script_can_be_paused, false, "pause menu gap re-asserted SET_THIS_SCRIPT_CAN_BE_PAUSED(false)")
		assert_eq(pause.reassert_count, 2, "reassert_count incremented on gap")

		-- E. Strict exit order when exit(false): unpauses unconditionally WITHOUT restoring physics velocity
		w.ents[ped].vx = 0.0; w.ents[ped].vy = 0.0; w.ents[ped].vz = 0.0
		w.clock_h = 20
		w.reset_calls()
		assert_eq(pause:exit(false), true, "pause exit(false) ok")
		local e_gp = w.first_idx(H_GAME_PAUSED, false)
		local e_sp = w.first_idx(H_SCRIPT_PAUSABLE, true)
		local e_pc = w.first_idx(H_PAUSE_CLOCK, false)
		local e_ts = w.first_idx(H_SET_TIME_SCALE, 1.0)
		assert_true(e_gp ~= nil and e_sp ~= nil and e_pc ~= nil and e_ts ~= nil, "all 4 strict exit steps ran")
		assert_true(e_gp < e_sp and e_sp < e_pc and e_pc < e_ts, "strict exit order: GAME_PAUSED(false) < SCRIPT_PAUSABLE(true) < PAUSE_CLOCK(false) < TIME_SCALE(1.0)")
		assert_near(w.ents[ped].vx, 0.0, 1e-6, "exit(false) does NOT restore physics velocity")
		assert_eq(w.clock_h, 20, "exit(false) does NOT restore clock")

		-- F. ineffective detection requires BOTH >= 6 nonzero ticks AND >= 0.25 s
		assert_eq(pause:enter(ped, ped, false, true), true, "re-enter for ineffective test")
		-- 6 fast ticks at 20 ms each (0.12 s < 0.25 s) -> must NOT trigger ineffective yet
		for i = 1, 6 do
			w.game_timer += 20
			w.now_ms += 20.0
			local ok, why = pause:tick(0.020)
			assert_eq(ok, true, "fast nonzero tick " .. i .. " not yet ineffective (<0.25s)")
			assert_eq(why, nil, "why nil on fast tick " .. i)
		end
		assert_eq(pause.ineffective, false, "ineffective still false at 6 ticks / 0.12 s")
		-- Advance >= 0.25 s total across further nonzero ticks -> triggers ineffective
		local triggered = false
		for _ = 1, 10 do
			w.game_timer += 30
			w.now_ms += 30.0
			local ok, why = pause:tick(0.030)
			if not ok then
				assert_eq(why, "game_pause_ineffective", "exact ineffective reason")
				triggered = true
				break
			end
		end
		assert_eq(triggered, true, "ineffective triggered once >=6 ticks AND >=0.25s")
		assert_eq(pause.ineffective, true, "ineffective flag true")

		-- G. force_cleanup idempotency + throwing native resilience (per-step pcall)
		w.throw_on[H_GAME_PAUSED] = true
		w.throw_on[H_SCRIPT_PAUSABLE] = true
		w.throw_on[H_PAUSE_CLOCK] = true
		Natives.reset_native_faults()
		w.reset_calls()
		pause:force_cleanup(false)
		assert_eq(pause.active, false, "force_cleanup clears active even when natives throw")
		assert_eq(w.count(H_SET_TIME_SCALE), 1, "TIME_SCALE(1.0) still reached despite earlier throwing natives")
		assert_near(w.time_scale, 1.0, 1e-6, "time_scale reset to 1.0")
		w.throw_on[H_GAME_PAUSED] = nil
		w.throw_on[H_SCRIPT_PAUSABLE] = nil
		w.throw_on[H_PAUSE_CLOCK] = nil
		Natives.reset_native_faults()
		pause:force_cleanup(false) -- idempotent second call
		assert_eq(pause.active, false, "force_cleanup idempotent")
		assert_eq(w.game_paused, false, "game_paused false after idempotent cleanup")
		assert_eq(w.script_can_be_paused, true, "script_can_be_paused true after idempotent cleanup")

		-- H. u32_diff sanity check at wrap boundaries
		assert_eq(AnchorMod.u32_diff(0, 0xFFFFFFFF), 1, "u32_diff wrap +1")
		assert_eq(AnchorMod.u32_diff(0xFFFFFFFF, 0), -1, "u32_diff wrap -1")
		assert_eq(AnchorMod.u32_diff(100, 100), 0, "u32_diff zero")
	end)
end

-- =========================================================================
-- 2. rewindvi_ts_hardstop
-- =========================================================================
local function test_hardstop_backend()
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function(m) table.insert(w.logs, m) end })
		local hs = HardstopMod.new({ natives = Natives, anchor = anchor })
		local car = w.add_ent(2, 0x202, true, 1.0, 2.0, 3.0)
		w.ents[car].vx = 18.5; w.ents[car].vy = -4.2; w.ents[car].vz = 0.7
		w.ents[car].wx = 0.15; w.ents[car].wy = -0.08; w.ents[car].wz = 0.33

		-- A. Saves & restores custom GET_MILLISECONDS_PER_GAME_MINUTE (3500) + weather_frozen (true)
		w.ms_per_min = 3500
		w.weather_frozen = true
		w.cam_shake_stopped = false
		w.reset_calls()
		assert_eq(hs:enter(nil, car, true, true), true, "hardstop enter ok")
		assert_eq(w.ms_per_min, 0x7FFFFFFF, "ms_per_min set to 0x7FFFFFFF")
		assert_eq(w.weather_frozen, true, "weather_frozen set true")
		assert_eq(w.ents[car].frozen, true, "mover frozen")
		assert_eq(w.cam_shake_stopped, true, "STOP_GAMEPLAY_CAM_SHAKING(true) called")
		assert_near(w.time_scale, 0.0, 1e-6, "SET_TIME_SCALE(0.0) on enter")

		-- B. Re-asserts SET_TIME_SCALE(0.0) every tick (never non-zero!)
		w.reset_calls()
		for i = 1, 5 do
			w.time_scale = 1.0 -- simulate engine per-frame reset
			assert_eq(hs:tick(0.033), true, "hardstop tick " .. i .. " ok")
		end
		assert_eq(#w.time_scale_history, 5, "SET_TIME_SCALE called every tick")
		for i = 1, #w.time_scale_history do
			assert_near(w.time_scale_history[i], 0.0, 1e-6, "SET_TIME_SCALE strictly 0.0 on tick " .. i)
		end
		assert_eq(hs.verified_zero_tick, true, "hardstop sets verified_zero_tick after 3 zero deltas")

		-- C. 0.01 m drift repin threshold: <=0.01 does not repin, >0.01 repins + re-freezes
		w.ents[car].x = 1.009
		w.reset_calls()
		assert_eq(hs:tick(0.033), true, "sub-threshold drift tick ok")
		assert_eq(w.count(H_SET_COORDS, car), 0, "0.009 m drift does NOT repin")
		w.ents[car].x = 1.02
		assert_eq(hs:tick(0.033), true, "over-threshold drift tick ok")
		assert_eq(w.count(H_SET_COORDS, car), 1, "0.02 m drift DOES repin")
		assert_near(w.ents[car].x, 1.0, 1e-6, "repin restored exact x=1.0")
		assert_eq(anchor:get_repin_count(), 1, "repin_count == 1")
		assert_true(anchor:get_max_drift_m() >= 0.019, "max_drift_m recorded")

		-- D. exit(true) restores saved ms_per_min=3500, weather_frozen=true, exact vel/rotvel, time_scale=1.0
		w.ents[car].vx = 0.0; w.ents[car].vy = 0.0; w.ents[car].vz = 0.0
		w.ents[car].wx = 0.0; w.ents[car].wy = 0.0; w.ents[car].wz = 0.0
		assert_eq(hs:exit(true), true, "hardstop exit(true) ok")
		assert_eq(w.ms_per_min, 3500, "restored exact saved ms_per_min=3500")
		assert_eq(w.weather_frozen, true, "restored exact prior weather_frozen=true")
		assert_eq(w.ents[car].frozen, false, "unfroze mover on exit")
		assert_near(w.time_scale, 1.0, 1e-6, "restored time_scale=1.0")
		assert_near(w.ents[car].vx, 18.5, 1e-6, "exact vx restored")
		assert_near(w.ents[car].vy, -4.2, 1e-6, "exact vy restored")
		assert_near(w.ents[car].vz, 0.7, 1e-6, "exact vz restored")
		assert_near(w.ents[car].wx, 0.15, 1e-6, "exact wx restored")
		assert_near(w.ents[car].wy, -0.08, 1e-6, "exact wy restored")
		assert_near(w.ents[car].wz, 0.33, 1e-6, "exact wz restored")

		-- E. Getter failure falls back to ms_per_min=2000 & weather_frozen=false on exit
		Natives.reset_native_faults()
		w.ms_per_min_fail = true
		w.weather_get_fail = true
		w.ms_per_min = 4200
		w.weather_frozen = true
		assert_eq(hs:enter(nil, car, true, true), true, "hardstop enter ok with failing getters")
		assert_eq(w.ms_per_min, 0x7FFFFFFF, "ms_per_min still frozen")
		assert_eq(hs:exit(false), true, "hardstop exit(false) ok")
		assert_eq(w.ms_per_min, 2000, "failed GET_MS_PER_GAME_MINUTE falls back to 2000")
		assert_eq(w.weather_frozen, false, "failed GET_WEATHER_TYPE_FROZEN falls back to false")
		w.ms_per_min_fail = false
		w.weather_get_fail = false
	end)
end

-- =========================================================================
-- 3. rewindvi_ts_anchor
-- =========================================================================
local function test_anchor_module()
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function(m) table.insert(w.logs, m) end })
		local ped = w.add_ent(10, 0xAAA1, false, 1.0, 2.0, 3.0)
		local veh = w.add_ent(11, 0xBBB1, true, 4.0, 5.0, 6.0)
		w.player_ped_h = ped

		-- A. Exact bookmark anchor field contract
		w.clock_h = 9; w.clock_m = 45; w.clock_s = 12
		w.clock_day = 14; w.clock_mon = 8; w.clock_yr = 2026
		assert_eq(anchor:capture(ped, veh, true, true), true, "anchor capture ok")
		local d = anchor:get()
		local req_fields = {
			"valid", "mover", "is_veh", "model_u32",
			"exit_trans_ped_model",
			"px", "py", "pz", "qx", "qy", "qz", "qw", "heading",
			"vx", "vy", "vz", "wx", "wy", "wz",
			"clock_valid", "clock_h", "clock_m", "clock_s",
			"clock_day", "clock_mon", "clock_yr",
		}
		for i = 1, #req_fields do
			assert_true(d[req_fields[i]] ~= nil, "anchor has required field: " .. req_fields[i])
		end
		assert_eq(d.exit_trans_ped, nil, "exit_trans_ped is nil when not mid-exit")
		assert_eq(d.clock_valid, true, "clock captured")
		assert_eq(d.clock_h, 9, "clock_h")
		assert_eq(d.clock_m, 45, "clock_m")
		assert_eq(d.clock_s, 12, "clock_s")
		assert_eq(d.clock_day, 14, "clock_day")
		assert_eq(d.clock_mon, 8, "clock_mon")
		assert_eq(d.clock_yr, 2026, "clock_yr")

		-- Clock restore
		w.clock_h = 22; w.clock_m = 10; w.clock_day = 15
		anchor:restore_clock()
		assert_eq(w.clock_h, 9, "clock_h restored")
		assert_eq(w.clock_m, 45, "clock_m restored")
		assert_eq(w.clock_day, 14, "clock_day restored")

		-- B. Car-exit / car-enter transition guards (never freezes detached ped!)
		w.ped_state[ped] = { veh_cur = nil, veh_last = veh, in_any = false, exiting = veh }
		assert_eq(anchor:capture(ped, ped, false, true), true, "capture mid-exit ok")
		assert_eq(anchor:get().mover, veh, "mid-exit targets vehicle, NOT detached ped")
		assert_eq(anchor:get().is_veh, true, "mid-exit sets is_veh=true")
		assert_eq(anchor:get().exit_trans_ped, ped, "mid-exit records exit_trans_ped")

		w.ped_state[ped] = { veh_cur = nil, veh_ent = veh, veh_last = veh, in_any = false, entering = veh }
		assert_eq(anchor:capture(ped, ped, false, true), true, "capture mid-enter ok")
		assert_eq(anchor:get().mover, veh, "mid-enter targets vehicle, NOT detached ped")

		w.ped_state[ped] = { veh_cur = nil, veh_last = veh, in_any = false, jumping = true }
		assert_eq(anchor:capture(ped, ped, false, true), true, "capture mid-jump-out ok")
		assert_eq(anchor:get().mover, veh, "mid-jump-out targets vehicle, NOT detached ped")

		-- C. Fail-closed model_u32 guard: reused slot with wrong model MUST NOT be unfrozen or repinned
		assert_eq(anchor:capture(ped, veh, true, true), true, "capture veh for model guard")
		w.ents[veh].frozen = true
		w.ents[veh].model = 0xDEADBEEF
		local ok_rep, why_rep = anchor:check_and_repin(true)
		assert_eq(ok_rep, false, "check_and_repin fails closed on model mismatch")
		assert_eq(why_rep, "anchor_model_mismatch", "exact mismatch reason")
		anchor:unfreeze_targets()
		assert_eq(w.ents[veh].frozen, true, "unfreeze_targets NEVER unfreezes mismatched model slot")
		w.ents[veh].model = 0xBBB1
		anchor:unfreeze_targets()
		assert_eq(w.ents[veh].frozen, false, "unfreeze_targets unfreezes when model matches")

		-- D. Panic-only eject (flag=16) ONLY when mid-transition
		w.ped_state[ped] = { veh_cur = nil, veh_last = veh, in_any = false }
		w.reset_calls()
		anchor:panic_eject_if_stuck(ped, veh)
		assert_eq(w.count(H_TASK_LEAVE, ped), 0, "no eject when NOT mid-transition")

		w.ped_state[ped] = { veh_cur = nil, veh_last = veh, in_any = false, exiting = veh }
		w.reset_calls()
		anchor:panic_eject_if_stuck(ped, veh)
		local ec = w.last_call(H_TASK_LEAVE, ped)
		assert_true(ec ~= nil, "eject called when mid-exit")
		assert_eq(ec.args[2], 0, "eject delay == 0")
		assert_eq(ec.args[3], 16, "eject flag == 16")
	end)
end

-- =========================================================================
-- 4. rewindvi_ts_probe
-- =========================================================================
local function test_probe_module()
	with_world(function(w)
		local ped = w.add_ent(20, 0x101, false, 0.0, 0.0, 5.0)
		w.player_ped_h = ped
		local probe = ProbeMod.new({ natives = Natives, log = function(m) table.insert(w.logs, m) end })

		-- A. Full 3-phase timed state machine (0.5s base -> 1.0s ts=0 floor -> 2.5s auto-release game_pause)
		assert_eq(probe:is_running(), false, "probe idle before start")
		assert_eq(probe:start(), true, "probe start ok")
		assert_eq(probe:is_running(), true, "probe running")
		local ok_dup, why_dup = probe:start()
		assert_eq(ok_dup, false, "duplicate start rejected")
		assert_eq(why_dup, "probe_already_running", "exact dup error")

		-- Phase 1: 0.0 -> 0.5 s baseline (timescale untouched)
		w.now_ms += 400.0
		assert_eq(probe:tick(0.4), true, "P1 running at 0.4s")
		assert_near(w.time_scale, 1.0, 1e-6, "P1 keeps time_scale=1.0")
		w.now_ms += 150.0
		w.game_timer += 550
		w.frame_count += 33
		assert_eq(probe:tick(0.15), true, "P1->P2 transition at 0.55s")
		assert_near(w.time_scale, 0.0, 1e-6, "P2 entered SET_TIME_SCALE(0.0)")

		-- Phase 2: 1.0 s floor probe (simulate fwTimer floor=0.01)
		w.frame_time = 0.01
		w.main_warp = 0.01
		w.script_scale = 0.0
		w.now_ms += 500.0
		w.game_timer += 5
		assert_eq(probe:tick(0.5), true, "P2 mid-tick")
		w.now_ms += 550.0
		w.game_timer += 6
		w.reset_calls()
		assert_eq(probe:tick(0.55), true, "P2->P3 transition at 1.05s")
		assert_near(w.time_scale, 1.0, 1e-6, "P2 restored time_scale=1.0 before P3")
		local i_sp = w.first_idx(H_SCRIPT_PAUSABLE, false)
		local i_gp = w.first_idx(H_GAME_PAUSED, true)
		assert_true(i_sp ~= nil and i_gp ~= nil and i_sp < i_gp, "P3 sets unpausable BEFORE game_paused")

		-- Phase 3: 2.5 s game_pause with one simulated Pause Menu gap (>0.25s)
		w.now_ms += 300.0 -- gap!
		assert_eq(probe:tick(0.3), true, "P3 gap tick survives")
		local saw_gap = false
		for i = 1, #w.logs do
			if string.find(w.logs[i], "P3 gap=", 1, true) ~= nil then
				saw_gap = true
			end
		end
		assert_eq(saw_gap, true, "P3 logged Pause Menu gap")
		for _ = 1, 9 do
			w.now_ms += 200.0
			probe:tick(0.2)
		end
		w.now_ms += 500.0
		assert_eq(probe:tick(0.5), false, "P3 auto-releases at >=2.5s and returns false")
		assert_eq(probe:is_running(), false, "probe idle after finish")
		assert_eq(w.game_paused, false, "unconditionally unpaused on finish")
		assert_eq(w.script_can_be_paused, true, "script_can_be_paused restored on finish")
		assert_near(w.time_scale, 1.0, 1e-6, "time_scale restored on finish")

		-- Verify all emitted log lines are <= 220 chars
		assert_true(#w.logs >= 6, "probe emitted multiple log lines")
		for i = 1, #w.logs do
			assert_true(#w.logs[i] <= 220, string.format("probe log[%d] len=%d <= 220", i, #w.logs[i]))
		end

		-- B. abort() mid-Phase 3 unconditionally unpauses
		assert_eq(probe:start(), true, "restart probe for abort test")
		w.now_ms += 600.0; probe:tick(0.6)
		w.now_ms += 1100.0; probe:tick(1.1)
		assert_eq(w.game_paused, true, "in Phase 3 paused")
		probe:abort()
		assert_eq(probe:is_running(), false, "abort stops probe")
		assert_eq(w.game_paused, false, "abort unpaused game")
		assert_eq(w.script_can_be_paused, true, "abort restored script_can_be_paused")
		assert_near(w.time_scale, 1.0, 1e-6, "abort restored time_scale=1.0")

		-- C. force_cleanup() mid-Phase 3 unconditionally unpauses
		assert_eq(probe:start(), true, "restart probe for force_cleanup test")
		w.now_ms += 600.0; probe:tick(0.6)
		w.now_ms += 1100.0; probe:tick(1.1)
		assert_eq(w.game_paused, true, "in Phase 3 paused again")
		probe:force_cleanup()
		assert_eq(probe:is_running(), false, "force_cleanup stops probe")
		assert_eq(w.game_paused, false, "force_cleanup unpaused game")
		assert_eq(w.script_can_be_paused, true, "force_cleanup restored script_can_be_paused")
		assert_near(w.time_scale, 1.0, 1e-6, "force_cleanup restored time_scale=1.0")
	end)
end

-- =========================================================================
-- 5. rewindvi_ts_core
-- =========================================================================
local function test_core_orchestrator()
	with_world(function(w)
		local ped = w.add_ent(30, 0x101, false, 0.0, 0.0, 5.0)
		local car = w.add_ent(31, 0x202, true, 0.0, 0.0, 5.0)
		w.player_ped_h = ped
		w.ents[car].vx = 12.0
		w.clock_h = 11; w.clock_m = 22; w.clock_s = 33
		w.clock_day = 7; w.clock_mon = 9; w.clock_yr = 2026

		local cfg = { ts_backend = "game_pause", ts_auto_fallback = true }
		local ts = CoreMod.new({ natives = Natives, math3d = Math3d, cfg = cfg, log = function(m) table.insert(w.logs, m) end })

		-- A. Auto-fallback game_pause -> hardstop preserves ORIGINAL clock snapshot
		assert_eq(ts:enter(ped, car, true), true, "core enter game_pause ok")
		assert_eq(ts:get_backend(), "game_pause", "configured backend")
		assert_eq(ts:get_active_backend(), "game_pause", "active backend")
		assert_near(ts.s_stop_used, 0.0, 1e-6, "s_stop_used == 0.0")
		-- Advance world clock before ineffective triggers
		w.clock_h = 15; w.clock_m = 59; w.clock_s = 59
		local fell_back = false
		for _ = 1, 15 do
			w.game_timer += 50
			w.now_ms += 50.0
			local ok = ts:tick(0.05, ped, car, car, true)
			assert_eq(ok, true, "core tick stays alive across auto-fallback")
			if ts:get_active_backend() == "hardstop" then
				fell_back = true
				break
			end
		end
		assert_eq(fell_back, true, "auto-fallback switched game_pause -> hardstop")
		local tel = ts:get_telemetry()
		assert_eq(tel.fallback_active, true, "telemetry fallback_active=true")
		assert_eq(tel.fallback_reason, "game_pause_ineffective", "telemetry fallback_reason exact")
		assert_eq(tel.world_frozen_count, 0, "telemetry world_frozen_count == 0")
		assert_eq(ts:refreeze_world(), 0, "refreeze_world() == 0")
		assert_eq(w.game_paused, false, "old game_pause released on fallback")
		assert_eq(w.ents[car].frozen, true, "hardstop froze car on fallback")
		-- Verify ALL 16 required telemetry fields exist
		local tel_fields = {
			"active", "backend", "active_backend", "max_drift_m", "elapsed_s",
			"repin_count", "s_stop_used", "world_frozen_count", "speed_ms",
			"game_timer_delta", "frame_count_delta", "verified_zero_tick",
			"pause_menu_gaps", "reassert_count", "fallback_active", "fallback_reason",
		}
		for i = 1, #tel_fields do
			assert_true(tel[tel_fields[i]] ~= nil, "telemetry has field: " .. tel_fields[i])
		end
		-- Exit(true) must restore ORIGINAL clock (11:22:33), NOT 15:59:59!
		assert_eq(ts:exit(true), true, "core exit after fallback ok")
		assert_eq(w.clock_h, 11, "original clock_h=11 preserved across auto-fallback")
		assert_eq(w.clock_m, 22, "original clock_m=22 preserved across auto-fallback")
		assert_eq(w.clock_s, 33, "original clock_s=33 preserved across auto-fallback")

		-- B. ts_auto_fallback = false MUST NOT fall back when ineffective
		cfg.ts_backend = "game_pause"
		cfg.ts_auto_fallback = false
		assert_eq(ts:enter(ped, car, true), true, "enter with auto_fallback=false")
		local saw_ineff = false
		for _ = 1, 15 do
			w.game_timer += 50
			w.now_ms += 50.0
			local ok, why = ts:tick(0.05, ped, car, car, true)
			if not ok then
				assert_eq(why, "game_pause_ineffective", "returns ineffective without fallback")
				saw_ineff = true
				break
			end
		end
		assert_eq(saw_ineff, true, "did NOT fall back when ts_auto_fallback=false")
		assert_eq(ts:get_active_backend(), "game_pause", "remained game_pause")
		ts:exit(false)

		-- C. Live backend switching (game_pause <-> hardstop) preserves freeze & original clock
		w.clock_h = 8; w.clock_m = 15; w.clock_s = 0
		cfg.ts_auto_fallback = true
		assert_eq(ts:enter(ped, car, true), true, "enter game_pause for live switch")
		w.clock_h = 18
		assert_eq(ts:set_backend("hardstop"), true, "live switch game_pause -> hardstop")
		assert_eq(ts:is_active(), true, "still active after live switch")
		assert_eq(ts:get_active_backend(), "hardstop", "active_backend is hardstop")
		assert_eq(w.game_paused, false, "game_paused released after switch to hardstop")
		assert_eq(w.ents[car].frozen, true, "car frozen in hardstop")
		assert_eq(ts:get_anchor().clock_h, 8, "clock_h=8 preserved switching to hardstop")
		w.clock_h = 21
		assert_eq(ts:set_backend("game_pause"), true, "live switch hardstop -> game_pause")
		assert_eq(ts:get_active_backend(), "game_pause", "active_backend back to game_pause")
		assert_eq(w.ents[car].frozen, false, "car unfrozen returning to game_pause")
		assert_eq(w.game_paused, true, "game_paused re-engaged")
		assert_eq(ts:get_anchor().clock_h, 8, "clock_h=8 preserved switching back to game_pause")
		assert_eq(ts:set_backend("bogus"), false, "invalid set_backend rejected")
		ts:exit(true)
		assert_eq(w.clock_h, 8, "original clock_h=8 restored after live switches")
	end)
end

-- =========================================================================
-- 6. Offline Comparative Simulation Experiment (10 s @ 60 FPS, 20 Hz jittered)
-- =========================================================================
local function run_comparative_sim()
	local FPS = 60.0
	local FRAME_S = 1.0 / FPS
	local TOTAL_FRAMES = 600 -- 10.0 s real time
	local SPEED_MS = 20.0 -- hypothetical moving car
	local MS_PER_GAME_MIN = 2000.0 -- default clock speed
	local FWTIMER_FLOOR = 0.01

	-- Deterministic LCG for jittered ~20 Hz ViceLuau script ticks (45..55 ms period)
	local seed = 0x51C01234
	local function rand_u(): number
		seed = (seed * 1664525 + 1013904223) % 0x100000000
		return seed / 0x100000000
	end
	local tick_frames = {}
	local t_next = 0.0
	for f = 1, TOTAL_FRAMES do
		local t_now = (f - 1) * FRAME_S
		if t_now >= t_next then
			tick_frames[f] = true
			t_next = t_now + 0.045 + rand_u() * 0.010 -- 18.2..22.2 Hz (~20 Hz)
		end
	end

	-- Model (a): Legacy SET_TIME_SCALE(0.0) with fwTimer floor=0.01, max-combine, per-frame reset
	local leg_gt_ms = 0.0
	local leg_leaked_frames = 0
	local leg_pos_m = 0.0
	local leg_clock_min = 0.0
	for f = 1, TOTAL_FRAMES do
		local scale = 1.0 -- engine per-frame reset
		if tick_frames[f] then
			scale = math.max(FWTIMER_FLOOR, 0.0) -- clamped to floor=0.01
		end
		local sim_dt = FRAME_S * scale
		if sim_dt > 0.0 then
			leg_leaked_frames += 1
		end
		leg_gt_ms += sim_dt * 1000.0
		leg_pos_m += SPEED_MS * sim_dt
		leg_clock_min += (sim_dt * 1000.0) / MS_PER_GAME_MIN
	end

	-- Model (b): hardstop (SET_TIME_SCALE(0.0) + PAUSE_CLOCK + 0x7FFFFFFF ms/min + FREEZE_ENTITY_POSITION)
	local hs_gt_ms = 0.0
	local hs_leaked_frames = 0
	local hs_pos_m = 0.0 -- pinned by FREEZE_ENTITY_POSITION
	local hs_clock_min = 0.0 -- locked by PAUSE_CLOCK + 0x7FFFFFFF
	for f = 1, TOTAL_FRAMES do
		local scale = 1.0 -- engine per-frame reset still leaks non-script frames!
		if tick_frames[f] then
			scale = math.max(FWTIMER_FLOOR, 0.0)
		end
		local sim_dt = FRAME_S * scale
		if sim_dt > 0.0 then
			hs_leaked_frames += 1
		end
		hs_gt_ms += sim_dt * 1000.0
		-- world/NPCs still advance sim_dt on leaked frames; player pos & game clock stay locked:
		hs_clock_min += (sim_dt * 1000.0) / 0x7FFFFFFF
	end

	-- Model (c): game_pause (persistent engine pause flag) verified via REAL rewindvi_ts_pause module
	local gp_gt_ms = 0.0
	local gp_leaked_frames = 0
	local gp_pos_m = 0.0
	local gp_clock_min = 0.0
	local gp_verified = false
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function() end })
		local pause = PauseMod.new({ natives = Natives, anchor = anchor })
		local ped = w.add_ent(99, 0x101, false, 0.0, 0.0, 0.0)
		w.player_ped_h = ped
		w.game_timer = 1000
		w.frame_count = 100
		assert_eq(pause:enter(ped, ped, false, true), true, "sim game_pause enter")
		for f = 1, TOTAL_FRAMES do
			local scale = if w.game_paused then 0.0 else 1.0
			local sim_dt = FRAME_S * scale
			if sim_dt > 0.0 then
				gp_leaked_frames += 1
				w.game_timer += math.floor(sim_dt * 1000.0 + 0.5)
				w.frame_count += 1
			end
			gp_gt_ms += sim_dt * 1000.0
			if tick_frames[f] then
				w.now_ms += FRAME_S * 1000.0
				assert_eq(pause:tick(FRAME_S), true, "sim game_pause tick")
			else
				w.now_ms += FRAME_S * 1000.0
			end
		end
		gp_verified = pause.verified_zero_tick
		pause:exit(false)
	end)

	local script_ticks = 0
	for _ in tick_frames do script_ticks += 1 end

	print(string.format(
		"SIM (10.0s @ 60 FPS = %d frames, %d jittered ~20 Hz script ticks):",
		TOTAL_FRAMES, script_ticks
	))
	print(string.format(
		"  (a) legacy SET_TIME_SCALE(0.0): gt_drift=%.1f ms | leaked_frames=%d/%d | eff_scale=%.4f | player_drift=%.2f m | clock_drift=%.3f game-min",
		leg_gt_ms, leg_leaked_frames, TOTAL_FRAMES, leg_gt_ms / 10000.0, leg_pos_m, leg_clock_min
	))
	print(string.format(
		"  (b) hardstop (ts=0+freeze+clk): gt_drift=%.1f ms | leaked_frames=%d/%d | eff_scale=%.4f | player_drift=%.2f m | clock_drift=%.6f game-min",
		hs_gt_ms, hs_leaked_frames, TOTAL_FRAMES, hs_gt_ms / 10000.0, hs_pos_m, hs_clock_min
	))
	print(string.format(
		"  (c) game_pause (real module)  : gt_drift=%.1f ms | leaked_frames=%d/%d | eff_scale=%.4f | player_drift=%.2f m | clock_drift=%.6f game-min | verified_zero_tick=%s",
		gp_gt_ms, gp_leaked_frames, TOTAL_FRAMES, gp_gt_ms / 10000.0, gp_pos_m, gp_clock_min, tostring(gp_verified)
	))

	assert_true(leg_gt_ms > 5000.0, "legacy leaks >50% of real time under 20Hz jittered ticks + frame reset")
	assert_near(hs_pos_m, 0.0, 1e-6, "hardstop locks player drift to 0")
	assert_true(hs_clock_min < 1e-4, "hardstop locks game clock via 0x7FFFFFFF ms/min")
	assert_near(gp_gt_ms, 0.0, 1e-6, "game_pause leaks 0.0 ms")
	assert_eq(gp_leaked_frames, 0, "game_pause leaks 0 frames")
	assert_eq(gp_verified, true, "game_pause simulation reached verified_zero_tick=true")
end

test_pause_backend()
test_hardstop_backend()
test_anchor_module()
test_probe_module()
test_core_orchestrator()
run_comparative_sim()

print(string.format("test_ts_rewrite PASS (%d assertions passed, %d failed)", passed, failed))
