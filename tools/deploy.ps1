<#
.SYNOPSIS
  Deploy flat ViceLuau scripts from src\ and optional build\RewindVI_INI.asi
  and build\RewindVI_Rewind.asi into detected launcher mods folders
  (VODKA\mods and Tequila\mods). Avoids ViceLuau Host::reload() package (@/)
  drop bug. Runs check_luau.ps1 first!
.PARAMETER Source
  Source directory (relative to repo root or absolute). Defaults to "src".
.PARAMETER ModsFolder
  Optional explicit target mods folder (deploys only there; useful for isolated tests).
.PARAMETER SkipCheck
  Skip running check_luau.ps1 before deploy (not recommended).
.PARAMETER Clean
  Remove stale rewindvi_*.luau files in mods\scripts\lib\ not present in src\lib\.
#>
param(
  [string]$Source = "src",
  [string]$ModsFolder,
  [switch]$SkipCheck,
  [switch]$Clean
)

$ErrorActionPreference = "Stop"
if (Test-Path variable:PSNativeCommandUseErrorActionPreference) {
  $PSNativeCommandUseErrorActionPreference = $false
}

$Root = Split-Path -Parent $PSScriptRoot
$SrcDir = if ([System.IO.Path]::IsPathRooted($Source)) { $Source } else { Join-Path $Root $Source }

$KnownGameProcessNames = @(
  'vodka', 'vodka-launcher', 'gta6', 'gtavi',
  'playgtavi', 'playgta6', 'larp', 'victory', 'darner',
  'tequila', 'tequila-native'
)

function Get-Sha256([string]$Path) {
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-AsiLockedOrGameRunning([string]$TargetMods, [string]$AsiPath) {
  $modsFull = [IO.Path]::GetFullPath($TargetMods).TrimEnd('\')
  $parentFull = Split-Path -Parent $modsFull
  $modsPrefix = $modsFull + '\'
  $parentPrefix = if ($parentFull) { $parentFull.TrimEnd('\') + '\' } else { '' }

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
            return "$($proc.ProcessName) (PID $($proc.Id)) has loaded $([IO.Path]::GetFileName($mod.FileName))"
          }
        }
      } catch {}
    }
  }
  if (Test-Path -LiteralPath $AsiPath) {
    $it = Get-Item -LiteralPath $AsiPath -Force
    if ($it.PSIsContainer) { return "path is a directory, expected a file: `"$AsiPath`"" }
    if ($it.IsReadOnly) { return "file is read-only: `"$AsiPath`"" }
    if ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) { return "refusing to overwrite symlink/reparse point: `"$AsiPath`"" }
    $fs = $null
    try {
      $fs = [IO.File]::Open($AsiPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
      return "file is locked by another process: `"$AsiPath`""
    } finally {
      if ($null -ne $fs) { $fs.Dispose() }
    }
  }
  return $null
}

function Copy-FileAtomic([string]$Src, [string]$Dst) {
  $parent = Split-Path -Parent $Dst
  if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
    [IO.Directory]::CreateDirectory($parent) | Out-Null
  }
  $tmp = "$Dst." + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
  try {
    Copy-Item -LiteralPath $Src -Destination $tmp -Force
    Move-Item -LiteralPath $tmp -Destination $Dst -Force
  } catch {
    if (Test-Path -LiteralPath $tmp) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    throw
  }
}

function Resolve-TequilaModsFolder {
  $candidates = @()

  if ($env:APPDATA) {
    $cfgPath = Join-Path $env:APPDATA "app.tequila.launcher\launcher-config.json"
    if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
      try {
        $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $larpExe = $cfg.paths.larpExe
        if ($larpExe -and (Test-Path -LiteralPath $larpExe -PathType Leaf)) {
          $candidates += (Split-Path -Parent $larpExe)
        }
      } catch {}
    }
  }

  if ($env:USERPROFILE) {
    $lnkPath = Join-Path $env:USERPROFILE "Desktop\Tequila.lnk"
    if (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
      try {
        $sh = New-Object -ComObject WScript.Shell
        $target = $sh.CreateShortcut($lnkPath).TargetPath
        if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
          $candidates += (Split-Path -Parent $target)
        }
      } catch {}
    }
  }

  if ($env:LOCALAPPDATA) {
    $candidates += (Join-Path $env:LOCALAPPDATA "tequila")
    $candidates += (Join-Path $env:LOCALAPPDATA "teqila")
  }

  foreach ($dir in $candidates) {
    if (-not $dir -or -not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    $hasExe = (Test-Path -LiteralPath (Join-Path $dir "tequila.exe") -PathType Leaf) -or
              (Test-Path -LiteralPath (Join-Path $dir "tequila-launcher.exe") -PathType Leaf)
    if ($hasExe) {
      return [IO.Path]::GetFullPath((Join-Path $dir "mods")).TrimEnd('\')
    }
  }
  return $null
}

# Derive target mods folders: explicit -ModsFolder (single target), else auto-detect VODKA + Tequila
$Targets = @()
$SeenTargets = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

function Add-DeployTarget([string]$Name, [string]$Path) {
  if (-not $Path) { return }
  $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
  if ($SeenTargets.Add($full)) {
    $script:Targets += [PSCustomObject]@{ Name = $Name; Path = $full }
  }
}

if ($ModsFolder) {
  if (-not (Test-Path -LiteralPath $ModsFolder -PathType Container)) {
    throw "Target mods folder not found: $ModsFolder"
  }
  Add-DeployTarget "Custom" (Get-Item -LiteralPath $ModsFolder).FullName
} else {
  $ParentMods = Split-Path -Parent $Root
  if (Test-Path -LiteralPath (Join-Path $ParentMods "ViceLuau.asi") -PathType Leaf) {
    Add-DeployTarget "VODKA" $ParentMods
  } elseif ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA "VODKA\mods\ViceLuau.asi") -PathType Leaf)) {
    Add-DeployTarget "VODKA" (Join-Path $env:LOCALAPPDATA "VODKA\mods")
  }

  $TequilaMods = Resolve-TequilaModsFolder
  if ($TequilaMods) {
    Add-DeployTarget "Tequila" $TequilaMods
  }

  if ($Targets.Count -eq 0) {
    throw "No supported launcher found (checked ViceLuau.asi next to $Root, %LOCALAPPDATA%\VODKA\mods, and Tequila install paths)"
  }
}

if (-not (Test-Path -LiteralPath $SrcDir -PathType Container)) {
  throw "Source folder not found: $SrcDir"
}

if (-not $SkipCheck) {
  & (Join-Path $PSScriptRoot "check_luau.ps1") -Path $SrcDir
  if ($LASTEXITCODE -ne 0) { throw "check_luau.ps1 failed; refusing to deploy broken script." }
}

$OptionalAsiDefs = @(
  @{
    Name = "RewindVI_INI.asi"
    Src = (Join-Path $Root "build\RewindVI_INI.asi")
    MissingMsg = "INFO: build\RewindVI_INI.asi not found (optional INI bridge not deployed; using scripts\.data\RewindVI.json)."
  },
  @{
    Name = "RewindVI_Rewind.asi"
    Src = (Join-Path $Root "build\RewindVI_Rewind.asi")
    MissingMsg = "INFO: build\RewindVI_Rewind.asi not found (optional native rewind engine not deployed; using Luau rewind fallback)."
  }
)

foreach ($def in $OptionalAsiDefs) {
  $def.Present = Test-Path -LiteralPath $def.Src -PathType Leaf
  $def.SrcHash = if ($def.Present) { Get-Sha256 $def.Src } else { $null }
}

# Preflight all optional ASIs across ALL targets before copying any script or binary.
$TargetPlan = @()
foreach ($t in $Targets) {
  $asis = @()
  foreach ($def in $OptionalAsiDefs) {
    $dst = Join-Path $t.Path $def.Name
    $needsCopy = $false
    if ($def.Present) {
      $dstSame = $false
      if (Test-Path -LiteralPath $dst -PathType Leaf) {
        try {
          $dstSame = ((Get-Sha256 $dst) -eq $def.SrcHash)
        } catch {
          $dstSame = $false
        }
      }
      if (-not $dstSame) {
        $needsCopy = $true
        $lockReason = Test-AsiLockedOrGameRunning $t.Path $dst
        if ($lockReason) {
          throw "Cannot overwrite $($def.Name) in $($t.Name) ($($t.Path)) while game/file is busy ($lockReason). Close the game and retry."
        }
      }
    }
    $asis += [PSCustomObject]@{
      Name = $def.Name
      Src = $def.Src
      Dst = $dst
      MissingMsg = $def.MissingMsg
      Present = $def.Present
      NeedsCopy = $needsCopy
      Deployed = $false
    }
  }
  $TargetPlan += [PSCustomObject]@{
    Name = $t.Name
    Path = $t.Path
    Asis = $asis
  }
}

foreach ($def in $OptionalAsiDefs) {
  if (-not $def.Present) {
    Write-Host $def.MissingMsg -ForegroundColor Yellow
  }
}

$Entry = Join-Path $SrcDir "RewindVI.luau"
$LibDir = Join-Path $SrcDir "lib"
$LibFiles = if (Test-Path -LiteralPath $LibDir -PathType Container) {
  @(Get-ChildItem -LiteralPath $LibDir -Filter "*.luau" -File)
} else {
  @()
}

foreach ($lf in $LibFiles) {
  if ($lf.Name -notmatch '^rewindvi_') {
    Write-Warning "Module '$($lf.Name)' lacks 'rewindvi_' prefix; consider prefixing to avoid colliding with other ViceLuau mods in scripts\lib\."
  }
}

foreach ($plan in $TargetPlan) {
  $Mods = $plan.Path
  $DstScripts = Join-Path $Mods "scripts"
  $DstLib = Join-Path $DstScripts "lib"
  [IO.Directory]::CreateDirectory($DstLib) | Out-Null

  $CopiedLibs = @()
  foreach ($lf in $LibFiles) {
    Copy-FileAtomic $lf.FullName (Join-Path $DstLib $lf.Name)
    $CopiedLibs += $lf.Name
  }

  if ($Clean) {
    Get-ChildItem -LiteralPath $DstLib -Filter "rewindvi_*.luau" -File -ErrorAction SilentlyContinue | ForEach-Object {
      if ($CopiedLibs -notcontains $_.Name) {
        Remove-Item -LiteralPath $_.FullName -Force
        Write-Host "PRUNED stale module ($($plan.Name)): $($_.Name)" -ForegroundColor Yellow
      }
    }
  }

  if (Test-Path -LiteralPath $Entry -PathType Leaf) {
    # Copy entry LAST so ViceLuau's 500 ms watcher reloads after all lib modules are in place!
    Copy-FileAtomic $Entry (Join-Path $DstScripts "RewindVI.luau")
  }

  foreach ($asi in $plan.Asis) {
    if ($asi.Present) {
      if ($asi.NeedsCopy) {
        Copy-FileAtomic $asi.Src $asi.Dst
        $asi.Deployed = $true
      } else {
        Write-Host "INFO: [$($plan.Name)] $($asi.Name) already up to date (skipped overwrite; hot-reload safe)." -ForegroundColor Cyan
      }
    }
  }

  $HasLuauHost = (Test-Path -LiteralPath (Join-Path $Mods "ViceLuau.asi") -PathType Leaf) -or
                 (Test-Path -LiteralPath (Join-Path $Mods "vise-luau.asi") -PathType Leaf)
  if (-not $HasLuauHost) {
    Write-Warning "[$($plan.Name)] No Luau script host (ViceLuau.asi or vise-luau.asi) found in '$Mods'. Install ViceHook or enable VISE Runner so scripts\RewindVI.luau loads."
  }

  Write-Host "Deployed RewindVI [$($plan.Name)] -> $DstScripts" -ForegroundColor Green
  $AsiSummary = @()
  foreach ($asi in $plan.Asis) {
    if ($asi.Deployed -or (Test-Path -LiteralPath $asi.Dst -PathType Leaf)) {
      $AsiSummary += Get-Item -LiteralPath $asi.Dst
    }
  }
  if ($AsiSummary.Count -gt 0) {
    $AsiSummary | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
  }
  Get-ChildItem -LiteralPath $DstScripts -Filter "RewindVI*.luau" -File -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
  Get-ChildItem -LiteralPath $DstLib -Filter "*.luau" -File -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
}
