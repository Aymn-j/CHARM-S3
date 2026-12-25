#pragma once
/*
 * CHARM MagPuck v3.1 — Smart Power Management (FW10)
 * - Dynamic CPU scaling: 240 MHz active, 160 MHz idle (keeps SoftAP rock-solid while cutting heat/draw)
 * - OV3660 hardware camera standby after 60s with zero viewers, no USB, and Sentry off
 * - Wi-Fi min-modem sleep after 12s idle + forgotten IR LED auto-shutoff after 3 min
 */
#include <Arduino.h>
#include <WiFi.h>
#include "esp_camera.h"

static bool g_ecoWifiSleep = false;
static bool g_cpuScaledDown = false;
static bool g_camStandby = false;
static uint32_t g_lastActiveMediaMs = 0;

static void ensureFullCpuClock() {
  if (g_cpuScaledDown) {
    setCpuFrequencyMhz(240);
    g_cpuScaledDown = false;
  }
}

static void wakeCameraFromStandby(const String &sensorName, bool camReady) {
  g_lastActiveMediaMs = millis();
  ensureFullCpuClock();
  if (!g_camStandby) return;
  g_camStandby = false;
  if (camReady && sensorName == "OV3660") {
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      // Clear OV3660 SYSTEM_CTROL0 (0x3008) bit 6 (software power down)
      s->set_reg(s, 0x3008, 0x40, 0x00);
      delay(35);
    }
  }
}

static void enterCameraStandby(const String &sensorName, bool camReady) {
  if (g_camStandby) return;
  if (camReady && sensorName == "OV3660") {
    sensor_t *s = esp_camera_sensor_get();
    if (s) {
      // Set OV3660 SYSTEM_CTROL0 (0x3008) bit 6 (software power down, drops ~65 mA!)
      s->set_reg(s, 0x3008, 0x40, 0x40);
      g_camStandby = true;
    }
  }
}
