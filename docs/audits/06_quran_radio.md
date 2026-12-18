# Audit 06 — Quran Companion & Live Internet Radio (`QuranRadioTab.tsx`)

## Findings
1. **Bottom Clearance & Mobile Touch Sizing:**
   - Many buttons in `QuranRadioTab.tsx` (`Today / Week / Month` `h-6 text-[10px]`, `+1 Ayah` `text-[10px]`, `Noor Stage` `h-7 text-[10.5px]`, Sunnah shortcut cards `text-[11px]`, EQ chips, sleep timer pills) are smaller than Apple's comfortable phone touch target (`36–44px`).
   - Also mobile bottom padding needs `pb-32` so the bottom radio stations and Surah verse cards never sit behind the floating native iOS 26 tab bar.
2. **Sliding Haptic Liquid Glass Controls:**
   - Upgrade the `Quran | Live Radio` top switcher (if present) and `Today | Week | Month` period switcher to the unified **spring-sliding Liquid Glass pill** (`ios26-sliding-seg`) with native Taptic selection feedback!
   - Enlarge Surah picker button (`py-3`), `+1 Ayah` / `+5` buttons (`h-9 px-3.5 text-xs ios26-glass-pill`), Sunnah quick cards (`py-2.5 px-3 rounded-2xl`), and Live Radio play cards (`h-11` play pill) so the entire Quran & Radio tab feels calm, spacious, and genuinely native on iPhone!
3. **Clean Mobile Copy:**
   - Hide technical subtitles like `Quran.com v4` on mobile and keep serene, readable labels (`Uthmani Arabic + English Sync`).
