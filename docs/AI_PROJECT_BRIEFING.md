# CHARM-S3 — Complete Project Briefing for AI Assistants

> **Read this document first** to get full technical and product context on **CHARM-S3** (`v1.4` / `Firmware magpuck_v2.5`) in one pass.

---

## 1. Executive Summary (What CHARM-S3 Is)

**CHARM-S3** is a full-stack embedded hardware + mobile + desktop consumer smart device built around a single **DFRobot ESP32-S3 AI Camera (`DFR1154`)** microcontroller. Rather than acting as a bare camera board, CHARM-S3 turns one pocket-sized Wi-Fi/BLE module into a multi-mode smart hub controlled by a custom **Apple iOS 26 Liquid Glass native iPhone app**, an **Apple Watch companion app (40 mm–49 mm / Ultra 3)**, an **embedded standalone web studio served directly from the ESP32 flash**, and an optional **GPU-accelerated laptop studio**.

### Core Capabilities
1. **3.15 MP Computational Camera & Night Vision:** Live MJPEG viewfinder, full-resolution `2048×1536` (`OV3660`) stills, `940 nm` invisible IR night illumination, film looks (`Pixel HDR+`, `Kodak Gold '94`, `2002 CCD`, `Tri-X B&W`, `NVG P43`, `FLIR Thermal`), H.264 MP4 video & timelapse recording, and a non-destructive **Darkroom** editor (Apple Metal CoreImage on iPhone; `float32` + ONNX DirectML `DnCNN` / `RealESR` on laptop).
2. **Real-Time Two-Way Wi-Fi Video Intercom & Smart Doorbell:** Pressing the physical button on the ESP32 (`1-press` in Doorbell Mode or `double-tap` anytime) plays a two-tone chime on the ESP32 and sends an instant incoming-call alert to the user's **iPhone & Apple Watch Ultra 3**. Answering opens a live video + two-way real-time voice call (ESP32 PDM mic → iPhone speaker; iPhone mic → ESP32 `MAX98357A` speaker with zero-echo half-duplex ducking & Apple hardware AEC).
3. **Smart Person & Face Sentry Guard:** Runs real-time on-device **Apple Vision** human/face detection on the iPhone (or YuNet/motion on laptop, plus fallback motion detection on ESP32), draws live bounding boxes, auto-snaps evidence photos, chimes, and pushes instant notifications to iPhone & Apple Watch. Includes **BLE 5.0 owner proximity auto-disarm**.
4. **Wireless Speaker, Music Deck & Full-Screen Lyric Stage:** Plays iPhone-hosted music (auto-transcoded to canonical `24 kHz 16-bit mono WAV` for glitch-free streaming), Voice Notes, and offline ESP32 audio directly through the onboard `MAX98357A` Class-D speaker with 14 Canvas audio visualizers, synced `.LRC`/LRCLIB lyrics, and an 8-skin Full-Screen Lyric/Karaoke Stage.
5. **Quranly-Inspired Quran Companion & 24/7 Live Internet Radio:** 1-click Surah `1–114` importer with reciter selection (*Alafasy*, *Al-Dosari*, *Abdul Basit*, *Maher Al-Muaiqly*), ayah-synced Uthmani Arabic + English translation (`Noor · Verse` calligraphy stage), daily verse/streak habit tracker, and 24/7 live internet radio (Makkah Live Quran, Tarateel, SomaFM, Radio Paradise) playable on iPhone or streamed directly by the ESP32 over Wi-Fi.
6. **Zero-Hardware-Waste Storage Design:** Works today with **zero SD card** by offloading media, music libraries, voice notes, and AI processing to the iPhone (`PhonePhotoVault`, `PhoneMusicVault`, `PhoneLectureVault`) while keeping internal ESP32 FFat (`9 MB`) lean — and automatically upgrades to a `32 GB` SPI MicroSD card the moment one is inserted.

---

## 2. Hardware Specification (`DFRobot DFR1154`)

| Subsystem | Component / Spec | Pinout / Notes |
| :--- | :--- | :--- |
| **MCU & Memory** | `ESP32-S3-WROOM-1` Dual-Core 240 MHz, **8 MB OPI PSRAM**, **16 MB Flash** | Partition: `app3M_fat9M_16MB` (`3 MB` app + `9 MB` FFat). `~94 KB` free internal SRAM after boot. |
| **Camera** | `OV3660` 3.15 MP (`2048×1536` QXGA JPEG / UXGA YUV422) | `XCLK=5, Y9=4, Y8=6, Y7=7, Y6=14, Y5=17, Y4=21, Y3=18, Y2=16, VSYNC=1, HREF=2, PCLK=15, SIOD=8, SIOC=9` |
| **Speaker (DAC/Amp)** | `MAX98357A` Class-D I2S1 (`24 kHz` 16-bit mono PCM) | `BCLK=45, LRCLK=46, DATA=42`. Driven by Core 0 `spkPlayerTask` (prio 6) with `256 KB` PSRAM ring buffer. |
| **Microphone** | `MSM261DGT003` Digital PDM I2S0 (`16 kHz` mono) | `CLK=38, DATA=39`. Real-time DC-block + speech AGC + soft limiter. |
| **Lighting & UI** | `940 nm` IR LED PWM + Status LED + Physical Button (`BOOT`) | `IR=GPIO 47`, `LED=GPIO 3`, `Button=GPIO 0` (Camera snap / 1-press or double-tap Intercom ring / SOS / BLE HID). |
| **Radios** | `2.4 GHz` Wi-Fi (`SoftAP` `CHARM-MAGPUCK` at `192.168.4.1` + `STA` router join) & **BLE 5.0** | BLE 5.0 supports GATT/HID/presence RSSI (ESP32-S3 has no Classic Bluetooth A2DP). |
| **Expansion** | Gravity 4-Pin (`GPIO 43/44` I2C/digital) + MicroSD SPI | MicroSD SPI: `GPIO 10/11/12/13` (up to `32 GB FAT32`, auto-mounted by `puckFS()`). |

---

## 3. System Architecture (4 Coordinated Tiers)

```
┌────────────────────────────────────────────────────────────────────────────┐
│  TIER 1: ESP32-S3 Firmware (`firmware/charm_magpuck_v2`, magpuck_v2.5)     │
│   • Port 80 (g_ctrlHttpd): REST JSON API, gzip SPA, 3MP Snap, Intercom TX  │
│   • Port 81 (g_streamHttpd): Live MJPEG Video (`GET /stream`)              │
│   • Port 82 (g_audioHttpd): Live 16kHz WAV Mic (`GET /mic_stream`)         │
│   • Core 0 spkPlayerTask: 256KB PSRAM ring (32ms intercom / 128ms music)   │
│   • Core 1 puckRadio: 16KB stack HTTPS/HTTP MP3 + canonical 24kHz WAV      │
│   • USB-CDC 921600 binary `CHRM` framing when plugged into Laptop `:4010`  │
└───────────────▲───────────────────────────────────────▲────────────────────┘
                │ Wi-Fi (192.168.4.1 / LAN STA)         │ USB-CDC 921600
┌───────────────┴───────────────────────┐   ┌───────────┴────────────────────┐
│ TIER 2: Native iOS 26 & watchOS App   │   │ TIER 4: Optional Laptop Studio │
│ (`ios_app/CHARMS3` + `CHARMS3Watch`)  │   │ (`backend/app`, FastAPI :4010) │
│ • Native iOS 26 Liquid Glass TabBar   │   │ • SQLite WAL + WS telemetry    │
│ • In-process HTTP Router (localhost)  │   │ • DirectML ONNX DnCNN/RealESR  │
│ • Metal CoreImage Darkroom + AVWriter │   │ • YuNet Face Sentry + PyAV MP4 │
│ • Apple Vision Live Face/Human Sentry │   └────────────────────────────────┘
│ • AVAudioEngine 2-Way Intercom (AEC)  │
│ • Phone Photo/Music/Lecture Vaults    │
│ • WCSession -> Apple Watch Ultra 3    │
└───────────────▲───────────────────────┘
                │ Embedded WebApp/ (1:1 identical UI across all platforms)
┌───────────────┴────────────────────────────────────────────────────────────┐
│ TIER 3: Unified React 19 + TypeScript + Vite 7 + Tailwind v4 Frontend      │
│ (`frontend/src`) -> built to `dist/`, synced to `ios_app/.../WebApp/`,     │
│ and gzip-packed via `pack_spa.py` into `puck_spa_assets.h` (~199 KB gz).   │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 4. Key Directory & File Map (`v1.4/`)

- **`firmware/charm_magpuck_v2/`**
  - `charm_magpuck_v2.ino` — Main dual-transport firmware, camera pipeline, Core 0 speaker engine, Port 80/81 servers, physical `GPIO 0` button handler.
  - `puck_state.h` — Shared state struct + NVS (`Preferences`) persistence (Wi-Fi STA, BLE mode, volume, Intercom button mode).
  - `puck_intercom.h` — Port 82 real-time `16 kHz` PDM mic streamer, two-tone doorbell chime, half-duplex echo suppressor.
  - `puck_radio.h` — `minimp3` + direct `24 kHz` WAV streaming decoder with ID3v2 cover-art skipper (`16 KB` stack).
  - `puck_ble.h` — BLE 5.0 owner proximity scanner (Sentry auto-disarm) & HID remote.
  - `pack_spa.py` → generates `puck_spa_assets.h` (gzipped React SPA in PROGMEM).
- **`ios_app/`**
  - `project.yml` — XcodeGen spec (`iOS 17+` / `watchOS 10+`, compiled on GitHub Actions `macos-26` / `Xcode 26.6`). **Note:** Keep `CHARM-S3-Watch` as `type: application` (modern single-target `WKApplication = true`), never `application.watchapp2`.
  - `CHARMS3/Views/StudioWebView.swift` — Native iOS 26 Liquid Glass `UITabBarController` shell wrapping the embedded studio.
  - `CHARMS3/Services/LocalStudioServer.swift` & `CharmStudioRouter.swift` — Local HTTP bridge mapping all `/api/*` studio routes to Apple native frameworks & live ESP32 endpoints.
  - `CHARMS3/Services/IntercomAudioEngine.swift` — `AVAudioEngine` (`.playAndRecord`, `.voiceChat` AEC) real-time two-way audio engine.
  - `CHARMS3/Services/PhoneMusicVault.swift`, `PhonePhotoVault.swift`, `PhoneLectureVault.swift` — Local iPhone media vaults (transcodes music to canonical `24 kHz 16-bit mono WAV` for ESP32 speaker streaming).
  - `CHARMS3/Services/MetalDarkroomEngine.swift`, `VisionFaceDetector.swift`, `VideoRecorder.swift`, `SentryNotificationManager.swift`, `WatchBridgeManager.swift`.
  - `CHARMS3Watch/` — Universal watchOS app (responsive `40–49 mm`, Ultra 3 Double-Tap shutter, Night Red mode, 3000-nit Studio Fill Light, Digital Crown film dial & volume, Quran streak pill).
- **`frontend/src/`**
  - `App.tsx`, `lib/api.ts`, `lib/types.ts`, `lib/standaloneAdapter.ts`, `lib/haptics.ts`
  - `components/ViewfinderTab.tsx`, `DarkroomTab.tsx`, `AudioTab.tsx`, `QuranRadioTab.tsx`, `IntercomSheet.tsx`, `NovaMusicPanel.tsx`, `NovaFmpCard.tsx`, `NovaKaraokeStage.tsx`, `SentryGuardSheet.tsx`, `AppleCameraModePill.tsx`, `IosGlassSheet.tsx`.
- **`.github/workflows/build-ios-ipa.yml`** — Automated Apple Silicon `macos-26` CI producing unsigned `CHARM-S3_Attempt_<N>.ipa` for Sideloadly.
- **`backend/app/`** — FastAPI desktop studio (`main.py`, `camera_isp.py`, `serial_cam.py`, `db.py`, `config.py`).

---

## 5. Critical Engineering Invariants & Solved Pitfalls

1. **ESP32 Internal SRAM Headroom:** `Serial.setRxBufferSize(16384)` (not `65536`) preserves `~94 KB` free internal SRAM so Wi-Fi + 3 HTTP servers + TLS (`WiFiClientSecure`) + `minimp3` (`16 KB` stack) never stack-overflow or corrupt heap.
2. **Why ESP32 Audio Never Stutters or Clicks:** Instead of letting the ESP32 decode heavy high-bitrate MP3s with embedded album art over Wi-Fi, `PhoneMusicVault` transcodes iPhone tracks once into canonical `24 kHz 16-bit mono WAV` (`48 KB/s`), streamed straight into the `256 KB` PSRAM ring on Core 0. (And `puck_radio.h` still strips ID3v2 headers for live internet MP3 radio!)
3. **3-Port Concurrency:** Separating Control (`:80`), Video (`:81`), and Intercom Mic (`:82`) onto dedicated `esp_http_server` instances (`ctrl_port` `32768/32769/32770`) lets live MJPEG video, live mic streaming, and REST commands/voice uplink all run simultaneously without socket starvation.
4. **Sideloadly Free Apple ID Note:** Free Apple IDs strip embedded `Watch/` binaries during sideloading; however, iPhone local notifications (Sentry + Intercom Call) and `MPNowPlayingInfoCenter` media controls automatically mirror to the paired Apple Watch Ultra 3. Full Watch binary installs via Xcode or paid Developer signing.
5. **User Preference (Important for Future AI Sessions):** When replying to the user, explain things in **plain, product-focused English** — do not recite low-level code diffs or internal file edits unless he specifically asks for technical architecture.

---

## 6. Roadmap / Future Hardware Expansion

- **MicroSD (`32 GB FAT32`) Drop-In Upgrade:** Already supported in firmware (`puckFS()`); will enable massive offline photo/video/music storage directly on the puck.
- **Portable Battery + Modular 3D-Printed MagSafe Shell:** LiPo cell + charging/power switch + rear magnetic ring so the puck snaps onto walls, desks, or doors.
- **Custom Next-Gen PCB Exploration:** Potential future custom board with upgraded camera module, flash LED, better speaker acoustics, and compact integrated LiPo power management.
