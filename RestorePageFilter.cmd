@echo off
setlocal
where node >nul 2>nul
if errorlevel 1 (
    echo To restore the page without Node.js, reload it or close and reopen the article.
    pause
    exit /b 1
)
node "%~dp0tools\FilterPages.mjs" restore
set "result=%errorlevel%"
if not "%result%"=="0" echo You can also restore by reloading the page or reopening the article.
pause
exit /b %result%
