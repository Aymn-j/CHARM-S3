# CHARM-S3 v3.0 — Phased UI & Interaction Master Plan

> Diagnosed directly from live iPhone iOS 26 screenshots (`media_1797582810588_4f72bec2.jpg` & `media_1797582814122_5fb21fda.jpg`) and Apple WWDC 2025 Liquid Glass HIG specifications.
> Executed **one phase at a time** — verified cleanly on real iPhone before moving to the next phase.

---

## Phase 1 — Authentic Apple iOS 26 Clear Liquid Glass & Real Apple Touch Physics (Whole App Foundation)
**Goal:** Completely eliminate milky/gray plastic gradient "shading" everywhere and match the exact optical clarity of Apple's native iOS 26 tab bar.
1. **True Clear Crystal Glass System (`.ios26-glass`, `.lg-morph-pill`, `.apple-cam-hud-*`, `.dynamic-island`, `.nova-btn`):**
   - Drop core background opacity from milky `0.22–0.08` gradients down to **near-clear `rgba(255, 255, 255, 0.045)`** with `backdrop-filter: blur(22px) saturate(195%)` (zero muddy white/gray gradient fills!).
   - Replace thick uniform white borders and heavy top bars with Apple's **razor-thin directional prismatic specular rim (`::before` 1px masked diagonal gradient)** so edges catch light cleanly without looking shaded or plasticky.
   - Fix unreadable dark text on primary buttons (e.g., `Launch Demo Optics` black text over dark glass!).
   - Remove dark gray tint override on native `UITabBarAppearance` in `StudioWebView.swift` so iOS 26 renders pure native Liquid Glass seamlessly.
2. **Authentic Apple `.glassEffect(.regular.interactive())` Press & Drag Physics:**
   - Plain icons & pills: subtle gel-like elastic compression (`scale(0.96)`) + touch-tracking crystal specular highlight (`--tg-x / --tg-y`) + delicate rim flare + fluid spring-back release (`cubic-bezier(0.22, 1.38, 0.36, 1)`). Zero jarring opaque-white blow-up!
   - Magnifying sliding controls & expanding menus: smooth glass lens lift + subtle rubber-band finger follow + matched fluid morph into popover cards.

---

## Phase 2 — Full-Bleed Edge-to-Edge Camera Layout (Zero Dead Space!)
**Goal:** Eliminate the ~110px empty black gap below the Camera card on iPhone so Camera feels 100% like Apple's native iPhone Camera app.
1. **Exact Viewport Height Calibration (`ViewfinderTab.tsx` + `App.tsx`):**
   - Remove the double-subtracted safe-area calculation (`184px + safe-area-top + safe-area-bottom`) and let the mobile Camera canvas flex-fill edge-to-edge down to a clean `12px` breathing margin above the native floating tab bar.
   - Expand the live optical viewfinder area vertically so the live video fills 70%+ of the screen, with floating crystal controls resting cleanly at the bottom.
2. **Refine Camera Offline / Demo Card & Quick Controls:**
   - Fix `Launch Demo Optics` button contrast (crisp luminous pill with readable white/sky accent text).
   - Replace chunky borders on `EV 0 | Timer | IR Off | Note` with airy clear crystal capsules matching the top HUD.

---

## Phase 3 — Apple Music-Grade Song Scrubber & Full Stage Redesign
**Goal:** Make Stage look and feel genuinely like Apple Music on iOS 26 — zero overlapping icons, silky drag-to-seek on iPhone AND ESP32, and editorial-grade typography.
1. **Fix Song Scrubber Dragging Everywhere (`NovaMusicPanel.tsx`, `NovaKaraokeStage.tsx`, `CharmStudioRouter.swift`, `PhoneMusicVault.swift`):**
   - Replace glitchy controlled HTML `<input type="range">` with a **custom Apple Music Pointer-Capture Touch Scrubber**:
     - Track smoothly thickens under your finger while dragging (`4px → 9px`), never fights the 100ms status poll (`draggingRef`), shows live preview time, and commits cleanly on release/throttle.
     - Always fall back to `matchedTrack?.duration_s` when `speaker.duration_s === 0` so duration never shows `0:00 / 0:00`!
     - Support seeking BOTH on **iPhone playback** (`AVAudioPlayer` / `AVPlayer` with `NSNumber.doubleValue` parsing) AND **ESP32 wireless speaker playback** (byte-offset PCM WAV seek!).
2. **Clean Apple Music Stage Layout (`NovaKaraokeStage.tsx`):**
   - **Top Bar:** Apple sheet drag-down handle + crisp **Album Art + Song Title + Artist** (guaranteed never crushed!) + ONLY **2 clean clear-glass circles** on the right (`•••` Tools + `✕` Close).
   - **Center Stage:** Elevated typography, larger balanced line spacing, cleaner theme chrome (strip cheesy badges like heavy shaded `✦ CHROME · 01 ✦`), fluid word-by-word glow & silky scroll lyrics.
   - **Bottom Bar:** Custom Apple Music expanding scrub bar + centered Play/Prev/Next + 3 minimalist floating clear-glass footer icons (`Themes` · `Lyrics Scroll` · `Sing`) — clean, airy, zero clutter!

---

## Phase 4 — Final Whole-App Polish Pass (Darkroom, Audio Library, Quran & Intercom)
**Goal:** Bring every secondary screen (Darkroom filmstrip & sliders, Audio playlist & EQ sheet, Quran reader & radio cards, Intercom video call) to the exact same Phase 1–3 crystal Liquid Glass perfection + fold in the best product ideas from Claude!
