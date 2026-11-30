@echo off
:: ---------------------------------------------------------------
::  HFS dashboard - LOCAL mode push loop
::  Use this only when HFS_Publisher runs with InpMode = Local.
::  The publisher writes the CSVs into MT5's Common\Files folder;
::  this copies them into your clone of the repo and pushes.
:: ---------------------------------------------------------------
:: --- CONFIGURATION ---
SET "WEB_DIR=C:\Users\Public\HFS_Dashboard"
SET "MT5_FILES=%APPDATA%\MetaQuotes\Terminal\Common\Files"
SET "WAIT_SECONDS=300"

echo ---------------------------------------------------
echo HFS DASHBOARD SYNC (LOOP MODE)
echo Source : %MT5_FILES%
echo Repo   : %WEB_DIR%
echo ---------------------------------------------------

:LOOP
echo.
echo [%DATE% %TIME%] Starting update cycle...
cd /d "%WEB_DIR%"

:: 1. Bring in the newest files from MT5
copy /Y "%MT5_FILES%\HFS_*.csv" "%WEB_DIR%\" >nul

:: 2. Commit only if something changed
git add -A -- "*.csv"
git diff --cached --quiet
if errorlevel 1 (
    git commit -m "HFS auto update: %date% %time%"
    git pull --rebase origin main
    git push origin main
    echo Update pushed.
) else (
    echo No new trades.
)

echo Waiting %WAIT_SECONDS% seconds...
timeout /t %WAIT_SECONDS% /nobreak >nul
goto LOOP
