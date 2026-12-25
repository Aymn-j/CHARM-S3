#pragma once
/*
 * CHARM — Airport-Style Wi-Fi Captive Portal & Visitor Guest Message Log
 * When anyone taps the CHARM Wi-Fi network, iOS / Android / Windows automatically pops open
 * a clean Welcome Portal letting visitors ring the doorbell or leave a message for the owner
 * (with zero access to the camera, Darkroom photos, Sentry, or Settings).
 */
#include <Arduino.h>
#include <DNSServer.h>
#include <ArduinoJson.h>
#include "esp_http_server.h"
#include "puck_state.h"
#include "puck_sse.h"

static DNSServer g_captiveDns;
static bool g_captiveDnsStarted = false;

static const int MAX_GUEST_MSGS = 20;
struct GuestMsgItem {
  uint32_t id = 0;
  uint32_t ts = 0;
  String sender = "";
  String text = "";
};

static GuestMsgItem g_guestMsgs[MAX_GUEST_MSGS];
static int g_guestMsgCount = 0;
static uint32_t g_guestNextId = 1;

static void startCaptiveDnsIfNeeded() {
  if (g_puck.wifiApActive && g_puck.captivePortalOn) {
    if (!g_captiveDnsStarted) {
      g_captiveDns.setErrorReplyCode(DNSReplyCode::NoError);
      g_captiveDns.start(53, "*", WiFi.softAPIP());
      g_captiveDnsStarted = true;
    }
  } else if (g_captiveDnsStarted) {
    g_captiveDns.stop();
    g_captiveDnsStarted = false;
  }
}

static void stopCaptiveDns() {
  if (g_captiveDnsStarted) {
    g_captiveDns.stop();
    g_captiveDnsStarted = false;
  }
}

static void pollCaptiveDns() {
  if (g_captiveDnsStarted) {
    g_captiveDns.processNextRequest();
  }
}

static void saveGuestMessagesToFS() {
  fs::FS *fs = puckFS();
  if (!fs) return;
  JsonDocument doc;
  doc["next_id"] = g_guestNextId;
  JsonArray arr = doc["messages"].to<JsonArray>();
  for (int i = 0; i < g_guestMsgCount; i++) {
    JsonObject o = arr.add<JsonObject>();
    o["id"] = g_guestMsgs[i].id;
    o["ts"] = g_guestMsgs[i].ts;
    o["sender"] = g_guestMsgs[i].sender;
    o["text"] = g_guestMsgs[i].text;
  }
  File f = fs->open("/guest_log.json", FILE_WRITE);
  if (f) {
    serializeJson(doc, f);
    f.close();
  }
}

static void loadGuestMessagesFromFS() {
  fs::FS *fs = puckFS();
  if (!fs || !fs->exists("/guest_log.json")) return;
  File f = fs->open("/guest_log.json", FILE_READ);
  if (!f) return;
  JsonDocument doc;
  DeserializationError err = deserializeJson(doc, f);
  f.close();
  if (err != DeserializationError::Ok) return;
  g_guestNextId = max((uint32_t)1, (uint32_t)(doc["next_id"] | 1));
  g_guestMsgCount = 0;
  JsonArray arr = doc["messages"].as<JsonArray>();
  for (JsonObject o : arr) {
    if (g_guestMsgCount >= MAX_GUEST_MSGS) break;
    g_guestMsgs[g_guestMsgCount].id = o["id"] | g_guestNextId++;
    g_guestMsgs[g_guestMsgCount].ts = o["ts"] | 0;
    g_guestMsgs[g_guestMsgCount].sender = String((const char *)(o["sender"] | "Visitor"));
    g_guestMsgs[g_guestMsgCount].text = String((const char *)(o["text"] | ""));
    if (g_guestMsgs[g_guestMsgCount].text.length() > 0) g_guestMsgCount++;
  }
}

static uint32_t addGuestMessage(const String &rawSender, const String &rawText) {
  String sender = rawSender;
  sender.trim();
  if (sender.length() == 0) sender = "Visitor";
  if (sender.length() > 36) sender = sender.substring(0, 36);

  String text = rawText;
  text.trim();
  if (text.length() == 0) return 0;
  if (text.length() > 260) text = text.substring(0, 260);

  // Shift newest to index 0
  int keep = min(g_guestMsgCount, MAX_GUEST_MSGS - 1);
  for (int i = keep; i >= 1; i--) {
    g_guestMsgs[i] = g_guestMsgs[i - 1];
  }
  uint32_t nid = g_guestNextId++;
  g_guestMsgs[0].id = nid;
  g_guestMsgs[0].ts = (uint32_t)(millis() / 1000UL);
  g_guestMsgs[0].sender = sender;
  g_guestMsgs[0].text = text;
  if (g_guestMsgCount < MAX_GUEST_MSGS) g_guestMsgCount++;

  saveGuestMessagesToFS();

  JsonDocument ev;
  ev["id"] = nid;
  ev["ts"] = g_guestMsgs[0].ts;
  ev["sender"] = sender;
  ev["text"] = text;
  String evStr;
  serializeJson(ev, evStr);
  pushSseEvent("guest", evStr.c_str());
  return nid;
}

static String buildGuestMessagesJson() {
  JsonDocument doc;
  doc["last_id"] = (g_guestMsgCount > 0) ? g_guestMsgs[0].id : 0;
  JsonArray arr = doc["messages"].to<JsonArray>();
  for (int i = 0; i < g_guestMsgCount; i++) {
    JsonObject o = arr.add<JsonObject>();
    o["id"] = g_guestMsgs[i].id;
    o["ts"] = g_guestMsgs[i].ts;
    o["sender"] = g_guestMsgs[i].sender;
    o["text"] = g_guestMsgs[i].text;
  }
  String out;
  serializeJson(doc, out);
  return out;
}

static const char PUCK_GUEST_PORTAL_HTML[] PROGMEM = R"HTML(<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"/>
<title>CHARM Welcome</title>
<style>
*{box-sizing:border-box;margin:0;padding:0;-webkit-tap-highlight-color:transparent}
body{font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","Segoe UI",Roboto,sans-serif;background:radial-gradient(circle at 20% 0%,#15294a 0%,#070c18 55%,#040710 100%);color:#f8fafc;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:20px}
.card{width:100%;max-width:410px;background:rgba(255,255,255,.06);border:1px solid rgba(255,255,255,.16);border-radius:28px;padding:24px;backdrop-filter:blur(22px);-webkit-backdrop-filter:blur(22px);box-shadow:0 24px 60px rgba(0,0,0,.5)}
.brand{display:flex;align-items:center;gap:12px;margin-bottom:18px}
.logo{width:44px;height:44px;border-radius:14px;background:linear-gradient(135deg,#60b8ff,#2563eb);display:flex;align-items:center;justify-content:center;font-weight:800;font-size:19px;color:#fff;box-shadow:0 8px 22px rgba(96,184,255,.35)}
h1{font-size:21px;font-weight:700;letter-spacing:-.02em}
.sub{font-size:13px;color:rgba(255,255,255,.65);margin-top:2px}
.tabs{display:grid;grid-template-columns:1fr 1fr;gap:6px;background:rgba(255,255,255,.07);padding:4px;border-radius:999px;margin-bottom:18px}
.tab{border:none;background:transparent;color:rgba(255,255,255,.7);font-size:14px;font-weight:600;padding:10px 12px;border-radius:999px;cursor:pointer;transition:.2s}
.tab.on{background:rgba(96,184,255,.28);color:#fff;box-shadow:0 2px 10px rgba(0,0,0,.22)}
.btn{width:100%;border:none;border-radius:16px;padding:14px 16px;font-size:15px;font-weight:700;cursor:pointer;transition:transform .14s,opacity .14s}
.btn:active{transform:scale(.97)}
.btn-bell{background:linear-gradient(135deg,#22c55e,#16a34a);color:#fff;margin-bottom:14px;box-shadow:0 10px 26px rgba(34,197,94,.28)}
.btn-send{background:linear-gradient(135deg,#60b8ff,#2563eb);color:#fff;margin-top:10px;box-shadow:0 10px 26px rgba(96,184,255,.26)}
.chips{display:flex;flex-wrap:wrap;gap:7px;margin-bottom:12px}
.chip{border:1px solid rgba(255,255,255,.16);background:rgba(255,255,255,.07);color:#e2e8f0;padding:8px 12px;border-radius:999px;font-size:12.5px;font-weight:600;cursor:pointer}
.chip:active{background:rgba(96,184,255,.3)}
label{display:block;font-size:12px;font-weight:600;color:rgba(255,255,255,.62);margin:10px 0 6px}
input,textarea{width:100%;border:1px solid rgba(255,255,255,.16);background:rgba(0,0,0,.28);color:#fff;border-radius:14px;padding:12px 14px;font-size:15px;outline:none;font-family:inherit}
input:focus,textarea:focus{border-color:#60b8ff}
textarea{min-height:84px;resize:none}
.msg{margin-top:12px;padding:11px 14px;border-radius:14px;font-size:13.5px;font-weight:600;display:none}
.msg.ok{display:block;background:rgba(34,197,94,.2);border:1px solid rgba(34,197,94,.45);color:#bbf7d0}
.msg.err{display:block;background:rgba(239,68,68,.2);border:1px solid rgba(239,68,68,.45);color:#fecaca}
.hide{display:none}
.foot{margin-top:14px;font-size:11.5px;text-align:center;color:rgba(255,255,255,.45)}
</style>
</head>
<body>
<div class="card">
  <div class="brand">
    <div class="logo">C</div>
    <div>
      <h1>CHARM</h1>
      <div class="sub">Smart Door &amp; Visitor Hub</div>
    </div>
  </div>

  <div class="tabs">
    <button class="tab on" id="tGuest" onclick="setTab('guest')">I'm a Guest</button>
    <button class="tab" id="tOwner" onclick="setTab('owner')">Owner Access</button>
  </div>

  <div id="pGuest">
    <button class="btn btn-bell" id="bRing" onclick="ringBell()">&#128276; Ring Doorbell</button>
    <div class="chips">
      <button class="chip" onclick="quickMsg('I am at the door')">At the door</button>
      <button class="chip" onclick="quickMsg('Left a delivery outside')">Delivery left</button>
      <button class="chip" onclick="quickMsg('Friend stopping by!')">Friend visiting</button>
      <button class="chip" onclick="quickMsg('Please call me when free')">Call me</button>
    </div>
    <label for="gName">Your Name (optional)</label>
    <input id="gName" maxlength="36" placeholder="e.g. Ali / Amazon Delivery"/>
    <label for="gText">Leave a Message</label>
    <textarea id="gText" maxlength="260" placeholder="Type a quick note for the owner..."></textarea>
    <button class="btn btn-send" id="bSend" onclick="sendNote()">Send Message</button>
    <div class="msg" id="gStatus"></div>
  </div>

  <div id="pOwner" class="hide">
    <label for="oPin">Owner 4-Digit PIN</label>
    <input id="oPin" type="password" inputmode="numeric" maxlength="12" placeholder="Enter PIN"/>
    <button class="btn btn-send" onclick="unlockOwner()">Open Full CHARM Studio</button>
    <div class="msg" id="oStatus"></div>
    <div class="foot">Owner tip: You can also open the CHARM iPhone app directly without entering a PIN.</div>
  </div>
</div>
<script>
function setTab(k){
  document.getElementById('pGuest').className=k==='guest'?'':'hide';
  document.getElementById('pOwner').className=k==='owner'?'':'hide';
  document.getElementById('tGuest').className='tab'+(k==='guest'?' on':'');
  document.getElementById('tOwner').className='tab'+(k==='owner'?' on':'');
}
function showMsg(id,txt,ok){
  var e=document.getElementById(id);e.textContent=txt;e.className='msg '+(ok?'ok':'err');
}
function quickMsg(t){document.getElementById('gText').value=t;sendNote();}
function ringBell(){
  var b=document.getElementById('bRing');b.disabled=true;
  fetch('/api/intercom/ring',{method:'POST'}).then(function(){
    showMsg('gStatus','Doorbell rung! The owner has been alerted.',true);
  }).catch(function(){
    showMsg('gStatus','Could not ring — try again.',false);
  }).finally(function(){setTimeout(function(){b.disabled=false;},2000);});
}
function sendNote(){
  var name=document.getElementById('gName').value.trim();
  var text=document.getElementById('gText').value.trim();
  if(!text){showMsg('gStatus','Please type a short message first.',false);return;}
  var b=document.getElementById('bSend');b.disabled=true;
  fetch('/api/guest/message',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({sender:name||'Visitor',text:text})})
  .then(function(r){return r.json();})
  .then(function(d){
    if(d&&d.ok){
      document.getElementById('gText').value='';
      showMsg('gStatus','Message sent straight to the owner!',true);
    }else{showMsg('gStatus','Could not deliver message.',false);}
  }).catch(function(){showMsg('gStatus','Connection dropped — try again.',false);})
  .finally(function(){b.disabled=false;});
}
function unlockOwner(){
  var pin=document.getElementById('oPin').value.trim();
  fetch('/api/portal/verify',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({pin:pin})})
  .then(function(r){return r.json();})
  .then(function(d){
    if(d&&d.ok){window.location.href='http://192.168.4.1/';}
    else{showMsg('oStatus','Wrong PIN. Try again.',false);}
  }).catch(function(){showMsg('oStatus','Could not verify PIN.',false);});
}
</script>
</body>
</html>)HTML";

static esp_err_t portalSendJson(httpd_req_t *req, const String &json, int status = 200) {
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  if (status == 400) httpd_resp_set_status(req, "400 Bad Request");
  else if (status == 403) httpd_resp_set_status(req, "403 Forbidden");
  httpd_resp_set_type(req, "application/json");
  return httpd_resp_send(req, json.c_str(), json.length());
}

static esp_err_t hGuestPortalPage(httpd_req_t *req) {
  httpd_resp_set_type(req, "text/html; charset=utf-8");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  return httpd_resp_send(req, PUCK_GUEST_PORTAL_HTML, strlen_P(PUCK_GUEST_PORTAL_HTML));
}

static esp_err_t hCaptiveProbe(httpd_req_t *req) {
  if (!g_puck.captivePortalOn) {
    if (strstr(req->uri, "204") != nullptr) {
      httpd_resp_set_status(req, "204 No Content");
      return httpd_resp_send(req, "", 0);
    }
    httpd_resp_set_type(req, "text/html; charset=utf-8");
    return httpd_resp_sendstr(req, "<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>");
  }
  return hGuestPortalPage(req);
}

static esp_err_t hCaptive404Handler(httpd_req_t *req, httpd_err_code_t) {
  if (strncmp(req->uri, "/api/", 5) == 0) {
    return portalSendJson(req, "{\"err\":\"not_found\"}", 404);
  }
  if (g_puck.captivePortalOn) {
    httpd_resp_set_status(req, "302 Found");
    httpd_resp_set_hdr(req, "Location", "http://192.168.4.1/guest");
    return httpd_resp_send(req, "", 0);
  }
  return httpd_resp_send_404(req);
}

static esp_err_t hGuestMessagesGet(httpd_req_t *req) {
  return portalSendJson(req, buildGuestMessagesJson());
}

static esp_err_t hGuestMessagePost(httpd_req_t *req) {
  size_t len = min((size_t)req->content_len, (size_t)1024);
  char buf[1025] = {0};
  size_t got = 0;
  while (got < len) {
    int r = httpd_req_recv(req, buf + got, len - got);
    if (r <= 0) break;
    got += (size_t)r;
  }
  buf[got] = '\0';
  JsonDocument doc;
  if (deserializeJson(doc, buf) != DeserializationError::Ok) {
    return portalSendJson(req, "{\"ok\":false,\"err\":\"bad_json\"}", 400);
  }
  String sender = doc["sender"] | "Visitor";
  String text = doc["text"] | "";
  uint32_t nid = addGuestMessage(sender, text);
  if (nid == 0) return portalSendJson(req, "{\"ok\":false,\"err\":\"empty_message\"}", 400);
  return portalSendJson(req, "{\"ok\":true,\"id\":" + String(nid) + "}");
}

static esp_err_t hGuestMessagesClear(httpd_req_t *req) {
  g_guestMsgCount = 0;
  saveGuestMessagesToFS();
  return portalSendJson(req, "{\"ok\":true}");
}

static esp_err_t hPortalVerify(httpd_req_t *req) {
  size_t len = min((size_t)req->content_len, (size_t)256);
  char buf[257] = {0};
  size_t got = 0;
  while (got < len) {
    int r = httpd_req_recv(req, buf + got, len - got);
    if (r <= 0) break;
    got += (size_t)r;
  }
  buf[got] = '\0';
  JsonDocument doc;
  if (deserializeJson(doc, buf) != DeserializationError::Ok) {
    return portalSendJson(req, "{\"ok\":false}", 400);
  }
  String pin = doc["pin"] | "";
  pin.trim();
  bool ok = (pin == g_puck.ownerPin);
  return portalSendJson(req, ok ? "{\"ok\":true}" : "{\"ok\":false}", ok ? 200 : 403);
}

static esp_err_t hPortalConfig(httpd_req_t *req) {
  size_t len = min((size_t)req->content_len, (size_t)512);
  char buf[513] = {0};
  size_t got = 0;
  while (got < len) {
    int r = httpd_req_recv(req, buf + got, len - got);
    if (r <= 0) break;
    got += (size_t)r;
  }
  buf[got] = '\0';
  JsonDocument doc;
  if (deserializeJson(doc, buf) != DeserializationError::Ok) {
    return portalSendJson(req, "{\"ok\":false}", 400);
  }
  bool nextOn = doc["captive_portal"].is<bool>() ? doc["captive_portal"].as<bool>() : g_puck.captivePortalOn;
  String nextPin = doc["owner_pin"].is<const char *>() ? String(doc["owner_pin"].as<const char *>()) : g_puck.ownerPin;
  nextPin.trim();
  if (nextPin.length() < 4) nextPin = g_puck.ownerPin;
  savePuckPortalPrefs(nextOn, nextPin);
  startCaptiveDnsIfNeeded();
  return portalSendJson(req, "{\"ok\":true,\"captive_portal\":" + String(g_puck.captivePortalOn ? "true" : "false") + "}");
}
