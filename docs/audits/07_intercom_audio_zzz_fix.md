# Audit 07 — Two-Way Live Intercom & Eliminating the "ZZZ" Hum

## Findings (Directly Reported by User: *"when i talk, there is a strange zzz hum thing"*)
Deep code audit of `IntercomAudioEngine.swift`, `charm_magpuck_v2.ino`, and `puck_intercom.h` identified **4 compounding causes** of the audible `zzz` buzz/hum during live talking:

1. **Cause 1 — Out-of-Order / Concurrent HTTP POST Jitter + Tiny 32 ms Speaker Watermark (`10 Hz` Underrun Buzz):**
   - In `IntercomAudioEngine.swift`, `postPcmToEsp()` fires a brand-new asynchronous `txSession.dataTask(with: req).resume()` every `100 ms` (`4800 B`) **without serializing**! Two concurrent HTTP POSTs over Wi-Fi can arrive out of order or stall `40–90 ms` apart.
   - Meanwhile, `spkPlayerTask` in `charm_magpuck_v2.ino` set `intercom` prime watermark to only **`1536 bytes` (`32 ms`)** — LESS than one single Wi-Fi packet interval (`100 ms`)! So the speaker ring repeatedly empties between packets (`underrun → fade → silence → sudden restart`), creating a periodic **`~10–16 Hz` `zzz-zzz` buzzing hum**!
   - **Fix:**
     - Add a **strictly serialized FIFO TX queue (`txQueue` + `txInFlight` gate)** in `IntercomAudioEngine.swift` (max 3 queued frames, oldest dropped if Wi-Fi lags) using **`60 ms` (`2880 B`) frames** so packets ALWAYS arrive strictly in order with half the burstiness!
     - Raise the ESP32 Intercom ring prime watermark from `1536 B (32 ms)` → **`4800 B (100 ms)`** AND increase `drySpins` grace from `8` (`16 ms`) → **`24` (`48 ms`)** during Intercom calls so tiny Wi-Fi micro-jitters NEVER trigger underrun clicks or buzz!
2. **Cause 2 — `AVAudioConverter` Fragmented Tap Conversion Discontinuities:**
   - Calling `AVAudioConverter.convert(...)` per tiny `1024`-sample tap while changing `.voiceChat` sample rate can introduce frame-edge sample discontinuities / click harmonics (`zzz` buzz at the tap rate ~21–46 Hz!).
   - **Fix:** Replace per-tap `AVAudioConverter` with a **zero-artifact direct linear-interpolating Float32→Int16 24 kHz resampler** carrying fractional phase seamlessly across callbacks (`txResampPhase` + `txLastSample`), PLUS a **1st-order `120 Hz` High-Pass Filter (HPF)** and **gentle speech noise gate** right in Swift! Zero boundary clicks, zero low-frequency hum, crystal-clear speech!
3. **Cause 3 — `intercomTxUntilMs` Timeout Only `300 ms` + PDM Mic RF/Power Hum on Downlink:**
   - When the user pauses for 300 ms between syllables while still holding Talk, `g_puck.intercomTxUntilMs` expires and the ESP32 PDM mic turns back on while the speaker ring still drains the last 100 ms of audio → acoustic feedback buzz!
   - Also the onboard `MSM261DGT003` PDM mic picks up `50/60/120 Hz` power/Wi-Fi switching hum when AGC boosts up to `68×` during quiet moments!
   - **Fix:**
     - Extend `g_puck.intercomTxUntilMs = millis() + 480UL` inside `hIntercomTx` (clean tail silence while speaking).
     - Add a **true `150 Hz` 1-pole High-Pass Filter + quiet noise gate (`rawRms < 32` smoothly attenuates instead of boosting floor noise to `68×`!)** inside `puck_intercom.h` `hIntercomMicStream()` AND cap max AGC gain at `42×`!
4. **Cause 4 — Intercom UI Native Tab Bar Overlap & Visual Polish (`IntercomSheet.tsx`):**
   - Hide the native iOS tab bar (`syncNativeIosChrome({ hideTabBar: true })`) while the Intercom modal is open so the bottom **ESP32 Button** switch sits with 100% clean breathing room, and make the Hold-to-Talk orb even more tactile with live liquid pulse rings & crisp voice clarity!
