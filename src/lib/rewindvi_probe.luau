--!nonstrict
-- rewindvi_probe.luau
-- Non-blocking 4-stage capability probe (runs over several seconds inside on_tick).
-- Emits structured [RewindVI][PROBE] logs and builds a JSON-safe cache for build 1794606036.
-- Always restores SET_TIME_SCALE(1.0), Focus multiplier, disabled flag, and TC overrides.

local natives = require("rewindvi_natives")
local H = natives.H

local M = {}
M.__index = M

local TWO_PI = math.pi * 2.0
local TS_CANDIDATES = { 0.0, 1e-4, 1e-3 }

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function log_probe(self: any, msg: string)
	local line = "[RewindVI][PROBE] " .. msg
	if self.log_fn ~= nil then
		pcall(self.log_fn, line)
	elseif vise ~= nil and type(vise.log) == "function" then
		pcall(vise.log, line)
	else
		print(line)
	end
end

local function read_perf_ms(): number
	if vise ~= nil and vise.perf ~= nil and type(vise.perf.now_ms) == "function" then
		local ok, v = pcall(vise.perf.now_ms)
		if ok and is_finite(v) then
			return v
		end
	end
	return os.clock() * 1000.0
end

local function read_uptime_ms(): number?
	if vise ~= nil and type(vise.stats) == "function" then
		local ok, st = pcall(vise.stats)
		if ok and type(st) == "table" and is_finite(st.uptime_ms) then
			return st.uptime_ms
		end
	end
	return nil
end

local function vec_dist(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function euler_to_quat_local(rx: number, ry: number, rz: number, is_deg: boolean): (number, number, number, number)
	if is_deg then
		local d2r = math.pi / 180.0
		rx *= d2r
		ry *= d2r
		rz *= d2r
	end
	local hx, hy, hz = rx * 0.5, ry * 0.5, rz * 0.5
	local cx, sx = math.cos(hx), math.sin(hx)
	local cy, sy = math.cos(hy), math.sin(hy)
	local cz, sz = math.cos(hz), math.sin(hz)
	local qw = cz * cx * cy - sz * sx * sy
	local qx = cz * sx * cy - sz * cx * sy
	local qy = cz * cx * sy + sz * sx * cy
	local qz = sz * cx * cy + cz * sx * sy
	local n = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
	if not is_finite(n) or n < 1e-8 then
		return 0, 0, 0, 1
	end
	local inv = 1.0 / n
	return qx * inv, qy * inv, qz * inv, qw * inv
end

local function quat_err_deg(
	ax: number,
	ay: number,
	az: number,
	aw: number,
	bx: number,
	by: number,
	bz: number,
	bw: number
): number
	local na = math.sqrt(ax * ax + ay * ay + az * az + aw * aw)
	if not is_finite(na) or na < 1e-8 then
		return 180.0
	end
	local d = math.abs((ax * bx + ay * by + az * bz + aw * bw) / na)
	if d > 1.0 then
		d = 1.0
	end
	return (2.0 * math.acos(d)) * (180.0 / math.pi)
end

local function make_default_results(build_id: number)
	return {
		s_stop = natives.cal.s_stop,
		clock_unit = natives.cal.clock_unit,
		focus_slot = natives.cal.focus_slot,
		focus_m_max = natives.cal.focus_m_max,
		focus_mult_ok = natives.cal.focus_mult_ok,
		focus_pin_mode = natives.cal.focus_pin_mode,
		focus_deactivate_mode = natives.cal.focus_deactivate_mode,
		focus_audio_mode = natives.cal.focus_audio_mode,
		quat_order = natives.cal.quat_order,
		rot_is_deg = natives.cal.rot_is_deg,
		heading_is_deg = natives.cal.heading_is_deg,
		rotvel_is_angular = natives.cal.rotvel_is_angular,
		col_disable_arg = natives.cal.col_disable_arg,
		vel_set_mode = natives.cal.vel_set_mode,
		use_world_stream = natives.cal.use_world_stream,
		probe_done = false,
		probe_build = build_id,
		-- Extra diagnostics (JSON-safe)
		clock_min_perf_ms = -1,
		clock_min_uptime_ms = -1,
		ts_frames_advanced = 0,
		ts_max_cam_delta = 0,
		ts_max_ent_drift_m = 0,
		ts_max_world_drift_m = 0,
		ts_nan_count = 0,
		ts_echo = 1.0,
		rotvel_note = "unknown",
		quat_err_deg = -1,
		cam_rel_h_sample = 0,
		cam_rel_p_sample = 0,
		depletion_delay = -1,
		tc_idx_base = -1,
		tc_idx_focus = -1,
		fwd_ok = false,
	}
end

function M.new(opts: any?)
	local build_id = if opts and is_finite(opts.build_id) then opts.build_id else 1794606036
	local self = setmetatable({
		build_id = build_id,
		log_fn = if opts then opts.log else nil,
		math3d = if opts then opts.math3d else nil,
		on_complete = if opts then opts.on_complete else nil,
		ts_hold_s = if opts and is_finite(opts.ts_hold_s) then math.max(5.0, opts.ts_hold_s) else 5.0,
		state = "idle",
		stage_idx = 0,
		total_stages = 4,
		running = false,
		reason = "",
		results = make_default_results(build_id),
		_dirty_ts = false,
		_dirty_mult = false,
		_dirty_disabled_ped = nil,
		_dirty_disabled_slot = 0,
		-- Sub-state scratch
		_clock = nil,
		_ts = nil,
		_kin = nil,
		_foc = nil,
	}, M)
	return self
end

function M:is_running(): boolean
	return self.running
end

function M:mutating_time_scale(): boolean
	return self.running and self.state == "time_scale"
end

function M:progress(): (number, number, string)
	return self.stage_idx, self.total_stages, self.state
end

local function restore_dirty(self: any)
	if self._dirty_ts then
		pcall(natives.set_time_scale, 1.0)
		self._dirty_ts = false
	end
	if self._dirty_mult then
		pcall(natives.safe_call, H.RESET_SPECIAL_ABILITY_MULTIPLIER, "->")
		self._dirty_mult = false
	end
	if self._dirty_disabled_ped ~= nil then
		pcall(natives.safe_call, H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", self._dirty_disabled_ped, self._dirty_disabled_slot, false)
		self._dirty_disabled_ped = nil
	end
	if self._foc ~= nil and self._foc.restore_meter and self._foc.ped ~= nil and natives.valid_entity(self._foc.ped) then
		pcall(natives.safe_call, H.SET_SPECIAL_ABILITY_METER, "h,i32,f32->", self._foc.ped, self._foc.slot, self._foc.baseline)
		self._foc.restore_meter = false
	end
	pcall(natives.clear_all_timecycle_overrides)
end

function M:abort(reason: string?)
	local was = self.running or self._dirty_ts or self._dirty_mult or self._dirty_disabled_ped ~= nil
	restore_dirty(self)
	self.running = false
	self.state = "aborted"
	self._clock = nil
	self._ts = nil
	self._kin = nil
	self._foc = nil
	if was then
		log_probe(self, "aborted reason=" .. tostring(reason or "manual") .. " (all overrides restored)")
	end
end

function M:start(reason: string?)
	if self.running then
		self:abort("restart")
	end
	self.reason = tostring(reason or "startup")
	self.results = make_default_results(self.build_id)
	self.running = true
	self.state = "clock"
	self.stage_idx = 1
	self._clock = {
		elapsed = 0.0,
		samples = 0,
		last_perf = read_perf_ms(),
		last_up = read_uptime_ms(),
		min_perf = math.huge,
		min_up = math.huge,
	}
	self._ts = nil
	self._kin = nil
	self._foc = nil
	log_probe(self, "start build=" .. tostring(self.build_id) .. " reason=" .. self.reason)
end

function M:apply_to(cal: any)
	if type(cal) ~= "table" then
		return
	end
	if cal == natives.cal then
		natives.apply_calibration(self.results)
		return
	end
	local r = self.results
	for k, _ in cal do
		if r[k] ~= nil then
			cal[k] = r[k]
		end
	end
	cal.focus_audio_mode = r.focus_audio_mode
end

function M:get_cache()
	local r = self.results
	return {
		s_stop = r.s_stop,
		clock_unit = r.clock_unit,
		focus_slot = r.focus_slot,
		focus_m_max = r.focus_m_max,
		focus_mult_ok = r.focus_mult_ok,
		focus_pin_mode = r.focus_pin_mode,
		focus_deactivate_mode = r.focus_deactivate_mode,
		focus_audio_mode = r.focus_audio_mode,
		quat_order = r.quat_order,
		rot_is_deg = r.rot_is_deg,
		heading_is_deg = r.heading_is_deg,
		rotvel_is_angular = r.rotvel_is_angular,
		col_disable_arg = r.col_disable_arg,
		vel_set_mode = r.vel_set_mode,
		use_world_stream = r.use_world_stream,
		probe_done = r.probe_done,
		probe_build = r.probe_build,
	}
end

-- Non-destructive runtime M_max check (safe on ped/character switch or upgrade).
function M:recalibrate_m_max(ped: any): number
	if not natives.valid_entity(ped) then
		return natives.cal.focus_m_max
	end
	local slot = natives.cal.focus_slot
	local ok, amt = natives.safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, slot)
	if ok and is_finite(amt) and amt > 0.0 then
		if amt > natives.cal.focus_m_max + 0.05 then
			natives.cal.focus_m_max = amt
			self.results.focus_m_max = amt
			log_probe(self, string.format("recalibrate_m_max slot=%d new_m_max=%.3f", slot, amt))
		end
	end
	return natives.cal.focus_m_max
end

-- ---- Stage 1: Clock granularity (~1.0 s) -----------------------------------------------

local function step_clock(self: any, dt: number)
	local st = self._clock
	st.elapsed += dt
	st.samples += 1

	local p = read_perf_ms()
	local dp = p - st.last_perf
	if dp > 0.0 and dp < st.min_perf then
		st.min_perf = dp
	end
	st.last_perf = p

	local u = read_uptime_ms()
	if u ~= nil and st.last_up ~= nil then
		local du = u - st.last_up
		if du > 0.0 and du < st.min_up then
			st.min_up = du
		end
	end
	st.last_up = u

	if st.elapsed >= 1.0 and st.samples >= 5 then
		local min_p = if st.min_perf < math.huge then st.min_perf else -1
		local min_u = if st.min_up < math.huge then st.min_up else -1
		local unit = if min_p > 0.0 and min_p < 0.5 then "us" else "ms"
		self.results.clock_unit = unit
		self.results.clock_min_perf_ms = min_p
		self.results.clock_min_uptime_ms = min_u
		log_probe(
			self,
			string.format("stage1/clock unit=%s min_perf_dt=%.4fms min_uptime_dt=%.2fms samples=%d", unit, min_p, min_u, st.samples)
		)
		self._clock = nil
		self.state = "time_scale"
		self.stage_idx = 2
	end
end

-- ---- Stage 2: SET_TIME_SCALE safety probe (>= 5.0 s) -----------------------------------

local function init_ts_candidate(self: any, cand_idx: number, ent: any)
	local cand = TS_CANDIDATES[cand_idx]
	local _, fc0 = natives.get_frame_count()
	local ok_p, px, py, pz = natives.get_coords(ent, true)
	local ok_c, crx, cry, crz = natives.get_cam_rot(2)
	local w_veh = nil
	local w_ok, wx, wy, wz = false, 0, 0, 0
	if ok_p then
		local vok, vh = natives.safe_call(H.GET_CLOSEST_VEHICLE, "v3,f32,u32,i32->h", px, py, pz, 40.0, 0, 70)
		if vok and natives.valid_entity(vh) and vh ~= ent then
			w_veh = vh
			w_ok, wx, wy, wz = natives.get_coords(vh, false)
		end
	end
	self._ts = {
		cand_idx = cand_idx,
		cand = cand,
		elapsed = 0.0,
		fc0 = fc0,
		fc_last = fc0,
		nan_count = 0,
		has_p0 = ok_p,
		p0x = px,
		p0y = py,
		p0z = pz,
		max_ent_drift = 0.0,
		has_c0 = ok_c,
		c0x = crx,
		c0y = cry,
		c0z = crz,
		max_cam_delta = 0.0,
		w_veh = w_veh,
		has_w0 = w_ok,
		w0x = wx,
		w0y = wy,
		w0z = wz,
		max_world_drift = 0.0,
		echo = 1.0,
	}
	self._dirty_ts = true
	natives.set_time_scale(cand)
end

local function step_time_scale(self: any, dt: number, ent: any)
	if self._ts == nil then
		init_ts_candidate(self, 1, ent)
		return
	end
	local st = self._ts
	st.elapsed += dt
	self._dirty_ts = true
	natives.set_time_scale(st.cand)

	local ok_e, echo = natives.get_script_time_scale()
	if ok_e then
		st.echo = echo
	end

	local ok_fc, fc = natives.get_frame_count()
	if ok_fc and fc > st.fc_last then
		st.fc_last = fc
	end

	local bad = false
	if ent ~= nil and natives.valid_entity(ent) then
		local ok_p, px, py, pz = natives.safe_call(H.GET_ENTITY_COORDS, "h,b->v3", ent, true)
		if ok_p then
			if not (is_finite(px) and is_finite(py) and is_finite(pz)) then
				bad = true
			elseif st.has_p0 then
				local d = vec_dist(px, py, pz, st.p0x, st.p0y, st.p0z)
				if d > st.max_ent_drift then
					st.max_ent_drift = d
				end
			end
		end
		local ok_v, vx, vy, vz = natives.safe_call(H.GET_ENTITY_SPEED_VECTOR, "h,b->v3", ent, false)
		if ok_v and not (is_finite(vx) and is_finite(vy) and is_finite(vz)) then
			bad = true
		end
	end

	local ok_cc, ccx, ccy, ccz = natives.safe_call(H.GET_GAMEPLAY_CAM_COORD, "->v3")
	if ok_cc and not (is_finite(ccx) and is_finite(ccy) and is_finite(ccz)) then
		bad = true
	end
	local ok_cr, crx, cry, crz = natives.safe_call(H.GET_GAMEPLAY_CAM_ROT, "i32->v3", 2)
	if ok_cr then
		if not (is_finite(crx) and is_finite(cry) and is_finite(crz)) then
			bad = true
		elseif st.has_c0 then
			local dc = math.abs(crx - st.c0x) + math.abs(cry - st.c0y) + math.abs(crz - st.c0z)
			if dc > st.max_cam_delta then
				st.max_cam_delta = dc
			end
		end
	end

	if st.has_w0 and st.w_veh ~= nil and natives.valid_entity(st.w_veh) then
		local wok, wx, wy, wz = natives.get_coords(st.w_veh, false)
		if wok then
			local dw = vec_dist(wx, wy, wz, st.w0x, st.w0y, st.w0z)
			if dw > st.max_world_drift then
				st.max_world_drift = dw
			end
		end
	end

	if bad then
		st.nan_count += 1
	end

	local frames_adv = st.fc_last - st.fc0
	local stalled = (st.elapsed >= 1.5 and frames_adv <= 0)
	if bad or stalled then
		natives.set_time_scale(1.0)
		self._dirty_ts = false
		self.results.ts_nan_count += st.nan_count
		log_probe(
			self,
			string.format(
				"stage2/time_scale cand=%.4g FAILED bad=%s stalled=%s elapsed=%.2fs frames=%d",
				st.cand,
				tostring(bad),
				tostring(stalled),
				st.elapsed,
				frames_adv
			)
		)
		if st.cand_idx < #TS_CANDIDATES then
			init_ts_candidate(self, st.cand_idx + 1, ent)
		else
			self.results.s_stop = TS_CANDIDATES[#TS_CANDIDATES]
			self._ts = nil
			self.state = "kinematics"
			self.stage_idx = 3
		end
		return
	end

	if st.elapsed >= self.ts_hold_s then
		natives.set_time_scale(1.0)
		self._dirty_ts = false
		self.results.s_stop = st.cand
		self.results.ts_frames_advanced = frames_adv
		self.results.ts_max_cam_delta = st.max_cam_delta
		self.results.ts_max_ent_drift_m = st.max_ent_drift
		self.results.ts_max_world_drift_m = st.max_world_drift
		self.results.ts_echo = st.echo
		log_probe(
			self,
			string.format(
				"stage2/time_scale OK s_stop=%.4g echo=%.4g frames=%d cam_d=%.3f ent_drift=%.4fm world_drift=%.4fm elapsed=%.2fs",
				st.cand,
				st.echo,
				frames_adv,
				st.max_cam_delta,
				st.max_ent_drift,
				st.max_world_drift,
				st.elapsed
			)
		)
		self._ts = nil
		self.state = "kinematics"
		self.stage_idx = 3
	end
end

-- ---- Stage 3: Kinematics & unit detection ----------------------------------------------

local function step_kinematics(self: any, ent: any)
	if ent == nil or not natives.valid_entity(ent) then
		log_probe(self, "stage3/kinematics SKIPPED (no valid entity)")
		self.state = "focus"
		self.stage_idx = 4
		return
	end

	local ok_spd, spd = natives.get_speed(ent)
	local ok_sv, vx, vy, vz = natives.get_speed_vector(ent, false)
	local sv_mag = if ok_sv then math.sqrt(vx * vx + vy * vy + vz * vz) else -1
	local ok_rv, wx, wy, wz = natives.get_rot_velocity(ent)
	local rv_mag = if ok_rv then math.sqrt(wx * wx + wy * wy + wz * wz) else -1
	local ok_fwd = natives.get_forward_vector(ent)
	self.results.fwd_ok = ok_fwd

	if ok_rv and ok_sv and sv_mag > 1.0 then
		local diff_lin = math.sqrt((wx - vx) ^ 2 + (wy - vy) ^ 2 + (wz - vz) ^ 2)
		if diff_lin < 0.25 then
			self.results.rotvel_is_angular = false
			self.results.rotvel_note = "matches_linear_vel"
		else
			self.results.rotvel_is_angular = true
			self.results.rotvel_note = "distinct_from_linear"
		end
	else
		self.results.rotvel_is_angular = true
		self.results.rotvel_note = "ambiguous_stationary"
	end

	local ok_h, hdg = natives.get_heading(ent)
	local ok_r, rx, ry, rz = natives.get_rotation(ent, 2)
	local ok_ch, ch = natives.get_cam_rel_heading()
	local ok_cp, cp = natives.get_cam_rel_pitch()
	self.results.cam_rel_h_sample = if ok_ch then ch else 0
	self.results.cam_rel_p_sample = if ok_cp then cp else 0

	local hdg_deg = ok_h and math.abs(hdg) > (TWO_PI + 0.05)
	local rot_deg = ok_r and (math.abs(rx) > (TWO_PI + 0.05) or math.abs(ry) > (TWO_PI + 0.05) or math.abs(rz) > (TWO_PI + 0.05))
	local cam_deg = (ok_ch and math.abs(ch) > (TWO_PI + 0.05)) or (ok_cp and math.abs(cp) > (math.pi + 0.05))

	local ok_q, q0, q1, q2, q3 = natives.get_quat_raw_slots(ent)
	local quat_order = natives.cal.quat_order
	local best_err = -1
	if ok_q and ok_r then
		local e2q = if self.math3d ~= nil and type(self.math3d.euler_to_quat) == "function"
			then self.math3d.euler_to_quat
			else euler_to_quat_local
		local rx_rad, ry_rad, rz_rad = rx, ry, rz
		local qrx, qry, qrz, qrw = e2q(rx_rad, ry_rad, rz_rad, false)
		local qdx, qdy, qdz, qdw = e2q(rx_rad, ry_rad, rz_rad, true)
		local e_xyzw_rad = quat_err_deg(q0, q1, q2, q3, qrx, qry, qrz, qrw)
		local e_wxyz_rad = quat_err_deg(q1, q2, q3, q0, qrx, qry, qrz, qrw)
		local e_xyzw_deg = quat_err_deg(q0, q1, q2, q3, qdx, qdy, qdz, qdw)
		local e_wxyz_deg = quat_err_deg(q1, q2, q3, q0, qdx, qdy, qdz, qdw)
		best_err = e_xyzw_rad
		quat_order = "xyzw"
		local rot_guess_deg = rot_deg
		if e_wxyz_rad < best_err then
			best_err = e_wxyz_rad
			quat_order = "wxyz"
			rot_guess_deg = false
		end
		if e_xyzw_deg < best_err then
			best_err = e_xyzw_deg
			quat_order = "xyzw"
			rot_guess_deg = true
		end
		if e_wxyz_deg < best_err then
			best_err = e_wxyz_deg
			quat_order = "wxyz"
			rot_guess_deg = true
		end
		if best_err < 15.0 then
			rot_deg = rot_guess_deg
			if rot_guess_deg then
				hdg_deg = true
			end
		end
		self.results.quat_order = quat_order
		self.results.quat_err_deg = best_err
	end
	if cam_deg and not rot_deg then
		-- Log cam degree hint separately without forcing entity rot unit blindly.
		log_probe(self, string.format("stage3/cam_units likely_deg rel_h=%.3f rel_p=%.3f", self.results.cam_rel_h_sample, self.results.cam_rel_p_sample))
	end
	self.results.rot_is_deg = rot_deg
	self.results.heading_is_deg = hdg_deg

	-- Safe collision-enabled check (never leaves player collision disabled on a frame hiccup).
	self.results.col_disable_arg = false
	local ok_col = natives.safe_call(H.SET_ENTITY_COMPLETELY_DISABLE_COLLISION, "h,b,b->", ent, true, true)

	log_probe(
		self,
		string.format(
			"stage3/kinematics spd=%.2f sv=%.2f rv=%.2f(%s) quat=%s(err=%.2fdeg) rot_deg=%s hdg_deg=%s fwd_ok=%s col_ok=%s",
			if ok_spd then spd else -1,
			sv_mag,
			rv_mag,
			self.results.rotvel_note,
			self.results.quat_order,
			best_err,
			tostring(rot_deg),
			tostring(hdg_deg),
			tostring(ok_fwd),
			tostring(ok_col)
		)
	)
	self.state = "focus"
	self.stage_idx = 4
end

-- ---- Stage 4: Focus calibration & single-pass FX/audio check ---------------------------

local function finish_probe(self: any, _ped: any?)
	restore_dirty(self)
	self.results.probe_done = true
	self.results.probe_build = self.build_id
	self._foc = nil
	self.running = false
	self.state = "done"
	self:apply_to(natives.cal)
	local r = self.results
	log_probe(
		self,
		string.format(
			"done build=%d s_stop=%.4g unit=%s slot=%d m_max=%.2f pin=%s mult_ok=%s deact=%s quat=%s rot_deg=%s rv_ang=%s",
			r.probe_build,
			r.s_stop,
			r.clock_unit,
			r.focus_slot,
			r.focus_m_max,
			r.focus_pin_mode,
			tostring(r.focus_mult_ok),
			r.focus_deactivate_mode,
			r.quat_order,
			tostring(r.rot_is_deg),
			tostring(r.rotvel_is_angular)
		)
	)
	if self.on_complete ~= nil then
		pcall(self.on_complete, r)
	end
end

local function step_focus(self: any, dt: number)
	local ped = natives.player_ped()
	if ped == nil or not natives.valid_entity(ped) then
		log_probe(self, "stage4/focus SKIPPED (no valid player ped)")
		finish_probe(self, nil)
		return
	end

	if self._foc == nil then
		local chosen = 0
		local found_en = false
		local slots = { 0, 1, -1 }
		for _, s in slots do
			local ok_e, en = natives.safe_call(H.IS_SPECIAL_ABILITY_ENABLED, "h,i32->b", ped, s)
			local ok_a, act = natives.safe_call(H.IS_SPECIAL_ABILITY_ACTIVE, "h,i32->b", ped, s)
			log_probe(self, string.format("stage4/slot=%d enabled=%s(%s) active=%s(%s)", s, tostring(en), tostring(ok_e), tostring(act), tostring(ok_a)))
			if s >= 0 and ok_e and en == true and not found_en then
				chosen = s
				found_en = true
			end
		end
		local ok_d, delay = natives.safe_call(H.GET_DEADEYE_DEPLETION_DELAY, "->i32")
		self.results.depletion_delay = if ok_d and is_finite(delay) then delay else -1
		local ok_tc, tc_base = natives.safe_call(H.GET_TIMECYCLE_MODIFIER_INDEX, "->i32")
		self.results.tc_idx_base = if ok_tc and is_finite(tc_base) then tc_base else -1
		local ok_m, baseline = natives.safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, chosen)
		self.results.focus_slot = chosen
		self._foc = {
			sub = "m_max_write",
			ped = ped,
			slot = chosen,
			baseline = if ok_m and is_finite(baseline) then baseline else 1.0,
			restore_meter = ok_m and is_finite(baseline),
			elapsed = 0.0,
			mult_start = 0.0,
			ticks = 0,
		}
		return
	end

	local st = self._foc
	st.elapsed += dt
	st.ticks += 1

	if st.sub == "m_max_write" then
		natives.safe_call(H.SET_SPECIAL_ABILITY_METER, "h,i32,f32->", ped, st.slot, 999.0)
		st.sub = "m_max_read"
		st.elapsed = 0.0
	elseif st.sub == "m_max_read" then
		local ok_m, read_back = natives.safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, st.slot)
		if ok_m and is_finite(read_back) and read_back > 0.0 then
			if read_back >= 500.0 then
				-- Unclamped native setter: keep baseline or sensible 100.0 unless prior > 1.5
				self.results.focus_m_max = if st.baseline > 1.5 then st.baseline else 100.0
				self.results.focus_pin_mode = "meter"
			elseif read_back > st.baseline + 0.01 or read_back >= 0.99 then
				self.results.focus_m_max = read_back
				self.results.focus_pin_mode = "meter"
			else
				-- Setter ignored; try VI_CHARGE_SPECIAL_ABILITY
				natives.safe_call(H.VI_CHARGE_SPECIAL_ABILITY, "h,i32,f32,b,b->", ped, st.slot, 100.0, false, false)
				self.results.focus_pin_mode = "charge"
				self.results.focus_m_max = if st.baseline > 1.5 then st.baseline else 100.0
			end
		end
		log_probe(self, string.format("stage4/m_max baseline=%.3f read_back=%.3f mode=%s m_max=%.3f", st.baseline, if ok_m then read_back else -1, self.results.focus_pin_mode, self.results.focus_m_max))
		-- Activate Focus and test multiplier + single-pass FX/audio check
		local ok_act = natives.safe_call(H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, st.slot)
		natives.safe_call(H.SET_SPECIAL_ABILITY_MULTIPLIER, "f32->", 0.0)
		self._dirty_mult = true
		local _, m0 = natives.safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, st.slot)
		st.mult_start = if is_finite(m0) then m0 else self.results.focus_m_max
		if ok_act and natives.valid_entity(ped) then
			natives.safe_call(H.CLEAR_INTERACTIVE_FOCUS, "i32->", st.slot)
			natives.safe_call(H.SET_DEAD_EYE_AURA_BY_HASH, "h,i32,u32->", ped, st.slot, 0)
			natives.safe_call(H.ANIMPOSTFX_STOP_ALL, "->")
			natives.safe_call(H.CLEAR_TIMECYCLE_MODIFIER, "->")
			-- One-shot audio slowmo deactivate diagnostic (never per-frame 0..15!).
			local ok_aud = natives.safe_call(H.DEACTIVATE_AUDIO_SLOWMO_MODE, "i32->", 0)
			log_probe(self, string.format("stage4/fx_audio_check slot=%d aud0_ok=%s", st.slot, tostring(ok_aud)))
		end
		st.sub = "mult_check"
		st.elapsed = 0.0
	elseif st.sub == "mult_check" then
		if st.elapsed >= 0.5 then
			local ok_m, m1 = natives.safe_call(H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, st.slot)
			local ok_tc, tc_foc = natives.safe_call(H.GET_TIMECYCLE_MODIFIER_INDEX, "->i32")
			self.results.tc_idx_focus = if ok_tc and is_finite(tc_foc) then tc_foc else -1
			local drift = if ok_m and is_finite(m1) then math.abs(m1 - st.mult_start) else 999
			self.results.focus_mult_ok = (ok_m and drift < 0.005 * self.results.focus_m_max)
			natives.safe_call(H.RESET_SPECIAL_ABILITY_MULTIPLIER, "->")
			self._dirty_mult = false
			-- Probe clean deactivate: SPECIAL_ABILITY_SET_DISABLED(true)
			self._dirty_disabled_ped = ped
			self._dirty_disabled_slot = st.slot
			natives.safe_call(H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, st.slot, true)
			st.sub = "deact_check"
			st.elapsed = 0.0
			st.ticks = 0
		end
	elseif st.sub == "deact_check" then
		if st.ticks >= 2 then
			local ok_a, act = natives.safe_call(H.IS_SPECIAL_ABILITY_ACTIVE, "h,i32->b", ped, st.slot)
			natives.safe_call(H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, st.slot, false)
			self._dirty_disabled_ped = nil
			if ok_a and act == false then
				self.results.focus_deactivate_mode = "disabled"
			else
				-- Test toggle deactivate
				natives.safe_call(H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, st.slot)
				st.sub = "deact_toggle_check"
				st.ticks = 0
				return
			end
			finish_probe(self, ped)
		end
	elseif st.sub == "deact_toggle_check" then
		if st.ticks >= 2 then
			local ok_a, act = natives.safe_call(H.IS_SPECIAL_ABILITY_ACTIVE, "h,i32->b", ped, st.slot)
			if ok_a and act == false then
				self.results.focus_deactivate_mode = "toggle"
			else
				self.results.focus_deactivate_mode = "reset"
				natives.safe_call(H.VI_RESET_SPECIAL_ABILITY, "h,i32->", ped, st.slot)
			end
			finish_probe(self, ped)
		end
	end
end

function M:tick(dt: number, ent: any, _is_veh: boolean?): boolean
	if not self.running then
		return false
	end
	if not is_finite(dt) or dt < 0.0 then
		dt = 0.0
	end
	local ok, err = pcall(function()
		if self.state == "clock" then
			step_clock(self, dt)
		elseif self.state == "time_scale" then
			step_time_scale(self, dt, ent)
		elseif self.state == "kinematics" then
			step_kinematics(self, ent)
		elseif self.state == "focus" then
			step_focus(self, dt)
		else
			self.running = false
		end
	end)
	if not ok then
		log_probe(self, "ERROR in stage=" .. self.state .. ": " .. tostring(err))
		self:abort("error")
		return false
	end
	return self.running
end

return M
