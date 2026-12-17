# CHARM-S3 `v1.2 UI revamp` — NOVA OS Interface & Component Guide

**UI Architecture:** `NOVA OS` translucent dark iOS design language (`index.css` + modular React TypeScript components)  
**Server & API Port:** `http://0.0.0.0:4010` (FastAPI backend + compiled Vite bundle)  
**Launcher:** [`START_CHARM_CAM.bat`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/START_CHARM_CAM.bat) (automatically terminates any earlier listener on port `4010` before starting `v1.2`)

---

## 1. Visual System & Control Center

All colors, glass blur levels, borders, and slider fills derive from CSS variables inside [`index.css`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/index.css) controlled by [`App.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/App.tsx) (`data-theme` and `data-glass` on `<html>`, persisted in `localStorage`).

| Control | Component / Tokens | Behavior |
| :--- | :--- | :--- |
| **5 Themes** | `NovaControlCenter.tsx` | `ember` (warm crimson default), `midnight` (amber night), `liquid-glass` (iOS 26 ice blue), `aurora` (violet mist), `forest` (emerald obsidian) |
| **Aurora BG** | `NovaAmbientBackdrop.tsx` | Toggles animated translucent ambient light orbs behind panels (`charm_nova_aurora`) |
| **Glass Mode** | `data-glass="ultra" / "crisp"` | Switches backdrop blur intensity across cards, sticky header, and Control Center (`charm_nova_glass`) |
| **Dynamic Island** | `NovaHeader.tsx` (`.dynamic-island`) | Shows live state cleanly: `COMx · FPS` (green pulse), `MIC REC · Ns` (red alert), `Demo Stream` (sky), or `Hardware Offline` |
| **Floating Toasts** | `App.tsx` (`.nova-island-toast`) | Fixed centered notification capsule below header; avoids layout shift and only displays `Open in Darkroom →` on photo capture events |

---

## 2. iOS Interactive Controls

- **Grouped Segmented Tracks (`.nova-seg-group`):** Replaces disconnected square boxes with inset dark tracks where inactive segments remain borderless and the active option elevates as a frosted pill. Used across:
  - **ViewfinderTab:** AI Sentry Cooldown (`8s / 12s / 25s`), Aspect Framing (`1:1`, `4:3`, `3:4`, `16:9`, `9:16`), HW Exposure (`-2` to `+2`), Hero Capture Res (`VGA / HD / 2MP / 3MP`), and Shutter Anti-Band (`Auto / 80ms / 120ms`).
  - **DarkroomTab:** Aspect Ratio Crop (`1:1` through `9:16`) and Frame Border (`None / Polaroid / 35mm`).
- **Apple-Style Continuous Sliders (`NovaSlider`):** Used in [`ViewfinderTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/ViewfinderTab.tsx) (Fisheye Undistort, 940 nm IR Fill, Before/After compare) and [`DarkroomTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/DarkroomTab.tsx) (10 non-destructive grading sliders).
- **Balanced Preset Grid:** **Retro Film & Computational Looks** (`2`-column grid) expands the final odd preset card across `col-span-2` so all presets tile cleanly with zero empty corner gaps.

---

## 3. Coexisting Synchronized Music Players

Audio playback state (`currentTrack`, `speaker`, `shuffle`, `repeat`, `playing`, `fav`) is managed centrally by [`useNovaMusicController.ts`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/hooks/useNovaMusicController.ts) and shared live between two complementary UIs:

1. **Full Studio Deck ([`NovaMusicPanel.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaMusicPanel.tsx)):** Docked inside **Audio & Speaker** (`AudioTab.tsx`) with playlist drawer, quick `.mp3/.wav/.m4a/.ogg/.flac` import, search filter, favorite toggle, volume slider, and theme-reactive `<canvas>` audio bar visualizer.
2. **Vinyl / Floating Media Card ([`NovaFmpCard.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaFmpCard.tsx)):** Can be pinned floating across tabs (`Pin Float`) or docked cleanly beside the lecture recorder inside **Audio & Speaker** (`Dock`). Supports vinyl record / minimalist cover art toggle, shuffle, repeat, favorite (`❤️`), scrubbing, and direct MP3 import.

---

## 4. Frontend Module Map

| File | Responsibility |
| :--- | :--- |
| [`App.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/App.tsx) | Root state, status/photo polling, theme persistence, Dynamic Island toasts, tab shell, floating `NovaFmpCard` host |
| [`index.css`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/index.css) | Complete NOVA OS token definitions, glass panels, `.nova-seg-group`, `.nova-range-*`, `.fmp`, and `.nova-island-toast` |
| [`NovaHeader.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaHeader.tsx) | Sticky frosted top navigation pill, hardware Dynamic Island, USB release, Demo trigger, Control Center host |
| [`NovaControlCenter.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaControlCenter.tsx) | Compact theme swatches + Aurora BG & Glass Mode toggles |
| [`NovaAmbientBackdrop.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaAmbientBackdrop.tsx) | Ambient blurred radial gradient mesh layers |
| [`NovaWidgets.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaWidgets.tsx) | `NovaSlider`, `SegmentedVuMeter`, and `HistogramCard` |
| [`ViewfinderTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/ViewfinderTab.tsx) | Live MJPEG viewfinder, capture bar, AI Person Sentry, Retro Film presets, optics & exposure controls |
| [`DarkroomTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/DarkroomTab.tsx) | Gallery strip, before/after comparison, Live Photo audio/motion playback, 10-slider raw-master ISP editor |
| [`AudioTab.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/AudioTab.tsx) | Mic-only Lecture Recorder (`MSM261DGT003`), compact single-line recording cards, dual docked Music UI host |
| [`NovaMusicPanel.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaMusicPanel.tsx) | Studio `MUSIC DECK` player with tracklist & canvas spectrum visualizer |
| [`NovaFmpCard.tsx`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/frontend/src/components/NovaFmpCard.tsx) | Vinyl / floating `NOW PLAYING` widget with Dock/Float & Hide pill controls |

---

## 5. Rebuilding the UI After Edits

If you modify TypeScript or CSS files inside `v1.2 UI revamp/frontend/`, rebuild the production static bundle served by FastAPI:

```bat
cd "CHARM-S3\charm camera\v1.2 UI revamp\frontend"
npm run build
```

Then restart the backend via [`START_CHARM_CAM.bat`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.2%20UI%20revamp/START_CHARM_CAM.bat).
