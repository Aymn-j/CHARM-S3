# Engineering Brief & Open Problem Statement: `CHARM-S3 v1.2` Computational Camera

**Purpose of this Document:**  
Give another AI assistant complete, verified ground-truth context on this embedded + GPU computational photography project so it can propose concrete, non-hallucinated improvements (algorithms, OV3660 register tricks, multi-frame pipelines, lightweight DirectML/ONNX architectures, or optical/hardware upgrades). When pasted back, all suggestions will be critically benchmarked and verified on real captured hardware frames.

---

## 1. Ground-Truth Hardware & Host Compute Specs (Verified)

### Edge Capture Device (`DFRobot ESP32-S3 AI Camera — DFR1154 V1.1`)
- **MCU:** Espressif `ESP32-S3R8` (`240 MHz` Dual-Core Xtensa LX7, `16 MB` SPI Flash, **`8 MB` Octal PSRAM (OPI)**).
- **Actual Detected Image Sensor (`s->id.PID`):** **`OV3660`** (`OV3660_PID = 0x3660`, physically shipped instead of datasheet-listed `GC2145`).
  - Tiny 1/5" rolling-shutter CMOS sensor, up to `1600×1200` (`UXGA`) / `2048×1536` (`QXGA` 3 MP) silicon, rectilinear-ish compact plastic lens, **NO `650 nm` IR-cut filter**, **NO OIS**, fixed focus.
  - DVP Pinout verified: `XCLK=5`, `PCLK=15`, `VSYNC=1`, `HREF=2`, `SIOD=8`, `SIOC=9`, `Y9..Y2 = 4, 6, 7, 14, 17, 21, 18, 16`.
- **Peripherals on PCB:**
  - `4× 940 nm` IR LEDs on `GPIO 47` (PWM 0–255)
  - `MSM261DGT003` PDM MEMS Mic (`CLK=38`, `DATA=39`, `8 kHz` 16-bit mono PCM)
  - `MAX98357` Class-D I2S Speaker (`BCLK=45`, `LRCLK=46`, `DOUT=42`)
  - Hardware Shutter (`BOOT` button on `GPIO 0`): short-press = snap, long-press (`>= 550 ms`) = Live Photo burst + 900 ms audio.
  - Built-in **MicroSD slot** + green **`VIN` (`3.7–15 V` DC)** screw terminal (`HM6245` buck converter, **no built-in LiPo charger/BMS**).
  - Type-C USB port (`ESP32-S3` native `USB-CDC`, `921600` config / high-speed CDC framing, **device-only VBUS sink — no 5V boost out to power external USB-OTG flash drives**).
- **Storage Policy:** **Zero on-device flash writes** (`FFat` removed cleanly). Camera runs as a dedicated real-time capture/audio peripheral streaming 16-byte `CHRM` binary-framed packets over USB-CDC straight to the laptop SSD/SQLite DB.

### Host Computational Studio (Laptop)
- **GPU:** **`NVIDIA GeForce RTX 3050 Laptop GPU`** (`4 GB` total VRAM; typically **~1.0–1.5 GB free VRAM** when Chrome/Brave/IDE are open, CUDA `13.3` driver `610.62`).
- **Execution Runtime:** Python `3.10` (`FastAPI` + `uvicorn`), `OpenCV 5.1.0`, `NumPy`, `SciPy`, `Pillow`, **`onnxruntime-directml` (`DmlExecutionProvider` active)**.
- **Loaded Neural Model:** `realesr-general-x4v3.onnx` (`4.76 MB`, dynamic spatial input `[B, 3, H, W]`, `4×` output).
- **Frontend UI:** React + TypeScript + Vite (`http://localhost:4010`), featuring Live MJPEG Finder, 32-bin RGB/Luma Histogram, 3s/5s Self-Timer, Non-Destructive Darkroom (presets, 10 sliders, RTX 2× Super-Res toggle, Raw-vs-RTX Wipe slider, quality metrics telemetry), Live Photo Animated WebP + WAV playback, and Gallery ZIP Export.

---

## 2. Target Environment & Real Failure Modes Solved So Far

### Shooting Environment (Real Constraint)
- Primarily **indoors at night lit by a single dim warm-spectrum LED bulb (`~50 Hz` India AC mains -> `100 Hz` light flicker)**, plus indoor/daylight use.
- Goal: extract maximum genuine detail, clean color accuracy, low-light SNR, and crisp resolution from this $3 embedded camera module using computational photography on the RTX 3050 laptop.

### Bugs Already Diagnosed & Fixed (Do Not Re-Propose These Basic Fixes)
1. **DMA JPEG Rainbow Tearing (`burst_hdr`):** Solved by dropping `cfg.xclk_freq_hz` from `20 MHz -> 12 MHz`, keeping Wi-Fi SoftAP **off by default** (`WIFI 0`), setting `isValidJpeg()` (`FF D8 ... FF D9` with 16-byte `0x00` DMA tail tolerance) on both ESP32 & Python, and matching `_burst_dims`.
2. **`HD 1280×720` Burst Blackout (`P99 = [17, 21, 20]`):** `OV3660` dropped exposure ~4× when switching from `UXGA` to `HD` mid-burst. Fixed by locking bursts to `g_heroRes` (`1600×1200` `UXGA`) + flushing `4` AEC frames (`55 ms` each) on resolution switches.
3. **`OV3660` Green Shadow Pedestal (`P1 RGB = [0, 44, 0]`) & `100 Hz`/Readout Row Banding:** Solved by running calibration **BEFORE** geometric undistortion, using chroma bilateral smoothing in `YCrCb`, **strict 3-zone sign-gated 1D row de-striping** (`min(|s0|, |s1|, |s2|)` ONLY when left/mid/right thirds agree in sign, `k_v=11` — prevents dark objects/hair from creating horizontal bars across walls/glasses), asymmetric BLC subtraction, Shades-of-Gray (`L^6`) + warm-LED olive-green balance, and a deep-shadow black-point toe.
4. **Hardware Button `btn_live` Stale-Buffer Contamination:** Solved by sending `{"event":"btn_live","count":4}` with a `15 ms` gap before bursting, clearing `_burst_frames` / events atomically on the host, and waiting properly on `_burst_event` + `_audio_event`.
5. **Waxy Blur from Soft `UXGA` JPEGs (`88 KB`):** Lowered `g_heroQuality = 4`, disabled OV3660 on-chip blur/ringing (`set_denoise(0)`, `set_sharpness(0)`), enabled `set_gainceiling(GAINCEILING_16X)`, `set_ae_level(2)`, `set_raw_gma(1)`, removed forced `undistort=35` (default `0` for rectilinear `OV3660`), and added `2×2` Hann-feathered tiled **RTX 3050 `realesr-general-x4v3.onnx`** (`84% AI + 16% natural grain` -> `3200×2400` 7.7 MP, `SNR ~42.7 dB` vs raw `P99 = [78, 79, 76]`).
6. **Motion Blur in Handheld Bursts:** Added **Lucky-Imaging** gating in `merge_burst_frames()` (`cv2.Laplacian` variance threshold `>= 0.70 × max_score` rejects blurred frames, `cv2.findTransformECC` `MOTION_EUCLIDEAN` + `INTER_CUBIC` warp + `(q^1.5) * exp(-(diff/0.055)^2)` ghost-rejected merge).

---

## 3. Current Architecture Pipeline (Where Things Stand Today)

```text
[OV3660 @ 12 MHz XCLK, q=4, denoise=0, sharpen=0, gain=16x, aec2=1, raw_gma=1]
   └─ USB-CDC 16B "CHRM" Packets (0 Flash Writes) ─> [Python Serial CameraHub + 48-frame Live Ring]
         ├─ Live Stream (640x480): fast 256-entry cv2.LUT calibration -> ~126 ms/frame
         ├─ Burst Capture (5x 1600x1200): Laplacian blur rejection -> ECC Euclidean + Cubic merge
         └─ Full Render Pipeline (~7.1–8.1s on RTX 3050):
               1. Sensor Calibration (YCrCb bilateral chroma, strict 3-zone destripe, BLC, L^6 AWB, black toe)
               2. Backlit Gaussian Exposure Fusion (auto triggers if P15 < 0.22 and P96 > 0.72)
               3. Color Science LUT + Highlights/Shadows + OpenCV LAB CLAHE (at 1x resolution)
               4. Tiled DirectML RTX 3050 Inference (realesr-general-x4v3.onnx -> 3200x2400, blend 84/16)
               5. Vignette + Sobel Edge-Masked/Shadow-Protected Sharpen + Organic Film Grain + Frame/Stamp
```

---

## 4. Open Engineering Challenges (What We Want You to Critique & Improve)

Please analyze these **4 concrete technical gaps** and propose actionable, math/code-backed improvements compatible with **`ESP32-S3R8 (8 MB OPI PSRAM)`** and **`RTX 3050 Laptop GPU (4 GB VRAM, DirectML)`**:

### Challenge 1: Eliminating On-Sensor `8-bit JPEG (YCbCr 4:2:2)` Loss Entirely
Right now, `OV3660` compresses frames to 8-bit `YCbCr 4:2:2 JPEG` (~`88–250 KB`) *inside* the sensor/ESP32 before sending over USB-CDC. Even at `quality = 4`, quantization crushes dark shadow tones (`0..79` = ~`6.3` effective bits!) and `4:2:2` halves chroma resolution.
- **Questions for optimization:**
  1. Can we reliably capture **`PIXFORMAT_RAW` (8-bit Bayer `1600×1200` = `1.92 MB`)** or **`PIXFORMAT_RGB565` (`1600×1200` = `3.84 MB`)** on `OV3660` (`esp32-camera` + `8 MB OPI PSRAM`) on-demand when pressing **RAW Capture**, switching cleanly out of `VGA JPEG` live mode (`esp_camera_deinit/init` or register switch) without crashing PSRAM DMA, then transfer `1.92 MB` over USB-CDC (~`2–3s`) for true **16-bit floating-point Bayer demosaicing (`cv2.cvtColor(..., COLOR_Bayer...EA)` / RawTherapee-style edge-directed)** on the laptop?
  2. What are the exact pitfalls of `esp_camera` `PIXFORMAT_RAW` / `PIXFORMAT_GRAYSCALE` / `PIXFORMAT_RGB565` buffer sizing on `OV3660` (`xclk_freq_hz`, `fb_count = 1`, `PCLK` rate)?

### Challenge 2: Pushing Night / Warm-Bulb Low-Light Physics Further (Exposure Bracketing + 50 Hz Anti-Banding + Multi-Frame Drizzle)
- **Slow-Shutter Night Mode (`set_aec_value` & `50 Hz` flicker):** Under a single dim `50 Hz` warm LED bulb (`100 Hz` light ripple), `OV3660` AEC often caps shutter short to keep `30 fps` video, forcing high `16×` analog/digital gain instead of longer exposure (`set_aec_value` up to `1200+`, or OV3660 `0x3a00` night-mode frame-rate divider + `50 Hz` banding filter registers!).
  - *Question:* What are the exact **safe `OV3660` SCCB registers** (e.g. `0x3a00` night-mode/banding, `0x3a02..0x3a19` manual/50Hz band limits, `0x5000..0x5800` ISP bypass) to allow **`~1/8s`–`1/4s` slow-shutter capture** cleanly with `Timer 3s` without triggering `esp_camera`'s missing-`EOI (FF D9)` frame-drop bug?
- **True Exposure-Bracketed HDR+ Burst (`EV -1 / 0 / +2`) vs Single-Exposure Burst:**
  - *Question:* If we bracket exposures (`set_aec_value` `[aec/2, aec, min(max, aec*2), min(max, aec*2.5)]`) across a 5-frame burst cleanly without waiting 3 AEC frames per step, how many dummy frames does `OV3660` actually require after a manual `set_aec_value()` / `set_agc_gain()` call before the new exposure takes effect in sensor readout (`1` or `2` frames)?
- **Multi-Frame Super-Resolution (Google Pixel `Handheld Super-Res / Drizzle`):**
  - *Question:* Given `5–8` sub-pixel shifted frames (`dx, dy` already tracked by `ECC` at `±0.02–15 px`), how should we formulate **kernel-steered sub-pixel splatting / Wiener-like weighted Drizzle onto a `2×` grid (`3200×2400`)** on `Y, Cr, Cb` BEFORE neural restoration so real multi-frame spatial resolution increases rather than hallucinating single-frame detail?

### Challenge 3: Upgrading Neural Restoration Beyond `realesr-general-x4v3.onnx` Within ~1 GB Free VRAM
- `realesr-general-x4v3.onnx` (`4.76 MB`) is a generic single-image super-resolution net trained on synthetic degradations (`RGB -> 4×`). Running `4×` then downsampling `2×` takes **`~7.5s` per capture** on DirectML (`RTX 3050`), and single-frame SR cannot separate true skin pores from JPEG ringing as well as dedicated **denoising / low-light / multi-frame** models.
- **Questions for optimization:**
  1. Are there superior lightweight **FOSS ONNX models** (under `30 MB`, DirectML `DmlExecutionProvider` safe, `< 500 MB` VRAM footprint via tiling) specifically strong at **low-light CMOS denoising + JPEG de-artifacting + skin-faithful restoration** — e.g., `NAFNet` (SIDD / GoPro), `SCUNet` (lightweight), `Restormer-tiny`, `Zero-DCE++` (low-light curve net!), `Retinexformer`, or `CodeFormer`/`GFPGAN` subtle face blend?
  2. Would switching `onnxruntime-directml` to **FP16 ONNX** (or splitting `onnxruntime-gpu` CUDA EP if lightweight) cut our `7.7s` render latency down to **`~1.5–2.5s`** on `RTX 3050` Tensor Cores?
  3. How should **Dark-Frame / Flat-Field Calibration (`capture_dark_frame()`)** be structured (averaging 20 lens-covered frames at max gain to build a persistent per-sensor fixed-pattern noise + green-pedestal calibration map for `CHARM-S3`)?

### Challenge 4: Making `CHARM-S3` Untethered & Portable (Hardware Roadmap Review)
- Future vision: add a small battery, store captures cleanly offline, and offload smoothly to laptop/phone.
- Remember verified `DFR1154` hardware constraints: `VIN` screw port (`3.7–15 V` via `HM6245`, no charger), MicroSD card slot already on board, Type-C port wired as USB Device (no 5V host boost out).
- *Question:* Evaluate the cleanest practical architecture comparing:
  - **(A)** `1S LiPo + TP4056 BMS -> VIN` + saving `RAW/JPEG` burst bursts to **MicroSD** + `USB MSC` / Wi-Fi batch sync to laptop RTX studio, vs
  - **(B)** Replacing `OV3660` module with an **`OV5640` 5 MP AF** DVP module or migrating to **ESP32-P4 / Raspberry Pi Zero 2 W + IMX477 / IMX219 M12 glass lens (`f/1.8`, `650 nm` IR-cut)**.

---

## 5. Response Rules for Answering Ayman / Reviewing AI
- Do **not** invent capabilities `OV3660` (`0x3660`) or `ESP32-S3` `8 MB PSRAM` do not physically support.
- Separate **software/firmware math you can implement today on `DFR1154`** vs **physical optics limits requiring sensor/lens changes**.
- Keep recommendations concrete: cite exact register addresses / `esp_camera` API constraints, exact ONNX model names/sizes/VRAM tiling math, and measurable trade-offs (latency in ms/s, bits/pixel SNR gain, ghosting risk).
