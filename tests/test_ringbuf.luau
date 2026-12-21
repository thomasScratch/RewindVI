--!nonstrict
-- tests/test_ringbuf.luau — Offline unit tests for rewindvi_ringbuf (Format C binary layout + Stream B).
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
	assert_eq(RingBufMod.SELF_BYTES, 270336, "SELF_BYTES == 6144*44")
	assert_eq(RingBufMod.WORLD_BYTES, 2146304, "WORLD_BYTES == 4096*524")
	assert_eq(RingBufMod.SPARSE_BYTES, 262144, "SPARSE_BYTES == 8192*32")
	assert_eq(RingBufMod.TOTAL_BUFFER_BYTES, 2678784, "TOTAL_BUFFER_BYTES == 2,678,784")
	assert_eq(rb:memory_bytes(), 2678784, "rb:memory_bytes() exact")
	assert_eq(buffer.len(rb.self_buf), 270336, "self_buf len exact")
	assert_eq(buffer.len(rb.world_buf), 2146304, "world_buf len exact")
	assert_eq(buffer.len(rb.sparse_buf), 262144, "sparse_buf len exact")
	assert_true(rb:memory_bytes() / 16777216 < 0.16, "buffer < 16% of 16 MiB VM cap")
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
	local tag = RingBufMod.pack_slot_tag(16, 2047)
	local sid, sgen = RingBufMod.unpack_slot_tag(tag)
	assert_eq(sid, 16, "slot_id 16 roundtrip")
	assert_eq(sgen, 2047, "slot_gen 2047 roundtrip")

	local tag0 = RingBufMod.pack_slot_tag(0, 0)
	local s0, g0 = RingBufMod.unpack_slot_tag(tag0)
	assert_eq(s0, 0, "slot_id 0 roundtrip")
	assert_eq(g0, 0, "slot_gen 0 roundtrip")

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

	-- Push across 0xFFFFFFFF -> 0x00000000 wrap boundary
	local stamps = { 0xFFFFFFC0, 0xFFFFFFE0, 0x00000000, 0x00000020, 0x00000040 }
	for i, t in ipairs(stamps) do
		rb:push_self(
			t,
			1,
			0,
			i * 10.5,
			-i * 2.25,
			50.0,
			0x12345678 + i,
			i * 100,
			-i * 50,
			0,
			i * 10,
			-i * 20,
			30,
			bit32.bor(RingBufMod.STATE_EXISTS, RingBufMod.STATE_VEL_OK, RingBufMod.STATE_QUAT_OK)
		)
	end
	assert_eq(rb:self_oldest_t(), 0xFFFFFFC0, "wrap oldest")
	assert_eq(rb:self_newest_t(), 0x00000040, "wrap newest")

	-- Query right before wrap (0xFFFFFFF0 is halfway between 0xFFFFFFE0 and 0x00000000)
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

	-- Oldest & newest clamping across wrap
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

	-- Discontinuity / segment boundary detection
	rb:push_self(0x00000060, 2, RingBufMod.FLAG_DISCONT, 999, 0, 50, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	local ok_d, di0, di1, _, same_d = rb:find_self_bracket(0x00000050, br)
	assert_true(ok_d, "discont bracket ok")
	assert_eq(di0, 4, "discont idx0")
	assert_eq(di1, 5, "discont idx1")
	assert_eq(same_d, false, "same_segment false across segment/discont")

	-- Sanitize NaN / Inf / overflow i16
	rb:push_self(0x00000080, 2, 0, 0/0, math.huge, -math.huge, 0, 99999, -99999, 0/0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	local bad = {}
	rb:read_self_slot(6, bad)
	assert_eq(bad.px, 0.0, "NaN px sanitized")
	assert_eq(bad.py, 0.0, "Inf py sanitized")
	assert_eq(bad.pz, 0.0, "-Inf pz sanitized")
	assert_eq(bad.vx, 32767, "overflow vx clamped")
	assert_eq(bad.vy, -32767, "underflow vy clamped")
	assert_eq(bad.vz, 0, "NaN vz sanitized")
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

	-- Overflow World (4096 cap -> push 4106)
	for i = 0, 4105 do
		rb:begin_world_tick(i * 20, 1, 0)
		rb:write_world_entity(1, 0, i, 1, 2, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
		rb:commit_world_tick()
	end
	local _, wn = rb:counts()
	assert_eq(wn, 4096, "world capped at 4096")
	assert_eq(rb:world_oldest_t(), 200, "world oldest evicted first 10")
	assert_eq(rb:world_newest_t(), 4105 * 20, "world newest intact")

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
	-- Cut at base + 40 (0x00000008): keep i=0..4 (5 items), drop i=5..9 (5 items)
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

	-- Truncate earlier than oldest clears all 3 cleanly
	local ds2, dw2, dsp2 = rb:truncate_after((base - 10) % 0x100000000)
	assert_eq(ds2, 5, "dropped remaining self")
	assert_eq(dw2, 5, "dropped remaining world")
	assert_eq(dsp2, 5, "dropped remaining sparse")
	local sn2, wn2, spn2 = rb:counts()
	assert_eq(sn2, 0, "self empty")
	assert_eq(wn2, 0, "world empty")
	assert_eq(spn2, 0, "sparse empty")
end

local function test_stream_b_policy_and_17_cars_interleaved()
	local rb = RingBufMod.new()

	-- 1) Self clock throttle + 200 ms damage cooldown + midnight date
	local wrote, ev = rb:maybe_push_sparse(0, 1, 0, 0, 0, 1000, 1000, 200, 0, 0xAAAA, 23, 59, 55, 31, 12, 2026)
	assert_true(wrote, "t=0 seg_start wrote")
	assert_true(bit32.band(ev, RingBufMod.EV_SEG_START) ~= 0, "EV_SEG_START set")
	assert_true(bit32.band(ev, RingBufMod.EV_CLOCK) ~= 0, "EV_CLOCK set on seg_start")

	-- t=100 ms: only clock_s changed -> must NOT write!
	local w_clk1 = rb:maybe_push_sparse(100, 1, 0, 0, 0, 1000, 1000, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026)
	assert_eq(w_clk1, false, "clock_s at 100ms throttled")

	-- t=150 ms: sub-deadband HP change (< 1.0) -> must NOT write!
	local w_dead = rb:maybe_push_sparse(150, 1, 0, 0, 0, 999.5, 999.6, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026)
	assert_eq(w_dead, false, "HP delta < 1.0 ignored")

	-- t=160 ms: first real damage -> writes immediately
	local w_d1, ev_d1 = rb:maybe_push_sparse(160, 1, 0, 0, 0, 990, 1000, 200, 0, 0xAAAA, 23, 59, 56, 31, 12, 2026)
	assert_true(w_d1, "first dmg writes immediately")
	assert_true(bit32.band(ev_d1, RingBufMod.EV_DMG_DELTA) ~= 0, "EV_DMG_DELTA set")
	assert_eq(bit32.band(ev_d1, RingBufMod.EV_CLOCK), 0, "no EV_CLOCK inside 500ms")

	-- t=260 ms (100 ms after dmg1): cooldown MUST suppress HP delta!
	local w_d2 = rb:maybe_push_sparse(260, 1, 0, 0, 0, 970, 1000, 200, 0, 0xAAAA, 23, 59, 57, 31, 12, 2026)
	assert_eq(w_d2, false, "200ms dmg cooldown blocks t=260")

	-- t=360 ms (200 ms after dmg1): cooldown elapsed -> emits accumulated drop (990 -> 960)
	local w_d3, ev_d3 = rb:maybe_push_sparse(360, 1, 0, 0, 0, 960, 1000, 200, 0, 0xAAAA, 23, 59, 57, 31, 12, 2026)
	assert_true(w_d3, "dmg emits once 200ms elapsed")
	assert_true(bit32.band(ev_d3, RingBufMod.EV_DMG_DELTA) ~= 0, "EV_DMG_DELTA set after cooldown")

	-- t=500 ms: heartbeat + midnight clock update
	local w_hb, ev_hb = rb:maybe_push_sparse(500, 1, 0, 0, 0, 960, 1000, 200, 0, 0xAAAA, 0, 0, 0, 1, 1, 2027)
	assert_true(w_hb, "500ms self heartbeat + clock_m change writes")
	assert_true(bit32.band(ev_hb, RingBufMod.EV_HEARTBEAT) ~= 0, "EV_HEARTBEAT set")
	assert_true(bit32.band(ev_hb, RingBufMod.EV_CLOCK) ~= 0, "EV_CLOCK set at 500ms/midnight")

	local sp_clk = {}
	assert_true(rb:find_sparse_clock_at_or_before(1, 450, sp_clk), "find old clock")
	assert_eq(sp_clk.clock_day, 31, "before midnight day == 31")
	assert_eq(sp_clk.clock_yr, 2026, "before midnight yr == 2026")
	assert_true(rb:find_sparse_clock_at_or_before(1, 500, sp_clk), "find new clock")
	assert_eq(sp_clk.clock_h, 0, "after midnight h == 0")
	assert_eq(sp_clk.clock_day, 1, "after midnight day == 1")
	assert_eq(sp_clk.clock_mon, 1, "after midnight mon == 1")
	assert_eq(sp_clk.clock_yr, 2027, "after midnight yr == 2027")

	-- 2) 17 interleaved entities (slot 0 self + slots 1..16 world cars)
	local rb2 = RingBufMod.new()
	local gens = {}
	for w = 1, 16 do
		local sid = rb2:world_acquire("car_" .. w, 1000 + w, 0)
		assert_eq(sid, w, "world slot allocated " .. w)
		gens[w] = rb2:world_get(sid).gen
	end
	for tick = 0, 20 do
		local t = tick * 200 -- every 200ms: all 17 cars burning!
		local hr = (tick < 10) and 23 or 0
		local mn = (tick < 10) and 59 or 0
		local dy = (tick < 10) and 31 or 1
		local mo = (tick < 10) and 12 or 1
		local yr = (tick < 10) and 2026 or 2027
		rb2:maybe_push_sparse(t, 3, 0, 0, RingBufMod.MODE_IN_VEH, 1000 - tick * 5, 1000, 200, 0, 999, hr, mn, tick % 60, dy, mo, yr)
		for w = 1, 16 do
			rb2:maybe_push_sparse(
				t,
				3,
				w,
				gens[w],
				0,
				1000 - tick * (w + 1),
				900 - tick * 2,
				100,
				(tick >= 5 and w == 7) and 0x05 or 0,
				1000 + w,
				hr,
				mn,
				tick % 60,
				dy,
				mo,
				yr
			)
		end
	end
	-- Lookup specific car 7 at t = 1100 (should return t = 1000 tick=5)
	local out = {}
	assert_true(rb2:find_sparse_at_or_before(7, gens[7], 3, 1100, out), "found car 7 at t<=1100")
	assert_eq(out.t_stamp, 1000, "car 7 t_stamp == 1000")
	assert_near(out.body_hp, 1000 - 5 * 8, 1e-4, "car 7 body_hp exact")
	assert_eq(out.tyre_mask, 0x05, "car 7 tyre_mask popped")
	assert_eq(out.model_u32, 1007, "car 7 model_u32")
	-- Wrong gen must NOT match!
	assert_eq(rb2:find_sparse_at_or_before(7, (gens[7] + 1) % 2048, 3, 1100, out), false, "wrong gen rejected")
	-- Wrong segment must NOT match!
	assert_eq(rb2:find_sparse_at_or_before(7, gens[7], 4, 1100, out), false, "wrong segment rejected")

	-- World older-than-Self clamp test
	local wbr = {}
	local rb3 = RingBufMod.new()
	rb3:push_self(100, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	rb3:push_self(500, 1, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	rb3:begin_world_tick(300, 1, 0)
	rb3:write_world_entity(1, 0, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	rb3:commit_world_tick()
	rb3:begin_world_tick(500, 1, 0)
	rb3:write_world_entity(1, 0, 60, 0, 0, 0, 0, 0, 0, 0, 0, 0, RingBufMod.STATE_EXISTS)
	rb3:commit_world_tick()
	local wok, wi0, wi1, _, _, woc = rb3:find_world_bracket(150, wbr)
	assert_true(wok, "world older clamp ok")
	assert_eq(wi0, 0, "world clamped to oldest idx 0")
	assert_eq(wi1, 0, "world clamped to oldest idx 0")
	assert_true(woc, "world is_oldest_clamped == true")
end

local function test_world_slot_gen_wrap_and_lru()
	local rb = RingBufMod.new()
	-- Fill 16 slots with ascending timestamps across wrap
	local base = 0xFFFFFFF0
	for i = 1, 16 do
		rb:world_acquire("h_" .. i, 500 + i, (base + i) % 0x100000000)
	end
	-- Slot 1 is oldest (base+1). Acquiring h_17 must evict slot 1 and bump gen 0 -> 1.
	local evicted = rb:world_acquire("h_17", 999, (base + 100) % 0x100000000)
	assert_eq(evicted, 1, "LRU evicted slot 1 across u32 wrap")
	assert_eq(rb:world_get(1).gen, 1, "gen bumped to 1 on eviction")
	assert_eq(rb:world_match(1, 0, 501, "h_1"), false, "old gen/model rejected")
	assert_true(rb:world_match(1, 1, 999, "h_17"), "new gen/model matched")

	-- Wrap gen modulo 2048 via repeated release/acquire cycles
	for step = 1, 2048 do
		rb:world_release(1)
		local sid = rb:world_acquire("wrap_" .. step, 2000 + step, 1000 + step)
		assert_eq(sid, 1, "re-acquire slot 1")
	end
	-- Initial gen was 1; 2048 releases bumped gen 2048 times -> back to 1!
	assert_eq(rb:world_get(1).gen, 1, "slot_gen wrapped mod 2048")

	-- Release once more -> gen 2
	rb:world_release(1)
	assert_eq(rb:world_get(1).gen, 2, "release bumps gen 1 -> 2")
	assert_eq(rb:world_match(1, 2, 2000 + 2048, "wrap_2048"), false, "inactive slot never matches")

	-- Same handle reused with DIFFERENT model_u32 bumps gen!
	rb:world_acquire("same_h", 111, 5000)
	local g_before = rb:world_get(1).gen
	rb:world_acquire("same_h", 222, 5001)
	assert_eq(rb:world_get(1).gen, (g_before + 1) % 2048, "handle reuse with different model bumps gen")
	assert_eq(rb:world_match(1, g_before, 111, "same_h"), false, "stale model rejected")
	assert_true(rb:world_match(1, (g_before + 1) % 2048, 222, "same_h"), "new model accepted")
end

test_exact_sizes()
test_slot_tag_and_midnight_date_packing()
test_self_roundtrip_and_u32_wrap()
test_ring_overwrite()
test_truncate_after_all_streams()
test_stream_b_policy_and_17_cars_interleaved()
test_world_slot_gen_wrap_and_lru()

print(string.format("test_ringbuf PASS (%d assertions passed, %d failed)", passed, failed))
