@echo off
setlocal EnableExtensions DisableDelayedExpansion
title RewindVI update

rem ------------------------------------------------------------------
rem  RewindVI updater. Compares the installed version with the latest
rem  GitHub release of RewindVI and downloads + installs the newer one.
rem  If RewindVI files are not installed at all, asks whether to run
rem  install.bat.
rem
rem  update.bat                   update the remembered / detected mods folder
rem  update.bat PATH              use PATH as the mods folder
rem  update.bat -ModsFolder DIR   same as update.bat DIR
rem  update.bat -DryRun           show what would happen, change nothing
rem  update.bat -Verbose          print every step
rem  update.bat -Yes              answer yes to prompts
rem  update.bat -Help             show the updater help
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

set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" if not "%SCRIPT_DIR:~-2%"==":\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"
set "PS_SCRIPT=%SCRIPT_DIR%\update.ps1"
if "%SCRIPT_DIR:~-1%"=="\" set "PS_SCRIPT=%SCRIPT_DIR%update.ps1"

set "MODS_ARG="
set "UP_FLAGS="
set "RC=0"

:parse_args
if "%~1"=="" goto args_done
set "ARG=%~1"
if /i "%ARG%"=="-Help" set "UP_FLAGS=%UP_FLAGS% -Help" & shift & goto parse_args
if "%ARG%"=="/?" set "UP_FLAGS=%UP_FLAGS% -Help" & shift & goto parse_args
if /i "%ARG%"=="-DryRun" set "UP_FLAGS=%UP_FLAGS% -DryRun" & shift & goto parse_args
if /i "%ARG%"=="-Yes" set "UP_FLAGS=%UP_FLAGS% -Yes" & shift & goto parse_args
if /i "%ARG%"=="-Verbose" set "UP_FLAGS=%UP_FLAGS% -Verbose" & shift & goto parse_args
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
if not exist "%PS_SCRIPT%" goto missing_ps1
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%PS_EXE%" goto run_ps
set "PS_EXE="
for /f "delims=" %%P in ('where powershell.exe 2^>nul') do if not defined PS_EXE set "PS_EXE=%%P"
if defined PS_EXE goto run_ps
echo ERROR: Windows PowerShell (powershell.exe) was not found.
set "RC=7"
goto after_run

:missing_ps1
echo ERROR: "%PS_SCRIPT%" is missing - extract the whole zip first
set "RC=3"
goto after_run

:run_ps
rem  Reset module path so Windows PowerShell 5.1 launched from pwsh 7 does
rem  not try loading PowerShell 7 modules (breaks Get-FileHash etc.).
set "PSModulePath=%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
set "REWINDVI_MODS_ARG=%MODS_ARG%"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%"%UP_FLAGS%
set "RC=%ERRORLEVEL%"

:after_run
if "%PAUSE_AT_END%"=="1" (
  echo.
  echo Press any key to close this window . . .
  pause >nul
)
endlocal & exit /b %RC%
