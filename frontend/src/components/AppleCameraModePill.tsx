import { useRef, useState } from "react";
import { triggerHaptic } from "../lib/haptics";

export type CameraCaptureMode = "timelapse" | "video" | "photo" | "live_photo" | "burst_hdr" | "bracket_hdr";

const ALL_MODES: { key: CameraCaptureMode; label: string }[] = [
  { key: "timelapse", label: "LAPSE" },
  { key: "video", label: "VIDEO" },
  { key: "photo", label: "PHOTO" },
  { key: "live_photo", label: "LIVE" },
  { key: "burst_hdr", label: "HDR+" },
  { key: "bracket_hdr", label: "BRACKET" },
];

interface AppleCameraModePillProps {
  mode: CameraCaptureMode;
  onChange: (m: CameraCaptureMode) => void;
  disabled?: boolean;
  onExpandedChange?: (expanded: boolean) => void;
}

/**
 * Fluid iOS 26 Liquid Glass Camera Mode Pill:
 * - Resting state has a real spring-gliding Liquid Glass droplet thumb (`VIDEO` <-> `PHOTO`)
 *   that physically slides with elastic refraction just like the native iOS 26 bottom tab bar!
 * - Press or horizontal slide smoothly expands into the 120 Hz zero-lag rotary wheel
 *   (`LAPSE · VIDEO · PHOTO · LIVE · HDR+ · BRACKET`) with tactile detent clicks.
 */
export function AppleCameraModePill({
  mode,
  onChange,
  disabled = false,
  onExpandedChange,
}: AppleCameraModePillProps) {
  const [expanded, setExpanded] = useState(false);
  const [isDragging, setIsDragging] = useState(false);
  const [liveFloatIdx, setLiveFloatIdx] = useState<number | null>(null);

  const holdTimerRef = useRef<number | null>(null);
  const collapseTimerRef = useRef<number | null>(null);
  const startXRef = useRef(0);
  const startIdxRef = useRef(2);
  const movedRef = useRef(false);
  const pointerActiveRef = useRef(false);
  const activeIdxRef = useRef(Math.max(0, ALL_MODES.findIndex((m) => m.key === mode)));

  const curIdx = Math.max(0, ALL_MODES.findIndex((m) => m.key === mode));
  if (!isDragging) {
    activeIdxRef.current = curIdx;
  }

  const ITEM_W = 82;

  const setExp = (next: boolean) => {
    setExpanded(next);
    onExpandedChange?.(next);
  };

  const clearTimers = () => {
    if (holdTimerRef.current !== null) {
      window.clearTimeout(holdTimerRef.current);
      holdTimerRef.current = null;
    }
    if (collapseTimerRef.current !== null) {
      window.clearTimeout(collapseTimerRef.current);
      collapseTimerRef.current = null;
    }
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (disabled) return;
    clearTimers();
    e.currentTarget.setPointerCapture(e.pointerId);
    pointerActiveRef.current = true;
    startXRef.current = e.clientX;
    startIdxRef.current = curIdx;
    activeIdxRef.current = curIdx;
    movedRef.current = false;

    holdTimerRef.current = window.setTimeout(() => {
      if (!pointerActiveRef.current) return;
      setExp(true);
      setIsDragging(true);
      setLiveFloatIdx(curIdx);
      triggerHaptic("light");
    }, 115);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (disabled || !pointerActiveRef.current) return;
    const dx = e.clientX - startXRef.current;

    if (!movedRef.current && Math.abs(dx) > 5) {
      movedRef.current = true;
      if (holdTimerRef.current !== null) {
        window.clearTimeout(holdTimerRef.current);
        holdTimerRef.current = null;
      }
      if (!expanded) {
        setExp(true);
        triggerHaptic("light");
      }
      setIsDragging(true);
    }

    if (expanded || movedRef.current) {
      const raw = startIdxRef.current - dx / ITEM_W;
      const maxIdx = ALL_MODES.length - 1;
      let clamped = raw;
      if (raw < 0) clamped = raw * 0.28;
      else if (raw > maxIdx) clamped = maxIdx + (raw - maxIdx) * 0.28;
      setLiveFloatIdx(clamped);

      const snapped = Math.max(0, Math.min(maxIdx, Math.round(raw)));
      if (snapped !== activeIdxRef.current) {
        activeIdxRef.current = snapped;
        onChange(ALL_MODES[snapped].key);
        triggerHaptic("selection");
      }
    }
  };

  const handlePointerEnd = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!pointerActiveRef.current) return;
    pointerActiveRef.current = false;
    clearTimers();
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    setIsDragging(false);
    setLiveFloatIdx(null);
    if (expanded) {
      collapseTimerRef.current = window.setTimeout(() => {
        setExp(false);
      }, 170);
    }
  };

  const isVideoFamily = mode === "video" || mode === "timelapse";
  const leftMode: CameraCaptureMode = mode === "timelapse" ? "timelapse" : "video";
  const leftLabel = mode === "timelapse" ? "LAPSE" : "VIDEO";
  const rightMode: CameraCaptureMode = isVideoFamily ? "photo" : mode;
  const rightLabel = isVideoFamily ? "PHOTO" : (ALL_MODES.find((m) => m.key === mode)?.label ?? "PHOTO");

  const displayIdx = liveFloatIdx !== null ? liveFloatIdx : curIdx;

  return (
    <div
      className={`apple-mode-pill-shell ${expanded ? "is-expanded" : ""}`}
      onPointerDown={handlePointerDown}
      onPointerMove={handlePointerMove}
      onPointerUp={handlePointerEnd}
      onPointerCancel={handlePointerEnd}
    >
      {!expanded ? (
        <div className="apple-mode-compact">
          {/* Smooth Spring-Gliding Liquid Glass Droplet Indicator */}
          <span
            className="apple-mode-glass-thumb"
            aria-hidden="true"
            style={{ transform: `translate3d(${isVideoFamily ? "0%" : "100%"}, 0, 0)` }}
          />
          <button
            type="button"
            disabled={disabled}
            onClick={(e) => {
              e.stopPropagation();
              if (!movedRef.current) {
                triggerHaptic("selection");
                onChange(leftMode);
              }
            }}
            className={`apple-mode-half ${isVideoFamily ? "is-active" : ""}`}
          >
            {leftLabel}
          </button>
          <button
            type="button"
            disabled={disabled}
            onClick={(e) => {
              e.stopPropagation();
              if (!movedRef.current) {
                triggerHaptic("selection");
                onChange(rightMode);
              }
            }}
            className={`apple-mode-half ${!isVideoFamily ? "is-active" : ""}`}
          >
            {rightLabel}
          </button>
        </div>
      ) : (
        <div className="apple-mode-wheel" aria-label="Camera modes">
          <div className="apple-mode-center-lens" aria-hidden="true" />
          <div
            className={`apple-mode-strip ${isDragging ? "is-dragging" : ""}`}
            style={{
              transform: `translate3d(calc(50% - ${displayIdx * ITEM_W + ITEM_W / 2}px), 0, 0)`,
            }}
          >
            {ALL_MODES.map((m, i) => {
              const dist = Math.abs(i - displayIdx);
              const isCur = Math.round(displayIdx) === i;
              return (
                <button
                  key={m.key}
                  type="button"
                  style={{
                    width: `${ITEM_W}px`,
                    opacity: Math.max(0.32, 1 - dist * 0.28),
                  }}
                  onClick={() => {
                    triggerHaptic("selection");
                    onChange(m.key);
                  }}
                  className={`apple-mode-wheel-item ${isCur ? "is-active" : ""}`}
                >
                  {m.label}
                </button>
              );
            })}
          </div>
        </div>
      )}
    </div>
  );
}
