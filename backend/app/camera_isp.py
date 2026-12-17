"""Computational photography & vintage film ISP engine for CHARM-S3 v1.4."""
from __future__ import annotations

import datetime as _dt
import gc
import io
import struct
import threading
import time
import zlib
from collections import OrderedDict
from functools import lru_cache
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageSequence

DEFAULT_EDIT: dict[str, Any] = {
    "preset": "pixel_hdr",
    "exposure": 0,         # -100..100
    "contrast": 8,         # -100..100
    "highlights": -16,     # -100..100
    "shadows": 16,         # -100..100
    "warmth": 3,           # -100..100
    "saturation": 8,       # -100..100
    "vignette": 10,        # 0..100
    "grain": 6,            # 0..100
    "sharpness": 28,       # 0..100
    "undistort": 45,       # 0..100 (straightens 160-deg DFR1154 lens curvature)
    "rotate": 0,           # 0 | 90 | 180 | 270
    "aspect": "4:3",       # 4:3 | 16:9 | 1:1 | 3:4 | 9:16
    "focus_mode": False,   # Subject Focus Portrait Bokeh
    "ir_fix": True,        # AWB + 940nm magenta highlight clamping
    "rtx_ai": True,        # NVIDIA DirectML restoration enabled
    "ai_quality": "balanced",  # fast (CPU) | balanced (DirectML DnCNN) | ultra (Manual 2x RealESR)
    "super_res": False,    # Demoted out of automatic capture; triggered explicitly via Ultra 2x button
    "date_stamp": False,
    "frame_style": "none", # none | polaroid | film35
}

PRESETS: dict[str, dict[str, Any]] = {
    "natural": {
        "label": "Natural True",
        "desc": "Calibrated neutral colorimetry, crisp whites & true lens geometry",
        "exposure": 0, "contrast": 2, "highlights": -10, "shadows": 6,
        "warmth": 0, "saturation": 2, "vignette": 0, "grain": 0,
        "sharpness": 20, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "pixel_hdr": {
        "label": "Pixel HDR+",
        "desc": "Dual-tone shadow lift, backlit highlight recovery & LAB clarity",
        "exposure": 0, "contrast": 8, "highlights": -16, "shadows": 16,
        "warmth": 3, "saturation": 8, "vignette": 10, "grain": 6,
        "sharpness": 28, "undistort": 45, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "kodak_94": {
        "label": "Kodak Gold '94",
        "desc": "Warm golden roll-off, lifted matte toe, specular halation & date stamp",
        "exposure": 2, "contrast": 6, "highlights": -14, "shadows": 12,
        "warmth": 15, "saturation": 12, "vignette": 26, "grain": 20,
        "sharpness": 18, "ir_fix": True, "frame_style": "none", "date_stamp": True,
    },
    "ccd_2002": {
        "label": "2002 CCD Cam",
        "desc": "Crisp early-2000s Sony/Canon CCD cyan clarity, punch & stamp",
        "exposure": 2, "contrast": 16, "highlights": -4, "shadows": -2,
        "warmth": -8, "saturation": 16, "vignette": 16, "grain": 14,
        "sharpness": 34, "ir_fix": True, "frame_style": "none", "date_stamp": True,
    },
    "ir_noir": {
        "label": "940nm IR Noir",
        "desc": "Selenium silver-halide infrared monochrome with 35mm sprocket border",
        "exposure": 4, "contrast": 28, "highlights": -12, "shadows": 10,
        "warmth": 0, "saturation": -100, "vignette": 28, "grain": 22,
        "sharpness": 26, "ir_fix": False, "frame_style": "film35", "date_stamp": False,
    },
    "polaroid_fade": {
        "label": "Polaroid Instant",
        "desc": "Balanced teal charcoal blacks, creamy pastel highs & instant frame",
        "exposure": 2, "contrast": 0, "highlights": -18, "shadows": 14,
        "warmth": 12, "saturation": -8, "vignette": 20, "grain": 16,
        "sharpness": 14, "ir_fix": True, "frame_style": "polaroid", "date_stamp": False,
    },
    "cyber_teal": {
        "label": "CineStill 800T",
        "desc": "Tungsten cyan-teal shadows, localized specular red halation & cinema punch",
        "exposure": 0, "contrast": 14, "highlights": -14, "shadows": 12,
        "warmth": -6, "saturation": 14, "vignette": 24, "grain": 14,
        "sharpness": 28, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "velvia_50": {
        "label": "Fuji Velvia '50",
        "desc": "Vivid slide-film emerald greens, deep ruby reds & crisp transparency pop",
        "exposure": 0, "contrast": 18, "highlights": -12, "shadows": 4,
        "warmth": 4, "saturation": 28, "vignette": 18, "grain": 10,
        "sharpness": 30, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "trix_400": {
        "label": "Tri-X 400 B&W",
        "desc": "Classic panchromatic silver B&W with deep charcoal blacks & organic grain",
        "exposure": 0, "contrast": 24, "highlights": -10, "shadows": 8,
        "warmth": 0, "saturation": -100, "vignette": 24, "grain": 24,
        "sharpness": 34, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "doc_scan": {
        "label": "Doc / Board Scan",
        "desc": "Flattens lighting glare & sharpens ink/handwriting on notes or boards",
        "exposure": 4, "contrast": 22, "highlights": -8, "shadows": 24,
        "warmth": 0, "saturation": -25, "vignette": 0, "grain": 0,
        "sharpness": 40, "undistort": 55, "ir_fix": True, "frame_style": "none", "date_stamp": False,
    },
    "nvg_p43": {
        "label": "Military NVG P43",
        "desc": "Gen-3 green phosphor starlight night vision with local CLAHE boost & 940nm IR pass",
        "exposure": 14, "contrast": 18, "highlights": -10, "shadows": 42,
        "warmth": 0, "saturation": 0, "vignette": 34, "grain": 16,
        "sharpness": 28, "ir_fix": False, "frame_style": "none", "date_stamp": False,
    },
    "wildlife_ir": {
        "label": "Wildlife White-IR",
        "desc": "P45 silver-white phosphor trailcam night mode for crisp low-light detail",
        "exposure": 14, "contrast": 22, "highlights": -8, "shadows": 44,
        "warmth": 0, "saturation": -100, "vignette": 22, "grain": 14,
        "sharpness": 32, "ir_fix": False, "frame_style": "none", "date_stamp": True,
    },
    "flir_thermal": {
        "label": "Thermal Ironbow AI",
        "desc": "Simulated FLIR MSX false-color thermal map fusing scene structure + AI person heat",
        "exposure": 4, "contrast": 14, "highlights": -8, "shadows": 28,
        "warmth": 0, "saturation": 0, "vignette": 10, "grain": 0,
        "sharpness": 26, "ir_fix": False, "frame_style": "none", "date_stamp": False,
    },
}


def merge_edit(user_edit: dict[str, Any] | None) -> dict[str, Any]:
    out = dict(DEFAULT_EDIT)
    if user_edit:
        for k, v in user_edit.items():
            if k in out:
                out[k] = v
    return out


@lru_cache(maxsize=24)
def _undistort_maps_f32(h: int, w: int, strength_pct: int) -> tuple[np.ndarray, np.ndarray]:
    """Equidistant/Panini fisheye rectification calibrated for 160-deg DFR1154 lens."""
    s = max(0.0, min(1.0, strength_pct / 100.0))
    theta_edge = 0.05 + 0.95 * s
    tan_edge = float(np.tan(theta_edge))
    zoom = 1.0 / (1.0 + 0.14 * s)
    cx, cy = (w - 1) * 0.5, (h - 1) * 0.5
    norm_r = float(np.hypot(cx, cy))

    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    dx = (xx - cx) * zoom / norm_r
    dy = (yy - cy) * zoom / norm_r
    r_u = np.hypot(dx, dy)
    r_safe = np.maximum(r_u, 1e-6)
    scale_rect = np.arctan(r_safe * tan_edge) / (r_safe * theta_edge)
    scale = (1.0 - 0.18 * s) * scale_rect + (0.18 * s) * np.power(np.maximum(scale_rect, 1e-4), 0.78)
    map_x = np.clip(cx + dx * norm_r * scale, 0.0, w - 1.001).astype(np.float32)
    map_y = np.clip(cy + dy * norm_r * scale, 0.0, h - 1.001).astype(np.float32)
    return map_x, map_y


@lru_cache(maxsize=24)
def _undistort_grid(h: int, w: int, strength_pct: int) -> tuple[np.ndarray, np.ndarray]:
    """Fixed-point CV_16SC2 fisheye inverse sampling maps for fast live viewfinder."""
    map_x, map_y = _undistort_maps_f32(h, w, strength_pct)
    return cv2.convertMaps(map_x, map_y, cv2.CV_16SC2)


def undistort_rgb(arr: np.ndarray, strength_pct: float, high_quality: bool = True) -> np.ndarray:
    s = int(round(max(0.0, min(100.0, float(strength_pct)))))
    if s < 3:
        return arr
    h, w, _ = arr.shape
    if high_quality:
        map_x, map_y = _undistort_maps_f32(h, w, s)
        out = cv2.remap(arr, map_x, map_y, interpolation=cv2.INTER_LANCZOS4, borderMode=cv2.BORDER_REPLICATE)
        return np.clip(out, 0.0, 1.0) if arr.dtype != np.uint8 else out
    map1, map2 = _undistort_grid(h, w, s)
    return cv2.remap(arr, map1, map2, interpolation=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)


@lru_cache(maxsize=32)
def _vignette_mask(h: int, w: int, pct_step: int) -> np.ndarray:
    """Cached float32 radial vignette falloff mask (eliminates per-frame float64 ogrid math)."""
    strength = pct_step / 100.0
    yy, xx = np.ogrid[0:h, 0:w]
    nx = (xx.astype(np.float32) - w * 0.5) / max(1.0, w * 0.5)
    ny = (yy.astype(np.float32) - h * 0.5) / max(1.0, h * 0.5)
    r2 = (nx * nx + ny * ny).astype(np.float32)
    mask = np.clip(1.0 - 0.52 * strength * np.power(r2, 1.15), 0.14, 1.0).astype(np.float32)
    return mask[:, :, None]


def _apply_vignette(arr: np.ndarray, strength: float) -> np.ndarray:
    pct = int(round(max(0.0, min(1.0, float(strength))) * 50.0) * 2)  # quantize 2% for high cache hit
    if pct <= 1:
        return arr
    h, w, _ = arr.shape
    mask = _vignette_mask(h, w, pct)
    if arr.dtype == np.uint8:
        return np.clip(arr.astype(np.float32) * mask, 0.0, 255.0).astype(np.uint8)
    np.multiply(arr, mask, out=arr)
    return arr


@lru_cache(maxsize=8)
def _grain_unit_map(h: int, w: int, seed: int, sigma_step: int) -> np.ndarray:
    rng = np.random.default_rng(seed)
    noise = rng.normal(0.0, 1.0, size=(h, w)).astype(np.float32)
    sig = max(0.35, sigma_step / 100.0)
    return cv2.GaussianBlur(noise, (3, 3), sig)[:, :, None]


def _destripe_plane(plane: np.ndarray, max_amp: float = 0.045, k_v: int = 11, col_step: int = 2) -> np.ndarray:
    """Strict 3-zone consensus 1D row-median de-striping in raw sensor coordinates."""
    h, w = plane.shape
    if h < 24 or w < 36:
        return plane
    c1, c2 = w // 3, (2 * w) // 3
    cs = max(1, col_step)
    m0 = np.median(plane[:, :c1:cs], axis=1)
    m1 = np.median(plane[:, c1:c2:cs], axis=1)
    m2 = np.median(plane[:, c2::cs], axis=1)
    k = max(7, min(k_v | 1, (h // 3) | 1))
    s0 = m0 - cv2.blur(m0[:, None], (1, k))[:, 0]
    s1 = m1 - cv2.blur(m1[:, None], (1, k))[:, 0]
    s2 = m2 - cv2.blur(m2[:, None], (1, k))[:, 0]
    same = (s0 * s1 > 0) & (s1 * s2 > 0)
    common = np.where(same, np.sign(s1) * np.minimum(np.minimum(np.abs(s0), np.abs(s1)), np.abs(s2)), 0.0)
    common = np.clip(common, -max_amp, max_amp).astype(np.float32)
    return np.clip(plane - common[:, None], 0.0, 1.0)


_RTX_LOCK = threading.Lock()
_RTX_RUN_LOCK = threading.Lock()
_ACTIVE_ONNX: tuple[str, Any, str] | None = None
_ACCEL_INFO_CACHE: str | None = None
_DNCNN_BATCH_SIZE = 1  # Safe default; configurable to 2 after empirical benchmark
_DARK_CAL_LOCK = threading.Lock()
_DARK_CAL_CACHE: tuple[float, np.ndarray, np.ndarray | None] | None = None
_DARKROOM_LRU_LOCK = threading.Lock()
_DARKROOM_PREVIEW_LRU: OrderedDict[tuple[Any, ...], tuple[np.ndarray, int, bytes]] = OrderedDict()
_DARKROOM_LRU_MAX = 4


def _dark_cal_path() -> Path:
    return Path(__file__).resolve().parents[1] / "data" / "dark_cal.npz"


def _load_onnx_session(model_filename: str) -> tuple[Any, str] | None:
    """1-slot lazy DirectML ONNX session manager (unloads inactive model cleanly to stay within free VRAM)."""
    global _ACTIVE_ONNX
    with _RTX_LOCK:
        if _ACTIVE_ONNX is not None and _ACTIVE_ONNX[0] == model_filename:
            return (_ACTIVE_ONNX[1], _ACTIVE_ONNX[2])
        model_path = Path(__file__).resolve().parents[1] / "models" / model_filename
        if not model_path.is_file():
            return None
        # Free any currently loaded DirectML model before allocating another session
        if _ACTIVE_ONNX is not None:
            _ACTIVE_ONNX = None
            gc.collect()
        try:
            import onnxruntime as ort

            so = ort.SessionOptions()
            so.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
            so.enable_mem_pattern = False
            so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL

            avail = set(ort.get_available_providers())
            providers: list[Any] = []
            if "DmlExecutionProvider" in avail:
                providers.append(("DmlExecutionProvider", {"device_id": 0}))
            if "CPUExecutionProvider" in avail or not providers:
                providers.append("CPUExecutionProvider")

            sess = ort.InferenceSession(str(model_path), sess_options=so, providers=providers)
            prov = sess.get_providers()[0] if sess.get_providers() else "CPU"
            _ACTIVE_ONNX = (model_filename, sess, prov)
            return (sess, prov)
        except Exception:
            _ACTIVE_ONNX = None
            return None


def _get_rtx_session() -> tuple[Any, str] | None:
    return _load_onnx_session("realesr-general-x4v3.onnx")


def get_accel_info() -> str:
    """Report ONNX DirectML capability without spinning up idle GPU sessions on status polls."""
    global _ACCEL_INFO_CACHE
    if _ACCEL_INFO_CACHE is not None:
        return _ACCEL_INFO_CACHE
    try:
        import onnxruntime as ort

        m_dir = Path(__file__).resolve().parents[1] / "models"
        has_dn = (m_dir / "dncnn_color_fp16.onnx").is_file()
        has_esr = (m_dir / "realesr-general-x4v3.onnx").is_file()
        if not (has_dn or has_esr):
            _ACCEL_INFO_CACHE = "OpenCV CPU"
            return _ACCEL_INFO_CACHE
        avail = set(ort.get_available_providers())
        if "DmlExecutionProvider" in avail:
            _ACCEL_INFO_CACHE = "NVIDIA DirectML (1-Slot)"
        else:
            _ACCEL_INFO_CACHE = "ONNX CPU"
    except Exception:
        _ACCEL_INFO_CACHE = "OpenCV CPU"
    return _ACCEL_INFO_CACHE


def _estimate_noise_sigma(arr: np.ndarray) -> float:
    """Immerkaer 3x3 high-pass MAD noise floor estimate (0..255 luma scale)."""
    lum = (0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]) * 255.0
    h, w = lum.shape
    ds = cv2.resize(lum, (480, max(64, int(480 * h / max(1, w)))), interpolation=cv2.INTER_AREA) if w > 480 else lum
    k = np.array([[1, -2, 1], [-2, 4, -2], [1, -2, 1]], dtype=np.float32)
    res = np.abs(cv2.filter2D(ds.astype(np.float32), cv2.CV_32F, k))
    return float(np.median(res)) * 1.4826 / 6.0


def _tile_coords(length: int, tile: int, min_overlap: int) -> list[int]:
    """Evenly distribute fixed-size tiles across length, avoiding duplicate tail overlap tiles."""
    if length <= tile:
        return [0]
    span = length - tile
    step_max = max(64, tile - min_overlap)
    n = int(np.ceil(span / step_max)) + 1
    return sorted({int(round(i * span / max(1, n - 1))) for i in range(n)})


def _run_fixed_tile_onnx(
    sess: Any,
    arr: np.ndarray,
    scale: int,
    tile: int,
    overlap: int,
    batch_size: int = 1,
) -> np.ndarray:
    """Execute evenly-distributed fixed-(tile x tile) DirectML inference with cosine seam blending."""
    in_meta = sess.get_inputs()[0]
    inp_name = in_meta.name
    out_name = sess.get_outputs()[0].name
    in_dtype = np.float16 if "float16" in in_meta.type else np.float32
    bs = max(1, min(2, int(batch_size)))  # Never exceed batch=2 to avoid DirectML WDDM/TDR

    h, w, _ = arr.shape
    out_h, out_w = h * scale, w * scale
    acc = np.zeros((out_h, out_w, 3), dtype=np.float32)
    w_acc = np.zeros((out_h, out_w, 1), dtype=np.float32)

    ys = _tile_coords(h, tile, overlap)
    xs = _tile_coords(w, tile, overlap)
    jobs: list[tuple[int, int, int, int, np.ndarray]] = []
    for y0 in ys:
        y1 = min(h, y0 + tile)
        ph = y1 - y0
        for x0 in xs:
            x1 = min(w, x0 + tile)
            pw = x1 - x0
            patch = arr[y0:y1, x0:x1]
            if ph < tile or pw < tile:
                patch = np.pad(patch, ((0, tile - ph), (0, tile - pw), (0, 0)), mode="reflect")
            jobs.append((y0, y1, x0, x1, np.transpose(patch, (2, 0, 1)).astype(in_dtype)))

    th, tw = tile * scale, tile * scale
    margin = max(8, (overlap * scale) // 2)
    wy = np.ones(th, dtype=np.float32)
    wx = np.ones(tw, dtype=np.float32)
    ramp = np.linspace(0.15, 1.0, margin, dtype=np.float32)
    wy[:margin] = ramp
    wy[-margin:] = ramp[::-1]
    wx[:margin] = ramp
    wx[-margin:] = ramp[::-1]
    feather_full = (wy[:, None] * wx[None, :])[:, :, None]

    with _RTX_RUN_LOCK:
        for idx in range(0, len(jobs), bs):
            chunk = jobs[idx : idx + bs]
            tin = np.stack([j[4] for j in chunk], axis=0)
            outs = sess.run([out_name], {inp_name: tin})[0]
            for bi, (y0, y1, x0, x1, _) in enumerate(chunk):
                ph, pw = y1 - y0, x1 - x0
                op = np.clip(np.transpose(outs[bi].astype(np.float32), (1, 2, 0))[: ph * scale, : pw * scale], 0.0, 1.0)
                fw = feather_full[: ph * scale, : pw * scale].copy()
                if y0 == 0:
                    fw[:margin, :, :] = np.maximum(fw[:margin, :, :], feather_full[margin : margin + 1, : pw * scale, :])
                if y1 == h:
                    fw[-margin:, :, :] = 1.0
                if x0 == 0:
                    fw[:, :margin, :] = 1.0
                if x1 == w:
                    fw[:, -margin:, :] = 1.0
                acc[y0 * scale : y1 * scale, x0 * scale : x1 * scale] += op * fw
                w_acc[y0 * scale : y1 * scale, x0 * scale : x1 * scale] += fw

    return np.clip(acc / np.maximum(w_acc, 1e-6), 0.0, 1.0).astype(np.float32)


def benchmark_onnx_dncnn(width: int = 2048, height: int = 1536, batch_sizes: tuple[int, ...] = (1, 2)) -> dict[str, Any]:
    """Reproducible DirectML DnCNN timing check (reflect-padded 528px tiles, batch=1 vs batch=2)."""
    loaded = _load_onnx_session("dncnn_color_fp16.onnx")
    if loaded is None:
        return {"ok": False, "reason": "dncnn_color_fp16.onnx missing"}
    sess, prov = loaded
    rng = np.random.default_rng(42)
    synth = rng.uniform(0.1, 0.9, size=(height, width, 3)).astype(np.float32)
    # Warm up 1 tile
    _run_fixed_tile_onnx(sess, synth[:528, :528], scale=1, tile=528, overlap=16, batch_size=1)
    results: dict[str, Any] = {"ok": True, "provider": prov, "shape": f"{width}x{height}", "runs": {}}
    for bs in batch_sizes:
        t0 = time.perf_counter()
        _ = _run_fixed_tile_onnx(sess, synth, scale=1, tile=528, overlap=16, batch_size=bs)
        dt_ms = round((time.perf_counter() - t0) * 1000.0, 1)
        results["runs"][f"batch_{bs}"] = {"ms": dt_ms}
    return results


def _run_dncnn_denoise(arr: np.ndarray, force: bool = False, default_mix: float = 0.72) -> np.ndarray:
    """Zero-plastic RTX DirectML DnCNN color denoiser with 528px balanced grid."""
    loaded = _load_onnx_session("dncnn_color_fp16.onnx")
    if loaded is None:
        return arr
    sigma_n = _estimate_noise_sigma(arr)
    if not force and sigma_n < 0.75:
        return arr
    sess, _prov = loaded
    clean = _run_fixed_tile_onnx(sess, arr, scale=1, tile=528, overlap=16, batch_size=_DNCNN_BATCH_SIZE)
    mix = max(default_mix if force else 0.42, float(np.clip((sigma_n - 0.55) / 3.2, 0.42, 0.78)))
    return np.clip(mix * clean + (1.0 - mix) * arr, 0.0, 1.0).astype(np.float32)


def _apply_rtx_ai(arr: np.ndarray, super_res: bool = True, pre_denoised: bool = False) -> np.ndarray:
    """NVIDIA RTX DirectML RealESR-x4v3 restoration (manual Ultra 2x button; caps input <=1280px)."""
    h, w, _ = arr.shape
    base = arr if (pre_denoised or w > 2100) else _run_dncnn_denoise(arr)
    if super_res and max(w, h) > 1280:
        sc = 1280.0 / max(w, h)
        base = cv2.resize(base, (max(128, int(round(w * sc)) & ~1), max(128, int(round(h * sc)) & ~1)), interpolation=cv2.INTER_AREA)
        h, w, _ = base.shape

    loaded = _get_rtx_session()
    if loaded is None:
        return base
    sess, _prov = loaded

    sr_full = _run_fixed_tile_onnx(sess, base, scale=4, tile=432, overlap=20, batch_size=1)
    target_w, target_h = (w * 2, h * 2) if super_res else (w, h)
    sr_tgt = cv2.resize(sr_full, (target_w, target_h), interpolation=cv2.INTER_AREA)
    del sr_full
    orig_tgt = base if (target_w == w and target_h == h) else cv2.resize(base, (target_w, target_h), interpolation=cv2.INTER_CUBIC)
    return np.clip(0.80 * sr_tgt + 0.20 * orig_tgt, 0.0, 1.0).astype(np.float32)


def save_dark_calibration(raw_images: list[bytes]) -> dict[str, Any]:
    """Build & persist dark-frame FPN bias and hot-pixel mask from lens-covered captures."""
    global _DARK_CAL_CACHE
    arrays: list[np.ndarray] = []
    for rb in raw_images:
        if not rb:
            continue
        arr_u8 = _decode_rgb_u8(rb)
        arrays.append(arr_u8.astype(np.float32) / 255.0)
    if not arrays:
        raise ValueError("No valid dark calibration frames")

    best_shape = max({a.shape for a in arrays}, key=lambda s: (s[0] * s[1], sum(1 for x in arrays if x.shape == s)))
    stack = np.stack([a for a in arrays if a.shape == best_shape], axis=0)
    mean_dark = np.mean(stack, axis=0).astype(np.float32)

    lum = 0.299 * mean_dark[:, :, 0] + 0.587 * mean_dark[:, :, 1] + 0.114 * mean_dark[:, :, 2]
    med = float(np.median(lum))
    mad = max(0.004, float(np.median(np.abs(lum - med))) * 1.4826)
    hot_mask = lum > max(0.08, med + 5.0 * mad)

    bias_map = np.clip(mean_dark, 0.0, 0.35).astype(np.float16)
    cal_path = _dark_cal_path()
    cal_path.parent.mkdir(parents=True, exist_ok=True)
    ts = _dt.datetime.now().isoformat(timespec="seconds")
    np.savez_compressed(
        str(cal_path),
        bias=bias_map,
        hot_mask=hot_mask.astype(np.uint8),
        frames=np.int32(stack.shape[0]),
        created=np.array([ts]),
    )
    with _DARK_CAL_LOCK:
        _DARK_CAL_CACHE = (cal_path.stat().st_mtime, bias_map.astype(np.float32), hot_mask)

    return {
        "active": True,
        "width": int(best_shape[1]),
        "height": int(best_shape[0]),
        "frames": int(stack.shape[0]),
        "hot_pixels": int(np.count_nonzero(hot_mask)),
        "mean_bias_pct": round(float(mean_dark.mean()) * 100.0, 2),
        "created_at": ts,
    }


def get_dark_cal_status() -> dict[str, Any]:
    cal_path = _dark_cal_path()
    if not cal_path.is_file():
        return {"active": False, "width": 0, "height": 0, "frames": 0, "hot_pixels": 0}
    try:
        with np.load(str(cal_path), allow_pickle=False) as data:
            bias = data["bias"]
            hot = data["hot_mask"]
            return {
                "active": True,
                "width": int(bias.shape[1]),
                "height": int(bias.shape[0]),
                "frames": int(data["frames"]) if "frames" in data else 1,
                "hot_pixels": int(np.count_nonzero(hot)),
                "created_at": str(data["created"][0]) if "created" in data else "",
            }
    except Exception:
        return {"active": False, "width": 0, "height": 0, "frames": 0, "hot_pixels": 0}


def clear_dark_calibration() -> dict[str, Any]:
    global _DARK_CAL_CACHE
    cal_path = _dark_cal_path()
    if cal_path.is_file():
        cal_path.unlink(missing_ok=True)
    with _DARK_CAL_LOCK:
        _DARK_CAL_CACHE = None
    return {"active": False, "width": 0, "height": 0, "frames": 0, "hot_pixels": 0}


def _apply_dark_calibration(arr: np.ndarray) -> np.ndarray:
    """Subtract sensor FPN bias & median-inpaint mapped hot pixels when dark_cal exists."""
    global _DARK_CAL_CACHE
    cal_path = _dark_cal_path()
    if not cal_path.is_file():
        return arr
    try:
        mtime = cal_path.stat().st_mtime
        with _DARK_CAL_LOCK:
            if _DARK_CAL_CACHE is None or _DARK_CAL_CACHE[0] != mtime:
                with np.load(str(cal_path), allow_pickle=False) as d:
                    bias_loaded = d["bias"].astype(np.float32)
                    hot_loaded = d["hot_mask"].astype(bool) if "hot_mask" in d else None
                    _DARK_CAL_CACHE = (mtime, bias_loaded, hot_loaded)
            _, bias_map, hot_mask = _DARK_CAL_CACHE
    except Exception:
        return arr

    h, w, _ = arr.shape
    if bias_map.shape[:2] != (h, w):
        bias = cv2.resize(bias_map, (w, h), interpolation=cv2.INTER_LINEAR)
        hot = None
    else:
        bias = bias_map
        hot = hot_mask

    out = np.clip(arr - bias * 0.90, 0.0, 1.0)
    if hot is not None and np.any(hot):
        med = cv2.medianBlur((out * 255.0).astype(np.uint8), 3).astype(np.float32) / 255.0
        out[hot] = med[hot]
    return out


def decode_raw_yuv422(raw_bytes: bytes, width: int, height: int) -> bytes:
    """Decode uncompressed OV3660 YUV422 (2 B/px) into lossless-grade 98% RGB JPEG."""
    expected = int(width) * int(height) * 2
    if width < 64 or height < 64 or len(raw_bytes) < expected:
        raise ValueError(f"Short YUV422 frame: got {len(raw_bytes)}B expected {expected}B ({width}x{height})")

    yuv = np.frombuffer(raw_bytes[:expected], dtype=np.uint8).reshape((height, width, 2))
    c0 = yuv[:, :, 0].astype(np.float32)
    c1 = yuv[:, :, 1].astype(np.float32)
    dx_c0 = float(np.mean(np.abs(c0[:, 1::2] - c0[:, 0::2])))
    dx_c1 = float(np.mean(np.abs(c1[:, 1::2] - c1[:, 0::2])))
    is_uyvy = dx_c0 > dx_c1 * 1.15
    y_plane = yuv[:, :, 1 if is_uyvy else 0]
    uv = yuv[:, :, 0 if is_uyvy else 1]
    cb = cv2.resize(uv[:, 0::2], (width, height), interpolation=cv2.INTER_LINEAR)
    cr = cv2.resize(uv[:, 1::2], (width, height), interpolation=cv2.INTER_LINEAR)
    ycc = np.stack([y_plane, cr, cb], axis=-1)
    bgr = cv2.cvtColor(ycc, cv2.COLOR_YCrCb2BGR)
    ok, enc = cv2.imencode(".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), 98])
    if not ok:
        raise RuntimeError("Failed encoding decoded YUV422 frame")
    return enc.tobytes()


def _suppress_ir_magenta_highlights(arr: np.ndarray) -> np.ndarray:
    """Neutralize neon-pink IR blowout AND green-first Bayer clipping halos in highlights."""
    r, g, b = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2]
    lum = 0.299 * r + 0.587 * g + 0.114 * b
    mx = np.maximum(np.maximum(r, g), b)
    purple_excess = np.maximum(0.0, np.minimum(r, b) - g)
    green_excess = np.maximum(0.0, g - np.maximum(r, b))

    ir_hl = np.clip((lum - 0.50) / 0.28, 0.0, 1.0) * np.clip(purple_excess / 0.065, 0.0, 1.0)
    green_hl = (
        np.clip((lum - 0.68) / 0.18, 0.0, 1.0)
        * np.clip((mx - 0.78) / 0.12, 0.0, 1.0)
        * np.clip(green_excess / 0.08, 0.0, 1.0)
    )
    mask_hl = np.maximum(ir_hl, green_hl)
    if float(np.max(mask_hl)) < 0.02:
        return arr
    mask_hl = cv2.GaussianBlur(mask_hl.astype(np.float32), (5, 5), 1.0)
    hl_blend = (0.95 * mask_hl)[:, :, None]
    target_white = np.clip(np.maximum(lum, mx * 0.96), 0.0, 1.0)[:, :, None]
    return np.clip(arr * (1.0 - hl_blend) + target_white * hl_blend, 0.0, 1.0).astype(np.float32)


def _auto_calibrate_sensor(
    arr: np.ndarray,
    skip_dark: bool = False,
    ev_bias: float = 0.0,
    keep_ir_spectrum: bool = False,
) -> np.ndarray:
    """Full-quality sensor calibration: half-res chroma bilateral deblocking, 3-zone de-striping,
    black-level subtraction, Shades-of-Gray L^4 AWB, Night-Sight tone lift & IR blowout suppression.
    """
    h, w, _ = arr.shape
    ev_target = float(np.clip(0.88 * (2.0 ** (ev_bias * 0.25)), 0.48, 0.96))

    u8_in = (np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8)
    ycc = cv2.cvtColor(u8_in, cv2.COLOR_RGB2YCrCb)
    y_u8 = ycc[:, :, 0]
    y_f = y_u8.astype(np.float32) / 255.0
    # Shadow-only light bilateral smoothing before low-light boost
    y_s = cv2.bilateralFilter(y_u8, 7, 14, 14).astype(np.float32) / 255.0
    dark_w = np.clip((0.12 - y_f) / 0.10, 0.0, 1.0)
    y_f = y_f * (1.0 - 0.55 * dark_w) + y_s * (0.55 * dark_w)

    # Chroma bilateral at native JPEG 4:2:0 half-resolution (6x faster with identical block smoothing)
    hw, hh = max(32, w // 2), max(32, h // 2)
    cr_half = cv2.resize(ycc[:, :, 1], (hw, hh), interpolation=cv2.INTER_AREA)
    cb_half = cv2.resize(ycc[:, :, 2], (hw, hh), interpolation=cv2.INTER_AREA)
    cr_half = cv2.bilateralFilter(cr_half, 9, 34, 34)
    cb_half = cv2.bilateralFilter(cb_half, 9, 34, 34)
    cr_f = cv2.resize(cr_half, (w, h), interpolation=cv2.INTER_LINEAR).astype(np.float32) / 255.0
    cb_f = cv2.resize(cb_half, (w, h), interpolation=cv2.INTER_LINEAR).astype(np.float32) / 255.0

    y_f = _destripe_plane(y_f, max_amp=0.045, k_v=11, col_step=2)
    cr_f = _destripe_plane(cr_f, max_amp=0.03, k_v=11, col_step=2)
    cb_f = _destripe_plane(cb_f, max_amp=0.03, k_v=11, col_step=2)

    ycc_clean = np.stack([
        (np.clip(y_f, 0.0, 1.0) * 255.0).astype(np.uint8),
        (np.clip(cr_f, 0.0, 1.0) * 255.0).astype(np.uint8),
        (np.clip(cb_f, 0.0, 1.0) * 255.0).astype(np.uint8),
    ], axis=-1)
    out = cv2.cvtColor(ycc_clean, cv2.COLOR_YCrCb2RGB).astype(np.float32) / 255.0
    if not skip_dark:
        out = _apply_dark_calibration(out)

    step = max(1, min(h, w) // 84)
    sub = out[::step, ::step]
    p2 = np.percentile(sub, 2.0, axis=(0, 1))
    p2_min = float(np.min(p2))
    has_skewed_floor = (p2_min < 0.12) and ((float(np.max(p2)) - p2_min) > 0.025)
    if has_skewed_floor:
        offset = np.clip(p2 - p2_min, 0.0, 0.25) * 0.96
        out = np.clip((out - offset) / np.maximum(1.0 - offset, 0.65), 0.0, 1.0)

    if not keep_ir_spectrum:
        sub2 = out[::step, ::step]
        purple_f = np.minimum(sub2[:, :, 0], sub2[:, :, 2]) - sub2[:, :, 1]
        mask_mid = (np.max(sub2, axis=2) > 0.04) & (np.max(sub2, axis=2) < 0.72) & (purple_f < 0.05)
        pts = sub2[mask_mid] if np.count_nonzero(mask_mid) > 80 else sub2.reshape(-1, 3)
        lp = np.power(np.mean(np.power(np.maximum(pts, 1e-4), 4.0), axis=0), 1.0 / 4.0)
        gains = np.clip(float(np.mean(lp)) / np.maximum(lp, 1e-4), 0.65, 1.85)
        gains[0] *= 1.035
        gains[1] *= 0.955
        gains[2] *= 1.025
        out = np.clip(out * gains[None, None, :], 0.0, 1.0)

        if has_skewed_floor:
            lum_pre = 0.299 * out[:, :, 0] + 0.587 * out[:, :, 1] + 0.114 * out[:, :, 2]
            sh_factor = np.clip((lum_pre - 0.02) / 0.13, 0.42, 1.0)[:, :, None]
            out = np.clip(lum_pre[:, :, None] + (out - lum_pre[:, :, None]) * sh_factor, 0.0, 1.0)

    lum = 0.299 * out[:, :, 0] + 0.587 * out[:, :, 1] + 0.114 * out[:, :, 2]
    p02 = float(np.percentile(lum[::step, ::step], 1.5))
    if 0.005 < p02 < 0.09:
        out = np.clip((out - p02 * 0.65) / max(1.0 - p02 * 0.65, 0.8), 0.0, 1.0)
        lum = 0.299 * out[:, :, 0] + 0.587 * out[:, :, 1] + 0.114 * out[:, :, 2]

    p98 = float(np.percentile(lum[::step, ::step], 98.5))
    if 0.03 < p98 < 0.82:
        lift = min(4.2, ev_target / max(p98, 0.06))
        k_comp = max(0.25, (lift - 1.0) * 0.45)
        arr_lit = out * lift
        out = np.clip((arr_lit * (1.0 + k_comp * 0.35)) / (1.0 + k_comp * arr_lit), 0.0, 1.0)
    if abs(ev_bias) > 0.08:
        out = np.clip(out * (2.0 ** (ev_bias * 0.26)), 0.0, 1.0)

    return out if keep_ir_spectrum else _suppress_ir_magenta_highlights(out)


def _apply_backlit_hdr_fusion(arr: np.ndarray) -> np.ndarray:
    lum = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
    h, w = lum.shape
    step = max(1, min(h, w) // 72)
    p15 = float(np.percentile(lum[::step, ::step], 15.0))
    p96 = float(np.percentile(lum[::step, ::step], 96.0))
    if not (p15 < 0.22 and p96 > 0.72):
        return arr
    lum_lifted = np.power(np.clip(lum, 1e-4, 1.0), 0.58)
    ratio = np.clip((lum_lifted + 0.05) / (lum + 0.05), 0.5, 2.2)[:, :, None]
    scaled = arr * ratio
    rem = (lum_lifted - lum * ratio[:, :, 0])[:, :, None]
    lifted = np.clip(scaled + rem, 0.0, 1.0)
    shadow_weight = np.clip((0.52 - lum) / 0.44, 0.0, 1.0) ** 1.35
    shadow_weight = cv2.GaussianBlur(shadow_weight.astype(np.float32), (0, 0), max(6.0, min(h, w) * 0.025))[:, :, None]
    return np.clip(arr * (1.0 - 0.65 * shadow_weight) + lifted * (0.65 * shadow_weight), 0.0, 1.0).astype(np.float32)


def _apply_clahe_lab(arr: np.ndarray, strength: float = 0.30) -> np.ndarray:
    if strength <= 0.0:
        return arr
    bgr_u8 = cv2.cvtColor((np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8), cv2.COLOR_RGB2BGR)
    lab = cv2.cvtColor(bgr_u8, cv2.COLOR_BGR2LAB)
    l_ch, a_ch, b_ch = cv2.split(lab)
    clahe = cv2.createCLAHE(clipLimit=1.55, tileGridSize=(8, 8))
    l_enhanced = clahe.apply(l_ch)
    l_mix = cv2.addWeighted(l_ch, max(0.0, 1.0 - strength), l_enhanced, strength, 0)
    rgb_out = cv2.cvtColor(cv2.merge([l_mix, a_ch, b_ch]), cv2.COLOR_LAB2RGB)
    return rgb_out.astype(np.float32) / 255.0


def _apply_doc_flatten(arr: np.ndarray) -> np.ndarray:
    """Normalize uneven ambient lighting & glare for clean Whiteboard / Document scans."""
    h, w, _ = arr.shape
    ds_w, ds_h = max(48, w // 4), max(48, h // 4)
    small = cv2.resize(arr, (ds_w, ds_h), interpolation=cv2.INTER_AREA)
    k = max(9, (min(ds_w, ds_h) // 8) | 1)
    se = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k, k))
    bg_small = cv2.dilate(small, se)
    bg_small = cv2.GaussianBlur(bg_small, (0, 0), max(4.0, k * 0.5))
    bg = cv2.resize(bg_small, (w, h), interpolation=cv2.INTER_LINEAR)
    white_norm = np.clip(arr / np.maximum(bg, 0.28), 0.0, 1.12)
    flat = np.clip((white_norm - 0.08) / 0.90, 0.0, 1.0)
    return np.clip(0.76 * flat + 0.24 * arr, 0.0, 1.0).astype(np.float32)


def compute_histogram(raw_jpeg_bytes: bytes, pre_rgb_u8: np.ndarray | None = None) -> dict[str, Any]:
    """Fast 32-bin RGB/Luminance histogram + clipping telemetry (<1.5ms)."""
    arr_u8 = pre_rgb_u8 if pre_rgb_u8 is not None else _decode_rgb_u8(raw_jpeg_bytes)
    small = cv2.resize(arr_u8, (320, 240), interpolation=cv2.INTER_AREA) if arr_u8.shape[1] > 320 else arr_u8
    gray = cv2.cvtColor(small, cv2.COLOR_RGB2GRAY)
    px = float(gray.size)
    bins_r = [round(float(x) * 100.0 / px, 2) for x in cv2.calcHist([small], [0], None, [32], [0, 256]).ravel()]
    bins_g = [round(float(x) * 100.0 / px, 2) for x in cv2.calcHist([small], [1], None, [32], [0, 256]).ravel()]
    bins_b = [round(float(x) * 100.0 / px, 2) for x in cv2.calcHist([small], [2], None, [32], [0, 256]).ravel()]
    bins_l = [round(float(x) * 100.0 / px, 2) for x in cv2.calcHist([gray], [0], None, [32], [0, 256]).ravel()]
    lap_var = float(cv2.Laplacian(gray, cv2.CV_32F).var())
    return {
        "bins_r": bins_r,
        "bins_g": bins_g,
        "bins_b": bins_b,
        "bins_l": bins_l,
        "mean_luma": round(float(gray.mean()), 1),
        "clip_hi_pct": round(float(np.count_nonzero(gray >= 248)) * 100.0 / px, 2),
        "clip_lo_pct": round(float(np.count_nonzero(gray <= 8)) * 100.0 / px, 2),
        "sharpness": round(lap_var, 1),
    }


def compute_image_metrics(
    rendered_bytes: bytes,
    orig_bytes: bytes,
    render_ms: float,
    pre_rgb_u8: np.ndarray | None = None,
) -> dict[str, Any]:
    """Quantify sharpness (Laplacian variance), SNR (dB), and size gain without redundant decoding."""
    arr = pre_rgb_u8 if pre_rgb_u8 is not None else _decode_rgb_u8(rendered_bytes)
    gray = cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY).astype(np.float32)
    h, w = gray.shape
    ds = cv2.resize(gray, (640, max(64, int(640 * h / max(1, w)))), interpolation=cv2.INTER_AREA) if w > 640 else gray
    sharp = float(cv2.Laplacian(ds, cv2.CV_32F).var())
    k = np.array([[1, -2, 1], [-2, 4, -2], [1, -2, 1]], dtype=np.float32)
    res = np.abs(cv2.filter2D(ds, cv2.CV_32F, k))
    sigma_n = max(0.35, float(np.median(res)) * 1.4826 / 6.0)
    sig_std = max(1.0, float(np.std(ds)))
    snr_db = float(20.0 * np.log10(sig_std / sigma_n))
    return {
        "sharpness": round(sharp, 1),
        "snr_db": round(snr_db, 1),
        "mean_luma": round(float(ds.mean()), 1),
        "render_ms": round(render_ms, 1),
        "accel": get_accel_info(),
        "out_kb": round(len(rendered_bytes) / 1024.0, 1),
        "in_kb": round(len(orig_bytes) / 1024.0, 1),
    }


@lru_cache(maxsize=16)
def _load_quartz_font(px_size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for p in (
        Path("C:/Windows/Fonts/consolab.ttf"),
        Path("C:/Windows/Fonts/consola.ttf"),
        Path("C:/Windows/Fonts/courbd.ttf"),
        Path("/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"),
    ):
        if p.is_file():
            try:
                return ImageFont.truetype(str(p), px_size)
            except Exception:
                pass
    try:
        return ImageFont.load_default(size=px_size)
    except TypeError:
        return ImageFont.load_default()


def _draw_date_stamp(im: Image.Image) -> Image.Image:
    """Crisp, resolution-proportional 1990s quartz date stamp with subtle LED phosphor glow."""
    w, h = im.size
    stamp = _dt.datetime.now().strftime("'%y %m %d")
    font_px = max(14, int(round(min(w, h) * 0.032)))
    font = _load_quartz_font(font_px)

    # Render stamp on transparent RGBA layer so glow & anti-aliased shadow stay sharp at any resolution
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    bbox = draw.textbbox((0, 0), stamp, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    pad_x = max(16, int(w * 0.042))
    pad_y = max(14, int(h * 0.045))
    x = w - pad_x - tw - bbox[0]
    y = h - pad_y - th - bbox[1]

    # Soft dark backdrop + amber/orange quartz phosphor glow
    off = max(1, font_px // 18)
    draw.text((x + off, y + off), stamp, font=font, fill=(20, 6, 0, 165))
    draw.text((x - off, y), stamp, font=font, fill=(255, 85, 10, 95))
    draw.text((x + off, y), stamp, font=font, fill=(255, 85, 10, 95))
    draw.text((x, y), stamp, font=font, fill=(255, 142, 42, 240))

    comp = Image.alpha_composite(im.convert("RGBA"), layer)
    return comp.convert("RGB")


def _apply_frame(im: Image.Image, style: str) -> Image.Image:
    w, h = im.size
    if style == "polaroid":
        pad_side = max(14, int(w * 0.055))
        pad_top = pad_side
        pad_bottom = max(40, int(h * 0.18))
        canvas = Image.new("RGB", (w + 2 * pad_side, h + pad_top + pad_bottom), (246, 244, 238))
        canvas.paste(im, (pad_side, pad_top))
        draw = ImageDraw.Draw(canvas)
        draw.rectangle([pad_side - 1, pad_top - 1, pad_side + w, pad_top + h], outline=(218, 214, 206), width=1)
        return canvas
    if style == "film35":
        pad_v = max(16, int(h * 0.07))
        pad_h = max(8, int(w * 0.02))
        canvas = Image.new("RGB", (w + 2 * pad_h, h + 2 * pad_v), (16, 16, 18))
        canvas.paste(im, (pad_h, pad_v))
        draw = ImageDraw.Draw(canvas)
        sprocket_w = max(8, w // 36)
        sprocket_h = max(5, pad_v // 2)
        step = max(16, w // 14)
        for sx in range(pad_h + 6, w + pad_h - sprocket_w, step):
            draw.rounded_rectangle([sx, 4, sx + sprocket_w, 4 + sprocket_h], radius=2, fill=(230, 228, 224))
            draw.rounded_rectangle([sx, h + 2 * pad_v - 4 - sprocket_h, sx + sprocket_w, h + 2 * pad_v - 4], radius=2, fill=(230, 228, 224))
        return canvas
    return im


_SHARED_YUNET_LOCK = threading.Lock()
_SHARED_YUNET: Any = None
_SHARED_YUNET_SZ: tuple[int, int] = (0, 0)


def _detect_subject_box(arr_rgb_f32_or_u8: np.ndarray) -> tuple[float, float, float, float] | None:
    """Detect primary face/subject bounding box [cx_norm, cy_norm, rw_norm, rh_norm] using cached YuNet."""
    global _SHARED_YUNET, _SHARED_YUNET_SZ
    with _SHARED_YUNET_LOCK:
        if _SHARED_YUNET is None:
            mpath = Path(__file__).resolve().parents[1] / "models" / "face_detection_yunet_2023mar.onnx"
            if not mpath.is_file():
                return None
            _SHARED_YUNET = cv2.FaceDetectorYN.create(str(mpath), "", (320, 240), 0.48, 0.3, 5)
            _SHARED_YUNET_SZ = (320, 240)
        h, w, _ = arr_rgb_f32_or_u8.shape
        scale = 360.0 / max(1, max(h, w))
        sw, sh = max(64, int(w * scale)), max(64, int(h * scale))
        u8 = arr_rgb_f32_or_u8 if arr_rgb_f32_or_u8.dtype == np.uint8 else (np.clip(arr_rgb_f32_or_u8, 0.0, 1.0) * 255.0).astype(np.uint8)
        small_bgr = cv2.cvtColor(cv2.resize(u8, (sw, sh), interpolation=cv2.INTER_AREA), cv2.COLOR_RGB2BGR)
        if _SHARED_YUNET_SZ != (sw, sh):
            _SHARED_YUNET.setInputSize((sw, sh))
            _SHARED_YUNET_SZ = (sw, sh)
        _, faces = _SHARED_YUNET.detect(small_bgr)
        if faces is None or len(faces) == 0:
            return None
        best = max(faces, key=lambda f: float(f[2] * f[3]))
        fx, fy, fw, fh = float(best[0]), float(best[1]), float(best[2]), float(best[3])
        return (
            (fx + fw * 0.5) / sw,
            (fy + fh * 0.72) / sh,
            max(0.24, (fw * 1.9) / sw),
            max(0.28, (fh * 2.4) / sh),
        )


def _apply_aspect_crop(arr: np.ndarray, aspect: str) -> np.ndarray:
    ratios = {"4:3": 4 / 3, "16:9": 16 / 9, "1:1": 1.0, "3:4": 3 / 4, "9:16": 9 / 16}
    target_ar = ratios.get(str(aspect or "4:3"))
    if target_ar is None:
        return arr
    h, w, _ = arr.shape
    cur_ar = w / max(1, h)
    if abs(cur_ar - target_ar) < 0.02:
        return arr
    if cur_ar > target_ar:
        nw = max(64, int(round(h * target_ar)) & ~1)
        x0 = (w - nw) // 2
        return np.ascontiguousarray(arr[:, x0 : x0 + nw])
    nh = max(64, int(round(w / target_ar)) & ~1)
    y0 = (h - nh) // 2
    return np.ascontiguousarray(arr[y0 : y0 + nh, :])


def _apply_subject_focus_bokeh(arr: np.ndarray, face_box: tuple[float, float, float, float] | None, fast: bool = False) -> np.ndarray:
    h, w, _ = arr.shape
    cx, cy, rx, ry = face_box if face_box is not None else (0.5, 0.44, 0.28, 0.34)
    yy, xx = np.ogrid[0:h, 0:w]
    nx = (xx.astype(np.float32) / max(1.0, w - 1) - cx) / max(0.14, rx)
    ny = (yy.astype(np.float32) / max(1.0, h - 1) - cy) / max(0.16, ry)
    dist = np.sqrt(nx * nx + ny * ny)
    blur_w = np.clip((dist - 0.85) / 0.85, 0.0, 1.0) ** 1.3
    sigma = max(2.0, min(h, w) * (0.011 if fast else 0.017))
    bg = cv2.GaussianBlur(arr, (0, 0), sigma)
    out = arr * (1.0 - blur_w[:, :, None]) + bg * blur_w[:, :, None]
    if not fast:
        fg_w = 1.0 - blur_w
        detail = arr - cv2.GaussianBlur(arr, (0, 0), 1.4)
        out = out + detail * (0.24 * fg_w[:, :, None])
    return np.clip(out, 0.0, 1.0).astype(np.float32)


def _apply_film_grade(
    arr: np.ndarray,
    preset: str,
    fast: bool = False,
    scale_ratio: float = 1.0,
    heat_boxes: list[tuple[float, float, float, float]] | None = None,
) -> np.ndarray:
    """Audited & calibrated film & tactical color science applied consistently after base exposure/contrast."""
    lum = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
    sr = max(0.2, min(1.5, float(scale_ratio)))

    if preset == "nvg_p43":
        # Military Gen-3 P43 Green Phosphor: IR/starlight luminance stretch + local CLAHE + P43 phosphor curve
        ir_l = np.clip(0.38 * arr[:, :, 0] + 0.44 * arr[:, :, 1] + 0.18 * arr[:, :, 2], 0.0, 1.0)
        p2 = float(np.percentile(ir_l[:: max(1, ir_l.shape[0] // 48), :: max(1, ir_l.shape[1] // 48)], 2.0))
        ir_l = np.clip((ir_l - p2 * 0.7) / max(0.35, 1.0 - p2 * 0.7), 0.0, 1.0)
        l_u8 = (ir_l * 255.0).astype(np.uint8)
        clahe = cv2.createCLAHE(clipLimit=2.4 if fast else 3.1, tileGridSize=(8, 8))
        l_eq = clahe.apply(l_u8).astype(np.float32) / 255.0
        L = np.power(np.clip(0.35 * ir_l + 0.65 * l_eq, 0.0, 1.0), 0.80)
        r_ch = np.clip(0.22 * np.power(L, 1.15) + 0.12 * np.clip(L - 0.82, 0.0, 0.18) * 5.0, 0.0, 1.0)
        g_ch = np.clip(0.03 + 0.97 * np.power(L, 0.88), 0.0, 1.0)
        b_ch = np.clip(0.18 * np.power(L, 1.25) + 0.04 * L, 0.0, 1.0)
        return np.stack([r_ch, g_ch, b_ch], axis=-1).astype(np.float32)

    if preset == "wildlife_ir":
        # Wildlife Trailcam P45 White Phosphor: crisp monochrome IR with deep shadow amplification
        ir_l = np.clip(0.42 * arr[:, :, 0] + 0.40 * arr[:, :, 1] + 0.18 * arr[:, :, 2], 0.0, 1.0)
        p2 = float(np.percentile(ir_l[:: max(1, ir_l.shape[0] // 48), :: max(1, ir_l.shape[1] // 48)], 2.0))
        ir_l = np.clip((ir_l - p2 * 0.7) / max(0.35, 1.0 - p2 * 0.7), 0.0, 1.0)
        l_u8 = (ir_l * 255.0).astype(np.uint8)
        clahe = cv2.createCLAHE(clipLimit=2.6 if fast else 3.4, tileGridSize=(8, 8))
        l_eq = clahe.apply(l_u8).astype(np.float32) / 255.0
        L = np.power(np.clip(0.30 * ir_l + 0.70 * l_eq, 0.0, 1.0), 0.82)
        return np.clip(np.stack([L * 0.96, L * 0.99, L * 1.04], axis=-1), 0.0, 1.0).astype(np.float32)

    if preset == "flir_thermal":
        # Simulated FLIR MSX Ironbow Thermal Map: cool ambient baseline + warm biological / AI Sentry plumes + MSX edges
        h_a, w_a = lum.shape
        # Compress cold ambient structure into [0.06, 0.50] so bright walls do not trigger false "hot" spikes
        heat = 0.06 + 0.44 * np.power(np.clip(lum, 0.0, 1.0), 0.90)
        # Subtle warmth prior for skin-chromaticity tones (R > G > B) without overheating white walls
        skin_prior = np.clip((arr[:, :, 0] - arr[:, :, 2]) * 1.35, 0.0, 1.0) * np.clip(
            (arr[:, :, 0] - arr[:, :, 1]) * 1.10 + 0.20, 0.0, 1.0
        )
        heat = heat + 0.24 * skin_prior

        if heat_boxes:
            yy, xx = np.ogrid[0:h_a, 0:w_a]
            ny_g = yy.astype(np.float32) / max(1.0, float(h_a))
            nx_g = xx.astype(np.float32) / max(1.0, float(w_a))
            for bx in heat_boxes[:5]:
                if len(bx) != 4:
                    continue
                x0, y0, bw, bh = float(bx[0]), float(bx[1]), max(0.06, float(bx[2])), max(0.06, float(bx[3]))
                cx, cy = x0 + bw * 0.5, y0 + bh * 0.52
                rx, ry = bw * 0.68, bh * 0.74
                d2 = ((nx_g - cx) / rx) ** 2 + ((ny_g - cy) / ry) ** 2
                plume = np.exp(-d2 * 1.6).astype(np.float32)
                heat = np.maximum(heat, 0.48 + 0.48 * plume)

        heat_u8 = (np.clip(heat, 0.0, 1.0) * 255.0).astype(np.uint8)
        iron_bgr = cv2.applyColorMap(heat_u8, cv2.COLORMAP_INFERNO)
        iron_rgb = cv2.cvtColor(iron_bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        # MSX-style crisp high-pass luminance edge embossing
        sig_msx = max(0.7, 1.4 * sr)
        msx_edge = (lum - cv2.GaussianBlur(lum, (0, 0), sig_msx))[:, :, None]
        return np.clip(iron_rgb + msx_edge * 0.55, 0.0, 1.0).astype(np.float32)

    if preset == "kodak_94":
        shad = np.clip(1.0 - lum * 2.2, 0.0, 1.0)
        high = np.clip((lum - 0.52) / 0.48, 0.0, 1.0)
        out = arr * 0.96 + 0.018
        out[:, :, 0] += 0.036 * high - 0.008 * shad
        out[:, :, 1] += 0.014 * high + 0.004 * shad
        out[:, :, 2] += 0.018 * shad - 0.042 * high
        if not fast:
            # Strict specular halation (>0.86) avoids fogging sunlit walls in peach haze
            bright = np.clip((lum - 0.86) / 0.14, 0.0, 1.0) * arr[:, :, 0]
            if float(np.max(bright)) > 0.02:
                sig_h = max(0.8, max(3.5, (arr.shape[1] / sr) * 0.009) * sr)
                halo = cv2.GaussianBlur(bright.astype(np.float32), (0, 0), sig_h)
                out[:, :, 0] += halo * 0.12
                out[:, :, 1] += halo * 0.035
        return np.clip(out, 0.0, 1.0)

    if preset == "ccd_2002":
        high = np.clip((lum - 0.54) / 0.46, 0.0, 1.0)
        out = arr * (0.97 + 0.03 * lum[:, :, None]) if fast else np.power(np.clip(arr, 1e-4, 1.0), 1.03)
        out[:, :, 0] *= 0.965
        out[:, :, 1] = out[:, :, 1] * 1.01 + 0.010 * high
        out[:, :, 2] = out[:, :, 2] * 1.045 + 0.022 * high
        return np.clip(out, 0.0, 1.0)

    if preset == "ir_noir":
        # Wood-effect 940nm infrared silver halide monochrome + warm selenium split tone
        ir_l = np.clip(0.66 * arr[:, :, 0] + 0.25 * arr[:, :, 1] + 0.09 * arr[:, :, 2], 0.0, 1.0)
        ir_s = ir_l * ir_l * (3.0 - 2.0 * ir_l)
        ir_mix = 0.58 * ir_l + 0.42 * ir_s
        return np.clip(np.stack([ir_mix * 1.015, ir_mix * 1.00, ir_mix * 0.962], axis=-1), 0.0, 1.0)

    if preset == "polaroid_fade":
        # Balanced SX-70 / 600 dye curve: cool charcoal shadows + gentle cream pastel highs without haze
        shad = np.clip(1.0 - lum * 2.0, 0.0, 1.0)
        out = arr * 0.94 + 0.020
        out[:, :, 0] += 0.022 * (1.0 - shad) - 0.010 * shad
        out[:, :, 1] += 0.012 * shad + 0.008 * (1.0 - shad)
        out[:, :, 2] += 0.018 * shad - 0.026 * (1.0 - shad)
        return np.clip(out, 0.0, 1.0)

    if preset == "cyber_teal":
        # CineStill 800T: tungsten teal shadows, natural midtones, tight >0.88 red specular halation
        shad = np.clip(1.0 - lum * 1.9, 0.0, 1.0)
        high = np.clip((lum - 0.60) / 0.40, 0.0, 1.0)
        out = arr.copy()
        out[:, :, 0] += 0.045 * high - 0.052 * shad
        out[:, :, 1] += 0.026 * shad + 0.006 * high
        out[:, :, 2] += 0.088 * shad - 0.025 * high
        if not fast:
            bright = np.clip((lum - 0.88) / 0.12, 0.0, 1.0) * np.maximum(arr[:, :, 0], lum)
            if float(np.max(bright)) > 0.02:
                full_w_est = arr.shape[1] / sr
                sig_t = max(0.8, max(3.0, full_w_est * 0.007) * sr)
                sig_w = max(1.4, max(7.0, full_w_est * 0.016) * sr)
                tight_h = cv2.GaussianBlur(bright.astype(np.float32), (0, 0), sig_t)
                wide_h = cv2.GaussianBlur(bright.astype(np.float32), (0, 0), sig_w)
                halo = 0.65 * tight_h + 0.35 * wide_h
                out[:, :, 0] += halo * 0.24
                out[:, :, 1] += halo * 0.035
        return np.clip(out, 0.0, 1.0)

    if preset == "velvia_50":
        # Fuji Velvia slide film: rich green/red density + deep crisp toe
        out = arr.copy()
        out[:, :, 0] = np.clip(out[:, :, 0] * 1.03 - 0.010 * (1.0 - lum), 0.0, 1.0)
        out[:, :, 1] = np.clip(out[:, :, 1] * 1.04, 0.0, 1.0)
        out[:, :, 2] = np.clip(out[:, :, 2] * 1.02 + 0.010 * np.clip(lum - 0.4, 0.0, 0.6), 0.0, 1.0)
        return out

    if preset == "trix_400":
        # Kodak Tri-X 400 panchromatic black-and-white with steep midtone acutance
        bw = np.clip(0.42 * arr[:, :, 0] + 0.46 * arr[:, :, 1] + 0.12 * arr[:, :, 2], 0.0, 1.0)
        bw_s = bw * bw * (3.0 - 2.0 * bw)
        mix = 0.45 * bw + 0.55 * bw_s
        return np.stack([mix, mix, mix], axis=-1).astype(np.float32)

    return arr


def _fast_calibrate_and_curve_lut(
    rgb_u8: np.ndarray,
    cfg: dict[str, Any],
    hw_exp: int,
    ir_fix: bool,
) -> np.ndarray:
    """Sub-2ms OpenCV fused 256-entry 3-channel LUT for live preview:
    black-level subtraction + Shades-of-Gray L^4 AWB + Night-Sight tone curve + exposure/contrast/warmth.
    """
    h, w, _ = rgb_u8.shape
    step = max(1, min(h, w) // 72)
    sub = rgb_u8[::step, ::step].astype(np.float32) / 255.0
    ev_bias = float(hw_exp) * 0.85
    ev_target = float(np.clip(0.88 * (2.0 ** (ev_bias * 0.25)), 0.48, 0.96))

    p2 = np.percentile(sub, 2.0, axis=(0, 1))
    p2_min = float(np.min(p2))
    has_skewed_floor = (p2_min < 0.12) and ((float(np.max(p2)) - p2_min) > 0.025)
    offset = (np.clip(p2 - p2_min, 0.0, 0.25) * 0.96) if has_skewed_floor else np.zeros(3, dtype=np.float32)
    denom = np.maximum(1.0 - offset, 0.65)
    sub_c = np.clip((sub - offset) / denom, 0.0, 1.0)

    if ir_fix:
        purple_f = np.minimum(sub_c[:, :, 0], sub_c[:, :, 2]) - sub_c[:, :, 1]
        mask_mid = (np.max(sub_c, axis=2) > 0.04) & (np.max(sub_c, axis=2) < 0.72) & (purple_f < 0.05)
        pts = sub_c[mask_mid] if np.count_nonzero(mask_mid) > 60 else sub_c.reshape(-1, 3)
        lp = np.power(np.mean(np.power(np.maximum(pts, 1e-4), 4.0), axis=0), 1.0 / 4.0)
        gains = np.clip(float(np.mean(lp)) / np.maximum(lp, 1e-4), 0.65, 1.85)
        gains[0] *= 1.035
        gains[1] *= 0.955
        gains[2] *= 1.025
    else:
        gains = np.ones(3, dtype=np.float32)

    sub_wb = np.clip(sub_c * gains[None, None, :], 0.0, 1.0)
    lum_s = 0.299 * sub_wb[:, :, 0] + 0.587 * sub_wb[:, :, 1] + 0.114 * sub_wb[:, :, 2]
    p02 = float(np.percentile(lum_s, 1.5))
    p20 = float(np.percentile(lum_s, 20.0))
    p98 = float(np.percentile(lum_s, 98.5))

    x = np.linspace(0.0, 1.0, 256, dtype=np.float32)[:, None]
    lut = np.clip((x - offset[None, :]) / denom[None, :], 0.0, 1.0) * gains[None, :]
    if 0.005 < p02 < 0.09:
        lut = np.clip((lut - p02 * 0.65) / max(1.0 - p02 * 0.65, 0.8), 0.0, 1.0)
        p20 = max(0.0, (p20 - p02 * 0.65) / max(1.0 - p02 * 0.65, 0.8))
        p98 = max(0.04, (p98 - p02 * 0.65) / max(1.0 - p02 * 0.65, 0.8))
    if 0.03 < p98 < 0.82:
        lift = min(4.2, ev_target / max(p98, 0.06))
        k_comp = max(0.25, (lift - 1.0) * 0.45)
        lit = lut * lift
        lut = np.clip((lit * (1.0 + k_comp * 0.35)) / (1.0 + k_comp * lit), 0.0, 1.0)
    elif p20 < 0.25:
        s_back = min(0.75, max(0.15, (0.26 - p20) / 0.18 + ev_bias * 0.15))
        lut_lifted = np.power(np.clip(lut, 1e-4, 1.0), 0.62)
        w_sh = np.power(np.clip((0.55 - lut) / 0.48, 0.0, 1.0), 1.25)
        lut = np.clip(lut * (1.0 - s_back * w_sh) + lut_lifted * (s_back * w_sh), 0.0, 1.0)
    if abs(ev_bias) > 0.08:
        lut = np.clip(lut * (2.0 ** (ev_bias * 0.26)), 0.0, 1.0)

    # Fuse user exposure, highlights/shadows (approx per-channel curve), contrast, warmth in same 1D LUT!
    exp = float(cfg.get("exposure", 0)) / 50.0
    if abs(exp) > 1e-3:
        lut = np.clip(lut * (2.0 ** exp), 0.0, 1.0)
    hi = float(cfg.get("highlights", 0)) / 100.0
    sh = float(cfg.get("shadows", 0)) / 100.0
    if abs(hi) > 1e-3:
        m_hi = np.clip((lut - 0.52) / 0.48, 0.0, 1.0)
        lut = np.clip(lut + hi * 0.26 * (m_hi * m_hi), 0.0, 1.0)
    if abs(sh) > 1e-3:
        m_sh = np.clip((0.55 - lut) / 0.55, 0.0, 1.0)
        lut = np.clip(lut + sh * 0.28 * (m_sh * m_sh), 0.0, 1.0)
    con = 1.0 + float(cfg.get("contrast", 0)) / 125.0
    if abs(con - 1.0) > 1e-3:
        lut = np.clip((lut - 0.5) * con + 0.5, 0.0, 1.0)
    warm = float(cfg.get("warmth", 0)) / 400.0
    if abs(warm) > 1e-4:
        lut[:, 0] = np.clip(lut[:, 0] + warm, 0.0, 1.0)
        lut[:, 2] = np.clip(lut[:, 2] - warm, 0.0, 1.0)

    lut_u8 = (np.clip(lut, 0.0, 1.0) * 255.0).astype(np.uint8).reshape(256, 1, 3)
    return cv2.LUT(rgb_u8, lut_u8)


def _apply_hud_overlays(
    rgb_u8: np.ndarray,
    focus_peaking: bool = False,
    zebra: bool = False,
    preset: str = "",
) -> np.ndarray:
    """Optional real-time Focus Peaking, Zebra clipping & Tactical NVG/FLIR viewfinder reticle HUD."""
    is_tac = preset in ("nvg_p43", "flir_thermal")
    if not focus_peaking and not zebra and not is_tac:
        return rgb_u8
    out = rgb_u8.copy()
    gray = cv2.cvtColor(rgb_u8, cv2.COLOR_RGB2GRAY) if (focus_peaking or zebra) else None
    if focus_peaking and gray is not None:
        gx = cv2.Sobel(gray, cv2.CV_16S, 1, 0, ksize=3)
        gy = cv2.Sobel(gray, cv2.CV_16S, 0, 1, ksize=3)
        mag = cv2.convertScaleAbs(gx) + cv2.convertScaleAbs(gy)
        thresh = max(72, int(np.percentile(mag[::2, ::2], 94.5)))
        peak = mag > thresh
        out[peak, 0] = 32
        out[peak, 1] = 245
        out[peak, 2] = 255
    if zebra and gray is not None:
        clip = gray >= 244
        if np.any(clip):
            h, w = gray.shape
            yy, xx = np.ogrid[0:h, 0:w]
            stripe = (((xx + yy) // 5) & 1) == 0
            m = clip & stripe
            out[m, 0] = 255
            out[m, 1] = 75
            out[m, 2] = 75
    if preset == "nvg_p43":
        h, w, _ = out.shape
        cx, cy = w // 2, h // 2
        col = (90, 255, 130)
        g = max(8, min(w, h) // 24)
        cv2.line(out, (cx - g * 2, cy), (cx - g // 2, cy), col, 1, cv2.LINE_AA)
        cv2.line(out, (cx + g // 2, cy), (cx + g * 2, cy), col, 1, cv2.LINE_AA)
        cv2.line(out, (cx, cy - g * 2), (cx, cy - g // 2), col, 1, cv2.LINE_AA)
        cv2.line(out, (cx, cy + g // 2), (cx, cy + g * 2), col, 1, cv2.LINE_AA)
        cv2.putText(out, "NVG P43 // IR PASS", (12, 22), cv2.FONT_HERSHEY_SIMPLEX, 0.46, col, 1, cv2.LINE_AA)
    elif preset == "flir_thermal":
        h, w, _ = out.shape
        cx, cy = w // 2, h // 2
        col = (255, 225, 120)
        r = max(10, min(w, h) // 18)
        cv2.circle(out, (cx, cy), r, col, 1, cv2.LINE_AA)
        cv2.line(out, (cx - r - 6, cy), (cx - 4, cy), col, 1, cv2.LINE_AA)
        cv2.line(out, (cx + 4, cy), (cx + r + 6, cy), col, 1, cv2.LINE_AA)
        cv2.putText(out, "AI THERMAL (SIMULATED MSX)", (12, 22), cv2.FONT_HERSHEY_SIMPLEX, 0.44, col, 1, cv2.LINE_AA)
    return out


def _process_preview_fast_rgb_u8(
    arr_u8: np.ndarray,
    edit: dict[str, Any],
    hw_exp: int = 0,
    focus_peaking: bool = False,
    zebra: bool = False,
    heat_boxes: list[tuple[float, float, float, float]] | None = None,
) -> np.ndarray:
    """Ultra-fast ~10-16 ms preview pipeline bypassing PIL creation & redundant float32 allocations."""
    preset = str(edit.get("preset", "pixel_hdr"))
    ir_fix = bool(edit.get("ir_fix", True))

    rgb = _fast_calibrate_and_curve_lut(arr_u8, edit, hw_exp=hw_exp, ir_fix=ir_fix)
    if float(edit.get("undistort", 0)) > 0:
        rgb = undistort_rgb(rgb, float(edit["undistort"]), high_quality=False)

    rot_deg = int(edit.get("rotate", 0)) % 360
    if rot_deg in (90, 180, 270):
        rgb = np.ascontiguousarray(np.rot90(rgb, k=(360 - rot_deg) // 90))
    rgb = _apply_aspect_crop(rgb, str(edit.get("aspect", "4:3")))

    # Saturation in OpenCV HSV only if shifted cleanly (skip when B&W / Tactical handles palette)
    sat_val = float(edit.get("saturation", 0))
    if preset not in ("ir_noir", "trix_400", "nvg_p43", "wildlife_ir", "flir_thermal") and abs(sat_val) > 1.0:
        hsv = cv2.cvtColor(rgb, cv2.COLOR_RGB2HSV).astype(np.float32)
        hsv[:, :, 1] = np.clip(hsv[:, :, 1] * max(0.0, 1.0 + sat_val / 100.0), 0.0, 255.0)
        rgb = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2RGB)

    if preset in ("kodak_94", "ccd_2002", "ir_noir", "polaroid_fade", "cyber_teal", "velvia_50", "trix_400", "nvg_p43", "wildlife_ir", "flir_thermal"):
        rgb = (np.clip(_apply_film_grade(rgb.astype(np.float32) / 255.0, preset, fast=True, heat_boxes=heat_boxes), 0.0, 1.0) * 255.0).astype(np.uint8)
    elif preset == "doc_scan":
        rgb = (np.clip(_apply_doc_flatten(rgb.astype(np.float32) / 255.0), 0.0, 1.0) * 255.0).astype(np.uint8)

    vig = float(edit.get("vignette", 0)) / 100.0
    if vig > 0.02:
        rgb = _apply_vignette(rgb, vig)

    if focus_peaking or zebra or preset in ("nvg_p43", "flir_thermal"):
        rgb = _apply_hud_overlays(rgb, focus_peaking=focus_peaking, zebra=zebra, preset=preset)

    if edit.get("date_stamp"):
        h_r, w_r, _ = rgb.shape
        stamp = _dt.datetime.now().strftime("'%y %m %d")
        f_scale = max(0.45, min(w_r, h_r) / 680.0)
        thk = max(1, int(round(f_scale * 2.0)))
        (tw, th), _ = cv2.getTextSize(stamp, cv2.FONT_HERSHEY_SIMPLEX, f_scale, thk)
        px = max(10, w_r - int(w_r * 0.04) - tw)
        py = max(th + 8, h_r - int(h_r * 0.04))
        cv2.putText(rgb, stamp, (px + 1, py + 1), cv2.FONT_HERSHEY_SIMPLEX, f_scale, (28, 8, 0), thk + 1, cv2.LINE_AA)
        cv2.putText(rgb, stamp, (px, py), cv2.FONT_HERSHEY_SIMPLEX, f_scale, (255, 142, 42), thk, cv2.LINE_AA)
    return rgb


def apply_geometry_and_crop_arr(
    arr: np.ndarray,
    undistort_pct: float = 0.0,
    rotate_deg: int = 0,
    aspect: str = "4:3",
    high_quality: bool = True,
) -> np.ndarray:
    """Canonical geometry stage shared verbatim across Stage B preview, full render, and raw_aligned wipe."""
    out = arr
    if float(undistort_pct) > 0:
        out = undistort_rgb(out, float(undistort_pct), high_quality=high_quality)
    rot_deg = int(rotate_deg) % 360
    if rot_deg in (90, 180, 270):
        out = np.ascontiguousarray(np.rot90(out, k=(360 - rot_deg) // 90))
    return _apply_aspect_crop(out, str(aspect or "4:3"))


def _resolve_ai_quality(cfg: dict[str, Any], allow_ultra: bool = False) -> str:
    if not bool(cfg.get("rtx_ai", True)):
        return "fast"
    q = str(cfg.get("ai_quality") or "").lower()
    if q in ("fast", "balanced", "ultra"):
        return "ultra" if (q == "ultra" and allow_ultra) else ("balanced" if q == "ultra" else q)
    # Explicit legacy super_res=True only promotes to ultra when caller opted in (Darkroom 2x button)
    if allow_ultra and bool(cfg.get("super_res", False)):
        return "ultra"
    return "balanced"


def prepare_stage_a_f32(
    arr_u8: np.ndarray,
    hw_exp: int = 0,
    ir_fix: bool = True,
    use_dncnn: bool = True,
) -> tuple[np.ndarray, bool]:
    """Stage A (slider-invariant): FPN dark-cal, DnCNN denoise, sensor calibration & backlit fusion."""
    arr = arr_u8.astype(np.float32) / 255.0
    ev_bias = float(hw_exp) * 0.85
    arr = _apply_dark_calibration(arr)
    pre_dn = False
    if use_dncnn and 120 <= arr.shape[0] and 120 <= arr.shape[1] <= 2400:
        arr = _run_dncnn_denoise(arr, force=True, default_mix=0.72)
        pre_dn = True
    arr = _auto_calibrate_sensor(
        arr,
        skip_dark=True,
        ev_bias=ev_bias,
        keep_ir_spectrum=(not ir_fix),
    )
    if ir_fix:
        arr = _apply_backlit_hdr_fusion(arr)
    return np.clip(arr, 0.0, 1.0).astype(np.float32), pre_dn


def apply_stage_b_grade_f32(
    stage_a_arr: np.ndarray,
    cfg: dict[str, Any],
    full_w: int,
    is_preview: bool = False,
    pre_denoised: bool = True,
    allow_ultra: bool = False,
    face_box: tuple[float, float, float, float] | None = None,
    seed_bytes: bytes = b"charm",
) -> Image.Image:
    """Stage B: Unified float32 color/tone/geometry pipeline shared verbatim by 720px /preview and /edit."""
    arr = stage_a_arr
    preset = str(cfg.get("preset", "pixel_hdr"))
    scale_ratio = float(arr.shape[1]) / max(1.0, float(full_w))
    pre_crop_w = int(full_w)
    ai_q = _resolve_ai_quality(cfg, allow_ultra=allow_ultra)

    # 1. Optical undistortion, orientation & aspect crop
    arr = apply_geometry_and_crop_arr(
        arr,
        undistort_pct=float(cfg.get("undistort", 0)),
        rotate_deg=int(cfg.get("rotate", 0)),
        aspect=str(cfg.get("aspect", "4:3")),
        high_quality=not is_preview,
    )
    scale_ratio = float(arr.shape[1]) / max(1.0, float(pre_crop_w))

    # 2. Subject Focus Bokeh (proportional kernel) or Document Flat Illumination
    if bool(cfg.get("focus_mode", False)):
        fbox = face_box if face_box is not None else _detect_subject_box(arr)
        sigma_b = max(1.2, min(arr.shape[0], arr.shape[1]) * 0.017)
        cx, cy, rx, ry = fbox if fbox is not None else (0.5, 0.44, 0.28, 0.34)
        hh, ww, _ = arr.shape
        yy, xx = np.ogrid[0:hh, 0:ww]
        nx = (xx.astype(np.float32) / max(1.0, ww - 1) - cx) / max(0.14, rx)
        ny = (yy.astype(np.float32) / max(1.0, hh - 1) - cy) / max(0.16, ry)
        dist = np.sqrt(nx * nx + ny * ny)
        blur_w = np.clip((dist - 0.85) / 0.85, 0.0, 1.0) ** 1.3
        bg = cv2.GaussianBlur(arr, (0, 0), sigma_b)
        arr = arr * (1.0 - blur_w[:, :, None]) + bg * blur_w[:, :, None]
        fg_w = 1.0 - blur_w
        detail_b = arr - cv2.GaussianBlur(arr, (0, 0), max(0.6, 1.4 * scale_ratio))
        arr = np.clip(arr + detail_b * (0.24 * fg_w[:, :, None]), 0.0, 1.0).astype(np.float32)

    if preset == "doc_scan":
        arr = _apply_doc_flatten(arr)

    # 3. Core Exposure, Highlight/Shadow Recovery, Contrast, Saturation & Warmth (exact float32)
    exp = float(cfg.get("exposure", 0)) / 50.0
    if abs(exp) > 1e-3:
        arr = np.clip(arr * (2.0 ** exp), 0.0, 1.0)

    lum = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
    hi = float(cfg.get("highlights", 0)) / 100.0
    sh = float(cfg.get("shadows", 0)) / 100.0
    lum_adj = lum.copy()
    if abs(hi) > 1e-3:
        m_hi = np.clip((lum - 0.52) / 0.48, 0.0, 1.0)
        mask_hi = m_hi * np.sqrt(m_hi)
        lum_adj = np.clip(lum_adj + hi * 0.30 * mask_hi, 0.0, 1.0)
    if abs(sh) > 1e-3:
        m_sh = np.clip((0.55 - lum) / 0.55, 0.0, 1.0)
        mask_sh = m_sh * np.sqrt(m_sh)
        lum_adj = np.clip(lum_adj + sh * 0.34 * mask_sh, 0.0, 1.0)
    if np.any(np.abs(lum_adj - lum) > 1e-5):
        ratio = np.clip((lum_adj + 0.055) / (lum + 0.055), 0.35, 2.25)
        scaled = arr * ratio[:, :, None]
        rem = (lum_adj - lum * ratio)[:, :, None]
        arr = np.clip(scaled + rem, 0.0, 1.0)
    if sh > 0.02:
        lum_post = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
        cw = np.clip((lum - 0.015) / 0.065, 0.28, 1.0)[:, :, None]
        arr = np.clip(lum_post[:, :, None] + (arr - lum_post[:, :, None]) * cw, 0.0, 1.0)

    if preset == "pixel_hdr":
        arr = _apply_clahe_lab(arr, 0.28)

    con = 1.0 + float(cfg.get("contrast", 0)) / 125.0
    if abs(con - 1.0) > 1e-3:
        arr = np.clip((arr - 0.5) * con + 0.5, 0.0, 1.0)

    sat = 1.0 + float(cfg.get("saturation", 0)) / 100.0
    if preset not in ("ir_noir", "trix_400", "nvg_p43", "wildlife_ir", "flir_thermal") and abs(sat - 1.0) > 1e-3:
        l2 = (0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2])[:, :, None]
        arr = np.clip(l2 + (arr - l2) * max(0.0, sat), 0.0, 1.0)

    warm = float(cfg.get("warmth", 0)) / 400.0
    if abs(warm) > 1e-4:
        arr[:, :, 0] = np.clip(arr[:, :, 0] + warm, 0.0, 1.0)
        arr[:, :, 2] = np.clip(arr[:, :, 2] - warm, 0.0, 1.0)

    # 3b. Film Stock Color Science / Halation / Tactical Night-Thermal (resolution-scaled)
    hb: list[tuple[float, float, float, float]] | None = None
    if preset == "flir_thermal":
        sb = face_box if face_box is not None else _detect_subject_box(arr)
        if sb is not None:
            hb = [(max(0.0, sb[0] - sb[2] * 0.35), max(0.0, sb[1] - sb[3] * 0.40), sb[2] * 0.7, sb[3] * 0.8)]
    arr = _apply_film_grade(arr, preset, fast=False, scale_ratio=scale_ratio, heat_boxes=hb)

    # 4. Explicit Ultra 2x Super-Res ONLY when requested on full-res save (RealESR demoted from auto!)
    rtx_used = pre_denoised
    if not is_preview and arr.shape[0] >= 120 and arr.shape[1] >= 120:
        if ai_q == "ultra" and _get_rtx_session() is not None:
            arr = _apply_rtx_ai(arr, super_res=True, pre_denoised=pre_denoised)
            rtx_used = True
            scale_ratio = float(arr.shape[1]) / max(1.0, float(pre_crop_w))
        elif not pre_denoised and ai_q != "fast":
            bgr_u8 = cv2.cvtColor((np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8), cv2.COLOR_RGB2BGR)
            den_bgr = cv2.fastNlMeansDenoisingColored(bgr_u8, None, 2.0, 14.0, 5, 13)
            lab_s = cv2.cvtColor(bgr_u8, cv2.COLOR_BGR2LAB)
            lab_d = cv2.cvtColor(den_bgr, cv2.COLOR_BGR2LAB)
            l_mix = cv2.addWeighted(lab_s[:, :, 0], 0.72, lab_d[:, :, 0], 0.28, 0)
            arr = cv2.cvtColor(cv2.merge([l_mix, lab_d[:, :, 1], lab_d[:, :, 2]]), cv2.COLOR_LAB2RGB).astype(np.float32) / 255.0

    # 5. Optical Finish: Vignette, resolution-scaled sharpen, organic grain
    vig = float(cfg.get("vignette", 0)) / 100.0
    arr = _apply_vignette(arr, vig)

    sharp = float(cfg.get("sharpness", 0))
    if sharp > 2:
        blur = cv2.GaussianBlur(arr, (0, 0), max(0.5, 1.15 * scale_ratio))
        detail = arr - blur
        lum_edge = 0.299 * arr[:, :, 0] + 0.587 * arr[:, :, 1] + 0.114 * arr[:, :, 2]
        gx = cv2.Sobel(lum_edge, cv2.CV_32F, 1, 0, ksize=3)
        gy = cv2.Sobel(lum_edge, cv2.CV_32F, 0, 1, ksize=3)
        grad = np.sqrt(gx * gx + gy * gy)
        edge_w = cv2.GaussianBlur(np.clip(grad * 3.5, 0.10, 1.0), (0, 0), max(0.5, 1.2 * scale_ratio))
        shadow_w = np.clip((lum_edge - 0.08) / 0.22, 0.15, 1.0)
        gain = (sharp / 100.0) * (0.36 if rtx_used else 0.72)
        arr = np.clip(arr + detail * (gain * edge_w * shadow_w)[:, :, None], 0.0, 1.0)
        hh_s, ww_s = arr.shape[:2]
        half_arr = cv2.resize(arr, (max(32, ww_s // 2), max(32, hh_s // 2)), interpolation=cv2.INTER_AREA)
        half_blur = cv2.GaussianBlur(half_arr, (0, 0), max(0.8, 4.5 * scale_ratio))
        mid_blur = cv2.resize(half_blur, (ww_s, hh_s), interpolation=cv2.INTER_LINEAR)
        mid_w = (np.clip((lum_edge - 0.14) / 0.16, 0.0, 1.0) * np.clip((0.88 - lum_edge) / 0.18, 0.0, 1.0))[:, :, None]
        arr = np.clip(arr + (arr - mid_blur) * (0.14 * mid_w), 0.0, 1.0)

    grain = float(cfg.get("grain", 0)) / 100.0
    if grain > 0.01:
        seed = int(zlib.adler32(seed_bytes) & 0xFFFFFFFF)
        amp = 0.055 * grain * (float(np.sqrt(max(0.25, scale_ratio))) if is_preview else 1.0)
        sig_step = max(35, int(round(max(0.35, 0.55 * scale_ratio) * 100)))
        unit_n = _grain_unit_map(arr.shape[0], arr.shape[1], seed, sig_step)
        arr = np.clip(arr + unit_n * amp, 0.0, 1.0)

    im = Image.fromarray((np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8), mode="RGB")

    if cfg.get("date_stamp"):
        im = _draw_date_stamp(im)
    if cfg.get("frame_style", "none") != "none":
        im = _apply_frame(im, str(cfg["frame_style"]))

    return im


def process_array(
    arr_u8: np.ndarray,
    edit: dict[str, Any] | None = None,
    preview_fast: bool = False,
    hw_exp: int = 0,
    focus_peaking: bool = False,
    zebra: bool = False,
    allow_ultra: bool = False,
) -> Image.Image:
    cfg = merge_edit(edit)
    if preview_fast:
        rgb_u8 = _process_preview_fast_rgb_u8(
            arr_u8,
            cfg,
            hw_exp=hw_exp,
            focus_peaking=focus_peaking,
            zebra=zebra,
        )
        return Image.fromarray(rgb_u8, mode="RGB")

    ir_fix = bool(cfg.get("ir_fix", True))
    ai_q = _resolve_ai_quality(cfg, allow_ultra=allow_ultra)
    stage_a, pre_dn = prepare_stage_a_f32(
        arr_u8,
        hw_exp=hw_exp,
        ir_fix=ir_fix,
        use_dncnn=(ai_q in ("balanced", "ultra")),
    )
    return apply_stage_b_grade_f32(
        stage_a,
        cfg,
        full_w=arr_u8.shape[1],
        is_preview=False,
        pre_denoised=pre_dn,
        allow_ultra=allow_ultra,
        seed_bytes=arr_u8[:16, :16].tobytes(),
    )


def _decode_rgb_u8(raw_jpeg_bytes: bytes) -> np.ndarray:
    buf = np.frombuffer(raw_jpeg_bytes.rstrip(b"\x00"), dtype=np.uint8)
    bgr = cv2.imdecode(buf, cv2.IMREAD_COLOR)
    if bgr is not None and bgr.size > 0:
        return cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
    return np.asarray(Image.open(io.BytesIO(raw_jpeg_bytes)).convert("RGB"))


def make_thumbnail_jpeg(img_bytes: bytes, max_w: int = 320, quality: int = 84) -> bytes:
    """Create crisp ~12 KB 320px thumbnail JPEG for Contact Sheet cards."""
    arr_u8 = _decode_rgb_u8(img_bytes)
    h, w, _ = arr_u8.shape
    if w > max_w:
        nh = max(1, int(round(h * (max_w / w))))
        arr_u8 = cv2.resize(arr_u8, (max_w, nh), interpolation=cv2.INTER_AREA)
    ok, enc = cv2.imencode(".jpg", cv2.cvtColor(arr_u8, cv2.COLOR_RGB2BGR), [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if ok:
        return enc.tobytes()
    buf = io.BytesIO()
    Image.fromarray(arr_u8, mode="RGB").save(buf, format="JPEG", quality=quality)
    return buf.getvalue()


def make_raw_aligned_jpeg(raw_jpeg_bytes: bytes, edit: dict[str, Any] | None = None, max_w: int = 1600) -> bytes:
    """Apply ONLY undistort + rotate + aspect crop to orig.jpg so Darkroom Wipe aligns pixel-for-pixel."""
    cfg = merge_edit(edit)
    arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
    h, w, _ = arr_u8.shape
    if w > max_w:
        nh = max(1, int(round(h * (max_w / w))))
        arr_u8 = cv2.resize(arr_u8, (max_w, nh), interpolation=cv2.INTER_AREA)
    aligned = apply_geometry_and_crop_arr(
        arr_u8,
        undistort_pct=float(cfg.get("undistort", 0)),
        rotate_deg=int(cfg.get("rotate", 0)),
        aspect=str(cfg.get("aspect", "4:3")),
        high_quality=False,
    )
    ok, enc = cv2.imencode(".jpg", cv2.cvtColor(aligned, cv2.COLOR_RGB2BGR), [int(cv2.IMWRITE_JPEG_QUALITY), 90])
    if ok:
        return enc.tobytes()
    buf = io.BytesIO()
    Image.fromarray(aligned, mode="RGB").save(buf, format="JPEG", quality=90)
    return buf.getvalue()


def build_stage_a_master_bytes(
    raw_jpeg_bytes: bytes,
    hw_exp: int = 0,
    ir_fix: bool = True,
    use_dncnn: bool = True,
) -> tuple[bytes, np.ndarray, bool]:
    """Compute Stage A calibrated/denoised master and encode lossless-grade 4:4:4 JPEG."""
    arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
    stage_a_f32, pre_dn = prepare_stage_a_f32(arr_u8, hw_exp=hw_exp, ir_fix=ir_fix, use_dncnn=use_dncnn)
    rgb_u8 = (np.clip(stage_a_f32, 0.0, 1.0) * 255.0).astype(np.uint8)
    buf = io.BytesIO()
    Image.fromarray(rgb_u8, mode="RGB").save(buf, format="JPEG", quality=98, subsampling=0)
    return buf.getvalue(), stage_a_f32, pre_dn


def render_darkroom_preview_jpeg(
    pid: str,
    cache_tag: str,
    raw_orig_bytes: bytes,
    master_clean_bytes: bytes | None,
    edit: dict[str, Any] | None = None,
    hw_exp: int = 0,
    max_edge: int = 720,
) -> bytes:
    """Render <30 ms Darkroom live slider preview using unified Stage B float32 engine over 720px LRU."""
    cfg = merge_edit(edit)
    ir_fix = bool(cfg.get("ir_fix", True))
    key = (pid, cache_tag, ir_fix, master_clean_bytes is not None)

    with _DARKROOM_LRU_LOCK:
        cached = _DARKROOM_PREVIEW_LRU.get(key)
        if cached is not None:
            _DARKROOM_PREVIEW_LRU.move_to_end(key)

    if cached is None:
        if master_clean_bytes is not None:
            full_u8 = _decode_rgb_u8(master_clean_bytes)
            full_w = int(full_u8.shape[1])
            fh, fw, _ = full_u8.shape
            if max(fh, fw) > max_edge:
                sc = max_edge / float(max(fh, fw))
                small_u8 = cv2.resize(full_u8, (max(64, int(round(fw * sc))), max(64, int(round(fh * sc)))), interpolation=cv2.INTER_AREA)
            else:
                small_u8 = full_u8
            base_720 = small_u8.astype(np.float32) / 255.0
            seed = full_u8[:16, :16].tobytes()
        else:
            # Backward-compatible Stage A calibration at 720px for legacy captures without master_clean.jpg
            orig_u8 = _decode_rgb_u8(raw_orig_bytes)
            fh, fw, _ = orig_u8.shape
            full_w = int(fw)
            if max(fh, fw) > max_edge:
                sc = max_edge / float(max(fh, fw))
                small_u8 = cv2.resize(orig_u8, (max(64, int(round(fw * sc))), max(64, int(round(fh * sc)))), interpolation=cv2.INTER_AREA)
            else:
                small_u8 = orig_u8
            base_720, _ = prepare_stage_a_f32(small_u8, hw_exp=hw_exp, ir_fix=ir_fix, use_dncnn=False)
            seed = orig_u8[:16, :16].tobytes()
        with _DARKROOM_LRU_LOCK:
            _DARKROOM_PREVIEW_LRU[key] = (base_720, full_w, seed)
            _DARKROOM_PREVIEW_LRU.move_to_end(key)
            while len(_DARKROOM_PREVIEW_LRU) > _DARKROOM_LRU_MAX:
                _DARKROOM_PREVIEW_LRU.popitem(last=False)
    else:
        base_720, full_w, seed = cached

    im = apply_stage_b_grade_f32(
        base_720.copy(),
        cfg,
        full_w=full_w,
        is_preview=True,
        pre_denoised=True,
        allow_ultra=False,
        seed_bytes=seed,
    )
    rgb_out = np.asarray(im)
    ok, enc = cv2.imencode(".jpg", cv2.cvtColor(rgb_out, cv2.COLOR_RGB2BGR), [int(cv2.IMWRITE_JPEG_QUALITY), 88])
    if ok:
        return enc.tobytes()
    buf = io.BytesIO()
    im.save(buf, format="JPEG", quality=88)
    return buf.getvalue()


def render_jpeg_with_rgb(
    raw_jpeg_bytes: bytes,
    edit: dict[str, Any] | None = None,
    preview_max_w: int | None = None,
    hw_exp: int = 0,
    fast_snap: bool = False,
    focus_peaking: bool = False,
    zebra: bool = False,
    master_clean_bytes: bytes | None = None,
    allow_ultra: bool = False,
    heat_boxes: list[tuple[float, float, float, float]] | None = None,
    preview_quality: int | None = None,
) -> tuple[bytes, np.ndarray]:
    """Render JPEG and also return RGB uint8 array so callers skip redundant decoding for metrics."""
    cfg = merge_edit(edit)
    fast = (preview_max_w is not None) or fast_snap

    if fast:
        arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
        h, w, _ = arr_u8.shape
        cap_w = preview_max_w if preview_max_w is not None else 1024
        if cap_w and w > cap_w:
            nh = max(1, int(h * (cap_w / w)))
            arr_u8 = cv2.resize(arr_u8, (cap_w, nh), interpolation=cv2.INTER_AREA)
        rgb_u8 = _process_preview_fast_rgb_u8(
            arr_u8,
            cfg,
            hw_exp=hw_exp,
            focus_peaking=focus_peaking,
            zebra=zebra,
            heat_boxes=heat_boxes,
        )
        q = int(preview_quality) if preview_quality is not None else (82 if preview_max_w is not None else 90)
        q = max(40, min(96, q))
        ok, enc = cv2.imencode(".jpg", cv2.cvtColor(rgb_u8, cv2.COLOR_RGB2BGR), [int(cv2.IMWRITE_JPEG_QUALITY), q])
        if ok:
            return enc.tobytes(), rgb_u8
        buf = io.BytesIO()
        Image.fromarray(rgb_u8, mode="RGB").save(buf, format="JPEG", quality=92, subsampling=0)
        return buf.getvalue(), rgb_u8

    if master_clean_bytes is not None:
        stage_a_u8 = _decode_rgb_u8(master_clean_bytes)
        out = apply_stage_b_grade_f32(
            stage_a_u8.astype(np.float32) / 255.0,
            cfg,
            full_w=stage_a_u8.shape[1],
            is_preview=False,
            pre_denoised=True,
            allow_ultra=allow_ultra,
            seed_bytes=stage_a_u8[:16, :16].tobytes(),
        )
    else:
        arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
        out = process_array(arr_u8, edit=cfg, preview_fast=False, hw_exp=hw_exp, allow_ultra=allow_ultra)

    rgb_u8 = np.asarray(out)
    buf = io.BytesIO()
    out.save(buf, format="JPEG", quality=96, subsampling=0, optimize=True)
    return buf.getvalue(), rgb_u8


def render_jpeg(
    raw_jpeg_bytes: bytes,
    edit: dict[str, Any] | None = None,
    preview_max_w: int | None = None,
    hw_exp: int = 0,
    fast_snap: bool = False,
    focus_peaking: bool = False,
    zebra: bool = False,
    heat_boxes: list[tuple[float, float, float, float]] | None = None,
    preview_quality: int | None = None,
) -> bytes:
    jpg, _ = render_jpeg_with_rgb(
        raw_jpeg_bytes,
        edit=edit,
        preview_max_w=preview_max_w,
        hw_exp=hw_exp,
        fast_snap=fast_snap,
        focus_peaking=focus_peaking,
        zebra=zebra,
        heat_boxes=heat_boxes,
        preview_quality=preview_quality,
    )
    return jpg


def detect_focus_overlay(raw_jpeg_bytes: bytes, rotate_deg: int = 0, aspect: str = "4:3") -> list[float] | None:
    try:
        arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
        rot = int(rotate_deg) % 360
        if rot in (90, 180, 270):
            arr_u8 = np.ascontiguousarray(np.rot90(arr_u8, k=(360 - rot) // 90))
        arr_c = _apply_aspect_crop(arr_u8, aspect)
        box = _detect_subject_box(arr_c)
        return [round(float(v), 3) for v in box] if box is not None else None
    except Exception:
        return None


def _fft_shift(ref_gray: np.ndarray, mov_gray: np.ndarray, max_shift: int = 24) -> tuple[int, int]:
    f1 = np.fft.fft2(ref_gray)
    f2 = np.fft.fft2(mov_gray)
    cross = f1 * np.conj(f2)
    cross /= np.maximum(np.abs(cross), 1e-8)
    corr = np.fft.ifft2(cross).real
    h, w = corr.shape
    iy, ix = np.unravel_index(np.unravel_index(np.argmax(corr), corr.shape) if False else np.argmax(corr), corr.shape)
    dy = int(iy if iy <= h // 2 else iy - h)
    dx = int(ix if ix <= w // 2 else ix - w)
    if abs(dy) > max_shift or abs(dx) > max_shift:
        return 0, 0
    return dy, dx


def _ecc_align_with_warp(ref: np.ndarray, cur: np.ndarray) -> tuple[np.ndarray, list[float], np.ndarray]:
    h, w, _ = ref.shape
    scale = min(1.0, 360.0 / max(h, w))
    sh, sw = max(32, int(h * scale)), max(32, int(w * scale))
    ref_g = cv2.resize(cv2.cvtColor(ref, cv2.COLOR_RGB2GRAY), (sw, sh), interpolation=cv2.INTER_AREA)
    cur_g = cv2.resize(cv2.cvtColor(cur, cv2.COLOR_RGB2GRAY), (sw, sh), interpolation=cv2.INTER_AREA)

    warp = np.eye(2, 3, dtype=np.float32)
    criteria = (cv2.TERM_CRITERIA_EPS | cv2.TERM_CRITERIA_COUNT, 35, 1e-4)
    try:
        _, warp_small = cv2.findTransformECC(ref_g, cur_g, warp, cv2.MOTION_EUCLIDEAN, criteria)
        warp_full = warp_small.copy()
        warp_full[0, 2] /= scale
        warp_full[1, 2] /= scale
        if abs(warp_full[0, 2]) <= 48.0 and abs(warp_full[1, 2]) <= 48.0:
            aligned = cv2.warpAffine(
                cur,
                warp_full,
                (w, h),
                flags=cv2.INTER_CUBIC + cv2.WARP_INVERSE_MAP,
                borderMode=cv2.BORDER_REPLICATE,
            )
            return aligned, [round(float(warp_full[1, 2]), 2), round(float(warp_full[0, 2]), 2)], warp_full
    except cv2.error:
        pass

    ph, pw = min(256, h), min(256, w)
    y0, x0 = (h - ph) // 2, (w - pw) // 2
    ref_patch = ref[y0 : y0 + ph, x0 : x0 + pw].mean(axis=2)
    cur_patch = cur[y0 : y0 + ph, x0 : x0 + pw].mean(axis=2)
    dy, dx = _fft_shift(ref_patch, cur_patch)
    warp_fft = np.array([[1.0, 0.0, float(-dx)], [0.0, 1.0, float(-dy)]], dtype=np.float32)
    aligned = np.roll(cur, shift=(dy, dx), axis=(0, 1))
    return aligned, [float(dy), float(dx)], warp_fft


def _drizzle_2x_gather(
    ref: np.ndarray,
    frames_and_warps: list[tuple[np.ndarray, np.ndarray | None, float, np.ndarray | None]],
    sigma_n: float = 0.36,
    sigma_t: float = 0.62,
) -> np.ndarray:
    h, w, _ = ref.shape
    out_h, out_w = h * 2, w * 2

    gray = 0.299 * ref[:, :, 0] + 0.587 * ref[:, :, 1] + 0.114 * ref[:, :, 2]
    gray_s = cv2.GaussianBlur(gray, (5, 5), 1.0)
    gx = cv2.Sobel(gray_s, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(gray_s, cv2.CV_32F, 0, 1, ksize=3)
    gxx = cv2.boxFilter(gx * gx, -1, (5, 5))
    gyy = cv2.boxFilter(gy * gy, -1, (5, 5))
    gxy = cv2.boxFilter(gx * gy, -1, (5, 5))
    diff = gxx - gyy
    disc = np.sqrt(np.maximum(0.0, diff * diff + 4.0 * gxy * gxy))
    coh = np.clip(disc / (gxx + gyy + 1e-6), 0.0, 1.0)
    ang = 0.5 * np.arctan2(2.0 * gxy, diff)
    nx_ref = np.cos(ang).astype(np.float32)
    ny_ref = np.sin(ang).astype(np.float32)

    blend = coh * coh
    sig_n = 0.48 * (1.0 - blend) + sigma_n * blend
    sig_t = 0.48 * (1.0 - blend) + sigma_t * blend
    neg_inv_2sn2 = (-0.5 / (sig_n * sig_n)).astype(np.float32)
    neg_inv_2st2 = (-0.5 / (sig_t * sig_t)).astype(np.float32)

    prepped: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []
    ident = np.array([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float32)
    for frm, warp_inv, f_weight, aligned in frames_and_warps:
        if warp_inv is None or aligned is None:
            rob = np.full((h, w), float(f_weight), dtype=np.float32)
            M = ident
        else:
            diff_im = cv2.blur(np.mean(np.abs(aligned - ref), axis=2), (5, 5))
            rob = (np.exp(-((diff_im / 0.055) ** 2)) * float(f_weight)).astype(np.float32)
            M = warp_inv.astype(np.float32)
        prepped.append((frm.reshape(-1, 3), M, rob))

    out = np.empty((out_h, out_w, 3), dtype=np.float32)
    xs_out = np.arange(out_w, dtype=np.float32)
    xr_1d = (xs_out + 0.5) * 0.5 - 0.5
    ixr_1d = np.clip(np.rint(xr_1d).astype(np.int32), 0, w - 1)

    strip = 240
    for y_start in range(0, out_h, strip):
        y_end = min(out_h, y_start + strip)
        sh = y_end - y_start
        ys_out = np.arange(y_start, y_end, dtype=np.float32)
        yr_1d = (ys_out + 0.5) * 0.5 - 0.5
        iyr_1d = np.clip(np.rint(yr_1d).astype(np.int32), 0, h - 1)

        nx = nx_ref[iyr_1d[:, None], ixr_1d[None, :]]
        ny = ny_ref[iyr_1d[:, None], ixr_1d[None, :]]
        isn2 = neg_inv_2sn2[iyr_1d[:, None], ixr_1d[None, :]]
        ist2 = neg_inv_2st2[iyr_1d[:, None], ixr_1d[None, :]]

        acc_rgb = np.zeros((sh, out_w, 3), dtype=np.float32)
        acc_w = np.zeros((sh, out_w), dtype=np.float32)

        for flat_f, M, rob in prepped:
            rw = rob[iyr_1d[:, None], ixr_1d[None, :]]
            xc = M[0, 0] * xr_1d[None, :] + M[0, 1] * yr_1d[:, None] + M[0, 2]
            yc = M[1, 0] * xr_1d[None, :] + M[1, 1] * yr_1d[:, None] + M[1, 2]
            ix0 = np.clip(np.floor(xc).astype(np.int32), 0, w - 2)
            iy0 = np.clip(np.floor(yc).astype(np.int32), 0, h - 2)
            fx = (xc - ix0) * 2.0
            fy = (yc - iy0) * 2.0
            base = iy0 * w + ix0

            for oy, dy in ((0, -fy), (1, 2.0 - fy)):
                row_off = oy * w
                for ox, dx in ((0, -fx), (1, 2.0 - fx)):
                    dn = dx * nx + dy * ny
                    dt = -dx * ny + dy * nx
                    arg = dn * dn * isn2 + dt * dt * ist2
                    wk = cv2.exp(arg) * rw
                    acc_w += wk
                    acc_rgb += flat_f[base + (row_off + ox)] * wk[:, :, None]

        out[y_start:y_end] = np.clip(acc_rgb / np.maximum(acc_w[:, :, None], 1e-6), 0.0, 1.0)

    return out


def merge_burst_frames(jpegs: list[bytes], drizzle_2x: bool = True) -> tuple[bytes, dict[str, Any]]:
    """Lucky-imaging Pixel-HDR+ burst stacking: sharpness-gated ECC alignment + 2x Anisotropic Drizzle."""
    if not jpegs:
        raise ValueError("Empty burst")

    decoded: list[np.ndarray] = []
    for jb in jpegs:
        if not jb:
            continue
        arr_u8 = np.frombuffer(jb.rstrip(b"\x00"), dtype=np.uint8)
        bgr = cv2.imdecode(arr_u8, cv2.IMREAD_COLOR)
        if bgr is not None and bgr.size > 0 and bgr.shape[0] >= 64 and bgr.shape[1] >= 64:
            decoded.append(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0)

    if not decoded:
        raise ValueError("No valid decoded burst frames")

    best_shape = max({a.shape for a in decoded}, key=lambda s: (s[0] * s[1], sum(1 for x in decoded if x.shape == s)))
    arrays = [a for a in decoded if a.shape == best_shape]

    if len(arrays) == 1:
        a = arrays[0]
        ok, enc = cv2.imencode(".jpg", cv2.cvtColor((a * 255.0).astype(np.uint8), cv2.COLOR_RGB2BGR), [cv2.IMWRITE_JPEG_QUALITY, 96])
        return (enc.tobytes() if ok else jpegs[0]), {"width": a.shape[1], "height": a.shape[0], "merged": 1, "rejected_blur": 0, "shifts": [], "drizzle_2x": False}

    scores: list[float] = []
    for a in arrays:
        h, w, _ = a.shape
        cy0, cy1 = h // 4, (3 * h) // 4
        cx0, cx1 = w // 4, (3 * w) // 4
        g = a[cy0:cy1, cx0:cx1].mean(axis=2)
        lap = float(cv2.Laplacian((g * 255.0).astype(np.float32), cv2.CV_32F).var())
        scores.append(lap)

    max_score = max(scores) if scores else 1.0
    ref_idx = int(np.argmax(scores))
    ref = arrays[ref_idx]
    h, w, _ = ref.shape

    acc = ref.copy()
    w_sum = np.ones((h, w, 1), dtype=np.float32)
    shifts: list[list[float]] = []
    valid_drizzle: list[tuple[np.ndarray, np.ndarray | None, float, np.ndarray | None]] = [(ref, None, 1.0, None)]
    merged_cnt = 1
    rejected_blur = 0

    for i, cur in enumerate(arrays):
        if i == ref_idx:
            shifts.append([0.0, 0.0])
            continue
        q_ratio = scores[i] / max(max_score, 1e-6)
        if q_ratio < 0.70:
            rejected_blur += 1
            continue
        aligned, shift_vec, warp_full = _ecc_align_with_warp(ref, cur)
        if abs(shift_vec[0]) > 42.0 or abs(shift_vec[1]) > 42.0:
            rejected_blur += 1
            continue
        shifts.append(shift_vec)
        frame_w = min(1.0, q_ratio ** 1.5)
        valid_drizzle.append((cur, warp_full, frame_w, aligned))
        diff = np.mean(np.abs(aligned - ref), axis=2)
        diff_smooth = cv2.blur(diff, (7, 7))[:, :, None]
        weight = (frame_w * np.exp(-((diff_smooth / 0.055) ** 2))).astype(np.float32)
        acc += aligned * weight
        w_sum += weight
        merged_cnt += 1

    subpixel_spread = max((max(abs(s[0] - round(s[0])), abs(s[1] - round(s[1]))) for s in shifts), default=0.0)
    used_drizzle = bool(drizzle_2x and len(valid_drizzle) >= 3 and w <= 1600 and subpixel_spread >= 0.04)
    if used_drizzle:
        merged = _drizzle_2x_gather(ref, valid_drizzle)
        out_w, out_h = w * 2, h * 2
    else:
        merged = np.clip(acc / w_sum, 0.0, 1.0)
        out_w, out_h = w, h

    merged_bgr = cv2.cvtColor((merged * 255.0).astype(np.uint8), cv2.COLOR_RGB2BGR)
    ok, enc = cv2.imencode(".jpg", merged_bgr, [cv2.IMWRITE_JPEG_QUALITY, 96])
    return enc.tobytes(), {
        "width": out_w,
        "height": out_h,
        "merged": merged_cnt,
        "rejected_blur": rejected_blur,
        "ref_index": ref_idx,
        "shifts": shifts,
        "drizzle_2x": used_drizzle,
    }


def merge_exposure_bracket(jpegs: list[bytes]) -> tuple[bytes, dict[str, Any]]:
    """True multi-exposure Mertens Pyramid HDR Fusion (-2 / 0 / +2 EV from ESP32 BRACKET command)."""
    if not jpegs:
        raise ValueError("Empty bracket burst")

    decoded: list[np.ndarray] = []
    for jb in jpegs:
        if not jb:
            continue
        arr_u8 = np.frombuffer(jb.rstrip(b"\x00"), dtype=np.uint8)
        bgr = cv2.imdecode(arr_u8, cv2.IMREAD_COLOR)
        if bgr is not None and bgr.size > 0 and bgr.shape[0] >= 64 and bgr.shape[1] >= 64:
            decoded.append(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0)
    if not decoded:
        raise ValueError("No valid bracket frames")

    best_shape = max({a.shape for a in decoded}, key=lambda s: (s[0] * s[1], sum(1 for x in decoded if x.shape == s)))
    arrays = [a for a in decoded if a.shape == best_shape]
    if len(arrays) == 1:
        a = arrays[0]
        ok, enc = cv2.imencode(".jpg", cv2.cvtColor((a * 255.0).astype(np.uint8), cv2.COLOR_RGB2BGR), [cv2.IMWRITE_JPEG_QUALITY, 96])
        return (enc.tobytes() if ok else jpegs[0]), {"width": a.shape[1], "height": a.shape[0], "merged": 1, "bracket_ev": True}

    # Sort exposures dark -> bright and align to middle exposure so hand-held bracket stays crisp
    lumas = [float(a.mean()) for a in arrays]
    order = sorted(range(len(arrays)), key=lambda i: lumas[i])
    sorted_arrs = [arrays[i] for i in order]
    mid_idx = len(sorted_arrs) // 2
    ref = sorted_arrs[mid_idx]
    h, w, _ = ref.shape

    # Contrast-normalize temp copies just for subpixel ECC geometric lock across different EVs
    ref_n = np.clip((ref - ref.mean()) / max(0.05, float(ref.std())) * 0.22 + 0.5, 0.0, 1.0).astype(np.float32)
    aligned_u8: list[np.ndarray] = []
    shifts: list[list[float]] = []
    for idx, cur in enumerate(sorted_arrs):
        if idx == mid_idx:
            aligned_u8.append((np.clip(cur, 0.0, 1.0) * 255.0).astype(np.uint8))
            shifts.append([0.0, 0.0])
            continue
        cur_n = np.clip((cur - cur.mean()) / max(0.05, float(cur.std())) * 0.22 + 0.5, 0.0, 1.0).astype(np.float32)
        _, sv, warp_m = _ecc_align_with_warp(ref_n, cur_n)
        if abs(sv[0]) <= 36.0 and abs(sv[1]) <= 36.0:
            warped = cv2.warpAffine(
                cur,
                warp_m,
                (w, h),
                flags=cv2.INTER_CUBIC + cv2.WARP_INVERSE_MAP,
                borderMode=cv2.BORDER_REPLICATE,
            )
            aligned_u8.append((np.clip(warped, 0.0, 1.0) * 255.0).astype(np.uint8))
            shifts.append(sv)
        else:
            aligned_u8.append((np.clip(cur, 0.0, 1.0) * 255.0).astype(np.uint8))
            shifts.append([0.0, 0.0])

    # Convert RGB -> BGR for OpenCV MergeMertens pyramid exposure fusion
    bgr_u8_list = [cv2.cvtColor(a, cv2.COLOR_RGB2BGR) for a in aligned_u8]
    mertens = cv2.createMergeMertens(contrast_weight=1.0, saturation_weight=1.0, exposure_weight=0.85)
    fused_bgr = mertens.process(bgr_u8_list)
    # Normalize extreme Mertens out-of-range tails cleanly via soft highlight roll-off
    fused_bgr = np.clip(fused_bgr, 0.0, 1.25)
    p99 = float(np.percentile(fused_bgr[::4, ::4], 99.3))
    if p99 > 1.0:
        fused_bgr = fused_bgr / p99
    fused_u8 = np.clip(fused_bgr * 255.0, 0.0, 255.0).astype(np.uint8)
    ok, enc = cv2.imencode(".jpg", fused_u8, [cv2.IMWRITE_JPEG_QUALITY, 96])
    return enc.tobytes(), {
        "width": w,
        "height": h,
        "merged": len(aligned_u8),
        "bracket_ev": True,
        "ev_lumas": [round(lumas[i] * 255.0, 1) for i in order],
        "shifts": shifts,
    }


def pcm16_to_wav(pcm_bytes: bytes, sample_rate: int = 8000, channels: int = 1) -> bytes:
    data_size = len(pcm_bytes)
    byte_rate = sample_rate * channels * 2
    block_align = channels * 2
    hdr = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF", 36 + data_size, b"WAVE", b"fmt ", 16, 1, channels, sample_rate, byte_rate, block_align, 16, b"data", data_size
    )
    return hdr + pcm_bytes


def enhance_lecture_wav(raw_pcm: bytes, sample_rate: int = 16000) -> bytes:
    if len(raw_pcm) < 64:
        return pcm16_to_wav(b"", sample_rate=sample_rate, channels=1)
    sr = max(8000, int(sample_rate or 16000))
    nyq = 0.5 * sr
    x = np.frombuffer(raw_pcm[: len(raw_pcm) - (len(raw_pcm) % 2)], dtype="<i2").astype(np.float32) / 32768.0
    x = x - float(np.mean(x))

    try:
        from scipy import ndimage as _ndi
        from scipy import signal as _sig

        sos_bp = _sig.butter(3, [min(0.42, 130.0 / nyq), min(0.47, 6800.0 / nyq)], btype="bandpass", output="sos")
        x = _sig.sosfilt(sos_bp, x).astype(np.float32)

        if x.size >= int(sr * 0.25):
            nperseg = min(512, max(128, x.size // 4))
            _f, _t, Z = _sig.stft(x, fs=sr, nperseg=nperseg, noverlap=(nperseg * 3) // 4)
            mag = np.abs(Z)
            noise_profile = np.percentile(mag, 18.0, axis=1, keepdims=True)
            wiener_gain = np.maximum(0.14, 1.0 - 0.88 * np.power(noise_profile / (mag + 1e-7), 1.5))
            _, x_den = _sig.istft(Z * wiener_gain, fs=sr, nperseg=nperseg, noverlap=(nperseg * 3) // 4)
            x = x_den[: x.size].astype(np.float32)

        win_n = max(64, int(sr * 0.16))
        env = np.sqrt(_ndi.uniform_filter1d(x * x, size=win_n, mode="nearest") + 1e-9).astype(np.float32)
        noise_env = float(np.percentile(env, 15.0))
        speech_thresh = max(noise_env * 1.40, 0.00025)
        target_gain = np.where(env > speech_thresh, np.minimum(140.0, 0.22 / np.maximum(env, 1e-4)), 1.8).astype(np.float32)
        smooth_gain = _ndi.uniform_filter1d(target_gain, size=max(128, int(sr * 0.26)), mode="nearest").astype(np.float32)
        x = (x * smooth_gain).astype(np.float32)

        sos_pres = _sig.butter(2, [min(0.42, 1600.0 / nyq), min(0.47, 4000.0 / nyq)], btype="bandpass", output="sos")
        x = (x + 0.35 * _sig.sosfilt(sos_pres, x)).astype(np.float32)
    except Exception:
        active = np.abs(x)
        speech_samples = x[active > 0.0006]
        rms = float(np.sqrt(np.mean(speech_samples * speech_samples))) if speech_samples.size > 64 else float(np.sqrt(np.mean(x * x)))
        x = x * min(120.0, 0.20 / max(rms, 1e-4))

    y = np.tanh(x * 1.15) * 0.90
    pcm_out = np.clip(y * 32767.0, -32768, 32767).astype("<i2").tobytes()
    return pcm16_to_wav(pcm_out, sample_rate=sr, channels=1)


NOVA_EQ_PROFILES: dict[str, tuple[float, float, float, float, float]] = {
    "flat":        (0.00,  0.00,  0.00,  0.00,  0.00),
    "bass":        (0.36,  0.24, -0.04,  0.14,  0.08),
    "deep_bass":   (0.54,  0.32, -0.06,  0.22,  0.14),
    "weeknd":      (0.46,  0.24,  0.08,  0.28,  0.22),
    "lofi_warm":   (0.14,  0.30,  0.16, -0.18, -0.22),
    "cinema":      (0.48,  0.26,  0.12,  0.30,  0.28),
    "rnb_glow":    (0.42,  0.22,  0.20,  0.26,  0.18),
    "treble":      (0.04, -0.10,  0.08,  0.36,  0.40),
    "vocal":       (0.04, -0.12,  0.38,  0.32,  0.10),
    "vocal_boost": (0.05, -0.16,  0.48,  0.42,  0.18),
    "voice_hd":    (0.00, -0.22,  0.52,  0.44,  0.14),
    "studio_ref":  (0.10,  0.08,  0.12,  0.18,  0.20),
    "night_soft":  (0.16,  0.14,  0.08,  0.04,  0.00),
    "classical":   (0.24,  0.14, -0.10,  0.16,  0.28),
    "electronic":  (0.52,  0.20, -0.08,  0.30,  0.36),
    "acoustic":    (0.16,  0.24,  0.14,  0.24,  0.24),
    "pop":         (0.34,  0.16,  0.16,  0.30,  0.26),
    "jazz":        (0.20,  0.22,  0.20,  0.16,  0.14),
    "voice":       (0.00, -0.15,  0.45,  0.38,  0.10),
    "karaoke_cut": (0.42,  0.28, -0.58, -0.45,  0.14),
}


def master_speaker_pcm(raw_pcm_mono: bytes, eq_mode: str = "deep_bass", sr: int = 24000) -> bytes:
    even = len(raw_pcm_mono) - (len(raw_pcm_mono) % 2)
    if even < 64:
        return b""
    x = np.frombuffer(raw_pcm_mono[:even], dtype="<i2").astype(np.float32) / 32768.0
    x = x - float(np.mean(x))
    mode = str(eq_mode or "deep_bass").lower()
    if mode not in NOVA_EQ_PROFILES:
        mode = "flat"
    harm_g, low_g, mid_g, pres_g, air_g = NOVA_EQ_PROFILES[mode]
    nyq = 0.5 * max(8000, sr)

    try:
        from scipy import signal as _sig

        hp_hz = 95.0 if mode == "flat" else 118.0
        clean = _sig.sosfilt(_sig.butter(2, min(0.45, hp_hz / nyq), btype="highpass", output="sos"), x).astype(np.float32)
        out_sig = clean.copy()

        if harm_g > 0.01:
            sos_sub = _sig.butter(2, [55.0 / nyq, min(0.45, 165.0 / nyq)], btype="bandpass", output="sos")
            sub = _sig.sosfilt(sos_sub, x).astype(np.float32)
            harm = np.tanh(sub * 1.9) * 0.78 + (sub * sub * np.sign(sub) * 1.2) * 0.22
            sos_harm = _sig.butter(2, [120.0 / nyq, min(0.45, 320.0 / nyq)], btype="bandpass", output="sos")
            out_sig += _sig.sosfilt(sos_harm, harm).astype(np.float32) * harm_g

        if abs(low_g) > 0.01:
            sos_low = _sig.butter(2, [175.0 / nyq, min(0.45, 520.0 / nyq)], btype="bandpass", output="sos")
            out_sig += _sig.sosfilt(sos_low, clean).astype(np.float32) * low_g

        if abs(mid_g) > 0.01:
            sos_mid = _sig.butter(2, [min(0.42, 850.0 / nyq), min(0.46, 2600.0 / nyq)], btype="bandpass", output="sos")
            out_sig += _sig.sosfilt(sos_mid, clean).astype(np.float32) * mid_g

        if abs(pres_g) > 0.01:
            sos_pres = _sig.butter(2, [min(0.42, 2400.0 / nyq), min(0.47, 5000.0 / nyq)], btype="bandpass", output="sos")
            out_sig += _sig.sosfilt(sos_pres, clean).astype(np.float32) * pres_g

        if abs(air_g) > 0.01 and nyq > 5600.0:
            sos_air = _sig.butter(1, min(0.48, 5200.0 / nyq), btype="highpass", output="sos")
            out_sig += _sig.sosfilt(sos_air, clean).astype(np.float32) * air_g

        # Final 95 Hz DC/sub-thump guard so Class-D amp never pops on transients
        sos_subsonic = _sig.butter(2, min(0.45, 92.0 / nyq), btype="highpass", output="sos")
        x = _sig.sosfilt(sos_subsonic, out_sig).astype(np.float32)
    except Exception:
        pass

    mag = np.abs(x)
    active = x[mag > 0.012]
    rms = float(np.sqrt(np.mean(active * active))) if active.size > 256 else float(np.sqrt(np.mean(x * x)))
    target_rms = 0.215 if mode in ("flat", "night_soft") else 0.235
    gain = min(3.4, target_rms / max(rms, 1e-4))
    # Smooth soft-knee limiter capped at -1.3 dBFS (0.86) for loud, clear, clip-free MAX98357A output
    y = np.tanh(x * gain * 0.94) * 0.86
    fade = min(int(sr * 0.012), y.size // 4)
    if fade > 1:
        ramp = 0.5 * (1.0 - np.cos(np.linspace(0.0, np.pi, fade, dtype=np.float32)))
        y[:fade] *= ramp
        y[-fade:] *= ramp[::-1]
    return np.clip(y * 32767.0, -32768, 32767).astype("<i2").tobytes()


def compute_track_spectrum(pcm_bytes: bytes, sr: int = 24000, fps: int = 12, bands: int = 16) -> list[list[int]]:
    even = len(pcm_bytes) - (len(pcm_bytes) % 2)
    win = 1024
    if even < win * 2:
        return [[0] * bands]
    x = np.frombuffer(pcm_bytes[:even], dtype="<i2").astype(np.float32) / 32768.0
    hop = max(512, sr // fps)
    n_frames = 1 + max(0, (x.size - win) // hop)
    idx = np.arange(win)[None, :] + (np.arange(n_frames) * hop)[:, None]
    hann = np.hanning(win).astype(np.float32)
    frames = x[idx] * hann[None, :]
    spec = np.abs(np.fft.rfft(frames, axis=1))

    freqs = np.fft.rfftfreq(win, 1.0 / sr)
    edges = np.geomspace(80.0, min(11200.0, sr * 0.47), bands + 1)
    B = np.zeros((freqs.size, bands), dtype=np.float32)
    for b in range(bands):
        m = (freqs >= edges[b]) & (freqs < edges[b + 1])
        if not np.any(m):
            m = np.zeros_like(freqs, dtype=bool)
            m[int(np.argmin(np.abs(freqs - 0.5 * (edges[b] + edges[b + 1]))))] = True
        B[m, b] = 1.0 / max(1, int(np.count_nonzero(m)))

    band_energy = (spec @ B) / 26.0
    db = 20.0 * np.log10(np.maximum(band_energy, 1e-4))
    pct = np.clip(np.rint(((db + 46.0) / 42.0) * 100.0), 0, 100).astype(np.int32)
    return pct.tolist()


def synth_sentry_chime_pcm(sr: int = 24000) -> bytes:
    """Pleasant 2-note iOS/doorbell Sentry entry chime at 24kHz mono int16 PCM."""
    notes = [(880.0, 0.13), (1318.5, 0.24)]  # A5 -> E6 clean harmonic chime
    chunks: list[np.ndarray] = []
    for freq, dur in notes:
        t = np.linspace(0.0, dur, int(sr * dur), endpoint=False, dtype=np.float32)
        env = np.minimum(1.0, t / 0.012) * np.exp(-t * 9.5)
        sig = (0.55 * np.sin(2.0 * np.pi * freq * t) + 0.18 * np.sin(2.0 * np.pi * freq * 2.0 * t)) * env * 0.52
        chunks.append(sig)
    full = np.concatenate(chunks)
    return np.clip(full * 32767.0, -32768, 32767).astype("<i2").tobytes()


def build_live_photo_webp(frames: list[bytes], edit: dict[str, Any] | None = None, fps: int = 11) -> bytes:
    if not frames:
        raise ValueError("No Live Photo frames")
    if len(frames) > 36:
        step = max(1, len(frames) // 36)
        frames = frames[::step][:36]

    graded: list[Image.Image] = []
    clip_edit = merge_edit(edit)
    clip_edit["frame_style"] = "none"
    for jb in frames:
        try:
            arr_u8 = _decode_rgb_u8(jb)
            h, w, _ = arr_u8.shape
            if w > 480:
                nh = max(1, int(h * (480 / w)))
                arr_u8 = cv2.resize(arr_u8, (480, nh), interpolation=cv2.INTER_AREA)
            graded.append(process_array(arr_u8, edit=clip_edit, preview_fast=True))
        except Exception:
            continue
    if not graded:
        raise ValueError("No valid Live Photo frames")

    buf = io.BytesIO()
    duration_ms = max(45, int(1000 / max(1, fps)))
    graded[0].save(
        buf,
        format="WEBP",
        save_all=True,
        append_images=graded[1:],
        duration=duration_ms,
        loop=0,
        quality=78,
        method=2,
    )
    return buf.getvalue()


def webp_to_looping_gif(webp_bytes: bytes) -> bytes:
    im = Image.open(io.BytesIO(webp_bytes))
    frames: list[Image.Image] = []
    durations: list[int] = []
    for frm in ImageSequence.Iterator(im):
        dur = int(frm.info.get("duration", 90) or 90)
        rgb = frm.convert("RGB")
        pal = rgb.quantize(colors=256, method=Image.Quantize.MEDIANCUT)
        frames.append(pal)
        durations.append(max(40, dur))
    if not frames:
        raise ValueError("Empty WebP sequence")
    out = io.BytesIO()
    frames[0].save(
        out,
        format="GIF",
        save_all=True,
        append_images=frames[1:],
        duration=durations,
        loop=0,
        disposal=2,
        optimize=False,
    )
    return out.getvalue()


def build_live_photo_mp4(webp_bytes: bytes, audio_wav_bytes: bytes | None = None) -> bytes:
    import av
    import wave as _wave

    im = Image.open(io.BytesIO(webp_bytes))
    raw_frames: list[np.ndarray] = []
    durs_ms: list[int] = []
    for frm in ImageSequence.Iterator(im):
        durs_ms.append(max(45, int(frm.info.get("duration", 90) or 90)))
        rgb = np.asarray(frm.convert("RGB"))
        h, w, _ = rgb.shape
        ew, eh = w & ~1, h & ~1
        if ew != w or eh != h:
            rgb = rgb[:eh, :ew]
        raw_frames.append(rgb)
    if not raw_frames:
        raise ValueError("Empty WebP clip")

    total_ms = sum(durs_ms)
    if total_ms < 2400 and len(raw_frames) <= 36:
        raw_frames = raw_frames + raw_frames
        durs_ms = durs_ms + durs_ms

    avg_ms = max(45.0, sum(durs_ms) / len(durs_ms))
    fps = int(round(1000.0 / avg_ms))
    fps = max(8, min(24, fps))
    eh, ew, _ = raw_frames[0].shape

    out_buf = io.BytesIO()
    with av.open(out_buf, mode="w", format="mp4", options={"movflags": "frag_keyframe+empty_moov"}) as container:
        vstream = container.add_stream("libx264", rate=fps)
        vstream.width = ew
        vstream.height = eh
        vstream.pix_fmt = "yuv420p"
        vstream.options = {"preset": "fast", "crf": "20"}

        astream = None
        if audio_wav_bytes and len(audio_wav_bytes) > 64:
            try:
                with _wave.open(io.BytesIO(audio_wav_bytes), "rb") as wf:
                    sr = wf.getframerate()
                    pcm_bytes = wf.readframes(wf.getnframes())
                if pcm_bytes:
                    astream = container.add_stream("aac", rate=sr)
                    astream.layout = "mono"
            except Exception:
                astream = None

        for rgb in raw_frames:
            frame = av.VideoFrame.from_ndarray(rgb, format="rgb24")
            for pkt in vstream.encode(frame):
                container.mux(pkt)
        for pkt in vstream.encode(None):
            container.mux(pkt)

        if astream is not None:
            try:
                with _wave.open(io.BytesIO(audio_wav_bytes), "rb") as wf:
                    sr = wf.getframerate()
                    pcm = np.frombuffer(wf.readframes(wf.getnframes()), dtype="<i2").astype(np.float32)
                if pcm.size > 32:
                    edge = min(int(sr * 0.012), pcm.size // 4)
                    if edge > 1:
                        ramp = np.linspace(0.0, 1.0, edge, dtype=np.float32)
                        pcm[:edge] *= ramp
                        pcm[-edge:] *= ramp[::-1]
                pcm_i16 = np.clip(np.round(pcm), -32768, 32767).astype("<i2")
                vid_samples = int(round((len(raw_frames) / fps) * sr))
                if pcm_i16.size < vid_samples:
                    pcm_i16 = np.tile(pcm_i16, max(1, (vid_samples // max(1, pcm_i16.size)) + 1))
                pcm = pcm_i16[:vid_samples]
                for i in range(0, len(pcm), 1024):
                    chunk = pcm[i : i + 1024]
                    if chunk.size < 1024:
                        chunk = np.pad(chunk, (0, 1024 - chunk.size))
                    aframe = av.AudioFrame.from_ndarray(chunk[None, :], format="s16", layout="mono")
                    aframe.sample_rate = sr
                    aframe.pts = i
                    for pkt in astream.encode(aframe):
                        container.mux(pkt)
                for pkt in astream.encode(None):
                    container.mux(pkt)
            except Exception:
                pass
    return out_buf.getvalue()


def build_timelapse_mp4(frames: list[bytes], edit: dict[str, Any] | None = None, fps: int = 12) -> tuple[bytes, bytes, int, int]:
    """Assemble captured JPEG timelapse frames into H.264 MP4 + cover hero frame."""
    import av

    if not frames:
        raise ValueError("No timelapse frames")
    clip_edit = merge_edit(edit)
    clip_edit["frame_style"] = "none"
    clip_edit["rtx_ai"] = False

    rgb_frames: list[np.ndarray] = []
    target_size: tuple[int, int] | None = None
    for jb in frames:
        try:
            im = process_array(_decode_rgb_u8(jb), edit=clip_edit, preview_fast=True)
            arr = np.asarray(im)
            if target_size is None:
                ew = max(64, arr.shape[1] & ~1)
                eh = max(64, arr.shape[0] & ~1)
                target_size = (ew, eh)
            if (arr.shape[1], arr.shape[0]) != target_size:
                arr = cv2.resize(arr, target_size, interpolation=cv2.INTER_AREA)
            rgb_frames.append(arr)
        except Exception:
            continue

    if not rgb_frames or target_size is None:
        raise ValueError("No valid decoded timelapse frames")

def _mux_rgb_and_wav_to_mp4(
    rgb_frames: list[np.ndarray],
    fps: int,
    audio_wav_bytes: bytes | None = None,
    crf: int = 19,
) -> bytes:
    """Shared H.264 (yuv420p) + optional AAC mono MP4 muxer with matched A/V duration."""
    import av
    import wave as _wave

    out_fps = max(4, min(30, int(fps)))
    crf_clamped = max(14, min(32, int(crf)))
    eh, ew, _ = rgb_frames[0].shape
    buf = io.BytesIO()
    with av.open(buf, mode="w", format="mp4", options={"movflags": "frag_keyframe+empty_moov"}) as container:
        vstream = container.add_stream("libx264", rate=out_fps)
        vstream.width = ew
        vstream.height = eh
        vstream.pix_fmt = "yuv420p"
        vstream.options = {"preset": "fast", "crf": str(crf_clamped)}

        astream = None
        pcm_i16: np.ndarray | None = None
        sr = 16000
        if audio_wav_bytes and len(audio_wav_bytes) > 64:
            try:
                with _wave.open(io.BytesIO(audio_wav_bytes), "rb") as wf:
                    sr = wf.getframerate()
                    pcm = np.frombuffer(wf.readframes(wf.getnframes()), dtype="<i2").astype(np.float32)
                if pcm.size > 32:
                    edge = min(int(sr * 0.012), pcm.size // 4)
                    if edge > 1:
                        ramp = np.linspace(0.0, 1.0, edge, dtype=np.float32)
                        pcm[:edge] *= ramp
                        pcm[-edge:] *= ramp[::-1]
                    vid_samples = int(round((len(rgb_frames) / float(out_fps)) * sr))
                    arr_i16 = np.clip(np.round(pcm), -32768, 32767).astype("<i2")
                    if arr_i16.size < vid_samples:
                        arr_i16 = np.pad(arr_i16, (0, vid_samples - arr_i16.size))
                    pcm_i16 = arr_i16[:vid_samples]
                    astream = container.add_stream("aac", rate=sr)
                    astream.layout = "mono"
            except Exception:
                astream = None
                pcm_i16 = None

        for arr in rgb_frames:
            frm = av.VideoFrame.from_ndarray(arr, format="rgb24")
            for pkt in vstream.encode(frm):
                container.mux(pkt)
        for pkt in vstream.encode(None):
            container.mux(pkt)

        if astream is not None and pcm_i16 is not None and pcm_i16.size > 0:
            for i in range(0, len(pcm_i16), 1024):
                chunk = pcm_i16[i : i + 1024]
                if chunk.size < 1024:
                    chunk = np.pad(chunk, (0, 1024 - chunk.size))
                aframe = av.AudioFrame.from_ndarray(chunk[None, :], format="s16", layout="mono")
                aframe.sample_rate = sr
                aframe.pts = i
                for pkt in astream.encode(aframe):
                    container.mux(pkt)
            for pkt in astream.encode(None):
                container.mux(pkt)
    return buf.getvalue()


def build_timelapse_audio_bed(
    snapped_audio_slices: list[bytes],
    out_fps: int,
    sr: int = 16000,
) -> bytes | None:
    """Assemble per-frame ambient audio slices into a pitch-preserved crossfaded WAV bed matching timelapse length."""
    valid = [s[: len(s) - (len(s) % 2)] for s in snapped_audio_slices if s and len(s) >= 64]
    if not valid:
        return None
    out_fps = max(4, min(30, int(out_fps)))
    per_frame_samp = max(256, int(round(sr / float(out_fps))))
    fade_samp = min(per_frame_samp // 4, int(sr * 0.012))
    out_parts: list[np.ndarray] = []
    for raw in snapped_audio_slices:
        if raw and len(raw) >= 64:
            arr = np.frombuffer(raw[: len(raw) - (len(raw) % 2)], dtype="<i2").astype(np.float32)
            arr -= float(np.mean(arr))
        else:
            arr = np.zeros(per_frame_samp, dtype=np.float32)
        if arr.size >= per_frame_samp:
            mid = (arr.size - per_frame_samp) // 2
            seg = arr[mid : mid + per_frame_samp].copy()
        else:
            seg = np.pad(arr, (0, per_frame_samp - arr.size))
        if fade_samp > 2:
            ramp = np.linspace(0.0, 1.0, fade_samp, dtype=np.float32)
            seg[:fade_samp] *= ramp
            seg[-fade_samp:] *= ramp[::-1]
        out_parts.append(seg)
    if not out_parts:
        return None
    full_i16 = np.clip(np.round(np.concatenate(out_parts)), -32768, 32767).astype("<i2").tobytes()
    return enhance_lecture_wav(full_i16, sample_rate=sr)


def build_timelapse_mp4(
    frames: list[bytes],
    edit: dict[str, Any] | None = None,
    fps: int = 12,
    audio_wav_bytes: bytes | None = None,
) -> tuple[bytes, bytes, int, int]:
    """Assemble captured JPEG timelapse frames into H.264 (+ optional AAC audio) MP4 + WebP cover."""
    if not frames:
        raise ValueError("No timelapse frames")
    clip_edit = merge_edit(edit)
    clip_edit["frame_style"] = "none"
    clip_edit["rtx_ai"] = False

    rgb_frames: list[np.ndarray] = []
    target_size: tuple[int, int] | None = None
    for jb in frames:
        try:
            im = process_array(_decode_rgb_u8(jb), edit=clip_edit, preview_fast=True)
            arr = np.asarray(im)
            if target_size is None:
                ew = max(64, arr.shape[1] & ~1)
                eh = max(64, arr.shape[0] & ~1)
                target_size = (ew, eh)
            if (arr.shape[1], arr.shape[0]) != target_size:
                arr = cv2.resize(arr, target_size, interpolation=cv2.INTER_AREA)
            rgb_frames.append(arr)
        except Exception:
            continue

    if not rgb_frames or target_size is None:
        raise ValueError("No valid decoded timelapse frames")

    out_fps = max(4, min(30, int(fps)))
    ew, eh = target_size
    mp4_bytes = _mux_rgb_and_wav_to_mp4(rgb_frames, fps=out_fps, audio_wav_bytes=audio_wav_bytes)

    # Also build animated WebP thumbnail preview (<= 32 sampled frames) for gallery hover playback!
    step = max(1, len(rgb_frames) // 32)
    pil_thumbs = [Image.fromarray(cv2.resize(a, (min(480, ew), max(48, int(eh * min(480, ew) / ew)))), mode="RGB") for a in rgb_frames[::step][:32]]
    wbuf = io.BytesIO()
    pil_thumbs[0].save(
        wbuf,
        format="WEBP",
        save_all=True,
        append_images=pil_thumbs[1:],
        duration=max(50, int(1000 / out_fps)),
        loop=0,
        quality=78,
        method=2,
    )
    return mp4_bytes, wbuf.getvalue(), ew, eh


def build_video_mp4(
    timestamped_frames: list[tuple[float, bytes]],
    audio_pcm: bytes | None = None,
    audio_sr: int = 16000,
    edit: dict[str, Any] | None = None,
    target_fps: int | None = None,
    crf: int = 20,
) -> tuple[bytes, bytes, bytes, bytes | None, int, int, float]:
    """Assemble timestamped VGA/QVGA JPEG frames + synced 16kHz PDM audio into lip-synced CFR H.264/AAC MP4."""
    if not timestamped_frames:
        raise ValueError("No video frames recorded")
    clip_edit = merge_edit(edit)
    clip_edit["frame_style"] = "none"
    clip_edit["rtx_ai"] = False

    decoded: list[tuple[float, np.ndarray]] = []
    for ts, jb in timestamped_frames:
        try:
            im = process_array(_decode_rgb_u8(jb), edit=clip_edit, preview_fast=True)
            decoded.append((float(ts), np.asarray(im)))
        except Exception:
            continue

    if not decoded:
        raise ValueError("No valid video frames recorded")

    decoded.sort(key=lambda item: item[0])
    last_arr = decoded[-1][1]
    target_size = (max(64, last_arr.shape[1] & ~1), max(64, last_arr.shape[0] & ~1))
    norm_decoded: list[tuple[float, np.ndarray]] = []
    for ts, arr in decoded:
        if (arr.shape[1], arr.shape[0]) != target_size:
            arr = cv2.resize(arr, target_size, interpolation=cv2.INTER_AREA)
        norm_decoded.append((ts, arr))
    decoded = norm_decoded
    t0 = decoded[0][0]
    raw_span = max(0.25, decoded[-1][0] - t0)
    aud_dur = (len(audio_pcm) / float(max(8000, audio_sr) * 2)) if (audio_pcm and len(audio_pcm) >= 512) else 0.0
    total_dur = max(raw_span, aud_dur)
    out_fps = (
        max(6, min(24, int(target_fps)))
        if target_fps is not None and int(target_fps) > 0
        else max(8, min(20, int(round(len(decoded) / max(0.4, raw_span)))))
    )
    n_out = max(4, min(out_fps * 180, int(round(total_dur * out_fps))))

    rel_times = np.array([ts - t0 for ts, _ in decoded], dtype=np.float64)
    cfr_frames: list[np.ndarray] = []
    for k in range(n_out):
        tk = k / float(out_fps)
        idx = int(np.searchsorted(rel_times, tk, side="right")) - 1
        idx = max(0, min(len(decoded) - 1, idx))
        cfr_frames.append(decoded[idx][1])

    audio_wav: bytes | None = None
    if audio_pcm and len(audio_pcm) >= 512:
        audio_wav = enhance_lecture_wav(audio_pcm, sample_rate=audio_sr)

    ew, eh = target_size
    mp4_bytes = _mux_rgb_and_wav_to_mp4(cfr_frames, fps=out_fps, audio_wav_bytes=audio_wav, crf=crf)
    poster_jpg = timestamped_frames[len(timestamped_frames) // 2][1]

    step = max(1, len(cfr_frames) // 32)
    pil_thumbs = [Image.fromarray(cv2.resize(a, (min(480, ew), max(48, int(eh * min(480, ew) / ew)))), mode="RGB") for a in cfr_frames[::step][:32]]
    wbuf = io.BytesIO()
    pil_thumbs[0].save(
        wbuf,
        format="WEBP",
        save_all=True,
        append_images=pil_thumbs[1:],
        duration=max(50, int(1000 / out_fps)),
        loop=0,
        quality=78,
        method=2,
    )
    return mp4_bytes, wbuf.getvalue(), poster_jpg, audio_wav, ew, eh, round(n_out / float(out_fps), 1)


SENTRY_ZONES: dict[str, tuple[float, float, float, float]] = {
    "full":   (0.00, 0.00, 1.00, 1.00),
    "left":   (0.00, 0.00, 0.55, 1.00),
    "right":  (0.45, 0.00, 0.55, 1.00),
    "center": (0.20, 0.12, 0.60, 0.78),
}


class PersonSentryDetector:
    """Room-entry detector v2: ROI zone filtering, face re-entry hysteresis,
    illumination-normalized MOG2 human silhouette detection & live AI bounding boxes.
    """

    def __init__(self) -> None:
        self._bg = cv2.createBackgroundSubtractorMOG2(history=110, varThreshold=32, detectShadows=False)
        self._face_det: Any = None
        self._face_size = (0, 0)
        self._prev_gray: np.ndarray | None = None
        self._warmup = 0
        self._streak = 0
        self._prev_faces = 0
        self._face_absent_frames = 0
        self._zone = "full"
        self._sensitivity = "balanced"
        self._lock = threading.Lock()
        try:
            mpath = Path(__file__).resolve().parents[1] / "models" / "face_detection_yunet_2023mar.onnx"
            if mpath.is_file():
                self._face_det = cv2.FaceDetectorYN.create(str(mpath), "", (480, 360), 0.55, 0.3, 8)
                self._face_size = (480, 360)
        except Exception:
            self._face_det = None

    def configure(self, zone: str | None = None, sensitivity: str | None = None) -> None:
        with self._lock:
            if zone and zone in SENTRY_ZONES and zone != self._zone:
                self._zone = zone
                self._streak = 0
            if sensitivity and sensitivity in ("low", "balanced", "high"):
                self._sensitivity = sensitivity

    def reset(self) -> None:
        with self._lock:
            self._bg = cv2.createBackgroundSubtractorMOG2(history=110, varThreshold=32, detectShadows=False)
            self._prev_gray = None
            self._warmup = 0
            self._streak = 0
            self._prev_faces = 0
            self._face_absent_frames = 0

    def check(self, raw_jpeg_bytes: bytes, rotate_deg: int = 0, aspect: str = "4:3") -> tuple[bool, str, dict[str, Any]]:
        with self._lock:
            arr_u8 = _decode_rgb_u8(raw_jpeg_bytes)
            rot = int(rotate_deg) % 360
            if rot in (90, 180, 270):
                arr_u8 = np.ascontiguousarray(np.rot90(arr_u8, k=(360 - rot) // 90))
            arr_u8 = _apply_aspect_crop(arr_u8, aspect)

            h, w, _ = arr_u8.shape
            if w > 480 or h > 480:
                scale = 480.0 / max(w, h)
                small_rgb = cv2.resize(arr_u8, (max(64, int(w * scale)), max(64, int(h * scale))), interpolation=cv2.INTER_AREA)
            else:
                small_rgb = arr_u8
            bgr = cv2.cvtColor(small_rgb, cv2.COLOR_RGB2BGR)
            sh, sw, _ = bgr.shape
            gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)

            # Reject global auto-exposure / room light switch spikes
            luma_jump = abs(float(gray.mean()) - float(self._prev_gray.mean())) if self._prev_gray is not None else 0.0
            self._prev_gray = gray

            # Equalize illumination gently before MOG2 so cloud drift / AEC hunting doesn't flood mask
            gray_norm = cv2.normalize(cv2.GaussianBlur(gray, (5, 5), 0), None, 0, 255, cv2.NORM_MINMAX)
            fg = self._bg.apply(gray_norm)
            self._warmup += 1

            zx, zy, zw, zh = SENTRY_ZONES.get(self._zone, (0.0, 0.0, 1.0, 1.0))
            rx0, ry0 = int(round(zx * sw)), int(round(zy * sh))
            rx1, ry1 = int(round((zx + zw) * sw)), int(round((zy + zh) * sh))

            sens_map = {
                "low":      {"min_area": 7.5, "min_h": 0.28, "streak_req": 3, "face_conf": 0.64},
                "balanced": {"min_area": 4.2, "min_h": 0.22, "streak_req": 2, "face_conf": 0.54},
                "high":     {"min_area": 2.4, "min_h": 0.16, "streak_req": 1, "face_conf": 0.45},
            }
            sc = sens_map.get(self._sensitivity, sens_map["balanced"])

            # Always run YuNet neural face detection regardless of sudden lighting / luma jumps
            face_boxes: list[list[float]] = []
            if self._face_det is not None:
                if self._face_size != (sw, sh):
                    self._face_det.setInputSize((sw, sh))
                    self._face_size = (sw, sh)
                _, faces = self._face_det.detect(bgr)
                if faces is not None:
                    for f in faces:
                        conf = float(f[14]) if len(f) > 14 else 0.65
                        if conf < sc["face_conf"]:
                            continue
                        fx, fy, fw, fh = float(f[0]), float(f[1]), float(f[2]), float(f[3])
                        fcx, fcy = (fx + fw * 0.5) / sw, (fy + fh * 0.5) / sh
                        if zx <= fcx <= zx + zw and zy <= fcy <= zy + zh:
                            face_boxes.append([
                                round(max(0.0, fx / sw), 3),
                                round(max(0.0, fy / sh), 3),
                                round(min(1.0, fw / sw), 3),
                                round(min(1.0, fh / sh), 3),
                            ])

            face_count = len(face_boxes)
            if face_count == 0:
                self._face_absent_frames += 1
                if self._face_absent_frames >= 6:
                    self._prev_faces = 0
            else:
                self._face_absent_frames = 0

            # Suppress MOG2 pixel-motion during warmup/light-switch spikes without blinding face alerts
            motion_pct = 0.0
            max_blob_pct = 0.0
            human_blob = False
            motion_boxes: list[list[float]] = []
            if self._warmup >= 4 and luma_jump <= 14.0:
                kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
                fg = cv2.morphologyEx(fg, cv2.MORPH_OPEN, kernel)
                fg = cv2.morphologyEx(fg, cv2.MORPH_CLOSE, kernel)
                fg = cv2.dilate(fg, kernel, iterations=2)

                roi_mask = np.zeros_like(fg)
                roi_mask[ry0:ry1, rx0:rx1] = 255
                fg_roi = cv2.bitwise_and(fg, roi_mask)
                roi_area = max(1, (rx1 - rx0) * (ry1 - ry0))
                motion_pct = float(np.count_nonzero(fg_roi)) * 100.0 / roi_area

                contours, _ = cv2.findContours(fg_roi, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
                for c in contours:
                    x, y, bw, bh = cv2.boundingRect(c)
                    area_pct = float(bw * bh) * 100.0 / roi_area
                    if area_pct < sc["min_area"] or area_pct > 92.0:
                        continue
                    if bh >= sh * sc["min_h"] and (bh / max(bw, 1) >= 0.55):
                        human_blob = True
                        max_blob_pct = max(max_blob_pct, area_pct)
                        motion_boxes.append([
                            round(x / sw, 3),
                            round(y / sh, 3),
                            round(bw / sw, 3),
                            round(bh / sh, 3),
                        ])

            face_entered = face_count > self._prev_faces
            if face_entered or (human_blob and motion_pct < 92.0):
                self._streak += 1
            else:
                self._streak = max(0, self._streak - 1)

            triggered = False
            reason = ""
            if face_entered and self._streak >= 1:
                triggered = True
                reason = f"face_entry ({face_count})"
                self._prev_faces = face_count
                self._streak = 0
            elif human_blob and self._streak >= sc["streak_req"]:
                triggered = True
                reason = f"person_motion ({max_blob_pct:.0f}%)"
                self._prev_faces = max(self._prev_faces, face_count)
                self._streak = 0

            return triggered, reason, {
                "faces": face_count,
                "motion_pct": round(motion_pct, 1),
                "blob_pct": round(max_blob_pct, 1),
                "face_boxes": face_boxes[:4],
                "motion_boxes": motion_boxes[:3],
                "zone_rect": [zx, zy, zw, zh],
            }
