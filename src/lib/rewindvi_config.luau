--!nonstrict
-- rewindvi_config.luau — v2 config schema, legacy migration, validation, and vise.storage persistence.
-- Stores honestly in scripts\.data\RewindVI.json (ViceLuau has no direct FS/INI write API).
-- Optional export_ini/import_ini delegate to pure rewindvi_ini for human-readable INI codec.

local M = {}

M.CONFIG_KEY = "rewindvi_config_v1"
M.PROBE_KEY = "rewindvi_probe_v1"
M.STORAGE_LABEL = "scripts\\.data\\RewindVI.json (INI codec)"

local _ini_bridge: any = nil
local _ini_extras: any = nil

-- Built-in canonical gamepad buttons + Xbox/PS aliases (matches _luauhost_ref.cpp:643-647).
-- Used whenever keys_mod is not passed, so sanitize_config always validates pad names (Defect #23).
local BUILTIN_PAD_ALIASES: { [string]: string } = {
	A = "A",
	CROSS = "A",
	B = "B",
	CIRCLE = "B",
	X = "X",
	SQUARE = "X",
	Y = "Y",
	TRIANGLE = "Y",
	LB = "LB",
	L1 = "LB",
	RB = "RB",
	R1 = "RB",
	LT = "LT",
	L2 = "LT",
	RT = "RT",
	R2 = "RT",
	LS = "LS",
	L3 = "LS",
	RS = "RS",
	R3 = "RS",
	BACK = "BACK",
	SELECT = "BACK",
	SHARE = "BACK",
	START = "START",
	OPTIONS = "START",
	MENU = "START",
	UP = "UP",
	DPAD_UP = "UP",
	DOWN = "DOWN",
	DPAD_DOWN = "DOWN",
	LEFT = "LEFT",
	DPAD_LEFT = "LEFT",
	RIGHT = "RIGHT",
	DPAD_RIGHT = "RIGHT",
}

local SIDE_MOD_MAP: { [number]: number } = {
	[0xA0] = 0x10, -- LSHIFT -> SHIFT
	[0xA1] = 0x10, -- RSHIFT -> SHIFT
	[0xA2] = 0x11, -- LCTRL -> CTRL
	[0xA3] = 0x11, -- RCTRL -> CTRL
	[0xA4] = 0x12, -- LALT -> ALT
	[0xA5] = 0x12, -- RALT -> ALT
}

-- Conflict-free Win32 Virtual-Key defaults (0 = unbound):
-- Avoids F1-F12, F4 (ViceMenu/Kerosene), Insert (reload), ` (console), [ / ] (VODKA aim sens).
local DEFAULTS = {
	-- Keyboard VK codes
	key_menu = 0xDC, -- Backslash
	key_freeze = 0x5A, -- Z
	key_slowmo = 0x12, -- Alt (tap-release + chord guarded in RewindVI.luau)
	key_slowmo_down = 0x25, -- Left
	key_slowmo_up = 0x27, -- Right
	key_rewind = 0x54, -- T
	key_speed_down = 0xBD, -- Minus
	key_speed_up = 0xBB, -- Equals
	key_bm_save = 0x24, -- Home
	key_bm_restore = 0x23, -- End
	key_vel_toggle = 0, -- None (legacy Shift+Home)
	key_dev_hud = 0, -- None (legacy Shift+End)
	key_panic = 0x2E, -- Delete
	key_shift = 0x10, -- Shift
	key_mods = {} :: { [string]: number }, -- optional modifier bitmasks (1=Shift, 2=Ctrl, 4=Alt) keyed by KEY_ACTIONS.action

	-- Gamepad binds (ALL { string } arrays; {} = unbound; avoids VISE/ViceMenu/Drug/WebSwing/VI Emotes)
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

	-- Rewind presets & modes
	rewind_speeds = { 0.5, 1.0, 2.0, 4.0 },
	rewind_speed_idx = 2, -- 1.0x
	rewind_horizon_s = 15.0, -- 2.0..60.0 s unified per-entity timeline horizon
	rewind_enabled = true, -- false disables Rewind and frees ringbuf/native memory

	-- Slow-Mo (user prompt overrides AGENTS.md: "timescale" default for persistent variable speed)
	slowmo_backend = "timescale", -- "timescale" | "focus"
	slowmo_speed = 0.30,
	timescale_factor = 0.30, -- legacy alias synced with slowmo_speed
	slowmo_speed_step = 0.05, -- 0.01..0.25
	slowmo_keep_on_action = true,
	restore_meter_on_exit = true,
	focus_apply_timescale = false,

	-- World tracking (unified rewind, up to 64 entities per kind)
	world_max_entities = 48,
	world_scan_radius = 120.0,

	-- Time Stop
	time_stop_mode = "all", -- "all" (freeze player+veh+world) | "world_only" (free player, freeze surrounding world)
	time_stop_freeze_world = true,

	-- UI mode (config-only switch; never toggled inside menu)
	ui_mode = "vicemenu", -- "vicemenu" | "native"
	-- Experimental opt-in (config-only: set to "done" to enable in-development world_only Time Stop)
	experimental = "off", -- "off" | "done"

	-- Bookmarks & return velocity (canonical preserve_velocity synced with bookmark_mode)
	preserve_velocity = true, -- matches user's live "kinetic" in timeVI.json
	bookmark_mode = "kinetic", -- legacy alias: "kinetic" (true) | "static" (false)
	bookmark_slot = 0, -- 0..9
	bookmark_in_veh_policy = "teleport_vehicle", -- "teleport_vehicle" | "exit_vehicle"
	bookmark_distant_m = 120.0,
	bookmark_timeout_s = 5.0,
	-- Post-actions executed strictly after a successful bookmark restore
	bm_post_repair_vehicle = true,
	bm_post_heal_player = true,
	bm_post_clear_wanted = false,
	bm_post_refill_stamina = false,
	bm_post_refill_focus = false,
	bm_post_extinguish_fire = false,
	bm_post_flip_upright = false,

	-- Dev HUD & probe (canonical dev_hud_visible synced with hud_visible)
	dev_hud_visible = true,
	hud_visible = true, -- legacy alias synced with dev_hud_visible
	probe_enabled = true,
	probe_build_id = 1794606036,

	-- Telemetry & opt-in fault injection for T6
	perf_log_interval_s = 10.0,
	self_test_error_trigger = false,
}

local function is_finite_num(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function clamp_num(x: any, lo: number, hi: number, fallback: number): number
	if not is_finite_num(x) then
		return fallback
	end
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

local function clamp_int(x: any, lo: number, hi: number, fallback: number): number
	return math.floor(clamp_num(x, lo, hi, fallback))
end

local function round2(x: number): number
	return math.floor(x * 100.0 + 0.5) / 100.0
end

local function copy_value(v: any): any
	if type(v) ~= "table" then
		return v
	end
	local out = {}
	for k, item in pairs(v) do
		out[k] = copy_value(item)
	end
	return out
end

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function normalize_pad_button(name: any, keys_mod: any?): string?
	if type(name) ~= "string" then
		return nil
	end
	local up = string.upper(trim(name))
	if #up == 0 then
		return nil
	end
	if keys_mod ~= nil and type(keys_mod) == "table" and type(keys_mod.normalize_pad_button) == "function" then
		local ok, res = pcall(keys_mod.normalize_pad_button, up)
		if ok then
			return if type(res) == "string" and #res > 0 then res else nil
		end
	end
	return BUILTIN_PAD_ALIASES[up]
end

local function sanitize_vk(v: any, fallback: number, allow_zero: boolean?, keys_mod: any?): number
	if is_finite_num(v) then
		local n = math.floor(v)
		if allow_zero and n == 0 then
			return 0
		end
		if n >= 1 and n <= 254 then
			-- Normalize side-specific modifiers (L/R Shift, Ctrl, Alt)
			local mapped = SIDE_MOD_MAP[n]
			if mapped ~= nil then
				n = mapped
			elseif keys_mod ~= nil and type(keys_mod) == "table" and type(keys_mod.normalize_vk) == "function" then
				local ok, nv = pcall(keys_mod.normalize_vk, n)
				if ok and is_finite_num(nv) and nv > 0 then
					n = math.floor(nv)
				end
			end
			-- Reject non-capturable VKs (mouse 0x01..0x06, Esc 0x1B, Win/Apps 0x5B..0x5D, IME 0xE5, pad leak 0xC3..0xD2)
			if n <= 0x06 or n == 0x1B or n == 0x5B or n == 0x5C or n == 0x5D or n == 0xE5 or (n >= 0xC3 and n <= 0xD2) then
				return fallback
			end
			if keys_mod ~= nil and type(keys_mod) == "table" and type(keys_mod.is_capturable_vk) == "function" then
				local ok_c, cap = pcall(keys_mod.is_capturable_vk, n)
				if ok_c and cap == false then
					return fallback
				end
			end
			if n >= 1 and n <= 254 then
				return n
			end
		end
	end
	return fallback
end

local function sanitize_pad_combo(v: any, fallback: { string }, keys_mod: any?): { string }
	if v == nil then
		return copy_value(fallback)
	end
	if keys_mod ~= nil and type(keys_mod) == "table" and type(keys_mod.parse_pad_combo) == "function" then
		if type(v) == "string" or type(v) == "table" then
			local ok, parsed, err = pcall(keys_mod.parse_pad_combo, v)
			if ok and type(parsed) == "table" and (err == nil or (type(err) == "string" and string.find(err, "truncated", 1, true) ~= nil)) then
				return parsed
			end
			return copy_value(fallback)
		end
		return copy_value(fallback)
	end
	-- Legacy string support (e.g. "DOWN", "RB+LEFT", "None")
	if type(v) == "string" then
		local s = trim(v)
		if #s == 0 or string.upper(s) == "NONE" then
			return {}
		end
		local out = {}
		local seen = {}
		for tok in string.gmatch(s, "[^+]+") do
			local btn = normalize_pad_button(tok, keys_mod)
			if btn == nil then
				return copy_value(fallback)
			end
			if not seen[btn] then
				seen[btn] = true
				out[#out + 1] = btn
				if #out >= 3 then
					break
				end
			end
		end
		return out
	end
	if type(v) ~= "table" then
		return copy_value(fallback)
	end
	-- Empty table explicitly means unbound
	if #v == 0 then
		return {}
	end
	local out = {}
	local seen = {}
	for i = 1, #v do
		local btn = normalize_pad_button(v[i], keys_mod)
		if btn == nil then
			return copy_value(fallback)
		end
		if not seen[btn] then
			seen[btn] = true
			out[#out + 1] = btn
			if #out >= 3 then
				break
			end
		end
	end
	return out
end

local function sanitize_speeds(v: any, fallback: { number }): { number }
	if type(v) ~= "table" or #v == 0 then
		return copy_value(fallback)
	end
	local out = {}
	for i = 1, #v do
		local x = v[i]
		if not is_finite_num(x) or x <= 0 or x > 16.0 then
			return copy_value(fallback)
		end
		out[i] = x
	end
	return out
end

local function sanitize_config(raw: any, keys_mod: any?): any
	local cfg = copy_value(DEFAULTS)
	if type(raw) ~= "table" then
		return cfg
	end

	-- Keyboard VK codes (allow 0 = unbound for optional binds; invalid/nil falls back)
	cfg.key_menu = sanitize_vk(raw.key_menu, DEFAULTS.key_menu, true, keys_mod)
	cfg.key_freeze = sanitize_vk(raw.key_freeze, DEFAULTS.key_freeze, true, keys_mod)
	cfg.key_slowmo = sanitize_vk(raw.key_slowmo, DEFAULTS.key_slowmo, true, keys_mod)
	cfg.key_slowmo_down = sanitize_vk(raw.key_slowmo_down, DEFAULTS.key_slowmo_down, true, keys_mod)
	cfg.key_slowmo_up = sanitize_vk(raw.key_slowmo_up, DEFAULTS.key_slowmo_up, true, keys_mod)
	cfg.key_rewind = sanitize_vk(raw.key_rewind, DEFAULTS.key_rewind, true, keys_mod)
	cfg.key_speed_down = sanitize_vk(raw.key_speed_down, DEFAULTS.key_speed_down, true, keys_mod)
	cfg.key_speed_up = sanitize_vk(raw.key_speed_up, DEFAULTS.key_speed_up, true, keys_mod)
	cfg.key_bm_save = sanitize_vk(raw.key_bm_save, DEFAULTS.key_bm_save, true, keys_mod)
	cfg.key_bm_restore = sanitize_vk(raw.key_bm_restore, DEFAULTS.key_bm_restore, true, keys_mod)
	cfg.key_vel_toggle = sanitize_vk(raw.key_vel_toggle, DEFAULTS.key_vel_toggle, true, keys_mod)
	cfg.key_dev_hud = sanitize_vk(raw.key_dev_hud, DEFAULTS.key_dev_hud, true, keys_mod)
	cfg.key_panic = sanitize_vk(raw.key_panic, DEFAULTS.key_panic, true, keys_mod)
	cfg.key_shift = sanitize_vk(raw.key_shift, DEFAULTS.key_shift, true, keys_mod)

	-- Optional keyboard modifier bitmasks (1=Shift, 2=Ctrl, 4=Alt) keeping cfg.key_* numeric VKs intact.
	local km_out: { [string]: number } = {}
	if type(raw.key_mods) == "table" then
		local action_to_cfg = {
			menu = "key_menu",
			freeze = "key_freeze",
			slowmo = "key_slowmo",
			slowmo_down = "key_slowmo_down",
			slowmo_up = "key_slowmo_up",
			rewind = "key_rewind",
			rewind_down = "key_speed_down",
			rewind_up = "key_speed_up",
			bm_save = "key_bm_save",
			bm_restore = "key_bm_restore",
			vel_toggle = "key_vel_toggle",
			dev_hud = "key_dev_hud",
			panic = "key_panic",
			shift = "key_shift",
		}
		for act, ckey in pairs(action_to_cfg) do
			local rv = raw.key_mods[act]
			local vk = cfg[ckey]
			if type(vk) == "number" and vk > 0 and is_finite_num(rv) then
				local m = math.floor(rv)
				local clean_m = 0
				if (m % 2) == 1 and vk ~= 0x10 then clean_m += 1 end
				if (math.floor(m / 2) % 2) == 1 and vk ~= 0x11 then clean_m += 2 end
				if (math.floor(m / 4) % 2) == 1 and vk ~= 0x12 then clean_m += 4 end
				if clean_m > 0 then
					km_out[act] = clean_m
				end
			end
		end
	end
	cfg.key_mods = km_out

	-- Gamepad binds (ALL { string } arrays; legacy single-string auto-migrated)
	cfg.pad_menu = sanitize_pad_combo(raw.pad_menu, DEFAULTS.pad_menu, keys_mod)
	cfg.pad_freeze = sanitize_pad_combo(raw.pad_freeze, DEFAULTS.pad_freeze, keys_mod)
	cfg.pad_slowmo = sanitize_pad_combo(raw.pad_slowmo, DEFAULTS.pad_slowmo, keys_mod)
	cfg.pad_slowmo_down = sanitize_pad_combo(raw.pad_slowmo_down, DEFAULTS.pad_slowmo_down, keys_mod)
	cfg.pad_slowmo_up = sanitize_pad_combo(raw.pad_slowmo_up, DEFAULTS.pad_slowmo_up, keys_mod)
	cfg.pad_rewind = sanitize_pad_combo(raw.pad_rewind, DEFAULTS.pad_rewind, keys_mod)
	cfg.pad_speed_down = sanitize_pad_combo(raw.pad_speed_down, DEFAULTS.pad_speed_down, keys_mod)
	cfg.pad_speed_up = sanitize_pad_combo(raw.pad_speed_up, DEFAULTS.pad_speed_up, keys_mod)
	cfg.pad_bm_save = sanitize_pad_combo(raw.pad_bm_save, DEFAULTS.pad_bm_save, keys_mod)
	cfg.pad_bm_restore = sanitize_pad_combo(raw.pad_bm_restore, DEFAULTS.pad_bm_restore, keys_mod)
	cfg.pad_vel_toggle = sanitize_pad_combo(raw.pad_vel_toggle, DEFAULTS.pad_vel_toggle, keys_mod)
	cfg.pad_dev_hud = sanitize_pad_combo(raw.pad_dev_hud, DEFAULTS.pad_dev_hud, keys_mod)
	cfg.pad_panic = sanitize_pad_combo(raw.pad_panic, DEFAULTS.pad_panic, keys_mod)

	-- Anti-lockout safety: never allow BOTH keyboard and gamepad to be unbound for menu or panic.
	if cfg.key_menu == 0 and #cfg.pad_menu == 0 then
		cfg.key_menu = DEFAULTS.key_menu
	end
	if cfg.key_panic == 0 and #cfg.pad_panic == 0 then
		cfg.key_panic = DEFAULTS.key_panic
	end

	-- Rewind presets & modes
	cfg.rewind_speeds = sanitize_speeds(raw.rewind_speeds, DEFAULTS.rewind_speeds)
	cfg.rewind_speed_idx = clamp_int(raw.rewind_speed_idx, 1, #cfg.rewind_speeds, DEFAULTS.rewind_speed_idx)
	cfg.rewind_horizon_s = clamp_num(raw.rewind_horizon_s, 2.0, 60.0, DEFAULTS.rewind_horizon_s)
	if type(raw.rewind_enabled) == "boolean" then
		cfg.rewind_enabled = raw.rewind_enabled
	end

	-- Slow-Mo settings + legacy timescale_factor migration
	if raw.slowmo_backend == "focus" or raw.slowmo_backend == "timescale" then
		cfg.slowmo_backend = raw.slowmo_backend
	end
	local sm_spd_raw = raw.slowmo_speed
	if not is_finite_num(sm_spd_raw) then
		sm_spd_raw = raw.timescale_factor
	end
	cfg.slowmo_speed = round2(clamp_num(sm_spd_raw, 0.05, 1.00, DEFAULTS.slowmo_speed))
	cfg.timescale_factor = cfg.slowmo_speed

	cfg.slowmo_speed_step = round2(clamp_num(raw.slowmo_speed_step, 0.01, 0.25, DEFAULTS.slowmo_speed_step))
	if type(raw.slowmo_keep_on_action) == "boolean" then
		cfg.slowmo_keep_on_action = raw.slowmo_keep_on_action
	end
	if type(raw.restore_meter_on_exit) == "boolean" then
		cfg.restore_meter_on_exit = raw.restore_meter_on_exit
	end
	if type(raw.focus_apply_timescale) == "boolean" then
		cfg.focus_apply_timescale = raw.focus_apply_timescale
	end

	-- World tracking (max = 64 per kind)
	cfg.world_max_entities = clamp_int(raw.world_max_entities, 0, 64, DEFAULTS.world_max_entities)
	cfg.world_scan_radius = clamp_num(raw.world_scan_radius, 5.0, 500.0, DEFAULTS.world_scan_radius)

	-- Time Stop
	if raw.time_stop_mode == "all" or raw.time_stop_mode == "world_only" then
		cfg.time_stop_mode = raw.time_stop_mode
	end
	if type(raw.time_stop_freeze_world) == "boolean" then
		cfg.time_stop_freeze_world = raw.time_stop_freeze_world
	end

	-- UI mode (config-only: "vicemenu" | "native"; alias "vice" -> "vicemenu")
	if type(raw.ui_mode) == "string" then
		local low_ui = string.lower(trim(raw.ui_mode))
		if low_ui == "vice" then
			low_ui = "vicemenu"
		end
		if low_ui == "vicemenu" or low_ui == "native" then
			cfg.ui_mode = low_ui
		end
	end

	-- Experimental opt-in (config-only: only explicit "done" enables world_only Time Stop)
	if type(raw.experimental) == "string" and string.lower(trim(raw.experimental)) == "done" then
		cfg.experimental = "done"
	else
		cfg.experimental = "off"
	end

	-- Bookmarks & legacy bookmark_mode <-> preserve_velocity migration
	if type(raw.preserve_velocity) == "boolean" then
		cfg.preserve_velocity = raw.preserve_velocity
	elseif raw.bookmark_mode == "kinetic" then
		cfg.preserve_velocity = true
	elseif raw.bookmark_mode == "static" then
		cfg.preserve_velocity = false
	end
	cfg.bookmark_mode = if cfg.preserve_velocity then "kinetic" else "static"

	cfg.bookmark_slot = clamp_int(raw.bookmark_slot, 0, 9, DEFAULTS.bookmark_slot)
	if raw.bookmark_in_veh_policy == "teleport_vehicle" or raw.bookmark_in_veh_policy == "exit_vehicle" then
		cfg.bookmark_in_veh_policy = raw.bookmark_in_veh_policy
	end
	cfg.bookmark_distant_m = clamp_num(raw.bookmark_distant_m, 10.0, 2000.0, DEFAULTS.bookmark_distant_m)
	cfg.bookmark_timeout_s = clamp_num(raw.bookmark_timeout_s, 1.0, 30.0, DEFAULTS.bookmark_timeout_s)
	if type(raw.bm_post_repair_vehicle) == "boolean" then
		cfg.bm_post_repair_vehicle = raw.bm_post_repair_vehicle
	end
	if type(raw.bm_post_heal_player) == "boolean" then
		cfg.bm_post_heal_player = raw.bm_post_heal_player
	end
	if type(raw.bm_post_clear_wanted) == "boolean" then
		cfg.bm_post_clear_wanted = raw.bm_post_clear_wanted
	end
	if type(raw.bm_post_refill_stamina) == "boolean" then
		cfg.bm_post_refill_stamina = raw.bm_post_refill_stamina
	end
	if type(raw.bm_post_refill_focus) == "boolean" then
		cfg.bm_post_refill_focus = raw.bm_post_refill_focus
	end
	if type(raw.bm_post_extinguish_fire) == "boolean" then
		cfg.bm_post_extinguish_fire = raw.bm_post_extinguish_fire
	end
	if type(raw.bm_post_flip_upright) == "boolean" then
		cfg.bm_post_flip_upright = raw.bm_post_flip_upright
	end

	-- Dev HUD & legacy hud_visible migration
	if type(raw.dev_hud_visible) == "boolean" then
		cfg.dev_hud_visible = raw.dev_hud_visible
	elseif type(raw.hud_visible) == "boolean" then
		cfg.dev_hud_visible = raw.hud_visible
	end
	cfg.hud_visible = cfg.dev_hud_visible

	-- Probe & telemetry
	if type(raw.probe_enabled) == "boolean" then
		cfg.probe_enabled = raw.probe_enabled
	end
	cfg.probe_build_id = clamp_int(raw.probe_build_id, 0, 0xFFFFFFFF, DEFAULTS.probe_build_id)
	cfg.perf_log_interval_s = clamp_num(raw.perf_log_interval_s, 0.5, 300.0, DEFAULTS.perf_log_interval_s)
	if type(raw.self_test_error_trigger) == "boolean" then
		cfg.self_test_error_trigger = raw.self_test_error_trigger
	end

	return cfg
end

local function has_storage(): boolean
	return vise ~= nil and type(vise) == "table" and type(vise.storage) == "table"
end

local function try_require(name: string): any
	local ok, mod = pcall(require, name)
	if ok and type(mod) == "table" then
		return mod
	end
	return nil
end

function M.set_ini_bridge(bridge: any?)
	if type(bridge) == "table" then
		_ini_bridge = bridge
	else
		_ini_bridge = nil
		_ini_extras = nil
	end
end

function M.get_ini_extras(): any
	return copy_value(_ini_extras)
end

function M.clear_ini_extras()
	_ini_extras = nil
end

function M.get_storage_info(): string
	if _ini_bridge ~= nil and type(_ini_bridge.label) == "string" and #_ini_bridge.label > 0 then
		return _ini_bridge.label
	end
	return M.STORAGE_LABEL
end

function M.round_speed(x: number): number
	return round2(clamp_num(x, 0.05, 1.00, DEFAULTS.slowmo_speed))
end

function M.reset_defaults(): any
	return copy_value(DEFAULTS)
end

function M.load(keys_mod: any?): any
	if not has_storage() or type(vise.storage.get) ~= "function" then
		return copy_value(DEFAULTS)
	end
	local ok, stored = pcall(vise.storage.get, M.CONFIG_KEY)
	if not ok or type(stored) ~= "table" then
		return copy_value(DEFAULTS)
	end
	return sanitize_config(stored, keys_mod)
end

function M.save(cfg: any, keys_mod: any?): (boolean, string?)
	local clean = sanitize_config(cfg, keys_mod)
	local attempted = false
	local all_ok = true
	local last_err: string? = nil
	local bridge_ok = true

	-- Write INI bridge FIRST so a failed disk save never leaves vise.storage diverged from RewindVI.ini.
	if _ini_bridge ~= nil and type(_ini_bridge.save) == "function" then
		attempted = true
		local ini_text, exp_err = M.export_ini(clean, keys_mod)
		if type(ini_text) ~= "string" then
			bridge_ok = false
			all_ok = false
			last_err = exp_err or "ini_export_failed"
		else
			local ok, res = pcall(_ini_bridge.save, ini_text, clean)
			if not ok or res == false then
				bridge_ok = false
				all_ok = false
				last_err = if not ok then tostring(res) else "ini_bridge_failed"
			end
		end
	end

	if bridge_ok and has_storage() and type(vise.storage.set) == "function" then
		attempted = true
		local ok, res = pcall(vise.storage.set, M.CONFIG_KEY, clean)
		if not ok or res == false then
			all_ok = false
			last_err = if not ok then tostring(res) else "storage_set_failed"
		end
	end

	if not attempted and last_err == nil then
		last_err = "no_storage_backend"
	end
	return attempted and all_ok, last_err
end

function M.export_ini(cfg: any, keys_mod: any?, extras: any?): (string?, string?)
	local ini_mod = try_require("rewindvi_ini")
	if ini_mod == nil then
		return nil, "rewindvi_ini unavailable"
	end
	local km = keys_mod or try_require("rewindvi_keys")
	local clean = sanitize_config(cfg, km)
	local fn = ini_mod.to_ini or ini_mod.serialize
	if type(fn) ~= "function" then
		return nil, "rewindvi_ini serializer missing"
	end
	local use_extras = if extras ~= nil then extras else _ini_extras
	local ok, res = pcall(fn, clean, km, use_extras)
	if not ok or type(res) ~= "string" then
		return nil, tostring(res)
	end
	return res, nil
end

function M.apply_ini_text(text: string, cfg: any?, keys_mod: any?): (any?, { string }?)
	local ini_mod = try_require("rewindvi_ini")
	if ini_mod == nil then
		return nil, { "rewindvi_ini unavailable" }
	end
	local km = keys_mod or try_require("rewindvi_keys")
	local base = if type(cfg) == "table" then sanitize_config(cfg, km) else copy_value(DEFAULTS)
	if type(ini_mod.apply_to_config) ~= "function" then
		return nil, { "rewindvi_ini.apply_to_config missing" }
	end
	local ok, out, warnings, extras = pcall(ini_mod.apply_to_config, text, base, km)
	if not ok then
		return nil, { tostring(out) }
	end
	if type(out) ~= "table" then
		return nil, if type(warnings) == "table" and #warnings > 0 then warnings else { "rewindvi_ini.apply_to_config returned non-table" }
	end
	if type(extras) == "table" then
		_ini_extras = copy_value(extras)
	end
	return sanitize_config(out, km), warnings
end

M.import_ini = M.apply_ini_text

function M.get_probe_cache(): any
	if not has_storage() or type(vise.storage.get) ~= "function" then
		return nil
	end
	local ok, stored = pcall(vise.storage.get, M.PROBE_KEY)
	if not ok or type(stored) ~= "table" then
		return nil
	end
	return stored
end

function M.set_probe_cache(tbl: any): boolean
	if type(tbl) ~= "table" then
		return false
	end
	if not has_storage() or type(vise.storage.set) ~= "function" then
		return false
	end
	local ok, res = pcall(vise.storage.set, M.PROBE_KEY, tbl)
	if not ok then
		return false
	end
	return res ~= false
end

function M.clear_probe_cache(): boolean
	if not has_storage() or type(vise.storage.remove) ~= "function" then
		return false
	end
	local ok, res = pcall(vise.storage.remove, M.PROBE_KEY)
	if not ok then
		return false
	end
	return res ~= false
end

M.sanitize = sanitize_config

return M
