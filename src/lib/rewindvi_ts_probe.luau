--!nonstrict
-- rewindvi_ts_probe.luau
-- Opt-in non-pause 2-phase diagnostic probe for Zero-Pause Split-Clock.
-- NEVER auto-runs on boot. Zero SET_GAME_PAUSED, zero scripted cameras.
-- Uses monotonic wall-clock (vise.perf.now_ms / os.clock):
--   Phase 1 (0.5 s): baseline (gt, fc, eff_ts, cam_dt, sys_dt, clock_s, pos, cam_rot, e0, e1, sys_pause)
--   Phase 2 (2.0 s): engage splitclock (active=true, mask=0x0F, freeze_fc=false, probe=true),
--                    log every 0.25 s, unconditionally emit active=false, probe=false on end/abort.
-- Logs concise [RewindVI][TS-PROBE] lines (<= 220 chars). UTF-8 without BOM.

local function try_require(name: string): any
	local ok, mod = pcall(require, name)
	if ok and type(mod) == "table" then
		return mod
	end
	local ok2, mod2 = pcall(require, "./" .. name)
	if ok2 and type(mod2) == "table" then
		return mod2
	end
	return nil
end

local default_anchor_mod = try_require("rewindvi_ts_anchor")

local M = {}

local LOG_TAG = "[RewindVI][TS-PROBE] "
local MAX_LOG_LEN = 220

local PHASE_IDLE = 0
local PHASE_BASELINE = 1
local PHASE_SPLITCLOCK = 2

local DUR_BASELINE_S = 0.5
local DUR_SPLITCLOCK_S = 2.0
local SAMPLE_INTERVAL_S = 0.25
local HEARTBEAT_INTERVAL_S = 0.25
local PROBE_MASK = 0x0F
local PROBE_FREEZE_FC = false
M.PROBE_FREEZE_FC = PROBE_FREEZE_FC

local FALLBACK_H = {
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	GET_GAMEPLAY_CAM_ROT = "0xA7D6A859FDAD2D4A", -- "i32->v3"
	IS_SCREEN_FADED_OUT = "0x20D007B80AB8D37F", -- "->b"
}

local function safe_v3(natives: any, hash: string, sig: string, ...: any): (boolean, number, number, number)
	if natives ~= nil and type(natives.safe_call) == "function" then
		local ok, r1, r2, r3 = natives.safe_call(hash, sig, ...)
		if ok and type(r1) == "number" and type(r2) == "number" and type(r3) == "number" then
			return true, r1, r2, r3
		end
		return false, 0.0, 0.0, 0.0
	end
	local v: any = vise
	if v ~= nil and v.native ~= nil and type(v.native.call) == "function" then
		local ok, r1, r2, r3 = pcall(v.native.call, hash, sig, ...)
		if ok and type(r1) == "number" and type(r2) == "number" and type(r3) == "number" then
			return true, r1, r2, r3
		end
	end
	return false, 0.0, 0.0, 0.0
end

local function make_sample()
	return {
		gt = 0, has_gt = false,
		fc = 0, has_fc = false,
		clk_s = 0, has_clk = false,
		px = 0.0, py = 0.0, pz = 0.0, has_pos = false,
		grx = 0.0, gry = 0.0, grz = 0.0, has_cam = false,
		faded = false, has_faded = false,
	}
end

local function copy_sample(dst: any, src: any)
	dst.gt, dst.has_gt = src.gt, src.has_gt
	dst.fc, dst.has_fc = src.fc, src.has_fc
	dst.clk_s, dst.has_clk = src.clk_s, src.has_clk
	dst.px, dst.py, dst.pz, dst.has_pos = src.px, src.py, src.pz, src.has_pos
	dst.grx, dst.gry, dst.grz, dst.has_cam = src.grx, src.gry, src.grz, src.has_cam
	dst.faded, dst.has_faded = src.faded, src.has_faded
end

local function faded_flag(s: any): number
	if not s.has_faded then
		return -1
	end
	return if s.faded then 1 else 0
end

local function pos_drift(a: any, b: any): number
	if not (a.has_pos and b.has_pos) then
		return -1.0
	end
	local dx, dy, dz = b.px - a.px, b.py - a.py, b.pz - a.pz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function axis_delta_wrapped(a: number, b: number): number
	local d = math.abs(b - a)
	if d > 180.0 then
		d = math.abs(360.0 - d)
	end
	return d
end

local function cam_rot_delta(a: any, b: any): number
	if not (a.has_cam and b.has_cam) then
		return -1.0
	end
	local dx = axis_delta_wrapped(a.grx, b.grx)
	local dy = axis_delta_wrapped(a.gry, b.gry)
	local dz = axis_delta_wrapped(a.grz, b.grz)
	local m = if dx > dy then dx else dy
	return if dz > m then dz else m
end

local function clk_delta(a: any, b: any): number
	if not (a.has_clk and b.has_clk) then
		return 0
	end
	local d = b.clk_s - a.clk_s
	if d < -43200 then
		d += 86400
	elseif d > 43200 then
		d -= 86400
	end
	return d
end

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	if anchor_mod == nil then
		error("rewindvi_ts_probe: missing anchor_mod (rewindvi_ts_anchor)")
	end
	local is_finite = anchor_mod.is_finite
	local u32_diff = anchor_mod.u32_diff
	local wall_now_s = anchor_mod.wall_now_s
	local default_log = anchor_mod.default_log
	local resolve_hash = anchor_mod.resolve_hash
	local safe_native = anchor_mod.safe_native

	local natives = deps.natives
	local cfg = deps.cfg or {}
	local log_fn = deps.log or default_log
	local emit_cmd_cb = deps.emit_cmd
	local on_splitclock_cmd = deps.on_splitclock_cmd

	local h_game_timer = resolve_hash(natives, "GET_GAME_TIMER", FALLBACK_H.GET_GAME_TIMER)
	local h_frame_count = resolve_hash(natives, "GET_FRAME_COUNT", FALLBACK_H.GET_FRAME_COUNT)
	local h_gp_cam_rot = resolve_hash(natives, "GET_GAMEPLAY_CAM_ROT", FALLBACK_H.GET_GAMEPLAY_CAM_ROT)
	local h_screen_faded_out = resolve_hash(natives, "IS_SCREEN_FADED_OUT", FALLBACK_H.IS_SCREEN_FADED_OUT)

	-- Standalone fallback pre-allocated payload & seq (used when deps.emit_cmd is omitted).
	local local_seq = 0
	local local_cmd_payload = {
		active = false,
		seq = 0,
		mask = PROBE_MASK,
		freeze_fc = PROBE_FREEZE_FC,
		probe = false,
		query = false,
	}

	local self = {}
	local phase = PHASE_IDLE
	local phase_start_s = 0.0
	local next_sample_s = 0.0
	local last_hb_emit_s = -10.0
	local p2_ticks = 0
	local probe_cmd_sent = false
	local wd_aborted = false

	-- Latest bridge stats (pre-allocated scalars).
	local sc_ready = false
	local sc_installed = false
	local sc_eff_ts = 1.0
	local sc_cam_dt = 0.0
	local sc_sys_dt = 0.0
	local sc_e0 = false
	local sc_e1 = false
	local sc_sys_pause = 0
	local sc_frozen_calls = 0
	local sc_gt = 0
	local sc_fc = 0

	-- Pre-allocated sample structs (zero per-tick table allocs).
	local s_start = make_sample()
	local s_prev = make_sample()
	local s_cur = make_sample()

	local function emit_log(msg: string)
		local line = LOG_TAG .. msg
		if #line > MAX_LOG_LEN then
			line = string.sub(line, 1, MAX_LOG_LEN)
		end
		pcall(log_fn, line)
	end

	local function send_cmd(active: boolean, probe_flag: boolean)
		last_hb_emit_s = wall_now_s()
		if type(emit_cmd_cb) == "function" then
			pcall(emit_cmd_cb, active, PROBE_MASK, PROBE_FREEZE_FC, probe_flag, false)
			return
		end
		local_seq = (local_seq % 0x7FFFFFFF) + 1
		local_cmd_payload.active = active
		local_cmd_payload.seq = local_seq
		local_cmd_payload.mask = PROBE_MASK
		local_cmd_payload.freeze_fc = PROBE_FREEZE_FC
		local_cmd_payload.probe = probe_flag
		local_cmd_payload.query = false
		if type(on_splitclock_cmd) == "function" then
			pcall(on_splitclock_cmd, local_cmd_payload)
		end
	end

	local function read_sample(out: any)
		local ok_gt, gt = safe_native(natives, h_game_timer, "->i32")
		if ok_gt and is_finite(gt) then
			out.has_gt = true
			out.gt = gt
		else
			out.has_gt = false
			out.gt = sc_gt
		end

		local ok_fc, fc = safe_native(natives, h_frame_count, "->i32")
		if ok_fc and is_finite(fc) then
			out.has_fc = true
			out.fc = fc
		else
			out.has_fc = false
			out.fc = sc_fc
		end

		local ok_gr, grx, gry, grz = safe_v3(natives, h_gp_cam_rot, "i32->v3", 2)
		out.has_cam = ok_gr and is_finite(grx) and is_finite(gry) and is_finite(grz)
		out.grx = if out.has_cam then grx else 0.0
		out.gry = if out.has_cam then gry else 0.0
		out.grz = if out.has_cam then grz else 0.0

		local ok_c, ch, cm, cs = natives.get_clock_hms()
		if ok_c and is_finite(ch) and is_finite(cm) and is_finite(cs) then
			out.has_clk = true
			out.clk_s = math.floor(ch) * 3600 + math.floor(cm) * 60 + math.floor(cs)
		else
			out.has_clk = false
			out.clk_s = 0
		end

		local ped = natives.player_ped()
		if ped ~= nil and natives.valid_entity(ped) then
			local ok_p, x, y, z = natives.get_coords(ped, true)
			if ok_p and is_finite(x) and is_finite(y) and is_finite(z) then
				out.has_pos = true
				out.px, out.py, out.pz = x, y, z
			else
				out.has_pos = false
			end
		else
			out.has_pos = false
		end

		if natives ~= nil and type(natives.is_screen_faded_out) == "function" then
			local ok_f, faded = natives.is_screen_faded_out()
			out.has_faded = ok_f
			out.faded = ok_f and (faded == true)
		else
			local ok_f, faded = safe_native(natives, h_screen_faded_out, "->b")
			out.has_faded = ok_f and type(faded) == "boolean"
			out.faded = out.has_faded and (faded == true)
		end
	end

	local function release_probe_state(): boolean
		local was_sent = probe_cmd_sent
		if probe_cmd_sent then
			send_cmd(false, false)
			probe_cmd_sent = false
		end
		phase = PHASE_IDLE
		p2_ticks = 0
		wd_aborted = false
		return was_sent
	end

	function self:on_stats(stats: any)
		if type(stats) ~= "table" then
			return
		end
		if type(stats.ready) == "boolean" then sc_ready = stats.ready end
		if type(stats.installed) == "boolean" then sc_installed = stats.installed end
		if type(stats.eff_ts) == "number" and is_finite(stats.eff_ts) then sc_eff_ts = stats.eff_ts end
		if type(stats.cam_dt) == "number" and is_finite(stats.cam_dt) then sc_cam_dt = stats.cam_dt end
		if type(stats.sys_dt) == "number" and is_finite(stats.sys_dt) then sc_sys_dt = stats.sys_dt end
		if type(stats.e0) == "boolean" then sc_e0 = stats.e0 end
		if type(stats.e1) == "boolean" then sc_e1 = stats.e1 end
		if type(stats.sys_pause) == "number" and is_finite(stats.sys_pause) then sc_sys_pause = math.floor(stats.sys_pause) end
		if type(stats.frozen_calls) == "number" and is_finite(stats.frozen_calls) then sc_frozen_calls = math.floor(stats.frozen_calls) end
		if type(stats.gt) == "number" and is_finite(stats.gt) then sc_gt = stats.gt end
		if type(stats.fc) == "number" and is_finite(stats.fc) then sc_fc = stats.fc end
		if stats.watchdog == true and phase == PHASE_SPLITCLOCK then
			wd_aborted = true
		end
	end

	function self:is_running(): boolean
		return phase ~= PHASE_IDLE
	end

	function self:start(): (boolean, string?)
		if phase ~= PHASE_IDLE then
			return false, "probe_already_running"
		end
		local now = wall_now_s()
		phase = PHASE_BASELINE
		phase_start_s = now
		next_sample_s = now + SAMPLE_INTERVAL_S
		p2_ticks = 0
		probe_cmd_sent = false
		wd_aborted = false

		read_sample(s_start)
		copy_sample(s_prev, s_start)
		emit_log(string.format(
			"START p1=base gt=%d fc=%d eff=%.3f cam=%.4f sys=%.4f clk=%d e=%d/%d sp=%d r=%d i=%d",
			s_start.gt, s_start.fc, sc_eff_ts, sc_cam_dt, sc_sys_dt, s_start.clk_s,
			if sc_e0 then 1 else 0, if sc_e1 then 1 else 0, sc_sys_pause,
			if sc_ready then 1 else 0, if sc_installed then 1 else 0
		))
		return true, nil
	end

	function self:tick(_dt: number?): boolean
		if phase == PHASE_IDLE then
			return false
		end

		local now = wall_now_s()
		local elapsed = if now >= phase_start_s then now - phase_start_s else 0.0

		if phase == PHASE_BASELINE then
			if elapsed >= DUR_BASELINE_S then
				read_sample(s_cur)
				local dgt = if s_start.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_start.gt) else -1
				local dfc = if s_start.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_start.fc) else -1
				emit_log(string.format(
					"P1 end t=%.2f dgt=%d dfc=%d dclk=%d pdrift=%.3f dcam=%.2f eff=%.3f cam=%.4f sys=%.4f e=%d/%d sp=%d",
					elapsed, dgt, dfc, clk_delta(s_start, s_cur), pos_drift(s_start, s_cur), cam_rot_delta(s_start, s_cur),
					sc_eff_ts, sc_cam_dt, sc_sys_dt, if sc_e0 then 1 else 0, if sc_e1 then 1 else 0, sc_sys_pause
				))

				phase = PHASE_SPLITCLOCK
				phase_start_s = now
				next_sample_s = now + SAMPLE_INTERVAL_S
				p2_ticks = 0
				copy_sample(s_start, s_cur)
				copy_sample(s_prev, s_cur)
				probe_cmd_sent = true
				send_cmd(true, true)
				emit_log(string.format(
					"P2 sc START mask=0x%02X fc=%d gt=%d fc0=%d",
					PROBE_MASK,
					if PROBE_FREEZE_FC then 1 else 0,
					s_start.gt,
					s_start.fc
				))
			end
			return true
		end

		if phase == PHASE_SPLITCLOCK then
			if wd_aborted then
				release_probe_state()
				emit_log("ABORTED: watchdog_tripped")
				return false
			end
			p2_ticks += 1
			if now < last_hb_emit_s or (now - last_hb_emit_s) >= HEARTBEAT_INTERVAL_S then
				send_cmd(true, true)
			end

			if now >= next_sample_s or elapsed >= DUR_SPLITCLOCK_S then
				read_sample(s_cur)
				local dgt = if s_prev.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_prev.gt) else -1
				local dfc = if s_prev.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_prev.fc) else -1
				emit_log(string.format(
					"P2 t=%.2f dgt=%d dfc=%d eff=%.3f cam=%.4f sys=%.4f dclk=%d pdrift=%.3f dcam=%.2f e=%d/%d sp=%d fc#=%d faded=%d",
					elapsed, dgt, dfc, sc_eff_ts, sc_cam_dt, sc_sys_dt,
					clk_delta(s_prev, s_cur), pos_drift(s_start, s_cur), cam_rot_delta(s_start, s_cur),
					if sc_e0 then 1 else 0, if sc_e1 then 1 else 0, sc_sys_pause, sc_frozen_calls, faded_flag(s_cur)
				))
				copy_sample(s_prev, s_cur)
				next_sample_s = now + SAMPLE_INTERVAL_S
			end

			if elapsed >= DUR_SPLITCLOCK_S then
				read_sample(s_cur)
				local dgt_tot = if s_start.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_start.gt) else -1
				local dfc_tot = if s_start.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_start.fc) else -1
				local tot_ticks = p2_ticks
				release_probe_state()
				emit_log(string.format(
					"DONE t=%.2f tk=%d dgt=%d dfc=%d dclk=%d pdrift=%.3f dcam=%.2f e=%d/%d sp=%d fc#=%d",
					elapsed, tot_ticks, dgt_tot, dfc_tot, clk_delta(s_start, s_cur),
					pos_drift(s_start, s_cur), cam_rot_delta(s_start, s_cur),
					if sc_e0 then 1 else 0, if sc_e1 then 1 else 0, sc_sys_pause, sc_frozen_calls
				))
				return false
			end
			return true
		end

		return false
	end

	function self:abort()
		if phase ~= PHASE_IDLE or probe_cmd_sent then
			local sent_off = release_probe_state()
			if not sent_off then
				send_cmd(false, false)
			end
			emit_log("ABORTED cleanly (sc off)")
		end
	end

	function self:force_cleanup()
		release_probe_state()
		send_cmd(false, false)
	end

	return self
end

return M
