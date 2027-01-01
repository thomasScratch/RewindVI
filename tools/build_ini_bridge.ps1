Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$SrcPath  = Join-Path $RepoRoot 'src\bridge\rewindvi_ini_bridge.c'
$ScPath   = Join-Path $RepoRoot 'src\bridge\rewindvi_splitclock.c'
$BuildDir = Join-Path $RepoRoot 'build'
$OutAsi   = Join-Path $BuildDir 'RewindVI_INI.asi'

if (-not (Test-Path -LiteralPath $SrcPath)) {
    throw "Source file not found: $SrcPath"
}
if (-not (Test-Path -LiteralPath $ScPath)) {
    throw "Source file not found: $ScPath"
}
if (-not (Get-Command gcc -ErrorAction SilentlyContinue)) {
    throw "MinGW-w64 gcc not found on PATH."
}
if (-not (Get-Command objdump -ErrorAction SilentlyContinue)) {
    throw "MinGW-w64 objdump not found on PATH."
}

New-Item -ItemType Directory -Path $BuildDir -Force | Out-Null

$gccArgs = @(
    '-std=c11',
    '-O2',
    '-Wall',
    '-Wextra',
    '-Werror',
    '-shared',
    '-static',
    '-static-libgcc',
    '-Wl,--subsystem,windows',
    '-o', $OutAsi,
    $SrcPath,
    $ScPath,
    '-lkernel32'
)

Write-Host "[build_ini_bridge] gcc $($gccArgs -join ' ')"
& gcc @gccArgs
if ($LASTEXITCODE -ne 0) {
    throw "gcc failed with exit code $LASTEXITCODE"
}

$item = Get-Item -LiteralPath $OutAsi
$hash = (Get-FileHash -LiteralPath $OutAsi -Algorithm SHA256).Hash
Write-Host "[build_ini_bridge] Built $OutAsi ($($item.Length) B, SHA256=$hash)"

$objdumpOut = & objdump -p $OutAsi
if ($LASTEXITCODE -ne 0) {
    throw "objdump failed with exit code $LASTEXITCODE"
}
$imports = $objdumpOut | Select-String 'DLL Name'
Write-Host "[build_ini_bridge] Imported DLLs:"
foreach ($line in $imports) {
    $dllName = $line.Line.Trim()
    Write-Host "  $dllName"
    if ($dllName -notmatch '^(DLL Name:\s+)?(KERNEL32\.dll|api-ms-win-crt-[a-z0-9-]+\.dll|ucrtbase\.dll|msvcrt\.dll)$') {
        throw "Unexpected DLL dependency in ${OutAsi}: $dllName"
    }
}
