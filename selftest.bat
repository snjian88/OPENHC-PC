@echo off
chcp 65001 >nul
title OPENHC-PC selftest
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\Setup.ps1" -Check
if errorlevel 2 pause & exit /b 1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\WirelessSim.ps1" -Headless
echo.
echo exit code = %errorlevel%
pause