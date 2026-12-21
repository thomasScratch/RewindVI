--!nonstrict
-- Offline unit tests for src/lib/rewindvi_clock.luau
-- Run: .\tools\bin\luau.exe tests\test_clock.luau

local Clock = require("../src/lib/rewindvi_clock")

local passed = 0
local function check(cond: boolean, msg: string)
	if not cond then
		error("FAIL: " .. msg, 2)
	end
	passed += 1
end

local function approx(a: number, b: number, eps: number, msg: string)
	if math.abs(a - b) > eps then
		error(string.format("FAIL: %s (got %.12g, expected %.12g, diff %.3e > %.3e)", msg, a, b, math.abs(a - b), eps), 2)
	end
	passed += 1
end

-- 1. Constants
check(Clock.MOD32 == 0x100000000, "MOD32 == 2^32")
check(Clock.HALF32 == 0x80000000, "HALF32 == 2^31")
check(Clock.MAX_DT == 0.250, "MAX_DT == 0.250")

-- 2. u32_diff wrap-around exactness
check(Clock.u32_diff(0x00000005, 0xFFFFFFFF) == 6, "u32_diff forward wrap FFFFFFFF->5")
check(Clock.u32_diff(0xFFFFFFFF, 0x00000005) == -6, "u32_diff backward wrap 5->FFFFFFFF")
check(Clock.u32_diff(50, 0xFFFFFFCE) == 100, "u32_diff matches math_analysis.py +100")
check(Clock.u32_diff(0xFFFFFFCE, 50) == -100, "u32_diff matches math_analysis.py -100")
check(Clock.u32_diff(12345, 12345) == 0, "u32_diff zero")
check(Clock.u32_diff(0x7FFFFFFF, 0) == 0x7FFFFFFF, "u32_diff max positive")
check(Clock.u32_diff(0x80000000, 0) == -0x80000000, "u32_diff min negative")

-- 3. u32_add wrap-around
check(Clock.u32_add(0xFFFFFFFF, 10) == 9, "u32_add forward wrap")
check(Clock.u32_add(5, -10) == 0xFFFFFFFB, "u32_add negative wrap")
check(Clock.u32_add(100, 0.9) == 100, "u32_add floors")

-- 4. u32_sub_scaled modular rewind cursor step
check(Clock.u32_sub_scaled(5, 1.0, 0.010, 1000) == 0xFFFFFFFB, "u32_sub_scaled wrap across 0")
check(Clock.u32_sub_scaled(0, 1.0, 0.001, 1000) == 0xFFFFFFFF, "u32_sub_scaled 0 - 1ms")
approx(Clock.u32_sub_scaled(100, 0.5, 0.033, 1000), 83.5, 1e-12, "u32_sub_scaled preserves fractional sub-tick")
check(Clock.u32_sub_scaled(10, 4.0, 0.050, 1000000) == (10 - 200000) % 0x100000000, "u32_sub_scaled us unit 4x")
-- Accumulated 0.5x rewind over 200 ticks of 33ms has zero drift
do
	local cur = 10000.0
	for _ = 1, 200 do
		cur = Clock.u32_sub_scaled(cur, 0.5, 0.033, 1000)
	end
	approx(cur, 10000.0 - 200 * 0.5 * 33.0, 1e-9, "u32_sub_scaled zero cumulative drift")
end
check(Clock.u32_sub_scaled(42, 0 / 0, 0.03, 1000) == 42, "u32_sub_scaled NaN rate safe")
check(Clock.u32_sub_scaled(42, 1.0, math.huge, 1000) == 42, "u32_sub_scaled Inf dt safe")

-- 5. now_seconds fallback + vise.perf.now_ms hook
do
	local s0 = Clock.now_seconds()
	check(type(s0) == "number" and s0 == s0 and s0 >= 0.0, "now_seconds returns finite >= 0 offline")
	local env = getfenv(Clock.now_seconds)
	local saved = env.vise
	env.vise = {
		perf = {
			now_ms = function()
				return 12345.5
			end,
		},
	}
	approx(Clock.now_seconds(), 12.3455, 1e-12, "now_seconds uses vise.perf.now_ms / 1000")
	env.vise = saved
end

-- 6. Clock construction & unit validation
do
	local c = Clock.new({ now_s = 100.0 })
	check(c.unit == "ms", "default unit ms")
	check(c.ticks_per_sec == 1000, "default tps 1000")
	check(c.origin_s == 100.0 and c.last_s == 100.0, "origin/last initialized")
	check(c.t_stamp == 0, "initial t_stamp == 0")

	local cu = Clock.new({ unit = "us", now_s = 50.0 })
	check(cu.unit == "us" and cu.ticks_per_sec == 1000000, "us unit tps 1e6")

	local ok = pcall(function()
		Clock.new({ unit = "ns" })
	end)
	check(not ok, "invalid unit rejected in new()")

	local ok2 = pcall(function()
		c:set_unit("sec")
	end)
	check(not ok2, "invalid unit rejected in set_unit()")
end

-- 7. step(): skip on raw_dt <= 0, discontinuity BEFORE clamp, wrap, hz_ema
do
	local c = Clock.new({ unit = "ms", now_s = 10.0 })

	-- raw_dt == 0 -> skip
	local skip, dt, raw_dt, disc, stamp = c:step(10.0)
	check(skip == true and dt == 0.0 and raw_dt == 0.0 and disc == false and stamp == 0, "step raw_dt==0 skips")
	check(c.tick_count == 0, "skipped tick does not increment tick_count")

	-- raw_dt < 0 -> skip, keep last_s monotonic
	skip, dt, raw_dt, disc, stamp = c:step(9.5)
	check(skip == true and dt == 0.0 and raw_dt == -0.5 and disc == false and stamp == 0, "step raw_dt<0 skips")
	check(c.last_s == 10.0, "negative raw_dt keeps last_s monotonic")

	-- non-finite now_s -> skip
	skip, dt, raw_dt, disc, stamp = c:step(0 / 0)
	check(skip == true and dt == 0.0 and disc == false, "step NaN skips")
	skip, dt, raw_dt, disc, stamp = c:step(math.huge)
	check(skip == true and dt == 0.0 and disc == false, "step +Inf skips")

	-- normal tick 40ms (25 Hz)
	skip, dt, raw_dt, disc, stamp = c:step(10.040)
	check(skip == false, "normal tick not skipped")
	approx(dt, 0.040, 1e-12, "normal tick dt")
	approx(raw_dt, 0.040, 1e-12, "normal tick raw_dt")
	check(disc == false, "normal tick not discontinuity")
	check(stamp == 40, "normal tick t_stamp == 40 ms")
	check(c.tick_count == 1, "tick_count == 1")
	approx(c.hz_ema, 25.0, 1e-9, "hz_ema seeded at 25 Hz")

	-- exact MAX_DT boundary (0.250) -> NOT discontinuity
	skip, dt, raw_dt, disc, stamp = c:step(10.290)
	check(skip == false and disc == false, "raw_dt == 0.250 is not discontinuity")
	approx(dt, 0.250, 1e-12, "dt at boundary == 0.250")
	check(stamp == 290, "t_stamp == 290 ms")

	-- discontinuity: raw_dt = 0.251 > 0.250 MUST be flagged BEFORE clamping dt to 0.250
	local hz_before = c.hz_ema
	skip, dt, raw_dt, disc, stamp = c:step(10.541)
	check(skip == false, "hitch tick not skipped")
	check(disc == true, "raw_dt == 0.251 flags discontinuity BEFORE clamp")
	approx(raw_dt, 0.251, 1e-12, "raw_dt preserved unclamped")
	approx(dt, 0.250, 1e-12, "dt clamped to 0.250")
	check(stamp == 541, "t_stamp reflects real elapsed 541 ms, not clamped")
	approx(c.hz_ema, hz_before, 1e-12, "hz_ema unaffected by discontinuity hitch")

	-- severe hitch: raw_dt = 2.0
	skip, dt, raw_dt, disc, stamp = c:step(12.541)
	check(skip == false and disc == true, "2s hitch flags discontinuity")
	approx(raw_dt, 2.0, 1e-12, "2s raw_dt")
	approx(dt, 0.250, 1e-12, "2s dt clamped to 0.250")
	check(stamp == 2541, "t_stamp reflects real elapsed 2541 ms")
end

-- 8. u32 wrap inside Clock:step
do
	local c = Clock.new({ unit = "ms", now_s = 100.0, initial_stamp = 0xFFFFFFFA })
	check(c.t_stamp == 0xFFFFFFFA, "initial wrap stamp")
	local skip, _, _, disc, stamp = c:step(100.015)
	check(not skip and not disc and stamp == 9, "Clock.step wraps 0xFFFFFFFA + 15ms -> 9")
	approx(c:diff_sec(stamp, 0xFFFFFFFA), 0.015, 1e-12, "diff_sec across wrap == 0.015 s")
	approx(c:diff_sec(0xFFFFFFFA, stamp), -0.015, 1e-12, "negative diff_sec across wrap == -0.015 s")
end

-- 9. set_unit, conversions, now_stamp, stamp_after_pause, reset
do
	local c = Clock.new({ unit = "ms", now_s = 1.0 })
	c:step(1.050)
	check(c.t_stamp == 50, "50 ms before set_unit")
	c:set_unit("us")
	check(c.unit == "us" and c.ticks_per_sec == 1000000, "switched to us")
	check(c.t_stamp == 50000, "rescaled t_stamp to 50000 us")
	check(c:now_stamp(1.0505) == 50500, "now_stamp sub-ms resolution")
	approx(c:sec_to_ticks(0.025), 25000, 1e-9, "sec_to_ticks us")
	approx(c:ticks_to_sec(25000), 0.025, 1e-12, "ticks_to_sec us")

	-- stamp_after_pause avoids fake discontinuity
	c:stamp_after_pause(5.000)
	local skip, dt, raw_dt, disc, stamp = c:step(5.033)
	check(not skip and not disc, "no fake discontinuity after stamp_after_pause")
	approx(dt, 0.033, 1e-12, "dt after pause == 0.033")
	approx(raw_dt, 0.033, 1e-12, "raw_dt after pause == 0.033")
	check(stamp == 4033000, "t_stamp continuous across pause")

	-- reset
	c:reset(20.0)
	check(c.origin_s == 20.0 and c.last_s == 20.0 and c.t_stamp == 0 and c.tick_count == 0 and c.hz_ema == 0.0, "reset clears state")
end

-- 10. Defect #4: needs_epoch_reset, reset_epoch, 6th return of step(), and "us" >35.8 min pause wrap protection
do
	local cm = Clock.new({ unit = "ms", now_s = 0.0 })
	check(cm:needs_epoch_reset(0.0) == false, "ms needs_epoch_reset false for 0")
	check(cm:needs_epoch_reset(-5.0) == false, "ms needs_epoch_reset false for negative")
	check(cm:needs_epoch_reset(0 / 0) == false, "ms needs_epoch_reset false for NaN")
	check(cm:needs_epoch_reset(math.huge) == false, "ms needs_epoch_reset false for +Inf")
	check(cm:needs_epoch_reset(599.999) == false, "ms needs_epoch_reset false below 600s")
	check(cm:needs_epoch_reset(600.0) == true, "ms needs_epoch_reset true at 600s")
	check(cm:needs_epoch_reset(2500.0) == true, "ms needs_epoch_reset true at 2500s")

	local cu = Clock.new({ unit = "us", now_s = 10.0 })
	check(cu:needs_epoch_reset(0.0) == false, "us needs_epoch_reset false for 0")
	check(cu:needs_epoch_reset(599.999) == false, "us needs_epoch_reset false below 600s")
	check(cu:needs_epoch_reset(600.0) == true, "us needs_epoch_reset true at 600s")
	check(cu:needs_epoch_reset(2150.0) == true, "us needs_epoch_reset true at >35.8 min")

	-- Normal tick and sub-600s hitches return 6th value epoch_reset == false
	local skip, dt, raw_dt, disc, stamp, ep = cu:step(10.033)
	check(not skip and not disc and ep == false, "us normal step epoch_reset == false")
	approx(dt, 0.033, 1e-12, "us normal step dt")
	check(stamp == 33000, "us normal step stamp 33000")

	skip, dt, raw_dt, disc, stamp, ep = cu:step(10.284)
	check(not skip and disc == true and ep == false, "us 0.251s hitch: disc=true, epoch_reset=false")
	approx(dt, 0.250, 1e-12, "us 0.251s hitch dt clamped")

	skip, dt, raw_dt, disc, stamp, ep = cu:step(610.283)
	check(not skip and disc == true and ep == false, "us 599.999s hitch: epoch_reset=false")
	check(cu:needs_epoch_reset() == false, "no-arg needs_epoch_reset reads self.raw_dt (false)")

	-- 40-minute pause (2400s > 2147.48s HALF32 in us mode) flags epoch_reset BEFORE dt clamp
	local prev_ticks = cu.tick_count
	skip, dt, raw_dt, disc, stamp, ep = cu:step(3010.283)
	check(not skip and disc == true and ep == true, "us 40m pause: disc=true, epoch_reset=true")
	approx(raw_dt, 2400.0, 1e-9, "us 40m pause raw_dt == 2400")
	approx(dt, 0.250, 1e-12, "us 40m pause dt clamped to 0.250")
	check(cu:needs_epoch_reset() == true, "no-arg needs_epoch_reset reads self.raw_dt (true)")
	check(cu.tick_count == prev_ticks + 1, "tick_count incremented on epoch_reset step")

	-- reset_epoch resets origin/last/base/t_stamp/dt/raw_dt/hz_ema while preserving tick_count
	cu:reset_epoch(3010.283)
	check(cu.origin_s == 3010.283 and cu.last_s == 3010.283, "reset_epoch sets origin_s and last_s")
	check(cu.base_stamp == 0 and cu.t_stamp == 0, "reset_epoch zeroes base_stamp and t_stamp")
	check(cu.raw_dt == 0.0 and cu.dt == 0.0 and cu.hz_ema == 0.0, "reset_epoch zeroes dt/raw_dt/hz_ema")
	check(cu.tick_count == prev_ticks + 1, "reset_epoch preserves tick_count")

	-- Subsequent tick after reset_epoch has clean positive u32_diff (no 35.8m wraparound)
	skip, dt, raw_dt, disc, stamp, ep = cu:step(3010.316)
	check(not skip and not disc and ep == false, "post-reset_epoch step clean")
	check(stamp == 33000, "post-reset_epoch stamp == 33000 us")
	approx(cu:diff_sec(stamp, 0), 0.033, 1e-12, "post-reset_epoch diff_sec positive 0.033s")

	-- Non-finite reset_epoch falls back safely to 0.0
	cu:reset_epoch(0 / 0)
	check(cu.origin_s == 0.0 and cu.last_s == 0.0 and cu.t_stamp == 0, "reset_epoch NaN safe fallback")

	-- Exact 600.0s boundary triggers epoch_reset == true in ms mode too
	cm:reset(100.0)
	skip, dt, raw_dt, disc, stamp, ep = cm:step(700.0)
	check(not skip and disc == true and ep == true, "ms exact 600.0s triggers epoch_reset")
	approx(raw_dt, 600.0, 1e-9, "ms 600.0s raw_dt")
	approx(dt, 0.250, 1e-12, "ms 600.0s dt clamped")
end

print(string.format("OK: test_clock.luau passed (%d assertions).", passed))
