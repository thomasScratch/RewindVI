--!nonstrict
-- rewindvi_slowmo.luau: Persistent player-only slow-motion supporting both
-- continuous timescale (default) and per-character Focus (Jason & Lucia!) with
-- FX suppression, always-pin infinite meter, deferred disable re-enable,
-- variable speed, player-switch pause guard, and car-exit transition stability.
-- Flat require("rewindvi_...") layout; zero per-tick allocations in active loop.

local M = {}
M.__index = M

local REARM_COOLDOWN_S = 0.250
local MAX_REARM_RETRIES = 4
local STABLE_RESET_S = 2.0
local DEFAULT_SPEED = 0.30
local MIN_SPEED = 0.05
local MAX_SPEED = 1.00
local DEFAULT_TC_STRENGTH = 1.0
local PENDING_REENABLE_TICKS = 2
local FOCUS_CONFIRM_MAX_TICKS = 3
local MOD32 = 0x100000000
local LOG_TAG = "[RewindVI][SM] "

local FALLBACK_H = {
	IS_PLAYER_SWITCH_IN_PROGRESS = "0xAD6886E212DF34E0",
	IS_ENTITY_DEAD = "0x18AFB44582A4E077",
	GET_ENTITY_MODEL = "0x6DEF2C9A2589560C",
	VI_GET_PLAYER_CHARACTER_HASH = "0x6BB683FC651CCE47", -- "i32->i32" (0 -> Jason 0x072B3FF4, Lucia 0xD058819F, 0 swapped)
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE", -- "h,b->h"
	GET_VEHICLE_PED_IS_ENTERING = "0x27C85A0306D96E51", -- "h,b->h"
	IS_PED_EXITING_TRANSPORT = "0x9FEA8FB799F9C643", -- "h,h->b"
	IS_PED_ENTERING_TRANSPORT = "0xF403FF699E619C67", -- "h,h,b->b"
	IS_PED_JUMPING_OUT_OF_VEHICLE = "0xDFBB49C9BCC22001", -- "h->b"
	IS_SPECIAL_ABILITY_ACTIVE = "0x82569A0F4E9DDC34",
	IS_SPECIAL_ABILITY_ENABLED = "0xA062B76B21937A68",
	SPECIAL_ABILITY_SET_ACTIVATE = "0xD4EA5753445EBFF9",
	SPECIAL_ABILITY_SET_DISABLED = "0x10FE878A519C8447",
	VI_GET_SPECIAL_ABILITY_AMOUNT = "0xCB46515410D66217",
	SET_SPECIAL_ABILITY_METER = "0x74C5D2DAF356C98E",
	VI_CHARGE_SPECIAL_ABILITY = "0x8C63A2329E25363C",
	VI_FILL_SPECIAL_ABILITY_PART = "0xFBAEC2554BC03245",
	VI_RESET_SPECIAL_ABILITY = "0x5C6F8422C801AE63",
	SET_SPECIAL_ABILITY_MULTIPLIER = "0x7CFBFA5CE1F132D0",
	RESET_SPECIAL_ABILITY_MULTIPLIER = "0xA124491FF5466661",
	SET_DEAD_EYE_AURA_BY_HASH = "0xD7A5B49889717E51",
	DISABLE_INTERACTIVE_FOCUS_PRESET = "0xBDA0EE0E3985B6EF",
	CLEAR_INTERACTIVE_FOCUS = "0x39D4C7A1A4BE6172",
	ANIMPOSTFX_STOP_ALL = "0xB39B02DE99A9F5F2",
	ANIMPOSTFX_IS_STACKHASH_PLAYING = "0x651F95D81107C58A",
	ANIMPOSTFX_STOP_STACKHASH = "0x0A91EC79125A3413",
	CLEAR_TIMECYCLE_MODIFIER = "0x29CB6E04F1C0B50D",
	GET_TIMECYCLE_MODIFIER_INDEX = "0x6C1D4C2C58FAC6BD",
	SET_TIMECYCLE_MODIFIER_STRENGTH = "0x3AB3C0C80248B363",
	SET_TRANSITION_OUT_OF_TIMECYCLE = "0xDF26AA2B44938F80",
	DEACTIVATE_AUDIO_SLOWMO_MODE = "0x4CD9D3A92239CA2A",
	SET_TIME_SCALE = "0xAF7AB7A9697D509F",
	RESET_TIME_SCALE_EFFECTS = "0xE682DACD61620579",
}

local function is_finite_num(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function clamp_speed(v: any): number
	if not is_finite_num(v) then
		return DEFAULT_SPEED
	end
	local c = v
	if c < MIN_SPEED then
		c = MIN_SPEED
	elseif c > MAX_SPEED then
		c = MAX_SPEED
	end
	c = math.floor(c * 100.0 + 0.5) / 100.0
	if c < MIN_SPEED then
		return MIN_SPEED
	elseif c > MAX_SPEED then
		return MAX_SPEED
	end
	return c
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

local function raw_call(hash: string, sig: string, ...: any): (boolean, any)
	if not has_native_call() then
		return false, nil
	end
	return pcall(vise.native.call, hash, sig, ...)
end

local function call_b(hash: string, sig: string, ...: any): boolean
	local ok, res = raw_call(hash, sig, ...)
	return ok and res == true
end

local function call_f32(hash: string, sig: string, ...: any): number?
	local ok, res = raw_call(hash, sig, ...)
	if ok and is_finite_num(res) then
		return res
	end
	return nil
end

local function call_i32(hash: string, sig: string, ...: any): number?
	local ok, res = raw_call(hash, sig, ...)
	if ok and is_finite_num(res) then
		return res
	end
	return nil
end

local function call_h(hash: string, sig: string, ...: any): any
	local ok, res = raw_call(hash, sig, ...)
	if ok and res ~= nil then
		return res
	end
	return nil
end

local function valid_ped(natives: any, ped: any): boolean
	if ped == nil then
		return false
	end
	if natives and natives.valid_entity then
		return natives.valid_entity(ped) == true
	end
	return vise ~= nil
		and vise.native ~= nil
		and vise.native.handle_valid ~= nil
		and vise.native.handle_valid(ped) == true
end

local function log_line(msg: string)
	if vise ~= nil and type(vise.log) == "function" then
		pcall(vise.log, msg)
	end
end

local function resolve_backend(cfg: any): string
	if cfg and cfg.slowmo_backend == "focus" then
		return "focus"
	end
	return "timescale"
end

local function normalize_backend(backend: any): string
	if backend == "focus" then
		return "focus"
	end
	return "timescale"
end

local function keep_on_action(cfg: any): boolean
	return cfg == nil or cfg.slowmo_keep_on_action ~= false
end

local function read_cfg_speed(cfg: any): number
	if cfg then
		if is_finite_num(cfg.slowmo_speed) then
			return clamp_speed(cfg.slowmo_speed)
		end
		if is_finite_num(cfg.timescale_factor) then
			return clamp_speed(cfg.timescale_factor)
		end
	end
	return DEFAULT_SPEED
end

function M.new(natives: any, math3d: any, cfg: any)
	local cal = (natives and natives.cal) or {}
	local init_backend = resolve_backend(cfg)
	local init_m_max = (is_finite_num(cal.focus_m_max) and cal.focus_m_max > 0) and cal.focus_m_max or 1.0
	local init_speed = read_cfg_speed(cfg)
	local init_slot = (type(cal.focus_slot) == "number") and cal.focus_slot or 0
	local self = setmetatable({
		_natives = natives,
		_math3d = math3d,
		_cfg = cfg or {},
		_H = resolve_hashes(natives),
		_tc_overrides = {},
		-- Per-character read-only Focus profile cache keyed by uint32 character hash (or model/ped handle).
		_char_profiles = {},
		_logged_char_key = nil,
		_telemetry = {
			active = false,
			m_max = init_m_max,
			cur_meter = init_m_max,
			min_meter = init_m_max,
			max_meter = init_m_max,
			sawtooth_drop = 0.0,
			rearm_retries = 0,
			active_duration_s = 0.0,
			backend = init_backend,
			speed = init_speed,
			fallback_active = false,
			paused_reason = nil,
			hold_mode = "paused",
			char_hash = 0,
			slot = init_slot,
			in_veh_transition = false,
		},

		active = false,
		user_enabled = false,
		suspended = false,
		backend = init_backend,
		fallback_active = false,
		paused_reason = nil,
		hold_mode = "paused",
		ped_handle = nil,
		char_hash = 0,
		slot = init_slot,
		m_max = init_m_max,
		in_veh_transition = false,
		pre_meter = nil,
		pre_tc_strength = nil,
		pre_tc_idx = nil,
		cur_meter = init_m_max,
		min_meter = init_m_max,
		max_meter = init_m_max,
		sawtooth_max_drop = 0.0,
		rearm_retries = 0,
		last_rearm_t = -10.0,
		stable_since_t = nil,
		last_audio_mode = cal.focus_audio_mode,
		mult_applied = false,
		active_duration_s = 0.0,

		_focus_engaged = false,
		_focus_confirmed_on = false,
		_unconfirmed_ticks = 0,
		_focus_fx_dirty = false,
		_fallback_reason = nil,
		_meter_seeded = false,
		_timescale_applied = false,
		_runtime_speed = init_speed,
		_runtime_speed_override = false,
		_last_avail_check_t = -10.0,
		_pending_reenable_ped = nil,
		_pending_reenable_slot = 0,
		_pending_reenable_ticks = 0,
	}, M)
	return self
end

function M:_cal(): any
	return (self._natives and self._natives.cal) or {}
end

function M:_compute_hold_mode(): string
	if not self.active or self.suspended or self.paused_reason ~= nil then
		self.hold_mode = "paused"
		return "paused"
	end
	if self.backend == "timescale" then
		self.hold_mode = "ts"
		return "ts"
	end
	if self.fallback_active or self._timescale_applied or (self._cfg and self._cfg.focus_apply_timescale == true) then
		self.hold_mode = "focus+ts"
		return "focus+ts"
	end
	self.hold_mode = "focus"
	return "focus"
end

function M:_apply_timescale(speed: number)
	raw_call(self._H.SET_TIME_SCALE, "f32->", speed)
	self._timescale_applied = true
end

function M:_release_timescale()
	if self._timescale_applied then
		raw_call(self._H.SET_TIME_SCALE, "f32->", 1.0)
		self._timescale_applied = false
	end
end

function M:get_speed(): number
	if self._runtime_speed_override then
		return self._runtime_speed
	end
	return read_cfg_speed(self._cfg)
end

-- Effective global time scale contributed by slow-mo (used by timestop post-exit grace scaling).
function M:get_active_speed_for_grace(): number
	if self.active and not self.suspended and self.paused_reason == nil then
		return self:get_speed()
	end
	return 1.0
end

-- Adjusts ONLY the temporary gameplay runtime speed (never mutates cfg / RewindVI.ini!).
function M:set_runtime_speed(val: number): number
	local clamped = clamp_speed(val)
	self._runtime_speed = clamped
	self._runtime_speed_override = true
	if self.active and not self.suspended and self.paused_reason == nil then
		if
			self.backend == "timescale"
			or self.fallback_active
			or (self._cfg ~= nil and self._cfg.focus_apply_timescale == true)
		then
			self:_apply_timescale(clamped)
		end
	end
	return clamped
end

-- Updates the configured Settings speed (cfg.slowmo_speed / timescale_factor) and clears runtime override.
function M:set_speed(val: number): number
	local clamped = clamp_speed(val)
	if self._cfg ~= nil then
		self._cfg.slowmo_speed = clamped
		self._cfg.timescale_factor = clamped
	end
	self._runtime_speed = clamped
	self._runtime_speed_override = false
	if self.active and not self.suspended and self.paused_reason == nil then
		if
			self.backend == "timescale"
			or self.fallback_active
			or (self._cfg ~= nil and self._cfg.focus_apply_timescale == true)
		then
			self:_apply_timescale(clamped)
		end
	end
	return clamped
end

function M:_read_meter(ped: any, slot: number): number?
	return call_f32(self._H.VI_GET_SPECIAL_ABILITY_AMOUNT, "h,i32->f32", ped, slot)
end

function M:_read_char_key(ped: any): (any, number)
	local ch = call_i32(self._H.VI_GET_PLAYER_CHARACTER_HASH, "i32->i32", 0)
	if ch ~= nil and ch ~= 0 then
		local u = math.floor(ch) % MOD32
		return u, u
	end
	local mdl = call_i32(self._H.GET_ENTITY_MODEL, "h->u32", ped)
	if mdl ~= nil and mdl ~= 0 then
		local u = math.floor(mdl) % MOD32
		return u, u
	end
	return ped, 0
end

-- Read-only Focus slot probe for current character (Jason/Lucia/swapped model).
-- Never calls SET_SPECIAL_ABILITY_TYPE; tries cal.focus_slot first (if 0 or 1), then the alternate slot.
function M:_select_focus_slot_readonly(ped: any): (number, boolean, number)
	local cal = self:_cal()
	local pref = if type(cal.focus_slot) == "number" and (cal.focus_slot == 0 or cal.focus_slot == 1) then cal.focus_slot else 0
	local alt = if pref == 0 then 1 else 0
	local cal_max = (is_finite_num(cal.focus_m_max) and cal.focus_m_max > 0) and cal.focus_m_max or 1.0

	if call_b(self._H.IS_SPECIAL_ABILITY_ENABLED, "h,i32->b", ped, pref) then
		local m = self:_read_meter(ped, pref)
		return pref, true, if m ~= nil and m > cal_max then m else cal_max
	end
	if call_b(self._H.IS_SPECIAL_ABILITY_ENABLED, "h,i32->b", ped, alt) then
		local m = self:_read_meter(ped, alt)
		return alt, true, if m ~= nil and m > cal_max then m else cal_max
	end
	local m = self:_read_meter(ped, pref)
	return pref, false, if m ~= nil and m > cal_max then m else cal_max
end

-- Detects entering/exiting/jumping-out-of vehicle so Focus re-arm doesn't thrash CTaskExitVehicle.
function M:_is_in_veh_transition(ped: any): boolean
	if not valid_ped(self._natives, ped) then
		return false
	end
	if call_b(self._H.IS_PED_JUMPING_OUT_OF_VEHICLE, "h->b", ped) then
		return true
	end
	local veh_last = call_h(self._H.GET_VEHICLE_PED_IS_USING, "h,b->h", ped, true)
	if veh_last ~= nil and valid_ped(self._natives, veh_last) then
		if call_b(self._H.IS_PED_EXITING_TRANSPORT, "h,h->b", ped, veh_last) then
			return true
		end
	end
	local veh_ent = call_h(self._H.GET_VEHICLE_PED_IS_ENTERING, "h,b->h", ped, false)
	if veh_ent ~= nil and valid_ped(self._natives, veh_ent) then
		if call_b(self._H.IS_PED_ENTERING_TRANSPORT, "h,h,b->b", ped, veh_ent, false) then
			return true
		end
	end
	return false
end

function M:_pin_meter(ped: any, slot: number, target: number, cur_hint: number?): boolean
	if not is_finite_num(target) or target < 0 then
		return false
	end
	local pin_mode = self:_cal().focus_pin_mode or "meter"
	if pin_mode == "charge" then
		local cur = if is_finite_num(cur_hint) then cur_hint else self:_read_meter(ped, slot)
		local delta = if cur ~= nil then math.max(0.0, target - cur) else 0.0
		if delta <= 0.0 then
			return true
		end
		local ok = raw_call(self._H.VI_CHARGE_SPECIAL_ABILITY, "h,i32,f32,b,b->", ped, slot, delta, true, true)
		return ok
	elseif pin_mode == "part" then
		local part = math.max(1, math.floor(target))
		local ok = raw_call(self._H.VI_FILL_SPECIAL_ABILITY_PART, "h,i32,i32->", ped, slot, part)
		return ok
	end

	local ok = raw_call(self._H.SET_SPECIAL_ABILITY_METER, "h,i32,f32->", ped, slot, target)
	if ok then
		return true
	end
	local cur = if is_finite_num(cur_hint) then cur_hint else self:_read_meter(ped, slot)
	if cur ~= nil then
		local delta = math.max(0.0, target - cur)
		if delta <= 0.0 then
			return true
		end
		local ok_c = raw_call(self._H.VI_CHARGE_SPECIAL_ABILITY, "h,i32,f32,b,b->", ped, slot, delta, true, true)
		if ok_c then
			return true
		end
	end
	return raw_call(self._H.VI_FILL_SPECIAL_ABILITY_PART, "h,i32,i32->", ped, slot, math.max(1, math.floor(target)))
end

-- Refreshes per-character slot & m_max without ratcheting Jason's bar onto Lucia!
function M:_refresh_char_profile(ped: any, force_probe: boolean?): (number, boolean)
	local ckey, chash = self:_read_char_key(ped)
	local switched = (self.ped_handle ~= ped) or (self.char_hash ~= chash and chash ~= 0)
	local prof = self._char_profiles[ckey]
	local slot, enabled, m_max

	if prof ~= nil and not force_probe and not switched then
		slot = prof.slot
		enabled = call_b(self._H.IS_SPECIAL_ABILITY_ENABLED, "h,i32->b", ped, slot)
		if not enabled then
			-- Also check alternate slot dynamically in case Lucia/Jason switched or unlocked slot 0 vs 1.
			slot, enabled, m_max = self:_select_focus_slot_readonly(ped)
			if enabled then
				prof.slot = slot
				prof.m_max = m_max
			else
				m_max = prof.m_max
			end
		else
			local cur = self:_read_meter(ped, slot)
			m_max = if cur ~= nil and cur > prof.m_max then cur else prof.m_max
			prof.m_max = m_max
		end
	else
		slot, enabled, m_max = self:_select_focus_slot_readonly(ped)
		if prof == nil then
			prof = { slot = slot, m_max = m_max, enabled = enabled }
			self._char_profiles[ckey] = prof
		else
			prof.slot = slot
			prof.m_max = m_max
			prof.enabled = enabled
		end
	end

	self.ped_handle = ped
	self.char_hash = chash
	self.slot = slot
	if switched then
		-- Reset ceiling strictly to the active character's true m_max (no cross-lead ratchet!).
		self.m_max = m_max
		self._meter_seeded = false
		self._focus_confirmed_on = false
		self._unconfirmed_ticks = 0
	elseif m_max > self.m_max then
		self.m_max = m_max
	end

	if self._logged_char_key ~= ckey then
		self._logged_char_key = ckey
		local log_ch: number = if is_finite_num(chash) then (chash :: number) else 0
		local log_sl: number = if is_finite_num(slot) then (slot :: number) else 0
		log_line(string.format("%schar=0x%08X slot=%d enabled=%s m_max=%.2f", LOG_TAG, log_ch, log_sl, tostring(enabled), self.m_max))
	end
	return slot, enabled
end

function M:_refresh_m_max(ped: any)
	self:_refresh_char_profile(ped, false)
end

function M:set_m_max(val: number)
	if is_finite_num(val) and val > 0 then
		self.m_max = val
		if self.ped_handle ~= nil then
			local ckey = self:_read_char_key(self.ped_handle)
			local prof = self._char_profiles[ckey]
			if prof ~= nil then
				prof.m_max = val
			end
		end
	end
end

function M:on_ped_changed(new_ped: any)
	if new_ped ~= self.ped_handle and valid_ped(self._natives, new_ped) then
		local prev_slot = self.slot
		local prev_engaged = self._focus_engaged
		local prev_ped = self.ped_handle
		-- Deactivate Focus cleanly on the old lead handle before switching slot profile.
		if prev_engaged and prev_ped ~= nil and valid_ped(self._natives, prev_ped) then
			pcall(self._deactivate_focus, self, prev_ped, prev_slot, false)
			self._focus_engaged = false
		end
		self:_refresh_char_profile(new_ped, true)
	end
end

function M:_apply_tc_overrides()
	local ovs = self._cfg and self._cfg.slowmo_tc_overrides
	if type(ovs) ~= "table" then
		return
	end
	for var_hash, val in ovs do
		if type(var_hash) == "number" and var_hash ~= 0 and is_finite_num(val) then
			if self._natives and self._natives.set_timecycle_var_override then
				pcall(self._natives.set_timecycle_var_override, var_hash, val)
			else
				raw_call("VISE::_SET_TIMECYCLE_VAR_OVERRIDE", "u32,f32->b", var_hash, val)
			end
			self._tc_overrides[var_hash] = true
		end
	end
end

function M:_clear_tc_overrides()
	if self._natives and self._natives.clear_all_timecycle_overrides then
		pcall(self._natives.clear_all_timecycle_overrides)
	end
	for var_hash in self._tc_overrides do
		if type(var_hash) == "number" and var_hash ~= 0 then
			raw_call("VISE::_CLEAR_TIMECYCLE_VAR_OVERRIDE", "u32->b", var_hash)
		end
		self._tc_overrides[var_hash] = nil
	end
end

function M:_apply_animpostfx_suppress(is_edge: boolean)
	local cands = self._cfg and self._cfg.slowmo_animpostfx_candidates
	if type(cands) == "table" and #cands > 0 then
		for i = 1, #cands do
			local h = cands[i]
			if type(h) == "number" and h ~= 0 then
				if call_b(self._H.ANIMPOSTFX_IS_STACKHASH_PLAYING, "u32->b", h) then
					raw_call(self._H.ANIMPOSTFX_STOP_STACKHASH, "u32->", h)
				end
			end
		end
		return
	end
	if is_edge or (self._cfg ~= nil and self._cfg.slowmo_stop_all_postfx_per_tick == true) then
		raw_call(self._H.ANIMPOSTFX_STOP_ALL, "->")
	end
end

function M:_deactivate_audio_slowmo()
	local audio_mode = self:_cal().focus_audio_mode
	if audio_mode == nil then
		audio_mode = self.last_audio_mode
	end
	if type(audio_mode) == "number" and is_finite_num(audio_mode) then
		self.last_audio_mode = audio_mode
		raw_call(self._H.DEACTIVATE_AUDIO_SLOWMO_MODE, "i32->", math.floor(audio_mode))
	end
end

function M:_apply_fx_suppression(ped: any, slot: number, is_edge: boolean)
	self._focus_fx_dirty = true
	raw_call(self._H.SET_DEAD_EYE_AURA_BY_HASH, "h,i32,u32->", ped, slot, 0)
	raw_call(self._H.DISABLE_INTERACTIVE_FOCUS_PRESET, "i32,i32->", slot, 0)
	raw_call(self._H.CLEAR_INTERACTIVE_FOCUS, "i32->", slot)
	self:_apply_animpostfx_suppress(is_edge)
	if is_edge then
		raw_call(self._H.CLEAR_TIMECYCLE_MODIFIER, "->")
	end
	raw_call(self._H.SET_TIMECYCLE_MODIFIER_STRENGTH, "f32->", 0.0)
	raw_call(self._H.SET_TRANSITION_OUT_OF_TIMECYCLE, "f32->", 0.0)
	if is_edge then
		self:_apply_tc_overrides()
		self:_deactivate_audio_slowmo()
	end
end

function M:_restore_fx_state()
	self:_clear_tc_overrides()
	local strength = is_finite_num(self.pre_tc_strength) and self.pre_tc_strength or DEFAULT_TC_STRENGTH
	raw_call(self._H.SET_TIMECYCLE_MODIFIER_STRENGTH, "f32->", strength)
	raw_call(self._H.SET_TRANSITION_OUT_OF_TIMECYCLE, "f32->", 0.0)
	self._focus_fx_dirty = false
end

function M:_reset_multiplier()
	if self.mult_applied then
		raw_call(self._H.RESET_SPECIAL_ABILITY_MULTIPLIER, "->")
		self.mult_applied = false
	end
end

function M:_flush_pending_reenable()
	local ped = self._pending_reenable_ped
	if ped == nil then
		return
	end
	local slot = self._pending_reenable_slot
	self._pending_reenable_ped = nil
	self._pending_reenable_slot = 0
	self._pending_reenable_ticks = 0
	if valid_ped(self._natives, ped) then
		raw_call(self._H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, slot, false)
	end
end

function M:_flush_pending_reenable_if_same(ped: any, slot: number)
	if self._pending_reenable_ped == ped and self._pending_reenable_slot == slot then
		self:_flush_pending_reenable()
	end
end

function M:service_pending(_dt: number?)
	local ped = self._pending_reenable_ped
	if ped == nil then
		return
	end
	if self._pending_reenable_ticks > 0 then
		self._pending_reenable_ticks -= 1
	end
	if self._pending_reenable_ticks <= 0 then
		local slot = self._pending_reenable_slot
		self._pending_reenable_ped = nil
		self._pending_reenable_slot = 0
		self._pending_reenable_ticks = 0
		if valid_ped(self._natives, ped) then
			raw_call(self._H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, slot, false)
		end
	end
end

function M:_deactivate_focus(ped: any, slot: number, immediate_reenable: boolean?)
	if not valid_ped(self._natives, ped) then
		return
	end
	local mode = self:_cal().focus_deactivate_mode or "reset"
	if mode == "disabled" or mode == "deactivate" then
		if self._pending_reenable_ped ~= nil and (self._pending_reenable_ped ~= ped or self._pending_reenable_slot ~= slot) then
			self:_flush_pending_reenable()
		end
		raw_call(self._H.SPECIAL_ABILITY_SET_DISABLED, "h,i32,b->", ped, slot, true)
		self._pending_reenable_ped = ped
		self._pending_reenable_slot = slot
		self._pending_reenable_ticks = PENDING_REENABLE_TICKS
		if immediate_reenable then
			self:_flush_pending_reenable()
		end
	elseif mode == "toggle" then
		if call_b(self._H.IS_SPECIAL_ABILITY_ACTIVE, "h,i32->b", ped, slot) then
			raw_call(self._H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, slot)
		end
	else
		raw_call(self._H.VI_RESET_SPECIAL_ABILITY, "h,i32->", ped, slot)
	end
end

function M:_release_focus_for_hold(deactivate_native: boolean)
	if self._focus_engaged then
		if deactivate_native then
			self:_deactivate_focus(self.ped_handle, self.slot, false)
		end
		self._focus_engaged = false
		self._focus_confirmed_on = false
		self._unconfirmed_ticks = 0
	end
	self:_reset_multiplier()
	if self._focus_fx_dirty then
		self:_restore_fx_state()
	end
end

function M:_engage_focus(ped: any, now_s: number, reset_meter_stats: boolean)
	local cal = self:_cal()
	raw_call(self._H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, self.slot)
	if cal.focus_mult_ok == true then
		if raw_call(self._H.SET_SPECIAL_ABILITY_MULTIPLIER, "f32->", 0.0) then
			self.mult_applied = true
		end
	end
	self:_pin_meter(ped, self.slot, self.m_max, self.pre_meter)
	self:_apply_fx_suppression(ped, self.slot, true)

	self._focus_engaged = true
	self._unconfirmed_ticks = 0
	self.last_rearm_t = now_s
	self._last_avail_check_t = now_s
	if reset_meter_stats then
		self.cur_meter = self.m_max
		self.min_meter = self.m_max
		self.max_meter = self.m_max
		self.sawtooth_max_drop = 0.0
		self._meter_seeded = false
	end
	if self._cfg ~= nil and self._cfg.focus_apply_timescale == true then
		self:_apply_timescale(self:get_speed())
	else
		self:_release_timescale()
	end
end

function M:_enter_fallback(reason: string, now_s: number, deactivate_focus: boolean)
	if self._focus_engaged or self._focus_fx_dirty or self.mult_applied then
		self:_release_focus_for_hold(deactivate_focus)
	end
	self.fallback_active = true
	self._fallback_reason = reason
	self.stable_since_t = nil
	self._last_avail_check_t = now_s
	self:_apply_timescale(self:get_speed())
end

function M:_switch_backend_live(next_backend: string, ped: any?, now_s: number)
	if next_backend == self.backend then
		return
	end
	local old_backend = self.backend
	if old_backend == "focus" then
		local saved_meter = self.pre_meter
		local old_ped = self.ped_handle
		local old_slot = self.slot
		self:_release_focus_for_hold(true)
		if saved_meter ~= nil and (self._cfg == nil or self._cfg.restore_meter_on_exit ~= false) then
			if valid_ped(self._natives, old_ped) then
				self:_pin_meter(old_ped, old_slot, saved_meter, self:_read_meter(old_ped, old_slot))
			end
		end
		self.pre_meter = nil
		self.pre_tc_idx = nil
		self.pre_tc_strength = nil
		self._meter_seeded = false
	end

	self.backend = next_backend
	self.fallback_active = false
	self._fallback_reason = nil
	self.rearm_retries = 0
	self.stable_since_t = nil
	self.last_rearm_t = now_s
	self._last_avail_check_t = now_s

	if not self.active or self.suspended or self.paused_reason ~= nil then
		self:_release_timescale()
		self:_compute_hold_mode()
		return
	end

	if next_backend == "timescale" then
		if call_b(self._H.IS_PLAYER_SWITCH_IN_PROGRESS, "->b") then
			self:_release_timescale()
			self.paused_reason = "switch"
		else
			self.stable_since_t = now_s
			self:_apply_timescale(self:get_speed())
		end
		self:_compute_hold_mode()
		return
	end

	local use_ped = if ped ~= nil then ped else self.ped_handle
	if call_b(self._H.IS_PLAYER_SWITCH_IN_PROGRESS, "->b") then
		self:_release_timescale()
		self.paused_reason = "switch"
		self:_compute_hold_mode()
		return
	end
	if not valid_ped(self._natives, use_ped) or call_b(self._H.IS_ENTITY_DEAD, "h->b", use_ped) then
		self:_release_timescale()
		self.paused_reason = "dead"
		self:_compute_hold_mode()
		return
	end

	local slot, focus_enabled = self:_refresh_char_profile(use_ped, false)
	self:_flush_pending_reenable_if_same(use_ped, slot)
	self.pre_meter = self:_read_meter(use_ped, slot)
	self.pre_tc_idx = call_i32(self._H.GET_TIMECYCLE_MODIFIER_INDEX, "->i32")
	self.pre_tc_strength = (self._cfg and is_finite_num(self._cfg.default_tc_strength)) and self._cfg.default_tc_strength or nil
	self._focus_confirmed_on = false
	self._unconfirmed_ticks = 0

	if focus_enabled then
		self:_engage_focus(use_ped, now_s, true)
	else
		self:_enter_fallback("disabled", now_s, false)
	end
	self:_compute_hold_mode()
end

function M:set_backend(backend: string, ped: any?, now_s: number?): string
	local next_backend = normalize_backend(backend)
	if self._cfg ~= nil then
		self._cfg.slowmo_backend = next_backend
	end
	local t = is_finite_num(now_s) and now_s or 0.0
	self:_switch_backend_live(next_backend, ped, t)
	return self.backend
end

function M:_start_or_resume(ped: any?, now_s: number?, is_resume: boolean): (boolean, string?)
	local t = is_finite_num(now_s) and now_s or 0.0
	local use_ped = if ped ~= nil then ped else self.ped_handle
	local saved_pre_meter = if is_resume then self.pre_meter else nil
	local saved_pre_tc_idx = if is_resume then self.pre_tc_idx else nil
	local saved_pre_tc_strength = if is_resume then self.pre_tc_strength else nil
	local keep = keep_on_action(self._cfg) or is_resume

	local cal = self:_cal()
	self.last_audio_mode = cal.focus_audio_mode
	self.backend = resolve_backend(self._cfg)

	local switching = call_b(self._H.IS_PLAYER_SWITCH_IN_PROGRESS, "->b")
	local ped_ok = valid_ped(self._natives, use_ped)
	local dead = ped_ok and call_b(self._H.IS_ENTITY_DEAD, "h->b", use_ped)

	if self.backend == "timescale" then
		if not ped_ok and not is_resume then
			return false, "invalid_ped"
		end
		self.active = true
		self.user_enabled = true
		self.suspended = false
		self.fallback_active = false
		self._fallback_reason = nil
		self._focus_engaged = false
		self._focus_confirmed_on = false
		self._unconfirmed_ticks = 0
		self.rearm_retries = 0
		self.last_rearm_t = t
		self._last_avail_check_t = t
		if not is_resume then
			self.active_duration_s = 0.0
		end
		if ped_ok then
			self.ped_handle = use_ped
			local _, chash = self:_read_char_key(use_ped)
			self.char_hash = chash
		end
		-- Pause global timescale cleanly during Jason<->Lucia switch sky-cam!
		if switching then
			if not keep then
				self.active = false
				self.user_enabled = false
				self:_compute_hold_mode()
				return false, "switch_in_progress"
			end
			self.paused_reason = "switch"
			self.stable_since_t = nil
			self:_release_timescale()
			self:_compute_hold_mode()
			return true, nil
		end
		if dead or not ped_ok then
			if not keep then
				self.active = false
				self.user_enabled = false
				self:_compute_hold_mode()
				return false, (if dead then "ped_dead" else "invalid_ped")
			end
			self.paused_reason = "dead"
			self.stable_since_t = nil
			self:_release_timescale()
			self:_compute_hold_mode()
			return true, nil
		end
		self.paused_reason = nil
		self.stable_since_t = t
		self:_apply_timescale(self:get_speed())
		self:_compute_hold_mode()
		return true, nil
	end

	-- "focus" backend
	if not ped_ok and not is_resume then
		return false, "invalid_ped"
	end
	if switching then
		if not keep then
			return false, "switch_in_progress"
		end
		self.active = true
		self.user_enabled = true
		self.suspended = false
		self.paused_reason = "switch"
		self.fallback_active = false
		self._fallback_reason = nil
		self._focus_engaged = false
		self._focus_confirmed_on = false
		self._unconfirmed_ticks = 0
		self.stable_since_t = nil
		self.last_rearm_t = t
		self._last_avail_check_t = t
		if not is_resume then
			self.active_duration_s = 0.0
		end
		if ped_ok then
			self.ped_handle = use_ped
		end
		if is_resume then
			self.pre_meter = saved_pre_meter
			self.pre_tc_idx = saved_pre_tc_idx
			self.pre_tc_strength = saved_pre_tc_strength
		end
		self:_release_timescale()
		self:_compute_hold_mode()
		return true, nil
	end
	if dead or not ped_ok then
		if not keep then
			return false, (if dead then "ped_dead" else "invalid_ped")
		end
		self.active = true
		self.user_enabled = true
		self.suspended = false
		self.paused_reason = "dead"
		self.fallback_active = false
		self._fallback_reason = nil
		self._focus_engaged = false
		self._focus_confirmed_on = false
		self._unconfirmed_ticks = 0
		self.stable_since_t = nil
		self.last_rearm_t = t
		self._last_avail_check_t = t
		if ped_ok then
			self.ped_handle = use_ped
		end
		if is_resume then
			self.pre_meter = saved_pre_meter
			self.pre_tc_idx = saved_pre_tc_idx
			self.pre_tc_strength = saved_pre_tc_strength
		else
			self.active_duration_s = 0.0
		end
		self:_release_timescale()
		self:_compute_hold_mode()
		return true, nil
	end

	-- Read-only per-character slot probe (handles Jason & Lucia seamlessly!).
	local slot, focus_enabled = self:_refresh_char_profile(use_ped, false)
	self:_flush_pending_reenable_if_same(use_ped, slot)
	if not focus_enabled and not keep then
		return false, "focus_disabled"
	end

	self.active = true
	self.user_enabled = true
	self.suspended = false
	self.paused_reason = nil
	self.fallback_active = false
	self._fallback_reason = nil
	self._focus_confirmed_on = false
	self._unconfirmed_ticks = 0
	self.rearm_retries = 0
	self.stable_since_t = nil
	self.last_rearm_t = t
	self._last_avail_check_t = t
	if not is_resume then
		self.active_duration_s = 0.0
	end

	if is_resume and saved_pre_meter ~= nil then
		self.pre_meter = saved_pre_meter
	else
		self.pre_meter = self:_read_meter(use_ped, slot)
	end
	if is_resume and saved_pre_tc_idx ~= nil then
		self.pre_tc_idx = saved_pre_tc_idx
	else
		self.pre_tc_idx = call_i32(self._H.GET_TIMECYCLE_MODIFIER_INDEX, "->i32")
	end
	if is_resume and saved_pre_tc_strength ~= nil then
		self.pre_tc_strength = saved_pre_tc_strength
	else
		self.pre_tc_strength = (self._cfg and is_finite_num(self._cfg.default_tc_strength)) and self._cfg.default_tc_strength or nil
	end

	if focus_enabled then
		self:_engage_focus(use_ped, t, not is_resume)
	else
		self:_enter_fallback("disabled", t, false)
	end
	self:_compute_hold_mode()
	return true, nil
end

function M:enter(ped: any, now_s: number): (boolean, string?)
	return self:_start_or_resume(ped, now_s, false)
end

function M:resume(ped: any?, now_s: number?): (boolean, string?)
	return self:_start_or_resume(ped, now_s, true)
end

function M:tick(dt: number, ped: any, now_s: number): (boolean, string?)
	if not self.active or self.suspended then
		self:_compute_hold_mode()
		return true, nil
	end

	local desired_backend = resolve_backend(self._cfg)
	if desired_backend ~= self.backend then
		self:_switch_backend_live(desired_backend, ped, now_s)
		return true, nil
	end

	local keep = keep_on_action(self._cfg)
	local switching = call_b(self._H.IS_PLAYER_SWITCH_IN_PROGRESS, "->b")
	local ped_ok = valid_ped(self._natives, ped)
	local dead = ped_ok and call_b(self._H.IS_ENTITY_DEAD, "h->b", ped)
	self.in_veh_transition = ped_ok and not dead and not switching and self:_is_in_veh_transition(ped)

	if self.backend == "timescale" then
		-- Pause global timescale cleanly during Jason<->Lucia switch sky-cam!
		if switching then
			if not keep then
				return false, "switch_in_progress"
			end
			if self.paused_reason ~= "switch" then
				self.paused_reason = "switch"
				self.stable_since_t = nil
				self:_release_timescale()
			end
			self:_compute_hold_mode()
			return true, nil
		end
		if dead or not ped_ok then
			if not keep then
				return false, (if dead then "ped_dead" else "invalid_ped")
			end
			if self.paused_reason ~= "dead" then
				self.paused_reason = "dead"
				self.stable_since_t = nil
				self:_release_timescale()
			end
			self:_compute_hold_mode()
			return true, nil
		end
		if self.paused_reason ~= nil then
			self.paused_reason = nil
			self.stable_since_t = now_s
		end
		if ped ~= self.ped_handle then
			self.ped_handle = ped
			local _, chash = self:_read_char_key(ped)
			self.char_hash = chash
		end
		if is_finite_num(dt) and dt > 0 then
			self.active_duration_s += dt
		end
		self:_apply_timescale(self:get_speed())
		self:_compute_hold_mode()
		return true, nil
	end

	-- "focus" backend
	if switching then
		if not keep then
			return false, "switch_in_progress"
		end
		if self.paused_reason ~= "switch" then
			self:_release_focus_for_hold(true)
			self:_release_timescale()
			self.fallback_active = false
			self._fallback_reason = nil
			self.paused_reason = "switch"
			self.stable_since_t = nil
		end
		self:_compute_hold_mode()
		return true, nil
	end

	if dead or not ped_ok then
		if not keep then
			return false, (if dead then "ped_dead" else "invalid_ped")
		end
		if self.paused_reason ~= "dead" then
			self:_release_focus_for_hold(true)
			self:_release_timescale()
			self.fallback_active = false
			self._fallback_reason = nil
			self.paused_reason = "dead"
			self.stable_since_t = nil
		end
		self:_compute_hold_mode()
		return true, nil
	end

	-- Recover seamlessly from transient dead/switch pause while preserving pre_meter.
	if self.paused_reason ~= nil then
		self.paused_reason = nil
		local slot, focus_enabled = self:_refresh_char_profile(ped, false)
		if self.pre_meter == nil then
			self.pre_meter = self:_read_meter(ped, slot)
		end
		if self._pending_reenable_ticks <= 0 and focus_enabled then
			self._focus_confirmed_on = false
			self._unconfirmed_ticks = 0
			self:_engage_focus(ped, now_s, false)
		else
			self:_enter_fallback("disabled", now_s, false)
		end
		self:_compute_hold_mode()
		return true, nil
	end

	if is_finite_num(dt) and dt > 0 then
		self.active_duration_s += dt
	end

	if ped ~= self.ped_handle then
		local prev_slot = self.slot
		local prev_ped = self.ped_handle
		if self._focus_engaged and prev_ped ~= nil and valid_ped(self._natives, prev_ped) then
			pcall(self._deactivate_focus, self, prev_ped, prev_slot, false)
			self._focus_engaged = false
		end
		local _, focus_enabled = self:_refresh_char_profile(ped, true)
		if focus_enabled then
			self:_engage_focus(ped, now_s, false)
		else
			self:_enter_fallback("disabled", now_s, false)
		end
		self:_compute_hold_mode()
		return true, nil
	end

	local slot = self.slot
	local speed = self:get_speed()
	local focus_apply_ts = (self._cfg ~= nil and self._cfg.focus_apply_timescale == true)

	-- Pure disabled-fallback hold: assert timescale every tick and poll Focus availability every 250 ms
	-- (skipping re-arm spam while mid car-exit/enter animation so CTaskExitVehicle stays smooth!).
	if self.fallback_active and not self._focus_engaged then
		self:_apply_timescale(speed)
		if (not self.in_veh_transition) and self._pending_reenable_ticks <= 0 and (now_s - self._last_avail_check_t) >= REARM_COOLDOWN_S then
			self._last_avail_check_t = now_s
			self.last_rearm_t = now_s
			local next_slot, en = self:_select_focus_slot_readonly(ped)
			if en then
				self.slot = next_slot
				self._focus_confirmed_on = false
				self._unconfirmed_ticks = 0
				self:_engage_focus(ped, now_s, false)
				-- Keep fallback_active + timescale asserted until IS_SPECIAL_ABILITY_ACTIVE confirms true.
				self.fallback_active = true
				self._fallback_reason = "rearm"
				self:_apply_timescale(speed)
			end
		end
		self:_compute_hold_mode()
		return true, nil
	end

	-- Read & track meter telemetry (seeded on first post-pin read, never polluted by pre_meter).
	local cur = self:_read_meter(ped, slot)
	if cur ~= nil then
		self.cur_meter = cur
		if not self._meter_seeded then
			self._meter_seeded = true
			self.min_meter = cur
			self.max_meter = cur
			local drop = self.m_max - cur
			self.sawtooth_max_drop = if drop > 0.0 then drop else 0.0
		else
			if cur < self.min_meter then
				self.min_meter = cur
			end
			if cur > self.max_meter then
				self.max_meter = cur
			end
			local drop = self.m_max - cur
			if drop > self.sawtooth_max_drop then
				self.sawtooth_max_drop = drop
			end
		end
	end

	self:_pin_meter(ped, slot, self.m_max, cur)
	self:_apply_fx_suppression(ped, slot, false)

	local is_on = call_b(self._H.IS_SPECIAL_ABILITY_ACTIVE, "h,i32->b", ped, slot)
	if is_on then
		self._focus_confirmed_on = true
		self._unconfirmed_ticks = 0
		if self.fallback_active then
			self.fallback_active = false
			self._fallback_reason = nil
		end
		if focus_apply_ts then
			self:_apply_timescale(speed)
		else
			self:_release_timescale()
		end
		if self.stable_since_t == nil then
			self.stable_since_t = now_s
		elseif (now_s - self.stable_since_t) >= STABLE_RESET_S then
			self.rearm_retries = 0
		end
	else
		self.stable_since_t = nil
		self._unconfirmed_ticks += 1

		-- Mid car-exit/enter guard: hold steady user speed via timescale without spamming
		-- SPECIAL_ABILITY_SET_ACTIVATE (avoids Focus<->timescale thrash inside CTaskExitVehicle).
		if self.in_veh_transition then
			if keep then
				self.fallback_active = true
				self._fallback_reason = "veh_transition"
				self:_apply_timescale(speed)
			end
			self:_compute_hold_mode()
			return true, nil
		end

		if keep then
			-- Eliminate 250 ms dead window on Lucia / unsupported slots: engage hold:ts after 3 unconfirmed ticks!
			if self.fallback_active or self._focus_confirmed_on or self._unconfirmed_ticks >= FOCUS_CONFIRM_MAX_TICKS then
				self.fallback_active = true
				self._fallback_reason = self._fallback_reason or "rearm"
				self:_apply_timescale(speed)
			elseif focus_apply_ts then
				self:_apply_timescale(speed)
			end
			if self._pending_reenable_ticks <= 0 and (now_s - self.last_rearm_t) >= REARM_COOLDOWN_S then
				self.last_rearm_t = now_s
				self._last_avail_check_t = now_s
				local next_slot, en = self:_select_focus_slot_readonly(ped)
				if en then
					self.slot = next_slot
					self.rearm_retries += 1
					self:_pin_meter(ped, next_slot, self.m_max, cur)
					raw_call(self._H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, next_slot)
					self:_deactivate_audio_slowmo()
					self.fallback_active = true
					self._fallback_reason = "rearm"
					self:_apply_timescale(speed)
				else
					self:_enter_fallback("disabled", now_s, false)
				end
			end
		else
			if focus_apply_ts then
				self:_apply_timescale(speed)
			end
			if (now_s - self.last_rearm_t) >= REARM_COOLDOWN_S then
				if self.rearm_retries >= MAX_REARM_RETRIES then
					self:_compute_hold_mode()
					return false, "rearm_exhausted"
				end
				self.rearm_retries += 1
				self.last_rearm_t = now_s
				local next_slot, en = self:_select_focus_slot_readonly(ped)
				if en then
					self.slot = next_slot
					raw_call(self._H.SPECIAL_ABILITY_SET_ACTIVATE, "h,i32->", ped, next_slot)
					self:_pin_meter(ped, next_slot, self.m_max, cur)
					self:_deactivate_audio_slowmo()
				end
			end
		end
	end

	self:_compute_hold_mode()
	return true, nil
end

function M:suspend(reason: string?)
	if not self.active then
		return
	end
	if self.suspended then
		if reason ~= nil then
			self.paused_reason = reason
		end
		self:_compute_hold_mode()
		return
	end
	self.suspended = true
	self.paused_reason = reason or "suspended"
	self.fallback_active = false
	self._fallback_reason = nil
	self.stable_since_t = nil
	self._unconfirmed_ticks = 0
	self:_release_timescale()
	if self._focus_engaged or self._focus_fx_dirty or self.mult_applied then
		self:_release_focus_for_hold(true)
	end
	self:_compute_hold_mode()
end

function M:exit()
	local was_timescale = (self.backend == "timescale")
	local ped = self.ped_handle
	local slot = self.slot
	local saved_meter = self.pre_meter
	local had_focus = self._focus_engaged
	local had_fx = self._focus_fx_dirty or self.mult_applied
	local need_ts_reset = self._timescale_applied or was_timescale

	self.active = false
	self.user_enabled = false
	self.suspended = false
	self.fallback_active = false
	self._fallback_reason = nil
	self._focus_engaged = false
	self._focus_confirmed_on = false
	self._unconfirmed_ticks = 0
	self.in_veh_transition = false
	self.paused_reason = nil
	self.stable_since_t = nil
	self.rearm_retries = 0

	if need_ts_reset then
		raw_call(self._H.SET_TIME_SCALE, "f32->", 1.0)
		raw_call(self._H.RESET_TIME_SCALE_EFFECTS, "->")
		self._timescale_applied = false
	end

	if had_focus then
		self:_deactivate_focus(ped, slot, false)
	end
	if had_focus or had_fx or not was_timescale then
		self:_reset_multiplier()
		if saved_meter ~= nil and (self._cfg == nil or self._cfg.restore_meter_on_exit ~= false) then
			if valid_ped(self._natives, ped) then
				self:_pin_meter(ped, slot, saved_meter, self:_read_meter(ped, slot))
			end
		end
		if had_fx or not was_timescale then
			self:_restore_fx_state()
		end
	end

	self.pre_meter = nil
	self.pre_tc_idx = nil
	self.pre_tc_strength = nil
	self._meter_seeded = false
	self:_compute_hold_mode()
end

function M:force_cleanup()
	local ped = self.ped_handle
	local slot = self.slot
	local had_focus = self._focus_engaged or self._focus_fx_dirty or self.mult_applied

	self.active = false
	self.user_enabled = false
	self.suspended = false
	self.fallback_active = false
	self._fallback_reason = nil
	self._focus_engaged = false
	self._focus_confirmed_on = false
	self._unconfirmed_ticks = 0
	self.in_veh_transition = false
	self.paused_reason = nil
	self.stable_since_t = nil
	self.rearm_retries = 0

	if had_focus and ped ~= nil and valid_ped(self._natives, ped) then
		pcall(self._deactivate_focus, self, ped, slot, true)
	end
	pcall(self._flush_pending_reenable, self)

	raw_call(self._H.RESET_SPECIAL_ABILITY_MULTIPLIER, "->")
	self.mult_applied = false
	pcall(self._clear_tc_overrides, self)
	raw_call(self._H.SET_TIMECYCLE_MODIFIER_STRENGTH, "f32->", DEFAULT_TC_STRENGTH)
	raw_call(self._H.SET_TRANSITION_OUT_OF_TIMECYCLE, "f32->", 0.0)
	self._focus_fx_dirty = false
	self:_deactivate_audio_slowmo()

	raw_call(self._H.SET_TIME_SCALE, "f32->", 1.0)
	raw_call(self._H.RESET_TIME_SCALE_EFFECTS, "->")
	self._timescale_applied = false

	self.pre_meter = nil
	self.pre_tc_idx = nil
	self.pre_tc_strength = nil
	self._meter_seeded = false
	self:_compute_hold_mode()
end

function M:get_telemetry()
	local t = self._telemetry
	local mode = self:_compute_hold_mode()
	t.active = self.active and not self.suspended and self.paused_reason == nil
	t.m_max = self.m_max
	t.cur_meter = self.cur_meter
	t.min_meter = self.min_meter
	t.max_meter = self.max_meter
	t.sawtooth_drop = self.sawtooth_max_drop
	t.rearm_retries = self.rearm_retries
	t.active_duration_s = self.active_duration_s
	t.backend = self.backend
	t.speed = self:get_speed()
	t.fallback_active = self.fallback_active
	t.paused_reason = self.paused_reason
	t.hold_mode = mode
	t.char_hash = self.char_hash
	t.slot = self.slot
	t.in_veh_transition = self.in_veh_transition
	return t
end

return M
