--!nonstrict
-- rewindvi_timestop.luau: Conservation-of-momentum Time Stop (Z / PAGEUP toggle).
-- Two genuine non-crutch modes via cfg.time_stop_mode:
--   "all"        — classic Time Stop: freezes player (or vehicle; never freezes
--                  a ped separately while mid-exit/enter transition!), optional
--                  tracked World vehicles when s_stop > 0, pauses clock,
--                  re-asserts SET_TIME_SCALE(s_stop) every tick, tracks max drift.
--   "world_only" — thin control client for RewindVI_INI.asi's 60 Hz 4-pool
--                  zero-alloc C11 world freeze engine (peds/vehicles/objects/
--                  pickups, density/spawners/weather/clock/AI/PTFX, zero game-
--                  memory hooks, 150 ms heartbeat + 500 ms watchdog auto-release).
--                  No silent 5-object Luau crutch fallback: requires bridge
--                  capability world_freeze == true && world_freeze_ver >= 1.

local M = {}

local MAX_WORLD_FROZEN = 16
local REPIN_DRIFT_M = 0.01
local WF_REQUIRED_VER = 1
local WF_HEARTBEAT_S = 0.15
local POST_EXIT_GRACE_BASE_S = 2.5
local POST_EXIT_GRACE_MAX_S = 6.0
local MIN_SLOWMO_SCALE = 0.05
local LOG_TAG = "[RewindVI][TS] "
local HEX_LUT = table.create(256)
for i = 0, 255 do
	HEX_LUT[i + 1] = string.format("%02x", i)
end

local FALLBACK_H = {
	GET_VEHICLE_PED_IS_USING = "0xE5D157829F6B52FE", -- "h,b->h"
	GET_VEHICLE_PED_IS_ENTERING = "0x27C85A0306D96E51", -- "h,b->h"
	GET_PED_LAST_VEHICLE_ALT = "0x1BAF6545A8D34CFD", -- "h->h"
	IS_PED_IN_ANY_VEHICLE = "0xE2DA35F466854298", -- "h,b,b,b->b"
	IS_PED_EXITING_TRANSPORT = "0x9FEA8FB799F9C643", -- "h,h->b"
	IS_PED_ENTERING_TRANSPORT = "0xF403FF699E619C67", -- "h,h,b->b"
	IS_PED_JUMPING_OUT_OF_VEHICLE = "0xDFBB49C9BCC22001", -- "h->b"
	TASK_LEAVE_ANY_VEHICLE = "0xC090DDB8AFB2AB20", -- "h,i32,i32->"
}

local function normalize_mode(mode: any): string
	if mode == "world_only" then
		return "world_only"
	end
	return "all"
end

local function is_finite(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function finite_or(x: any, fallback: number): number
	if type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge then
		return x
	end
	return fallback
end

local function default_log(msg: string)
	if vise and type(vise.log) == "function" then
		pcall(vise.log, msg)
	else
		print(msg)
	end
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

-- Encodes a raw 16-byte entity handle string to 32 lowercase hex chars (matching rvi_encode_entity_hex).
local function encode_handle_hex(h: any): string
	if type(h) ~= "string" or #h ~= 16 then
		return ""
	end
	local b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16 = string.byte(h, 1, 16)
	if (b1 + b2 + b3 + b4 + b5 + b6 + b7 + b8 + b9 + b10 + b11 + b12 + b13 + b14 + b15 + b16) == 0 then
		return ""
	end
	return HEX_LUT[b1 + 1] .. HEX_LUT[b2 + 1] .. HEX_LUT[b3 + 1] .. HEX_LUT[b4 + 1]
		.. HEX_LUT[b5 + 1] .. HEX_LUT[b6 + 1] .. HEX_LUT[b7 + 1] .. HEX_LUT[b8 + 1]
		.. HEX_LUT[b9 + 1] .. HEX_LUT[b10 + 1] .. HEX_LUT[b11 + 1] .. HEX_LUT[b12 + 1]
		.. HEX_LUT[b13 + 1] .. HEX_LUT[b14 + 1] .. HEX_LUT[b15 + 1] .. HEX_LUT[b16 + 1]
end

local function compute_exit_grace_s(slowmo_scale: number): number
	local s = finite_or(slowmo_scale, 1.0)
	if s < MIN_SLOWMO_SCALE then
		s = MIN_SLOWMO_SCALE
	elseif s > 1.0 then
		s = 1.0
	end
	local g = POST_EXIT_GRACE_BASE_S / s
	if g < POST_EXIT_GRACE_BASE_S then
		return POST_EXIT_GRACE_BASE_S
	elseif g > POST_EXIT_GRACE_MAX_S then
		return POST_EXIT_GRACE_MAX_S
	end
	return g
end

function M.new(deps: any)
	local natives = deps.natives
	local math3d = deps.math3d
	local ringbuf = deps.ringbuf
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local on_world_freeze = deps.on_world_freeze
	local get_slowmo_scale = deps.get_slowmo_scale
	local cal = natives.cal
	local H = resolve_hashes(natives)

	local self = {}
	self.active = false
	self.mode = normalize_mode(cfg.time_stop_mode)
	self.max_drift_m = 0.0
	self.elapsed_s = 0.0
	self.repin_count = 0
	self.s_stop_used = 0.0
	self.fwd_proj_warned = false
	self.world_frozen_count = 0
	-- Option 1 C-bridge live stats (zero Luau entity pool tables).
	self.wo_veh_count = 0
	self.wo_ped_count = 0
	self.wo_obj_count = 0
	self.wo_pkp_count = 0
	self.wo_scan_us = 0
	self.wo_watchdog_tripped = false
	self.wo_error = ""
	self.model_refresh_tried = false

	-- Bridge capability advertised via rewindvi:menu_lock_ready.
	local wf_bridge_ok = deps.world_freeze_capable == true
	local wf_bridge_ver = if is_finite(deps.world_freeze_ver) then math.floor(deps.world_freeze_ver) else 0
	local world_only_allowed = if deps.world_only_allowed ~= nil then deps.world_only_allowed == true else true
	local wf_sent_active = false
	local wf_hb_accum_s = 0.0
	local wf_seq = 0
	local wf_missing_warned = false

	-- Cached hex strings so steady-state heartbeats do zero string formatting.
	local cached_ped_h: any = nil
	local cached_ped_hex = ""
	local cached_veh_h: any = nil
	local cached_veh_hex = ""

	-- Car-exit / enter grace state (shared guard across both modes).
	local last_player_ped: any = nil
	local last_player_veh: any = nil
	local grace_veh: any = nil
	local grace_remaining_s = 0.0

	-- Pre-allocated world_frozen_list (used ONLY in "all" mode when s_stop > 0).
	local world_frozen_list = table.create(MAX_WORLD_FROZEN)
	for i = 1, MAX_WORLD_FROZEN do
		world_frozen_list[i] = { h = nil, model_u32 = 0 }
	end

	-- Pre-allocated Option 1 control payload reused on every edge/heartbeat.
	local wf_payload = {
		active = false,
		seq = 0,
		radius = 0.0,
		freeze_objects = true,
		freeze_pickups = true,
		freeze_weather = true,
		freeze_density = true,
		freeze_dynamic = false,
		restore_vel = true,
		slowmo_scale = 1.0,
		player_ped = "",
		player_veh = "",
	}

	local anchor = {
		valid = false,
		mover = nil,
		is_veh = false,
		model_u32 = 0,
		exit_trans_ped = nil,
		exit_trans_ped_model = 0,
		px = 0.0, py = 0.0, pz = 0.0,
		qx = 0.0, qy = 0.0, qz = 0.0, qw = 1.0,
		heading = 0.0,
		vx = 0.0, vy = 0.0, vz = 0.0,
		wx = 0.0, wy = 0.0, wz = 0.0,
		clock_valid = false,
		clock_h = 0, clock_m = 0, clock_s = 0,
		clock_day = 1, clock_mon = 0, clock_yr = 2026,
		world_frozen_list = world_frozen_list,
	}
	self.anchor = anchor

	local telemetry = {
		active = false,
		mode = self.mode,
		max_drift_m = 0.0,
		elapsed_s = 0.0,
		repin_count = 0,
		s_stop_used = 0.0,
		world_frozen_count = 0,
		wo_veh_count = 0,
		wo_ped_count = 0,
		wo_obj_count = 0,
		wo_pkp_count = 0,
		wo_scan_us = 0,
		wo_bridge_ready = false,
		wo_watchdog = false,
		wo_error = "",
		speed_ms = 0.0,
	}

	local function safe_native(hash: string, sig: string, ...: any): (boolean, any)
		if natives and type(natives.safe_call) == "function" then
			local ok, res = natives.safe_call(hash, sig, ...)
			return ok, res
		end
		if vise ~= nil and vise.native ~= nil and type(vise.native.call) == "function" then
			return pcall(vise.native.call, hash, sig, ...)
		end
		return false, nil
	end

	local function valid_ent(h: any): boolean
		if h == nil then
			return false
		end
		return natives.valid_entity(h) == true
	end

	local function read_slowmo_scale(): number
		if type(get_slowmo_scale) == "function" then
			local ok, s = pcall(get_slowmo_scale)
			if ok and is_finite(s) then
				if s < MIN_SLOWMO_SCALE then
					return MIN_SLOWMO_SCALE
				elseif s > 1.0 then
					return 1.0
				end
				return s
			end
		end
		return 1.0
	end

	local function get_ped_hex(h: any): string
		if h ~= cached_ped_h then
			cached_ped_h = h
			cached_ped_hex = if valid_ent(h) then encode_handle_hex(h) else ""
		end
		return cached_ped_hex
	end

	local function get_veh_hex(h: any): string
		if h ~= cached_veh_h then
			cached_veh_h = h
			cached_veh_hex = if valid_ent(h) then encode_handle_hex(h) else ""
		end
		return cached_veh_hex
	end

	-- Hardened player-vehicle & transition probe (compensates for GET_VEHICLE_PED_IS_USING(ped, false)
	-- returning null while driving or during ~1.5 s exit animation on build 1794606036!).
	local function probe_player_vehicle_state(ped: any, hint_veh: any): (any, boolean, any)
		if not valid_ent(ped) then
			return nil, false, nil
		end
		local veh_cur: any = nil
		local ok_cur, vc = safe_native(H.GET_VEHICLE_PED_IS_USING, "h,b->h", ped, false)
		if ok_cur and valid_ent(vc) then
			veh_cur = vc
		end

		if veh_cur == nil then
			local ok_in, in_any = safe_native(H.IS_PED_IN_ANY_VEHICLE, "h,b,b,b->b", ped, false, false, false)
			if ok_in and in_any == true then
				local ok_alt, va = safe_native(H.GET_PED_LAST_VEHICLE_ALT, "h->h", ped)
				if ok_alt and valid_ent(va) then
					veh_cur = va
				elseif valid_ent(hint_veh) then
					veh_cur = hint_veh
				end
			end
		end

		local veh_ent: any = nil
		local ok_ent, ve = safe_native(H.GET_VEHICLE_PED_IS_ENTERING, "h,b->h", ped, false)
		if ok_ent and valid_ent(ve) then
			veh_ent = ve
		end

		local veh_last: any = nil
		local ok_last, vl = safe_native(H.GET_VEHICLE_PED_IS_USING, "h,b->h", ped, true)
		if ok_last and valid_ent(vl) then
			veh_last = vl
		elseif valid_ent(hint_veh) then
			veh_last = hint_veh
		elseif valid_ent(last_player_veh) then
			veh_last = last_player_veh
		end

		local in_trans = false
		local trans_veh: any = nil

		local ok_jmp, jumping = safe_native(H.IS_PED_JUMPING_OUT_OF_VEHICLE, "h->b", ped)
		if ok_jmp and jumping == true then
			in_trans = true
			trans_veh = veh_cur or veh_last or veh_ent
		end

		if not in_trans and veh_last ~= nil then
			local ok_ex, exiting = safe_native(H.IS_PED_EXITING_TRANSPORT, "h,h->b", ped, veh_last)
			if ok_ex and exiting == true then
				in_trans = true
				trans_veh = veh_last
			end
		end

		if not in_trans and veh_ent ~= nil then
			local ok_en, entering = safe_native(H.IS_PED_ENTERING_TRANSPORT, "h,h,b->b", ped, veh_ent, false)
			if ok_en and entering == true then
				in_trans = true
				trans_veh = veh_ent
			end
		end

		local active_veh = veh_cur or veh_ent or (if in_trans then trans_veh else nil)
		return active_veh, in_trans, trans_veh
	end

	local function update_exit_grace(dt: number, ped: any, active_veh: any, in_trans: boolean, trans_veh: any): any
		local scale = read_slowmo_scale()
		if dt > 0.0 and grace_remaining_s > 0.0 then
			grace_remaining_s -= dt
			if grace_remaining_s <= 0.0 then
				grace_remaining_s = 0.0
				grace_veh = nil
			end
		end
		if in_trans and trans_veh ~= nil then
			grace_veh = trans_veh
			grace_remaining_s = compute_exit_grace_s(scale)
		elseif last_player_veh ~= nil and active_veh == nil and valid_ent(last_player_veh) then
			grace_veh = last_player_veh
			grace_remaining_s = compute_exit_grace_s(scale)
		elseif active_veh ~= nil and active_veh ~= grace_veh then
			-- Entered a different vehicle cleanly: clear stale grace on old car.
			grace_veh = nil
			grace_remaining_s = 0.0
		end
		last_player_ped = ped
		last_player_veh = active_veh
		return active_veh or (if grace_remaining_s > 0.0 and valid_ent(grace_veh) then grace_veh else nil)
	end

	local function has_wf_bridge(): boolean
		return type(on_world_freeze) == "function" and wf_bridge_ok and wf_bridge_ver >= WF_REQUIRED_VER
	end

	local function get_wf_radius(): number
		-- 0.0 means entire loaded world pool (no 85 m crutch cutoff!).
		local r = finite_or(cfg.world_freeze_radius, 0.0)
		if r <= 0.0 then
			return 0.0
		end
		if r < 5.0 then
			return 5.0
		elseif r > 1000.0 then
			return 1000.0
		end
		return r
	end

	local function send_wf(active: boolean, restore_vel: boolean, ped: any?, exempt_veh: any?): boolean
		if type(on_world_freeze) ~= "function" then
			wf_sent_active = false
			return false
		end
		wf_seq += 1
		wf_payload.active = active
		wf_payload.seq = wf_seq
		wf_payload.radius = get_wf_radius()
		wf_payload.freeze_objects = (cfg.world_freeze_objects ~= false)
		wf_payload.freeze_pickups = (cfg.world_freeze_pickups ~= false)
		wf_payload.freeze_weather = (cfg.world_freeze_weather ~= false)
		wf_payload.freeze_density = (cfg.world_freeze_density ~= false)
		wf_payload.freeze_dynamic = (cfg.world_freeze_dynamic == true)
		wf_payload.restore_vel = restore_vel
		wf_payload.slowmo_scale = read_slowmo_scale()
		wf_payload.player_ped = if active then get_ped_hex(ped) else ""
		wf_payload.player_veh = if active then get_veh_hex(exempt_veh) else ""
		wf_hb_accum_s = 0.0
		local ok, res = pcall(on_world_freeze, wf_payload)
		if active then
			wf_sent_active = ok and res ~= false
		else
			wf_sent_active = false
		end
		return ok and res ~= false
	end

	local function clear_wo_stats()
		self.wo_veh_count = 0
		self.wo_ped_count = 0
		self.wo_obj_count = 0
		self.wo_pkp_count = 0
		self.wo_scan_us = 0
	end

	local function apply_orientation(ent: any, is_veh: boolean, qx: number, qy: number, qz: number, qw: number, heading: number)
		local rx, ry, rz = math3d.quat_to_euler(qx, qy, qz, qw, cal.rot_is_deg == true)
		if is_finite(rx) and is_finite(ry) and is_finite(rz) then
			natives.set_rotation(ent, rx, ry, rz, 2, true)
		end
		if not is_veh and is_finite(heading) then
			natives.set_heading(ent, heading)
		end
	end

	-- Fail-closed identity guard: when expected model_u32 ~= 0, require get_model() to succeed and match.
	local function model_matches_closed(h: any, model_u32: number): boolean
		if model_u32 == 0 then
			return true
		end
		local ok_m, cur_model = natives.get_model(h)
		return ok_m == true and is_finite(cur_model) and cur_model == model_u32
	end

	local function unfreeze_handle_guarded(h: any, model_u32: number)
		if h == nil then
			return
		end
		pcall(function()
			if natives.valid_entity(h) and model_matches_closed(h, model_u32) then
				natives.freeze(h, false)
			end
		end)
	end

	local function unfreeze_world_list()
		local n = self.world_frozen_count
		for i = 1, n do
			local slot = world_frozen_list[i]
			local h = slot.h
			if h ~= nil then
				unfreeze_handle_guarded(h, slot.model_u32)
				slot.h = nil
				slot.model_u32 = 0
			end
		end
		self.world_frozen_count = 0
	end

	local function capture_clock()
		local ok_hms, h, m, s = natives.get_clock_hms()
		local ok_dmy, d, mo, y = natives.get_clock_dmy()
		if ok_hms and ok_dmy then
			anchor.clock_h, anchor.clock_m, anchor.clock_s = math.floor(h), math.floor(m), math.floor(s)
			anchor.clock_day, anchor.clock_mon, anchor.clock_yr = math.floor(d), math.floor(mo), math.floor(y)
			anchor.clock_valid = true
		else
			anchor.clock_valid = false
		end
	end

	local function restore_clock()
		if anchor.clock_valid then
			natives.set_clock_date(anchor.clock_day, anchor.clock_mon, anchor.clock_yr)
			natives.set_clock_time(anchor.clock_h, anchor.clock_m, anchor.clock_s, false)
		end
	end

	local function panic_eject_if_stuck(ped: any)
		if not valid_ent(ped) then
			return
		end
		local _, in_trans = probe_player_vehicle_state(ped, last_player_veh)
		if in_trans then
			-- Flag 16 = warp immediately out of wedged seat/door state (strictly panic-only!).
			safe_native(H.TASK_LEAVE_ANY_VEHICLE, "h,i32,i32->", ped, 0, 16)
		end
	end

	local function enter_all_internal(ped: any, mover: any, is_veh: boolean, capture_new_clock: boolean): (boolean, string?)
		local target = mover
		local target_is_veh = is_veh == true
		local exit_trans_ped: any = nil
		local exit_trans_ped_model = 0

		-- Car-exit guard: never freeze a ped independently while attached to a car door mid-exit/enter.
		if valid_ent(ped) then
			local hint_veh = if target_is_veh then target else nil
			local _, in_trans, trans_veh = probe_player_vehicle_state(ped, hint_veh)
			if in_trans and trans_veh ~= nil and valid_ent(trans_veh) then
				target = trans_veh
				target_is_veh = true
				exit_trans_ped = ped
				local ok_pm, pm = natives.get_model(ped)
				exit_trans_ped_model = if ok_pm and is_finite(pm) then pm else 0
			end
		end

		if not valid_ent(target) then
			if valid_ent(ped) then
				target = ped
				target_is_veh = false
			else
				return false, "invalid_mover"
			end
		end

		local ok_p, px, py, pz = natives.get_coords(target, true)
		if not ok_p then
			return false, "invalid_coords"
		end

		local ok_m, model_u32 = natives.get_model(target)
		local qx, qy, qz, qw = natives.get_quat_safe(target, math3d)
		qx, qy, qz, qw = math3d.quat_normalize(qx, qy, qz, qw)

		local ok_hd, heading = natives.get_heading(target)
		if not ok_hd then
			heading = math3d.heading_from_quat(qx, qy, qz, qw, cal.heading_is_deg == true)
		end

		local ok_v, vx, vy, vz = natives.get_speed_vector(target, false)
		if not ok_v then
			vx, vy, vz = 0.0, 0.0, 0.0
		end

		local wx, wy, wz = 0.0, 0.0, 0.0
		if cal.rotvel_is_angular then
			local ok_w, rwx, rwy, rwz = natives.get_rot_velocity(target)
			if ok_w then
				wx, wy, wz = rwx, rwy, rwz
			end
		end

		anchor.valid = true
		anchor.mover = target
		anchor.is_veh = target_is_veh
		anchor.model_u32 = ok_m and model_u32 or 0
		anchor.exit_trans_ped = exit_trans_ped
		anchor.exit_trans_ped_model = exit_trans_ped_model
		self.model_refresh_tried = false
		anchor.px, anchor.py, anchor.pz = px, py, pz
		anchor.qx, anchor.qy, anchor.qz, anchor.qw = qx, qy, qz, qw
		anchor.heading = heading
		anchor.vx, anchor.vy, anchor.vz = finite_or(vx, 0.0), finite_or(vy, 0.0), finite_or(vz, 0.0)
		anchor.wx, anchor.wy, anchor.wz = finite_or(wx, 0.0), finite_or(wy, 0.0), finite_or(wz, 0.0)

		if capture_new_clock then
			capture_clock()
		end

		self.mode = "all"
		self.max_drift_m = 0.0
		self.repin_count = 0
		self.fwd_proj_warned = false
		self.wo_error = ""
		self.wo_watchdog_tripped = false
		self.s_stop_used = finite_or(cal.s_stop, 0.0)

		natives.pause_clock(true, false)
		natives.freeze(target, true)

		-- Optional tracked World entities when s_stop > 0.
		unfreeze_world_list()
		if cfg.time_stop_freeze_world and self.s_stop_used > 0.0 and ringbuf then
			local wcount = 0
			local max_w = math.min(MAX_WORLD_FROZEN, cfg.world_max_entities or MAX_WORLD_FROZEN)
			if type(ringbuf.track_keys) == "function" then
				local keys = ringbuf:track_keys()
				local has_meta_fn = type(ringbuf.get_owner_meta) == "function"
				local has_track_fn = type(ringbuf.get_track) == "function"
				for i = 1, #keys do
					if wcount >= max_w then
						break
					end
					local k = keys[i]
					local meta = if has_meta_fn then ringbuf:get_owner_meta(k) else nil
					local tr = if has_track_fn then ringbuf:get_track(k) else nil
					local h = if type(meta) == "table" and meta.handle ~= nil then meta.handle else k
					local kind = if type(meta) == "table" and meta.kind ~= nil then meta.kind elseif tr ~= nil then tr.kind else nil
					local model_u32 = 0
					if type(meta) == "table" and is_finite(meta.model) then
						model_u32 = math.floor(meta.model)
					elseif type(meta) == "table" and is_finite(meta.model_u32) then
						model_u32 = math.floor(meta.model_u32)
					elseif tr ~= nil and is_finite(tr.model) then
						model_u32 = math.floor(tr.model)
					end
					if kind ~= "player"
						and model_u32 ~= 0
						and h ~= nil
						and h ~= target
						and h ~= ped
						and h ~= exit_trans_ped
						and natives.valid_entity(h)
						and model_matches_closed(h, model_u32)
					then
						natives.freeze(h, true)
						wcount += 1
						local dst = world_frozen_list[wcount]
						dst.h = h
						dst.model_u32 = model_u32
					end
				end
			elseif ringbuf.world_slots then
				for i = 1, max_w do
					local ws = ringbuf.world_slots[i]
					if ws and ws.active and ws.handle ~= nil and ws.handle ~= target and natives.valid_entity(ws.handle) then
						local ok_wm, wm = natives.get_model(ws.handle)
						if ok_wm and wm == ws.model_u32 then
							natives.freeze(ws.handle, true)
							wcount += 1
							local dst = world_frozen_list[wcount]
							dst.h = ws.handle
							dst.model_u32 = ws.model_u32
						end
					end
				end
			end
			self.world_frozen_count = wcount
		end

		natives.set_time_scale(self.s_stop_used)
		self.active = true
		return true, nil
	end

	local function enter_world_only_internal(ped: any, cur_veh: any, capture_new_clock: boolean): (boolean, string?)
		if not has_wf_bridge() then
			self.wo_error = "world_freeze_bridge_required"
			if not wf_missing_warned then
				wf_missing_warned = true
				log_fn(LOG_TAG .. "world_only requires RewindVI_INI.asi with world_freeze_ver>=1 (no silent 5-object fallback)")
			end
			return false, "world_freeze_bridge_required"
		end

		local live_ped = if valid_ent(ped) then ped else natives.player_ped()
		local active_veh, in_trans, trans_veh = probe_player_vehicle_state(live_ped, cur_veh)
		local exempt_veh = update_exit_grace(0.0, live_ped, active_veh, in_trans, trans_veh)

		if capture_new_clock then
			capture_clock()
		end
		anchor.valid = false
		anchor.mover = nil
		anchor.is_veh = false
		anchor.model_u32 = 0
		anchor.exit_trans_ped = nil
		anchor.exit_trans_ped_model = 0
		anchor.vx, anchor.vy, anchor.vz = 0.0, 0.0, 0.0
		anchor.wx, anchor.wy, anchor.wz = 0.0, 0.0, 0.0
		self.model_refresh_tried = false

		self.mode = "world_only"
		self.max_drift_m = 0.0
		self.repin_count = 0
		self.fwd_proj_warned = false
		self.s_stop_used = 1.0
		self.wo_watchdog_tripped = false
		self.wo_error = ""
		clear_wo_stats()
		unfreeze_world_list()

		-- Keep global simulation at 1.0 so player walks & drives freely; C bridge freezes world pools at 60 Hz.
		natives.set_time_scale(1.0)
		local sent = send_wf(true, true, live_ped, exempt_veh)
		if not sent then
			self.wo_error = "world_freeze_send_failed"
			return false, "world_freeze_send_failed"
		end
		self.active = true
		return true, nil
	end

	function self:set_bridge_capability(supported: boolean, ver: number?)
		wf_bridge_ok = (supported == true)
		wf_bridge_ver = if is_finite(ver) then math.floor(ver :: number) else (if wf_bridge_ok then WF_REQUIRED_VER else 0)
		if wf_bridge_ok and wf_bridge_ver >= WF_REQUIRED_VER then
			wf_missing_warned = false
			if self.wo_error == "world_freeze_bridge_required" then
				self.wo_error = ""
			end
		end
	end

	function self:has_world_freeze_bridge(): boolean
		return has_wf_bridge()
	end

	function self:on_world_freeze_stats(stats: any?)
		if type(stats) ~= "table" then
			return
		end
		if is_finite(stats.veh) then self.wo_veh_count = math.max(0, math.floor(stats.veh)) end
		if is_finite(stats.ped) then self.wo_ped_count = math.max(0, math.floor(stats.ped)) end
		if is_finite(stats.obj) then self.wo_obj_count = math.max(0, math.floor(stats.obj)) end
		if is_finite(stats.pkp) then self.wo_pkp_count = math.max(0, math.floor(stats.pkp)) end
		if is_finite(stats.scan_us) then self.wo_scan_us = math.max(0, math.floor(stats.scan_us)) end
		if stats.ok == false and type(stats.err) == "string" and #stats.err > 0 then
			self.wo_error = stats.err
		elseif stats.ok == true then
			self.wo_error = ""
		end
		if stats.watchdog == true then
			self.wo_watchdog_tripped = true
			self.wo_error = "watchdog"
			wf_sent_active = false
			log_fn(LOG_TAG .. "C world_freeze watchdog expired -> world released safely")
		elseif stats.active == false and self.mode == "world_only" and wf_sent_active then
			wf_sent_active = false
		end
	end

	function self:get_mode(): string
		return self.mode
	end

	function self:set_world_only_allowed(allowed: boolean)
		world_only_allowed = (allowed == true)
		if not world_only_allowed and self.mode == "world_only" and not self.active then
			self.mode = "all"
		end
	end

	-- Switches between "all" and "world_only". Safe to call while idle OR while already FROZEN.
	-- If bridge lacks world_freeze_ver>=1 while FROZEN(all), refuses switch without unfreezing!
	function self:set_mode(new_mode: any, ped: any?, veh: any?, mover: any?, is_veh: any?): boolean
		local mode = normalize_mode(new_mode)
		if mode == "world_only" and not world_only_allowed then
			self.wo_error = "world_only_in_development"
			log_fn(LOG_TAG .. "world_only blocked (set [General] experimental = done in RewindVI.ini)")
			return false
		end
		if mode == "world_only" and self.active and self.mode == "all" and not has_wf_bridge() then
			self.wo_error = "world_freeze_bridge_required"
			log_fn(LOG_TAG .. "cannot switch to world_only: RewindVI_INI.asi lacks world_freeze_ver>=1")
			return false
		end
		cfg.time_stop_mode = mode
		if not self.active then
			self.mode = mode
			return true
		end
		if mode == self.mode then
			return true
		end

		local live_ped = if valid_ent(ped) then ped else natives.player_ped()
		local hint_veh = if valid_ent(veh) then veh elseif is_veh == true and valid_ent(mover) then mover else nil
		if mode == "world_only" then
			local old_mover = anchor.mover
			local old_model = anchor.model_u32
			local old_is_veh = anchor.is_veh
			local old_valid = anchor.valid
			local old_trans_ped = anchor.exit_trans_ped
			local old_trans_ped_model = anchor.exit_trans_ped_model
			local ovx, ovy, ovz = anchor.vx, anchor.vy, anchor.vz
			local owx, owy, owz = anchor.wx, anchor.wy, anchor.wz

			local ok, _why = enter_world_only_internal(live_ped, hint_veh, false)
			if not ok then
				-- Stay safely in "all" mode without dropping player freeze.
				cfg.time_stop_mode = "all"
				return false
			end
			unfreeze_world_list()
			unfreeze_handle_guarded(old_mover, old_model)
			unfreeze_handle_guarded(old_trans_ped, old_trans_ped_model)
			if old_valid and old_mover ~= nil and valid_ent(old_mover) then
				pcall(function()
					if model_matches_closed(old_mover, old_model) then
						natives.set_mover_velocity(old_mover, old_is_veh, ovx, ovy, ovz, owx, owy, owz)
					end
				end)
			end
			return true
		else
			-- Transition FROZEN(world_only) -> FROZEN(all): release C 4-pool engine cleanly first.
			send_wf(false, true, live_ped, nil)
			clear_wo_stats()
			local target = if valid_ent(mover) then mover elseif hint_veh ~= nil then hint_veh else live_ped
			local target_is_veh = if valid_ent(mover) then (is_veh == true) else (hint_veh ~= nil and target == hint_veh)
			if not valid_ent(target) then
				self.mode = "all"
				self.active = false
				pcall(natives.pause_clock, false, false)
				pcall(natives.set_time_scale, 1.0)
				return false
			end
			local ok = enter_all_internal(live_ped, target, target_is_veh, false)
			return ok
		end
	end

	function self:is_active(): boolean
		return self.active
	end

	function self:get_anchor(): any
		return anchor
	end

	function self:get_telemetry(): any
		telemetry.active = self.active
		telemetry.mode = self.mode
		telemetry.max_drift_m = self.max_drift_m
		telemetry.elapsed_s = self.elapsed_s
		telemetry.repin_count = self.repin_count
		telemetry.s_stop_used = self.s_stop_used
		telemetry.world_frozen_count = self.world_frozen_count
		telemetry.wo_veh_count = self.wo_veh_count
		telemetry.wo_ped_count = self.wo_ped_count
		telemetry.wo_obj_count = self.wo_obj_count
		telemetry.wo_pkp_count = self.wo_pkp_count
		telemetry.wo_scan_us = self.wo_scan_us
		telemetry.wo_bridge_ready = has_wf_bridge()
		telemetry.wo_watchdog = self.wo_watchdog_tripped
		telemetry.wo_error = self.wo_error
		telemetry.speed_ms = math.sqrt(anchor.vx * anchor.vx + anchor.vy * anchor.vy + anchor.vz * anchor.vz)
		return telemetry
	end

	-- Re-asserts world freeze after rewind exits while FROZEN.
	function self:refreeze_world(): number
		if not self.active then
			return 0
		end
		if self.mode == "world_only" then
			local live_ped = natives.player_ped()
			local active_veh, in_trans, trans_veh = probe_player_vehicle_state(live_ped, last_player_veh)
			local exempt_veh = update_exit_grace(0.0, live_ped, active_veh, in_trans, trans_veh)
			if send_wf(true, true, live_ped, exempt_veh) then
				return self.wo_veh_count + self.wo_ped_count + self.wo_obj_count + self.wo_pkp_count
			end
			return 0
		end
		if self.s_stop_used <= 0.0 then
			return 0
		end
		local refrozen = 0
		local n = self.world_frozen_count
		for i = 1, n do
			local slot = world_frozen_list[i]
			local h = slot.h
			if h ~= nil then
				pcall(function()
					if natives.valid_entity(h) and model_matches_closed(h, slot.model_u32) then
						natives.freeze(h, true)
						refrozen += 1
					end
				end)
			end
		end
		return refrozen
	end

	function self:enter(ped: any, mover: any, is_veh: boolean): (boolean, string?)
		local mode = normalize_mode(cfg.time_stop_mode)
		self.elapsed_s = 0.0
		if mode == "world_only" then
			local cur_ped = if valid_ent(ped) then ped else nil
			local cur_veh = if is_veh == true and valid_ent(mover) then mover else nil
			if cur_ped == nil and cur_veh == nil then
				if valid_ent(mover) then
					cur_ped = mover
				else
					return false, "invalid_mover"
				end
			end
			return enter_world_only_internal(cur_ped, cur_veh, true)
		end

		return enter_all_internal(ped, mover, is_veh == true, true)
	end

	function self:tick(dt: number, ped: any?, veh: any?, mover: any?, is_veh: any?): (boolean, string?)
		if not self.active then
			return true, nil
		end
		local safe_dt = if is_finite(dt) and dt > 0.0 then dt else 0.0
		self.elapsed_s += safe_dt

		if self.mode == "world_only" then
			if self.wo_watchdog_tripped then
				return false, "world_freeze_watchdog"
			end
			-- Keep global time scale at 1.0; C bridge handles 60 Hz 4-pool freeze, clock pin & global natives.
			natives.set_time_scale(1.0)

			local live_ped = if valid_ent(ped) then ped else natives.player_ped()
			local hint_veh = if valid_ent(veh) then veh elseif is_veh == true and valid_ent(mover) then mover else nil
			local active_veh, in_trans, trans_veh = probe_player_vehicle_state(live_ped, hint_veh)
			local exempt_veh = update_exit_grace(safe_dt, live_ped, active_veh, in_trans, trans_veh)

			wf_hb_accum_s += safe_dt
			if (not wf_sent_active) or wf_hb_accum_s >= WF_HEARTBEAT_S then
				send_wf(true, true, live_ped, exempt_veh)
			end
			return true, nil
		end

		-- Engine resets SET_TIME_SCALE internally every frame; re-assert every tick.
		natives.set_time_scale(self.s_stop_used)

		local mover_h = anchor.mover
		if not anchor.valid or mover_h == nil or not natives.valid_entity(mover_h) then
			return false, "anchor_lost"
		end
		if anchor.model_u32 == 0 and not self.model_refresh_tried then
			self.model_refresh_tried = true
			local ok_m, cur_model = natives.get_model(mover_h)
			if ok_m and is_finite(cur_model) and cur_model ~= 0 then
				anchor.model_u32 = cur_model
			end
		end
		if anchor.model_u32 ~= 0 then
			local ok_m, cur_model = natives.get_model(mover_h)
			if ok_m and cur_model ~= anchor.model_u32 then
				return false, "anchor_model_mismatch"
			end
		end

		local ok_p, cx, cy, cz = natives.get_coords(mover_h, true)
		if ok_p then
			local dx, dy, dz = cx - anchor.px, cy - anchor.py, cz - anchor.pz
			local drift = math.sqrt(dx * dx + dy * dy + dz * dz)
			if drift > self.max_drift_m then
				self.max_drift_m = drift
			end
			if drift > REPIN_DRIFT_M then
				natives.set_coords_no_offset(mover_h, anchor.px, anchor.py, anchor.pz, false, false, false, -1.0)
				apply_orientation(mover_h, anchor.is_veh, anchor.qx, anchor.qy, anchor.qz, anchor.qw, anchor.heading)
				natives.freeze(mover_h, true)
				self.repin_count += 1
			end
		end

		return true, nil
	end

	-- Replaces anchor when releasing REWIND while resume_frozen == true so
	-- subsequent unfreeze restores rewound momentum, not pre-rewind values.
	function self:update_anchor(state: any)
		if type(state) ~= "table" then
			return
		end
		if self.active and self.mode == "world_only" then
			-- Never freeze player or replace player mover in world_only mode!
			return
		end
		if state.mover ~= nil and natives.valid_entity(state.mover) then
			if anchor.mover ~= nil and anchor.mover ~= state.mover then
				unfreeze_handle_guarded(anchor.mover, anchor.model_u32)
			end
			anchor.mover = state.mover
			self.model_refresh_tried = false
		end
		if state.is_veh ~= nil then
			anchor.is_veh = state.is_veh == true
		end
		if is_finite(state.model_u32) then
			anchor.model_u32 = state.model_u32
			if state.model_u32 ~= 0 then
				self.model_refresh_tried = false
			end
		end
		if is_finite(state.px) and is_finite(state.py) and is_finite(state.pz) then
			anchor.px, anchor.py, anchor.pz = state.px, state.py, state.pz
		end
		if is_finite(state.qx) and is_finite(state.qy) and is_finite(state.qz) and is_finite(state.qw) then
			anchor.qx, anchor.qy, anchor.qz, anchor.qw = math3d.quat_normalize(state.qx, state.qy, state.qz, state.qw)
		end
		if is_finite(state.heading) then
			anchor.heading = state.heading
		else
			anchor.heading = math3d.heading_from_quat(anchor.qx, anchor.qy, anchor.qz, anchor.qw, cal.heading_is_deg == true)
		end
		anchor.vx = finite_or(state.vx, 0.0)
		anchor.vy = finite_or(state.vy, 0.0)
		anchor.vz = finite_or(state.vz, 0.0)
		anchor.wx = finite_or(state.wx, 0.0)
		anchor.wy = finite_or(state.wy, 0.0)
		anchor.wz = finite_or(state.wz, 0.0)
		local has_all_clock = is_finite(state.clock_h)
			and is_finite(state.clock_m)
			and is_finite(state.clock_s)
			and is_finite(state.clock_day)
			and is_finite(state.clock_mon)
			and is_finite(state.clock_yr)
		if state.clock_valid == false then
			anchor.clock_valid = false
		elseif has_all_clock and (state.clock_valid == true or state.clock_valid == nil) then
			anchor.clock_h = math.floor(state.clock_h)
			anchor.clock_m = math.floor(state.clock_m)
			anchor.clock_s = math.floor(state.clock_s)
			anchor.clock_day = math.floor(state.clock_day)
			anchor.clock_mon = math.floor(state.clock_mon)
			anchor.clock_yr = math.floor(state.clock_yr)
			anchor.clock_valid = true
		elseif state.clock_valid == true then
			anchor.clock_valid = false
		end
		anchor.valid = true

		if self.active and self.mode == "all" and anchor.mover ~= nil and natives.valid_entity(anchor.mover) then
			natives.set_coords_no_offset(anchor.mover, anchor.px, anchor.py, anchor.pz, false, false, false, -1.0)
			apply_orientation(anchor.mover, anchor.is_veh, anchor.qx, anchor.qy, anchor.qz, anchor.qw, anchor.heading)
			natives.freeze(anchor.mover, true)
			natives.pause_clock(true, false)
			self.max_drift_m = 0.0
			self.repin_count = 0
		end
	end

	function self:exit(restore_physics: boolean): boolean
		local was_world_only = (self.mode == "world_only")
		local mover = anchor.mover
		local model_u32 = anchor.model_u32
		local trans_ped = anchor.exit_trans_ped
		local trans_ped_model = anchor.exit_trans_ped_model
		local is_veh = anchor.is_veh
		local had_anchor = anchor.valid
		local had_clock = anchor.clock_valid

		if was_world_only or wf_sent_active then
			send_wf(false, restore_physics, last_player_ped, nil)
		end
		clear_wo_stats()
		unfreeze_world_list()
		if not was_world_only then
			unfreeze_handle_guarded(mover, model_u32)
			unfreeze_handle_guarded(trans_ped, trans_ped_model)
		end
		natives.pause_clock(false, false)
		natives.set_time_scale(1.0)

		if (not was_world_only) and restore_physics and had_clock then
			restore_clock()
		end

		if (not was_world_only) and restore_physics and had_anchor and mover ~= nil and natives.valid_entity(mover) then
			if model_matches_closed(mover, model_u32) then
				if cal.vel_set_mode == "forward_proj" and is_veh and not self.fwd_proj_warned then
					local ok_f, fx, fy, fz = natives.get_forward_vector(mover)
					if ok_f then
						local v_fwd = math3d.vec3_dot(anchor.vx, anchor.vy, anchor.vz, fx, fy, fz)
						local v_sq = anchor.vx * anchor.vx + anchor.vy * anchor.vy + anchor.vz * anchor.vz
						local loss_sq = v_sq - v_fwd * v_fwd
						local loss = loss_sq > 0.0 and math.sqrt(loss_sq) or 0.0
						if loss > 0.25 then
							self.fwd_proj_warned = true
							log_fn(string.format(LOG_TAG .. "forward_proj fallback active; lateral/vertical loss = %.2f m/s (fwd=%.2f m/s)", loss, v_fwd))
						end
					end
				end

				natives.set_mover_velocity(mover, is_veh, anchor.vx, anchor.vy, anchor.vz, anchor.wx, anchor.wy, anchor.wz)
			end
		end

		self.active = false
		self.mode = normalize_mode(cfg.time_stop_mode)
		self.wo_watchdog_tripped = false
		anchor.valid = false
		anchor.clock_valid = false
		anchor.mover = nil
		anchor.model_u32 = 0
		anchor.exit_trans_ped = nil
		anchor.exit_trans_ped_model = 0
		cached_ped_h, cached_ped_hex = nil, ""
		cached_veh_h, cached_veh_hex = nil, ""
		last_player_ped, last_player_veh = nil, nil
		grace_veh, grace_remaining_s = nil, 0.0
		return true
	end

	function self:force_cleanup(panic_recover: boolean?)
		if self.mode == "world_only" or wf_sent_active then
			pcall(send_wf, false, false, nil, nil)
		end
		pcall(unfreeze_world_list)
		if self.mode ~= "world_only" then
			unfreeze_handle_guarded(anchor.mover, anchor.model_u32)
			unfreeze_handle_guarded(anchor.exit_trans_ped, anchor.exit_trans_ped_model)
		end
		pcall(natives.pause_clock, false, false)
		pcall(natives.set_time_scale, 1.0)
		if panic_recover == true then
			local ped = natives.player_ped() or anchor.exit_trans_ped or last_player_ped
			pcall(panic_eject_if_stuck, ped)
		end
		self.active = false
		self.mode = normalize_mode(cfg.time_stop_mode)
		self.world_frozen_count = 0
		self.wo_watchdog_tripped = false
		self.model_refresh_tried = false
		clear_wo_stats()
		anchor.valid = false
		anchor.clock_valid = false
		anchor.mover = nil
		anchor.model_u32 = 0
		anchor.exit_trans_ped = nil
		anchor.exit_trans_ped_model = 0
		cached_ped_h, cached_ped_hex = nil, ""
		cached_veh_h, cached_veh_hex = nil, ""
		last_player_ped, last_player_veh = nil, nil
		grace_veh, grace_remaining_s = nil, 0.0
	end

	return self
end

return M
