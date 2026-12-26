--!nonstrict
-- rewindvi_ts_pause.luau
-- Rank-1 Native Engine Pause backend ("game_pause"):
--   MISC::SET_THIS_SCRIPT_CAN_BE_PAUSED(false) BEFORE MISC::SET_GAME_PAUSED(true)
--   plus CLOCK::PAUSE_CLOCK(true, false) as belt-and-suspenders guard.
-- Leaves real Pause Menu fully openable (never disables PAD control actions).
-- Verifies zero-tick via wrapping u32 GET_GAME_TIMER delta; detects Pause Menu
-- gaps (wall_dt > 0.250 or dt > 0.250) and re-asserts pause cleanly.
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
local PAUSE_GAP_S = 0.250
local ZERO_TICK_CONFIRM = 3
local INEFFECTIVE_TICKS = 6
local INEFFECTIVE_ELAPSED_S = 0.25
local HEARTBEAT_INTERVAL_S = 1.0
local REASSERT_LOG_INTERVAL_S = 0.5

local FALLBACK_H = {
	SET_THIS_SCRIPT_CAN_BE_PAUSED = "0x860915E7CDEAC891", -- "b->"
	SET_GAME_PAUSED = "0xD74E21B50513F772", -- "b->"
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	GET_SYSTEM_TIME = "0xE81CA5834180DDAB", -- "->i32"
	GET_ID_OF_THIS_THREAD = "0x9410969FAAADA3CB", -- "->i32"
}

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	if anchor_mod == nil then
		error("rewindvi_ts_pause: missing anchor_mod (rewindvi_ts_anchor)")
	end
	local is_finite = anchor_mod.is_finite
	local u32_diff = anchor_mod.u32_diff
	local wall_now_s = anchor_mod.wall_now_s
	local default_log = anchor_mod.default_log
	local resolve_hash = anchor_mod.resolve_hash
	local safe_native = anchor_mod.safe_native

	local natives = deps.natives
	local anchor = deps.anchor
	local log_fn = deps.log or default_log

	local h_script_pausable = resolve_hash(natives, "SET_THIS_SCRIPT_CAN_BE_PAUSED", FALLBACK_H.SET_THIS_SCRIPT_CAN_BE_PAUSED)
	local h_game_paused = resolve_hash(natives, "SET_GAME_PAUSED", FALLBACK_H.SET_GAME_PAUSED)
	local h_game_timer = resolve_hash(natives, "GET_GAME_TIMER", FALLBACK_H.GET_GAME_TIMER)
	local h_frame_count = resolve_hash(natives, "GET_FRAME_COUNT", FALLBACK_H.GET_FRAME_COUNT)
	local h_sys_time = resolve_hash(natives, "GET_SYSTEM_TIME", FALLBACK_H.GET_SYSTEM_TIME)
	local h_thread_id = resolve_hash(natives, "GET_ID_OF_THIS_THREAD", FALLBACK_H.GET_ID_OF_THIS_THREAD)

	local self = {}
	self.active = false
	self.suspended_for_pause_menu = false
	self.game_timer_delta = 0
	self.frame_count_delta = 0
	self.verified_zero_tick = false
	self.pause_menu_gaps = 0
	self.reassert_count = 0
	self.ineffective = false

	local has_last_gt = false
	local last_gt = 0
	local has_last_fc = false
	local last_fc = 0
	local last_tid = -1
	local zero_streak = 0
	local nonzero_streak = 0
	local nonzero_elapsed_s = 0.0
	local last_wall_s: number? = nil
	local last_hb_s = 0.0
	local last_reassert_log_s = -10.0

	local function emit_log(msg: string)
		local line = LOG_TAG .. msg
		if #line > MAX_LOG_LEN then
			line = string.sub(line, 1, MAX_LOG_LEN)
		end
		pcall(log_fn, line)
	end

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

	local function read_sys_time(): (boolean, number)
		local ok, v = safe_native(natives, h_sys_time, "->i32")
		if ok and is_finite(v) then
			return true, v
		end
		return false, 0
	end

	local function read_thread_id(): number
		local ok, v = safe_native(natives, h_thread_id, "->i32")
		if ok and is_finite(v) then
			return math.floor(v)
		end
		return -1
	end

	local function assert_pause(): boolean
		local ok_sp = safe_native(natives, h_script_pausable, "b->", false)
		if not ok_sp then
			return false
		end
		local ok_gp = safe_native(natives, h_game_paused, "b->", true)
		if not ok_gp then
			return false
		end
		pcall(natives.pause_clock, true, false)
		return true
	end

	-- Strict unpause order: SET_GAME_PAUSED(false) FIRST, then SET_THIS_SCRIPT_CAN_BE_PAUSED(true),
	-- then PAUSE_CLOCK(false, false), then SET_TIME_SCALE(1.0) — each in its own pcall!
	local function release_pause_strict()
		pcall(safe_native, natives, h_game_paused, "b->", false)
		pcall(safe_native, natives, h_script_pausable, "b->", true)
		pcall(natives.pause_clock, false, false)
		pcall(natives.set_time_scale, 1.0)
	end

	local function reset_streaks()
		has_last_gt = false
		last_gt = 0
		has_last_fc = false
		last_fc = 0
		zero_streak = 0
		nonzero_streak = 0
		nonzero_elapsed_s = 0.0
		last_wall_s = nil
	end

	local function reset_counters()
		self.game_timer_delta = 0
		self.frame_count_delta = 0
		self.verified_zero_tick = false
		self.pause_menu_gaps = 0
		self.reassert_count = 0
		self.ineffective = false
		last_tid = -1
		last_hb_s = 0.0
		last_reassert_log_s = -10.0
		reset_streaks()
	end

	local function seed_timers(now_w: number): (number, number, number, number)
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
		local _, st0 = read_sys_time()
		local tid0 = read_thread_id()
		last_tid = tid0
		last_wall_s = now_w
		last_hb_s = now_w
		return tid0, gt0, fc0, st0
	end

	function self:enter(ped: any, mover: any, is_veh: boolean, capture_new_clock: boolean?): (boolean, string?)
		local ok_cap, why_cap = anchor:capture(ped, mover, is_veh, capture_new_clock)
		if not ok_cap then
			return false, why_cap
		end

		reset_counters()
		self.suspended_for_pause_menu = false

		-- CRITICAL: exempt this script fiber BEFORE pausing the game.
		local ok_sp = safe_native(natives, h_script_pausable, "b->", false)
		if not ok_sp then
			anchor:reset()
			emit_log("pause enter failed: script_unpausable_failed")
			return false, "script_unpausable_failed"
		end

		local ok_gp = safe_native(natives, h_game_paused, "b->", true)
		if not ok_gp then
			pcall(safe_native, natives, h_script_pausable, "b->", true)
			pcall(natives.pause_clock, false, false)
			anchor:reset()
			emit_log("pause enter failed: set_game_paused_failed")
			return false, "set_game_paused_failed"
		end

		pcall(natives.pause_clock, true, false)

		local now_w = wall_now_s()
		local tid0, gt0, fc0, st0 = seed_timers(now_w)
		self.active = true
		emit_log(string.format("pause enter tid=%d gt=%d fc=%d st=%d", tid0, gt0, fc0, st0))
		return true, nil
	end

	function self:suspend_for_pause_menu(): boolean
		if not self.active then
			return false
		end
		local tid = read_thread_id()
		local _, gt = read_game_timer()
		release_pause_strict()
		self.active = false
		self.suspended_for_pause_menu = true
		reset_streaks()
		emit_log(string.format("pause suspend for Pause Menu tid=%d gt=%d", tid, gt))
		return true
	end

	function self:resume_after_pause_menu(): (boolean, string?)
		if not self.suspended_for_pause_menu then
			return false, "not_suspended"
		end
		local ok_sp = safe_native(natives, h_script_pausable, "b->", false)
		if not ok_sp then
			self.suspended_for_pause_menu = false
			emit_log("pause resume failed: script_unpausable_failed")
			return false, "script_unpausable_failed"
		end
		local ok_gp = safe_native(natives, h_game_paused, "b->", true)
		if not ok_gp then
			pcall(safe_native, natives, h_script_pausable, "b->", true)
			pcall(natives.pause_clock, false, false)
			self.suspended_for_pause_menu = false
			emit_log("pause resume failed: set_game_paused_failed")
			return false, "set_game_paused_failed"
		end
		pcall(natives.pause_clock, true, false)
		reset_streaks()
		self.pause_menu_gaps += 1
		self.reassert_count += 1
		local now_w = wall_now_s()
		local tid, gt, fc, st = seed_timers(now_w)
		self.suspended_for_pause_menu = false
		self.active = true
		emit_log(string.format("pause resume after Pause Menu tid=%d gt=%d fc=%d st=%d gaps=%d", tid, gt, fc, st, self.pause_menu_gaps))
		return true, nil
	end

	function self:tick(dt: number, _ped: any?, _veh: any?, _mover: any?, _is_veh: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end

		local now_w = wall_now_s()
		local wall_dt = 0.0
		if last_wall_s ~= nil and now_w >= last_wall_s then
			wall_dt = now_w - last_wall_s
		end
		last_wall_s = now_w

		-- Re-assert script exemption every tick; log immediately if game script thread ID changes.
		pcall(safe_native, natives, h_script_pausable, "b->", false)
		local tid = read_thread_id()
		if last_tid ~= -1 and tid ~= -1 and tid ~= last_tid then
			emit_log(string.format("pause tid changed %d->%d (re-exempted)", last_tid, tid))
		end
		if tid ~= -1 then
			last_tid = tid
		end

		local raw_dt = if is_finite(dt) and dt > 0.0 then dt else 0.0
		local pause_menu_gap = (wall_dt > PAUSE_GAP_S) or (raw_dt > PAUSE_GAP_S)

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

		if pause_menu_gap then
			self.pause_menu_gaps += 1
			pcall(assert_pause)
			self.reassert_count += 1
			zero_streak = 0
			nonzero_streak = 0
			nonzero_elapsed_s = 0.0
			last_hb_s = now_w
			emit_log(string.format("pause gap wall=%.3fs raw=%.3fs gaps=%d tid=%d", wall_dt, raw_dt, self.pause_menu_gaps, last_tid))
			return true, nil
		end

		if compared_gt then
			if gt_delta == 0 then
				zero_streak += 1
				nonzero_streak = 0
				nonzero_elapsed_s = 0.0
				if not self.verified_zero_tick and zero_streak >= ZERO_TICK_CONFIRM then
					self.verified_zero_tick = true
					emit_log(string.format("pause verified_zero_tick gt=%d fc=%d tid=%d", last_gt, last_fc, last_tid))
				end
			else
				zero_streak = 0
				self.verified_zero_tick = false
				nonzero_streak += 1
				local step_s = if raw_dt < PAUSE_GAP_S then raw_dt else PAUSE_GAP_S
				if wall_dt > step_s then
					step_s = wall_dt
				end
				nonzero_elapsed_s += step_s
				pcall(assert_pause)
				self.reassert_count += 1
				if (now_w - last_reassert_log_s) >= REASSERT_LOG_INTERVAL_S then
					last_reassert_log_s = now_w
					emit_log(string.format("pause reassert dgt=%d n=%d tid=%d", gt_delta, self.reassert_count, last_tid))
				end
				if nonzero_streak >= INEFFECTIVE_TICKS and nonzero_elapsed_s >= INEFFECTIVE_ELAPSED_S then
					self.ineffective = true
					emit_log(string.format("pause ineffective streak=%d el=%.3fs dgt=%d tid=%d", nonzero_streak, nonzero_elapsed_s, gt_delta, last_tid))
					return false, "game_pause_ineffective"
				end
			end
		end

		-- 1.0 s wall-clock heartbeat to disambiguate live thread vs silent stall.
		if (now_w - last_hb_s) >= HEARTBEAT_INTERVAL_S then
			last_hb_s = now_w
			local _, cur_st = read_sys_time()
			emit_log(string.format("hb tid=%d gt=%d dgt=%d fc=%d st=%d pause_gaps=%d", last_tid, last_gt, gt_delta, last_fc, cur_st, self.pause_menu_gaps))
		end

		-- Drift guard (no FREEZE_ENTITY_POSITION side effect in game_pause).
		local ok_anc, why_anc = anchor:check_and_repin(false)
		if not ok_anc then
			return false, why_anc
		end

		return true, nil
	end

	function self:refreeze(): number
		if not self.active then
			return 0
		end
		pcall(assert_pause)
		self.reassert_count += 1
		return 0
	end

	function self:exit(restore_physics: boolean): boolean
		-- Always release pause unconditionally even when restore_physics == false (FROZEN -> SLOWMO/TELEPORTING).
		local was_active = self.active or self.suspended_for_pause_menu
		release_pause_strict()
		if restore_physics then
			anchor:restore_clock()
			anchor:restore_mover_physics()
		end
		if was_active then
			emit_log(string.format(
				"pause exit restore=%d gaps=%d reassert=%d z=%d",
				if restore_physics then 1 else 0,
				self.pause_menu_gaps,
				self.reassert_count,
				if self.verified_zero_tick then 1 else 0
			))
		end
		self.active = false
		self.suspended_for_pause_menu = false
		reset_streaks()
		last_tid = -1
		anchor:reset()
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		release_pause_strict()
		pcall(anchor.unfreeze_targets, anchor)
		if panic_recover == true then
			pcall(anchor.panic_eject_if_stuck, anchor)
		end
		self.active = false
		self.suspended_for_pause_menu = false
		reset_counters()
		anchor:reset()
	end

	return self
end

return M
