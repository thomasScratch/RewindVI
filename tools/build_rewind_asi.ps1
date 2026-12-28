param(
    [string]$OutPath = "",
    [string]$Gpp = "g++",
    [string]$Objdump = "objdump",
    [switch]$SkipImportCheck
)

$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$SrcDir = Join-Path $RepoRoot "src\rewind"
if ([string]::IsNullOrWhiteSpace($OutPath)) {
    $OutDir = Join-Path $RepoRoot "build"
    $OutPath = Join-Path $OutDir "RewindVI_Rewind.asi"
} else {
    $OutDir = Split-Path -Parent $OutPath
}

if (-not (Test-Path $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

$Sources = Get-ChildItem -Path $SrcDir -Filter "*.cpp" |
    Where-Object { $_.Name -notlike "*_test.cpp" } |
    Sort-Object Name |
    ForEach-Object { $_.FullName }

if (-not $Sources -or $Sources.Count -eq 0) {
    throw "No source files found in $SrcDir"
}

$CompileArgs = @(
    "-std=c++17",
    "-O2",
    "-Wall",
    "-Wextra",
    "-Werror",
    "-shared",
    "-static",
    "-static-libgcc",
    "-static-libstdc++",
    "-Wl,--subsystem,windows",
    "-I$SrcDir",
    "-o", $OutPath
) + $Sources + @(
    "-lkernel32",
    "-luser32"
)

Write-Host "Building $OutPath from $($Sources.Count) source files..."
& $Gpp @CompileArgs
if ($LASTEXITCODE -ne 0) {
    throw "g++ failed with exit code $LASTEXITCODE"
}

if (-not $SkipImportCheck) {
    $ObjdumpCmd = Get-Command $Objdump -ErrorAction SilentlyContinue
    if ($null -eq $ObjdumpCmd) {
        throw "objdump not found ($Objdump); pass -Objdump or -SkipImportCheck."
    }
    $Dump = & $Objdump -p $OutPath
    if ($LASTEXITCODE -ne 0) {
        throw "objdump failed with exit code $LASTEXITCODE"
    }
    $DllLines = $Dump | Select-String -Pattern "DLL Name:\s*(\S+)"
    $Dlls = @()
    foreach ($Line in $DllLines) {
        $Dlls += $Line.Matches[0].Groups[1].Value
    }
    Write-Host "Imported DLLs: $($Dlls -join ', ')"
    $Forbidden = $Dlls | Where-Object {
        $_ -imatch 'libstdc\+\+|libgcc|libwinpthread'
    }
    if ($Forbidden -and $Forbidden.Count -gt 0) {
        throw "Forbidden MinGW runtime DLL imports detected: $($Forbidden -join ', ')"
    }
}

Write-Host "SUCCESS: $OutPath"
