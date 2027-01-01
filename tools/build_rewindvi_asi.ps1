param(
    [string]$OutPath = "",
    [string]$Gcc = "gcc",
    [string]$Gpp = "g++",
    [string]$Objdump = "objdump",
    [switch]$SkipImportCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot  = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$BridgeDir = Join-Path $RepoRoot 'src\bridge'
$RewindDir = Join-Path $RepoRoot 'src\rewind'
$ObjDir    = Join-Path $RepoRoot 'build\obj_unified'

if ([string]::IsNullOrWhiteSpace($OutPath)) {
    $OutDir  = Join-Path $RepoRoot 'build'
    $OutPath = Join-Path $OutDir 'RewindVI.asi'
} else {
    $OutDir = Split-Path -Parent $OutPath
}

if (-not (Get-Command $Gcc -ErrorAction SilentlyContinue)) {
    throw "MinGW-w64 gcc not found ($Gcc)."
}
if (-not (Get-Command $Gpp -ErrorAction SilentlyContinue)) {
    throw "MinGW-w64 g++ not found ($Gpp)."
}
if (-not $SkipImportCheck -and -not (Get-Command $Objdump -ErrorAction SilentlyContinue)) {
    throw "MinGW-w64 objdump not found ($Objdump); pass -Objdump or -SkipImportCheck."
}

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
New-Item -ItemType Directory -Path $ObjDir -Force | Out-Null

# Remove stale objects from prior unified builds.
Get-ChildItem -Path $ObjDir -Filter '*.o' -ErrorAction SilentlyContinue | Remove-Item -Force

$CSources = @(Get-ChildItem -Path $BridgeDir -Filter '*.c' | Sort-Object Name)
$UnifiedEntry = Join-Path $BridgeDir 'rewindvi_unified.cpp'
$CppSources = @(
    @($UnifiedEntry) +
    @(Get-ChildItem -Path $RewindDir -Filter '*.cpp' |
        Where-Object { $_.Name -notlike '*_test.cpp' } |
        Sort-Object Name |
        ForEach-Object { $_.FullName })
)

if ($CSources.Count -eq 0) {
    throw "No C sources found in $BridgeDir"
}
if (-not (Test-Path -LiteralPath $UnifiedEntry)) {
    throw "Unified entry not found: $UnifiedEntry"
}
if ($CppSources.Count -lt 2) {
    throw "No rewind C++ sources found in $RewindDir"
}

$Objs = New-Object System.Collections.Generic.List[string]

foreach ($src in $CSources) {
    $obj = Join-Path $ObjDir ("c_" + $src.BaseName + '.o')
    $args = @(
        '-std=c11',
        '-O2',
        '-Wall',
        '-Wextra',
        '-Werror',
        '-DRWVI_UNIFIED_BUILD',
        "-I$BridgeDir",
        '-c', $src.FullName,
        '-o', $obj
    )
    Write-Host "[build_rewindvi_asi] gcc $($src.Name)"
    & $Gcc @args
    if ($LASTEXITCODE -ne 0) {
        throw "gcc failed on $($src.Name) with exit code $LASTEXITCODE"
    }
    $Objs.Add($obj)
}

foreach ($srcPath in $CppSources) {
    $srcItem = Get-Item -LiteralPath $srcPath
    $prefix = if ($srcPath -eq $UnifiedEntry) { 'bridge_' } else { 'rw_' }
    $obj = Join-Path $ObjDir ($prefix + $srcItem.BaseName + '.o')
    $args = @(
        '-std=c++17',
        '-O2',
        '-Wall',
        '-Wextra',
        '-Werror',
        '-DRWVI_UNIFIED_BUILD',
        "-I$BridgeDir",
        "-I$RewindDir",
        '-c', $srcPath,
        '-o', $obj
    )
    Write-Host "[build_rewindvi_asi] g++ $($srcItem.Name)"
    & $Gpp @args
    if ($LASTEXITCODE -ne 0) {
        throw "g++ failed on $($srcItem.Name) with exit code $LASTEXITCODE"
    }
    $Objs.Add($obj)
}

$LinkArgs = @(
    '-shared',
    '-static',
    '-static-libgcc',
    '-static-libstdc++',
    '-Wl,--subsystem,windows',
    '-o', $OutPath
) + $Objs.ToArray() + @('-lkernel32')

Write-Host "[build_rewindvi_asi] linking $OutPath ($($Objs.Count) objects)"
& $Gpp @LinkArgs
if ($LASTEXITCODE -ne 0) {
    throw "link failed with exit code $LASTEXITCODE"
}

$item = Get-Item -LiteralPath $OutPath
$hash = (Get-FileHash -LiteralPath $OutPath -Algorithm SHA256).Hash
Write-Host "[build_rewindvi_asi] Built $OutPath ($($item.Length) B, SHA256=$hash)"

if (-not $SkipImportCheck) {
    $Dump = & $Objdump -p $OutPath
    if ($LASTEXITCODE -ne 0) {
        throw "objdump failed with exit code $LASTEXITCODE"
    }

    $DllMatches = $Dump | Select-String -Pattern '^\s*DLL Name:\s*(\S+)'
    $Dlls = @($DllMatches | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($Dlls.Count -eq 0) {
        throw "No imported DLLs found in $OutPath"
    }
    Write-Host "[build_rewindvi_asi] Imported DLLs ($($Dlls.Count)): $($Dlls -join ', ')"
    foreach ($dll in $Dlls) {
        if ($dll -notmatch '^(KERNEL32\.dll|api-ms-win-crt-[a-z0-9-]+\.dll)$') {
            throw "Unexpected DLL dependency in ${OutPath}: $dll"
        }
    }

    # Verify export table has strictly 1 export: rwvi_get_telem_ptr.
    $ExportAddrCount = $null
    $NamePtrCount = $null
    $InNumberIn = $false
    $InNamePtrTable = $false
    $ExportNames = New-Object System.Collections.Generic.List[string]
    foreach ($line in $Dump) {
        if ($line -match '^Number in:\s*$') {
            $InNumberIn = $true
            continue
        }
        if ($line -match '^Table Addresses\s*$') {
            $InNumberIn = $false
            continue
        }
        if ($InNumberIn) {
            if ($line -match '^\s*Export Address Table\s+([0-9a-fA-F]+)\s*$') {
                $ExportAddrCount = [Convert]::ToInt32($Matches[1], 16)
                continue
            }
            if ($line -match '^\s*\[Name Pointer/Ordinal\] Table\s+([0-9a-fA-F]+)\s*$') {
                $NamePtrCount = [Convert]::ToInt32($Matches[1], 16)
                continue
            }
        }
        if ($line -match '^\[Ordinal/Name Pointer\] Table') {
            $InNamePtrTable = $true
            continue
        }
        if ($InNamePtrTable) {
            if ($line -match '^\s*Ordinal\s+Hint\s+Name\s*$') { continue }
            if ($line -match '^\s*\[\s*\d+\]\s+\+base\[\s*\d+\]\s+[0-9a-fA-F]+\s+(\S+)\s*$') {
                $ExportNames.Add($Matches[1])
            } elseif ($line.Trim() -ne '') {
                $InNamePtrTable = $false
            }
        }
    }

    Write-Host "[build_rewindvi_asi] Exported symbols ($($ExportNames.Count)): $($ExportNames -join ', ')"
    if ($ExportNames.Count -ne 1 -or $ExportNames[0] -ne 'rwvi_get_telem_ptr') {
        throw "Expected strictly 1 export ('rwvi_get_telem_ptr'), got ($($ExportNames.Count)): $($ExportNames -join ', ')"
    }
    if ($null -ne $ExportAddrCount -and $ExportAddrCount -ne 1) {
        throw "Expected Export Address Table count == 1, got $ExportAddrCount"
    }
    if ($null -ne $NamePtrCount -and $NamePtrCount -ne 1) {
        throw "Expected Name Pointer/Ordinal Table count == 1, got $NamePtrCount"
    }
}

Write-Host "SUCCESS: $OutPath"
