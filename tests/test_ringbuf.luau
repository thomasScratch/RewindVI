--!nonstrict
-- tests/test_ringbuf.luau — Offline unit tests for rewindvi_ringbuf (Format C-v2 binary layout + BeamNG Stream B).
-- Run with: .\tools\bin\luau.exe tests\test_ringbuf.luau

local RingBufMod = require("../src/lib/rewindvi_ringbuf")

local passed = 0
local failed = 0

local function assert_eq(got: any, exp: any, msg: string)
	if got ~= exp then
		failed += 1
		error(string.format("FAIL: %s (got=%s, expected=%s)", msg, tostring(got), tostring(exp)), 2)
	end
	passed += 1
end

local function assert_near(got: number, exp: number, eps: number, msg: string)
	if math.abs(got - exp) > eps then
		failed += 1
		error(string.format("FAIL: %s (got=%.6f, expected=%.6f, eps=%.6f)", msg, got, exp, eps), 2)
	end
	passed += 1
end

local function assert_true(cond: boolean, msg: string)
	if not cond then
		failed += 1
		error("FAIL: " .. msg, 2)
	end
	passed += 1
end

local function test_exact_sizes()
	local rb = RingBufMod.new()
	assert_eq(RingBufMod.SELF_CAP, 6144, "SELF_CAP == 6144")
	assert_eq(RingBufMod.SELF_STRIDE, 52, "SELF_STRIDE == 52")
	assert_eq(RingBufMod.SELF_BYTES, 319488, "SELF_BYTES == 6144*52")
	assert_eq(RingBufMod.WORLD_CAP, 3072, "WORLD_CAP == 3072")
	assert_eq(RingBufMod.WORLD_MAX_ENTITIES, 32, "WORLD_MAX_ENTITIES == 32")
	assert_eq(RingBufMod.WORLD_STRIDE, 1036, "WORLD_STRIDE == 12+32*32")
	assert_eq(RingBufMod.WORLD_BYTES, 3182592, "WORLD_BYTES == 3072*1036")
	assert_eq(RingBufMod.SPARSE_CAP, 8192, "SPARSE_CAP == 8192")
	assert_eq(RingBufMod.SPARSE_STRIDE, 48, "SPARSE_STRIDE == 48")
	assert_eq(RingBufMod.SPARSE_BYTES, 393216, "SPARSE_BYTES == 8192*48")
	assert_eq(RingBufMod.TOTAL_BUFFER_BYTES, 3895296, "TOTAL_BUFFER_BYTES == 3,895,296 (3.715 MiB)")
	assert_eq(rb:memory_bytes(), 3895296, "rb:memory_bytes() exact")
	assert_eq(buffer.len(rb.self_buf), 319488, "self_buf len exact")
	assert_eq(buffer.len(rb.world_buf), 3182592, "world_buf len exact")
	assert_eq(buffer.len(rb.sparse_buf), 393216, "sparse_buf len exact")
	assert_true(rb:memory_bytes() <= 4 * 1024 * 1024, "total buffer <= 4.0 MiB")
	assert_true(rb:memory_bytes() / 16777216 < 0.24, "buffer < 24% of 16 MiB VM cap")
	local sn, wn, spn = rb:counts()
	assert_eq(sn, 0, "initial self count 0")
	assert_eq(wn, 0, "initial world count 0")
	assert_eq(spn, 0, "initial sparse count 0")
	assert_eq(rb:self_oldest_t(), nil, "empty self oldest nil")
	assert_eq(rb:self_newest_t(), nil, "empty self newest nil")
	assert_eq(rb:world_oldest_t(), nil, "empty world oldest nil")
	assert_eq(rb:world_newest_t(), nil, "empty world newest nil")
end

local function test_slot_tag_and_midnight_date_packing()
	local tag = RingBufMod.pack_slot_tag(32, 1023)
	local sid, sgen = RingBufMod.unpack_slot_tag(tag)
	assert_eq(sid, 32, "slot_id 32 roundtrip")
	assert_eq(sgen, 1023, "slot_gen 1023 roundtrip")

	local tag_max = RingBufMod.pack_slot_tag(63, 1023)
	local sm, gm = RingBufMod.unpack_slot_tag(tag_max)
	assert_eq(sm, 63, "slot_id 63 roundtrip")
	assert_eq(gm, 1023, "slot_gen 1023 max roundtrip")

	local tag0 = RingBufMod.pack_slot_tag(0, 0)
	local s0, g0 = RingBufMod.unpack_slot_tag(tag0)
	assert_eq(s0, 0, "slot_id 0 roundtrip")
	assert_eq(g0, 0, "slot_gen 0 roundtrip")

	local gk = RingBufMod.pack_gen_kind(777, RingBufMod.ENT_KIND_OBJ)
	local gg, kd = RingBufMod.unpack_gen_kind(gk)
	assert_eq(gg, 777, "gen_kind gen roundtrip")
	assert_eq(kd, RingBufMod.ENT_KIND_OBJ, "gen_kind kind roundtrip")

	-- Pre-midnight New Year's Eve -> post-midnight New Year's Day
	local p1 = RingBufMod.pack_clock_date(23, 59, 59, 31, 12, 2026)
	local h1, m1, s1, d1, mo1, y1 = RingBufMod.unpack_clock_date(p1)
	assert_eq(h1, 23, "NYE hour")
	assert_eq(m1, 59, "NYE minute")
	assert_eq(s1, 59, "NYE second")
	assert_eq(d1, 31, "NYE day")
	assert_eq(mo1, 12, "NYE month")
	assert_eq(y1, 2026, "NYE year")

	local p2 = RingBufMod.pack_clock_date(0, 0, 0, 1, 1, 2027)
	local h2, m2, s2, d2, mo2, y2 = RingBufMod.unpack_clock_date(p2)
	assert_eq(h2, 0, "NYD hour")
	assert_eq(m2, 0, "NYD minute")
	assert_eq(s2, 0, "NYD second")
	assert_eq(d2, 1, "NYD day")
	assert_eq(mo2, 1, "NYD month")
	assert_eq(y2, 2027, "NYD year")

	local pmax = RingBufMod.pack_clock_date(23, 59, 59, 31, 12, 2063)
	local _, _, _, _, _, ymax = RingBufMod.unpack_clock_date(pmax)
	assert_eq(ymax, 2063, "max year 2063")
end

local function test_self_roundtrip_and_u32_wrap()
	local rb = RingBufMod.new()
	local br = {}
	local s0, s1 = {}, {}

	-- Push across 0xFFFFFFFF -> 0x00000000 wrap boundary with Format C-v2 self ext fields
	local stamps = { 0xFFFFFFC0, 0xFFFFFFE0, 0x00000000, 0x00000020, 0x00000040 }
	for i, t in ipairs(stamps) do
		rb:push_self(
			t, 1, 0,
			i * 10.5, -i * 2.25, 50.0,
			0x12345678 + i,
			i * 100, -i * 50, 0,
			i * 10, -i * 20, 30,
			bit32.bor(RingBufMod.STATE_EXISTS, RingBufMod.STATE_VEL_OK, RingBufMod.STATE_QUAT_OK),
			0,
			i * -1234, i * 500, i * 777, RingBufMod.SELF_EXT_STEER_OK
		)
	end
	assert_eq(rb:self_oldest_t(), 0xFFFFFFC0, "wrap oldest")
	assert_eq(rb:self_newest_t(), 0x00000040, "wrap newest")

	local ok, i0, i1, u, same_seg, oc, nc = rb:find_self_bracket(0xFFFFFFF0, br)
	assert_true(ok, "wrap bracket ok")
	assert_eq(i0, 1, "wrap idx0")
	assert_eq(i1, 2, "wrap idx1")
	assert_near(u, 0.5, 1e-6, "wrap u == 0.5")
	assert_true(same_seg, "wrap same_segment")
	assert_eq(oc, false, "not oldest clamped")
	assert_eq(nc, false, "not newest clamped")
	assert_true(rb:read_self_slot(i0, s0), "read s0")
	assert_true(rb:read_self_slot(i1, s1), "read s1")
	assert_eq(s0.t_stamp, 0xFFFFFFE0, "s0 t_stamp")
	assert_eq(s1.t_stamp, 0x00000000, "s1 t_stamp")
	assert_near(s1.px, 31.5, 1e-5, "s1 px")
	assert_eq(s1.quat_s3, 0x12345678 + 3, "s1 quat_s3")
	assert_eq(s1.vx, 300, "s1 vx")
	assert_eq(s1.vy, -150, "s1 vy")
	assert_eq(s1.steer_i16, -3702, "s1 steer_i16 roundtrip")
	assert_eq(s1.wheel_phase_u16, 1500, "s1 wheel_phase_u16 roundtrip")
	assert_eq(s1.gait_i16, 2331, "s1 gait_i16 roundtrip")
	assert_eq(s1.self_ext_flags, RingBufMod.SELF_EXT_STEER_OK, "s1 self_ext_flags roundtrip")

	local ok_old, oi0, oi1, _, _, is_oc, is_nc = rb:find_self_bracket(0xFFFFFFA0, br)
	assert_true(ok_old, "old clamp ok")
	assert_eq(oi0, 0, "old clamp i0")
	assert_eq(oi1, 0, "old clamp i1")
	assert_true(is_oc, "oldest clamped true")
	assert_eq(is_nc, false, "newest clamped false")

	local ok_new, ni0, ni1, _, _, is_oc2, is_nc2 = rb:find_self_bracket(0x00000090, br)
	assert_true(ok_new, "new clamp ok")
	assert_eq(ni0, 4, "new clamp i0")
	assert_eq(ni1, 4, "new clamp i1")
	assert_eq(is_oc2, false, "oldest clamped false")
	assert_true(is_nc2, "newest clamped true")

	rb:push_self(0x00000060, 2, RingBufMod.FLAG_DISCONT, 999, 0, 50, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	local ok_d, di0, di1, _, same_d = rb:find_self_bracket(0x00000050, br)
	assert_true(ok_d, "discont bracket ok")
	assert_eq(di0, 4, "discont idx0")
	assert_eq(di1, 5, "discont idx1")
	assert_eq(same_d, false, "same_segment false across segment/discont")

	rb:push_self(0x00000080, 2, 0, 0/0, math.huge, -math.huge, 0, 99999, -99999, 0/0, 0, 0, 0, RingBufMod.STATE_EXISTS, 0, 99999, -5, 0/0, 0)
	local bad = {}
	rb:read_self_slot(6, bad)
	assert_eq(bad.px, 0.0, "NaN px sanitized")
	assert_eq(bad.py, 0.0, "Inf py sanitized")
	assert_eq(bad.pz, 0.0, "-Inf pz sanitized")
	assert_eq(bad.vx, 32767, "overflow vx clamped")
	assert_eq(bad.vy, -32767, "underflow vy clamped")
	assert_eq(bad.vz, 0, "NaN vz sanitized")
	assert_eq(bad.steer_i16, 32767, "overflow steer_i16 clamped")
	assert_eq(bad.wheel_phase_u16, 0, "underflow wheel_phase_u16 clamped")
	assert_eq(bad.gait_i16, 0, "NaN gait_i16 sanitized")
end

local function test_ring_overwrite()
	local rb = RingBufMod.new()
	-- Overflow Self (6144 cap -> push 6164)
	for i = 0, 6163 do
		rb:push_self(i * 10, 1, 0, i, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	end
	local sn = rb:counts()
	assert_eq(sn, 6144, "self capped at 6144")
	assert_eq(rb:self_oldest_t(), 200, "self oldest evicted first 20")
	assert_eq(rb:self_newest_t(), 61630, "self newest intact")

	local br = {}
	local out = {}
	local ok, i0, i1, u = rb:find_self_bracket(50005, br)
	assert_true(ok, "full ring bsearch ok")
	rb:read_self_slot(i0, out)
	assert_eq(out.t_stamp, 50000, "full ring lo stamp")
	rb:read_self_slot(i1, out)
	assert_eq(out.t_stamp, 50010, "full ring hi stamp")
	assert_near(u, 0.5, 1e-6, "full ring u")

	-- Overflow World (3072 cap -> push 3082)
	for i = 0, 3081 do
		rb:begin_world_tick(i * 20, 1, 0)
		rb:write_world_entity(32, 0, i, 1, 2, 0, 0, 0, 0, 0, 0, 0, RingBufMod.pack_state_kind(RingBufMod.STATE_EXISTS, RingBufMod.ENT_KIND_OBJ))
		rb:commit_world_tick()
	end
	local _, wn = rb:counts()
	assert_eq(wn, 3072, "world capped at 3072")
	assert_eq(rb:world_oldest_t(), 200, "world oldest evicted first 10")
	assert_eq(rb:world_newest_t(), 3081 * 20, "world newest intact")
	local we = {}
	assert_true(rb:read_world_entity(3071, 0, we), "read newest slot 32 entity")
	assert_eq(we.slot_id, 32, "world entity slot_id 32 preserved")
	assert_eq(we.ent_kind, RingBufMod.ENT_KIND_OBJ, "world entity ent_kind OBJ preserved")

	-- Overflow Sparse (8192 cap -> push 8200)
	for i = 0, 8199 do
		rb:push_sparse_raw(i, 1, 0, RingBufMod.EV_HEARTBEAT, 0, 0, 100, 100, 100, 0, 123, 0)
	end
	local _, _, spn = rb:counts()
	assert_eq(spn, 8192, "sparse capped at 8192")
	local sp_first = {}
	local sp_last = {}
	rb:read_sparse(0, sp_first)
	rb:read_sparse(8191, sp_last)
	assert_eq(sp_first.t_stamp, 8, "sparse oldest evicted first 8")
	assert_eq(sp_last.t_stamp, 8199, "sparse newest intact")
end

local function test_truncate_after_all_streams()
	local rb = RingBufMod.new()
	local base = 0xFFFFFFE0
	for i = 0, 9 do
		local t = (base + i * 10) % 0x100000000
		rb:push_self(t, 1, 0, i, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
		rb:begin_world_tick(t, 1, 0)
		rb:write_world_entity(1, 0, i, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
		rb:commit_world_tick()
		rb:push_sparse_raw(t, 1, 0, RingBufMod.EV_HEARTBEAT, 0, 0, 1000 - i, 1000, 200, 0, 42, 0)
	end
	local cut = (base + 40) % 0x100000000
	local ds, dw, dsp = rb:truncate_after(cut)
	assert_eq(ds, 5, "dropped 5 self")
	assert_eq(dw, 5, "dropped 5 world")
	assert_eq(dsp, 5, "dropped 5 sparse")
	local sn, wn, spn = rb:counts()
	assert_eq(sn, 5, "5 self remain")
	assert_eq(wn, 5, "5 world remain")
	assert_eq(spn, 5, "5 sparse remain")
	assert_eq(rb:self_newest_t(), cut, "self newest == cut")
	assert_eq(rb:world_newest_t(), cut, "world newest == cut")

	local ds2, dw2, dsp2 = rb:truncate_after((base - 10) % 0x100000000)
	assert_eq(ds2, 5, "dropped remaining self")
	assert_eq(dw2, 5, "dropped remaining world")
	assert_eq(dsp2, 5, "dropped remaining sparse")
	local sn2, wn2, spn2 = rb:counts()
	assert_eq(sn2, 0, "self empty")
	assert_eq(wn2, 0, "world empty")
	assert_eq(spn2, 0, "sparse empty")
end

local function test_stream_b_policy_and_33_entities_interleaved()
	local rb = RingBufMod.new()
	local ext = {
		ent_kind = RingBufMod.ENT_KIND_VEH,
		petrol_hp = 750.0,
		valid_mask = 0xFF,
		door_broken_mask = 0,
		door_damaged_mask = 0,
		window_broken_mask = 0,
		broken_off_count = 0,
		dirt_u8 = 12,
		door_angle_0 = 0, door_angle_1 = 0, door_angle_2 = 0, door_angle_3 = 0, door_angle_4 = 0, door_angle_5 = 0,
	}

	local wrote, ev = rb:maybe_push_sparse(0, 1, 0, 0, 0, 1000, 1000, 200, 0, 0xAAAA, 23, 59, 55, 31, 12, 2026, ext)
	assert_true(wrote, "t=0 seg_start wrote")
	assert_true(bit32.band(ev, RingBufMod.EV_SEG_START) ~= 0, "EV_SEG_START set")
	assert_true(bit32.band(ev, RingBufMod.EV_CLOCK) ~= 0, "EV_CLOCK set on seg_start")

	-- Immediate EV_PARTS when door breaks (must NOT wait for 200ms HP cooldown!)
	ext.door_broken_mask = 0x02
	ext.broken_off_count = 1
	local w_pt, ev_pt = rb:maybe_push_sparse(50, 1, 0, 0, 0, 1000, 1000, 200, 0, 0xAAAA, 23, 59, 55, 31, 12, 2026, ext)
	assert_true(w_pt, "door break emits immediately")
	assert_true(bit32.band(ev_pt, RingBufMod.EV_PARTS) ~= 0, "EV_PARTS set")

	-- t=100 ms: only clock_s changed -> throttled
	local w_clk1 = rb:maybe_push_sparse(100, 1, 0, 0, 0, 1000, 1000, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026, ext)
	assert_eq(w_clk1, false, "clock_s at 100ms throttled")

	-- t=150 ms: sub-deadband HP change (< 1.0) -> ignored
	local w_dead = rb:maybe_push_sparse(150, 1, 0, 0, 0, 999.5, 999.6, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026, ext)
	assert_eq(w_dead, false, "HP delta < 1.0 ignored")

	-- t=160 ms: first real damage -> writes immediately
	local w_d1, ev_d1 = rb:maybe_push_sparse(160, 1, 0, 0, 0, 990, 1000, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026, ext)
	assert_true(w_d1, "first dmg writes immediately")
	assert_true(bit32.band(ev_d1, RingBufMod.EV_DMG_DELTA) ~= 0, "EV_DMG_DELTA set")
	assert_eq(bit32.band(ev_d1, RingBufMod.EV_CLOCK), 0, "no EV_CLOCK inside 500ms")

	-- t=260 ms: cooldown blocks HP delta
	local w_d2 = rb:maybe_push_sparse(260, 1, 0, 0, 0, 970, 1000, 200, 0, 0xAAAA, 23, 59, 57, 31, 12, 2026, ext)
	assert_eq(w_d2, false, "200ms dmg cooldown blocks t=260")

	-- t=360 ms: cooldown elapsed -> emits drop
	local w_d3, ev_d3 = rb:maybe_push_sparse(360, 1, 0, 0, 0, 960, 1000, 200, 0, 0xAAAA, 23, 59, 57, 31, 12, 2026, ext)
	assert_true(w_d3, "dmg emits once 200ms elapsed")
	assert_true(bit32.band(ev_d3, RingBufMod.EV_DMG_DELTA) ~= 0, "EV_DMG_DELTA set after cooldown")

	-- t=500 ms: heartbeat + midnight clock update + verify 48B ext roundtrip
	ext.door_angle_4 = 180
	ext.window_broken_mask = 0x05
	ext.petrol_hp = 610.5
	local w_hb, ev_hb = rb:maybe_push_sparse(500, 1, 0, 0, 0, 960, 1000, 200, 0, 0xAAAA, 0, 0, 0, 1, 1, 2027, ext)
	assert_true(w_hb, "500ms self heartbeat + clock_m change writes")
	assert_true(bit32.band(ev_hb, RingBufMod.EV_HEARTBEAT) ~= 0, "EV_HEARTBEAT set")
	assert_true(bit32.band(ev_hb, RingBufMod.EV_CLOCK) ~= 0, "EV_CLOCK set at 500ms/midnight")

	local sp_clk = {}
	assert_true(rb:find_sparse_clock_at_or_before(1, 500, sp_clk), "find new clock")
	assert_eq(sp_clk.clock_h, 0, "after midnight h == 0")
	assert_eq(sp_clk.clock_day, 1, "after midnight day == 1")
	assert_eq(sp_clk.clock_yr, 2027, "after midnight yr == 2027")
	assert_near(sp_clk.petrol_hp, 610.5, 1e-4, "petrol_hp 48B roundtrip")
	assert_eq(sp_clk.door_broken_mask, 0x02, "door_broken_mask roundtrip")
	assert_eq(sp_clk.window_broken_mask, 0x05, "window_broken_mask roundtrip")
	assert_eq(sp_clk.broken_off_count, 1, "broken_off_count roundtrip")
	assert_eq(sp_clk.door_angle_4, 180, "door_angle_4 roundtrip")
	assert_eq(sp_clk.valid_mask, 0xFF, "valid_mask roundtrip")

	-- 2) 33 interleaved entities (slot 0 self + slots 1..32 world)
	local rb2 = RingBufMod.new()
	local gens = {}
	for w = 1, 32 do
		local kind = (w <= 16) and RingBufMod.ENT_KIND_VEH or ((w <= 26) and RingBufMod.ENT_KIND_PED or RingBufMod.ENT_KIND_OBJ)
		local sid = rb2:world_acquire("ent_" .. w, 1000 + w, 0, 32, kind, kind == RingBufMod.ENT_KIND_OBJ)
		assert_eq(sid, w, "world slot allocated " .. w)
		gens[w] = rb2:world_get(sid).gen
	end
	for tick = 0, 20 do
		local t = tick * 200
		local hr = (tick < 10) and 23 or 0
		local mn = (tick < 10) and 59 or 0
		local dy = (tick < 10) and 31 or 1
		local mo = (tick < 10) and 12 or 1
		local yr = (tick < 10) and 2026 or 2027
		rb2:maybe_push_sparse(t, 3, 0, 0, RingBufMod.MODE_IN_VEH, 1000 - tick * 5, 1000, 200, 0, 999, hr, mn, tick % 60, dy, mo, yr)
		for w = 1, 32 do
			rb2:maybe_push_sparse(
				t, 3, w, gens[w], 0,
				1000 - tick * (w + 1), 900 - tick * 2, 100,
				(tick >= 5 and w == 29) and 0x0105 or 0,
				1000 + w, hr, mn, tick % 60, dy, mo, yr
			)
		end
	end
	local out = {}
	assert_true(rb2:find_sparse_at_or_before(29, gens[29], 3, 1100, out), "found slot 29 at t<=1100")
	assert_eq(out.t_stamp, 1000, "slot 29 t_stamp == 1000")
	assert_near(out.body_hp, 1000 - 5 * 30, 1e-4, "slot 29 body_hp exact")
	assert_eq(out.tyre_mask, 0x0105, "slot 29 tyre_mask (burst+destroyed) popped")
	assert_eq(out.model_u32, 1029, "slot 29 model_u32")
	assert_eq(rb2:find_sparse_at_or_before(29, (gens[29] + 1) % 1024, 3, 1100, out), false, "wrong gen rejected")
	assert_eq(rb2:find_sparse_at_or_before(29, gens[29], 4, 1100, out), false, "wrong segment rejected")
end

local function test_world_slot_gen_wrap_detached_priority_and_lru()
	local rb = RingBufMod.new()
	local base = 0xFFFFFFF0
	-- Fill 32 slots; make slot 1 a protected detached part!
	rb:world_acquire("detached_door", 501, (base + 1) % 0x100000000, 32, RingBufMod.ENT_KIND_OBJ, true)
	for i = 2, 32 do
		rb:world_acquire("h_" .. i, 500 + i, (base + i) % 0x100000000, 32, RingBufMod.ENT_KIND_VEH, false)
	end
	-- Acquiring h_33 must skip protected slot 1 and evict oldest non-detached slot 2!
	local evicted = rb:world_acquire("h_33", 999, (base + 100) % 0x100000000, 32, RingBufMod.ENT_KIND_VEH, false)
	assert_eq(evicted, 2, "LRU protected detached slot 1 and evicted slot 2")
	assert_eq(rb:world_get(1).handle, "detached_door", "detached slot 1 kept alive")
	assert_eq(rb:world_get(2).gen, 1, "gen bumped to 1 on eviction")
	assert_eq(rb:world_match(2, 0, 502, "h_2"), false, "old gen/model rejected")
	assert_true(rb:world_match(2, 1, 999, "h_33"), "new gen/model matched")

	-- Wrap gen modulo 1024 via repeated release/acquire cycles
	for step = 1, 1024 do
		rb:world_release(2)
		local sid = rb:world_acquire("wrap_" .. step, 2000 + step, 1000 + step, 32, RingBufMod.ENT_KIND_VEH, false)
		assert_eq(sid, 2, "re-acquire slot 2")
	end
	assert_eq(rb:world_get(2).gen, 1, "slot_gen wrapped mod 1024")

	rb:world_release(2)
	assert_eq(rb:world_get(2).gen, 2, "release bumps gen 1 -> 2")
	assert_eq(rb:world_match(2, 2, 2000 + 1024, "wrap_1024"), false, "inactive slot never matches")

	-- Same handle reused with DIFFERENT model_u32 bumps gen!
	rb:world_acquire("same_h", 111, 5000)
	local g_before = rb:world_get(2).gen
	rb:world_acquire("same_h", 222, 5001)
	assert_eq(rb:world_get(2).gen, (g_before + 1) % 1024, "handle reuse with different model bumps gen")
	assert_eq(rb:world_match(2, g_before, 111, "same_h"), false, "stale model rejected")
	assert_true(rb:world_match(2, (g_before + 1) % 1024, 222, "same_h"), "new model accepted")
end

test_exact_sizes()
test_slot_tag_and_midnight_date_packing()
test_self_roundtrip_and_u32_wrap()
test_ring_overwrite()
test_truncate_after_all_streams()
test_stream_b_policy_and_33_entities_interleaved()
test_world_slot_gen_wrap_detached_priority_and_lru()

print(string.format("test_ringbuf PASS (%d assertions passed, %d failed)", passed, failed))
