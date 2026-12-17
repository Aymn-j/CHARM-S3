# Arduino IDE & CLI Configuration Guide (`DFRobot DFR1154 V1.1`)

Use **exact** settings below before compiling or flashing [`charm_cam_v1_1.ino`](file:///C:/Users/ayman/OneDrive/Documents/proj/ecg/CHARM-S3/charm%20camera/v1.1/firmware/charm_cam_v1_1/charm_cam_v1_1.ino).

---

## 1. Arduino Core Requirement
* **Installed & Verified Core:** `esp32` by Espressif Systems **v3.3.12** (located on this machine in `D:\Arduino15`).
* **Libraries Needed:**
  * All core camera (`esp_camera.h`, `img_converters.h`), Wi-Fi (`WiFi.h`, `WebServer.h`), storage (`FFat.h`, `Preferences.h`), and I2S (`ESP_I2S.h`) libraries are **built directly into ESP32 Core v3.x** — zero external downloads needed for base firmware!

---

## 2. Exact Arduino IDE `Tools` Menu Configuration

| Arduino IDE `Tools` Setting | Exact Value to Select | Why It Is Critical |
| :--- | :--- | :--- |
| **Board** | **`ESP32S3 Dev Module`** | Full parameter control matching `ESP32-S3R8` on `DFR1154` |
| **USB CDC On Boot** | **`Enabled`** | Routes `Serial` directly through the USB Type-C port so laptop receives live frames cleanly without touching `GPIO 43/44` |
| **USB Mode** | **`Hardware CDC and JTAG`** | Allows simultaneous flashing + USB serial debug/streaming |
| **PSRAM** | **`OPI PSRAM`** | **Mandatory!** `DFR1154` uses **8 MB Octal (`OPI`) PSRAM**; leaving it `Disabled` or `QSPI` crashes camera allocation immediately (`0x105` / boot loop) |
| **Flash Size** | **`16MB (128Mb)`** | Matches the onboard `16 MB` SPI Flash chip |
| **Partition Scheme** | **`16M Flash (3MB APP/9.9MB FATFS)`** | Reserves `3 MB` for Wi-Fi/Web/Camera code + **`9.9 MB` `FFat` flash disk** to save standalone photos with **no SD card** |
| **CPU Frequency** | **`240MHz (WiFi)`** | Needed for fast software JPEG compression (`GC2145`) + streaming |
| **Flash Mode** | `QIO 80MHz` | Standard high-speed Flash access on ESP32-S3 |
| **Upload Speed** | `921600` *(drop to `460800` if flaky cable)* | Fast USB upload |
| **Port** | Select COM port (`USB JTAG/serial debug unit`) | Look under Ports while plugged into Type-C |

---

## 3. Exact `arduino-cli` FQBN String (Used by `FLASH_CAMERA.bat`)

```text
esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=hwcdc,PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,CPUFreq=240
```

*(Note: On this Windows PC, ESP32 packages live in `D:\Arduino15`. `FLASH_CAMERA.bat` automatically sets `ARDUINO_DIRECTORIES_DATA=D:\Arduino15` so `arduino-cli` resolves `esp32:esp32@3.3.12` cleanly without breaking existing `AppData` symlinks.)*

---

## 4. Enter Bootloader Mode Manually (Only If Auto-Reset Fails Once)
If upload ever stalls on `"Connecting........"`:
1. Hold the **`BOOT`** button (`GPIO 0`, visible on the back PCB).
2. Tap and release **`RST`**, then release **`BOOT`**.
3. Click Upload in Arduino IDE / re-run `FLASH_CAMERA.bat`, then press **`RST`** once after flashing completes.

---

## 5. Wi-Fi + USB Dual Mode
* **USB Mode (`Default & Zero Setup`):** Plug Type-C cable into laptop, close Arduino Serial Monitor, double-click `START_CHARM_CAM.bat`. The Python studio grabs the USB port automatically and displays your live stream + shutter controls immediately.
* **Wi-Fi Mode (Optional / Untethered Phone Preview):** The camera simultaneously starts SoftAP **`CHARM-S3-CAM`** (password `charm1234`, IP `192.168.4.1`) or connects to configured hotspot credentials, exposing `/stream` and `/capture`.
