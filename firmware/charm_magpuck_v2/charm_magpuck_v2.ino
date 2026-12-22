/*
 * =============================================================================
 * CHARM-S3 MagPuck Standalone Firmware (v2.0)
 * Target Board: DFRobot ESP32-S3 AI Camera Module (SKU: DFR1154 - OV3660/GC2145)
 * Arduino FQBN:
 *   esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=hwcdc,PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,CPUFreq=240
 *
 * Features:
 *   1. True Standalone Phone Mode (Zero Laptop): Wi-Fi STA + SoftAP fallback,
 *      mDNS (http://charm.local), Dual-Port native esp_http_server (80 PWA + 81 MJPEG),
 *      onboard 9MB FFat / MicroSD (SPI 10/11/12/13) Photo & Audio Vault.
 *   2. Standalone HTTPS MP3 Radio (Makkah Live, Alafasy, Al-Dosari, Maher, SomaFM)
 *      & Offline MP3 Player via single-header minimp3 -> 256KB PSRAM ring -> MAX98357A
 *      with click-free hardware volume ramp (SPKVOL).
 *   3. BLE 5.0 Smart Engine: iPhone/Android HID Camera Shutter Remote + Passive
 *      BLE Presence Auto-Disarm Sentry & Beacon Radar.
 *   4. Passive 2.4 GHz Wi-Fi Channel & RSSI Survey HUD.
 *   5. 100% Backward Compatible with Laptop USB-CDC v1.4 Studio (CHRM framing).
 * =============================================================================
 */

#include <Arduino.h>
#include <WiFi.h>
#include <ESPmDNS.h>
#include <ESP_I2S.h>
#include <ArduinoJson.h>
#include <math.h>
#include "esp_camera.h"
#include "esp_heap_caps.h"
#include "esp_http_server.h"
#include "esp_system.h"
#include "img_converters.h"
#include <lwip/sockets.h>

#include "puck_state.h"
#include "puck_radio.h"
#include "puck_ble.h"
#include "puck_lecture.h"
#include "puck_intercom.h"
#include "puck_web_ui.h"
#include "puck_spa_assets.h"

// -----------------------------------------------------------------------------
// Pin Definitions (DFRobot DFR1154 Verified Map)
// -----------------------------------------------------------------------------
#define PWDN_GPIO_NUM   -1
#define RESET_GPIO_NUM  -1
#define XCLK_GPIO_NUM    5
#define Y9_GPIO_NUM      4
#define Y8_GPIO_NUM      6
#define Y7_GPIO_NUM      7
#define Y6_GPIO_NUM     14
#define Y5_GPIO_NUM     17
#define Y4_GPIO_NUM     21
#define Y3_GPIO_NUM     18
#define Y2_GPIO_NUM     16
#define VSYNC_GPIO_NUM   1
#define HREF_GPIO_NUM    2
#define PCLK_GPIO_NUM   15
#define SIOD_GPIO_NUM    8
#define SIOC_GPIO_NUM    9

#define IR_LED_PIN      47
#ifndef STATUS_LED_PIN
#define STATUS_LED_PIN   3
#endif
#define SHUTTER_BTN_PIN  0

#define DAC_BCLK_PIN    45
#define DAC_LRCLK_PIN   46
#define DAC_DATA_PIN    42
#define PDM_CLK_PIN     38
#define PDM_DATA_PIN    39

static const char *AP_SSID = "CHARM-MAGPUCK";
static const char *AP_PASS = "charm1234";

// -----------------------------------------------------------------------------
// Binary USB-CDC Protocol Header (16 bytes LE — 100% v1.4 Studio Compatible)
// -----------------------------------------------------------------------------
static const uint8_t PKT_MAGIC[4]    = {'C', 'H', 'R', 'M'};
static const uint8_t PKT_LIVE_JPEG   = 0x01;
static const uint8_t PKT_HERO_JPEG   = 0x02;
static const uint8_t PKT_BURST_JPEG  = 0x03;
static const uint8_t PKT_AUDIO_PCM   = 0x04;
static const uint8_t PKT_RAW_YUV422  = 0x05;
static const uint8_t PKT_STATUS_JSON = 0x10;
static const uint8_t PKT_EVENT_JSON  = 0x11;
static const uint8_t PKT_AUDIO_CRED  = 0x12;

#pragma pack(push, 1)
struct CharmPacketHdr {
  uint8_t  magic[4];
  uint8_t  type;
  uint8_t  flags;
  uint16_t width;
  uint16_t height;
  uint16_t seq;
  uint32_t payload_len;
};
struct CharmAudioCred {
  uint32_t avail_bytes;
  uint32_t free_bytes;
  uint32_t played_samples;
  uint16_t underruns;
  uint16_t rx_avail;
};
#pragma pack(pop)

// -----------------------------------------------------------------------------
// Unified CameraState & Peripherals
// -----------------------------------------------------------------------------
struct CameraState {
  bool        ready          = false;
  bool        streamEnabled  = true;
  bool        micOnlyMode    = false;
  bool        avStream       = true;
  bool        chimeEnabled   = true;
  uint8_t     irPwm          = 0;
  int8_t      exposure       = 0;
  int8_t      contrast       = 0;
  int8_t      saturation     = 0;
  int8_t      brightness     = 0;
  bool        hmirror        = false;
  bool        vflip          = true;
  uint8_t     previewQuality = 14;
  uint8_t     heroQuality    = 10; // Safer for 3MP OV3660 FIFO + PSRAM DMA while Wi-Fi is active (prevents rainbow MCU blocks!)
  framesize_t previewRes     = FRAMESIZE_VGA;
  framesize_t heroRes        = FRAMESIZE_QXGA;
  bool        manualExpOn    = false;
  uint16_t    manualExpMs    = 0;
  uint16_t    manualAecRows  = 900;
  uint8_t     manualAgcGain  = 12;
  uint8_t     badFrameStreak = 0;
  gainceiling_t gainCeiling  = GAINCEILING_16X;
  String      sensorName     = "unknown";
  int32_t     camErr         = 0;
  uint32_t    frameCount     = 0;
  float       measuredFps    = 0.0f;
};

static CameraState g_cam;
static I2SClass i2sSpk(I2S_NUM_1);
I2SClass i2sMic(I2S_NUM_0);
static httpd_handle_t g_ctrlHttpd   = nullptr;
static httpd_handle_t g_streamHttpd = nullptr;

bool g_spkReady = false;
bool g_micReady = false;
static bool g_wifiEnabled = false;
static bool g_usbHostActive = false;
static uint32_t g_lastUsbCmdMs = 0;
static uint16_t g_seq = 0;
static uint32_t g_lastStatusMs = 0;
static uint32_t g_lastFrameMs = 0;
static volatile bool g_httpStreamActive = false;
static volatile bool g_sentryPendingSnap = false;
static uint32_t g_sentryLastBoxMs = 0;

static void evaluateSentryMotion(size_t jpegLen) {
  if (!g_puck.sentryArmed || g_puck.sentryDisarmedBle || g_puck.lecRecording) {
    g_puck.sentryMotionPct = 0;
    return;
  }
  static uint32_t lastEvalMs = 0;
  static size_t prevLen = 0;
  static uint8_t streak = 0;
  uint32_t now = millis();
  if (now - lastEvalMs < 220UL) return;
  lastEvalMs = now;

  if (prevLen > 1000 && jpegLen > 1000) {
    size_t diff = (jpegLen > prevLen) ? (jpegLen - prevLen) : (prevLen - jpegLen);
    float pct = (float)diff / (float)prevLen;
    g_puck.sentryMotionPct = (uint8_t)constrain((int)(pct * 100.0f), 0, 100);
    float thresh = (g_puck.sentrySensitivity == "high") ? 0.04f : ((g_puck.sentrySensitivity == "low") ? 0.15f : 0.08f);
    uint32_t cdMs = (uint32_t)max((uint16_t)4, g_puck.sentryCooldownS) * 1000UL;
    if (pct >= thresh) {
      g_sentryLastBoxMs = now;
      streak++;
    } else {
      streak = 0;
    }
    if (streak >= 2 && (now - g_puck.lastMotionMs > cdMs)) {
      streak = 0;
      g_puck.lastMotionMs = now;
      g_sentryPendingSnap = true;
    }
  }
  prevLen = jpegLen;
}

// Button state
static bool     g_btnPrev = true;
static uint32_t g_btnDownMs = 0;
static bool     g_btnMedFired = false;
static bool     g_btnSosFired = false;

// Speaker 24kHz PSRAM Ring Buffer (256 KB = 5.46s jitter cushion)
static const int SHUTTER_SR = 24000;
static const int SHUTTER_SAMPLES = 1080;
static int16_t *g_shutterPcm = nullptr;
static const size_t SPK_RING_SZ = 262144;
static const size_t SPK_START_WATERMARK = 6144;
static uint8_t *g_spkRing = nullptr;
static volatile size_t g_spkHead = 0;
static volatile size_t g_spkTail = 0;
static volatile uint32_t g_spkPlayedSamples = 0;
static volatile uint16_t g_spkUnderruns = 0;
static volatile bool g_spkActive = false;
static volatile bool g_spkPrimed = false;
static volatile bool g_spkStopRequested = false;
volatile bool g_spkApplyHwVol = true; // True for standalone radio/SPKVOL; false for pre-scaled USB PCM
static uint32_t g_lastCredMs = 0;
static portMUX_TYPE g_spkSpin = portMUX_INITIALIZER_UNLOCKED;

// Camera concurrency lock + USB live frame queue
static SemaphoreHandle_t g_camMtx = nullptr;
static QueueHandle_t g_liveFbQueue = nullptr;
static volatile bool g_camHoldForCmd = false;
static volatile bool g_camLiveIdle = true;

static void pollSerialCommands(bool deferNonAudio = false);
static void handleCommandBuf(const char *raw, size_t len, bool fromUsb = true);
static void camLiveTask(void *);
static bool g_inSendPacket = false;
static String g_deferredCmd = "";
static bool initCamera();
static void setupWifiAndServers(bool forceApOnly = false);
static void startDualHttpServers();
static void stopDualHttpServers();

// -----------------------------------------------------------------------------
// Speaker Ring Helpers (exported to puck_radio.h)
// -----------------------------------------------------------------------------
void pushSpkEvenBytes(const uint8_t *buf, size_t evenLen) {
  if (!g_spkRing || evenLen < 2) return;
  size_t len = evenLen & ~((size_t)1);
  portENTER_CRITICAL(&g_spkSpin);
  size_t head = g_spkHead;
  size_t tail = g_spkTail;
  size_t freeSpace = (head >= tail) ? (SPK_RING_SZ - 1 - (head - tail)) : (tail - head - 1);
  size_t n = min(len, freeSpace & ~((size_t)1));
  if (n > 0) {
    size_t first = min(n, SPK_RING_SZ - head);
    memcpy(g_spkRing + head, buf, first);
    if (n > first) memcpy(g_spkRing, buf + first, n - first);
    g_spkHead = (head + n) % SPK_RING_SZ;
    g_spkActive = true;
  }
  portEXIT_CRITICAL(&g_spkSpin);
}

size_t getSpkRingAvailBytes() {
  size_t avail = 0;
  portENTER_CRITICAL(&g_spkSpin);
  if (g_spkRing && g_spkHead != g_spkTail) {
    avail = (g_spkHead >= g_spkTail) ? (g_spkHead - g_spkTail) : (SPK_RING_SZ - g_spkTail + g_spkHead);
  }
  portEXIT_CRITICAL(&g_spkSpin);
  return avail;
}

void clearSpkRing() {
  portENTER_CRITICAL(&g_spkSpin);
  g_spkHead = 0;
  g_spkTail = 0;
  g_spkPrimed = false;
  g_spkPlayedSamples = 0;
  g_spkActive = false;
  g_spkStopRequested = true;
  portEXIT_CRITICAL(&g_spkSpin);
}

// -----------------------------------------------------------------------------
// Camera Exclusivity Helper (coordinates USB task, Port 81 MJPEG, Port 80 Snap)
// -----------------------------------------------------------------------------
static void acquireCameraExclusive() {
  g_camHoldForCmd = true;
  uint32_t t0 = millis();
  while (!g_camLiveIdle && (millis() - t0) < 600) {
    pollSerialCommands(true);
    delay(2);
  }
  if (g_camMtx) xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(1500));
  if (g_liveFbQueue) {
    camera_fb_t *leftover = nullptr;
    while (xQueueReceive(g_liveFbQueue, &leftover, 0) == pdTRUE) {
      if (leftover) esp_camera_fb_return(leftover);
    }
  }
}

static void releaseCameraExclusive() {
  if (g_camMtx) xSemaphoreGive(g_camMtx);
  g_camHoldForCmd = false;
}

// -----------------------------------------------------------------------------
// USB-CDC Binary Packet Framing
// -----------------------------------------------------------------------------
static void sendPacket(uint8_t type, uint8_t flags, uint16_t w, uint16_t h,
                       const uint8_t *data, uint32_t len) {
  if (!g_usbHostActive || g_inSendPacket) return;
  g_inSendPacket = true;
  CharmPacketHdr hdr;
  memcpy(hdr.magic, PKT_MAGIC, 4);
  hdr.type = type;
  hdr.flags = flags;
  hdr.width = w;
  hdr.height = h;
  hdr.seq = g_seq++;
  hdr.payload_len = len;

  Serial.write((const uint8_t *)&hdr, sizeof(hdr));
  if (data && len > 0) {
    uint32_t sent = 0;
    uint32_t txStart = millis();
    while (sent < len) {
      if (sent > 0) pollSerialCommands(true);
      uint32_t chunk = min((uint32_t)1536, len - sent);
      size_t wrote = Serial.write(data + sent, chunk);
      if (wrote == 0) {
        if (millis() - txStart > 600) break;
        delay(1);
      } else {
        sent += (uint32_t)wrote;
        txStart = millis();
      }
    }
  }
  g_inSendPacket = false;
}

static void sendJsonPacket(uint8_t type, const String &json) {
  sendPacket(type, 0, 0, 0, (const uint8_t *)json.c_str(), json.length());
}

static const char *resName(framesize_t r) {
  switch (r) {
    case FRAMESIZE_QVGA: return "qvga";
    case FRAMESIZE_VGA:  return "vga";
    case FRAMESIZE_SVGA: return "svga";
    case FRAMESIZE_HD:   return "hd";
    case FRAMESIZE_UXGA: return "uxga";
    case FRAMESIZE_QXGA: return "qxga";
    default:             return "vga";
  }
}

static framesize_t parseRes(const String &s, framesize_t fallback) {
  String v = s;
  v.trim();
  v.toLowerCase();
  if (v == "qvga" || v == "320") return FRAMESIZE_QVGA;
  if (v == "vga"  || v == "640") return FRAMESIZE_VGA;
  if (v == "svga" || v == "800") return FRAMESIZE_SVGA;
  if (v == "hd"   || v == "720") return FRAMESIZE_HD;
  if (v == "uxga" || v == "1600" || v == "2mp") return FRAMESIZE_UXGA;
  if (v == "qxga" || v == "2048" || v == "3mp") return FRAMESIZE_QXGA;
  return fallback;
}

static String buildTelemetryJson() {
  static int32_t s_aecRows = -1, s_vtsRows = -1, s_agcRaw = -1;
  static uint32_t s_lastRegPollMs = 0;
  int8_t agcGain = 0;
  uint16_t aecVal = 0;
  if (g_cam.ready) {
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      agcGain = s->status.agc_gain;
      aecVal  = s->status.aec_value;
      // Mutex-guarded, throttled (3s) SCCB register poll — eliminates I2C collisions & cuts /api/status latency 10x!
      uint32_t nowMs = millis();
      if (s->id.PID == OV3660_PID && s->get_reg && !g_camHoldForCmd &&
          (nowMs - s_lastRegPollMs >= 3000UL || s_vtsRows < 0)) {
        if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(15)) == pdTRUE) {
          int vHi = s->get_reg(s, 0x380E, 0xFF);
          int vLo = s->get_reg(s, 0x380F, 0xFF);
          int e0  = s->get_reg(s, 0x3500, 0x0F);
          int e1  = s->get_reg(s, 0x3501, 0xFF);
          int e2  = s->get_reg(s, 0x3502, 0xFF);
          int gHi = s->get_reg(s, 0x350A, 0x03);
          int gLo = s->get_reg(s, 0x350B, 0xFF);
          xSemaphoreGive(g_camMtx);
          if (vHi >= 0 && vLo >= 0) s_vtsRows = ((vHi & 0x3F) << 8) | (vLo & 0xFF);
          if (e0 >= 0 && e1 >= 0 && e2 >= 0) s_aecRows = ((e0 & 0x0F) << 12) | ((e1 & 0xFF) << 4) | ((e2 >> 4) & 0x0F);
          if (gHi >= 0 && gLo >= 0) s_agcRaw = ((gHi & 0x03) << 8) | (gLo & 0xFF);
          s_lastRegPollMs = nowMs;
        }
      }
    }
  }
  int32_t aecRows = s_aecRows, vtsRows = s_vtsRows, agcRaw = s_agcRaw;
  g_puck.rssiDbm = (WiFi.status() == WL_CONNECTED) ? WiFi.RSSI() : 0;

  String j;
  j.reserve(1350);
  j += "{";
  j += "\"fw\":\"magpuck_v2.9\",";
  j += "\"cam_ready\":" + String(g_cam.ready ? "true" : "false") + ",";
  j += "\"cam_err\":" + String(g_cam.camErr) + ",";
  j += "\"sensor\":\"" + g_cam.sensorName + "\",";
  j += "\"storage\":\"" + String(puckStorageName()) + "\",";
  j += "\"storage_mode\":\"" + String(puckStorageName()) + "\",";
  j += "\"storage_used_kb\":" + String(g_puck.storageUsedKb) + ",";
  j += "\"storage_total_kb\":" + String(g_puck.storageTotKb) + ",";
  j += "\"ffat_used_kb\":" + String(g_puck.storageUsedKb) + ",";
  j += "\"ffat_total_kb\":" + String(g_puck.storageTotKb) + ",";
  j += "\"stream\":" + String((g_cam.streamEnabled && !g_cam.micOnlyMode) ? "true" : "false") + ",";
  j += "\"mic_only\":" + String(g_cam.micOnlyMode ? "true" : "false") + ",";
  j += "\"av_stream\":" + String(g_cam.avStream ? "true" : "false") + ",";
  j += "\"mic_ready\":" + String(g_micReady ? "true" : "false") + ",";
  j += "\"spk_ready\":" + String(g_spkReady ? "true" : "false") + ",";
  j += "\"spk_rate\":" + String(SHUTTER_SR) + ",";
  j += "\"spk_underruns\":" + String(g_spkUnderruns) + ",";
  j += "\"volume\":" + String(g_puck.spkVolume) + ",";
  j += "\"fps\":" + String(g_cam.measuredFps, 1) + ",";
  j += "\"preview_res\":\"" + String(resName(g_cam.previewRes)) + "\",";
  j += "\"hero_res\":\"" + String(resName(g_cam.heroRes)) + "\",";
  j += "\"ir_pwm\":" + String(g_cam.irPwm) + ",";
  j += "\"exp\":" + String(g_cam.exposure) + ",";
  j += "\"contrast\":" + String(g_cam.contrast) + ",";
  j += "\"sat\":" + String(g_cam.saturation) + ",";
  j += "\"brightness\":" + String(g_cam.brightness) + ",";
  j += "\"agc_gain\":" + String(agcGain) + ",";
  j += "\"aec_val\":" + String(aecVal) + ",";
  j += "\"aec_rows\":" + String(aecRows) + ",";
  j += "\"vts_rows\":" + String(vtsRows) + ",";
  j += "\"agc_raw\":" + String(agcRaw) + ",";
  j += "\"manual_exp\":" + String(g_cam.manualExpOn ? (int)(g_cam.manualExpMs > 0 ? g_cam.manualExpMs : g_cam.manualAecRows) : 0) + ",";
  j += "\"chime\":" + String(g_cam.chimeEnabled ? "true" : "false") + ",";
  j += "\"psram_free_kb\":" + String(ESP.getFreePsram() / 1024) + ",";
  j += "\"heap_free_kb\":" + String(ESP.getFreeHeap() / 1024) + ",";
  j += "\"int_free_kb\":" + String(heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024) + ",";
  j += "\"chip_temp_c\":" + String(g_puck.chipTempC, 1) + ",";
  j += "\"uptime_s\":" + String((unsigned long)(millis() / 1000UL)) + ",";
  j += "\"wifi_on\":" + String(g_wifiEnabled ? "true" : "false") + ",";
  j += "\"wifi_sta\":" + String(g_puck.wifiStaOk ? "true" : "false") + ",";
  j += "\"wifi_ap\":" + String(g_puck.wifiApActive ? "true" : "false") + ",";
  j += "\"ip\":\"" + g_puck.ipStr + "\",";
  j += "\"wifi_ip\":\"" + (g_wifiEnabled ? g_puck.ipStr : String("off")) + "\",";
  j += "\"rssi\":" + String(g_puck.rssiDbm) + ",";
  j += "\"radio_playing\":" + String(g_puck.radioPlaying ? "true" : "false") + ",";
  j += "\"radio_buffering\":" + String(g_puck.radioBuffering ? "true" : "false") + ",";
  j += "\"radio_title\":\"" + jsonEscapeBle(g_puck.radioTitle) + "\",";
  j += "\"radio_error\":\"" + jsonEscapeBle(g_puck.radioError) + "\",";
  j += "\"sentry_armed\":" + String(g_puck.sentryArmed ? "true" : "false") + ",";
  j += "\"sentry_disarmed_ble\":" + String(g_puck.sentryDisarmedBle ? "true" : "false") + ",";
  j += "\"sentry_triggers\":" + String(g_puck.sentryTriggers) + ",";
  j += "\"ble_mode\":" + String((int)g_puck.bleMode) + ",";
  j += "\"ble_connected\":" + String(g_puck.bleConnected ? "true" : "false") + ",";
  j += "\"ble_owner\":\"" + jsonEscapeBle(g_puck.bleOwnerMatch) + "\",";
  j += "\"frames\":" + String(g_cam.frameCount) + ",";
  j += "\"bars\":[";
  for (int i = 0; i < 16; i++) {
    if (i > 0) j += ",";
    j += String(g_puck.liveBars[i]);
  }
  j += "]}";
  return j;
}

static String buildFullStatusJson() {
  String tel = buildTelemetryJson();
  float elapsedS = (g_puck.radioPlaying && g_puck.radioStartMs > 0)
                       ? ((float)(millis() - g_puck.radioStartMs) / 1000.0f)
                       : 0.0f;
  bool isSurah = (g_puck.radioTrackId.length() > 0);
  float usedMb = (float)g_puck.storageUsedKb / 1024.0f;
  float totGb  = (float)g_puck.storageTotKb / (1024.0f * 1024.0f);
  float freeGb = (float)(g_puck.storageTotKb > g_puck.storageUsedKb ? (g_puck.storageTotKb - g_puck.storageUsedKb) : 0) / (1024.0f * 1024.0f);

  String bars = "[";
  for (int i = 0; i < 16; i++) {
    if (i > 0) bars += ",";
    bars += String(g_puck.liveBars[i]);
  }
  bars += "]";

  String j;
  j.reserve(tel.length() + 1400);
  j += "{\"standalone\":true,\"connected\":true,\"port\":\"ESP32 Wi-Fi\",\"paused\":false,\"demo\":false,";
  j += "\"status_msg\":\"Standalone ESP32 (" + String(puckStorageName()) + ")\",";
  j += "\"fw\":\"magpuck_v2.9\",\"cam_ready\":" + String(g_cam.ready ? "true" : "false") + ",";
  j += "\"sensor\":\"" + g_cam.sensorName + "\",\"fps\":" + String(g_cam.measuredFps, 1) + ",";
  j += "\"ir_pwm\":" + String(g_cam.irPwm) + ",\"exp\":" + String(g_cam.exposure) + ",";
  j += "\"chime\":" + String(g_cam.chimeEnabled ? "true" : "false") + ",";
  j += "\"psram_free_kb\":" + String(ESP.getFreePsram() / 1024) + ",";
  j += "\"storage_mode\":\"" + String(puckStorageName()) + "\",";
  j += "\"storage_used_kb\":" + String(g_puck.storageUsedKb) + ",";
  j += "\"storage_total_kb\":" + String(g_puck.storageTotKb) + ",";
  j += "\"wifi_sta\":" + String(g_puck.wifiStaOk ? "true" : "false") + ",";
  j += "\"wifi_ap\":" + String(g_puck.wifiApActive ? "true" : "false") + ",";
  j += "\"ip\":\"" + g_puck.ipStr + "\",\"rssi\":" + String(g_puck.rssiDbm) + ",";
  j += "\"volume\":" + String(g_puck.spkVolume) + ",";
  j += "\"radio_playing\":" + String(g_puck.radioPlaying ? "true" : "false") + ",";
  j += "\"radio_buffering\":" + String(g_puck.radioBuffering ? "true" : "false") + ",";
  j += "\"radio_title\":\"" + jsonEscapeBle(g_puck.radioTitle) + "\",";
  j += "\"radio_error\":\"" + jsonEscapeBle(g_puck.radioError) + "\",";
  j += "\"sentry_armed\":" + String(g_puck.sentryArmed ? "true" : "false") + ",";
  j += "\"sentry_disarmed_ble\":" + String(g_puck.sentryDisarmedBle ? "true" : "false") + ",";
  j += "\"sentry_triggers\":" + String(g_puck.sentryTriggers) + ",";
  j += "\"ble_mode\":" + String((int)g_puck.bleMode) + ",";
  j += "\"ble_connected\":" + String(g_puck.bleConnected ? "true" : "false") + ",";
  j += "\"ble_owner\":\"" + jsonEscapeBle(g_puck.bleOwnerMatch) + "\",";
  j += "\"bars\":" + bars + ",";
  j += "\"telemetry\":" + tel + ",";
  j += "\"speaker\":{";
  j += "\"playing\":" + String(g_puck.radioPlaying ? "true" : "false") + ",";
  j += "\"paused\":false,";
  j += "\"loaded\":" + String(g_puck.radioPlaying ? "true" : "false") + ",";
  j += "\"is_radio\":" + String((g_puck.radioPlaying && !isSurah) ? "true" : "false") + ",";
  j += "\"buffering\":" + String(g_puck.radioBuffering ? "true" : "false") + ",";
  j += "\"track_id\":\"" + jsonEscapeBle(g_puck.radioTrackId) + "\",";
  j += "\"title\":\"" + jsonEscapeBle(g_puck.radioTitle) + "\",";
  j += "\"artist\":\"" + jsonEscapeBle(g_puck.radioArtist) + "\",";
  j += "\"radio_station_name\":\"" + jsonEscapeBle(g_puck.radioTitle) + "\",";
  j += "\"volume\":" + String(g_puck.spkVolume) + ",";
  j += "\"elapsed_s\":" + String(elapsedS, 1) + ",";
  j += "\"duration_s\":0,\"spk_rate\":" + String(SHUTTER_SR) + ",";
  j += "\"underruns\":" + String(g_spkUnderruns) + ",";
  j += "\"hifi_priority\":false,\"eq_mode\":\"warm\",\"bars\":" + bars + "},";
  j += "\"storage\":{";
  j += "\"captures_mb\":" + String(usedMb, 2) + ",\"lectures_mb\":0,\"music_mb\":0,";
  j += "\"total_used_mb\":" + String(usedMb, 2) + ",";
  j += "\"disk_free_gb\":" + String(freeGb, 4) + ",\"disk_total_gb\":" + String(totGb, 4) + "},";
  j += "\"sentry\":{";
  j += "\"enabled\":" + String(g_puck.sentryArmed ? "true" : "false") + ",";
  j += "\"detections\":" + String(g_puck.sentryTriggers) + ",";
  j += "\"cooldown_s\":" + String(g_puck.sentryCooldownS) + ",";
  j += "\"sensitivity\":\"" + jsonEscapeBle(g_puck.sentrySensitivity) + "\",";
  j += "\"zone\":\"" + jsonEscapeBle(g_puck.sentryZone) + "\",";
  j += "\"capture_mode\":\"" + jsonEscapeBle(g_puck.sentryCapMode) + "\",";
  j += "\"chime\":" + String(g_puck.sentryChime ? "true" : "false") + ",";
  j += "\"show_boxes\":" + String(g_puck.sentryShowBoxes ? "true" : "false") + ",";
  j += "\"faces\":0,\"motion_pct\":" + String(g_puck.sentryMotionPct) + ",";
  String zRect = "[0,0,1,1]";
  if (g_puck.sentryZone == "left")        zRect = "[0,0,0.45,1]";
  else if (g_puck.sentryZone == "center") zRect = "[0.22,0.08,0.56,0.84]";
  else if (g_puck.sentryZone == "right")  zRect = "[0.55,0,0.45,1]";
  j += "\"zone_rect\":" + zRect + ",";
  bool showBox = g_puck.sentryArmed && g_sentryLastBoxMs > 0 && (millis() - g_sentryLastBoxMs < 2200UL);
  j += "\"motion_boxes\":" + (showBox ? ("[" + zRect + "]") : String("[]")) + ",";
  j += "\"face_boxes\":[],";
  j += "\"last_trigger_ts\":" + String(g_puck.sentryEvCount > 0 ? g_puck.sentryEvTs[0] : 0) + ",";
  j += "\"last_reason\":\"" + (g_puck.sentryEvCount > 0 ? jsonEscapeBle(g_puck.sentryEvReason[0]) : String("")) + "\",";
  j += "\"last_photo_id\":" + (g_puck.sentryEvCount > 0 ? ("\"" + jsonEscapeBle(g_puck.sentryEvPhoto[0]) + "\"") : String("null")) + ",";
  j += "\"events\":[";
  for (uint8_t i = 0; i < g_puck.sentryEvCount; i++) {
    if (i > 0) j += ",";
    j += "{\"ts\":" + String(g_puck.sentryEvTs[i]) +
         ",\"photo_id\":\"" + jsonEscapeBle(g_puck.sentryEvPhoto[i]) +
         "\",\"reason\":\"" + jsonEscapeBle(g_puck.sentryEvReason[i]) +
         "\",\"faces\":0,\"motion_pct\":" + String(g_puck.sentryEvMotion[i]) + "}";
  }
  j += "]},";
  j += "\"hud\":{\"focus_peaking\":false,\"zebra\":false},";
  j += "\"lecture\":" + buildLectureStatusJson() + ",";
  j += "\"intercom\":" + buildIntercomStatusJson() + ",";
  j += "\"timelapse\":{\"active\":false,\"compiling\":false,\"frames_captured\":0,\"max_frames\":600,\"elapsed_s\":0,\"interval_s\":2,\"out_fps\":12,\"last_photo_id\":null},";
  j += "\"video\":{\"active\":false,\"compiling\":false,\"frames_captured\":0,\"fps\":0,\"elapsed_s\":0,\"bytes\":0,\"rms_pct\":0,\"peak_pct\":0,\"peak_db\":-60,\"target_fps\":15,\"last_photo_id\":null},";
  j += "\"dark_cal\":{\"active\":false,\"width\":0,\"height\":0,\"frames\":0,\"hot_pixels\":0},";
  j += "\"live_edit\":{\"preset\":\"pixel_hdr\",\"exposure\":0,\"contrast\":8,\"highlights\":-16,\"shadows\":16,\"warmth\":3,\"saturation\":8,\"vignette\":10,\"grain\":6,\"sharpness\":28,\"undistort\":45,\"ir_fix\":true,\"date_stamp\":false,\"frame_style\":\"none\"}";
  j += "}";
  return j;
}

static void sendStatusTelemetry() {
  if (!g_usbHostActive) return;
  sendJsonPacket(PKT_STATUS_JSON, buildTelemetryJson());
}

static void sendAudioCredit() {
  if (!g_usbHostActive) return;
  size_t avail = getSpkRingAvailBytes();
  uint32_t played = 0;
  uint16_t und = 0;
  bool active = false;
  portENTER_CRITICAL(&g_spkSpin);
  played = g_spkPlayedSamples;
  und = g_spkUnderruns;
  active = g_spkActive;
  portEXIT_CRITICAL(&g_spkSpin);

  CharmAudioCred cred;
  cred.avail_bytes = (uint32_t)avail;
  cred.free_bytes = (uint32_t)((SPK_RING_SZ > avail + 1) ? (SPK_RING_SZ - 1 - avail) : 0);
  cred.played_samples = played;
  cred.underruns = und;
  cred.rx_avail = (uint16_t)min((int)Serial.available(), 65535);
  sendPacket(PKT_AUDIO_CRED, active ? 1 : 0, 0, 0, (const uint8_t *)&cred, sizeof(cred));
}

// -----------------------------------------------------------------------------
// Zero-Stutter Core 0 Speaker Engine with Click-Free Hardware Volume Ramp
// -----------------------------------------------------------------------------
static void spkPlayerTask(void *) {
  static int16_t mono[512];
  static int16_t stereo[1024];
  static int16_t fade[128];
  static const int16_t zeros[128] = {0};
  int16_t lastSample = 0;
  bool wasPlaying = false;
  int drySpins = 0;
  float curGain = 0.75f;

  for (;;) {
    if (!g_spkReady || !g_spkRing) {
      vTaskDelay(pdMS_TO_TICKS(15));
      continue;
    }

    size_t avail = 0;
    bool primed = false;
    portENTER_CRITICAL(&g_spkSpin);
    if (g_spkHead != g_spkTail) {
      avail = (g_spkHead >= g_spkTail) ? (g_spkHead - g_spkTail) : (SPK_RING_SZ - g_spkTail + g_spkHead);
    }
    size_t startWm = g_puck.intercomActive ? 2400 : SPK_START_WATERMARK; // 50 ms start cushion so short words ("Hi!") play immediately!
    if (!g_spkPrimed && avail >= startWm) {
      g_spkPrimed = true;
    }
    primed = g_spkPrimed;
    portEXIT_CRITICAL(&g_spkSpin);

    bool canConsume = primed && (avail >= 512 || (wasPlaying && avail >= 64));
    if (canConsume) {
      drySpins = 0;
      size_t take = min(avail & ~((size_t)1), sizeof(mono));
      uint8_t *dst = (uint8_t *)mono;
      portENTER_CRITICAL(&g_spkSpin);
      size_t tail = g_spkTail;
      size_t first = min(take, SPK_RING_SZ - tail);
      memcpy(dst, g_spkRing + tail, first);
      if (take > first) memcpy(dst + first, g_spkRing, take - first);
      g_spkTail = (tail + take) % SPK_RING_SZ;
      g_spkActive = true;
      portEXIT_CRITICAL(&g_spkSpin);

      size_t nSamp = take / 2;
      static uint8_t s_lastVol = 255;
      static float s_cachedVolGain = 0.75f;
      if (g_puck.spkVolume != s_lastVol) {
        s_lastVol = g_puck.spkVolume;
        // Perceptual loudness curve with gentle +15% presence lift + soft-knee limiter below
        s_cachedVolGain = powf((float)s_lastVol / 100.0f, 1.15f) * 1.15f;
      }
      float targetGain = g_spkApplyHwVol ? s_cachedVolGain : 1.0f;
      float gStep = (nSamp > 0) ? ((targetGain - curGain) / (float)nSamp) : 0.0f;
      for (size_t i = 0; i < nSamp; i++) {
        curGain += gStep;
        float scaled = (float)mono[i] * curGain;
        // Soft-knee limiter above ±26500: ~25% fuller loudness on MAX98357A with ZERO harsh clipping!
        if (scaled > 26500.0f) scaled = 26500.0f + (scaled - 26500.0f) * 0.22f;
        else if (scaled < -26500.0f) scaled = -26500.0f + (scaled + 26500.0f) * 0.22f;
        int16_t v = (int16_t)constrain((int32_t)scaled, -32767, 32767);
        stereo[2 * i] = v;
        stereo[2 * i + 1] = v;
      }
      if (nSamp > 0) lastSample = stereo[2 * (nSamp - 1)];
      i2sSpk.write((const uint8_t *)stereo, nSamp * 4);
      portENTER_CRITICAL(&g_spkSpin);
      g_spkPlayedSamples += (uint32_t)nSamp;
      portEXIT_CRITICAL(&g_spkSpin);
      wasPlaying = true;
    } else if (wasPlaying) {
      int maxDry = g_puck.intercomActive ? 24 : 8;
      if (drySpins < maxDry) {
        drySpins++;
        vTaskDelay(pdMS_TO_TICKS(2));
        continue;
      }
      if (lastSample != 0) {
        for (int i = 0; i < 64; i++) {
          int16_t r = (int16_t)(((int32_t)lastSample * (63 - i)) / 64);
          fade[2 * i] = r;
          fade[2 * i + 1] = r;
        }
        i2sSpk.write((const uint8_t *)fade, sizeof(fade));
        lastSample = 0;
      }
      i2sSpk.write((const uint8_t *)zeros, sizeof(zeros));
      wasPlaying = false;
      portENTER_CRITICAL(&g_spkSpin);
      if (!g_spkStopRequested) g_spkUnderruns++;
      g_spkStopRequested = false;
      g_spkActive = false;
      g_spkPrimed = false;
      portEXIT_CRITICAL(&g_spkSpin);
    } else {
      drySpins = 0;
      vTaskDelay(pdMS_TO_TICKS(4));
    }
  }
}

static void initAudioSubsystems() {
  g_shutterPcm = (int16_t *)ps_malloc(SHUTTER_SAMPLES * 2 * sizeof(int16_t));
  if (g_shutterPcm) {
    uint32_t rng = 0x13579BDF;
    for (int i = 0; i < SHUTTER_SAMPLES; i++) {
      rng = rng * 1664525UL + 1013904223UL;
      float noise = ((int32_t)(rng >> 16) - 32768) / 32768.0f;
      float t1 = (float)i / SHUTTER_SR;
      float env1 = expf(-t1 * 480.0f) * sinf(2.0f * 3.1415926f * 2100.0f * t1);
      float env2 = 0.0f;
      if (i > 540) {
        float t2 = (float)(i - 540) / SHUTTER_SR;
        env2 = 0.65f * expf(-t2 * 420.0f) * (0.6f * sinf(2.0f * 3.1415926f * 1650.0f * t2) + 0.4f * noise);
      }
      float s = (0.55f * env1 + 0.25f * expf(-t1 * 650.0f) * noise + env2);
      int16_t val = (int16_t)(constrain(s, -0.95f, 0.95f) * 14000.0f);
      g_shutterPcm[2 * i] = val;
      g_shutterPcm[2 * i + 1] = val;
    }
  }

  i2sSpk.setPins(DAC_BCLK_PIN, DAC_LRCLK_PIN, DAC_DATA_PIN);
  g_spkReady = i2sSpk.begin(I2S_MODE_STD, SHUTTER_SR, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO);
  if (g_spkReady) {
    int16_t warmZero[64] = {0};
    i2sSpk.write((const uint8_t *)warmZero, sizeof(warmZero));
  }

  i2sMic.setPinsPdmRx(PDM_CLK_PIN, PDM_DATA_PIN);
  g_micReady = i2sMic.begin(I2S_MODE_PDM_RX, 16000, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO);
  g_spkRing = (uint8_t *)ps_malloc(SPK_RING_SZ);
  if (g_spkReady && g_spkRing) {
    xTaskCreatePinnedToCore(spkPlayerTask, "spk24k", 4096, nullptr, 6, nullptr, 0);
  }
}

static void playShutterClick(bool doubleChime = false) {
  if (!g_cam.chimeEnabled || !g_spkReady || !g_shutterPcm || g_spkActive) return;
  i2sSpk.write((const uint8_t *)g_shutterPcm, SHUTTER_SAMPLES * 2 * sizeof(int16_t));
  if (doubleChime) {
    delay(45);
    i2sSpk.write((const uint8_t *)g_shutterPcm, (SHUTTER_SAMPLES / 2) * 2 * sizeof(int16_t));
  }
  int16_t zeros[64] = {0};
  i2sSpk.write((const uint8_t *)zeros, sizeof(zeros));
}

static void playSosBeaconTone() {
  if (!g_spkReady) return;
  stopStandaloneRadio();
  delay(30);
  static int16_t toneBuf[512];
  for (int beep = 0; beep < 3; beep++) {
    for (int blk = 0; blk < 14; blk++) {
      for (int i = 0; i < 256; i++) {
        float t = (float)(blk * 256 + i) / 24000.0f;
        int16_t v = (int16_t)(sinf(2.0f * 3.1415926f * 1760.0f * t) * 16000.0f);
        toneBuf[2 * i] = v;
        toneBuf[2 * i + 1] = v;
      }
      i2sSpk.write((const uint8_t *)toneBuf, sizeof(toneBuf));
    }
    int16_t zeros[128] = {0};
    i2sSpk.write((const uint8_t *)zeros, sizeof(zeros));
    delay(90);
  }
}

static void drainStaleMicDma(int maxReads = 10) {
  if (!g_micReady || !i2sMic.rxChan()) return;
  uint8_t discard[512];
  i2s_chan_handle_t rxH = i2sMic.rxChan();
  for (int k = 0; k < maxReads; k++) {
    size_t got = 0;
    if (i2s_channel_read(rxH, discard, sizeof(discard), &got, 0) != ESP_OK || got == 0) break;
  }
}

static void pumpNonBlockingMicAudio() {
  if (!g_usbHostActive || !g_cam.avStream || !g_micReady || g_cam.micOnlyMode || !g_cam.streamEnabled) return;
  i2s_chan_handle_t rxH = i2sMic.rxChan();
  if (!rxH) return;
  static uint8_t avPcm[1024];
  for (int k = 0; k < 8; k++) {
    size_t got = 0;
    esp_err_t err = i2s_channel_read(rxH, avPcm, sizeof(avPcm), &got, 0);
    if (got >= 64) sendPacket(PKT_AUDIO_PCM, 0x01, 16000, 16, avPcm, (uint32_t)got);
    if (err != ESP_OK || got < sizeof(avPcm)) break;
  }
}

static void captureAudioSnippetMs(uint16_t durationMs) {
  if (!g_micReady || !g_usbHostActive) return;
  drainStaleMicDma(10);
  uint32_t sampleCount = ((uint32_t)durationMs * 16000UL) / 1000UL;
  size_t pcmBytes = sampleCount * sizeof(int16_t);
  uint8_t *pcm = (uint8_t *)ps_malloc(pcmBytes);
  if (!pcm) return;
  size_t totalRead = 0;
  uint32_t t0 = millis();
  while (totalRead < pcmBytes && (millis() - t0) < (uint32_t)durationMs + 300) {
    size_t got = i2sMic.readBytes((char *)(pcm + totalRead), min((size_t)1024, pcmBytes - totalRead));
    if (got > 0) totalRead += got;
    else delay(2);
  }
  if (totalRead >= 1024) sendPacket(PKT_AUDIO_PCM, 0, 16000, 16, pcm, (uint32_t)totalRead);
  free(pcm);
}

// -----------------------------------------------------------------------------
// OV3660 / GC2145 Camera Engine (100% v1.1 Verified Tuning Preserved)
// -----------------------------------------------------------------------------
static void recoverSccbBus() {
  pinMode(SIOD_GPIO_NUM, INPUT_PULLUP);
  pinMode(SIOC_GPIO_NUM, OUTPUT_OPEN_DRAIN);
  digitalWrite(SIOC_GPIO_NUM, HIGH);
  delayMicroseconds(10);
  for (int i = 0; i < 9; i++) {
    digitalWrite(SIOC_GPIO_NUM, LOW); delayMicroseconds(10);
    digitalWrite(SIOC_GPIO_NUM, HIGH); delayMicroseconds(10);
  }
}

static void applyAeLevelScaled(sensor_t *s, int8_t uiExp) {
  if (!s) return;
  if (s->id.PID == OV3660_PID) s->set_ae_level(s, constrain((int)uiExp * 2, -5, 5));
  else s->set_ae_level(s, uiExp);
}

static void applyOvGainCeilingAndMetering(sensor_t *s) {
  if (!s) return;
  if (s->id.PID == OV3660_PID && s->set_reg) {
    uint16_t rawCeil = 0x00F8;
    switch (g_cam.gainCeiling) {
      case GAINCEILING_4X:  rawCeil = 0x003E; break;
      case GAINCEILING_8X:  rawCeil = 0x007C; break;
      case GAINCEILING_16X: rawCeil = 0x00F8; break;
      case GAINCEILING_32X: rawCeil = 0x01F0; break;
      default:              rawCeil = 0x00F8; break;
    }
    s->set_reg(s, 0x3A18, 0xFF, (rawCeil >> 8) & 0x03);
    s->set_reg(s, 0x3A19, 0xFF, rawCeil & 0xFF);
    // Disable OV3660 0x3A00[2] night-mode slow-shutter frame drop so indoor video stays smooth 20+ FPS!
    s->set_reg(s, 0x3A00, 0x04, 0x00);
    s->status.gainceiling = (uint8_t)g_cam.gainCeiling;
    s->set_reg(s, 0x5688, 0xFF, 0x11); s->set_reg(s, 0x5689, 0xFF, 0x11);
    s->set_reg(s, 0x568A, 0xFF, 0x31); s->set_reg(s, 0x568B, 0xFF, 0x13);
    s->set_reg(s, 0x568C, 0xFF, 0x42); s->set_reg(s, 0x568D, 0xFF, 0x24);
    s->set_reg(s, 0x568E, 0xFF, 0x21); s->set_reg(s, 0x568F, 0xFF, 0x12);
  } else {
    s->set_gainceiling(s, g_cam.gainCeiling);
  }
}

static bool initCamera() {
  camera_config_t cfg = {};
  cfg.ledc_channel     = LEDC_CHANNEL_0;
  cfg.ledc_timer       = LEDC_TIMER_0;
  cfg.pin_d0           = Y2_GPIO_NUM;
  cfg.pin_d1           = Y3_GPIO_NUM;
  cfg.pin_d2           = Y4_GPIO_NUM;
  cfg.pin_d3           = Y5_GPIO_NUM;
  cfg.pin_d4           = Y6_GPIO_NUM;
  cfg.pin_d5           = Y7_GPIO_NUM;
  cfg.pin_d6           = Y8_GPIO_NUM;
  cfg.pin_d7           = Y9_GPIO_NUM;
  cfg.pin_xclk         = XCLK_GPIO_NUM;
  cfg.pin_pclk         = PCLK_GPIO_NUM;
  cfg.pin_vsync        = VSYNC_GPIO_NUM;
  cfg.pin_href         = HREF_GPIO_NUM;
  cfg.pin_sccb_sda     = SIOD_GPIO_NUM;
  cfg.pin_sccb_scl     = SIOC_GPIO_NUM;
  cfg.pin_pwdn         = PWDN_GPIO_NUM;
  cfg.pin_reset        = RESET_GPIO_NUM;
  cfg.xclk_freq_hz     = 20000000;
  cfg.pixel_format     = PIXFORMAT_JPEG;
  cfg.frame_size       = FRAMESIZE_QXGA;
  cfg.jpeg_quality     = g_cam.previewQuality;
  cfg.fb_count         = 2;
  cfg.fb_location      = CAMERA_FB_IN_PSRAM;
  cfg.grab_mode        = CAMERA_GRAB_LATEST;
  cfg.sccb_i2c_port    = 0;
  cfg.jpeg_buffer_size = 786432;

  esp_err_t err = esp_camera_init(&cfg);
  if (err != ESP_OK) {
    esp_camera_deinit();
    recoverSccbBus();
    delay(120);
    err = esp_camera_init(&cfg);
  }
  g_cam.camErr = (int32_t)err;
  if (err != ESP_OK) return false;

  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    if (s->id.PID == GC2145_PID)      g_cam.sensorName = "GC2145";
    else if (s->id.PID == OV3660_PID) g_cam.sensorName = "OV3660";
    else if (s->id.PID == OV2640_PID) g_cam.sensorName = "OV2640";
    else                              g_cam.sensorName = "PID_0x" + String(s->id.PID, HEX);

    s->set_framesize(s, g_cam.previewRes);
    s->set_quality(s, g_cam.previewQuality);
    s->set_whitebal(s, 1); s->set_awb_gain(s, 1); s->set_wb_mode(s, 0);
    s->set_exposure_ctrl(s, 1); s->set_aec2(s, 0);
    applyAeLevelScaled(s, g_cam.exposure);
    s->set_gain_ctrl(s, 1);
    s->set_denoise(s, 0); s->set_sharpness(s, 0);
    s->set_saturation(s, g_cam.saturation);
    s->set_contrast(s, g_cam.contrast);
    s->set_brightness(s, g_cam.brightness);
    s->set_lenc(s, 1); s->set_bpc(s, 1); s->set_wpc(s, 1);
    s->set_raw_gma(s, 1); s->set_dcw(s, 1);
    if (s->id.PID == OV3660_PID) {
      g_cam.vflip = true;
      s->set_vflip(s, 1);
    }
    applyOvGainCeilingAndMetering(s);
  }
  for (int i = 0; i < 6; i++) {
    camera_fb_t *f = esp_camera_fb_get();
    if (f) esp_camera_fb_return(f);
    delay(40);
  }
  return true;
}

static uint16_t expectedWidth(framesize_t r) {
  switch (r) {
    case FRAMESIZE_QVGA: return 320;
    case FRAMESIZE_VGA:  return 640;
    case FRAMESIZE_SVGA: return 800;
    case FRAMESIZE_HD:   return 1280;
    case FRAMESIZE_UXGA: return 1600;
    case FRAMESIZE_QXGA: return 2048;
    default:             return 640;
  }
}

static bool isValidJpeg(const camera_fb_t *fb) {
  if (!fb || !fb->buf || fb->len < 512) return false;
  if (fb->buf[0] != 0xFF || fb->buf[1] != 0xD8) return false;
  size_t end = fb->len;
  size_t minEnd = (fb->len > 16) ? (fb->len - 16) : 2;
  while (end > minEnd && fb->buf[end - 1] == 0x00) end--;
  return (end >= 4 && fb->buf[end - 2] == 0xFF && fb->buf[end - 1] == 0xD9);
}

static void applyManualMsForActiveRes(sensor_t *s) {
  if (!s) return;
  s->set_exposure_ctrl(s, 0);
  s->set_gain_ctrl(s, 0);
  uint16_t targetLines = g_cam.manualAecRows;
  if (g_cam.manualExpMs > 0 && s->id.PID == OV3660_PID && s->get_reg && s->set_reg) {
    int vHi = s->get_reg(s, 0x380E, 0xFF);
    int vLo = s->get_reg(s, 0x380F, 0xFF);
    uint32_t vts = (vHi >= 0 && vLo >= 0) ? (uint32_t)(((vHi & 0x3F) << 8) | (vLo & 0xFF)) : 783;
    camera_fb_t *f0 = esp_camera_fb_get();
    uint64_t t1 = micros();
    if (f0) esp_camera_fb_return(f0);
    camera_fb_t *f1 = esp_camera_fb_get();
    uint64_t t2 = micros();
    if (f1) esp_camera_fb_return(f1);
    uint64_t dtUs = (t2 > t1) ? (t2 - t1) : 67000ULL;
    if (dtUs >= 15000ULL && dtUs <= 1500000ULL && vts >= 120) {
      targetLines = (uint16_t)constrain(((uint64_t)g_cam.manualExpMs * 1000ULL * (uint64_t)vts + (dtUs / 2ULL)) / dtUs, 16ULL, 4096ULL);
      g_cam.manualAecRows = targetLines;
    }
    if (targetLines + 8U > vts) {
      uint32_t newVts = targetLines + 8U;
      s->set_reg(s, 0x380E, 0xFF, (newVts >> 8) & 0x3F);
      s->set_reg(s, 0x380F, 0xFF, newVts & 0xFF);
    }
  }
  s->set_aec_value(s, targetLines);
  s->set_agc_gain(s, g_cam.manualAgcGain);
  for (int d = 0; d < 2; d++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(35);
  }
}

static void applySensorSettings() {
  if (!g_cam.ready) return;
  sensor_t *s = esp_camera_sensor_get();
  if (!s) return;
  if (g_cam.manualExpOn && (g_cam.manualExpMs > 0 || g_cam.manualAecRows > 0)) {
    applyOvGainCeilingAndMetering(s);
    applyManualMsForActiveRes(s);
  } else {
    if (s->id.PID == OV3660_PID) {
      s->set_framesize(s, g_cam.previewRes);
      s->set_quality(s, g_cam.previewQuality);
    }
    s->set_exposure_ctrl(s, 1);
    s->set_aec2(s, 0);
    s->set_gain_ctrl(s, 1);
    applyAeLevelScaled(s, g_cam.exposure);
    applyOvGainCeilingAndMetering(s);
  }
  s->set_contrast(s, g_cam.contrast);
  s->set_saturation(s, g_cam.saturation);
  s->set_brightness(s, g_cam.brightness);
}

static camera_fb_t *grabCleanFrame(framesize_t targetRes, uint8_t jpegQual, int flushCount = 2) {
  if (!g_cam.ready) return nullptr;
  uint16_t wantW = expectedWidth(targetRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, targetRes);
    s->set_quality(s, jpegQual);
    if (g_cam.manualExpOn && (g_cam.manualExpMs > 0 || g_cam.manualAecRows > 0)) applyManualMsForActiveRes(s);
    else applyAeLevelScaled(s, g_cam.exposure);
  }
  int flushes = (targetRes == g_cam.previewRes) ? 1 : max(3, flushCount);
  uint16_t flushMs = (wantW >= 1600) ? 75 : 40;
  for (int i = 0; i < flushes; i++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(flushMs);
  }
  // Safe minimum JPEG quality prevents OV3660 FIFO overrun / rainbow MCU corruption on 3MP scenes
  uint8_t safeQual = (wantW >= 2000) ? max((uint8_t)10, jpegQual) : (wantW >= 1600 ? max((uint8_t)8, jpegQual) : jpegQual);
  if (s) s->set_quality(s, safeQual);

  // Progressive quality & resolution fallback so bright/high-detail scenes NEVER hang or corrupt capture
  for (int attempt = 0; attempt < 6; attempt++) {
    if (attempt == 1 && s) {
      s->set_quality(s, min((int)safeQual + 3, 15));
    } else if (attempt == 2 && s) {
      s->set_quality(s, min((int)safeQual + 7, 19));
    } else if (attempt == 3 && s && wantW > 1600) {
      s->set_framesize(s, FRAMESIZE_UXGA);
      s->set_quality(s, 10);
      wantW = 1600;
      for (int k = 0; k < 2; k++) {
        camera_fb_t *fl = esp_camera_fb_get();
        if (fl) esp_camera_fb_return(fl);
        delay(55);
      }
    } else if (attempt == 5 && s) {
      s->set_framesize(s, FRAMESIZE_VGA);
      s->set_quality(s, 12);
      wantW = 0; // Accept any valid JPEG on last-resort attempt
      delay(40);
    }
    camera_fb_t *fb = esp_camera_fb_get();
    bool sizeSane = fb && fb->len >= 4096 && fb->len <= (wantW >= 2000 ? 480000U : 360000U);
    if (fb && sizeSane && (wantW == 0 || fb->width == wantW) && isValidJpeg(fb)) return fb;
    if (fb) esp_camera_fb_return(fb);
    delay(45);
  }
  return nullptr;
}

static void restorePreviewSettings() {
  if (!g_cam.ready) return;
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, g_cam.previewRes);
    s->set_quality(s, g_cam.previewQuality);
    applyOvGainCeilingAndMetering(s);
  }
  // Flush 2 transition frames so live preview never flashes a green stripe after a 3MP snap
  for (int i = 0; i < 2; i++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(25);
  }
  drainStaleMicDma(10);
}

static void performHeroCapture(uint8_t flags = 0x00, bool saveLocalVault = false, const char *prefix = "IMG") {
  if (!g_cam.ready) return;
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(false);

  camera_fb_t *fb = grabCleanFrame(g_cam.heroRes, g_cam.heroQuality, 3);
  if (fb) {
    if (saveLocalVault) savePhotoToVault(fb->buf, fb->len, prefix);
    if (g_usbHostActive) sendPacket(PKT_HERO_JPEG, flags, fb->width, fb->height, fb->buf, fb->len);
    esp_camera_fb_return(fb);
  } else if (g_usbHostActive) {
    sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"snap_failed\"}");
  }
  restorePreviewSettings();
  digitalWrite(STATUS_LED_PIN, LOW);
}

static void performPixelBurst(uint8_t count, bool withAudio) {
  if (!g_cam.ready) return;
  count = constrain(count, (uint8_t)2, (uint8_t)8);
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(true);
  framesize_t burstRes = g_cam.heroRes;
  uint16_t wantW = expectedWidth(burstRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, burstRes);
    s->set_quality(s, g_cam.heroQuality);
    if (g_cam.manualExpOn && (g_cam.manualExpMs > 0 || g_cam.manualAecRows > 0)) applyManualMsForActiveRes(s);
  }
  for (int f = 0; f < 3; f++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(wantW >= 1600 ? 80 : 55);
  }
  uint8_t grabbed = 0;
  for (uint8_t attempt = 0; attempt < count * 2 + 2 && grabbed < count; attempt++) {
    if (attempt == count && grabbed == 0 && s && g_cam.heroQuality < 6) s->set_quality(s, g_cam.heroQuality + 4);
    camera_fb_t *fb = esp_camera_fb_get();
    if (fb && fb->width == wantW && isValidJpeg(fb)) {
      uint8_t meta = ((count & 0x0F) << 4) | (grabbed & 0x0F);
      sendPacket(PKT_BURST_JPEG, meta, fb->width, fb->height, fb->buf, fb->len);
      grabbed++;
    }
    if (fb) esp_camera_fb_return(fb);
    delay(40);
  }
  restorePreviewSettings();
  if (withAudio) captureAudioSnippetMs(900);
  digitalWrite(STATUS_LED_PIN, LOW);
}

static void performExposureBracket() {
  if (!g_cam.ready) return;
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(true);
  framesize_t burstRes = g_cam.heroRes;
  uint16_t wantW = expectedWidth(burstRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_exposure_ctrl(s, 1); s->set_aec2(s, 0); s->set_gain_ctrl(s, 1);
    s->set_framesize(s, burstRes); s->set_quality(s, g_cam.heroQuality);
  }
  const int8_t evSteps[3] = {-2, 0, 2};
  uint8_t grabbed = 0;
  for (uint8_t k = 0; k < 3; k++) {
    if (s) s->set_ae_level(s, evSteps[k]);
    for (int f = 0; f < 3; f++) {
      camera_fb_t *stale = esp_camera_fb_get();
      if (stale) esp_camera_fb_return(stale);
      delay(55);
    }
    for (int att = 0; att < 3; att++) {
      camera_fb_t *fb = esp_camera_fb_get();
      if (fb && fb->width == wantW && isValidJpeg(fb)) {
        uint8_t meta = ((uint8_t)3 << 4) | (grabbed & 0x0F);
        sendPacket(PKT_BURST_JPEG, meta, fb->width, fb->height, fb->buf, fb->len);
        grabbed++;
        esp_camera_fb_return(fb);
        break;
      }
      if (fb) esp_camera_fb_return(fb);
      delay(35);
    }
  }
  applySensorSettings();
  restorePreviewSettings();
  digitalWrite(STATUS_LED_PIN, LOW);
}

// -----------------------------------------------------------------------------
// Dual-Port Native esp_http_server (Port 80 Control/PWA + Port 81 MJPEG Stream)
// -----------------------------------------------------------------------------
static esp_err_t sendCorsJson(httpd_req_t *req, const String &json, int status = 200) {
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  if (status == 400) httpd_resp_set_status(req, "400 Bad Request");
  else if (status == 404) httpd_resp_set_status(req, "404 Not Found");
  else if (status == 503) httpd_resp_set_status(req, "503 Service Unavailable");
  httpd_resp_set_type(req, "application/json");
  return httpd_resp_send(req, json.c_str(), json.length());
}

static String readReqBody(httpd_req_t *req, size_t maxLen = 2048) {
  size_t len = min((size_t)req->content_len, maxLen);
  if (len == 0) return "";
  String out;
  out.reserve(len + 1);
  char buf[256];
  size_t rem = len;
  while (rem > 0) {
    int got = httpd_req_recv(req, buf, min(rem, sizeof(buf)));
    if (got <= 0) break;
    out.concat(buf, got);
    rem -= (size_t)got;
  }
  return out;
}

static esp_err_t hIndex(httpd_req_t *req) {
  httpd_resp_set_type(req, "text/html; charset=utf-8");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
  httpd_resp_set_hdr(req, "Cache-Control", "no-cache");
  return httpd_resp_send(req, (const char *)SPA_INDEX_GZ, SPA_INDEX_GZ_LEN);
}

static esp_err_t hLite(httpd_req_t *req) {
  httpd_resp_set_type(req, "text/html; charset=utf-8");
  httpd_resp_set_hdr(req, "Cache-Control", "no-cache");
  return httpd_resp_send(req, PUCK_INDEX_HTML, strlen_P(PUCK_INDEX_HTML));
}

static esp_err_t hSpaJs(httpd_req_t *req) {
  httpd_resp_set_type(req, "application/javascript; charset=utf-8");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
  httpd_resp_set_hdr(req, "Cache-Control", "public, max-age=31536000, immutable");
  return httpd_resp_send(req, (const char *)SPA_JS_GZ, SPA_JS_GZ_LEN);
}

static esp_err_t hSpaCss(httpd_req_t *req) {
  httpd_resp_set_type(req, "text/css; charset=utf-8");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
  httpd_resp_set_hdr(req, "Cache-Control", "public, max-age=31536000, immutable");
  return httpd_resp_send(req, (const char *)SPA_CSS_GZ, SPA_CSS_GZ_LEN);
}

static esp_err_t hManifest(httpd_req_t *req) {
  httpd_resp_set_type(req, "application/manifest+json");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
  httpd_resp_set_hdr(req, "Cache-Control", "public, max-age=86400");
  return httpd_resp_send(req, (const char *)SPA_MANIFEST_GZ, SPA_MANIFEST_GZ_LEN);
}

static esp_err_t hIcon(httpd_req_t *req) {
  httpd_resp_set_type(req, "image/svg+xml");
  httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
  httpd_resp_set_hdr(req, "Cache-Control", "public, max-age=86400");
  return httpd_resp_send(req, (const char *)SPA_ICON_SVG_GZ, SPA_ICON_SVG_GZ_LEN);
}

static esp_err_t hStatus(httpd_req_t *req) {
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hCapture(httpd_req_t *req) {
  if (!g_cam.ready) return sendCorsJson(req, "{\"err\":\"camera_offline\"}", 503);
  char qBuf[64] = {0};
  bool saveVault = false;
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) == ESP_OK) {
    char val[8] = {0};
    if (httpd_query_key_value(qBuf, "save", val, sizeof(val)) == ESP_OK) {
      saveVault = (atoi(val) != 0);
    }
  }
  acquireCameraExclusive();
  digitalWrite(STATUS_LED_PIN, HIGH);
  camera_fb_t *fb = grabCleanFrame(g_cam.heroRes, g_cam.heroQuality, 3);
  if (!fb) {
    restorePreviewSettings();
    digitalWrite(STATUS_LED_PIN, LOW);
    releaseCameraExclusive();
    return sendCorsJson(req, "{\"err\":\"capture_failed\"}", 503);
  }
  // Copy 3MP JPEG into temporary PSRAM & release camera IMMEDIATELY so live viewfinder NEVER freezes during Wi-Fi transfer!
  size_t jpgLen = fb->len;
  uint8_t *jpgCopy = (uint8_t *)ps_malloc(jpgLen);
  if (jpgCopy) {
    memcpy(jpgCopy, fb->buf, jpgLen);
    esp_camera_fb_return(fb);
    restorePreviewSettings();
    digitalWrite(STATUS_LED_PIN, LOW);
    releaseCameraExclusive();
    playShutterClick(false);

    String savedName = saveVault ? savePhotoToVault(jpgCopy, jpgLen, "IMG") : String("");
    httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
    httpd_resp_set_hdr(req, "Access-Control-Expose-Headers", "X-Saved-File");
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    if (savedName.length() > 0) httpd_resp_set_hdr(req, "X-Saved-File", savedName.c_str());
    httpd_resp_set_type(req, "image/jpeg");
    esp_err_t res = httpd_resp_send(req, (const char *)jpgCopy, jpgLen);
    free(jpgCopy);
    return res;
  }

  // Fallback if PSRAM copy failed
  String savedName = saveVault ? savePhotoToVault(fb->buf, fb->len, "IMG") : String("");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Access-Control-Expose-Headers", "X-Saved-File");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  if (savedName.length() > 0) httpd_resp_set_hdr(req, "X-Saved-File", savedName.c_str());
  httpd_resp_set_type(req, "image/jpeg");
  esp_err_t res = httpd_resp_send(req, (const char *)fb->buf, fb->len);
  esp_camera_fb_return(fb);
  restorePreviewSettings();
  digitalWrite(STATUS_LED_PIN, LOW);
  releaseCameraExclusive();
  return res;
}

static esp_err_t hCameraPost(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) {
    return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  }
  if (doc["ir"].is<int>()) {
    g_cam.irPwm = (uint8_t)constrain(doc["ir"].as<int>(), 0, 255);
    ledcWrite(IR_LED_PIN, g_cam.irPwm);
  }
  if (doc["chime"].is<int>()) {
    g_cam.chimeEnabled = !g_cam.chimeEnabled;
    if (g_cam.chimeEnabled) playShutterClick(false);
  }
  bool needSensor = false;
  if (doc["exp"].is<int>()) { g_cam.exposure = (int8_t)constrain(doc["exp"].as<int>(), -2, 2); needSensor = true; }
  if (doc["contrast"].is<int>()) { g_cam.contrast = (int8_t)constrain(doc["contrast"].as<int>(), -2, 2); needSensor = true; }
  if (doc["sat"].is<int>()) { g_cam.saturation = (int8_t)constrain(doc["sat"].as<int>(), -2, 2); needSensor = true; }
  if (doc["bright"].is<int>()) { g_cam.brightness = (int8_t)constrain(doc["bright"].as<int>(), -2, 2); needSensor = true; }
  if (doc["res"].is<const char *>()) { g_cam.previewRes = parseRes(String(doc["res"].as<const char *>()), g_cam.previewRes); needSensor = true; }

  if (needSensor || doc["hmirror"].is<int>() || doc["vflip"].is<int>()) {
    acquireCameraExclusive();
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      if (doc["hmirror"].is<int>()) { g_cam.hmirror = !g_cam.hmirror; s->set_hmirror(s, g_cam.hmirror ? 1 : 0); }
      if (doc["vflip"].is<int>())   { g_cam.vflip   = !g_cam.vflip;   s->set_vflip(s, g_cam.vflip ? 1 : 0); }
    }
    if (needSensor) { applySensorSettings(); restorePreviewSettings(); }
    releaseCameraExclusive();
  }
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hGallery(httpd_req_t *req) {
  return sendCorsJson(req, listVaultFilesJson("/photos"));
}

static esp_err_t hAudioList(httpd_req_t *req) {
  return sendCorsJson(req, listVaultFilesJson("/audio"));
}

static esp_err_t hPhotoGet(httpd_req_t *req) {
  char qBuf[96] = {0}, nmBuf[64] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  fs::FS *fs = puckFS();
  if (!fs) return sendCorsJson(req, "{\"err\":\"no_storage\"}", 503);
  File f = fs->open("/photos/" + nm, FILE_READ);
  if (!f) return sendCorsJson(req, "{\"err\":\"not_found\"}", 404);
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_type(req, "image/jpeg");
  uint8_t chunk[2048];
  while (f.available()) {
    size_t n = f.read(chunk, sizeof(chunk));
    if (n == 0) break;
    if (httpd_resp_send_chunk(req, (const char *)chunk, n) != ESP_OK) break;
  }
  f.close();
  return httpd_resp_send_chunk(req, nullptr, 0);
}

static esp_err_t hPhotoDelete(httpd_req_t *req) {
  char qBuf[96] = {0}, nmBuf[64] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  fs::FS *fs = puckFS();
  if (!fs || !fs->remove("/photos/" + nm)) return sendCorsJson(req, "{\"err\":\"not_found\"}", 404);
  refreshStorageStats();
  return sendCorsJson(req, "{\"deleted\":\"" + nm + "\"}");
}

static esp_err_t hRadioPresets(httpd_req_t *req) {
  return sendCorsJson(req, radioPresetsJson());
}

static esp_err_t hRadioPlay(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  String url = doc["url"] | "";
  String name = doc["name"] | "Live Radio";
  String trackId = doc["track_id"] | "";
  String artist = doc["artist"] | "";
  g_spkApplyHwVol = true;
  if (!startStandaloneRadio(url, name, trackId, artist)) return sendCorsJson(req, "{\"err\":\"" + g_puck.radioError + "\"}", 400);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hRadioStop(httpd_req_t *req) {
  stopStandaloneRadio();
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hSpeakerVol(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  if (doc["volume"].is<int>()) {
    savePuckVolumePref((uint8_t)constrain(doc["volume"].as<int>(), 0, 100));
    g_spkApplyHwVol = true;
  }
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hWifiScan(httpd_req_t *req) {
  int n = WiFi.scanNetworks(false, false);
  String out = "[";
  int lim = min(max(n, 0), 20);
  for (int i = 0; i < lim; i++) {
    if (i > 0) out += ",";
    out += "{\"ssid\":\"" + jsonEscapeBle(WiFi.SSID(i)) +
           "\",\"rssi\":" + String(WiFi.RSSI(i)) +
           ",\"ch\":" + String(WiFi.channel(i)) + "}";
  }
  out += "]";
  WiFi.scanDelete();
  return sendCorsJson(req, out);
}

static esp_err_t hWifiConfig(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  String ssid = doc["ssid"] | "";
  String pass = doc["pass"] | "";
  ssid.trim();
  if (ssid.length() == 0) return sendCorsJson(req, "{\"err\":\"ssid_required\"}", 400);
  savePuckWifiPrefs(ssid, pass);

  WiFi.mode(WIFI_AP_STA);
  WiFi.begin(ssid.c_str(), pass.c_str());
  uint32_t t0 = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - t0 < 8000) delay(150);
  if (WiFi.status() == WL_CONNECTED) {
    g_puck.wifiStaOk = true;
    g_puck.ipStr = WiFi.localIP().toString();
    WiFi.setSleep(false);
    WiFi.setTxPower(g_puck.thermalThrottle ? WIFI_POWER_13dBm : WIFI_POWER_17dBm);
    MDNS.end();
    if (MDNS.begin("charm")) MDNS.addService("http", "tcp", 80);
    return sendCorsJson(req, "{\"ok\":true,\"ip\":\"" + g_puck.ipStr + "\"}");
  }
  return sendCorsJson(req, "{\"ok\":false,\"ip\":\"" + g_puck.ipStr + "\",\"err\":\"sta_timeout\"}", 400);
}

static esp_err_t hBlePost(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  PuckBleMode nextMode = doc["mode"].is<int>() ? (PuckBleMode)constrain(doc["mode"].as<int>(), 0, 2) : g_puck.bleMode;
  String nextOwner = doc["owner"].is<const char *>() ? String(doc["owner"].as<const char *>()) : g_puck.bleOwnerMatch;
  int8_t nextRssi = doc["rssi"].is<int>() ? (int8_t)constrain(doc["rssi"].as<int>(), -95, -35) : g_puck.bleDisarmRssi;
  savePuckBlePrefs(nextMode, nextOwner, nextRssi);
  applyBleMode(nextMode);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hBleScan(httpd_req_t *req) {
  return sendCorsJson(req, runPassiveBleRadarJson(2));
}

static esp_err_t hSentryPost(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  if (doc["cooldown_s"].is<int>()) {
    g_puck.sentryCooldownS = (uint16_t)constrain(doc["cooldown_s"].as<int>(), 4, 120);
  }
  if (doc["sensitivity"].is<const char *>()) {
    String sv = String(doc["sensitivity"].as<const char *>());
    if (sv == "low" || sv == "balanced" || sv == "high") g_puck.sentrySensitivity = sv;
  }
  if (doc["zone"].is<const char *>()) {
    String zv = String(doc["zone"].as<const char *>());
    if (zv == "full" || zv == "left" || zv == "center" || zv == "right") g_puck.sentryZone = zv;
  }
  if (doc["capture_mode"].is<const char *>()) {
    String cm = String(doc["capture_mode"].as<const char *>());
    if (cm == "photo" || cm == "live_photo") g_puck.sentryCapMode = cm;
  }
  if (doc["chime"].is<bool>()) g_puck.sentryChime = doc["chime"].as<bool>();
  if (doc["show_boxes"].is<bool>()) g_puck.sentryShowBoxes = doc["show_boxes"].as<bool>();

  bool nextArmed = g_puck.sentryArmed;
  if (doc["armed"].is<bool>()) nextArmed = doc["armed"].as<bool>();
  else if (doc["enabled"].is<bool>()) nextArmed = doc["enabled"].as<bool>();
  savePuckSentryPref(nextArmed);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hSentryClear(httpd_req_t *req) {
  g_puck.sentryTriggers = 0;
  g_puck.sentryEvCount = 0;
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hLectureList(httpd_req_t *req) {
  return sendCorsJson(req, listLecturesJson());
}

static esp_err_t hLectureStart(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  String title = "Lecture Note";
  if (deserializeJson(doc, body) == DeserializationError::Ok && doc["title"].is<const char *>()) {
    title = String(doc["title"].as<const char *>());
  }
  g_cam.irPwm = 0;
  ledcWrite(IR_LED_PIN, 0);
  if (!startStandaloneLecture(title)) {
    return sendCorsJson(req, "{\"err\":\"mic_or_storage_unavailable\"}", 503);
  }
  return sendCorsJson(req, "{\"lecture\":" + buildLectureStatusJson() + "}");
}

static esp_err_t hLectureStop(httpd_req_t *req) {
  return sendCorsJson(req, stopStandaloneLectureJson());
}

static esp_err_t hLectureFile(httpd_req_t *req) {
  char qBuf[96] = {0}, nmBuf[64] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  fs::FS *fs = puckFS();
  if (!fs) return sendCorsJson(req, "{\"err\":\"no_storage\"}", 503);
  File f = fs->open("/lectures/" + nm, FILE_READ);
  if (!f) return sendCorsJson(req, "{\"err\":\"not_found\"}", 404);
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_type(req, "audio/wav");
  uint8_t chunk[2048];
  while (f.available()) {
    size_t n = f.read(chunk, sizeof(chunk));
    if (n == 0) break;
    if (httpd_resp_send_chunk(req, (const char *)chunk, n) != ESP_OK) break;
  }
  f.close();
  return httpd_resp_send_chunk(req, nullptr, 0);
}

static esp_err_t hLectureDelete(httpd_req_t *req) {
  char qBuf[96] = {0}, nmBuf[64] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  fs::FS *fs = puckFS();
  if (!fs || !fs->remove("/lectures/" + nm)) return sendCorsJson(req, "{\"err\":\"not_found\"}", 404);
  refreshStorageStats();
  return sendCorsJson(req, "{\"deleted\":\"" + nm + "\"}");
}

static esp_err_t hLecturePlay(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  String nm = doc["name"] | "";
  if (doc["volume"].is<int>()) {
    savePuckVolumePref((uint8_t)constrain(doc["volume"].as<int>(), 0, 100));
    g_spkApplyHwVol = true;
  }
  if (!playLectureOnSpeaker(nm)) return sendCorsJson(req, "{\"err\":\"cannot_play\"}", 404);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hHardwareCommand(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  String cmd = doc["cmd"] | "";
  cmd.trim();
  if (cmd.length() > 0) handleCommandBuf(cmd.c_str(), cmd.length(), false);
  return sendCorsJson(req, "{\"ok\":true}");
}

static esp_err_t hAuthSession(httpd_req_t *req) {
  return sendCorsJson(req, "{\"required\":false,\"authenticated\":true,\"token\":\"\"}");
}

static String buildMusicLibraryJson() {
  fs::FS *fs = puckFS();
  String tracks = "[";
  String ids = "[";
  bool first = true;
  if (fs) {
    File dir = fs->open("/audio");
    if (dir && dir.isDirectory()) {
      File f = dir.openNextFile();
      int idx = 1;
      while (f) {
        if (!f.isDirectory()) {
          String nm = String(f.name());
          int sl = nm.lastIndexOf('/');
          if (sl >= 0) nm = nm.substring(sl + 1);
          String low = nm;
          low.toLowerCase();
          if (low.endsWith(".mp3")) {
            uint32_t sz = (uint32_t)f.size();
            float estDur = (float)sz / 16000.0f; // ~128 kbps estimate
            String disp = nm.substring(0, nm.length() - 4);
            disp.replace("_", " ");
            if (!first) { tracks += ","; ids += ","; }
            first = false;
            ids += "\"" + jsonEscapeBle(nm) + "\"";
            tracks += "{\"id\":\"" + jsonEscapeBle(nm) + "\",";
            tracks += "\"name\":\"" + jsonEscapeBle(disp) + "\",";
            tracks += "\"artist\":\"ESP32 Offline\",";
            tracks += "\"duration_s\":" + String(estDur, 1) + ",";
            tracks += "\"bytes\":" + String(sz) + ",";
            tracks += "\"fav\":false,\"has_cover\":false,\"is_video\":false,\"created_at\":" + String(1700000000UL + (unsigned long)(idx++ * 30)) + "}";
          }
        }
        f = dir.openNextFile();
      }
      dir.close();
    }
  }
  tracks += "]";
  ids += "]";
  return "{\"tracks\":" + tracks + ",\"playlists\":[{\"id\":\"pl_all\",\"name\":\"Standalone ESP32\",\"track_ids\":" + ids + ",\"created_at\":0}],\"active_playlist_id\":\"pl_all\"}";
}

static esp_err_t hMusicLib(httpd_req_t *req) {
  return sendCorsJson(req, buildMusicLibraryJson());
}

static esp_err_t hMusicUpload(httpd_req_t *req) {
  char qBuf[128] = {0}, nmBuf[80] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  String low = nm;
  low.toLowerCase();
  if (!low.endsWith(".mp3")) return sendCorsJson(req, "{\"err\":\"mp3_only_in_standalone\"}", 400);

  fs::FS *fs = puckFS();
  if (!fs) return sendCorsJson(req, "{\"err\":\"no_storage\"}", 503);
  refreshStorageStats();
  uint32_t freeBytes = (g_puck.storageTotKb > g_puck.storageUsedKb)
                           ? (g_puck.storageTotKb - g_puck.storageUsedKb) * 1024UL
                           : 0;
  if ((uint32_t)req->content_len + 262144UL > freeBytes) {
    return sendCorsJson(req, "{\"err\":\"not_enough_esp32_flash_space\"}", 503);
  }

  String path = "/audio/" + nm;
  File f = fs->open(path, FILE_WRITE);
  if (!f) return sendCorsJson(req, "{\"err\":\"file_open_failed\"}", 503);

  uint8_t buf[2048];
  size_t rem = req->content_len;
  size_t total = 0;
  while (rem > 0) {
    int got = httpd_req_recv(req, (char *)buf, min(rem, sizeof(buf)));
    if (got <= 0) {
      if (got == HTTPD_SOCK_ERR_TIMEOUT) continue;
      break;
    }
    size_t wrote = f.write(buf, (size_t)got);
    total += wrote;
    rem -= (size_t)got;
    if (wrote != (size_t)got) break;
  }
  f.flush();
  f.close();
  refreshStorageStats();

  if (total < 1024) {
    fs->remove(path);
    return sendCorsJson(req, "{\"err\":\"upload_incomplete\"}", 400);
  }

  String disp = nm.substring(0, nm.length() - 4);
  disp.replace("_", " ");
  String tr = "{\"id\":\"" + jsonEscapeBle(nm) + "\",\"name\":\"" + jsonEscapeBle(disp) +
              "\",\"artist\":\"ESP32 Offline\",\"duration_s\":" + String((float)total / 16000.0f, 1) +
              ",\"bytes\":" + String(total) + ",\"fav\":false,\"has_cover\":false,\"is_video\":false,\"created_at\":1700000000}";
  return sendCorsJson(req, "{\"track\":" + tr + ",\"library\":" + buildMusicLibraryJson() + "}");
}

static esp_err_t hMusicPlay(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"err\":\"bad_json\"}", 400);
  String tid = doc["track_id"] | "";
  if (!isSafeVaultName(tid)) return sendCorsJson(req, "{\"err\":\"bad_track\"}", 400);
  if (doc["volume"].is<int>()) {
    savePuckVolumePref((uint8_t)constrain(doc["volume"].as<int>(), 0, 100));
    g_spkApplyHwVol = true;
  }
  String disp = tid;
  if (disp.endsWith(".mp3") || disp.endsWith(".MP3")) disp = disp.substring(0, disp.length() - 4);
  disp.replace("_", " ");
  g_spkApplyHwVol = true;
  if (!startStandaloneRadio("file:///audio/" + tid, disp, tid, "ESP32 Offline")) {
    return sendCorsJson(req, "{\"err\":\"play_failed\"}", 400);
  }
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hMusicDelete(httpd_req_t *req) {
  char qBuf[128] = {0}, nmBuf[80] = {0};
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) != ESP_OK ||
      httpd_query_key_value(qBuf, "name", nmBuf, sizeof(nmBuf)) != ESP_OK) {
    return sendCorsJson(req, "{\"err\":\"missing_name\"}", 400);
  }
  String nm(nmBuf);
  if (!isSafeVaultName(nm)) return sendCorsJson(req, "{\"err\":\"bad_name\"}", 400);
  fs::FS *fs = puckFS();
  if (fs) fs->remove("/audio/" + nm);
  refreshStorageStats();
  return sendCorsJson(req, "{\"library\":" + buildMusicLibraryJson() + "}");
}

static esp_err_t hHudNoop(httpd_req_t *req) {
  return sendCorsJson(req, "{\"hud\":{\"focus_peaking\":false,\"zebra\":false}}");
}

static esp_err_t hSpeakerStatusEcho(httpd_req_t *req) {
  (void)readReqBody(req);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hOkEcho(httpd_req_t *req) {
  (void)readReqBody(req);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hStorageRemount(httpd_req_t *req) {
  (void)readReqBody(req);
  if (g_puck.sdMounted) {
    SD.end();
    g_puck.sdMounted = false;
  }
  initPuckStorage();
  return sendCorsJson(req, buildFullStatusJson());
}

// Two-Way Intercom Port 80 Control & Low-Latency Talk Uplink Handlers
static esp_err_t hIntercomStart(httpd_req_t *req) {
  (void)readReqBody(req);
  stopStandaloneRadio();
  g_puck.intercomActive = true;
  g_puck.intercomRinging = false;
  return sendCorsJson(req, "{\"intercom\":" + buildIntercomStatusJson() + "}");
}

static esp_err_t hIntercomStop(httpd_req_t *req) {
  (void)readReqBody(req);
  stopIntercomSession();
  return sendCorsJson(req, "{\"intercom\":" + buildIntercomStatusJson() + "}");
}

static esp_err_t hIntercomRing(httpd_req_t *req) {
  (void)readReqBody(req);
  triggerIntercomRing();
  return sendCorsJson(req, "{\"intercom\":" + buildIntercomStatusJson() + "}");
}

static esp_err_t hIntercomConfig(httpd_req_t *req) {
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) == DeserializationError::Ok && doc["button_mode"].is<bool>()) {
    savePuckIntercomBtnPref(doc["button_mode"].as<bool>());
  }
  return sendCorsJson(req, "{\"intercom\":" + buildIntercomStatusJson() + "}");
}

static esp_err_t hIntercomTx(httpd_req_t *req) {
  if (!g_spkReady) return sendCorsJson(req, "{\"err\":\"speaker_offline\"}", 503);
  if (g_puck.radioPlaying) stopStandaloneRadio();
  g_puck.intercomActive = true;
  g_puck.intercomRinging = false;
  g_puck.intercomTxUntilMs = millis() + 480UL;
  g_spkApplyHwVol = true;

  uint8_t buf[2048];
  size_t rem = min((size_t)req->content_len, (size_t)16384);
  uint8_t carry = 0;
  bool hasCarry = false;
  while (rem > 0) {
    size_t off = hasCarry ? 1 : 0;
    if (hasCarry) { buf[0] = carry; hasCarry = false; }
    int got = httpd_req_recv(req, (char *)(buf + off), min(rem, sizeof(buf) - off));
    if (got <= 0) break;
    rem -= (size_t)got;
    size_t tot = off + (size_t)got;
    size_t even = tot & ~((size_t)1);
    if (even >= 2) pushSpkEvenBytes(buf, even);
    if (tot & 1) { carry = buf[even]; hasCarry = true; }
  }
  return sendCorsJson(req, "{\"ok\":true}");
}

// Port 81 Dedicated Non-Blocking Low-Latency MJPEG Stream Handler
static esp_err_t hMjpegStream(httpd_req_t *req) {
  if (!g_cam.ready) {
    httpd_resp_send_500(req);
    return ESP_FAIL;
  }
  int sockfd = httpd_req_to_sockfd(req);
  if (sockfd >= 0) {
    int one = 1;
    setsockopt(sockfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  }
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_type(req, "multipart/x-mixed-replace;boundary=frame");

  g_httpStreamActive = true;
  char partHdr[96];
  esp_err_t res = ESP_OK;

  while (res == ESP_OK) {
    if (g_camHoldForCmd || g_cam.micOnlyMode || g_puck.lecRecording) {
      vTaskDelay(pdMS_TO_TICKS(25));
      continue;
    }
    camera_fb_t *fb = nullptr;
    if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(150)) == pdTRUE) {
      if (!g_camHoldForCmd && g_cam.ready) fb = esp_camera_fb_get();
      xSemaphoreGive(g_camMtx);
    }
    if (!fb) {
      vTaskDelay(pdMS_TO_TICKS(20));
      continue;
    }
    if (isValidJpeg(fb)) {
      uint32_t now = millis();
      uint32_t dt = now - g_lastFrameMs;
      g_lastFrameMs = now;
      if (dt > 0 && dt < 2000) {
        float inst = 1000.0f / (float)dt;
        g_cam.measuredFps = (g_cam.measuredFps <= 0.1f) ? inst : (0.85f * g_cam.measuredFps + 0.15f * inst);
      }
      g_cam.frameCount++;
      if (g_puck.sentryArmed) evaluateSentryMotion(fb->len);
      int hlen = snprintf(partHdr, sizeof(partHdr),
                          "\r\n--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n",
                          (unsigned)fb->len);
      res = httpd_resp_send_chunk(req, partHdr, hlen);
      if (res == ESP_OK) res = httpd_resp_send_chunk(req, (const char *)fb->buf, fb->len);
    }
    esp_camera_fb_return(fb);
    uint32_t paceMs = g_puck.intercomActive ? 110 : (g_puck.radioPlaying ? 75 : 8);
    vTaskDelay(pdMS_TO_TICKS(paceMs));
  }

  g_httpStreamActive = false;
  return res;
}

static void startDualHttpServers() {
  if (!g_ctrlHttpd) {
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.server_port = 80;
    cfg.ctrl_port = 32768;
    cfg.max_uri_handlers = 62;
    cfg.stack_size = 10240;
    cfg.core_id = 1;
    cfg.lru_purge_enable = true;
    if (httpd_start(&g_ctrlHttpd, &cfg) == ESP_OK) {
      const httpd_uri_t uris[] = {
        {"/",                     HTTP_GET,    hIndex,             nullptr},
        {"/lite",                 HTTP_GET,    hLite,              nullptr},
        {SPA_JS_PATH,             HTTP_GET,    hSpaJs,             nullptr},
        {SPA_CSS_PATH,            HTTP_GET,    hSpaCss,            nullptr},
        {"/manifest.webmanifest", HTTP_GET,    hManifest,          nullptr},
        {"/manifest.json",        HTTP_GET,    hManifest,          nullptr},
        {"/icon.svg",             HTTP_GET,    hIcon,              nullptr},
        {"/api/auth/session",     HTTP_GET,    hAuthSession,       nullptr},
        {"/api/status",           HTTP_GET,    hStatus,            nullptr},
        {"/status",               HTTP_GET,    hStatus,            nullptr},
        {"/api/capture",          HTTP_GET,    hCapture,           nullptr},
        {"/capture",              HTTP_GET,    hCapture,           nullptr},
        {"/api/camera",           HTTP_POST,   hCameraPost,        nullptr},
        {"/api/hardware/command", HTTP_POST,   hHardwareCommand,   nullptr},
        {"/api/hardware/release", HTTP_POST,   hOkEcho,            nullptr},
        {"/api/demo",             HTTP_POST,   hOkEcho,            nullptr},
        {"/api/calibrate/dark",   HTTP_POST,   hOkEcho,            nullptr},
        {"/api/live-edit",        HTTP_POST,   hOkEcho,            nullptr},
        {"/api/video/start",      HTTP_POST,   hOkEcho,            nullptr},
        {"/api/video/stop",       HTTP_POST,   hOkEcho,            nullptr},
        {"/api/timelapse/start",  HTTP_POST,   hOkEcho,            nullptr},
        {"/api/timelapse/stop",   HTTP_POST,   hOkEcho,            nullptr},
        {"/api/gallery",          HTTP_GET,    hGallery,           nullptr},
        {"/api/audio/list",       HTTP_GET,    hAudioList,         nullptr},
        {"/api/lectures",         HTTP_GET,    hLectureList,       nullptr},
        {"/api/lecture/start",    HTTP_POST,   hLectureStart,      nullptr},
        {"/api/lecture/stop",     HTTP_POST,   hLectureStop,       nullptr},
        {"/api/lectures/file",    HTTP_GET,    hLectureFile,       nullptr},
        {"/api/lectures/delete",  HTTP_DELETE, hLectureDelete,     nullptr},
        {"/api/lectures/play",    HTTP_POST,   hLecturePlay,       nullptr},
        {"/api/music/library",    HTTP_GET,    hMusicLib,          nullptr},
        {"/api/music/upload",     HTTP_POST,   hMusicUpload,       nullptr},
        {"/api/music/play",       HTTP_POST,   hMusicPlay,         nullptr},
        {"/api/music/delete",     HTTP_DELETE, hMusicDelete,       nullptr},
        {"/api/hud",              HTTP_POST,   hHudNoop,           nullptr},
        {"/api/photo",            HTTP_GET,    hPhotoGet,          nullptr},
        {"/api/photo",            HTTP_DELETE, hPhotoDelete,       nullptr},
        {"/api/radio/presets",    HTTP_GET,    hRadioPresets,      nullptr},
        {"/api/radio/play",       HTTP_POST,   hRadioPlay,         nullptr},
        {"/api/radio/stop",       HTTP_POST,   hRadioStop,         nullptr},
        {"/api/speaker/volume",   HTTP_POST,   hSpeakerVol,        nullptr},
        {"/api/speaker/stop",     HTTP_POST,   hRadioStop,         nullptr},
        {"/api/speaker/pause",    HTTP_POST,   hRadioStop,         nullptr},
        {"/api/speaker/eq",       HTTP_POST,   hSpeakerStatusEcho, nullptr},
        {"/api/speaker/hifi",     HTTP_POST,   hSpeakerStatusEcho, nullptr},
        {"/api/speaker/sleep",    HTTP_POST,   hSpeakerStatusEcho, nullptr},
        {"/api/speaker/seek",     HTTP_POST,   hSpeakerStatusEcho, nullptr},
        {"/api/wifi/scan",        HTTP_GET,    hWifiScan,          nullptr},
        {"/api/wifi/config",      HTTP_POST,   hWifiConfig,        nullptr},
        {"/api/ble",              HTTP_POST,   hBlePost,           nullptr},
        {"/api/ble/scan",         HTTP_GET,    hBleScan,           nullptr},
        {"/api/sentry",           HTTP_POST,   hSentryPost,        nullptr},
        {"/api/sentry/clear",     HTTP_POST,   hSentryClear,       nullptr},
        {"/api/storage/remount",  HTTP_POST,   hStorageRemount,    nullptr},
        {"/api/intercom/start",   HTTP_POST,   hIntercomStart,     nullptr},
        {"/api/intercom/stop",    HTTP_POST,   hIntercomStop,      nullptr},
        {"/api/intercom/ring",    HTTP_POST,   hIntercomRing,      nullptr},
        {"/api/intercom/config",  HTTP_POST,   hIntercomConfig,    nullptr},
        {"/api/intercom/tx",      HTTP_POST,   hIntercomTx,        nullptr},
      };
      for (const auto &u : uris) httpd_register_uri_handler(g_ctrlHttpd, &u);
    }
  }
  if (!g_streamHttpd) {
    httpd_config_t scfg = HTTPD_DEFAULT_CONFIG();
    scfg.server_port = 81;
    scfg.ctrl_port = 32769;
    scfg.max_uri_handlers = 4;
    scfg.stack_size = 8192;
    scfg.core_id = 1;
    scfg.lru_purge_enable = true;
    if (httpd_start(&g_streamHttpd, &scfg) == ESP_OK) {
      const httpd_uri_t sUri = {"/stream", HTTP_GET, hMjpegStream, nullptr};
      httpd_register_uri_handler(g_streamHttpd, &sUri);
    }
  }
  startIntercomAudioServer();
}

static void stopDualHttpServers() {
  stopIntercomAudioServer();
  if (g_streamHttpd) { httpd_stop(g_streamHttpd); g_streamHttpd = nullptr; }
  if (g_ctrlHttpd)   { httpd_stop(g_ctrlHttpd);   g_ctrlHttpd = nullptr; }
}

static void setupWifiAndServers(bool forceApOnly) {
  g_wifiEnabled = true;
  g_puck.wifiStaOk = false;
  g_puck.wifiApActive = false;
  WiFi.persistent(false);
  WiFi.setHostname("charm");

  // Always bring up rock-solid SoftAP (192.168.4.1, Ch 6) — even in STA mode via WIFI_AP_STA
  // so "CHARM-MAGPUCK" NEVER disappears if home Wi-Fi drops or changes!
  const bool trySta = (!forceApOnly && g_puck.staSsid.length() > 0);
  WiFi.mode(trySta ? WIFI_AP_STA : WIFI_AP);
  IPAddress apIp(192, 168, 4, 1);
  IPAddress apMask(255, 255, 255, 0);
  WiFi.softAPConfig(apIp, apIp, apMask);
  if (WiFi.softAP(AP_SSID, AP_PASS, 6, 0, 4)) {
    g_puck.wifiApActive = true;
    g_puck.ipStr = WiFi.softAPIP().toString();
  }

  if (trySta) {
    WiFi.begin(g_puck.staSsid.c_str(), g_puck.staPass.c_str());
    uint32_t t0 = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - t0 < 6000) {
      pollSerialCommands();
      delay(120);
    }
    if (WiFi.status() == WL_CONNECTED) {
      g_puck.wifiStaOk = true;
      g_puck.ipStr = WiFi.localIP().toString();
    } else {
      // Drop idle STA scan cleanly so AP stays fast & rock-solid
      WiFi.disconnect(false);
      WiFi.mode(WIFI_AP);
      WiFi.softAPConfig(apIp, apIp, apMask);
      WiFi.softAP(AP_SSID, AP_PASS, 6, 0, 4);
      g_puck.wifiApActive = true;
      g_puck.ipStr = WiFi.softAPIP().toString();
    }
  }

  WiFi.setSleep(false);
  WiFi.setTxPower(WIFI_POWER_17dBm); // Strong 50mW range while keeping OV3660 3.3V rail clean
  if (MDNS.begin("charm")) {
    MDNS.addService("http", "tcp", 80);
  }
  startDualHttpServers();
}

static void pollWifiHealthWatchdog() {
  static uint32_t lastThermMs = 0;
  uint32_t now = millis();
  // Thermal Guard + Die Temperature Telemetry (every 5s)
  if (now - lastThermMs >= 5000UL) {
    lastThermMs = now;
    float tc = temperatureRead();
    if (tc > 0.0f && tc < 125.0f) {
      g_puck.chipTempC = (g_puck.chipTempC <= 1.0f) ? tc : (g_puck.chipTempC * 0.7f + tc * 0.3f);
      if (!g_puck.thermalThrottle && g_puck.chipTempC >= 78.0f) {
        g_puck.thermalThrottle = true;
        if (g_wifiEnabled) WiFi.setTxPower(WIFI_POWER_13dBm);
      } else if (g_puck.thermalThrottle && g_puck.chipTempC <= 70.0f) {
        g_puck.thermalThrottle = false;
        if (g_wifiEnabled) WiFi.setTxPower(WIFI_POWER_17dBm);
      }
      if (g_puck.chipTempC >= 83.0f && g_cam.irPwm > 0) {
        g_cam.irPwm = 0;
        ledcWrite(IR_LED_PIN, 0);
      }
    }
  }

  if (!g_wifiEnabled) return;
  static uint32_t lastCheckMs = 0;
  if (now - lastCheckMs < 15000UL) return;
  lastCheckMs = now;
  wifi_mode_t m = WiFi.getMode();
  if (m == WIFI_OFF || (!g_puck.wifiStaOk && WiFi.softAPIP()[0] == 0)) {
    setupWifiAndServers(true);
  } else if (!g_ctrlHttpd || !g_streamHttpd) {
    startDualHttpServers();
  }
}

// -----------------------------------------------------------------------------
// USB Command Parser (100% v1.1 + New v2.0 WIFICFG / SPKVOL / SPKADPCM / RADIO)
// -----------------------------------------------------------------------------
static uint32_t s_binRemain = 0;
static uint32_t s_binLastRxMs = 0;
static uint8_t  s_binCarry = 0;
static bool     s_binHasCarry = false;

static size_t decodeBase64ToBuf(const char *src, size_t len, uint8_t *dst, size_t maxDst) {
  static const int8_t b64Lut[128] = {
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,62,-1,-1,-1,63,
    52,53,54,55,56,57,58,59,60,61,-1,-1,-1,-1,-1,-1,
    -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,
    15,16,17,18,19,20,21,22,23,24,25,-1,-1,-1,-1,-1,
    -1,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,
    41,42,43,44,45,46,47,48,49,50,51,-1,-1,-1,-1,-1
  };
  size_t out = 0;
  uint32_t acc = 0;
  int bits = 0;
  for (size_t i = 0; i < len && out < maxDst; i++) {
    uint8_t ch = (uint8_t)src[i];
    if (ch == '=' || ch >= 128) continue;
    int8_t v = b64Lut[ch];
    if (v < 0) continue;
    acc = (acc << 6) | (uint32_t)v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      dst[out++] = (uint8_t)((acc >> bits) & 0xFF);
    }
  }
  return out;
}

static void handleCommandBuf(const char *raw, size_t len, bool fromUsb) {
  while (len > 0 && (raw[len - 1] == ' ' || raw[len - 1] == '\t' || raw[len - 1] == '\r')) len--;
  while (len > 0 && (*raw == ' ' || *raw == '\t')) { raw++; len--; }
  if (len == 0) return;

  if (fromUsb) {
    g_usbHostActive = true;
    g_lastUsbCmdMs = millis();
  }

  if (len > 5 && strncmp(raw, "SPKB ", 5) == 0) {
    if (g_puck.radioPlaying) stopStandaloneRadio();
    g_spkApplyHwVol = false;
    long n = atol(raw + 5);
    if (n > 0 && n <= 16384) { s_binRemain = (uint32_t)n; s_binHasCarry = false; s_binLastRxMs = millis(); }
    return;
  }

  if (len > 6 && strncmp(raw, "SPK64 ", 6) == 0) {
    if (g_puck.radioPlaying) stopStandaloneRadio();
    g_spkApplyHwVol = false;
    static uint8_t decBuf[2048];
    size_t decLen = decodeBase64ToBuf(raw + 6, len - 6, decBuf, sizeof(decBuf));
    pushSpkEvenBytes(decBuf, decLen);
    return;
  }

  if (len > 9 && strncmp(raw, "SPKADPCM ", 9) == 0) {
    if (g_puck.radioPlaying) stopStandaloneRadio();
    static uint8_t adBuf[1024];
    static int16_t pcmOut[2048];
    size_t adLen = decodeBase64ToBuf(raw + 9, len - 9, adBuf, sizeof(adBuf));
    size_t nSamp = decodeImaAdpcmBlock(adBuf, adLen, pcmOut, 2048);
    if (nSamp > 0) pushSpkEvenBytes((const uint8_t *)pcmOut, nSamp * 2);
    return;
  }

  if (len == 7 && strncmp(raw, "SPKSTOP", 7) == 0) {
    stopStandaloneRadio();
    s_binRemain = 0;
    s_binHasCarry = false;
    sendAudioCredit();
    return;
  }

  String cmd(raw);
  cmd.trim();
  String upper = cmd;
  upper.toUpperCase();

  if (upper == "PING") {
    sendStatusTelemetry();
  } else if (upper.startsWith("SPKVOL ")) {
    savePuckVolumePref((uint8_t)constrain(cmd.substring(7).toInt(), 0, 100));
    g_spkApplyHwVol = true;
    sendStatusTelemetry();
  } else if (upper.startsWith("WIFICFG ")) {
    String rest = cmd.substring(8);
    int bar = rest.indexOf('|');
    if (bar > 0) {
      savePuckWifiPrefs(rest.substring(0, bar), rest.substring(bar + 1));
      stopDualHttpServers();
      setupWifiAndServers(false);
    }
    sendStatusTelemetry();
  } else if (upper.startsWith("RADIO ")) {
    g_spkApplyHwVol = true;
    startStandaloneRadio(cmd.substring(6), "USB Radio");
    sendStatusTelemetry();
  } else if (upper == "RADIOSTOP") {
    stopStandaloneRadio();
    sendStatusTelemetry();
  } else if (upper.startsWith("BLEMODE ")) {
    int m = cmd.substring(8).toInt();
    savePuckBlePrefs((PuckBleMode)constrain(m, 0, 2), g_puck.bleOwnerMatch, g_puck.bleDisarmRssi);
    applyBleMode(g_puck.bleMode);
    sendStatusTelemetry();
  } else if (upper == "REINIT") {
    acquireCameraExclusive();
    if (g_cam.ready) { esp_camera_deinit(); g_cam.ready = false; delay(60); }
    g_cam.ready = initCamera();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("WIFI ")) {
    bool on = (cmd.substring(5).toInt() != 0);
    if (on && !g_wifiEnabled) setupWifiAndServers(false);
    else if (!on && g_wifiEnabled) {
      stopStandaloneRadio();
      stopDualHttpServers();
      g_wifiEnabled = false;
      g_puck.wifiStaOk = false;
      g_puck.wifiApActive = false;
      WiFi.mode(WIFI_OFF);
    }
    sendStatusTelemetry();
  } else if (upper == "SNAP") {
    acquireCameraExclusive(); performHeroCapture(0x00, false); releaseCameraExclusive();
  } else if (upper == "SNAPSAVE") {
    acquireCameraExclusive(); performHeroCapture(0x00, true); releaseCameraExclusive();
  } else if (upper == "BRACKET") {
    acquireCameraExclusive(); performExposureBracket(); releaseCameraExclusive();
  } else if (upper.startsWith("BURST")) {
    int n = cmd.substring(5).toInt();
    acquireCameraExclusive(); performPixelBurst(n > 0 ? (uint8_t)n : 5, false); releaseCameraExclusive();
  } else if (upper.startsWith("LIVEBURST")) {
    acquireCameraExclusive(); performPixelBurst(4, true); releaseCameraExclusive();
  } else if (upper == "AUDIO") {
    captureAudioSnippetMs(1200);
  } else if (upper.startsWith("STREAM ")) {
    g_cam.streamEnabled = (cmd.substring(7).toInt() != 0); sendStatusTelemetry();
  } else if (upper.startsWith("AVSTREAM ")) {
    bool on = (cmd.substring(9).toInt() != 0);
    if (on && !g_cam.avStream) drainStaleMicDma(10);
    g_cam.avStream = on; sendStatusTelemetry();
  } else if (upper.startsWith("MICMODE ")) {
    bool on = (cmd.substring(8).toInt() != 0);
    if (on) acquireCameraExclusive();
    g_cam.micOnlyMode = on;
    if (on) {
      g_cam.irPwm = 0; ledcWrite(IR_LED_PIN, 0); digitalWrite(STATUS_LED_PIN, LOW); drainStaleMicDma(10);
    } else {
      drainStaleMicDma(10); releaseCameraExclusive();
    }
    sendStatusTelemetry();
  } else if (upper.startsWith("IR ")) {
    g_cam.irPwm = (uint8_t)constrain(cmd.substring(3).toInt(), 0, 255);
    ledcWrite(IR_LED_PIN, g_cam.irPwm); sendStatusTelemetry();
  } else if (upper.startsWith("CHIME ")) {
    g_cam.chimeEnabled = (cmd.substring(6).toInt() != 0);
    if (g_cam.chimeEnabled) playShutterClick(false);
    sendStatusTelemetry();
  } else if (upper.startsWith("EXP ")) {
    g_cam.exposure = (int8_t)constrain(cmd.substring(4).toInt(), -2, 2);
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("CONTRAST ")) {
    g_cam.contrast = (int8_t)constrain(cmd.substring(9).toInt(), -2, 2);
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("SAT ")) {
    g_cam.saturation = (int8_t)constrain(cmd.substring(4).toInt(), -2, 2);
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("BRIGHT ")) {
    g_cam.brightness = (int8_t)constrain(cmd.substring(7).toInt(), -2, 2);
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("PREVIEW ")) {
    acquireCameraExclusive(); g_cam.previewRes = parseRes(cmd.substring(8), g_cam.previewRes); restorePreviewSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("CAPRES ")) {
    g_cam.heroRes = parseRes(cmd.substring(7), g_cam.heroRes); sendStatusTelemetry();
  } else if (upper.startsWith("QUALITY ")) {
    g_cam.heroQuality = (uint8_t)constrain(cmd.substring(8).toInt(), 1, 35); sendStatusTelemetry();
  } else if (upper.startsWith("HMIRROR ")) {
    acquireCameraExclusive(); sensor_t *s = esp_camera_sensor_get(); if (s) { g_cam.hmirror = cmd.substring(8).toInt() != 0; s->set_hmirror(s, g_cam.hmirror ? 1 : 0); } releaseCameraExclusive();
  } else if (upper.startsWith("VFLIP ")) {
    acquireCameraExclusive(); sensor_t *s = esp_camera_sensor_get(); if (s) { g_cam.vflip = cmd.substring(6).toInt() != 0; s->set_vflip(s, g_cam.vflip ? 1 : 0); } releaseCameraExclusive();
  } else if (upper.startsWith("MANUALEXP_MS ")) {
    String rest = cmd.substring(13); rest.trim();
    int sp = rest.indexOf(' ');
    int ms = (sp >= 0) ? rest.substring(0, sp).toInt() : rest.toInt();
    int gain = (sp >= 0) ? rest.substring(sp + 1).toInt() : 16;
    if (ms <= 0) { g_cam.manualExpOn = false; g_cam.manualExpMs = 0; }
    else { g_cam.manualExpOn = true; g_cam.manualExpMs = (uint16_t)constrain(((ms + 5) / 10) * 10, 10, 250); g_cam.manualAgcGain = (uint8_t)constrain(gain, 0, 30); }
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("MANUALEXP ")) {
    String rest = cmd.substring(10); rest.trim();
    int sp = rest.indexOf(' ');
    int rows = (sp >= 0) ? rest.substring(0, sp).toInt() : rest.toInt();
    int gain = (sp >= 0) ? rest.substring(sp + 1).toInt() : 12;
    g_cam.manualExpMs = 0;
    if (rows <= 0) g_cam.manualExpOn = false;
    else { g_cam.manualExpOn = true; g_cam.manualAecRows = (uint16_t)constrain(rows, 16, 4096); g_cam.manualAgcGain = (uint8_t)constrain(gain, 0, 30); }
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  } else if (upper.startsWith("GAINCEIL ")) {
    int x = cmd.substring(9).toInt();
    if (x >= 32) g_cam.gainCeiling = GAINCEILING_32X;
    else if (x >= 16) g_cam.gainCeiling = GAINCEILING_16X;
    else if (x >= 8) g_cam.gainCeiling = GAINCEILING_8X;
    else g_cam.gainCeiling = GAINCEILING_4X;
    acquireCameraExclusive(); applySensorSettings(); releaseCameraExclusive(); sendStatusTelemetry();
  }
}

static void pollSerialCommands(bool deferNonAudio) {
  static char lineBuf[2560];
  static size_t lineLen = 0;

  if (s_binRemain > 0 && (millis() - s_binLastRxMs > 80)) {
    s_binRemain = 0; s_binHasCarry = false;
  }

  while (Serial.available()) {
    if (s_binRemain > 0) {
      static uint8_t tmp[514];
      size_t offset = 0;
      if (s_binHasCarry) { tmp[0] = s_binCarry; offset = 1; s_binHasCarry = false; }
      int avail = Serial.available();
      size_t toRead = min((size_t)avail, min((size_t)s_binRemain, sizeof(tmp) - offset));
      if (toRead == 0) break;
      size_t got = Serial.readBytes(tmp + offset, toRead);
      s_binLastRxMs = millis();
      s_binRemain -= (uint32_t)got;
      size_t tot = offset + got;
      size_t evenLen = tot & ~((size_t)1);
      if (evenLen >= 2) pushSpkEvenBytes(tmp, evenLen);
      if ((tot & 1) && s_binRemain > 0) { s_binHasCarry = true; s_binCarry = tmp[evenLen]; }
      continue;
    }

    int c = Serial.read();
    if (c < 0) break;
    if (c == '\r') continue;
    if (c == '\n') {
      lineBuf[lineLen] = '\0';
      if (lineLen > 0) {
        bool isFastAudio =
            (lineLen > 5 && strncmp(lineBuf, "SPKB ", 5) == 0) ||
            (lineLen > 6 && strncmp(lineBuf, "SPK64 ", 6) == 0) ||
            (lineLen > 9 && strncmp(lineBuf, "SPKADPCM ", 9) == 0);
        if (deferNonAudio && !isFastAudio) {
          g_deferredCmd = String(lineBuf);
        } else {
          handleCommandBuf(lineBuf, lineLen, true);
        }
      }
      lineLen = 0;
    } else if (lineLen < sizeof(lineBuf) - 1) {
      lineBuf[lineLen++] = (char)c;
    }
  }
}

// -----------------------------------------------------------------------------
// Background USB Camera Task & Standalone On-Device Motion Sentry
// -----------------------------------------------------------------------------
static void camLiveTask(void *) {
  for (;;) {
    if (!g_usbHostActive || !g_cam.ready || !g_cam.streamEnabled || g_cam.micOnlyMode || g_camHoldForCmd || !g_liveFbQueue) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(15));
      continue;
    }
    if (uxQueueMessagesWaiting(g_liveFbQueue) > 0) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(4));
      continue;
    }
    g_camLiveIdle = false;
    camera_fb_t *fb = nullptr;
    if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(100)) == pdTRUE) {
      if (!g_camHoldForCmd && g_cam.ready) fb = esp_camera_fb_get();
      xSemaphoreGive(g_camMtx);
    }
    if (g_camHoldForCmd || !g_cam.streamEnabled || g_cam.micOnlyMode || !g_usbHostActive) {
      if (fb) esp_camera_fb_return(fb);
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(8));
      continue;
    }
    if (fb) {
      if (xQueueSend(g_liveFbQueue, &fb, 0) != pdTRUE) esp_camera_fb_return(fb);
    } else {
      vTaskDelay(pdMS_TO_TICKS(6));
    }
    g_camLiveIdle = true;
    vTaskDelay(pdMS_TO_TICKS(g_spkActive ? 42 : (g_cam.avStream ? 2 : 12)));
  }
}

static void pollStandaloneMotionSentry() {
  // Handle deferred Sentry snap requested cleanly from live MJPEG stream or idle poll
  if (g_sentryPendingSnap && g_cam.ready && !g_puck.lecRecording) {
    g_sentryPendingSnap = false;
    g_puck.sentryTriggers++;
    bool prevChime = g_cam.chimeEnabled;
    g_cam.chimeEnabled = g_puck.sentryChime;
    acquireCameraExclusive();
    performHeroCapture(0x00, true, "SENTRY");
    releaseCameraExclusive();
    g_cam.chimeEnabled = prevChime;
    recordSentryEvent(g_puck.lastSavedPhoto, "Motion " + String(g_puck.sentryMotionPct) + "%", g_puck.sentryMotionPct);
    return;
  }

  if (!g_puck.sentryArmed || g_puck.sentryDisarmedBle || !g_cam.ready || g_usbHostActive || g_httpStreamActive || g_puck.lecRecording) {
    return;
  }
  static uint32_t lastCheckMs = 0;
  uint32_t now = millis();
  if (now - lastCheckMs < 350UL) return;
  lastCheckMs = now;

  camera_fb_t *fb = nullptr;
  if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(80)) == pdTRUE) {
    if (!g_camHoldForCmd) fb = esp_camera_fb_get();
    xSemaphoreGive(g_camMtx);
  }
  if (!fb) return;
  size_t len = fb->len;
  esp_camera_fb_return(fb);
  evaluateSentryMotion(len);
}

// -----------------------------------------------------------------------------
// Pocket Button (GPIO 0): 1-Press Call (Doorbell Mode) / Double-Tap Call / Shutter / 1s Voice Note / 3.5s SOS
// -----------------------------------------------------------------------------
static uint32_t g_btnPendingTapMs = 0;

static void executeSingleTapAction() {
  if (g_puck.intercomActive && !g_puck.intercomRinging) {
    // Active call -> single tap ends call cleanly
    stopIntercomSession();
    playShutterClick(false);
    return;
  }
  if (g_puck.intercomButtonMode) {
    // One-Press Telecom/Doorbell Mode: single press rings iPhone & opens live 2-way voice!
    digitalWrite(STATUS_LED_PIN, HIGH);
    triggerIntercomRing();
    delay(80);
    digitalWrite(STATUS_LED_PIN, LOW);
    return;
  }
  if (g_puck.bleMode == BLE_MODE_HID && g_puck.bleConnected) {
    playShutterClick(false);
    bleSendShutterClick();
  } else if (g_usbHostActive) {
    sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"btn_snap\"}");
    acquireCameraExclusive();
    performHeroCapture(0x80, false);
    releaseCameraExclusive();
  } else {
    acquireCameraExclusive();
    performHeroCapture(0x00, true, "IMG");
    releaseCameraExclusive();
  }
}

static void pollHardwareShutterButton() {
  bool cur = (digitalRead(SHUTTER_BTN_PIN) == HIGH);
  uint32_t now = millis();

  // Fire deferred single-tap after 360 ms if no 2nd tap (double-tap) arrived
  if (g_btnPendingTapMs > 0 && cur && (now - g_btnPendingTapMs >= 360UL)) {
    g_btnPendingTapMs = 0;
    executeSingleTapAction();
  }

  if (g_btnPrev && !cur) {
    g_btnDownMs = now;
    g_btnMedFired = false;
    g_btnSosFired = false;
  } else if (!g_btnPrev && !cur) {
    uint32_t held = now - g_btnDownMs;
    if (g_usbHostActive && !g_btnMedFired && held >= 550 && held < 2500) {
      g_btnPendingTapMs = 0;
      g_btnMedFired = true;
      sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"btn_live\",\"count\":4}");
      delay(15);
      acquireCameraExclusive();
      performPixelBurst(4, true);
      releaseCameraExclusive();
    } else if (!g_usbHostActive && !g_btnMedFired && held >= 1000 && held < 3000) {
      g_btnPendingTapMs = 0;
      g_btnMedFired = true;
      if (g_puck.lecRecording) {
        (void)stopStandaloneLectureJson();
        digitalWrite(STATUS_LED_PIN, LOW);
        playShutterClick(true);
      } else {
        g_cam.irPwm = 0;
        ledcWrite(IR_LED_PIN, 0);
        if (startStandaloneLecture("Pocket Note")) {
          digitalWrite(STATUS_LED_PIN, HIGH);
          playShutterClick(false);
        }
      }
    } else if (!g_usbHostActive && !g_btnSosFired && held >= 3500) {
      g_btnPendingTapMs = 0;
      g_btnSosFired = true;
      g_puck.lastSosMs = now;
      if (g_puck.lecRecording) (void)stopStandaloneLectureJson();
      digitalWrite(STATUS_LED_PIN, HIGH);
      playSosBeaconTone();
      acquireCameraExclusive();
      performHeroCapture(0x00, true, "SOS");
      releaseCameraExclusive();
    }
  } else if (!g_btnPrev && cur) {
    uint32_t held = now - g_btnDownMs;
    if (!g_btnMedFired && !g_btnSosFired && held >= 40) {
      if (g_puck.intercomButtonMode) {
        // Immediate 1-press call in Doorbell Mode (zero 360 ms wait!)
        g_btnPendingTapMs = 0;
        executeSingleTapAction();
      } else if (g_btnPendingTapMs > 0 && (now - g_btnPendingTapMs < 360UL)) {
        // Double-Tap in Camera Mode -> Ring Intercom Call immediately!
        g_btnPendingTapMs = 0;
        digitalWrite(STATUS_LED_PIN, HIGH);
        triggerIntercomRing();
        delay(80);
        digitalWrite(STATUS_LED_PIN, LOW);
      } else {
        g_btnPendingTapMs = now;
      }
    }
  }
  g_btnPrev = cur;
}

// -----------------------------------------------------------------------------
// Arduino Entrypoints
// -----------------------------------------------------------------------------
void setup() {
  // 16 KB USB RX buffer (down from 64 KB) frees +48 KB of precious internal SRAM
  // so minimp3, TLS radio, Wi-Fi AP+STA, and BLE all have massive stack & heap headroom!
  Serial.setRxBufferSize(16384);
  Serial.setTxBufferSize(4096);
  Serial.begin(921600);
  delay(250);

  pinMode(STATUS_LED_PIN, OUTPUT);
  digitalWrite(STATUS_LED_PIN, LOW);
  pinMode(SHUTTER_BTN_PIN, INPUT_PULLUP);
  // 40 kHz high-frequency PWM eliminates rolling-shutter flicker/banding on OV3660 at ANY IR brightness (1-99%)!
  ledcAttach(IR_LED_PIN, 40000, 8);
  ledcWrite(IR_LED_PIN, 0);

  loadPuckPrefs();

  // Panic boot-loop fuse: if previous boot panicked (e.g. BLE+WiFi DRAM exhaustion),
  // auto-clear BLE mode in NVS so Wi-Fi AP & camera ALWAYS boot cleanly!
  esp_reset_reason_t rr = esp_reset_reason();
  if (rr == ESP_RST_PANIC || rr == ESP_RST_INT_WDT || rr == ESP_RST_TASK_WDT) {
    if (g_puck.bleMode != BLE_MODE_OFF) {
      savePuckBlePrefs(BLE_MODE_OFF, g_puck.bleOwnerMatch, g_puck.bleDisarmRssi);
    }
  }

  initPuckStorage();
  initAudioSubsystems();

  g_camMtx = xSemaphoreCreateMutex();
  g_liveFbQueue = xQueueCreate(1, sizeof(camera_fb_t *));
  g_cam.ready = initCamera();
  if (g_liveFbQueue) {
    xTaskCreatePinnedToCore(camLiveTask, "camLive", 4096, nullptr, 1, nullptr, 0);
  }

  // Boot directly into Standalone Phone Mode (Always-On Dual AP+STA + 17dBm + Dual-Port HTTP)
  if (g_puck.wifiBootOn) {
    setupWifiAndServers(false);
  }

  // Restore persisted BLE mode ONLY if plenty of internal SRAM remains (never crashes Wi-Fi!)
  if (g_puck.bleMode != BLE_MODE_OFF) {
    applyBleMode(g_puck.bleMode);
  }

  if (g_cam.ready) {
    digitalWrite(STATUS_LED_PIN, HIGH);
    delay(80);
    digitalWrite(STATUS_LED_PIN, LOW);
    playShutterClick(false);
  }
}

// Smart Hardware Battery Manager (cuts idle Wi-Fi radio draw ~50% + auto-shuts forgotten IR LED)
static bool g_ecoWifiSleep = false;
static uint32_t g_lastActiveMediaMs = 0;

static void pollHardwareBatteryManager() {
  uint32_t now = millis();
  bool busyNow = g_httpStreamActive || g_puck.radioPlaying || g_puck.intercomActive ||
                 g_puck.lecRecording || g_usbHostActive || g_puck.sentryArmed;
  if (busyNow) {
    g_lastActiveMediaMs = now;
    if (g_ecoWifiSleep && g_wifiEnabled) {
      WiFi.setSleep(WIFI_PS_NONE);
      g_ecoWifiSleep = false;
    }
    return;
  }
  uint32_t idleMs = now - g_lastActiveMediaMs;
  if (!g_ecoWifiSleep && g_wifiEnabled && idleMs > 12000UL) {
    // Drop Wi-Fi radio into low-power modem sleep during idle (wakes in <100ms on any phone request)
    WiFi.setSleep(WIFI_PS_MIN_MODEM);
    g_ecoWifiSleep = true;
  }
  // Auto-shut off invisible 940 nm IR LED (~120 mA) if left on while camera is idle for >3 min
  if (g_cam.irPwm > 0 && idleMs > 180000UL) {
    g_cam.irPwm = 0;
    ledcWrite(IR_LED_PIN, 0);
  }
}

void loop() {
  if (g_deferredCmd.length() > 0) {
    String dc = g_deferredCmd;
    g_deferredCmd = "";
    handleCommandBuf(dc.c_str(), dc.length(), true);
  }
  pollSerialCommands(false);
  pollHardwareShutterButton();
  pollIntercomRingChime();
  pollBlePresenceIfNeeded();
  pollStandaloneMotionSentry();
  pollWifiHealthWatchdog();
  pollHardwareBatteryManager();

  uint32_t now = millis();
  if (g_usbHostActive && (now - g_lastUsbCmdMs > 30000UL) && !g_spkActive && !g_cam.micOnlyMode) {
    // Keep USB alive if frames are still being consumed; drop gracefully if unplugged
    if (Serial.availableForWrite() < 64) {
      g_usbHostActive = false;
    }
  }

  if (g_usbHostActive && g_cam.micOnlyMode) {
    if (g_micReady) {
      static uint8_t pcmChunk[1024];
      size_t got = i2sMic.readBytes((char *)pcmChunk, sizeof(pcmChunk));
      if (got > 0) sendPacket(PKT_AUDIO_PCM, 0x01, 16000, 16, pcmChunk, (uint32_t)got);
      else delay(2);
    } else {
      delay(10);
    }
  } else if (g_usbHostActive && g_cam.ready && g_cam.streamEnabled) {
    pumpNonBlockingMicAudio();
    camera_fb_t *fb = nullptr;
    if (g_liveFbQueue && xQueueReceive(g_liveFbQueue, &fb, 0) == pdTRUE && fb) {
      if (isValidJpeg(fb)) {
        g_cam.badFrameStreak = 0;
        uint32_t dt = now - g_lastFrameMs;
        g_lastFrameMs = now;
        if (dt > 0 && dt < 2000) {
          float inst = 1000.0f / (float)dt;
          g_cam.measuredFps = (g_cam.measuredFps <= 0.1f) ? inst : (0.85f * g_cam.measuredFps + 0.15f * inst);
        }
        g_cam.frameCount++;
        sendPacket(PKT_LIVE_JPEG, 0, fb->width, fb->height, fb->buf, fb->len);
      } else {
        g_cam.badFrameStreak++;
      }
      esp_camera_fb_return(fb);
      if (g_cam.badFrameStreak >= 25) {
        g_cam.badFrameStreak = 0;
        acquireCameraExclusive();
        esp_camera_deinit();
        recoverSccbBus();
        delay(80);
        g_cam.ready = initCamera();
        releaseCameraExclusive();
      }
      pumpNonBlockingMicAudio();
    } else {
      delay(1);
    }
  } else {
    delay(g_ecoWifiSleep ? 24 : 8);
  }

  now = millis();
  if (g_usbHostActive && g_spkActive && (now - g_lastCredMs >= 35)) {
    g_lastCredMs = now;
    sendAudioCredit();
  }
  if (g_usbHostActive && (now - g_lastStatusMs >= 1500)) {
    g_lastStatusMs = now;
    sendStatusTelemetry();
  }
}
