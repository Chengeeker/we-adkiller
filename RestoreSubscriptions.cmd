@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\PatchSubscription.ps1" -Mode Restore
set "exitCode=%ERRORLEVEL%"
pause
exit /b %exitCode%
