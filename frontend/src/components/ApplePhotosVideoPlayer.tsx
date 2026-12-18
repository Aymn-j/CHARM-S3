import { useEffect, useRef, useState } from "react";
import { Pause, Play, Volume2, VolumeX } from "lucide-react";
import { triggerHaptic } from "../lib/haptics";

interface ApplePhotosVideoPlayerProps {
  src: string;
  poster?: string;
  loop?: boolean;
}

function fmtVidTime(sec: number): string {
  const s = Math.max(0, Math.floor(sec || 0));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

/**
 * Clean Apple iOS 26 Photos-Style Video Player:
 * - 100% unobstructed video canvas (zero clunky -10/+10 center overlays!)
 * - Tap video directly to toggle play/pause
 * - Sleek floating frosted Liquid Glass bottom pill with Play/Pause, silky
 *   finger-scrub timeline bar, live scrub timestamp, and Mute toggle.
 */
export function ApplePhotosVideoPlayer({ src, poster, loop = false }: ApplePhotosVideoPlayerProps) {
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const trackRef = useRef<HTMLDivElement | null>(null);
  const draggingRef = useRef(false);

  const [playing, setPlaying] = useState(false);
  const [muted, setMuted] = useState(false);
  const [cur, setCur] = useState(0);
  const [dur, setDur] = useState(0);
  const [scrubbing, setScrubbing] = useState(false);

  useEffect(() => {
    setPlaying(false);
    setCur(0);
    setDur(0);
  }, [src]);

  const togglePlay = () => {
    const v = videoRef.current;
    if (!v) return;
    triggerHaptic("light");
    if (v.paused) {
      void v.play().catch(() => {});
    } else {
      v.pause();
    }
  };

  const toggleMute = () => {
    const v = videoRef.current;
    if (!v) return;
    triggerHaptic("selection");
    v.muted = !v.muted;
    setMuted(v.muted);
  };

  const seekByClientX = (clientX: number) => {
    const el = trackRef.current;
    const v = videoRef.current;
    if (!el || !v || dur <= 0) return;
    const rect = el.getBoundingClientRect();
    const frac = Math.max(0, Math.min(1, (clientX - rect.left) / Math.max(1, rect.width)));
    const targetT = frac * dur;
    v.currentTime = targetT;
    setCur(targetT);
  };

  const pct = dur > 0 ? Math.max(0, Math.min(100, (cur / dur) * 100)) : 0;

  return (
    <div className="relative w-full h-full flex flex-col bg-black select-none">
      {/* Unobstructed Video Frame — tap anywhere to play/pause */}
      <div
        onClick={togglePlay}
        className="relative flex-1 min-h-0 w-full flex items-center justify-center overflow-hidden cursor-pointer"
      >
        <video
          ref={videoRef}
          src={src}
          poster={poster}
          playsInline
          loop={loop}
          muted={muted}
          onPlay={() => setPlaying(true)}
          onPause={() => setPlaying(false)}
          onEnded={() => setPlaying(false)}
          onLoadedMetadata={(e) => {
            const d = e.currentTarget.duration;
            if (Number.isFinite(d) && d > 0) setDur(d);
          }}
          onTimeUpdate={(e) => {
            if (!draggingRef.current) setCur(e.currentTarget.currentTime);
          }}
          className="w-full h-full object-contain bg-black"
        />

        {/* Subtle centered Liquid Glass Play indicator ONLY when paused (vanishes immediately on play!) */}
        {!playing && !scrubbing && (
          <div className="pointer-events-none absolute inset-0 flex items-center justify-center">
            <span className="flex h-16 w-16 items-center justify-center rounded-full bg-white/[0.18] backdrop-blur-3xl border border-white/45 border-t-white/80 text-white shadow-[inset_0_1.5px_1.5px_rgba(255,255,255,0.65),0_10px_30px_rgba(0,0,0,0.28)]">
              <Play size={26} fill="currentColor" style={{ marginLeft: 3 }} />
            </span>
          </div>
        )}

        {/* Crisp live Liquid Glass timestamp bubble while scrubbing */}
        {scrubbing && (
          <div className="pointer-events-none absolute bottom-3 left-1/2 -translate-x-1/2 rounded-full bg-white/[0.20] backdrop-blur-3xl border border-white/40 border-t-white/75 px-3.5 py-1 text-xs font-mono font-bold text-white tabular-nums shadow-[inset_0_1px_1px_rgba(255,255,255,0.55),0_8px_22px_rgba(0,0,0,0.22)]">
            {fmtVidTime(cur)} / {fmtVidTime(dur)}
          </div>
        )}
      </div>

      {/* Exact Apple iOS 26 Photos Bottom Luminous Liquid Glass Scrubber Capsule */}
      <div className="shrink-0 px-3.5 py-2.5 bg-gradient-to-t from-black/65 via-black/25 to-transparent">
        <div className="mx-auto flex items-center gap-3 rounded-full bg-gradient-to-b from-white/[0.22] via-white/[0.10] to-white/[0.14] border border-white/34 border-t-white/70 backdrop-blur-3xl px-3.5 h-12 shadow-[inset_0_1.5px_1px_rgba(255,255,255,0.52),0_8px_24px_rgba(0,0,0,0.20)]">
          <button
            type="button"
            onClick={togglePlay}
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full text-white hover:bg-white/12 active:scale-90 transition cursor-pointer"
            aria-label={playing ? "Pause video" : "Play video"}
          >
            {playing ? <Pause size={19} fill="currentColor" /> : <Play size={19} fill="currentColor" style={{ marginLeft: 2 }} />}
          </button>

          {/* Silky Apple Photos Continuous Scrubbing Bar */}
          <div
            ref={trackRef}
            onPointerDown={(e) => {
              e.stopPropagation();
              try {
                e.currentTarget.setPointerCapture(e.pointerId);
              } catch {
                /* ignore */
              }
              draggingRef.current = true;
              setScrubbing(true);
              triggerHaptic("selection");
              seekByClientX(e.clientX);
            }}
            onPointerMove={(e) => {
              if (!draggingRef.current) return;
              e.stopPropagation();
              seekByClientX(e.clientX);
            }}
            onPointerUp={(e) => {
              if (!draggingRef.current) return;
              draggingRef.current = false;
              setScrubbing(false);
              try {
                if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                  e.currentTarget.releasePointerCapture(e.pointerId);
                }
              } catch {
                /* ignore */
              }
            }}
            onPointerCancel={() => {
              draggingRef.current = false;
              setScrubbing(false);
            }}
            style={{ touchAction: "none" }}
            className="relative flex-1 h-9 flex items-center cursor-pointer"
          >
            <div
              className={`relative w-full rounded-full bg-white/22 overflow-hidden transition-all duration-150 ${
                scrubbing ? "h-[10px]" : "h-[7px]"
              }`}
            >
              <div
                className="h-full rounded-full bg-white/95 shadow-[0_0_10px_rgba(255,255,255,0.5)]"
                style={{ width: `${pct}%` }}
              />
            </div>
            <span
              className={`pointer-events-none absolute top-1/2 -translate-y-1/2 -translate-x-1/2 rounded-full bg-white shadow-[0_2px_10px_rgba(0,0,0,0.45)] transition-all duration-150 ${
                scrubbing ? "h-5 w-5 scale-110" : "h-3.5 w-3.5"
              }`}
              style={{ left: `${pct}%` }}
            />
          </div>

          <button
            type="button"
            onClick={toggleMute}
            className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full text-white/85 hover:bg-white/12 active:scale-90 transition cursor-pointer"
            aria-label={muted ? "Unmute video" : "Mute video"}
          >
            {muted ? <VolumeX size={18} className="text-white/50" /> : <Volume2 size={18} />}
          </button>
        </div>
      </div>
    </div>
  );
}
