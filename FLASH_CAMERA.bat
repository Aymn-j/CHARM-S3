@echo off
title CHARM-S3 v1.2 Firmware Flasher (DFRobot ESP32-S3 AI Camera)
color 0b
set "PATH=%USERPROFILE%\arduino-cli;D:\Programs;%PATH%"
set "ARDUINO_DIRECTORIES_DATA=D:\Arduino15"

echo =========================================================================
echo   CHARM-S3 v1.1 FIRMWARE FLASHER (DFR1154 GC2145 / OPI PSRAM / 16MB)
echo =========================================================================
echo.

set "SKETCH_DIR=%~dp0firmware\charm_cam_v1_1"
if not exist "%SKETCH_DIR%\charm_cam_v1_1.ino" (
    color 0c
    echo [ERROR] Could not find firmware: "%SKETCH_DIR%\charm_cam_v1_1.ino"
    pause
    exit /b 1
)
cd /d "%SKETCH_DIR%"

set "PORT="
powershell -NoProfile -Command "$p = Get-PnpDevice -Class Ports -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -notmatch 'Bluetooth' }; $pref = $p | Where-Object { $_.FriendlyName -match 'USB|JTAG|Espressif|CDC|CH340|CP210|UART' } | Select-Object -First 1; if (-not $pref) { $pref = $p | Select-Object -First 1 }; if ($pref -and $pref.FriendlyName -match '\((COM\d+)\)') { $matches[1] }" > "%TEMP%\charm_port.txt" 2>nul
set /p PORT=<"%TEMP%\charm_port.txt"

if not defined PORT (
    color 0c
    echo [ERROR] No ESP32-S3 USB COM port detected!
    echo Plug your DFRobot ESP32-S3 AI Camera via USB Type-C data cable and try again.
    pause
    exit /b 1
)

echo Detected Port: %PORT%
echo Close START_CHARM_CAM.bat or Arduino Serial Monitor before flashing.
echo.

set "FQBN=esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=hwcdc,PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,CPUFreq=240"
echo [COMPILE + FLASH] %FQBN%
arduino-cli compile --upload -p %PORT% --fqbn %FQBN% charm_cam_v1_1.ino

if %errorlevel% equ 0 (
    color 0a
    echo.
    echo [SUCCESS] Flashed CHARM-S3 v1.1 to %PORT%!
    echo Press RST once on the board, then launch START_CHARM_CAM.bat.
) else (
    color 0c
    echo.
    echo [FAILED] Exit code %errorlevel%.
    echo Tip: Hold BOOT, tap RST, release BOOT, then run this script again.
)
echo.
pause
