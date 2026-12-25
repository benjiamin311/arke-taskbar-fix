@echo off
chcp 65001 >nul
title Arke Taskbar Fix - Status
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeTaskbar.ps1" -Status
echo.
pause
