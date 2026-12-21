--!nonstrict
-- rewindvi_timestop.luau: Conservation-of-momentum Time Stop (PAGEUP toggle).
-- Captures raw pose/momentum/clock, freezes mover + optional tracked World
-- vehicles (when s_stop > 0), pauses clock, re-asserts SET_TIME_SCALE(s_stop)
-- every frame, tracks max drift for T2 telemetry, supports anchor updates from
-- REWIND while FROZEN, and guarantees pcall-safe emergency cleanup.

local M = {}

local MAX_WORLD_FROZEN = 16
local REPIN_DRIFT_M = 0.01
local LOG_TAG = "[RewindVI][TS] "

local function default_log(msg: string)
	if vise and type(vise.log) == "function" then
		pcall(vise.log, msg)
	else
		print(msg)
	end
end

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function finite_or(x: any, fallback: number): number
	if type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge then
		return x
	end
	return fallback
end

function M.new(deps: any)
	local natives = deps.natives
	local math3d = deps.math3d
	local ringbuf = deps.ringbuf
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local cal = natives.cal

	local self = {}
	self.active = false
	self.max_drift_m = 0.0
	self.elapsed_s = 0.0
	self.repin_count = 0
	self.s_stop_used = 0.0
	self.fwd_proj_warned = false
	self.world_frozen_count = 0
	self.model_refresh_tried = false

	-- Pre-allocated once and reused across every freeze cycle.
	local world_frozen_list = table.create(MAX_WORLD_FROZEN)
	for i = 1, MAX_WORLD_FROZEN do
		world_frozen_list[i] = { h = nil, model_u32 = 0 }
	end

	local anchor = {
		valid = false,
		mover = nil,
		is_veh = false,
		model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0,
		qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0,
		heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0,
		wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0,
		clock_day = 1, clock_mon = 0, clock_yr = 2026,
		world_frozen_list = world_frozen_list,
	}
	self.anchor = anchor

	local telemetry = {
		active = false,
		max_drift_m = 0.0,
		elapsed_s = 0.0,
		repin_count = 0,
		s_stop_used = 0.0,
		world_frozen_count = 0,
		speed_ms = 0.0,
	}

	local function apply_orientation(ent: any, is_veh: boolean, qx: number, qy: number, qz: number, qw: number, heading: number)
		local rx, ry, rz = math3d.quat_to_euler(qx, qy, qz, qw, cal.rot_is_deg == true)
		if is_finite(rx) and is_finite(ry) and is_finite(rz) then
			natives.set_rotation(ent, rx, ry, rz, 2, true)
		end
		if not is_veh and is_finite(heading) then
			natives.set_heading(ent, heading)
		end
	end

	local function unfreeze_handle_guarded(h: any, model_u32: number)
		if h == nil then
			return
		end
		pcall(function()
			if natives.valid_entity(h) then
				local ok_m, cur_model = natives.get_model(h)
				if not ok_m or model_u32 == 0 or cur_model == model_u32 then
					natives.freeze(h, false)
				end
			end
		end)
	end

	local function unfreeze_world_list()
		local n = self.world_frozen_count
		for i = 1, n do
			local slot = world_frozen_list[i]
			local h = slot.h
			if h ~= nil then
				unfreeze_handle_guarded(h, slot.model_u32)
				slot.h = nil
				slot.model_u32 = 0
			end
		end
		self.world_frozen_count = 0
	end

	-- Re-freezes tracked world vehicles with valid_entity + model_u32 guard (e.g. after rewind exits while FROZEN).
	function self:refreeze_world(): number
		if not self.active or self.s_stop_used <= 0.0 then
			return 0
		end
		local refrozen = 0
		local n = self.world_frozen_count
		for i = 1, n do
			local slot = world_frozen_list[i]
			local h = slot.h
			if h ~= nil then
				pcall(function()
					if natives.valid_entity(h) then
						local ok_m, cur_model = natives.get_model(h)
						if not ok_m or slot.model_u32 == 0 or cur_model == slot.model_u32 then
							natives.freeze(h, true)
							refrozen += 1
						end
					end
				end)
			end
		end
		return refrozen
	end

	function self:is_active(): boolean
		return self.active
	end

	function self:get_anchor(): any
		return anchor
	end

	function self:get_telemetry(): any
		telemetry.active = self.active
		telemetry.max_drift_m = self.max_drift_m
		telemetry.elapsed_s = self.elapsed_s
		telemetry.repin_count = self.repin_count
		telemetry.s_stop_used = self.s_stop_used
		telemetry.world_frozen_count = self.world_frozen_count
		telemetry.speed_ms = math.sqrt(anchor.vx * anchor.vx + anchor.vy * anchor.vy + anchor.vz * anchor.vz)
		return telemetry
	end

	function self:enter(ped: any, mover: any, is_veh: boolean): (boolean, string?)
		local target = mover
		local target_is_veh = is_veh == true
		if not natives.valid_entity(target) then
			if natives.valid_entity(ped) then
				target = ped
				target_is_veh = false
			else
				return false, "invalid_mover"
			end
		end

		local ok_p, px, py, pz = natives.get_coords(target, true)
		if not ok_p then
			return false, "invalid_coords"
		end

		local ok_m, model_u32 = natives.get_model(target)
		local qx, qy, qz, qw = natives.get_quat_safe(target, math3d)
		qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)

		local ok_hd, heading = natives.get_heading(target)
		if not ok_hd then
			heading = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		end

		local ok_v, vx, vy, vz = natives.get_speed_vector(target, false)
		if not ok_v then
			vx, vy, vz = 0.0, 0.0, 0.0
		end

		local wx, wy, wz = 0.0, 0.0, 0.0
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(target)
			if ok_w then
				wx, wy, wz = rwx, rwy, rwz
			end
		end

		anchor.valid = true
		anchor.mover = target
		anchor.is_veh = target_is_veh
		anchor.model_u32 = ok_m and model_u32 or 0
		self.model_refresh_tried = false
		anchor.px, anchor.py, anchor.pz = px, py, pz
		anchor.qx, anchor.qy, anchor.qz, anchor.qw = qx, qy, qz, qw
		anchor.heading = heading
		anchor.vx, anchor.vy, anchor.vz = finite_or(vx, 0.0), finite_or(vy, 0.0), finite_or(vz, 0.0)
		anchor.wx, anchor.wy, anchor.wz = finite_or(wx, 0.0), finite_or(wy, 0.0), finite_or(wz, 0.0)

		local ok_hms, h, m, s = natives.get_clock_hms()
		local ok_dmy, d, mo, y = natives.get_clock_dmy()
		if ok_hms and ok_dmy then
			anchor.clock_h, anchor.clock_m, anchor.clock_s = math.floor(h), math.floor(m), math.floor(s)
			anchor.clock_day, anchor.clock_mon, anchor.clock_yr = math.floor(d), math.floor(mo), math.floor(y)
			anchor.clock_valid = true
		else
			anchor.clock_valid = false
		end

		self.max_drift_m = 0.0
		self.elapsed_s = 0.0
		self.repin_count = 0
		self.fwd_proj_warned = false
		self.s_stop_used = finite_or(cal.s_stop, 0.0)

		natives.pause_clock(true, false)
		natives.freeze(target, true)

		-- Optionally freeze tracked World vehicles when s_stop > 0.
		unfreeze_world_list()
		if cfg.time_stop_freeze_world and self.s_stop_used > 0.0 and ringbuf and ringbuf.world_slots then
			local wcount = 0
			local max_w = math.min(MAX_WORLD_FROZEN, cfg.world_max_entities or MAX_WORLD_FROZEN)
			for i = 1, max_w do
				local ws = ringbuf.world_slots[i]
				if ws and ws.active and ws.handle ~= nil and ws.handle ~= target and natives.valid_entity(ws.handle) then
					local ok_wm, wm = natives.get_model(ws.handle)
					if ok_wm and wm == ws.model_u32 then
						natives.freeze(ws.handle, true)
						wcount += 1
						local dst = world_frozen_list[wcount]
						dst.h = ws.handle
						dst.model_u32 = ws.model_u32
					end
				end
			end
			self.world_frozen_count = wcount
		end

		natives.set_time_scale(self.s_stop_used)
		self.active = true
		return true, nil
	end

	function self:tick(dt: number): (boolean, string?)
		if not self.active then
			return true, nil
		end
		if is_finite(dt) and dt > 0.0 then
			self.elapsed_s += dt
		end

		-- Engine resets SET_TIME_SCALE internally every frame; re-assert every tick.
		natives.set_time_scale(self.s_stop_used)

		local mover = anchor.mover
		if not anchor.valid or mover == nil or not natives.valid_entity(mover) then
			return false, "anchor_lost"
		end
		if anchor.model_u32 == 0 and not self.model_refresh_tried then
			self.model_refresh_tried = true
			local ok_m, cur_model = natives.get_model(mover)
			if ok_m and is_finite(cur_model) and cur_model ~= 0 then
				anchor.model_u32 = cur_model
			end
		end
		if anchor.model_u32 ~= 0 then
			local ok_m, cur_model = natives.get_model(mover)
			if ok_m and cur_model ~= anchor.model_u32 then
				return false, "anchor_model_mismatch"
			end
		end

		local ok_p, cx, cy, cz = natives.get_coords(mover, true)
		if ok_p then
			local dx, dy, dz = cx - anchor.px, cy - anchor.py, cz - anchor.pz
			local drift = math.sqrt(dx * dx + dy * dy + dz * dz)
			if drift > self.max_drift_m then
				self.max_drift_m = drift
			end
			if drift > REPIN_DRIFT_M then
				natives.set_coords_no_offset(mover, anchor.px, anchor.py, anchor.pz, false, false, false, -1.0)
				apply_orientation(mover, anchor.is_veh, anchor.qx, anchor.qy, anchor.qz, anchor.qw, anchor.heading)
				natives.freeze(mover, true)
				self.repin_count += 1
			end
		end

		return true, nil
	end

	-- Replaces anchor when releasing REWIND while resume_frozen == true so
	-- subsequent unfreeze restores rewound momentum, not pre-rewind values.
	function self:update_anchor(state: any)
		if type(state) ~= "table" then
			return
		end
		if state.mover ~= nil and natives.valid_entity(state.mover) then
			if anchor.mover ~= nil and anchor.mover ~= state.mover then
				unfreeze_handle_guarded(anchor.mover, anchor.model_u32)
			end
			anchor.mover = state.mover
			self.model_refresh_tried = false
		end
		if state.is_veh ~= nil then
			anchor.is_veh = state.is_veh == true
		end
		if is_finite(state.model_u32) then
			anchor.model_u32 = state.model_u32
			if state.model_u32 ~= 0 then
				self.model_refresh_tried = false
			end
		end
		if is_finite(state.px) and is_finite(state.py) and is_finite(state.pz) then
			anchor.px, anchor.py, anchor.pz = state.px, state.py, state.pz
		end
		if is_finite(state.qx) and is_finite(state.qy) and is_finite(state.qz) and is_finite(state.qw) then
			anchor.qx, anchor.qy, anchor.qz, anchor.qw = math3d.quat_normalize(state.qx, state.qy, state.qz, state.qw)
		end
		if is_finite(state.heading) then
			anchor.heading = state.heading
		else
			anchor.heading = math3d.heading_from_quat(anchor.qx, anchor.qy, anchor.qz, anchor.qw, cal.heading_is_deg == true)
		end
		anchor.vx = finite_or(state.vx, 0.0)
		anchor.vy = finite_or(state.vy, 0.0)
		anchor.vz = finite_or(state.vz, 0.0)
		anchor.wx = finite_or(state.wx, 0.0)
		anchor.wy = finite_or(state.wy, 0.0)
		anchor.wz = finite_or(state.wz, 0.0)
		local has_all_clock = is_finite(state.clock_h)
			and is_finite(state.clock_m)
			and is_finite(state.clock_s)
			and is_finite(state.clock_day)
			and is_finite(state.clock_mon)
			and is_finite(state.clock_yr)
		if state.clock_valid == false then
			anchor.clock_valid = false
		elseif has_all_clock and (state.clock_valid == true or state.clock_valid == nil) then
			anchor.clock_h = math.floor(state.clock_h)
			anchor.clock_m = math.floor(state.clock_m)
			anchor.clock_s = math.floor(state.clock_s)
			anchor.clock_day = math.floor(state.clock_day)
			anchor.clock_mon = math.floor(state.clock_mon)
			anchor.clock_yr = math.floor(state.clock_yr)
			anchor.clock_valid = true
		elseif state.clock_valid == true then
			anchor.clock_valid = false
		end
		anchor.valid = true

		if self.active and anchor.mover ~= nil and natives.valid_entity(anchor.mover) then
			natives.set_coords_no_offset(anchor.mover, anchor.px, anchor.py, anchor.pz, false, false, false, -1.0)
			apply_orientation(anchor.mover, anchor.is_veh, anchor.qx, anchor.qy, anchor.qz, anchor.qw, anchor.heading)
			natives.freeze(anchor.mover, true)
			natives.pause_clock(true, false)
			self.max_drift_m = 0.0
			self.repin_count = 0
		end
	end

	function self:exit(restore_physics: boolean): boolean
		local mover = anchor.mover
		local model_u32 = anchor.model_u32
		local is_veh = anchor.is_veh
		local had_anchor = anchor.valid
		local had_clock = anchor.clock_valid

		unfreeze_world_list()
		unfreeze_handle_guarded(mover, model_u32)
		natives.pause_clock(false, false)
		natives.set_time_scale(1.0)

		if restore_physics and had_anchor and mover ~= nil and natives.valid_entity(mover) then
			local ok_m, cur_model = natives.get_model(mover)
			if not ok_m or model_u32 == 0 or cur_model == model_u32 then
				if had_clock then
					natives.set_clock_date(anchor.clock_day, anchor.clock_mon, anchor.clock_yr)
					natives.set_clock_time(anchor.clock_h, anchor.clock_m, anchor.clock_s, false)
				end

				if cal.vel_set_mode == "forward_proj" and is_veh and not self.fwd_proj_warned then
					local ok_f, fx, fy, fz = natives.get_forward_vector(mover)
					if ok_f then
						local v_fwd = math3d.vec3_dot(anchor.vx, anchor.vy, anchor.vz, fx, fy, fz)
						local v_sq = anchor.vx * anchor.vx + anchor.vy * anchor.vy + anchor.vz * anchor.vz
						local loss_sq = v_sq - v_fwd * v_fwd
						local loss = loss_sq > 0.0 and math.sqrt(loss_sq) or 0.0
						if loss > 0.25 then
							self.fwd_proj_warned = true
							log_fn(string.format(LOG_TAG .. "forward_proj fallback active; lateral/vertical loss = %.2f m/s (fwd=%.2f m/s)", loss, v_fwd))
						end
					end
				end

				natives.set_mover_velocity(mover, is_veh, anchor.vx, anchor.vy, anchor.vz, anchor.wx, anchor.wy, anchor.wz)
			end
		end

		self.active = false
		anchor.valid = false
		anchor.clock_valid = false
		anchor.mover = nil
		anchor.model_u32 = 0
		return true
	end

	function self:force_cleanup()
		pcall(unfreeze_world_list)
		unfreeze_handle_guarded(anchor.mover, anchor.model_u32)
		pcall(natives.pause_clock, false, false)
		pcall(natives.set_time_scale, 1.0)
		self.active = false
		anchor.valid = false
		anchor.clock_valid = false
		anchor.mover = nil
		anchor.model_u32 = 0
		self.world_frozen_count = 0
		self.model_refresh_tried = false
	end

	return self
end

return M
