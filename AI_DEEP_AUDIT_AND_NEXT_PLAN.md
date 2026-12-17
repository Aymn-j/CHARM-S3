# CHARM-S3 `v1.3` Deep Architectural Audit, Bug Ledger & `v1.4` Step-by-Step Plan

> **Purpose of this Document:** Complete line-by-line engineering audit of **CHARM-S3 `v1.3`** ([`v1.3/`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3)), exposing every real bug, half-wired subsystem, disk/RAM/CPU bloat, UX friction point, and hardware limitation found across Firmware + Backend + Frontend — followed by a **step-by-step `v1.4` engineering plan** AND **specific critique prompts** so you can paste this document into **Claude / Gemini / ChatGPT** for adversarial review before implementation.

---

## 1. Current Architecture & Measured Baseline

- **Hardware Target:** `DFRobot ESP32-S3 AI Camera Module (DFR1154)`, running `charm_cam_v1_1.ino` (`OV3660` 3.15 MP sensor on `XCLK=12 MHz`, `940nm` IR LEDs on `GPIO 47`, `MAX98357` 24 kHz Class-D I2S speaker, `MSM261DGT003` 16 kHz PDM mic, `USB-CDC @ 921600` custom binary `CHRM` framing).
- **Backend (`v1.3/backend/app/`):** FastAPI + OpenCV + NumPy + SciPy + PyAV + SQLite (`charm_gallery.db`) + ONNX Runtime DirectML (`dncnn_color_fp16.onnx` + `realesr-general-x4v3.onnx` + OpenCV YuNet `face_detection_yunet_2023mar.onnx`).
- **Frontend (`v1.3/frontend/src/`):** React 19 + TypeScript + Tailwind v4 NOVA OS Studio compiled into `frontend/dist` (`0.40 MB`).
- **Measured Footprint on Disk (`v1.3/`):**
  - `frontend/node_modules/`: **`112.71 MB`** (`lucide-react` alone `27.14 MB`, `typescript` `21.69 MB`, `@esbuild` `11.15 MB`) — dev/build-only, NOT needed at runtime once `dist/` (`0.40 MB`) is built!
  - `backend/data/captures/`: **`24.24 MB`** (`31` photos/Live Photos)
  - `backend/data/music/`: **`21.28 MB`** (`1` song stored as raw uncompressed 24 kHz mono PCM)
  - `backend/data/lectures/`: **`7.62 MB`** (`3` voice recordings)
  - `backend/models/`: **`6.15 MB`** (3 ONNX models)

---

## 2. Deep Audit Ledger (Verified Issues Across All Subsystems)

### A. Broken, Misaligned, or Half-Wired Features

| Severity | Subsystem | Exact Verified Bug / Gap |
| :--- | :--- | :--- |
| **HIGH** | **Wi-Fi Wireless Mode** ([`config.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/config.py#L23), [`serial_cam.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/serial_cam.py#L1), [`charm_cam_v1_1.ino`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/firmware/charm_cam_v1_1/charm_cam_v1_1.ino#L865)) | `config.py` defines `WIFI_CAM_URL` and `serial_cam.py` claims `"Wi-Fi camera poll"`, yet **neither `serial_cam.py` nor `main.py` actually reads `WIFI_CAM_URL`**. Firmware's `setupWifiEndpoints()` only runs SoftAP (`CHARM-S3-CAM`) with `/status`, `/capture`, and `/` (no Wi-Fi STA router mode, no continuous `/stream` MJPEG endpoint, no UI switch to run wirelessly from an Anker power bank). |
| **HIGH** | **Sentry Chime Serial RX Overrun Risk** ([`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L398), [`charm_cam_v1_1.ino`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/firmware/charm_cam_v1_1/charm_cam_v1_1.ino#L1137)) | When Sentry triggers, `_sentry_worker` launches `_ring_sentry_chime()` (~`17.7 KB` PCM = `~24 KB` base64 `SPK64` lines) asynchronously right before `CAM.capture_hero()`. Meanwhile `performHeroCapture()` blocks ESP32 `loop()` for ~1.5–2.0s during 3MP capture, while `Serial.setRxBufferSize(16384)` is only **`16 KB`** — meaning `24 KB` of `SPK64` audio lines can overflow the ESP32 USB-CDC RX buffer mid-capture and drop bytes cleanly! |
| **HIGH** | **Darkroom Before/After Wipe Misalignment** ([`DarkroomTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/DarkroomTab.tsx#L213)) | Rotating a shot (`90°/180°/270°`), enabling `Fisheye Undistort`, or cropping (`16:9`, `1:1`, `9:16`) changes `rendered.jpg`, while **Wipe Split** and **Hold Raw** compare directly against raw un-rotated `orig.jpg`. Split overlays un-rotated sideways subjects directly on top of upright edited photos! |
| **HIGH** | **Darkroom Sliders Have Zero Real-Time Feedback** ([`DarkroomTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/DarkroomTab.tsx#L416)) | Adjusting any of the 10 Darkroom sliders (`Exposure`, `Contrast`, `Highlights`, `Shadows`, `Warmth`, `Saturation`, etc.) shows zero visual change in the viewport until clicking `Apply Edits` and waiting `~16s` for the full-res DirectML render. |
| **MEDIUM** | **Stuck `RTX...` Badge on Worker Exception** ([`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L312)) | `_rtx_upgrade_worker` catches exceptions with `pass`. If any background full-res upgrade throws (e.g. corrupt JPEG / memory spike), `meta.rtx_status` remains `"upgrading"` forever and blinks endlessly in the UI. |
| **MEDIUM** | **Firmware `SNAPRAW` Resets Mirror/Flip** ([`charm_cam_v1_1.ino`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/firmware/charm_cam_v1_1/charm_cam_v1_1.ino#L857)) | `performRawYuvCapture()` calls `esp_camera_deinit()` then `initCamera()`. While `g_manualExpEnabled` is re-applied, user-toggled `HMIRROR` and `VFLIP` flags are not tracked globally and reset silently on re-init. |
| **MEDIUM** | **Shuffle Can Replay the Same Song Back-to-Back** ([`useNovaMusicController.ts`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/hooks/useNovaMusicController.ts#L249)) | `playNext()` uses `Math.floor(Math.random() * activeTracks.length)` without excluding the currently playing index. |
| **LOW** | **Lecture Download Filename Ignores Renamed Title** ([`AudioTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/AudioTab.tsx#L230)) | After renaming `"Lecture Note"` to a custom class name, clicking `Voice Clarity WAV` still downloads `<timestamp_id>_voice.wav` instead of a sanitized slug of `lec.title`. |

---

### B. Performance, Memory & Storage Bloat Found

| Area | Verified Waste / Bottleneck | Impact |
| :--- | :--- | :--- |
| **Darkroom Contact Sheet Thumbnails** ([`DarkroomTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/DarkroomTab.tsx#L90)) | Loads full `rendered.jpg` (`600 KB – 1.3 MB` × `31` = `24+ MB`) inside tiny `~140px` Contact Sheet cards. | At `150+` photos, browser decodes `>100 MB` of full 3MP bitmaps just opening the Darkroom tab. |
| **Eager `live.gif` Generation** ([`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L310)) | `_rtx_upgrade_worker` pre-builds BOTH `live.gif` AND `live.mp4` automatically on every Live Photo, even though `api_get_photo_file` already builds `live.gif` lazily on-demand when clicked. | Wastes several MB per Live Photo in `captures/` and blocks worker CPU running Pillow `MEDIANCUT` quantization unnecessarily. |
| **Uncompressed Audio Storage & RAM Pinning** ([`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L664)) | Music tracks save raw `24 kHz` mono PCM (`~2.88 MB/min`; `1` track = `21.28 MB`). `_SPEAKER` keeps BOTH `raw_pcm` and `mastered_pcm` pinned permanently in RAM even after playback stops (`42+ MB` idle RAM). | Multiplies music disk usage `~3×` vs lossless FLAC and leaks ~`40 MB` RAM when paused/stopped. |
| **Speaker Volume / Scrubber Buffering Lag** ([`charm_cam_v1_1.ino`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/firmware/charm_cam_v1_1/charm_cam_v1_1.ino#L141), [`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L577)) | `SPK_RING_SZ = 196608` (4.09s PSRAM ring) + host chunk prefill causes volume slider adjustments to lag `~0.4s` and elapsed timer to lead actual hardware speaker output. | Firmware lacks a `SPKVOL <0..100>` instant DSP multiplier command. |
| **Idle Canvas `rAF` Polling** ([`NovaMusicPanel.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/NovaMusicPanel.tsx#L55)) | Runs `requestAnimationFrame` at 30 FPS continuously while mounted on `Audio & Speaker`, calling `getComputedStyle(canvas)` every tick even when `playingRef.current` is `false`. | Unnecessary idle style recalculation and paint cycles on paused/stopped states. |
| **Redundant Histogram Decoding** ([`main.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/main.py#L1480)) | `/api/histogram` re-decodes `CAM.latest_preview` from scratch every `700 ms`, separately from `/api/stream`. | Doubles JPEG decode CPU on active preview streams. |
| **Full-Res Neural Latency** ([`camera_isp.py`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/backend/app/camera_isp.py#L317)) | DirectML `dncnn_color_fp16.onnx` takes ~`0.63s` per `528×528` tile (`~7.5s` for 12 tiles at `2048×1536`), and `realesr-general-x4v3.onnx` takes ~`1.42s` per `432×432` tile (`~25–46s` when `<=1920px`). | Needs a fast **OpenCV NLM vs Ultra DirectML RTX** quality/speed mode selector and batched ONNX dispatch testing (`batch=4`). |

---

## 3. Reconciled Consensus Engineering Plan for `v1.4` (Gemini + ChatGPT Peer Reviews)

> **Audit Fact-Check Against Verified `v1.3` Code:**
> Both external reviews converged on nearly identical architectural fixes and caught two dangerous pitfalls in our initial draft (`batch=4` DirectML OOM/TDR risk and a separate `uint8 LUT` preview path causing Save color drift). Three assumptions made by the reviewers are **already implemented** in `v1.3`:
> 1. **`ORT_SEQUENTIAL`, `enable_mem_pattern = False`, and reflect-padded fixed tiles** are already present in [`backend/app/camera_isp.py`](camera_isp.py) (`_load_onnx_session`, `_run_fixed_tile_onnx`). *(Still needed: 1-slot lazy session unloading between `DnCNN` and `RealESR`, plus `batch=1` vs `batch=2` benchmarking.)*
> 2. **No `CUDAExecutionProvider` in `.venv`:** `ort.get_available_providers()` currently exposes only `['DmlExecutionProvider', 'CPUExecutionProvider']`, so `v1.4` stays DirectML-first unless CUDA runtime wheels are explicitly added later.
> 3. **Single USB-CDC reader (`CameraHub`) & atomic `.replace()` master writes** are already present in [`backend/app/serial_cam.py`](serial_cam.py) and [`backend/app/main.py`](main.py). *(Still missing: SQLite `WAL`, durable worker failure states, `CHARM_WIFI_URL` transport abstraction, and LAN auth hardening.)*

---

### Sprint 0 — Baseline, SQLite Durability & Security Hardening (Before Feature Edits)
1. **SQLite `WAL` & Durable Worker States (`db.py`, `main.py`):**
   - Enable `PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000;` on connection init.
   - Replace silent `except: pass` in `_rtx_upgrade_worker` with explicit durable job states (`queued` / `running` / `succeeded` / `failed` + `error_note`), and reconcile orphaned `"upgrading"` rows at backend startup.
2. **LAN Isolation & Input Hardening (`main.py`, `START_CHARM_CAM.bat`):**
   - Bind Uvicorn to `127.0.0.1` by default; only bind `0.0.0.0` behind an explicit LAN flag, enforcing a per-install `X-Charm-Token` auth header/bearer token and explicit non-wildcard CORS origins.
   - Validate `?kind=` with a strict `Enum`, enforce path containment + sanitized `Content-Disposition` filenames on lecture/track downloads, cap & stream-transcode uploaded music files to `.flac` directly on disk via PyAV (never hold full upload bytes + decoded PCM together in RAM), and accept `WIFICFG <ssid> <pass>` strictly over USB-CDC (with secret redaction in logs).
3. **Clean Serial Lifecycle & Benchmark Script:**
   - Register a FastAPI `lifespan` shutdown hook to stop worker threads and call `ser.close()` cleanly so Windows `COM` ports do not lock after reload/exit.
   - Add a reproducible benchmark script measuring DirectML `batch=1` vs `batch=2` (`512×512` tiles), Darkroom preview latency, and speaker timing drift.

---

### Sprint 1 — Pure Software Wins & Darkroom Stage A/B Parity (Zero Firmware Reflash)
1. **Unified `float32` Darkroom Preview (`< 30 ms` Without Color Jumps):**
   - **Stage A (Cached Once per Photo):** Persist ungraded denoised master (`master_clean`) once per capture and hold a `720px` `float32` preview base (`~4.6 MB`) in a 3-entry backend LRU cache.
   - **Stage B (Shared Verbatim With `Apply Edits`):** Reject a separate `uint8 LUT` preview path. Share one canonical `apply_darkroom_grade(img_f32, params, scale_ratio)` between `POST /api/photos/{pid}/preview` and `/apply`, scaling blur/sharpen kernels by `s = W_cur / W_master` (and grain amplitude by `sqrt(s)`).
   - Return `thumb.jpg` (`320px`) for Contact Sheet cards (lazy backfill for existing photos), serve `?kind=raw_aligned` (geometry-first rotation/undistort/crop) so **Wipe Split** & **Hold Raw** align pixel-for-pixel, and add `edit_revision` ordering + `AbortController` (`80–100 ms` debounce) + `URL.revokeObjectURL()` cleanup in `DarkroomTab.tsx`.
2. **1-Slot ONNX Session Manager & Demote `RealESR x4`:**
   - Unload the inactive ONNX session (`del` + `gc.collect()`) before loading the other so `DnCNN` and `RealESR` never contend for `1.0–1.5 GB` free VRAM; benchmark `batch=2` at `512×512` safely (never blindly jump to `batch=4` due to WDDM paging & Windows `2.0 s` TDR timeouts).
   - Default automatic post-capture upgrades to **`Balanced DnCNN`**, and move **`Ultra 2× Super-Res` (`RealESR`)** to an explicit on-demand Darkroom action (input capped `≤ 1280px`).
3. **Bloat, UI & Sentry Fixes:**
   - Remove eager `live.gif` generation from `_rtx_upgrade_worker` (keep lazy `/file?kind=live_gif`).
   - Save imported songs as lossless `.flac` via PyAV and clear `_SPEAKER["raw_pcm"]` / `mastered_pcm` on stop.
   - Cache `/api/histogram` metrics; run `NovaMusicPanel` `requestAnimationFrame` only while playing; fix `playNext()` shuffle exclusion; audit `dist` tree-shaking (`node_modules` excluded from handoff ZIPs).
   - Trigger `_ring_sentry_chime()` **after** `CAM.capture_hero()` completes so `SPK64` never collides with blocking capture loops on the ESP32 `16 KB` USB-CDC RX ring.

---

### Sprint 2 — Credit-Based Audio Sync & Instant Hardware Volume (`Firmware v1.4 + Backend`)
1. **Device-Driven Flow Control (`PKT_AUDIO_CRED` / `AUDIO_NEED`):**
   - Replace blind host `time.sleep(0.096)` + base64 `SPK64` pushes with compact binary audio chunks gated by ~`40 ms` ESP32 credit packets reporting PSRAM ring fill, `rx_free_bytes`, monotonic `played_samples`, and seek sequence generation (`CAPTURE_BUSY` pauses pushes during hero capture).
   - Anchor UI scrubber directly to hardware I2S DMA `played_samples / 24000.0` (zero drift).
   - Shrink steady-state PSRAM audio fill target from `196,608 B` (`4.096 s`) to `~150–300 ms` so `SPKFLUSH` + `i2s_zero_dma_buffer()` delivers near-instant seek/pause.
2. **Click-Free Firmware Volume (`SPKVOL <0..100>`):**
   - Apply `(vol / 100.0)^2.2` Q15 scaling inside `spkPlayerTask` with a 64-sample linear ramp to eliminate lag and zipper pops.

---

### Sprint 3 — Reliable Dual-Transport Wi-Fi Mode (`ESP32 DFR1154 + Anker Power Bank`)
1. **Native Dual-Port `esp_http_server` (`httpd`):**
   - Replace synchronous `WebServer(80)` with two native `httpd` instances: **Port `80`** (`/status`, `/capture`, `/audio`, `/ir`) and **Port `81`** (`/stream` MJPEG, capped `12–15 fps` VGA with `CAMERA_GRAB_LATEST`).
   - Enforce a single camera-owner task managing PSRAM frame slots and an **RF Silence Window** around `/capture` (pause stream -> drain chunk -> `esp_camera_fb_get()` during quiet RF -> send -> resume).
2. **`CameraState` Struct & Power/RF Hardening:**
   - Centralize `hmirror`, `vflip`, manual exposure/gain, `aeLevel`, `wbMode`, `irPwm`, and `quality` into one `CameraState g_cam` struct reapplied uniformly in `applyCameraState()` after `initCamera()` so `performRawYuvCapture()` (`PIXFORMAT_YUV422`, `fb_count=1` after freeing stream buffers) never resets orientation/sensor settings.
   - `WIFI_STA` primary (NVS credentials saved via USB-CDC `WIFICFG`) + SoftAP fallback; `WiFi.setSleep(false)` while streaming; tune TX power (test `11 dBm` / `8.5 dBm`); emit periodic UDP discovery heartbeat (`4011`) as Windows mDNS fallback; wire a **`470 µF` low-ESR electrolytic + `100 nF` ceramic capacitor** across `VIN` when powering from the Anker power bank.
3. **Host `CameraTransport` Abstraction (`serial_cam.py`):**
   - Canonicalize `CHARM_WIFI_URL` (accepting existing `WIFI_CAM_URL` as fallback alias) and route USB-CDC and Wi-Fi HTTP frames identically into `CAM.ring`, Sentry, Live Photo, Darkroom, and Timelapse.

---

### Sprint 4 — Calibrated Night Sentry, Keychain Controls & Deferred Tracker (`v1.4` / `v1.5`)
1. **Unified Pocket Keychain + SD Sync Architecture (Built-In From Day One With Sprint 3):**
   - **MicroSD Storage (`SPI 10/11/12/13`, up to `32 GB FAT32`):** Save untethered raw `3 MP`/`2 MP` photos, `16 kHz` `.wav` lectures, and uploaded `/music/` tracks (`MP3`/`WAV`) locally on SD card (`9.9 MB FFat` fallback if no SD inserted).
   - **Wi-Fi SD Bridge (`Studio <-> ESP32`):** Add `/api/sd/sync` (pull raw pocket shots & lectures over Wi-Fi straight into laptop RTX `DnCNN`/undistort + audio clarity queues) AND `/api/sd/music/upload` (push laptop/phone songs over Wi-Fi onto ESP32 MicroSD so speaker playback works untethered without USB).
   - **External Keychain Controls (`Gravity 4-Pin Port: 3.3V, GND, GPIO 43, GPIO 44`):** Since `GPIO 43/44` on ESP32-S3 are **digital-only** (no ADC), support two clean plug-and-play hardware control modes alongside `BOOT (GPIO 0)` shutter:
     - *Mode A (I2C Bus on `43=SDA, 44=SCL`):* Plug-in **I2C 5-way `+` D-Pad / `PCF8574` tactile switch pad** (+ optional **`0.91"` SSD1306 I2C OLED** on the same 4 wires to display active film look, mode, shot count, and track).
     - *Mode B (`EC11` Rotary Dial):* `CLK=43, DT=44` rotary dial to cycle modes/presets with twist feedback.
2. **iPhone PWA & Apple Liquid Glass Studio UI (`frontend/src`):**
   - Responsive iOS PWA layout (`Add to Home Screen`, safe-area padding) accessible locally on camera hotspot (`http://192.168.4.1`) or remotely via Laptop + Tailscale (`http://<tailscale-ip>:4010`).
   - Implement **Apple Liquid Glass** visual language (`backdrop-filter: blur(...) saturate(180%)`, specular rim highlights, floating bottom glass pill navigation, translucent camera HUD & Weeknd Now-Playing glass surfaces).
3. **Night IR Auto-Assist (`v1.4`):** When Sentry detects a subject below calibrated ambient luma, pulse `IR 180` for `capture_hero()` and reset `IR 0` cleanly afterward.
4. **Directional Line-Crossing (`v1.5` Gate):** Defer naive `prev_cx -> cur_cx` diffs out of `v1.4` (dim-light YuNet flicker causes false `"Entered"`/`"Exited"` flips); add only alongside an IoU multi-frame track buffer (`min_hits >= 4`, `max_age`, center deadband hysteresis).
5. **User AI Quality Toggle:** `Fast (~1.5s)` | `Balanced DnCNN` (auto default) | `Ultra 2× Super-Res` (manual Darkroom button).

---

## 4. Questions for Peer Review by Other AIs (Claude / Gemini / ChatGPT)

*If you paste this document into another AI assistant, ask it these specific architectural questions:*

1. **DirectML Batching vs Sequential Tiling on RTX 3050:** `dncnn_color_fp16.onnx` has dynamic shape `['batch', 3, 'height', 'width']` (`528×528` currently takes ~`625 ms` per single-tile dispatch). Does `batch=4` in ONNX Runtime DirectML reduce per-tile overhead significantly on 4 GB VRAM laptops without hitting DirectML TDR timeouts or OOM alongside `RealESR x4`?
2. **Wi-Fi HTTP MJPEG Streaming Reliability on ESP32-S3 (`DFR1154`):** Earlier testing disabled Wi-Fi by default to avoid RF power-rail banding on analog/DVP rails. When powering from an external 5V power bank on Wi-Fi STA mode streaming VGA MJPEG + `/capture` HTTP endpoints, what `XCLK` / `WiFi.setTxPower()` / `ESPAsyncWebServer` vs `esp_http_server` (`httpd`) patterns give highest stability with lowest RF sensor banding?
3. **Speaker Playback Sync Over USB-CDC:** Currently ESP32 pulls 24 kHz mono PCM chunks from a 192 KB PSRAM ring (`4.09s` max). Would replacing time-slept `0.096s` host pushes with an ESP32-driven explicit flow-control byte packet (`PKT_AUDIO_NEED` every 50ms) eliminate audio buffer drift and scrub lag completely?
4. **Live Darkroom Preview Accuracy vs Speed:** When building a `<30ms` live preview endpoint (`720px` fast LUT path) while the user drags 10 sliders before hitting `Apply Edits` (full DirectML path), how can tone/halation/split-tone parameters be best matched between fast `uint8 LUT` preview and full `float32` render so brightness and colors don't shift unexpectedly after clicking Save?
5. **Cleanup / Scope Check:** Are there any hidden memory leaks, security hazards (e.g., CORS / LAN upload limits), or unnecessary features we should simplify or remove before calling `v1.4` production-complete?
