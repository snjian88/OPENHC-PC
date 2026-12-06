@echo off
chcp 65001 >nul
title OPENHC-PC
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\Setup.ps1" -Check
if errorlevel 2 (
  echo.
  echo [!] Missing dependencies. Run: powershell -File tools\Setup.ps1
  pause
  exit /b 1
)
echo ==================================================
echo   OPENHC-PC  -  HiCar car head-unit simulator (Windows)
echo   1) Click [Start] in the window
echo   2) Scan the QR code with phone HiCar
echo ==================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0tools\WirelessSim.ps1"
if errorlevel 1 echo [ERROR] OPENHC-PC exited with code %errorlevel%