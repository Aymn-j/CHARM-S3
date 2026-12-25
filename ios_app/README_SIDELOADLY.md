# CHARM-S3 Native iOS & Apple Watch App — Build `.ipa` on GitHub & Install with Sideloadly

Because Windows cannot run Xcode, this repository includes an automated **GitHub Actions workflow** that:
1. Compiles the latest **ESP32-S3 Puck firmware** and bundles it directly inside the iOS app for **one-tap wireless updates** (`Settings → Update Puck Wirelessly`).
2. Compiles the unsigned **iPhone + Apple Watch `.ipa`** on Apple Silicon (`macos-26` / Xcode 26).

## Quick Setup (Push → Download `.ipa` → Sideloadly)

1. Push changes to GitHub (`main` branch).
2. Open the **Actions** tab → open the latest **Build CHARM-S3 iOS IPA (Sideloadly)** run → scroll to **Artifacts** → download **`CHARM-S3-Attempt-<number>`** and extract the `.ipa`.
3. **Install on iPhone using Sideloadly:**
   - Connect your iPhone via USB.
   - Drag the `.ipa` into **Sideloadly**, enter your Apple ID, and click **Start**.
   - On iPhone: **Settings → General → VPN & Device Management → Trust** your Apple ID (and enable **Developer Mode** under **Privacy & Security** if prompted).
4. **Connect to CHARM-S3:**
   - Join the **`CHARM-MAGPUCK`** Wi-Fi network (default password `charm1234`) and open **CHARM-S3**.
   - In **Settings → Home Wi-Fi & Hotspot**, you can customize the hotspot name/password or join your home Wi-Fi so the puck is reachable at `http://charm.local`.

## Important Note About Apple Watch & Free Apple IDs (Sideloadly)

- The `.ipa` built by GitHub Actions includes the full embedded **Apple Watch companion app** (`CHARMS3Watch.app`).
- **Free Apple ID limitation:** Apple restricts **free** personal signing certificates (used by Sideloadly on Windows) from provisioning embedded **watchOS companion apps** and **VoIP/PushKit entitlements**. Because of this, Sideloadly strips or skips the Watch companion when signing with a free Apple ID, and the app won't appear in the iPhone Watch app under a free account.
- **How to install on Apple Watch:** Sign and install with a **paid Apple Developer account** ($99/yr) via Sideloadly or Xcode on a Mac.
- **Lock Screen Doorbell Alerts under a Free Apple ID:** Incoming CallKit doorbell ringing works while the app is active or polling in the foreground/background; remote push wake-ups while the app is fully closed require APNs/PushKit with a paid Developer account.
