import concurrent.futures
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

ROOT = r"c:\Users\ayman\OneDrive\Documents\proj\ecg\CHARM-S3\charm camera\v1.4"
RES_DIR = os.path.join(ROOT, "ios_app", "CHARMS3", "Resources")
AUDIO_DIR = os.path.join(RES_DIR, "QuranAudio")
OUT_JSON = os.path.join(RES_DIR, "quran_offline.json")

HEADERS = {"User-Agent": "CHARM-S3-OfflineBuilder/1.0"}
TAG_RE = re.compile(r"<[^>]+>")
SUP_RE = re.compile(r"<sup[^>]*>.*?</sup>", re.IGNORECASE | re.DOTALL)


def fetch_json(url: str, retries: int = 4):
    last_err = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=25) as r:
                return json.loads(r.read().decode("utf-8"))
        except Exception as e:
            last_err = e
            time.sleep(0.6 * (attempt + 1))
    raise RuntimeError(f"Failed {url}: {last_err}")


def clean_translation(raw: str) -> str:
    s = SUP_RE.sub("", raw or "")
    s = TAG_RE.sub("", s)
    s = html.unescape(s)
    return " ".join(s.split()).strip()


def fetch_chapter_verses(chapter_num: int):
    out = []
    page = 1
    while True:
        url = (
            f"https://api.quran.com/api/v4/verses/by_chapter/{chapter_num}"
            f"?language=en&fields=text_uthmani&translations=20&per_page=300&page={page}"
        )
        data = fetch_json(url)
        verses = data.get("verses", [])
        for v in verses:
            vnum = int(v["verse_number"])
            ar = (v.get("text_uthmani") or "").strip()
            tr = ""
            tr_list = v.get("translations") or []
            if tr_list:
                tr = clean_translation(tr_list[0].get("text") or "")
            out.append([vnum, ar, tr])
        pag = data.get("pagination") or {}
        next_page = pag.get("next_page")
        if not next_page:
            break
        page = int(next_page)
    out.sort(key=lambda x: x[0])
    return chapter_num, out


def check_reciter_urls():
    candidates = {
        "alafasy_qdc_pad": "https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/001.mp3",
        "alafasy_qdc_nopad": "https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/1.mp3",
        "alafasy_mp3quran": "https://server8.mp3quran.net/afs/001.mp3",
        "dosari": "https://server11.mp3quran.net/yasser/001.mp3",
        "maher": "https://server12.mp3quran.net/maher/001.mp3",
        "basit": "https://server7.mp3quran.net/basit/001.mp3",
        "sudais": "https://server11.mp3quran.net/sds/001.mp3",
    }
    print("=== Checking Reciter Audio URLs ===")
    for k, u in candidates.items():
        try:
            req = urllib.request.Request(u, headers=HEADERS, method="HEAD")
            with urllib.request.urlopen(req, timeout=15) as r:
                print(f"  OK   {k}: HTTP {r.status}, len={r.headers.get('Content-Length')}, ct={r.headers.get('Content-Type')}")
        except Exception as e:
            print(f"  FAIL {k}: {e}")


def download_audio(url: str, dst: str) -> int:
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=45) as r:
        data = r.read()
    if len(data) < 4096:
        raise RuntimeError(f"Audio too small ({len(data)} bytes) for {url}")
    with open(dst, "wb") as f:
        f.write(data)
    return len(data)


def main():
    os.makedirs(RES_DIR, exist_ok=True)
    os.makedirs(AUDIO_DIR, exist_ok=True)

    check_reciter_urls()

    if os.path.exists(OUT_JSON) and os.path.getsize(OUT_JSON) > 1_000_000:
        print(f"Validating existing {OUT_JSON}...")
        with open(OUT_JSON, "r", encoding="utf-8") as f:
            existing = json.load(f)
        ch_count = len(existing.get("chapters", []))
        v_count = sum(len(v) for v in existing.get("verses", {}).values())
        print(f"Existing JSON has {ch_count} chapters, {v_count} verses.")
        if ch_count == 114 and v_count == 6236:
            print("Existing offline Quran JSON is already 100% complete & verified!")
        else:
            os.remove(OUT_JSON)

    if not os.path.exists(OUT_JSON):
        print("Fetching 114 chapters from api.quran.com v4...")
        ch_resp = fetch_json("https://api.quran.com/api/v4/chapters?language=en")
        raw_chapters = sorted(ch_resp["chapters"], key=lambda c: int(c["id"]))
        assert len(raw_chapters) == 114, f"Expected 114 chapters, got {len(raw_chapters)}"

        chapters_out = []
        expected_counts = {}
        for c in raw_chapters:
            num = int(c["id"])
            vc = int(c["verses_count"])
            expected_counts[num] = vc
            chapters_out.append({
                "n": num,
                "s": c.get("name_simple") or f"Surah {num}",
                "a": c.get("name_arabic") or "",
                "t": (c.get("translated_name") or {}).get("name") or "",
                "v": vc,
                "p": c.get("revelation_place") or "makkah",
                "b": bool(c.get("bismillah_pre", num != 1 and num != 9)),
            })

        print("Fetching all 6,236 Uthmani Arabic + Sahih International verses...")
        verses_map = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
            futs = [ex.submit(fetch_chapter_verses, n) for n in range(1, 115)]
            done = 0
            for fut in concurrent.futures.as_completed(futs):
                cnum, vlist = fut.result()
                verses_map[str(cnum)] = vlist
                done += 1
                if done % 20 == 0 or done == 114:
                    print(f"  Fetched {done}/114 Surahs...")

        # Strict integrity verification
        total_verses = 0
        for n in range(1, 115):
            vlist = verses_map.get(str(n), [])
            assert len(vlist) == expected_counts[n], f"Surah {n}: expected {expected_counts[n]} verses, got {len(vlist)}"
            for idx, item in enumerate(vlist, start=1):
                assert item[0] == idx, f"Surah {n}: expected verse {idx}, got {item[0]}"
                assert len(item[1]) > 0, f"Surah {n}:{idx} has empty Arabic text!"
            total_verses += len(vlist)

        assert total_verses == 6236, f"Expected 6236 total verses, got {total_verses}"

        # Keep ordered keys 1..114
        ordered_verses = {str(n): verses_map[str(n)] for n in range(1, 115)}
        payload = {"chapters": chapters_out, "verses": ordered_verses}
        with open(OUT_JSON, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, separators=(",", ":"))
        sz_mb = os.path.getsize(OUT_JSON) / (1024 * 1024)
        print(f"VERIFIED & SAVED {OUT_JSON}: 114 Surahs, {total_verses} Ayahs, {sz_mb:.2f} MB")

    # Download starter offline recitations (Mishary Alafasy) — compact high-value Surahs!
    # 001 Al-Fatihah, 067 Al-Mulk, 097 Al-Qadr, 103 Al-Asr, 108 Al-Kawthar, 109 Al-Kafirun,
    # 110 An-Nasr, 111 Al-Masad, 112 Al-Ikhlas, 113 Al-Falaq, 114 An-Nas
    starter_surahs = [1, 67, 97, 103, 108, 109, 110, 111, 112, 113, 114]
    total_audio_bytes = 0
    print("=== Downloading Starter Offline Recitations (Mishary Alafasy) ===")
    for s in starter_surahs:
        dst = os.path.join(AUDIO_DIR, f"alafasy_{s:03d}.mp3")
        if os.path.exists(dst) and os.path.getsize(dst) > 4096:
            sz = os.path.getsize(dst)
            total_audio_bytes += sz
            print(f"  CACHED alafasy_{s:03d}.mp3 ({sz / 1024:.1f} KB)")
            continue
        # Primary: mp3quran.net (compact ~64-128kbps, clean 001..114), fallback: quranicaudio qdc
        urls = [
            f"https://server8.mp3quran.net/afs/{s:03d}.mp3",
            f"https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/{s}.mp3",
        ]
        saved = False
        for u in urls:
            try:
                sz = download_audio(u, dst)
                total_audio_bytes += sz
                print(f"  SAVED  alafasy_{s:03d}.mp3 ({sz / 1024:.1f} KB) from {u}")
                saved = True
                break
            except Exception as e:
                print(f"  RETRY  Surah {s} ({u}): {e}")
        if not saved:
            raise RuntimeError(f"Could not download starter Surah {s}")

    print(f"TOTAL Starter Offline Audio: {total_audio_bytes / (1024 * 1024):.2f} MB across {len(starter_surahs)} Surahs")


if __name__ == "__main__":
    main()
