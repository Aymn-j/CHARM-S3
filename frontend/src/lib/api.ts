import {
  getLocalPhotoEdit,
  getStandaloneHabits,
  getStandaloneLyrics,
  getStandaloneTimelapseStatus,
  getStandaloneVideoStatus,
  isStandaloneMode,
  loadCustomRadioStations,
  logStandaloneHabit,
  saveCustomRadioStations,
  setLocalPhotoEdit,
  setStandaloneMode,
  STANDALONE_PRESETS,
  standalonePlaySurahOnEsp,
  standalonePreviewPhoto,
  standaloneQuranCatalog,
  standaloneSurahVerses,
  standaloneTimelapseStart,
  standaloneTimelapseStop,
  standaloneVideoStart,
  standaloneVideoStop,
  updateStandaloneGoal,
} from "./standaloneAdapter";
import type {
  AuthSessionResp,
  DarkCalStatus,
  EditParams,
  HistogramData,
  HudStatus,
  IntercomStatus,
  LectureItem,
  LectureStatus,
  MusicLibrary,
  MusicTrack,
  PhotoItem,
  QuranCatalogResp,
  QuranHabitStats,
  RadioStation,
  SentryStatus,
  SpeakerEqMode,
  SpeakerStatus,
  StatusResp,
  SurahVersesResp,
  TimelapseStatus,
  TrackLyrics,
  VideoStatus,
} from "./types";

const TOKEN_STORAGE_KEY = "charm_auth_token";

export function initAuthFromUrl(): string | null {
  try {
    const sp = new URLSearchParams(window.location.search);
    const urlTok = sp.get("token")?.trim();
    if (urlTok) {
      localStorage.setItem(TOKEN_STORAGE_KEY, urlTok);
      sp.delete("token");
      const cleanQ = sp.toString();
      const nextUrl = `${window.location.pathname}${cleanQ ? `?${cleanQ}` : ""}${window.location.hash}`;
      window.history.replaceState({}, "", nextUrl);
      return urlTok;
    }
    return localStorage.getItem(TOKEN_STORAGE_KEY);
  } catch {
    return null;
  }
}

export function getStoredToken(): string | null {
  try {
    return localStorage.getItem(TOKEN_STORAGE_KEY);
  } catch {
    return null;
  }
}

function authHeaders(extra?: HeadersInit): Headers {
  const h = new Headers(extra);
  const tok = getStoredToken();
  if (tok && !h.has("X-Charm-Token")) {
    h.set("X-Charm-Token", tok);
  }
  return h;
}

function withTokenQuery(url: string): string {
  const tok = getStoredToken();
  if (!tok) return url;
  const host = typeof window !== "undefined" ? window.location.hostname : "localhost";
  if (host === "localhost" || host === "127.0.0.1") return url;
  const sep = url.includes("?") ? "&" : "?";
  return `${url}${sep}token=${encodeURIComponent(tok)}`;
}

async function req<T>(url: string, init?: RequestInit): Promise<T> {
  const h = authHeaders(init?.headers);
  if (!h.has("Content-Type") && !(init?.body instanceof FormData)) {
    h.set("Content-Type", "application/json");
  }
  const res = await fetch(url, { ...init, headers: h });
  if (!res.ok) {
    const txt = await res.text();
    throw new Error(txt || `HTTP ${res.status}`);
  }
  return res.json();
}

export const api = {
  authSession: () => req<AuthSessionResp>("/api/auth/session"),
  status: async () => {
    const s = await req<StatusResp>("/api/status");
    if (s?.standalone) {
      setStandaloneMode(true);
      if (!s.presets || Object.keys(s.presets).length === 0) {
        s.presets = STANDALONE_PRESETS;
      }
      const vSt = getStandaloneVideoStatus();
      if (vSt.active) s.video = vSt;
      const tSt = getStandaloneTimelapseStatus();
      if (tSt.active) s.timelapse = tSt;
    }
    return s;
  },
  histogram: (photoId?: string) =>
    isStandaloneMode()
      ? Promise.resolve({
          bins_r: new Array(64).fill(0),
          bins_g: new Array(64).fill(0),
          bins_b: new Array(64).fill(0),
          bins_l: new Array(64).fill(0),
          mean_luma: 120,
          clip_hi_pct: 0,
          clip_lo_pct: 0,
          sharpness: 0,
          scene_label: "Standalone ESP32",
        } as HistogramData)
      : req<HistogramData>(photoId ? `/api/histogram?photo_id=${encodeURIComponent(photoId)}` : "/api/histogram"),
  demo: (on: boolean) =>
    isStandaloneMode()
      ? Promise.resolve({ demo: false })
      : req<{ demo: boolean }>("/api/demo", { method: "POST", body: JSON.stringify({ on }) }),
  releaseUsb: (on: boolean) =>
    isStandaloneMode()
      ? Promise.resolve({ paused: false })
      : req<{ paused: boolean }>("/api/hardware/release", { method: "POST", body: JSON.stringify({ on }) }),
  cmd: (cmd: string) => req<{ ok: boolean }>("/api/hardware/command", { method: "POST", body: JSON.stringify({ cmd }) }),
  darkCal: (action: "capture" | "clear") =>
    isStandaloneMode()
      ? Promise.resolve({ dark_cal: { active: false, width: 0, height: 0, frames: 0, hot_pixels: 0 } })
      : req<{ dark_cal: DarkCalStatus }>("/api/calibrate/dark", { method: "POST", body: JSON.stringify({ action }) }),
  sentry: (cfg: {
    enabled: boolean;
    cooldown_s?: number;
    sensitivity?: string;
    zone?: string;
    capture_mode?: string;
    chime?: boolean;
    show_boxes?: boolean;
  }) => req<{ sentry: SentryStatus }>("/api/sentry", { method: "POST", body: JSON.stringify(cfg) }),
  sentryClear: () => req<{ sentry: SentryStatus }>("/api/sentry/clear", { method: "POST" }),
  hud: (patch: Partial<HudStatus>) => req<{ hud: HudStatus }>("/api/hud", { method: "POST", body: JSON.stringify(patch) }),
  timelapseStart: (interval_s: number, out_fps: number, with_audio = true) =>
    isStandaloneMode()
      ? Promise.resolve(standaloneTimelapseStart(interval_s))
      : req<{ timelapse: TimelapseStatus }>("/api/timelapse/start", { method: "POST", body: JSON.stringify({ interval_s, out_fps, with_audio }) }),
  timelapseStop: () =>
    isStandaloneMode()
      ? standaloneTimelapseStop()
      : req<{ item: PhotoItem; timelapse: TimelapseStatus }>("/api/timelapse/stop", { method: "POST" }),
  videoStart: (opts?: {
    with_audio?: boolean;
    target_fps?: number;
    quality?: "compact" | "balanced" | "high";
    resolution?: "qvga" | "vga";
  }) =>
    isStandaloneMode()
      ? Promise.resolve(standaloneVideoStart(opts?.target_fps ?? 12))
      : req<{ video: VideoStatus }>("/api/video/start", {
          method: "POST",
          body: JSON.stringify({
            with_audio: opts?.with_audio ?? true,
            target_fps: opts?.target_fps ?? 15,
            quality: opts?.quality ?? "balanced",
            resolution: opts?.resolution ?? "vga",
          }),
        }),
  videoStop: () =>
    isStandaloneMode()
      ? standaloneVideoStop()
      : req<{ item: PhotoItem; video: VideoStatus }>("/api/video/stop", { method: "POST" }),
  setLiveEdit: (edit: EditParams) =>
    isStandaloneMode()
      ? Promise.resolve({ live_edit: edit })
      : req<{ live_edit: EditParams }>("/api/live-edit", { method: "POST", body: JSON.stringify(edit) }),
  capture: async (mode: "photo" | "raw_yuv" | "burst_hdr" | "bracket_hdr" | "live_photo", edit?: EditParams) => {
    if (isStandaloneMode()) {
      const res = await fetch("/api/capture?save=1");
      if (!res.ok) throw new Error((await res.text()) || `HTTP ${res.status}`);
      const saved = res.headers.get("X-Saved-File") || `IMG_${Date.now()}.jpg`;
      const blob = await res.blob();
      const item: PhotoItem = {
        id: saved,
        created_at: Math.floor(Date.now() / 1000),
        mode: "photo",
        width: 2048,
        height: 1536,
        sensor: "OV3660",
        has_live: false,
        has_audio: false,
        has_burst: false,
        burst_count: 1,
        ir_pwm: 0,
        orig_bytes: blob.size,
        edit: edit || ({ preset: "pixel_hdr", exposure: 0, contrast: 8, highlights: -16, shadows: 16, warmth: 3, saturation: 8, vignette: 10, grain: 6, sharpness: 28, undistort: 45, ir_fix: true, date_stamp: false, frame_style: "none" } as EditParams),
        meta: { rtx_status: "done", standalone: true },
      };
      if (edit) setLocalPhotoEdit(saved, edit);
      return item;
    }
    return req<PhotoItem>("/api/capture", { method: "POST", body: JSON.stringify({ mode, burst_count: 5, with_audio: true, edit }) });
  },
  photos: async () => {
    if (isStandaloneMode()) {
      const list = await req<{ name: string; size: number }[]>("/api/gallery");
      const defEdit: EditParams = {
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
      };
      const items: PhotoItem[] = [...list].reverse().map((f, idx) => ({
        id: f.name,
        created_at: Math.floor(Date.now() / 1000) - idx * 5,
        mode: f.name.startsWith("SENTRY_") ? "sentry_person" : "photo",
        width: 2048,
        height: 1536,
        sensor: "OV3660",
        has_live: false,
        has_audio: false,
        has_burst: false,
        burst_count: 1,
        ir_pwm: 0,
        orig_bytes: f.size,
        edit: getLocalPhotoEdit(f.name) || defEdit,
        meta: { rtx_status: "done", standalone: true },
      }));
      return { photos: items };
    }
    return req<{ photos: PhotoItem[] }>("/api/photos");
  },
  photoFilterPreviews: (id: string) =>
    isStandaloneMode()
      ? Promise.resolve({ previews: {} as Record<string, string> })
      : req<{ previews: Record<string, string> }>(`/api/photos/${encodeURIComponent(id)}/previews`),
  previewPhoto: async (
    id: string,
    edit: EditParams,
    revision: number,
    signal?: AbortSignal,
  ): Promise<{ blob: Blob; revision: number }> => {
    if (isStandaloneMode()) {
      return standalonePreviewPhoto(id, edit, revision);
    }
    const res = await fetch(`/api/photos/${encodeURIComponent(id)}/preview`, {
      method: "POST",
      headers: authHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify({ edit, revision }),
      signal,
    });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    const revHdr = Number(res.headers.get("X-Charm-Revision") ?? revision);
    return { blob: await res.blob(), revision: Number.isFinite(revHdr) ? revHdr : revision };
  },
  editPhoto: async (id: string, edit: EditParams) => {
    if (isStandaloneMode()) {
      setLocalPhotoEdit(id, edit);
      return {
        id,
        created_at: Math.floor(Date.now() / 1000),
        mode: "photo",
        width: 2048,
        height: 1536,
        sensor: "OV3660",
        has_live: false,
        has_audio: false,
        has_burst: false,
        burst_count: 1,
        ir_pwm: 0,
        orig_bytes: 0,
        edit,
        meta: { rtx_status: "done", standalone: true },
      } as PhotoItem;
    }
    return req<PhotoItem>(`/api/photos/${encodeURIComponent(id)}/edit`, { method: "POST", body: JSON.stringify(edit) });
  },
  deletePhoto: (id: string) =>
    isStandaloneMode()
      ? req<{ deleted: string }>(`/api/photo?name=${encodeURIComponent(id)}`, { method: "DELETE" })
      : req<{ deleted: string }>(`/api/photos/${encodeURIComponent(id)}`, { method: "DELETE" }),
  exportZipUrl: () => withTokenQuery("/api/export/zip"),
  telemetryWsUrl: () => {
    const proto = typeof window !== "undefined" && window.location.protocol === "https:" ? "wss:" : "ws:";
    const host = typeof window !== "undefined" ? window.location.host : "127.0.0.1:4010";
    return `${proto}//${host}${withTokenQuery("/ws/telemetry")}`;
  },
  streamUrl: (raw: boolean, opts?: { w?: number; q?: number; fps?: number; r?: number }) => {
    if (isStandaloneMode() && typeof window !== "undefined") {
      const base = `${window.location.protocol}//${window.location.hostname}:81/stream`;
      return opts?.r ? `${base}?r=${opts.r}` : base;
    }
    let url = `/api/stream?raw=${raw ? 1 : 0}`;
    if (opts?.w) url += `&w=${Math.round(opts.w)}`;
    if (opts?.q) url += `&q=${Math.round(opts.q)}`;
    if (opts?.fps) url += `&fps=${Math.round(opts.fps)}`;
    if (opts?.r) url += `&r=${Math.round(opts.r)}`;
    return withTokenQuery(url);
  },
  fileUrl: (
    id: string,
    kind: "rendered" | "orig" | "thumb" | "raw_aligned" | "live" | "live_gif" | "live_mp4" | "audio",
    ver?: number,
    align?: { undistort?: number; rotate?: number; aspect?: string },
  ) => {
    if (isStandaloneMode()) {
      return `/api/photo?name=${encodeURIComponent(id)}${ver ? `&v=${ver}` : ""}`;
    }
    let url = `/api/photos/${encodeURIComponent(id)}/file?kind=${kind}${ver ? `&v=${ver}` : ""}`;
    if (kind === "raw_aligned" && align) {
      if (align.undistort !== undefined) url += `&undistort=${align.undistort}`;
      if (align.rotate !== undefined) url += `&rotate=${align.rotate}`;
      if (align.aspect) url += `&aspect=${encodeURIComponent(align.aspect)}`;
    }
    return withTokenQuery(url);
  },
  lectures: () => req<{ lectures: LectureItem[] }>("/api/lectures"),
  lectureStart: (title: string) => req<{ lecture: LectureStatus }>("/api/lecture/start", { method: "POST", body: JSON.stringify({ title }) }),
  lectureStop: () => req<{ item: LectureItem; lecture: LectureStatus }>("/api/lecture/stop", { method: "POST" }),
  lectureRename: (id: string, title: string) =>
    isStandaloneMode()
      ? Promise.resolve({ item: { id, title, created_at: Math.floor(Date.now() / 1000), duration_s: 0, sample_rate: 16000, bytes: 0, meta: {} } as LectureItem })
      : req<{ item: LectureItem }>(`/api/lectures/${encodeURIComponent(id)}`, { method: "PATCH", body: JSON.stringify({ title }) }),
  lectureDelete: (id: string) =>
    isStandaloneMode()
      ? req<{ deleted: string }>(`/api/lectures/delete?name=${encodeURIComponent(id)}`, { method: "DELETE" })
      : req<{ deleted: string }>(`/api/lectures/${encodeURIComponent(id)}`, { method: "DELETE" }),
  lecturePlaySpeaker: (id: string, volume = 80, eqMode: SpeakerEqMode = "voice_hd") =>
    isStandaloneMode()
      ? req<{ speaker: SpeakerStatus }>("/api/lectures/play", { method: "POST", body: JSON.stringify({ name: id, volume }) })
      : req<{ speaker: SpeakerStatus }>(`/api/lectures/${encodeURIComponent(id)}/play_speaker`, {
          method: "POST",
          body: JSON.stringify({ volume, eq_mode: eqMode }),
        }),
  lectureFileUrl: (id: string, kind: "enhanced" | "raw" = "enhanced") =>
    isStandaloneMode()
      ? `/api/lectures/file?name=${encodeURIComponent(id)}`
      : withTokenQuery(`/api/lectures/${encodeURIComponent(id)}/file?kind=${kind}`),
  speakerPlay: async (
    fileOrBlob: Blob | File | null,
    filename: string,
    title: string,
    volume: number,
    eqMode: SpeakerEqMode = "weeknd",
    demoTrack = false,
    pcmSr = 0,
  ): Promise<{ speaker: SpeakerStatus }> => {
    const fd = new FormData();
    if (fileOrBlob) fd.append("file", fileOrBlob, filename || "track.bin");
    fd.append("title", title);
    fd.append("volume", String(volume));
    fd.append("eq_mode", eqMode);
    fd.append("pcm_sr", String(pcmSr));
    fd.append("demo_track", demoTrack ? "true" : "false");
    const res = await fetch("/api/speaker/play", { method: "POST", headers: authHeaders(), body: fd });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    return res.json();
  },
  speakerPause: () => req<{ speaker: SpeakerStatus }>("/api/speaker/pause", { method: "POST" }),
  speakerSeek: (pos_s: number) => req<{ speaker: SpeakerStatus }>("/api/speaker/seek", { method: "POST", body: JSON.stringify({ pos_s }) }),
  speakerEq: (eq_mode: SpeakerEqMode) => req<{ speaker: SpeakerStatus }>("/api/speaker/eq", { method: "POST", body: JSON.stringify({ eq_mode }) }),
  speakerStop: () => req<{ speaker: SpeakerStatus }>("/api/speaker/stop", { method: "POST" }),
  speakerVolume: (volume: number) => req<{ speaker: SpeakerStatus }>("/api/speaker/volume", { method: "POST", body: JSON.stringify({ volume }) }),
  speakerHifi: (enabled: boolean) => req<{ speaker: SpeakerStatus }>("/api/speaker/hifi", { method: "POST", body: JSON.stringify({ enabled }) }),
  speakerOutput: (target: "iphone" | "esp") => req<{ speaker: SpeakerStatus }>("/api/speaker/output", { method: "POST", body: JSON.stringify({ target }) }),
  speakerSleep: (minutes: number) => req<{ speaker: SpeakerStatus }>("/api/speaker/sleep", { method: "POST", body: JSON.stringify({ minutes }) }),
  musicLibrary: () => req<MusicLibrary>("/api/music/library"),
  musicImport: async (
    fileOrBlob: Blob | File,
    filename: string,
    name: string,
    artist: string,
    isVideo: boolean,
    playlistId: string,
    pcmSr = 0,
  ): Promise<{ track: MusicTrack; library: MusicLibrary; preprocess_ms?: number }> => {
    if (isStandaloneMode()) {
      if (!/\.mp3$/i.test(filename)) {
        throw new Error("Standalone ESP32 plays MP3 files directly (connect to Laptop Studio for FLAC/M4A/WAV).");
      }
      const cleanStem = filename
        .replace(/\.mp3$/i, "")
        .replace(/[^a-zA-Z0-9_-]+/g, "_")
        .replace(/^_+|_+$/g, "")
        .slice(0, 42) || `track_${Date.now() % 10000}`;
      const safeName = `${cleanStem}.mp3`;
      const res = await fetch(`/api/music/upload?name=${encodeURIComponent(safeName)}`, {
        method: "POST",
        headers: { "Content-Type": "audio/mpeg" },
        body: fileOrBlob,
      });
      if (!res.ok) {
        const txt = await res.text();
        throw new Error(txt || `Upload failed (HTTP ${res.status})`);
      }
      return res.json();
    }
    const fd = new FormData();
    fd.append("file", fileOrBlob, filename);
    fd.append("name", name);
    fd.append("artist", artist);
    fd.append("is_video", isVideo ? "true" : "false");
    fd.append("playlist_id", playlistId);
    fd.append("pcm_sr", String(pcmSr));
    const res = await fetch("/api/music/import", { method: "POST", headers: authHeaders(), body: fd });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    return res.json();
  },
  musicUpdateTrack: (tid: string, body: { name?: string; artist?: string }) =>
    req<{ track: MusicTrack; library: MusicLibrary }>(`/api/music/tracks/${encodeURIComponent(tid)}`, {
      method: "PATCH",
      body: JSON.stringify(body),
    }),
  musicMoveTrack: (tid: string, to_playlist_id: string, from_playlist_id?: string, keep_source = false) =>
    req<{ library: MusicLibrary }>(`/api/music/tracks/${encodeURIComponent(tid)}/move`, {
      method: "POST",
      body: JSON.stringify({ to_playlist_id, from_playlist_id, keep_source }),
    }),
  musicCreatePlaylist: (name: string) =>
    req<{ playlist: MusicLibrary["playlists"][0]; library: MusicLibrary }>("/api/music/playlists", {
      method: "POST",
      body: JSON.stringify({ name }),
    }),
  musicUpdatePlaylist: (pid: string, body: { name?: string; track_ids?: string[]; active?: boolean }) =>
    req<{ library: MusicLibrary }>(`/api/music/playlists/${encodeURIComponent(pid)}`, {
      method: "PATCH",
      body: JSON.stringify(body),
    }),
  musicDeletePlaylist: (pid: string) =>
    req<{ library: MusicLibrary }>(`/api/music/playlists/${encodeURIComponent(pid)}`, { method: "DELETE" }),
  musicPlay: (track_id: string, eq_mode: SpeakerEqMode, volume: number) =>
    req<{ speaker: SpeakerStatus }>("/api/music/play", {
      method: "POST",
      body: JSON.stringify({ track_id, eq_mode, volume }),
    }),
  musicDeleteTrack: (tid: string) =>
    isStandaloneMode()
      ? req<{ library: MusicLibrary }>(`/api/music/delete?name=${encodeURIComponent(tid)}`, { method: "DELETE" })
      : req<{ library: MusicLibrary }>(`/api/music/tracks/${encodeURIComponent(tid)}`, { method: "DELETE" }),
  musicToggleFav: (tid: string) =>
    isStandaloneMode()
      ? api.musicLibrary().then((library) => ({ id: tid, fav: false, library }))
      : req<{ id: string; fav: boolean; library: MusicLibrary }>(`/api/music/tracks/${encodeURIComponent(tid)}/fav`, {
          method: "POST",
        }),
  musicCoverUrl: (tid: string, v?: number | string) =>
    withTokenQuery(`/api/music/tracks/${encodeURIComponent(tid)}/cover${v ? `?v=${v}` : ""}`),
  musicLyrics: (tid: string, opts?: { refresh?: boolean; q?: string }) => {
    if (isStandaloneMode()) {
      const hit = getStandaloneLyrics(tid);
      return Promise.resolve(hit ?? { found: false, synced: false, lines: [], plain: "", offset_s: 0 });
    }
    const qs = new URLSearchParams();
    if (opts?.refresh) qs.set("refresh", "1");
    if (opts?.q?.trim()) qs.set("q", opts.q.trim());
    const qstr = qs.toString();
    return req<import("./types").TrackLyrics>(
      `/api/music/tracks/${encodeURIComponent(tid)}/lyrics${qstr ? `?${qstr}` : ""}`,
    );
  },
  musicLyricsOffset: (tid: string, offset_s: number) =>
    req<import("./types").TrackLyrics>(`/api/music/tracks/${encodeURIComponent(tid)}/lyrics`, {
      method: "PATCH",
      body: JSON.stringify({ offset_s }),
    }),
  musicUploadLyrics: async (tid: string, file: File): Promise<import("./types").TrackLyrics> => {
    const fd = new FormData();
    fd.append("file", file, file.name);
    const res = await fetch(`/api/music/tracks/${encodeURIComponent(tid)}/lyrics`, {
      method: "POST",
      headers: authHeaders(),
      body: fd,
    });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    return res.json();
  },
  musicSyncCover: async (file: File, trackId = ""): Promise<{ updated: boolean; track_id: string | null; has_cover: boolean }> => {
    const fd = new FormData();
    fd.append("file", file, file.name);
    if (trackId) fd.append("track_id", trackId);
    const res = await fetch("/api/music/sync_cover", { method: "POST", headers: authHeaders(), body: fd });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    return res.json();
  },
  musicUploadTrackCover: async (tid: string, file: File): Promise<{ track: MusicTrack; library: MusicLibrary }> => {
    const fd = new FormData();
    fd.append("file", file, file.name);
    const res = await fetch(`/api/music/tracks/${encodeURIComponent(tid)}/cover`, { method: "POST", headers: authHeaders(), body: fd });
    if (!res.ok) {
      const txt = await res.text();
      throw new Error(txt || `HTTP ${res.status}`);
    }
    return res.json();
  },
  quranCatalog: () => (isStandaloneMode() ? standaloneQuranCatalog() : req<QuranCatalogResp>("/api/quran/catalog")),
  quranSurahVerses: (surah: number, refresh = false) =>
    isStandaloneMode()
      ? standaloneSurahVerses(surah)
      : req<SurahVersesResp>(`/api/quran/surah/${surah}/verses${refresh ? "?refresh=1" : ""}`),
  quranImport: async (body: {
    surah: number;
    reciter: string;
    play_now?: boolean;
    eq_mode?: SpeakerEqMode;
    volume?: number;
    force?: boolean;
  }) => {
    if (isStandaloneMode()) {
      const r = await standalonePlaySurahOnEsp(body.surah, body.reciter);
      const lib = await req<MusicLibrary>("/api/music/library").catch(() => ({
        playlists: [{ id: "p_default", name: "My Songs", track_ids: [], created_at: 0 }],
        tracks: [],
        active_playlist_id: "p_default",
      }));
      const st = await req<StatusResp>("/api/status");
      return {
        track: { id: r.tid, name: r.title, artist: r.reciterShort, duration_s: 0, is_video: false, created_at: Date.now() / 1000 },
        reused: false,
        playlist_id: "p_default",
        library: lib,
        lyrics: r.lyrics,
        habits: r.habits,
        speaker: st.speaker as SpeakerStatus,
      };
    }
    return req<{
      track: MusicTrack;
      reused: boolean;
      playlist_id: string;
      library: MusicLibrary;
      lyrics: TrackLyrics | null;
      habits: QuranHabitStats;
      speaker: SpeakerStatus;
    }>("/api/quran/import", { method: "POST", body: JSON.stringify(body) });
  },
  quranLinkTrack: (track_id: string, surah: number) =>
    req<{ track_id: string; lyrics: TrackLyrics; library: MusicLibrary }>("/api/quran/link-track", {
      method: "POST",
      body: JSON.stringify({ track_id, surah }),
    }),
  quranHabits: () => (isStandaloneMode() ? Promise.resolve(getStandaloneHabits()) : req<QuranHabitStats>("/api/quran/habits")),
  quranLogHabit: (body: { verses?: number; seconds?: number; surah?: number; session_inc?: number }) =>
    isStandaloneMode()
      ? Promise.resolve(logStandaloneHabit(body))
      : req<QuranHabitStats>("/api/quran/habits/log", { method: "POST", body: JSON.stringify(body) }),
  quranUpdateGoal: (body: { daily_goal?: number; preferred_reciter?: string }) =>
    isStandaloneMode()
      ? Promise.resolve(updateStandaloneGoal(body))
      : req<QuranHabitStats>("/api/quran/habits/goal", { method: "PATCH", body: JSON.stringify(body) }),
  radioStations: async () => {
    if (isStandaloneMode()) {
      const presets = await req<{ id: string; name: string; cat: string; sub: string; url: string }[]>("/api/radio/presets");
      const base: RadioStation[] = presets.map((p, idx) => ({
        id: p.id,
        name: p.name,
        category: p.cat,
        url: p.url,
        subtitle: p.sub,
        is_custom: false,
        fav: false,
        created_at: idx,
      }));
      const custom = loadCustomRadioStations();
      const st = await req<StatusResp>("/api/status");
      return { stations: [...base, ...custom], speaker: st.speaker as SpeakerStatus };
    }
    return req<{ stations: RadioStation[]; speaker: SpeakerStatus }>("/api/radio/stations");
  },
  radioPlay: async (body: {
    station_id?: string;
    url?: string;
    name?: string;
    subtitle?: string;
    eq_mode?: SpeakerEqMode;
    volume?: number;
  }) => {
    if (isStandaloneMode()) {
      let url = body.url || "";
      let name = body.name || "Live Radio";
      if (!url && body.station_id) {
        const all = await api.radioStations();
        const hit = all.stations.find((s) => s.id === body.station_id);
        if (hit) {
          url = hit.url;
          name = hit.name;
        }
      }
      const st = await req<StatusResp>("/api/radio/play", {
        method: "POST",
        body: JSON.stringify({ url, name, station_id: body.station_id || "" }),
      });
      return { station: null, speaker: st.speaker as SpeakerStatus };
    }
    return req<{ station: RadioStation | null; speaker: SpeakerStatus }>("/api/radio/play", { method: "POST", body: JSON.stringify(body) });
  },
  radioAddStation: async (body: { name: string; url: string; category?: string; subtitle?: string }) => {
    if (isStandaloneMode()) {
      const cur = loadCustomRadioStations();
      const st: RadioStation = {
        id: `rad_c_${Date.now()}`,
        name: body.name,
        url: body.url,
        category: body.category || "custom",
        subtitle: body.subtitle || "Custom Stream",
        is_custom: true,
        fav: false,
        created_at: Date.now() / 1000,
      };
      saveCustomRadioStations([...cur, st]);
      const all = await api.radioStations();
      return { station: st, stations: all.stations };
    }
    return req<{ station: RadioStation; stations: RadioStation[] }>("/api/radio/stations", {
      method: "POST",
      body: JSON.stringify(body),
    });
  },
  radioDeleteStation: async (sid: string) => {
    if (isStandaloneMode()) {
      saveCustomRadioStations(loadCustomRadioStations().filter((x) => x.id !== sid));
      const all = await api.radioStations();
      return { stations: all.stations };
    }
    return req<{ stations: RadioStation[] }>(`/api/radio/stations/${encodeURIComponent(sid)}`, { method: "DELETE" });
  },
  radioToggleFav: async (sid: string) => {
    if (isStandaloneMode()) {
      const all = await api.radioStations();
      return { id: sid, fav: false, stations: all.stations };
    }
    return req<{ id: string; fav: boolean; stations: RadioStation[] }>(`/api/radio/stations/${encodeURIComponent(sid)}/fav`, {
      method: "POST",
    });
  },
  radioProxyUrl: (sid: string) => withTokenQuery(`/api/radio/proxy/${encodeURIComponent(sid)}`),
  puckWifiScan: () => req<{ ssid: string; rssi: number; ch: number }[]>("/api/wifi/scan"),
  puckWifiConfig: (ssid: string, pass: string) =>
    req<{ ok: boolean; ip: string; err?: string }>("/api/wifi/config", { method: "POST", body: JSON.stringify({ ssid, pass }) }),
  puckBleConfig: (body: { mode?: number; owner?: string; rssi?: number }) =>
    req<StatusResp>("/api/ble", { method: "POST", body: JSON.stringify(body) }),
  puckBleScan: () => req<{ name: string; addr: string; rssi: number; owner: boolean }[]>("/api/ble/scan"),
  intercomStart: () => req<{ intercom: IntercomStatus }>("/api/intercom/start", { method: "POST" }),
  intercomStop: () => req<{ intercom: IntercomStatus }>("/api/intercom/stop", { method: "POST" }),
  intercomTalk: (talking: boolean) =>
    req<{ intercom: IntercomStatus }>("/api/intercom/talk", { method: "POST", body: JSON.stringify({ talking }) }),
  intercomRing: () => req<{ intercom: IntercomStatus }>("/api/intercom/ring", { method: "POST" }),
  intercomConfig: (body: { button_mode: boolean }) =>
    req<{ intercom: IntercomStatus }>("/api/intercom/config", { method: "POST", body: JSON.stringify(body) }),
  intercomMicStreamUrl: () => {
    if (typeof window !== "undefined") {
      return `${window.location.protocol}//${window.location.hostname}:82/mic_stream`;
    }
    return "http://192.168.4.1:82/mic_stream";
  },
};
