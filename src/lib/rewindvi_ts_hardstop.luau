--!nonstrict
-- rewindvi_ts_hardstop.luau
-- Pure-Luau fallback backend ("hardstop"):
--   - SET_TIME_SCALE(0.0) re-asserted every tick (never non-zero slow-mo!)
--   - CLOCK::PAUSE_CLOCK(true, false)
--   - CLOCK::_SET_MILLISECONDS_PER_GAME_MINUTE(0x7FFFFFFF), restored from prior GET value
--   - MISC::_SET_WEATHER_TYPE_FROZEN(true), restored from exact prior GET bool
--   - ENTITY::FREEZE_ENTITY_POSITION(mover, true) + 0.01 m anchor drift repin
--   - CAM::STOP_GAMEPLAY_CAM_SHAKING(true)
--   - Exact vel/rotvel conservation on exit(restore_physics == true)
-- Zero per-tick heap allocations. UTF-8 without BOM.

local function try_require(name: string): any
	local ok, mod = pcall(require, name)
	if ok and type(mod) == "table" then
		return mod
	end
	local ok2, mod2 = pcall(require, "./" .. name)
	if ok2 and type(mod2) == "table" then
		return mod2
	end
	return nil
end

local default_anchor_mod = try_require("rewindvi_ts_anchor")

local M = {}

local LOG_TAG = "[RewindVI][TS] "
local MAX_LOG_LEN = 210
local FROZEN_MS_PER_GAME_MINUTE = 0x7FFFFFFF
local DEFAULT_MS_PER_GAME_MINUTE = 2000
local ZERO_TICK_CONFIRM = 3

local FALLBACK_H = {
	GET_MS_PER_GAME_MINUTE = "0x9AFE13AD1B3472ED", -- "->i32"
	SET_MS_PER_GAME_MINUTE = "0xB7253097FB1124C7", -- "i32->"
	GET_WEATHER_TYPE_FROZEN = "0x538F38AD956F1774", -- "->b"
	SET_WEATHER_TYPE_FROZEN = "0x247EEB5028B53208", -- "b->"
	STOP_GAMEPLAY_CAM_SHAKING = "0x6F049A061F21BC2D", -- "b->"
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
}

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	if anchor_mod == nil then
		error("rewindvi_ts_hardstop: missing anchor_mod (rewindvi_ts_anchor)")
	end
	local is_finite = anchor_mod.is_finite
	local u32_diff = anchor_mod.u32_diff
	local default_log = anchor_mod.default_log
	local resolve_hash = anchor_mod.resolve_hash
	local safe_native = anchor_mod.safe_native

	local natives = deps.natives
	local anchor = deps.anchor
	local log_fn = deps.log or default_log

	local function emit_log(msg: string)
		local line = LOG_TAG .. msg
		if #line > MAX_LOG_LEN then
			line = string.sub(line, 1, MAX_LOG_LEN)
		end
		pcall(log_fn, line)
	end

	local h_get_ms_per_min = resolve_hash(natives, "GET_MS_PER_GAME_MINUTE", FALLBACK_H.GET_MS_PER_GAME_MINUTE)
	local h_set_ms_per_min = resolve_hash(natives, "SET_MS_PER_GAME_MINUTE", FALLBACK_H.SET_MS_PER_GAME_MINUTE)
	local h_get_weather_frozen = resolve_hash(natives, "GET_WEATHER_TYPE_FROZEN", FALLBACK_H.GET_WEATHER_TYPE_FROZEN)
	local h_set_weather_frozen = resolve_hash(natives, "SET_WEATHER_TYPE_FROZEN", FALLBACK_H.SET_WEATHER_TYPE_FROZEN)
	local h_stop_cam_shake = resolve_hash(natives, "STOP_GAMEPLAY_CAM_SHAKING", FALLBACK_H.STOP_GAMEPLAY_CAM_SHAKING)
	local h_game_timer = resolve_hash(natives, "GET_GAME_TIMER", FALLBACK_H.GET_GAME_TIMER)
	local h_frame_count = resolve_hash(natives, "GET_FRAME_COUNT", FALLBACK_H.GET_FRAME_COUNT)

	local self = {}
	self.active = false
	self.s_stop_used = 0.0
	self.game_timer_delta = 0
	self.frame_count_delta = 0
	self.verified_zero_tick = false
	self.reassert_count = 0

	local saved_ms_per_min: number? = nil
	local ms_per_min_applied = false
	local saved_weather_frozen = false
	local saved_weather_valid = false
	local weather_frozen_applied = false

	local has_last_gt = false
	local last_gt = 0
	local has_last_fc = false
	local last_fc = 0
	local zero_streak = 0

	local function read_game_timer(): (boolean, number)
		local ok, v = safe_native(natives, h_game_timer, "->i32")
		if ok and is_finite(v) then
			return true, v
		end
		return false, 0
	end

	local function read_frame_count(): (boolean, number)
		local ok, v = safe_native(natives, h_frame_count, "->i32")
		if ok and is_finite(v) then
			return true, v
		end
		return false, 0
	end

	local function restore_globals()
		pcall(natives.pause_clock, false, false)
		if ms_per_min_applied then
			local restore_ms = DEFAULT_MS_PER_GAME_MINUTE
			if saved_ms_per_min ~= nil and saved_ms_per_min > 0 and saved_ms_per_min < FROZEN_MS_PER_GAME_MINUTE then
				restore_ms = math.floor(saved_ms_per_min)
			end
			pcall(safe_native, natives, h_set_ms_per_min, "i32->", restore_ms)
			ms_per_min_applied = false
			saved_ms_per_min = nil
		end
		if weather_frozen_applied then
			local restore_wf = if saved_weather_valid then saved_weather_frozen else false
			pcall(safe_native, natives, h_set_weather_frozen, "b->", restore_wf)
			weather_frozen_applied = false
			saved_weather_valid = false
			saved_weather_frozen = false
		end
		pcall(natives.set_time_scale, 1.0)
	end

	local function reset_counters()
		self.game_timer_delta = 0
		self.frame_count_delta = 0
		self.verified_zero_tick = false
		self.reassert_count = 0
		has_last_gt = false
		last_gt = 0
		has_last_fc = false
		last_fc = 0
		zero_streak = 0
	end

	function self:enter(ped: any, mover: any, is_veh: boolean, capture_new_clock: boolean?): (boolean, string?)
		local ok_cap, why_cap = anchor:capture(ped, mover, is_veh, capture_new_clock)
		if not ok_cap then
			return false, why_cap
		end

		reset_counters()
		self.s_stop_used = 0.0

		local ok_ms, cur_ms
		if natives ~= nil and type(natives.get_ms_per_game_minute) == "function" then
			ok_ms, cur_ms = natives.get_ms_per_game_minute()
		else
			ok_ms, cur_ms = safe_native(natives, h_get_ms_per_min, "->i32")
		end
		if ok_ms and is_finite(cur_ms) and cur_ms > 0 and cur_ms < FROZEN_MS_PER_GAME_MINUTE then
			saved_ms_per_min = math.floor(cur_ms)
		else
			saved_ms_per_min = nil
		end

		local ok_wf, cur_wf = safe_native(natives, h_get_weather_frozen, "->b")
		if ok_wf and type(cur_wf) == "boolean" then
			saved_weather_frozen = cur_wf
			saved_weather_valid = true
		else
			saved_weather_frozen = false
			saved_weather_valid = false
		end

		pcall(natives.pause_clock, true, false)

		local ok_set_ms = safe_native(natives, h_set_ms_per_min, "i32->", FROZEN_MS_PER_GAME_MINUTE)
		ms_per_min_applied = ok_set_ms

		local ok_set_wf = safe_native(natives, h_set_weather_frozen, "b->", true)
		weather_frozen_applied = ok_set_wf

		local data = anchor:get()
		pcall(natives.freeze, data.mover, true)
		pcall(safe_native, natives, h_stop_cam_shake, "b->", true)
		pcall(natives.set_time_scale, 0.0)

		local ok_gt, gt0 = read_game_timer()
		if ok_gt then
			has_last_gt = true
			last_gt = gt0
		end
		local ok_fc, fc0 = read_frame_count()
		if ok_fc then
			has_last_fc = true
			last_fc = fc0
		end

		self.active = true
		emit_log(string.format(
			"hardstop enter ms_min=%d wf=%s gt=%d fc=%d",
			saved_ms_per_min or -1,
			if saved_weather_valid then tostring(saved_weather_frozen) else "?",
			last_gt,
			last_fc
		))
		return true, nil
	end

	function self:tick(_dt: number, _ped: any?, _veh: any?, _mover: any?, _is_veh: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end

		-- Engine resets SET_TIME_SCALE every frame; re-assert strictly 0.0 (never slow-mo).
		pcall(natives.set_time_scale, 0.0)
		pcall(natives.pause_clock, true, false)
		self.reassert_count += 1

		local ok_gt, cur_gt = read_game_timer()
		local gt_delta = 0
		local compared_gt = false
		if ok_gt then
			if has_last_gt then
				gt_delta = u32_diff(cur_gt, last_gt)
				compared_gt = true
			end
			has_last_gt = true
			last_gt = cur_gt
		end
		self.game_timer_delta = gt_delta

		local ok_fc, cur_fc = read_frame_count()
		local fc_delta = 0
		if ok_fc then
			if has_last_fc then
				fc_delta = u32_diff(cur_fc, last_fc)
			end
			has_last_fc = true
			last_fc = cur_fc
		end
		self.frame_count_delta = fc_delta

		if compared_gt then
			if gt_delta == 0 then
				zero_streak += 1
				if zero_streak >= ZERO_TICK_CONFIRM then
					self.verified_zero_tick = true
				end
			else
				zero_streak = 0
				self.verified_zero_tick = false
			end
		end

		local ok_anc, why_anc = anchor:check_and_repin(true)
		if not ok_anc then
			return false, why_anc
		end

		return true, nil
	end

	function self:refreeze(): number
		if not self.active then
			return 0
		end
		local data = anchor:get()
		if data.valid and data.mover ~= nil and anchor:valid_ent(data.mover) and anchor:model_matches_closed(data.mover, data.model_u32) then
			pcall(natives.freeze, data.mover, true)
		end
		pcall(natives.set_time_scale, 0.0)
		pcall(natives.pause_clock, true, false)
		return 0
	end

	function self:exit(restore_physics: boolean): boolean
		local was_active = self.active
		local reasserts = self.reassert_count
		local verified_z = self.verified_zero_tick
		pcall(anchor.unfreeze_targets, anchor)
		restore_globals()
		if restore_physics then
			anchor:restore_clock()
			anchor:restore_mover_physics()
		end
		if was_active then
			emit_log(string.format(
				"hardstop exit restore=%d reassert=%d z=%d",
				if restore_physics then 1 else 0,
				reasserts,
				if verified_z then 1 else 0
			))
		end
		self.active = false
		reset_counters()
		anchor:reset()
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		pcall(anchor.unfreeze_targets, anchor)
		restore_globals()
		if panic_recover == true then
			pcall(anchor.panic_eject_if_stuck, anchor)
		end
		self.active = false
		reset_counters()
		anchor:reset()
	end

	return self
end

return M
