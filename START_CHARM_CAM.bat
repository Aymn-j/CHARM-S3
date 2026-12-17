@echo off
title CHARM-S3 v1.4 - Liquid Glass Studio and Dual-Mode ISP
color 0b
cd /d "%~dp0"

echo ==========================================================
echo   CHARM-S3 v1.4  -  Liquid Glass Camera and Audio Studio
echo ==========================================================
echo.

set "HOST_BIND=127.0.0.1"
set "LAN_MODE="
if /i "%~1"=="--lan" (
    set "HOST_BIND=0.0.0.0"
    set "LAN_MODE=1"
)

set "PY_EXE="
if exist ".venv\Scripts\python.exe" (
    set "PY_EXE=%~dp0.venv\Scripts\python.exe"
) else if exist "..\v1.3\.venv\Scripts\python.exe" (
    echo [setup] Reusing pre-installed CHARM-S3 v1.3 Python environment...
    set "PY_EXE=%~dp0..\v1.3\.venv\Scripts\python.exe"
) else if exist "..\v1.1\.venv\Scripts\python.exe" (
    echo [setup] Reusing pre-installed CHARM-S3 Python environment...
    set "PY_EXE=%~dp0..\v1.1\.venv\Scripts\python.exe"
) else if exist "..\v1.2 UI revamp\.venv\Scripts\python.exe" (
    echo [setup] Reusing pre-installed CHARM-S3 v1.2 Python environment...
    set "PY_EXE=%~dp0..\v1.2 UI revamp\.venv\Scripts\python.exe"
) else if exist "..\..\..\ayush tiwari's code\CardioLink_for_hardware_edited_v3\CardioLinkAI\.venv\Scripts\python.exe" (
    echo [setup] Reusing pre-installed CardioLinkAI Python environment...
    set "PY_EXE=%~dp0..\..\..\ayush tiwari's code\CardioLink_for_hardware_edited_v3\CardioLinkAI\.venv\Scripts\python.exe"
) else (
    echo [setup] Creating Python environment...
    py -3.12 -m venv .venv 2>nul || python -m venv .venv
    ".venv\Scripts\python.exe" -m pip install --upgrade pip
    ".venv\Scripts\python.exe" -m pip install -r backend\requirements.txt
    set "PY_EXE=%~dp0.venv\Scripts\python.exe"
)

if not exist "frontend\dist\index.html" (
    echo [setup] Building Liquid Glass Studio UI bundle...
    pushd frontend
    call npm install --no-audit --no-fund
    call npm run build
    popd
)

echo.
powershell -NoProfile -Command "$c = Get-NetTCPConnection -LocalPort 4010 -State Listen -ErrorAction SilentlyContinue; if ($c) { Write-Host '[cleanup] Stopping previous CHARM-S3 instance on port 4010...'; $c | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }; Start-Sleep -Milliseconds 700 }"
if defined LAN_MODE (
    set "CHARM_LAN_MODE=1"
    echo  LAN / Tailscale Mode ENABLED - X-Charm-Token protected
    for /f "tokens=2 delims=:" %%a in ('ipconfig ^| findstr /C:"IPv4"') do for /f "tokens=1" %%b in ("%%a") do echo  Phone / LAN / Tailscale: http://%%b:4010
) else (
    echo  Localhost-only mode: http://localhost:4010 -- run START_CHARM_LAN.bat for Wi-Fi/Tailscale
)
echo  Plug DFRobot ESP32-S3 via Type-C USB data cable (close Arduino Serial Monitor first).
echo.
if not defined CHARM_NO_BROWSER start "" cmd /c "timeout /t 2 /nobreak >nul & start http://localhost:4010"
cd backend
"%PY_EXE%" -m uvicorn app.main:app --host %HOST_BIND% --port 4010
pause
