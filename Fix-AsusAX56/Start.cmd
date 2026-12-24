@echo off
REM ===========================================================================
REM  ASUS USB-AX56 Fix - launcher.
REM  Usage:
REM     Start.cmd                                  -> report only (no admin needed)
REM     Start.cmd -Action Tune -Force              -> apply power settings
REM     Start.cmd -Action CleanDriver -Force       -> remove old driver (unplug adapter first!)
REM     Start.cmd -Action All -InfPath "C:\AX56\netrtwlanu6.inf" -Force
REM     Start.cmd -Action Monitor -Minutes 120      -> live drop log to CSV
REM
REM  Elevation is handled by the PowerShell script itself (UAC prompt appears
REM  automatically for any action other than Report).
REM  ASCII only on purpose: cmd.exe mangles non-ASCII batch files.
REM ===========================================================================
setlocal
set "PS1=%~dp0Fix-AsusAX56.ps1"
if not exist "%PS1%" (
    echo [ERROR] Fix-AsusAX56.ps1 not found next to this file.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
echo.
pause
