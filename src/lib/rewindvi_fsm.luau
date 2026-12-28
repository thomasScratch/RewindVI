--!nonstrict
-- rewindvi_fsm.luau — Exact 5x6 state machine for RewindVI (docs/architecture/timevi-spec.md §3).
-- Resume-flag precedence: resume_frozen > resume_slowmo.
-- resume_slowmo is preserved across TELEPORTING (from SLOWMO or FROZEN); panic and external clear both flags.

local M = {}

M.STATES = {
	IDLE = "IDLE",
	FROZEN = "FROZEN",
	SLOWMO = "SLOWMO",
	REWINDING = "REWINDING",
	TELEPORTING = "TELEPORTING",
}

M.EVENTS = {
	FREEZE = "freeze",
	SLOWMO = "slowmo",
	REWIND_START = "rewind_start",
	REWIND_END = "rewind_end",
	SAVE_BM = "save_bm",
	RESTORE_BM = "restore_bm",
	TP_DONE = "tp_done",
	TP_TIMEOUT = "tp_timeout",
	PANIC = "panic",
	EXTERNAL = "external",
}

local Fsm = {}
Fsm.__index = Fsm

local function call_cb(cbs: any, name: string, ...: any): any
	if cbs ~= nil then
		local fn = cbs[name]
		if type(fn) == "function" then
			return fn(...)
		end
	end
	return nil
end

local function safe_notify(cbs: any, event_or_msg: string, detail: any?)
	if cbs ~= nil and type(cbs.notify) == "function" then
		pcall(cbs.notify, event_or_msg, detail)
	end
end

function M.new(callbacks: any?)
	return setmetatable({
		state = "IDLE",
		resume_frozen = false,
		resume_slowmo = false,
		cbs = callbacks or {},
		transition_count = 0,
	}, Fsm)
end

function Fsm:get_state(): string
	return self.state
end

function Fsm:get_flags(): (boolean, boolean)
	return self.resume_frozen, self.resume_slowmo
end

function Fsm:get_transition_count(): number
	return self.transition_count
end

function Fsm:is_recording_allowed(): boolean
	return self.state == "IDLE" or self.state == "SLOWMO"
end

function Fsm:reset_to_idle(reason: string?)
	local prev = self.state
	self.resume_frozen = false
	self.resume_slowmo = false
	self.state = "IDLE"
	if prev ~= "IDLE" then
		self.transition_count += 1
	end
	if type(self.cbs.force_cleanup) == "function" then
		pcall(self.cbs.force_cleanup, reason or "reset", prev)
	end
end

local function check_can_rewind(cbs: any, payload: any?): boolean
	if cbs == nil or type(cbs.can_rewind) ~= "function" then
		return false
	end
	return cbs.can_rewind(payload) == true
end

local function check_can_restore(cbs: any, payload: any?): boolean
	if cbs == nil or type(cbs.can_restore) ~= "function" then
		return true
	end
	return cbs.can_restore(payload) == true
end

local function check_prepare_restore(cbs: any, from_state: string, payload: any?): boolean
	if cbs == nil or type(cbs.prepare_restore) ~= "function" then
		return true
	end
	local res = cbs.prepare_restore(from_state, payload)
	return res ~= false and res ~= "error"
end

-- Returns (changed: boolean, new_state: string)
function Fsm:dispatch(event: string, payload: any?): (boolean, string)
	local s = self.state
	local cbs = self.cbs

	-- Panic / External from ANY state -> clear both flags, force_cleanup -> IDLE
	if event == "panic" or event == "external" then
		self.resume_frozen = false
		self.resume_slowmo = false
		self.state = "IDLE"
		self.transition_count += 1
		if type(cbs.force_cleanup) == "function" then
			pcall(cbs.force_cleanup, event, s, payload)
		end
		safe_notify(cbs, event, payload)
		return (s ~= self.state), self.state
	end

	if s == "IDLE" then
		if event == "freeze" then
			self.state = "FROZEN"
			self.transition_count += 1
			call_cb(cbs, "enter_frozen", "IDLE", payload)
			return (self.state ~= s), self.state
		elseif event == "slowmo" then
			self.state = "SLOWMO"
			self.transition_count += 1
			call_cb(cbs, "enter_slowmo", "IDLE", payload)
			return (self.state ~= s), self.state
		elseif event == "rewind_start" then
			if not check_can_rewind(cbs, payload) then
				return false, self.state
			end
			local prev_rf = self.resume_frozen
			local prev_rs = self.resume_slowmo
			self.state = "REWINDING"
			local res = call_cb(cbs, "enter_rewind", "IDLE", payload)
			if res == false or res == "error" then
				self.resume_frozen = prev_rf
				self.resume_slowmo = prev_rs
				self.state = "IDLE"
				return (self.state ~= s), self.state
			end
			if self.state == "REWINDING" then
				self.transition_count += 1
			end
			return (self.state ~= s), self.state
		elseif event == "save_bm" then
			call_cb(cbs, "save_bookmark", "IDLE", payload)
			return (self.state ~= s), self.state
		elseif event == "restore_bm" then
			if not check_can_restore(cbs, payload) then
				return false, self.state
			end
			if not check_prepare_restore(cbs, s, payload) then
				return false, self.state
			end
			local res = call_cb(cbs, "enter_teleport", "IDLE", payload)
			if res == "error" or res == false then
				return (self.state ~= s), self.state
			end
			self.resume_frozen = false
			self.resume_slowmo = false
			self.transition_count += 1
			self.state = if res == "instant" then "IDLE" else "TELEPORTING"
			return (self.state ~= s), self.state
		end
		return false, self.state
	elseif s == "FROZEN" then
		if event == "freeze" then
			if self.resume_slowmo then
				self.resume_slowmo = false
				self.resume_frozen = false
				self.state = "SLOWMO"
				self.transition_count += 1
				call_cb(cbs, "reset_time_and_clock", "FROZEN_TO_SLOWMO")
				call_cb(cbs, "exit_frozen", false, "SLOWMO")
				call_cb(cbs, "enter_slowmo", "FROZEN", payload)
				return (self.state ~= s), self.state
			else
				self.resume_frozen = false
				self.state = "IDLE"
				self.transition_count += 1
				call_cb(cbs, "exit_frozen", true, "IDLE")
				return (self.state ~= s), self.state
			end
		elseif event == "slowmo" then
			self.resume_slowmo = false
			self.resume_frozen = false
			self.state = "SLOWMO"
			self.transition_count += 1
			call_cb(cbs, "reset_time_and_clock", "FROZEN_TO_SLOWMO")
			call_cb(cbs, "exit_frozen", false, "SLOWMO")
			call_cb(cbs, "enter_slowmo", "FROZEN", payload)
			return (self.state ~= s), self.state
		elseif event == "rewind_start" then
			if not check_can_rewind(cbs, payload) then
				return false, self.state
			end
			-- Strict stack preservation: preserve resume_slowmo!
			local prev_rf = self.resume_frozen
			local prev_rs = self.resume_slowmo
			self.resume_frozen = true
			self.state = "REWINDING"
			local res = call_cb(cbs, "enter_rewind", "FROZEN", payload)
			if res == false or res == "error" then
				self.resume_frozen = prev_rf
				self.resume_slowmo = prev_rs
				self.state = "FROZEN"
				return (self.state ~= s), self.state
			end
			if self.state == "REWINDING" then
				self.transition_count += 1
			end
			return (self.state ~= s), self.state
		elseif event == "save_bm" then
			call_cb(cbs, "save_bookmark", "FROZEN", payload)
			return (self.state ~= s), self.state
		elseif event == "restore_bm" then
			if not check_can_restore(cbs, payload) then
				return false, self.state
			end
			if not check_prepare_restore(cbs, s, payload) then
				return false, self.state
			end
			-- Req 1: clear resume_frozen but preserve resume_slowmo across bookmark restore.
			local prev_rf = self.resume_frozen
			local prev_rs = self.resume_slowmo
			self.resume_frozen = false
			self.resume_slowmo = prev_rs
			call_cb(cbs, "exit_frozen", false, "TELEPORTING")
			local res = call_cb(cbs, "enter_teleport", "FROZEN", payload)
			if res == "error" or res == false then
				-- Roll back previous FROZEN state & flags without dropping to IDLE.
				self.resume_frozen = prev_rf
				self.resume_slowmo = prev_rs
				self.state = "FROZEN"
				call_cb(cbs, "enter_frozen", "TELEPORTING_ABORT", payload)
				return (self.state ~= s), self.state
			end
			self.transition_count += 1
			if res == "instant" then
				if self.resume_slowmo then
					self.resume_slowmo = false
					self.state = "SLOWMO"
					call_cb(cbs, "reset_time_and_clock", "FROZEN_TO_SLOWMO")
					call_cb(cbs, "enter_slowmo", "TELEPORTING", payload)
				else
					self.state = "IDLE"
				end
				return (self.state ~= s), self.state
			end
			self.state = "TELEPORTING"
			return (self.state ~= s), self.state
		end
		return false, self.state
	elseif s == "SLOWMO" then
		if event == "freeze" then
			self.resume_slowmo = true
			self.state = "FROZEN"
			self.transition_count += 1
			call_cb(cbs, "suspend_slowmo", "FROZEN")
			call_cb(cbs, "enter_frozen", "SLOWMO", payload)
			return (self.state ~= s), self.state
		elseif event == "slowmo" then
			self.resume_slowmo = false
			self.state = "IDLE"
			self.transition_count += 1
			call_cb(cbs, "exit_slowmo", "IDLE")
			return (self.state ~= s), self.state
		elseif event == "rewind_start" then
			if not check_can_rewind(cbs, payload) then
				return false, self.state
			end
			local prev_rf = self.resume_frozen
			local prev_rs = self.resume_slowmo
			self.resume_slowmo = true
			self.state = "REWINDING"
			call_cb(cbs, "suspend_slowmo", "REWINDING")
			local res = call_cb(cbs, "enter_rewind", "SLOWMO", payload)
			if res == false or res == "error" then
				self.resume_frozen = prev_rf
				self.resume_slowmo = prev_rs
				self.state = "SLOWMO"
				call_cb(cbs, "enter_slowmo", "REWINDING_ABORT", payload)
				return (self.state ~= s), self.state
			end
			if self.state == "REWINDING" then
				self.transition_count += 1
			end
			return (self.state ~= s), self.state
		elseif event == "save_bm" then
			call_cb(cbs, "save_bookmark", "SLOWMO", payload)
			return (self.state ~= s), self.state
		elseif event == "restore_bm" then
			if not check_can_restore(cbs, payload) then
				return false, self.state
			end
			if not check_prepare_restore(cbs, s, payload) then
				return false, self.state
			end
			-- Req 1: preserve player Slow-Mo intent across bookmark restore.
			local prev_rf = self.resume_frozen
			local prev_rs = self.resume_slowmo
			self.resume_frozen = false
			self.resume_slowmo = true
			call_cb(cbs, "suspend_slowmo", "TELEPORTING")
			local res = call_cb(cbs, "enter_teleport", "SLOWMO", payload)
			if res == "error" or res == false then
				self.resume_frozen = prev_rf
				self.resume_slowmo = prev_rs
				self.state = "SLOWMO"
				call_cb(cbs, "enter_slowmo", "TELEPORTING_ABORT", payload)
				return (self.state ~= s), self.state
			end
			self.transition_count += 1
			if res == "instant" then
				self.resume_slowmo = false
				self.state = "SLOWMO"
				call_cb(cbs, "enter_slowmo", "TELEPORTING", payload)
				return (self.state ~= s), self.state
			end
			self.state = "TELEPORTING"
			return (self.state ~= s), self.state
		end
		return false, self.state
	elseif s == "REWINDING" then
		if event == "freeze" then
			self.resume_frozen = not self.resume_frozen
			safe_notify(cbs, "toggle_resume_frozen", self.resume_frozen)
			return (self.state ~= s), self.state
		elseif event == "slowmo" then
			self.resume_slowmo = not self.resume_slowmo
			safe_notify(cbs, "toggle_resume_slowmo", self.resume_slowmo)
			return (self.state ~= s), self.state
		elseif event == "rewind_end" then
			self.transition_count += 1
			if self.resume_frozen then
				-- Precedence: resume_frozen > resume_slowmo; preserve resume_slowmo on stack!
				self.resume_frozen = false
				self.state = "FROZEN"
				call_cb(cbs, "exit_rewind", "FROZEN", payload)
				return (self.state ~= s), self.state
			elseif self.resume_slowmo then
				self.resume_slowmo = false
				self.state = "SLOWMO"
				call_cb(cbs, "exit_rewind", "SLOWMO", payload)
				call_cb(cbs, "reset_time_and_clock", "REWIND_TO_SLOWMO")
				call_cb(cbs, "enter_slowmo", "REWINDING", payload)
				return (self.state ~= s), self.state
			else
				self.state = "IDLE"
				call_cb(cbs, "exit_rewind", "IDLE", payload)
				return (self.state ~= s), self.state
			end
		end
		-- Debounced ignore save_bm / restore_bm / rewind_start / tp_*
		return false, self.state
	elseif s == "TELEPORTING" then
		if event == "tp_done" or event == "tp_timeout" then
			local reason = if event == "tp_done" then "done" else "timeout"
			self.transition_count += 1
			if self.resume_frozen then
				self.resume_frozen = false
				self.state = "FROZEN"
				call_cb(cbs, "exit_teleport", reason, payload)
				call_cb(cbs, "enter_frozen", "TELEPORTING", payload)
				return (self.state ~= s), self.state
			elseif self.resume_slowmo then
				self.resume_slowmo = false
				self.state = "SLOWMO"
				call_cb(cbs, "exit_teleport", reason, payload)
				call_cb(cbs, "enter_slowmo", "TELEPORTING", payload)
				return (self.state ~= s), self.state
			else
				self.resume_frozen = false
				self.resume_slowmo = false
				self.state = "IDLE"
				call_cb(cbs, "exit_teleport", reason, payload)
				return (self.state ~= s), self.state
			end
		end
		-- Ignore freeze / slowmo / rewind_start / rewind_end / save_bm / restore_bm
		return false, self.state
	end

	return false, self.state
end

return M
