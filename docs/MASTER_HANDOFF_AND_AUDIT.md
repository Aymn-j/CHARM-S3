# CHARM-S3 v1.4 — Master Architecture, Audit Ledger & Fresh-Chat Handoff

> **Purpose:** Single source of truth for **CHARM-S3 v1.4** (`Firmware v2.5` + `Native iOS 26 / watchOS 26 App` + `Laptop & Standalone Web Studio`). Read this file first in any new conversation so you do **NOT** need to re-scan `v1.1`, `v1.2 UI revamp`, `v1.3`, or old logs. All facts, routes, pinouts, and verification numbers below reflect the live verified codebase (**2026-12-18**).

---

## 1. User Profile, Product Direction & Working Rules

- **User Goal:** Daily-usable, Apple-grade consumer hardware + full-stack + native iOS 26 & Apple Watch Ultra 3 product built around the DFRobot ESP32-S3 AI Camera (`DFR1154`).
- **CRITICAL COMMUNICATION RULE (#6):** Never list software changes, file edits, or code internals to the user. Keep replies concise, exciting, and 100% plain English focused strictly on **what is ready and what to test**, plus `cmd`-formatted Git push snippets and `bat`-formatted browser links (`https://github.com/Aymn-j/CHARM-S3/actions`).
- **Active Workspace Root:** `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4`
  *(Do NOT edit `v1.1`, `v1.2 UI revamp`, or `v1.3` — only `v1.1\.venv\Scripts\python.exe` is reused as the Python virtual environment.)*
- **OS / Shell Rules:** Windows 11 + **Windows PowerShell 5.1** (never use `&&`/`||` chaining; use `;` and `$LASTEXITCODE`).
- **Arduino CLI Data Dir:** Always set `$env:ARDUINO_DIRECTORIES_DATA = "D:\Arduino15"` before running `arduino-cli`.
- **Host GPU Constraint:** NVIDIA RTX 3050 Laptop GPU (`1.0–1.5 GB` typical free VRAM, DirectML `DmlExecutionProvider`). Never load `DnCNN` and `RealESR` ONNX sessions simultaneously.
- **Safety / RF Boundary:** Never design RF/BLE/Wi-Fi jammers or spoofing/deauth tools.

---

## 2. Verified Hardware Baseline (`DFRobot DFR1154`)

- **Board:** DFRobot ESP32-S3 AI Camera Module (`DFR1154`) — `ESP32-S3-WROOM-1`, OPI `8 MB` PSRAM, `16 MB` Flash (`app3M_fat9M_16MB` partition scheme), `2.4 GHz` Wi-Fi + **BLE 5.0**.
- **Camera:** `OV3660` (`3.15 MP` up to `2048×1536` QXGA JPEG / UXGA YUV422) — Pins: `XCLK=5, Y9=4, Y8=6, Y7=7, Y6=14, Y5=17, Y4=21, Y3=18, Y2=16, VSYNC=1, HREF=2, PCLK=15, SIOD=8, SIOC=9`.
- **Audio Output (Speaker):** `MAX98357A` Class-D I2S1 DAC (`24 kHz` mono PCM16) — Pins: `BCLK=45, LRCLK=46, DATA=42`.
- **Audio Input (Mic):** `MSM261DGT003` Digital PDM I2S0 Mic (`16 kHz`) — Pins: `CLK=38, DATA=39`.
- **Aux / Expansion:**
  - `940 nm` IR LED PWM: `GPIO 47`
  - Status LED: `GPIO 3`
  - Physical Multi-Function Button (`BOOT`): `GPIO 0` — Camera Snap (`1-press`) + **Two-Way Intercom Ring (`Double-Tap` anytime, or `1-press` when Doorbell Mode is ON)** + SOS / BLE HID mode.
  - Gravity 4-Pin Expansion Port (`3.3V, GND, GPIO 43, GPIO 44`).
  - MicroSD SPI (`GPIO 10/11/12/13`, up to `32 GB FAT32`) — auto-detected by `puckFS()` when inserted; falls back cleanly to internal FFat (`9 MB`) or iPhone Vault when absent.

---

## 3. Verified Codebase Architecture (`v1.4/` — `magpuck_v2.5`)

### A. Standalone + Dual-Transport Firmware (`firmware/charm_magpuck_v2/`)
- **Files:** `charm_magpuck_v2.ino`, `puck_state.h`, `puck_radio.h`, `puck_intercom.h`, `puck_ble.h`, `puck_web_ui.h` (auto-packed via `tools/pack_spa.py`).
- **3 Dedicated Concurrent `esp_http_server` Ports (Zero Cross-Blocking):**
  - **Port `80` (`g_ctrlHttpd`):** REST JSON API, embedded full React SPA (`gzip` PROGMEM), 3.15 MP QXGA hero capture, standalone radio/WAV streamer, Wi-Fi/BLE provisioning, and Intercom uplink (`POST /api/intercom/tx`).
  - **Port `81` (`g_streamHttpd`):** Dedicated live MJPEG video stream (`GET /stream`) — stays alive simultaneously during Intercom calls!
  - **Port `82` (`g_audioHttpd`):** Dedicated real-time 16 kHz mono WAV PDM mic stream (`GET /mic_stream`) with DC-block, speech AGC, soft limiter, and automatic half-duplex echo ducking (`intercomTxUntilMs`).
- **Internal SRAM & Audio Reliability:** `Serial.setRxBufferSize(16384)` (~94 KB free internal SRAM), `16 KB` `puckRadio` task stack, ID3v2 cover-art skipper, Core 0 `spkPlayerTask` (prio `6`, `256 KB` PSRAM ring, dynamic `32 ms` low-latency prime during Intercom calls, `6144 B` smooth prime during music/radio).
- **USB-CDC Laptop Compatibility:** Retains full `921600` baud binary `CHRM` framing (`PKT_LIVE_JPEG`, `PKT_HERO_JPEG`, `PKT_BURST_JPEG`, `PKT_AUDIO_PCM`, `PKT_RAW_YUV422`, `PKT_STATUS_JSON`, `PKT_EVENT_JSON`, `PKT_AUDIO_CRED`) whenever connected to laptop `:4010`.

### B. Native iOS 26 + Apple Watch Ultra 3 Companion App (`ios_app/`)
- **CI / Build Pipeline:** `.github/workflows/build-ios-ipa.yml` on GitHub Actions **`macos-26` (`Xcode 26.6`, `iphoneos26.5`, `watchos26`)** using `XcodeGen` (`ios_app/project.yml`). Produces unsigned `CHARM-S3_Attempt_<N>.ipa` for Sideloadly.
  - *Important XcodeGen Rule:* Modern single-target watchOS SwiftUI apps (`WKApplication = true`) MUST use **`type: application`** (`platform: watchOS`) in `project.yml` — never `application.watchapp2` (which causes duplicate WatchKitStub build outputs).
- **iPhone App (`ios_app/CHARMS3/` — `16` Swift files):**
  - **Native iOS 26 Liquid Glass `UITabBarController`** (`StudioWebView.swift`) hosting the embedded React Liquid Glass Studio over an in-process localhost router (`LocalStudioServer.swift` + `CharmStudioRouter.swift`).
  - **Apple Hardware Engines:** `MetalDarkroomEngine.swift` (CoreImage), `VisionFaceDetector.swift` (Apple Vision live person/face Sentry), `NativeVideoRecorder.swift` (`AVAssetWriter` H.264 MP4), `PhonePhotoVault.swift`, `PhoneLectureVault.swift`, `PhoneMusicVault.swift` (auto-transcodes iPhone songs to canonical 24 kHz 16-bit mono WAV for glitch-free ESP32 playback + `MPNowPlayingInfoCenter`), `IntercomAudioEngine.swift` (`AVAudioEngine` `.voiceChat` hardware AEC two-way real-time voice), `SentryNotificationManager.swift` (buzzes iPhone + Apple Watch Ultra 3 on Sentry triggers AND physical ESP32 Intercom calls), `WatchBridgeManager.swift` (`WCSession`).
- **Apple Watch Companion (`ios_app/CHARMS3Watch/` — `7` Swift files):**
  - Responsive across **40 mm – 49 mm** (including **Apple Watch Ultra 3**), Double-Tap `handGestureShortcut(.primaryAction)`, Night Red tactical mode, full-screen 3000-nit Studio Fill Light overlay, Digital Crown Film Looks & Volume, animated EQ, and Quran streak pill. *(Note: free-Apple-ID Sideloadly strips embedded Watch binaries, while Watch notifications & Now Playing media controls still mirror automatically via iOS; paid Developer / Xcode direct install deploys the full Watch binary.)*

### C. Frontend Studio (`frontend/src/` — React 19 + TypeScript + Vite 7 + Tailwind v4)
- **Unified Responsive Studio** deployed simultaneously to Laptop (`:4010`), Standalone ESP32 (`192.168.4.1`), and Native iOS 26 App (`Resources/WebApp/`).
- **4 Core Tabs + Full-Screen Modals:**
  1. **Camera (`ViewfinderTab.tsx`):** Full-height mobile Apple Camera UX with sliding Liquid Glass switches (`RAW | HDR+ | NVG`, `VIDEO | PHOTO`), quick-control strip (`EV / Timer / IR / Note`), floating HUD (`IR / Guard / Intercom / Tools`), tap-to-focus reticle, and Desktop Pro Studio deck.
  2. **Darkroom (`DarkroomTab.tsx`):** Lazy contact sheet, live non-destructive `float32` / Metal sliders, wipe compare, presets, Live Photo / MP4 exports.
  3. **Audio (`AudioTab.tsx` + `NovaMusicPanel.tsx` + `NovaFmpCard.tsx` + `NovaKaraokeStage.tsx`):** Sliding `Music | Voice Notes` & `iPhone | ESP32` output pills, 1-tap `Live Two-Way Intercom` launcher, single-row `FLAT + XO Glow + CC + HI-FI + RND` bar, 14 Canvas Audio Scopes, and redesigned portaled Full-Screen Lyric / Quran Stage (8 skins).
  4. **Quran & Live Radio (`QuranRadioTab.tsx`):** Quranly-inspired habit & streak tracker, 1-click Surah 1–114 importer with synced Uthmani Arabic + English translation, and 24/7 Live Internet Radio tuner.
  5. **Live Two-Way Intercom (`IntercomSheet.tsx` + Incoming Call Dynamic Island Banner):** Live camera mini-view + Apple Walkie-Talkie Hold-to-Talk glass core (with Hands-Free Lock), Ring ESP32 chime trigger, ESP32 physical button mode switch (`2× Tap Call` vs `1-Press Call`), and full Safari web-audio fallback.

### D. Laptop Studio Backend (`backend/app/`)
- `5` Python modules (`config.py`, `db.py`, `serial_cam.py`, `camera_isp.py`, `main.py`), SQLite WAL, `WS /ws/telemetry`, ONNX DirectML GPU acceleration (`dncnn_color_fp16` / `realesr-general-x4v3`), PyAV H.264+AAC muxer, LRCLIB & Quran.com v4 integration.

---

## 4. Exact Build, Pack, Sync & Flash Commands (PowerShell 5.1)

```powershell
# 1) Build Frontend -> Sync to iOS App -> Pack into ESP32 PROGMEM
Set-Location "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\frontend"
npx tsc --noEmit
npm run build
Copy-Item -Recurse -Force dist\* "..\ios_app\CHARMS3\Resources\WebApp\"
& "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.1\.venv\Scripts\python.exe" "..\firmware\charm_magpuck_v2\pack_spa.py"

# 2) Compile & Flash ESP32-S3 Firmware v2.5 (release :4010 USB first!)
Invoke-RestMethod -Uri "http://127.0.0.1:4010/api/hardware/release" -Method Post -ContentType "application/json" -Body '{"on":true}'
$env:ARDUINO_DIRECTORIES_DATA = "D:\Arduino15"
arduino-cli compile --fqbn esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,USBMode=hwcdc,CDCOnBoot=cdc "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\firmware\charm_magpuck_v2"
arduino-cli upload -p COM10 --fqbn esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,USBMode=hwcdc,CDCOnBoot=cdc "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\firmware\charm_magpuck_v2"
Invoke-RestMethod -Uri "http://127.0.0.1:4010/api/hardware/release" -Method Post -ContentType "application/json" -Body '{"on":false}'
```


---

## 5. Modular "Wall / Desk / Cycle" 3-in-1 Puck Use-Case Spec

- **Wall / Door Plate (Magnetic):** Room Sentry + `940 nm` IR + BLE Auto-Disarm when owner's iPhone enters range.
- **Desk / Bedside Stand (Magnetic):** Open-ear Lyric / Quran speaker, lecture PDM recorder, bedside clock.
- **Cycle Handlebar / Saddle Mount (Quarter-Turn Twist Lock + `3 mm` TPU Vibration Damper — never magnet-only on bumps):**
  - **Parked-Bike Anti-Theft Sentry:** BLE auto-arms when owner walks away; camera motion (or optional `MPU6050` tilt/vibration IMU on Gravity I2C `GPIO 43/44`) snaps IR face proof + blasts speaker siren/warning.
  - **Loop Dashcam & Auto-SOS:** Rolling clip/time-lapse capture to MicroSD with tap-to-lock or `MPU6050` crash-tilt auto-lock + hotspot SOS alert.
  - **Safe Open-Ear Audio & E-Bell:** Handlebar Quran/music playback without blocking traffic sound + optional thumb-button e-bell chime (`GPIO 43/44`).
  - **Enclosure Hardening:** Splashproof shell with clear lens window, breathable speaker mesh, and a `5 mm` open-cell foam wind filter over the `MSM261` PDM mic pinhole.
