# CHARM-S3 — Pocket AI Camera, Quran Companion & Radio Studio

Full hardware + firmware + web PWA + native SwiftUI iOS ecosystem built for the **DFRobot ESP32-S3 AI Camera (`DFR1154`)** (`OV3660` 3.15 MP sensor, `MAX98357A` I2S speaker, `MSM261DGT003` PDM mic, `8 MB` OPI PSRAM, `16 MB` Flash).

## What’s Inside
- **`firmware/charm_magpuck_v2/`** — Standalone ESP32-S3 v2.0 firmware (`1:1` Apple Liquid Glass Web Studio embedded in `183 KB` PROGMEM, `9 MB` onboard `FFat` / auto MicroSD vault, PDM Mic-Only `+36 dB` AGC WAV Lecture recorder, live Motion Sentry, offline `minimp3` MP3 player, 24/7 HTTPS Internet Radio, BLE 5.0 Phone Shutter & Presence Radar, and USB-CDC laptop compatibility).
- **`ios_app/`** — Dedicated native **Swift 6 / SwiftUI** iOS 17–26 app (`Apple Vision` 60 FPS live face boxes & Sentry, native `AVAssetWriter` H.264 `.mp4` recording straight to Photos, Metal GPU `CoreImage` Darkroom, Mic-Only Lecture WAV recorder, Offline MP3 upload/player, Quranly Companion + 114-Surah Calm Mushaf + 24/7 Live Radio, and Bonjour mDNS discovery).
- **`.github/workflows/build-ios-ipa.yml`** — Free **Apple Silicon (`macos-15`)** GitHub Actions builder that automatically compiles **`CHARM-S3.ipa`** on every push for **Sideloadly**.
- **`frontend/` & `backend/`** — Full Laptop Studio (`React + Vite + Tailwind v4` + `FastAPI + DirectML ONNX` GPU Darkroom & Live Studio).

## Quick Start: Download Native iOS `.ipa` for Sideloadly
1. Open the **Actions** tab in this repository.
2. Click the latest green **Build CHARM-S3 iOS IPA (Sideloadly)** run.
3. Under **Artifacts**, download **`CHARM-S3-iOS-IPA`** and unzip **`CHARM-S3.ipa`**.
4. Drag **`CHARM-S3.ipa`** into **Sideloadly** on Windows/macOS to install onto your iPhone.
5. Connect your iPhone to **`CHARM-MAGPUCK`** (password **`charm1234`**) — or use **`http://192.168.4.1`** in Safari on any phone with zero installation!

## Quick Start: Flash ESP32-S3 Firmware (Windows)
Run `FLASH_MAGPUCK_V2.bat` (or compile `firmware/charm_magpuck_v2/charm_magpuck_v2.ino` with partition scheme `app3M_fat9M_16MB`, `PSRAM=opi`, `FlashSize=16M`).
