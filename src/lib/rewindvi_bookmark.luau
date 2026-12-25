--!nonstrict
-- rewindvi_bookmark.luau: Persistent multi-slot bookmark system (slots 0..9).
-- Uses safe local z+2.0 ground probe (NEVER 1000.0), interior==0 cliff guard,
-- distant freeze + 5.0 s streaming timeout rollback, Static/Kinetic restore.

local M = {}
M.__index = M

local STORAGE_KEY = "rewindvi_bookmarks_v1"
local MIN_SLOT = 0
local MAX_SLOT = 9
local DEFAULT_DISTANT_M = 120.0
local DEFAULT_TIMEOUT_S = 5.0
local SETTLE_MIN_TICKS = 2
local SETTLE_MIN_S = 0.15
local LOAD_SPHERE_RADIUS = 60.0
local LOCAL_GROUND_OFFSET = 2.0
local HIGH_GROUND_OFFSET = 50.0
local LEAVE_VEH_WARP_FLAG = 16

local FALLBACK_H = {
	GET_ENTITY_COORDS = "0x6C660BB25792A0F9",
	GET_ENTITY_MODEL = "0x6DEF2C9A2589560C",
	SET_ENTITY_COORDS_NO_OFFSET = "0x53E25C7ADC65CCAE",
	GET_ENTITY_HEADING = "0x91D0AAF83DCF226A",
	SET_ENTITY_HEADING = "0xBA3B9AE430D463F9",
	GET_ENTITY_ROTATION = "0x3CD34B701F635079",
	SET_ENTITY_ROTATION = "0x0121BBE16337CEB2",
	GET_ENTITY_SPEED_VECTOR = "0x95BE623A0D24F67E",
	GET_ENTITY_ROTATION_VELOCITY = "0x9749C5EA51F1FB46",
	FREEZE_ENTITY_POSITION = "0x294E68AB82610485",
	HAS_COLLISION_LOADED_AROUND_ENTITY = "0xAD4630A3414E9FF6",
	GET_INTERIOR_FROM_ENTITY = "0xA89B909E4BE89767",
	REQUEST_COLLISION_AT_COORD = "0x9D5FCC36F5C8DF0E",
	NEW_LOAD_SCENE_START_SPHERE = "0x40D0E830AEC0755A",
	NEW_LOAD_SCENE_STOP = "0x63C1863CA574FEE6",
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE",
	TASK_LEAVE_ANY_VEHICLE = "0xC090DDB8AFB2AB20",
	GET_GAMEPLAY_CAM_RELATIVE_HEADING = "0xFB7667553B540AC9",
	GET_GAMEPLAY_CAM_RELATIVE_PITCH = "0x57FC07D866552144",
}

local function is_finite_num(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function finite_or(x: any, default_v: number): number
	if is_finite_num(x) then
		return x
	end
	return default_v
end

local function resolve_hashes(natives: any): { [string]: string }
	local out: { [string]: string } = {}
	local src = (natives and natives.H) or nil
	for k, v in FALLBACK_H do
		if src and type(src[k]) == "string" then
			out[k] = src[k]
		else
			out[k] = v
		end
	end
	return out
end

local function has_native_call(): boolean
	return vise ~= nil and vise.native ~= nil and vise.native.call ~= nil
end

local function raw_call(hash: string, sig: string, ...): (boolean, any, any, any)
	if not has_native_call() then
		return false, nil, nil, nil
	end
	return pcall(vise.native.call, hash, sig, ...)
end

local function nat_call(natives: any, hash: string, sig: string, ...): (boolean, any, any, any)
	if natives and type(natives.safe_call) == "function" then
		return natives.safe_call(hash, sig, ...)
	end
	return raw_call(hash, sig, ...)
end

local function valid_entity(natives: any, h: any): boolean
	if h == nil then
		return false
	end
	if natives and natives.valid_entity then
		return natives.valid_entity(h) == true
	end
	return vise ~= nil
		and vise.native ~= nil
		and vise.native.handle_valid ~= nil
		and vise.native.handle_valid(h) == true
end

local function clamp_slot(slot: any): number?
	if type(slot) ~= "number" or not is_finite_num(slot) then
		return nil
	end
	local s = math.floor(slot)
	if s < MIN_SLOT or s > MAX_SLOT then
		return nil
	end
	return s
end

local function slot_key(slot: number): string
	return tostring(slot)
end

local function read_model_u32(natives: any, hashes: any, h: any): number
	if natives and natives.get_model then
		local ok_p, ok_m, m = pcall(natives.get_model, h)
		if ok_p and ok_m == true and is_finite_num(m) then
			return m
		end
	end
	local ok_m, m = nat_call(natives, hashes.GET_ENTITY_MODEL, "h->u32", h)
	if ok_m and is_finite_num(m) then
		return m
	end
	return 0
end

local function model_matches(natives: any, hashes: any, h: any, expected: number): boolean
	if expected == 0 then
		return true
	end
	if natives and natives.get_model then
		local ok_p, ok_m, cur = pcall(natives.get_model, h)
		if ok_p and ok_m == true and is_finite_num(cur) then
			return cur == expected
		end
		-- Fail closed when expected model is non-zero and model read fails (#12).
		return false
	end
	local ok_m, cur = nat_call(natives, hashes.GET_ENTITY_MODEL, "h->u32", h)
	if ok_m and is_finite_num(cur) then
		return cur == expected
	end
	return false
end

local function copy_storage_slots(): { [string]: any }
	if vise == nil or vise.storage == nil or vise.storage.get == nil then
		return {}
	end
	local ok, data = pcall(vise.storage.get, STORAGE_KEY)
	if ok and type(data) == "table" then
		local clean: { [string]: any } = {}
		for s = MIN_SLOT, MAX_SLOT do
			local k = tostring(s)
			local rec = data[k]
			if type(rec) == "table" and is_finite_num(rec.x) and is_finite_num(rec.y) and is_finite_num(rec.z) then
				local qx = finite_or(rec.qx, 0.0)
				local qy = finite_or(rec.qy, 0.0)
				local qz = finite_or(rec.qz, 0.0)
				local qw = finite_or(rec.qw, 1.0)
				local qn2 = qx * qx + qy * qy + qz * qz + qw * qw
				if not is_finite_num(qn2) or qn2 < 1e-6 then
					qx, qy, qz, qw = 0.0, 0.0, 0.0, 1.0
				end
				rec.qx, rec.qy, rec.qz, rec.qw = qx, qy, qz, qw
				rec.heading = finite_or(rec.heading, 0.0)
				rec.vx, rec.vy, rec.vz = finite_or(rec.vx, 0.0), finite_or(rec.vy, 0.0), finite_or(rec.vz, 0.0)
				rec.wx, rec.wy, rec.wz = finite_or(rec.wx, 0.0), finite_or(rec.wy, 0.0), finite_or(rec.wz, 0.0)
				if rec.interior ~= nil then
					rec.interior = is_finite_num(rec.interior) and math.floor(rec.interior) or nil
				end
				if rec.ground_z_offset ~= nil and not is_finite_num(rec.ground_z_offset) then
					rec.ground_z_offset = nil
				end
				rec.in_veh = (rec.in_veh == true)
				clean[k] = rec
			end
		end
		return clean
	end
	return {}
end

local function persist_slots(slots: { [string]: any }): (boolean, string?)
	if vise == nil or vise.storage == nil or vise.storage.set == nil then
		return false, "storage_unavailable"
	end
	local ok, res = pcall(vise.storage.set, STORAGE_KEY, slots)
	if not ok then
		return false, "storage_error"
	end
	if res == false then
		return false, "storage_rejected"
	end
	return true, nil
end

local function vec_len(math3d: any, dx: number, dy: number, dz: number): number
	if math3d and math3d.vec3_len then
		local ok, res = pcall(math3d.vec3_len, dx, dy, dz)
		if ok and is_finite_num(res) then
			return res
		end
	end
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function extract_anchor(anchor: any)
	local px = anchor.px
	local py = anchor.py
	local pz = anchor.pz
	if px == nil and type(anchor.pos) == "table" then
		px = anchor.pos.x
		py = anchor.pos.y
		pz = anchor.pos.z
	end
	if px == nil then
		px, py, pz = anchor.x, anchor.y, anchor.z
	end

	local qx, qy, qz, qw = anchor.qx, anchor.qy, anchor.qz, anchor.qw
	if qx == nil and type(anchor.quat) == "table" then
		qx = anchor.quat.x or anchor.quat[1]
		qy = anchor.quat.y or anchor.quat[2]
		qz = anchor.quat.z or anchor.quat[3]
		qw = anchor.quat.w or anchor.quat[4]
	end

	local vx, vy, vz = anchor.vx, anchor.vy, anchor.vz
	if vx == nil and type(anchor.vel) == "table" then
		vx = anchor.vel.x or anchor.vel[1]
		vy = anchor.vel.y or anchor.vel[2]
		vz = anchor.vel.z or anchor.vel[3]
	end

	local wx, wy, wz = anchor.wx, anchor.wy, anchor.wz
	if wx == nil and type(anchor.ang_vel) == "table" then
		wx = anchor.ang_vel.x or anchor.ang_vel[1]
		wy = anchor.ang_vel.y or anchor.ang_vel[2]
		wz = anchor.ang_vel.z or anchor.ang_vel[3]
	elseif wx == nil and type(anchor.angVel) == "table" then
		wx = anchor.angVel.x or anchor.angVel[1]
		wy = anchor.angVel.y or anchor.angVel[2]
		wz = anchor.angVel.z or anchor.angVel[3]
	end

	return px, py, pz, qx, qy, qz, qw, anchor.heading, vx, vy, vz, wx, wy, wz
end

function M.new(natives: any, math3d: any, cfg: any)
	local init_cfg = cfg or {}
	local init_slot = clamp_slot(init_cfg.bookmark_slot) or 0
	local init_mode = "static"
	if type(init_cfg.preserve_velocity) == "boolean" then
		init_mode = init_cfg.preserve_velocity and "kinetic" or "static"
	elseif init_cfg.bookmark_mode == "kinetic" then
		init_mode = "kinetic"
	end
	local self = setmetatable({
		_natives = natives,
		_math3d = math3d,
		_cfg = init_cfg,
		_H = resolve_hashes(natives),
		_gz_buf = buffer.create(8),
		_gn_buf = buffer.create(32),
		_slots = copy_storage_slots(),
		_stream = {
			active = false,
			slot = 0,
			rec = nil,
			mover = nil,
			model_u32 = 0,
			is_veh = false,
			start_s = 0.0,
			timeout_s = DEFAULT_TIMEOUT_S,
			ticks = 0,
			elapsed_s = 0.0,
			mode = init_mode,
			preserve_velocity = (init_mode == "kinetic"),
			cfg = nil,
		},
		_rollback = {
			active = false,
			mover = nil,
			model_u32 = 0,
			is_veh = false,
			x = 0.0,
			y = 0.0,
			z = 0.0,
			qx = 0.0,
			qy = 0.0,
			qz = 0.0,
			qw = 1.0,
			heading = 0.0,
			vx = 0.0,
			vy = 0.0,
			vz = 0.0,
			wx = 0.0,
			wy = 0.0,
			wz = 0.0,
		},

		active_slot = init_slot,
		mode = init_mode,
	}, M)
	return self
end

function M:_cal(): any
	return (self._natives and self._natives.cal) or {}
end

function M:_probe_ground_z(x: number, y: number, probe_z: number): (boolean, number?)
	if self._natives and self._natives.get_ground_z_and_normal then
		local ok, found, gz = pcall(self._natives.get_ground_z_and_normal, x, y, probe_z)
		if ok and found == true and is_finite_num(gz) then
			return true, gz
		end
		return false, nil
	end
	buffer.writef32(self._gz_buf, 0, 0.0)
	local gz_hash = (self._natives and self._natives.H and self._natives.H.GET_GROUND_Z_AND_NORMAL_FOR_3D_COORD)
		or "0x9CE61954D5D63565"
	local ok, found = nat_call(
		self._natives,
		gz_hash,
		"v3,sbuf,sbuf->b",
		x, y, probe_z,
		self._gz_buf,
		self._gn_buf
	)
	if ok and found == true then
		local gz = buffer.readf32(self._gz_buf, 0)
		if is_finite_num(gz) then
			return true, gz
		end
	end
	return false, nil
end

function M:_resolve_safe_target_z(mover: any, rec: any): number
	local tx, ty, tz = rec.x, rec.y, rec.z
	-- Step 1: Local probe at target.z + 2.0 (NEVER 1000.0!).
	local local_found = self:_probe_ground_z(tx, ty, tz + LOCAL_GROUND_OFFSET)
	if local_found then
		return tz
	end
	-- Step 2: Only if local probe fails AND target is outdoors (saved rec.interior == 0).
	-- Falls back to GET_INTERIOR_FROM_ENTITY only for legacy records missing rec.interior.
	local interior: any = rec.interior
	if interior == nil then
		local ok_int, cur_int = nat_call(self._natives, self._H.GET_INTERIOR_FROM_ENTITY, "h->i32", mover)
		if not ok_int or not is_finite_num(cur_int) then
			return tz
		end
		interior = cur_int
	elseif not is_finite_num(interior) then
		return tz
	end
	if interior ~= 0 then
		return tz
	end
	local high_found, high_gz = self:_probe_ground_z(tx, ty, tz + HIGH_GROUND_OFFSET)
	if high_found and high_gz ~= nil and high_gz > tz then
		local offset = is_finite_num(rec.ground_z_offset) and math.max(0.0, rec.ground_z_offset) or 1.0
		-- Overhang/cliff guard: cap lift so air/cliff bookmarks never warp far above ledge.
		local lift = (offset > 3.0) and 1.0 or math.min(offset, 2.0)
		return high_gz + lift
	end
	return tz
end

function M:_apply_orientation(ent: any, is_veh: boolean, qx: number, qy: number, qz: number, qw: number, heading: number?)
	local cal = self:_cal()
	local is_deg = cal.rot_is_deg == true
	local rot_applied = false
	if self._math3d and self._math3d.quat_to_euler and is_finite_num(qw) then
		local rx, ry, rz = self._math3d.quat_to_euler(qx, qy, qz, qw, is_deg)
		if is_finite_num(rx) and is_finite_num(ry) and is_finite_num(rz) then
			rot_applied = nat_call(self._natives, self._H.SET_ENTITY_ROTATION, "h,v3,i32,b->", ent, rx, ry, rz, 2, true)
		end
	end
	if (not is_veh or not rot_applied) and is_finite_num(heading) then
		nat_call(self._natives, self._H.SET_ENTITY_HEADING, "h,f32->", ent, heading)
	end
end

function M:_apply_velocity(ent: any, is_veh: boolean, vx: number, vy: number, vz: number, wx: number, wy: number, wz: number)
	if self._natives and self._natives.set_mover_velocity then
		pcall(self._natives.set_mover_velocity, ent, is_veh, vx, vy, vz, wx, wy, wz)
		return
	end
	nat_call(self._natives, "0x91692E90E3664484", "h,v3->", ent, vx, vy, vz)
	if is_veh then
		nat_call(self._natives, "0x6C024422F1CAC1EA", "h,v3->", ent, wx, wy, wz)
	end
end

function M:_resolve_preserve_velocity(eff_cfg: any?): boolean
	local c = eff_cfg or self._cfg
	if type(c) == "table" and type(c.preserve_velocity) == "boolean" then
		return c.preserve_velocity
	end
	return self.mode == "kinetic"
end

function M:toggle_mode(): string
	if self.mode == "static" then
		self.mode = "kinetic"
	else
		self.mode = "static"
	end
	if self._cfg then
		self._cfg.bookmark_mode = self.mode
		self._cfg.preserve_velocity = (self.mode == "kinetic")
	end
	return self.mode
end

function M:get_mode(): string
	return self.mode
end

function M:set_mode(mode: string): string
	self.mode = (mode == "kinetic") and "kinetic" or "static"
	if self._cfg then
		self._cfg.bookmark_mode = self.mode
		self._cfg.preserve_velocity = (self.mode == "kinetic")
	end
	return self.mode
end

function M:set_slot(slot: number): boolean
	local s = clamp_slot(slot)
	if s == nil then
		return false
	end
	self.active_slot = s
	if self._cfg then
		self._cfg.bookmark_slot = s
	end
	return true
end

function M:get_slot(): number
	return self.active_slot
end

function M:has_slot(slot: number?): boolean
	local s = if slot ~= nil then clamp_slot(slot) else self.active_slot
	if s == nil then
		return false
	end
	return self._slots[slot_key(s)] ~= nil
end

-- Pre-validates restore readiness so FSM can abort before tearing down FROZEN/SLOWMO.
function M:can_start_restore(slot: number?): (boolean, string?)
	if self._stream.active then
		return false, "already_streaming"
	end
	local s = if slot ~= nil then clamp_slot(slot) else self.active_slot
	if s == nil then
		return false, "invalid_slot"
	end
	local rec = self._slots[slot_key(s)]
	if type(rec) ~= "table" then
		return false, "empty_slot"
	end
	if not (is_finite_num(rec.x) and is_finite_num(rec.y) and is_finite_num(rec.z)) then
		return false, "corrupt_coords"
	end
	return true, nil
end

function M:is_streaming(): boolean
	return self._stream.active == true
end

function M:get_summary(slot: number?): string
	local s = if slot ~= nil then clamp_slot(slot) else self.active_slot
	if s == nil then
		return "BM ? invalid"
	end
	local rec = self._slots[slot_key(s)]
	if rec == nil then
		return string.format("BM %d [empty] %s", s, self.mode)
	end
	local kind = rec.in_veh and "VEH" or "PED"
	return string.format("BM %d %s (%.1f,%.1f,%.1f) %s", s, kind, rec.x, rec.y, rec.z, self.mode)
end

-- Returns (ok_in_memory, status_msg, ok_persisted).
function M:_apply_post_actions(ped: any, mover: any, is_veh: boolean, eff_cfg: any?)
	local c = eff_cfg or self._cfg or {}
	local n = self._natives
	if n == nil then
		return
	end
	local eff_ped = if valid_entity(n, ped) then ped elseif (not is_veh) and valid_entity(n, mover) then mover else nil
	local eff_veh: any = nil
	if is_veh and valid_entity(n, mover) then
		eff_veh = mover
	elseif eff_ped ~= nil and type(n.get_vehicle_using) == "function" then
		local ok_v, v = pcall(n.get_vehicle_using, eff_ped)
		if ok_v and valid_entity(n, v) then
			eff_veh = v
		end
	end

	-- Fire & upright first so repairs finish on a clean, upright vehicle.
	if c.bm_post_extinguish_fire == true and type(n.extinguish_fire_around) == "function" then
		if valid_entity(n, mover) then
			pcall(n.extinguish_fire_around, mover, 8.0)
		end
		if eff_ped ~= nil and eff_ped ~= mover then
			pcall(n.extinguish_fire_around, eff_ped, 8.0)
		end
	end
	if c.bm_post_flip_upright == true and eff_veh ~= nil and type(n.flip_vehicle_upright) == "function" then
		pcall(n.flip_vehicle_upright, eff_veh)
	end
	if c.bm_post_repair_vehicle == true and eff_veh ~= nil and type(n.repair_vehicle_full) == "function" then
		pcall(n.repair_vehicle_full, eff_veh)
	end
	if c.bm_post_heal_player == true and eff_ped ~= nil and type(n.heal_player) == "function" then
		pcall(n.heal_player, eff_ped)
	end
	if c.bm_post_clear_wanted == true and eff_ped ~= nil and type(n.clear_wanted) == "function" then
		pcall(n.clear_wanted, eff_ped)
	end
	if c.bm_post_refill_stamina == true and eff_ped ~= nil and type(n.refill_stamina) == "function" then
		pcall(n.refill_stamina, eff_ped)
	end
	if c.bm_post_refill_focus == true and eff_ped ~= nil and type(n.refill_focus) == "function" then
		pcall(n.refill_focus, eff_ped)
	end
end

function M:save(slot: number?, ped: any, mover: any, is_veh: boolean, timestop_anchor: any?): (boolean, string, boolean)
	local s = if slot ~= nil then clamp_slot(slot) else self.active_slot
	if s == nil then
		return false, "invalid_slot", false
	end
	if not valid_entity(self._natives, mover) then
		return false, "invalid_mover", false
	end

	local px: any, py: any, pz: any
	local qx: any, qy: any, qz: any, qw: any
	local heading: any
	local vx: any, vy: any, vz: any
	local wx: any, wy: any, wz: any
	local from_anchor = false
	local cal = self:_cal()

	if type(timestop_anchor) == "table" and timestop_anchor.valid == true then
		px, py, pz, qx, qy, qz, qw, heading, vx, vy, vz, wx, wy, wz = extract_anchor(timestop_anchor)
		from_anchor = true
	else
		local ok_c, cx, cy, cz = nat_call(self._natives, self._H.GET_ENTITY_COORDS, "h,b->v3", mover, true)
		if ok_c then
			px, py, pz = cx, cy, cz
		end
		if self._natives and self._natives.get_quat_safe then
			local ok_p, a, b, c, d, ok_q = pcall(self._natives.get_quat_safe, mover, self._math3d)
			if ok_p and ok_q == true and is_finite_num(a) and is_finite_num(b) and is_finite_num(c) and is_finite_num(d) then
				qx, qy, qz, qw = a, b, c, d
			end
		end
		local ok_h, hval = nat_call(self._natives, self._H.GET_ENTITY_HEADING, "h->f32", mover)
		if ok_h and is_finite_num(hval) then
			heading = hval
		end
		local ok_v, uvx, uvy, uvz = nat_call(self._natives, self._H.GET_ENTITY_SPEED_VECTOR, "h,b->v3", mover, false)
		if ok_v then
			vx, vy, vz = uvx, uvy, uvz
		end
		if cal.rotvel_is_angular == true then
			local ok_w, uwx, uwy, uwz = nat_call(self._natives, self._H.GET_ENTITY_ROTATION_VELOCITY, "h->v3", mover)
			if ok_w then
				wx, wy, wz = uwx, uwy, uwz
			end
		else
			wx, wy, wz = 0.0, 0.0, 0.0
		end
	end

	if not (is_finite_num(px) and is_finite_num(py) and is_finite_num(pz)) then
		return false, "non_finite_coords", false
	end

	if not (is_finite_num(qx) and is_finite_num(qy) and is_finite_num(qz) and is_finite_num(qw)) then
		qx, qy, qz, qw = 0.0, 0.0, 0.0, 1.0
	elseif self._math3d and self._math3d.quat_normalize then
		qx, qy, qz, qw = self._math3d.quat_normalize(qx, qy, qz, qw)
	end

	local ok_int, interior = nat_call(self._natives, self._H.GET_INTERIOR_FROM_ENTITY, "h->i32", mover)
	local int_id = (ok_int and is_finite_num(interior)) and math.floor(interior) or 0

	-- Local ground-Z offset from p.z + 2.0 (NEVER 1000.0!).
	local found_gz, gz = self:_probe_ground_z(px, py, pz + LOCAL_GROUND_OFFSET)
	local gz_offset: number? = nil
	if found_gz and gz ~= nil then
		gz_offset = pz - gz
	end

	-- Read-only camera relative metadata (no verified setter in 1794606036).
	local ok_ch, cam_h = nat_call(self._natives, self._H.GET_GAMEPLAY_CAM_RELATIVE_HEADING, "->f32")
	local ok_cp, cam_p = nat_call(self._natives, self._H.GET_GAMEPLAY_CAM_RELATIVE_PITCH, "->f32")

	local rec = {
		x = px,
		y = py,
		z = pz,
		qx = qx,
		qy = qy,
		qz = qz,
		qw = qw,
		heading = finite_or(heading, 0.0),
		vx = finite_or(vx, 0.0),
		vy = finite_or(vy, 0.0),
		vz = finite_or(vz, 0.0),
		wx = finite_or(wx, 0.0),
		wy = finite_or(wy, 0.0),
		wz = finite_or(wz, 0.0),
		in_veh = (is_veh == true),
		interior = int_id,
		ground_z_offset = gz_offset,
		cam_rel_h = (ok_ch and is_finite_num(cam_h)) and cam_h or 0.0,
		cam_rel_p = (ok_cp and is_finite_num(cam_p)) and cam_p or 0.0,
		from_anchor = from_anchor,
	}

	self._slots[slot_key(s)] = rec
	local persisted, persist_err = persist_slots(self._slots)
	local msg = string.format("BM %d saved (%s%s)", s, rec.in_veh and "VEH" or "PED", from_anchor and ",anchor" or "")
	if not persisted then
		msg = msg .. string.format(" [warn: not persisted: %s]", persist_err or "unknown")
	end
	return true, msg, persisted
end

function M:start_restore(slot: number?, ped: any, mover: any, is_veh: boolean, now_s: number, cfg: any?): (string, string)
	local can_ok, can_err = self:can_start_restore(slot)
	if not can_ok then
		return "error", can_err or "invalid_slot"
	end
	local s = if slot ~= nil then clamp_slot(slot) else self.active_slot
	local rec = self._slots[slot_key(s :: number)]
	if not valid_entity(self._natives, mover) then
		return "error", "invalid_mover"
	end

	local eff_cfg = cfg or self._cfg or {}
	local should_preserve = self:_resolve_preserve_velocity(eff_cfg)
	local mode_label = should_preserve and "kinetic" or "static"
	local target_ent = mover
	local target_is_veh = (is_veh == true)
	local policy_note = ""

	-- Handle in_veh mismatch (saved on foot, restoring while inside vehicle).
	if rec.in_veh == false and target_is_veh then
		local policy = eff_cfg.bookmark_in_veh_policy or "teleport_vehicle"
		if policy == "exit_vehicle" and valid_entity(self._natives, ped) then
			-- Prefer corroborated TASK_LEAVE_ANY_VEHICLE (0xC090DDB8AFB2AB20, h,i32,i32->)
			-- over ambiguous TASK_LEAVE_VEHICLE (0x5B6F41FD2C24319E, cells=9).
			-- Flag 16 warps ped out; still verify GET_VEHICLE_PED_IS_USING before switching target_ent.
			local ok_lv = nat_call(self._natives, self._H.TASK_LEAVE_ANY_VEHICLE, "h,i32,i32->", ped, 0, LEAVE_VEH_WARP_FLAG)
			if ok_lv then
				local ok_vu, veh_now = nat_call(self._natives, self._H.GET_VEHICLE_PED_IS_USING, "h,b->h", ped, false)
				if not ok_vu or not valid_entity(self._natives, veh_now) then
					target_ent = ped
					target_is_veh = false
					policy_note = " (exited_veh)"
				else
					policy_note = " (veh_exit_pending_kept_veh)"
				end
			else
				policy_note = " (veh_exit_failed_kept_veh)"
			end
		end
	end

	-- Save rollback state before mutating entity position.
	local ok_c, cx, cy, cz = nat_call(self._natives, self._H.GET_ENTITY_COORDS, "h,b->v3", target_ent, true)
	if not (ok_c and is_finite_num(cx) and is_finite_num(cy) and is_finite_num(cz)) then
		return "error", "cur_coords_unreadable"
	end
	local target_model_u32 = read_model_u32(self._natives, self._H, target_ent)
	local cqx, cqy, cqz, cqw = 0.0, 0.0, 0.0, 1.0
	if self._natives and self._natives.get_quat_safe then
		local ok_p, a, b, c, d, ok_q = pcall(self._natives.get_quat_safe, target_ent, self._math3d)
		if ok_p and ok_q == true and is_finite_num(a) and is_finite_num(b) and is_finite_num(c) and is_finite_num(d) then
			cqx, cqy, cqz, cqw = a, b, c, d
		end
	end
	local ok_h, ch = nat_call(self._natives, self._H.GET_ENTITY_HEADING, "h->f32", target_ent)
	local ok_v, cvx, cvy, cvz = nat_call(self._natives, self._H.GET_ENTITY_SPEED_VECTOR, "h,b->v3", target_ent, false)
	local cwx, cwy, cwz = 0.0, 0.0, 0.0
	if self:_cal().rotvel_is_angular == true then
		local ok_w, uwx, uwy, uwz = nat_call(self._natives, self._H.GET_ENTITY_ROTATION_VELOCITY, "h->v3", target_ent)
		if ok_w then
			cwx, cwy, cwz = finite_or(uwx, 0.0), finite_or(uwy, 0.0), finite_or(uwz, 0.0)
		end
	end

	local rb = self._rollback
	rb.active = true
	rb.mover = target_ent
	rb.model_u32 = target_model_u32
	rb.is_veh = target_is_veh
	rb.x, rb.y, rb.z = cx, cy, cz
	rb.qx, rb.qy, rb.qz, rb.qw = cqx, cqy, cqz, cqw
	rb.heading = (ok_h and is_finite_num(ch)) and ch or 0.0
	rb.vx = (ok_v and is_finite_num(cvx)) and cvx or 0.0
	rb.vy = (ok_v and is_finite_num(cvy)) and cvy or 0.0
	rb.vz = (ok_v and is_finite_num(cvz)) and cvz or 0.0
	rb.wx, rb.wy, rb.wz = cwx, cwy, cwz

	local dist = vec_len(self._math3d, rec.x - cx, rec.y - cy, rec.z - cz)
	local distant_m = is_finite_num(eff_cfg.bookmark_distant_m) and eff_cfg.bookmark_distant_m or DEFAULT_DISTANT_M
	local timeout_s = is_finite_num(eff_cfg.bookmark_timeout_s) and eff_cfg.bookmark_timeout_s or DEFAULT_TIMEOUT_S

	if dist <= distant_m then
		local final_z = self:_resolve_safe_target_z(target_ent, rec)
		local ok_tp = nat_call(self._natives, self._H.SET_ENTITY_COORDS_NO_OFFSET, "h,v3,b,b,b,f32->", target_ent, rec.x, rec.y, final_z, false, false, false, -1.0)
		if not ok_tp then
			rb.active = false
			rb.mover = nil
			rb.model_u32 = 0
			return "error", "teleport_failed"
		end
		self:_apply_orientation(target_ent, target_is_veh, rec.qx, rec.qy, rec.qz, rec.qw, rec.heading)
		if should_preserve then
			self:_apply_velocity(target_ent, target_is_veh, rec.vx, rec.vy, rec.vz, rec.wx, rec.wy, rec.wz)
		else
			self:_apply_velocity(target_ent, target_is_veh, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
		end
		rb.active = false
		rb.mover = nil
		rb.model_u32 = 0
		self:_apply_post_actions(ped, target_ent, target_is_veh, eff_cfg)
		return "instant", string.format("BM %d restored (%s,%.1fm)%s", s :: number, mode_label, dist, policy_note)
	end

	-- Distant restore (> 120 m): freeze first to prevent 122.63 m fall over 5 s!
	nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", target_ent, true)
	local ok_ls, ls_res = nat_call(self._natives, self._H.NEW_LOAD_SCENE_START_SPHERE, "v3,f32,i32->b", rec.x, rec.y, rec.z, LOAD_SPHERE_RADIUS, 0)
	if (not ok_ls) or ls_res == false then
		nat_call(self._natives, self._H.NEW_LOAD_SCENE_STOP, "->")
		if model_matches(self._natives, self._H, target_ent, target_model_u32) then
			nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", target_ent, false)
			self:_apply_velocity(target_ent, target_is_veh, rb.vx, rb.vy, rb.vz, rb.wx, rb.wy, rb.wz)
		end
		rb.active = false
		rb.mover = nil
		rb.model_u32 = 0
		return "error", "stream_start_failed"
	end
	nat_call(self._natives, self._H.REQUEST_COLLISION_AT_COORD, "v3->", rec.x, rec.y, rec.z)
	local ok_tp = nat_call(self._natives, self._H.SET_ENTITY_COORDS_NO_OFFSET, "h,v3,b,b,b,f32->", target_ent, rec.x, rec.y, rec.z, false, false, false, -1.0)
	if not ok_tp then
		nat_call(self._natives, self._H.NEW_LOAD_SCENE_STOP, "->")
		if model_matches(self._natives, self._H, target_ent, target_model_u32) then
			nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", target_ent, false)
			self:_apply_velocity(target_ent, target_is_veh, rb.vx, rb.vy, rb.vz, rb.wx, rb.wy, rb.wz)
		end
		rb.active = false
		rb.mover = nil
		rb.model_u32 = 0
		return "error", "stream_start_failed"
	end

	local st = self._stream
	st.active = true
	st.slot = s :: number
	st.rec = rec
	st.mover = target_ent
	st.model_u32 = target_model_u32
	st.is_veh = target_is_veh
	st.start_s = now_s
	st.timeout_s = timeout_s
	st.ticks = 0
	st.elapsed_s = 0.0
	st.mode = mode_label
	st.preserve_velocity = should_preserve
	st.cfg = eff_cfg
	return "streaming", string.format("BM %d streaming (%.1fm)%s", s :: number, dist, policy_note)
end

-- Returns 3-tuple (done, timed_out, ok):
--   (false, false, true)  = streaming in progress
--   (true,  false, true)  = arrived cleanly
--   (true,  true,  false) = timed out (rolled back to live pre-teleport velocity)
--   (true,  false, false) = aborted (mover lost / model mismatch / missing record)
function M:tick_restore(dt: number, _ped: any, _mover: any, _is_veh: boolean, now_s: number): (boolean, boolean, boolean)
	local st = self._stream
	if not st.active then
		return true, false, true
	end
	local mover = st.mover
	local rec = st.rec
	if rec == nil or not valid_entity(self._natives, mover) or not model_matches(self._natives, self._H, mover, st.model_u32) then
		self:force_cleanup()
		return true, false, false
	end

	st.ticks += 1
	if is_finite_num(dt) and dt > 0 then
		st.elapsed_s += dt
	end

	nat_call(self._natives, self._H.REQUEST_COLLISION_AT_COORD, "v3->", rec.x, rec.y, rec.z)

	-- Timeout rollback (5.0 s default): ALWAYS restores live pre-teleport rb velocity.
	if (now_s - st.start_s) >= st.timeout_s then
		nat_call(self._natives, self._H.NEW_LOAD_SCENE_STOP, "->")
		local rb = self._rollback
		if rb.active and valid_entity(self._natives, rb.mover) and model_matches(self._natives, self._H, rb.mover, rb.model_u32) then
			nat_call(self._natives, self._H.SET_ENTITY_COORDS_NO_OFFSET, "h,v3,b,b,b,f32->", rb.mover, rb.x, rb.y, rb.z, false, false, false, -1.0)
			self:_apply_orientation(rb.mover, rb.is_veh, rb.qx, rb.qy, rb.qz, rb.qw, rb.heading)
			self:_apply_velocity(rb.mover, rb.is_veh, rb.vx, rb.vy, rb.vz, rb.wx, rb.wy, rb.wz)
		end
		if model_matches(self._natives, self._H, mover, st.model_u32) then
			nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", mover, false)
		end
		st.active = false
		st.rec = nil
		st.mover = nil
		st.model_u32 = 0
		st.cfg = nil
		rb.active = false
		rb.mover = nil
		rb.model_u32 = 0
		return true, true, false
	end

	-- Minimum settle guard avoids stale origin collision returning true immediately.
	if st.ticks >= SETTLE_MIN_TICKS and st.elapsed_s >= SETTLE_MIN_S then
		local ok_col, loaded = nat_call(self._natives, self._H.HAS_COLLISION_LOADED_AROUND_ENTITY, "h->b", mover)
		if ok_col and loaded == true then
			local final_z = self:_resolve_safe_target_z(mover, rec)
			nat_call(self._natives, self._H.SET_ENTITY_COORDS_NO_OFFSET, "h,v3,b,b,b,f32->", mover, rec.x, rec.y, final_z, false, false, false, -1.0)
			self:_apply_orientation(mover, st.is_veh, rec.qx, rec.qy, rec.qz, rec.qw, rec.heading)
			nat_call(self._natives, self._H.NEW_LOAD_SCENE_STOP, "->")
			nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", mover, false)
			if st.preserve_velocity then
				self:_apply_velocity(mover, st.is_veh, rec.vx, rec.vy, rec.vz, rec.wx, rec.wy, rec.wz)
			else
				self:_apply_velocity(mover, st.is_veh, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
			end
			local post_cfg = st.cfg
			local post_is_veh = st.is_veh
			st.active = false
			st.rec = nil
			st.mover = nil
			st.model_u32 = 0
			st.cfg = nil
			self._rollback.active = false
			self._rollback.mover = nil
			self._rollback.model_u32 = 0
			self:_apply_post_actions(_ped, mover, post_is_veh, post_cfg)
			return true, false, true
		end
	end

	return false, false, true
end

function M:force_cleanup()
	nat_call(self._natives, self._H.NEW_LOAD_SCENE_STOP, "->")
	local st = self._stream
	local rb = self._rollback
	if st.active and st.mover ~= nil and valid_entity(self._natives, st.mover) and model_matches(self._natives, self._H, st.mover, st.model_u32) then
		nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", st.mover, false)
	end
	if rb.active and rb.mover ~= nil and rb.mover ~= st.mover and valid_entity(self._natives, rb.mover) and model_matches(self._natives, self._H, rb.mover, rb.model_u32) then
		nat_call(self._natives, self._H.FREEZE_ENTITY_POSITION, "h,b->", rb.mover, false)
	end
	st.active = false
	st.rec = nil
	st.mover = nil
	st.model_u32 = 0
	st.cfg = nil
	rb.active = false
	rb.mover = nil
	rb.model_u32 = 0
end

return M
