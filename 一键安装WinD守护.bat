@echo off
chcp 65001 >nul
title Arke WinD Guard - Install
echo Installing Win+D guard (no admin needed)...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-ArkeWinD.ps1"
set RC=%ERRORLEVEL%
echo.
if "%RC%"=="0" (echo Done.) else (echo Finished with errors, exit code %RC%.)
echo.
pause
exit /b %RC%
