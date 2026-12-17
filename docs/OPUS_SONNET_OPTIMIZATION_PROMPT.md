# CHARM-S3 v1.4 — Two-Model Optimization & Mobile/App Readiness Prompt Pack

> **Workflow:** Run **Prompt A** first on **Claude Opus 5.5** (or **Gemini 4 Neon High**) in read-only audit mode to produce `v1.4/docs/MOBILE_OPT_BLUEPRINT.md`. Then paste **Prompt B** into **Claude Sonnet 5.5** (or **Orchestrator**) to implement and benchmark that exact blueprint step by step without wasting frontier quota.

---

## Verified System Baseline (Do Not Re-Discover)
- **Hardware:** DFRobot `DFR1154` (`ESP32-S3-WROOM-1`, OPI 8 MB PSRAM, `OV3660` camera up to `2048×1536` native `QXGA` JPEG, `MAX98357A` I2S1 DAC @ `24 kHz`, `MSM261DGT003` PDM I2S0 mic @ `16 kHz`, `GPIO 47` 940 nm IR PWM, `GPIO 0` shutter button).
- **Firmware:** `CHARM-S3/charm camera/v1.4/firmware/charm_cam_v1_1/charm_cam_v1_1.ino`
  - USB-CDC 921600 (`64 KB` RX), `256 KB` PSRAM speaker ring, Core 0 `spkPlayerTask` (prio `6`), Core 0 `camLiveTask` (prio `1`) + 1-slot queue, `PKT_AUDIO_CRED (0x12)` flow control every `35 ms`, `SPK64` / `SPKB` downlink, `AVSTREAM 0/1`, `STREAM 0/1`.
- **Backend:** `CHARM-S3/charm camera/v1.4/backend/app/` (`main.py`, `serial_cam.py`, `camera_isp.py`, `db.py`, `config.py`)
  - FastAPI on `127.0.0.1:4010` (or `0.0.0.0:4010` with `X-Charm-Token` auth over Tailscale/LAN).
  - SQLite WAL (`charm_gallery.db`), FLAC + `_spec.json` + `_cover.jpg` + `_lyrics.json` per track (`41+` tracks), PyAV `libx264`+`aac` MP4 muxer, Stage A `dncnn_color_fp16.onnx` (`onnxruntime-directml`, 1-slot lazy manager) + Stage B `720px` `float32` Darkroom preview.
- **Frontend:** `CHARM-S3/charm camera/v1.4/frontend/src/` (React 19 + TypeScript + Vite 7 + Tailwind v4, Liquid Glass UI, `10` Canvas Signal Scopes, Live Lyrics via LRCLIB, `NovaControlCenter`, `NovaMusicPanel`, `NovaFmpCard`, `ViewfinderTab`, `DarkroomTab`, `AudioTab`).

---

## PROMPT A — Deep Audit & Architecture Blueprint (Paste into **Claude Opus 5.5**)

```text
You are auditing CHARM-S3 v1.4 in:
  c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4

IMPORTANT: Do NOT edit code yet. Inspect the actual files in `firmware/`, `backend/app/`, and `frontend/src/`, and write a concrete, ranked engineering blueprint saved to:
  CHARM-S3/charm camera/v1.4/docs/MOBILE_OPT_BLUEPRINT.md

My goal is to make CHARM-S3 v1.4 fast, ultra-efficient, zero-stutter, and ready to run cleanly on **iPhone (Safari PWA / Tailscale / future native wrapper)** and **Android (BlueStacks / phone)** as well as desktop, WITHOUT breaking existing desktop features.

Audit these 6 specific bottlenecks and design concrete, minimal-diff engineering solutions for each:

1. **HTTP Polling -> Binary WebSocket Telemetry + Reactive Push**:
   - Currently `App.tsx` polls `/api/status` every `380ms–1300ms` and `ViewfinderTab.tsx` polls `/api/histogram` every ~`300ms`. Over Tailscale / Wi-Fi to an iPhone or BlueStacks, this adds tail latency, wakes the mobile radio constantly, and delays live VU/FFT bar animation.
   - Design a single `/ws/telemetry` WebSocket (with `?token=` auth matching `lan_token_guard`) sending compact deltas (speaker `elapsed_s` + `16` uint8 FFT bars at `15 Hz`, `histogram` bins, `sentry` boxes, and `status` changes), keeping REST `/api/status` as fallback.

2. **Mobile Viewfinder Bandwidth & Decode Efficiency**:
   - Audit `/api/stream` MJPEG frame sizing (`640×480` @ every frame) when viewed over mobile/Tailscale (`iPhone` / `BlueStacks`) vs LAN/localhost.
   - Propose adaptive resolution/quality query flags (`?w=480&q=72&fps=12` for mobile/WAN, full `640` on desktop), client-side Canvas/WebP or `<img>` backoff on backgrounded phone tabs (`document.visibilityState === "hidden"`), and `loading="lazy"` + intersection virtualization in Darkroom filmstrip/playlists for 100+ items.

3. **Zero-Stutter USB-CDC & Future Wi-Fi Audio Compression**:
   - Right now `SPK64` sends uncompressed `24 kHz` PCM16 encoded as ASCII Base64 (`~64 KB/s` wire rate).
   - Compare keeping `SPK64` vs adding **4-bit IMA ADPCM** (`4:1` compression → `12 KB/s` binary or `16 KB/s` hex/b64) in `charm_cam_v1_1.ino` + `serial_cam.py`: verify exact flash/RAM cost (~40 lines of C, <200 bytes RAM, zero external libs), CPU decode cost on ESP32-S3, and whether it allows **simultaneous 15+ FPS VGA camera + crystal-clear 24 kHz music** with zero `STREAM 0` fallback needed.

4. **Darkroom & Neural AI Latency (`ONNX` / CPU Threading / Cache)**:
   - Audit `camera_isp.py` `dncnn_color_fp16.onnx` tiling, dynamic border padding, `SessionOptions`, and Stage A/Stage B caching. Identify exact fixes to cut single-capture DnCNN latency under `2.5 s` and keep RTX 3050 VRAM under `450 MB` without WDDM spillover or TDR risk.

5. **PWA / iPhone "Add to Home Screen" & Android BlueStacks Readiness**:
   - Check what is missing in `frontend/` for an installable fullscreen iOS/Android PWA (`manifest.webmanifest`, `apple-touch-icon` using the `C3` orange-dot logo, `viewport-fit=cover`, `apple-mobile-web-app-capable`, safe-area padding on bottom dock, touch-friendly `44×44px` hit targets, and responsive album/playlist drawer on `390×844` iPhone viewports).

6. **ESP32-S3 Standalone Wi-Fi STA + RF-Silence Hero Capture Plan (Optional Phase)**:
   - Briefly specify exact dual-port `esp_http_server` (`80` control + `81` MJPEG), `WiFi.setSleep(false)` + `WIFI_POWER_11dBm`, UDP discovery (`4011`), and `g_pause_stream` RF-silence hero snapshot sequence so the device can run off a battery bank cleanly when unplugged from laptop USB.

Output Format for `MOBILE_OPT_BLUEPRINT.md`:
- Group into **Tier 1 (Zero Firmware Flash — Software Only)**, **Tier 2 (Mobile PWA & UX)**, and **Tier 3 (Optional Firmware Upgrades — IMA ADPCM & Wi-Fi STA)**.
- For every item: cite exact file paths + symbol names, expected speedup/bandwidth gain, edge-case risks, and a 1-command verification test.
```

---

## PROMPT B — Safe Execution & Verification (Paste into **Claude Sonnet 5.5** or **Orchestrator**)

```text
Implement **Tier 1** and **Tier 2** (and ask me before touching **Tier 3 firmware** unless I confirm my ESP32 is ready to flash) from:
  c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\docs\MOBILE_OPT_BLUEPRINT.md

Strict rules:
1. Keep all existing endpoints, REST fallbacks, and user media/music database intact — ZERO breaking changes.
2. Make small, atomic changes per tier and verify each tier before starting the next:
   - Backend: `py_compile` + live curl/Python API/WebSocket smoke test against `http://127.0.0.1:4010`.
   - Frontend: `cd "CHARM-S3/charm camera/v1.4/frontend" && npm run build` (`tsc -b && vite build`) with 0 errors.
   - Mobile viewport check: verify layout cleanly fits `390×844` (iPhone portrait) and `1280×720` (Desktop) with zero horizontal overflow or clipped buttons.
3. After finishing each Tier, restart `uvicorn app.main:app --host 127.0.0.1 --port 4010` cleanly and report exact measured improvements (polling request reduction, FPS/audio underruns, bundle size, and DnCNN ms/tile).
```
