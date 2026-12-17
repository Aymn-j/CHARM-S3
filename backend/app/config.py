"""Configuration and workspace paths for CHARM-S3 v1.4 Studio."""
from __future__ import annotations

import os
import secrets
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parents[1]
PROJECT_DIR = BACKEND_DIR.parent
DATA_DIR = BACKEND_DIR / "data"
CAPTURES_DIR = DATA_DIR / "captures"
LECTURES_DIR = DATA_DIR / "lectures"
MUSIC_DIR = DATA_DIR / "music"
FRONTEND_DIST = PROJECT_DIR / "frontend" / "dist"

DATA_DIR.mkdir(parents=True, exist_ok=True)
CAPTURES_DIR.mkdir(parents=True, exist_ok=True)
LECTURES_DIR.mkdir(parents=True, exist_ok=True)
MUSIC_DIR.mkdir(parents=True, exist_ok=True)

PORT = int(os.environ.get("CHARM_PORT", "4010"))
SERIAL_PORT = os.environ.get("SERIAL_PORT") or None
SERIAL_BAUD = int(os.environ.get("SERIAL_BAUD", "921600"))
WIFI_CAM_URL = os.environ.get("CHARM_WIFI_URL") or os.environ.get("WIFI_CAM_URL") or "http://192.168.4.1"

LAN_MODE = os.environ.get("CHARM_LAN_MODE", "0") == "1"
ALLOWED_ORIGINS = [
    o.strip()
    for o in os.environ.get(
        "CHARM_ALLOWED_ORIGINS",
        "http://localhost:4010,http://127.0.0.1:4010,http://localhost:5173,http://127.0.0.1:5173",
    ).split(",")
    if o.strip()
]
MAX_MUSIC_UPLOAD_BYTES = 100 * 1024 * 1024  # 100 MB cap per upload


def load_or_create_auth_token() -> str:
    """Return a persistent per-install bearer token for LAN / Tailscale requests."""
    env_tok = os.environ.get("CHARM_TOKEN", "").strip()
    if env_tok:
        return env_tok
    tok_path = DATA_DIR / "charm_token.txt"
    if tok_path.is_file():
        existing = tok_path.read_text(encoding="utf-8").strip()
        if len(existing) >= 16:
            return existing
    tok = secrets.token_urlsafe(24)
    tok_path.write_text(tok, encoding="utf-8")
    return tok


AUTH_TOKEN = load_or_create_auth_token()
