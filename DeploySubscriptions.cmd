@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\PatchSubscription.ps1" -Mode Apply
set "exitCode=%ERRORLEVEL%"
pause
exit /b %exitCode%
