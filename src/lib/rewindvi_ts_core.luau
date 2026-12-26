--!nonstrict
-- rewindvi_ts_core.luau
-- Thin Time Stop orchestrator uniting:
--   - rewindvi_ts_anchor   (shared pre-allocated anchor, car-exit guard, clock, drift repin)
--   - rewindvi_ts_pause    (Rank-1 "game_pause": SET_THIS_SCRIPT_CAN_BE_PAUSED(false) + SET_GAME_PAUSED(true))
--   - rewindvi_ts_hardstop (fallback "hardstop": SET_TIME_SCALE(0.0) + clock/weather/freeze/cam shake)
--   - rewindvi_ts_cam      (wall-clock scripted orbit/free camera shared by both backends)
--   - rewindvi_ts_probe    (opt-in timed in-game diagnostic probe; never auto-runs)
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
local default_pause_mod = try_require("rewindvi_ts_pause")
local default_hardstop_mod = try_require("rewindvi_ts_hardstop")
local default_cam_mod = try_require("rewindvi_ts_cam")
local default_probe_mod = try_require("rewindvi_ts_probe")

local M = {}

local LOG_TAG = "[RewindVI][TS] "
local CTRL_HEARTBEAT_S = 0.15
local PAUSE_GAP_S = 0.250
local PASSTHROUGH_MAX_WAIT_S = 1.5
local DEFAULT_FREEZE_VK = 0x5A
local DEFAULT_PANIC_VK = 0x2E
local DEFAULT_MENU_VK = 0xDC

local function normalize_backend(name: any): string
	if name == "hardstop" then
		return "hardstop"
	end
	return "game_pause"
end

local function is_valid_backend(name: any): boolean
	return name == "game_pause" or name == "hardstop"
end

local function clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	local pause_mod = deps.pause_mod or default_pause_mod
	local hardstop_mod = deps.hardstop_mod or default_hardstop_mod
	local cam_mod = deps.cam_mod or default_cam_mod
	local probe_mod = deps.probe_mod or default_probe_mod
	if anchor_mod == nil then
		error("rewindvi_ts_core: missing anchor_mod (rewindvi_ts_anchor)")
	end
	if pause_mod == nil then
		error("rewindvi_ts_core: missing pause_mod (rewindvi_ts_pause)")
	end
	if hardstop_mod == nil then
		error("rewindvi_ts_core: missing hardstop_mod (rewindvi_ts_hardstop)")
	end
	if cam_mod == nil then
		error("rewindvi_ts_core: missing cam_mod (rewindvi_ts_cam)")
	end
	if probe_mod == nil then
		error("rewindvi_ts_core: missing probe_mod (rewindvi_ts_probe)")
	end

	local is_finite = anchor_mod.is_finite
	local wall_now_s = anchor_mod.wall_now_s
	local default_log = anchor_mod.default_log

	local natives = deps.natives
	local math3d = deps.math3d
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local get_slowmo_scale = deps.get_slowmo_scale
	local on_ts_control = deps.on_ts_control
	local on_hw_action = deps.on_hw_action
	local get_ui_open = deps.get_ui_open
	local get_vks = deps.get_vks

	local anchor = anchor_mod.new({
		natives = natives,
		math3d = math3d,
		log = log_fn,
		get_slowmo_scale = get_slowmo_scale,
	})
	local pause_be = pause_mod.new({
		natives = natives,
		anchor = anchor,
		anchor_mod = anchor_mod,
		log = log_fn,
	})
	local hardstop_be = hardstop_mod.new({
		natives = natives,
		anchor = anchor,
		anchor_mod = anchor_mod,
		log = log_fn,
	})
	local cam_ctl = cam_mod.new({
		natives = natives,
		anchor_mod = anchor_mod,
		log = log_fn,
	})
	local probe = probe_mod.new({
		natives = natives,
		anchor_mod = anchor_mod,
		log = log_fn,
	})

	local self = {}
	self.active = false
	self.backend = normalize_backend(cfg.ts_backend)
	self.active_backend = self.backend
	self.elapsed_s = 0.0
	self.s_stop_used = 0.0
	self.fallback_active = false
	self.fallback_reason = ""
	local prior_pause_menu_gaps = 0
	local awaiting_pause_menu = false
	local passthrough_start_s = 0.0
	local last_wall_s = 0.0
	local last_ctrl_emit_s = -10.0
	local last_ctrl_active = false
	local last_ctrl_hide = false
	local last_ctrl_cap = false
	local last_ctrl_esc = false
	local last_menu_open = false

	-- Pre-allocated hardware input accumulator & held keys (zero per-tick allocs).
	local hw_dx = 0.0
	local hw_dy = 0.0
	local hw_wheel = 0.0
	local hw_w, hw_a, hw_s, hw_d, hw_q, hw_e, hw_shift = false, false, false, false, false, false, false
	local hw_focus = true

	-- Pre-allocated bridge control payload (reused on every emit).
	local ts_ctrl_payload = {
		active = false,
		hide_cursor = false,
		capture_mouse = false,
		freeze_vk = if is_finite(deps.freeze_vk) then math.floor(deps.freeze_vk) else DEFAULT_FREEZE_VK,
		panic_vk = if is_finite(deps.panic_vk) then math.floor(deps.panic_vk) else DEFAULT_PANIC_VK,
		menu_vk = if is_finite(deps.menu_vk) then math.floor(deps.menu_vk) else DEFAULT_MENU_VK,
		esc_passthrough = false,
	}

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
		pause_menu_gaps = 0,
		reassert_count = 0,
		fallback_active = false,
		fallback_reason = "",
		cam_active = false,
		cam_rendering = false,
		pause_menu_passthrough = false,
	}

	local function get_impl(name: string): any
		if name == "hardstop" then
			return hardstop_be
		end
		return pause_be
	end

	local function clear_hw_deltas()
		hw_dx = 0.0
		hw_dy = 0.0
		hw_wheel = 0.0
	end

	local function clear_hw_all()
		clear_hw_deltas()
		hw_w, hw_a, hw_s, hw_d, hw_q, hw_e, hw_shift = false, false, false, false, false, false, false
		hw_focus = true
	end

	local function resolve_ui_open(menu_open_arg: any): boolean
		if type(menu_open_arg) == "boolean" then
			return menu_open_arg
		end
		if type(get_ui_open) == "function" then
			local ok, r = pcall(get_ui_open)
			if ok and type(r) == "boolean" then
				return r
			end
		end
		return false
	end

	local function refresh_vks()
		if type(get_vks) == "function" then
			local ok, r1: any, r2: any, r3: any = pcall(get_vks)
			if ok then
				if type(r1) == "table" then
					local tf: any = r1.freeze_vk
					local tp: any = r1.panic_vk
					local tm: any = r1.menu_vk
					if type(tf) == "number" and is_finite(tf) and tf >= 0 and tf <= 255 then ts_ctrl_payload.freeze_vk = math.floor(tf) end
					if type(tp) == "number" and is_finite(tp) and tp >= 0 and tp <= 255 then ts_ctrl_payload.panic_vk = math.floor(tp) end
					if type(tm) == "number" and is_finite(tm) and tm >= 0 and tm <= 255 then ts_ctrl_payload.menu_vk = math.floor(tm) end
				else
					if type(r1) == "number" and is_finite(r1) and r1 >= 0 and r1 <= 255 then ts_ctrl_payload.freeze_vk = math.floor(r1) end
					if type(r2) == "number" and is_finite(r2) and r2 >= 0 and r2 <= 255 then ts_ctrl_payload.panic_vk = math.floor(r2) end
					if type(r3) == "number" and is_finite(r3) and r3 >= 0 and r3 <= 255 then ts_ctrl_payload.menu_vk = math.floor(r3) end
				end
			end
		end
	end

	local function emit_ts_control(active: boolean, hide_cursor: boolean, capture_mouse: boolean, esc_pt: boolean, force: boolean)
		local now_w = wall_now_s()
		local changed = (active ~= last_ctrl_active)
			or (hide_cursor ~= last_ctrl_hide)
			or (capture_mouse ~= last_ctrl_cap)
			or (esc_pt ~= last_ctrl_esc)
		if not force and not changed then
			if not active then
				return
			end
			if (now_w - last_ctrl_emit_s) < CTRL_HEARTBEAT_S then
				return
			end
		end
		refresh_vks()
		ts_ctrl_payload.active = active
		ts_ctrl_payload.hide_cursor = hide_cursor
		ts_ctrl_payload.capture_mouse = capture_mouse
		ts_ctrl_payload.esc_passthrough = esc_pt
		last_ctrl_active = active
		last_ctrl_hide = hide_cursor
		last_ctrl_cap = capture_mouse
		last_ctrl_esc = esc_pt
		last_ctrl_emit_s = now_w
		if type(on_ts_control) == "function" then
			pcall(on_ts_control, ts_ctrl_payload)
		end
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

	local function enter_cam_from_anchor()
		local d = anchor:get()
		if d.valid then
			pcall(cam_ctl.enter, cam_ctl, d.px, d.py, d.pz)
		end
	end

	function self:on_hw_input(payload: any)
		if type(payload) ~= "table" then
			return
		end
		if payload.focus == false then
			hw_focus = false
			clear_hw_deltas()
			hw_w, hw_a, hw_s, hw_d, hw_q, hw_e, hw_shift = false, false, false, false, false, false, false
		elseif payload.focus == true then
			hw_focus = true
		end

		if hw_focus then
			if not last_menu_open then
				if is_finite(payload.dx) then
					hw_dx = clamp(hw_dx + payload.dx, -4000.0, 4000.0)
				end
				if is_finite(payload.dy) then
					hw_dy = clamp(hw_dy + payload.dy, -4000.0, 4000.0)
				end
				if is_finite(payload.wheel) then
					hw_wheel = clamp(hw_wheel + payload.wheel, -50.0, 50.0)
				end
			end
			if type(payload.w) == "boolean" then hw_w = payload.w end
			if type(payload.a) == "boolean" then hw_a = payload.a end
			if type(payload.s) == "boolean" then hw_s = payload.s end
			if type(payload.d) == "boolean" then hw_d = payload.d end
			if type(payload.q) == "boolean" then hw_q = payload.q end
			if type(payload.e) == "boolean" then hw_e = payload.e end
			if type(payload.shift) == "boolean" then hw_shift = payload.shift end
		end

		if type(on_hw_action) == "function" then
			if payload.panic_edge == true then pcall(on_hw_action, "panic") end
			if payload.menu_edge == true then pcall(on_hw_action, "menu") end
			if payload.freeze_edge == true then pcall(on_hw_action, "freeze") end
			if payload.esc_edge == true then pcall(on_hw_action, "esc") end
		end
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
		prior_pause_menu_gaps = 0
		awaiting_pause_menu = false
		passthrough_start_s = 0.0
		clear_hw_all()
		last_wall_s = wall_now_s()
		local ui_open = resolve_ui_open(nil)
		last_menu_open = ui_open

		local ok, why = get_impl(target_backend):enter(ped, mover, is_veh == true, true)
		if ok then
			self.active_backend = target_backend
			self.active = true
			enter_cam_from_anchor()
			emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
			return true, nil
		end

		if target_backend == "game_pause" and auto_fallback_enabled() then
			pcall(pause_be.force_cleanup, pause_be, false)
			local reason = why or "game_pause_enter_failed"
			log_fn(LOG_TAG .. "game_pause enter failed (" .. reason .. ") -> falling back to hardstop")
			local ok_hs, why_hs = hardstop_be:enter(ped, mover, is_veh == true, true)
			if ok_hs then
				self.active_backend = "hardstop"
				self.fallback_active = true
				self.fallback_reason = reason
				self.active = true
				enter_cam_from_anchor()
				emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
				return true, nil
			end
			pcall(hardstop_be.force_cleanup, hardstop_be, false)
			self.active = false
			self.active_backend = target_backend
			emit_ts_control(false, false, false, false, true)
			return false, why_hs or reason
		end

		self.active = false
		self.active_backend = target_backend
		emit_ts_control(false, false, false, false, true)
		return false, why
	end

	function self:begin_pause_menu_passthrough(): boolean
		if not self.active or self.active_backend ~= "game_pause" or awaiting_pause_menu then
			return false
		end
		pcall(cam_ctl.exit, cam_ctl)
		clear_hw_all()
		emit_ts_control(false, false, false, true, true)
		local ok_sus = pause_be:suspend_for_pause_menu()
		if not ok_sus then
			enter_cam_from_anchor()
			local ui_open = resolve_ui_open(nil)
			emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
			return false
		end
		local now_w = wall_now_s()
		awaiting_pause_menu = true
		passthrough_start_s = now_w
		last_wall_s = now_w
		return true
	end

	function self:tick(dt: number, ped: any?, veh: any?, mover: any?, is_veh: any?, menu_open: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end

		local now_w = wall_now_s()
		local wall_dt = if now_w >= last_wall_s then now_w - last_wall_s else 0.0
		last_wall_s = now_w

		local ui_open = resolve_ui_open(menu_open)
		if ui_open and not last_menu_open then
			clear_hw_deltas()
			hw_w, hw_a, hw_s, hw_d, hw_q, hw_e, hw_shift = false, false, false, false, false, false, false
		end
		last_menu_open = ui_open

		-- Pause Menu pass-through: wait until Pause Menu closes (wall_dt > 0.250) or safety timeout.
		if awaiting_pause_menu then
			local waited_s = if now_w >= passthrough_start_s then now_w - passthrough_start_s else 0.0
			if wall_dt > PAUSE_GAP_S or waited_s >= PASSTHROUGH_MAX_WAIT_S then
				awaiting_pause_menu = false
				local ok_res, why_res = pause_be:resume_after_pause_menu()
				if not ok_res then
					self.active = false
					emit_ts_control(false, false, false, false, true)
					return false, why_res or "pause_resume_failed"
				end
				clear_hw_all()
				enter_cam_from_anchor()
				emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
			end
			return true, nil
		end

		local safe_dt = if is_finite(dt) and dt > 0.0 then dt else 0.0
		self.elapsed_s += safe_dt

		local impl = get_impl(self.active_backend)
		local ok, why = impl:tick(safe_dt, ped, veh, mover, is_veh)
		if not ok then
			if self.active_backend == "game_pause" and why == "game_pause_ineffective" and auto_fallback_enabled() then
				local live_ped, live_mover, live_is_veh = resolve_live_target(ped, mover, is_veh)
				local gaps_snap = pause_be.pause_menu_gaps or 0
				snapshot_transition_state()
				pause_be:exit(false)

				log_fn(LOG_TAG .. "game_pause ineffective (GET_GAME_TIMER kept advancing) -> falling back to hardstop")
				local ok_hs, why_hs = hardstop_be:enter(live_ped, live_mover, live_is_veh, false)
				if ok_hs then
					prior_pause_menu_gaps += gaps_snap
					restore_transition_state(true)
					self.active_backend = "hardstop"
					self.fallback_active = true
					self.fallback_reason = "game_pause_ineffective"
					if not cam_ctl:is_active() then
						enter_cam_from_anchor()
					end
				else
					pcall(cam_ctl.force_cleanup, cam_ctl)
					pcall(hardstop_be.force_cleanup, hardstop_be, false)
					self.active = false
					self.fallback_active = false
					self.fallback_reason = ""
					prior_pause_menu_gaps = 0
					self.active_backend = self.backend
					emit_ts_control(false, false, false, false, true)
					return false, why_hs or "hardstop_fallback_failed"
				end
			else
				return false, why
			end
		end

		-- Drive scripted camera with real wall-clock dt (pauses input consumption while menu is open).
		if cam_ctl:is_active() then
			local dx, dy, whl = hw_dx, hw_dy, hw_wheel
			clear_hw_deltas()
			if ui_open or not hw_focus then
				cam_ctl:tick(wall_dt, 0.0, 0.0, 0.0, false, false, false, false, false, false, false)
			else
				cam_ctl:tick(wall_dt, dx, dy, whl, hw_w, hw_a, hw_s, hw_d, hw_q, hw_e, hw_shift)
			end
		end

		emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, false)
		return true, nil
	end

	function self:exit(restore_physics: boolean): boolean
		awaiting_pause_menu = false
		passthrough_start_s = 0.0
		pcall(cam_ctl.exit, cam_ctl)
		emit_ts_control(false, false, false, false, true)
		local impl = get_impl(self.active_backend)
		pcall(impl.exit, impl, restore_physics == true)
		clear_hw_all()
		self.active = false
		self.fallback_active = false
		self.fallback_reason = ""
		self.s_stop_used = 0.0
		prior_pause_menu_gaps = 0
		self.backend = normalize_backend(cfg.ts_backend)
		self.active_backend = self.backend
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		awaiting_pause_menu = false
		passthrough_start_s = 0.0
		pcall(cam_ctl.force_cleanup, cam_ctl)
		emit_ts_control(false, false, false, false, true)
		local d = anchor:get()
		local panic_ped = d.exit_trans_ped or anchor:get_last_player_ped()
		local panic_veh = anchor:get_last_player_veh()
		pcall(probe.abort, probe)
		pcall(pause_be.force_cleanup, pause_be, false)
		pcall(hardstop_be.force_cleanup, hardstop_be, false)
		if panic_recover == true then
			pcall(anchor.panic_eject_if_stuck, anchor, panic_ped, panic_veh)
		end
		clear_hw_all()
		self.active = false
		self.fallback_active = false
		self.fallback_reason = ""
		self.s_stop_used = 0.0
		prior_pause_menu_gaps = 0
		self.backend = normalize_backend(cfg.ts_backend)
		self.active_backend = self.backend
	end

	function self:is_active(): boolean
		return self.active
	end

	function self:is_cam_active(): boolean
		return cam_ctl:is_active()
	end

	function self:is_pause_menu_passthrough(): boolean
		return awaiting_pause_menu
	end

	function self:get_anchor(): any
		return anchor:get()
	end

	function self:update_anchor(state: any)
		local freeze_on_apply = self.active and (self.active_backend == "hardstop")
		anchor:update(state, self.active, freeze_on_apply)
		if self.active and not awaiting_pause_menu then
			get_impl(self.active_backend):refreeze()
		end
	end

	function self:refreeze_world(): number
		if not self.active or awaiting_pause_menu then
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

		if name == self.active_backend and not awaiting_pause_menu then
			self.fallback_active = false
			self.fallback_reason = ""
			return true
		end

		-- Live switch while FROZEN without dropping anchor/clock/grace or leaving old backend active.
		local old_name = self.active_backend
		local old_impl = get_impl(old_name)
		local new_impl = get_impl(name)
		local live_ped, live_mover, live_is_veh = resolve_live_target(nil, nil, nil)
		local gaps_snap = if old_name == "game_pause" then (pause_be.pause_menu_gaps or 0) else 0
		snapshot_transition_state()
		awaiting_pause_menu = false
		passthrough_start_s = 0.0

		pcall(old_impl.exit, old_impl, false)
		local ok_new, why_new = new_impl:enter(live_ped, live_mover, live_is_veh, false)
		if ok_new then
			if old_name == "game_pause" then
				prior_pause_menu_gaps += gaps_snap
			end
			restore_transition_state(name == "hardstop")
			self.active_backend = name
			self.fallback_active = false
			self.fallback_reason = ""
			if not cam_ctl:is_active() then
				enter_cam_from_anchor()
			end
			local ui_open = resolve_ui_open(nil)
			emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
			log_fn(LOG_TAG .. "switched backend live: " .. old_name .. " -> " .. name)
			return true
		end

		-- Failed switch: restore previous backend cleanly.
		log_fn(LOG_TAG .. "live switch failed (" .. old_name .. " -> " .. name .. ": " .. tostring(why_new) .. "), restoring " .. old_name)
		local ok_old = old_impl:enter(live_ped, live_mover, live_is_veh, false)
		if ok_old then
			if old_name == "game_pause" then
				prior_pause_menu_gaps += gaps_snap
			end
			restore_transition_state(old_name == "hardstop")
			self.active_backend = old_name
			if not cam_ctl:is_active() then
				enter_cam_from_anchor()
			end
			local ui_open = resolve_ui_open(nil)
			emit_ts_control(true, not ui_open, (not ui_open) and cam_ctl:is_active(), false, true)
		else
			pcall(cam_ctl.force_cleanup, cam_ctl)
			pcall(old_impl.force_cleanup, old_impl, false)
			pcall(new_impl.force_cleanup, new_impl, false)
			self.active = false
			prior_pause_menu_gaps = 0
			self.active_backend = name
			emit_ts_control(false, false, false, false, true)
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
		telemetry.pause_menu_gaps = if self.active_backend == "game_pause"
			then prior_pause_menu_gaps + (pause_be.pause_menu_gaps or 0)
			else prior_pause_menu_gaps
		telemetry.reassert_count = impl.reassert_count or 0
		telemetry.fallback_active = self.fallback_active
		telemetry.fallback_reason = self.fallback_reason
		telemetry.cam_active = cam_ctl:is_active()
		telemetry.cam_rendering = cam_ctl:is_rendering()
		telemetry.pause_menu_passthrough = awaiting_pause_menu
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
