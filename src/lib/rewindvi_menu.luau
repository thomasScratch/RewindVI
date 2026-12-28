--!nonstrict
-- rewindvi_menu.luau — Simplest possible unstyled native Settings UI via vise.ui.draw_rect/draw_text.
-- Zero ViceMenu, zero vise.ui.window/button/checkbox/slider (avoids static bool was bug), zero mouse.
-- Fixed top-left plain dark box with 1px gray border, 14-row scroll window, KB + gamepad capture.

local M = {}
M.__index = M

local BOX_X = 20
local BOX_Y = 20
local BOX_W = 430
local PAD_X = 10
local PAD_Y = 8
local TITLE_H = 20
local HINT_H = 16
local ROW_H = 20
local VISIBLE_ROWS = 14
local FOOTER_STORAGE_H = 16
local FOOTER_STATUS_H = 18

local REPEAT_DELAY_S = 0.35
local REPEAT_RATE_S = 0.09
local CAPTURE_TIMEOUT_S = 5.0
local RESET_CONFIRM_S = 3.0
local ERR_LOG_INTERVAL_S = 5.0
local RENDER_REFRESH_S = 0.25
local CLOSE_GRACE_MIN_S = 0.15
local CLOSE_GRACE_MAX_S = 0.50

M.CLOSE_GRACE_MIN_S = CLOSE_GRACE_MIN_S
M.CLOSE_GRACE_MAX_S = CLOSE_GRACE_MAX_S

local VK_BACK = 0x08
local VK_ENTER = 0x0D
local VK_ESC = 0x1B
local VK_LEFT = 0x25
local VK_UP = 0x26
local VK_RIGHT = 0x27
local VK_DOWN = 0x28
local VK_DELETE = 0x2E

local DEFAULT_STORAGE_LABEL = "scripts\\.data\\RewindVI.json (INI codec)"

local DEFAULT_PAD_BUTTONS = {
	"A", "B", "X", "Y",
	"LB", "RB", "LT", "RT",
	"LS", "RS", "BACK", "START",
	"UP", "DOWN", "LEFT", "RIGHT",
}

local SIDE_MOD_MAP: { [number]: number } = {
	[0xA0] = 0x10,
	[0xA1] = 0x10,
	[0xA2] = 0x11,
	[0xA3] = 0x11,
	[0xA4] = 0x12,
	[0xA5] = 0x12,
}

local function try_require(name: string): any
	local ok, mod = pcall(require, name)
	if ok and type(mod) == "table" then
		return mod
	end
	return nil
end

local function now_s(): number
	if vise ~= nil and vise.perf ~= nil and type(vise.perf.now_ms) == "function" then
		local ok, ms = pcall(vise.perf.now_ms)
		if ok and type(ms) == "number" and ms == ms then
			return ms * 0.001
		end
	end
	return os.clock()
end

local function round2(x: number): number
	return math.floor(x * 100.0 + 0.5) / 100.0
end

local function copy_table(v: any): any
	if type(v) ~= "table" then
		return v
	end
	local out = {}
	for k, item in pairs(v) do
		out[k] = copy_table(item)
	end
	return out
end

local function replace_table_contents(dst: any, src: any)
	if type(dst) ~= "table" or type(src) ~= "table" then
		return
	end
	for k in pairs(dst) do
		dst[k] = nil
	end
	for k, v in pairs(src) do
		dst[k] = copy_table(v)
	end
end

local function trunc_ascii(s: string, max_len: number): string
	if #s <= max_len then
		return s
	end
	if max_len <= 3 then
		return string.sub(s, 1, max_len)
	end
	return string.sub(s, 1, max_len - 3) .. "..."
end

local function build_rows(): { any }
	return {
		-- Main settings (11 rows)
		{ kind = "bool", key = "dev_hud_visible", alias = "hud_visible", label = "Dev HUD", on_txt = "ON", off_txt = "OFF" },
		{ kind = "speed", key = "slowmo_speed", alias = "timescale_factor", label = "Slow-Mo Speed" },
		{ kind = "enum", key = "slowmo_backend", label = "Slow-Mo Backend", options = { "timescale", "focus" } },
		{ kind = "bool", key = "slowmo_keep_on_action", label = "Keep Slow-Mo On Action", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool_vel", key = "preserve_velocity", label = "Return Velocity", on_txt = "KEEP", off_txt = "ZERO" },
		{ kind = "rw_speed", key = "rewind_speed_idx", label = "Rewind Speed" },
		{ kind = "enum", key = "rewind_anim_mode", label = "Rewind Anim Mode", options = { "kinematic_vel", "frozen" } },
		{ kind = "bool", key = "time_stop_freeze_world", label = "Freeze World On Stop", on_txt = "ON", off_txt = "OFF" },
		{ kind = "enum", key = "time_stop_mode", label = "Time Stop (world=dev)", options = { "all", "world_only" } },
		{ kind = "int", key = "bookmark_slot", label = "Bookmark Slot", min = 0, max = 9 },
		{ kind = "enum", key = "bookmark_in_veh_policy", label = "Bookmark Veh Policy", options = { "teleport_vehicle", "exit_vehicle" } },

		-- After Bookmark Restore (7 rows)
		{ kind = "header", label = "--- After Bookmark Restore ---" },
		{ kind = "bool", key = "bm_post_repair_vehicle", label = "Repair Vehicle Fully", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_heal_player", label = "Restore Player Health", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_clear_wanted", label = "Clear Wanted Level", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_refill_stamina", label = "Refill Stamina", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_refill_focus", label = "Refill Focus", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_extinguish_fire", label = "Extinguish Fire", on_txt = "ON", off_txt = "OFF" },
		{ kind = "bool", key = "bm_post_flip_upright", label = "Flip Vehicle Upright", on_txt = "ON", off_txt = "OFF" },

		-- Keybinds (14 rows)
		{ kind = "header", label = "--- Keybinds ---" },
		{ kind = "kb", action = "menu", field = "key_menu", label = "KB Menu" },
		{ kind = "kb", action = "freeze", field = "key_freeze", label = "KB Freeze" },
		{ kind = "kb", action = "slowmo", field = "key_slowmo", label = "KB Slow-Mo" },
		{ kind = "kb", action = "slowmo_down", field = "key_slowmo_down", label = "KB Slow-Mo -" },
		{ kind = "kb", action = "slowmo_up", field = "key_slowmo_up", label = "KB Slow-Mo +" },
		{ kind = "kb", action = "rewind", field = "key_rewind", label = "KB Rewind" },
		{ kind = "kb", action = "rewind_down", field = "key_speed_down", label = "KB Rewind -" },
		{ kind = "kb", action = "rewind_up", field = "key_speed_up", label = "KB Rewind +" },
		{ kind = "kb", action = "bm_save", field = "key_bm_save", label = "KB BM Save" },
		{ kind = "kb", action = "bm_restore", field = "key_bm_restore", label = "KB BM Restore" },
		{ kind = "kb", action = "vel_toggle", field = "key_vel_toggle", label = "KB Vel Toggle" },
		{ kind = "kb", action = "dev_hud", field = "key_dev_hud", label = "KB Dev HUD" },
		{ kind = "kb", action = "panic", field = "key_panic", label = "KB Panic" },
		{ kind = "kb", action = "shift", field = "key_shift", label = "KB Shift" },

		-- Gamepad (13 rows)
		{ kind = "header", label = "--- Gamepad ---" },
		{ kind = "pad", action = "menu", field = "pad_menu", label = "Pad Menu" },
		{ kind = "pad", action = "freeze", field = "pad_freeze", label = "Pad Freeze" },
		{ kind = "pad", action = "slowmo", field = "pad_slowmo", label = "Pad Slow-Mo" },
		{ kind = "pad", action = "slowmo_down", field = "pad_slowmo_down", label = "Pad Slow-Mo -" },
		{ kind = "pad", action = "slowmo_up", field = "pad_slowmo_up", label = "Pad Slow-Mo +" },
		{ kind = "pad", action = "rewind", field = "pad_rewind", label = "Pad Rewind" },
		{ kind = "pad", action = "rewind_down", field = "pad_speed_down", label = "Pad Rewind -" },
		{ kind = "pad", action = "rewind_up", field = "pad_speed_up", label = "Pad Rewind +" },
		{ kind = "pad", action = "bm_save", field = "pad_bm_save", label = "Pad BM Save" },
		{ kind = "pad", action = "bm_restore", field = "pad_bm_restore", label = "Pad BM Restore" },
		{ kind = "pad", action = "vel_toggle", field = "pad_vel_toggle", label = "Pad Vel Toggle" },
		{ kind = "pad", action = "dev_hud", field = "pad_dev_hud", label = "Pad Dev HUD" },
		{ kind = "pad", action = "panic", field = "pad_panic", label = "Pad Panic" },

		-- Config actions (3 rows)
		{ kind = "header", label = "--- Config ---" },
		{ kind = "action", id = "save", label = "Save Config" },
		{ kind = "action", id = "reload", label = "Reload Config" },
		{ kind = "action", id = "reset", label = "Reset Defaults" },
	}
end

local function is_selectable(row: any): boolean
	return row ~= nil and row.kind ~= "header"
end

-- Safe input reader helpers supporting mocked input_api or vise.input
local function read_key_down(inp: any, vk: number): boolean
	if inp == nil or vk <= 0 then
		return false
	end
	local fn = inp.is_key_down or inp.is_down
	if type(fn) ~= "function" then
		return false
	end
	local ok, res = pcall(fn, vk)
	return ok and res == true
end

local function read_key_pressed(inp: any, vk: number): boolean
	if inp == nil or vk <= 0 or type(inp.just_pressed) ~= "function" then
		return false
	end
	local ok, res = pcall(inp.just_pressed, vk)
	return ok and res == true
end

local function read_pad_connected(inp: any): boolean
	if inp == nil or type(inp.pad_connected) ~= "function" then
		return false
	end
	local ok, res = pcall(inp.pad_connected)
	return ok and res == true
end

local function read_pad_down(inp: any, btn: string): boolean
	if inp == nil or type(inp.pad_is_down) ~= "function" then
		return false
	end
	local ok, res = pcall(inp.pad_is_down, btn)
	return ok and res == true
end

local function read_pad_pressed(inp: any, btn: string): boolean
	if inp == nil or type(inp.pad_just_pressed) ~= "function" then
		return false
	end
	local ok, res = pcall(inp.pad_just_pressed, btn)
	return ok and res == true
end

local function fallback_normalize_vk(vk: number): number
	if type(vk) ~= "number" or vk ~= vk then
		return 0
	end
	local n = math.floor(vk)
	if n < 1 or n > 254 then
		return 0
	end
	return SIDE_MOD_MAP[n] or n
end

local function fallback_is_capturable_vk(vk: number): boolean
	if type(vk) ~= "number" or vk ~= vk then
		return false
	end
	local n = math.floor(vk)
	if n < 1 or n > 254 then
		return false
	end
	-- Skip mouse buttons, Esc, Win/Apps, IME, and ViceLuau's gamepad VK leak range (0xC3..0xD2)
	if n <= 0x06 or n == 0x1B or n == 0x5B or n == 0x5C or n == 0x5D or n == 0xE5 then
		return false
	end
	if n >= 0xC3 and n <= 0xD2 then
		return false
	end
	return true
end

function M.new(opts: any?)
	local o = opts or {}
	local keys_mod = o.keys or try_require("rewindvi_keys")
	local config_mod = o.config or try_require("rewindvi_config")
	local cfg = o.cfg
	if type(cfg) ~= "table" then
		if config_mod ~= nil and type(config_mod.reset_defaults) == "function" then
			cfg = config_mod.reset_defaults()
		else
			cfg = {}
		end
	end

	local self = setmetatable({
		cfg = cfg,
		keys = keys_mod,
		config = config_mod,
		on_change = o.on_change,
		on_save = o.on_save,
		on_reload = o.on_reload,
		on_reset = o.on_reset,
		on_draw_error = o.on_draw_error,
		storage_label = o.storage_label,
		rows = build_rows(),
		cursor = 1,
		scroll_top = 1,
		open_flag = false,
		destroyed = false,
		registered = false,
		dirty = false,
		status_msg = "",
		status_warn = false,
		reset_confirm_until_s = -1.0,
		open_skip_frames = 0,
		capture = nil :: any,
		_kb_conflicts = {} :: { [string]: { string } },
		_pad_conflicts = {} :: { [string]: { string } },
		_pad_overlaps = {} :: { [string]: { string } },
		_render_dirty = true,
		_render_last_s = -10.0,
		_r_prev_scroll = -1,
		_r_prev_cursor = -1,
		_r_prev_status = "",
		_r_title = "RewindVI Settings",
		_r_hint = "Up/Dn Move  Lt/Rt Adj  Enter Set  Del Clear  Esc Close",
		_r_store = "",
		_r_count = 0,
		_r_is_hdr = table.create(VISIBLE_ROWS, false),
		_r_sel = table.create(VISIBLE_ROWS, false),
		_r_label = table.create(VISIBLE_ROWS, ""),
		_r_val = table.create(VISIBLE_ROWS, ""),
		_r_warn = table.create(VISIBLE_ROWS, false),
		_prev = {
			up = false,
			down = false,
			left = false,
			right = false,
			enter = false,
			esc = false,
			del = false,
			x = false,
		},
		_rep_dir = "",
		_rep_next_s = 0.0,
		_last_err_log_s = -10.0,
		_close_grace_active = false,
		_close_grace_start_s = -1.0,
		_close_grace_min_s = -1.0,
		_close_grace_cap_s = -1.0,
		closed_by_cancel = false,
	}, M)

	self:_refresh_conflicts()

	if (o.auto_attach ~= false) and vise ~= nil and vise.ui ~= nil and type(vise.ui.on_hud) == "function" then
		self:attach()
	end
	return self
end

function M:_get_keys(): any
	if self.keys == nil then
		self.keys = try_require("rewindvi_keys")
	end
	return self.keys
end

function M:_get_storage_label(): string
	if type(self.storage_label) == "string" and #self.storage_label > 0 then
		return self.storage_label
	end
	if self.config ~= nil and type(self.config.get_storage_info) == "function" then
		local ok, lbl = pcall(self.config.get_storage_info)
		if ok and type(lbl) == "string" and #lbl > 0 then
			return lbl
		end
	end
	return DEFAULT_STORAGE_LABEL
end

function M:_vk_to_name(vk: any): string
	if type(vk) ~= "number" or vk <= 0 then
		return "None"
	end
	local km = self:_get_keys()
	if km ~= nil and type(km.vk_to_name) == "function" then
		local ok, name = pcall(km.vk_to_name, vk)
		if ok and type(name) == "string" and #name > 0 then
			return name
		end
	end
	return string.format("0x%02X", math.floor(vk))
end

function M:_normalize_vk(vk: number): number
	local km = self:_get_keys()
	if km ~= nil and type(km.normalize_vk) == "function" then
		local ok, nv = pcall(km.normalize_vk, vk)
		if ok and type(nv) == "number" then
			return nv
		end
	end
	return fallback_normalize_vk(vk)
end

function M:_is_capturable_vk(vk: number): boolean
	-- Always block gamepad virtual-key leak range (0xC3..0xD2) even if custom keys stub omits it
	if vk >= 0xC3 and vk <= 0xD2 then
		return false
	end
	local km = self:_get_keys()
	if km ~= nil and type(km.is_capturable_vk) == "function" then
		local ok, cap = pcall(km.is_capturable_vk, vk)
		if ok and type(cap) == "boolean" then
			return cap
		end
	end
	return fallback_is_capturable_vk(vk)
end

function M:_format_pad_combo(combo: any): string
	local km = self:_get_keys()
	if km ~= nil and type(km.format_pad_combo) == "function" then
		local ok, s = pcall(km.format_pad_combo, combo)
		if ok and type(s) == "string" and #s > 0 then
			return s
		end
	end
	if type(combo) == "table" and #combo > 0 then
		return table.concat(combo, "+")
	elseif type(combo) == "string" and #combo > 0 then
		return combo
	end
	return "None"
end

function M:_pad_buttons(): { string }
	local km = self:_get_keys()
	if km ~= nil and type(km.PAD_BUTTONS) == "table" and #km.PAD_BUTTONS > 0 then
		return km.PAD_BUTTONS
	end
	return DEFAULT_PAD_BUTTONS
end

function M:_refresh_conflicts()
	self._kb_conflicts = {}
	self._pad_conflicts = {}
	self._pad_overlaps = {}
	local km = self:_get_keys()
	if km == nil then
		return
	end
	if type(km.find_key_conflicts) == "function" then
		local ok, res = pcall(km.find_key_conflicts, self.cfg)
		if ok and type(res) == "table" then
			self._kb_conflicts = res
		end
	end
	if type(km.find_pad_conflicts) == "function" then
		local ok, res = pcall(km.find_pad_conflicts, self.cfg)
		if ok and type(res) == "table" then
			self._pad_conflicts = res
		end
	end
	if type(km.find_pad_overlaps) == "function" then
		local ok, res = pcall(km.find_pad_overlaps, self.cfg)
		if ok and type(res) == "table" then
			self._pad_overlaps = res
		end
	end
end

function M:_emit_change(key: string, value: any)
	if type(self.on_change) == "function" then
		pcall(self.on_change, key, value)
	end
end

function M:_save_now(): boolean
	local ok_save = false
	if type(self.on_save) == "function" then
		local ok, res = pcall(self.on_save, self.cfg)
		ok_save = ok and res ~= false
	elseif self.config ~= nil and type(self.config.save) == "function" then
		local ok, res = pcall(self.config.save, self.cfg, self:_get_keys())
		ok_save = ok and res == true
	end
	if ok_save then
		self.dirty = false
	end
	return ok_save
end

function M:_ensure_visible()
	if self.cursor < self.scroll_top then
		self.scroll_top = self.cursor
	elseif self.cursor >= self.scroll_top + VISIBLE_ROWS then
		self.scroll_top = self.cursor - VISIBLE_ROWS + 1
	end
	local max_top = math.max(1, #self.rows - VISIBLE_ROWS + 1)
	if self.scroll_top < 1 then
		self.scroll_top = 1
	elseif self.scroll_top > max_top then
		self.scroll_top = max_top
	end
end

function M:_move_cursor(delta: number)
	local n = #self.rows
	if n == 0 then
		return
	end
	local idx = self.cursor
	for _ = 1, n do
		idx += delta
		if idx < 1 then
			idx = n
		elseif idx > n then
			idx = 1
		end
		if is_selectable(self.rows[idx]) then
			self.cursor = idx
			self:_ensure_visible()
			self.reset_confirm_until_s = -1.0
			return
		end
	end
end

function M:_format_row_value(row: any): (string, boolean)
	local k = row.kind
	local cfg = self.cfg
	if k == "bool" or k == "bool_vel" then
		local val = cfg[row.key] == true
		return if val then row.on_txt else row.off_txt, false
	elseif k == "speed" then
		local raw_v: any = cfg.slowmo_speed
		local v = if type(raw_v) == "number" then raw_v else 0.30
		return string.format("%.2fx", v), false
	elseif k == "rw_speed" then
		local speeds = cfg.rewind_speeds
		local raw_idx: any = cfg.rewind_speed_idx
		local idx = if type(raw_idx) == "number" then math.floor(raw_idx) else 2
		if type(speeds) == "table" and #speeds > 0 then
			if idx < 1 or idx > #speeds then
				idx = 1
			end
			return string.format("%.1fx", speeds[idx]), false
		end
		return "1.0x", false
	elseif k == "int" then
		local raw_v: any = cfg[row.key]
		local v = if type(raw_v) == "number" then math.floor(raw_v) else 0
		return "#" .. tostring(v), false
	elseif k == "enum" then
		return tostring(cfg[row.key] or row.options[1]), false
	elseif k == "kb" then
		if self.capture ~= nil and self.capture.mode == "kb" and self.capture.field == row.field then
			return "[press key]", true
		end
		local txt = self:_vk_to_name(cfg[row.field])
		local c = self._kb_conflicts[row.action]
		if type(c) == "table" and #c > 0 then
			return txt .. " [!]", true
		end
		return txt, false
	elseif k == "pad" then
		if self.capture ~= nil and self.capture.mode == "pad" and self.capture.field == row.field then
			if #self.capture.captured > 0 then
				return "[" .. self:_format_pad_combo(self.capture.captured) .. "]", true
			end
			return "[press pad]", true
		end
		local txt = self:_format_pad_combo(cfg[row.field])
		local c = self._pad_conflicts[row.action]
		if type(c) == "table" and #c > 0 then
			return txt .. " [!]", true
		end
		local ov = self._pad_overlaps[row.action]
		if type(ov) == "table" and #ov > 0 then
			return txt .. " [~]", true
		end
		return txt, false
	elseif k == "action" then
		if row.id == "reset" and self.reset_confirm_until_s > 0 then
			return "[CONFIRM]", true
		end
		return "[Enter]", false
	end
	return "", false
end

function M:_adjust_row(row: any, delta: number)
	local k = row.kind
	local cfg = self.cfg
	if k == "bool" then
		local nv = not (cfg[row.key] == true)
		cfg[row.key] = nv
		if row.alias ~= nil then
			cfg[row.alias] = nv
		end
		self.dirty = true
		self:_emit_change(row.key, nv)
		self:set_status(row.label .. ": " .. (nv and row.on_txt or row.off_txt), false)
	elseif k == "bool_vel" then
		local nv = not (cfg.preserve_velocity == true)
		cfg.preserve_velocity = nv
		cfg.bookmark_mode = if nv then "kinetic" else "static"
		self.dirty = true
		self:_emit_change("preserve_velocity", nv)
		self:set_status("Return Velocity: " .. (nv and "KEEP" or "ZERO"), false)
	elseif k == "speed" then
		local raw_step: any = cfg.slowmo_speed_step
		local raw_cur: any = cfg.slowmo_speed
		local step = if type(raw_step) == "number" then raw_step else 0.05
		local cur = if type(raw_cur) == "number" then raw_cur else 0.30
		local nv = cur + delta * step
		if nv < 0.05 then nv = 0.05 end
		if nv > 1.00 then nv = 1.00 end
		nv = round2(nv)
		cfg.slowmo_speed = nv
		cfg.timescale_factor = nv
		self.dirty = true
		self:_emit_change("slowmo_speed", nv)
		self:set_status(string.format("Slow-Mo Speed: %.2fx", nv), false)
	elseif k == "rw_speed" then
		local speeds = cfg.rewind_speeds
		if type(speeds) ~= "table" or #speeds == 0 then
			return
		end
		local raw_idx: any = cfg.rewind_speed_idx
		local idx = if type(raw_idx) == "number" then math.floor(raw_idx) else 2
		idx += delta
		if idx < 1 then idx = #speeds end
		if idx > #speeds then idx = 1 end
		cfg.rewind_speed_idx = idx
		self.dirty = true
		self:_emit_change("rewind_speed_idx", idx)
		self:set_status(string.format("Rewind Speed: %.1fx", speeds[idx]), false)
	elseif k == "int" then
		local raw_cur: any = cfg[row.key]
		local cur = if type(raw_cur) == "number" then math.floor(raw_cur) else row.min
		local nv = cur + delta
		if nv < row.min then nv = row.max end
		if nv > row.max then nv = row.min end
		cfg[row.key] = nv
		self.dirty = true
		self:_emit_change(row.key, nv)
		self:set_status(row.label .. ": #" .. tostring(nv), false)
	elseif k == "enum" then
		local opts = row.options
		local cur_idx = 1
		for i = 1, #opts do
			if cfg[row.key] == opts[i] then
				cur_idx = i
				break
			end
		end
		cur_idx += delta
		if cur_idx < 1 then cur_idx = #opts end
		if cur_idx > #opts then cur_idx = 1 end
		local nv = opts[cur_idx]
		cfg[row.key] = nv
		self.dirty = true
		self:_emit_change(row.key, nv)
		self:set_status(row.label .. ": " .. tostring(nv), false)
	end
end

function M:_start_capture(row: any, t_now: number)
	if row.kind == "kb" then
		self.capture = {
			mode = "kb",
			action = row.action,
			field = row.field,
			label = row.label,
			start_s = t_now,
			deadline_s = t_now + CAPTURE_TIMEOUT_S,
			waiting_release = true,
			skip_frames = 1,
			prev_down = {},
		}
		self:set_status("Press key (ESC cancel)...", true)
	elseif row.kind == "pad" then
		self.capture = {
			mode = "pad",
			action = row.action,
			field = row.field,
			label = row.label,
			start_s = t_now,
			deadline_s = t_now + CAPTURE_TIMEOUT_S,
			waiting_release = true,
			skip_frames = 1,
			captured = {},
			seen = {},
		}
		self:set_status("Press pad combo (ESC cancel)...", true)
	end
end

function M:_clear_bind(row: any)
	local cfg = self.cfg
	if row.kind == "kb" then
		if row.action == "menu" then
			local pm = cfg.pad_menu
			if type(pm) ~= "table" or #pm == 0 then
				self:set_status("Need menu bind (KB or Pad)", true)
				return
			end
		elseif row.action == "panic" then
			local pp = cfg.pad_panic
			if type(pp) ~= "table" or #pp == 0 then
				self:set_status("Need panic bind (KB or Pad)", true)
				return
			end
		end
		cfg[row.field] = 0
		self:_refresh_conflicts()
		local saved = self:_save_now()
		self:_emit_change(row.field, 0)
		self:set_status("Cleared " .. row.label .. (saved and " (saved)" or " (save FAILED!)"), not saved)
	elseif row.kind == "pad" then
		if row.action == "menu" and (type(cfg.key_menu) ~= "number" or cfg.key_menu <= 0) then
			self:set_status("Need menu bind (KB or Pad)", true)
			return
		elseif row.action == "panic" and (type(cfg.key_panic) ~= "number" or cfg.key_panic <= 0) then
			self:set_status("Need panic bind (KB or Pad)", true)
			return
		end
		cfg[row.field] = {}
		self:_refresh_conflicts()
		local saved = self:_save_now()
		self:_emit_change(row.field, {})
		self:set_status("Cleared " .. row.label .. (saved and " (saved)" or " (save FAILED!)"), not saved)
	end
end

function M:_activate_row(row: any, t_now: number)
	local k = row.kind
	if k == "bool" or k == "bool_vel" or k == "enum" or k == "rw_speed" or k == "int" then
		self:_adjust_row(row, 1)
	elseif k == "speed" then
		self:_adjust_row(row, 1)
	elseif k == "kb" or k == "pad" then
		self:_start_capture(row, t_now)
	elseif k == "action" then
		if row.id == "save" then
			local saved = self:_save_now()
			self:set_status(saved and "Saved" or "Save FAILED!", not saved)
		elseif row.id == "reload" then
			local loaded: any = nil
			local ok_load = false
			if type(self.on_reload) == "function" then
				local ok, r1, r2 = pcall(self.on_reload)
				if ok and r1 ~= false then
					ok_load = true
					loaded = if type(r2) == "table" then r2 elseif type(r1) == "table" then r1 else nil
				end
			elseif self.config ~= nil and type(self.config.load) == "function" then
				local ok, r = pcall(self.config.load, self:_get_keys())
				if ok and type(r) == "table" then
					ok_load = true
					loaded = r
				end
			end
			if ok_load then
				if loaded ~= nil and loaded ~= self.cfg then
					if self.config ~= nil and type(self.config.sanitize) == "function" then
						local ok_san, clean = pcall(self.config.sanitize, loaded, self:_get_keys())
						if ok_san and type(clean) == "table" then
							loaded = clean
						end
					end
					replace_table_contents(self.cfg, loaded)
				end
				self.dirty = false
				self:_refresh_conflicts()
				self:_emit_change("__reload__", self.cfg)
				self:set_status("Reloaded", false)
			else
				self:set_status("Reload FAILED!", true)
			end
		elseif row.id == "reset" then
			if t_now < self.reset_confirm_until_s then
				self.reset_confirm_until_s = -1.0
				local defaults: any = nil
				if type(self.on_reset) == "function" then
					local ok, r1, r2 = pcall(self.on_reset)
					if ok and r1 ~= false then
						defaults = if type(r2) == "table" then r2 elseif type(r1) == "table" then r1 else nil
					end
				elseif self.config ~= nil and type(self.config.reset_defaults) == "function" then
					local ok, r = pcall(self.config.reset_defaults)
					if ok and type(r) == "table" then
						defaults = r
					end
				end
				if defaults ~= nil and defaults ~= self.cfg then
					if self.config ~= nil and type(self.config.sanitize) == "function" then
						local ok_san, clean = pcall(self.config.sanitize, defaults, self:_get_keys())
						if ok_san and type(clean) == "table" then
							defaults = clean
						end
					end
					replace_table_contents(self.cfg, defaults)
				end
				self:_refresh_conflicts()
				self:_emit_change("__reset__", self.cfg)
				local saved = self:_save_now()
				self:set_status(saved and "Defaults restored" or "Defaults restored (save FAILED!)", not saved)
			else
				self.reset_confirm_until_s = t_now + RESET_CONFIRM_S
				self:set_status("Press Enter/A again to reset", true)
			end
		end
	end
end

function M:_tick_capture(t_now: number, inp: any, pad_on: boolean, esc_edge: boolean)
	local cap = self.capture
	if cap == nil then
		return
	end
	if t_now >= cap.deadline_s or (type(cap.start_s) == "number" and t_now < cap.start_s) then
		self.capture = nil
		self:set_status("Capture timed out", true)
		return
	end
	if esc_edge then
		self.capture = nil
		self:set_status("Capture canceled", false)
		return
	end

	if cap.waiting_release then
		if cap.skip_frames > 0 then
			cap.skip_frames -= 1
			return
		end
		local enter_down = read_key_down(inp, VK_ENTER)
		local a_down = pad_on and read_pad_down(inp, "A")
		if enter_down or a_down then
			return
		end
		cap.waiting_release = false
		if cap.mode == "kb" then
			-- Snapshot already-held keys so we only bind a fresh press
			for vk = 1, 254 do
				if self:_is_capturable_vk(vk) and read_key_down(inp, vk) then
					cap.prev_down[vk] = true
				end
			end
		end
		return
	end

	if cap.mode == "kb" then
		for vk = 1, 254 do
			if self:_is_capturable_vk(vk) then
				local down = read_key_down(inp, vk)
				local pressed = read_key_pressed(inp, vk)
				local was_down = cap.prev_down[vk] == true
				cap.prev_down[vk] = down
				if pressed or (down and not was_down) then
					local norm = self:_normalize_vk(vk)
					if norm > 0 and self:_is_capturable_vk(norm) then
						self.cfg[cap.field] = norm
						self:_refresh_conflicts()
						local saved = self:_save_now()
						self:_emit_change(cap.field, norm)
						local conflicts = self._kb_conflicts[cap.action]
						local kname = self:_vk_to_name(norm)
						self.capture = nil
						if type(conflicts) == "table" and #conflicts > 0 then
							local msg = "Conflict: also " .. table.concat(conflicts, ", ")
							if not saved then msg ..= " (save FAILED!)" end
							self:set_status(msg, true)
						else
							self:set_status("Bound " .. kname .. (saved and " (saved)" or " (save FAILED!)"), not saved)
						end
						return
					end
				end
			end
		end
	elseif cap.mode == "pad" then
		if not pad_on then
			return
		end
		local buttons = self:_pad_buttons()
		local any_down = false
		for i = 1, #buttons do
			local btn = buttons[i]
			if read_pad_down(inp, btn) then
				any_down = true
				if #cap.captured < 3 and not cap.seen[btn] then
					cap.seen[btn] = true
					cap.captured[#cap.captured + 1] = btn
					self:set_status("Combo: " .. self:_format_pad_combo(cap.captured) .. " (release)", true)
				end
			end
		end
		if #cap.captured > 0 and not any_down then
			local combo = copy_table(cap.captured)
			self.cfg[cap.field] = combo
			self:_refresh_conflicts()
			local saved = self:_save_now()
			self:_emit_change(cap.field, combo)
			local conflicts = self._pad_conflicts[cap.action]
			local overlaps = self._pad_overlaps[cap.action]
			local cstr = self:_format_pad_combo(combo)
			self.capture = nil
			if type(conflicts) == "table" and #conflicts > 0 then
				local msg = "Conflict: also " .. table.concat(conflicts, ", ")
				if not saved then msg ..= " (save FAILED!)" end
				self:set_status(msg, true)
			elseif type(overlaps) == "table" and #overlaps > 0 then
				local msg = "Overlap: also " .. table.concat(overlaps, ", ")
				if not saved then msg ..= " (save FAILED!)" end
				self:set_status(msg, true)
			else
				self:set_status("Bound " .. cstr .. (saved and " (saved)" or " (save FAILED!)"), not saved)
			end
		end
	end
end

function M:attach(): boolean
	if self.registered or self.destroyed then
		return false
	end
	if vise == nil or vise.ui == nil or type(vise.ui.on_hud) ~= "function" then
		return false
	end
	self.registered = true
	vise.ui.on_hud(function()
		if self.destroyed or not self.open_flag then
			return
		end
		local ok, err = pcall(self.draw, self)
		if not ok then
			if type(self.on_draw_error) == "function" then
				pcall(self.on_draw_error, err)
			end
			if vise ~= nil and type(vise.log) == "function" then
				local t = now_s()
				if t < self._last_err_log_s or (t - self._last_err_log_s) >= ERR_LOG_INTERVAL_S then
					self._last_err_log_s = t
					pcall(vise.log, "[RewindVI][Menu] draw error: " .. tostring(err))
				end
			end
		end
	end)
	return true
end

function M:is_open(): boolean
	return self.open_flag and not self.destroyed
end

function M:is_capturing(): boolean
	return self.capture ~= nil
end

function M:set_status(msg: string, warn: boolean?)
	self.status_msg = trunc_ascii(tostring(msg or ""), 54)
	self.status_warn = warn == true
	self._render_dirty = true
end

function M:_rebuild_render_cache(t_now: number)
	local total_rows = #self.rows
	local has_above = self.scroll_top > 1
	local has_below = (self.scroll_top + VISIBLE_ROWS - 1) < total_rows
	if has_above and has_below then
		self._r_title = "RewindVI Settings [^v]"
	elseif has_above then
		self._r_title = "RewindVI Settings [^]"
	elseif has_below then
		self._r_title = "RewindVI Settings [v]"
	else
		self._r_title = "RewindVI Settings"
	end
	self._r_store = trunc_ascii("Store: " .. self:_get_storage_label(), 54)

	local last_idx = math.min(total_rows, self.scroll_top + VISIBLE_ROWS - 1)
	local slot = 0
	for i = self.scroll_top, last_idx do
		slot += 1
		local row = self.rows[i]
		if row.kind == "header" then
			self._r_is_hdr[slot] = true
			self._r_sel[slot] = false
			self._r_label[slot] = row.label
			self._r_val[slot] = ""
			self._r_warn[slot] = false
		else
			local selected = (i == self.cursor)
			local val_txt, val_warn = self:_format_row_value(row)
			self._r_is_hdr[slot] = false
			self._r_sel[slot] = selected
			self._r_label[slot] = (if selected then "> " else "  ") .. row.label
			self._r_val[slot] = trunc_ascii(val_txt, 24)
			self._r_warn[slot] = val_warn
		end
	end
	self._r_count = slot
	self._r_prev_scroll = self.scroll_top
	self._r_prev_cursor = self.cursor
	self._r_prev_status = self.status_msg
	self._render_dirty = false
	self._render_last_s = t_now
end

function M:open()
	if self.destroyed then
		return
	end
	self.open_flag = true
	self.capture = nil
	self.closed_by_cancel = false
	self:clear_close_grace()
	self.reset_confirm_until_s = -1.0
	self.open_skip_frames = 2
	self._rep_dir = ""
	self._rep_next_s = 0.0
	-- Seed edge latches true so keys held on open never fire an unintended action
	self._prev.up = true
	self._prev.down = true
	self._prev.left = true
	self._prev.right = true
	self._prev.enter = true
	self._prev.esc = true
	self._prev.del = true
	self._prev.x = true
	self:_refresh_conflicts()
	self:_ensure_visible()
	self._render_dirty = true
end

function M:close()
	local was_dirty = self.dirty
	self.open_flag = false
	self.capture = nil
	self.reset_confirm_until_s = -1.0
	self._rep_dir = ""
	if was_dirty and not self.destroyed then
		local saved = self:_save_now()
		if not saved then
			self:set_status("Save FAILED!", true)
		end
	end
end

-- Force-close without disk IO (safe during panic, tick error recovery, or unload).
function M:force_close()
	self.open_flag = false
	self.capture = nil
	self.closed_by_cancel = false
	self:clear_close_grace()
	self.reset_confirm_until_s = -1.0
	self._rep_dir = ""
end

-- Hold control blocking briefly after menu close so Esc/Backspace/B/toggle keys never leak into the game.
function M:arm_close_grace(t_now: number?)
	local t = if type(t_now) == "number" then t_now else now_s()
	self._close_grace_active = true
	self._close_grace_start_s = t
	self._close_grace_min_s = t + CLOSE_GRACE_MIN_S
	self._close_grace_cap_s = t + CLOSE_GRACE_MAX_S
end

function M:clear_close_grace()
	self._close_grace_active = false
	self._close_grace_start_s = -1.0
	self._close_grace_min_s = -1.0
	self._close_grace_cap_s = -1.0
end

-- True while game controls must remain blocked (either menu is open OR close-edge grace is active).
-- Grace ends once min window elapsed AND close keys released, OR at hard CLOSE_GRACE_MAX_S cap.
function M:should_block_controls(t_now: number?, close_held: boolean?): boolean
	if self.destroyed then
		self:clear_close_grace()
		return false
	end
	if self.open_flag then
		return true
	end
	if not self._close_grace_active then
		return false
	end
	local t = if type(t_now) == "number" then t_now else now_s()
	if t < self._close_grace_start_s or t >= self._close_grace_cap_s then
		self:clear_close_grace()
		return false
	end
	if t >= self._close_grace_min_s and close_held ~= true then
		self:clear_close_grace()
		return false
	end
	return true
end

function M:toggle(): boolean
	if self.open_flag then
		self:close()
	else
		self:open()
	end
	return self.open_flag
end

-- Call from RewindVI.luau ONLY while menu is open.
function M:tick(t_now: number?, input_api: any?)
	if self.destroyed or not self.open_flag then
		return
	end
	local t = if type(t_now) == "number" then t_now else now_s()
	local inp = input_api or (vise ~= nil and vise.input or nil)
	if inp == nil then
		return
	end

	if self.reset_confirm_until_s > 0 and t >= self.reset_confirm_until_s then
		self.reset_confirm_until_s = -1.0
	end

	local pad_on = read_pad_connected(inp)
	local up_d = read_key_down(inp, VK_UP) or (pad_on and read_pad_down(inp, "UP"))
	local dn_d = read_key_down(inp, VK_DOWN) or (pad_on and read_pad_down(inp, "DOWN"))
	local lt_d = read_key_down(inp, VK_LEFT) or (pad_on and read_pad_down(inp, "LEFT"))
	local rt_d = read_key_down(inp, VK_RIGHT) or (pad_on and read_pad_down(inp, "RIGHT"))
	local en_d = read_key_down(inp, VK_ENTER) or (pad_on and read_pad_down(inp, "A"))
	local es_d = read_key_down(inp, VK_ESC) or read_key_down(inp, VK_BACK) or (pad_on and read_pad_down(inp, "B"))
	local dl_d = read_key_down(inp, VK_DELETE)
	local x_d = pad_on and read_pad_down(inp, "X")

	local up_p = read_key_pressed(inp, VK_UP) or (pad_on and read_pad_pressed(inp, "UP"))
	local dn_p = read_key_pressed(inp, VK_DOWN) or (pad_on and read_pad_pressed(inp, "DOWN"))
	local lt_p = read_key_pressed(inp, VK_LEFT) or (pad_on and read_pad_pressed(inp, "LEFT"))
	local rt_p = read_key_pressed(inp, VK_RIGHT) or (pad_on and read_pad_pressed(inp, "RIGHT"))
	local en_p = read_key_pressed(inp, VK_ENTER) or (pad_on and read_pad_pressed(inp, "A"))
	local es_p = read_key_pressed(inp, VK_ESC) or read_key_pressed(inp, VK_BACK) or (pad_on and read_pad_pressed(inp, "B"))
	local dl_p = read_key_pressed(inp, VK_DELETE)
	local x_p = pad_on and read_pad_pressed(inp, "X")

	local prev = self._prev
	local up_edge = up_p or (up_d and not prev.up)
	local dn_edge = dn_p or (dn_d and not prev.down)
	local lt_edge = lt_p or (lt_d and not prev.left)
	local rt_edge = rt_p or (rt_d and not prev.right)
	local en_edge = en_p or (en_d and not prev.enter)
	local es_edge = es_p or (es_d and not prev.esc)
	local dl_edge = dl_p or (dl_d and not prev.del)
	local x_edge = x_p or (x_d and not prev.x)

	prev.up = up_d
	prev.down = dn_d
	prev.left = lt_d
	prev.right = rt_d
	prev.enter = en_d
	prev.esc = es_d
	prev.del = dl_d
	prev.x = x_d

	if self.open_skip_frames > 0 then
		self.open_skip_frames -= 1
		return
	end

	-- Active key/pad bind capture consumes all menu input until done/canceled
	if self.capture ~= nil then
		self:_tick_capture(t, inp, pad_on, es_edge)
		return
	end

	if es_edge then
		self.closed_by_cancel = true
		self:close()
		return
	end

	-- Hold-repeat for Up/Down/Left/Right
	local dir = ""
	if up_d then
		dir = "up"
	elseif dn_d then
		dir = "down"
	elseif lt_d then
		dir = "left"
	elseif rt_d then
		dir = "right"
	end

	local fire_up = up_edge
	local fire_dn = dn_edge
	local fire_lt = lt_edge
	local fire_rt = rt_edge

	if dir ~= "" then
		if dir ~= self._rep_dir then
			self._rep_dir = dir
			self._rep_next_s = t + REPEAT_DELAY_S
		elseif t >= self._rep_next_s then
			self._rep_next_s = t + REPEAT_RATE_S
			if dir == "up" then fire_up = true
			elseif dir == "down" then fire_dn = true
			elseif dir == "left" then fire_lt = true
			elseif dir == "right" then fire_rt = true
			end
		end
	else
		self._rep_dir = ""
	end

	if fire_up then
		self:_move_cursor(-1)
		self._render_dirty = true
	elseif fire_dn then
		self:_move_cursor(1)
		self._render_dirty = true
	end

	local row = self.rows[self.cursor]
	if row == nil or not is_selectable(row) then
		return
	end

	if fire_lt then
		self:_adjust_row(row, -1)
		self._render_dirty = true
	elseif fire_rt then
		self:_adjust_row(row, 1)
		self._render_dirty = true
	elseif en_edge then
		self:_activate_row(row, t)
		self._render_dirty = true
	elseif dl_edge or x_edge then
		if row.kind == "kb" or row.kind == "pad" then
			self:_clear_bind(row)
			self._render_dirty = true
		end
	end
end

function M:draw()
	if self.destroyed or not self.open_flag then
		return
	end
	if vise == nil or vise.ui == nil then
		return
	end
	local ui = vise.ui
	if type(ui.draw_rect) ~= "function" or type(ui.draw_text) ~= "function" then
		return
	end

	-- Format all visible rows into reused cache BEFORE drawing background box,
	-- so an error (e.g. OOM) never leaves an empty orphan black rectangle on screen
	-- and steady-state frames do zero string/table allocations.
	local t_now = now_s()
	if self._render_dirty
		or self.capture ~= nil
		or self.scroll_top ~= self._r_prev_scroll
		or self.cursor ~= self._r_prev_cursor
		or self.status_msg ~= self._r_prev_status
		or t_now < self._render_last_s
		or (t_now - self._render_last_s) >= RENDER_REFRESH_S
	then
		self:_rebuild_render_cache(t_now)
	end

	local list_h = VISIBLE_ROWS * ROW_H
	local box_h = PAD_Y + TITLE_H + HINT_H + 5 + list_h + 9 + FOOTER_STORAGE_H + FOOTER_STATUS_H + PAD_Y

	-- Plain unstyled dark panel + 1px plain gray border
	ui.draw_rect(BOX_X, BOX_Y, BOX_W, box_h, 0.0, 0.0, 0.0, 0.82)
	if type(ui.draw_rect_outline) == "function" then
		ui.draw_rect_outline(BOX_X, BOX_Y, BOX_W, box_h, 0.5, 0.5, 0.5, 0.80)
	end

	local tx = BOX_X + PAD_X
	local cy = BOX_Y + PAD_Y

	-- Header with cached ASCII overflow markers (^ / v)
	ui.draw_text(tx, cy, self._r_title, 1.0, 1.0, 1.0, 1.0)
	cy += TITLE_H
	ui.draw_text(tx, cy, self._r_hint, 0.72, 0.72, 0.72, 0.92)
	cy += HINT_H

	-- Thin plain gray divider
	ui.draw_rect(BOX_X + 1, cy + 2, BOX_W - 2, 1, 0.5, 0.5, 0.5, 0.60)
	cy += 5

	-- Scroll window (14 rows x 20 px) from pre-formatted cache
	for slot = 1, self._r_count do
		if self._r_is_hdr[slot] then
			ui.draw_text(tx, cy + 2, self._r_label[slot], 0.70, 0.70, 0.70, 0.95)
		else
			local selected = self._r_sel[slot]
			if selected then
				ui.draw_rect(BOX_X + 2, cy, BOX_W - 4, ROW_H, 1.0, 1.0, 1.0, 0.16)
			end
			local lr = if selected then 1.0 else 0.88
			ui.draw_text(tx, cy + 2, self._r_label[slot], lr, lr, lr, 1.0)
			local val_warn = self._r_warn[slot]
			local vr = if val_warn then 1.0 elseif selected then 1.0 else 0.84
			local vg = if val_warn then 0.85 elseif selected then 1.0 else 0.84
			local vb = if val_warn then 0.45 elseif selected then 1.0 else 0.84
			ui.draw_text(BOX_X + 240, cy + 2, self._r_val[slot], vr, vg, vb, 1.0)
		end
		cy += ROW_H
	end

	-- Advance past empty slots if list shorter than VISIBLE_ROWS
	cy = BOX_Y + PAD_Y + TITLE_H + HINT_H + 5 + list_h + 4
	ui.draw_rect(BOX_X + 1, cy, BOX_W - 2, 1, 0.5, 0.5, 0.5, 0.60)
	cy += 5

	-- Honest storage footer + status/conflict line
	ui.draw_text(tx, cy, self._r_store, 0.66, 0.66, 0.66, 0.90)
	cy += FOOTER_STORAGE_H
	if self.status_msg ~= "" then
		local sr = if self.status_warn then 1.0 else 0.85
		local sg = if self.status_warn then 0.85 else 0.85
		local sb = if self.status_warn then 0.45 else 0.85
		ui.draw_text(tx, cy, self.status_msg, sr, sg, sb, 0.98)
	end
end

function M:destroy()
	self.destroyed = true
	self.open_flag = false
	self.capture = nil
	self.closed_by_cancel = false
	self:clear_close_grace()
	self.reset_confirm_until_s = -1.0
	self.status_msg = ""
end

return M
