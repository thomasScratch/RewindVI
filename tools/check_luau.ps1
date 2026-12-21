<#
.SYNOPSIS
  Offline Luau validation for RewindVI (UTF-8-no-BOM + <256 KiB + bytecode compile + luau-analyze with vise/WAIT stubs).
  Uses the pinned Roblox Luau 0.751 in tools\bin\. The binaries are not committed: run
  tools\fetch_luau.ps1 once (it downloads and SHA-256 verifies the official release).
.EXAMPLE
  .\tools\check_luau.ps1
  .\tools\check_luau.ps1 -Path src
#>
param(
  [string]$Path = "src"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Bin = Join-Path $PSScriptRoot "bin"
$Analyze = Join-Path $Bin "luau-analyze.exe"
$Compile = Join-Path $Bin "luau-compile.exe"
$Target = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $Root $Path }

if (-not (Test-Path $Analyze) -or -not (Test-Path $Compile)) {
  throw "Luau toolchain missing in $Bin - run tools\fetch_luau.ps1 first (downloads Luau 0.751)."
}
if (-not (Test-Path $Target)) {
  Write-Host "Nothing to check at $Target (no .luau files yet — created in Phase 1)." -ForegroundColor Yellow
  exit 0
}

$Files = @(Get-ChildItem -Path $Target -Recurse -Filter "*.luau")
if ($Files.Count -eq 0) {
  Write-Host "No .luau files found under $Target." -ForegroundColor Yellow
  exit 0
}

# Standard Luau 0.751 CLI lacks --definitions, so stage a temp copy declaring ViceLuau globals (`vise`, `WAIT`).
# NOTE: Do NOT pass --formatter=plain — in Luau 0.751 it ALWAYS exits 0 even on TypeErrors!
# Use default formatter (writes diagnostics to stderr and exits 1 on any error).
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Preamble = "local vise: any = nil; local WAIT: any = nil; "
$StageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("rewindvi_luau_check_" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

$Failed = 0
try {
  foreach ($f in $Files) {
    if ($f.Length -gt 262144) {
      Write-Host "FAIL [SIZE > 256 KiB]: $($f.FullName) ($($f.Length) B)" -ForegroundColor Red
      $Failed++
      continue
    }
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
      Write-Host "FAIL [UTF-8 BOM]: $($f.FullName) (save as UTF-8 without BOM!)" -ForegroundColor Red
      $Failed++
      continue
    }

    # 1. Exact unmodified bytecode compile check (catches ALL syntax/compiler errors)
    & $Compile --binary $f.FullName | Out-Null
    if ($LASTEXITCODE -ne 0) {
      Write-Host "FAIL [COMPILE]: $($f.FullName)" -ForegroundColor Red
      $Failed++
      continue
    }

    # 2. Stage copy consuming ALL consecutive leading `--!` directives before injecting stubs
    $rel = if (Test-Path $Target -PathType Leaf) { $f.Name } else { $f.FullName.Substring($Target.Length).TrimStart('\', '/') }
    $stagePath = Join-Path $StageDir $rel
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $stagePath) | Out-Null
    $src = [System.IO.File]::ReadAllText($f.FullName, $Utf8NoBom)
    $lineOffset = 0
    if ($src -match '^((?:--!(?:strict|nonstrict|nocheck|native|optimize\s+\d+)\r?\n)+)') {
      $dirs = $Matches[1]
      $staged = $dirs + $Preamble + "`n" + $src.Substring($dirs.Length)
      $lineOffset = 1
    } else {
      $staged = $Preamble + $src
    }
    [System.IO.File]::WriteAllText($stagePath, $staged, $Utf8NoBom)

    # 3. Run luau-analyze default formatter (temporarily Continue so PS 5.1 doesn't throw on stderr)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $out = & $Analyze --mode=nonstrict $stagePath 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap

    if ($code -ne 0) {
      foreach ($line in $out) {
        $txt = "$line"
        if ($txt -match '^(.*?)\((\d+),(\d+)\):(.*)$') {
          $ln = if ($lineOffset -gt 0) { [Math]::Max(1, [int]$Matches[2] - $lineOffset) } else { [int]$Matches[2] }
          $col = if ($ln -eq 1 -and $lineOffset -eq 0) { [Math]::Max(1, [int]$Matches[3] - $Preamble.Length) } else { [int]$Matches[3] }
          Write-Host "$($f.FullName)($ln,$col):$($Matches[4])" -ForegroundColor Red
        } else {
          Write-Host ($txt.Replace($stagePath, $f.FullName)) -ForegroundColor Red
        }
      }
      Write-Host "FAIL [ANALYZE]: $($f.FullName)" -ForegroundColor Red
      $Failed++
      continue
    }
    Write-Host "OK   [$($f.Length) B]: $rel" -ForegroundColor Green
  }
} finally {
  Remove-Item -Path $StageDir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($Failed -gt 0) { exit 1 }
Write-Host "All $($Files.Count) .luau file(s) passed UTF-8-no-BOM + 256 KiB + compile + analyze (vise/WAIT stubs)." -ForegroundColor Cyan
