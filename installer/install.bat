@echo off
setlocal EnableExtensions DisableDelayedExpansion
title RewindVI

rem ------------------------------------------------------------------
rem  RewindVI installer. Works from the local RewindVI\ folder next to
rem  this file. Also downloads the latest ViceHook runtime files
rem  (ViceHook.dll, ViceLuau.asi) from the official ViceHook repository
rem  (https://github.com/0x000NULL/vicehook) when they are missing; if
rem  older files are already there it asks before replacing them, and
rem  matching files are left alone.
rem
rem  Installs scripts\RewindVI.luau, scripts\lib\rewindvi_*.luau, and
rem  RewindVI_INI.asi (when present in payload). Preserves RewindVI.ini,
rem  ViceHook files, and all other mods.
rem
rem  Double-click or run in cmd : asks for the mods folder and installs.
rem  install.bat <path>          same, path given on the command line
rem  install.bat -ModsFolder X   install into X without asking
rem  install.bat -Uninstall      remove RewindVI scripts and RewindVI_INI.asi
rem  install.bat -DryRun         show what would happen, change nothing
rem  install.bat -Verbose        print every step
rem  install.bat -Yes            use the detected mods folder, never ask
rem  install.bat -Help           this text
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
set "PS_SCRIPT=%SCRIPT_DIR%\vicehook.ps1"
if "%SCRIPT_DIR:~-1%"=="\" set "PS_SCRIPT=%SCRIPT_DIR%vicehook.ps1"
set "PAYLOAD=%SCRIPT_DIR%\RewindVI"
if "%SCRIPT_DIR:~-1%"=="\" set "PAYLOAD=%SCRIPT_DIR%RewindVI"

set "MODE=install"
set "MODS_ARG="
set "DRYRUN=0"
set "YES=0"
set "VERBOSE=0"
set "RC=0"

:parse_args
if "%~1"=="" goto args_done
set "ARG=%~1"
if /i "%ARG%"=="-Help" goto usage
if "%ARG%"=="/?" goto usage
if /i "%ARG%"=="-Uninstall" set "MODE=uninstall" & shift & goto parse_args
if /i "%ARG%"=="-Update" shift & goto parse_args
if /i "%ARG%"=="-DryRun" set "DRYRUN=1" & shift & goto parse_args
if /i "%ARG%"=="-Yes" set "YES=1" & shift & goto parse_args
if /i "%ARG%"=="-Verbose" set "VERBOSE=1" & shift & goto parse_args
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
if "%DRYRUN%"=="1" set "VERBOSE=1"

if /i "%MODE%"=="uninstall" goto check_ps
if not exist "%PAYLOAD%\RewindVI.luau" goto missing_entry
if not exist "%PAYLOAD%\lib\rewindvi_*.luau" goto missing_lib
goto check_ps

:missing_entry
echo ERROR: "%PAYLOAD%\RewindVI.luau" is missing - extract the whole zip first
set "RC=3"
goto after_run

:missing_lib
echo ERROR: "%PAYLOAD%\lib\rewindvi_*.luau" is missing - extract the whole zip first
set "RC=3"
goto after_run

:check_ps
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
rem  When called by update.ps1 (REWINDVI_FROM_UPDATER=1), the mods folder is
rem  passed via REWINDVI_MODS_FOLDER so cmd.exe never parses special chars.
if not "%REWINDVI_FROM_UPDATER%"=="1" set "REWINDVI_MODS_FOLDER="
set "REWINDVI_SCRIPT_DIR=%SCRIPT_DIR%"
set "REWINDVI_MODS_ARG=%MODS_ARG%"
set "PS_FLAGS="
if "%YES%"=="1" set "PS_FLAGS=%PS_FLAGS% -Yes"
if "%DRYRUN%"=="1" set "PS_FLAGS=%PS_FLAGS% -DryRun"
if "%VERBOSE%"=="1" set "PS_FLAGS=%PS_FLAGS% -Detailed"

set "ACTION=RunInstall"
if /i "%MODE%"=="uninstall" set "ACTION=RunUninstall"

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Action %ACTION%%PS_FLAGS%
set "RC=%ERRORLEVEL%"
goto after_run

:usage
echo.
echo RewindVI installer
echo.
echo   install.bat                  ask for the mods folder and install
echo   install.bat PATH             install into PATH without asking
echo   install.bat -ModsFolder DIR  same as install.bat DIR
echo   install.bat -Uninstall       remove RewindVI scripts and RewindVI_INI.asi
echo   install.bat -DryRun          show actions, change nothing
echo   install.bat -Verbose         print every step
echo   install.bat -Yes             use the auto-detected folder, never ask
echo.
echo ViceHook.dll and ViceLuau.asi are downloaded from the latest official
echo ViceHook release (github.com/0x000NULL/vicehook) when missing. Older
echo copies are replaced only after you say yes (-Yes says yes already);
echo copies that already match the latest release are left alone.
echo.
echo RewindVI.ini, ViceHook files, and other mods are preserved on update
echo and uninstall.
echo.
echo Output on success: OK, or VERSION old -^> new when updating.
echo Set REWINDVI_NO_PAUSE=1 to skip the pause prompt when scripting.
set "RC=0"

:after_run
if "%PAUSE_AT_END%"=="1" (
  echo.
  echo Press any key to close this window . . .
  pause >nul
)
endlocal & exit /b %RC%
