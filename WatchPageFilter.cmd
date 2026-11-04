@echo off
setlocal
where node >nul 2>nul
if errorlevel 1 (
    echo Node.js 22 or newer is required.
    pause
    exit /b 1
)
node "%~dp0tools\FilterPages.mjs" watch
set "result=%errorlevel%"
pause
exit /b %result%
