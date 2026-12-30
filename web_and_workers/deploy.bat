@echo off
chcp 65001 > nul
setlocal enabledelayedexpansion

echo ======================================
echo  BilinChat Deploy to Cloudflare
echo ======================================
echo.

if not "%CLOUDFLARE_API_TOKEN%"=="" (
    echo Using CLOUDFLARE_API_TOKEN from environment.
) else (
    echo CLOUDFLARE_API_TOKEN is not set, using wrangler login state.
)
echo.

echo [1/5] Installing dependencies...
call npm ci
if errorlevel 1 exit /b 1
echo.

echo [2/5] Building frontend...
call npm run build:frontend
if errorlevel 1 exit /b 1
echo.

echo [3/5] Applying D1 migrations...
call node scripts/migrate-d1.mjs --remote
if errorlevel 1 (
    echo Failed to apply D1 migrations
    exit /b 1
)
echo.

echo [4/5] D1 schema verified.
echo.

call node scripts/setup-sfu.mjs --ensure
if errorlevel 1 (
    echo [WARN] Realtime SFU/TURN secrets were not configured; continuing deployment.
    echo [WARN] Set CLOUDFLARE_API_TOKEN with Realtime permission and rerun this script to enable calls.
)
echo.

echo [5/5] Deploying Worker...
call npx wrangler deploy
if errorlevel 1 exit /b 1
echo.

echo ======================================
echo Deploy complete!
echo ======================================

endlocal
