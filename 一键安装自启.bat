@echo off
chcp 65001 >nul
title Arke Taskbar Fix - Install Autostart
echo Installing fix + boot autostart (auto-repair after shell/kernel upgrade)...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeTaskbar.ps1" -InstallStartup %*
set RC=%ERRORLEVEL%
echo.
if "%RC%"=="0" (echo Done. Autostart installed.) else (echo Finished with errors, exit code %RC%.)
echo.
pause
exit /b %RC%
