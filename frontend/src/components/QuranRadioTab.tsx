import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  BookOpen,
  Check,
  ChevronLeft,
  ChevronRight,
  Download,
  Flame,
  Heart,
  Link2,
  Loader2,
  Maximize2,
  Moon,
  Pause,
  Play,
  Plus,
  Radio,
  Search,
  Sparkles,
  Square,
  Timer,
  Trash2,
  Volume2,
} from "lucide-react";
import { extractMusicErr, formatMusicTime, type NovaMusicController } from "../hooks/useNovaMusicController";
import { api } from "../lib/api";
import type {
  MusicTrack,
  QuranCatalogResp,
  QuranHabitStats,
  RadioStation,
  SpeakerEqMode,
  StatusResp,
  SurahMeta,
  SurahVersesResp,
  TrackLyrics,
} from "../lib/types";

import { DynamicSpeakerIcon } from "./NovaWidgets";

const RADIO_EQ_QUICK: { key: SpeakerEqMode; label: string }[] = [
  { key: "voice_hd", label: "Voice HD" },
  { key: "night_soft", label: "Night Soft" },
  { key: "lofi_warm", label: "Lo-Fi Warm" },
  { key: "bass", label: "Bass+" },
  { key: "flat", label: "Flat" },
];

const SLEEP_OPTIONS = [0, 15, 30, 60];

function RadioSpectrumCanvas({
  bars,
  live,
  buffering,
}: {
  bars: number[] | undefined;
  live: boolean;
  buffering: boolean;
}) {
  const cvRef = useRef<HTMLCanvasElement | null>(null);
  const barsRef = useRef<number[]>(new Array(16).fill(0));
  const smoothRef = useRef<number[]>(new Array(16).fill(0));
  const liveRef = useRef(live);
  const bufRef = useRef(buffering);

  barsRef.current = bars && bars.length === 16 ? bars : new Array(16).fill(0);
  liveRef.current = live;
  bufRef.current = buffering;

  useEffect(() => {
    let raf = 0;
    let lastDraw = 0;
    let ph = 0;

    const draw = (ts: number) => {
      const cv = cvRef.current;
      if (!cv) return;
      const isLive = liveRef.current;
      const isBuf = bufRef.current;
      if (isLive || isBuf) {
        raf = requestAnimationFrame(draw);
        if (document.hidden || ts - lastDraw < 32) return;
        lastDraw = ts;
        ph += 0.14;
      }

      const rect = cv.getBoundingClientRect();
      const W = Math.max(180, rect.width || 240);
      const H = Math.max(58, rect.height || 72);
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const tw = Math.round(W * dpr);
      const th = Math.round(H * dpr);
      if (cv.width !== tw || cv.height !== th) {
        cv.width = tw;
        cv.height = th;
      }
      const ctx = cv.getContext("2d");
      if (!ctx) return;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, W, H);

      const padL = 8;
      const padR = 8;
      const padT = 13;
      const padB = 13;
      const pW = Math.max(60, W - padL - padR);
      const pH = Math.max(24, H - padT - padB);

      const raw = barsRef.current;
      const sm = smoothRef.current;
      let peak = 0;
      for (let i = 0; i < 16; i++) {
        const target = isBuf
          ? 14 + 12 * Math.sin(ph * 1.4 + i * 0.45)
          : isLive
            ? Math.max(4, Math.min(100, raw[i] ?? 0))
            : 4;
        sm[i] = target >= sm[i] ? sm[i] * 0.35 + target * 0.65 : sm[i] * 0.78 + target * 0.22;
        if (sm[i] > peak) peak = sm[i];
      }

      // Subtle dashed baseline grid
      ctx.save();
      ctx.strokeStyle = "rgba(255,255,255,0.08)";
      ctx.lineWidth = 1;
      ctx.setLineDash([2, 3]);
      for (const frac of [0.25, 0.65]) {
        const gy = Math.round(padT + frac * pH) + 0.5;
        ctx.beginPath();
        ctx.moveTo(padL, gy);
        ctx.lineTo(W - padR, gy);
        ctx.stroke();
      }
      ctx.restore();

      // Glossy spectrum columns
      const slot = pW / 16;
      const bw = Math.max(2.5, slot - 3);
      const pts: [number, number][] = [];
      for (let i = 0; i < 16; i++) {
        const u = i / 15;
        const norm = Math.max(0.04, sm[i] / 100);
        const bh = norm * pH;
        const x = padL + i * slot + (slot - bw) * 0.5;
        const y = padT + pH - bh;
        pts.push([x + bw * 0.5, y]);

        const barG = ctx.createLinearGradient(0, y, 0, padT + pH);
        barG.addColorStop(0, `hsla(${155 + u * 110}, 92%, 68%, ${isLive ? 0.72 : 0.22})`);
        barG.addColorStop(1, `hsla(${165 + u * 100}, 85%, 45%, ${isLive ? 0.16 : 0.06})`);
        ctx.fillStyle = barG;
        ctx.beginPath();
        ctx.roundRect(x, y, bw, bh, [2.5, 2.5, 1, 1]);
        ctx.fill();
      }

      // Smooth luminous Bezier envelope curve across peaks
      const lineG = ctx.createLinearGradient(padL, 0, W - padR, 0);
      lineG.addColorStop(0, "#34d399");
      lineG.addColorStop(0.5, "#38bdf8");
      lineG.addColorStop(1, "#c084fc");

      ctx.save();
      ctx.beginPath();
      pts.forEach(([px, py], i) => {
        if (i === 0) ctx.moveTo(px, py);
        else {
          const [ox, oy] = pts[i - 1];
          const mx = (ox + px) * 0.5;
          ctx.bezierCurveTo(mx, oy, mx, py, px, py);
        }
      });
      ctx.strokeStyle = lineG;
      ctx.lineWidth = isLive ? 1.75 : 1.0;
      ctx.shadowColor = "rgba(56, 189, 248, 0.75)";
      ctx.shadowBlur = isLive ? 8 : 0;
      ctx.stroke();
      ctx.restore();

      // Crisp HUD header + axis ticks
      const peakDb = isLive && !isBuf ? Math.round(Math.max(-52, Math.min(0, -50 + 50 * (peak / 100)))) : -52;
      ctx.font = "600 8.5px ui-monospace, SFMono-Regular, Menlo, Consolas, monospace";
      ctx.textBaseline = "top";
      ctx.textAlign = "left";
      ctx.fillStyle = "rgba(255,255,255,0.48)";
      ctx.fillText("24kHz FFT", padL, 2);
      ctx.textAlign = "right";
      ctx.fillStyle = isBuf ? "#fde68a" : isLive ? "#6ee7b7" : "rgba(255,255,255,0.42)";
      ctx.fillText(isBuf ? "SYNCING…" : isLive ? `${peakDb} dBFS` : "IDLE", W - padR, 2);

      ctx.textBaseline = "bottom";
      ctx.fillStyle = "rgba(255,255,255,0.42)";
      ctx.textAlign = "left";
      ctx.fillText("60Hz", padL, H - 1);
      ctx.textAlign = "center";
      ctx.fillText("1kHz", padL + pW * 0.5, H - 1);
      ctx.textAlign = "right";
      ctx.fillText("12kHz", W - padR, H - 1);
    };

    draw(performance.now());
    return () => cancelAnimationFrame(raf);
  }, [live, buffering]);

  return (
    <canvas
      ref={cvRef}
      className="w-full h-[74px] rounded-xl bg-black/45 border border-white/10 block"
      aria-label="Live radio audio spectrum analyzer"
    />
  );
}

const ARABIC_DIGITS = ["٠", "١", "٢", "٣", "٤", "٥", "٦", "٧", "٨", "٩"];
function toArabicNum(n: number): string {
  return String(Math.max(0, Math.floor(n)))
    .split("")
    .map((ch) => ARABIC_DIGITS[Number(ch)] ?? ch)
    .join("");
}

const GOAL_PRESETS = [5, 10, 20, 50];

interface QuranRadioTabProps {
  status: StatusResp | null;
  streamActive: boolean;
  music: NovaMusicController;
  onRefreshStatus: () => Promise<void>;
  onOpenNoorStage: () => void;
  onError: (msg: string | null) => void;
  onToast: (msg: string) => void;
}

export function QuranRadioTab({
  status,
  streamActive,
  music,
  onRefreshStatus,
  onOpenNoorStage,
  onError,
  onToast,
}: QuranRadioTabProps) {
  const speaker = status?.speaker;
  const isSpkPlaying = Boolean(speaker?.playing && !speaker?.paused);
  const isRadioPlaying = Boolean(speaker?.is_radio && isSpkPlaying);

  const [rightPane, setRightPane] = useState<"mushaf" | "radio">(() =>
    speaker?.is_radio ? "radio" : "mushaf",
  );
  const [catalog, setCatalog] = useState<QuranCatalogResp | null>(null);
  const [habits, setHabits] = useState<QuranHabitStats | null>(null);
  const [habitPeriod, setHabitPeriod] = useState<"today" | "week" | "month">("today");
  const [goalEditorOpen, setGoalEditorOpen] = useState(false);

  const [selectedSurah, setSelectedSurah] = useState<number>(18);
  const [selectedReciter, setSelectedReciter] = useState<string>("alafasy");
  const [surahQuery, setSurahQuery] = useState("");
  const [surahPickerOpen, setSurahPickerOpen] = useState(false);

  const [surahData, setSurahData] = useState<SurahVersesResp | null>(null);
  const [loadingSurah, setLoadingSurah] = useState(false);
  const [showTranslation, setShowTranslation] = useState(true);
  const [autoFollow, setAutoFollow] = useState(true);
  const [busyImport, setBusyImport] = useState(false);
  const [sleepMenuOpen, setSleepMenuOpen] = useState(false);
  const [mobileQuranTab, setMobileQuranTab] = useState<"home" | "mushaf" | "radio">("home");

  // Link existing uploaded MP3 drawer
  const [linkOpen, setLinkOpen] = useState(false);
  const [linkTrackId, setLinkTrackId] = useState<string>("");
  const [busyLink, setBusyLink] = useState(false);

  // Active Quran track lyrics for live ayah highlighting + seeking
  const [activeLyrics, setActiveLyrics] = useState<TrackLyrics | null>(null);
  const activeAyahRef = useRef<HTMLDivElement | null>(null);
  const lastTrackedAyahRef = useRef<string | null>(null);
  const pendingVersesRef = useRef<number>(0);
  const pendingSecRef = useRef<number>(0);
  const lastElapsedRef = useRef<number>(0);

  // Live Internet Radio Tuner state
  const [stations, setStations] = useState<RadioStation[]>([]);
  const [radioFilter, setRadioFilter] = useState<"all" | "quran" | "lofi" | "fm" | "custom">("all");
  const [busyRadioId, setBusyRadioId] = useState<string | null>(null);
  const [addRadioOpen, setAddRadioOpen] = useState(false);
  const [newRadioName, setNewRadioName] = useState("");
  const [newRadioUrl, setNewRadioUrl] = useState("");
  const [newRadioCat, setNewRadioCat] = useState<"quran" | "lofi" | "fm" | "custom">("quran");
  const [browserRadioId, setBrowserRadioId] = useState<string | null>(null);
  const browserAudioRef = useRef<HTMLAudioElement | null>(null);
  const [volDragging, setVolDragging] = useState(false);
  const [seekDragging, setSeekDragging] = useState(false);
  const lastVolRef = useRef(80);
  if (music.volume > 0) lastVolRef.current = music.volume;

  const loadInitial = useCallback(async () => {
    try {
      const [cat, rad] = await Promise.all([api.quranCatalog(), api.radioStations()]);
      setCatalog(cat);
      setHabits(cat.habits);
      setSelectedReciter(cat.habits.preferred_reciter || "alafasy");
      setSelectedSurah(cat.habits.last_surah || 18);
      setStations(rad.stations);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to load Quran & Radio catalog"));
    }
  }, [onError]);

  useEffect(() => {
    void loadInitial();
  }, [loadInitial]);

  // Load Mushaf verses whenever selectedSurah changes
  useEffect(() => {
    let cancelled = false;
    setLoadingSurah(true);
    api
      .quranSurahVerses(selectedSurah)
      .then((res) => {
        if (!cancelled) setSurahData(res);
      })
      .catch((e: unknown) => {
        if (!cancelled) onError(extractMusicErr(e, `Could not load Surah ${selectedSurah}`));
      })
      .finally(() => {
        if (!cancelled) setLoadingSurah(false);
      });
    return () => {
      cancelled = true;
    };
  }, [selectedSurah, onError]);

  // Load active track lyrics if ESP32 is playing a track (so Mushaf syncs live!)
  const playingTid = speaker?.loaded && !speaker?.is_radio ? speaker.track_id ?? null : null;
  useEffect(() => {
    if (!playingTid) {
      setActiveLyrics(null);
      return;
    }
    let cancelled = false;
    api
      .musicLyrics(playingTid)
      .then((lyr) => {
        if (cancelled) return;
        setActiveLyrics(lyr);
        if (lyr?.quran_meta?.surah) {
          setSelectedSurah(lyr.quran_meta.surah);
        }
      })
      .catch(() => {
        if (!cancelled) setActiveLyrics(null);
      });
    return () => {
      cancelled = true;
    };
  }, [playingTid]);

  // Compute currently reciting ayah index when the active playing track matches selectedSurah
  const syncedAyahState = useMemo(() => {
    if (!activeLyrics?.found || !activeLyrics.lines.length) {
      return {
        matchesSurah: false,
        activeKey: null as string | null,
        activeIdx: -1,
        timeByKey: new Map<string, number>(),
      };
    }
    const metaSurah = activeLyrics.quran_meta?.surah;
    const matchesSurah = metaSurah === selectedSurah;
    const timeByKey = new Map<string, number>();
    for (const ln of activeLyrics.lines) {
      if (ln.verse_key) timeByKey.set(ln.verse_key, ln.t);
    }
    if (!matchesSurah || !speaker?.loaded || speaker.is_radio) {
      return { matchesSurah, activeKey: null, activeIdx: -1, timeByKey };
    }
    const tNow = (speaker.elapsed_s ?? 0) + 0.2 + Number(activeLyrics.offset_s ?? 0);
    let activeKey: string | null = null;
    let activeIdx = -1;
    for (let i = 0; i < activeLyrics.lines.length; i++) {
      const ln = activeLyrics.lines[i];
      if (ln.t <= tNow && ln.verse_key) {
        activeKey = ln.verse_key;
        activeIdx = i;
      } else if (ln.t > tNow) {
        break;
      }
    }
    return { matchesSurah, activeKey, activeIdx, timeByKey };
  }, [activeLyrics, selectedSurah, speaker?.loaded, speaker?.is_radio, speaker?.elapsed_s]);

  // Smoothly auto-scroll to active ayah in Mushaf during recitation (when Auto-Follow is enabled)
  useEffect(() => {
    if (autoFollow && syncedAyahState.activeKey && activeAyahRef.current && rightPane === "mushaf") {
      activeAyahRef.current.scrollIntoView({ behavior: "smooth", block: "center" });
    }
  }, [autoFollow, syncedAyahState.activeKey, rightPane]);

  // Flush any buffered habit counts cleanly on tab unmount
  useEffect(() => {
    return () => {
      const v = pendingVersesRef.current;
      const s = pendingSecRef.current;
      if (v > 0 || s >= 5) {
        pendingVersesRef.current = 0;
        pendingSecRef.current = 0;
        void api.quranLogHabit({ verses: v, seconds: s }).catch(() => {});
      }
    };
  }, []);

  // Automatically log verses & listening time to Quranly habit tracker during Surah playback
  useEffect(() => {
    if (!isSpkPlaying || speaker?.is_radio || !syncedAyahState.matchesSurah) {
      lastElapsedRef.current = speaker?.elapsed_s ?? 0;
      return;
    }
    const curEl = speaker?.elapsed_s ?? 0;
    const dt = curEl - lastElapsedRef.current;
    if (dt > 0 && dt < 5) {
      pendingSecRef.current += dt;
    }
    lastElapsedRef.current = curEl;

    if (syncedAyahState.activeKey && syncedAyahState.activeKey !== lastTrackedAyahRef.current) {
      lastTrackedAyahRef.current = syncedAyahState.activeKey;
      pendingVersesRef.current += 1;
    }

    if (pendingVersesRef.current >= 2 || pendingSecRef.current >= 20) {
      const v = pendingVersesRef.current;
      const s = pendingSecRef.current;
      pendingVersesRef.current = 0;
      pendingSecRef.current = 0;
      api
        .quranLogHabit({ verses: v, seconds: s, surah: selectedSurah })
        .then((h) => setHabits(h))
        .catch(() => {});
    }
  }, [isSpkPlaying, speaker?.is_radio, speaker?.elapsed_s, syncedAyahState.matchesSurah, syncedAyahState.activeKey, selectedSurah]);

  // Stop browser preview audio on unmount or if ESP32 radio starts
  useEffect(() => {
    if (isRadioPlaying && browserRadioId) {
      setBrowserRadioId(null);
      if (browserAudioRef.current) {
        browserAudioRef.current.pause();
        browserAudioRef.current.src = "";
      }
    }
  }, [isRadioPlaying, browserRadioId]);

  const currentSurahMeta: SurahMeta | undefined = useMemo(
    () => catalog?.surahs.find((s) => s.number === selectedSurah),
    [catalog, selectedSurah],
  );

  // Downloaded offline Quran tracks inside the "Quran" playlist
  const downloadedQuranTracks: MusicTrack[] = useMemo(() => {
    const qPl = music.library.playlists.find((p) => p.name.trim().toLowerCase() === "quran");
    if (!qPl) return [];
    const byId = new Map(music.library.tracks.map((t) => [t.id, t]));
    return qPl.track_ids.map((id) => byId.get(id)).filter((t): t is MusicTrack => Boolean(t));
  }, [music.library]);

  const selectedCachedTrack: MusicTrack | null = useMemo(() => {
    const recShort = catalog?.reciters.find((r) => r.key === selectedReciter)?.short ?? "";
    const prefix = `surah ${String(selectedSurah).padStart(3, "0")} `;
    return (
      downloadedQuranTracks.find(
        (t) =>
          t.name.toLowerCase().startsWith(prefix) &&
          (!recShort || t.artist.toLowerCase() === recShort.toLowerCase()),
      ) ?? null
    );
  }, [downloadedQuranTracks, catalog, selectedReciter, selectedSurah]);

  const handleSetSleepTimer = async (minutes: number) => {
    try {
      await api.speakerSleep(minutes);
      await onRefreshStatus();
      setSleepMenuOpen(false);
      onToast(minutes > 0 ? `Hardware sleep timer armed for ${minutes} min (smooth fade-out).` : "Sleep timer cleared.");
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to update sleep timer"));
    }
  };

  const handlePlayOfflineSurah = async (tr: MusicTrack) => {
    if (!streamActive) {
      onError("Connect DFR1154 ESP32-S3 (or enable Demo Stream) to play on ESP32 speaker.");
      return;
    }
    onError(null);
    setRightPane("mushaf");
    const m = /^Surah\s+(\d{1,3})/i.exec(tr.name);
    if (m) setSelectedSurah(Number(m[1]));
    try {
      await api.musicPlay(tr.id, "voice_hd", music.volume);
      await onRefreshStatus();
      onToast(`Playing offline ${tr.name} (${tr.artist}) on ESP32.`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Playback failed"));
    }
  };

  const jumpAyahDelta = (delta: -1 | 1) => {
    if (!activeLyrics?.lines?.length) return;
    const base = syncedAyahState.activeIdx >= 0 ? syncedAyahState.activeIdx : 0;
    const nextIdx = Math.max(0, Math.min(activeLyrics.lines.length - 1, base + delta));
    const target = activeLyrics.lines[nextIdx];
    if (target) music.seekTo(target.t);
  };

  const filteredSurahs = useMemo(() => {
    const all = catalog?.surahs ?? [];
    const q = surahQuery.trim().toLowerCase();
    if (!q) return all;
    return all.filter(
      (s) =>
        String(s.number) === q ||
        s.name_simple.toLowerCase().includes(q) ||
        s.translated_name.toLowerCase().includes(q) ||
        s.name_arabic.includes(q),
    );
  }, [catalog, surahQuery]);

  const filteredStations = useMemo(() => {
    if (radioFilter === "all") return stations;
    if (radioFilter === "custom") return stations.filter((s) => s.is_custom);
    return stations.filter((s) => s.category === radioFilter);
  }, [stations, radioFilter]);

  const handleImportSurah = async (surahNum = selectedSurah, reciterKey = selectedReciter) => {
    setBusyImport(true);
    onError(null);
    setSelectedSurah(surahNum);
    setRightPane("mushaf");
    try {
      const res = await api.quranImport({
        surah: surahNum,
        reciter: reciterKey,
        play_now: streamActive,
        eq_mode: "voice_hd",
        volume: music.volume,
      });
      setHabits(res.habits);
      if (res.lyrics) setActiveLyrics(res.lyrics);
      await music.reloadLibrary();
      await onRefreshStatus();
      const recShort = catalog?.reciters.find((r) => r.key === reciterKey)?.short ?? reciterKey;
      const syncLabel = res.lyrics?.exact_sync ? "exact ayah sync" : "synced verses";
      onToast(
        res.reused
          ? `Playing cached ${res.track.name} (${recShort}) on ESP32.`
          : `Imported ${res.track.name} (${recShort}, ${syncLabel}) to "Quran" playlist!`,
      );
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to import Surah"));
    } finally {
      setBusyImport(false);
    }
  };

  const handleLinkTrack = async () => {
    if (!linkTrackId) {
      onError("Select an uploaded track first.");
      return;
    }
    setBusyLink(true);
    onError(null);
    try {
      const res = await api.quranLinkTrack(linkTrackId, selectedSurah);
      await music.reloadLibrary();
      if (playingTid === linkTrackId) setActiveLyrics(res.lyrics);
      onToast(`Linked Surah ${selectedSurah} (${currentSurahMeta?.name_simple ?? ""}) Uthmani + English verses!`);
      setLinkOpen(false);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to link Surah verses to track"));
    } finally {
      setBusyLink(false);
    }
  };

  const handleQuickLogVerses = async (count: number) => {
    try {
      const h = await api.quranLogHabit({ verses: count, surah: selectedSurah });
      setHabits(h);
      onToast(`Logged +${count} verse${count === 1 ? "" : "s"} · Today: ${h.today.verses}/${h.daily_goal}`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to log verses"));
    }
  };

  const handleSetGoal = async (goal: number) => {
    try {
      const h = await api.quranUpdateGoal({ daily_goal: goal });
      setHabits(h);
      setGoalEditorOpen(false);
      onToast(`Daily Quran goal set to ${goal} verses.`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to update daily goal"));
    }
  };

  const handleTuneRadioEsp = async (st: RadioStation) => {
    if (!streamActive) {
      onError("Connect DFR1154 ESP32-S3 (or enable Demo Stream) to play on ESP32 speaker, or use Browser Preview.");
      return;
    }
    setBusyRadioId(st.id);
    onError(null);
    try {
      await api.radioPlay({
        station_id: st.id,
        volume: music.volume,
        eq_mode: st.category === "quran" ? "voice_hd" : "lofi_warm",
      });
      await onRefreshStatus();
      onToast(`Live on ESP32 Speaker: ${st.name}`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, `Could not tune ${st.name}`));
    } finally {
      setBusyRadioId(null);
    }
  };

  const handleToggleBrowserPreview = (st: RadioStation) => {
    const a = browserAudioRef.current;
    if (!a) return;
    if (browserRadioId === st.id) {
      a.pause();
      a.src = "";
      setBrowserRadioId(null);
      return;
    }
    a.src = api.radioProxyUrl(st.id);
    a.play()
      .then(() => setBrowserRadioId(st.id))
      .catch(() => onError(`Browser could not start ${st.name}`));
  };

  const handleAddCustomRadio = async () => {
    const nm = newRadioName.trim();
    const u = newRadioUrl.trim();
    if (!nm || !u) {
      onError("Enter both a station name and an http(s) audio stream URL.");
      return;
    }
    try {
      const res = await api.radioAddStation({ name: nm, url: u, category: newRadioCat, subtitle: "Custom Stream" });
      setStations(res.stations);
      setNewRadioName("");
      setNewRadioUrl("");
      setAddRadioOpen(false);
      onToast(`Added radio station "${res.station.name}".`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Could not add custom radio station"));
    }
  };

  const periodStats = habits ? habits[habitPeriod] : null;
  const dailyPct = habits?.today.pct ?? 0;

  return (
    <div className="flex flex-col gap-3 flex-1 min-h-0">
      {/* Mobile Apple iOS 26 Sliding Liquid Glass 3-Way Switcher (zero endless scroll on iPhone!) */}
      <div className="lg:hidden shrink-0">
        <div className="ios26-sliding-seg grid-cols-3 w-full p-1">
          <span
            className={`ios26-sliding-thumb ${mobileQuranTab === "radio" ? "is-emerald" : ""}`}
            style={{
              width: "calc((100% - 8px) / 3)",
              transform: `translate3d(${(mobileQuranTab === "home" ? 0 : mobileQuranTab === "mushaf" ? 1 : 2) * 100}%, 0, 0)`,
            }}
            aria-hidden="true"
          />
          {(
            [
              ["home", "Quran"],
              ["mushaf", "Read"],
              ["radio", `Radio (${stations.length})`],
            ] as const
          ).map(([k, lbl]) => (
            <button
              key={k}
              type="button"
              onClick={() => {
                setMobileQuranTab(k);
                if (k === "mushaf") setRightPane("mushaf");
                if (k === "radio") setRightPane("radio");
              }}
              className={`relative z-[2] h-10 rounded-full text-[12.5px] font-semibold transition-colors cursor-pointer ${
                mobileQuranTab === k ? (k === "radio" ? "text-emerald-200" : "text-white") : "text-white/65"
              }`}
            >
              {lbl}
            </button>
          ))}
        </div>
      </div>

    <div className="grid grid-cols-1 lg:grid-cols-12 gap-4 lg:h-[calc(100vh-88px)] lg:min-h-[620px] lg:max-h-[920px] items-stretch pb-28 lg:pb-0">
      <audio ref={browserAudioRef} preload="none" onError={() => setBrowserRadioId(null)} />

      {/* LEFT COLUMN: Quranly Violet/Indigo Habit Card + 1-Click Surah Importer */}
      <div className={`lg:col-span-5 flex-col gap-3 lg:h-full min-h-0 overflow-y-auto pr-0.5 ${mobileQuranTab === "home" ? "flex" : "hidden lg:flex"}`}>
        {/* 1. Quranly-Inspired Habit & Streak Sanctuary Card */}
        <section className="relative overflow-hidden rounded-[22px] border border-violet-300/25 bg-gradient-to-br from-[#2d1b69]/85 via-[#181642]/90 to-[#0c1124]/92 p-4 shadow-[0_18px_46px_rgba(32,16,88,0.45)] shrink-0 space-y-3">
          {/* Subtle Ambient Crescent Glow */}
          <div
            className="pointer-events-none absolute -right-12 -top-12 h-40 w-40 rounded-full opacity-45 blur-2xl"
            style={{ background: "radial-gradient(circle, rgba(167,139,250,0.65), rgba(52,211,153,0.18), transparent 70%)" }}
            aria-hidden="true"
          />

          <div className="relative flex items-start justify-between gap-2">
            <div>
              <div className="flex items-center gap-1.5 text-[10px] font-mono font-bold uppercase tracking-[0.18em] text-violet-200/80">
                <Moon size={12} className="text-amber-300" />
                QURANLY COMPANION
              </div>
              <div className="mt-0.5 flex items-baseline gap-2">
                <span className="text-2xl font-black text-white tabular-nums">
                  {habits?.today.verses ?? 0}
                  <span className="text-sm font-semibold text-violet-200/65"> / {habits?.daily_goal ?? 10} verses</span>
                </span>
                <button
                  type="button"
                  onClick={() => setGoalEditorOpen((v) => !v)}
                  className="rounded-full border border-white/15 bg-white/8 px-2 py-0.5 text-[10px] font-mono text-violet-100/80 hover:bg-white/15 transition cursor-pointer"
                >
                  Goal
                </button>
              </div>
            </div>

            <div className="flex flex-col items-end gap-1">
              <span className="inline-flex items-center gap-1.5 rounded-full border border-amber-300/40 bg-amber-400/15 px-2.5 py-1 text-xs font-bold text-amber-200 shadow-[0_0_16px_rgba(251,191,36,0.2)]">
                <Flame size={13} className="text-amber-300" />
                {habits?.streak_days ?? 0}d Streak
              </span>
              <span className="text-[10px] font-mono text-violet-200/55">Best: {habits?.best_streak ?? 0}d</span>
            </div>
          </div>

          {goalEditorOpen && (
            <div className="relative flex items-center justify-between gap-2 rounded-xl border border-violet-300/25 bg-black/35 px-2.5 py-2">
              <span className="text-[11px] font-mono text-violet-100/80">Daily Verse Goal:</span>
              <div className="flex items-center gap-1">
                {GOAL_PRESETS.map((g) => (
                  <button
                    key={g}
                    type="button"
                    onClick={() => void handleSetGoal(g)}
                    className={`rounded-lg px-2 py-0.5 text-[11px] font-mono font-bold transition cursor-pointer ${
                      habits?.daily_goal === g
                        ? "bg-violet-400 text-slate-950"
                        : "bg-white/10 text-white/80 hover:bg-white/20"
                    }`}
                  >
                    {g}
                  </button>
                ))}
              </div>
            </div>
          )}

          {/* Luminous Daily Goal Progress Bar */}
          <div className="relative space-y-1.5">
            <div className="h-2.5 w-full overflow-hidden rounded-full bg-white/10 border border-white/10">
              <div
                className="h-full rounded-full bg-gradient-to-r from-violet-400 via-fuchsia-400 to-emerald-300 transition-all duration-500 shadow-[0_0_14px_rgba(167,139,250,0.65)]"
                style={{ width: `${Math.max(dailyPct > 0 ? 4 : 0, dailyPct)}%` }}
              />
            </div>
            {/* 7-Day Quranly Streak Dots */}
            <div className="grid grid-cols-7 gap-1 pt-0.5">
              {(habits?.last_7_days ?? []).map((d) => (
                <div
                  key={d.day}
                  title={`${d.day}: ${d.verses} verses · ${d.minutes} min`}
                  className={`flex flex-col items-center rounded-lg py-1 text-[9.5px] font-mono border transition ${
                    d.met_goal
                      ? "bg-emerald-400/20 border-emerald-300/45 text-emerald-100"
                      : d.active
                        ? "bg-violet-400/20 border-violet-300/40 text-violet-100"
                        : "bg-white/[0.04] border-white/[0.07] text-white/40"
                  }`}
                >
                  <span>{d.label}</span>
                  <span className="mt-0.5 h-1.5 w-1.5 rounded-full bg-current" />
                </div>
              ))}
            </div>
          </div>

          {/* Today / Week / Month Stats Switcher (Sliding Liquid Glass Pill!) */}
          <div className="relative rounded-2xl border border-white/12 bg-black/30 p-3 space-y-2.5">
            <div className="flex items-center justify-between gap-2 flex-wrap">
              <div className="ios26-sliding-seg grid-cols-3 w-[186px] p-[3px]">
                <span
                  className="ios26-sliding-thumb"
                  style={{
                    width: "calc((100% - 6px) / 3)",
                    transform: `translate3d(${(habitPeriod === "today" ? 0 : habitPeriod === "week" ? 1 : 2) * 100}%, 0, 0)`,
                  }}
                  aria-hidden="true"
                />
                {(["today", "week", "month"] as const).map((p) => (
                  <button
                    key={p}
                    type="button"
                    onClick={() => setHabitPeriod(p)}
                    className={`relative z-[2] h-7 rounded-full text-[11px] font-semibold capitalize transition-colors cursor-pointer ${
                      habitPeriod === p ? "text-white" : "text-white/60"
                    }`}
                  >
                    {p}
                  </button>
                ))}
              </div>
              <div className="flex items-center gap-1.5">
                <button
                  type="button"
                  onClick={() => void handleQuickLogVerses(1)}
                  className="ios26-glass-pill h-8 px-3 text-[11.5px] font-semibold text-violet-100"
                  title="Log +1 verse read"
                >
                  +1 Ayah
                </button>
                <button
                  type="button"
                  onClick={() => void handleQuickLogVerses(5)}
                  className="ios26-glass-pill h-8 px-3 text-[11.5px] font-semibold text-emerald-100"
                  title="Log +5 verses read"
                >
                  +5
                </button>
              </div>
            </div>
            <div className="grid grid-cols-3 gap-2 text-center">
              <div className="rounded-lg bg-white/[0.04] py-1.5">
                <div className="text-sm font-extrabold text-white tabular-nums">{periodStats?.verses ?? 0}</div>
                <div className="text-[9.5px] font-mono uppercase text-white/45">Verses</div>
              </div>
              <div className="rounded-lg bg-white/[0.04] py-1.5">
                <div className="text-sm font-extrabold text-white tabular-nums">{periodStats?.minutes ?? 0}m</div>
                <div className="text-[9.5px] font-mono uppercase text-white/45">Listened</div>
              </div>
              <div className="rounded-lg bg-white/[0.04] py-1.5">
                <div className="text-sm font-extrabold text-white tabular-nums">
                  {habitPeriod === "today"
                    ? habits?.today.surahs.length ?? 0
                    : (periodStats as { surahs_count?: number } | null)?.surahs_count ?? 0}
                </div>
                <div className="text-[9.5px] font-mono uppercase text-white/45">Surahs</div>
              </div>
            </div>
          </div>

          {/* Sunnah Quick Shortcuts */}
          <div className="relative">
            <div className="text-[10px] font-mono uppercase tracking-wider text-violet-200/65 mb-1.5">
              Quick Sunnah Shortcuts (1-Click Sync &amp; Play)
            </div>
            <div className="grid grid-cols-3 gap-1.5">
              {(catalog?.shortcuts ?? []).map((sc) => (
                <button
                  key={sc.surah}
                  type="button"
                  disabled={busyImport}
                  onClick={() => void handleImportSurah(sc.surah, selectedReciter)}
                  className={`rounded-xl border px-2 py-1.5 text-left transition cursor-pointer disabled:opacity-50 ${
                    selectedSurah === sc.surah
                      ? "border-amber-300/50 bg-amber-400/15 text-amber-50"
                      : "border-white/12 bg-white/[0.05] text-white/85 hover:bg-white/12"
                  }`}
                >
                  <div className="text-[11px] font-bold truncate">{sc.label}</div>
                  <div className="text-[9px] font-mono text-white/50 truncate">{sc.badge}</div>
                </button>
              ))}
            </div>
          </div>
        </section>

        {/* 2. 1-Click Surah Importer & Existing MP3 Linker */}
        <section className="nova-panel p-3.5 space-y-3 shrink-0">
          <div className="flex items-center justify-between gap-2">
            <div>
              <h3 className="text-[13px] font-bold tracking-tight text-white">Surah Recitation</h3>
              <p className="text-[11px] text-white/50">Uthmani Arabic + English Sync</p>
            </div>
            <button
              type="button"
              onClick={onOpenNoorStage}
              className="ios26-glass-pill h-9 px-3.5 text-xs font-semibold border-amber-300/40 text-amber-100"
              title="Launch Full-Screen Noor · Verse Calligraphy Stage"
            >
              <Maximize2 size={13} /> Noor Stage
            </button>
          </div>

          {/* Surah Selector Dropdown */}
          <div className="relative">
            <button
              type="button"
              onClick={() => setSurahPickerOpen((v) => !v)}
              className="w-full flex items-center justify-between gap-2 rounded-xl border border-white/15 bg-black/40 px-3 py-2 text-left hover:border-violet-300/45 transition cursor-pointer"
            >
              <div className="flex items-center gap-2.5 min-w-0">
                <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-lg bg-violet-500/25 border border-violet-300/35 text-[11px] font-mono font-bold text-violet-100">
                  {selectedSurah}
                </span>
                <div className="min-w-0">
                  <div className="text-xs font-bold text-white truncate">
                    {currentSurahMeta?.name_simple ?? `Surah ${selectedSurah}`}
                    <span className="ml-1.5 text-[10.5px] font-normal text-white/50">
                      {currentSurahMeta?.translated_name}
                    </span>
                  </div>
                  <div className="text-[10px] font-mono text-white/45">
                    {currentSurahMeta?.verses_count ?? "—"} Ayahs · {currentSurahMeta?.revelation_place ?? ""}
                  </div>
                </div>
              </div>
              <span className="ks-arabic-script text-lg text-amber-200/90 shrink-0" dir="rtl">
                {currentSurahMeta?.name_arabic}
              </span>
            </button>

            {surahPickerOpen && (
              <div className="mt-1.5 rounded-xl border border-white/15 bg-[#0e1222]/98 p-2 shadow-2xl space-y-2">
                <div className="relative">
                  <Search size={13} className="pointer-events-none absolute left-2.5 top-2.5 text-white/40" />
                  <input
                    type="text"
                    value={surahQuery}
                    onChange={(e) => setSurahQuery(e.target.value)}
                    placeholder="Search Surah 1-114 (e.g. Kahf, Mulk, 36)..."
                    className="nova-input h-8 pl-8 text-xs"
                    autoFocus
                  />
                </div>
                <div className="max-h-48 overflow-y-auto space-y-1 pr-1">
                  {filteredSurahs.map((s) => (
                    <button
                      key={s.number}
                      type="button"
                      onClick={() => {
                        setSelectedSurah(s.number);
                        setSurahPickerOpen(false);
                        setSurahQuery("");
                      }}
                      className={`w-full flex items-center justify-between gap-2 rounded-lg px-2.5 py-1.5 text-left transition cursor-pointer ${
                        s.number === selectedSurah
                          ? "bg-violet-500/28 border border-violet-300/40 text-white"
                          : "hover:bg-white/8 text-white/80"
                      }`}
                    >
                      <span className="flex items-center gap-2 min-w-0">
                        <span className="w-6 text-[10.5px] font-mono text-white/45 tabular-nums">{s.number}.</span>
                        <span className="text-xs font-semibold truncate">{s.name_simple}</span>
                        <span className="text-[10px] text-white/40 truncate hidden sm:inline">{s.translated_name}</span>
                      </span>
                      <span className="ks-arabic-script text-sm text-amber-200/85 shrink-0" dir="rtl">
                        {s.name_arabic}
                      </span>
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>

          {/* Reciter Pills */}
          <div className="space-y-1.5">
            <span className="nova-label mb-0">Reciter</span>
            <div className="flex flex-nowrap overflow-x-auto no-scrollbar gap-1.5 -mx-1 px-1">
              {(catalog?.reciters ?? []).map((r) => (
                <button
                  key={r.key}
                  type="button"
                  onClick={() => {
                    setSelectedReciter(r.key);
                    void api.quranUpdateGoal({ preferred_reciter: r.key }).catch(() => {});
                  }}
                  className={`shrink-0 whitespace-nowrap rounded-full border px-3 py-1.5 text-[11px] font-semibold transition cursor-pointer flex items-center gap-1.5 ${
                    selectedReciter === r.key
                      ? "border-emerald-300/55 bg-emerald-400/18 text-emerald-50 shadow-[0_0_12px_rgba(52,211,153,0.18)]"
                      : "border-white/12 bg-white/[0.04] text-white/70 hover:text-white hover:bg-white/10"
                  }`}
                >
                  <span>{r.short}</span>
                  {r.exact_sync && (
                    <span className="rounded bg-white/12 px-1 py-0.2 text-[8.5px] font-mono uppercase text-emerald-200">
                      Exact
                    </span>
                  )}
                </button>
              ))}
            </div>
          </div>

          {/* Primary Import + Link Uploaded MP3 Buttons */}
          <div className="grid grid-cols-1 sm:grid-cols-12 gap-2">
            <button
              type="button"
              disabled={busyImport}
              onClick={() => void handleImportSurah(selectedSurah, selectedReciter)}
              className="sm:col-span-8 nova-btn h-9 rounded-xl text-xs justify-center border-violet-300/45 bg-gradient-to-r from-violet-500/35 via-indigo-500/35 to-emerald-500/25 text-white hover:brightness-115 shadow-[0_6px_22px_rgba(124,58,237,0.28)]"
            >
              {busyImport ? (
                <>
                  <Loader2 size={14} className="animate-spin" /> Downloading &amp; Syncing…
                </>
              ) : selectedCachedTrack ? (
                <>
                  <Play size={14} /> Play Cached ({formatMusicTime(selectedCachedTrack.duration_s)})
                </>
              ) : (
                <>
                  <Download size={14} /> {streamActive ? "Import & Play on ESP32" : "Import to Quran Playlist"}
                </>
              )}
            </button>
            <button
              type="button"
              onClick={() => setLinkOpen((v) => !v)}
              className={`sm:col-span-4 nova-btn h-9 rounded-xl text-xs justify-center ${linkOpen ? "border-violet-300/50 bg-violet-500/20 text-violet-100" : ""}`}
              title="Attach synced Uthmani Arabic + English verses to an already-uploaded Surah MP3"
            >
              <Link2 size={13} /> Link MP3
            </button>
          </div>

          {linkOpen && (
            <div className="rounded-xl border border-violet-300/25 bg-black/40 p-2.5 space-y-2">
              <div className="text-[10.5px] font-mono text-violet-200/80">
                Attach Surah {selectedSurah} ({currentSurahMeta?.name_simple}) synced ayahs to any uploaded track:
              </div>
              <div className="flex items-center gap-2">
                <select
                  value={linkTrackId}
                  onChange={(e) => setLinkTrackId(e.target.value)}
                  className="nova-input h-8 text-xs flex-1"
                >
                  <option value="">Choose track from library…</option>
                  {music.library.tracks.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.name} ({t.artist} · {formatMusicTime(t.duration_s)})
                    </option>
                  ))}
                </select>
                <button
                  type="button"
                  disabled={busyLink || !linkTrackId}
                  onClick={() => void handleLinkTrack()}
                  className="nova-btn nova-btn-primary h-8 px-3 rounded-lg text-xs shrink-0"
                >
                  {busyLink ? <Loader2 size={12} className="animate-spin" /> : <Check size={12} />} Link
                </button>
              </div>
            </div>
          )}

          {/* Downloaded / Offline-Ready Surahs Shelf */}
          {downloadedQuranTracks.length > 0 && (
            <div className="pt-2 border-t border-white/[0.08] space-y-1.5">
              <div className="flex items-center justify-between text-[10px] font-mono uppercase tracking-wider text-emerald-200/75">
                <span>Offline Ready ({downloadedQuranTracks.length})</span>
                <span className="text-white/40">Instant ESP32 Play</span>
              </div>
              <div className="flex flex-wrap gap-1.5 max-h-24 overflow-y-auto pr-0.5">
                {downloadedQuranTracks.map((tr) => {
                  const isCur = playingTid === tr.id && isSpkPlaying;
                  return (
                    <button
                      key={tr.id}
                      type="button"
                      onClick={() => void handlePlayOfflineSurah(tr)}
                      className={`inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-[10.5px] font-semibold transition cursor-pointer ${
                        isCur
                          ? "border-emerald-300/60 bg-emerald-400/20 text-emerald-100 shadow-[0_0_12px_rgba(52,211,153,0.22)]"
                          : "border-white/12 bg-white/[0.05] text-white/80 hover:bg-white/12"
                      }`}
                      title={`${tr.name} · ${tr.artist} · ${formatMusicTime(tr.duration_s)}`}
                    >
                      <Play size={10} fill="currentColor" />
                      <span className="truncate max-w-[140px]">{tr.name.replace(/^Surah\s+0*/, "")}</span>
                      <span className="text-[9.5px] font-mono opacity-60">{formatMusicTime(tr.duration_s)}</span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}
        </section>
      </div>

      {/* RIGHT COLUMN: Calm Mushaf Reader OR Live Internet Radio Tuner */}
      <div className={`lg:col-span-7 nova-panel p-4 flex-col lg:h-full min-h-0 overflow-hidden ${mobileQuranTab !== "home" ? "flex" : "hidden lg:flex"}`}>
        {/* Top Segmented Mode Switcher + Live Speaker Status Pill */}
        <div className="shrink-0 flex flex-wrap items-center justify-between gap-2 pb-3 border-b border-white/[0.08]">
          <div className="nova-seg-group inline-flex items-center gap-0.5">
            <button
              type="button"
              onClick={() => setRightPane("mushaf")}
              className={`nova-seg-btn px-3 h-7 text-[11px] font-semibold ${rightPane === "mushaf" ? "active" : ""}`}
            >
              <BookOpen size={12} /> Calm Mushaf
            </button>
            <button
              type="button"
              onClick={() => setRightPane("radio")}
              className={`nova-seg-btn px-3 h-7 text-[11px] font-semibold ${rightPane === "radio" ? "active-emerald" : ""}`}
            >
              <Radio size={12} /> Live Radio ({stations.length})
              {isRadioPlaying && <span className="ml-1 h-1.5 w-1.5 rounded-full bg-emerald-400 animate-ping" />}
            </button>
          </div>

          {/* Sleep Timer + Compact Live Playback Control Strip */}
          <div className="flex items-center gap-1.5 flex-wrap">
            <div className="relative">
              <button
                type="button"
                onClick={() => setSleepMenuOpen((v) => !v)}
                className={`nova-btn h-7 px-2.5 text-[10.5px] rounded-full ${
                  (speaker?.sleep_remaining_s ?? 0) > 0
                    ? "border-violet-300/55 bg-violet-500/25 text-violet-100"
                    : ""
                }`}
                title="Hardware sleep timer with smooth 4-second fade-out"
              >
                <Timer size={11} />
                {(speaker?.sleep_remaining_s ?? 0) > 0
                  ? formatMusicTime(speaker?.sleep_remaining_s ?? 0)
                  : "Sleep"}
              </button>
              {sleepMenuOpen && (
                <div className="absolute right-0 mt-1.5 z-30 flex items-center gap-1 rounded-xl border border-white/15 bg-[#0e1222]/98 p-1.5 shadow-2xl">
                  {SLEEP_OPTIONS.map((mins) => (
                    <button
                      key={mins}
                      type="button"
                      onClick={() => void handleSetSleepTimer(mins)}
                      className="rounded-lg bg-white/8 hover:bg-violet-400/30 px-2 py-1 text-[10.5px] font-mono text-white cursor-pointer whitespace-nowrap"
                    >
                      {mins === 0 ? "Off" : `${mins}m`}
                    </button>
                  ))}
                </div>
              )}
            </div>

            {speaker?.loaded && (
              <div className="flex items-center gap-1.5 rounded-full border border-white/15 bg-black/40 pl-2.5 pr-1.5 py-1 max-w-[260px]">
                <span
                  className={`h-2 w-2 rounded-full shrink-0 ${
                    isSpkPlaying ? "bg-emerald-400 animate-pulse" : "bg-amber-300/60"
                  }`}
                />
                <span className="text-[11px] font-semibold text-white/90 truncate">{speaker.title}</span>
                <button
                  type="button"
                  onClick={() => void music.togglePlayPause()}
                  className="flex h-6 w-6 shrink-0 items-center justify-center rounded-full bg-white/12 text-white hover:bg-white/25 cursor-pointer"
                  title={isSpkPlaying ? "Pause ESP32 Speaker" : "Resume ESP32 Speaker"}
                >
                  {isSpkPlaying ? <Pause size={11} /> : <Play size={11} />}
                </button>
                <button
                  type="button"
                  onClick={() => void music.stopPlayback()}
                  className="flex h-6 w-6 shrink-0 items-center justify-center rounded-full bg-white/8 text-white/70 hover:text-rose-300 hover:bg-rose-500/20 cursor-pointer"
                  title="Stop playback"
                >
                  <Square size={10} />
                </button>
              </div>
            )}
          </div>
        </div>

        {rightPane === "mushaf" ? (
          /* CALM MUSHAF VERSE READER */
          <div className="flex-1 min-h-0 flex flex-col pt-3 overflow-hidden">
            <div className="shrink-0 flex flex-wrap items-center justify-between gap-2 mb-2.5 px-1">
              <div>
                <div className="flex items-center gap-2">
                  <h2 className="text-base font-bold text-white">
                    Surah {surahData?.name_simple ?? currentSurahMeta?.name_simple ?? selectedSurah}
                  </h2>
                  <span className="ks-arabic-script text-xl text-amber-200/95" dir="rtl">
                    {surahData?.name_arabic ?? currentSurahMeta?.name_arabic}
                  </span>
                </div>
                <div className="text-[11px] font-mono text-white/50">
                  {surahData?.translated_name ?? currentSurahMeta?.translated_name} · {surahData?.verses_count ?? "—"} Verses
                  {syncedAyahState.matchesSurah && (
                    <span className="ml-2 text-emerald-300 font-bold">● Synced to ESP32 — tap any verse to seek</span>
                  )}
                </div>
              </div>
              <div className="flex items-center gap-1.5 flex-wrap">
                {syncedAyahState.matchesSurah && (
                  <button
                    type="button"
                    onClick={() => setAutoFollow((v) => !v)}
                    className={`nova-btn h-7 px-2.5 text-[10.5px] rounded-full ${
                      autoFollow ? "border-emerald-300/45 bg-emerald-500/18 text-emerald-100" : ""
                    }`}
                    title="Auto-scroll Mushaf to follow recited ayah"
                  >
                    {autoFollow ? "Follow: ON" : "Follow: OFF"}
                  </button>
                )}
                <button
                  type="button"
                  onClick={() => setShowTranslation((v) => !v)}
                  className={`nova-btn h-7 px-2.5 text-[10.5px] rounded-full ${showTranslation ? "border-violet-300/45 bg-violet-500/20 text-violet-100" : ""}`}
                >
                  {showTranslation ? "EN: ON" : "EN: OFF"}
                </button>
                <button
                  type="button"
                  onClick={onOpenNoorStage}
                  className="nova-btn h-7 px-2.5 text-[10.5px] rounded-full border-amber-300/35 text-amber-100"
                >
                  <Sparkles size={11} /> Full-Screen Noor
                </button>
              </div>
            </div>

            {/* Synced Ayah Transport Bar when this Surah is active on ESP32 */}
            {syncedAyahState.matchesSurah && speaker?.loaded && !speaker.is_radio && (
              <div className="shrink-0 mb-2.5 rounded-xl border border-amber-300/25 bg-black/40 px-3 py-2 flex items-center gap-2.5">
                <button
                  type="button"
                  onClick={() => jumpAyahDelta(-1)}
                  className="flex h-6 w-6 items-center justify-center rounded-full bg-white/10 hover:bg-white/20 text-white cursor-pointer"
                  title="Previous Ayah"
                >
                  <ChevronLeft size={13} />
                </button>
                <span className="text-[10.5px] font-mono text-amber-200 font-bold shrink-0 tabular-nums">
                  Ayah {syncedAyahState.activeIdx >= 0 ? syncedAyahState.activeIdx + 1 : 1}/{surahData?.verses_count ?? activeLyrics?.lines.length ?? 0}
                </span>
                <button
                  type="button"
                  onClick={() => jumpAyahDelta(1)}
                  className="flex h-6 w-6 items-center justify-center rounded-full bg-white/10 hover:bg-white/20 text-white cursor-pointer"
                  title="Next Ayah"
                >
                  <ChevronRight size={13} />
                </button>
                {(() => {
                  const durMax = Math.max(1, speaker.duration_s || 1);
                  const curVal = Math.min(durMax, speaker.elapsed_s || 0);
                  const seekPct = Math.max(0, Math.min(100, (curVal / durMax) * 100));
                  const thumbX = `calc(${seekPct}% + ${(0.5 - seekPct / 100) * 24}px)`;
                  return (
                    <div className={`nova-range-wrap nova-range-wrap--compact flex-1 ${seekDragging ? "is-dragging" : ""}`}>
                      <div className="nova-range-track">
                        <div className="nova-range-fill" style={{ width: thumbX }} />
                      </div>
                      <input
                        type="range"
                        min={0}
                        max={durMax}
                        step={0.5}
                        value={curVal}
                        onPointerDown={() => setSeekDragging(true)}
                        onPointerUp={() => setSeekDragging(false)}
                        onPointerCancel={() => setSeekDragging(false)}
                        onChange={(e) => music.seekTo(Number(e.target.value))}
                        className="nova-range-input"
                        aria-label="Surah recitation seek"
                      />
                      <div className="nova-range-thumb" style={{ left: thumbX }} aria-hidden="true" />
                    </div>
                  );
                })()}
                <span className="text-[10px] font-mono text-white/65 tabular-nums shrink-0">
                  {formatMusicTime(speaker.elapsed_s)} / {formatMusicTime(speaker.duration_s)}
                </span>
              </div>
            )}

            {loadingSurah ? (
              <div className="flex-1 flex flex-col items-center justify-center gap-2 text-white/55">
                <Loader2 size={22} className="animate-spin text-violet-300" />
                <span className="text-xs font-mono">Loading Uthmani Mushaf…</span>
              </div>
            ) : !surahData?.verses?.length ? (
              <div className="flex-1 flex items-center justify-center text-sm text-white/45">
                Select any Surah to open the calm Mushaf view.
              </div>
            ) : (
              <div className="flex-1 min-h-0 max-h-[68vh] lg:max-h-none overflow-y-auto pr-1.5 space-y-2.5">
                {surahData.bismillah_pre && surahData.number !== 1 && surahData.number !== 9 && (
                  <div
                    dir="rtl"
                    className="ks-arabic-script text-center text-2xl sm:text-3xl text-amber-200/90 py-3 rounded-2xl border border-amber-300/18 bg-gradient-to-r from-emerald-950/45 via-amber-950/25 to-violet-950/45"
                  >
                    بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ
                  </div>
                )}

                {surahData.verses.map((v) => {
                  const isActive = syncedAyahState.activeKey === v.verse_key;
                  const seekTime = syncedAyahState.timeByKey.get(v.verse_key);
                  return (
                    <div
                      key={v.verse_key}
                      ref={isActive ? activeAyahRef : undefined}
                      onClick={() => {
                        if (syncedAyahState.matchesSurah && seekTime !== undefined) {
                          music.seekTo(seekTime);
                        }
                      }}
                      className={`rounded-2xl border p-4 transition-all duration-300 ${
                        syncedAyahState.matchesSurah && seekTime !== undefined ? "cursor-pointer" : ""
                      } ${
                        isActive
                          ? "border-amber-300/55 bg-gradient-to-br from-emerald-900/45 via-violet-900/35 to-black/55 shadow-[0_0_28px_rgba(251,191,36,0.18)]"
                          : "border-white/[0.08] bg-black/30 hover:border-white/18 hover:bg-white/[0.04]"
                      }`}
                    >
                      <div className="flex items-center justify-between gap-2 mb-2">
                        <span
                          className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-0.5 text-[10.5px] font-mono ${
                            isActive
                              ? "bg-amber-400/20 border border-amber-300/45 text-amber-100 font-bold"
                              : "bg-white/[0.06] border border-white/10 text-white/55"
                          }`}
                        >
                          {v.verse_key}
                          {seekTime !== undefined && syncedAyahState.matchesSurah && (
                            <span className="opacity-75">· {formatMusicTime(seekTime)}</span>
                          )}
                        </span>
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            void handleQuickLogVerses(1);
                          }}
                          className="rounded-full bg-white/[0.06] hover:bg-violet-400/25 border border-white/10 px-2 py-0.5 text-[10px] font-mono text-white/60 hover:text-violet-100 transition cursor-pointer"
                          title="Mark verse read toward daily Quranly goal"
                        >
                          +1 Read
                        </button>
                      </div>

                      <p
                        dir="rtl"
                        className={`ks-arabic-script text-right text-2xl sm:text-[29px] leading-[2.05] ${
                          isActive ? "text-amber-50 drop-shadow-[0_0_18px_rgba(251,191,36,0.3)]" : "text-white/95"
                        }`}
                      >
                        {v.arabic}{" "}
                        <span className="inline-block mx-1 text-lg sm:text-xl text-amber-300/85 font-normal">
                          ﴿{toArabicNum(v.number)}﴾
                        </span>
                      </p>

                      {showTranslation && v.translation && (
                        <p
                          className={`mt-2.5 pt-2.5 border-t border-white/[0.07] text-xs sm:text-[13.5px] leading-relaxed ${
                            isActive ? "text-amber-100/90" : "text-white/65"
                          }`}
                        >
                          {v.translation}
                        </p>
                      )}
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        ) : (
          /* LIVE INTERNET RADIO TUNER */
          <div className="flex-1 min-h-0 flex flex-col pt-3 overflow-hidden space-y-3">
            {/* Live On-Air Tuner Banner + High-DPI Real-Time Canvas FFT Spectrum */}
            <div className="shrink-0 rounded-2xl border border-white/12 bg-gradient-to-br from-[#102226]/75 via-[#111526]/85 to-[#1b1332]/75 p-3.5 space-y-3 shadow-[inset_0_1px_0_rgba(255,255,255,0.12)]">
              <div className="grid grid-cols-1 sm:grid-cols-12 gap-3 items-center">
                <div className="sm:col-span-6 min-w-0">
                  <div className="flex items-center gap-2">
                    <span
                      className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-0.5 text-[9.5px] font-mono font-bold uppercase ${
                        speaker?.radio_buffering && isRadioPlaying
                          ? "bg-amber-400/20 border border-amber-300/45 text-amber-200"
                          : isRadioPlaying
                            ? "bg-emerald-400/20 border border-emerald-300/45 text-emerald-200"
                            : "bg-white/8 border border-white/15 text-white/55"
                      }`}
                    >
                      <span
                        className={`h-1.5 w-1.5 rounded-full ${
                          speaker?.radio_buffering && isRadioPlaying
                            ? "bg-amber-300 animate-pulse"
                            : isRadioPlaying
                              ? "bg-emerald-400 animate-ping"
                              : "bg-white/40"
                        }`}
                      />
                      {speaker?.radio_buffering && isRadioPlaying
                        ? "CONNECTING STREAM…"
                        : isRadioPlaying
                          ? "ON AIR · MAX98357A"
                          : "TUNER STANDBY"}
                    </span>
                    {isRadioPlaying && !speaker?.radio_buffering && (
                      <span className="text-[10.5px] font-mono text-white/60 tabular-nums">
                        {formatMusicTime(speaker?.elapsed_s ?? 0)}
                      </span>
                    )}
                  </div>
                  <div className="mt-1.5 text-[15px] font-bold text-white truncate">
                    {speaker?.is_radio ? speaker.title : "Select a 24/7 Quran or Global Radio Stream"}
                  </div>
                  <div className="text-[11px] text-white/52 truncate">
                    {speaker?.is_radio
                      ? speaker.radio_error || speaker.artist || "Streaming 24 kHz PCM to ESP32"
                      : "PyAV live decode · AGC + 5-band EQ → ESP32 speaker"}
                  </div>
                </div>

                {/* High-DPI Live Canvas FFT Spectrum Analyzer */}
                <div className="sm:col-span-6">
                  <RadioSpectrumCanvas
                    bars={speaker?.bars}
                    live={isRadioPlaying}
                    buffering={Boolean(speaker?.radio_buffering && isRadioPlaying)}
                  />
                </div>
              </div>

              {/* Apple Liquid Glass Volume Slider + Real-Time Click-Free Radio EQ */}
              <div className="flex flex-wrap items-center gap-3 pt-0.5">
                <div className="flex items-center gap-2 flex-1 min-w-[180px]">
                  <button
                    type="button"
                    onClick={() => music.changeVolume(music.volume === 0 ? lastVolRef.current || 80 : 0)}
                    className="flex h-7 w-7 shrink-0 items-center justify-center rounded-full bg-white/[0.06] border border-white/12 text-white/75 hover:text-white hover:bg-white/14 transition cursor-pointer"
                    title={music.volume === 0 ? "Unmute ESP32 Speaker" : "Mute ESP32 Speaker"}
                  >
                    <DynamicSpeakerIcon volume={music.volume} muted={music.volume === 0} size={14} />
                  </button>
                  {(() => {
                    const volPct = Math.max(0, Math.min(100, music.volume));
                    const thumbX = `calc(${volPct}% + ${(0.5 - volPct / 100) * 24}px)`;
                    return (
                      <div className={`nova-range-wrap nova-range-wrap--compact flex-1 ${volDragging ? "is-dragging" : ""}`}>
                        <div className="nova-range-track">
                          <div className="nova-range-fill" style={{ width: thumbX }} />
                        </div>
                        <input
                          type="range"
                          min={0}
                          max={100}
                          value={music.volume}
                          onPointerDown={() => setVolDragging(true)}
                          onPointerUp={() => setVolDragging(false)}
                          onPointerCancel={() => setVolDragging(false)}
                          onChange={(e) => music.changeVolume(Number(e.target.value))}
                          className="nova-range-input"
                          aria-label="Radio Speaker Volume"
                        />
                        <div className="nova-range-thumb" style={{ left: thumbX }} aria-hidden="true" />
                      </div>
                    );
                  })()}
                  <span className="text-[11px] font-mono text-white/80 w-9 text-right tabular-nums">{music.volume}%</span>
                </div>
                <div className="flex items-center gap-1.5 flex-nowrap overflow-x-auto no-scrollbar -mx-1 px-1">
                  {RADIO_EQ_QUICK.map((eq) => {
                    const activeEq = (speaker?.eq_mode ?? music.eqMode) === eq.key;
                    return (
                      <button
                        key={eq.key}
                        type="button"
                        onClick={() => music.changeEq(eq.key)}
                        className={`shrink-0 whitespace-nowrap rounded-full border px-3 py-1 text-[10.5px] font-semibold transition cursor-pointer ${
                          activeEq
                            ? "border-sky-300/55 bg-sky-400/20 text-sky-100 shadow-[0_0_12px_rgba(56,189,248,0.2)]"
                            : "border-white/10 bg-white/[0.05] text-white/60 hover:text-white hover:bg-white/10"
                        }`}
                        title={`Live DSP EQ: ${eq.label}`}
                      >
                        {eq.label}
                      </button>
                    );
                  })}
                </div>
              </div>

              {browserRadioId && (
                <div className="flex items-center justify-between gap-2 rounded-xl border border-sky-300/35 bg-sky-500/15 px-2.5 py-1.5 text-[11px] text-sky-100">
                  <span className="truncate">
                    Browser Preview Playing: <b>{stations.find((s) => s.id === browserRadioId)?.name ?? "Radio"}</b>
                  </span>
                  <button
                    type="button"
                    onClick={() => {
                      const a = browserAudioRef.current;
                      if (a) {
                        a.pause();
                        a.src = "";
                      }
                      setBrowserRadioId(null);
                    }}
                    className="rounded-lg bg-white/15 hover:bg-white/25 px-2 py-0.5 text-[10px] font-mono font-bold cursor-pointer shrink-0"
                  >
                    Stop Preview
                  </button>
                </div>
              )}
            </div>

            {/* Category Filter + Add Custom Stream Button */}
            <div className="shrink-0 flex items-center justify-between gap-2">
              <div className="flex flex-nowrap overflow-x-auto no-scrollbar items-center gap-1.5 min-w-0 flex-1">
                {(
                  [
                    { key: "all", label: "All" },
                    { key: "quran", label: "Quran 24/7" },
                    { key: "lofi", label: "Lo-Fi & Focus" },
                    { key: "fm", label: "Global FM" },
                    { key: "custom", label: "Custom" },
                  ] as const
                ).map((cat) => (
                  <button
                    key={cat.key}
                    type="button"
                    onClick={() => setRadioFilter(cat.key)}
                    className={`shrink-0 whitespace-nowrap rounded-full border px-3 py-1 text-[10.5px] font-semibold transition cursor-pointer ${
                      radioFilter === cat.key
                        ? "border-emerald-300/50 bg-emerald-400/20 text-emerald-100"
                        : "border-white/10 bg-white/[0.04] text-white/65 hover:text-white"
                    }`}
                  >
                    {cat.label}
                  </button>
                ))}
              </div>
              <button
                type="button"
                onClick={() => setAddRadioOpen((v) => !v)}
                className="nova-btn h-7 px-2.5 text-[10.5px] rounded-full"
              >
                <Plus size={12} /> Add Stream URL
              </button>
            </div>

            {addRadioOpen && (
              <div className="shrink-0 rounded-xl border border-white/15 bg-black/45 p-3 grid grid-cols-1 sm:grid-cols-12 gap-2 items-end">
                <div className="sm:col-span-4">
                  <span className="nova-label mb-1">Station Name</span>
                  <input
                    type="text"
                    value={newRadioName}
                    onChange={(e) => setNewRadioName(e.target.value)}
                    placeholder="e.g. Madinah Live FM"
                    className="nova-input h-8 text-xs"
                  />
                </div>
                <div className="sm:col-span-5">
                  <span className="nova-label mb-1">HTTPS Stream URL (MP3/AAC)</span>
                  <input
                    type="url"
                    value={newRadioUrl}
                    onChange={(e) => setNewRadioUrl(e.target.value)}
                    placeholder="https://..."
                    className="nova-input h-8 text-xs"
                  />
                </div>
                <div className="sm:col-span-3 flex gap-1.5">
                  <select
                    value={newRadioCat}
                    onChange={(e) => setNewRadioCat(e.target.value as "quran" | "lofi" | "fm" | "custom")}
                    className="nova-input h-8 text-[11px] w-20"
                  >
                    <option value="quran">Quran</option>
                    <option value="lofi">Lo-Fi</option>
                    <option value="fm">FM</option>
                    <option value="custom">Custom</option>
                  </select>
                  <button
                    type="button"
                    onClick={() => void handleAddCustomRadio()}
                    className="nova-btn nova-btn-primary h-8 px-3 text-xs rounded-lg flex-1 justify-center"
                  >
                    Save
                  </button>
                </div>
              </div>
            )}

            {/* Station Cards Grid */}
            <div className="flex-1 min-h-0 max-h-[62vh] lg:max-h-none overflow-y-auto pr-1 grid grid-cols-1 sm:grid-cols-2 gap-2.5 content-start">
              {filteredStations.map((st) => {
                const isActiveEsp = Boolean(speaker?.is_radio && speaker?.radio_station_id === st.id && isSpkPlaying);
                const isBrowserOn = browserRadioId === st.id;
                const isTuning = busyRadioId === st.id;
                return (
                  <div
                    key={st.id}
                    className={`rounded-2xl border p-3 flex flex-col justify-between gap-2.5 transition ${
                      isActiveEsp
                        ? "border-emerald-300/55 bg-emerald-500/15 shadow-[0_0_22px_rgba(52,211,153,0.18)]"
                        : "border-white/10 bg-black/35 hover:border-white/22 hover:bg-white/[0.04]"
                    }`}
                  >
                    <div className="flex items-start justify-between gap-2">
                      <div className="min-w-0">
                        <div className="flex items-center gap-1.5">
                          <span
                            className={`rounded px-1.5 py-0.5 text-[9px] font-mono uppercase font-bold ${
                              st.category === "quran"
                                ? "bg-amber-400/18 text-amber-200 border border-amber-300/30"
                                : st.category === "lofi"
                                  ? "bg-violet-400/18 text-violet-200 border border-violet-300/30"
                                  : "bg-sky-400/18 text-sky-200 border border-sky-300/30"
                            }`}
                          >
                            {st.category}
                          </span>
                          {isActiveEsp && (
                            <span className="text-[9.5px] font-mono font-bold text-emerald-300 animate-pulse">LIVE</span>
                          )}
                        </div>
                        <div className="mt-1 text-xs font-bold text-white truncate">{st.name}</div>
                        <div className="text-[10.5px] text-white/50 truncate">{st.subtitle}</div>
                      </div>

                      <div className="flex items-center gap-1 shrink-0">
                        <button
                          type="button"
                          onClick={async () => {
                            const r = await api.radioToggleFav(st.id);
                            setStations(r.stations);
                          }}
                          className={`p-1 rounded-lg transition cursor-pointer ${
                            st.fav ? "text-rose-400" : "text-white/35 hover:text-white/80"
                          }`}
                          title="Favorite station"
                        >
                          <Heart size={13} fill={st.fav ? "currentColor" : "none"} />
                        </button>
                        {st.is_custom && (
                          <button
                            type="button"
                            onClick={async () => {
                              const r = await api.radioDeleteStation(st.id);
                              setStations(r.stations);
                            }}
                            className="p-1 rounded-lg text-white/35 hover:text-rose-400 transition cursor-pointer"
                            title="Delete custom station"
                          >
                            <Trash2 size={13} />
                          </button>
                        )}
                      </div>
                    </div>

                    <div className="flex items-center gap-1.5">
                      <button
                        type="button"
                        disabled={isTuning}
                        onClick={() => (isActiveEsp ? void music.stopPlayback() : void handleTuneRadioEsp(st))}
                        className={`flex-1 nova-btn h-8 text-[11px] rounded-xl justify-center transition ${
                          isActiveEsp
                            ? "border-rose-400/45 bg-rose-500/20 text-rose-100 hover:bg-rose-500/30"
                            : "border-white/15 bg-white/[0.07] text-white/90 hover:bg-white/[0.15] hover:border-white/28"
                        }`}
                      >
                        {isTuning ? (
                          <Loader2 size={12} className="animate-spin" />
                        ) : isActiveEsp ? (
                          <>
                            <Square size={11} /> Stop ESP32
                          </>
                        ) : (
                          <>
                            <Play size={11} fill="currentColor" /> Tune ESP32
                          </>
                        )}
                      </button>
                      <button
                        type="button"
                        onClick={() => handleToggleBrowserPreview(st)}
                        className={`nova-btn h-8 px-2.5 text-[10.5px] rounded-xl ${
                          isBrowserOn ? "border-sky-300/50 bg-sky-400/20 text-sky-100" : "border-white/12 bg-white/[0.04]"
                        }`}
                        title="Preview stream on this laptop/phone browser"
                      >
                        {isBrowserOn ? <Pause size={11} /> : <Volume2 size={11} />}
                      </button>
                    </div>
                  </div>
                );
              })}
            </div>
          </div>
        )}
      </div>
    </div>
    </div>
  );
}
