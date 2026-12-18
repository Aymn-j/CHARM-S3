"""CHARM-S3 v1.4 FastAPI Server — Liquid Glass Studio, Stage A/B Darkroom, WAL, FLAC & Auth."""
from __future__ import annotations

import asyncio
import base64
import io
import json
import math
import os
import queue
import re
import secrets
import shutil
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import uuid
import zipfile
from contextlib import asynccontextmanager
from enum import Enum
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from fastapi import FastAPI, File, Form, HTTPException, Query, Request, UploadFile, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from PIL import Image, ImageDraw, ImageOps
from pydantic import BaseModel

from . import camera_isp as isp
from . import db
from . import quran_radio as qr
from .config import (
    ALLOWED_ORIGINS,
    AUTH_TOKEN,
    CAPTURES_DIR,
    DATA_DIR,
    FRONTEND_DIST,
    LAN_MODE,
    LECTURES_DIR,
    MAX_MUSIC_UPLOAD_BYTES,
    MUSIC_DIR,
)
from .serial_cam import CAM

_LIVE_EDIT_LOCK = threading.RLock()
_LIVE_EDIT: dict[str, Any] = isp.merge_edit({})
_DEMO_ON = False

_LECTURE_LOCK = threading.RLock()
_LECTURE: dict[str, Any] = {
    "recording": False,
    "id": None,
    "title": "Lecture Recording",
    "started_at": 0.0,
    "bytes": 0,
    "sample_rate": 16000,
    "rms_pct": 0.0,
    "peak_pct": 0.0,
    "peak_db": -60.0,
    "fp": None,
    "dir": None,
}

_VIEW_HUD_LOCK = threading.RLock()
_VIEW_HUD: dict[str, Any] = {
    "focus_peaking": False,
    "zebra": False,
}

_SENTRY_LOCK = threading.RLock()
_SENTRY_DET = isp.PersonSentryDetector()
_SENTRY_STOP = threading.Event()
_SENTRY: dict[str, Any] = {
    "enabled": False,
    "cooldown_s": 12,
    "sensitivity": "balanced",
    "zone": "full",
    "capture_mode": "photo",
    "chime": True,
    "show_boxes": True,
    "detections": 0,
    "last_trigger_ts": 0.0,
    "last_reason": "",
    "last_photo_id": None,
    "faces": 0,
    "motion_pct": 0.0,
    "face_boxes": [],
    "motion_boxes": [],
    "zone_rect": [0.0, 0.0, 1.0, 1.0],
    "events": [],
}

_TIMELAPSE_LOCK = threading.RLock()
_TIMELAPSE_STOP = threading.Event()
_TIMELAPSE: dict[str, Any] = {
    "active": False,
    "with_audio": True,
    "interval_s": 4.0,
    "out_fps": 12,
    "frames_captured": 0,
    "max_frames": 180,
    "started_at": 0.0,
    "last_snap_ts": 0.0,
    "compiling": False,
    "last_photo_id": None,
    "frames": [],
    "audio_slices": [],
}

_VIDEO_LOCK = threading.RLock()
_VIDEO_STOP = threading.Event()
_VIDEO: dict[str, Any] = {
    "active": False,
    "compiling": False,
    "with_audio": True,
    "target_fps": 15,
    "quality": "balanced",
    "resolution": "vga",
    "prev_preview_res": None,
    "started_at": 0.0,
    "frames_captured": 0,
    "max_frames": 1800,
    "fps": 0.0,
    "bytes": 0,
    "sample_rate": 16000,
    "rms_pct": 0.0,
    "peak_pct": 0.0,
    "peak_db": -60.0,
    "last_photo_id": None,
    "frames": [],
    "audio_parts": [],
}

_STREAM_CACHE_LOCK = threading.RLock()
_STREAM_CACHE: dict[str, Any] = {
    "key": None,
    "jpg": None,
}
_STREAM_VIEWERS_LOCK = threading.RLock()
_STREAM_VIEWERS = 0
_AVSYNC_LOCK = threading.Lock()
_LAST_STREAM_CMD_TS = 0.0
_LAST_STREAM_DESIRED: bool | None = None
_HIST_CACHE_LOCK = threading.RLock()
_HIST_CACHE: dict[str, Any] = {
    "key": None,
    "data": None,
}

_RTX_QUEUE: queue.Queue[dict[str, Any]] = queue.Queue()
_RTX_STOP = threading.Event()
_MEDIA_GEN_LOCK = threading.RLock()
_STORAGE_CACHE_LOCK = threading.RLock()
_STORAGE_CACHE: dict[str, Any] = {"ts": 0.0, "data": None}


def _dir_size_bytes(root: Path) -> int:
    if not root.is_dir():
        return 0
    total = 0
    stack = [root]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for entry in it:
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            stack.append(Path(entry.path))
                        elif entry.is_file(follow_symlinks=False):
                            total += entry.stat(follow_symlinks=False).st_size
                    except Exception:
                        pass
        except Exception:
            pass
    return total


def _invalidate_storage_cache() -> None:
    with _STORAGE_CACHE_LOCK:
        _STORAGE_CACHE["ts"] = 0.0


def _get_storage_telemetry() -> dict[str, Any]:
    now = time.monotonic()
    with _STORAGE_CACHE_LOCK:
        if _STORAGE_CACHE["data"] is not None and (now - float(_STORAGE_CACHE["ts"])) < 4.0:
            return _STORAGE_CACHE["data"]
    cap_b = _dir_size_bytes(CAPTURES_DIR)
    lec_b = _dir_size_bytes(LECTURES_DIR)
    mus_b = _dir_size_bytes(MUSIC_DIR)
    tot_b = cap_b + lec_b + mus_b
    try:
        du = shutil.disk_usage(DATA_DIR)
        free_gb = round(du.free / (1024 ** 3), 2)
        total_gb = round(du.total / (1024 ** 3), 2)
    except Exception:
        free_gb, total_gb = 0.0, 0.0
    out = {
        "captures_mb": round(cap_b / (1024 * 1024), 2),
        "lectures_mb": round(lec_b / (1024 * 1024), 2),
        "music_mb": round(mus_b / (1024 * 1024), 2),
        "total_used_mb": round(tot_b / (1024 * 1024), 2),
        "disk_free_gb": free_gb,
        "disk_total_gb": total_gb,
    }
    with _STORAGE_CACHE_LOCK:
        _STORAGE_CACHE["ts"] = now
        _STORAGE_CACHE["data"] = out
    return out

SPEAKER_SR = 24000
_SPEAKER_LOCK = threading.RLock()
_SPEAKER_STOP = threading.Event()
_SPEAKER: dict[str, Any] = {
    "playing": False,
    "paused": False,
    "loaded": False,
    "hifi_priority": True,
    "track_id": None,
    "title": "",
    "artist": "—",
    "eq_mode": "flat",
    "volume": 80,
    "elapsed_s": 0.0,
    "duration_s": 0.0,
    "spk_rate": SPEAKER_SR,
    "play_gen": 0,
    "pos_bytes": 0,
    "raw_pcm": b"",
    "mastered_pcm": b"",
    "spectrum": [],
    "is_radio": False,
    "radio_station_id": None,
    "radio_url": None,
    "radio_error": None,
    "radio_buffering": False,
    "live_bars": [0] * 16,
    "sleep_until": 0.0,
}
_QURAN_IMPORT_LOCK = threading.Lock()


def _photo_dir(pid: str) -> Path:
    if not pid.replace("-", "").replace("_", "").isalnum():
        raise HTTPException(400, "Invalid photo ID")
    return CAPTURES_DIR / pid


def _make_demo_frame(t: float) -> bytes:
    """Synthetic retro optical test chart when no camera is attached (UI test mode)."""
    w, h = 640, 480
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    r = np.clip(0.45 + 0.35 * np.sin(xx / 90.0 + t * 0.9) + 0.15 * np.cos(yy / 75.0), 0, 1)
    g = np.clip(0.40 + 0.30 * np.cos(xx / 110.0 - t * 0.5) + 0.20 * (yy / h), 0, 1)
    b = np.clip(0.50 + 0.35 * np.sin((xx + yy) / 130.0 + t), 0, 1)
    arr = (np.stack([r, g, b], axis=-1) * 255).astype(np.uint8)
    im = Image.fromarray(arr, "RGB")
    draw = ImageDraw.Draw(im)
    cx, cy = int(w * 0.5 + 45 * math.sin(t * 1.4)), int(h * 0.5 + 25 * math.cos(t * 1.1))
    draw.ellipse([cx - 58, cy - 58, cx + 58, cy + 58], outline=(255, 235, 190), width=4)
    draw.line([(cx - 80, cy), (cx + 80, cy)], fill=(255, 255, 255), width=2)
    draw.line([(cx, cy - 80), (cx, cy + 80)], fill=(255, 255, 255), width=2)
    draw.text((20, 20), "CHARM-S3 DEMO STREAM (Plug DFR1154 USB-C for Live GC2145)", fill=(255, 255, 255))
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=85)
    return buf.getvalue()


def _atomic_write(path: Path, data: bytes) -> None:
    tmp = path.parent / f"{path.name}.tmp.{threading.get_ident()}"
    tmp.write_bytes(data)
    tmp.replace(path)


def _persist_capture(
    raw_hero: bytes,
    mode: str,
    edit: dict[str, Any],
    live_frames: list[bytes] | None = None,
    audio_pcm: bytes | None = None,
    burst_meta: dict[str, Any] | None = None,
    instant: bool = True,
) -> dict[str, Any]:
    pid = time.strftime("%Y%m%d_%H%M%S_") + uuid.uuid4().hex[:6]
    pdir = _photo_dir(pid)
    pdir.mkdir(parents=True, exist_ok=True)
    hw_exp = int(CAM.telemetry.get("exp", 0) or 0)
    ai_q = isp._resolve_ai_quality(edit, allow_ultra=False)
    defer_rtx = bool(instant and ai_q != "fast")

    _atomic_write(pdir / "orig.jpg", raw_hero)
    t_ren0 = time.perf_counter()
    master_clean_bytes: bytes | None = None
    if not defer_rtx and ai_q != "fast":
        master_clean_bytes, _, _ = isp.build_stage_a_master_bytes(
            raw_hero, hw_exp=hw_exp, ir_fix=bool(edit.get("ir_fix", True)), use_dncnn=True
        )
        _atomic_write(pdir / "master_clean.jpg", master_clean_bytes)
        _atomic_write(
            pdir / "master_clean.meta.json",
            json.dumps({"ir_fix": bool(edit.get("ir_fix", True)), "hw_exp": hw_exp, "ai_quality": ai_q}).encode(),
        )
    rendered_bytes, ren_rgb = isp.render_jpeg_with_rgb(
        raw_hero,
        edit=edit,
        hw_exp=hw_exp,
        fast_snap=defer_rtx,
        master_clean_bytes=master_clean_bytes,
    )
    render_ms = (time.perf_counter() - t_ren0) * 1000.0
    _atomic_write(pdir / "rendered.jpg", rendered_bytes)
    _atomic_write(pdir / "thumb.jpg", isp.make_thumbnail_jpeg(rendered_bytes, max_w=320))

    rh, rw, _ = ren_rgb.shape

    try:
        metrics = isp.compute_image_metrics(rendered_bytes, raw_hero, render_ms, pre_rgb_u8=ren_rgb)
    except Exception:
        metrics = {"render_ms": round(render_ms, 1)}
    meta_out = {
        **(burst_meta or {}),
        **metrics,
        "rtx_status": "queued" if defer_rtx else "done",
        "hw_exp": hw_exp,
        "ai_quality": ai_q,
    }

    has_live = False
    if live_frames and len(live_frames) >= 4:
        try:
            webp_bytes = isp.build_live_photo_webp(live_frames, edit=edit, fps=11)
            _atomic_write(pdir / "live.webp", webp_bytes)
            has_live = True
        except Exception:
            has_live = False

    has_audio = False
    audio_wav_bytes: bytes | None = None
    if audio_pcm and len(audio_pcm) >= 512:
        sr = int(getattr(CAM, "_audio_rate", 16000) or 16000)
        if audio_pcm.startswith(b"RIFF"):
            audio_wav_bytes = audio_pcm
        else:
            audio_wav_bytes = isp.enhance_lecture_wav(audio_pcm, sample_rate=sr)
        _atomic_write(pdir / "audio.wav", audio_wav_bytes)
        has_audio = True

    row = {
        "id": pid,
        "created_at": time.time(),
        "mode": mode,
        "width": rw,
        "height": rh,
        "sensor": str(CAM.telemetry.get("sensor", "OV3660")),
        "has_live": has_live,
        "has_audio": has_audio,
        "has_burst": mode == "burst_hdr" or (burst_meta is not None and burst_meta.get("merged", 1) > 1),
        "burst_count": int(burst_meta.get("merged", 1)) if burst_meta else 1,
        "ir_pwm": int(CAM.telemetry.get("ir_pwm", 0)),
        "orig_bytes": len(raw_hero),
        "edit": edit,
        "meta": meta_out,
    }
    db.insert_photo(row)
    _invalidate_storage_cache()

    if defer_rtx or has_live:
        _RTX_QUEUE.put({
            "pid": pid,
            "raw_hero": raw_hero,
            "edit": dict(edit),
            "hw_exp": hw_exp,
            "pdir": pdir,
            "upgrade_rtx": defer_rtx,
            "has_live": has_live,
            "audio_wav": audio_wav_bytes,
            "burst_meta": dict(burst_meta or {}),
        })
    return row


def _ensure_live_derivative(pdir: Path, kind: str, audio_wav: bytes | None = None) -> Path | None:
    """Thread-safe atomic generator for cached live.gif / live.mp4 derivatives."""
    fname = "live.mp4" if kind == "live_mp4" else "live.gif"
    target = (pdir / fname).resolve()
    if CAPTURES_DIR.resolve() not in target.parents:
        return None
    if target.is_file():
        return target
    with _MEDIA_GEN_LOCK:
        if target.is_file():
            return target
        webp_path = (pdir / "live.webp").resolve()
        if not webp_path.is_file() or CAPTURES_DIR.resolve() not in webp_path.parents:
            return None
        webp_bytes = webp_path.read_bytes()
        if kind == "live_mp4":
            if audio_wav is None:
                aud_path = (pdir / "audio.wav").resolve()
                audio_wav = aud_path.read_bytes() if aud_path.is_file() else None
            payload = isp.build_live_photo_mp4(webp_bytes, audio_wav)
        else:
            payload = isp.webp_to_looping_gif(webp_bytes)
        if not pdir.is_dir():
            return None
        _atomic_write(target, payload)
        return target


def _rtx_upgrade_worker() -> None:
    """Background Stage A DnCNN master + Live MP4 worker with durable status persistence (no eager GIF)."""
    while not _RTX_STOP.is_set():
        try:
            job = _RTX_QUEUE.get(timeout=0.4)
        except queue.Empty:
            continue
        pid = str(job["pid"])
        pdir: Path = job["pdir"]
        if _RTX_STOP.is_set() or not pdir.is_dir() or not (pdir / "orig.jpg").is_file():
            continue

        cur_row = db.get_photo(pid)
        if not cur_row:
            continue

        try:
            if job.get("upgrade_rtx") and cur_row.get("meta", {}).get("rtx_status") in ("queued", "upgrading"):
                raw_hero: bytes = job["raw_hero"]
                edit = dict(job["edit"])
                hw_exp = int(job.get("hw_exp", 0))
                ir_fix = bool(edit.get("ir_fix", True))

                running_meta = {**cur_row.get("meta", {}), "rtx_status": "running"}
                db.update_edit(pid, edit, meta=running_meta)

                t0 = time.perf_counter()
                clean_bytes, stage_a_f32, _ = isp.build_stage_a_master_bytes(
                    raw_hero, hw_exp=hw_exp, ir_fix=ir_fix, use_dncnn=True
                )
                if _RTX_STOP.is_set() or not pdir.is_dir():
                    continue
                _atomic_write(pdir / "master_clean.jpg", clean_bytes)
                _atomic_write(
                    pdir / "master_clean.meta.json",
                    json.dumps({"ir_fix": ir_fix, "hw_exp": hw_exp, "ai_quality": "balanced"}).encode(),
                )
                rendered_full, ren_rgb = isp.render_jpeg_with_rgb(
                    raw_hero,
                    edit=edit,
                    hw_exp=hw_exp,
                    fast_snap=False,
                    master_clean_bytes=clean_bytes,
                    allow_ultra=False,
                )
                render_ms = (time.perf_counter() - t0) * 1000.0
                if _RTX_STOP.is_set() or not pdir.is_dir():
                    continue
                cur_after = db.get_photo(pid)
                if not cur_after or cur_after.get("meta", {}).get("rtx_status") not in ("queued", "upgrading", "running"):
                    continue
                _atomic_write(pdir / "rendered.jpg", rendered_full)
                _atomic_write(pdir / "thumb.jpg", isp.make_thumbnail_jpeg(rendered_full, max_w=320))
                rh, rw, _ = ren_rgb.shape
                try:
                    metrics = isp.compute_image_metrics(rendered_full, raw_hero, render_ms, pre_rgb_u8=ren_rgb)
                except Exception:
                    metrics = {"render_ms": round(render_ms, 1)}
                meta_out = {**cur_after.get("meta", {}), **metrics, "rtx_status": "succeeded", "rtx_error": ""}
                db.update_edit(pid, edit, width=rw, height=rh, meta=meta_out)

            if job.get("has_live") and pdir.is_dir():
                _ensure_live_derivative(pdir, "live_mp4", job.get("audio_wav"))
        except Exception as exc:
            try:
                cur_err = db.get_photo(pid)
                if cur_err:
                    fail_meta = {
                        **cur_err.get("meta", {}),
                        "rtx_status": "failed",
                        "rtx_error": str(exc)[:180],
                    }
                    db.update_edit(pid, cur_err.get("edit", {}), meta=fail_meta)
            except Exception:
                pass


def _on_hw_shutter(event_name: str) -> None:
    """Save capture automatically when physical BOOT shutter button on DFR1154 is pressed."""
    with _LIVE_EDIT_LOCK:
        edit = dict(_LIVE_EDIT)
    if event_name == "btn_snap":
        hero = CAM._hero_bytes
        if hero:
            ring = CAM.get_ring_snapshot()
            _persist_capture(hero, "photo", edit, live_frames=ring[-18:] if len(ring) >= 6 else None)
    elif event_name == "btn_live":
        ring_pre = CAM.get_ring_snapshot()[-16:]
        CAM._burst_event.wait(8.5)
        CAM._audio_event.wait(2.5)
        with CAM.lock:
            burst = list(CAM._burst_frames)
            aud = CAM._audio_bytes
        if burst:
            merged, bmeta = isp.merge_burst_frames(burst)
            all_frames = ring_pre + burst
            _persist_capture(merged, "live_photo", edit, live_frames=all_frames, audio_pcm=aud, burst_meta=bmeta)


def _ring_sentry_chime() -> None:
    """Play pleasant non-blocking 2-tone Sentry chime on ESP32 speaker if idle."""
    with _SPEAKER_LOCK:
        if _SPEAKER["playing"] or not CAM.connected:
            return
    try:
        pcm24 = isp.synth_sentry_chime_pcm(sr=_active_spk_sr())
        CAM.send_speaker_pcm(pcm24)
    except Exception:
        pass


def _sentry_worker() -> None:
    """Background Person-Entry Sentry v2 with live AI tracking boxes, ROI zone & clip/chime support."""
    last_seen_cam_ts = 0.0
    while not _SENTRY_STOP.is_set():
        time.sleep(0.32)
        with _SENTRY_LOCK:
            enabled = bool(_SENTRY["enabled"])
            cooldown_s = int(_SENTRY["cooldown_s"])
            last_ts = float(_SENTRY["last_trigger_ts"])
            cap_mode = str(_SENTRY["capture_mode"])
            do_chime = bool(_SENTRY["chime"])
        if not enabled or CAM.paused.is_set():
            continue

        raw_frame: bytes | None = None
        if CAM.connected and CAM.latest_preview:
            with CAM.lock:
                if CAM.latest_preview_ts <= last_seen_cam_ts:
                    continue
                last_seen_cam_ts = CAM.latest_preview_ts
                raw_frame = CAM.latest_preview
        elif _DEMO_ON:
            raw_frame = _make_demo_frame(time.time())
        if not raw_frame:
            continue

        with _LIVE_EDIT_LOCK:
            edit = dict(_LIVE_EDIT)
        try:
            triggered, reason, info = _SENTRY_DET.check(
                raw_frame,
                rotate_deg=int(edit.get("rotate", 0) or 0),
                aspect=str(edit.get("aspect", "4:3") or "4:3"),
            )
        except Exception:
            continue

        now = time.time()
        with _SENTRY_LOCK:
            _SENTRY["faces"] = info.get("faces", 0)
            _SENTRY["motion_pct"] = info.get("motion_pct", 0.0)
            _SENTRY["face_boxes"] = info.get("face_boxes", [])
            _SENTRY["motion_boxes"] = info.get("motion_boxes", [])
            _SENTRY["zone_rect"] = info.get("zone_rect", [0.0, 0.0, 1.0, 1.0])
            if not triggered or (now - last_ts) < cooldown_s:
                continue
            _SENTRY["last_trigger_ts"] = now

        try:
            pre_ring = CAM.get_ring_snapshot()[-14:] if CAM.connected else []
            hero = CAM.capture_hero(timeout=9.0) if CAM.connected else raw_frame
            if not hero:
                hero = raw_frame
            audio_pcm = None
            live_frames = (pre_ring + [hero]) if len(pre_ring) >= 4 else None
            # Grab synced room audio window BEFORE playing our own speaker chime!
            if CAM.connected:
                aud_buf, aud_sr = CAM.get_audio_window(now - 1.5, time.time())
                if len(aud_buf) >= 1024:
                    audio_pcm = aud_buf
                    CAM._audio_rate = aud_sr
                else:
                    CAM._audio_bytes = None
                    CAM._audio_event.clear()
                    CAM.send_cmd("AUDIO")
                    CAM._audio_event.wait(1.6)
                    audio_pcm = CAM._audio_bytes
                if cap_mode == "live_photo":
                    time.sleep(0.55)
                    post_ring = CAM.get_ring_snapshot(since_ts=now + 0.05)
                    live_frames = pre_ring[-12:] + [hero] + post_ring[:12]
            elif _DEMO_ON:
                audio_pcm = _synth_demo_mic_pcm(duration_s=1.2, sr=16000)
                CAM._audio_rate = 16000

            # Ring chime AFTER hero + audio capture finishes so SPK64 never overruns USB RX or bleeds into mic
            if do_chime:
                threading.Thread(target=_ring_sentry_chime, daemon=True).start()

            row = _persist_capture(
                hero,
                "sentry_person",
                edit,
                live_frames=live_frames,
                audio_pcm=audio_pcm,
                burst_meta={"sentry_reason": reason, "faces": info.get("faces", 0), "motion_pct": info.get("motion_pct", 0.0)},
            )
            ev_entry = {
                "ts": now,
                "photo_id": row["id"],
                "reason": reason,
                "faces": info.get("faces", 0),
                "motion_pct": info.get("motion_pct", 0.0),
                "has_live": bool(row.get("has_live")),
            }
            with _SENTRY_LOCK:
                _SENTRY["detections"] = int(_SENTRY["detections"]) + 1
                _SENTRY["last_reason"] = reason
                _SENTRY["last_photo_id"] = row["id"]
                _SENTRY["events"] = [ev_entry, *_SENTRY["events"]][:12]
        except Exception:
            pass


def _synth_demo_mic_pcm(duration_s: float = 1.2, sr: int = 16000) -> bytes:
    """Gentle natural voice/ambient sine-chord test signal for Demo Mode AV verification."""
    n = max(64, int(round(sr * duration_s)))
    t = np.linspace(0.0, duration_s, n, endpoint=False, dtype=np.float32)
    env = np.minimum(1.0, t / 0.04) * np.minimum(1.0, np.maximum(0.0, duration_s - t) / 0.06)
    sig = (0.14 * np.sin(2.0 * np.pi * 220.0 * t) + 0.08 * np.sin(2.0 * np.pi * 440.0 * t) + 0.04 * np.sin(2.0 * np.pi * 660.0 * t)) * env
    return np.clip(sig * 32767.0, -32768, 32767).astype("<i2").tobytes()


def _sync_avstream() -> None:
    """Keep 16kHz PDM AV stream & MJPEG stream balanced so USB speaker playback has zero DMA/CDC stutter."""
    global _LAST_STREAM_CMD_TS, _LAST_STREAM_DESIRED
    if not CAM.connected:
        return
    with _LECTURE_LOCK:
        lec = bool(_LECTURE["recording"])
    if lec:
        return
    with _VIDEO_LOCK:
        vid_on = bool(_VIDEO["active"])
        vid_aud = vid_on and bool(_VIDEO["with_audio"])
    with _TIMELAPSE_LOCK:
        tl_on = bool(_TIMELAPSE["active"])
    with _SENTRY_LOCK:
        sen_on = bool(_SENTRY["enabled"])
    with _SPEAKER_LOCK:
        spk = bool(_SPEAKER["playing"]) and not bool(_SPEAKER["paused"])
        hifi = bool(_SPEAKER.get("hifi_priority", True))
    with _STREAM_VIEWERS_LOCK:
        viewers = _STREAM_VIEWERS

    desired_av = True if (vid_aud or not spk) else False
    need_cam_stream = (viewers > 0) or vid_on or tl_on or sen_on
    desired_stream = False if (spk and hifi and not need_cam_stream) else True

    with _AVSYNC_LOCK:
        cur_av = CAM.telemetry.get("av_stream")
        if cur_av is None or bool(cur_av) != desired_av:
            CAM.send_cmd("AVSTREAM 1" if desired_av else "AVSTREAM 0")
        cur_stream = CAM.telemetry.get("stream")
        now_m = time.monotonic()
        if (_LAST_STREAM_DESIRED != desired_stream) or (
            cur_stream is not None and bool(cur_stream) != desired_stream and (now_m - _LAST_STREAM_CMD_TS) > 0.35
        ):
            _LAST_STREAM_DESIRED = desired_stream
            _LAST_STREAM_CMD_TS = now_m
            CAM.send_cmd("STREAM 1" if desired_stream else "STREAM 0")


def _timelapse_worker() -> None:
    """Collect periodic frames & ambient audio slices in background when Timelapse session is active."""
    while not _TIMELAPSE_STOP.is_set():
        time.sleep(0.25)
        with _TIMELAPSE_LOCK:
            if not _TIMELAPSE["active"] or _TIMELAPSE["compiling"]:
                continue
            interval = float(_TIMELAPSE["interval_s"])
            last_ts = float(_TIMELAPSE["last_snap_ts"])
            cnt = len(_TIMELAPSE["frames"])
            max_f = int(_TIMELAPSE["max_frames"])
            want_audio = bool(_TIMELAPSE.get("with_audio", True))
        now = time.time()
        if cnt >= max_f or (last_ts > 0 and (now - last_ts) < interval):
            continue
        frm: bytes | None = None
        if CAM.connected and CAM.latest_preview:
            with CAM.lock:
                frm = CAM.latest_preview
        elif _DEMO_ON:
            frm = _make_demo_frame(now)
        if not frm:
            continue
        aud_slice = b""
        if want_audio:
            if CAM.connected:
                aud_slice, _ = CAM.get_audio_window(now - 0.18, now + 0.04)
            elif _DEMO_ON:
                aud_slice = _synth_demo_mic_pcm(0.18, sr=16000)
        with _TIMELAPSE_LOCK:
            if not _TIMELAPSE["active"]:
                continue
            _TIMELAPSE["frames"].append(frm)
            _TIMELAPSE["audio_slices"].append(aud_slice)
            _TIMELAPSE["frames_captured"] = len(_TIMELAPSE["frames"])
            _TIMELAPSE["last_snap_ts"] = now


def _compute_vu_metrics(pcm_bytes: bytes) -> tuple[float, float, float]:
    arr = np.frombuffer(pcm_bytes[: len(pcm_bytes) - (len(pcm_bytes) % 2)], dtype="<i2").astype(np.float32) / 32768.0
    if arr.size <= 4:
        return 0.0, 0.0, -60.0
    arr = arr - float(np.mean(arr))
    rms = float(np.sqrt(np.mean(arr * arr)))
    peak = float(np.max(np.abs(arr)))
    rms_db = 20.0 * math.log10(max(rms, 1e-4))
    peak_db = 20.0 * math.log10(max(peak, 1e-4))
    return (
        round(max(0.0, min(100.0, ((rms_db + 66.0) / 60.0) * 100.0)), 1),
        round(max(0.0, min(100.0, ((peak_db + 66.0) / 60.0) * 100.0)), 1),
        round(peak_db, 1),
    )


def _on_video_frame(jpg_bytes: bytes, ts: float) -> None:
    """Append incoming live preview JPEG to active USB Video recording session."""
    if not jpg_bytes:
        return
    with _VIDEO_LOCK:
        if not _VIDEO["active"]:
            return
        frames: list[tuple[float, bytes]] = _VIDEO["frames"]
        if len(frames) >= int(_VIDEO["max_frames"]):
            return
        frames.append((ts, jpg_bytes))
        _VIDEO["frames_captured"] = len(frames)
        _VIDEO["bytes"] += len(jpg_bytes)
        elapsed = max(0.25, ts - float(_VIDEO["started_at"]))
        _VIDEO["fps"] = round(len(frames) / elapsed, 1)


def _on_audio_stream(pcm_bytes: bytes, sr: int) -> None:
    """Route continuous 16kHz PDM Mic chunks cleanly to active Lecture & Video sessions with dBFS metering."""
    if not pcm_bytes:
        return
    rms_pct, peak_pct, peak_db = _compute_vu_metrics(pcm_bytes)
    with _LECTURE_LOCK:
        if _LECTURE["recording"] and _LECTURE["fp"] is not None:
            try:
                _LECTURE["fp"].write(pcm_bytes)
                _LECTURE["bytes"] += len(pcm_bytes)
                _LECTURE["sample_rate"] = int(sr or 16000)
                _LECTURE["rms_pct"] = rms_pct
                _LECTURE["peak_pct"] = peak_pct
                _LECTURE["peak_db"] = peak_db
            except Exception:
                pass
    with _VIDEO_LOCK:
        if _VIDEO["active"] and _VIDEO["with_audio"]:
            _VIDEO["audio_parts"].append(pcm_bytes)
            _VIDEO["bytes"] += len(pcm_bytes)
            _VIDEO["sample_rate"] = int(sr or 16000)
            _VIDEO["rms_pct"] = rms_pct
            _VIDEO["peak_pct"] = peak_pct
            _VIDEO["peak_db"] = peak_db


def _video_public_status() -> dict[str, Any]:
    with _VIDEO_LOCK:
        active = bool(_VIDEO["active"])
        elapsed = (time.time() - float(_VIDEO["started_at"])) if active and _VIDEO["started_at"] else 0.0
        return {
            "active": active,
            "compiling": bool(_VIDEO["compiling"]),
            "with_audio": bool(_VIDEO["with_audio"]),
            "target_fps": int(_VIDEO.get("target_fps", 15)),
            "quality": str(_VIDEO.get("quality", "balanced")),
            "resolution": str(_VIDEO.get("resolution", "vga")),
            "frames_captured": int(_VIDEO["frames_captured"]),
            "fps": float(_VIDEO["fps"]),
            "elapsed_s": round(elapsed, 1),
            "bytes": int(_VIDEO["bytes"]),
            "rms_pct": float(_VIDEO["rms_pct"]) if active else 0.0,
            "peak_pct": float(_VIDEO["peak_pct"]) if active else 0.0,
            "peak_db": float(_VIDEO["peak_db"]) if active else -60.0,
            "last_photo_id": _VIDEO["last_photo_id"],
        }


def _lecture_public_status() -> dict[str, Any]:
    with _LECTURE_LOCK:
        rec = bool(_LECTURE["recording"])
        elapsed = (time.time() - float(_LECTURE["started_at"])) if rec and _LECTURE["started_at"] else 0.0
        return {
            "recording": rec,
            "id": _LECTURE["id"],
            "title": _LECTURE["title"],
            "elapsed_s": round(elapsed, 1),
            "bytes": int(_LECTURE["bytes"]),
            "sample_rate": int(_LECTURE["sample_rate"]),
            "rms_pct": float(_LECTURE["rms_pct"]) if rec else 0.0,
            "peak_pct": float(_LECTURE["peak_pct"]) if rec else 0.0,
            "peak_db": float(_LECTURE["peak_db"]) if rec else -60.0,
        }


def _speaker_public_status() -> dict[str, Any]:
    with _SPEAKER_LOCK:
        playing = bool(_SPEAKER["playing"])
        paused = bool(_SPEAKER["paused"])
        elapsed = float(_SPEAKER["elapsed_s"])
        tid = _SPEAKER.get("track_id")
        is_radio = bool(_SPEAKER.get("is_radio", False))
        spec: list[list[int]] = _SPEAKER["spectrum"]
        bars = [0] * 16
        if playing and not paused:
            if is_radio:
                bars = list(_SPEAKER.get("live_bars") or [0] * 16)
            elif spec:
                idx = max(0, min(len(spec) - 1, int(elapsed * 12.0)))
                bars = list(spec[idx])
        sleep_until = float(_SPEAKER.get("sleep_until") or 0.0)
        sleep_rem = max(0, int(round(sleep_until - time.time()))) if sleep_until > 0.0 else 0
        return {
            "playing": playing,
            "paused": paused,
            "loaded": bool(_SPEAKER["loaded"]),
            "is_radio": is_radio,
            "radio_station_id": _SPEAKER.get("radio_station_id"),
            "radio_url": _SPEAKER.get("radio_url"),
            "radio_error": _SPEAKER.get("radio_error"),
            "radio_buffering": bool(_SPEAKER.get("radio_buffering", False)),
            "sleep_remaining_s": sleep_rem,
            "hifi_priority": bool(_SPEAKER.get("hifi_priority", True)),
            "track_id": tid,
            "has_cover": bool(tid and _music_cover_path(str(tid)).is_file()),
            "title": str(_SPEAKER["title"]),
            "artist": str(_SPEAKER.get("artist", "—")),
            "eq_mode": str(_SPEAKER["eq_mode"]),
            "volume": int(_SPEAKER["volume"]),
            "elapsed_s": round(elapsed, 1),
            "duration_s": round(float(_SPEAKER["duration_s"]), 1),
            "spk_rate": int(_SPEAKER["spk_rate"]),
            "underruns": int(getattr(CAM, "spk_underruns", 0)),
            "bars": bars,
        }


def _resample_int16_mono(raw_pcm: bytes, src_sr: int, dst_sr: int) -> bytes:
    even = len(raw_pcm) - (len(raw_pcm) % 2)
    if even < 64:
        return b""
    if src_sr == dst_sr:
        return raw_pcm[:even]
    x = np.frombuffer(raw_pcm[:even], dtype="<i2").astype(np.float32)
    n_out = max(32, int(round(x.size * (dst_sr / max(1000, src_sr)))))
    xi = np.linspace(0.0, max(0, x.size - 1), n_out, dtype=np.float32)
    y = np.interp(xi, np.arange(x.size, dtype=np.float32), x)
    return np.clip(y, -32768.0, 32767.0).astype("<i2").tobytes()


def _active_spk_sr() -> int:
    """Match the active ESP32 I2S1 sample rate cleanly (24 kHz when flashed, 16 kHz fallback)."""
    sr = int(CAM.telemetry.get("spk_rate") or 16000)
    return 24000 if sr >= 22000 else 16000


def _decode_audio_to_mono_pcm(
    raw_bytes: bytes | None = None,
    content_type: str = "",
    pcm_sr: int = 0,
    target_sr: int = 16000,
    file_path: Path | None = None,
    max_minutes: int = 20,
) -> bytes:
    """Decode MP3/WAV/M4A/AAC/OGG/FLAC/WebM (path or bytes) or PCM16 into target_sr mono signed 16-bit PCM."""
    if file_path is None and (not raw_bytes or len(raw_bytes) < 64):
        raise HTTPException(400, "Uploaded audio buffer is empty")

    if raw_bytes is not None and (
        pcm_sr >= 4000
        or (
            content_type == "application/octet-stream"
            and not raw_bytes.startswith((b"ID3", b"RIFF", b"OggS", b"fLaC", b"\x1aE\xdf\xa3"))
        )
    ):
        sr_in = pcm_sr if pcm_sr >= 4000 else target_sr
        pcm = _resample_int16_mono(raw_bytes, sr_in, target_sr)
        if len(pcm) >= 64:
            return pcm

    import av  # type: ignore

    last_err = ""
    for fmt_hint in (None, "mp3", "mp4", "m4a", "aac", "ogg", "wav", "flac", "webm"):
        container = None
        try:
            src: Any = str(file_path) if file_path is not None else io.BytesIO(raw_bytes or b"")
            container = av.open(src, format=fmt_hint) if fmt_hint else av.open(src)
            streams = [s for s in container.streams if s.type == "audio"]
            if not streams:
                last_err = "no audio stream found"
                continue
            a_stream = streams[0]
            resampler = av.AudioResampler(format="flt", layout="mono", rate=target_sr)
            f_parts: list[np.ndarray] = []
            max_samples = target_sr * 60 * max(1, int(max_minutes))
            acc_samp = 0
            for pkt in container.demux(a_stream):
                try:
                    for frame in pkt.decode():
                        for out_f in resampler.resample(frame):
                            arr = np.asarray(out_f.to_ndarray(), dtype=np.float32).reshape(-1)
                            if arr.size > 0:
                                f_parts.append(arr)
                                acc_samp += arr.size
                            if acc_samp >= max_samples:
                                break
                    if acc_samp >= max_samples:
                        break
                except Exception:
                    continue
            if acc_samp < max_samples:
                try:
                    for out_f in resampler.resample(None):
                        arr = np.asarray(out_f.to_ndarray(), dtype=np.float32).reshape(-1)
                        if arr.size > 0:
                            f_parts.append(arr)
                except Exception:
                    pass
            if f_parts:
                full_f = np.concatenate(f_parts)[:max_samples]
                if full_f.size >= 32:
                    peak = float(np.max(np.abs(full_f)))
                    if peak > 0.82:
                        full_f = full_f * (0.82 / peak)
                    pcm = np.clip(full_f * 32767.0, -32768.0, 32767.0).astype("<i2").tobytes()
                    return pcm[: len(pcm) - (len(pcm) % 2)]
            last_err = "0 decoded samples"
        except Exception as exc:
            last_err = str(exc)
        finally:
            if container is not None:
                try:
                    container.close()
                except Exception:
                    pass
    raise HTTPException(400, f"Could not decode audio file ({last_err or 'unsupported format'})")


async def _stream_upload_to_tempfile(up: UploadFile, max_bytes: int = MAX_MUSIC_UPLOAD_BYTES) -> Path:
    """Stream UploadFile onto disk in 64KB chunks while enforcing a hard upload byte cap."""
    total = 0
    tmp_path = Path(tempfile.NamedTemporaryFile(prefix="charm_up_", suffix=".bin", delete=False).name)
    try:
        with open(tmp_path, "wb") as fp:
            while True:
                chunk = await up.read(65536)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_bytes:
                    raise HTTPException(413, f"Audio upload exceeds {max_bytes // (1024 * 1024)} MB limit")
                fp.write(chunk)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise
    if total < 64:
        tmp_path.unlink(missing_ok=True)
        raise HTTPException(400, "Uploaded audio file is empty")
    return tmp_path


def _encode_pcm_to_flac_file(pcm24k: bytes, dst_flac: Path, sr: int = SPEAKER_SR) -> float:
    """Losslessly compress 24kHz mono PCM16 into .flac on disk (~3x smaller than .pcm)."""
    import av  # type: ignore

    even = len(pcm24k) - (len(pcm24k) % 2)
    samples = np.frombuffer(pcm24k[:even], dtype="<i2")
    tmp = dst_flac.parent / f"{dst_flac.name}.tmp.{threading.get_ident()}"
    try:
        with av.open(str(tmp), mode="w", format="flac") as container:
            stream = container.add_stream("flac", rate=sr, layout="mono")
            step = 4096
            for i in range(0, samples.size, step):
                blk = samples[i : i + step]
                af = av.AudioFrame.from_ndarray(blk[None, :], format="s16", layout="mono")
                af.sample_rate = sr
                af.pts = i
                for pkt in stream.encode(af):
                    container.mux(pkt)
            for pkt in stream.encode(None):
                container.mux(pkt)
        tmp.replace(dst_flac)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise
    return round(samples.size / float(sr), 1)


def _decode_audio_to_24k_mono_pcm(raw_bytes: bytes, content_type: str = "", pcm_sr: int = 0) -> bytes:
    """Decode audio cleanly into 24 kHz mono PCM16 (helper wrapper)."""
    return _decode_audio_to_mono_pcm(raw_bytes, content_type=content_type, pcm_sr=pcm_sr, target_sr=24000)


def _synth_demo_song_pcm(sr: int = 16000) -> bytes:
    """Synthesize a warm retro synthwave/Rhodes bass + chord progression at sr mono for MAX98357 testing."""
    notes = [
        (261.63, 65.41), (329.63, 65.41), (392.00, 65.41), (493.88, 65.41),  # Cmaj7 / C2 bass
        (220.00, 55.00), (261.63, 55.00), (329.63, 55.00), (392.00, 55.00),  # Am7 / A1 bass
        (174.61, 87.31), (220.00, 87.31), (261.63, 87.31), (329.63, 87.31),  # Fmaj7 / F2 bass
        (196.00, 98.00), (246.94, 98.00), (293.66, 98.00), (392.00, 98.00),  # G6 / G2 bass
    ]
    step_s = 0.35
    n_step = int(sr * step_s)
    segments: list[np.ndarray] = []
    t_step = np.linspace(0.0, step_s, n_step, endpoint=False, dtype=np.float32)
    env = np.minimum(1.0, t_step / 0.012) * np.exp(-t_step * 3.1)
    bass_env = np.minimum(1.0, t_step / 0.015) * np.exp(-t_step * 1.4)
    for freq, bass in notes:
        lead = (
            0.52 * np.sin(2.0 * np.pi * freq * t_step)
            + 0.22 * np.sin(2.0 * np.pi * freq * 2.0 * t_step)
            + 0.08 * np.sin(2.0 * np.pi * freq * 3.0 * t_step)
        ) * env * 0.42
        sub = (0.36 * np.sin(2.0 * np.pi * bass * t_step) + 0.14 * np.sin(2.0 * np.pi * bass * 2.0 * t_step)) * bass_env
        segments.append(lead + sub)
    full = np.concatenate(segments)
    return np.clip(full * 32767.0, -32768, 32767).astype("<i2").tobytes()


def _stop_speaker_playback(reset_pos: bool = True) -> None:
    _SPEAKER_STOP.set()
    with _SPEAKER_LOCK:
        _SPEAKER["play_gen"] = int(_SPEAKER["play_gen"]) + 1
        old_th = _SPEAKER.get("worker_thread")
        _SPEAKER["playing"] = False
        _SPEAKER["paused"] = False
        if reset_pos:
            _SPEAKER["pos_bytes"] = 0
            _SPEAKER["elapsed_s"] = 0.0
            _SPEAKER["loaded"] = False
            _SPEAKER["raw_pcm"] = b""
            _SPEAKER["mastered_pcm"] = b""
            _SPEAKER["spectrum"] = []
            _SPEAKER["is_radio"] = False
            _SPEAKER["radio_station_id"] = None
            _SPEAKER["radio_url"] = None
            _SPEAKER["radio_error"] = None
            _SPEAKER["radio_buffering"] = False
            _SPEAKER["live_bars"] = [0] * 16
            _SPEAKER["sleep_until"] = 0.0
    if old_th is not None and old_th.is_alive() and old_th is not threading.current_thread():
        old_th.join(timeout=0.2)
    if CAM.connected:
        CAM.reset_speaker_credits()
        CAM.send_cmd("SPKSTOP")
        CAM.spk_cred_event.wait(0.15)
    _sync_avstream()


def _spawn_speaker_stream(gen: int) -> None:
    """Start closed-loop credit-paced USB audio streamer from _SPEAKER['pos_bytes']."""
    _SPEAKER_STOP.clear()

    def _worker() -> None:
        with _SPEAKER_LOCK:
            if _SPEAKER["play_gen"] != gen:
                return
            pcm = _SPEAKER["mastered_pcm"]
            start_off = int(_SPEAKER["pos_bytes"]) & ~1
            dur_s = float(_SPEAKER["duration_s"])
            cur_sr = int(_SPEAKER.get("spk_rate") or 16000)

        chunk_bytes = 1152  # ~24ms @ 24kHz mono PCM16 (clean 1536B ASCII Base64 packet)
        bytes_per_sec = cur_sr * 2.0
        chunk_s = chunk_bytes / bytes_per_sec
        target_cushion_bytes = 65536  # ~1.36s cushion inside 256KB PSRAM ring
        max_in_flight_per_tick = 11520  # max 10 x 1152B = 240ms per 35ms credit tick (<24% of 64KB RX)

        if start_off >= len(pcm):
            start_off = 0

        if CAM.connected:
            CAM.reset_speaker_credits()

        total_bytes = len(pcm)
        off = start_off
        seek_s = start_off / bytes_per_sec
        t_start = time.monotonic()
        chunk_idx = 0
        prefill_bytes_target = 23040  # 20 x 1152B = 480ms rock-solid start cushion
        prev_vol = -1
        last_cred_seq = CAM.spk_cred_seq
        in_flight_bytes = 0

        def _scale_chunk(raw_chunk: bytes, is_first: bool, cur_vol: int, sleep_fade: float = 1.0) -> bytes:
            nonlocal prev_vol
            samples = np.frombuffer(raw_chunk, dtype="<i2").astype(np.float32)
            if prev_vol < 0:
                prev_vol = cur_vol
            if prev_vol != cur_vol:
                ramp_g = np.linspace((prev_vol / 100.0) ** 1.1, (cur_vol / 100.0) ** 1.1, samples.size, dtype=np.float32)
                samples = samples * ramp_g
                prev_vol = cur_vol
            elif cur_vol != 100:
                samples = samples * ((cur_vol / 100.0) ** 1.1)
            if sleep_fade < 0.999:
                samples = samples * sleep_fade
            if is_first and samples.size > 48:
                fade_n = min(samples.size // 2, int(cur_sr * 0.008))
                samples[:fade_n] *= np.linspace(0.0, 1.0, fade_n, dtype=np.float32)
            return np.clip(samples, -32768.0, 32767.0).astype("<i2").tobytes()

        while off < total_bytes:
            if _SPEAKER_STOP.is_set():
                return
            with _SPEAKER_LOCK:
                if _SPEAKER["play_gen"] != gen:
                    return
                cur_vol = int(_SPEAKER["volume"])
                sleep_until = float(_SPEAKER.get("sleep_until") or 0.0)

            sleep_fade = 1.0
            if sleep_until > 0.0:
                rem_sleep = sleep_until - time.time()
                if rem_sleep <= 0.0:
                    with _SPEAKER_LOCK:
                        if _SPEAKER["play_gen"] == gen:
                            _SPEAKER["sleep_until"] = 0.0
                            _SPEAKER["playing"] = False
                            _SPEAKER["paused"] = True
                    if CAM.connected:
                        CAM.send_cmd("SPKSTOP")
                    _sync_avstream()
                    return
                if rem_sleep < 4.0:
                    sleep_fade = max(0.0, rem_sleep / 4.0)

            if CAM.connected:
                cur_cred_seq = CAM.spk_cred_seq
                if cur_cred_seq != last_cred_seq:
                    last_cred_seq = cur_cred_seq
                    in_flight_bytes = 0
                has_cred = (CAM.spk_cred_ts > 0.0) and ((time.time() - CAM.spk_cred_ts) < 0.35)
                if chunk_idx * chunk_bytes < prefill_bytes_target:
                    send_now = True
                elif has_cred:
                    projected = CAM.spk_avail_bytes + in_flight_bytes + chunk_bytes
                    send_now = (projected <= target_cushion_bytes) and (in_flight_bytes < max_in_flight_per_tick)
                else:
                    target_t = t_start + (chunk_idx - 4) * chunk_s
                    send_now = time.monotonic() >= target_t

                if not send_now:
                    if has_cred and CAM.spk_played_samples > 0:
                        real_s = min(dur_s, seek_s + CAM.spk_played_samples / float(cur_sr))
                        with _SPEAKER_LOCK:
                            if _SPEAKER["play_gen"] == gen:
                                _SPEAKER["elapsed_s"] = round(real_s, 1)
                    CAM.spk_cred_event.wait(0.012)
                    CAM.spk_cred_event.clear()
                    continue

                raw_chunk = pcm[off : off + chunk_bytes]
                scaled = _scale_chunk(raw_chunk, chunk_idx == 0, cur_vol, sleep_fade)
                if not CAM.send_speaker_pcm(scaled):
                    break
                in_flight_bytes += len(raw_chunk)
                off = min(total_bytes, off + len(raw_chunk))
                chunk_idx += 1
                with _SPEAKER_LOCK:
                    if _SPEAKER["play_gen"] == gen:
                        _SPEAKER["pos_bytes"] = off
                        if has_cred and CAM.spk_played_samples > 0:
                            _SPEAKER["elapsed_s"] = round(min(dur_s, seek_s + CAM.spk_played_samples / float(cur_sr)), 1)
                        else:
                            _SPEAKER["elapsed_s"] = round(min(dur_s, off / bytes_per_sec), 1)
                if chunk_idx * chunk_bytes < prefill_bytes_target:
                    time.sleep(0.004)
                else:
                    time.sleep(0.002)
            else:
                target_t = t_start + chunk_idx * chunk_s
                while True:
                    if _SPEAKER_STOP.is_set():
                        return
                    with _SPEAKER_LOCK:
                        if _SPEAKER["play_gen"] != gen:
                            return
                    rem = target_t - time.monotonic()
                    if rem <= 0.0:
                        break
                    time.sleep(min(0.015, rem))
                off = min(total_bytes, off + chunk_bytes)
                chunk_idx += 1
                with _SPEAKER_LOCK:
                    if _SPEAKER["play_gen"] == gen:
                        _SPEAKER["pos_bytes"] = off
                        _SPEAKER["elapsed_s"] = round(min(dur_s, off / bytes_per_sec), 1)

        drain_deadline = time.monotonic() + (1.6 if CAM.connected else 0.35)
        while time.monotonic() < drain_deadline:
            if _SPEAKER_STOP.is_set():
                return
            with _SPEAKER_LOCK:
                if _SPEAKER["play_gen"] != gen:
                    return
                if CAM.connected and CAM.spk_cred_ts > 0.0 and CAM.spk_played_samples > 0:
                    _SPEAKER["elapsed_s"] = round(min(dur_s, seek_s + CAM.spk_played_samples / float(cur_sr)), 1)
                    if CAM.spk_avail_bytes <= 64 and (time.time() - CAM.spk_cred_ts) < 0.25:
                        break
            time.sleep(0.025)

        with _SPEAKER_LOCK:
            if _SPEAKER["play_gen"] == gen:
                _SPEAKER["playing"] = False
                _SPEAKER["paused"] = False
                _SPEAKER["pos_bytes"] = 0
                _SPEAKER["elapsed_s"] = round(dur_s, 1)
        _sync_avstream()

    th = threading.Thread(target=_worker, daemon=True, name="charm-speaker")
    with _SPEAKER_LOCK:
        _SPEAKER["worker_thread"] = th
    th.start()


def _start_speaker_playback(
    raw_pcm: bytes,
    title: str,
    volume: int,
    eq_mode: str = "flat",
    sr: int = 16000,
    track_id: str | None = None,
    artist: str = "—",
) -> dict[str, Any]:
    raw_pcm = raw_pcm[: len(raw_pcm) - (len(raw_pcm) % 2)]
    if len(raw_pcm) < 64:
        raise HTTPException(400, "Audio clip too short")
    max_bytes = sr * 2 * 60 * 90
    if len(raw_pcm) > max_bytes:
        raw_pcm = raw_pcm[:max_bytes]

    mode = eq_mode if eq_mode in isp.NOVA_EQ_PROFILES else "flat"
    mastered = isp.master_speaker_pcm(raw_pcm, eq_mode=mode, sr=sr)
    spectrum: list[list[int]] | None = None
    if track_id and mode == "flat" and sr == SPEAKER_SR:
        sp_p = _music_spec_path(track_id)
        if sp_p.is_file():
            try:
                loaded_sp = json.loads(sp_p.read_text(encoding="utf-8"))
                if isinstance(loaded_sp, list) and loaded_sp:
                    spectrum = loaded_sp
            except Exception:
                spectrum = None
    if spectrum is None:
        spectrum = isp.compute_track_spectrum(mastered, sr=sr, fps=12, bands=16)

    vol = max(0, min(100, int(volume)))
    dur_s = len(mastered) / float(sr * 2)

    _SPEAKER_STOP.set()
    with _SPEAKER_LOCK:
        gen = int(_SPEAKER["play_gen"]) + 1
        old_th = _SPEAKER.get("worker_thread")
        _SPEAKER.update({
            "play_gen": gen,
            "playing": True,
            "paused": False,
            "loaded": True,
            "track_id": track_id,
            "title": (title or "Song").strip()[:80] or "Song",
            "artist": (artist or "—").strip()[:80] or "—",
            "eq_mode": mode,
            "volume": vol,
            "spk_rate": sr,
            "pos_bytes": 0,
            "elapsed_s": 0.0,
            "duration_s": round(dur_s, 1),
            "raw_pcm": raw_pcm,
            "mastered_pcm": mastered,
            "spectrum": spectrum,
            "is_radio": False,
            "radio_station_id": None,
            "radio_url": None,
            "radio_error": None,
            "live_bars": [0] * 16,
        })
    if old_th is not None and old_th.is_alive() and old_th is not threading.current_thread():
        old_th.join(timeout=0.22)
    if CAM.connected:
        CAM.reset_speaker_credits()
        CAM.send_cmd("SPKSTOP")
        CAM.spk_cred_event.wait(0.16)
    _sync_avstream()
    _spawn_speaker_stream(gen)
    return _speaker_public_status()


def _spawn_radio_stream(gen: int) -> None:
    """Pipe a live HTTP/HTTPS Internet Radio stream through PyAV into the credit-paced MAX98357A speaker."""
    _SPEAKER_STOP.clear()

    def _worker() -> None:
        import av  # type: ignore

        with _SPEAKER_LOCK:
            if _SPEAKER["play_gen"] != gen:
                return
            url = str(_SPEAKER.get("radio_url") or "")
            cur_sr = int(_SPEAKER.get("spk_rate") or 24000)
            station_id = str(_SPEAKER.get("radio_station_id") or "")
            st_row = db.get_radio_station(station_id) if station_id else None
            is_quran_radio = bool(st_row and st_row.get("category") == "quran")

        if not url:
            return

        chunk_bytes = 1152
        bytes_per_sec = cur_sr * 2.0
        chunk_s = chunk_bytes / bytes_per_sec
        target_cushion_bytes = 65536
        max_in_flight_per_tick = 11520
        prefill_bytes_target = 23040
        t_started = time.monotonic()
        last_habit_ts = t_started
        prev_vol = -1
        retries = 0
        radio_eq = qr.StreamingRadioEq(sr=cur_sr)
        fft_ring = np.zeros(1024, dtype="<i2")
        smooth_bars = [0] * 16

        def _scale_radio_chunk(raw_chunk: bytes, is_first: bool, cur_vol: int, cur_eq: str, sleep_fade: float = 1.0) -> bytes:
            nonlocal prev_vol
            samples = np.frombuffer(raw_chunk, dtype="<i2").astype(np.float32)
            gains = isp.NOVA_EQ_PROFILES.get(cur_eq, isp.NOVA_EQ_PROFILES["flat"])
            samples = radio_eq.process(samples, gains, apply_eq=(cur_eq != "flat"))
            if prev_vol < 0:
                prev_vol = cur_vol
            if prev_vol != cur_vol:
                ramp_g = np.linspace((prev_vol / 100.0) ** 1.1, (cur_vol / 100.0) ** 1.1, samples.size, dtype=np.float32)
                samples = samples * ramp_g
                prev_vol = cur_vol
            elif cur_vol != 100:
                samples = samples * ((cur_vol / 100.0) ** 1.1)
            if sleep_fade < 0.999:
                samples = samples * sleep_fade
            if is_first and samples.size > 48:
                fade_n = min(samples.size // 2, int(cur_sr * 0.012))
                samples[:fade_n] *= np.linspace(0.0, 1.0, fade_n, dtype=np.float32)
            return np.clip(samples, -32768.0, 32767.0).astype("<i2").tobytes()

        while retries <= 4:
            if _SPEAKER_STOP.is_set():
                return
            with _SPEAKER_LOCK:
                if _SPEAKER["play_gen"] != gen:
                    return
            container = None
            try:
                container = av.open(
                    url,
                    options={
                        "reconnect": "1",
                        "reconnect_streamed": "1",
                        "reconnect_delay_max": "4",
                        "rw_timeout": "10000000",
                        "user_agent": qr._UA,
                    },
                )
                streams = [s for s in container.streams if s.type == "audio"]
                if not streams:
                    raise RuntimeError("No audio stream found at radio URL")
                a_stream = streams[0]
                resampler = av.AudioResampler(format="s16", layout="mono", rate=cur_sr)
                if CAM.connected:
                    CAM.reset_speaker_credits()

                pcm_buf = bytearray()
                chunk_idx = 0
                last_cred_seq = CAM.spk_cred_seq
                in_flight_bytes = 0
                t_pace0 = time.monotonic()
                retries = 0
                with _SPEAKER_LOCK:
                    if _SPEAKER["play_gen"] == gen:
                        _SPEAKER["radio_error"] = None
                        _SPEAKER["radio_buffering"] = False

                for pkt in container.demux(a_stream):
                    if _SPEAKER_STOP.is_set():
                        return
                    with _SPEAKER_LOCK:
                        if _SPEAKER["play_gen"] != gen:
                            return
                    try:
                        frames = pkt.decode()
                    except Exception:
                        continue
                    for frm in frames:
                        try:
                            out_frames = resampler.resample(frm)
                        except Exception:
                            continue
                        for of in out_frames:
                            arr = np.asarray(of.to_ndarray(), dtype="<i2").reshape(-1)
                            if arr.size > 0:
                                pcm_buf.extend(arr.tobytes())

                    while len(pcm_buf) >= chunk_bytes:
                        if _SPEAKER_STOP.is_set():
                            return
                        with _SPEAKER_LOCK:
                            if _SPEAKER["play_gen"] != gen:
                                return
                            cur_vol = int(_SPEAKER["volume"])
                            cur_eq = str(_SPEAKER.get("eq_mode") or "flat")
                            sleep_until = float(_SPEAKER.get("sleep_until") or 0.0)

                        sleep_fade = 1.0
                        if sleep_until > 0.0:
                            rem_sleep = sleep_until - time.time()
                            if rem_sleep <= 0.0:
                                with _SPEAKER_LOCK:
                                    if _SPEAKER["play_gen"] == gen:
                                        _SPEAKER["sleep_until"] = 0.0
                                        _SPEAKER["playing"] = False
                                        _SPEAKER["paused"] = True
                                        _SPEAKER["live_bars"] = [0] * 16
                                if CAM.connected:
                                    CAM.send_cmd("SPKSTOP")
                                _sync_avstream()
                                return
                            if rem_sleep < 4.0:
                                sleep_fade = max(0.0, rem_sleep / 4.0)

                        raw_chunk = bytes(pcm_buf[:chunk_bytes])
                        del pcm_buf[:chunk_bytes]
                        scaled = _scale_radio_chunk(raw_chunk, chunk_idx == 0, cur_vol, cur_eq, sleep_fade)

                        # Roll crisp 1024-sample FFT window for smooth studio-grade scopes
                        s_arr = np.frombuffer(scaled, dtype="<i2")
                        n_s = min(s_arr.size, fft_ring.size)
                        fft_ring = np.roll(fft_ring, -n_s)
                        fft_ring[-n_s:] = s_arr[-n_s:]

                        if CAM.connected:
                            while True:
                                if _SPEAKER_STOP.is_set():
                                    return
                                with _SPEAKER_LOCK:
                                    if _SPEAKER["play_gen"] != gen:
                                        return
                                cur_cred_seq = CAM.spk_cred_seq
                                if cur_cred_seq != last_cred_seq:
                                    last_cred_seq = cur_cred_seq
                                    in_flight_bytes = 0
                                has_cred = (CAM.spk_cred_ts > 0.0) and ((time.time() - CAM.spk_cred_ts) < 0.35)
                                if chunk_idx * chunk_bytes < prefill_bytes_target:
                                    send_now = True
                                elif has_cred:
                                    projected = CAM.spk_avail_bytes + in_flight_bytes + chunk_bytes
                                    send_now = (projected <= target_cushion_bytes) and (in_flight_bytes < max_in_flight_per_tick)
                                else:
                                    send_now = time.monotonic() >= (t_pace0 + (chunk_idx - 4) * chunk_s)
                                if send_now:
                                    break
                                CAM.spk_cred_event.wait(0.012)
                                CAM.spk_cred_event.clear()

                            if not CAM.send_speaker_pcm(scaled):
                                return
                            in_flight_bytes += len(raw_chunk)
                            time.sleep(0.002)
                        else:
                            target_t = t_pace0 + chunk_idx * chunk_s
                            while True:
                                if _SPEAKER_STOP.is_set():
                                    return
                                with _SPEAKER_LOCK:
                                    if _SPEAKER["play_gen"] != gen:
                                        return
                                rem = target_t - time.monotonic()
                                if rem <= 0.0:
                                    break
                                time.sleep(min(0.015, rem))

                        chunk_idx += 1
                        now_m = time.monotonic()
                        if chunk_idx % 4 == 0:
                            smooth_bars = qr.compute_chunk_spectrum_16(fft_ring, sr=cur_sr, prev_bars=smooth_bars)
                            with _SPEAKER_LOCK:
                                if _SPEAKER["play_gen"] == gen:
                                    _SPEAKER["live_bars"] = smooth_bars
                                    _SPEAKER["elapsed_s"] = round(now_m - t_started, 1)
                        if is_quran_radio and (now_m - last_habit_ts) >= 30.0:
                            delta_s = now_m - last_habit_ts
                            last_habit_ts = now_m
                            try:
                                db.log_quran_activity(seconds=delta_s)
                            except Exception:
                                pass
            except Exception as exc:
                retries += 1
                with _SPEAKER_LOCK:
                    if _SPEAKER["play_gen"] == gen:
                        _SPEAKER["radio_error"] = str(exc)[:140]
                if retries > 4:
                    break
                time.sleep(min(2.5, 0.7 * retries))
            finally:
                if container is not None:
                    try:
                        container.close()
                    except Exception:
                        pass

        with _SPEAKER_LOCK:
            if _SPEAKER["play_gen"] == gen:
                _SPEAKER["playing"] = False
                _SPEAKER["paused"] = False
                _SPEAKER["live_bars"] = [0] * 16
        _sync_avstream()

    th = threading.Thread(target=_worker, daemon=True, name="charm-radio")
    with _SPEAKER_LOCK:
        _SPEAKER["worker_thread"] = th
    th.start()


def _start_radio_playback(
    url: str,
    title: str,
    subtitle: str = "Live Internet Radio",
    station_id: str | None = None,
    volume: int = 80,
    eq_mode: str = "flat",
) -> dict[str, Any]:
    clean_url = qr.validate_radio_url(url)
    sr = _active_spk_sr()
    vol = max(0, min(100, int(volume)))
    mode = eq_mode if eq_mode in isp.NOVA_EQ_PROFILES else "flat"

    _SPEAKER_STOP.set()
    with _SPEAKER_LOCK:
        gen = int(_SPEAKER["play_gen"]) + 1
        old_th = _SPEAKER.get("worker_thread")
        _SPEAKER.update({
            "play_gen": gen,
            "playing": True,
            "paused": False,
            "loaded": True,
            "is_radio": True,
            "radio_station_id": station_id,
            "radio_url": clean_url,
            "radio_error": None,
            "radio_buffering": True,
            "track_id": None,
            "title": (title or "Live Radio").strip()[:80],
            "artist": (subtitle or "Live Internet Radio").strip()[:80],
            "eq_mode": mode,
            "volume": vol,
            "spk_rate": sr,
            "pos_bytes": 0,
            "elapsed_s": 0.0,
            "duration_s": 0.0,
            "raw_pcm": b"",
            "mastered_pcm": b"",
            "spectrum": [],
            "live_bars": [0] * 16,
        })
    if old_th is not None and old_th.is_alive() and old_th is not threading.current_thread():
        old_th.join(timeout=0.35)
    if CAM.connected:
        CAM.reset_speaker_credits()
        CAM.send_cmd("SPKSTOP")
        CAM.spk_cred_event.wait(0.16)
    _sync_avstream()
    _spawn_radio_stream(gen)
    return _speaker_public_status()


def _timelapse_public_status() -> dict[str, Any]:
    with _TIMELAPSE_LOCK:
        active = bool(_TIMELAPSE["active"])
        elapsed = (time.time() - float(_TIMELAPSE["started_at"])) if active and _TIMELAPSE["started_at"] else 0.0
        return {
            "active": active,
            "compiling": bool(_TIMELAPSE["compiling"]),
            "interval_s": float(_TIMELAPSE["interval_s"]),
            "out_fps": int(_TIMELAPSE["out_fps"]),
            "frames_captured": int(_TIMELAPSE["frames_captured"]),
            "max_frames": int(_TIMELAPSE["max_frames"]),
            "elapsed_s": round(elapsed, 1),
            "last_photo_id": _TIMELAPSE["last_photo_id"],
        }


@asynccontextmanager
async def lifespan(_: FastAPI):
    db.init_db()
    repaired = db.reconcile_interrupted_rtx_jobs()
    if repaired:
        print(f"[CHARM-S3 v1.4] Reconciled {repaired} interrupted background render job(s)")
    if LAN_MODE:
        print(f"[CHARM-S3 v1.4] LAN/Tailscale mode ACTIVE — X-Charm-Token: {AUTH_TOKEN}")
    CAM.on_hardware_capture = _on_hw_shutter
    CAM.on_audio_stream = _on_audio_stream
    CAM.on_video_frame = _on_video_frame
    CAM.start()
    _SENTRY_STOP.clear()
    _TIMELAPSE_STOP.clear()
    _VIDEO_STOP.clear()
    _RTX_STOP.clear()
    threading.Thread(target=_sentry_worker, daemon=True, name="charm-sentry").start()
    threading.Thread(target=_timelapse_worker, daemon=True, name="charm-timelapse").start()
    threading.Thread(target=_rtx_upgrade_worker, daemon=True, name="charm-rtx-upgrade").start()
    yield
    _SENTRY_STOP.set()
    _TIMELAPSE_STOP.set()
    _VIDEO_STOP.set()
    _RTX_STOP.set()
    _stop_speaker_playback()
    with _LECTURE_LOCK:
        if _LECTURE["fp"] is not None:
            try:
                _LECTURE["fp"].close()
            except Exception:
                pass
            _LECTURE["fp"] = None
            _LECTURE["recording"] = False
    CAM.stop()


app = FastAPI(title="CHARM-S3 v1.4 Liquid Glass Studio", lifespan=lifespan)
app.add_middleware(
    CORSMiddleware,
    allow_origins=ALLOWED_ORIGINS,
    allow_credentials=False,
    allow_methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Content-Type", "X-Charm-Token", "Authorization"],
)


def _is_loopback_request(request: Request) -> bool:
    host = (request.client.host if request.client else "") or ""
    return host in ("127.0.0.1", "::1", "localhost")


@app.middleware("http")
async def lan_token_guard(request: Request, call_next):
    path = request.url.path
    if path.startswith("/api/") and request.method != "OPTIONS":
        if not _is_loopback_request(request):
            hdr_tok = request.headers.get("x-charm-token", "").strip()
            auth_hdr = request.headers.get("authorization", "").strip()
            bearer = auth_hdr[7:].strip() if auth_hdr.lower().startswith("bearer ") else ""
            qry_tok = request.query_params.get("token", "").strip()
            ck_tok = request.cookies.get("charm_token", "").strip()
            supplied = hdr_tok or bearer or qry_tok or ck_tok
            if not supplied or not secrets.compare_digest(supplied, AUTH_TOKEN):
                return JSONResponse(
                    {"detail": "Unauthorized — open pairing URL with ?token=... or pass X-Charm-Token header"},
                    status_code=401,
                )
            response = await call_next(request)
            if qry_tok and secrets.compare_digest(qry_tok, AUTH_TOKEN):
                response.set_cookie("charm_token", AUTH_TOKEN, httponly=True, samesite="lax")
            return response
    return await call_next(request)


@app.get("/api/auth/session")
def api_auth_session(request: Request):
    is_local = _is_loopback_request(request)
    return {
        "authenticated": True,
        "lan_mode": LAN_MODE,
        "loopback": is_local,
        "token": AUTH_TOKEN if is_local else None,
    }


@app.get("/api/benchmark/dncnn")
def api_benchmark_dncnn(request: Request):
    if not _is_loopback_request(request):
        raise HTTPException(403, "Diagnostics restricted to localhost")
    return isp.benchmark_onnx_dncnn(batch_sizes=(1, 2))


def _build_status_payload(include_presets: bool = True) -> dict[str, Any]:
    with _LIVE_EDIT_LOCK:
        live_edit = dict(_LIVE_EDIT)
    with _SENTRY_LOCK:
        sentry_state = dict(_SENTRY)
    with _VIEW_HUD_LOCK:
        hud_state = dict(_VIEW_HUD)
    payload: dict[str, Any] = {
        "version": "1.4",
        "lan_mode": LAN_MODE,
        "connected": CAM.connected,
        "port": CAM.port_name,
        "paused": CAM.paused.is_set(),
        "demo": _DEMO_ON,
        "status_msg": CAM.status_msg,
        "telemetry": CAM.telemetry,
        "accel": isp.get_accel_info(),
        "dark_cal": isp.get_dark_cal_status(),
        "sentry": sentry_state,
        "timelapse": _timelapse_public_status(),
        "video": _video_public_status(),
        "hud": hud_state,
        "lecture": _lecture_public_status(),
        "speaker": _speaker_public_status(),
        "storage": _get_storage_telemetry(),
        "live_edit": live_edit,
    }
    if include_presets:
        payload["presets"] = isp.PRESETS
    return payload


@app.get("/api/status")
def api_status():
    return _build_status_payload(include_presets=True)


@app.websocket("/ws/telemetry")
async def ws_telemetry(websocket: WebSocket):
    """Push real-time audio FFT bars, elapsed time, sentry/camera status, and histogram over one WS."""
    host = (websocket.client.host if websocket.client else "") or ""
    if host not in ("127.0.0.1", "::1", "localhost"):
        qry_tok = websocket.query_params.get("token", "").strip()
        ck_tok = websocket.cookies.get("charm_token", "").strip()
        supplied = qry_tok or ck_tok
        if not supplied or not secrets.compare_digest(supplied, AUTH_TOKEN):
            await websocket.close(code=1008)
            return

    await websocket.accept()
    client_tab = "camera"
    first_frame = True
    last_hist_push = 0.0
    try:
        while True:
            st = _build_status_payload(include_presets=first_frame)
            first_frame = False
            spk = st.get("speaker") or {}
            lec = st.get("lecture") or {}
            vid = st.get("video") or {}
            tl = st.get("timelapse") or {}
            fast_mode = bool(
                (spk.get("playing") and not spk.get("paused"))
                or lec.get("recording")
                or vid.get("active")
                or tl.get("active")
            )
            msg: dict[str, Any] = {"type": "telemetry", "status": st}
            now = time.monotonic()
            if client_tab == "camera" and (st.get("connected") or st.get("demo")) and (now - last_hist_push >= 0.72):
                msg["histogram"] = await asyncio.to_thread(api_histogram, None)
                last_hist_push = now
            await websocket.send_json(msg)

            interval = 0.068 if fast_mode else 0.95
            try:
                raw_msg = await asyncio.wait_for(websocket.receive_text(), timeout=interval)
                try:
                    parsed = json.loads(raw_msg)
                    if isinstance(parsed, dict) and parsed.get("tab") in ("camera", "darkroom", "lecture"):
                        client_tab = str(parsed["tab"])
                except Exception:
                    pass
            except asyncio.TimeoutError:
                pass
    except WebSocketDisconnect:
        pass
    except Exception:
        try:
            await websocket.close()
        except Exception:
            pass


@app.post("/api/speaker/play")
async def api_speaker_play(
    file: UploadFile | None = File(default=None),
    title: str = Form(default=""),
    volume: int = Form(default=75),
    eq_mode: str = Form(default="weeknd"),
    pcm_sr: int = Form(default=0),
    demo_track: bool = Form(default=False),
):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 via USB-C (or enable Demo Mode) to play audio on the speaker")
    sr = _active_spk_sr()
    if demo_track or file is None:
        pcm = _synth_demo_song_pcm(sr=sr)
        track_title = title.strip() or "CHARM Synthwave & Sub-Bass Demo"
    else:
        tmp_path = await _stream_upload_to_tempfile(file)
        try:
            if pcm_sr >= 4000 or (file.content_type or "") == "application/octet-stream":
                pcm = _decode_audio_to_mono_pcm(
                    raw_bytes=tmp_path.read_bytes(),
                    content_type=file.content_type or "",
                    pcm_sr=pcm_sr,
                    target_sr=sr,
                )
            else:
                pcm = _decode_audio_to_mono_pcm(file_path=tmp_path, content_type=file.content_type or "", target_sr=sr)
        finally:
            tmp_path.unlink(missing_ok=True)
        track_title = title.strip() or (file.filename or "Uploaded Track")
    return {"speaker": _start_speaker_playback(pcm, track_title, volume, eq_mode, sr=sr)}


@app.post("/api/speaker/pause")
def api_speaker_pause():
    with _SPEAKER_LOCK:
        if not _SPEAKER["loaded"]:
            not_loaded = True
        else:
            not_loaded = False
            was_paused = bool(_SPEAKER["paused"])
            was_playing = bool(_SPEAKER["playing"])
            is_radio = bool(_SPEAKER.get("is_radio", False))
            if was_playing and not was_paused:
                _SPEAKER_STOP.set()
                _SPEAKER["play_gen"] = int(_SPEAKER["play_gen"]) + 1
                _SPEAKER["paused"] = True
                _SPEAKER["playing"] = False
                action = "pause"
            else:
                gen = int(_SPEAKER["play_gen"]) + 1
                _SPEAKER["play_gen"] = gen
                _SPEAKER["paused"] = False
                _SPEAKER["playing"] = True
                action = "resume"
    if not_loaded:
        return {"speaker": _speaker_public_status()}
    if action == "pause":
        if CAM.connected:
            CAM.send_cmd("SPKSTOP")
        _sync_avstream()
    else:
        if not CAM.connected and not _DEMO_ON:
            raise HTTPException(503, "Camera not connected")
        _sync_avstream()
        if is_radio:
            _spawn_radio_stream(gen)
        else:
            _spawn_speaker_stream(gen)
    return {"speaker": _speaker_public_status()}


class SpeakerSeekReq(BaseModel):
    pos_s: float


@app.post("/api/speaker/seek")
def api_speaker_seek(body: SpeakerSeekReq):
    with _SPEAKER_LOCK:
        if not _SPEAKER["loaded"] or not _SPEAKER["mastered_pcm"]:
            not_loaded = True
        else:
            not_loaded = False
            pcm = _SPEAKER["mastered_pcm"]
            dur_s = float(_SPEAKER["duration_s"])
            cur_sr = int(_SPEAKER.get("spk_rate") or 16000)
            clamped_s = max(0.0, min(dur_s, float(body.pos_s)))
            new_pos = max(0, min(max(0, len(pcm) - 64), (int(clamped_s * cur_sr * 2) & ~1)))
            was_playing = bool(_SPEAKER["playing"]) and not bool(_SPEAKER["paused"])
            _SPEAKER["pos_bytes"] = new_pos
            _SPEAKER["elapsed_s"] = round(new_pos / float(cur_sr * 2), 1)
            gen = int(_SPEAKER["play_gen"]) + 1
            _SPEAKER["play_gen"] = gen
    if not_loaded:
        return {"speaker": _speaker_public_status()}
    if was_playing:
        _SPEAKER_STOP.set()
        with _SPEAKER_LOCK:
            old_th = _SPEAKER.get("worker_thread")
        if old_th is not None and old_th.is_alive() and old_th is not threading.current_thread():
            old_th.join(timeout=0.2)
        if CAM.connected:
            CAM.reset_speaker_credits()
            CAM.send_cmd("SPKSTOP")
            CAM.spk_cred_event.wait(0.15)
        _spawn_speaker_stream(gen)
    return {"speaker": _speaker_public_status()}


class SpeakerEqReq(BaseModel):
    eq_mode: str = "flat"


@app.post("/api/speaker/eq")
def api_speaker_eq(body: SpeakerEqReq):
    mode = body.eq_mode if body.eq_mode in isp.NOVA_EQ_PROFILES else "flat"
    with _SPEAKER_LOCK:
        _SPEAKER["eq_mode"] = mode
        if not _SPEAKER["loaded"] or not _SPEAKER["raw_pcm"]:
            not_loaded = True
        else:
            not_loaded = False
            raw_pcm = _SPEAKER["raw_pcm"]
            cur_sr = int(_SPEAKER.get("spk_rate") or 16000)
            was_playing = bool(_SPEAKER["playing"]) and not bool(_SPEAKER["paused"])
            pos_bytes = int(_SPEAKER["pos_bytes"])
    if not_loaded:
        return {"speaker": _speaker_public_status()}

    mastered = isp.master_speaker_pcm(raw_pcm, eq_mode=mode, sr=cur_sr)
    spectrum = isp.compute_track_spectrum(mastered, sr=cur_sr, fps=12, bands=16)
    with _SPEAKER_LOCK:
        _SPEAKER["mastered_pcm"] = mastered
        _SPEAKER["spectrum"] = spectrum
        _SPEAKER["pos_bytes"] = min(pos_bytes, max(0, len(mastered) - 64))
        gen = int(_SPEAKER["play_gen"]) + 1
        _SPEAKER["play_gen"] = gen
    if was_playing:
        _SPEAKER_STOP.set()
        with _SPEAKER_LOCK:
            old_th = _SPEAKER.get("worker_thread")
        if old_th is not None and old_th.is_alive() and old_th is not threading.current_thread():
            old_th.join(timeout=0.2)
        if CAM.connected:
            CAM.reset_speaker_credits()
            CAM.send_cmd("SPKSTOP")
            CAM.spk_cred_event.wait(0.15)
        _spawn_speaker_stream(gen)
    return {"speaker": _speaker_public_status()}


@app.post("/api/speaker/stop")
def api_speaker_stop():
    _stop_speaker_playback(reset_pos=True)
    return {"speaker": _speaker_public_status()}


class SpeakerVolReq(BaseModel):
    volume: int


@app.post("/api/speaker/volume")
def api_speaker_volume(body: SpeakerVolReq):
    with _SPEAKER_LOCK:
        _SPEAKER["volume"] = max(0, min(100, int(body.volume)))
    return {"speaker": _speaker_public_status()}


class SpeakerHifiReq(BaseModel):
    enabled: bool = True


@app.post("/api/speaker/hifi")
def api_speaker_hifi(body: SpeakerHifiReq):
    with _SPEAKER_LOCK:
        _SPEAKER["hifi_priority"] = bool(body.enabled)
    _sync_avstream()
    return {"speaker": _speaker_public_status()}


class SpeakerSleepReq(BaseModel):
    minutes: int = 0


@app.post("/api/speaker/sleep")
def api_speaker_sleep(body: SpeakerSleepReq):
    mins = max(0, min(180, int(body.minutes)))
    with _SPEAKER_LOCK:
        _SPEAKER["sleep_until"] = (time.time() + mins * 60.0) if mins > 0 else 0.0
    return {"speaker": _speaker_public_status()}


def _music_pcm_path(tid: str) -> Path:
    if not tid.replace("_", "").replace("-", "").isalnum():
        raise HTTPException(400, "Invalid track ID")
    p = (MUSIC_DIR / f"{tid}.pcm").resolve()
    if MUSIC_DIR.resolve() not in p.parents:
        raise HTTPException(400, "Invalid track path")
    return p


def _music_flac_path(tid: str) -> Path:
    if not tid.replace("_", "").replace("-", "").isalnum():
        raise HTTPException(400, "Invalid track ID")
    p = (MUSIC_DIR / f"{tid}.flac").resolve()
    if MUSIC_DIR.resolve() not in p.parents:
        raise HTTPException(400, "Invalid track path")
    return p


def _music_spec_path(tid: str) -> Path:
    if not tid.replace("_", "").replace("-", "").isalnum():
        raise HTTPException(400, "Invalid track ID")
    p = (MUSIC_DIR / f"{tid}_spec.json").resolve()
    if MUSIC_DIR.resolve() not in p.parents:
        raise HTTPException(400, "Invalid track path")
    return p


def _music_cover_path(tid: str) -> Path:
    if not tid.replace("_", "").replace("-", "").isalnum():
        raise HTTPException(400, "Invalid track ID")
    p = (MUSIC_DIR / f"{tid}_cover.jpg").resolve()
    if MUSIC_DIR.resolve() not in p.parents:
        raise HTTPException(400, "Invalid track path")
    return p


def _music_lyrics_path(tid: str) -> Path:
    if not tid.replace("_", "").replace("-", "").isalnum():
        raise HTTPException(400, "Invalid track ID")
    p = (MUSIC_DIR / f"{tid}_lyrics.json").resolve()
    if MUSIC_DIR.resolve() not in p.parents:
        raise HTTPException(400, "Invalid track path")
    return p


def _normalize_cover_jpeg(img_bytes: bytes) -> bytes | None:
    if not img_bytes or len(img_bytes) < 64:
        return None
    try:
        im = Image.open(io.BytesIO(img_bytes)).convert("RGB")
        sq = ImageOps.fit(im, (320, 320), method=Image.Resampling.LANCZOS)
        out = io.BytesIO()
        sq.save(out, format="JPEG", quality=88, optimize=True)
        return out.getvalue()
    except Exception:
        return None


def _extract_raw_embedded_picture(raw: bytes) -> bytes | None:
    """Fallback binary ID3v2 APIC, MP4 covr atom, or FLAC PICTURE extractor."""
    # 1. ID3v2 APIC
    if raw[:3] == b"ID3" and len(raw) > 16:
        try:
            ver = raw[3]
            sz = ((raw[6] & 0x7F) << 21) | ((raw[7] & 0x7F) << 14) | ((raw[8] & 0x7F) << 7) | (raw[9] & 0x7F)
            pos = 10
            if raw[5] & 0x40 and pos + 4 <= len(raw):
                ext = int.from_bytes(raw[pos : pos + 4], "big")
                pos += ext
            end = min(len(raw), 10 + sz)
            while pos + 10 <= end:
                fid = raw[pos : pos + 4]
                if not all(65 <= b <= 90 or 48 <= b <= 57 for b in fid):
                    break
                fsz = (
                    ((raw[pos + 4] & 0x7F) << 21) | ((raw[pos + 5] & 0x7F) << 14) | ((raw[pos + 6] & 0x7F) << 7) | (raw[pos + 7] & 0x7F)
                    if ver == 4
                    else int.from_bytes(raw[pos + 4 : pos + 8], "big")
                )
                if fsz <= 0 or pos + 10 + fsz > len(raw):
                    break
                if fid == b"APIC":
                    dp = pos + 10
                    enc = raw[dp]
                    dp += 1
                    z = raw.find(b"\x00", dp, pos + 10 + fsz)
                    if z < 0:
                        break
                    dp = z + 2  # skip null + pic type
                    if enc in (1, 2):
                        while dp + 1 < pos + 10 + fsz and not (raw[dp] == 0 and raw[dp + 1] == 0):
                            dp += 2
                        dp += 2
                    else:
                        z2 = raw.find(b"\x00", dp, pos + 10 + fsz)
                        dp = (z2 + 1) if z2 >= 0 else dp
                    pic = _normalize_cover_jpeg(raw[dp : pos + 10 + fsz])
                    if pic:
                        return pic
                pos += 10 + fsz
        except Exception:
            pass
    # 2. MP4/M4A covr atom
    idx = raw.find(b"covr")
    if 0 <= idx < len(raw) - 24:
        sub = raw[idx : idx + 2_000_000]
        d_idx = sub.find(b"data")
        if 0 <= d_idx < 64 and d_idx >= 4:
            asz = int.from_bytes(sub[d_idx - 4 : d_idx], "big")
            if 24 < asz <= len(sub) - d_idx + 4:
                pic = _normalize_cover_jpeg(sub[d_idx + 12 : d_idx - 4 + asz])
                if pic:
                    return pic
    return None


def _extract_audio_metadata_and_cover(raw_path: Path) -> tuple[str | None, str | None, bytes | None]:
    """Extract embedded cover art JPEG (320x320) + clean ID3/MP4 title & artist tags quickly."""
    tag_title: str | None = None
    tag_artist: str | None = None
    cover_jpg: bytes | None = None

    try:
        import av  # type: ignore

        with av.open(str(raw_path)) as container:
            meta = {str(k).lower(): str(v).strip() for k, v in (container.metadata or {}).items() if v}
            for s in container.streams:
                if s.type == "audio":
                    for k, v in (s.metadata or {}).items():
                        if v:
                            meta.setdefault(str(k).lower(), str(v).strip())
            tag_title = (meta.get("title") or "").strip() or None
            tag_artist = (meta.get("artist") or meta.get("album_artist") or "").strip() or None
            for vs in container.streams:
                if vs.type == "video":
                    try:
                        for frm in container.decode(vs):
                            im = frm.to_image().convert("RGB")
                            sq = ImageOps.fit(im, (320, 320), method=Image.Resampling.LANCZOS)
                            buf = io.BytesIO()
                            sq.save(buf, format="JPEG", quality=88, optimize=True)
                            cover_jpg = buf.getvalue()
                            break
                    except Exception:
                        continue
                if cover_jpg:
                    break
    except Exception:
        pass

    if cover_jpg is None:
        try:
            with open(raw_path, "rb") as fp:
                head_bytes = fp.read(4 * 1024 * 1024)
            cover_jpg = _extract_raw_embedded_picture(head_bytes)
        except Exception:
            pass

    return tag_title, tag_artist, cover_jpg


def _extract_embedded_id3_uslt(raw_path: Path) -> str | None:
    """Zero-dependency ID3v2.3 / ID3v2.4 USLT frame extractor for offline embedded synced lyrics."""
    try:
        with open(raw_path, "rb") as fp:
            hdr = fp.read(10)
            if len(hdr) < 10 or hdr[:3] != b"ID3":
                return None
            major = hdr[3]
            if major not in (3, 4):
                return None
            tag_size = ((hdr[6] & 0x7F) << 21) | ((hdr[7] & 0x7F) << 14) | ((hdr[8] & 0x7F) << 7) | (hdr[9] & 0x7F)
            body = fp.read(min(tag_size, 4 * 1024 * 1024))
        pos = 0
        n = len(body)
        while pos + 10 <= n:
            if body[pos] == 0:
                break
            fid = body[pos : pos + 4].decode("ascii", errors="ignore")
            if major == 4:
                fsize = ((body[pos + 4] & 0x7F) << 21) | ((body[pos + 5] & 0x7F) << 14) | ((body[pos + 6] & 0x7F) << 7) | (body[pos + 7] & 0x7F)
            else:
                fsize = (body[pos + 4] << 24) | (body[pos + 5] << 16) | (body[pos + 6] << 8) | body[pos + 7]
            pos += 10
            if fsize <= 0 or pos + fsize > n:
                break
            if fid == "USLT" and fsize > 5:
                enc = body[pos]
                frame = body[pos + 4 : pos + fsize]
                d = 0
                if enc in (1, 2):
                    while d + 1 < len(frame):
                        if frame[d] == 0 and frame[d + 1] == 0:
                            d += 2
                            break
                        d += 2
                else:
                    while d < len(frame):
                        if frame[d] == 0:
                            d += 1
                            break
                        d += 1
                codec = {0: "latin-1", 1: "utf-16", 2: "utf-16-be"}.get(enc, "utf-8")
                txt = frame[d:].decode(codec, errors="replace").strip()
                if txt:
                    return txt
            pos += fsize
    except Exception:
        return None
    return None


def _read_music_pcm24k(tid: str) -> bytes:
    flac_p = _music_flac_path(tid)
    if flac_p.is_file():
        return _decode_audio_to_mono_pcm(file_path=flac_p, target_sr=SPEAKER_SR, max_minutes=90)
    pcm_p = _music_pcm_path(tid)
    if pcm_p.is_file():
        return pcm_p.read_bytes()
    raise HTTPException(404, "Audio data missing on disk")


def _unlink_music_files(tid: str) -> None:
    _music_flac_path(tid).unlink(missing_ok=True)
    _music_pcm_path(tid).unlink(missing_ok=True)
    _music_spec_path(tid).unlink(missing_ok=True)
    _music_cover_path(tid).unlink(missing_ok=True)
    _music_lyrics_path(tid).unlink(missing_ok=True)
    _invalidate_storage_cache()


_LRC_LINE_RE = re.compile(r"\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]")


def _parse_lrc(lrc_text: str) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for raw_ln in (lrc_text or "").splitlines():
        tags = list(_LRC_LINE_RE.finditer(raw_ln))
        if not tags:
            continue
        text = _LRC_LINE_RE.sub("", raw_ln).strip()
        if not text:
            text = "♪"
        for m in tags:
            mins = int(m.group(1))
            secs = int(m.group(2))
            frac_raw = m.group(3) or "0"
            frac = int(frac_raw) / (1000.0 if len(frac_raw) == 3 else 100.0)
            t_sec = round(mins * 60.0 + secs + frac, 2)
            out.append({"t": t_sec, "text": text})
    out.sort(key=lambda r: r["t"])
    return out


def _clean_lyrics_query(name: str) -> str:
    s = re.sub(r"\.[^.]{2,5}$", "", (name or "").strip())
    s = re.sub(r"[-_\s]*\(\d{2,3}k(?:bps)?\)", "", s, flags=re.IGNORECASE)
    s = re.sub(r"\s*[\(\[](?:official|audio|video|lyric|lyrics|remix|bonus track|feat\.?[^\)\]]*|ft\.?[^\)\]]*)[\)\]]", "", s, flags=re.IGNORECASE)
    s = re.sub(r"\s*[-_]+\s*$", "", s)
    return re.sub(r"\s+", " ", s).strip()


def _fetch_lrclib_search(params: dict[str, str]) -> list[dict[str, Any]]:
    qs = urllib.parse.urlencode({k: v for k, v in params.items() if v})
    if not qs:
        return []
    req = urllib.request.Request(
        f"https://lrclib.net/api/search?{qs}",
        headers={"User-Agent": "CHARM-S3/1.4 (https://github.com/charm-s3)"},
    )
    with urllib.request.urlopen(req, timeout=5.0) as resp:
        data = json.loads(resp.read().decode("utf-8", errors="ignore"))
    return data if isinstance(data, list) else []


@app.get("/api/music/tracks/{tid}/lyrics")
def api_track_lyrics(
    tid: str,
    refresh: bool = Query(default=False),
    q: str = Query(default=""),
):
    cache_p = _music_lyrics_path(tid)
    prev_offset = 0.0
    if cache_p.is_file():
        try:
            cached = json.loads(cache_p.read_text(encoding="utf-8"))
            prev_offset = float(cached.get("offset_s", 0.0) or 0.0)
            if not refresh and not q.strip():
                if cached.get("found") or (time.time() - float(cached.get("fetched_at", 0))) < 86400:
                    return {**cached, "offset_s": prev_offset, "source": cached.get("source") or "cache"}
        except Exception:
            pass

    lib = db.get_music_library()
    track = next((t for t in lib.get("tracks", []) if t["id"] == tid), None)
    if not track:
        raise HTTPException(404, "Track not found")

    custom_q = q.strip()
    clean_title = custom_q or _clean_lyrics_query(str(track.get("name") or ""))
    artist = "" if custom_q else str(track.get("artist") or "").strip()
    if artist in ("—", "-", "Unknown"):
        artist = ""
    dur_s = float(track.get("duration_s") or 0.0)

    candidates: list[dict[str, Any]] = []
    net_err = False
    try:
        if clean_title and artist:
            candidates = _fetch_lrclib_search({"track_name": clean_title, "artist_name": artist})
        if not candidates and clean_title:
            candidates = _fetch_lrclib_search({"q": clean_title})
    except Exception:
        net_err = True

    best: dict[str, Any] | None = None
    best_score = -1e9
    for c in candidates:
        if not isinstance(c, dict):
            continue
        has_sync = bool(str(c.get("syncedLyrics") or "").strip())
        has_plain = bool(str(c.get("plainLyrics") or "").strip())
        if not has_sync and not has_plain:
            continue
        score = 100.0 if has_sync else 10.0
        cdur = float(c.get("duration") or 0.0)
        if dur_s > 10 and cdur > 10:
            score -= abs(dur_s - cdur) * 1.2
        if score > best_score:
            best_score = score
            best = c

    if best and str(best.get("syncedLyrics") or "").strip():
        lines = _parse_lrc(str(best["syncedLyrics"]))
        payload = {
            "found": bool(lines),
            "synced": True,
            "lines": lines,
            "plain": str(best.get("plainLyrics") or ""),
            "track_name": str(best.get("trackName") or clean_title),
            "artist_name": str(best.get("artistName") or artist or "—"),
            "offset_s": prev_offset,
            "fetched_at": time.time(),
            "source": "lrclib",
        }
        _atomic_write(cache_p, json.dumps(payload).encode("utf-8"))
        return payload

    if best and str(best.get("plainLyrics") or "").strip():
        plain = str(best["plainLyrics"]).strip()
        payload = {
            "found": True,
            "synced": False,
            "lines": [{"t": 0.0, "text": ln.strip()} for ln in plain.splitlines() if ln.strip()],
            "plain": plain,
            "track_name": str(best.get("trackName") or clean_title),
            "artist_name": str(best.get("artistName") or artist or "—"),
            "offset_s": prev_offset,
            "fetched_at": time.time(),
            "source": "lrclib",
        }
        _atomic_write(cache_p, json.dumps(payload).encode("utf-8"))
        return payload

    miss = {"found": False, "synced": False, "lines": [], "plain": "", "offset_s": prev_offset, "fetched_at": time.time()}
    if not net_err:
        try:
            _atomic_write(cache_p, json.dumps(miss).encode("utf-8"))
        except Exception:
            pass
    return {**miss, "source": "offline" if net_err else "none"}


class LyricsOffsetReq(BaseModel):
    offset_s: float = 0.0


@app.patch("/api/music/tracks/{tid}/lyrics")
def api_patch_track_lyrics(tid: str, body: LyricsOffsetReq):
    cache_p = _music_lyrics_path(tid)
    cur: dict[str, Any] = {"found": False, "synced": False, "lines": [], "plain": "", "fetched_at": time.time()}
    if cache_p.is_file():
        try:
            cur = json.loads(cache_p.read_text(encoding="utf-8"))
        except Exception:
            pass
    cur["offset_s"] = round(max(-30.0, min(30.0, float(body.offset_s))), 2)
    _atomic_write(cache_p, json.dumps(cur).encode("utf-8"))
    return cur


@app.post("/api/music/tracks/{tid}/lyrics")
async def api_upload_track_lyrics(tid: str, file: UploadFile = File(...)):
    raw = await file.read(1024 * 1024)
    if not raw:
        raise HTTPException(400, "Empty .lrc / lyrics file")
    text = raw.decode("utf-8", errors="ignore").strip()
    lines = _parse_lrc(text)
    synced = bool(lines)
    if not synced:
        lines = [{"t": 0.0, "text": ln.strip()} for ln in text.splitlines() if ln.strip()]
    if not lines:
        raise HTTPException(400, "No lyric lines found in uploaded file")
    cache_p = _music_lyrics_path(tid)
    payload = {
        "found": True,
        "synced": synced,
        "lines": lines,
        "plain": "\n".join(x["text"] for x in lines),
        "offset_s": 0.0,
        "fetched_at": time.time(),
        "source": "custom_lrc",
    }
    _atomic_write(cache_p, json.dumps(payload).encode("utf-8"))
    return payload


@app.get("/api/music/tracks/{tid}/audio")
def api_track_audio_file(tid: str):
    flac_p = _music_flac_path(tid)
    if flac_p.is_file():
        return FileResponse(flac_p, media_type="audio/flac", headers={"Cache-Control": "public, max-age=3600"})
    raise HTTPException(404, "FLAC track audio not found")


@app.get("/api/music/library")
def api_music_library():
    lib = db.get_music_library()
    for t in lib.get("tracks", []):
        t["has_cover"] = _music_cover_path(str(t["id"])).is_file()
    return lib


@app.get("/api/music/tracks/{tid}/cover")
def api_track_cover(tid: str):
    p = _music_cover_path(tid)
    if not p.is_file():
        raise HTTPException(404, "No embedded cover art")
    return FileResponse(p, media_type="image/jpeg", headers={"Cache-Control": "public, max-age=86400"})


def _norm_track_key(s: str) -> str:
    base = re.sub(r"\.[^.]+$", "", (s or "").strip())
    base = re.sub(r"[-_\s]*\(\d{2,3}k(?:bps)?\)", "", base, flags=re.IGNORECASE)
    return re.sub(r"[^a-z0-9\u0900-\u0d7f]+", "", base.lower())


@app.post("/api/music/sync_cover")
async def api_music_sync_cover(
    file: UploadFile = File(...),
    track_id: str = Form(default=""),
):
    """Extract embedded cover art + artist from source audio file (or image) without slow audio decode."""
    tmp_path = await _stream_upload_to_tempfile(file)
    try:
        ctype = (file.content_type or "").lower()
        tag_title: str | None = None
        tag_artist: str | None = None
        cover_jpg: bytes | None = None
        if ctype.startswith("image/") or (file.filename or "").lower().endswith((".jpg", ".jpeg", ".png", ".webp")):
            cover_jpg = _normalize_cover_jpeg(tmp_path.read_bytes())
        else:
            tag_title, tag_artist, cover_jpg = _extract_audio_metadata_and_cover(tmp_path)
    finally:
        tmp_path.unlink(missing_ok=True)

    lib = db.get_music_library()
    tracks = lib.get("tracks", [])
    target = next((t for t in tracks if t["id"] == track_id), None) if track_id else None
    if target is None:
        raw_stem = (file.filename or "").rsplit(".", 1)[0]
        dash = raw_stem.find(" - ")
        stem_title = raw_stem[dash + 3 :] if dash > 0 else raw_stem
        cand_keys = {k for k in (_norm_track_key(raw_stem), _norm_track_key(stem_title), _norm_track_key(tag_title or "")) if k}
        for t in tracks:
            tk = _norm_track_key(str(t.get("name", "")))
            if tk and (tk in cand_keys or any(ck in tk or tk in ck for ck in cand_keys if len(ck) >= 4)):
                target = t
                break

    if not target:
        return {"updated": False, "track_id": None, "has_cover": False}

    tid = str(target["id"])
    has_cov = _music_cover_path(tid).is_file()
    if cover_jpg:
        _atomic_write(_music_cover_path(tid), cover_jpg)
        has_cov = True
    new_artist = tag_artist if (tag_artist and str(target.get("artist") or "—") == "—") else None
    updated = db.update_music_track(tid, artist=new_artist, has_cover=has_cov)
    _invalidate_storage_cache()
    return {"updated": bool(cover_jpg or new_artist), "track_id": tid, "has_cover": has_cov, "track": updated}


@app.post("/api/music/tracks/{tid}/cover")
async def api_upload_track_cover(tid: str, file: UploadFile = File(...)):
    tmp_path = await _stream_upload_to_tempfile(file, max_bytes=12 * 1024 * 1024)
    try:
        cover_jpg = _normalize_cover_jpeg(tmp_path.read_bytes())
    finally:
        tmp_path.unlink(missing_ok=True)
    if not cover_jpg:
        raise HTTPException(400, "Unsupported image file")
    _atomic_write(_music_cover_path(tid), cover_jpg)
    updated = db.update_music_track(tid, has_cover=True)
    if not updated:
        raise HTTPException(404, "Track not found")
    _invalidate_storage_cache()
    return {"track": updated, "library": db.get_music_library()}


@app.post("/api/music/import")
async def api_music_import(
    file: UploadFile = File(...),
    name: str = Form(default=""),
    artist: str = Form(default="—"),
    is_video: bool = Form(default=False),
    playlist_id: str = Form(default="p_default"),
    pcm_sr: int = Form(default=0),
):
    t_imp0 = time.perf_counter()
    tmp_path = await _stream_upload_to_tempfile(file)
    tag_title: str | None = None
    tag_artist: str | None = None
    cover_jpg: bytes | None = None
    embedded_lrc: str | None = None
    try:
        is_raw_pcm = pcm_sr >= 4000 or (file.content_type or "") == "application/octet-stream"
        if not is_raw_pcm:
            tag_title, tag_artist, cover_jpg = _extract_audio_metadata_and_cover(tmp_path)
            embedded_lrc = _extract_embedded_id3_uslt(tmp_path)
        if is_raw_pcm:
            pcm24k = _decode_audio_to_mono_pcm(
                raw_bytes=tmp_path.read_bytes(),
                content_type=file.content_type or "",
                pcm_sr=pcm_sr,
                target_sr=SPEAKER_SR,
            )
        else:
            pcm24k = _decode_audio_to_mono_pcm(file_path=tmp_path, content_type=file.content_type or "", target_sr=SPEAKER_SR)
    finally:
        tmp_path.unlink(missing_ok=True)

    max_bytes = SPEAKER_SR * 2 * 60 * 20
    if len(pcm24k) > max_bytes:
        pcm24k = pcm24k[:max_bytes]
    tid = f"t_{int(time.time() * 1000)}_{uuid.uuid4().hex[:5]}"
    dur_s = _encode_pcm_to_flac_file(pcm24k, _music_flac_path(tid), sr=SPEAKER_SR)
    has_cover = False
    if cover_jpg:
        _atomic_write(_music_cover_path(tid), cover_jpg)
        has_cover = True
    if embedded_lrc:
        try:
            emb_lines = _parse_lrc(embedded_lrc)
            emb_payload = {
                "found": bool(emb_lines or embedded_lrc.strip()),
                "synced": bool(emb_lines),
                "lines": emb_lines,
                "plain": embedded_lrc.strip(),
                "offset_s": 0.0,
                "fetched_at": time.time(),
                "source": "embedded",
            }
            _atomic_write(_music_lyrics_path(tid), json.dumps(emb_payload).encode("utf-8"))
        except Exception:
            pass
    try:
        flat_m = isp.master_speaker_pcm(pcm24k, eq_mode="flat", sr=SPEAKER_SR)
        spec_pre = isp.compute_track_spectrum(flat_m, sr=SPEAKER_SR, fps=12, bands=16)
        _atomic_write(_music_spec_path(tid), json.dumps(spec_pre).encode("utf-8"))
        del flat_m
    except Exception:
        pass
    del pcm24k

    raw_fname = (file.filename or "Track").rsplit(".", 1)[0]
    if not name.strip():
        dash = raw_fname.find(" - ")
        parsed_name = raw_fname[dash + 3 :].strip() if dash > 0 else (tag_title or raw_fname)
        parsed_artist = raw_fname[:dash].strip() if dash > 0 else (tag_artist or "—")
    else:
        parsed_name = name.strip()
        cand_artist = (artist or "—").strip() or "—"
        parsed_artist = tag_artist if (cand_artist == "—" and tag_artist) else cand_artist

    row = {
        "id": tid,
        "name": parsed_name[:120],
        "artist": parsed_artist[:80],
        "duration_s": dur_s,
        "is_video": bool(is_video),
        "fav": False,
        "has_cover": has_cover,
        "created_at": time.time(),
    }
    db.insert_music_track(row, playlist_id=playlist_id)
    _invalidate_storage_cache()
    return {
        "track": row,
        "library": db.get_music_library(),
        "preprocess_ms": round((time.perf_counter() - t_imp0) * 1000.0, 1),
    }


class PlaylistCreateReq(BaseModel):
    name: str


@app.post("/api/music/playlists")
def api_create_playlist(body: PlaylistCreateReq):
    nm = (body.name or "").strip()[:60]
    if not nm:
        raise HTTPException(400, "Playlist name required")
    pid = f"p_{int(time.time() * 1000)}_{uuid.uuid4().hex[:4]}"
    pl = db.create_playlist(pid, nm)
    return {"playlist": pl, "library": db.get_music_library()}


class PlaylistPatchReq(BaseModel):
    name: str | None = None
    track_ids: list[str] | None = None
    active: bool = False


@app.patch("/api/music/playlists/{pid}")
def api_patch_playlist(pid: str, body: PlaylistPatchReq):
    nm = body.name.strip()[:60] if body.name is not None else None
    if body.name is not None and not nm:
        raise HTTPException(400, "Playlist name required")
    orphans = db.update_playlist(pid, name=nm, track_ids=body.track_ids, set_active=body.active)
    for tid in orphans:
        _unlink_music_files(tid)
    return {"library": db.get_music_library()}


@app.delete("/api/music/playlists/{pid}")
def api_delete_playlist(pid: str):
    ok, orphans = db.delete_playlist(pid)
    if not ok:
        raise HTTPException(400, "Cannot delete the last remaining playlist")
    for tid in orphans:
        _unlink_music_files(tid)
    return {"library": db.get_music_library()}


@app.post("/api/music/tracks/{tid}/fav")
def api_toggle_track_fav(tid: str):
    res = db.toggle_track_fav(tid)
    if res is None:
        raise HTTPException(404, "Track not found")
    return {"id": tid, "fav": res, "library": db.get_music_library()}


class MusicTrackPatchReq(BaseModel):
    name: str | None = None
    artist: str | None = None


@app.patch("/api/music/tracks/{tid}")
def api_patch_track(tid: str, body: MusicTrackPatchReq):
    if body.name is not None and not body.name.strip():
        raise HTTPException(400, "Track title cannot be empty")
    updated = db.update_music_track(tid, name=body.name, artist=body.artist)
    if not updated:
        raise HTTPException(404, "Track not found")
    return {"track": updated, "library": db.get_music_library()}


class MusicTrackMoveReq(BaseModel):
    to_playlist_id: str
    from_playlist_id: str | None = None
    keep_source: bool = False


@app.post("/api/music/tracks/{tid}/move")
def api_move_track(tid: str, body: MusicTrackMoveReq):
    ok = db.move_music_track(
        tid,
        to_pid=body.to_playlist_id,
        from_pid=body.from_playlist_id,
        copy=bool(body.keep_source),
    )
    if not ok:
        raise HTTPException(404, "Track or target playlist not found")
    return {"library": db.get_music_library()}


class MusicPlayReq(BaseModel):
    track_id: str
    eq_mode: str = "flat"
    volume: int = 80


@app.post("/api/music/play")
def api_music_play(body: MusicPlayReq):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 via USB-C (or enable Demo Mode) to play audio on the speaker")
    lib = db.get_music_library()
    track = next((t for t in lib["tracks"] if t["id"] == body.track_id), None)
    if not track:
        raise HTTPException(404, "Track not found in library")
    pcm24k = _read_music_pcm24k(body.track_id)
    sr = _active_spk_sr()
    pcm_out = _resample_int16_mono(pcm24k, SPEAKER_SR, sr) if sr != SPEAKER_SR else pcm24k
    sp = _start_speaker_playback(
        pcm_out,
        track["name"],
        body.volume,
        body.eq_mode,
        sr=sr,
        track_id=track["id"],
        artist=track.get("artist") or "—",
    )
    return {"speaker": sp}


# ==============================================================================
# Track A: Quranly-Inspired Quran Companion + Live Internet Radio Tuner
# ==============================================================================

@app.get("/api/quran/catalog")
def api_quran_catalog():
    return {
        "surahs": qr.get_surah_catalog(),
        "reciters": [
            {
                "key": r["key"],
                "name": r["name"],
                "short": r["short"],
                "style": r["style"],
                "origin": r["origin"],
                "exact_sync": bool(r["exact_sync"]),
            }
            for r in qr.QURAN_RECITERS
        ],
        "shortcuts": qr.QURAN_SHORTCUTS,
        "habits": db.get_quran_habits(),
    }


@app.get("/api/quran/surah/{surah_num}/verses")
def api_quran_surah_verses(surah_num: int, refresh: bool = Query(default=False)):
    if surah_num < 1 or surah_num > 114:
        raise HTTPException(400, "Surah number must be between 1 and 114")
    try:
        return qr.fetch_surah_verses(surah_num, force_refresh=refresh)
    except Exception as exc:
        raise HTTPException(502, f"Could not load Surah {surah_num}: {exc}")


class QuranImportReq(BaseModel):
    surah: int
    reciter: str = "alafasy"
    play_now: bool = True
    eq_mode: str = "voice_hd"
    volume: int = 80
    force: bool = False


@app.post("/api/quran/import")
def api_quran_import(body: QuranImportReq):
    if body.surah < 1 or body.surah > 114:
        raise HTTPException(400, "Surah number must be between 1 and 114")

    surah_info = qr.get_surah_info(body.surah)
    if not surah_info:
        raise HTTPException(404, "Surah not found")
    rec = qr.get_reciter(body.reciter)
    db.set_pref("quran_reciter", rec["key"])

    with _QURAN_IMPORT_LOCK:
        return _run_quran_import_locked(body, surah_info, rec)


def _run_quran_import_locked(body: QuranImportReq, surah_info: dict[str, Any], rec: dict[str, Any]) -> dict[str, Any]:
    quran_pl = db.get_or_create_playlist("Quran", set_active=False)

    track_title = f"Surah {body.surah:03d} · {surah_info['name_simple']}"
    track_artist = rec["short"]

    # Reuse existing Surah + Reciter track if already imported into Quran playlist
    lib = db.get_music_library()
    existing_track = None
    if not body.force:
        q_tids = set(quran_pl.get("track_ids") or [])
        for t in lib.get("tracks", []):
            if t["id"] in q_tids and str(t.get("name", "")).lower() == track_title.lower() and str(t.get("artist", "")).lower() == track_artist.lower():
                if _music_flac_path(t["id"]).is_file() or _music_pcm_path(t["id"]).is_file():
                    existing_track = t
                    break

    reused = False
    if existing_track is not None:
        reused = True
        row = existing_track
        tid = str(row["id"])
        lyrics_p = _music_lyrics_path(tid)
        lyrics_payload = json.loads(lyrics_p.read_text(encoding="utf-8")) if lyrics_p.is_file() else None
        if not lyrics_payload or not lyrics_payload.get("found"):
            try:
                vdata = qr.fetch_surah_verses(body.surah)
                lines, exact = qr.build_synced_verse_lines(
                    vdata["verses"],
                    duration_s=float(row.get("duration_s") or 60.0),
                    bismillah_pre=bool(surah_info.get("bismillah_pre", True)),
                )
                lyrics_payload = {
                    "found": bool(lines),
                    "synced": True,
                    "exact_sync": exact,
                    "lines": lines,
                    "plain": "\n".join(x["text"] for x in lines),
                    "track_name": track_title,
                    "artist_name": track_artist,
                    "offset_s": 0.0,
                    "fetched_at": time.time(),
                    "source": "quran_sync",
                    "quran_meta": {
                        "surah": body.surah,
                        "name_simple": surah_info["name_simple"],
                        "name_arabic": surah_info["name_arabic"],
                        "translated_name": surah_info["translated_name"],
                        "reciter": rec["key"],
                        "reciter_name": rec["name"],
                        "verses_count": len(lines),
                    },
                }
                _atomic_write(lyrics_p, json.dumps(lyrics_payload, ensure_ascii=False).encode("utf-8"))
            except Exception:
                pass
    else:
        try:
            vdata = qr.fetch_surah_verses(body.surah)
            tmp_mp3, ts_map, audio_src = qr.fetch_surah_audio_and_timings(body.surah, rec["key"])
        except Exception as exc:
            raise HTTPException(502, str(exc))

        try:
            pcm24k = _decode_audio_to_mono_pcm(file_path=tmp_mp3, target_sr=SPEAKER_SR, max_minutes=90)
        finally:
            tmp_mp3.unlink(missing_ok=True)

        tid = f"q_{body.surah:03d}_{rec['key'][:6]}_{uuid.uuid4().hex[:5]}"
        dur_s = _encode_pcm_to_flac_file(pcm24k, _music_flac_path(tid), sr=SPEAKER_SR)
        try:
            cover_jpg = qr.render_surah_cover_jpeg(surah_info, rec["short"])
            _atomic_write(_music_cover_path(tid), cover_jpg)
            has_cover = True
        except Exception:
            has_cover = False
        try:
            flat_m = isp.master_speaker_pcm(pcm24k, eq_mode="flat", sr=SPEAKER_SR)
            spec_pre = isp.compute_track_spectrum(flat_m, sr=SPEAKER_SR, fps=12, bands=16)
            _atomic_write(_music_spec_path(tid), json.dumps(spec_pre).encode("utf-8"))
            del flat_m
        except Exception:
            pass
        del pcm24k

        lines, exact = qr.build_synced_verse_lines(
            vdata["verses"],
            duration_s=dur_s,
            timestamps_map=ts_map,
            bismillah_pre=bool(surah_info.get("bismillah_pre", True)),
        )
        lyrics_payload = {
            "found": bool(lines),
            "synced": True,
            "exact_sync": exact,
            "lines": lines,
            "plain": "\n".join(x["text"] for x in lines),
            "track_name": track_title,
            "artist_name": track_artist,
            "offset_s": 0.0,
            "fetched_at": time.time(),
            "source": audio_src,
            "quran_meta": {
                "surah": body.surah,
                "name_simple": surah_info["name_simple"],
                "name_arabic": surah_info["name_arabic"],
                "translated_name": surah_info["translated_name"],
                "reciter": rec["key"],
                "reciter_name": rec["name"],
                "verses_count": len(lines),
            },
        }
        _atomic_write(_music_lyrics_path(tid), json.dumps(lyrics_payload, ensure_ascii=False).encode("utf-8"))

        row = {
            "id": tid,
            "name": track_title[:120],
            "artist": track_artist[:80],
            "duration_s": dur_s,
            "is_video": False,
            "fav": False,
            "has_cover": has_cover,
            "created_at": time.time(),
        }
        db.insert_music_track(row, playlist_id=quran_pl["id"])
        _invalidate_storage_cache()

    habits = db.log_quran_activity(surah=body.surah, session_inc=1)
    sp = _speaker_public_status()
    if body.play_now and (CAM.connected or _DEMO_ON):
        pcm24k = _read_music_pcm24k(str(row["id"]))
        sr = _active_spk_sr()
        pcm_out = _resample_int16_mono(pcm24k, SPEAKER_SR, sr) if sr != SPEAKER_SR else pcm24k
        sp = _start_speaker_playback(
            pcm_out,
            row["name"],
            body.volume,
            body.eq_mode,
            sr=sr,
            track_id=row["id"],
            artist=row.get("artist") or track_artist,
        )

    return {
        "track": row,
        "reused": reused,
        "playlist_id": quran_pl["id"],
        "library": db.get_music_library(),
        "lyrics": lyrics_payload,
        "habits": habits,
        "speaker": sp,
    }


class QuranLinkTrackReq(BaseModel):
    track_id: str
    surah: int


@app.post("/api/quran/link-track")
def api_quran_link_track(body: QuranLinkTrackReq):
    if body.surah < 1 or body.surah > 114:
        raise HTTPException(400, "Surah number must be between 1 and 114")
    lib = db.get_music_library()
    track = next((t for t in lib.get("tracks", []) if t["id"] == body.track_id), None)
    if not track:
        raise HTTPException(404, "Track not found in library")
    surah_info = qr.get_surah_info(body.surah)
    if not surah_info:
        raise HTTPException(404, "Surah not found")
    try:
        vdata = qr.fetch_surah_verses(body.surah)
    except Exception as exc:
        raise HTTPException(502, f"Could not fetch Surah {body.surah} verses: {exc}")

    dur_s = float(track.get("duration_s") or 120.0)
    lines, _ = qr.build_synced_verse_lines(
        vdata["verses"],
        duration_s=dur_s,
        timestamps_map=None,
        bismillah_pre=bool(surah_info.get("bismillah_pre", True)),
    )
    payload = {
        "found": bool(lines),
        "synced": True,
        "exact_sync": False,
        "lines": lines,
        "plain": "\n".join(x["text"] for x in lines),
        "track_name": str(track.get("name") or surah_info["name_simple"]),
        "artist_name": str(track.get("artist") or "—"),
        "offset_s": 0.0,
        "fetched_at": time.time(),
        "source": "quran_linked",
        "quran_meta": {
            "surah": body.surah,
            "name_simple": surah_info["name_simple"],
            "name_arabic": surah_info["name_arabic"],
            "translated_name": surah_info["translated_name"],
            "verses_count": len(lines),
        },
    }
    _atomic_write(_music_lyrics_path(body.track_id), json.dumps(payload, ensure_ascii=False).encode("utf-8"))
    if not _music_cover_path(body.track_id).is_file():
        try:
            cov = qr.render_surah_cover_jpeg(surah_info, str(track.get("artist") or "Quran"))
            _atomic_write(_music_cover_path(body.track_id), cov)
            db.update_music_track(body.track_id, has_cover=True)
        except Exception:
            pass
    return {"track_id": body.track_id, "lyrics": payload, "library": db.get_music_library()}


@app.get("/api/quran/habits")
def api_quran_habits():
    return db.get_quran_habits()


class QuranHabitLogReq(BaseModel):
    verses: int = 0
    seconds: float = 0.0
    surah: int | None = None
    session_inc: int = 0


@app.post("/api/quran/habits/log")
def api_quran_habit_log(body: QuranHabitLogReq):
    return db.log_quran_activity(
        verses=body.verses,
        seconds=body.seconds,
        surah=body.surah,
        session_inc=body.session_inc,
    )


class QuranHabitGoalReq(BaseModel):
    daily_goal: int | None = None
    preferred_reciter: str | None = None


@app.patch("/api/quran/habits/goal")
def api_quran_habit_goal(body: QuranHabitGoalReq):
    if body.daily_goal is not None:
        g = max(1, min(500, int(body.daily_goal)))
        db.set_pref("quran_daily_goal", str(g))
    if body.preferred_reciter is not None:
        rec = qr.get_reciter(body.preferred_reciter)
        db.set_pref("quran_reciter", rec["key"])
    return db.get_quran_habits()


@app.get("/api/radio/stations")
def api_radio_stations():
    return {"stations": db.list_radio_stations(), "speaker": _speaker_public_status()}


class RadioPlayReq(BaseModel):
    station_id: str | None = None
    url: str | None = None
    name: str | None = None
    subtitle: str | None = None
    eq_mode: str = "flat"
    volume: int = 80


@app.post("/api/radio/play")
def api_radio_play(body: RadioPlayReq):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 via USB-C (or enable Demo Mode) to stream radio on the speaker")
    station = db.get_radio_station(body.station_id) if body.station_id else None
    url = str(station["url"]) if station else str(body.url or "")
    title = str(station["name"]) if station else (body.name or "Live Internet Radio")
    subtitle = str(station["subtitle"]) if station else (body.subtitle or "Live Stream")
    sid = str(station["id"]) if station else None
    try:
        sp = _start_radio_playback(
            url=url,
            title=title,
            subtitle=subtitle,
            station_id=sid,
            volume=body.volume,
            eq_mode=body.eq_mode,
        )
    except ValueError as exc:
        raise HTTPException(400, str(exc))
    return {"station": station, "speaker": sp}


class RadioStationCreateReq(BaseModel):
    name: str
    url: str
    category: str = "custom"
    subtitle: str = "Custom Stream"


@app.post("/api/radio/stations")
def api_radio_add_station(body: RadioStationCreateReq):
    nm = (body.name or "").strip()[:80]
    if not nm:
        raise HTTPException(400, "Station name required")
    try:
        clean_url = qr.validate_radio_url(body.url)
    except ValueError as exc:
        raise HTTPException(400, str(exc))
    sid = f"rad_c_{int(time.time() * 1000) % 100000}_{uuid.uuid4().hex[:4]}"
    st = db.add_radio_station(sid, nm, clean_url, category=body.category or "custom", subtitle=body.subtitle or "Custom Stream")
    return {"station": st, "stations": db.list_radio_stations()}


@app.delete("/api/radio/stations/{sid}")
def api_radio_delete_station(sid: str):
    if not db.delete_radio_station(sid):
        raise HTTPException(400, "Only custom radio stations can be deleted")
    return {"stations": db.list_radio_stations()}


@app.post("/api/radio/stations/{sid}/fav")
def api_radio_fav_station(sid: str):
    fav = db.toggle_radio_fav(sid)
    if fav is None:
        raise HTTPException(404, "Station not found")
    return {"id": sid, "fav": fav, "stations": db.list_radio_stations()}


@app.get("/api/radio/proxy/{sid}")
def api_radio_proxy(sid: str):
    """Browser audio preview passthrough strictly for saved DB radio stations (never an open proxy)."""
    st = db.get_radio_station(sid)
    if not st:
        raise HTTPException(404, "Station not found")
    try:
        clean_url = qr.validate_radio_url(str(st["url"]))
        req = urllib.request.Request(clean_url, headers={"User-Agent": qr._UA})
        resp = urllib.request.urlopen(req, timeout=10.0)
    except Exception as exc:
        raise HTTPException(502, f"Stream unavailable: {exc}")

    ctype = resp.headers.get("Content-Type") or "audio/mpeg"

    def _gen():
        try:
            while True:
                chunk = resp.read(16384)
                if not chunk:
                    break
                yield chunk
        except Exception:
            pass
        finally:
            try:
                resp.close()
            except Exception:
                pass

    return StreamingResponse(_gen(), media_type=ctype, headers={"Cache-Control": "no-store"})


class LectureStartReq(BaseModel):
    title: str = "Lecture Note"


@app.post("/api/lecture/start")
def api_lecture_start(body: LectureStartReq):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFRobot ESP32-S3 via USB-C (or enable Demo Mode) to record lecture audio")
    with _LECTURE_LOCK:
        if _LECTURE["recording"]:
            raise HTTPException(409, "Lecture recording already active")
        lid = time.strftime("%Y%m%d_%H%M%S_") + uuid.uuid4().hex[:5]
        ldir = LECTURES_DIR / lid
        ldir.mkdir(parents=True, exist_ok=True)
        fp = open(ldir / "raw.pcm", "wb")
        _LECTURE.update({
            "recording": True,
            "id": lid,
            "title": (body.title or "Lecture Note").strip()[:80] or "Lecture Note",
            "started_at": time.time(),
            "bytes": 0,
            "sample_rate": 16000,
            "rms_pct": 0.0,
            "peak_pct": 0.0,
            "peak_db": -60.0,
            "fp": fp,
            "dir": ldir,
        })
    if CAM.connected:
        CAM.send_cmd("MICMODE 1")
    return {"lecture": _lecture_public_status()}


@app.post("/api/lecture/stop")
def api_lecture_stop():
    if CAM.connected:
        CAM.send_cmd("MICMODE 0")
    time.sleep(0.12)
    with _LECTURE_LOCK:
        if not _LECTURE["recording"]:
            raise HTTPException(400, "No active lecture recording")
        lid = str(_LECTURE["id"])
        title = str(_LECTURE["title"])
        ldir: Path = _LECTURE["dir"]
        sr = int(_LECTURE["sample_rate"] or 16000)
        started_at = float(_LECTURE["started_at"])
        fp = _LECTURE["fp"]
        if fp is not None:
            try:
                fp.close()
            except Exception:
                pass
        _LECTURE["recording"] = False
        _LECTURE["fp"] = None

    _sync_avstream()
    raw_path = ldir / "raw.pcm"
    raw_pcm = raw_path.read_bytes() if raw_path.is_file() else b""
    if len(raw_pcm) < 64 and _DEMO_ON:
        # Demo fallback: 1.5s gentle speech-band tone for testing player/download
        t = np.linspace(0, 1.5, int(sr * 1.5), endpoint=False, dtype=np.float32)
        tone = (0.18 * np.sin(2.0 * np.pi * 240.0 * t) + 0.08 * np.sin(2.0 * np.pi * 480.0 * t)).astype(np.float32)
        raw_pcm = np.clip(tone * 32767.0, -32768, 32767).astype("<i2").tobytes()
        raw_path.write_bytes(raw_pcm)

    raw_wav = isp.pcm16_to_wav(raw_pcm, sample_rate=sr, channels=1)
    enh_wav = isp.enhance_lecture_wav(raw_pcm, sample_rate=sr)
    (ldir / "raw.wav").write_bytes(raw_wav)
    (ldir / "lecture.wav").write_bytes(enh_wav)
    dur_s = round(len(raw_pcm) / max(1, sr * 2), 1)
    row = {
        "id": lid,
        "created_at": started_at,
        "title": title,
        "duration_s": dur_s,
        "sample_rate": sr,
        "bytes": len(enh_wav),
        "meta": {"mic_only": True, "speech_hpf_hz": 90},
    }
    db.insert_lecture(row)
    _invalidate_storage_cache()
    return {"item": row, "lecture": _lecture_public_status()}


@app.get("/api/lectures")
def api_lectures():
    return {"lectures": db.list_lectures()}


class LectureFileKind(str, Enum):
    enhanced = "enhanced"
    raw = "raw"


@app.get("/api/lectures/{lid}/file")
def api_lecture_file(lid: str, kind: LectureFileKind = Query(default=LectureFileKind.enhanced)):
    if not lid.replace("-", "").replace("_", "").isalnum():
        raise HTTPException(400, "Invalid ID")
    fname = "raw.wav" if kind == LectureFileKind.raw else "lecture.wav"
    target = (LECTURES_DIR / lid / fname).resolve()
    if not target.is_file() or LECTURES_DIR.resolve() not in target.parents:
        raise HTTPException(404, "Audio file not available")
    lec = next((x for x in db.list_lectures(limit=500) if x["id"] == lid), None)
    raw_title = str(lec.get("title") or lid) if lec else lid
    slug = re.sub(r"[^A-Za-z0-9._-]+", "_", raw_title).strip("._")[:64] or lid
    suffix = "raw" if kind == LectureFileKind.raw else "voice"
    return FileResponse(
        target,
        media_type="audio/wav",
        headers={"Content-Disposition": f'attachment; filename="{slug}_{suffix}.wav"'},
    )


class LecturePlaySpeakerReq(BaseModel):
    volume: int = 80
    eq_mode: str = "voice_hd"


@app.post("/api/lectures/{lid}/play_speaker")
def api_lecture_play_speaker(lid: str, body: LecturePlaySpeakerReq):
    """Stream any saved Lecture WAV cleanly onto the ESP32-S3 MAX98357 hardware speaker."""
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 via USB-C (or enable Demo Mode) to play on ESP speaker")
    if not lid.replace("-", "").replace("_", "").isalnum():
        raise HTTPException(400, "Invalid ID")
    ldir = (LECTURES_DIR / lid).resolve()
    if not ldir.is_dir() or LECTURES_DIR.resolve() not in ldir.parents:
        raise HTTPException(404, "Lecture not found")
    target = ldir / "lecture.wav"
    if not target.is_file():
        target = ldir / "raw.wav"
    if not target.is_file():
        raise HTTPException(404, "Lecture audio missing")
    lec = next((x for x in db.list_lectures(limit=500) if x["id"] == lid), None)
    title = str(lec.get("title") or lid) if lec else lid
    sr = _active_spk_sr()
    pcm = _decode_audio_to_mono_pcm(file_path=target, target_sr=sr)
    sp = _start_speaker_playback(
        pcm,
        title,
        body.volume,
        body.eq_mode or "voice_hd",
        sr=sr,
        track_id=None,
        artist="Lecture Note · ESP Speaker",
    )
    return {"speaker": sp}


class LectureRenameReq(BaseModel):
    title: str


@app.patch("/api/lectures/{lid}")
def api_rename_lecture(lid: str, body: LectureRenameReq):
    if not lid.replace("-", "").replace("_", "").isalnum():
        raise HTTPException(400, "Invalid ID")
    clean_title = (body.title or "").strip()[:80]
    if not clean_title:
        raise HTTPException(400, "Lecture title cannot be empty")
    updated = db.rename_lecture(lid, clean_title)
    if not updated:
        raise HTTPException(404, "Lecture not found")
    return {"item": updated}


@app.delete("/api/lectures/{lid}")
def api_delete_lecture(lid: str):
    if not lid.replace("-", "").replace("_", "").isalnum():
        raise HTTPException(400, "Invalid ID")
    ldir = (LECTURES_DIR / lid).resolve()
    if ldir.exists() and LECTURES_DIR.resolve() in ldir.parents:
        shutil.rmtree(ldir, ignore_errors=True)
    db.delete_lecture(lid)
    _invalidate_storage_cache()
    return {"deleted": lid}


class HudReq(BaseModel):
    focus_peaking: bool | None = None
    zebra: bool | None = None


@app.post("/api/hud")
def api_hud(body: HudReq):
    with _VIEW_HUD_LOCK:
        if body.focus_peaking is not None:
            _VIEW_HUD["focus_peaking"] = bool(body.focus_peaking)
        if body.zebra is not None:
            _VIEW_HUD["zebra"] = bool(body.zebra)
        out = dict(_VIEW_HUD)
    return {"hud": out}


class SentryReq(BaseModel):
    enabled: bool
    cooldown_s: int = 12
    sensitivity: str | None = None
    zone: str | None = None
    capture_mode: str | None = None
    chime: bool | None = None
    show_boxes: bool | None = None


@app.post("/api/sentry")
def api_sentry(body: SentryReq):
    with _SENTRY_LOCK:
        was_enabled = bool(_SENTRY["enabled"])
        _SENTRY["enabled"] = bool(body.enabled)
        _SENTRY["cooldown_s"] = max(4, min(120, int(body.cooldown_s)))
        if body.sensitivity in ("low", "balanced", "high"):
            _SENTRY["sensitivity"] = body.sensitivity
        if body.zone in isp.SENTRY_ZONES:
            _SENTRY["zone"] = body.zone
        if body.capture_mode in ("photo", "live_photo"):
            _SENTRY["capture_mode"] = body.capture_mode
        if body.chime is not None:
            _SENTRY["chime"] = bool(body.chime)
        if body.show_boxes is not None:
            _SENTRY["show_boxes"] = bool(body.show_boxes)
        _SENTRY_DET.configure(zone=_SENTRY["zone"], sensitivity=_SENTRY["sensitivity"])
        if body.enabled and not was_enabled:
            _SENTRY_DET.reset()
        out = dict(_SENTRY)
    _sync_avstream()
    return {"sentry": out}


@app.post("/api/sentry/clear")
def api_sentry_clear():
    with _SENTRY_LOCK:
        _SENTRY["detections"] = 0
        _SENTRY["events"] = []
        _SENTRY["last_reason"] = ""
        _SENTRY["last_photo_id"] = None
        out = dict(_SENTRY)
    _sync_avstream()
    return {"sentry": out}


class TimelapseStartReq(BaseModel):
    interval_s: float = 4.0
    out_fps: int = 12
    with_audio: bool = True


@app.post("/api/timelapse/start")
def api_timelapse_start(body: TimelapseStartReq):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 or enable Demo Stream before starting Timelapse")
    with _TIMELAPSE_LOCK:
        if _TIMELAPSE["active"]:
            raise HTTPException(409, "Timelapse already recording")
        _TIMELAPSE.update({
            "active": True,
            "compiling": False,
            "with_audio": bool(body.with_audio),
            "interval_s": max(1.5, min(60.0, float(body.interval_s))),
            "out_fps": max(6, min(24, int(body.out_fps))),
            "frames_captured": 0,
            "started_at": time.time(),
            "last_snap_ts": 0.0,
            "frames": [],
            "audio_slices": [],
        })
    _sync_avstream()
    return {"timelapse": _timelapse_public_status()}


@app.post("/api/timelapse/stop")
def api_timelapse_stop():
    with _TIMELAPSE_LOCK:
        if not _TIMELAPSE["active"]:
            raise HTTPException(400, "No active Timelapse session")
        _TIMELAPSE["active"] = False
        _TIMELAPSE["compiling"] = True
        frames = list(_TIMELAPSE["frames"])
        audio_slices = list(_TIMELAPSE["audio_slices"])
        _TIMELAPSE["frames"] = []
        _TIMELAPSE["audio_slices"] = []
        out_fps = int(_TIMELAPSE["out_fps"])
        interval_s = float(_TIMELAPSE["interval_s"])
        want_audio = bool(_TIMELAPSE.get("with_audio", True))

    try:
        if not frames:
            raise HTTPException(400, "No Timelapse frames captured yet")
        with _LIVE_EDIT_LOCK:
            edit = dict(_LIVE_EDIT)
        audio_wav = (
            isp.build_timelapse_audio_bed(audio_slices, out_fps=out_fps, sr=16000)
            if want_audio and audio_slices
            else None
        )
        mp4_bytes, webp_bytes, ew, eh = isp.build_timelapse_mp4(
            frames, edit=edit, fps=out_fps, audio_wav_bytes=audio_wav
        )
        poster_jpg = frames[len(frames) // 2]
        pid = time.strftime("%Y%m%d_%H%M%S_") + uuid.uuid4().hex[:6]
        pdir = _photo_dir(pid)
        pdir.mkdir(parents=True, exist_ok=True)
        (pdir / "orig.jpg").write_bytes(poster_jpg)
        hw_exp = int(CAM.telemetry.get("exp", 0) or 0)
        rendered_bytes, _ = isp.render_jpeg_with_rgb(poster_jpg, edit=edit, hw_exp=hw_exp, fast_snap=True)
        (pdir / "rendered.jpg").write_bytes(rendered_bytes)
        (pdir / "thumb.jpg").write_bytes(isp.make_thumbnail_jpeg(rendered_bytes, max_w=320))
        (pdir / "live.webp").write_bytes(webp_bytes)
        (pdir / "live.mp4").write_bytes(mp4_bytes)
        if audio_wav:
            (pdir / "audio.wav").write_bytes(audio_wav)
        try:
            (pdir / "live.gif").write_bytes(isp.webp_to_looping_gif(webp_bytes))
        except Exception:
            pass
        row = {
            "id": pid,
            "created_at": time.time(),
            "mode": "timelapse",
            "width": ew,
            "height": eh,
            "sensor": str(CAM.telemetry.get("sensor", "OV3660")),
            "has_live": True,
            "has_audio": bool(audio_wav),
            "has_burst": False,
            "burst_count": len(frames),
            "ir_pwm": int(CAM.telemetry.get("ir_pwm", 0)),
            "orig_bytes": len(mp4_bytes),
            "edit": edit,
            "meta": {
                "timelapse_frames": len(frames),
                "interval_s": interval_s,
                "out_fps": out_fps,
                "duration_s": round(len(frames) / float(max(4, out_fps)), 1),
                "rtx_status": "done",
                "render_ms": 0.0,
                "accel": isp.get_accel_info(),
            },
        }
        db.insert_photo(row)
        _invalidate_storage_cache()
        with _TIMELAPSE_LOCK:
            _TIMELAPSE["last_photo_id"] = pid
        return {"item": row, "timelapse": _timelapse_public_status()}
    finally:
        with _TIMELAPSE_LOCK:
            _TIMELAPSE["compiling"] = False
            _TIMELAPSE["frames_captured"] = 0


def _demo_video_collector() -> None:
    """Background synthetic AV stream feeder when recording video in Demo Mode."""
    next_t = time.monotonic()
    while not _VIDEO_STOP.is_set():
        with _VIDEO_LOCK:
            if not _VIDEO["active"] or CAM.connected or not _DEMO_ON:
                break
        now = time.time()
        frm = _make_demo_frame(now)
        _on_video_frame(frm, now)
        pcm = _synth_demo_mic_pcm(0.08, sr=16000)
        _on_audio_stream(pcm, 16000)
        next_t += 0.08
        rem = next_t - time.monotonic()
        if rem > 0:
            time.sleep(rem)


class VideoStartReq(BaseModel):
    with_audio: bool = True
    target_fps: int = 15
    quality: str = "balanced"  # compact | balanced | high
    resolution: str = "vga"    # qvga | vga


@app.post("/api/video/start")
def api_video_start(body: VideoStartReq):
    if not CAM.connected and not _DEMO_ON:
        raise HTTPException(503, "Connect DFR1154 ESP32-S3 or enable Demo Stream before recording Video")
    with _LECTURE_LOCK:
        if _LECTURE["recording"]:
            raise HTTPException(409, "Stop active Lecture Mic recording before starting Video")
    res_mode = "qvga" if str(body.resolution).lower() == "qvga" else "vga"
    qual_mode = body.quality if body.quality in ("compact", "balanced", "high") else "balanced"
    t_fps = max(6, min(24, int(body.target_fps or 15)))
    prev_res = str(CAM.telemetry.get("preview_res") or "vga") if CAM.connected else None
    with _VIDEO_LOCK:
        if _VIDEO["active"]:
            raise HTTPException(409, "Video recording already active")
        _VIDEO.update({
            "active": True,
            "compiling": False,
            "with_audio": bool(body.with_audio),
            "target_fps": t_fps,
            "quality": qual_mode,
            "resolution": res_mode,
            "prev_preview_res": prev_res,
            "started_at": time.time(),
            "frames_captured": 0,
            "fps": 0.0,
            "bytes": 0,
            "sample_rate": 16000,
            "rms_pct": 0.0,
            "peak_pct": 0.0,
            "peak_db": -60.0,
            "frames": [],
            "audio_parts": [],
        })
    _VIDEO_STOP.clear()
    if CAM.connected and prev_res != res_mode:
        CAM.send_cmd(f"PREVIEW {res_mode}")
        time.sleep(0.16)
        with _VIDEO_LOCK:
            _VIDEO["frames"] = []
            _VIDEO["frames_captured"] = 0
    _sync_avstream()
    if not CAM.connected and _DEMO_ON:
        threading.Thread(target=_demo_video_collector, daemon=True, name="charm-demo-video").start()
    return {"video": _video_public_status()}


@app.post("/api/video/stop")
def api_video_stop():
    with _VIDEO_LOCK:
        if not _VIDEO["active"]:
            raise HTTPException(400, "No active Video session")
        _VIDEO["active"] = False
        _VIDEO["compiling"] = True
        ts_frames = list(_VIDEO["frames"])
        aud_parts = list(_VIDEO["audio_parts"])
        sr = int(_VIDEO.get("sample_rate") or 16000)
        want_audio = bool(_VIDEO.get("with_audio", True))
        target_fps = int(_VIDEO.get("target_fps", 15))
        qual_mode = str(_VIDEO.get("quality", "balanced"))
        res_mode = str(_VIDEO.get("resolution", "vga"))
        prev_res = _VIDEO.get("prev_preview_res")
        _VIDEO["frames"] = []
        _VIDEO["audio_parts"] = []

    _VIDEO_STOP.set()
    if CAM.connected and prev_res and prev_res in ("qvga", "vga") and prev_res != res_mode:
        CAM.send_cmd(f"PREVIEW {prev_res}")
    _sync_avstream()

    crf_map = {"compact": 26, "balanced": 20, "high": 16}
    crf_val = crf_map.get(qual_mode, 20)

    try:
        if len(ts_frames) < 2:
            raise HTTPException(400, "Too few video frames captured (record for at least ~1s)")
        with _LIVE_EDIT_LOCK:
            edit = dict(_LIVE_EDIT)
        audio_pcm = b"".join(aud_parts) if (want_audio and aud_parts) else None
        mp4_bytes, webp_bytes, poster_jpg, audio_wav, ew, eh, dur_s = isp.build_video_mp4(
            ts_frames,
            audio_pcm=audio_pcm,
            audio_sr=sr,
            edit=edit,
            target_fps=target_fps,
            crf=crf_val,
        )
        pid = time.strftime("%Y%m%d_%H%M%S_") + uuid.uuid4().hex[:6]
        pdir = _photo_dir(pid)
        pdir.mkdir(parents=True, exist_ok=True)
        (pdir / "orig.jpg").write_bytes(poster_jpg)
        hw_exp = int(CAM.telemetry.get("exp", 0) or 0)
        rendered_bytes, _ = isp.render_jpeg_with_rgb(poster_jpg, edit=edit, hw_exp=hw_exp, fast_snap=True)
        (pdir / "rendered.jpg").write_bytes(rendered_bytes)
        (pdir / "thumb.jpg").write_bytes(isp.make_thumbnail_jpeg(rendered_bytes, max_w=320))
        (pdir / "live.webp").write_bytes(webp_bytes)
        (pdir / "live.mp4").write_bytes(mp4_bytes)
        if audio_wav:
            (pdir / "audio.wav").write_bytes(audio_wav)
        row = {
            "id": pid,
            "created_at": time.time(),
            "mode": "video",
            "width": ew,
            "height": eh,
            "sensor": str(CAM.telemetry.get("sensor", "OV3660")),
            "has_live": True,
            "has_audio": bool(audio_wav),
            "has_burst": False,
            "burst_count": len(ts_frames),
            "ir_pwm": int(CAM.telemetry.get("ir_pwm", 0)),
            "orig_bytes": len(mp4_bytes),
            "edit": edit,
            "meta": {
                "video_frames": len(ts_frames),
                "duration_s": dur_s,
                "target_fps": target_fps,
                "quality": qual_mode,
                "resolution": res_mode,
                "avg_fps": round(len(ts_frames) / max(0.25, dur_s), 1),
                "rtx_status": "done",
                "render_ms": 0.0,
                "accel": isp.get_accel_info(),
            },
        }
        db.insert_photo(row)
        _invalidate_storage_cache()
        with _VIDEO_LOCK:
            _VIDEO["last_photo_id"] = pid
        return {"item": row, "video": _video_public_status()}
    finally:
        with _VIDEO_LOCK:
            _VIDEO["compiling"] = False
            _VIDEO["frames_captured"] = 0
            _VIDEO["fps"] = 0.0
            _VIDEO["bytes"] = 0


class DarkCalReq(BaseModel):
    action: str = "capture"  # capture | clear


@app.post("/api/calibrate/dark")
def api_dark_cal(body: DarkCalReq):
    if body.action == "clear":
        return {"dark_cal": isp.clear_dark_calibration()}
    if CAM.connected:
        frames, _ = CAM.capture_burst(count=3, with_audio=False, timeout=10.0)
        if not frames:
            raise HTTPException(504, "Timed out capturing dark calibration burst from camera")
        status = isp.save_dark_calibration(frames)
        return {"dark_cal": status}
    if _DEMO_ON:
        # Demo synthetic zero/dark frame
        blank = np.zeros((480, 640, 3), dtype=np.uint8)
        ok, enc = __import__("cv2").imencode(".jpg", blank)
        status = isp.save_dark_calibration([enc.tobytes()])
        return {"dark_cal": status}
    raise HTTPException(503, "Plug camera via USB-C and cover lens before dark calibration")


class ToggleBody(BaseModel):
    on: bool


@app.post("/api/demo")
def api_demo(body: ToggleBody):
    global _DEMO_ON
    _DEMO_ON = body.on
    return {"demo": _DEMO_ON}


@app.post("/api/hardware/release")
def api_release(body: ToggleBody):
    CAM.pause(body.on)
    return {"paused": CAM.paused.is_set()}


class CmdBody(BaseModel):
    cmd: str


@app.post("/api/hardware/command")
def api_command(body: CmdBody, request: Request):
    cmd_str = (body.cmd or "").strip()
    is_wificfg = cmd_str.upper().startswith("WIFICFG")
    if is_wificfg and not _is_loopback_request(request):
        raise HTTPException(403, "WIFICFG is restricted to local USB host requests")
    ok = CAM.send_cmd(cmd_str)
    if not ok:
        raise HTTPException(503, "Camera not connected over USB")
    safe_cmd = "WIFICFG [redacted]" if is_wificfg else cmd_str
    return {"ok": True, "cmd": safe_cmd}


@app.post("/api/live-edit")
def api_live_edit(edit: dict[str, Any]):
    global _LIVE_EDIT
    with _LIVE_EDIT_LOCK:
        _LIVE_EDIT = isp.merge_edit(edit)
        cur = dict(_LIVE_EDIT)
    return {"live_edit": cur}


@app.get("/api/stream")
def api_stream(
    raw: bool = Query(default=False),
    w: int = Query(default=640, ge=160, le=800),
    q: int = Query(default=82, ge=45, le=96),
    fps: float = Query(default=30.0, ge=2.0, le=30.0),
):
    """Shared-cache adaptive multipart MJPEG live viewfinder (supports mobile ?w=480&q=74&fps=12)."""

    def gen():
        global _STREAM_VIEWERS
        with _STREAM_VIEWERS_LOCK:
            _STREAM_VIEWERS += 1
        _sync_avstream()
        min_dt = 1.0 / max(2.0, min(30.0, float(fps)))
        last_emit = 0.0
        try:
            last_ts = 0.0
            while True:
                frame_bytes: bytes | None = None
                frame_stamp: float = 0.0
                if CAM.connected:
                    with CAM.frame_cond:
                        if CAM.latest_preview_ts <= last_ts:
                            CAM.frame_cond.wait(timeout=0.35)
                        if CAM.latest_preview and CAM.latest_preview_ts > last_ts:
                            frame_bytes = CAM.latest_preview
                            frame_stamp = CAM.latest_preview_ts
                            last_ts = frame_stamp
                elif _DEMO_ON:
                    frame_stamp = time.time()
                    frame_bytes = _make_demo_frame(frame_stamp)
                    time.sleep(0.08)
                else:
                    time.sleep(0.25)

                if not frame_bytes:
                    continue

                now_emit = time.monotonic()
                if last_emit > 0.0 and (now_emit - last_emit) < min_dt:
                    continue
                last_emit = now_emit

                if not raw:
                    with _LIVE_EDIT_LOCK:
                        cur_edit = dict(_LIVE_EDIT)
                    with _VIEW_HUD_LOCK:
                        fp = bool(_VIEW_HUD["focus_peaking"])
                        zb = bool(_VIEW_HUD["zebra"])
                    hw_exp = int(CAM.telemetry.get("exp", 0) or 0)
                    heat_boxes: list[tuple[float, float, float, float]] | None = None
                    if cur_edit.get("preset") == "flir_thermal":
                        with _SENTRY_LOCK:
                            s_fb = list(_SENTRY.get("face_boxes") or [])
                            s_mb = list(_SENTRY.get("motion_boxes") or [])
                        hb_list: list[tuple[float, float, float, float]] = []
                        for bx in s_fb + s_mb:
                            if isinstance(bx, (list, tuple)) and len(bx) == 4:
                                hb_list.append((float(bx[0]), float(bx[1]), float(bx[2]), float(bx[3])))
                        heat_boxes = hb_list or None
                    cache_key = (
                        frame_stamp if CAM.connected else None,
                        w,
                        q,
                        cur_edit.get("preset"),
                        cur_edit.get("exposure"),
                        cur_edit.get("contrast"),
                        cur_edit.get("highlights"),
                        cur_edit.get("shadows"),
                        cur_edit.get("warmth"),
                        cur_edit.get("saturation"),
                        cur_edit.get("vignette"),
                        cur_edit.get("undistort"),
                        cur_edit.get("rotate"),
                        cur_edit.get("aspect"),
                        cur_edit.get("ir_fix"),
                        cur_edit.get("date_stamp"),
                        fp,
                        zb,
                        hw_exp,
                        tuple(heat_boxes) if heat_boxes else None,
                    )
                    cached = None
                    if cache_key[0] is not None:
                        with _STREAM_CACHE_LOCK:
                            if _STREAM_CACHE["key"] == cache_key and _STREAM_CACHE["jpg"] is not None:
                                cached = _STREAM_CACHE["jpg"]
                    if cached is not None:
                        frame_bytes = cached
                    else:
                        try:
                            graded = isp.render_jpeg(
                                frame_bytes,
                                edit=cur_edit,
                                preview_max_w=w,
                                preview_quality=q,
                                hw_exp=hw_exp,
                                focus_peaking=fp,
                                zebra=zb,
                                heat_boxes=heat_boxes,
                            )
                            if cache_key[0] is not None:
                                with _STREAM_CACHE_LOCK:
                                    _STREAM_CACHE["key"] = cache_key
                                    _STREAM_CACHE["jpg"] = graded
                            frame_bytes = graded
                        except Exception:
                            pass

                yield b"--frame\r\nContent-Type: image/jpeg\r\nContent-Length: " + str(len(frame_bytes)).encode() + b"\r\n\r\n" + frame_bytes + b"\r\n"
        finally:
            with _STREAM_VIEWERS_LOCK:
                _STREAM_VIEWERS = max(0, _STREAM_VIEWERS - 1)
            _sync_avstream()

    return StreamingResponse(gen(), media_type="multipart/x-mixed-replace; boundary=frame")


class CaptureReq(BaseModel):
    mode: str = "photo"  # photo | raw_yuv | burst_hdr | bracket_hdr | live_photo
    burst_count: int = 5
    with_audio: bool = True
    save_flash: bool = False
    instant: bool = True
    edit: dict[str, Any] | None = None


@app.post("/api/capture")
def api_capture(req: CaptureReq):
    with _LIVE_EDIT_LOCK:
        edit = isp.merge_edit(req.edit or _LIVE_EDIT)

    # Demo path when no physical camera plugged in
    if not CAM.connected:
        if not _DEMO_ON:
            raise HTTPException(503, "Camera not connected over USB (enable Demo Mode or plug USB-C)")
        t0 = time.time()
        demo_frames = [_make_demo_frame(t0 - 0.8 + i * 0.09) for i in range(18)]
        hero = demo_frames[len(demo_frames) // 2]
        if req.mode == "raw_yuv":
            bgr = cv2.imdecode(np.frombuffer(hero, dtype=np.uint8), cv2.IMREAD_COLOR)
            ycc = cv2.cvtColor(bgr, cv2.COLOR_BGR2YCrCb)
            h0, w0, _ = ycc.shape
            yuyv = np.empty((h0, w0, 2), dtype=np.uint8)
            yuyv[:, :, 0] = ycc[:, :, 0]
            yuyv[:, 0::2, 1] = ycc[:, 0::2, 2]
            yuyv[:, 1::2, 1] = ycc[:, 0::2, 1]
            hero = isp.decode_raw_yuv422(yuyv.tobytes(), w0, h0)
        elif req.mode == "bracket_hdr":
            base = cv2.imdecode(np.frombuffer(hero, dtype=np.uint8), cv2.IMREAD_COLOR).astype(np.float32)
            br_jpegs = []
            for mult in (0.48, 1.0, 1.65):
                _, enc = cv2.imencode(".jpg", np.clip(base * mult, 0, 255).astype(np.uint8), [int(cv2.IMWRITE_JPEG_QUALITY), 92])
                br_jpegs.append(enc.tobytes())
            merged, bmeta = isp.merge_exposure_bracket(br_jpegs)
            return _persist_capture(merged, "bracket_hdr", edit, burst_meta=bmeta, instant=req.instant)
        demo_aud = _synth_demo_mic_pcm(duration_s=1.4, sr=16000) if (req.mode == "live_photo" and req.with_audio) else None
        return _persist_capture(
            hero,
            req.mode,
            edit,
            live_frames=demo_frames if req.mode == "live_photo" else None,
            audio_pcm=demo_aud,
            instant=req.instant,
        )

    t_click = time.time()
    pre_ring = CAM.get_ring_snapshot(since_ts=t_click - 1.6)

    if req.mode == "raw_yuv":
        raw_res = CAM.capture_raw_yuv(timeout=14.0)
        if not raw_res:
            raise HTTPException(504, "Timed out waiting for uncompressed YUV422 frame from ESP32-S3")
        rw_src, rh_src, raw_buf = raw_res
        hero_jpg = isp.decode_raw_yuv422(raw_buf, rw_src, rh_src)
        return _persist_capture(hero_jpg, "raw_yuv", edit, burst_meta={"raw_yuv422": f"{rw_src}x{rh_src}"}, instant=req.instant)

    if req.mode == "bracket_hdr":
        frames = CAM.capture_bracket(timeout=16.0)
        if not frames:
            raise HTTPException(504, "Timed out waiting for -2/0/+2 EV bracket frames from ESP32-S3")
        merged, bmeta = isp.merge_exposure_bracket(frames)
        return _persist_capture(merged, "bracket_hdr", edit, burst_meta=bmeta, instant=req.instant)

    if req.mode == "burst_hdr":
        frames, audio_pcm = CAM.capture_burst(count=max(2, min(8, req.burst_count)), with_audio=False)
        if not frames:
            raise HTTPException(504, "Timed out waiting for burst frames from ESP32-S3")
        merged, bmeta = isp.merge_burst_frames(frames)
        return _persist_capture(merged, "burst_hdr", edit, burst_meta=bmeta, instant=req.instant)

    if req.mode == "live_photo":
        # Grab high-res hero, then wait 1.05s to collect post-moment frames + continuous synced pre/post audio
        hero = CAM.capture_hero(save_flash=req.save_flash)
        if not hero:
            raise HTTPException(504, "Timed out waiting for hero snapshot from ESP32-S3")
        time.sleep(1.05)
        audio_pcm = None
        if req.with_audio:
            ring_pcm, ring_sr = CAM.get_audio_window(t_click - 1.05, time.time())
            if len(ring_pcm) >= 6400:
                audio_pcm = ring_pcm
                CAM._audio_rate = ring_sr
            else:
                CAM._audio_bytes = None
                CAM._audio_event.clear()
                CAM.send_cmd("AUDIO")
                CAM._audio_event.wait(2.2)
                audio_pcm = CAM._audio_bytes
        post_ring = CAM.get_ring_snapshot(since_ts=t_click + 0.05)
        live_frames = pre_ring[-14:] + [hero] + post_ring[:14]
        return _persist_capture(hero, "live_photo", edit, live_frames=live_frames, audio_pcm=audio_pcm, instant=req.instant)

    # Standard single shot (generous low-light timeout + single retry + live preview fallback so shutter never gets stuck)
    hero = CAM.capture_hero(save_flash=req.save_flash, timeout=11.0)
    if not hero:
        hero = CAM.capture_hero(save_flash=req.save_flash, timeout=8.0)
    if not hero and CAM.latest_preview and (time.time() - CAM.latest_preview_ts) < 10.0:
        hero = CAM.latest_preview
    if not hero:
        raise HTTPException(504, "Camera busy — tap Re-Init Camera or try again")
    return _persist_capture(hero, "photo", edit, instant=req.instant)


@app.get("/api/photos")
def api_list_photos():
    return {"photos": db.list_photos()}


@app.get("/api/photos/{pid}")
def api_get_photo(pid: str):
    row = db.get_photo(pid)
    if not row:
        raise HTTPException(404, "Photo not found")
    return row


class PhotoFileKind(str, Enum):
    rendered = "rendered"
    orig = "orig"
    thumb = "thumb"
    raw_aligned = "raw_aligned"
    live = "live"
    live_gif = "live_gif"
    live_mp4 = "live_mp4"
    audio = "audio"


@app.get("/api/photos/{pid}/file")
def api_get_photo_file(
    pid: str,
    kind: PhotoFileKind = Query(default=PhotoFileKind.rendered),
    undistort: float | None = Query(default=None),
    rotate: int | None = Query(default=None),
    aspect: str | None = Query(default=None),
):
    pdir = _photo_dir(pid)
    if kind == PhotoFileKind.raw_aligned:
        orig_p = (pdir / "orig.jpg").resolve()
        if not orig_p.is_file() or CAPTURES_DIR.resolve() not in orig_p.parents:
            raise HTTPException(404, "Original image not available")
        row = db.get_photo(pid)
        edit = dict(row.get("edit", {}) if row else {})
        if undistort is not None:
            edit["undistort"] = undistort
        if rotate is not None:
            edit["rotate"] = rotate
        if aspect is not None:
            edit["aspect"] = aspect
        aligned = isp.make_raw_aligned_jpeg(orig_p.read_bytes(), edit=edit)
        return Response(content=aligned, media_type="image/jpeg", headers={"Cache-Control": "no-store"})

    if kind == PhotoFileKind.thumb:
        t_path = (pdir / "thumb.jpg").resolve()
        if not t_path.is_file():
            src = (pdir / "rendered.jpg").resolve()
            if not src.is_file():
                src = (pdir / "orig.jpg").resolve()
            if src.is_file() and CAPTURES_DIR.resolve() in src.parents:
                t_bytes = isp.make_thumbnail_jpeg(src.read_bytes(), max_w=320)
                _atomic_write(t_path, t_bytes)
        if not t_path.is_file() or CAPTURES_DIR.resolve() not in t_path.parents:
            raise HTTPException(404, "Thumbnail not available")
        return FileResponse(t_path, media_type="image/jpeg")

    mapping = {
        PhotoFileKind.rendered: ("rendered.jpg", "image/jpeg"),
        PhotoFileKind.orig: ("orig.jpg", "image/jpeg"),
        PhotoFileKind.live: ("live.webp", "image/webp"),
        PhotoFileKind.live_gif: ("live.gif", "image/gif"),
        PhotoFileKind.live_mp4: ("live.mp4", "video/mp4"),
        PhotoFileKind.audio: ("audio.wav", "audio/wav"),
    }
    fname, mime = mapping[kind]
    target = (pdir / fname).resolve()
    if kind in (PhotoFileKind.live_gif, PhotoFileKind.live_mp4) and not target.is_file():
        ensured = _ensure_live_derivative(pdir, kind.value)
        if ensured is not None:
            target = ensured
    if not target.is_file() or CAPTURES_DIR.resolve() not in target.parents:
        raise HTTPException(404, "File not available")
    return FileResponse(target, media_type=mime)


class DarkroomPreviewReq(BaseModel):
    edit: dict[str, Any] = {}
    revision: int = 0


@app.post("/api/photos/{pid}/preview")
def api_preview_photo(pid: str, body: DarkroomPreviewReq):
    """Sub-30ms Stage B float32 Darkroom live preview with matching spatial/tonal parity."""
    row = db.get_photo(pid)
    if not row:
        raise HTTPException(404, "Photo not found")
    pdir = _photo_dir(pid)
    orig_p = (pdir / "orig.jpg").resolve()
    if not orig_p.is_file() or CAPTURES_DIR.resolve() not in orig_p.parents:
        raise HTTPException(404, "Original image missing")

    cfg = isp.merge_edit(body.edit)
    hw_exp = int(row.get("meta", {}).get("hw_exp", 0) or 0)
    clean_p = (pdir / "master_clean.jpg").resolve()
    clean_meta_p = (pdir / "master_clean.meta.json").resolve()
    clean_bytes: bytes | None = None
    cache_tag = f"orig:{orig_p.stat().st_mtime_ns}"
    if clean_p.is_file() and clean_meta_p.is_file():
        try:
            cmeta = json.loads(clean_meta_p.read_text(encoding="utf-8"))
            if bool(cmeta.get("ir_fix", True)) == bool(cfg.get("ir_fix", True)):
                clean_bytes = clean_p.read_bytes()
                cache_tag = f"clean:{clean_p.stat().st_mtime_ns}"
        except Exception:
            clean_bytes = None

    jpg = isp.render_darkroom_preview_jpeg(
        pid=pid,
        cache_tag=cache_tag,
        raw_orig_bytes=orig_p.read_bytes(),
        master_clean_bytes=clean_bytes,
        edit=cfg,
        hw_exp=hw_exp,
        max_edge=720,
    )
    return Response(
        content=jpg,
        media_type="image/jpeg",
        headers={
            "Cache-Control": "no-store",
            "X-Charm-Revision": str(int(body.revision)),
        },
    )


@app.get("/api/histogram")
def api_histogram(photo_id: str | None = Query(default=None)):
    """Return 32-bin RGB/Luminance histogram + clipping/sharpness + ISO/EV (cached per frame stamp)."""
    raw_bytes: bytes | None = None
    frame_key: Any = None
    with _LIVE_EDIT_LOCK:
        cur_edit = dict(_LIVE_EDIT)
    rot_deg = int(cur_edit.get("rotate", 0) or 0)
    aspect = str(cur_edit.get("aspect", "4:3") or "4:3")
    focus_mode = bool(cur_edit.get("focus_mode", False))
    agc_raw = int(CAM.telemetry.get("agc_raw", -1) or -1)
    agc_gain = int(CAM.telemetry.get("agc_gain", 0) or 0)

    if photo_id:
        pdir = _photo_dir(photo_id)
        rp = (pdir / "rendered.jpg").resolve()
        if rp.is_file() and CAPTURES_DIR.resolve() in rp.parents:
            frame_key = ("photo", photo_id, rp.stat().st_mtime_ns, rot_deg, aspect)
            with _HIST_CACHE_LOCK:
                if _HIST_CACHE["key"] == frame_key and _HIST_CACHE["data"] is not None:
                    return _HIST_CACHE["data"]
            raw_bytes = rp.read_bytes()
    elif CAM.connected and CAM.latest_preview:
        with CAM.lock:
            raw_bytes = CAM.latest_preview
            stamp = CAM.latest_preview_ts
        frame_key = ("live", stamp, focus_mode, rot_deg, aspect, agc_raw, agc_gain)
        with _HIST_CACHE_LOCK:
            if _HIST_CACHE["key"] == frame_key and _HIST_CACHE["data"] is not None:
                return _HIST_CACHE["data"]
    elif _DEMO_ON:
        raw_bytes = _make_demo_frame(time.time())

    if not raw_bytes:
        return {
            "bins_r": [0.0] * 32,
            "bins_g": [0.0] * 32,
            "bins_b": [0.0] * 32,
            "bins_l": [0.0] * 32,
            "mean_luma": 0.0,
            "clip_hi_pct": 0.0,
            "clip_lo_pct": 0.0,
            "sharpness": 0.0,
            "focus_box": None,
            "iso_est": None,
            "scene_label": "Offline",
        }
    hist = isp.compute_histogram(raw_bytes)
    focus_box = None
    if not photo_id and focus_mode:
        try:
            focus_box = isp.detect_focus_overlay(raw_bytes, rotate_deg=rot_deg, aspect=aspect)
        except Exception:
            focus_box = None
    hist["focus_box"] = focus_box

    if agc_raw >= 16:
        iso_est = int(round(100.0 * (agc_raw / 16.0)))
    elif agc_gain > 0:
        iso_est = int(round(100.0 * (2.0 ** min(6.0, agc_gain * 0.25))))
    else:
        iso_est = 100
    ml = float(hist.get("mean_luma", 120.0))
    hist["iso_est"] = iso_est
    hist["scene_label"] = "Bright / Window" if ml > 165 else ("Balanced" if ml > 85 else "Low Light")
    if frame_key is not None:
        with _HIST_CACHE_LOCK:
            _HIST_CACHE["key"] = frame_key
            _HIST_CACHE["data"] = hist
    return hist


@app.get("/api/photos/{pid}/previews")
def api_photo_filter_previews(pid: str):
    """Render compact 150px base64 contact-strip thumbnails of ALL 10 filters in <150ms."""
    pdir = _photo_dir(pid)
    orig_path = pdir / "orig.jpg"
    row = db.get_photo(pid)
    if not orig_path.is_file() or not row:
        raise HTTPException(404, "Original image missing")
    raw_orig = orig_path.read_bytes()
    base_edit = isp.merge_edit(row.get("edit"))
    hw_exp = int(row.get("meta", {}).get("hw_exp", 0) or 0)
    previews: dict[str, str] = {}
    for k, p in isp.PRESETS.items():
        ed = {
            **base_edit,
            **{pk: p[pk] for pk in p if pk not in ("label", "desc")},
            "preset": k,
            "date_stamp": False,
            "frame_style": "none",
        }
        try:
            jpg = isp.render_jpeg(raw_orig, edit=ed, preview_max_w=160, hw_exp=hw_exp)
            previews[k] = "data:image/jpeg;base64," + base64.b64encode(jpg).decode("ascii")
        except Exception:
            continue
    return {"previews": previews}


@app.get("/api/export/zip")
def api_export_zip():
    """Bundle all captured gallery originals, RTX renders, Live WebP/GIF/MP4 clips, and audio WAVs into a ZIP archive."""
    rows = db.list_photos(limit=500)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for r in rows:
            pid = r["id"]
            pdir = _photo_dir(pid)
            for fname, arc_dir in [
                ("rendered.jpg", "rendered"),
                ("orig.jpg", "raw"),
                ("live.webp", "live_webp"),
                ("live.gif", "live_gif"),
                ("live.mp4", "live_mp4"),
                ("audio.wav", "audio"),
            ]:
                fpath = pdir / fname
                if fpath.is_file():
                    suffix = fname.split(".")[-1]
                    zf.write(fpath, f"{arc_dir}/{pid}.{suffix}")
    return Response(
        content=buf.getvalue(),
        media_type="application/zip",
        headers={"Content-Disposition": "attachment; filename=CHARM-S3_Gallery_Export.zip"},
    )


@app.post("/api/photos/{pid}/edit")
def api_edit_photo(pid: str, edit: dict[str, Any]):
    row = db.get_photo(pid)
    if not row:
        raise HTTPException(404, "Photo not found")
    pdir = _photo_dir(pid)
    orig_path = pdir / "orig.jpg"
    if not orig_path.is_file():
        raise HTTPException(404, "Original image missing")

    raw_orig = orig_path.read_bytes()
    merged_edit = isp.merge_edit(edit)
    hw_exp = int(row.get("meta", {}).get("hw_exp", 0) or 0)
    ir_fix = bool(merged_edit.get("ir_fix", True))
    ai_q = isp._resolve_ai_quality(merged_edit, allow_ultra=True)

    clean_p = pdir / "master_clean.jpg"
    clean_meta_p = pdir / "master_clean.meta.json"
    master_clean_bytes: bytes | None = None
    if ai_q in ("balanced", "ultra"):
        need_clean = True
        if clean_p.is_file() and clean_meta_p.is_file():
            try:
                cm = json.loads(clean_meta_p.read_text(encoding="utf-8"))
                if bool(cm.get("ir_fix", True)) == ir_fix and int(cm.get("hw_exp", 0)) == hw_exp:
                    master_clean_bytes = clean_p.read_bytes()
                    need_clean = False
            except Exception:
                pass
        if need_clean:
            master_clean_bytes, _, _ = isp.build_stage_a_master_bytes(
                raw_orig, hw_exp=hw_exp, ir_fix=ir_fix, use_dncnn=True
            )
            _atomic_write(clean_p, master_clean_bytes)
            _atomic_write(
                clean_meta_p,
                json.dumps({"ir_fix": ir_fix, "hw_exp": hw_exp, "ai_quality": "balanced"}).encode(),
            )

    t0 = time.perf_counter()
    rendered, ren_rgb = isp.render_jpeg_with_rgb(
        raw_orig,
        edit=merged_edit,
        hw_exp=hw_exp,
        fast_snap=False,
        master_clean_bytes=master_clean_bytes,
        allow_ultra=(ai_q == "ultra"),
    )
    render_ms = (time.perf_counter() - t0) * 1000.0
    _atomic_write(pdir / "rendered.jpg", rendered)
    _atomic_write(pdir / "thumb.jpg", isp.make_thumbnail_jpeg(rendered, max_w=320))
    rh, rw, _ = ren_rgb.shape
    try:
        metrics = isp.compute_image_metrics(rendered, raw_orig, render_ms, pre_rgb_u8=ren_rgb)
    except Exception:
        metrics = {"render_ms": round(render_ms, 1)}
    meta_out = {**row.get("meta", {}), **metrics, "rtx_status": "succeeded", "rtx_error": "", "ai_quality": ai_q}
    db.update_edit(pid, merged_edit, width=rw, height=rh, meta=meta_out)
    return db.get_photo(pid)


@app.delete("/api/photos/{pid}")
def api_delete_photo(pid: str):
    pdir = _photo_dir(pid)
    if pdir.exists():
        shutil.rmtree(pdir, ignore_errors=True)
    db.delete_photo(pid)
    _invalidate_storage_cache()
    return {"deleted": pid}


# Serve built React frontend
if (FRONTEND_DIST / "assets").exists():
    app.mount("/assets", StaticFiles(directory=FRONTEND_DIST / "assets"), name="assets")


@app.get("/{path:path}", include_in_schema=False)
def spa(path: str):
    if path.startswith(("api/", "ws/")) or path in ("api", "ws"):
        return JSONResponse({"detail": "Not found"}, 404)
    root = FRONTEND_DIST.resolve()
    if path:
        f = (FRONTEND_DIST / path).resolve()
        if f.is_file() and root in f.parents:
            return FileResponse(f)
    idx = FRONTEND_DIST / "index.html"
    if idx.is_file():
        return FileResponse(idx, headers={"Cache-Control": "no-store, must-revalidate"})
    return JSONResponse({"message": "Frontend not built yet. Run START_CHARM_CAM.bat or npm run build."}, 404)
