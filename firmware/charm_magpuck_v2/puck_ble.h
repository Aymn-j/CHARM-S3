#pragma once
/*
 * CHARM MagPuck v2.0 — BLE 5.0 Smart Engine
 *  - Mode 1 (HID): Phone Camera Shutter (Volume Up) & Media Remote (Play/Pause)
 *  - Mode 2 (RADAR): Passive BLE Proximity Radar + Presence Auto-Disarm Sentry
 * Strictly passive / bonded legitimate BLE functionality (zero spoofing/jamming).
 */
#include <Arduino.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <BLEHIDDevice.h>
#include <BLEScan.h>
#include <BLESecurity.h>
#include "puck_state.h"

static bool g_bleInited = false;
static BLEServer *g_bleServer = nullptr;
static BLEHIDDevice *g_bleHid = nullptr;
static BLECharacteristic *g_bleConsumerIn = nullptr;
static BLEScan *g_bleScan = nullptr;
static uint32_t g_lastBlePresenceScanMs = 0;

// Standard USB HID Consumer Control Report Descriptor (Report ID 1, 1 byte bitfield):
// Bit 0: Volume Increment (0xE9) -> triggers native iPhone & Android Camera shutter!
// Bit 1: Volume Decrement (0xEA)
// Bit 2: Play/Pause       (0xCD)
// Bit 3: Next Track       (0xB5)
static const uint8_t kConsumerHidReportMap[] = {
  0x05, 0x0C,       // Usage Page (Consumer)
  0x09, 0x01,       // Usage (Consumer Control)
  0xA1, 0x01,       // Collection (Application)
  0x85, 0x01,       //   Report ID (1)
  0x15, 0x00,       //   Logical Minimum (0)
  0x25, 0x01,       //   Logical Maximum (1)
  0x75, 0x01,       //   Report Size (1)
  0x95, 0x04,       //   Report Count (4)
  0x09, 0xE9,       //   Usage (Volume Increment - Camera Shutter)
  0x09, 0xEA,       //   Usage (Volume Decrement)
  0x09, 0xCD,       //   Usage (Play/Pause)
  0x09, 0xB5,       //   Usage (Scan Next Track)
  0x81, 0x02,       //   Input (Data, Var, Abs)
  0x75, 0x04,       //   Report Size (4)
  0x95, 0x01,       //   Report Count (1)
  0x81, 0x03,       //   Input (Const) - padding
  0xC0              // End Collection
};

class PuckBleServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *) override {
    g_puck.bleConnected = true;
  }
  void onDisconnect(BLEServer *srv) override {
    g_puck.bleConnected = false;
    if (g_puck.bleMode == BLE_MODE_HID && srv) {
      srv->getAdvertising()->start();
    }
  }
};

static bool initBleStackOnce() {
  if (g_bleInited) return true;
  // Guard internal DRAM: NimBLE controller requires ~55 KB internal SRAM; never panic if RAM is tight!
  size_t freeInt = heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
  if (freeInt < 62000) {
    return false;
  }
  BLEDevice::init("CHARM MagPuck");
  if (!BLEDevice::getInitialized()) {
    return false;
  }
  g_bleScan = BLEDevice::getScan();
  if (g_bleScan) {
    g_bleScan->setActiveScan(false); // Passive scan — cleaner RF coexistence with Wi-Fi
    g_bleScan->setInterval(120);
    g_bleScan->setWindow(60);
  }
  g_bleInited = true;
  return true;
}

static void startBleHidShutter() {
  if (!initBleStackOnce()) {
    g_puck.bleMode = BLE_MODE_OFF;
    return;
  }
  if (!g_bleServer) {
    g_bleServer = BLEDevice::createServer();
    if (!g_bleServer) {
      g_puck.bleMode = BLE_MODE_OFF;
      return;
    }
    g_bleServer->setCallbacks(new PuckBleServerCallbacks());
    g_bleHid = new BLEHIDDevice(g_bleServer);
    if (!g_bleHid) {
      g_puck.bleMode = BLE_MODE_OFF;
      return;
    }
    g_bleConsumerIn = g_bleHid->inputReport(1);
    g_bleHid->manufacturer("CHARM-S3");
    g_bleHid->pnp(0x02, 0x05AC, 0x820A, 0x0200);
    g_bleHid->hidInfo(0x00, 0x02);

    BLESecurity *sec = new BLESecurity();
    sec->setAuthenticationMode(ESP_LE_AUTH_BOND);

    g_bleHid->reportMap((uint8_t *)kConsumerHidReportMap, sizeof(kConsumerHidReportMap));
    g_bleHid->startServices();
    g_bleHid->setBatteryLevel(100);
  }
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  if (adv && g_bleHid && g_bleHid->hidService()) {
    adv->setAppearance(HID_KEYBOARD);
    adv->addServiceUUID(g_bleHid->hidService()->getUUID());
    adv->start();
  }
}

static void applyBleMode(PuckBleMode mode) {
  g_puck.bleMode = mode;
  if (mode == BLE_MODE_OFF) {
    if (g_bleInited) {
      BLEAdvertising *adv = BLEDevice::getAdvertising();
      if (adv) adv->stop();
    }
    g_puck.bleConnected = false;
    g_puck.sentryDisarmedBle = false;
    return;
  }
  if (mode == BLE_MODE_HID) {
    startBleHidShutter();
  } else if (mode == BLE_MODE_RADAR) {
    if (!initBleStackOnce()) {
      g_puck.bleMode = BLE_MODE_OFF;
      return;
    }
    BLEAdvertising *adv = BLEDevice::getAdvertising();
    if (adv) adv->stop();
  }
}

static bool bleSendConsumerBit(uint8_t bitMask) {
  if (g_puck.bleMode != BLE_MODE_HID || !g_bleConsumerIn || !g_puck.bleConnected) return false;
  uint8_t press[1] = {bitMask};
  uint8_t rel[1] = {0x00};
  g_bleConsumerIn->setValue(press, 1);
  g_bleConsumerIn->notify();
  delay(28);
  g_bleConsumerIn->setValue(rel, 1);
  g_bleConsumerIn->notify();
  return true;
}

static bool bleSendShutterClick() { return bleSendConsumerBit(0x01); }
static bool bleSendPlayPause()    { return bleSendConsumerBit(0x04); }
static bool bleSendNextTrack()    { return bleSendConsumerBit(0x08); }

static String jsonEscapeBle(const String &in) {
  String out;
  out.reserve(in.length() + 4);
  for (size_t i = 0; i < in.length(); i++) {
    char c = in[i];
    if (c == '"' || c == '\\') { out += '\\'; out += c; }
    else if ((uint8_t)c >= 0x20) out += c;
  }
  return out;
}

static String runPassiveBleRadarJson(uint32_t sec = 2) {
  if (!initBleStackOnce() || !g_bleScan) return "[]";
  BLEScanResults *res = g_bleScan->start(constrain((int)sec, 1, 4), false);
  if (!res) return "[]";

  String ownerLc = g_puck.bleOwnerMatch;
  ownerLc.trim();
  ownerLc.toLowerCase();

  int count = res->getCount();
  String out = "[";
  bool first = true;
  bool matchedOwner = false;
  int8_t bestOwnerRssi = -127;

  int limit = min(count, 24);
  for (int i = 0; i < limit; i++) {
    BLEAdvertisedDevice dev = res->getDevice(i);
    String nm = dev.haveName() ? String(dev.getName().c_str()) : String("");
    String addr = String(dev.getAddress().toString().c_str());
    int rssi = dev.getRSSI();

    bool isOwner = false;
    if (ownerLc.length() >= 3) {
      String nmLc = nm; nmLc.toLowerCase();
      String adLc = addr; adLc.toLowerCase();
      if (nmLc.indexOf(ownerLc) >= 0 || adLc.indexOf(ownerLc) >= 0) {
        isOwner = true;
        matchedOwner = true;
        if (rssi > bestOwnerRssi) bestOwnerRssi = (int8_t)rssi;
      }
    }

    if (!first) out += ",";
    first = false;
    out += "{\"name\":\"" + jsonEscapeBle(nm.length() ? nm : String("Unnamed BLE")) +
           "\",\"addr\":\"" + addr +
           "\",\"rssi\":" + String(rssi) +
           ",\"owner\":" + String(isOwner ? "true" : "false") + "}";
  }
  out += "]";
  g_bleScan->clearResults();

  if (matchedOwner) {
    g_puck.bleOwnerLastRssi = bestOwnerRssi;
    g_puck.bleOwnerLastSeenMs = millis();
    if (bestOwnerRssi >= g_puck.bleDisarmRssi) {
      g_puck.sentryDisarmedBle = true;
    }
  } else if (g_puck.bleOwnerLastSeenMs > 0 && (millis() - g_puck.bleOwnerLastSeenMs) > 45000UL) {
    g_puck.sentryDisarmedBle = false;
  }
  return out;
}

static SemaphoreHandle_t g_bleCacheMtx = nullptr;
static String g_bleCachedRadarJson = "[]";
static volatile bool g_bleScanRunning = false;
static uint32_t g_bleLastScanDoneMs = 0;

static void bleRadarWorkerTask(void *arg) {
  uint32_t sec = (uint32_t)(uintptr_t)arg;
  String res = runPassiveBleRadarJson(sec);
  if (g_bleCacheMtx && xSemaphoreTake(g_bleCacheMtx, pdMS_TO_TICKS(100)) == pdTRUE) {
    g_bleCachedRadarJson = res;
    g_bleLastScanDoneMs = millis();
    xSemaphoreGive(g_bleCacheMtx);
  }
  g_bleScanRunning = false;
  vTaskDelete(nullptr);
}

static void triggerAsyncBleRadarScan(uint32_t sec = 2) {
  if (!g_bleCacheMtx) g_bleCacheMtx = xSemaphoreCreateMutex();
  if (g_bleScanRunning) return;
  g_bleScanRunning = true;
  if (xTaskCreatePinnedToCore(bleRadarWorkerTask, "bleScan", 4096, (void *)(uintptr_t)constrain((int)sec, 1, 3), 1, nullptr, 0) != pdPASS) {
    g_bleScanRunning = false;
  }
}

static String getCachedBleRadarJsonAndRefresh() {
  if (!g_bleCacheMtx) g_bleCacheMtx = xSemaphoreCreateMutex();
  String out = "[]";
  uint32_t lastDone = 0;
  if (g_bleCacheMtx && xSemaphoreTake(g_bleCacheMtx, pdMS_TO_TICKS(50)) == pdTRUE) {
    out = g_bleCachedRadarJson;
    lastDone = g_bleLastScanDoneMs;
    xSemaphoreGive(g_bleCacheMtx);
  }
  if (!g_bleScanRunning && (lastDone == 0 || (millis() - lastDone) > 4000UL)) {
    triggerAsyncBleRadarScan(2);
  }
  return out;
}

static void pollBlePresenceIfNeeded() {
  if (g_puck.bleMode != BLE_MODE_RADAR || !g_puck.sentryArmed || g_puck.bleOwnerMatch.length() < 3) {
    return;
  }
  if (g_puck.radioPlaying || g_bleScanRunning) return; // Never block loop() or interrupt TLS radio!
  uint32_t now = millis();
  if (now - g_lastBlePresenceScanMs < 14000UL) return;
  g_lastBlePresenceScanMs = now;
  triggerAsyncBleRadarScan(1);
}
