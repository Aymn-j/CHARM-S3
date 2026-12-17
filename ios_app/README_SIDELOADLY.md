# CHARM-S3 Native iOS App — Build `.ipa` on GitHub & Install with Sideloadly

Because Windows cannot run Xcode, this project includes a ready-made **GitHub Actions Apple Silicon (`macos-15`) workflow** that compiles an unsigned **`CHARM-S3.ipa`** for free whenever you push to GitHub.

## 5-Minute Setup (Push → Download `.ipa` → Sideloadly)

1. **Create a new GitHub repo** (e.g. `charm-s3-ios`, public or private — free GitHub accounts include macOS Actions minutes!).
2. **Push the `ios_app` folder** (from PowerShell 5.1 on Windows):
   ```powershell
   Set-Location "c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4\ios_app"
   git init
   git add .
   git commit -m "CHARM-S3 native SwiftUI iOS app v2.0"
   git branch -M main
   git remote add origin https://github.com/<YOUR_USERNAME>/charm-s3-ios.git
   git push -u origin main
   ```
3. **Wait ~2–3 minutes** on GitHub → click the **Actions** tab → open **Build CHARM-S3 iOS IPA (Sideloadly)** → scroll to **Artifacts** → click **`CHARM-S3-iOS-IPA`** to download the zip and extract **`CHARM-S3.ipa`**.
4. **Install on your iPhone using Sideloadly:**
   - Plug your iPhone into Windows via USB.
   - Open **Sideloadly**, drag **`CHARM-S3.ipa`** into the IPA box, enter your Apple ID, and click **Start**.
   - On iPhone: **Settings → General → VPN & Device Management → Trust** your Apple ID (and enable **Developer Mode** under **Privacy & Security** if prompted).
5. **Connect to CHARM-S3:**
   - Connect iPhone Wi-Fi to **`CHARM-MAGPUCK`** (`charm1234`) and open the **CHARM-S3** app!
   - Tap the top-right **Control Center** icon to switch between `http://192.168.4.1`, Bonjour `http://charm.local`, or join your phone hotspot / home Wi-Fi for 24/7 Live Radio & Quran Recitations!

## What the Native App Gives You Over Safari
- **Direct Save to iPhone Photos (`PHPhotoLibrary`)** for 3.15 MP snaps & edited Darkroom photos
- **Native Hardware H.264 `.mp4` Video Recording (`AVAssetWriter`)** straight from Port 81 MJPEG into iPhone Camera Roll (0 bytes ESP32 Flash used!)
- **Instant Metal GPU CoreImage Darkroom** (8 film looks + sliders at 60 FPS)
- **Native ESP32 PDM Mic-Only Lecture WAV Recorder** + iPhone & ESP32 speaker playback
- **Bonjour Auto-Discovery** for `charm.local` + Wi-Fi 2.4 GHz Survey + BLE 5.0 Shutter/Radar
- **Quranly Companion + Calm Mushaf + 24/7 Live Radio** with background audio mode
