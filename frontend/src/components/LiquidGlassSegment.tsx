import { useRef, useState } from "react";
import { triggerHaptic } from "../lib/haptics";

export interface LiquidSegmentOption<T extends string> {
  key: T;
  label: string;
  activeClass?: string;
}

interface LiquidGlassSegmentProps<T extends string> {
  options: readonly LiquidSegmentOption<T>[];
  value: T;
  onChange: (next: T) => void;
  disabled?: boolean;
  tone?: "default" | "emerald" | "amber";
  className?: string;
  buttonHeightClass?: string;
  textSizeClass?: string;
}

/**
 * Interactive Apple iOS 26 Liquid Glass Bubble Segmented Control.
 * Supports BOTH instant tap AND continuous finger-drag bubble play-around:
 * press & slide your finger smoothly across the pill to feel the luminous
 * magnifying glass droplet stretch, glide at 120 Hz under your thumb, and
 * tick with Apple Taptic Engine detents as you cross each segment!
 */
export function LiquidGlassSegment<T extends string>({
  options,
  value,
  onChange,
  disabled = false,
  tone = "default",
  className = "",
  buttonHeightClass = "h-9",
  textSizeClass = "text-[12px]",
}: LiquidGlassSegmentProps<T>) {
  const trackRef = useRef<HTMLDivElement | null>(null);
  const draggingRef = useRef(false);
  const lastIdxRef = useRef<number>(-1);

  const count = Math.max(1, options.length);
  const activeIdx = Math.max(0, options.findIndex((o) => o.key === value));

  const [isDragging, setIsDragging] = useState(false);
  const [floatIdx, setFloatIdx] = useState<number>(activeIdx);

  const calcFloatIdx = (clientX: number): number => {
    const el = trackRef.current;
    if (!el) return activeIdx;
    const rect = el.getBoundingClientRect();
    const pad = 4;
    const innerW = Math.max(1, rect.width - pad * 2);
    const segW = innerW / count;
    const rel = (clientX - rect.left - pad - segW * 0.5) / Math.max(1, segW);
    // Subtle rubber-band overscroll past edges just like native iOS 26 UITabBar!
    if (rel < 0) return rel * 0.16;
    if (rel > count - 1) return count - 1 + (rel - (count - 1)) * 0.16;
    return rel;
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (disabled) return;
    e.stopPropagation();
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    draggingRef.current = true;
    const nextF = calcFloatIdx(e.clientX);
    const nearest = Math.max(0, Math.min(count - 1, Math.round(nextF)));
    lastIdxRef.current = nearest;
    setFloatIdx(nextF);
    setIsDragging(true);
    triggerHaptic("light");
    if (options[nearest] && options[nearest].key !== value) {
      onChange(options[nearest].key);
    }
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!draggingRef.current || disabled) return;
    e.stopPropagation();
    const nextF = calcFloatIdx(e.clientX);
    setFloatIdx(nextF);
    const nearest = Math.max(0, Math.min(count - 1, Math.round(nextF)));
    if (nearest !== lastIdxRef.current) {
      lastIdxRef.current = nearest;
      triggerHaptic("selection");
      if (options[nearest]) {
        onChange(options[nearest].key);
      }
    }
  };

  const finishDrag = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!draggingRef.current) return;
    e.stopPropagation();
    draggingRef.current = false;
    setIsDragging(false);
    try {
      if (e.currentTarget.hasPointerCapture(e.pointerId)) {
        e.currentTarget.releasePointerCapture(e.pointerId);
      }
    } catch {
      /* ignore */
    }
  };

  const shownPos = isDragging ? floatIdx : activeIdx;
  const thumbToneClass =
    tone === "emerald"
      ? "is-emerald"
      : tone === "amber"
        ? "is-amber"
        : "";

  return (
    <div
      ref={trackRef}
      role="tablist"
      onPointerDown={handlePointerDown}
      onPointerMove={handlePointerMove}
      onPointerUp={finishDrag}
      onPointerCancel={finishDrag}
      style={{
        gridTemplateColumns: `repeat(${count}, minmax(0, 1fr))`,
        touchAction: "none",
      }}
      className={`ios26-sliding-seg p-1 select-none cursor-grab active:cursor-grabbing ${
        isDragging ? "is-bubble-active" : ""
      } ${className}`}
    >
      <span
        className={`ios26-sliding-thumb ${thumbToneClass} ${isDragging ? "is-bubble-lifted" : ""}`}
        style={{
          width: `calc((100% - 8px) / ${count})`,
          transform: `translate3d(${shownPos * 100}%, 0, 0)${isDragging ? " scale(1.06, 1.12)" : ""}`,
        }}
        aria-hidden="true"
      />
      {options.map((opt, idx) => {
        const isActive = isDragging ? Math.round(Math.max(0, Math.min(count - 1, floatIdx))) === idx : activeIdx === idx;
        return (
          <button
            key={opt.key}
            type="button"
            role="tab"
            aria-selected={isActive}
            disabled={disabled}
            onClick={(e) => {
              e.stopPropagation();
              if (opt.key !== value) onChange(opt.key);
            }}
            className={`relative z-[2] ${buttonHeightClass} px-2 rounded-full ${textSizeClass} font-bold tracking-wide whitespace-nowrap transition-colors duration-150 pointer-events-none ${
              isActive ? opt.activeClass ?? "text-white" : "text-white/65"
            }`}
          >
            {opt.label}
          </button>
        );
      })}
    </div>
  );
}
