--!nonstrict
-- rewindvi_ini.luau — Pure Luau round-trip INI parser & serializer matching the RewindVI.ini schema.
-- Zero vise dependency; safe to require offline in tools\bin\luau.exe.

local M = {}

local UTF8_BOM = "\239\187\191"

local KEYBIND_FIELDS = {
	{ ini = "menu", cfg = "key_menu", action = "menu" },
	{ ini = "freeze", cfg = "key_freeze", action = "freeze" },
	{ ini = "slowmo", cfg = "key_slowmo", action = "slowmo" },
	{ ini = "slowmo_down", cfg = "key_slowmo_down", action = "slowmo_down" },
	{ ini = "slowmo_up", cfg = "key_slowmo_up", action = "slowmo_up" },
	{ ini = "rewind", cfg = "key_rewind", action = "rewind" },
	{ ini = "rewind_down", cfg = "key_speed_down", action = "rewind_down", alias = "speed_down" },
	{ ini = "rewind_up", cfg = "key_speed_up", action = "rewind_up", alias = "speed_up" },
	{ ini = "bm_save", cfg = "key_bm_save", action = "bm_save" },
	{ ini = "bm_restore", cfg = "key_bm_restore", action = "bm_restore" },
	{ ini = "vel_toggle", cfg = "key_vel_toggle", action = "vel_toggle" },
	{ ini = "dev_hud", cfg = "key_dev_hud", action = "dev_hud" },
	{ ini = "panic", cfg = "key_panic", action = "panic" },
	{ ini = "shift", cfg = "key_shift", action = "shift" },
}

local GAMEPAD_FIELDS = {
	{ ini = "menu", cfg = "pad_menu" },
	{ ini = "freeze", cfg = "pad_freeze" },
	{ ini = "slowmo", cfg = "pad_slowmo" },
	{ ini = "slowmo_down", cfg = "pad_slowmo_down" },
	{ ini = "slowmo_up", cfg = "pad_slowmo_up" },
	{ ini = "rewind", cfg = "pad_rewind" },
	{ ini = "rewind_down", cfg = "pad_speed_down", alias = "speed_down" },
	{ ini = "rewind_up", cfg = "pad_speed_up", alias = "speed_up" },
	{ ini = "bm_save", cfg = "pad_bm_save" },
	{ ini = "bm_restore", cfg = "pad_bm_restore" },
	{ ini = "vel_toggle", cfg = "pad_vel_toggle" },
	{ ini = "dev_hud", cfg = "pad_dev_hud" },
	{ ini = "panic", cfg = "pad_panic" },
}

local function trim(s: string): string
	local res = string.match(s, "^%s*(.-)%s*$")
	return res or ""
end

local function is_finite_num(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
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

-- Strip an unquoted inline comment (`;` or `#` at start of value or preceded by whitespace).
-- Quoted values ("..." or '...') preserve comment characters and internal whitespace.
local function parse_value_text(raw: string): (string, boolean)
	local s = trim(raw)
	if s == "" then
		return "", true
	end
	local first = string.sub(s, 1, 1)
	if first == '"' or first == "'" then
		local q = first
		local buf = {}
		local i = 2
		local closed = false
		while i <= #s do
			local ch = string.sub(s, i, i)
			if ch == "\\" and q == '"' and i < #s then
				i += 1
				buf[#buf + 1] = string.sub(s, i, i)
			elseif ch == q then
				closed = true
				local rest = trim(string.sub(s, i + 1))
				if rest ~= "" and string.sub(rest, 1, 1) ~= ";" and string.sub(rest, 1, 1) ~= "#" then
					return table.concat(buf), false
				end
				break
			else
				buf[#buf + 1] = ch
			end
			i += 1
		end
		if not closed then
			return s, false
		end
		return table.concat(buf), true
	end
	if first == ";" or first == "#" then
		return "", true
	end
	local cut_idx: number? = nil
	local prev_ws = false
	for i = 1, #s do
		local ch = string.sub(s, i, i)
		if (ch == ";" or ch == "#") and prev_ws then
			cut_idx = i
			break
		end
		prev_ws = (ch == " " or ch == "\t")
	end
	if cut_idx ~= nil then
		s = trim(string.sub(s, 1, cut_idx - 1))
	end
	return s, true
end

-- Parse an INI document into { sections = { [lower_sec] = { [lower_key] = raw_val } }, errors = { string } }.
-- Never throws; strips UTF-8 BOM, supports \r\n/\n/\r, ;/# comments, and preserves unknown sections/keys.
function M.parse(text: any): { sections: { [string]: { [string]: string } }, errors: { string } }
	local sections: { [string]: { [string]: string } } = {}
	local errors: { string } = {}
	if type(text) ~= "string" then
		errors[#errors + 1] = "INI input is not a string"
		return { sections = sections, errors = errors }
	end

	local src = text
	if #src >= 3 and string.sub(src, 1, 3) == UTF8_BOM then
		src = string.sub(src, 4)
	end
	-- Normalize CRLF and lone CR to LF.
	src = string.gsub(src, "\r\n", "\n")
	src = string.gsub(src, "\r", "\n")

	local current_sec: string? = nil
	local line_no = 0
	local pos = 1
	local total = #src
	while true do
		local nl = string.find(src, "\n", pos, true)
		local raw_line: string
		if nl == nil then
			raw_line = string.sub(src, pos)
		else
			raw_line = string.sub(src, pos, nl - 1)
		end
		line_no += 1

		local line = trim(raw_line)
		if line ~= "" then
			local first = string.sub(line, 1, 1)
			if first == ";" or first == "#" then
				-- comment line
			elseif first == "[" then
				local close_idx = string.find(line, "]", 2, true)
				if close_idx == nil then
					errors[#errors + 1] = string.format("line %d: malformed section header", line_no)
					current_sec = nil
				else
					local sec_name = string.lower(trim(string.sub(line, 2, close_idx - 1)))
					local rest = trim(string.sub(line, close_idx + 1))
					if sec_name == "" then
						errors[#errors + 1] = string.format("line %d: empty section name", line_no)
						current_sec = nil
					else
						if rest ~= "" and string.sub(rest, 1, 1) ~= ";" and string.sub(rest, 1, 1) ~= "#" then
							errors[#errors + 1] = string.format("line %d: trailing text after section header", line_no)
						end
						current_sec = sec_name
						if sections[sec_name] == nil then
							sections[sec_name] = {}
						end
					end
				end
			else
				local eq_idx = string.find(line, "=", 1, true)
				if eq_idx == nil then
					errors[#errors + 1] = string.format("line %d: expected key = value", line_no)
				else
					local key = string.lower(trim(string.sub(line, 1, eq_idx - 1)))
					if key == "" then
						errors[#errors + 1] = string.format("line %d: empty key", line_no)
					else
						local val, ok_val = parse_value_text(string.sub(line, eq_idx + 1))
						if not ok_val then
							errors[#errors + 1] = string.format("line %d: malformed quoted value for '%s'", line_no, key)
						end
						local bucket_name = current_sec
						if bucket_name == nil then
							errors[#errors + 1] = string.format("line %d: key '%s' outside any section", line_no, key)
							bucket_name = ""
						end
						local sec_tbl = sections[bucket_name]
						if sec_tbl == nil then
							sec_tbl = {}
							sections[bucket_name] = sec_tbl
						end
						sec_tbl[key] = val
					end
				end
			end
		end

		if nl == nil or nl > total then
			break
		end
		pos = nl + 1
		if pos > total then
			break
		end
	end

	return { sections = sections, errors = errors }
end

local function fmt_bool(v: any, fallback: boolean): string
	if type(v) == "boolean" then
		return if v then "true" else "false"
	end
	return if fallback then "true" else "false"
end

local function fmt_int(v: any, fallback: number): string
	local n = if is_finite_num(v) then math.floor(v) else math.floor(fallback)
	return string.format("%d", n)
end

local function fmt_float_fixed2(v: any, fallback: number): string
	local n = if is_finite_num(v) then v else fallback
	return string.format("%.2f", n)
end

local function fmt_float_clean(v: any, fallback: number): string
	local n = if is_finite_num(v) then v else fallback
	if math.abs(n * 10.0 - math.floor(n * 10.0 + 0.5)) < 1e-6 then
		return string.format("%.1f", n)
	end
	local s = string.format("%.4f", n)
	s = string.gsub(s, "0+$", "")
	if string.sub(s, -1) == "." then
		s = s .. "0"
	end
	return s
end

local function fmt_key(val: any, keys_mod: any, mods: any?): string
	if keys_mod ~= nil and type(keys_mod.format_key_bind) == "function" then
		return keys_mod.format_key_bind(val, mods)
	end
	if keys_mod ~= nil and type(keys_mod.vk_to_name) == "function" then
		return keys_mod.vk_to_name(val)
	end
	if type(val) == "number" and is_finite_num(val) then
		local n = math.floor(val)
		if n <= 0 or n > 254 then
			return "None"
		end
		return string.format("0x%02X", n)
	elseif type(val) == "string" and trim(val) ~= "" then
		return trim(val)
	end
	return "None"
end

local function fmt_pad(val: any, keys_mod: any): string
	if keys_mod ~= nil and type(keys_mod.format_pad_combo) == "function" then
		return keys_mod.format_pad_combo(val)
	end
	if type(val) == "table" then
		if #val == 0 then
			return "None"
		end
		local parts = {}
		for i = 1, #val do
			if type(val[i]) == "string" and trim(val[i]) ~= "" then
				parts[#parts + 1] = string.upper(trim(val[i]))
			end
		end
		if #parts == 0 then
			return "None"
		end
		return table.concat(parts, "+")
	elseif type(val) == "string" and trim(val) ~= "" then
		return trim(val)
	end
	return "None"
end

local function fmt_speeds(val: any): string
	if type(val) == "table" and #val > 0 then
		local parts = {}
		for i = 1, #val do
			if is_finite_num(val[i]) and val[i] > 0 then
				parts[#parts + 1] = fmt_float_clean(val[i], 1.0)
			end
		end
		if #parts > 0 then
			return table.concat(parts, ", ")
		end
	end
	return "0.5, 1.0, 2.0, 4.0"
end

local function append_extra_keys(lines: { string }, extra_keys: any?, lower_sec: string)
	if type(extra_keys) ~= "table" then
		return
	end
	local bucket = extra_keys[lower_sec]
	if type(bucket) ~= "table" then
		return
	end
	local names: { string } = {}
	for k in pairs(bucket) do
		names[#names + 1] = k
	end
	table.sort(names)
	for i = 1, #names do
		local k = names[i]
		local v = bucket[k]
		if type(v) == "string" then
			lines[#lines + 1] = k .. " = " .. v
		end
	end
end

-- Serialize a config table into the exact deterministic commented RewindVI.ini schema.
-- Optional `extras` (3rd return value of apply_to_config) preserves unknown keys/sections verbatim.
function M.serialize(cfg: any, keys_mod: any?, extras: any?): string
	local c = if type(cfg) == "table" then cfg else {}
	local extra_keys = if type(extras) == "table" then extras.keys else nil
	local extra_secs = if type(extras) == "table" then extras.sections else nil

	local dev_hud = c.dev_hud_visible
	if dev_hud == nil then
		dev_hud = c.hud_visible
	end
	local preserve_vel = c.preserve_velocity
	if preserve_vel == nil then
		if c.bookmark_mode == "kinetic" then
			preserve_vel = true
		elseif c.bookmark_mode == "static" then
			preserve_vel = false
		end
	end
	local ts_backend = if c.ts_backend == "hardstop" or c.ts_backend == "splitclock"
		then c.ts_backend
		else "splitclock"
	local slowmo_backend = if c.slowmo_backend == "focus" or c.slowmo_backend == "timescale"
		then c.slowmo_backend
		else "timescale"
	local slowmo_speed = if c.slowmo_speed ~= nil then c.slowmo_speed else c.timescale_factor
	local ui_mode_raw = if type(c.ui_mode) == "string" then string.lower(trim(c.ui_mode)) else "vicemenu"
	if ui_mode_raw == "vice" then
		ui_mode_raw = "vicemenu"
	end
	local ui_mode = if ui_mode_raw == "native" then "native" else "vicemenu"
	local veh_policy = if c.bookmark_in_veh_policy == "exit_vehicle" or c.bookmark_in_veh_policy == "teleport_vehicle"
		then c.bookmark_in_veh_policy
		else "teleport_vehicle"

	local lines: { string } = {
		"; RewindVI settings (human-readable key names; \"None\" = unbound)",
		"[General]",
		"ui_mode = " .. ui_mode,
		"dev_hud_visible = " .. fmt_bool(dev_hud, true),
		"preserve_velocity = " .. fmt_bool(preserve_vel, true),
		"world_max_entities = " .. fmt_int(c.world_max_entities, 48),
		"world_scan_radius = " .. fmt_float_clean(c.world_scan_radius, 120.0),
		"probe_enabled = " .. fmt_bool(c.probe_enabled, true),
		"probe_build_id = " .. fmt_int(c.probe_build_id, 1794606036),
		"perf_log_interval_s = " .. fmt_float_clean(c.perf_log_interval_s, 10.0),
	}
	append_extra_keys(lines, extra_keys, "general")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[TimeStop]"
	lines[#lines + 1] = "backend = " .. ts_backend
	lines[#lines + 1] = "auto_fallback = " .. fmt_bool(c.ts_auto_fallback, true)
	lines[#lines + 1] = "mask = " .. fmt_int(c.ts_mask, 15)
	lines[#lines + 1] = "freeze_fc = " .. fmt_bool(c.ts_freeze_fc, false)
	append_extra_keys(lines, extra_keys, "timestop")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[SlowMo]"
	lines[#lines + 1] = "backend = " .. slowmo_backend
	lines[#lines + 1] = "speed = " .. fmt_float_fixed2(slowmo_speed, 0.30)
	lines[#lines + 1] = "speed_step = " .. fmt_float_fixed2(c.slowmo_speed_step, 0.05)
	lines[#lines + 1] = "keep_on_action = " .. fmt_bool(c.slowmo_keep_on_action, true)
	lines[#lines + 1] = "restore_meter_on_exit = " .. fmt_bool(c.restore_meter_on_exit, true)
	append_extra_keys(lines, extra_keys, "slowmo")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[Rewind]"
	lines[#lines + 1] = "speeds = " .. fmt_speeds(c.rewind_speeds)
	lines[#lines + 1] = "speed_idx = " .. fmt_int(c.rewind_speed_idx, 2)
	lines[#lines + 1] = "horizon_s = " .. fmt_float_clean(c.rewind_horizon_s, 15.0)
	lines[#lines + 1] = "enabled = " .. fmt_bool(c.rewind_enabled, true)
	append_extra_keys(lines, extra_keys, "rewind")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[Bookmark]"
	lines[#lines + 1] = "slot = " .. fmt_int(c.bookmark_slot, 0)
	lines[#lines + 1] = "in_veh_policy = " .. veh_policy
	lines[#lines + 1] = "distant_m = " .. fmt_float_clean(c.bookmark_distant_m, 120.0)
	lines[#lines + 1] = "timeout_s = " .. fmt_float_clean(c.bookmark_timeout_s, 5.0)
	lines[#lines + 1] = "post_repair_vehicle = " .. fmt_bool(c.bm_post_repair_vehicle, true)
	lines[#lines + 1] = "post_heal_player = " .. fmt_bool(c.bm_post_heal_player, true)
	lines[#lines + 1] = "post_clear_wanted = " .. fmt_bool(c.bm_post_clear_wanted, false)
	lines[#lines + 1] = "post_refill_stamina = " .. fmt_bool(c.bm_post_refill_stamina, false)
	lines[#lines + 1] = "post_refill_focus = " .. fmt_bool(c.bm_post_refill_focus, false)
	lines[#lines + 1] = "post_extinguish_fire = " .. fmt_bool(c.bm_post_extinguish_fire, false)
	lines[#lines + 1] = "post_flip_upright = " .. fmt_bool(c.bm_post_flip_upright, false)
	append_extra_keys(lines, extra_keys, "bookmark")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[Keybinds]"
	local kmods = if type(c.key_mods) == "table" then c.key_mods else nil
	for i = 1, #KEYBIND_FIELDS do
		local f = KEYBIND_FIELDS[i]
		local mods = if kmods ~= nil then kmods[f.action] else 0
		lines[#lines + 1] = f.ini .. " = " .. fmt_key(c[f.cfg], keys_mod, mods)
	end
	append_extra_keys(lines, extra_keys, "keybinds")

	lines[#lines + 1] = ""
	lines[#lines + 1] = "[Gamepad]"
	for i = 1, #GAMEPAD_FIELDS do
		local f = GAMEPAD_FIELDS[i]
		lines[#lines + 1] = f.ini .. " = " .. fmt_pad(c[f.cfg], keys_mod)
	end
	append_extra_keys(lines, extra_keys, "gamepad")

	if type(extra_secs) == "table" then
		local sec_names: { string } = {}
		for sec_name, kv in pairs(extra_secs) do
			if sec_name ~= "" and type(kv) == "table" then
				sec_names[#sec_names + 1] = sec_name
			end
		end
		table.sort(sec_names)
		for i = 1, #sec_names do
			local sec_name = sec_names[i]
			local kv = extra_secs[sec_name]
			lines[#lines + 1] = ""
			lines[#lines + 1] = "[" .. sec_name .. "]"
			local keys: { string } = {}
			for k in pairs(kv) do
				keys[#keys + 1] = k
			end
			table.sort(keys)
			for j = 1, #keys do
				local k = keys[j]
				if type(kv[k]) == "string" then
					lines[#lines + 1] = k .. " = " .. kv[k]
				end
			end
		end
	end

	return table.concat(lines, "\n") .. "\n"
end

M.to_ini = M.serialize

local BOOL_TRUE: { [string]: boolean } = {
	["true"] = true,
	["1"] = true,
	["yes"] = true,
	["on"] = true,
}

local BOOL_FALSE: { [string]: boolean } = {
	["false"] = true,
	["0"] = true,
	["no"] = true,
	["off"] = true,
}

local function parse_bool(raw: string): boolean?
	local low = string.lower(trim(raw))
	if BOOL_TRUE[low] then
		return true
	elseif BOOL_FALSE[low] then
		return false
	end
	return nil
end

local function parse_num_clamped(raw: string, lo: number, hi: number, is_int: boolean, label: string, warnings: { string }): number?
	local n = tonumber(trim(raw))
	if not is_finite_num(n) then
		warnings[#warnings + 1] = string.format("%s: invalid number '%s'", label, raw)
		return nil
	end
	local val = if is_int then math.floor(n :: number) else (n :: number)
	if val < lo then
		warnings[#warnings + 1] = string.format("%s: %s clamped to %s", label, tostring(val), tostring(lo))
		val = lo
	elseif val > hi then
		warnings[#warnings + 1] = string.format("%s: %s clamped to %s", label, tostring(val), tostring(hi))
		val = hi
	end
	return val
end

local function parse_speeds(raw: string, label: string, warnings: { string }): { number }?
	local s = trim(raw)
	if s == "" then
		warnings[#warnings + 1] = label .. ": empty speed list"
		return nil
	end
	local out: { number } = {}
	local pos = 1
	while true do
		local comma = string.find(s, ",", pos, true)
		local seg = if comma == nil then trim(string.sub(s, pos)) else trim(string.sub(s, pos, comma - 1))
		local n = tonumber(seg)
		if not is_finite_num(n) or (n :: number) <= 0 or (n :: number) > 16.0 then
			warnings[#warnings + 1] = string.format("%s: invalid speed entry '%s'", label, seg)
			return nil
		end
		out[#out + 1] = n :: number
		if comma == nil then
			break
		end
		pos = comma + 1
	end
	if #out == 0 then
		warnings[#warnings + 1] = label .. ": empty speed list"
		return nil
	end
	return out
end

local function apply_bool(sec: { [string]: string }, key: string, alias: string?, cfg: any, cfg_field: string, label: string, warnings: { string }, seen: { [string]: boolean }): boolean
	local raw = sec[key]
	if raw ~= nil then
		seen[key] = true
	elseif alias ~= nil and sec[alias] ~= nil then
		raw = sec[alias]
		seen[alias] = true
	end
	if raw == nil then
		return false
	end
	local b = parse_bool(raw)
	if b == nil then
		warnings[#warnings + 1] = string.format("%s: invalid boolean '%s'", label, raw)
		return false
	end
	cfg[cfg_field] = b
	return true
end

local function pick_raw(sec: { [string]: string }, keys: { string }, seen: { [string]: boolean }): string?
	local chosen: string? = nil
	for i = 1, #keys do
		local k = keys[i]
		if sec[k] ~= nil then
			seen[k] = true
			if chosen == nil then
				chosen = sec[k]
			end
		end
	end
	return chosen
end

local function warn_unknown_keys(
	sec_name: string,
	sec: { [string]: string }?,
	seen: { [string]: boolean },
	warnings: { string },
	extra_keys: { [string]: { [string]: string } }
)
	if sec == nil then
		return
	end
	local unknowns: { string } = {}
	for k in pairs(sec) do
		if not seen[k] then
			unknowns[#unknowns + 1] = k
		end
	end
	table.sort(unknowns)
	if #unknowns > 0 then
		local bucket: { [string]: string } = {}
		extra_keys[sec_name] = bucket
		for i = 1, #unknowns do
			local k = unknowns[i]
			bucket[k] = sec[k]
			warnings[#warnings + 1] = string.format("unknown key [%s].%s (preserved)", sec_name, k)
		end
	end
end

-- Apply INI text onto a copy of base_cfg without mutating base_cfg.
-- Never throws; returns (cfg, warnings, extras). Invalid fields keep base_cfg values and emit warnings.
-- Unknown keys and sections are preserved in `extras` for round-trip serialization.
function M.apply_to_config(ini_text: any, base_cfg: any, keys_mod: any?): (any, { string }, { keys: { [string]: { [string]: string } }, sections: { [string]: { [string]: string } } })
	local cfg = if type(base_cfg) == "table" then copy_value(base_cfg) else {}
	local warnings: { string } = {}
	local extras = {
		keys = {} :: { [string]: { [string]: string } },
		sections = {} :: { [string]: { [string]: string } },
	}

	local parsed = M.parse(ini_text)
	for i = 1, #parsed.errors do
		warnings[#warnings + 1] = parsed.errors[i]
	end

	local sections = parsed.sections
	local known_sections: { [string]: boolean } = {
		general = true,
		timestop = true,
		slowmo = true,
		rewind = true,
		bookmark = true,
		keybinds = true,
		gamepad = true,
	}

	-- [General]
	local g = sections.general
	local has_preserve_vel = false
	if g ~= nil then
		local seen: { [string]: boolean } = {}
		local uim = pick_raw(g, { "ui_mode" }, seen)
		if uim ~= nil then
			local low = string.lower(trim(uim))
			if low == "vice" then
				low = "vicemenu"
			end
			if low == "vicemenu" or low == "native" then
				cfg.ui_mode = low
			else
				warnings[#warnings + 1] = string.format("[General].ui_mode: invalid value '%s'", uim)
			end
		end
		if apply_bool(g, "dev_hud_visible", "hud_visible", cfg, "dev_hud_visible", "[General].dev_hud_visible", warnings, seen) then
			cfg.hud_visible = cfg.dev_hud_visible
		end
		if g.hud_visible ~= nil then
			seen.hud_visible = true
		end
		if apply_bool(g, "preserve_velocity", nil, cfg, "preserve_velocity", "[General].preserve_velocity", warnings, seen) then
			has_preserve_vel = true
			cfg.bookmark_mode = if cfg.preserve_velocity then "kinetic" else "static"
		end
		-- Silently ignore removed legacy keys (world_stream_enabled, experimental, time_stop_freeze_world) with zero warnings/extras.
		if g.world_stream_enabled ~= nil then
			seen.world_stream_enabled = true
		end
		if g.experimental ~= nil then
			seen.experimental = true
		end
		if g.time_stop_freeze_world ~= nil then
			seen.time_stop_freeze_world = true
		end
		local wm = pick_raw(g, { "world_max_entities" }, seen)
		if wm ~= nil then
			local v = parse_num_clamped(wm, 0, 64, true, "[General].world_max_entities", warnings)
			if v ~= nil then cfg.world_max_entities = v end
		end
		local wr = pick_raw(g, { "world_scan_radius" }, seen)
		if wr ~= nil then
			local v = parse_num_clamped(wr, 5.0, 500.0, false, "[General].world_scan_radius", warnings)
			if v ~= nil then cfg.world_scan_radius = v end
		end
		apply_bool(g, "probe_enabled", nil, cfg, "probe_enabled", "[General].probe_enabled", warnings, seen)
		local pb = pick_raw(g, { "probe_build_id" }, seen)
		if pb ~= nil then
			local v = parse_num_clamped(pb, 0, 0xFFFFFFFF, true, "[General].probe_build_id", warnings)
			if v ~= nil then cfg.probe_build_id = v end
		end
		local pi = pick_raw(g, { "perf_log_interval_s" }, seen)
		if pi ~= nil then
			local v = parse_num_clamped(pi, 0.5, 300.0, false, "[General].perf_log_interval_s", warnings)
			if v ~= nil then cfg.perf_log_interval_s = v end
		end
		warn_unknown_keys("general", g, seen, warnings, extras.keys)
	end

	-- [TimeStop]
	local ts_sec = sections.timestop
	if ts_sec ~= nil then
		local seen: { [string]: boolean } = {}
		local be = pick_raw(ts_sec, { "backend", "ts_backend" }, seen)
		if be ~= nil then
			local low = string.lower(trim(be))
			if low == "splitclock" or low == "hardstop" then
				cfg.ts_backend = low
			else
				warnings[#warnings + 1] = string.format("[TimeStop].backend: invalid value '%s'", be)
			end
		end
		apply_bool(ts_sec, "auto_fallback", "ts_auto_fallback", cfg, "ts_auto_fallback", "[TimeStop].auto_fallback", warnings, seen)
		if ts_sec.ts_auto_fallback ~= nil then
			seen.ts_auto_fallback = true
		end
		local m_raw = pick_raw(ts_sec, { "mask", "ts_mask" }, seen)
		if m_raw ~= nil then
			local v = parse_num_clamped(m_raw, 1, 31, true, "[TimeStop].mask", warnings)
			if v ~= nil then cfg.ts_mask = v end
		end
		apply_bool(ts_sec, "freeze_fc", "ts_freeze_fc", cfg, "ts_freeze_fc", "[TimeStop].freeze_fc", warnings, seen)
		if ts_sec.ts_freeze_fc ~= nil then
			seen.ts_freeze_fc = true
		end
		-- Silently ignore removed legacy [TimeStop].mode with zero warnings/extras.
		if ts_sec.mode ~= nil then
			seen.mode = true
		end
		warn_unknown_keys("timestop", ts_sec, seen, warnings, extras.keys)
	end

	-- [SlowMo]
	local sm = sections.slowmo
	if sm ~= nil then
		local seen: { [string]: boolean } = {}
		local be = pick_raw(sm, { "backend", "slowmo_backend" }, seen)
		if be ~= nil then
			local low = string.lower(trim(be))
			if low == "timescale" or low == "focus" then
				cfg.slowmo_backend = low
			else
				warnings[#warnings + 1] = string.format("[SlowMo].backend: invalid value '%s'", be)
			end
		end
		local sp = pick_raw(sm, { "speed", "slowmo_speed", "timescale_factor" }, seen)
		if sp ~= nil then
			local v = parse_num_clamped(sp, 0.05, 1.00, false, "[SlowMo].speed", warnings)
			if v ~= nil then
				local rounded = round2(v)
				cfg.slowmo_speed = rounded
				cfg.timescale_factor = rounded
			end
		end
		local st = pick_raw(sm, { "speed_step", "slowmo_speed_step" }, seen)
		if st ~= nil then
			local v = parse_num_clamped(st, 0.01, 0.25, false, "[SlowMo].speed_step", warnings)
			if v ~= nil then
				cfg.slowmo_speed_step = round2(v)
			end
		end
		apply_bool(sm, "keep_on_action", "slowmo_keep_on_action", cfg, "slowmo_keep_on_action", "[SlowMo].keep_on_action", warnings, seen)
		if sm.slowmo_keep_on_action ~= nil then
			seen.slowmo_keep_on_action = true
		end
		apply_bool(sm, "restore_meter_on_exit", nil, cfg, "restore_meter_on_exit", "[SlowMo].restore_meter_on_exit", warnings, seen)
		warn_unknown_keys("slowmo", sm, seen, warnings, extras.keys)
	end

	-- [Rewind]
	local rw = sections.rewind
	if rw ~= nil then
		local seen: { [string]: boolean } = {}
		local sp = pick_raw(rw, { "speeds", "rewind_speeds" }, seen)
		if sp ~= nil then
			local arr = parse_speeds(sp, "[Rewind].speeds", warnings)
			if arr ~= nil then
				cfg.rewind_speeds = arr
			end
		end
		local idx_raw = pick_raw(rw, { "speed_idx", "rewind_speed_idx" }, seen)
		local max_idx = if type(cfg.rewind_speeds) == "table" and #cfg.rewind_speeds > 0 then #cfg.rewind_speeds else 4
		if idx_raw ~= nil then
			local v = parse_num_clamped(idx_raw, 1, max_idx, true, "[Rewind].speed_idx", warnings)
			if v ~= nil then
				cfg.rewind_speed_idx = v
			end
		elseif type(cfg.rewind_speed_idx) == "number" and cfg.rewind_speed_idx > max_idx then
			cfg.rewind_speed_idx = max_idx
		end
		local hz_raw = pick_raw(rw, { "horizon_s", "rewind_horizon_s" }, seen)
		if hz_raw ~= nil then
			local v = parse_num_clamped(hz_raw, 2.0, 60.0, false, "[Rewind].horizon_s", warnings)
			if v ~= nil then
				cfg.rewind_horizon_s = v
			end
		end
		apply_bool(rw, "enabled", "rewind_enabled", cfg, "rewind_enabled", "[Rewind].enabled", warnings, seen)
		if rw.rewind_enabled ~= nil then
			seen.rewind_enabled = true
		end
		-- Silently ignore legacy mode / rewind_mode (removed in unified rewind) with zero warnings/extras.
		if rw.mode ~= nil then
			seen.mode = true
		end
		if rw.rewind_mode ~= nil then
			seen.rewind_mode = true
		end
		-- Silently ignore legacy anim_mode / rewind_anim_mode (removed stub) with zero warnings/extras.
		if rw.anim_mode ~= nil then
			seen.anim_mode = true
		end
		if rw.rewind_anim_mode ~= nil then
			seen.rewind_anim_mode = true
		end
		warn_unknown_keys("rewind", rw, seen, warnings, extras.keys)
	end

	-- [Bookmark]
	local bm = sections.bookmark
	if bm ~= nil then
		local seen: { [string]: boolean } = {}
		local sl = pick_raw(bm, { "slot", "bookmark_slot" }, seen)
		if sl ~= nil then
			local v = parse_num_clamped(sl, 0, 9, true, "[Bookmark].slot", warnings)
			if v ~= nil then cfg.bookmark_slot = v end
		end
		local pol = pick_raw(bm, { "in_veh_policy", "bookmark_in_veh_policy" }, seen)
		if pol ~= nil then
			local low = string.lower(trim(pol))
			if low == "teleport_vehicle" or low == "exit_vehicle" then
				cfg.bookmark_in_veh_policy = low
			else
				warnings[#warnings + 1] = string.format("[Bookmark].in_veh_policy: invalid value '%s'", pol)
			end
		end
		local dm = pick_raw(bm, { "distant_m", "bookmark_distant_m" }, seen)
		if dm ~= nil then
			local v = parse_num_clamped(dm, 10.0, 2000.0, false, "[Bookmark].distant_m", warnings)
			if v ~= nil then cfg.bookmark_distant_m = v end
		end
		local ts = pick_raw(bm, { "timeout_s", "bookmark_timeout_s" }, seen)
		if ts ~= nil then
			local v = parse_num_clamped(ts, 1.0, 30.0, false, "[Bookmark].timeout_s", warnings)
			if v ~= nil then cfg.bookmark_timeout_s = v end
		end
		apply_bool(bm, "post_repair_vehicle", "bm_post_repair_vehicle", cfg, "bm_post_repair_vehicle", "[Bookmark].post_repair_vehicle", warnings, seen)
		if bm.bm_post_repair_vehicle ~= nil then seen.bm_post_repair_vehicle = true end
		apply_bool(bm, "post_heal_player", "bm_post_heal_player", cfg, "bm_post_heal_player", "[Bookmark].post_heal_player", warnings, seen)
		if bm.bm_post_heal_player ~= nil then seen.bm_post_heal_player = true end
		apply_bool(bm, "post_clear_wanted", "bm_post_clear_wanted", cfg, "bm_post_clear_wanted", "[Bookmark].post_clear_wanted", warnings, seen)
		if bm.bm_post_clear_wanted ~= nil then seen.bm_post_clear_wanted = true end
		apply_bool(bm, "post_refill_stamina", "bm_post_refill_stamina", cfg, "bm_post_refill_stamina", "[Bookmark].post_refill_stamina", warnings, seen)
		if bm.bm_post_refill_stamina ~= nil then seen.bm_post_refill_stamina = true end
		apply_bool(bm, "post_refill_focus", "bm_post_refill_focus", cfg, "bm_post_refill_focus", "[Bookmark].post_refill_focus", warnings, seen)
		if bm.bm_post_refill_focus ~= nil then seen.bm_post_refill_focus = true end
		apply_bool(bm, "post_extinguish_fire", "bm_post_extinguish_fire", cfg, "bm_post_extinguish_fire", "[Bookmark].post_extinguish_fire", warnings, seen)
		if bm.bm_post_extinguish_fire ~= nil then seen.bm_post_extinguish_fire = true end
		apply_bool(bm, "post_flip_upright", "bm_post_flip_upright", cfg, "bm_post_flip_upright", "[Bookmark].post_flip_upright", warnings, seen)
		if bm.bm_post_flip_upright ~= nil then seen.bm_post_flip_upright = true end
		local legacy_mode = pick_raw(bm, { "mode", "bookmark_mode" }, seen)
		if legacy_mode ~= nil and not has_preserve_vel then
			local low = string.lower(trim(legacy_mode))
			if low == "kinetic" then
				cfg.bookmark_mode = "kinetic"
				cfg.preserve_velocity = true
			elseif low == "static" then
				cfg.bookmark_mode = "static"
				cfg.preserve_velocity = false
			else
				warnings[#warnings + 1] = string.format("[Bookmark].mode: invalid value '%s'", legacy_mode)
			end
		end
		warn_unknown_keys("bookmark", bm, seen, warnings, extras.keys)
	end

	-- [Keybinds]
	local kb = sections.keybinds
	if kb ~= nil then
		local seen: { [string]: boolean } = {}
		local kmods_tbl: { [string]: number } = if type(cfg.key_mods) == "table" then cfg.key_mods else {}
		cfg.key_mods = kmods_tbl
		for i = 1, #KEYBIND_FIELDS do
			local f = KEYBIND_FIELDS[i]
			local lookup = if f.alias ~= nil then { f.ini, f.alias } else { f.ini }
			local raw = pick_raw(kb, lookup, seen)
			if raw ~= nil then
				local vk: number? = nil
				local mods = 0
				if keys_mod ~= nil and type(keys_mod.parse_key_bind) == "function" then
					local pvk, pmods = keys_mod.parse_key_bind(raw)
					vk = pvk
					mods = pmods or 0
				elseif keys_mod ~= nil and type(keys_mod.name_to_vk) == "function" then
					vk = keys_mod.name_to_vk(raw)
				else
					local low = string.lower(trim(raw))
					if low == "none" or low == "unbound" then
						vk = 0
					else
						local hex = string.match(low, "^0x(%x+)$")
						if hex ~= nil then
							local n = tonumber(hex, 16)
							if n ~= nil and n >= 0 and n <= 254 then
								vk = n
							end
						end
					end
				end
				if vk == nil then
					warnings[#warnings + 1] = string.format("[Keybinds].%s: invalid key name '%s'", f.ini, raw)
				elseif vk ~= 0 and keys_mod ~= nil and type(keys_mod.is_capturable_vk) == "function" and not keys_mod.is_capturable_vk(vk) then
					warnings[#warnings + 1] = string.format("[Keybinds].%s: disallowed VK 0x%02X ('%s')", f.ini, vk, raw)
				else
					cfg[f.cfg] = vk
					if vk > 0 and mods > 0 then
						kmods_tbl[f.action] = mods
					else
						kmods_tbl[f.action] = nil
					end
				end
			end
		end
		warn_unknown_keys("keybinds", kb, seen, warnings, extras.keys)
	end

	-- [Gamepad]
	local gp = sections.gamepad
	if gp ~= nil then
		local seen: { [string]: boolean } = {}
		for i = 1, #GAMEPAD_FIELDS do
			local f = GAMEPAD_FIELDS[i]
			local lookup = if f.alias ~= nil then { f.ini, f.alias } else { f.ini }
			local raw = pick_raw(gp, lookup, seen)
			if raw ~= nil then
				if keys_mod ~= nil and type(keys_mod.parse_pad_combo) == "function" then
					local combo, err = keys_mod.parse_pad_combo(raw)
					if err ~= nil then
						warnings[#warnings + 1] = string.format("[Gamepad].%s: %s", f.ini, err)
						if #combo > 0 then
							cfg[f.cfg] = combo
						end
					else
						cfg[f.cfg] = combo
					end
				else
					warnings[#warnings + 1] = string.format("[Gamepad].%s: keys_mod missing, cannot parse '%s'", f.ini, raw)
				end
			end
		end
		warn_unknown_keys("gamepad", gp, seen, warnings, extras.keys)
	end

	-- Preserve unknown sections (non-empty; orphan keys already reported by parse()).
	local extra_secs: { string } = {}
	for sec_name in pairs(sections) do
		if sec_name ~= "" and not known_sections[sec_name] then
			extra_secs[#extra_secs + 1] = sec_name
		end
	end
	table.sort(extra_secs)
	for i = 1, #extra_secs do
		local sec_name = extra_secs[i]
		extras.sections[sec_name] = copy_value(sections[sec_name])
		warnings[#warnings + 1] = string.format("unknown section [%s] (preserved)", sec_name)
	end

	-- Warn (and rely on config.sanitize anti-lockout) if both KB and Pad binds for menu/panic are cleared.
	if cfg.key_menu == 0 and (type(cfg.pad_menu) ~= "table" or #cfg.pad_menu == 0) then
		warnings[#warnings + 1] = "both [Keybinds].menu and [Gamepad].menu are unbound (anti-lockout will restore default)"
	end
	if cfg.key_panic == 0 and (type(cfg.pad_panic) ~= "table" or #cfg.pad_panic == 0) then
		warnings[#warnings + 1] = "both [Keybinds].panic and [Gamepad].panic are unbound (anti-lockout will restore default)"
	end

	return cfg, warnings, extras
end

return M
