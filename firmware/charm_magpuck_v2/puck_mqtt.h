#pragma once
/*
 * CHARM MagPuck v3.1 — Zero-Dependency Home Assistant MQTT Discovery Client (FW11)
 * Publishes auto-discovery entities for Camera, Doorbell, Motion, Sentry, IR, Volume,
 * Temperature, RSSI, and Battery when connected to Home Wi-Fi and enabled in Settings.
 */
#include <Arduino.h>
#include <WiFi.h>
#include <WiFiClient.h>
#include "puck_state.h"

static WiFiClient g_mqttCli;
static bool g_mqttConnected = false;
static uint32_t g_mqttLastConnTryMs = 0;
static uint32_t g_mqttLastPingMs = 0;
static uint32_t g_mqttLastPubMs = 0;
static uint16_t g_mqttPacketId = 1;
static String g_mqttDevId = "";

static String mqttDeviceId() {
  if (g_mqttDevId.length() == 0) {
    uint64_t mac = ESP.getEfuseMac();
    char buf[20];
    snprintf(buf, sizeof(buf), "charm_%06lx", (unsigned long)((mac >> 24) & 0xFFFFFFUL));
    g_mqttDevId = String(buf);
  }
  return g_mqttDevId;
}

static void mqttWriteStr(uint8_t *dst, size_t &pos, size_t cap, const String &s) {
  uint16_t len = (uint16_t)s.length();
  if (pos + 2 + len > cap) return;
  dst[pos++] = (uint8_t)(len >> 8);
  dst[pos++] = (uint8_t)(len & 0xFF);
  memcpy(dst + pos, s.c_str(), len);
  pos += len;
}

static bool mqttSendPacket(uint8_t headerByte, const uint8_t *payload, size_t payloadLen) {
  if (!g_mqttCli.connected()) return false;
  uint8_t hdr[5];
  size_t hpos = 0;
  hdr[hpos++] = headerByte;
  size_t x = payloadLen;
  do {
    uint8_t enc = (uint8_t)(x % 128);
    x /= 128;
    if (x > 0) enc |= 0x80;
    hdr[hpos++] = enc;
  } while (x > 0 && hpos < sizeof(hdr));
  if (g_mqttCli.write(hdr, hpos) != hpos) return false;
  size_t sent = 0;
  while (sent < payloadLen) {
    size_t n = g_mqttCli.write(payload + sent, min((size_t)512, payloadLen - sent));
    if (n == 0) return false;
    sent += n;
  }
  return true;
}

static bool mqttPublish(const String &topic, const String &payload, bool retain = false) {
  if (!g_mqttConnected || !g_mqttCli.connected()) return false;
  size_t need = 2 + topic.length() + payload.length();
  if (need > 1024) return false;
  static uint8_t s_pkt[1040];
  size_t pos = 0;
  mqttWriteStr(s_pkt, pos, sizeof(s_pkt), topic);
  memcpy(s_pkt + pos, payload.c_str(), payload.length());
  pos += payload.length();
  uint8_t hdr = (uint8_t)(0x30 | (retain ? 0x01 : 0x00));
  return mqttSendPacket(hdr, s_pkt, pos);
}

static void mqttSubscribe(const String &topic) {
  if (!g_mqttConnected || !g_mqttCli.connected()) return;
  uint8_t pkt[160];
  size_t pos = 0;
  uint16_t pid = g_mqttPacketId++;
  if (pid == 0) pid = g_mqttPacketId++;
  pkt[pos++] = (uint8_t)(pid >> 8);
  pkt[pos++] = (uint8_t)(pid & 0xFF);
  mqttWriteStr(pkt, pos, sizeof(pkt) - 1, topic);
  pkt[pos++] = 0; // QoS 0
  (void)mqttSendPacket(0x82, pkt, pos);
}

static void mqttPublishDiscovery(const String &ipStr) {
  String id = mqttDeviceId();
  String base = "charm_s3/" + id;
  String dev = "\"dev\":{\"ids\":[\"" + id + "\"],\"name\":\"CHARM-S3 Puck\",\"mf\":\"CHARM\",\"mdl\":\"MagPuck S3\"}";
  String avail = "\"avty_t\":\"" + base + "/availability\"";

  // 1. Camera (MJPEG + Quick Shot snapshot)
  mqttPublish("homeassistant/camera/" + id + "/cam/config",
              "{\"name\":\"Camera\",\"uniq_id\":\"" + id + "_cam\",\"t\":\"" + base + "/snap\",\"json_attr_t\":\"" + base + "/cam_attr\"," + avail + "," + dev + "}",
              true);
  mqttPublish(base + "/cam_attr",
              "{\"mjpeg_url\":\"http://" + ipStr + ":81/stream\",\"snapshot_url\":\"http://" + ipStr + "/api/capture?mode=quick\"}",
              true);

  // 2. Binary sensors: Doorbell & Motion
  mqttPublish("homeassistant/binary_sensor/" + id + "/doorbell/config",
              "{\"name\":\"Doorbell\",\"uniq_id\":\"" + id + "_doorbell\",\"stat_t\":\"" + base + "/doorbell\",\"pl_on\":\"ON\",\"pl_off\":\"OFF\",\"dev_cla\":\"sound\"," + avail + "," + dev + "}",
              true);
  mqttPublish("homeassistant/binary_sensor/" + id + "/motion/config",
              "{\"name\":\"Motion\",\"uniq_id\":\"" + id + "_motion\",\"stat_t\":\"" + base + "/motion\",\"pl_on\":\"ON\",\"pl_off\":\"OFF\",\"dev_cla\":\"motion\"," + avail + "," + dev + "}",
              true);

  // 3. Switches: Sentry & IR Night Light
  mqttPublish("homeassistant/switch/" + id + "/sentry/config",
              "{\"name\":\"Sentry Guard\",\"uniq_id\":\"" + id + "_sentry\",\"stat_t\":\"" + base + "/sentry\",\"cmd_t\":\"" + base + "/cmd/sentry\",\"pl_on\":\"ON\",\"pl_off\":\"OFF\"," + avail + "," + dev + "}",
              true);
  mqttPublish("homeassistant/switch/" + id + "/ir/config",
              "{\"name\":\"IR Night Light\",\"uniq_id\":\"" + id + "_ir\",\"stat_t\":\"" + base + "/ir\",\"cmd_t\":\"" + base + "/cmd/ir\",\"pl_on\":\"ON\",\"pl_off\":\"OFF\"," + avail + "," + dev + "}",
              true);

  // 4. Numbers: IR Brightness (0..255) & Speaker Volume (0..100)
  mqttPublish("homeassistant/number/" + id + "/ir_brightness/config",
              "{\"name\":\"IR Brightness\",\"uniq_id\":\"" + id + "_ir_bri\",\"stat_t\":\"" + base + "/ir_brightness\",\"cmd_t\":\"" + base + "/cmd/ir_brightness\",\"min\":0,\"max\":255,\"step\":5," + avail + "," + dev + "}",
              true);
  mqttPublish("homeassistant/number/" + id + "/volume/config",
              "{\"name\":\"Speaker Volume\",\"uniq_id\":\"" + id + "_vol\",\"stat_t\":\"" + base + "/volume\",\"cmd_t\":\"" + base + "/cmd/volume\",\"min\":0,\"max\":100,\"step\":2," + avail + "," + dev + "}",
              true);

  // 5. Sensors: Temperature, RSSI, Battery
  mqttPublish("homeassistant/sensor/" + id + "/temperature/config",
              "{\"name\":\"Temperature\",\"uniq_id\":\"" + id + "_temp\",\"stat_t\":\"" + base + "/temperature\",\"unit_of_meas\":\"°C\",\"dev_cla\":\"temperature\"," + avail + "," + dev + "}",
              true);
  mqttPublish("homeassistant/sensor/" + id + "/rssi/config",
              "{\"name\":\"Wi-Fi Signal\",\"uniq_id\":\"" + id + "_rssi\",\"stat_t\":\"" + base + "/rssi\",\"unit_of_meas\":\"dBm\",\"dev_cla\":\"signal_strength\"," + avail + "," + dev + "}",
              true);
  mqttPublish("homeassistant/sensor/" + id + "/battery/config",
              "{\"name\":\"Battery\",\"uniq_id\":\"" + id + "_batt\",\"stat_t\":\"" + base + "/battery\",\"unit_of_meas\":\"%\",\"dev_cla\":\"battery\"," + avail + "," + dev + "}",
              true);

  mqttPublish(base + "/availability", "online", true);
  mqttPublish(base + "/doorbell", "OFF", true);
  mqttPublish(base + "/motion", "OFF", true);
}

static void mqttPublishStateSnapshot(uint8_t irPwm) {
  if (!g_mqttConnected) return;
  String base = "charm_s3/" + mqttDeviceId();
  mqttPublish(base + "/sentry", g_puck.sentryArmed ? "ON" : "OFF", true);
  mqttPublish(base + "/ir", irPwm > 0 ? "ON" : "OFF", true);
  mqttPublish(base + "/ir_brightness", String((int)irPwm), true);
  mqttPublish(base + "/volume", String((int)g_puck.spkVolume), true);
  if (g_puck.chipTempC > 1.0f) {
    mqttPublish(base + "/temperature", String(g_puck.chipTempC, 1), false);
  }
  mqttPublish(base + "/rssi", String((int)g_puck.rssiDbm), false);
  mqttPublish(base + "/battery", "None", false);
}

static void mqttNotifyEvent(const char *subtopic, const char *val) {
  if (!g_mqttConnected) return;
  mqttPublish("charm_s3/" + mqttDeviceId() + "/" + String(subtopic), String(val), false);
}

static void mqttDisconnectClean() {
  if (g_mqttConnected && g_mqttCli.connected()) {
    uint8_t disc[2] = {0xE0, 0x00};
    g_mqttCli.write(disc, 2);
  }
  g_mqttCli.stop();
  g_mqttConnected = false;
}

static bool mqttConnectNow(uint8_t irPwm) {
  mqttDisconnectClean();
  if (!g_puck.mqttEnabled || !g_puck.wifiStaOk || g_puck.mqttHost.length() == 0) return false;
  g_mqttCli.setTimeout(1200);
  if (!g_mqttCli.connect(g_puck.mqttHost.c_str(), g_puck.mqttPort)) return false;

  String id = mqttDeviceId();
  String willTopic = "charm_s3/" + id + "/availability";
  String willMsg = "offline";
  bool hasUser = g_puck.mqttUser.length() > 0;
  bool hasPass = hasUser && g_puck.mqttPass.length() > 0;

  uint8_t pkt[384];
  size_t pos = 0;
  mqttWriteStr(pkt, pos, sizeof(pkt), "MQTT");
  pkt[pos++] = 4; // MQTT 3.1.1
  uint8_t flags = 0x02 | 0x04 | 0x20; // Clean session + Will + Will Retain
  if (hasUser) flags |= 0x80;
  if (hasPass) flags |= 0x40;
  pkt[pos++] = flags;
  pkt[pos++] = 0; pkt[pos++] = 45; // Keepalive 45s
  mqttWriteStr(pkt, pos, sizeof(pkt), id);
  mqttWriteStr(pkt, pos, sizeof(pkt), willTopic);
  mqttWriteStr(pkt, pos, sizeof(pkt), willMsg);
  if (hasUser) mqttWriteStr(pkt, pos, sizeof(pkt), g_puck.mqttUser);
  if (hasPass) mqttWriteStr(pkt, pos, sizeof(pkt), g_puck.mqttPass);

  if (!mqttSendPacket(0x10, pkt, pos)) {
    g_mqttCli.stop();
    return false;
  }

  // Wait up to 800 ms for CONNACK (0x20 0x02 0x00 0x00)
  uint32_t t0 = millis();
  while (g_mqttCli.available() < 4 && (millis() - t0 < 800UL)) delay(10);
  uint8_t ack[4] = {0};
  if (g_mqttCli.available() >= 4 && g_mqttCli.readBytes(ack, 4) == 4 && ack[0] == 0x20 && ack[3] == 0x00) {
    g_mqttConnected = true;
    g_mqttLastPingMs = millis();
    g_mqttLastPubMs = millis();
    mqttSubscribe("charm_s3/" + id + "/cmd/#");
    mqttPublishDiscovery(g_puck.ipStr);
    mqttPublishStateSnapshot(irPwm);
    return true;
  }
  g_mqttCli.stop();
  return false;
}

typedef void (*MqttCmdCallback)(const String &leaf, const String &val);

static void pollPuckMqtt(uint8_t irPwm, MqttCmdCallback onCmd) {
  if (!g_puck.mqttEnabled || !g_puck.wifiStaOk || g_puck.mqttHost.length() == 0) {
    if (g_mqttConnected) mqttDisconnectClean();
    return;
  }
  uint32_t now = millis();
  if (!g_mqttConnected || !g_mqttCli.connected()) {
    g_mqttConnected = false;
    if (now - g_mqttLastConnTryMs >= 15000UL) {
      g_mqttLastConnTryMs = now;
      (void)mqttConnectNow(irPwm);
    }
    return;
  }

  // Keepalive PINGREQ every 25s
  if (now - g_mqttLastPingMs >= 25000UL) {
    g_mqttLastPingMs = now;
    uint8_t ping[2] = {0xC0, 0x00};
    if (g_mqttCli.write(ping, 2) != 2) {
      mqttDisconnectClean();
      return;
    }
  }

  // Telemetry state push every 30s
  if (now - g_mqttLastPubMs >= 30000UL) {
    g_mqttLastPubMs = now;
    mqttPublishStateSnapshot(irPwm);
  }

  // Non-blocking read of incoming PUBLISH packets
  while (g_mqttCli.available() >= 2) {
    uint8_t type = (uint8_t)g_mqttCli.read();
    uint32_t remLen = 0;
    uint32_t mult = 1;
    uint8_t b = 0;
    int guards = 0;
    do {
      if (!g_mqttCli.available()) return;
      b = (uint8_t)g_mqttCli.read();
      remLen += (uint32_t)(b & 0x7F) * mult;
      mult *= 128;
    } while ((b & 0x80) && ++guards < 4);

    if (remLen > 512) {
      while (remLen-- > 0 && g_mqttCli.available()) (void)g_mqttCli.read();
      continue;
    }
    uint8_t buf[514];
    size_t got = 0;
    uint32_t t0 = millis();
    while (got < remLen && (millis() - t0 < 120UL)) {
      if (g_mqttCli.available()) buf[got++] = (uint8_t)g_mqttCli.read();
    }
    if ((type & 0xF0) == 0x30 && got >= 2) {
      uint16_t tlen = ((uint16_t)buf[0] << 8) | buf[1];
      if ((size_t)(2 + tlen) <= got) {
        String topic((const char *)(buf + 2), tlen);
        size_t payOff = 2 + tlen;
        if ((type & 0x06) != 0 && payOff + 2 <= got) payOff += 2; // QoS 1/2 packet id
        String val((const char *)(buf + payOff), got - payOff);
        val.trim();
        int lastSlash = topic.lastIndexOf('/');
        String leaf = (lastSlash >= 0) ? topic.substring(lastSlash + 1) : topic;
        if (onCmd) onCmd(leaf, val);
      }
    }
  }
}
