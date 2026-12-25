#pragma once
/*
 * CHARM MagPuck v3.1 — Wireless OTA Updater with SHA-256 Verification & 30s Auto-Rollback (FW8)
 */
#include <Arduino.h>
#include <Update.h>
#include "esp_http_server.h"
#include "esp_ota_ops.h"
#include "esp_task_wdt.h"
#include "mbedtls/sha256.h"

static esp_err_t otaSendJson(httpd_req_t *req, const char *json, int status = 200) {
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  if (status == 400) httpd_resp_set_status(req, "400 Bad Request");
  else if (status == 401) httpd_resp_set_status(req, "401 Unauthorized");
  else if (status == 500) httpd_resp_set_status(req, "500 Internal Server Error");
  else if (status == 503) httpd_resp_set_status(req, "503 Service Unavailable");
  httpd_resp_set_type(req, "application/json");
  return httpd_resp_send(req, json, strlen(json));
}

static bool g_otaConfirmedValid = false;
static uint32_t g_otaPendingRebootMs = 0;

static void pollOtaHealthConfirm(bool camReady, bool wifiUp) {
  if (g_otaConfirmedValid) return;
  if (millis() < 30000UL) return;
  if (!camReady || !wifiUp) return;
  g_otaConfirmedValid = true;
  (void)esp_ota_mark_app_valid_cancel_rollback();
}

static void pollOtaPendingReboot() {
  if (g_otaPendingRebootMs > 0 && millis() >= g_otaPendingRebootMs) {
    g_otaPendingRebootMs = 0;
    delay(60);
    ESP.restart();
  }
}

static esp_err_t hOtaUpload(httpd_req_t *req) {
  size_t totalLen = (size_t)req->content_len;
  if (totalLen < 65536 || totalLen > 3145728) {
    return otaSendJson(req, "{\"ok\":false,\"err\":\"invalid_firmware_size\"}", 400);
  }

  // Optional SHA-256 integrity header
  char expectedHex[80] = {0};
  bool hasExpectedHash = (httpd_req_get_hdr_value_str(req, "X-Firmware-SHA256", expectedHex, sizeof(expectedHex)) == ESP_OK) &&
                         (strlen(expectedHex) == 64);

  stopStandaloneRadio();
  stopIntercomSession();

  if (!Update.begin(totalLen, U_FLASH)) {
    return otaSendJson(req, "{\"ok\":false,\"err\":\"ota_begin_failed\"}", 503);
  }

  mbedtls_sha256_context shaCtx;
  mbedtls_sha256_init(&shaCtx);
  mbedtls_sha256_starts(&shaCtx, 0);

  uint8_t buf[2048];
  size_t received = 0;
  bool writeOk = true;
  while (received < totalLen) {
    (void)esp_task_wdt_reset();
    size_t want = min(sizeof(buf), totalLen - received);
    int got = httpd_req_recv(req, (char *)buf, want);
    if (got == HTTPD_SOCK_ERR_TIMEOUT) continue;
    if (got <= 0) {
      writeOk = false;
      break;
    }
    mbedtls_sha256_update(&shaCtx, buf, (size_t)got);
    if (Update.write(buf, (size_t)got) != (size_t)got) {
      writeOk = false;
      break;
    }
    received += (size_t)got;
  }

  uint8_t digest[32];
  mbedtls_sha256_finish(&shaCtx, digest);
  mbedtls_sha256_free(&shaCtx);

  char actualHex[65];
  for (int i = 0; i < 32; i++) {
    snprintf(actualHex + i * 2, 3, "%02x", digest[i]);
  }
  actualHex[64] = '\0';

  if (!writeOk || received != totalLen) {
    Update.abort();
    return otaSendJson(req, "{\"ok\":false,\"err\":\"ota_transfer_failed\"}", 500);
  }

  if (hasExpectedHash) {
    bool match = true;
    for (int i = 0; i < 64; i++) {
      if (tolower((unsigned char)expectedHex[i]) != tolower((unsigned char)actualHex[i])) {
        match = false;
        break;
      }
    }
    if (!match) {
      Update.abort();
      return otaSendJson(req, "{\"ok\":false,\"err\":\"sha256_mismatch\"}", 400);
    }
  }

  if (!Update.end(true)) {
    Update.abort();
    return otaSendJson(req, "{\"ok\":false,\"err\":\"ota_commit_failed\"}", 500);
  }

  g_otaPendingRebootMs = millis() + 450UL;
  char resp[192];
  snprintf(resp, sizeof(resp), "{\"ok\":true,\"bytes\":%u,\"sha256\":\"%s\",\"rebooting\":true}",
           (unsigned)received, actualHex);
  return otaSendJson(req, resp, 200);
}
