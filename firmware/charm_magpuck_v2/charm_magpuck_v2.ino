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
#include "esp_task_wdt.h"
#include "freertos/event_groups.h"
#include "img_converters.h"
#include <lwip/sockets.h>

#include "puck_state.h"
#include "puck_sse.h"
#include "puck_radio.h"
#include "puck_ble.h"
#include "puck_lecture.h"
#include "puck_intercom.h"
#include "puck_ota.h"
#include "puck_power.h"
#include "puck_mqtt.h"
#include "puck_cam_producer.h"
#include "puck_sentry.h"
#include "puck_portal.h"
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
static volatile int g_streamViewerCount = 0;
static volatile uint32_t g_lastStreamClientMs = 0;
static uint32_t g_lastCaptureMs = 0;
static uint32_t g_captureFailures = 0;
static uint32_t g_statusLedOffAtMs = 0;

void flashStatusLedNonBlocking(uint16_t ms) {
  digitalWrite(STATUS_LED_PIN, HIGH);
  g_statusLedOffAtMs = millis() + (uint32_t)ms;
}

static void pollStatusLedNonBlocking() {
  if (g_statusLedOffAtMs > 0 && (int32_t)(millis() - g_statusLedOffAtMs) >= 0) {
    g_statusLedOffAtMs = 0;
    if (!g_puck.lecRecording) digitalWrite(STATUS_LED_PIN, LOW);
  }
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
static void camProducerTask(void *);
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

static void restorePreviewSettings();

// FW2: RAII scope guard guaranteeing preview restoration + camera unlock on ANY return path!
struct CamExclusiveGuard {
  bool restorePreview;
  bool ledActive;
  bool locked;
  explicit CamExclusiveGuard(bool restoreOnExit = true, bool blinkLed = false)
      : restorePreview(restoreOnExit), ledActive(blinkLed), locked(true) {
    acquireCameraExclusive();
    if (ledActive) digitalWrite(STATUS_LED_PIN, HIGH);
  }
  void releaseEarly() {
    if (!locked) return;
    if (restorePreview) restorePreviewSettings();
    if (ledActive && !g_puck.lecRecording) digitalWrite(STATUS_LED_PIN, LOW);
    releaseCameraExclusive();
    locked = false;
  }
  ~CamExclusiveGuard() { releaseEarly(); }
};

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

  // FW4: Serialize via ArduinoJson into static char buffer (zero heap fragmentation!)
  static char s_telBuf[2048];
  JsonDocument doc;
  doc["fw"] = "magpuck_v3.3";
  doc["batt_pct"] = nullptr;
  doc["batt_mv"] = nullptr;
  doc["charging"] = false;
  doc["cam_ready"] = g_cam.ready;
  doc["cam_err"] = g_cam.camErr;
  doc["sensor"] = g_cam.sensorName;
  doc["storage"] = puckStorageName();
  doc["storage_mode"] = puckStorageName();
  doc["storage_used_kb"] = g_puck.storageUsedKb;
  doc["storage_total_kb"] = g_puck.storageTotKb;
  doc["ffat_used_kb"] = g_puck.storageUsedKb;
  doc["ffat_total_kb"] = g_puck.storageTotKb;
  doc["stream"] = (g_cam.streamEnabled && !g_cam.micOnlyMode);
  doc["mic_only"] = g_cam.micOnlyMode;
  doc["av_stream"] = g_cam.avStream;
  doc["mic_ready"] = g_micReady;
  doc["spk_ready"] = g_spkReady;
  doc["spk_rate"] = SHUTTER_SR;
  doc["spk_underruns"] = g_spkUnderruns;
  doc["volume"] = g_puck.spkVolume;
  doc["fps"] = roundf(g_cam.measuredFps * 10.0f) / 10.0f;
  doc["fps_sensor"] = roundf(g_cam.measuredFps * 10.0f) / 10.0f;
  doc["stream_viewers"] = g_streamViewerCount;
  doc["preview_res"] = resName(g_cam.previewRes);
  doc["hero_res"] = resName(g_cam.heroRes);
  doc["ir_pwm"] = g_cam.irPwm;
  doc["exp"] = g_cam.exposure;
  doc["contrast"] = g_cam.contrast;
  doc["sat"] = g_cam.saturation;
  doc["brightness"] = g_cam.brightness;
  doc["agc_gain"] = agcGain;
  doc["aec_val"] = aecVal;
  doc["aec_rows"] = aecRows;
  doc["vts_rows"] = vtsRows;
  doc["agc_raw"] = agcRaw;
  doc["manual_exp"] = g_cam.manualExpOn ? (int)(g_cam.manualExpMs > 0 ? g_cam.manualExpMs : g_cam.manualAecRows) : 0;
  doc["chime"] = g_cam.chimeEnabled;
  doc["psram_free_kb"] = (uint32_t)(ESP.getFreePsram() / 1024);
  doc["heap_free_kb"] = (uint32_t)(ESP.getFreeHeap() / 1024);
  doc["int_free_kb"] = (uint32_t)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["int_min_free_kb"] = (uint32_t)(heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["last_reset"] = resetReasonStr();
  doc["last_capture_ms"] = g_lastCaptureMs;
  doc["capture_failures"] = g_captureFailures;
  doc["chip_temp_c"] = roundf(g_puck.chipTempC * 10.0f) / 10.0f;
  doc["uptime_s"] = (unsigned long)(millis() / 1000UL);
  doc["wifi_on"] = g_wifiEnabled;
  doc["wifi_sta"] = g_puck.wifiStaOk;
  doc["wifi_ap"] = g_puck.wifiApActive;
  doc["ip"] = g_puck.ipStr;
  doc["wifi_ip"] = g_wifiEnabled ? g_puck.ipStr : String("off");
  doc["rssi"] = g_puck.rssiDbm;
  doc["radio_playing"] = g_puck.radioPlaying;
  doc["radio_buffering"] = g_puck.radioBuffering;
  doc["radio_title"] = g_puck.radioTitle;
  doc["radio_error"] = g_puck.radioError;
  doc["sentry_armed"] = g_puck.sentryArmed;
  doc["sentry_disarmed_ble"] = g_puck.sentryDisarmedBle;
  doc["sentry_triggers"] = g_puck.sentryTriggers;
  doc["ble_mode"] = (int)g_puck.bleMode;
  doc["ble_connected"] = g_puck.bleConnected;
  doc["ble_owner"] = g_puck.bleOwnerMatch;
  doc["frames"] = g_cam.frameCount;
  JsonArray barsArr = doc["bars"].to<JsonArray>();
  for (int i = 0; i < 16; i++) barsArr.add(g_puck.liveBars[i]);

  if (g_jsonMtx && xSemaphoreTake(g_jsonMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
    size_t n = serializeJson(doc, s_telBuf, sizeof(s_telBuf));
    String out(s_telBuf, n);
    xSemaphoreGive(g_jsonMtx);
    return out;
  }
  String out;
  serializeJson(doc, out);
  return out;
}

static String buildDiagJson() {
  JsonDocument doc;
  doc["fw"] = "magpuck_v3.3";
  doc["uptime_s"] = (unsigned long)(millis() / 1000UL);
  doc["last_reset"] = resetReasonStr();
  doc["int_free_kb"] = (uint32_t)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["int_min_free_kb"] = (uint32_t)(heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["psram_free_kb"] = (uint32_t)(ESP.getFreePsram() / 1024);
  doc["chip_temp_c"] = roundf(g_puck.chipTempC * 10.0f) / 10.0f;
  doc["rssi"] = g_puck.rssiDbm;
  doc["fps_sensor"] = roundf(g_cam.measuredFps * 10.0f) / 10.0f;
  doc["stream_viewers"] = g_streamViewerCount;
  doc["last_capture_ms"] = g_lastCaptureMs;
  doc["capture_failures"] = g_captureFailures;
  doc["spk_underruns"] = g_spkUnderruns;
  doc["cam_ready"] = g_cam.ready;
  doc["cam_err"] = g_cam.camErr;
  doc["storage_mode"] = puckStorageName();
  doc["storage_used_kb"] = g_puck.storageUsedKb;
  doc["storage_total_kb"] = g_puck.storageTotKb;
  doc["cpu_mhz"] = (int)getCpuFrequencyMhz();
  doc["cam_standby"] = g_camStandby;
  doc["mqtt_connected"] = g_mqttConnected;
  doc["batt_pct"] = nullptr;
  doc["batt_mv"] = nullptr;
  doc["charging"] = false;
  String out;
  serializeJson(doc, out);
  return out;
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

  static char s_statusBuf[4608];
  JsonDocument doc;
  doc["standalone"] = true;
  doc["connected"] = true;
  doc["port"] = "ESP32 Wi-Fi";
  doc["paused"] = false;
  doc["demo"] = false;
  doc["status_msg"] = String("Standalone ESP32 (") + puckStorageName() + ")";
  doc["fw"] = "magpuck_v3.3";
  doc["ap_ssid"] = g_puck.apSsid;
  doc["ap_channel"] = g_puck.apChannel;
  doc["captive_portal"] = g_puck.captivePortalOn;
  doc["guest_last_id"] = (g_guestMsgCount > 0) ? g_guestMsgs[0].id : 0;
  doc["guest_count"] = g_guestMsgCount;
  doc["batt_pct"] = nullptr;
  doc["batt_mv"] = nullptr;
  doc["charging"] = false;
  doc["cam_ready"] = g_cam.ready;
  doc["sensor"] = g_cam.sensorName;
  doc["fps"] = roundf(g_cam.measuredFps * 10.0f) / 10.0f;
  doc["fps_sensor"] = roundf(g_cam.measuredFps * 10.0f) / 10.0f;
  doc["stream_viewers"] = g_streamViewerCount;
  doc["ir_pwm"] = g_cam.irPwm;
  doc["exp"] = g_cam.exposure;
  doc["chime"] = g_cam.chimeEnabled;
  doc["psram_free_kb"] = (uint32_t)(ESP.getFreePsram() / 1024);
  doc["int_free_kb"] = (uint32_t)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["int_min_free_kb"] = (uint32_t)(heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024);
  doc["last_reset"] = resetReasonStr();
  doc["uptime_s"] = (unsigned long)(millis() / 1000UL);
  doc["last_capture_ms"] = g_lastCaptureMs;
  doc["capture_failures"] = g_captureFailures;
  doc["storage_mode"] = puckStorageName();
  doc["storage_used_kb"] = g_puck.storageUsedKb;
  doc["storage_total_kb"] = g_puck.storageTotKb;
  doc["wifi_sta"] = g_puck.wifiStaOk;
  doc["wifi_ap"] = g_puck.wifiApActive;
  doc["ip"] = g_puck.ipStr;
  doc["rssi"] = g_puck.rssiDbm;
  doc["volume"] = g_puck.spkVolume;
  doc["radio_playing"] = g_puck.radioPlaying;
  doc["radio_buffering"] = g_puck.radioBuffering;
  doc["radio_title"] = g_puck.radioTitle;
  doc["radio_error"] = g_puck.radioError;
  doc["sentry_armed"] = g_puck.sentryArmed;
  doc["sentry_disarmed_ble"] = g_puck.sentryDisarmedBle;
  doc["sentry_triggers"] = g_puck.sentryTriggers;
  doc["ble_mode"] = (int)g_puck.bleMode;
  doc["ble_connected"] = g_puck.bleConnected;
  doc["ble_owner"] = g_puck.bleOwnerMatch;
  JsonArray rootBars = doc["bars"].to<JsonArray>();
  for (int i = 0; i < 16; i++) rootBars.add(g_puck.liveBars[i]);
  doc["telemetry"] = serialized(tel);

  JsonObject spk = doc["speaker"].to<JsonObject>();
  spk["playing"] = g_puck.radioPlaying;
  spk["paused"] = false;
  spk["loaded"] = g_puck.radioPlaying;
  spk["is_radio"] = (g_puck.radioPlaying && !isSurah);
  spk["buffering"] = g_puck.radioBuffering;
  spk["track_id"] = g_puck.radioTrackId;
  spk["title"] = g_puck.radioTitle;
  spk["artist"] = g_puck.radioArtist;
  spk["radio_station_name"] = g_puck.radioTitle;
  spk["volume"] = g_puck.spkVolume;
  spk["elapsed_s"] = roundf(elapsedS * 10.0f) / 10.0f;
  spk["duration_s"] = 0;
  spk["spk_rate"] = SHUTTER_SR;
  spk["underruns"] = g_spkUnderruns;
  spk["hifi_priority"] = false;
  spk["eq_mode"] = "warm";
  JsonArray spkBars = spk["bars"].to<JsonArray>();
  for (int i = 0; i < 16; i++) spkBars.add(g_puck.liveBars[i]);

  JsonObject stor = doc["storage"].to<JsonObject>();
  stor["captures_mb"] = roundf(usedMb * 100.0f) / 100.0f;
  stor["lectures_mb"] = 0;
  stor["music_mb"] = 0;
  stor["total_used_mb"] = roundf(usedMb * 100.0f) / 100.0f;
  stor["disk_free_gb"] = roundf(freeGb * 10000.0f) / 10000.0f;
  stor["disk_total_gb"] = roundf(totGb * 10000.0f) / 10000.0f;

  JsonObject sen = doc["sentry"].to<JsonObject>();
  sen["enabled"] = g_puck.sentryArmed;
  sen["passive"] = g_puck.sentryPassive;
  sen["detections"] = g_puck.sentryTriggers;
  sen["cooldown_s"] = g_puck.sentryCooldownS;
  sen["sensitivity"] = g_puck.sentrySensitivity;
  sen["zone"] = g_puck.sentryZone;
  sen["capture_mode"] = g_puck.sentryCapMode;
  sen["chime"] = g_puck.sentryChime;
  sen["show_boxes"] = g_puck.sentryShowBoxes;
  sen["faces"] = 0;
  sen["motion_pct"] = g_puck.sentryMotionPct;
  String zRect = "[0,0,1,1]";
  if (g_puck.sentryZone == "left")        zRect = "[0,0,0.45,1]";
  else if (g_puck.sentryZone == "center") zRect = "[0.22,0.08,0.56,0.84]";
  else if (g_puck.sentryZone == "right")  zRect = "[0.55,0,0.45,1]";
  sen["zone_rect"] = serialized(zRect);
  bool showBox = g_puck.sentryArmed && g_sentryHasBox && g_sentryLastBoxMs > 0 && (millis() - g_sentryLastBoxMs < 2200UL);
  if (showBox) {
    char boxJson[64];
    snprintf(boxJson, sizeof(boxJson), "[[%.3f,%.3f,%.3f,%.3f]]",
             g_sentryBox[0], g_sentryBox[1], g_sentryBox[2], g_sentryBox[3]);
    sen["motion_boxes"] = serialized(String(boxJson));
  } else {
    sen["motion_boxes"] = serialized("[]");
  }
  sen["face_boxes"] = serialized("[]");
  sen["last_trigger_ts"] = g_puck.sentryEvCount > 0 ? g_puck.sentryEvTs[0] : 0;
  sen["last_reason"] = g_puck.sentryEvCount > 0 ? g_puck.sentryEvReason[0] : String("");
  if (g_puck.sentryEvCount > 0) sen["last_photo_id"] = g_puck.sentryEvPhoto[0];
  else sen["last_photo_id"] = nullptr;
  JsonArray evArr = sen["events"].to<JsonArray>();
  for (uint8_t i = 0; i < g_puck.sentryEvCount; i++) {
    JsonObject e = evArr.add<JsonObject>();
    e["ts"] = g_puck.sentryEvTs[i];
    e["photo_id"] = g_puck.sentryEvPhoto[i];
    e["reason"] = g_puck.sentryEvReason[i];
    e["faces"] = 0;
    e["motion_pct"] = g_puck.sentryEvMotion[i];
  }

  doc["hud"] = serialized("{\"focus_peaking\":false,\"zebra\":false}");
  doc["lecture"] = serialized(buildLectureStatusJson());
  doc["intercom"] = serialized(buildIntercomStatusJson());
  doc["timelapse"] = serialized("{\"active\":false,\"compiling\":false,\"frames_captured\":0,\"max_frames\":600,\"elapsed_s\":0,\"interval_s\":2,\"out_fps\":12,\"last_photo_id\":null}");
  doc["video"] = serialized("{\"active\":false,\"compiling\":false,\"frames_captured\":0,\"fps\":0,\"elapsed_s\":0,\"bytes\":0,\"rms_pct\":0,\"peak_pct\":0,\"peak_db\":-60,\"target_fps\":15,\"last_photo_id\":null}");
  doc["dark_cal"] = serialized("{\"active\":false,\"width\":0,\"height\":0,\"frames\":0,\"hot_pixels\":0}");
  doc["live_edit"] = serialized("{\"preset\":\"pixel_hdr\",\"exposure\":0,\"contrast\":8,\"highlights\":-16,\"shadows\":16,\"warmth\":3,\"saturation\":8,\"vignette\":10,\"grain\":6,\"sharpness\":28,\"undistort\":25,\"ir_fix\":true,\"date_stamp\":false,\"frame_style\":\"none\"}");

  if (g_jsonMtx && xSemaphoreTake(g_jsonMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
    size_t n = serializeJson(doc, s_statusBuf, sizeof(s_statusBuf));
    String out(s_statusBuf, n);
    xSemaphoreGive(g_jsonMtx);
    return out;
  }
  String out;
  serializeJson(doc, out);
  return out;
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
  int fadeInRemain = 0; // FW6: 20 ms (480 samples @ 24 kHz) click-free fade-in after priming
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
      if (!wasPlaying) {
        fadeInRemain = 480; // 20 ms ramp from 0 -> 1
      }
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
        float env = 1.0f;
        if (fadeInRemain > 0) {
          env = (float)(480 - fadeInRemain) / 480.0f;
          fadeInRemain--;
        }
        float scaled = (float)mono[i] * curGain * env;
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
        // FW6: Output pure silence on underrun — never repeat stale DMA samples!
        i2sSpk.write((const uint8_t *)zeros, sizeof(zeros));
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

static camera_fb_t *grabCleanFrame(framesize_t targetRes, uint8_t jpegQual, int flushCount = 2, uint32_t maxDurationMs = 3500UL) {
  if (!g_cam.ready) return nullptr;
  uint32_t deadline = millis() + maxDurationMs;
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
    if ((int32_t)(millis() - deadline) >= 0) return nullptr;
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(flushMs);
  }
  // Safe minimum JPEG quality prevents OV3660 FIFO overrun / rainbow MCU corruption on 3MP scenes
  uint8_t safeQual = (wantW >= 2000) ? max((uint8_t)10, jpegQual) : (wantW >= 1600 ? max((uint8_t)8, jpegQual) : jpegQual);
  if (s) s->set_quality(s, safeQual);

  // Progressive quality & resolution fallback with strict deadline so capture NEVER hangs
  for (int attempt = 0; attempt < 6; attempt++) {
    if ((int32_t)(millis() - deadline) >= 0) return nullptr;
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
  else if (status == 401) httpd_resp_set_status(req, "401 Unauthorized");
  else if (status == 403) httpd_resp_set_status(req, "403 Forbidden");
  else if (status == 404) httpd_resp_set_status(req, "404 Not Found");
  else if (status == 413) httpd_resp_set_status(req, "413 Payload Too Large");
  else if (status == 503) httpd_resp_set_status(req, "503 Service Unavailable");
  httpd_resp_set_type(req, "application/json");
  return httpd_resp_send(req, json.c_str(), json.length());
}

static String readReqBody(httpd_req_t *req, size_t maxLen = 2048, bool *tooLarge = nullptr) {
  if (tooLarge) *tooLarge = false;
  if ((size_t)req->content_len > maxLen) {
    if (tooLarge) *tooLarge = true;
    return "";
  }
  size_t len = (size_t)req->content_len;
  if (len == 0) return "";
  char fixedBuf[2049];
  size_t cap = min(len, sizeof(fixedBuf) - 1);
  size_t gotTotal = 0;
  while (gotTotal < cap) {
    int got = httpd_req_recv(req, fixedBuf + gotTotal, cap - gotTotal);
    if (got <= 0) break;
    gotTotal += (size_t)got;
  }
  fixedBuf[gotTotal] = '\0';
  return String(fixedBuf, gotTotal);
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

static esp_err_t hSpaAsset(httpd_req_t *req) {
  char uriBuf[128] = {0};
  strncpy(uriBuf, req->uri, sizeof(uriBuf) - 1);
  char *q = strchr(uriBuf, '?');
  if (q) *q = '\0';
  for (size_t i = 0; i < SPA_ASSET_COUNT; i++) {
    if (strcmp(uriBuf, SPA_ASSET_TABLE[i].path) == 0) {
      httpd_resp_set_type(req, SPA_ASSET_TABLE[i].mime);
      httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
      httpd_resp_set_hdr(req, "Cache-Control", "public, max-age=31536000, immutable");
      return httpd_resp_send(req, (const char *)SPA_ASSET_TABLE[i].data, SPA_ASSET_TABLE[i].len);
    }
  }
  return httpd_resp_send_404(req);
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
  // Automatically trust the owner's iPhone once the CHARM app connects, so it skips the Guest Wi-Fi pop-up!
  trustOwnerClient(req);
  return sendCorsJson(req, buildFullStatusJson());
}

static esp_err_t hDiag(httpd_req_t *req) {
  return sendCorsJson(req, buildDiagJson());
}

static esp_err_t hCapture(httpd_req_t *req) {
  if (!g_cam.ready) return sendCorsJson(req, "{\"ok\":false,\"reason\":\"camera_offline\"}", 503);
  wakeCameraFromStandby(g_cam.sensorName, g_cam.ready);
  char qBuf[96] = {0};
  bool saveVault = false;
  bool quickMode = false;
  if (httpd_req_get_url_query_str(req, qBuf, sizeof(qBuf)) == ESP_OK) {
    char val[16] = {0};
    if (httpd_query_key_value(qBuf, "save", val, sizeof(val)) == ESP_OK) {
      saveVault = (atoi(val) != 0);
    }
    char mVal[16] = {0};
    if (httpd_query_key_value(qBuf, "mode", mVal, sizeof(mVal)) == ESP_OK) {
      quickMode = (strcmp(mVal, "quick") == 0);
    }
  }

  uint32_t tStart = millis();

  // FW2: Quick Shot returns the latest PSRAM producer frame immediately with ZERO resolution switch!
  if (quickMode) {
    uint8_t *quickBuf = (uint8_t *)ps_malloc(PROD_SLOT_CAP);
    if (quickBuf) {
      size_t qLen = 0;
      bool got = copyLatestProducerFrame(quickBuf, PROD_SLOT_CAP, &qLen, nullptr, nullptr, nullptr, 0);
      if (!got && g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(350)) == pdTRUE) {
        camera_fb_t *fb = esp_camera_fb_get();
        xSemaphoreGive(g_camMtx);
        if (fb && isValidJpeg(fb) && fb->len <= PROD_SLOT_CAP) {
          memcpy(quickBuf, fb->buf, fb->len);
          qLen = fb->len;
          got = true;
        }
        if (fb) esp_camera_fb_return(fb);
      }
      if (got && qLen > 1024) {
        g_lastCaptureMs = millis() - tStart;
        playShutterClick(false);
        flashStatusLedNonBlocking(70);
        String savedName = saveVault ? savePhotoToVault(quickBuf, qLen, "IMG") : String("");
        pushSseEvent("capture", "{\"mode\":\"quick\",\"ok\":true}");
        httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
        httpd_resp_set_hdr(req, "Access-Control-Expose-Headers", "X-Saved-File");
        httpd_resp_set_hdr(req, "Cache-Control", "no-store");
        if (savedName.length() > 0) httpd_resp_set_hdr(req, "X-Saved-File", savedName.c_str());
        httpd_resp_set_type(req, "image/jpeg");
        esp_err_t res = httpd_resp_send(req, (const char *)quickBuf, qLen);
        free(quickBuf);
        return res;
      }
      free(quickBuf);
    }
  }

  // Depth-1 capture gate (waits up to 2.0s for a prior capture, then returns 503 busy cleanly)
  if (g_captureGate && xSemaphoreTake(g_captureGate, pdMS_TO_TICKS(2000)) != pdTRUE) {
    g_captureFailures++;
    return sendCorsJson(req, "{\"ok\":false,\"reason\":\"busy\"}", 503);
  }

  uint8_t *jpgCopy = nullptr;
  size_t jpgLen = 0;
  {
    CamExclusiveGuard guard(true, true);
    camera_fb_t *fb = grabCleanFrame(g_cam.heroRes, g_cam.heroQuality, 3, 3500UL);
    if (fb) {
      jpgLen = fb->len;
      jpgCopy = (uint8_t *)ps_malloc(jpgLen);
      if (jpgCopy) memcpy(jpgCopy, fb->buf, jpgLen);
      esp_camera_fb_return(fb);
    }
    // Scope guard destructor immediately restores preview settings, clears LED, and releases camera!
  }
  if (g_captureGate) xSemaphoreGive(g_captureGate);

  if (!jpgCopy || jpgLen == 0) {
    if (jpgCopy) free(jpgCopy);
    g_captureFailures++;
    return sendCorsJson(req, "{\"ok\":false,\"reason\":\"busy\"}", 503);
  }

  g_lastCaptureMs = millis() - tStart;
  playShutterClick(false);
  String savedName = saveVault ? savePhotoToVault(jpgCopy, jpgLen, "IMG") : String("");
  pushSseEvent("capture", "{\"mode\":\"hero\",\"ok\":true}");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Access-Control-Expose-Headers", "X-Saved-File");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  if (savedName.length() > 0) httpd_resp_set_hdr(req, "X-Saved-File", savedName.c_str());
  httpd_resp_set_type(req, "image/jpeg");
  esp_err_t res = httpd_resp_send(req, (const char *)jpgCopy, jpgLen);
  free(jpgCopy);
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

// FW9: Optional X-Charm-Token enforcement on mutating endpoints
static bool checkMutatingAuth(httpd_req_t *req) {
  if (!g_puck.apiTokenEnforced || g_puck.apiToken.length() == 0) return true;
  char tokBuf[48] = {0};
  if (httpd_req_get_hdr_value_str(req, "X-Charm-Token", tokBuf, sizeof(tokBuf)) == ESP_OK) {
    if (g_puck.apiToken.equals(tokBuf)) return true;
  }
  return false;
}

static esp_err_t hMqttConfig(httpd_req_t *req) {
  if (req->method == HTTP_GET) {
    JsonDocument doc;
    doc["enabled"] = g_puck.mqttEnabled;
    doc["host"] = g_puck.mqttHost;
    doc["port"] = g_puck.mqttPort;
    doc["user"] = g_puck.mqttUser;
    doc["connected"] = g_mqttConnected;
    String out;
    serializeJson(doc, out);
    return sendCorsJson(req, out);
  }
  if (!checkMutatingAuth(req)) return sendCorsJson(req, "{\"ok\":false,\"err\":\"unauthorized\"}", 401);
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"ok\":false,\"err\":\"bad_json\"}", 400);
  bool en = doc["enabled"].is<bool>() ? doc["enabled"].as<bool>() : g_puck.mqttEnabled;
  String host = doc["host"].is<const char *>() ? String(doc["host"].as<const char *>()) : g_puck.mqttHost;
  uint16_t port = doc["port"].is<int>() ? (uint16_t)constrain(doc["port"].as<int>(), 1, 65535) : g_puck.mqttPort;
  String user = doc["user"].is<const char *>() ? String(doc["user"].as<const char *>()) : g_puck.mqttUser;
  String pass = doc["pass"].is<const char *>() ? String(doc["pass"].as<const char *>()) : g_puck.mqttPass;
  host.trim();
  savePuckMqttPrefs(en, host, port, user, pass);
  mqttDisconnectClean();
  g_mqttLastConnTryMs = 0;
  return sendCorsJson(req, "{\"ok\":true,\"enabled\":" + String(en ? "true" : "false") + "}");
}

static esp_err_t hWifiApConfig(httpd_req_t *req) {
  if (!checkMutatingAuth(req)) return sendCorsJson(req, "{\"ok\":false,\"err\":\"unauthorized\"}", 401);
  String body = readReqBody(req);
  JsonDocument doc;
  if (deserializeJson(doc, body) != DeserializationError::Ok) return sendCorsJson(req, "{\"ok\":false,\"err\":\"bad_json\"}", 400);
  String nextSsid = doc["ap_ssid"] | "";
  String nextPass = doc["ap_pass"] | "";
  nextSsid.trim();
  if (nextPass.length() > 0 && nextPass.length() < 8) {
    return sendCorsJson(req, "{\"ok\":false,\"err\":\"password_min_8\"}", 400);
  }
  bool updEnf = doc["token_enforced"].is<bool>();
  bool enfVal = updEnf ? doc["token_enforced"].as<bool>() : g_puck.apiTokenEnforced;
  savePuckApPrefs(nextSsid, nextPass, updEnf, enfVal);
  return sendCorsJson(req, "{\"ok\":true,\"ap_ssid\":\"" + jsonEscapeBle(g_puck.apSsid) + "\"}");
}

static esp_err_t hWifiConfig(httpd_req_t *req) {
  if (!checkMutatingAuth(req)) return sendCorsJson(req, "{\"ok\":false,\"err\":\"unauthorized\"}", 401);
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
  return sendCorsJson(req, getCachedBleRadarJsonAndRefresh());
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
  if (doc["mode"].is<const char *>()) {
    String md = String(doc["mode"].as<const char *>());
    g_puck.sentryPassive = (md == "passive");
    if (g_puck.sentryPassive) g_sentryPendingSnap = false;
  } else if (doc["armed"].is<bool>() || doc["enabled"].is<bool>()) {
    g_puck.sentryPassive = false;
  }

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
  String out = "{\"required\":";
  out += g_puck.apiTokenEnforced ? "true" : "false";
  out += ",\"authenticated\":true,\"token\":\"" + g_puck.apiToken + "\"}";
  return sendCorsJson(req, out);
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
  mqttNotifyEvent("doorbell", "ON");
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

// FW1: Multi-client Non-Blocking Port 81 MJPEG Streamer (up to 3 simultaneous phones/browsers!)
static void mjpegClientTask(void *arg) {
  httpd_req_t *req = (httpd_req_t *)arg;
  uint8_t *scratch = (uint8_t *)ps_malloc(PROD_SLOT_CAP);
  if (!scratch) {
    httpd_resp_send_500(req);
    httpd_req_async_handler_complete(req);
    vTaskDelete(nullptr);
    return;
  }

  int sockfd = httpd_req_to_sockfd(req);
  if (sockfd >= 0) {
    int one = 1;
    setsockopt(sockfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  }
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_type(req, "multipart/x-mixed-replace;boundary=frame");

  g_streamViewerCount++;
  g_httpStreamActive = (g_streamViewerCount > 0);
  g_lastStreamClientMs = millis();

  char partHdr[96];
  uint32_t lastSentSeq = 0;
  esp_err_t res = ESP_OK;

  while (res == ESP_OK) {
    if (g_camHoldForCmd || g_cam.micOnlyMode || g_puck.lecRecording) {
      vTaskDelay(pdMS_TO_TICKS(25));
      continue;
    }
    if (g_prodLatestSeq == lastSentSeq && g_prodEvGrp) {
      xEventGroupWaitBits(g_prodEvGrp, PROD_FRAME_BIT, pdFALSE, pdFALSE, pdMS_TO_TICKS(150));
    }
    size_t frameLen = 0;
    uint32_t seq = 0;
    if (copyLatestProducerFrame(scratch, PROD_SLOT_CAP, &frameLen, nullptr, nullptr, &seq, lastSentSeq)) {
      lastSentSeq = seq;
      g_lastStreamClientMs = millis();
      int hlen = snprintf(partHdr, sizeof(partHdr),
                          "\r\n--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n",
                          (unsigned)frameLen);
      res = httpd_resp_send_chunk(req, partHdr, hlen);
      if (res == ESP_OK) res = httpd_resp_send_chunk(req, (const char *)scratch, frameLen);
    } else {
      vTaskDelay(pdMS_TO_TICKS(12));
    }
  }

  free(scratch);
  if (g_streamViewerCount > 0) g_streamViewerCount--;
  g_httpStreamActive = (g_streamViewerCount > 0);
  httpd_req_async_handler_complete(req);
  vTaskDelete(nullptr);
}

static esp_err_t hMjpegStream(httpd_req_t *req) {
  if (!g_cam.ready) {
    httpd_resp_send_500(req);
    return ESP_FAIL;
  }
  wakeCameraFromStandby(g_cam.sensorName, g_cam.ready);
  if (g_streamViewerCount >= MAX_MJPEG_VIEWERS) {
    httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
    httpd_resp_set_status(req, "503 Service Unavailable");
    return httpd_resp_send(req, "stream_full", 11);
  }
  httpd_req_t *asyncReq = nullptr;
  if (httpd_req_async_handler_begin(req, &asyncReq) != ESP_OK || !asyncReq) {
    return ESP_FAIL;
  }
  if (xTaskCreatePinnedToCore(mjpegClientTask, "mjpegCli", 4096, asyncReq, 3, nullptr, 0) != pdPASS) {
    httpd_req_async_handler_complete(asyncReq);
    return ESP_FAIL;
  }
  return ESP_OK;
}

static void startDualHttpServers() {
  if (!g_ctrlHttpd) {
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.server_port = 80;
    cfg.ctrl_port = 32768;
    cfg.max_open_sockets = 8;
    cfg.max_uri_handlers = 92;
    cfg.stack_size = 10240;
    cfg.core_id = 1;
    cfg.lru_purge_enable = true;
    cfg.uri_match_fn = httpd_uri_match_wildcard;
    if (httpd_start(&g_ctrlHttpd, &cfg) == ESP_OK) {
      const httpd_uri_t uris[] = {
        {"/",                     HTTP_GET,    hIndex,             nullptr},
        {"/lite",                 HTTP_GET,    hLite,              nullptr},
        {"/assets/*",             HTTP_GET,    hSpaAsset,          nullptr},
        {"/manifest.webmanifest", HTTP_GET,    hManifest,          nullptr},
        {"/manifest.json",        HTTP_GET,    hManifest,          nullptr},
        {"/icon.svg",             HTTP_GET,    hIcon,              nullptr},
        {"/api/auth/session",     HTTP_GET,    hAuthSession,       nullptr},
        {"/api/status",           HTTP_GET,    hStatus,            nullptr},
        {"/status",               HTTP_GET,    hStatus,            nullptr},
        {"/api/diag",             HTTP_GET,    hDiag,              nullptr},
        {"/api/events",           HTTP_GET,    hSseEvents,         nullptr},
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
        {"/api/wifi/ap-config",   HTTP_POST,   hWifiApConfig,      nullptr},
        {"/api/mqtt/config",      HTTP_GET,    hMqttConfig,        nullptr},
        {"/api/mqtt/config",      HTTP_POST,   hMqttConfig,        nullptr},
        {"/api/ota",              HTTP_POST,   hOtaUpload,         nullptr},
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
        {"/guest",                HTTP_GET,    hGuestPortalPage,   nullptr},
        {"/hotspot-detect.html",  HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/library/test/success.html", HTTP_GET, hCaptiveProbe,    nullptr},
        {"/generate_204",         HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/gen_204",              HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/connecttest.txt",      HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/ncsi.txt",             HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/canonical.html",       HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/success.txt",          HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/redirect",             HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/fwlink",               HTTP_GET,    hCaptiveProbe,      nullptr},
        {"/api/guest/messages",   HTTP_GET,    hGuestMessagesGet,  nullptr},
        {"/api/guest/message",    HTTP_POST,   hGuestMessagePost,  nullptr},
        {"/api/guest/clear",      HTTP_POST,   hGuestMessagesClear,nullptr},
        {"/api/portal/config",    HTTP_POST,   hPortalConfig,      nullptr},
        {"/api/portal/verify",    HTTP_POST,   hPortalVerify,      nullptr},
        {"/api/portal/dismiss",   HTTP_POST,   hPortalDismiss,     nullptr},
      };
      for (const auto &u : uris) httpd_register_uri_handler(g_ctrlHttpd, &u);
      httpd_register_err_handler(g_ctrlHttpd, HTTPD_404_NOT_FOUND, hCaptive404Handler);
    }
  }
  if (!g_streamHttpd) {
    httpd_config_t scfg = HTTPD_DEFAULT_CONFIG();
    scfg.server_port = 81;
    scfg.ctrl_port = 32769;
    scfg.max_open_sockets = 6;
    scfg.max_uri_handlers = 4;
    scfg.stack_size = 6144;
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
  stopCaptiveDns();
  stopIntercomAudioServer();
  if (g_streamHttpd) { httpd_stop(g_streamHttpd); g_streamHttpd = nullptr; }
  if (g_ctrlHttpd)   { httpd_stop(g_ctrlHttpd);   g_ctrlHttpd = nullptr; }
}

// FW9: Choose the least-congested non-overlapping 2.4 GHz channel (1, 6, or 11)
static uint8_t pickBestApChannel() {
  int n = WiFi.scanNetworks(false, true, false, 120);
  if (n <= 0) {
    WiFi.scanDelete();
    return 6;
  }
  int score[3] = {0, 0, 0}; // ch 1, 6, 11
  for (int i = 0; i < n; i++) {
    int ch = WiFi.channel(i);
    int w = max(1, (int)(WiFi.RSSI(i) + 100) / 10);
    if (ch <= 3) score[0] += w;
    else if (ch >= 4 && ch <= 8) score[1] += w;
    else score[2] += w;
  }
  WiFi.scanDelete();
  if (score[0] <= score[1] && score[0] <= score[2]) return 1;
  if (score[2] < score[1]) return 11;
  return 6;
}

static void setupWifiAndServers(bool forceApOnly) {
  g_wifiEnabled = true;
  g_puck.wifiStaOk = false;
  g_puck.wifiApActive = false;
  WiFi.persistent(false);
  WiFi.setHostname("charm");

  const bool trySta = (!forceApOnly && g_puck.staSsid.length() > 0);
  WiFi.mode(trySta ? WIFI_AP_STA : WIFI_AP);
  g_puck.apChannel = pickBestApChannel();
  IPAddress apIp(192, 168, 4, 1);
  IPAddress apMask(255, 255, 255, 0);
  WiFi.softAPConfig(apIp, apIp, apMask);
  if (WiFi.softAP(g_puck.apSsid.c_str(), g_puck.apPass.c_str(), g_puck.apChannel, 0, 4)) {
    g_puck.wifiApActive = true;
    g_puck.ipStr = WiFi.softAPIP().toString();
  }

  if (trySta) {
    WiFi.begin(g_puck.staSsid.c_str(), g_puck.staPass.c_str());
    uint32_t t0 = millis();
    // FW9: Wait up to 20s for home Wi-Fi STA before cleanly falling back to AP-only
    while (WiFi.status() != WL_CONNECTED && millis() - t0 < 20000UL) {
      (void)esp_task_wdt_reset();
      pollSerialCommands();
      delay(150);
    }
    if (WiFi.status() == WL_CONNECTED) {
      g_puck.wifiStaOk = true;
      g_puck.ipStr = WiFi.localIP().toString();
    } else {
      WiFi.disconnect(false);
      WiFi.mode(WIFI_AP);
      WiFi.softAPConfig(apIp, apIp, apMask);
      WiFi.softAP(g_puck.apSsid.c_str(), g_puck.apPass.c_str(), g_puck.apChannel, 0, 4);
      g_puck.wifiApActive = true;
      g_puck.ipStr = WiFi.softAPIP().toString();
    }
  }

  WiFi.setSleep(false);
  WiFi.setTxPower(WIFI_POWER_17dBm); // Strong 50mW range while keeping OV3660 3.3V rail clean
  if (MDNS.begin("charm")) {
    MDNS.addService("http", "tcp", 80);
  }
  startCaptiveDnsIfNeeded();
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
// FW1: Single Authoritative Camera Producer Task (Core 1, prio 5)
// Feeds multi-client Port 81 PSRAM double buffer, USB Laptop queue, & Sentry!
// -----------------------------------------------------------------------------
static void camProducerTask(void *) {
  (void)esp_task_wdt_add(nullptr);
  uint32_t lastGrabMs = 0;

  for (;;) {
    (void)esp_task_wdt_reset();

    bool needViewers = (g_streamViewerCount > 0);
    bool needUsb = (g_usbHostActive && g_cam.streamEnabled);
    bool needSentry = (g_puck.sentryArmed && !g_puck.sentryDisarmedBle);
    bool camPaused = (!g_cam.ready || g_cam.micOnlyMode || g_puck.lecRecording || g_camHoldForCmd);

    if (camPaused || (!needViewers && !needUsb && !needSentry)) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(30));
      continue;
    }
    if (g_camStandby) {
      wakeCameraFromStandby(g_cam.sensorName, g_cam.ready);
    }

    uint32_t paceMs = 40; // 25 FPS standard live preview
    if (g_puck.intercomActive || g_puck.radioPlaying) {
      paceMs = 83;        // 12 FPS while audio is active (preserves Wi-Fi airtime!)
    } else if (!needViewers && !needUsb && needSentry) {
      paceMs = 250;       // 4 FPS duty cycle when standalone sentry-only
    } else if (needUsb && g_cam.avStream && !needViewers) {
      paceMs = g_spkActive ? 45 : 10;
    }

    uint32_t now = millis();
    if (lastGrabMs > 0 && (now - lastGrabMs) < paceMs) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(min((uint32_t)20, paceMs - (now - lastGrabMs))));
      continue;
    }

    g_camLiveIdle = false;
    camera_fb_t *fb = nullptr;
    if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(120)) == pdTRUE) {
      if (!g_camHoldForCmd && g_cam.ready) fb = esp_camera_fb_get();
      xSemaphoreGive(g_camMtx);
    }
    if (!fb) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(15));
      continue;
    }

    lastGrabMs = millis();
    bool valid = isValidJpeg(fb);
    if (valid) {
      g_cam.badFrameStreak = 0;
      uint32_t dt = lastGrabMs - g_lastFrameMs;
      g_lastFrameMs = lastGrabMs;
      if (dt > 0 && dt < 2000) {
        float inst = 1000.0f / (float)dt;
        g_cam.measuredFps = (g_cam.measuredFps <= 0.1f) ? inst : (0.85f * g_cam.measuredFps + 0.15f * inst);
      }
      g_cam.frameCount++;

      // Copy into inactive PSRAM producer slot for multi-client MJPEG + Quick Shot
      if (fb->len <= PROD_SLOT_CAP && g_prodSlotMtx &&
          xSemaphoreTake(g_prodSlotMtx, pdMS_TO_TICKS(20)) == pdTRUE) {
        int nextSlot = (g_prodLatestSlot == 0) ? 1 : 0;
        if (g_prodSlots[nextSlot].buf) {
          memcpy(g_prodSlots[nextSlot].buf, fb->buf, fb->len);
          g_prodSlots[nextSlot].len = fb->len;
          g_prodSlots[nextSlot].width = fb->width;
          g_prodSlots[nextSlot].height = fb->height;
          uint32_t nextSeq = g_prodLatestSeq + 1;
          g_prodSlots[nextSlot].seq = nextSeq;
          g_prodSlots[nextSlot].tsMs = lastGrabMs;
          g_prodLatestSlot = nextSlot;
          g_prodLatestSeq = nextSeq;
        }
        xSemaphoreGive(g_prodSlotMtx);
        if (g_prodEvGrp) {
          xEventGroupSetBits(g_prodEvGrp, PROD_FRAME_BIT);
          xEventGroupClearBits(g_prodEvGrp, PROD_FRAME_BIT);
        }
      }

      if (needSentry) {
        evaluateSentryMotionGrid(fb->buf, fb->len, fb->width, fb->height, g_httpStreamActive, g_lastStreamClientMs);
      }
    } else {
      g_cam.badFrameStreak++;
    }

    // Feed Laptop USB-CDC queue if active and waiting; otherwise return fb immediately!
    if (needUsb && valid && g_liveFbQueue && !g_camHoldForCmd && uxQueueMessagesWaiting(g_liveFbQueue) == 0) {
      if (xQueueSend(g_liveFbQueue, &fb, 0) != pdTRUE) esp_camera_fb_return(fb);
    } else {
      esp_camera_fb_return(fb);
    }
    g_camLiveIdle = true;
  }
}

static void pollStandaloneMotionSentry() {
  uint32_t nowMs = millis();
  if (g_puck.sentryPassive &&
      (g_httpStreamActive || (g_lastStreamClientMs > 0 && (nowMs - g_lastStreamClientMs) < 10000UL))) {
    g_sentryPendingSnap = false;
    return;
  }
  // Handle deferred Sentry snap requested cleanly by camProducerTask
  if (g_sentryPendingSnap && g_cam.ready && !g_puck.lecRecording) {
    g_sentryPendingSnap = false;
    g_puck.sentryTriggers++;
    bool prevChime = g_cam.chimeEnabled;
    g_cam.chimeEnabled = g_puck.sentryChime;
    {
      CamExclusiveGuard guard(true, true);
      performHeroCapture(0x00, true, "SENTRY");
    }
    g_cam.chimeEnabled = prevChime;
    recordSentryEvent(g_puck.lastSavedPhoto, "Motion " + String(g_puck.sentryMotionPct) + "%", g_puck.sentryMotionPct);
    char ev[160];
    snprintf(ev, sizeof(ev), "{\"photo_id\":\"%s\",\"motion_pct\":%u,\"triggers\":%lu}",
             g_puck.lastSavedPhoto.c_str(), (unsigned)g_puck.sentryMotionPct, (unsigned long)g_puck.sentryTriggers);
    pushSseEvent("sentry", ev);
    mqttNotifyEvent("motion", "ON");
  }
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
    flashStatusLedNonBlocking(80);
    triggerIntercomRing();
    mqttNotifyEvent("doorbell", "ON");
    return;
  }
  if (g_puck.bleMode == BLE_MODE_HID && g_puck.bleConnected) {
    playShutterClick(false);
    bleSendShutterClick();
  } else if (g_usbHostActive) {
    sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"btn_snap\"}");
    CamExclusiveGuard guard(true, true);
    performHeroCapture(0x80, false);
  } else {
    pushSseEvent("button", "{\"action\":\"snap\"}");
    CamExclusiveGuard guard(true, true);
    performHeroCapture(0x00, true, "IMG");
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
        flashStatusLedNonBlocking(80);
        triggerIntercomRing();
        mqttNotifyEvent("doorbell", "ON");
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

  // FW9: Holding BOOT (GPIO 0) for 10s at power-up factory-resets Wi-Fi & auth token!
  if (digitalRead(SHUTTER_BTN_PIN) == LOW) {
    uint32_t holdStart = millis();
    bool resetDone = false;
    while (digitalRead(SHUTTER_BTN_PIN) == LOW) {
      digitalWrite(STATUS_LED_PIN, ((millis() / 120) & 1) ? HIGH : LOW);
      if (!resetDone && (millis() - holdStart >= 10000UL)) {
        factoryResetPuckWifiAndAuth();
        resetDone = true;
        for (int b = 0; b < 4; b++) {
          digitalWrite(STATUS_LED_PIN, HIGH); delay(90);
          digitalWrite(STATUS_LED_PIN, LOW);  delay(90);
        }
        break;
      }
      delay(40);
    }
    digitalWrite(STATUS_LED_PIN, LOW);
  }

  // Panic boot-loop fuse: if previous boot panicked (e.g. BLE+WiFi DRAM exhaustion),
  // auto-clear BLE mode in NVS so Wi-Fi AP & camera ALWAYS boot cleanly!
  esp_reset_reason_t rr = esp_reset_reason();
  if (rr == ESP_RST_PANIC || rr == ESP_RST_INT_WDT || rr == ESP_RST_TASK_WDT) {
    if (g_puck.bleMode != BLE_MODE_OFF) {
      savePuckBlePrefs(BLE_MODE_OFF, g_puck.bleOwnerMatch, g_puck.bleDisarmRssi);
    }
  }

  initPuckStorage();
  loadGuestMessagesFromFS();
  initSseHub();
  initAudioSubsystems();

  // FW5: Configure 8-second Task Watchdog (TWDT) for loop() and camProducerTask
  esp_task_wdt_config_t twdtCfg = {};
  twdtCfg.timeout_ms = 8000;
  twdtCfg.idle_core_mask = 0;
  twdtCfg.trigger_panic = true;
  (void)esp_task_wdt_reconfigure(&twdtCfg);
  (void)esp_task_wdt_add(nullptr);

  g_camMtx = xSemaphoreCreateMutex();
  g_liveFbQueue = xQueueCreate(1, sizeof(camera_fb_t *));
  (void)initProducerBuffers();
  g_cam.ready = initCamera();
  xTaskCreatePinnedToCore(camProducerTask, "camProd", 4096, nullptr, 5, nullptr, 1);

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

// Smart Hardware Battery & Power Manager (FW10: CPU scaling 240/160 MHz + 60s Camera Standby + Wi-Fi Sleep + IR Auto-Off)
static void handleMqttCommand(const String &leaf, const String &val) {
  if (leaf == "sentry") {
    bool on = (val == "ON" || val == "1" || val == "true");
    savePuckSentryPref(on);
    mqttPublishStateSnapshot(g_cam.irPwm);
  } else if (leaf == "ir") {
    bool on = (val == "ON" || val == "1" || val == "true");
    g_cam.irPwm = on ? 255 : 0;
    ledcWrite(IR_LED_PIN, g_cam.irPwm);
    mqttPublishStateSnapshot(g_cam.irPwm);
  } else if (leaf == "ir_brightness") {
    g_cam.irPwm = (uint8_t)constrain(val.toInt(), 0, 255);
    ledcWrite(IR_LED_PIN, g_cam.irPwm);
    mqttPublishStateSnapshot(g_cam.irPwm);
  } else if (leaf == "volume") {
    savePuckVolumePref((uint8_t)constrain(val.toInt(), 0, 100));
    g_spkApplyHwVol = true;
    mqttPublishStateSnapshot(g_cam.irPwm);
  }
}

static void pollHardwareBatteryManager() {
  uint32_t now = millis();
  bool busyNow = g_httpStreamActive || g_puck.radioPlaying || g_puck.intercomActive ||
                 g_puck.lecRecording || g_usbHostActive || g_puck.sentryArmed || g_camHoldForCmd;
  if (busyNow) {
    g_lastActiveMediaMs = now;
    ensureFullCpuClock();
    if (g_ecoWifiSleep && g_wifiEnabled) {
      WiFi.setSleep(WIFI_PS_NONE);
      g_ecoWifiSleep = false;
    }
    return;
  }
  uint32_t idleMs = now - g_lastActiveMediaMs;
  if (!g_ecoWifiSleep && g_wifiEnabled && idleMs > 12000UL) {
    WiFi.setSleep(WIFI_PS_MIN_MODEM);
    g_ecoWifiSleep = true;
  }
  // FW10: Step CPU down to 160 MHz after 15s idle (keeps SoftAP rock-solid while reducing draw & heat)
  if (!g_cpuScaledDown && idleMs > 15000UL) {
    setCpuFrequencyMhz(160);
    g_cpuScaledDown = true;
  }
  // FW10: Put OV3660 into hardware standby after 60s with zero viewers, no USB, and Sentry off
  if (!g_camStandby && g_cam.ready && g_camLiveIdle && idleMs > 60000UL) {
    if (g_camMtx && xSemaphoreTake(g_camMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
      enterCameraStandby(g_cam.sensorName, g_cam.ready);
      xSemaphoreGive(g_camMtx);
    }
  }
  // Auto-shut off invisible 940 nm IR LED (~120 mA) if left on while camera is idle for >3 min
  if (g_cam.irPwm > 0 && idleMs > 180000UL) {
    g_cam.irPwm = 0;
    ledcWrite(IR_LED_PIN, 0);
  }
}

void loop() {
  (void)esp_task_wdt_reset();
  pollStatusLedNonBlocking();
  pollCaptiveDns();
  pollOtaHealthConfirm(g_cam.ready, g_puck.wifiApActive || g_puck.wifiStaOk);
  pollOtaPendingReboot();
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
  pollPuckMqtt(g_cam.irPwm, handleMqttCommand);

  // FW3: Periodic SSE speaker (1s while playing) & telemetry (30s) pushes
  {
    uint32_t nowSse = millis();
    static uint32_t s_lastSpkSseMs = 0;
    static uint32_t s_lastTelSseMs = 0;
    if (g_puck.radioPlaying && (nowSse - s_lastSpkSseMs >= 1000UL)) {
      s_lastSpkSseMs = nowSse;
      float el = g_puck.radioStartMs > 0 ? ((float)(nowSse - g_puck.radioStartMs) / 1000.0f) : 0.0f;
      char spkEv[128];
      snprintf(spkEv, sizeof(spkEv), "{\"playing\":true,\"elapsed_s\":%.1f,\"volume\":%d}", el, (int)g_puck.spkVolume);
      pushSseEvent("speaker", spkEv);
    }
    if (nowSse - s_lastTelSseMs >= 30000UL) {
      s_lastTelSseMs = nowSse;
      char telEv[160];
      snprintf(telEv, sizeof(telEv), "{\"chip_temp_c\":%.1f,\"rssi\":%d,\"fps_sensor\":%.1f,\"int_free_kb\":%lu,\"uptime_s\":%lu}",
               g_puck.chipTempC, (int)g_puck.rssiDbm, g_cam.measuredFps,
               (unsigned long)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT) / 1024),
               (unsigned long)(nowSse / 1000UL));
      pushSseEvent("telemetry", telEv);
    }
  }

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
