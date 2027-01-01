--!nonstrict
-- tests/test_keys_ini.luau — Offline unit tests for rewindvi_keys and rewindvi_ini.
-- Run with: .\tools\bin\luau.exe tests\test_keys_ini.luau

local Keys = require("../src/lib/rewindvi_keys")
local Ini = require("../src/lib/rewindvi_ini")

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

local function assert_arr_eq(got: { any }, exp: { any }, msg: string)
	assert_eq(type(got), "table", msg .. " is table")
	assert_eq(#got, #exp, msg .. " len")
	for i = 1, #exp do
		assert_eq(got[i], exp[i], string.format("%s [%d]", msg, i))
	end
end

local function contains_str(list: { string }?, target: string): boolean
	if type(list) ~= "table" then
		return false
	end
	for i = 1, #list do
		if list[i] == target then
			return true
		end
	end
	return false
end

local function make_default_cfg(): any
	return {
		ui_mode = "vicemenu",
		dev_hud_visible = true,
		hud_visible = true,
		preserve_velocity = true,
		bookmark_mode = "kinetic",
		world_max_entities = 48,
		world_scan_radius = 120.0,
		ts_backend = "splitclock",
		ts_auto_fallback = true,
		ts_mask = 15,
		ts_freeze_fc = false,
		probe_enabled = false,
		probe_build_id = 1794606036,
		perf_log_interval_s = 10.0,
		slowmo_backend = "timescale",
		slowmo_speed = 0.30,
		timescale_factor = 0.30,
		slowmo_speed_step = 0.05,
		slowmo_keep_on_action = true,
		restore_meter_on_exit = true,
		rewind_speeds = { 0.5, 1.0, 2.0, 4.0 },
		rewind_speed_idx = 2,
		rewind_horizon_s = 15.0,
		rewind_enabled = true,
		bookmark_slot = 0,
		bookmark_in_veh_policy = "teleport_vehicle",
		bookmark_distant_m = 120.0,
		bookmark_timeout_s = 5.0,
		bm_post_repair_vehicle = true,
		bm_post_heal_player = true,
		bm_post_clear_wanted = false,
		bm_post_refill_stamina = false,
		bm_post_refill_focus = false,
		bm_post_extinguish_fire = false,
		bm_post_flip_upright = false,
		key_menu = 0xDC,
		key_freeze = 0x5A,
		key_slowmo = 0x12,
		key_slowmo_down = 0x25,
		key_slowmo_up = 0x27,
		key_rewind = 0x54,
		key_speed_down = 0xBD,
		key_speed_up = 0xBB,
		key_bm_save = 0x24,
		key_bm_restore = 0x23,
		key_vel_toggle = 0,
		key_dev_hud = 0,
		key_panic = 0x2E,
		key_shift = 0x10,
		pad_menu = { "LB", "RS" },
		pad_freeze = { "RB", "Y" },
		pad_slowmo = { "RB", "X" },
		pad_slowmo_down = { "DOWN" },
		pad_slowmo_up = { "UP" },
		pad_rewind = { "RB", "A" },
		pad_speed_down = { "DOWN" },
		pad_speed_up = { "UP" },
		pad_bm_save = { "RB", "LS" },
		pad_bm_restore = { "RB", "RS" },
		pad_vel_toggle = { "RB", "B" },
		pad_dev_hud = { "LB", "LS" },
		pad_panic = { "RB", "LB", "BACK" },
	}
end

local function test_vk_bidirectional_and_modifiers()
	-- A-Z
	for i = 0, 25 do
		local vk = 0x41 + i
		local ch = string.char(65 + i)
		assert_eq(Keys.vk_to_name(vk), ch, "vk_to_name " .. ch)
		assert_eq(Keys.name_to_vk(ch), vk, "name_to_vk " .. ch)
		assert_eq(Keys.name_to_vk(string.lower(ch)), vk, "name_to_vk lower " .. ch)
	end
	-- 0-9 (ensure "0" is digit 0x30, NOT unbound 0!)
	for i = 0, 9 do
		local vk = 0x30 + i
		local d = tostring(i)
		assert_eq(Keys.vk_to_name(vk), d, "vk_to_name digit " .. d)
		assert_eq(Keys.name_to_vk(d), vk, "name_to_vk digit " .. d)
	end
	-- F1-F24 (VICEMENU.md recommends F13-F24 as free keys)
	for i = 1, 24 do
		local vk = 0x6F + i
		local fn = "F" .. tostring(i)
		assert_eq(Keys.vk_to_name(vk), fn, "vk_to_name " .. fn)
		assert_eq(Keys.name_to_vk(fn), vk, "name_to_vk " .. fn)
		assert_eq(Keys.name_to_vk(string.lower(fn)), vk, "name_to_vk lower " .. fn)
	end
	-- Numpad0-9 + ops
	for i = 0, 9 do
		local vk = 0x60 + i
		assert_eq(Keys.vk_to_name(vk), "Numpad" .. i, "numpad " .. i)
		assert_eq(Keys.name_to_vk("Numpad" .. i), vk, "numpad parse " .. i)
	end
	local specials = {
		{ 0x21, "PageUp" }, { 0x22, "PageDown" }, { 0x24, "Home" }, { 0x23, "End" },
		{ 0x2D, "Insert" }, { 0x2E, "Delete" }, { 0x25, "Left" }, { 0x27, "Right" },
		{ 0x26, "Up" }, { 0x28, "Down" }, { 0xDB, "LBracket" }, { 0xDD, "RBracket" },
		{ 0xDC, "Backslash" }, { 0xBA, "Semicolon" }, { 0xDE, "Apostrophe" },
		{ 0xBC, "Comma" }, { 0xBE, "Period" }, { 0xBF, "Slash" }, { 0xBD, "Minus" },
		{ 0xBB, "Equals" }, { 0x09, "Tab" }, { 0x20, "Space" }, { 0x0D, "Enter" },
		{ 0x08, "Backspace" }, { 0x10, "Shift" }, { 0x11, "Ctrl" }, { 0x12, "Alt" },
		{ 0x6B, "NumpadAdd" }, { 0x6D, "NumpadSub" }, { 0x6A, "NumpadMul" }, { 0x6F, "NumpadDiv" },
		{ 0x13, "Pause" }, { 0xC0, "Grave" }, { 0x14, "CapsLock" }, { 0x1B, "Escape" },
		{ 0x91, "ScrollLock" }, { 0x2C, "PrintScreen" }, { 0x00, "None" },
	}
	for _, pair in ipairs(specials) do
		assert_eq(Keys.vk_to_name(pair[1]), pair[2], "special vk_to_name " .. pair[2])
		assert_eq(Keys.name_to_vk(pair[2]), pair[1], "special name_to_vk " .. pair[2])
	end
	assert_eq(Keys.name_to_vk("Tilde"), 0xC0, "Tilde alias -> Grave")
	assert_eq(Keys.name_to_vk("esc"), 0x1B, "esc alias")
	assert_eq(Keys.name_to_vk("none"), 0, "none lowercase -> 0")
	assert_eq(Keys.name_to_vk("0x00"), 0, "0x00 -> 0")
	assert_eq(Keys.name_to_vk("0x54"), 0x54, "0x54 -> T")
	assert_eq(Keys.name_to_vk("0xFF"), nil, "0xFF rejected")
	assert_eq(Keys.name_to_vk("BogusKey"), nil, "unknown key nil")
	assert_eq(Keys.name_to_vk(""), nil, "empty key nil")
	assert_eq(Keys.vk_to_name(0xE1), "0xE1", "unmapped valid VK falls back to hex")
	assert_eq(Keys.vk_to_name(999), "None", "out-of-range VK -> None")
	assert_eq(Keys.vk_to_name(0/0), "None", "NaN VK -> None")

	-- Side-specific modifier normalization
	assert_eq(Keys.normalize_vk(0xA0), 0x10, "LShift -> Shift")
	assert_eq(Keys.normalize_vk(0xA1), 0x10, "RShift -> Shift")
	assert_eq(Keys.vk_to_name(0xA1), "Shift", "RShift name -> Shift")
	assert_eq(Keys.name_to_vk("LShift"), 0x10, "LShift name -> 0x10")
	assert_eq(Keys.normalize_vk(0xA2), 0x11, "LCtrl -> Ctrl")
	assert_eq(Keys.normalize_vk(0xA3), 0x11, "RCtrl -> Ctrl")
	assert_eq(Keys.name_to_vk("0xA3"), 0x11, "0xA3 hex -> 0x11")
	assert_eq(Keys.normalize_vk(0xA4), 0x12, "LAlt -> Alt")
	assert_eq(Keys.normalize_vk(0xA5), 0x12, "RAlt -> Alt")
	assert_eq(Keys.vk_to_name(0xA4), "Alt", "LAlt name -> Alt")

	-- ViceMenu VH_ITEM_CHOICE key table consistency (0-based indices, no duplicate VKs, all safe/capturable except 0)
	assert_eq(Keys.choice_index_to_vk(0), 0, "choice 0 is None")
	assert_eq(Keys.vk_to_choice_index(0), 0, "None maps to choice 0")
	local seen_vks: { [number]: boolean } = {}
	for i = 1, #Keys.VICEMENU_KEY_CHOICES do
		local entry = Keys.VICEMENU_KEY_CHOICES[i]
		assert_eq(seen_vks[entry.vk], nil, "no duplicate VK in VICEMENU_KEY_CHOICES: " .. entry.name)
		seen_vks[entry.vk] = true
		assert_eq(Keys.vk_to_choice_index(entry.vk), i - 1, "vk_to_choice_index roundtrip " .. entry.name)
		assert_eq(Keys.choice_index_to_vk(i - 1), entry.vk, "choice_index_to_vk roundtrip " .. entry.name)
		assert_eq(Keys.vk_to_name(entry.vk), entry.name, "canonical name match " .. entry.name)
		if entry.vk ~= 0 then
			assert_eq(Keys.is_capturable_vk(entry.vk), true, "choice key capturable " .. entry.name)
		end
	end
	assert_eq(Keys.vk_to_choice_index(0x2D), nil, "Insert excluded from ViceMenu choice list")
	assert_eq(Keys.vk_to_choice_index(0xC0), nil, "Grave excluded from ViceMenu choice list")
	assert_eq(Keys.vk_to_choice_index(0xE1), nil, "exotic VK returns nil so sync never overwrites it")
	assert_eq(Keys.choice_index_to_vk(-1), nil, "negative choice idx -> nil")
	assert_eq(Keys.choice_index_to_vk(999), nil, "out-of-range choice idx -> nil")
	assert_eq(Keys.vk_to_choice_index(0x7C), Keys.vk_to_choice_index(Keys.name_to_vk("F13")), "F13 present in ViceMenu choice list")
end

local function test_capturable_vk_filter()
	-- Blocked: 0, mouse 0x01..0x06, Esc 0x1B, Win 0x5B..0x5C, Apps 0x5D, IME 0xE5, gamepad 0xC3..0xD2
	assert_eq(Keys.is_capturable_vk(0), false, "0 blocked")
	assert_eq(Keys.is_capturable_vk(-1), false, "-1 blocked")
	assert_eq(Keys.is_capturable_vk(255), false, "255 blocked")
	assert_eq(Keys.is_capturable_vk(0/0), false, "NaN blocked")
	for vk = 0x01, 0x06 do
		assert_eq(Keys.is_capturable_vk(vk), false, string.format("mouse 0x%02X blocked", vk))
	end
	assert_eq(Keys.is_capturable_vk(0x1B), false, "Esc blocked")
	assert_eq(Keys.is_capturable_vk(0x5B), false, "LWin blocked")
	assert_eq(Keys.is_capturable_vk(0x5C), false, "RWin blocked")
	assert_eq(Keys.is_capturable_vk(0x5D), false, "Apps blocked")
	assert_eq(Keys.is_capturable_vk(0xE5), false, "IME 0xE5 blocked")
	for vk = 0xC3, 0xD2 do
		assert_eq(Keys.is_capturable_vk(vk), false, string.format("gamepad VK 0x%02X blocked", vk))
	end

	-- Neighbors around blocked ranges and normal keys MUST remain capturable
	local ok_vks = { 0x08, 0x09, 0x0D, 0x10, 0x11, 0x12, 0xA0, 0xA5, 0x20, 0x21, 0x2E, 0x54, 0x5A, 0x5E, 0x70, 0x7B, 0xC0, 0xC2, 0xD3, 0xDB, 0xDC, 0xDD, 0xE4, 0xE6 }
	for _, vk in ipairs(ok_vks) do
		assert_eq(Keys.is_capturable_vk(vk), true, string.format("VK 0x%02X capturable", vk))
	end
end

local function test_pad_buttons_combos_and_modifiers()
	-- All 16 canonical buttons
	assert_eq(#Keys.PAD_BUTTONS, 16, "16 canonical pad buttons")
	for _, btn in ipairs(Keys.PAD_BUTTONS) do
		assert_eq(Keys.normalize_pad_button(btn), btn, "canon pad " .. btn)
		assert_eq(Keys.normalize_pad_button(string.lower(btn)), btn, "lower pad " .. btn)
	end

	-- PS / Xbox aliases
	local alias_cases = {
		CROSS = "A", CIRCLE = "B", SQUARE = "X", TRIANGLE = "Y",
		L1 = "LB", R1 = "RB", L2 = "LT", R2 = "RT", L3 = "LS", R3 = "RS",
		SELECT = "BACK", SHARE = "BACK", OPTIONS = "START", MENU = "START",
		DPAD_UP = "UP", DPAD_DOWN = "DOWN", DPAD_LEFT = "LEFT", DPAD_RIGHT = "RIGHT",
	}
	for alias, canon in pairs(alias_cases) do
		assert_eq(Keys.normalize_pad_button(alias), canon, "alias " .. alias)
		assert_eq(Keys.normalize_pad_button(" " .. string.lower(alias) .. " "), canon, "trimmed lower alias " .. alias)
	end
	assert_eq(Keys.normalize_pad_button("UNKNOWN"), nil, "unknown pad button nil")

	-- parse_pad_combo & format_pad_combo
	local c1, e1 = Keys.parse_pad_combo("R1 + L1 + Select")
	assert_eq(e1, nil, "valid 3-btn alias combo no err")
	assert_arr_eq(c1, { "RB", "LB", "BACK" }, "3-btn alias parsed")
	assert_eq(Keys.format_pad_combo(c1), "RB+LB+BACK", "format 3-btn")
	assert_eq(Keys.pad_combo_match_len(c1), 3, "match len 3")

	local c2, e2 = Keys.parse_pad_combo("cross+l2+dpad_left")
	assert_eq(e2, nil, "ps combo no err")
	assert_arr_eq(c2, { "A", "LT", "LEFT" }, "ps combo parsed")

	local c_dedup, e_dedup = Keys.parse_pad_combo("RB+R1+UP+dpad_up")
	assert_eq(e_dedup, nil, "dedup to 2 buttons no err")
	assert_arr_eq(c_dedup, { "RB", "UP" }, "deduped RB+UP")

	local c_trunc, e_trunc = Keys.parse_pad_combo("RB+LB+LT+RT")
	assert_true(e_trunc ~= nil, "truncation returns warning")
	assert_arr_eq(c_trunc, { "RB", "LB", "LT" }, "truncated to max 3")

	local c_none, e_none = Keys.parse_pad_combo("None")
	assert_eq(e_none, nil, "None no err")
	assert_arr_eq(c_none, {}, "None -> {}")
	assert_eq(Keys.format_pad_combo({}), "None", "{} -> None")
	assert_eq(Keys.pad_combo_match_len({}), 0, "empty match len 0")

	local c_blank, e_blank = Keys.parse_pad_combo("   ")
	assert_eq(e_blank, nil, "blank -> {} no err")
	assert_arr_eq(c_blank, {}, "blank -> {}")

	local c_bad, e_bad = Keys.parse_pad_combo("RB+BOGUS")
	assert_true(e_bad ~= nil, "invalid token err")
	assert_arr_eq(c_bad, {}, "invalid token returns {} safely (no partial RB bind)")

	local c_mal, e_mal = Keys.parse_pad_combo("RB++LEFT")
	assert_true(e_mal ~= nil, "malformed empty token err")
	assert_arr_eq(c_mal, {}, "malformed returns {}")

	-- Modifier helper & combo down
	for _, mod in ipairs({ "LB", "RB", "LT", "RT" }) do
		assert_eq(Keys.has_any_pad_modifier(function(b) return b == mod end), true, mod .. " detected as modifier")
	end
	assert_eq(Keys.has_any_pad_modifier(function(b) return b == "A" or b == "LEFT" end), false, "non-modifiers false")
	assert_eq(Keys.has_any_pad_modifier(nil), false, "nil fn safe false")

	assert_eq(Keys.is_pad_combo_down({ "RB", "LEFT" }, function(b) return b == "RB" or b == "LEFT" end), true, "combo down true")
	assert_eq(Keys.is_pad_combo_down({ "RB", "LEFT" }, function(b) return b == "RB" end), false, "partial combo down false")
	assert_eq(Keys.is_pad_combo_down({}, function() return true end), false, "empty combo down false")
end

local function test_conflicts_and_overlaps()
	local cfg = make_default_cfg()

	-- Default config must have zero key conflicts, zero pad conflicts, zero pad overlaps
	local kc0 = Keys.find_key_conflicts(cfg)
	assert_eq(next(kc0), nil, "default keybinds have 0 conflicts")
	local pc0 = Keys.find_pad_conflicts(cfg)
	assert_eq(next(pc0), nil, "default pad binds have 0 conflicts")
	local po0 = Keys.find_pad_overlaps(cfg)
	assert_eq(next(po0), nil, "default pad binds have 0 non-modifier overlaps")

	-- Superset proof: holding pad_rewind (RB+A) + UP or DOWN must NOT contain any GLOBAL/GAMEPLAY bind
	for _, spd_btn in ipairs({ "UP", "DOWN" }) do
		local held: { [string]: boolean } = { [spd_btn] = true }
		for _, b in ipairs(cfg.pad_rewind) do
			held[b] = true
		end
		for _, meta in ipairs(Keys.PAD_ACTIONS) do
			if meta.action ~= "rewind" and (meta.scope == "GLOBAL" or meta.scope == "GAMEPLAY") then
				local combo = cfg[meta.cfg_key]
				local all_in = (#combo > 0)
				for _, b in ipairs(combo) do
					if not held[b] then
						all_in = false
						break
					end
				end
				assert_eq(all_in, false, string.format("pad_rewind+%s must not contain %s", spd_btn, meta.action))
			end
		end
	end

	-- Key conflict including side-specific modifier normalization
	cfg.key_vel_toggle = 0xA0 -- LShift collides with shift=0x10
	cfg.key_dev_hud = 0x5A -- Z collides with freeze=0x5A
	local kc1 = Keys.find_key_conflicts(cfg)
	assert_true(contains_str(kc1.vel_toggle, "shift"), "LShift conflicts with shift")
	assert_true(contains_str(kc1.shift, "vel_toggle"), "symmetric shift conflict")
	assert_true(contains_str(kc1.dev_hud, "freeze"), "Z conflicts with freeze")
	assert_true(contains_str(kc1.freeze, "dev_hud"), "symmetric freeze conflict")

	-- Disjoint contextual collision excluded by default, included when requested
	cfg.key_slowmo_down = 0xBD -- matches key_speed_down (REWINDING)
	assert_eq(contains_str(Keys.find_key_conflicts(cfg, false).slowmo_down, "rewind_down"), false, "contextual key excluded by default")
	assert_eq(contains_str(Keys.find_key_conflicts(cfg, true).slowmo_down, "rewind_down"), true, "contextual key included when requested")

	-- Order-independent pad conflict
	cfg.pad_vel_toggle = { "Y", "RB" } -- equals freeze={"RB", "Y"}
	local pc1 = Keys.find_pad_conflicts(cfg)
	assert_true(contains_str(pc1.vel_toggle, "freeze"), "order-independent pad conflict")
	assert_true(contains_str(pc1.freeze, "vel_toggle"), "symmetric pad conflict")

	-- Contextual pad collision excluded by default, included when requested
	cfg.pad_slowmo_down = { "DOWN" } -- matches pad_speed_down (REWINDING)
	assert_eq(contains_str(Keys.find_pad_conflicts(cfg, false).slowmo_down, "rewind_down"), false, "contextual pad excluded by default")
	assert_eq(contains_str(Keys.find_pad_conflicts(cfg, true).slowmo_down, "rewind_down"), true, "contextual pad included when requested")

	-- Strict subset chord overlap (RB+Y vs RB+Y+BACK)
	cfg.pad_vel_toggle = { "RB", "Y", "BACK" }
	local po1 = Keys.find_pad_overlaps(cfg)
	assert_true(contains_str(po1.freeze, "vel_toggle"), "RB+Y overlaps RB+Y+BACK")
	assert_true(contains_str(po1.vel_toggle, "freeze"), "symmetric overlap")
end

local function test_ini_parse_edge_cases()
	-- UTF-8 BOM, CRLF, comments, casing, unknown keys, inline comments, quoted value
	local raw = "\239\187\191; header comment\r\n"
		.. "# hash comment\r\n"
		.. "\r\n"
		.. "  [GENERAL] ; section comment\r\n"
		.. "  Dev_Hud_Visible = TRUE ; inline note\r\n"
		.. "Unknown_Key = keeps#hash\r\n"
		.. "Quoted = \"hello ; # world\" ; trailing\r\n"
		.. "[CustomSec]\r\n"
		.. "foo = bar\r\n"
		.. "[general]\r\n" -- duplicate section merges without wiping earlier keys
		.. "preserve_velocity = false\r\n"
	local p = Ini.parse(raw)
	assert_eq(#p.errors, 0, "valid messy INI has 0 errors")
	assert_eq(p.sections.general.dev_hud_visible, "TRUE", "BOM + CRLF + comment + case")
	assert_eq(p.sections.general.unknown_key, "keeps#hash", "unknown preserved & unspaced # kept")
	assert_eq(p.sections.general.quoted, "hello ; # world", "quoted preserves ; #")
	assert_eq(p.sections.general.preserve_velocity, "false", "duplicate section merged")
	assert_eq(p.sections.customsec.foo, "bar", "unknown section preserved")

	-- Malformed lines never throw
	local bad = "orphan = 1\n[Unclosed\n[]\nno_equals_here\n = emptykey\n[Keybinds]\nmenu = \"unterminated\n"
	local bp = Ini.parse(bad)
	assert_true(#bp.errors >= 5, "malformed INI records multiple errors without throwing")
	assert_eq(bp.sections[""].orphan, "1", "orphan key preserved under empty section")

	-- Non-string input never throws
	local np = Ini.parse(12345)
	assert_true(#np.errors == 1, "non-string input reports error")
end

local function test_ini_schema_and_roundtrip()
	local cfg = make_default_cfg()
	local text = Ini.serialize(cfg, Keys)
	assert_eq(Ini.to_ini(cfg, Keys), text, "to_ini aliases serialize")

	-- Must start with schema comment and have NO UTF-8 BOM and NO \r
	assert_true(string.sub(text, 1, 3) ~= "\239\187\191", "serialized INI has no BOM")
	assert_eq(string.find(text, "\r", 1, true), nil, "serialized INI uses LF")

	-- Exact expected section order from #5 (+ [TimeStop] between [General] and [SlowMo])
	local s_gen = string.find(text, "[General]", 1, true)
	local s_ts = string.find(text, "[TimeStop]", 1, true)
	local s_sm = string.find(text, "[SlowMo]", 1, true)
	local s_rw = string.find(text, "[Rewind]", 1, true)
	local s_bm = string.find(text, "[Bookmark]", 1, true)
	local s_kb = string.find(text, "[Keybinds]", 1, true)
	local s_gp = string.find(text, "[Gamepad]", 1, true)
	assert_true(s_gen and s_ts and s_sm and s_rw and s_bm and s_kb and s_gp, "all 7 sections present")
	assert_true(s_gen < s_ts and s_ts < s_sm and s_sm < s_rw and s_rw < s_bm and s_bm < s_kb and s_kb < s_gp, "deterministic section order")

	-- Verify exact default lines match #5 schema
	assert_true(string.find(text, "ui_mode = vicemenu", 1, true) ~= nil, "ui_mode = vicemenu line")
	assert_true(string.find(text, "dev_hud_visible = true", 1, true) ~= nil, "dev_hud_visible line")
	assert_true(string.find(text, "post_repair_vehicle = true", 1, true) ~= nil, "post_repair_vehicle line")
	assert_true(string.find(text, "post_heal_player = true", 1, true) ~= nil, "post_heal_player line")
	assert_true(string.find(text, "post_clear_wanted = false", 1, true) ~= nil, "post_clear_wanted line")
	assert_true(string.find(text, "post_refill_stamina = false", 1, true) ~= nil, "post_refill_stamina line")
	assert_true(string.find(text, "post_refill_focus = false", 1, true) ~= nil, "post_refill_focus line")
	assert_true(string.find(text, "post_extinguish_fire = false", 1, true) ~= nil, "post_extinguish_fire line")
	assert_true(string.find(text, "post_flip_upright = false", 1, true) ~= nil, "post_flip_upright line")
	assert_true(string.find(text, "preserve_velocity = true", 1, true) ~= nil, "preserve_velocity line")
	assert_true(string.find(text, "[TimeStop]\nbackend = splitclock\nauto_fallback = true\nmask = 15\nfreeze_fc = false\n\n[SlowMo]", 1, true) ~= nil, "timestop default splitclock lines")
	assert_true(string.find(text, "backend = timescale", 1, true) ~= nil, "backend line")
	assert_true(string.find(text, "speed = 0.30", 1, true) ~= nil, "speed = 0.30 line")
	assert_true(string.find(text, "speeds = 0.5, 1.0, 2.0, 4.0", 1, true) ~= nil, "speeds line")
	assert_true(string.find(text, "horizon_s = 15.0", 1, true) ~= nil, "horizon_s line")
	assert_true(string.find(text, "enabled = true", 1, true) ~= nil, "[Rewind] enabled = true line")
	assert_eq(string.find(text, "anim_mode", 1, true), nil, "anim_mode not serialized")
	assert_eq(string.find(text, "world_stream_enabled", 1, true), nil, "world_stream_enabled not serialized")
	assert_eq(string.find(text, "mode = world", 1, true), nil, "[Rewind].mode not serialized")
	assert_true(string.find(text, "menu = Backslash", 1, true) ~= nil, "key menu line")
	assert_true(string.find(text, "vel_toggle = None", 1, true) ~= nil, "key vel_toggle = None line")
	assert_true(string.find(text, "panic = RB+LB+BACK", 1, true) ~= nil, "pad panic line")

	-- Full round-trip with customized values (start from totally different base_cfg)
	local custom = {
		ui_mode = "native",
		dev_hud_visible = false,
		preserve_velocity = false,
		world_max_entities = 64,
		world_scan_radius = 123.5,
		ts_backend = "hardstop",
		ts_auto_fallback = false,
		ts_mask = 31,
		ts_freeze_fc = true,
		probe_enabled = false,
		probe_build_id = 42,
		perf_log_interval_s = 25.0,
		slowmo_backend = "focus",
		slowmo_speed = 0.45,
		slowmo_speed_step = 0.10,
		slowmo_keep_on_action = false,
		restore_meter_on_exit = false,
		rewind_speeds = { 0.25, 0.75, 1.5, 3.0, 6.0 },
		rewind_speed_idx = 5,
		rewind_horizon_s = 30.5,
		rewind_enabled = false,
		bookmark_slot = 7,
		bookmark_in_veh_policy = "exit_vehicle",
		bookmark_distant_m = 250.25,
		bookmark_timeout_s = 12.0,
		bm_post_repair_vehicle = false,
		bm_post_heal_player = false,
		bm_post_clear_wanted = true,
		bm_post_refill_stamina = true,
		bm_post_refill_focus = true,
		bm_post_extinguish_fire = true,
		bm_post_flip_upright = true,
		key_menu = 0x70, -- F1
		key_freeze = 0x5A, -- Z
		key_slowmo = 0x39, -- 9
		key_slowmo_down = 0x30, -- 0
		key_slowmo_up = 0x6B, -- NumpadAdd
		key_rewind = 0x52, -- R
		key_speed_down = 0xBD, -- Minus
		key_speed_up = 0xBB, -- Equals
		key_bm_save = 0xC0, -- Grave
		key_bm_restore = 0x00, -- None
		key_vel_toggle = 0x56, -- V
		key_dev_hud = 0x48, -- H
		key_panic = 0x13, -- Pause
		key_shift = 0x11, -- Ctrl
		pad_menu = { "START", "BACK" },
		pad_freeze = { "RB", "X" },
		pad_slowmo = {},
		pad_slowmo_down = { "LS" },
		pad_slowmo_up = { "RS" },
		pad_rewind = { "LT", "Y" },
		pad_speed_down = { "LB", "LEFT" },
		pad_speed_up = { "LB", "RIGHT" },
		pad_bm_save = { "RT", "UP" },
		pad_bm_restore = { "RT", "DOWN" },
		pad_vel_toggle = { "A", "B", "X" },
		pad_dev_hud = { "Y" },
		pad_panic = { "LB", "RB", "LS" },
	}
	local custom_ini = Ini.serialize(custom, Keys)
	local roundtrip, warnings = Ini.apply_to_config(custom_ini, make_default_cfg(), Keys)
	assert_eq(#warnings, 0, "custom round-trip has 0 warnings")
	assert_eq(roundtrip.ui_mode, "native", "rt ui_mode")
	assert_eq(roundtrip.dev_hud_visible, false, "rt dev_hud_visible")
	assert_eq(roundtrip.hud_visible, false, "rt hud_visible synced")
	assert_eq(roundtrip.preserve_velocity, false, "rt preserve_velocity")
	assert_eq(roundtrip.bookmark_mode, "static", "rt bookmark_mode synced")
	assert_eq(roundtrip.world_max_entities, 64, "rt world_max_entities")
	assert_near(roundtrip.world_scan_radius, 123.5, 1e-6, "rt world_scan_radius")
	assert_eq(roundtrip.ts_backend, "hardstop", "rt ts_backend")
	assert_eq(roundtrip.ts_auto_fallback, false, "rt ts_auto_fallback")
	assert_eq(roundtrip.ts_mask, 31, "rt ts_mask")
	assert_eq(roundtrip.ts_freeze_fc, true, "rt ts_freeze_fc")
	assert_eq(roundtrip.probe_enabled, false, "rt probe_enabled")
	assert_eq(roundtrip.probe_build_id, 42, "rt probe_build_id")
	assert_near(roundtrip.perf_log_interval_s, 25.0, 1e-6, "rt perf_log_interval_s")
	assert_eq(roundtrip.slowmo_backend, "focus", "rt slowmo_backend")
	assert_near(roundtrip.slowmo_speed, 0.45, 1e-6, "rt slowmo_speed")
	assert_near(roundtrip.timescale_factor, 0.45, 1e-6, "rt timescale_factor synced")
	assert_near(roundtrip.slowmo_speed_step, 0.10, 1e-6, "rt slowmo_speed_step")
	assert_eq(roundtrip.slowmo_keep_on_action, false, "rt slowmo_keep_on_action")
	assert_eq(roundtrip.restore_meter_on_exit, false, "rt restore_meter_on_exit")
	assert_arr_eq(roundtrip.rewind_speeds, { 0.25, 0.75, 1.5, 3.0, 6.0 }, "rt rewind_speeds")
	assert_eq(roundtrip.rewind_speed_idx, 5, "rt rewind_speed_idx")
	assert_near(roundtrip.rewind_horizon_s, 30.5, 1e-6, "rt rewind_horizon_s")
	assert_eq(roundtrip.rewind_enabled, false, "rt rewind_enabled")
	assert_eq(roundtrip.bookmark_slot, 7, "rt bookmark_slot")
	assert_eq(roundtrip.bookmark_in_veh_policy, "exit_vehicle", "rt bookmark_in_veh_policy")
	assert_near(roundtrip.bookmark_distant_m, 250.25, 1e-6, "rt bookmark_distant_m")
	assert_near(roundtrip.bookmark_timeout_s, 12.0, 1e-6, "rt bookmark_timeout_s")
	assert_eq(roundtrip.bm_post_repair_vehicle, false, "rt bm_post_repair_vehicle")
	assert_eq(roundtrip.bm_post_heal_player, false, "rt bm_post_heal_player")
	assert_eq(roundtrip.bm_post_clear_wanted, true, "rt bm_post_clear_wanted")
	assert_eq(roundtrip.bm_post_refill_stamina, true, "rt bm_post_refill_stamina")
	assert_eq(roundtrip.bm_post_refill_focus, true, "rt bm_post_refill_focus")
	assert_eq(roundtrip.bm_post_extinguish_fire, true, "rt bm_post_extinguish_fire")
	assert_eq(roundtrip.bm_post_flip_upright, true, "rt bm_post_flip_upright")
	assert_eq(roundtrip.key_menu, 0x70, "rt key_menu")
	assert_eq(roundtrip.key_slowmo_down, 0x30, "rt key_slowmo_down = digit 0")
	assert_eq(roundtrip.key_bm_save, 0xC0, "rt key_bm_save = Grave")
	assert_eq(roundtrip.key_bm_restore, 0, "rt key_bm_restore = None")
	assert_eq(roundtrip.key_shift, 0x11, "rt key_shift = Ctrl")
	assert_arr_eq(roundtrip.pad_slowmo, {}, "rt pad_slowmo = None -> {}")
	assert_arr_eq(roundtrip.pad_vel_toggle, { "A", "B", "X" }, "rt pad_vel_toggle")
	assert_arr_eq(roundtrip.pad_panic, { "LB", "RB", "LS" }, "rt pad_panic")
	assert_eq(Ini.serialize(roundtrip, Keys), custom_ini, "idempotent double-serialize")

	-- Serialize works without keys_mod too
	local no_mod = Ini.serialize(cfg, nil)
	assert_true(string.find(no_mod, "freeze = 0x5A", 1, true) ~= nil, "fallback hex key without keys_mod")
	assert_true(string.find(no_mod, "panic = RB+LB+BACK", 1, true) ~= nil, "fallback pad combo without keys_mod")
end

local function test_ini_validation_warnings_and_aliases()
	local base = make_default_cfg()
	local raw = [[
[General]
ui_mode = VICE ; inline comment
dev_hud_visible = maybe
world_max_entities = 99
mystery = 123

[TimeStop]
backend = hyperfreeze
auto_fallback = maybe
mask = 99
freeze_fc = maybe
bogus_ts = 1

[SlowMo]
backend = turbo
speed = 0.01
speed_step = 0.90

[Rewind]
speeds = 1.0, -2.0
speed_idx = 99
horizon_s = 120.0

[Bookmark]
mode = static
slot = -3
in_veh_policy = fly

[Keybinds]
freeze = 0xC3
slowmo = Escape
bm_save = NopeKey
shift = LShift
speed_down = Comma

[Gamepad]
freeze = R1 + Dpad_Left
slowmo = L1 + BOGUS
bm_save = None
rewind = LB+RB+LT+RT
speed_up = TRIANGLE

[ExtraSection]
foo = bar
]]
	local cfg, warnings = Ini.apply_to_config(raw, base, Keys)
	-- base must NOT be mutated
	assert_eq(base.key_bm_save, 0x24, "base_cfg not mutated")
	assert_eq(base.world_max_entities, 48, "base_cfg max entities untouched")
	assert_eq(base.bookmark_mode, "kinetic", "base_cfg bookmark_mode untouched")

	-- Invalid values keep base; clamped values clamp; valid aliases apply
	assert_eq(cfg.ui_mode, "vicemenu", "ui_mode alias VICE -> vicemenu")
	assert_eq(cfg.dev_hud_visible, true, "invalid bool kept base")
	local bad_ui_cfg, bad_ui_w = Ini.apply_to_config("[General]\nui_mode = holograms\n", base, Keys)
	assert_eq(bad_ui_cfg.ui_mode, "vicemenu", "invalid ui_mode keeps base")
	assert_true(#bad_ui_w == 1, "invalid ui_mode emits warning")
	assert_eq(cfg.world_max_entities, 64, "max entities clamped to 64")
	assert_near(cfg.rewind_horizon_s, 60.0, 1e-6, "horizon_s clamped to 60.0")
	assert_eq(cfg.ts_backend, "splitclock", "invalid [TimeStop].backend kept base")
	assert_eq(cfg.ts_auto_fallback, true, "invalid [TimeStop].auto_fallback kept base")
	assert_eq(cfg.ts_mask, 31, "[TimeStop].mask clamped to 31")
	assert_eq(cfg.ts_freeze_fc, false, "invalid [TimeStop].freeze_fc kept base")
	assert_eq(cfg.slowmo_backend, "timescale", "invalid backend kept base")
	assert_near(cfg.slowmo_speed, 0.05, 1e-6, "speed clamped to 0.05")
	assert_near(cfg.timescale_factor, 0.05, 1e-6, "timescale_factor synced on clamp")
	assert_near(cfg.slowmo_speed_step, 0.25, 1e-6, "speed_step clamped to 0.25")
	assert_eq(cfg.rewind_speed_idx, 4, "speed_idx clamped to len(speeds)=4")
	assert_eq(cfg.preserve_velocity, false, "legacy [Bookmark].mode=static sets preserve_velocity=false")
	assert_eq(cfg.bookmark_mode, "static", "legacy bookmark_mode synced")
	assert_eq(cfg.bookmark_slot, 0, "slot clamped to 0")
	assert_eq(cfg.bookmark_in_veh_policy, "teleport_vehicle", "invalid policy kept base")
	assert_eq(cfg.key_freeze, 0x5A, "gamepad VK 0xC3 rejected from [Keybinds]")
	assert_eq(cfg.key_slowmo, 0x12, "Escape rejected from [Keybinds]")
	assert_eq(cfg.key_bm_save, 0x24, "unknown key rejected")
	assert_eq(cfg.key_shift, 0x10, "LShift normalized to 0x10")
	assert_eq(cfg.key_speed_down, 0xBC, "speed_down alias mapped to key_speed_down")
	assert_arr_eq(cfg.pad_freeze, { "RB", "LEFT" }, "PS/Xbox pad alias normalized")
	assert_arr_eq(cfg.pad_slowmo, { "RB", "X" }, "invalid pad token kept base")
	assert_arr_eq(cfg.pad_bm_save, {}, "pad None clears bind to {}")
	assert_arr_eq(cfg.pad_rewind, { "LB", "RB", "LT" }, "4-button combo truncated to 3")
	assert_arr_eq(cfg.pad_speed_up, { "Y" }, "speed_up alias + TRIANGLE -> Y")
	assert_true(#warnings >= 14, "all validation/unknown warnings collected")

	-- Confirm unknown section warning emitted AND unknown keys/sections preserved on re-serialize!
	local saw_extra = false
	for _, w in ipairs(warnings) do
		if string.find(w, "extrasection", 1, true) ~= nil and string.find(w, "preserved", 1, true) ~= nil then
			saw_extra = true
		end
	end
	assert_true(saw_extra, "unknown section preserved warning reported")

	-- Re-serialize with extras and verify unknown keys + sections survive round-trip
	local cfg_ext, w_ext, extras = Ini.apply_to_config(raw, base, Keys)
	assert_true(#w_ext >= 14 and type(extras) == "table", "extras table returned")
	local re_ini = Ini.serialize(cfg_ext, Keys, extras)
	assert_true(string.find(re_ini, "mystery = 123", 1, true) ~= nil, "unknown key in [General] preserved")
	assert_true(string.find(re_ini, "bogus_ts = 1", 1, true) ~= nil, "unknown key in [TimeStop] preserved")
	assert_true(string.find(re_ini, "[extrasection]", 1, true) ~= nil, "unknown section preserved")
	assert_true(string.find(re_ini, "foo = bar", 1, true) ~= nil, "unknown section entry preserved")

	-- Corrupt/empty/missing keybind lines must NEVER wipe existing binds
	local corrupt_kb = "[Keybinds]\nfreeze = \nrewind = ???\nslowmo = Escape\nbm_save = 0xC3\n"
	local ck_cfg, ck_w = Ini.apply_to_config(corrupt_kb, base, Keys)
	assert_eq(ck_cfg.key_freeze, base.key_freeze, "empty keybind keeps base")
	assert_eq(ck_cfg.key_rewind, base.key_rewind, "garbage keybind keeps base")
	assert_eq(ck_cfg.key_slowmo, base.key_slowmo, "Escape keybind keeps base")
	assert_eq(ck_cfg.key_bm_save, base.key_bm_save, "pad-leak keybind keeps base")
	assert_true(#ck_w >= 4, "corrupt keybinds emit warnings")

	local both_unbound = "[Keybinds]\nmenu = None\npanic = None\n[Gamepad]\nmenu = None\npanic = None\n"
	local _, bu_w = Ini.apply_to_config(both_unbound, base, Keys)
	local saw_lockout_warn = false
	for _, w in ipairs(bu_w) do
		if string.find(w, "anti-lockout", 1, true) ~= nil then
			saw_lockout_warn = true
		end
	end
	assert_true(saw_lockout_warn, "anti-lockout warning emitted when both KB+Pad unbound")

	-- Legacy keys world_stream_enabled, [Rewind].mode/rewind_mode, and anim_mode/rewind_anim_mode are silently dropped (0 warnings, 0 extras)
	local leg_raw = "[General]\nworld_stream_enabled = false\n[Rewind]\nmode = player\nrewind_mode = world\nanim_mode = frozen\nrewind_anim_mode = kinematic_vel\nhorizon_s = 1.0\n"
	local leg_cfg, leg_w, leg_extras = Ini.apply_to_config(leg_raw, base, Keys)
	assert_eq(#leg_w, 1, "only horizon_s clamp warning emitted (legacy keys silent)")
	assert_near(leg_cfg.rewind_horizon_s, 2.0, 1e-6, "horizon_s clamped min 2.0")
	assert_eq(next(leg_extras.keys), nil, "legacy keys not stored in extras")
	local leg_ser = Ini.serialize(leg_cfg, Keys, leg_extras)
	assert_eq(string.find(leg_ser, "world_stream_enabled", 1, true), nil, "world_stream_enabled not re-serialized")
	assert_eq(string.find(leg_ser, "mode = player", 1, true), nil, "legacy mode not re-serialized")
	assert_eq(string.find(leg_ser, "rewind_mode", 1, true), nil, "legacy rewind_mode not re-serialized")
	assert_eq(string.find(leg_ser, "anim_mode", 1, true), nil, "legacy anim_mode not re-serialized")
end

local function test_alt_tap_guard()
	local st = { active = false, start_s = 0.0, dirty = false, wait_release = false }
	local down: { [number]: boolean } = {}
	local pressed: { [number]: boolean } = {}
	local function kd(vk: number): boolean return down[vk] == true end
	local function kp(vk: number): boolean return pressed[vk] == true end

	-- Clean quick tap (<0.35s) fires on release
	down[0x12] = true; pressed[0x12] = true
	assert_eq(Keys.step_alt_tap_guard(st, 1.00, kd, kp), false, "Alt press does not fire yet")
	pressed[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 1.10, kd, kp), false, "Alt hold does not fire yet")
	down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 1.15, kd, kp), true, "Alt clean quick tap fires on release")

	-- Long hold (>= 0.35s) suppressed
	down[0xA4] = true; pressed[0xA4] = true
	assert_eq(Keys.step_alt_tap_guard(st, 2.00, kd, kp), false, "LAlt hold start")
	pressed[0xA4] = false
	down[0xA4] = false
	assert_eq(Keys.step_alt_tap_guard(st, 2.36, kd, kp), false, "Alt hold >=0.35s suppressed")

	-- Chord keys (Tab, Enter, F4, U, O, Backslash) suppress toggle
	for _, cvk in ipairs({ 0x09, 0x0D, 0x73, 0x55, 0x4F, 0xDC }) do
		down[0x12] = true; pressed[0x12] = true
		assert_eq(Keys.step_alt_tap_guard(st, 3.00, kd, kp), false, "chord press start")
		pressed[0x12] = false
		down[cvk] = true; pressed[cvk] = true
		assert_eq(Keys.step_alt_tap_guard(st, 3.05, kd, kp), false, string.format("chord 0x%02X marks dirty", cvk))
		pressed[cvk] = false; down[cvk] = false
		down[0x12] = false
		assert_eq(Keys.step_alt_tap_guard(st, 3.10, kd, kp), false, string.format("Alt+0x%02X suppressed on release", cvk))
	end

	-- Tapping Alt while ALREADY holding W (walking) still fires!
	down[0x57] = true -- W held continuously
	down[0x12] = true; pressed[0x12] = true
	Keys.step_alt_tap_guard(st, 4.00, kd, kp)
	pressed[0x12] = false; down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 4.12, kd, kp), true, "Alt tap while walking (held W) fires")
	down[0x57] = false

	-- Gamepad VK leak 0xC3 during Alt hold must NOT suppress
	down[0x12] = true; pressed[0x12] = true
	Keys.step_alt_tap_guard(st, 5.00, kd, kp)
	pressed[0x12] = false; pressed[0xC3] = true
	Keys.step_alt_tap_guard(st, 5.05, kd, kp)
	pressed[0xC3] = false; down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 5.10, kd, kp), true, "pad VK leak 0xC3 ignored during Alt tap")

	-- Sub-tick press+release edge fires when no chord key active
	pressed[0x12] = true
	assert_eq(Keys.step_alt_tap_guard(st, 6.00, kd, kp), true, "sub-tick Alt tap fires")
	pressed[0x12] = false

	-- reset_alt_tap_guard(st, true) suppresses release of Alt held across menu close
	down[0x12] = true
	Keys.reset_alt_tap_guard(st, true)
	assert_eq(Keys.step_alt_tap_guard(st, 7.00, kd, kp), false, "wait_release blocks held Alt")
	down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 7.05, kd, kp), false, "wait_release clears cleanly without firing")

	-- Non-ALT_CHORD_VKS key becoming down (without just_pressed firing at 25 Hz) STILL cancels Alt tap!
	down[0x12] = true; pressed[0x12] = true
	Keys.step_alt_tap_guard(st, 8.00, kd, kp)
	pressed[0x12] = false
	down[0x43] = true -- C held without pressed edge (missed between 60 FPS frame and 25 Hz tick)
	Keys.step_alt_tap_guard(st, 8.05, kd, kp)
	down[0x43] = false; down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 8.10, kd, kp), false, "Alt+C (missed pressed edge) suppressed")

	-- abort_tap=true (focus loss / discontinuity / ViceMenu open) suppresses Alt-Tab false-positive
	down[0x12] = true; pressed[0x12] = true
	Keys.step_alt_tap_guard(st, 9.00, kd, kp)
	pressed[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 9.10, kd, kp, true), false, "abort_tap suppresses active Alt")
	down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 9.15, kd, kp, false), false, "abort_tap prevents release misfire")

	-- Backward clock jump cancels Alt tap safely
	down[0x12] = true; pressed[0x12] = true
	Keys.step_alt_tap_guard(st, 10.00, kd, kp)
	pressed[0x12] = false; down[0x12] = false
	assert_eq(Keys.step_alt_tap_guard(st, 9.90, kd, kp), false, "backward clock jump cancels Alt tap")
end

local function test_kb_combos_and_live_capture()
	-- Parse & format single keys and modifier+key combos
	local vk, mods, err = Keys.parse_key_bind("Shift+Home")
	assert_eq(err, nil, "parse Shift+Home err nil")
	assert_eq(vk, 0x24, "parse Shift+Home vk=Home")
	assert_eq(mods, Keys.KB_MOD_SHIFT, "parse Shift+Home mods=SHIFT")
	assert_eq(Keys.format_key_bind(vk, mods), "Shift+Home", "format Shift+Home")

	vk, mods, err = Keys.parse_key_bind("Ctrl+T")
	assert_eq(err, nil, "parse Ctrl+T err nil")
	assert_eq(vk, 0x54, "parse Ctrl+T vk=T")
	assert_eq(mods, Keys.KB_MOD_CTRL, "parse Ctrl+T mods=CTRL")
	assert_eq(Keys.format_key_bind(vk, mods), "Ctrl+T", "format Ctrl+T")

	vk, mods, err = Keys.parse_key_bind("Alt+Z")
	assert_eq(err, nil, "parse Alt+Z err nil")
	assert_eq(vk, 0x5A, "parse Alt+Z vk=Z")
	assert_eq(mods, Keys.KB_MOD_ALT, "parse Alt+Z mods=ALT")
	assert_eq(Keys.format_key_bind(vk, mods), "Alt+Z", "format Alt+Z")

	vk, mods, err = Keys.parse_key_bind("LShift + LCtrl + T")
	assert_eq(err, nil, "parse LShift+LCtrl+T err nil")
	assert_eq(vk, 0x54, "parse LShift+LCtrl+T vk=T")
	assert_eq(Keys.format_key_bind(vk, mods), "Ctrl+Shift+T", "canonical Ctrl+Shift+T order")

	vk, mods, err = Keys.parse_key_bind("None")
	assert_eq(err, nil, "parse None err nil")
	assert_eq(vk, 0, "parse None vk=0")
	assert_eq(mods, 0, "parse None mods=0")
	assert_eq(Keys.format_key_bind(0, 3), "None", "format vk=0 ignores mods")

	vk, mods, err = Keys.parse_key_bind("Shift+UnknownKey")
	assert_eq(vk, nil, "reject invalid combo key")
	assert_true(err ~= nil, "invalid combo returns error")

	vk, mods, err = Keys.parse_key_bind("Z+T")
	assert_eq(vk, nil, "reject non-modifier combo prefix")
	assert_true(err ~= nil, "non-modifier prefix returns error")

	-- Conflicts distinguish Z vs Alt+Z, while flagging duplicate Shift+Home
	local c_ok = {
		key_freeze = 0x5A,
		key_slowmo = 0x5A,
		key_mods = { slowmo = Keys.KB_MOD_ALT },
	}
	assert_eq(Keys.find_key_conflicts(c_ok).freeze, nil, "Z and Alt+Z do not conflict")
	local c_dup = {
		key_bm_save = 0x24,
		key_vel_toggle = 0x24,
		key_mods = { bm_save = Keys.KB_MOD_SHIFT, vel_toggle = Keys.KB_MOD_SHIFT },
	}
	assert_true(Keys.find_key_conflicts(c_dup).bm_save ~= nil, "duplicate Shift+Home conflicts")

	-- Live INI round-trip preserves keyboard combos verbatim
	local ini_in = "[Keybinds]\nfreeze = Shift+Home\nrewind = Ctrl+T\nslowmo = Alt+Z\npanic = Delete\n"
	local cfg_rt, warnings = Ini.apply_to_config(ini_in, { key_mods = {} }, Keys)
	assert_eq(#warnings, 0, "INI combo parse zero warnings")
	assert_eq(cfg_rt.key_freeze, 0x24, "INI freeze vk=Home")
	assert_eq(cfg_rt.key_mods.freeze, Keys.KB_MOD_SHIFT, "INI freeze mods=SHIFT")
	assert_eq(cfg_rt.key_rewind, 0x54, "INI rewind vk=T")
	assert_eq(cfg_rt.key_mods.rewind, Keys.KB_MOD_CTRL, "INI rewind mods=CTRL")
	assert_eq(cfg_rt.key_slowmo, 0x5A, "INI slowmo vk=Z")
	assert_eq(cfg_rt.key_mods.slowmo, Keys.KB_MOD_ALT, "INI slowmo mods=ALT")
	assert_eq(cfg_rt.key_panic, 0x2E, "INI panic vk=Delete")
	assert_eq(cfg_rt.key_mods.panic, nil, "INI panic plain single key has nil mods")
	local ser = Ini.serialize(cfg_rt, Keys)
	assert_true(string.find(ser, "freeze = Shift+Home", 1, true) ~= nil, "serialize freeze = Shift+Home")
	assert_true(string.find(ser, "rewind = Ctrl+T", 1, true) ~= nil, "serialize rewind = Ctrl+T")
	assert_true(string.find(ser, "slowmo = Alt+Z", 1, true) ~= nil, "serialize slowmo = Alt+Z")
	assert_true(string.find(ser, "panic = Delete", 1, true) ~= nil, "serialize panic = Delete")

	-- Live keyboard capture state machine tests
	local down: { [number]: boolean } = {}
	local pressed: { [number]: boolean } = {}
	local function kd(k: number): boolean return down[k] == true end
	local function kp(k: number): boolean return pressed[k] == true end
	local function new_cap(t0: number)
		return { start_s = t0, deadline_s = t0 + 5.0, wait_release = true, pending_mod_vk = 0, pending_mods = 0 }
	end

	-- 1. wait_release ignores Enter used to trigger capture, then binds single key Delete (for Panic!)
	local cap = new_cap(1.0)
	down[0x0D] = true
	local st, bvk, bmod = Keys.step_kb_capture(cap, 1.01, kd, kp)
	assert_eq(st, "pending", "wait_release ignores held Enter")
	down[0x0D] = false
	st = Keys.step_kb_capture(cap, 1.05, kd, kp)
	assert_eq(st, "pending", "armed after Enter released")
	down[0x2E] = true; pressed[0x2E] = true
	st, bvk, bmod = Keys.step_kb_capture(cap, 1.10, kd, kp)
	assert_eq(st, "bound", "Delete binds immediately")
	assert_eq(bvk, 0x2E, "bound vk is Delete")
	assert_eq(bmod, 0, "Delete has zero mods")
	down[0x2E] = false; pressed[0x2E] = false

	-- 2. Combo Shift+Home binds immediately
	cap = new_cap(2.0)
	Keys.step_kb_capture(cap, 2.01, kd, kp)
	down[0xA0] = true -- LShift held
	st = Keys.step_kb_capture(cap, 2.05, kd, kp)
	assert_eq(st, "pending", "holding Shift stays pending for combo")
	down[0x24] = true; pressed[0x24] = true
	st, bvk, bmod = Keys.step_kb_capture(cap, 2.10, kd, kp)
	assert_eq(st, "bound", "Shift+Home binds immediately")
	assert_eq(bvk, 0x24, "Shift+Home vk=Home")
	assert_eq(bmod, Keys.KB_MOD_SHIFT, "Shift+Home mods=SHIFT")
	down[0xA0] = false; down[0x24] = false; pressed[0x24] = false

	-- 3. Single modifier Alt tap-release binds Alt with mods=0
	cap = new_cap(3.0)
	Keys.step_kb_capture(cap, 3.01, kd, kp)
	down[0xA4] = true
	assert_eq(Keys.step_kb_capture(cap, 3.05, kd, kp), "pending", "Alt held pending")
	down[0xA4] = false
	st, bvk, bmod = Keys.step_kb_capture(cap, 3.10, kd, kp)
	assert_eq(st, "bound", "Alt release binds Alt")
	assert_eq(bvk, 0x12, "Alt vk=0x12")
	assert_eq(bmod, 0, "Alt single-key mods=0")

	-- 4. Esc cancels immediately
	cap = new_cap(4.0)
	pressed[0x1B] = true
	assert_eq(Keys.step_kb_capture(cap, 4.05, kd, kp), "cancel", "Esc cancels capture")
	pressed[0x1B] = false

	-- 5. Timeout after 5.0s
	cap = new_cap(5.0)
	assert_eq(Keys.step_kb_capture(cap, 10.0, kd, kp), "timeout", "5s timeout cancels capture")

	-- 6. wait_release drains stale just_pressed(Enter) even when key_down(Enter) is false
	cap = new_cap(11.0)
	pressed[0x0D] = true
	st = Keys.step_kb_capture(cap, 11.02, kd, kp)
	assert_eq(st, "pending", "stale just_pressed(Enter) keeps wait_release active")
	assert_eq(cap.wait_release, true, "wait_release stays true while just_pressed latched")
	pressed[0x0D] = false
	st = Keys.step_kb_capture(cap, 11.05, kd, kp)
	assert_eq(st, "pending", "wait_release clears once down & pressed both false")
	assert_eq(cap.wait_release, false, "wait_release cleared")

	-- 7. min_arm_s suppresses quick bounce/re-tap while Esc still cancels immediately
	cap = new_cap(12.0)
	cap.min_arm_s = 12.25
	cap.wait_release = false
	down[0x0D] = true; pressed[0x0D] = true
	assert_eq(Keys.step_kb_capture(cap, 12.10, kd, kp), "pending", "min_arm_s blocks premature Enter capture")
	pressed[0x1B] = true
	assert_eq(Keys.step_kb_capture(cap, 12.12, kd, kp), "cancel", "Esc cancels during min_arm_s")
	pressed[0x1B] = false
	st, bvk, bmod = Keys.step_kb_capture(cap, 12.30, kd, kp)
	assert_eq(st, "bound", "key binds cleanly after min_arm_s")
	assert_eq(bvk, 0x0D, "Enter binds after min_arm_s when caller allows it")
	assert_eq(bmod, 0, "Enter has zero mods")
	down[0x0D] = false; pressed[0x0D] = false
end

test_vk_bidirectional_and_modifiers()
test_capturable_vk_filter()
test_pad_buttons_combos_and_modifiers()
test_conflicts_and_overlaps()
test_ini_parse_edge_cases()
test_ini_schema_and_roundtrip()
test_ini_validation_warnings_and_aliases()
test_alt_tap_guard()
test_kb_combos_and_live_capture()

print(string.format("test_keys_ini PASS (%d assertions passed, %d failed)", passed, failed))
