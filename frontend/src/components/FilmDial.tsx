import { useEffect, useRef } from "react";
import { ChevronLeft, ChevronRight } from "lucide-react";

interface FilmMeta {
  code: string;
  short: string;
  swatch: string;
}

const FILM_META: Record<string, FilmMeta> = {
  natural: { code: "NAT", short: "Natural", swatch: "#cbd5e1" },
  pixel_hdr: { code: "HDR+", short: "Pixel HDR+", swatch: "#38bdf8" },
  kodak_94: { code: "G94", short: "Gold '94", swatch: "#fbbf24" },
  ccd_2002: { code: "CCD", short: "2002 CCD", swatch: "#22d3ee" },
  ir_noir: { code: "IR9", short: "IR Noir", swatch: "#fb7185" },
  polaroid_fade: { code: "POL", short: "Polaroid", swatch: "#6ee7b7" },
  cyber_teal: { code: "800T", short: "CineStill", swatch: "#2dd4bf" },
  velvia_50: { code: "V50", short: "Velvia '50", swatch: "#a3e635" },
  trix_400: { code: "TX4", short: "Tri-X B&W", swatch: "#f1f5f9" },
  doc_scan: { code: "DOC", short: "Doc Scan", swatch: "#a78bfa" },
  nvg_p43: { code: "NVG", short: "NVG P43", swatch: "#4ade80" },
  wildlife_ir: { code: "W-IR", short: "Wild IR", swatch: "#e2e8f0" },
  flir_thermal: { code: "FLIR", short: "Thermal", swatch: "#fb923c" },
};

interface FilmDialProps {
  presetsList: [string, { label: string; desc: string }][];
  activeKey: string;
  onSelect: (key: string) => void;
  title?: string;
  badge?: string;
  compact?: boolean;
}

export function FilmDial({
  presetsList,
  activeKey,
  onSelect,
  title = "FILM SIMULATION DIAL",
  badge = "Live graded",
  compact = false,
}: FilmDialProps) {
  const railRef = useRef<HTMLDivElement | null>(null);
  const itemRefs = useRef<Record<string, HTMLButtonElement | null>>({});

  const activeIdx = Math.max(
    0,
    presetsList.findIndex(([k]) => k === activeKey),
  );
  const activeEntry = presetsList[activeIdx];
  const activeMeta = (activeEntry && FILM_META[activeEntry[0]]) || {
    code: String(activeIdx + 1).padStart(2, "0"),
    short: activeEntry?.[1].label ?? activeKey,
    swatch: "var(--accent)",
  };

  useEffect(() => {
    const el = itemRefs.current[activeKey];
    if (el) {
      el.scrollIntoView({ behavior: "smooth", block: "nearest", inline: "center" });
    }
  }, [activeKey, presetsList.length]);

  const stepPreset = (delta: number) => {
    if (presetsList.length === 0) return;
    const nextIdx = (activeIdx + delta + presetsList.length) % presetsList.length;
    onSelect(presetsList[nextIdx][0]);
  };

  return (
    <div className={compact ? "space-y-2" : "space-y-2.5"}>
      {/* Header strip + tactile notch steppers */}
      <div className="flex items-center justify-between gap-2">
        <div className="flex items-center gap-2 min-w-0">
          <span className="nova-label mb-0 shrink-0">{title}</span>
          {activeEntry && (
            <span className="inline-flex items-center gap-1.5 rounded-full bg-white/[0.08] border border-white/15 px-2 py-0.5 text-[10px] font-mono text-white/90 truncate">
              <span
                className="h-1.5 w-1.5 rounded-full shrink-0"
                style={{ backgroundColor: activeMeta.swatch, boxShadow: `0 0 8px ${activeMeta.swatch}` }}
              />
              <span className="truncate font-semibold">{activeEntry[1].label}</span>
              <span className="hidden md:inline text-white/40 num">
                {String(activeIdx + 1).padStart(2, "0")}/{presetsList.length}
              </span>
            </span>
          )}
        </div>

        <div className="flex items-center gap-1 shrink-0">
          {badge && !compact && (
            <span className="hidden sm:inline text-[10px] font-mono text-white/40 mr-1">{badge}</span>
          )}
          <button
            type="button"
            disabled={presetsList.length === 0}
            onClick={() => stepPreset(-1)}
            title="Previous film recipe"
            className="nova-seg-btn w-6 h-6 rounded-full"
          >
            <ChevronLeft size={12} />
          </button>
          <button
            type="button"
            disabled={presetsList.length === 0}
            onClick={() => stepPreset(1)}
            title="Next film recipe"
            className="nova-seg-btn w-6 h-6 rounded-full"
          >
            <ChevronRight size={12} />
          </button>
        </div>
      </div>

      {/* Rotary Filmstrip Detent Drum (scroll wheel or click any canister) */}
      <div
        className="nova-dial-housing"
        onWheel={(e) => {
          if (Math.abs(e.deltaY) > 4 || Math.abs(e.deltaX) > 4) {
            e.preventDefault();
            stepPreset((e.deltaY || e.deltaX) > 0 ? 1 : -1);
          }
        }}
      >
        <div className="nova-dial-ruler" aria-hidden="true" />
        <div className="nova-dial-needle" aria-hidden="true" />

        <div ref={railRef} className="nova-dial-rail">
          {presetsList.length === 0
            ? Array.from({ length: 5 }, (_, i) => (
                <div key={i} className="h-11 w-20 shrink-0 rounded-xl bg-white/[0.04] animate-pulse" />
              ))
            : presetsList.map(([key, p], idx) => {
                const active = activeKey === key;
                const meta = FILM_META[key] ?? {
                  code: String(idx + 1).padStart(2, "0"),
                  short: p.label,
                  swatch: "#60b8ff",
                };
                return (
                  <button
                    key={key}
                    ref={(node) => {
                      itemRefs.current[key] = node;
                    }}
                    type="button"
                    onClick={() => onSelect(key)}
                    title={`${p.label}: ${p.desc}`}
                    className={`nova-dial-stop ${active ? "active" : ""}`}
                  >
                    <span className="flex items-center justify-between w-full gap-1.5">
                      <span
                        className="h-1.5 w-3.5 rounded-full"
                        style={{
                          backgroundColor: meta.swatch,
                          opacity: active ? 1 : 0.45,
                          boxShadow: active ? `0 0 10px ${meta.swatch}` : "none",
                        }}
                      />
                      <span className="text-[9px] font-mono font-bold tracking-wider opacity-60 num">
                        {meta.code}
                      </span>
                    </span>
                    <span className="text-[11px] font-semibold leading-tight truncate w-full text-left">
                      {meta.short}
                    </span>
                  </button>
                );
              })}
        </div>
      </div>

      {/* Single-line emulsion note */}
      {activeEntry && (
        <p className="text-[10.5px] text-white/50 truncate px-0.5 leading-tight" title={activeEntry[1].desc}>
          {activeEntry[1].desc}
        </p>
      )}
    </div>
  );
}
