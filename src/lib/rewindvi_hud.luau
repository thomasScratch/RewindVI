--!nonstrict
-- rewindvi_hud.luau — Dev HUD corner overlay + auto-expiring toast via vise.ui.on_hud.
-- Rebuilds cached ASCII strings <= 4 Hz or on discrete change (zero per-frame allocs).
-- Rate-limits draw error logs to at most once per 5.0 s (Defect #16).

local M = {}
M.__index = M

local REFRESH_INTERVAL_S = 0.25
local DEFAULT_TOAST_S = 3.0
local ERR_LOG_INTERVAL_S = 5.0
local MIN_BOX_W = 340

local function now_s(): number
	if vise ~= nil and vise.perf ~= nil and type(vise.perf.now_ms) == "function" then
		local ok, ms = pcall(vise.perf.now_ms)
		if ok and type(ms) == "number" and ms == ms then
			return ms * 0.001
		end
	end
	return os.clock()
end

local function accent_for_state(state: string): (number, number, number, number)
	if state == "FROZEN" then
		return 0.25, 0.88, 1.0, 1.0
	elseif state == "SLOWMO" then
		return 1.0, 0.78, 0.22, 1.0
	elseif state == "REWINDING" then
		return 0.85, 0.42, 1.0, 1.0
	elseif state == "TELEPORTING" then
		return 0.28, 0.95, 0.58, 1.0
	end
	return 0.48, 0.72, 0.98, 0.92
end

local function measure_line(txt: string): number
	if vise ~= nil and vise.ui ~= nil and type(vise.ui.measure_text) == "function" then
		local ok, mw = pcall(vise.ui.measure_text, txt)
		if ok and type(mw) == "number" and mw == mw and mw > 0 then
			return math.ceil(mw + 28)
		end
	end
	return math.ceil(#txt * 7.2 + 28)
end

function M.new(opts: any?)
	local vis = true
	if opts ~= nil then
		if opts.dev_hud_visible ~= nil then
			vis = opts.dev_hud_visible == true
		elseif opts.visible ~= nil then
			vis = opts.visible == true
		end
	end
	local self = setmetatable({
		visible = vis,
		destroyed = false,
		registered = false,
		-- Toast state
		toast_text = nil :: string?,
		toast_w = MIN_BOX_W,
		toast_expire_s = 0.0,
		-- Cached ASCII lines (zero per-frame format churn when idle/unchanged)
		line_state = "Dev HUD | IDLE",
		line_buf = "S 0 (0.0s) | W 0 (0.0s) | B 0",
		line_extra = "BM #0 | Vel: KEEP",
		line_focus = nil :: string?,
		line_dev = "hz=0.0 avg=0.00ms mem=0KB seg=0",
		line_probe = nil :: string?,
		state_name = "IDLE",
		box_w = MIN_BOX_W,
		last_refresh_s = -1.0,
		_last_err_log_s = -10.0,
		-- Previous discrete signature fields (scalars — zero table allocs)
		_p_state = "",
		_p_rf = false,
		_p_rs = false,
		_p_spd = 1.0,
		_p_bm_slot = -1,
		_p_preserve_vel = true,
		_p_bm_saved = false,
		_p_focus_show = false,
		_p_sm_backend = "",
		_p_sm_speed = 0.30,
		_p_sm_status = "",
		_p_ts_backend = "",
		_p_ts_zero_tick = false,
		_p_ts_fallback = false,
		_p_seg = -1,
		_p_rw_on = true,
		_p_probe_run = false,
		_p_probe_stg = 0,
	}, M)

	if (opts == nil or opts.auto_attach ~= false) and vise ~= nil and vise.ui ~= nil and type(vise.ui.on_hud) == "function" then
		self:attach()
	end
	return self
end

function M:attach(): boolean
	if self.registered or self.destroyed then
		return false
	end
	if vise == nil or vise.ui == nil or type(vise.ui.on_hud) ~= "function" then
		return false
	end
	self.registered = true
	vise.ui.on_hud(function()
		if self.destroyed then
			return
		end
		local ok, err = pcall(self.draw, self)
		if not ok and vise ~= nil and type(vise.log) == "function" then
			local t = now_s()
			if t < self._last_err_log_s or (t - self._last_err_log_s) >= ERR_LOG_INTERVAL_S then
				self._last_err_log_s = t
				pcall(vise.log, "[RewindVI][DevHUD] draw error: " .. tostring(err))
			end
		end
	end)
	return true
end

function M:set_visible(vis: boolean)
	self.visible = vis == true
end

function M:is_visible(): boolean
	return self.visible
end

function M:toggle(): boolean
	self.visible = not self.visible
	return self.visible
end

function M:toast(msg: string, duration_s: number?)
	if self.destroyed then
		return
	end
	local dur = if type(duration_s) == "number" and duration_s > 0 then duration_s else DEFAULT_TOAST_S
	local text = tostring(msg)
	self.toast_text = text
	self.toast_expire_s = now_s() + dur
	self.toast_w = math.max(MIN_BOX_W, measure_line(text))
end

function M:clear_toast()
	self.toast_text = nil
	self.toast_w = MIN_BOX_W
	self.toast_expire_s = 0.0
end

-- Update cached display strings. Rebuilds only on discrete change or >= 0.25 s (4 Hz).
function M:update(snap: any, t_now: number?)
	if self.destroyed or type(snap) ~= "table" then
		return
	end
	local t = if type(t_now) == "number" then t_now else now_s()
	if self.toast_text ~= nil and t >= self.toast_expire_s then
		self.toast_text = nil
		self.toast_expire_s = 0.0
	end

	local st = if type(snap.state) == "string" then snap.state else "IDLE"
	local rf = snap.resume_frozen == true
	local rs = snap.resume_slowmo == true
	local spd = if type(snap.rewind_speed) == "number" then snap.rewind_speed else 1.0
	local bm_slot = if type(snap.bm_slot) == "number" then snap.bm_slot else 0
	local preserve_vel = if snap.preserve_velocity ~= nil then snap.preserve_velocity == true else (snap.bm_mode == "kinetic")
	local bm_saved = snap.bm_saved == true
	local focus_show = (st == "SLOWMO" or snap.focus_just_exited == true)
	local sm_backend = if type(snap.slowmo_backend) == "string" then snap.slowmo_backend else "timescale"
	local sm_speed = if type(snap.slowmo_speed) == "number" then snap.slowmo_speed else 0.30
	local sm_status = if type(snap.slowmo_status) == "string" then snap.slowmo_status else ""
	local ts_backend = if type(snap.ts_backend) == "string" then snap.ts_backend else "game_pause"
	local ts_zero_tick = snap.ts_zero_tick == true
	local ts_fallback = snap.ts_fallback == true
	local seg = if type(snap.segment_id) == "number" then snap.segment_id else 0
	local rw_on = if snap.rewind_enabled ~= nil then snap.rewind_enabled == true else true
	local probe_run = snap.probe_running == true
	local probe_stg = if type(snap.probe_stage) == "number" then snap.probe_stage else 0

	local discrete_changed = (
		st ~= self._p_state
		or rf ~= self._p_rf
		or rs ~= self._p_rs
		or spd ~= self._p_spd
		or bm_slot ~= self._p_bm_slot
		or preserve_vel ~= self._p_preserve_vel
		or bm_saved ~= self._p_bm_saved
		or focus_show ~= self._p_focus_show
		or sm_backend ~= self._p_sm_backend
		or sm_speed ~= self._p_sm_speed
		or sm_status ~= self._p_sm_status
		or ts_backend ~= self._p_ts_backend
		or ts_zero_tick ~= self._p_ts_zero_tick
		or ts_fallback ~= self._p_ts_fallback
		or seg ~= self._p_seg
		or rw_on ~= self._p_rw_on
		or probe_run ~= self._p_probe_run
		or probe_stg ~= self._p_probe_stg
	)

	if not discrete_changed and t >= self.last_refresh_s and (t - self.last_refresh_s) < REFRESH_INTERVAL_S then
		return
	end

	self._p_state = st
	self._p_rf = rf
	self._p_rs = rs
	self._p_spd = spd
	self._p_bm_slot = bm_slot
	self._p_preserve_vel = preserve_vel
	self._p_bm_saved = bm_saved
	self._p_focus_show = focus_show
	self._p_sm_backend = sm_backend
	self._p_sm_speed = sm_speed
	self._p_sm_status = sm_status
	self._p_ts_backend = ts_backend
	self._p_ts_zero_tick = ts_zero_tick
	self._p_ts_fallback = ts_fallback
	self._p_seg = seg
	self._p_rw_on = rw_on
	self._p_probe_run = probe_run
	self._p_probe_stg = probe_stg
	self.state_name = st
	self.last_refresh_s = t

	-- L1: Dev HUD | <STATE>[+F+S] [speed] [(status)]
	local stack = ""
	if rf then
		stack ..= "+F"
	end
	if rs then
		stack ..= "+S"
	end
	local l1 = st
	if st == "FROZEN" then
		l1 = if ts_backend == "game_pause" then "FROZEN (PAUSE)" else "FROZEN (HARD)"
	end
	if stack ~= "" then
		l1 ..= " [" .. stack .. "]"
	end
	if st == "FROZEN" then
		if ts_zero_tick then
			l1 ..= " 0-tick"
		end
		if ts_fallback then
			l1 ..= " fb"
		end
	elseif st == "SLOWMO" then
		l1 ..= string.format(" %.2fx", sm_speed)
	elseif st == "REWINDING" then
		l1 ..= string.format(" x%.1f", spd)
	end
	if sm_status ~= "" then
		l1 ..= " (" .. sm_status .. ")"
	end
	self.line_state = "Dev HUD | " .. l1

	-- L2: buffer counts & spans (or in-development marker when Rewind is disabled)
	if not rw_on then
		self.line_buf = "RW: IN DEV"
	else
		local sc = if type(snap.self_count) == "number" then snap.self_count else 0
		local ss = if type(snap.self_sec) == "number" then snap.self_sec else 0.0
		local wc = if type(snap.world_count) == "number" then snap.world_count else 0
		local ws = if type(snap.world_sec) == "number" then snap.world_sec else 0.0
		local bc = if type(snap.sparse_count) == "number" then snap.sparse_count else 0
		self.line_buf = string.format("S %d (%.1fs) | W %d (%.1fs) | B %d", sc, ss, wc, ws, bc)
	end

	-- L3: bookmark slot + return velocity policy
	local saved_tag = if bm_saved then "*" else ""
	local vel_tag = if preserve_vel then "KEEP" else "ZERO"
	self.line_extra = string.format("BM #%d%s | Vel: %s", bm_slot, saved_tag, vel_tag)

	-- L4: slow-mo telemetry (only in SLOWMO or 3s linger)
	if focus_show then
		local fm = if type(snap.focus_meter) == "number" then snap.focus_meter else 0.0
		local fmin = if type(snap.focus_min) == "number" then snap.focus_min else fm
		local fmax = if type(snap.focus_max) == "number" then snap.focus_max else fm
		local rearm = if type(snap.focus_rearm) == "number" then snap.focus_rearm else 0
		self.line_focus = string.format("SM %s %.2fx | f=%.2f[%.2f..%.2f] r:%d", sm_backend, sm_speed, fm, fmin, fmax, rearm)
	else
		self.line_focus = nil
	end

	-- L5: dev debug line (always shown in Dev HUD)
	local hz = if type(snap.tick_hz) == "number" then snap.tick_hz else 0.0
	local avg_ms = if type(snap.avg_ms) == "number" then snap.avg_ms else 0.0
	local mem_kb = if type(snap.mem_kb) == "number" then snap.mem_kb else 0.0
	self.line_dev = string.format("hz=%.1f avg=%.2fms mem=%.0fKB seg=%d", hz, avg_ms, mem_kb, seg)

	-- L6: probe progress (only while running)
	if probe_run then
		local pt = if type(snap.probe_total) == "number" then snap.probe_total else 4
		local pl = if type(snap.probe_label) == "string" then snap.probe_label else ""
		self.line_probe = string.format("Probe %d/%d: %s", probe_stg, pt, pl)
	else
		self.line_probe = nil
	end

	-- Fit box width on rebuild only (zero per-frame measure_text calls)
	local w = MIN_BOX_W
	local mw1 = measure_line(self.line_state)
	if mw1 > w then w = mw1 end
	local mw2 = measure_line(self.line_buf)
	if mw2 > w then w = mw2 end
	local mw5 = measure_line(self.line_dev)
	if mw5 > w then w = mw5 end
	if self.line_focus ~= nil then
		local mw4 = measure_line(self.line_focus)
		if mw4 > w then w = mw4 end
	end
	if self.line_probe ~= nil then
		local mw6 = measure_line(self.line_probe)
		if mw6 > w then w = mw6 end
	end
	self.box_w = w
end

function M:draw()
	if self.destroyed then
		return
	end
	local t = now_s()
	if self.toast_text ~= nil and t >= self.toast_expire_s then
		self.toast_text = nil
		self.toast_expire_s = 0.0
	end
	local has_toast = self.toast_text ~= nil
	if not self.visible and not has_toast then
		return
	end
	if vise == nil or vise.ui == nil then
		return
	end

	local ui = vise.ui
	if type(ui.draw_rect) ~= "function" or type(ui.draw_text) ~= "function" then
		return
	end

	local vw = 1280
	if type(ui.viewport_size) == "function" then
		local ok, w, _h = pcall(ui.viewport_size)
		if ok and type(w) == "number" and w > 0 then
			vw = w
		end
	end

	local pad_x = 12
	local pad_y = 8
	local line_h = 18
	local box_w = self.box_w or MIN_BOX_W
	if has_toast and self.visible and self.toast_w > box_w then
		box_w = self.toast_w
	end
	local x = math.max(12, vw - box_w - 20)
	local y = 20

	if self.visible then
		local rows = 4 -- L1 + L2 + L3 + L5(dev)
		if self.line_focus ~= nil then
			rows += 1
		end
		if self.line_probe ~= nil then
			rows += 1
		end
		if has_toast then
			rows += 1
		end
		local box_h = pad_y * 2 + rows * line_h
		local ar, ag, ab, aa = accent_for_state(self.state_name)

		-- Translucent dark card + state-colored left accent stripe + thin border
		ui.draw_rect(x, y, box_w, box_h, 0.05, 0.06, 0.09, 0.78)
		ui.draw_rect(x, y, 4, box_h, ar, ag, ab, aa)
		if type(ui.draw_rect_outline) == "function" then
			ui.draw_rect_outline(x, y, box_w, box_h, ar, ag, ab, 0.45)
		end

		local cy = y + pad_y
		local tx = x + pad_x
		ui.draw_text(tx, cy, self.line_state, ar, ag, ab, 1.0)
		cy += line_h
		ui.draw_text(tx, cy, self.line_buf, 0.88, 0.90, 0.95, 0.92)
		cy += line_h
		ui.draw_text(tx, cy, self.line_extra, 0.74, 0.80, 0.90, 0.88)
		cy += line_h
		if self.line_focus ~= nil then
			ui.draw_text(tx, cy, self.line_focus, 1.0, 0.84, 0.42, 0.95)
			cy += line_h
		end
		ui.draw_text(tx, cy, self.line_dev, 0.68, 0.76, 0.84, 0.85)
		cy += line_h
		if self.line_probe ~= nil then
			ui.draw_text(tx, cy, self.line_probe, 0.55, 0.92, 0.82, 0.95)
			cy += line_h
		end
		if has_toast and self.toast_text ~= nil then
			ui.draw_text(tx, cy, self.toast_text, 1.0, 0.96, 0.78, 0.98)
		end
	elseif has_toast and self.toast_text ~= nil then
		-- Compact toast-only chip when Dev HUD is hidden (e.g. "Dev HUD OFF", "Slow-Mo 0.25x")
		local tw = math.max(MIN_BOX_W, self.toast_w or MIN_BOX_W)
		local tx_box = math.max(12, vw - tw - 20)
		local th = pad_y * 2 + line_h
		ui.draw_rect(tx_box, y, tw, th, 0.05, 0.06, 0.09, 0.72)
		ui.draw_text(tx_box + pad_x, y + pad_y, self.toast_text, 1.0, 0.96, 0.78, 0.98)
	end
end

function M:destroy()
	self.destroyed = true
	self.visible = false
	self.toast_text = nil
	self.toast_w = MIN_BOX_W
	self.toast_expire_s = 0.0
	self.line_focus = nil
	self.line_probe = nil
end

return M
