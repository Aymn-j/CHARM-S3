# CHARM-S3 v1.4: Master Plan v4 (Production Hardening)

**Audience:** the next AI engineer who will implement this plan end to end.
**Written:** 2026-12-25. Supersedes `MASTER_PLAN_V3_NEXT_PHASE.md` where they conflict. V3 is still useful background for the firmware architecture items (F1–F12).
**Goal:** turn a working beta into something that looks and behaves like a shipped consumer product. That means no visible glitches, no dead buttons, no "engineering" text, smooth 60–120 Hz interaction, honest status, graceful failure, and battery-aware firmware.

> [!IMPORTANT]
> Read Section 0 completely before you change anything. It contains rules from the owner that override your defaults.

---

## 0. Ground rules (non-negotiable)

### 0.1 Talking to the owner
- The owner is **not a software engineer**. Never tell them what code you changed: no file names, function names, symbols, endpoints or diffs in replies.
- Every reply has four parts: (1) a plain-English summary of what is better, (2) a **What to test** list in plain English, (3) the exact git push commands in a `cmd` block, (4) any links in a `bat` block, for example:
  ```bat
  https://github.com/Aymn-j/CHARM-S3/actions
  ```
- Keep replies short. The owner verifies at the end of a batch of phases, so work through phases in order and keep every phase buildable.

### 0.2 Environment
- Windows 11, **PowerShell 5.1**. Never use `&&` or `||`. Chain with `;` and check `$LASTEXITCODE`.
- Python: only `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.1\.venv\Scripts\python.exe`. Run inline scripts by piping a here-string (`@' ... '@ | & $py -`).
- **Never read or modify** the `v1.1`, `v1.2 UI revamp` or `v1.3` folders. The only thing you take from them is that Python interpreter.
- Root: `c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4`
- iOS builds run on GitHub Actions (`macos-26`, Xcode 26, XcodeGen). There is **no local Mac and no local Swift compiler**. The owner installs the `.ipa` with Sideloadly (free Apple ID).
- Deployment target is **iOS 17**, so every iOS 26 API (Liquid Glass and so on) must be gated with `#available(iOS 26.0, *)`. All glass helpers already live in `ios_app/CHARMS3/Views/LiquidGlassKit.swift`. Use them; don't call `.glassEffect` directly anywhere else.
- Swift language mode is 5.0. Do not introduce Swift 6 strict-concurrency-only syntax.

### 0.3 Hardware
- DFRobot DFR1154 (ESP32-S3, 8 MB OPI PSRAM, 16 MB flash, partition `app3M_fat9M_16MB` with **two OTA slots** and 9 MB FFat).
- Camera: **OV3660** (3 MP, 1/5", 1.4 µm pixels) behind a **160° f/2.0 fisheye lens**. That lens is why faces look wide up close.
- Audio: MSM261 PDM mic (16 kHz) and MAX98357A I2S amp. Night LEDs: **940 nm** on PWM. Status LED on GPIO 3. BOOT button is the doorbell/shutter.
- **No SD card yet.** Media lives on the phone. The firmware already has a `storage_mode` switch (`microsd` vs `ffat`); keep that path working for a future 32 GB card.
- The board shows up on **COM10** when plugged in. COM3 and COM4 are Bluetooth, not the board. Before any `arduino-cli` call: `$env:ARDUINO_DIRECTORIES_DATA = "D:\Arduino15"`.
- FQBN: `esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,USBMode=hwcdc,CDCOnBoot=cdc`
- The current firmware compiles at 1,843,410 bytes (58% of the slot). Keep it under 2.6 MB so OTA stays possible.

### 0.4 Verify after every phase (all of these must pass)
1. **Frontend:** `cd frontend; npx tsc --noEmit; npm run build` must report 0 errors.
2. **Sync web app:** delete the contents of `ios_app/CHARMS3/Resources/WebApp/`, then copy `frontend/dist/*` into it.
3. **Pack the puck's web app:** run `firmware/charm_magpuck_v2/pack_spa.py` with the venv Python. Keep the gzipped total under 600 KB.
4. **Firmware:** `arduino-cli compile` with the FQBN above, and `upload -p COM10` only if the board is present and firmware changed.
5. **Swift static audit:** there is no compiler, so run a Python lexer check over every `.swift` file:
   - balanced `(){}[]`, string interpolation and multi-line strings;
   - no `.glassEffect` / `GlassEffectContainer` / `.buttonStyle(.glass…)` outside `LiquidGlassKit.swift`;
   - every `X.shared.member` reference resolves to a declared `var`, `let` or `func` in that class;
   - every `.scaledToFill()` is followed within 2 lines by `.frame(`, or it will overflow the screen width (this bug already happened once);
   - no `.symbolEffect(.bounce, …isActive:)`, because bounce is discrete-only.

   A working version of this script is in the previous conversation; recreate it as `tools/swift_audit.py` and commit it.
6. **Type-correctness traps that have already broken CI:** `CIFilter.bumpDistortion().center` is a `CGPoint`, not `CIVector`. `temperatureAndTint().neutral` *is* a `CIVector`. Look up each CoreImage property's type before assigning.
7. `git status -s` shows only intended files.

---

## 1. Current state (as of this document)

### 1.1 Architecture
```mermaid
flowchart LR
  subgraph Puck["ESP32-S3 Puck (fw magpuck_v2.9)"]
    CAM["OV3660"] --> P81["Port 81 MJPEG"]
    P80["Port 80 REST + gz SPA"]
    P82["Port 82 mic WAV stream"]
    SPK["I2S speaker ring + minimp3"]
    BLE["BLE presence"]
  end
  subgraph Phone["iPhone app CHARMS3"]
    NAT["Native SwiftUI: Camera tab, Intercom, Stage, Video Player"]
    STORE["CharmNativeStore (MainActor hub)"]
    ROUTER["CharmStudioRouter (HTTP API on 127.0.0.1:4019)"]
    WV["WKWebView: Darkroom, Audio, Quran tabs"]
    RELAY["LAN audio relay :4020"]
    W["Watch app"]
  end
  NAT <--> STORE <--> ROUTER
  WV -->|"fetch /api/*"| ROUTER
  ROUTER --> P81
  ROUTER --> P80
  ROUTER --> P82
  RELAY --> SPK
  W <-->|"WatchConnectivity"| ROUTER
  Browser["Friend's browser"] --> P80
```

### 1.2 Already done (do not redo; regression-test instead)
| Area | Done |
|---|---|
| Native iOS | SwiftUI **Camera tab** (`NativeCameraView`), full-screen **Intercom** (`NativeIntercomView`), **Stage** lyrics with 12 themes (`NativeStageView`), **Video player** (`NativeVideoPlayerView`), all on the `LiquidGlassKit` helpers. The web app is still used for Darkroom, Audio and Quran, and opens native modals through the `charmNative` message handler. |
| Layout | Out-of-bounds layout fixed (backdrops moved into `.background` and clipped). Stage now paints edge to edge (uses a mask with zero radius at rest). The Hands-Free mic icon no longer jumps (static glass plus a separate tint overlay). |
| Camera | Zoom pill (1×/1.5×/2×/3×) plus pinch, 1–4× digital zoom stored in `liveEdit.zoom`. **Face Flatten** slider (`liveEdit.undistort`, negative bump distortion). IR slider throttled to 130 ms. |
| Stream | The MJPEG client parses `Content-Length`, trims DMA zero padding, ignores stale tasks and doesn't reconnect when a task is cancelled. Received fps is measured with a 1-second rolling window. |
| Photos | Firmware: 3 settle frames, longer flush delay, minimum JPEG quality 10 at 3 MP, a size sanity check, and 2 flush frames on restore. iOS: `PhonePhotoVault.isCorruptedCapture()` detects green stripes and bottom-half rainbow blocks, and `grabCaptureJpeg` retries once. |
| Intercom | iPhone side: `.default` mode on the loudspeaker, input gain set to 1.0, adaptive noise floor, 250 ms hold, speech AGC up to 16×, anti-alias filter, 0.9 s TX timeout, a generation guard, zero-padding of short words, RX AGC up to 4.2×, sample-accurate jitter cap, HTTP status check, and reconnects forever. Puck side: adaptive gate with 240 ms hold, AGC up to 56×, and a 2400-byte speaker start threshold. |
| Audio | Background playback for both the iPhone speaker and the puck speaker (a silent keep-alive player plus Now Playing info), lock-screen next/previous, the seek bar holds its position, foreground socket recovery, and a broken-cover healer. |
| Notifications | Cold and warm doorbell tap-to-answer opens the native intercom directly. |

> [!WARNING]
> **Behaviour change to verify first:** `PhonePhotoVault.defaultEdit` has `"undistort": 45`. Before the last pass, undistort did nothing on iOS. It now applies a real anti-fisheye warp to every live frame and every saved photo. Check that 45 looks natural; if faces look pinched, lower the default to about 20–25 and migrate stored live edits once.

---

## 2. Remaining defects (verified by audit, ordered by user impact)

Line numbers are approximate; files have changed since the audit. Search by symbol.

### 2.1 P0: broken features the user will notice
| # | Bug | Where | Fix |
|---|---|---|---|
| D1 | All 6 Sunnah shortcut buttons show **blank labels** on iOS | `CharmStudioRouter` `/api/quran/catalog` emits `title`/`tag`; `QuranRadioTab.tsx` reads `label`/`badge` | Emit `label` and `badge` (keep the old keys too). |
| D2 | Quran **ayah sync, auto-follow, tap-to-seek and habit logging are dead** on iOS | `buildQuranLyricsPayload` has no `quran_meta`; `fetchSurahVersesPayload` returns `surah` instead of `number` | Add `"quran_meta": ["surah", "name_simple", "reciter"]` and add `"number": surah`. |
| D3 | Quran and radio play on **both** the puck and the iPhone at once | `/api/quran/import` and `/api/radio/play` | Respect `PhoneMusicVault.currentOutputTarget()`: play on the puck only if the target is `esp` and the puck has internet (`wifi_sta`), otherwise on the iPhone only. |
| D4 | **Dual sentry contention:** arming iOS Vision sentry also arms the puck's JPEG-size motion detector, which grabs the camera lock for 3 MP shots and **freezes the live feed** at the moment Vision needs frames | `/api/sentry` → `api.updateSentry(enabled:)`; firmware `pollStandaloneMotionSentry` | When the phone is streaming, send `{"enabled":true,"mode":"passive"}` so the puck only streams and reports. The puck takes over standalone capture only when no client has pulled frames for 10 s. |
| D5 | Sentry **sensitivity setting is ignored** | `VisionFaceDetector.detectPeople` takes no thresholds | Pass the thresholds per level (table in §4.3). |
| D6 | Sentry alert photo is of an **empty room** (it takes a slow 3 MP capture *after* detection) | `runVisionSentry` → `grabCaptureJpeg` | Save the triggering frame immediately and alert at once; fetch a 3 MP hero shot in the background and attach it to the event later. |
| D7 | **Lock-screen play/pause stops the puck** instead of resuming | `PhoneMusicVault.resumeFromRemote` calls `speaker_toggle` | Keep the last track id and position; resume with `/api/music/play` + `/api/speaker/seek`. |
| D8 | Sleep timer never stops puck playback | `PhoneMusicVault.setSleepTimer` / `speakerStatusJSON` | On expiry call the router's `/api/speaker/stop`. |
| D9 | Mic tap can be lost forever after a route change | `IntercomAudioEngine` | Already guarded, but there is still no microphone **permission request**. Call `AVAudioApplication.requestRecordPermission` (iOS 17+) before `start`, and show "Allow microphone in Settings" on denial. |
| D10 | `/api/intercom/start` ignores `IntercomAudioEngine.start()` returning false | Router | Return 503 with a human message; the native view then shows it as a toast. |
| D11 | Watch: 4 of 6 film looks do nothing; the video toggle sends `fps` instead of `target_fps` | `WatchSessionClient.swift` presets (`kodak_94`, `ccd_2002`, `trix_400`, `natural`); router `video_toggle` | Map them to `gold94`, `ccd2002`, `leica_mono`, `pixel_hdr`; apply full preset params; send `target_fps`. |
| D12 | Watch viewfinder is frozen or stale while the iPhone is on the native camera | `latestWatchThumbnailJPEG` reads `latestRenderedJpeg`, which only updates for WebView viewers | Keep a `latestNativeFrame: UIImage` updated in `ingestLiveFrame`; call `ensureMjpegRunning()` on `thumb_req`; render at `format.scale = 1`, keeping the aspect ratio. |
| D13 | Web Darkroom marks **every photo "Edited"** and fires a render on every tap | `DarkroomTab.tsx` `hasUnsavedChanges` compares the raw object with the merged one | Normalize both as `{...DEFAULT_EDIT, ...edit}` with sorted keys; clear `previewBlobUrl` when they're equal. |
| D14 | ZIP export downloads `{"ok":true}`; "Save GIF" downloads a JPEG | Router has no `/api/export/zip`; vault has no `live_gif` | Hide both on iOS (`ios_native`), or implement ZIP via a temporary directory + share sheet. |
| D15 | Gallery doesn't refresh while music is playing | `App.tsx` `refreshPhotos` skips when `fastPoll` | Remove that guard; gate only on `document.hidden`. |
| D16 | Photos from Watch / button / sentry don't appear in the native gallery thumbnail until a tab switch | `CharmNativeStore.refreshThumbFromVault` is only called on status | Post a `photosChanged` notification from `PhonePhotoVault.saveCapturedPhoto`; the store and the WebView (`__charmRefreshPhotos`) both listen. |

### 2.2 P1: robustness and correctness
| # | Issue | Fix |
|---|---|---|
| R1 | **Port 4020 LAN relay exposes the whole `/api/*`** (delete photos and so on) to anyone on the same Wi-Fi | Tag connections by listener; on 4020 allow only `GET /esp-stream/*`, everything else gets 403. |
| R2 | Local server: unlocked listener mutation, double foreground recovery can cancel a `.setup` listener and fall back to a random port | Guard with `stateLock`; treat `.setup`/`.waiting`/`.ready` as healthy; debounce recovery by 500 ms. |
| R3 | Local server: no idle timeout and no maximum request size; the chunked terminator check is naive; multipart `name=` matches inside `filename=` | 15 s idle timeout, 300 MB body cap (music imports), proper chunk parsing, regex `(?:^|[;\s])name="`. |
| R4 | HTTP Range: inverted or out-of-bounds ranges return 200 with the full body, and big MP4s are fully loaded into RAM | Return 416 with `Content-Range: bytes */N`; serve file ranges with a `FileHandle` seek. |
| R5 | ESP WAV transcode cache race serves a half-written WAV | Write to `*.tmp.<uuid>`, then an atomic `moveItem`; one lock per track id. |
| R6 | `VideoRecorder.stop()` can throw an ObjC exception on a failed writer; backgrounding during recording corrupts the file | Check `writer.status == .writing` before `markAsFinished`; on `.background` auto-stop and finalize the recording; reject a double start. |
| R7 | `buildStatusPayload` walks the photo, music and lecture folders on every poll, about once a second | Cache the storage totals; recompute on save/delete or every 30 s. |
| R8 | `habitsStatsJSON` allocates about 45 `DateFormatter`s per call (Watch polls every 1.5 s) | Use one static formatter. |
| R9 | `CharmAPIClient` encodes queries with `.urlQueryAllowed` (breaks on `&`, `=`, `+`); upload resource timeout is 25 s | Use `URLComponents` + `URLQueryItem`; give uploads their own session with a 120 s timeout. |
| R10 | ID3 parser ignores the extended-header and unsynchronisation flags; the cover-repair loop rescans coverless tracks on every launch | Honour flags `0x40`/`0x80`; persist a `cover_scanned` flag. |
| R11 | `deleteTrack` leaves the `esp24k_<tid>.wav` cache and the lyrics cache behind | Delete both. |
| R12 | Notification and Watch thumbnails render at 3× scale (about 1080 px) and stretch | `UIGraphicsImageRendererFormat.scale = 1`, keep aspect, centre-crop on the detected face. |
| R13 | `PhonePhotoVault` `raw_aligned` ignores rotate/aspect/frame, so the compare-split wipe is misaligned | Apply geometry only (rotate, undistort, zoom, aspect) for `raw_aligned`. |
| R14 | `phoneIsp.ts` (standalone browser) crops rotated portraits to 4:3 and uses preset ids that don't match the iOS ones | Swap the target aspect on 90/270 rotation; use one shared preset-id table across `phoneIsp.ts`, `FilmDial.tsx`, `PhonePhotoVault`, Watch. |
| R15 | Standalone (puck-served) mobile video/timelapse fails: looks up `#charm-live-img`, but mobile uses `#charm-live-img-mobile` | Query both. |
| R16 | Web IR and live-edit sliders fire duplicate un-debounced requests | Call only the debounced setter; debounce `pushLiveEdit` by 80 ms. |
| R17 | Web cover `<img>` tags have no `onError` fallback | Shared `CoverArt` component with gradient fallback; auto-clear `has_cover` in `libraryJSON()` when the file is missing. |
| R18 | Web volume, EQ, shuffle and repeat don't sync back from native Stage or Watch changes | Sync from `speaker.volume` and `speaker.eq_mode` when not dragging; after vault mutations call `CharmNativeStore.shared.refreshLibraryFromVault()`. |
| R19 | Web visualizer canvas runs at 3× DPR with `shadowBlur`, even under a native modal | Cap DPR at 2, drop `shadowBlur`, pause via `IntersectionObserver` plus a `window.__charmNativeModalOpen` flag set by Swift. |

### 2.3 Watch app (ship-quality items)
- **Install reality:** a free Apple ID through Sideloadly on Windows usually **cannot install the Watch companion**: the Watch UDID isn't provisioned and the companion bundle id gets rewritten. Document this in `README_SIDELOADLY.md`. Still make the build correct:
  - `PRODUCT_NAME: CHARMS3Watch` (no space);
  - `TARGETED_DEVICE_FAMILY: "4"`;
  - `WKCompanionAppBundleIdentifier = $(WK_COMPANION_BUNDLE_ID)`;
  - delete or fix the stale `ios_app/.github/workflows/build-ios-ipa.yml`, which still passes `-sdk iphoneos`;
  - add a CI step that asserts `Payload/CHARM-S3.app/Watch/*.app` exists.
- UI fixes:
  - top HUD respects the top safe area (≥ 28 pt under the clock); bottom padding 14–18 pt above the page dots;
  - camera thumbnail uses `.scaledToFit`;
  - `WatchAudioView` goes in a `ScrollView` with chips in a 2×2 grid;
  - Digital Crown uses `@FocusState`;
  - Fill Light goes in a `.fullScreenCover`.
- Add `session(_:didReceiveMessage:)` so the iPhone can push doorbell and sentry alerts with distinct haptics, and add a 6 s timeout on `busyShutter`.

---

## 3. Firmware work (puck)

The order matters. Each step must compile and flash cleanly before the next.

### FW1. Camera producer + multi-client stream (V3 F1). **P0**
The Port 81 handler calls `esp_camera_fb_get()` inside the httpd task, so **only one client gets frames** and sentry/fps are coupled to that client.
- One `camProducerTask` (core 1, priority 5) is the only caller of `fb_get` in live mode. It copies valid JPEGs into a 2-slot PSRAM double buffer with a sequence number, then returns the fb immediately.
- Each client gets its own sender (`httpd_req_async_handler_begin` on IDF 5.1+, or a small FreeRTOS task per socket, at most 3). A sender waits on an event group for a new sequence number and sends the newest slot; slow clients skip frames.
- Pace in the producer: 25 fps normally, 12 fps during intercom or radio, 4 fps for sentry-only with no viewers.
- `measuredFps` is computed only in the producer. Expose `fps_sensor`.
- The USB `g_liveFbQueue` path must keep working; the producer feeds it too.

### FW2. Capture state machine (V3 F2). **P0**
- A scope guard always restores preview settings and clears `g_camHoldForCmd`.
- 3.5 s hard timeout returns 503 `{"ok":false,"reason":"busy"}`.
- A capture queue of depth 1 (a second request waits up to 2 s).
- Report `last_capture_ms` and `capture_failures` in status.
- **Quick Shot mode:** `/api/capture?mode=quick` returns the latest producer slot with zero delay and no resolution switch. Make it the default for the Watch, sentry and timer bursts.

### FW3. Push events instead of polling (V3 F5). **P1**
`GET /api/events` as Server-Sent Events on port 80, pushing small deltas: button press, intercom ring, sentry trigger, playback position every 1 s while playing, temperature/battery every 30 s, capture done. The iOS router subscribes and only falls back to polling every 3 s if SSE drops. This makes the doorbell ring instantly and frees Wi-Fi airtime for the intercom.

### FW4. Heap hygiene (V3 F4). **P1**
Replace `String +=` JSON in `buildTelemetryJson` / `buildFullStatusJson` with ArduinoJson serialized into a static `char[2048]`. Read request bodies into fixed buffers with size caps (413 if too large). Expose `int_free_kb`, `int_min_free_kb`, `psram_free_kb`, `last_reset` (`esp_reset_reason()`) and `uptime_s`.

### FW5. Non-blocking loop + watchdog (V3 F3). **P1**
Convert every `delay()` in `loop()` and the pollers into `millis()` state machines. Move the BLE radar scan (2 s blocking inside a handler) to a background task that returns a cached result. Register the loop and the producer with the task watchdog (8 s).

### FW6. Intercom transport v2. **P1**
- **IMA-ADPCM (4:1)** both ways: about 100 lines of C on each side, no libraries. It halves airtime and is the single biggest range and stutter fix.
- Uplink becomes a **persistent chunked POST or a raw TCP socket on port 83**, replacing one POST every 100 ms. Each frame is `[u16 seq][u16 len][adpcm…]`; the puck drops out-of-order frames.
- Puck speaker: fade in the first 20 ms after priming; on underrun output zeros, never the last buffer.
- Half-duplex ducking is already done. Keep it.

### FW7. Sentry tier 1 on the puck (V3 F6). **P1**
Replace the JPEG-byte-size heuristic in `evaluateSentryMotion(size_t)`:
- every 250 ms, decode the producer's VGA JPEG at 1/8 scale (`jpg2rgb565` with scale) into an 80×60 luma grid;
- 8×8 block absolute difference against a slow running-average background;
- trigger on at least N changed blocks for 2 consecutive samples;
- report `motion_boxes` (changed-block bounds), and map sensitivity to N and the threshold.

The phone confirms persons with Vision (tier 2). In passive mode (D4) the puck only reports and never grabs the camera.

### FW8. OTA updates (V3 F8). **P1**
`POST /api/ota` (raw body) using `Update.h` with an SHA-256 check. Mark the app valid only after 30 s healthy (camera + AP up); otherwise roll back. Build the firmware `.bin` in CI on an Ubuntu runner with `arduino-cli` and bundle it into the iOS app as a resource. Settings → "Update puck" uploads it over Wi-Fi. After this phase USB is no longer required.

### FW9. Wi-Fi modes + security (V3 F9). **P2**
- User-set AP SSID and password stored in NVS (currently hard-coded `charm1234`); holding BOOT for 10 s at power-up factory-resets them.
- STA mode for the home network with mDNS `charm.local`; fall back to AP after 20 s. This is a prerequisite for Home Assistant (below).
- An API token generated at first boot, shown in the app once, required on mutating endpoints.
- AP channel auto-selection between 1, 6 and 11; at most 4 clients.

### FW10. Power (V3 F10). **P2**
- 240 MHz while streaming or decoding, 80–160 MHz when idle (verify the AP stays stable).
- Camera power-down after 60 s with no viewer and sentry off.
- Sentry duty cycle as in FW1.
- Placeholder battery fields `batt_pct`, `batt_mv`, `charging` (null until hardware exists).

### FW11. Home Assistant integration. **P2, after FW9**
MQTT discovery (`homeassistant/...` config topics):
- `camera` (MJPEG URL);
- `binary_sensor` doorbell and motion;
- `switch` sentry and IR;
- `number` IR brightness and volume;
- `sensor` temperature, RSSI and battery.

Broker settings are entered in the app. Disabled by default.

### FW12. Code structure (V3 F11). **P2, last**
Split the 105 KB `.ino` into `cam_producer`, `cam_capture`, `http_ctrl`, `http_stream`, `audio_spk`, `audio_mic`, `intercom`, `sentry`, `power`, `storage`, `status_json`, `wifi_mgr` `.cpp/.h` pairs. Do it one module at a time, compiling after each move, with no behaviour change.

---

## 4. iOS app work

### 4.1 Make every tab native (consistency = "not a hobby project")
The web views still look and feel different from the native Camera. Rebuild them in SwiftUI with the existing `CharmNativeStore`, `PhonePhotoVault` and `PhoneMusicVault` (the router stays as the API for the web/standalone build).

1. **Darkroom (native).**
   - `LazyVGrid` gallery: aspect-correct thumbnails, a video badge with duration, multi-select delete/share, and a zoom transition into the detail view (`matchedTransitionSource` + `.navigationTransition(.zoom)` on iOS 18+, cross-fade fallback).
   - Detail view: pinch/double-tap zoom, swipe between photos, swipe down to dismiss.
   - Edit panel like iOS Photos: a looks carousel with live 160 px thumbnails, then one big slider per parameter selected from an icon dial (Exposure, Contrast, Highlights, Shadows, Warmth, Saturation, Sharpness, Vignette, Face Flatten, Zoom/Crop, Rotate), double-tap to reset, and hold the image to see the original.
   - Save writes `edit` via `updatePhotoEdit`. Share uses `ShareLink`. Videos open `NativeVideoPlayerView`.
2. **Audio (native).**
   - Segmented `Music | Voice Notes`.
   - Now Playing card: big cover with dominant-colour background, title/artist (hide an empty artist), scrubber, transport, volume, and an AirPlay-style **route button** (iPhone / Puck).
   - Track list: cover, title, artist, duration and a `⋯` menu (Rename, Favourite, Move to playlist, Delete, Re-scan tags). Edit mode shows `.onMove` drag-to-reorder.
   - Import button uses `fileImporter` (folders + multiple files) and reuses the existing `importLocalFileURL` with a progress sheet.
   - EQ and visualizer each in a `.sheet` with detents.
   - Mini-player above the tab bar; tapping it opens `NativeStageView`.
   - Voice Notes: record (local or puck), list with duration, play on iPhone or puck, rename, delete.
3. **Quran & Radio (native).**
   - Surah list with search; reciter picker; Sunnah shortcuts.
   - Mushaf reader: Uthmani text from quran.com (never hand-edit), translation toggle, active-ayah highlight synced to playback, tap an ayah to seek.
   - Habits card (streak, today's progress ring).
   - Radio: station cards with favourites and add custom.
   - Respects the output target (D3).
4. **Settings (native, from the header button on every tab).**
   - Device health (fps, RSSI, temperature, free heap, last reset, uptime, firmware version).
   - Wi-Fi setup (FW9), Update puck (FW8), Storage, Intercom button mode, Chime, Demo mode.
   - **Report a problem** (§4.6), About.
5. After this, the WKWebView is only used when the app has to show the puck's own UI. Keep the web app fully working for browsers.

### 4.2 Camera polish
- Shutter: instant flash plus haptic plus the thumbnail flying to the gallery. Use Quick Shot (FW2) by default, with a "3 MP" toggle in Settings. Show a progress ring if a 3 MP capture takes longer than 300 ms.
- Long-press the shutter for a burst (Quick Shot at 4 fps).
- Tap to set the exposure point (sends an AE window to the puck if supported, otherwise brightens the region in post).
- Orientation lock and rotation setting for wall-mounted pucks (`liveEdit.rotate`), also applied to Vision (§4.3).
- Reconnect state: blurred last frame plus a "Reconnecting…" pill, backoff 0.5 → 5 s.
- Battery chip in the header when `batt_pct` is not null.

### 4.3 Sentry v2 (phone tier)
- Stage 1: a 64×48 luma difference inside `ingestLiveFrame`, no `Task` per frame. When the scene is static, run Vision every 2 s; on motion, every 0.25–0.35 s.
- Low-light pre-pass when mean luma < 0.28 or IR is on: `CIColorControls` + gamma, monochrome.
- `VNDetectHumanRectanglesRequest` with `upperBodyOnly = false`, plus face rectangles. Orientation comes from `liveEdit.rotate`. The zone test uses rectangle intersection with the same zone rect the UI draws.

| Sensitivity | Face min conf | Human min conf | Min box area | Confirm frames |
|---|---|---|---|---|
| High | 0.35 | 0.38 | 0.008 | 1 |
| Balanced | 0.50 | 0.55 | 0.015 | 2 |
| Low | 0.68 | 0.72 | 0.030 | 3 |

- On trigger:
  - save the trigger frame plus a 240×240 face/body crop;
  - send a Time-Sensitive notification with the crop attached;
  - chime on the puck if enabled;
  - push the boxes to `CharmNativeStore` immediately;
  - keep event history with thumbnails.
- When the app goes to the background, hand sentry to the puck (FW7 standalone) and say so in the UI ("Puck is guarding").
- Optional **Sound Sentry**: when the intercom is idle, pull the port 82 mic stream through `SNClassifySoundRequest` (knock, glass, speech, alarm) and trigger a snapshot plus an alert.

### 4.4 Intercom v2 (product-grade calling)
- **CallKit** (`CXProvider`) for the doorbell, so it rings like a real call on the lock screen and Watch, with Answer/Decline. Requires the `voip` background mode and a fallback to local notifications. Without push (free Apple ID) only foreground and background polling can trigger it; document that.
- Watch Action Button / App Intent for push-to-talk.
- Show the live video frame (low fps) behind the call UI when bandwidth allows; at 4 fps during a call, video pauses automatically on weak RSSI.
- Adopt ADPCM and the stream transport from FW6 on the iPhone side.

### 4.5 Reliability layer
- One `os.Logger` subsystem; a ring buffer of the last 500 lines in memory, flushed to disk on crash/background.
- `MetricKit` subscriber for hangs and crashes.
- Every network call has a timeout and a user-visible failure state. No silent `try?` on user-initiated actions; show a toast with a plain-English reason.
- Debounce every slider that hits the network (80–130 ms) and update the UI optimistically.
- Persist the last known status and thumbnails so cold launch shows content instantly.

### 4.6 Report a problem
Settings → Report a problem → one text field → Share. It builds a zip of: app version/build, puck `/api/diag` JSON (FW4), the last 500 log lines, the current screen, and an optional screenshot. This replaces screenshots-in-chat as the owner's bug-report path.

### 4.7 Design system rules (apply everywhere)
- Use only the `LiquidGlassKit` helpers, with one `CharmGlassContainer` per control cluster.
- Hit targets at least 44 pt. Slider touch height 44 pt with a 6 → 11 pt track while dragging (already in `CharmGlassSlider`).
- Type scale: 13/15/17/20/28/34. **No engineering text** in the primary UI: no sample rates, codec names, profile counts, "3MP" or dB readouts. Put details in Settings → Device health.
- Motion: springs (`.spring(duration: 0.22–0.35, bounce: 0.2–0.3)`); respect `accessibilityReduceMotion` and Reduce Transparency.
- Every `.scaledToFill()` image gets an explicit `.frame` + `.clipped()`; backdrops go in `.background { … .ignoresSafeArea() }`, never as a ZStack sibling that sets layout width.
- Dark-first palette with one accent (`#60B8FF`). Paper/light themes only inside Stage.

---

## 5. Web app (browser / standalone) work
The web app stays as the universal UI for friends' phones served by the puck.
1. Fix D13–D15 and R14–R19.
2. Code-split Stage, Quran and Darkroom with `React.lazy`; initial JS ≤ 120 KB gz.
3. Split the mega components (`NovaKaraokeStage.tsx` 141 KB, `ViewfinderTab.tsx` 92 KB, `NovaMusicPanel.tsx` 81 KB, `QuranRadioTab.tsx` 75 KB) into folders of small files.
4. One design-token CSS file plus primitives (`GlassSurface`, `GlassButton`, `Segmented`, `Slider`, `Sheet`, `ListRow`) with pointer-down press springs and haptics.
5. Mobile viewfinder defaults to `object-contain` with a visible Fit/Fill toggle; sentry boxes are positioned relative to the rendered image rect.
6. Fix the dead CSS selectors (`.nv-track-row` → `.nv-track-item`, `.nv-chip` → `.nv-eq-chip`) and the camera tab `!important` padding override.
7. Serve hashed assets with `Cache-Control: immutable` from the puck (V3 F12).

---

## 6. Execution order

| Phase | Scope | Items | Flash? |
|---|---|---|---|
| **A: Broken features** | Quran labels/sync/dual audio, sentry contention + sensitivity + trigger frame, lock-screen resume, sleep timer, mic permission, intercom start errors, Watch presets/thumb, Darkroom web bugs, gallery refresh | D1–D16 | Yes (D4 passive mode) |
| **B: Robustness** | Relay lockdown, server hardening, ranges, transcode race, video recorder, status caching, formatters, API client, ID3, cleanup, thumbnails | R1–R13 | No |
| **C: Firmware core** | Producer + multi-client, capture state machine + Quick Shot, SSE events, heap, watchdog | FW1–FW5 | Yes |
| **D: Intercom v2** | ADPCM + stream transport (both sides), speaker fade-in, CallKit | FW6, §4.4 | Yes |
| **E: Sentry v2** | Puck tier-1 grid motion, phone 2-stage pipeline, background handoff, Sound Sentry | FW7, §4.3 | Yes |
| **F: Native everywhere** | Native Darkroom, Audio, Quran, Settings, Report a problem, reliability layer | §4.1, §4.5, §4.6 | No |
| **G: Camera polish** | Quick Shot default, burst, tap exposure, rotation, battery chip | §4.2 | No |
| **H: OTA + Wi-Fi** | OTA + CI firmware build + in-app updater, NVS credentials, STA + mDNS, token | FW8, FW9 | Last USB flash |
| **I: Power + Home Assistant** | CPU scaling, camera standby, MQTT discovery | FW10, FW11 | Via OTA |
| **J: Web + Watch** | Web items (§5), Watch build + UI (§2.3) | §5, §2.3 | Repack SPA |
| **K: Cleanup** | Firmware file split, dead code removal, bundle size | FW12 | Via OTA |

---

## 7. Acceptance checklist (give this to the owner in plain English at the end)
1. Leave the camera open 10 minutes: it never freezes, and the speed reads about 20–27 fps.
2. Open the camera on the phone and on a friend's browser at the same time: both move.
3. Take 15 photos quickly, including 3 MP mode: none glitch, none get stuck.
4. Pinch zoom and the Face Flatten slider are smooth, and faces look natural.
5. Record 20 s of video: playback is smooth, scrubbing works, Back and swipe-down close it.
6. Lock the phone and press the puck button: it rings like a call on phone and Watch; answer it and talk from 2 m away from both devices for 2 minutes with no dropouts or hum.
7. Arm sentry, walk in, stand still: a notification with your face arrives within 2 seconds and the live feed never freezes.
8. Play music to the puck, lock the phone, use the lock-screen pause, play and next: all work; the sleep timer stops the puck.
9. Quran: shortcut buttons have names, the active ayah highlights and follows, tapping an ayah seeks.
10. Darkroom: opening a photo doesn't say "Edited"; Save works; nothing shows a broken image.
11. Settings → Update puck works without a cable (after phase H).
12. Settings → Report a problem produces a shareable file.
13. Every screen looks and moves like the Camera tab: glass, springs, no tiny text, nothing hidden under the tab bar.

---

## 8. Guardrails
- **Never regress:** native camera layout bounds, Stage edge fill, intercom icon stability, background audio, seek hold, photo corruption guard, MJPEG Content-Length parsing, cold-launch doorbell answer, synced lyrics from embedded ID3, native Files import.
- Single 2.4 GHz radio: prefer push over poll, small packets, and lower video fps during calls.
- Keep USB/laptop mode (`backend/app/main.py` + the `CHRM` USB packets) working through FW1.
- The puck SPA must fit in flash; firmware must stay OTA-capable (≤ 2.6 MB).
- Swift edits are compiled only by CI: keep each phase's Swift changes reviewable, run the static audit, and read the CI error box carefully when it fails.
