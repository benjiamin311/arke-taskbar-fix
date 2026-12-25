@echo off
chcp 65001 >nul
title Arke Taskbar Fix - Uninstall
echo Removing autostart + guard, restoring taskbar topmost...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeTaskbar.ps1" -Uninstall
echo.
pause
