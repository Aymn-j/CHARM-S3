#pragma once
/*
 * CHARM MagPuck v3.0 — Non-blocking Server-Sent Events (SSE) Push Hub (`GET /api/events`)
 * Pushes instant deltas (doorbell, button, sentry, speaker, capture, telemetry) to up to
 * 2 async HTTP clients without blocking Port 80 control requests.
 */
#include <Arduino.h>
#include "esp_http_server.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include <lwip/sockets.h>

struct SseEventMsg {
  char event[20];
  char data[236];
};

static const int SSE_MAX_CLIENTS = 2;
static QueueHandle_t g_sseQueues[SSE_MAX_CLIENTS] = {nullptr, nullptr};
static SemaphoreHandle_t g_sseMtx = nullptr;

static void initSseHub() {
  if (!g_sseMtx) g_sseMtx = xSemaphoreCreateMutex();
}

static void pushSseEvent(const char *evName, const char *jsonPayload) {
  if (!g_sseMtx || !evName || !jsonPayload) return;
  SseEventMsg msg = {};
  strlcpy(msg.event, evName, sizeof(msg.event));
  strlcpy(msg.data, jsonPayload, sizeof(msg.data));
  if (xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(15)) == pdTRUE) {
    for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
      if (g_sseQueues[i]) {
        if (xQueueSend(g_sseQueues[i], &msg, 0) != pdTRUE) {
          // Drop oldest unread event so newest doorbell/sentry alert ALWAYS lands immediately!
          SseEventMsg discard;
          (void)xQueueReceive(g_sseQueues[i], &discard, 0);
          (void)xQueueSend(g_sseQueues[i], &msg, 0);
        }
      }
    }
    xSemaphoreGive(g_sseMtx);
  }
}

struct SseClientCtx {
  httpd_req_t *req;
  int slot;
  QueueHandle_t q;
};

static void sseClientTask(void *arg) {
  SseClientCtx *ctx = (SseClientCtx *)arg;
  httpd_req_t *req = ctx->req;
  int slot = ctx->slot;
  QueueHandle_t q = ctx->q;
  free(ctx);

  int sockfd = httpd_req_to_sockfd(req);
  if (sockfd >= 0) {
    int one = 1;
    setsockopt(sockfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  }
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-cache, no-store");
  httpd_resp_set_hdr(req, "X-Accel-Buffering", "no");
  httpd_resp_set_type(req, "text/event-stream");

  const char *hello = "retry: 2000\nevent: hello\ndata: {\"ok\":true}\n\n";
  esp_err_t res = httpd_resp_send_chunk(req, hello, strlen(hello));

  char wire[300];
  uint32_t lastBeatMs = millis();
  SseEventMsg msg;

  while (res == ESP_OK) {
    if (xQueueReceive(q, &msg, pdMS_TO_TICKS(1000)) == pdTRUE) {
      int n = snprintf(wire, sizeof(wire), "event: %s\ndata: %s\n\n", msg.event, msg.data);
      if (n > 0) res = httpd_resp_send_chunk(req, wire, (size_t)min(n, (int)sizeof(wire) - 1));
      lastBeatMs = millis();
    } else if (millis() - lastBeatMs >= 15000UL) {
      // SSE keepalive comment every 15s detects dropped Wi-Fi sockets cleanly
      res = httpd_resp_send_chunk(req, ": ping\n\n", 8);
      lastBeatMs = millis();
    }
  }

  if (g_sseMtx && xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(100)) == pdTRUE) {
    if (slot >= 0 && slot < SSE_MAX_CLIENTS && g_sseQueues[slot] == q) {
      g_sseQueues[slot] = nullptr;
    }
    xSemaphoreGive(g_sseMtx);
  }
  vQueueDelete(q);
  httpd_req_async_handler_complete(req);
  vTaskDelete(nullptr);
}

static esp_err_t hSseEvents(httpd_req_t *req) {
  initSseHub();
  int freeSlot = -1;
  QueueHandle_t q = nullptr;
  if (g_sseMtx && xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
    for (int i = 0; i < SSE_MAX_CLIENTS; i++) {
      if (!g_sseQueues[i]) {
        freeSlot = i;
        q = xQueueCreate(16, sizeof(SseEventMsg));
        g_sseQueues[i] = q;
        break;
      }
    }
    xSemaphoreGive(g_sseMtx);
  }
  if (freeSlot < 0 || !q) {
    httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
    httpd_resp_set_status(req, "503 Service Unavailable");
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, "{\"err\":\"sse_full\"}", 18);
  }

  httpd_req_t *asyncReq = nullptr;
  if (httpd_req_async_handler_begin(req, &asyncReq) != ESP_OK || !asyncReq) {
    if (g_sseMtx && xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
      g_sseQueues[freeSlot] = nullptr;
      xSemaphoreGive(g_sseMtx);
    }
    vQueueDelete(q);
    return ESP_FAIL;
  }

  SseClientCtx *ctx = (SseClientCtx *)malloc(sizeof(SseClientCtx));
  if (!ctx) {
    if (g_sseMtx && xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
      g_sseQueues[freeSlot] = nullptr;
      xSemaphoreGive(g_sseMtx);
    }
    vQueueDelete(q);
    httpd_req_async_handler_complete(asyncReq);
    return ESP_ERR_NO_MEM;
  }
  ctx->req = asyncReq;
  ctx->slot = freeSlot;
  ctx->q = q;

  if (xTaskCreatePinnedToCore(sseClientTask, "sseCli", 4096, ctx, 2, nullptr, 0) != pdPASS) {
    free(ctx);
    if (g_sseMtx && xSemaphoreTake(g_sseMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
      g_sseQueues[freeSlot] = nullptr;
      xSemaphoreGive(g_sseMtx);
    }
    vQueueDelete(q);
    httpd_req_async_handler_complete(asyncReq);
    return ESP_FAIL;
  }
  return ESP_OK;
}
