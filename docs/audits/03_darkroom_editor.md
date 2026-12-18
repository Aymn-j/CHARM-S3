# Audit 03 — Darkroom Photo Editor (`DarkroomTab.tsx`)

## Findings
1. **Bottom Clearance & Mobile Flow:**
   - Currently `pb-16` on mobile allows the last Save/Delete/Slider controls to sit underneath the floating iOS 26 tab bar (`~104px`). Must increase to `pb-32` (`128px`) on mobile.
2. **Mobile Touch Targets & Glass Pills:**
   - `Import`, `ZIP`, `Compare`, `Original`, `Live`, aspect chips, and preset buttons are `h-7` (`28px`) / `text-[11px]` — too small for comfortable thumb editing on iPhone.
   - Fix: Upgrade every Darkroom pill button to `ios26-glass-pill` (`h-9` / `36px`, `text-xs`, tactile haptic bounce), make the **Preview / Compare / Original** bar feel like Apple Photos, and add a sleek **2-tab mobile switcher (`Preview & Looks` vs `Gallery`)** or compact horizontal photo filmstrip on `< 768px` so the user doesn't have to scroll past a huge gallery grid just to see their selected photo & sliders!
3. **Cleaner Non-Technical Copy on Mobile:**
   - Replace internal labels like `RAW ALIGNED` / `STAGE-B PREVIEW` / `RTX MASTER` with clean Apple-style labels: `Original` / `Edited` / `Enhanced`.
