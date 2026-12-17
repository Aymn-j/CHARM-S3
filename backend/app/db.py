"""SQLite metadata catalog for captured CHARM-S3 photos, bursts, and Live Photos."""
from __future__ import annotations

import datetime
import json
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any

from .config import DATA_DIR

DB_PATH = DATA_DIR / "charm_gallery.db"
_LOCK = threading.Lock()


def _conn() -> sqlite3.Connection:
    c = sqlite3.connect(DB_PATH, timeout=5.0, check_same_thread=False)
    c.row_factory = sqlite3.Row
    c.execute("PRAGMA busy_timeout=5000")
    c.execute("PRAGMA synchronous=NORMAL")
    return c


def init_db() -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute("PRAGMA journal_mode=WAL")
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS photos (
                    id TEXT PRIMARY KEY,
                    created_at REAL NOT NULL,
                    mode TEXT NOT NULL,
                    width INTEGER NOT NULL,
                    height INTEGER NOT NULL,
                    sensor TEXT NOT NULL,
                    has_live INTEGER NOT NULL DEFAULT 0,
                    has_audio INTEGER NOT NULL DEFAULT 0,
                    has_burst INTEGER NOT NULL DEFAULT 0,
                    burst_count INTEGER NOT NULL DEFAULT 1,
                    ir_pwm INTEGER NOT NULL DEFAULT 0,
                    orig_bytes INTEGER NOT NULL DEFAULT 0,
                    edit_json TEXT NOT NULL,
                    meta_json TEXT NOT NULL
                )
                """
            )
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS lectures (
                    id TEXT PRIMARY KEY,
                    created_at REAL NOT NULL,
                    title TEXT NOT NULL,
                    duration_s REAL NOT NULL,
                    sample_rate INTEGER NOT NULL,
                    bytes INTEGER NOT NULL,
                    meta_json TEXT NOT NULL
                )
                """
            )
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS music_tracks (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    artist TEXT NOT NULL,
                    duration_s REAL NOT NULL,
                    is_video INTEGER NOT NULL DEFAULT 0,
                    fav INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                )
                """
            )
            cols = {r[1] for r in c.execute("PRAGMA table_info(music_tracks)").fetchall()}
            if "fav" not in cols:
                c.execute("ALTER TABLE music_tracks ADD COLUMN fav INTEGER NOT NULL DEFAULT 0")
            if "has_cover" not in cols:
                c.execute("ALTER TABLE music_tracks ADD COLUMN has_cover INTEGER NOT NULL DEFAULT 0")
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS music_playlists (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    track_ids_json TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0
                )
                """
            )
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS music_prefs (
                    k TEXT PRIMARY KEY,
                    v TEXT NOT NULL
                )
                """
            )
            # Ensure default "My Songs" playlist always exists cleanly
            cnt = c.execute("SELECT COUNT(*) FROM music_playlists").fetchone()[0]
            if cnt == 0:
                c.execute(
                    "INSERT INTO music_playlists (id, name, track_ids_json, created_at, sort_order) VALUES (?, ?, ?, ?, ?)",
                    ("p_default", "My Songs", "[]", time.time(), 0),
                )
                c.execute("INSERT OR IGNORE INTO music_prefs (k, v) VALUES (?, ?)", ("active_playlist_id", "p_default"))

            c.execute(
                """
                CREATE TABLE IF NOT EXISTS quran_habit_days (
                    day TEXT PRIMARY KEY,
                    verses_count INTEGER NOT NULL DEFAULT 0,
                    seconds_listened REAL NOT NULL DEFAULT 0.0,
                    sessions INTEGER NOT NULL DEFAULT 0,
                    surahs_json TEXT NOT NULL DEFAULT '[]',
                    updated_at REAL NOT NULL
                )
                """
            )
            c.execute(
                """
                CREATE TABLE IF NOT EXISTS radio_stations (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    category TEXT NOT NULL,
                    url TEXT NOT NULL,
                    subtitle TEXT NOT NULL DEFAULT '',
                    is_custom INTEGER NOT NULL DEFAULT 0,
                    fav INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL
                )
                """
            )
            _seed_default_radio_stations(c)
            c.commit()
        finally:
            c.close()


def reconcile_interrupted_rtx_jobs() -> int:
    """Reset orphaned queued/upgrading/running RTX statuses left over from a crash/restart."""
    repaired = 0
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute("SELECT id, meta_json FROM photos").fetchall()
            for r in rows:
                try:
                    meta = json.loads(r["meta_json"] or "{}")
                except Exception:
                    continue
                if meta.get("rtx_status") in ("queued", "upgrading", "running"):
                    meta["rtx_status"] = "failed"
                    meta["rtx_error"] = "Interrupted during restart — open in Darkroom or Re-render"
                    c.execute("UPDATE photos SET meta_json = ? WHERE id = ?", (json.dumps(meta), r["id"]))
                    repaired += 1
            if repaired:
                c.commit()
        finally:
            c.close()
    return repaired


def insert_photo(row: dict[str, Any]) -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute(
                """
                INSERT OR REPLACE INTO photos
                (id, created_at, mode, width, height, sensor, has_live, has_audio, has_burst, burst_count, ir_pwm, orig_bytes, edit_json, meta_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    row["id"],
                    row.get("created_at", time.time()),
                    row.get("mode", "photo"),
                    int(row.get("width", 0)),
                    int(row.get("height", 0)),
                    str(row.get("sensor", "GC2145")),
                    int(bool(row.get("has_live", False))),
                    int(bool(row.get("has_audio", False))),
                    int(bool(row.get("has_burst", False))),
                    int(row.get("burst_count", 1)),
                    int(row.get("ir_pwm", 0)),
                    int(row.get("orig_bytes", 0)),
                    json.dumps(row.get("edit", {})),
                    json.dumps(row.get("meta", {})),
                ),
            )
            c.commit()
        finally:
            c.close()


def _decode(r: sqlite3.Row) -> dict[str, Any]:
    d = dict(r)
    d["has_live"] = bool(d["has_live"])
    d["has_audio"] = bool(d["has_audio"])
    d["has_burst"] = bool(d["has_burst"])
    d["edit"] = json.loads(d.pop("edit_json") or "{}")
    d["meta"] = json.loads(d.pop("meta_json") or "{}")
    return d


def list_photos(limit: int = 120) -> list[dict[str, Any]]:
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute("SELECT * FROM photos ORDER BY created_at DESC LIMIT ?", (limit,)).fetchall()
            return [_decode(r) for r in rows]
        finally:
            c.close()


def get_photo(pid: str) -> dict[str, Any] | None:
    with _LOCK:
        c = _conn()
        try:
            r = c.execute("SELECT * FROM photos WHERE id = ?", (pid,)).fetchone()
            return _decode(r) if r else None
        finally:
            c.close()


def update_edit(
    pid: str,
    edit: dict[str, Any],
    width: int | None = None,
    height: int | None = None,
    meta: dict[str, Any] | None = None,
) -> None:
    with _LOCK:
        c = _conn()
        try:
            if width and height and meta is not None:
                c.execute(
                    "UPDATE photos SET edit_json = ?, width = ?, height = ?, meta_json = ? WHERE id = ?",
                    (json.dumps(edit), int(width), int(height), json.dumps(meta), pid),
                )
            elif width and height:
                c.execute(
                    "UPDATE photos SET edit_json = ?, width = ?, height = ? WHERE id = ?",
                    (json.dumps(edit), int(width), int(height), pid),
                )
            else:
                c.execute("UPDATE photos SET edit_json = ? WHERE id = ?", (json.dumps(edit), pid))
            c.commit()
        finally:
            c.close()


def delete_photo(pid: str) -> bool:
    with _LOCK:
        c = _conn()
        try:
            cur = c.execute("DELETE FROM photos WHERE id = ?", (pid,))
            c.commit()
            return cur.rowcount > 0
        finally:
            c.close()


def insert_lecture(row: dict[str, Any]) -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute(
                """
                INSERT OR REPLACE INTO lectures
                (id, created_at, title, duration_s, sample_rate, bytes, meta_json)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    row["id"],
                    row.get("created_at", time.time()),
                    str(row.get("title", "Lecture Note")),
                    float(row.get("duration_s", 0.0)),
                    int(row.get("sample_rate", 16000)),
                    int(row.get("bytes", 0)),
                    json.dumps(row.get("meta", {})),
                ),
            )
            c.commit()
        finally:
            c.close()


def list_lectures(limit: int = 80) -> list[dict[str, Any]]:
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute("SELECT * FROM lectures ORDER BY created_at DESC LIMIT ?", (limit,)).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["meta"] = json.loads(d.pop("meta_json") or "{}")
                out.append(d)
            return out
        finally:
            c.close()


def rename_lecture(lid: str, title: str) -> dict[str, Any] | None:
    with _LOCK:
        c = _conn()
        try:
            cur = c.execute("UPDATE lectures SET title = ? WHERE id = ?", (title, lid))
            c.commit()
            if cur.rowcount == 0:
                return None
            r = c.execute("SELECT * FROM lectures WHERE id = ?", (lid,)).fetchone()
            if not r:
                return None
            d = dict(r)
            d["meta"] = json.loads(d.pop("meta_json") or "{}")
            return d
        finally:
            c.close()


def delete_lecture(lid: str) -> bool:
    with _LOCK:
        c = _conn()
        try:
            cur = c.execute("DELETE FROM lectures WHERE id = ?", (lid,))
            c.commit()
            return cur.rowcount > 0
        finally:
            c.close()


def _decode_playlist(r: sqlite3.Row) -> dict[str, Any]:
    d = dict(r)
    d["track_ids"] = json.loads(d.pop("track_ids_json") or "[]")
    return d


def get_music_library() -> dict[str, Any]:
    with _LOCK:
        c = _conn()
        try:
            playlists = [_decode_playlist(r) for r in c.execute("SELECT * FROM music_playlists ORDER BY sort_order ASC, created_at ASC").fetchall()]
            tracks = []
            for r in c.execute("SELECT * FROM music_tracks ORDER BY created_at ASC").fetchall():
                d = dict(r)
                d["is_video"] = bool(d["is_video"])
                d["fav"] = bool(d.get("fav", 0))
                d["has_cover"] = bool(d.get("has_cover", 0))
                tracks.append(d)
            pref = c.execute("SELECT v FROM music_prefs WHERE k = 'active_playlist_id'").fetchone()
            active_id = pref[0] if pref else (playlists[0]["id"] if playlists else "p_default")
            if playlists and not any(p["id"] == active_id for p in playlists):
                active_id = playlists[0]["id"]
            return {"playlists": playlists, "tracks": tracks, "active_playlist_id": active_id}
        finally:
            c.close()


def insert_music_track(track: dict[str, Any], playlist_id: str | None = None) -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute(
                "INSERT OR REPLACE INTO music_tracks (id, name, artist, duration_s, is_video, fav, has_cover, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    track["id"],
                    str(track["name"]),
                    str(track.get("artist", "")),
                    float(track.get("duration_s", 0.0)),
                    int(bool(track.get("is_video", False))),
                    int(bool(track.get("fav", False))),
                    int(bool(track.get("has_cover", False))),
                    float(track.get("created_at", time.time())),
                ),
            )
            if playlist_id:
                row = c.execute("SELECT track_ids_json FROM music_playlists WHERE id = ?", (playlist_id,)).fetchone()
                if row:
                    tids = json.loads(row[0] or "[]")
                    if track["id"] not in tids:
                        tids.append(track["id"])
                    c.execute("UPDATE music_playlists SET track_ids_json = ? WHERE id = ?", (json.dumps(tids), playlist_id))
            c.commit()
        finally:
            c.close()


def create_playlist(pid: str, name: str) -> dict[str, Any]:
    with _LOCK:
        c = _conn()
        try:
            max_ord = c.execute("SELECT COALESCE(MAX(sort_order), 0) FROM music_playlists").fetchone()[0]
            c.execute(
                "INSERT INTO music_playlists (id, name, track_ids_json, created_at, sort_order) VALUES (?, ?, ?, ?, ?)",
                (pid, name, "[]", time.time(), int(max_ord) + 1),
            )
            c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (pid,))
            c.commit()
            row = c.execute("SELECT * FROM music_playlists WHERE id = ?", (pid,)).fetchone()
            return _decode_playlist(row)
        finally:
            c.close()


def update_playlist(pid: str, name: str | None = None, track_ids: list[str] | None = None, set_active: bool = False) -> list[str]:
    """Update playlist name/order and delete any orphaned tracks no longer in any playlist (returns deleted track IDs)."""
    orphans: list[str] = []
    with _LOCK:
        c = _conn()
        try:
            row = c.execute("SELECT * FROM music_playlists WHERE id = ?", (pid,)).fetchone()
            if not row:
                return []
            if name is not None:
                c.execute("UPDATE music_playlists SET name = ? WHERE id = ?", (name, pid))
            if track_ids is not None:
                c.execute("UPDATE music_playlists SET track_ids_json = ? WHERE id = ?", (json.dumps(track_ids), pid))
            if set_active:
                c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (pid,))
            if track_ids is not None:
                all_rows = c.execute("SELECT track_ids_json FROM music_playlists").fetchall()
                referenced = {tid for r in all_rows for tid in json.loads(r[0] or "[]")}
                existing = [r[0] for r in c.execute("SELECT id FROM music_tracks").fetchall()]
                orphans = [tid for tid in existing if tid not in referenced]
                for tid in orphans:
                    c.execute("DELETE FROM music_tracks WHERE id = ?", (tid,))
            c.commit()
            return orphans
        finally:
            c.close()


def delete_playlist(pid: str) -> tuple[bool, list[str]]:
    """Delete non-last playlist cleanly and return (ok, orphaned_track_ids)."""
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute("SELECT id, track_ids_json FROM music_playlists ORDER BY sort_order ASC, created_at ASC").fetchall()
            if len(rows) <= 1:
                return False, []
            cur = c.execute("DELETE FROM music_playlists WHERE id = ?", (pid,))
            if cur.rowcount == 0:
                return False, []
            rem_rows = c.execute("SELECT id, track_ids_json FROM music_playlists ORDER BY sort_order ASC, created_at ASC").fetchall()
            if rem_rows:
                c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (rem_rows[0][0],))
            referenced = {tid for r in rem_rows for tid in json.loads(r[1] or "[]")}
            existing = [r[0] for r in c.execute("SELECT id FROM music_tracks").fetchall()]
            orphans = [tid for tid in existing if tid not in referenced]
            for tid in orphans:
                c.execute("DELETE FROM music_tracks WHERE id = ?", (tid,))
            c.commit()
            return True, orphans
        finally:
            c.close()


def set_active_playlist(pid: str) -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (pid,))
            c.commit()
        finally:
            c.close()


def toggle_track_fav(tid: str) -> bool | None:
    with _LOCK:
        c = _conn()
        try:
            row = c.execute("SELECT fav FROM music_tracks WHERE id = ?", (tid,)).fetchone()
            if not row:
                return None
            new_fav = 0 if int(row["fav"] or 0) else 1
            c.execute("UPDATE music_tracks SET fav = ? WHERE id = ?", (new_fav, tid))
            c.commit()
            return bool(new_fav)
        finally:
            c.close()


def update_music_track(
    tid: str,
    name: str | None = None,
    artist: str | None = None,
    has_cover: bool | None = None,
) -> dict[str, Any] | None:
    with _LOCK:
        c = _conn()
        try:
            row = c.execute("SELECT * FROM music_tracks WHERE id = ?", (tid,)).fetchone()
            if not row:
                return None
            new_name = name.strip()[:120] if name is not None and name.strip() else str(row["name"])
            new_artist = (artist.strip()[:80] or "—") if artist is not None else str(row["artist"])
            new_cover = int(bool(has_cover)) if has_cover is not None else int(row["has_cover"] or 0) if "has_cover" in row.keys() else 0
            c.execute(
                "UPDATE music_tracks SET name = ?, artist = ?, has_cover = ? WHERE id = ?",
                (new_name, new_artist, new_cover, tid),
            )
            c.commit()
            out = dict(c.execute("SELECT * FROM music_tracks WHERE id = ?", (tid,)).fetchone())
            out["is_video"] = bool(out["is_video"])
            out["fav"] = bool(out.get("fav", 0))
            out["has_cover"] = bool(out.get("has_cover", 0))
            return out
        finally:
            c.close()


def move_music_track(tid: str, to_pid: str, from_pid: str | None = None, copy: bool = False) -> bool:
    with _LOCK:
        c = _conn()
        try:
            tr = c.execute("SELECT id FROM music_tracks WHERE id = ?", (tid,)).fetchone()
            dst = c.execute("SELECT track_ids_json FROM music_playlists WHERE id = ?", (to_pid,)).fetchone()
            if not tr or not dst:
                return False
            dst_ids = json.loads(dst[0] or "[]")
            if tid not in dst_ids:
                dst_ids.append(tid)
                c.execute("UPDATE music_playlists SET track_ids_json = ? WHERE id = ?", (json.dumps(dst_ids), to_pid))
            if not copy and from_pid and from_pid != to_pid:
                src = c.execute("SELECT track_ids_json FROM music_playlists WHERE id = ?", (from_pid,)).fetchone()
                if src:
                    src_ids = [x for x in json.loads(src[0] or "[]") if x != tid]
                    c.execute("UPDATE music_playlists SET track_ids_json = ? WHERE id = ?", (json.dumps(src_ids), from_pid))
            c.commit()
            return True
        finally:
            c.close()


DEFAULT_RADIO_STATIONS: list[tuple[str, str, str, str, str]] = [
    ("rad_makkah", "Makkah Live Quran", "quran", "https://stream.radiojar.com/8s5u5tpdtwzuv", "24/7 Haramain Live Recitation"),
    ("rad_tarateel", "Calm Tarateel Radio", "quran", "https://backup.qurango.net/radio/tarateel", "24/7 Serene Quran Recitations"),
    ("rad_alafasy", "Mishary Alafasy 24/7", "quran", "https://backup.qurango.net/radio/mishary_alafasi", "Kuwait · Murattal Recitation"),
    ("rad_dosari", "Yasser Al-Dosari 24/7", "quran", "https://backup.qurango.net/radio/yasser_aldosari", "Imam of Masjid al-Haram"),
    ("rad_maher", "Maher Al-Muaiqly 24/7", "quran", "https://backup.qurango.net/radio/maher", "Imam of Masjid al-Haram"),
    ("rad_basit", "Abdul Basit 24/7", "quran", "https://backup.qurango.net/radio/abdulbasit_abdulsamad_mojawwad", "Classic Egyptian Mujawwad"),
    ("rad_en_quran", "Quran + English Meaning", "quran", "https://backup.qurango.net/radio/translation_quran_english_basit", "Arabic Recitation & English"),
    ("rad_groove", "SomaFM Groove Salad", "lofi", "https://ice2.somafm.com/groovesalad-128-mp3", "Ambient Chill & Downtempo"),
    ("rad_drone", "SomaFM Drone Zone", "lofi", "https://ice2.somafm.com/dronezone-128-mp3", "Deep Focus Atmospheres"),
    ("rad_lush", "SomaFM Lush", "lofi", "https://ice2.somafm.com/lush-128-mp3", "Warm Dreamy Chillout"),
    ("rad_paradise", "Radio Paradise FM", "fm", "https://stream.radioparadise.com/mp3-128", "Global Commercial-Free FM"),
]


def _seed_default_radio_stations(c: sqlite3.Connection) -> None:
    now = time.time()
    for idx, (sid, name, cat, url, sub) in enumerate(DEFAULT_RADIO_STATIONS):
        c.execute(
            """
            INSERT OR IGNORE INTO radio_stations
            (id, name, category, url, subtitle, is_custom, fav, created_at)
            VALUES (?, ?, ?, ?, ?, 0, 0, ?)
            """,
            (sid, name, cat, url, sub, now + idx * 0.001),
        )


def get_pref(k: str, default: str = "") -> str:
    with _LOCK:
        c = _conn()
        try:
            r = c.execute("SELECT v FROM music_prefs WHERE k = ?", (k,)).fetchone()
            return str(r[0]) if r else default
        finally:
            c.close()


def set_pref(k: str, v: str) -> None:
    with _LOCK:
        c = _conn()
        try:
            c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES (?, ?)", (k, str(v)))
            c.commit()
        finally:
            c.close()


def get_or_create_playlist(name: str, set_active: bool = False) -> dict[str, Any]:
    clean = (name or "Quran").strip()[:60] or "Quran"
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute("SELECT * FROM music_playlists ORDER BY sort_order ASC, created_at ASC").fetchall()
            for r in rows:
                if str(r["name"]).strip().lower() == clean.lower():
                    if set_active:
                        c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (r["id"],))
                        c.commit()
                    return _decode_playlist(r)
            max_ord = c.execute("SELECT COALESCE(MAX(sort_order), 0) FROM music_playlists").fetchone()[0]
            pid = f"p_{clean.lower().replace(' ', '_')}_{int(time.time() * 1000) % 100000}"
            c.execute(
                "INSERT INTO music_playlists (id, name, track_ids_json, created_at, sort_order) VALUES (?, ?, ?, ?, ?)",
                (pid, clean, "[]", time.time(), int(max_ord) + 1),
            )
            if set_active:
                c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('active_playlist_id', ?)", (pid,))
            c.commit()
            row = c.execute("SELECT * FROM music_playlists WHERE id = ?", (pid,)).fetchone()
            return _decode_playlist(row)
        finally:
            c.close()


def _today_key() -> str:
    return datetime.date.today().isoformat()


def log_quran_activity(
    verses: int = 0,
    seconds: float = 0.0,
    surah: int | None = None,
    session_inc: int = 0,
    day_str: str | None = None,
) -> dict[str, Any]:
    day = day_str or _today_key()
    v_add = max(0, int(verses))
    s_add = max(0.0, float(seconds))
    sess_add = max(0, int(session_inc))
    with _LOCK:
        c = _conn()
        try:
            r = c.execute("SELECT * FROM quran_habit_days WHERE day = ?", (day,)).fetchone()
            if r:
                cur_v = int(r["verses_count"]) + v_add
                cur_s = float(r["seconds_listened"]) + s_add
                cur_sess = int(r["sessions"]) + sess_add
                surahs = json.loads(r["surahs_json"] or "[]")
            else:
                cur_v = v_add
                cur_s = s_add
                cur_sess = sess_add
                surahs = []
            if surah is not None and 1 <= int(surah) <= 114:
                s_int = int(surah)
                if s_int not in surahs:
                    surahs.append(s_int)
                c.execute("INSERT OR REPLACE INTO music_prefs (k, v) VALUES ('quran_last_surah', ?)", (str(s_int),))
            c.execute(
                """
                INSERT OR REPLACE INTO quran_habit_days
                (day, verses_count, seconds_listened, sessions, surahs_json, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (day, cur_v, round(cur_s, 1), cur_sess, json.dumps(surahs), time.time()),
            )
            c.commit()
        finally:
            c.close()
    return get_quran_habits()


def get_quran_habits() -> dict[str, Any]:
    today = datetime.date.today()
    today_s = today.isoformat()
    with _LOCK:
        c = _conn()
        try:
            goal_row = c.execute("SELECT v FROM music_prefs WHERE k = 'quran_daily_goal'").fetchone()
            rec_row = c.execute("SELECT v FROM music_prefs WHERE k = 'quran_reciter'").fetchone()
            last_row = c.execute("SELECT v FROM music_prefs WHERE k = 'quran_last_surah'").fetchone()
            rows = c.execute("SELECT * FROM quran_habit_days ORDER BY day ASC").fetchall()
        finally:
            c.close()

    goal = max(1, min(500, int(goal_row[0]))) if goal_row and str(goal_row[0]).isdigit() else 10
    reciter = str(rec_row[0]) if rec_row else "alafasy"
    last_surah = int(last_row[0]) if last_row and str(last_row[0]).isdigit() else 18

    by_day: dict[str, dict[str, Any]] = {}
    for r in rows:
        d = dict(r)
        d["surahs"] = json.loads(d.pop("surahs_json") or "[]")
        by_day[str(d["day"])] = d

    def _agg_window(days: int) -> dict[str, Any]:
        v_tot = 0
        sec_tot = 0.0
        active_days = 0
        surah_set: set[int] = set()
        for off in range(days):
            dk = (today - datetime.timedelta(days=off)).isoformat()
            item = by_day.get(dk)
            if not item:
                continue
            vc = int(item.get("verses_count", 0))
            sc = float(item.get("seconds_listened", 0.0))
            v_tot += vc
            sec_tot += sc
            if vc > 0 or sc >= 20.0:
                active_days += 1
            for s in item.get("surahs", []):
                surah_set.add(int(s))
        return {
            "verses": v_tot,
            "minutes": round(sec_tot / 60.0, 1),
            "seconds": round(sec_tot, 1),
            "days_active": active_days,
            "surahs_count": len(surah_set),
            "surahs": sorted(surah_set),
        }

    # Streaks: active day = >=1 verse or >=20s listened
    def _is_active(dk: str) -> bool:
        it = by_day.get(dk)
        return bool(it and (int(it.get("verses_count", 0)) > 0 or float(it.get("seconds_listened", 0.0)) >= 20.0))

    def _met_goal(dk: str) -> bool:
        it = by_day.get(dk)
        return bool(it and int(it.get("verses_count", 0)) >= goal)

    streak = 0
    cursor = today if _is_active(today_s) else (today - datetime.timedelta(days=1))
    while _is_active(cursor.isoformat()):
        streak += 1
        cursor -= datetime.timedelta(days=1)

    goal_streak = 0
    g_cur = today if _met_goal(today_s) else (today - datetime.timedelta(days=1))
    while _met_goal(g_cur.isoformat()):
        goal_streak += 1
        g_cur -= datetime.timedelta(days=1)

    best_streak = streak
    sorted_active = sorted(
        datetime.date.fromisoformat(dk) for dk in by_day if _is_active(dk)
    )
    run = 0
    prev_d: datetime.date | None = None
    for d in sorted_active:
        if prev_d is not None and (d - prev_d).days == 1:
            run += 1
        else:
            run = 1
        if run > best_streak:
            best_streak = run
        prev_d = d

    last_7: list[dict[str, Any]] = []
    for off in range(6, -1, -1):
        d_obj = today - datetime.timedelta(days=off)
        dk = d_obj.isoformat()
        it = by_day.get(dk)
        vc = int(it["verses_count"]) if it else 0
        sc = float(it["seconds_listened"]) if it else 0.0
        last_7.append({
            "day": dk,
            "label": d_obj.strftime("%a")[:2],
            "verses": vc,
            "minutes": round(sc / 60.0, 1),
            "active": vc > 0 or sc >= 20.0,
            "met_goal": vc >= goal,
        })

    today_row = by_day.get(today_s) or {}
    today_v = int(today_row.get("verses_count", 0))
    today_sec = float(today_row.get("seconds_listened", 0.0))
    return {
        "daily_goal": goal,
        "preferred_reciter": reciter,
        "last_surah": last_surah,
        "streak_days": streak,
        "goal_streak_days": goal_streak,
        "best_streak": best_streak,
        "today": {
            "day": today_s,
            "verses": today_v,
            "minutes": round(today_sec / 60.0, 1),
            "seconds": round(today_sec, 1),
            "sessions": int(today_row.get("sessions", 0)),
            "surahs": list(today_row.get("surahs", [])),
            "goal": goal,
            "pct": min(100, int(round((today_v / float(goal)) * 100.0))),
        },
        "week": _agg_window(7),
        "month": _agg_window(30),
        "last_7_days": last_7,
    }


def list_radio_stations() -> list[dict[str, Any]]:
    with _LOCK:
        c = _conn()
        try:
            rows = c.execute(
                "SELECT * FROM radio_stations ORDER BY fav DESC, is_custom ASC, created_at ASC"
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["is_custom"] = bool(d["is_custom"])
                d["fav"] = bool(d["fav"])
                out.append(d)
            return out
        finally:
            c.close()


def get_radio_station(sid: str) -> dict[str, Any] | None:
    with _LOCK:
        c = _conn()
        try:
            r = c.execute("SELECT * FROM radio_stations WHERE id = ?", (sid,)).fetchone()
            if not r:
                return None
            d = dict(r)
            d["is_custom"] = bool(d["is_custom"])
            d["fav"] = bool(d["fav"])
            return d
        finally:
            c.close()


def add_radio_station(
    sid: str,
    name: str,
    url: str,
    category: str = "custom",
    subtitle: str = "Custom Stream",
) -> dict[str, Any]:
    with _LOCK:
        c = _conn()
        try:
            c.execute(
                """
                INSERT OR REPLACE INTO radio_stations
                (id, name, category, url, subtitle, is_custom, fav, created_at)
                VALUES (?, ?, ?, ?, ?, 1, 0, ?)
                """,
                (sid, name.strip()[:80], category.strip()[:24] or "custom", url.strip()[:512], subtitle.strip()[:90], time.time()),
            )
            c.commit()
            r = c.execute("SELECT * FROM radio_stations WHERE id = ?", (sid,)).fetchone()
            d = dict(r)
            d["is_custom"] = bool(d["is_custom"])
            d["fav"] = bool(d["fav"])
            return d
        finally:
            c.close()


def delete_radio_station(sid: str) -> bool:
    with _LOCK:
        c = _conn()
        try:
            cur = c.execute("DELETE FROM radio_stations WHERE id = ? AND is_custom = 1", (sid,))
            c.commit()
            return cur.rowcount > 0
        finally:
            c.close()


def toggle_radio_fav(sid: str) -> bool | None:
    with _LOCK:
        c = _conn()
        try:
            r = c.execute("SELECT fav FROM radio_stations WHERE id = ?", (sid,)).fetchone()
            if not r:
                return None
            nf = 0 if int(r["fav"] or 0) else 1
            c.execute("UPDATE radio_stations SET fav = ? WHERE id = ?", (nf, sid))
            c.commit()
            return bool(nf)
        finally:
            c.close()


init_db()
