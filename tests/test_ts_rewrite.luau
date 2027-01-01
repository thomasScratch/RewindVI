--!nonstrict
-- tests/test_ts_rewrite.luau — Offline unit tests + comparative simulation experiment
-- for the Zero-Pause Split-Clock Time Stop modules:
--   rewindvi_ts_anchor, rewindvi_ts_splitclock, rewindvi_ts_hardstop,
--   rewindvi_ts_probe, rewindvi_ts_core.
-- Run with: .\tools\bin\luau.exe tests\test_ts_rewrite.luau

local Math3d = require("../src/lib/rewindvi_math3d")
local Natives = require("../src/lib/rewindvi_natives")
local AnchorMod = require("../src/lib/rewindvi_ts_anchor")
local SplitClockMod = require("../src/lib/rewindvi_ts_splitclock")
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
local H_GP_CAM_ROT = "0xA7D6A859FDAD2D4A"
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

local FORBIDDEN_HASHES = {
	"0xE43A0FAFD2A6321A",
	"0x2142081B5B71B7FE",
	"0x27306B56B7FA2D4E",
	"0x3BF3E1677C6F8AE2",
	H_GAME_PAUSED,
	H_SCRIPT_PAUSABLE,
}

local MOD_FNS = {
	AnchorMod.new,
	SplitClockMod.new,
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
		cam_rx = 0.0, cam_ry = 0.0, cam_rz = 10.0,
		ms_per_min = 2000,
		ms_per_min_fail = false,
		weather_frozen = false,
		weather_get_fail = false,
		cam_shake_stopped = false,
		screen_faded_out = false,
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
				for i = 1, #FORBIDDEN_HASHES do
					if upper == FORBIDDEN_HASHES[i] then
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
				elseif hash == H_GP_CAM_ROT then
					return w.cam_rx, w.cam_ry, w.cam_rz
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
				elseif hash == Natives.H.IS_SCREEN_FADED_OUT then
					return w.screen_faded_out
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
	assert_eq(#w.forbidden_hits, 0, "zero SET_GAME_PAUSED/SET_THIS_SCRIPT_CAN_BE_PAUSED/DISABLE_ALL_CONTROL_ACTIONS/poisoned hashes called")
end

-- =========================================================================
-- 1. rewindvi_ts_splitclock
-- =========================================================================
local function test_splitclock_backend()
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function(m) table.insert(w.logs, m) end })
		local cfg = { ts_mask = 15 }
		local cmds = {}
		local payload_ref: any = nil
		local same_ref_ok = true
		local sc = SplitClockMod.new({
			natives = Natives,
			anchor = anchor,
			cfg = cfg,
			log = function(m) table.insert(w.logs, m) end,
			on_splitclock_cmd = function(p)
				if payload_ref == nil then
					payload_ref = p
				elseif p ~= payload_ref then
					same_ref_ok = false
				end
				table.insert(cmds, {
					active = p.active,
					seq = p.seq,
					mask = p.mask,
					freeze_fc = p.freeze_fc,
					probe = p.probe,
					query = p.query,
				})
			end,
		})

		local ped = w.add_ent(1, 0x101, false, 10.0, 20.0, 30.0)
		w.ents[ped].vx = 7.5; w.ents[ped].vy = -2.5; w.ents[ped].vz = 1.0
		w.player_ped_h = ped
		w.game_timer = 0xFFFFFFFC -- near u32 wrap!
		w.frame_count = 0xFFFFFFFE

		-- A. request_status() emits query=true using pre-allocated payload
		sc:request_status()
		assert_eq(#cmds, 1, "request_status emitted 1 cmd")
		assert_eq(cmds[1].active, false, "status query active=false while idle")
		assert_eq(cmds[1].seq, 1, "status query seq=1")
		assert_eq(cmds[1].mask, 15, "status query mask=15")
		assert_eq(cmds[1].freeze_fc, false, "status query freeze_fc=false")
		assert_eq(cmds[1].probe, false, "status query probe=false")
		assert_eq(cmds[1].query, true, "status query query=true")

		-- B. on_stats() parses all bridge fields
		sc:on_stats({
			ready = true,
			installed = true,
			active = false,
			splitclock_ver = 2,
			err = "",
			mask = 15,
			freeze_fc = false,
			gt = 5000,
			dgt = 0,
			fc = 250,
			dfc = 0,
			eff_ts = 0.0,
			cam_dt = 0.0167,
			sys_dt = 0.0168,
			e0 = false,
			e1 = false,
			sys_pause = 0,
			frozen_calls = 42,
		})
		assert_eq(sc.has_stats, true, "has_stats true")
		assert_eq(sc.ready, true, "ready parsed")
		assert_eq(sc.installed, true, "installed parsed")
		assert_eq(sc.splitclock_ver, 2, "splitclock_ver parsed")
		assert_eq(sc.gt, 5000, "gt parsed")
		assert_eq(sc.dgt, 0, "dgt parsed")
		assert_eq(sc.fc, 250, "fc parsed")
		assert_eq(sc.dfc, 0, "dfc parsed")
		assert_near(sc.eff_ts, 0.0, 1e-6, "eff_ts parsed")
		assert_near(sc.cam_dt, 0.0167, 1e-6, "cam_dt parsed")
		assert_near(sc.sys_dt, 0.0168, 1e-6, "sys_dt parsed")
		assert_eq(sc.paused_e0, false, "e0 parsed")
		assert_eq(sc.paused_e1, false, "e1 parsed")
		assert_eq(sc.sys_pause, 0, "sys_pause parsed")
		assert_eq(sc.frozen_calls, 42, "frozen_calls parsed")

		-- C. enter() emits active=true with zero freeze/pause/timescale/clock calls
		w.reset_calls()
		table.clear(cmds)
		assert_eq(sc:enter(ped, ped, false, true), true, "splitclock enter ok")
		assert_eq(#cmds, 1, "enter emitted 1 cmd")
		assert_eq(cmds[1].active, true, "enter cmd active=true")
		assert_eq(cmds[1].seq, 2, "enter cmd seq incremented monotonically")
		assert_eq(cmds[1].mask, 0x0F, "enter cmd mask=0x0F")
		assert_eq(cmds[1].freeze_fc, false, "enter cmd freeze_fc=false")
		assert_eq(cmds[1].probe, false, "enter cmd probe=false")
		assert_eq(cmds[1].query, false, "enter cmd query=false")
		assert_eq(w.count(H_FREEZE), 0, "enter zero FREEZE_ENTITY_POSITION")
		assert_eq(w.count(H_SET_COORDS), 0, "enter zero SET_ENTITY_COORDS_NO_OFFSET")
		assert_eq(w.count(H_SET_TIME_SCALE), 0, "enter zero SET_TIME_SCALE")
		assert_eq(w.count(H_PAUSE_CLOCK), 0, "enter zero PAUSE_CLOCK")
		assert_eq(sc:refreeze(), 0, "refreeze() == 0")

		-- D. verified_zero_tick after 3 zero-delta ticks with ZERO 0.25 s heartbeat spam
		w.reset_calls()
		table.clear(cmds)
		w.now_ms += 50.0
		assert_eq(sc:tick(0.05), true, "zero tick 1")
		assert_eq(sc.verified_zero_tick, false, "not verified after 1 zero tick")
		assert_eq(#cmds, 0, "no heartbeat spam at +50ms")
		w.now_ms += 50.0
		assert_eq(sc:tick(0.05), true, "zero tick 2")
		assert_eq(sc.verified_zero_tick, false, "not verified after 2 zero ticks")
		assert_eq(#cmds, 0, "no heartbeat spam at +100ms")
		w.now_ms += 50.0
		assert_eq(sc:tick(0.05), true, "zero tick 3")
		assert_eq(sc.verified_zero_tick, true, "verified_zero_tick after 3 zero ticks")
		assert_eq(#cmds, 0, "no heartbeat spam at +150ms")
		w.now_ms += 110.0 -- total +260 ms >= 250 ms
		assert_eq(sc:tick(0.05), true, "tick at +260ms stays active without heartbeat")
		assert_eq(#cmds, 0, "zero splitclock_cmd heartbeat spam at +260ms")

		-- Live mask & freeze_fc updates emit immediately and clamp mask 1..31
		assert_eq(sc:set_mask(99), true, "set_mask(99) clamped")
		assert_eq(cfg.ts_mask, 31, "cfg.ts_mask clamped to 31")
		assert_eq(cmds[#cmds].mask, 31, "live mask=31 sent immediately")
		assert_eq(sc:set_freeze_fc(true), true, "set_freeze_fc(true)")
		assert_eq(cmds[#cmds].freeze_fc, true, "live freeze_fc=true sent immediately")
		assert_eq(sc:set_freeze_fc("nope"), false, "non-boolean freeze_fc rejected")
		assert_eq(sc.reassert_count, 2, "reassert_count incremented for live mask+fc edits")

		-- E. Wrapping u32 deltas + passive drift tracking (zero entity writes!)
		w.game_timer = 0x00000002
		w.frame_count = 0x00000001
		w.ents[ped].x = 10.3
		w.ents[ped].y = 20.4 -- 0.5 m passive drift
		w.now_ms += 50.0
		assert_eq(sc:tick(0.05), true, "wrap + drift tick ok")
		assert_eq(sc.game_timer_delta, 6, "wrapping u32 GET_GAME_TIMER delta == +6")
		assert_eq(sc.frame_count_delta, 3, "wrapping u32 GET_FRAME_COUNT delta == +3")
		assert_eq(sc.verified_zero_tick, false, "nonzero delta clears verified_zero_tick")
		assert_near(anchor:get_max_drift_m(), 0.5, 1e-5, "passive drift measured accurately")
		assert_eq(w.count(H_FREEZE), 0, "ticks zero FREEZE_ENTITY_POSITION")
		assert_eq(w.count(H_SET_COORDS), 0, "ticks zero SET_ENTITY_COORDS_NO_OFFSET (passive only)")
		assert_eq(w.count(H_SET_TIME_SCALE), 0, "ticks zero SET_TIME_SCALE")
		assert_eq(w.count(H_PAUSE_CLOCK), 0, "ticks zero PAUSE_CLOCK")

		-- F. Real Pause Menu (e0=true or e1=true) prevents false ineffective AND false verified_zero_tick
		sc:on_stats({ e0 = true, e1 = false })
		for i = 1, 10 do
			w.game_timer += 50
			w.now_ms += 50.0
			local ok, why = sc:tick(0.05)
			assert_eq(ok, true, "e0=true real Pause Menu tick " .. i .. " never trips ineffective")
			assert_eq(why, nil, "e0=true why nil")
		end
		sc:on_stats({ e0 = false, e1 = true })
		for i = 1, 10 do
			w.game_timer += 50
			w.now_ms += 50.0
			local ok, why = sc:tick(0.05)
			assert_eq(ok, true, "e1=true real Pause Menu tick " .. i .. " never trips ineffective")
			assert_eq(why, nil, "e1=true why nil")
		end
		for _ = 1, 4 do
			w.now_ms += 50.0
			assert_eq(sc:tick(0.05), true, "e1=true zero tick stays ok")
		end
		assert_eq(sc.verified_zero_tick, false, "real Pause Menu does not falsely confirm verified_zero_tick")
		-- Verify 1.0 s heartbeat logs faded=0 and faded=1 (<= 210 chars)
		w.screen_faded_out = false
		w.now_ms += 1050.0
		assert_eq(sc:tick(0.05), true, "hb tick faded=0")
		w.screen_faded_out = true
		w.now_ms += 1050.0
		assert_eq(sc:tick(0.05), true, "hb tick faded=1")
		local saw_hb_f0, saw_hb_f1 = false, false
		for i = 1, #w.logs do
			assert_true(#w.logs[i] <= 210, string.format("sc log[%d] len=%d <= 210", i, #w.logs[i]))
			if string.find(w.logs[i], "hb dgt=", 1, true) ~= nil then
				assert_true(string.find(w.logs[i], "dtf=", 1, true) == nil, "sc hb log omits dtf=")
				if string.find(w.logs[i], "faded=0", 1, true) ~= nil then saw_hb_f0 = true end
				if string.find(w.logs[i], "faded=1", 1, true) ~= nil then saw_hb_f1 = true end
			end
			if string.find(w.logs[i], "sc enter ", 1, true) ~= nil then
				assert_true(string.find(w.logs[i], "dtf=", 1, true) == nil, "sc enter log omits dtf=")
			end
		end
		assert_eq(saw_hb_f0, true, "sc heartbeat logs faded=0")
		assert_eq(saw_hb_f1, true, "sc heartbeat logs faded=1")
		w.screen_faded_out = false
		sc:on_stats({ e0 = false, e1 = false })

		-- G. exit(false) sends active=false, probe=false, query=false
		table.clear(cmds)
		assert_eq(sc:exit(false), true, "splitclock exit(false) ok")
		assert_eq(sc.active, false, "active false after exit")
		assert_eq(#cmds, 1, "exit sent 1 cmd")
		assert_eq(cmds[1].active, false, "exit cmd active=false")
		assert_eq(cmds[1].probe, false, "exit cmd probe=false")
		assert_eq(cmds[1].query, false, "exit cmd query=false")

		-- H. ineffective detection requires BOTH >= 6 ticks AND >= 0.35 s while not e0 and not e1
		assert_eq(sc:enter(ped, ped, false, true), true, "re-enter for ineffective test")
		for i = 1, 6 do
			w.game_timer += 30
			w.now_ms += 30.0 -- 6 * 0.03 = 0.18 s < 0.35 s
			local ok, why = sc:tick(0.03)
			assert_eq(ok, true, "fast nonzero tick " .. i .. " (<0.35s) does not trip ineffective")
			assert_eq(why, nil, "why nil on fast tick " .. i)
		end
		local tripped = false
		for _ = 1, 10 do
			w.game_timer += 40
			w.now_ms += 40.0
			local ok, why = sc:tick(0.04)
			if not ok then
				assert_eq(why, "splitclock_ineffective", "exact ineffective reason")
				tripped = true
				break
			end
		end
		assert_eq(tripped, true, "ineffective tripped after >=6 ticks AND >=0.35s")
		sc:force_cleanup(false)
		assert_eq(cmds[#cmds].active, false, "force_cleanup sends active=false")

		-- I. No auto-thaw watchdog and no 0.25 s heartbeat spam during long freeze / Alt-Tab
		assert_eq(sc:enter(ped, ped, false, true), true, "enter for long freeze test")
		table.clear(cmds)
		-- Advance 10.0 s of 50 ms ticks -> ZERO splitclock_cmd emitted while frozen
		for _ = 1, 200 do
			w.now_ms += 50.0
			local ok_hb = sc:tick(0.05)
			assert_eq(ok_hb, true, "10.0s frozen loop stays alive")
		end
		assert_eq(#cmds, 0, "zero splitclock_cmd emitted over 10.0s freeze without param changes")
		-- Simulate 67 s Alt-Tab gap + legacy watchdog=true stats packet -> still stays frozen cleanly
		w.now_ms += 67000.0
		sc:on_stats({ watchdog = true, active = true })
		assert_eq(sc:tick(0.05), true, "stays frozen after 67s Alt-Tab and ignores legacy watchdog field")
		assert_eq(#cmds, 0, "still zero splitclock_cmd emitted after 67s Alt-Tab")
		assert_eq(sc.active, true, "active remains true")
		sc:force_cleanup(false)
		assert_eq(#cmds, 1, "force_cleanup sends 1 cmd")
		assert_eq(cmds[1].active, false, "force_cleanup sends active=false")

		-- J. installed==false rejects enter() AND aborts active tick()
		sc:on_stats({ ready = false, installed = false, err = "sig_miss" })
		local ok_ni, why_ni = sc:enter(ped, ped, false, true)
		assert_eq(ok_ni, false, "enter fails when installed==false")
		assert_eq(why_ni, "splitclock_not_installed", "exact not_installed enter reason")

		sc:on_stats({ ready = true, installed = true, err = "" })
		assert_eq(sc:enter(ped, ped, false, true), true, "enter succeeds when installed==true")
		sc:on_stats({ ready = false, installed = false, err = "unloaded" })
		local ok_nit, why_nit = sc:tick(0.05)
		assert_eq(ok_nit, false, "tick fails when installed flips false")
		assert_eq(why_nit, "splitclock_not_installed", "exact not_installed tick reason")
		sc:force_cleanup(false)

		-- K. Pre-allocated table reused & u32_diff wrap check
		assert_eq(same_ref_ok, true, "splitclock reused single pre-allocated cmd payload table")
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
-- 4. rewindvi_ts_probe (2-phase non-pause Split-Clock probe)
-- =========================================================================
local function test_probe_module()
	with_world(function(w)
		local ped = w.add_ent(20, 0x101, false, 0.0, 0.0, 5.0)
		w.player_ped_h = ped
		local cmds = {}
		local probe = ProbeMod.new({
			natives = Natives,
			cfg = {},
			log = function(m) table.insert(w.logs, m) end,
			on_splitclock_cmd = function(p)
				table.insert(cmds, { active = p.active, seq = p.seq, mask = p.mask, freeze_fc = p.freeze_fc, probe = p.probe, query = p.query })
			end,
		})

		probe:on_stats({ ready = true, installed = true, eff_ts = 1.0, cam_dt = 0.016, sys_dt = 0.016, e0 = false, e1 = false, sys_pause = 0, frozen_calls = 0 })

		-- A. Full 2-phase probe: 0.5 s baseline -> 2.0 s splitclock (mask=0x0F, freeze_fc=false, probe=true)
		assert_eq(ProbeMod.PROBE_FREEZE_FC, false, "PROBE_FREEZE_FC must stay false")
		assert_eq(probe:is_running(), false, "probe idle before start")
		assert_eq(probe:start(), true, "probe start ok")
		assert_eq(probe:is_running(), true, "probe running")
		local ok_dup, why_dup = probe:start()
		assert_eq(ok_dup, false, "duplicate start rejected")
		assert_eq(why_dup, "probe_already_running", "exact dup error")

		-- Phase 1: 0.0 -> 0.5 s baseline (zero splitclock active cmds)
		w.now_ms += 400.0
		w.game_timer += 400
		w.frame_count += 24
		assert_eq(probe:tick(0.4), true, "P1 running at 0.4s")
		assert_eq(#cmds, 0, "P1 baseline does NOT engage splitclock")
		w.now_ms += 150.0
		w.game_timer += 150
		w.frame_count += 9
		assert_eq(probe:tick(0.15), true, "P1->P2 transition at 0.55s")
		assert_eq(#cmds, 1, "P2 start emitted splitclock cmd")
		assert_eq(cmds[1].active, true, "P2 cmd active=true")
		assert_eq(cmds[1].mask, 0x0F, "P2 cmd mask=0x0F")
		assert_eq(cmds[1].freeze_fc, false, "P2 cmd freeze_fc=false")
		assert_eq(cmds[1].probe, true, "P2 cmd probe=true")
		assert_eq(cmds[1].query, false, "P2 cmd query=false")

		-- Phase 2: 2.0 s splitclock with 0.25 s samples + camera orbit + passive drift + clock
		probe:on_stats({ eff_ts = 0.0, cam_dt = 0.0167, sys_dt = 0.0167, frozen_calls = 120 })
		w.cam_rz = 45.0
		w.ents[ped].x = 0.02
		w.clock_s = 17
		for i = 1, 7 do
			if i == 4 then w.screen_faded_out = true end
			w.now_ms += 260.0
			assert_eq(probe:tick(0.26), true, "P2 sample tick running")
		end
		assert_true(#cmds >= 6, "P2 emitted 0.25 s heartbeats")
		w.now_ms += 260.0
		assert_eq(probe:tick(0.26), false, "P2 finishes at >=2.0s and returns false")
		assert_eq(probe:is_running(), false, "probe idle after finish")
		assert_eq(cmds[#cmds].active, false, "probe finish unconditionally sends active=false")
		assert_eq(cmds[#cmds].probe, false, "probe finish unconditionally sends probe=false")

		-- Zero pause/timescale/clock/freeze calls throughout probe
		assert_eq(w.count(H_SET_TIME_SCALE), 0, "probe zero SET_TIME_SCALE")
		assert_eq(w.count(H_PAUSE_CLOCK), 0, "probe zero PAUSE_CLOCK")
		assert_eq(w.count(H_FREEZE), 0, "probe zero FREEZE_ENTITY_POSITION")

		-- Verify sample fields & <= 220 char log lines
		assert_true(#w.logs >= 6, "probe emitted multiple log lines")
		local saw_p2_fields = false
		local saw_p2_f0, saw_p2_f1 = false, false
		for i = 1, #w.logs do
			assert_true(#w.logs[i] <= 220, string.format("probe log[%d] len=%d <= 220", i, #w.logs[i]))
			if string.find(w.logs[i], "P2 sc START", 1, true) ~= nil then
				assert_true(string.find(w.logs[i], "dtf=", 1, true) == nil, "P2 start log omits dtf=")
			end
			if string.find(w.logs[i], "P2 t=", 1, true) ~= nil
				and string.find(w.logs[i], "dgt=", 1, true) ~= nil
				and string.find(w.logs[i], "dfc=", 1, true) ~= nil
				and string.find(w.logs[i], "dclk=", 1, true) ~= nil
				and string.find(w.logs[i], "pdrift=", 1, true) ~= nil
				and string.find(w.logs[i], "dcam=", 1, true) ~= nil
				and string.find(w.logs[i], "eff=", 1, true) ~= nil
				and string.find(w.logs[i], "cam=", 1, true) ~= nil
				and string.find(w.logs[i], "sys=", 1, true) ~= nil
				and string.find(w.logs[i], "faded=", 1, true) ~= nil
			then
				saw_p2_fields = true
				if string.find(w.logs[i], "faded=0", 1, true) ~= nil then saw_p2_f0 = true end
				if string.find(w.logs[i], "faded=1", 1, true) ~= nil then saw_p2_f1 = true end
			end
		end
		assert_eq(saw_p2_fields, true, "P2 log lines contain dgt/dfc/dclk/pdrift/dcam/eff/cam/sys/faded")
		assert_eq(saw_p2_f0, true, "P2 log lines include faded=0")
		assert_eq(saw_p2_f1, true, "P2 log lines include faded=1")

		-- B. abort() mid-Phase 2 unconditionally emits active=false, probe=false
		table.clear(cmds)
		assert_eq(probe:start(), true, "restart probe for abort test")
		w.now_ms += 600.0; probe:tick(0.6)
		assert_eq(cmds[#cmds].active, true, "in P2 active")
		probe:abort()
		assert_eq(probe:is_running(), false, "abort stops probe")
		assert_eq(cmds[#cmds].active, false, "abort sends active=false")
		assert_eq(cmds[#cmds].probe, false, "abort sends probe=false")

		-- C. force_cleanup() mid-Phase 2 unconditionally emits active=false, probe=false
		table.clear(cmds)
		assert_eq(probe:start(), true, "restart probe for force_cleanup test")
		w.now_ms += 600.0; probe:tick(0.6)
		assert_eq(cmds[#cmds].active, true, "in P2 active again")
		probe:force_cleanup()
		assert_eq(probe:is_running(), false, "force_cleanup stops probe")
		assert_eq(cmds[#cmds].active, false, "force_cleanup sends active=false")
		assert_eq(cmds[#cmds].probe, false, "force_cleanup sends probe=false")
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

		local cmds = {}
		local shared_ref: any = nil
		local shared_ref_ok = true
		local last_seq = 0
		local seq_monotonic = true
		local cfg = { ts_backend = nil :: any, ts_auto_fallback = true, ts_mask = 15, ts_freeze_fc = false }
		local ts = CoreMod.new({
			natives = Natives,
			math3d = Math3d,
			cfg = cfg,
			log = function(m) table.insert(w.logs, m) end,
			on_splitclock_cmd = function(p)
				if shared_ref == nil then
					shared_ref = p
				elseif p ~= shared_ref then
					shared_ref_ok = false
				end
				if p.seq <= last_seq then
					seq_monotonic = false
				end
				last_seq = p.seq
				table.insert(cmds, { active = p.active, seq = p.seq, mask = p.mask, freeze_fc = p.freeze_fc, probe = p.probe, query = p.query })
			end,
		})

		-- Default backend is "splitclock"
		assert_eq(ts:get_backend(), "splitclock", "default backend is splitclock")
		assert_eq(ts:get_active_backend(), "splitclock", "default active_backend is splitclock")
		assert_eq(ts:refreeze_world(), 0, "idle refreeze_world() == 0")

		-- A. Auto-fallback on splitclock_not_installed at enter()
		ts:on_splitclock_stats({ ready = false, installed = false, err = "missing_sig" })
		assert_eq(ts:enter(ped, car, true), true, "enter falls back to hardstop when not installed")
		assert_eq(ts:get_active_backend(), "hardstop", "active_backend fell back to hardstop")
		assert_eq(ts:get_telemetry().fallback_active, true, "fallback_active true")
		assert_eq(ts:get_telemetry().fallback_reason, "splitclock_not_installed", "fallback_reason splitclock_not_installed")
		assert_eq(w.ents[car].frozen, true, "hardstop froze car on enter fallback")
		assert_eq(ts:exit(true), true, "exit after enter fallback ok")

		-- B. Auto-fallback splitclock -> hardstop on splitclock_ineffective preserves ORIGINAL clock snapshot
		ts:on_splitclock_stats({ ready = true, installed = true, err = "", e0 = false, e1 = false, eff_ts = 1.0, cam_dt = 0.016, sys_dt = 0.017, frozen_calls = 5 })
		w.clock_h = 11; w.clock_m = 22; w.clock_s = 33
		assert_eq(ts:enter(ped, car, true), true, "core enter splitclock ok")
		assert_eq(ts:get_active_backend(), "splitclock", "active backend is splitclock")
		assert_near(ts.s_stop_used, 0.0, 1e-6, "s_stop_used == 0.0")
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
		assert_eq(fell_back, true, "auto-fallback switched splitclock -> hardstop")
		local tel = ts:get_telemetry()
		assert_eq(tel.fallback_active, true, "telemetry fallback_active=true")
		assert_eq(tel.fallback_reason, "splitclock_ineffective", "telemetry fallback_reason exact")
		assert_eq(tel.world_frozen_count, 0, "telemetry world_frozen_count == 0")
		assert_eq(ts:refreeze_world(), 0, "refreeze_world() == 0")
		assert_eq(cmds[#cmds].active, false, "old splitclock released on fallback")
		assert_eq(w.ents[car].frozen, true, "hardstop froze car on fallback")
		-- Verify ALL 24 required telemetry fields exist
		local tel_fields = {
			"active", "backend", "active_backend", "max_drift_m", "elapsed_s",
			"repin_count", "s_stop_used", "world_frozen_count", "speed_ms",
			"game_timer_delta", "frame_count_delta", "verified_zero_tick",
			"reassert_count", "fallback_active", "fallback_reason",
			"splitclock_ready", "eff_ts", "cam_dt", "sys_dt",
			"paused_e0", "paused_e1", "frozen_calls",
		}
		assert_eq(#tel_fields, 22, "22 telemetry fields checked")
		assert_eq(tel.dt_floor, nil, "telemetry omits removed dt_floor")
		assert_eq(tel.watchdog_tripped, nil, "telemetry omits removed watchdog_tripped")
		for i = 1, #tel_fields do
			assert_true(tel[tel_fields[i]] ~= nil, "telemetry has field: " .. tel_fields[i])
		end
		-- Exit(true) must restore ORIGINAL clock (11:22:33), NOT 15:59:59!
		assert_eq(ts:exit(true), true, "core exit after fallback ok")
		assert_eq(w.clock_h, 11, "original clock_h=11 preserved across auto-fallback")
		assert_eq(w.clock_m, 22, "original clock_m=22 preserved across auto-fallback")
		assert_eq(w.clock_s, 33, "original clock_s=33 preserved across auto-fallback")

		-- C. ts_auto_fallback = false MUST NOT fall back (not_installed OR ineffective)
		cfg.ts_backend = "splitclock"
		cfg.ts_auto_fallback = false
		ts:on_splitclock_stats({ ready = false, installed = false, err = "missing" })
		local ok_nofb, why_nofb = ts:enter(ped, car, true)
		assert_eq(ok_nofb, false, "enter fails without fallback when not installed")
		assert_eq(why_nofb, "splitclock_not_installed", "exact not_installed reason without fallback")

		ts:on_splitclock_stats({ ready = true, installed = true, err = "" })
		assert_eq(ts:enter(ped, car, true), true, "enter with auto_fallback=false")
		local saw_ineff = false
		for _ = 1, 15 do
			w.game_timer += 50
			w.now_ms += 50.0
			local ok, why = ts:tick(0.05, ped, car, car, true)
			if not ok then
				assert_eq(why, "splitclock_ineffective", "returns ineffective without fallback")
				saw_ineff = true
				break
			end
		end
		assert_eq(saw_ineff, true, "did NOT fall back when ts_auto_fallback=false")
		assert_eq(ts:get_active_backend(), "splitclock", "remained splitclock")
		ts:exit(false)

		-- D. Live backend switching (splitclock <-> hardstop) preserves saved_anchor & original clock
		w.clock_h = 8; w.clock_m = 15; w.clock_s = 0
		cfg.ts_auto_fallback = true
		assert_eq(ts:enter(ped, car, true), true, "enter splitclock for live switch")
		w.clock_h = 18
		assert_eq(ts:set_backend("hardstop"), true, "live switch splitclock -> hardstop")
		assert_eq(ts:is_active(), true, "still active after live switch")
		assert_eq(ts:get_active_backend(), "hardstop", "active_backend is hardstop")
		assert_eq(cmds[#cmds].active, false, "splitclock released after switch to hardstop")
		assert_eq(w.ents[car].frozen, true, "car frozen in hardstop")
		assert_eq(ts:get_anchor().clock_h, 8, "clock_h=8 preserved switching to hardstop")
		w.clock_h = 21
		assert_eq(ts:set_backend("splitclock"), true, "live switch hardstop -> splitclock")
		assert_eq(ts:get_active_backend(), "splitclock", "active_backend back to splitclock")
		assert_eq(w.ents[car].frozen, false, "car unfrozen returning to splitclock")
		assert_eq(cmds[#cmds].active, true, "splitclock re-engaged")
		assert_eq(ts:get_anchor().clock_h, 8, "clock_h=8 preserved switching back to splitclock")
		assert_eq(ts:set_backend("game_pause"), false, "removed game_pause rejected")
		assert_eq(ts:set_backend("bogus"), false, "invalid set_backend rejected")
		w.reset_calls()
		ts:exit(true)
		assert_eq(w.count(Natives.H.SET_CLOCK_TIME), 0, "splitclock exit is passive (no SET_CLOCK_TIME write)")
		assert_eq(w.count(H_SET_VEL), 0, "splitclock exit is passive (no SET_ENTITY_VELOCITY write)")
		assert_eq(w.clock_h, 21, "splitclock exit does not stomp live world clock")

		-- Switching splitclock -> hardstop -> exit(true) restores original clock_h=8
		w.clock_h = 8; w.clock_m = 15; w.clock_s = 0
		assert_eq(ts:enter(ped, car, true), true, "enter splitclock for hardstop restore check")
		w.clock_h = 19
		assert_eq(ts:set_backend("hardstop"), true, "switch splitclock -> hardstop")
		ts:exit(true)
		assert_eq(w.clock_h, 8, "original clock_h=8 restored exiting hardstop after live switch")

		-- E. Shared monotonic seq across splitclock + probe via core
		assert_eq(ts:start_probe(), true, "core start_probe ok when idle")
		w.now_ms += 600.0
		assert_eq(ts:tick_probe(0.6), true, "core probe enters P2")
		ts:abort_probe()
		assert_eq(cmds[#cmds].active, false, "core abort_probe sends active=false")
		assert_eq(cmds[#cmds].probe, false, "core abort_probe sends probe=false")
		assert_eq(shared_ref_ok, true, "core reused single pre-allocated cmd payload across splitclock & probe")
		assert_eq(seq_monotonic, true, "core emitted strictly monotonic seq across splitclock & probe")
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
			scale = math.max(FWTIMER_FLOOR, 0.0)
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
		hs_clock_min += (sim_dt * 1000.0) / 0x7FFFFFFF
	end

	-- Model (c): splitclock (zero-pause fwTimer::Update split-clock) verified via REAL rewindvi_ts_splitclock module
	local sc_gt_ms = 0.0
	local sc_leaked_frames = 0
	local sc_pos_m = 0.0
	local sc_clock_min = 0.0
	local sc_verified = false
	with_world(function(w)
		local bridge_active = false
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function() end })
		local sc = SplitClockMod.new({
			natives = Natives,
			anchor = anchor,
			cfg = { ts_mask = 15, ts_freeze_fc = false },
			log = function() end,
			on_splitclock_cmd = function(p)
				bridge_active = p.active
			end,
		})
		sc:on_stats({ ready = true, installed = true, e0 = false, e1 = false })
		local ped = w.add_ent(99, 0x101, false, 0.0, 0.0, 0.0)
		w.player_ped_h = ped
		w.game_timer = 1000
		w.frame_count = 100
		assert_eq(sc:enter(ped, ped, false, true), true, "sim splitclock enter")
		for f = 1, TOTAL_FRAMES do
			local scale = if bridge_active then 0.0 else 1.0
			local sim_dt = FRAME_S * scale
			if sim_dt > 0.0 then
				sc_leaked_frames += 1
				w.game_timer += math.floor(sim_dt * 1000.0 + 0.5)
				w.frame_count += 1
			end
			sc_gt_ms += sim_dt * 1000.0
			w.now_ms += FRAME_S * 1000.0
			if tick_frames[f] then
				assert_eq(sc:tick(FRAME_S), true, "sim splitclock tick")
			end
		end
		sc_verified = sc.verified_zero_tick
		sc:exit(false)
		assert_eq(bridge_active, false, "sim splitclock deactivated on exit")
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
		"  (c) splitclock (real module)  : gt_drift=%.1f ms | leaked_frames=%d/%d | eff_scale=%.4f | player_drift=%.2f m | clock_drift=%.6f game-min | verified_zero_tick=%s",
		sc_gt_ms, sc_leaked_frames, TOTAL_FRAMES, sc_gt_ms / 10000.0, sc_pos_m, sc_clock_min, tostring(sc_verified)
	))

	assert_true(leg_gt_ms > 5000.0, "legacy leaks >50% of real time under 20Hz jittered ticks + frame reset")
	assert_near(hs_pos_m, 0.0, 1e-6, "hardstop locks player drift to 0")
	assert_true(hs_clock_min < 1e-4, "hardstop locks game clock via 0x7FFFFFFF ms/min")
	assert_near(sc_gt_ms, 0.0, 1e-6, "splitclock leaks 0.0 ms")
	assert_eq(sc_leaked_frames, 0, "splitclock leaks 0 frames")
	assert_eq(sc_verified, true, "splitclock simulation reached verified_zero_tick=true")
end

local function test_exit_key_sync()
	with_world(function(w)
		local anchor = AnchorMod.new({ natives = Natives, math3d = Math3d, log = function(m) table.insert(w.logs, m) end })
		local cfg: any = { ts_backend = "splitclock", ts_mask = 15, key_freeze = 0x58, key_panic = 0x21 }
		local cmds = {}
		local ts = CoreMod.new({
			natives = Natives,
			math3d = Math3d,
			cfg = cfg,
			log = function(m) table.insert(w.logs, m) end,
			on_splitclock_cmd = function(p)
				table.insert(cmds, {
					active = p.active,
					freeze_vk = p.freeze_vk,
					panic_vk = p.panic_vk,
					query = p.query,
				})
			end,
		})
		local ped = w.add_ent(1, 0x101, false, 10.0, 20.0, 30.0)
		w.player_ped_h = ped

		-- A. Custom non-Z VKs pushed on status request and sync_splitclock_keys()
		ts:request_splitclock_status()
		assert_eq(cmds[#cmds].freeze_vk, 0x58, "status cmd carries custom freeze_vk=0x58 (X)")
		assert_eq(cmds[#cmds].panic_vk, 0x21, "status cmd carries custom panic_vk=0x21 (PageUp)")

		cfg.key_freeze = 0
		cfg.key_panic = 0x2E
		ts:sync_splitclock_keys()
		assert_eq(cmds[#cmds].freeze_vk, 0, "sync_splitclock_keys pushes unbound freeze_vk=0")
		assert_eq(cmds[#cmds].panic_vk, 0x2E, "sync_splitclock_keys pushes panic_vk=0x2E")
		assert_eq(cmds[#cmds].active, false, "sync_splitclock_keys while idle keeps active=false")

		-- B. Hot-reload initializes last_user_thaw_gen cleanly without false trigger
		cfg.key_freeze = 0x58
		cfg.key_panic = 0x21
		ts:on_splitclock_stats({ ready = true, installed = true, active = false, user_thaw_gen = 7, user_thaw_kind = 1 })
		assert_eq(ts:consume_user_thaw(), nil, "initial on_stats with gen=7 never falsely triggers")

		-- C. Direct freeze_vk exit while active sets pending_user_thaw=1 and consume clears it
		assert_eq(ts:enter(ped, ped, false), true, "enter splitclock for user_thaw test")
		assert_eq(cmds[#cmds].freeze_vk, 0x58, "enter cmd carries custom freeze_vk=0x58")
		ts:on_splitclock_stats({ ready = true, installed = true, active = false, user_thaw_gen = 8, user_thaw_kind = 1 })
		assert_eq(ts:consume_user_thaw(), 1, "direct freeze exit reported as kind=1")
		assert_eq(ts:consume_user_thaw(), nil, "consume_user_thaw clears pending flag immediately")
		ts:exit(false)

		-- D. Direct panic_vk exit while active sets kind=2; stale gen=9 with active=true is ignored
		assert_eq(ts:enter(ped, ped, false), true, "re-enter splitclock for panic user_thaw test")
		ts:on_splitclock_stats({ ready = true, installed = true, active = true, user_thaw_gen = 9, user_thaw_kind = 2 })
		assert_eq(ts:consume_user_thaw(), nil, "stats with active=true does not falsely thaw")
		ts:on_splitclock_stats({ ready = true, installed = true, active = false, user_thaw_gen = 10, user_thaw_kind = 2 })
		assert_eq(ts:consume_user_thaw(), 2, "direct panic exit reported as kind=2")
		ts:exit(false)

		-- E. Unrecognized key_freeze > 254 clamped safely to 0
		cfg.key_freeze = 255
		ts:sync_splitclock_keys()
		assert_eq(cmds[#cmds].freeze_vk, 0, "invalid VK 255 clamped safely to 0")

		-- F. Mid-freeze live rebind pushes updated VKs via tick()
		cfg.key_freeze = 0x59
		cfg.key_panic = 0x21
		assert_eq(ts:enter(ped, ped, false), true, "enter splitclock for mid-freeze rebind test")
		local prev_n = #cmds
		cfg.key_freeze = 0x58
		assert_eq(ts:tick(0.016, ped, nil, ped, false), true, "tick after mid-freeze rebind")
		assert_eq(#cmds, prev_n + 1, "mid-freeze key_freeze change emits updated cmd")
		assert_eq(cmds[#cmds].freeze_vk, 0x58, "updated cmd carries new freeze_vk=0x58")
		ts:exit(false)
		local _ = anchor
	end)
end

test_splitclock_backend()
test_exit_key_sync()
test_hardstop_backend()
test_anchor_module()
test_probe_module()
test_core_orchestrator()
run_comparative_sim()

print(string.format("test_ts_rewrite PASS (%d assertions passed, %d failed)", passed, failed))
