# Contributing to RewindVI

Thank you for helping improve **RewindVI** (offline story-mode time control mod for GTA VI on PC via ViceHook `0.28.1+`).

Before opening a pull request, read [`README.md`](README.md) for current features and packaging behavior, and start at [`docs/README.md`](docs/README.md) when looking up architecture, math proofs, ViceHook API quirks, or verified natives. AI coding agents should also follow [`AGENTS.md`](AGENTS.md).

## Scope and Ground Rules

- **Offline story mode only.** Targets GTA VI `1.0.2.1` (Xbox Series build `1794606036`) through Tequila (primary), VODKA, or compatible launchers with a `mods` folder.
- **Keep changes clean-room and MIT-compatible.** RewindVI is licensed under [`LICENSE`](LICENSE) (MIT). Do not copy source code from GPL-licensed projects (such as Tenet-VI) or other third-party mods. Credit reference metadata (for example `modpapi/scripthook-vi`, CC BY 4.0) when adding native signatures or hashes.
- **Do not touch unrelated user data.** Never modify save files, `ViceHook.ini`, or other mods (`Kerosene.asi`, `fight_club.dll`, `homestead.dll`) from code, scripts, or installers.
- **Do not commit local toolchains, builds, or secrets.** `tools/bin/*.exe`, `build/`, `dist/`, `.env`, and local scratch/reference checkouts belong outside git.
- **Keep pull requests focused.** One feature, fix, or refactor per PR is much easier to review and verify in game.

## Prerequisites

- **OS & Shell:** Windows 10 or 11 with Windows PowerShell 5.1 (or PowerShell 7 `pwsh`).
- **Luau `0.751` toolchain:** Installed locally (not committed) via:
  ```powershell
  .\tools\fetch_luau.ps1
  ```
  This downloads and SHA-256 verifies `luau.exe`, `luau-analyze.exe`, and `luau-compile.exe` into `tools\bin\`.
- **x86_64 MinGW-w64 (`gcc`, `g++`, `objdump`):** Required to compile `build\RewindVI.asi` and run the C / C++17 test suites.
- **Python 3:** Required for native DB search (`tools/search_natives.py`), math checks (`tools/math_analysis.py`), and docs/repo checks (`tools/verify_docs.py`).
- **In-game testing (for runtime changes):** Tequila Launcher (primary) or VODKA with ViceHook `0.28.1+` (`ViceHook.dll` + `ViceLuau.asi`, plus `ViceMenu.asi` if testing `ui_mode = vicemenu`).

## Repository Layout

| Path | Contents |
|---|---|
| `src/RewindVI.luau` | Entry point, tick loop, input/Alt guard, FSM wiring, IPC, HUD/probe glue, cleanup |
| `src/lib/rewindvi_*.luau` | 18 flat Luau modules loaded with `require("rewindvi_*")` |
| `src/bridge/` | C11 INI bridge & Split-Clock Time Stop (`*.c`) + unified ASI entry (`rewindvi_unified.cpp`) |
| `src/rewind/` | Modular C++17 native rewind engine (timeline, world, tasks, poses, explosions, particles, police, clothes, stats, audio) |
| `tests/` | 11 Luau unit suites (`test_*.luau`), 2 C suites (`test_ini_bridge.c`, `test_splitclock.c`), and 7 C++17 suites in `tests/rewind/` |
| `installer/` | `install.bat`, `Uninstall.bat`, `update.bat`, `vicehook.ps1`, `update.ps1` |
| `tools/` | Build, validation, deploy, native-search, math-verification, and parity scripts |
| `docs/` | Progressive-disclosure docs hub, architecture specs, native DB, ViceHook notes, and in-game test protocol |
| `.github/workflows/release.yml` | CI build, tests, packaging, and installer/updater smoke tests |

## Local Development Workflow

### 1. Validate and test Luau scripts

```powershell
# UTF-8-no-BOM, <256 KiB per file, bytecode compile, and luau-analyze with vise/WAIT stubs
.\tools\check_luau.ps1 -Path src

# Run all 11 offline Luau unit test suites
Get-ChildItem tests -Filter 'test_*.luau' -File | Sort-Object Name | ForEach-Object {
  .\tools\bin\luau.exe $_.FullName
  if ($LASTEXITCODE -ne 0) { throw "FAIL: $($_.Name)" }
}
```

### 2. Build and test the unified native plugin (`RewindVI.asi`)

```powershell
# Build build\RewindVI.asi and verify DLL imports + single export
.\tools\build_rewindvi_asi.ps1

# Compile and run C11 bridge & Split-Clock unit tests
gcc -std=c11 -O2 -Wall -Wextra -Werror -o build/test_ini_bridge.exe tests/test_ini_bridge.c src/bridge/rewindvi_splitclock.c -lkernel32
.\build\test_ini_bridge.exe

gcc -std=c11 -O2 -Wall -Wextra -Werror -o build/test_splitclock.exe tests/test_splitclock.c src/bridge/rewindvi_splitclock.c -lkernel32
.\build\test_splitclock.exe

# Compile and run all 7 C++17 rewind unit test suites
.\tools\test_rewind_parity.ps1 -SkipRef
# Optional (if you have a local Tenet-VI checkout for parity oracle comparison):
# .\tools\test_rewind_parity.ps1 -TenetDir <path-to-Tenet-VI>
```

### 3. Look up natives and verify docs/math

```powershell
# Search the 6,829-native database (never read docs/natives/index.json whole)
python tools/search_natives.py <query> [--ns ENTITY] [--regex] [--xbox-only] [--limit 25]

# Verify math proofs and self-tests
python tools/math_analysis.py --check

# Run repository documentation and smoke checks
python tools/verify_docs.py
```

### 4. Deploy to your local launcher

```powershell
# Runs check_luau.ps1 first, deploys flat scripts + build\RewindVI.asi to detected launchers
.\tools\deploy.ps1

# Prune stale rewindvi_*.luau modules or target a single mods folder
.\tools\deploy.ps1 -Clean
.\tools\deploy.ps1 -ModsFolder "D:\Apps\teqila\mods"
```

When upgrading an older two-ASI layout, `deploy.ps1` backs up and removes active legacy `RewindVI_INI.asi` and `RewindVI_Rewind.asi` files while leaving `*.bak` and `*.disabled` untouched. Close the game before deploying a changed `RewindVI.asi`.

## Coding Conventions and Invariants

### Line endings, encoding, and file limits

- **LF** for text files in git and working tree (enforced by `.gitattributes`).
- **CRLF** and **ASCII** for `*.bat` / `*.cmd` files (`cmd.exe` misparses bare LF, and CI rejects it).
- **No UTF-8 BOM** on `.luau`, `.ps1`, or `.bat` files. (In PowerShell 5.1, avoid `Set-Content -Encoding UTF8` — it writes a BOM.)
- Every `.luau` file must be **under `256 KiB`**.

### Luau (`vise.*`) scripts

- Use **flat modules** in `src/lib/rewindvi_*.luau` loaded with plain `require("rewindvi_*")`. Do **not** use `packages/<id>/` `@/` imports — ViceLuau's `Host::reload()` drops package metadata on reload.
- Target the **`vise.*`** API (Luau `0.751`), not Lua 5.4 (`vh.*`).
- Look up natives in [`docs/natives/hand-curated-timevi.md`](docs/natives/hand-curated-timevi.md) or via `tools/search_natives.py`. Never invent hashes, and never call poisoned aliases (`0xE43A0FAFD2A6321A`, `0x2142081B5B71B7FE`, `0x27306B56B7FA2D4E`). Prefer **hex hashes** `"0x..."` in hot loops.
- Respect ViceLuau VM limits (`16 MiB` RAM cap, `50,000,000` safepoint budget, `5 ms/frame` warning threshold, `20.2–33.7 Hz` jittered ticks). Pre-allocate `buffer` objects and scratch tables; avoid per-tick allocations.
- Compute real `dt` manually inside `on_tick`, check discontinuities (`raw_dt > 0.250`) **before** clamping, use `vise.wait(0)`, and compare wrapping `uint32` timestamps with `u32_diff`.
- Guard every entity handle (`handle_valid(h)` + `DOES_ENTITY_EXIST(h)` plus `model_u32` / slot checks where applicable).
- Wrap every tick/callback body in `pcall` → `force_cleanup()` (compensating for `Host::fail()` skipping `on_unload`), and put all restore logic inside **one** `vise.on_unload` handler with per-step `pcall`s.
- Never leave `FREEZE_ENTITY_POSITION(true)`, disabled collision/gravity, `SET_TIME_SCALE != 1.0`, paused clock, or timecycle/FX overrides active across error, panic, timeout, reload, or unload.
- Never record rewind snapshots while `FROZEN`, `REWINDING`, `TELEPORTING`, dead, or switching characters; never restore negated `-v` on rewind exit; never interpolate across discontinuities or segments.

### Native C/C++ plugin (`RewindVI.asi`)

- Keep `src/bridge/*.c` valid **C11** and `src/bridge/rewindvi_unified.cpp` + `src/rewind/*.cpp` valid **C++17** under MinGW-w64 (no MSVC-only extensions).
- All C/C++ test binaries must compile cleanly with `-Wall -Wextra -Werror`.
- Link statically with zero external runtime DLL dependencies (`libstdc++`, `libgcc`, `libwinpthread`) and **no `USER32.dll` PE import**. `build_rewindvi_asi.ps1` enforces strictly `KERNEL32.dll` + CRT imports and strictly **one** export: `rwvi_get_telem_ptr`.
- Guard game-memory hooks against build `1794606036`, resolve optional ViceHook exports dynamically via `GetProcAddress` (`0.28.1` compatibility), and drain in-flight IPC callbacks safely on unload/reload.
- Do not add a second `.asi` or `.dll` to the release payload — everything ships in the single `RewindVI/RewindVI.asi`.

### Keybinds and settings UI

- Keep default keybinds conflict-free (`\` / `0xDC` menu, `Z` / `PageUp` freeze, `Alt` / `PageDown` slow-mo, `T` rewind, `Home` / `End` bookmark, `Delete` panic). Avoid colliding with `F1–F12`, ViceHook `` ` `` / `Insert`, Kerosene `F4`, or ViceMenu/VODKA defaults.
- Preserve strict `ui_mode` separation: `vicemenu` never loads `rewindvi_menu.luau`, and `native` never downloads or depends on `ViceMenu.asi`.
- Maintain anti-lockout validation so `menu` and `panic` cannot both be unbound on keyboard and gamepad simultaneously.

### Installer and updater (`installer/`)

- Keep `install.bat`, `Uninstall.bat`, and `update.bat` ASCII, CRLF, and BOM-free; keep `*.ps1` BOM-free and AST-parse-clean.
- Use atomic `.tmp` staging with rollback on failure, preserve user `RewindVI.ini`, `*.bak`, `*.disabled`, and unrelated mods, and respect `REWINDVI_NO_PAUSE=1`.
- Preserve `rewindvi-release.json` `schema: 1` compatibility (additive fields only) and security checks (TLS 1.2/1.3, host allowlist, SHA-256 verification, Zip-Slip / symlink / ADS / duplicate-entry / single-ASI guards).
- Validate any installer changes against the smoke-test matrix in [`.github/workflows/release.yml`](.github/workflows/release.yml).

### Documentation

- Never edit `docs/natives/index.json` (5.3 MiB) by hand — regenerate with `python tools/build_natives_db.py` when raw data changes.
- When an in-game probe clarifies a native signature, polarity, or quirk, update [`docs/natives/hand-curated-timevi.md`](docs/natives/hand-curated-timevi.md) with the measured evidence.

## In-Game Verification

Offline tests and static analysis are **necessary, not sufficient** for gameplay changes.

1. Follow tests **T1–T6** in [`docs/verification/ingame-test-protocol.md`](docs/verification/ingame-test-protocol.md) across **two fresh boots** (zero `FAIL` lines, zero `ViceHook-crash.txt`).
2. Check Tequila logs first (primary launcher), then VODKA if applicable:
   ```powershell
   Get-Content "D:\Apps\teqila\mods\ViceHook.log" -Tail 80
   Get-Content "$env:APPDATA\app.tequila.launcher\logs\tequila-native.log" -Tail 80
   Get-ChildItem "D:\Apps\teqila\mods" -Recurse -Filter "ViceHook-crash.txt"
   ```
3. Include exact measured numbers in your PR (`tick Hz`, `memory_kb`, wall-clock `ms/frame`, drift, Focus meter min/max, or before/after screenshots where relevant).
4. If you cannot test in the real game, state **`UNVERIFIED IN GAME`** explicitly and explain what was blocked.

## Branches, Commits, and Pull Requests

- Use descriptive commit messages following the repo's Conventional Commits style:
  - `feat(scope): ...`
  - `fix(scope): ...`
  - `docs(scope): ...`
  - `chore(scope): ...`
- Before opening a PR, confirm:
  - [ ] Changes are scoped to one task and follow the invariants above.
  - [ ] Offline checks pass (`check_luau.ps1`, Luau unit tests, and if touching C/C++: `build_rewindvi_asi.ps1`, `test_ini_bridge.exe`, `test_splitclock.exe`, `test_rewind_parity.ps1 -SkipRef`).
  - [ ] File encodings and line endings match `.gitattributes` (no BOM; CRLF on `.bat`/`.cmd`, LF elsewhere).
  - [ ] New settings, keybinds, or changed behavior are reflected in `README.md` / relevant `docs/`.
  - [ ] Real in-game test results are attached, or the PR is explicitly marked `UNVERIFIED IN GAME`.

## Reporting Bugs

When opening an issue, include:
1. RewindVI version (`<mods>\RewindVI.version`), launcher and version (Tequila / VODKA / other), and ViceHook version.
2. Steps to reproduce and whether it occurs in `ui_mode = native`, `vicemenu`, or both.
3. Relevant `[RewindVI]` lines from `<mods>\ViceHook.log` (and `tequila-native.log` on Tequila).
4. `<mods>\ViceHook-crash.txt` if the game crashed.
5. Your `scripts\RewindVI.ini` (remove any personal paths if desired).

## Releases

Tagged pushes (`vX.Y.Z`) trigger [`.github/workflows/release.yml`](.github/workflows/release.yml), which fetches Luau `0.751`, validates and tests Luau/C/C++17 sources, builds the single unified `RewindVI.asi`, packages `RewindVI-<version>.zip` + `SHA256SUMS.txt` + `rewindvi-release.json`, and runs the full installer/updater smoke test on `windows-latest`. Do not manually edit release artifacts or bump versions inside unrelated PRs.
