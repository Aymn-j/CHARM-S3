@echo off
title CHARM MagPuck v2.0 Standalone Firmware Flasher (DFR1154 ESP32-S3)
color 0b
set "PATH=%USERPROFILE%\arduino-cli;D:\Programs;%PATH%"
set "ARDUINO_DIRECTORIES_DATA=D:\Arduino15"

echo =========================================================================
echo   CHARM MAGPUCK v2.0 STANDALONE FLASHER (Wi-Fi STA/AP + Radio + BLE 5.0)
echo =========================================================================
echo.

set "SKETCH_DIR=%~dp0firmware\charm_magpuck_v2"
if not exist "%SKETCH_DIR%\charm_magpuck_v2.ino" (
    color 0c
    echo [ERROR] Could not find firmware: "%SKETCH_DIR%\charm_magpuck_v2.ino"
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
echo Tip: Click "Release USB" in CHARM Studio (or close START_CHARM_CAM.bat) before flashing.
echo.

set "FQBN=esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=hwcdc,PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,CPUFreq=240"
echo [COMPILE + FLASH] %FQBN%
arduino-cli compile --upload -p %PORT% --fqbn %FQBN% charm_magpuck_v2.ino

if %errorlevel% equ 0 (
    color 0a
    echo.
    echo [SUCCESS] Flashed CHARM MagPuck v2.0 to %PORT%!
    echo   1) Phone Standalone Mode: Connect phone to Wi-Fi "CHARM-MAGPUCK" (pass: charm1234)
    echo      and open http://192.168.4.1  (or http://charm.local once joined to Home Wi-Fi/Hotspot)
    echo   2) Laptop Studio Mode: Still 100%% compatible over USB-C!
) else (
    color 0c
    echo.
    echo [FAILED] Exit code %errorlevel%.
    echo Tip: Hold BOOT (GPIO 0), tap RST, release BOOT, then run this script again.
)
echo.
pause
