#pragma once
/*
 * CHARM MagPuck v3.1 — Multi-Client PSRAM Producer Double Buffer & System Reset Reason (FW1/FW12)
 */
#include <Arduino.h>
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/event_groups.h"

static const size_t PROD_SLOT_CAP = 163840; // 160 KB per VGA/SVGA preview JPEG slot

struct ProducerFrameSlot {
  uint8_t *buf = nullptr;
  size_t len = 0;
  uint16_t width = 0;
  uint16_t height = 0;
  uint32_t seq = 0;
  uint32_t tsMs = 0;
};

static ProducerFrameSlot g_prodSlots[2];
static volatile int g_prodLatestSlot = -1;
static volatile uint32_t g_prodLatestSeq = 0;
static SemaphoreHandle_t g_prodSlotMtx = nullptr;
static EventGroupHandle_t g_prodEvGrp = nullptr;
static SemaphoreHandle_t g_captureGate = nullptr;
static SemaphoreHandle_t g_jsonMtx = nullptr;
static const EventBits_t PROD_FRAME_BIT = BIT0;
static const int MAX_MJPEG_VIEWERS = 3;

static bool initProducerBuffers() {
  if (!g_prodSlotMtx) g_prodSlotMtx = xSemaphoreCreateMutex();
  if (!g_prodEvGrp) g_prodEvGrp = xEventGroupCreate();
  if (!g_captureGate) g_captureGate = xSemaphoreCreateMutex();
  if (!g_jsonMtx) g_jsonMtx = xSemaphoreCreateMutex();
  for (int i = 0; i < 2; i++) {
    if (!g_prodSlots[i].buf) {
      g_prodSlots[i].buf = (uint8_t *)ps_malloc(PROD_SLOT_CAP);
    }
  }
  return g_prodSlots[0].buf && g_prodSlots[1].buf;
}

static bool copyLatestProducerFrame(uint8_t *dst, size_t maxDst, size_t *outLen,
                                    uint16_t *outW, uint16_t *outH, uint32_t *outSeq, uint32_t minSeq = 0) {
  if (!dst || !g_prodSlotMtx || g_prodLatestSlot < 0) return false;
  if (xSemaphoreTake(g_prodSlotMtx, pdMS_TO_TICKS(30)) != pdTRUE) return false;
  int idx = g_prodLatestSlot;
  bool ok = false;
  if (idx >= 0 && idx < 2 && g_prodSlots[idx].buf && g_prodSlots[idx].len > 0 &&
      g_prodSlots[idx].len <= maxDst && g_prodSlots[idx].seq > minSeq) {
    memcpy(dst, g_prodSlots[idx].buf, g_prodSlots[idx].len);
    if (outLen) *outLen = g_prodSlots[idx].len;
    if (outW) *outW = g_prodSlots[idx].width;
    if (outH) *outH = g_prodSlots[idx].height;
    if (outSeq) *outSeq = g_prodSlots[idx].seq;
    ok = true;
  }
  xSemaphoreGive(g_prodSlotMtx);
  return ok;
}

static const char *resetReasonStr() {
  switch (esp_reset_reason()) {
    case ESP_RST_POWERON:   return "power_on";
    case ESP_RST_SW:        return "sw";
    case ESP_RST_PANIC:     return "panic";
    case ESP_RST_INT_WDT:   return "int_wdt";
    case ESP_RST_TASK_WDT:  return "task_wdt";
    case ESP_RST_WDT:       return "wdt";
    case ESP_RST_BROWNOUT:  return "brownout";
    case ESP_RST_DEEPSLEEP: return "deepsleep";
    case ESP_RST_USB:       return "usb";
    default:                return "other";
  }
}
