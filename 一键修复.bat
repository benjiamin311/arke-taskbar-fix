@echo off
chcp 65001 >nul
title Arke Taskbar Fix - Run Once
echo Running one-time fix (no reboot needed)...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeTaskbar.ps1" %*
set RC=%ERRORLEVEL%
echo.
if "%RC%"=="0" (echo Done.) else (echo Finished with errors, exit code %RC%.)
echo.
pause
exit /b %RC%
