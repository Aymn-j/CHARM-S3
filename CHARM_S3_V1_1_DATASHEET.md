# CHARM-S3 Hardware & Optical Datasheet — `DFR1154` Reference (`v1.1 / v1.2 / v1.3`)

> [!NOTE]
> Hardware, pinout, and optical specs below apply identically to `v1.1`, `v1.2`, and `v1.3`. For `v1.3` optimizations, filter fixes, Bracket HDR, Person Sentry v2, Timelapse, and Pro HUD details, see [`CHARM_S3_V1_3_RELEASE_GUIDE.md`](file:///c:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.3/CHARM_S3_V1_3_RELEASE_GUIDE.md).

**Target Hardware:** `DFRobot ESP32-S3 AI Camera Module (SKU: DFR1154 — V1.1 GC2145 Revision)`  
**System Name:** `CHARM-S3 / charm camera v1.1` (Computational Handheld & Retro-Media Studio)  
**Companion Host:** Windows / Linux Laptop via **USB Type-C (`USB-CDC` High-Speed Stream)** + **Wi-Fi SoftAP/Station (`HTTP MJPEG + REST`)**

---

## 1. System Architecture Overview

`CHARM-S3 v1.1` separates real-time optical capture from heavy computational photography:
1. **On-Device Edge Node (`DFRobot ESP32-S3R8`):** Captures uncompressed `YCbCr422`/`RGB565` frames from the `GC2145` CMOS sensor into **`8 MB` Octal PSRAM**, software-encodes JPEG frames (`frame2jpg()`), controls `940 nm` IR flash (`GPIO 47`), listens for physical shutter presses (`BOOT / GPIO 0`), plays mechanical shutter audio via **`MAX98357` I2S speaker**, captures **`8 kHz` PDM mic** clips (`MSM261DGT003`), and streams live frames + bursts cleanly to the laptop over **USB Type-C (`USB-CDC`)** AND/OR **Wi-Fi**.
2. **Laptop Computational Studio (FastAPI + NumPy/SciPy/Pillow + React UI):** Maintains a continuous **3-second Live Photo ring buffer** in RAM, runs **multi-frame Burst Merge denoising** ("Pixel-inspired HDR+ stacking"), **radial fisheye undistortion**, **`IR940` color matrix correction**, **vintage film emulation LUTs** (`Kodak '94`, `CCD 2002`, `IR-Noir 940`, `Polaroid Fade`, `Pixel HDR+`), non-destructive manual editing sliders, and Apple-style **Live Photo** playback/export.

---

## 2. Verified Hardware Specifications (`DFR1154 V1.1`)

| Subsystem | Specification | Measured / Datasheet Value |
| :--- | :--- | :--- |
| **Main SoC** | Espressif `ESP32-S3R8` | Dual-core Xtensa LX7 @ `240 MHz`, `512 KB` internal SRAM, AI vector instructions |
| **Memory & Storage** | Onboard Flash + PSRAM | **`16 MB` SPI Flash** (`9.9 MB` user `FFat` partition) + **`8 MB` Octal PSRAM (`OPI`)** + onboard MicroSD slot |
| **Wireless Radio** | `2.4 GHz` RF | Wi-Fi `802.11 b/g/n` + Bluetooth 5.0 LE via onboard SMD ceramic chip antenna |
| **Image Sensor (`V1.1`)** | GalaxyCore **`GC2145`** | `1/5"` CMOS, **`1616 × 1232` (2.0 MP UXGA)** active array, **`1.75 µm × 1.75 µm`** pixels, rolling shutter |
| **Sensor Optics** | Fixed Prime (`2G2P+IR940`) | **`0.95 mm` EFL**, **`F/2.4 ± 5%`**, **`160°` FOV**, **`< 30%` barrel distortion**, no IR-cut filter (`940 nm` IR pass) |
| **Sensor Sensitivity** | Low-Light / Noise | Sensitivity **`1200 mV/(Lux·s)`**, `SNR10 < 70 Lux`, Dark current **`4.2 mV/s`**, `30 fps` max DVP |
| **Sensor Output Formats** | Hardware Pixel Formats | `YCbCr4:2:2`, `RGB565`, `Raw Bayer` *(NO on-chip JPEG encoder — software-compressed in ESP32 PSRAM)* |
| **IR Illumination** | Front LED Ring | 4× **`940 nm`** IR LEDs controlled via **`GPIO 47`** |
| **Microphone** | **`MSM261DGT003`** MEMS | Top-ported digital **PDM** mic, **`64 dB(A)` SNR** (@ `2.4 MHz` clock), `0.1%` THD, `120 dB SPL` AOP |
| **Speaker Amplifier** | **`MAX98357`** Class-D I2S | Integrated mono speaker driver via MX1.25 plug (`BCLK=45`, `LRCLK=46`, `DOUT=42`) |
| **Ambient Light Sensor** | **`LTR-308`** | Onboard digital Lux sensor sharing camera SCCB/I2C lines (`GPIO 8 / GPIO 9`) |
| **Power Inputs** | Dual Input | USB Type-C (`5 V`) or `VIN` screw terminal (**`3.7 V – 15 V` DC** via onboard `HM6245` buck converter) |
| **Dimensions** | Compact PCB | `42 × 42 mm` (`1.65" × 1.65"`) |

*(Note: Some DFR1154 batches ship with an **`OV3660` (`3 MP`, `1.4 µm`, `F/2.0`, `< 8%` distortion)** sensor; the `v1.1` hardware photo verified `GC2145`, and `esp_camera` auto-detects `GC2145_PID = 0x2145` cleanly.)*

---

## 3. Verified Pin Allocation Table (`DFR1154 V1.1`)

| Interface | Function | ESP32-S3 GPIO |
| :--- | :--- | :--- |
| **GC2145 DVP Camera** | `XCLK` / `PCLK` | `GPIO 5` / `GPIO 15` |
| **GC2145 DVP Camera** | `VSYNC` / `HREF` | `GPIO 1` / `GPIO 2` |
| **GC2145 DVP Camera** | `SIOD (SDA)` / `SIOC (SCL)` | `GPIO 8` / `GPIO 9` |
| **GC2145 DVP Camera** | Data `Y9..Y2` (`D7..D0`) | `4, 6, 7, 14, 17, 21, 18, 16` |
| **IR Fill & Indicators** | `940 nm` IR LEDs / Status LED | `GPIO 47` / `GPIO 3` |
| **User Input** | Shutter (`BOOT` button, active LOW) | `GPIO 0` |
| **PDM Microphone** | `CLK` / `DATA` | `GPIO 38` / `GPIO 39` |
| **MAX98357 Speaker Amp** | `BCLK` / `LRCLK` / `DIN` | `GPIO 45` / `GPIO 46` / `GPIO 42` |
| **External Gravity Port** | `TX` / `RX` (`3.3 V` logic) | `GPIO 43` (`43/T`) / `GPIO 44` (`44/R`) |

---

## 4. Storage Math: Raw Frame Size, JPEG Size & Live Photos

Because `GC2145` has **no on-sensor JPEG compressor**, raw pixel frames first land in `8 MB` Octal PSRAM before software JPEG encoding (`fmt2jpg()` / `frame2jpg()`):

| Resolution Mode | Dimensions | Raw `RGB565/YUV422` (`PSRAM`) | Typical JPEG Size (`q = 10..14`) | Typical Stream Rate (`USB-CDC` / `Wi-Fi`) | Fits in `9.9 MB` Onboard `FFat` (No SD)? |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`QVGA`** | `320 × 240` | `153.6 KB` | **`12 – 30 KB`** | `18 – 28 FPS` | ~330 – 800 shots |
| **`VGA`** *(Live Default)* | `640 × 480` | `614.4 KB` | **`35 – 95 KB`** | **`10 – 16 FPS`** | ~100 – 250 shots |
| **`SVGA`** | `800 × 600` | `960.0 KB` | `55 – 140 KB` | `7 – 12 FPS` | ~70 – 170 shots |
| **`HD`** | `1280 × 720` | `1.84 MB` | `80 – 190 KB` | `3 – 6 FPS` | ~50 – 115 shots |
| **`UXGA` (`2.0 MP` Still)** | `1600 × 1200` | `3.84 MB` | **`130 – 350 KB`** | `1 – 3 FPS` *(Snapshot)* | ~28 – 75 shots |

* **Why Live View uses `VGA` while Capture snaps `UXGA` (`2 MP`):** Streaming `3.84 MB` raw frames to JPEG at `UXGA` runs ~`1.5–3 FPS` due to CPU JPEG compression, whereas streaming `VGA (640×480)` feels fluid at `10–16 FPS` and automatically switches up to **`1600×1200 (2.0 MP)`** when you hit **Capture / Burst**!
* **Apple-Style Live Photo Budget:** The Python studio keeps a rolling **~2.5-second circular buffer** (~`24–36` `VGA` frames = ~`1.5–2.5 MB` transient RAM) alongside a high-res `2.0 MP` hero snap captured at `t = 0`. Exporting an **Animated WebP / GIF + Hero JPEG** pair averages `~450 KB – 1.2 MB` on disk cleanly with **zero SD card required**.

---

## 5. Honest Optical Comparison: Why `GC2145` ≠ Google Pixel 1 — And How Computational ISP Bridges the Gap

| Factor | Google Pixel 1 (2016) | `DFR1154 GC2145` Raw Sensor | How `CHARM-S3` Fixes / Embraces It |
| :--- | :--- | :--- | :--- |
| **Optics & Focal Length** | Multi-element `~4.7 mm` (`26 mm` eq.) rectilinear + **`650 nm` IR-cut** | **`0.95 mm`** ultra-wide **`160°`** fisheye (`< 30%` barrel distortion), **`IR940`** no daylight IR-cut | Optional **`k1/k2` radial undistort** in Python ISP to straighten curved walls/doorframes, plus **IR-cut Color Matrix** (or lean into **`940 nm` Night-Vision Film**!). |
| **Pixel Count & Sensor** | `12.3 MP` Sony IMX378 (`1/2.3"`, **`1.55 µm`**) | `2.0 MP` `GC2145` (`1/5"`, `1.75 µm`) | Software cannot invent optical megapixels above `1600×1200`. We **can** drastically boost per-pixel clarity! |
| **Secret Sauce** | **HDR+ Zero-Shutter-Lag Multi-Frame Merge** | Single-frame rolling shutter has noticeable low-light noise | **Pixel-Inspired Multi-Frame Burst Mode:** ESP32 captures **4–6 consecutive frames**, Python aligns small hand shake via phase/block registration & merges frames (`sqrt(N)` SNR boost) + **CLAHE micro-contrast** + unsharp mask! |

---

## 6. Binary USB-CDC Serial Framing Protocol (Laptop $\leftrightarrow$ Camera)

`CHARM-S3` runs **custom binary packets over `USB-CDC`** (`Serial` at full USB speed) alongside optional `Wi-Fi` HTTP/MJPEG:

### Device $\to$ Host Packet Format
```text
[4B Sync: "CHRM"] [1B Type] [1B Flags] [2B Width] [2B Height] [2B Sequence] [4B PayloadLen LE] [Payload Bytes...]
```
* `Type = 0x01`: Live Preview JPEG Frame (`VGA` stream)
* `Type = 0x02`: High-Res Snapshot JPEG (`UXGA 2 MP` or `HD`)
* `Type = 0x03`: Multi-Frame Burst Member JPEG (`Flags` = frame index `0..N-1`)
* `Type = 0x10`: JSON Telemetry Status (`lux`, `ir`, `res`, `fps`, `heap`, `psram`, `wifi_ip`, `mode`)

### Host $\to$ Device Control Commands (Newline-terminated ASCII over USB or HTTP REST)
* `SNAP\n` $\to$ Temporarily step up to `UXGA (1600×1200)` (or selected resolution), snap hero JPEG, play mechanical shutter click on `MAX98357`, return to live preview.
* `BURST <N>\n` $\to$ Capture `N` rapid frames (`4–6`) at `HD/UXGA` for Pixel-style multi-frame merge.
* `IR 0|1\n` $\to$ Toggle `GPIO 47` (`940 nm` IR Fill LEDs).
* `EXP <-2..2>\n`, `CONTRAST <-2..2>\n`, `GAIN <0..30>\n`, `RES <qvga|vga|svga|hd|uxga>\n`
* `CHIME\n` $\to$ Play short I2S shutter chime on `MAX98357` speaker (`42/45/46`).
