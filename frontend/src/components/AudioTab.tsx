import { useEffect, useRef, useState } from "react";
import { Check, Cpu, Download, Laptop, Mic, Pause, Pencil, PhoneCall, Play, Square, Trash2, Volume2, VolumeX, X } from "lucide-react";

function fmtSec(sec: number): string {
  const s = Math.max(0, Math.floor(sec || 0));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

function LectureGlassPlayer({
  src,
  title,
  durationHint,
  outTarget,
  streamActive,
  espPlayingThis,
  espElapsed,
  espDuration,
  onPlayEsp,
  onToggleEspPause,
}: {
  src: string;
  title: string;
  durationHint: number;
  outTarget: "device" | "esp";
  streamActive: boolean;
  espPlayingThis: boolean;
  espElapsed: number;
  espDuration: number;
  onPlayEsp: () => Promise<void>;
  onToggleEspPause: () => Promise<void>;
}) {
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const [playing, setPlaying] = useState(false);
  const [muted, setMuted] = useState(false);
  const [cur, setCur] = useState(0);
  const [dur, setDur] = useState(durationHint || 0);
  const [dragging, setDragging] = useState(false);
  const [smoothEspCur, setSmoothEspCur] = useState(0);
  const espSnapRef = useRef<{ base: number; ts: number }>({ base: 0, ts: performance.now() });

  useEffect(() => {
    setDur(durationHint || 0);
  }, [durationHint]);

  useEffect(() => {
    if (!espPlayingThis) {
      setSmoothEspCur(0);
      return;
    }
    espSnapRef.current = { base: espElapsed, ts: performance.now() };
    setSmoothEspCur(espElapsed);
  }, [espPlayingThis, espElapsed]);

  useEffect(() => {
    if (!espPlayingThis) return;
    const id = window.setInterval(() => {
      const snap = espSnapRef.current;
      const dt = Math.max(0, (performance.now() - snap.ts) / 1000);
      const maxD = espDuration > 0 ? espDuration : dur;
      const next = snap.base + dt;
      setSmoothEspCur(maxD > 0 ? Math.min(maxD, next) : next);
    }, 100);
    return () => window.clearInterval(id);
  }, [espPlayingThis, espDuration, dur]);

  useEffect(() => {
    if (outTarget === "esp" && playing && audioRef.current) {
      audioRef.current.pause();
    }
  }, [outTarget, playing]);

  const isActivePlaying = outTarget === "esp" ? espPlayingThis : playing;
  const shownCur = outTarget === "esp" && espPlayingThis ? smoothEspCur : cur;
  const shownDur = outTarget === "esp" && espPlayingThis && espDuration > 0 ? espDuration : dur;

  const togglePlay = () => {
    if (outTarget === "esp") {
      if (espPlayingThis) {
        void onToggleEspPause();
      } else {
        void onPlayEsp();
      }
      return;
    }
    const a = audioRef.current;
    if (!a) return;
    if (playing) {
      a.pause();
    } else {
      a.play().catch(() => {});
    }
  };

  const toggleMute = () => {
    const a = audioRef.current;
    if (!a) return;
    a.muted = !muted;
    setMuted(!muted);
  };

  const pct = shownDur > 0 ? Math.max(0, Math.min(100, (shownCur / shownDur) * 100)) : 0;
  const thumbX = `calc(${pct}% + ${(0.5 - pct / 100) * 24}px)`;

  return (
    <div className="rounded-xl bg-white/[0.045] border border-white/12 px-2.5 py-2 flex items-center gap-2 shadow-inner">
      <audio
        ref={audioRef}
        preload="metadata"
        src={src}
        onPlay={() => setPlaying(true)}
        onPause={() => setPlaying(false)}
        onEnded={() => {
          setPlaying(false);
          setCur(0);
        }}
        onLoadedMetadata={(e) => {
          const d = e.currentTarget.duration;
          if (Number.isFinite(d) && d > 0) setDur(d);
        }}
        onTimeUpdate={(e) => {
          if (!dragging) setCur(e.currentTarget.currentTime);
        }}
      />
      <button
        type="button"
        disabled={outTarget === "esp" && !streamActive}
        onClick={togglePlay}
        className={`flex h-7 w-7 shrink-0 items-center justify-center rounded-full border transition cursor-pointer disabled:opacity-35 disabled:cursor-not-allowed ${
          isActivePlaying
            ? "bg-white text-slate-950 border-white shadow-[0_0_12px_rgba(255,255,255,0.4)]"
            : "bg-white/12 border-white/20 text-white hover:bg-white/22"
        }`}
        title={
          outTarget === "esp"
            ? streamActive
              ? `Stream "${title}" onto ESP32 speaker`
              : "Connect ESP32 over USB-C to play on ESP Speaker"
            : playing
              ? "Pause on this device"
              : "Play on Laptop / Phone"
        }
      >
        {isActivePlaying ? <Pause size={12} fill="currentColor" /> : <Play size={12} fill="currentColor" style={{ marginLeft: 1 }} />}
      </button>

      <div className={`nova-range-wrap nova-range-wrap--compact flex-1 ${dragging ? "is-dragging" : ""}`}>
        <div className="nova-range-track">
          <div className="nova-range-fill" style={{ width: thumbX }} />
        </div>
        <input
          type="range"
          min={0}
          max={Math.max(1, shownDur)}
          step={0.05}
          disabled={outTarget === "esp"}
          value={shownCur}
          onPointerDown={() => setDragging(true)}
          onPointerUp={() => setDragging(false)}
          onPointerCancel={() => setDragging(false)}
          onChange={(e) => {
            const val = Number(e.target.value);
            setCur(val);
            if (audioRef.current) audioRef.current.currentTime = val;
          }}
          className="nova-range-input"
          aria-label="Lecture playback progress"
        />
        <div className="nova-range-thumb" style={{ left: thumbX }} aria-hidden="true" />
      </div>

      <span className="text-[10px] font-mono text-white/75 tabular-nums shrink-0 min-w-[54px] text-right">
        {fmtSec(shownCur)}/{fmtSec(shownDur)}
      </span>

      {outTarget === "esp" ? (
        <span className="rounded-full bg-sky-400/15 border border-sky-300/35 px-1.5 py-0.5 text-[9px] font-mono font-bold text-sky-200 shrink-0">
          ESP
        </span>
      ) : (
        <button
          type="button"
          onClick={toggleMute}
          className="flex h-6 w-6 shrink-0 items-center justify-center rounded-full text-white/55 hover:text-white hover:bg-white/10 transition cursor-pointer"
          title={muted ? "Unmute" : "Mute"}
        >
          {muted ? <VolumeX size={12} /> : <Volume2 size={12} />}
        </button>
      )}
    </div>
  );
}
import type { NovaMusicController } from "../hooks/useNovaMusicController";
import { api } from "../lib/api";
import type { LectureItem, StatusResp } from "../lib/types";
import type { VizMode } from "./NovaControlCenter";
import { NovaFmpCard } from "./NovaFmpCard";
import { NovaMusicPanel } from "./NovaMusicPanel";
import { SegmentedVuMeter } from "./NovaWidgets";

interface AudioTabProps {
  status: StatusResp | null;
  streamActive: boolean;
  lectures: LectureItem[];
  lectureTitle: string;
  setLectureTitle: (v: string) => void;
  busyLecture: boolean;
  onToggleLectureMic: () => Promise<void>;
  onRefreshPhotos: () => Promise<void>;
  onRefreshStatus: () => Promise<void>;
  music: NovaMusicController;
  vizMode: VizMode;
  setVizMode: (m: VizMode) => void;
  hifiPriority: boolean;
  onToggleHifi: () => void;
  lyricsEnabled: boolean;
  onToggleLyrics: () => void;
  onOpenKaraoke: () => void;
  onOpenIntercom?: () => void;
  onError: (msg: string | null) => void;
  onToast: (msg: string) => void;
}

export function AudioTab({
  status,
  streamActive,
  lectures,
  lectureTitle,
  setLectureTitle,
  busyLecture,
  onToggleLectureMic,
  onRefreshPhotos,
  onRefreshStatus,
  music,
  vizMode,
  setVizMode,
  hifiPriority,
  onToggleHifi,
  lyricsEnabled,
  onToggleLyrics,
  onOpenKaraoke,
  onOpenIntercom,
  onError,
  onToast,
}: AudioTabProps) {
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editTitle, setEditTitle] = useState("");
  const [savingId, setSavingId] = useState<string | null>(null);
  const [lectureOut, setLectureOut] = useState<"device" | "esp">("device");
  const [activeEspLecId, setActiveEspLecId] = useState<string | null>(null);
  const [mobileAudioTab, setMobileAudioTab] = useState<"music" | "voice">("music");
  const [switchingOut, setSwitchingOut] = useState(false);

  const curOutput: "iphone" | "esp" = status?.speaker?.output_target === "esp" ? "esp" : "iphone";
  useEffect(() => {
    if (status?.ios_native) {
      setLectureOut(curOutput === "esp" ? "esp" : "device");
    }
  }, [curOutput, status?.ios_native]);

  const handleSwitchOutput = async (next: "iphone" | "esp") => {
    if (next === "esp" && !status?.connected) {
      onError("Connect to CHARM-MAGPUCK Wi-Fi to play on the ESP32 speaker.");
      return;
    }
    setSwitchingOut(true);
    try {
      await api.speakerOutput(next);
      await onRefreshStatus();
      onToast(next === "esp" ? "Audio routed to ESP32 hardware speaker." : "Audio routed to iPhone speaker.");
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Could not switch speaker output");
    } finally {
      setSwitchingOut(false);
    }
  };

  const commitRename = async (id: string) => {
    const clean = editTitle.trim();
    if (!clean) {
      setEditingId(null);
      return;
    }
    setSavingId(id);
    try {
      await api.lectureRename(id, clean);
      await onRefreshPhotos();
      onToast(`Renamed lecture to "${clean}".`);
      setEditingId(null);
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Rename failed");
    } finally {
      setSavingId(null);
    }
  };

  return (
    <div className="flex flex-col gap-3 flex-1 min-h-0">
      {/* Clean Mobile Apple Sliding Liquid Glass Controls: Music | Voice Notes + Speaker Output */}
      <div className="md:hidden space-y-2.5 shrink-0">
        <div className="ios26-sliding-seg grid-cols-2 w-full p-1">
          <span
            className="ios26-sliding-thumb"
            style={{
              width: "calc(50% - 4px)",
              transform: `translate3d(${mobileAudioTab === "music" ? "0%" : "100%"}, 0, 0)`,
            }}
            aria-hidden="true"
          />
          <button
            type="button"
            onClick={() => setMobileAudioTab("music")}
            className={`relative z-[2] h-9 rounded-full text-xs font-semibold transition-colors duration-200 cursor-pointer ${
              mobileAudioTab === "music" ? "text-white" : "text-white/60"
            }`}
          >
            Music
          </button>
          <button
            type="button"
            onClick={() => setMobileAudioTab("voice")}
            className={`relative z-[2] h-9 rounded-full text-xs font-semibold transition-colors duration-200 cursor-pointer ${
              mobileAudioTab === "voice" ? "text-white" : "text-white/60"
            }`}
          >
            Voice Notes {lectures.length > 0 ? `(${lectures.length})` : ""}
          </button>
        </div>

        {status?.ios_native && (
          <div className="flex items-center justify-between gap-2 rounded-full bg-white/[0.05] border border-white/12 border-t-white/24 px-4 py-1.5 shadow-[inset_0_1px_0_rgba(255,255,255,0.16)]">
            <span className="text-[12px] font-semibold text-white/75">Speaker Output</span>
            <div className="ios26-sliding-seg grid-cols-2 w-[184px] p-[3px]">
              <span
                className={`ios26-sliding-thumb ${curOutput === "esp" ? "is-emerald" : ""}`}
                style={{
                  width: "calc(50% - 3px)",
                  transform: `translate3d(${curOutput === "iphone" ? "0%" : "100%"}, 0, 0)`,
                }}
                aria-hidden="true"
              />
              <button
                type="button"
                disabled={switchingOut}
                onClick={() => void handleSwitchOutput("iphone")}
                className={`relative z-[2] h-7 rounded-full text-[11px] font-semibold transition-colors duration-200 cursor-pointer ${
                  curOutput === "iphone" ? "text-white" : "text-white/60"
                }`}
              >
                iPhone
              </button>
              <button
                type="button"
                disabled={switchingOut}
                onClick={() => void handleSwitchOutput("esp")}
                className={`relative z-[2] h-7 rounded-full text-[11px] font-semibold transition-colors duration-200 cursor-pointer ${
                  curOutput === "esp" ? "text-emerald-200" : "text-white/60"
                }`}
              >
                ESP32 {status?.connected ? "" : "· Off"}
              </button>
            </div>
          </div>
        )}

        {onOpenIntercom && (
          <button
            type="button"
            onClick={onOpenIntercom}
            className={`tg-touch-glass w-full flex items-center justify-between gap-3 rounded-full border px-4 py-2 transition cursor-pointer ${
              status?.intercom?.active || status?.intercom?.ringing
                ? "bg-emerald-500/18 border-emerald-400/50 text-emerald-100"
                : "bg-white/[0.05] border-white/12 border-t-white/24 text-white/90"
            }`}
          >
            <span className="flex items-center gap-2.5 text-[12.5px] font-semibold">
              <span className="flex h-7 w-7 items-center justify-center rounded-full bg-emerald-500/20 border border-emerald-400/40 text-emerald-300">
                <PhoneCall size={14} />
              </span>
              Live Two-Way Intercom
            </span>
            <span className="rounded-full bg-emerald-500/25 border border-emerald-400/45 px-3 py-1 text-[11px] font-bold text-emerald-200">
              {status?.intercom?.active ? "Live" : "Talk"}
            </span>
          </button>
        )}
      </div>

      <div className="grid grid-cols-1 lg:grid-cols-12 gap-4 lg:h-[calc(100vh-88px)] lg:min-h-[600px] lg:max-h-[900px] items-stretch pb-16 lg:pb-0">
      {/* Left: Voice Notes Recorder + Music Deck */}
      <div className="lg:col-span-5 flex flex-col gap-3 lg:h-full min-h-0">
        <div className={`${mobileAudioTab === "voice" ? "block" : "hidden md:block"} nova-panel p-3.5 space-y-2.5 shrink-0`}>
          <div className="flex items-center gap-3">
            <span
              className={`flex h-9 w-9 items-center justify-center rounded-xl border ${
                status?.lecture?.recording
                  ? "bg-rose-500/25 border-rose-400/60 text-rose-300 animate-pulse"
                  : "bg-white/10 border-white/15 text-white"
              }`}
            >
              <Mic size={17} />
            </span>
            <div className="min-w-0">
              <h2 className="text-[13px] font-bold text-white tracking-tight">Voice Notes</h2>
              <p className="text-[11px] text-white/45 truncate">
                {status?.connected ? "Recording from ESP32 microphone" : "Recording from iPhone microphone"}
              </p>
            </div>
          </div>

          <div className="grid grid-cols-1 sm:grid-cols-12 gap-2 items-end">
            <div className="sm:col-span-7">
              <span className="nova-label mb-1">Title</span>
              <input
                type="text"
                value={lectureTitle}
                disabled={Boolean(status?.lecture?.recording)}
                onChange={(e) => setLectureTitle(e.target.value)}
                placeholder="e.g. Lecture 4 Notes"
                className="nova-input h-9 text-xs"
              />
            </div>
            <div className="sm:col-span-5">
              <button
                type="button"
                disabled={busyLecture || (!streamActive && !status?.ios_native && !status?.lecture?.recording)}
                onClick={() => void onToggleLectureMic()}
                className={`nova-btn w-full h-9 text-xs rounded-xl ${
                  status?.lecture?.recording ? "nova-btn-danger" : "nova-btn-primary"
                }`}
              >
                {status?.lecture?.recording ? (
                  <>
                    <Square size={13} /> Stop &amp; Save
                  </>
                ) : (
                  <>
                    <Mic size={13} /> Record
                  </>
                )}
              </button>
            </div>
          </div>

          <div className="rounded-xl bg-black/45 border border-white/10 p-3 space-y-2">
            <div className="flex items-center justify-between text-[11px] font-mono num">
              <span className={status?.lecture?.recording ? "text-rose-400 font-bold" : "text-white/50"}>
                {status?.lecture?.recording ? "RECORDING" : "READY"}
              </span>
              <span className="text-white/75">
                {Math.floor((status?.lecture?.elapsed_s ?? 0) / 60)
                  .toString()
                  .padStart(2, "0")}
                :
                {Math.floor((status?.lecture?.elapsed_s ?? 0) % 60)
                  .toString()
                  .padStart(2, "0")}
              </span>
            </div>
            <SegmentedVuMeter
              rmsPct={status?.lecture?.rms_pct ?? 0}
              peakPct={status?.lecture?.peak_pct ?? 0}
            />
            <div className="flex justify-between text-[10.5px] text-white/45">
              <span>Mic Level {Math.round(status?.lecture?.rms_pct ?? 0)}%</span>
              <span>Voice Clarity Boost</span>
            </div>
          </div>
        </div>

        <div className={`${mobileAudioTab === "music" ? "flex flex-col flex-1 min-h-0" : "hidden md:flex md:flex-col md:flex-1 md:min-h-0"}`}>
          <NovaMusicPanel
            music={music}
            speaker={status?.speaker}
            spkReady={status?.telemetry?.spk_ready}
            streamActive={streamActive}
            vizMode={vizMode}
            setVizMode={setVizMode}
            hifiPriority={hifiPriority}
            onToggleHifi={onToggleHifi}
            lyricsEnabled={lyricsEnabled}
            onToggleLyrics={onToggleLyrics}
            onOpenKaraoke={onOpenKaraoke}
            onError={onError}
            onToast={onToast}
          />
        </div>
      </div>

      {/* Right: NOW PLAYING Stage (Desktop only — avoids duplicate card behind mobile bottom bar!) + Saved Voice Notes */}
      <div className="lg:col-span-7 grid grid-cols-1 xl:grid-cols-12 gap-4 lg:h-full min-h-0 items-stretch">
        <div className="hidden md:flex xl:col-span-6 flex-col xl:h-full min-h-0 items-stretch">
          {music.fmpView === "docked" ? (
            <NovaFmpCard
              music={music}
              speaker={status?.speaker}
              streamActive={streamActive}
              isIosNative={Boolean(status?.ios_native)}
              mode="docked"
              lyricsEnabled={lyricsEnabled}
              onToggleLyrics={onToggleLyrics}
              onOpenKaraoke={onOpenKaraoke}
            />
          ) : (
            <div className="nova-panel p-4 flex items-center justify-between gap-3 w-full">
              <div>
                <div className="text-xs font-bold text-white">Now Playing Card Floated</div>
                <div className="text-[11px] text-white/50">
                  Running as {music.fmpView === "mini" ? "Floating Mini Pill" : "Floating Overlay"} across all tabs.
                </div>
              </div>
              <button
                type="button"
                onClick={() => music.setFmpView("docked")}
                className="nova-btn h-8 px-3 text-xs rounded-full shrink-0"
              >
                Dock Card Here
              </button>
            </div>
          )}
        </div>

        <div className={`${mobileAudioTab === "voice" ? "flex" : "hidden md:flex"} xl:col-span-6 nova-panel p-4 flex-col xl:h-full min-h-0 overflow-hidden`}>
          <div className="shrink-0 flex items-center justify-between gap-2 pb-2 border-b border-white/[0.08]">
            <span className="text-[12px] font-bold text-white/80 tracking-tight">Saved Notes ({lectures.length})</span>
            <div className="nova-seg-group inline-flex items-center gap-0.5" title="Choose playback output for recordings">
              <button
                type="button"
                onClick={() => setLectureOut("device")}
                className={`nova-seg-btn px-2.5 h-7 text-[10.5px] ${lectureOut === "device" ? "active" : ""}`}
              >
                <Laptop size={10} /> Phone
              </button>
              <button
                type="button"
                onClick={() => setLectureOut("esp")}
                className={`nova-seg-btn px-2.5 h-7 text-[10.5px] ${lectureOut === "esp" ? "active-emerald" : ""}`}
              >
                <Cpu size={10} /> ESP32
              </button>
            </div>
          </div>
          {lectures.length === 0 ? (
            <div className="flex-1 flex items-center justify-center p-8 text-center text-sm text-white/40">
              No voice notes yet. Tap <b>Record</b> above to capture one.
            </div>
          ) : (
            <div className="flex-1 min-h-0 max-h-[460px] xl:max-h-none overflow-y-auto pr-1 space-y-2.5 mt-2.5">
              {lectures.map((lec) => (
                <div key={lec.id} className="rounded-xl border border-white/10 p-3.5 bg-black/35 space-y-2.5">
                  <div className="flex items-center justify-between gap-2">
                    <div className="min-w-0 flex-1">
                      {editingId === lec.id ? (
                        <div className="flex items-center gap-1.5 mb-1">
                          <input
                            type="text"
                            autoFocus
                            value={editTitle}
                            onChange={(e) => setEditTitle(e.target.value)}
                            onKeyDown={(e) => {
                              if (e.key === "Enter") void commitRename(lec.id);
                              if (e.key === "Escape") setEditingId(null);
                            }}
                            maxLength={80}
                            className="flex-1 min-w-0 rounded-lg border border-[var(--accent)] bg-black/55 px-2 py-1 text-xs font-semibold text-white focus:outline-none"
                          />
                          <button
                            type="button"
                            disabled={savingId === lec.id}
                            onClick={() => void commitRename(lec.id)}
                            className="rounded-lg bg-sky-500/20 border border-sky-400/45 text-sky-200 hover:bg-sky-500/35 p-1 cursor-pointer"
                            title="Save title"
                          >
                            <Check size={13} />
                          </button>
                          <button
                            type="button"
                            onClick={() => setEditingId(null)}
                            className="rounded-lg bg-white/10 text-white/60 hover:text-white p-1 cursor-pointer"
                            title="Cancel"
                          >
                            <X size={13} />
                          </button>
                        </div>
                      ) : (
                        <div className="text-sm font-bold text-white truncate">{lec.title}</div>
                      )}
                      <div className="text-[11px] text-white/50 num truncate">
                        {lec.duration_s}s ·{" "}
                        {new Date(lec.created_at * 1000).toLocaleString([], {
                          month: "short",
                          day: "numeric",
                          hour: "2-digit",
                          minute: "2-digit",
                        })}
                      </div>
                    </div>
                    <div className="flex items-center gap-1 shrink-0">
                      <button
                        type="button"
                        onClick={() => {
                          setEditingId(lec.id);
                          setEditTitle(lec.title);
                        }}
                        className="text-white/45 hover:text-white cursor-pointer p-1"
                        title="Rename lecture"
                      >
                        <Pencil size={13} />
                      </button>
                      <button
                        type="button"
                        onClick={async () => {
                          await api.lectureDelete(lec.id);
                          await onRefreshPhotos();
                        }}
                        className="text-white/40 hover:text-rose-400 cursor-pointer p-1"
                        title="Delete recording"
                      >
                        <Trash2 size={14} />
                      </button>
                    </div>
                  </div>
                  <LectureGlassPlayer
                    src={api.lectureFileUrl(lec.id, "enhanced")}
                    title={lec.title}
                    durationHint={lec.duration_s}
                    outTarget={lectureOut}
                    streamActive={streamActive}
                    espPlayingThis={Boolean(
                      (activeEspLecId === lec.id || status?.speaker?.track_id === lec.id) &&
                        status?.speaker?.loaded &&
                        status?.speaker?.playing &&
                        !status?.speaker?.paused,
                    )}
                    espElapsed={status?.speaker?.elapsed_s ?? 0}
                    espDuration={status?.speaker?.duration_s ?? lec.duration_s}
                    onPlayEsp={async () => {
                      try {
                        setActiveEspLecId(lec.id);
                        await api.lecturePlaySpeaker(lec.id, music.volume, "voice_hd");
                        await onRefreshStatus();
                        onToast(`Streaming "${lec.title}" to ESP32 speaker`);
                      } catch (e: unknown) {
                        onError(e instanceof Error ? e.message : "Failed to stream lecture to ESP32");
                      }
                    }}
                    onToggleEspPause={async () => {
                      try {
                        await api.speakerPause();
                        await onRefreshStatus();
                      } catch (e: unknown) {
                        onError(e instanceof Error ? e.message : "Speaker pause failed");
                      }
                    }}
                  />
                  {(() => {
                    const safeSlug =
                      lec.title
                        .replace(/[^A-Za-z0-9._-]+/g, "_")
                        .replace(/^[._]+|[._]+$/g, "")
                        .slice(0, 64) || lec.id;
                    return (
                      <div className="grid grid-cols-2 gap-1.5">
                        <a
                          href={api.lectureFileUrl(lec.id, "enhanced")}
                          download={`${safeSlug}_voice.wav`}
                          title="Download noise-suppressed + speech-boosted 16 kHz Voice Clarity WAV"
                          className="nova-btn h-7 px-2 text-[10.5px] rounded-full whitespace-nowrap justify-center"
                        >
                          <Download size={11} className="shrink-0" />
                          <span className="truncate">Voice Clarity</span>
                        </a>
                        <a
                          href={api.lectureFileUrl(lec.id, "raw")}
                          download={`${safeSlug}_raw.wav`}
                          title="Download raw unprocessed 16 kHz PDM mic WAV"
                          className="nova-btn h-7 px-2 text-[10.5px] rounded-full whitespace-nowrap justify-center"
                        >
                          <Download size={11} className="shrink-0" />
                          <span className="truncate">Original WAV</span>
                        </a>
                      </div>
                    );
                  })()}
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </div>
    </div>
  );
}
