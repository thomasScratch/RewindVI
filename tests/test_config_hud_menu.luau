--!nonstrict
-- tests/test_config_hud_menu.luau — Offline unit tests for rewindvi_config, rewindvi_hud, and rewindvi_menu.
-- Covers v2 defaults, legacy migrations, pad validation, 0xC3..0xD2 reject, side-mod norm,
-- anti-lockout, INI bridge, Dev HUD L1-L6 + toast-when-hidden + 5s error rate-limit, and Menu interactions.
-- Run with: .\tools\bin\luau.exe tests\test_config_hud_menu.luau

local Keys = require("../src/lib/rewindvi_keys")
local Ini = require("../src/lib/rewindvi_ini")
local Config = require("../src/lib/rewindvi_config")
local Hud = require("../src/lib/rewindvi_hud")
local Menu = require("../src/lib/rewindvi_menu")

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

local function assert_arr_eq(got: any, exp: { string }, msg: string)
	assert_eq(type(got), "table", msg .. " is table")
	assert_eq(#got, #exp, msg .. " len")
	for i = 1, #exp do
		assert_eq(got[i], exp[i], string.format("%s[%d]", msg, i))
	end
end

local MOD_FNS = { Config.load, Hud.new, Menu.new }

local function with_mock_ui(fn: (ctx: any) -> ())
	local saved_envs = {}
	for i = 1, #MOD_FNS do
		local e = getfenv(MOD_FNS[i])
		saved_envs[i] = { env = e, vise = e.vise, req = e.require }
	end
	local orig_req = require
	local function shim_req(name: string): any
		if name == "rewindvi_ini" then
			return Ini
		elseif name == "rewindvi_keys" then
			return Keys
		end
		return orig_req(name)
	end
	local ctx = {
		storage = {},
		rects = {},
		outlines = {},
		texts = {},
		logs = {},
		hud_cb = nil :: any,
		now_ms = 1000.0,
		throw_draw_rect = false,
		omit_draw_rect = false,
		keys_down = {},
		keys_pressed = {},
		pad_on = false,
		pad_down = {},
		pad_pressed = {},
	}

	function ctx.clear_draw()
		table.clear(ctx.rects)
		table.clear(ctx.outlines)
		table.clear(ctx.texts)
	end

	function ctx.has_text(substr: string): boolean
		for i = 1, #ctx.texts do
			if string.find(ctx.texts[i].text, substr, 1, true) ~= nil then
				return true
			end
		end
		return false
	end

	function ctx.make_input()
		return {
			is_key_down = function(vk: number) return ctx.keys_down[vk] == true end,
			just_pressed = function(vk: number) return ctx.keys_pressed[vk] == true end,
			pad_connected = function() return ctx.pad_on end,
			pad_is_down = function(btn: string) return ctx.pad_down[btn] == true end,
			pad_just_pressed = function(btn: string) return ctx.pad_pressed[btn] == true end,
		}
	end

	local ui = {
		viewport_size = function() return 1280, 720 end,
		measure_text = function(s: string) return #s * 7 end,
		draw_rect_outline = function(x, y, w, h, r, g, b, a)
			table.insert(ctx.outlines, { x = x, y = y, w = w, h = h, r = r, g = g, b = b, a = a })
		end,
		draw_text = function(x, y, text, r, g, b, a)
			table.insert(ctx.texts, { x = x, y = y, text = tostring(text), r = r, g = g, b = b, a = a })
		end,
		on_hud = function(cb)
			ctx.hud_cb = cb
		end,
	}
	if not ctx.omit_draw_rect then
		ui.draw_rect = function(x, y, w, h, r, g, b, a)
			if ctx.throw_draw_rect then
				error("draw_rect boom")
			end
			table.insert(ctx.rects, { x = x, y = y, w = w, h = h, r = r, g = g, b = b, a = a })
		end
	end

	local mock_vise = {
		perf = { now_ms = function() return ctx.now_ms end },
		log = function(msg: string) table.insert(ctx.logs, tostring(msg)) end,
		storage = {
			get = function(k: string) return ctx.storage[k] end,
			set = function(k: string, v: any) ctx.storage[k] = v; return true end,
			remove = function(k: string) ctx.storage[k] = nil; return true end,
		},
		ui = ui,
		input = ctx.make_input(),
	}
	ctx.ui = ui

	for i = 1, #saved_envs do
		saved_envs[i].env.vise = mock_vise
	end
	local cfg_env = saved_envs[1].env
	local orig_cfg_req = saved_envs[1].req
	cfg_env.require = shim_req
	local ok, err = pcall(fn, ctx)
	for i = 1, #saved_envs do
		saved_envs[i].env.vise = saved_envs[i].vise
	end
	cfg_env.require = orig_cfg_req
	Config.set_ini_bridge(nil)
	if not ok then
		error(err, 0)
	end
end

local function find_row(menu: any, pred: (row: any) -> boolean): number
	for i = 1, #menu.rows do
		if pred(menu.rows[i]) then
			return i
		end
	end
	error("row not found", 2)
end

-- 1. Config v2 defaults, legacy migrations, pad validation, 0xC3..0xD2, side-mods, anti-lockout, INI bridge
with_mock_ui(function(ctx)
	local d = Config.reset_defaults()
	assert_eq(d.ui_mode, "vicemenu", "v2 ui_mode default vicemenu")
	assert_eq(d.dev_hud_visible, true, "v2 dev_hud_visible true")
	assert_eq(d.hud_visible, true, "v2 hud_visible synced")
	assert_eq(d.preserve_velocity, true, "v2 preserve_velocity true")
	assert_eq(d.bookmark_mode, "kinetic", "v2 bookmark_mode kinetic")
	assert_eq(d.bm_post_repair_vehicle, true, "v2 bm_post_repair_vehicle true")
	assert_eq(d.bm_post_heal_player, true, "v2 bm_post_heal_player true")
	assert_eq(d.bm_post_clear_wanted, false, "v2 bm_post_clear_wanted false")
	assert_eq(d.bm_post_refill_stamina, false, "v2 bm_post_refill_stamina false")
	assert_eq(d.bm_post_refill_focus, false, "v2 bm_post_refill_focus false")
	assert_eq(d.bm_post_extinguish_fire, false, "v2 bm_post_extinguish_fire false")
	assert_eq(d.bm_post_flip_upright, false, "v2 bm_post_flip_upright false")
	assert_eq(d.ts_backend, "splitclock", "v2 ts_backend default splitclock")
	assert_eq(d.ts_auto_fallback, true, "v2 ts_auto_fallback default true")
	assert_eq(d.ts_mask, 15, "v2 ts_mask default 15 (0x0F)")
	assert_eq(d.ts_freeze_fc, false, "v2 ts_freeze_fc default false")
	assert_eq(d.rewind_anim_mode, nil, "rewind_anim_mode removed from defaults")
	assert_eq(d.rewind_enabled, true, "v2 rewind_enabled default true")
	assert_near(d.rewind_horizon_s, 15.0, 1e-6, "v2 rewind_horizon_s default 15.0")
	assert_eq(d.world_max_entities, 48, "v2 world_max_entities default 48")
	assert_near(d.world_scan_radius, 120.0, 1e-6, "v2 world_scan_radius default 120.0")
	assert_eq(d.rewind_mode, nil, "rewind_mode removed from defaults")
	assert_eq(d.world_stream_enabled, nil, "world_stream_enabled removed from defaults")
	assert_eq(Config.sanitize({ world_stream_enabled = false, rewind_mode = "player" }).rewind_mode, nil, "legacy rewind_mode dropped on sanitize")
	assert_eq(Config.sanitize({ world_stream_enabled = false }).world_stream_enabled, nil, "legacy world_stream_enabled dropped on sanitize")
	assert_eq(Config.sanitize({ world_max_entities = 32 }).world_max_entities, 32, "world_max_entities accepts 32")
	assert_eq(Config.sanitize({ world_max_entities = 64 }).world_max_entities, 64, "world_max_entities accepts 64")
	assert_eq(Config.sanitize({ world_max_entities = 99 }).world_max_entities, 64, "world_max_entities clamps to 64")
	assert_near(Config.sanitize({ rewind_horizon_s = 1.0 }).rewind_horizon_s, 2.0, 1e-6, "rewind_horizon_s clamps min 2.0")
	assert_near(Config.sanitize({ rewind_horizon_s = 90.0 }).rewind_horizon_s, 60.0, 1e-6, "rewind_horizon_s clamps max 60.0")
	assert_eq(Config.sanitize({ rewind_anim_mode = "frozen" }).rewind_anim_mode, nil, "legacy rewind_anim_mode dropped on sanitize")
	assert_eq(Config.sanitize({ rewind_enabled = false }).rewind_enabled, false, "rewind_enabled accepts false")
	assert_eq(Config.sanitize({ rewind_enabled = "no" }).rewind_enabled, true, "non-boolean rewind_enabled falls back to true")
	assert_eq(d.slowmo_backend, "timescale", "v2 slowmo_backend timescale")
	assert_near(d.slowmo_speed, 0.30, 1e-6, "v2 slowmo_speed 0.30")
	assert_near(d.timescale_factor, 0.30, 1e-6, "v2 timescale_factor synced")
	assert_eq(d.key_menu, 0xDC, "v2 key_menu Backslash")
	assert_eq(d.key_freeze, 0x5A, "v2 key_freeze Z")
	assert_eq(d.key_slowmo, 0x12, "v2 key_slowmo Alt")
	assert_eq(d.key_speed_down, 0xBD, "v2 key_speed_down Minus")
	assert_eq(d.key_speed_up, 0xBB, "v2 key_speed_up Equals")
	assert_eq(d.key_vel_toggle, 0, "v2 key_vel_toggle unbound")
	assert_eq(d.key_dev_hud, 0, "v2 key_dev_hud unbound")
	assert_arr_eq(d.pad_menu, { "LB", "RS" }, "v2 pad_menu")
	assert_arr_eq(d.pad_freeze, { "RB", "Y" }, "v2 pad_freeze")
	assert_arr_eq(d.pad_slowmo, { "RB", "X" }, "v2 pad_slowmo")
	assert_arr_eq(d.pad_slowmo_down, { "DOWN" }, "v2 pad_slowmo_down")
	assert_arr_eq(d.pad_slowmo_up, { "UP" }, "v2 pad_slowmo_up")
	assert_arr_eq(d.pad_rewind, { "RB", "A" }, "v2 pad_rewind")
	assert_arr_eq(d.pad_bm_save, { "RB", "LS" }, "v2 pad_bm_save")
	assert_arr_eq(d.pad_bm_restore, { "RB", "RS" }, "v2 pad_bm_restore")
	assert_arr_eq(d.pad_vel_toggle, { "RB", "B" }, "v2 pad_vel_toggle")
	assert_arr_eq(d.pad_dev_hud, { "LB", "LS" }, "v2 pad_dev_hud")
	assert_arr_eq(d.pad_panic, { "RB", "LB", "BACK" }, "v2 pad_panic")

	-- Legacy migrations
	local mig = Config.sanitize({
		hud_visible = false,
		bookmark_mode = "static",
		timescale_factor = 0.456,
		pad_freeze = "RB+LEFT",
		pad_speed_down = "DOWN",
		pad_vel_toggle = "None",
	})
	assert_eq(mig.dev_hud_visible, false, "legacy hud_visible migrated")
	assert_eq(mig.hud_visible, false, "legacy hud_visible stays synced")
	assert_eq(mig.preserve_velocity, false, "legacy bookmark_mode=static migrated")
	assert_eq(mig.bookmark_mode, "static", "legacy bookmark_mode stays synced")
	assert_near(mig.slowmo_speed, 0.46, 1e-6, "legacy timescale_factor migrated & rounded")
	assert_near(mig.timescale_factor, 0.46, 1e-6, "legacy timescale_factor synced")
	assert_arr_eq(mig.pad_freeze, { "RB", "LEFT" }, "legacy string pad_freeze migrated")
	assert_arr_eq(mig.pad_speed_down, { "DOWN" }, "legacy string pad_speed_down migrated")
	assert_arr_eq(mig.pad_vel_toggle, {}, "legacy None pad migrated to empty array")

	-- Canonical overrides legacy when both supplied
	local canon = Config.sanitize({
		dev_hud_visible = true,
		hud_visible = false,
		preserve_velocity = true,
		bookmark_mode = "static",
		slowmo_speed = 0.22,
		timescale_factor = 0.99,
	})
	assert_eq(canon.dev_hud_visible, true, "canonical dev_hud_visible wins")
	assert_eq(canon.preserve_velocity, true, "canonical preserve_velocity wins")
	assert_near(canon.slowmo_speed, 0.22, 1e-6, "canonical slowmo_speed wins")

	-- Pad validation (without and with keys_mod)
	local p_no_km = Config.sanitize({
		pad_freeze = { "L1", "CROSS", "DPAD_UP", "Y" }, -- alias norm + dedup + cap 3
		pad_slowmo = { "BOGUS_BTN" },
		pad_bm_save = { "RB", "RB", "RB" },
	})
	assert_arr_eq(p_no_km.pad_freeze, { "LB", "A", "UP" }, "pad aliases normalized & capped to 3 (builtin)")
	assert_arr_eq(p_no_km.pad_slowmo, { "RB", "X" }, "invalid pad falls back (builtin)")
	assert_arr_eq(p_no_km.pad_bm_save, { "RB" }, "pad duplicates collapsed (builtin)")

	local p_km = Config.sanitize({
		pad_freeze = { "R1", "SQUARE" },
		pad_slowmo = { "NOPE" },
	}, Keys)
	assert_arr_eq(p_km.pad_freeze, { "RB", "X" }, "pad aliases normalized via Keys")
	assert_arr_eq(p_km.pad_slowmo, { "RB", "X" }, "invalid pad falls back via Keys")

	-- Side-mod normalization
	local sm = Config.sanitize({
		key_shift = 0xA0,
		key_freeze = 0xA1,
		key_slowmo = 0xA2,
		key_rewind = 0xA3,
		key_bm_save = 0xA4,
		key_bm_restore = 0xA5,
	}, Keys)
	assert_eq(sm.key_shift, 0x10, "LSHIFT -> SHIFT")
	assert_eq(sm.key_freeze, 0x10, "RSHIFT -> SHIFT")
	assert_eq(sm.key_slowmo, 0x11, "LCTRL -> CTRL")
	assert_eq(sm.key_rewind, 0x11, "RCTRL -> CTRL")
	assert_eq(sm.key_bm_save, 0x12, "LALT -> ALT")
	assert_eq(sm.key_bm_restore, 0x12, "RALT -> ALT")

	-- 0xC3..0xD2 pad VK leak + non-capturable VKs rejected uniformly
	for vk = 0xC3, 0xD2 do
		local c = Config.sanitize({ key_freeze = vk }, Keys)
		assert_eq(c.key_freeze, 0x5A, string.format("reject pad VK leak 0x%02X", vk))
	end
	for _, bad_vk in ipairs({ 0x01, 0x02, 0x06, 0x1B, 0x5B, 0x5C, 0x5D, 0xE5 }) do
		local c = Config.sanitize({ key_freeze = bad_vk }, Keys)
		assert_eq(c.key_freeze, 0x5A, string.format("reject non-capturable VK 0x%02X", bad_vk))
	end

	-- Anti-lockout safety
	local lock = Config.sanitize({
		key_menu = 0, pad_menu = {},
		key_panic = 0, pad_panic = {},
	})
	assert_eq(lock.key_menu, 0xDC, "anti-lockout restores key_menu")
	assert_eq(lock.key_panic, 0x2E, "anti-lockout restores key_panic")
	local one_side = Config.sanitize({ key_menu = 0, pad_menu = { "RB", "UP" } })
	assert_eq(one_side.key_menu, 0, "unbinding KB menu allowed while Pad menu bound")

	-- INI bridge + export_ini / apply_ini_text round-trip
	assert_eq(Config.get_storage_info(), "scripts\\.data\\RewindVI.json (INI codec)", "honest default storage label")
	local bridged_text: string? = nil
	local bridge_ok = true
	Config.set_ini_bridge({
		label = "scripts\\RewindVI.ini",
		save = function(ini_text: string, _clean: any)
			bridged_text = ini_text
			return bridge_ok
		end,
	})
	assert_eq(Config.get_storage_info(), "scripts\\RewindVI.ini", "bridge label active")
	local to_save = Config.reset_defaults()
	to_save.ts_backend = "hardstop"
	to_save.ts_auto_fallback = false
	to_save.ts_mask = 23
	to_save.ts_freeze_fc = true
	to_save.slowmo_speed = 0.45
	to_save.slowmo_backend = "focus"
	to_save.preserve_velocity = false
	to_save.rewind_enabled = false
	assert_eq(Config.save(to_save, Keys), true, "Config.save succeeds with bridge")
	assert_true(type(bridged_text) == "string" and #bridged_text > 0, "bridge received INI text")

	local exp_txt, exp_err = Config.export_ini(to_save, Keys)
	assert_eq(exp_err, nil, "export_ini err nil")
	assert_true(type(exp_txt) == "string" and #exp_txt > 0, "export_ini returns text")
	local parsed, warnings = Config.apply_ini_text(exp_txt :: string, nil, Keys)
	assert_true(parsed ~= nil, "apply_ini_text parsed")
	assert_eq(warnings == nil or #warnings == 0, true, "apply_ini_text clean warnings")
	assert_eq(parsed.ts_backend, "hardstop", "INI round-trip ts_backend")
	assert_eq(parsed.ts_auto_fallback, false, "INI round-trip ts_auto_fallback")
	assert_eq(parsed.ts_mask, 23, "INI round-trip ts_mask")
	assert_eq(parsed.ts_freeze_fc, true, "INI round-trip ts_freeze_fc")
	assert_near(parsed.slowmo_speed, 0.45, 1e-6, "INI round-trip slowmo_speed")
	assert_eq(parsed.slowmo_backend, "focus", "INI round-trip slowmo_backend")
	assert_eq(parsed.preserve_velocity, false, "INI round-trip preserve_velocity")
	assert_eq(parsed.rewind_enabled, false, "INI round-trip rewind_enabled=false")
	local bad_ts = Config.sanitize({ ts_backend = "bogus", ts_auto_fallback = "nope", ts_mask = 99, ts_freeze_fc = "nope" })
	assert_eq(bad_ts.ts_backend, "splitclock", "invalid ts_backend falls back to splitclock")
	assert_eq(bad_ts.ts_auto_fallback, true, "invalid ts_auto_fallback falls back to true")
	assert_eq(bad_ts.ts_mask, 31, "ts_mask > 31 clamps to 31")
	assert_eq(bad_ts.ts_freeze_fc, false, "invalid ts_freeze_fc falls back to false")
	assert_eq(Config.sanitize({ ts_backend = "game_pause" }).ts_backend, "splitclock", "removed game_pause falls back to splitclock")
	assert_eq(Config.sanitize({ ts_mask = 0 }).ts_mask, 1, "ts_mask < 1 clamps to 1")
	assert_eq(Config.sanitize({ ts_mask = "bad" }).ts_mask, 15, "non-numeric ts_mask falls back to 15")
	assert_eq(Config.sanitize({ ui_mode = "native" }).ui_mode, "native", "ui_mode native accepted")
	assert_eq(Config.sanitize({ ui_mode = "NATIVE" }).ui_mode, "native", "ui_mode case-insensitive")
	assert_eq(Config.sanitize({ ui_mode = "vice" }).ui_mode, "vicemenu", "ui_mode alias vice -> vicemenu")
	assert_eq(Config.sanitize({ ui_mode = "bogus" }).ui_mode, "vicemenu", "invalid ui_mode defaults to vicemenu")

	bridge_ok = false
	ctx.storage[Config.CONFIG_KEY] = { slowmo_speed = 0.25 }
	local save_ok, save_err = Config.save(to_save, Keys)
	assert_eq(save_ok, false, "Config.save returns false when bridge fails")
	assert_eq(save_err, "ini_bridge_failed", "Config.save returns error reason on bridge failure")
	assert_near(ctx.storage[Config.CONFIG_KEY].slowmo_speed, 0.25, 1e-6, "vise.storage NOT mutated when INI bridge fails")
	Config.set_ini_bridge(nil)
	assert_eq(Config.get_storage_info(), "scripts\\.data\\RewindVI.json (INI codec)", "clearing bridge restores default label")

	-- Unknown INI keys/sections round-trip cleanly through apply_ini_text -> export_ini without leaking into cfg
	local with_ext = "[General]\nui_mode = vicemenu\nuser_note = keepme\n[CustomTool]\nflag = yes\n"
	local ext_cfg, ext_w = Config.apply_ini_text(with_ext, nil, Keys)
	assert_eq(ext_cfg.user_note, nil, "unknown INI key does not pollute cfg")
	assert_true(type(ext_w) == "table" and #ext_w == 2, "unknown key + section warnings emitted")
	local re_txt, re_err = Config.export_ini(ext_cfg, Keys)
	assert_eq(re_err, nil, "export_ini with extras ok")
	assert_true(string.find(re_txt :: string, "user_note = keepme", 1, true) ~= nil, "unknown key preserved on export")
	assert_true(string.find(re_txt :: string, "[customtool]", 1, true) ~= nil, "unknown section preserved on export")
	assert_true(string.find(re_txt :: string, "flag = yes", 1, true) ~= nil, "unknown section value preserved on export")
	Config.clear_ini_extras()

	-- Legacy rewind keys are silently dropped (0 warnings, not re-serialized as extras)
	local legacy_ini = "[General]\nworld_stream_enabled = false\n[Rewind]\nmode = player\nanim_mode = frozen\nrewind_anim_mode = frozen\nhorizon_s = 22.5\nenabled = false\n"
	local leg_cfg, leg_w = Config.apply_ini_text(legacy_ini, nil, Keys)
	assert_true(leg_cfg ~= nil, "legacy INI parsed")
	assert_eq(#(leg_w :: { string }), 0, "legacy mode, anim_mode & world_stream_enabled emit 0 warnings")
	assert_near(leg_cfg.rewind_horizon_s, 22.5, 1e-6, "legacy INI still applies horizon_s")
	assert_eq(leg_cfg.rewind_enabled, false, "legacy INI applies enabled=false")
	assert_eq(leg_cfg.rewind_mode, nil, "legacy rewind_mode absent from cfg")
	assert_eq(leg_cfg.rewind_anim_mode, nil, "legacy rewind_anim_mode absent from cfg")
	assert_eq(leg_cfg.world_stream_enabled, nil, "legacy world_stream_enabled absent from cfg")
	local leg_out, leg_err = Config.export_ini(leg_cfg, Keys)
	assert_eq(leg_err, nil, "legacy export ok")
	assert_eq(string.find(leg_out :: string, "world_stream_enabled", 1, true), nil, "world_stream_enabled not re-emitted")
	assert_eq(string.find(leg_out :: string, "anim_mode", 1, true), nil, "legacy anim_mode not re-emitted")
	assert_eq(string.find(leg_out :: string, "[Rewind]\n", 1, true) ~= nil, true, "[Rewind] section emitted")
	assert_eq(string.find(leg_out :: string, "horizon_s = 22.5", 1, true) ~= nil, true, "horizon_s re-emitted")
	assert_eq(string.find(leg_out :: string, "enabled = false", 1, true) ~= nil, true, "enabled = false re-emitted")
	assert_eq(string.find(leg_out :: string, "mode = player", 1, true), nil, "legacy [Rewind].mode not re-emitted")
	Config.clear_ini_extras()

	-- apply_ini_text must not silently reset to defaults if apply_to_config returns nil
	local orig_apply = Ini.apply_to_config
	Ini.apply_to_config = function(_text, _base, _km)
		return nil, { "corrupt_return" }
	end
	local bad_cfg, bad_warn = Config.apply_ini_text("broken", to_save, Keys)
	Ini.apply_to_config = orig_apply
	assert_eq(bad_cfg, nil, "apply_ini_text returns nil when apply_to_config returns non-table")
	assert_true(type(bad_warn) == "table" and bad_warn[1] == "corrupt_return", "apply_ini_text propagates warning")
end)

-- 2. Dev HUD: header, L1-L6, toast-when-hidden, 5s error rate-limit, missing draw guard
with_mock_ui(function(ctx)
	local hud = Hud.new({ dev_hud_visible = true, auto_attach = true })
	assert_eq(hud.line_state, "Dev HUD | IDLE", "initial header is Dev HUD")
	hud:update({
		state = "SLOWMO",
		resume_frozen = true,
		resume_slowmo = true,
		slowmo_backend = "focus",
		slowmo_speed = 0.25,
		slowmo_status = "fallback",
		self_count = 10,
		self_sec = 1.5,
		world_count = 3,
		world_sec = 0.8,
		sparse_count = 2,
		bm_slot = 4,
		bm_saved = true,
		preserve_velocity = false,
		focus_meter = 0.92,
		focus_min = 0.88,
		focus_max = 1.00,
		focus_rearm = 2,
		tick_hz = 28.4,
		avg_ms = 1.25,
		mem_kb = 2400,
		segment_id = 7,
		probe_running = true,
		probe_stage = 2,
		probe_total = 4,
		probe_label = "Focus",
	}, 10.0)
	assert_eq(hud.line_state, "Dev HUD | SLOWMO [+F+S] 0.25x (fallback)", "L1 exact format")
	assert_eq(hud.line_buf, "S 10 (1.5s) | W 3 (0.8s) | B 2", "L2 exact format")
	assert_eq(hud.line_extra, "BM #4* | Vel: ZERO", "L3 exact format")
	assert_eq(hud.line_focus, "SM focus 0.25x | f=0.92[0.88..1.00] r:2", "L4 exact format")
	assert_eq(hud.line_dev, "hz=28.4 avg=1.25ms mem=2400KB seg=7", "L5 exact format")
	assert_eq(hud.line_probe, "Probe 2/4: Focus", "L6 exact format")

	ctx.clear_draw()
	hud:draw()
	assert_true(ctx.has_text("Dev HUD | SLOWMO"), "draws L1")
	assert_true(ctx.has_text("Probe 2/4: Focus"), "draws L6")

	-- L4 & L6 hidden in IDLE without probe; L2 shows buffer stats by default (never RW: IN DEV)
	hud:update({ state = "IDLE", preserve_velocity = true, bm_slot = 0, probe_running = false }, 11.0)
	assert_eq(hud.line_focus, nil, "L4 hidden in IDLE")
	assert_eq(hud.line_probe, nil, "L6 hidden when probe not running")
	assert_eq(hud.line_extra, "BM #0 | Vel: KEEP", "L3 KEEP")
	assert_eq(string.find(hud.line_buf, "IN DEV", 1, true), nil, "L2 never shows IN DEV when rewind enabled by default")
	hud:update({ state = "IDLE", rewind_enabled = false }, 11.01)
	assert_eq(hud.line_buf, "RW: OFF", "explicit rewind_enabled=false shows RW: OFF")

	-- FROZEN (SC) / FROZEN (HARD) + optional 0-tick / fb display
	hud:update({ state = "FROZEN", ts_backend = "splitclock" }, 11.05)
	assert_eq(hud.line_state, "Dev HUD | FROZEN (SC)", "FROZEN (SC) label")
	hud:update({ state = "FROZEN", ts_backend = "splitclock", ts_zero_tick = true }, 11.06)
	assert_eq(hud.line_state, "Dev HUD | FROZEN (SC) 0-tick", "FROZEN (SC) 0-tick label")
	hud:update({ state = "FROZEN", ts_backend = "hardstop", ts_fallback = true }, 11.07)
	assert_eq(hud.line_state, "Dev HUD | FROZEN (HARD) fb", "FROZEN (HARD) fb label")
	hud:update({ state = "FROZEN", ts_backend = "hardstop", resume_slowmo = true, ts_zero_tick = true, ts_fallback = true }, 11.08)
	assert_eq(hud.line_state, "Dev HUD | FROZEN (HARD) [+S] 0-tick fb", "FROZEN (HARD) [+S] 0-tick fb label")

	-- Toast-when-hidden
	ctx.now_ms = 12000.0
	hud:set_visible(false)
	hud:toast("Dev HUD OFF", 2.0)
	ctx.clear_draw()
	hud:draw()
	assert_eq(#ctx.rects, 1, "hidden toast draws 1 compact chip rect")
	assert_eq(#ctx.texts, 1, "hidden toast draws 1 text line")
	assert_true(ctx.has_text("Dev HUD OFF"), "hidden toast text exact")
	ctx.now_ms = 14500.0
	ctx.clear_draw()
	hud:draw()
	assert_eq(#ctx.rects, 0, "expired hidden toast draws nothing")
	assert_eq(#ctx.texts, 0, "expired hidden toast text empty")

	-- Defect #16: 5s draw error rate-limit
	hud:set_visible(true)
	ctx.throw_draw_rect = true
	table.clear(ctx.logs)
	local times = { 10000, 11000, 14900, 15000, 16000, 20100 }
	for _, ms in ipairs(times) do
		ctx.now_ms = ms
		ctx.hud_cb()
	end
	assert_eq(#ctx.logs, 3, "HUD draw errors rate-limited to once per 5.0s (10s, 15s, 20.1s)")
	ctx.throw_draw_rect = false

	-- Missing draw_rect guard
	ctx.ui.draw_rect = nil
	hud:draw() -- must not error
	assert_true(true, "missing draw_rect guard safe")
	hud:destroy()
end)

-- 3. Menu: open/close, skip headers, scroll markers, adjust rows, KB+Pad capture, conflicts, clear anti-lockout, double-Enter reset
with_mock_ui(function(ctx)
	local cfg = Config.reset_defaults()
	local saved_count = 0
	local menu = Menu.new({
		cfg = cfg,
		keys = Keys,
		config = Config,
		auto_attach = false,
		on_save = function(_c)
			saved_count += 1
			return true
		end,
	})
	local inp = ctx.make_input()

	local function step_tick(t: number)
		menu:tick(t, inp)
		table.clear(ctx.keys_pressed)
		table.clear(ctx.pad_pressed)
	end

	local function press_vk(vk: number, t: number)
		ctx.keys_pressed[vk] = true
		ctx.keys_down[vk] = true
		step_tick(t)
		ctx.keys_down[vk] = false
		step_tick(t + 0.02)
	end

	-- Open & skip initial frames
	menu:open()
	assert_eq(menu:is_open(), true, "menu opened")
	ctx.keys_pressed[0x1B] = true -- Esc during open_skip_frames must NOT close immediately
	step_tick(1.00)
	step_tick(1.02)
	assert_eq(menu:is_open(), true, "open_skip_frames ignores premature Esc")

	-- Row 1 is Dev HUD bool; Right toggles dev_hud_visible & hud_visible
	press_vk(0x27, 1.10) -- Right
	assert_eq(cfg.dev_hud_visible, false, "Right toggles dev_hud_visible off")
	assert_eq(cfg.hud_visible, false, "hud_visible synced off")
	assert_eq(menu.dirty, true, "adjust marks dirty")

	-- Row 2 Slow-Mo Speed adjusts & clamps
	press_vk(0x28, 1.20) -- Down
	press_vk(0x27, 1.25) -- Right (+0.05)
	assert_near(cfg.slowmo_speed, 0.35, 1e-6, "slowmo_speed +0.05 -> 0.35")
	assert_near(cfg.timescale_factor, 0.35, 1e-6, "timescale_factor synced 0.35")

	-- Row 5 Return Velocity toggles preserve_velocity & bookmark_mode
	menu.cursor = find_row(menu, function(r) return r.kind == "bool_vel" end)
	press_vk(0x27, 1.30)
	assert_eq(cfg.preserve_velocity, false, "preserve_velocity toggled false")
	assert_eq(cfg.bookmark_mode, "static", "bookmark_mode synced static")

	-- Rewind Enabled toggle row (rewind_anim_mode, rewind_mode, and world_stream_enabled removed; no [In Dev] on rewind labels)
	local rwe_idx = find_row(menu, function(r) return r.key == "rewind_enabled" end)
	assert_eq(menu.rows[rwe_idx].kind, "bool", "rewind_enabled uses bool toggle row")
	assert_eq(menu.rows[rwe_idx].label, "Rewind Enabled", "rewind_enabled exact label")
	menu.cursor = rwe_idx
	press_vk(0x27, 1.325)
	assert_eq(cfg.rewind_enabled, false, "Right toggles rewind_enabled -> false")
	press_vk(0x27, 1.33)
	assert_eq(cfg.rewind_enabled, true, "Right toggles rewind_enabled -> true")
	for i = 1, #menu.rows do
		assert_true(menu.rows[i].key ~= "rewind_anim_mode", "native menu has no rewind_anim_mode row")
		assert_true(menu.rows[i].key ~= "rewind_mode", "native menu has no rewind_mode row")
		assert_true(menu.rows[i].key ~= "world_stream_enabled", "native menu has no world_stream_enabled row")
		if type(menu.rows[i].label) == "string" and string.find(menu.rows[i].label, "Rewind", 1, true) ~= nil then
			assert_eq(string.find(menu.rows[i].label, "[In Dev]", 1, true), nil, "no [In Dev] tag on " .. menu.rows[i].label)
		end
	end

	-- Time Stop Backend enum and Auto Fallback bool rows (Run Stop Probe removed)
	local tsb_idx = find_row(menu, function(r) return r.key == "ts_backend" end)
	local tsaf_idx = find_row(menu, function(r) return r.key == "ts_auto_fallback" end)
	assert_eq(tsaf_idx, tsb_idx + 1, "Auto Fallback row sits right after Time Stop Backend")
	assert_eq(menu.rows[tsaf_idx + 1].key, "bookmark_slot", "Bookmark Slot sits right after Auto Fallback")
	for i = 1, #menu.rows do
		assert_true(menu.rows[i].id ~= "run_ts_probe" and menu.rows[i].label ~= "Run Stop Probe", "temporary Run Stop Probe action removed from native menu")
	end
	menu.cursor = tsb_idx
	press_vk(0x27, 1.34)
	assert_eq(cfg.ts_backend, "hardstop", "Right cycles ts_backend -> hardstop")
	press_vk(0x27, 1.36)
	assert_eq(cfg.ts_backend, "splitclock", "Right wraps ts_backend -> splitclock")
	menu.cursor = tsaf_idx
	press_vk(0x27, 1.37)
	assert_eq(cfg.ts_auto_fallback, false, "Right toggles ts_auto_fallback -> false")
	press_vk(0x27, 1.38)
	assert_eq(cfg.ts_auto_fallback, true, "Right toggles ts_auto_fallback -> true")

	-- Confirm NO ui_mode row exists in native menu (config-only switch!)
	for i = 1, #menu.rows do
		assert_true(menu.rows[i].key ~= "ui_mode", "native menu must NOT expose ui_mode toggle")
	end
	-- Confirm After Bookmark Restore header + all 7 post-action toggles exist
	local bm_post_hdr = find_row(menu, function(r) return r.kind == "header" and r.label == "--- After Bookmark Restore ---" end)
	assert_eq(menu.rows[bm_post_hdr + 1].key, "bm_post_repair_vehicle", "post row 1 repair vehicle")
	assert_eq(menu.rows[bm_post_hdr + 2].key, "bm_post_heal_player", "post row 2 heal player")
	assert_eq(menu.rows[bm_post_hdr + 3].key, "bm_post_clear_wanted", "post row 3 clear wanted")
	assert_eq(menu.rows[bm_post_hdr + 4].key, "bm_post_refill_stamina", "post row 4 refill stamina")
	assert_eq(menu.rows[bm_post_hdr + 5].key, "bm_post_refill_focus", "post row 5 refill focus")
	assert_eq(menu.rows[bm_post_hdr + 6].key, "bm_post_extinguish_fire", "post row 6 extinguish fire")
	assert_eq(menu.rows[bm_post_hdr + 7].key, "bm_post_flip_upright", "post row 7 flip upright")

	-- Move from row 10 down skips "--- Keybinds ---" header to KB Menu
	local kb_hdr = find_row(menu, function(r) return r.kind == "header" and r.label == "--- Keybinds ---" end)
	menu.cursor = kb_hdr - 1
	press_vk(0x28, 1.40) -- Down
	assert_eq(menu.cursor, kb_hdr + 1, "Down skips header")
	press_vk(0x26, 1.50) -- Up
	assert_eq(menu.cursor, kb_hdr - 1, "Up skips header")

	-- Scroll markers [^] / [v] / [^v]
	menu.cursor = 1
	menu.scroll_top = 1
	ctx.clear_draw()
	menu:draw()
	assert_true(ctx.has_text("[v]"), "scroll top shows [v]")
	menu.scroll_top = 10
	menu.cursor = 12
	ctx.clear_draw()
	menu:draw()
	assert_true(ctx.has_text("[^v]"), "middle scroll shows [^v]")
	menu.scroll_top = #menu.rows - 14 + 1
	menu.cursor = #menu.rows
	ctx.clear_draw()
	menu:draw()
	assert_true(ctx.has_text("[^]"), "bottom scroll shows [^]")

	-- KB capture: ignores 0xC3..0xD2, normalizes LSHIFT (0xA0 -> 0x10), detects conflict
	local kb_freeze_idx = find_row(menu, function(r) return r.kind == "kb" and r.action == "freeze" end)
	menu.cursor = kb_freeze_idx
	press_vk(0x0D, 2.00) -- Enter starts capture (and releases)
	assert_eq(menu:is_capturing(), true, "KB capture started")
	step_tick(2.05) -- skip_frames=1
	step_tick(2.08) -- release complete
	-- Pad VK leak 0xC3 must be ignored
	ctx.keys_pressed[0xC3] = true
	ctx.keys_down[0xC3] = true
	step_tick(2.10)
	ctx.keys_down[0xC3] = false
	assert_eq(menu:is_capturing(), true, "KB capture ignores 0xC3 pad VK leak")
	-- Bind to T (0x54) which collides with key_rewind
	ctx.keys_pressed[0x54] = true
	ctx.keys_down[0x54] = true
	step_tick(2.15)
	ctx.keys_down[0x54] = false
	assert_eq(menu:is_capturing(), false, "KB capture completed on T")
	assert_eq(cfg.key_freeze, 0x54, "bound key_freeze to T")
	assert_true(string.find(menu.status_msg, "Conflict", 1, true) ~= nil, "inline conflict warning set")
	assert_true(saved_count >= 1, "capture auto-saved")

	-- KB capture side-mod normalization (0xA0 -> 0x10)
	press_vk(0x0D, 2.30)
	step_tick(2.35)
	step_tick(2.38)
	ctx.keys_pressed[0xA0] = true
	ctx.keys_down[0xA0] = true
	step_tick(2.40)
	ctx.keys_down[0xA0] = false
	assert_eq(cfg.key_freeze, 0x10, "KB capture normalized LSHIFT 0xA0 -> 0x10")

	-- KB capture Esc cancel + timeout
	press_vk(0x0D, 2.50)
	press_vk(0x1B, 2.55)
	assert_eq(menu:is_capturing(), false, "Esc canceled KB capture")
	press_vk(0x0D, 2.60)
	step_tick(8.00)
	assert_eq(menu:is_capturing(), false, "capture timed out after 5s")
	assert_true(string.find(menu.status_msg, "timed out", 1, true) ~= nil, "timeout status msg")

	-- Pad capture (3 distinct buttons committed on release)
	ctx.pad_on = true
	local pad_freeze_idx = find_row(menu, function(r) return r.kind == "pad" and r.action == "freeze" end)
	menu.cursor = pad_freeze_idx
	press_vk(0x0D, 9.00)
	step_tick(9.05)
	step_tick(9.08)
	ctx.pad_down["LB"] = true
	step_tick(9.10)
	ctx.pad_down["RB"] = true
	step_tick(9.12)
	ctx.pad_down["Y"] = true
	step_tick(9.14)
	assert_eq(menu:is_capturing(), true, "pad capture holds until release")
	ctx.pad_down["LB"] = false
	ctx.pad_down["RB"] = false
	ctx.pad_down["Y"] = false
	step_tick(9.16)
	assert_eq(menu:is_capturing(), false, "pad capture committed on release")
	assert_arr_eq(cfg.pad_freeze, { "LB", "RB", "Y" }, "captured 3-button pad combo")

	-- Clear bind w/ anti-lockout
	press_vk(0x2E, 9.30) -- Del clears pad_freeze
	assert_arr_eq(cfg.pad_freeze, {}, "Del cleared pad_freeze")
	local kb_menu_idx = find_row(menu, function(r) return r.kind == "kb" and r.action == "menu" end)
	cfg.pad_menu = {}
	menu.cursor = kb_menu_idx
	press_vk(0x2E, 9.40) -- Refused because pad_menu is empty
	assert_eq(cfg.key_menu, 0xDC, "anti-lockout blocked clearing last menu bind")
	assert_true(string.find(menu.status_msg, "Need menu bind", 1, true) ~= nil, "anti-lockout message")

	-- Double-Enter Reset Defaults (and verifies __reset__ emits BEFORE save_now!)
	local reset_idx = find_row(menu, function(r) return r.kind == "action" and r.id == "reset" end)
	local call_order: { string } = {}
	local orig_on_change = menu.on_change
	local orig_on_save = menu.on_save
	menu.on_change = function(k, _v)
		if k == "__reset__" then
			call_order[#call_order + 1] = "emit_reset"
		end
	end
	menu.on_save = function(_c)
		saved_count += 1
		call_order[#call_order + 1] = "save"
		return true
	end
	menu.cursor = reset_idx
	press_vk(0x0D, 10.00) -- first Enter arms confirmation
	assert_eq(cfg.dev_hud_visible, false, "first Enter does NOT reset yet")
	assert_true(menu.reset_confirm_until_s > 10.0, "reset confirmation armed")
	-- Expire confirmation (> 3s)
	step_tick(13.50)
	assert_eq(menu.reset_confirm_until_s, -1.0, "reset confirmation expired after 3s")
	-- Press twice within 3s -> restores defaults
	press_vk(0x0D, 14.00)
	press_vk(0x0D, 14.50)
	assert_eq(cfg.dev_hud_visible, true, "double-Enter restored dev_hud_visible default")
	assert_near(cfg.slowmo_speed, 0.30, 1e-6, "double-Enter restored slowmo_speed default")
	assert_arr_eq(cfg.pad_menu, { "LB", "RS" }, "double-Enter restored pad_menu default")
	assert_eq(call_order[1], "emit_reset", "__reset__ emitted before save")
	assert_eq(call_order[2], "save", "save runs after __reset__")
	menu.on_change = orig_on_change
	menu.on_save = orig_on_save

	-- Empty table returned by on_reload must NOT wipe keybinds (sanitized to defaults)
	local orig_on_reload = menu.on_reload
	menu.on_reload = function() return true, {} end
	menu.cursor = find_row(menu, function(r) return r.kind == "action" and r.id == "reload" end)
	press_vk(0x0D, 14.60)
	assert_eq(cfg.key_freeze, 0x5A, "empty reload table sanitized, key_freeze not wiped")
	assert_eq(cfg.key_rewind, 0x54, "empty reload table sanitized, key_rewind not wiped")
	menu.on_reload = orig_on_reload

	-- Backward clock jump during capture times out safely instead of hanging forever
	menu.cursor = kb_freeze_idx
	press_vk(0x0D, 14.70)
	assert_eq(menu:is_capturing(), true, "capture started before clock rollback")
	step_tick(14.50)
	assert_eq(menu:is_capturing(), false, "capture aborted safely on backward clock jump")

	-- Esc closes menu, sets closed_by_cancel, & auto-saves dirty state
	local prev_saves = saved_count
	menu.cursor = 1
	press_vk(0x27, 15.00) -- make dirty
	press_vk(0x1B, 15.10) -- Esc
	assert_eq(menu:is_open(), false, "Esc closed menu")
	assert_eq(menu.closed_by_cancel, true, "Esc sets closed_by_cancel")
	assert_eq(saved_count, prev_saves + 1, "Esc auto-saved dirty config")

	-- Close-edge grace suppression: min 0.15s, held-release wait, 0.50s hard cap, clock rollback, clear/force_close/destroy
	menu:arm_close_grace(20.00)
	assert_eq(menu:should_block_controls(20.00, false), true, "grace blocks on exact close frame")
	assert_eq(menu:should_block_controls(20.10, false), true, "grace blocks within 0.15s min even after release")
	assert_eq(menu:should_block_controls(20.20, true), true, "grace stays active past min while close key still held")
	assert_eq(menu:should_block_controls(20.22, false), false, "grace ends once min elapsed and close key released")
	assert_eq(menu:should_block_controls(20.23, true), false, "grace stays cleared after ending")

	menu:arm_close_grace(30.00)
	assert_eq(menu:should_block_controls(30.49, true), true, "grace active right before 0.50s cap")
	assert_eq(menu:should_block_controls(30.50, true), false, "grace hard-caps at 0.50s even if key stuck")

	menu:arm_close_grace(40.00)
	assert_eq(menu:should_block_controls(39.99, true), false, "backward clock jump clears grace safely")

	menu:open()
	assert_eq(menu:should_block_controls(50.00, false), true, "open menu always blocks controls")
	assert_eq(menu.closed_by_cancel, false, "reopen clears closed_by_cancel")
	menu:arm_close_grace(50.00)
	menu.dirty = true
	local saves_before_force = saved_count
	menu:force_close()
	assert_eq(menu:is_open(), false, "force_close closes menu")
	assert_eq(saved_count, saves_before_force, "force_close skips disk save")
	assert_eq(menu:should_block_controls(50.05, true), false, "force_close clears grace immediately (panic/error safety)")

	menu:arm_close_grace(60.00)
	menu:destroy()
	assert_eq(menu:should_block_controls(60.05, true), false, "destroy clears grace immediately (unload safety)")

	-- OOM / format failure inside menu:draw() must NOT leave an orphan blank black rectangle and must invoke on_draw_error
	local draw_errs: { any } = {}
	local m_oom = Menu.new({
		cfg = cfg,
		keys = Keys,
		config = Config,
		auto_attach = true,
		on_draw_error = function(err)
			table.insert(draw_errs, err)
		end,
	})
	m_oom:open()
	m_oom._format_row_value = function()
		error("not enough memory")
	end
	ctx.clear_draw()
	ctx.hud_cb()
	assert_eq(#ctx.rects, 0, "draw error before box leaves 0 orphan rects")
	assert_eq(#ctx.outlines, 0, "draw error before box leaves 0 orphan outlines")
	assert_eq(#draw_errs, 1, "on_draw_error invoked on OOM during render")
	assert_eq(m_oom:is_open(), true, "menu stays open so phone/input lock remains active")
	m_oom:destroy()
end)

print(string.format("test_config_hud_menu PASS (%d assertions passed, %d failed)", passed, failed))
