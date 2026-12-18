# Audit 05 — Full-Screen Karaoke & Lyric Stage (`NovaKaraokeStage.tsx`)

## Findings (Directly Verified Against Live iPhone Screenshot #4)
1. **Needs True Phone-First Lyric Isolation ("People will want it isolated and stuff"):**
   - In Screenshot #4, the top skin bar (`XO Velvet | Viral Flash | Lyric Web | Noor · Verse`) and bottom EQ row (`FLAT | KARAOKE CUT | BASS++ | XO NIGHT | LO-FI`) crowd the screen when people on an iPhone just want **pure, immersive, isolated Apple-Music-style lyrics** floating over lush animated album-art color aura!
2. **Cover Art Missing in Stage Header & Ambient Backdrop (`img 4`):**
   - Because `has_cover` wasn't passed during ESP32 playback (see Audit 04), Screenshot #4 showed a plain green music note icon instead of the Weeknd album cover AND missed the rich dynamic album-art color aura behind the lyrics!
3. **Scrollable Interactive Lyric River + Tap-to-Isolate Zen Mode:**
   - Currently mobile `apple_glow` only shows `prev1 / cur / next1 / next2` statically instead of letting the user swipe smoothly through the full song lyrics and tap any line to jump straight to that moment.
   - **Planned Redesign (Phone-First Apple Music Lyrics & Sing Experience):**
     1. **1-Tap Isolated Zen Focus Mode:** Tap anywhere on the lyric canvas to smoothly fade away ALL top/bottom controls (leaving 100% pure isolated glowing lyrics + animated album-art aura + subtle floating pill hint to wake controls back on tap!).
     2. **Interactive Scrollable Apple Music Lyric Feed (on `apple_glow` / default mobile view):** Full vertical smooth-scrolling verse list that automatically centers the active line with elastic depth-of-field blur on surrounding lines, luminous word-by-word highlight on the active line, and **tap any verse to seek** with light haptic feedback!
     3. **Dedicated 1-Tap "Vocal Cut / Sing" Pill:** Move the long EQ list (`FLAT`, `BASS++`, `XO NIGHT`, `LO-FI`, etc.) cleanly inside the collapsible **Tools & Sound** glass sheet, and put ONE prominent tactile **`Sing · Vocal Cut`** Liquid Glass pill (toggles `karaoke_cut` ↔ `flat`) right in the compact bottom bar alongside the large `56px` Play/Pause orb, clean scrubber, and smooth Apple volume bar!
     4. **Hide Skin Selector Inside Compact Top Pill (or auto-hide in Zen mode):** Keep the top bar razor-clean: `[Album Cover 44px] [Song Title + Artist] [Style Pill] [Tools] [Close]` — zero double-header clutter!
     5. **Sync Hiding of Native iOS Tab Bar:** Call `syncNativeIosChrome({ hideTabBar: true })` while Stage or Intercom is open so the native bottom tab bar NEVER peeks through or intercepts gestures on full-screen modals!
