# CHARM-S3 `v1.3` — Engineering Changelog, Optimizations & User Guide

Release `v1.3` upgrades the `camera_isp.py` pipeline, FastAPI server, and NOVA OS React frontend cleanly while keeping full compatibility with your existing `DFR1154` firmware.

---

## 1. Performance Optimizations Implemented

- **Live Preview Path (`camera_isp.py::_fast_calibrate_and_curve_lut` & `_process_preview_fast_rgb_u8`):**
  - Replaced multi-pass per-pixel `float32` arithmetic with a fused 256-entry `cv2.LUT` (black-level subtraction + Shades-of-Gray `L^4` AWB + Night-Sight tone curve + user exposure/highlights/shadows/contrast/warmth in one vectorized pass).
  - Quantized & cached radial vignette masks (`@lru_cache` in `_vignette_mask`) so `ogrid ** 1.15` never runs per frame.
  - Replaced full-frame RGBA PIL compositing during live date-stamp previews with fast native OpenCV ROI drawing (`cv2.putText`).
  - Cached graded `/api/stream` frames inside `_STREAM_CACHE` (`main.py`) keyed by `(frame_stamp, edit_params, hud_flags, hw_exp)` so multiple viewers share a single encode pass.
- **Full-Resolution Pipeline (`process_array` & `main.py`):**
  - Downsampled JPEG 4:2:0 `Cr`/`Cb` bilateral deblocking cleanly to half resolution (`w//2, h//2`) before full-res merge (`_auto_calibrate_sensor`).
  - Tuned DirectML DnCNN tiling to `tile=528, overlap=16` via balanced `_tile_coords` (`4 × 3 = 12` tiles at `2048×1536` instead of 20 redundant tail tiles) with cosine feather seam blending.
  - Eliminated redundant full-res JPEG re-decoding in metric calculation (`render_jpeg_with_rgb` -> `compute_image_metrics(..., pre_rgb_u8=...)`).
- **Frontend Polling Hygiene (`App.tsx`):**
  - Separated mount initialization from the polling interval so speaker/lecture state transitions no longer re-sync `liveEdit` or storm `/api/photos`.

---

## 2. Filter Audit & Fixes (All 10 Presets)

| Preset | Issues Audited in `v1.2` | Fix / Implementation in `v1.3` |
| :--- | :--- | :--- |
| **`natural`** (`Natural True`) | Neutral baseline, lacked crisp separation from HDR+ | Tight highlight trim + neutral colorimetry without artificial halation/grain |
| **`pixel_hdr`** (`Pixel HDR+`) | Dual-tone contrast + CLAHE | Kept backlit Gaussian fusion + LAB CLAHE micro-contrast (`0.28`) |
| **`kodak_94`** (`Kodak Gold '94`) | Tiny 6px illegible date stamp; halation threshold `0.72` fogged whole white walls peach; contrast clipped lifted matte floor | Resolution-proportional quartz date font (`_draw_date_stamp`); raised halation threshold to `0.86`; film grade moved cleanly after contrast |
| **`ccd_2002`** (`2002 CCD Cam`) | Same illegible tiny date stamp; slight bright cyan wall wash | Fixed readable quartz stamp + tighter `0.54+` cyan highlight weighting |
| **`ir_noir`** (`940nm IR Noir`) | `ir_fix=False` bypassed dark-cal & de-striping leaving raw banding (`sharpness=530` noise); `sat=-100` wiped out warm selenium tint | Always runs dark calibration + de-striping + exposure normalization (`keep_ir_spectrum=True`); applies selenium warm silver split `[1.015, 1.0, 0.962]` after tone stage |
| **`polaroid_fade`** (`Polaroid Instant`) | Double-lifted shadows pushed indoor image to washed gray (`luma=170`) | Reduced shadow lift offset (`0.94 + 0.020`) and balanced exposure/shadow sliders (`exp=+2, sh=+14`) |
| **`cyber_teal`** (`CineStill 800T`) | `lum > 0.70` halation bled red cloud across bright walls | Tightened red specular halation strictly to `lum > 0.88` with crisp rim+halo spread |
| **`velvia_50`** (`Fuji Velvia '50`) | *(New)* | Vivid slide-film emerald green / ruby red / deep contrast S-curve |
| **`trix_400`** (`Tri-X 400 B&W`) | *(New)* | Classic panchromatic silver monochrome (`0.42R + 0.46G + 0.12B`) with organic grain |
| **`doc_scan`** (`Doc / Board Scan`) | *(New)* | Morphological illumination division (`_apply_doc_flatten`) + clamped `0.28` shadow floor for sharp whiteboard & book page legibility |

---

## 3. New Features Added in `v1.3`

1. **Mertens Exposure Bracket HDR (`BRACKET` -> `merge_exposure_bracket`):** Unlocks the hardware `BRACKET` command (`-2 / 0 / +2 EV`) in [`charm_cam_v1_1.ino`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/firmware/charm_cam_v1_1/charm_cam_v1_1.ino#L712), aligns exposures sub-pixel with ECC, and fuses dynamic range via OpenCV `MergeMertens`.
2. **AI Person Sentry v2 (`PersonSentryDetector` + `ViewfinderTab.tsx`):**
   - **Re-entry Hysteresis:** Requires 6 absent frames (~2.4s) before re-arming face entry so turning away briefly never false-triggers.
   - **Zone ROI (`Full / Left / Center / Right`) & Sensitivity (`Low / Balanced / High`):** Focuses monitoring on doorways or hallways while ignoring background windows/fans.
   - **3MP Photo or Live Motion Clip + Dual Chime:** Captures either crisp 3MP hero photo or Live Clip with audio, triggers optional Browser WebAudio + ESP32 `MAX98357` 2-tone speaker chime (`synth_sentry_chime_pcm`), draws live green/amber tracking boxes on screen, and lists clickable **Recent Detections** thumbnails.
3. **Focus Peaking, Zebra Clipping & Scene Meter:** Real-time Sobel edge cyan overlay, `>=244` luma diagonal zebra stripes, and live OV3660 `ISO · Scene` readout inside [`HistogramCard`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/frontend/src/components/NovaWidgets.tsx#L89).
4. **Timelapse Studio (`/api/timelapse/*` + `build_timelapse_mp4`):** Collects periodic frames cleanly at `3s / 5s / 10s` intervals and compiles into H.264 `.mp4` + looping `.webp` inside Darkroom.
5. **Darkroom 10-Look Live Contact Grid (`/api/photos/{pid}/previews`):** Renders miniature graded previews across all 10 filters in parallel inside Darkroom before committing full 3MP renders.
6. **Lecture Inline Rename (`PATCH /api/lectures/{lid}` + `AudioTab.tsx`):** Edit any recorded lecture title inline (`Pencil` icon) directly on the recording card.
7. **Revamped CHARM Aperture Logo (`CharmLogo.tsx` + `public/icon.svg`):** 6-blade iris + spectral glass ring + jewel LED badge.
