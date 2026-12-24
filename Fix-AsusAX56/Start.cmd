@echo off
REM ===========================================================================
REM  ASUS USB-AX56 Fix - launcher with auto-elevation (UAC prompt)
REM  Usage:
REM     Start.cmd                                  -> report only
REM     Start.cmd -Action Tune -Force              -> apply power settings
REM     Start.cmd -Action All -InfPath "C:\AX56\netrtwlanu6.inf" -Force
REM  ASCII only on purpose: cmd.exe mangles non-ASCII batch files.
REM ===========================================================================
setlocal

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator rights...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs -ArgumentList '%*'"
    exit /b
)

set "PS1=%~dp0Fix-AsusAX56.ps1"
if not exist "%PS1%" (
    echo [ERROR] Fix-AsusAX56.ps1 not found next to this file.
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
echo.
pause
