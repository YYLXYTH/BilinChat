@echo off
chcp 65001 > nul
setlocal enabledelayedexpansion

echo ======================================
echo BilinChat Local Dev Environment
echo ======================================
echo.

REM Step 1: Install dependencies
echo [1/5] Installing dependencies...
call npm install
if errorlevel 1 (
    echo Failed to install dependencies
    exit /b 1
)

REM Step 2: Build frontend
echo [2/5] Building frontend...
call npm run build
if errorlevel 1 (
    echo Failed to build frontend
    exit /b 1
)

REM Step 3: Initialize local D1 database (fresh schema or guarded incremental migrations)
echo [3/5] Initializing local D1 database...
call node scripts/migrate-d1.mjs --local
if errorlevel 1 (
    echo Failed to initialize D1 database
    exit /b 1
)

REM Step 4: Create admin user
echo [4/5] Creating admin user...
set BILINCHAT_ADMIN_USERNAME=admin
set BILINCHAT_ADMIN_PASSWORD=admin
set BILINCHAT_ADMIN_DISPLAY_NAME=Administrator
call node .github/scripts/generate-admin-bootstrap-sql.mjs
call npx wrangler d1 execute bilinchat-db --local --file=.tmp/bilinchat-admin-upsert.sql
if errorlevel 1 (
    echo Failed to create admin user
    exit /b 1
)

REM Step 5: Start dev servers
echo [5/5] Starting dev servers...

REM Start wrangler dev in a separate window
start "BilinChat-Worker" cmd /c "npx wrangler dev --port 8787"

REM Wait for wrangler to start
timeout /t 4 /nobreak > nul

echo.
echo ======================================
echo  BilinChat Local Dev is Ready
echo ======================================
echo.
echo  ^>^> Admin Account
echo     Username: admin
echo     Password: admin
echo.
echo  ^>^> Access URLs
echo     Frontend (HMR): http://localhost:5173
echo     Backend API:    http://localhost:8787
echo.
echo  Close this window to stop all servers
echo ======================================
echo.

REM Start vite dev in current window (frontend with HMR)
call npx vite --config frontend/vite.config.js

REM Cleanup: kill wrangler when vite exits
taskkill /f /fi "WINDOWTITLE eq BilinChat-Worker" > nul 2>&1

endlocal
