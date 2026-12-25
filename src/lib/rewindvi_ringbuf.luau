--!nonstrict
-- rewindvi_ringbuf.luau — Format C-v2 pre-allocated binary ring buffers + BeamNG Stream B sparse events.
-- Layout (allocated once at startup, zero per-tick allocations):
--   Stream A-Self:   6144 *   52 =   319,488 B (312.0 KiB, 245.8 s @ 25 Hz)
--   Stream A-World:  3072 * 1036 = 3,182,592 B (3.035 MiB, 122.9 s @ 25 Hz, <= 32 entities)
--   Stream B-Sparse: 8192 *   48 =   393,216 B (384.0 KiB)
--   Total:                       = 3,895,296 B (3.715 MiB, 23.22% of 16 MiB VM cap, <= 4.0 MiB)
-- Stream A Hdr (12 B): +0 u32 t_stamp, +4 u16 seg, +6 u16 flags, +8 u16 ent_count, +10 u16 rsv(0)
-- Stream A Ent (32 B): +0 3*f32 p, +12 u32 quat_s3, +16 3*i16 v, +22 3*i16 w,
--   +28 u16 slot_tag (b0..5 id 0..63, b6..15 gen 0..1023),
--   +30 u16 state_flags (b0..5 core flags, b6..7 ent_kind, b8 detached, b9 eng_on, b10 on_wheels/foot, b11 hidden, b12..15 steer/gait nibble)
-- Stream A Self Ext (8 B, appended at +44..+51): +44 i16 steer_i16, +46 u16 wheel_phase_u16, +48 i16 gait_i16, +50 u16 self_ext_flags
-- Stream B Ev (48 B):
--   +0 u32 t_stamp, +4 u16 seg, +6 u8 slot_id, +7 u8 ev_flags,
--   +8 u16 gen_kind (b0..9 slot_gen 0..1023, b10..11 ent_kind), +10 u16 mode_flags,
--   +12 f32 body_hp, +16 f32 eng_hp, +20 f32 petrol_hp, +24 i16 ent_hp, +26 u16 tyre_mask (b0..7 burst, b8..15 wheel_destroyed),
--   +28 u32 model_u32, +32 u32 clock_date (h:5b, m:6b, s:6b, day:5b, mon:4b, year-2000:6b),
--   +36 u8 valid_mask, +37 u8 door_broken_mask, +38 u8 door_damaged_mask, +39 u8 window_broken_mask,
--   +40 u8 broken_off_count, +41 u8 dirt_u8, +42..+47 u8[6] door_angle_0..5

local M = {}

local MOD32 = 0x100000000
local HALF32 = 0x80000000
local SLOT_GEN_MOD = 1024
local SLOT_GEN_MASK = 0x3FF

M.HEADER_SIZE = 12
M.ENTITY_SIZE = 32
M.SELF_EXT_SIZE = 8
M.SELF_CAP, M.SELF_STRIDE, M.SELF_BYTES = 6144, 52, 319488
M.WORLD_CAP, M.WORLD_MAX_ENTITIES, M.WORLD_STRIDE, M.WORLD_BYTES = 3072, 32, 1036, 3182592
M.SPARSE_CAP, M.SPARSE_STRIDE, M.SPARSE_BYTES = 8192, 48, 393216
M.TOTAL_BUFFER_BYTES = 3895296
M.SLOT_GEN_MOD = SLOT_GEN_MOD

M.ENT_KIND_VEH = 0
M.ENT_KIND_PED = 1
M.ENT_KIND_OBJ = 2

M.FLAG_FROZEN_BOUND, M.FLAG_BM_JUMP, M.FLAG_DISCONT = 0x01, 0x02, 0x04
local INTERP_BREAK_MASK = 0x06

M.STATE_EXISTS, M.STATE_IN_VEH, M.STATE_RAGDOLL = 0x0001, 0x0002, 0x0004
M.STATE_DISCONT, M.STATE_VEL_OK, M.STATE_QUAT_OK = 0x0008, 0x0010, 0x0020
M.STATE_KIND_SHIFT, M.STATE_KIND_MASK = 6, 0x00C0
M.STATE_DETACHED_PART = 0x0100
M.STATE_ENGINE_ON = 0x0200
M.STATE_GROUNDED_HINT = 0x0400 -- veh: on_all_wheels; ped: on_foot
M.STATE_HIDDEN_REATTACHED = 0x0800
M.STATE_NIBBLE_SHIFT = 12

M.SELF_EXT_STEER_OK = 0x0001
M.SELF_EXT_WHEEL_OK = 0x0002
M.SELF_EXT_GAIT_OK = 0x0004
M.SELF_EXT_WALK = 0x0008
M.SELF_EXT_RUN = 0x0010
M.SELF_EXT_SPRINT = 0x0020
M.SELF_EXT_ON_WHEELS = 0x0040
M.SELF_EXT_ENGINE_ON = 0x0080

M.EV_SEG_START, M.EV_HEARTBEAT, M.EV_DMG_DELTA, M.EV_CLOCK = 0x01, 0x02, 0x04, 0x08
M.EV_TYRE, M.EV_MODEL, M.EV_MODE, M.EV_PARTS = 0x10, 0x20, 0x40, 0x80

M.MODE_IN_VEH, M.MODE_RAGDOLL, M.MODE_WRECKED, M.MODE_DEAD = 0x0001, 0x0002, 0x0004, 0x0008
M.MODE_ENGINE_ON, M.MODE_BUMPERS_BROKEN = 0x0010, 0x0020
M.MODE_HEAD_L_DMG, M.MODE_HEAD_R_DMG = 0x0040, 0x0080
M.MODE_DEFORMED, M.MODE_BROKEN_DOORS, M.MODE_BROKEN_WINDOWS = 0x0100, 0x0200, 0x0400

M.VALID_BODY = 0x01
M.VALID_ENG = 0x02
M.VALID_PETROL = 0x04
M.VALID_ENT_HP = 0x08
M.VALID_TYRES = 0x10
M.VALID_DOORS = 0x20
M.VALID_WINDOWS = 0x40
M.VALID_EXT = 0x80
M.VALID_ALL_DEFAULT = 0x1B -- body|eng|ent_hp|tyres for legacy callers passing no ext table

M.SELF_HB_MS, M.WORLD_HB_MS, M.DMG_COOLDOWN_MS = 500, 1000, 200
M.CLOCK_THROTTLE_MS, M.HP_DEADBAND, M.SPARSE_MAX_SCAN = 500, 1.0, 1024

local b_create, b_readu8, b_readu16, b_readi16 = buffer.create, buffer.readu8, buffer.readu16, buffer.readi16
local b_readu32, b_readf32 = buffer.readu32, buffer.readf32
local b_writeu8, b_writeu16, b_writei16 = buffer.writeu8, buffer.writeu16, buffer.writei16
local b_writeu32, b_writef32 = buffer.writeu32, buffer.writef32
local band, bor, lshift, rshift = bit32.band, bit32.bor, bit32.lshift, bit32.rshift
local m_floor, m_abs, m_round = math.floor, math.abs, math.round

local function default_u32_diff(a: number, b: number): number
	return ((a - b + HALF32) % MOD32) - HALF32
end

local function is_bad_num(x: any): boolean
	return type(x) ~= "number" or x ~= x or x == math.huge or x == -math.huge
end

local function norm_u32(x: any): number
	return is_bad_num(x) and 0 or (m_floor(x) % MOD32)
end

local function norm_u16(x: any): number
	return is_bad_num(x) and 0 or (m_floor(x) % 65536)
end

local function clamp_i16(x: any): number
	if is_bad_num(x) then
		return 0
	end
	local r = m_round(x)
	return (r < -32767) and -32767 or ((r > 32767) and 32767 or r)
end

local function clamp_u16(x: any): number
	if is_bad_num(x) then
		return 0
	end
	local r = m_floor(x)
	return (r < 0) and 0 or ((r > 65535) and 65535 or r)
end

local function clamp_int(x: any, lo: number, hi: number): number
	if is_bad_num(x) then
		return lo
	end
	local r = m_floor(x)
	return (r < lo) and lo or ((r > hi) and hi or r)
end

local function safe_f32(x: any): number
	return is_bad_num(x) and 0.0 or x
end

-- 6 bits slot_id (0..63) + 10 bits slot_gen (0..1023) = exact 16 bits.
function M.pack_slot_tag(slot_id: number, slot_gen: number): number
	return bor(clamp_int(slot_id, 0, 63), lshift(band(norm_u16(slot_gen), SLOT_GEN_MASK), 6))
end

function M.unpack_slot_tag(tag: number): (number, number)
	return band(tag, 0x3F), band(rshift(tag, 6), SLOT_GEN_MASK)
end

function M.pack_state_kind(state_flags: number, ent_kind: number): number
	return bor(band(norm_u16(state_flags), bit32.bnot(M.STATE_KIND_MASK)), lshift(clamp_int(ent_kind, 0, 3), M.STATE_KIND_SHIFT))
end

function M.unpack_state_kind(state_flags: number): number
	return band(rshift(state_flags, M.STATE_KIND_SHIFT), 0x03)
end

function M.pack_gen_kind(slot_gen: number, ent_kind: number): number
	return bor(band(norm_u16(slot_gen), SLOT_GEN_MASK), lshift(clamp_int(ent_kind, 0, 3), 10))
end

function M.unpack_gen_kind(gk: number): (number, number)
	return band(gk, SLOT_GEN_MASK), band(rshift(gk, 10), 0x03)
end

-- Packs full date+time into exact 32 bits; clock_yr is full calendar year [2000..2063].
function M.pack_clock_date(
	clock_h: number?, clock_m: number?, clock_s: number?,
	clock_day: number?, clock_mon: number?, clock_yr: number?
): number
	return bor(
		clamp_int(clock_h or 0, 0, 31),
		lshift(clamp_int(clock_m or 0, 0, 63), 5),
		lshift(clamp_int(clock_s or 0, 0, 63), 11),
		lshift(clamp_int(clock_day or 0, 0, 31), 17),
		lshift(clamp_int(clock_mon or 0, 0, 15), 22),
		lshift(clamp_int((clock_yr or 2000) - 2000, 0, 63), 26)
	)
end

function M.unpack_clock_date(packed: number): (number, number, number, number, number, number)
	local p = norm_u32(packed)
	return band(p, 0x1F), band(rshift(p, 5), 0x3F), band(rshift(p, 11), 0x3F),
		band(rshift(p, 17), 0x1F), band(rshift(p, 22), 0x0F), 2000 + band(rshift(p, 26), 0x3F)
end

local function make_slot_state(slot_id: number)
	return {
		slot_id = slot_id, handle = nil, model_u32 = 0, gen = 0, active = false,
		ent_kind = M.ENT_KIND_VEH, is_detached = false,
		has_state = false, last_seen_t = 0, last_seen_seq = 0, birth_t = 0, has_birth_t = false,
		has_dmg_t = false, last_dmg_t = 0, last_hb_t = 0,
		last_body_hp = 0.0, last_eng_hp = 0.0, last_petrol_hp = 0.0, last_ent_hp = 0,
		last_tyre_mask = 0, last_mode_flags = 0, last_model_u32 = 0, last_seg_id = 0,
		last_valid_mask = 0,
		last_door_broken = 0, last_door_damaged = 0, last_window_broken = 0,
		last_broken_off = 0, last_dirt_u8 = 0,
		last_da0 = 0, last_da1 = 0, last_da2 = 0, last_da3 = 0, last_da4 = 0, last_da5 = 0,
	}
end

local function reset_sparse_tracking(st: any)
	st.has_state, st.has_dmg_t, st.last_dmg_t, st.last_hb_t = false, false, 0, 0
	st.last_body_hp, st.last_eng_hp, st.last_petrol_hp, st.last_ent_hp = 0.0, 0.0, 0.0, 0
	st.last_tyre_mask, st.last_mode_flags, st.last_model_u32, st.last_seg_id = 0, 0, 0, 0
	st.last_valid_mask = 0
	st.last_door_broken, st.last_door_damaged, st.last_window_broken = 0, 0, 0
	st.last_broken_off, st.last_dirt_u8 = 0, 0
	st.last_da0, st.last_da1, st.last_da2, st.last_da3, st.last_da4, st.last_da5 = 0, 0, 0, 0, 0, 0
end

local function write_entity_at(
	buf: buffer, off: number, px: number, py: number, pz: number, quat_s3: number,
	vx: number, vy: number, vz: number, wx: number, wy: number, wz: number,
	slot_id: number, slot_gen: number, state_flags: number
)
	b_writef32(buf, off, safe_f32(px))
	b_writef32(buf, off + 4, safe_f32(py))
	b_writef32(buf, off + 8, safe_f32(pz))
	b_writeu32(buf, off + 12, norm_u32(quat_s3))
	b_writei16(buf, off + 16, clamp_i16(vx))
	b_writei16(buf, off + 18, clamp_i16(vy))
	b_writei16(buf, off + 20, clamp_i16(vz))
	b_writei16(buf, off + 22, clamp_i16(wx))
	b_writei16(buf, off + 24, clamp_i16(wy))
	b_writei16(buf, off + 26, clamp_i16(wz))
	b_writeu16(buf, off + 28, M.pack_slot_tag(slot_id, slot_gen))
	b_writeu16(buf, off + 30, norm_u16(state_flags))
end

local function read_entity_at(buf: buffer, eoff: number, out: any)
	out.px = b_readf32(buf, eoff)
	out.py = b_readf32(buf, eoff + 4)
	out.pz = b_readf32(buf, eoff + 8)
	out.quat_s3 = b_readu32(buf, eoff + 12)
	out.vx = b_readi16(buf, eoff + 16)
	out.vy = b_readi16(buf, eoff + 18)
	out.vz = b_readi16(buf, eoff + 20)
	out.wx = b_readi16(buf, eoff + 22)
	out.wy = b_readi16(buf, eoff + 24)
	out.wz = b_readi16(buf, eoff + 26)
	local tag = b_readu16(buf, eoff + 28)
	out.slot_tag = tag
	out.slot_id = band(tag, 0x3F)
	out.slot_gen = band(rshift(tag, 6), SLOT_GEN_MASK)
	local stf = b_readu16(buf, eoff + 30)
	out.state_flags = stf
	out.ent_kind = band(rshift(stf, M.STATE_KIND_SHIFT), 0x03)
end

local function fill_bracket(
	out: any?, ok: boolean, i0: number, i1: number, u: number, same_seg: boolean,
	oc: boolean, nc: boolean, t0: number, t1: number, seg0: number, seg1: number, span: number
): (boolean, number, number, number, boolean, boolean, boolean)
	if out ~= nil then
		out.ok, out.idx0, out.idx1, out.u = ok, i0, i1, u
		out.same_segment, out.is_oldest_clamped, out.is_newest_clamped = same_seg, oc, nc
		out.t0, out.t1, out.seg0, out.seg1, out.h_ticks = t0, t1, seg0, seg1, span
	end
	return ok, i0, i1, u, same_seg, oc, nc
end

local RingBuf = {}
RingBuf.__index = RingBuf

function M.new(opts: any?)
	-- Accept either opts table or legacy direct u32_diff function for backward compat.
	local u32_diff = default_u32_diff
	local tps = 1000
	if type(opts) == "function" then
		u32_diff = opts
	elseif type(opts) == "table" then
		if type(opts.u32_diff) == "function" then
			u32_diff = opts.u32_diff
		end
		if type(opts.ticks_per_sec) == "number" and opts.ticks_per_sec > 0 then
			tps = opts.ticks_per_sec
		end
	end
	local world_slots = table.create(M.WORLD_MAX_ENTITIES)
	for i = 1, M.WORLD_MAX_ENTITIES do
		world_slots[i] = make_slot_state(i)
	end
	return setmetatable({
		u32_diff = u32_diff,
		ticks_per_sec = tps,
		self_hb_ticks = m_floor(M.SELF_HB_MS * tps / 1000),
		world_hb_ticks = m_floor(M.WORLD_HB_MS * tps / 1000),
		dmg_cd_ticks = m_floor(M.DMG_COOLDOWN_MS * tps / 1000),
		clock_throttle_ticks = m_floor(M.CLOCK_THROTTLE_MS * tps / 1000),
		self_buf = b_create(M.SELF_BYTES),
		world_buf = b_create(M.WORLD_BYTES),
		sparse_buf = b_create(M.SPARSE_BYTES),
		self_head = 0, self_count = 0,
		world_head = 0, world_count = 0,
		world_pending = false, world_pending_off = 0, world_pending_count = 0,
		sparse_head = 0, sparse_count = 0,
		self_sparse_state = make_slot_state(0),
		world_slots = world_slots,
		lru_seq = 0,
		last_clock_valid = false, last_clock_t = 0, last_clock_m = -1, last_clock_packed = 0,
	}, RingBuf)
end

function RingBuf:set_ticks_per_sec(tps: number)
	if type(tps) ~= "number" or tps <= 0 then
		return
	end
	self.ticks_per_sec = tps
	self.self_hb_ticks = m_floor(M.SELF_HB_MS * tps / 1000)
	self.world_hb_ticks = m_floor(M.WORLD_HB_MS * tps / 1000)
	self.dmg_cd_ticks = m_floor(M.DMG_COOLDOWN_MS * tps / 1000)
	self.clock_throttle_ticks = m_floor(M.CLOCK_THROTTLE_MS * tps / 1000)
end

function RingBuf:memory_bytes(): number
	return M.TOTAL_BUFFER_BYTES
end

function RingBuf:counts(): (number, number, number)
	return self.self_count, self.world_count, self.sparse_count
end

function RingBuf:clear_all()
	self.self_head, self.self_count = 0, 0
	self.world_head, self.world_count = 0, 0
	self.world_pending, self.world_pending_count = false, 0
	self.sparse_head, self.sparse_count = 0, 0
	self.last_clock_valid, self.last_clock_t, self.last_clock_m, self.last_clock_packed = false, 0, -1, 0
	reset_sparse_tracking(self.self_sparse_state)
	for i = 1, M.WORLD_MAX_ENTITIES do
		local s = self.world_slots[i]
		if s.active or s.handle ~= nil then
			s.gen = (s.gen + 1) % SLOT_GEN_MOD
		end
		s.active, s.handle, s.model_u32, s.last_seen_t, s.last_seen_seq = false, nil, 0, 0, 0
		s.ent_kind, s.is_detached, s.birth_t, s.has_birth_t = M.ENT_KIND_VEH, false, 0, false
		reset_sparse_tracking(s)
	end
end

function RingBuf:self_oldest_t(): number?
	if self.self_count == 0 then
		return nil
	end
	return b_readu32(self.self_buf, self.self_head * M.SELF_STRIDE)
end

function RingBuf:self_newest_t(): number?
	if self.self_count == 0 then
		return nil
	end
	return b_readu32(self.self_buf, ((self.self_head + self.self_count - 1) % M.SELF_CAP) * M.SELF_STRIDE)
end

function RingBuf:world_oldest_t(): number?
	if self.world_count == 0 then
		return nil
	end
	return b_readu32(self.world_buf, self.world_head * M.WORLD_STRIDE)
end

function RingBuf:world_newest_t(): number?
	if self.world_count == 0 then
		return nil
	end
	return b_readu32(self.world_buf, ((self.world_head + self.world_count - 1) % M.WORLD_CAP) * M.WORLD_STRIDE)
end

-- Priority-aware LRU acquire: detached debris slots are protected from eviction by regular traffic.
function RingBuf:world_acquire(
	handle: any, model_u32: number, t_now: number?, max_slots: number?,
	ent_kind: number?, is_detached: boolean?
): number
	local mod = norm_u32(model_u32)
	local now = (t_now ~= nil) and norm_u32(t_now) or nil
	local kind = (ent_kind ~= nil) and clamp_int(ent_kind, 0, 2) or M.ENT_KIND_VEH
	local det = is_detached == true
	local limit = M.WORLD_MAX_ENTITIES
	if type(max_slots) == "number" and not is_bad_num(max_slots) then
		limit = clamp_int(max_slots, 1, M.WORLD_MAX_ENTITIES)
	end
	self.lru_seq += 1
	local seq = self.lru_seq
	local slots = self.world_slots
	local diff = self.u32_diff

	local free_idx: number? = nil
	for i = 1, limit do
		local s = slots[i]
		if s.active and s.handle == handle then
			if s.model_u32 ~= mod or s.ent_kind ~= kind then
				s.gen = (s.gen + 1) % SLOT_GEN_MOD
				s.model_u32 = mod
				s.ent_kind = kind
				s.has_birth_t = (now ~= nil)
				s.birth_t = now or 0
				reset_sparse_tracking(s)
			end
			if det then
				s.is_detached = true
			end
			if now ~= nil then
				s.last_seen_t = now
			end
			s.last_seen_seq = seq
			return i
		elseif (not s.active) and free_idx == nil then
			free_idx = i
		end
	end

	if free_idx ~= nil then
		local s = slots[free_idx]
		s.active, s.handle, s.model_u32 = true, handle, mod
		s.ent_kind, s.is_detached = kind, det
		s.last_seen_t, s.last_seen_seq = now or 0, seq
		s.has_birth_t, s.birth_t = (now ~= nil), now or 0
		reset_sparse_tracking(s)
		return free_idx
	end

	-- Prefer evicting non-detached slots before ever evicting a detached vehicle part.
	local victim: number? = nil
	local vs: any = nil
	for i = 1, limit do
		local s = slots[i]
		if not s.is_detached then
			if vs == nil then
				victim, vs = i, s
			elseif now ~= nil then
				local dt = diff(s.last_seen_t, vs.last_seen_t)
				if dt < 0 or (dt == 0 and s.last_seen_seq < vs.last_seen_seq) then
					victim, vs = i, s
				end
			elseif s.last_seen_seq < vs.last_seen_seq then
				victim, vs = i, s
			end
		end
	end
	if vs == nil then
		victim, vs = 1, slots[1]
		for i = 2, limit do
			local s = slots[i]
			if now ~= nil then
				local dt = diff(s.last_seen_t, vs.last_seen_t)
				if dt < 0 or (dt == 0 and s.last_seen_seq < vs.last_seen_seq) then
					victim, vs = i, s
				end
			elseif s.last_seen_seq < vs.last_seen_seq then
				victim, vs = i, s
			end
		end
	end

	vs.gen = (vs.gen + 1) % SLOT_GEN_MOD
	vs.active, vs.handle, vs.model_u32 = true, handle, mod
	vs.ent_kind, vs.is_detached = kind, det
	vs.last_seen_t, vs.last_seen_seq = now or 0, seq
	vs.has_birth_t, vs.birth_t = (now ~= nil), now or 0
	reset_sparse_tracking(vs)
	return victim :: number
end

function RingBuf:world_release(slot_id: number)
	if slot_id < 1 or slot_id > M.WORLD_MAX_ENTITIES then
		return
	end
	local s = self.world_slots[slot_id]
	if s.active or s.handle ~= nil then
		s.gen = (s.gen + 1) % SLOT_GEN_MOD
	end
	s.active, s.handle, s.model_u32, s.last_seen_t, s.last_seen_seq = false, nil, 0, 0, 0
	s.ent_kind, s.is_detached, s.birth_t, s.has_birth_t = M.ENT_KIND_VEH, false, 0, false
	reset_sparse_tracking(s)
end

function RingBuf:world_get(slot_id: number): any
	return (slot_id >= 1 and slot_id <= M.WORLD_MAX_ENTITIES) and self.world_slots[slot_id] or nil
end

function RingBuf:world_match(slot_id: number, slot_gen: number, model_u32: number, handle: any?): boolean
	if slot_id < 1 or slot_id > M.WORLD_MAX_ENTITIES then
		return false
	end
	local s = self.world_slots[slot_id]
	return s.active
		and s.gen == slot_gen
		and s.model_u32 == norm_u32(model_u32)
		and (handle == nil or s.handle == handle)
end

function RingBuf:push_self(
	t_stamp: number, segment_id: number, flags: number,
	px: number, py: number, pz: number, quat_s3: number,
	vx_i16: number, vy_i16: number, vz_i16: number,
	wx_i16: number, wy_i16: number, wz_i16: number,
	state_flags: number, slot_gen: number?,
	steer_i16: number?, wheel_phase_u16: number?, gait_i16: number?, self_ext_flags: number?
): number
	local buf = self.self_buf
	local idx: number
	if self.self_count < M.SELF_CAP then
		idx = (self.self_head + self.self_count) % M.SELF_CAP
		self.self_count += 1
	else
		idx = self.self_head
		self.self_head = (self.self_head + 1) % M.SELF_CAP
	end
	local off = idx * M.SELF_STRIDE
	b_writeu32(buf, off, norm_u32(t_stamp))
	b_writeu16(buf, off + 4, norm_u16(segment_id))
	b_writeu16(buf, off + 6, norm_u16(flags))
	b_writeu16(buf, off + 8, 1)
	b_writeu16(buf, off + 10, 0)
	write_entity_at(buf, off + M.HEADER_SIZE, px, py, pz, quat_s3, vx_i16, vy_i16, vz_i16, wx_i16, wy_i16, wz_i16, 0, slot_gen or 0, state_flags)
	b_writei16(buf, off + 44, clamp_i16(steer_i16 or 0))
	b_writeu16(buf, off + 46, clamp_u16(wheel_phase_u16 or 0))
	b_writei16(buf, off + 48, clamp_i16(gait_i16 or 0))
	b_writeu16(buf, off + 50, norm_u16(self_ext_flags or 0))
	return self.self_count - 1
end

-- Pair begin_world_tick() immediately with commit_world_tick() in record_tick (do not truncate mid-tick).
function RingBuf:begin_world_tick(t_stamp: number, segment_id: number, flags: number)
	local idx = (self.world_count < M.WORLD_CAP) and ((self.world_head + self.world_count) % M.WORLD_CAP) or self.world_head
	local off = idx * M.WORLD_STRIDE
	local buf = self.world_buf
	b_writeu32(buf, off, norm_u32(t_stamp))
	b_writeu16(buf, off + 4, norm_u16(segment_id))
	b_writeu16(buf, off + 6, norm_u16(flags))
	b_writeu16(buf, off + 8, 0)
	b_writeu16(buf, off + 10, 0)
	self.world_pending, self.world_pending_off, self.world_pending_count = true, off, 0
end

function RingBuf:write_world_entity(
	slot_id: number, slot_gen: number,
	px: number, py: number, pz: number, quat_s3: number,
	vx_i16: number, vy_i16: number, vz_i16: number,
	wx_i16: number, wy_i16: number, wz_i16: number,
	state_flags: number
): number?
	if not self.world_pending or self.world_pending_count >= M.WORLD_MAX_ENTITIES then
		return nil
	end
	local e_idx = self.world_pending_count
	write_entity_at(
		self.world_buf, self.world_pending_off + M.HEADER_SIZE + e_idx * M.ENTITY_SIZE,
		px, py, pz, quat_s3, vx_i16, vy_i16, vz_i16, wx_i16, wy_i16, wz_i16,
		slot_id, slot_gen, state_flags
	)
	self.world_pending_count = e_idx + 1
	return e_idx
end

function RingBuf:commit_world_tick(): number
	if not self.world_pending then
		return 0
	end
	local n = self.world_pending_count
	b_writeu16(self.world_buf, self.world_pending_off + 8, n)
	if self.world_count < M.WORLD_CAP then
		self.world_count += 1
	else
		self.world_head = (self.world_head + 1) % M.WORLD_CAP
	end
	self.world_pending, self.world_pending_count = false, 0
	return n
end

function RingBuf:push_sparse_raw(
	t_stamp: number, segment_id: number, slot_id: number, ev_flags: number,
	slot_gen: number, mode_flags: number, body_hp: number, engine_hp: number,
	ent_hp: number, tyre_mask: number, model_u32: number, clock_packed: number,
	ext: any?
): number
	local buf = self.sparse_buf
	local idx: number
	if self.sparse_count < M.SPARSE_CAP then
		idx = (self.sparse_head + self.sparse_count) % M.SPARSE_CAP
		self.sparse_count += 1
	else
		idx = self.sparse_head
		self.sparse_head = (self.sparse_head + 1) % M.SPARSE_CAP
	end
	local off = idx * M.SPARSE_STRIDE
	local ent_kind = 0
	local petrol_hp = 0.0
	local valid_mask = M.VALID_ALL_DEFAULT
	local door_broken, door_damaged, win_broken = 0, 0, 0
	local broken_off, dirt_u8 = 0, 0
	local da0, da1, da2, da3, da4, da5 = 0, 0, 0, 0, 0, 0
	if ext ~= nil then
		ent_kind = clamp_int(ext.ent_kind or 0, 0, 3)
		petrol_hp = safe_f32(ext.petrol_hp or 0.0)
		valid_mask = clamp_int(ext.valid_mask or 0, 0, 255)
		door_broken = clamp_int(ext.door_broken_mask or 0, 0, 255)
		door_damaged = clamp_int(ext.door_damaged_mask or 0, 0, 255)
		win_broken = clamp_int(ext.window_broken_mask or 0, 0, 255)
		broken_off = clamp_int(ext.broken_off_count or 0, 0, 255)
		dirt_u8 = clamp_int(ext.dirt_u8 or 0, 0, 255)
		da0 = clamp_int(ext.door_angle_0 or 0, 0, 255)
		da1 = clamp_int(ext.door_angle_1 or 0, 0, 255)
		da2 = clamp_int(ext.door_angle_2 or 0, 0, 255)
		da3 = clamp_int(ext.door_angle_3 or 0, 0, 255)
		da4 = clamp_int(ext.door_angle_4 or 0, 0, 255)
		da5 = clamp_int(ext.door_angle_5 or 0, 0, 255)
	end
	b_writeu32(buf, off, norm_u32(t_stamp))
	b_writeu16(buf, off + 4, norm_u16(segment_id))
	b_writeu8(buf, off + 6, clamp_int(slot_id, 0, 255))
	b_writeu8(buf, off + 7, clamp_int(ev_flags, 0, 255))
	b_writeu16(buf, off + 8, M.pack_gen_kind(slot_gen, ent_kind))
	b_writeu16(buf, off + 10, norm_u16(mode_flags))
	b_writef32(buf, off + 12, safe_f32(body_hp))
	b_writef32(buf, off + 16, safe_f32(engine_hp))
	b_writef32(buf, off + 20, petrol_hp)
	b_writei16(buf, off + 24, clamp_i16(ent_hp))
	b_writeu16(buf, off + 26, norm_u16(tyre_mask))
	b_writeu32(buf, off + 28, norm_u32(model_u32))
	b_writeu32(buf, off + 32, norm_u32(clock_packed))
	b_writeu8(buf, off + 36, valid_mask)
	b_writeu8(buf, off + 37, door_broken)
	b_writeu8(buf, off + 38, door_damaged)
	b_writeu8(buf, off + 39, win_broken)
	b_writeu8(buf, off + 40, broken_off)
	b_writeu8(buf, off + 41, dirt_u8)
	b_writeu8(buf, off + 42, da0)
	b_writeu8(buf, off + 43, da1)
	b_writeu8(buf, off + 44, da2)
	b_writeu8(buf, off + 45, da3)
	b_writeu8(buf, off + 46, da4)
	b_writeu8(buf, off + 47, da5)
	return self.sparse_count - 1
end

-- Hardened policy: seg_start immediate; hb 500ms Self / 1000ms World; model/mode/tyre/parts immediate;
-- HP deltas compare ONLY valid fields & are gated by per-entity 200ms cooldown;
-- clock updated ONLY on Self >=500ms or clock_m change.
function RingBuf:maybe_push_sparse(
	t_stamp: number, segment_id: number, slot_id: number, slot_gen: number,
	mode_flags: number, body_hp: number, engine_hp: number, ent_hp: number,
	tyre_mask: number, model_u32: number,
	clock_h: number?, clock_m: number?, clock_s: number?,
	clock_day: number?, clock_mon: number?, clock_yr: number?,
	ext: any?
): (boolean, number)
	local t, seg = norm_u32(t_stamp), norm_u16(segment_id)
	local sid, sgen = clamp_int(slot_id, 0, M.WORLD_MAX_ENTITIES), band(norm_u16(slot_gen), SLOT_GEN_MASK)
	local mflags, tmask, mod = norm_u16(mode_flags), norm_u16(tyre_mask), norm_u32(model_u32)
	local bhp, ehp, nhp = safe_f32(body_hp), safe_f32(engine_hp), clamp_i16(ent_hp)
	local valid_mask = M.VALID_ALL_DEFAULT
	local php = 0.0
	local db, dd, wb, boff, dirt = 0, 0, 0, 0, 0
	local da0, da1, da2, da3, da4, da5 = 0, 0, 0, 0, 0, 0
	if ext ~= nil then
		valid_mask = clamp_int(ext.valid_mask or 0, 0, 255)
		php = safe_f32(ext.petrol_hp or 0.0)
		db = clamp_int(ext.door_broken_mask or 0, 0, 255)
		dd = clamp_int(ext.door_damaged_mask or 0, 0, 255)
		wb = clamp_int(ext.window_broken_mask or 0, 0, 255)
		boff = clamp_int(ext.broken_off_count or 0, 0, 255)
		dirt = clamp_int(ext.dirt_u8 or 0, 0, 255)
		da0 = clamp_int(ext.door_angle_0 or 0, 0, 255)
		da1 = clamp_int(ext.door_angle_1 or 0, 0, 255)
		da2 = clamp_int(ext.door_angle_2 or 0, 0, 255)
		da3 = clamp_int(ext.door_angle_3 or 0, 0, 255)
		da4 = clamp_int(ext.door_angle_4 or 0, 0, 255)
		da5 = clamp_int(ext.door_angle_5 or 0, 0, 255)
	end

	local st = (sid == 0) and self.self_sparse_state or self.world_slots[sid]
	local diff = self.u32_diff
	local hb_interval = (sid == 0) and self.self_hb_ticks or self.world_hb_ticks

	local ev = 0
	local is_seg_start = (not st.has_state) or (st.last_seg_id ~= seg)
	if is_seg_start then
		ev = bor(ev, M.EV_SEG_START)
	elseif diff(t, st.last_hb_t) >= hb_interval then
		ev = bor(ev, M.EV_HEARTBEAT)
	end

	local emit_dmg = false
	if not is_seg_start then
		if mod ~= st.last_model_u32 then
			ev = bor(ev, M.EV_MODEL)
		end
		if mflags ~= st.last_mode_flags then
			ev = bor(ev, M.EV_MODE)
		end
		if band(valid_mask, M.VALID_TYRES) ~= 0 and tmask ~= st.last_tyre_mask then
			ev = bor(ev, M.EV_TYRE)
		end
		local parts_changed = false
		if ext ~= nil then
			if band(valid_mask, M.VALID_DOORS) ~= 0 then
				if db ~= st.last_door_broken or dd ~= st.last_door_damaged then
					parts_changed = true
				elseif m_abs(da0 - st.last_da0) >= 8 or m_abs(da1 - st.last_da1) >= 8
					or m_abs(da2 - st.last_da2) >= 8 or m_abs(da3 - st.last_da3) >= 8
					or m_abs(da4 - st.last_da4) >= 8 or m_abs(da5 - st.last_da5) >= 8 then
					parts_changed = true
				end
			end
			if band(valid_mask, M.VALID_WINDOWS) ~= 0 and wb ~= st.last_window_broken then
				parts_changed = true
			end
			if band(valid_mask, M.VALID_EXT) ~= 0 and boff ~= st.last_broken_off then
				parts_changed = true
			end
		end
		if parts_changed then
			ev = bor(ev, M.EV_PARTS)
		end

		local b_ok = band(valid_mask, M.VALID_BODY) ~= 0
		local e_ok = band(valid_mask, M.VALID_ENG) ~= 0
		local p_ok = band(valid_mask, M.VALID_PETROL) ~= 0
		local n_ok = band(valid_mask, M.VALID_ENT_HP) ~= 0
		local hp_changed = (b_ok and (band(st.last_valid_mask, M.VALID_BODY) == 0 or m_abs(bhp - st.last_body_hp) >= M.HP_DEADBAND))
			or (e_ok and (band(st.last_valid_mask, M.VALID_ENG) == 0 or m_abs(ehp - st.last_eng_hp) >= M.HP_DEADBAND))
			or (p_ok and (band(st.last_valid_mask, M.VALID_PETROL) == 0 or m_abs(php - st.last_petrol_hp) >= M.HP_DEADBAND))
			or (n_ok and (band(st.last_valid_mask, M.VALID_ENT_HP) == 0 or m_abs(nhp - st.last_ent_hp) >= 1))
			or (ext ~= nil and band(valid_mask, M.VALID_EXT) ~= 0 and m_abs(dirt - st.last_dirt_u8) >= 16)
		if hp_changed and ((not st.has_dmg_t) or diff(t, st.last_dmg_t) >= self.dmg_cd_ticks) then
			emit_dmg = true
			ev = bor(ev, M.EV_DMG_DELTA)
		end
	end

	local clock_update = false
	if sid == 0 and clock_h ~= nil then
		local cm = clamp_int(clock_m or 0, 0, 63)
		if (not self.last_clock_valid) or is_seg_start or cm ~= self.last_clock_m or diff(t, self.last_clock_t) >= self.clock_throttle_ticks then
			clock_update = true
			ev = bor(ev, M.EV_CLOCK)
		end
	end

	if ev == 0 then
		return false, 0
	end

	local clock_packed = self.last_clock_packed
	if clock_update or (not self.last_clock_valid and clock_h ~= nil and sid ~= 0) then
		clock_packed = M.pack_clock_date(clock_h, clock_m, clock_s, clock_day, clock_mon, clock_yr)
		self.last_clock_valid = true
		self.last_clock_t = t
		self.last_clock_m = clamp_int(clock_m or 0, 0, 63)
		self.last_clock_packed = clock_packed
	end

	self:push_sparse_raw(t, seg, sid, ev, sgen, mflags, bhp, ehp, nhp, tmask, mod, clock_packed, ext)

	st.has_state, st.last_seg_id = true, seg
	if is_seg_start or band(ev, M.EV_HEARTBEAT) ~= 0 then
		st.last_hb_t = t
	end
	if is_seg_start then
		st.has_dmg_t, st.last_dmg_t = false, 0
	elseif emit_dmg then
		st.has_dmg_t, st.last_dmg_t = true, t
	end
	if is_seg_start or emit_dmg or band(ev, M.EV_HEARTBEAT) ~= 0 then
		if band(valid_mask, M.VALID_BODY) ~= 0 then st.last_body_hp = bhp end
		if band(valid_mask, M.VALID_ENG) ~= 0 then st.last_eng_hp = ehp end
		if band(valid_mask, M.VALID_PETROL) ~= 0 then st.last_petrol_hp = php end
		if band(valid_mask, M.VALID_ENT_HP) ~= 0 then st.last_ent_hp = nhp end
		if band(valid_mask, M.VALID_EXT) ~= 0 then st.last_dirt_u8 = dirt end
		st.last_valid_mask = bor(st.last_valid_mask, valid_mask)
	end
	if is_seg_start or band(ev, M.EV_PARTS) ~= 0 or band(ev, M.EV_HEARTBEAT) ~= 0 then
		if band(valid_mask, M.VALID_DOORS) ~= 0 then
			st.last_door_broken, st.last_door_damaged = db, dd
			st.last_da0, st.last_da1, st.last_da2 = da0, da1, da2
			st.last_da3, st.last_da4, st.last_da5 = da3, da4, da5
		end
		if band(valid_mask, M.VALID_WINDOWS) ~= 0 then st.last_window_broken = wb end
		if band(valid_mask, M.VALID_EXT) ~= 0 then st.last_broken_off = boff end
	end
	if band(valid_mask, M.VALID_TYRES) ~= 0 then st.last_tyre_mask = tmask end
	st.last_mode_flags, st.last_model_u32 = mflags, mod
	return true, ev
end

function RingBuf:read_self_slot(idx: number, out: any): boolean
	if idx < 0 or idx >= self.self_count then
		return false
	end
	local buf = self.self_buf
	local off = ((self.self_head + idx) % M.SELF_CAP) * M.SELF_STRIDE
	out.t_stamp = b_readu32(buf, off)
	out.segment_id = b_readu16(buf, off + 4)
	out.flags = b_readu16(buf, off + 6)
	out.entity_count = b_readu16(buf, off + 8)
	read_entity_at(buf, off + M.HEADER_SIZE, out)
	out.steer_i16 = b_readi16(buf, off + 44)
	out.wheel_phase_u16 = b_readu16(buf, off + 46)
	out.gait_i16 = b_readi16(buf, off + 48)
	out.self_ext_flags = b_readu16(buf, off + 50)
	return true
end

function RingBuf:read_world_header(idx: number, out: any): boolean
	if idx < 0 or idx >= self.world_count then
		return false
	end
	local buf = self.world_buf
	local off = ((self.world_head + idx) % M.WORLD_CAP) * M.WORLD_STRIDE
	out.t_stamp = b_readu32(buf, off)
	out.segment_id = b_readu16(buf, off + 4)
	out.flags = b_readu16(buf, off + 6)
	out.entity_count = b_readu16(buf, off + 8)
	out.reserved = b_readu16(buf, off + 10)
	return true
end

function RingBuf:read_world_entity(idx: number, e_idx: number, out: any): boolean
	if idx < 0 or idx >= self.world_count then
		return false
	end
	local buf = self.world_buf
	local off = ((self.world_head + idx) % M.WORLD_CAP) * M.WORLD_STRIDE
	if e_idx < 0 or e_idx >= b_readu16(buf, off + 8) then
		return false
	end
	read_entity_at(buf, off + M.HEADER_SIZE + e_idx * M.ENTITY_SIZE, out)
	return true
end

function RingBuf:read_sparse(idx: number, out: any): boolean
	if idx < 0 or idx >= self.sparse_count then
		return false
	end
	local buf = self.sparse_buf
	local off = ((self.sparse_head + idx) % M.SPARSE_CAP) * M.SPARSE_STRIDE
	out.t_stamp = b_readu32(buf, off)
	out.segment_id = b_readu16(buf, off + 4)
	out.slot_id = b_readu8(buf, off + 6)
	out.ev_flags = b_readu8(buf, off + 7)
	local gk = b_readu16(buf, off + 8)
	out.slot_gen = band(gk, SLOT_GEN_MASK)
	out.ent_kind = band(rshift(gk, 10), 0x03)
	out.mode_flags = b_readu16(buf, off + 10)
	out.body_hp = b_readf32(buf, off + 12)
	out.engine_hp = b_readf32(buf, off + 16)
	out.petrol_hp = b_readf32(buf, off + 20)
	out.ent_hp = b_readi16(buf, off + 24)
	out.tyre_mask = b_readu16(buf, off + 26)
	out.model_u32 = b_readu32(buf, off + 28)
	local cpack = b_readu32(buf, off + 32)
	out.clock_date_packed = cpack
	out.clock_h, out.clock_m, out.clock_s, out.clock_day, out.clock_mon, out.clock_yr = M.unpack_clock_date(cpack)
	out.valid_mask = b_readu8(buf, off + 36)
	out.door_broken_mask = b_readu8(buf, off + 37)
	out.door_damaged_mask = b_readu8(buf, off + 38)
	out.window_broken_mask = b_readu8(buf, off + 39)
	out.broken_off_count = b_readu8(buf, off + 40)
	out.dirt_u8 = b_readu8(buf, off + 41)
	out.door_angle_0 = b_readu8(buf, off + 42)
	out.door_angle_1 = b_readu8(buf, off + 43)
	out.door_angle_2 = b_readu8(buf, off + 44)
	out.door_angle_3 = b_readu8(buf, off + 45)
	out.door_angle_4 = b_readu8(buf, off + 46)
	out.door_angle_5 = b_readu8(buf, off + 47)
	return true
end

local function find_stream_a_bracket(
	buf: buffer, head: number, count: number, cap: number, stride: number,
	t_cursor: number, diff: (number, number) -> number, out: any?
)
	local t_cur = norm_u32(t_cursor)
	if count == 0 then
		return fill_bracket(out, false, -1, -1, 0.0, false, false, false, 0, 0, 0, 0, 0)
	end
	local off0 = (head % cap) * stride
	local oldest_t = b_readu32(buf, off0)
	if count == 1 then
		local d = diff(t_cur, oldest_t)
		local seg = b_readu16(buf, off0 + 4)
		return fill_bracket(out, true, 0, 0, 0.0, true, d < 0, d > 0, oldest_t, oldest_t, seg, seg, 0)
	end
	local d_old = diff(t_cur, oldest_t)
	if d_old <= 0 then
		local seg = b_readu16(buf, off0 + 4)
		return fill_bracket(out, true, 0, 0, 0.0, true, d_old < 0, false, oldest_t, oldest_t, seg, seg, 0)
	end
	local last_idx = count - 1
	local offn = ((head + last_idx) % cap) * stride
	local newest_t = b_readu32(buf, offn)
	local d_new = diff(t_cur, newest_t)
	if d_new >= 0 then
		local seg = b_readu16(buf, offn + 4)
		return fill_bracket(out, true, last_idx, last_idx, 0.0, true, false, d_new > 0, newest_t, newest_t, seg, seg, 0)
	end

	local lo, hi = 0, last_idx
	while lo + 1 < hi do
		local mid = m_floor((lo + hi) * 0.5)
		if diff(b_readu32(buf, ((head + mid) % cap) * stride), t_cur) <= 0 then
			lo = mid
		else
			hi = mid
		end
	end
	local lo_off = ((head + lo) % cap) * stride
	local hi_off = ((head + hi) % cap) * stride
	local t0, t1 = b_readu32(buf, lo_off), b_readu32(buf, hi_off)
	local span = diff(t1, t0)
	local u = (span > 0) and (diff(t_cur, t0) / span) or 0.0
	if u < 0.0 then u = 0.0 elseif u > 1.0 then u = 1.0 end
	local seg0, seg1 = b_readu16(buf, lo_off + 4), b_readu16(buf, hi_off + 4)
	local same_seg = (seg0 == seg1) and (band(b_readu16(buf, hi_off + 6), INTERP_BREAK_MASK) == 0)
	return fill_bracket(out, true, lo, hi, u, same_seg, false, false, t0, t1, seg0, seg1, span)
end

function RingBuf:find_self_bracket(t_cursor: number, out: any?)
	return find_stream_a_bracket(self.self_buf, self.self_head, self.self_count, M.SELF_CAP, M.SELF_STRIDE, t_cursor, self.u32_diff, out)
end

function RingBuf:find_world_bracket(t_cursor: number, out: any?)
	return find_stream_a_bracket(self.world_buf, self.world_head, self.world_count, M.WORLD_CAP, M.WORLD_STRIDE, t_cursor, self.u32_diff, out)
end

local function bsearch_le(buf: buffer, head: number, count: number, cap: number, stride: number, t_cur: number, diff: (number, number) -> number): number
	if count == 0 then
		return -1
	end
	if diff(b_readu32(buf, (head % cap) * stride), t_cur) > 0 then
		return -1
	end
	local lo, hi = 0, count - 1
	if diff(b_readu32(buf, ((head + hi) % cap) * stride), t_cur) <= 0 then
		return hi
	end
	while lo + 1 < hi do
		local mid = m_floor((lo + hi) * 0.5)
		if diff(b_readu32(buf, ((head + mid) % cap) * stride), t_cur) <= 0 then
			lo = mid
		else
			hi = mid
		end
	end
	return lo
end

-- Returns the segment id matching the sample at or before t_cursor inside a bracket.
function RingBuf:bracket_segment(seg0: number, seg1: number, t_cursor: number, t1: number): number
	if seg0 == seg1 or self.u32_diff(norm_u32(t_cursor), norm_u32(t1)) >= 0 then
		return seg1
	end
	return seg0
end

-- Strictly stays inside segment_id; callers crossing a bracket boundary must pass bracket_segment().
function RingBuf:find_sparse_at_or_before(
	slot_id: number, slot_gen: number, segment_id: number,
	t_cursor: number, out: any?, max_scan: number?
): boolean
	local pos = bsearch_le(self.sparse_buf, self.sparse_head, self.sparse_count, M.SPARSE_CAP, M.SPARSE_STRIDE, norm_u32(t_cursor), self.u32_diff)
	if pos < 0 then
		return false
	end
	local buf, head = self.sparse_buf, self.sparse_head
	local target_sid, target_gen, target_seg = clamp_int(slot_id, 0, 255), band(norm_u16(slot_gen), SLOT_GEN_MASK), norm_u16(segment_id)
	local limit = (max_scan ~= nil and max_scan > 0) and max_scan or M.SPARSE_MAX_SCAN
	local stop = (pos - limit + 1 > 0) and (pos - limit + 1) or 0
	for i = pos, stop, -1 do
		local off = ((head + i) % M.SPARSE_CAP) * M.SPARSE_STRIDE
		if b_readu16(buf, off + 4) ~= target_seg then
			return false
		end
		if b_readu8(buf, off + 6) == target_sid and band(b_readu16(buf, off + 8), SLOT_GEN_MASK) == target_gen then
			if out ~= nil then
				self:read_sparse(i, out)
			end
			return true
		end
	end
	return false
end

function RingBuf:find_sparse_clock_at_or_before(segment_id: number, t_cursor: number, out: any?, max_scan: number?): boolean
	local pos = bsearch_le(self.sparse_buf, self.sparse_head, self.sparse_count, M.SPARSE_CAP, M.SPARSE_STRIDE, norm_u32(t_cursor), self.u32_diff)
	if pos < 0 then
		return false
	end
	local buf, head = self.sparse_buf, self.sparse_head
	local target_seg = norm_u16(segment_id)
	local limit = (max_scan ~= nil and max_scan > 0) and max_scan or M.SPARSE_MAX_SCAN
	local stop = (pos - limit + 1 > 0) and (pos - limit + 1) or 0
	for i = pos, stop, -1 do
		local off = ((head + i) % M.SPARSE_CAP) * M.SPARSE_STRIDE
		if b_readu16(buf, off + 4) ~= target_seg then
			return false
		end
		if band(b_readu8(buf, off + 7), M.EV_CLOCK) ~= 0 then
			if out ~= nil then
				self:read_sparse(i, out)
			end
			return true
		end
	end
	return false
end

function RingBuf:truncate_after(t_cursor: number): (number, number, number)
	local t_cur, diff = norm_u32(t_cursor), self.u32_diff
	self.world_pending, self.world_pending_count = false, 0

	local new_self = bsearch_le(self.self_buf, self.self_head, self.self_count, M.SELF_CAP, M.SELF_STRIDE, t_cur, diff) + 1
	local drop_self = self.self_count - new_self
	self.self_count = new_self
	if new_self == 0 then self.self_head = 0 end

	local new_world = bsearch_le(self.world_buf, self.world_head, self.world_count, M.WORLD_CAP, M.WORLD_STRIDE, t_cur, diff) + 1
	local drop_world = self.world_count - new_world
	self.world_count = new_world
	if new_world == 0 then self.world_head = 0 end

	local new_sparse = bsearch_le(self.sparse_buf, self.sparse_head, self.sparse_count, M.SPARSE_CAP, M.SPARSE_STRIDE, t_cur, diff) + 1
	local drop_sparse = self.sparse_count - new_sparse
	self.sparse_count = new_sparse
	if new_sparse == 0 then self.sparse_head = 0 end

	reset_sparse_tracking(self.self_sparse_state)
	for i = 1, M.WORLD_MAX_ENTITIES do
		reset_sparse_tracking(self.world_slots[i])
	end
	self.last_clock_valid, self.last_clock_t, self.last_clock_m, self.last_clock_packed = false, 0, -1, 0
	return drop_self, drop_world, drop_sparse
end

return M
