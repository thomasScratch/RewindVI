--!nonstrict
-- rewindvi_rewind.luau: BeamNG-style dual-stream rewind (T hold, [ / ] speed).
-- Zero per-tick heap allocations; omega_fd strictly from RAW unquantized quats
-- BEFORE s3 packing; i16 velocity codecs; World 4-factor identity guard +
-- clamp at world_oldest_t; exit restores +v/+w via safe_exit_vel (never hermite_vel).

local M = {}
local MAX_WORLD, MAX_MUTATED, MAX_TYRE_IDX = 16, 17, 7
local WORLD_SCAN_INTERVAL = 8
local GOLDEN_ANGLE = 2.399963229728653
local HDR_FROZEN_BOUND, HDR_BM_JUMP, HDR_DISCONT = 0x01, 0x02, 0x04
local ST_EXISTS, ST_IN_VEH, ST_RAGDOLL, ST_DISCONT, ST_VEL_OK, ST_QUAT_OK = 0x01, 0x02, 0x04, 0x08, 0x10, 0x20
local MODE_IN_VEH, MODE_RAGDOLL, MODE_WRECKED, MODE_DEAD = 0x01, 0x02, 0x04, 0x08
local band, bor, lshift = bit32.band, bit32.bor, bit32.lshift

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function make_ent()
	return { t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0, px = 0.0, py = 0.0, pz = 0.0, quat_s3 = 0, vx = 0, vy = 0, vz = 0, wx = 0, wy = 0, wz = 0, slot_tag = 0, slot_id = 0, slot_gen = 0, state_flags = 0 }
end

local function make_sparse()
	return { t_stamp = 0, segment_id = 0, slot_id = 0, ev_flags = 0, slot_gen = 0, mode_flags = 0, body_hp = 0.0, engine_hp = 0.0, ent_hp = 0, tyre_mask = 0, model_u32 = 0, clock_date_packed = 0, clock_h = 0, clock_m = 0, clock_s = 0, clock_day = 1, clock_mon = 0, clock_yr = 2026 }
end

function M.new(deps: any)
	local natives, math3d, clock, rb = deps.natives, deps.math3d, deps.clock, deps.ringbuf
	local cfg = deps.cfg or {}
	local H, cal = natives.H, natives.cal
	local speeds = cfg.rewind_speeds or { 0.5, 1.0, 2.0, 4.0 }
	local speed_idx = math.clamp(cfg.rewind_speed_idx or 2, 1, #speeds)

	local self = {
		active = false, t_cursor = 0, speed_idx = speed_idx,
		self_mover = nil, self_is_veh = false, self_model_u32 = 0,
		last_player_veh = nil, world_scan_angle = 0.0, world_scan_tick = 0,
		world_clamped_oldest = false, last_used_lerp = false, last_is_discont = false,
		last_self_sp_t = -1, last_self_sp_seg = -1, last_self_clk_t = -1, last_self_clk_seg = -1, last_self_tyre = -1,
	}

	local prev_self_valid, prev_self_t, prev_self_seg = false, 0, -1
	local prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw = 0.0, 0.0, 0.0, 1.0

	local prev_world = table.create(MAX_WORLD)
	local active_mutated = table.create(MAX_MUTATED)
	local world_exit_vel = table.create(MAX_WORLD)
	local world_e0, world_e1 = table.create(MAX_WORLD), table.create(MAX_WORLD)
	local slot_to_e0, slot_to_e1 = table.create(MAX_WORLD), table.create(MAX_WORLD)
	local w_last_sp_t, w_last_sp_seg, w_last_tyre = table.create(MAX_WORLD), table.create(MAX_WORLD), table.create(MAX_WORLD)
	local ws_valid, ws_model = table.create(MAX_WORLD), table.create(MAX_WORLD)
	for i = 1, MAX_WORLD do
		prev_world[i] = { valid = false, t_stamp = 0, seg_id = -1, gen = -1, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0 }
		world_exit_vel[i] = { valid = false, handle = nil, model_u32 = 0, gen = 0, vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0 }
		world_e0[i], world_e1[i] = make_ent(), make_ent()
		slot_to_e0[i], slot_to_e1[i] = 0, 0
		w_last_sp_t[i], w_last_sp_seg[i], w_last_tyre[i] = -1, -1, -1
		ws_valid[i], ws_model[i] = false, 0
	end
	for i = 1, MAX_MUTATED do
		active_mutated[i] = { active = false, handle = nil, model_u32 = 0, is_veh = false, col_off = false, grav_off = false, frozen = false }
	end
	self.active_mutated = active_mutated

	local s0, s1 = make_ent(), make_ent()
	local wh0 = { t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0, reserved = 0 }
	local wh1 = { t_stamp = 0, segment_id = 0, flags = 0, entity_count = 0, reserved = 0 }
	local self_sp, self_clk, world_sp = make_sparse(), make_sparse(), make_sparse()
	local brk_s, brk_w = {}, {}
	local out_state = {
		mover = nil, is_veh = false, model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0, heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0, clock_day = 1, clock_mon = 0, clock_yr = 2026,
		is_discont = false, used_lerp = false,
	}
	local anchor_zero_vel_state = {
		mover = nil, is_veh = false, model_u32 = 0,
		px = 0.0, py = 0.0, pz = 0.0, qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0, heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0, wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0, clock_day = 1, clock_mon = 0, clock_yr = 2026,
		is_discont = false, used_lerp = false,
	}
	self.out_state = out_state

	local function get_tps(override: number?): number
		if override and override > 0 then return override end
		if clock.ticks_per_sec and clock.ticks_per_sec > 0 then return clock.ticks_per_sec end
		return (cal.clock_unit == "us") and 1000000 or 1000
	end

	local function reset_prev_quats()
		prev_self_valid, prev_self_seg = false, -1
		for i = 1, MAX_WORLD do prev_world[i].valid, prev_world[i].seg_id = false, -1 end
	end

	local function reset_sparse_caches()
		self.last_self_sp_t, self.last_self_sp_seg = -1, -1
		self.last_self_clk_t, self.last_self_clk_seg, self.last_self_tyre = -1, -1, -1
		for i = 1, MAX_WORLD do w_last_sp_t[i], w_last_sp_seg[i], w_last_tyre[i] = -1, -1, -1 end
	end

	local function safe_restore_handle(h: any, model_u32: number, do_col: boolean, do_grav: boolean, do_unfreeze: boolean)
		pcall(function()
			if natives.valid_entity(h) then
				local ok_m, cm = natives.get_model(h)
				if (not ok_m) or model_u32 == 0 or cm == model_u32 then
					if do_col then natives.set_collision(h, true, true) end
					if do_grav then natives.set_vehicle_gravity(h, true) end
					if do_unfreeze then natives.freeze(h, false) end
				end
			end
		end)
	end

	local function restore_mut(m: any)
		if m.active and m.handle ~= nil then
			safe_restore_handle(m.handle, m.model_u32, m.col_off, m.grav_off and m.is_veh, m.frozen)
		end
		m.active, m.handle, m.model_u32, m.is_veh, m.col_off, m.grav_off, m.frozen = false, nil, 0, false, false, false, false
	end

	local function restore_all_mut()
		for i = 1, MAX_MUTATED do restore_mut(active_mutated[i]) end
	end

	local function ensure_mut(idx: number, h: any, model_u32: number, is_veh: boolean, want_frozen: boolean)
		local m = active_mutated[idx]
		if m.active and m.handle ~= h then restore_mut(m) end
		m.active, m.handle, m.model_u32, m.is_veh = true, h, model_u32, is_veh
		if not m.col_off then natives.set_collision(h, false, true); m.col_off = true end
		if is_veh and not m.grav_off then natives.set_vehicle_gravity(h, false); m.grav_off = true end
		if want_frozen ~= m.frozen then natives.freeze(h, want_frozen); m.frozen = want_frozen end
	end

	local function read_tyre_mask(veh: any): number
		local ok_any, any_burst = natives.safe_call(H.IS_VEHICLE_ANY_TYRE_BURST, "h->b", veh)
		if ok_any and any_burst == false then
			return 0
		end
		local mask = 0
		for w = 0, MAX_TYRE_IDX do
			local ok_t, burst = natives.safe_call(H.IS_VEHICLE_TYRE_BURST, "h,i32,b->b", veh, w, false)
			if ok_t and burst == true then mask = bor(mask, lshift(1, w)) end
		end
		return mask
	end

	local function apply_tyre_mask(veh: any, mask: number, prev_mask: number): number
		if mask == prev_mask then return prev_mask end
		for w = 0, MAX_TYRE_IDX do
			local bit = lshift(1, w)
			local want = band(mask, bit) ~= 0
			if prev_mask < 0 or ((band(prev_mask, bit) ~= 0) ~= want) then
				local ok_t, cur = natives.safe_call(H.IS_VEHICLE_TYRE_BURST, "h,i32,b->b", veh, w, false)
				if ok_t then
					if want and not cur then natives.safe_call(H.SET_VEHICLE_TYRE_BURST, "h,i32,b,f32->", veh, w, false, 1000.0)
					elseif (not want) and cur then natives.safe_call(H.SET_VEHICLE_TYRE_FIXED, "h,i32->", veh, w) end
				end
			end
		end
		return mask
	end

	local function apply_orient(ent: any, is_veh: boolean, qx: number, qy: number, qz: number, qw: number): number
		local rx, ry, rz = math3d.quat_to_euler(qx, qy, qz, qw, cal.rot_is_deg == true)
		if is_finite(rx) and is_finite(ry) and is_finite(rz) then natives.set_rotation(ent, rx, ry, rz, 2, true) end
		local hd = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		if not is_veh and is_finite(hd) then natives.set_heading(ent, hd) end
		return hd
	end

	local function apply_sparse(ent: any, is_veh: boolean, sp: any, last_tyre: number): number
		local cur_tyre = last_tyre
		if is_veh then
			local dead = natives.is_dead(ent)
			local ok_bh, cbh = natives.safe_call(H.GET_VEHICLE_BODY_HEALTH, "h->f32", ent)
			local ok_eh, ceh = natives.safe_call(H.GET_VEHICLE_ENGINE_HEALTH, "h->f32", ent)
			local wrecked = dead or (ok_eh and is_finite(ceh) and ceh <= 0.0) or (ok_bh and is_finite(cbh) and cbh <= 0.0)
			if wrecked and band(sp.mode_flags, MODE_WRECKED) == 0 then
				natives.safe_call(H.SET_VEHICLE_FIXED, "h->", ent)
				cur_tyre = -1
			end
			if is_finite(sp.body_hp) then natives.safe_call(H.SET_VEHICLE_BODY_HEALTH, "h,f32->", ent, sp.body_hp) end
			if is_finite(sp.engine_hp) then natives.safe_call(H.SET_VEHICLE_ENGINE_HEALTH, "h,f32->", ent, sp.engine_hp) end
			cur_tyre = apply_tyre_mask(ent, sp.tyre_mask, cur_tyre)
		end
		if sp.ent_hp > 0 or band(sp.mode_flags, MODE_DEAD) ~= 0 then
			natives.set_health(ent, sp.ent_hp, nil, false, false)
		end
		return cur_tyre
	end

	local function read_veh_vitals(veh: any): (number, number, number, boolean)
		local ok_bh, bh = natives.safe_call(H.GET_VEHICLE_BODY_HEALTH, "h->f32", veh)
		local ok_eh, eh = natives.safe_call(H.GET_VEHICLE_ENGINE_HEALTH, "h->f32", veh)
		return (ok_bh and is_finite(bh)) and bh or 0.0, (ok_eh and is_finite(eh)) and eh or 0.0, read_tyre_mask(veh), natives.is_dead(veh)
	end

	local function resolve_max_world(): number
		if not (cfg.world_stream_enabled and cal.use_world_stream ~= false) then
			return 0
		end
		local raw = (cfg.world_max_entities ~= nil and is_finite(cfg.world_max_entities)) and math.floor(cfg.world_max_entities) or MAX_WORLD
		if raw <= 0 then return 0 end
		return (raw > MAX_WORLD) and MAX_WORLD or raw
	end

	local function try_acquire_world(h: any, mover: any, t_stamp: number, max_w: number)
		if max_w <= 0 or h == nil or h == mover then return end
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			if ws and ws.active and ws.handle == h then
				ws.last_seen_t = t_stamp
				return
			end
		end
		if not natives.valid_entity(h) then return end
		local ok_m, mod = natives.get_model(h)
		if not ok_m or mod == 0 then return end
		local sid = rb:world_acquire(h, mod, t_stamp, max_w)
		if sid and sid >= 1 and sid <= max_w then
			local ws = rb.world_slots[sid]
			if ws then
				ws_valid[sid], ws_model[sid] = true, mod
				if prev_world[sid].gen ~= ws.gen then prev_world[sid].valid, prev_world[sid].gen = false, ws.gen end
			end
		end
	end

	local function update_world_discovery(mover: any, is_veh: boolean, px: number, py: number, pz: number, t_stamp: number, max_w: number)
		for i = max_w + 1, MAX_WORLD do
			local ws = rb.world_slots[i]
			ws_valid[i], ws_model[i] = false, 0
			if ws and ws.active then
				rb:world_release(i)
				prev_world[i].valid = false
			end
		end
		if is_veh then self.last_player_veh = mover elseif self.last_player_veh ~= nil then try_acquire_world(self.last_player_veh, mover, t_stamp, max_w) end
		for i = 1, max_w do
			local ws = rb.world_slots[i]
			ws_valid[i], ws_model[i] = false, 0
			if ws and ws.active then
				local ok = ws.handle ~= nil and ws.handle ~= mover and natives.valid_entity(ws.handle)
				local cm = 0
				if ok then
					local ok_m, m_val = natives.get_model(ws.handle)
					if not ok_m or m_val ~= ws.model_u32 then ok = false else cm = m_val end
				end
				if ok then
					ws_valid[i], ws_model[i] = true, cm
				else
					rb:world_release(i); prev_world[i].valid = false
				end
			end
		end
		self.world_scan_tick += 1
		-- Throttle sphere scans to ~3-4 Hz (every WORLD_SCAN_INTERVAL ticks; runs immediately on tick 1).
		if (self.world_scan_tick % WORLD_SCAN_INTERVAL) ~= 1 then
			return
		end
		local radius = is_finite(cfg.world_scan_radius) and cfg.world_scan_radius or 85.0
		local ok_c, hc = natives.safe_call(H.GET_CLOSEST_VEHICLE, "v3,f32,u32,i32->h", px, py, pz, radius, 0, 70)
		if ok_c then try_acquire_world(hc, mover, t_stamp, max_w) end
		self.world_scan_angle = (self.world_scan_angle + GOLDEN_ANGLE) % (math.pi * 2.0)
		local sr = radius * (0.25 + 0.55 * ((self.world_scan_tick % 5) / 4.0))
		local ok_r1, hr1 = natives.safe_call(H.GET_RANDOM_VEHICLE_IN_SPHERE, "v3,f32,u64,i32->h", px + math.cos(self.world_scan_angle) * sr, py + math.sin(self.world_scan_angle) * sr, pz, radius * 0.65, 0, 70)
		if ok_r1 then try_acquire_world(hr1, mover, t_stamp, max_w) end
		local ok_r2, hr2 = natives.safe_call(H.GET_RANDOM_VEHICLE_IN_SPHERE, "v3,f32,u64,i32->h", px, py, pz, radius, 0, 70)
		if ok_r2 then try_acquire_world(hr2, mover, t_stamp, max_w) end
	end

	local function compute_angvel(ent: any, p_ok: boolean, p_t: number, p_seg: number, p_gen: number, gen: number, pqx: number, pqy: number, pqz: number, pqw: number, qx: number, qy: number, qz: number, qw: number, t_stamp: number, seg: number, discont: boolean, dt: number, tps: number): (number, number, number)
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(ent)
			return ok_w and rwx or 0.0, ok_w and rwy or 0.0, ok_w and rwz or 0.0
		end
		if p_ok and p_gen == gen and p_seg == seg and (not discont) and dt > 1e-4 then
			local h_s = dt
			local diff_t = clock.u32_diff(t_stamp, p_t)
			if diff_t > 0 then
				local dt_u = diff_t / tps
				if dt_u > 1e-4 and dt_u <= 0.250 then h_s = dt_u end
			end
			-- Strictly raw unquantized quats BEFORE quat_pack_s3!
			return math3d.omega_fd(pqx, pqy, pqz, pqw, qx, qy, qz, qw, h_s)
		end
		return 0.0, 0.0, 0.0
	end

	local function interp_pair(a: any, b: any, u: number, h_s: number, same_seg: boolean, is_jump: boolean, is_disc: boolean)
		local v0x, v0y, v0z = math3d.unpack_vel_i16(a.vx), math3d.unpack_vel_i16(a.vy), math3d.unpack_vel_i16(a.vz)
		local v1x, v1y, v1z = math3d.unpack_vel_i16(b.vx), math3d.unpack_vel_i16(b.vy), math3d.unpack_vel_i16(b.vz)
		local w0x, w0y, w0z = math3d.unpack_angvel_i16(a.wx), math3d.unpack_angvel_i16(a.wy), math3d.unpack_angvel_i16(a.wz)
		local w1x, w1y, w1z = math3d.unpack_angvel_i16(b.wx), math3d.unpack_angvel_i16(b.wy), math3d.unpack_angvel_i16(b.wz)
		local px, py, pz, used_lerp
		if is_jump then
			if u < 0.5 then px, py, pz = a.px, a.py, a.pz else px, py, pz = b.px, b.py, b.pz end
			used_lerp = true
		elseif is_disc then
			px, py, pz = math3d.vec3_lerp(a.px, a.py, a.pz, b.px, b.py, b.pz, u)
			used_lerp = true
		else
			px, py, pz, used_lerp = math3d.hermite_clamped_v3(a.px, a.py, a.pz, v0x, v0y, v0z, b.px, b.py, b.pz, v1x, v1y, v1z, h_s, u)
		end
		local q0x, q0y, q0z, q0w = math3d.quat_unpack_s3(a.quat_s3)
		local q1x, q1y, q1z, q1w = math3d.quat_unpack_s3(b.quat_s3)
		local qx, qy, qz, qw
		if not same_seg then
			if u < 0.5 then qx, qy, qz, qw = q0x, q0y, q0z, q0w else qx, qy, qz, qw = q1x, q1y, q1z, q1w end
		else
			qx, qy, qz, qw = math3d.quat_slerp(q0x, q0y, q0z, q0w, q1x, q1y, q1z, q1w, u)
		end
		-- Safe exit momentum: NEVER hermite_vel! Snap on discontinuity OR Hermite crash-guard fallback
		-- (prevents naive lerp(40, -3, 0.5) = +18.5 m/s straight into a wall!).
		local snap_vel = is_disc or (used_lerp == true)
		local vx, vy, vz = math3d.safe_exit_vel(v0x, v0y, v0z, v1x, v1y, v1z, u, snap_vel)
		local wx, wy, wz = math3d.safe_exit_vel(w0x, w0y, w0z, w1x, w1y, w1z, u, snap_vel)
		return px, py, pz, qx, qy, qz, qw, vx, vy, vz, wx, wy, wz, used_lerp == true
	end

	function self:set_speed_idx(idx: number): number
		self.speed_idx = math.clamp(idx, 1, #speeds)
		return speeds[self.speed_idx]
	end
	function self:step_speed(delta: number): number return self:set_speed_idx(self.speed_idx + delta) end
	function self:get_speed_idx(): number return self.speed_idx end
	function self:get_speed_mult(): number return speeds[self.speed_idx] end
	function self:get_cursor_age_s(ticks_per_sec: number?): number
		if not self.active then return 0.0 end
		local newest = rb:self_newest_t()
		if newest == nil then return 0.0 end
		local age = clock.u32_diff(newest, self.t_cursor)
		return (age > 0) and (age / get_tps(ticks_per_sec)) or 0.0
	end

	function self:record_tick(t_stamp: number, dt: number, segment_id: number, ped: any, mover: any, is_veh: boolean, discont: boolean, bm_jump: boolean, frozen_bound: boolean?): boolean
		if self.active or not natives.valid_entity(mover) then
			if not self.active then prev_self_valid = false end
			return false
		end
		local ok_p, px, py, pz = natives.get_coords(mover, true)
		if not ok_p then prev_self_valid = false; return false end

		local tps = get_tps(nil)
		local qx, qy, qz, qw, q_ok = natives.get_quat_safe(mover, math3d)
		qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)
		local v_ok, vx, vy, vz = natives.get_speed_vector(mover, false)
		if not v_ok then vx, vy, vz = 0.0, 0.0, 0.0 end
		local wx, wy, wz = compute_angvel(mover, prev_self_valid, prev_self_t, prev_self_seg, 0, 0, prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw, qx, qy, qz, qw, t_stamp, segment_id, discont, dt, tps)
		prev_self_valid, prev_self_t, prev_self_seg = true, t_stamp, segment_id
		prev_self_qx, prev_self_qy, prev_self_qz, prev_self_qw = qx, qy, qz, qw

		local is_ragdoll = (not is_veh) and ped ~= nil and natives.is_ped_ragdoll(ped)
		local hdr_flags = (frozen_bound and HDR_FROZEN_BOUND or 0) + (bm_jump and HDR_BM_JUMP or 0) + (discont and HDR_DISCONT or 0)
		local st_flags = ST_EXISTS + (is_veh and ST_IN_VEH or 0) + (is_ragdoll and ST_RAGDOLL or 0) + (discont and ST_DISCONT or 0) + (v_ok and ST_VEL_OK or 0) + (q_ok and ST_QUAT_OK or 0)
		rb:push_self(t_stamp, segment_id, hdr_flags, px, py, pz, math3d.quat_pack_s3(qx, qy, qz, qw), math3d.pack_vel_i16(vx), math3d.pack_vel_i16(vy), math3d.pack_vel_i16(vz), math3d.pack_angvel_i16(wx), math3d.pack_angvel_i16(wy), math3d.pack_angvel_i16(wz), st_flags, 0)

		local ok_m, model_u32 = natives.get_model(mover)
		local ok_eh, ent_hp = natives.get_health(mover)
		local body_hp, eng_hp, tyre_mask, veh_dead = 0.0, 0.0, 0, false
		if is_veh then body_hp, eng_hp, tyre_mask, veh_dead = read_veh_vitals(mover) end
		local is_dead = (ped ~= nil and natives.is_dead(ped)) or veh_dead
		local mode = (is_veh and MODE_IN_VEH or 0) + (is_ragdoll and MODE_RAGDOLL or 0) + ((is_veh and (is_dead or eng_hp <= 0.0 or body_hp <= 0.0)) and MODE_WRECKED or 0) + (is_dead and MODE_DEAD or 0)
		local ok_hms, ch, cm, cs = natives.get_clock_hms()
		local ok_dmy, cd, cmo, cy = natives.get_clock_dmy()
		if ok_hms and ok_dmy then
			rb:maybe_push_sparse(t_stamp, segment_id, 0, 0, mode, body_hp, eng_hp, ok_eh and ent_hp or 0, tyre_mask, ok_m and model_u32 or 0, ch, cm, cs, cd, cmo, cy)
		else
			rb:maybe_push_sparse(t_stamp, segment_id, 0, 0, mode, body_hp, eng_hp, ok_eh and ent_hp or 0, tyre_mask, ok_m and model_u32 or 0, nil, nil, nil, nil, nil, nil)
		end

		local max_w = resolve_max_world()
		if max_w > 0 then
			update_world_discovery(mover, is_veh, px, py, pz, t_stamp, max_w)
			rb:begin_world_tick(t_stamp, segment_id, hdr_flags)
			for sid = 1, max_w do
				local ws = rb.world_slots[sid]
				if ws and ws.active and ws_valid[sid] and ws.handle ~= nil and ws.handle ~= mover then
					local wh = ws.handle
					local wmodel = ws_model[sid]
					local ok_wp, wpx, wpy, wpz = natives.get_coords(wh, true)
					if ok_wp then
						local wqx, wqy, wqz, wqw, wq_ok = natives.get_quat_safe(wh, math3d)
						wqx, wqy, wqz, wqw = math3d.quat_normalize(wqx, wqy, wqz, wqw)
						local wv_ok, wvx, wvy, wvz = natives.get_speed_vector(wh, false)
						if not wv_ok then wvx, wvy, wvz = 0.0, 0.0, 0.0 end
						local pw = prev_world[sid]
						local wwx, wwy, wwz = compute_angvel(wh, pw.valid, pw.t_stamp, pw.seg_id, pw.gen, ws.gen, pw.qx, pw.qy, pw.qz, pw.qw, wqx, wqy, wqz, wqw, t_stamp, segment_id, discont, dt, tps)
						pw.valid, pw.t_stamp, pw.seg_id, pw.gen, pw.qx, pw.qy, pw.qz, pw.qw = true, t_stamp, segment_id, ws.gen, wqx, wqy, wqz, wqw
						local wst = ST_EXISTS + ST_IN_VEH + (discont and ST_DISCONT or 0) + (wv_ok and ST_VEL_OK or 0) + (wq_ok and ST_QUAT_OK or 0)
						rb:write_world_entity(sid, ws.gen, wpx, wpy, wpz, math3d.quat_pack_s3(wqx, wqy, wqz, wqw), math3d.pack_vel_i16(wvx), math3d.pack_vel_i16(wvy), math3d.pack_vel_i16(wvz), math3d.pack_angvel_i16(wwx), math3d.pack_angvel_i16(wwy), math3d.pack_angvel_i16(wwz), wst)
						local ok_weh, went_hp = natives.get_health(wh)
						local wbv, wev, wtyres, wdead = read_veh_vitals(wh)
						local wmode = MODE_IN_VEH + ((wdead or wev <= 0.0 or wbv <= 0.0) and MODE_WRECKED or 0) + (wdead and MODE_DEAD or 0)
						rb:maybe_push_sparse(t_stamp, segment_id, sid, ws.gen, wmode, wbv, wev, ok_weh and went_hp or 0, wtyres, wmodel, nil, nil, nil, nil, nil, nil)
					end
				end
			end
			rb:commit_world_tick()
		end
		return true
	end

	function self:enter(_now_t_stamp: number, _seg_id: number, mover: any, is_veh: boolean): boolean
		local self_n = rb:counts()
		local newest_t = rb:self_newest_t()
		if self_n < 2 or newest_t == nil or not natives.valid_entity(mover) then return false end
		self.t_cursor, self.self_mover, self.self_is_veh = newest_t, mover, is_veh == true
		local ok_m, mod = natives.get_model(mover)
		self.self_model_u32 = ok_m and mod or 0
		self.world_clamped_oldest, self.last_used_lerp, self.last_is_discont = false, false, false
		reset_prev_quats(); reset_sparse_caches()

		local ok_p, px, py, pz = natives.get_coords(mover, true)
		local qx, qy, qz, qw = natives.get_quat_safe(mover, math3d)
		local ok_v, vx, vy, vz = natives.get_speed_vector(mover, false)
		local wx, wy, wz = 0.0, 0.0, 0.0
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(mover)
			if ok_w then wx, wy, wz = rwx, rwy, rwz end
		end
		local ok_hms, ch, cm, cs = natives.get_clock_hms()
		local ok_dmy, cd, cmo, cy = natives.get_clock_dmy()
		out_state.mover, out_state.is_veh, out_state.model_u32 = mover, self.self_is_veh, self.self_model_u32
		out_state.px, out_state.py, out_state.pz = ok_p and px or 0.0, ok_p and py or 0.0, ok_p and pz or 0.0
		out_state.qx, out_state.qy, out_state.qz, out_state.qw = math3d.quat_normalize(qx, qy, qz, qw)
		out_state.heading = math3d.heading_from_quat(out_state.qx, out_state.qy, out_state.qz, out_state.qw, cal.heading_is_deg == true)
		out_state.vx, out_state.vy, out_state.vz = ok_v and vx or 0.0, ok_v and vy or 0.0, ok_v and vz or 0.0
		out_state.wx, out_state.wy, out_state.wz = wx, wy, wz
		out_state.clock_valid = (ok_hms == true and ok_dmy == true)
		if out_state.clock_valid then
			out_state.clock_h, out_state.clock_m, out_state.clock_s = ch, cm, cs
			out_state.clock_day, out_state.clock_mon, out_state.clock_yr = cd, cmo, cy
		end
		out_state.is_discont, out_state.used_lerp = false, false

		-- Freeze on-foot ped during rewind so it doesn't fall between 20-34 Hz ticks with col_off=true.
		ensure_mut(1, mover, self.self_model_u32, self.self_is_veh, not self.self_is_veh)
		self.active = true
		return true
	end

	function self:tick(dt: number, speed_mult: number?, ticks_per_sec: number?): boolean
		if not self.active then return false end
		local self_n, world_n = rb:counts()
		local oldest_t, newest_t = rb:self_oldest_t(), rb:self_newest_t()
		if self_n < 2 or oldest_t == nil or newest_t == nil then return false end

		local tps = get_tps(ticks_per_sec)
		local t_new = clock.u32_sub_scaled(self.t_cursor, speed_mult or speeds[self.speed_idx], dt, tps)
		if clock.u32_diff(t_new, oldest_t) < 0 then t_new = oldest_t
		elseif clock.u32_diff(t_new, newest_t) > 0 then t_new = newest_t end
		self.t_cursor = t_new

		local ok_b, idx0, idx1, u = rb:find_self_bracket(t_new, brk_s)
		if not ok_b then return false end
		rb:read_self_slot(idx0, s0); rb:read_self_slot(idx1, s1)

		local same_seg = s0.segment_id == s1.segment_id
		local is_jump = (not same_seg) or (band(s1.flags, HDR_BM_JUMP) ~= 0)
		local h_diff = clock.u32_diff(s1.t_stamp, s0.t_stamp)
		local h_s = (h_diff > 0) and (h_diff / tps) or 0.0
		local is_disc = is_jump or band(s0.state_flags, ST_DISCONT) ~= 0 or band(s1.state_flags, ST_DISCONT) ~= 0 or band(s0.flags, HDR_DISCONT) ~= 0 or band(s1.flags, HDR_DISCONT) ~= 0 or h_s <= 0.0 or h_s > 0.250
		local px, py, pz, qx, qy, qz, qw, vx, vy, vz, wx, wy, wz, used_lerp = interp_pair(s0, s1, u, h_s, same_seg, is_jump, is_disc)
		self.last_used_lerp, self.last_is_discont = used_lerp, is_disc

		local mover = self.self_mover
		local heading = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		if mover ~= nil and natives.valid_entity(mover) then
			if self.self_model_u32 ~= 0 then
				local ok_m, cur_m = natives.get_model(mover)
				if ok_m and cur_m ~= self.self_model_u32 then
					return false
				end
			end
			ensure_mut(1, mover, self.self_model_u32, self.self_is_veh, not self.self_is_veh)
			natives.set_coords_no_offset(mover, px, py, pz, false, false, false, -1.0)
			heading = apply_orient(mover, self.self_is_veh, qx, qy, qz, qw)
			natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", mover, 0.0, 0.0, 0.0)
			local seg_use = (same_seg or clock.u32_diff(t_new, s1.t_stamp) >= 0) and s1.segment_id or s0.segment_id
			if rb:find_sparse_at_or_before(0, 0, seg_use, t_new, self_sp) then
				if self_sp.t_stamp ~= self.last_self_sp_t or self_sp.segment_id ~= self.last_self_sp_seg then
					self.last_self_tyre = apply_sparse(mover, self.self_is_veh, self_sp, self.last_self_tyre)
					self.last_self_sp_t, self.last_self_sp_seg = self_sp.t_stamp, self_sp.segment_id
				end
			end
			if rb:find_sparse_clock_at_or_before(seg_use, t_new, self_clk) then
				if self_clk.t_stamp ~= self.last_self_clk_t or self_clk.segment_id ~= self.last_self_clk_seg then
					natives.set_clock_date(self_clk.clock_day, self_clk.clock_mon, self_clk.clock_yr)
					natives.set_clock_time(self_clk.clock_h, self_clk.clock_m, self_clk.clock_s, false)
					out_state.clock_valid = true
					out_state.clock_h, out_state.clock_m, out_state.clock_s = self_clk.clock_h, self_clk.clock_m, self_clk.clock_s
					out_state.clock_day, out_state.clock_mon, out_state.clock_yr = self_clk.clock_day, self_clk.clock_mon, self_clk.clock_yr
					self.last_self_clk_t, self.last_self_clk_seg = self_clk.t_stamp, self_clk.segment_id
				end
			end
		end

		out_state.mover, out_state.is_veh, out_state.model_u32 = mover, self.self_is_veh, self.self_model_u32
		out_state.px, out_state.py, out_state.pz, out_state.qx, out_state.qy, out_state.qz, out_state.qw, out_state.heading = px, py, pz, qx, qy, qz, qw, heading
		out_state.vx, out_state.vy, out_state.vz, out_state.wx, out_state.wy, out_state.wz = vx, vy, vz, wx, wy, wz
		out_state.is_discont, out_state.used_lerp = is_disc, used_lerp

		local max_w = resolve_max_world()
		if max_w <= 0 then
			for sid = 1, MAX_WORLD do
				restore_mut(active_mutated[sid + 1])
				world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil
			end
		elseif world_n >= 2 then
			local w_oldest = rb:world_oldest_t()
			if w_oldest ~= nil then
				local clamp_old = clock.u32_diff(t_new, w_oldest) <= 0
				self.world_clamped_oldest = clamp_old
				local w_q = clamp_old and w_oldest or t_new
				local w_ok, wi0, wi1, wu = rb:find_world_bracket(w_q, brk_w)
				if w_ok then
					rb:read_world_header(wi0, wh0); rb:read_world_header(wi1, wh1)
					for s = 1, MAX_WORLD do slot_to_e0[s], slot_to_e1[s], world_exit_vel[s].valid = 0, 0, false end
					for k = 1, math.min(MAX_WORLD, wh0.entity_count) do
						rb:read_world_entity(wi0, k - 1, world_e0[k])
						local sid = world_e0[k].slot_id
						if sid >= 1 and sid <= MAX_WORLD then slot_to_e0[sid] = k end
					end
					for k = 1, math.min(MAX_WORLD, wh1.entity_count) do
						rb:read_world_entity(wi1, k - 1, world_e1[k])
						local sid = world_e1[k].slot_id
						if sid >= 1 and sid <= MAX_WORLD then slot_to_e1[sid] = k end
					end
					local w_same = wh0.segment_id == wh1.segment_id
					local w_jump = (not w_same) or (band(wh1.flags, HDR_BM_JUMP) ~= 0)
					local wh_d = clock.u32_diff(wh1.t_stamp, wh0.t_stamp)
					local wh_s = (wh_d > 0) and (wh_d / tps) or 0.0
					local w_hd = w_jump or band(wh0.flags, HDR_DISCONT) ~= 0 or band(wh1.flags, HDR_DISCONT) ~= 0 or wh_s <= 0.0 or wh_s > 0.250
					local w_seg = (w_same or clock.u32_diff(w_q, wh1.t_stamp) >= 0) and wh1.segment_id or wh0.segment_id
					for sid = 1, MAX_WORLD do
						local applied = false
						local k0 = (sid <= max_w) and slot_to_e0[sid] or 0
						if k0 ~= 0 then
							local e0 = world_e0[k0]
							local ws = rb:world_get(sid)
							if ws and ws.active and ws.gen == e0.slot_gen and ws.handle ~= nil and ws.handle ~= mover and natives.valid_entity(ws.handle) then
								local ok_wm, cur_wm = natives.get_model(ws.handle)
								if ok_wm and cur_wm == ws.model_u32 then
									local k1 = slot_to_e1[sid]
									local e1 = (k1 ~= 0) and world_e1[k1] or nil
									local wpx, wpy, wpz, wqx, wqy, wqz, wqw, wvx, wvy, wvz, wwx, wwy, wwz
									if (not clamp_old) and e1 ~= nil and e1.slot_gen == e0.slot_gen then
										local wd = w_hd or band(e0.state_flags, ST_DISCONT) ~= 0 or band(e1.state_flags, ST_DISCONT) ~= 0
										wpx, wpy, wpz, wqx, wqy, wqz, wqw, wvx, wvy, wvz, wwx, wwy, wwz = interp_pair(e0, e1, wu, wh_s, w_same, w_jump, wd)
									else
										wpx, wpy, wpz = e0.px, e0.py, e0.pz
										wqx, wqy, wqz, wqw = math3d.quat_unpack_s3(e0.quat_s3)
										wvx, wvy, wvz = math3d.unpack_vel_i16(e0.vx), math3d.unpack_vel_i16(e0.vy), math3d.unpack_vel_i16(e0.vz)
										wwx, wwy, wwz = math3d.unpack_angvel_i16(e0.wx), math3d.unpack_angvel_i16(e0.wy), math3d.unpack_angvel_i16(e0.wz)
									end
									ensure_mut(sid + 1, ws.handle, ws.model_u32, true, clamp_old)
									natives.set_coords_no_offset(ws.handle, wpx, wpy, wpz, false, false, false, -1.0)
									apply_orient(ws.handle, true, wqx, wqy, wqz, wqw)
									if not clamp_old then natives.safe_call(H.SET_ENTITY_VELOCITY, "h,v3->", ws.handle, 0.0, 0.0, 0.0) end
									if rb:find_sparse_at_or_before(sid, ws.gen, w_seg, w_q, world_sp) then
										if world_sp.t_stamp ~= w_last_sp_t[sid] or world_sp.segment_id ~= w_last_sp_seg[sid] then
											w_last_tyre[sid] = apply_sparse(ws.handle, true, world_sp, w_last_tyre[sid])
											w_last_sp_t[sid], w_last_sp_seg[sid] = world_sp.t_stamp, world_sp.segment_id
										end
									end
									local ev = world_exit_vel[sid]
									ev.valid, ev.handle, ev.model_u32, ev.gen = not clamp_old, ws.handle, ws.model_u32, ws.gen
									ev.vx, ev.vy, ev.vz, ev.wx, ev.wy, ev.wz = wvx, wvy, wvz, wwx, wwy, wwz
									applied = true
								end
							end
						end
						if not applied then
							restore_mut(active_mutated[sid + 1])
						end
					end
				end
			end
		end
		return true
	end

	-- preserve_velocity (optional): defaults to (cfg.preserve_velocity ~= false).
	-- Affects ONLY the player mover; world vehicles always keep their rewound velocity.
	function self:exit(stay_frozen: boolean, timestop_ref: any?, preserve_velocity: boolean?): (boolean, any)
		local keep_vel = if preserve_velocity ~= nil then preserve_velocity == true else (cfg.preserve_velocity ~= false)
		pcall(rb.truncate_after, rb, self.t_cursor)
		restore_all_mut()
		if stay_frozen and timestop_ref ~= nil then
			if timestop_ref.is_active and timestop_ref:is_active() and timestop_ref.refreeze_world then
				pcall(function() timestop_ref:refreeze_world() end)
			end
			local anchor_state = out_state
			if not keep_vel then
				anchor_zero_vel_state.mover = out_state.mover
				anchor_zero_vel_state.is_veh = out_state.is_veh
				anchor_zero_vel_state.model_u32 = out_state.model_u32
				anchor_zero_vel_state.px, anchor_zero_vel_state.py, anchor_zero_vel_state.pz = out_state.px, out_state.py, out_state.pz
				anchor_zero_vel_state.qx, anchor_zero_vel_state.qy, anchor_zero_vel_state.qz, anchor_zero_vel_state.qw = out_state.qx, out_state.qy, out_state.qz, out_state.qw
				anchor_zero_vel_state.heading = out_state.heading
				anchor_zero_vel_state.vx, anchor_zero_vel_state.vy, anchor_zero_vel_state.vz = 0.0, 0.0, 0.0
				anchor_zero_vel_state.wx, anchor_zero_vel_state.wy, anchor_zero_vel_state.wz = 0.0, 0.0, 0.0
				anchor_zero_vel_state.clock_valid = out_state.clock_valid
				anchor_zero_vel_state.clock_h, anchor_zero_vel_state.clock_m, anchor_zero_vel_state.clock_s = out_state.clock_h, out_state.clock_m, out_state.clock_s
				anchor_zero_vel_state.clock_day, anchor_zero_vel_state.clock_mon, anchor_zero_vel_state.clock_yr = out_state.clock_day, out_state.clock_mon, out_state.clock_yr
				anchor_zero_vel_state.is_discont, anchor_zero_vel_state.used_lerp = out_state.is_discont, out_state.used_lerp
				anchor_state = anchor_zero_vel_state
			end
			pcall(function() timestop_ref:update_anchor(anchor_state) end)
		else
			if self.self_mover ~= nil and natives.valid_entity(self.self_mover) then
				local ok_m, cm = natives.get_model(self.self_mover)
				if (not ok_m) or self.self_model_u32 == 0 or cm == self.self_model_u32 then
					if keep_vel then
						pcall(natives.set_mover_velocity, self.self_mover, self.self_is_veh, out_state.vx, out_state.vy, out_state.vz, out_state.wx, out_state.wy, out_state.wz)
					else
						pcall(natives.set_mover_velocity, self.self_mover, self.self_is_veh, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
					end
				end
			end
			for sid = 1, MAX_WORLD do
				local ev = world_exit_vel[sid]
				if ev.valid and ev.handle ~= nil and ev.handle ~= self.self_mover then
					pcall(function()
						if rb:world_match(sid, ev.gen, ev.model_u32, ev.handle) and natives.valid_entity(ev.handle) then
							local ok_wm, wm = natives.get_model(ev.handle)
							if ok_wm and wm == ev.model_u32 then
								natives.set_mover_velocity(ev.handle, true, ev.vx, ev.vy, ev.vz, ev.wx, ev.wy, ev.wz)
							end
						end
					end)
				end
				ev.valid, ev.handle = false, nil
			end
		end
		for sid = 1, MAX_WORLD do world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil end
		self.active, self.world_clamped_oldest = false, false
		reset_prev_quats(); reset_sparse_caches()
		return true, out_state
	end

	function self:force_cleanup()
		local was_active = self.active
		local self_mut_active = active_mutated[1].active
		local self_mut_handle = active_mutated[1].handle
		pcall(restore_all_mut)
		for sid = 1, MAX_WORLD do
			world_exit_vel[sid].valid, world_exit_vel[sid].handle = false, nil
		end
		if (was_active or self_mut_active) and self.self_mover ~= nil and self.self_mover ~= self_mut_handle then
			safe_restore_handle(self.self_mover, self.self_model_u32, true, self.self_is_veh, true)
		end
		self.active, self.world_clamped_oldest = false, false
		reset_prev_quats(); reset_sparse_caches()
	end

	return self
end

return M
