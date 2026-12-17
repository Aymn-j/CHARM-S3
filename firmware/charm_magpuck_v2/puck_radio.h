#pragma once
/*
 * CHARM MagPuck v2.0 — Standalone ESP32-S3 HTTPS MP3 Radio & Offline File Player
 * Decodes live HTTPS MP3 streams (Makkah Live, Alafasy, Al-Dosari, Maher, SomaFM, etc.)
 * and local FFat/MicroSD MP3 files via single-header minimp3 straight into the 256KB
 * PSRAM speaker ring buffer (zero I2S driver conflict, 5.4s anti-stutter cushion!).
 */
#include <Arduino.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include "puck_state.h"

#define MINIMP3_ONLY_MP3
#define MINIMP3_NO_SIMD
#define MINIMP3_IMPLEMENTATION
#include "minimp3.h"

// Provided by charm_magpuck_v2.ino speaker engine
extern void pushSpkEvenBytes(const uint8_t *buf, size_t evenLen);
extern size_t getSpkRingAvailBytes();
extern void clearSpkRing();

struct RadioPreset {
  const char *id;
  const char *name;
  const char *cat;
  const char *sub;
  const char *url;
};

static const RadioPreset kRadioPresets[] = {
  {"makkah",   "Makkah Live Quran",     "quran", "24/7 Haramain Live",     "https://stream.radiojar.com/8s5u5tpdtwzuv"},
  {"tarateel", "Calm Tarateel Radio",   "quran", "Serene Recitations",     "https://backup.qurango.net/radio/tarateel"},
  {"alafasy",  "Mishary Alafasy 24/7",  "quran", "Murattal · Kuwait",      "https://backup.qurango.net/radio/mishary_alafasi"},
  {"dosari",   "Yasser Al-Dosari 24/7", "quran", "Masjid al-Haram",        "https://backup.qurango.net/radio/yasser_aldosari"},
  {"maher",    "Maher Al-Muaiqly 24/7", "quran", "Masjid al-Haram",        "https://backup.qurango.net/radio/maher"},
  {"basit",    "Abdul Basit 24/7",      "quran", "Egyptian Mujawwad",      "https://backup.qurango.net/radio/abdulbasit_abdulsamad_mojawwad"},
  {"qenglish", "Quran + English",       "quran", "Arabic & English",       "https://backup.qurango.net/radio/translation_quran_english_basit"},
  {"groove",   "SomaFM Groove Salad",   "lofi",  "Ambient Downtempo",      "https://ice2.somafm.com/groovesalad-128-mp3"},
  {"drone",    "SomaFM Drone Zone",     "lofi",  "Deep Focus Ambient",     "https://ice2.somafm.com/dronezone-128-mp3"},
  {"paradise", "Radio Paradise FM",     "fm",    "Global Eclectic FM",     "https://stream.radioparadise.com/mp3-128"},
};
static const size_t kRadioPresetCount = sizeof(kRadioPresets) / sizeof(kRadioPresets[0]);

static TaskHandle_t g_radioTaskHandle = nullptr;
static volatile uint32_t g_radioGen = 0;

// Fast lightweight 16-band visual envelope estimator for the Phone PWA canvas
static void updatePuckLiveBars(const int16_t *mono, size_t n) {
  if (!mono || n < 32) return;
  // Simple multi-scale energy (low/mid/hi spectral slope via 1st & 2nd difference)
  float eLow = 0.0f, eMid = 0.0f, eHi = 0.0f;
  float lp = 0.0f;
  int16_t prev = mono[0];
  int16_t prev2 = mono[0];
  size_t step = max((size_t)1, n / 128);
  size_t cnt = 0;
  for (size_t i = 2; i < n; i += step) {
    float s = (float)mono[i] * (1.0f / 32768.0f);
    lp = lp * 0.86f + s * 0.14f;
    float d1 = (float)(mono[i] - prev) * (1.0f / 32768.0f);
    float d2 = (float)(mono[i] - 2 * prev + prev2) * (1.0f / 32768.0f);
    eLow += lp * lp;
    eMid += d1 * d1;
    eHi  += d2 * d2;
    prev2 = prev;
    prev = mono[i];
    cnt++;
  }
  if (cnt == 0) return;
  float rLow = sqrtf(eLow / cnt) * 4.2f;
  float rMid = sqrtf(eMid / cnt) * 3.8f;
  float rHi  = sqrtf(eHi / cnt)  * 2.8f;

  static uint32_t ph = 0;
  ph++;
  for (int b = 0; b < 16; b++) {
    float u = (float)b / 15.0f;
    float wLow = max(0.0f, 1.0f - u * 1.8f);
    float wMid = max(0.0f, 1.0f - fabsf(u - 0.45f) * 2.1f);
    float wHi  = max(0.0f, (u - 0.35f) * 1.6f);
    float ripple = 0.82f + 0.18f * sinf((float)ph * 0.65f + b * 0.85f);
    float val = (rLow * wLow + rMid * wMid + rHi * wHi) * ripple;
    uint8_t target = (uint8_t)constrain((int)(powf(constrain(val, 0.0f, 1.0f), 0.78f) * 100.0f), 0, 100);
    uint8_t old = g_puck.liveBars[b];
    g_puck.liveBars[b] = (target >= old) ? (uint8_t)((old + target * 2) / 3) : (uint8_t)((old * 3 + target) / 4);
  }
}

// Resample decoded PCM/MP3 frame (stereo or mono, any Hz) -> 24000 Hz mono int16 and push to PSRAM ring
static void pushDecodedMp3ToRing(
    const int16_t *pcm, int samplesPerCh, int channels, int srcHz,
    float &fracPos, int16_t &prevMono, int16_t *outBuf, size_t outCap) {
  if (samplesPerCh <= 0 || srcHz < 8000 || channels < 1) return;

  // Ultra-fast 1:1 zero-math path for 24 kHz mono WAV streams (iPhone / Voice Notes)
  if (channels == 1 && srcHz == 24000) {
    updatePuckLiveBars(pcm, (size_t)samplesPerCh);
    while (getSpkRingAvailBytes() > 184320 && !g_puck.radioStopReq) {
      vTaskDelay(pdMS_TO_TICKS(12));
    }
    if (!g_puck.radioStopReq) {
      pushSpkEvenBytes((const uint8_t *)pcm, (size_t)samplesPerCh * 2);
    }
    prevMono = pcm[samplesPerCh - 1];
    fracPos = 0.0f;
    return;
  }

  const float step = (float)srcHz / 24000.0f;
  size_t outN = 0;

  auto getMono = [&](int idx) -> int16_t {
    if (idx < 0) return prevMono;
    if (idx >= samplesPerCh) idx = samplesPerCh - 1;
    if (channels == 1) return pcm[idx];
    return (int16_t)(((int32_t)pcm[idx * 2] + (int32_t)pcm[idx * 2 + 1]) >> 1);
  };

  while (fracPos < (float)samplesPerCh && outN < outCap) {
    int i0 = (int)floorf(fracPos);
    float t = fracPos - (float)i0;
    int16_t s0 = getMono(i0);
    int16_t s1 = getMono(i0 + 1);
    int32_t v = (int32_t)((1.0f - t) * (float)s0 + t * (float)s1);
    outBuf[outN++] = (int16_t)constrain(v, -32768, 32767);
    fracPos += step;
  }
  fracPos -= (float)samplesPerCh;
  prevMono = getMono(samplesPerCh - 1);

  if (outN > 0) {
    updatePuckLiveBars(outBuf, outN);
    // Backpressure: keep ~180KB (~3.75s) cushion in the 256KB ring without overflowing
    while (getSpkRingAvailBytes() > 184320 && !g_puck.radioStopReq) {
      vTaskDelay(pdMS_TO_TICKS(12));
    }
    if (!g_puck.radioStopReq) {
      pushSpkEvenBytes((const uint8_t *)outBuf, outN * 2);
    }
  }
}

static void stopStandaloneRadio() {
  g_puck.radioStopReq = true;
  g_radioGen++;
  g_puck.radioPlaying = false;
  g_puck.radioBuffering = false;
  g_puck.radioTrackId = "";
  g_puck.radioArtist = "";
  memset(g_puck.liveBars, 0, sizeof(g_puck.liveBars));
  clearSpkRing();
}

static void radioClientTask(void *arg) {
  uint32_t myGen = (uint32_t)(uintptr_t)arg;
  String url = g_puck.radioUrl;

  mp3dec_t *dec = (mp3dec_t *)ps_malloc(sizeof(mp3dec_t));
  const size_t kInCap = 32768; // 32 KB PSRAM input cushion + rdPos window (15x less PSRAM memmove!)
  uint8_t *inBuf = (uint8_t *)ps_malloc(kInCap);
  int16_t *pcmBuf = (int16_t *)ps_malloc(MINIMP3_MAX_SAMPLES_PER_FRAME * sizeof(int16_t));
  int16_t *resampBuf = (int16_t *)ps_malloc(2400 * sizeof(int16_t));

  if (!dec || !inBuf || !pcmBuf || !resampBuf) {
    g_puck.radioError = "PSRAM alloc failed";
    g_puck.radioPlaying = false;
    g_puck.radioBuffering = false;
    if (dec) free(dec);
    if (inBuf) free(inBuf);
    if (pcmBuf) free(pcmBuf);
    if (resampBuf) free(resampBuf);
    g_radioTaskHandle = nullptr;
    vTaskDelete(nullptr);
    return;
  }

  mp3dec_init(dec);
  float fracPos = 0.0f;
  int16_t prevMono = 0;

  // Mode A: Local Offline MP3 from FFat / MicroSD ("file:///audio/xxx.mp3")
  if (url.startsWith("file://")) {
    String path = url.substring(7);
    fs::FS *fs = puckFS();
    File f = fs ? fs->open(path, FILE_READ) : File();
    if (!f) {
      g_puck.radioError = "File not found";
    } else {
      g_puck.radioBuffering = false;
      g_puck.radioStartMs = millis();
      size_t rdPos = 0, wrPos = 0;
      mp3dec_frame_info_t info = {};
      while (!g_puck.radioStopReq && g_radioGen == myGen) {
        size_t availBytes = wrPos - rdPos;
        if (rdPos > 0 && (rdPos >= 8192 || kInCap - wrPos < 4096)) {
          if (availBytes > 0) memmove(inBuf, inBuf + rdPos, availBytes);
          rdPos = 0;
          wrPos = availBytes;
        }
        if (kInCap - wrPos >= 4096 && f.available()) {
          size_t got = f.read(inBuf + wrPos, kInCap - wrPos);
          wrPos += got;
          availBytes = wrPos - rdPos;
        }
        if (availBytes < 64) break;
        int samples = mp3dec_decode_frame(dec, inBuf + rdPos, (int)availBytes, pcmBuf, &info);
        if (info.frame_bytes > 0 && (size_t)info.frame_bytes <= availBytes) {
          rdPos += (size_t)info.frame_bytes;
        } else if (availBytes > 1024) {
          rdPos += 256;
        } else {
          break;
        }
        if (samples > 0 && info.hz >= 8000) {
          pushDecodedMp3ToRing(pcmBuf, samples, info.channels, info.hz, fracPos, prevMono, resampBuf, 2400);
        } else {
          vTaskDelay(pdMS_TO_TICKS(2));
        }
      }
      f.close();
    }
  } else {
    // Mode B: Live HTTPS / HTTP 24/7 Internet Radio OR Local iPhone LAN Stream
    int retries = 0;
    while (!g_puck.radioStopReq && g_radioGen == myGen && retries <= 4) {
      bool isLanUrl = url.startsWith("http://192.168.") || url.startsWith("http://10.") || url.startsWith("http://172.");
      if (!isLanUrl && WiFi.status() != WL_CONNECTED) {
        g_puck.radioError = "Connect MagPuck to Wi-Fi / Hotspot for online radio";
        break;
      }
      if (isLanUrl && WiFi.status() != WL_CONNECTED && !g_puck.wifiApActive) {
        g_puck.radioError = "Wi-Fi offline";
        break;
      }
      g_puck.radioBuffering = true;

      // Allocate WiFiClientSecure ONLY for HTTPS (saves stack + internal DRAM on LAN HTTP streams!)
      bool isHttps = url.startsWith("https://");
      WiFiClientSecure *tlsClient = isHttps ? new WiFiClientSecure() : nullptr;
      WiFiClient plainClient;
      HTTPClient http;
      http.setFollowRedirects(HTTPC_FORCE_FOLLOW_REDIRECTS);
      http.setRedirectLimit(5);
      http.setConnectTimeout(isLanUrl ? 4500 : 9000);
      http.setTimeout(isLanUrl ? 8000 : 9000);
      http.setUserAgent("CHARM-MagPuck/2.3");

      bool began = false;
      if (isHttps && tlsClient) {
        tlsClient->setInsecure();
        tlsClient->setTimeout(9);
        began = http.begin(*tlsClient, url);
      } else {
        plainClient.setNoDelay(true);
        plainClient.setTimeout(isLanUrl ? 8 : 9);
        began = http.begin(plainClient, url);
      }

      if (!began) {
        g_puck.radioError = "Bad audio stream URL";
        if (tlsClient) delete tlsClient;
        break;
      }

      int code = http.GET();
      if (code != HTTP_CODE_OK) {
        g_puck.radioError = "HTTP " + String(code);
        http.end();
        if (tlsClient) delete tlsClient;
        if (isLanUrl) break;
        retries++;
        vTaskDelay(pdMS_TO_TICKS(1200));
        continue;
      }

      WiFiClient *stream = http.getStreamPtr();
      g_puck.radioError = "";
      g_puck.radioBuffering = false;
      if (g_puck.radioStartMs == 0) g_puck.radioStartMs = millis();
      retries = 0;
      mp3dec_init(dec);
      fracPos = 0.0f;
      prevMono = 0;

      size_t rdPos = 0, wrPos = 0;
      uint32_t lastRxMs = millis();
      mp3dec_frame_info_t info = {};
      bool headerChecked = false;
      bool isWavStream = false;
      int wavCh = 1;
      int wavHz = 24000;
      size_t id3SkipRemain = 0;

      while (!g_puck.radioStopReq && g_radioGen == myGen) {
        size_t availBytes = wrPos - rdPos;
        if (rdPos > 0 && (rdPos >= 8192 || kInCap - wrPos < 2048)) {
          if (availBytes > 0) memmove(inBuf, inBuf + rdPos, availBytes);
          rdPos = 0;
          wrPos = availBytes;
        }

        int sockAvail = stream->available();
        if (sockAvail > 0 && wrPos < kInCap - 512) {
          size_t want = min((size_t)sockAvail, kInCap - wrPos);
          int got = stream->readBytes(inBuf + wrPos, want);
          if (got > 0) {
            wrPos += (size_t)got;
            availBytes = wrPos - rdPos;
            lastRxMs = millis();
          }
        } else if (sockAvail <= 0 && !stream->connected()) {
          if (availBytes < 64) break;
        } else if (millis() - lastRxMs > (isLanUrl ? 7000UL : 10000UL)) {
          break;
        }

        // Skip embedded ID3v2 album cover tags cleanly so minimp3 NEVER clicks on JPEG art bytes!
        if (id3SkipRemain > 0) {
          size_t drop = min(id3SkipRemain, availBytes);
          rdPos += drop;
          id3SkipRemain -= drop;
          if (id3SkipRemain > 0) {
            if (!stream->connected()) break;
            vTaskDelay(pdMS_TO_TICKS(2));
            continue;
          }
          availBytes = wrPos - rdPos;
        }

        // Auto-detect uncompressed WAV (RIFF....WAVE) OR ID3v2-tagged MP3 streams
        if (!headerChecked && availBytes >= 44) {
          headerChecked = true;
          const uint8_t *hp = inBuf + rdPos;
          if (memcmp(hp, "ID3", 3) == 0 && (hp[6] & 0x80) == 0 && (hp[7] & 0x80) == 0 &&
              (hp[8] & 0x80) == 0 && (hp[9] & 0x80) == 0) {
            uint32_t tagSz = ((uint32_t)hp[6] << 21) | ((uint32_t)hp[7] << 14) |
                             ((uint32_t)hp[8] << 7) | (uint32_t)hp[9];
            size_t totalSkip = (size_t)tagSz + 10 + ((hp[5] & 0x10) ? 10 : 0);
            if (totalSkip < 2097152) {
              size_t dropNow = min(totalSkip, availBytes);
              rdPos += dropNow;
              id3SkipRemain = totalSkip - dropNow;
              continue;
            }
          }
          if (memcmp(hp, "RIFF", 4) == 0 && memcmp(hp + 8, "WAVE", 4) == 0) {
            isWavStream = true;
            size_t pos = 12;
            size_t dataOffset = 44;
            while (pos + 8 <= availBytes) {
              uint32_t csz = (uint32_t)hp[pos + 4] | ((uint32_t)hp[pos + 5] << 8) |
                             ((uint32_t)hp[pos + 6] << 16) | ((uint32_t)hp[pos + 7] << 24);
              if (memcmp(hp + pos, "fmt ", 4) == 0 && pos + 24 <= availBytes) {
                wavCh = (int)((uint16_t)hp[pos + 10] | ((uint16_t)hp[pos + 11] << 8));
                wavHz = (int)((uint32_t)hp[pos + 12] | ((uint32_t)hp[pos + 13] << 8) |
                              ((uint32_t)hp[pos + 14] << 16) | ((uint32_t)hp[pos + 15] << 24));
                if (wavCh < 1 || wavCh > 2) wavCh = 1;
                if (wavHz < 8000 || wavHz > 48000) wavHz = 24000;
              } else if (memcmp(hp + pos, "data", 4) == 0) {
                dataOffset = pos + 8;
                break;
              }
              pos += 8 + csz + (csz & 1);
            }
            rdPos += min(dataOffset, availBytes);
            availBytes = wrPos - rdPos;
          }
        }

        if (isWavStream) {
          size_t frameBytes = (size_t)wavCh * 2;
          size_t minChunk = stream->connected() ? 1024 : frameBytes;
          if (availBytes >= minChunk) {
            size_t take = min(availBytes, (size_t)2048);
            take = (take / frameBytes) * frameBytes;
            if (take >= frameBytes) {
              int samplesPerCh = (int)(take / frameBytes);
              pushDecodedMp3ToRing((const int16_t *)(inBuf + rdPos), samplesPerCh, wavCh, wavHz, fracPos, prevMono, resampBuf, 2400);
              rdPos += take;
            }
          } else if (!stream->connected()) {
            break;
          } else {
            vTaskDelay(pdMS_TO_TICKS(3));
          }
          continue;
        }

        size_t minMp3 = stream->connected() ? 2048 : 64;
        if (availBytes >= minMp3) {
          int samples = mp3dec_decode_frame(dec, inBuf + rdPos, (int)availBytes, pcmBuf, &info);
          if (info.frame_bytes > 0 && (size_t)info.frame_bytes <= availBytes) {
            rdPos += (size_t)info.frame_bytes;
          } else if (availBytes > 128) {
            rdPos += min(availBytes, (size_t)128);
          } else {
            break;
          }
          if (samples > 0 && info.hz >= 8000) {
            pushDecodedMp3ToRing(pcmBuf, samples, info.channels, info.hz, fracPos, prevMono, resampBuf, 2400);
          }
        } else if (!stream->connected()) {
          break;
        } else {
          vTaskDelay(pdMS_TO_TICKS(5));
        }
      }
      http.end();
      if (tlsClient) delete tlsClient;
      // Do not loop finite LAN songs/lectures after clean EOF
      if (isLanUrl) break;
      if (!g_puck.radioStopReq && g_radioGen == myGen) {
        retries++;
        vTaskDelay(pdMS_TO_TICKS(800));
      }
    }
  }

  // Wait for the PSRAM speaker ring to finish draining the tail so UI status matches real audio end!
  while (!g_puck.radioStopReq && g_radioGen == myGen && getSpkRingAvailBytes() > 512) {
    vTaskDelay(pdMS_TO_TICKS(40));
  }

  free(dec);
  free(inBuf);
  free(pcmBuf);
  free(resampBuf);
  if (g_radioGen == myGen) {
    g_puck.radioPlaying = false;
    g_puck.radioBuffering = false;
    memset(g_puck.liveBars, 0, sizeof(g_puck.liveBars));
  }
  g_radioTaskHandle = nullptr;
  vTaskDelete(nullptr);
}

static bool startStandaloneRadio(const String &url, const String &title,
                                 const String &trackId = "", const String &artist = "") {
  stopStandaloneRadio();
  delay(40);
  if (!url.startsWith("http://") && !url.startsWith("https://") && !url.startsWith("file://")) {
    g_puck.radioError = "Invalid URL";
    return false;
  }
  g_puck.radioStopReq = false;
  g_puck.radioUrl = url;
  g_puck.radioTitle = title.length() ? title : String("Live Radio");
  g_puck.radioTrackId = trackId;
  g_puck.radioArtist = artist;
  g_puck.radioError = "";
  g_puck.radioPlaying = true;
  g_puck.radioBuffering = true;
  g_puck.radioStartMs = 0;
  uint32_t gen = ++g_radioGen;

  // 16 KB stack: minimp3's L3_decode + HTTPClient needs ~9-11 KB peak stack;
  // 8 KB overflowed the stack canary on MP3 streams (causing reboot static + boot chime)!
  BaseType_t ok = xTaskCreatePinnedToCore(
      radioClientTask, "puckRadio", 16384, (void *)(uintptr_t)gen, 3, &g_radioTaskHandle, 1);
  if (ok != pdPASS) {
    g_puck.radioPlaying = false;
    g_puck.radioBuffering = false;
    g_puck.radioError = "Task create failed";
    return false;
  }
  return true;
}

static String radioPresetsJson() {
  String out = "[";
  for (size_t i = 0; i < kRadioPresetCount; i++) {
    if (i > 0) out += ",";
    out += "{\"id\":\"" + String(kRadioPresets[i].id) +
           "\",\"name\":\"" + String(kRadioPresets[i].name) +
           "\",\"cat\":\"" + String(kRadioPresets[i].cat) +
           "\",\"sub\":\"" + String(kRadioPresets[i].sub) +
           "\",\"url\":\"" + String(kRadioPresets[i].url) + "\"}";
  }
  out += "]";
  return out;
}
