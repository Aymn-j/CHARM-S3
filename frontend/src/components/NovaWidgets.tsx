import { useState } from "react";
import type { HistogramData } from "../lib/types";

export function DynamicSpeakerIcon({
  volume,
  size = 14,
  muted,
  className = "",
}: {
  volume: number;
  size?: number;
  muted?: boolean;
  className?: string;
}) {
  const isMuted = Boolean(muted);
  const v = isMuted ? 0 : Math.max(0, Math.min(100, Math.round(volume)));
  const w1 = !isMuted && v >= 1;
  const w2 = !isMuted && v >= 34;
  const w3 = !isMuted && v >= 67;
  const arcStyle = (on: boolean) => ({
    opacity: on ? 1 : 0.14,
    transform: on ? "scale(1)" : "scale(0.84)",
    transformOrigin: "10px 12px",
    transition: "opacity 150ms ease, transform 180ms cubic-bezier(0.22, 1.4, 0.36, 1)",
  });

  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      className={className}
      aria-hidden="true"
    >
      <polygon
        points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"
        fill="currentColor"
        fillOpacity={isMuted ? 0.35 : 0.88}
      />
      {isMuted ? (
        <g stroke="#f87171" strokeWidth="2.1">
          <line x1="15.5" y1="9" x2="21.5" y2="15" />
          <line x1="21.5" y1="9" x2="15.5" y2="15" />
        </g>
      ) : (
        <>
          <path d="M14.3 9.2a4 4 0 0 1 0 5.6" stroke={w1 ? "#7dd3fc" : "currentColor"} style={arcStyle(w1)} />
          <path d="M17.1 6.7a7.5 7.5 0 0 1 0 10.6" stroke={w2 ? "#38bdf8" : "currentColor"} style={arcStyle(w2)} />
          <path d="M19.8 4.2a11 11 0 0 1 0 15.6" stroke={w3 ? "#67e8f9" : "currentColor"} style={arcStyle(w3)} />
        </>
      )}
    </svg>
  );
}

export function NovaSlider({
  label,
  value,
  min,
  max,
  step = 1,
  unit = "",
  compact = false,
  onChange,
}: {
  label: string;
  value: number;
  min: number;
  max: number;
  step?: number;
  unit?: string;
  compact?: boolean;
  onChange: (v: number) => void;
}) {
  const [dragging, setDragging] = useState(false);
  const span = Math.max(1e-6, max - min);
  const pct = Math.max(0, Math.min(100, ((value - min) / span) * 100));
  const thumbW = compact ? 24 : 28;
  const thumbX = `calc(${pct}% + ${(0.5 - pct / 100) * thumbW}px)`;
  const hasCenterZero = min < 0 && max > 0;
  const zeroPct = hasCenterZero ? Math.max(0, Math.min(100, ((0 - min) / span) * 100)) : 0;

  return (
    <div className={compact ? "space-y-0.5" : "space-y-1"}>
      <div className={`flex items-center justify-between gap-1.5 ${compact ? "text-[11px]" : "text-xs"}`}>
        <span className="font-medium text-white/85 tracking-[-0.01em] truncate">{label}</span>
        <span className="font-mono text-[10px] font-semibold text-white/75 tabular-nums px-1.5 py-0.5 rounded-md bg-white/[0.06] border border-white/[0.08] shrink-0">
          {value > 0 && min < 0 ? `+${value}` : value}
          {unit}
        </span>
      </div>
      <div className={`nova-range-wrap ${compact ? "nova-range-wrap--compact" : ""} ${dragging ? "is-dragging" : ""}`}>
        <div className="nova-range-track">
          <div className="nova-range-fill" style={{ width: thumbX }} />
          {hasCenterZero && (
            <span
              className="nova-range-zero-tick"
              style={{ left: `calc(${zeroPct}% + ${(0.5 - zeroPct / 100) * thumbW}px)` }}
            />
          )}
        </div>
        <input
          type="range"
          min={min}
          max={max}
          step={step}
          value={value}
          onPointerDown={() => setDragging(true)}
          onPointerUp={() => setDragging(false)}
          onPointerCancel={() => setDragging(false)}
          onBlur={() => setDragging(false)}
          onChange={(e) => onChange(Number(e.target.value))}
          className="nova-range-input"
        />
        <div className="nova-range-thumb" style={{ left: thumbX }} aria-hidden="true" />
      </div>
    </div>
  );
}

export function SegmentedVuMeter({ rmsPct, peakPct }: { rmsPct: number; peakPct: number }) {
  const segs = 24;
  const litRms = Math.round((Math.max(0, Math.min(100, rmsPct)) / 100) * segs);
  const peakIdx = Math.min(segs - 1, Math.max(-1, Math.round((Math.max(0, Math.min(100, peakPct)) / 100) * segs) - 1));
  return (
    <div className="space-y-1.5">
      <div style={{ gridTemplateColumns: "repeat(24, minmax(0, 1fr))" }} className="grid gap-1 h-3.5 items-stretch">
        {Array.from({ length: segs }, (_, i) => {
          const isGreen = i < 16;
          const isAmber = i >= 16 && i < 21;
          const lit = i < litRms;
          const isPeakHold = i === peakIdx && peakPct > 3;
          const activeCls = isGreen
            ? "bg-emerald-400 shadow-[0_0_8px_rgba(52,211,153,0.55)]"
            : isAmber
              ? "bg-amber-400 shadow-[0_0_8px_rgba(251,191,36,0.55)]"
              : "bg-rose-500 shadow-[0_0_9px_rgba(244,63,94,0.75)]";
          const peakCls = isGreen ? "bg-emerald-300/75" : isAmber ? "bg-amber-300/80" : "bg-rose-400/90";
          const dimCls = isGreen ? "bg-white/10" : isAmber ? "bg-white/10" : "bg-rose-950/60";
          return (
            <div
              key={i}
              className={`rounded-[3px] transition-colors duration-75 ${lit ? activeCls : isPeakHold ? peakCls : dimCls}`}
            />
          );
        })}
      </div>
      <div className="flex justify-between text-[9px] font-mono text-white/45 num">
        <span>-66dB</span>
        <span>-51</span>
        <span>-36</span>
        <span className="text-amber-300/90">-26</span>
        <span className="text-rose-400 font-semibold">-14 CLIP</span>
        <span className="text-rose-400 font-semibold">-6</span>
      </div>
    </div>
  );
}

export function HistogramCard({ data }: { data: HistogramData | null }) {
  if (!data) return null;
  const maxVal = Math.max(4, ...data.bins_l, ...data.bins_r, ...data.bins_g, ...data.bins_b);
  const toPath = (bins: number[]) =>
    bins
      .map((v, i) => {
        const x = (i / Math.max(1, bins.length - 1)) * 100;
        const y = 38 - Math.min(36, (v / maxVal) * 35);
        return `${i === 0 ? "M" : "L"}${x.toFixed(1)},${y.toFixed(1)}`;
      })
      .join(" ");

  return (
    <div className="px-4 py-2.5 bg-black/45 text-white/90 border-t border-white/10 flex items-center gap-4">
      <div className="w-40 shrink-0">
        <svg viewBox="0 0 100 40" className="w-full h-10 overflow-visible">
          <path d={`${toPath(data.bins_l)} L100,40 L0,40 Z`} fill="rgba(255,255,255,0.12)" stroke="rgba(255,255,255,0.75)" strokeWidth="1" />
          <path d={toPath(data.bins_r)} fill="none" stroke="rgba(248,113,113,0.85)" strokeWidth="0.9" />
          <path d={toPath(data.bins_g)} fill="none" stroke="rgba(74,222,128,0.85)" strokeWidth="0.9" />
          <path d={toPath(data.bins_b)} fill="none" stroke="rgba(96,165,250,0.85)" strokeWidth="0.9" />
        </svg>
      </div>
      <div className="flex-1 grid grid-cols-2 sm:grid-cols-5 gap-2 text-[11px] font-mono num">
        <div>
          <span className="text-white/45 block text-[10px]">LUMA</span>
          <span>{data.mean_luma.toFixed(0)} / 255</span>
        </div>
        <div>
          <span className="text-white/45 block text-[10px]">FOCUS SCORE</span>
          <span>{data.sharpness.toFixed(0)}</span>
        </div>
        <div>
          <span className="text-white/45 block text-[10px]">HI-CLIP</span>
          <span className={data.clip_hi_pct > 5 ? "text-rose-400 font-bold" : "text-emerald-300"}>
            {data.clip_hi_pct.toFixed(1)}%
          </span>
        </div>
        <div>
          <span className="text-white/45 block text-[10px]">SHADOW FLOOR</span>
          <span className={data.clip_lo_pct > 35 ? "text-amber-300 font-bold" : "text-white/85"}>
            {data.clip_lo_pct.toFixed(1)}%
          </span>
        </div>
        {data.iso_est !== undefined && data.iso_est !== null && (
          <div>
            <span className="text-white/45 block text-[10px]">EST ISO · SCENE</span>
            <span className="text-sky-300">
              {data.iso_est} · {data.scene_label ?? "Balanced"}
            </span>
          </div>
        )}
      </div>
    </div>
  );
}
