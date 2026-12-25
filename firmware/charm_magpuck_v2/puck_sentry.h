#pragma once
/*
 * CHARM MagPuck v3.1 — Tier-1 On-Puck 1/8-Scale Luma Grid Motion Sentry (FW7/FW12)
 */
#include <Arduino.h>
#include <math.h>
#include "img_converters.h"
#include "puck_state.h"

static float g_sentryBox[4] = {0.0f, 0.0f, 1.0f, 1.0f};
static bool g_sentryHasBox = false;
static uint32_t g_sentryLastBoxMs = 0;
static volatile bool g_sentryPendingSnap = false;
static uint8_t *g_sentryRgbBuf = nullptr;
static const size_t SENTRY_RGB_CAP = 32768; // fits up to 160x102 RGB565 (HD @ 1/8 scale)

static void evaluateSentryMotionGrid(const uint8_t *jpgBuf, size_t jpgLen, uint16_t srcW, uint16_t srcH,
                                     bool httpStreamActive, uint32_t lastStreamClientMs) {
  if (!g_puck.sentryArmed || g_puck.sentryDisarmedBle || g_puck.lecRecording || !jpgBuf || jpgLen < 512) {
    g_puck.sentryMotionPct = 0;
    g_sentryHasBox = false;
    return;
  }
  uint32_t now = millis();
  static uint32_t lastEvalMs = 0;
  if (now - lastEvalMs < 250UL) return;
  lastEvalMs = now;

  bool phoneOwnsSentry = g_puck.sentryPassive &&
                         (httpStreamActive || (lastStreamClientMs > 0 && (now - lastStreamClientMs) < 10000UL));

  uint16_t dw = (srcW >= 64) ? (srcW / 8) : 80;
  uint16_t dh = (srcH >= 48) ? (srcH / 8) : 60;
  if ((size_t)dw * (size_t)dh * 2 > SENTRY_RGB_CAP) return;
  if (!g_sentryRgbBuf) {
    g_sentryRgbBuf = (uint8_t *)ps_malloc(SENTRY_RGB_CAP);
    if (!g_sentryRgbBuf) return;
  }
  if (!jpg2rgb565(jpgBuf, jpgLen, g_sentryRgbBuf, JPG_SCALE_8X)) return;

  const int cols = min(20, max(1, (int)(dw / 8)));
  const int rows = min(12, max(1, (int)(dh / 8)));
  static float s_bgBlock[240];
  static int s_bgCols = 0, s_bgRows = 0;
  static uint8_t s_streak = 0;

  bool initBg = (s_bgCols != cols || s_bgRows != rows);
  if (initBg) { s_bgCols = cols; s_bgRows = rows; s_streak = 0; }

  float diffThresh = (g_puck.sentrySensitivity == "high") ? 14.0f : ((g_puck.sentrySensitivity == "low") ? 28.0f : 20.0f);
  int minBlocks    = (g_puck.sentrySensitivity == "high") ? 3     : ((g_puck.sentrySensitivity == "low") ? 8     : 5);

  float zx0 = 0.0f, zy0 = 0.0f, zx1 = 1.0f, zy1 = 1.0f;
  if (g_puck.sentryZone == "left")        { zx1 = 0.45f; }
  else if (g_puck.sentryZone == "center") { zx0 = 0.22f; zy0 = 0.08f; zx1 = 0.78f; zy1 = 0.92f; }
  else if (g_puck.sentryZone == "right")  { zx0 = 0.55f; }

  const uint16_t *rgb = (const uint16_t *)g_sentryRgbBuf;
  int changedBlocks = 0;
  int zoneBlocks = 0;
  int minC = cols, maxC = -1, minR = rows, maxR = -1;

  for (int br = 0; br < rows; br++) {
    for (int bc = 0; bc < cols; bc++) {
      uint32_t sumLuma = 0;
      for (int y = br * 8; y < br * 8 + 8; y++) {
        const uint16_t *rowPtr = rgb + (size_t)y * dw + (size_t)(bc * 8);
        for (int x = 0; x < 8; x++) {
          uint16_t p = rowPtr[x];
          uint8_t r = (uint8_t)((p >> 8) & 0xF8);
          uint8_t g = (uint8_t)((p >> 3) & 0xFC);
          uint8_t b = (uint8_t)((p << 3) & 0xF8);
          sumLuma += (uint32_t)((r * 77U + g * 150U + b * 29U) >> 8);
        }
      }
      float luma = (float)sumLuma / 64.0f;
      int idx = br * cols + bc;
      if (initBg) {
        s_bgBlock[idx] = luma;
        continue;
      }
      float diff = fabsf(luma - s_bgBlock[idx]);
      float alpha = (diff >= diffThresh) ? 0.03f : 0.12f;
      s_bgBlock[idx] = s_bgBlock[idx] * (1.0f - alpha) + luma * alpha;

      float cx = ((float)bc + 0.5f) / (float)cols;
      float cy = ((float)br + 0.5f) / (float)rows;
      if (cx >= zx0 && cx <= zx1 && cy >= zy0 && cy <= zy1) {
        zoneBlocks++;
        if (diff >= diffThresh) {
          changedBlocks++;
          if (bc < minC) minC = bc;
          if (bc > maxC) maxC = bc;
          if (br < minR) minR = br;
          if (br > maxR) maxR = br;
        }
      }
    }
  }

  if (initBg || zoneBlocks <= 0) {
    g_puck.sentryMotionPct = 0;
    return;
  }

  g_puck.sentryMotionPct = (uint8_t)constrain((changedBlocks * 100) / max(1, zoneBlocks), 0, 100);
  if (changedBlocks >= minBlocks && maxC >= minC && maxR >= minR) {
    g_sentryBox[0] = (float)minC / (float)cols;
    g_sentryBox[1] = (float)minR / (float)rows;
    g_sentryBox[2] = (float)(maxC - minC + 1) / (float)cols;
    g_sentryBox[3] = (float)(maxR - minR + 1) / (float)rows;
    g_sentryHasBox = true;
    g_sentryLastBoxMs = now;
    if (phoneOwnsSentry) {
      s_streak = 0;
      return;
    }
    s_streak++;
  } else {
    s_streak = 0;
  }

  uint32_t cdMs = (uint32_t)max((uint16_t)4, g_puck.sentryCooldownS) * 1000UL;
  if (!phoneOwnsSentry && s_streak >= 2 && (now - g_puck.lastMotionMs > cdMs)) {
    s_streak = 0;
    g_puck.lastMotionMs = now;
    g_sentryPendingSnap = true;
  }
}
