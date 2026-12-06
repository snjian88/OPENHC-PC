@echo off
chcp 65001 >nul
title OPENHC-PC
cd /d "%~dp0"
echo ==================================================
echo   OPENHC-PC  -  HiCar car head-unit simulator for Windows
echo   1) Click [Start] in the window
echo   2) Scan the QR code with phone HiCar
echo   3) Video/audio/touch work in the window
echo ==================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0tools\WirelessSim.ps1"
if errorlevel 1 echo [ERROR] OPENHC-PC exited with code %errorlevel%