--!nonstrict
-- RewindVI.luau — Flat ViceLuau entry point for RewindVI (GTA VI / VODKA / ViceHook v0.28.1).
-- Wires all 19 flat modules under scripts\lib\rewindvi_*.luau with zero @/ or lib/ requires.
-- Guards against Host::fail() skipping on_unload and Host::unload() stopping after first error.

local config = require("rewindvi_config")
local keys_mod = require("rewindvi_keys")
local ini_mod = require("rewindvi_ini")
local clock_mod = require("rewindvi_clock")
local natives = require("rewindvi_natives")
local probe_mod = require("rewindvi_probe")
local math3d = require("rewindvi_math3d")
local ringbuf_mod = require("rewindvi_ringbuf")
local fsm_mod = require("rewindvi_fsm")
local timestop_mod = require("rewindvi_ts_core")
local rewind_mod = require("rewindvi_rewind")
local slowmo_mod = require("rewindvi_slowmo")
local bookmark_mod = require("rewindvi_bookmark")
local hud_mod = require("rewindvi_hud")
-- Lazy-loaded ONLY when cfg.ui_mode == "native" (never required when ui_mode == "vicemenu"!).
local menu_mod: any = nil

local LOG_MAX_CHARS = 240
local FOCUS_BADGE_LINGER_S = 3.0
local SEG_MOD = 65536
local DEFAULT_SAVE_DEBOUNCE_S = 0.5
local NATIVE_UI_FALLBACK_S = 1.5
local TICK_ERR_LOG_INTERVAL_S = 2.0
local TICK_ERR_CLEANUP_INTERVAL_S = 1.0
local HEAP_STEP_KB = 10240 -- 10 MiB soft GC step threshold (ViceLuau cap ~16 MiB)
local HEAP_RESET_KB = 12288 -- 12 MiB emergency timeline reset threshold
local MEM_GUARD_COOLDOWN_S = 2.0
local MEM_RESET_LOG_INTERVAL_S = 5.0
local HUD_MEM_INTERVAL_S = 1.0
local MAX_EVENT_JSON_BYTES = 32768
local INI_BRIDGE_LABEL = "scripts\\RewindVI.ini"
local MENU_LOCK_HEARTBEAT_S = 0.15
local MAX_JSON_STR_ARRAY = 128
local TELEM_EMIT_INTERVAL_S = 0.50
local TELEM_RING_CAP = 128
local CAPTURE_TIMEOUT_S = 5.0

-- RWVI_TELEM_V1 flag / mode_flag / FSM constants (#8, matches rewindvi_ini_bridge.c)
local RWVI_TF_LUAU_ATTACHED = 1
local RWVI_TF_DEV_HUD_VISIBLE = 8
local RWVI_TF_UI_VICEMENU = 16
local RWVI_TF_PRESERVE_VEL = 32
local RWVI_TF_PROBE_RUNNING = 64
local RWVI_TF_ERROR_STATE = 128

-- bit 0 (1) reserved (unused; preserves RWVI_TELEM_V1 ABI)
local RWVI_MF_SM_FOCUS_BACKEND = 2
local RWVI_MF_RESUME_FROZEN = 8
local RWVI_MF_RESUME_SLOWMO = 16
local RWVI_MF_FALLBACK_ACTIVE = 32

local RWVI_FSM_CODES: { [string]: number } = {
	IDLE = 1,
	FROZEN = 2,
	SLOWMO = 3,
	REWINDING = 4,
	TELEPORTING = 5,
}

local KEY_ACTION_META = keys_mod.KEY_ACTIONS
local KEY_CFG_TO_META: { [string]: any } = {}
for i = 1, #KEY_ACTION_META do
	local m = KEY_ACTION_META[i]
	KEY_CFG_TO_META[m.cfg_key] = m
end

local PAD_ACTION_META_TOP = keys_mod.PAD_ACTIONS
local PAD_ACTION_TO_META: { [string]: any } = {}
for i = 1, #PAD_ACTION_META_TOP do
	local m = PAD_ACTION_META_TOP[i]
	PAD_ACTION_TO_META[m.action] = m
end

local MENU_ACTION_BOOL_KEYS: { [string]: boolean } = {
	dev_hud_visible = true,
	rewind_enabled = true,
	slowmo_keep_on_action = true,
	preserve_velocity = true,
	ts_auto_fallback = true,
	bm_post_repair_vehicle = true,
	bm_post_heal_player = true,
	bm_post_clear_wanted = true,
	bm_post_refill_stamina = true,
	bm_post_refill_focus = true,
	bm_post_extinguish_fire = true,
	bm_post_flip_upright = true,
}

local _ = ini_mod -- Keep flat module explicitly loaded and validated at startup.

local function log_msg(msg: string)
	local ok_s, s = pcall(tostring, msg)
	if not ok_s or type(s) ~= "string" then
		s = "<log error>"
	end
	if #s > LOG_MAX_CHARS then
		s = string.sub(s, 1, LOG_MAX_CHARS)
	end
	if vise ~= nil and type(vise.log) == "function" then
		pcall(vise.log, s)
	else
		print(s)
	end
end

local function short_err(err: any): string
	local ok_s, s = pcall(tostring, err)
	if not ok_s or type(s) ~= "string" then
		s = "<unstringifiable error>"
	end
	if type(debug) == "table" and type(debug.traceback) == "function" then
		local ok_tb, tb = pcall(debug.traceback, s, 2)
		if ok_tb and type(tb) == "string" then
			s = string.gsub(tb, "[\r\n]+", " | ")
		end
	end
	if #s > 190 then
		s = string.sub(s, 1, 190)
	end
	return s
end

local function get_self_memory_kb(): number
	if vise ~= nil and type(vise.perf) == "table" and type(vise.perf.stats) == "function" then
		local ok, st = pcall(vise.perf.stats)
		if ok and type(st) == "table" and type(st.scripts) == "table" then
			for i = 1, #st.scripts do
				local item = st.scripts[i]
				if type(item) == "table" and type(item.name) == "string" then
					if string.find(string.lower(item.name), "rewindvi", 1, true) ~= nil then
						if type(item.memory_kb) == "number" then
							return item.memory_kb
						end
					end
				end
			end
		end
	end
	if type(gcinfo) == "function" then
		local ok, kb = pcall(gcinfo)
		if ok and type(kb) == "number" then
			return kb
		end
	end
	return 0.0
end

local function get_version_string(): string
	if vise ~= nil and type(vise.version) == "function" then
		local ok, v = pcall(vise.version)
		if ok then
			if type(v) == "table" and type(v.version) == "string" then
				return v.version
			elseif type(v) == "string" then
				return v
			end
		end
	end
	return "unknown"
end

local function get_platform_string(): string
	if vise ~= nil and type(vise.platform) == "function" then
		local ok, p = pcall(vise.platform)
		if ok and type(p) == "string" then
			return p
		end
	end
	return "unknown"
end

-- ---- Bounded JSON event payload decoder (accepts decoded table OR JSON string) ----

local function utf8_encode_cp(cp: number): string
	if cp <= 0x7F then
		return string.char(cp)
	elseif cp <= 0x7FF then
		return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
	elseif cp <= 0xFFFF then
		return string.char(
			0xE0 + math.floor(cp / 4096),
			0x80 + (math.floor(cp / 64) % 64),
			0x80 + (cp % 64)
		)
	elseif cp <= 0x10FFFF then
		return string.char(
			0xF0 + math.floor(cp / 262144),
			0x80 + (math.floor(cp / 4096) % 64),
			0x80 + (math.floor(cp / 64) % 64),
			0x80 + (cp % 64)
		)
	end
	return ""
end

local function json_skip_ws(s: string, pos: number): number
	local len = #s
	while pos <= len do
		local b = string.byte(s, pos)
		if b == 32 or b == 9 or b == 10 or b == 13 then
			pos += 1
		else
			break
		end
	end
	return pos
end

local function json_parse_string(s: string, pos: number): (boolean, string?, number)
	local len = #s
	if pos > len or string.byte(s, pos) ~= 34 then
		return false, nil, pos
	end
	pos += 1
	local parts: { string } = {}
	while pos <= len do
		local b = string.byte(s, pos)
		if b == 34 then
			return true, table.concat(parts), pos + 1
		elseif b == 92 then
			pos += 1
			if pos > len then
				return false, nil, pos
			end
			local esc = string.byte(s, pos)
			if esc == 34 then
				parts[#parts + 1] = "\""
			elseif esc == 92 then
				parts[#parts + 1] = "\\"
			elseif esc == 47 then
				parts[#parts + 1] = "/"
			elseif esc == 98 then
				parts[#parts + 1] = "\b"
			elseif esc == 102 then
				parts[#parts + 1] = "\f"
			elseif esc == 110 then
				parts[#parts + 1] = "\n"
			elseif esc == 114 then
				parts[#parts + 1] = "\r"
			elseif esc == 116 then
				parts[#parts + 1] = "\t"
			elseif esc == 117 then
				if pos + 4 > len then
					return false, nil, pos
				end
				local cp = tonumber(string.sub(s, pos + 1, pos + 4), 16)
				if cp == nil or cp == 0 then
					return false, nil, pos
				end
				pos += 4
				if cp >= 0xD800 and cp <= 0xDBFF then
					if pos + 6 <= len and string.byte(s, pos + 1) == 92 and string.byte(s, pos + 2) == 117 then
						local lo = tonumber(string.sub(s, pos + 3, pos + 6), 16)
						if lo == nil or lo < 0xDC00 or lo > 0xDFFF then
							return false, nil, pos
						end
						cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
						pos += 6
					else
						return false, nil, pos
					end
				elseif cp >= 0xDC00 and cp <= 0xDFFF then
					return false, nil, pos
				end
				parts[#parts + 1] = utf8_encode_cp(cp)
			else
				return false, nil, pos
			end
			pos += 1
		elseif b == 0 or b < 0x20 then
			return false, nil, pos
		else
			local start_p = pos
			while pos <= len do
				local nb = string.byte(s, pos)
				if nb == 34 or nb == 92 or nb < 0x20 then
					break
				end
				pos += 1
			end
			parts[#parts + 1] = string.sub(s, start_p, pos - 1)
		end
	end
	return false, nil, pos
end

local function json_skip_value(s: string, pos: number, depth: number): (boolean, number)
	if depth > 16 then
		return false, pos
	end
	pos = json_skip_ws(s, pos)
	local len = #s
	if pos > len then
		return false, pos
	end
	local b = string.byte(s, pos)
	if b == 34 then
		local ok, _, np = json_parse_string(s, pos)
		return ok, np
	elseif b == 123 then -- {
		pos = json_skip_ws(s, pos + 1)
		if pos <= len and string.byte(s, pos) == 125 then
			return true, pos + 1
		end
		while pos <= len do
			local ok_k, _, np = json_parse_string(s, pos)
			if not ok_k then
				return false, np
			end
			pos = json_skip_ws(s, np)
			if pos > len or string.byte(s, pos) ~= 58 then
				return false, pos
			end
			local ok_v, nvp = json_skip_value(s, pos + 1, depth + 1)
			if not ok_v then
				return false, nvp
			end
			pos = json_skip_ws(s, nvp)
			if pos > len then
				return false, pos
			end
			local sep = string.byte(s, pos)
			if sep == 125 then
				return true, pos + 1
			elseif sep == 44 then
				pos = json_skip_ws(s, pos + 1)
			else
				return false, pos
			end
		end
		return false, pos
	elseif b == 91 then -- [
		pos = json_skip_ws(s, pos + 1)
		if pos <= len and string.byte(s, pos) == 93 then
			return true, pos + 1
		end
		while pos <= len do
			local ok_v, nvp = json_skip_value(s, pos, depth + 1)
			if not ok_v then
				return false, nvp
			end
			pos = json_skip_ws(s, nvp)
			if pos > len then
				return false, pos
			end
			local sep = string.byte(s, pos)
			if sep == 93 then
				return true, pos + 1
			elseif sep == 44 then
				pos = json_skip_ws(s, pos + 1)
			else
				return false, pos
			end
		end
		return false, pos
	elseif string.sub(s, pos, pos + 3) == "true" then
		return true, pos + 4
	elseif string.sub(s, pos, pos + 4) == "false" then
		return true, pos + 5
	elseif string.sub(s, pos, pos + 3) == "null" then
		return true, pos + 4
	else
		local _, e = string.find(s, "^%-?%d+%.?%d*[eE]?[+%-]?%d*", pos)
		if e ~= nil then
			return true, e + 1
		end
	end
	return false, pos
end

local function decode_event_payload(raw: any): (any?, string?)
	if type(raw) == "table" then
		return raw, nil
	end
	if type(raw) ~= "string" or #raw == 0 or #raw > MAX_EVENT_JSON_BYTES then
		return nil, "invalid_payload_size"
	end
	local pos = json_skip_ws(raw, 1)
	local len = #raw
	if pos > len or string.byte(raw, pos) ~= 123 then
		return nil, "expected_object"
	end
	pos = json_skip_ws(raw, pos + 1)
	local out: { [string]: any } = {}
	if pos <= len and string.byte(raw, pos) == 125 then
		return out, nil
	end
	while pos <= len do
		local ok_k, key, np = json_parse_string(raw, pos)
		if not ok_k or key == nil then
			return nil, "bad_key"
		end
		pos = json_skip_ws(raw, np)
		if pos > len or string.byte(raw, pos) ~= 58 then
			return nil, "expected_colon"
		end
		pos = json_skip_ws(raw, pos + 1)
		if pos > len then
			return nil, "truncated_value"
		end
		local b = string.byte(raw, pos)
		if b == 34 then
			local ok_v, val, nvp = json_parse_string(raw, pos)
			if not ok_v then
				return nil, "bad_string"
			end
			out[key] = val
			pos = nvp
		elseif b == 91 then -- [ (decode bounded flat string array for world_entities incl. "obj"; fail loudly on overflow!)
			local arr_start = pos
			local ap = json_skip_ws(raw, pos + 1)
			if ap <= len and string.byte(raw, ap) == 93 then
				out[key] = {}
				pos = ap + 1
			else
				local arr: { string }? = {}
				local ok_arr = true
				local arr_overflow = false
				local closed = false
				local count = 0
				while ap <= len do
					if string.byte(raw, ap) ~= 34 then
						ok_arr = false
						break
					end
					if count >= MAX_JSON_STR_ARRAY then
						arr_overflow = true
						break
					end
					local ok_e, elem, nap = json_parse_string(raw, ap)
					if not ok_e or elem == nil then
						ok_arr = false
						break
					end
					count += 1
					if arr ~= nil then
						arr[count] = elem
					end
					ap = json_skip_ws(raw, nap)
					if ap > len then
						return nil, "unterminated_array"
					end
					local asep = string.byte(raw, ap)
					if asep == 93 then
						pos = ap + 1
						closed = true
						break
					elseif asep == 44 then
						ap = json_skip_ws(raw, ap + 1)
					else
						ok_arr = false
						break
					end
				end
				if arr_overflow then
					log_msg(string.format("[RewindVI][ERR] decode_event_payload: array '%s' exceeded limit %d", tostring(key), MAX_JSON_STR_ARRAY))
					return nil, "str_array_limit"
				elseif ok_arr and closed and arr ~= nil then
					out[key] = arr
				else
					local ok_s, nvp = json_skip_value(raw, arr_start, 1)
					if not ok_s then
						return nil, "bad_array"
					end
					pos = nvp
				end
			end
		elseif string.sub(raw, pos, pos + 3) == "true" then
			out[key] = true
			pos += 4
		elseif string.sub(raw, pos, pos + 4) == "false" then
			out[key] = false
			pos += 5
		elseif string.sub(raw, pos, pos + 3) == "null" then
			out[key] = nil
			pos += 4
		elseif b == 45 or (b >= 48 and b <= 57) then
			local _, ne = string.find(raw, "^%-?%d+%.?%d*[eE]?[+%-]?%d*", pos)
			if ne ~= nil then
				local nval = tonumber(string.sub(raw, pos, ne))
				if nval ~= nil then
					out[key] = nval
				end
				pos = ne + 1
			else
				return nil, "bad_number"
			end
		else
			local ok_s, nvp = json_skip_value(raw, pos, 1)
			if not ok_s then
				return nil, "bad_value"
			end
			pos = nvp
		end
		pos = json_skip_ws(raw, pos)
		if pos > len then
			return nil, "unterminated_object"
		end
		local sep = string.byte(raw, pos)
		if sep == 125 then
			return out, nil
		elseif sep == 44 then
			pos = json_skip_ws(raw, pos + 1)
		else
			return nil, "expected_comma_or_brace"
		end
	end
	return nil, "truncated_object"
end

local function copy_cfg_in_place(dst: any, src: any)
	if type(dst) ~= "table" or type(src) ~= "table" or dst == src then
		return
	end
	for k in pairs(dst) do
		if src[k] == nil then
			dst[k] = nil
		end
	end
	for k, v in pairs(src) do
		if type(v) == "table" then
			if k == "rewind_speeds" and type(dst.rewind_speeds) == "table" then
				local arr = dst.rewind_speeds
				for i = 1, #v do
					arr[i] = v[i]
				end
				for i = #v + 1, #arr do
					arr[i] = nil
				end
			elseif k == "key_mods" then
				local km: { [string]: number } = {}
				for ak, av in pairs(v) do
					km[ak] = av
				end
				dst[k] = km
			else
				local cp: { any } = {}
				for i = 1, #v do
					cp[i] = v[i]
				end
				dst[k] = cp
			end
		else
			dst[k] = v
		end
	end
end

local function mirror_storage_only(c: any): boolean
	if vise == nil or type(vise.storage) ~= "table" or type(vise.storage.set) ~= "function" then
		return false
	end
	local clean = config.sanitize(c, keys_mod)
	local ok, res = pcall(vise.storage.set, config.CONFIG_KEY, clean)
	return ok and res ~= false
end

local function emit_event(name: string, payload: any?): boolean
	if vise == nil or type(vise.events) ~= "table" or type(vise.events.emit) ~= "function" then
		return false
	end
	local ok = pcall(vise.events.emit, name, payload or {})
	return ok
end

-- ---- Single-instance startup: config, probe cache, safe hot-reload restore ----

local cfg = config.load(keys_mod)
local probe_cache = config.get_probe_cache()
local probe_done_for_build = false

if type(probe_cache) == "table" and probe_cache.probe_build == cfg.probe_build_id then
	natives.apply_calibration(probe_cache)
	probe_done_for_build = (probe_cache.probe_done == true)
end

-- Restore ONLY safe non-override UI/metadata across hot-reload (never menu_open/capturing/active overrides!).
if vise ~= nil and type(vise.hot) == "table" and type(vise.hot.take) == "function" then
	local ok, kept = pcall(vise.hot.take)
	if ok and type(kept) == "table" then
		if type(kept.bookmark_slot) == "number" then
			local s = math.floor(kept.bookmark_slot)
			if s >= 0 and s <= 9 then
				cfg.bookmark_slot = s
			end
		end
		if kept.bookmark_mode == "static" or kept.bookmark_mode == "kinetic" then
			cfg.bookmark_mode = kept.bookmark_mode
			cfg.preserve_velocity = (kept.bookmark_mode == "kinetic")
		end
		if type(kept.preserve_velocity) == "boolean" then
			cfg.preserve_velocity = kept.preserve_velocity
			cfg.bookmark_mode = if kept.preserve_velocity then "kinetic" else "static"
		end
		if type(kept.hud_visible) == "boolean" then
			cfg.hud_visible = kept.hud_visible
			cfg.dev_hud_visible = kept.hud_visible
		end
		if type(kept.dev_hud_visible) == "boolean" then
			cfg.dev_hud_visible = kept.dev_hud_visible
			cfg.hud_visible = kept.dev_hud_visible
		end
		if type(kept.slowmo_speed) == "number" and kept.slowmo_speed == kept.slowmo_speed then
			local spd = config.round_speed(kept.slowmo_speed)
			cfg.slowmo_speed = spd
			cfg.timescale_factor = spd
		end
		if kept.slowmo_backend == "timescale" or kept.slowmo_backend == "focus" then
			cfg.slowmo_backend = kept.slowmo_backend
		end
		if kept.ts_backend == "splitclock" or kept.ts_backend == "hardstop" then
			cfg.ts_backend = kept.ts_backend
		end
		if type(kept.ts_mask) == "number" then
			local m = math.floor(kept.ts_mask)
			if m >= 1 and m <= 31 then
				cfg.ts_mask = m
			end
		end
		if type(kept.ts_freeze_fc) == "boolean" then
			cfg.ts_freeze_fc = kept.ts_freeze_fc
		end
		if type(kept.rewind_speed_idx) == "number" then
			local idx = math.floor(kept.rewind_speed_idx)
			local max_i = (type(cfg.rewind_speeds) == "table" and #cfg.rewind_speeds) or 4
			if idx >= 1 and idx <= max_i then
				cfg.rewind_speed_idx = idx
			end
		end
		if type(kept.rewind_enabled) == "boolean" then
			cfg.rewind_enabled = kept.rewind_enabled
		end
		-- Only trust probe_done when backed by matching persistent probe_cache (Defect #22).
		if probe_cache ~= nil and probe_cache.probe_done == true and probe_cache.probe_build == cfg.probe_build_id then
			probe_done_for_build = true
		end
	end
end

-- Pre-allocate clock, unified per-entity timeline (ONCE), and all subsystems.
local clk = clock_mod.new({ unit = natives.cal.clock_unit or "ms" })
local rb = ringbuf_mod.new({ horizon_s = cfg.rewind_horizon_s, math3d = math3d })
local hud = hud_mod.new({ dev_hud_visible = cfg.dev_hud_visible, visible = cfg.dev_hud_visible, auto_attach = true })
local function resolve_vk_byte(raw: any): number
	local vk = keys_mod.normalize_vk(raw)
	if type(vk) == "number" and vk > 0 and vk <= 255 then
		return math.floor(vk)
	end
	return 0
end

local sm = slowmo_mod.new(natives, math3d, cfg)
local ts = timestop_mod.new({
	natives = natives,
	math3d = math3d,
	ringbuf = rb,
	cfg = cfg,
	log = log_msg,
	get_slowmo_scale = function(): number
		return sm:get_active_speed_for_grace()
	end,
	on_splitclock_cmd = function(payload: any): boolean
		return emit_event("rewindvi:splitclock_cmd", payload)
	end,
})
local rw = rewind_mod.new({
	natives = natives,
	math3d = math3d,
	clock = clock_mod,
	ringbuf = rb,
	cfg = cfg,
	log = log_msg,
	on_world_scan = function(seq: number, px: number, py: number, pz: number, radius: number, max_veh: number, max_ped: number, max_obj: number)
		return emit_event("rewindvi:world_scan", {
			seq = seq,
			px = px,
			py = py,
			pz = pz,
			radius = radius,
			max_veh = max_veh,
			max_ped = max_ped,
			max_obj = max_obj,
		})
	end,
	yield_frame = function()
		if vise ~= nil and type(vise.wait) == "function" then
			vise.wait(0)
		elseif type(WAIT) == "function" then
			WAIT(0)
		end
	end,
})
local bm = bookmark_mod.new(natives, math3d, cfg)

local probe_ref: any = nil
local menu: any = nil
local fsm: any = nil

local segment_id = 0
local pending_discont = false
local pending_bm_jump = false
local pending_frozen_bound = false
local pending_test_error = false
local self_test_fired = false

local last_ped: any = nil
local last_valid_ped: any = nil
local last_veh: any = nil
local cur_ped: any = nil
local cur_veh: any = nil
local cur_mover: any = nil
local cur_is_veh = false
local was_dead = false
local was_switching = false
local slowmo_user_enabled = false
local focus_exit_until_s = -1.0
local frozen_start_stamp: number? = nil
local unloaded = false

-- Storage / INI bridge debounce & per-frame C++ menu lock state
local ini_bridge_attached = false
local ini_loaded_received = false
local native_ui_fallback_due_s = clock_mod.now_seconds() + NATIVE_UI_FALLBACK_S
local menu_lock_bridge_ready = false
local vm_page_ready = false
local menu_lock_sent_active = false
local menu_lock_last_hb_s = -10.0
local menu_lock_logged_for_open = false
local save_dirty = false
local save_due_s = 0.0

-- Input edge latches (pre-allocated once — zero per-tick allocations)
local prev_rewind_held = false
local pending_skip_freeze = false
local pending_skip_panic = false
local was_menu_open = false
local vicemenu_open = false
local was_vicemenu_open = false
local alt_slowmo_guard = { active = false, start_s = 0.0, dirty = false, wait_release = false, held_before = {} }
local vm_capture = {
	active = false,
	mode = "", -- "kb" | "pad"
	action = "",
	cfg_key = "",
	start_s = 0.0,
	deadline_s = 0.0,
	min_arm_s = 0.0,
	wait_release = true,
	pending_mod_vk = 0,
	pending_mods = 0,
	last_prompt = "",
	grace_active = false,
	grace_until_s = -1.0,
	pad_len = 0,
	pad_btns = { "", "", "" },
	pad_seen = {} :: { [string]: boolean },
	kb_prev = {} :: { [string]: boolean },
	kb_down = {} :: { [string]: boolean },
	kb_edge = {} :: { [string]: boolean },
	kb_meta = {} :: { [string]: any },
	get_mods = nil :: any,
	set_mods = nil :: any,
	start_kb = nil :: any,
	clear_kb = nil :: any,
	eval_combos = nil :: any,
	key_hit = nil :: any,
	key_down_b = nil :: any,
}
for i = 1, #KEY_ACTION_META do
	local m = KEY_ACTION_META[i]
	vm_capture.kb_meta[m.action] = m
	vm_capture.kb_prev[m.action] = false
	vm_capture.kb_down[m.action] = false
	vm_capture.kb_edge[m.action] = false
end
local MENU_NAV_CLEAR_VKS: { [number]: boolean } = {
	[0x08] = true, -- Backspace
	[0x0D] = true, -- Enter
	[0x1B] = true, -- Escape
	[0x25] = true, -- Left
	[0x26] = true, -- Up
	[0x27] = true, -- Right
	[0x28] = true, -- Down
}
local PAD_ACTION_META = keys_mod.PAD_ACTIONS
local prev_pad: { [string]: boolean } = {}
local cur_pad_down: { [string]: boolean } = {}
local cur_pad_edge: { [string]: boolean } = {}
local cur_pad_len: { [string]: number } = {}
for i = 1, #PAD_ACTION_META do
	local act = PAD_ACTION_META[i].action
	prev_pad[act] = false
	cur_pad_down[act] = false
	cur_pad_edge[act] = false
	cur_pad_len[act] = 0
end

-- Pre-allocated HUD snapshot table (zero per-tick heap allocations)
local hud_snap = {
	state = "IDLE",
	resume_frozen = false,
	resume_slowmo = false,
	rewind_speed = 1.0,
	slowmo_backend = cfg.slowmo_backend,
	slowmo_speed = cfg.slowmo_speed,
	slowmo_status = "",
	preserve_velocity = (cfg.preserve_velocity ~= false),
	bm_slot = 0,
	bm_mode = cfg.bookmark_mode,
	bm_saved = false,
	focus_just_exited = false,
	focus_meter = 0.0,
	focus_min = 0.0,
	focus_max = 0.0,
	focus_rearm = 0,
	tick_hz = 0.0,
	avg_ms = 0.0,
	mem_kb = 0.0,
	segment_id = 0,
	probe_running = false,
	probe_stage = 0,
	probe_total = 4,
	probe_label = "",
	self_count = 0,
	self_sec = 0.0,
	world_count = 0,
	world_sec = 0.0,
	sparse_count = 0,
	rewind_enabled = (cfg.rewind_enabled == true),
	ts_backend = ts:get_active_backend(),
	ts_zero_tick = false,
	ts_fallback = false,
}

-- Perf telemetry & RWVI_TELEM_V1 rolling frame-time buffer (pre-allocated once — zero per-tick allocations)
local perf_elapsed_s = 0.0
local perf_frames = 0
local perf_sum_ms = 0.0
local perf_max_ms = 0.0
local hud_perf_elapsed_s = 0.0
local hud_perf_frames = 0
local hud_perf_sum_ms = 0.0
local last_avg_ms = 0.0
local last_mem_kb = 0.0
local last_tick_err_log_s = -10.0
local last_tick_err_cleanup_s = -10.0
local last_mem_reset_log_s = -10.0
local last_oom_recover_s = -10.0

local frame_us_ring = table.create(TELEM_RING_CAP, 0)
local frame_us_sorted = table.create(TELEM_RING_CAP, 0)
local frame_us_count = 0
local frame_us_head = 0
local total_tick_count = 0
local over5ms_count = 0
local pcall_error_count = 0
local last_err_str = ""
local telem_start_s = clock_mod.now_seconds()
local telem_last_emit_s = -10.0
local telem_last_fsm = -1
local telem_dirty_err = false
local telem_payload = {
	uptime_ms = 0,
	tick_count = 0,
	build_id = cfg.probe_build_id,
	fsm = 1,
	mode_flags = 0,
	flags = RWVI_TF_LUAU_ATTACHED,
	tick_hz = 0.0,
	us_min = 0,
	us_mean = 0,
	us_p95 = 0,
	us_p99 = 0,
	us_max = 0,
	slowmo_x1000 = 300,
	rewind_x1000 = 1000,
	luau_kb = 0,
	buf_bytes = rb:memory_bytes(),
	self_n = 0,
	world_n = 0,
	sparse_n = 0,
	entities = 0,
	seg = 0,
	pcall_errs = 0,
	native_fails = 0,
	over5ms = 0,
	focus = 0.0,
	drift_m = 0.0,
	last_err = "",
}
local menu_sync_payload: { [string]: any } = {}

local function bump_segment(mark_discont: boolean?)
	segment_id = (segment_id + 1) % SEG_MOD
	if mark_discont then
		pending_discont = true
	end
end

local function resync_clock_to_stamp(target_stamp: number, now_s: number)
	clk.base_stamp = clock_mod.u32_add(target_stamp, 0)
	clk.origin_s = now_s
	clk.last_s = now_s
	clk.t_stamp = clk.base_stamp
	clk.raw_dt = 0.0
	clk.dt = 0.0
end

local function toast(msg: string, dur_s: number?)
	pcall(hud.toast, hud, msg, dur_s)
end

local function debounced_save(delay_s: number?)
	local d = if type(delay_s) == "number" and delay_s >= 0.0 then delay_s else DEFAULT_SAVE_DEBOUNCE_S
	save_dirty = true
	save_due_s = clock_mod.now_seconds() + d
end

local function flush_save(force: boolean?): boolean
	if not force and not save_dirty then
		return true
	end
	save_dirty = false
	save_due_s = 0.0
	local ok, res = pcall(config.save, cfg, keys_mod)
	return ok and res == true
end

local function set_menu_status(msg: string, warn: boolean?)
	if menu ~= nil and type(menu.set_status) == "function" then
		pcall(menu.set_status, menu, msg, warn)
	end
end

local function record_error(msg: string)
	pcall_error_count += 1
	local s = if type(msg) == "string" then msg else tostring(msg)
	if #s > 95 then
		s = string.sub(s, 1, 95)
	end
	last_err_str = s
	telem_dirty_err = true
end

local function compute_frame_us_stats(): (number, number, number, number, number)
	local n = frame_us_count
	if n <= 0 then
		return 0, 0, 0, 0, 0
	end
	local sum = 0
	for i = 1, n do
		local v = frame_us_ring[i]
		sum += v
		-- Insertion sort into reused frame_us_sorted (zero allocations; n <= 128 at 2 Hz)
		local j = i - 1
		while j >= 1 and frame_us_sorted[j] > v do
			frame_us_sorted[j + 1] = frame_us_sorted[j]
			j -= 1
		end
		frame_us_sorted[j + 1] = v
	end
	local idx95 = math.max(1, math.min(n, math.ceil(n * 0.95)))
	local idx99 = math.max(1, math.min(n, math.ceil(n * 0.99)))
	return frame_us_sorted[1], math.floor(sum / n + 0.5), frame_us_sorted[idx95], frame_us_sorted[idx99], frame_us_sorted[n]
end

-- ---- Optional native C++17 rewind engine IPC state (RewindVI_Rewind.asi) ----
-- Zero-alloc reused command tables; falls back cleanly to Luau packed-buffer rewind if absent/unsupported.
local native_rw_ready = false
local native_rw_active = false
local native_rw_build = 0
local native_rw_rewinding = false
local native_rw_active_cnt = 0
local native_rw_tracks = 0
local native_rw_span_s = 0.0
local native_rw_speed = 1.0
local native_rw_reborn = 0
local native_rw_ghosts = 0
local native_rw_explosions = 0
local native_rw_particles = 0
local native_rw_last_err = ""
local native_rw_last_err_log_s = -10.0

local rw_cmd_ping = {}
local rw_cmd_start = { cmd = "start", speed = 1.0 }
local rw_cmd_stop = { cmd = "stop" }
local rw_cmd_speed = { cmd = "speed", speed = 1.0 }
local rw_cmd_reset = { cmd = "reset" }
local rw_cmd_panic = { cmd = "panic" }
local rw_cmd_cfg = {
	cmd = "config",
	standalone_input = false,
	enabled = true,
	speed = 1.0,
	horizon_s = 15.0,
	audio = true,
	camera = true,
}

local function emit_rw_ping()
	emit_event("rewindvi:rw_ping", rw_cmd_ping)
end

local function send_native_rw_config()
	if not native_rw_ready then
		return
	end
	rw_cmd_cfg.standalone_input = false
	rw_cmd_cfg.enabled = (cfg.rewind_enabled == true)
	rw_cmd_cfg.speed = rw:get_speed_mult()
	rw_cmd_cfg.horizon_s = tonumber(cfg.rewind_horizon_s) or 15.0
	rw_cmd_cfg.audio = true
	rw_cmd_cfg.camera = true
	emit_event("rewindvi:rw_cmd", rw_cmd_cfg)
end

local function send_native_rw_speed(spd: number)
	if not native_rw_ready then
		return
	end
	rw_cmd_speed.speed = spd
	emit_event("rewindvi:rw_cmd", rw_cmd_speed)
end

local function send_native_rw_reset()
	if not native_rw_ready then
		return
	end
	emit_event("rewindvi:rw_cmd", rw_cmd_reset)
end

local function send_native_rw_panic()
	if native_rw_ready or native_rw_active then
		native_rw_active = false
		native_rw_rewinding = false
		emit_event("rewindvi:rw_cmd", rw_cmd_panic)
	end
end

local function emit_telemetry(now_s: number, force: boolean?)
	local st_name = fsm:get_state()
	local fsm_code = RWVI_FSM_CODES[st_name] or 0
	local need = (force == true)
		or telem_dirty_err
		or (fsm_code ~= telem_last_fsm)
		or (now_s < telem_last_emit_s)
		or ((now_s - telem_last_emit_s) >= TELEM_EMIT_INTERVAL_S)
	if not need then
		return
	end

	local rf, rs = fsm:get_flags()
	local sm_tel = sm:get_telemetry()
	local ts_tel = ts:get_telemetry()
	local self_n, world_n, sparse_n = rb:counts()
	if native_rw_ready then
		self_n = native_rw_active_cnt
		world_n = native_rw_tracks
		sparse_n = native_rw_reborn + native_rw_ghosts + native_rw_explosions + native_rw_particles
	end

	local active_ents = world_n

	local flags = RWVI_TF_LUAU_ATTACHED
	if hud:is_visible() then flags += RWVI_TF_DEV_HUD_VISIBLE end
	if cfg.ui_mode == "vicemenu" then flags += RWVI_TF_UI_VICEMENU end
	if cfg.preserve_velocity ~= false then flags += RWVI_TF_PRESERVE_VEL end
	if probe_ref:is_running() then flags += RWVI_TF_PROBE_RUNNING end
	if pcall_error_count > 0 or (natives.get_native_fail_count and natives.get_native_fail_count() > 0) then
		flags += RWVI_TF_ERROR_STATE
	end

	local mflags = 0
	if sm_tel.backend == "focus" then mflags += RWVI_MF_SM_FOCUS_BACKEND end
	if rf then mflags += RWVI_MF_RESUME_FROZEN end
	if rs then mflags += RWVI_MF_RESUME_SLOWMO end
	if sm_tel.fallback_active or ts_tel.fallback_active then mflags += RWVI_MF_FALLBACK_ACTIVE end

	local us_min, us_mean, us_p95, us_p99, us_max = compute_frame_us_stats()
	local uptime_ms = if now_s >= telem_start_s then math.floor((now_s - telem_start_s) * 1000.0 + 0.5) else 0
	local tp = telem_payload
	tp.uptime_ms = uptime_ms
	tp.tick_count = total_tick_count
	tp.build_id = cfg.probe_build_id or 0
	tp.fsm = fsm_code
	tp.mode_flags = mflags
	tp.flags = flags
	tp.tick_hz = clk.hz_ema or 0.0
	tp.us_min = us_min
	tp.us_mean = us_mean
	tp.us_p95 = us_p95
	tp.us_p99 = us_p99
	tp.us_max = us_max
	tp.slowmo_x1000 = math.floor((sm_tel.speed or 0.0) * 1000.0 + 0.5)
	tp.rewind_x1000 = math.floor((rw:get_speed_mult() or 1.0) * 1000.0 + 0.5)
	tp.luau_kb = math.floor(last_mem_kb + 0.5)
	tp.buf_bytes = rb:memory_bytes()
	tp.self_n = self_n
	tp.world_n = world_n
	tp.sparse_n = sparse_n
	tp.entities = active_ents
	tp.seg = segment_id
	tp.pcall_errs = pcall_error_count
	tp.native_fails = (natives.get_native_fail_count and natives.get_native_fail_count()) or 0
	tp.over5ms = over5ms_count
	tp.focus = sm_tel.cur_meter or 0.0
	tp.drift_m = ts_tel.max_drift_m or 0.0
	tp.last_err = last_err_str

	emit_event("rewindvi:telemetry", tp)
	telem_last_emit_s = now_s
	telem_last_fsm = fsm_code
	telem_dirty_err = false
end

local function is_pad_combo_empty(combo: any): boolean
	return type(combo) ~= "table" or #combo == 0
end

local function would_lock_out_kb(cfg_key: string, new_vk: number): boolean
	if new_vk ~= 0 then
		return false
	end
	if cfg_key == "key_menu" then
		return is_pad_combo_empty(cfg.pad_menu)
	elseif cfg_key == "key_panic" then
		return is_pad_combo_empty(cfg.pad_panic)
	end
	return false
end

local function would_lock_out_pad(cfg_key: string, new_combo: any): boolean
	if not is_pad_combo_empty(new_combo) then
		return false
	end
	if cfg_key == "pad_menu" then
		return keys_mod.normalize_vk(cfg.key_menu) == 0
	elseif cfg_key == "pad_panic" then
		return keys_mod.normalize_vk(cfg.key_panic) == 0
	end
	return false
end

vm_capture.get_mods = function(action: string): number
	if type(cfg.key_mods) ~= "table" then
		return 0
	end
	return keys_mod.normalize_key_mods(cfg.key_mods[action])
end

vm_capture.set_mods = function(action: string, mods: number)
	if type(cfg.key_mods) ~= "table" then
		cfg.key_mods = {}
	end
	local m = keys_mod.normalize_key_mods(mods)
	cfg.key_mods[action] = if m > 0 then m else nil
end

local function notify_kb_conflict(action: string, vk: number, ok_s: boolean?)
	local lbl = keys_mod.format_key_bind(vk, vm_capture.get_mods(action))
	local msg = if vk == 0 then ("Bind cleared: " .. action) else string.format("Bind changed: %s -> %s", action, lbl)
	if vk ~= 0 then
		local conflicts = keys_mod.find_key_conflicts(cfg)
		local list = conflicts[action]
		if type(list) == "table" and #list > 0 then
			msg ..= " (conflict: " .. table.concat(list, ",") .. ")"
		end
	end
	if ok_s == false then
		msg ..= " (save FAILED!)"
	end
	toast(msg, 3.0)
end

local function notify_pad_conflict(action: string, combo: any, ok_s: boolean?)
	local empty = is_pad_combo_empty(combo)
	local msg = if empty then ("Bind cleared: " .. action) else string.format("Bind changed: %s -> %s", action, keys_mod.format_pad_combo(combo))
	if not empty then
		local conflicts = keys_mod.find_pad_conflicts(cfg)
		local list = conflicts[action]
		if type(list) == "table" and #list > 0 then
			msg ..= " (conflict: " .. table.concat(list, ",") .. ")"
		end
	end
	if ok_s == false then
		msg ..= " (save FAILED!)"
	end
	toast(msg, 3.0)
end

local function is_rewind_enabled(): boolean
	return cfg.rewind_enabled == true
end

local prev_rewind_enabled = is_rewind_enabled()

local _cg_fn: any = if type(getfenv) == "function" then (getfenv(0) :: any).collectgarbage else nil

local function try_gc_step(units: number)
	if type(_cg_fn) == "function" then
		pcall(_cg_fn, "step", units)
	end
end

local function try_gc_collect()
	if type(_cg_fn) == "function" then
		pcall(_cg_fn, "collect")
	end
end

local function get_heap_kb(): number?
	if type(_cg_fn) == "function" then
		local ok, kb = pcall(_cg_fn, "count")
		if ok and type(kb) == "number" and kb == kb then
			return kb
		end
	end
	return nil
end

local function apply_rewind_enabled_state(want: boolean, send_cfg: boolean?)
	local on = (want == true)
	local was = prev_rewind_enabled
	cfg.rewind_enabled = on
	prev_rewind_enabled = on
	hud_snap.rewind_enabled = on

	if not on then
		prev_rewind_held = false
		if fsm ~= nil and fsm:get_state() == "REWINDING" then
			local rf, rs = fsm:get_flags()
			local ok_end = pcall(fsm.dispatch, fsm, "rewind_end")
			if (not ok_end) or fsm:get_state() == "REWINDING" then
				if native_rw_active then
					emit_event("rewindvi:rw_cmd", rw_cmd_stop)
					native_rw_active = false
					native_rw_rewinding = false
				end
				if not rf and not rs then
					slowmo_user_enabled = false
				end
				pcall(fsm.reset_to_idle, fsm, "rewind_disabled")
			end
		elseif native_rw_active then
			emit_event("rewindvi:rw_cmd", rw_cmd_stop)
			native_rw_active = false
			native_rw_rewinding = false
		end

		if send_cfg ~= false then
			send_native_rw_config()
		end
		if rw ~= nil and type(rw.set_enabled) == "function" then
			pcall(rw.set_enabled, rw, false)
		end
		if rb ~= nil and type(rb.release) == "function" then
			pcall(rb.release, rb)
		end
		if was then
			native_rw_rewinding = false
			native_rw_active_cnt = 0
			native_rw_tracks = 0
			native_rw_span_s = 0.0
			native_rw_reborn = 0
			native_rw_ghosts = 0
			native_rw_explosions = 0
			native_rw_particles = 0
			try_gc_collect()
			log_msg("[RewindVI] Rewind disabled (buffers released)")
		end
	else
		if send_cfg ~= false then
			send_native_rw_config()
		end
		if rw ~= nil and type(rw.set_enabled) == "function" then
			pcall(rw.set_enabled, rw, true)
		end
		if not was then
			log_msg("[RewindVI] Rewind enabled")
		end
	end
end
local function emit_menu_sync()
	if cfg.ui_mode ~= "vicemenu" then
		return
	end
	local mp = menu_sync_payload
	mp.ui_mode = cfg.ui_mode
	mp.dev_hud_visible = (cfg.dev_hud_visible == true)
	mp.slowmo_speed = cfg.slowmo_speed
	mp.slowmo_backend = cfg.slowmo_backend
	mp.slowmo_keep_on_action = (cfg.slowmo_keep_on_action ~= false)
	mp.preserve_velocity = (cfg.preserve_velocity ~= false)
	mp.rewind_speed_idx = cfg.rewind_speed_idx
	mp.rewind_enabled = is_rewind_enabled()
	mp.ts_backend = cfg.ts_backend
	mp.ts_auto_fallback = (cfg.ts_auto_fallback ~= false)
	mp.bookmark_slot = cfg.bookmark_slot
	mp.bookmark_in_veh_policy = cfg.bookmark_in_veh_policy
	mp.bm_post_repair_vehicle = (cfg.bm_post_repair_vehicle ~= false)
	mp.bm_post_heal_player = (cfg.bm_post_heal_player ~= false)
	mp.bm_post_clear_wanted = (cfg.bm_post_clear_wanted == true)
	mp.bm_post_refill_stamina = (cfg.bm_post_refill_stamina == true)
	mp.bm_post_refill_focus = (cfg.bm_post_refill_focus == true)
	mp.bm_post_extinguish_fire = (cfg.bm_post_extinguish_fire == true)
	mp.bm_post_flip_upright = (cfg.bm_post_flip_upright == true)
	-- Push live display labels for all 14 keyboard actions and 13 gamepad actions.
	for i = 1, #KEY_ACTION_META do
		local meta = KEY_ACTION_META[i]
		local field = "kb_" .. meta.action
		if vm_capture.active and vm_capture.mode == "kb" and vm_capture.action == meta.action then
			local pm = if vm_capture.pending_mods > 0 then keys_mod.format_key_mods(vm_capture.pending_mods) .. "+..." else "Press key..."
			mp[field] = pm
		else
			mp[field] = keys_mod.format_key_bind(cfg[meta.cfg_key], vm_capture.get_mods(meta.action))
		end
	end
	for i = 1, #PAD_ACTION_META_TOP do
		local meta = PAD_ACTION_META_TOP[i]
		local field = "gp_" .. meta.action
		if vm_capture.active and vm_capture.mode == "pad" and vm_capture.action == meta.action then
			if vm_capture.pad_len > 0 then
				local parts = {}
				for j = 1, vm_capture.pad_len do
					parts[j] = vm_capture.pad_btns[j]
				end
				mp[field] = table.concat(parts, "+") .. "..."
			else
				mp[field] = "Press buttons..."
			end
		else
			mp[field] = keys_mod.format_pad_combo(cfg[meta.cfg_key])
		end
	end
	emit_event("rewindvi:menu_sync", mp)
end

local function sync_live_modules_from_cfg()
	local vis = cfg.dev_hud_visible == true
	cfg.hud_visible = vis
	pcall(hud.set_visible, hud, vis)
	pcall(sm.set_backend, sm, cfg.slowmo_backend, cur_ped, clock_mod.now_seconds())
	pcall(sm.set_speed, sm, cfg.slowmo_speed)
	pcall(bm.set_slot, bm, cfg.bookmark_slot)
	pcall(bm.set_mode, bm, if cfg.preserve_velocity ~= false then "kinetic" else "static")
	if type(rb.set_horizon_s) == "function" then
		pcall(rb.set_horizon_s, rb, cfg.rewind_horizon_s)
	end
	pcall(rw.set_speed_idx, rw, cfg.rewind_speed_idx)
	apply_rewind_enabled_state(is_rewind_enabled(), false)
	pcall(ts.set_backend, ts, cfg.ts_backend)
	if type(ts.sync_splitclock_keys) == "function" then
		pcall(ts.sync_splitclock_keys, ts)
	end
	send_native_rw_config()
	if menu ~= nil and type(menu._refresh_conflicts) == "function" then
		pcall(menu._refresh_conflicts, menu)
	end
	emit_menu_sync()
end

local function reset_cfg_preserving_ui_mode(): any
	local kept_ui_mode = if cfg.ui_mode == "native" then "native" else "vicemenu"
	local defaults = config.reset_defaults()
	defaults.ui_mode = kept_ui_mode
	return defaults
end

local function apply_setting_from_ui(key: string, value: any, from_event: boolean): boolean
	if type(key) ~= "string" then
		return false
	end
	-- Strictly reject config-only ui_mode from any runtime UI event or menu action.
	if key == "ui_mode" then
		return false
	end
	if MENU_ACTION_BOOL_KEYS[key] then
		if type(value) ~= "boolean" then
			return false
		end
		cfg[key] = value
		if key == "dev_hud_visible" then
			cfg.hud_visible = value
			pcall(hud.set_visible, hud, value)
		elseif key == "preserve_velocity" then
			cfg.bookmark_mode = if value then "kinetic" else "static"
			pcall(bm.set_mode, bm, cfg.bookmark_mode)
		elseif key == "rewind_enabled" then
			apply_rewind_enabled_state(value, true)
			toast(if value then "Rewind enabled" else "Rewind is disabled", 1.8)
		end
	elseif key == "slowmo_speed" then
		if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			return false
		end
		local spd = config.round_speed(value)
		cfg.slowmo_speed = spd
		cfg.timescale_factor = spd
		pcall(sm.set_speed, sm, spd)
	elseif key == "slowmo_backend" then
		if value ~= "timescale" and value ~= "focus" then
			return false
		end
		cfg.slowmo_backend = value
		pcall(sm.set_backend, sm, value, cur_ped, clock_mod.now_seconds())
	elseif key == "rewind_speed_idx" then
		if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			return false
		end
		local max_i = if type(cfg.rewind_speeds) == "table" and #cfg.rewind_speeds > 0 then #cfg.rewind_speeds else 4
		local idx = math.floor(value)
		if idx < 1 then idx = 1 end
		if idx > max_i then idx = max_i end
		cfg.rewind_speed_idx = idx
		pcall(rw.set_speed_idx, rw, idx)
		send_native_rw_speed(rw:get_speed_mult())
	elseif KEY_CFG_TO_META[key] ~= nil then
		local meta = KEY_CFG_TO_META[key]
		if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			return false
		end
		local vk: number?
		if from_event then
			vk = keys_mod.choice_index_to_vk(value)
		else
			vk = keys_mod.normalize_vk(value)
		end
		if vk == nil then
			return false
		end
		if vk ~= 0 and not keys_mod.is_capturable_vk(vk) then
			toast("Key not allowed", 2.0)
			emit_menu_sync()
			return false
		end
		if meta.action == "menu" and cfg.ui_mode == "vicemenu" and (vk == 0x0D or vk == 0x08 or vk == 0x65) then
			toast("Menu key can't be Enter/BS/Num5", 2.5)
			emit_menu_sync()
			return false
		end
		if would_lock_out_kb(key, vk) then
			toast("Need KB or Pad bind for " .. meta.action, 2.5)
			emit_menu_sync()
			return false
		end
		cfg[key] = vk
		vm_capture.set_mods(meta.action, 0)
		if (key == "key_freeze" or key == "key_panic") and type(ts.sync_splitclock_keys) == "function" then
			pcall(ts.sync_splitclock_keys, ts)
		end
		notify_kb_conflict(meta.action, vk)
	elseif key == "ts_backend" then
		if value ~= "splitclock" and value ~= "hardstop" then
			return false
		end
		cfg.ts_backend = value
		pcall(ts.set_backend, ts, value)
	elseif key == "ts_mask" then
		if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			return false
		end
		local m = math.floor(value)
		if m < 1 then m = 1 end
		if m > 31 then m = 31 end
		cfg.ts_mask = m
	elseif key == "ts_freeze_fc" then
		if type(value) ~= "boolean" then
			return false
		end
		cfg.ts_freeze_fc = value
	elseif key == "bookmark_slot" then
		if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
			return false
		end
		local slot = math.floor(value)
		if slot < 0 then slot = 0 end
		if slot > 9 then slot = 9 end
		cfg.bookmark_slot = slot
		pcall(bm.set_slot, bm, slot)
	elseif key == "bookmark_in_veh_policy" then
		if value ~= "teleport_vehicle" and value ~= "exit_vehicle" then
			return false
		end
		cfg.bookmark_in_veh_policy = value
	else
		return false
	end

	if from_event or (string.sub(key, 1, 4) ~= "key_" and string.sub(key, 1, 4) ~= "pad_") then
		debounced_save(DEFAULT_SAVE_DEBOUNCE_S)
	end
	emit_menu_sync()
	return true
end

local function attach_ini_bridge()
	if ini_bridge_attached then
		return
	end
	ini_bridge_attached = true
	config.set_ini_bridge({
		label = INI_BRIDGE_LABEL,
		save = function(ini_text: string)
			return emit_event("rewindvi:ini_save", { ini = ini_text })
		end,
	})
end

local function on_probe_complete(results: any)
	local cache = probe_ref:get_cache()
	cache.probe_done = true
	cache.probe_build = cfg.probe_build_id
	probe_cache = cache
	probe_done_for_build = true
	config.set_probe_cache(cache)

	local new_unit = (natives.cal.clock_unit == "us") and "us" or "ms"
	if new_unit ~= clk.unit then
		clk:set_unit(new_unit)
		if type(rw.reset_history) == "function" then
			rw:reset_history("unit_change")
		elseif type(rb.clear_all) == "function" then
			rb:clear_all()
		end
		bump_segment(false)
	end
	if type(results) == "table" and type(results.focus_m_max) == "number" and results.focus_m_max > 0 then
		sm:set_m_max(results.focus_m_max)
	end
	toast(string.format("Probe done (s=%.4g %s)", natives.cal.s_stop, clk.unit), 3.0)
	log_msg(string.format("[RewindVI] Probe saved build=%d unit=%s s_stop=%.4g slot=%d m_max=%.2f",
		cfg.probe_build_id, clk.unit, natives.cal.s_stop, natives.cal.focus_slot, natives.cal.focus_m_max))
end

probe_ref = probe_mod.new({
	build_id = cfg.probe_build_id,
	math3d = math3d,
	log = log_msg,
	on_complete = on_probe_complete,
})

local function safe_restore_entity_phys(ent: any, is_veh: boolean)
	if ent ~= nil and natives.valid_entity(ent) then
		pcall(natives.freeze, ent, false)
		pcall(natives.set_collision, ent, true, true)
		if is_veh then
			pcall(natives.set_vehicle_gravity, ent, true)
		end
	end
end

local function unconditional_safety_net()
	pcall(natives.load_scene_stop)
	pcall(natives.set_time_scale, 1.0)
	pcall(natives.reset_time_scale_effects)
	pcall(natives.pause_clock, false, false)
	local ped: any = nil
	local veh: any = nil
	pcall(function()
		ped = natives.player_ped()
		if ped ~= nil and natives.valid_entity(ped) then
			veh = natives.get_vehicle_using(ped)
		end
	end)
	pcall(natives.reset_focus_safety, ped)
	pcall(natives.safe_call, natives.H.SET_TIMECYCLE_MODIFIER_STRENGTH, "f32->", 1.0)
	safe_restore_entity_phys(ped, false)
	safe_restore_entity_phys(veh, true)
	if last_veh ~= nil and last_veh ~= veh then
		safe_restore_entity_phys(last_veh, true)
	end
end

local function send_menu_lock(active: boolean, now_s: number, force: boolean?)
	if active then
		local need = (force == true)
			or (not menu_lock_sent_active)
			or (now_s < menu_lock_last_hb_s)
			or ((now_s - menu_lock_last_hb_s) >= MENU_LOCK_HEARTBEAT_S)
		if need then
			local mvk = resolve_vk_byte(cfg.key_menu)
			local fvk = resolve_vk_byte(cfg.key_freeze)
			local pvk = resolve_vk_byte(cfg.key_panic)
			emit_event("rewindvi:menu_lock", { open = true, menu_vk = mvk, freeze_vk = fvk, panic_vk = pvk })
			menu_lock_sent_active = true
			menu_lock_last_hb_s = now_s
		end
	else
		if force == true or menu_lock_sent_active then
			local mvk = resolve_vk_byte(cfg.key_menu)
			local fvk = resolve_vk_byte(cfg.key_freeze)
			local pvk = resolve_vk_byte(cfg.key_panic)
			emit_event("rewindvi:menu_lock", { open = false, menu_vk = mvk, freeze_vk = fvk, panic_vk = pvk })
		end
		menu_lock_sent_active = false
		menu_lock_last_hb_s = -10.0
		menu_lock_logged_for_open = false
	end
end

local function clear_menu_control_block(close_menu: boolean?)
	send_menu_lock(false, 0.0, true)
	keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
	if menu ~= nil then
		if close_menu then
			pcall(menu.force_close, menu)
		elseif type(menu.clear_close_grace) == "function" then
			pcall(menu.clear_close_grace, menu)
		end
	end
end

local function cancel_vm_capture(msg: string?, arm_grace: boolean?)
	vm_capture.active = false
	vm_capture.mode = ""
	vm_capture.action = ""
	vm_capture.cfg_key = ""
	vm_capture.pending_mod_vk = 0
	vm_capture.pending_mods = 0
	vm_capture.min_arm_s = 0.0
	vm_capture.last_prompt = ""
	vm_capture.pad_len = 0
	for k in vm_capture.pad_seen do
		vm_capture.pad_seen[k] = nil
	end
	if arm_grace == true then
		vm_capture.grace_active = true
		vm_capture.grace_until_s = clock_mod.now_seconds() + 0.50
	end
	if msg ~= nil then
		toast(msg, 1.8)
	end
end

local function is_oom_error(err: any): boolean
	if type(err) ~= "string" then
		local ok_s, s = pcall(tostring, err)
		if not ok_s or type(s) ~= "string" then
			return false
		end
		err = s
	end
	return string.find(string.lower(err), "memory", 1, true) ~= nil
end

local function clear_rewind_history_safe(reason: string)
	if rw ~= nil and type(rw.reset_history) == "function" then
		pcall(rw.reset_history, rw, reason)
	end
	if not is_rewind_enabled() then
		if rb ~= nil and type(rb.release) == "function" then
			pcall(rb.release, rb)
		end
	elseif rb ~= nil and type(rb.clear_all) == "function" then
		pcall(rb.clear_all, rb)
	end
	pending_discont = false
	pending_bm_jump = false
	pending_frozen_bound = false
end

local function recover_from_oom(reason: string, now_s: number)
	clear_rewind_history_safe(reason)
	try_gc_collect()
	if now_s < last_mem_reset_log_s or (now_s - last_mem_reset_log_s) >= MEM_RESET_LOG_INTERVAL_S then
		last_mem_reset_log_s = now_s
		local after_kb = get_heap_kb() or 0.0
		log_msg(string.format("[RewindVI][WARN] Heap guard cleared rewind history (%s, now=%.0fKB)", reason, after_kb))
	end
end

local function force_cleanup_all(reason: string?)
	local is_panic = (reason == "panic")
	local is_tick_err = (reason == "tick_error")
	pending_skip_freeze = false
	pending_skip_panic = false
	clear_menu_control_block(is_tick_err or is_panic or reason == "event_panic_error")
	if is_panic or is_tick_err or reason == "event_panic_error" then
		cancel_vm_capture(nil)
	end
	pcall(probe_ref.abort, probe_ref, reason or "cleanup")
	pcall(bm.force_cleanup, bm)
	pcall(send_native_rw_panic)
	pcall(rw.force_cleanup, rw)
	pcall(ts.force_cleanup, ts, is_panic)
	pcall(sm.force_cleanup, sm)
	unconditional_safety_net()
	frozen_start_stamp = nil
	-- Reset history cleanly instead of leaving pending_discont=true to re-fire every frame!
	clear_rewind_history_safe(if is_tick_err then "tick_error" else (reason or "cleanup"))
	if is_tick_err then
		try_gc_collect()
	end
	bump_segment(false)
end

local function refresh_player_handles()
	local ped = natives.player_ped()
	local ped_ok = (ped ~= nil and natives.valid_entity(ped))
	local dead = (not ped_ok) or natives.is_dead(ped)
	local veh = (ped_ok and not dead) and natives.get_vehicle_using(ped) or nil
	cur_ped = ped
	cur_veh = veh
	cur_is_veh = (veh ~= nil)
	cur_mover = veh or ped
	return ped, ped_ok, dead, veh
end

-- ---- FSM callbacks wired to actual module exports ----

fsm = fsm_mod.new({
	can_rewind = function(): boolean
		if not is_rewind_enabled() then
			return false
		end
		if native_rw_ready then
			return cur_ped ~= nil and natives.valid_entity(cur_ped) and not natives.is_dead(cur_ped) and (native_rw_span_s >= 0.2 or native_rw_tracks >= 1)
		end
		local self_n = rb:counts()
		return self_n >= 2 and cur_ped ~= nil and natives.valid_entity(cur_ped) and not natives.is_dead(cur_ped) and cur_mover ~= nil and natives.valid_entity(cur_mover)
	end,

	can_restore = function(): boolean
		if not bm:has_slot() then
			toast("BM #" .. tostring(bm:get_slot()) .. " empty", 2.0)
			return false
		end
		return cur_mover ~= nil and natives.valid_entity(cur_mover)
	end,

	prepare_restore = function(_from: string): boolean
		local ok, why = bm:can_start_restore()
		if not ok then
			toast("BM: " .. tostring(why or "unavailable"), 2.0)
		end
		return ok
	end,

	reset_time_and_clock = function(_reason: string?)
		pcall(natives.pause_clock, false, false)
		pcall(natives.set_time_scale, 1.0)
	end,

	enter_frozen = function(from: string)
		local ok, why = ts:enter(cur_ped, cur_mover, cur_is_veh)
		if ok then
			frozen_start_stamp = clk.t_stamp
			if from ~= "TELEPORTING_ABORT" then
				if ts:get_active_backend() == "splitclock" then
					toast("FROZEN (SC)", 1.8)
				else
					toast("FROZEN (HARD s=" .. string.format("%.4g", ts.s_stop_used or 0.0) .. ")", 1.8)
				end
			end
		else
			toast("Freeze failed: " .. tostring(why), 2.5)
			fsm:reset_to_idle("enter_frozen_failed")
		end
	end,

	exit_frozen = function(restore_to_idle: boolean, to: string)
		local now_s = clock_mod.now_seconds()
		ts:exit(restore_to_idle)
		if frozen_start_stamp ~= nil then
			-- Keep post-freeze history contiguous with pre-freeze tape (T2c: no 15 s frozen gap).
			resync_clock_to_stamp(frozen_start_stamp, now_s)
		end
		if restore_to_idle then
			pending_frozen_bound = true
			bump_segment(false)
			toast("RESUMED", 1.2)
		elseif to == "SLOWMO" then
			pending_frozen_bound = true
			bump_segment(false)
		end
		frozen_start_stamp = nil
	end,

	enter_slowmo = function(from: string)
		local now_s = clock_mod.now_seconds()
		local ok: boolean, why: string?
		if sm.active and sm.suspended then
			ok, why = sm:resume(cur_ped, now_s)
		else
			ok, why = sm:enter(cur_ped, now_s)
		end
		if ok then
			slowmo_user_enabled = true
			focus_exit_until_s = -1.0
			if from ~= "TELEPORTING_ABORT" and from ~= "REWINDING_ABORT" then
				toast(string.format("SLOWMO (%s %.2fx)", sm.backend, sm:get_speed()), 1.6)
			end
		else
			slowmo_user_enabled = false
			toast("SlowMo failed: " .. tostring(why), 2.5)
			fsm:reset_to_idle("enter_slowmo_failed")
		end
	end,

	suspend_slowmo = function(to: string)
		sm:suspend(string.lower(tostring(to or "suspended")))
	end,

	exit_slowmo = function(_to: string)
		slowmo_user_enabled = false
		sm:exit()
		focus_exit_until_s = clock_mod.now_seconds() + FOCUS_BADGE_LINGER_S
		toast("SLOWMO OFF", 1.2)
	end,

	enter_rewind = function(_from: string)
		if not is_rewind_enabled() then
			toast("Rewind is disabled", 2.0)
			fsm:reset_to_idle("rewind_disabled")
			return false
		end
		if native_rw_ready then
			rw_cmd_start.speed = rw:get_speed_mult()
			emit_event("rewindvi:rw_cmd", rw_cmd_start)
			native_rw_active = true
			return true
		end
		local ok, err = rw:enter(segment_id, cur_ped, cur_mover, cur_is_veh)
		if not ok then
			toast("Rewind unavailable" .. (err and (": " .. tostring(err)) or ""), 2.0)
			return false
		end
		return true
	end,

	exit_rewind = function(target_mode: string)
		local now_s = clock_mod.now_seconds()
		local stay_frozen = (target_mode == "FROZEN")
		local was_ts_active = ts:is_active()
		local cur_stamp = clk.t_stamp

		if native_rw_ready or native_rw_active then
			emit_event("rewindvi:rw_cmd", rw_cmd_stop)
			native_rw_active = false
			if stay_frozen and not was_ts_active then
				local ok_ts, why_ts = ts:enter(cur_ped, cur_mover, cur_is_veh)
				if not ok_ts then
					slowmo_user_enabled = false
					toast("Freeze failed: " .. tostring(why_ts), 2.5)
					fsm:reset_to_idle("rewind_to_frozen_failed")
					return
				end
			end
			if stay_frozen then
				frozen_start_stamp = cur_stamp
				resync_clock_to_stamp(cur_stamp, now_s)
				pending_frozen_bound = true
				bump_segment(false)
				toast("REWIND -> FROZEN", 1.6)
			else
				resync_clock_to_stamp(cur_stamp, now_s)
				bump_segment(false)
			end
			return
		end

		if stay_frozen and not was_ts_active then
			local ok_ts, why_ts = ts:enter(cur_ped, cur_mover, cur_is_veh)
			if not ok_ts then
				pcall(rw.exit, rw, false, ts, cfg.preserve_velocity)
				slowmo_user_enabled = false
				toast("Freeze failed: " .. tostring(why_ts), 2.5)
				fsm:reset_to_idle("rewind_to_frozen_failed")
				return
			end
		end

		local ok_rw, _out_state = rw:exit(stay_frozen, ts, cfg.preserve_velocity)
		if not ok_rw then
			slowmo_user_enabled = false
			toast("Rewind exit error", 2.2)
			fsm:reset_to_idle("rewind_exit_failed")
			return
		end

		if stay_frozen then
			frozen_start_stamp = cur_stamp
			resync_clock_to_stamp(cur_stamp, now_s)
			pending_frozen_bound = true
			bump_segment(false)
			toast("REWIND -> FROZEN", 1.6)
		else
			resync_clock_to_stamp(cur_stamp, now_s)
			bump_segment(false)
		end
	end,

	save_bookmark = function(from: string)
		local anchor = (from == "FROZEN") and ts:get_anchor() or nil
		local ok, msg = bm:save(nil, cur_ped, cur_mover, cur_is_veh, anchor)
		toast(msg, ok and 2.0 or 2.5)
	end,

	enter_teleport = function(_from: string)
		local now_s = clock_mod.now_seconds()
		local mode, msg = bm:start_restore(nil, cur_ped, cur_mover, cur_is_veh, now_s, cfg)
		toast(msg, 2.2)
		if mode == "instant" then
			if cfg.bm_post_refill_focus == true and sm.active and sm.suspended then
				sm.pre_meter = sm.m_max
			end
			pending_bm_jump = true
			bump_segment(false)
			send_native_rw_reset()
		end
		return mode
	end,

	exit_teleport = function(reason: string)
		if reason ~= "timeout" and cfg.bm_post_refill_focus == true and sm.active and sm.suspended then
			sm.pre_meter = sm.m_max
		end
		pending_bm_jump = true
		bump_segment(false)
		send_native_rw_reset()
		if reason == "timeout" then
			toast("BM timeout rollback", 2.8)
		else
			toast("BM arrived", 1.8)
		end
	end,

	force_cleanup = function(ev: string, prev: string, payload: any?)
		if ev == "panic" or ev == "tick_error" or ev == "event_panic_error" or ev == "external" then
			slowmo_user_enabled = false
		end
		force_cleanup_all(ev)
		log_msg("[RewindVI] Cleanup ev=" .. tostring(ev) .. " from=" .. tostring(prev) .. (payload and (" (" .. tostring(payload) .. ")") or ""))
	end,

	notify = function(ev: string, detail: any?)
		if ev == "toggle_resume_frozen" then
			toast("On release: " .. (detail and "FROZEN" or "no freeze"), 1.5)
		elseif ev == "toggle_resume_slowmo" then
			toast("On release: " .. (detail and "SLOWMO" or "no slowmo"), 1.5)
		elseif ev == "panic" then
			toast("PANIC -> IDLE", 2.0)
		elseif ev == "external" then
			toast("Exit -> IDLE (" .. tostring(detail or "ext") .. ")", 2.5)
		end
	end,
})

-- Native unstyled settings menu: lazily required ONLY when cfg.ui_mode == "native".
local function destroy_native_menu()
	if menu ~= nil then
		clear_menu_control_block(true)
		pcall(menu.destroy, menu)
		menu = nil
	end
end

local function ensure_native_menu_loaded(): any
	if cfg.ui_mode ~= "native" then
		return nil
	end
	if menu ~= nil then
		return menu
	end
	if menu_mod == nil then
		local ok, mod = pcall(require, "rewindvi_menu")
		if not ok or type(mod) ~= "table" then
			log_msg("[RewindVI][ERR] failed to load rewindvi_menu: " .. short_err(mod))
			return nil
		end
		menu_mod = mod
	end
	menu = menu_mod.new({
		cfg = cfg,
		keys = keys_mod,
		config = config,
		auto_attach = true,
		on_change = function(key: string, value: any)
			if key == "__reload__" or key == "__reset__" then
				sync_live_modules_from_cfg()
				return
			end
			if apply_setting_from_ui(key, value, false) then
				return
			end
			if string.sub(key, 1, 4) ~= "key_" and string.sub(key, 1, 4) ~= "pad_" then
				debounced_save(DEFAULT_SAVE_DEBOUNCE_S)
			elseif string.sub(key, 1, 4) == "pad_" then
				for i = 1, #PAD_ACTION_META do
					local meta = PAD_ACTION_META[i]
					if meta.cfg_key == key then
						notify_pad_conflict(meta.action, value, true)
						break
					end
				end
			end
		end,
		on_save = function(_c: any): boolean
			return flush_save(true)
		end,
		on_reload = function(): (boolean, any)
			local loaded = config.load(keys_mod)
			copy_cfg_in_place(cfg, loaded)
			if ini_bridge_attached then
				emit_event("rewindvi:ini_load", {})
			end
			return true, cfg
		end,
		on_reset = function(): (boolean, any)
			return true, reset_cfg_preserving_ui_mode()
		end,
		on_draw_error = function(err: any)
			if is_oom_error(err) then
				local t = clock_mod.now_seconds()
				if t < last_oom_recover_s or (t - last_oom_recover_s) >= MEM_GUARD_COOLDOWN_S then
					last_oom_recover_s = t
					recover_from_oom("menu_draw_oom", t)
				end
			end
		end,
	})
	return menu
end

-- Register safe hot-reload metadata provider (JSON-safe only, NEVER menu_open/capturing/active overrides!).
if vise ~= nil and type(vise.hot) == "table" and type(vise.hot.keep) == "function" then
	pcall(vise.hot.keep, function()
		return {
			bookmark_slot = bm:get_slot(),
			bookmark_mode = bm:get_mode(),
			preserve_velocity = (cfg.preserve_velocity ~= false),
			dev_hud_visible = hud:is_visible(),
			hud_visible = hud:is_visible(),
			slowmo_speed = cfg.slowmo_speed,
			slowmo_backend = sm.backend,
			ts_backend = ts:get_backend(),
			ts_mask = cfg.ts_mask,
			ts_freeze_fc = (cfg.ts_freeze_fc == true),
			rewind_speed_idx = rw:get_speed_idx(),
			rewind_enabled = is_rewind_enabled(),
			probe_done = probe_done_for_build,
			probe_build = cfg.probe_build_id,
		}
	end)
end

-- ---- Console / bus events (all wrapped in pcall!) ----

local function start_probe_safe(reason: string)
	local was_slowmo = (fsm:get_state() == "SLOWMO") or slowmo_user_enabled
	slowmo_user_enabled = false
	if fsm:get_state() ~= "IDLE" then
		fsm:dispatch("external", "probe_start")
	end
	probe_ref:start(reason)
	if was_slowmo then
		toast("Probe started (Slow-Mo off)", 2.8)
	else
		toast("Probe started (" .. reason .. ")", 2.5)
	end
end

local function toggle_dev_hud_and_save()
	local vis = hud:toggle()
	cfg.dev_hud_visible = vis
	cfg.hud_visible = vis
	flush_save(true)
	emit_menu_sync()
	toast(vis and "Dev HUD ON" or "Dev HUD OFF", 1.5)
end

vm_capture.start_kb = function(target: any)
	if type(target) ~= "string" then
		emit_menu_sync()
		return
	end
	local meta = vm_capture.kb_meta[target]
	if meta == nil then
		log_msg("[RewindVI][WARN] capture_kb unknown target=" .. tostring(target))
		emit_menu_sync()
		return
	end
	local now_s = clock_mod.now_seconds()
	vm_capture.active = true
	vm_capture.mode = "kb"
	vm_capture.action = meta.action
	vm_capture.cfg_key = meta.cfg_key
	vm_capture.start_s = now_s
	vm_capture.deadline_s = now_s + CAPTURE_TIMEOUT_S
	vm_capture.min_arm_s = now_s + 0.25
	vm_capture.wait_release = true
	vm_capture.pending_mod_vk = 0
	vm_capture.pending_mods = 0
	vm_capture.last_prompt = "Press key..."
	vm_capture.pad_len = 0
	for k in vm_capture.pad_seen do
		vm_capture.pad_seen[k] = nil
	end
	send_menu_lock(true, now_s, true)
	emit_menu_sync()
	toast(string.format("Press key/combo for %s (5s, Esc cancel)", meta.action), CAPTURE_TIMEOUT_S)
end

vm_capture.clear_kb = function(target: any)
	if type(target) ~= "string" then
		emit_menu_sync()
		return
	end
	local meta = vm_capture.kb_meta[target]
	if meta == nil then
		log_msg("[RewindVI][WARN] clear_kb unknown target=" .. tostring(target))
		emit_menu_sync()
		return
	end
	if would_lock_out_kb(meta.cfg_key, 0) then
		toast("Need KB or Pad bind for " .. meta.action, 2.5)
		emit_menu_sync()
		return
	end
	cfg[meta.cfg_key] = 0
	vm_capture.set_mods(meta.action, 0)
	local ok_s = flush_save(true)
	emit_menu_sync()
	notify_kb_conflict(meta.action, 0, ok_s)
end

local function start_vm_pad_capture(target: any)
	if type(target) ~= "string" then
		emit_menu_sync()
		return
	end
	local meta = PAD_ACTION_TO_META[target]
	if meta == nil then
		log_msg("[RewindVI][WARN] capture_pad unknown target=" .. tostring(target))
		emit_menu_sync()
		return
	end
	local now_s = clock_mod.now_seconds()
	vm_capture.active = true
	vm_capture.mode = "pad"
	vm_capture.action = meta.action
	vm_capture.cfg_key = meta.cfg_key
	vm_capture.start_s = now_s
	vm_capture.deadline_s = now_s + CAPTURE_TIMEOUT_S
	vm_capture.min_arm_s = now_s + 0.25
	vm_capture.wait_release = true
	vm_capture.pending_mod_vk = 0
	vm_capture.pending_mods = 0
	vm_capture.last_prompt = "Press buttons..."
	vm_capture.pad_len = 0
	for k in vm_capture.pad_seen do
		vm_capture.pad_seen[k] = nil
	end
	send_menu_lock(true, now_s, true)
	emit_menu_sync()
	toast(string.format("Press pad buttons for %s (5s, Esc cancel)", meta.action), CAPTURE_TIMEOUT_S)
end

local function clear_vm_pad_bind(target: any)
	if type(target) ~= "string" then
		emit_menu_sync()
		return
	end
	local meta = PAD_ACTION_TO_META[target]
	if meta == nil then
		log_msg("[RewindVI][WARN] clear_pad unknown target=" .. tostring(target))
		emit_menu_sync()
		return
	end
	if would_lock_out_pad(meta.cfg_key, {}) then
		toast("Need KB or Pad bind for " .. meta.action, 2.5)
		emit_menu_sync()
		return
	end
	cfg[meta.cfg_key] = {}
	local ok_s = flush_save(true)
	emit_menu_sync()
	notify_pad_conflict(meta.action, nil, ok_s)
end

local function on_menu_action_payload(raw: any)
	if cfg.ui_mode ~= "vicemenu" then
		return
	end
	local p, derr = decode_event_payload(raw)
	if type(p) ~= "table" then
		local msg = "menu_action: " .. tostring(derr or "malformed payload")
		log_msg("[RewindVI][ERR] " .. msg)
		record_error(msg)
		emit_menu_sync()
		return
	end
	if p.kind == "set" then
		if not apply_setting_from_ui(p.key, p.value, true) then
			log_msg("[RewindVI][WARN] menu_action rejected key=" .. tostring(p.key))
			emit_menu_sync()
		end
	elseif p.kind == "set_pad" then
		local meta = if type(p.target) == "string" then PAD_ACTION_TO_META[p.target] else nil
		if meta == nil or type(p.value) ~= "string" then
			emit_menu_sync()
			return
		end
		local parsed, perr = keys_mod.parse_pad_combo(p.value)
		if parsed == nil or (perr ~= nil and #parsed == 0) then
			toast("Invalid pad bind", 2.0)
			emit_menu_sync()
			return
		end
		if would_lock_out_pad(meta.cfg_key, parsed) then
			toast("Need KB or Pad bind for " .. meta.action, 2.5)
			emit_menu_sync()
			return
		end
		cfg[meta.cfg_key] = parsed
		local ok_s = flush_save(true)
		emit_menu_sync()
		notify_pad_conflict(meta.action, parsed, ok_s)
	elseif p.kind == "action" then
		if p.id == "save" then
			local ok_s = flush_save(true)
			toast(ok_s and "Config saved" or "Config save FAILED!", ok_s and 1.5 or 2.5)
			emit_menu_sync()
		elseif p.id == "reload" then
			if ini_bridge_attached then
				-- Avoid clobbering cfg with stale RewindVI.json before async ini_loaded arrives!
				emit_event("rewindvi:ini_load", {})
				toast("Reloading INI...", 1.5)
			else
				local loaded = config.load(keys_mod)
				copy_cfg_in_place(cfg, loaded)
				sync_live_modules_from_cfg()
				toast("Config reloaded", 1.5)
			end
		elseif p.id == "reset_arm" then
			toast("Click Reset Defaults again (3s)", 3.0)
		elseif p.id == "reset" then
			slowmo_user_enabled = false
			if fsm:get_state() ~= "IDLE" then
				fsm:dispatch("external", "config_reset")
			end
			local defaults = reset_cfg_preserving_ui_mode()
			copy_cfg_in_place(cfg, defaults)
			sync_live_modules_from_cfg()
			local ok_s = flush_save(true)
			toast(ok_s and "Defaults restored" or "Defaults restored (save FAILED!)", ok_s and 1.8 or 2.5)
		elseif p.id == "capture_kb" then
			vm_capture.start_kb(p.target)
		elseif p.id == "clear_kb" then
			vm_capture.clear_kb(p.target)
		elseif p.id == "capture_pad" then
			start_vm_pad_capture(p.target)
		elseif p.id == "clear_pad" then
			clear_vm_pad_bind(p.target)
		else
			log_msg("[RewindVI][WARN] menu_action unknown action id=" .. tostring(p.id))
			emit_menu_sync()
		end
	else
		emit_menu_sync()
	end
end

local function on_ini_loaded_payload(raw: any)
	attach_ini_bridge()
	ini_loaded_received = true
	local p, derr = decode_event_payload(raw)
	if type(p) ~= "table" then
		local msg = "ini_loaded: " .. tostring(derr or "malformed payload")
		log_msg("[RewindVI][ERR] " .. msg)
		record_error(msg)
		set_menu_status("INI load failed", true)
		return
	end
	if p.ok == true and p.exists == true and type(p.ini) == "string" then
		local applied, warnings = config.apply_ini_text(p.ini, cfg, keys_mod)
		if type(applied) ~= "table" then
			log_msg("[RewindVI][ERR] ini_loaded apply failed")
			record_error("ini_loaded apply failed")
			set_menu_status("INI apply failed", true)
			return
		end
		copy_cfg_in_place(cfg, applied)
		if cfg.ui_mode == "native" then
			ensure_native_menu_loaded()
		else
			destroy_native_menu()
		end
		sync_live_modules_from_cfg()
		mirror_storage_only(cfg)
		log_msg(string.format(
			"[RewindVI] Active config (INI) ui=%s backend=%s spd=%.2fx ts=%s hz=%.1fs rw=%s",
			tostring(cfg.ui_mode),
			tostring(cfg.slowmo_backend),
			tonumber(cfg.slowmo_speed) or 0.0,
			tostring(cfg.ts_backend),
			tonumber(cfg.rewind_horizon_s) or 15.0,
			if is_rewind_enabled() then "on" else "off"
		))
		if type(warnings) == "table" and #warnings > 0 then
			for i = 1, math.min(#warnings, 4) do
				log_msg("[RewindVI][INI WARN] " .. tostring(warnings[i]))
			end
			set_menu_status("INI loaded (" .. tostring(#warnings) .. " warn)", true)
		else
			set_menu_status("INI loaded", false)
		end
	elseif p.ok == true and p.exists == false then
		if cfg.ui_mode == "native" then
			ensure_native_menu_loaded()
		end
		local ok_s = flush_save(true)
		emit_menu_sync()
		if ok_s then
			log_msg("[RewindVI] Created " .. INI_BRIDGE_LABEL .. " from current config")
		else
			log_msg("[RewindVI][ERR] Failed creating " .. INI_BRIDGE_LABEL)
		end
	else
		local msg = "ini_loaded: " .. tostring(p.err or "unknown error")
		log_msg("[RewindVI][ERR] " .. msg)
		record_error(msg)
		set_menu_status("INI load failed", true)
	end
end

if vise ~= nil and type(vise.events) == "table" and type(vise.events.on) == "function" then
	pcall(vise.events.on, "menu_opened", function()
		vicemenu_open = true
		keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
		log_msg("[RewindVI] vicemenu: opened")
	end)
	pcall(vise.events.on, "menu_closed", function()
		vicemenu_open = false
		keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
		if vm_capture.active then
			cancel_vm_capture("Capture cancelled", false)
			emit_menu_sync()
		end
		log_msg("[RewindVI] vicemenu: closed")
	end)
	pcall(vise.events.on, "rewindvi:ini_ready", function()
		local ok, err = pcall(function()
			attach_ini_bridge()
			if not ini_loaded_received then
				emit_event("rewindvi:ini_load", {})
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("ini_ready: " .. se)
			log_msg("[RewindVI][ERR] event ini_ready: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:ini_loaded", function(raw: any)
		local ok, err = pcall(on_ini_loaded_payload, raw)
		if not ok then
			local se = short_err(err)
			record_error("ini_loaded: " .. se)
			log_msg("[RewindVI][ERR] event ini_loaded: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:ini_saved", function(raw: any)
		local ok, err = pcall(function()
			local p = decode_event_payload(raw)
			if type(p) ~= "table" or p.ok ~= true then
				local reason = (type(p) == "table" and p.err) or "write error"
				if type(p) == "table" and type(p.win32) == "number" and string.find(tostring(reason), ":", 1, true) == nil then
					reason = tostring(reason) .. ":" .. tostring(math.floor(p.win32))
				end
				record_error("ini_save: " .. tostring(reason))
				log_msg("[RewindVI][ERR] INI save failed: " .. tostring(reason))
				set_menu_status("INI save FAILED: " .. tostring(reason), true)
				toast("INI save FAILED: " .. tostring(reason), 2.5)
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("ini_saved: " .. se)
			log_msg("[RewindVI][ERR] event ini_saved: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:menu_lock_ready", function(raw: any)
		local ok, err = pcall(function()
			local p = decode_event_payload(raw)
			if type(p) == "table" then
				if p.ok == true and p.frame_guard == true then
					menu_lock_bridge_ready = true
				end
				vm_page_ready = (p.vm_page == true)
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("menu_lock_ready: " .. se)
			log_msg("[RewindVI][ERR] event menu_lock_ready: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:world_entities", function(raw: any)
		local ok, err = pcall(function()
			local p, derr = decode_event_payload(raw)
			if type(p) ~= "table" then
				if derr ~= nil then
					record_error("world_entities: " .. derr)
				end
				return
			end
			if is_rewind_enabled() and (not native_rw_ready) and p.ok == true and type(rw.on_world_entities) == "function" then
				rw:on_world_entities(p.veh, p.ped, p.obj, p.seq, cur_ped)
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("world_entities: " .. se)
			log_msg("[RewindVI][ERR] event world_entities: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:probe", function()
		local ok, err = pcall(start_probe_safe, "event")
		if not ok then
			local se = short_err(err)
			record_error("probe: " .. se)
			log_msg("[RewindVI][ERR] event probe: " .. se)
			slowmo_user_enabled = false
			fsm:reset_to_idle("event_probe_error")
		end
	end)
	pcall(vise.events.on, "rewindvi:panic", function()
		local ok, err = pcall(function()
			slowmo_user_enabled = false
			fsm:dispatch("panic", "event")
		end)
		if not ok then
			local se = short_err(err)
			record_error("panic: " .. se)
			log_msg("[RewindVI][ERR] event panic: " .. se)
			slowmo_user_enabled = false
			force_cleanup_all("event_panic_error")
		end
	end)
	pcall(vise.events.on, "rewindvi:test_error", function()
		local ok, err = pcall(function()
			pending_test_error = true
			log_msg("[RewindVI] Simulated tick error armed (T6)")
		end)
		if not ok then
			log_msg("[RewindVI][ERR] event test_error: " .. short_err(err))
		end
	end)
	pcall(vise.events.on, "rewindvi:hud_toggle", function()
		local ok, err = pcall(toggle_dev_hud_and_save)
		if not ok then
			local se = short_err(err)
			record_error("hud_toggle: " .. se)
			log_msg("[RewindVI][ERR] event hud_toggle: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:rw_ready", function(raw: any)
		local ok, err = pcall(function()
			local p, derr = decode_event_payload(raw)
			if type(p) ~= "table" then
				if derr ~= nil then
					record_error("rw_ready: " .. derr)
				end
				return
			end
			if p.ver == 1 and p.supported == true then
				native_rw_ready = true
				native_rw_build = tonumber(p.build) or 0
				clear_rewind_history_safe("native_rw_ready")
				try_gc_collect()
				send_native_rw_config()
				log_msg(string.format(
					"[RewindVI] Native rewind ready build=%d audio=%s exp=%s pfx=%s poses=%s world=%s tasks=%s police=%s clothes=%s stats=%s",
					native_rw_build,
					tostring(p.audio == true),
					tostring(p.explosions == true),
					tostring(p.particles == true),
					tostring(p.poses == true),
					tostring(p.world == true),
					tostring(p.tasks == true),
					tostring(p.police == true),
					tostring(p.clothes == true),
					tostring(p.stats == true)
				))
			else
				native_rw_ready = false
				native_rw_active = false
				log_msg(string.format(
					"[RewindVI] Native rewind unavailable (ver=%s supported=%s); using Luau fallback",
					tostring(p.ver),
					tostring(p.supported)
				))
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("rw_ready: " .. se)
			log_msg("[RewindVI][ERR] event rw_ready: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:rw_state", function(raw: any)
		local ok, err = pcall(function()
			local p = decode_event_payload(raw)
			if type(p) ~= "table" then
				return
			end
			local prev_rw = native_rw_rewinding
			native_rw_rewinding = (p.rewinding == true)
			if type(p.active) == "number" then native_rw_active_cnt = p.active end
			if type(p.tracks) == "number" then native_rw_tracks = p.tracks end
			if type(p.span_s) == "number" then native_rw_span_s = p.span_s end
			if type(p.speed) == "number" then native_rw_speed = p.speed end
			if type(p.reborn) == "number" then native_rw_reborn = p.reborn end
			if type(p.ghosts) == "number" then native_rw_ghosts = p.ghosts end
			if type(p.explosions) == "number" then native_rw_explosions = p.explosions end
			if type(p.particles) == "number" then native_rw_particles = p.particles end
			if native_rw_rewinding ~= prev_rw then
				log_msg(string.format(
					"[RewindVI] Native rewind %s (tracks=%d span=%.1fs speed=%.2fx)",
					if native_rw_rewinding then "STARTED" else "STOPPED",
					native_rw_tracks,
					native_rw_span_s,
					native_rw_speed
				))
			end
			if type(p.err) == "string" and #p.err > 0 then
				local t_err = clock_mod.now_seconds()
				if p.err ~= native_rw_last_err or t_err < native_rw_last_err_log_s or (t_err - native_rw_last_err_log_s) >= 5.0 then
					native_rw_last_err = p.err
					native_rw_last_err_log_s = t_err
					record_error("native_rw: " .. p.err)
					log_msg("[RewindVI][ERR] native rw: " .. p.err)
				end
			else
				native_rw_last_err = ""
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("rw_state: " .. se)
			log_msg("[RewindVI][ERR] event rw_state: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:menu_action", function(raw: any)
		local ok, err = pcall(on_menu_action_payload, raw)
		if not ok then
			local se = short_err(err)
			record_error("menu_action: " .. se)
			log_msg("[RewindVI][ERR] event menu_action: " .. se)
		end
	end)
	pcall(vise.events.on, "rewindvi:splitclock_stats", function(raw: any)
		local ok, err = pcall(function()
			local p, derr = decode_event_payload(raw)
			if type(p) ~= "table" then
				if derr ~= nil then
					record_error("splitclock_stats: " .. derr)
				end
				return
			end
			if type(ts.on_splitclock_stats) == "function" then
				local ok_st, st_err = pcall(ts.on_splitclock_stats, ts, p)
				if not ok_st then
					log_msg("[RewindVI][ERR] ts:on_splitclock_stats: " .. short_err(st_err))
				end
			end
		end)
		if not ok then
			local se = short_err(err)
			record_error("splitclock_stats: " .. se)
			log_msg("[RewindVI][ERR] event splitclock_stats: " .. se)
		end
	end)
end

-- Request initial INI load, Split-Clock bridge status, and optional native rewind ASI (RewindVI_Rewind.asi).
emit_event("rewindvi:ini_load", {})
emit_menu_sync()
pcall(ts.request_splitclock_status, ts)
emit_rw_ping()

-- ---- ONE unified on_unload handler (per-step pcall guards Host::unload() abort bug!) ----

if vise ~= nil and type(vise.on_unload) == "function" then
	vise.on_unload(function(reason: string?)
		unloaded = true
		pending_skip_freeze = false
		pending_skip_panic = false
		slowmo_user_enabled = false
		vicemenu_open = false
		cancel_vm_capture(nil)
		pcall(flush_save, false)
		pcall(probe_ref.abort, probe_ref, "unload:" .. tostring(reason))
		pcall(bm.force_cleanup, bm)
		pcall(send_native_rw_panic)
		pcall(rw.force_cleanup, rw)
		pcall(ts.force_cleanup, ts, false)
		pcall(sm.force_cleanup, sm)
		clear_menu_control_block(false)
		if menu ~= nil then
			pcall(menu.destroy, menu)
			menu = nil
		end
		pcall(hud.destroy, hud)
		unconditional_safety_net()
		log_msg("[RewindVI] Unloaded cleanly (" .. tostring(reason) .. ")")
	end)
end

-- ---- Input helpers (numeric VK codes + strict 3>2>1 gamepad precedence) ----

local function key_down(vk: any): boolean
	if type(vk) ~= "number" or vk <= 0 then
		return false
	end
	if vise == nil or vise.input == nil or type(vise.input.is_key_down) ~= "function" then
		return false
	end
	local ok, res = pcall(vise.input.is_key_down, vk)
	return ok and res == true
end

local function key_pressed(vk: any): boolean
	if type(vk) ~= "number" or vk <= 0 then
		return false
	end
	if vise == nil or vise.input == nil or type(vise.input.just_pressed) ~= "function" then
		return false
	end
	local ok, res = pcall(vise.input.just_pressed, vk)
	return ok and res == true
end

local function pad_connected(): boolean
	if vise == nil or vise.input == nil or type(vise.input.pad_connected) ~= "function" then
		return false
	end
	local ok, res = pcall(vise.input.pad_connected)
	return ok and res == true
end

local function pad_is_down_cb(btn: string): boolean
	if vise == nil or vise.input == nil or type(vise.input.pad_is_down) ~= "function" then
		return false
	end
	local ok, down = pcall(vise.input.pad_is_down, btn)
	return ok and down == true
end

local function evaluate_pad_inputs(pad_on: boolean, state_now: string, menu_open: boolean)
	if not pad_on then
		for i = 1, #PAD_ACTION_META do
			local act = PAD_ACTION_META[i].action
			cur_pad_down[act] = false
			cur_pad_edge[act] = false
			cur_pad_len[act] = 0
			prev_pad[act] = false
		end
		return
	end

	local any_mod = keys_mod.has_any_pad_modifier(pad_is_down_cb)
	local max_len = 0
	local rw_speed_active = false

	for i = 1, #PAD_ACTION_META do
		local meta = PAD_ACTION_META[i]
		local act = meta.action
		local scope = meta.scope
		local eligible = true
		if menu_open then
			local capturing = (menu ~= nil) and menu:is_capturing()
			eligible = (not capturing) and (act == "panic" or act == "menu")
		elseif scope == "SLOWMO" then
			eligible = (state_now == "SLOWMO")
		elseif scope == "REWINDING" then
			eligible = (state_now == "REWINDING")
		end

		local down = false
		local clen = 0
		if eligible then
			local combo = cfg[meta.cfg_key]
			if type(combo) == "table" and #combo > 0 then
				if keys_mod.is_pad_combo_down(combo, pad_is_down_cb) then
					clen = #combo
					-- While REWINDING (e.g. holding RB+A), allow 1-btn speed presets (DOWN/UP) despite modifier held.
					local rw_exempt = (state_now == "REWINDING" and scope == "REWINDING")
					if rw_exempt or clen >= 2 or not any_mod then
						down = true
						if rw_exempt then
							rw_speed_active = true
						elseif clen > max_len then
							max_len = clen
						end
					end
				end
			end
		end
		cur_pad_down[act] = down
		cur_pad_len[act] = clen
	end

	-- Strict 3-btn > 2-btn > 1-btn precedence (exempt REWINDING speed buttons while rewinding;
	-- suppress menu toggle during RB+A+UP so adjusting rewind speed never opens Settings).
	for i = 1, #PAD_ACTION_META do
		local meta = PAD_ACTION_META[i]
		local act = meta.action
		local rw_exempt = (state_now == "REWINDING" and meta.scope == "REWINDING")
		if act == "menu" and state_now == "REWINDING" and rw_speed_active then
			cur_pad_down[act] = false
			cur_pad_edge[act] = false
			prev_pad[act] = true -- prevent firing menu on A release while UP still held
		else
			local down = cur_pad_down[act] and (rw_exempt or cur_pad_len[act] == max_len)
			cur_pad_down[act] = down
			cur_pad_edge[act] = down and (not prev_pad[act])
			prev_pad[act] = down
		end
	end
end

local function abort_probe_for_user_input()
	if probe_ref:is_running() then
		probe_ref:abort("user_input")
	end
end

local function step_slowmo_speed(delta_dir: number)
	local raw_step: any = cfg.slowmo_speed_step
	local step = if type(raw_step) == "number" and raw_step > 0 then raw_step else 0.05
	local cur = sm:get_speed()
	local target = config.round_speed(cur + delta_dir * step)
	-- Runtime-only gameplay adjustment: NEVER modifies cfg.slowmo_speed / timescale_factor / RewindVI.ini!
	local spd = sm:set_runtime_speed(target)
	toast(string.format("Slow-Mo %.2fx", spd), 1.2)
end

local function tick_vm_capture(now_s: number, pad_on: boolean)
	if not vm_capture.active then
		return
	end
	if vm_capture.mode == "kb" then
		local status, vk, mods = keys_mod.step_kb_capture(vm_capture, now_s, key_down, key_pressed)
		if status == "timeout" then
			cancel_vm_capture("Capture timed out", true)
			emit_menu_sync()
			return
		elseif status == "cancel" then
			cancel_vm_capture("Capture cancelled", true)
			emit_menu_sync()
			return
		elseif status == "bound" and vk ~= nil then
			local act = vm_capture.action
			local ckey = vm_capture.cfg_key
			local clean_mods = mods or 0
			if vk == 0 or not keys_mod.is_capturable_vk(vk) then
				cancel_vm_capture("Key not allowed", true)
				emit_menu_sync()
				return
			end
			-- Prevent accidentally overwriting the Menu hotkey with ViceMenu's own select/back keys.
			if act == "menu" and cfg.ui_mode == "vicemenu" and clean_mods == 0
				and (vk == 0x0D or vk == 0x08 or vk == 0x65)
			then
				cancel_vm_capture("Menu key can't be Enter/BS/Num5", true)
				emit_menu_sync()
				return
			end
			cfg[ckey] = vk
			vm_capture.set_mods(act, clean_mods)
			cancel_vm_capture(nil, true)
			keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
			local ok_s = flush_save(true)
			emit_menu_sync()
			notify_kb_conflict(act, vk, ok_s)
			return
		else
			local prompt = if vm_capture.pending_mods > 0 then (keys_mod.format_key_mods(vm_capture.pending_mods) .. "+...") else "Press key..."
			if prompt ~= vm_capture.last_prompt then
				vm_capture.last_prompt = prompt
				emit_menu_sync()
				toast(string.format("%s: %s (release for modifier only)", vm_capture.action, prompt), CAPTURE_TIMEOUT_S)
			end
		end
		return
	end
	if now_s < vm_capture.start_s or now_s >= vm_capture.deadline_s then
		cancel_vm_capture("Capture timed out", true)
		emit_menu_sync()
		return
	end
	if key_pressed(0x1B) then
		cancel_vm_capture("Capture cancelled", true)
		emit_menu_sync()
		return
	end
	if not pad_on then
		return
	end
	local any_down = false
	for i = 1, #keys_mod.PAD_BUTTONS do
		local btn = keys_mod.PAD_BUTTONS[i]
		if pad_is_down_cb(btn) then
			any_down = true
			break
		end
	end
	if vm_capture.wait_release then
		if not any_down then
			vm_capture.wait_release = false
		end
		return
	end
	if any_down then
		for i = 1, #keys_mod.PAD_BUTTONS do
			local btn = keys_mod.PAD_BUTTONS[i]
			if pad_is_down_cb(btn) and not vm_capture.pad_seen[btn] then
				if vm_capture.pad_len < keys_mod.MAX_PAD_COMBO then
					vm_capture.pad_len += 1
					vm_capture.pad_btns[vm_capture.pad_len] = btn
					vm_capture.pad_seen[btn] = true
				end
			end
		end
		local parts = {}
		for j = 1, vm_capture.pad_len do
			parts[j] = vm_capture.pad_btns[j]
		end
		local prompt = if vm_capture.pad_len > 0 then (table.concat(parts, "+") .. "...") else "Press buttons..."
		if prompt ~= vm_capture.last_prompt then
			vm_capture.last_prompt = prompt
			emit_menu_sync()
			toast(string.format("%s: %s (release to bind)", vm_capture.action, prompt), CAPTURE_TIMEOUT_S)
		end
	end
	if (vm_capture.pad_len >= keys_mod.MAX_PAD_COMBO) or (vm_capture.pad_len > 0 and not any_down) then
		local combo = {}
		for i = 1, vm_capture.pad_len do
			combo[i] = vm_capture.pad_btns[i]
		end
		local act = vm_capture.action
		local ckey = vm_capture.cfg_key
		cfg[ckey] = combo
		cancel_vm_capture(nil, true)
		local ok_s = flush_save(true)
		emit_menu_sync()
		notify_pad_conflict(act, combo, ok_s)
	end
end

local function pad_combo_eligible_on_skip(act: string, cfg_key: string, state_now: string, ui_blocking: boolean, any_mod: boolean): boolean
	if prev_pad[act] then
		return false
	end
	if ui_blocking and act ~= "panic" then
		return false
	end
	local combo = cfg[cfg_key]
	if type(combo) ~= "table" or #combo == 0 then
		return false
	end
	local clen = #combo
	if clen < 2 and any_mod then
		return false
	end
	if not keys_mod.is_pad_combo_down(combo, pad_is_down_cb) then
		return false
	end
	-- Respect strict 3 > 2 > 1 chord precedence without mutating prev_pad for other actions.
	for i = 1, #PAD_ACTION_META do
		local meta = PAD_ACTION_META[i]
		if meta.action ~= act then
			local ocombo = cfg[meta.cfg_key]
			if type(ocombo) == "table" and #ocombo > clen then
				local oeligible = true
				if ui_blocking then
					oeligible = (meta.action == "panic" or meta.action == "menu")
				elseif meta.scope == "SLOWMO" then
					oeligible = (state_now == "SLOWMO")
				elseif meta.scope == "REWINDING" then
					oeligible = (state_now == "REWINDING")
				end
				if oeligible and keys_mod.is_pad_combo_down(ocombo, pad_is_down_cb) then
					return false
				end
			end
		end
	end
	return true
end

local function latch_skip_inputs()
	if vm_capture.active then
		return
	end
	local menu_capturing = (menu ~= nil) and menu:is_capturing()
	if menu_capturing then
		return
	end
	local menu_open_now = (menu ~= nil) and menu:is_open()
	local ui_blocking = menu_open_now or vicemenu_open
	local state_now = fsm:get_state()
	local kb_panic_ok = (type(cfg.key_panic) == "number" and cfg.key_panic > 0)
		and ((not ui_blocking) or (vm_capture.get_mods("panic") > 0) or (not MENU_NAV_CLEAR_VKS[cfg.key_panic]))
	local kb_freeze_ok = (type(cfg.key_freeze) == "number" and cfg.key_freeze > 0)
		and ((not ui_blocking) or (state_now == "FROZEN" and ((vm_capture.get_mods("freeze") > 0) or (not MENU_NAV_CLEAR_VKS[cfg.key_freeze]))))
	local panic_mods = vm_capture.get_mods("panic")
	local freeze_mods = vm_capture.get_mods("freeze")
	if kb_panic_ok and key_pressed(cfg.key_panic) and (panic_mods == 0 or keys_mod.are_key_mods_down(panic_mods, key_down)) then
		pending_skip_panic = true
	end
	if kb_freeze_ok and key_pressed(cfg.key_freeze) and (freeze_mods == 0 or keys_mod.are_key_mods_down(freeze_mods, key_down)) then
		pending_skip_freeze = true
	end
	if pad_connected() then
		local any_mod = keys_mod.has_any_pad_modifier(pad_is_down_cb)
		if pad_combo_eligible_on_skip("panic", "pad_panic", state_now, ui_blocking, any_mod) then
			pending_skip_panic = true
		elseif pad_combo_eligible_on_skip("freeze", "pad_freeze", state_now, ui_blocking, any_mod) then
			pending_skip_freeze = true
		end
	end
end

vm_capture.eval_combos = function(any_kb_mod_held: boolean): boolean
	local any_combo_matched = false
	for i = 1, #KEY_ACTION_META do
		local meta = KEY_ACTION_META[i]
		local act = meta.action
		local vk = cfg[meta.cfg_key]
		local mods = vm_capture.get_mods(act)
		local down = false
		if mods > 0 and type(vk) == "number" and vk > 0 then
			if key_down(vk) and keys_mod.are_key_mods_down(mods, key_down) then
				down = true
				any_combo_matched = true
			end
		end
		vm_capture.kb_down[act] = down
		vm_capture.kb_edge[act] = down and (not vm_capture.kb_prev[act])
		vm_capture.kb_prev[act] = down
	end
	return any_combo_matched and any_kb_mod_held
end

vm_capture.key_hit = function(act: string, vk: any, allow_single: boolean): boolean
	if vm_capture.get_mods(act) > 0 then
		return vm_capture.kb_edge[act] == true
	end
	if not allow_single then
		return false
	end
	return key_pressed(vk)
end

vm_capture.key_down_b = function(act: string, vk: any, allow_single: boolean): boolean
	if vm_capture.get_mods(act) > 0 then
		return vm_capture.kb_down[act] == true
	end
	if not allow_single then
		return false
	end
	return type(vk) == "number" and vk > 0 and key_down(vk)
end

-- ---- Main tick body (wrapped in pcall inside on_tick loop!) ----

local function tick_body()
	local now_s = clock_mod.now_seconds()
	local skip, dt, _raw_dt, discontinuity, t_stamp, epoch_reset = clk:step(now_s)
	if skip then
		-- Preserve freeze/panic edges before Host::frame() clears s.pressed on a raw_dt <= 0 tick.
		latch_skip_inputs()
		return
	end

	local latched_panic = pending_skip_panic
	local latched_freeze = pending_skip_freeze
	pending_skip_panic = false
	pending_skip_freeze = false

	-- Consume direct user32 exit-key thaw from RewindVI_INI.asi BEFORE reading key_pressed()
	-- so a single Z/Delete press during a thread-7 PLAYER_PED_ID stall never double-toggles.
	local direct_thaw_kind = if type(ts.consume_user_thaw) == "function" then ts:consume_user_thaw() else nil
	local direct_thaw_handled = false
	if direct_thaw_kind ~= nil and fsm:get_state() == "FROZEN" then
		latched_panic = false
		latched_freeze = false
		pending_skip_panic = false
		pending_skip_freeze = false
		direct_thaw_handled = true
		if menu ~= nil and menu:is_open() then
			menu:close()
			clear_menu_control_block(false)
			flush_save(false)
		end
		abort_probe_for_user_input()
		if direct_thaw_kind == 2 then
			slowmo_user_enabled = false
			fsm:dispatch("panic", "direct_exit")
		else
			fsm:dispatch("freeze")
		end
	end

	local t_prof0 = clock_mod.now_seconds()

	-- Soft VM-heap guard against ViceLuau's ~16 MiB Luau heap limit.
	local cur_heap_kb = get_heap_kb()
	if cur_heap_kb ~= nil and cur_heap_kb > HEAP_STEP_KB then
		try_gc_step(64)
		if cur_heap_kb > HEAP_RESET_KB then
			local after_step_kb = get_heap_kb()
			if after_step_kb == nil or after_step_kb > HEAP_RESET_KB then
				if now_s < last_oom_recover_s or (now_s - last_oom_recover_s) >= MEM_GUARD_COOLDOWN_S then
					last_oom_recover_s = now_s
					recover_from_oom("mem_pressure", now_s)
				end
			end
		end
	end

	-- Fault-injection hook for T6 simulated tick error test (opt-in only!).
	if pending_test_error or (cfg.self_test_error_trigger == true and not self_test_fired) then
		pending_test_error = false
		self_test_fired = true
		error("RewindVI T6 simulated tick error")
	end

	-- Flush debounced config saves when due.
	if save_dirty and now_s >= save_due_s then
		flush_save(false)
	end

	-- Fallback: if storage explicitly asked for native UI and no INI bridge answered within 1.5s, lazy-load it now.
	if not ini_loaded_received and cfg.ui_mode == "native" and menu == nil and now_s >= native_ui_fallback_due_s then
		ensure_native_menu_loaded()
	end

	-- Clock epoch reset protection (Defect #4: prevents u32 wraparound in "us" mode after AFK/sleep).
	if epoch_reset then
		clk:reset_epoch(now_s)
		t_stamp = clk.t_stamp
		if type(rw.reset_history) == "function" then
			rw:reset_history("epoch_reset")
		elseif type(rb.clear_all) == "function" then
			rb:clear_all()
		end
		send_native_rw_reset()
		bump_segment(false)
		if fsm:get_state() == "REWINDING" then
			slowmo_user_enabled = false
			fsm:dispatch("external", "epoch_reset")
			frozen_start_stamp = nil
		elseif fsm:get_state() == "FROZEN" or frozen_start_stamp ~= nil then
			frozen_start_stamp = t_stamp
		else
			frozen_start_stamp = nil
		end
	elseif discontinuity then
		bump_segment(false)
	end

	-- Always advance deferred Focus re-enable timers (Defect #6), even in IDLE or menu open.
	sm:service_pending(dt)

	-- External state & handle-change checks every tick
	local ped, ped_ok, dead, veh = refresh_player_handles()
	local switching = natives.is_player_switch_in_progress()

	-- Track last_valid_ped separately from transient nil ped (Defect #17).
	if ped_ok and not dead then
		if last_valid_ped ~= nil and ped ~= last_valid_ped then
			bump_segment(true)
			send_native_rw_reset()
			sm:on_ped_changed(ped)
			if not probe_ref:is_running() then
				probe_ref:recalibrate_m_max(ped)
			end
		end
		last_valid_ped = ped
	end
	if ped ~= last_ped then
		if last_ped ~= nil then
			bump_segment(false)
		end
		last_ped = ped
	end

	if veh ~= last_veh then
		if last_veh ~= nil or veh ~= nil then
			bump_segment(false)
		end
		last_veh = veh
	end

	-- Unexpected player ped swap/loss mid-REWINDING (non-switch): safely abort rewind.
	-- Do NOT abort merely because cur_mover changed when entering/exiting a vehicle during rewind!
	if fsm:get_state() == "REWINDING" and rw.self_ped ~= nil and (not ped_ok or dead or cur_ped ~= rw.self_ped) and not switching then
		slowmo_user_enabled = false
		fsm:dispatch("external", "player_changed_rewind")
		toast("Rewind aborted: player changed", 2.0)
	end

	if dead then
		if not was_dead then
			was_dead = true
			send_native_rw_reset()
			local st_d = fsm:get_state()
			if st_d == "SLOWMO" then
				-- Let sm:tick handle pause/auto-resume directly in SLOWMO; keep slowmo_user_enabled = true!
				bump_segment(true)
			else
				if st_d ~= "IDLE" then
					slowmo_user_enabled = false
					fsm:dispatch("external", "dead")
				end
				bump_segment(true)
			end
		end
	else
		was_dead = false
	end

	if switching then
		if not was_switching then
			was_switching = true
			send_native_rw_reset()
			local st_sw = fsm:get_state()
			if st_sw == "SLOWMO" then
				-- Let sm:tick handle pause/auto-resume directly in SLOWMO; keep slowmo_user_enabled = true!
				bump_segment(true)
			else
				if st_sw ~= "IDLE" then
					slowmo_user_enabled = false
					fsm:dispatch("external", "switch")
				end
				bump_segment(true)
			end
		end
	else
		was_switching = false
	end

	-- Auto-resume Slow-Mo only if still explicitly flagged ON (never after external/panic/reset).
	if fsm:get_state() == "IDLE"
		and slowmo_user_enabled
		and ped_ok
		and not dead
		and not switching
		and not probe_ref:is_running()
	then
		fsm:dispatch("slowmo")
	end

	-- Read gamepad state with strict 3 > 2 > 1 precedence (suppress gameplay binds during ViceMenu or capture).
	local pad_on = pad_connected()

	-- Post-capture release grace (keeps newly bound key/combo/Esc/B from leaking into gameplay).
	if vm_capture.grace_active and not vm_capture.active then
		local held_any = key_down(0x1B) or key_down(0x08) or key_down(0x0D)
		if not held_any then
			for vk = 0x08, 0xFE do
				if keys_mod.is_capturable_vk(vk) and key_down(vk) then
					held_any = true
					break
				end
			end
		end
		if not held_any and pad_on then
			for i = 1, #keys_mod.PAD_BUTTONS do
				if pad_is_down_cb(keys_mod.PAD_BUTTONS[i]) then
					held_any = true
					break
				end
			end
		end
		if not held_any or now_s >= vm_capture.grace_until_s then
			vm_capture.grace_active = false
		end
	end

	local menu_open_now = (menu ~= nil) and menu:is_open()
	local ui_blocking_gameplay = menu_open_now or vicemenu_open or vm_capture.active or vm_capture.grace_active
	evaluate_pad_inputs(pad_on, fsm:get_state(), ui_blocking_gameplay)

	-- Service ViceMenu live KB/gamepad capture (and release grace) before hotkeys.
	local menu_panicked_this_tick = false
	local any_kb_mod_held = (keys_mod.get_held_key_mods(key_down) ~= 0)
	local kb_combo_hit = if (not vm_capture.active and not vm_capture.grace_active) then vm_capture.eval_combos(any_kb_mod_held) else false
	local allow_kb_single = not kb_combo_hit
	if vm_capture.active then
		keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
		tick_vm_capture(now_s, pad_on)
		prev_rewind_held = false
		was_vicemenu_open = vicemenu_open
		was_menu_open = menu_open_now
	elseif vm_capture.grace_active then
		keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
		prev_rewind_held = false
		was_vicemenu_open = vicemenu_open
		was_menu_open = menu_open_now
	else
		-- Menu toggle via key_menu or pad_menu (when not capturing)
		local menu_toggled_this_tick = false
		local menu_capturing = (menu ~= nil) and menu:is_capturing()
		if not menu_capturing and not vicemenu_open then
			local menu_kb_hit = vm_capture.key_hit("menu", cfg.key_menu, allow_kb_single)
			if menu_kb_hit or cur_pad_edge["menu"] then
				if cfg.ui_mode == "vicemenu" then
					if vm_page_ready then
						local mvk = (type(cfg.key_menu) == "number" and cfg.key_menu > 0) and math.floor(cfg.key_menu) or 0
						log_msg(string.format("[RewindVI] menu_open emitted (%s vk=0x%02X)", if menu_kb_hit then "kb" else "pad", mvk))
						emit_event("rewindvi:menu_open", {})
					else
						log_msg("[RewindVI][WARN] ViceMenu bridge unavailable (check RewindVI_INI.asi / ViceMenu.asi or set ui_mode = native)")
						toast("ViceMenu unavailable (check RewindVI_INI.asi / ViceMenu.asi)", 3.0)
					end
				else
					local m = ensure_native_menu_loaded()
					if m ~= nil then
						menu_toggled_this_tick = true
						if menu_open_now then
							m:close()
							m:arm_close_grace(now_s)
							flush_save(false)
						else
							m:open()
						end
						menu_open_now = m:is_open()
						prev_rewind_held = false
						keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
					end
				end
			end
		end

		if menu_open_now and menu ~= nil then
			keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
			local kb_panic_allowed = (not direct_thaw_handled)
				and (not menu:is_capturing())
				and (type(cfg.key_panic) == "number" and cfg.key_panic > 0)
				and (vm_capture.get_mods("panic") > 0 or not MENU_NAV_CLEAR_VKS[cfg.key_panic])
			local panic_hit = (not direct_thaw_handled)
				and (cur_pad_edge["panic"]
					or ((not menu:is_capturing()) and latched_panic)
					or (kb_panic_allowed and vm_capture.key_hit("panic", cfg.key_panic, allow_kb_single)))
			local kb_freeze_allowed = (not direct_thaw_handled)
				and (not menu:is_capturing())
				and (type(cfg.key_freeze) == "number" and cfg.key_freeze > 0)
				and (vm_capture.get_mods("freeze") > 0 or not MENU_NAV_CLEAR_VKS[cfg.key_freeze])
			local freeze_exit_hit = (not direct_thaw_handled)
				and (fsm:get_state() == "FROZEN")
				and (cur_pad_edge["freeze"] or ((not menu:is_capturing()) and latched_freeze) or (kb_freeze_allowed and vm_capture.key_hit("freeze", cfg.key_freeze, allow_kb_single)))
			if panic_hit then
				menu_panicked_this_tick = true
				local src_lbl = if cur_pad_edge["panic"] then "gamepad" else "hotkey"
				menu:close()
				clear_menu_control_block(false)
				flush_save(false)
				abort_probe_for_user_input()
				slowmo_user_enabled = false
				fsm:dispatch("panic", src_lbl)
			elseif freeze_exit_hit then
				menu:close()
				clear_menu_control_block(false)
				flush_save(false)
				abort_probe_for_user_input()
				fsm:dispatch("freeze")
			else
				menu:tick(now_s)
				if not menu:is_open() then
					menu:arm_close_grace(now_s)
					flush_save(false)
				end
			end
			prev_rewind_held = false
			was_menu_open = menu:is_open()
			was_vicemenu_open = vicemenu_open
		elseif vicemenu_open then
			-- Suppress gameplay hotkeys while ViceMenu is open (fixes #18 leak + Alt-Tab Slow-Mo!).
			-- Always allow Panic and toggling Time Stop OFF while FROZEN so the user is never trapped.
			keys_mod.step_alt_tap_guard(alt_slowmo_guard, now_s, key_down, key_pressed, true)
			local kb_panic_allowed = (not direct_thaw_handled)
				and (type(cfg.key_panic) == "number" and cfg.key_panic > 0)
				and (vm_capture.get_mods("panic") > 0 or not MENU_NAV_CLEAR_VKS[cfg.key_panic])
			local kb_freeze_allowed = (not direct_thaw_handled)
				and (type(cfg.key_freeze) == "number" and cfg.key_freeze > 0)
				and (vm_capture.get_mods("freeze") > 0 or not MENU_NAV_CLEAR_VKS[cfg.key_freeze])
			if (not direct_thaw_handled) and (cur_pad_edge["panic"] or latched_panic or (kb_panic_allowed and vm_capture.key_hit("panic", cfg.key_panic, allow_kb_single))) then
				abort_probe_for_user_input()
				slowmo_user_enabled = false
				fsm:dispatch("panic", cur_pad_edge["panic"] and "gamepad" or "vicemenu_hotkey")
			elseif (not direct_thaw_handled)
				and fsm:get_state() == "FROZEN"
				and (cur_pad_edge["freeze"] or latched_freeze or (kb_freeze_allowed and key_pressed(cfg.key_freeze)))
			then
				abort_probe_for_user_input()
				fsm:dispatch("freeze")
			end
			prev_rewind_held = false
			was_menu_open = false
			was_vicemenu_open = true
		elseif was_menu_open or was_vicemenu_open or menu_toggled_this_tick then
			-- Just closed this tick: flush pending debounce and suppress gameplay hotkeys for this frame.
			if was_menu_open then
				flush_save(false)
				if not menu_panicked_this_tick and menu ~= nil and not menu:should_block_controls(now_s, true) then
					menu:arm_close_grace(now_s)
				end
			elseif was_vicemenu_open then
				flush_save(false)
			end
			was_menu_open = false
			was_vicemenu_open = false
			keys_mod.reset_alt_tap_guard(alt_slowmo_guard, true)
			local rw_held_now = vm_capture.key_down_b("rewind", cfg.key_rewind, allow_kb_single) or cur_pad_down["rewind"]
			prev_rewind_held = rw_held_now
		else
			was_menu_open = false
			was_vicemenu_open = false
			-- 1. Emergency Panic (highest priority)
			if (not direct_thaw_handled) and (vm_capture.key_hit("panic", cfg.key_panic, allow_kb_single) or cur_pad_edge["panic"] or latched_panic) then
				abort_probe_for_user_input()
				slowmo_user_enabled = false
				clear_menu_control_block(false)
				fsm:dispatch("panic", cur_pad_edge["panic"] and "gamepad" or "hotkey")
				prev_rewind_held = vm_capture.key_down_b("rewind", cfg.key_rewind, allow_kb_single) or cur_pad_down["rewind"]
			else
				local shift = (cfg.key_shift > 0) and key_down(cfg.key_shift)

				-- 2. Rewind speed presets (- / = or contextual DPAD DOWN/UP while rewinding)
				if is_rewind_enabled() then
					if vm_capture.key_hit("rewind_down", cfg.key_speed_down, allow_kb_single) or cur_pad_edge["rewind_down"] then
						local m = rw:step_speed(-1)
						cfg.rewind_speed_idx = rw:get_speed_idx()
						send_native_rw_speed(m)
						debounced_save()
						emit_menu_sync()
						toast(string.format("Rewind %.1fx", m), 1.2)
					elseif vm_capture.key_hit("rewind_up", cfg.key_speed_up, allow_kb_single) or cur_pad_edge["rewind_up"] then
						local m = rw:step_speed(1)
						cfg.rewind_speed_idx = rw:get_speed_idx()
						send_native_rw_speed(m)
						debounced_save()
						emit_menu_sync()
						toast(string.format("Rewind %.1fx", m), 1.2)
					end
				end

				-- 3. Slow-Mo speed adjustment (arrows / contextual DPAD ONLY when SLOWMO active)
				if fsm:get_state() == "SLOWMO" then
					if vm_capture.key_hit("slowmo_down", cfg.key_slowmo_down, allow_kb_single) or cur_pad_edge["slowmo_down"] then
						step_slowmo_speed(-1)
					elseif vm_capture.key_hit("slowmo_up", cfg.key_slowmo_up, allow_kb_single) or cur_pad_edge["slowmo_up"] then
						step_slowmo_speed(1)
					end
				end

				-- 4. Freeze / SlowMo toggles (Alt uses hardened tap-release + chord/discontinuity guard)
				if (not direct_thaw_handled) and (vm_capture.key_hit("freeze", cfg.key_freeze, allow_kb_single) or cur_pad_edge["freeze"] or latched_freeze) then
					abort_probe_for_user_input()
					fsm:dispatch("freeze")
				end
				local slowmo_kb_hit = false
				if vm_capture.get_mods("slowmo") > 0 then
					keys_mod.reset_alt_tap_guard(alt_slowmo_guard, false)
					slowmo_kb_hit = vm_capture.kb_edge["slowmo"] == true
				elseif cfg.key_slowmo == 0x12 then
					slowmo_kb_hit = keys_mod.step_alt_tap_guard(alt_slowmo_guard, now_s, key_down, key_pressed, discontinuity or vicemenu_open or kb_combo_hit)
				else
					keys_mod.reset_alt_tap_guard(alt_slowmo_guard, false)
					slowmo_kb_hit = allow_kb_single and key_pressed(cfg.key_slowmo)
				end
				if slowmo_kb_hit or cur_pad_edge["slowmo"] then
					abort_probe_for_user_input()
					fsm:dispatch("slowmo")
				end

				-- 5. Return velocity & Dev HUD toggles
				if vm_capture.key_hit("vel_toggle", cfg.key_vel_toggle, allow_kb_single) or cur_pad_edge["vel_toggle"] then
					local nv = not (cfg.preserve_velocity == true)
					cfg.preserve_velocity = nv
					bm:set_mode(if nv then "kinetic" else "static")
					debounced_save()
					emit_menu_sync()
					toast(nv and "Return Vel: KEEP" or "Return Vel: ZERO", 1.5)
				end
				if vm_capture.key_hit("dev_hud", cfg.key_dev_hud, allow_kb_single) or cur_pad_edge["dev_hud"] then
					toggle_dev_hud_and_save()
				end

				-- 6. Bookmark save / restore (+ legacy Shift+HOME / Shift+END only when no explicit combo fired)
				if vm_capture.key_hit("bm_save", cfg.key_bm_save, allow_kb_single) then
					if shift and vm_capture.get_mods("bm_save") == 0 and allow_kb_single then
						local mode = bm:toggle_mode()
						cfg.bookmark_mode = mode
						cfg.preserve_velocity = (mode == "kinetic")
						debounced_save()
						emit_menu_sync()
						toast(cfg.preserve_velocity and "Return Vel: KEEP" or "Return Vel: ZERO", 1.5)
					else
						fsm:dispatch("save_bm")
					end
				elseif cur_pad_edge["bm_save"] then
					fsm:dispatch("save_bm")
				end

				if vm_capture.key_hit("bm_restore", cfg.key_bm_restore, allow_kb_single) then
					if shift and vm_capture.get_mods("bm_restore") == 0 and allow_kb_single then
						toggle_dev_hud_and_save()
					else
						abort_probe_for_user_input()
						fsm:dispatch("restore_bm")
					end
				elseif cur_pad_edge["bm_restore"] then
					abort_probe_for_user_input()
					fsm:dispatch("restore_bm")
				end

				-- 7. Rewind hold edge (enter on down, release on up)
				local rewind_held = vm_capture.key_down_b("rewind", cfg.key_rewind, allow_kb_single) or cur_pad_down["rewind"]
				if rewind_held and not prev_rewind_held then
					if is_rewind_enabled() then
						abort_probe_for_user_input()
						fsm:dispatch("rewind_start")
					else
						toast("Rewind is disabled", 2.0)
					end
				elseif (not rewind_held) and prev_rewind_held then
					if fsm:get_state() == "REWINDING" then
						fsm:dispatch("rewind_end")
					end
				end
				prev_rewind_held = rewind_held
			end
		end
	end

	-- Block all game controls except camera look & walking while menu is open, during close-edge grace,
	-- or during ViceMenu live bind capture (+ brief release grace so Esc/B/gameplay keys never leak).
	-- RewindVI_INI.asi applies the lock on 100% of game script frames (blockGameInput + blockGameKey + PAD::*).
	-- When frame_guard is unavailable (older ASI), fall back to Luau-side PAD::* blocking.
	local want_menu_lock = vm_capture.active or vm_capture.grace_active
	if not want_menu_lock and not menu_panicked_this_tick and menu ~= nil then
		local close_held = key_down(0x1B)
			or key_down(0x08)
			or (cfg.key_menu > 0 and key_down(cfg.key_menu))
			or (pad_on and pad_is_down_cb("B"))
			or cur_pad_down["menu"]
		want_menu_lock = menu:should_block_controls(now_s, close_held)
	end
	if want_menu_lock then
		if not menu_lock_logged_for_open then
			menu_lock_logged_for_open = true
			local mvk = (type(cfg.key_menu) == "number" and cfg.key_menu > 0 and cfg.key_menu <= 255) and math.floor(cfg.key_menu) or 0
			log_msg(string.format(
				"[RewindVI] menu lock: mode=%s frame_guard=%s menu_vk=0x%02X",
				if menu_lock_bridge_ready then "bridge+luau" else "luau-only",
				tostring(menu_lock_bridge_ready),
				mvk
			))
		end
		send_menu_lock(true, now_s, false)
		if not menu_lock_bridge_ready then
			pcall(natives.block_game_controls_except_look_move)
		end
	elseif menu_lock_sent_active or menu_lock_logged_for_open then
		send_menu_lock(false, now_s, true)
	end

	-- Advance non-blocking capability probe (only when IDLE and entity exists)
	if probe_ref:is_running() and fsm:get_state() == "IDLE" and not dead and not switching and cur_mover ~= nil then
		probe_ref:tick(dt, cur_mover, cur_is_veh)
	end

	-- Per-state runtime tick
	local st = fsm:get_state()
	if st == "FROZEN" then
		local ok_ts, why_ts = ts:tick(dt, cur_ped, cur_veh, cur_mover, cur_is_veh)
		if not ok_ts then
			slowmo_user_enabled = false
			fsm:dispatch("external", why_ts or "ts_lost")
		end
	elseif st == "SLOWMO" then
		local ok_sm, why_sm = sm:tick(dt, cur_ped, now_s)
		if not ok_sm then
			slowmo_user_enabled = false
			fsm:dispatch("external", why_sm or "sm_abort")
		end
	elseif st == "REWINDING" then
		if not native_rw_active then
			local ok_rw, err_rw = rw:tick(dt, rw:get_speed_mult())
			if not ok_rw then
				local err_str = tostring(err_rw or "tick_failed")
				log_msg("[RewindVI][ERR] rw:tick failed: " .. err_str)
				record_error("rw_tick: " .. err_str)
				toast("Rewind stopped: " .. err_str, 2.2)
				prev_rewind_held = false
				if fsm:get_state() == "REWINDING" then
					local ok_end = pcall(fsm.dispatch, fsm, "rewind_end")
					if not ok_end or fsm:get_state() == "REWINDING" then
						slowmo_user_enabled = false
						local ok_ext = pcall(fsm.dispatch, fsm, "external", "rw_tick_failed")
						if not ok_ext or fsm:get_state() == "REWINDING" then
							fsm:reset_to_idle("rw_tick_failed")
						end
					end
				end
			end
		end
	elseif st == "TELEPORTING" then
		local done, timed_out, ok_tp = bm:tick_restore(dt, cur_ped, cur_mover, cur_is_veh, now_s)
		if done then
			if ok_tp == false then
				toast("BM lost mover", 2.5)
				slowmo_user_enabled = false
				fsm:dispatch("external", "bm_mover_lost")
			else
				fsm:dispatch(timed_out and "tp_timeout" or "tp_done")
			end
		end
	end

	-- Advance post-exit velocity/engine/calm/deaf retries (Luau fallback only; native ASI owns these when ready).
	if is_rewind_enabled() and (not native_rw_ready) and (st == "IDLE" or st == "SLOWMO" or st == "FROZEN") and type(rw.post_exit_step) == "function" then
		rw:post_exit_step(dt)
	end

	-- Record timeline snapshot ONLY in safe live states (paused when RewindVI_Rewind.asi is ready).
	if is_rewind_enabled()
		and (not native_rw_ready)
		and fsm:is_recording_allowed()
		and ped_ok
		and not dead
		and not switching
		and not probe_ref:mutating_time_scale()
		and not bm:is_streaming()
		and cur_mover ~= nil
	then
		local discont_arg = pending_discont
		local bm_jump_arg = pending_bm_jump
		local frozen_bound_arg = pending_frozen_bound
		local wrote = rw:record_tick(dt, segment_id, cur_ped, cur_mover, cur_is_veh, discont_arg, bm_jump_arg, frozen_bound_arg)
		-- Consume pending_discont even if wrote==false so a reset never loops every frame.
		if discont_arg then
			pending_discont = false
		end
		if wrote then
			pending_bm_jump = false
			pending_frozen_bound = false
		end
	end

	-- Compact wall-clock perf telemetry (<= 1 Hz memory poll, rolling 128-sample us ring for RWVI_TELEM_V1)
	local wall_s = clock_mod.now_seconds() - t_prof0
	local wall_ms = wall_s * 1000.0
	local wall_us = math.max(0, math.floor(wall_s * 1000000.0 + 0.5))
	total_tick_count += 1
	if wall_us > 5000 then
		over5ms_count += 1
	end
	frame_us_head = (frame_us_head % TELEM_RING_CAP) + 1
	frame_us_ring[frame_us_head] = wall_us
	if frame_us_count < TELEM_RING_CAP then
		frame_us_count += 1
	end

	perf_frames += 1
	perf_sum_ms += wall_ms
	if wall_ms > perf_max_ms then
		perf_max_ms = wall_ms
	end
	perf_elapsed_s += dt
	hud_perf_frames += 1
	hud_perf_sum_ms += wall_ms
	hud_perf_elapsed_s += dt
	if hud_perf_elapsed_s >= HUD_MEM_INTERVAL_S then
		last_avg_ms = if hud_perf_frames > 0 then (hud_perf_sum_ms / hud_perf_frames) else 0.0
		last_mem_kb = get_self_memory_kb()
		hud_perf_elapsed_s = 0.0
		hud_perf_frames = 0
		hud_perf_sum_ms = 0.0
	end

	-- Update HUD via reused snapshot table (rebuild cached strings <= 4 Hz or on change)
	local rf, rs = fsm:get_flags()
	local self_n, world_n, sparse_n = 0, 0, 0
	local self_sec = 0.0
	local world_sec = 0.0
	if native_rw_ready then
		self_n = native_rw_active_cnt
		world_n = native_rw_tracks
		sparse_n = native_rw_reborn + native_rw_ghosts + native_rw_explosions + native_rw_particles
		self_sec = native_rw_span_s
		world_sec = native_rw_span_s
	else
		local rw_stats = if type(rw.get_hud_stats) == "function" then rw:get_hud_stats() else nil
		self_n, world_n, sparse_n = rb:counts()
		if type(rw_stats) == "table" then
			if type(rw_stats.player_samples) == "number" then self_n = rw_stats.player_samples end
			if type(rw_stats.world_tracks) == "number" then world_n = rw_stats.world_tracks end
			if type(rw_stats.total_samples) == "number" then sparse_n = rw_stats.total_samples end
			if type(rw_stats.buffer_span_s) == "number" then
				self_sec = rw_stats.buffer_span_s
				world_sec = rw_stats.buffer_span_s
			end
		elseif type(rb.buffer_span_s) == "function" then
			local sp = rb:buffer_span_s(cur_ped)
			if type(sp) == "number" then
				self_sec = sp
				world_sec = sp
			end
		end
	end
	local sm_tel = sm:get_telemetry()
	local pr_stg, pr_tot, pr_lbl = probe_ref:progress()
	local sm_status = ""
	if type(sm_tel.paused_reason) == "string" and sm_tel.paused_reason ~= "" then
		sm_status = sm_tel.paused_reason
	elseif sm_tel.fallback_active then
		sm_status = "hold:ts"
	end

	hud_snap.state = fsm:get_state()
	hud_snap.resume_frozen = rf
	hud_snap.resume_slowmo = rs
	hud_snap.rewind_speed = if native_rw_ready and native_rw_rewinding then native_rw_speed else rw:get_speed_mult()
	hud_snap.slowmo_backend = sm_tel.backend
	hud_snap.slowmo_speed = sm_tel.speed
	hud_snap.slowmo_status = sm_status
	hud_snap.preserve_velocity = (cfg.preserve_velocity ~= false)
	hud_snap.bm_slot = bm:get_slot()
	hud_snap.bm_mode = bm:get_mode()
	hud_snap.bm_saved = bm:has_slot()
	hud_snap.focus_just_exited = (now_s < focus_exit_until_s)
	hud_snap.focus_meter = sm_tel.cur_meter
	hud_snap.focus_min = sm_tel.min_meter
	hud_snap.focus_max = sm_tel.max_meter
	hud_snap.focus_rearm = sm_tel.rearm_retries
	hud_snap.tick_hz = clk.hz_ema
	hud_snap.avg_ms = last_avg_ms
	hud_snap.mem_kb = last_mem_kb
	hud_snap.segment_id = segment_id
	local ts_tel = ts:get_telemetry()
	local pr_run = probe_ref:is_running()
	hud_snap.probe_running = pr_run
	hud_snap.probe_stage = if pr_run then pr_stg else 0
	hud_snap.probe_total = pr_tot
	hud_snap.probe_label = if pr_run then pr_lbl else ""
	hud_snap.self_count = self_n
	hud_snap.self_sec = self_sec
	hud_snap.world_count = world_n
	hud_snap.world_sec = world_sec
	hud_snap.sparse_count = sparse_n
	hud_snap.rewind_enabled = is_rewind_enabled()
	hud_snap.ts_backend = ts_tel.active_backend
	hud_snap.ts_zero_tick = (ts_tel.verified_zero_tick == true)
	hud_snap.ts_fallback = (ts_tel.fallback_active == true)
	hud:update(hud_snap, now_s)

	if perf_elapsed_s >= (cfg.perf_log_interval_s or 10.0) then
		local avg_ms = (perf_frames > 0) and (perf_sum_ms / perf_frames) or 0.0
		local mem_kb = last_mem_kb
		if mem_kb <= 0.0 then
			mem_kb = get_self_memory_kb()
			last_mem_kb = mem_kb
		end
		last_avg_ms = avg_ms
		local st_now = fsm:get_state()
		local extra = ""
		if st_now == "FROZEN" then
			extra = string.format(" drift=%.4fm", ts_tel.max_drift_m or 0.0)
		elseif st_now == "SLOWMO" then
			extra = string.format(" spd=%.2fx f=%.2f[%.2f..%.2f] drop=%.3f r=%d", sm_tel.speed, sm_tel.cur_meter, sm_tel.min_meter, sm_tel.max_meter, sm_tel.sawtooth_drop, sm_tel.rearm_retries)
		end
		log_msg(string.format(
			"[RewindVI][PERF] st=%s hz=%.1f avg=%.2fms max=%.2fms mem=%.0fKB S=%d W=%d B=%d seg=%d%s",
			st_now, clk.hz_ema, avg_ms, perf_max_ms, mem_kb, self_n, world_n, sparse_n, segment_id, extra
		))
		perf_elapsed_s = 0.0
		perf_frames = 0
		perf_sum_ms = 0.0
		perf_max_ms = 0.0
	end

	emit_telemetry(now_s, false)
end

-- ---- Startup banner & optional one-time capability probe ----

local total_bytes = rb:memory_bytes()
log_msg(string.format(
	"[RewindVI] Started (pre-INI) ViceHook=%s plat=%s buf=%dB (%.3f MiB) unit=%s backend=%s spd=%.2fx build=%d",
	get_version_string(),
	get_platform_string(),
	total_bytes,
	total_bytes / 1048576.0,
	clk.unit,
	sm.backend,
	sm:get_speed(),
	cfg.probe_build_id
))

if cfg.probe_enabled and not probe_done_for_build then
	probe_ref:start("startup_build_mismatch")
end

-- ---- Primary coroutine tick loop (ALWAYS vise.wait(0) and pcall!) ----

if vise ~= nil and type(vise.on_tick) == "function" then
	vise.on_tick(function(_spawn_dt)
		while not unloaded do
			local ok, err = pcall(tick_body)
			if not ok then
				local err_t = clock_mod.now_seconds()
				local oom_hit = is_oom_error(err)
				if oom_hit then
					-- Free rewind timeline BEFORE formatting traceback/telemetry strings so recovery succeeds!
					clear_rewind_history_safe("oom")
					try_gc_collect()
					last_oom_recover_s = err_t
				end
				local se = if oom_hit then "not enough memory" else short_err(err)
				record_error("tick: " .. se)
				slowmo_user_enabled = false
				if err_t < last_tick_err_cleanup_s or (err_t - last_tick_err_cleanup_s) >= TICK_ERR_CLEANUP_INTERVAL_S then
					last_tick_err_cleanup_s = err_t
					local ok_rst = pcall(fsm.reset_to_idle, fsm, "tick_error")
					if not ok_rst then
						pcall(force_cleanup_all, "tick_error")
					end
				end
				if err_t < last_tick_err_log_s or (err_t - last_tick_err_log_s) >= TICK_ERR_LOG_INTERVAL_S then
					last_tick_err_log_s = err_t
					log_msg("[RewindVI][ERR] tick: " .. se)
					toast("Recovered from error -> IDLE", 3.0)
				end
				pcall(emit_telemetry, err_t, true)
				prev_rewind_held = false
			end
			vise.wait(0)
		end
	end)
end
