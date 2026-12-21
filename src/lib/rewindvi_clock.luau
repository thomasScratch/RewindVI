--!strict
-- rewindvi_clock.luau — Monotonic dt measurement and wrapping uint32 timestamp math.
-- Zero heap allocations in hot step/diff paths. UTF-8 without BOM.

local M = {}

M.MOD32 = 0x100000000
M.HALF32 = 0x80000000
M.MAX_DT = 0.250

local MOD32 = 0x100000000
local HALF32 = 0x80000000
local MAX_DT = 0.250
local EPOCH_RESET_MAX_SEC = 600.0
local HZ_EMA_ALPHA = 0.10

local function is_finite(x: number): boolean
	return x == x and x ~= math.huge and x ~= -math.huge
end

local function luau_round(x: number): number
	if not is_finite(x) then
		return 0
	end
	local r = math.round(x)
	if r == 0 then
		return 0
	end
	return r
end

local function unit_to_tps(unit: string): number
	if unit == "ms" then
		return 1000
	elseif unit == "us" then
		return 1000000
	end
	error("rewindvi_clock: invalid unit '" .. tostring(unit) .. "' (expected 'ms' or 'us')")
end

-- Signed modular difference (a - b) in [-2^31, 2^31 - 1] for wrapping uint32 timestamps.
-- Luau % is floored modulo, matching Python.
function M.u32_diff(a: number, b: number): number
	return ((a - b + HALF32) % MOD32) - HALF32
end

function M.u32_add(a: number, delta: number): number
	return math.floor(a + delta) % MOD32
end

-- Modular rewind cursor step: (t_cursor - rate * dt * ticks_per_sec) % 2^32.
-- Retains fractional sub-tick precision so low rewind rates (e.g. 0.5x) do not drift.
function M.u32_sub_scaled(t_cursor: number, rate: number, dt: number, ticks_per_sec: number): number
	if not (is_finite(t_cursor) and is_finite(rate) and is_finite(dt) and is_finite(ticks_per_sec)) then
		if is_finite(t_cursor) then
			return t_cursor % MOD32
		end
		return 0
	end
	return (t_cursor - rate * dt * ticks_per_sec) % MOD32
end

-- Monotonic wall-clock seconds. Uses vise.perf.now_ms() / 1000 when running under ViceLuau,
-- falling back to os.clock() in offline Luau CLI tests.
function M.now_seconds(): number
	local v: any = vise
	if type(v) == "table" then
		local perf: any = v.perf
		if type(perf) == "table" then
			local now_ms: any = perf.now_ms
			if type(now_ms) == "function" then
				return (now_ms :: () -> number)() * 0.001
			end
		end
	end
	return os.clock()
end

export type ClockOpts = {
	unit: string?,
	now_s: number?,
	origin_s: number?,
	initial_stamp: number?,
}

export type Clock = {
	unit: string,
	ticks_per_sec: number,
	origin_s: number,
	last_s: number,
	base_stamp: number,
	t_stamp: number,
	raw_dt: number,
	dt: number,
	tick_count: number,
	hz_ema: number,
	set_unit: (self: Clock, unit: string) -> (),
	reset: (self: Clock, now_s: number?) -> (),
	needs_epoch_reset: (self: Clock, raw_dt: number?) -> boolean,
	reset_epoch: (self: Clock, now_s: number?) -> (),
	step: (self: Clock, now_s: number?) -> (boolean, number, number, boolean, number, boolean),
	now_stamp: (self: Clock, now_s: number?) -> number,
	diff_sec: (self: Clock, a_u32: number, b_u32: number) -> number,
	sec_to_ticks: (self: Clock, sec: number) -> number,
	ticks_to_sec: (self: Clock, ticks: number) -> number,
	stamp_after_pause: (self: Clock, now_s: number?) -> (),
}

local ClockProto = {}
ClockProto.__index = ClockProto

function ClockProto.set_unit(self: Clock, unit: string)
	local tps = unit_to_tps(unit)
	if unit == self.unit then
		return
	end
	self.unit = unit
	self.ticks_per_sec = tps
	self.t_stamp = M.u32_add(self.base_stamp, luau_round((self.last_s - self.origin_s) * tps))
end

function ClockProto.reset(self: Clock, now_s: number?)
	local t = if now_s ~= nil then now_s else M.now_seconds()
	if not is_finite(t) then
		t = 0.0
	end
	self.origin_s = t
	self.last_s = t
	self.base_stamp = 0
	self.t_stamp = 0
	self.raw_dt = 0.0
	self.dt = 0.0
	self.tick_count = 0
	self.hz_ema = 0.0
end

function ClockProto.needs_epoch_reset(self: Clock, raw_dt: number?): boolean
	local d = if raw_dt ~= nil then raw_dt else self.raw_dt
	if not is_finite(d) or d <= 0.0 then
		return false
	end
	local limit = (HALF32 * 0.5) / self.ticks_per_sec
	if EPOCH_RESET_MAX_SEC < limit then
		limit = EPOCH_RESET_MAX_SEC
	end
	return d >= limit
end

-- Resets timestamp epoch after huge AFK/sleep jumps so u32_diff cannot wrap in "us" mode.
function ClockProto.reset_epoch(self: Clock, now_s: number?)
	local t = if now_s ~= nil then now_s else M.now_seconds()
	if not is_finite(t) then
		t = 0.0
	end
	self.origin_s = t
	self.last_s = t
	self.base_stamp = 0
	self.t_stamp = 0
	self.raw_dt = 0.0
	self.dt = 0.0
	self.hz_ema = 0.0
end

function ClockProto.now_stamp(self: Clock, now_s: number?): number
	local t = if now_s ~= nil then now_s else M.now_seconds()
	if not is_finite(t) then
		return self.t_stamp
	end
	return M.u32_add(self.base_stamp, luau_round((t - self.origin_s) * self.ticks_per_sec))
end

-- Returns: (skip, dt, raw_dt, discontinuity, t_stamp, epoch_reset)
-- Checks raw_dt <= 0 (skip), raw_dt > MAX_DT (discontinuity), and epoch_reset BEFORE clamping dt to MAX_DT.
function ClockProto.step(self: Clock, now_s: number?): (boolean, number, number, boolean, number, boolean)
	local t = if now_s ~= nil then now_s else M.now_seconds()
	if not is_finite(t) then
		self.raw_dt = 0.0
		self.dt = 0.0
		return true, 0.0, 0.0, false, self.t_stamp, false
	end

	local raw_dt = t - self.last_s
	self.raw_dt = raw_dt

	if raw_dt <= 0.0 then
		self.dt = 0.0
		return true, 0.0, raw_dt, false, self.t_stamp, false
	end

	local discontinuity = raw_dt > MAX_DT
	local epoch_reset = discontinuity and self:needs_epoch_reset(raw_dt)
	local dt = if discontinuity then MAX_DT else raw_dt

	self.last_s = t
	self.dt = dt
	self.t_stamp = M.u32_add(self.base_stamp, luau_round((t - self.origin_s) * self.ticks_per_sec))
	self.tick_count += 1

	if not discontinuity and raw_dt >= 1e-6 then
		local inst_hz = 1.0 / raw_dt
		if self.hz_ema == 0.0 then
			self.hz_ema = inst_hz
		else
			self.hz_ema = self.hz_ema * (1.0 - HZ_EMA_ALPHA) + inst_hz * HZ_EMA_ALPHA
		end
	end

	return false, dt, raw_dt, discontinuity, self.t_stamp, epoch_reset
end

function ClockProto.diff_sec(self: Clock, a_u32: number, b_u32: number): number
	return M.u32_diff(a_u32, b_u32) / self.ticks_per_sec
end

function ClockProto.sec_to_ticks(self: Clock, sec: number): number
	return sec * self.ticks_per_sec
end

function ClockProto.ticks_to_sec(self: Clock, ticks: number): number
	return ticks / self.ticks_per_sec
end

-- Resyncs last_s (and t_stamp) after a deliberate pause so the next step does not report a fake hitch.
function ClockProto.stamp_after_pause(self: Clock, now_s: number?)
	local t = if now_s ~= nil then now_s else M.now_seconds()
	if not is_finite(t) then
		return
	end
	self.last_s = t
	self.t_stamp = M.u32_add(self.base_stamp, luau_round((t - self.origin_s) * self.ticks_per_sec))
	self.raw_dt = 0.0
	self.dt = 0.0
end

function M.new(opts: ClockOpts?): Clock
	local unit = "ms"
	local now_opt: number? = nil
	local origin_opt: number? = nil
	local init_stamp = 0

	if opts ~= nil then
		if opts.unit ~= nil then
			unit = opts.unit
		end
		now_opt = opts.now_s
		origin_opt = opts.origin_s
		if opts.initial_stamp ~= nil and is_finite(opts.initial_stamp) then
			init_stamp = math.floor(opts.initial_stamp) % MOD32
		end
	end

	local tps = unit_to_tps(unit)
	local start_s = if origin_opt ~= nil then origin_opt else (if now_opt ~= nil then now_opt else M.now_seconds())
	if not is_finite(start_s) then
		start_s = 0.0
	end
	local last_s = if now_opt ~= nil then now_opt else start_s
	if not is_finite(last_s) then
		last_s = start_s
	end

	local self = {
		unit = unit,
		ticks_per_sec = tps,
		origin_s = start_s,
		last_s = last_s,
		base_stamp = init_stamp,
		t_stamp = M.u32_add(init_stamp, luau_round((last_s - start_s) * tps)),
		raw_dt = 0.0,
		dt = 0.0,
		tick_count = 0,
		hz_ema = 0.0,
	}
	return setmetatable(self, ClockProto) :: any
end

return M
