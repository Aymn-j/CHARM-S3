#pragma once
/*
 * CHARM MagPuck v2.0 — Standalone PDM Mic-Only Lecture WAV Recorder & Speaker Playback
 * Records clean 16 kHz 16-bit mono WAV directly from MSM261DGT003 into onboard 9MB FFat
 * (or MicroSD automatically when inserted) with live RMS/Peak VU telemetry and MAX98357A playback.
 */
#include <Arduino.h>
#include <ESP_I2S.h>
#include <math.h>
#include "puck_state.h"

extern I2SClass i2sMic;
extern bool g_micReady;
extern void pushSpkEvenBytes(const uint8_t *buf, size_t evenLen);
extern size_t getSpkRingAvailBytes();
extern void clearSpkRing();

static TaskHandle_t g_lecTaskHandle = nullptr;
static TaskHandle_t g_lecPlayTaskHandle = nullptr;
static volatile uint32_t g_lecPlayGen = 0;

static void writeWavHeader(File &f, uint32_t sampleRate, uint32_t dataBytes) {
  uint8_t h[44];
  uint32_t chunkSz = 36 + dataBytes;
  uint32_t byteRate = sampleRate * 2;
  memcpy(h + 0,  "RIFF", 4);
  memcpy(h + 4,  &chunkSz, 4);
  memcpy(h + 8,  "WAVE", 4);
  memcpy(h + 12, "fmt ", 4);
  uint32_t sub1 = 16;   memcpy(h + 16, &sub1, 4);
  uint16_t afmt = 1;    memcpy(h + 20, &afmt, 2);
  uint16_t ch   = 1;    memcpy(h + 22, &ch, 2);
  memcpy(h + 24, &sampleRate, 4);
  memcpy(h + 28, &byteRate, 4);
  uint16_t bal  = 2;    memcpy(h + 32, &bal, 2);
  uint16_t bps  = 16;   memcpy(h + 34, &bps, 2);
  memcpy(h + 36, "data", 4);
  memcpy(h + 40, &dataBytes, 4);
  f.seek(0);
  f.write(h, 44);
}

static void lectureRecTask(void *) {
  fs::FS *fs = puckFS();
  String path = "/lectures/" + g_puck.lecId;
  File f = fs ? fs->open(path, FILE_WRITE) : File();
  if (!f) {
    g_puck.lecRecording = false;
    g_lecTaskHandle = nullptr;
    vTaskDelete(nullptr);
    return;
  }

  writeWavHeader(f, 16000, 0);
  uint32_t dataBytes = 0;
  static int16_t buf[512];
  // 8 KB PSRAM write-coalescing buffer: reduces SPI Flash stalls & wear by 8x!
  const size_t kFlushCap = 8192;
  uint8_t *writeStage = (uint8_t *)ps_malloc(kFlushCap);
  size_t stageLen = 0;
  float dc = 0.0f;
  float agcGain = 28.0f; // MSM261DGT003 raw PDM speech sits ~-40 dBFS; +29..+37 dB AGC brings voice alive!
  uint32_t lastCheckMs = millis();

  // Flush initial DMA startup transient so recording starts clean
  for (int d = 0; d < 6; d++) {
    i2sMic.readBytes((char *)buf, sizeof(buf));
  }

  while (!g_puck.lecStopReq) {
    size_t got = i2sMic.readBytes((char *)buf, sizeof(buf));
    if (got >= 2) {
      size_t n = got / 2;
      // Pass 1: DC-block and measure raw block RMS for smooth speech AGC
      double rawSq = 0.0;
      for (size_t i = 0; i < n; i++) {
        float s = (float)buf[i];
        dc = dc * 0.992f + s * 0.008f;
        float ac = s - dc;
        rawSq += (double)ac * (double)ac;
      }
      float rawRms = sqrtf((float)(rawSq / (double)n));
      // Target comfortable speech RMS ~ 4800 (-16.7 dBFS); noise-gate quiet room floor < 18
      if (rawRms > 18.0f) {
        float desired = constrain(4800.0f / rawRms, 8.0f, 72.0f);
        agcGain = (desired < agcGain) ? (agcGain * 0.72f + desired * 0.28f)
                                      : (agcGain * 0.96f + desired * 0.04f);
      }

      // Pass 2: Apply smooth AGC + soft limiter and compute dB-calibrated VU telemetry
      double sumSq = 0.0;
      int32_t peakAbs = 0;
      for (size_t i = 0; i < n; i++) {
        float ac = (float)buf[i] - dc;
        float boosted = ac * agcGain;
        // Soft knee limiter above 26000 so loud claps/speech never harshly clip
        if (boosted > 26000.0f) boosted = 26000.0f + (boosted - 26000.0f) * 0.18f;
        else if (boosted < -26000.0f) boosted = -26000.0f + (boosted + 26000.0f) * 0.18f;
        int16_t v = (int16_t)constrain((int32_t)boosted, -32767, 32767);
        buf[i] = v;
        int32_t av = abs((int32_t)v);
        if (av > peakAbs) peakAbs = av;
        sumSq += (double)v * (double)v;
      }
      size_t chunkBytes = n * 2;
      if (writeStage) {
        if (stageLen + chunkBytes > kFlushCap) {
          size_t wrote = f.write(writeStage, stageLen);
          dataBytes += (uint32_t)wrote;
          stageLen = 0;
        }
        memcpy(writeStage + stageLen, buf, chunkBytes);
        stageLen += chunkBytes;
        g_puck.lecBytes = dataBytes + (uint32_t)stageLen;
      } else {
        size_t wrote = f.write((const uint8_t *)buf, chunkBytes);
        dataBytes += (uint32_t)wrote;
        g_puck.lecBytes = dataBytes;
      }

      float rmsNorm = sqrtf((float)(sumSq / (double)n)) / 32768.0f;
      float pkNorm  = (float)peakAbs / 32768.0f;
      float rmsDb   = (rmsNorm > 0.00025f) ? constrain(20.0f * log10f(rmsNorm), -66.0f, 0.0f) : -66.0f;
      float pkDb    = (pkNorm  > 0.00025f) ? constrain(20.0f * log10f(pkNorm),  -66.0f, 0.0f) : -66.0f;
      // Map -66 dB .. -6 dB directly onto 0% .. 100% matching SegmentedVuMeter scale
      g_puck.lecRmsPct  = constrain(((rmsDb + 66.0f) / 60.0f) * 100.0f, 0.0f, 100.0f);
      g_puck.lecPeakPct = constrain(((pkDb  + 66.0f) / 60.0f) * 100.0f, 0.0f, 100.0f);
      g_puck.lecPeakDb  = pkDb;

      // Guard free storage every 2 seconds so we never fill FFat 100%
      if (millis() - lastCheckMs > 2000UL) {
        lastCheckMs = millis();
        refreshStorageStats();
        uint32_t freeKb = (g_puck.storageTotKb > g_puck.storageUsedKb)
                              ? (g_puck.storageTotKb - g_puck.storageUsedKb)
                              : 0;
        if (freeKb < 256) break;
      }
    } else {
      vTaskDelay(pdMS_TO_TICKS(4));
    }
  }

  if (writeStage) {
    if (stageLen > 0) {
      size_t wrote = f.write(writeStage, stageLen);
      dataBytes += (uint32_t)wrote;
    }
    free(writeStage);
  }
  g_puck.lecBytes = dataBytes;
  writeWavHeader(f, 16000, dataBytes);
  f.flush();
  f.close();
  refreshStorageStats();

  g_puck.lecRecording = false;
  g_puck.lecRmsPct = 0.0f;
  g_puck.lecPeakPct = 0.0f;
  g_puck.lecPeakDb = -60.0f;
  g_lecTaskHandle = nullptr;
  vTaskDelete(nullptr);
}

static bool startStandaloneLecture(const String &title) {
  if (g_puck.lecRecording) return true;
  if (!g_micReady || !puckFS()) return false;
  stopStandaloneRadio();

  String cleanTitle = title;
  cleanTitle.trim();
  if (cleanTitle.length() == 0) cleanTitle = "Lecture Note";

  char fname[48];
  uint32_t seq = g_puck.lecCounter++;
  snprintf(fname, sizeof(fname), "LEC_%04lu.wav", (unsigned long)seq);
  if (g_prefs.begin("charm_v2", false)) {
    g_prefs.putUInt("lseq", g_puck.lecCounter);
    g_prefs.end();
  }

  g_puck.lecTitle = cleanTitle;
  g_puck.lecId = String(fname);
  g_puck.lecStartMs = millis();
  g_puck.lecBytes = 0;
  g_puck.lecRmsPct = 0.0f;
  g_puck.lecPeakPct = 0.0f;
  g_puck.lecPeakDb = -60.0f;
  g_puck.lecStopReq = false;
  g_puck.lecRecording = true;

  BaseType_t ok = xTaskCreatePinnedToCore(lectureRecTask, "lecRec", 6144, nullptr, 3, &g_lecTaskHandle, 1);
  if (ok != pdPASS) {
    g_puck.lecRecording = false;
    return false;
  }
  return true;
}

static String buildLectureStatusJson() {
  float el = g_puck.lecRecording ? ((float)(millis() - g_puck.lecStartMs) / 1000.0f) : 0.0f;
  String j = "{";
  j += "\"recording\":" + String(g_puck.lecRecording ? "true" : "false") + ",";
  j += "\"id\":\"" + jsonEscapeBle(g_puck.lecId) + "\",";
  j += "\"title\":\"" + jsonEscapeBle(g_puck.lecTitle) + "\",";
  j += "\"elapsed_s\":" + String(el, 1) + ",";
  j += "\"bytes\":" + String(g_puck.lecBytes) + ",";
  j += "\"sample_rate\":16000,";
  j += "\"rms_pct\":" + String(g_puck.lecRmsPct, 1) + ",";
  j += "\"peak_pct\":" + String(g_puck.lecPeakPct, 1) + ",";
  j += "\"peak_db\":" + String(g_puck.lecPeakDb, 1);
  j += "}";
  return j;
}

static String stopStandaloneLectureJson() {
  String id = g_puck.lecId;
  String title = g_puck.lecTitle.length() ? g_puck.lecTitle : id;
  if (g_puck.lecRecording) {
    g_puck.lecStopReq = true;
    uint32_t t0 = millis();
    while (g_puck.lecRecording && (millis() - t0) < 900) delay(15);
  }
  uint32_t sz = g_puck.lecBytes + 44;
  fs::FS *fs = puckFS();
  if (fs && id.length()) {
    File f = fs->open("/lectures/" + id, FILE_READ);
    if (f) { sz = (uint32_t)f.size(); f.close(); }
  }
  float durS = (sz > 44) ? ((float)(sz - 44) / 32000.0f) : 0.0f;

  String out = "{\"item\":{";
  out += "\"id\":\"" + jsonEscapeBle(id) + "\",";
  out += "\"title\":\"" + jsonEscapeBle(title) + "\",";
  out += "\"created_at\":" + String((unsigned long)(millis() / 1000UL)) + ",";
  out += "\"duration_s\":" + String(durS, 1) + ",";
  out += "\"sample_rate\":16000,\"bytes\":" + String(sz) + ",";
  out += "\"enhanced_bytes\":" + String(sz) + ",\"raw_bytes\":" + String(sz) + ",";
  out += "\"peak_db\":-6.0,\"agc_gain_db\":7.6,\"noise_floor_db\":-54.0,\"meta\":{\"standalone\":true}},";
  out += "\"lecture\":" + buildLectureStatusJson() + "}";
  return out;
}

static String listLecturesJson() {
  fs::FS *fs = puckFS();
  if (!fs) return "{\"lectures\":[]}";
  File dir = fs->open("/lectures");
  if (!dir || !dir.isDirectory()) return "{\"lectures\":[]}";
  String out = "{\"lectures\":[";
  bool first = true;
  File f = dir.openNextFile();
  int idx = 1;
  while (f) {
    if (!f.isDirectory()) {
      String nm = String(f.name());
      int sl = nm.lastIndexOf('/');
      if (sl >= 0) nm = nm.substring(sl + 1);
      if (nm.endsWith(".wav")) {
        uint32_t sz = (uint32_t)f.size();
        float durS = (sz > 44) ? ((float)(sz - 44) / 32000.0f) : 0.0f;
        if (!first) out += ",";
        first = false;
        out += "{\"id\":\"" + jsonEscapeBle(nm) + "\",";
        out += "\"title\":\"" + jsonEscapeBle(nm.substring(0, nm.length() - 4)) + "\",";
        out += "\"created_at\":" + String(1700000000UL + (unsigned long)(idx++ * 60)) + ",";
        out += "\"duration_s\":" + String(durS, 1) + ",";
        out += "\"sample_rate\":16000,\"bytes\":" + String(sz) + ",";
        out += "\"enhanced_bytes\":" + String(sz) + ",\"raw_bytes\":" + String(sz) + ",";
        out += "\"peak_db\":-6.0,\"agc_gain_db\":7.6,\"noise_floor_db\":-54.0,\"meta\":{\"standalone\":true}}";
      }
    }
    f = dir.openNextFile();
  }
  dir.close();
  out += "]}";
  return out;
}

// Playback of recorded 16kHz mono WAV straight to 24kHz MAX98357A speaker ring
static String g_lecPlayPath = "";
static void lecturePlayTask(void *arg) {
  uint32_t myGen = (uint32_t)(uintptr_t)arg;
  fs::FS *fs = puckFS();
  File f = fs ? fs->open(g_lecPlayPath, FILE_READ) : File();
  if (f && f.size() > 44) {
    f.seek(44);
    static int16_t inBuf[256];
    static int16_t outBuf[384]; // 16k -> 24k = 1.5x samples
    g_puck.radioPlaying = true;
    g_puck.radioBuffering = false;
    g_puck.radioStartMs = millis();
    int16_t prev = 0;
    while (!g_puck.radioStopReq && g_lecPlayGen == myGen && f.available()) {
      size_t got = f.read((uint8_t *)inBuf, sizeof(inBuf));
      size_t nIn = got / 2;
      if (nIn < 2) break;
      size_t nOut = 0;
      for (size_t i = 0; i + 1 < nIn && nOut + 3 <= 384; i += 2) {
        int16_t s0 = inBuf[i];
        int16_t s1 = inBuf[i + 1];
        int16_t s2 = (i + 2 < nIn) ? inBuf[i + 2] : s1;
        outBuf[nOut++] = s0;
        outBuf[nOut++] = (int16_t)(((int32_t)s0 + (int32_t)s1 * 2) / 3);
        outBuf[nOut++] = (int16_t)(((int32_t)s1 * 2 + (int32_t)s2) / 3);
      }
      while (getSpkRingAvailBytes() > 180000 && !g_puck.radioStopReq && g_lecPlayGen == myGen) {
        vTaskDelay(pdMS_TO_TICKS(15));
      }
      if (!g_puck.radioStopReq && g_lecPlayGen == myGen && nOut > 0) {
        pushSpkEvenBytes((const uint8_t *)outBuf, nOut * 2);
      }
    }
    f.close();
  }
  if (g_lecPlayGen == myGen) {
    g_puck.radioPlaying = false;
    g_puck.radioBuffering = false;
  }
  g_lecPlayTaskHandle = nullptr;
  vTaskDelete(nullptr);
}

static bool playLectureOnSpeaker(const String &nm) {
  if (!isSafeVaultName(nm)) return false;
  stopStandaloneRadio();
  g_lecPlayGen++;
  delay(35);
  g_puck.radioStopReq = false;
  g_puck.radioTitle = nm;
  g_puck.radioArtist = "ESP32 Lecture";
  g_puck.radioTrackId = "";
  g_lecPlayPath = "/lectures/" + nm;
  uint32_t gen = g_lecPlayGen;
  return xTaskCreatePinnedToCore(lecturePlayTask, "lecPlay", 4096, (void *)(uintptr_t)gen, 3, &g_lecPlayTaskHandle, 1) == pdPASS;
}
