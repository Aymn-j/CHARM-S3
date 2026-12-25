import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api } from "../lib/api";
import { isStandaloneMode } from "../lib/standaloneAdapter";
import type { MusicLibrary, MusicPlaylist, MusicTrack, SpeakerEqMode, SpeakerStatus } from "../lib/types";

export const NOVA_EQ_CHIPS: { key: SpeakerEqMode; label: string }[] = [
  { key: "flat", label: "FLAT" },
  { key: "bass", label: "BASS+" },
  { key: "deep_bass", label: "BASS++" },
  { key: "weeknd", label: "XO NIGHT" },
  { key: "rnb_glow", label: "R&B GLOW" },
  { key: "lofi_warm", label: "LO-FI" },
  { key: "cinema", label: "CINEMA" },
  { key: "treble", label: "TREBLE+" },
  { key: "vocal", label: "VOCAL" },
  { key: "vocal_boost", label: "VOCAL+" },
  { key: "voice_hd", label: "VOICE HD" },
  { key: "karaoke_cut", label: "KARAOKE" },
  { key: "studio_ref", label: "STUDIO" },
  { key: "night_soft", label: "NIGHT" },
  { key: "classical", label: "CLASS" },
  { key: "electronic", label: "ELEC" },
  { key: "acoustic", label: "ACOUS" },
  { key: "pop", label: "POP" },
  { key: "jazz", label: "JAZZ" },
];

export const NOVA_EQ_GROUPS: { group: string; keys: SpeakerEqMode[] }[] = [
  { group: "Neutral & Night", keys: ["flat", "studio_ref", "night_soft"] },
  { group: "Bass & Darkroom Vibes", keys: ["bass", "deep_bass", "weeknd", "rnb_glow", "cinema", "lofi_warm"] },
  { group: "Vocal, Karaoke & Lecture", keys: ["karaoke_cut", "vocal", "vocal_boost", "voice_hd"] },
  { group: "Genre Masterings", keys: ["treble", "classical", "electronic", "acoustic", "pop", "jazz"] },
];

export interface ImportProgressState {
  total: number;
  done: number;
  currentName: string;
  etaSec: number | null;
  avgSecPerTrack: number | null;
  folderName: string | null;
}

const AUDIO_EXT_RE = /\.(mp3|m4a|aac|wav|flac|ogg|opus|webm|mp4|mkv|mov)$/i;

export type FmpViewMode = "docked" | "floating" | "mini";
export type FmpArtMode = "waves" | "lyrics";
export const FMP_ART_MODES: { key: FmpArtMode; label: string }[] = [
  { key: "waves", label: "Cover" },
  { key: "lyrics", label: "Lyrics" },
];

export function formatMusicTime(sec: number): string {
  const s = Math.max(0, Math.floor(sec || 0));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

export function parseMusicFilename(name: string): [string, string] {
  const base = name
    .replace(/\.[^.]+$/, "")
    .replace(/[-_\s]*\(\d{2,3}k(?:bps)?\)/gi, "")
    .trim();
  const dash = base.indexOf(" - ");
  if (dash > 0) return [base.slice(dash + 3).trim(), base.slice(0, dash).trim()];
  return [base || name, "—"];
}

export function extractMusicErr(e: unknown, fallback: string): string {
  const raw = e instanceof Error ? e.message : fallback;
  try {
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed.detail === "string") return parsed.detail;
  } catch {
    /* ignore */
  }
  return raw || fallback;
}

export function trackGradient(name = ""): string {
  if (!name) {
    return "linear-gradient(150deg, hsl(250, 52%, 22%) 0%, hsl(272, 46%, 11%) 100%)";
  }
  let h = 5381;
  for (let i = 0; i < name.length; i++) h = ((h << 5) + h) ^ name.charCodeAt(i);
  const h1 = Math.abs(h) % 360;
  const h2 = (h1 + 55 + ((Math.abs(h) >> 8) % 40)) % 360;
  return `linear-gradient(150deg, hsl(${h1}, 55%, 22%) 0%, hsl(${h2}, 45%, 10%) 100%)`;
}

async function decodeToPcm24kBlob(file: File): Promise<{ blob: Blob; sr: number } | null> {
  try {
    const Ctx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
    if (!Ctx) return null;
    const ctx = new Ctx();
    try {
      const ab = await file.arrayBuffer();
      const decoded = await ctx.decodeAudioData(ab);
      const targetSr = 24000;
      const nOut = Math.max(64, Math.ceil(decoded.duration * targetSr));
      const offline = new OfflineAudioContext(1, nOut, targetSr);
      const src = offline.createBufferSource();
      src.buffer = decoded;
      src.connect(offline.destination);
      src.start(0);
      const rendered = await offline.startRendering();
      const ch = rendered.getChannelData(0);
      const i16 = new Int16Array(ch.length);
      for (let i = 0; i < ch.length; i++) {
        const v = ch[i] < -1 ? -1 : ch[i] > 1 ? 1 : ch[i];
        i16[i] = v < 0 ? Math.round(v * 32768) : Math.round(v * 32767);
      }
      return { blob: new Blob([i16.buffer], { type: "application/octet-stream" }), sr: targetSr };
    } finally {
      ctx.close().catch(() => {});
    }
  } catch {
    return null;
  }
}

export interface NovaMusicController {
  library: MusicLibrary;
  activePlaylist: MusicPlaylist | undefined;
  activeTracks: MusicTrack[];
  currentTrack: MusicTrack | null;
  trackIdx: number;
  volume: number;
  eqMode: SpeakerEqMode;
  shuffleOn: boolean;
  repeatOn: boolean;
  busy: boolean;
  coverVer: number;
  importingMsg: string | null;
  importProgress: ImportProgressState | null;
  fmpView: FmpViewMode;
  fmpArtMode: FmpArtMode;
  fmpHidden: boolean;
  setFmpView: (v: FmpViewMode) => void;
  setFmpArtMode: (m: FmpArtMode) => void;
  toggleFmpArtMode: () => void;
  setFmpHidden: (h: boolean) => void;
  playTrackIndex: (idx: number) => Promise<void>;
  playNext: () => void;
  playPrev: () => void;
  togglePlayPause: () => Promise<void>;
  playDemo: () => Promise<void>;
  stopPlayback: () => Promise<void>;
  seekTo: (posSec: number) => void;
  changeVolume: (v: number) => void;
  changeEq: (mode: SpeakerEqMode) => void;
  toggleShuffle: () => void;
  toggleRepeat: () => void;
  toggleFav: (tid?: string) => Promise<void>;
  importFiles: (files: File[], opts?: { targetAlbumName?: string | null; folderName?: string | null }) => Promise<void>;
  syncCoversFromFolder: (files: File[]) => Promise<void>;
  uploadTrackCover: (tid: string, file: File) => Promise<void>;
  cancelImport: () => void;
  switchPlaylist: (pid: string) => Promise<void>;
  createPlaylist: (name: string) => Promise<void>;
  renamePlaylist: (pid: string, name: string) => Promise<void>;
  deletePlaylist: (pid: string) => Promise<void>;
  renameTrack: (tid: string, name: string, artist: string) => Promise<void>;
  moveTrackToAlbum: (tid: string, toPid: string, copy?: boolean) => Promise<void>;
  moveTrack: (idx: number, dir: -1 | 1) => Promise<void>;
  reorderTrack: (fromIdx: number, toIdx: number) => Promise<void>;
  removeTrack: (idx: number) => Promise<void>;
  randomizeOrder: () => Promise<void>;
  reloadLibrary: () => Promise<void>;
}

export function useNovaMusicController({
  speaker,
  streamActive,
  onRefreshStatus,
  onError,
  onToast,
}: {
  speaker: SpeakerStatus | undefined;
  streamActive: boolean;
  onRefreshStatus: () => Promise<void>;
  onError: (msg: string | null) => void;
  onToast: (msg: string) => void;
}): NovaMusicController {
  const [library, setLibrary] = useState<MusicLibrary>({
    playlists: [{ id: "p_default", name: "My Songs", track_ids: [], created_at: 0 }],
    tracks: [],
    active_playlist_id: "p_default",
  });
  const [trackIdx, setTrackIdx] = useState(0);
  const [volume, setVolume] = useState(80);
  const [eqMode, setEqMode] = useState<SpeakerEqMode>("flat");
  const [shuffleOn, setShuffleOn] = useState(false);
  const [repeatOn, setRepeatOn] = useState(false);
  const [busy, setBusy] = useState(false);
  const [coverVer, setCoverVer] = useState(1);
  const [importingMsg, setImportingMsg] = useState<string | null>(null);
  const [importProgress, setImportProgress] = useState<ImportProgressState | null>(null);
  const cancelImportRef = useRef(false);
  const [fmpView, setFmpViewState] = useState<FmpViewMode>(() => {
    try {
      const v = localStorage.getItem("charm_fmp_view");
      if (v === "docked" || v === "floating" || v === "mini") return v;
    } catch {
      /* ignore */
    }
    return "docked";
  });
  const [fmpArtMode, setFmpArtModeState] = useState<FmpArtMode>(() => {
    try {
      const saved = localStorage.getItem("charm_fmp_art");
      if (saved === "waves" || saved === "lyrics") return saved;
    } catch {
      /* ignore */
    }
    return "waves";
  });
  const [fmpHidden, setFmpHidden] = useState(false);

  const prevPlayingRef = useRef(false);
  const userStoppedRef = useRef(false);
  const volTimerRef = useRef<number | null>(null);
  const volPendingRef = useRef<number | null>(null);

  const setFmpView = useCallback((v: FmpViewMode) => {
    setFmpViewState(v);
    setFmpHidden(false);
    try {
      localStorage.setItem("charm_fmp_view", v);
    } catch {
      /* ignore */
    }
  }, []);

  const setFmpArtMode = useCallback((next: FmpArtMode) => {
    setFmpArtModeState(next);
    try {
      localStorage.setItem("charm_fmp_art", next);
    } catch {
      /* ignore */
    }
  }, []);

  const toggleFmpArtMode = useCallback(() => {
    setFmpArtModeState((m) => {
      const next: FmpArtMode = m === "lyrics" ? "waves" : "lyrics";
      try {
        localStorage.setItem("charm_fmp_art", next);
      } catch {
        /* ignore */
      }
      return next;
    });
  }, []);

  const loadLibrary = useCallback(async () => {
    try {
      const lib = await api.musicLibrary();
      setLibrary(lib);
    } catch {
      /* ignore transient */
    }
  }, []);

  useEffect(() => {
    void loadLibrary();
  }, [loadLibrary]);

  // R18: Sync external volume / EQ changes from iPhone, Watch, or Lock Screen when not actively dragging
  useEffect(() => {
    if (!speaker) return;
    if (volTimerRef.current === null && typeof speaker.volume === "number" && Number.isFinite(speaker.volume)) {
      const sv = Math.max(0, Math.min(100, Math.round(speaker.volume)));
      setVolume((cur) => (cur === sv ? cur : sv));
    }
    if (speaker.eq_mode && typeof speaker.eq_mode === "string") {
      const nextEq = speaker.eq_mode;
      setEqMode((cur) => (cur === nextEq ? cur : nextEq));
    }
  }, [speaker?.volume, speaker?.eq_mode]);

  // Bridge for zero-copy native iOS Files Folder & Multi-Audio Picker
  useEffect(() => {
    type NativeImpEv = {
      type?: "progress" | "done" | "error";
      done?: number;
      total?: number;
      added?: number;
      currentName?: string;
      folderName?: string;
      albumName?: string;
      message?: string;
    };
    const w = window as unknown as { __charmNativeImportEvent?: (ev: NativeImpEv) => void };
    w.__charmNativeImportEvent = (ev: NativeImpEv) => {
      if (ev.type === "progress") {
        const done = ev.done ?? 0;
        const total = Math.max(1, ev.total ?? 1);
        setBusy(true);
        setImportingMsg(`Importing ${done + 1}/${total}`);
        setImportProgress({
          total,
          done,
          currentName: ev.currentName ?? "Audio",
          etaSec: Math.max(1, Math.round((total - done) * 0.15)),
          avgSecPerTrack: 0.2,
          folderName: ev.folderName ?? null,
        });
      } else if (ev.type === "done") {
        setImportProgress(null);
        setImportingMsg(null);
        setBusy(false);
        setCoverVer((v) => v + 1);
        void loadLibrary();
        const added = ev.added ?? 0;
        const album = ev.albumName ?? "My Songs";
        onToast(`Imported ${added} track${added === 1 ? "" : "s"} into "${album}".`);
      } else if (ev.type === "error") {
        setImportProgress(null);
        setImportingMsg(null);
        setBusy(false);
        onError(ev.message ?? "Could not import selected folder");
      }
    };
    return () => {
      delete w.__charmNativeImportEvent;
    };
  }, [loadLibrary, onError, onToast]);

  const activePlaylist = useMemo(
    () => library.playlists.find((p) => p.id === library.active_playlist_id) ?? library.playlists[0],
    [library],
  );

  const activeTracks = useMemo(() => {
    if (!activePlaylist) return [];
    const byId = new Map(library.tracks.map((t) => [t.id, t]));
    return activePlaylist.track_ids.map((id) => byId.get(id)).filter((x): x is MusicTrack => Boolean(x));
  }, [activePlaylist, library.tracks]);

  const currentTrack = useMemo(() => {
    if (speaker?.track_id) {
      const found = activeTracks.find((t) => t.id === speaker.track_id) ?? library.tracks.find((t) => t.id === speaker.track_id);
      if (found) return found;
    }
    return activeTracks[trackIdx] ?? null;
  }, [speaker?.track_id, activeTracks, library.tracks, trackIdx]);

  const playTrackIndex = useCallback(
    async (idx: number) => {
      if (idx < 0 || idx >= activeTracks.length) return;
      const tr = activeTracks[idx];
      setTrackIdx(idx);
      setBusy(true);
      onError(null);
      userStoppedRef.current = false;
      try {
        await api.musicPlay(tr.id, eqMode, volume);
        await onRefreshStatus();
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Playback failed"));
      } finally {
        setBusy(false);
      }
    },
    [activeTracks, eqMode, volume, onRefreshStatus, onError],
  );

  const playNext = useCallback(() => {
    if (activeTracks.length === 0) return;
    const cur = currentTrack ? activeTracks.findIndex((t) => t.id === currentTrack.id) : trackIdx;
    if (shuffleOn) {
      if (activeTracks.length === 1) {
        void playTrackIndex(0);
        return;
      }
      const candidates = activeTracks.map((_, i) => i).filter((i) => i !== cur);
      void playTrackIndex(candidates[Math.floor(Math.random() * candidates.length)]);
      return;
    }
    const base = cur >= 0 ? cur : trackIdx;
    void playTrackIndex((base + 1) % activeTracks.length);
  }, [activeTracks, shuffleOn, currentTrack, trackIdx, playTrackIndex]);

  const playPrev = useCallback(() => {
    if (activeTracks.length === 0) return;
    const cur = currentTrack ? activeTracks.findIndex((t) => t.id === currentTrack.id) : trackIdx;
    const base = cur >= 0 ? cur : trackIdx;
    void playTrackIndex((base - 1 + activeTracks.length) % activeTracks.length);
  }, [activeTracks, currentTrack, trackIdx, playTrackIndex]);

  const togglePlayPause = useCallback(async () => {
    if (!streamActive) return;
    onError(null);
    if (speaker?.playing || speaker?.paused) {
      setBusy(true);
      try {
        await api.speakerPause();
        await onRefreshStatus();
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Pause/resume failed"));
      } finally {
        setBusy(false);
      }
      return;
    }
    if (activeTracks.length > 0) {
      await playTrackIndex(Math.max(0, Math.min(activeTracks.length - 1, trackIdx)));
    } else {
      setBusy(true);
      try {
        await api.speakerPlay(null, "demo.pcm", "CHARM Synthwave & Sub-Bass Demo", volume, eqMode, true, 0);
        await onRefreshStatus();
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Demo playback failed"));
      } finally {
        setBusy(false);
      }
    }
  }, [streamActive, speaker?.playing, speaker?.paused, activeTracks.length, playTrackIndex, trackIdx, volume, eqMode, onRefreshStatus, onError]);

  const playDemo = useCallback(async () => {
    setBusy(true);
    onError(null);
    userStoppedRef.current = false;
    try {
      await api.speakerPlay(null, "demo.pcm", "CHARM Synthwave & Sub-Bass Demo", volume, eqMode, true, 0);
      await onRefreshStatus();
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Demo error"));
    } finally {
      setBusy(false);
    }
  }, [volume, eqMode, onRefreshStatus, onError]);

  const stopPlayback = useCallback(async () => {
    userStoppedRef.current = true;
    await api.speakerStop();
    await onRefreshStatus();
  }, [onRefreshStatus]);

  useEffect(() => {
    const isPlaying = Boolean(speaker?.playing);
    const wasPlaying = prevPlayingRef.current;
    prevPlayingRef.current = isPlaying;
    const dur = speaker?.duration_s ?? 0;
    const el = speaker?.elapsed_s ?? 0;
    if (wasPlaying && !isPlaying && !speaker?.paused && !userStoppedRef.current && dur > 0.5 && el >= dur - 0.8 && activeTracks.length > 0 && !busy) {
      const cur = currentTrack ? activeTracks.findIndex((t) => t.id === currentTrack.id) : trackIdx;
      const base = cur >= 0 ? cur : trackIdx;
      if (repeatOn) {
        void playTrackIndex(base);
      } else if (shuffleOn || base + 1 < activeTracks.length) {
        playNext();
      }
    }
  }, [speaker?.playing, speaker?.paused, speaker?.duration_s, speaker?.elapsed_s, repeatOn, shuffleOn, activeTracks, currentTrack, trackIdx, busy, playTrackIndex, playNext]);

  const seekTo = useCallback(
    (posSec: number) => {
      api.speakerSeek(posSec).then(() => onRefreshStatus()).catch(() => {});
    },
    [onRefreshStatus],
  );

  const changeVolume = useCallback((v: number) => {
    setVolume(v);
    volPendingRef.current = v;
    if (volTimerRef.current !== null) return;
    api.speakerVolume(v).catch(() => {});
    volTimerRef.current = window.setTimeout(() => {
      volTimerRef.current = null;
      const latest = volPendingRef.current;
      volPendingRef.current = null;
      if (latest !== null && latest !== v) {
        api.speakerVolume(latest).catch(() => {});
      }
    }, 55);
  }, []);

  const changeEq = useCallback(
    (mode: SpeakerEqMode) => {
      setEqMode(mode);
      api.speakerEq(mode).then(() => onRefreshStatus()).catch(() => {});
    },
    [onRefreshStatus],
  );

  const toggleShuffle = useCallback(() => {
    setShuffleOn((s) => {
      const next = !s;
      if (next && activeTracks.length > 0 && !(speaker?.playing && !speaker?.paused)) {
        void playTrackIndex(Math.floor(Math.random() * activeTracks.length));
      }
      return next;
    });
  }, [activeTracks.length, speaker?.playing, speaker?.paused, playTrackIndex]);

  const toggleRepeat = useCallback(() => {
    setRepeatOn((r) => !r);
  }, []);

  const toggleFav = useCallback(
    async (tid?: string) => {
      const targetId = tid ?? currentTrack?.id;
      if (!targetId) return;
      try {
        const res = await api.musicToggleFav(targetId);
        setLibrary(res.library);
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Failed to update favorite"));
      }
    },
    [currentTrack?.id, onError],
  );

  const cancelImport = useCallback(() => {
    cancelImportRef.current = true;
  }, []);

  const importFiles = useCallback(
    async (files: File[], opts?: { targetAlbumName?: string | null; folderName?: string | null }) => {
      const validFiles = files
        .filter((f) => f.size > 64 && !f.name.startsWith("._") && AUDIO_EXT_RE.test(f.name))
        .sort((a, b) => a.name.localeCompare(b.name));
      if (validFiles.length === 0) {
        onError("No supported audio/video files found (supports MP3, M4A, WAV, FLAC, OGG, AAC, MP4).");
        return;
      }

      cancelImportRef.current = false;
      setBusy(true);
      onError(null);

      let targetPid = activePlaylist?.id ?? "p_default";
      let targetPlName = activePlaylist?.name ?? "My Songs";
      let latestLib: MusicLibrary | null = null;

      try {
        const newAlbumName = opts?.targetAlbumName?.trim();
        if (newAlbumName) {
          const existing = library.playlists.find((p) => p.name.toLowerCase() === newAlbumName.toLowerCase());
          if (existing) {
            targetPid = existing.id;
            targetPlName = existing.name;
            const sw = await api.musicUpdatePlaylist(existing.id, { active: true });
            latestLib = sw.library;
          } else {
            const cr = await api.musicCreatePlaylist(newAlbumName);
            targetPid = cr.playlist.id;
            targetPlName = cr.playlist.name;
            latestLib = cr.library;
          }
          setLibrary(latestLib);
        }

        const total = validFiles.length;
        const folderLabel = opts?.folderName ?? (newAlbumName || null);
        let emaSec = Math.max(0.45, Math.min(3.5, (validFiles[0].size / (1024 * 1024)) * 0.25));
        let added = 0;
        let skipped = 0;
        let firstNewTrackId: string | null = null;

        for (let i = 0; i < total; i++) {
          if (cancelImportRef.current) break;
          const f = validFiles[i];
          const remainingCount = total - i;
          const eta = Math.max(1, Math.round(emaSec * remainingCount));
          setImportingMsg(`Preprocessing ${i + 1}/${total} · ETA ~${eta}s`);
          setImportProgress({
            total,
            done: i,
            currentName: f.name,
            etaSec: eta,
            avgSecPerTrack: i > 0 ? Math.round(emaSec * 10) / 10 : null,
            folderName: folderLabel,
          });

          const [name, artist] = parseMusicFilename(f.name);
          const isVideo = /\.(mp4|webm|mkv|mov)$/i.test(f.name);
          const t0 = performance.now();
          let res: { track: MusicTrack; library: MusicLibrary; preprocess_ms?: number };
          try {
            res = await api.musicImport(f, f.name, name, artist, isVideo, targetPid, 0);
          } catch {
            if (isStandaloneMode()) {
              // Single quick retry for transient local loopback hiccups on large batch imports
              await new Promise((r) => window.setTimeout(r, 350));
              try {
                res = await api.musicImport(f, f.name, name, artist, isVideo, targetPid, 0);
              } catch {
                skipped++;
                continue;
              }
            } else {
              const decoded = await decodeToPcm24kBlob(f);
              if (!decoded) {
                skipped++;
                continue;
              }
              res = await api.musicImport(decoded.blob, f.name, name, artist, isVideo, targetPid, decoded.sr);
            }
          }

          const dtSec = Math.max(0.15, (performance.now() - t0) / 1000.0);
          emaSec = i === 0 ? dtSec : emaSec * 0.65 + dtSec * 0.35;
          latestLib = res.library;
          setLibrary(res.library);
          if (!firstNewTrackId) firstNewTrackId = res.track.id;
          added++;
        }

        if (latestLib) setLibrary(latestLib);
        const canceledNote = cancelImportRef.current ? " (stopped early)" : "";
        const skipNote = skipped > 0 ? ` · ${skipped} unsupported skipped` : "";
        onToast(
          `Ready for ESP32: ${added} track${added === 1 ? "" : "s"} preprocessed in "${targetPlName}"${skipNote}${canceledNote}.`,
        );
        if (firstNewTrackId && streamActive && !speaker?.playing && !speaker?.paused && added > 0) {
          try {
            await api.musicPlay(firstNewTrackId, eqMode, volume);
            await onRefreshStatus();
          } catch {
            /* imported fine even if playback skipped */
          }
        }
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Failed to import audio files"));
      } finally {
        setImportProgress(null);
        setImportingMsg(null);
        setCoverVer((v) => v + 1);
        setBusy(false);
      }
    },
    [library.playlists, activePlaylist?.id, activePlaylist?.name, eqMode, volume, streamActive, speaker?.playing, speaker?.paused, onRefreshStatus, onError, onToast],
  );

  const syncCoversFromFolder = useCallback(
    async (files: File[]) => {
      const validFiles = files.filter((f) => f.size > 64 && !f.name.startsWith("._") && AUDIO_EXT_RE.test(f.name));
      if (validFiles.length === 0) {
        onError("No supported audio files found in selected folder.");
        return;
      }
      cancelImportRef.current = false;
      setBusy(true);
      onError(null);
      let matched = 0;
      try {
        for (let i = 0; i < validFiles.length; i++) {
          if (cancelImportRef.current) break;
          const f = validFiles[i];
          setImportingMsg(`Syncing covers ${i + 1}/${validFiles.length}`);
          setImportProgress({
            total: validFiles.length,
            done: i,
            currentName: f.name,
            etaSec: Math.max(1, Math.round((validFiles.length - i) * 0.08)),
            avgSecPerTrack: 0.1,
            folderName: "Cover Sync",
          });
          try {
            const r = await api.musicSyncCover(f);
            if (r.updated) matched++;
          } catch {
            /* skip individual */
          }
        }
        await loadLibrary();
        setCoverVer((v) => v + 1);
        await onRefreshStatus();
        onToast(`Matched & synced embedded album covers for ${matched} track${matched === 1 ? "" : "s"}.`);
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Cover sync failed"));
      } finally {
        setImportProgress(null);
        setImportingMsg(null);
        setBusy(false);
      }
    },
    [loadLibrary, onRefreshStatus, onError, onToast],
  );

  const uploadTrackCover = useCallback(
    async (tid: string, file: File) => {
      const res = await api.musicUploadTrackCover(tid, file);
      setLibrary(res.library);
      setCoverVer((v) => v + 1);
      await onRefreshStatus();
      onToast(`Updated cover artwork for "${res.track.name}".`);
    },
    [onRefreshStatus, onToast],
  );

  const switchPlaylist = useCallback(
    async (pid: string) => {
      try {
        const res = await api.musicUpdatePlaylist(pid, { active: true });
        setLibrary(res.library);
        setTrackIdx(0);
      } catch (e: unknown) {
        onError(extractMusicErr(e, "Failed to switch playlist"));
      }
    },
    [onError],
  );

  const createPlaylist = useCallback(
    async (name: string) => {
      const res = await api.musicCreatePlaylist(name);
      setLibrary(res.library);
      setTrackIdx(0);
    },
    [],
  );

  const renamePlaylist = useCallback(async (pid: string, name: string) => {
    const res = await api.musicUpdatePlaylist(pid, { name });
    setLibrary(res.library);
  }, []);

  const deletePlaylist = useCallback(
    async (pid: string) => {
      const res = await api.musicDeletePlaylist(pid);
      setLibrary(res.library);
      setTrackIdx(0);
    },
    [],
  );

  const renameTrack = useCallback(
    async (tid: string, name: string, artist: string) => {
      const cleanName = name.trim();
      if (!cleanName) return;
      const res = await api.musicUpdateTrack(tid, { name: cleanName, artist: artist.trim() || "—" });
      setLibrary(res.library);
      onToast(`Renamed track to "${res.track.name}".`);
      if (speaker?.track_id === tid) {
        await onRefreshStatus();
      }
    },
    [onRefreshStatus, onToast, speaker?.track_id],
  );

  const moveTrackToAlbum = useCallback(
    async (tid: string, toPid: string, copy = false) => {
      const fromPid = activePlaylist?.id;
      if (!copy && fromPid === toPid) return;
      const targetName = library.playlists.find((p) => p.id === toPid)?.name ?? "album";
      const res = await api.musicMoveTrack(tid, toPid, fromPid, copy);
      setLibrary(res.library);
      onToast(`${copy ? "Copied" : "Moved"} song to "${targetName}".`);
    },
    [activePlaylist?.id, library.playlists, onToast],
  );

  const reorderTrack = useCallback(
    async (fromIdx: number, toIdx: number) => {
      if (!activePlaylist) return;
      if (fromIdx === toIdx || fromIdx < 0 || toIdx < 0 || fromIdx >= activePlaylist.track_ids.length || toIdx >= activePlaylist.track_ids.length) {
        return;
      }
      const ids = [...activePlaylist.track_ids];
      const [moved] = ids.splice(fromIdx, 1);
      ids.splice(toIdx, 0, moved);
      // Instant optimistic update for butter-smooth 120Hz drop
      setLibrary((prev) => ({
        ...prev,
        playlists: prev.playlists.map((p) => (p.id === activePlaylist.id ? { ...p, track_ids: ids } : p)),
      }));
      if (trackIdx === fromIdx) setTrackIdx(toIdx);
      try {
        const r = await api.musicUpdatePlaylist(activePlaylist.id, { track_ids: ids });
        setLibrary(r.library);
      } catch {
        void loadLibrary();
      }
    },
    [activePlaylist, trackIdx, loadLibrary],
  );

  const moveTrack = useCallback(
    async (idx: number, dir: -1 | 1) => {
      await reorderTrack(idx, idx + dir);
    },
    [reorderTrack],
  );

  const removeTrack = useCallback(
    async (idx: number) => {
      if (!activePlaylist) return;
      const tr = activeTracks[idx];
      const ids = [...activePlaylist.track_ids];
      ids.splice(idx, 1);
      const r = isStandaloneMode() && tr?.id
        ? await api.musicDeleteTrack(tr.id)
        : await api.musicUpdatePlaylist(activePlaylist.id, { track_ids: ids });
      setLibrary(r.library);
      if (speaker?.track_id === tr?.id && speaker?.playing) {
        userStoppedRef.current = true;
        await api.speakerStop();
        await onRefreshStatus();
      }
    },
    [activePlaylist, activeTracks, speaker?.track_id, speaker?.playing, onRefreshStatus],
  );

  const randomizeOrder = useCallback(async () => {
    if (!activePlaylist || activePlaylist.track_ids.length < 2) return;
    const ids = [...activePlaylist.track_ids];
    for (let i = ids.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [ids[i], ids[j]] = [ids[j], ids[i]];
    }
    const r = await api.musicUpdatePlaylist(activePlaylist.id, { track_ids: ids });
    setLibrary(r.library);
    onToast("Playlist order randomized.");
  }, [activePlaylist, onToast]);

  const reloadLibrary = useCallback(async () => {
    await loadLibrary();
    setCoverVer((v) => v + 1);
  }, [loadLibrary]);

  return {
    library,
    activePlaylist,
    activeTracks,
    currentTrack,
    trackIdx,
    volume,
    eqMode,
    shuffleOn,
    repeatOn,
    busy,
    coverVer,
    importingMsg,
    importProgress,
    fmpView,
    fmpArtMode,
    fmpHidden,
    setFmpView,
    setFmpArtMode,
    toggleFmpArtMode,
    setFmpHidden,
    playTrackIndex,
    playNext,
    playPrev,
    togglePlayPause,
    playDemo,
    stopPlayback,
    seekTo,
    changeVolume,
    changeEq,
    toggleShuffle,
    toggleRepeat,
    toggleFav,
    importFiles,
    syncCoversFromFolder,
    uploadTrackCover,
    cancelImport,
    switchPlaylist,
    createPlaylist,
    renamePlaylist,
    deletePlaylist,
    renameTrack,
    moveTrackToAlbum,
    moveTrack,
    reorderTrack,
    removeTrack,
    randomizeOrder,
    reloadLibrary,
  };
}
