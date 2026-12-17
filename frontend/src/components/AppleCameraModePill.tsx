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
 * Exact Apple iOS 26 Camera Morphing Mode Pill:
 * - Resting state: ultra-clean compact 2-item capsule (`VIDEO | PHOTO`, or active photo sub-mode).
 * - Long-press or horizontal slide: smoothly expands full-width with side fades into the
 *   full rotary mode wheel (`LAPSE · VIDEO · PHOTO · LIVE · HDR+ · BRACKET`) with 1:1 finger
 *   scrubbing & crisp Apple Taptic detent clicks, then springs smoothly back on release.
 */
export function AppleCameraModePill({
  mode,
  onChange,
  disabled = false,
  onExpandedChange,
}: AppleCameraModePillProps) {
  const [expanded, setExpanded] = useState(false);
  const [dragOffsetPx, setDragOffsetPx] = useState(0);
  const holdTimerRef = useRef<number | null>(null);
  const startXRef = useRef(0);
  const startIdxRef = useRef(2);
  const movedRef = useRef(false);
  const activeIdxRef = useRef(ALL_MODES.findIndex((m) => m.key === mode));

  const curIdx = Math.max(0, ALL_MODES.findIndex((m) => m.key === mode));
  activeIdxRef.current = curIdx;

  const ITEM_W = 84;

  const setExp = (next: boolean) => {
    setExpanded(next);
    onExpandedChange?.(next);
  };

  const clearHold = () => {
    if (holdTimerRef.current !== null) {
      window.clearTimeout(holdTimerRef.current);
      holdTimerRef.current = null;
    }
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (disabled) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    startXRef.current = e.clientX;
    startIdxRef.current = curIdx;
    movedRef.current = false;
    setDragOffsetPx(0);

    clearHold();
    holdTimerRef.current = window.setTimeout(() => {
      setExp(true);
      triggerHaptic("medium");
    }, 170);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (disabled) return;
    const dx = e.clientX - startXRef.current;
    if (!movedRef.current && Math.abs(dx) > 8) {
      movedRef.current = true;
      clearHold();
      if (!expanded) {
        setExp(true);
        triggerHaptic("light");
      }
    }
    if (expanded || movedRef.current) {
      // Natural Apple wheel drag: drag finger left -> advance right through modes
      const rawSteps = -dx / ITEM_W;
      const targetIdx = Math.max(0, Math.min(ALL_MODES.length - 1, Math.round(startIdxRef.current + rawSteps)));
      const clampedDx = (startIdxRef.current - targetIdx) * ITEM_W + (dx - (startIdxRef.current - targetIdx) * -ITEM_W) * 0.25;
      setDragOffsetPx(Math.max(-40, Math.min(40, clampedDx)));
      if (targetIdx !== activeIdxRef.current) {
        activeIdxRef.current = targetIdx;
        onChange(ALL_MODES[targetIdx].key);
        triggerHaptic("selection");
      }
    }
  };

  const handlePointerEnd = (e: React.PointerEvent<HTMLDivElement>) => {
    clearHold();
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    setDragOffsetPx(0);
    if (expanded) {
      window.setTimeout(() => setExp(false), 120);
    }
  };

  // Compact 2-pill label when resting: left is VIDEO (or LAPSE if active), right is PHOTO (or active photo mode)
  const isVideoFamily = mode === "video" || mode === "timelapse";
  const leftMode: CameraCaptureMode = mode === "timelapse" ? "timelapse" : "video";
  const leftLabel = mode === "timelapse" ? "LAPSE" : "VIDEO";
  const rightMode: CameraCaptureMode = isVideoFamily ? "photo" : mode;
  const rightLabel = isVideoFamily ? "PHOTO" : (ALL_MODES.find((m) => m.key === mode)?.label ?? "PHOTO");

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
            className="apple-mode-strip"
            style={{
              transform: `translate3d(calc(50% - ${curIdx * ITEM_W + ITEM_W / 2}px + ${dragOffsetPx}px), 0, 0)`,
            }}
          >
            {ALL_MODES.map((m, i) => (
              <button
                key={m.key}
                type="button"
                style={{ width: `${ITEM_W}px` }}
                onClick={() => {
                  triggerHaptic("selection");
                  onChange(m.key);
                }}
                className={`apple-mode-wheel-item ${i === curIdx ? "is-active" : ""}`}
              >
                {m.label}
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
