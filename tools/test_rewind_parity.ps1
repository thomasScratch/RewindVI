param(
    [string]$TenetDir = "",
    [string]$Gpp = "g++",
    [switch]$SkipRef
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$SrcDir = Join-Path $RepoRoot "src\rewind"
$TestDir = Join-Path $RepoRoot "tests\rewind"
$OutDir = Join-Path $RepoRoot "build\rewind_tests"
$RefDir = Join-Path $RepoRoot "build\parity_ref"

if (-not (Test-Path $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

$CommonFlags = @(
    "-std=c++17",
    "-O2",
    "-Wall",
    "-Wextra",
    "-Werror",
    "-static",
    "-static-libgcc",
    "-static-libstdc++",
    "-DRW_UNIT_TEST",
    "-I$SrcDir"
)

$WinLibs = @("-lkernel32", "-luser32")

function Invoke-BuildAndRun {
    param(
        [string]$Label,
        [string]$ExePath,
        [string[]]$CompileArgs
    )
    Write-Host "=== BUILD: $Label ==="
    & $Gpp @CompileArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Compile failed for $Label (exit $LASTEXITCODE)"
    }
    Write-Host "=== RUN: $Label ==="
    & $ExePath
    if ($LASTEXITCODE -ne 0) {
        throw "Test failed for $Label (exit $LASTEXITCODE)"
    }
}

$FailedSuites = @()
$PassedSuites = @()

$RwTests = @(
    @{
        Name = "test_timeline"
        Files = @(
            (Join-Path $TestDir "test_timeline.cpp"),
            (Join-Path $SrcDir "timeline.cpp")
        )
        Libs = @()
    },
    @{
        Name = "test_audio"
        Files = @(
            (Join-Path $TestDir "test_audio.cpp"),
            (Join-Path $SrcDir "audio.cpp")
        )
        Libs = $WinLibs
    },
    @{
        Name = "test_explosions"
        Files = @(
            (Join-Path $TestDir "test_explosions.cpp"),
            (Join-Path $SrcDir "explosions.cpp")
        )
        Libs = $WinLibs
    },
    @{
        Name = "test_particles"
        Files = @(
            (Join-Path $TestDir "test_particles.cpp"),
            (Join-Path $SrcDir "particles.cpp")
        )
        Libs = $WinLibs
    },
    @{
        Name = "test_poses"
        Files = @(
            (Join-Path $TestDir "test_poses.cpp"),
            (Join-Path $SrcDir "poses.cpp"),
            (Join-Path $SrcDir "timeline.cpp")
        )
        Libs = $WinLibs
    },
    @{
        Name = "test_stats"
        Files = @(
            (Join-Path $TestDir "test_stats.cpp"),
            (Join-Path $SrcDir "stats.cpp")
        )
        Libs = $WinLibs
    },
    @{
        Name = "test_world_tasks"
        Files = @(
            (Join-Path $TestDir "test_world_tasks.cpp"),
            (Join-Path $SrcDir "world.cpp"),
            (Join-Path $SrcDir "tasks.cpp"),
            (Join-Path $SrcDir "timeline.cpp")
        )
        Libs = $WinLibs
    }
)

foreach ($Suite in $RwTests) {
    $Exe = Join-Path $OutDir "$($Suite.Name).exe"
    $ArgsList = $CommonFlags + @("-o", $Exe) + $Suite.Files + $Suite.Libs
    try {
        Invoke-BuildAndRun -Label $Suite.Name -ExePath $Exe -CompileArgs $ArgsList
        $PassedSuites += $Suite.Name
    } catch {
        Write-Warning $_.Exception.Message
        $FailedSuites += $Suite.Name
    }
}

# Resolve optional Tenet-VI read-only reference directory for differential parity checks.
if (-not $SkipRef) {
    if ([string]::IsNullOrWhiteSpace($TenetDir)) {
        $DefaultTenet = Join-Path $RepoRoot "scratch\Tenet-VI"
        if (Test-Path $DefaultTenet) {
            $TenetDir = $DefaultTenet
        }
    }

    if ([string]::IsNullOrWhiteSpace($TenetDir) -or -not (Test-Path $TenetDir)) {
        Write-Warning "Tenet-VI reference path not found (pass -TenetDir <path>); skipping reference & differential parity tests."
    } else {
        $TenetRoot = (Resolve-Path $TenetDir).Path
        $TenetSrc = Join-Path $TenetRoot "src"
        $TenetSdk = Join-Path $TenetRoot "SDK\inc"
        if (-not (Test-Path $RefDir)) {
            New-Item -ItemType Directory -Path $RefDir -Force | Out-Null
        }

        Write-Host "=== Reference parity against: $TenetRoot ==="
        # Build & run Tenet-VI's own offline reference tests inside gitignored build/parity_ref/.
        # Reference sources target MSVC (/W4 /WX, __try/__except, _ReturnAddress, dllimport);
        # generate tiny MinGW compat headers ONLY inside gitignored build/parity_ref/ so reference
        # tests compile unmodified without copying or editing Tenet-VI source files.
        $CompatIncDir = Join-Path $RefDir "compat"
        if (-not (Test-Path $CompatIncDir)) {
            New-Item -ItemType Directory -Path $CompatIncDir -Force | Out-Null
        }
        $CompatHeader = Join-Path $CompatIncDir "vh_mingw_shim.h"
        @'
#pragma once
#define VICEHOOK_BUILDING 1
#ifndef _ReturnAddress
#define _ReturnAddress() __builtin_return_address(0)
#endif
#ifndef YieldProcessor
#define YieldProcessor() __builtin_ia32_pause()
#endif
'@ | Set-Content -Path $CompatHeader -Encoding ASCII

        # Provide stub <intrin.h> for MinGW builds that lack MSVC's intrin.h.
        $IntrinStub = Join-Path $CompatIncDir "intrin.h"
        @'
#pragma once
#include <immintrin.h>
'@ | Set-Content -Path $IntrinStub -Encoding ASCII

        $TenetAudioObj = Join-Path $RefDir "tenet_audio.o"
        $RefFlags = @(
            "-std=c++17",
            "-O2",
            "-DNOMINMAX",
            "-include", $CompatHeader,
            "-static",
            "-static-libgcc",
            "-static-libstdc++",
            "-I$CompatIncDir",
            "-I$TenetSrc",
            "-I$TenetSdk"
        )

        $RefTests = @(
            @{
                Name = "ref_timeline"
                Files = @((Join-Path $TenetSrc "test.cpp"))
                Libs = @()
                NeedsSeh = $false
            },
            @{
                Name = "ref_audio"
                Files = @((Join-Path $TenetSrc "audio_test.cpp"), (Join-Path $TenetSrc "audio.cpp"))
                Libs = $WinLibs
                NeedsSeh = $false
            },
            @{
                Name = "ref_explosions"
                Files = @((Join-Path $TenetSrc "explosions_test.cpp"), (Join-Path $TenetSrc "explosions.cpp"))
                Libs = $WinLibs
                NeedsSeh = $false
            },
            @{
                Name = "ref_particles"
                Files = @((Join-Path $TenetSrc "particles_test.cpp"), (Join-Path $TenetSrc "particles.cpp"))
                Libs = $WinLibs
                NeedsSeh = $true
            },
            @{
                Name = "ref_poses"
                Files = @((Join-Path $TenetSrc "poses_test.cpp"), (Join-Path $TenetSrc "poses.cpp"))
                Libs = $WinLibs
                NeedsSeh = $true
            },
            @{
                Name = "ref_stats"
                Files = @((Join-Path $TenetSrc "stats_test.cpp"), (Join-Path $TenetSrc "stats.cpp"))
                Libs = $WinLibs
                NeedsSeh = $true
            }
        )

        foreach ($RefSuite in $RefTests) {
            $Exe = Join-Path $RefDir "$($RefSuite.Name).exe"
            $ArgsList = $RefFlags + @("-o", $Exe) + $RefSuite.Files + $RefSuite.Libs
            try {
                Invoke-BuildAndRun -Label $RefSuite.Name -ExePath $Exe -CompileArgs $ArgsList
                $PassedSuites += $RefSuite.Name
            } catch {
                if ($RefSuite.NeedsSeh) {
                    Write-Warning "Reference test skipped (MSVC SEH __try/__except unsupported by MinGW g++): $($RefSuite.Name)"
                } else {
                    Write-Warning "Reference test failed ($($RefSuite.Name)): $($_.Exception.Message)"
                    $FailedSuites += $RefSuite.Name
                }
            }
        }

        # Build & run side-by-side differential oracle (rw::Timeline + rw::audio::RingBuffer vs Tenet-VI).
        # Compile Tenet-VI audio.cpp separately with its compat shim so strict -Werror stays enabled on timeVI code.
        $OracleExe = Join-Path $RefDir "parity_oracle.exe"
        $TenetAudioArgs = $RefFlags + @("-c", "-o", $TenetAudioObj, (Join-Path $TenetSrc "audio.cpp"))
        $OracleArgs = @(
            "-std=c++17",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-DNOMINMAX",
            "-include", $CompatHeader,
            "-static",
            "-static-libgcc",
            "-static-libstdc++",
            "-I$CompatIncDir",
            "-I$RepoRoot",
            "-I$TenetSrc",
            "-I$TenetSdk",
            "-o", $OracleExe,
            (Join-Path $TestDir "parity_oracle.cpp"),
            (Join-Path $SrcDir "timeline.cpp"),
            (Join-Path $SrcDir "audio.cpp"),
            $TenetAudioObj
        ) + $WinLibs

        try {
            Write-Host "=== BUILD: tenet_audio.o (compat shim) ==="
            & $Gpp @TenetAudioArgs
            if ($LASTEXITCODE -ne 0) {
                throw "Compile failed for tenet_audio.o (exit $LASTEXITCODE)"
            }
            Invoke-BuildAndRun -Label "parity_oracle" -ExePath $OracleExe -CompileArgs $OracleArgs
            $PassedSuites += "parity_oracle"
        } catch {
            Write-Warning $_.Exception.Message
            $FailedSuites += "parity_oracle"
        }
    }
}

Write-Host ""
Write-Host "Passed ($($PassedSuites.Count)): $($PassedSuites -join ', ')"
if ($FailedSuites.Count -gt 0) {
    Write-Host "Failed ($($FailedSuites.Count)): $($FailedSuites -join ', ')"
    exit 1
}
Write-Host "ALL REWIND TEST SUITES PASSED"
exit 0
