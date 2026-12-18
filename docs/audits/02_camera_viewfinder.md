# Audit 02 — Camera Viewfinder (`ViewfinderTab.tsx` & `AppleCameraModePill.tsx`)

## Findings (Directly Verified Against Live iPhone Screenshot #2)
1. **CRITICAL BUG — Right 34% of Camera Feed Cut Off / Solid Black:**
   - **Root Cause:** `ViewfinderTab.tsx` line 497 applied `absolute` AND `ios26-sliding-seg` on the same element (`RAW | HDR+ | NVG`). In `index.css`, `.ios26-sliding-seg` declares `position: relative;`, which **overrides Tailwind's `absolute`** in CSS cascade!
   - As a result, the `176px`-wide pill sat inside the horizontal `flex` viewfinder container as a flex sibling, squeezing the live camera frame + 3×3 grid to `66%` width on the left and pushing itself off-screen into the black overflow!
   - **Fix:** Wrap the floating `RAW | HDR+ | NVG` pill inside a dedicated `pointer-events-none absolute bottom-3 inset-x-0 z-20 flex justify-center` container, AND make the live camera `<img>` `absolute inset-0 w-full h-full object-cover` so the live optical feed ALWAYS fills **100% edge-to-edge** with zero black gaps!
2. **Bottom Clashing With Floating Native iOS 26 Tab Bar:**
   - **Root Cause:** Mobile card used `h-[calc(100dvh-186px)] min-h-[500px]`, which pushed the bottom row (`Photo Thumb | VIDEO/HDR+ | Looks`) directly behind the native iOS 26 Liquid Glass tab bar!
   - **Fix:** Use `h-[calc(100dvh-198px-env(safe-area-inset-top)-env(safe-area-inset-bottom))]` (safely bounded via `h-[calc(100dvh-218px)]` / flex layout anchored cleanly above `108px` tab bar clearance) with compact, balanced spacing in the lower shutter deck so the **entire card + rounded bottom corners sit crisply ABOVE the floating tab bar** with clean air space!
3. **HUD Pills Too Small & Not True Liquid Glass:**
   - `PIXEL HDR+ 3MP` pill (`h-[30px] text-[10.5px]`) and right 4-icon capsule (`32px`, icons `15px`) look small and dark on iPhone.
   - **Fix:** Enlarge to true frosted iOS 26 Liquid Glass pills:
     - `PIXEL HDR+ · 3MP`: `h-10 px-4 text-[12px]`, frosted luminous specular rim, soft glass refraction, haptic spring press.
     - Top-right 4-icon capsule (`IR | Guard | Intercom | Tools`): `h-10 px-1.5 gap-1`, icon buttons `34×34px` (`17px` icons) with frosted glass active glows.
     - Quick-Controls Strip (`EV | Timer | IR | Note`): upgrade from `h-8 text-[10.5px]` → `h-9 text-[11.5px]` full Liquid Glass tactile pills.
     - `RAW | HDR+ | NVG` floating lens: `w-[216px] h-10` frosted glass gliding capsule right inside the lower viewfinder!
     - `VIDEO | PHOTO` pill (`AppleCameraModePill.tsx`): slightly bigger (`min-w-[88px] h-10 text-[12.5px]`) with juicier glass lens thumb & haptic detents.
