<#
.SYNOPSIS
  Deploy flat ViceLuau scripts from src\ and optional build\RewindVI_INI.asi
  and build\RewindVI_Rewind.asi into VODKA\mods\. Avoids ViceLuau Host::reload()
  package (@/) drop bug. Runs check_luau.ps1 first!
.PARAMETER Source
  Source directory (relative to repo root or absolute). Defaults to "src".
.PARAMETER ModsFolder
  Optional explicit target mods folder (useful for isolated tests).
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
  'playgtavi', 'playgta6', 'larp', 'victory', 'darner'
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

# Derive mods folder dynamically: explicit -ModsFolder, sibling of repo, else %LOCALAPPDATA%\VODKA\mods
$Mods = $null
if ($ModsFolder) {
  if (-not (Test-Path -LiteralPath $ModsFolder -PathType Container)) {
    throw "Target mods folder not found: $ModsFolder"
  }
  $Mods = (Get-Item -LiteralPath $ModsFolder).FullName
} else {
  $ParentMods = Split-Path -Parent $Root
  if (Test-Path -LiteralPath (Join-Path $ParentMods "ViceLuau.asi") -PathType Leaf) {
    $Mods = $ParentMods
  } elseif ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA "VODKA\mods\ViceLuau.asi") -PathType Leaf)) {
    $Mods = Join-Path $env:LOCALAPPDATA "VODKA\mods"
  } else {
    throw "ViceLuau.asi not found next to $Root or in %LOCALAPPDATA%\VODKA\mods"
  }
}

$DstScripts = Join-Path $Mods "scripts"
$DstLib = Join-Path $DstScripts "lib"

if (-not (Test-Path -LiteralPath $SrcDir -PathType Container)) {
  throw "Source folder not found: $SrcDir"
}

if (-not $SkipCheck) {
  & (Join-Path $PSScriptRoot "check_luau.ps1") -Path $SrcDir
  if ($LASTEXITCODE -ne 0) { throw "check_luau.ps1 failed; refusing to deploy broken script." }
}

$OptionalAsis = @(
  @{
    Name = "RewindVI_INI.asi"
    Src = (Join-Path $Root "build\RewindVI_INI.asi")
    Dst = (Join-Path $Mods "RewindVI_INI.asi")
    MissingMsg = "INFO: build\RewindVI_INI.asi not found (optional INI bridge not deployed; using scripts\.data\RewindVI.json)."
    Present = $false
    NeedsCopy = $false
    Deployed = $false
  },
  @{
    Name = "RewindVI_Rewind.asi"
    Src = (Join-Path $Root "build\RewindVI_Rewind.asi")
    Dst = (Join-Path $Mods "RewindVI_Rewind.asi")
    MissingMsg = "INFO: build\RewindVI_Rewind.asi not found (optional native rewind engine not deployed; using Luau rewind fallback)."
    Present = $false
    NeedsCopy = $false
    Deployed = $false
  }
)

# Preflight all optional ASIs before copying any script or binary.
foreach ($asi in $OptionalAsis) {
  $asi.Present = Test-Path -LiteralPath $asi.Src -PathType Leaf
  if ($asi.Present) {
    $srcHash = Get-Sha256 $asi.Src
    $dstSame = $false
    if (Test-Path -LiteralPath $asi.Dst -PathType Leaf) {
      try {
        $dstSame = ((Get-Sha256 $asi.Dst) -eq $srcHash)
      } catch {
        $dstSame = $false
      }
    }
    if (-not $dstSame) {
      $asi.NeedsCopy = $true
      $lockReason = Test-AsiLockedOrGameRunning $Mods $asi.Dst
      if ($lockReason) {
        throw "Cannot overwrite $($asi.Name) while game/file is busy ($lockReason). Close the game and retry."
      }
    }
  }
}

[IO.Directory]::CreateDirectory($DstLib) | Out-Null
$Entry = Join-Path $SrcDir "RewindVI.luau"
$LibDir = Join-Path $SrcDir "lib"
$CopiedLibs = @()

if (Test-Path -LiteralPath $LibDir -PathType Container) {
  $libFiles = @(Get-ChildItem -LiteralPath $LibDir -Filter "*.luau" -File)
  foreach ($lf in $libFiles) {
    if ($lf.Name -notmatch '^rewindvi_') {
      Write-Warning "Module '$($lf.Name)' lacks 'rewindvi_' prefix; consider prefixing to avoid colliding with other ViceLuau mods in scripts\lib\."
    }
    Copy-FileAtomic $lf.FullName (Join-Path $DstLib $lf.Name)
    $CopiedLibs += $lf.Name
  }
}

if ($Clean) {
  Get-ChildItem -LiteralPath $DstLib -Filter "rewindvi_*.luau" -File -ErrorAction SilentlyContinue | ForEach-Object {
    if ($CopiedLibs -notcontains $_.Name) {
      Remove-Item -LiteralPath $_.FullName -Force
      Write-Host "PRUNED stale module: $($_.Name)" -ForegroundColor Yellow
    }
  }
}

if (Test-Path -LiteralPath $Entry -PathType Leaf) {
  # Copy entry LAST so ViceLuau's 500 ms watcher reloads after all lib modules are in place!
  Copy-FileAtomic $Entry (Join-Path $DstScripts "RewindVI.luau")
}

foreach ($asi in $OptionalAsis) {
  if ($asi.Present) {
    if ($asi.NeedsCopy) {
      Copy-FileAtomic $asi.Src $asi.Dst
      $asi.Deployed = $true
    } else {
      Write-Host "INFO: $($asi.Name) already up to date (skipped overwrite; hot-reload safe)." -ForegroundColor Cyan
    }
  } else {
    Write-Host $asi.MissingMsg -ForegroundColor Yellow
  }
}

Write-Host "Deployed RewindVI -> $DstScripts" -ForegroundColor Green
$AsiSummary = @()
foreach ($asi in $OptionalAsis) {
  if ($asi.Deployed -or (Test-Path -LiteralPath $asi.Dst -PathType Leaf)) {
    $AsiSummary += Get-Item -LiteralPath $asi.Dst
  }
}
if ($AsiSummary.Count -gt 0) {
  $AsiSummary | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
}
Get-ChildItem -LiteralPath $DstScripts -Filter "RewindVI*.luau" -File -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
Get-ChildItem -LiteralPath $DstLib -Filter "*.luau" -File -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
