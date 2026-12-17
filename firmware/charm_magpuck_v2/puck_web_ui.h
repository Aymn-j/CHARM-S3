#pragma once
/*
 * CHARM MagPuck v2.0 — Standalone Mobile-First Apple Liquid Glass PWA (PROGMEM)
 * Zero laptop & zero CDN required: installs cleanly on iPhone / Android Home Screen.
 */
#include <Arduino.h>

static const char PUCK_MANIFEST_JSON[] PROGMEM = R"JSON({
  "name": "CHARM MagPuck",
  "short_name": "CHARM Puck",
  "start_url": "/",
  "display": "standalone",
  "background_color": "#070a14",
  "theme_color": "#0b1020",
  "icons": [{"src": "/icon.svg", "sizes": "any", "type": "image/svg+xml", "purpose": "any maskable"}]
})JSON";

static const char PUCK_ICON_SVG[] PROGMEM = R"SVG(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0%" stop-color="#38bdf8"/><stop offset="55%" stop-color="#8b5cf6"/><stop offset="100%" stop-color="#34d399"/>
  </linearGradient></defs>
  <rect width="128" height="128" rx="30" fill="#0b1020"/>
  <circle cx="64" cy="64" r="42" fill="none" stroke="url(#g)" stroke-width="8"/>
  <circle cx="64" cy="64" r="18" fill="url(#g)"/>
</svg>)SVG";

static const char PUCK_INDEX_HTML[] PROGMEM = R"HTML(<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover,user-scalable=no"/>
<meta name="apple-mobile-web-app-capable" content="yes"/>
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent"/>
<meta name="theme-color" content="#070a14"/>
<link rel="manifest" href="/manifest.json"/>
<link rel="icon" href="/icon.svg"/>
<link rel="apple-touch-icon" href="/icon.svg"/>
<title>CHARM MagPuck</title>
<style>
:root{
  --bg:#060913;--card:rgba(17,22,38,.74);--bdr:rgba(255,255,255,.13);
  --hi:rgba(255,255,255,.26);--t1:#f8fafc;--t2:rgba(241,245,249,.65);
  --acc:#38bdf8;--em:#34d399;--vio:#a78bfa;--rose:#fb7185;--amb:#fbbf24;
}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html,body{margin:0;padding:0;min-height:100%;background:radial-gradient(circle at 18% 8%,#1a1442 0%,#090e1e 42%,#05070f 100%);color:var(--t1);font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display","Segoe UI",Roboto,sans-serif;overflow-x:hidden}
body{padding:env(safe-area-inset-top) 12px calc(86px + env(safe-area-inset-bottom)) 12px}
.wrap{max-width:680px;margin:0 auto}
.top{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:10px 2px 12px}
.brand{display:flex;align-items:center;gap:9px}
.logo{width:34px;height:34px;border-radius:11px;background:linear-gradient(135deg,#38bdf8,#8b5cf6,#34d399);display:grid;place-items:center;font-weight:900;font-size:15px;color:#05070f;box-shadow:0 6px 20px rgba(56,189,248,.35)}
.btitle{font-weight:800;font-size:15px;letter-spacing:-.2px;display:flex;align-items:center;gap:6px}
.tag{font-size:9px;font-family:ui-monospace,monospace;padding:2px 6px;border-radius:99px;background:rgba(56,189,248,.16);border:1px solid rgba(56,189,248,.34);color:#bae6fd}
.bsub{font-size:10.5px;color:var(--t2);font-family:ui-monospace,monospace}
.pill{display:inline-flex;align-items:center;gap:6px;padding:6px 10px;border-radius:99px;background:rgba(255,255,255,.07);border:1px solid var(--bdr);font-size:10.5px;font-family:ui-monospace,monospace;color:var(--t1)}
.dot{width:7px;height:7px;border-radius:99px;background:#64748b}
.dot.on{background:var(--em);box-shadow:0 0 10px var(--em)}
.dot.warn{background:var(--amb)}
.card{background:var(--card);border:1px solid var(--bdr);border-top-color:var(--hi);border-radius:22px;padding:14px;margin-bottom:12px;backdrop-filter:blur(26px) saturate(180%);-webkit-backdrop-filter:blur(26px) saturate(180%);box-shadow:0 16px 38px rgba(0,0,0,.45)}
.hrow{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:10px}
.lbl{font-size:10px;font-weight:700;letter-spacing:.14em;text-transform:uppercase;color:var(--t2);font-family:ui-monospace,monospace}
.vf{position:relative;width:100%;aspect-ratio:4/3;border-radius:16px;overflow:hidden;background:#03050a;border:1px solid rgba(255,255,255,.1)}
.vf img{width:100%;height:100%;object-fit:cover;display:block}
.vf-hud{position:absolute;left:10px;right:10px;top:10px;display:flex;justify-content:space-between;pointer-events:none}
.vf-chip{padding:4px 8px;border-radius:99px;background:rgba(6,9,19,.66);border:1px solid rgba(255,255,255,.16);font:600 10px ui-monospace,monospace;color:#e2e8f0}
.shutter-bar{display:flex;align-items:center;justify-content:space-around;padding:12px 4px 4px}
.shutter{width:66px;height:66px;border-radius:99px;border:3px solid rgba(255,255,255,.85);background:rgba(255,255,255,.14);padding:5px;cursor:pointer;transition:.15s}
.shutter:active{transform:scale(.92)}
.shutter span{display:block;width:100%;height:100%;border-radius:99px;background:#fff}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;padding:8px 12px;border-radius:13px;border:1px solid var(--bdr);background:rgba(255,255,255,.08);color:var(--t1);font-size:12px;font-weight:600;cursor:pointer;transition:.15s}
.btn:active{transform:scale(.97)}
.btn.em{background:rgba(52,211,153,.2);border-color:rgba(52,211,153,.48);color:#d1fae5}
.btn.vio{background:linear-gradient(135deg,rgba(139,92,246,.38),rgba(56,189,248,.28));border-color:rgba(167,139,250,.5)}
.btn.rose{background:rgba(244,63,94,.2);border-color:rgba(251,113,133,.48);color:#ffe4e6}
.btn.sm{padding:6px 10px;font-size:11px;border-radius:10px}
.row{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.grid2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}
.grid3{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}
.inp{width:100%;padding:9px 11px;border-radius:12px;border:1px solid var(--bdr);background:rgba(0,0,0,.38);color:var(--t1);font-size:12.5px;outline:none}
.inp:focus{border-color:var(--acc)}
/* Apple Liquid Glass Range Slider */
.sl-wrap{position:relative;flex:1;height:28px;display:flex;align-items:center}
.sl-track{position:relative;width:100%;height:7px;border-radius:99px;background:rgba(255,255,255,.12);overflow:hidden}
.sl-fill{height:100%;border-radius:99px;background:linear-gradient(90deg,#34d399,#38bdf8,#a78bfa)}
.sl-wrap input[type=range]{position:absolute;inset:0;width:100%;margin:0;opacity:0;cursor:pointer}
.sl-thumb{position:absolute;top:50%;width:20px;height:20px;border-radius:99px;background:linear-gradient(180deg,#fff,#cbd5e1);box-shadow:0 3px 10px rgba(0,0,0,.55);transform:translate(-50%,-50%);pointer-events:none}
.st-card{padding:11px;border-radius:16px;border:1px solid var(--bdr);background:rgba(0,0,0,.32);display:flex;flex-direction:column;justify-content:space-between;gap:8px}
.st-card.on{border-color:rgba(52,211,153,.55);background:rgba(16,185,129,.14);box-shadow:0 0 20px rgba(52,211,153,.16)}
.st-name{font-size:12.5px;font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.st-sub{font-size:10.5px;color:var(--t2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.gal-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}
.gal-item{border-radius:14px;overflow:hidden;border:1px solid var(--bdr);background:rgba(0,0,0,.4)}
.gal-item img{width:100%;aspect-ratio:4/3;object-fit:cover;display:block}
.gal-meta{padding:7px 8px;display:flex;align-items:center;justify-content:space-between;gap:4px;font:10px ui-monospace,monospace;color:var(--t2)}
.stat{padding:9px;border-radius:13px;background:rgba(255,255,255,.04);border:1px solid rgba(255,255,255,.07);text-align:center}
.stat b{display:block;font-size:14px;color:#fff;font-variant-numeric:tabular-nums}
.stat span{font:9.5px ui-monospace,monospace;color:var(--t2);text-transform:uppercase}
.list-row{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:8px 10px;border-radius:12px;background:rgba(255,255,255,.04);border:1px solid rgba(255,255,255,.08);margin-top:6px;cursor:pointer}
.list-row:hover{background:rgba(255,255,255,.09)}
.ch-bars{display:grid;grid-template-columns:repeat(13,1fr);gap:3px;height:56px;align-items:end;padding:6px;border-radius:12px;background:rgba(0,0,0,.38);border:1px solid rgba(255,255,255,.08)}
.ch-col{display:flex;flex-direction:column;align-items:center;height:100%;justify-content:flex-end;gap:2px}
.ch-bar{width:100%;border-radius:4px 4px 1px 1px;background:linear-gradient(180deg,#38bdf8,#8b5cf6);min-height:3px}
.ch-col span{font:8.5px ui-monospace,monospace;color:var(--t2)}
canvas.spec{width:100%;height:70px;border-radius:14px;background:rgba(0,0,0,.45);border:1px solid rgba(255,255,255,.09);display:block}
.dock{position:fixed;left:50%;bottom:max(10px,env(safe-area-inset-bottom));transform:translateX(-50%);z-index:50;display:flex;gap:4px;padding:5px;border-radius:99px;background:linear-gradient(180deg,rgba(255,255,255,.16),rgba(14,18,30,.84));border:1px solid rgba(255,255,255,.22);border-top-color:rgba(255,255,255,.4);backdrop-filter:blur(30px) saturate(200%);-webkit-backdrop-filter:blur(30px) saturate(200%);box-shadow:0 16px 40px rgba(0,0,0,.62)}
.dock button{border:0;background:transparent;color:var(--t2);padding:8px 13px;border-radius:99px;font-size:12px;font-weight:700;cursor:pointer;white-space:nowrap}
.dock button.act{background:rgba(255,255,255,.18);color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.35)}
.pane{display:none}.pane.act{display:block}
.toast{position:fixed;left:50%;top:max(14px,env(safe-area-inset-top));transform:translateX(-50%);z-index:99;padding:9px 15px;border-radius:99px;background:rgba(15,23,42,.92);border:1px solid rgba(56,189,248,.45);color:#fff;font-size:12px;font-weight:600;display:none;box-shadow:0 12px 30px rgba(0,0,0,.55)}
</style>
</head>
<body>
<div id="toast" class="toast"></div>
<div class="wrap">
  <header class="top">
    <div class="brand">
      <div class="logo">C</div>
      <div>
        <div class="btitle">CHARM MagPuck <span class="tag">v2.0 STANDALONE</span></div>
        <div id="bsub" class="bsub">Connecting to ESP32-S3…</div>
      </div>
    </div>
    <div class="pill"><span id="wdot" class="dot"></span><span id="wip">—</span></div>
  </header>

  <!-- TAB 1: CAMERA -->
  <section id="pane-cam" class="pane act">
    <div class="card">
      <div class="vf">
        <img id="vfImg" alt="Live Viewfinder"/>
        <div class="vf-hud">
          <span id="vfFps" class="vf-chip">LIVE · — FPS</span>
          <span id="vfSens" class="vf-chip">OV3660 · 3.15MP</span>
        </div>
      </div>
      <div class="shutter-bar">
        <button class="btn sm" id="btnSentry" onclick="toggleSentry()">Sentry: OFF</button>
        <button class="shutter" onclick="takePhoto()" title="Capture 3.15MP Photo"><span></span></button>
        <button class="btn sm" onclick="toggleStream()" id="btnStream">Pause</button>
      </div>
      <div id="lastSnapWrap" style="display:none;margin-top:8px" class="row">
        <a id="lastSnapLink" class="btn em sm" style="flex:1" download>Download Latest 3.15MP Photo</a>
      </div>
    </div>

    <div class="card">
      <div class="hrow"><span class="lbl">Optics &amp; Night Vision</span><span id="irVal" class="lbl">IR 0</span></div>
      <div class="row" style="margin-bottom:10px">
        <span class="lbl" style="width:46px">IR 940</span>
        <div class="sl-wrap">
          <div class="sl-track"><div id="irFill" class="sl-fill" style="width:0%"></div></div>
          <input type="range" id="irSl" min="0" max="255" value="0" oninput="setIrUi(this.value)" onchange="postCam({ir:Number(this.value)})"/>
          <div id="irTh" class="sl-thumb" style="left:0%"></div>
        </div>
      </div>
      <div class="row" style="margin-bottom:10px">
        <span class="lbl" style="width:46px">EV</span>
        <div class="row" style="flex:1">
          <button class="btn sm" onclick="postCam({exp:-2})">-2</button>
          <button class="btn sm" onclick="postCam({exp:-1})">-1</button>
          <button class="btn sm" onclick="postCam({exp:0})">0</button>
          <button class="btn sm" onclick="postCam({exp:1})">+1</button>
          <button class="btn sm" onclick="postCam({exp:2})">+2</button>
        </div>
      </div>
      <div class="row">
        <button class="btn sm" onclick="postCam({hmirror:1})">Flip H</button>
        <button class="btn sm" onclick="postCam({vflip:1})">Flip V</button>
        <button class="btn sm" onclick="postCam({res:'vga'})">VGA</button>
        <button class="btn sm" onclick="postCam({res:'svga'})">SVGA</button>
        <button class="btn sm" onclick="postCam({chime:1})">Chime</button>
      </div>
    </div>
  </section>

  <!-- TAB 2: STANDALONE RADIO & AUDIO -->
  <section id="pane-rad" class="pane">
    <div class="card">
      <div class="hrow">
        <div>
          <span id="radBadge" class="tag">STANDBY · MAX98357A</span>
          <div id="radTitle" style="font-size:15px;font-weight:800;margin-top:4px">Standalone ESP32 Radio</div>
          <div id="radSub" class="bsub">Direct HTTPS MP3 on ESP32 (Zero Laptop)</div>
        </div>
        <button id="btnRadStop" class="btn rose sm" style="display:none" onclick="stopRadio()">Stop</button>
      </div>
      <canvas id="specCv" class="spec"></canvas>
      <div class="row" style="margin-top:11px">
        <span class="lbl" style="width:32px">VOL</span>
        <div class="sl-wrap">
          <div class="sl-track"><div id="volFill" class="sl-fill" style="width:78%"></div></div>
          <input type="range" id="volSl" min="0" max="100" value="78" oninput="setVolUi(this.value)" onchange="postVol(this.value)"/>
          <div id="volTh" class="sl-thumb" style="left:78%"></div>
        </div>
        <span id="volLbl" class="lbl" style="width:34px;text-align:right">78%</span>
      </div>
    </div>

    <div class="card">
      <div class="hrow"><span class="lbl">24/7 Quran &amp; Global Radio</span></div>
      <div id="presetGrid" class="grid2"></div>
      <div class="row" style="margin-top:10px">
        <input id="custUrl" class="inp" style="flex:1" placeholder="Custom MP3 https:// stream URL..."/>
        <button class="btn vio sm" onclick="playCustomRadio()">Tune</button>
      </div>
    </div>

    <div class="card">
      <div class="hrow"><span class="lbl">Offline Flash / SD Audio (/audio)</span><button class="btn sm" onclick="loadAudioFiles()">Refresh</button></div>
      <div id="audioList" class="bsub">Drop .mp3 files into /audio on MicroSD or FFat.</div>
    </div>
  </section>

  <!-- TAB 3: LOCAL PHOTO VAULT -->
  <section id="pane-gal" class="pane">
    <div class="card">
      <div class="hrow">
        <div>
          <span class="lbl">On-Device Vault (<span id="stMode">—</span>)</span>
          <div id="stUsage" class="bsub">—</div>
        </div>
        <button class="btn sm" onclick="loadGallery()">Refresh</button>
      </div>
      <div id="galGrid" class="gal-grid"></div>
    </div>
  </section>

  <!-- TAB 4: WIFI / BLE / PASSIVE RF LAB -->
  <section id="pane-net" class="pane">
    <div class="card">
      <div class="hrow"><span class="lbl">Hardware Telemetry</span></div>
      <div class="grid3">
        <div class="stat"><b id="tPsram">—</b><span>Free PSRAM</span></div>
        <div class="stat"><b id="tHeap">—</b><span>Free Heap</span></div>
        <div class="stat"><b id="tRssi">—</b><span>Wi-Fi RSSI</span></div>
      </div>
    </div>

    <div class="card">
      <div class="hrow">
        <span class="lbl">Wi-Fi / Hotspot &amp; 2.4GHz Survey</span>
        <button class="btn vio sm" id="btnWifiScan" onclick="scanWifi()">Scan 2.4 GHz</button>
      </div>
      <div id="chBars" class="ch-bars"></div>
      <div id="wifiList" style="margin-top:8px"></div>
      <div style="margin-top:10px;display:flex;flex-direction:column;gap:7px">
        <input id="wSsid" class="inp" placeholder="Home Wi-Fi or iPhone Hotspot Name (SSID)"/>
        <input id="wPass" class="inp" type="password" placeholder="Wi-Fi Password"/>
        <button class="btn em" onclick="saveWifi()">Save &amp; Connect Wi-Fi</button>
      </div>
    </div>

    <div class="card">
      <div class="hrow">
        <span class="lbl">BLE 5.0 Shutter &amp; Presence Radar</span>
        <span id="bleSt" class="tag">OFF</span>
      </div>
      <div class="row" style="margin-bottom:9px">
        <button class="btn sm" onclick="setBleMode(0)">Off</button>
        <button class="btn vio sm" onclick="setBleMode(1)">Phone Shutter (HID)</button>
        <button class="btn em sm" onclick="setBleMode(2)">Presence Radar</button>
      </div>
      <div class="bsub" style="margin-bottom:8px">
        HID Mode: Pair <b>CHARM MagPuck</b> in iPhone/Android Bluetooth → press puck button (GPIO 0) to snap phone photos!
      </div>
      <div class="row" style="margin-bottom:8px">
        <input id="bleOwner" class="inp" style="flex:1" placeholder="Owner phone BLE name or MAC for Auto-Disarm"/>
        <button class="btn sm" onclick="saveBleOwner()">Set</button>
        <button class="btn vio sm" id="btnBleScan" onclick="scanBle()">Scan BLE</button>
      </div>
      <div id="bleList"></div>
    </div>
  </section>
</div>

<nav class="dock">
  <button id="tab-cam" class="act" onclick="go('cam')">Camera</button>
  <button id="tab-rad" onclick="go('rad')">Radio</button>
  <button id="tab-gal" onclick="go('gal')">Vault</button>
  <button id="tab-net" onclick="go('net')">RF &amp; BLE</button>
</nav>

<script>
let curTab='cam', streamOn=true, lastSt={}, liveBars=new Array(16).fill(0), smoothBars=new Array(16).fill(0);
const $=id=>document.getElementById(id);
function toast(m){const t=$('toast');t.textContent=m;t.style.display='block';clearTimeout(t._tm);t._tm=setTimeout(()=>t.style.display='none',2800);}
function streamUrl(){return location.protocol+'//'+location.hostname+':81/stream?t='+Date.now();}
function syncStream(){
  const img=$('vfImg');
  if(curTab==='cam' && streamOn){if(!img.src || img.dataset.on!=='1'){img.src=streamUrl();img.dataset.on='1';}}
  else{img.src='';img.dataset.on='0';}
}
function go(t){
  curTab=t;
  ['cam','rad','gal','net'].forEach(k=>{
    $('pane-'+k).classList.toggle('act',k===t);
    $('tab-'+k).classList.toggle('act',k===t);
  });
  syncStream();
  if(t==='gal') loadGallery();
  if(t==='rad'){loadPresets();loadAudioFiles();}
}
function toggleStream(){
  streamOn=!streamOn;
  $('btnStream').textContent=streamOn?'Pause':'Resume';
  syncStream();
}
function setIrUi(v){const p=Math.round((v/255)*100);$('irVal').textContent='IR '+v;$('irFill').style.width=p+'%';$('irTh').style.left=p+'%';}
function setVolUi(v){$('volLbl').textContent=v+'%';$('volFill').style.width=v+'%';$('volTh').style.left=v+'%';}
async function postJson(url,body){
  const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body||{})});
  if(!r.ok) throw new Error(await r.text());
  return r.json();
}
async function postCam(p){try{await postJson('/api/camera',p);toast('Updated optics');}catch(e){toast('Err: '+e.message);}}
async function postVol(v){try{await postJson('/api/speaker/volume',{volume:Number(v)});}catch(e){}}
async function takePhoto(){
  toast('Capturing 3.15MP photo…');
  try{
    const r=await fetch('/api/capture?save=1');
    if(!r.ok) throw new Error('Capture failed');
    const saved=r.headers.get('X-Saved-File')||'charm_photo.jpg';
    const blob=await r.blob();
    const u=URL.createObjectURL(blob);
    $('lastSnapLink').href=u;
    $('lastSnapLink').download=saved;
    $('lastSnapLink').textContent='Save '+saved+' to Phone';
    $('lastSnapWrap').style.display='flex';
    toast('Saved '+saved+' to puck vault!');
  }catch(e){toast(e.message);}
}
async function toggleSentry(){
  const next=!lastSt.sentry_armed;
  try{await postJson('/api/sentry',{armed:next});toast(next?'Motion Sentry ARMED':'Sentry disarmed');pollStatus();}catch(e){toast(e.message);}
}
let presetsLoaded=false;
async function loadPresets(){
  if(presetsLoaded) return;
  try{
    const list=await (await fetch('/api/radio/presets')).json();
    presetsLoaded=true;
    $('presetGrid').innerHTML=list.map(p=>`
      <div class="st-card" id="st-${p.id}">
        <div><div class="st-name">${p.name}</div><div class="st-sub">${p.sub}</div></div>
        <button class="btn sm" onclick="playRadio('${p.url.replace(/'/g,"\\'")}','${p.name.replace(/'/g,"\\'")}')">▶ Play on Puck</button>
      </div>`).join('');
  }catch(e){}
}
async function playRadio(url,name){
  toast('Tuning '+name+'…');
  try{await postJson('/api/radio/play',{url,name});pollStatus();}catch(e){toast(e.message);}
}
function playCustomRadio(){const u=$('custUrl').value.trim();if(u) playRadio(u,'Custom Stream');}
async function stopRadio(){await postJson('/api/radio/stop',{});toast('Radio stopped');pollStatus();}
async function loadAudioFiles(){
  try{
    const list=await (await fetch('/api/audio/list')).json();
    if(!list.length){$('audioList').innerHTML='<span class="bsub">No local .mp3 files in /audio yet.</span>';return;}
    $('audioList').innerHTML=list.map(f=>`<div class="list-row" onclick="playRadio('file:///audio/${f.name}','${f.name}')"><span>🎵 ${f.name}</span><span class="bsub">${Math.round(f.size/1024)} KB</span></div>`).join('');
  }catch(e){}
}
async function loadGallery(){
  try{
    const list=await (await fetch('/api/gallery')).json();
    if(!list.length){$('galGrid').innerHTML='<div class="bsub" style="grid-column:1/-1;padding:18px;text-align:center">No saved photos yet. Tap the shutter button!</div>';return;}
    list.reverse();
    $('galGrid').innerHTML=list.map(f=>`
      <div class="gal-item">
        <a href="/api/photo?name=${encodeURIComponent(f.name)}" target="_blank"><img loading="lazy" src="/api/photo?name=${encodeURIComponent(f.name)}"/></a>
        <div class="gal-meta">
          <span>${f.name.replace('.jpg','')}</span>
          <span class="row" style="gap:4px">
            <a class="btn sm" style="padding:3px 7px" href="/api/photo?name=${encodeURIComponent(f.name)}" download="${f.name}">↓</a>
            <button class="btn rose sm" style="padding:3px 7px" onclick="delPhoto('${f.name}')">✕</button>
          </span>
        </div>
      </div>`).join('');
  }catch(e){}
}
async function delPhoto(nm){await fetch('/api/photo?name='+encodeURIComponent(nm),{method:'DELETE'});toast('Deleted '+nm);loadGallery();}
async function scanWifi(){
  $('btnWifiScan').textContent='Scanning…';
  try{
    const list=await (await fetch('/api/wifi/scan')).json();
    const chCnt=new Array(14).fill(0);
    list.forEach(n=>{if(n.ch>=1&&n.ch<=13) chCnt[n.ch]++;});
    const mx=Math.max(1,...chCnt);
    $('chBars').innerHTML=chCnt.slice(1).map((c,i)=>`<div class="ch-col"><div class="ch-bar" style="height:${Math.round((c/mx)*100)}%"></div><span>${i+1}</span></div>`).join('');
    $('wifiList').innerHTML=list.map(n=>`<div class="list-row" onclick="$('wSsid').value='${n.ssid.replace(/'/g,"\\'")}'"><span><b>${n.ssid||'(hidden)'}</b> <span class="bsub">Ch ${n.ch}</span></span><span class="tag">${n.rssi} dBm</span></div>`).join('');
  }catch(e){toast('Scan failed');}
  $('btnWifiScan').textContent='Scan 2.4 GHz';
}
async function saveWifi(){
  const ssid=$('wSsid').value.trim(), pass=$('wPass').value;
  if(!ssid){toast('Enter Wi-Fi name');return;}
  toast('Connecting to '+ssid+'…');
  try{const r=await postJson('/api/wifi/config',{ssid,pass});toast('Connected! IP: '+r.ip);}catch(e){toast(e.message);}
}
async function setBleMode(m){try{await postJson('/api/ble',{mode:m});toast('BLE updated');pollStatus();}catch(e){toast(e.message);}}
async function saveBleOwner(){try{await postJson('/api/ble',{owner:$('bleOwner').value.trim()});toast('Saved Auto-Disarm owner');}catch(e){toast(e.message);}}
async function scanBle(){
  $('btnBleScan').textContent='Scanning…';
  try{
    const list=await (await fetch('/api/ble/scan')).json();
    $('bleList').innerHTML=list.map(d=>`<div class="list-row" onclick="$('bleOwner').value='${(d.name!=='Unnamed BLE'?d.name:d.addr).replace(/'/g,"\\'")}'"><span>${d.owner?'🛡️ ':''}<b>${d.name}</b> <span class="bsub">${d.addr}</span></span><span class="tag">${d.rssi} dBm</span></div>`).join('')||'<div class="bsub">No BLE devices found.</div>';
  }catch(e){toast('BLE scan error');}
  $('btnBleScan').textContent='Scan BLE';
}
async function pollStatus(){
  try{
    const s=await (await fetch('/api/status')).json();
    lastSt=s;
    $('wdot').className='dot '+(s.wifi_sta?'on':'warn');
    $('wip').textContent=s.ip||'AP';
    $('bsub').textContent=(s.sensor||'OV3660')+' · '+(s.wifi_sta?'STA ':'AP ')+(s.storage||'ffat');
    $('vfFps').textContent='LIVE · '+(s.fps||0)+' FPS';
    $('vfSens').textContent=(s.sensor||'OV3660')+' · 3.15MP';
    $('btnSentry').textContent=s.sentry_armed?(s.sentry_disarmed_ble?'Sentry: PAUSED (BLE)':'Sentry: ARMED'):'Sentry: OFF';
    $('btnSentry').className='btn sm '+(s.sentry_armed?(s.sentry_disarmed_ble?'vio':'rose'):'');
    $('tPsram').textContent=(s.psram_free_kb||0)+' KB';
    $('tHeap').textContent=(s.heap_free_kb||0)+' KB';
    $('tRssi').textContent=(s.rssi||0)+' dBm';
    $('stMode').textContent=s.storage||'ffat';
    $('stUsage').textContent=(s.storage_used_kb||0)+' / '+(s.storage_total_kb||0)+' KB used';
    const bNames=['OFF','HID SHUTTER','PRESENCE RADAR'];
    $('bleSt').textContent=bNames[s.ble_mode||0]+(s.ble_connected?' · PAIRED':'');
    if(s.ble_owner && !$('bleOwner').matches(':focus')) $('bleOwner').value=s.ble_owner;
    if(!$('volSl').matches(':active')){ $('volSl').value=s.volume??78; setVolUi(s.volume??78); }
    $('radBadge').textContent=s.radio_buffering?'CONNECTING STREAM…':(s.radio_playing?'ON AIR · MAX98357A':'STANDBY · MAX98357A');
    $('radTitle').textContent=s.radio_playing?(s.radio_title||'Live Radio'):'Standalone ESP32 Radio';
    $('radSub').textContent=s.radio_error||(s.radio_playing?'Streaming 24kHz directly on ESP32':'Direct HTTPS MP3 on ESP32 (Zero Laptop)');
    $('btnRadStop').style.display=s.radio_playing?'inline-flex':'none';
    if(Array.isArray(s.bars)&&s.bars.length===16) liveBars=s.bars;
  }catch(e){}
}
function drawSpec(){
  requestAnimationFrame(drawSpec);
  if(curTab!=='rad') return;
  const cv=$('specCv');if(!cv) return;
  const r=cv.getBoundingClientRect(),W=Math.max(200,r.width),H=Math.max(54,r.height);
  if(cv.width!==Math.round(W*2)){cv.width=Math.round(W*2);cv.height=Math.round(H*2);}
  const ctx=cv.getContext('2d');ctx.setTransform(2,0,0,2,0,0);ctx.clearRect(0,0,W,H);
  const slot=(W-16)/16,bw=Math.max(3,slot-3);
  for(let i=0;i<16;i++){
    const tgt=lastSt.radio_playing?Math.max(5,liveBars[i]||5):4;
    smoothBars[i]=smoothBars[i]*0.65+tgt*0.35;
    const bh=(smoothBars[i]/100)*(H-18),x=8+i*slot+(slot-bw)/2,y=H-8-bh;
    const g=ctx.createLinearGradient(0,y,0,H-8);
    g.addColorStop(0,`hsla(${155+i*7},92%,68%,.85)`);g.addColorStop(1,`hsla(${165+i*7},85%,45%,.18)`);
    ctx.fillStyle=g;ctx.beginPath();ctx.roundRect(x,y,bw,bh,3);ctx.fill();
  }
}
syncStream();pollStatus();setInterval(pollStatus,1200);requestAnimationFrame(drawSpec);
</script>
</body>
</html>)HTML";
