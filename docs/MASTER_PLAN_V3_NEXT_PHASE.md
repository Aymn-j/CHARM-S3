# CHARM-S3 v1.4: Master Plan v3 (Next Phase)

**Audience:** the next AI engineer (Claude Opus/Sonnet, Gemini, or similar) who will implement this plan.
**Author context:** written 2026-12-19 after a firmware and app audit plus review of the owner's latest iPhone screenshots.
**Status of the product:** working beta. The camera streams at about 27 fps, the intercom works, music streams to the speaker, the Stage karaoke mode works, the Watch app builds. The project now needs **reliability, real responsiveness, and focus**, not more features.

> [!IMPORTANT]
> Read **Section 0** fully before touching anything. It contains rules from the owner that override your defaults.

---

## 0. Ground rules (non-negotiable)

### 0.1 Communication with the owner
- The owner is **not a software engineer**. **Never** tell them what code you changed: no file names, function names, CSS, Swift symbols, endpoints, or diffs in replies.
- Every reply to the owner has: (1) a plain-English summary of what is better now, (2) a **What to test** list in plain English (for example, "Open Camera, flip to Video, record 10 seconds, play it back; it should look smooth"), (3) the exact git push commands in a `cmd` block, and (4) any links in a `bat` block so they can copy them easily, for example:
  ```bat
  https://github.com/Aymn-j/CHARM-S3/actions
  ```
- Keep replies short and product-focused.
- The owner verifies at the **end** of a batch of phases, not after each one. Work through phases in order and keep each one buildable.

### 0.2 Environment
- Windows 11, **PowerShell 5.1**. Never use `&&` or `||`. Chain with `;` and check `$LASTEXITCODE`.
- Python: only `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.1\.venv\Scripts\python.exe`.
- **Never read or modify** `v1.1`, `v1.2 UI revamp`, or `v1.3` folders. Use only that Python interpreter.
- Root: `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4`
- Git remote: `https://github.com/Aymn-j/CHARM-S3`. iOS builds run on GitHub Actions (`macos-26`). The owner installs the `.ipa` with Sideloadly. There is no local Mac.
- Inline Python on Windows: pipe a here-string, `@' ... '@ | & $py -`. Do not use `python -c` with quoted Windows paths.

### 0.3 Hardware
- DFRobot ESP32-S3 AI Camera (DFR1154): OV3660 sensor, MAX98357A I2S speaker amp, MSM261 PDM mic, 8 MB OPI PSRAM, 16 MB flash, partition `app3M_fat9M_16MB` (has **two OTA app slots** plus 9 MB FFat), 940 nm IR LED on PWM, status LED on GPIO 3, BOOT button used as the doorbell/shutter.
- **No SD card yet.** The owner will add a 32 GB microSD later. Media lives on the **phone** for now. Firmware and app already have a storage-mode switch (`microsd` vs `ffat`); keep that path working.
- Board appears on **COM10**. Before any `arduino-cli` call: `$env:ARDUINO_DIRECTORIES_DATA = "D:\Arduino15"`.
- FQBN: `esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,USBMode=hwcdc,CDCOnBoot=cdc`

### 0.4 Build and verify pipeline (run after every phase)
1. Frontend: `cd frontend; npx tsc --noEmit; npm run build` (must report 0 errors).
2. Copy `frontend/dist/*` to `ios_app/CHARMS3/Resources/WebApp/` (replace its contents).
3. Repack the ESP-served SPA: run `firmware/charm_magpuck_v2/pack_spa.py` with the venv Python. This regenerates `puck_spa_assets.h`, which is currently about 214 KB gzipped.
4. Firmware (only if firmware or SPA changed): compile, then upload to COM10, then check the status endpoint reports `cam_ready=true`, `wifi_ap=true`, fps of 25 or more.
5. Swift: there is no compiler on Windows. Do a careful brace and paren balance check across all `.swift` files, and never use APIs newer than the iOS 26 / watchOS 26 SDK. CI is the real compiler, so keep Swift edits small and conservative.
6. `git status -s` must show only intended files (no scratch files, no `node_modules`, no `.venv`).

### 0.5 Existing docs (read only if needed)
- `docs/MASTER_HANDOFF_AND_AUDIT.md`: original handoff and build commands
- `docs/AI_PROJECT_BRIEFING.md`: what the product is
- `docs/APPLE_WATCH_COMPANION_PLAN.md`: Watch plan
- `docs/OPUS_SONNET_OPTIMIZATION_PROMPT.md`, `UI_REFINEMENT_ROADMAP_V3.md`: older plans. **This file supersedes them.**

---

## 1. System map (what exists)

```mermaid
flowchart LR
  subgraph Puck["ESP32-S3 Puck (firmware charm_magpuck_v2, fw magpuck_v2.9)"]
    CAM["OV3660 camera"] --> P81["Port 81 MJPEG stream"]
    P80["Port 80 REST + embedded SPA"]
    P82["Port 82 mic stream (intercom downlink)"]
    SPK["I2S speaker task + minimp3"]
    BLE["BLE presence / auto-disarm"]
    FS["FFat 9 MB (SD later)"]
  end
  subgraph Phone["iPhone app CHARMS3"]
    WV["WKWebView hosting React SPA"]
    NAT["Native services: MJPEG client, video recorder, music vault, intercom engine, local HTTP :4020 audio relay, notifications, Vision faces"]
    W["Watch app CHARMS3Watch"]
  end
  Browser["Any phone browser (friends)"] -->|"http://192.168.4.1"| P80
  WV <--> NAT
  NAT --> P81
  NAT --> P80
  NAT --> P82
  NAT -->|"audio relay"| SPK
  W <-->|"WatchConnectivity"| NAT
```

| Layer | Path | Size / notes |
|---|---|---|
| Firmware main | `firmware/charm_magpuck_v2/charm_magpuck_v2.ino` | **105 KB single file**, about 2,630 lines |
| Firmware modules | `puck_ble.h`, `puck_intercom.h`, `puck_lecture.h`, `puck_radio.h`, `puck_state.h`, `puck_web_ui.h` | header-only modules |
| Embedded SPA | `puck_spa_assets.h` | generated, do not hand-edit |
| iOS services | `ios_app/CHARMS3/Services/*.swift` | `CharmStudioRouter.swift` is **87 KB**, `PhoneMusicVault.swift` is **72 KB** |
| Web UI | `frontend/src/components/*.tsx` | `NovaKaraokeStage.tsx` **141 KB**, `ViewfinderTab.tsx` **92 KB**, `NovaMusicPanel.tsx` **81 KB**, `QuranRadioTab.tsx` **75 KB** |
| Laptop backend | `backend/app/main.py` | optional, for USB/laptop mode only |

---

## 2. Owner's open complaints (from the latest screenshots and messages)

These are the acceptance bar. Every phase below maps back to these.

| # | Complaint | Where |
|---|---|---|
| C1 | "UI is not responsive like Apple." Only the bottom dock pill feels alive. Everything else feels static. | Whole app |
| C2 | Glassmorphism looks like **dark shading**, not real glass. | Cards, chips, sheets |
| C3 | Camera screen has **empty space under the camera card** and the card does not fill the screen. | Camera tab |
| C4 | When the stream fails, the viewfinder shows a **broken-image "?" icon and "Live Viewfinder" text overlapping** the top-left pill. | Camera tab |
| C5 | Sometimes a frame shows **half image, half black** (torn frame). | Camera stream |
| C6 | Header says **"6 fps"** while the stream is actually about 26 fps, so the numbers disagree. | Header |
| C7 | IR slider **flickers** while dragging. | Camera |
| C8 | In-app video playback feels like 1 fps. The "10 s back / 10 s forward" controls are disliked; wants the **iOS Photos style scrub bar**. | Darkroom player |
| C9 | Too much **engineering text** ("SMART ESP32 SPEAKER EQ (18 PROFILES)", "24 kHz", "XO EMBER PLASMA · -12 dB", "3MP"). | Audio, Camera |
| C10 | Music panel: chip row overflows off-screen, track rows have 5 tiny icons, artist shows "—", and content scrolls **under the dock**. | Audio |
| C11 | EQ / options sheets **bleed through** to the list behind them, and the "Done" button is tiny. | Audio |
| C12 | Stage: shows **0:00 / 0:00** before play, the top toolbar has 6 crowded pills, needs smoother animation, more polish, and tap-a-lyric-to-seek. | Stage |
| C13 | Sliders and some controls are **too small** on phone. | Everywhere |
| C14 | Intercom: occasional mid-call stutter and a **"zzz" hum** on the puck mic. | Intercom |
| C15 | Tapping the doorbell notification should land on the call screen reliably (recently fixed; verify). | Notifications |
| C16 | Sentry is slow and **does not react to a face** in front of it. | Sentry |
| C17 | Photo capture **sometimes gets stuck**. | Camera |
| C18 | Demo / disconnected state: "Launch Demo Optics" button looks **disabled** (low contrast). | Camera |

---

## 3. Firmware audit: findings and recommendations

The firmware works, but it has reached the point where one large file, blocking delays and String-heavy JSON are the main causes of stutter, stuck captures and unreliability. Do these in priority order.

### F1. Camera frame fan-out (fixes C5, C6, multi-viewer, stuck stream). **Priority: P0**
**Finding:** `hMjpegStream` (port 81) calls `esp_camera_fb_get()` inside the HTTP handler loop. ESP-IDF's `httpd` runs **one task per server**, so this handler **blocks the whole port-81 server for as long as one client is connected**. Consequences:
- A second viewer (friend's browser, or the WebView plus the native recorder) starves or gets nothing.
- `g_cam.measuredFps` is updated from two places (the stream handler and the USB loop), so fps readings are noisy and disagree with what the phone measures (C6).
- Sentry motion evaluation runs inside the send loop, so a slow client slows sentry.

**Do:**
1. Create a single **camera producer task** (core 1, priority about 5) that is the **only** caller of `esp_camera_fb_get()` during live mode. It copies the latest valid JPEG into one of **two or three PSRAM "latest frame" slots** with a sequence number and refcount (or just double-buffers and returns the fb immediately). That keeps both driver fbs free, so `CAMERA_GRAB_LATEST` always has a fresh buffer.
2. Each stream client gets **its own sender task** (use `httpd_req_async_handler_begin()` on IDF 5.1+, which Arduino-ESP32 3.x ships, or hand the socket to a small FreeRTOS task). The task waits on a notification or event group for "new frame seq", then sends the newest slot. Slow clients **skip frames** instead of blocking others. Cap clients at 3.
3. Compute `measuredFps` **once**, in the producer. Expose `fps_sensor` (producer rate) and, per client, `fps_sent`. The app header shows **phone-measured received fps** (count JPEG boundaries per second in the MJPEG client) so the number matches what the user sees.
4. Torn frames (C5): in the producer, reject a frame if it has no `FFD8` start or `FFD9` end, **and** if `fb->width/height` does not match the requested framesize, **and** for the first 2 frames after any `set_framesize`/`set_quality` change. Also log `fb->len` vs the buffer size; at EV +2 bright scenes JPEGs grow, and with `jpeg_quality=14` at VGA that is normally fine. If torn frames persist, lower the quality value by 2 (i.e. raise compression) only at EV ≥ +1.
5. Remove `vTaskDelay(8)` pacing from the sender. Pace only in the producer (target 25 fps; 12 fps when intercom or radio is active, which preserves the existing contention fix).

### F2. Capture state machine (fixes C17, "stuck after photo"). **Priority: P0**
**Finding:** Still capture switches framesize (VGA → QXGA/UXGA → VGA) with a series of `delay()` flush loops (lines around 950–1130). If anything fails mid-way (timeout, alloc failure, client disconnect), preview settings may not be restored and `g_camHoldForCmd` can stay true, so the stream freezes.

**Do:**
- Wrap capture in a **scope guard** that always runs `restorePreviewSettings()` and clears `g_camHoldForCmd`, even on early return.
- Add a hard **3.5 s capture timeout**. On timeout: return HTTP 503 `{"ok":false,"reason":"busy"}`, restore preview and resume the producer.
- Add a **queue of 1**: if a capture is in progress, the second request waits (up to 2 s) instead of racing.
- Report `last_capture_ms` and `capture_failures` in status so the app can show "Try again" instead of hanging.
- **Faster captures without a resolution switch (optional "Quick shot" mode):** capture from the live VGA/HD producer slot with zero delay (instant, the shutter feels like iPhone). Keep "Full 3 MP" as the HDR+/hero mode. Default the shutter to Quick when in Video mode or Timer burst.

### F3. Kill blocking `delay()` in `loop()` and request handlers. **Priority: P1**
- `loop()` ends with `delay(8/24)` and several poll functions call `delay()` (chime, BLE scan `delay(28)`, Wi-Fi reconnect loop of `delay(120)` for up to 6 s at boot). Convert every poller into a **non-blocking state machine** driven by `millis()`.
- The BLE radar scan (`runPassiveBleRadarJson`) blocks for 2 s inside an HTTP handler. Move it to a background task and return the cached result.
- Register the main loop and the producer with the **task watchdog** (`esp_task_wdt_add`, 8 s). On reboot, report `esp_reset_reason()` in status as `last_reset` so crashes become visible.

### F4. Heap hygiene: replace `String` JSON building. **Priority: P1**
**Finding:** `buildTelemetryJson()` / `buildFullStatusJson()` build JSON with dozens of `String +=` operations on every poll. On a long-running device this **fragments internal heap**, which later shows up as Wi-Fi or HTTPD allocation failures (random disconnects, "AP disappeared" reports).
**Do:**
- Serialize with ArduinoJson into a **static `char[2048]` buffer** (`serializeJson(doc, buf, sizeof buf)`) or use `snprintf` into a static buffer. Zero heap churn per poll.
- `readReqBody()` should read into a fixed buffer with a max size (4 KB for JSON) and reject larger bodies with 413.
- Expose `int_free_kb`, `int_min_free_kb` (`heap_caps_get_minimum_free_size`) and `psram_free_kb` in status, and watch them during a 30 min soak test.

### F5. Push instead of poll: WebSocket or SSE on port 80. **Priority: P1**
**Finding:** The app polls `/api/status` (every 1–2.4 s) while also streaming, and polls compete with intercom/music on the single radio.
**Do:** Add `GET /api/events` as **Server-Sent Events** (simplest, works in every browser and WKWebView) or a WebSocket. Push a compact status delta only when something changes (button press, sentry trigger, intercom ring, playback position every 1 s while playing, battery every 30 s). Keep `/api/status` for compatibility. The app switches to events when available and falls back to polling.
This also makes the **doorbell ring instant** in the app and on the Watch.

### F6. Sentry that actually sees people (fixes C16). **Priority: P1**
**Finding:** `evaluateSentryMotion(size_t jpegLen)` uses **only the JPEG byte size change** as a motion signal. A face held still in front of the camera does not change JPEG size much, so nothing triggers. It also runs only when someone is streaming.
**Do (two tiers):**
1. **Puck tier (always on when armed, even with no viewer):** every 250 ms the producer decodes a **QQVGA (160×120) grayscale** thumbnail. Use `jpg2rgb565`/`fmt2rgb888` at scale 1/4 from the VGA JPEG, or briefly switch the sensor to `PIXFORMAT_GRAYSCALE` QQVGA in a dedicated sentry-only mode. Compute block-wise (8×8 grid) absolute difference against a slow running-average background. Trigger when at least N blocks change for 2 consecutive samples. Report a **bounding box of changed blocks** (that is the box the user expected to see). Sensitivity slider maps to the threshold.
2. **Phone tier (person/face confirmation):** when the puck reports motion, the iPhone app (already has `VisionFaceDetector.swift`) runs Vision `VNDetectHumanRectanglesRequest` plus face rects on the snapshot, and only then sends the "Person detected" notification. This avoids false alarms from light changes.
3. Optional later: ESP-DL / esp-who human face detection on-device (the S3 can do about 5 fps at 240×240). Only attempt this after tiers 1 and 2 work; it costs flash and RAM.

### F7. Intercom audio quality (fixes C14). **Priority: P1**
- **"zzz" hum:** the PDM mic output has DC offset plus low-frequency hum, and the speaker amp shares the 5 V rail. In firmware, before sending mic PCM:
  - **DC-blocking high-pass filter** (one-pole, about 120 Hz): `y = x - x1 + 0.995*y1`.
  - A **noise gate** with about 10 ms attack and 150 ms release (kill the floor below about −50 dBFS).
  - **Half-duplex ducking:** while the speaker is playing intercom downlink audio, attenuate mic by 18 dB (prevents feedback and echo, since speaker and mic are millimetres apart).
- **Speaker-side "kr kr" crackle at stream start:** pre-fill the speaker ring to about 150 ms before enabling I2S output, and fade-in the first 20 ms. On underrun, output silence (zeros), not the last buffer.
- Keep the current call-time optimizations (MJPEG paused or slowed during calls, poll yielding, 100 ms TX chunks, RX jitter buffer).
- Optional: Opus or IMA-ADPCM compression (4:1) for TX/RX halves radio airtime and greatly reduces stutter. IMA-ADPCM is about 100 lines of C on each side and has no library dependency. **Recommended.**

### F8. Over-the-air updates. **Priority: P1 (big quality-of-life win)**
The partition table already has two OTA app slots, and the sketch is 1.84 MB of 3 MB.
- Add `POST /api/ota` (multipart or raw body) using `Update.h`, with a version check and rollback (`esp_ota_mark_app_valid_cancel_rollback()` after a healthy boot of 30 s with camera and AP up).
- In the app: Settings → "Update puck firmware". The iPhone app bundles the latest `.bin` from CI and uploads it over Wi-Fi.
- The owner then no longer needs a laptop and USB cable to update.
- Add CI to build the firmware `.bin` too (arduino-cli on the Linux runner) and attach it to the iOS app bundle.

### F9. Wi-Fi modes and security. **Priority: P2**
- AP password is hard-coded as `charm1234`. Let the user set the SSID and password from the app (store in NVS `Preferences`). Keep a factory reset by holding BOOT for 10 s at power-up.
- **STA mode (join home Wi-Fi)** with mDNS `charm.local`, plus AP fallback if STA fails for 20 s. This is what makes "monitor from anywhere on my home network" possible, and it is the base for future remote access.
- Add a simple **API token** (generated at first boot, shown once in the app, stored on the phone) required on control endpoints. The stream can stay open on AP mode.
- AP: choose a channel at boot by scanning for the least congested of 1/6/11; set `max_connection=4`.

### F10. Power and battery (owner explicitly cares). **Priority: P2**
Current: Wi-Fi modem sleep after 12 s idle, IR auto-off after 3 min idle, TX power drop. Add:
- **CPU frequency scaling:** 240 MHz while streaming or decoding MP3, **80–160 MHz when idle** (`setCpuFrequencyMhz`). Measure that the AP stays stable at 80 MHz; if not, use 160.
- **Camera standby when nobody is watching and sentry is off:** put the sensor in power-down (`PWDN` pin, if wired on DFR1154) or deinit the camera after 60 s with no viewer. Re-init takes about 300 ms on first view.
- **Sentry low-power duty cycle:** sample at 4 Hz QQVGA instead of streaming VGA.
- **Battery readiness:** reserve an ADC pin and a status field `batt_pct` / `batt_mv` / `charging` now (value `null` until hardware exists), so the app UI is ready for when a LiPo, charger and fuel gauge are added.
- Report a rough **power state** in status: `active`, `idle`, `standby`.

### F11. Code structure (do this incrementally, not all at once). **Priority: P2**
Split the 105 KB `.ino` into `.cpp/.h` pairs: `cam_producer`, `cam_capture`, `http_ctrl`, `http_stream`, `audio_spk`, `audio_mic`, `sentry`, `power`, `storage`, `status_json`, `wifi_mgr`. Arduino compiles every `.cpp` in the sketch folder. Move each block with no behaviour change, compile, flash, verify, then move the next. Do this **before** F1/F2 if you are confident; otherwise after.

### F12. Smaller items
- Serve SPA assets with `Cache-Control: public, max-age=31536000, immutable` for hashed files and `no-cache` for `index.html`, plus `ETag`. Friends' phones load instantly the second time.
- `max_uri_handlers = 62` is near the limit; check registration return codes and log failures.
- The doorbell chime uses `delay()`-free timing already. Keep it that way, and add a "ring tone volume" setting.
- Add a `/api/diag` endpoint returning heap, reset reason, uptime, task stack high-water marks, Wi-Fi RSSI or clients, and capture failure count. The app shows this under Settings → "Device health", and it is the **bug report payload** (see Section 7).

---

## 4. iOS app (native shell) plan

### 4.1 Strategic decision (make this call first and record it)
The owner's top complaint (C1) is that the UI feels static compared with Apple apps. The root cause is that **every screen is HTML inside a WKWebView**. Even perfectly tuned CSS cannot match native SwiftUI springs, the iOS 26 Liquid Glass material, and 120 Hz ProMotion gesture tracking.

**Recommended path (hybrid):**
- Keep the React SPA as the **universal UI** for friends' phones (served by the puck) and as the fallback.
- In the iOS app, rebuild the **three hero surfaces natively in SwiftUI** using iOS 26 APIs (`.glassEffect()`, `GlassEffectContainer`, `.buttonStyle(.glass)`, native `TabView` with the system Liquid Glass tab bar, `.sensoryFeedback`, spring animations, `matchedGeometryEffect` / `navigationTransition(.zoom)`):
  1. **Camera** (viewfinder from the existing native `MJPEGStreamClient`, shutter, mode pill, IR/EV/Timer controls)
  2. **Now Playing + Stage lyrics** (native `ScrollViewReader` lyric list with tap-to-seek, Apple Music style)
  3. **Intercom call screen** (CallKit-style full screen)
- Darkroom, Quran/Radio and settings can stay web for now, embedded in native tabs.
- Native code already exists for the stream, recorder, music vault and intercom, so this is mostly **view work**, not new plumbing.

If the decision is "stay web-only", then do Section 5.2 thoroughly. It gets about 70% of the feel.

> Use the owner's local reference repo `charm camera\swift-ios-skills-main\swift-ios-skills-main` for SwiftUI / Liquid Glass patterns. The Telegram-iOS zip in the same parent folder is reference-only for motion feel.

### 4.2 iOS fixes regardless of the decision
| ID | Task | Fixes |
|---|---|---|
| I1 | **Received-fps counter** in `MJPEGStreamClient`; publish it to the web UI header via the bridge. | C6 |
| I2 | **Video recorder timing:** stamp each frame with its **arrival time** (host clock) and write at variable frame rate. Never use a fixed fps that does not match reality. Encode H.264 High, 640×480, about 3 Mbps, keyframe every 1 s. Verify in-app playback uses `AVPlayerLayer` (native), **not** an HTML `<video>` re-decoding through the local HTTP server, since that is a likely cause of the "1 fps playback" (C8). | C8 |
| I3 | **Native video player sheet** for Darkroom playback: `AVPlayerViewController` or a custom SwiftUI player with the iOS Photos style bottom capsule scrubber (play/pause on the left, thin scrub track, mute on the right, frame-accurate seeking with `seek(to:toleranceBefore:.zero,toleranceAfter:.zero)` while dragging). Remove the 10 s skip buttons. | C8 |
| I4 | **Bug report button** (Settings → "Report a problem"): collects app version, puck `/api/diag`, last 200 app log lines, and a screenshot, zipped and shared via the share sheet. See Section 7. | Debuggability |
| I5 | **Intercom:** apply a matching high-pass (80 Hz) on the phone mic TX, use `AVAudioSession` `.voiceChat` mode (iOS echo cancellation), and add IMA-ADPCM if F7 adds it. | C14 |
| I6 | **Doorbell to call screen:** verify cold-start and warm-start deep links open the call UI within 1 s. Consider **CallKit** (`CXProvider`) so the doorbell rings like a real phone call on the Lock Screen and the Watch. This is the hero "wow" feature. | C15 |
| I7 | **Sentry phone tier:** when puck motion events arrive (F5/F6), run Vision human/face detection on the snapshot, then notify with a thumbnail attachment. | C16 |
| I8 | **Music vault:** confirm the startup repair pass fixed durations (screenshot shows 7:46 to 9:43 for tracks that should be about 4 min) and covers. Add a one-time "Re-scan library" action in the track options. | C10 |
| I9 | **Background behaviour:** when the app goes to the background during music-to-puck streaming, keep the relay alive with the `audio` background mode, or stop cleanly and tell the user. No silent failures. | Reliability |
| I10 | **Battery UI hooks:** show the puck battery in the header when `batt_pct` is not null (F10). | Future |

### 4.3 Apple Watch
- Keep the scope small and solid: **ring notification → Answer / Decline**, **push-to-talk button** (Action Button on Ultra via App Intents), **last snapshot** view, **arm/disarm sentry**, and a complication that shows online/offline status.
- Must work on all watch sizes (use relative layout, no fixed points).
- Follow `docs/APPLE_WATCH_COMPANION_PLAN.md`. Ensure the CI build does not produce duplicate outputs (a previous "Multiple commands produce ... CHARM-S3 Watch" error was fixed. Do not re-add resources to two targets).

---

## 5. Web app (React SPA) plan

The SPA runs in three places: the iOS app WebView, any phone browser at `http://192.168.4.1`, and the laptop. It must look and feel the same in all of them.

### 5.1 Architecture clean-up (do first; it makes everything else cheaper)
1. **Code-split** heavy tabs with `React.lazy`: Stage (141 KB source), Quran/Radio, Darkroom. The puck serves the SPA over a weak AP link, so first paint must load only the shell and Camera. Target **initial JS of 120 KB gzipped or less**, with lazy chunks loaded on tab open.
2. **Break up the mega-components**: `NovaKaraokeStage.tsx` should become `stage/StageShell`, `stage/LyricList`, `stage/themes/*` (one file per theme with a shared theme interface: `{id, name, background: ReactNode, lyricStyle, accent}`). Do the same for `ViewfinderTab.tsx` (viewfinder, controls row, mode pill, settings sheet) and `NovaMusicPanel.tsx`.
3. **One design-token file** (`src/design/tokens.css`): radii, spacing scale (4/8/12/16/20/24/32), type scale (13/15/17/20/28/34 like iOS), hit target minimum 44 px, glass material tokens, motion durations and easings. Delete one-off magic numbers.
4. **One set of primitives**, used everywhere: `GlassSurface`, `GlassButton`, `GlassChip`, `Segmented`, `Slider`, `Sheet`, `ListRow`, `IconButton`. All press feedback, haptics and glass rendering live here, so the "bottom pill feel" automatically applies to every pill in the app (this addresses C1, C2 and C13 at once).
5. **Single data source:** move status polling into one store (Zustand or a small context plus `useSyncExternalStore`) fed by SSE (F5) with polling fallback. Components subscribe to slices, which stops re-render storms during streaming.
6. **Remove dead features and code paths** that were superseded (old Telegram dock variants, unused theme experiments, duplicate scrubbers). Measure the bundle before and after with `vite build --mode production` and a visualizer.

### 5.2 Feel and motion (C1, C2, C13)
Research-backed rules (Apple HIG + iOS 26 Liquid Glass):
- **Real glass, not shading (C2):** glass = **low-opacity light fill** + **backdrop blur with saturation** + **1 px inner highlight on top edge** + **subtle outer hairline**. For example:
  `background: rgba(255,255,255,0.08); backdrop-filter: blur(24px) saturate(180%); border: 0.5px solid rgba(255,255,255,0.18); box-shadow: inset 0 1px 0 rgba(255,255,255,0.25), 0 8px 24px rgba(0,0,0,0.25);`
  **Remove** dark gradient overlays and heavy inner shadows. Those read as "shaded". Glass only works when there is colourful content behind it, so let the album art / camera feed / ambient gradient show through.
  Static `backdrop-filter` is fine; **never animate blur values** (that was a stutter source).
- **Press feedback (the "bottom pill" feel) everywhere:** on pointer-down, immediately scale to 0.96 and brighten fill (+6% white); on release, spring back (`stiffness ~400, damping ~28`). Run this from a pointerdown listener, not `:active` alone (iOS delays `:active`). Pair it with a **light haptic** via the native bridge.
- **"Tap to expand" (icon grows then opens a panel):** use a **FLIP / shared-element transition**: measure the button rect, animate a glass surface from that rect to the sheet rect with a spring, and cross-fade the contents. Use the View Transitions API where WebKit supports it (Safari 18+ supports same-document view transitions), else FLIP with `transform` only.
- **Use a spring library**: `motion` (Framer Motion's successor, tree-shakable) for gestures and springs. Drag, swipe-to-dismiss, rubber-banding and velocity-based flicks are what make it feel "alive". CSS transitions with fixed durations feel static.
- **Animate only `transform` and `opacity`.** Promote moving layers with `will-change: transform` while animating, and remove it afterwards.
- **Hit targets at least 44×44 px.** Sliders: track 6 px tall, thumb 28 px, touch area 44 px tall. Apply this to the volume, scrubber, IR and EV sliders (C13).
- **Respect `prefers-reduced-motion`.**
- **Scroll under the dock correctly:** every scroll container gets `padding-bottom: calc(dockHeight + env(safe-area-inset-bottom) + 16px)` (C10).
- **Kill engineering text (C9):** no sample rates, profile counts, dB readouts, codec names or "3MP" badges in primary UI. Move details to an "Info" row inside settings. Section headers in Title Case, short ("Sound", not "SMART ESP32 SPEAKER EQ (18 PROFILES)").

### 5.3 Screen-by-screen tasks

**Camera (C3, C4, C7, C17, C18)**
- Layout: the viewfinder card **fills the space from the header to the dock** (flex column; the controls cluster docks to the card's bottom; no dead space). The 4:3 feed is centred with blurred-feed fill behind it (like iOS when the aspect does not match).
- Stream failure: never show the browser's broken-image icon or alt text. Use a custom state: a soft blurred last frame plus a "Reconnecting…" glass pill with a spinner, auto-retry with backoff (0.5 s, 1 s, 2 s, max 5 s).
- Controls row: EV / Timer / IR / Note become **one horizontal glass control strip**; tapping one expands an inline slider in place (shared-element expand), like the iOS Camera's exposure dial. Mode switcher (RAW / HDR+ / NVG and VIDEO / PHOTO) is a **swipeable horizontal mode carousel** under the shutter, like the iPhone camera.
- IR slider flicker (C7): **throttle** IR updates to one request every 120 ms (send the latest value on release), and update the UI optimistically. Firmware side: change PWM duty only (`ledcWrite`), never reconfigure the sensor on IR change.
- Shutter: on press, instant white flash overlay plus haptic plus thumbnail fly-to-gallery animation. Show progress if a Full 3 MP capture takes >300 ms; on failure show "Couldn't take photo, try again" (from F2).
- Demo state (C18): the "Launch Demo" button must be a fully opaque, high-contrast primary button.

**Darkroom**
- Use the native player (I3) inside the iOS app; in browsers use a custom Photos-style capsule scrubber over `<video>`.
- Film looks: a horizontal snapping carousel of **live thumbnails** of the current photo with each look applied (rendered once to small canvases), with the name under each. Remove "All 9 Looks" duplication.
- Edit sliders: iOS Photos style. Icon dial row, single big slider for the selected parameter, double-tap to reset.
- Fix low-contrast labels (Exposure / Contrast labels are nearly invisible).

**Audio / Music (C9, C10, C11)**
- Top: segmented "Music | Voice Notes". Output picker becomes a single AirPlay-style **route button** (iPhone / Puck) in the Now Playing card, not a full-width row.
- **Now Playing card:** large cover art (with dominant-colour ambient background), title and artist (if the artist is missing, show the album, else hide the line; never show "—"), Apple Music style scrubber and volume, transport buttons at least 44 px. The waveform visualizer is optional, collapsed by default, with **no text overlay**.
- EQ / Visualizer / Lyrics: icon buttons that open **opaque bottom sheets** (`rgba(16,18,28,0.96)` + blur, grabber, detent at 50%/90%, large "Done"). Sheets must cover and block the content behind them (C11).
- Track rows: cover (44 px), title, artist, duration, and **one** `⋯` menu. Drag handle appears only in "Edit" mode (like Apple Music). Remove the 5 inline icons.
- Mini-player: when scrolled away, a glass mini-player sits above the dock; tap expands to Now Playing / Stage with a shared-element cover animation.
- Intercom entry: a phone icon in the header, not a full-width row in Audio.

**Stage (C12): the owner's favourite feature, so give it the most polish**
- Before play, show the **real duration** from metadata (not 0:00). Pre-load the duration when the track is selected.
- Toolbar: collapse the 6 pills into **cover art + title on the left, and two buttons on the right** (Themes, `⋯` for lyric offset / hide UI / fullscreen / sing mode). Auto-hide chrome after 3 s of no touch; tap to show.
- **Lyric list:** native-feeling vertical list. The active line is large and fully lit, others are dimmed and slightly smaller. Spring-scroll to keep the active line at 35% from the top. **Tap any line to seek there** (owner request). User scrolling pauses auto-follow for 4 s, with a "Back to live" pill.
- Per-word fill uses `background-clip:text` with a transform-animated gradient, not per-letter DOM updates.
- Themes: keep the existing 20, make every theme a self-contained module, and add a theme picker as a **horizontal card carousel with live mini previews**. New theme ideas that are known viral styles: *Apple Music Ambient* (blurred, slowly morphing cover colours), *Spotify Canvas-style* looping cover zoom, *CRT Terminal*, *Vinyl Spin* (rotating record with tonearm), *Neon Tokyo rain*, *Polaroid stack*, *Glitch VHS*, *Starfield / Hyperspace*, *Waveform River* (the lyric line rides a live waveform), *Big Type Kinetic* (Apple keynote style huge words), *Handwritten*, *Pixel 8-bit*, *Liquid Chrome* blobs, *Minimal Light (paper)*. Use Canvas2D or WebGL for particles and **cap at 60 fps with an offscreen canvas** where possible. Every theme must hold 60 fps on an iPhone 12-class device.
- **Sound-reactive mode:** themes can subscribe to a live audio level (from the playing track's analyser, or the puck mic) and pulse.
- **Karaoke "Sing" mode:** vocal reduction toggle (simple mid/side centre-channel cancel on stereo sources; label it "Reduce vocals"), mic monitoring through the puck speaker, and pitch-free score (just energy timing) for fun.

**Quran / Radio**
- Keep, but visually align with the new primitives. Use a verified Uthmani text source; never hand-edit Quran text.
- Radio: station cards with logo, now-playing title, glass mini-player.

**Header / global**
- Header: logo, device name, a status dot ("Live" green / "Reconnecting" amber / "Offline" grey), received fps shown small. Settings button opens a sheet: Device health, Wi-Fi setup (F9), firmware update (F8), storage, report a problem (I4).
- Dock: keep the existing pill (the owner loves it). Slightly more translucent, as requested earlier.

---

## 6. Product focus (recommendation for the owner, explain simply)

The device is strongest as a **"smart doorbell / room cam you can wear on a magnet"**: camera + **intercom** + **sentry**. Music/Stage is the fun showcase. Quran/Radio are personal extras.

**Hero features to make bulletproof (in this order):**
1. Live view that never freezes, with fps shown honestly.
2. Doorbell press → rings phone and Watch like a call → two-way talk without stutter or hum.
3. Sentry that notices a person and sends a snapshot.
4. Photo / video that saves instantly and plays back smoothly.
5. Stage karaoke with smooth lyrics.

**Later ideas (do not start until the above pass the test list):**
- Sound Sentry (phone-side sound classification of baby cry, smoke alarm or glass break via the puck mic stream).
- Hold-still night shot (multi-frame merge on the phone).
- Leave-behind BLE alarm / find-my-puck chirp.
- Watch Action Button push-to-talk (partly in 4.3).
- Home Wi-Fi + remote access relay (needs F9 first).
- microSD (32 GB) auto-switch: when the card is present, save media on the puck and mirror to the phone.
- Hardware rev: LiPo + charger IC + fuel gauge + power switch, glass lens with IR-cut filter, second mic for echo cancellation.

---

## 7. How the owner reports bugs (build this into the app)

Owner workflow must be: **Settings → Report a problem → type one sentence → Share** (to the AI chat or a file).
The report contains: app build number, puck firmware version, `/api/diag` JSON, last 200 log lines from app and SPA (keep a ring buffer in JS and Swift), the current screen name, and an optional screenshot.
Until that exists, the owner sends screenshots plus a one-line description. Ask them for: which tab, what they tapped, what they expected, and whether the puck LED was blinking.

---

## 8. Execution order (phases)

Each phase ends with the full verify pipeline (Section 0.4). Do not mix phases in one commit.

| Phase | Scope | Items | Flash ESP? |
|---|---|---|---|
| **P1: Stability core** | Camera producer + multi-client stream, capture state machine, watchdog, diag endpoint, honest fps | F1, F2, F3 (watchdog part), F12 diag, I1 | Yes |
| **P2: Heap + events** | Static JSON buffers, SSE events, app store on events | F4, F5, web 5.1.5 | Yes |
| **P3: Design system** | Tokens, primitives, real glass, press springs, hit targets, kill engineering text, dock padding | 5.1.3, 5.1.4, 5.2 | Repack SPA only |
| **P4: Camera screen** | Layout fill, reconnect state, control strip, mode carousel, IR throttle, shutter feedback | 5.3 Camera | Repack SPA only |
| **P5: Audio + Stage** | Now Playing, sheets, track rows, mini-player, Stage toolbar, lyric list tap-to-seek, theme modules and carousel, new themes | 5.3 Audio, Stage, I8 | Repack SPA only |
| **P6: Video** | Recorder VFR timing, native player, Photos-style scrubber | I2, I3, 5.3 Darkroom | No |
| **P7: Intercom + Sentry** | HPF, gate, ducking, ADPCM, CallKit ring, sentry grayscale diff + Vision confirm | F6, F7, I5, I6, I7 | Yes |
| **P8: OTA + Wi-Fi** | OTA endpoint + app updater + CI firmware build, AP credentials, STA + mDNS, API token | F8, F9 | Yes (last USB flash) |
| **P9: Power** | CPU scaling, camera standby, sentry duty cycle, battery fields | F10 | Via OTA |
| **P10: Native hero screens** (if approved in 4.1) | SwiftUI Camera, Now Playing / Stage, Call screen with Liquid Glass | 4.1 | No |
| **P11: Code split + cleanup** | Lazy chunks, mega-component split, firmware file split, dead code removal | 5.1.1, 5.1.2, 5.1.6, F11 | Yes |
| **P12: Watch polish** | Answer/Decline, push-to-talk, complication, sentry toggle | 4.3 | No |

---

## 9. Owner test checklist (plain English, give this to the owner at the end)

1. **Live view:** open Camera and leave it for 5 minutes. It should never freeze. The fps number should be about 20–27.
2. **Two viewers:** open the camera on your phone **and** on a friend's phone browser at the same time. Both should move.
3. **Photo:** take 10 photos fast. None should get stuck, and the live view comes back each time.
4. **IR slider:** drag it slowly. No flicker.
5. **Video:** record 15 seconds of you waving, then play it in the app. It should be smooth and drag-to-scrub should work like the Photos app.
6. **Doorbell:** lock your phone and press the puck button. The phone and Watch should ring like a call. Answer it, talk for 2 minutes, and there should be no hum and no dropouts.
7. **Sentry:** arm it, walk in front of the camera, and stand still in front of it. You should get a notification with your picture.
8. **Music:** play a song to the puck speaker. There should be no crackle at the start, and drag-reorder in edit mode should work.
9. **Stage:** open Stage. The real song length should show before you press play. Tap a lyric line and the song jumps there. Switch through themes; they should stay smooth.
10. **Feel:** every button should shrink slightly and spring back with a tick when pressed, like the bottom bar.
11. **Glass:** cards should look like frosted glass with colour showing through, not dark grey boxes.
12. **Nothing hides under the bottom bar** on any screen.
13. **Update:** (after P8) update the puck firmware from the app without a cable.
14. **Report:** Settings → Report a problem produces a shareable file.

---

## 10. Known risks and guardrails
- **Swift has no local compiler.** Keep native edits small, compile via CI often, and read the CI log for exact errors.
- **The SPA must fit in the puck flash.** Check `puck_spa_assets.h` size after each phase (currently about 1.15 MB as a C array, about 214 KB gz). Keep gz under 600 KB; the 3 MB app slot also holds firmware (1.84 MB).
- **Single radio.** Every new network feature competes with video and audio. Prefer push over poll, small packets, and pausing video during calls.
- **Do not break USB / laptop mode** (`backend/app/main.py` + binary USB-CDC protocol `CHRM` packets). Producer changes in F1 must still feed `g_liveFbQueue` for USB mode.
- **Do not regress** what works today: the 27 fps stream, the continuous doorbell chime, the music relay on port 4020, synced lyrics from embedded ID3 tags, native Files import, and notification deep links.
