--!nonstrict
-- rewindvi_ts_anchor.luau
-- Pre-allocated Time Stop anchor, fail-closed model_u32 identity guard,
-- hardened vehicle enter/exit transition probe, clock HMS+DMY snapshot,
-- drift measurement/repin, and panic-only eject helper.
-- Zero per-tick heap allocations. UTF-8 without BOM.

local M = {}

M.REPIN_DRIFT_M = 0.01
M.MOD32 = 0x100000000
M.HALF32 = 0x80000000

local REPIN_DRIFT_M = M.REPIN_DRIFT_M
local MOD32 = 0x100000000
local HALF32 = 0x80000000
local POST_EXIT_GRACE_BASE_S = 2.5
local POST_EXIT_GRACE_MAX_S = 6.0
local MIN_SLOWMO_SCALE = 0.05
local LOG_TAG = "[RewindVI][TS] "

local FALLBACK_H = {
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE", -- "h,b->h"
	GET_VEHICLE_PED_IS_ENTERING = "0x27C85A0306D96E51", -- "h,b->h"
	GET_PED_LAST_VEHICLE_ALT = "0x1BAF6545A8D34CFD", -- "h->h"
	IS_PED_IN_ANY_VEHICLE = "0xE2DA35F466854298", -- "h,b,b,b->b"
	IS_PED_EXITING_TRANSPORT = "0x9FEA8FB799F9C643", -- "h,h->b"
	IS_PED_ENTERING_TRANSPORT = "0xF403FF699E619C67", -- "h,h,b->b"
	IS_PED_JUMPING_OUT_OF_VEHICLE = "0xDFBB49C9BCC22001", -- "h->b"
	TASK_LEAVE_ANY_VEHICLE = "0xC090DDB8AFB2AB20", -- "h,i32,i32->"
}

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end
M.is_finite = is_finite

local function finite_or(x: any, fallback: number): number
	if type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge then
		return x
	end
	return fallback
end
M.finite_or = finite_or

-- Signed modular difference (a - b) in [-2^31, 2^31 - 1] for wrapping u32 timers.
local function u32_diff(a: number, b: number): number
	return ((a - b + HALF32) % MOD32) - HALF32
end
M.u32_diff = u32_diff

-- Monotonic wall-clock seconds via vise.perf.now_ms(), falling back to os.clock().
local function wall_now_s(): number
	local v: any = vise
	if type(v) == "table" then
		local perf: any = v.perf
		if type(perf) == "table" then
			local now_ms: any = perf.now_ms
			if type(now_ms) == "function" then
				local ok, ms = pcall(now_ms)
				if ok and is_finite(ms) then
					return ms * 0.001
				end
			end
		end
	end
	return os.clock()
end
M.wall_now_s = wall_now_s

local function default_log(msg: string)
	local v: any = vise
	if v ~= nil and type(v.log) == "function" then
		pcall(v.log, msg)
	else
		print(msg)
	end
end
M.default_log = default_log

local function resolve_hash(natives: any, name: string, fallback: string): string
	if natives ~= nil and type(natives.H) == "table" then
		local h = natives.H[name]
		if type(h) == "string" and #h > 0 then
			return h
		end
	end
	return fallback
end
M.resolve_hash = resolve_hash

local function safe_native(natives: any, hash: string, sig: string, ...: any): (boolean, any)
	if natives ~= nil and type(natives.safe_call) == "function" then
		local ok, res = natives.safe_call(hash, sig, ...)
		return ok == true, res
	end
	local v: any = vise
	if v ~= nil and v.native ~= nil and type(v.native.call) == "function" then
		local ok, res = pcall(v.native.call, hash, sig, ...)
		return ok == true, res
	end
	return false, nil
end
M.safe_native = safe_native

local function compute_exit_grace_s(slowmo_scale: number): number
	local s = finite_or(slowmo_scale, 1.0)
	if s < MIN_SLOWMO_SCALE then
		s = MIN_SLOWMO_SCALE
	elseif s > 1.0 then
		s = 1.0
	end
	local g = POST_EXIT_GRACE_BASE_S / s
	if g < POST_EXIT_GRACE_BASE_S then
		return POST_EXIT_GRACE_BASE_S
	elseif g > POST_EXIT_GRACE_MAX_S then
		return POST_EXIT_GRACE_MAX_S
	end
	return g
end

function M.new(deps: any)
	local natives = deps.natives
	local math3d = deps.math3d
	local log_fn = deps.log or default_log
	local get_slowmo_scale = deps.get_slowmo_scale
	local cal = (natives and natives.cal) or {}

	local h_veh_using = resolve_hash(natives, "GET_VEHICLE_PED_IS_USING", FALLBACK_H.GET_VEHICLE_PED_IS_USING)
	local h_veh_entering = resolve_hash(natives, "GET_VEHICLE_PED_IS_ENTERING", FALLBACK_H.GET_VEHICLE_PED_IS_ENTERING)
	local h_veh_last_alt = resolve_hash(natives, "GET_PED_LAST_VEHICLE_ALT", FALLBACK_H.GET_PED_LAST_VEHICLE_ALT)
	local h_in_any_veh = resolve_hash(natives, "IS_PED_IN_ANY_VEHICLE", FALLBACK_H.IS_PED_IN_ANY_VEHICLE)
	local h_exiting = resolve_hash(natives, "IS_PED_EXITING_TRANSPORT", FALLBACK_H.IS_PED_EXITING_TRANSPORT)
	local h_entering = resolve_hash(natives, "IS_PED_ENTERING_TRANSPORT", FALLBACK_H.IS_PED_ENTERING_TRANSPORT)
	local h_jumping = resolve_hash(natives, "IS_PED_JUMPING_OUT_OF_VEHICLE", FALLBACK_H.IS_PED_JUMPING_OUT_OF_VEHICLE)
	local h_task_leave = resolve_hash(natives, "TASK_LEAVE_ANY_VEHICLE", FALLBACK_H.TASK_LEAVE_ANY_VEHICLE)

	local self = {}
	self.max_drift_m = 0.0
	self.repin_count = 0
	self.fwd_proj_warned = false
	self.model_refresh_tried = false

	-- Pre-allocated car-exit/enter grace state.
	local last_player_ped: any = nil
	local last_player_veh: any = nil
	local grace_veh: any = nil
	local grace_remaining_s = 0.0

	-- Exact pre-allocated anchor struct (matches rewindvi_bookmark.luau contract).
	local data = {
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
	self.data = data

	local function valid_ent(h: any): boolean
		if h == nil or natives == nil or type(natives.valid_entity) ~= "function" then
			return false
		end
		return natives.valid_entity(h) == true
	end

	local function read_slowmo_scale(): number
		if type(get_slowmo_scale) == "function" then
			local ok, s = pcall(get_slowmo_scale)
			if ok and is_finite(s) then
				if s < MIN_SLOWMO_SCALE then
					return MIN_SLOWMO_SCALE
				elseif s > 1.0 then
					return 1.0
				end
				return s
			end
		end
		return 1.0
	end

	-- Fail-closed identity guard: when expected model_u32 ~= 0, require get_model() to succeed and match.
	local function model_matches_closed(h: any, model_u32: number): boolean
		if model_u32 == 0 then
			return true
		end
		local ok_m, cur_model = natives.get_model(h)
		return ok_m == true and is_finite(cur_model) and cur_model == model_u32
	end

	local function unfreeze_guarded(h: any, model_u32: number)
		if h == nil then
			return
		end
		pcall(function()
			if valid_ent(h) and model_matches_closed(h, model_u32) then
				natives.freeze(h, false)
			end
		end)
	end

	local function apply_orientation(ent: any, is_veh: boolean, qx: number, qy: number, qz: number, qw: number, heading: number)
		local rx, ry, rz = math3d.quat_to_euler(qx, qy, qz, qw, cal.rot_is_deg == true)
		if is_finite(rx) and is_finite(ry) and is_finite(rz) then
			natives.set_rotation(ent, rx, ry, rz, 2, true)
		end
		if not is_veh and is_finite(heading) then
			natives.set_heading(ent, heading)
		end
	end

	-- Hardened player-vehicle & transition probe (handles GET_VEHICLE_PED_IS_USING returning null
	-- during driving or ~1.5 s exit animation on Xbox build 1794606036).
	local function probe_vehicle_state(ped: any, hint_veh: any): (any, boolean, any)
		if not valid_ent(ped) then
			return nil, false, nil
		end

		local veh_cur: any = nil
		local ok_cur, vc = safe_native(natives, h_veh_using, "h,b->h", ped, false)
		if ok_cur and valid_ent(vc) then
			veh_cur = vc
		end

		if veh_cur == nil then
			local ok_in, in_any = safe_native(natives, h_in_any_veh, "h,b,b,b->b", ped, false, false, false)
			if ok_in and in_any == true then
				local ok_alt, va = safe_native(natives, h_veh_last_alt, "h->h", ped)
				if ok_alt and valid_ent(va) then
					veh_cur = va
				elseif valid_ent(hint_veh) then
					veh_cur = hint_veh
				end
			end
		end

		local veh_ent: any = nil
		local ok_ent, ve = safe_native(natives, h_veh_entering, "h,b->h", ped, false)
		if ok_ent and valid_ent(ve) then
			veh_ent = ve
		end

		local veh_last: any = nil
		local ok_last, vl = safe_native(natives, h_veh_using, "h,b->h", ped, true)
		if ok_last and valid_ent(vl) then
			veh_last = vl
		elseif valid_ent(hint_veh) then
			veh_last = hint_veh
		elseif valid_ent(last_player_veh) then
			veh_last = last_player_veh
		end

		local in_trans = false
		local trans_veh: any = nil

		local ok_jmp, jumping = safe_native(natives, h_jumping, "h->b", ped)
		if ok_jmp and jumping == true then
			in_trans = true
			trans_veh = veh_cur or veh_last or veh_ent
		end

		if not in_trans and veh_last ~= nil then
			local ok_ex, exiting = safe_native(natives, h_exiting, "h,h->b", ped, veh_last)
			if ok_ex and exiting == true then
				in_trans = true
				trans_veh = veh_last
			end
		end

		if not in_trans and veh_ent ~= nil then
			local ok_en, entering = safe_native(natives, h_entering, "h,h,b->b", ped, veh_ent, false)
			if ok_en and entering == true then
				in_trans = true
				trans_veh = veh_ent
			end
		end

		local active_veh = veh_cur or veh_ent or (if in_trans then trans_veh else nil)
		return active_veh, in_trans, trans_veh
	end

	function self:valid_ent(h: any): boolean
		return valid_ent(h)
	end

	function self:model_matches_closed(h: any, model_u32: number): boolean
		return model_matches_closed(h, model_u32)
	end

	function self:unfreeze_guarded(h: any, model_u32: number)
		unfreeze_guarded(h, model_u32)
	end

	function self:get(): any
		return data
	end

	function self:get_last_player_ped(): any
		return last_player_ped
	end

	function self:get_last_player_veh(): any
		return last_player_veh
	end

	function self:get_max_drift_m(): number
		return self.max_drift_m
	end

	function self:get_repin_count(): number
		return self.repin_count
	end

	function self:get_speed_ms(): number
		return math.sqrt(data.vx * data.vx + data.vy * data.vy + data.vz * data.vz)
	end

	function self:probe_vehicle_state(ped: any, hint_veh: any): (any, boolean, any)
		return probe_vehicle_state(ped, hint_veh)
	end

	function self:update_exit_grace(dt: number, ped: any, active_veh: any, in_trans: boolean, trans_veh: any): any
		local scale = read_slowmo_scale()
		if is_finite(dt) and dt > 0.0 and grace_remaining_s > 0.0 then
			grace_remaining_s -= dt
			if grace_remaining_s <= 0.0 then
				grace_remaining_s = 0.0
				grace_veh = nil
			end
		end
		if in_trans and trans_veh ~= nil then
			grace_veh = trans_veh
			grace_remaining_s = compute_exit_grace_s(scale)
		elseif last_player_veh ~= nil and active_veh == nil and valid_ent(last_player_veh) then
			grace_veh = last_player_veh
			grace_remaining_s = compute_exit_grace_s(scale)
		elseif active_veh ~= nil and active_veh ~= grace_veh then
			grace_veh = nil
			grace_remaining_s = 0.0
		end
		last_player_ped = ped
		last_player_veh = active_veh
		return active_veh or (if grace_remaining_s > 0.0 and valid_ent(grace_veh) then grace_veh else nil)
	end

	function self:capture_clock()
		local ok_hms, h, m, s = natives.get_clock_hms()
		local ok_dmy, d, mo, y = natives.get_clock_dmy()
		if ok_hms and ok_dmy and is_finite(h) and is_finite(m) and is_finite(s) and is_finite(d) and is_finite(mo) and is_finite(y) then
			data.clock_h, data.clock_m, data.clock_s = math.floor(h), math.floor(m), math.floor(s)
			data.clock_day, data.clock_mon, data.clock_yr = math.floor(d), math.floor(mo), math.floor(y)
			data.clock_valid = true
		else
			data.clock_valid = false
		end
	end

	function self:restore_clock()
		if data.clock_valid then
			pcall(natives.set_clock_date, data.clock_day, data.clock_mon, data.clock_yr)
			pcall(natives.set_clock_time, data.clock_h, data.clock_m, data.clock_s, false)
		end
	end

	function self:capture(ped: any, mover: any, is_veh: boolean, capture_new_clock: boolean?): (boolean, string?)
		local target = mover
		local target_is_veh = (is_veh == true)
		local exit_trans_ped: any = nil
		local exit_trans_ped_model = 0

		-- Never freeze a ped detached mid-car-exit/enter transition; anchor the vehicle instead.
		if valid_ent(ped) then
			local hint_veh = if target_is_veh then target else nil
			local active_veh, in_trans, trans_veh = probe_vehicle_state(ped, hint_veh)
			self:update_exit_grace(0.0, ped, active_veh, in_trans, trans_veh)
			if in_trans and trans_veh ~= nil and valid_ent(trans_veh) then
				target = trans_veh
				target_is_veh = true
				exit_trans_ped = ped
				local ok_pm, pm = natives.get_model(ped)
				exit_trans_ped_model = if ok_pm and is_finite(pm) then pm else 0
			end
		end

		if not valid_ent(target) then
			if valid_ent(ped) then
				target = ped
				target_is_veh = false
			else
				return false, "invalid_mover"
			end
		end

		local ok_p, px, py, pz = natives.get_coords(target, true)
		if not ok_p or not (is_finite(px) and is_finite(py) and is_finite(pz)) then
			return false, "invalid_coords"
		end

		local ok_m, model_u32 = natives.get_model(target)
		local qx, qy, qz, qw = natives.get_quat_safe(target, math3d)
		qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)

		local ok_hd, heading = natives.get_heading(target)
		if not ok_hd or not is_finite(heading) then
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

		data.valid = true
		data.mover = target
		data.is_veh = target_is_veh
		data.model_u32 = if ok_m and is_finite(model_u32) then model_u32 else 0
		data.exit_trans_ped = exit_trans_ped
		data.exit_trans_ped_model = exit_trans_ped_model
		data.px, data.py, data.pz = px, py, pz
		data.qx, data.qy, data.qz, data.qw = qx, qy, qz, qw
		data.heading = finite_or(heading, 0.0)
		data.vx, data.vy, data.vz = finite_or(vx, 0.0), finite_or(vy, 0.0), finite_or(vz, 0.0)
		data.wx, data.wy, data.wz = finite_or(wx, 0.0), finite_or(wy, 0.0), finite_or(wz, 0.0)

		self.max_drift_m = 0.0
		self.repin_count = 0
		self.fwd_proj_warned = false
		self.model_refresh_tried = false

		if capture_new_clock ~= false then
			self:capture_clock()
		end
		return true, nil
	end

	-- Validates anchor identity (fail-closed when model_u32 ~= 0), measures drift, and repins if > 0.01 m.
	function self:check_and_repin(freeze_on_repin: boolean): (boolean, string?)
		local mover_h = data.mover
		if not data.valid or mover_h == nil or not valid_ent(mover_h) then
			return false, "anchor_lost"
		end
		if data.model_u32 == 0 and not self.model_refresh_tried then
			self.model_refresh_tried = true
			local ok_m, cur_model = natives.get_model(mover_h)
			if ok_m and is_finite(cur_model) and cur_model ~= 0 then
				data.model_u32 = cur_model
			end
		end
		if data.model_u32 ~= 0 and not model_matches_closed(mover_h, data.model_u32) then
			return false, "anchor_model_mismatch"
		end

		local ok_p, cx, cy, cz = natives.get_coords(mover_h, true)
		if ok_p and is_finite(cx) and is_finite(cy) and is_finite(cz) then
			local dx, dy, dz = cx - data.px, cy - data.py, cz - data.pz
			local drift = math.sqrt(dx * dx + dy * dy + dz * dz)
			if drift > self.max_drift_m then
				self.max_drift_m = drift
			end
			if drift > REPIN_DRIFT_M then
				natives.set_coords_no_offset(mover_h, data.px, data.py, data.pz, false, false, false, -1.0)
				apply_orientation(mover_h, data.is_veh, data.qx, data.qy, data.qz, data.qw, data.heading)
				if freeze_on_repin then
					natives.freeze(mover_h, true)
				end
				self.repin_count += 1
			end
		end
		return true, nil
	end

	function self:update(state: any, apply_live: boolean, freeze_on_apply: boolean)
		if type(state) ~= "table" then
			return
		end
		if state.mover ~= nil and valid_ent(state.mover) then
			if data.mover ~= nil and data.mover ~= state.mover then
				unfreeze_guarded(data.mover, data.model_u32)
			end
			data.mover = state.mover
			self.model_refresh_tried = false
		end
		if state.is_veh ~= nil then
			data.is_veh = (state.is_veh == true)
		end
		if is_finite(state.model_u32) then
			data.model_u32 = state.model_u32
			if state.model_u32 ~= 0 then
				self.model_refresh_tried = false
			end
		end
		if is_finite(state.px) and is_finite(state.py) and is_finite(state.pz) then
			data.px, data.py, data.pz = state.px, state.py, state.pz
		end
		if is_finite(state.qx) and is_finite(state.qy) and is_finite(state.qz) and is_finite(state.qw) then
			data.qx, data.qy, data.qz, data.qw = math3d.quat_normalize(state.qx, state.qy, state.qz, state.qw)
		end
		if is_finite(state.heading) then
			data.heading = state.heading
		else
			data.heading = math3d.heading_from_quat(data.qx, data.qy, data.qz, data.qw, cal.heading_is_deg == true)
		end
		data.vx = finite_or(state.vx, 0.0)
		data.vy = finite_or(state.vy, 0.0)
		data.vz = finite_or(state.vz, 0.0)
		data.wx = finite_or(state.wx, 0.0)
		data.wy = finite_or(state.wy, 0.0)
		data.wz = finite_or(state.wz, 0.0)

		local has_all_clock = is_finite(state.clock_h)
			and is_finite(state.clock_m)
			and is_finite(state.clock_s)
			and is_finite(state.clock_day)
			and is_finite(state.clock_mon)
			and is_finite(state.clock_yr)
		if state.clock_valid == false then
			data.clock_valid = false
		elseif has_all_clock and (state.clock_valid == true or state.clock_valid == nil) then
			data.clock_h = math.floor(state.clock_h)
			data.clock_m = math.floor(state.clock_m)
			data.clock_s = math.floor(state.clock_s)
			data.clock_day = math.floor(state.clock_day)
			data.clock_mon = math.floor(state.clock_mon)
			data.clock_yr = math.floor(state.clock_yr)
			data.clock_valid = true
		elseif state.clock_valid == true then
			data.clock_valid = false
		end
		data.valid = true

		if apply_live and data.mover ~= nil and valid_ent(data.mover) then
			if data.model_u32 == 0 or model_matches_closed(data.mover, data.model_u32) then
				natives.set_coords_no_offset(data.mover, data.px, data.py, data.pz, false, false, false, -1.0)
				apply_orientation(data.mover, data.is_veh, data.qx, data.qy, data.qz, data.qw, data.heading)
				if freeze_on_apply then
					natives.freeze(data.mover, true)
				end
				self.max_drift_m = 0.0
				self.repin_count = 0
			end
		end
	end

	function self:unfreeze_targets()
		unfreeze_guarded(data.mover, data.model_u32)
		unfreeze_guarded(data.exit_trans_ped, data.exit_trans_ped_model)
	end

	function self:restore_mover_physics()
		local mover = data.mover
		if not data.valid or mover == nil or not valid_ent(mover) then
			return
		end
		if not model_matches_closed(mover, data.model_u32) then
			return
		end
		if cal.vel_set_mode == "forward_proj" and data.is_veh and not self.fwd_proj_warned then
			local ok_f, fx, fy, fz = natives.get_forward_vector(mover)
			if ok_f and is_finite(fx) and is_finite(fy) and is_finite(fz) then
				local v_fwd = math3d.vec3_dot(data.vx, data.vy, data.vz, fx, fy, fz)
				local v_sq = data.vx * data.vx + data.vy * data.vy + data.vz * data.vz
				local loss_sq = v_sq - v_fwd * v_fwd
				local loss = if loss_sq > 0.0 then math.sqrt(loss_sq) else 0.0
				if loss > 0.25 then
					self.fwd_proj_warned = true
					log_fn(string.format(LOG_TAG .. "forward_proj fallback active; lateral/vertical loss = %.2f m/s (fwd=%.2f m/s)", loss, v_fwd))
				end
			end
		end
		pcall(natives.set_mover_velocity, mover, data.is_veh, data.vx, data.vy, data.vz, data.wx, data.wy, data.wz)
	end

	-- Strictly panic-only: warps ped out of a wedged vehicle door/seat animation (flag=16).
	function self:panic_eject_if_stuck(ped: any?, hint_veh: any?)
		local target_ped = ped
		if not valid_ent(target_ped) then
			target_ped = natives.player_ped() or data.exit_trans_ped or last_player_ped
		end
		if not valid_ent(target_ped) then
			return
		end
		local veh_hint = if hint_veh ~= nil then hint_veh else last_player_veh
		local _, in_trans = probe_vehicle_state(target_ped, veh_hint)
		if in_trans then
			safe_native(natives, h_task_leave, "h,i32,i32->", target_ped, 0, 16)
		end
	end

	function self:reset()
		data.valid = false
		data.clock_valid = false
		data.mover = nil
		data.is_veh = false
		data.model_u32 = 0
		data.exit_trans_ped = nil
		data.exit_trans_ped_model = 0
		self.model_refresh_tried = false
		last_player_ped = nil
		last_player_veh = nil
		grace_veh = nil
		grace_remaining_s = 0.0
	end

	return self
end

return M
