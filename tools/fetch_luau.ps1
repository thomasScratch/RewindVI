<#
.SYNOPSIS
  Downloads the pinned Roblox Luau toolchain (0.751) used by tools\check_luau.ps1 and tests\*.luau.
.DESCRIPTION
  The Luau binaries are NOT committed to this repository (see .gitignore). This script
  fetches luau-windows.zip from the official luau-lang/luau release, verifies its SHA-256,
  and extracts luau.exe, luau-compile.exe and luau-analyze.exe into tools\bin\.
  The release workflow runs it automatically before validating the sources.
.EXAMPLE
  .\tools\fetch_luau.ps1
.EXAMPLE
  .\tools\fetch_luau.ps1 -Force
#>
param(
  [switch]$Force
)

$ErrorActionPreference = 'Stop'

$Version = '0.751'
$Url = "https://github.com/luau-lang/luau/releases/download/$Version/luau-windows.zip"
$Sha256 = '07381c4c45006cbf4e26082729163ad89a7dea41430430c5dbb1322ab99e1752'
$Bin = Join-Path $PSScriptRoot 'bin'
$Exes = @('luau.exe', 'luau-compile.exe', 'luau-analyze.exe')

if (-not $Force -and (Test-Path -LiteralPath $Bin)) {
  $missing = @($Exes | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Bin $_) -PathType Leaf) })
  if ($missing.Count -eq 0) {
    Write-Host "Luau $Version already present in $Bin" -ForegroundColor Green
    exit 0
  }
}

# PowerShell 5.1 still defaults to TLS 1.0 for Invoke-WebRequest; GitHub needs 1.2+.
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
  # Older/newer runtimes without Tls12 in the enum: leave the default alone.
}

$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("rewindvi_luau_" + [Guid]::NewGuid().ToString('N'))
$Zip = Join-Path $Work 'luau-windows.zip'
$Out = Join-Path $Work 'out'
New-Item -ItemType Directory -Force -Path $Work | Out-Null

try {
  Write-Host "Downloading Luau $Version from $Url"
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest -Uri $Url -OutFile $Zip -UseBasicParsing

  $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Zip).Hash.ToLowerInvariant()
  if ($hash -ne $Sha256) {
    throw "Luau $Version zip SHA-256 mismatch: expected $Sha256, got $hash"
  }
  Write-Host "SHA-256 OK: $hash"

  Expand-Archive -LiteralPath $Zip -DestinationPath $Out -Force

  New-Item -ItemType Directory -Force -Path $Bin | Out-Null
  foreach ($name in $Exes) {
    $found = Get-ChildItem -LiteralPath $Out -Recurse -Filter $name -File | Select-Object -First 1
    if (-not $found) { throw "$name not found inside luau-windows.zip" }
    Copy-Item -LiteralPath $found.FullName -Destination (Join-Path $Bin $name) -Force
  }
} finally {
  Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

foreach ($name in $Exes) {
  $p = Join-Path $Bin $name
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "Missing $p after extraction" }
}
Write-Host "Luau $Version installed into $Bin" -ForegroundColor Green
