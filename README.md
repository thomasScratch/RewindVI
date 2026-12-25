# RewindVI

Stop, rewind and slow down time in GTA VI story mode.

Unofficial mod for GTA VI running on PC through VODKA or any other layer that has a `mods` folder. Offline story mode only.

## Requirements

- GTA VI 1.0.2.1 on PC (VODKA, larp, VIctory — any layer with a `mods` folder)
- ViceHook (`ViceHook.dll` + `ViceLuau.asi`) in that same `mods` folder — the installer downloads the latest official release for you if they are missing
- Windows 10 or 11 (PowerShell and the built-in `curl.exe` are used by the batch scripts)
- Internet connection for `install.bat` (first setup / ViceHook download) and `update.bat`

## Install

1. Download `RewindVI-<version>.zip` from Releases and extract it anywhere.
2. Run `install.bat`. It scans installed launchers (`VODKA`, `larp`, `VIctory`, `darner`, `LARP_MODS_DIR`, `DARNER_HOME`, and saved `path.txt`), prints a numbered list ending with `Enter custom path (path)`, then asks which Settings UI mode to use (`ViceMenu` default or `Native interface`) and writes `ui_mode = vicemenu|native` into `<mods>\scripts\RewindVI.ini` while preserving existing settings. It prints `OK`. Replaced files (scripts, stale `rewindvi_*.luau`, `RewindVI_INI.asi`, `RewindVI.version`, and updated ViceHook binaries) are backed up to `<mods>\RewindVI-backup\<timestamp>\`. The window then waits — press any key to close it, so you can read the result.
   - `RewindVI_INI.asi` (the settings file bridge) is installed beside `ViceHook.dll`. If an identical copy is already installed (same SHA-256), it is skipped so hot reload stays safe. If the game is running or the `.asi` is locked, read-only, a directory, or a reparse point, the installer refuses to overwrite it cleanly (exit `8`).
   - ViceHook runtime files come from the official [ViceHook releases](https://github.com/0x000NULL/vicehook/releases), not from this project's repository. If `ViceHook.dll` / `ViceLuau.asi` (and `ViceMenu.asi` when `ui_mode = vicemenu`) are missing, the latest release is downloaded into the mods folder. If they are there but older than the latest release, the installer asks before replacing them (`-Yes` answers yes). If they already match the latest release, nothing is downloaded and nothing is asked.
   - Writes use atomic `.tmp` staging with rollback on failure. If any install step fails, `install.bat` prints the error reason along with step-by-step manual installation instructions.
   - Options: `install.bat [PATH]`, `-ModsFolder DIR`, `-UiMode vicemenu|native`, `-Uninstall`, `-Update` (no-op compat), `-DryRun`, `-Verbose`, `-Yes`, `-Help`, `/?`.

Already running RewindVI? Run `update.bat`. It reads the installed version from `<mods>\RewindVI.version`, checks the latest RewindVI GitHub release (`rewindvi-release.json`) over HTTPS (TLS 1.2/1.3, GitHub host allowlist, no embedded credentials, strict redirect checks), verifies size and SHA-256 (with Zip-Slip, symlink, ADS, duplicate-entry, and extraction-size guards), extracts it, and invokes `install.bat` via environment variables (`REWINDVI_FROM_UPDATER=1` and `REWINDVI_MODS_FOLDER`) so special characters in folder paths never pass through the `cmd.exe` command line. It prints `RewindVI <version> is up to date.` when nothing is newer, or `VERSION old -> new` after an update, preserves your `RewindVI.ini`, `ViceHook.*`, and other mods, and backs up replaced files. If RewindVI files are not installed (or the mods folder is empty), it asks `Run install.bat? [y/N]`. Options: `update.bat [PATH]`, `-ModsFolder DIR`, `-DryRun`, `-Verbose`, `-Yes`, `-Help`, `/?` (also supports `REWINDVI_RELEASE_URL` and `REWINDVI_REPO`). Its window also waits for a key before closing.

Calling either script from another program (a launcher that reads the output) — set `REWINDVI_NO_PAUSE=1` first and the script exits without waiting.

Manual install:
1. Copy `RewindVI\RewindVI.luau` into `<mods>\scripts\`.
2. Copy the 15 `RewindVI\lib\rewindvi_*.luau` files into `<mods>\scripts\lib\`.
3. Copy `RewindVI\RewindVI_INI.asi` into `<mods>\` (beside `ViceHook.dll`). This companion ASI is required for `scripts\RewindVI.ini` persistence; without it, settings fall back to `scripts\.data\RewindVI.json`.
4. Ensure `ViceHook.dll` and `ViceLuau.asi` (plus `ViceMenu.asi` if using `ui_mode = vicemenu`) from [ViceHook releases](https://github.com/0x000NULL/vicehook/releases/latest) are in `<mods>\`.
5. Create or edit `<mods>\scripts\RewindVI.ini` and set `ui_mode = vicemenu` (or `ui_mode = native`) under `[General]`.

## Controls

All keyboard and gamepad bindings can be rebound live from the Settings menu or edited in `scripts\RewindVI.ini`.

| Action | Keyboard | Gamepad |
|---|---|---|
| Settings menu (open / close, both `ui_mode`s) | `\` (`Backslash`, `0xDC`) | `LB` + `RS` |
| Time Stop (toggle) | `Z` *(alt: `PageUp`)* | `RB` + `Y` |
| Slow-Mo (toggle) | `Alt` *(clean tap; alt: `PageDown`)* | `RB` + `X` |
| Slow-Mo speed `-` / `+` *(while in Slow-Mo)* | `←` / `→` | `DOWN` / `UP` |
| Rewind *(in development)* | `T` | `RB` + `A` |
| Rewind speed *(in development)* | `-` / `=` | `DOWN` / `UP` |
| Save bookmark | `Home` | `RB` + `LS` |
| Restore bookmark | `End` | `RB` + `RS` |
| Keep / Zero return velocity | `Shift` + `Home` *(unbound direct key)* | `RB` + `B` |
| Show / hide Dev HUD | `Shift` + `End` *(unbound direct key)* | `LB` + `LS` |
| Panic / reset | `Delete` | `RB` + `LB` + `BACK` |

**Menu navigation** (when the Settings menu is open): `↑` / `↓` (D-pad `↑` / `↓`) move, `←` / `→` (D-pad `←` / `→`) adjust, `Enter` (`A`) toggle / capture bind / run action, `Delete` (`X`) clear bind, `Esc` or `Backspace` (`B`) close menu or cancel capture.

Notes on defaults:
- Only **one** settings UI loads based on `[General].ui_mode` in `scripts\RewindVI.ini` (`vicemenu` or `native`, never both), and RewindVI's menu hotkey (`key_menu`) defaults to `\` (`Backslash`, `0xDC`) in **both** modes (never `F4`).
- `ViceMenu.asi` itself keeps its own hotkey (`open=F4` in `ViceMenu.ini`, which overlaps `Kerosene.asi` if both are loaded). In `ui_mode = vicemenu`, pressing `\` opens RewindVI's ViceMenu page directly via `menuPageOpen`; if you also want to move ViceMenu's own hotkey to `\`, set `open=0xDC` (not `Backslash`) under `[keys]` in `ViceMenu.ini`.
- Avoids keys and chords used by ViceHook (`` ` ``, `Insert`), ViceMenu (`F4`, `RB+RIGHT`), VISE (`RB+LEFT`), Kerosene (`F2/F3/F4/F11/F12`, `RB+LEFT`), VODKA (`F5–F11`, `[`/`]` aim sensitivity), VI Emotes (`DPAD_LEFT`), Drug Dealer (`LB+RIGHT`, `LB+DOWN`), and Web Swing (`LB+RIGHT`).
- `Alt` triggers Slow-Mo only on a clean tap-release (`< 0.35 s`) with no chord modifier or other key freshly pressed during the hold, so `Alt+Tab`, `Alt+Enter`, `Alt+F4`, `Alt+U`, and `Alt+O` do not toggle Slow-Mo (tapping `Alt` while walking with held `W/A/S/D` still works).
- If your layout maps `Z` to radar zoom, rebind Time Stop to `PageUp`.
- While rewinding (`RB+A`), pressing D-pad `DOWN`/`UP` adjusts rewind speed without triggering other chords or opening the menu.
- While the Settings menu is open, keyboard `Delete` clears the selected bind instead of triggering Panic; `RB` + `LB` + `BACK` stays active unless capturing a bind.

## Features

- **Time Stop** — two modes (`time_stop_mode`): **`all`** (default) freezes the player, player's vehicle, and the world (plus optionally up to 16 tracked world vehicles); **`world_only`** lets the player walk and drive freely while pausing the clock and freezing up to 64 nearby vehicles and 64 nearby peds (with dynamic unfreeze if you enter a frozen car, and velocity restored on exit).
- **Persistent Slow-Mo** — player-controlled slow motion that stays enabled across actions that normally cancel Jason's Focus, with automatic pause and resume through death, character switch, or mover changes. Adjust speed on the fly from `0.05×` to `1.00×` (default `0.30×`, step `0.05×`). Uses continuous `timescale` by default; an optional `focus` backend suppresses Focus screen/audio effects and keeps the meter pinned.
- **Rewind *(in development)*** — currently disabled in the UI and runtime (`REWIND_ENABLED = false`; pressing the hotkey shows an in-development notice without recording snapshots). The `rewindvi_rewind.luau` and `rewindvi_ringbuf.luau` modules remain in `src\lib\` for contributors.
- **Bookmarks & Return Velocity** — 10 persistent slots (`0..9`) with a **Keep / Zero** return velocity toggle (`preserve_velocity`): keep your saved momentum (`kinetic`, default) or arrive stopped (`static`) when restoring a bookmark or exiting rewind into Time Stop.
- **Settings UI (`ui_mode = vicemenu | native`)** — loads strictly one settings interface from `scripts\RewindVI.ini` (both default to `\` / `0xDC`): `vicemenu` registers a `ViceMenu > Plugins > RewindVI` page via `RewindVI_INI.asi` (without loading `rewindvi_menu.luau`), while `native` lazily loads the plain, unstyled top-left Luau overlay (no ViceMenu, no mouse cursor) for toggles, Dev HUD, Return Velocity, Slow-Mo options, bookmark slot/policy, live KB & gamepad bind capture (with conflict `[!]` and overlap `[~]` markers), and Save / Reload / Reset Defaults (2-step confirm).
- **Toggleable Dev HUD** — compact corner status card with state, buffer fill/spans, bookmark slot + velocity policy, Slow-Mo telemetry, probe progress, and dev metrics (`hz`, `avg` ms, `mem` KB, `seg`), plus auto-expiring toasts. Toggle from the Settings menu or with `Shift+End` / `LB+LS`.
- **Menu Input Blocking** — while the Settings menu is open (plus a `0.15–0.50 s` close-edge grace window until close keys release), `RewindVI_INI.asi` blocks game controls **every game frame** (not just on ~25 Hz Luau ticks) using `blockGameInput`, `blockGameKey`, and the `84`-control table except the `12` camera-look and walking/movement controls, and gameplay hotkeys are isolated so navigating (including arrows) or rebinding never triggers unintended game actions like the phone.
- **`RewindVI.ini` Persistence** — human-readable INI settings stored at `<mods>\scripts\RewindVI.ini` through the companion `RewindVI_INI.asi` bridge, mirrored to `scripts\.data\RewindVI.json` via `vise.storage`.
- **Stability & Recovery** — `pcall`-wrapped tick loop and per-step cleanup on error, panic, or unload; clock epoch-reset protection for long idle gaps; deferred Focus re-enable timers; debounced saves; atomic INI writes with retry/backoff and error codes; and installer backup/rollback.
- **Panic** — one key (`Delete` or `RB+LB+BACK`) puts the world back to normal, whatever state the mod is in.

## Settings

With `RewindVI_INI.asi` installed beside `ViceHook.dll`, settings are stored in `<mods>\scripts\RewindVI.ini` (and mirrored to `scripts\.data\RewindVI.json`). You can edit the file directly or use the in-game Settings menu (`\` / `LB+RS`).

Sections:
- `[General]` — `ui_mode` (`vicemenu` | `native`), `dev_hud_visible`, `preserve_velocity`, `world_stream_enabled`, `world_max_entities`, `world_scan_radius`, `time_stop_freeze_world`, `probe_enabled`, `probe_build_id`, `perf_log_interval_s`
- `[TimeStop]` — `mode` (`all` | `world_only`)
- `[SlowMo]` — `backend` (`timescale` | `focus`), `speed` (`0.05`–`1.00`), `speed_step` (`0.01`–`0.25`), `keep_on_action`, `restore_meter_on_exit`
- `[Rewind]` — `speeds` (default `0.5, 1.0, 2.0, 4.0`), `speed_idx`
- `[Bookmark]` — `slot` (`0`–`9`), `in_veh_policy` (`teleport_vehicle` | `exit_vehicle`), `distant_m`, `timeout_s`
- `[Keybinds]` — human-readable Win32 key names (`None` = unbound; side-specific Shift/Ctrl/Alt normalize to generic modifiers)
- `[Gamepad]` — up to 3-button combos joined with `+` (e.g. `RB+Y`, `RB+LB+BACK`, or `None`; Xbox/PS aliases accepted)

Notes:
- Anti-lockout validation prevents unbinding both keyboard and gamepad for `menu` or `panic`.
- Bookmarks (`rewindvi_bookmarks_v1`) and probe calibration (`rewindvi_probe_v1`) are stored in `vise.storage` (`scripts\.data\RewindVI.json`).
- Legacy keys (`hud_visible`, `timescale_factor`, `bookmark_mode`, `speed_down`/`speed_up`) remain accepted when loading existing configs.
- `Reset Defaults` in the Settings menu requires a second press within `3.0 s` to confirm.

## How it works (technical)

Everything runs inside ViceHook's Luau VM (`vise.*` API) as flat scripts: `scripts\RewindVI.luau` plus **15** modules in `scripts\lib\rewindvi_*.luau` (**16** `.luau` files total), loaded with plain `require("rewindvi_*")`, alongside the companion native C11 bridge `<mods>\RewindVI_INI.asi` (`src\bridge\rewindvi_ini_bridge.c`). Native calls go through verified 64-bit hashes (no runtime name lookup) wrapped in `pcall`-safe helpers. Hot paths reuse pre-allocated tables and buffers.

| File | Responsibility |
|---|---|
| `RewindVI.luau` | Entry point, tick loop, input/Alt guard, menu control blocking, FSM wiring, INI events, probe/HUD glue, perf log, cleanup |
| `rewindvi_config.luau` | Defaults, validation, legacy migration, `vise.storage` + INI bridge save/load |
| `rewindvi_keys.luau` | Win32 VK/name mapping, gamepad combo parsing, capture filtering, conflict/overlap detection, `Alt` tap-release guard |
| `rewindvi_ini.luau` | Pure Luau round-trip `RewindVI.ini` parser and serializer (zero `vise` dependency) |
| `rewindvi_clock.luau` | Monotonic clock, `dt` guards, epoch-reset protection, wrapping u32 timebase, EMA tick rate |
| `rewindvi_natives.luau` | Native hashes, signatures, typed wrappers, calibrated values, menu control-blocking helpers |
| `rewindvi_probe.luau` | One-time 4-stage capability probe and calibration |
| `rewindvi_math3d.luau` | Quantization, quaternion math, clamped Hermite, exit velocity |
| `rewindvi_ringbuf.luau` | Pre-allocated binary ring buffers and sparse events |
| `rewindvi_fsm.luau` | 5-state machine |
| `rewindvi_timestop.luau` | Time Stop (`all` and `world_only` Free Player / Frozen World modes) |
| `rewindvi_rewind.luau` | Rewind playback and restore |
| `rewindvi_slowmo.luau` | Persistent Slow-Mo (`timescale` + `focus` backends) and FX suppression |
| `rewindvi_bookmark.luau` | Bookmark save/restore and return velocity policy |
| `rewindvi_hud.luau` | Toggleable Dev HUD overlay (`FROZEN(ALL)` / `FROZEN(WORLD)`) and toasts |
| `rewindvi_menu.luau` | Unstyled Settings menu, bind capture, close-edge grace state |
| `RewindVI_INI.asi` | Native Win32 bridge (`src\bridge\rewindvi_ini_bridge.c`, `KERNEL32.dll` + CRT only) for atomic `scripts\RewindVI.ini` read/write, per-frame menu input lock (`500 ms` watchdog), and read-only `worldGetAll` entity scan |

### Tick loop and error handling

A single `vise.on_tick` coroutine drives everything. The tick body runs inside `pcall` and yields with `vise.wait(0)`. If the body errors, the mod logs `[RewindVI][ERR] ...`, resets the state machine to `IDLE`, clears menu control blocking and `Alt` guard state, turns off `slowmo_user_enabled`, and runs `force_cleanup()` (rate-limited cleanup `1.0 s`, log `2.0 s`), restoring time scale, clock pause, frozen entities, collision/gravity flags, Focus state, and FX suppression. Cleanup is split into per-step `pcall`s, both on error and in the single `vise.on_unload` handler.

### Clock and timestamps

- `dt` is computed manually per tick from `vise.perf.now_ms()` (fallback `os.clock()` in offline tests): `raw_dt <= 0` skips the tick; `raw_dt > MAX_DT = 0.250 s` is flagged as a **discontinuity before clamping** `dt` to `0.250 s`. A discontinuity starts a new recording segment, and interpolation never crosses a segment boundary.
- Huge AFK/sleep jumps (`>= 600 s`, or the `u32` safe limit in `us` mode) trigger an epoch reset that clears the ring buffer and prevents timestamp wraparound.
- Recording time is a wrapping `uint32` timestamp. The per-second tick unit is `ms` (`1000` ticks/s) or `us` (`1 000 000` ticks/s), selected by probe stage 1. Differences use signed modular math (`u32_diff(a, b)` in `[-2^31, 2^31 - 1]`).
- The rewind cursor advances as `(t_cursor - rate * dt * ticks_per_sec) mod 2^32`, keeping fractional sub-tick precision so `0.5×` does not drift.
- Measured tick rate is smoothed with an EMA: `hz_ema = hz_ema * (1 - 0.10) + inst_hz * 0.10`.

### State machine

States: `IDLE`, `FROZEN`, `SLOWMO`, `REWINDING`, `TELEPORTING`. Events: `freeze`, `slowmo`, `rewind_start`, `rewind_end`, `save_bm`, `restore_bm`, `tp_done`, `tp_timeout`, `panic`, `external`.

- Recording is allowed only in `IDLE` and `SLOWMO` (`FROZEN`, `REWINDING`, `TELEPORTING` never write new history samples).
- `panic` and `external` always drop to `IDLE` and call `force_cleanup()`.
- After rewind or teleport ends, resume flags are applied with precedence `resume_frozen > resume_slowmo`. `resume_slowmo` is preserved across `TELEPORTING` (and `slowmo_user_enabled` auto-resumes Slow-Mo after recovery from death, switch, or mover loss); both flags are cleared on `IDLE`, `panic`, and `external`.

### Recording buffers

Three Luau `buffer` objects are allocated once at startup:

| Buffer | Capacity × stride | Size |
|---|---|---|
| Stream A — self | `6144 × 44 B` | `270,336 B` (264 KiB) |
| Stream A — world | `4096 × 524 B` | `2,146,304 B` (2.047 MiB) |
| Stream B — sparse events | `8192 × 32 B` | `262,144 B` (256 KiB) |
| **Total** | | **`2,678,784 B` (2.555 MiB)** |

- **Stream A header (12 B):** `u32 t_stamp`, `u16 seg`, `u16 flags`, `u16 ent_count`, `u16 reserved`. Flags: frozen-bound, bookmark-jump, discontinuity.
- **Stream A entity (32 B):** `3×f32` position, `u32` packed quaternion, `3×i16` velocity, `3×i16` angular velocity, `u16` slot tag (5-bit slot id `0..16`, 11-bit generation mod `2048`), `u16` state flags (exists, in-vehicle, ragdoll, discontinuity, velocity/rotation valid). A world tick holds up to `16` entities in a `4096`-tick ring.
- **Stream B event (32 B):** timestamp, segment, slot/gen, event and mode flags, body/engine/entity HP, tyre bitmask, model hash, packed clock date (h/m/s/day/month/year-2000). Events are written on segment start, heartbeat (self every `500 ms`, world every `1000 ms`), damage deltas (throttled to one per `200 ms`, HP deadband `1.0`), clock changes (throttled to `500 ms`), tyres, model and mode changes; restore scans back at most `1024` events.
- **Quantization:** quaternion `quat_pack_s3` stores a 2-bit index of the largest component plus three 10-bit signed components (`1023` levels). Velocity is 16-bit scaled to `±200 m/s`, angular velocity to `±16 rad/s`. Quaternion interpolation uses SLERP, switching to normalized lerp when the dot product is `>= 0.9995`.
- Handles are guarded by model hash + slot generation, so a destroyed and reused entity handle is rejected.

### Rewind

Holding `T` (or `RB+A`) moves the cursor back through Stream A. Speeds are `{0.5, 1.0, 2.0, 4.0}` (default index `2` = `1.0×`); `-` / `=` (or D-pad `DOWN` / `UP`) switch while rewinding.

- The cursor is bracketed between the two neighbouring self samples; world samples are clamped to the oldest stored world tick, and the newest sparse event at or before the cursor supplies HP, tyres, model/mode and clock state.
- Within a segment, position is interpolated with a clamped cubic Hermite using the stored velocities. The math module falls back to plain linear interpolation when any guard trips: vector acceleration `> 60.0 m/s²`, velocity deflection `> 45°`, sign reversal / velocity opposing displacement, max speed `> 2.5×` chord speed (floor `2.0 m/s`), or start/end speed difference `> 1.5×` chord speed (floor `8.0 m/s`). Segment boundaries and bookmark jumps skip curve interpolation altogether.
- During playback the ped/vehicle is moved with collision and gravity disabled/frozen as needed; entity mutations are tracked and restored on exit. On release, history after the cursor is truncated (`truncate_after`). Exit returns linear-blended velocity (`safe_exit_vel`: normal lerp between the bracketing samples, snap to the nearer side on a discontinuity — never a Hermite-derived velocity) when `preserve_velocity` is `true`, or zeros velocity when exiting into Time Stop with `preserve_velocity` set to `false`.

### Time Stop

`Z` (or `RB+Y`) toggles Time Stop using `time_stop_mode` (Settings menu **"Time Stop Mode"** row right after **"Freeze World On Stop"**, or `[TimeStop]` `mode` in `RewindVI.ini`; Dev HUD displays `FROZEN(ALL)` / `FROZEN(WORLD)`):

- **`all` (default):** captures the mover's raw pose, rotation, linear/angular velocity and clock time, freezes the mover (`FREEZE_ENTITY_POSITION(true)`) and (with `time_stop_freeze_world = true`) up to 16 tracked world vehicles, pauses the game clock (`PAUSE_CLOCK(true, false)`), re-asserts `SET_TIME_SCALE(s_stop)` every tick, and re-pins whenever drift exceeds `REPIN_DRIFT_M = 0.01 m`. On exit restores the saved clock date/time, unfreezes everything, restores velocity, unpauses the clock and resets time scale effects. If entered from rewind, the rewind exit updates the Time Stop anchor instead of restoring velocity immediately.
- **`world_only` (Free Player / Frozen World):** keeps `SET_TIME_SCALE(1.0)` and leaves the player ped and current vehicle unfrozen so you can walk and drive freely, pauses and drift-pins the game clock, and runs a zero-alloc 4-pool freeze engine inside `RewindVI_INI.asi` (`worldGetAll`, 10 Hz discovery / 60 Hz re-assert, `500 ms` watchdog; up to `1024` vehicles, `1024` peds, `2048` objects, `256` pickups). Saved velocities are restored when leaving range, entering a frozen vehicle (unfreezes with zero velocity), exiting a vehicle (post-exit grace window protects the player's car from mid-exit freezing), or on exit / panic / error / unload (`model_u32`-guarded cleanup).

### Slow-Mo

Default backend is `timescale` (continuous variable speed `0.05×`–`1.00×`, default `0.30×`, step `0.05×`), chosen so Slow-Mo stays active across actions that normally cancel Jason's Focus and adjusts smoothly with `←` / `→` (or D-pad `DOWN` / `UP`). When `slowmo_keep_on_action = true` (default), death/switch/mover changes temporarily pause the override and auto-resume once back in play; only the player's toggle (or Panic / error / unload) clears `slowmo_user_enabled`.

In optional `focus` mode (`[SlowMo] backend = focus`):

- activates the special-ability slot from probe calibration and saves the pre-activation meter;
- pins the Focus meter to full every tick (`SET_SPECIAL_ABILITY_METER`) and sets `SET_SPECIAL_ABILITY_MULTIPLIER(0.0)` when supported, so the meter does not drain;
- suppresses 6 FX/audio layers: (1) Dead Eye aura `0`, (2) interactive focus preset disable + clear, (3) `ANIMPOSTFX` stop, (4) timecycle modifier clear with strength `0` and transition `0`, (5) optional VISE timecycle var overrides, (6) audio slow-mo deactivate using the probe-calibrated audio mode;
- if Focus drops out, re-arm attempts are limited by `REARM_COOLDOWN_S = 0.250 s` and `MAX_REARM_RETRIES = 4`, with the retry counter reset after `STABLE_RESET_S = 2.0 s` of stable state; deferred disable re-enable runs for `2` ticks even when idle;
- on exit restores the Focus preset/state and the saved meter.

### Bookmarks

- 10 slots (`0..9`), persisted in `vise.storage` under `rewindvi_bookmarks_v1`.
- Save stores position, quaternion, velocity, mode, vehicle policy and any active Time Stop anchor. Restore is a two-step teleport (`TELEPORTING` state): the ground probe checks a local `+2.0 m` offset (and a `+50.0 m` high probe only outdoors where `interior == 0`), and the restore settles for at least `SETTLE_MIN_TICKS = 2` ticks and `SETTLE_MIN_S = 0.15 s`.
- `preserve_velocity` (`true` = `kinetic` / keep momentum, `false` = `static` / zero velocity) applies on restore.
- If the saved point is farther than `bookmark_distant_m = 120.0 m`, the world is frozen around the destination while it streams in; if streaming does not settle within `bookmark_timeout_s = 5.0 s`, the restore is rolled back. In-vehicle saves default to `bookmark_in_veh_policy = "teleport_vehicle"` (alternative: `"exit_vehicle"`).

### Settings menu, input blocking, and INI bridge

- **Native menu (`rewindvi_menu.luau`, `ui_mode = native` only)**: plain dark panel drawn directly via `vise.ui.draw_rect` / `draw_text` (`14`-row scroll window, zero mouse, zero ViceMenu, avoids ViceLuau static widget bugs). Config changes debounce-save after `0.5 s`; bind changes save immediately. `capture` polls Win32 VKs (skipping mouse, `Esc`, Win/Apps, IME, and ViceLuau's gamepad VK leak range `0xC3..0xD2`) and up to 3-button gamepad combos with a `5.0 s` timeout. In `ui_mode = vicemenu`, `rewindvi_menu.luau` is never loaded and `RewindVI_INI.asi` registers the ViceMenu plugin page instead (opened directly by `\` / `0xDC` via `menuPageOpen`).
- **Control blocking (`RewindVI_INI.asi` + `rewindvi_natives.luau`)**: because Luau ticks at ~25 Hz while the game renders at 60 FPS and RAGE resets `PAD::DISABLE_*` every frame, `RewindVI_INI.asi` runs the lock inside a `scriptWait(0u)` loop on the game script thread driven by a `150 ms` `rewindvi:menu_lock` heartbeat with an automatic **`500 ms` watchdog** (fails open on unload/error/stall). While active (menu open + `0.15–0.50 s` close-edge grace window until `Esc`, `Backspace`, `key_menu`, `B`, and `pad_menu` release), it applies `blockGameInput(VH_BLOCK_PAD_NAV | VH_BLOCK_MOUSE)` + `blockGameKey` (leaving `WASD`, `Ctrl`, `Alt`, `Win/Apps`, lock keys, `Insert`, `` ` ``, and `F1–F12` untouched so navigation, typing, and camera look work), calls `DISABLE_ALL_CONTROL_ACTIONS(0)` / `(2)`, disables the `84`-control player table (`52` frontend-shared with `disable_related=true` to stop arrow keys from leaking to the phone), and re-enables only the `12` camera-look and walking/movement control IDs on group `0`. Luau falls back to its own tick-level block only if the C bridge is absent.
- **INI & world-scan bridge (`RewindVI_INI.asi` / `rewindvi_ini.luau`)**: exchanges `rewindvi:ini_ready`, `rewindvi:ini_load`, `rewindvi:ini_loaded`, `rewindvi:ini_save`, and `rewindvi:ini_saved` events (plus read-only `rewindvi:world_scan` → `rewindvi:world_entities` using `worldGetAll` for `world_only` Time Stop) with `RewindVI.luau`. Saves write to a unique `<path>.<pid>.<seq>.tmp` file, flush, and commit via `MoveFileExW(REPLACE_EXISTING|WRITE_THROUGH)` → `ReplaceFileW` (handles readers that hold `FILE_SHARE_READ|WRITE|DELETE`) → `MoveFileExW(REPLACE_EXISTING)` with bounded retry backoff (`{5, 10, 15, 25, 40, 60} ms`) and a guarded in-place fallback only for non-readonly, non-reparse sharing conflicts. Failures report exact Win32 codes (e.g. `rename_failed:5`) in `ViceHook.log`, status bar, and toast. A recursive `CRITICAL_SECTION` serializes concurrent or re-entrant events.

### Probe, HUD, and telemetry

- **Probe** runs once per game build (`probe_build_id = 1794606036`) as four non-blocking stages spread over ticks, restoring everything it touched: (1) clock granularity (`ms` vs `us`), (2) `SET_TIME_SCALE` safety across candidates `{0.0, 1e-4, 1e-3}`, (3) kinematics unit checks and quaternion accuracy, (4) Focus calibration (slot, `m_max`, multiplier flag) and a single FX/audio pass. Results are cached under `rewindvi_probe_v1`.
- **Dev HUD** refreshes at `REFRESH_INTERVAL_S = 0.25 s` (~4 Hz) with cached text lines and a per-state accent color; default toast duration is `3.0 s`, and the Focus badge lingers for `3.0 s`. Draw errors are rate-limited to once per `5.0 s`. Log lines are truncated at `240` characters.
- **Telemetry** prints compact stats every `perf_log_interval_s = 10.0 s`: `[RewindVI][PERF] st=... hz=... avg=...ms max=...ms mem=...KB S=... W=... B=... seg=...` (buffer fill, segments, freeze drift, or Slow-Mo telemetry). `self_test_error_trigger` (default `false`) injects a one-off tick error to exercise recovery.

## Uninstall

Run `Uninstall.bat` (or `install.bat -Uninstall`; accepts `-ModsFolder <dir>`, `-DryRun`, `-Verbose`, `-Yes`). Interactive `Uninstall.bat` shows the launcher picker and asks for confirmation before removing:
- `<mods>\scripts\RewindVI.luau`
- `<mods>\scripts\lib\rewindvi_*.luau` (non-reparse files only)
- `<mods>\RewindVI_INI.asi`
- `<mods>\RewindVI.version`
- matching `%LOCALAPPDATA%\RewindVI\path.txt`

Preserved automatically: `scripts\RewindVI.ini`, `ViceHook.dll`, `ViceLuau.asi`, `ViceMenu.asi`, `RewindVI-backup\`, and all other mods or unrelated files in `scripts\lib\`.

Manual uninstall: delete the files listed above and restore any backed-up files from `<mods>\RewindVI-backup\` if desired.

## If something is wrong

- Nothing happens in game — open `ViceHook.log` in the `mods` folder and look for `[RewindVI]` lines.
- `INI save FAILED: <reason>:<win32>` — make sure `RewindVI_INI.asi` is installed beside `ViceHook.dll` and `scripts\RewindVI.ini` is not read-only or exclusively locked (Win32 `5` = access denied / read-only, `32` = sharing violation). Settings remain mirrored in `scripts\.data\RewindVI.json`.
- Installer refuses with exit code `8` — close the game before updating `RewindVI_INI.asi`, or check that the file is not locked, read-only, a directory, or a reparse point.
- The game crashed — `ViceHook-crash.txt` in the `mods` folder names the script that crashed.
- Time is stuck or the world behaves strangely — press `Delete` (or `RB` + `LB` + `BACK` on gamepad) for Panic.
- Menu blocks unexpected movement or stick axes — close the menu (`Esc` / `B` / `\`) or press Panic (`RB` + `LB` + `BACK`) to stop blocking immediately.
- Opening the menu with the gamepad chord (`LB` + `RS`) also pulls out the in-game phone — known issue, see [Verified in game](#verified-in-game).

## Tested on

| | |
|---|---|
| Device | GIGABYTE G6X9MG laptop, 15.7 GB RAM |
| OS | Windows 11 Enterprise 10.0.28000 (build 28000), 64-bit |
| CPU | 13th Gen Intel Core i7-13650HX (14 cores / 20 threads) |
| GPU | NVIDIA GeForce RTX 4050 Laptop GPU (driver 32.0.16.1742) + Intel UHD Graphics (driver 32.0.101.5542) |
| Game layer | VODKA 0.8.1 (`vodka-launcher.exe`) |
| ViceHook | 0.28.1 (release `ee5d52a`) — `ViceHook.dll` + `ViceLuau.asi` in `%LOCALAPPDATA%\VODKA\mods` |
| Shell / tools | Windows PowerShell 5.1.28000.3614, `curl.exe` 8.22.0 (built into Windows), Git 2.55.0, Python 3.14.7, MinGW-w64 `gcc` (C11) |
| Mod build | RewindVI 1.1.2 (Rewind marked in development / disabled), Luau 0.751 (`tools\fetch_luau.ps1` installs `luau.exe`, `luau-compile.exe`, `luau-analyze.exe` into `tools\bin\`; the binaries are not committed), `RewindVI_INI.asi` (`143,135 B`, `KERNEL32.dll` + CRT only) |
| Offline checks | `tools\check_luau.ps1` (16 `.luau` files, UTF-8 no BOM, `< 256 KiB`, compile + analyze), 10 Luau unit test suites (**47,279** assertions, 0 failed: `test_clock` 104, `test_config_hud_menu` 331, `test_core_features` 96, `test_fsm` 408, `test_keys_ini` 1201, `test_math3d` 43035, `test_natives` 435, `test_rewind_bm_ts` 292, `test_ringbuf` 1219, `test_slowmo` 158), C bridge test `build\test_ini_bridge.exe` (**433 passed, 0 failed**) |
| CI workflow | GitHub Actions `.github/workflows/release.yml`: fetches Luau 0.751 via `tools\fetch_luau.ps1`, builds `RewindVI_INI.asi`, runs C + Luau tests, packages ZIP + `SHA256SUMS.txt`, runs smoke test on `windows-latest` (`pwsh`), publishes with `gh` on `ubuntu-latest` |

What the isolated Windows PowerShell 5.1 smoke test covers: CRLF/no-BOM/ASCII checks on `.bat`, no-BOM and AST parse on `.ps1`, YAML validation, unsafe URL rejections (`http://`, non-GitHub hosts, embedded credentials), dry-run, fresh install with `RewindVI_INI.asi` SHA-256 verification and identical-ASI hot-reload skip, rollback on failure, stale lib prune + backup, older ViceHook prompt (`n` keeps, live `y` download + backup verified), up-to-date no-op, real newer-release update preserving `RewindVI.ini` and other mods, corrupt SHA-256 / wrong size / Zip-Slip / Unix symlink / tampered ASI rejection, single window pause and `REWINDVI_NO_PAUSE=1`, uninstall preservation, missing-files prompt (`n`/`y`), special characters and spaces in mods paths (`(test) & [1]`, `mods&a^b!c`), locked/directory `RewindVI_INI.asi` rejection, and `tools\deploy.ps1`.

## Verified in game

Verified in game by the maintainer on **GTA VI `1.0.2.1` (build `1794606036`)**, **VODKA `0.8.1`**, **ViceHook `0.28.1`** (`ViceHook.dll` + `ViceLuau.asi`), **Luau `0.751`**, and **RewindVI `1.1.2`** (`RewindVI_INI.asi` `143,135 B`) on the GIGABYTE G6X9MG laptop / Windows 11 build `28000` listed above:

- **`RewindVI_INI.asi` handshake and save path** — `[RewindVI_INI] ready` at startup, settings persist in `scripts\RewindVI.ini`, and `ViceHook.log` shows no `INI save FAILED` lines.
- **Settings UI (`ui_mode = vicemenu | native`) and input blocking** — only the configured UI loads (`\` / `0xDC` default in both modes); gameplay controls are blocked every frame while open except camera look and walking, and closing the menu restores normal controls.
- **`Alt` clean tap-release** — Slow-Mo toggles on a plain tap and ignores `Alt+Tab` / `Alt+Enter`.
- **Time Stop (`all` / `world_only`), Slow-Mo (Jason & Lucia), Bookmarks, and Panic** — verified in game on the versions listed above; `Delete` returns the world to normal from every state.
- **Rewind** — temporarily disabled (`REWIND_ENABLED = false`, marked `[In Dev]` / `RW: IN DEV`) while under development; the modules remain in `src\lib\` for contributors.

**Known issue (gamepad):** opening the Settings menu with `LB` + `RS` may also pull out the in-game phone on some layouts. Close it with `B` / `Back`; opening the menu with the keyboard (`\`) does not trigger it.

## License and disclaimer

Unofficial, fan-made mod. Not affiliated with Rockstar Games or Take-Two. Story mode only, use at your own risk. MIT licensed — see [`LICENSE`](LICENSE).
