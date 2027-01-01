--!nonstrict
-- rewindvi_keys.luau — Pure Luau Win32 VK <-> name mapping, gamepad button/combo helpers,
-- capture filtering (skips ViceLuau's 0xC3..0xD2 pad VK leak), and bind conflict detection.
-- Zero vise dependency; safe to require offline in tools\bin\luau.exe.

local M = {}

M.MAX_PAD_COMBO = 3
M.ALT_TAP_MAX_S = 0.35
M.KB_MOD_SHIFT = 1
M.KB_MOD_CTRL = 2
M.KB_MOD_ALT = 4

-- Keys that cancel an Alt tap-release toggle (OS shortcuts, VODKA Alt+U/O, fullscreen Alt+Enter, F1..F12).
M.ALT_CHORD_VKS = {
	0x09, -- Tab (Alt+Tab)
	0x0D, -- Enter (Alt+Enter fullscreen)
	0x1B, -- Escape (Alt+Esc)
	0x20, -- Space (Alt+Space window menu)
	0x4F, -- O (VODKA/Drug Alt+O)
	0x55, -- U (VODKA Alt+U)
	0x5B, 0x5C, -- LWin / RWin
	0x10, 0xA0, 0xA1, -- Shift / LShift / RShift
	0x11, 0xA2, 0xA3, -- Ctrl / LCtrl / RCtrl
	0x70, 0x71, 0x72, 0x73, 0x74, 0x75, -- F1..F6 (includes Alt+F4)
	0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, -- F7..F12
}

-- Canonical ordered keyboard bind actions matching RewindVI.ini [Keybinds] and config v2.
M.KEY_ACTIONS = {
	{ action = "menu", cfg_key = "key_menu", ini_key = "menu", scope = "GLOBAL" },
	{ action = "freeze", cfg_key = "key_freeze", ini_key = "freeze", scope = "GAMEPLAY" },
	{ action = "slowmo", cfg_key = "key_slowmo", ini_key = "slowmo", scope = "GAMEPLAY" },
	{ action = "slowmo_down", cfg_key = "key_slowmo_down", ini_key = "slowmo_down", scope = "SLOWMO" },
	{ action = "slowmo_up", cfg_key = "key_slowmo_up", ini_key = "slowmo_up", scope = "SLOWMO" },
	{ action = "rewind", cfg_key = "key_rewind", ini_key = "rewind", scope = "GAMEPLAY" },
	{ action = "rewind_down", cfg_key = "key_speed_down", ini_key = "rewind_down", scope = "REWINDING" },
	{ action = "rewind_up", cfg_key = "key_speed_up", ini_key = "rewind_up", scope = "REWINDING" },
	{ action = "bm_save", cfg_key = "key_bm_save", ini_key = "bm_save", scope = "GAMEPLAY" },
	{ action = "bm_restore", cfg_key = "key_bm_restore", ini_key = "bm_restore", scope = "GAMEPLAY" },
	{ action = "vel_toggle", cfg_key = "key_vel_toggle", ini_key = "vel_toggle", scope = "GAMEPLAY" },
	{ action = "dev_hud", cfg_key = "key_dev_hud", ini_key = "dev_hud", scope = "GAMEPLAY" },
	{ action = "panic", cfg_key = "key_panic", ini_key = "panic", scope = "GLOBAL" },
	{ action = "shift", cfg_key = "key_shift", ini_key = "shift", scope = "GAMEPLAY" },
}

-- Canonical ordered gamepad bind actions matching RewindVI.ini [Gamepad] and config v2.
M.PAD_ACTIONS = {
	{ action = "menu", cfg_key = "pad_menu", ini_key = "menu", scope = "GLOBAL" },
	{ action = "freeze", cfg_key = "pad_freeze", ini_key = "freeze", scope = "GAMEPLAY" },
	{ action = "slowmo", cfg_key = "pad_slowmo", ini_key = "slowmo", scope = "GAMEPLAY" },
	{ action = "slowmo_down", cfg_key = "pad_slowmo_down", ini_key = "slowmo_down", scope = "SLOWMO" },
	{ action = "slowmo_up", cfg_key = "pad_slowmo_up", ini_key = "slowmo_up", scope = "SLOWMO" },
	{ action = "rewind", cfg_key = "pad_rewind", ini_key = "rewind", scope = "GAMEPLAY" },
	{ action = "rewind_down", cfg_key = "pad_speed_down", ini_key = "rewind_down", scope = "REWINDING" },
	{ action = "rewind_up", cfg_key = "pad_speed_up", ini_key = "rewind_up", scope = "REWINDING" },
	{ action = "bm_save", cfg_key = "pad_bm_save", ini_key = "bm_save", scope = "GAMEPLAY" },
	{ action = "bm_restore", cfg_key = "pad_bm_restore", ini_key = "bm_restore", scope = "GAMEPLAY" },
	{ action = "vel_toggle", cfg_key = "pad_vel_toggle", ini_key = "vel_toggle", scope = "GAMEPLAY" },
	{ action = "dev_hud", cfg_key = "pad_dev_hud", ini_key = "dev_hud", scope = "GAMEPLAY" },
	{ action = "panic", cfg_key = "pad_panic", ini_key = "panic", scope = "GLOBAL" },
}

-- Exact 16 gamepad buttons exposed by ViceLuau (_luauhost_ref.cpp:643-647).
M.PAD_BUTTONS = {
	"A", "B", "X", "Y",
	"LB", "RB", "LT", "RT",
	"LS", "RS", "BACK", "START",
	"UP", "DOWN", "LEFT", "RIGHT",
}

M.PAD_MODIFIERS = { "LB", "RB", "LT", "RT" }

local PAD_MODIFIER_SET: { [string]: boolean } = {
	LB = true,
	RB = true,
	LT = true,
	RT = true,
}

-- Canonical Win32 VK -> display name table.
local VK_TO_NAME: { [number]: string } = {
	[0x00] = "None",
	[0x08] = "Backspace",
	[0x09] = "Tab",
	[0x0D] = "Enter",
	[0x10] = "Shift",
	[0x11] = "Ctrl",
	[0x12] = "Alt",
	[0x13] = "Pause",
	[0x14] = "CapsLock",
	[0x1B] = "Escape",
	[0x20] = "Space",
	[0x21] = "PageUp",
	[0x22] = "PageDown",
	[0x23] = "End",
	[0x24] = "Home",
	[0x25] = "Left",
	[0x26] = "Up",
	[0x27] = "Right",
	[0x28] = "Down",
	[0x2C] = "PrintScreen",
	[0x2D] = "Insert",
	[0x2E] = "Delete",

	-- Numpad
	[0x60] = "Numpad0",
	[0x61] = "Numpad1",
	[0x62] = "Numpad2",
	[0x63] = "Numpad3",
	[0x64] = "Numpad4",
	[0x65] = "Numpad5",
	[0x66] = "Numpad6",
	[0x67] = "Numpad7",
	[0x68] = "Numpad8",
	[0x69] = "Numpad9",
	[0x6A] = "NumpadMul",
	[0x6B] = "NumpadAdd",
	[0x6D] = "NumpadSub",
	[0x6F] = "NumpadDiv",

	-- Lock / OEM punctuation (US layout)
	[0x91] = "ScrollLock",
	[0xBA] = "Semicolon",
	[0xBB] = "Equals",
	[0xBC] = "Comma",
	[0xBD] = "Minus",
	[0xBE] = "Period",
	[0xBF] = "Slash",
	[0xC0] = "Grave",
	[0xDB] = "LBracket",
	[0xDC] = "Backslash",
	[0xDD] = "RBracket",
	[0xDE] = "Apostrophe",
}

-- Digits 0-9 (0x30..0x39)
for i = 0, 9 do
	VK_TO_NAME[0x30 + i] = tostring(i)
end

-- Letters A-Z (0x41..0x5A)
for i = 0, 25 do
	VK_TO_NAME[0x41 + i] = string.char(65 + i)
end

-- Function keys F1-F24 (0x70..0x87; VICEMENU.md recommends F13-F24 as free keys)
for i = 1, 24 do
	VK_TO_NAME[0x6F + i] = "F" .. tostring(i)
end

-- Lowercase name/alias -> VK map.
local NAME_TO_VK: { [string]: number } = {}
for vk, name in pairs(VK_TO_NAME) do
	NAME_TO_VK[string.lower(name)] = vk
end

local VK_ALIASES: { [string]: number } = {
	unbound = 0x00,
	bs = 0x08,
	back = 0x08,
	["return"] = 0x0D,
	lshift = 0x10,
	rshift = 0x10,
	leftshift = 0x10,
	rightshift = 0x10,
	control = 0x11,
	lctrl = 0x11,
	rctrl = 0x11,
	leftctrl = 0x11,
	rightctrl = 0x11,
	lcontrol = 0x11,
	rcontrol = 0x11,
	menu = 0x12,
	lalt = 0x12,
	ralt = 0x12,
	leftalt = 0x12,
	rightalt = 0x12,
	lmenu = 0x12,
	rmenu = 0x12,
	["break"] = 0x13,
	caps = 0x14,
	capital = 0x14,
	esc = 0x1B,
	spacebar = 0x20,
	pgup = 0x21,
	prior = 0x21,
	page_up = 0x21,
	pgdn = 0x22,
	pgdown = 0x22,
	next = 0x22,
	page_down = 0x22,
	leftarrow = 0x25,
	arrowleft = 0x25,
	uparrow = 0x26,
	arrowup = 0x26,
	rightarrow = 0x27,
	arrowright = 0x27,
	downarrow = 0x28,
	arrowdown = 0x28,
	prtsc = 0x2C,
	prtscn = 0x2C,
	print = 0x2C,
	snapshot = 0x2C,
	ins = 0x2D,
	del = 0x2E,
	nummul = 0x6A,
	numstar = 0x6A,
	multiply = 0x6A,
	numpadmultiply = 0x6A,
	numadd = 0x6B,
	numplus = 0x6B,
	numpadplus = 0x6B,
	add = 0x6B,
	numsub = 0x6D,
	numminus = 0x6D,
	numpadminus = 0x6D,
	subtract = 0x6D,
	numpadsubtract = 0x6D,
	numdiv = 0x6F,
	numslash = 0x6F,
	divide = 0x6F,
	numpaddivide = 0x6F,
	scroll = 0x91,
	[";"] = 0xBA,
	oem1 = 0xBA,
	["="] = 0xBB,
	equal = 0xBB,
	plus = 0xBB,
	oem_plus = 0xBB,
	[","] = 0xBC,
	["-"] = 0xBD,
	hyphen = 0xBD,
	underscore = 0xBD,
	["."] = 0xBE,
	dot = 0xBE,
	["/"] = 0xBF,
	forwardslash = 0xBF,
	oem2 = 0xBF,
	tilde = 0xC0,
	backtick = 0xC0,
	["`"] = 0xC0,
	["~"] = 0xC0,
	oem3 = 0xC0,
	["["] = 0xDB,
	leftbracket = 0xDB,
	openbracket = 0xDB,
	oem4 = 0xDB,
	["\\"] = 0xDC,
	pipe = 0xDC,
	oem5 = 0xDC,
	["]"] = 0xDD,
	rightbracket = 0xDD,
	closebracket = 0xDD,
	oem6 = 0xDD,
	["'"] = 0xDE,
	quote = 0xDE,
	singlequote = 0xDE,
	oem7 = 0xDE,
}
for i = 0, 9 do
	local vk = 0x60 + i
	local s = tostring(i)
	VK_ALIASES["num" .. s] = vk
	VK_ALIASES["kp" .. s] = vk
	VK_ALIASES["numpad_" .. s] = vk
end
for alias, vk in pairs(VK_ALIASES) do
	NAME_TO_VK[alias] = vk
end

-- Canonical ordered key choices for ViceMenu VH_ITEM_CHOICE (0-based index matches C bridge!).
-- Excludes Escape (cancel), Win/Apps/IME, mouse, gamepad VK leak 0xC3..0xD2,
-- and ViceHook defaults Insert (0x2D reload) / Grave (0xC0 console).
M.VICEMENU_KEY_CHOICES = {
	{ vk = 0x00, name = "None" },
	{ vk = 0x41, name = "A" }, { vk = 0x42, name = "B" }, { vk = 0x43, name = "C" }, { vk = 0x44, name = "D" },
	{ vk = 0x45, name = "E" }, { vk = 0x46, name = "F" }, { vk = 0x47, name = "G" }, { vk = 0x48, name = "H" },
	{ vk = 0x49, name = "I" }, { vk = 0x4A, name = "J" }, { vk = 0x4B, name = "K" }, { vk = 0x4C, name = "L" },
	{ vk = 0x4D, name = "M" }, { vk = 0x4E, name = "N" }, { vk = 0x4F, name = "O" }, { vk = 0x50, name = "P" },
	{ vk = 0x51, name = "Q" }, { vk = 0x52, name = "R" }, { vk = 0x53, name = "S" }, { vk = 0x54, name = "T" },
	{ vk = 0x55, name = "U" }, { vk = 0x56, name = "V" }, { vk = 0x57, name = "W" }, { vk = 0x58, name = "X" },
	{ vk = 0x59, name = "Y" }, { vk = 0x5A, name = "Z" },
	{ vk = 0x30, name = "0" }, { vk = 0x31, name = "1" }, { vk = 0x32, name = "2" }, { vk = 0x33, name = "3" },
	{ vk = 0x34, name = "4" }, { vk = 0x35, name = "5" }, { vk = 0x36, name = "6" }, { vk = 0x37, name = "7" },
	{ vk = 0x38, name = "8" }, { vk = 0x39, name = "9" },
	{ vk = 0x70, name = "F1" }, { vk = 0x71, name = "F2" }, { vk = 0x72, name = "F3" }, { vk = 0x73, name = "F4" },
	{ vk = 0x74, name = "F5" }, { vk = 0x75, name = "F6" }, { vk = 0x76, name = "F7" }, { vk = 0x77, name = "F8" },
	{ vk = 0x78, name = "F9" }, { vk = 0x79, name = "F10" }, { vk = 0x7A, name = "F11" }, { vk = 0x7B, name = "F12" },
	{ vk = 0x7C, name = "F13" }, { vk = 0x7D, name = "F14" }, { vk = 0x7E, name = "F15" }, { vk = 0x7F, name = "F16" },
	{ vk = 0x80, name = "F17" }, { vk = 0x81, name = "F18" }, { vk = 0x82, name = "F19" }, { vk = 0x83, name = "F20" },
	{ vk = 0x84, name = "F21" }, { vk = 0x85, name = "F22" }, { vk = 0x86, name = "F23" }, { vk = 0x87, name = "F24" },
	{ vk = 0x25, name = "Left" }, { vk = 0x26, name = "Up" }, { vk = 0x27, name = "Right" }, { vk = 0x28, name = "Down" },
	{ vk = 0x21, name = "PageUp" }, { vk = 0x22, name = "PageDown" }, { vk = 0x24, name = "Home" }, { vk = 0x23, name = "End" },
	{ vk = 0x2E, name = "Delete" }, { vk = 0x09, name = "Tab" }, { vk = 0x20, name = "Space" }, { vk = 0x0D, name = "Enter" },
	{ vk = 0x08, name = "Backspace" }, { vk = 0x10, name = "Shift" }, { vk = 0x11, name = "Ctrl" }, { vk = 0x12, name = "Alt" },
	{ vk = 0x13, name = "Pause" }, { vk = 0x14, name = "CapsLock" }, { vk = 0x91, name = "ScrollLock" }, { vk = 0x2C, name = "PrintScreen" },
	{ vk = 0xDB, name = "LBracket" }, { vk = 0xDC, name = "Backslash" }, { vk = 0xDD, name = "RBracket" },
	{ vk = 0xBA, name = "Semicolon" }, { vk = 0xDE, name = "Apostrophe" }, { vk = 0xBC, name = "Comma" },
	{ vk = 0xBE, name = "Period" }, { vk = 0xBF, name = "Slash" }, { vk = 0xBD, name = "Minus" }, { vk = 0xBB, name = "Equals" },
	{ vk = 0x60, name = "Numpad0" }, { vk = 0x61, name = "Numpad1" }, { vk = 0x62, name = "Numpad2" },
	{ vk = 0x63, name = "Numpad3" }, { vk = 0x64, name = "Numpad4" }, { vk = 0x65, name = "Numpad5" },
	{ vk = 0x66, name = "Numpad6" }, { vk = 0x67, name = "Numpad7" }, { vk = 0x68, name = "Numpad8" },
	{ vk = 0x69, name = "Numpad9" }, { vk = 0x6A, name = "NumpadMul" }, { vk = 0x6B, name = "NumpadAdd" },
	{ vk = 0x6D, name = "NumpadSub" }, { vk = 0x6F, name = "NumpadDiv" },
}

local VICEMENU_VK_TO_IDX: { [number]: number } = {}
for i = 1, #M.VICEMENU_KEY_CHOICES do
	VICEMENU_VK_TO_IDX[M.VICEMENU_KEY_CHOICES[i].vk] = i - 1
end

-- Map a normalized Win32 VK code to its 0-based ViceMenu choice index, or nil if unlisted.
function M.vk_to_choice_index(vk: any): number?
	local n = M.normalize_vk(vk)
	return VICEMENU_VK_TO_IDX[n]
end

-- Map a 0-based ViceMenu choice index to its Win32 VK code, or nil if out of range.
function M.choice_index_to_vk(idx: any): number?
	if type(idx) ~= "number" or idx ~= idx or idx == math.huge or idx == -math.huge then
		return nil
	end
	local i = math.floor(idx) + 1
	local entry = M.VICEMENU_KEY_CHOICES[i]
	if entry == nil then
		return nil
	end
	return entry.vk
end

-- Uppercase canonical + Xbox/PlayStation alias -> canonical gamepad button name.
local PAD_ALIAS_MAP: { [string]: string } = {
	A = "A", CROSS = "A",
	B = "B", CIRCLE = "B",
	X = "X", SQUARE = "X",
	Y = "Y", TRIANGLE = "Y",
	LB = "LB", L1 = "LB",
	RB = "RB", R1 = "RB",
	LT = "LT", L2 = "LT",
	RT = "RT", R2 = "RT",
	LS = "LS", L3 = "LS",
	RS = "RS", R3 = "RS",
	BACK = "BACK", SELECT = "BACK", SHARE = "BACK",
	START = "START", OPTIONS = "START", MENU = "START",
	UP = "UP", DPAD_UP = "UP", DPADUP = "UP",
	DOWN = "DOWN", DPAD_DOWN = "DOWN", DPADDOWN = "DOWN",
	LEFT = "LEFT", DPAD_LEFT = "LEFT", DPADLEFT = "LEFT",
	RIGHT = "RIGHT", DPAD_RIGHT = "RIGHT", DPADRIGHT = "RIGHT",
}

local function trim(s: string): string
	local res = string.match(s, "^%s*(.-)%s*$")
	return res or ""
end

local function is_finite_num(x: any): boolean
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

-- Normalize a Win32 virtual-key code. Collapses left/right modifiers to generic VK codes.
-- Returns 0 for invalid, non-numeric, or out-of-range values.
function M.normalize_vk(vk: any): number
	if not is_finite_num(vk) then
		return 0
	end
	local n = math.floor(vk)
	if n <= 0 or n > 254 then
		return 0
	end
	if n == 0xA0 or n == 0xA1 then
		return 0x10 -- VK_SHIFT
	elseif n == 0xA2 or n == 0xA3 then
		return 0x11 -- VK_CONTROL
	elseif n == 0xA4 or n == 0xA5 then
		return 0x12 -- VK_MENU (Alt)
	end
	return n
end

-- Convert a Win32 VK code to its canonical display name ("None" for 0/invalid).
function M.vk_to_name(vk: any): string
	local n = M.normalize_vk(vk)
	if n == 0 then
		return "None"
	end
	local name = VK_TO_NAME[n]
	if name ~= nil then
		return name
	end
	return string.format("0x%02X", n)
end

-- Parse a canonical key name, alias, or hex VK literal ("0x21") into a normalized VK code.
-- Returns 0 for "None"/"Unbound"/"0x00"; returns nil for unrecognized or out-of-range strings.
-- Note: "0" parses to 0x30 (digit key), NOT unbound 0.
function M.name_to_vk(name: any): number?
	if type(name) == "number" then
		if not is_finite_num(name) then
			return nil
		end
		local n = math.floor(name)
		if n == 0 then
			return 0
		end
		if n < 0 or n > 254 then
			return nil
		end
		return M.normalize_vk(n)
	end
	if type(name) ~= "string" then
		return nil
	end
	local trimmed = trim(name)
	if trimmed == "" then
		return nil
	end
	local lower = string.lower(trimmed)
	local mapped = NAME_TO_VK[lower]
	if mapped ~= nil then
		return mapped
	end
	local hex = string.match(lower, "^0x(%x+)$")
	if hex ~= nil then
		local n = tonumber(hex, 16)
		if n == nil or n < 0 or n > 254 then
			return nil
		end
		if n == 0 then
			return 0
		end
		return M.normalize_vk(n)
	end
	return nil
end

-- True iff a VK code is safe to capture from keyboard polling.
-- Skips 0, mouse 0x01..0x06, Esc 0x1B, Win 0x5B..0x5C, Apps 0x5D, IME 0xE5,
-- and ViceLuau's gamepad virtual keys 0xC3..0xD2 (_luauhost_ref.cpp:666-670).
function M.is_capturable_vk(vk: any): boolean
	local n = M.normalize_vk(vk)
	if n == 0 then
		return false
	end
	if n >= 0x01 and n <= 0x06 then
		return false -- mouse buttons / VK_CANCEL
	end
	if n == 0x1B then
		return false -- Escape cancels capture
	end
	if n == 0x5B or n == 0x5C or n == 0x5D then
		return false -- LWIN, RWIN, APPS
	end
	if n == 0xE5 then
		return false -- VK_PROCESSKEY (IME)
	end
	if n >= 0xC3 and n <= 0xD2 then
		return false -- VK_GAMEPAD_* mapped onto s.pressed by ViceLuau
	end
	return true
end

-- Normalize a single gamepad button name (accepts canonical 16 + Xbox/PS aliases).
function M.normalize_pad_button(name: any): string?
	if type(name) ~= "string" then
		return nil
	end
	local trimmed = trim(name)
	if trimmed == "" then
		return nil
	end
	return PAD_ALIAS_MAP[string.upper(trimmed)]
end

-- Parse a gamepad combo string ("RB+LEFT", "L1 + Dpad_Right", "None") or array into
-- a sanitized array of up to 3 distinct canonical button names.
-- Returns (combo, warning_or_err). Unknown tokens return ({}, err) so partial binds cannot arm.
-- More than 3 distinct valid buttons truncates to the first 3 and returns (combo, warning).
function M.parse_pad_combo(val: any): ({ string }, string?)
	if val == nil then
		return {}, nil
	end
	local tokens: { any } = {}
	if type(val) == "string" then
		local trimmed = trim(val)
		if trimmed == "" then
			return {}, nil
		end
		local lower = string.lower(trimmed)
		if lower == "none" or lower == "unbound" then
			return {}, nil
		end
		local pos = 1
		local len = #trimmed
		while true do
			local plus_idx = string.find(trimmed, "+", pos, true)
			local seg: string
			if plus_idx == nil then
				seg = trim(string.sub(trimmed, pos))
			else
				seg = trim(string.sub(trimmed, pos, plus_idx - 1))
			end
			if seg == "" then
				return {}, "malformed pad combo (empty token): " .. trimmed
			end
			tokens[#tokens + 1] = seg
			if plus_idx == nil or plus_idx > len then
				break
			end
			pos = plus_idx + 1
		end
	elseif type(val) == "table" then
		for i = 1, #val do
			tokens[#tokens + 1] = val[i]
		end
	else
		return {}, "pad combo must be string or table"
	end

	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	local truncated = false
	for i = 1, #tokens do
		local canon = M.normalize_pad_button(tokens[i])
		if canon == nil then
			return {}, "invalid pad button: " .. tostring(tokens[i])
		end
		if not seen[canon] then
			seen[canon] = true
			if #out >= M.MAX_PAD_COMBO then
				truncated = true
			else
				out[#out + 1] = canon
			end
		end
	end
	if truncated then
		return out, "pad combo truncated to " .. tostring(M.MAX_PAD_COMBO) .. " buttons"
	end
	return out, nil
end

-- Format a gamepad combo table or string as "RB+LEFT" or "None".
function M.format_pad_combo(combo: any): string
	local parsed, err = M.parse_pad_combo(combo)
	if err ~= nil and #parsed == 0 then
		return "None"
	end
	if #parsed == 0 then
		return "None"
	end
	return table.concat(parsed, "+")
end

-- Return the distinct valid button count (0..3) for 3 > 2 > 1 chord precedence.
function M.pad_combo_match_len(combo: any): number
	local parsed = M.parse_pad_combo(combo)
	return #parsed
end

-- True iff any gamepad modifier button (LB, RB, LT, RT) is currently held.
function M.has_any_pad_modifier(is_down_fn: any): boolean
	if type(is_down_fn) ~= "function" then
		return false
	end
	for i = 1, #M.PAD_MODIFIERS do
		if is_down_fn(M.PAD_MODIFIERS[i]) == true then
			return true
		end
	end
	return false
end

-- True iff combo is non-empty and every button in it reports down via is_down_fn.
function M.is_pad_combo_down(combo: any, is_down_fn: any): boolean
	if type(combo) ~= "table" or #combo == 0 or type(is_down_fn) ~= "function" then
		return false
	end
	for i = 1, #combo do
		if is_down_fn(combo[i]) ~= true then
			return false
		end
	end
	return true
end

local function scopes_mutually_exclusive(scope_a: string, scope_b: string): boolean
	return (scope_a == "SLOWMO" and scope_b == "REWINDING")
		or (scope_a == "REWINDING" and scope_b == "SLOWMO")
end

local function combo_signature(combo: { string }): string
	if #combo == 0 then
		return ""
	end
	local copy: { string } = {}
	for i = 1, #combo do
		copy[i] = combo[i]
	end
	table.sort(copy)
	return table.concat(copy, "+")
end

local function add_conflict(out: { [string]: { string } }, action: string, other: string)
	local list = out[action]
	if list == nil then
		list = {}
		out[action] = list
	end
	list[#list + 1] = other
end

-- True iff a VK code is a Shift, Ctrl, or Alt modifier (generic or left/right).
function M.is_modifier_vk(vk: any): boolean
	local n = M.normalize_vk(vk)
	return n == 0x10 or n == 0x11 or n == 0x12
end

-- Map a modifier VK (Shift/Ctrl/Alt) to its KB_MOD_* bit, or 0 for non-modifiers.
function M.mod_vk_to_bit(vk: any): number
	local n = M.normalize_vk(vk)
	if n == 0x10 then
		return M.KB_MOD_SHIFT
	elseif n == 0x11 then
		return M.KB_MOD_CTRL
	elseif n == 0x12 then
		return M.KB_MOD_ALT
	end
	return 0
end

-- Normalize a keyboard modifier bitmask to 0..7.
function M.normalize_key_mods(mods: any): number
	if not is_finite_num(mods) then
		return 0
	end
	local m = math.floor(mods)
	if m < 0 then
		return 0
	end
	local out = 0
	if (m % 2) == 1 then
		out += M.KB_MOD_SHIFT
	end
	if (math.floor(m / 2) % 2) == 1 then
		out += M.KB_MOD_CTRL
	end
	if (math.floor(m / 4) % 2) == 1 then
		out += M.KB_MOD_ALT
	end
	return out
end

function M.key_mod_count(mods: any): number
	local m = M.normalize_key_mods(mods)
	local n = 0
	if (m % 2) == 1 then n += 1 end
	if (math.floor(m / 2) % 2) == 1 then n += 1 end
	if (math.floor(m / 4) % 2) == 1 then n += 1 end
	return n
end

-- Parse a keyboard bind string ("Z", "Shift+Home", "Ctrl+Alt+T", "None") or numeric VK.
-- Returns (vk, mods_mask, err). Unknown or malformed tokens return (nil, nil, err).
function M.parse_key_bind(val: any): (number?, number?, string?)
	if type(val) == "number" then
		local vk = M.name_to_vk(val)
		if vk == nil then
			return nil, nil, "invalid key VK"
		end
		return vk, 0, nil
	end
	if type(val) ~= "string" then
		return nil, nil, "key bind must be string or number"
	end
	local trimmed = trim(val)
	if trimmed == "" then
		return nil, nil, "empty key bind"
	end
	local lower = string.lower(trimmed)
	if lower == "none" or lower == "unbound" then
		return 0, 0, nil
	end
	if string.find(trimmed, "+", 1, true) == nil then
		local vk = M.name_to_vk(trimmed)
		if vk == nil then
			return nil, nil, "invalid key name: " .. trimmed
		end
		return vk, 0, nil
	end
	local tokens: { string } = {}
	local pos = 1
	local len = #trimmed
	while true do
		local plus_idx = string.find(trimmed, "+", pos, true)
		local seg = if plus_idx == nil then trim(string.sub(trimmed, pos)) else trim(string.sub(trimmed, pos, plus_idx - 1))
		if seg == "" then
			return nil, nil, "malformed key combo (empty token): " .. trimmed
		end
		tokens[#tokens + 1] = seg
		if plus_idx == nil or plus_idx > len then
			break
		end
		pos = plus_idx + 1
	end
	local mods = 0
	for i = 1, #tokens - 1 do
		local mvk = M.name_to_vk(tokens[i])
		if mvk == nil then
			return nil, nil, "invalid modifier: " .. tokens[i]
		end
		local bit = M.mod_vk_to_bit(mvk)
		if bit == 0 then
			return nil, nil, "non-modifier in combo prefix: " .. tokens[i]
		end
		if bit == M.KB_MOD_SHIFT and (mods % 2) == 0 then
			mods += M.KB_MOD_SHIFT
		elseif bit == M.KB_MOD_CTRL and (math.floor(mods / 2) % 2) == 0 then
			mods += M.KB_MOD_CTRL
		elseif bit == M.KB_MOD_ALT and (math.floor(mods / 4) % 2) == 0 then
			mods += M.KB_MOD_ALT
		end
	end
	local main_vk = M.name_to_vk(tokens[#tokens])
	if main_vk == nil then
		return nil, nil, "invalid key name: " .. tokens[#tokens]
	end
	if main_vk == 0 then
		return 0, 0, nil
	end
	local self_bit = M.mod_vk_to_bit(main_vk)
	if self_bit ~= 0 then
		local cleaned = 0
		if self_bit ~= M.KB_MOD_SHIFT and (mods % 2) == 1 then cleaned += M.KB_MOD_SHIFT end
		if self_bit ~= M.KB_MOD_CTRL and (math.floor(mods / 2) % 2) == 1 then cleaned += M.KB_MOD_CTRL end
		if self_bit ~= M.KB_MOD_ALT and (math.floor(mods / 4) % 2) == 1 then cleaned += M.KB_MOD_ALT end
		mods = cleaned
	end
	return main_vk, mods, nil
end

-- Format a keyboard bind (vk, optional mods mask) as "None", "Z", "Ctrl+Shift+T", etc.
function M.format_key_bind(vk: any, mods: any?): string
	local n = M.normalize_vk(vk)
	if n == 0 then
		return "None"
	end
	local m = M.normalize_key_mods(mods)
	local self_bit = M.mod_vk_to_bit(n)
	local parts: { string } = {}
	if self_bit ~= M.KB_MOD_CTRL and (math.floor(m / 2) % 2) == 1 then
		parts[#parts + 1] = "Ctrl"
	end
	if self_bit ~= M.KB_MOD_SHIFT and (m % 2) == 1 then
		parts[#parts + 1] = "Shift"
	end
	if self_bit ~= M.KB_MOD_ALT and (math.floor(m / 4) % 2) == 1 then
		parts[#parts + 1] = "Alt"
	end
	parts[#parts + 1] = M.vk_to_name(n)
	return table.concat(parts, "+")
end

-- Format a modifier bitmask prefix for live capture prompts (e.g. "Ctrl+Shift").
function M.format_key_mods(mods: any): string
	local m = M.normalize_key_mods(mods)
	local parts: { string } = {}
	if (math.floor(m / 2) % 2) == 1 then parts[#parts + 1] = "Ctrl" end
	if (m % 2) == 1 then parts[#parts + 1] = "Shift" end
	if (math.floor(m / 4) % 2) == 1 then parts[#parts + 1] = "Alt" end
	return table.concat(parts, "+")
end

local function is_mod_bit_down(bit: number, is_down_fn: any): boolean
	if bit == M.KB_MOD_SHIFT then
		return is_down_fn(0x10) == true or is_down_fn(0xA0) == true or is_down_fn(0xA1) == true
	elseif bit == M.KB_MOD_CTRL then
		return is_down_fn(0x11) == true or is_down_fn(0xA2) == true or is_down_fn(0xA3) == true
	elseif bit == M.KB_MOD_ALT then
		return is_down_fn(0x12) == true or is_down_fn(0xA4) == true or is_down_fn(0xA5) == true
	end
	return false
end

function M.get_held_key_mods(is_down_fn: any): number
	if type(is_down_fn) ~= "function" then
		return 0
	end
	local mods = 0
	if is_mod_bit_down(M.KB_MOD_SHIFT, is_down_fn) then mods += M.KB_MOD_SHIFT end
	if is_mod_bit_down(M.KB_MOD_CTRL, is_down_fn) then mods += M.KB_MOD_CTRL end
	if is_mod_bit_down(M.KB_MOD_ALT, is_down_fn) then mods += M.KB_MOD_ALT end
	return mods
end

function M.are_key_mods_down(mods: any, is_down_fn: any): boolean
	local m = M.normalize_key_mods(mods)
	if m == 0 then
		return true
	end
	if type(is_down_fn) ~= "function" then
		return false
	end
	if (m % 2) == 1 and not is_mod_bit_down(M.KB_MOD_SHIFT, is_down_fn) then
		return false
	end
	if (math.floor(m / 2) % 2) == 1 and not is_mod_bit_down(M.KB_MOD_CTRL, is_down_fn) then
		return false
	end
	if (math.floor(m / 4) % 2) == 1 and not is_mod_bit_down(M.KB_MOD_ALT, is_down_fn) then
		return false
	end
	return true
end

-- Step live keyboard single-key or modifier+key combo capture.
-- Returns ("timeout"|"cancel"|"pending", nil, nil) or ("bound", vk, mods).
-- Supports binding Delete (0x2E), single modifier tap-release (Shift/Ctrl/Alt), and combos (Shift+Home, Ctrl+T, Alt+Z).
function M.step_kb_capture(state: any, now_s: number, key_down_fn: any, key_pressed_fn: any): (string, number?, number?)
	if now_s < state.start_s or now_s >= state.deadline_s then
		return "timeout", nil, nil
	end
	if type(key_pressed_fn) == "function" and key_pressed_fn(0x1B) == true then
		return "cancel", nil, nil
	end
	if state.wait_release then
		local any_down = false
		for vk = 0x08, 0xFE do
			if M.is_capturable_vk(vk) then
				if (type(key_down_fn) == "function" and key_down_fn(vk) == true)
					or (type(key_pressed_fn) == "function" and key_pressed_fn(vk) == true)
				then
					any_down = true
					break
				end
			end
		end
		if not any_down then
			state.wait_release = false
		end
		return "pending", nil, nil
	end
	if state.min_arm_s ~= nil and now_s < state.min_arm_s then
		return "pending", nil, nil
	end

	local held_mods = M.get_held_key_mods(key_down_fn)
	-- First prefer any non-modifier capturable key press (captures combos immediately on keydown).
	for vk = 0x08, 0xFE do
		if M.is_capturable_vk(vk) and not M.is_modifier_vk(vk) then
			local hit = (type(key_pressed_fn) == "function" and key_pressed_fn(vk) == true)
				or (type(key_down_fn) == "function" and key_down_fn(vk) == true)
			if hit then
				local nvk = M.normalize_vk(vk)
				return "bound", nvk, held_mods
			end
		end
	end

	-- Track held modifier(s) so tapping Shift/Ctrl/Alt alone binds on release.
	if held_mods ~= 0 then
		if (state.pending_mod_vk or 0) == 0 then
			if (held_mods % 2) == 1 then
				state.pending_mod_vk = 0x10
			elseif (math.floor(held_mods / 2) % 2) == 1 then
				state.pending_mod_vk = 0x11
			elseif (math.floor(held_mods / 4) % 2) == 1 then
				state.pending_mod_vk = 0x12
			end
		end
		state.pending_mods = held_mods
		return "pending", nil, nil
	end

	local pmvk = state.pending_mod_vk or 0
	if pmvk ~= 0 then
		state.pending_mod_vk = 0
		state.pending_mods = 0
		return "bound", pmvk, 0
	end
	return "pending", nil, nil
end

-- Return { [action] = { other_actions } } for duplicate non-zero keyboard binds.
-- By default excludes disjoint contextual pairs (SLOWMO vs REWINDING); pass include_contextual=true to include them.
function M.find_key_conflicts(cfg: any, include_contextual: boolean?): { [string]: { string } }
	local conflicts: { [string]: { string } } = {}
	if type(cfg) ~= "table" then
		return conflicts
	end
	local key_mods = if type(cfg.key_mods) == "table" then cfg.key_mods else nil
	local entries: { { action: string, vk: number, mods: number, scope: string } } = {}
	for i = 1, #M.KEY_ACTIONS do
		local meta = M.KEY_ACTIONS[i]
		local vk = M.normalize_vk(cfg[meta.cfg_key])
		if vk ~= 0 then
			local mods = if key_mods ~= nil then M.normalize_key_mods(key_mods[meta.action]) else 0
			if M.is_modifier_vk(vk) and mods == M.mod_vk_to_bit(vk) then
				mods = 0
			end
			entries[#entries + 1] = {
				action = meta.action,
				vk = vk,
				mods = mods,
				scope = meta.scope,
			}
		end
	end
	for i = 1, #entries do
		for j = i + 1, #entries do
			local a = entries[i]
			local b = entries[j]
			if a.vk == b.vk and a.mods == b.mods then
				if include_contextual or not scopes_mutually_exclusive(a.scope, b.scope) then
					add_conflict(conflicts, a.action, b.action)
					add_conflict(conflicts, b.action, a.action)
				end
			end
		end
	end
	return conflicts
end

-- Return { [action] = { other_actions } } for exact order-independent gamepad combo collisions.
-- By default excludes disjoint contextual pairs (SLOWMO vs REWINDING); pass include_contextual=true to include them.
function M.find_pad_conflicts(cfg: any, include_contextual: boolean?): { [string]: { string } }
	local conflicts: { [string]: { string } } = {}
	if type(cfg) ~= "table" then
		return conflicts
	end
	local entries: { { action: string, sig: string, scope: string } } = {}
	for i = 1, #M.PAD_ACTIONS do
		local meta = M.PAD_ACTIONS[i]
		local parsed, err = M.parse_pad_combo(cfg[meta.cfg_key])
		if #parsed > 0 and (err == nil or #parsed == M.MAX_PAD_COMBO) then
			entries[#entries + 1] = {
				action = meta.action,
				sig = combo_signature(parsed),
				scope = meta.scope,
			}
		end
	end
	for i = 1, #entries do
		for j = i + 1, #entries do
			local a = entries[i]
			local b = entries[j]
			if a.sig == b.sig then
				if include_contextual or not scopes_mutually_exclusive(a.scope, b.scope) then
					add_conflict(conflicts, a.action, b.action)
					add_conflict(conflicts, b.action, a.action)
				end
			end
		end
	end
	return conflicts
end

local function is_strict_subset(small: { string }, big: { string }): boolean
	if #small == 0 or #small >= #big then
		return false
	end
	local big_set: { [string]: boolean } = {}
	for i = 1, #big do
		big_set[big[i]] = true
	end
	for i = 1, #small do
		if not big_set[small[i]] then
			return false
		end
	end
	return true
end

local function has_modifier_btn(combo: { string }): boolean
	for i = 1, #combo do
		if PAD_MODIFIER_SET[combo[i]] then
			return true
		end
	end
	return false
end

-- Return { [action] = { other_actions } } for strict subset gamepad chord overlaps
-- (e.g. RB+LEFT vs RB+LEFT+BACK, or LB vs LB+RIGHT). Excludes 1-button non-modifier binds
-- overlapping modifier-gated chords because callers suppress single D-pad actions while any modifier is held.
function M.find_pad_overlaps(cfg: any, include_contextual: boolean?): { [string]: { string } }
	local overlaps: { [string]: { string } } = {}
	if type(cfg) ~= "table" then
		return overlaps
	end
	local entries: { { action: string, combo: { string }, scope: string } } = {}
	for i = 1, #M.PAD_ACTIONS do
		local meta = M.PAD_ACTIONS[i]
		local parsed, err = M.parse_pad_combo(cfg[meta.cfg_key])
		if #parsed > 0 and (err == nil or #parsed == M.MAX_PAD_COMBO) then
			entries[#entries + 1] = {
				action = meta.action,
				combo = parsed,
				scope = meta.scope,
			}
		end
	end
	for i = 1, #entries do
		for j = i + 1, #entries do
			local a = entries[i]
			local b = entries[j]
			if include_contextual or not scopes_mutually_exclusive(a.scope, b.scope) then
				local small = a
				local big = b
				if #a.combo > #b.combo then
					small = b
					big = a
				end
				if is_strict_subset(small.combo, big.combo) then
					local modifier_gated = (#small.combo == 1) and (not has_modifier_btn(small.combo)) and has_modifier_btn(big.combo)
					if not modifier_gated then
						add_conflict(overlaps, a.action, b.action)
						add_conflict(overlaps, b.action, a.action)
					end
				end
			end
		end
	end
	return overlaps
end

-- Clean tap-release guard for VK_MENU (Alt = 0x12) so Alt+Tab/Enter/F4/U/O/Space/Ctrl/Shift
-- (and any other key pressed or newly held while Alt is down, plus focus-loss/discontinuity gaps)
-- never toggle Slow-Mo, while tapping Alt while already holding W/A/S/D to walk still works.
-- Mutates caller-owned state table `{ active, start_s, dirty, wait_release, held_before? }` (zero per-tick allocations).
function M.reset_alt_tap_guard(state: any, wait_release: boolean?)
	state.active = false
	state.start_s = 0.0
	state.dirty = false
	state.wait_release = (wait_release == true)
	if type(state.held_before) == "table" then
		for k in pairs(state.held_before) do
			state.held_before[k] = nil
		end
	end
end

local function snapshot_held_keys(held_tbl: { [number]: boolean }, key_down_fn: any)
	for k in pairs(held_tbl) do
		held_tbl[k] = nil
	end
	for vk = 0x08, 0xFE do
		if vk ~= 0x12 and vk ~= 0xA4 and vk ~= 0xA5 and (vk < 0xC3 or vk > 0xD2) then
			if key_down_fn(vk) == true then
				held_tbl[vk] = true
			end
		end
	end
end

local function is_alt_chord_hit(key_down_fn: any, key_pressed_fn: any, held_before: { [number]: boolean }?): boolean
	for i = 1, #M.ALT_CHORD_VKS do
		local vk = M.ALT_CHORD_VKS[i]
		if key_down_fn(vk) == true or key_pressed_fn(vk) == true then
			return true
		end
	end
	-- Also cancel if ANY other keyboard key is freshly pressed OR becomes down during the Alt hold
	-- (covers Alt+C/R/\/Home/End and sub-tick chords missed by `just_pressed` at 20-33 Hz,
	-- without blocking Alt while walking with already-held W/A/S/D).
	-- Skips mouse (0x01..0x06), Alt (0x12/0xA4/0xA5), and ViceLuau gamepad VK leak (0xC3..0xD2).
	for vk = 0x08, 0xFE do
		if vk ~= 0x12 and vk ~= 0xA4 and vk ~= 0xA5 and (vk < 0xC3 or vk > 0xD2) then
			if key_pressed_fn(vk) == true then
				return true
			end
			if held_before ~= nil and not held_before[vk] and key_down_fn(vk) == true then
				return true
			end
		end
	end
	return false
end

function M.step_alt_tap_guard(state: any, now_s: number, key_down_fn: any, key_pressed_fn: any, abort_tap: boolean?): boolean
	local alt_down = (key_down_fn(0x12) == true) or (key_down_fn(0xA4) == true) or (key_down_fn(0xA5) == true)
	local alt_pressed = (key_pressed_fn(0x12) == true) or (key_pressed_fn(0xA4) == true) or (key_pressed_fn(0xA5) == true)

	if state.held_before == nil then
		state.held_before = {}
	end
	local held_before: { [number]: boolean } = state.held_before

	if abort_tap == true then
		state.dirty = true
		if not alt_down then
			M.reset_alt_tap_guard(state, false)
		else
			state.wait_release = true
		end
		return false
	end

	if state.wait_release then
		if not alt_down then
			state.wait_release = false
		end
		return false
	end

	if state.active then
		if now_s < state.start_s or (not state.dirty and is_alt_chord_hit(key_down_fn, key_pressed_fn, held_before)) then
			state.dirty = true
		end
		if not alt_down then
			local held_s = now_s - state.start_s
			local clean = (not state.dirty) and (held_s >= 0.0) and (held_s < M.ALT_TAP_MAX_S)
			M.reset_alt_tap_guard(state, false)
			return clean
		end
		return false
	end

	if alt_pressed then
		if alt_down then
			snapshot_held_keys(held_before, key_down_fn)
			state.active = true
			state.start_s = now_s
			state.dirty = is_alt_chord_hit(key_down_fn, key_pressed_fn, held_before)
			return false
		else
			-- Sub-tick press+release between frames: fire only if no chord key was active
			return not is_alt_chord_hit(key_down_fn, key_pressed_fn, nil)
		end
	elseif alt_down then
		snapshot_held_keys(held_before, key_down_fn)
		state.active = true
		state.start_s = now_s
		state.dirty = is_alt_chord_hit(key_down_fn, key_pressed_fn, held_before)
	end
	return false
end

return M
