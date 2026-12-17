# CHARM-S3 v1.4 — Master Architecture, Audit Ledger & Fresh-Chat Handoff

> **Purpose:** Single source of truth for **CHARM-S3 v1.4**. Read this file first in any new conversation so you do **NOT** need to re-scan `v1.1`, `v1.2 UI revamp`, `v1.3`, or old logs. All facts, routes, pinouts, and verification numbers below were directly verified against the live codebase on **2026-12-16**.

---

## 1. User Profile, Product Direction & Working Rules

- **User Goal:** Product-oriented, implementation-first embedded + full-stack + telecom/networking project (NOT academic fluff). Wants practical, daily-usable consumer hardware + polished Apple Liquid Glass UX that also doubles as a strong core ECE/product-engineering portfolio piece.
- **Communication Style:** Concise, direct, technically accurate, plain English when explaining hardware/RF trade-offs, zero filler.
- **Active Workspace Root:** `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4`
  *(Do NOT edit `v1.1`, `v1.2 UI revamp`, or `v1.3` — only `v1.1\.venv\Scripts\python.exe` is reused as the Python virtual environment.)*
- **OS / Shell Rules:** Windows 11 + **Windows PowerShell 5.1** (never use `&&`/`||` chaining; use `;` and `$LASTEXITCODE`).
- **Host GPU Constraint:** NVIDIA RTX 3050 Laptop GPU (`1.0–1.5 GB` typical free VRAM, DirectML `DmlExecutionProvider`). Never load `DnCNN` and `RealESR` ONNX sessions simultaneously, and throttle background Canvas loops (`~28–34 ms`) so the laptop stays cool.
- **Safety / RF Boundary:** Never design RF/BLE/Wi-Fi jammers or spoofing/deauth tools. For home network/RF engineering features, stick strictly to **legitimate passive observability, diagnostics, BLE GATT/HID, and bonded presence automation**.

---

## 2. Verified Hardware Baseline (`DFRobot DFR1154`)

- **Board:** DFRobot ESP32-S3 AI Camera Module (`DFR1154`) — `ESP32-S3-WROOM-1`, OPI `8 MB` PSRAM, `2.4 GHz` Wi-Fi + **BLE 5.0** (data/GATT/HID only; no Classic Bluetooth A2DP).
- **Camera:** `OV3660` (`3.15 MP` up to `2048×1536` QXGA JPEG / UXGA YUV422) — Pins: `XCLK=5, Y9=4, Y8=6, Y7=7, Y6=14, Y5=17, Y4=21, Y3=18, Y2=16, VSYNC=1, HREF=2, PCLK=15, SIOD=8, SIOC=9`.
- **Audio Output (Speaker):** `MAX98357A` Class-D I2S1 DAC (`24 kHz` mono PCM16) — Pins: `BCLK=45, LRCLK=46, DATA=42`.
- **Audio Input (Mic):** `MSM261DGT003` Digital PDM I2S0 Mic (`16 kHz`) — Pins: `CLK=38, DATA=39`.
- **Aux / Expansion:**
  - `940 nm` IR LED PWM: `GPIO 47`
  - Status LED: `GPIO 3`
  - Onboard Shutter Button (`BOOT`): `GPIO 0`
  - Gravity 4-Pin Expansion Port (`3.3V, GND, GPIO 43, GPIO 44` — digital/I2C only, no ADC; usable for `PCF8574` tactile pad, `EC11` rotary dial, `0.91"` SSD1306 OLED, or `RDA5807M` I2C FM tuner).
  - MicroSD SPI (`GPIO 10/11/12/13`, up to `32 GB FAT32`) — planned for standalone pocket/wall-puck mode.

---

## 3. Verified Codebase Map (`v1.4/`)

### A. Firmware (`firmware/charm_cam_v1_1/charm_cam_v1_1.ino` — `1,543` lines)
- **Active Transport:** USB-CDC `921600` baud (`64 KB` RX buffer) using binary `CHRM` framing:
  - `PKT_LIVE_JPEG (0x01)`, `PKT_HERO_JPEG (0x02)`, `PKT_BURST_JPEG (0x03)`, `PKT_AUDIO_PCM (0x04)`, `PKT_RAW_YUV422 (0x05)`, `PKT_STATUS_JSON (0x10)`, `PKT_EVENT_JSON (0x11)`, `PKT_AUDIO_CRED (0x12)`.
- **Zero-Stutter Speaker Engine:** Core 0 `spkPlayerTask` (prio `6`), `256 KB` PSRAM ring, credit-based flow control (`PKT_AUDIO_CRED` every `35 ms`), accepts `SPKB` / `SPK64` / `SPKSTOP`.
- **Not Yet in Firmware (Planned for Standalone Firmware v2.0):** `SPKVOL` hardware gain ramp, `WIFICFG` STA NVS persistence, dual-port `esp_http_server` (`80` control + `81` MJPEG), unified `CameraState` struct, `4:1` IMA ADPCM decode, `ESP32-audioI2S` standalone Internet/Quran radio, BLE Auto-Disarm Sentry + HID Shutter, and MicroSD pocket sync.

### B. Backend (`backend/app/` — `5` modules, `57` routes, SQLite WAL)
| File | Lines | Responsibility |
| :--- | :---: | :--- |
| [config.py](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.4/backend/app/config.py) | `53` | Paths (`data/captures`, `data/lectures`, `data/music`, `frontend/dist`), `PORT=4010`, `LAN_MODE`, `ALLOWED_ORIGINS`, `MAX_MUSIC_UPLOAD_BYTES=100 MB`, persistent `AUTH_TOKEN` (`data/charm_token.txt`). |
| [db.py](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.4/backend/app/db.py) | `509` | SQLite (`charm_gallery.db`) with `PRAGMA journal_mode=WAL`, 5 tables: `photos`, `lectures`, `music_tracks`, `music_playlists`, `music_prefs`. |
| [serial_cam.py](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.4/backend/app/serial_cam.py) | `411` | `CameraHub` USB-CDC reader (`COM10`), binary `CHRM` parser, `s.read(1)` zero-stutter serial loop, credit-gated `send_speaker_pcm()`, hero/burst/bracket/raw-YUV capture triggers. *(Note: `WIFI_CAM_URL` transport abstraction not yet wired in `serial_cam.py`.)* |
| [camera_isp.py](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.4/backend/app/camera_isp.py) | `2,848` | 1-slot lazy ONNX DirectML session manager (`_ACTIVE_ONNX`: `dncnn_color_fp16.onnx` vs manual `realesr-general-x4v3.onnx`), Stage A denoised master + Stage B unified `float32` Darkroom preview (`4`-entry LRU), `render_jpeg` with configurable `preview_max_w` & `preview_quality`, YuNet face detection, tactical modes (`NVG P43`, `Wildlife IR`, `FLIR Thermal`), audio EQ presets (`19` modes including `karaoke_cut`, `weeknd`, `voice_hd`, `night_soft`). |
| [main.py](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.4/backend/app/main.py) | `3,430` | `57` routes: FastAPI lifespan shutdown, `lan_token_guard` (`X-Charm-Token` / cookie auth), `WS /ws/telemetry` (`15 Hz` live audio/status push + offloaded `asyncio.to_thread` histogram), adaptive `GET /api/stream?raw=&w=&q=&fps=`, Stage A/B Darkroom preview & apply, FLAC music import + LRCLIB synced lyrics + `.lrc` upload + offset `PATCH`, lecture recorder, Person Sentry, Video/Timelapse PyAV `libx264`+`aac` muxer. |

### C. Frontend (`frontend/src/` — React 19 + TypeScript + Vite 7 + Tailwind v4)
- **PWA / Mobile Ready:** `index.html` + `manifest.webmanifest` + PNG icons (`apple-touch-icon.png` `180×180`, `icon-192.png`, `icon-512.png`), Google Fonts `Amiri` (Arabic/Quran calligraphy) & `Playfair Display` (editorial serif).
- **`App.tsx`:** Real-time WebSocket `/ws/telemetry` subscriber (zero HTTP polling while connected, automatic REST fallback if WS disconnects), `5` Liquid Glass themes (`liquid-glass`, `ember`, `midnight`, `aurora`, `forest`), `14` Canvas Audio Scopes (default `silk_ribbon`).
- **`ViewfinderTab.tsx`:** Live adaptive MJPEG stream (`480px @ 14fps` on `<768px` mobile, `640px @ 30fps` on desktop, auto-paused when `document.hidden`), Optics / Video / Tactical panels, Person Sentry, Film Dial, real-time storage telemetry.
- **`DarkroomTab.tsx`:** Lazy `320px` contact-sheet thumbnails (`loading="lazy"`), `720px` live `float32` slider previews with `AbortController` + revision guard, pixel-aligned Wipe Split (`?kind=raw_aligned`), Live Photo MP4/GIF/WebP exports, manual `Ultra 2×` super-res.
- **`AudioTab.tsx` + `NovaMusicPanel.tsx` + `NovaFmpCard.tsx` + `NovaKaraokeStage.tsx`:**
  - **14 Audio Signal Scopes:** `silk_ribbon` (`Liquid Silk`), `xo_crimson` (`XO Ember`), `chrome_rings` (`Chrome Rings`), `velvet_bars` (`Velvet Bars`), `harmonic`, `carrier`, `phase`, `spectrum`, `bars_mirror`, `spectrogram`, `lissajous`, `radial_orb`, `matrix_3d`, `dna_helix`.
  - **4 Unobstructed `NOW PLAYING` Card Modes** (slim `.fmp-mode-rail` strictly **below** the artwork frame — never on top of the image!): `Cover`, `Vinyl`, `Lyrics` (staggered glide + RTL Arabic + breathing `• • •` interlude), `Aura` (`30 fps` orbital rings + silk wave).
  - **8 Full-Screen Stage Modes** (duplicate chorus lines collapsed, clickable prev/next seek, auto Arabic/RTL `Amiri` calligraphy, breathing 3-orb interlude, Host-Mic pitch & take recorder, `.LRC` upload & sync offset):
    1. `XO Velvet` (`apple_glow` — default): Split glowing cover + depth-of-field blurred-context spring word river.
    2. `Viral Flash` (`viral_flash`): High-contrast Noir Black ↔ Cream Paper polarity flip with stacked uppercase `Playfair Display` serif, scanlines, and RGB chromatic edge fringe.
    3. `Lyric Web` (`lyric_web`): Disassembled word constellation on live Canvas with glowing spider-web threads and a racing photon pulse.
    4. `Noor · Verse` (`quran_noor`): Sacred Quran & poetry sanctuary — midnight-emerald/gold lantern glow, rotating 8-point rosette watermark, floating gold stardust, serene whole-verse bloom.
    5. `Liquid Ink` (`liquid_ink`): 3D tilt-up word choreography over drifting bokeh orbs.
    6. `Amber Vinyl` (`retro_vinyl`): Clean candlelight turntable (no VU meters) + floating gold dust + gliding book-serif lyrics.
    7. `Neon Pulse` (`neon_karaoke`): Word-by-word elastic bounce karaoke wave.
    8. `After Hours` (`ambient_night`): Late-night cinema subtitles with slow letter-spacing breathe-in.

---

## 4. Audit Results & Verified Fixes Applied (2026-12-16)

| Check / Finding | Resolution | Status |
| :--- | :--- | :---: |
| Blocking `api_histogram()` call inside `async def ws_telemetry()` | Offloaded to `await asyncio.to_thread(api_histogram, None)` in `main.py` | **Fixed** |
| Bright cream-paper `Viral Flash` (`ks-viral-paper`) could inherit dark text onto dark-glass Stage HUD | Added explicit `text-white` and higher glass contrast on `<header>` & `<footer>` in `NovaKaraokeStage.tsx` | **Fixed** |
| Dead `.ks-cotodama-*` & `.ks-woofer*` CSS (`~60 lines`) left over after removing Speaker mode | Removed cleanly from `index.css` (bundle shrank `143.9 kB → 136.3 kB`) | **Fixed** |
| Stale `"COTODAMA"` tooltips in `NovaFmpCard.tsx` & `NovaMusicPanel.tsx` | Updated to `"Open Full-Screen Lyric & Quran Stage"` | **Fixed** |
| Python AST / bare-excepts / syntax check across all 5 backend files | `0` bare `except:`, `py_compile` exit `0` | **Verified** |
| TypeScript strict check + Vite production build | `npx tsc --noEmit` (`0`), `npm run build` (`FE_EXIT=0`, `index-Dohg689d.js`, `index-vemadO5c.css`) | **Verified** |
| Live smoke test on `http://127.0.0.1:4010` (`COM10` connected) | All `12` HTTP checks `200 OK` (`48` photos, `5` lectures, `41` tracks, `2` playlists) + `WS /ws/telemetry` verified live | **Verified** |

---

## 5. Exact Build, Run & Verification Commands (PowerShell 5.1)

```powershell
# 1) Launch local Studio (or double-click START_CHARM_CAM.bat / START_CHARM_LAN.bat)
Set-Location "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\backend"
& "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.1\.venv\Scripts\python.exe" -m uvicorn app.main:app --host 127.0.0.1 --port 4010

# 2) Compile-check backend Python
& "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.1\.venv\Scripts\python.exe" -m py_compile "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\backend\app\main.py" "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\backend\app\camera_isp.py"

# 3) Build frontend (FastAPI serves frontend/dist/ directly — no restart needed for frontend-only edits)
Set-Location "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\frontend"
npm run build
```

---

## 6. Approved Next-Phase Product Roadmap (Prioritized)

### Track A — Quranly-Inspired Quran Companion & Live Internet Radio (Software Only, Zero Reflash)
Inspired by the **Quranly** app UX (violet/indigo habit cards + calm Mushaf verse view):
1. **1-Click Surah Importer (`Quran.com v4` / `AlQuran.cloud`):** Pick Surah `1–114` + reciter (*Mishary Alafasy*, *Yasser Al-Dosari*, *Abdul Basit*, *Maher Al-Muaiqly*) → auto-downloads clean recitation + exact ayah-synced **Arabic Uthmani script + English translation** into a `"Quran"` playlist (and allows linking any user-uploaded Surah MP3 to synced ayahs).
2. **Quranly Habit & Streak Card:** Daily verse/listening goal progress bar (e.g. `5/10 verses`), daily streak badge, total verses/minutes listened (`Today / Week / Month`), and quick shortcuts (*Surah Al-Kahf Friday*, *Surah Al-Mulk Night*).
3. **Live Internet Radio Tuner:** 1-click streaming of 24/7 Makkah/Madinah Quran Radio & global FM/lo-fi streams piped directly through the existing zero-stutter `MAX98357A` speaker pipeline.

### Track B — Standalone "CHARM MagPuck" Firmware v2.0 (Battery + Untethered Operation)
1. **Dual-Transport Wi-Fi (`STA` + `SoftAP` fallback):** Native dual-port `esp_http_server` (`80` control + `81` MJPEG) + `WiFi.setSleep(false)` + `WIFI_POWER_11dBm` + RF-silence hero snapshot + `CameraState` struct + `CHARM_WIFI_URL` in `serial_cam.py`.
2. **Standalone ESP32 Audio & Radio:** `ESP32-audioI2S` direct HTTP MP3/Quran Radio playback without laptop + MicroSD (`SPI 10/11/12/13`) offline playback/recording + `4:1` IMA ADPCM compressed audio + `SPKVOL` click-free hardware volume ramp.
3. **BLE 5.0 Smart Product Features:**
   - **Presence Auto-Disarm Sentry** (bonded iPhone IRK RSSI scan: auto-disarm when owner enters room, auto-arm when owner leaves).
   - **BLE HID Camera Shutter & Media/Slide Remote** (`GPIO 0` triggers iPhone native camera/Spotify/PowerPoint with zero app).
   - **Zero-Config BLE Wi-Fi Provisioning** + **SOS Long-Press (`GPIO 0` 3 s)** alarm/snapshot push via Telegram/`ntfy`.
4. **Home Network-Engineer Passive Telemetry Lab (Legal/Observability):** Passive 2.4 GHz Wi-Fi channel/RSSI survey, BLE beacon proximity radar, and Tailscale/LAN latency & jitter HUD inside the Studio.
5. **Magnetic Modular Shell:** Tiny 3D-printed puck with rear neodymium/MagSafe ring so one device snaps onto a wall/door plate (Sentry), desk stand (Quran/Music/Mic), or pocket clip (Retro Cam + SOS).
