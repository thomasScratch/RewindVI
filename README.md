# RewindVI

Rewind, stop, and slow down time in GTA VI story mode.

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
   - ViceHook runtime files come from the official [ViceHook releases](https://github.com/0x000NULL/vicehook/releases), not from this project's repository. In `ui_mode = vicemenu`, missing `ViceHook.dll` / `ViceLuau.asi` / `ViceMenu.asi` are downloaded from the latest release. In `ui_mode = native`, `ViceMenu.asi` and `ViceLua.asi` are **never** downloaded or installed (and if `ViceHook.dll` and `ViceLuau.asi` already exist locally, no network request is made). If installed ViceHook binaries are older than the latest release, the installer asks before replacing them (`-Yes` answers yes) and refuses mixed versions if you decline while another binary is missing.
   - Writes use atomic `.tmp` staging with rollback on failure. If any install step fails, `install.bat` prints the error reason along with step-by-step manual installation instructions.
   - Options: `install.bat [PATH]`, `-ModsFolder DIR`, `-UiMode vicemenu|native`, `-Uninstall`, `-RemoveDeps`, `-KeepDeps`, `-Update` (no-op compat), `-DryRun`, `-Verbose`, `-Yes`, `-Help`, `/?`.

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
| Rewind (hold) | `T` | `RB` + `A` |
| Rewind speed | `-` / `=` | `DOWN` / `UP` |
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
- While the Settings menu is open, keyboard `Delete` clears the selected bind instead of triggering Panic; `RB` + `LB` + `BACK` stays active unless capturing a bind.

## Features

- **Time Stop** — two modes (`time_stop_mode`): **`all`** (default) freezes the player, player's vehicle, and the world (plus optionally up to 16 tracked world vehicles); **`world_only` *(in development — requires `[General] experimental = done` in `RewindVI.ini`)*** lets the player walk and drive freely while pausing the clock and running a zero-alloc 4-pool freeze engine inside `RewindVI_INI.asi` (`worldGetAll`, up to `1024` vehicles, `1024` peds, `2048` objects, and `256` pickups, 10 Hz discovery / 60 Hz re-assert, `500 ms` watchdog), with automatic unfreezing when entering a frozen car, post-exit grace protection so exiting a car never freezes it mid-animation, and velocity restoration on exit.
- **Persistent Slow-Mo** — player-controlled slow motion that stays enabled across actions that normally cancel Focus, works for both **Jason and Lucia** (per-character Focus profile caching and `IS_PLAYER_SWITCH_IN_PROGRESS` pause/resume), and pauses/resumes through death, character switch, or mover changes. Adjust speed live from `0.05×` to `1.00×` (default `0.30×`, step `0.05×`) without overwriting `RewindVI.ini` (INI updates only from the Settings UI). Uses continuous `timescale` by default; optional `focus` backend suppresses Focus screen/audio effects and keeps the meter pinned.
- **Rewind** — enabled by default (hold `T` or `RB+A`, no `experimental = done` gate and no `player`/`world` mode split). Rewinds the player and nearby vehicles, peds, and objects together on a unified pure-Luau per-entity timeline (default `15.0 s` horizon, configurable `2.0–60.0 s`) using ViceHook natives only, with live speed presets (`-` / `=` or D-pad `DOWN` / `UP`). See [Rewind](#rewind) for scope and limits vs direct memory-hook mods.
- **Bookmarks & Return Velocity** — 10 persistent slots (`0..9`) with a **Keep / Zero** return velocity toggle (`preserve_velocity`: keep saved momentum `kinetic` or arrive stopped `static`) and 7 configurable post-restore actions (`post_repair_vehicle`, `post_heal_player`, `post_clear_wanted`, `post_refill_stamina`, `post_refill_focus`, `post_extinguish_fire`, `post_flip_upright`).
- **Settings UI (`ui_mode = vicemenu | native`)** — loads strictly one settings interface from `scripts\RewindVI.ini` (both default to `\` / `0xDC`): `vicemenu` registers a `ViceMenu > Plugins > RewindVI` page via `RewindVI_INI.asi` (14 direct keyboard `key_*` choice rows, gamepad target/capture/clear actions, 3 s two-click `Reset Defaults` guard, `menu_opened`/`menu_closed` hotkey suppression; never loads `rewindvi_menu.luau`), while `native` lazily loads the plain, unstyled top-left Luau overlay (no ViceMenu, no mouse cursor; skips `menuPageAdd` and ViceMenu event subscriptions completely).
- **Toggleable Dev HUD** — compact corner status card with state, buffer fill/spans, bookmark slot + velocity policy, Slow-Mo telemetry, probe progress, and dev metrics (`hz`, `avg` ms, `mem` KB, `seg`), plus auto-expiring toasts. Toggle from the Settings menu or with `Shift+End` / `LB+LS`.
- **Menu Input Blocking** — while the Settings menu is open (plus a `0.15–0.50 s` close-edge grace window until close keys release), `RewindVI_INI.asi` blocks game controls **every game frame** (not just on ~25 Hz Luau ticks) using `blockGameInput`, `blockGameKey`, and the `84`-control table except the `12` camera-look and walking/movement controls, and gameplay hotkeys are isolated so navigating (including arrows) or rebinding never triggers unintended game actions like the phone.
- **`RewindVI.ini` Persistence** — human-readable INI settings stored at `<mods>\scripts\RewindVI.ini` through the companion `RewindVI_INI.asi` bridge, mirrored to `scripts\.data\RewindVI.json` via `vise.storage`.
- **Stability & Recovery** — `pcall`-wrapped tick loop and per-step cleanup on error, panic, or unload; clock epoch-reset protection for long idle gaps; deferred Focus re-enable timers; debounced saves; atomic INI writes with retry/backoff and error codes; and installer backup/rollback.
- **Panic** — one key (`Delete` or `RB+LB+BACK`) puts the world back to normal, whatever state the mod is in.

## Settings

With `RewindVI_INI.asi` installed beside `ViceHook.dll`, settings are stored in `<mods>\scripts\RewindVI.ini` (and mirrored to `scripts\.data\RewindVI.json`). You can edit the file directly or use the in-game Settings menu (`\` / `LB+RS`).

Sections:
- `[General]` — `ui_mode` (`vicemenu` | `native`), `experimental` (`off` default | `done` to explicitly opt into **`world_only` Time Stop**; Rewind no longer requires it), `dev_hud_visible`, `preserve_velocity`, `world_max_entities` (default `48`, max `64`), `world_scan_radius` (default `120.0`), `time_stop_freeze_world`, `probe_enabled`, `probe_build_id`, `perf_log_interval_s`
- `[TimeStop]` — `mode` (`all` default | `world_only` *requires `experimental = done`*)
- `[SlowMo]` — `backend` (`timescale` | `focus`), `speed` (`0.05`–`1.00`), `speed_step` (`0.01`–`0.25`), `keep_on_action`, `restore_meter_on_exit`
- `[Rewind]` — `speeds` (default `0.5, 1.0, 2.0, 4.0`), `speed_idx`, `horizon_s` (default `15.0` s, `[2.0, 60.0]`), `anim_mode` (`kinematic_vel` | `frozen`)
- `[Bookmark]` — `slot` (`0`–`9`), `in_veh_policy` (`teleport_vehicle` | `exit_vehicle`), `distant_m`, `timeout_s`, `post_repair_vehicle` (`true`), `post_heal_player` (`true`), `post_clear_wanted` (`false`), `post_refill_stamina` (`false`), `post_refill_focus` (`false`), `post_extinguish_fire` (`false`), `post_flip_upright` (`false`)
- `[Keybinds]` — human-readable Win32 key names (`None` = unbound; side-specific Shift/Ctrl/Alt normalize to generic modifiers)
- `[Gamepad]` — up to 3-button combos joined with `+` (e.g. `RB+Y`, `RB+LB+BACK`, or `None`; Xbox/PS aliases accepted)

Notes:
- Anti-lockout validation prevents unbinding both keyboard and gamepad for `menu` or `panic`.
- Bookmarks (`rewindvi_bookmarks_v1`) and probe calibration (`rewindvi_probe_v1`) are stored in `vise.storage` (`scripts\.data\RewindVI.json`).
- Legacy keys (`hud_visible`, `timescale_factor`, `bookmark_mode`, `speed_down`/`speed_up`) remain accepted when loading existing configs. Removed keys (`[General].world_stream_enabled`, `[Rewind].mode`, and `rewind_mode`) are silently ignored on load with no errors or warnings and are not re-serialized.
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
| `rewindvi_ringbuf.luau` | Unified per-entity variable-length timeline, auxiliary histories, and vehicle damage helpers (pure Luau) |
| `rewindvi_fsm.luau` | 5-state machine |
| `rewindvi_timestop.luau` | Time Stop (`all` and `world_only` Free Player / Frozen World modes) |
| `rewindvi_rewind.luau` | Unified pure-native rewind capture, playback, restore, and post-exit recovery |
| `rewindvi_slowmo.luau` | Persistent Slow-Mo (`timescale` + `focus` backends) and FX suppression |
| `rewindvi_bookmark.luau` | Bookmark save/restore and return velocity policy |
| `rewindvi_hud.luau` | Toggleable Dev HUD overlay (`FROZEN(ALL)` / `FROZEN(WORLD)`) and toasts |
| `rewindvi_menu.luau` | Unstyled Settings menu, bind capture, close-edge grace state |
| `RewindVI_INI.asi` | Native Win32 bridge (`src\bridge\rewindvi_ini_bridge.c`, `KERNEL32.dll` + CRT only) for atomic `scripts\RewindVI.ini` read/write, per-frame menu input lock (`500 ms` watchdog), 4-pool 60 Hz `world_only` freeze engine, optional ViceMenu plugin page (`ui_mode = vicemenu` only), and read-only `worldGetAll` entity scan |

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

### Rewind timeline

`rewindvi_ringbuf.luau` implements a pure-Luau (zero game calls) **unified per-entity variable-length timeline** using sliding-head O(1) compacted deques (no global fixed-stride binary ring buffer and no self/world horizon skew):

- **Horizon & eviction:** single configurable `horizon_s` (default `15.0 s`, clamped `[2.0, 60.0]`), `DEFAULT_MAX_TRACKS = 256` (pinned-preserving distance/LRU eviction), `K_MAX_TRACK_SAMPLES = 400` per track, and `K_GONE = 1.0 s`. Trimming preserves a bracket sample straddling the horizon cutoff (`second.t <= t - horizon_s`). Tracks reset automatically on non-nil `model`/`kind` change to guard against recycled handles.
- **Velocity & teleport rules:** backward finite-difference linear (`vx, vy, vz`) and angular (`wx, wy, wz`) velocities are derived only when `M.moved(prev, curr)` holds (`dist <= 30.0 m`, or `is_veh` with `dist <= 90.0 * dt`), preventing fake spikes across teleports. Gaps longer than `k_gone` return `nil` except `drove_off` (moving non-rail vehicles).
- **Auxiliary histories:** sliding-head deques trimmed and truncated alongside all tracks: `moments` (cap `128`: clock date/time, wanted stars/score), `loadout` (cap `512`: held weapon, shallow-copied ammo map, clip), and `shots` (cap `1024`: camera poses; snaps rather than blending across cuts `> 8.0 m`).
- **Interpolation & multi-rewind:** discrete flags come from the older sample; rotation uses wrapped ZXY Euler lerp when `|Δ| <= 1.0 rad` and shortest-hemisphere quaternion nlerp otherwise, with NaN/Inf guards. `cut(t_cursor)` discards undone future samples across every track and auxiliary history on exit.

### Rewind

Rewind is enabled by default on `fix/rewind` (hold `T` or `RB+A`; no `experimental = done` gate and no `player`/`world` mode split). Speed adjusts via `-` / `=` (or D-pad `DOWN` / `UP`) across configured `speeds` (`0.5×, 1.0×, 2.0×, 4.0×` default), clamping `t_cursor` to `oldest_t(player_key)`.

- **Capture (`record_tick`):** advances a monotonic clock (`dt` clamped to `[0, 0.1]`) with a `4.0 s` startup settle guard. Resets history on invalid/dead player, `IS_SCREEN_FADED_OUT`, player entity switch, discontinuity/bookmark jump, or `> 100 m` teleport (preserves history on `frozen_bound`). Samples the player, current vehicle, and camera shot every frame; `loadout` every `0.05 s`; `moments` every `0.25 s`; `rewindvi:world_scan` requests every `0.40 s` (`120 m` default radius, capped `<= 64`/kind); and 3-pass sampling budgets (objects `0.05 s` moving / `0.40 s` `at_rest` in their own pass so crowds never starve props, close peds/vehicles `<= 45 m` at `0.05 s`, mid `45–100 m` at `0.12 s` and far `100–200 m` at `0.30 s` round-robin). Calls `SET_VEHICLE_WHEELS_CAN_BREAK(v, false)` once per newly tracked vehicle and caches damage (`0.25 s` or delta), auto-detecting GTA VI's `0..1` vs `0..1000` health scale and inverted `loosen_parts` (`1.0` = intact).
- **Playback (`enter` / `tick`):** requires an alive player and at least `0.2 s` of history. Calls `look_once_more()`, sets player invincible, mutes living non-player peds (`SET_BLOCKING_OF_NON_TEMPORARY_EVENTS`), snapshots `_IS_ENTITY_FROZEN`, and builds `active` ordered **vehicles → objects → peds**. Each tick applies `SET_TIME_SCALE(0.1)`, event suppression, zero density multipliers, cam-shake stop, distance strides (`80 m` / `130 m`), fail-closed player handle validation (safe skip for vanished/recycled NPCs, vehicles, or objects), dynamic player ped/vehicle transitions, hierarchical `repair_for` / `harder_before` / `wholer_before` damage restore (avoids wiping pre-existing dents/burst tyres) with `STOP_ENTITY_FIRE(true, true)` + deduped `STOP_FIRE_IN_RANGE`, door epsilon `0.03`, `FIX_OBJECT_FRAGMENT`, revive ordering (decals + coords/rot before `RESURRECT_PED` + `REVIVE_INJURED_PED`), ped unseat at `z - 1.0`, `combo_clamp_t = t_clock - 0.05` loadout clamp with `_HIDE_PED_WEAPONS(ped, 2, true)` unarmed workaround, calm wanted-level clearing, midnight clock guard, and seat-boundary scripted camera handoff.
- **Exit & recovery (`exit` / `post_exit_step`):** flushes `apply(t_cursor, true)`, marks object wake physics (`not is_still`), releases camera/invincibility/time scale and thaws only non-`game_frozen` entities, yields one frame (`WAIT(0)`) before restoring velocity, re-stops fire and re-applies loadout, runs Pass 1 (`push_queue` `0.15 s` velocity retry, `start_queue` `1.5 s` engine stall recovery, `preserve_velocity` for player, `TASK_WANDER_STANDARD` / `TASK_VEHICLE_DRIVE_WANDER(..., 0x104083, false)` for revived NPCs) and Pass 2 (`SET_VEHICLE_FORWARD_SPEED` on straight motion), updates Time Stop anchors cleanly when returning to `FROZEN` (`ts:enter` before `rw:exit` anchor update), calls `timeline:cut(t_cursor)`, and holds `0.4 s` deaf / `1.0 s` calm release windows. If `rw:tick()` fails, rewind aborts immediately and the FSM rolls back to the prior state (`IDLE`, `FROZEN`, or `SLOWMO`) instead of getting stuck in `REWINDING`.

**Scope & limitations (vs Tenet-VI):** RewindVI runs purely via Luau + ViceHook natives (no C++ game-memory hooks or detours). Not implemented:
- D3D12 visual FX / trailing copies
- Reversed PCM audio
- Direct `1.0.2.1` memory-offset/detour features (skeleton/bone/cloth pose rewind, CPU particle/smoke/fire replay, explosion detours/undo, deep ped-task/vehicle-AI tree copies, police force records/sightings beyond wanted stars/score, outfit/wardrobe state, stat/profile/relationship rollback, train rail-speed bypass, fuel/lights/wheel-spin/decal-burn undo, and projectile/bullet pools)
- Post-death rewind (death resets history)
- Despawned traffic respawn or stranger vehicle deletion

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

- **Native menu (`rewindvi_menu.luau`, `ui_mode = native` only)**: plain dark panel drawn directly via `vise.ui.draw_rect` / `draw_text` (`14`-row scroll window, zero mouse, zero ViceMenu). Config changes debounce-save after `0.5 s`; bind changes save immediately. `capture` polls Win32 VKs (skipping mouse, `Esc`, Win/Apps, IME, and ViceLuau's gamepad VK leak range `0xC3..0xD2`) and up to 3-button gamepad combos with a `5.0 s` timeout.
- **ViceMenu integration (`ui_mode = vicemenu` only)**: `rewindvi_menu.luau` is never loaded. `RewindVI_INI.asi` registers `ViceMenu > Plugins > RewindVI` (opened directly by `\` / `0xDC` via `menuPageOpen`) with all 14 keyboard `key_*` choice rows (105 keys), gamepad target/capture/clear controls, and a 3 s two-click `Reset Defaults` guard; `RewindVI.luau` subscribes to `menu_opened` / `menu_closed` so gameplay hotkeys never leak through ViceMenu.
- **Control blocking (`RewindVI_INI.asi` + `rewindvi_natives.luau`)**: runs inside a `scriptWait(0u)` loop on the game script thread driven by a `150 ms` `rewindvi:menu_lock` heartbeat with an automatic **`500 ms` watchdog** (fails open on unload/error/stall), blocking game controls every frame except the `12` camera-look and walking/movement control IDs.
- **INI, world-freeze & world-scan bridge (`RewindVI_INI.asi` / `rewindvi_ini.luau`)**: handles atomic `scripts\RewindVI.ini` read/write (`MoveFileExW` → `ReplaceFileW` → fallback with retry backoff and exact Win32 error codes), the zero-alloc 4-pool 60 Hz `world_only` freeze engine (`rewindvi:world_freeze` / `rewindvi:world_freeze_stats`), and read-only `worldGetAll` scans (`rewindvi:world_scan` → `rewindvi:world_entities` with `veh`, `ped`, and `obj` arrays). A recursive `CRITICAL_SECTION` and atomic `g_inflight` drain keep unload/reload race-free.

### Probe, HUD, and telemetry

- **Probe** runs once per game build (`probe_build_id = 1794606036`) as four non-blocking stages spread over ticks, restoring everything it touched: (1) clock granularity (`ms` vs `us`), (2) `SET_TIME_SCALE` safety across candidates `{0.0, 1e-4, 1e-3}`, (3) kinematics unit checks and quaternion accuracy, (4) Focus calibration (slot, `m_max`, multiplier flag) and a single FX/audio pass. Results are cached under `rewindvi_probe_v1`.
- **Dev HUD** refreshes at `REFRESH_INTERVAL_S = 0.25 s` (~4 Hz) with cached text lines and a per-state accent color; default toast duration is `3.0 s`, and the Focus badge lingers for `3.0 s`. Draw errors are rate-limited to once per `5.0 s`. Log lines are truncated at `240` characters.
- **Telemetry** prints compact stats every `perf_log_interval_s = 10.0 s`: `[RewindVI][PERF] st=... hz=... avg=...ms max=...ms mem=...KB S=... W=... B=... seg=...` (buffer fill, segments, freeze drift, or Slow-Mo telemetry). `self_test_error_trigger` (default `false`) injects a one-off tick error to exercise recovery.

## Uninstall

Run `Uninstall.bat` (or `install.bat -Uninstall`; accepts `-ModsFolder <dir>`, `-RemoveDeps`, `-KeepDeps`, `-DryRun`, `-Verbose`, `-Yes`, `-Help`). Both scripts show the launcher picker, verify no game lock or reparse point blocks removal, remove RewindVI's core files (`scripts\RewindVI.luau`, non-reparse `scripts\lib\rewindvi_*.luau`, `RewindVI.version`, and matching `%LOCALAPPDATA%\RewindVI\path.txt`), and then prompt **separately** for `.asi`/`.dll` dependencies:
- `Delete RewindVI_INI.asi? [Y/n]` (RewindVI-specific companion bridge; Enter removes, EOF keeps)
- `Also delete shared ViceHook dependencies (...)? [y/N]` (only lists files actually present — scans `mods\`, `plugins\`, `scripts\`, `scripts\lib\`, `scripts\packages\` and warns if other mods are detected; safe default `N`)

Preserved automatically: `scripts\RewindVI.ini`, `scripts\.data\RewindVI.json`, `ViceHook.ini`, `ViceMenu.ini`, `RewindVI-backup\`, and all unrelated mods.

Manual uninstall: delete the RewindVI files listed above and restore any backed-up files from `<mods>\RewindVI-backup\` if desired.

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
| Mod build | RewindVI (`fix/rewind` branch, unified Rewind enabled by default), Luau 0.751 (`tools\fetch_luau.ps1` installs `luau.exe`, `luau-compile.exe`, `luau-analyze.exe` into `tools\bin\`; the binaries are not committed), `RewindVI_INI.asi` (`142,585 B`, `KERNEL32.dll` + CRT only) |
| Offline checks | `tools\check_luau.ps1` (16 `.luau` files, UTF-8 no BOM, `< 256 KiB`, compile + analyze), 10 Luau unit test suites (`test_clock`, `test_config_hud_menu`, `test_core_features`, `test_fsm`, `test_keys_ini`, `test_math3d`, `test_natives`, `test_rewind_bm_ts`, `test_ringbuf`, `test_slowmo`), C bridge test `build\test_ini_bridge.exe` (`430 passed, 0 failed`) |
| CI workflow | GitHub Actions `.github/workflows/release.yml`: fetches Luau 0.751 via `tools\fetch_luau.ps1`, builds `RewindVI_INI.asi`, runs C + Luau tests, packages ZIP + `SHA256SUMS.txt`, runs smoke test on `windows-latest` (`pwsh`), publishes with `gh` on `ubuntu-latest` |

What the isolated installer/uninstaller smoke test covers: CRLF/no-BOM/ASCII checks on `.bat`, no-BOM and AST parse on `.ps1`, YAML validation, unsafe URL rejections (`http://`, non-GitHub hosts, embedded credentials), dry-run without interactive hang, `native` mode skipping `ViceMenu.asi` downloads, offline `vicemenu` missing-`ViceMenu.asi` failure, mixed-version refusal, fresh install with `RewindVI_INI.asi` SHA-256 verification and identical-ASI hot-reload skip, rollback on failure, stale lib prune + backup, older ViceHook prompt, up-to-date no-op, update preserving `RewindVI.ini` and other mods, corrupt SHA-256 / wrong size / Zip-Slip / Unix symlink / tampered ASI rejection, single window pause and `REWINDVI_NO_PAUSE=1`, separate `.asi`/`.dll` dependency prompts and other-mods warnings in both `Uninstall.bat` and `install.bat -Uninstall` (handling missing `ViceMenu.asi`, `-RemoveDeps`/`-KeepDeps`, EOF safe keep), special characters and spaces in mods paths (`(test) & [1]`, `mods&a^b!c`), junction exit `4`, and locked/directory `RewindVI_INI.asi` exit `8`.

## Verified in game

Verified in game by the maintainer on **GTA VI `1.0.2.1` (build `1794606036`)**, **VODKA `0.8.1`**, **ViceHook `0.28.1`** (`ViceHook.dll` + `ViceLuau.asi`), **Luau `0.751`**, and **RewindVI `1.1.2`** (`RewindVI_INI.asi` `143,135 B`) on the GIGABYTE G6X9MG laptop / Windows 11 build `28000` listed above:

- **`RewindVI_INI.asi` handshake and save path** — `[RewindVI_INI] ready` at startup, settings persist in `scripts\RewindVI.ini`, and `ViceHook.log` shows no `INI save FAILED` lines.
- **Settings UI (`ui_mode = vicemenu | native`) and input blocking** — only the configured UI loads (`\` / `0xDC` default in both modes); gameplay controls are blocked every frame while open except camera look and walking, and closing the menu restores normal controls.
- **`Alt` clean tap-release** — Slow-Mo toggles on a plain tap and ignores `Alt+Tab` / `Alt+Enter`.
- **Time Stop (`all` / `world_only`), Slow-Mo (Jason & Lucia), Bookmarks, and Panic** — verified in game on the versions listed above; `Delete` returns the world to normal from every state.
- **Rewind (unified pure-native rewrite on `fix/rewind`)** — enabled by default and covered by offline unit tests only; **not yet re-verified in game**.

**Known issue (gamepad):** opening the Settings menu with `LB` + `RS` may also pull out the in-game phone on some layouts. Close it with `B` / `Back`; opening the menu with the keyboard (`\`) does not trigger it.

## Acknowledgments

Thanks to **Wilnox23** and [**Tenet-VI**](https://github.com/Wilnox23/Tenet-VI) for sharing the research, design patterns, and GTA VI-specific lessons that shaped RewindVI's unified rewind rewrite:

- Per-entity variable-length timeline model with bracket preservation, `droveOff` gap interpolation, and `moved()` teleport guards
- 3-pass sampling budgets (protecting objects from crowd starvation) and `atRest` polling
- Hierarchical `repairFor` / `harderBefore` vehicle damage restoration (avoiding wiping pre-existing dents or burst tyres, handling GTA VI's `0..1` health scale and inverted `loosenParts` semantics)
- `WAIT(0)` thaw-before-velocity handoff, post-exit velocity retry, and engine stall recovery
- Vehicle-first occupant ordering during playback
- `STOP_ENTITY_FIRE(true, true)` and `SET_VEHICLE_WHEELS_CAN_BREAK(false)` fixes
- Revive coords-before-resurrect ordering
- Event suppression and calm wanted-level clearing
- Loadout clamping and the `_HIDE_PED_WEAPONS` unarmed workaround
- Camera seat-boundary handoff
- GTA VI driving style `0x104083`
- `cut(cursor)` truncation for multi-rewind integrity

RewindVI **did not copy Tenet-VI's GPL-3.0 source code, D3D12 visual FX, or reversed audio** — only the algorithms, logic, and GTA VI behavioral lessons were independently re-implemented in Luau for ViceHook natives.

Additional credits:
- [**`modpapi/scripthook-vi`**](https://github.com/modpapi/scripthook-vi) (GTA VI NativeDB, **CC BY 4.0**) for the verified build-`1794606036` native hashes and parameter metadata referenced via Tenet-VI's vendored `SDK/inc/natives.h` and adapted into Luau entries in `src/lib/rewindvi_natives.luau`.
- **Ethan Aldrich** / ViceHook SDK (**MIT**) and [**`0x000NULL/vicehook`**](https://github.com/0x000NULL/vicehook) for the ViceHook runtime API.

## License and disclaimer

Unofficial, fan-made mod. Not affiliated with Rockstar Games or Take-Two. Story mode only, use at your own risk. MIT licensed — see [`LICENSE`](LICENSE).
