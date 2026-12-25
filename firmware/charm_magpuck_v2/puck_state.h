#pragma once
/*
 * CHARM MagPuck v2.0 — Unified State, NVS Persistence, FFat/MicroSD Vault & IMA ADPCM
 */
#include <Arduino.h>
#include <Preferences.h>
#include <FS.h>
#include <FFat.h>
#include <SD.h>
#include <SPI.h>

// MicroSD SPI pins on DFRobot DFR1154 (ESP32-S3 FSPI)
#define PUCK_SD_CS   10
#define PUCK_SD_MOSI 11
#define PUCK_SD_SCK  12
#define PUCK_SD_MISO 13

enum PuckBleMode : uint8_t {
  BLE_MODE_OFF   = 0,
  BLE_MODE_HID   = 1,  // BLE Phone Camera Shutter & Media Remote
  BLE_MODE_RADAR = 2,  // Passive BLE Proximity Radar & Presence Auto-Disarm
};

struct PuckState {
  // Wi-Fi & Security (FW9 + Guest Captive Portal)
  bool     wifiBootOn    = true;   // Standalone phone mode enabled by default
  bool     wifiStaOk     = false;
  bool     wifiApActive  = false;
  String   staSsid       = "";
  String   staPass       = "";
  String   apSsid        = "CHARM";
  String   apPass        = "charm1234";
  uint8_t  apChannel     = 6;
  String   apiToken      = "";
  bool     apiTokenEnforced = false;
  bool     captivePortalOn = true;
  String   ownerPin      = "1234";
  String   ipStr         = "0.0.0.0";
  int32_t  rssiDbm       = 0;

  // Home Assistant MQTT (FW11)
  bool     mqttEnabled   = false;
  String   mqttHost      = "";
  uint16_t mqttPort      = 1883;
  String   mqttUser      = "";
  String   mqttPass      = "";

  // Audio & Standalone Radio
  uint8_t  spkVolume     = 78;     // 0..100 hardware gain ramp target
  volatile bool radioPlaying   = false;
  volatile bool radioBuffering = false;
  volatile bool radioStopReq   = false;
  String   radioTitle    = "";
  String   radioArtist   = "";
  String   radioTrackId  = "";
  String   radioUrl      = "";
  String   radioError    = "";
  uint32_t radioStartMs  = 0;
  uint8_t  liveBars[16]  = {0};

  // Storage (SD if present, else 9MB FFat)
  bool     sdMounted     = false;
  bool     ffatMounted   = false;
  uint32_t storageUsedKb = 0;
  uint32_t storageTotKb  = 0;
  uint32_t photoCounter  = 1;

  // Standalone Sentry + BLE Presence Auto-Disarm
  bool     sentryArmed       = false;
  bool     sentryPassive     = false;      // Phone Vision owns sentry while actively streaming
  bool     sentryDisarmedBle = false;
  uint16_t sentryCooldownS   = 12;
  String   sentrySensitivity = "balanced"; // "low" | "balanced" | "high"
  String   sentryZone        = "full";     // "full" | "left" | "center" | "right"
  String   sentryCapMode     = "photo";    // "photo" | "live_photo"
  bool     sentryChime       = true;
  bool     sentryShowBoxes   = true;
  uint8_t  sentryMotionPct   = 0;
  uint32_t sentryTriggers    = 0;
  uint32_t lastMotionMs      = 0;
  uint32_t lastSosMs         = 0;
  String   lastSavedPhoto    = "";
  String   sentryEvPhoto[6];
  String   sentryEvReason[6];
  uint8_t  sentryEvMotion[6] = {0};
  uint32_t sentryEvTs[6]     = {0};
  uint8_t  sentryEvCount     = 0;

  // Standalone PDM Mic-Only Lecture WAV Recorder
  volatile bool lecRecording = false;
  volatile bool lecStopReq   = false;
  String   lecTitle          = "";
  String   lecId             = "";
  uint32_t lecStartMs        = 0;
  uint32_t lecBytes          = 0;
  float    lecRmsPct         = 0.0f;
  float    lecPeakPct        = 0.0f;
  float    lecPeakDb         = -60.0f;
  uint32_t lecCounter        = 1;

  // BLE 5.0
  PuckBleMode bleMode        = BLE_MODE_OFF;
  bool     bleConnected      = false;
  String   bleOwnerMatch     = "";   // Substring of owner device name or MAC
  int8_t   bleDisarmRssi     = -68;  // Disarm Sentry when owner is closer than this
  int8_t   bleOwnerLastRssi  = -127;
  uint32_t bleOwnerLastSeenMs = 0;
  // Two-Way Real-Time Intercom / Doorbell Telecom
  volatile bool     intercomActive     = false;
  volatile bool     intercomRinging    = false;
  volatile uint32_t intercomRingSeq    = 0;
  volatile uint32_t intercomRingMs     = 0;
  volatile uint32_t intercomTxUntilMs  = 0;
  volatile uint8_t  intercomMicLevel   = 0;
  bool              intercomButtonMode = false; // true = 1-press button rings Intercom; double-tap ALWAYS rings!

  // System Health & Thermal Guard
  float    chipTempC         = 0.0f;
  bool     thermalThrottle   = false;
};

static PuckState g_puck;
static Preferences g_prefs;

static inline fs::FS *puckFS() {
  if (g_puck.sdMounted) return &SD;
  if (g_puck.ffatMounted) return &FFat;
  return nullptr;
}

static inline const char *puckStorageName() {
  if (g_puck.sdMounted) return "microsd";
  if (g_puck.ffatMounted) return "ffat_9mb";
  return "host_offload";
}

static void refreshStorageStats() {
  if (g_puck.sdMounted) {
    g_puck.storageTotKb  = (uint32_t)(SD.totalBytes() / 1024ULL);
    g_puck.storageUsedKb = (uint32_t)(SD.usedBytes() / 1024ULL);
  } else if (g_puck.ffatMounted) {
    g_puck.storageTotKb  = (uint32_t)(FFat.totalBytes() / 1024ULL);
    g_puck.storageUsedKb = (uint32_t)(FFat.usedBytes() / 1024ULL);
  } else {
    g_puck.storageTotKb  = 0;
    g_puck.storageUsedKb = 0;
  }
}

static void loadPuckPrefs() {
  if (!g_prefs.begin("charm_v2", true)) return;
  g_puck.staSsid       = g_prefs.getString("ssid", "");
  g_puck.staPass       = g_prefs.getString("pass", "");
  g_puck.apSsid        = g_prefs.getString("ap_ssid", "CHARM");
  if (g_puck.apSsid.length() == 0) g_puck.apSsid = "CHARM";
  g_puck.apPass        = g_prefs.getString("ap_pass", "charm1234");
  if (g_puck.apPass.length() > 0 && g_puck.apPass.length() < 8) g_puck.apPass = "charm1234";
  g_puck.apiToken      = g_prefs.getString("api_tok", "");
  g_puck.apiTokenEnforced = g_prefs.getBool("tok_enf", false);
  g_puck.captivePortalOn = g_prefs.getBool("portal_on", true);
  g_puck.ownerPin      = g_prefs.getString("owner_pin", "1234");
  if (g_puck.ownerPin.length() < 4) g_puck.ownerPin = "1234";
  g_puck.mqttEnabled   = g_prefs.getBool("mqtt_en", false);
  g_puck.mqttHost      = g_prefs.getString("mqtt_host", "");
  g_puck.mqttPort      = g_prefs.getUShort("mqtt_port", 1883);
  g_puck.mqttUser      = g_prefs.getString("mqtt_user", "");
  g_puck.mqttPass      = g_prefs.getString("mqtt_pass", "");
  g_puck.spkVolume     = (uint8_t)constrain((int)g_prefs.getUChar("vol", 78), 0, 100);
  g_puck.wifiBootOn    = g_prefs.getBool("wifi_boot", true);
  g_puck.photoCounter      = g_prefs.getUInt("pseq", 1);
  g_puck.lecCounter        = g_prefs.getUInt("lseq", 1);
  g_puck.bleMode           = (PuckBleMode)constrain((int)g_prefs.getUChar("ble_mode", 0), 0, 2);
  g_puck.bleOwnerMatch     = g_prefs.getString("ble_owner", "");
  g_puck.bleDisarmRssi     = (int8_t)constrain((int)g_prefs.getChar("ble_rssi", -68), -95, -35);
  g_puck.sentryArmed       = g_prefs.getBool("sentry", false);
  g_puck.sentryCooldownS   = (uint16_t)constrain((int)g_prefs.getUShort("s_cd", 12), 4, 120);
  g_puck.sentrySensitivity = g_prefs.getString("s_sens", "balanced");
  g_puck.sentryZone        = g_prefs.getString("s_zone", "full");
  g_puck.sentryCapMode     = g_prefs.getString("s_mode", "photo");
  g_puck.sentryChime       = g_prefs.getBool("s_chime", true);
  g_puck.sentryShowBoxes   = g_prefs.getBool("s_box", true);
  g_puck.intercomButtonMode = g_prefs.getBool("ic_btn", false);
  g_prefs.end();

  // FW9: Generate persistent per-device random API token on first boot
  if (g_puck.apiToken.length() < 16) {
    char tok[25];
    snprintf(tok, sizeof(tok), "%08lx%08lx%08lx",
             (unsigned long)esp_random(), (unsigned long)esp_random(), (unsigned long)esp_random());
    g_puck.apiToken = String(tok);
    if (g_prefs.begin("charm_v2", false)) {
      g_prefs.putString("api_tok", g_puck.apiToken);
      g_prefs.end();
    }
  }
}

static void savePuckApPrefs(const String &apSsid, const String &apPass, bool updateEnf = false, bool enforceTok = false) {
  if (apSsid.length() > 0) g_puck.apSsid = apSsid;
  if (apPass.length() >= 8) g_puck.apPass = apPass;
  if (updateEnf) g_puck.apiTokenEnforced = enforceTok;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putString("ap_ssid", g_puck.apSsid);
    g_prefs.putString("ap_pass", g_puck.apPass);
    if (updateEnf) g_prefs.putBool("tok_enf", g_puck.apiTokenEnforced);
    g_prefs.end();
  }
}

static void savePuckMqttPrefs(bool enabled, const String &host, uint16_t port, const String &user, const String &pass) {
  g_puck.mqttEnabled = enabled;
  g_puck.mqttHost = host;
  g_puck.mqttPort = (port == 0) ? 1883 : port;
  g_puck.mqttUser = user;
  g_puck.mqttPass = pass;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putBool("mqtt_en", g_puck.mqttEnabled);
    g_prefs.putString("mqtt_host", g_puck.mqttHost);
    g_prefs.putUShort("mqtt_port", g_puck.mqttPort);
    g_prefs.putString("mqtt_user", g_puck.mqttUser);
    g_prefs.putString("mqtt_pass", g_puck.mqttPass);
    g_prefs.end();
  }
}

static void savePuckPortalPrefs(bool enabled, const String &pin) {
  g_puck.captivePortalOn = enabled;
  if (pin.length() >= 4) g_puck.ownerPin = pin;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putBool("portal_on", g_puck.captivePortalOn);
    g_prefs.putString("owner_pin", g_puck.ownerPin);
    g_prefs.end();
  }
}

static void factoryResetPuckWifiAndAuth() {
  g_puck.staSsid = "";
  g_puck.staPass = "";
  g_puck.apSsid = "CHARM";
  g_puck.apPass = "charm1234";
  g_puck.apiTokenEnforced = false;
  g_puck.captivePortalOn = true;
  g_puck.ownerPin = "1234";
  char tok[25];
  snprintf(tok, sizeof(tok), "%08lx%08lx%08lx",
           (unsigned long)esp_random(), (unsigned long)esp_random(), (unsigned long)esp_random());
  g_puck.apiToken = String(tok);
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putString("ssid", "");
    g_prefs.putString("pass", "");
    g_prefs.putString("ap_ssid", g_puck.apSsid);
    g_prefs.putString("ap_pass", g_puck.apPass);
    g_prefs.putString("api_tok", g_puck.apiToken);
    g_prefs.putBool("tok_enf", false);
    g_prefs.end();
  }
}

static void savePuckIntercomBtnPref(bool onePressCall) {
  g_puck.intercomButtonMode = onePressCall;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putBool("ic_btn", onePressCall);
    g_prefs.end();
  }
}

static void savePuckWifiPrefs(const String &ssid, const String &pass) {
  g_puck.staSsid = ssid;
  g_puck.staPass = pass;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putString("ssid", ssid);
    g_prefs.putString("pass", pass);
    g_prefs.putBool("wifi_boot", true);
    g_prefs.end();
  }
}

static void savePuckVolumePref(uint8_t vol) {
  g_puck.spkVolume = constrain((int)vol, 0, 100);
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putUChar("vol", g_puck.spkVolume);
    g_prefs.end();
  }
}

static void savePuckBlePrefs(PuckBleMode mode, const String &ownerMatch, int8_t rssiThresh) {
  g_puck.bleMode = mode;
  g_puck.bleOwnerMatch = ownerMatch;
  g_puck.bleDisarmRssi = constrain((int)rssiThresh, -95, -35);
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putUChar("ble_mode", (uint8_t)mode);
    g_prefs.putString("ble_owner", g_puck.bleOwnerMatch);
    g_prefs.putChar("ble_rssi", g_puck.bleDisarmRssi);
    g_prefs.end();
  }
}

static void savePuckSentryPref(bool armed) {
  g_puck.sentryArmed = armed;
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putBool("sentry", armed);
    g_prefs.putUShort("s_cd", g_puck.sentryCooldownS);
    g_prefs.putString("s_sens", g_puck.sentrySensitivity);
    g_prefs.putString("s_zone", g_puck.sentryZone);
    g_prefs.putString("s_mode", g_puck.sentryCapMode);
    g_prefs.putBool("s_chime", g_puck.sentryChime);
    g_prefs.putBool("s_box", g_puck.sentryShowBoxes);
    g_prefs.end();
  }
}

static void recordSentryEvent(const String &photoName, const String &reason, uint8_t motionPct) {
  if (photoName.length() == 0) return;
  for (int i = 5; i >= 1; i--) {
    g_puck.sentryEvPhoto[i]  = g_puck.sentryEvPhoto[i - 1];
    g_puck.sentryEvReason[i] = g_puck.sentryEvReason[i - 1];
    g_puck.sentryEvMotion[i] = g_puck.sentryEvMotion[i - 1];
    g_puck.sentryEvTs[i]     = g_puck.sentryEvTs[i - 1];
  }
  g_puck.sentryEvPhoto[0]  = photoName;
  g_puck.sentryEvReason[0] = reason;
  g_puck.sentryEvMotion[0] = motionPct;
  g_puck.sentryEvTs[0]     = millis() / 1000UL;
  if (g_puck.sentryEvCount < 6) g_puck.sentryEvCount++;
}

static void initPuckStorage() {
  // 1) Try optional MicroSD card on SPI (GPIO 10/11/12/13) without blocking boot
  SPI.begin(PUCK_SD_SCK, PUCK_SD_MISO, PUCK_SD_MOSI, PUCK_SD_CS);
  if (SD.begin(PUCK_SD_CS, SPI, 16000000)) {
    if (SD.cardType() != CARD_NONE) {
      g_puck.sdMounted = true;
      if (!SD.exists("/photos"))   SD.mkdir("/photos");
      if (!SD.exists("/audio"))    SD.mkdir("/audio");
      if (!SD.exists("/lectures")) SD.mkdir("/lectures");
    } else {
      SD.end();
    }
  }
  // 2) Always mount onboard 9MB FFat partition (app3M_fat9M_16MB) as built-in pocket vault
  if (!g_puck.sdMounted) {
    if (FFat.begin(true)) {
      g_puck.ffatMounted = true;
      if (!FFat.exists("/photos"))   FFat.mkdir("/photos");
      if (!FFat.exists("/audio"))    FFat.mkdir("/audio");
      if (!FFat.exists("/lectures")) FFat.mkdir("/lectures");
    }
  }
  refreshStorageStats();
}

static bool isSafeVaultName(const String &nm) {
  if (nm.length() < 3 || nm.length() > 64) return false;
  if (nm.indexOf("..") >= 0 || nm.indexOf('/') >= 0 || nm.indexOf('\\') >= 0) return false;
  for (size_t i = 0; i < nm.length(); i++) {
    char c = nm[i];
    bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.';
    if (!ok) return false;
  }
  return true;
}

static void pruneOldestPhotoIfFull(size_t needBytes) {
  fs::FS *fs = puckFS();
  if (!fs) return;
  refreshStorageStats();
  uint32_t freeKb = (g_puck.storageTotKb > g_puck.storageUsedKb)
                        ? (g_puck.storageTotKb - g_puck.storageUsedKb)
                        : 0;
  if (freeKb * 1024UL > needBytes + 512000UL) return;

  // Delete oldest IMG_ file to make room cleanly
  File dir = fs->open("/photos");
  if (!dir || !dir.isDirectory()) return;
  String oldest = "";
  File f = dir.openNextFile();
  while (f) {
    if (!f.isDirectory()) {
      String nm = String(f.name());
      int sl = nm.lastIndexOf('/');
      if (sl >= 0) nm = nm.substring(sl + 1);
      if (oldest.length() == 0 || nm < oldest) oldest = nm;
    }
    f = dir.openNextFile();
  }
  dir.close();
  if (oldest.length() > 0) {
    fs->remove("/photos/" + oldest);
    refreshStorageStats();
  }
}

static String savePhotoToVault(const uint8_t *buf, size_t len, const char *prefix = "IMG") {
  fs::FS *fs = puckFS();
  if (!fs || !buf || len < 512) return "";
  pruneOldestPhotoIfFull(len);

  char fname[48];
  uint32_t seq = g_puck.photoCounter++;
  snprintf(fname, sizeof(fname), "%s_%05lu.jpg", prefix, (unsigned long)seq);
  String fullPath = String("/photos/") + fname;

  File f = fs->open(fullPath, FILE_WRITE);
  if (!f) return "";
  size_t wrote = f.write(buf, len);
  f.close();
  if (wrote != len) {
    fs->remove(fullPath);
    return "";
  }
  g_puck.lastSavedPhoto = String(fname);
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putUInt("pseq", g_puck.photoCounter);
    g_prefs.end();
  }
  refreshStorageStats();
  return String(fname);
}

static String listVaultFilesJson(const char *folder) {
  fs::FS *fs = puckFS();
  if (!fs) return "[]";
  File dir = fs->open(folder);
  if (!dir || !dir.isDirectory()) return "[]";
  String out = "[";
  bool first = true;
  File f = dir.openNextFile();
  while (f) {
    if (!f.isDirectory()) {
      String nm = String(f.name());
      int sl = nm.lastIndexOf('/');
      if (sl >= 0) nm = nm.substring(sl + 1);
      if (!first) out += ",";
      first = false;
      out += "{\"name\":\"" + nm + "\",\"size\":" + String((unsigned long)f.size()) + "}";
    }
    f = dir.openNextFile();
  }
  dir.close();
  out += "]";
  return out;
}

// -----------------------------------------------------------------------------
// 4:1 IMA ADPCM Decoder (Header: 2B int16 predictor + 1B step_index + 1B pad)
// -----------------------------------------------------------------------------
static const int8_t kImaIndexTable[16] = {
  -1, -1, -1, -1, 2, 4, 6, 8,
  -1, -1, -1, -1, 2, 4, 6, 8
};
static const int16_t kImaStepTable[89] = {
  7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
  50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230,
  253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963,
  1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327,
  3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
  12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
};

static size_t decodeImaAdpcmBlock(const uint8_t *inBuf, size_t inLen, int16_t *outPcm, size_t maxSamples) {
  if (!inBuf || inLen < 5 || !outPcm || maxSamples < 2) return 0;
  int32_t pred = (int16_t)((uint16_t)inBuf[0] | ((uint16_t)inBuf[1] << 8));
  int32_t idx  = constrain((int)inBuf[2], 0, 88);
  size_t outN  = 0;
  outPcm[outN++] = (int16_t)pred;

  for (size_t i = 4; i < inLen && outN < maxSamples; i++) {
    uint8_t byteVal = inBuf[i];
    for (int nib = 0; nib < 2 && outN < maxSamples; nib++) {
      uint8_t code = (nib == 0) ? (byteVal & 0x0F) : ((byteVal >> 4) & 0x0F);
      int32_t step = kImaStepTable[idx];
      int32_t diff = step >> 3;
      if (code & 1) diff += step >> 2;
      if (code & 2) diff += step >> 1;
      if (code & 4) diff += step;
      if (code & 8) pred -= diff;
      else          pred += diff;
      if (pred > 32767) pred = 32767;
      if (pred < -32768) pred = -32768;
      idx += kImaIndexTable[code];
      if (idx < 0) idx = 0;
      if (idx > 88) idx = 88;
      outPcm[outN++] = (int16_t)pred;
    }
  }
  return outN;
}
