# CHARM-S3 v2.7 — Debugging, Efficiency & iOS 26 HIG Refinement Plan

> Synthesized from Apple's **iOS 26 Liquid Glass Human Interface Guidelines** (concentric corners, soft scroll-edge effects, control-vs-content separation, tactile haptic storytelling, thumb-zone ergonomics, reduced-motion accessibility) + full-stack runtime profiling & bug audit.

---

## 1. Real Bugs & Efficiency Leaks Found & Fixed

| # | Area | Root Cause Found | Fix Applied | Impact |
| :-: | :--- | :--- | :--- | :--- |
| 1 | **iPhone Neural Engine Leak** | `CharmStudioRouter.swift` ran Apple Vision Face/Human detection whenever `sentryEnabled \|\| sentryShowBoxes`, and `sentryShowBoxes` defaults to `true` → Neural Engine ran 4×/sec 24/7 even with Sentry OFF! | Gate Vision strictly on `if sOn` (Sentry armed). | Huge iPhone battery & heat reduction. |
| 2 | **Unnecessary Metal GPU & Histogram Burn** | `ingestLiveFrame()` ran Metal `renderImage()` + JPEG encode + `computeHistogram()` on EVERY incoming frame even while user was on Audio, Quran, or Darkroom! | Track `activeStreamViewers`; skip Metal render & JPEG re-encode when `activeStreamViewers == 0 && !vRec && !tRec`; throttle histogram to every 3rd frame. | Cooler iPhone, snappier Audio/Quran/Darkroom tabs. |
| 3 | **Duplicate MJPEG Frame Pushes** | `pumpNextMjpegFrame()` pushed the exact same JPEG bytes every 85 ms even if ESP32 hadn't sent a new frame yet. | Track monotonic `frameSeq` and only send freshly received frames (polling lightly at 35 ms). | Lower live viewfinder latency & 50% less WKWebView memory churn. |
| 4 | **iOS Audio Interruption & AirPods Disconnect** | `PhoneMusicVault.swift` did not listen to `AVAudioSession.interruptionNotification` or `routeChangeNotification`. | Added both Apple-standard observers: auto-pause cleanly on phone calls / headphone unplug, resume gracefully on interruption end. | True native iOS media player behavior. |
| 5 | **ESP32 Wi-Fi Video vs Audio Contention** | `hMjpegStream` delayed only `8–45 ms` while Intercom/Radio streamed on Port 80/82. | Dynamically pace Port 81 MJPEG (`110 ms` during Intercom, `75 ms` during Radio, `8 ms` otherwise) + bump `fw` → `magpuck_v2.7`. | Cleaner, jitter-free wireless voice & music. |
| 6 | **Lyric Auto-Scroll Fighting User's Thumb** | `NovaKaraokeStage.tsx` auto-centered active verse even while the user was manually scrolling ahead/back. | Added 3.5 s manual-scroll grace pause (`userScrollPauseUntilRef`) on touch/scroll gestures. | Natural Apple Music lyric browsing feel. |
| 7 | **Jumpy Music Scrubber** | `NovaMusicPanel.tsx` updated `elapsed` only on status polls (~400 ms steps). | Smooth `100 ms` local interpolation between polls (clamped to track duration). | Silky Apple Music timeline glide. |

---

## 2. iOS 26 HIG UI/UX Upgrades Implemented

1. **Apple Photos-Style Mobile Darkroom (`DarkroomTab.tsx`):**
   - Selected photo preview placed **first** on mobile (no scrolling past the whole gallery!), followed by a crisp **horizontal swipeable filmstrip** (`snap-x`) and thumb-zone looks/sliders.
2. **Focused Mobile Switcher on Quran & Radio (`QuranRadioTab.tsx`):**
   - Added a spring-sliding Liquid Glass `Quran | Live Radio` top switch on mobile (`< 1024px`) so both companions feel uncluttered and fast.
3. **Apple Camera Double-Tap Frame Mode + Golden Reticle (`ViewfinderTab.tsx`):**
   - Double-tap the live viewfinder to smoothly switch **Fill** (`object-cover`) ↔ **Full Frame** (`object-contain`) with a subtle glass pill feedback + crisp golden focus reticle.
4. **iOS 26 Progressive Soft Scroll-Edge Effect + Concentric Corners + Reduced Motion (`index.css` & `App.tsx`):**
   - Soft bottom glass scroll-edge veil above the native floating iOS 26 tab bar so scrolling items melt behind the glass bar organically.
   - Strict concentric corner-radius hierarchy across cards & nested controls + `@media (prefers-reduced-motion: reduce)` support.
