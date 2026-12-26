--!nonstrict
-- rewindvi_ts_probe.luau
-- Opt-in timed in-game diagnostic probe for Time Stop pause, timescale floor,
-- and scripted camera responsiveness under pause.
-- NEVER auto-runs on boot. Uses monotonic wall-clock (vise.perf.now_ms / os.clock).
--   Phase 1 (0.5 s): baseline telemetry
--   Phase 2 (1.0 s): SET_TIME_SCALE(0.0) floor + gameplay cam rot delta -> restores 1.0
--   Phase 3 (2.5 s): SET_THIS_SCRIPT_CAN_BE_PAUSED(false) + SET_GAME_PAUSED(true)
--                    + scripted camera sweep logging tid, ren, rendered deltas, pad/mouse look;
--                    unconditionally destroys cam and unpauses at 2.5 s or abort.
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
local PHASE_TS_FLOOR = 2
local PHASE_GAME_PAUSE = 3

local DUR_BASELINE_S = 0.5
local DUR_TS_FLOOR_S = 1.0
local DUR_GAME_PAUSE_S = 2.5
local SAMPLE_INTERVAL_S = 0.25
local PAUSE_GAP_S = 0.250

local DEFAULT_SCRIPTED_CAMERA_HASH = 0x019286A9
local INPUT_LOOK_LR = 0xA987235F
local INPUT_LOOK_UD = 0xD2047988
local DEG_TO_RAD = math.pi / 180.0

local FALLBACK_H = {
	SET_THIS_SCRIPT_CAN_BE_PAUSED = "0x860915E7CDEAC891", -- "b->"
	SET_GAME_PAUSED = "0xD74E21B50513F772", -- "b->"
	SET_TIME_SCALE = "0xAF7AB7A9697D509F", -- "f32->"
	GET_GAME_TIMER = "0x582C0998B0981713", -- "->i32"
	GET_FRAME_COUNT = "0x030EFF3E882056A7", -- "->i32"
	GET_FRAME_TIME = "0xEB31C3C7A18DFDD6", -- "->f32"
	GET_SYSTEM_TIME_STEP = "0x51C501E3C0CE8D01", -- "->f32"
	GET_SYSTEM_TIME = "0xE81CA5834180DDAB", -- "->i32"
	GET_SCRIPT_TIME_SCALE = "0xAC6FA54338A21472", -- "->f32"
	GET_MAIN_TIME_WARP = "0xA2BA141A894AAF2E", -- "->f32"
	GET_ID_OF_THIS_THREAD = "0x9410969FAAADA3CB", -- "->i32"
	GET_GAMEPLAY_CAM_COORD = "0xF467A691A6ACDFDF", -- "->v3"
	GET_GAMEPLAY_CAM_ROT = "0xA7D6A859FDAD2D4A", -- "i32->v3"
	GET_GAMEPLAY_CAM_FOV = "0x311391AF095691A5", -- "->f32"
	CREATE_CAMERA = "0x15B993B9A8320786", -- "u32,b->i32"
	DESTROY_CAM = "0x2802AEBAB1981F49", -- "i32,b->"
	SET_CAM_ACTIVE = "0x9EC7FF3778D6A435", -- "i32,b->"
	IS_CAM_RENDERING = "0x3AC92C60BBEA0759", -- "i32->b"
	RENDER_SCRIPT_CAMS = "0x1B6BD1B0CCD7EE98", -- "b,b,i32,b,b,i32->"
	SET_CAM_COORD = "0x611B6219061182BE", -- "i32,v3,b->"
	SET_CAM_ROT = "0xF52878E69C20597E", -- "i32,v3,i32,b->"
	SET_CAM_FOV = "0x77262BD6D89991A6", -- "i32,f32->"
	SET_CAM_MOTION_BLUR_STRENGTH = "0x9BE7E061BA0276EC", -- "i32,f32->"
	GET_FINAL_RENDERED_CAM_COORD = "0x13D4BE90ACAD1FDA", -- "->v3"
	GET_FINAL_RENDERED_CAM_ROT = "0x7A22D9359FD97A42", -- "i32->v3"
	GET_CONTROL_UNBOUND_NORMAL = "0x13ADF63AA47B2F63", -- "i32,u32->f32"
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
		ft = 0.0,
		sts = 0.0,
		st = 0, has_st = false,
		sts_scale = 1.0,
		warp = 1.0,
		clk_s = 0, has_clk = false,
		px = 0.0, py = 0.0, pz = 0.0, has_pos = false,
		tid = -1,
		grx = 0.0, gry = 0.0, grz = 0.0, has_gp_rot = false,
		fcx = 0.0, fcy = 0.0, fcz = 0.0, has_fin_pos = false,
		frx = 0.0, fry = 0.0, frz = 0.0, has_fin_rot = false,
	}
end

local function copy_sample(dst: any, src: any)
	dst.gt, dst.has_gt = src.gt, src.has_gt
	dst.fc, dst.has_fc = src.fc, src.has_fc
	dst.ft = src.ft
	dst.sts = src.sts
	dst.st, dst.has_st = src.st, src.has_st
	dst.sts_scale = src.sts_scale
	dst.warp = src.warp
	dst.clk_s, dst.has_clk = src.clk_s, src.has_clk
	dst.px, dst.py, dst.pz, dst.has_pos = src.px, src.py, src.pz, src.has_pos
	dst.tid = src.tid
	dst.grx, dst.gry, dst.grz, dst.has_gp_rot = src.grx, src.gry, src.grz, src.has_gp_rot
	dst.fcx, dst.fcy, dst.fcz, dst.has_fin_pos = src.fcx, src.fcy, src.fcz, src.has_fin_pos
	dst.frx, dst.fry, dst.frz, dst.has_fin_rot = src.frx, src.fry, src.frz, src.has_fin_rot
end

local function pos_drift(a: any, b: any): number
	if not (a.has_pos and b.has_pos) then
		return -1.0
	end
	local dx, dy, dz = b.px - a.px, b.py - a.py, b.pz - a.pz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function fin_pos_delta(a: any, b: any): number
	if not (a.has_fin_pos and b.has_fin_pos) then
		return -1.0
	end
	local dx, dy, dz = b.fcx - a.fcx, b.fcy - a.fcy, b.fcz - a.fcz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function max_rot_delta(ax: number, ay: number, az: number, bx: number, by: number, bz: number, ok: boolean): number
	if not ok then
		return -1.0
	end
	local dx = math.abs(bx - ax)
	local dy = math.abs(by - ay)
	local dz = math.abs(bz - az)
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
	local log_fn = deps.log or default_log

	local h_script_pausable = resolve_hash(natives, "SET_THIS_SCRIPT_CAN_BE_PAUSED", FALLBACK_H.SET_THIS_SCRIPT_CAN_BE_PAUSED)
	local h_game_paused = resolve_hash(natives, "SET_GAME_PAUSED", FALLBACK_H.SET_GAME_PAUSED)
	local h_time_scale = resolve_hash(natives, "SET_TIME_SCALE", FALLBACK_H.SET_TIME_SCALE)
	local h_game_timer = resolve_hash(natives, "GET_GAME_TIMER", FALLBACK_H.GET_GAME_TIMER)
	local h_frame_count = resolve_hash(natives, "GET_FRAME_COUNT", FALLBACK_H.GET_FRAME_COUNT)
	local h_frame_time = resolve_hash(natives, "GET_FRAME_TIME", FALLBACK_H.GET_FRAME_TIME)
	local h_sys_step = resolve_hash(natives, "GET_SYSTEM_TIME_STEP", FALLBACK_H.GET_SYSTEM_TIME_STEP)
	local h_sys_time = resolve_hash(natives, "GET_SYSTEM_TIME", FALLBACK_H.GET_SYSTEM_TIME)
	local h_script_scale = resolve_hash(natives, "GET_SCRIPT_TIME_SCALE", FALLBACK_H.GET_SCRIPT_TIME_SCALE)
	local h_main_warp = resolve_hash(natives, "GET_MAIN_TIME_WARP", FALLBACK_H.GET_MAIN_TIME_WARP)
	local h_thread_id = resolve_hash(natives, "GET_ID_OF_THIS_THREAD", FALLBACK_H.GET_ID_OF_THIS_THREAD)
	local h_gp_cam_coord = resolve_hash(natives, "GET_GAMEPLAY_CAM_COORD", FALLBACK_H.GET_GAMEPLAY_CAM_COORD)
	local h_gp_cam_rot = resolve_hash(natives, "GET_GAMEPLAY_CAM_ROT", FALLBACK_H.GET_GAMEPLAY_CAM_ROT)
	local h_gp_cam_fov = resolve_hash(natives, "GET_GAMEPLAY_CAM_FOV", FALLBACK_H.GET_GAMEPLAY_CAM_FOV)
	local h_create_cam = resolve_hash(natives, "CREATE_CAMERA", FALLBACK_H.CREATE_CAMERA)
	local h_destroy_cam = resolve_hash(natives, "DESTROY_CAM", FALLBACK_H.DESTROY_CAM)
	local h_set_cam_active = resolve_hash(natives, "SET_CAM_ACTIVE", FALLBACK_H.SET_CAM_ACTIVE)
	local h_is_cam_rendering = resolve_hash(natives, "IS_CAM_RENDERING", FALLBACK_H.IS_CAM_RENDERING)
	local h_render_script_cams = resolve_hash(natives, "RENDER_SCRIPT_CAMS", FALLBACK_H.RENDER_SCRIPT_CAMS)
	local h_set_cam_coord = resolve_hash(natives, "SET_CAM_COORD", FALLBACK_H.SET_CAM_COORD)
	local h_set_cam_rot = resolve_hash(natives, "SET_CAM_ROT", FALLBACK_H.SET_CAM_ROT)
	local h_set_cam_fov = resolve_hash(natives, "SET_CAM_FOV", FALLBACK_H.SET_CAM_FOV)
	local h_set_cam_blur = resolve_hash(natives, "SET_CAM_MOTION_BLUR_STRENGTH", FALLBACK_H.SET_CAM_MOTION_BLUR_STRENGTH)
	local h_fin_cam_coord = resolve_hash(natives, "GET_FINAL_RENDERED_CAM_COORD", FALLBACK_H.GET_FINAL_RENDERED_CAM_COORD)
	local h_fin_cam_rot = resolve_hash(natives, "GET_FINAL_RENDERED_CAM_ROT", FALLBACK_H.GET_FINAL_RENDERED_CAM_ROT)
	local h_ctrl_unbound = resolve_hash(natives, "GET_CONTROL_UNBOUND_NORMAL", FALLBACK_H.GET_CONTROL_UNBOUND_NORMAL)

	local self = {}
	local phase = PHASE_IDLE
	local phase_start_s = 0.0
	local last_wall_s = 0.0
	local next_sample_s = 0.0
	local p3_ticks = 0
	local p3_gaps = 0
	local p2_min_ft = math.huge
	local p2_min_warp = math.huge
	local p2_min_scale = math.huge
	local p2_max_gp_rot_d = -1.0
	local paused_applied = false
	local unpausable_applied = false
	local ts_applied = false

	-- Phase 3 scripted camera probe state.
	local probe_cam: number? = nil
	local probe_cam_rendered = false
	local probe_cam_deg = true
	local p3_base_x, p3_base_y, p3_base_z = 0.0, 0.0, 0.0
	local p3_base_p, p3_base_y_rot = 0.0, 0.0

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

	local function read_sample(out: any)
		local ok_gt, gt = safe_native(natives, h_game_timer, "->i32")
		out.has_gt = ok_gt and is_finite(gt)
		out.gt = if out.has_gt then gt else 0

		local ok_fc, fc = safe_native(natives, h_frame_count, "->i32")
		out.has_fc = ok_fc and is_finite(fc)
		out.fc = if out.has_fc then fc else 0

		local ok_ft, ft = safe_native(natives, h_frame_time, "->f32")
		out.ft = if ok_ft and is_finite(ft) then ft else -1.0

		local ok_sts, sts = safe_native(natives, h_sys_step, "->f32")
		out.sts = if ok_sts and is_finite(sts) then sts else -1.0

		local ok_st, st = safe_native(natives, h_sys_time, "->i32")
		out.has_st = ok_st and is_finite(st)
		out.st = if out.has_st then st else 0

		local ok_sc, sc = safe_native(natives, h_script_scale, "->f32")
		out.sts_scale = if ok_sc and is_finite(sc) then sc else -1.0

		local ok_wp, wp = safe_native(natives, h_main_warp, "->f32")
		out.warp = if ok_wp and is_finite(wp) then wp else -1.0

		local ok_tid, tid = safe_native(natives, h_thread_id, "->i32")
		out.tid = if ok_tid and is_finite(tid) then math.floor(tid) else -1

		local ok_gr, grx, gry, grz = safe_v3(natives, h_gp_cam_rot, "i32->v3", 2)
		out.has_gp_rot = ok_gr and is_finite(grx) and is_finite(gry) and is_finite(grz)
		out.grx, out.gry, out.grz = if out.has_gp_rot then grx else 0.0, if out.has_gp_rot then gry else 0.0, if out.has_gp_rot then grz else 0.0

		local ok_fp, fcx, fcy, fcz = safe_v3(natives, h_fin_cam_coord, "->v3")
		out.has_fin_pos = ok_fp and is_finite(fcx) and is_finite(fcy) and is_finite(fcz)
		out.fcx, out.fcy, out.fcz = if out.has_fin_pos then fcx else 0.0, if out.has_fin_pos then fcy else 0.0, if out.has_fin_pos then fcz else 0.0

		local ok_fr, frx, fry, frz = safe_v3(natives, h_fin_cam_rot, "i32->v3", 2)
		out.has_fin_rot = ok_fr and is_finite(frx) and is_finite(fry) and is_finite(frz)
		out.frx, out.fry, out.frz = if out.has_fin_rot then frx else 0.0, if out.has_fin_rot then fry else 0.0, if out.has_fin_rot then frz else 0.0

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
	end

	local function release_probe_cam()
		if probe_cam_rendered then
			pcall(safe_native, natives, h_render_script_cams, "b,b,i32,b,b,i32->", false, false, 0, true, false, 0)
			probe_cam_rendered = false
		end
		if probe_cam ~= nil then
			local c = probe_cam
			pcall(safe_native, natives, h_set_cam_active, "i32,b->", c, false)
			pcall(safe_native, natives, h_destroy_cam, "i32,b->", c, true)
			probe_cam = nil
		end
	end

	local function release_all_probe_state()
		release_probe_cam()
		if paused_applied then
			pcall(safe_native, natives, h_game_paused, "b->", false)
			paused_applied = false
		end
		if unpausable_applied then
			pcall(safe_native, natives, h_script_pausable, "b->", true)
			unpausable_applied = false
		end
		if ts_applied then
			pcall(safe_native, natives, h_time_scale, "f32->", 1.0)
			ts_applied = false
		end
		phase = PHASE_IDLE
		p3_ticks = 0
		p3_gaps = 0
	end

	local function start_probe_cam()
		local ok_gp, gx, gy, gz = safe_v3(natives, h_gp_cam_coord, "->v3")
		if ok_gp and is_finite(gx) and is_finite(gy) and is_finite(gz) then
			p3_base_x, p3_base_y, p3_base_z = gx, gy, gz
		elseif s_start.has_pos then
			p3_base_x, p3_base_y, p3_base_z = s_start.px, s_start.py - 3.0, s_start.pz + 1.5
		else
			p3_base_x, p3_base_y, p3_base_z = 0.0, 0.0, 5.0
		end
		if s_start.has_gp_rot then
			probe_cam_deg = (math.abs(s_start.grx) > 6.5 or math.abs(s_start.gry) > 6.5 or math.abs(s_start.grz) > 6.5)
				or not (math.abs(s_start.grx) <= 6.5 and math.abs(s_start.grz) <= 6.5 and ((natives.cal and natives.cal.rot_is_deg) == false))
			p3_base_p = s_start.grx
			p3_base_y_rot = s_start.grz
		else
			probe_cam_deg = true
			p3_base_p = 0.0
			p3_base_y_rot = 0.0
		end

		local ok_c, cam_h = safe_native(natives, h_create_cam, "u32,b->i32", DEFAULT_SCRIPTED_CAMERA_HASH, true)
		if not ok_c or type(cam_h) ~= "number" or cam_h <= 0 then
			emit_log("P3 cam CREATE_CAMERA failed: " .. tostring(cam_h))
			return
		end
		probe_cam = cam_h
		local ok_f, fov = safe_native(natives, h_gp_cam_fov, "->f32")
		if ok_f and is_finite(fov) and fov >= 15.0 and fov <= 110.0 then
			pcall(safe_native, natives, h_set_cam_fov, "i32,f32->", cam_h, fov)
		end
		pcall(safe_native, natives, h_set_cam_blur, "i32,f32->", cam_h, 0.0)
		pcall(safe_native, natives, h_set_cam_coord, "i32,v3,b->", cam_h, p3_base_x, p3_base_y, p3_base_z, false)
		pcall(safe_native, natives, h_set_cam_rot, "i32,v3,i32,b->", cam_h, p3_base_p, 0.0, p3_base_y_rot, 2, false)
		pcall(safe_native, natives, h_set_cam_active, "i32,b->", cam_h, true)
		probe_cam_rendered = true
		pcall(safe_native, natives, h_render_script_cams, "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
		emit_log(string.format("P3 cam=%d deg=%s base=(%.1f,%.1f,%.1f)", cam_h, tostring(probe_cam_deg), p3_base_x, p3_base_y, p3_base_z))
	end

	local function sweep_probe_cam(elapsed_s: number)
		local c = probe_cam
		if c == nil then
			return
		end
		local delta_deg = elapsed_s * 25.0
		local delta_rot = if probe_cam_deg then delta_deg else delta_deg * DEG_TO_RAD
		local ang = delta_deg * DEG_TO_RAD
		local cx = p3_base_x + math.sin(ang) * 0.8
		local cy = p3_base_y + (1.0 - math.cos(ang)) * 0.8
		local cz = p3_base_z + math.sin(ang) * 0.25
		pcall(safe_native, natives, h_set_cam_coord, "i32,v3,b->", c, cx, cy, cz, false)
		pcall(safe_native, natives, h_set_cam_rot, "i32,v3,i32,b->", c, p3_base_p, 0.0, p3_base_y_rot + delta_rot, 2, false)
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
		last_wall_s = now
		next_sample_s = now + SAMPLE_INTERVAL_S
		p3_ticks = 0
		p3_gaps = 0
		p2_min_ft = math.huge
		p2_min_warp = math.huge
		p2_min_scale = math.huge
		p2_max_gp_rot_d = -1.0
		paused_applied = false
		unpausable_applied = false
		ts_applied = false
		probe_cam = nil
		probe_cam_rendered = false

		read_sample(s_start)
		copy_sample(s_prev, s_start)
		emit_log(string.format(
			"START p1=base tid=%d gt=%d fc=%d ft=%.4f sts=%.4f st=%d sc=%.3f wp=%.3f",
			s_start.tid, s_start.gt, s_start.fc, s_start.ft, s_start.sts, s_start.st, s_start.sts_scale, s_start.warp
		))
		return true, nil
	end

	function self:tick(_dt: number?): boolean
		if phase == PHASE_IDLE then
			return false
		end

		local now = wall_now_s()
		local wall_dt = if now >= last_wall_s then now - last_wall_s else 0.0
		last_wall_s = now
		local elapsed = now - phase_start_s

		if phase == PHASE_BASELINE then
			if elapsed >= DUR_BASELINE_S then
				read_sample(s_cur)
				local dgt = if s_start.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_start.gt) else -1
				local dfc = if s_start.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_start.fc) else -1
				local dst = if s_start.has_st and s_cur.has_st then u32_diff(s_cur.st, s_start.st) else -1
				emit_log(string.format(
					"P1 end t=%.2fs tid=%d dgt=%d dfc=%d dst=%d dclk=%ds drift=%.3fm sc=%.3f wp=%.3f",
					elapsed, s_cur.tid, dgt, dfc, dst, clk_delta(s_start, s_cur), pos_drift(s_start, s_cur), s_cur.sts_scale, s_cur.warp
				))

				-- Enter Phase 2: SET_TIME_SCALE(0.0) floor + gameplay cam rot delta probe.
				phase = PHASE_TS_FLOOR
				phase_start_s = now
				p2_min_ft = math.huge
				p2_min_warp = math.huge
				p2_min_scale = math.huge
				p2_max_gp_rot_d = -1.0
				copy_sample(s_start, s_cur)
				copy_sample(s_prev, s_cur)
				ts_applied = true
				pcall(safe_native, natives, h_time_scale, "f32->", 0.0)
			end
			return true
		end

		if phase == PHASE_TS_FLOOR then
			pcall(safe_native, natives, h_time_scale, "f32->", 0.0)
			read_sample(s_cur)
			if s_cur.ft >= 0.0 and s_cur.ft < p2_min_ft then p2_min_ft = s_cur.ft end
			if s_cur.warp >= 0.0 and s_cur.warp < p2_min_warp then p2_min_warp = s_cur.warp end
			if s_cur.sts_scale >= 0.0 and s_cur.sts_scale < p2_min_scale then p2_min_scale = s_cur.sts_scale end
			if s_start.has_gp_rot and s_cur.has_gp_rot then
				local dr = max_rot_delta(s_start.grx, s_start.gry, s_start.grz, s_cur.grx, s_cur.gry, s_cur.grz, true)
				if dr > p2_max_gp_rot_d then p2_max_gp_rot_d = dr end
			end

			if elapsed >= DUR_TS_FLOOR_S then
				local dgt = if s_start.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_start.gt) else -1
				local dfc = if s_start.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_start.fc) else -1
				local dst = if s_start.has_st and s_cur.has_st then u32_diff(s_cur.st, s_start.st) else -1
				emit_log(string.format(
					"P2 ts=0 t=%.2fs dgt=%d dfc=%d dst=%d dclk=%ds drift=%.3fm sc=%.4f wp=%.4f ft=%.5f dgr=%.2f",
					elapsed, dgt, dfc, dst, clk_delta(s_start, s_cur), pos_drift(s_start, s_cur),
					if p2_min_scale < math.huge then p2_min_scale else -1.0,
					if p2_min_warp < math.huge then p2_min_warp else -1.0,
					if p2_min_ft < math.huge then p2_min_ft else -1.0,
					p2_max_gp_rot_d
				))

				-- Restore timescale cleanly before testing native pause.
				pcall(safe_native, natives, h_time_scale, "f32->", 1.0)
				ts_applied = false

				local ok_sp = safe_native(natives, h_script_pausable, "b->", false)
				if not ok_sp then
					emit_log("P3 ABORT: SET_THIS_SCRIPT_CAN_BE_PAUSED(false) failed")
					release_all_probe_state()
					return false
				end
				unpausable_applied = true

				local ok_gp = safe_native(natives, h_game_paused, "b->", true)
				if not ok_gp then
					emit_log("P3 ABORT: SET_GAME_PAUSED(true) failed")
					release_all_probe_state()
					return false
				end
				paused_applied = true

				phase = PHASE_GAME_PAUSE
				phase_start_s = now
				next_sample_s = now + SAMPLE_INTERVAL_S
				p3_ticks = 0
				p3_gaps = 0
				read_sample(s_start)
				copy_sample(s_prev, s_start)
				start_probe_cam()
				read_sample(s_start)
				copy_sample(s_prev, s_start)
				emit_log(string.format("P3 pause START tid=%d gt=%d fc=%d st=%d", s_start.tid, s_start.gt, s_start.fc, s_start.st))
			end
			return true
		end

		if phase == PHASE_GAME_PAUSE then
			p3_ticks += 1
			pcall(safe_native, natives, h_script_pausable, "b->", false)
			sweep_probe_cam(elapsed)

			if wall_dt > PAUSE_GAP_S then
				p3_gaps += 1
				emit_log(string.format("P3 gap=%.3fs gaps=%d t=%.2fs", wall_dt, p3_gaps, elapsed))
			end

			if now >= next_sample_s or elapsed >= DUR_GAME_PAUSE_S then
				read_sample(s_cur)
				local dgt = if s_prev.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_prev.gt) else -1
				local dfc = if s_prev.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_prev.fc) else -1
				local ren = 0
				if probe_cam ~= nil then
					local ok_r, ir = safe_native(natives, h_is_cam_rendering, "i32->b", probe_cam)
					ren = if ok_r and ir == true then 1 else 0
				end
				local drc = fin_pos_delta(s_start, s_cur)
				local drr = max_rot_delta(s_start.frx, s_start.fry, s_start.frz, s_cur.frx, s_cur.fry, s_cur.frz, s_start.has_fin_rot and s_cur.has_fin_rot)
				local ok_lr, lr = safe_native(natives, h_ctrl_unbound, "i32,u32->f32", 0, INPUT_LOOK_LR)
				local ok_ud, ud = safe_native(natives, h_ctrl_unbound, "i32,u32->f32", 0, INPUT_LOOK_UD)
				emit_log(string.format(
					"P3 t=%.2f tk=%d tid=%d dgt=%d dfc=%d ren=%d drc=%.2f drr=%.2f lr=%.2f ud=%.2f",
					elapsed, p3_ticks, s_cur.tid, dgt, dfc, ren, drc, drr,
					if ok_lr and is_finite(lr) then lr else 0.0,
					if ok_ud and is_finite(ud) then ud else 0.0
				))
				copy_sample(s_prev, s_cur)
				next_sample_s = now + SAMPLE_INTERVAL_S
			end

			if elapsed >= DUR_GAME_PAUSE_S then
				read_sample(s_cur)
				local dgt_tot = if s_start.has_gt and s_cur.has_gt then u32_diff(s_cur.gt, s_start.gt) else -1
				local dfc_tot = if s_start.has_fc and s_cur.has_fc then u32_diff(s_cur.fc, s_start.fc) else -1
				local dst_tot = if s_start.has_st and s_cur.has_st then u32_diff(s_cur.st, s_start.st) else -1
				local drc_tot = fin_pos_delta(s_start, s_cur)
				local drr_tot = max_rot_delta(s_start.frx, s_start.fry, s_start.frz, s_cur.frx, s_cur.fry, s_cur.frz, s_start.has_fin_rot and s_cur.has_fin_rot)
				local tot_ticks = p3_ticks
				local tot_gaps = p3_gaps
				release_all_probe_state()
				pcall(safe_native, natives, h_time_scale, "f32->", 1.0)
				emit_log(string.format(
					"DONE t=%.2fs tk=%d gaps=%d dgt=%d dfc=%d dst=%d drc=%.2f drr=%.2f drift=%.3fm unp=1",
					elapsed, tot_ticks, tot_gaps, dgt_tot, dfc_tot, dst_tot, drc_tot, drr_tot, pos_drift(s_start, s_cur)
				))
				return false
			end
			return true
		end

		return false
	end

	function self:abort()
		if phase ~= PHASE_IDLE then
			release_all_probe_state()
			pcall(safe_native, natives, h_game_paused, "b->", false)
			pcall(safe_native, natives, h_script_pausable, "b->", true)
			pcall(safe_native, natives, h_time_scale, "f32->", 1.0)
			emit_log("ABORTED cleanly (cam+unpaused)")
		end
	end

	function self:force_cleanup()
		release_all_probe_state()
		pcall(safe_native, natives, h_game_paused, "b->", false)
		pcall(safe_native, natives, h_script_pausable, "b->", true)
		pcall(safe_native, natives, h_time_scale, "f32->", 1.0)
	end

	return self
end

return M
