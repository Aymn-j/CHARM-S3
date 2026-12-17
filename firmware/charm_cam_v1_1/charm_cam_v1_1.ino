/*
 * =============================================================================
 * CHARM-S3 — Computational Handheld & Retro Camera Firmware (v1.1)
 * Target Board: DFRobot ESP32-S3 AI Camera Module (SKU: DFR1154 V1.1 - GC2145)
 * Arduino FQBN:
 *   esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=hwcdc,PSRAM=opi,FlashSize=16M,PartitionScheme=app3M_fat9M_16MB,CPUFreq=240
 *
 * Verified Hardware Pinout (DFR1154 V1.1):
 *   - Camera (GC2145 / OV3660): XCLK=5, SIOD=8, SIOC=9, VSYNC=1, HREF=2, PCLK=15
 *                               Y9..Y2 = 4, 6, 7, 14, 17, 21, 18, 16
 *   - 940 nm IR Fill LEDs:      GPIO 47 (PWM dimmable 0-255)
 *   - Status LED:               GPIO 3
 *   - Shutter (BOOT Button):    GPIO 0 (Active LOW after boot)
 *   - MAX98357 I2S Speaker:     BCLK=45, LRCLK=46, DOUT=42
 *   - MSM261DGT003 PDM Mic:     CLK=38, DATA=39
 *   - Gravity Port (Future):    TX=43 (43/T), RX=44 (44/R), GND, 3V3
 * =============================================================================
 */

#include <Arduino.h>
#include <WiFi.h>
#include <WebServer.h>
#include <ESP_I2S.h>
#include <math.h>
#include "esp_camera.h"
#include "esp_heap_caps.h"
#include "img_converters.h"

// -----------------------------------------------------------------------------
// Pin Definitions (DFRobot DFR1154 Official Map)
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
#define STATUS_LED_PIN   3
#define SHUTTER_BTN_PIN  0

// Verified Audio GPIOs (from DFRobot DFR1154 media mapping)
#define DAC_BCLK_PIN    45
#define DAC_LRCLK_PIN   46
#define DAC_DATA_PIN    42
#define PDM_CLK_PIN     38
#define PDM_DATA_PIN    39

// -----------------------------------------------------------------------------
// Wi-Fi AP Defaults (also configurable over USB)
// -----------------------------------------------------------------------------
static const char *AP_SSID = "CHARM-S3-CAM";
static const char *AP_PASS = "charm1234";

// -----------------------------------------------------------------------------
// Binary USB-CDC Protocol Header (16 bytes LE)
// -----------------------------------------------------------------------------
static const uint8_t PKT_MAGIC[4] = {'C', 'H', 'R', 'M'};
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
// Global Camera & Peripheral State
// -----------------------------------------------------------------------------
WebServer httpServer(80);
// On ESP32-S3, only I2S_NUM_0 supports PDM RX (mic); MAX98357 STD TX runs cleanly on I2S_NUM_1
I2SClass i2sSpk(I2S_NUM_1);
I2SClass i2sMic(I2S_NUM_0);

bool g_camReady      = false;
bool g_spkReady      = false;
bool g_micReady      = false;
bool g_streamEnabled = true;
bool g_micOnlyMode   = false;
bool g_avStream      = true;             // Simultaneous 16kHz PDM mic + MJPEG stream for Video, Live Photo, Guard & Timelapse
bool g_chimeEnabled  = true;
bool g_wifiEnabled   = false;            // Off by default in USB mode to eliminate RF rail banding

uint8_t  g_irPwm         = 0;               // 0..255 (940nm IR fill)
int8_t   g_exposure      = 2;               // -2..+2 (+2 lifts dim indoor room light on silicon)
int8_t   g_contrast      = 0;               // -2..+2
int8_t   g_saturation    = 0;               // -2..+2 (calibration/AWB handled cleanly on host GPU)
int8_t   g_brightness    = 0;               // -2..+2
uint8_t  g_previewQuality = 10;             // lower = sharper
uint8_t  g_heroQuality    = 2;              // OV3660 0x4407=2: near-lossless 3.15MP JPEG inside 768KB buffer
framesize_t g_previewRes = FRAMESIZE_VGA;   // 640x480 fluid live view
framesize_t g_heroRes    = FRAMESIZE_QXGA;  // 2048x1536 native 3.15MP sensor matrix (no internal scaler blur)
bool     g_manualExpEnabled = false;
uint16_t g_manualExpMs      = 0;            // 50Hz anti-banding quantized target ms (e.g. 80, 120) when >0
uint16_t g_manualAecRows    = 900;          // 0..4096 sensor integration rows when manual
uint8_t  g_manualAgcGain    = 12;           // 0..30 sensor AGC index when manual
uint8_t  g_badFrameStreak   = 0;
gainceiling_t g_gainCeiling = GAINCEILING_16X;

String   g_sensorName    = "unknown";
int32_t  g_camErr        = 0;
uint16_t g_seq           = 0;
uint32_t g_frameCount    = 0;
uint32_t g_lastStatusMs  = 0;
uint32_t g_lastFrameMs   = 0;
float    g_measuredFps   = 0.0f;

// Shutter button state
bool     g_btnPrev       = true;
uint32_t g_btnDownMs     = 0;
bool     g_btnLongFired  = false;

// Mechanical click waveform & Hi-Fi Speaker (24 kHz stereo 16-bit PCM = 12 kHz audio ceiling)
static const int SHUTTER_SR = 24000;
static const int SHUTTER_SAMPLES = 1080; // 45 ms crisp mechanical double-click
static int16_t *g_shutterPcm = nullptr;

// Streaming Speaker Ring Buffer (256 KB PSRAM = 5.46s @ 24kHz 16-bit mono for glitch-free songs)
static const size_t SPK_RING_SZ = 262144;
static const size_t SPK_START_WATERMARK = 6144; // ~128ms prefill cushion before unmuting I2S
static uint8_t *g_spkRing = nullptr;
static volatile size_t g_spkHead = 0;
static volatile size_t g_spkTail = 0;
static volatile uint32_t g_spkPlayedSamples = 0;
static volatile uint16_t g_spkUnderruns = 0;
static volatile bool g_spkActive = false;
static volatile bool g_spkPrimed = false;
static volatile bool g_spkStopRequested = false;
static uint32_t g_lastCredMs = 0;
static portMUX_TYPE g_spkSpin = portMUX_INITIALIZER_UNLOCKED;

// Non-blocking background live-camera task so USB RX stays at <1ms polling latency
static QueueHandle_t g_liveFbQueue = nullptr;
static volatile bool g_camHoldForCmd = false;
static volatile bool g_camLiveIdle = true;

static void pollSerialCommands();
static void camLiveTask(void *);

static void acquireCameraExclusive() {
  g_camHoldForCmd = true;
  uint32_t t0 = millis();
  while (!g_camLiveIdle && (millis() - t0) < 600) {
    pollSerialCommands();
    delay(2);
  }
  if (g_liveFbQueue) {
    camera_fb_t *leftover = nullptr;
    while (xQueueReceive(g_liveFbQueue, &leftover, 0) == pdTRUE) {
      if (leftover) esp_camera_fb_return(leftover);
    }
  }
}

static void releaseCameraExclusive() {
  g_camHoldForCmd = false;
}

// -----------------------------------------------------------------------------
// Helpers: Packet Transmission over USB-CDC
// -----------------------------------------------------------------------------
static void sendPacket(uint8_t type, uint8_t flags, uint16_t w, uint16_t h,
                       const uint8_t *data, uint32_t len) {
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
      if (sent > 0) pollSerialCommands();
      uint32_t chunk = min((uint32_t)1536, len - sent);
      size_t wrote = Serial.write(data + sent, chunk);
      if (wrote == 0) {
        if (millis() - txStart > 1500) break;
        delay(1);
      } else {
        sent += (uint32_t)wrote;
        txStart = millis();
      }
    }
  }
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

static void sendStatusTelemetry() {
  int8_t agcGain = 0;
  uint16_t aecVal = 0;
  int32_t aecRows = -1;
  int32_t vtsRows = -1;
  int32_t agcRaw  = -1;
  if (g_camReady) {
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      agcGain = s->status.agc_gain;
      aecVal  = s->status.aec_value;
      if (s->id.PID == OV3660_PID && s->get_reg) {
        int vHi = s->get_reg(s, 0x380E, 0xFF);
        int vLo = s->get_reg(s, 0x380F, 0xFF);
        int e0  = s->get_reg(s, 0x3500, 0x0F);
        int e1  = s->get_reg(s, 0x3501, 0xFF);
        int e2  = s->get_reg(s, 0x3502, 0xFF);
        int gHi = s->get_reg(s, 0x350A, 0x03);
        int gLo = s->get_reg(s, 0x350B, 0xFF);
        if (vHi >= 0 && vLo >= 0) vtsRows = ((vHi & 0x3F) << 8) | (vLo & 0xFF);
        if (e0 >= 0 && e1 >= 0 && e2 >= 0) aecRows = ((e0 & 0x0F) << 12) | ((e1 & 0xFF) << 4) | ((e2 >> 4) & 0x0F);
        if (gHi >= 0 && gLo >= 0) agcRaw = ((gHi & 0x03) << 8) | (gLo & 0xFF);
      }
    }
  }

  String j = "{";
  j += "\"cam_ready\":" + String(g_camReady ? "true" : "false") + ",";
  j += "\"cam_err\":" + String(g_camErr) + ",";
  j += "\"sensor\":\"" + g_sensorName + "\",";
  j += "\"storage_mode\":\"host_offload\",";
  j += "\"stream\":" + String((g_streamEnabled && !g_micOnlyMode) ? "true" : "false") + ",";
  j += "\"mic_only\":" + String(g_micOnlyMode ? "true" : "false") + ",";
  j += "\"av_stream\":" + String(g_avStream ? "true" : "false") + ",";
  j += "\"mic_ready\":" + String(g_micReady ? "true" : "false") + ",";
  j += "\"spk_ready\":" + String(g_spkReady ? "true" : "false") + ",";
  j += "\"spk_rate\":" + String(SHUTTER_SR) + ",";
  j += "\"spk_underruns\":" + String(g_spkUnderruns) + ",";
  j += "\"fps\":" + String(g_measuredFps, 1) + ",";
  j += "\"preview_res\":\"" + String(resName(g_previewRes)) + "\",";
  j += "\"hero_res\":\"" + String(resName(g_heroRes)) + "\",";
  j += "\"ir_pwm\":" + String(g_irPwm) + ",";
  j += "\"exp\":" + String(g_exposure) + ",";
  j += "\"contrast\":" + String(g_contrast) + ",";
  j += "\"sat\":" + String(g_saturation) + ",";
  j += "\"brightness\":" + String(g_brightness) + ",";
  j += "\"agc_gain\":" + String(agcGain) + ",";
  j += "\"aec_val\":" + String(aecVal) + ",";
  j += "\"aec_rows\":" + String(aecRows) + ",";
  j += "\"vts_rows\":" + String(vtsRows) + ",";
  j += "\"agc_raw\":" + String(agcRaw) + ",";
  j += "\"manual_exp\":" + String(g_manualExpEnabled ? (int)(g_manualExpMs > 0 ? g_manualExpMs : g_manualAecRows) : 0) + ",";
  j += "\"chime\":" + String(g_chimeEnabled ? "true" : "false") + ",";
  j += "\"psram_free_kb\":" + String(ESP.getFreePsram() / 1024) + ",";
  j += "\"heap_free_kb\":" + String(ESP.getFreeHeap() / 1024) + ",";
  j += "\"ffat_used_kb\":0,";
  j += "\"ffat_total_kb\":0,";
  j += "\"wifi_ip\":\"" + (g_wifiEnabled ? WiFi.softAPIP().toString() : String("off")) + "\",";
  j += "\"frames\":" + String(g_frameCount);
  j += "}";
  sendJsonPacket(PKT_STATUS_JSON, j);
}

static void sendAudioCredit() {
  size_t avail = 0;
  uint32_t played = 0;
  uint16_t und = 0;
  bool active = false;
  portENTER_CRITICAL(&g_spkSpin);
  if (g_spkRing && g_spkHead != g_spkTail) {
    avail = (g_spkHead >= g_spkTail) ? (g_spkHead - g_spkTail) : (SPK_RING_SZ - g_spkTail + g_spkHead);
  }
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
// Audio Synthesis: Crisp Mechanical Camera Shutter Click on MAX98357
// -----------------------------------------------------------------------------
static void spkPlayerTask(void *) {
  static int16_t mono[512];
  static int16_t stereo[1024];
  static int16_t fade[128];
  static const int16_t zeros[128] = {0};
  int16_t lastSample = 0;
  bool wasPlaying = false;
  int drySpins = 0;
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
    if (!g_spkPrimed && avail >= SPK_START_WATERMARK) {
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
      if (take > first) {
        memcpy(dst + first, g_spkRing, take - first);
      }
      g_spkTail = (tail + take) % SPK_RING_SZ;
      g_spkActive = true;
      portEXIT_CRITICAL(&g_spkSpin);

      size_t nSamp = take / 2;
      for (size_t i = 0; i < nSamp; i++) {
        int16_t v = mono[i];
        stereo[2 * i] = v;
        stereo[2 * i + 1] = v;
      }
      if (nSamp > 0) lastSample = mono[nSamp - 1];
      i2sSpk.write((const uint8_t *)stereo, nSamp * 4);
      portENTER_CRITICAL(&g_spkSpin);
      g_spkPlayedSamples += (uint32_t)nSamp;
      portEXIT_CRITICAL(&g_spkSpin);
      wasPlaying = true;
    } else if (wasPlaying) {
      if (drySpins < 8) {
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
      if (!g_spkStopRequested) {
        g_spkUnderruns++;
      }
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
      // Curtain 1 sharp click at t=0 ms, Curtain 2 softer click at t=24 ms
      float t1 = (float)i / SHUTTER_SR;
      float env1 = expf(-t1 * 480.0f) * sinf(2.0f * 3.1415926f * 2100.0f * t1);
      float env2 = 0.0f;
      if (i > 540) {
        float t2 = (float)(i - 540) / SHUTTER_SR;
        env2 = 0.65f * expf(-t2 * 420.0f) * (0.6f * sinf(2.0f * 3.1415926f * 1650.0f * t2) + 0.4f * noise);
      }
      float s = (0.55f * env1 + 0.25f * expf(-t1 * 650.0f) * noise + env2);
      int16_t val = (int16_t)(constrain(s, -0.95f, 0.95f) * 14000.0f);
      g_shutterPcm[2 * i]     = val;
      g_shutterPcm[2 * i + 1] = val;
    }
  }

  i2sSpk.setPins(DAC_BCLK_PIN, DAC_LRCLK_PIN, DAC_DATA_PIN);
  g_spkReady = i2sSpk.begin(I2S_MODE_STD, SHUTTER_SR, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO);
  if (g_spkReady) {
    int16_t warmZero[64] = {0};
    i2sSpk.write((const uint8_t *)warmZero, sizeof(warmZero));
  }

  // Initialize PDM Microphone (16 kHz, 16-bit mono) for Live Photo audio & Lecture Mic-Only mode
  i2sMic.setPinsPdmRx(PDM_CLK_PIN, PDM_DATA_PIN);
  g_micReady = i2sMic.begin(I2S_MODE_PDM_RX, 16000, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO);
  g_spkRing = (uint8_t *)ps_malloc(SPK_RING_SZ);
  if (g_spkReady && g_spkRing) {
    xTaskCreatePinnedToCore(spkPlayerTask, "spk24k", 4096, nullptr, 6, nullptr, 0);
  }
}

static void playShutterClick(bool doubleChime = false) {
  if (!g_chimeEnabled || !g_spkReady || !g_shutterPcm || g_spkActive) return;
  i2sSpk.write((const uint8_t *)g_shutterPcm, SHUTTER_SAMPLES * 2 * sizeof(int16_t));
  if (doubleChime) {
    delay(45);
    i2sSpk.write((const uint8_t *)g_shutterPcm, (SHUTTER_SAMPLES / 2) * 2 * sizeof(int16_t));
  }
  // Flush small zero tail so Class-D amp stays quiet
  int16_t zeros[64] = {0};
  i2sSpk.write((const uint8_t *)zeros, sizeof(zeros));
}

static void drainStaleMicDma(int maxReads = 10) {
  if (!g_micReady || !i2sMic.rxChan()) return;
  uint8_t discard[512];
  i2s_chan_handle_t rxH = i2sMic.rxChan();
  for (int k = 0; k < maxReads; k++) {
    size_t got = 0;
    if (i2s_channel_read(rxH, discard, sizeof(discard), &got, 0) != ESP_OK || got == 0) {
      break;
    }
  }
}

static void pumpNonBlockingMicAudio() {
  if (!g_avStream || !g_micReady || g_micOnlyMode || !g_streamEnabled) return;
  i2s_chan_handle_t rxH = i2sMic.rxChan();
  if (!rxH) return;
  static uint8_t avPcm[1024];
  for (int k = 0; k < 8; k++) {
    size_t got = 0;
    esp_err_t err = i2s_channel_read(rxH, avPcm, sizeof(avPcm), &got, 0);
    if (got >= 64) {
      sendPacket(PKT_AUDIO_PCM, 0x01, 16000, 16, avPcm, (uint32_t)got);
    }
    if (err != ESP_OK || got < sizeof(avPcm)) {
      break;
    }
  }
}

static void captureAudioSnippetMs(uint16_t durationMs) {
  if (!g_micReady) return;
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
  if (totalRead >= 1024) {
    sendPacket(PKT_AUDIO_PCM, 0, 16000, 16, pcm, (uint32_t)totalRead);
  }
  free(pcm);
}

// -----------------------------------------------------------------------------
// Camera Initialization & Controls (DFR1154 V1.1 GC2145 / OV3660)
// -----------------------------------------------------------------------------
static void recoverSccbBus() {
  pinMode(SIOD_GPIO_NUM, INPUT_PULLUP);
  pinMode(SIOC_GPIO_NUM, OUTPUT_OPEN_DRAIN);
  digitalWrite(SIOC_GPIO_NUM, HIGH);
  delayMicroseconds(10);
  for (int i = 0; i < 9; i++) {
    digitalWrite(SIOC_GPIO_NUM, LOW);
    delayMicroseconds(10);
    digitalWrite(SIOC_GPIO_NUM, HIGH);
    delayMicroseconds(10);
  }
}

static void applyAeLevelScaled(sensor_t *s, int8_t uiExp) {
  if (!s) return;
  if (s->id.PID == OV3660_PID) {
    // OV3660 accepts -5..+5; scaling UI -2..+2 to -4..+4 makes EV changes crisp and obvious
    s->set_ae_level(s, constrain((int)uiExp * 2, -5, 5));
  } else {
    s->set_ae_level(s, uiExp);
  }
}

// Workaround for esp32-camera ov3660 set_gainceiling() writing enum integer (e.g. 3) raw
// to 0x3A18/0x3A19 instead of 10-bit gain units (0x00F8 = 16x), plus center-weighted AEC.
static void applyOvGainCeilingAndMetering(sensor_t *s) {
  if (!s) return;
  if (s->id.PID == OV3660_PID && s->set_reg) {
    uint16_t rawCeil = 0x00F8; // 16x analog/AEC ceiling matching ov3660 default
    switch (g_gainCeiling) {
      case GAINCEILING_4X:  rawCeil = 0x003E; break;
      case GAINCEILING_8X:  rawCeil = 0x007C; break;
      case GAINCEILING_16X: rawCeil = 0x00F8; break;
      case GAINCEILING_32X: rawCeil = 0x01F0; break;
      default:              rawCeil = 0x00F8; break;
    }
    s->set_reg(s, 0x3A18, 0xFF, (rawCeil >> 8) & 0x03);
    s->set_reg(s, 0x3A19, 0xFF, rawCeil & 0xFF);
    s->status.gainceiling = (uint8_t)g_gainCeiling;

    // Subject/center-weighted 4x4 AEC grid (0x5688..0x568F) so bright windows don't darken room
    s->set_reg(s, 0x5688, 0xFF, 0x11);
    s->set_reg(s, 0x5689, 0xFF, 0x11);
    s->set_reg(s, 0x568A, 0xFF, 0x31);
    s->set_reg(s, 0x568B, 0xFF, 0x13);
    s->set_reg(s, 0x568C, 0xFF, 0x42);
    s->set_reg(s, 0x568D, 0xFF, 0x24);
    s->set_reg(s, 0x568E, 0xFF, 0x21);
    s->set_reg(s, 0x568F, 0xFF, 0x12);
  } else {
    s->set_gainceiling(s, g_gainCeiling);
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
  cfg.xclk_freq_hz     = 12000000; // 12 MHz prevents OV3660 DVP/PSRAM DMA tearing on ESP32-S3
  cfg.pixel_format     = PIXFORMAT_JPEG;
  // Init at QXGA (2048x1536 native 3.15MP) with 768KB JPEG buffers for zero EOI drops!
  cfg.frame_size       = FRAMESIZE_QXGA;
  cfg.jpeg_quality     = g_previewQuality;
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
  g_camErr = (int32_t)err;
  if (err != ESP_OK) {
    return false;
  }

  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    if (s->id.PID == GC2145_PID)      g_sensorName = "GC2145";
    else if (s->id.PID == OV3660_PID) g_sensorName = "OV3660";
    else if (s->id.PID == OV2640_PID) g_sensorName = "OV2640";
    else                              g_sensorName = "PID_0x" + String(s->id.PID, HEX);

    s->set_framesize(s, g_previewRes);
    s->set_quality(s, g_previewQuality);
    s->set_whitebal(s, 1);
    s->set_awb_gain(s, 1);
    s->set_wb_mode(s, 0);
    s->set_exposure_ctrl(s, 1);
    s->set_aec2(s, 1);
    applyAeLevelScaled(s, g_exposure);
    s->set_gain_ctrl(s, 1);
    s->set_denoise(s, 0);    // Disable muddy sensor spatial blur; RTX/OpenCV handles denoise cleanly
    s->set_sharpness(s, 0);  // Avoid hardware sharpening halos before neural enhancement
    s->set_saturation(s, g_saturation);
    s->set_contrast(s, g_contrast);
    s->set_brightness(s, g_brightness);
    s->set_lenc(s, 1);
    s->set_bpc(s, 1);
    s->set_wpc(s, 1);
    s->set_raw_gma(s, 1);
    s->set_dcw(s, 1);
    if (s->id.PID == OV3660_PID) {
      s->set_vflip(s, 1);
    }
    applyOvGainCeilingAndMetering(s);
    if (g_manualExpEnabled && g_manualAecRows > 0) {
      s->set_exposure_ctrl(s, 0);
      s->set_gain_ctrl(s, 0);
      s->set_aec_value(s, g_manualAecRows);
      s->set_agc_gain(s, g_manualAgcGain);
    }
  }
  // Settle initial AEC/AGC/AWB frames cleanly so Frame #0 matches steady live exposure
  for (int i = 0; i < 8; i++) {
    camera_fb_t *f = esp_camera_fb_get();
    if (f) esp_camera_fb_return(f);
    delay(45);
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
  while (end > minEnd && fb->buf[end - 1] == 0x00) {
    end--;
  }
  return (end >= 4 && fb->buf[end - 2] == 0xFF && fb->buf[end - 1] == 0xD9);
}

static void applyManualMsForActiveRes(sensor_t *s) {
  if (!s) return;
  s->set_exposure_ctrl(s, 0);
  s->set_gain_ctrl(s, 0);
  uint16_t targetLines = g_manualAecRows;
  if (g_manualExpMs > 0 && s->id.PID == OV3660_PID && s->get_reg && s->set_reg) {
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
      targetLines = (uint16_t)constrain(((uint64_t)g_manualExpMs * 1000ULL * (uint64_t)vts + (dtUs / 2ULL)) / dtUs, 16ULL, 4096ULL);
      g_manualAecRows = targetLines;
    }
    if (targetLines + 8U > vts) {
      uint32_t newVts = targetLines + 8U;
      s->set_reg(s, 0x380E, 0xFF, (newVts >> 8) & 0x3F);
      s->set_reg(s, 0x380F, 0xFF, newVts & 0xFF);
    }
  }
  s->set_aec_value(s, targetLines);
  s->set_agc_gain(s, g_manualAgcGain);
  for (int d = 0; d < 2; d++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(35);
  }
}

static void applySensorSettings() {
  if (!g_camReady) return;
  sensor_t *s = esp_camera_sensor_get();
  if (!s) return;
  if (g_manualExpEnabled && (g_manualExpMs > 0 || g_manualAecRows > 0)) {
    applyOvGainCeilingAndMetering(s);
    applyManualMsForActiveRes(s);
  } else {
    if (s->id.PID == OV3660_PID) {
      // Reset VTS & timing cleanly to active preview resolution after any manual slow shutter
      s->set_framesize(s, g_previewRes);
      s->set_quality(s, g_previewQuality);
    }
    s->set_exposure_ctrl(s, 1);
    s->set_aec2(s, 1);
    s->set_gain_ctrl(s, 1);
    applyAeLevelScaled(s, g_exposure);
    applyOvGainCeilingAndMetering(s);
  }
  s->set_contrast(s, g_contrast);
  s->set_saturation(s, g_saturation);
  s->set_brightness(s, g_brightness);
}

static camera_fb_t *grabCleanFrame(framesize_t targetRes, uint8_t jpegQual, int flushCount = 2) {
  if (!g_camReady) return nullptr;
  uint16_t wantW = expectedWidth(targetRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, targetRes);
    s->set_quality(s, jpegQual);
    if (g_manualExpEnabled && (g_manualExpMs > 0 || g_manualAecRows > 0)) {
      applyManualMsForActiveRes(s);
    } else {
      applyAeLevelScaled(s, g_exposure);
    }
  }
  int flushes = (targetRes == g_previewRes) ? 1 : max(2, flushCount);
  uint16_t flushMs = (wantW >= 1600) ? 55 : 40;
  for (int i = 0; i < flushes; i++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(flushMs);
  }
  for (int attempt = 0; attempt < 6; attempt++) {
    if (attempt == 3 && s && jpegQual < 6) {
      // Relax compression slightly only if scene detail pushed past 768KB buffer
      s->set_quality(s, jpegQual + 4);
    }
    camera_fb_t *fb = esp_camera_fb_get();
    if (fb && fb->width == wantW && isValidJpeg(fb)) {
      return fb;
    }
    if (fb) esp_camera_fb_return(fb);
    delay(55);
  }
  return nullptr;
}

static void restorePreviewSettings() {
  if (!g_camReady) return;
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, g_previewRes);
    s->set_quality(s, g_previewQuality);
    applyOvGainCeilingAndMetering(s);
  }
  camera_fb_t *stale = esp_camera_fb_get();
  if (stale) esp_camera_fb_return(stale);
  drainStaleMicDma(10);
}

// -----------------------------------------------------------------------------
// Capture Operations: Single Hero, Multi-Frame Pixel Burst (100% Host Offload)
// -----------------------------------------------------------------------------
static void performHeroCapture(uint8_t flags = 0x00, bool /*saveLocalFlash*/ = false) {
  if (!g_camReady) return;
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(false);

  camera_fb_t *fb = grabCleanFrame(g_heroRes, g_heroQuality, 2);
  if (fb) {
    sendPacket(PKT_HERO_JPEG, flags, fb->width, fb->height, fb->buf, fb->len);
    esp_camera_fb_return(fb);
  }
  restorePreviewSettings();
  digitalWrite(STATUS_LED_PIN, LOW);
}

static void performPixelBurst(uint8_t count, bool withAudio) {
  if (!g_camReady) return;
  count = constrain(count, (uint8_t)2, (uint8_t)8);
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(true);

  // Stay at g_heroRes (QXGA 3MP / UXGA 2MP) so OV3660 retains slow-shutter exposure!
  framesize_t burstRes = g_heroRes;
  uint16_t wantW = expectedWidth(burstRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_framesize(s, burstRes);
    s->set_quality(s, g_heroQuality);
    if (g_manualExpEnabled && (g_manualExpMs > 0 || g_manualAecRows > 0)) {
      applyManualMsForActiveRes(s);
    }
  }
  // Flush stale pre-resize buffers & let AEC settle cleanly before burst
  for (int f = 0; f < 3; f++) {
    camera_fb_t *stale = esp_camera_fb_get();
    if (stale) esp_camera_fb_return(stale);
    delay(wantW >= 1600 ? 80 : 55);
  }

  uint8_t grabbed = 0;
  for (uint8_t attempt = 0; attempt < count * 2 + 2 && grabbed < count; attempt++) {
    if (attempt == count && grabbed == 0 && s && g_heroQuality < 6) {
      s->set_quality(s, g_heroQuality + 4);
    }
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
  if (withAudio) {
    captureAudioSnippetMs(900);
  }
  digitalWrite(STATUS_LED_PIN, LOW);
}

static void performExposureBracket() {
  if (!g_camReady) return;
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(true);

  framesize_t burstRes = g_heroRes;
  uint16_t wantW = expectedWidth(burstRes);
  sensor_t *s = esp_camera_sensor_get();
  if (s) {
    s->set_exposure_ctrl(s, 1);
    s->set_aec2(s, 1);
    s->set_gain_ctrl(s, 1);
    s->set_framesize(s, burstRes);
    s->set_quality(s, g_heroQuality);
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

static void performRawYuvCapture(uint8_t flags = 0x00) {
  if (!g_camReady) return;
  digitalWrite(STATUS_LED_PIN, HIGH);
  playShutterClick(false);

  esp_camera_deinit();
  g_camReady = false;
  delay(30);

  size_t maxPsram = heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM);
  // SVGA (800x600 = 960KB) streams reliably on ESP32-S3 DVP without UXGA/HD YUV DMA timeouts
  const framesize_t cands[2] = {FRAMESIZE_SVGA, FRAMESIZE_VGA};
  const int startIdx = (maxPsram >= 1500000UL) ? 0 : 1;
  bool sentRaw = false;

  for (int ci = startIdx; ci < 2 && !sentRaw; ci++) {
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
    cfg.xclk_freq_hz     = 12000000;
    cfg.pixel_format     = PIXFORMAT_YUV422;
    cfg.frame_size       = cands[ci];
    cfg.jpeg_quality     = 10;
    cfg.fb_count         = 1;
    cfg.fb_location      = CAMERA_FB_IN_PSRAM;
    cfg.grab_mode        = CAMERA_GRAB_WHEN_EMPTY;
    cfg.sccb_i2c_port    = 0;
    cfg.jpeg_buffer_size = 0;

    if (esp_camera_init(&cfg) != ESP_OK) {
      esp_camera_deinit();
      delay(20);
      continue;
    }
    esp_camera_set_psram_mode(true);
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      s->set_whitebal(s, 1);
      s->set_awb_gain(s, 1);
      s->set_wb_mode(s, 0);
      s->set_exposure_ctrl(s, 1);
      s->set_aec2(s, 1);
      s->set_ae_level(s, g_exposure);
      s->set_gain_ctrl(s, 1);
      s->set_denoise(s, 0);
      s->set_sharpness(s, 0);
      s->set_saturation(s, g_saturation);
      s->set_contrast(s, g_contrast);
      s->set_brightness(s, g_brightness);
      s->set_lenc(s, 1);
      s->set_bpc(s, 1);
      s->set_wpc(s, 1);
      s->set_raw_gma(s, 1);
      if (s->id.PID == OV3660_PID) s->set_vflip(s, 1);
      applyOvGainCeilingAndMetering(s);
      if (g_manualExpEnabled && (g_manualExpMs > 0 || g_manualAecRows > 0)) {
        applyManualMsForActiveRes(s);
      }
    }

    bool dmaOk = true;
    camera_fb_t *stale = esp_camera_fb_get();
    if (!stale) {
      dmaOk = false;
    } else {
      esp_camera_fb_return(stale);
      delay(40);
    }

    if (dmaOk) {
      camera_fb_t *fb = esp_camera_fb_get();
      if (fb && fb->buf && fb->width >= 64 && fb->len >= (size_t)fb->width * fb->height * 2) {
        sendPacket(PKT_RAW_YUV422, flags, fb->width, fb->height, fb->buf, (uint32_t)(fb->width * fb->height * 2));
        Serial.flush();
        sentRaw = true;
      }
      if (fb) esp_camera_fb_return(fb);
    }
    esp_camera_set_psram_mode(false);
    esp_camera_deinit();
    delay(25);
  }
  if (!sentRaw) {
    sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"yuv_failed\"}");
  }

  g_camReady = initCamera();
  digitalWrite(STATUS_LED_PIN, LOW);
  sendStatusTelemetry();
}

// -----------------------------------------------------------------------------
// Wi-Fi HTTP Endpoints (Phone Browser Live View + Fallback Stream)
// -----------------------------------------------------------------------------
static void setupWifiEndpoints() {
  WiFi.mode(WIFI_AP);
  WiFi.softAP(AP_SSID, AP_PASS);

  httpServer.on("/status", HTTP_GET, []() {
    String j = "{\"cam\":" + String(g_camReady ? "true" : "false") +
               ",\"sensor\":\"" + g_sensorName + "\"" +
               ",\"fps\":" + String(g_measuredFps, 1) +
               ",\"ir\":" + String(g_irPwm) + "}";
    httpServer.send(200, "application/json", j);
  });

  httpServer.on("/capture", HTTP_GET, []() {
    if (!g_camReady) {
      httpServer.send(503, "text/plain", "Camera not ready");
      return;
    }
    acquireCameraExclusive();
    camera_fb_t *fb = grabCleanFrame(g_heroRes, g_heroQuality, 1);
    if (!fb) {
      httpServer.send(500, "text/plain", "Capture failed");
      restorePreviewSettings();
      releaseCameraExclusive();
      return;
    }
    httpServer.sendHeader("Access-Control-Allow-Origin", "*");
    httpServer.send_P(200, "image/jpeg", (const char *)fb->buf, fb->len);
    esp_camera_fb_return(fb);
    restorePreviewSettings();
    releaseCameraExclusive();
  });

  httpServer.on("/", HTTP_GET, []() {
    String html = "<html><body style='background:#0f172a;color:#f8fafc;font-family:sans-serif;text-align:center;padding:24px'>"
                  "<h2>CHARM-S3 v1.1 (" + g_sensorName + ")</h2>"
                  "<p>Connect via USB-C to laptop & run <b>START_CHARM_CAM.bat</b> for Live Photos, Pixel HDR+ Burst & Film Studio.</p>"
                  "<p><a href='/capture' style='color:#fb7185;font-weight:bold'>Grab 2MP JPEG Snapshot (/capture)</a></p>"
                  "<img src='/capture' style='max-width:95%;border-radius:12px;margin-top:12px'/>"
                  "</body></html>";
    httpServer.send(200, "text/html", html);
  });

  httpServer.begin();
}

// -----------------------------------------------------------------------------
// Host Command Parser (Zero-Allocation Static Buffer + Binary SPKB + Base64 SPK64)
// -----------------------------------------------------------------------------
static uint32_t s_binRemain = 0;
static uint32_t s_binLastRxMs = 0;
static uint8_t  s_binCarry = 0;
static bool     s_binHasCarry = false;

static inline void pushSpkEvenBytes(const uint8_t *buf, size_t evenLen) {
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

static void handleCommandBuf(const char *raw, size_t len) {
  while (len > 0 && (raw[len - 1] == ' ' || raw[len - 1] == '\t' || raw[len - 1] == '\r')) len--;
  while (len > 0 && (*raw == ' ' || *raw == '\t')) { raw++; len--; }
  if (len == 0) return;

  // Hot audio paths first: zero String allocations
  if (len > 5 && strncmp(raw, "SPKB ", 5) == 0) {
    long n = atol(raw + 5);
    if (n > 0 && n <= 16384) {
      s_binRemain = (uint32_t)n;
      s_binHasCarry = false;
      s_binLastRxMs = millis();
    }
    return;
  }

  if (len > 6 && strncmp(raw, "SPK64 ", 6) == 0) {
    if (g_spkRing) {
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
      static uint8_t decBuf[2048];
      size_t decLen = 0;
      uint32_t acc = 0;
      int bits = 0;
      for (size_t i = 6; i < len && decLen < sizeof(decBuf); i++) {
        uint8_t ch = (uint8_t)raw[i];
        if (ch == '=' || ch >= 128) continue;
        int8_t v = b64Lut[ch];
        if (v < 0) continue;
        acc = (acc << 6) | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
          bits -= 8;
          decBuf[decLen++] = (uint8_t)((acc >> bits) & 0xFF);
        }
      }
      pushSpkEvenBytes(decBuf, decLen);
    }
    return;
  }

  if (len == 7 && strncmp(raw, "SPKSTOP", 7) == 0) {
    portENTER_CRITICAL(&g_spkSpin);
    g_spkHead = 0;
    g_spkTail = 0;
    g_spkPrimed = false;
    g_spkPlayedSamples = 0;
    g_spkActive = false;
    g_spkStopRequested = true;
    portEXIT_CRITICAL(&g_spkSpin);
    s_binRemain = 0;
    s_binHasCarry = false;
    sendAudioCredit();
    return;
  }

  String cmd(raw);
  cmd.trim();
  if (cmd.length() == 0) return;
  String upper = cmd;
  upper.toUpperCase();

  if (upper == "PING") {
    sendStatusTelemetry();
  } else if (upper == "REINIT") {
    acquireCameraExclusive();
    if (g_camReady) {
      esp_camera_deinit();
      g_camReady = false;
      delay(60);
    }
    g_camReady = initCamera();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("WIFI ")) {
    bool on = (cmd.substring(5).toInt() != 0);
    if (on && !g_wifiEnabled) {
      g_wifiEnabled = true;
      setupWifiEndpoints();
    } else if (!on && g_wifiEnabled) {
      g_wifiEnabled = false;
      WiFi.mode(WIFI_OFF);
    }
    sendStatusTelemetry();
  } else if (upper == "SNAP") {
    acquireCameraExclusive();
    performHeroCapture(0x00, false);
    releaseCameraExclusive();
  } else if (upper == "SNAPRAW") {
    acquireCameraExclusive();
    performRawYuvCapture(0x00);
    releaseCameraExclusive();
  } else if (upper == "SNAPSAVE") {
    acquireCameraExclusive();
    performHeroCapture(0x00, true);
    releaseCameraExclusive();
  } else if (upper == "BRACKET") {
    acquireCameraExclusive();
    performExposureBracket();
    releaseCameraExclusive();
  } else if (upper.startsWith("BURST")) {
    int n = cmd.substring(5).toInt();
    acquireCameraExclusive();
    performPixelBurst(n > 0 ? (uint8_t)n : 5, false);
    releaseCameraExclusive();
  } else if (upper.startsWith("LIVEBURST")) {
    acquireCameraExclusive();
    performPixelBurst(4, true);
    releaseCameraExclusive();
  } else if (upper == "AUDIO") {
    captureAudioSnippetMs(1200);
  } else if (upper.startsWith("STREAM ")) {
    g_streamEnabled = (cmd.substring(7).toInt() != 0);
    sendStatusTelemetry();
  } else if (upper.startsWith("AVSTREAM ")) {
    bool on = (cmd.substring(9).toInt() != 0);
    if (on && !g_avStream) drainStaleMicDma(10);
    g_avStream = on;
    sendStatusTelemetry();
  } else if (upper.startsWith("MICMODE ")) {
    bool on = (cmd.substring(8).toInt() != 0);
    if (on) acquireCameraExclusive();
    g_micOnlyMode = on;
    if (on) {
      g_irPwm = 0;
      ledcWrite(IR_LED_PIN, 0);
      digitalWrite(STATUS_LED_PIN, LOW);
      drainStaleMicDma(10);
    } else {
      drainStaleMicDma(10);
      releaseCameraExclusive();
    }
    sendStatusTelemetry();
  } else if (upper.startsWith("IR ")) {
    g_irPwm = (uint8_t)constrain(cmd.substring(3).toInt(), 0, 255);
    ledcWrite(IR_LED_PIN, g_irPwm);
    sendStatusTelemetry();
  } else if (upper.startsWith("CHIME ")) {
    g_chimeEnabled = (cmd.substring(6).toInt() != 0);
    if (g_chimeEnabled) playShutterClick(false);
    sendStatusTelemetry();
  } else if (upper.startsWith("EXP ")) {
    g_exposure = (int8_t)constrain(cmd.substring(4).toInt(), -2, 2);
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("CONTRAST ")) {
    g_contrast = (int8_t)constrain(cmd.substring(9).toInt(), -2, 2);
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("SAT ")) {
    g_saturation = (int8_t)constrain(cmd.substring(4).toInt(), -2, 2);
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("BRIGHT ")) {
    g_brightness = (int8_t)constrain(cmd.substring(7).toInt(), -2, 2);
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("PREVIEW ")) {
    acquireCameraExclusive();
    g_previewRes = parseRes(cmd.substring(8), g_previewRes);
    restorePreviewSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("CAPRES ")) {
    g_heroRes = parseRes(cmd.substring(7), g_heroRes);
    sendStatusTelemetry();
  } else if (upper.startsWith("QUALITY ")) {
    g_heroQuality = (uint8_t)constrain(cmd.substring(8).toInt(), 1, 35);
    sendStatusTelemetry();
  } else if (upper.startsWith("HMIRROR ")) {
    acquireCameraExclusive();
    sensor_t *s = esp_camera_sensor_get();
    if (s) s->set_hmirror(s, cmd.substring(8).toInt() != 0);
    releaseCameraExclusive();
  } else if (upper.startsWith("VFLIP ")) {
    acquireCameraExclusive();
    sensor_t *s = esp_camera_sensor_get();
    if (s) s->set_vflip(s, cmd.substring(6).toInt() != 0);
    releaseCameraExclusive();
  } else if (upper.startsWith("MANUALEXP_MS ")) {
    String rest = cmd.substring(13);
    rest.trim();
    int sp = rest.indexOf(' ');
    int ms = (sp >= 0) ? rest.substring(0, sp).toInt() : rest.toInt();
    int gain = (sp >= 0) ? rest.substring(sp + 1).toInt() : 16;
    if (ms <= 0) {
      g_manualExpEnabled = false;
      g_manualExpMs = 0;
    } else {
      g_manualExpEnabled = true;
      g_manualExpMs = (uint16_t)constrain(((ms + 5) / 10) * 10, 10, 250);
      g_manualAgcGain = (uint8_t)constrain(gain, 0, 30);
    }
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("MANUALEXP ")) {
    String rest = cmd.substring(10);
    rest.trim();
    int sp = rest.indexOf(' ');
    int rows = (sp >= 0) ? rest.substring(0, sp).toInt() : rest.toInt();
    int gain = (sp >= 0) ? rest.substring(sp + 1).toInt() : 12;
    g_manualExpMs = 0;
    if (rows <= 0) {
      g_manualExpEnabled = false;
    } else {
      g_manualExpEnabled = true;
      g_manualAecRows = (uint16_t)constrain(rows, 16, 4096);
      g_manualAgcGain = (uint8_t)constrain(gain, 0, 30);
    }
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  } else if (upper.startsWith("GAINCEIL ")) {
    int x = cmd.substring(9).toInt();
    if (x >= 32)      g_gainCeiling = GAINCEILING_32X;
    else if (x >= 16) g_gainCeiling = GAINCEILING_16X;
    else if (x >= 8)  g_gainCeiling = GAINCEILING_8X;
    else              g_gainCeiling = GAINCEILING_4X;
    acquireCameraExclusive();
    applySensorSettings();
    releaseCameraExclusive();
    sendStatusTelemetry();
  }
}

static void pollSerialCommands() {
  static char lineBuf[2560];
  static size_t lineLen = 0;

  if (s_binRemain > 0 && (millis() - s_binLastRxMs > 80)) {
    s_binRemain = 0;
    s_binHasCarry = false;
  }

  while (Serial.available()) {
    if (s_binRemain > 0) {
      static uint8_t tmp[514];
      size_t offset = 0;
      if (s_binHasCarry) {
        tmp[0] = s_binCarry;
        offset = 1;
        s_binHasCarry = false;
      }
      int avail = Serial.available();
      size_t toRead = min((size_t)avail, min((size_t)s_binRemain, sizeof(tmp) - offset));
      if (toRead == 0) break;
      size_t got = Serial.readBytes(tmp + offset, toRead);
      s_binLastRxMs = millis();
      s_binRemain -= (uint32_t)got;
      size_t tot = offset + got;
      size_t evenLen = tot & ~((size_t)1);
      if (evenLen >= 2) {
        pushSpkEvenBytes(tmp, evenLen);
      }
      if ((tot & 1) && s_binRemain > 0) {
        s_binHasCarry = true;
        s_binCarry = tmp[evenLen];
      }
      continue;
    }

    int c = Serial.read();
    if (c < 0) break;
    if (c == '\r') continue;
    if (c == '\n') {
      lineBuf[lineLen] = '\0';
      handleCommandBuf(lineBuf, lineLen);
      lineLen = 0;
    } else if (lineLen < sizeof(lineBuf) - 1) {
      lineBuf[lineLen++] = (char)c;
    }
  }
}

static void camLiveTask(void *) {
  for (;;) {
    if (!g_camReady || !g_streamEnabled || g_micOnlyMode || g_camHoldForCmd || !g_liveFbQueue) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(10));
      continue;
    }
    if (uxQueueMessagesWaiting(g_liveFbQueue) > 0) {
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(4));
      continue;
    }
    g_camLiveIdle = false;
    camera_fb_t *fb = esp_camera_fb_get();
    if (g_camHoldForCmd || !g_streamEnabled || g_micOnlyMode) {
      if (fb) esp_camera_fb_return(fb);
      g_camLiveIdle = true;
      vTaskDelay(pdMS_TO_TICKS(8));
      continue;
    }
    if (fb) {
      if (xQueueSend(g_liveFbQueue, &fb, 0) != pdTRUE) {
        esp_camera_fb_return(fb);
      }
    } else {
      vTaskDelay(pdMS_TO_TICKS(6));
    }
    g_camLiveIdle = true;
    vTaskDelay(pdMS_TO_TICKS(g_spkActive ? 42 : (g_avStream ? 2 : 12)));
  }
}

static void pollHardwareShutterButton() {
  bool cur = (digitalRead(SHUTTER_BTN_PIN) == HIGH);
  uint32_t now = millis();
  if (g_btnPrev && !cur) {
    g_btnDownMs = now;
    g_btnLongFired = false;
  } else if (!g_btnPrev && !cur) {
    if (!g_btnLongFired && (now - g_btnDownMs >= 550)) {
      g_btnLongFired = true;
      sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"btn_live\",\"count\":4}");
      delay(15);
      acquireCameraExclusive();
      performPixelBurst(4, true);
      releaseCameraExclusive();
    }
  } else if (!g_btnPrev && cur) {
    if (!g_btnLongFired && (now - g_btnDownMs >= 45)) {
      sendJsonPacket(PKT_EVENT_JSON, "{\"event\":\"btn_snap\"}");
      acquireCameraExclusive();
      performHeroCapture(0x80, false);
      releaseCameraExclusive();
    }
  }
  g_btnPrev = cur;
}

// -----------------------------------------------------------------------------
// Arduino Entrypoints
// -----------------------------------------------------------------------------
void setup() {
  Serial.setRxBufferSize(65536);
  Serial.setTxBufferSize(8192);
  Serial.begin(921600);
  delay(250);

  pinMode(STATUS_LED_PIN, OUTPUT);
  digitalWrite(STATUS_LED_PIN, LOW);
  pinMode(SHUTTER_BTN_PIN, INPUT_PULLUP);

  // 940 nm IR illumination PWM (5 kHz, 8-bit)
  ledcAttach(IR_LED_PIN, 5000, 8);
  ledcWrite(IR_LED_PIN, 0);

  // Dedicated capture pipeline: zero on-device flash storage, 100% host offload
  initAudioSubsystems();
  g_liveFbQueue = xQueueCreate(1, sizeof(camera_fb_t *));
  g_camReady = initCamera();
  if (g_liveFbQueue) {
    xTaskCreatePinnedToCore(camLiveTask, "camLive", 4096, nullptr, 1, nullptr, 0);
  }
  if (g_wifiEnabled) {
    setupWifiEndpoints();
  }

  if (g_camReady) {
    digitalWrite(STATUS_LED_PIN, HIGH);
    delay(80);
    digitalWrite(STATUS_LED_PIN, LOW);
    playShutterClick(false);
  }
  sendStatusTelemetry();
}

void loop() {
  pollSerialCommands();
  pollHardwareShutterButton();
  if (g_wifiEnabled) {
    httpServer.handleClient();
  }

  uint32_t now = millis();
  if (g_micOnlyMode) {
    // Mic-Only Lecture Recording Mode: pause camera streaming & stream 16kHz 16-bit PCM continuously
    if (g_micReady) {
      static uint8_t pcmChunk[1024];
      size_t got = i2sMic.readBytes((char *)pcmChunk, sizeof(pcmChunk));
      if (got > 0) {
        sendPacket(PKT_AUDIO_PCM, 0x01, 16000, 16, pcmChunk, (uint32_t)got);
      } else {
        delay(2);
      }
    } else {
      delay(10);
    }
  } else if (g_camReady && g_streamEnabled) {
    pumpNonBlockingMicAudio();
    camera_fb_t *fb = nullptr;
    if (g_liveFbQueue && xQueueReceive(g_liveFbQueue, &fb, 0) == pdTRUE && fb) {
      if (isValidJpeg(fb)) {
        g_badFrameStreak = 0;
        uint32_t dt = now - g_lastFrameMs;
        g_lastFrameMs = now;
        if (dt > 0 && dt < 2000) {
          float inst = 1000.0f / (float)dt;
          g_measuredFps = (g_measuredFps <= 0.1f) ? inst : (0.85f * g_measuredFps + 0.15f * inst);
        }
        g_frameCount++;
        sendPacket(PKT_LIVE_JPEG, 0, fb->width, fb->height, fb->buf, fb->len);
      } else {
        g_badFrameStreak++;
      }
      esp_camera_fb_return(fb);
      if (g_badFrameStreak >= 25) {
        g_badFrameStreak = 0;
        acquireCameraExclusive();
        esp_camera_deinit();
        recoverSccbBus();
        delay(80);
        g_camReady = initCamera();
        releaseCameraExclusive();
      }
      pumpNonBlockingMicAudio();
    } else {
      delay(1);
    }
  } else {
    delay(2);
  }

  now = millis();
  if (g_spkActive && (now - g_lastCredMs >= 35)) {
    g_lastCredMs = now;
    sendAudioCredit();
  }
  if (now - g_lastStatusMs >= 1500) {
    g_lastStatusMs = now;
    sendStatusTelemetry();
  }
}
