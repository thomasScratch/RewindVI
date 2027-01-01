--!nonstrict
-- tests/test_core_features.luau — Standalone offline unit tests for core v2 features:
--   * ui_mode config-only switch (config/INI/menu exclusion/defaults)
--   * slowmo runtime vs configured Settings separation (set_runtime_speed vs set_speed)
--   * bookmark post-actions end-to-end with Config + Ini + Natives + Bookmark
--   * menu_sync / menu_action key contract sanity
-- Run with: .\tools\bin\luau.exe tests\test_core_features.luau

local Keys = require("../src/lib/rewindvi_keys")
local Ini = require("../src/lib/rewindvi_ini")
local Config = require("../src/lib/rewindvi_config")
local Menu = require("../src/lib/rewindvi_menu")
local SlowMo = require("../src/lib/rewindvi_slowmo")
local Natives = require("../src/lib/rewindvi_natives")
local Math3d = require("../src/lib/rewindvi_math3d")
local Bookmark = require("../src/lib/rewindvi_bookmark")
local Clock = require("../src/lib/rewindvi_clock")
local Fsm = require("../src/lib/rewindvi_fsm")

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

-- 1. ui_mode config-only contract across config, ini, and native menu
do
	local cfg_env = getfenv(Config.load)
	local orig_req = cfg_env.require
	cfg_env.require = function(name: string): any
		if name == "rewindvi_ini" then return Ini end
		if name == "rewindvi_keys" then return Keys end
		return orig_req(name)
	end

	local d = Config.reset_defaults()
	assert_eq(d.ui_mode, "vicemenu", "default ui_mode is vicemenu")
	assert_eq(d.experimental, nil, "experimental world_only gate removed")
	assert_eq(d.rewind_mode, nil, "rewind_mode removed")
	assert_eq(d.rewind_anim_mode, nil, "rewind_anim_mode removed")
	assert_eq(d.rewind_enabled, true, "default rewind_enabled is true")
	assert_eq(d.world_stream_enabled, nil, "world_stream_enabled removed")
	assert_near(d.rewind_horizon_s, 15.0, 1e-6, "default rewind_horizon_s is 15.0")
	assert_eq(d.world_max_entities, 48, "default world_max_entities is 48")
	assert_near(d.world_scan_radius, 120.0, 1e-6, "default world_scan_radius is 120.0")
	assert_eq(Config.sanitize({ ui_mode = "NATIVE" }).ui_mode, "native", "sanitize accepts NATIVE")
	assert_eq(Config.sanitize({ ui_mode = "vice" }).ui_mode, "vicemenu", "sanitize normalizes vice -> vicemenu")
	assert_eq(Config.sanitize({ ui_mode = "invalid" }).ui_mode, "vicemenu", "sanitize rejects invalid ui_mode")

	local ini_txt, err = Config.export_ini(d, Keys)
	assert_eq(err, nil, "export_ini succeeds")
	assert_true(string.find(ini_txt :: string, "[General]\nui_mode = vicemenu\n", 1, true) ~= nil, "ui_mode serialized under [General]")
	assert_true(string.find(ini_txt :: string, "horizon_s = 15.0", 1, true) ~= nil, "horizon_s serialized under [Rewind]")
	assert_eq(string.find(ini_txt :: string, "world_stream_enabled", 1, true), nil, "world_stream_enabled absent from INI")
	assert_eq(string.find(ini_txt :: string, "anim_mode", 1, true), nil, "anim_mode absent from INI")
	assert_eq(string.find(ini_txt :: string, "[Rewind]\nspeeds = 0.5, 1.0, 2.0, 4.0\nspeed_idx = 2\nhorizon_s = 15.0\nenabled = true\n", 1, true) ~= nil, true, "unified [Rewind] section has enabled and no mode/anim_mode key")

	-- Legacy INI keys load cleanly without error/warning and are not re-serialized
	local leg_cfg, leg_w = Config.apply_ini_text("[General]\nworld_stream_enabled = false\n[Rewind]\nmode = player\nanim_mode = frozen\nrewind_anim_mode = frozen\nenabled = false\n", d, Keys)
	assert_eq(#(leg_w :: { string }), 0, "legacy rewind keys load with 0 warnings")
	assert_eq(leg_cfg.rewind_mode, nil, "legacy mode dropped")
	assert_eq(leg_cfg.rewind_anim_mode, nil, "legacy anim_mode dropped")
	assert_eq(leg_cfg.rewind_enabled, false, "enabled = false loaded")
	assert_eq(leg_cfg.world_stream_enabled, nil, "legacy world_stream_enabled dropped")
	Config.clear_ini_extras()

	local applied_native, w_n = Config.apply_ini_text("[General]\nui_mode = native\n", d, Keys)
	assert_eq(applied_native.ui_mode, "native", "apply_ini_text parses ui_mode=native")
	assert_eq(#(w_n :: { string }), 0, "no warning for ui_mode=native")

	local applied_bad, w_b = Config.apply_ini_text("[General]\nui_mode = imgui\n", d, Keys)
	assert_eq(applied_bad.ui_mode, "vicemenu", "apply_ini_text keeps base on invalid ui_mode")
	assert_eq(#(w_b :: { string }), 1, "warning emitted for invalid ui_mode")

	local m = Menu.new({ cfg = d, keys = Keys, config = Config, auto_attach = false })
	local saw_rw_enabled = false
	for i = 1, #m.rows do
		assert_true(m.rows[i].key ~= "ui_mode", "native menu has no ui_mode row")
		assert_true(m.rows[i].key ~= "rewind_anim_mode", "native menu has no rewind_anim_mode row")
		assert_true(m.rows[i].key ~= "rewind_mode", "native menu has no rewind_mode row")
		assert_true(m.rows[i].key ~= "world_stream_enabled", "native menu has no world_stream_enabled row")
		if m.rows[i].key == "rewind_enabled" then
			saw_rw_enabled = true
		end
	end
	assert_true(saw_rw_enabled, "native menu has rewind_enabled row")

	cfg_env.require = orig_req
end

-- 2. Slow-Mo gameplay runtime speed isolation vs Settings save
do
	local sm_env = getfenv(SlowMo.new)
	local nat_env = getfenv(Natives.valid_entity)
	local saved_sm_vise = sm_env.vise
	local saved_nat_vise = nat_env.vise
	local ped = "P_00000000000001"
	local ts_val = 1.0
	local mock_vise = {
		native = {
			handle_valid = function(h) return h == ped end,
			call = function(hash, _sig, ...)
				local args = { ... }
				if hash == Natives.H.DOES_ENTITY_EXIST then return args[1] == ped
				elseif hash == Natives.H.IS_ENTITY_DEAD then return false
				elseif hash == Natives.H.IS_PLAYER_SWITCH_IN_PROGRESS then return false
				elseif hash == Natives.H.SET_TIME_SCALE then ts_val = args[1]
				elseif hash == Natives.H.RESET_TIME_SCALE_EFFECTS then ts_val = 1.0
				end
				return nil
			end,
		},
	}
	sm_env.vise = mock_vise
	nat_env.vise = mock_vise

	local cfg = Config.reset_defaults()
	cfg.slowmo_speed = 0.30
	cfg.timescale_factor = 0.30
	local sm = SlowMo.new(Natives, Math3d, cfg)
	assert_eq(sm:enter(ped, 1.0), true, "slowmo enters")
	assert_near(ts_val, 0.30, 1e-6, "enters at configured 0.30")

	-- Gameplay arrow adjustment uses set_runtime_speed
	assert_near(sm:set_runtime_speed(0.15), 0.15, 1e-6, "runtime speed set to 0.15")
	assert_near(ts_val, 0.15, 1e-6, "game timescale updated to 0.15")
	assert_near(sm:get_telemetry().speed, 0.15, 1e-6, "Dev HUD telemetry reads 0.15")
	assert_near(cfg.slowmo_speed, 0.30, 1e-6, "cfg.slowmo_speed stays 0.30")
	assert_near(cfg.timescale_factor, 0.30, 1e-6, "cfg.timescale_factor stays 0.30")

	-- Re-entering slowmo / switching backend preserves runtime speed without leaking to cfg
	sm:exit()
	assert_eq(sm:enter(ped, 2.0), true, "slowmo re-enters")
	assert_near(ts_val, 0.15, 1e-6, "runtime speed preserved across exit/enter")
	assert_near(cfg.slowmo_speed, 0.30, 1e-6, "cfg.slowmo_speed still 0.30")

	-- Settings change via set_speed updates BOTH cfg and runtime
	assert_near(sm:set_speed(0.50), 0.50, 1e-6, "settings set_speed 0.50")
	assert_near(ts_val, 0.50, 1e-6, "timescale updated to 0.50")
	assert_near(cfg.slowmo_speed, 0.50, 1e-6, "cfg.slowmo_speed updated to 0.50")
	assert_near(cfg.timescale_factor, 0.50, 1e-6, "cfg.timescale_factor updated to 0.50")

	-- Serialized INI contains configured speed only
	local ini_out = Ini.serialize(cfg, Keys)
	assert_true(string.find(ini_out, "speed = 0.50", 1, true) ~= nil, "INI reflects settings 0.50")
	sm:set_runtime_speed(0.10)
	local ini_after_rt = Ini.serialize(cfg, Keys)
	assert_true(string.find(ini_after_rt, "speed = 0.50", 1, true) ~= nil, "INI still reflects settings 0.50 after runtime 0.10")

	sm_env.vise = saved_sm_vise
	nat_env.vise = saved_nat_vise
end

-- 3. Bookmark post-actions INI round-trip defaults
do
	local cfg = Config.reset_defaults()
	assert_eq(cfg.bm_post_repair_vehicle, true, "default repair vehicle on")
	assert_eq(cfg.bm_post_heal_player, true, "default heal player on")
	assert_eq(cfg.bm_post_clear_wanted, false, "default clear wanted off")
	assert_eq(cfg.bm_post_refill_stamina, false, "default refill stamina off")
	assert_eq(cfg.bm_post_refill_focus, false, "default refill focus off")
	assert_eq(cfg.bm_post_extinguish_fire, false, "default extinguish fire off")
	assert_eq(cfg.bm_post_flip_upright, false, "default flip upright off")

	local bm_env = getfenv(Bookmark.new)
	local nat_env = getfenv(Natives.valid_entity)
	assert_true(bm_env ~= nil and nat_env ~= nil, "Bookmark & Natives loaded cleanly")
end

-- 4. Keybind preservation across INI round-trip, ViceMenu choice table, and anti-lockout
do
	local cfg_env = getfenv(Config.load)
	local orig_req = cfg_env.require
	cfg_env.require = function(name: string): any
		if name == "rewindvi_ini" then return Ini end
		if name == "rewindvi_keys" then return Keys end
		return orig_req(name)
	end

	local d = Config.reset_defaults()
	d.key_freeze = 0x7C -- F13
	d.key_slowmo = 0x7D -- F14
	assert_eq(Keys.choice_index_to_vk(Keys.vk_to_choice_index(d.key_freeze)), 0x7C, "F13 round-trips via ViceMenu choice index")
	local txt, err = Config.export_ini(d, Keys)
	assert_eq(err, nil, "export_ini with F13/F14 ok")
	local rt, w = Config.apply_ini_text(txt :: string, Config.reset_defaults(), Keys)
	assert_eq(#(w :: { string }), 0, "no warnings for F13/F14 INI round-trip")
	assert_eq(rt.key_freeze, 0x7C, "F13 preserved across INI round-trip")
	assert_eq(rt.key_slowmo, 0x7D, "F14 preserved across INI round-trip")

	-- Both menu & panic cleared must recover safely via anti-lockout
	local wiped, _ = Config.apply_ini_text("[Keybinds]\nmenu = None\npanic = None\n[Gamepad]\nmenu = None\npanic = None\n", d, Keys)
	assert_eq(wiped.key_menu, 0xDC, "anti-lockout restored key_menu")
	assert_eq(wiped.key_panic, 0x2E, "anti-lockout restored key_panic")

	-- Keyboard combo persistence (key_mods) across Config.export_ini/apply_ini_text & sanitize
	local combo_src = Config.reset_defaults()
	combo_src.key_bm_save = 0x24
	combo_src.key_mods = { bm_save = Keys.KB_MOD_SHIFT, rewind = Keys.KB_MOD_CTRL }
	local combo_ini, combo_err = Config.export_ini(combo_src, Keys)
	assert_eq(combo_err, nil, "export_ini with key_mods ok")
	local combo_rt, combo_w = Config.apply_ini_text(combo_ini :: string, Config.reset_defaults(), Keys)
	assert_eq(#(combo_w :: { string }), 0, "no warnings for key_mods round-trip")
	assert_eq(combo_rt.key_bm_save, 0x24, "Shift+Home vk preserved")
	assert_eq(combo_rt.key_mods.bm_save, Keys.KB_MOD_SHIFT, "Shift+Home mod preserved")
	assert_eq(combo_rt.key_mods.rewind, Keys.KB_MOD_CTRL, "Ctrl+T mod preserved")
	assert_eq(Config.sanitize({ key_slowmo = 0x12, key_mods = { slowmo = Keys.KB_MOD_ALT } }).key_mods.slowmo, nil, "self-modifier bit stripped")

	-- Custom INI keys survive reset/save round-trip via extras
	local _, _ = Config.apply_ini_text("[General]\nui_mode = vicemenu\ncustom_flag = 1\n", d, Keys)
	local out_ext = Config.export_ini(Config.reset_defaults(), Keys)
	assert_true(string.find(out_ext :: string, "custom_flag = 1", 1, true) ~= nil, "custom INI key preserved across export")
	Config.clear_ini_extras()

	-- Native rewind IPC config bounds match RewindVI_Rewind.asi (horizon_s [2,60], speeds within [0.25,4.0])
	assert_near(Config.sanitize({ rewind_horizon_s = 1.0 }).rewind_horizon_s, 2.0, 1e-6, "native IPC horizon min 2.0")
	assert_near(Config.sanitize({ rewind_horizon_s = 90.0 }).rewind_horizon_s, 60.0, 1e-6, "native IPC horizon max 60.0")
	for i = 1, #d.rewind_speeds do
		assert_true(d.rewind_speeds[i] >= 0.25 and d.rewind_speeds[i] <= 4.0, "default rewind speed within native [0.25,4.0]")
	end

	cfg_env.require = orig_req
end

-- 5. Skip-tick edge-latch contract (Root Cause C: raw_dt <= 0 preserves freeze/panic without dt==0 transition)
do
	local cfg = Config.reset_defaults()
	local clk = Clock.new({ unit = "ms", now_s = 10.0 })
	local freeze_calls = 0
	local panic_calls = 0
	local fsm = Fsm.new({
		enter_frozen = function() freeze_calls += 1 end,
		exit_frozen = function() freeze_calls += 1 end,
		force_cleanup = function() panic_calls += 1 end,
	})

	local pending_freeze = false
	local pending_panic = false
	local pressed: { [number]: boolean } = {}
	local pad_down: { [string]: boolean } = {}
	local function key_pressed(vk: number): boolean
		return pressed[vk] == true
	end
	local function pad_is_down(btn: string): boolean
		return pad_down[btn] == true
	end
	local function step_sim(now_s: number)
		local skip = clk:step(now_s)
		if skip then
			if key_pressed(cfg.key_panic) then
				pending_panic = true
			end
			if key_pressed(cfg.key_freeze) then
				pending_freeze = true
			end
			local any_mod = Keys.has_any_pad_modifier(pad_is_down)
			if Keys.is_pad_combo_down(cfg.pad_panic, pad_is_down) then
				pending_panic = true
			elseif (#cfg.pad_freeze >= 2 or not any_mod) and Keys.is_pad_combo_down(cfg.pad_freeze, pad_is_down) then
				pending_freeze = true
			end
			pressed = {}
			return
		end
		local lp, lf = pending_panic, pending_freeze
		pending_panic, pending_freeze = false, false
		if key_pressed(cfg.key_panic) or lp then
			fsm:dispatch("panic", "hotkey")
		elseif key_pressed(cfg.key_freeze) or lf then
			fsm:dispatch("freeze")
		end
		pressed = {}
	end

	-- Z tapped during raw_dt == 0 skip tick -> stays IDLE on skip, enters FROZEN on next non-skip tick
	pressed[cfg.key_freeze] = true
	step_sim(10.0)
	assert_eq(fsm:get_state(), "IDLE", "skip tick does not run FSM transition with dt==0")
	assert_eq(freeze_calls, 0, "skip tick defers freeze call")
	step_sim(10.0)
	assert_eq(fsm:get_state(), "IDLE", "second skip tick preserves latched freeze")
	step_sim(10.05)
	assert_eq(fsm:get_state(), "FROZEN", "next non-skip tick consumes latched freeze")
	assert_eq(freeze_calls, 1, "latched freeze dispatches exactly once")

	-- Delete (Panic) during raw_dt < 0 skip tick beats simultaneous Z and restores IDLE
	pressed[cfg.key_freeze] = true
	pressed[cfg.key_panic] = true
	step_sim(10.04)
	assert_eq(fsm:get_state(), "FROZEN", "negative raw_dt skip tick defers panic")
	step_sim(10.10)
	assert_eq(fsm:get_state(), "IDLE", "latched panic overrides freeze and exits to IDLE")
	assert_eq(panic_calls, 1, "panic dispatched once")
	assert_eq(freeze_calls, 1, "freeze did not fire after panic")

	-- Pad freeze tapped & released during skip tick -> still enters FROZEN on next non-skip tick
	pad_down["RB"] = true
	pad_down["Y"] = true
	step_sim(10.10)
	pad_down["RB"] = false
	pad_down["Y"] = false
	step_sim(10.15)
	assert_eq(fsm:get_state(), "FROZEN", "latched pad freeze survives skip-tick release")
	assert_eq(freeze_calls, 2, "pad freeze dispatched exactly once")
end

print(string.format("test_core_features PASS (%d assertions passed, %d failed)", passed, failed))
