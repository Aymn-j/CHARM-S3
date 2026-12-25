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
static TaskHandle_t g_intercomTxTcpTask = nullptr;

// FW6: Standard Intel/DVI IMA-ADPCM 4:1 codec (bit-exact match with iOS IntercomAudioEngine)
static const int8_t IMA_INDEX_TABLE[16] = {
  -1, -1, -1, -1, 2, 4, 6, 8,
  -1, -1, -1, -1, 2, 4, 6, 8
};
static const uint16_t IMA_STEP_TABLE[89] = {
  7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
  34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
  157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
  598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878,
  2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
  6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
  18500, 20350, 22385, 24623, 27086, 29794, 32767
};

struct ImaAdpcmState {
  int32_t pred = 0;
  int32_t index = 0;
};

static inline uint8_t imaEncodeNibble(int16_t sample, ImaAdpcmState &st) {
  int32_t step = IMA_STEP_TABLE[st.index];
  int32_t diff = (int32_t)sample - st.pred;
  uint8_t nib = 0;
  if (diff < 0) { nib = 8; diff = -diff; }
  int32_t vpdiff = step >> 3;
  if (diff >= step) { nib |= 4; diff -= step; vpdiff += step; }
  step >>= 1;
  if (diff >= step) { nib |= 2; diff -= step; vpdiff += step; }
  step >>= 1;
  if (diff >= step) { nib |= 1; vpdiff += step; }
  st.pred += (nib & 8) ? -vpdiff : vpdiff;
  if (st.pred > 32767) st.pred = 32767;
  else if (st.pred < -32768) st.pred = -32768;
  st.index += IMA_INDEX_TABLE[nib & 15];
  if (st.index < 0) st.index = 0;
  else if (st.index > 88) st.index = 88;
  return nib & 0x0F;
}

static inline int16_t imaDecodeNibble(uint8_t nib, ImaAdpcmState &st) {
  int32_t step = IMA_STEP_TABLE[st.index];
  int32_t vpdiff = step >> 3;
  if (nib & 4) vpdiff += step;
  if (nib & 2) vpdiff += (step >> 1);
  if (nib & 1) vpdiff += (step >> 2);
  st.pred += (nib & 8) ? -vpdiff : vpdiff;
  if (st.pred > 32767) st.pred = 32767;
  else if (st.pred < -32768) st.pred = -32768;
  st.index += IMA_INDEX_TABLE[nib & 15];
  if (st.index < 0) st.index = 0;
  else if (st.index > 88) st.index = 88;
  return (int16_t)st.pred;
}

// Encodes `nSamples` (even) into [i16 pred][u8 idx][u8 0][nSamples/2 ADPCM bytes]
static size_t imaEncodeBlock(const int16_t *pcm, size_t nSamples, uint8_t *out, ImaAdpcmState &st) {
  int16_t p0 = (int16_t)constrain(st.pred, -32768, 32767);
  out[0] = (uint8_t)(p0 & 0xFF);
  out[1] = (uint8_t)((p0 >> 8) & 0xFF);
  out[2] = (uint8_t)constrain(st.index, 0, 88);
  out[3] = 0;
  size_t pairs = nSamples / 2;
  for (size_t i = 0; i < pairs; i++) {
    uint8_t lo = imaEncodeNibble(pcm[i * 2], st);
    uint8_t hi = imaEncodeNibble(pcm[i * 2 + 1], st);
    out[4 + i] = lo | (uint8_t)(hi << 4);
  }
  return 4 + pairs;
}

static size_t imaDecodeBlock(const uint8_t *in, size_t inLen, int16_t *pcmOut, size_t maxSamples) {
  if (inLen < 5) return 0;
  ImaAdpcmState st;
  st.pred = (int16_t)((uint16_t)in[0] | ((uint16_t)in[1] << 8));
  st.index = constrain((int)in[2], 0, 88);
  size_t nBytes = inLen - 4;
  size_t outIdx = 0;
  for (size_t i = 0; i < nBytes && (outIdx + 2) <= maxSamples; i++) {
    uint8_t b = in[4 + i];
    pcmOut[outIdx++] = imaDecodeNibble(b & 0x0F, st);
    pcmOut[outIdx++] = imaDecodeNibble((b >> 4) & 0x0F, st);
  }
  return outIdx;
}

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

extern void pushSseEvent(const char *evName, const char *jsonPayload);
extern void flashStatusLedNonBlocking(uint16_t ms);

static void triggerIntercomRing() {
  uint32_t now = millis();
  g_puck.intercomActive = true;
  g_puck.intercomRinging = true;
  g_puck.intercomRingSeq++;
  g_puck.intercomRingMs = now;
  g_lastIntercomChimeMs = now;
  g_puck.intercomTxUntilMs = now + 650UL; // Don't echo the chime itself back to mic
  playIntercomRingChime();
  char ev[96];
  snprintf(ev, sizeof(ev), "{\"ring_seq\":%lu,\"ringing\":true,\"active\":true}", (unsigned long)g_puck.intercomRingSeq);
  pushSseEvent("doorbell", ev);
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
    flashStatusLedNonBlocking(50);
    playIntercomRingChime();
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
  j += "\"stream_port\":82,";
  j += "\"tx_port\":83,";
  j += "\"adpcm\":true";
  j += "}";
  return j;
}

// Shared DSP processor for both /mic_stream (WAV) and /mic_adpcm (4:1 ADPCM)
static void processIntercomMicChunk(int16_t *pcm, size_t n, float &dc, float &hpfPrevIn, float &hpfPrevOut,
                                    float &agcGain, float &gateEnv, float &noiseFloor, int &holdFrames) {
  bool txDuck = (millis() < g_puck.intercomTxUntilMs);
  if (txDuck) {
    memset(pcm, 0, n * 2);
    gateEnv = 0.0f;
    holdFrames = 0;
    g_puck.intercomMicLevel = 0;
    return;
  }
  double rawSq = 0.0;
  static float hpBuf[320];
  size_t cnt = min(n, (size_t)320);
  for (size_t i = 0; i < cnt; i++) {
    float s = (float)pcm[i];
    dc = dc * 0.990f + s * 0.010f;
    float ac = s - dc;
    float hp = 0.943f * (hpfPrevOut + ac - hpfPrevIn);
    hpfPrevIn = ac;
    hpfPrevOut = hp;
    hpBuf[i] = hp;
    rawSq += (double)hp * (double)hp;
  }
  float rawRms = sqrtf((float)(rawSq / (double)max((size_t)1, cnt)));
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
    holdFrames = 12;
  } else if (holdFrames > 0) {
    holdFrames--;
    targetGate = 1.0f;
  } else if (rawRms > closeThresh) {
    targetGate = 0.14f + 0.86f * ((rawRms - closeThresh) / max(1.0f, openThresh - closeThresh));
  } else {
    targetGate = 0.12f;
  }

  if (rawRms > closeThresh) {
    float desired = constrain(7200.0f / max(rawRms, 10.0f), 10.0f, 56.0f);
    agcGain = (desired < agcGain) ? (agcGain * 0.72f + desired * 0.28f)
                                  : (agcGain * 0.95f + desired * 0.05f);
  }
  double outSq = 0.0;
  for (size_t i = 0; i < cnt; i++) {
    gateEnv = (targetGate > gateEnv) ? (gateEnv * 0.88f + targetGate * 0.12f)
                                     : (gateEnv * 0.9993f + targetGate * 0.0007f);
    float boosted = hpBuf[i] * agcGain * gateEnv;
    if (boosted > 24000.0f) boosted = 24000.0f + (boosted - 24000.0f) * 0.20f;
    else if (boosted < -24000.0f) boosted = -24000.0f + (boosted + 24000.0f) * 0.20f;
    int16_t v = (int16_t)constrain((int32_t)boosted, -32767, 32767);
    pcm[i] = v;
    outSq += (double)v * (double)v;
  }
  float rmsNorm = sqrtf((float)(outSq / (double)max((size_t)1, cnt))) / 32768.0f;
  float db = (rmsNorm > 0.0005f) ? constrain(20.0f * log10f(rmsNorm), -60.0f, 0.0f) : -60.0f;
  g_puck.intercomMicLevel = (uint8_t)constrain((int)(((db + 60.0f) / 54.0f) * 100.0f), 0, 100);
}

// FW6: Port 82 Framed 4:1 IMA-ADPCM Stream (`GET /mic_adpcm`) — 4x less Wi-Fi airtime & longer range!
static esp_err_t hIntercomMicAdpcm(httpd_req_t *req) {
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
  httpd_resp_set_type(req, "application/octet-stream");

  g_intercomClientOpen = true;
  g_puck.intercomActive = true;
  g_puck.intercomRinging = false;

  int16_t pcm[320]; // 20 ms at 16 kHz -> 168 B framed packet!
  uint8_t pkt[4 + 4 + 160];
  float dc = 0.0f, hpfPrevIn = 0.0f, hpfPrevOut = 0.0f;
  float agcGain = 32.0f, gateEnv = 0.14f, noiseFloor = 18.0f;
  int holdFrames = 0;
  ImaAdpcmState adpcmSt;
  uint16_t seq = 1;

  for (int d = 0; d < 4; d++) i2sMic.readBytes((char *)pcm, sizeof(pcm));

  esp_err_t res = ESP_OK;
  while (res == ESP_OK && g_puck.intercomActive && !g_puck.lecRecording) {
    size_t got = i2sMic.readBytes((char *)pcm, sizeof(pcm));
    if (got < 64) { vTaskDelay(pdMS_TO_TICKS(2)); continue; }
    size_t n = (got / 2) & ~((size_t)1);
    if (n == 0) continue;
    processIntercomMicChunk(pcm, n, dc, hpfPrevIn, hpfPrevOut, agcGain, gateEnv, noiseFloor, holdFrames);
    size_t payloadLen = imaEncodeBlock(pcm, n, pkt + 4, adpcmSt);
    pkt[0] = (uint8_t)(seq & 0xFF);
    pkt[1] = (uint8_t)((seq >> 8) & 0xFF);
    pkt[2] = (uint8_t)(payloadLen & 0xFF);
    pkt[3] = (uint8_t)((payloadLen >> 8) & 0xFF);
    seq++;
    res = httpd_resp_send_chunk(req, (const char *)pkt, 4 + payloadLen);
  }

  g_intercomClientOpen = false;
  g_puck.intercomMicLevel = 0;
  return res;
}

static bool recvExactBytes(int fd, uint8_t *dst, size_t len) {
  size_t got = 0;
  while (got < len) {
    int r = lwip_recv(fd, dst + got, len - got, 0);
    if (r <= 0) return false;
    got += (size_t)r;
  }
  return true;
}

// FW6: Persistent Port 83 Raw TCP ADPCM Uplink Server (`[u16 seq][u16 len][i16 pred][u8 idx][u8 0][adpcm...]`)
static void intercomTxTcpTask(void *) {
  int srv = lwip_socket(AF_INET, SOCK_STREAM, 0);
  if (srv < 0) { vTaskDelete(nullptr); return; }
  int opt = 1;
  lwip_setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

  struct sockaddr_in addr = {};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(83);
  addr.sin_addr.s_addr = INADDR_ANY;
  if (lwip_bind(srv, (struct sockaddr *)&addr, sizeof(addr)) != 0 || lwip_listen(srv, 2) != 0) {
    lwip_close(srv);
    vTaskDelete(nullptr);
    return;
  }

  static uint8_t rxBuf[2048];
  static int16_t pcmOut[4096];

  for (;;) {
    struct sockaddr_in cliAddr = {};
    socklen_t cliLen = sizeof(cliAddr);
    int cli = lwip_accept(srv, (struct sockaddr *)&cliAddr, &cliLen);
    if (cli < 0) { vTaskDelay(pdMS_TO_TICKS(50)); continue; }

    int one = 1;
    lwip_setsockopt(cli, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct timeval tv;
    tv.tv_sec = 4;
    tv.tv_usec = 0;
    lwip_setsockopt(cli, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    uint16_t lastSeq = 0;
    bool haveSeq = false;

    while (true) {
      uint8_t hdr[4];
      if (!recvExactBytes(cli, hdr, 4)) break;
      uint16_t seq = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
      uint16_t len = (uint16_t)hdr[2] | ((uint16_t)hdr[3] << 8);
      if (len < 5 || len > sizeof(rxBuf)) break;
      if (!recvExactBytes(cli, rxBuf, len)) break;

      if (haveSeq) {
        int16_t delta = (int16_t)(seq - lastSeq);
        if (delta <= 0 && delta > -64) continue; // Drop stale/out-of-order frame cleanly
      }
      lastSeq = seq;
      haveSeq = true;

      if (!g_spkReady) continue;
      if (g_puck.radioPlaying) stopStandaloneRadio();
      g_puck.intercomActive = true;
      g_puck.intercomRinging = false;
      g_puck.intercomTxUntilMs = millis() + 420UL;
      g_spkApplyHwVol = true;

      size_t decoded = imaDecodeBlock(rxBuf, len, pcmOut, 4096);
      if (decoded > 0) {
        pushSpkEvenBytes((const uint8_t *)pcmOut, decoded * 2);
      }
    }
    lwip_close(cli);
  }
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
    const httpd_uri_t adpcmUri = {"/mic_adpcm", HTTP_GET, hIntercomMicAdpcm, nullptr};
    httpd_register_uri_handler(g_audioHttpd, &micUri);
    httpd_register_uri_handler(g_audioHttpd, &adpcmUri);
  }
  if (!g_intercomTxTcpTask) {
    xTaskCreatePinnedToCore(intercomTxTcpTask, "icTx83", 4096, nullptr, 4, &g_intercomTxTcpTask, 0);
  }
}

static void stopIntercomAudioServer() {
  if (g_audioHttpd) {
    httpd_stop(g_audioHttpd);
    g_audioHttpd = nullptr;
  }
}
