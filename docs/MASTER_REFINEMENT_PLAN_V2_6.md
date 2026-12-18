# CHARM-S3 v2.6 — Master Refinement & Execution Plan (Merged From Audits 01–07)

> Consolidated action plan merging all 7 focused area audits (`docs/audits/01` through `07`). Every change below is executed cleanly across **Firmware v2.6**, **Native iOS 26 / watchOS App**, and **Unified React Liquid Glass Studio**.

---

## Priority Execution Phases

### Phase A — New Official Logo & Unified Haptic Liquid Glass System *(Audit 01)*
1. **Vectorize User's New Minimalist Puck Logo:**
   - Generate crisp `1024×1024` geometric vector mark (white rounded-square puck + dark upper-left lens + `#FF541C` indicator dot + dark bottom speaker bar) on sleek dark obsidian squircle backdrop.
   - Deploy to iOS `AppIcon.png` (`1024×1024`), Watch `AppIcon.png` (`1024×1024`), PWA icons (`icon.svg`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`), and `CharmLogo.tsx` (`38px`).
2. **Unified Tactile Haptic Liquid Glass Pill System (`index.css` + `haptics.ts`):**
   - Upgrade ALL pills (`.ios26-glass-pill`, `.ios26-sliding-seg`, `.apple-cam-hud-pill`, `.apple-cam-hud-capsule`, `.nv-eq-stepper`, `.nv-chip`, `.nova-seg-btn`, `.dynamic-island`) with richer frosted Liquid Glass gradients, luminous specular top rims, elastic finger-tracking highlight (`--tg-x / --tg-y`), jelly press spring (`scale(0.93)`), and automatic Apple Taptic Engine feedback on EVERY pill tap!
   - Fix global mobile safe-area bottom clearance (`pb-32` / `128px`) so NO tab content ever sits underneath the floating native iOS 26 tab bar.
   - Hide native iOS tab bar smoothly (`syncNativeIosChrome({ hideTabBar: true })`) whenever full-screen **Stage** or **Intercom** is open.

### Phase B — Camera Viewfinder Critical Fixes & Bigger Glass Controls *(Audit 02)*
1. **Fix Cut-Off Right Third of Camera Feed (`ViewfinderTab.tsx` + `index.css`):**
   - Wrap the floating `RAW | HDR+ | NVG` sliding pill in a dedicated `pointer-events-none absolute bottom-3 inset-x-0 z-20 flex justify-center` container so `.ios26-sliding-seg`'s `position: relative` NEVER steals flex width from the live camera feed!
   - Anchor the live camera `<img>` with `absolute inset-0 w-full h-full object-cover` so video fills **100% edge-to-edge**.
2. **Eliminate Bottom Clash With Floating Tab Bar:**
   - Recalibrate mobile camera frame height to sit cleanly ABOVE the floating iOS 26 tab bar with crisp rounded bottom corners and clear margin (`h-[calc(100dvh-196px-env(safe-area-inset-top))]` / bounded cleanly inside `<main>`).
3. **Bigger, Richer Glass HUD & Pills:**
   - Enlarge `PIXEL HDR+ · 3MP`, 4-icon capsule (`IR / Guard / Intercom / Tools`), `RAW | HDR+ | NVG` pill, quick-control row (`EV / Timer / IR / Note`), and `VIDEO | PHOTO` sliding mode pill (`AppleCameraModePill.tsx`).

### Phase C — Fix Missing Song Cover Art + Audio & Darkroom & Quran Polish *(Audits 03, 04, 06)*
1. **Fix Missing Song Cover Art on ESP32 Playback:**
   - Add `hasCover(trackId:)` in `PhoneMusicVault.swift` and populate `base["has_cover"]` inside `CharmStudioRouter.swift` (`activeSpeakerStatusJSON()`).
   - Also cross-reference `music.library.tracks` in `NovaMusicPanel.tsx` and `NovaKaraokeStage.tsx` so cover art ALWAYS displays in Now Playing, Stage header, and blurred Stage aura!
2. **Audio Tab Mobile Polish (`AudioTab.tsx` + `NovaMusicPanel.tsx`):**
   - Fix clipped right-edge `HI-FI / RND` bar on iPhone, enlarge Now Playing cover (`56px`), Play/Pause orb (`54px`), transport buttons, and sliding Liquid Glass output/mode toggles (`h-11`), plus full `pb-32` bottom clearance.
3. **Darkroom & Quran Mobile Polish (`DarkroomTab.tsx` + `QuranRadioTab.tsx`):**
   - Enlarge mobile touch pills (`h-9`–`h-10`), replace technical jargon (`RAW ALIGNED / STAGE-B / RTX MASTER`) with clean Apple labels (`Original / Edited / Enhanced`), add `ios26-sliding-seg` period switcher on Quran habits, and add generous `pb-32` bottom clearance on both tabs.

### Phase D — Overhaul Phone Karaoke / Lyric Stage (`NovaKaraokeStage.tsx`) *(Audit 05)*
1. **1-Tap Isolated Zen Focus Mode:** Tap anywhere on the lyrics to fade all header/footer chrome out for 100% pure isolated glowing lyrics + animated album-art color aura; tap again to bring controls smoothly back.
2. **Apple Music Scrollable Interactive Lyric River:** Smooth auto-centering vertical verse scroll on mobile with blurred-depth surrounding lines, luminous active-line sweep, and tap-any-line to seek + haptic click!
3. **Clean Mobile Chrome:** Dedicated 1-tap **`Sing · Vocal Cut`** Liquid Glass pill in the compact bottom deck; move full EQ presets & skins neatly into clean glass sheets/drawers so lyrics own the phone screen!

### Phase E — Eliminate Intercom "ZZZ" Hum (`IntercomAudioEngine.swift`, `puck_intercom.h`, `charm_magpuck_v2.ino`) *(Audit 07)*
1. **iPhone Uplink (`IntercomAudioEngine.swift`):**
   - Continuous phase-accurate Float32→Int16 24 kHz linear resampler (zero frame-edge clicks) + `120 Hz` High-Pass Filter + quiet speech noise gate.
   - Strictly serialized FIFO HTTP TX queue (`60 ms` / `2880 B` frames) so Wi-Fi packets NEVER arrive out of order.
2. **ESP32-S3 Firmware v2.6 (`charm_magpuck_v2.ino` + `puck_intercom.h`):**
   - Raise Intercom speaker jitter watermark (`1536 B → 4800 B` = `100 ms`) & `drySpins` (`8 → 24`) to completely eliminate `10 Hz` underrun buzz!
   - Extend `intercomTxUntilMs` tail to `480 ms` to stop half-duplex mic-return buzz between words.
   - Add `150 Hz` High-Pass Filter + quiet noise gate + `42×` AGC ceiling on Port 82 PDM mic downlink so silent rooms stay dead quiet and voices sound rich and crisp!

### Phase F — Build, Sync, Pack, Audit, Flash & Verify
- Build frontend (`tsc`, `vite build`) → sync `dist/*` → `ios_app/CHARMS3/Resources/WebApp/` → run `pack_spa.py`.
- Audit all 23 Swift files + `project.yml` + `AppIcon` assets.
- Compile & flash **ESP32-S3 Firmware v2.6** to `COM10` and verify live telemetry (`fw=magpuck_v2.6`, `WIFI_AP=True`, healthy SRAM).
