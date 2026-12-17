# CHARM-S3 Apple Watch Companion App — Extensive Architecture & Implementation Blueprint

> **Status:** Implemented (Phase 1 + Phase 2 + Direct Wi-Fi Fallback live in `ios_app/CHARMS3Watch/`, embedded inside the single `CHARM-S3.ipa`)  
> **Target Platform:** `watchOS 11+` / `watchOS 26` (Liquid Glass SwiftUI, Apple Watch Series 6+ / SE 2+ / Ultra)  
> **Distribution:** **Single `.ipa` bundle** — embedded inside `CHARM-S3.ipa` (`Payload/CHARM-S3.app/Watch/CHARM-S3-Watch.app`). No separate Watch install needed!

---

## 1. How Single-`.ipa` Installation Works (Sideloadly + Paired Apple Watch)

You do **NOT** need a separate build or a separate file for Apple Watch.

1. Xcode (`macos-26` GitHub Actions runner) compiles **two targets** from the same `ios_app/project.yml`:
   - `CHARM-S3` (iOS app, Bundle ID: `com.charms3.studio`)
   - `CHARM-S3-Watch` (watchOS app, Bundle ID: `com.charms3.studio.watchkitapp`)
2. Xcode embeds `CHARM-S3-Watch.app` automatically inside `CHARM-S3.app/Watch/` before packaging `CHARM-S3_Attempt_<N>.ipa`.
3. When you sideload that **one `.ipa`** onto your iPhone with **Sideloadly**:
   - Sideloadly signs both the iPhone binary and the embedded Watch binary using your Apple ID.
   - iOS automatically detects the bundled Watch app and installs it onto your paired Apple Watch via the **Apple Watch app** on your iPhone (appears automatically if *Automatic App Install* is enabled, or via one tap under *Available Apps*).

### Important Free Apple ID / Sideloadly Caveats (Know Before Building)
| Constraint | Free Apple ID (Sideloadly) | Paid Apple Developer (\$99/yr) |
|---|---|---|
| **Active App IDs Limit** | **3 total** per 7 days (iPhone + Watch = **2 of 3** slots used; adding a Watch Widget/Complication extension uses the **3rd slot**) | Unlimited |
| **App Expiration** | Re-sign every **7 days** (Sideloadly auto-refresh over Wi-Fi handles both iPhone + Watch together) | 1 year |
| **Push Notifications** | Local notifications forwarded from iPhone to Watch **work 100%** (no APNs entitlement required!) | Full APNs + Local |
| **Watch Connectivity (`WCSession`)** | Works **100%** on free Sideloadly signing | Works 100% |
| **Standalone Watch Wi-Fi (`192.168.4.1`)** | Works when Watch joins `CHARM-MAGPUCK` Wi-Fi directly (no iPhone required!) | Works 100% |

> **Recommendation for Free Sideloadly:** Ship **Phase 1 + Phase 2** (iPhone + Watch App = **2 App IDs**, leaving 1 App ID free for another sideloaded app!). Only add the **Phase 3 WidgetKit Complication extension** (3rd App ID) if you want a live watch-face complication and don't need that 3rd slot for other sideloaded apps.

---

## 2. System Architecture (Dual-Path: iPhone Relay + Direct ESP32 Wi-Fi)

```mermaid
flowchart LR
    W["Apple Watch App<br/>(SwiftUI Liquid Glass + Digital Crown)"]
    I["iPhone CHARM-S3 App<br/>(CharmStudioRouter + Metal + Vision)"]
    E["ESP32-S3 MagPuck v2.3<br/>(OV3660 + MAX98357A + PDM Mic)"]

    W <-->|"Path A (Primary): WCSession<br/>BLE/Wi-Fi low-power (<50 ms)<br/>Commands, Thumbnails, State"| I
    I <-->|"Wi-Fi 192.168.4.1<br/>MJPEG + 3MP + Port 4020 Audio"| E
    W -.->|"Path B (Direct Fallback): HTTP<br/>When iPhone is away & Watch<br/>joins CHARM-MAGPUCK Wi-Fi"| E
```

### Why Path A (`WCSession` via iPhone) is Primary
- The iPhone already maintains the persistent MJPEG stream, runs **Apple Metal CoreImage** color grading + **Apple Vision Person/Face AI**, holds the Music/Quran/Photo vaults, and streams audio over port `4020`.
- Sending tiny commands (`snap`, `vol`, `sentry`, `play_pause`, `voice_note`) and downscaled `160×120` JPEG thumbnails (~4–6 KB each!) from iPhone → Watch uses **negligible Watch battery** and works instantaneously over Bluetooth/local Wi-Fi even if the iPhone is in your pocket!
- **Path B (Direct Watch → ESP32 HTTP):** If `WCSession.default.isReachable == false`, the Watch app checks `http://192.168.4.1/api/status` directly over Wi-Fi so you can still snap 3MP photos to ESP32 storage, arm Sentry, or trigger Makkah Radio straight from your wrist without your iPhone!

---

## 3. Apple Watch UI & UX Design (4 Focused Liquid Glass Screens)

Inspired by **Apple Camera Remote**, **Bevel**, and **watchOS 26 Liquid Glass** (`TabView(.verticalPage)` or horizontal `TabView` pages — zero tiny text, zero cramped sliders, everything reachable with 1 thumb or the **Digital Crown**):

### Screen 1: Remote Viewfinder & Shutter (Home Screen)
- **Full-bleed live preview** (`160×120` graded frame refreshed at ~2–3 FPS while Watch screen is awake — automatically pauses the instant you lower your wrist to save battery!).
- **Top-left pill:** Live green dot (`Live` / `Demo` / `Offline`).
- **Top-right button:** `3s` timer toggle (with Watch haptic countdown ticks `3... 2... 1... SNAP!`).
- **Bottom-center large concentric shutter button:**
  - Single tap: **3MP Photo Snap** (plays subtle `WKInterfaceDevice.current().play(.click)` + flashes white border + briefly shows thumbnail preview!).
  - Long-press (or corner mode toggle): **Video Record Start/Stop** (glows pulsing red with elapsed timer `0:14`).
- **Digital Crown:** Smoothly cycles **Film Looks** (`Pixel HDR+`, `Gold '94`, `2002 CCD`, `Tri-X B&W`, `NVG P43`, `Thermal`) with tactile Crown detents (`digitalCrownRotation` + `.hapticFeedback`), showing a transient glass pill overlay for 1.2s!

### Screen 2: Sentry Guard & Wrist Alerts
- **Large Bevel-style circular status ring** in the center:
  - Armed (`Emerald / Cyan glow`) vs Disarmed (`Dim slate`) vs **Alert Triggered (`Pulsing Crimson`)**.
- **One-tap Big Pill:** `Arm Guard` / `Disarm` (syncs instantaneously to iPhone Apple Vision Sentry + ESP32 Sentry).
- **Live counters below ring:** `Detections today`, `Last event time` (e.g. `Person · 2m ago`), and `BLE Auto-Disarm` status.
- **Rich Intruder Wrist Notification (`UNNotificationCategory`):**
  - When iPhone's Apple Vision detects a person/face while Sentry is armed, the iPhone fires a **Local Notification** with the captured JPEG thumbnail attached (`UNNotificationAttachment`).
  - iOS automatically mirrors it to your Apple Watch with **tactile alert tap** + **intruder face thumbnail** + **3 wrist action buttons**:
    1. **Play Alarm** (triggers ESP32 SOS beep / chime!)
    2. **Disarm 15m** (snoozes Sentry)
    3. **Dismiss**

### Screen 3: Audio, Music & Quran Remote (Crown Volume!)
- **Now Playing glass card** (album art blur backdrop + track / Surah title + playing badge `ESP32` or `iPhone`).
- **Large transport row:** `Previous` · **`Play / Pause`** · `Next`.
- **Output switch pill:** Tap to toggle **`ESP32 Speaker`** ↔ **`iPhone Speaker`** right from your wrist!
- **Digital Crown = Smooth Hardware Volume Dial:** Turning the Digital Crown smoothly ramps ESP32 `MAX98357A` speaker volume (`0–100%`) with a clean vertical Apple-style pill gauge along the right screen edge (throttled to 120 ms packets so Wi-Fi stays snappy).
- **Quick Spiritual / Radio Row (scroll down):**
  - `Makkah Live` (one tap)
  - `Surah Al-Kahf` (Friday shortcut)
  - `Surah Al-Mulk` (Night shortcut)
  - `Stop All`

### Screen 4: Pocket Voice Note & Quick Hardware Tools
- **Big Red Mic Record Button:** Tap once to start/stop a **16 kHz Voice Note** on the ESP32 PDM mic (or iPhone mic if ESP32 is offline), with live elapsed timer + animated waveform ring.
- **Quick Hardware Toggles (2×2 glass tiles):**
  - **IR Night Light** (`Off` / `50%` / `100%`)
  - **Shutter Click Sound** (`On` / `Mute`)
  - **SOS Alarm Beacon** (hold 1.5s to fire ESP32 SOS tone + snap)
  - **ESP32 Health Pill** (battery/temp `48°C` + Wi-Fi AP/STA indicator)

---

## 4. `WatchConnectivity` (`WCSession`) Sync Protocol

### A. Real-Time Commands (Watch → iPhone via `sendMessage`)
Every command returns an instant JSON reply dictionary so the Watch UI confirms with haptic feedback (`.success` / `.failure`):

| `cmd` | Payload | Action in `CharmStudioRouter` |
|---|---|---|
| `"snap"` | `{ "timer": 0 \| 3 }` | Triggers 3MP Hero Capture + PhotoKit save |
| `"video_toggle"` | `{}` | Starts or stops native H.264 MP4 recording |
| `"preset_set"` | `{ "preset": "kodak_94" }` | Updates `liveEdit["preset"]` live |
| `"sentry_toggle"` | `{ "enabled": true \| false }` | Arms/disarms Vision + ESP32 Sentry |
| `"sentry_alarm"` | `{}` | Fires ESP32 alert chime / SOS tone |
| `"speaker_toggle"` | `{}` | Play/pause active Music / Quran / Radio |
| `"speaker_next"` | `{ "delta": 1 \| -1 }` | Next / previous track in playlist |
| `"speaker_volume"` | `{ "volume": 0..100 }` | Sets ESP32 + iPhone volume |
| `"speaker_output"` | `{ "target": "esp" \| "iphone" }` | Switches active speaker output |
| `"quick_quran"` | `{ "surah": 18 \| 67 }` or `{ "radio": "makkah" }` | Starts Surah or Makkah Live on ESP32 |
| `"lecture_toggle"` | `{}` | Starts/stops Voice Note recording |
| `"ir_cycle"` | `{ "pwm": 0 \| 128 \| 255 }` | Adjusts 940 nm IR illuminator |
| `"thumb_req"` | `{}` | Returns latest `160×120` JPEG (`Data`, ~5 KB, quality `0.45`) |

### B. Passive State Sync (iPhone → Watch via `updateApplicationContext`)
Pushed automatically whenever state changes (throttled to max 1 update/sec — costs near-zero battery and keeps Watch instant on wake!):
```json
{
  "connected": true,
  "demo": false,
  "preset": "pixel_hdr",
  "video_active": false,
  "lecture_recording": false,
  "sentry_armed": true,
  "sentry_detections": 2,
  "sentry_last_reason": "Person detected",
  "spk_playing": true,
  "spk_title": "Surah Al-Kahf",
  "spk_target": "esp",
  "spk_volume": 78,
  "ir_pwm": 0,
  "chip_temp_c": 48.5,
  "photos_count": 14
}
```

### C. Intruder Wrist Alert Pipeline (Works Even When Watch Screen Is Asleep!)
1. iPhone `CharmStudioRouter` Vision AI triggers a Sentry capture and saves `sentry_<id>.jpg`.
2. New iPhone helper `SentryNotificationManager.swift` posts a `UNMutableNotificationContent`:
   - `title = "CHARM-S3 Guard Alert"`
   - `body = "Person detected • Tap for actions"`
   - `sound = .default`
   - `categoryIdentifier = "CHARM_SENTRY_ALERT"` (with `ALARM`, `DISARM_15M` actions)
   - `attachments = [UNNotificationAttachment(url: compressedThumbURL)]`
3. When your iPhone is locked/in your pocket, iOS **automatically delivers the rich photo notification straight to your Apple Watch** with zero Watch background polling!

---

## 5. Planned File Layout & XcodeGen (`project.yml`) Changes

### New Files to Add When Implementing
```text
v1.4/ios_app/
├── CHARMS3/
│   └── Services/
│       ├── WatchBridgeManager.swift         # iPhone-side WCSession delegate + command router to CharmStudioRouter
│       └── SentryNotificationManager.swift  # Rich UNUserNotificationCenter alerts with intruder JPEG attachment
└── CHARMS3Watch/
    ├── Resources/
    │   ├── Info.plist                       # WKApplication=true, WKCompanionAppBundleIdentifier=com.charms3.studio
    │   └── Assets.xcassets/AppIcon.appiconset/ (1024x1024 flat CHARM-S3 icon)
    ├── App/
    │   └── CHARMS3WatchApp.swift            # @main Watch SwiftUI entrypoint
    ├── Services/
    │   ├── WatchSessionClient.swift         # Watch-side WCSession + Direct 192.168.4.1 HTTP fallback
    │   └── WatchHaptics.swift               # Clean WKInterfaceDevice haptic helpers
    └── Views/
        ├── WatchRootTabView.swift           # 4-page swipeable Watch root view
        ├── WatchCameraView.swift            # Live thumbnail + concentric shutter + Crown Film Look dial
        ├── WatchSentryView.swift            # Bevel-style Guard ring + Arm/Disarm + status
        ├── WatchAudioView.swift             # Now Playing + Crown ESP32 volume + Makkah/Al-Kahf shortcuts
        └── WatchToolsView.swift             # Voice Note recorder + IR Light + SOS + Health
```

### Exact `ios_app/project.yml` Addition
```yaml
  CHARM-S3:
    # ... existing iOS target ...
    dependencies:
      - target: CHARM-S3-Watch
        embed: true

  CHARM-S3-Watch:
    type: application
    platform: watchOS
    deploymentTarget: "11.0"
    sources:
      - path: CHARMS3Watch
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.charms3.studio.watchkitapp
        PRODUCT_NAME: "CHARM-S3 Watch"
        INFOPLIST_KEY_CFBundleDisplayName: "CHARM-S3"
        INFOPLIST_KEY_WKApplication: true
        INFOPLIST_KEY_WKCompanionAppBundleIdentifier: com.charms3.studio
        SKIP_INSTALL: true
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
```

### GitHub Actions Workflow Note (`.github/workflows/build-ios-ipa.yml`)
- `macos-26` already includes **both** `iphoneos` AND `watchos` SDKs out of the box!
- Adding `-allowProvisioningUpdates` is NOT needed since we build unsigned (`CODE_SIGNING_ALLOWED=NO`) — `xcodebuild -scheme CHARM-S3 -sdk iphoneos` automatically compiles the dependent `CHARM-S3-Watch` target for `watchos` and embeds it inside `CHARM-S3.app/Watch/`!
- Add one verification line in the CI packaging step:
  ```bash
  test -d "$APP_PATH/Watch/CHARM-S3 Watch.app"
  ```
- Also add an optional `workflow_dispatch` input `include_watch: true/false` so you can always generate an iPhone-only `.ipa` (1 App ID) OR an iPhone+Watch `.ipa` (2 App IDs) anytime!

---

## 6. Power, Latency & Reliability Discipline

- **Zero Idle Drain on Watch:** Thumbnail polling (`thumb_req`) runs ONLY while `WatchCameraView` is active AND `scenePhase == .active`. The moment you drop your wrist, polling stops cleanly.
- **Crown Volume Debounce:** Digital Crown rotary events coalesce over `120 ms` windows so turning the Crown from 40% → 80% sends 3–4 smooth HTTP/WCSession packets instead of 60 spam calls.
- **No WebKit on Watch:** 100% pure native SwiftUI (watchOS has no `WKWebView`), giving instant launch (`< 0.3s`), tiny binary footprint (`~400 KB`), and authentic watchOS 26 Liquid Glass styling.
- **Graceful Disconnection:** If iPhone is unreachable and Watch is not on `CHARM-MAGPUCK` Wi-Fi, controls gracefully dim with a clean `"Open CHARM-S3 on iPhone"` status pill instead of hanging.

---

## 7. Phased Rollout Roadmap (When We Build It)

- **Phase 1 — Core Remote MVP (~1 session):**
  - Add `CHARM-S3-Watch` target to `project.yml` + `WatchBridgeManager.swift` + `WatchSessionClient.swift`.
  - Ship **Shutter + 3s Timer + Video Toggle + Sentry Arm/Disarm + Now Playing + Digital Crown ESP32 Volume**.
  - Verify single `.ipa` sideloads via Sideloadly and auto-appears on your Apple Watch.
- **Phase 2 — Live Viewfinder Thumbnail + Rich Intruder Wrist Alerts:**
  - Add `160×120` live graded thumbnail preview on Watch + Crown Film Look switcher.
  - Add `SentryNotificationManager.swift` on iPhone so Apple Vision person detections buzz your wrist with the intruder's photo and *Alarm / Disarm* buttons.
- **Phase 3 — Direct Wi-Fi Mode & Optional Watch Face Complications:**
  - Add direct `http://192.168.4.1` Watch-to-ESP32 HTTP fallback (zero iPhone needed).
  - Optional WidgetKit Watch Face complication (only if you have the 3rd free Apple ID slot available or a paid developer account).
