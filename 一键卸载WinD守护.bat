@echo off
chcp 65001 >nul
title Arke WinD Guard - Uninstall
echo Removing Win+D guard...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeWinD.ps1" -Uninstall
echo.
pause
