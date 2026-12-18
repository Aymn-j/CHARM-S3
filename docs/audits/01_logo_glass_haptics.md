# Audit 01 — New Brand Logo, Tactile Haptic Liquid Glass Pills & Mobile Sizing

## Findings
1. **New Official Logo (`media_1797551143007_d72b9834.png`):**
   - Minimalist hardware-true white rounded-square camera puck with a dark circular upper-left lens cutout, vibrant warm orange-red indicator dot (`#FF541C`) in the upper-right, and a rounded dark speaker bar across the bottom.
   - Source upload is `36×36` RGBA — must be recreated as a razor-sharp **geometric vector SVG (`1024×1024`)** and rendered cleanly to:
     - `ios_app/CHARMS3/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (`1024×1024` on deep obsidian squircle backdrop so it pops on iOS home screen!)
     - `ios_app/CHARMS3Watch/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (`1024×1024` for Apple Watch)
     - `frontend/public/icon.svg`, `apple-touch-icon.png` (`180×180`), `icon-192.png`, `icon-512.png`
     - `frontend/src/components/CharmLogo.tsx` (header mark, enlarged slightly from `34px` → `38px` for crisp presence).
2. **Global Haptic Tactile Liquid Glass Pills (Matching the Native iOS 26 Bottom Pill):**
   - Currently, many pills (`.ios26-glass-pill`, `.apple-cam-hud-pill`, `.apple-cam-hud-capsule`, `.nova-seg-btn`, `.nv-eq-stepper`, `.dynamic-island`) feel flat/small compared to the lush magnifying-lens bounce of the native iOS 26 bottom tab bar.
   - Fix: Upgrade `.ios26-glass-pill`, `.apple-cam-hud-pill`, `.apple-cam-hud-capsule`, `.ios26-sliding-seg`, `.nv-eq-stepper`, `.nv-chip`, and `.nova-seg-btn` with:
     - Authentic multi-layer frosted glass gradient (`rgba(255,255,255,0.18)` top specular rim, deep translucent tinted body, `blur(28px) saturate(210%)`, luminous inner caustic border).
     - **Rubber-band spring jelly response** on touch (`scale(0.93)` press + radial touch-point specular highlight `--tg-x / --tg-y` tracking the user's finger!) + automatic Apple Taptic Engine `selection` / `light` / `medium` haptics on **EVERY** pill via `haptics.ts`.
     - **Generous phone-first touch sizing:** minimum `36px–42px` touch height and `12px–13.5px` crisp typography across mobile screens (`< 768px`).
3. **Global Safe-Area Bottom Clearance:**
   - The floating iOS 26 native `UITabBar` occupies `~94–104px` at the bottom of the screen. `<main>` and mobile views need `pb-[118px]` (when scrollable) and `calc(100dvh - 204px)` (when 1-screen fitted like Camera) so NO element ever clashes behind the floating tab bar.
