import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AlertCircle, BookOpen, Camera, CheckCircle2, Mic, Sliders } from "lucide-react";
import { AudioTab } from "./components/AudioTab";
import { DarkroomTab } from "./components/DarkroomTab";
import { NovaAmbientBackdrop, type NovaThemeKey } from "./components/NovaAmbientBackdrop";
import type { VizMode } from "./components/NovaControlCenter";
import { NovaFmpCard } from "./components/NovaFmpCard";
import { NovaHeader } from "./components/NovaHeader";
import { NovaKaraokeStage } from "./components/NovaKaraokeStage";
import { QuranRadioTab } from "./components/QuranRadioTab";
import { ViewfinderTab } from "./components/ViewfinderTab";
import { useNovaMusicController } from "./hooks/useNovaMusicController";
import { api, initAuthFromUrl } from "./lib/api";
import { installGlobalIosHaptics, triggerHaptic } from "./lib/haptics";
import type { AspectRatio, EditParams, FrameStyle, HistogramData, LectureItem, PhotoItem, StatusResp } from "./lib/types";

initAuthFromUrl();

const ASPECT_OPTIONS: { key: AspectRatio; label: string; ratio: number }[] = [
  { key: "4:3", label: "4:3 Land", ratio: 4 / 3 },
  { key: "16:9", label: "16:9 Wide", ratio: 16 / 9 },
  { key: "1:1", label: "1:1 Sq", ratio: 1 },
  { key: "3:4", label: "3:4 Port", ratio: 3 / 4 },
  { key: "9:16", label: "9:16 Story", ratio: 9 / 16 },
];

const DEFAULT_EDIT: EditParams = {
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
  rotate: 0,
  aspect: "4:3",
  focus_mode: false,
  ir_fix: true,
  rtx_ai: true,
  ai_quality: "balanced",
  super_res: false,
  date_stamp: false,
  frame_style: "none",
};

function playBrowserSentryChime() {
  try {
    const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
    if (!AudioCtx) return;
    const ctx = new AudioCtx();
    const now = ctx.currentTime;
    [880, 1318.5].forEach((freq, i) => {
      const osc = ctx.createOscillator();
      const gain = ctx.createGain();
      osc.type = "sine";
      osc.frequency.setValueAtTime(freq, now + i * 0.11);
      gain.gain.setValueAtTime(0.001, now + i * 0.11);
      gain.gain.exponentialRampToValueAtTime(0.14, now + i * 0.11 + 0.015);
      gain.gain.exponentialRampToValueAtTime(0.0001, now + i * 0.11 + 0.25);
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc.start(now + i * 0.11);
      osc.stop(now + i * 0.11 + 0.26);
    });
    setTimeout(() => void ctx.close(), 650);
  } catch {
    /* ignore WebAudio autoplay restrictions */
  }
}

export default function App() {
  const [tab, setTab] = useState<"camera" | "darkroom" | "lecture" | "quran">("camera");
  const [status, setStatus] = useState<StatusResp | null>(null);
  const [photos, setPhotos] = useState<PhotoItem[]>([]);
  const [lectures, setLectures] = useState<LectureItem[]>([]);
  const [lectureTitle, setLectureTitle] = useState("Lecture Note");
  const [busyLecture, setBusyLecture] = useState(false);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [liveEdit, setLiveEdit] = useState<EditParams>(DEFAULT_EDIT);
  const [darkEdit, setDarkEdit] = useState<EditParams>(DEFAULT_EDIT);

  const [rawViewfinder, setRawViewfinder] = useState(false);
  const [showGrid, setShowGrid] = useState(true);
  const [busyCapture, setBusyCapture] = useState<string | null>(null);
  const [busyApply, setBusyApply] = useState(false);
  const [busyCal, setBusyCal] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [toastState, setToastState] = useState<{ msg: string; darkroom: boolean } | null>(null);

  // NOVA OS Theme & Glass preferences (persisted locally)
  const [theme, setTheme] = useState<NovaThemeKey>(() => {
    try {
      const saved = localStorage.getItem("charm_nova_theme") as NovaThemeKey | null;
      if (saved && ["ember", "midnight", "liquid-glass", "aurora", "forest"].includes(saved)) return saved;
    } catch {
      /* ignore */
    }
    return "liquid-glass";
  });
  const [auroraOn, setAuroraOn] = useState<boolean>(() => {
    try {
      return localStorage.getItem("charm_nova_aurora") !== "0";
    } catch {
      return true;
    }
  });
  const [ultraGlass, setUltraGlass] = useState<boolean>(() => {
    try {
      return localStorage.getItem("charm_nova_glass") !== "crisp";
    } catch {
      return true;
    }
  });
  const [vizMode, setVizMode] = useState<VizMode>(() => {
    try {
      const saved = localStorage.getItem("charm_nova_viz") as VizMode | null;
      if (
        saved &&
        [
          "silk_ribbon",
          "xo_crimson",
          "chrome_rings",
          "velvet_bars",
          "harmonic",
          "carrier",
          "phase",
          "spectrum",
          "bars_mirror",
          "spectrogram",
          "lissajous",
          "radial_orb",
          "matrix_3d",
          "dna_helix",
        ].includes(saved)
      ) {
        return saved;
      }
    } catch {
      /* ignore */
    }
    return "silk_ribbon";
  });
  const [lyricsEnabled, setLyricsEnabled] = useState<boolean>(() => {
    try {
      return localStorage.getItem("charm_nova_lyrics") !== "0";
    } catch {
      return true;
    }
  });
  const [karaokeOpen, setKaraokeOpen] = useState(false);
  const [karaokeSkinHint, setKaraokeSkinHint] = useState<"quran_noor" | null>(null);

  useEffect(() => {
    try {
      localStorage.setItem("charm_nova_lyrics", lyricsEnabled ? "1" : "0");
    } catch {
      /* ignore */
    }
  }, [lyricsEnabled]);

  useEffect(() => {
    try {
      localStorage.setItem("charm_nova_viz", vizMode);
    } catch {
      /* ignore */
    }
  }, [vizMode]);

  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    try {
      localStorage.setItem("charm_nova_theme", theme);
    } catch {
      /* ignore */
    }
  }, [theme]);

  useEffect(() => {
    try {
      localStorage.setItem("charm_nova_aurora", auroraOn ? "1" : "0");
    } catch {
      /* ignore */
    }
  }, [auroraOn]);

  useEffect(() => {
    document.documentElement.dataset.glass = ultraGlass ? "ultra" : "crisp";
    try {
      localStorage.setItem("charm_nova_glass", ultraGlass ? "ultra" : "crisp");
    } catch {
      /* ignore */
    }
  }, [ultraGlass]);

  // Hardware dials & Darkroom interactive states
  const [irPwm, setIrPwm] = useState(0);
  const [hmirror, setHmirror] = useState(false);
  const [vflip, setVflip] = useState(false);
  const [playingLive, setPlayingLive] = useState(false);
  const [livePlaySeq, setLivePlaySeq] = useState(0);
  const [showOrig, setShowOrig] = useState(false);
  const [compareSplit, setCompareSplit] = useState(false);
  const [splitPct, setSplitPct] = useState(50);
  const [timerSec, setTimerSec] = useState<0 | 3 | 5>(0);
  const [countdown, setCountdown] = useState<number | null>(null);
  const [histData, setHistData] = useState<HistogramData | null>(null);
  const [imgVer, setImgVer] = useState(1);
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const upgradingIdsRef = useRef<Set<string>>(new Set());
  const prevSentryCountRef = useRef<number | null>(null);

  const flashToast = useCallback((msg: string, darkroom = false) => {
    setToastState({ msg, darkroom });
    setTimeout(() => setToastState((cur) => (cur?.msg === msg ? null : cur)), 3400);
  }, []);

  const refreshPhotos = useCallback(async () => {
    try {
      const [rp, rl] = await Promise.all([api.photos(), api.lectures()]);
      let finishedUpgrade = false;
      const nextUpgrading = new Set<string>();
      for (const p of rp.photos) {
        const st = String(p.meta?.rtx_status ?? "");
        if (st === "queued" || st === "running" || st === "upgrading") {
          nextUpgrading.add(p.id);
        } else if (upgradingIdsRef.current.has(p.id)) {
          finishedUpgrade = true;
        }
      }
      upgradingIdsRef.current = nextUpgrading;
      setPhotos(rp.photos);
      setLectures(rl.lectures);
      if (finishedUpgrade) setImgVer((v) => v + 1);
    } catch {
      /* ignore transient */
    }
  }, []);

  const applyTelemetryStatus = useCallback(
    (incoming: StatusResp, triggerLiveEditInit = false) => {
      setStatus((prev) => ({
        ...incoming,
        presets: incoming.presets ?? prev?.presets ?? ({} as StatusResp["presets"]),
      }));
      if (triggerLiveEditInit && incoming.live_edit) {
        setLiveEdit(incoming.live_edit);
      }
      const detCount = Number(incoming?.sentry?.detections ?? 0);
      if (prevSentryCountRef.current !== null && detCount > prevSentryCountRef.current) {
        if (incoming?.sentry?.chime !== false) playBrowserSentryChime();
        void refreshPhotos();
        flashToast(`Person Sentry captured entry (${incoming?.sentry?.last_reason ?? "detected"})`, true);
      }
      prevSentryCountRef.current = detCount;
      if (incoming.telemetry?.ir_pwm !== undefined) setIrPwm(incoming.telemetry.ir_pwm);
      return incoming;
    },
    [flashToast, refreshPhotos],
  );

  const refreshStatus = useCallback(async () => {
    try {
      const s = await api.status();
      return applyTelemetryStatus(s);
    } catch {
      /* server polling handles reconnect silently */
      return null;
    }
  }, [applyTelemetryStatus]);

  const toggleLectureMic = useCallback(async () => {
    setBusyLecture(true);
    setErrorMsg(null);
    try {
      if (status?.lecture?.recording) {
        const res = await api.lectureStop();
        await refreshPhotos();
        await refreshStatus();
        flashToast(`Saved Lecture audio (${res.item.duration_s}s, 16kHz Voice Clarity WAV)!`);
      } else {
        await api.lectureStart(lectureTitle);
        await refreshStatus();
      }
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Lecture mic mode error");
    } finally {
      setBusyLecture(false);
    }
  }, [status?.lecture?.recording, lectureTitle, refreshPhotos, refreshStatus, flashToast]);

  const [wsConnected, setWsConnected] = useState(false);
  const wsRef = useRef<WebSocket | null>(null);
  const tabRef = useRef(tab);
  tabRef.current = tab;

  useEffect(() => {
    refreshStatus().then((s) => {
      if (s?.live_edit) setLiveEdit(s.live_edit);
    });
    void refreshPhotos();
  }, []);

  // Push active tab context over WebSocket when switching tabs (so histogram pauses off Camera tab)
  useEffect(() => {
    const ws = wsRef.current;
    if (ws && ws.readyState === WebSocket.OPEN) {
      try {
        ws.send(JSON.stringify({ tab }));
      } catch {
        /* ignore */
      }
    }
  }, [tab]);

  // Real-time 15 Hz telemetry + histogram WebSocket (zero HTTP polling while connected)
  // Skipped automatically in Standalone ESP32 Wi-Fi or Native iOS local-server mode
  const isStandalone = Boolean(status?.standalone);
  const skipWs = Boolean(status?.standalone || status?.ios_native);
  useEffect(() => {
    if (skipWs) {
      setWsConnected(false);
      if (wsRef.current) {
        wsRef.current.close();
        wsRef.current = null;
      }
      return;
    }
    let closed = false;
    let reconnectTimer: number | null = null;
    const connect = () => {
      if (closed) return;
      try {
        const ws = new WebSocket(api.telemetryWsUrl());
        wsRef.current = ws;
        ws.onopen = () => {
          if (closed) return;
          setWsConnected(true);
          try {
            ws.send(JSON.stringify({ tab: tabRef.current }));
          } catch {
            /* ignore */
          }
        };
        ws.onmessage = (ev) => {
          try {
            const payload = JSON.parse(ev.data) as {
              type?: string;
              status?: StatusResp;
              histogram?: HistogramData;
            };
            if (payload.status) applyTelemetryStatus(payload.status);
            if (payload.histogram) setHistData(payload.histogram);
          } catch {
            /* ignore malformed */
          }
        };
        ws.onerror = () => {
          setWsConnected(false);
        };
        ws.onclose = () => {
          setWsConnected(false);
          if (wsRef.current === ws) wsRef.current = null;
          if (!closed) {
            reconnectTimer = window.setTimeout(connect, 1800);
          }
        };
      } catch {
        setWsConnected(false);
        if (!closed) {
          reconnectTimer = window.setTimeout(connect, 2400);
        }
      }
    };
    connect();
    return () => {
      closed = true;
      if (reconnectTimer !== null) window.clearTimeout(reconnectTimer);
      const ws = wsRef.current;
      wsRef.current = null;
      if (ws) ws.close();
    };
  }, [applyTelemetryStatus, skipWs]);

  const fastPoll = Boolean(
    (status?.speaker?.playing && !status?.speaker?.paused) ||
    status?.lecture?.recording ||
    status?.timelapse?.active ||
    status?.video?.active,
  );
  // REST fallback polling ONLY active when WebSocket is disconnected
  useEffect(() => {
    if (wsConnected) return;
    const intervalMs = isStandalone ? (fastPoll ? 650 : 2200) : (fastPoll ? 380 : 1300);
    const id = setInterval(() => {
      void refreshStatus();
    }, intervalMs);
    return () => clearInterval(id);
  }, [refreshStatus, fastPoll, wsConnected, isStandalone]);

  useEffect(() => {
    const id = setInterval(() => {
      if (document.hidden || fastPoll) return;
      if (tabRef.current === "quran" && upgradingIdsRef.current.size === 0) return;
      void refreshPhotos();
    }, isStandalone ? 12000 : 6000);
    return () => clearInterval(id);
  }, [refreshPhotos, fastPoll, isStandalone]);

  // Histogram HTTP fallback ONLY when WebSocket is disconnected
  useEffect(() => {
    if (wsConnected || isStandalone || tab !== "camera" || (!status?.connected && !status?.demo)) return;
    let alive = true;
    const poll = () => {
      api
        .histogram()
        .then((h) => {
          if (alive) setHistData(h);
        })
        .catch(() => {});
    };
    poll();
    const id = setInterval(poll, 700);
    return () => {
      alive = false;
      clearInterval(id);
    };
  }, [wsConnected, tab, status?.connected, status?.demo]);

  const selectedPhoto = useMemo(
    () => photos.find((p) => p.id === selectedId) ?? photos[0] ?? null,
    [photos, selectedId],
  );

  useEffect(() => {
    if (audioRef.current) {
      audioRef.current.pause();
      audioRef.current = null;
    }
    if (selectedPhoto) {
      setDarkEdit({ ...DEFAULT_EDIT, ...selectedPhoto.edit });
      setPlayingLive(false);
      setShowOrig(false);
    }
  }, [selectedPhoto?.id]);

  useEffect(() => {
    if (tab !== "darkroom" && audioRef.current) {
      audioRef.current.pause();
      setPlayingLive(false);
    }
  }, [tab]);

  useEffect(() => {
    const cleanupHaptics = installGlobalIosHaptics();
    return () => {
      cleanupHaptics();
      if (audioRef.current) {
        audioRef.current.pause();
        audioRef.current = null;
      }
    };
  }, []);

  const applyPresetToEdit = (base: EditParams, presetKey: string): EditParams => {
    const p = status?.presets?.[presetKey];
    if (!p) return { ...base, preset: presetKey };
    return {
      ...base,
      preset: presetKey,
      exposure: p.exposure ?? base.exposure,
      contrast: p.contrast ?? base.contrast,
      highlights: p.highlights ?? base.highlights,
      shadows: p.shadows ?? base.shadows,
      warmth: p.warmth ?? base.warmth,
      saturation: p.saturation ?? base.saturation,
      vignette: p.vignette ?? base.vignette,
      grain: p.grain ?? base.grain,
      sharpness: p.sharpness ?? base.sharpness,
      undistort: p.undistort ?? base.undistort,
      ir_fix: p.ir_fix ?? base.ir_fix,
      date_stamp: p.date_stamp ?? base.date_stamp,
      frame_style: (p.frame_style as FrameStyle) ?? base.frame_style,
    };
  };

  const pushLiveEdit = async (next: EditParams) => {
    setLiveEdit(next);
    try {
      await api.setLiveEdit(next);
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Failed to update live grade");
    }
  };

  const handleCapture = async (mode: "photo" | "raw_yuv" | "burst_hdr" | "bracket_hdr" | "live_photo") => {
    setErrorMsg(null);
    if (timerSec > 0) {
      for (let t = timerSec; t > 0; t--) {
        setCountdown(t);
        await new Promise((r) => setTimeout(r, 1000));
      }
      setCountdown(null);
    }
    setBusyCapture(mode);
    try {
      const item = await api.capture(mode, liveEdit);
      triggerHaptic("success");
      await refreshPhotos();
      setSelectedId(item.id);
      const rtxSt = String(item.meta?.rtx_status ?? "");
      const rtxNote = rtxSt === "queued" || rtxSt === "running" || rtxSt === "upgrading" ? " · DnCNN GPU sharpening..." : "";
      flashToast(
        mode === "bracket_hdr"
          ? `Merged ${item.burst_count}-EV Mertens Bracket HDR (${item.width}×${item.height})${rtxNote}`
          : mode === "burst_hdr"
            ? `Merged ${item.burst_count}-frame Pixel HDR+ shot (${item.width}×${item.height})${rtxNote}`
            : mode === "raw_yuv"
              ? `Captured uncompressed YUV422 master (${item.width}×${item.height})${rtxNote}`
              : mode === "live_photo"
                ? `Saved Live Photo (${item.width}×${item.height})${item.has_audio ? " + Audio" : ""}${rtxNote}`
                : `Snapped ${item.width}×${item.height} Photo${rtxNote}`,
        true,
      );
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Capture failed");
    } finally {
      setCountdown(null);
      setBusyCapture(null);
    }
  };

  const handleSaveDarkroom = async () => {
    if (!selectedPhoto) return;
    setBusyApply(true);
    setErrorMsg(null);
    try {
      await api.editPhoto(selectedPhoto.id, darkEdit);
      triggerHaptic("success");
      await refreshPhotos();
      setImgVer((v) => v + 1);
      flashToast("Darkroom adjustments rendered from raw master.");
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Render failed");
    } finally {
      setBusyApply(false);
    }
  };

  const handleDelete = async (id: string) => {
    try {
      await api.deletePhoto(id);
      if (selectedId === id) setSelectedId(null);
      await refreshPhotos();
      flashToast("Photo deleted.");
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Delete failed");
    }
  };

  const startLivePlayback = useCallback(
    (on: boolean) => {
      if (!selectedPhoto?.has_live) return;
      setPlayingLive((prev) => {
        if (on && !prev) setLivePlaySeq((s) => s + 1);
        return on;
      });
      if (on && selectedPhoto.has_audio) {
        let a = audioRef.current;
        const srcUrl = api.fileUrl(selectedPhoto.id, "audio");
        if (!a || !a.src.includes(selectedPhoto.id)) {
          if (a) a.pause();
          a = new Audio(srcUrl);
          audioRef.current = a;
        }
        a.loop = true;
        a.currentTime = 0;
        a.play().catch(() => {});
      } else if (!on && audioRef.current) {
        audioRef.current.pause();
        audioRef.current.currentTime = 0;
      }
    },
    [selectedPhoto?.id, selectedPhoto?.has_live, selectedPhoto?.has_audio],
  );

  const sendHwCmd = async (cmd: string) => {
    try {
      await api.cmd(cmd);
      await refreshStatus();
    } catch {
      /* ignore when offline */
    }
  };

  const handleDarkCal = async (action: "capture" | "clear") => {
    setBusyCal(true);
    setErrorMsg(null);
    try {
      const res = await api.darkCal(action);
      await refreshStatus();
      flashToast(
        res.dark_cal.active
          ? `Dark-frame FPN mapped (${res.dark_cal.width}×${res.dark_cal.height}, ${res.dark_cal.hot_pixels} hot px).`
          : "Dark-frame calibration cleared.",
      );
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Dark calibration failed");
    } finally {
      setBusyCal(false);
    }
  };

  const connected = Boolean(status?.connected);
  const demo = Boolean(status?.demo);
  const streamActive = connected || demo;
  const presetsList = Object.entries(status?.presets ?? {});
  const music = useNovaMusicController({
    speaker: status?.speaker,
    streamActive,
    onRefreshStatus: async () => {
      await refreshStatus();
    },
    onError: setErrorMsg,
    onToast: flashToast,
  });

  const hifiPriority = status?.speaker?.hifi_priority ?? true;
  const toggleHifiPriority = useCallback(async () => {
    try {
      const next = !hifiPriority;
      await api.speakerHifi(next);
      await refreshStatus();
      flashToast(
        next
          ? "Hi-Fi USB Lock ON: camera stream auto-pauses during audio playback for zero stutter."
          : "Hi-Fi USB Lock OFF: camera + speaker share USB.",
      );
    } catch (e: unknown) {
      setErrorMsg(e instanceof Error ? e.message : "Hi-Fi toggle failed");
    }
  }, [hifiPriority, refreshStatus, flashToast]);

  const liveAudioEnabled = tab === "lecture" ? false : true;
  const fmpFloatingVisible = liveAudioEnabled && music.fmpView !== "docked" && !music.fmpHidden;

  return (
    <div className="relative min-h-screen flex flex-col">
      <NovaAmbientBackdrop theme={theme} auroraOn={auroraOn} />

      <div className="relative z-10 flex flex-col min-h-screen">
        <NovaHeader
          tab={tab}
          setTab={setTab}
          photosCount={photos.length}
          lecturesCount={lectures.length}
          status={status}
          connected={connected}
          demo={demo}
          onToggleDemo={async () => {
            await api.demo(!demo);
            await refreshStatus();
          }}
          onTogglePauseUsb={async () => {
            await api.releaseUsb(!status?.paused);
            await refreshStatus();
          }}
          theme={theme}
          setTheme={setTheme}
          auroraOn={auroraOn}
          setAuroraOn={setAuroraOn}
          ultraGlass={ultraGlass}
          setUltraGlass={setUltraGlass}
          vizMode={vizMode}
          setVizMode={setVizMode}
          volume={music.volume}
          onChangeVolume={music.changeVolume}
          irPwm={irPwm}
          onChangeIrPwm={(v) => {
            setIrPwm(v);
            void sendHwCmd(`IR ${v}`);
          }}
          hifiPriority={hifiPriority}
          onToggleHifi={() => void toggleHifiPriority()}
          lyricsEnabled={lyricsEnabled}
          onToggleLyrics={() => setLyricsEnabled((v) => !v)}
          onReinitCam={async () => {
            await sendHwCmd("REINIT");
            await refreshStatus();
          }}
          onRefreshAll={async () => {
            await Promise.all([refreshStatus(), refreshPhotos()]);
          }}
        />

        {/* Floating Apple Liquid Glass Notifications (Dynamic Island top pill on iPhone, bottom-right on Desktop) */}
        {(errorMsg || toastState) && (
          <div
            className={`nova-toast-stack pointer-events-none fixed left-1/2 -translate-x-1/2 md:left-auto md:translate-x-0 md:right-6 z-50 w-[min(92vw,390px)] space-y-2 ${
              fmpFloatingVisible ? "md:bottom-24" : "md:bottom-5"
            }`}
          >
            {errorMsg && (
              <div className="pointer-events-auto nova-island-toast flex items-center justify-between gap-3 rounded-2xl border border-rose-400/35 border-t-rose-300/45 bg-[#200d14]/82 px-3.5 py-2.5 text-xs sm:text-sm text-rose-100">
                <span className="flex items-center gap-2 min-w-0">
                  <AlertCircle size={15} className="text-rose-400 shrink-0" />
                  <span className="truncate">{errorMsg}</span>
                </span>
                <button
                  type="button"
                  onClick={() => setErrorMsg(null)}
                  className="shrink-0 text-[11px] font-semibold underline cursor-pointer text-rose-200 hover:text-white"
                >
                  Dismiss
                </button>
              </div>
            )}
            {toastState && (
              <div className="pointer-events-auto nova-island-toast flex items-center justify-between gap-2.5 rounded-2xl border border-white/20 border-t-white/40 bg-[#111522]/78 px-3.5 py-2.5 text-xs sm:text-sm text-white/95">
                <span className="flex items-center gap-2 min-w-0">
                  <span
                    className="flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-white/10 border border-white/20"
                    style={{ color: "var(--accent-2)" }}
                  >
                    <CheckCircle2 size={12} />
                  </span>
                  <span className="truncate leading-snug">{toastState.msg}</span>
                </span>
                <div className="flex items-center gap-2 shrink-0">
                  {toastState.darkroom && (
                    <button
                      type="button"
                      onClick={() => {
                        setTab("darkroom");
                        setToastState(null);
                      }}
                      className="rounded-full bg-white/14 border border-white/22 px-2.5 py-0.5 text-[11px] font-semibold text-white hover:bg-white/24 transition cursor-pointer whitespace-nowrap"
                    >
                      Darkroom →
                    </button>
                  )}
                  <button
                    type="button"
                    onClick={() => setToastState(null)}
                    className="text-xs font-medium text-white/55 hover:text-white cursor-pointer px-1"
                    aria-label="Close notification"
                  >
                    ✕
                  </button>
                </div>
              </div>
            )}
          </div>
        )}

        <main key={tab} className="ios-tab-stage mx-auto max-w-7xl w-full flex-1 px-3 sm:px-6 py-3 pb-32 md:pb-4 flex flex-col min-h-0">
          {tab === "camera" ? (
            <ViewfinderTab
              status={status}
              connected={connected}
              demo={demo}
              streamActive={streamActive}
              liveEdit={liveEdit}
              presetsList={presetsList}
              applyPresetToEdit={applyPresetToEdit}
              pushLiveEdit={pushLiveEdit}
              rawViewfinder={rawViewfinder}
              setRawViewfinder={setRawViewfinder}
              showGrid={showGrid}
              setShowGrid={setShowGrid}
              timerSec={timerSec}
              setTimerSec={setTimerSec}
              countdown={countdown}
              busyCapture={busyCapture}
              busyLecture={busyLecture}
              busyCal={busyCal}
              irPwm={irPwm}
              setIrPwm={setIrPwm}
              hmirror={hmirror}
              setHmirror={setHmirror}
              vflip={vflip}
              setVflip={setVflip}
              histData={histData}
              aspectOptions={ASPECT_OPTIONS}
              onCapture={handleCapture}
              onToggleLectureMic={toggleLectureMic}
              onSendHwCmd={sendHwCmd}
              onDarkCal={handleDarkCal}
              onRefreshStatus={async () => { await refreshStatus(); }}
              onRefreshPhotos={refreshPhotos}
              onOpenDarkroomPhoto={(pid) => {
                setSelectedId(pid);
                setTab("darkroom");
              }}
              onError={setErrorMsg}
              onToast={flashToast}
            />
          ) : tab === "darkroom" ? (
            <DarkroomTab
              photos={photos}
              selectedPhoto={selectedPhoto}
              setSelectedId={setSelectedId}
              imgVer={imgVer}
              livePlaySeq={livePlaySeq}
              darkEdit={darkEdit}
              setDarkEdit={setDarkEdit}
              presetsList={presetsList}
              applyPresetToEdit={applyPresetToEdit}
              aspectOptions={ASPECT_OPTIONS}
              playingLive={playingLive}
              startLivePlayback={startLivePlayback}
              showOrig={showOrig}
              setShowOrig={setShowOrig}
              compareSplit={compareSplit}
              setCompareSplit={setCompareSplit}
              splitPct={splitPct}
              setSplitPct={setSplitPct}
              busyApply={busyApply}
              onSaveDarkroom={handleSaveDarkroom}
              onDelete={handleDelete}
              onToast={flashToast}
            />
          ) : tab === "quran" ? (
            <QuranRadioTab
              status={status}
              streamActive={streamActive}
              music={music}
              onRefreshStatus={async () => { await refreshStatus(); }}
              onOpenNoorStage={() => {
                setKaraokeSkinHint("quran_noor");
                setKaraokeOpen(true);
              }}
              onError={setErrorMsg}
              onToast={flashToast}
            />
          ) : (
            <AudioTab
              status={status}
              streamActive={streamActive}
              lectures={lectures}
              lectureTitle={lectureTitle}
              setLectureTitle={setLectureTitle}
              busyLecture={busyLecture}
              onToggleLectureMic={toggleLectureMic}
              onRefreshPhotos={refreshPhotos}
              music={music}
              vizMode={vizMode}
              setVizMode={setVizMode}
              hifiPriority={hifiPriority}
              onToggleHifi={() => void toggleHifiPriority()}
              lyricsEnabled={lyricsEnabled}
              onToggleLyrics={() => setLyricsEnabled((v) => !v)}
              onOpenKaraoke={() => {
                setKaraokeSkinHint(null);
                setKaraokeOpen(true);
              }}
              onRefreshStatus={async () => { await refreshStatus(); }}
              onError={setErrorMsg}
              onToast={flashToast}
            />
          )}
        </main>
      </div>

      <NovaFmpCard
        music={music}
        speaker={status?.speaker}
        streamActive={streamActive}
        mode="floating"
        lyricsEnabled={lyricsEnabled}
        onToggleLyrics={() => setLyricsEnabled((v) => !v)}
        onOpenKaraoke={() => setKaraokeOpen(true)}
      />

      <NovaKaraokeStage
        open={karaokeOpen}
        onClose={() => {
          setKaraokeOpen(false);
          setKaraokeSkinHint(null);
        }}
        preferredSkin={karaokeSkinHint}
        music={music}
        speaker={status?.speaker}
        streamActive={streamActive}
        onToast={flashToast}
        onError={setErrorMsg}
      />

      {/* iOS 26 Liquid Glass Floating Bottom Tab Bar + Quick-Snap Orb (Bevel-style) */}
      <div className="nova-mobile-dock-shell md:hidden">
        <nav className="nova-mobile-dock" aria-label="Mobile Navigation">
          <button
            type="button"
            onClick={() => setTab("camera")}
            className={`ios-tab-btn ${tab === "camera" ? "active" : ""}`}
          >
            <Camera size={19} strokeWidth={2} />
            <span>Camera</span>
          </button>
          <button
            type="button"
            onClick={() => setTab("darkroom")}
            className={`ios-tab-btn ${tab === "darkroom" ? "active" : ""}`}
          >
            <Sliders size={19} strokeWidth={2} />
            <span>Darkroom</span>
            {photos.length > 0 && <span className="ios-tab-badge">{photos.length}</span>}
          </button>
          <button
            type="button"
            onClick={() => setTab("lecture")}
            className={`ios-tab-btn ${tab === "lecture" ? "active" : ""}`}
          >
            <Mic size={19} strokeWidth={2} />
            <span>Audio</span>
          </button>
          <button
            type="button"
            onClick={() => setTab("quran")}
            className={`ios-tab-btn ${tab === "quran" ? "active" : ""}`}
          >
            <BookOpen size={19} strokeWidth={2} />
            <span>Quran</span>
          </button>
        </nav>

        <button
          type="button"
          disabled={busyCapture !== null || !streamActive}
          onClick={() => {
            if (tab !== "camera") {
              setTab("camera");
            } else {
              void handleCapture("photo");
            }
          }}
          className="nova-mobile-orb disabled:opacity-40"
          title={tab === "camera" ? "Quick Snap 3.15 MP" : "Jump to Camera"}
          aria-label="Quick Snap"
        >
          <Camera size={22} strokeWidth={2.2} />
        </button>
      </div>
    </div>
  );
}
