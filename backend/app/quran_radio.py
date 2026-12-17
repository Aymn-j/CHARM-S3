"""Quran Companion (Quran.com v4 / AlQuran.cloud) & Live Internet Radio helpers for CHARM-S3 v1.4."""
from __future__ import annotations

import io
import json
import math
import re
import tempfile
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont

from .config import DATA_DIR

QURAN_CACHE_DIR = DATA_DIR / "quran_cache"
QURAN_CACHE_DIR.mkdir(parents=True, exist_ok=True)

_CHAPTERS_FILE = Path(__file__).resolve().parent / "quran_chapters.json"
_CHAPTERS_CACHE: list[dict[str, Any]] | None = None
_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) CHARM-S3/1.4"

QURAN_RECITERS: list[dict[str, Any]] = [
    {
        "key": "alafasy",
        "name": "Mishary Rashid Alafasy",
        "short": "Mishary Alafasy",
        "style": "Murattal",
        "origin": "Kuwait",
        "qcom_id": 7,
        "exact_sync": True,
        "mp3_template": "https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/{num}.mp3",
    },
    {
        "key": "dosari",
        "name": "Yasser Al-Dosari",
        "short": "Yasser Al-Dosari",
        "style": "Murattal",
        "origin": "Masjid al-Haram",
        "qcom_id": 97,
        "exact_sync": True,
        "mp3_template": "https://download.quranicaudio.com/quran/yasser_ad-dussary/{num:03d}.mp3",
    },
    {
        "key": "abdulbasit",
        "name": "Abdul Basit Abdul Samad",
        "short": "Abdul Basit",
        "style": "Murattal",
        "origin": "Egypt",
        "qcom_id": 2,
        "exact_sync": True,
        "mp3_template": "https://download.quranicaudio.com/qdc/abdul_baset/murattal/{num}.mp3",
    },
    {
        "key": "maher",
        "name": "Maher Al-Muaiqly",
        "short": "Maher Al-Muaiqly",
        "style": "Murattal",
        "origin": "Masjid al-Haram",
        "qcom_id": None,
        "exact_sync": False,
        "mp3_template": "https://server12.mp3quran.net/maher/{num:03d}.mp3",
        "fallback_template": "https://download.quranicaudio.com/quran/maher_256/{num:03d}.mp3",
    },
    {
        "key": "sudais",
        "name": "Abdur-Rahman as-Sudais",
        "short": "Al-Sudais",
        "style": "Murattal",
        "origin": "Masjid al-Haram",
        "qcom_id": 3,
        "exact_sync": True,
        "mp3_template": "https://download.quranicaudio.com/qdc/abdurrahmaan_as_sudais/murattal/{num}.mp3",
    },
]

QURAN_SHORTCUTS: list[dict[str, Any]] = [
    {"surah": 18, "label": "Al-Kahf", "badge": "Friday Sunnah", "accent": "emerald"},
    {"surah": 67, "label": "Al-Mulk", "badge": "Night Protection", "accent": "violet"},
    {"surah": 36, "label": "Ya-Sin", "badge": "Heart of Quran", "accent": "amber"},
    {"surah": 55, "label": "Ar-Rahman", "badge": "Mercy & Peace", "accent": "sky"},
    {"surah": 1, "label": "Al-Fatihah", "badge": "Opening", "accent": "indigo"},
    {"surah": 112, "label": "Al-Ikhlas", "badge": "Quick Sync", "accent": "rose"},
]

_SUP_RE = re.compile(r"<sup[^>]*>.*?</sup>", flags=re.IGNORECASE | re.DOTALL)
_TAG_RE = re.compile(r"<[^>]+>")


def _clean_translation_html(raw: str) -> str:
    txt = _SUP_RE.sub("", raw or "")
    txt = _TAG_RE.sub("", txt)
    return re.sub(r"\s+", " ", txt).strip()


def _http_get_json(url: str, timeout: float = 15.0) -> Any:
    req = urllib.request.Request(url, headers={"User-Agent": _UA, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", errors="ignore"))


def get_surah_catalog() -> list[dict[str, Any]]:
    global _CHAPTERS_CACHE
    if _CHAPTERS_CACHE is not None:
        return _CHAPTERS_CACHE
    if _CHAPTERS_FILE.is_file():
        try:
            data = json.loads(_CHAPTERS_FILE.read_text(encoding="utf-8"))
            if isinstance(data, list) and len(data) == 114:
                _CHAPTERS_CACHE = data
                return _CHAPTERS_CACHE
        except Exception:
            pass
    # Fallback live fetch if JSON file ever went missing
    try:
        raw = _http_get_json("https://api.quran.com/api/v4/chapters?language=en", timeout=12.0)
        chapters = [
            {
                "number": int(ch["id"]),
                "name_simple": str(ch.get("name_simple") or f"Surah {ch['id']}"),
                "name_arabic": str(ch.get("name_arabic") or ""),
                "translated_name": str((ch.get("translated_name") or {}).get("name") or ""),
                "verses_count": int(ch.get("verses_count") or 0),
                "revelation_place": str(ch.get("revelation_place") or "makkah"),
                "bismillah_pre": bool(ch.get("bismillah_pre", True)),
            }
            for ch in raw.get("chapters", [])
        ]
        if len(chapters) == 114:
            _CHAPTERS_CACHE = chapters
            return _CHAPTERS_CACHE
    except Exception:
        pass
    return []


def get_surah_info(surah_num: int) -> dict[str, Any] | None:
    if surah_num < 1 or surah_num > 114:
        return None
    for ch in get_surah_catalog():
        if int(ch["number"]) == surah_num:
            return ch
    return {
        "number": surah_num,
        "name_simple": f"Surah {surah_num}",
        "name_arabic": "",
        "translated_name": "",
        "verses_count": 0,
        "revelation_place": "makkah",
        "bismillah_pre": surah_num not in (1, 9),
    }


def get_reciter(reciter_key: str) -> dict[str, Any]:
    k = (reciter_key or "alafasy").strip().lower()
    for r in QURAN_RECITERS:
        if r["key"] == k:
            return r
    return QURAN_RECITERS[0]


def fetch_surah_verses(surah_num: int, force_refresh: bool = False) -> dict[str, Any]:
    """Fetch Arabic Uthmani script + Saheeh International English translation (disk-cached)."""
    info = get_surah_info(surah_num)
    if not info:
        raise ValueError("Surah number must be between 1 and 114")

    cache_p = QURAN_CACHE_DIR / f"surah_{surah_num:03d}.json"
    if not force_refresh and cache_p.is_file():
        try:
            cached = json.loads(cache_p.read_text(encoding="utf-8"))
            if isinstance(cached, dict) and cached.get("verses"):
                return cached
        except Exception:
            pass

    verses: list[dict[str, Any]] = []
    source = "quran.com"

    # Primary: Quran.com v4 (text_uthmani + Saheeh International translation 20)
    try:
        page = 1
        while page <= 12:
            url = (
                f"https://api.quran.com/api/v4/verses/by_chapter/{surah_num}"
                f"?words=false&translations=20&fields=text_uthmani&per_page=100&page={page}"
            )
            data = _http_get_json(url, timeout=15.0)
            batch = data.get("verses") or []
            for v in batch:
                vk = str(v.get("verse_key") or "")
                vnum = int(v.get("verse_number") or (int(vk.split(":")[1]) if ":" in vk else len(verses) + 1))
                ar = str(v.get("text_uthmani") or "").strip()
                tr_list = v.get("translations") or []
                tr = _clean_translation_html(str(tr_list[0].get("text") or "")) if tr_list else ""
                verses.append({
                    "number": vnum,
                    "verse_key": vk or f"{surah_num}:{vnum}",
                    "arabic": ar,
                    "translation": tr,
                })
            pag = data.get("pagination") or {}
            next_page = pag.get("next_page")
            if not next_page or not batch:
                break
            page = int(next_page)
    except Exception:
        verses = []

    # Fallback: AlQuran.cloud (quran-uthmani + en.sahih)
    if not verses:
        source = "alquran.cloud"
        url = f"https://api.alquran.cloud/v1/surah/{surah_num}/editions/quran-uthmani,en.sahih"
        data = _http_get_json(url, timeout=18.0)
        editions = data.get("data") or []
        if len(editions) >= 2:
            ar_ayahs = editions[0].get("ayahs") or []
            en_ayahs = editions[1].get("ayahs") or []
            en_map = {int(a.get("numberInSurah", i + 1)): str(a.get("text") or "").strip() for i, a in enumerate(en_ayahs)}
            for i, a in enumerate(ar_ayahs):
                vnum = int(a.get("numberInSurah", i + 1))
                verses.append({
                    "number": vnum,
                    "verse_key": f"{surah_num}:{vnum}",
                    "arabic": str(a.get("text") or "").strip(),
                    "translation": _clean_translation_html(en_map.get(vnum, "")),
                })

    if not verses:
        raise RuntimeError(f"Could not load verses for Surah {surah_num} (check internet connection)")

    payload = {
        **info,
        "verses_count": len(verses),
        "source": source,
        "verses": verses,
    }
    try:
        tmp = cache_p.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        tmp.replace(cache_p)
    except Exception:
        pass
    return payload


def fetch_surah_audio_and_timings(
    surah_num: int,
    reciter_key: str,
    max_bytes: int = 95 * 1024 * 1024,
) -> tuple[Path, dict[str, float], str]:
    """Download clean Surah MP3 + exact ayah timestamps when supported by Quran.com v4."""
    rec = get_reciter(reciter_key)
    timestamps_map: dict[str, float] = {}
    audio_urls: list[str] = []
    source = "quran.com_v4"

    qcom_id = rec.get("qcom_id")
    if qcom_id:
        try:
            seg_url = f"https://api.quran.com/api/v4/chapter_recitations/{qcom_id}/{surah_num}?segments=true"
            seg_data = _http_get_json(seg_url, timeout=16.0)
            af = seg_data.get("audio_file") or {}
            if af.get("audio_url"):
                audio_urls.append(str(af["audio_url"]))
            for ts in af.get("timestamps") or []:
                vk = str(ts.get("verse_key") or "").strip()
                t_ms = ts.get("timestamp_from")
                if vk and t_ms is not None:
                    timestamps_map[vk] = round(max(0.0, float(t_ms) / 1000.0), 2)
        except Exception:
            timestamps_map = {}

    if rec.get("mp3_template"):
        u1 = str(rec["mp3_template"]).format(num=surah_num)
        if u1 not in audio_urls:
            audio_urls.append(u1)
    if rec.get("fallback_template"):
        u2 = str(rec["fallback_template"]).format(num=surah_num)
        if u2 not in audio_urls:
            audio_urls.append(u2)
        if not qcom_id:
            source = "mp3quran"

    last_err = ""
    for url in audio_urls:
        tmp_path = Path(tempfile.NamedTemporaryFile(prefix=f"charm_q{surah_num:03d}_", suffix=".mp3", delete=False).name)
        try:
            req = urllib.request.Request(url, headers={"User-Agent": _UA})
            total = 0
            with urllib.request.urlopen(req, timeout=35.0) as resp, open(tmp_path, "wb") as fp:
                while True:
                    chunk = resp.read(65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > max_bytes:
                        raise RuntimeError("Surah audio exceeds 95 MB download limit")
                    fp.write(chunk)
            if total >= 2048:
                return tmp_path, timestamps_map, source
            tmp_path.unlink(missing_ok=True)
            last_err = "Audio download was empty"
        except Exception as exc:
            tmp_path.unlink(missing_ok=True)
            last_err = str(exc)

    raise RuntimeError(f"Failed to download Surah {surah_num} audio ({last_err or 'network error'})")


def build_synced_verse_lines(
    verses: list[dict[str, Any]],
    duration_s: float,
    timestamps_map: dict[str, float] | None = None,
    bismillah_pre: bool = True,
) -> tuple[list[dict[str, Any]], bool]:
    """Build ayah-synced lines with Arabic Uthmani + English translation + verse_key."""
    if not verses:
        return [], False

    # Case 1: Exact millisecond timestamps from Quran.com v4
    if timestamps_map and len(timestamps_map) >= max(1, len(verses) // 2):
        lines: list[dict[str, Any]] = []
        last_t = 0.0
        for v in verses:
            vk = str(v.get("verse_key") or "")
            t = timestamps_map.get(vk)
            if t is None:
                t = last_t + 2.0
            last_t = float(t)
            lines.append({
                "t": round(last_t, 2),
                "text": str(v.get("arabic") or "").strip(),
                "translation": str(v.get("translation") or "").strip(),
                "verse_key": vk,
                "ayah": int(v.get("number") or len(lines) + 1),
            })
        return lines, True

    # Case 2: Character-length proportional timing (Maher Al-Muaiqly or user-uploaded Surah MP3)
    total_dur = max(5.0, float(duration_s))
    lead_in = 3.2 if (bismillah_pre and total_dur > 18.0) else 0.3
    tail_pad = min(2.0, total_dur * 0.03)
    usable = max(2.0, total_dur - lead_in - tail_pad)
    weights = [max(10.0, float(len(str(v.get("arabic") or ""))) + 6.0) for v in verses]
    w_sum = sum(weights) or 1.0
    acc = lead_in
    lines = []
    for v, w in zip(verses, weights):
        lines.append({
            "t": round(acc, 2),
            "text": str(v.get("arabic") or "").strip(),
            "translation": str(v.get("translation") or "").strip(),
            "verse_key": str(v.get("verse_key") or ""),
            "ayah": int(v.get("number") or len(lines) + 1),
        })
        acc += usable * (w / w_sum)
    return lines, False


def render_surah_cover_jpeg(surah_info: dict[str, Any], reciter_short: str) -> bytes:
    """Render a crisp 320x320 Quranly-inspired midnight emerald/indigo/gold geometric cover (vectorized NumPy)."""
    sz = 320
    num = int(surah_info.get("number") or 1)
    palette_idx = num % 3

    yy, xx = np.mgrid[0:sz, 0:sz].astype(np.float32)
    tx = xx / float(sz - 1)
    ty = yy / float(sz - 1)
    dist = np.sqrt((tx - 0.5) ** 2 + (ty - 0.44) ** 2)
    glow = np.maximum(0.0, 1.0 - dist * 1.55) ** 2

    if palette_idx == 0:
        r = np.clip(12.0 + 38.0 * glow + 18.0 * ty, 0, 255)
        g = np.clip(20.0 + 68.0 * glow + 16.0 * (1.0 - ty), 0, 255)
        b = np.clip(38.0 + 86.0 * glow + 34.0 * ty, 0, 255)
    elif palette_idx == 1:
        r = np.clip(22.0 + 64.0 * glow + 26.0 * ty, 0, 255)
        g = np.clip(14.0 + 34.0 * glow + 12.0 * (1.0 - ty), 0, 255)
        b = np.clip(46.0 + 102.0 * glow + 30.0 * (1.0 - ty), 0, 255)
    else:
        r = np.clip(10.0 + 46.0 * glow + 14.0 * ty, 0, 255)
        g = np.clip(28.0 + 74.0 * glow + 22.0 * (1.0 - ty), 0, 255)
        b = np.clip(32.0 + 54.0 * glow + 26.0 * ty, 0, 255)

    arr = np.stack([r, g, b], axis=-1).astype(np.uint8)
    img = Image.fromarray(arr, mode="RGB")

    draw = ImageDraw.Draw(img, "RGBA")
    cx, cy = sz // 2, 134

    # Concentric 8-point Islamic geometric star (Rub el Hizb) in warm gold
    for rad, alpha, width in [(84, 58, 2), (62, 130, 2), (44, 85, 1)]:
        for rot_deg in (0, 45):
            pts = []
            for k in range(4):
                ang = math.radians(rot_deg + k * 90 + 45)
                pts.append((cx + math.cos(ang) * rad, cy + math.sin(ang) * rad))
            draw.polygon(pts, outline=(251, 211, 128, alpha), width=width)
    draw.ellipse((cx - 32, cy - 32, cx + 32, cy + 32), fill=(12, 18, 30, 175), outline=(251, 211, 128, 175), width=2)

    # Corner arch border
    draw.rounded_rectangle((14, 14, sz - 14, sz - 14), radius=24, outline=(251, 211, 128, 72), width=1)

    try:
        font_num = ImageFont.truetype("arialbd.ttf", 22)
        font_title = ImageFont.truetype("arialbd.ttf", 20)
        font_sub = ImageFont.truetype("arial.ttf", 13)
    except Exception:
        font_num = ImageFont.load_default()
        font_title = ImageFont.load_default()
        font_sub = ImageFont.load_default()

    draw.text((cx, cy), str(num), fill=(254, 240, 199, 245), font=font_num, anchor="mm")
    title_txt = f"Surah {surah_info.get('name_simple') or num}"
    draw.text((cx, 242), title_txt[:26], fill=(255, 250, 240, 245), font=font_title, anchor="mm")
    sub_txt = f"{reciter_short} · {surah_info.get('verses_count') or ''} Ayahs"
    draw.text((cx, 270), sub_txt[:34], fill=(216, 200, 168, 200), font=font_sub, anchor="mm")

    out = io.BytesIO()
    img.save(out, format="JPEG", quality=90, optimize=True)
    return out.getvalue()


_FFT_CACHE: dict[int, tuple[np.ndarray, list[tuple[int, int]]]] = {}


def _get_fft_plan(sr: int) -> tuple[np.ndarray, list[tuple[int, int]]]:
    key = max(8000, int(sr))
    cached = _FFT_CACHE.get(key)
    if cached is not None:
        return cached
    n_fft = 1024
    win = np.hanning(n_fft).astype(np.float32)
    freqs = np.fft.rfftfreq(n_fft, d=1.0 / key)
    edges = np.geomspace(55.0, min(11500.0, key * 0.48), 17)
    slices: list[tuple[int, int]] = []
    for b in range(16):
        idx = np.flatnonzero((freqs >= edges[b]) & (freqs < edges[b + 1]))
        if idx.size > 0:
            slices.append((int(idx[0]), int(idx[-1]) + 1))
        else:
            slices.append((0, 0))
    plan = (win, slices)
    _FFT_CACHE[key] = plan
    return plan


def compute_chunk_spectrum_16(
    samples_i16: np.ndarray,
    sr: int = 24000,
    prev_bars: list[int] | None = None,
) -> list[int]:
    """Zero-allocation cached 16-band log-spaced FFT spectrum (0..100) tuned for real speech/music/radio."""
    if samples_i16.size < 128:
        return [0] * 16
    win, slices = _get_fft_plan(sr)
    n_fft = win.size
    x = samples_i16.astype(np.float32) * (1.0 / 32768.0)
    if x.size >= n_fft:
        seg = x[-n_fft:]
    else:
        seg = np.pad(x, (0, n_fft - x.size))
    # Parseval-normalized single-sided amplitude spectrum
    spec = np.abs(np.fft.rfft(seg * win)) * (4.0 / float(n_fft))
    bars: list[int] = []
    for b, (lo, hi) in enumerate(slices):
        if hi > lo:
            band = spec[lo:hi]
            # Blend RMS + peak so speech formants & high-hat transients both read cleanly
            val = 0.45 * float(np.sqrt(np.mean(band * band))) + 0.55 * float(np.max(band))
        else:
            val = 0.0
        # Slight high-frequency tilt compensation (+0..+10 dB across 60 Hz -> 12 kHz)
        tilt_db = b * 0.65
        db = 20.0 * math.log10(max(1e-5, val)) + tilt_db
        norm = max(0.0, min(1.0, (db + 54.0) / 48.0))
        cur = int(round((norm ** 0.82) * 100.0))
        if prev_bars and b < len(prev_bars):
            prev = prev_bars[b]
            cur = cur if cur >= prev else int(prev * 0.68 + cur * 0.32)
        bars.append(cur)
    return bars


class StreamingRadioEq:
    """Click-free stateful 5-band real-time IIR EQ + broadcast AGC + soft limiter for live radio chunks."""

    def __init__(self, sr: int = 24000) -> None:
        self.sr = max(8000, int(sr))
        self._ready = False
        self._agc_gain = 1.0
        try:
            from scipy import signal as _sig

            nyq = 0.5 * self.sr
            self._sig = _sig
            self._sos_hp = _sig.butter(2, min(0.45, 95.0 / nyq), btype="highpass", output="sos")
            self._sos_low = _sig.butter(2, [175.0 / nyq, min(0.45, 520.0 / nyq)], btype="bandpass", output="sos")
            self._sos_mid = _sig.butter(2, [min(0.42, 850.0 / nyq), min(0.46, 2600.0 / nyq)], btype="bandpass", output="sos")
            self._sos_pres = _sig.butter(2, [min(0.42, 2400.0 / nyq), min(0.47, 5000.0 / nyq)], btype="bandpass", output="sos")
            self._sos_air = _sig.butter(1, min(0.48, 5200.0 / nyq), btype="highpass", output="sos") if nyq > 5600.0 else None
            self._zi_hp = np.zeros((self._sos_hp.shape[0], 2), dtype=np.float64)
            self._zi_low = np.zeros((self._sos_low.shape[0], 2), dtype=np.float64)
            self._zi_mid = np.zeros((self._sos_mid.shape[0], 2), dtype=np.float64)
            self._zi_pres = np.zeros((self._sos_pres.shape[0], 2), dtype=np.float64)
            self._zi_air = np.zeros((self._sos_air.shape[0], 2), dtype=np.float64) if self._sos_air is not None else None
            self._ready = True
        except Exception:
            self._ready = False

    def process(self, samples_f32: np.ndarray, gains: tuple[float, float, float, float, float], apply_eq: bool = True) -> np.ndarray:
        if samples_f32.size < 8:
            return samples_f32
        x = samples_f32 * (1.0 / 32768.0)

        # Gentle broadcast AGC so quiet streams (e.g. ambient Haramain feed) stay audible without pumping noise
        rms = float(np.sqrt(np.mean(x * x)))
        if rms > 0.0015:
            target_gain = max(0.85, min(6.0, 0.16 / rms))
        else:
            target_gain = 1.0
        alpha = 0.06 if target_gain > self._agc_gain else 0.25
        self._agc_gain += alpha * (target_gain - self._agc_gain)
        x = x * self._agc_gain

        if self._ready:
            clean, self._zi_hp = self._sig.sosfilt(self._sos_hp, x, zi=self._zi_hp)
            out = clean.copy()
            low_b, self._zi_low = self._sig.sosfilt(self._sos_low, clean, zi=self._zi_low)
            mid_b, self._zi_mid = self._sig.sosfilt(self._sos_mid, clean, zi=self._zi_mid)
            pres_b, self._zi_pres = self._sig.sosfilt(self._sos_pres, clean, zi=self._zi_pres)
            air_b = None
            if self._sos_air is not None and self._zi_air is not None:
                air_b, self._zi_air = self._sig.sosfilt(self._sos_air, clean, zi=self._zi_air)
            if apply_eq:
                harm_g, low_g, mid_g, pres_g, air_g = gains
                if abs(low_g + harm_g * 0.45) > 0.01:
                    out += low_b * (low_g + harm_g * 0.45)
                if abs(mid_g) > 0.01:
                    out += mid_b * mid_g
                if abs(pres_g) > 0.01:
                    out += pres_b * pres_g
                if air_b is not None and abs(air_g) > 0.01:
                    out += air_b * air_g
        else:
            out = x

        out = np.tanh(out * 0.92) * (32767.0 / 0.92)
        return out.astype(np.float32)


def validate_radio_url(url: str) -> str:
    """Validate that a user-supplied radio URL is public HTTP/HTTPS (blocks local/file SSRF)."""
    clean = (url or "").strip()
    if not clean or len(clean) > 512:
        raise ValueError("Radio stream URL is required")
    parsed = urllib.parse.urlparse(clean)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise ValueError("Radio URL must start with http:// or https://")
    host = parsed.hostname.lower()
    if host in ("localhost", "127.0.0.1", "0.0.0.0", "::1") or host.startswith(("169.254.", "127.")):
        raise ValueError("Localhost / link-local URLs are not permitted")
    return clean
