#pragma once
/*
 * CHARM MagPuck v2.5 — Two-Way Real-Time Wi-Fi Telecom / Doorbell Intercom Engine
 *  - Downlink (ESP32 PDM Mic -> iPhone/Web): Port 82 `GET /mic_stream` (16 kHz 16-bit mono
 *    streaming WAV with DC-block + speech AGC + soft limiter + zero-echo half-duplex ducking).
 *  - Uplink (iPhone/Web Mic -> ESP32 MAX98357A Speaker): Port 80 `POST /api/intercom/tx`
 *    (raw 24 kHz 16-bit mono PCM pushed straight into Core 0 speaker ring at 32 ms low latency).
 *  - Physical Call Button: 1-press (when Doorbell Mode ON) OR Double-Tap anytime chimes the puck
 *    and sends an instant incoming-call alert to iPhone & Apple Watch!
 */
#include <Arduino.h>
#include <ESP_I2S.h>
#include <math.h>
#include <lwip/sockets.h>
#include "esp_http_server.h"
#include "puck_state.h"

extern I2SClass i2sMic;
extern bool g_micReady;
extern bool g_spkReady;
extern volatile bool g_spkApplyHwVol;
extern void pushSpkEvenBytes(const uint8_t *buf, size_t evenLen);
extern void clearSpkRing();

static httpd_handle_t g_audioHttpd = nullptr;
static volatile bool g_intercomClientOpen = false;
static uint32_t g_lastIntercomChimeMs = 0;

// Pleasant two-tone doorbell / call chime (E5 -> C5) routed through Core 0 speaker ring
static void playIntercomRingChime() {
  if (!g_spkReady) return;
  stopStandaloneRadio();
  g_spkApplyHwVol = true;
  static int16_t chimeChunk[240]; // 10 ms at 24 kHz
  const float freqs[2] = {659.25f, 523.25f};
  for (int note = 0; note < 2; note++) {
    int totalSamples = (note == 0) ? 4800 : 7200; // 200ms then 300ms
    for (int pos = 0; pos < totalSamples; pos += 240) {
      int n = min(240, totalSamples - pos);
      for (int i = 0; i < n; i++) {
        float t = (float)(pos + i) / 24000.0f;
        float env = expf(-t * (note == 0 ? 9.0f : 6.5f)) * min(1.0f, t * 80.0f);
        float s = (sinf(2.0f * 3.1415926f * freqs[note] * t) * 0.72f +
                   sinf(4.0f * 3.1415926f * freqs[note] * t) * 0.18f) * env;
        chimeChunk[i] = (int16_t)constrain((int32_t)(s * 22000.0f), -32000, 32000);
      }
      pushSpkEvenBytes((const uint8_t *)chimeChunk, (size_t)n * 2);
    }
  }
}

static void triggerIntercomRing() {
  uint32_t now = millis();
  g_puck.intercomActive = true;
  g_puck.intercomRinging = true;
  g_puck.intercomRingSeq++;
  g_puck.intercomRingMs = now;
  g_lastIntercomChimeMs = now;
  g_puck.intercomTxUntilMs = now + 650UL; // Don't echo the chime itself back to mic
  playIntercomRingChime();
}

#ifndef STATUS_LED_PIN
#define STATUS_LED_PIN 3
#endif

// Replays doorbell chime every 2.6s continuously until answered, declined, or 30s timeout!
static void pollIntercomRingChime() {
  if (!g_puck.intercomRinging) return;
  if (g_intercomClientOpen) {
    g_puck.intercomRinging = false;
    return;
  }
  uint32_t now = millis();
  if (now - g_puck.intercomRingMs > 30000UL) {
    g_puck.intercomRinging = false;
    g_puck.intercomActive = false;
    digitalWrite(STATUS_LED_PIN, LOW);
    return;
  }
  if (now - g_lastIntercomChimeMs >= 2600UL) {
    g_lastIntercomChimeMs = now;
    g_puck.intercomTxUntilMs = now + 650UL;
    digitalWrite(STATUS_LED_PIN, HIGH);
    playIntercomRingChime();
    delay(45);
    digitalWrite(STATUS_LED_PIN, LOW);
  }
}

static void stopIntercomSession() {
  g_puck.intercomActive = false;
  g_puck.intercomRinging = false;
  g_puck.intercomTxUntilMs = 0;
  g_puck.intercomMicLevel = 0;
  clearSpkRing();
}

static String buildIntercomStatusJson() {
  // Auto-clear ringing badge after 35s if nobody answered
  if (g_puck.intercomRinging && (millis() - g_puck.intercomRingMs > 35000UL)) {
    g_puck.intercomRinging = false;
    if (!g_intercomClientOpen) g_puck.intercomActive = false;
  }
  String j = "{";
  j += "\"active\":" + String((g_puck.intercomActive || g_intercomClientOpen) ? "true" : "false") + ",";
  j += "\"ringing\":" + String(g_puck.intercomRinging ? "true" : "false") + ",";
  j += "\"ring_seq\":" + String((unsigned long)g_puck.intercomRingSeq) + ",";
  j += "\"talking\":" + String((millis() < g_puck.intercomTxUntilMs) ? "true" : "false") + ",";
  j += "\"mic_level\":" + String((int)g_puck.intercomMicLevel) + ",";
  j += "\"button_mode\":" + String(g_puck.intercomButtonMode ? "true" : "false") + ",";
  j += "\"stream_port\":82";
  j += "}";
  return j;
}

// Port 82 Dedicated Real-Time 16 kHz Mono WAV Mic Stream (`GET /mic_stream`)
static esp_err_t hIntercomMicStream(httpd_req_t *req) {
  if (!g_micReady) {
    httpd_resp_send_500(req);
    return ESP_FAIL;
  }
  int sockfd = httpd_req_to_sockfd(req);
  if (sockfd >= 0) {
    int one = 1;
    setsockopt(sockfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  }
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  httpd_resp_set_type(req, "audio/wav");

  // Streaming canonical 44-byte WAV header (16 kHz 16-bit mono, indefinite length)
  uint8_t wavHdr[44];
  uint32_t maxData = 0x7FFFFF00UL;
  uint32_t maxChunk = maxData + 36UL;
  uint32_t sr = 16000UL, br = 32000UL, sub1 = 16UL;
  uint16_t afmt = 1, ch = 1, bal = 2, bps = 16;
  memcpy(wavHdr + 0,  "RIFF", 4); memcpy(wavHdr + 4,  &maxChunk, 4);
  memcpy(wavHdr + 8,  "WAVE", 4); memcpy(wavHdr + 12, "fmt ", 4);
  memcpy(wavHdr + 16, &sub1,  4); memcpy(wavHdr + 20, &afmt, 2);
  memcpy(wavHdr + 22, &ch,    2); memcpy(wavHdr + 24, &sr,   4);
  memcpy(wavHdr + 28, &br,    4); memcpy(wavHdr + 32, &bal,  2);
  memcpy(wavHdr + 34, &bps,   2); memcpy(wavHdr + 36, "data", 4);
  memcpy(wavHdr + 40, &maxData, 4);

  if (httpd_resp_send_chunk(req, (const char *)wavHdr, 44) != ESP_OK) {
    return ESP_FAIL;
  }

  g_intercomClientOpen = true;
  g_puck.intercomActive = true;
  g_puck.intercomRinging = false;

  int16_t pcm[320]; // 20 ms at 16 kHz
  float dc = 0.0f;
  float hpfPrevIn = 0.0f;
  float hpfPrevOut = 0.0f;
  float agcGain = 32.0f;
  float gateEnv = 0.14f;
  float noiseFloor = 18.0f;
  int holdFrames = 0;

  // Flush stale DMA mic bytes
  for (int d = 0; d < 4; d++) {
    i2sMic.readBytes((char *)pcm, sizeof(pcm));
  }

  esp_err_t res = ESP_OK;
  while (res == ESP_OK && g_puck.intercomActive && !g_puck.lecRecording) {
    size_t got = i2sMic.readBytes((char *)pcm, sizeof(pcm));
    if (got < 64) {
      vTaskDelay(pdMS_TO_TICKS(2));
      continue;
    }
    size_t n = got / 2;
    bool txDuck = (millis() < g_puck.intercomTxUntilMs);
    if (txDuck) {
      // Half-duplex echo suppression: send clean silence while ESP32 speaker plays user's voice
      memset(pcm, 0, n * 2);
      gateEnv = 0.0f;
      holdFrames = 0;
      g_puck.intercomMicLevel = 0;
    } else {
      double rawSq = 0.0;
      static float hpBuf[320];
      for (size_t i = 0; i < n; i++) {
        float s = (float)pcm[i];
        dc = dc * 0.990f + s * 0.010f;
        float ac = s - dc;
        // 150 Hz 1-pole High-Pass Filter at 16 kHz (alpha = 0.943): strips 50/60/100 Hz RF & power buzz!
        float hp = 0.943f * (hpfPrevOut + ac - hpfPrevIn);
        hpfPrevIn = ac;
        hpfPrevOut = hp;
        hpBuf[i] = hp;
        rawSq += (double)hp * (double)hp;
      }
      float rawRms = sqrtf((float)(rawSq / (double)n));
      // Adaptive noise floor so distant speech is caught WITHOUT amplifying idle room hum!
      if (rawRms < noiseFloor * 1.6f) {
        noiseFloor = noiseFloor * 0.96f + rawRms * 0.04f;
      } else {
        noiseFloor = noiseFloor * 0.997f + rawRms * 0.003f;
      }
      noiseFloor = constrain(noiseFloor, 6.0f, 80.0f);
      float openThresh = max(20.0f, noiseFloor * 2.1f);
      float closeThresh = max(12.0f, noiseFloor * 1.35f);

      float targetGate;
      if (rawRms >= openThresh) {
        targetGate = 1.0f;
        holdFrames = 12; // ~240 ms hold prevents choppy word endings at distance!
      } else if (holdFrames > 0) {
        holdFrames--;
        targetGate = 1.0f;
      } else if (rawRms > closeThresh) {
        targetGate = 0.14f + 0.86f * ((rawRms - closeThresh) / max(1.0f, openThresh - closeThresh));
      } else {
        targetGate = 0.12f; // Gentle expander floor (no dead silent gating)
      }

      if (rawRms > closeThresh) {
        // Long-range AGC targeting fuller 7200 RMS (up to 56x gain for far-field voices!)
        float desired = constrain(7200.0f / max(rawRms, 10.0f), 10.0f, 56.0f);
        agcGain = (desired < agcGain) ? (agcGain * 0.72f + desired * 0.28f)
                                      : (agcGain * 0.95f + desired * 0.05f);
      }
      double outSq = 0.0;
      for (size_t i = 0; i < n; i++) {
        gateEnv = (targetGate > gateEnv) ? (gateEnv * 0.88f + targetGate * 0.12f)
                                         : (gateEnv * 0.9993f + targetGate * 0.0007f);
        float boosted = hpBuf[i] * agcGain * gateEnv;
        if (boosted > 24000.0f) boosted = 24000.0f + (boosted - 24000.0f) * 0.20f;
        else if (boosted < -24000.0f) boosted = -24000.0f + (boosted + 24000.0f) * 0.20f;
        int16_t v = (int16_t)constrain((int32_t)boosted, -32767, 32767);
        pcm[i] = v;
        outSq += (double)v * (double)v;
      }
      float rmsNorm = sqrtf((float)(outSq / (double)n)) / 32768.0f;
      float db = (rmsNorm > 0.0005f) ? constrain(20.0f * log10f(rmsNorm), -60.0f, 0.0f) : -60.0f;
      g_puck.intercomMicLevel = (uint8_t)constrain((int)(((db + 60.0f) / 54.0f) * 100.0f), 0, 100);
    }
    res = httpd_resp_send_chunk(req, (const char *)pcm, n * 2);
  }

  g_intercomClientOpen = false;
  g_puck.intercomMicLevel = 0;
  return res;
}

static void startIntercomAudioServer() {
  if (g_audioHttpd) return;
  httpd_config_t acfg = HTTPD_DEFAULT_CONFIG();
  acfg.server_port = 82;
  acfg.ctrl_port = 32770;
  acfg.max_uri_handlers = 4;
  acfg.stack_size = 6144;
  acfg.core_id = 1;
  acfg.lru_purge_enable = true;
  if (httpd_start(&g_audioHttpd, &acfg) == ESP_OK) {
    const httpd_uri_t micUri = {"/mic_stream", HTTP_GET, hIntercomMicStream, nullptr};
    httpd_register_uri_handler(g_audioHttpd, &micUri);
  }
}

static void stopIntercomAudioServer() {
  if (g_audioHttpd) {
    httpd_stop(g_audioHttpd);
    g_audioHttpd = nullptr;
  }
}
