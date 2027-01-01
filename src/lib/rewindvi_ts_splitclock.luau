--!nonstrict
-- rewindvi_ts_splitclock.luau
-- Thin Luau client for Zero-Pause Split-Clock (RewindVI_INI.asi rewindvi_splitclock.c).
-- Emits rewindvi:splitclock_cmd and consumes rewindvi:splitclock_stats.
-- Zero SET_GAME_PAUSED, zero SET_THIS_SCRIPT_CAN_BE_PAUSED, zero FREEZE_ENTITY_POSITION,
-- zero per-tick heap allocations (pre-allocated cmd payload). UTF-8 without BOM.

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

M.DEFAULT_MASK = 0x0F
M.MASK_MIN = 1
M.MASK_MAX = 31

local LOG_TAG = "[RewindVI][TS] "
local MAX_LOG_LEN = 210
local LOG_HB_INTERVAL_S = 1.0
local ZERO_TICK_CONFIRM = 3
local INEFFECTIVE_TICKS = 6
local INEFFECTIVE_ELAPSED_S = 0.35
local MAX_STEP_S = 0.250
local DEFAULT_MASK = M.DEFAULT_MASK
local DEFAULT_FREEZE_VK = 0x5A
local DEFAULT_PANIC_VK = 0x2E

local FALLBACK_H = {
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	IS_SCREEN_FADED_OUT = "0x20D007B80AB8D37F", -- "->b"
}

local function clamp_mask(v: any, is_finite: (any) -> boolean): number
	if type(v) == "number" and is_finite(v) then
		local n = math.floor(v)
		if n >= M.MASK_MIN and n <= M.MASK_MAX then
			return n
		elseif n < M.MASK_MIN then
			return M.MASK_MIN
		else
			return M.MASK_MAX
		end
	end
	return DEFAULT_MASK
end

local function resolve_cmd_vk(raw: any, default_vk: number, is_finite: (any) -> boolean): number
	if raw == nil then
		return default_vk
	end
	if type(raw) == "number" and is_finite(raw) then
		local n = math.floor(raw)
		if n >= 0 and n <= 254 then
			return n
		end
	end
	return 0
end

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	if anchor_mod == nil then
		error("rewindvi_ts_splitclock: missing anchor_mod (rewindvi_ts_anchor)")
	end
	local is_finite = anchor_mod.is_finite
	local u32_diff = anchor_mod.u32_diff
	local wall_now_s = anchor_mod.wall_now_s
	local default_log = anchor_mod.default_log
	local resolve_hash = anchor_mod.resolve_hash
	local safe_native = anchor_mod.safe_native

	local natives = deps.natives
	local anchor = deps.anchor
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local emit_cmd_cb = deps.emit_cmd
	local on_splitclock_cmd = deps.on_splitclock_cmd

	local h_game_timer = resolve_hash(natives, "GET_GAME_TIMER", FALLBACK_H.GET_GAME_TIMER)
	local h_frame_count = resolve_hash(natives, "GET_FRAME_COUNT", FALLBACK_H.GET_FRAME_COUNT)
	local h_screen_faded_out = resolve_hash(natives, "IS_SCREEN_FADED_OUT", FALLBACK_H.IS_SCREEN_FADED_OUT)

	-- Standalone fallback pre-allocated payload & seq (used when deps.emit_cmd is omitted).
	local local_seq = 0
	local local_cmd_payload = {
		active = false,
		seq = 0,
		mask = DEFAULT_MASK,
		freeze_fc = false,
		probe = false,
		freeze_vk = DEFAULT_FREEZE_VK,
		panic_vk = DEFAULT_PANIC_VK,
		query = false,
	}

	local self = {}
	self.active = false
	self.game_timer_delta = 0
	self.frame_count_delta = 0
	self.verified_zero_tick = false
	self.reassert_count = 0

	-- Latest bridge stats (all pre-allocated scalars).
	self.has_stats = false
	self.ready = false
	self.installed = false
	self.bridge_active = false
	self.splitclock_ver = 0
	self.last_err = ""
	self.stats_mask = DEFAULT_MASK
	self.stats_freeze_fc = false
	self.gt = 0
	self.dgt = 0
	self.fc = 0
	self.dfc = 0
	self.eff_ts = 1.0
	self.cam_dt = 0.0
	self.sys_dt = 0.0
	self.paused_e0 = false
	self.paused_e1 = false
	self.sys_pause = 0
	self.frozen_calls = 0
	self.user_thaw_gen = 0
	self.user_thaw_kind = 0
	self.pending_user_thaw = false
	self.pending_user_thaw_kind = 0

	local has_logged_status = false
	local has_last_gt = false
	local last_gt = 0
	local has_last_fc = false
	local last_fc = 0
	local zero_streak = 0
	local nonzero_streak = 0
	local nonzero_elapsed_s = 0.0
	local stats_eval_pending = false
	local stats_pending_dgt = 0
	local stats_pending_dfc = 0
	local last_sent_mask = DEFAULT_MASK
	local last_sent_freeze_fc = false
	local last_sent_freeze_vk = DEFAULT_FREEZE_VK
	local last_sent_panic_vk = DEFAULT_PANIC_VK
	local last_user_thaw_gen: number? = nil
	local last_wall_s = 0.0
	local last_hb_s = 0.0

	local function emit_log(msg: string)
		local line = LOG_TAG .. msg
		if #line > MAX_LOG_LEN then
			line = string.sub(line, 1, MAX_LOG_LEN)
		end
		pcall(log_fn, line)
	end

	local function read_mask(): number
		return clamp_mask(cfg.ts_mask, is_finite)
	end

	local function read_freeze_fc(): boolean
		return cfg.ts_freeze_fc == true
	end

	local function read_freeze_vk(): number
		return resolve_cmd_vk(cfg.key_freeze, DEFAULT_FREEZE_VK, is_finite)
	end

	local function read_panic_vk(): number
		return resolve_cmd_vk(cfg.key_panic, DEFAULT_PANIC_VK, is_finite)
	end

	local function send_cmd(active: boolean, mask: number, freeze_fc: boolean, probe_flag: boolean, query_flag: boolean)
		local fvk = read_freeze_vk()
		local pvk = read_panic_vk()
		last_sent_mask = mask
		last_sent_freeze_fc = freeze_fc
		last_sent_freeze_vk = fvk
		last_sent_panic_vk = pvk
		if type(emit_cmd_cb) == "function" then
			pcall(emit_cmd_cb, active, mask, freeze_fc, probe_flag, query_flag)
			return
		end
		local_seq = (local_seq % 0x7FFFFFFF) + 1
		local_cmd_payload.active = active
		local_cmd_payload.seq = local_seq
		local_cmd_payload.mask = mask
		local_cmd_payload.freeze_fc = freeze_fc
		local_cmd_payload.probe = probe_flag
		local_cmd_payload.freeze_vk = fvk
		local_cmd_payload.panic_vk = pvk
		local_cmd_payload.query = query_flag
		if type(on_splitclock_cmd) == "function" then
			pcall(on_splitclock_cmd, local_cmd_payload)
		end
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

	local function read_screen_faded_out(): number
		if natives ~= nil and type(natives.is_screen_faded_out) == "function" then
			local ok, faded = natives.is_screen_faded_out()
			if ok then
				return if faded then 1 else 0
			end
			return -1
		end
		local ok, faded = safe_native(natives, h_screen_faded_out, "->b")
		if ok and type(faded) == "boolean" then
			return if faded then 1 else 0
		end
		return -1
	end

	local function reset_streaks()
		has_last_gt = false
		last_gt = 0
		has_last_fc = false
		last_fc = 0
		zero_streak = 0
		nonzero_streak = 0
		nonzero_elapsed_s = 0.0
		stats_eval_pending = false
		stats_pending_dgt = 0
		stats_pending_dfc = 0
	end

	local function reset_session()
		self.game_timer_delta = 0
		self.frame_count_delta = 0
		self.verified_zero_tick = false
		self.reassert_count = 0
		self.pending_user_thaw = false
		self.pending_user_thaw_kind = 0
		reset_streaks()
	end

	function self:on_stats(stats: any)
		if type(stats) ~= "table" then
			return
		end
		local prev_ready = self.ready
		local prev_inst = self.installed
		local prev_err = self.last_err

		self.has_stats = true
		if type(stats.ready) == "boolean" then self.ready = stats.ready end
		if type(stats.installed) == "boolean" then self.installed = stats.installed end
		if type(stats.active) == "boolean" then self.bridge_active = stats.active end
		if type(stats.splitclock_ver) == "number" and is_finite(stats.splitclock_ver) then
			self.splitclock_ver = math.floor(stats.splitclock_ver)
		end
		if type(stats.err) == "string" then
			self.last_err = stats.err
		end
		if type(stats.mask) == "number" and is_finite(stats.mask) then
			self.stats_mask = clamp_mask(stats.mask, is_finite)
		end
		if type(stats.freeze_fc) == "boolean" then self.stats_freeze_fc = stats.freeze_fc end
		if type(stats.gt) == "number" and is_finite(stats.gt) then self.gt = stats.gt end
		if type(stats.dgt) == "number" and is_finite(stats.dgt) then self.dgt = stats.dgt end
		if type(stats.fc) == "number" and is_finite(stats.fc) then self.fc = stats.fc end
		if type(stats.dfc) == "number" and is_finite(stats.dfc) then self.dfc = stats.dfc end
		if type(stats.eff_ts) == "number" and is_finite(stats.eff_ts) then self.eff_ts = stats.eff_ts end
		if type(stats.cam_dt) == "number" and is_finite(stats.cam_dt) then self.cam_dt = stats.cam_dt end
		if type(stats.sys_dt) == "number" and is_finite(stats.sys_dt) then self.sys_dt = stats.sys_dt end
		if type(stats.e0) == "boolean" then self.paused_e0 = stats.e0 end
		if type(stats.e1) == "boolean" then self.paused_e1 = stats.e1 end
		if type(stats.sys_pause) == "number" and is_finite(stats.sys_pause) then
			self.sys_pause = math.floor(stats.sys_pause)
		end
		if type(stats.frozen_calls) == "number" and is_finite(stats.frozen_calls) then
			self.frozen_calls = math.floor(stats.frozen_calls)
		end
		if type(stats.user_thaw_gen) == "number" and is_finite(stats.user_thaw_gen) then
			local gen = math.floor(stats.user_thaw_gen)
			local kind = if type(stats.user_thaw_kind) == "number" and is_finite(stats.user_thaw_kind)
				then math.floor(stats.user_thaw_kind)
				else 0
			self.user_thaw_gen = gen
			self.user_thaw_kind = kind
			if last_user_thaw_gen == nil then
				-- Initialize on first stats packet so hot-reload never falsely triggers.
				last_user_thaw_gen = gen
			elseif gen ~= last_user_thaw_gen then
				last_user_thaw_gen = gen
				if self.active and stats.active == false and (kind == 1 or kind == 2) then
					self.pending_user_thaw = true
					self.pending_user_thaw_kind = kind
				end
			end
		end

		if (not has_logged_status)
			or self.ready ~= prev_ready
			or self.installed ~= prev_inst
			or self.last_err ~= prev_err
		then
			has_logged_status = true
			emit_log(string.format(
				"sc status ready=%d inst=%d ver=%d err=%s",
				if self.ready then 1 else 0,
				if self.installed then 1 else 0,
				self.splitclock_ver,
				if self.last_err ~= "" then self.last_err else "ok"
			))
		end

		if self.active and stats.active == true and type(stats.dgt) == "number" and is_finite(stats.dgt) then
			stats_eval_pending = true
			stats_pending_dgt = stats.dgt
			stats_pending_dfc = if type(stats.dfc) == "number" and is_finite(stats.dfc) then stats.dfc else 0
		end
	end

	function self:consume_user_thaw(): number?
		if not self.pending_user_thaw then
			return nil
		end
		local kind = self.pending_user_thaw_kind
		self.pending_user_thaw = false
		self.pending_user_thaw_kind = 0
		return kind
	end

	function self:request_status()
		send_cmd(self.active, read_mask(), read_freeze_fc(), false, true)
	end

	function self:sync_exit_keys()
		send_cmd(self.active, read_mask(), read_freeze_fc(), false, false)
	end

	function self:is_ready(): boolean
		return self.ready
	end

	function self:is_installed(): boolean
		return self.installed
	end

	function self:get_mask(): number
		return read_mask()
	end

	function self:get_freeze_fc(): boolean
		return read_freeze_fc()
	end

	function self:set_mask(mask: any): boolean
		local m = clamp_mask(mask, is_finite)
		cfg.ts_mask = m
		if self.active and m ~= last_sent_mask then
			send_cmd(true, m, read_freeze_fc(), false, false)
			self.reassert_count += 1
		end
		return true
	end

	function self:set_freeze_fc(b: any): boolean
		if type(b) ~= "boolean" then
			return false
		end
		cfg.ts_freeze_fc = b
		if self.active and b ~= last_sent_freeze_fc then
			send_cmd(true, read_mask(), b, false, false)
			self.reassert_count += 1
		end
		return true
	end

	function self:enter(ped: any, mover: any, is_veh: boolean, capture_new_clock: boolean?): (boolean, string?)
		local ok_cap, why_cap = anchor:capture(ped, mover, is_veh, capture_new_clock)
		if not ok_cap then
			return false, why_cap
		end

		if self.has_stats and not self.installed then
			anchor:reset()
			emit_log("sc enter failed: not_installed err=" .. (if self.last_err ~= "" then self.last_err else "none"))
			return false, "splitclock_not_installed"
		end

		reset_session()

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

		local mask = read_mask()
		local freeze_fc = read_freeze_fc()
		local now_w = wall_now_s()
		self.active = true
		last_wall_s = now_w
		last_hb_s = now_w
		send_cmd(true, mask, freeze_fc, false, false)

		emit_log(string.format(
			"sc enter mask=0x%02X fc=%d gt=%d f0=%d r=%d i=%d",
			mask,
			if freeze_fc then 1 else 0,
			last_gt,
			last_fc,
			if self.ready then 1 else 0,
			if self.installed then 1 else 0
		))
		return true, nil
	end

	function self:tick(dt: number, _ped: any?, _veh: any?, _mover: any?, _is_veh: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end

		local now_w = wall_now_s()
		local wall_dt = if now_w >= last_wall_s then now_w - last_wall_s else 0.0
		last_wall_s = now_w

		if self.has_stats and not self.installed then
			emit_log("sc ineffective: not_installed err=" .. (if self.last_err ~= "" then self.last_err else "none"))
			return false, "splitclock_not_installed"
		end

		local mask = read_mask()
		local freeze_fc = read_freeze_fc()
		local freeze_vk = read_freeze_vk()
		local panic_vk = read_panic_vk()
		if (mask ~= last_sent_mask)
			or (freeze_fc ~= last_sent_freeze_fc)
			or (freeze_vk ~= last_sent_freeze_vk)
			or (panic_vk ~= last_sent_panic_vk)
		then
			send_cmd(true, mask, freeze_fc, false, false)
			self.reassert_count += 1
		end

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
			self.game_timer_delta = gt_delta
		elseif stats_eval_pending then
			gt_delta = stats_pending_dgt
			compared_gt = true
			self.game_timer_delta = gt_delta
		end

		local ok_fc, cur_fc = read_frame_count()
		local fc_delta = 0
		if ok_fc then
			if has_last_fc then
				fc_delta = u32_diff(cur_fc, last_fc)
			end
			has_last_fc = true
			last_fc = cur_fc
			self.frame_count_delta = fc_delta
		elseif stats_eval_pending then
			fc_delta = stats_pending_dfc
			self.frame_count_delta = fc_delta
		end
		stats_eval_pending = false

		-- Never evaluate zero-tick or ineffective while the real Pause Menu (e0/e1) is open.
		if self.paused_e0 or self.paused_e1 then
			zero_streak = 0
			nonzero_streak = 0
			nonzero_elapsed_s = 0.0
		elseif compared_gt then
			if gt_delta == 0 then
				zero_streak += 1
				nonzero_streak = 0
				nonzero_elapsed_s = 0.0
				if not self.verified_zero_tick and zero_streak >= ZERO_TICK_CONFIRM then
					self.verified_zero_tick = true
					emit_log(string.format(
						"sc verified_zero_tick dgt=0 dfc=%d eff=%.3f cam=%.4f sys=%.4f",
						fc_delta, self.eff_ts, self.cam_dt, self.sys_dt
					))
				end
			else
				zero_streak = 0
				self.verified_zero_tick = false
				nonzero_streak += 1
				local step_dt = if is_finite(dt) and dt > 0.0 then (if dt < MAX_STEP_S then dt else MAX_STEP_S) else 0.0
				local step_w = if wall_dt < MAX_STEP_S then wall_dt else MAX_STEP_S
				local step_s = if step_w > step_dt then step_w else step_dt
				nonzero_elapsed_s += step_s
				if nonzero_streak >= INEFFECTIVE_TICKS and nonzero_elapsed_s >= INEFFECTIVE_ELAPSED_S then
					emit_log(string.format(
						"sc ineffective streak=%d el=%.3fs dgt=%d eff=%.3f",
						nonzero_streak, nonzero_elapsed_s, gt_delta, self.eff_ts
					))
					return false, "splitclock_ineffective"
				end
			end
		end

		-- Passive anchor drift check: never freezes or repins entity positions.
		local data = anchor:get()
		local mover_h = data.mover
		if not data.valid or mover_h == nil or not anchor:valid_ent(mover_h) then
			return false, "anchor_lost"
		end
		if data.model_u32 == 0 and not anchor.model_refresh_tried then
			anchor.model_refresh_tried = true
			local ok_m, cur_model = natives.get_model(mover_h)
			if ok_m and is_finite(cur_model) and cur_model ~= 0 then
				data.model_u32 = cur_model
			end
		end
		if data.model_u32 ~= 0 and not anchor:model_matches_closed(mover_h, data.model_u32) then
			return false, "anchor_model_mismatch"
		end
		local ok_p, cx, cy, cz = natives.get_coords(mover_h, true)
		if ok_p and is_finite(cx) and is_finite(cy) and is_finite(cz) then
			local dx, dy, dz = cx - data.px, cy - data.py, cz - data.pz
			local drift = math.sqrt(dx * dx + dy * dy + dz * dz)
			if drift > anchor.max_drift_m then
				anchor.max_drift_m = drift
			end
		end

		if now_w < last_hb_s or (now_w - last_hb_s) >= LOG_HB_INTERVAL_S then
			last_hb_s = now_w
			emit_log(string.format(
				"hb dgt=%d dfc=%d eff=%.3f cam=%.4f sys=%.4f drift=%.4f faded=%d",
				gt_delta, fc_delta, self.eff_ts, self.cam_dt, self.sys_dt, anchor:get_max_drift_m(), read_screen_faded_out()
			))
		end

		return true, nil
	end

	function self:refreeze(): number
		return 0
	end

	function self:exit(_restore_physics: boolean): boolean
		local was_active = self.active
		local dgt_last = self.game_timer_delta
		local dfc_last = self.frame_count_delta
		local drift = anchor:get_max_drift_m()
		local vz = if self.verified_zero_tick then 1 else 0
		send_cmd(false, read_mask(), read_freeze_fc(), false, false)
		if was_active then
			emit_log(string.format("sc exit dgt=%d dfc=%d drift=%.4f z=%d", dgt_last, dfc_last, drift, vz))
		end
		self.active = false
		reset_session()
		anchor:reset()
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		send_cmd(false, read_mask(), read_freeze_fc(), false, false)
		if panic_recover == true then
			pcall(anchor.panic_eject_if_stuck, anchor)
		end
		self.active = false
		reset_session()
		anchor:reset()
	end

	return self
end

return M
