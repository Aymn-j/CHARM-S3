import { useEffect, useRef, useState } from "react";
import { triggerHaptic } from "../lib/haptics";

interface AppleMusicScrubberProps {
  value: number;
  max: number;
  disabled?: boolean;
  onChangeLive?: (val: number) => void;
  onCommit: (val: number) => void;
  fillClassName?: string;
  lightMode?: boolean;
  leftLabel?: string;
  rightLabel?: string;
  formatPreview?: (val: number) => string;
  className?: string;
}

/**
 * Authentic Apple Music iOS 26 Touch-Drag Scrubber:
 * - Captures touch pointer smoothly (never snaps back during 100ms status polling!)
 * - Track seamlessly thickens under your thumb while scrubbing (5px -> 9px) with clear glow
 * - Holds committed preview cleanly for 650ms while the audio player jumps to the target spot
 */
export function AppleMusicScrubber({
  value,
  max,
  disabled = false,
  onChangeLive,
  onCommit,
  fillClassName = "bg-white",
  lightMode = false,
  leftLabel,
  rightLabel,
  formatPreview,
  className = "",
}: AppleMusicScrubberProps) {
  const trackRef = useRef<HTMLDivElement | null>(null);
  const draggingRef = useRef(false);
  const lastDragValRef = useRef(value);
  const commitHoldUntilRef = useRef(0);
  const committedValRef = useRef<number | null>(null);

  const [dragging, setDragging] = useState(false);
  const [dragVal, setDragVal] = useState(value);

  useEffect(() => {
    if (draggingRef.current) return;
    if (Date.now() < commitHoldUntilRef.current && committedValRef.current !== null) return;
    committedValRef.current = null;
    setDragVal(value);
  }, [value]);

  const effectiveVal = dragging
    ? dragVal
    : Date.now() < commitHoldUntilRef.current && committedValRef.current !== null
      ? committedValRef.current
      : value;

  const safeMax = max > 0 ? max : 1;
  const pct = max > 0 ? Math.max(0, Math.min(100, (effectiveVal / safeMax) * 100)) : 0;

  const computeFromClientX = (clientX: number): number => {
    const el = trackRef.current;
    if (!el || max <= 0) return 0;
    const r = el.getBoundingClientRect();
    const frac = Math.max(0, Math.min(1, (clientX - r.left) / Math.max(1, r.width)));
    return frac * max;
  };

  return (
    <div className={`w-full select-none ${className}`}>
      <div
        ref={trackRef}
        role="slider"
        aria-valuemin={0}
        aria-valuemax={Math.round(max)}
        aria-valuenow={Math.round(effectiveVal)}
        aria-disabled={disabled}
        onPointerDown={(e) => {
          if (disabled || max <= 0) return;
          e.stopPropagation();
          try {
            e.currentTarget.setPointerCapture(e.pointerId);
          } catch {
            /* ignore */
          }
          draggingRef.current = true;
          setDragging(true);
          triggerHaptic("selection");
          const v = computeFromClientX(e.clientX);
          lastDragValRef.current = v;
          setDragVal(v);
          onChangeLive?.(v);
        }}
        onPointerMove={(e) => {
          if (!draggingRef.current) return;
          e.stopPropagation();
          const v = computeFromClientX(e.clientX);
          lastDragValRef.current = v;
          setDragVal(v);
          onChangeLive?.(v);
        }}
        onPointerUp={(e) => {
          if (!draggingRef.current) return;
          e.stopPropagation();
          draggingRef.current = false;
          setDragging(false);
          const finalV = lastDragValRef.current;
          committedValRef.current = finalV;
          commitHoldUntilRef.current = Date.now() + 1500;
          setDragVal(finalV);
          triggerHaptic("light");
          onCommit(finalV);
          try {
            if (e.currentTarget.hasPointerCapture(e.pointerId)) {
              e.currentTarget.releasePointerCapture(e.pointerId);
            }
          } catch {
            /* ignore */
          }
        }}
        onPointerCancel={() => {
          if (!draggingRef.current) return;
          draggingRef.current = false;
          setDragging(false);
        }}
        style={{ touchAction: "none" }}
        className={`relative flex items-center h-8 w-full ${disabled || max <= 0 ? "opacity-40 cursor-not-allowed" : "cursor-pointer"}`}
      >
        <div
          className={`relative w-full rounded-full overflow-hidden transition-all duration-200 ${
            lightMode
              ? dragging
                ? "h-[9px] bg-stone-900/22"
                : "h-[5px] bg-stone-900/14"
              : dragging
                ? "h-[9px] bg-white/24 shadow-[0_0_16px_rgba(255,255,255,0.22)]"
                : "h-[5px] bg-white/16"
          }`}
        >
          <div
            className={`h-full rounded-full ${fillClassName} ${dragging ? "" : "transition-[width] duration-100 ease-linear"}`}
            style={{ width: `${pct}%` }}
          />
        </div>
      </div>

      {(leftLabel !== undefined || rightLabel !== undefined) && (
        <div
          className={`flex items-center justify-between -mt-1 px-0.5 text-[11px] font-mono tabular-nums ${
            lightMode ? "text-stone-600" : "text-white/58"
          }`}
        >
          <span className={dragging ? (lightMode ? "text-stone-950 font-semibold" : "text-white font-semibold") : ""}>
            {dragging && formatPreview ? formatPreview(effectiveVal) : leftLabel}
          </span>
          <span>{rightLabel}</span>
        </div>
      )}
    </div>
  );
}
