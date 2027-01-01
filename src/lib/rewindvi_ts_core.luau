--!nonstrict
-- rewindvi_ts_core.luau
-- Thin Zero-Pause Time Stop orchestrator uniting:
--   - rewindvi_ts_anchor     (shared pre-allocated anchor, car-exit guard, clock, vel restore)
--   - rewindvi_ts_splitclock (default "splitclock": RewindVI_INI.asi fwTimer::Update split-clock)
--   - rewindvi_ts_hardstop   (explicit/auto fallback "hardstop": pure-Luau SET_TIME_SCALE(0.0))
--   - rewindvi_ts_probe      (opt-in 2-phase non-pause Split-Clock diagnostic probe)
-- Zero pause natives, zero scripted cameras, zero Win32 cursor/input crutches.
-- Zero per-tick heap allocations in hot paths. UTF-8 without BOM.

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
local default_splitclock_mod = try_require("rewindvi_ts_splitclock")
local default_hardstop_mod = try_require("rewindvi_ts_hardstop")
local default_probe_mod = try_require("rewindvi_ts_probe")

local M = {}

local LOG_TAG = "[RewindVI][TS] "
local DEFAULT_MASK = 0x0F
local DEFAULT_FREEZE_VK = 0x5A
local DEFAULT_PANIC_VK = 0x2E

local function normalize_backend(name: any): string
	if name == "hardstop" then
		return "hardstop"
	end
	return "splitclock"
end

local function is_valid_backend(name: any): boolean
	return name == "splitclock" or name == "hardstop"
end

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	local splitclock_mod = deps.splitclock_mod or default_splitclock_mod
	local hardstop_mod = deps.hardstop_mod or default_hardstop_mod
	local probe_mod = deps.probe_mod or default_probe_mod
	if anchor_mod == nil then
		error("rewindvi_ts_core: missing anchor_mod (rewindvi_ts_anchor)")
	end
	if splitclock_mod == nil then
		error("rewindvi_ts_core: missing splitclock_mod (rewindvi_ts_splitclock)")
	end
	if hardstop_mod == nil then
		error("rewindvi_ts_core: missing hardstop_mod (rewindvi_ts_hardstop)")
	end
	if probe_mod == nil then
		error("rewindvi_ts_core: missing probe_mod (rewindvi_ts_probe)")
	end

	local is_finite = anchor_mod.is_finite
	local default_log = anchor_mod.default_log

	local natives = deps.natives
	local math3d = deps.math3d
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local get_slowmo_scale = deps.get_slowmo_scale
	local on_splitclock_cmd = deps.on_splitclock_cmd

	-- Single shared monotonic seq & pre-allocated command payload across splitclock + probe.
	local cmd_seq = 0
	local cmd_payload = {
		active = false,
		seq = 0,
		mask = DEFAULT_MASK,
		freeze_fc = false,
		probe = false,
		freeze_vk = DEFAULT_FREEZE_VK,
		panic_vk = DEFAULT_PANIC_VK,
		query = false,
	}

	local function resolve_cmd_vk(raw: any, default_vk: number): number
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

	local function emit_splitclock_cmd(active: boolean, mask: number, freeze_fc: boolean, probe_flag: boolean, query_flag: boolean)
		cmd_seq = (cmd_seq % 0x7FFFFFFF) + 1
		cmd_payload.active = active == true
		cmd_payload.seq = cmd_seq
		cmd_payload.mask = mask
		cmd_payload.freeze_fc = freeze_fc == true
		cmd_payload.probe = probe_flag == true
		cmd_payload.freeze_vk = resolve_cmd_vk(cfg.key_freeze, DEFAULT_FREEZE_VK)
		cmd_payload.panic_vk = resolve_cmd_vk(cfg.key_panic, DEFAULT_PANIC_VK)
		cmd_payload.query = query_flag == true
		if type(on_splitclock_cmd) == "function" then
			pcall(on_splitclock_cmd, cmd_payload)
		end
	end

	local anchor = anchor_mod.new({
		natives = natives,
		math3d = math3d,
		log = log_fn,
		get_slowmo_scale = get_slowmo_scale,
	})
	local splitclock_be = splitclock_mod.new({
		natives = natives,
		anchor = anchor,
		anchor_mod = anchor_mod,
		cfg = cfg,
		log = log_fn,
		emit_cmd = emit_splitclock_cmd,
	})
	local hardstop_be = hardstop_mod.new({
		natives = natives,
		anchor = anchor,
		anchor_mod = anchor_mod,
		log = log_fn,
	})
	local probe = probe_mod.new({
		natives = natives,
		anchor_mod = anchor_mod,
		cfg = cfg,
		log = log_fn,
		emit_cmd = emit_splitclock_cmd,
	})

	local self = {}
	self.active = false
	self.backend = normalize_backend(cfg.ts_backend)
	self.active_backend = self.backend
	self.elapsed_s = 0.0
	self.s_stop_used = 0.0
	self.fallback_active = false
	self.fallback_reason = ""

	-- Pre-allocated transition snapshot reused across auto-fallback & live backend switches.
	local saved_anchor = {
		valid = false,
		mover = nil,
		is_veh = false,
		model_u32 = 0,
		exit_trans_ped = nil,
		exit_trans_ped_model = 0,
		px = 0.0, py = 0.0, pz = 0.0,
		qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0,
		heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0,
		wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0,
		clock_day = 1, clock_mon = 0, clock_yr = 2026,
	}
	local saved_last_ped: any = nil
	local saved_last_veh: any = nil

	-- Pre-allocated telemetry table returned by get_telemetry().
	local telemetry = {
		active = false,
		backend = self.backend,
		active_backend = self.active_backend,
		max_drift_m = 0.0,
		elapsed_s = 0.0,
		repin_count = 0,
		s_stop_used = 0.0,
		world_frozen_count = 0,
		speed_ms = 0.0,
		game_timer_delta = 0,
		frame_count_delta = 0,
		verified_zero_tick = false,
		reassert_count = 0,
		fallback_active = false,
		fallback_reason = "",
		splitclock_ready = false,
		eff_ts = 1.0,
		cam_dt = 0.0,
		sys_dt = 0.0,
		paused_e0 = false,
		paused_e1 = false,
		frozen_calls = 0,
	}

	local function get_impl(name: string): any
		if name == "hardstop" then
			return hardstop_be
		end
		return splitclock_be
	end

	local function snapshot_transition_state()
		local d = anchor:get()
		saved_anchor.valid = d.valid == true
		saved_anchor.mover = d.mover
		saved_anchor.is_veh = d.is_veh == true
		saved_anchor.model_u32 = d.model_u32 or 0
		saved_anchor.exit_trans_ped = d.exit_trans_ped
		saved_anchor.exit_trans_ped_model = d.exit_trans_ped_model or 0
		saved_anchor.px, saved_anchor.py, saved_anchor.pz = d.px, d.py, d.pz
		saved_anchor.qx, saved_anchor.qy, saved_anchor.qz, saved_anchor.qw = d.qx, d.qy, d.qz, d.qw
		saved_anchor.heading = d.heading
		saved_anchor.vx, saved_anchor.vy, saved_anchor.vz = d.vx, d.vy, d.vz
		saved_anchor.wx, saved_anchor.wy, saved_anchor.wz = d.wx, d.wy, d.wz
		saved_anchor.clock_valid = d.clock_valid == true
		saved_anchor.clock_h, saved_anchor.clock_m, saved_anchor.clock_s = d.clock_h, d.clock_m, d.clock_s
		saved_anchor.clock_day, saved_anchor.clock_mon, saved_anchor.clock_yr = d.clock_day, d.clock_mon, d.clock_yr
		saved_last_ped = anchor:get_last_player_ped()
		saved_last_veh = anchor:get_last_player_veh()
	end

	local function restore_transition_state(freeze_on_apply: boolean)
		local d = anchor:get()
		if saved_anchor.valid
			and saved_anchor.mover ~= nil
			and anchor:valid_ent(saved_anchor.mover)
			and anchor:model_matches_closed(saved_anchor.mover, saved_anchor.model_u32)
		then
			anchor:update(saved_anchor, true, freeze_on_apply)
			d.exit_trans_ped = saved_anchor.exit_trans_ped
			d.exit_trans_ped_model = saved_anchor.exit_trans_ped_model
		else
			-- Always preserve original clock snapshot even if mover disappeared or changed model.
			d.clock_valid = saved_anchor.clock_valid
			d.clock_h, d.clock_m, d.clock_s = saved_anchor.clock_h, saved_anchor.clock_m, saved_anchor.clock_s
			d.clock_day, d.clock_mon, d.clock_yr = saved_anchor.clock_day, saved_anchor.clock_mon, saved_anchor.clock_yr
		end
		if saved_last_ped ~= nil or saved_last_veh ~= nil then
			local in_trans = (saved_anchor.exit_trans_ped ~= nil and saved_anchor.is_veh and saved_anchor.mover ~= nil)
			local grace_veh = if in_trans then saved_anchor.mover else nil
			anchor:update_exit_grace(0.0, saved_last_ped, saved_last_veh, in_trans, grace_veh)
		end
	end

	local function resolve_live_target(ped: any?, mover: any?, is_veh: any?): (any, any, boolean)
		local d = anchor:get()
		local live_ped = if ped ~= nil and anchor:valid_ent(ped) then ped
			elseif anchor:valid_ent(d.exit_trans_ped) then d.exit_trans_ped
			elseif anchor:valid_ent(anchor:get_last_player_ped()) then anchor:get_last_player_ped()
			else natives.player_ped()
		local live_mover = if mover ~= nil and anchor:valid_ent(mover) then mover
			elseif anchor:valid_ent(d.mover) then d.mover
			else live_ped
		local live_is_veh = if mover ~= nil and anchor:valid_ent(mover) then (is_veh == true)
			elseif live_mover == d.mover then d.is_veh
			else false
		return live_ped, live_mover, live_is_veh
	end

	local function auto_fallback_enabled(): boolean
		return cfg.ts_auto_fallback ~= false
	end

	function self:on_splitclock_stats(stats: any)
		if type(stats) ~= "table" then
			return
		end
		pcall(splitclock_be.on_stats, splitclock_be, stats)
		pcall(probe.on_stats, probe, stats)
	end

	function self:request_splitclock_status()
		pcall(splitclock_be.request_status, splitclock_be)
	end

	function self:sync_splitclock_keys()
		if probe:is_running() then
			return
		end
		if type(splitclock_be.sync_exit_keys) == "function" then
			pcall(splitclock_be.sync_exit_keys, splitclock_be)
		end
	end

	function self:is_splitclock_ready(): boolean
		return splitclock_be:is_ready()
	end

	function self:is_splitclock_installed(): boolean
		return splitclock_be:is_installed()
	end

	function self:consume_user_thaw(): number?
		if type(splitclock_be.consume_user_thaw) ~= "function" then
			return nil
		end
		local kind = splitclock_be:consume_user_thaw()
		if self.active and self.active_backend == "splitclock" then
			return kind
		end
		return nil
	end

	function self:enter(ped: any, mover: any, is_veh: boolean): (boolean, string?)
		if probe:is_running() then
			probe:abort()
		end

		local target_backend = normalize_backend(cfg.ts_backend)
		self.backend = target_backend
		self.elapsed_s = 0.0
		self.s_stop_used = 0.0
		self.fallback_active = false
		self.fallback_reason = ""

		local ok, why = get_impl(target_backend):enter(ped, mover, is_veh == true, true)
		if ok then
			self.active_backend = target_backend
			self.active = true
			return true, nil
		end

		if target_backend == "splitclock" and auto_fallback_enabled() then
			pcall(splitclock_be.force_cleanup, splitclock_be, false)
			local reason = why or "splitclock_enter_failed"
			log_fn(LOG_TAG .. "splitclock enter failed (" .. reason .. ") -> falling back to hardstop")
			local ok_hs, why_hs = hardstop_be:enter(ped, mover, is_veh == true, true)
			if ok_hs then
				self.active_backend = "hardstop"
				self.fallback_active = true
				self.fallback_reason = reason
				self.active = true
				return true, nil
			end
			pcall(hardstop_be.force_cleanup, hardstop_be, false)
			self.active = false
			self.active_backend = target_backend
			return false, why_hs or reason
		end

		self.active = false
		self.active_backend = target_backend
		return false, why
	end

	function self:tick(dt: number, ped: any?, veh: any?, mover: any?, is_veh: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end

		local safe_dt = if is_finite(dt) and dt > 0.0 then dt else 0.0
		self.elapsed_s += safe_dt

		local impl = get_impl(self.active_backend)
		local ok, why = impl:tick(safe_dt, ped, veh, mover, is_veh)
		if not ok then
			if self.active_backend == "splitclock"
				and (why == "splitclock_ineffective" or why == "splitclock_not_installed")
				and auto_fallback_enabled()
			then
				local live_ped, live_mover, live_is_veh = resolve_live_target(ped, mover, is_veh)
				local fb_reason = why or "splitclock_ineffective"
				snapshot_transition_state()
				pcall(splitclock_be.exit, splitclock_be, false)

				log_fn(LOG_TAG .. "splitclock fallback (" .. fb_reason .. ") -> hardstop")
				local ok_hs, why_hs = hardstop_be:enter(live_ped, live_mover, live_is_veh, false)
				if ok_hs then
					restore_transition_state(true)
					self.active_backend = "hardstop"
					self.fallback_active = true
					self.fallback_reason = fb_reason
					return true, nil
				end
				pcall(hardstop_be.force_cleanup, hardstop_be, false)
				self.active = false
				self.fallback_active = false
				self.fallback_reason = ""
				self.active_backend = self.backend
				return false, why_hs or "hardstop_fallback_failed"
			end
			return false, why
		end

		return true, nil
	end

	function self:exit(restore_physics: boolean): boolean
		local impl = get_impl(self.active_backend)
		pcall(impl.exit, impl, restore_physics == true)
		self.active = false
		self.fallback_active = false
		self.fallback_reason = ""
		self.s_stop_used = 0.0
		self.backend = normalize_backend(cfg.ts_backend)
		self.active_backend = self.backend
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		local d = anchor:get()
		local panic_ped = d.exit_trans_ped or anchor:get_last_player_ped()
		local panic_veh = anchor:get_last_player_veh()
		pcall(probe.abort, probe)
		pcall(splitclock_be.force_cleanup, splitclock_be, false)
		pcall(hardstop_be.force_cleanup, hardstop_be, false)
		if panic_recover == true then
			pcall(anchor.panic_eject_if_stuck, anchor, panic_ped, panic_veh)
		end
		self.active = false
		self.fallback_active = false
		self.fallback_reason = ""
		self.s_stop_used = 0.0
		self.backend = normalize_backend(cfg.ts_backend)
		self.active_backend = self.backend
	end

	function self:is_active(): boolean
		return self.active
	end

	function self:get_anchor(): any
		return anchor:get()
	end

	function self:update_anchor(state: any)
		local freeze_on_apply = self.active and (self.active_backend == "hardstop")
		anchor:update(state, self.active, freeze_on_apply)
		if self.active then
			get_impl(self.active_backend):refreeze()
		end
	end

	function self:refreeze_world(): number
		if not self.active then
			return 0
		end
		return get_impl(self.active_backend):refreeze()
	end

	function self:get_backend(): string
		return self.backend
	end

	function self:get_active_backend(): string
		return self.active_backend
	end

	function self:set_backend(name: any): boolean
		if not is_valid_backend(name) then
			return false
		end
		cfg.ts_backend = name
		self.backend = name

		if not self.active then
			self.active_backend = name
			self.fallback_active = false
			self.fallback_reason = ""
			return true
		end

		if name == self.active_backend then
			self.fallback_active = false
			self.fallback_reason = ""
			return true
		end

		-- Live switch while FROZEN without dropping anchor/clock/grace or leaving old backend active.
		local old_name = self.active_backend
		local old_impl = get_impl(old_name)
		local new_impl = get_impl(name)
		local live_ped, live_mover, live_is_veh = resolve_live_target(nil, nil, nil)
		snapshot_transition_state()

		pcall(old_impl.exit, old_impl, false)
		local ok_new, why_new = new_impl:enter(live_ped, live_mover, live_is_veh, false)
		if ok_new then
			restore_transition_state(name == "hardstop")
			self.active_backend = name
			self.fallback_active = false
			self.fallback_reason = ""
			log_fn(LOG_TAG .. "switched backend live: " .. old_name .. " -> " .. name)
			return true
		end

		-- Failed switch: restore previous backend cleanly.
		log_fn(LOG_TAG .. "live switch failed (" .. old_name .. " -> " .. name .. ": " .. tostring(why_new) .. "), restoring " .. old_name)
		local ok_old = old_impl:enter(live_ped, live_mover, live_is_veh, false)
		if ok_old then
			restore_transition_state(old_name == "hardstop")
			self.active_backend = old_name
		else
			pcall(old_impl.force_cleanup, old_impl, false)
			pcall(new_impl.force_cleanup, new_impl, false)
			self.active = false
			self.active_backend = name
		end
		return false
	end

	function self:get_telemetry(): any
		local impl = get_impl(self.active_backend)
		telemetry.active = self.active
		telemetry.backend = self.backend
		telemetry.active_backend = self.active_backend
		telemetry.max_drift_m = anchor:get_max_drift_m()
		telemetry.elapsed_s = self.elapsed_s
		telemetry.repin_count = anchor:get_repin_count()
		telemetry.s_stop_used = self.s_stop_used
		telemetry.world_frozen_count = 0
		telemetry.speed_ms = anchor:get_speed_ms()
		telemetry.game_timer_delta = impl.game_timer_delta or 0
		telemetry.frame_count_delta = impl.frame_count_delta or 0
		telemetry.verified_zero_tick = impl.verified_zero_tick == true
		telemetry.reassert_count = impl.reassert_count or 0
		telemetry.fallback_active = self.fallback_active
		telemetry.fallback_reason = self.fallback_reason
		telemetry.splitclock_ready = splitclock_be:is_ready()
		telemetry.eff_ts = splitclock_be.eff_ts
		telemetry.cam_dt = splitclock_be.cam_dt
		telemetry.sys_dt = splitclock_be.sys_dt
		telemetry.paused_e0 = splitclock_be.paused_e0
		telemetry.paused_e1 = splitclock_be.paused_e1
		telemetry.frozen_calls = splitclock_be.frozen_calls
		return telemetry
	end

	function self:start_probe(): (boolean, string?)
		if self.active then
			return false, "timestop_active"
		end
		return probe:start()
	end

	function self:tick_probe(dt: number?): boolean
		return probe:tick(dt)
	end

	function self:is_probe_running(): boolean
		return probe:is_running()
	end

	function self:abort_probe()
		probe:abort()
	end

	return self
end

return M
