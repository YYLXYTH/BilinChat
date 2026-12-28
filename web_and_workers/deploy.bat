REM $env:EDGECHAT_ADMIN_DISPLAY_NAME = "admin"
REM $env:EDGECHAT_ADMIN_USERNAME = "admin"

@echo off
chcp 65001 > nul
setlocal enabledelayedexpansion

REM Credentials come from the environment (CLOUDFLARE_API_TOKEN / CLOUDFLARE_ACCOUNT_ID).
if "%CLOUDFLARE_API_TOKEN%"=="" set "CLOUDFLARE_API_TOKEN="
if "%CLOUDFLARE_ACCOUNT_ID%"=="" set "CLOUDFLARE_ACCOUNT_ID="

echo ======================================
echo  EdgeChat Deploy to Cloudflare
echo ======================================
echo.

if "%CLOUDFLARE_API_TOKEN%"=="" (
    echo [ERROR] CLOUDFLARE_API_TOKEN not set
    echo   set CLOUDFLARE_API_TOKEN=your_api_token
    exit /b 1
)
if "%CLOUDFLARE_ACCOUNT_ID%"=="" (
    echo [ERROR] CLOUDFLARE_ACCOUNT_ID not set
    echo   set CLOUDFLARE_ACCOUNT_ID=your_account_id
    exit /b 1
)
echo Env vars OK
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

echo [4.5/5] Ensuring Realtime SFU (App + TURN + Worker secrets)...
call node scripts/setup-sfu.mjs --ensure
if errorlevel 1 exit /b 1
echo.

echo [5/5] Deploying Worker...
call npx wrangler deploy
if errorlevel 1 exit /b 1
echo.

echo ======================================
echo Deploy complete!
echo ======================================

endlocal
