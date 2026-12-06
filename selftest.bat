@echo off
chcp 65001 >nul
title OPENHC-PC
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\WirelessSim.ps1" -Headless
echo.
echo exit code = %errorlevel%
pause