--!nonstrict
-- rewindvi_ts_cam.luau
-- Wall-clock scripted orbit/free camera for Time Stop (works in both
-- "game_pause" and "hardstop" backends).
-- Zero per-tick heap allocations. UTF-8 without BOM.
-- Never calls PAD::DISABLE_ALL_CONTROL_ACTIONS or any poisoned/faulting hash.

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

local LOG_TAG = "[RewindVI][TS-CAM] "
local MAX_LOG_LEN = 210

-- Verified Xbox Series 1.0.2.1 build 1794606036 hashes (corroborated).
local DEFAULT_SCRIPTED_CAMERA_HASH = 0x019286A9 -- joaat("DEFAULT_SCRIPTED_CAMERA") = 26379945
local INPUT_LOOK_LR = 0xA987235F
local INPUT_LOOK_UD = 0xD2047988

local FALLBACK_H = {
	CREATE_CAMERA = "0x15B993B9A8320786", -- "u32,b->i32"
	DESTROY_CAM = "0x2802AEBAB1981F49", -- "i32,b->"
	DOES_CAM_EXIST = "0x89B028FBEAC52BA8", -- "i32->b"
	SET_CAM_ACTIVE = "0x9EC7FF3778D6A435", -- "i32,b->"
	IS_CAM_RENDERING = "0x3AC92C60BBEA0759", -- "i32->b"
	RENDER_SCRIPT_CAMS = "0x1B6BD1B0CCD7EE98", -- "b,b,i32,b,b,i32->"
	SET_CAM_COORD = "0x611B6219061182BE", -- "i32,v3,b->"
	SET_CAM_ROT = "0xF52878E69C20597E", -- "i32,v3,i32,b->"
	SET_CAM_FOV = "0x77262BD6D89991A6", -- "i32,f32->"
	SET_CAM_MOTION_BLUR_STRENGTH = "0x9BE7E061BA0276EC", -- "i32,f32->"
	POINT_CAM_AT_COORD = "0xE3C5BF3D6B74C6CB", -- "i32,v3->"
	STOP_CAM_SHAKING = "0x8F99EB4F48733B4B", -- "i32,b->"
	GET_GAMEPLAY_CAM_COORD = "0xF467A691A6ACDFDF", -- "->v3"
	GET_GAMEPLAY_CAM_ROT = "0xA7D6A859FDAD2D4A", -- "i32->v3"
	GET_GAMEPLAY_CAM_FOV = "0x311391AF095691A5", -- "->f32"
	GET_FINAL_RENDERED_CAM_COORD = "0x13D4BE90ACAD1FDA", -- "->v3"
	GET_FINAL_RENDERED_CAM_ROT = "0x7A22D9359FD97A42", -- "i32->v3"
	SET_FOCUS_POS_AND_VEL = "0x99BABF1DDA091077", -- "v3,v3->"
	CLEAR_FOCUS = "0x1B6C104179335083", -- "->"
	GET_CONTROL_UNBOUND_NORMAL = "0x13ADF63AA47B2F63", -- "i32,u32->f32"
}

local PIVOT_Z_OFFSET = 0.65
local DIST_MIN = 1.2
local DIST_MAX = 25.0
local DIST_DEFAULT = 4.0
local FOV_DEFAULT = 55.0
local FOV_MIN = 15.0
local FOV_MAX = 110.0
local PITCH_LIMIT_DEG = 80.0
local MOUSE_SENS_DEG_PER_PX = 0.16
local PAD_SENS_DEG_PER_S = 140.0
local PAD_DEADZONE = 0.12
local WHEEL_ZOOM_STEP = 0.12
local FREE_SPEED_MPS = 8.0
local FREE_FAST_MULT = 3.0
local FOCUS_DIST_M = 20.0
local MAX_WALL_DT_S = 0.250
local DEG_TO_RAD = math.pi / 180.0
local RAD_TO_DEG = 180.0 / math.pi

local function clamp(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

local function wrap_deg(a: number): number
	local r = (a + 180.0) % 360.0
	if r < 0.0 then
		r += 360.0
	end
	return r - 180.0
end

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

local function read_pad_axis_vise(axis: string): (boolean, number)
	local v: any = vise
	if type(v) ~= "table" then
		return false, 0.0
	end
	local inp: any = v.input
	if type(inp) ~= "table" or type(inp.pad_axis) ~= "function" then
		return false, 0.0
	end
	local ok, val = pcall(inp.pad_axis, axis)
	if ok and type(val) == "number" and val == val and val ~= math.huge and val ~= -math.huge then
		return true, val
	end
	return false, 0.0
end

function M.new(deps: any)
	local anchor_mod = deps.anchor_mod or default_anchor_mod
	if anchor_mod == nil then
		error("rewindvi_ts_cam: missing anchor_mod (rewindvi_ts_anchor)")
	end
	local is_finite = anchor_mod.is_finite
	local default_log = anchor_mod.default_log
	local resolve_hash = anchor_mod.resolve_hash
	local safe_native = anchor_mod.safe_native

	local natives = deps.natives
	local log_fn = deps.log or default_log
	local cal = (natives and natives.cal) or {}

	local h_create_cam = resolve_hash(natives, "CREATE_CAMERA", FALLBACK_H.CREATE_CAMERA)
	local h_destroy_cam = resolve_hash(natives, "DESTROY_CAM", FALLBACK_H.DESTROY_CAM)
	local h_does_cam_exist = resolve_hash(natives, "DOES_CAM_EXIST", FALLBACK_H.DOES_CAM_EXIST)
	local h_set_cam_active = resolve_hash(natives, "SET_CAM_ACTIVE", FALLBACK_H.SET_CAM_ACTIVE)
	local h_is_cam_rendering = resolve_hash(natives, "IS_CAM_RENDERING", FALLBACK_H.IS_CAM_RENDERING)
	local h_render_script_cams = resolve_hash(natives, "RENDER_SCRIPT_CAMS", FALLBACK_H.RENDER_SCRIPT_CAMS)
	local h_set_cam_coord = resolve_hash(natives, "SET_CAM_COORD", FALLBACK_H.SET_CAM_COORD)
	local h_set_cam_rot = resolve_hash(natives, "SET_CAM_ROT", FALLBACK_H.SET_CAM_ROT)
	local h_set_cam_fov = resolve_hash(natives, "SET_CAM_FOV", FALLBACK_H.SET_CAM_FOV)
	local h_set_cam_blur = resolve_hash(natives, "SET_CAM_MOTION_BLUR_STRENGTH", FALLBACK_H.SET_CAM_MOTION_BLUR_STRENGTH)
	local h_point_cam_at = resolve_hash(natives, "POINT_CAM_AT_COORD", FALLBACK_H.POINT_CAM_AT_COORD)
	local h_stop_cam_shake = resolve_hash(natives, "STOP_CAM_SHAKING", FALLBACK_H.STOP_CAM_SHAKING)
	local h_gp_cam_coord = resolve_hash(natives, "GET_GAMEPLAY_CAM_COORD", FALLBACK_H.GET_GAMEPLAY_CAM_COORD)
	local h_gp_cam_rot = resolve_hash(natives, "GET_GAMEPLAY_CAM_ROT", FALLBACK_H.GET_GAMEPLAY_CAM_ROT)
	local h_gp_cam_fov = resolve_hash(natives, "GET_GAMEPLAY_CAM_FOV", FALLBACK_H.GET_GAMEPLAY_CAM_FOV)
	local h_fin_cam_coord = resolve_hash(natives, "GET_FINAL_RENDERED_CAM_COORD", FALLBACK_H.GET_FINAL_RENDERED_CAM_COORD)
	local h_fin_cam_rot = resolve_hash(natives, "GET_FINAL_RENDERED_CAM_ROT", FALLBACK_H.GET_FINAL_RENDERED_CAM_ROT)
	local h_set_focus = resolve_hash(natives, "SET_FOCUS_POS_AND_VEL", FALLBACK_H.SET_FOCUS_POS_AND_VEL)
	local h_clear_focus = resolve_hash(natives, "CLEAR_FOCUS", FALLBACK_H.CLEAR_FOCUS)
	local h_ctrl_unbound = resolve_hash(natives, "GET_CONTROL_UNBOUND_NORMAL", FALLBACK_H.GET_CONTROL_UNBOUND_NORMAL)

	local self = {}
	self.active = false
	self.cam = nil :: number?
	self.cam_rendering = false
	self.free_mode = false
	self.focus_set = false
	self.use_deg = true
	self.dist = DIST_DEFAULT
	self.fov = FOV_DEFAULT
	self.last_rendered_pos_delta = 0.0
	self.last_rendered_rot_delta = 0.0

	-- Pre-allocated scalar camera state (zero per-tick table allocs).
	local rendered_set = false
	local anchor_x, anchor_y, anchor_z = 0.0, 0.0, 0.0
	local pivot_x, pivot_y, pivot_z = 0.0, 0.0, 0.0
	local cam_x, cam_y, cam_z = 0.0, 0.0, 0.0
	local yaw_deg, pitch_deg = 0.0, 0.0

	local function emit_log(msg: string)
		local line = LOG_TAG .. msg
		if #line > MAX_LOG_LEN then
			line = string.sub(line, 1, MAX_LOG_LEN)
		end
		pcall(log_fn, line)
	end

	local function detect_use_deg(rx: number, ry: number, rz: number): boolean
		if type(cal.cam_rot_is_deg) == "boolean" then
			return cal.cam_rot_is_deg
		end
		if math.abs(rx) > 6.5 or math.abs(ry) > 6.5 or math.abs(rz) > 6.5 then
			return true
		end
		if type(cal.rot_is_deg) == "boolean" then
			return cal.rot_is_deg
		end
		return true
	end

	local function apply_cam_transform(c: number, px: number, py: number, pz: number, p_deg: number, y_deg: number)
		pcall(safe_native, natives, h_set_cam_coord, "i32,v3,b->", c, px, py, pz, false)
		local out_p = if self.use_deg then p_deg else p_deg * DEG_TO_RAD
		local out_y = if self.use_deg then y_deg else y_deg * DEG_TO_RAD
		pcall(safe_native, natives, h_set_cam_rot, "i32,v3,i32,b->", c, out_p, 0.0, out_y, 2, false)
	end

	local function release_all_pcall()
		local c = self.cam
		local had_focus = self.focus_set
		local had_rendered = rendered_set

		if had_focus then
			pcall(safe_native, natives, h_clear_focus, "->")
			self.focus_set = false
		end
		if had_rendered then
			pcall(safe_native, natives, h_render_script_cams, "b,b,i32,b,b,i32->", false, false, 0, true, false, 0)
			rendered_set = false
		end
		if c ~= nil then
			pcall(safe_native, natives, h_set_cam_active, "i32,b->", c, false)
			pcall(safe_native, natives, h_destroy_cam, "i32,b->", c, true)
			self.cam = nil
		end
		self.active = false
		self.cam_rendering = false
		self.free_mode = false
		self.last_rendered_pos_delta = 0.0
		self.last_rendered_rot_delta = 0.0
	end

	local function read_stick_axes(): (number, number)
		local ok_x, rx = read_pad_axis_vise("rx")
		local ok_y, ry = read_pad_axis_vise("ry")
		if not ok_x then
			rx = 0.0
		end
		if not ok_y then
			ry = 0.0
		end
		if math.abs(rx) < PAD_DEADZONE and math.abs(ry) < PAD_DEADZONE then
			local ok_cx, cx = safe_native(natives, h_ctrl_unbound, "i32,u32->f32", 0, INPUT_LOOK_LR)
			local ok_cy, cy = safe_native(natives, h_ctrl_unbound, "i32,u32->f32", 0, INPUT_LOOK_UD)
			if ok_cx and is_finite(cx) and math.abs(cx) > math.abs(rx) then
				rx = cx
			end
			if ok_cy and is_finite(cy) and math.abs(cy) > math.abs(ry) then
				ry = cy
			end
		end
		if math.abs(rx) < PAD_DEADZONE then
			rx = 0.0
		end
		if math.abs(ry) < PAD_DEADZONE then
			ry = 0.0
		end
		return clamp(rx, -1.0, 1.0), clamp(ry, -1.0, 1.0)
	end

	function self:enter(ax: number, ay: number, az: number): (boolean, string?)
		if self.active then
			release_all_pcall()
		end
		if not (is_finite(ax) and is_finite(ay) and is_finite(az)) then
			return false, "invalid_anchor"
		end

		anchor_x, anchor_y, anchor_z = ax, ay, az
		pivot_x, pivot_y, pivot_z = ax, ay, az + PIVOT_Z_OFFSET

		local ok_gp_p, gx, gy, gz = safe_v3(natives, h_gp_cam_coord, "->v3")
		local has_gp_p = ok_gp_p and is_finite(gx) and is_finite(gy) and is_finite(gz)

		local ok_gp_r, grx, gry, grz = safe_v3(natives, h_gp_cam_rot, "i32->v3", 2)
		local has_gp_r = ok_gp_r and is_finite(grx) and is_finite(gry) and is_finite(grz)

		local ok_fov, gfov = safe_native(natives, h_gp_cam_fov, "->f32")
		local fov = if ok_fov and is_finite(gfov) then clamp(gfov, FOV_MIN, FOV_MAX) else FOV_DEFAULT
		self.fov = fov

		if has_gp_r then
			self.use_deg = detect_use_deg(grx, gry, grz)
		else
			self.use_deg = if type(cal.cam_rot_is_deg) == "boolean"
				then cal.cam_rot_is_deg
				elseif type(cal.rot_is_deg) == "boolean" then cal.rot_is_deg
				else true
		end

		if has_gp_p then
			local ox, oy, oz = gx - pivot_x, gy - pivot_y, gz - pivot_z
			local d = math.sqrt(ox * ox + oy * oy + oz * oz)
			self.dist = if is_finite(d) then clamp(d, DIST_MIN, DIST_MAX) else DIST_DEFAULT
		else
			self.dist = DIST_DEFAULT
		end

		if has_gp_r then
			pitch_deg = if self.use_deg then grx else grx * RAD_TO_DEG
			yaw_deg = if self.use_deg then grz else grz * RAD_TO_DEG
		elseif has_gp_p then
			local dx, dy, dz = pivot_x - gx, pivot_y - gy, pivot_z - gz
			local horiz = math.sqrt(dx * dx + dy * dy)
			yaw_deg = math.atan2(-dx, dy) * RAD_TO_DEG
			pitch_deg = math.atan2(dz, horiz) * RAD_TO_DEG
		else
			yaw_deg = 0.0
			pitch_deg = -10.0
		end
		pitch_deg = clamp(pitch_deg, -PITCH_LIMIT_DEG, PITCH_LIMIT_DEG)
		yaw_deg = wrap_deg(yaw_deg)

		local pr = pitch_deg * DEG_TO_RAD
		local yr = yaw_deg * DEG_TO_RAD
		local cp = math.cos(pr)
		local fx = -math.sin(yr) * cp
		local fy = math.cos(yr) * cp
		local fz = math.sin(pr)
		cam_x = pivot_x - fx * self.dist
		cam_y = pivot_y - fy * self.dist
		cam_z = pivot_z - fz * self.dist

		local ok_c, cam_h = safe_native(natives, h_create_cam, "u32,b->i32", DEFAULT_SCRIPTED_CAMERA_HASH, true)
		if not ok_c or type(cam_h) ~= "number" or cam_h <= 0 then
			emit_log("enter failed: CREATE_CAMERA returned " .. tostring(cam_h))
			return false, "create_cam_failed"
		end

		self.cam = cam_h
		self.free_mode = false
		self.focus_set = false
		self.cam_rendering = false
		self.last_rendered_pos_delta = 0.0
		self.last_rendered_rot_delta = 0.0

		local ok_ex, exists = safe_native(natives, h_does_cam_exist, "i32->b", cam_h)
		if ok_ex and exists == false then
			pcall(safe_native, natives, h_destroy_cam, "i32,b->", cam_h, true)
			self.cam = nil
			emit_log("enter failed: DOES_CAM_EXIST(cam) == false")
			return false, "cam_not_created"
		end

		pcall(safe_native, natives, h_set_cam_blur, "i32,f32->", cam_h, 0.0)
		pcall(safe_native, natives, h_stop_cam_shake, "i32,b->", cam_h, true)
		pcall(safe_native, natives, h_set_cam_fov, "i32,f32->", cam_h, fov)
		apply_cam_transform(cam_h, cam_x, cam_y, cam_z, pitch_deg, yaw_deg)
		if not has_gp_r then
			pcall(safe_native, natives, h_point_cam_at, "i32,v3->", cam_h, pivot_x, pivot_y, pivot_z)
		end

		local ok_act = safe_native(natives, h_set_cam_active, "i32,b->", cam_h, true)
		if not ok_act then
			release_all_pcall()
			emit_log("enter failed: SET_CAM_ACTIVE failed")
			return false, "set_cam_active_failed"
		end

		rendered_set = true
		local ok_ren = safe_native(natives, h_render_script_cams, "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
		if not ok_ren then
			release_all_pcall()
			emit_log("enter failed: RENDER_SCRIPT_CAMS failed")
			return false, "render_script_cams_failed"
		end

		self.active = true
		emit_log(string.format(
			"enter cam=%d deg=%s gp=(%.1f,%.1f,%.1f) r=(%.2f,%.2f,%.2f) fov=%.1f d=%.2f",
			cam_h, tostring(self.use_deg),
			if has_gp_p then gx else 0.0, if has_gp_p then gy else 0.0, if has_gp_p then gz else 0.0,
			if has_gp_r then grx else 0.0, if has_gp_r then gry else 0.0, if has_gp_r then grz else 0.0,
			fov, self.dist
		))
		return true, nil
	end

	function self:tick(
		wall_dt: number,
		mouse_dx: number?,
		mouse_dy: number?,
		wheel: number?,
		w: boolean?,
		a: boolean?,
		s: boolean?,
		d: boolean?,
		q: boolean?,
		e: boolean?,
		shift: boolean?
	): boolean
		local c = self.cam
		if not self.active or c == nil then
			return false
		end

		local dt = if is_finite(wall_dt) and wall_dt > 0.0 then wall_dt else 0.0
		if dt > MAX_WALL_DT_S then
			dt = MAX_WALL_DT_S
		end

		local mdx = if is_finite(mouse_dx) then (mouse_dx :: number) else 0.0
		local mdy = if is_finite(mouse_dy) then (mouse_dy :: number) else 0.0
		local whl = if is_finite(wheel) then (wheel :: number) else 0.0

		local rx, ry = read_stick_axes()
		yaw_deg = wrap_deg(yaw_deg - mdx * MOUSE_SENS_DEG_PER_PX - rx * PAD_SENS_DEG_PER_S * dt)
		pitch_deg = clamp(pitch_deg - mdy * MOUSE_SENS_DEG_PER_PX - ry * PAD_SENS_DEG_PER_S * dt, -PITCH_LIMIT_DEG, PITCH_LIMIT_DEG)

		local pr = pitch_deg * DEG_TO_RAD
		local yr = yaw_deg * DEG_TO_RAD
		local cp = math.cos(pr)
		local sp = math.sin(pr)
		local cy = math.cos(yr)
		local sy = math.sin(yr)
		local fx = -sy * cp
		local fy = cy * cp
		local fz = sp

		local move_f = (if w == true then 1.0 else 0.0) - (if s == true then 1.0 else 0.0)
		local move_r = (if d == true then 1.0 else 0.0) - (if a == true then 1.0 else 0.0)
		local move_u = (if e == true then 1.0 else 0.0) - (if q == true then 1.0 else 0.0)

		if move_f ~= 0.0 or move_r ~= 0.0 or move_u ~= 0.0 then
			self.free_mode = true
		end

		if self.free_mode then
			local spd = FREE_SPEED_MPS * (if shift == true then FREE_FAST_MULT else 1.0) * dt
			if move_f ~= 0.0 or move_r ~= 0.0 or move_u ~= 0.0 then
				cam_x += (fx * move_f + cy * move_r) * spd
				cam_y += (fy * move_f + sy * move_r) * spd
				cam_z += (fz * move_f + move_u) * spd
			end
			if whl ~= 0.0 then
				cam_x += fx * whl * 1.5
				cam_y += fy * whl * 1.5
				cam_z += fz * whl * 1.5
			end
		else
			if whl ~= 0.0 then
				local factor = 1.0 - whl * WHEEL_ZOOM_STEP
				if factor < 0.5 then
					factor = 0.5
				elseif factor > 2.0 then
					factor = 2.0
				end
				self.dist = clamp(self.dist * factor, DIST_MIN, DIST_MAX)
			end
			cam_x = pivot_x - fx * self.dist
			cam_y = pivot_y - fy * self.dist
			cam_z = pivot_z - fz * self.dist
		end

		-- Stream terrain/world focus only when freecam travels > 20 m from anchor.
		local dx_a = cam_x - anchor_x
		local dy_a = cam_y - anchor_y
		local dz_a = cam_z - anchor_z
		local dist_a_sq = dx_a * dx_a + dy_a * dy_a + dz_a * dz_a
		if dist_a_sq > (FOCUS_DIST_M * FOCUS_DIST_M) then
			pcall(safe_native, natives, h_set_focus, "v3,v3->", cam_x, cam_y, cam_z, 0.0, 0.0, 0.0)
			self.focus_set = true
		elseif self.focus_set then
			pcall(safe_native, natives, h_clear_focus, "->")
			self.focus_set = false
		end

		apply_cam_transform(c, cam_x, cam_y, cam_z, pitch_deg, yaw_deg)

		local ok_ren, is_ren = safe_native(natives, h_is_cam_rendering, "i32->b", c)
		self.cam_rendering = ok_ren and is_ren == true

		local ok_fc, fcx, fcy, fcz = safe_v3(natives, h_fin_cam_coord, "->v3")
		if ok_fc and is_finite(fcx) and is_finite(fcy) and is_finite(fcz) then
			local ex, ey, ez = fcx - cam_x, fcy - cam_y, fcz - cam_z
			self.last_rendered_pos_delta = math.sqrt(ex * ex + ey * ey + ez * ez)
		end

		local ok_fr, frx, fry, frz = safe_v3(natives, h_fin_cam_rot, "i32->v3", 2)
		if ok_fr and is_finite(frx) and is_finite(fry) and is_finite(frz) then
			local fp = if self.use_deg then frx else frx * RAD_TO_DEG
			local fyaw = if self.use_deg then frz else frz * RAD_TO_DEG
			local dp = math.abs(fp - pitch_deg)
			local dyaw = math.abs(wrap_deg(fyaw - yaw_deg))
			self.last_rendered_rot_delta = if dyaw > dp then dyaw else dp
		end

		return true
	end

	function self:exit()
		if self.active or self.cam ~= nil or rendered_set or self.focus_set then
			release_all_pcall()
			emit_log("exit ok")
		end
	end

	function self:force_cleanup()
		release_all_pcall()
	end

	function self:is_active(): boolean
		return self.active
	end

	function self:is_rendering(): boolean
		return self.cam_rendering
	end

	function self:get_cam_handle(): number?
		return self.cam
	end

	function self:get_rendered_deltas(): (number, number)
		return self.last_rendered_pos_delta, self.last_rendered_rot_delta
	end

	return self
end

return M
