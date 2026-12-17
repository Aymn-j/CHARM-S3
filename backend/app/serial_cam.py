"""USB-CDC high-speed binary receiver + Wi-Fi camera poll + 3s Live Photo ring buffer."""
from __future__ import annotations

import base64
import json
import struct
import threading
import time
import urllib.parse
import urllib.request
from collections import deque
from typing import Any, Callable

import serial
from serial.tools import list_ports

from .config import SERIAL_BAUD, SERIAL_PORT, WIFI_CAM_URL

MAGIC = b"CHRM"
HDR_FMT = "<4sBBHHH I".replace(" ", "")
HDR_SIZE = struct.calcsize(HDR_FMT)  # 16 bytes

PKT_LIVE_JPEG = 0x01
PKT_HERO_JPEG = 0x02
PKT_BURST_JPEG = 0x03
PKT_AUDIO_PCM = 0x04
PKT_RAW_YUV422 = 0x05
PKT_STATUS_JSON = 0x10
PKT_EVENT_JSON = 0x11
PKT_AUDIO_CRED = 0x12
CRED_FMT = "<IIIHH"
CRED_SIZE = struct.calcsize(CRED_FMT)  # 16 bytes

USB_VIDS = {0x303A, 0x1A86, 0x10C4, 0x0403}
USB_WORDS = ("espressif", "jtag", "cdc", "usb serial", "usb-serial", "ch340", "cp210", "ftdi")


def find_cam_port() -> str | None:
    if SERIAL_PORT:
        return SERIAL_PORT
    ports = list(list_ports.comports())
    candidates = []
    for p in ports:
        desc = f"{p.description} {p.manufacturer or ''} {p.hwid}".lower()
        if "bluetooth" in desc:
            continue
        # Strongly prioritize Espressif native USB-CDC (0x303A) for DFR1154
        score = (5 if p.vid == 0x303A else (2 if p.vid in USB_VIDS else 0)) + (
            1 if any(w in desc for w in USB_WORDS) else 0
        )
        if score:
            candidates.append((score, p.device))
    if candidates:
        return sorted(candidates, reverse=True)[0][1]
    return None


class CameraHub(threading.Thread):
    daemon = True

    def __init__(self) -> None:
        super().__init__(name="charm-usb-cam")
        self._halt = threading.Event()
        self.paused = threading.Event()
        self.lock = threading.Lock()
        self._tx_lock = threading.Lock()

        self.ser: serial.Serial | None = None
        self.port_name: str | None = None
        self.transport: str = "none"  # "usb" | "wifi" | "none"
        self.wifi_base_url: str = ""
        self.connected: bool = False
        self.status_msg: str = "Waiting for DFRobot ESP32-S3 camera over USB-C..."
        self.telemetry: dict[str, Any] = {}

        self.latest_preview: bytes | None = None
        self.latest_preview_ts: float = 0.0
        self.ring: deque[tuple[float, bytes]] = deque(maxlen=64)  # ~4s pre/post rolling Live buffer
        self.audio_ring: deque[tuple[float, int, bytes]] = deque(maxlen=420)  # ~12s rolling 16kHz mic PCM buffer

        # Capture coordination
        self._hero_event = threading.Event()
        self._hero_bytes: bytes | None = None
        self._burst_event = threading.Event()
        self._burst_frames: list[bytes] = []
        self._burst_dims: tuple[int, int] | None = None
        self._burst_target: int = 0
        self._audio_event = threading.Event()
        self._audio_bytes: bytes | None = None
        self._audio_rate: int = 16000
        self._raw_event = threading.Event()
        self._raw_payload: tuple[int, int, bytes] | None = None

        # Callback when hardware BOOT button fires a capture directly, or continuous Mic/Video streams arrive
        self.on_hardware_capture: Callable[[str], None] | None = None
        self.on_audio_stream: Callable[[bytes, int], None] | None = None
        self.on_video_frame: Callable[[bytes, float], None] | None = None
        self.frame_cond = threading.Condition()

        # Hardware speaker flow-control telemetry (PKT_AUDIO_CRED)
        self.spk_avail_bytes: int = 0
        self.spk_free_bytes: int = 262144
        self.spk_played_samples: int = 0
        self.spk_underruns: int = 0
        self.spk_rx_avail: int = 0
        self.spk_cred_ts: float = 0.0
        self.spk_cred_seq: int = 0
        self.spk_cred_event = threading.Event()

    def stop(self) -> None:
        self._halt.set()
        self._close()
        if threading.current_thread() is not self and self.is_alive():
            self.join(timeout=1.5)

    def pause(self, on: bool) -> None:
        if on:
            self.paused.set()
            self._close()
            self.status_msg = "USB port released for flashing"
        else:
            self.paused.clear()

    def _close(self) -> None:
        try:
            if self.ser and self.ser.is_open:
                self.ser.close()
        except Exception:
            pass
        self.ser = None
        self.transport = "none"
        self.wifi_base_url = ""
        self.connected = False
        self.telemetry = {}

    def _wifi_http_json(self, path: str, body: dict[str, Any] | None = None, timeout: float = 2.5) -> dict[str, Any] | None:
        base = self.wifi_base_url
        if not base:
            return None
        try:
            url = base.rstrip("/") + path
            if body is not None:
                req = urllib.request.Request(
                    url,
                    data=json.dumps(body).encode("utf-8"),
                    headers={"Content-Type": "application/json", "User-Agent": "CHARM-Studio/1.4"},
                    method="POST",
                )
            else:
                req = urllib.request.Request(url, headers={"User-Agent": "CHARM-Studio/1.4"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return json.loads(r.read().decode("utf-8", errors="ignore"))
        except Exception:
            return None

    def _probe_wifi_puck(self) -> tuple[str, dict[str, Any]] | None:
        cands = []
        if WIFI_CAM_URL:
            cands.append(WIFI_CAM_URL.rstrip("/"))
        for fb in ("http://charm.local", "http://192.168.4.1"):
            if fb not in cands:
                cands.append(fb)
        for base in cands:
            try:
                req = urllib.request.Request(base + "/api/status", headers={"User-Agent": "CHARM-Studio/1.4"})
                with urllib.request.urlopen(req, timeout=1.1) as r:
                    if r.status == 200:
                        data = json.loads(r.read().decode("utf-8", errors="ignore"))
                        if isinstance(data, dict) and ("cam_ready" in data or "fw" in data):
                            return base, data
            except Exception:
                continue
        return None

    def _read_wifi_stream(self, base: str) -> None:
        parsed = urllib.parse.urlparse(base)
        host = parsed.hostname or "192.168.4.1"
        scheme = parsed.scheme or "http"
        stream_url = f"{scheme}://{host}:81/stream"
        req = urllib.request.Request(stream_url, headers={"User-Agent": "CHARM-Studio/1.4"})
        last_stat_t = time.time()
        with urllib.request.urlopen(req, timeout=5.0) as resp:
            buf = bytearray()
            while not self._halt.is_set() and not self.paused.is_set():
                if find_cam_port():
                    # USB cable plugged back in -> switch back cleanly to USB-CDC
                    return
                chunk = resp.read(4096)
                if not chunk:
                    break
                buf.extend(chunk)
                while True:
                    soi = buf.find(b"\xff\xd8")
                    if soi < 0:
                        if len(buf) > 4:
                            del buf[:-4]
                        break
                    eoi = buf.find(b"\xff\xd9", soi + 2)
                    if eoi < 0:
                        if soi > 0:
                            del buf[:soi]
                        break
                    jpg = bytes(buf[soi : eoi + 2])
                    del buf[: eoi + 2]
                    if self._is_valid_jpeg(jpg):
                        now = time.time()
                        with self.lock:
                            self.latest_preview = jpg
                            self.latest_preview_ts = now
                            self.ring.append((now, jpg))
                        with self.frame_cond:
                            self.frame_cond.notify_all()
                if time.time() - last_stat_t >= 2.0:
                    last_stat_t = time.time()
                    st = self._wifi_http_json("/api/status", timeout=1.5)
                    if st:
                        self.telemetry = st

    def send_cmd(self, cmd: str) -> bool:
        if self.transport == "wifi" and self.wifi_base_url:
            parts = cmd.strip().split()
            if not parts:
                return False
            op = parts[0].upper()
            arg = parts[1] if len(parts) > 1 else ""
            if op == "PING":
                st = self._wifi_http_json("/api/status", timeout=1.5)
                if st:
                    self.telemetry = st
                    return True
                return False
            if op == "IR":
                return self._wifi_http_json("/api/camera", {"ir": int(arg or 0)}) is not None
            if op == "EXP":
                return self._wifi_http_json("/api/camera", {"exp": int(arg or 0)}) is not None
            if op == "CONTRAST":
                return self._wifi_http_json("/api/camera", {"contrast": int(arg or 0)}) is not None
            if op == "SAT":
                return self._wifi_http_json("/api/camera", {"sat": int(arg or 0)}) is not None
            if op == "BRIGHT":
                return self._wifi_http_json("/api/camera", {"bright": int(arg or 0)}) is not None
            if op == "PREVIEW":
                return self._wifi_http_json("/api/camera", {"res": arg.lower()}) is not None
            if op == "HMIRROR":
                return self._wifi_http_json("/api/camera", {"hmirror": 1}) is not None
            if op == "VFLIP":
                return self._wifi_http_json("/api/camera", {"vflip": 1}) is not None
            if op == "CHIME":
                return self._wifi_http_json("/api/camera", {"chime": 1}) is not None
            if op == "SPKVOL":
                return self._wifi_http_json("/api/speaker/volume", {"volume": int(arg or 75)}) is not None
            if op == "RADIOSTOP" or op == "SPKSTOP":
                return self._wifi_http_json("/api/radio/stop", {}) is not None
            return True
        with self._tx_lock:
            if not self.ser or not self.ser.is_open:
                return False
            try:
                # Leading newline guarantees clean command framing even after any transient RX glitch
                self.ser.write(("\n" + cmd.strip() + "\n").encode("utf-8"))
                return True
            except Exception:
                return False

    def reset_speaker_credits(self) -> None:
        self.spk_avail_bytes = 0
        self.spk_played_samples = 0
        self.spk_cred_ts = 0.0
        self.spk_cred_seq = 0
        self.spk_cred_event.clear()

    def send_speaker_pcm(self, pcm_mono: bytes) -> bool:
        if not pcm_mono:
            return True
        even = len(pcm_mono) - (len(pcm_mono) % 2)
        if even < 2:
            return True
        with self._tx_lock:
            if not self.ser or not self.ser.is_open:
                return False
            try:
                # Self-framing ASCII Base64 (1152B PCM -> 1536B b64, ~64 KB/s): zero 0x00/\n desync possible
                for off in range(0, even, 1152):
                    sub = pcm_mono[off : off + 1152]
                    b64 = base64.b64encode(sub).decode("ascii")
                    self.ser.write(f"SPK64 {b64}\n".encode("ascii"))
                return True
            except Exception:
                return False

    def capture_hero(self, save_flash: bool = False, timeout: float = 9.0) -> bytes | None:
        if self.transport == "wifi" and self.wifi_base_url:
            try:
                qs = "?save=1" if save_flash else ""
                req = urllib.request.Request(
                    self.wifi_base_url.rstrip("/") + "/api/capture" + qs,
                    headers={"User-Agent": "CHARM-Studio/1.4"},
                )
                with urllib.request.urlopen(req, timeout=timeout) as r:
                    data = r.read()
                    return data if self._is_valid_jpeg(data) else None
            except Exception:
                return None
        self._hero_bytes = None
        self._hero_event.clear()
        if not self.send_cmd("SNAPSAVE" if save_flash else "SNAP"):
            return None
        if self._hero_event.wait(timeout):
            return self._hero_bytes
        return None

    def capture_raw_yuv(self, timeout: float = 16.0) -> tuple[int, int, bytes] | None:
        self._raw_payload = None
        self._raw_event.clear()
        if not self.send_cmd("SNAPRAW"):
            return None
        if self._raw_event.wait(timeout):
            return self._raw_payload
        return None

    def capture_burst(self, count: int = 5, with_audio: bool = False, timeout: float = 16.0) -> tuple[list[bytes], bytes | None]:
        with self.lock:
            self._burst_frames = []
            self._burst_dims = None
            self._burst_target = count
            self._audio_bytes = None
        self._burst_event.clear()
        self._audio_event.clear()

        cmd = f"LIVEBURST" if with_audio else f"BURST {count}"
        if with_audio:
            with self.lock:
                self._burst_target = 4
        if not self.send_cmd(cmd):
            return [], None
        self._burst_event.wait(timeout)
        if with_audio:
            self._audio_event.wait(2.5)
        with self.lock:
            return list(self._burst_frames), self._audio_bytes

    def capture_bracket(self, timeout: float = 16.0) -> list[bytes]:
        """Trigger ESP32 hardware -2 / 0 / +2 EV exposure bracket capture."""
        with self.lock:
            self._burst_frames = []
            self._burst_dims = None
            self._burst_target = 3
        self._burst_event.clear()
        if not self.send_cmd("BRACKET"):
            return []
        self._burst_event.wait(timeout)
        with self.lock:
            return list(self._burst_frames)

    def get_ring_snapshot(self, since_ts: float | None = None, before_ts: float | None = None) -> list[bytes]:
        with self.lock:
            items = list(self.ring)
        out = []
        for ts, jb in items:
            if since_ts is not None and ts < since_ts:
                continue
            if before_ts is not None and ts > before_ts:
                continue
            out.append(jb)
        return out

    def get_audio_window(self, t0: float, t1: float, target_sr: int = 16000) -> tuple[bytes, int]:
        """Slice rolling continuous mic PCM overlapping [t0, t1] accurately."""
        with self.lock:
            items = list(self.audio_ring)
        if not items:
            return b"", target_sr
        parts: list[bytes] = []
        out_sr = target_sr
        for ts_end, sr, chunk in items:
            eff_sr = sr if sr >= 4000 else target_sr
            dur = len(chunk) / float(eff_sr * 2)
            ts_start = ts_end - dur
            if ts_end < t0 or ts_start > t1:
                continue
            s_off = max(0, int(round(max(0.0, t0 - ts_start) * eff_sr)) * 2)
            e_off = min(len(chunk), int(round(max(0.0, t1 - ts_start) * eff_sr)) * 2)
            s_off &= ~1
            e_off &= ~1
            if e_off > s_off:
                parts.append(chunk[s_off:e_off])
                out_sr = eff_sr
        return b"".join(parts), out_sr

    def run(self) -> None:
        while not self._halt.is_set():
            if self.paused.is_set():
                time.sleep(0.4)
                continue
            port = find_cam_port()
            if not port:
                wifi_hit = self._probe_wifi_puck()
                if wifi_hit:
                    base, st = wifi_hit
                    self.wifi_base_url = base
                    self.transport = "wifi"
                    self.port_name = f"Wi-Fi ({st.get('ip') or base.replace('http://', '')})"
                    self.telemetry = st
                    self.connected = True
                    self.status_msg = f"Wireless MagPuck on {base}"
                    try:
                        self._read_wifi_stream(base)
                    except Exception as exc:
                        self.status_msg = f"Wi-Fi MagPuck stream reconnecting: {exc}"
                    finally:
                        self._close()
                    time.sleep(0.8)
                    continue
                self.connected = False
                self.port_name = None
                self.status_msg = "Plug in DFRobot ESP32-S3 via USB-C or connect to MagPuck Wi-Fi"
                time.sleep(1.5)
                continue
            try:
                s = serial.Serial()
                s.port = port
                s.baudrate = SERIAL_BAUD
                s.timeout = 0.04
                s.write_timeout = 1.0
                s.dtr = False
                s.rts = False
                s.open()
                self.ser = s
                self.transport = "usb"
                self.port_name = port
                self.connected = True
                self.status_msg = f"Connected on {port}"
                self.send_cmd("PING")
                self._read_stream(s)
            except Exception as exc:
                self.connected = False
                self.status_msg = f"Serial error on {port}: {exc}"
                time.sleep(2.0)
            finally:
                self._close()

    def _read_stream(self, s: serial.Serial) -> None:
        buf = bytearray()
        while not self._halt.is_set() and not self.paused.is_set():
            waiting = s.in_waiting
            chunk = s.read(waiting if waiting > 0 else 1)
            if chunk and s.in_waiting > 0:
                chunk += s.read(s.in_waiting)
            if not chunk:
                continue
            buf.extend(chunk)
            while True:
                idx = buf.find(MAGIC)
                if idx < 0:
                    # Keep last 3 bytes in case MAGIC straddles chunk boundary
                    if len(buf) > 3:
                        del buf[:-3]
                    break
                if idx > 0:
                    del buf[:idx]
                if len(buf) < HDR_SIZE:
                    break
                _m, ptype, flags, w, h, _seq, plen = struct.unpack(HDR_FMT, buf[:HDR_SIZE])
                if plen > 4_500_000:
                    # Resync on impossible payload size
                    del buf[:4]
                    continue
                if len(buf) < HDR_SIZE + plen:
                    break
                payload = bytes(buf[HDR_SIZE:HDR_SIZE + plen])
                del buf[:HDR_SIZE + plen]
                self._dispatch(ptype, flags, w, h, payload)

    @staticmethod
    def _is_valid_jpeg(payload: bytes) -> bool:
        if len(payload) < 512:
            return False
        trimmed = payload.rstrip(b"\x00")
        return trimmed.startswith(b"\xff\xd8") and trimmed.endswith(b"\xff\xd9")

    def _dispatch(self, ptype: int, flags: int, _w: int, _h: int, payload: bytes) -> None:
        now = time.time()
        if ptype == PKT_LIVE_JPEG:
            if not self._is_valid_jpeg(payload):
                return
            with self.lock:
                self.latest_preview = payload
                self.latest_preview_ts = now
                self.ring.append((now, payload))
            with self.frame_cond:
                self.frame_cond.notify_all()
            if self.on_video_frame:
                try:
                    self.on_video_frame(payload, now)
                except Exception:
                    pass
        elif ptype == PKT_HERO_JPEG:
            if not self._is_valid_jpeg(payload):
                return
            self._hero_bytes = payload
            self._hero_event.set()
            if (flags & 0x80) and self.on_hardware_capture:
                threading.Thread(target=self.on_hardware_capture, args=("btn_snap",), daemon=True).start()
        elif ptype == PKT_BURST_JPEG:
            idx = flags & 0x0F
            total = (flags >> 4) & 0x0F
            valid = self._is_valid_jpeg(payload)
            with self.lock:
                if valid:
                    if self._burst_dims is None and _w > 0 and _h > 0:
                        self._burst_dims = (_w, _h)
                    if self._burst_dims is None or (_w, _h) == self._burst_dims or (_w == 0 and _h == 0):
                        self._burst_frames.append(payload)
                done = (len(self._burst_frames) >= max(total, self._burst_target)) or (idx + 1 >= max(total, 1))
            if done:
                self._burst_event.set()
        elif ptype == PKT_AUDIO_PCM:
            sr = _w if _w >= 4000 else 16000
            if flags & 0x01:
                with self.lock:
                    self.audio_ring.append((now, sr, payload))
                if self.on_audio_stream:
                    self.on_audio_stream(payload, sr)
            else:
                self._audio_rate = sr
                self._audio_bytes = payload
                self._audio_event.set()
        elif ptype == PKT_RAW_YUV422:
            if _w >= 64 and _h >= 64 and len(payload) >= _w * _h * 2:
                self._raw_payload = (_w, _h, payload)
                self._raw_event.set()
        elif ptype == PKT_STATUS_JSON:
            try:
                self.telemetry = json.loads(payload.decode("utf-8", errors="ignore"))
            except Exception:
                pass
        elif ptype == PKT_AUDIO_CRED and len(payload) >= CRED_SIZE:
            avail_b, free_b, played_s, underruns, rx_av = struct.unpack(CRED_FMT, payload[:CRED_SIZE])
            self.spk_avail_bytes = int(avail_b)
            self.spk_free_bytes = int(free_b)
            self.spk_played_samples = int(played_s)
            self.spk_underruns = int(underruns)
            self.spk_rx_avail = int(rx_av)
            self.spk_cred_ts = now
            self.spk_cred_seq += 1
            self.spk_cred_event.set()
        elif ptype == PKT_EVENT_JSON:
            try:
                ev = json.loads(payload.decode("utf-8", errors="ignore"))
                ev_name = ev.get("event")
                if ev_name == "snap_failed":
                    self._hero_bytes = None
                    self._hero_event.set()
                elif ev_name == "btn_live":
                    cnt = int(ev.get("count", 4) or 4)
                    with self.lock:
                        self._burst_frames = []
                        self._burst_dims = None
                        self._burst_target = cnt
                        self._audio_bytes = None
                    self._burst_event.clear()
                    self._audio_event.clear()
                    if self.on_hardware_capture:
                        threading.Thread(target=self.on_hardware_capture, args=("btn_live",), daemon=True).start()
            except Exception:
                pass


CAM = CameraHub()
