import { useCallback, useEffect, useRef, useState } from "react";
import { BookOpen, Camera, Mic, Pause, Play, Sliders, Sparkles } from "lucide-react";
import { triggerHaptic } from "../lib/haptics";

export type StudioTab = "camera" | "darkroom" | "lecture" | "quran";

const TABS: { key: StudioTab; label: string; icon: typeof Camera }[] = [
  { key: "camera", label: "Camera", icon: Camera },
  { key: "darkroom", label: "Darkroom", icon: Sliders },
  { key: "lecture", label: "Audio", icon: Mic },
  { key: "quran", label: "Quran", icon: BookOpen },
];

interface TelegramLiquidDockProps {
  tab: StudioTab;
  setTab: (t: StudioTab) => void;
  photosCount: number;
  isRecLecture: boolean;
  isPlayingAudio: boolean;
  streamActive: boolean;
  busyCapture: string | null;
  onQuickSnap: () => void;
  onToggleAudioPlay: () => void;
}

/**
 * Telegram-iOS-26-inspired Interactive Liquid Glass Lens Tab Bar.
 * Supports both crisp spring-animated taps AND continuous finger-scrubbing
 * across tabs with elastic glass elongation & detent Taptic Engine ticks.
 */
export function TelegramLiquidDock({
  tab,
  setTab,
  photosCount,
  isRecLecture,
  isPlayingAudio,
  streamActive,
  busyCapture,
  onQuickSnap,
  onToggleAudioPlay,
}: TelegramLiquidDockProps) {
  const trackRef = useRef<HTMLDivElement | null>(null);
  const [scrubPos, setScrubPos] = useState<number | null>(null);
  const [stretch, setStretch] = useState<number>(1);
  const lastDetentRef = useRef<number>(TABS.findIndex((t) => t.key === tab));
  const lastXRef = useRef<number>(0);
  const draggingRef = useRef<boolean>(false);

  const activeIdx = Math.max(0, TABS.findIndex((t) => t.key === tab));
  const visualPos = scrubPos !== null ? scrubPos : activeIdx;

  useEffect(() => {
    lastDetentRef.current = activeIdx;
  }, [activeIdx]);

  const computePosFromClientX = useCallback((clientX: number): number => {
    const el = trackRef.current;
    if (!el) return activeIdx;
    const rect = el.getBoundingClientRect();
    const innerPad = 5;
    const usable = Math.max(1, rect.width - innerPad * 2);
    const cellW = usable / TABS.length;
    const raw = (clientX - rect.left - innerPad - cellW * 0.5) / cellW;
    return Math.max(0, Math.min(TABS.length - 1, raw));
  }, [activeIdx]);

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    draggingRef.current = true;
    lastXRef.current = e.clientX;
    e.currentTarget.setPointerCapture(e.pointerId);
    const pos = computePosFromClientX(e.clientX);
    setScrubPos(pos);
    setStretch(1.08);
    const detent = Math.round(pos);
    if (detent !== lastDetentRef.current) {
      lastDetentRef.current = detent;
      setTab(TABS[detent].key);
      triggerHaptic("selection");
    } else {
      triggerHaptic("light");
    }
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!draggingRef.current) return;
    const dx = Math.abs(e.clientX - lastXRef.current);
    lastXRef.current = e.clientX;
    const pos = computePosFromClientX(e.clientX);
    setScrubPos(pos);
    // Elastic Telegram LiquidLens stretch proportional to finger velocity
    setStretch(Math.min(1.22, 1.07 + dx * 0.008));
    const detent = Math.round(pos);
    if (detent !== lastDetentRef.current) {
      lastDetentRef.current = detent;
      setTab(TABS[detent].key);
      triggerHaptic("selection");
    }
  };

  const endScrub = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!draggingRef.current) return;
    draggingRef.current = false;
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    const pos = computePosFromClientX(e.clientX);
    const detent = Math.round(pos);
    setTab(TABS[detent].key);
    setScrubPos(null);
    setStretch(1);
  };

  // Context-smart action orb on right (like Telegram's floating glass action orb)
  const isAudioContext = tab === "lecture" || tab === "quran";

  return (
    <div className="nova-mobile-dock-shell md:hidden">
      <nav
        ref={trackRef}
        className={`nova-mobile-dock ${scrubPos !== null ? "is-scrubbing" : ""}`}
        aria-label="Mobile Navigation"
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={endScrub}
        onPointerCancel={endScrub}
      >
        {/* Sliding Specular Liquid Glass Lens Pill */}
        <div
          className="tg-liquid-lens"
          aria-hidden="true"
          style={{
            width: `calc((100% - 10px) / ${TABS.length})`,
            transform: `translate3d(${visualPos * 100}%, 0, 0) scaleX(${stretch}) scaleY(${scrubPos !== null ? 1.06 : 1})`,
            transition:
              scrubPos !== null
                ? "transform 65ms linear"
                : "transform 420ms cubic-bezier(0.22, 1.34, 0.36, 1)",
          }}
        />

        {TABS.map((item, idx) => {
          const Icon = item.icon;
          const isAct = Math.round(visualPos) === idx;
          return (
            <button
              key={item.key}
              type="button"
              onClick={() => {
                setTab(item.key);
              }}
              className={`ios-tab-btn ${isAct ? "active" : ""}`}
            >
              <span className="ios-tab-icon-wrap">
                <Icon size={20} strokeWidth={isAct ? 2.3 : 1.9} />
                {item.key === "darkroom" && photosCount > 0 && (
                  <span className="ios-tab-badge">{photosCount > 99 ? "99+" : photosCount}</span>
                )}
                {item.key === "lecture" && isRecLecture && (
                  <span className="absolute -top-0.5 -right-1 h-2.5 w-2.5 rounded-full bg-rose-500 ring-2 ring-[#0b101d] animate-ping" />
                )}
              </span>
              <span>{item.label}</span>
            </button>
          );
        })}
      </nav>

      {/* Context-Smart Floating Liquid Glass Orb */}
      <button
        type="button"
        disabled={!isAudioContext && tab === "camera" && (busyCapture !== null || !streamActive)}
        onClick={() => {
          if (isAudioContext) {
            triggerHaptic("medium");
            onToggleAudioPlay();
          } else if (tab !== "camera") {
            triggerHaptic("selection");
            setTab("camera");
          } else {
            triggerHaptic("medium");
            onQuickSnap();
          }
        }}
        className={`nova-mobile-orb tg-touch-glass disabled:opacity-40 ${isAudioContext && isPlayingAudio ? "is-glow-active" : ""}`}
        title={isAudioContext ? (isPlayingAudio ? "Pause Playback" : "Play Audio") : tab === "camera" ? "Quick Snap 3MP" : "Jump to Camera"}
        aria-label="Quick Action"
      >
        {isAudioContext ? (
          isPlayingAudio ? <Pause size={21} fill="currentColor" /> : <Play size={21} fill="currentColor" style={{ marginLeft: 2 }} />
        ) : tab === "darkroom" ? (
          <Sparkles size={21} strokeWidth={2.1} />
        ) : (
          <Camera size={22} strokeWidth={2.2} />
        )}
      </button>
    </div>
  );
}
