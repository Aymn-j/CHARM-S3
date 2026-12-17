import { useEffect, useState } from "react";
import {
  AlertCircle,
  Bell,
  BellOff,
  Camera,
  Clock,
  Eye,
  Film,
  Flame,
  FlipHorizontal,
  FlipVertical,
  Focus,
  Grid3x3,
  HardDrive,
  Layers,
  Mic,
  MonitorPlay,
  Moon,
  Scan,
  ShieldCheck,
  SlidersHorizontal,
  Sparkles,
  Square,
  SunMedium,
  Trash2,
  Video,
  Volume2,
  VolumeX,
} from "lucide-react";
import { api } from "../lib/api";
import type { AspectRatio, EditParams, HistogramData, SentrySensitivity, SentryZone, StatusResp } from "../lib/types";
import { FilmDial } from "./FilmDial";
import { HistogramCard, NovaSlider, SegmentedVuMeter } from "./NovaWidgets";

interface ViewfinderTabProps {
  status: StatusResp | null;
  connected: boolean;
  demo: boolean;
  streamActive: boolean;
  liveEdit: EditParams;
  presetsList: [string, { label: string; desc: string }][];
  applyPresetToEdit: (base: EditParams, key: string) => EditParams;
  pushLiveEdit: (next: EditParams) => Promise<void>;
  rawViewfinder: boolean;
  setRawViewfinder: (v: boolean) => void;
  showGrid: boolean;
  setShowGrid: (v: boolean) => void;
  timerSec: 0 | 3 | 5;
  setTimerSec: (v: 0 | 3 | 5) => void;
  countdown: number | null;
  busyCapture: string | null;
  busyLecture: boolean;
  busyCal: boolean;
  irPwm: number;
  setIrPwm: (v: number) => void;
  hmirror: boolean;
  setHmirror: (v: boolean) => void;
  vflip: boolean;
  setVflip: (v: boolean) => void;
  histData: HistogramData | null;
  aspectOptions: { key: AspectRatio; label: string; ratio: number }[];
  onCapture: (mode: "photo" | "raw_yuv" | "burst_hdr" | "bracket_hdr" | "live_photo") => Promise<void>;
  onToggleLectureMic: () => Promise<void>;
  onSendHwCmd: (cmd: string) => Promise<void>;
  onDarkCal: (action: "capture" | "clear") => Promise<void>;
  onRefreshStatus: () => Promise<void>;
  onRefreshPhotos: () => Promise<void>;
  onOpenDarkroomPhoto: (pid: string) => void;
  onToggleDemo?: () => Promise<void>;
  latestPhotoId?: string | null;
  onError: (msg: string | null) => void;
  onToast: (msg: string, darkroom?: boolean) => void;
}

export function ViewfinderTab({
  status,
  connected,
  demo,
  streamActive,
  liveEdit,
  presetsList,
  applyPresetToEdit,
  pushLiveEdit,
  rawViewfinder,
  setRawViewfinder,
  showGrid,
  setShowGrid,
  timerSec,
  setTimerSec,
  countdown,
  busyCapture,
  busyLecture,
  busyCal,
  irPwm,
  setIrPwm,
  hmirror,
  setHmirror,
  vflip,
  setVflip,
  histData,
  aspectOptions,
  onCapture,
  onToggleLectureMic,
  onSendHwCmd,
  onDarkCal,
  onRefreshStatus,
  onRefreshPhotos,
  onOpenDarkroomPhoto,
  onToggleDemo,
  latestPhotoId,
  onError,
  onToast,
}: ViewfinderTabProps) {
  const [sentryPanelOpen, setSentryPanelOpen] = useState(false);
  const [mobileToolsOpen, setMobileToolsOpen] = useState(false);
  const [mobileCapMode, setMobileCapMode] = useState<"photo" | "live_photo" | "burst_hdr" | "bracket_hdr" | "video" | "timelapse">("photo");
  const [focusTap, setFocusTap] = useState<{ x: number; y: number; key: number } | null>(null);
  const [panelMode, setPanelMode] = useState<"optics" | "video" | "tactical">("optics");
  const [storageDetailOpen, setStorageDetailOpen] = useState(false);
  const [gainCeil, setGainCeil] = useState<8 | 16 | 32>(16);
  const [videoFps, setVideoFps] = useState<10 | 15 | 20>(15);
  const [videoQuality, setVideoQuality] = useState<"compact" | "balanced" | "high">("balanced");
  const [videoRes, setVideoRes] = useState<"qvga" | "vga">("vga");
  const [videoAudio, setVideoAudio] = useState<boolean>(true);
  const [lapseInterval, setLapseInterval] = useState<number>(4);
  const [lapseAudio, setLapseAudio] = useState<boolean>(true);
  const [busyLapse, setBusyLapse] = useState(false);
  const [busyVideo, setBusyVideo] = useState(false);
  const [tabHidden, setTabHidden] = useState(() => (typeof document !== "undefined" ? document.hidden : false));
  const [isMobileViewport, setIsMobileViewport] = useState(() =>
    typeof window !== "undefined" ? window.matchMedia("(max-width: 767px)").matches : false,
  );

  useEffect(() => {
    const onVis = () => setTabHidden(document.hidden);
    const mq = window.matchMedia("(max-width: 767px)");
    const onMq = () => setIsMobileViewport(mq.matches);
    document.addEventListener("visibilitychange", onVis);
    mq.addEventListener?.("change", onMq);
    return () => {
      document.removeEventListener("visibilitychange", onVis);
      mq.removeEventListener?.("change", onMq);
    };
  }, []);

  const sentry = status?.sentry;
  const timelapse = status?.timelapse;
  const video = status?.video;
  const hud = status?.hud;
  const storage = status?.storage;

  const baseKbps = videoQuality === "compact" ? 420 : videoQuality === "high" ? 1750 : 950;
  const resFactor = videoRes === "qvga" ? 0.42 : 1.0;
  const fpsFactor = 0.78 + 0.22 * (videoFps / 15);
  const audioKbps = videoAudio ? 64 : 0;
  const estTotalKbps = Math.round(baseKbps * resFactor * fpsFactor + audioKbps);
  const estMbPerMin = (estTotalKbps * 60) / 8192;
  const activeRecBytes = video?.active ? video.bytes ?? 0 : status?.lecture?.recording ? status.lecture.bytes ?? 0 : 0;

  const activateTacticalMode = async (mode: "normal" | "nvg_p43" | "wildlife_ir" | "flir_thermal") => {
    if (mode === "normal") {
      await pushLiveEdit(applyPresetToEdit(liveEdit, "pixel_hdr"));
      if (irPwm > 0) {
        setIrPwm(0);
        await onSendHwCmd("IR 0");
      }
      if (gainCeil !== 16) {
        setGainCeil(16);
        await onSendHwCmd("GAINCEIL 16");
      }
      onToast("Returned to Natural / Pixel HDR+ daytime optics.");
      return;
    }
    await pushLiveEdit(applyPresetToEdit(liveEdit, mode));
    if (mode === "nvg_p43" || mode === "wildlife_ir") {
      setIrPwm(255);
      setGainCeil(32);
      await onSendHwCmd("GAINCEIL 32");
      await onSendHwCmd("EXP 2");
      await onSendHwCmd("IR 255");
      onToast(
        mode === "nvg_p43"
          ? "Military NVG P43 armed (IR 100% + 32x low-light gain)."
          : "Wildlife White-IR armed (IR 100% + P45 contrast).",
      );
    } else {
      onToast("AI Thermal Ironbow active (simulated FLIR MSX + Sentry heat map).");
    }
  };

  const updateSentryCfg = async (patch: {
    enabled?: boolean;
    cooldown_s?: number;
    sensitivity?: SentrySensitivity;
    zone?: SentryZone;
    capture_mode?: "photo" | "live_photo";
    chime?: boolean;
    show_boxes?: boolean;
  }) => {
    await api.sentry({
      enabled: patch.enabled ?? Boolean(sentry?.enabled),
      cooldown_s: patch.cooldown_s ?? (sentry?.cooldown_s ?? 12),
      sensitivity: patch.sensitivity ?? (sentry?.sensitivity ?? "balanced"),
      zone: patch.zone ?? (sentry?.zone ?? "full"),
      capture_mode: patch.capture_mode ?? (sentry?.capture_mode ?? "photo"),
      chime: patch.chime ?? (sentry?.chime !== false),
      show_boxes: patch.show_boxes ?? (sentry?.show_boxes !== false),
    });
    await onRefreshStatus();
  };

  const toggleTimelapse = async () => {
    setBusyLapse(true);
    onError(null);
    try {
      if (timelapse?.active) {
        const res = await api.timelapseStop();
        await onRefreshPhotos();
        await onRefreshStatus();
        onToast(`Compiled ${res.item.burst_count}-frame Timelapse MP4${res.item.has_audio ? " + Audio" : ""}!`, true);
      } else {
        await api.timelapseStart(lapseInterval, 12, lapseAudio);
        await onRefreshStatus();
        onToast(`Timelapse started (1 frame every ${lapseInterval}s${lapseAudio ? " · Audio ON" : ""}).`);
      }
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Timelapse error");
    } finally {
      setBusyLapse(false);
    }
  };

  const toggleVideoRec = async () => {
    setBusyVideo(true);
    onError(null);
    try {
      if (video?.active) {
        const res = await api.videoStop();
        await onRefreshPhotos();
        await onRefreshStatus();
        if (!status?.standalone) {
          onOpenDarkroomPhoto(res.item.id);
        }
        onToast(
          status?.standalone
            ? `Saved ${String(res.item.meta?.duration_s ?? "")}s Video (${res.item.id}) to your phone!`
            : `Saved ${String(res.item.meta?.duration_s ?? "")}s MP4 Video${res.item.has_audio ? " + 16kHz Audio" : ""}!`,
          true,
        );
      } else {
        await api.videoStart({
          with_audio: videoAudio,
          target_fps: videoFps,
          quality: videoQuality,
          resolution: videoRes,
        });
        await onRefreshStatus();
        onToast(
          `Recording ${videoRes.toUpperCase()} ${videoFps} FPS ${videoQuality} Video${videoAudio ? " + 16kHz Audio" : ""} (~${estMbPerMin.toFixed(1)} MB/min).`,
        );
      }
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Video recording error");
    } finally {
      setBusyVideo(false);
    }
  };

  return (
    <div className="grid grid-cols-1 lg:grid-cols-12 gap-4 lg:h-[calc(100vh-92px)] lg:min-h-[600px] lg:max-h-[790px] items-stretch pb-16 lg:pb-0">
      {/* Left: Live Viewfinder & Pro Shutter Deck */}
      <div className="lg:col-span-7 flex flex-col gap-2 lg:h-full min-h-0">
        <div className="nova-panel flex-1 min-h-0 flex flex-col overflow-hidden">
          {/* Viewfinder HUD Top Toolbar */}
          <div className="shrink-0 flex items-center justify-between px-3 py-2 border-b border-white/10 bg-black/25 gap-2 overflow-x-auto no-scrollbar">
            <div className="flex items-center gap-2 text-xs font-semibold shrink-0">
              <span
                className="rounded-full px-2.5 py-0.5 uppercase tracking-wider text-[10px] font-mono font-bold text-[#0b0b0e] shrink-0"
                style={{ background: "var(--accent)" }}
              >
                {rawViewfinder ? "RAW" : status?.presets?.[liveEdit.preset]?.label ?? liveEdit.preset}
              </span>
              <span className="hidden sm:flex text-white/55 font-mono text-[11px] items-center gap-1.5">
                Preview {(status?.telemetry?.preview_res ?? "vga").toUpperCase()} → Hero{" "}
                <span
                  className={
                    status?.telemetry?.hero_res === "qxga" || status?.telemetry?.hero_res === "uxga" || !status?.telemetry?.hero_res
                      ? "font-bold text-emerald-300"
                      : "font-bold text-amber-300"
                  }
                >
                  {status?.telemetry?.hero_res === "qxga" ? "3MP QXGA" : (status?.telemetry?.hero_res ?? "qxga").toUpperCase()}
                </span>
                {connected && status?.telemetry?.hero_res && status.telemetry.hero_res !== "qxga" && (
                  <button
                    type="button"
                    onClick={() => void onSendHwCmd("CAPRES qxga")}
                    className="rounded-full bg-amber-500/20 border border-amber-400/40 text-amber-200 px-2 py-0.5 text-[10px] font-bold hover:bg-amber-500/35 cursor-pointer"
                  >
                    Switch 3MP
                  </button>
                )}
              </span>
            </div>

            <div className="flex items-center gap-1.5 flex-nowrap shrink-0">
              <button
                type="button"
                onClick={() => void pushLiveEdit({ ...liveEdit, rotate: ((liveEdit.rotate ?? 0) + 90) % 360 })}
                title="Rotate live viewfinder & captured photos by 90 degrees"
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${(liveEdit.rotate ?? 0) !== 0 ? "active" : ""}`}
              >
                {(liveEdit.rotate ?? 0) !== 0 ? `${liveEdit.rotate}°` : "Rotate"}
              </button>
              <button
                type="button"
                onClick={() => void pushLiveEdit({ ...liveEdit, focus_mode: !liveEdit.focus_mode })}
                title="Subject Focus Mode: YuNet locks onto faces/center subject + applies optical background depth bokeh"
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${liveEdit.focus_mode ? "active-emerald" : ""}`}
              >
                <Focus size={12} />
                {liveEdit.focus_mode ? "Focus ON" : "Focus"}
              </button>
              <button
                type="button"
                onClick={async () => {
                  await api.hud({ focus_peaking: !hud?.focus_peaking });
                  await onRefreshStatus();
                }}
                title="Focus Peaking: highlight razor-sharp in-focus edges live in cyan"
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${hud?.focus_peaking ? "active" : ""}`}
              >
                <Scan size={12} /> Peak
              </button>
              <button
                type="button"
                onClick={async () => {
                  await api.hud({ zebra: !hud?.zebra });
                  await onRefreshStatus();
                }}
                title="Zebra Exposure Warning: stripe over-exposed window highlights (>96% luma)"
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${hud?.zebra ? "active" : ""}`}
              >
                Zebra
              </button>
              <button
                type="button"
                onClick={() => setTimerSec(timerSec === 0 ? 3 : timerSec === 3 ? 5 : 0)}
                title="Anti-shake self-timer countdown before firing shutter"
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${timerSec > 0 ? "active" : ""}`}
              >
                <Clock size={12} />
                {timerSec > 0 ? `${timerSec}s` : "Timer"}
              </button>
              <button
                type="button"
                onClick={() => setShowGrid(!showGrid)}
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${showGrid ? "active" : ""}`}
              >
                <Grid3x3 size={12} /> Grid
              </button>
              <button
                type="button"
                onClick={() => setRawViewfinder(!rawViewfinder)}
                className={`nova-seg-btn px-2.5 h-7 text-[11px] ${rawViewfinder ? "active" : ""}`}
              >
                <Eye size={12} /> {rawViewfinder ? "Raw" : "Compare Raw"}
              </button>
            </div>
          </div>

          {/* Live Camera Viewport (Tap anywhere for Apple-style golden Focus Reticle) */}
          <div
            onClick={(e) => {
              if (!streamActive) return;
              const r = e.currentTarget.getBoundingClientRect();
              const x = ((e.clientX - r.left) / Math.max(1, r.width)) * 100;
              const y = ((e.clientY - r.top) / Math.max(1, r.height)) * 100;
              setFocusTap({ x, y, key: Date.now() });
            }}
            className="relative bg-[#030306] flex-1 min-h-[260px] sm:min-h-[250px] flex items-center justify-center overflow-hidden"
          >
            {focusTap && (
              <div
                key={focusTap.key}
                className="ios-focus-reticle pointer-events-none"
                style={{ left: `${focusTap.x}%`, top: `${focusTap.y}%` }}
                onAnimationEnd={() => setFocusTap(null)}
              />
            )}
            {status?.lecture?.recording ? (
              <div className="text-center px-6 py-12 space-y-3">
                <Mic size={44} className="mx-auto text-rose-500 animate-pulse" />
                <p className="text-sm font-bold text-white">Mic-Only Lecture Mode Active ({Math.floor(status.lecture.elapsed_s)}s)</p>
                <p className="text-xs text-white/55">
                  Camera stream &amp; LEDs paused to save power and stream clean 16 kHz PDM audio.
                </p>
                <div className="mx-auto w-64">
                  <SegmentedVuMeter
                    rmsPct={status.lecture.rms_pct}
                    peakPct={status.lecture.peak_pct ?? status.lecture.rms_pct}
                  />
                </div>
                <button
                  type="button"
                  disabled={busyLecture}
                  onClick={() => void onToggleLectureMic()}
                  className="nova-btn nova-btn-danger h-9 px-4 text-xs mx-auto"
                >
                  <Square size={13} /> Stop Recording &amp; Resume Camera
                </button>
              </div>
            ) : streamActive ? (
              (() => {
                const activeAspect = aspectOptions.find((a) => a.key === (liveEdit.aspect ?? "4:3")) ?? aspectOptions[0];
                const isWide = activeAspect.ratio > 4 / 3;
                return (
                  <div
                    style={{ aspectRatio: activeAspect.key.replace(":", " / ") }}
                    className={`relative ${isWide ? "w-full max-h-full" : "h-full max-w-full"} flex items-center justify-center overflow-hidden`}
                  >
                    {!tabHidden && (
                      <img
                        id="charm-live-img"
                        crossOrigin={status?.standalone ? "anonymous" : undefined}
                        src={api.streamUrl(
                          rawViewfinder,
                          isMobileViewport ? { w: 480, q: 74, fps: 14 } : { w: 640, q: 82, fps: 30 },
                        )}
                        alt="Live Camera Viewfinder"
                        className="w-full h-full object-contain select-none"
                      />
                    )}
                    {showGrid && (
                      <div className="pointer-events-none absolute inset-0 grid grid-cols-3 grid-rows-3 opacity-25">
                        <div className="border-r border-b border-white/60" />
                        <div className="border-r border-b border-white/60" />
                        <div className="border-b border-white/60" />
                        <div className="border-r border-b border-white/60" />
                        <div className="border-r border-b border-white/60" />
                        <div className="border-b border-white/60" />
                        <div className="border-r border-white/60" />
                        <div className="border-r border-white/60" />
                        <div />
                      </div>
                    )}
                    {liveEdit.focus_mode && histData?.focus_box && histData.focus_box.length === 4 && (
                      <div
                        style={{
                          left: `${histData.focus_box[0] * 100}%`,
                          top: `${histData.focus_box[1] * 100}%`,
                          width: `${histData.focus_box[2] * 100}%`,
                          height: `${histData.focus_box[3] * 100}%`,
                        }}
                        className="pointer-events-none absolute border-2 border-emerald-400 rounded-md shadow-[0_0_14px_rgba(52,211,153,0.65)] transition-all duration-200"
                      >
                        <span className="absolute -top-5 left-0 rounded bg-emerald-400 text-slate-950 px-1.5 py-0.5 text-[9px] font-mono font-bold tracking-tight whitespace-nowrap">
                          SUBJECT LOCK · BOKEH
                        </span>
                      </div>
                    )}
                    {sentry?.enabled && sentry?.show_boxes !== false && (
                      <>
                        {sentry.zone && sentry.zone !== "full" && sentry.zone_rect?.length === 4 && (
                          <div
                            style={{
                              left: `${sentry.zone_rect[0] * 100}%`,
                              top: `${sentry.zone_rect[1] * 100}%`,
                              width: `${sentry.zone_rect[2] * 100}%`,
                              height: `${sentry.zone_rect[3] * 100}%`,
                            }}
                            className="pointer-events-none absolute border border-dashed border-amber-300/65 bg-amber-400/[0.03]"
                          >
                            <span className="absolute top-1 left-1 rounded bg-black/75 px-1.5 py-0.5 text-[9px] font-mono uppercase text-amber-200">
                              ZONE: {sentry.zone}
                            </span>
                          </div>
                        )}
                        {(sentry.motion_boxes ?? []).map((b, idx) => (
                          <div
                            key={`m_${idx}`}
                            style={{ left: `${b[0] * 100}%`, top: `${b[1] * 100}%`, width: `${b[2] * 100}%`, height: `${b[3] * 100}%` }}
                            className="pointer-events-none absolute border border-amber-400/85 bg-amber-400/10 rounded transition-all duration-150"
                          >
                            <span className="absolute -top-4 left-0 rounded bg-amber-400 text-black px-1 text-[8px] font-mono font-bold">
                              MOTION
                            </span>
                          </div>
                        ))}
                        {(sentry.face_boxes ?? []).map((b, idx) => (
                          <div
                            key={`f_${idx}`}
                            style={{ left: `${b[0] * 100}%`, top: `${b[1] * 100}%`, width: `${b[2] * 100}%`, height: `${b[3] * 100}%` }}
                            className="pointer-events-none absolute border-2 border-emerald-400 rounded shadow-[0_0_12px_rgba(52,211,153,0.7)] transition-all duration-150"
                          >
                            <span className="absolute -top-4 left-0 rounded bg-emerald-400 text-slate-950 px-1 text-[8px] font-mono font-bold">
                              PERSON
                            </span>
                          </div>
                        ))}
                      </>
                    )}
                  </div>
                );
              })()
            ) : (
              <div className="text-center px-6 py-10 text-white/55 space-y-4">
                <div className="mx-auto flex h-16 w-16 items-center justify-center rounded-[22px] bg-white/[0.06] border border-white/15 shadow-[inset_0_1px_0_rgba(255,255,255,0.22)]">
                  <Camera size={30} className="text-white/65" strokeWidth={1.7} />
                </div>
                <div className="space-y-1">
                  <p className="text-[15px] font-semibold text-white/90 tracking-tight">
                    {status?.ios_native ? "Connect to CHARM-MAGPUCK" : status?.status_msg ?? "Camera not connected"}
                  </p>
                  <p className="text-xs text-white/45 max-w-[260px] mx-auto leading-relaxed">
                    {status?.ios_native
                      ? "Join your camera's Wi-Fi network in iOS Settings, or launch Demo Optics to test live filters."
                      : "Plug in your ESP32-S3 via USB-C or launch Live Demo Optics."}
                  </p>
                </div>
                {onToggleDemo && !status?.standalone && (
                  <button
                    type="button"
                    onClick={() => void onToggleDemo()}
                    className="nova-btn nova-btn-primary h-10 px-5 rounded-full text-xs mx-auto"
                  >
                    <Sparkles size={14} /> Launch Live Demo Optics
                  </button>
                )}
              </div>
            )}

            {connected && status?.telemetry?.cam_ready === false && (
              <div className="absolute inset-0 bg-black/85 backdrop-blur-md flex flex-col items-center justify-center gap-3 p-6 text-center">
                <AlertCircle size={32} className="text-amber-400" />
                <div className="text-sm font-semibold text-white">
                  Camera sensor did not initialize (err {status?.telemetry?.cam_err ?? "?"})
                </div>
                <button
                  type="button"
                  onClick={() => void onSendHwCmd("REINIT")}
                  className="nova-btn nova-btn-primary h-9 px-4 text-xs"
                >
                  Reinit Camera Sensor
                </button>
              </div>
            )}

            {countdown !== null && (
              <div className="absolute inset-0 bg-black/50 backdrop-blur-xs flex items-center justify-center">
                <span className="text-7xl font-black text-white drop-shadow-lg num animate-pulse">{countdown}</span>
              </div>
            )}

            {video?.active && (
              <div className="pointer-events-none absolute top-3 left-3 z-20 flex items-center gap-2 rounded-full bg-rose-600/90 border border-rose-300/50 px-3 py-1 text-[11px] font-mono font-bold text-white shadow-lg num">
                <span className="h-2 w-2 rounded-full bg-white animate-pulse" />
                <span>
                  REC {Math.floor((video.elapsed_s ?? 0) / 60)}:{String(Math.floor(video.elapsed_s ?? 0) % 60).padStart(2, "0")}
                </span>
                <span className="text-white/85">· {((video.bytes ?? 0) / (1024 * 1024)).toFixed(2)} MB</span>
                <span className="text-white/75">· {video.fps.toFixed(1)} FPS</span>
                <span className="text-emerald-200">· MIC {Math.round(video.rms_pct ?? 0)}%</span>
              </div>
            )}

            {streamActive && (
              <div className="pointer-events-none absolute bottom-3 left-3 right-3 flex items-center justify-between text-[11px] font-mono text-white/90 gap-2 flex-wrap">
                <span className="bg-black/65 border border-white/10 backdrop-blur-md px-2.5 py-0.5 rounded-full">
                  {status?.telemetry?.sensor ?? "OV3660"} · {liveEdit.aspect ?? "4:3"} · EV:
                  {(status?.telemetry?.exp ?? 0) > 0 ? `+${status?.telemetry?.exp}` : (status?.telemetry?.exp ?? 0)} · AEC:
                  {status?.telemetry?.aec_rows !== undefined && status.telemetry.aec_rows >= 0
                    ? `${status.telemetry.aec_rows}/${status.telemetry.vts_rows ?? "--"}`
                    : (status?.telemetry?.aec_val ?? "--")}
                  {" "}· AGC:{status?.telemetry?.agc_gain ?? "--"}
                  {liveEdit.focus_mode ? " · AF BOK" : ""}
                </span>
                <span className="bg-black/65 border border-white/10 backdrop-blur-md px-2.5 py-0.5 rounded-full num">
                  {irPwm > 0 ? `IR940:${Math.round((irPwm / 255) * 100)}% · ` : ""}
                  PSRAM {status?.telemetry?.psram_free_kb ?? "--"} KB
                </span>
              </div>
            )}

            {sentryPanelOpen && (
              <div className="absolute inset-x-2 sm:inset-x-3 bottom-2 sm:bottom-11 z-20 rounded-2xl border border-white/22 bg-[#0d111a]/95 backdrop-blur-2xl p-3 space-y-2.5 shadow-2xl max-h-[86%] overflow-y-auto">
                <div className="flex items-center justify-between gap-2 flex-wrap text-[11px] font-mono">
                  <span className="text-white/80 font-semibold">
                    SENTRY v2 · Faces: <b className="text-sky-300">{sentry?.faces ?? 0}</b> · Motion:{" "}
                    <b className="text-amber-300">{sentry?.motion_pct ?? 0}%</b>
                  </span>
                  <div className="flex items-center gap-1.5">
                    <button
                      type="button"
                      onClick={() => void updateSentryCfg({ chime: sentry?.chime === false })}
                      className={`nova-seg-btn px-2 h-6 text-[10px] rounded-full ${sentry?.chime !== false ? "active-emerald" : ""}`}
                    >
                      {sentry?.chime !== false ? <Bell size={11} /> : <BellOff size={11} />}
                      {sentry?.chime !== false ? "Chime ON" : "Muted"}
                    </button>
                    <button
                      type="button"
                      onClick={() => void updateSentryCfg({ show_boxes: sentry?.show_boxes === false })}
                      className={`nova-seg-btn px-2 h-6 text-[10px] rounded-full ${sentry?.show_boxes !== false ? "active" : ""}`}
                    >
                      AI Boxes
                    </button>
                    <button
                      type="button"
                      onClick={() => setSentryPanelOpen(false)}
                      className="nova-seg-btn px-2 h-6 text-[10px] rounded-full"
                    >
                      Done
                    </button>
                  </div>
                </div>

                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-2 text-[11px]">
                  <div>
                    <span className="nova-label mb-1">Zone ROI</span>
                    <div className="nova-seg-group grid grid-cols-4 gap-0.5">
                      {(["full", "left", "center", "right"] as SentryZone[]).map((z) => (
                        <button
                          key={z}
                          type="button"
                          onClick={() => void updateSentryCfg({ zone: z })}
                          className={`nova-seg-btn text-[10px] capitalize ${(sentry?.zone ?? "full") === z ? "active" : ""}`}
                        >
                          {z}
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <span className="nova-label mb-1">Sensitivity</span>
                    <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                      {(["low", "balanced", "high"] as SentrySensitivity[]).map((s) => (
                        <button
                          key={s}
                          type="button"
                          onClick={() => void updateSentryCfg({ sensitivity: s })}
                          className={`nova-seg-btn text-[10px] capitalize ${(sentry?.sensitivity ?? "balanced") === s ? "active" : ""}`}
                        >
                          {s === "balanced" ? "Med" : s}
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <span className="nova-label mb-1">On Entry</span>
                    <div className="nova-seg-group grid grid-cols-2 gap-0.5">
                      {[
                        ["photo", "3MP+Aud"],
                        ["live_photo", "Clip+Aud"],
                      ].map(([k, lbl]) => (
                        <button
                          key={k}
                          type="button"
                          onClick={() => void updateSentryCfg({ capture_mode: k as "photo" | "live_photo" })}
                          className={`nova-seg-btn text-[10px] ${(sentry?.capture_mode ?? "photo") === k ? "active" : ""}`}
                        >
                          {lbl}
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <span className="nova-label mb-1">Cooldown</span>
                    <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                      {[8, 12, 25].map((sec) => (
                        <button
                          key={sec}
                          type="button"
                          onClick={() => void updateSentryCfg({ cooldown_s: sec })}
                          className={`nova-seg-btn text-[10px] font-mono ${(sentry?.cooldown_s ?? 12) === sec ? "active" : ""}`}
                        >
                          {sec}s
                        </button>
                      ))}
                    </div>
                  </div>
                </div>

                <div className="pt-1 border-t border-white/10 flex items-center justify-between gap-2 flex-wrap">
                  <div className="flex items-center gap-1 flex-wrap text-[10px]">
                    <span className="font-mono text-white/45 mr-1">VISION:</span>
                    {(
                      [
                        ["normal", "Natural"],
                        ["nvg_p43", "NVG Green"],
                        ["wildlife_ir", "Wild IR"],
                        ["flir_thermal", "Thermal AI"],
                      ] as const
                    ).map(([vk, vlbl]) => {
                      const isCur = vk === "normal" ? !["nvg_p43", "wildlife_ir", "flir_thermal"].includes(liveEdit.preset) : liveEdit.preset === vk;
                      return (
                        <button
                          key={vk}
                          type="button"
                          onClick={() => void activateTacticalMode(vk)}
                          className={`nova-seg-btn px-2 h-6 text-[10px] rounded-full ${isCur ? "active" : ""}`}
                        >
                          {vlbl}
                        </button>
                      );
                    })}
                  </div>
                  {(sentry?.events?.length ?? 0) > 0 && (
                    <button
                      type="button"
                      onClick={async () => {
                        await api.sentryClear();
                        await onRefreshStatus();
                      }}
                      className="flex items-center gap-1 text-[10px] font-mono text-white/45 hover:text-rose-300 cursor-pointer"
                    >
                      <Trash2 size={10} /> Clear Log
                    </button>
                  )}
                </div>

                {(sentry?.events?.length ?? 0) > 0 && (
                  <div className="pt-1 border-t border-white/10 space-y-1.5">
                    <div className="text-[10px] font-mono text-white/50">
                      RECENT DETECTIONS (CLICK TO INSPECT)
                    </div>
                    <div className="flex gap-2 overflow-x-auto pb-1">
                      {(sentry?.events ?? []).slice(0, 6).map((ev) => (
                        <button
                          key={ev.photo_id}
                          type="button"
                          onClick={() => onOpenDarkroomPhoto(ev.photo_id)}
                          className="shrink-0 w-24 rounded-lg border border-white/15 bg-black/50 overflow-hidden hover:border-[var(--accent)] cursor-pointer text-left"
                        >
                          <img
                            src={api.fileUrl(ev.photo_id, "rendered")}
                            alt={ev.reason}
                            className="w-full h-14 object-cover"
                          />
                          <div className="px-1.5 py-1 text-[9px] font-mono text-white/75 truncate">{ev.reason}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                )}
              </div>
            )}
          </div>

          {streamActive && <div className="shrink-0"><HistogramCard data={histData} /></div>}

          {/* Mobile Native iPhone Camera Shutter Deck (Halide / Apple Camera Style) */}
          <div className="md:hidden shrink-0 px-3 pt-2.5 pb-3.5 bg-gradient-to-b from-black/30 to-black/55 border-t border-white/10 space-y-3">
            {/* Swipeable Apple Camera Mode Strip */}
            <div className="flex items-center gap-1.5 overflow-x-auto no-scrollbar px-1 py-0.5">
              {(
                [
                  ["photo", "PHOTO"],
                  ["live_photo", "LIVE"],
                  ["burst_hdr", "HDR+"],
                  ["bracket_hdr", "BRACKET"],
                  ["video", "VIDEO"],
                  ["timelapse", "LAPSE"],
                ] as const
              ).map(([mk, lbl]) => {
                const isActive =
                  (video?.active && mk === "video") ||
                  (timelapse?.active && mk === "timelapse") ||
                  (!video?.active && !timelapse?.active && mobileCapMode === mk);
                return (
                  <button
                    key={mk}
                    type="button"
                    disabled={Boolean(video?.active) || Boolean(timelapse?.active)}
                    onClick={() => setMobileCapMode(mk)}
                    className={`ios-mode-chip shrink-0 px-3 py-1 rounded-full text-[11px] font-bold tracking-wider transition ${
                      isActive
                        ? mk === "video" || mk === "timelapse"
                          ? "bg-rose-500/25 text-rose-200 border border-rose-400/50 shadow-[0_0_16px_rgba(244,63,94,0.28)]"
                          : "bg-white/18 text-white border border-white/30 shadow-[inset_0_1px_0_rgba(255,255,255,0.35)]"
                        : "text-white/50 border border-transparent"
                    }`}
                  >
                    {lbl}
                  </button>
                );
              })}
            </div>

            {/* Iconic 3-Column iPhone Shutter Row */}
            <div className="grid grid-cols-3 items-center px-2">
              {/* Left: Last Photo Thumbnail -> Darkroom */}
              <div className="flex justify-start">
                <button
                  type="button"
                  onClick={() => {
                    if (latestPhotoId) onOpenDarkroomPhoto(latestPhotoId);
                  }}
                  className="tg-touch-glass relative h-12 w-12 rounded-2xl overflow-hidden border border-white/22 bg-white/[0.06] flex items-center justify-center shadow-lg"
                  title="Open latest shot in Darkroom"
                >
                  {latestPhotoId ? (
                    <img
                      src={api.fileUrl(latestPhotoId, "thumb")}
                      alt="Latest shot"
                      className="w-full h-full object-cover"
                    />
                  ) : (
                    <Camera size={18} className="text-white/40" />
                  )}
                </button>
              </div>

              {/* Center: Concentric Apple / Telegram Morphing Shutter Ring */}
              <div className="flex justify-center">
                <button
                  type="button"
                  disabled={
                    busyCapture !== null ||
                    countdown !== null ||
                    busyVideo ||
                    busyLapse ||
                    (!streamActive && !video?.active && !timelapse?.active)
                  }
                  onClick={() => {
                    if (video?.active || mobileCapMode === "video") {
                      void toggleVideoRec();
                    } else if (timelapse?.active || mobileCapMode === "timelapse") {
                      void toggleTimelapse();
                    } else {
                      void onCapture(mobileCapMode);
                    }
                  }}
                  className={`tg-shutter-ring ${
                    video?.active || timelapse?.active
                      ? "is-recording"
                      : mobileCapMode === "video" || mobileCapMode === "timelapse"
                        ? "is-video-ready"
                        : ""
                  }`}
                  aria-label="Shutter"
                >
                  <span className="tg-shutter-core" />
                </button>
              </div>

              {/* Right: Sentry + Tools Drawer Toggle */}
              <div className="flex justify-end items-center gap-2">
                <button
                  type="button"
                  onClick={() => setMobileToolsOpen((v) => !v)}
                  className={`tg-touch-glass h-12 w-12 rounded-full border flex items-center justify-center transition ${
                    mobileToolsOpen || sentry?.enabled || status?.lecture?.recording
                      ? "bg-white/18 border-white/35 text-white shadow-[0_0_20px_rgba(96,184,255,0.28)]"
                      : "bg-white/[0.08] border-white/18 text-white/80"
                  }`}
                  title="Sentry, Mic Lecture & Camera Tools"
                >
                  <SlidersHorizontal size={19} />
                </button>
              </div>
            </div>

            {/* Expandable Inline iOS Spring Drawer for Sentry / Mic Lecture / Timelapse */}
            {mobileToolsOpen && (
              <div className="ios-tab-stage pt-2 border-t border-white/10 flex flex-wrap items-center justify-center gap-2">
                <button
                  type="button"
                  disabled={busyLecture || Boolean(video?.active)}
                  onClick={() => void onToggleLectureMic()}
                  className={`nova-seg-btn px-3 h-9 text-xs rounded-full ${status?.lecture?.recording ? "nova-btn-danger animate-pulse" : ""}`}
                >
                  <Mic size={13} />
                  {status?.lecture?.recording ? `Stop (${Math.floor(status.lecture.elapsed_s)}s)` : "Mic Lecture"}
                </button>
                <button
                  type="button"
                  onClick={async () => {
                    const next = !sentry?.enabled;
                    await updateSentryCfg({ enabled: next });
                    onToast(next ? "Person Sentry ARMED (Apple Vision face alerts active)." : "Person Sentry disarmed.");
                  }}
                  className={`nova-seg-btn px-3 h-9 text-xs rounded-full ${sentry?.enabled ? "nova-btn-danger" : ""}`}
                >
                  <ShieldCheck size={13} />
                  {sentry?.enabled ? `Sentry (${sentry.detections})` : "Person Sentry"}
                </button>
                <button
                  type="button"
                  onClick={() => setSentryPanelOpen((v) => !v)}
                  className={`nova-seg-btn px-3 h-9 text-xs rounded-full ${sentryPanelOpen ? "active" : ""}`}
                >
                  <SlidersHorizontal size={12} /> Guard Setup
                </button>
                <button
                  type="button"
                  disabled={!streamActive || busyCapture !== null}
                  onClick={() => void onCapture("raw_yuv")}
                  className="nova-seg-btn px-3 h-9 text-xs rounded-full"
                >
                  <MonitorPlay size={12} /> Raw YUV
                </button>
              </div>
            )}
          </div>

          {/* Desktop Primary Glass Shutter Controls */}
          <div className="hidden md:grid shrink-0 p-3 bg-black/25 border-t border-white/10 grid-cols-3 lg:grid-cols-6 gap-2">
            <button
              type="button"
              disabled={!streamActive || busyCapture !== null || countdown !== null || Boolean(video?.active)}
              onClick={() => void onCapture("photo")}
              className="nova-btn nova-btn-white h-10 text-xs rounded-xl"
            >
              <Camera size={14} />
              {countdown !== null ? `Wait ${countdown}s` : busyCapture === "photo" ? "Rendering..." : "Snap 3MP"}
            </button>
            <button
              type="button"
              disabled={!streamActive || busyCapture !== null || countdown !== null || Boolean(video?.active)}
              onClick={() => void onCapture("bracket_hdr")}
              title="True 3-Shot Exposure Bracket (-2 / 0 / +2 EV) Mertens Pyramid HDR Fusion for sunlit windows"
              className="nova-btn h-10 text-xs rounded-xl border border-violet-400/45 bg-violet-500/20 text-violet-100 hover:bg-violet-500/35"
            >
              <SunMedium size={14} />
              {busyCapture === "bracket_hdr" ? "Fusing..." : "Bracket"}
            </button>
            <button
              type="button"
              disabled={!streamActive || busyCapture !== null || countdown !== null || Boolean(video?.active)}
              onClick={() => void onCapture("raw_yuv")}
              title="Uncompressed YUV422 sensor frame (~3.8MB over USB, zero JPEG ringing)"
              className="nova-btn nova-btn-indigo h-10 text-xs rounded-xl"
            >
              <MonitorPlay size={14} />
              {busyCapture === "raw_yuv" ? "YUV..." : "Raw YUV"}
            </button>
            <button
              type="button"
              disabled={!streamActive || busyCapture !== null || countdown !== null || Boolean(video?.active)}
              onClick={() => void onCapture("burst_hdr")}
              className="nova-btn nova-btn-primary h-10 text-xs rounded-xl"
            >
              <Layers size={14} />
              {busyCapture === "burst_hdr" ? "Merging..." : "HDR+ 5×"}
            </button>
            <button
              type="button"
              disabled={!streamActive || busyCapture !== null || countdown !== null || Boolean(video?.active)}
              onClick={() => void onCapture("live_photo")}
              className="nova-btn nova-btn-amber h-10 text-xs rounded-xl"
            >
              <Sparkles size={14} />
              {busyCapture === "live_photo" ? "Saving..." : "Live Photo"}
            </button>
            <button
              type="button"
              disabled={busyVideo || (!streamActive && !video?.active) || busyCapture !== null || Boolean(status?.lecture?.recording)}
              onClick={() => void toggleVideoRec()}
              title={`Record ${videoRes.toUpperCase()} ${videoFps}fps H.264${videoAudio ? " + Audio" : ""} MP4 (~${estMbPerMin.toFixed(1)} MB/min)`}
              className={`nova-btn h-10 text-xs rounded-xl ${
                video?.active
                  ? "nova-btn-danger animate-pulse"
                  : "border border-rose-400/45 bg-rose-500/18 text-rose-100 hover:bg-rose-500/32"
              }`}
            >
              <Video size={14} />
              {video?.compiling
                ? "Encoding..."
                : video?.active
                  ? `Stop (${Math.floor(video.elapsed_s)}s)`
                  : `Rec Video`}
            </button>
          </div>

          {/* Desktop Stealth Lecture + Person Sentry v2 + Video Setup + Timelapse Strip */}
          <div className="hidden md:block shrink-0 px-3.5 py-2.5 bg-black/35 border-t border-white/10">
            <div className="flex items-center justify-between gap-2 flex-wrap">
              <div className="flex items-center gap-1.5 text-xs flex-wrap">
                <button
                  type="button"
                  disabled={busyLecture || Boolean(video?.active)}
                  onClick={() => void onToggleLectureMic()}
                  title="Toggle Mic-Only Mode (pauses camera & LEDs to record lectures as clean speech-enhanced 16kHz WAV)"
                  className={`nova-seg-btn px-2.5 h-8 text-xs rounded-full ${status?.lecture?.recording ? "active animate-pulse" : ""}`}
                >
                  <Mic size={13} />
                  {status?.lecture?.recording ? `Stop (${Math.floor(status.lecture.elapsed_s)}s)` : "Mic Lecture"}
                </button>
                <button
                  type="button"
                  onClick={async () => {
                    const next = !sentry?.enabled;
                    await updateSentryCfg({ enabled: next });
                    onToast(next ? "Person Sentry v2 ARMED (AI zone & face+audio capture active)." : "Person Sentry disarmed.");
                  }}
                  className={`nova-seg-btn px-2.5 h-8 text-xs rounded-full ${sentry?.enabled ? "nova-btn-danger" : ""}`}
                >
                  <ShieldCheck size={13} />
                  {sentry?.enabled ? `Sentry (${sentry.detections})` : "Person Sentry"}
                </button>
                <button
                  type="button"
                  onClick={() => setSentryPanelOpen((v) => !v)}
                  className={`nova-seg-btn px-2.5 h-8 text-[11px] rounded-full ${sentryPanelOpen ? "active" : ""}`}
                  title="Configure Detection Zone, Sensitivity, Chime & View Detections"
                >
                  <SlidersHorizontal size={12} /> Guard Setup
                </button>
                <button
                  type="button"
                  onClick={() => {
                    setSentryPanelOpen(false);
                    setPanelMode((m) => (m === "video" ? "optics" : "video"));
                  }}
                  className={`nova-seg-btn px-2.5 h-8 text-[11px] rounded-full ${panelMode === "video" ? "active" : ""}`}
                  title="Jump to Video Recorder FPS, H.264 Quality & Resolution inside Optics panel"
                >
                  <Video size={12} /> {videoRes.toUpperCase()}·{videoFps}p
                </button>
              </div>

              <div className="flex items-center gap-1.5 text-xs flex-wrap">
                <div className="nova-seg-group inline-flex items-center gap-0.5">
                  {[3, 5, 10].map((sec) => (
                    <button
                      key={sec}
                      type="button"
                      disabled={Boolean(timelapse?.active)}
                      onClick={() => setLapseInterval(sec)}
                      className={`nova-seg-btn px-2 text-[10px] font-mono ${lapseInterval === sec ? "active" : ""}`}
                    >
                      {sec}s
                    </button>
                  ))}
                </div>
                <button
                  type="button"
                  disabled={Boolean(timelapse?.active)}
                  onClick={() => setLapseAudio((a) => !a)}
                  title={lapseAudio ? "Timelapse captures ambient sound snippets" : "Timelapse video only (muted)"}
                  className={`nova-seg-btn px-2 h-8 text-[10.5px] font-mono rounded-full ${lapseAudio ? "active-emerald" : ""}`}
                >
                  {lapseAudio ? <Volume2 size={11} /> : <VolumeX size={11} />}
                </button>
                <button
                  type="button"
                  disabled={busyLapse || (!streamActive && !timelapse?.active)}
                  onClick={() => void toggleTimelapse()}
                  className={`nova-seg-btn px-3 h-8 text-xs rounded-full ${
                    timelapse?.active ? "nova-btn-danger animate-pulse" : ""
                  }`}
                >
                  <Film size={13} />
                  {timelapse?.compiling
                    ? "Compiling..."
                    : timelapse?.active
                      ? `Stop Lapse (${timelapse.frames_captured}f)`
                      : "Timelapse"}
                </button>
              </div>
            </div>
          </div>
        </div>

        <div className="hidden md:flex shrink-0 text-[10.5px] text-white/45 font-mono items-center justify-between px-1 gap-2 flex-wrap">
          <span>
            Hardware Shutter: Short-press <b className="text-white/75">BOOT</b> for Snap, Long-press (&gt;0.5s) for Live Photo.
          </span>
          <span>Host Offload · 0 Flash Writes</span>
        </div>
      </div>

      {/* Right Sidebar: Compact Rotary Film Dial & Aligned Optics Inspector */}
      <div className="lg:col-span-5 flex flex-col gap-3.5 lg:h-full min-h-0">
        {/* Retro Film & Computational Looks Dial */}
        <div className="nova-panel p-3.5 shrink-0">
          <FilmDial
            presetsList={presetsList}
            activeKey={liveEdit.preset}
            onSelect={(key) => void pushLiveEdit(applyPresetToEdit(liveEdit, key))}
            title="RETRO FILM LOOKS"
            badge="Live graded"
          />
        </div>

        {/* Optics, Framing, Video & Tactical Settings (matches left panel cleanly) */}
        <div className="nova-panel p-3.5 flex-1 min-h-0 flex flex-col overflow-hidden">
          <div className="shrink-0 flex items-center justify-between gap-2 pb-1.5 border-b border-white/[0.08]">
            <span className="nova-label mb-0">OPTICS, FRAMING &amp; SETTINGS</span>
            <div className="nova-seg-group inline-flex items-center gap-0.5 shrink-0">
              {(
                [
                  ["optics", "Optics"],
                  ["video", "Video"],
                  ["tactical", "Night·IR"],
                ] as const
              ).map(([k, lbl]) => (
                <button
                  key={k}
                  type="button"
                  onClick={() => setPanelMode(k)}
                  className={`nova-seg-btn px-2 h-6 text-[10px] font-mono ${panelMode === k ? "active" : ""}`}
                >
                  {lbl}
                </button>
              ))}
            </div>
          </div>

          <div className="flex-1 min-h-0 overflow-y-auto px-0.5 pt-0.5 pb-3 space-y-2 mt-2">
            {panelMode === "video" ? (
              <div className="space-y-3">
                <div className="flex items-center justify-between text-[11px] font-mono bg-white/[0.04] border border-white/10 rounded-xl px-2.5 py-2">
                  <span className="flex items-center gap-1.5 text-white/85 font-semibold">
                    <Video size={13} className="text-rose-400" />
                    {videoRes.toUpperCase()} · {videoFps} FPS · {videoQuality.toUpperCase()}
                  </span>
                  <span className="text-sky-300 font-bold">
                    ~{estMbPerMin.toFixed(1)} MB/min ({estTotalKbps} kbps)
                  </span>
                </div>

                <div className="grid grid-cols-2 gap-3">
                  <div>
                    <span className="nova-label mb-1">Frame Rate</span>
                    <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                      {([10, 15, 20] as const).map((f) => (
                        <button
                          key={f}
                          type="button"
                          disabled={Boolean(video?.active)}
                          onClick={() => setVideoFps(f)}
                          className={`nova-seg-btn text-[11px] font-mono ${videoFps === f ? "active" : ""}`}
                        >
                          {f}fps
                        </button>
                      ))}
                    </div>
                  </div>
                  <div>
                    <span className="nova-label mb-1">Capture Resolution</span>
                    <div className="nova-seg-group grid grid-cols-2 gap-0.5">
                      {(
                        [
                          ["qvga", "QVGA 240p"],
                          ["vga", "VGA 480p"],
                        ] as const
                      ).map(([k, lbl]) => (
                        <button
                          key={k}
                          type="button"
                          disabled={Boolean(video?.active)}
                          onClick={() => setVideoRes(k)}
                          className={`nova-seg-btn text-[11px] font-mono ${videoRes === k ? "active" : ""}`}
                        >
                          {lbl}
                        </button>
                      ))}
                    </div>
                  </div>
                </div>

                <div>
                  <span className="nova-label mb-1">H.264 Encoding Quality</span>
                  <div className="nova-seg-group grid grid-cols-3 gap-1">
                    {(
                      [
                        ["compact", "Compact (CRF 26)"],
                        ["balanced", "Balanced (CRF 20)"],
                        ["high", "High (CRF 16)"],
                      ] as const
                    ).map(([k, lbl]) => (
                      <button
                        key={k}
                        type="button"
                        disabled={Boolean(video?.active)}
                        onClick={() => setVideoQuality(k)}
                        className={`nova-seg-btn text-[10.5px] px-1.5 ${videoQuality === k ? "active" : ""}`}
                      >
                        {lbl}
                      </button>
                    ))}
                  </div>
                </div>

                <div className="grid grid-cols-2 gap-3">
                  <div>
                    <span className="nova-label mb-1">Audio Track</span>
                    <div className="nova-seg-group grid grid-cols-2 gap-0.5">
                      <button
                        type="button"
                        disabled={Boolean(video?.active)}
                        onClick={() => setVideoAudio(true)}
                        className={`nova-seg-btn text-[11px] ${videoAudio ? "active-emerald" : ""}`}
                      >
                        16kHz Mic
                      </button>
                      <button
                        type="button"
                        disabled={Boolean(video?.active)}
                        onClick={() => setVideoAudio(false)}
                        className={`nova-seg-btn text-[11px] ${!videoAudio ? "active" : ""}`}
                      >
                        Muted
                      </button>
                    </div>
                  </div>
                  <div>
                    <span className="nova-label mb-1">Timelapse Interval</span>
                    <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                      {[3, 5, 10].map((sec) => (
                        <button
                          key={sec}
                          type="button"
                          disabled={Boolean(timelapse?.active)}
                          onClick={() => setLapseInterval(sec)}
                          className={`nova-seg-btn text-[11px] font-mono ${lapseInterval === sec ? "active" : ""}`}
                        >
                          {sec}s
                        </button>
                      ))}
                    </div>
                  </div>
                </div>

                <p className="text-[10.5px] text-white/45 leading-relaxed">
                  All clips encode directly to H.264 MP4 + synced 16 kHz AAC on host disk with zero ESP32 flash wear.
                </p>
              </div>
            ) : panelMode === "tactical" ? (
              <div className="space-y-3">
                <div className="grid grid-cols-2 gap-2">
                  {[
                    { k: "normal" as const, title: "Daylight HDR+", sub: "True AWB + IR-Cut", icon: <SunMedium size={14} />, col: "border-sky-400/40 bg-sky-500/12 text-sky-200" },
                    { k: "nvg_p43" as const, title: "Military NVG P43", sub: "Green IR + 32x Gain", icon: <Moon size={14} />, col: "border-emerald-400/45 bg-emerald-500/15 text-emerald-200" },
                    { k: "wildlife_ir" as const, title: "Wildlife White-IR", sub: "P45 Trailcam Mono", icon: <Eye size={14} />, col: "border-slate-300/40 bg-slate-400/15 text-slate-100" },
                    { k: "flir_thermal" as const, title: "Thermal Ironbow AI", sub: "MSX + Person Heat", icon: <Flame size={14} />, col: "border-orange-400/45 bg-orange-500/15 text-orange-200" },
                  ].map((item) => {
                    const active =
                      item.k === "normal"
                        ? !["nvg_p43", "wildlife_ir", "flir_thermal"].includes(liveEdit.preset)
                        : liveEdit.preset === item.k;
                    return (
                      <button
                        key={item.k}
                        type="button"
                        onClick={() => void activateTacticalMode(item.k)}
                        className={`rounded-xl border p-2.5 text-left transition cursor-pointer ${
                          active
                            ? item.col
                            : "border-white/10 bg-white/[0.03] text-white/75 hover:bg-white/[0.07]"
                        }`}
                      >
                        <div className="flex items-center gap-1.5 text-xs font-bold">
                          {item.icon}
                          <span className="truncate">{item.title}</span>
                        </div>
                        <div className="text-[10px] font-mono opacity-65 mt-0.5">{item.sub}</div>
                      </button>
                    );
                  })}
                </div>

                <NovaSlider
                  compact
                  label="IR Fill Illumination (GPIO 47)"
                  value={irPwm}
                  min={0}
                  max={255}
                  onChange={(v) => {
                    setIrPwm(v);
                    void onSendHwCmd(`IR ${v}`);
                  }}
                />

                <div>
                  <span className="nova-label mb-1">Sensor Low-Light Gain Ceiling</span>
                  <div className="nova-seg-group grid grid-cols-3 gap-1">
                    {([8, 16, 32] as const).map((g) => (
                      <button
                        key={g}
                        type="button"
                        onClick={() => {
                          setGainCeil(g);
                          void onSendHwCmd(`GAINCEIL ${g}`);
                        }}
                        className={`nova-seg-btn text-[11px] font-mono ${gainCeil === g ? "active" : ""}`}
                      >
                        {g}x ISO
                      </button>
                    ))}
                  </div>
                </div>

                <div className="rounded-xl border border-amber-300/20 bg-amber-500/[0.06] px-2.5 py-2 text-[10px] text-amber-100/75 leading-relaxed">
                  <b>Optical Reality Note:</b> OV3660 sees ambient light + onboard IR LED (close range), while{" "}
                  <b>Thermal Ironbow AI</b> maps detected people/motion into FLIR MSX heat colors (true radiometric °C requires an external I2C MLX90640 sensor).
                </div>
              </div>
            ) : (
              <>
            <div className="grid grid-cols-12 gap-2 items-end">
              <div className="col-span-8">
                <span className="nova-label mb-1">Aspect Framing</span>
                <div className="nova-seg-group grid grid-cols-5 gap-0.5">
                  {aspectOptions.map((a) => (
                    <button
                      key={a.key}
                      type="button"
                      onClick={() => void pushLiveEdit({ ...liveEdit, aspect: a.key })}
                      className={`nova-seg-btn text-[10.5px] font-mono ${(liveEdit.aspect ?? "4:3") === a.key ? "active" : ""}`}
                    >
                      {a.key}
                    </button>
                  ))}
                </div>
              </div>
              <div className="col-span-4">
                <button
                  type="button"
                  onClick={() => void pushLiveEdit({ ...liveEdit, focus_mode: !liveEdit.focus_mode })}
                  title="Tracks face/subject and blurs background computationally"
                  className={`nova-seg-btn w-full h-[32px] px-2 text-[11px] ${liveEdit.focus_mode ? "active-emerald" : ""}`}
                >
                  <Focus size={12} />
                  {liveEdit.focus_mode ? "Focus ON" : "Subject Focus"}
                </button>
              </div>
            </div>

            <NovaSlider
              compact
              label="Live Brightness / Exposure Bias"
              value={liveEdit.exposure}
              min={-100}
              max={100}
              onChange={(v) => void pushLiveEdit({ ...liveEdit, exposure: v })}
            />

            <NovaSlider
              compact
              label="Fisheye Undistort (Wide Barrel Curve Fix)"
              value={liveEdit.undistort}
              min={0}
              max={100}
              unit="%"
              onChange={(v) => void pushLiveEdit({ ...liveEdit, undistort: v })}
            />

            <NovaSlider
              compact
              label="940 nm IR Night Vision Fill (GPIO 47)"
              value={irPwm}
              min={0}
              max={255}
              onChange={(v) => {
                setIrPwm(v);
                void onSendHwCmd(`IR ${v}`);
              }}
            />

          <div className="grid grid-cols-2 gap-3 pt-1">
            <div>
              <span className="nova-label">HW Exposure</span>
              <div className="nova-seg-group flex items-center gap-0.5">
                {[-2, -1, 0, 1, 2].map((v) => (
                  <button
                    key={v}
                    type="button"
                    onClick={() => void onSendHwCmd(`EXP ${v}`)}
                    className={`flex-1 nova-seg-btn text-[11px] font-mono ${(status?.telemetry?.exp ?? 0) === v ? "active" : ""}`}
                  >
                    {v > 0 ? `+${v}` : v}
                  </button>
                ))}
              </div>
            </div>
            <div>
              <span className="nova-label">Hero Capture Res</span>
              <div className="nova-seg-group flex items-center gap-0.5">
                {[
                  ["vga", "VGA"],
                  ["hd", "HD"],
                  ["uxga", "2MP"],
                  ["qxga", "3MP"],
                ].map(([k, lbl]) => (
                  <button
                    key={k}
                    type="button"
                    onClick={() => void onSendHwCmd(`CAPRES ${k}`)}
                    className={`flex-1 nova-seg-btn text-[11px] font-mono ${(status?.telemetry?.hero_res ?? "qxga") === k ? "active" : ""}`}
                  >
                    {lbl}
                  </button>
                ))}
              </div>
            </div>
          </div>

          <div className="grid grid-cols-2 gap-3 pt-1">
            <div>
              <span className="nova-label">Shutter (50Hz Anti-Band)</span>
              <div className="nova-seg-group flex items-center gap-0.5">
                {[
                  ["0 0", "Auto"],
                  ["80 16", "80ms"],
                  ["120 22", "120ms"],
                ].map(([arg, lbl]) => {
                  const msVal = Number(arg.split(" ")[0]);
                  const active = msVal === 0 ? !(status?.telemetry?.manual_exp) : (status?.telemetry?.manual_exp ?? 0) === msVal;
                  return (
                    <button
                      key={lbl}
                      type="button"
                      onClick={() => void onSendHwCmd(`MANUALEXP_MS ${arg}`)}
                      className={`flex-1 nova-seg-btn text-[11px] font-mono ${active ? "active" : ""}`}
                    >
                      {lbl}
                    </button>
                  );
                })}
              </div>
            </div>
            <div>
              <span className="nova-label">Dark-Frame FPN Cal</span>
              <div className="flex items-center gap-1">
                <button
                  type="button"
                  disabled={busyCal || (!connected && !demo)}
                  onClick={() => void onDarkCal("capture")}
                  title="Cover lens with thumb/cap and click to map hot pixels & sensor floor"
                  className={`flex-1 nova-seg-btn h-7 text-[11px] ${status?.dark_cal?.active ? "active-emerald" : ""}`}
                >
                  {busyCal ? "Mapping..." : status?.dark_cal?.active ? `Calibrated (${status.dark_cal.hot_pixels} px)` : "Map Dark Frame"}
                </button>
                {status?.dark_cal?.active && (
                  <button
                    type="button"
                    onClick={() => void onDarkCal("clear")}
                    className="nova-seg-btn h-7 px-2 text-[11px] text-rose-300"
                  >
                    Clear
                  </button>
                )}
              </div>
            </div>
          </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <span className="nova-label">Live Viewfinder Stream</span>
                <div className="nova-seg-group grid grid-cols-2 gap-0.5">
                  {[
                    ["qvga", "Fast QVGA"],
                    ["vga", "Sharp VGA"],
                  ].map(([k, lbl]) => (
                    <button
                      key={k}
                      type="button"
                      onClick={() => void onSendHwCmd(`PREVIEW ${k}`)}
                      className={`nova-seg-btn text-[11px] font-mono ${(status?.telemetry?.preview_res ?? "vga") === k ? "active" : ""}`}
                    >
                      {lbl}
                    </button>
                  ))}
                </div>
              </div>
              <div>
                <span className="nova-label">Capture AI Quality</span>
                <div className="nova-seg-group grid grid-cols-2 gap-0.5">
                  {[
                    ["fast", "Fast (~1.5s)"],
                    ["balanced", "DnCNN AI"],
                  ].map(([q, lbl]) => {
                    const curQ = liveEdit.ai_quality ?? (liveEdit.rtx_ai === false ? "fast" : "balanced");
                    return (
                      <button
                        key={q}
                        type="button"
                        onClick={() =>
                          void pushLiveEdit({
                            ...liveEdit,
                            ai_quality: q as "fast" | "balanced",
                            rtx_ai: q !== "fast",
                            super_res: false,
                          })
                        }
                        className={`nova-seg-btn text-[11px] font-mono ${curQ === q ? "active" : ""}`}
                      >
                        {lbl}
                      </button>
                    );
                  })}
                </div>
              </div>
            </div>

          <div className="grid grid-cols-5 gap-1 pt-1 pb-1">
            <button
              type="button"
              onClick={() => void pushLiveEdit({ ...liveEdit, ir_fix: !liveEdit.ir_fix })}
              title="IR940 Color Fix"
              className={`nova-seg-btn px-1 h-7 text-[10px] whitespace-nowrap truncate ${liveEdit.ir_fix ? "active-emerald" : ""}`}
            >
              <SunMedium size={11} className="shrink-0" /> IR940
            </button>
            <button
              type="button"
              onClick={() => void pushLiveEdit({ ...liveEdit, date_stamp: !liveEdit.date_stamp })}
              title="'26 Date Stamp"
              className={`nova-seg-btn px-1 h-7 text-[10px] whitespace-nowrap truncate ${liveEdit.date_stamp ? "active" : ""}`}
            >
              &apos;26 Stamp
            </button>
            <button
              type="button"
              onClick={() => {
                const nv = !hmirror;
                setHmirror(nv);
                void onSendHwCmd(`HMIRROR ${nv ? 1 : 0}`);
              }}
              className={`nova-seg-btn px-1 h-7 text-[10px] whitespace-nowrap truncate ${hmirror ? "active" : ""}`}
            >
              <FlipHorizontal size={11} className="shrink-0" /> Mirror
            </button>
            <button
              type="button"
              onClick={() => {
                const nv = !vflip;
                setVflip(nv);
                void onSendHwCmd(`VFLIP ${nv ? 1 : 0}`);
              }}
              className={`nova-seg-btn px-1 h-7 text-[10px] whitespace-nowrap truncate ${vflip ? "active" : ""}`}
            >
              <FlipVertical size={11} className="shrink-0" /> Flip
            </button>
            <button
              type="button"
              onClick={() => void onSendHwCmd(`CHIME ${status?.telemetry?.chime === false ? 1 : 0}`)}
              title={status?.telemetry?.chime === false ? "Unmute Shutter Click" : "Mute Shutter Click"}
              className="nova-seg-btn px-1 h-7 text-[10px] whitespace-nowrap truncate"
            >
              {status?.telemetry?.chime === false ? (
                <>
                  <VolumeX size={11} className="shrink-0" /> Muted
                </>
              ) : (
                <>
                  <Volume2 size={11} className="shrink-0" /> Click
                </>
              )}
            </button>
          </div>
              </>
            )}
          </div>

          {/* Non-intrusive Real-Time Workspace & Recording Storage Bar */}
          {(() => {
            const capMb = storage?.captures_mb ?? 0;
            const lecMb = storage?.lectures_mb ?? 0;
            const musMb = storage?.music_mb ?? 0;
            const liveMb = activeRecBytes / (1024 * 1024);
            const totMb = (storage?.total_used_mb ?? 0) + liveMb;
            const freeGb = storage?.disk_free_gb ?? 0;
            const denom = Math.max(totMb, 1);
            const isRecordingNow = Boolean(video?.active || status?.lecture?.recording);
            return (
              <div className="shrink-0 pt-2 mt-2 border-t border-white/[0.08] space-y-1.5">
                <button
                  type="button"
                  onClick={() => setStorageDetailOpen((o) => !o)}
                  title="Click for media storage breakdown"
                  className="w-full flex items-center justify-between gap-2 text-[10px] font-mono text-white/65 hover:text-white cursor-pointer num"
                >
                  <span className="flex items-center gap-1.5 truncate">
                    <HardDrive size={11} className={isRecordingNow ? "text-rose-400 animate-pulse" : "text-sky-300"} />
                    {isRecordingNow ? (
                      <span className="text-rose-300 font-bold">
                        LIVE +{liveMb.toFixed(2)} MB ({totMb.toFixed(1)} MB total)
                      </span>
                    ) : (
                      <span>USED {totMb.toFixed(1)} MB · {video?.active ? "REC" : `~${estMbPerMin.toFixed(1)} MB/m vid`}</span>
                    )}
                  </span>
                  <span className="text-white/50 shrink-0">{freeGb.toFixed(1)} GB free</span>
                </button>
                <div className="h-1.5 w-full rounded-full bg-white/[0.08] overflow-hidden flex">
                  <div style={{ width: `${(capMb / denom) * 100}%` }} className="bg-sky-400/85 h-full transition-all duration-300" />
                  <div style={{ width: `${(lecMb / denom) * 100}%` }} className="bg-amber-400/85 h-full transition-all duration-300" />
                  <div style={{ width: `${(musMb / denom) * 100}%` }} className="bg-violet-400/85 h-full transition-all duration-300" />
                  {liveMb > 0 && (
                    <div style={{ width: `${(liveMb / denom) * 100}%` }} className="bg-rose-400 h-full animate-pulse" />
                  )}
                </div>
                {storageDetailOpen && (
                  <div className="flex flex-wrap items-center justify-between gap-2 text-[9.5px] font-mono text-white/50 pt-0.5 num">
                    <span className="flex items-center gap-1"><span className="w-1.5 h-1.5 rounded-full bg-sky-400" />Media {capMb.toFixed(1)} MB</span>
                    <span className="flex items-center gap-1"><span className="w-1.5 h-1.5 rounded-full bg-amber-400" />Lectures {lecMb.toFixed(1)} MB</span>
                    <span className="flex items-center gap-1"><span className="w-1.5 h-1.5 rounded-full bg-violet-400" />Music {musMb.toFixed(1)} MB</span>
                  </div>
                )}
              </div>
            );
          })()}
        </div>
      </div>
    </div>
  );
}
