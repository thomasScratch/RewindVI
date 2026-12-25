--!nonstrict
-- tests/test_slowmo.luau — Offline unit tests for src/lib/rewindvi_slowmo.luau.
-- Covers ERROR.md #1 & #2 + defects #2, #6, #7, #24, #28, #29, #30.
-- Run with: .\tools\bin\luau.exe tests\test_slowmo.luau

local SlowMo = require("../src/lib/rewindvi_slowmo")
local Natives = require("../src/lib/rewindvi_natives")
local Math3d = require("../src/lib/rewindvi_math3d")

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
	return string.format("H_%014d", id)
end

local H = Natives.H

local MOD_FNS = { SlowMo.new, Natives.valid_entity }

local function with_mock_env(fn: (env: any) -> ())
	local saved_envs = {}
	for i = 1, #MOD_FNS do
		local e = getfenv(MOD_FNS[i])
		saved_envs[i] = { env = e, vise = e.vise }
	end
	local saved_cal = {}
	for k, v in Natives.cal do
		saved_cal[k] = v
	end
	for k in Natives._active_tc_vars do
		Natives._active_tc_vars[k] = nil
	end

	local env = {
		calls = {},
		valid = {},
		dead = {},
		switching = false,
		focus_enabled = true,
		focus_active = true,
		meter = 0.5,
		tc_idx = 3,
		tc_vars = {},
		playing_postfx = {},
		fail_set_meter = false,
		time_scale = 1.0,
		disabled_events = {},
		charge_deltas = {},
		now_ms = 1000.0,
		logs = {},
	}

	function env.reset_calls()
		table.clear(env.calls)
		table.clear(env.disabled_events)
		table.clear(env.charge_deltas)
	end

	function env.count(hash: string): number
		local n = 0
		for i = 1, #env.calls do
			if env.calls[i].hash == hash then
				n += 1
			end
		end
		return n
	end

	function env.last_call(hash: string): any
		for i = #env.calls, 1, -1 do
			if env.calls[i].hash == hash then
				return env.calls[i]
			end
		end
		return nil
	end

	local mock_vise = {
		perf = {
			now_ms = function()
				return env.now_ms
			end,
		},
		log = function(msg: string)
			table.insert(env.logs, tostring(msg))
		end,
		native = {
			handle_valid = function(h: any): boolean
				return type(h) == "string" and #h == 16 and env.valid[h] == true
			end,
			call = function(hash: string, sig: string, ...: any): any
				local args = { ... }
				table.insert(env.calls, { hash = hash, sig = sig, args = args })
				if hash == H.DOES_ENTITY_EXIST then
					return env.valid[args[1]] == true
				elseif hash == H.IS_PLAYER_SWITCH_IN_PROGRESS then
					return env.switching
				elseif hash == H.IS_ENTITY_DEAD then
					return env.dead[args[1]] == true
				elseif hash == H.IS_SPECIAL_ABILITY_ENABLED then
					return env.focus_enabled
				elseif hash == H.IS_SPECIAL_ABILITY_ACTIVE then
					return env.focus_active
				elseif hash == H.VI_GET_SPECIAL_ABILITY_AMOUNT then
					return env.meter
				elseif hash == H.SET_SPECIAL_ABILITY_METER then
					if env.fail_set_meter then
						error("SET_SPECIAL_ABILITY_METER unavailable")
					end
					env.meter = args[3]
					return nil
				elseif hash == H.VI_CHARGE_SPECIAL_ABILITY then
					table.insert(env.charge_deltas, args[3])
					env.meter += args[3]
					return nil
				elseif hash == H.SPECIAL_ABILITY_SET_DISABLED then
					table.insert(env.disabled_events, { ped = args[1], slot = args[2], disabled = args[3] })
					return nil
				elseif hash == H.GET_TIMECYCLE_MODIFIER_INDEX then
					return env.tc_idx
				elseif hash == H.SET_TIME_SCALE then
					env.time_scale = args[1]
					return nil
				elseif hash == H.RESET_TIME_SCALE_EFFECTS then
					env.time_scale = 1.0
					return nil
				elseif hash == H.VISE_SET_TC_VAR then
					env.tc_vars[args[1]] = args[2]
					return true
				elseif hash == H.VISE_CLEAR_TC_VAR then
					env.tc_vars[args[1]] = nil
					return true
				elseif hash == H.ANIMPOSTFX_IS_STACKHASH_PLAYING then
					return env.playing_postfx[args[1]] == true
				elseif hash == H.ANIMPOSTFX_STOP_STACKHASH then
					env.playing_postfx[args[1]] = false
					return nil
				end
				return nil
			end,
		},
	}

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = mock_vise
	end
	-- Reset calibration to clean baseline
	Natives.cal.focus_slot = 1
	Natives.cal.focus_m_max = 1.0
	Natives.cal.focus_mult_ok = true
	Natives.cal.focus_pin_mode = "meter"
	Natives.cal.focus_deactivate_mode = "reset"
	Natives.cal.focus_audio_mode = 7

	local ok, err = pcall(fn, env)

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = saved_envs[i].vise
	end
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

-- 1. Default backend, speed clamping/rounding, live set_speed sync
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	local cfg = { slowmo_speed = 0.25 }
	local sm = SlowMo.new(Natives, Math3d, cfg)
	assert_eq(sm.backend, "timescale", "default backend is timescale")
	assert_near(sm:get_speed(), 0.25, 1e-6, "reads cfg.slowmo_speed")

	assert_near(sm:set_speed(0.01), 0.05, 1e-6, "clamp min 0.05")
	assert_near(cfg.slowmo_speed, 0.05, 1e-6, "syncs cfg.slowmo_speed min")
	assert_near(cfg.timescale_factor, 0.05, 1e-6, "syncs cfg.timescale_factor min")
	assert_near(sm:set_speed(2.5), 1.00, 1e-6, "clamp max 1.00")
	assert_near(sm:set_speed(0.234), 0.23, 1e-6, "rounds down 2 dec")
	assert_near(sm:set_speed(0.236), 0.24, 1e-6, "rounds up 2 dec")
	assert_near(sm:set_speed(0 / 0), 0.30, 1e-6, "NaN falls back to 0.30")
	assert_eq(env.count(H.SET_TIME_SCALE), 0, "inactive set_speed does not emit SET_TIME_SCALE")

	local ok, err = sm:enter(ped, 1.0)
	assert_eq(ok, true, "timescale enter ok")
	assert_eq(err, nil, "timescale enter err nil")
	assert_near(env.time_scale, 0.30, 1e-6, "enter applies current speed")
	assert_eq(sm:get_telemetry().hold_mode, "ts", "hold_mode ts")

	sm:set_speed(0.18)
	assert_near(env.time_scale, 0.18, 1e-6, "live set_speed applies SET_TIME_SCALE immediately")
	-- Runtime-only speed change MUST NOT mutate cfg.slowmo_speed or cfg.timescale_factor!
	assert_near(sm:set_runtime_speed(0.55), 0.55, 1e-6, "set_runtime_speed returns clamped value")
	assert_near(sm:get_speed(), 0.55, 1e-6, "get_speed returns runtime speed")
	assert_near(sm:get_telemetry().speed, 0.55, 1e-6, "telemetry shows live runtime speed")
	assert_near(env.time_scale, 0.55, 1e-6, "live set_runtime_speed applies SET_TIME_SCALE")
	assert_near(cfg.slowmo_speed, 0.18, 1e-6, "cfg.slowmo_speed NOT mutated by runtime speed")
	assert_near(cfg.timescale_factor, 0.18, 1e-6, "cfg.timescale_factor NOT mutated by runtime speed")
	-- Settings set_speed clears runtime override and updates cfg
	sm:set_speed(0.42)
	assert_near(cfg.slowmo_speed, 0.42, 1e-6, "set_speed updates cfg.slowmo_speed")
	assert_near(sm:get_speed(), 0.42, 1e-6, "set_speed updates active speed")
	assert_near(env.time_scale, 0.42, 1e-6, "set_speed applies SET_TIME_SCALE")
	-- Direct mutation of cfg.timescale_factor (when slowmo_speed cleared) still clamped in tick
	cfg.slowmo_speed = nil
	cfg.timescale_factor = 0.001
	sm:tick(0.03, ped, 1.03)
	assert_near(env.time_scale, 0.05, 1e-6, "tick clamps mutated timescale_factor to 0.05")
end)

-- 2. timescale enters under focus_disabled; pauses on switch & dead, then auto-resumes
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.focus_enabled = false
	env.switching = true
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "timescale", slowmo_speed = 0.40 })
	local ok, err = sm:enter(ped, 1.0)
	assert_eq(ok, true, "ts enters even when focus_disabled + switch")
	assert_eq(err, nil, "ts err nil")
	assert_near(env.time_scale, 1.0, 1e-6, "ts paused at 1.0 under switch")
	assert_eq(sm.paused_reason, "switch", "ts paused_reason == switch")
	env.switching = false
	sm:tick(0.03, ped, 1.01)
	assert_near(env.time_scale, 0.40, 1e-6, "ts resumes 0.40 after switch clears")
	assert_eq(sm.paused_reason, nil, "ts clears paused_reason after switch")

	env.dead[ped] = true
	ok, err = sm:tick(0.03, ped, 1.03)
	assert_eq(ok, true, "ts dead tick stays alive")
	assert_eq(sm.paused_reason, "dead", "ts paused_reason == dead")
	assert_eq(sm.user_enabled, true, "ts user_enabled stays true on death")
	assert_near(env.time_scale, 1.0, 1e-6, "ts releases timescale on death")
	assert_eq(sm:get_telemetry().hold_mode, "paused", "hold_mode paused on dead")

	local ped2 = make_handle(2)
	env.valid[ped2] = true
	ok, err = sm:tick(0.03, ped2, 2.0)
	assert_eq(ok, true, "ts respawn resume ok")
	assert_eq(sm.paused_reason, nil, "ts clears paused_reason on respawn")
	assert_near(env.time_scale, 0.40, 1e-6, "ts re-applies speed on respawn")
	assert_eq(sm:get_telemetry().hold_mode, "ts", "hold_mode returns to ts")
end)

-- 3. focus disabled fallback -> does not burn retries -> auto re-engage on enable
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.focus_enabled = false
	env.focus_active = false
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus", slowmo_speed = 0.35 })

	local ok, err = sm:enter(ped, 1.0)
	assert_eq(ok, true, "focus disabled enters fallback without abort")
	assert_eq(err, nil, "focus disabled err nil")
	assert_eq(sm.fallback_active, true, "fallback_active true")
	assert_eq(sm.rearm_retries, 0, "no retry burned when disabled")
	assert_near(env.time_scale, 0.35, 1e-6, "fallback asserts timescale")
	assert_eq(sm:get_telemetry().hold_mode, "focus+ts", "hold_mode focus+ts in fallback")

	-- Still disabled after 1s of polls -> retries stay 0
	for i = 1, 4 do
		sm:tick(0.26, ped, 1.0 + i * 0.26)
	end
	assert_eq(sm.rearm_retries, 0, "retries remain 0 across disabled polls")
	assert_eq(sm.fallback_active, true, "stays in fallback while disabled")

	-- Re-enable Focus -> poll re-engages Focus and holds timescale until active confirmed
	env.focus_enabled = true
	env.focus_active = false
	sm:tick(0.26, ped, 2.35)
	assert_eq(sm._focus_engaged, true, "re-engaged focus once enabled")
	assert_eq(sm.fallback_active, true, "holds fallback timescale until IS_SPECIAL_ABILITY_ACTIVE")
	assert_near(env.time_scale, 0.35, 1e-6, "timescale still held before confirm")

	-- Active confirmed -> releases timescale (focus_apply_timescale == false)
	env.focus_active = true
	sm:tick(0.03, ped, 2.38)
	assert_eq(sm.fallback_active, false, "clears fallback_active once confirmed")
	assert_near(env.time_scale, 1.0, 1e-6, "releases timescale once Focus confirmed active")
	assert_eq(sm:get_telemetry().hold_mode, "focus", "hold_mode focus")
end)

-- 4. Action-resilient persistence: 12 retries with zero abort, then 2s reset
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.focus_enabled = true
	env.focus_active = true
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus", slowmo_speed = 0.25 })
	sm:enter(ped, 0.0)
	sm:tick(0.03, ped, 0.03)
	assert_eq(sm._focus_confirmed_on, true, "focus confirmed")

	env.focus_active = false
	local t = 0.03
	for i = 1, 12 do
		t += 0.30
		local ok, err = sm:tick(0.30, ped, t)
		assert_eq(ok, true, "retry " .. i .. " never aborts")
		assert_eq(err, nil, "retry " .. i .. " err nil")
		assert_near(env.time_scale, 0.25, 1e-6, "holds timescale during rearm " .. i)
	end
	assert_eq(sm.rearm_retries, 12, "counted 12 retries without abort")

	env.focus_active = true
	sm:tick(0.03, ped, t + 0.03)
	assert_eq(sm.rearm_retries, 12, "retries not reset immediately")
	sm:tick(2.10, ped, t + 2.13)
	assert_eq(sm.rearm_retries, 0, "retries reset after 2.0s stable active")
end)

-- 5. Mid-action dead/switch pause & auto-resume in focus mode + pre_meter preserved
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.meter = 0.42
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus", slowmo_speed = 0.30 })
	sm:enter(ped, 1.0)
	assert_near(sm.pre_meter, 0.42, 1e-6, "captured pre_meter 0.42")

	env.switching = true
	local ok = sm:tick(0.03, ped, 1.03)
	assert_eq(ok, true, "switch pause ok")
	assert_eq(sm.paused_reason, "switch", "paused_reason switch")
	assert_eq(sm.user_enabled, true, "user_enabled preserved on switch")
	assert_near(sm.pre_meter, 0.42, 1e-6, "pre_meter preserved on switch")

	env.switching = false
	env.dead[ped] = true
	sm:tick(0.03, ped, 1.06)
	-- Recovers from switch first tick, then detects dead next tick
	assert_eq(sm.paused_reason, "dead", "transitions to dead pause when dead")
	env.dead[ped] = false
	sm:tick(0.03, ped, 1.20)
	assert_eq(sm.paused_reason, nil, "resumes cleanly after dead clears")
	assert_near(sm.pre_meter, 0.42, 1e-6, "pre_meter still 0.42")
end)

-- 6. focus_apply_timescale = true
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	local sm = SlowMo.new(Natives, Math3d, {
		slowmo_backend = "focus",
		slowmo_speed = 0.22,
		focus_apply_timescale = true,
	})
	sm:enter(ped, 0.0)
	sm:tick(0.03, ped, 0.03)
	assert_near(env.time_scale, 0.22, 1e-6, "focus_apply_timescale asserts speed")
	assert_eq(sm:get_telemetry().hold_mode, "focus+ts", "hold_mode focus+ts")
	sm:set_speed(0.55)
	assert_near(env.time_scale, 0.55, 1e-6, "live set_speed updates focus+ts timescale")
end)

-- 7. Defect #6: deferred 2-tick disabled re-enable + force_cleanup flush + re-enter flush
with_mock_env(function(env)
	Natives.cal.focus_deactivate_mode = "disabled"
	local ped = make_handle(1)
	env.valid[ped] = true
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus" })
	sm:enter(ped, 0.0)
	env.reset_calls()
	sm:exit()
	assert_eq(#env.disabled_events, 1, "exit queues only disabled=true (no same-tick false)")
	assert_eq(env.disabled_events[1].disabled, true, "first call disabled=true")
	sm:service_pending(0.03)
	assert_eq(#env.disabled_events, 1, "tick 1 still waiting before re-enable")
	sm:service_pending(0.03)
	assert_eq(#env.disabled_events, 2, "tick 2 emits disabled=false")
	assert_eq(env.disabled_events[2].disabled, false, "second call disabled=false")

	-- force_cleanup flushes pending immediately
	sm:enter(ped, 1.0)
	env.reset_calls()
	sm:exit()
	assert_eq(#env.disabled_events, 1, "second exit queued disabled=true")
	sm:force_cleanup()
	assert_eq(#env.disabled_events, 2, "force_cleanup flushed disabled=false immediately")
	assert_eq(env.disabled_events[2].disabled, false, "flushed event is disabled=false")

	-- re-enter before tick 2 flushes pending immediately before activating
	sm:enter(ped, 2.0)
	sm:exit()
	env.reset_calls()
	sm:enter(ped, 2.05)
	assert_eq(#env.disabled_events, 1, "re-enter flushed pending disabled=false")
	assert_eq(env.disabled_events[1].disabled, false, "re-enter flush is disabled=false")
end)

-- 8. Defect #7: suspend / resume preserving pre_meter, pre_tc_idx, pre_tc_strength
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.meter = 0.37
	env.tc_idx = 11
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus", default_tc_strength = 0.8 })
	sm:enter(ped, 0.0)
	assert_near(sm.pre_meter, 0.37, 1e-6, "initial pre_meter 0.37")
	assert_eq(sm.pre_tc_idx, 11, "initial pre_tc_idx 11")
	assert_near(sm.pre_tc_strength, 0.8, 1e-6, "initial pre_tc_strength 0.8")

	sm:suspend("teleporting")
	assert_eq(sm.active, true, "suspend keeps active=true")
	assert_eq(sm.user_enabled, true, "suspend keeps user_enabled=true")
	assert_eq(sm.paused_reason, "teleporting", "suspend sets paused_reason")
	assert_eq(sm:get_telemetry().hold_mode, "paused", "suspend hold_mode paused")

	env.meter = 0.99
	env.tc_idx = 99
	env.focus_enabled = false
	local ok = sm:resume(ped, 1.0)
	assert_eq(ok, true, "resume does not abort on transient focus_disabled")
	assert_near(sm.pre_meter, 0.37, 1e-6, "resume preserved pre_meter")
	assert_eq(sm.pre_tc_idx, 11, "resume preserved pre_tc_idx")
	assert_near(sm.pre_tc_strength, 0.8, 1e-6, "resume preserved pre_tc_strength")

	sm:exit()
	assert_near(env.meter, 0.37, 1e-6, "exit after resume restored original pre_meter")
end)

-- 9. Defect #24: edge-only heavy FX / audio suppression + opt-in per-tick + candidates
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	local cfg = {
		slowmo_backend = "focus",
		slowmo_tc_overrides = { [0x1234] = 0.0 },
	}
	local sm = SlowMo.new(Natives, Math3d, cfg)
	sm:enter(ped, 0.0)
	assert_eq(env.count(H.ANIMPOSTFX_STOP_ALL), 1, "edge STOP_ALL called once on enter")
	assert_eq(env.count(H.CLEAR_TIMECYCLE_MODIFIER), 1, "edge CLEAR_TIMECYCLE_MODIFIER once")
	assert_eq(env.count(H.DEACTIVATE_AUDIO_SLOWMO_MODE), 1, "edge DEACTIVATE_AUDIO_SLOWMO_MODE once")
	assert_eq(env.count(H.VISE_SET_TC_VAR), 1, "edge tc override applied once")

	env.reset_calls()
	sm:tick(0.03, ped, 0.03)
	sm:tick(0.03, ped, 0.06)
	assert_eq(env.count(H.ANIMPOSTFX_STOP_ALL), 0, "no per-tick STOP_ALL by default")
	assert_eq(env.count(H.CLEAR_TIMECYCLE_MODIFIER), 0, "no per-tick CLEAR_TIMECYCLE_MODIFIER")
	assert_eq(env.count(H.DEACTIVATE_AUDIO_SLOWMO_MODE), 0, "no per-tick DEACTIVATE_AUDIO_SLOWMO_MODE")
	assert_eq(env.count(H.SET_DEAD_EYE_AURA_BY_HASH), 2, "cheap aura suppress kept per tick")
	assert_eq(env.count(H.SET_TIMECYCLE_MODIFIER_STRENGTH), 2, "strength 0 kept per tick")

	-- Explicit opt-in per-tick STOP_ALL
	cfg.slowmo_stop_all_postfx_per_tick = true
	env.reset_calls()
	sm:tick(0.03, ped, 0.09)
	assert_eq(env.count(H.ANIMPOSTFX_STOP_ALL), 1, "opt-in per-tick STOP_ALL fires")

	-- Candidate stackhash mode skips STOP_ALL completely
	cfg.slowmo_animpostfx_candidates = { 0xCAFE }
	env.playing_postfx[0xCAFE] = true
	env.reset_calls()
	sm:tick(0.03, ped, 0.12)
	assert_eq(env.count(H.ANIMPOSTFX_STOP_ALL), 0, "candidates bypass STOP_ALL")
	assert_eq(env.count(H.ANIMPOSTFX_STOP_STACKHASH), 1, "playing candidate stopped")
end)

-- 10. Defect #29: post-pin min_meter/max_meter seed (not polluted by pre_meter)
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.meter = 0.20
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus" })
	sm:enter(ped, 0.0)
	env.meter = 0.95
	sm:tick(0.03, ped, 0.03)
	env.meter = 0.90
	sm:tick(0.03, ped, 0.06)
	local tel = sm:get_telemetry()
	assert_near(tel.min_meter, 0.90, 1e-6, "min_meter seeded post-pin (not 0.20)")
	assert_near(tel.max_meter, 0.95, 1e-6, "max_meter seeded post-pin")
	assert_near(tel.sawtooth_drop, 0.10, 1e-6, "sawtooth_drop == 1.0 - 0.90")
end)

-- 11. Defect #30: fallback VI_CHARGE_SPECIAL_ABILITY passes delta (target - cur)
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.meter = 0.65
	env.fail_set_meter = true
	local sm = SlowMo.new(Natives, Math3d, { slowmo_backend = "focus" })
	sm:enter(ped, 0.0)
	assert_true(#env.charge_deltas >= 1, "fallback VI_CHARGE_SPECIAL_ABILITY invoked")
	assert_near(env.charge_deltas[1], 0.35, 1e-6, "passes delta 0.35 instead of raw target 1.0")
end)

-- 12. Legacy slowmo_keep_on_action = false + live backend switch + zero-alloc telemetry
with_mock_env(function(env)
	local ped = make_handle(1)
	env.valid[ped] = true
	env.focus_enabled = false
	local cfg = { slowmo_backend = "focus", slowmo_keep_on_action = false, slowmo_speed = 0.30 }
	local sm = SlowMo.new(Natives, Math3d, cfg)
	local ok, err = sm:enter(ped, 0.0)
	assert_eq(ok, false, "legacy rejects focus_disabled")
	assert_eq(err, "focus_disabled", "legacy err focus_disabled")

	env.focus_enabled = true
	env.switching = true
	ok, err = sm:enter(ped, 0.0)
	assert_eq(ok, false, "legacy rejects switch_in_progress")
	assert_eq(err, "switch_in_progress", "legacy err switch_in_progress")

	env.switching = false
	env.focus_active = false
	ok = sm:enter(ped, 0.0)
	assert_eq(ok, true, "legacy enters when enabled")
	local t = 0.0
	local got_err: any = nil
	for _ = 1, 6 do
		t += 0.30
		ok, got_err = sm:tick(0.30, ped, t)
		if not ok then
			break
		end
	end
	assert_eq(ok, false, "legacy aborts after 4 retries")
	assert_eq(got_err, "rearm_exhausted", "legacy err rearm_exhausted")
	assert_eq(sm.rearm_retries, 4, "legacy stops at 4 retries")

	-- Live backend switch & pre-allocated telemetry table identity
	local sm2 = SlowMo.new(Natives, Math3d, { slowmo_backend = "timescale", slowmo_speed = 0.25 })
	local tel1 = sm2:get_telemetry()
	env.focus_enabled = true
	env.focus_active = true
	sm2:enter(ped, 1.0)
	assert_eq(sm2.backend, "timescale", "starts timescale")
	sm2:set_backend("focus", ped, 1.1)
	assert_eq(sm2.backend, "focus", "live switch to focus")
	assert_eq(sm2._focus_engaged, true, "focus engaged on live switch")
	sm2._cfg.slowmo_backend = "timescale"
	sm2:tick(0.03, ped, 1.13)
	assert_eq(sm2.backend, "timescale", "auto-detects cfg.slowmo_backend mutation in tick")
	assert_near(env.time_scale, 0.25, 1e-6, "timescale applied after auto switch")
	local tel2 = sm2:get_telemetry()
	assert_eq(tel1, tel2, "get_telemetry reuses pre-allocated table")
end)

print(string.format("test_slowmo PASS (%d assertions passed, %d failed)", passed, failed))
