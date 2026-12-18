# Audit 04 — Audio Tab, Music Player & Missing Cover Art (`AudioTab.tsx`, `NovaMusicPanel.tsx`, `CharmStudioRouter.swift`)

## Findings (Directly Verified Against Live iPhone Screenshot #3)
1. **BUG — Song Cover Art Missing in Now Playing & Stage When Playing on ESP32:**
   - In Screenshot #3, both tracks in the playlist (`STARBOY` and `Weeknd`) render their real album artwork cleanly, yet the **Now Playing thumbnail** (and Stage header) shows a green fallback music icon!
   - **Root Cause:** In `CharmStudioRouter.swift` (`activeSpeakerStatusJSON()`), when `espOn == true`, it populates `base["track_id"]`, `title`, `artist`, `elapsed_s`, `duration_s`, **but never sets `base["has_cover"]`** (leaving `has_cover: false` from the stopped iPhone player)!
   - **Fix (Double Safety Net):**
     1. In `PhoneMusicVault.swift`: add `func hasCover(trackId: String) -> Bool` checking `coversDir/<id>.jpg`.
     2. In `CharmStudioRouter.swift`: set `base["has_cover"] = !activeTid.isEmpty && PhoneMusicVault.shared.hasCover(trackId: activeTid)`.
     3. In `NovaMusicPanel.tsx` & `NovaKaraokeStage.tsx`: resolve `matchedTrack = music.library.tracks.find(t => t.id === nowTid)` and use `Boolean(speaker?.has_cover || matchedTrack?.has_cover || music.currentTrack?.has_cover)` so cover art ALWAYS displays reliably!
2. **Clipped `HI-FI / RND` Row on iPhone (`img 3`):**
   - Look at the `FLAT | XO Glow | CC | HI-FI | RND` bar in Screenshot #3 — `HI-FI` is partially cut off at the right edge!
   - **Fix:** Give the bar clean edge fade + tighter horizontal padding OR split cleanly into two intentional, full-bleed glass pills on mobile (`[ < FLAT > ] [ < XO Glow > ]` + `[ CC ] [ HI-FI ] [ RND ]` or compact fit-to-width pills) with full tactile glass & haptics so ZERO buttons clip!
3. **Bigger, Juicier Controls & Bottom Clearance (`img 3`):**
   - In Screenshot #3, track #2 (`Weeknd`) is partially overlapped by the floating iOS 26 tab bar. Increase Audio mobile bottom padding (`pb-32`).
   - Enlarge the Now Playing cover thumbnail (`42px` → `56px` rounded-2xl with glowing shadow), Play/Pause orb (`44px` → `54px`), transport icons (`20px–22px`), and `Music | Voice Notes` / `iPhone | ESP32` / `Live Two-Way Intercom` pills (`h-11` / `44px` tactile Liquid Glass).
   - Remove technical dB/Hz clutter or make the EQ scope slightly taller and crisper with cleaner labels.
