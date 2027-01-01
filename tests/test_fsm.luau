--!nonstrict
-- tests/test_fsm.luau — Offline unit tests for rewindvi_fsm (all 5x6 transitions + precedence chains) + rewindvi_config.
-- Run with: .\tools\bin\luau.exe tests\test_fsm.luau

local FsmMod = require("../src/lib/rewindvi_fsm")
local ConfigMod = require("../src/lib/rewindvi_config")

local passed = 0
local failed = 0

local function assert_eq(got: any, exp: any, msg: string)
	if got ~= exp then
		failed += 1
		error(string.format("FAIL: %s (got=%s, expected=%s)", msg, tostring(got), tostring(exp)), 2)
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

local function make_harness(opts: any?)
	local log = {}
	local can_rw = true
	local can_rs = true
	local tp_ret: any = "streaming"
	local prep_ret: any = true
	if opts ~= nil then
		if opts.can_rewind ~= nil then
			can_rw = opts.can_rewind
		end
		if opts.can_restore ~= nil then
			can_rs = opts.can_restore
		end
		if opts.tp_return ~= nil then
			tp_ret = opts.tp_return
		end
		if opts.prepare_restore ~= nil then
			prep_ret = opts.prepare_restore
		end
	end

	local cbs = {
		can_rewind = function()
			return can_rw
		end,
		can_restore = function()
			return can_rs
		end,
		prepare_restore = function(from)
			table.insert(log, "prepare_restore:" .. tostring(from))
			return prep_ret
		end,
		enter_frozen = function(from)
			table.insert(log, "enter_frozen:" .. from)
		end,
		exit_frozen = function(restore_to_idle, to)
			table.insert(log, "exit_frozen:" .. tostring(restore_to_idle) .. ":" .. tostring(to))
		end,
		enter_slowmo = function(from)
			table.insert(log, "enter_slowmo:" .. from)
		end,
		exit_slowmo = function(to)
			table.insert(log, "exit_slowmo:" .. tostring(to))
		end,
		suspend_slowmo = function(to)
			table.insert(log, "suspend_slowmo:" .. tostring(to))
		end,
		enter_rewind = function(from)
			table.insert(log, "enter_rewind:" .. from)
		end,
		exit_rewind = function(target)
			table.insert(log, "exit_rewind:" .. tostring(target))
		end,
		save_bookmark = function(from)
			table.insert(log, "save_bm:" .. from)
		end,
		enter_teleport = function(from)
			table.insert(log, "enter_tp:" .. from)
			return tp_ret
		end,
		exit_teleport = function(reason)
			table.insert(log, "exit_tp:" .. tostring(reason))
		end,
		reset_time_and_clock = function(reason)
			table.insert(log, "reset_tc:" .. tostring(reason))
		end,
		force_cleanup = function(event, prev)
			table.insert(log, "cleanup:" .. tostring(event) .. ":" .. tostring(prev))
		end,
		notify = function(msg, detail)
			table.insert(log, "notify:" .. tostring(msg) .. ":" .. tostring(detail))
		end,
	}

	local fsm = FsmMod.new(cbs)
	local function clear_log()
		table.clear(log)
	end
	local function set_can_rewind(v: boolean)
		can_rw = v
	end
	local function set_tp_return(v: any)
		tp_ret = v
	end
	return fsm, log, clear_log, set_can_rewind, set_tp_return
end

local function check_state(fsm: any, state: string, rf: boolean, rs: boolean, label: string)
	assert_eq(fsm:get_state(), state, label .. " state")
	local got_rf, got_rs = fsm:get_flags()
	assert_eq(got_rf, rf, label .. " resume_frozen")
	assert_eq(got_rs, rs, label .. " resume_slowmo")
end

local function test_idle_row()
	local fsm, log, clear, set_rw, set_tp = make_harness({ can_rewind = false })
	check_state(fsm, "IDLE", false, false, "init")
	assert_true(fsm:is_recording_allowed(), "record allowed in IDLE")

	-- Rewind rejected when count < 2
	local ch, st = fsm:dispatch("rewind_start")
	assert_eq(ch, false, "IDLE rewind denied when empty")
	assert_eq(st, "IDLE", "stays IDLE")
	assert_eq(#log, 0, "no callbacks fired")

	-- Save bookmark in IDLE
	fsm:dispatch("save_bm")
	assert_eq(log[1], "save_bm:IDLE", "save_bm in IDLE")
	clear()

	-- Freeze & unfreeze
	fsm:dispatch("freeze")
	check_state(fsm, "FROZEN", false, false, "IDLE->FROZEN")
	assert_eq(fsm:is_recording_allowed(), false, "no record in FROZEN")
	assert_eq(log[1], "enter_frozen:IDLE", "enter_frozen called")
	clear()
	fsm:dispatch("freeze")
	check_state(fsm, "IDLE", false, false, "FROZEN->IDLE")
	assert_eq(log[1], "exit_frozen:true:IDLE", "exit_frozen restores to idle")
	clear()

	-- Slowmo & exit
	fsm:dispatch("slowmo")
	check_state(fsm, "SLOWMO", false, false, "IDLE->SLOWMO")
	assert_true(fsm:is_recording_allowed(), "record allowed in SLOWMO")
	assert_eq(log[1], "enter_slowmo:IDLE", "enter_slowmo called")
	clear()
	fsm:dispatch("slowmo")
	check_state(fsm, "IDLE", false, false, "SLOWMO->IDLE")
	assert_eq(log[1], "exit_slowmo:IDLE", "exit_slowmo called")
	clear()

	-- Rewind when allowed
	set_rw(true)
	fsm:dispatch("rewind_start")
	check_state(fsm, "REWINDING", false, false, "IDLE->REWINDING")
	assert_eq(fsm:is_recording_allowed(), false, "no record in REWINDING")
	clear()
	fsm:dispatch("rewind_end")
	check_state(fsm, "IDLE", false, false, "REWINDING->IDLE")
	assert_eq(log[1], "exit_rewind:IDLE", "exit_rewind target IDLE")
	clear()

	-- Restore bookmark instant vs streaming
	set_tp("instant")
	fsm:dispatch("restore_bm")
	check_state(fsm, "IDLE", false, false, "instant restore stays IDLE")
	assert_eq(log[1], "prepare_restore:IDLE", "prepare_restore called for instant")
	assert_eq(log[2], "enter_tp:IDLE", "enter_tp called for instant")
	clear()

	set_tp("streaming")
	fsm:dispatch("restore_bm")
	check_state(fsm, "TELEPORTING", false, false, "streaming restore -> TELEPORTING")
	assert_eq(fsm:is_recording_allowed(), false, "no record in TELEPORTING")
	fsm:dispatch("tp_done")
	check_state(fsm, "IDLE", false, false, "tp_done -> IDLE")
	assert_eq(log[1], "prepare_restore:IDLE", "prepare_restore called for streaming")
	assert_eq(log[2], "enter_tp:IDLE", "enter_tp called for streaming")
	assert_eq(log[3], "exit_tp:done", "exit_tp done")
end

local function test_frozen_row_and_precedence_chains()
	local fsm, log, clear = make_harness()

	-- Chain 1: SLOWMO -> FROZEN -> unfreeze -> SLOWMO
	fsm:dispatch("slowmo")
	check_state(fsm, "SLOWMO", false, false, "c1 slowmo")
	clear()
	fsm:dispatch("freeze")
	check_state(fsm, "FROZEN", false, true, "c1 freeze preserves resume_slowmo")
	assert_eq(log[1], "suspend_slowmo:FROZEN", "c1 suspend_slowmo")
	assert_eq(log[2], "enter_frozen:SLOWMO", "c1 enter_frozen")
	clear()
	fsm:dispatch("freeze")
	check_state(fsm, "SLOWMO", false, false, "c1 unfreeze returns to SLOWMO")
	assert_eq(log[1], "reset_tc:FROZEN_TO_SLOWMO", "c1 reset_time_and_clock")
	assert_eq(log[2], "exit_frozen:false:SLOWMO", "c1 exit_frozen no idle restore")
	assert_eq(log[3], "enter_slowmo:FROZEN", "c1 re-enter slowmo")
	clear()
	fsm:dispatch("slowmo")
	check_state(fsm, "IDLE", false, false, "c1 exit slowmo -> IDLE")

	-- Chain 2: SLOWMO -> FROZEN -> REWIND -> release -> FROZEN -> unfreeze -> SLOWMO
	clear()
	fsm:dispatch("slowmo")
	fsm:dispatch("freeze")
	check_state(fsm, "FROZEN", false, true, "c2 frozen with rs=true")
	fsm:dispatch("rewind_start")
	check_state(fsm, "REWINDING", true, true, "c2 rewinding keeps both rf=true, rs=true!")
	clear()
	fsm:dispatch("rewind_end")
	check_state(fsm, "FROZEN", false, true, "c2 rewind_end returns FROZEN, preserves rs=true!")
	assert_eq(log[1], "exit_rewind:FROZEN", "c2 exit_rewind target FROZEN")
	clear()
	fsm:dispatch("freeze")
	check_state(fsm, "SLOWMO", false, false, "c2 subsequent unfreeze returns SLOWMO!")
	assert_eq(log[1], "reset_tc:FROZEN_TO_SLOWMO", "c2 reset_tc")
	assert_eq(log[2], "exit_frozen:false:SLOWMO", "c2 exit_frozen(false)")
	assert_eq(log[3], "enter_slowmo:FROZEN", "c2 enter_slowmo")

	-- FROZEN + slowmo directly
	fsm:dispatch("freeze")
	clear()
	fsm:dispatch("slowmo")
	check_state(fsm, "SLOWMO", false, false, "FROZEN + slowmo -> SLOWMO")
	assert_eq(log[1], "reset_tc:FROZEN_TO_SLOWMO", "FROZEN+slowmo reset_tc")
	assert_eq(log[2], "exit_frozen:false:SLOWMO", "FROZEN+slowmo exit_frozen(false)")
	assert_eq(log[3], "enter_slowmo:FROZEN", "FROZEN+slowmo enter_slowmo")

	-- FROZEN + save_bm keeps FROZEN
	fsm:dispatch("freeze")
	clear()
	fsm:dispatch("save_bm")
	check_state(fsm, "FROZEN", false, true, "FROZEN + save_bm stays FROZEN")
	assert_eq(log[1], "save_bm:FROZEN", "save_bm called in FROZEN")

	-- FROZEN + restore_bm clears resume_frozen and preserves resume_slowmo (Req 1)
	clear()
	fsm:dispatch("restore_bm")
	check_state(fsm, "TELEPORTING", false, true, "FROZEN + restore_bm preserves resume_slowmo")
	assert_eq(log[1], "prepare_restore:FROZEN", "prepare_restore called in FROZEN")
	assert_eq(log[2], "exit_frozen:false:TELEPORTING", "exit_frozen before teleport")
	assert_eq(log[3], "enter_tp:FROZEN", "enter_tp")
	clear()
	fsm:dispatch("tp_timeout")
	check_state(fsm, "SLOWMO", false, false, "tp_timeout -> SLOWMO when resume_slowmo was set")
	assert_eq(log[1], "exit_tp:timeout", "exit_tp timeout called")
	assert_eq(log[2], "enter_slowmo:TELEPORTING", "enter_slowmo after FROZEN restore timeout")
end

local function test_slowmo_and_rewind_toggles()
	local fsm, log, clear = make_harness()

	-- SLOWMO -> REWIND -> release -> SLOWMO
	fsm:dispatch("slowmo")
	clear()
	fsm:dispatch("rewind_start")
	check_state(fsm, "REWINDING", false, true, "SLOWMO->REWIND sets rs=true")
	assert_eq(log[1], "suspend_slowmo:REWINDING", "suspend_slowmo called")
	clear()
	fsm:dispatch("rewind_end")
	check_state(fsm, "SLOWMO", false, false, "REWIND->SLOWMO")
	assert_eq(log[1], "exit_rewind:SLOWMO", "exit_rewind SLOWMO")
	assert_eq(log[2], "reset_tc:REWIND_TO_SLOWMO", "reset_tc REWIND_TO_SLOWMO")
	assert_eq(log[3], "enter_slowmo:REWINDING", "enter_slowmo REWINDING")

	-- SLOWMO -> restore_bm preserves resume_slowmo and resumes SLOWMO on tp_done (Req 1)
	clear()
	fsm:dispatch("restore_bm")
	check_state(fsm, "TELEPORTING", false, true, "SLOWMO->TELEPORTING preserves resume_slowmo")
	assert_eq(log[1], "prepare_restore:SLOWMO", "prepare_restore called in SLOWMO")
	assert_eq(log[2], "suspend_slowmo:TELEPORTING", "suspend_slowmo called")
	assert_eq(log[3], "enter_tp:SLOWMO", "enter_tp called from SLOWMO")
	clear()
	fsm:dispatch("tp_done")
	check_state(fsm, "SLOWMO", false, false, "tp_done -> SLOWMO")
	assert_eq(log[1], "exit_tp:done", "exit_tp done called")
	assert_eq(log[2], "enter_slowmo:TELEPORTING", "enter_slowmo resumed on tp_done")

	-- Exit SLOWMO cleanly before testing REWIND toggles from IDLE
	fsm:dispatch("slowmo")
	check_state(fsm, "IDLE", false, false, "exit slowmo before REWIND toggle sequence")

	-- REWIND toggles: IDLE -> REWIND -> freeze(on) -> slowmo(on) -> save/restore ignored -> rewind_end -> FROZEN(rs=true) -> freeze -> SLOWMO
	fsm:dispatch("rewind_start")
	clear()
	fsm:dispatch("freeze")
	check_state(fsm, "REWINDING", true, false, "REWIND toggle rf on")
	fsm:dispatch("slowmo")
	check_state(fsm, "REWINDING", true, true, "REWIND toggle rs on")
	clear()
	fsm:dispatch("save_bm")
	fsm:dispatch("restore_bm")
	assert_eq(#log, 0, "save/restore debounced ignored during REWINDING")
	fsm:dispatch("rewind_end")
	check_state(fsm, "FROZEN", false, true, "precedence rf > rs on rewind_end")
	fsm:dispatch("freeze")
	check_state(fsm, "SLOWMO", false, false, "unfreeze after precedence -> SLOWMO")

	-- REWIND toggle off: SLOWMO -> REWIND(rs=true) -> slowmo(off) -> rewind_end -> IDLE
	fsm:dispatch("rewind_start")
	fsm:dispatch("slowmo")
	check_state(fsm, "REWINDING", false, false, "REWIND toggle rs off")
	fsm:dispatch("rewind_end")
	check_state(fsm, "IDLE", false, false, "rewind_end with both false -> IDLE")
end

local function test_teleport_ignores_and_timeout()
	local fsm, log, clear = make_harness()
	fsm:dispatch("slowmo")
	fsm:dispatch("freeze")
	fsm:dispatch("restore_bm")
	check_state(fsm, "TELEPORTING", false, true, "entered TELEPORTING preserving resume_slowmo")
	clear()
	local ignored = { "freeze", "slowmo", "rewind_start", "rewind_end", "save_bm", "restore_bm" }
	for _, ev in ipairs(ignored) do
		local ch, st = fsm:dispatch(ev)
		assert_eq(ch, false, "TELEPORTING ignores " .. ev)
		assert_eq(st, "TELEPORTING", "stays TELEPORTING on " .. ev)
	end
	assert_eq(#log, 0, "zero callbacks on ignored TELEPORTING events")
	fsm:dispatch("tp_timeout")
	check_state(fsm, "SLOWMO", false, false, "tp_timeout resumes SLOWMO when resume_slowmo was set")
	assert_eq(log[1], "exit_tp:timeout", "exit_tp timeout called")
	assert_eq(log[2], "enter_slowmo:TELEPORTING", "enter_slowmo called on timeout")
end

local function test_panic_and_external_from_every_state()
	local states = { "IDLE", "FROZEN", "SLOWMO", "REWINDING", "TELEPORTING" }
	local triggers = { "panic", "external" }
	for _, target in ipairs(states) do
		for _, trig in ipairs(triggers) do
			local fsm, log, clear = make_harness()
			if target == "FROZEN" then
				fsm:dispatch("slowmo")
				fsm:dispatch("freeze")
			elseif target == "SLOWMO" then
				fsm:dispatch("slowmo")
			elseif target == "REWINDING" then
				fsm:dispatch("slowmo")
				fsm:dispatch("freeze")
				fsm:dispatch("rewind_start")
			elseif target == "TELEPORTING" then
				fsm:dispatch("restore_bm")
			end
			assert_eq(fsm:get_state(), target, "reached state " .. target)
			clear()
			fsm:dispatch(trig, "dead")
			check_state(fsm, "IDLE", false, false, target .. "+" .. trig)
			assert_eq(log[1], "cleanup:" .. trig .. ":" .. target, "cleanup called for " .. target .. "+" .. trig)
			assert_eq(log[2], "notify:" .. trig .. ":dead", "notify called for " .. target .. "+" .. trig)
		end
	end
end

local function test_restore_rollback_instant_and_defect26()
	-- 1. prepare_restore returning false / "error" leaves IDLE, FROZEN, SLOWMO untouched
	for _, fail_ret in ipairs({ false, "error" }) do
		local fsm, log, clear = make_harness({ prepare_restore = fail_ret })
		local tc0 = fsm:get_transition_count()
		local ch, st = fsm:dispatch("restore_bm")
		assert_eq(ch, false, "IDLE prepare_restore fail changed=false")
		assert_eq(st, "IDLE", "IDLE prepare_restore fail stays IDLE")
		assert_eq(fsm:get_transition_count(), tc0, "IDLE prepare_restore no transition")
		assert_eq(#log, 1, "IDLE prepare_restore only called prepare_restore")

		local fsm_f, log_f, clear_f = make_harness({ prepare_restore = fail_ret })
		fsm_f:dispatch("slowmo")
		fsm_f:dispatch("freeze")
		clear_f()
		local tcf = fsm_f:get_transition_count()
		ch, st = fsm_f:dispatch("restore_bm")
		assert_eq(ch, false, "FROZEN prepare_restore fail changed=false")
		assert_eq(st, "FROZEN", "FROZEN prepare_restore fail stays FROZEN")
		check_state(fsm_f, "FROZEN", false, true, "FROZEN prepare_restore preserves flags")
		assert_eq(fsm_f:get_transition_count(), tcf, "FROZEN prepare_restore no transition")
		assert_eq(#log_f, 1, "FROZEN prepare_restore skips exit_frozen/enter_tp")

		local fsm_s, log_s, clear_s = make_harness({ prepare_restore = fail_ret })
		fsm_s:dispatch("slowmo")
		clear_s()
		local tcs = fsm_s:get_transition_count()
		ch, st = fsm_s:dispatch("restore_bm")
		assert_eq(ch, false, "SLOWMO prepare_restore fail changed=false")
		assert_eq(st, "SLOWMO", "SLOWMO prepare_restore fail stays SLOWMO")
		check_state(fsm_s, "SLOWMO", false, false, "SLOWMO prepare_restore preserves flags")
		assert_eq(fsm_s:get_transition_count(), tcs, "SLOWMO prepare_restore no transition")
		assert_eq(#log_s, 1, "SLOWMO prepare_restore skips suspend_slowmo/enter_tp")
	end

	-- 2. enter_teleport returning false / "error" rolls back IDLE, FROZEN, SLOWMO intact
	for _, err_ret in ipairs({ false, "error" }) do
		local fsm_i, log_i, clear_i = make_harness({ tp_return = err_ret })
		local tci = fsm_i:get_transition_count()
		local ch, st = fsm_i:dispatch("restore_bm")
		assert_eq(ch, false, "IDLE enter_tp err changed=false")
		assert_eq(st, "IDLE", "IDLE enter_tp err stays IDLE")
		assert_eq(fsm_i:get_transition_count(), tci, "IDLE enter_tp err no transition")
		assert_eq(log_i[2], "enter_tp:IDLE", "IDLE enter_tp attempted")
		clear_i()

		local fsm_f, log_f, clear_f = make_harness({ tp_return = err_ret })
		fsm_f:dispatch("slowmo")
		fsm_f:dispatch("freeze")
		clear_f()
		local tcf = fsm_f:get_transition_count()
		ch, st = fsm_f:dispatch("restore_bm")
		assert_eq(ch, false, "FROZEN enter_tp err changed=false")
		assert_eq(st, "FROZEN", "FROZEN enter_tp err stays FROZEN")
		check_state(fsm_f, "FROZEN", false, true, "FROZEN enter_tp err preserves resume_slowmo")
		assert_eq(fsm_f:get_transition_count(), tcf, "FROZEN enter_tp err no transition")
		assert_eq(log_f[2], "exit_frozen:false:TELEPORTING", "FROZEN exit_frozen called before tp")
		assert_eq(log_f[3], "enter_tp:FROZEN", "FROZEN enter_tp attempted")
		assert_eq(log_f[4], "enter_frozen:TELEPORTING_ABORT", "FROZEN re-entered on abort")

		local fsm_s, log_s, clear_s = make_harness({ tp_return = err_ret })
		fsm_s:dispatch("slowmo")
		clear_s()
		local tcs = fsm_s:get_transition_count()
		ch, st = fsm_s:dispatch("restore_bm")
		assert_eq(ch, false, "SLOWMO enter_tp err changed=false")
		assert_eq(st, "SLOWMO", "SLOWMO enter_tp err stays SLOWMO")
		check_state(fsm_s, "SLOWMO", false, false, "SLOWMO enter_tp err preserves flags")
		assert_eq(fsm_s:get_transition_count(), tcs, "SLOWMO enter_tp err no transition")
		assert_eq(log_s[2], "suspend_slowmo:TELEPORTING", "SLOWMO suspend_slowmo before tp")
		assert_eq(log_s[3], "enter_tp:SLOWMO", "SLOWMO enter_tp attempted")
		assert_eq(log_s[4], "enter_slowmo:TELEPORTING_ABORT", "SLOWMO re-entered on abort")
	end

	-- 3. instant restore from SLOWMO stays SLOWMO; instant from FROZEN respects resume_slowmo
	do
		local fsm, log, clear = make_harness({ tp_return = "instant" })
		fsm:dispatch("slowmo")
		clear()
		local ch, st = fsm:dispatch("restore_bm")
		assert_eq(ch, false, "SLOWMO instant restore net state unchanged")
		assert_eq(st, "SLOWMO", "SLOWMO instant restore stays SLOWMO")
		check_state(fsm, "SLOWMO", false, false, "SLOWMO instant clears rs after resuming")
		assert_eq(log[2], "suspend_slowmo:TELEPORTING", "SLOWMO instant suspended")
		assert_eq(log[3], "enter_tp:SLOWMO", "SLOWMO instant enter_tp")
		assert_eq(log[4], "enter_slowmo:TELEPORTING", "SLOWMO instant resumed")

		-- FROZEN (rs=true) instant -> SLOWMO
		clear()
		fsm:dispatch("freeze")
		clear()
		ch, st = fsm:dispatch("restore_bm")
		assert_eq(ch, true, "FROZEN(rs=true) instant changed state")
		assert_eq(st, "SLOWMO", "FROZEN(rs=true) instant -> SLOWMO")
		check_state(fsm, "SLOWMO", false, false, "FROZEN(rs=true) instant flags cleared")
		assert_eq(log[2], "exit_frozen:false:TELEPORTING", "FROZEN(rs=true) instant exit_frozen")
		assert_eq(log[3], "enter_tp:FROZEN", "FROZEN(rs=true) instant enter_tp")
		assert_eq(log[4], "reset_tc:FROZEN_TO_SLOWMO", "FROZEN(rs=true) instant reset_tc")
		assert_eq(log[5], "enter_slowmo:TELEPORTING", "FROZEN(rs=true) instant enter_slowmo")

		-- FROZEN (rs=false) instant -> IDLE
		fsm:dispatch("slowmo")
		fsm:dispatch("freeze")
		clear()
		ch, st = fsm:dispatch("restore_bm")
		assert_eq(ch, true, "FROZEN(rs=false) instant changed state")
		assert_eq(st, "IDLE", "FROZEN(rs=false) instant -> IDLE")
		check_state(fsm, "IDLE", false, false, "FROZEN(rs=false) instant flags")
	end

	-- 4. FROZEN (rs=false) streaming -> IDLE; SLOWMO streaming -> tp_timeout -> SLOWMO
	do
		local fsm, log, clear = make_harness({ tp_return = "streaming" })
		fsm:dispatch("freeze")
		clear()
		fsm:dispatch("restore_bm")
		check_state(fsm, "TELEPORTING", false, false, "FROZEN(rs=false) streaming no rs")
		fsm:dispatch("tp_done")
		check_state(fsm, "IDLE", false, false, "FROZEN(rs=false) tp_done -> IDLE")

		fsm:dispatch("slowmo")
		clear()
		fsm:dispatch("restore_bm")
		check_state(fsm, "TELEPORTING", false, true, "SLOWMO streaming sets rs=true")
		clear()
		fsm:dispatch("tp_timeout")
		check_state(fsm, "SLOWMO", false, false, "SLOWMO tp_timeout resumes SLOWMO")
		assert_eq(log[1], "exit_tp:timeout", "SLOWMO tp_timeout exit_tp")
		assert_eq(log[2], "enter_slowmo:TELEPORTING", "SLOWMO tp_timeout enter_slowmo")
	end

	-- 5. Defect #26: dispatch returns live self.state when callback calls reset_to_idle()
	do
		local fsm_ref: any = nil
		fsm_ref = FsmMod.new({
			can_rewind = function() return true end,
			enter_frozen = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		local ch, st = fsm_ref:dispatch("freeze")
		assert_eq(ch, false, "IDLE->freeze reset returns changed=false")
		assert_eq(st, "IDLE", "IDLE->freeze reset returns live IDLE")

		fsm_ref = FsmMod.new({
			enter_frozen = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		fsm_ref:dispatch("slowmo")
		ch, st = fsm_ref:dispatch("freeze")
		assert_eq(ch, true, "SLOWMO->freeze reset returns changed=true")
		assert_eq(st, "IDLE", "SLOWMO->freeze reset returns live IDLE")

		fsm_ref = FsmMod.new({
			enter_slowmo = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		ch, st = fsm_ref:dispatch("slowmo")
		assert_eq(ch, false, "IDLE->slowmo reset returns changed=false")
		assert_eq(st, "IDLE", "IDLE->slowmo reset returns live IDLE")

		fsm_ref = FsmMod.new({
			can_rewind = function() return true end,
			enter_rewind = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		ch, st = fsm_ref:dispatch("rewind_start")
		assert_eq(ch, false, "IDLE->rewind reset returns changed=false")
		assert_eq(st, "IDLE", "IDLE->rewind reset returns live IDLE")

		fsm_ref = FsmMod.new({
			save_bookmark = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		fsm_ref:dispatch("freeze")
		ch, st = fsm_ref:dispatch("save_bm")
		assert_eq(ch, true, "FROZEN+save_bm reset returns changed=true")
		assert_eq(st, "IDLE", "FROZEN+save_bm reset returns live IDLE")

		fsm_ref = FsmMod.new({
			enter_teleport = function() return "streaming" end,
			exit_teleport = function() fsm_ref:reset_to_idle("cb_err") end,
		})
		fsm_ref:dispatch("slowmo")
		fsm_ref:dispatch("restore_bm")
		ch, st = fsm_ref:dispatch("tp_done")
		assert_eq(ch, true, "TELEPORTING->tp_done reset returns changed=true")
		assert_eq(st, "IDLE", "TELEPORTING->tp_done reset returns live IDLE (not SLOWMO)")

		fsm_ref = FsmMod.new({
			can_rewind = function() return true end,
			enter_slowmo = function(from)
				if from == "REWINDING" then fsm_ref:reset_to_idle("cb_err") end
			end,
		})
		fsm_ref:dispatch("slowmo")
		fsm_ref:dispatch("rewind_start")
		ch, st = fsm_ref:dispatch("rewind_end")
		assert_eq(ch, true, "REWINDING->rewind_end reset returns changed=true")
		assert_eq(st, "IDLE", "REWINDING->rewind_end reset returns live IDLE (not SLOWMO)")
	end
end

local function test_enter_rewind_rollback()
	for _, fail_ret in ipairs({ false, "error" }) do
		-- IDLE: failed enter_rewind stays IDLE without bumping transition_count
		local log_i = {}
		local fsm_i = FsmMod.new({
			can_rewind = function() return true end,
			enter_rewind = function(from)
				table.insert(log_i, "enter_rewind:" .. from)
				return fail_ret
			end,
			force_cleanup = function(ev) table.insert(log_i, "cleanup:" .. tostring(ev)) end,
		})
		local ch, st = fsm_i:dispatch("rewind_start")
		assert_eq(ch, false, "IDLE enter_rewind fail changed=false")
		assert_eq(st, "IDLE", "IDLE enter_rewind fail stays IDLE")
		assert_eq(fsm_i:get_transition_count(), 0, "IDLE enter_rewind fail no transition")
		assert_eq(#log_i, 1, "IDLE enter_rewind fail did not call force_cleanup")

		-- FROZEN (with resume_slowmo=true): failed enter_rewind stays FROZEN & preserves resume_slowmo!
		local log_f = {}
		local fsm_f = FsmMod.new({
			can_rewind = function() return true end,
			enter_rewind = function(from)
				table.insert(log_f, "enter_rewind:" .. from)
				return fail_ret
			end,
			exit_frozen = function() table.insert(log_f, "exit_frozen") end,
			force_cleanup = function(ev) table.insert(log_f, "cleanup:" .. tostring(ev)) end,
		})
		fsm_f:dispatch("slowmo")
		fsm_f:dispatch("freeze")
		local tc_f = fsm_f:get_transition_count()
		ch, st = fsm_f:dispatch("rewind_start")
		assert_eq(ch, false, "FROZEN enter_rewind fail changed=false")
		assert_eq(st, "FROZEN", "FROZEN enter_rewind fail stays FROZEN")
		check_state(fsm_f, "FROZEN", false, true, "FROZEN enter_rewind fail preserves flags")
		assert_eq(fsm_f:get_transition_count(), tc_f, "FROZEN enter_rewind fail no transition")
		assert_eq(#log_f, 1, "FROZEN enter_rewind fail never tore down Time Stop")

		-- SLOWMO: failed enter_rewind rolls back to SLOWMO and resumes slowmo via REWINDING_ABORT
		local log_s = {}
		local fsm_s = FsmMod.new({
			can_rewind = function() return true end,
			suspend_slowmo = function(to) table.insert(log_s, "suspend:" .. tostring(to)) end,
			enter_rewind = function(from)
				table.insert(log_s, "enter_rewind:" .. from)
				return fail_ret
			end,
			enter_slowmo = function(from) table.insert(log_s, "enter_slowmo:" .. tostring(from)) end,
			force_cleanup = function(ev) table.insert(log_s, "cleanup:" .. tostring(ev)) end,
		})
		fsm_s:dispatch("slowmo")
		table.clear(log_s)
		local tc_s = fsm_s:get_transition_count()
		ch, st = fsm_s:dispatch("rewind_start")
		assert_eq(ch, false, "SLOWMO enter_rewind fail changed=false")
		assert_eq(st, "SLOWMO", "SLOWMO enter_rewind fail stays SLOWMO")
		check_state(fsm_s, "SLOWMO", false, false, "SLOWMO enter_rewind fail preserves flags")
		assert_eq(fsm_s:get_transition_count(), tc_s, "SLOWMO enter_rewind fail no transition")
		assert_eq(log_s[1], "suspend:REWINDING", "SLOWMO enter_rewind suspend called")
		assert_eq(log_s[2], "enter_rewind:SLOWMO", "SLOWMO enter_rewind attempted")
		assert_eq(log_s[3], "enter_slowmo:REWINDING_ABORT", "SLOWMO enter_rewind resumed on abort")
		assert_eq(#log_s, 3, "SLOWMO enter_rewind fail never called force_cleanup")
	end
end

local function test_config_defaults_and_offline_storage()
	local cfg = ConfigMod.reset_defaults()
	assert_eq(cfg.key_freeze, 0x5A, "Z")
	assert_eq(cfg.key_slowmo, 0x12, "Alt")
	assert_eq(cfg.key_rewind, 0x54, "T")
	assert_eq(cfg.key_speed_down, 0xBD, "Minus")
	assert_eq(cfg.key_speed_up, 0xBB, "Equals")
	assert_eq(cfg.key_bm_save, 0x24, "HOME")
	assert_eq(cfg.key_bm_restore, 0x23, "END")
	assert_eq(cfg.key_panic, 0x2E, "DELETE")
	assert_eq(cfg.key_shift, 0x10, "SHIFT")
	assert_eq(cfg.slowmo_backend, "timescale", "default backend is timescale")
	assert_eq(cfg.ts_backend, "splitclock", "default ts_backend is splitclock")
	assert_eq(cfg.ts_auto_fallback, true, "default ts_auto_fallback is true")
	assert_eq(cfg.ts_mask, 15, "default ts_mask is 15 (0x0F)")
	assert_eq(cfg.ts_freeze_fc, false, "default ts_freeze_fc is false")
	assert_eq(cfg.world_max_entities, 48, "max 48 world entities default")
	assert_eq(cfg.probe_build_id, 1794606036, "build id")
	assert_eq(cfg.self_test_error_trigger, false, "error trigger off by default")

	-- Confirm zero collision with F1-F12 (0x70..0x7B), Insert (0x2D), ` (0xC0)
	local keys = {
		cfg.key_freeze,
		cfg.key_slowmo,
		cfg.key_rewind,
		cfg.key_speed_down,
		cfg.key_speed_up,
		cfg.key_bm_save,
		cfg.key_bm_restore,
		cfg.key_panic,
	}
	for _, k in ipairs(keys) do
		assert_true(k < 0x70 or k > 0x7B, "no F1-F12 collision")
		assert_true(k ~= 0x2D, "no Insert collision")
		assert_true(k ~= 0xC0, "no grave/` collision")
	end

	-- Offline load/save safety (vise is nil)
	local loaded = ConfigMod.load()
	assert_eq(loaded.key_freeze, 0x5A, "offline load returns defaults")
	assert_eq(ConfigMod.save(loaded), false, "offline save safely returns false")
	assert_eq(ConfigMod.get_probe_cache(), nil, "offline probe cache nil")
	assert_eq(ConfigMod.set_probe_cache({ ok = true }), false, "offline probe set false")

	-- Sanitization clamps hostile/invalid values (v2 config rules)
	local bad = ConfigMod.sanitize({
		slowmo_backend = "invalid",
		ts_backend = "invalid",
		ts_auto_fallback = "yes",
		ts_mask = 99,
		ts_freeze_fc = "yes",
		world_max_entities = 999,
		rewind_speed_idx = 42,
		bookmark_mode = "bogus",
		bookmark_timeout_s = 0.01,
		key_freeze = 0xC3,
	})
	assert_eq(bad.slowmo_backend, "timescale", "invalid backend clamped to timescale")
	assert_eq(bad.ts_backend, "splitclock", "invalid ts_backend fallback to splitclock")
	assert_eq(bad.ts_auto_fallback, true, "invalid ts_auto_fallback fallback to true")
	assert_eq(bad.ts_mask, 31, "ts_mask clamped max 31")
	assert_eq(bad.ts_freeze_fc, false, "invalid ts_freeze_fc fallback to false")
	local hs_cfg = ConfigMod.sanitize({ ts_backend = "hardstop", ts_auto_fallback = false, ts_mask = 31, ts_freeze_fc = true })
	assert_eq(hs_cfg.ts_backend, "hardstop", "ts_backend=hardstop accepted")
	assert_eq(hs_cfg.ts_auto_fallback, false, "ts_auto_fallback=false accepted")
	assert_eq(hs_cfg.ts_mask, 31, "ts_mask=31 accepted")
	assert_eq(hs_cfg.ts_freeze_fc, true, "ts_freeze_fc=true accepted")
	assert_eq(ConfigMod.sanitize({ ts_mask = 0 }).ts_mask, 1, "ts_mask clamped min 1")
	assert_eq(bad.world_max_entities, 64, "world_max_entities clamped to 64")
	assert_eq(bad.rewind_speed_idx, 4, "rewind_speed_idx clamped to len")
	assert_eq(bad.bookmark_mode, "kinetic", "invalid bookmark_mode fallback matches preserve_velocity=true")
	assert_eq(bad.bookmark_timeout_s, 1.0, "timeout clamped min 1.0")
	assert_eq(bad.key_freeze, 0x5A, "pad VK leak 0xC3 rejected to default")
	local unbound = ConfigMod.sanitize({ key_freeze = 0 })
	assert_eq(unbound.key_freeze, 0, "optional key_freeze=0 allowed as unbound")
end

test_idle_row()
test_frozen_row_and_precedence_chains()
test_slowmo_and_rewind_toggles()
test_teleport_ignores_and_timeout()
test_panic_and_external_from_every_state()
test_restore_rollback_instant_and_defect26()
test_enter_rewind_rollback()
test_config_defaults_and_offline_storage()

print(string.format("test_fsm PASS (%d assertions passed, %d failed)", passed, failed))
