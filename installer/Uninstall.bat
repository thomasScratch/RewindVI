@echo off
setlocal EnableExtensions DisableDelayedExpansion
title RewindVI uninstall

rem ------------------------------------------------------------------
rem  RewindVI uninstaller (self-contained; ASCII + CRLF).
rem
rem  Always targets ONLY RewindVI core files:
rem    scripts\RewindVI.luau
rem    scripts\lib\rewindvi_*.luau (non-reparse files only)
rem    RewindVI.version
rem    matching %LOCALAPPDATA%\RewindVI\path.txt
rem
rem  Asks separately whether to delete .asi/.dll dependencies:
rem    - RewindVI.asi (and legacy RewindVI_INI.asi / RewindVI_Rewind.asi if present)
rem    - ViceHook.dll, ViceLuau.asi, ViceMenu.asi (SHARED runtime)
rem
rem  Detects other .asi/.dll/.luau/.lua mods (e.g. Kerosene.asi,
rem  fight_club.dll, homestead.dll, vi_emotes.luau) and warns before
rem  removing shared ViceHook files. Shared dependencies default to
rem  keep (N) on empty Enter or non-interactive (-Yes) runs.
rem
rem  Always preserves scripts\RewindVI.ini, RewindVI.ini,
rem  scripts\.data\RewindVI.json, ViceHook.ini, ViceMenu.ini,
rem  RewindVI-backup\, and all other mods.
rem
rem  Double-click or run in cmd : pick launcher, confirm, choose deps
rem  Uninstall.bat <path>         uninstall from <path> (asks unless -Yes)
rem  Uninstall.bat -ModsFolder X  same as Uninstall.bat X
rem  Uninstall.bat -RemoveDeps    also remove .asi/.dll dependencies
rem  Uninstall.bat -KeepDeps      keep all .asi/.dll dependencies
rem  Uninstall.bat -DryRun        show what would be removed, change nothing
rem  Uninstall.bat -Verbose       print every step
rem  Uninstall.bat -Yes           use detected folder, skip prompts
rem                               (keeps shared ViceHook deps unless -RemoveDeps)
rem  Uninstall.bat -Help          this text
rem
rem  Set REWINDVI_NO_PAUSE=1 to skip the "Press any key" prompt when
rem  calling this script from another program.
rem ------------------------------------------------------------------

set "PAUSE_AT_END=0"
setlocal EnableDelayedExpansion
if "!REWINDVI_NO_PAUSE!"=="1" goto pause_done
set "CL=!CMDCMDLINE!"
if not defined CL goto pause_done
set "CL_STRIP=!CL:%~nx0=!"
if not "!CL_STRIP!"=="!CL!" (
  endlocal
  set "PAUSE_AT_END=1"
  goto pause_checked
)
:pause_done
endlocal
:pause_checked

set "SELF_BAT=%~f0"
set "MODS_ARG="
set "DRYRUN=0"
set "YES=0"
set "VERBOSE=0"
set "REMOVE_DEPS=0"
set "KEEP_DEPS=0"
set "RC=0"

:parse_args
if "%~1"=="" goto args_done
set "ARG=%~1"
if /i "%ARG%"=="-Help" goto usage
if "%ARG%"=="/?" goto usage
if /i "%ARG%"=="-DryRun" set "DRYRUN=1" & shift & goto parse_args
if /i "%ARG%"=="-Yes" set "YES=1" & shift & goto parse_args
if /i "%ARG%"=="-Verbose" set "VERBOSE=1" & shift & goto parse_args
if /i "%ARG%"=="-RemoveDeps" set "REMOVE_DEPS=1" & shift & goto parse_args
if /i "%ARG%"=="-KeepDeps" set "KEEP_DEPS=1" & shift & goto parse_args
if /i "%ARG%"=="-ModsFolder" goto arg_modsfolder
if "%ARG:~0,1%"=="-" goto bad_opt
set "MODS_ARG=%ARG%"
shift
goto parse_args

:arg_modsfolder
if "%~2"=="" goto missing_modsfolder_val
set "MODS_ARG=%~2"
shift
shift
goto parse_args

:missing_modsfolder_val
echo ERROR: -ModsFolder needs a path
set "RC=2"
goto after_run

:bad_opt
echo ERROR: unknown option "%ARG%"
set "RC=2"
goto after_run

:args_done
if "%REMOVE_DEPS%"=="1" if "%KEEP_DEPS%"=="1" goto conflicting_deps
if "%DRYRUN%"=="1" set "VERBOSE=1"

set "DEPS_MODE=ask"
if "%REMOVE_DEPS%"=="1" set "DEPS_MODE=remove"
if "%KEEP_DEPS%"=="1" set "DEPS_MODE=keep"

set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%PS_EXE%" goto run_ps
set "PS_EXE="
for /f "delims=" %%P in ('where powershell.exe 2^>nul') do if not defined PS_EXE set "PS_EXE=%%P"
if defined PS_EXE goto run_ps
echo ERROR: Windows PowerShell (powershell.exe) was not found.
set "RC=7"
goto after_run

:conflicting_deps
echo ERROR: -RemoveDeps and -KeepDeps cannot be used together
set "RC=2"
goto after_run

:run_ps
rem  Reset module path so Windows PowerShell 5.1 launched from pwsh 7 does
rem  not try loading PowerShell 7 modules (breaks cmdlet autoloading).
set "PSModulePath=%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
set "REWINDVI_SELF_BAT=%SELF_BAT%"
set "REWINDVI_MODS_ARG=%MODS_ARG%"
set "REWINDVI_DRYRUN=%DRYRUN%"
set "REWINDVI_YES=%YES%"
set "REWINDVI_VERBOSE=%VERBOSE%"
set "REWINDVI_DEPS_MODE=%DEPS_MODE%"

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop';$c=[IO.File]::ReadAllText($env:REWINDVI_SELF_BAT,[Text.Encoding]::UTF8);$p=(New-Object regex('(?m)^#__REWINDVI_UNINSTALL_PS1__\r?$')).Split($c,2);if($p.Count -lt 2){[Console]::WriteLine('ERROR: embedded uninstall script is missing');exit 3};& ([scriptblock]::Create($p[1]))"
set "RC=%ERRORLEVEL%"
goto after_run

:usage
echo.
echo RewindVI uninstaller
echo.
echo   Uninstall.bat                  pick a launcher / mods folder and remove
echo   Uninstall.bat PATH             uninstall from PATH (confirms unless -Yes)
echo   Uninstall.bat -ModsFolder DIR  same as Uninstall.bat DIR
echo   Uninstall.bat -RemoveDeps      also delete .asi/.dll dependencies
echo   Uninstall.bat -KeepDeps        keep all .asi/.dll dependencies
echo   Uninstall.bat -DryRun          show actions, change nothing
echo   Uninstall.bat -Verbose         print every step
echo   Uninstall.bat -Yes             use auto-detected folder, skip prompts
echo                                  (removes RewindVI.asi / legacy RewindVI_*.asi,
echo                                   keeps shared ViceHook deps unless -RemoveDeps)
echo.
echo Removes scripts\RewindVI.luau, scripts\lib\rewindvi_*.luau,
echo RewindVI.version, and matching path.txt.
echo Prompts separately before removing RewindVI-owned binaries
echo (RewindVI.asi and any legacy RewindVI_INI.asi / RewindVI_Rewind.asi found)
echo or shared ViceHook dependencies (ViceHook.dll, ViceLuau.asi, ViceMenu.asi).
echo Warns when other .asi/.dll/.luau/.lua mods are present.
echo Preserves scripts\RewindVI.ini, RewindVI.ini, ViceHook.ini,
echo ViceMenu.ini, RewindVI-backup\, and all other mods.
echo.
echo Set REWINDVI_NO_PAUSE=1 to skip the pause prompt when scripting.
set "RC=0"

:after_run
if "%PAUSE_AT_END%"=="1" (
  echo.
  echo Press any key to close this window . . .
  pause >nul
)
endlocal & exit /b %RC%
#__REWINDVI_UNINSTALL_PS1__
$ErrorActionPreference = 'Stop'
if (Test-Path variable:PSNativeCommandUseErrorActionPreference) {
  $PSNativeCommandUseErrorActionPreference = $false
}

$DryRun = ($env:REWINDVI_DRYRUN -eq '1')
$Yes = ($env:REWINDVI_YES -eq '1')
$Detailed = ($env:REWINDVI_VERBOSE -eq '1') -or $DryRun
$DepsMode = if ($env:REWINDVI_DEPS_MODE) { $env:REWINDVI_DEPS_MODE.ToLowerInvariant() } else { 'ask' }
$ModsArg = [string]$env:REWINDVI_MODS_ARG

$RewindViBinaryName = 'RewindVI.asi'
$LegacyRewindViAsiNames = @('RewindVI_INI.asi', 'RewindVI_Rewind.asi')
$AllRewindViBinaryNames = @($RewindViBinaryName) + $LegacyRewindViAsiNames
$SharedDepNames = @('ViceHook.dll', 'ViceLuau.asi', 'ViceMenu.asi')
$KnownGameProcessNames = @(
  'vodka', 'vodka-launcher', 'tequila', 'tequila-native',
  'gta6', 'gtavi', 'gta6_pc', 'gtavi_pc',
  'playgtavi', 'playgta6', 'larp', 'victory', 'darner'
)
$OtherModExtensions = @('.asi', '.dll', '.luau', '.lua')

function Read-TextTrimmed([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
  $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
  if ($null -eq $text) { return '' }
  if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
  return $text.Trim()
}

function Trim-TrailingSlashSafe([string]$Path) {
  if (-not $Path) { return '' }
  $p = $Path.Trim()
  while ($p.EndsWith('\') -and $p -notmatch '^[A-Za-z]:\\$') {
    $p = $p.Substring(0, $p.Length - 1)
  }
  return $p
}

function Normalize-FullPath([string]$Path) {
  if (-not $Path) { return '' }
  $clean = $Path.Trim().Trim('"')
  if (-not $clean) { return '' }
  try {
    return (Trim-TrailingSlashSafe ([IO.Path]::GetFullPath($clean)))
  } catch {
    return (Trim-TrailingSlashSafe $clean)
  }
}

function Test-ReparsePoint([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  $item = Get-Item -LiteralPath $Path -Force
  return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Assert-NoReparseInside([string]$RootDir, [string]$TargetPath) {
  $rootFull = Trim-TrailingSlashSafe ([IO.Path]::GetFullPath($RootDir))
  $targetFull = [IO.Path]::GetFullPath($TargetPath)
  $rootPrefix = if ($rootFull.EndsWith('\')) { $rootFull } else { $rootFull + '\' }
  if (-not $targetFull.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase) -and
      -not $targetFull.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Path escapes mods folder: `"$TargetPath`""
  }
  if ($targetFull.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) { return }
  $rel = $targetFull.Substring($rootPrefix.Length)
  $cur = $rootFull
  foreach ($seg in ($rel -split '\\')) {
    if (-not $seg) { continue }
    $cur = Join-Path $cur $seg
    if ((Test-Path -LiteralPath $cur) -and (Test-ReparsePoint $cur)) {
      throw "Refusing to traverse symlink/reparse point: `"$cur`""
    }
  }
}

function Resolve-ModsFolderCandidate([string]$Given) {
  if (-not $Given) { return $null }
  $p = Trim-TrailingSlashSafe ($Given.Trim().Trim('"'))
  if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { return $null }
  $item = Get-Item -LiteralPath $p -Force
  $full = Trim-TrailingSlashSafe $item.FullName
  if ($item.Name -ieq 'mods') { return $full }
  if ((Test-Path -LiteralPath (Join-Path $full 'ViceHook.dll')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceLuau.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceMenu.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceHook.log')) -or
      (Test-Path -LiteralPath (Join-Path $full $RewindViBinaryName)) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI_INI.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI_Rewind.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI.version')) -or
      (Test-Path -LiteralPath (Join-Path $full 'scripts') -PathType Container)) {
    return $full
  }
  $childMods = Join-Path $full 'mods'
  if (Test-Path -LiteralPath $childMods -PathType Container) {
    return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $childMods -Force).FullName)
  }
  $parentDir = Split-Path -Parent $full
  if ($parentDir) {
    if ((Test-Path -LiteralPath (Join-Path $parentDir 'ViceHook.dll')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'ViceLuau.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'ViceMenu.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir $RewindViBinaryName)) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI_INI.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI_Rewind.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI.version'))) {
      return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $parentDir -Force).FullName)
    }
  }
  return $null
}

function Get-LauncherLabel([string]$ResolvedPath, [string]$HintLabel) {
  if ($ResolvedPath) {
    $parent = Split-Path -Parent $ResolvedPath
    $parentName = if ($parent) { Split-Path -Leaf $parent } else { '' }
    if ($parentName -ieq 'tequila' -or $parentName -ieq 'teqila' -or $ResolvedPath -match '(?i)\\teq?uila\\') { return 'Tequila' }
    if ($parentName -ieq 'VODKA' -or $ResolvedPath -match '(?i)\\VODKA\\') { return 'VODKA' }
    if ($parentName -ieq 'larp' -or $ResolvedPath -match '(?i)\\larp\\') { return 'larp' }
    if ($parentName -ieq 'victory' -or $ResolvedPath -match '(?i)\\victory\\') { return 'VIctory' }
    if ($parentName -ieq 'darner' -or $ResolvedPath -match '(?i)\\darner\\') { return 'darner' }
    if ($HintLabel) { return $HintLabel }
    if ($parentName) { return $parentName }
  }
  if ($HintLabel) { return $HintLabel }
  return 'Saved'
}

function Get-TequilaModsCandidates {
  $cands = @()
  if ($env:APPDATA) {
    $cfgPath = Join-Path $env:APPDATA 'app.tequila.launcher\launcher-config.json'
    if ((Test-Path -LiteralPath $cfgPath -PathType Leaf) -and -not (Test-ReparsePoint $cfgPath)) {
      try {
        $cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $larpExe = if ($cfg -and $cfg.paths) { [string]$cfg.paths.larpExe } else { '' }
        if ($larpExe -and (Test-Path -LiteralPath $larpExe -PathType Leaf)) {
          $cands += (Join-Path (Split-Path -Parent $larpExe) 'mods')
        }
      } catch {}
    }
  }
  if ($env:USERPROFILE) {
    $lnkPath = Join-Path $env:USERPROFILE 'Desktop\Tequila.lnk'
    if ((Test-Path -LiteralPath $lnkPath -PathType Leaf) -and -not (Test-ReparsePoint $lnkPath)) {
      try {
        $sh = New-Object -ComObject WScript.Shell
        $target = $sh.CreateShortcut($lnkPath).TargetPath
        if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
          $cands += (Join-Path (Split-Path -Parent $target) 'mods')
        }
      } catch {}
    }
  }
  if ($env:LOCALAPPDATA) {
    $cands += (Join-Path $env:LOCALAPPDATA 'tequila\mods')
    $cands += (Join-Path $env:LOCALAPPDATA 'teqila\mods')
  }
  return $cands
}

function Get-DetectedModsEntries {
  $raw = @()
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
      $saved = Read-TextTrimmed $stateFile
      if ($saved) { $raw += @{ Path = $saved; Hint = 'Saved' } }
    }
  }
  foreach ($tq in @(Get-TequilaModsCandidates)) {
    if ($tq) { $raw += @{ Path = $tq; Hint = 'Tequila' } }
  }
  if ($env:LARP_MODS_DIR) { $raw += @{ Path = $env:LARP_MODS_DIR; Hint = 'larp' } }
  if ($env:LOCALAPPDATA) {
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'VODKA\mods'); Hint = 'VODKA' }
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'larp\mods'); Hint = 'larp' }
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'victory\mods'); Hint = 'VIctory' }
  }
  if ($env:DARNER_HOME) { $raw += @{ Path = (Join-Path $env:DARNER_HOME 'mods'); Hint = 'darner' } }
  if ($env:LOCALAPPDATA) { $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'darner\mods'); Hint = 'darner' } }

  $roots = @()
  if ($env:ProgramFiles) { $roots += $env:ProgramFiles }
  if (${env:ProgramFiles(x86)}) { $roots += ${env:ProgramFiles(x86)} }
  if ($env:USERPROFILE) { $roots += $env:USERPROFILE }
  $knownDirs = @(
    @{ Dir = 'tequila'; Label = 'Tequila' },
    @{ Dir = 'teqila'; Label = 'Tequila' },
    @{ Dir = 'VODKA'; Label = 'VODKA' },
    @{ Dir = 'larp'; Label = 'larp' },
    @{ Dir = 'VIctory'; Label = 'VIctory' },
    @{ Dir = 'darner'; Label = 'darner' }
  )
  foreach ($root in $roots) {
    if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
    foreach ($kd in $knownDirs) {
      $modsSub = Join-Path (Join-Path $root $kd.Dir) 'mods'
      if (Test-Path -LiteralPath $modsSub -PathType Container) {
        $raw += @{ Path = $modsSub; Hint = $kd.Label }
      }
    }
  }

  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $out = @()
  foreach ($item in $raw) {
    $r = Resolve-ModsFolderCandidate $item.Path
    if ($r -and $seen.Add($r)) {
      $out += @{ Name = (Get-LauncherLabel $r $item.Hint); Path = $r }
    }
  }
  return $out
}

function Resolve-TargetMods([string]$ExplicitMods) {
  if ($ExplicitMods) {
    $resolved = Resolve-ModsFolderCandidate $ExplicitMods
    if (-not $resolved) {
      Write-Host "ERROR: not a mods folder: `"$ExplicitMods`""
      return $null
    }
    return $resolved
  }

  $entries = @(Get-DetectedModsEntries)
  if ($Yes) {
    if ($entries.Count -eq 0) {
      Write-Host 'ERROR: no mods folder found'
      return $null
    }
    if ($env:LOCALAPPDATA) {
      $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
      if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
        $savedResolved = Resolve-ModsFolderCandidate (Read-TextTrimmed $stateFile)
        if ($savedResolved) { return $savedResolved }
      }
    }
    foreach ($e in $entries) {
      $p = $e.Path
      if ((Test-Path -LiteralPath (Join-Path $p 'scripts\RewindVI.luau') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI.version') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p $RewindViBinaryName) -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI_INI.asi') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI_Rewind.asi') -PathType Leaf)) {
        return $p
      }
    }
    return $entries[0].Path
  }

  Write-Host 'Detected launchers / mods folders:'
  for ($i = 0; $i -lt $entries.Count; $i++) {
    $e = $entries[$i]
    Write-Host ("  [{0}] `"{1}`" `"{2}`"" -f ($i + 1), $e.Name, $e.Path)
  }
  $customNum = $entries.Count + 1
  Write-Host ("  [{0}] Enter custom path (path)" -f $customNum)

  while ($true) {
    Write-Host -NoNewline 'Choice [1]: '
    $ans = Read-Host
    if ($null -eq $ans) {
      Write-Host 'ERROR: no path given'
      return $null
    }
    $trimmed = $ans.Trim().Trim('"')
    if (-not $trimmed) {
      if ($entries.Count -gt 0) { return $entries[0].Path }
      $trimmed = [string]$customNum
    }
    if ($trimmed -match '^\d+$') {
      [int]$choice = 0
      if ([int]::TryParse($trimmed, [ref]$choice)) {
        if ($choice -ge 1 -and $choice -le $entries.Count) {
          return $entries[$choice - 1].Path
        }
        if ($choice -eq $customNum) {
          while ($true) {
            Write-Host -NoNewline 'Enter mods folder path: '
            $custom = Read-Host
            if ($null -eq $custom) {
              Write-Host 'ERROR: no path given'
              return $null
            }
            $customClean = $custom.Trim().Trim('"')
            if (-not $customClean) {
              Write-Host 'ERROR: no path given'
              return $null
            }
            $resolved = Resolve-ModsFolderCandidate $customClean
            if ($resolved) { return $resolved }
            Write-Host "ERROR: not a mods folder: `"$customClean`""
          }
        }
      }
      Write-Host "ERROR: invalid choice `"$trimmed`" (enter 1..$customNum)."
      continue
    }
    $direct = Resolve-ModsFolderCandidate $trimmed
    if ($direct) { return $direct }
    Write-Host "ERROR: invalid choice or mods folder: `"$trimmed`""
  }
}

function Test-ModFileName([string]$FileName) {
  if (-not $FileName) { return $false }
  $lower = $FileName.ToLowerInvariant()
  if ($lower.EndsWith('.asi.disabled') -or $lower.EndsWith('.dll.disabled')) { return $true }
  $ext = [IO.Path]::GetExtension($lower)
  return ($OtherModExtensions -contains $ext)
}

function Get-OtherMods([string]$TargetMods) {
  $found = New-Object 'System.Collections.Generic.List[string]'
  $ignoreRoot = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($a in $AllRewindViBinaryNames) { $null = $ignoreRoot.Add($a) }
  foreach ($s in $SharedDepNames) { $null = $ignoreRoot.Add($s) }

  # 1. Root mods\ binaries/scripts (excluding RewindVI binaries and ViceHook shared trio).
  Get-ChildItem -LiteralPath $TargetMods -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    $isRewindBackup = ($_.Name -match '(?i)^rewindvi([_-][A-Za-z0-9._-]+)?\.(asi|dll)\.(disabled|bak)$')
    if (-not $ignoreRoot.Contains($_.Name) -and -not $isRewindBackup -and (Test-ModFileName $_.Name)) {
      $found.Add($_.Name)
    }
  }

  # 2. plugins\ (skip if missing or reparse point).
  $pluginsDir = Join-Path $TargetMods 'plugins'
  if ((Test-Path -LiteralPath $pluginsDir -PathType Container) -and -not (Test-ReparsePoint $pluginsDir)) {
    Get-ChildItem -LiteralPath $pluginsDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
      if (Test-ModFileName $_.Name) {
        $found.Add('plugins\' + $_.Name)
      }
    }
  }

  # 3. scripts\ and scripts\lib\ and scripts\packages\ (excluding RewindVI files).
  $scriptsDir = Join-Path $TargetMods 'scripts'
  if ((Test-Path -LiteralPath $scriptsDir -PathType Container) -and -not (Test-ReparsePoint $scriptsDir)) {
    Get-ChildItem -LiteralPath $scriptsDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
      if (-not $_.Name.Equals('RewindVI.luau', [StringComparison]::OrdinalIgnoreCase) -and (Test-ModFileName $_.Name)) {
        $found.Add('scripts\' + $_.Name)
      }
    }
    $libDir = Join-Path $scriptsDir 'lib'
    if ((Test-Path -LiteralPath $libDir -PathType Container) -and -not (Test-ReparsePoint $libDir)) {
      Get-ChildItem -LiteralPath $libDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        $isRewindLib = ($_.Name -match '(?i)^rewindvi_.*\.luau$')
        if (-not $isRewindLib -and (Test-ModFileName $_.Name)) {
          $found.Add('scripts\lib\' + $_.Name)
        }
      }
    }
    $pkgDir = Join-Path $scriptsDir 'packages'
    if ((Test-Path -LiteralPath $pkgDir -PathType Container) -and -not (Test-ReparsePoint $pkgDir)) {
      Get-ChildItem -LiteralPath $pkgDir -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        if (-not (Test-ReparsePoint $_.FullName)) {
          $found.Add('scripts\packages\' + $_.Name + '\')
        }
      }
    }
  }

  return $found.ToArray()
}

function Write-OtherModsWarning([string]$TargetMods, [string[]]$OtherMods, [string[]]$SharedFound = @()) {
  if (-not $OtherMods -or $OtherMods.Count -eq 0) { return }
  $maxShow = 15
  Write-Host ''
  Write-Host "WARNING: $($OtherMods.Count) other mod file(s) detected in `"$TargetMods`":"
  for ($i = 0; $i -lt [Math]::Min($OtherMods.Count, $maxShow); $i++) {
    Write-Host "  - $($OtherMods[$i])"
  }
  if ($OtherMods.Count -gt $maxShow) {
    Write-Host "  ... and $($OtherMods.Count - $maxShow) more."
  }
  $sharedLabel = if ($SharedFound -and $SharedFound.Count -gt 0) { $SharedFound -join ' / ' } else { 'shared ViceHook files' }
  Write-Host "WARNING: Deleting $sharedLabel may BREAK those mods!"
  Write-Host 'Other mod files themselves will NOT be modified or deleted.'
}

function Get-RunningGameReason([string]$TargetMods) {
  $modsFull = Trim-TrailingSlashSafe ([IO.Path]::GetFullPath($TargetMods))
  $parentFull = Split-Path -Parent $modsFull
  $modsPrefix = if ($modsFull.EndsWith('\')) { $modsFull } else { $modsFull + '\' }
  $parentPrefix = if ($parentFull) {
    $pf = Trim-TrailingSlashSafe $parentFull
    if ($pf.EndsWith('\')) { $pf } else { $pf + '\' }
  } else { '' }

  foreach ($pName in $KnownGameProcessNames) {
    foreach ($proc in @(Get-Process -Name $pName -ErrorAction SilentlyContinue)) {
      $inspected = $false
      try {
        $exePath = $proc.MainModule.FileName
        if ($exePath) {
          $inspected = $true
          $exeFull = [IO.Path]::GetFullPath($exePath)
          if ($exeFull.StartsWith($modsPrefix, [StringComparison]::OrdinalIgnoreCase) -or
              ($parentPrefix -and $exeFull.StartsWith($parentPrefix, [StringComparison]::OrdinalIgnoreCase))) {
            return "$($proc.ProcessName) (PID $($proc.Id)) is running from this install"
          }
        }
      } catch {}
      if (-not $inspected) {
        return "$($proc.ProcessName) (PID $($proc.Id)) is running"
      }
      try {
        foreach ($mod in $proc.Modules) {
          if ($mod.FileName -and $mod.FileName.StartsWith($modsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            return "$($proc.ProcessName) (PID $($proc.Id)) has loaded $([IO.Path]::GetFileName($mod.FileName)) from `"$modsFull`""
          }
        }
      } catch {}
    }
  }
  return $null
}

function Get-TargetFileIssue([string]$Path, [bool]$CheckLock) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) {
    return [pscustomobject]@{ Code = 4; Message = "path is a directory, expected a file: `"$Path`"" }
  }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    return [pscustomobject]@{ Code = 4; Message = "refusing to delete symlink/reparse point: `"$Path`"" }
  }
  if ($item.IsReadOnly) {
    return [pscustomobject]@{ Code = 4; Message = "file is read-only: `"$Path`"" }
  }
  if ($CheckLock) {
    $fs = $null
    try {
      $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [UnauthorizedAccessException] {
      return [pscustomobject]@{ Code = 8; Message = "permission denied accessing file: `"$Path`"" }
    } catch [IO.IOException] {
      return [pscustomobject]@{ Code = 8; Message = "file is locked by another process (close GTA6/launcher first): `"$Path`"" }
    } finally {
      if ($null -ne $fs) { $fs.Dispose() }
    }
  }
  return $null
}

function Read-YesNo([string]$Prompt, [bool]$DefaultOnEmpty, [bool]$DefaultOnEof) {
  Write-Host -NoNewline $Prompt
  $ans = Read-Host
  if ($null -eq $ans) { return $DefaultOnEof }
  $t = $ans.Trim()
  if (-not $t) { return $DefaultOnEmpty }
  return ($t -match '^[yY]')
}

function Remove-FileSafe([string]$TargetMods, [string]$Path) {
  Assert-NoReparseInside $TargetMods $Path
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) {
    throw "Path is a directory, expected a file: `"$Path`""
  }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw "Refusing to delete symlink/reparse point: `"$Path`""
  }
  Remove-Item -LiteralPath $Path -Force
}

$targetMods = Resolve-TargetMods $ModsArg
if (-not $targetMods) { exit 1 }
if (-not (Test-Path -LiteralPath $targetMods -PathType Container)) {
  Write-Host "ERROR: mods folder not found: `"$targetMods`""
  exit 1
}
$targetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $targetMods -Force).FullName

$dstScripts = Join-Path $targetMods 'scripts'
$dstLib = Join-Path $dstScripts 'lib'
$dstEntry = Join-Path $dstScripts 'RewindVI.luau'
$dstVer = Join-Path $targetMods 'RewindVI.version'

# Verify RewindVI paths do not traverse symlinks/junctions inside mods\.
try {
  Assert-NoReparseInside $targetMods $dstScripts
  Assert-NoReparseInside $targetMods $dstLib
  Assert-NoReparseInside $targetMods $dstEntry
  Assert-NoReparseInside $targetMods $dstVer
  foreach ($aName in $AllRewindViBinaryNames) {
    Assert-NoReparseInside $targetMods (Join-Path $targetMods $aName)
  }
  foreach ($sName in $SharedDepNames) {
    Assert-NoReparseInside $targetMods (Join-Path $targetMods $sName)
  }
} catch {
  Write-Host "ERROR: $($_.Exception.Message)"
  exit 4
}

# Collect existing RewindVI core files.
$coreFiles = New-Object 'System.Collections.Generic.List[string]'
if (Test-Path -LiteralPath $dstEntry -PathType Leaf) { $coreFiles.Add($dstEntry) }
if (Test-Path -LiteralPath $dstLib -PathType Container) {
  Get-ChildItem -LiteralPath $dstLib -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    if ($_.Name -match '(?i)^rewindvi_.*\.luau$') {
      if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        Write-Host "WARN: skipping symlink/reparse point: `"$($_.FullName)`""
      } else {
        $coreFiles.Add($_.FullName)
      }
    }
  }
}
if (Test-Path -LiteralPath $dstVer -PathType Leaf) { $coreFiles.Add($dstVer) }

$rewindAsiPaths = New-Object 'System.Collections.Generic.List[string]'
foreach ($aName in $AllRewindViBinaryNames) {
  $ap = Join-Path $targetMods $aName
  if (Test-Path -LiteralPath $ap -PathType Leaf) {
    $rewindAsiPaths.Add($ap)
  }
}
$rewindAsiNamesFound = @($rewindAsiPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
$sharedDepPaths = New-Object 'System.Collections.Generic.List[string]'
foreach ($sName in $SharedDepNames) {
  $sp = Join-Path $targetMods $sName
  if (Test-Path -LiteralPath $sp -PathType Leaf) {
    $sharedDepPaths.Add($sp)
  }
}

$stateFile = ''
$removeStateFile = $false
if ($env:LOCALAPPDATA) {
  $candState = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
  if ((Test-Path -LiteralPath $candState -PathType Leaf) -and -not (Test-ReparsePoint $candState)) {
    $savedNorm = Normalize-FullPath (Read-TextTrimmed $candState)
    $targetNorm = Normalize-FullPath $targetMods
    if ($savedNorm -and $savedNorm.Equals($targetNorm, [StringComparison]::OrdinalIgnoreCase)) {
      $stateFile = $candState
      $removeStateFile = $true
    }
  }
}

$otherMods = @(Get-OtherMods $targetMods)

# Collect preserved config/backup paths for clear status reporting.
$preservedList = New-Object 'System.Collections.Generic.List[string]'
foreach ($relKeep in @(
  'scripts\RewindVI.ini',
  'RewindVI.ini',
  'scripts\.data\RewindVI.json',
  'ViceHook.ini',
  'ViceMenu.ini',
  'RewindVI-backup'
)) {
  if (Test-Path -LiteralPath (Join-Path $targetMods $relKeep)) {
    $preservedList.Add($relKeep)
  }
}

Write-Host ''
Write-Host "Target mods folder: `"$targetMods`""
if ($coreFiles.Count -gt 0) {
  Write-Host "RewindVI core files found: $($coreFiles.Count)"
  if ($Detailed) {
    foreach ($cf in $coreFiles) {
      Write-Host "  - $($cf.Substring($targetMods.Length).TrimStart('\'))"
    }
  }
} else {
  Write-Host 'No RewindVI core script/version files found in this folder.'
}
if ($rewindAsiPaths.Count -gt 0) {
  $depLabel = if ($rewindAsiPaths.Count -eq 1) { 'dependency' } else { 'dependencies' }
  Write-Host "RewindVI-specific $depLabel found: $($rewindAsiNamesFound -join ', ')"
}
if ($sharedDepPaths.Count -gt 0) {
  $sharedNamesFound = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
  Write-Host "Shared ViceHook dependencies found: $($sharedNamesFound -join ', ')"
}
if ($preservedList.Count -gt 0) {
  Write-Host "Preserved configs/backups: $($preservedList -join ', ')"
}

# Step 1: Confirm removing RewindVI (interactive only).
$interactive = (-not $Yes -and -not $DryRun)
if ($interactive) {
  Write-Host ''
  $proceed = Read-YesNo "Remove RewindVI from `"$targetMods`"? (RewindVI.ini, RewindVI-backup\, and other mods are kept) [y/N] " $false $false
  if (-not $proceed) {
    Write-Host 'Cancelled.'
    exit 0
  }
}

# Step 2: Decide .asi/.dll dependency removal.
$removeRewindAsis = $false
$removeSharedDeps = $false

$sharedNamesFound = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
if ($DepsMode -eq 'keep') {
  $removeRewindAsis = $false
  $removeSharedDeps = $false
} elseif ($DepsMode -eq 'remove') {
  $removeRewindAsis = ($rewindAsiPaths.Count -gt 0)
  $removeSharedDeps = ($sharedDepPaths.Count -gt 0)
  if ($removeSharedDeps -and $otherMods.Count -gt 0) {
    Write-OtherModsWarning $targetMods $otherMods $sharedNamesFound
  }
} elseif ($Yes -or $DryRun) {
  # Safe non-interactive default: remove RewindVI-owned binaries
  # (RewindVI.asi and any legacy RewindVI_INI.asi / RewindVI_Rewind.asi),
  # keep shared ViceHook dependencies.
  $removeRewindAsis = ($rewindAsiPaths.Count -gt 0)
  $removeSharedDeps = $false
  if ($DryRun -and $sharedDepPaths.Count -gt 0) {
    Write-Host ''
    Write-Host '[dry-run] Interactive run would ask separately whether to delete shared ViceHook dependencies:'
    foreach ($sp in $sharedDepPaths) {
      Write-Host "  - $([IO.Path]::GetFileName($sp))"
    }
    if ($otherMods.Count -gt 0) {
      Write-OtherModsWarning $targetMods $otherMods $sharedNamesFound
    }
  }
} else {
  if ($rewindAsiPaths.Count -gt 0) {
    Write-Host ''
    $depLabel = if ($rewindAsiPaths.Count -eq 1) { 'dependency' } else { 'dependencies' }
    Write-Host "RewindVI-specific $depLabel (.asi) found:"
    foreach ($an in $rewindAsiNamesFound) {
      Write-Host "  - $an"
    }
    Write-Host 'Used only by RewindVI.'
    # Enter deletes RewindVI's own ASIs; EOF safely keeps them.
    $removeRewindAsis = Read-YesNo "Delete $($rewindAsiNamesFound -join ', ')? [Y/n] " $true $false
  }
  if ($sharedDepPaths.Count -gt 0) {
    Write-Host ''
    Write-Host 'Shared ViceHook dependencies (.asi/.dll) found:'
    foreach ($sn in $sharedNamesFound) {
      Write-Host "  - $sn"
    }
    if ($otherMods.Count -gt 0) {
      Write-OtherModsWarning $targetMods $otherMods $sharedNamesFound
    } else {
      Write-Host 'No other .asi/.dll/.luau/.lua mods were detected in this folder.'
    }
    # Always default to safe N on empty Enter or EOF.
    $removeSharedDeps = Read-YesNo "Also delete shared ViceHook dependencies ($($sharedNamesFound -join ', '))? [y/N] " $false $false
  }
}

# Build final deletion lists.
$binaryTargets = New-Object 'System.Collections.Generic.List[string]'
if ($removeRewindAsis) {
  foreach ($ap in $rewindAsiPaths) {
    $binaryTargets.Add($ap)
  }
}
if ($removeSharedDeps) {
  foreach ($sp in $sharedDepPaths) {
    $binaryTargets.Add($sp)
  }
}

# Step 3: Upfront running-game / lock / read-only / reparse checks.
$allTargets = New-Object 'System.Collections.Generic.List[string]'
foreach ($cf in $coreFiles) { $allTargets.Add($cf) }
foreach ($bt in $binaryTargets) { $allTargets.Add($bt) }

$hasLockIssues = $false
$binaryExitCode = 0
if ($binaryTargets.Count -gt 0) {
  $gameReason = Get-RunningGameReason $targetMods
  if ($gameReason) {
    if ($DryRun) {
      Write-Host "[dry-run] WARN: $gameReason; close the game before deleting .asi/.dll files."
    } else {
      Write-Host "ERROR: Close the game and launcher before deleting .asi/.dll files ($gameReason)."
      exit 8
    }
  }
  foreach ($bt in $binaryTargets) {
    $issue = Get-TargetFileIssue $bt $true
    if ($null -ne $issue) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $($issue.Message)"
      } else {
        Write-Host "ERROR: $($issue.Message)"
        $hasLockIssues = $true
        if ($binaryExitCode -ne 8) { $binaryExitCode = $issue.Code }
      }
    }
  }
  if ($hasLockIssues) {
    Write-Host 'Nothing was deleted. Close the game/launcher (or clear read-only flags) and run Uninstall.bat again.'
    exit $(if ($binaryExitCode -ne 0) { $binaryExitCode } else { 8 })
  }
}

$hasCoreIssues = $false
foreach ($cf in $coreFiles) {
  $issue = Get-TargetFileIssue $cf $false
  if ($null -ne $issue) {
    if ($DryRun) {
      Write-Host "[dry-run] WARN: $($issue.Message)"
    } else {
      Write-Host "ERROR: $($issue.Message)"
      $hasCoreIssues = $true
    }
  }
}
if ($hasCoreIssues) {
  Write-Host 'Nothing was deleted. Fix the reported file issue(s) and run Uninstall.bat again.'
  exit 4
}

# Step 4: Execute or simulate deletions.
$hadError = $false
foreach ($f in $allTargets) {
  if ($DryRun) {
    Write-Host "[dry-run] delete `"$f`""
    continue
  }
  try {
    Remove-FileSafe $targetMods $f
    if ($Detailed) { Write-Host "Removed `"$f`"" }
  } catch {
    $hadError = $true
    Write-Host "ERROR: could not delete `"$f`": $($_.Exception.Message)"
  }
}

if ($removeStateFile -and $stateFile) {
  if ($DryRun) {
    Write-Host "[dry-run] delete `"$stateFile`""
  } else {
    try {
      if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
        Remove-Item -LiteralPath $stateFile -Force
        if ($Detailed) { Write-Host "Removed `"$stateFile`"" }
      }
    } catch {
      $hadError = $true
      Write-Host "ERROR: could not delete `"$stateFile`": $($_.Exception.Message)"
    }
  }
}

if ($DryRun) {
  if ($rewindAsiPaths.Count -gt 0 -and -not $removeRewindAsis) {
    foreach ($ap in $rewindAsiPaths) {
      Write-Host "[dry-run] keep `"$ap`""
    }
  }
  if (-not $removeSharedDeps) {
    foreach ($sp in $sharedDepPaths) {
      Write-Host "[dry-run] keep `"$sp`""
    }
  }
  Write-Host 'Dry run complete.'
  exit 0
}

if ($hadError) { exit 4 }

if ($rewindAsiPaths.Count -gt 0 -and -not $removeRewindAsis) {
  Write-Host "Kept $($rewindAsiNamesFound -join ', ')"
}
if (-not $removeSharedDeps -and $sharedDepPaths.Count -gt 0) {
  $keptShared = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
  Write-Host "Kept shared ViceHook dependencies: $($keptShared -join ', ')"
}
if ($preservedList.Count -gt 0) {
  Write-Host "Kept configs/backups: $($preservedList -join ', ')"
}
Write-Host 'OK'
exit 0
