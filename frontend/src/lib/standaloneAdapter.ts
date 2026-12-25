/**
 * Standalone ESP32-S3 Direct Mode Adapter for CHARM-S3 v1.4 1:1 React Studio.
 * Activates automatically when /api/status returns { standalone: true } from the ESP32 chip.
 * Gives your phone the exact 1:1 Apple Liquid Glass Studio with zero laptop required.
 */
import { processRawFileOnDevice } from "./phoneIsp";
import type {
  EditParams,
  PhotoItem,
  PresetDef,
  QuranCatalogResp,
  QuranHabitStats,
  QuranReciter,
  QuranShortcut,
  RadioStation,
  SurahMeta,
  SurahVersesResp,
  TimelapseStatus,
  TrackLyrics,
  VideoStatus,
} from "./types";

let _standalone = false;
export function isStandaloneMode(): boolean {
  return _standalone;
}
export function setStandaloneMode(v: boolean): void {
  _standalone = v;
}

export const STANDALONE_PRESETS: Record<string, PresetDef> = {
  pixel_hdr: { label: "Pixel HDR+", desc: "Crisp neutral dynamic range", exposure: 0, contrast: 8, highlights: -16, shadows: 16, warmth: 3, saturation: 8, vignette: 10, grain: 6 },
  kodak_94: { label: "Kodak '94", desc: "Warm golden nostalgic film", exposure: 4, contrast: 12, highlights: -12, shadows: 10, warmth: 18, saturation: 10, vignette: 18, grain: 14 },
  ccd_2002: { label: "CCD 2002", desc: "Cool crisp digicam look", exposure: 2, contrast: 14, highlights: -8, shadows: 8, warmth: -10, saturation: 14, vignette: 12, grain: 10 },
  polaroid_fade: { label: "Polaroid", desc: "Lifted creamy vintage fade", exposure: 6, contrast: -6, highlights: -10, shadows: 22, warmth: 12, saturation: -8, vignette: 20, grain: 12 },
  cyber_teal: { label: "Cyber Teal", desc: "Neon night teal & amber", exposure: 0, contrast: 18, highlights: -18, shadows: 14, warmth: -14, saturation: 18, vignette: 22, grain: 8 },
  velvia_50: { label: "Velvia 50", desc: "Rich vivid slide saturation", exposure: 0, contrast: 16, highlights: -10, shadows: 6, warmth: 6, saturation: 28, vignette: 14, grain: 6 },
  ir_noir: { label: "IR Noir", desc: "High-contrast infrared B&W", exposure: 4, contrast: 24, highlights: -14, shadows: 12, warmth: 0, saturation: -100, vignette: 24, grain: 16 },
  trix_400: { label: "Tri-X 400", desc: "Classic grainy monochrome", exposure: 2, contrast: 22, highlights: -12, shadows: 10, warmth: 0, saturation: -100, vignette: 18, grain: 22 },
};

// Cache raw JPEGs fetched from ESP32 internal Flash so Darkroom sliders feel instant
const _rawBlobCache = new Map<string, Blob>();
const _localEdits = new Map<string, EditParams>();

export function getLocalPhotoEdit(pid: string): EditParams | undefined {
  return _localEdits.get(pid);
}
export function setLocalPhotoEdit(pid: string, edit: EditParams): void {
  _localEdits.set(pid, edit);
}

export async function standalonePreviewPhoto(
  pid: string,
  edit: EditParams,
  revision: number,
): Promise<{ blob: Blob; revision: number }> {
  let raw = _rawBlobCache.get(pid);
  if (!raw) {
    const res = await fetch(`/api/photo?name=${encodeURIComponent(pid)}`);
    if (!res.ok) throw new Error(`Photo ${pid} not found on ESP32`);
    raw = await res.blob();
    if (_rawBlobCache.size >= 6) {
      const firstKey = _rawBlobCache.keys().next().value;
      if (firstKey) _rawBlobCache.delete(firstKey);
    }
    _rawBlobCache.set(pid, raw);
  }
  const processed = await processRawFileOnDevice(raw, edit, 920);
  URL.revokeObjectURL(processed.url);
  return { blob: processed.blob, revision };
}

// -----------------------------------------------------------------------------
// Standalone Quran Companion (Direct Quran.com v4 + localStorage Habits)
// -----------------------------------------------------------------------------
const RECITERS: QuranReciter[] = [
  { key: "alafasy", name: "Mishary Rashid Alafasy", short: "Mishary Alafasy", style: "Murattal", origin: "Kuwait", exact_sync: true },
  { key: "dosari", name: "Yasser Al-Dosari", short: "Yasser Al-Dosari", style: "Murattal", origin: "Masjid al-Haram", exact_sync: true },
  { key: "abdulbasit", name: "Abdul Basit Abdul Samad", short: "Abdul Basit", style: "Murattal", origin: "Egypt", exact_sync: true },
  { key: "maher", name: "Maher Al-Muaiqly", short: "Maher Al-Muaiqly", style: "Murattal", origin: "Masjid al-Haram", exact_sync: false },
  { key: "sudais", name: "Abdur-Rahman as-Sudais", short: "Al-Sudais", style: "Murattal", origin: "Masjid al-Haram", exact_sync: true },
];

const RECITER_META: Record<string, { qcomId: number | null; mp3: (n: number) => string }> = {
  alafasy: { qcomId: 7, mp3: (n) => `https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/${n}.mp3` },
  dosari: { qcomId: 97, mp3: (n) => `https://download.quranicaudio.com/quran/yasser_ad-dussary/${String(n).padStart(3, "0")}.mp3` },
  abdulbasit: { qcomId: 2, mp3: (n) => `https://download.quranicaudio.com/qdc/abdul_baset/murattal/${n}.mp3` },
  maher: { qcomId: null, mp3: (n) => `https://server12.mp3quran.net/maher/${String(n).padStart(3, "0")}.mp3` },
  sudais: { qcomId: 3, mp3: (n) => `https://download.quranicaudio.com/qdc/abdurrahmaan_as_sudais/murattal/${n}.mp3` },
};

const SHORTCUTS: QuranShortcut[] = [
  { surah: 18, label: "Al-Kahf", badge: "Friday Sunnah", accent: "emerald" },
  { surah: 67, label: "Al-Mulk", badge: "Night Protection", accent: "violet" },
  { surah: 36, label: "Ya-Sin", badge: "Heart of Quran", accent: "amber" },
  { surah: 55, label: "Ar-Rahman", badge: "Mercy & Peace", accent: "sky" },
  { surah: 1, label: "Al-Fatihah", badge: "Opening", accent: "indigo" },
  { surah: 112, label: "Al-Ikhlas", badge: "Quick Sync", accent: "rose" },
];

const FALLBACK_SURAHS: SurahMeta[] = [
  { number: 1, name_simple: "Al-Fatihah", name_arabic: "الفاتحة", translated_name: "The Opener", verses_count: 7, revelation_place: "makkah", bismillah_pre: false },
  { number: 18, name_simple: "Al-Kahf", name_arabic: "الكهف", translated_name: "The Cave", verses_count: 110, revelation_place: "makkah", bismillah_pre: true },
  { number: 36, name_simple: "Ya-Sin", name_arabic: "يس", translated_name: "Ya Sin", verses_count: 83, revelation_place: "makkah", bismillah_pre: true },
  { number: 55, name_simple: "Ar-Rahman", name_arabic: "الرحمن", translated_name: "The Beneficent", verses_count: 78, revelation_place: "madinah", bismillah_pre: true },
  { number: 67, name_simple: "Al-Mulk", name_arabic: "الملك", translated_name: "The Sovereignty", verses_count: 30, revelation_place: "makkah", bismillah_pre: true },
  { number: 112, name_simple: "Al-Ikhlas", name_arabic: "الإخلاص", translated_name: "The Sincerity", verses_count: 4, revelation_place: "makkah", bismillah_pre: true },
];

const _standaloneLyrics = new Map<string, TrackLyrics>();
export function getStandaloneLyrics(tid: string): TrackLyrics | null {
  return _standaloneLyrics.get(tid) ?? null;
}

const HABIT_KEY = "charm_standalone_quran_habits_v1";
interface LocalHabitStore {
  daily_goal: number;
  preferred_reciter: string;
  last_surah: number;
  days: Record<string, { verses: number; seconds: number; sessions: number; surahs: number[] }>;
}

function todayIso(): string {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

function loadHabitStore(): LocalHabitStore {
  try {
    const raw = localStorage.getItem(HABIT_KEY);
    if (raw) {
      const p = JSON.parse(raw);
      if (p && typeof p === "object") {
        return {
          daily_goal: Number(p.daily_goal) || 10,
          preferred_reciter: String(p.preferred_reciter || "alafasy"),
          last_surah: Number(p.last_surah) || 18,
          days: p.days || {},
        };
      }
    }
  } catch {
    /* ignore */
  }
  return { daily_goal: 10, preferred_reciter: "alafasy", last_surah: 18, days: {} };
}

function saveHabitStore(st: LocalHabitStore): void {
  try {
    localStorage.setItem(HABIT_KEY, JSON.stringify(st));
  } catch {
    /* ignore */
  }
}

export function getStandaloneHabits(): QuranHabitStats {
  const st = loadHabitStore();
  const goal = Math.max(1, st.daily_goal);
  const now = new Date();
  const dkOf = (off: number) => {
    const d = new Date(now);
    d.setDate(d.getDate() - off);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  };
  const agg = (nDays: number) => {
    let verses = 0;
    let seconds = 0;
    let days_active = 0;
    const sSet = new Set<number>();
    for (let i = 0; i < nDays; i++) {
      const it = st.days[dkOf(i)];
      if (!it) continue;
      verses += it.verses || 0;
      seconds += it.seconds || 0;
      if ((it.verses || 0) > 0 || (it.seconds || 0) >= 20) days_active++;
      (it.surahs || []).forEach((x) => sSet.add(x));
    }
    return { verses, minutes: Math.round((seconds / 60) * 10) / 10, seconds: Math.round(seconds), days_active, surahs_count: sSet.size, surahs: Array.from(sSet) };
  };
  const isActive = (dk: string) => {
    const it = st.days[dk];
    return Boolean(it && ((it.verses || 0) > 0 || (it.seconds || 0) >= 20));
  };
  let streak = 0;
  let off = isActive(dkOf(0)) ? 0 : 1;
  while (isActive(dkOf(off))) {
    streak++;
    off++;
  }
  const last_7_days = [];
  const dayLabels = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"];
  for (let i = 6; i >= 0; i--) {
    const d = new Date(now);
    d.setDate(d.getDate() - i);
    const dk = dkOf(i);
    const it = st.days[dk];
    const vc = it?.verses || 0;
    const sc = it?.seconds || 0;
    last_7_days.push({
      day: dk,
      label: dayLabels[d.getDay()],
      verses: vc,
      minutes: Math.round((sc / 60) * 10) / 10,
      active: vc > 0 || sc >= 20,
      met_goal: vc >= goal,
    });
  }
  const tKey = todayIso();
  const td = st.days[tKey] || { verses: 0, seconds: 0, sessions: 0, surahs: [] };
  return {
    daily_goal: goal,
    preferred_reciter: st.preferred_reciter,
    last_surah: st.last_surah,
    streak_days: streak,
    goal_streak_days: streak,
    best_streak: streak,
    today: {
      day: tKey,
      verses: td.verses,
      minutes: Math.round((td.seconds / 60) * 10) / 10,
      seconds: Math.round(td.seconds),
      sessions: td.sessions,
      surahs: td.surahs,
      goal,
      pct: Math.min(100, Math.round((td.verses / goal) * 100)),
    },
    week: agg(7),
    month: agg(30),
    last_7_days,
  };
}

export function logStandaloneHabit(body: { verses?: number; seconds?: number; surah?: number; session_inc?: number }): QuranHabitStats {
  const st = loadHabitStore();
  const dk = todayIso();
  const cur = st.days[dk] || { verses: 0, seconds: 0, sessions: 0, surahs: [] };
  cur.verses += Math.max(0, Math.round(body.verses || 0));
  cur.seconds += Math.max(0, Number(body.seconds || 0));
  cur.sessions += Math.max(0, Math.round(body.session_inc || 0));
  if (body.surah && body.surah >= 1 && body.surah <= 114) {
    if (!cur.surahs.includes(body.surah)) cur.surahs.push(body.surah);
    st.last_surah = body.surah;
  }
  st.days[dk] = cur;
  saveHabitStore(st);
  return getStandaloneHabits();
}

export function updateStandaloneGoal(body: { daily_goal?: number; preferred_reciter?: string }): QuranHabitStats {
  const st = loadHabitStore();
  if (body.daily_goal !== undefined) st.daily_goal = Math.max(1, Math.min(500, Math.round(body.daily_goal)));
  if (body.preferred_reciter) st.preferred_reciter = body.preferred_reciter;
  saveHabitStore(st);
  return getStandaloneHabits();
}

let _chaptersMem: SurahMeta[] | null = null;
export async function standaloneQuranCatalog(): Promise<QuranCatalogResp> {
  if (!_chaptersMem) {
    try {
      const cached = localStorage.getItem("charm_quran_chapters_114");
      if (cached) {
        const arr = JSON.parse(cached);
        if (Array.isArray(arr) && arr.length === 114) _chaptersMem = arr;
      }
    } catch {
      /* ignore */
    }
  }
  if (!_chaptersMem) {
    try {
      const r = await fetch("https://api.quran.com/api/v4/chapters?language=en");
      if (r.ok) {
        const j = await r.json();
        _chaptersMem = (j.chapters || []).map((c: Record<string, unknown>) => ({
          number: Number(c.id),
          name_simple: String(c.name_simple || ""),
          name_arabic: String(c.name_arabic || ""),
          translated_name: String((c.translated_name as Record<string, unknown>)?.name || ""),
          verses_count: Number(c.verses_count || 0),
          revelation_place: String(c.revelation_place || "makkah"),
          bismillah_pre: Boolean(c.bismillah_pre ?? true),
        }));
        try {
          localStorage.setItem("charm_quran_chapters_114", JSON.stringify(_chaptersMem));
        } catch {
          /* ignore */
        }
      }
    } catch {
      /* offline AP mode */
    }
  }
  return {
    surahs: _chaptersMem && _chaptersMem.length ? _chaptersMem : FALLBACK_SURAHS,
    reciters: RECITERS,
    shortcuts: SHORTCUTS,
    habits: getStandaloneHabits(),
  };
}

export async function standaloneSurahVerses(surah: number): Promise<SurahVersesResp> {
  const cacheKey = `charm_q_s_${surah}`;
  try {
    const raw = localStorage.getItem(cacheKey);
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed?.verses?.length) return parsed;
    }
  } catch {
    /* ignore */
  }
  const cat = await standaloneQuranCatalog();
  const info = cat.surahs.find((s) => s.number === surah) || FALLBACK_SURAHS[0];
  const r = await fetch(
    `https://api.quran.com/api/v4/verses/by_chapter/${surah}?words=false&translations=20&fields=text_uthmani&per_page=300`,
  );
  if (!r.ok) throw new Error("Connect MagPuck to Wi-Fi/Hotspot to fetch Surah verses");
  const j = await r.json();
  const verses = (j.verses || []).map((v: Record<string, unknown>, idx: number) => {
    const trList = (v.translations as { text?: string }[]) || [];
    const tr = String(trList[0]?.text || "")
      .replace(/<sup[^>]*>.*?<\/sup>/gi, "")
      .replace(/<[^>]+>/g, "")
      .trim();
    return {
      number: Number(v.verse_number || idx + 1),
      verse_key: String(v.verse_key || `${surah}:${idx + 1}`),
      arabic: String(v.text_uthmani || "").trim(),
      translation: tr,
    };
  });
  const payload: SurahVersesResp = { ...info, verses_count: verses.length, source: "quran.com", verses };
  try {
    localStorage.setItem(cacheKey, JSON.stringify(payload));
  } catch {
    /* quota ok */
  }
  return payload;
}

export async function standalonePlaySurahOnEsp(surah: number, reciterKey: string): Promise<{
  tid: string;
  title: string;
  reciterShort: string;
  lyrics: TrackLyrics;
  habits: QuranHabitStats;
}> {
  const rec = RECITERS.find((r) => r.key === reciterKey) || RECITERS[0];
  const meta = RECITER_META[rec.key] || RECITER_META.alafasy;
  const vdata = await standaloneSurahVerses(surah);
  let mp3Url = meta.mp3(surah);
  const tsMap = new Map<string, number>();

  if (meta.qcomId) {
    try {
      const sr = await fetch(`https://api.quran.com/api/v4/chapter_recitations/${meta.qcomId}/${surah}?segments=true`);
      if (sr.ok) {
        const sj = await sr.json();
        const af = sj.audio_file || {};
        if (af.audio_url) mp3Url = String(af.audio_url);
        for (const t of af.timestamps || []) {
          if (t.verse_key && t.timestamp_from !== undefined) {
            tsMap.set(String(t.verse_key), Math.round(Number(t.timestamp_from) / 10) / 100);
          }
        }
      }
    } catch {
      /* fallback mp3Url */
    }
  }

  const title = `Surah ${String(surah).padStart(3, "0")} · ${vdata.name_simple}`;
  const tid = `q_${surah}_${rec.key}`;
  let acc = 2.5;
  const lines = vdata.verses.map((v) => {
    const t = tsMap.has(v.verse_key) ? tsMap.get(v.verse_key)! : acc;
    acc = t + Math.max(2.5, v.arabic.length * 0.09);
    return { t, text: v.arabic, translation: v.translation, verse_key: v.verse_key, ayah: v.number };
  });
  const lyrics: TrackLyrics = {
    found: true,
    synced: true,
    exact_sync: tsMap.size >= Math.max(1, vdata.verses.length / 2),
    lines,
    track_name: title,
    artist_name: rec.short,
    offset_s: 0,
    source: "quran.com_standalone",
    quran_meta: {
      surah,
      name_simple: vdata.name_simple,
      name_arabic: vdata.name_arabic,
      translated_name: vdata.translated_name,
      reciter: rec.key,
      reciter_name: rec.name,
      verses_count: vdata.verses.length,
    },
  };
  _standaloneLyrics.set(tid, lyrics);

  const playRes = await fetch("/api/radio/play", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ url: mp3Url, name: title, track_id: tid, artist: rec.short }),
  });
  if (!playRes.ok) throw new Error(await playRes.text());

  const habits = logStandaloneHabit({ surah, session_inc: 1 });
  return { tid, title, reciterShort: rec.short, lyrics, habits };
}

// Custom standalone radio stations persisted in phone localStorage
const CUSTOM_RAD_KEY = "charm_standalone_radio_custom_v1";
export function loadCustomRadioStations(): RadioStation[] {
  try {
    const raw = localStorage.getItem(CUSTOM_RAD_KEY);
    return raw ? JSON.parse(raw) : [];
  } catch {
    return [];
  }
}
export function saveCustomRadioStations(list: RadioStation[]): void {
  try {
    localStorage.setItem(CUSTOM_RAD_KEY, JSON.stringify(list));
  } catch {
    /* ignore */
  }
}

// -----------------------------------------------------------------------------
// Phone-Side Standalone Video & Timelapse Recorder (Canvas + MediaRecorder)
// Records straight from the live Port 81 MJPEG viewfinder onto the phone —
// uses 0 bytes of ESP32 Flash and downloads playable MP4/WebM right on Stop!
// -----------------------------------------------------------------------------
interface StandaloneRecSession {
  active: boolean;
  kind: "video" | "timelapse";
  startedAt: number;
  targetFps: number;
  intervalS: number;
  frames: number;
  bytes: number;
  timer: number | null;
  recorder: MediaRecorder | null;
  chunks: Blob[];
  canvas: HTMLCanvasElement | null;
  mimeType: string;
  lastId: string | null;
}

const _rec: StandaloneRecSession = {
  active: false,
  kind: "video",
  startedAt: 0,
  targetFps: 15,
  intervalS: 2,
  frames: 0,
  bytes: 0,
  timer: null,
  recorder: null,
  chunks: [],
  canvas: null,
  mimeType: "video/mp4",
  lastId: null,
};

function pickRecorderMime(): string {
  if (typeof MediaRecorder === "undefined") return "";
  const candidates = [
    "video/mp4;codecs=avc1.42E01E",
    "video/mp4",
    "video/webm;codecs=vp9",
    "video/webm;codecs=vp8",
    "video/webm",
  ];
  for (const m of candidates) {
    try {
      if (MediaRecorder.isTypeSupported(m)) return m;
    } catch {
      /* ignore */
    }
  }
  return "";
}

export function getStandaloneVideoStatus(): VideoStatus {
  const active = _rec.active && _rec.kind === "video";
  const elapsed = active ? Math.max(0.1, (Date.now() - _rec.startedAt) / 1000) : 0;
  return {
    active,
    compiling: false,
    with_audio: false,
    target_fps: _rec.targetFps,
    quality: "balanced",
    resolution: "vga",
    frames_captured: active ? _rec.frames : 0,
    fps: active ? Math.round((_rec.frames / elapsed) * 10) / 10 : 0,
    elapsed_s: Math.round(elapsed * 10) / 10,
    bytes: active ? _rec.bytes : 0,
    rms_pct: 0,
    peak_pct: 0,
    peak_db: -60,
    last_photo_id: _rec.lastId,
  };
}

export function getStandaloneTimelapseStatus(): TimelapseStatus {
  const active = _rec.active && _rec.kind === "timelapse";
  const elapsed = active ? Math.max(0.1, (Date.now() - _rec.startedAt) / 1000) : 0;
  return {
    active,
    compiling: false,
    with_audio: false,
    interval_s: _rec.intervalS,
    out_fps: 12,
    frames_captured: active ? _rec.frames : 0,
    max_frames: 600,
    elapsed_s: Math.round(elapsed * 10) / 10,
    last_photo_id: _rec.lastId,
  };
}

function findLiveViewfinderImg(): HTMLImageElement | null {
  const candidates = [
    document.getElementById("charm-live-img-mobile"),
    document.getElementById("charm-live-img"),
  ] as (HTMLImageElement | null)[];
  for (const el of candidates) {
    if (el && el.complete && el.naturalWidth >= 16) return el;
  }
  return candidates[0] ?? candidates[1] ?? null;
}

function startCanvasRec(kind: "video" | "timelapse", fps: number, intervalS: number): void {
  if (_rec.active) return;
  const img = findLiveViewfinderImg();
  if (!img || !img.complete || img.naturalWidth < 16) {
    throw new Error("Live viewfinder is not ready yet — wait 1s and try again");
  }
  const mime = pickRecorderMime();
  if (!mime) {
    throw new Error("Browser MediaRecorder unavailable — use the native iOS app or Safari 16+");
  }
  const canvas = document.createElement("canvas");
  canvas.width = img.naturalWidth || 640;
  canvas.height = img.naturalHeight || 480;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas unavailable");

  ctx.drawImage(img, 0, 0, canvas.width, canvas.height);

  const stream = canvas.captureStream(kind === "video" ? Math.max(6, Math.min(20, fps)) : 12);
  const recorder = new MediaRecorder(stream, { mimeType: mime, videoBitsPerSecond: 1_800_000 });
  _rec.active = true;
  _rec.kind = kind;
  _rec.startedAt = Date.now();
  _rec.targetFps = fps;
  _rec.intervalS = intervalS;
  _rec.frames = 1;
  _rec.bytes = 0;
  _rec.chunks = [];
  _rec.canvas = canvas;
  _rec.recorder = recorder;
  _rec.mimeType = mime;

  recorder.ondataavailable = (ev) => {
    if (ev.data && ev.data.size > 0) {
      _rec.chunks.push(ev.data);
      _rec.bytes += ev.data.size;
    }
  };
  recorder.start(500);

  const stepMs = kind === "video" ? Math.max(55, Math.round(1000 / Math.max(6, fps))) : Math.max(500, intervalS * 1000);
  _rec.timer = window.setInterval(() => {
    const live = findLiveViewfinderImg();
    if (!live || !live.complete || live.naturalWidth < 16 || !_rec.canvas) return;
    try {
      ctx.drawImage(live, 0, 0, _rec.canvas.width, _rec.canvas.height);
      _rec.frames += 1;
    } catch {
      /* ignore transient draw error */
    }
  }, stepMs);
}

async function stopCanvasRec(): Promise<{ item: PhotoItem; blobUrl: string; filename: string }> {
  if (!_rec.active || !_rec.recorder) {
    throw new Error("No active standalone recording");
  }
  if (_rec.timer !== null) {
    window.clearInterval(_rec.timer);
    _rec.timer = null;
  }
  const rec = _rec.recorder;
  const dur = Math.max(0.5, (Date.now() - _rec.startedAt) / 1000);
  const frames = _rec.frames;
  const w = _rec.canvas?.width || 640;
  const h = _rec.canvas?.height || 480;
  const kind = _rec.kind;
  const ext = _rec.mimeType.includes("mp4") ? "mp4" : "webm";

  const blob = await new Promise<Blob>((resolve) => {
    rec.onstop = () => resolve(new Blob(_rec.chunks, { type: _rec.mimeType || "video/mp4" }));
    try {
      rec.stop();
    } catch {
      resolve(new Blob(_rec.chunks, { type: _rec.mimeType || "video/mp4" }));
    }
  });

  _rec.active = false;
  _rec.recorder = null;
  _rec.canvas = null;

  const ts = new Date().toISOString().replace(/[-:T.Z]/g, "").slice(0, 14);
  const filename = `${kind === "timelapse" ? "LAPSE" : "VID"}_${ts}.${ext}`;
  const blobUrl = URL.createObjectURL(blob);
  _rec.lastId = filename;

  try {
    const a = document.createElement("a");
    a.href = blobUrl;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    setTimeout(() => a.remove(), 400);
  } catch {
    /* ignore */
  }

  const item: PhotoItem = {
    id: filename,
    created_at: Math.floor(Date.now() / 1000),
    mode: kind === "timelapse" ? "timelapse" : "video",
    width: w,
    height: h,
    sensor: "OV3660",
    has_live: true,
    has_audio: false,
    has_burst: false,
    burst_count: frames,
    ir_pwm: 0,
    orig_bytes: blob.size,
    edit: {
      preset: "pixel_hdr",
      exposure: 0,
      contrast: 8,
      highlights: -16,
      shadows: 16,
      warmth: 3,
      saturation: 8,
      vignette: 10,
      grain: 6,
      sharpness: 28,
      undistort: 45,
      ir_fix: true,
      date_stamp: false,
      frame_style: "none",
    },
    meta: { duration_s: Math.round(dur * 10) / 10, standalone_video_url: blobUrl },
  };
  return { item, blobUrl, filename };
}

export function standaloneVideoStart(fps = 12): { video: VideoStatus } {
  startCanvasRec("video", fps, 1);
  return { video: getStandaloneVideoStatus() };
}

export async function standaloneVideoStop(): Promise<{ item: PhotoItem; video: VideoStatus }> {
  const { item } = await stopCanvasRec();
  return { item, video: getStandaloneVideoStatus() };
}

export function standaloneTimelapseStart(intervalS = 2): { timelapse: TimelapseStatus } {
  startCanvasRec("timelapse", 12, intervalS);
  return { timelapse: getStandaloneTimelapseStatus() };
}

export async function standaloneTimelapseStop(): Promise<{ item: PhotoItem; timelapse: TimelapseStatus }> {
  const { item } = await stopCanvasRec();
  return { item, timelapse: getStandaloneTimelapseStatus() };
}
