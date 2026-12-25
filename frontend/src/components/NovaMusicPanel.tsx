import { useEffect, useRef, useState } from "react";
import { Activity, Captions, Check, ChevronLeft, ChevronRight, FolderInput, FolderUp, GripVertical, Image as ImageIcon, Maximize2, MoreHorizontal, Music, Pencil, SlidersHorizontal, Trash2, Upload, X, Zap } from "lucide-react";
import {
  extractMusicErr,
  formatMusicTime,
  NOVA_EQ_CHIPS,
  NOVA_EQ_GROUPS,
  trackGradient,
  type NovaMusicController,
} from "../hooks/useNovaMusicController";
import { api } from "../lib/api";
import { triggerHaptic } from "../lib/haptics";
import type { SpeakerStatus } from "../lib/types";
import { AppleMusicScrubber } from "./AppleMusicScrubber";
import { IosGlassSheet } from "./IosGlassSheet";
import type { VizMode } from "./NovaControlCenter";
import { DynamicSpeakerIcon } from "./NovaWidgets";

interface NovaMusicPanelProps {
  music: NovaMusicController;
  speaker: SpeakerStatus | undefined;
  spkReady: boolean | undefined;
  streamActive: boolean;
  vizMode?: VizMode;
  setVizMode?: (m: VizMode) => void;
  hifiPriority?: boolean;
  onToggleHifi?: () => void;
  lyricsEnabled?: boolean;
  onToggleLyrics?: () => void;
  onOpenKaraoke?: () => void;
  onError: (msg: string | null) => void;
  onToast: (msg: string) => void;
}

const MODE_LABELS: Record<VizMode, string> = {
  silk_ribbon: "LIQUID SILK AURORA",
  xo_crimson: "XO EMBER PLASMA",
  chrome_rings: "3D CHROME ORBITALS",
  velvet_bars: "VELVET MIRROR PRISM",
  harmonic: "SIN/COS HARMONICS",
  carrier: "RGB CARRIERS",
  phase: "PHASE QUADRATURE",
  spectrum: "FFT dB SPECTRUM",
  bars_mirror: "MIRROR SPECTRUM",
  spectrogram: "WATERFALL dB×Hz",
  lissajous: "LISSAJOUS CRT XY",
  radial_orb: "RADIAL ORB 360°",
  matrix_3d: "3D SYNTH HORIZON",
  dna_helix: "DUAL DNA HELIX",
};

const SCOPE_OPTS: { key: VizMode; short: string; label: string }[] = [
  { key: "silk_ribbon", short: "Silk", label: "Liquid Silk Aurora" },
  { key: "xo_crimson", short: "XO Glow", label: "XO Ember Plasma" },
  { key: "chrome_rings", short: "Chrome", label: "3D Chrome Orbitals" },
  { key: "velvet_bars", short: "Velvet", label: "Velvet Mirror Prism" },
  { key: "harmonic", short: "Sin/Cos", label: "Sin / Cos Harmonics" },
  { key: "carrier", short: "RGB Wave", label: "RGB Carrier Waves" },
  { key: "phase", short: "Phase XY", label: "Phase Ribbon" },
  { key: "spectrum", short: "FFT dB", label: "FFT dB Glow" },
  { key: "bars_mirror", short: "Mirror", label: "Neon Mirror Bars" },
  { key: "spectrogram", short: "Heatmap", label: "Rolling Spectrogram" },
  { key: "lissajous", short: "Lissajous", label: "Lissajous CRT XY" },
  { key: "radial_orb", short: "Orb 360", label: "Radial Pulse Orb" },
  { key: "matrix_3d", short: "3D Ridge", label: "3D Horizon Ridge" },
  { key: "dna_helix", short: "DNA 2x", label: "Dual DNA Helix" },
];

export function NovaMusicPanel({
  music,
  speaker,
  spkReady,
  streamActive,
  vizMode = "harmonic",
  setVizMode,
  hifiPriority = true,
  onToggleHifi,
  lyricsEnabled = true,
  onToggleLyrics,
  onOpenKaraoke,
  onError,
  onToast,
}: NovaMusicPanelProps) {
  const [pickerOpen, setPickerOpen] = useState(false);
  const [scopeMenuOpen, setScopeMenuOpen] = useState(false);
  const [importMenuOpen, setImportMenuOpen] = useState(false);
  const [eqPopoverOpen, setEqPopoverOpen] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [plNameMode, setPlNameMode] = useState<"new" | "rename" | null>(null);
  const [plNameInput, setPlNameInput] = useState("");
  const [deleteArmed, setDeleteArmed] = useState(false);
  const [editingTrackId, setEditingTrackId] = useState<string | null>(null);
  const [editTrackTitle, setEditTrackTitle] = useState("");
  const [editTrackArtist, setEditTrackArtist] = useState("");
  const [actionSheetTrackIdx, setActionSheetTrackIdx] = useState<number | null>(null);

  // Smooth Apple Music Touch Drag-to-Reorder state
  const [dragIdx, setDragIdx] = useState<number | null>(null);
  const [dragOverIdx, setDragOverIdx] = useState<number | null>(null);
  const [dragDeltaY, setDragDeltaY] = useState(0);
  const dragStartYRef = useRef(0);
  const dragRowHRef = useRef(56);
  const dragIdxRef = useRef<number | null>(null);
  const dragOverRef = useRef<number | null>(null);
  const lastVolRef = useRef(80);
  if (music.volume > 0) lastVolRef.current = music.volume;

  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const folderNewInputRef = useRef<HTMLInputElement | null>(null);
  const folderCurInputRef = useRef<HTMLInputElement | null>(null);
  const coverFolderInputRef = useRef<HTMLInputElement | null>(null);
  const trackCoverInputRef = useRef<{ tid: string } | null>(null);
  const trackCoverFileRef = useRef<HTMLInputElement | null>(null);
  const pickerRef = useRef<HTMLDivElement | null>(null);
  const scopeRef = useRef<HTMLDivElement | null>(null);
  const importMenuRef = useRef<HTMLDivElement | null>(null);
  const eqPopoverRef = useRef<HTMLDivElement | null>(null);
  const plNameInputRef = useRef<HTMLInputElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const spectroRef = useRef<HTMLCanvasElement | null>(null);
  const ridgeHistRef = useRef<number[][]>([]);
  const peakCapsRef = useRef<number[]>(new Array(24).fill(0));
  const barsRef = useRef<number[]>(new Array(16).fill(0));
  const playingRef = useRef(false);
  const delTimerRef = useRef<number | null>(null);

  useEffect(() => {
    const onDocClick = (e: MouseEvent) => {
      if (pickerRef.current && !pickerRef.current.contains(e.target as Node)) {
        setPickerOpen(false);
      }
      if (importMenuRef.current && !importMenuRef.current.contains(e.target as Node)) {
        setImportMenuOpen(false);
      }
    };
    document.addEventListener("click", onDocClick);
    return () => document.removeEventListener("click", onDocClick);
  }, []);

  // Attach non-standard webkitdirectory attribute cleanly to folder inputs
  useEffect(() => {
    [folderNewInputRef.current, folderCurInputRef.current, coverFolderInputRef.current].forEach((el) => {
      if (el) {
        el.setAttribute("webkitdirectory", "");
        el.setAttribute("directory", "");
      }
    });
  }, []);

  // Multi-mode colorful Sin/Cos & dB-vs-Freq Signal Analyzer Canvas
  const isSpkPlaying = Boolean(speaker?.playing && !speaker?.paused);
  useEffect(() => {
    barsRef.current = speaker?.bars && speaker.bars.length === 16 ? speaker.bars : new Array(16).fill(0);
    playingRef.current = isSpkPlaying;
  }, [speaker?.bars, isSpkPlaying]);

  useEffect(() => {
    let raf = 0;
    let phase = 0;
    let lastDraw = 0;

    const syncCanvasDpr = (canvas: HTMLCanvasElement) => {
      const rect = canvas.getBoundingClientRect();
      const cssW = Math.max(240, rect.width || canvas.clientWidth || 440);
      const cssH = Math.max(96, rect.height || canvas.clientHeight || 122);
      const dpr = Math.min(2, window.devicePixelRatio || 1);
      const targetW = Math.round(cssW * dpr);
      const targetH = Math.round(cssH * dpr);
      if (canvas.width !== targetW || canvas.height !== targetH) {
        canvas.width = targetW;
        canvas.height = targetH;
      }
      return { cssW, cssH, dpr };
    };

    const drawScope = (bands: number[], ph: number, live: boolean) => {
      const canvas = canvasRef.current;
      if (!canvas) return;
      const ctx = canvas.getContext("2d");
      if (!ctx) return;

      const { cssW: W, cssH: H, dpr } = syncCanvasDpr(canvas);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

      const padL = 36;
      const padR = 9;
      const padT = 16;
      const padB = 18;
      const pW = Math.max(60, W - padL - padR);
      const pH = Math.max(40, H - padT - padB);
      const cy = padT + pH * 0.5;

      ctx.clearRect(0, 0, W, H);

      const lowAvg = (bands[0] + bands[1] + bands[2] + bands[3]) / 400;
      const midAvg = (bands[4] + bands[5] + bands[6] + bands[7] + bands[8] + bands[9] + bands[10]) / 700;
      const hiAvg = (bands[11] + bands[12] + bands[13] + bands[14] + bands[15]) / 500;
      const peakNorm = Math.max(lowAvg, midAvg, hiAvg);
      const peakDb = live ? Math.round(Math.max(-48, Math.min(0, -44 + 44 * Math.pow(peakNorm, 0.65)))) : -48;

      const low = live ? Math.max(0.14, Math.min(1, lowAvg * 1.35)) : 0.12;
      const mid = live ? Math.max(0.12, Math.min(1, midAvg * 1.45)) : 0.09;
      const hi = live ? Math.max(0.10, Math.min(1, hiAvg * 1.55)) : 0.07;

      const steps = 120;
      ctx.save();
      ctx.beginPath();
      ctx.rect(padL, padT, pW, pH);
      ctx.clip();

      if (vizMode === "silk_ribbon") {
        // Multi-layer velvety iridescent silk aurora ribbons
        ctx.save();
        ctx.globalCompositeOperation = "screen";
        const layers = [
          { amp: low, f: 2.2, spd: 0.7, c1: "rgba(244, 63, 94, 0.52)", c2: "rgba(168, 85, 247, 0.45)", stroke: "#fb7185" },
          { amp: mid, f: 3.6, spd: -1.05, c1: "rgba(56, 189, 248, 0.46)", c2: "rgba(232, 121, 249, 0.44)", stroke: "#38bdf8" },
          { amp: hi, f: 5.4, spd: 1.45, c1: "rgba(251, 191, 36, 0.34)", c2: "rgba(244, 114, 182, 0.40)", stroke: "#f9a8d4" },
        ];
        for (const ly of layers) {
          const fillG = ctx.createLinearGradient(padL, 0, padL + pW, 0);
          fillG.addColorStop(0, ly.c1);
          fillG.addColorStop(1, ly.c2);
          ctx.beginPath();
          for (let s = 0; s <= steps; s++) {
            const u = s / steps;
            const win = Math.sin(u * Math.PI);
            const y = cy - win * ly.amp * Math.sin(u * Math.PI * ly.f + ph * ly.spd) * (pH * 0.46);
            const x = padL + u * pW;
            if (s === 0) ctx.moveTo(x, y);
            else ctx.lineTo(x, y);
          }
          for (let s = steps; s >= 0; s--) {
            const u = s / steps;
            const win = Math.sin(u * Math.PI);
            const y = cy + win * ly.amp * Math.cos(u * Math.PI * (ly.f * 0.85) - ph * ly.spd * 0.8) * (pH * 0.34);
            const x = padL + u * pW;
            ctx.lineTo(x, y);
          }
          ctx.closePath();
          ctx.fillStyle = fillG;
          ctx.fill();
          ctx.strokeStyle = ly.stroke;
          ctx.lineWidth = 1.4;
          ctx.shadowColor = ly.stroke;
          ctx.shadowBlur = 0;
          ctx.stroke();
        }
        ctx.restore();
      } else if (vizMode === "xo_crimson") {
        // After-Hours crimson/violet ember horizon + bass aura glow
        const cx = padL + pW * 0.5;
        const glowR = pW * (0.28 + 0.22 * low);
        const aura = ctx.createRadialGradient(cx, cy, 4, cx, cy, glowR);
        aura.addColorStop(0, `rgba(244, 63, 94, ${(0.22 + low * 0.42).toFixed(2)})`);
        aura.addColorStop(0.5, `rgba(168, 85, 247, ${(0.12 + mid * 0.24).toFixed(2)})`);
        aura.addColorStop(1, "rgba(0,0,0,0)");
        ctx.fillStyle = aura;
        ctx.fillRect(padL, padT, pW, pH);

        for (let pass = 0; pass < 2; pass++) {
          ctx.beginPath();
          for (let s = 0; s <= steps; s++) {
            const u = s / steps;
            const bPos = u * (bands.length - 1);
            const b0 = Math.floor(bPos);
            const b1 = Math.min(bands.length - 1, b0 + 1);
            const bv = live ? (bands[b0] * (1 - (bPos - b0)) + bands[b1] * (bPos - b0)) / 100 : 0.08;
            const env = Math.sin(u * Math.PI);
            const wave =
              bv *
              env *
              Math.sin(u * Math.PI * (pass === 0 ? 7 : 13) + ph * (pass === 0 ? 1.4 : -1.9)) *
              (pH * 0.44);
            const y = cy + (pass === 0 ? wave : -wave * 0.65);
            const x = padL + u * pW;
            if (s === 0) ctx.moveTo(x, y);
            else ctx.lineTo(x, y);
          }
          ctx.strokeStyle = pass === 0 ? "#fb7185" : "#fbbf24";
          ctx.lineWidth = pass === 0 ? 2.1 : 1.3;
          ctx.shadowColor = pass === 0 ? "#f43f5e" : "#f59e0b";
          ctx.shadowBlur = 0;
          ctx.stroke();
        }
      } else if (vizMode === "chrome_rings") {
        // Concentric 3D tilted holographic orbital rings pulsing with low/mid/high
        const cx = padL + pW * 0.5;
        const specs = [
          { r: Math.min(pW, pH) * 0.43 * (0.78 + low * 0.28), tilt: 0.36, rot: ph * 0.16, col: "#fb7185" },
          { r: Math.min(pW, pH) * 0.34 * (0.75 + mid * 0.32), tilt: 0.42, rot: -ph * 0.24, col: "#38bdf8" },
          { r: Math.min(pW, pH) * 0.24 * (0.75 + hi * 0.36), tilt: 0.48, rot: ph * 0.34, col: "#e879f9" },
        ];
        for (const sp of specs) {
          ctx.save();
          ctx.translate(cx, cy);
          ctx.rotate(sp.rot);
          ctx.beginPath();
          ctx.ellipse(0, 0, sp.r * 1.45, sp.r * sp.tilt, 0, 0, Math.PI * 2);
          ctx.strokeStyle = sp.col;
          ctx.lineWidth = 2.0;
          ctx.shadowColor = sp.col;
          ctx.shadowBlur = 0;
          ctx.stroke();
          ctx.restore();
        }
        ctx.beginPath();
        ctx.arc(cx, cy, 4 + low * 8, 0, Math.PI * 2);
        ctx.fillStyle = "#ffffff";
        ctx.shadowColor = "#67e8f9";
        ctx.shadowBlur = 0;
        ctx.fill();
      } else if (vizMode === "velvet_bars") {
        // Sleek glossy glassmorphic spectrum columns with floor reflection
        const nBars = 22;
        const slot = pW / nBars;
        const bw = Math.max(3, slot - 3);
        const floorY = padT + pH * 0.72;
        const caps = peakCapsRef.current;
        for (let b = 0; b < nBars; b++) {
          const u = b / (nBars - 1);
          const bp = u * (bands.length - 1);
          const b0 = Math.floor(bp);
          const b1 = Math.min(bands.length - 1, b0 + 1);
          const v = live ? Math.max(0.06, Math.min(1, ((bands[b0] * (1 - (bp - b0)) + bands[b1] * (bp - b0)) / 100) * 1.15)) : 0.06;
          caps[b] = Math.max(v, caps[b] * 0.91);
          const barH = v * (pH * 0.66);
          const reflH = barH * 0.34;
          const x = padL + b * slot + 1.5;

          const g = ctx.createLinearGradient(0, floorY - barH, 0, floorY);
          g.addColorStop(0, `hsla(${320 - u * 135}, 95%, 70%, 0.96)`);
          g.addColorStop(1, `hsla(${345 - u * 125}, 88%, 50%, 0.72)`);
          ctx.fillStyle = g;
          ctx.beginPath();
          ctx.roundRect(x, floorY - barH, bw, barH, [3, 3, 1, 1]);
          ctx.fill();

          // Soft mirror reflection
          ctx.fillStyle = `hsla(${330 - u * 130}, 90%, 64%, 0.22)`;
          ctx.fillRect(x, floorY + 2, bw, reflH);

          // Glowing floating bead cap
          const capY = floorY - caps[b] * (pH * 0.66) - 3;
          ctx.fillStyle = "rgba(255, 255, 255, 0.9)";
          ctx.fillRect(x, capY, bw, 1.5);
        }
      } else if (vizMode === "spectrogram") {
        // Rolling thermal plasma heatmap (scrollable waterfall across time)
        let spC = spectroRef.current;
        if (!spC) {
          spC = document.createElement("canvas");
          spectroRef.current = spC;
        }
        const iw = Math.max(80, Math.round(pW));
        const ih = Math.max(32, Math.round(pH));
        if (spC.width !== iw || spC.height !== ih) {
          spC.width = iw;
          spC.height = ih;
        }
        const sCtx = spC.getContext("2d");
        if (sCtx) {
          if (live) {
            sCtx.drawImage(spC, -2, 0);
            const sliceH = ih / bands.length;
            for (let b = 0; b < bands.length; b++) {
              const norm = Math.max(0.03, Math.min(1, (bands[b] / 100) * 1.15));
              const hue = Math.round(255 - norm * 215); // deep indigo -> cyan -> emerald -> gold -> coral
              const light = Math.round(14 + norm * 56);
              sCtx.fillStyle = `hsl(${hue}, 95%, ${light}%)`;
              sCtx.fillRect(iw - 2, ih - (b + 1) * sliceH, 2, Math.ceil(sliceH));
            }
          }
          ctx.drawImage(spC, padL, padT, pW, pH);
        }
      } else if (vizMode === "bars_mirror") {
        // Glowing symmetric mirrored EDM/Retina LED spectrum bars with peak caps
        const nBars = 24;
        const barSlot = pW / nBars;
        const barW = Math.max(2, barSlot - 2.2);
        const caps = peakCapsRef.current;
        for (let b = 0; b < nBars; b++) {
          const u = b / (nBars - 1);
          const bPos = u * (bands.length - 1);
          const b0 = Math.floor(bPos);
          const b1 = Math.min(bands.length - 1, b0 + 1);
          const f = bPos - b0;
          const v = live ? Math.max(0.05, Math.min(1, ((bands[b0] * (1 - f) + bands[b1] * f) / 100) * 1.15)) : 0.04;
          caps[b] = Math.max(v, caps[b] * 0.92);
          const halfH = Math.max(1.5, v * (pH * 0.46));
          const x = padL + b * barSlot + 1;
          const grad = ctx.createLinearGradient(0, cy - halfH, 0, cy + halfH);
          const hue = 195 + u * 110;
          grad.addColorStop(0, `hsla(${hue}, 95%, 68%, 0.95)`);
          grad.addColorStop(0.5, `hsla(${hue + 25}, 95%, 58%, 0.9)`);
          grad.addColorStop(1, `hsla(${hue}, 95%, 68%, 0.95)`);
          ctx.fillStyle = grad;
          ctx.beginPath();
          ctx.roundRect(x, cy - halfH, barW, halfH * 2, 2);
          ctx.fill();

          const capH = caps[b] * (pH * 0.46);
          ctx.fillStyle = "rgba(255, 255, 255, 0.85)";
          ctx.fillRect(x, cy - capH - 1.5, barW, 1.5);
          ctx.fillRect(x, cy + capH, barW, 1.5);
        }
      } else if (vizMode === "harmonic") {
        // Multi-frequency Sin & Cos waves + luminous composite waveform
        const drawWave = (fn: (u: number) => number, color: string, width: number, glow: string) => {
          ctx.beginPath();
          for (let s = 0; s <= steps; s++) {
            const u = s / steps;
            const x = padL + u * pW;
            const y = cy - fn(u) * (pH * 0.44);
            if (s === 0) ctx.moveTo(x, y);
            else ctx.lineTo(x, y);
          }
          ctx.strokeStyle = color;
          ctx.lineWidth = width;
          ctx.shadowColor = glow;
          ctx.shadowBlur = 0;
          ctx.stroke();
        };

        drawWave((u) => low * Math.sin(u * Math.PI * 3.0 - ph * 0.8), "rgba(251, 113, 133, 0.78)", 1.25, "rgba(251, 113, 133, 0.7)");
        drawWave((u) => mid * Math.cos(u * Math.PI * 7.5 + ph * 1.35), "rgba(56, 189, 248, 0.88)", 1.35, "rgba(56, 189, 248, 0.75)");
        drawWave((u) => hi * Math.sin(u * Math.PI * 16.0 - ph * 2.2), "rgba(192, 132, 252, 0.76)", 1.15, "rgba(192, 132, 252, 0.7)");

        const compGrad = ctx.createLinearGradient(padL, 0, W - padR, 0);
        compGrad.addColorStop(0, "rgba(251, 113, 133, 0.22)");
        compGrad.addColorStop(0.45, "rgba(56, 189, 248, 0.25)");
        compGrad.addColorStop(1, "rgba(192, 132, 252, 0.22)");
        const sumStroke = ctx.createLinearGradient(padL, 0, W - padR, 0);
        sumStroke.addColorStop(0, "#fb7185");
        sumStroke.addColorStop(0.5, "#67e8f9");
        sumStroke.addColorStop(1, "#e879f9");

        ctx.beginPath();
        for (let s = 0; s <= steps; s++) {
          const u = s / steps;
          const x = padL + u * pW;
          const val =
            0.46 * low * Math.sin(u * Math.PI * 3.0 - ph * 0.8) +
            0.36 * mid * Math.cos(u * Math.PI * 7.5 + ph * 1.35) +
            0.24 * hi * Math.sin(u * Math.PI * 16.0 - ph * 2.2);
          const y = cy - Math.max(-0.98, Math.min(0.98, val)) * (pH * 0.45);
          if (s === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        }
        ctx.save();
        ctx.lineTo(padL + pW, cy);
        ctx.lineTo(padL, cy);
        ctx.closePath();
        ctx.fillStyle = compGrad;
        ctx.fill();
        ctx.restore();
        ctx.strokeStyle = sumStroke as unknown as string;
        ctx.lineWidth = 1.9;
        ctx.shadowColor = "rgba(103, 232, 249, 0.75)";
        ctx.shadowBlur = 0;
        ctx.stroke();
      } else if (vizMode === "carrier") {
        // Three distinct RGB frequency-band modulated carrier waves
        const bandsSpec = [
          { amp: low, f: 4, spd: 0.9, trig: Math.sin, col: "#fb923c", lane: -0.22 },
          { amp: mid, f: 9, spd: -1.4, trig: Math.cos, col: "#38bdf8", lane: 0.0 },
          { amp: hi, f: 18, spd: 2.3, trig: Math.sin, col: "#c084fc", lane: 0.22 },
        ];
        for (const b of bandsSpec) {
          ctx.beginPath();
          const baseCY = cy + b.lane * pH;
          for (let s = 0; s <= steps; s++) {
            const u = s / steps;
            const env = Math.sin(u * Math.PI);
            const y = baseCY - b.amp * env * b.trig(u * Math.PI * b.f + ph * b.spd) * (pH * 0.34);
            const x = padL + u * pW;
            if (s === 0) ctx.moveTo(x, y);
            else ctx.lineTo(x, y);
          }
          ctx.strokeStyle = b.col;
          ctx.lineWidth = 1.75;
          ctx.shadowColor = b.col;
          ctx.shadowBlur = 0;
          ctx.stroke();
        }
      } else if (vizMode === "phase") {
        // Dual quadrature Sin + Cos phase ribbon modulated by live FFT bins
        const grad = ctx.createLinearGradient(padL, 0, W - padR, 0);
        grad.addColorStop(0, "rgba(251, 146, 60, 0.34)");
        grad.addColorStop(0.5, "rgba(56, 189, 248, 0.36)");
        grad.addColorStop(1, "rgba(167, 139, 250, 0.34)");

        const topPts: [number, number][] = [];
        const botPts: [number, number][] = [];
        for (let s = 0; s <= steps; s++) {
          const u = s / steps;
          const bPos = u * (bands.length - 1);
          const b0 = Math.floor(bPos);
          const b1 = Math.min(bands.length - 1, b0 + 1);
          const f = bPos - b0;
          const mag = live ? Math.max(0.12, (bands[b0] * (1 - f) + bands[b1] * f) / 100) : 0.1;
          const sY = cy - mag * Math.sin(u * Math.PI * 10 - ph * 1.4) * (pH * 0.44);
          const cY = cy - mag * Math.cos(u * Math.PI * 10 + ph * 1.1) * (pH * 0.44);
          const x = padL + u * pW;
          topPts.push([x, sY]);
          botPts.push([x, cY]);
        }
        ctx.beginPath();
        topPts.forEach(([x, y], i) => (i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y)));
        for (let i = botPts.length - 1; i >= 0; i--) ctx.lineTo(botPts[i][0], botPts[i][1]);
        ctx.closePath();
        ctx.fillStyle = grad;
        ctx.fill();

        ctx.beginPath();
        topPts.forEach(([x, y], i) => (i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y)));
        ctx.strokeStyle = "#38bdf8";
        ctx.lineWidth = 1.6;
        ctx.shadowColor = "#38bdf8";
        ctx.shadowBlur = 0;
        ctx.stroke();

        ctx.beginPath();
        botPts.forEach(([x, y], i) => (i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y)));
        ctx.strokeStyle = "#f472b6";
        ctx.lineWidth = 1.5;
        ctx.shadowColor = "#f472b6";
        ctx.shadowBlur = 0;
        ctx.stroke();
      } else if (vizMode === "lissajous") {
        // CRT XY harmonic Lissajous figure driven by low/mid/high audio energy
        const rx = pW * 0.43;
        const ry = pH * 0.44;
        const cx = padL + pW * 0.5;
        const aFreq = 2 + Math.round(low * 2);
        const bFreq = 3 + Math.round(hi * 3);
        const lissPts = 220;
        const lg = ctx.createLinearGradient(padL, padT, padL + pW, padT + pH);
        lg.addColorStop(0, "#38bdf8");
        lg.addColorStop(0.5, "#34d399");
        lg.addColorStop(1, "#e879f9");
        ctx.beginPath();
        for (let i = 0; i <= lissPts; i++) {
          const theta = (i / lissPts) * Math.PI * 2;
          const mod = 0.65 + 0.35 * mid;
          const x = cx + Math.sin(aFreq * theta + ph * 0.65) * rx * (0.55 + 0.45 * low);
          const y = cy + Math.cos(bFreq * theta - ph * 0.45) * ry * mod;
          if (i === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        }
        ctx.strokeStyle = lg;
        ctx.lineWidth = 2.0;
        ctx.shadowColor = "rgba(52, 211, 153, 0.85)";
        ctx.shadowBlur = 0;
        ctx.stroke();

        // Inner Lissajous ghost echo
        ctx.beginPath();
        for (let i = 0; i <= lissPts; i++) {
          const theta = (i / lissPts) * Math.PI * 2;
          const x = cx + Math.sin((aFreq + 1) * theta - ph * 0.9) * rx * 0.55 * (0.6 + 0.4 * mid);
          const y = cy + Math.cos((bFreq + 1) * theta + ph * 0.7) * ry * 0.55 * (0.6 + 0.4 * hi);
          if (i === 0) ctx.moveTo(x, y);
          else ctx.lineTo(x, y);
        }
        ctx.strokeStyle = "rgba(192, 132, 252, 0.55)";
        ctx.lineWidth = 1.1;
        ctx.stroke();
      } else if (vizMode === "radial_orb") {
        // 360° Polar reactive spectrum orb + dual shockwave rings
        const cx = padL + pW * 0.5;
        const baseR = Math.min(pW, pH) * 0.21 * (0.9 + 0.35 * low);
        const maxSpike = Math.min(pW, pH) * 0.26;
        const rays = 48;
        ctx.beginPath();
        ctx.arc(cx, cy, baseR * 1.15, 0, Math.PI * 2);
        ctx.strokeStyle = "rgba(56, 189, 248, 0.28)";
        ctx.lineWidth = 1.2;
        ctx.stroke();

        ctx.beginPath();
        for (let r = 0; r <= rays; r++) {
          const ang = (r / rays) * Math.PI * 2 - Math.PI / 2 + ph * 0.18;
          const bPos = ((r % rays) / rays) * (bands.length - 1);
          const b0 = Math.floor(bPos);
          const b1 = Math.min(bands.length - 1, b0 + 1);
          const f = bPos - b0;
          const val = live ? Math.max(0.08, (bands[b0] * (1 - f) + bands[b1] * f) / 100) : 0.08;
          const rad = baseR + val * maxSpike;
          const px = cx + Math.cos(ang) * rad;
          const py = cy + Math.sin(ang) * rad;
          if (r === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        }
        ctx.closePath();
        const og = ctx.createRadialGradient(cx, cy, baseR * 0.2, cx, cy, baseR + maxSpike);
        og.addColorStop(0, "rgba(192, 132, 252, 0.55)");
        og.addColorStop(0.55, "rgba(56, 189, 248, 0.30)");
        og.addColorStop(1, "rgba(251, 113, 133, 0.14)");
        ctx.fillStyle = og;
        ctx.fill();
        ctx.strokeStyle = "#67e8f9";
        ctx.lineWidth = 1.8;
        ctx.shadowColor = "rgba(103, 232, 249, 0.85)";
        ctx.shadowBlur = 0;
        ctx.stroke();

        ctx.beginPath();
        ctx.arc(cx, cy, baseR * 0.52, 0, Math.PI * 2);
        ctx.fillStyle = "rgba(15, 23, 42, 0.85)";
        ctx.fill();
        ctx.strokeStyle = "rgba(244, 114, 182, 0.85)";
        ctx.lineWidth = 1.4;
        ctx.stroke();
      } else if (vizMode === "matrix_3d") {
        // Joy-Division / Synthwave 3D receding frequency horizon ridges
        const hist = ridgeHistRef.current;
        if (live || hist.length === 0) {
          hist.unshift(bands.map((v) => (live ? Math.max(2, v) : 4)));
          if (hist.length > 9) hist.pop();
        }
        const rows = hist.length;
        for (let r = rows - 1; r >= 0; r--) {
          const depth = r / Math.max(1, rows - 1); // 0=front, 1=back
          const yBase = padT + pH * (0.90 - depth * 0.58);
          const xInset = depth * (pW * 0.14);
          const spanW = pW - xInset * 2;
          const x0 = padL + xInset;
          const rowBins = hist[r];
          ctx.beginPath();
          for (let i = 0; i < rowBins.length; i++) {
            const u = i / (rowBins.length - 1);
            const amp = (rowBins[i] / 100) * (pH * 0.42) * (1 - depth * 0.48);
            const px = x0 + u * spanW;
            const py = yBase - amp;
            if (i === 0) ctx.moveTo(px, py);
            else ctx.lineTo(px, py);
          }
          const alpha = 0.25 + (1 - depth) * 0.72;
          const hue = 190 + (1 - depth) * 125;
          ctx.strokeStyle = `hsla(${hue}, 95%, 68%, ${alpha.toFixed(2)})`;
          ctx.lineWidth = r === 0 ? 1.85 : 1.1;
          ctx.shadowColor = r === 0 ? "#67e8f9" : "transparent";
          ctx.shadowBlur = 0;
          ctx.stroke();
        }
      } else if (vizMode === "dna_helix") {
        // Intertwined double-helix strands with frequency-reactive glowing rungs
        const rungs = 20;
        for (let i = 0; i <= rungs; i++) {
          const u = i / rungs;
          const x = padL + u * pW;
          const bIdx = Math.min(bands.length - 1, Math.floor(u * bands.length));
          const amp = live ? 0.35 + 0.65 * (bands[bIdx] / 100) : 0.25;
          const y1 = cy + Math.sin(u * Math.PI * 4.5 + ph * 0.9) * (pH * 0.40 * amp);
          const y2 = cy + Math.sin(u * Math.PI * 4.5 + ph * 0.9 + Math.PI) * (pH * 0.40 * amp);
          const depth = Math.cos(u * Math.PI * 4.5 + ph * 0.9);
          ctx.beginPath();
          ctx.moveTo(x, y1);
          ctx.lineTo(x, y2);
          ctx.strokeStyle = depth >= 0 ? "rgba(103, 232, 249, 0.42)" : "rgba(244, 114, 182, 0.42)";
          ctx.lineWidth = 1.15;
          ctx.stroke();

          ctx.beginPath();
          ctx.arc(x, y1, depth >= 0 ? 2.4 : 1.5, 0, Math.PI * 2);
          ctx.fillStyle = "#38bdf8";
          ctx.fill();

          ctx.beginPath();
          ctx.arc(x, y2, depth < 0 ? 2.4 : 1.5, 0, Math.PI * 2);
          ctx.fillStyle = "#f472b6";
          ctx.fill();
        }
      } else {
        // Vibrant multi-color FFT Spectrum dB Glow Curve
        const pts: [number, number][] = [];
        for (let i = 0; i < bands.length; i++) {
          const u = i / (bands.length - 1);
          const val = live ? Math.max(0.06, Math.min(1, (bands[i] / 100) * 1.15 + 0.05 * Math.sin(ph + i))) : 0.06;
          pts.push([padL + u * pW, padT + pH - val * pH * 0.92]);
        }
        const grad = ctx.createLinearGradient(padL, 0, W - padR, 0);
        grad.addColorStop(0, "rgba(251, 113, 133, 0.45)");
        grad.addColorStop(0.5, "rgba(56, 189, 248, 0.48)");
        grad.addColorStop(1, "rgba(192, 132, 252, 0.48)");
        const lineGrad = ctx.createLinearGradient(padL, 0, W - padR, 0);
        lineGrad.addColorStop(0, "#fb7185");
        lineGrad.addColorStop(0.5, "#38bdf8");
        lineGrad.addColorStop(1, "#c084fc");

        ctx.beginPath();
        pts.forEach(([x, y], i) => {
          if (i === 0) ctx.moveTo(x, y);
          else {
            const [px, py] = pts[i - 1];
            const mx = (px + x) * 0.5;
            ctx.bezierCurveTo(mx, py, mx, y, x, y);
          }
        });
        ctx.save();
        ctx.lineTo(padL + pW, padT + pH);
        ctx.lineTo(padL, padT + pH);
        ctx.closePath();
        ctx.fillStyle = grad;
        ctx.fill();
        ctx.restore();
        ctx.strokeStyle = lineGrad;
        ctx.lineWidth = 1.9;
        ctx.shadowColor = "rgba(56, 189, 248, 0.75)";
        ctx.shadowBlur = 0;
        ctx.stroke();

        pts.forEach(([x, y]) => {
          ctx.beginPath();
          ctx.arc(x, y, 2, 0, Math.PI * 2);
          ctx.fillStyle = "#ffffff";
          ctx.fill();
        });
      }
      ctx.restore();

      // Razor-sharp 1:1 DPR Axis Grid & Labels drawn ON TOP
      ctx.save();
      ctx.strokeStyle = "rgba(255, 255, 255, 0.09)";
      ctx.lineWidth = 1;
      ctx.setLineDash([2, 3]);
      const yStops = [0, 0.5, 1];
      const dbLabels = ["0dB", "-24", "-48"];
      ctx.font = '600 9px ui-monospace, SFMono-Regular, Menlo, Consolas, monospace';
      ctx.textBaseline = "middle";
      ctx.textAlign = "right";
      yStops.forEach((yf, idx) => {
        const y = Math.round(padT + yf * pH) + 0.5;
        ctx.beginPath();
        ctx.moveTo(padL, y);
        ctx.lineTo(W - padR, y);
        ctx.stroke();
        ctx.fillStyle = "rgba(240, 246, 255, 0.80)";
        ctx.fillText(dbLabels[idx], padL - 5, y);
      });

      const fStops = [0, 0.25, 0.5, 0.75, 1];
      const fLabels = ["60Hz", "250", "1k", "4k", "12kHz"];
      ctx.textBaseline = "top";
      fStops.forEach((xf, idx) => {
        const x = Math.round(padL + xf * pW) + 0.5;
        ctx.beginPath();
        ctx.moveTo(x, padT);
        ctx.lineTo(x, padT + pH);
        ctx.stroke();
        ctx.textAlign = idx === 0 ? "left" : idx === fStops.length - 1 ? "right" : "center";
        ctx.fillStyle = "rgba(240, 246, 255, 0.76)";
        ctx.fillText(fLabels[idx], x, padT + pH + 3);
      });

      // Top-right HUD mode + live dB readout
      ctx.font = '700 9px ui-monospace, SFMono-Regular, Menlo, Consolas, monospace';
      ctx.textAlign = "right";
      ctx.textBaseline = "top";
      ctx.fillStyle = live ? "rgba(125, 211, 252, 0.95)" : "rgba(255, 255, 255, 0.55)";
      ctx.fillText(`${MODE_LABELS[vizMode]} · ${live ? `${peakDb} dB` : "STANDBY"}`, W - padR, 2);
      ctx.restore();
    };

    const canvas = canvasRef.current;
    const ro =
      canvas && typeof ResizeObserver !== "undefined"
        ? new ResizeObserver(() => {
            if (!playingRef.current) drawScope(barsRef.current, phase, false);
          })
        : null;
    if (canvas && ro) ro.observe(canvas);

    let inViewport = true;
    const io =
      canvas && typeof IntersectionObserver !== "undefined"
        ? new IntersectionObserver(
            (entries) => {
              inViewport = entries[0]?.isIntersecting ?? true;
            },
            { threshold: 0.05 },
          )
        : null;
    if (canvas && io) io.observe(canvas);

    if (!isSpkPlaying) {
      drawScope(barsRef.current, 0.4, false);
      return () => {
        ro?.disconnect();
        io?.disconnect();
      };
    }

    const renderWave = (ts: number) => {
      raf = requestAnimationFrame(renderWave);
      const modalOpen = Boolean((window as unknown as { __charmNativeModalOpen?: boolean }).__charmNativeModalOpen);
      if (document.hidden || !inViewport || modalOpen || ts - lastDraw < 33) return;
      lastDraw = ts;
      phase += 0.22;
      drawScope(barsRef.current, phase, true);
    };
    raf = requestAnimationFrame(renderWave);
    return () => {
      cancelAnimationFrame(raf);
      ro?.disconnect();
      io?.disconnect();
    };
  }, [isSpkPlaying, vizMode]);

  const commitPlName = async () => {
    const nm = plNameInput.trim();
    if (!nm) {
      plNameInputRef.current?.focus();
      return;
    }
    try {
      if (plNameMode === "new") {
        await music.createPlaylist(nm);
        onToast(`Created playlist "${nm}".`);
      } else if (plNameMode === "rename" && music.activePlaylist) {
        await music.renamePlaylist(music.activePlaylist.id, nm);
      }
      setPlNameMode(null);
      setPlNameInput("");
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Playlist save failed"));
    }
  };

  const handleDeletePlaylist = async () => {
    if (!music.activePlaylist) return;
    if (music.library.playlists.length <= 1) {
      onError("Cannot delete the last playlist.");
      return;
    }
    if (!deleteArmed) {
      setDeleteArmed(true);
      onToast("Tap delete again within 3s to remove playlist.");
      if (delTimerRef.current) window.clearTimeout(delTimerRef.current);
      delTimerRef.current = window.setTimeout(() => setDeleteArmed(false), 3000);
      return;
    }
    setDeleteArmed(false);
    try {
      const deadName = music.activePlaylist.name;
      await music.deletePlaylist(music.activePlaylist.id);
      onToast(`Deleted "${deadName}".`);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Delete failed"));
    }
  };

  const isPlaying = Boolean(speaker?.playing && !speaker?.paused);
  const matchedDur = music.library.tracks.find((t) => t.id === (speaker?.track_id || music.currentTrack?.id))?.duration_s ?? 0;
  const dur = speaker?.duration_s && speaker.duration_s > 0 ? speaker.duration_s : matchedDur || (music.currentTrack?.duration_s ?? 0);
  const rawElapsed = speaker?.elapsed_s ?? 0;
  const [smoothElapsed, setSmoothElapsed] = useState(rawElapsed);
  const snapElapsedRef = useRef<{ base: number; ts: number }>({ base: rawElapsed, ts: performance.now() });
  const seekHoldUntilRef = useRef<number>(0);

  useEffect(() => {
    // Ignore stale in-flight polls for 1.6s right after user scrubs so the bar never jumps backward
    if (performance.now() < seekHoldUntilRef.current) return;
    snapElapsedRef.current = { base: rawElapsed, ts: performance.now() };
    setSmoothElapsed(rawElapsed);
  }, [rawElapsed, speaker?.track_id, isPlaying]);

  useEffect(() => {
    if (!isPlaying) return;
    const id = window.setInterval(() => {
      const snap = snapElapsedRef.current;
      const next = snap.base + Math.max(0, (performance.now() - snap.ts) / 1000);
      setSmoothElapsed(dur > 0 ? Math.min(dur, next) : next);
    }, 100);
    return () => window.clearInterval(id);
  }, [isPlaying, dur]);

  const elapsed = isPlaying ? smoothElapsed : rawElapsed;
  const displayTitle = speaker?.loaded ? speaker.title : music.currentTrack?.name ?? "No track loaded";
  const displayArtist = speaker?.loaded ? speaker.artist ?? "—" : music.currentTrack?.artist ?? "—";

  const activeEqIdx = Math.max(0, NOVA_EQ_CHIPS.findIndex((c) => c.key === music.eqMode));
  const activeEqChip = NOVA_EQ_CHIPS[activeEqIdx] ?? NOVA_EQ_CHIPS[0];
  const stepEq = (dir: -1 | 1) => {
    const nextIdx = (activeEqIdx + dir + NOVA_EQ_CHIPS.length) % NOVA_EQ_CHIPS.length;
    music.changeEq(NOVA_EQ_CHIPS[nextIdx].key);
  };
  const activeScopeIdx = Math.max(0, SCOPE_OPTS.findIndex((s) => s.key === vizMode));
  const activeScopeOpt = SCOPE_OPTS[activeScopeIdx] ?? SCOPE_OPTS[0];
  const stepScope = (dir: -1 | 1) => {
    if (!setVizMode) return;
    const nextIdx = (activeScopeIdx + dir + SCOPE_OPTS.length) % SCOPE_OPTS.length;
    setVizMode(SCOPE_OPTS[nextIdx].key);
  };
  const nowTid = speaker?.loaded ? (speaker.track_id || music.currentTrack?.id) : music.currentTrack?.id;
  const matchedTrack = nowTid ? music.library.tracks.find((t) => t.id === nowTid) : undefined;
  const nowHasCover = Boolean(speaker?.has_cover || matchedTrack?.has_cover || music.currentTrack?.has_cover);
  const nowCoverUrl = nowTid && nowHasCover ? api.musicCoverUrl(nowTid, music.coverVer) : null;

  const handleFolderPick = (files: File[], makeNewAlbum: boolean) => {
    if (!files.length) return;
    const rel = (files[0] as File & { webkitRelativePath?: string }).webkitRelativePath ?? "";
    const folderName = rel.includes("/") ? rel.split("/")[0] : "Imported Album";
    void music.importFiles(files, {
      targetAlbumName: makeNewAlbum ? folderName : null,
      folderName,
    });
  };

  const handleDropImport = async (e: React.DragEvent<HTMLElement>) => {
    e.preventDefault();
    setDragOver(false);
    const items = Array.from(e.dataTransfer.items ?? []);
    const collected: File[] = [];
    let droppedFolder: string | null = null;

    const readEntry = async (entry: FileSystemEntry): Promise<void> => {
      if (entry.isFile) {
        await new Promise<void>((res) => {
          (entry as FileSystemFileEntry).file(
            (f) => {
              collected.push(f);
              res();
            },
            () => res(),
          );
        });
      } else if (entry.isDirectory) {
        if (!droppedFolder) droppedFolder = entry.name;
        const reader = (entry as FileSystemDirectoryEntry).createReader();
        await new Promise<void>((res) => {
          const readBatch = () => {
            reader.readEntries(
              async (entries) => {
                if (!entries.length) {
                  res();
                  return;
                }
                for (const sub of entries) await readEntry(sub);
                readBatch();
              },
              () => res(),
            );
          };
          readBatch();
        });
      }
    };

    const entries = items
      .map((it) => (it as DataTransferItem & { webkitGetAsEntry?: () => FileSystemEntry | null }).webkitGetAsEntry?.())
      .filter((x): x is FileSystemEntry => Boolean(x));

    if (entries.length > 0) {
      for (const en of entries) await readEntry(en);
    } else {
      collected.push(...Array.from(e.dataTransfer.files ?? []));
    }
    if (collected.length > 0) {
      void music.importFiles(collected, {
        targetAlbumName: droppedFolder,
        folderName: droppedFolder,
      });
    }
  };

  const commitTrackRename = async (tid: string) => {
    if (!editTrackTitle.trim()) return;
    try {
      await music.renameTrack(tid, editTrackTitle, editTrackArtist);
      setEditingTrackId(null);
    } catch (e: unknown) {
      onError(extractMusicErr(e, "Failed to rename song"));
    }
  };

  return (
    <section
      className={`nova-music-panel flex-1 min-h-0 relative ${dragOver ? "ring-2 ring-[var(--accent)]" : ""}`}
      onDragOver={(e) => {
        e.preventDefault();
        if (!dragOver) setDragOver(true);
      }}
      onDragLeave={(e) => {
        if (e.currentTarget === e.target) setDragOver(false);
      }}
      onDrop={(e) => void handleDropImport(e)}
    >
      {dragOver && (
        <div className="pointer-events-none absolute inset-0 z-50 bg-black/75 backdrop-blur-md flex flex-col items-center justify-center gap-2 border-2 border-dashed border-[var(--accent)] rounded-[20px]">
          <FolderUp size={28} className="text-[var(--accent)]" />
          <p className="text-xs font-bold text-white">Drop Songs or Folder to Preprocess for ESP32</p>
        </div>
      )}

      {/* NOVA V51 Header Bar */}
      <div className="nv-panel-header">
        <div className="nv-panel-hl">
          <span style={{ color: "#a78bfa", display: "flex", alignItems: "center" }}>
            <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.1" strokeLinecap="round" strokeLinejoin="round">
              <path d="M9 18V5l12-2v13" />
              <circle cx="6" cy="18" r="3" />
              <circle cx="18" cy="16" r="3" />
            </svg>
          </span>
          <h2 className="nv-panel-title">MUSIC</h2>
          <span className={`nv-hw-pill ${spkReady === false ? "off" : ""}`}>
            {spkReady === false ? "OFFLINE" : speaker?.output_target === "esp" ? "ESP32" : "READY"}
          </span>
        </div>
        <div className="nv-panel-hr">
          {onOpenKaraoke && (
            <button
              type="button"
              onClick={onOpenKaraoke}
              className="nv-import-btn flex items-center gap-1"
              title="Open Full-Screen Lyric & Quran Stage"
            >
              <Maximize2 size={10} />
              <span>STAGE</span>
            </button>
          )}
          <button
            type="button"
            disabled={music.busy || !streamActive}
            onClick={() => void music.playDemo()}
            className="nv-import-btn"
            title="Test ESP32-S3 hardware speaker with built-in synth track"
          >
            DEMO
          </button>
          <div className="relative" ref={importMenuRef}>
            <button
              type="button"
              disabled={music.busy}
              onClick={(e) => {
                e.stopPropagation();
                setImportMenuOpen((o) => !o);
              }}
              className="nv-import-btn flex items-center gap-1"
              title="Import individual tracks, folders, or sync album covers"
            >
              <span>{music.importProgress ? `${music.importProgress.done}/${music.importProgress.total}` : "+ IMPORT"}</span>
              <span style={{ opacity: 0.7, fontSize: "9px" }}>▾</span>
            </button>
            {importMenuOpen && (
              <div className="nv-pl-pick-menu" style={{ right: 0, left: "auto", minWidth: 232 }}>
                <button
                  type="button"
                  className="nv-pl-pick-opt flex items-center gap-2"
                  onClick={() => {
                    setImportMenuOpen(false);
                    const native = (window as unknown as { webkit?: { messageHandlers?: { charmPickMedia?: { postMessage: (v: unknown) => void } } } })
                      .webkit?.messageHandlers?.charmPickMedia;
                    if (native) {
                      native.postMessage({ mode: "files", createAlbum: false, playlistId: music.activePlaylist?.id ?? "p_default" });
                    } else {
                      fileInputRef.current?.click();
                    }
                  }}
                >
                  <Upload size={11} /> Select Audio Files…
                </button>
                <button
                  type="button"
                  className="nv-pl-pick-opt flex items-center gap-2"
                  onClick={() => {
                    setImportMenuOpen(false);
                    const native = (window as unknown as { webkit?: { messageHandlers?: { charmPickMedia?: { postMessage: (v: unknown) => void } } } })
                      .webkit?.messageHandlers?.charmPickMedia;
                    if (native) {
                      native.postMessage({ mode: "folder", createAlbum: true, playlistId: music.activePlaylist?.id ?? "p_default" });
                    } else {
                      folderNewInputRef.current?.click();
                    }
                  }}
                >
                  <FolderUp size={11} /> Folder → New Album
                </button>
                <button
                  type="button"
                  className="nv-pl-pick-opt flex items-center gap-2"
                  onClick={() => {
                    setImportMenuOpen(false);
                    const native = (window as unknown as { webkit?: { messageHandlers?: { charmPickMedia?: { postMessage: (v: unknown) => void } } } })
                      .webkit?.messageHandlers?.charmPickMedia;
                    if (native) {
                      native.postMessage({ mode: "folder", createAlbum: false, playlistId: music.activePlaylist?.id ?? "p_default" });
                    } else {
                      folderCurInputRef.current?.click();
                    }
                  }}
                >
                  <FolderInput size={11} /> Folder → "{music.activePlaylist?.name ?? "My Songs"}"
                </button>
                <button
                  type="button"
                  className="nv-pl-pick-opt flex items-center gap-2 text-sky-300 border-t border-white/10 mt-1 pt-1.5"
                  onClick={() => {
                    setImportMenuOpen(false);
                    coverFolderInputRef.current?.click();
                  }}
                >
                  <ImageIcon size={11} /> Sync Covers from Folder…
                </button>
              </div>
            )}
          </div>
          <input
            ref={fileInputRef}
            type="file"
            multiple
            accept="audio/*,video/mp4,.mp3,.mp4,.m4a,.wav,.ogg,.flac,.aac,.opus,.webm"
            onChange={(e) => {
              const files = Array.from(e.target.files ?? []);
              e.target.value = "";
              void music.importFiles(files);
            }}
            style={{ display: "none" }}
          />
          <input
            ref={folderNewInputRef}
            type="file"
            multiple
            onChange={(e) => {
              const files = Array.from(e.target.files ?? []);
              e.target.value = "";
              handleFolderPick(files, true);
            }}
            style={{ display: "none" }}
          />
          <input
            ref={folderCurInputRef}
            type="file"
            multiple
            onChange={(e) => {
              const files = Array.from(e.target.files ?? []);
              e.target.value = "";
              handleFolderPick(files, false);
            }}
            style={{ display: "none" }}
          />
          <input
            ref={coverFolderInputRef}
            type="file"
            multiple
            onChange={(e) => {
              const files = Array.from(e.target.files ?? []);
              e.target.value = "";
              if (files.length > 0) void music.syncCoversFromFolder(files);
            }}
            style={{ display: "none" }}
          />
          <input
            ref={trackCoverFileRef}
            type="file"
            accept="image/*"
            onChange={(e) => {
              const f = e.target.files?.[0];
              const tgt = trackCoverInputRef.current?.tid;
              e.target.value = "";
              if (f && tgt) void music.uploadTrackCover(tgt, f);
            }}
            style={{ display: "none" }}
          />
        </div>
      </div>

      {/* Pinned Deck + Scrollable Playlist */}
      <div className="nv-deck-scroll">
        <div className="nv-now-playing">
          <canvas ref={canvasRef} className="nv-visualizer" aria-hidden="true" />

          <div className="nv-meta">
            <div className="nv-now-thumb" style={{ background: !nowCoverUrl ? trackGradient(displayTitle) : undefined }}>
              {nowCoverUrl ? <img src={nowCoverUrl} alt="" /> : <Music size={14} className="text-white/55" />}
            </div>
            <div className="nv-meta-text">
              <div className="nv-track-title">{music.importingMsg ?? displayTitle}</div>
              <div className="nv-track-artist">{displayArtist}</div>
            </div>
          </div>

          {music.importProgress && (
            <div className="rounded-xl border border-sky-400/35 bg-sky-500/12 px-2.5 py-2 space-y-1.5">
              <div className="flex items-center justify-between gap-2 text-[10px] font-mono text-sky-200">
                <span className="truncate">
                  {music.importProgress.folderName ? `Folder "${music.importProgress.folderName}" · ` : ""}
                  {music.importProgress.done}/{music.importProgress.total} preprocessed:{" "}
                  <b className="text-white">{music.importProgress.currentName}</b>
                </span>
                <div className="flex items-center gap-2 shrink-0">
                  <span className="text-amber-300 font-bold">
                    {music.importProgress.etaSec !== null ? `ETA ~${music.importProgress.etaSec}s` : "Scanning…"}
                  </span>
                  <button
                    type="button"
                    onClick={music.cancelImport}
                    className="rounded bg-rose-500/25 border border-rose-400/40 px-1.5 py-0.5 text-[9px] text-rose-200 hover:bg-rose-500/40 cursor-pointer"
                  >
                    Stop
                  </button>
                </div>
              </div>
              <div className="h-1.5 w-full rounded-full bg-white/10 overflow-hidden">
                <div
                  className="h-full bg-gradient-to-r from-sky-400 to-violet-400 transition-all duration-300"
                  style={{
                    width: `${Math.max(5, Math.round((music.importProgress.done / Math.max(1, music.importProgress.total)) * 100))}%`,
                  }}
                />
              </div>
            </div>
          )}

        {/* Authentic Apple Music Touch-Drag Scrubber */}
        <AppleMusicScrubber
          value={elapsed}
          max={dur}
          disabled={dur <= 0}
          fillClassName="bg-gradient-to-r from-sky-300 via-white to-white"
          leftLabel={formatMusicTime(elapsed)}
          rightLabel={formatMusicTime(dur)}
          formatPreview={(sec) => formatMusicTime(sec)}
          onChangeLive={(sec) => {
            seekHoldUntilRef.current = performance.now() + 1600;
            snapElapsedRef.current = { base: sec, ts: performance.now() };
            setSmoothElapsed(sec);
          }}
          onCommit={(sec) => {
            seekHoldUntilRef.current = performance.now() + 1600;
            snapElapsedRef.current = { base: sec, ts: performance.now() };
            setSmoothElapsed(sec);
            if (!speaker?.loaded && music.activeTracks.length > 0) {
              void music.playTrackIndex(Math.max(0, music.trackIdx)).then(() => {
                window.setTimeout(() => music.seekTo(sec), 250);
              });
            } else {
              music.seekTo(sec);
            }
          }}
        />

        {/* 5-Button Transport Controls */}
        <div className="nv-controls">
          <button type="button" className={`nv-ctrl ${music.shuffleOn ? "active" : ""}`} title="Shuffle" onClick={music.toggleShuffle}>
            <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
              <polyline points="16 3 21 3 21 8" />
              <line x1="4" y1="20" x2="21" y2="3" />
              <polyline points="21 16 21 21 16 21" />
              <line x1="4" y1="4" x2="9" y2="9" />
            </svg>
          </button>

          <button type="button" className="nv-ctrl" title="Previous" disabled={music.activeTracks.length === 0} onClick={music.playPrev}>
            <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
              <polygon points="19,20 9,12 19,4" />
              <line x1="5" y1="19" x2="5" y2="5" stroke="currentColor" strokeWidth="2" />
            </svg>
          </button>

          <button
            type="button"
            className="nv-ctrl nv-ctrl-play"
            disabled={!streamActive || music.busy}
            onClick={() => void music.togglePlayPause()}
            title={isPlaying ? "Pause" : "Play"}
          >
            {isPlaying ? (
              <svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor">
                <rect x="6" y="4" width="4" height="16" />
                <rect x="14" y="4" width="4" height="16" />
              </svg>
            ) : (
              <svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor">
                <polygon points="6,3 20,12 6,21" />
              </svg>
            )}
          </button>

          <button type="button" className="nv-ctrl" title="Next" disabled={music.activeTracks.length === 0} onClick={music.playNext}>
            <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
              <polygon points="5,4 15,12 5,20" />
              <line x1="19" y1="4" x2="19" y2="20" stroke="currentColor" strokeWidth="2" />
            </svg>
          </button>

          <button type="button" className={`nv-ctrl ${music.repeatOn ? "active" : ""}`} title="Repeat" onClick={music.toggleRepeat}>
            <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
              <polyline points="17 1 21 5 17 9" />
              <path d="M3 11V9a4 4 0 0 1 4-4h14" />
              <polyline points="7 23 3 19 7 15" />
              <path d="M21 13v2a4 4 0 0 1-4 4H3" />
            </svg>
          </button>
        </div>

        {/* Apple iOS 26 Clear Liquid Glass Volume Bar */}
        <div className="nv-volume-row">
          <button
            type="button"
            onClick={() => music.changeVolume(music.volume === 0 ? lastVolRef.current || 80 : 0)}
            className="text-white/55 hover:text-white transition cursor-pointer shrink-0 p-0.5"
            title={music.volume === 0 ? "Unmute" : "Mute"}
          >
            <DynamicSpeakerIcon volume={0} muted={music.volume === 0} size={13} />
          </button>
          <AppleMusicScrubber
            value={music.volume}
            max={100}
            fillClassName="bg-gradient-to-r from-sky-300 via-white to-white"
            onChangeLive={(v) => music.changeVolume(Math.round(v))}
            onCommit={(v) => music.changeVolume(Math.round(v))}
            className="flex-1"
          />
          <button
            type="button"
            onClick={() => music.changeVolume(music.volume < 34 ? 50 : music.volume < 67 ? 85 : 100)}
            className="text-white/75 hover:text-white transition cursor-pointer shrink-0 p-0.5 flex items-center gap-1"
            title={`Volume ${music.volume}%`}
          >
            <DynamicSpeakerIcon volume={music.volume} size={15} />
          </button>
        </div>

        {/* Single-Row Scrollable Tactile Liquid Controls Bar (with clean horizontal breathing room, zero clipping) */}
        <div className="nv-eq-row flex-nowrap overflow-x-auto no-scrollbar pr-2">
          <div className="flex items-center gap-1.5 shrink-0 flex-nowrap">
            <div className="nv-eq-stepper" ref={eqPopoverRef}>
              <button
                type="button"
                className="nv-eq-step-btn"
                onClick={() => stepEq(-1)}
                title="Previous EQ preset"
              >
                <ChevronLeft size={12} />
              </button>
              <button
                type="button"
                className="nv-eq-current-btn"
                onClick={(e) => {
                  e.stopPropagation();
                  setScopeMenuOpen(false);
                  setEqPopoverOpen((o) => !o);
                }}
                title="Browse all 18 speaker EQ curves"
              >
                <SlidersHorizontal size={10} />
                <span>{activeEqChip.label}</span>
                <span style={{ opacity: 0.7, fontSize: "9px" }}>▾</span>
              </button>
              <button
                type="button"
                className="nv-eq-step-btn"
                onClick={() => stepEq(1)}
                title="Next EQ preset"
              >
                <ChevronRight size={12} />
              </button>
            </div>

            {setVizMode && (
              <div className="nv-scope-stepper" ref={scopeRef}>
                <button
                  type="button"
                  className="nv-eq-step-btn"
                  onClick={() => stepScope(-1)}
                  title="Previous Audio Signal Scope visualizer"
                >
                  <ChevronLeft size={12} />
                </button>
                <button
                  type="button"
                  className="nv-scope-current-btn"
                  onClick={(e) => {
                    e.stopPropagation();
                    setEqPopoverOpen(false);
                    setScopeMenuOpen((o) => !o);
                  }}
                  title="Choose Audio Signal Scope visualizer (14 modes)"
                >
                  <Activity size={10} />
                  <span>{activeScopeOpt.short}</span>
                  <span style={{ opacity: 0.7, fontSize: "9px" }}>▾</span>
                </button>
                <button
                  type="button"
                  className="nv-eq-step-btn"
                  onClick={() => stepScope(1)}
                  title="Next Audio Signal Scope visualizer"
                >
                  <ChevronRight size={12} />
                </button>
              </div>
            )}
          </div>

          <div className="flex items-center gap-1.5 shrink-0">
            {onToggleLyrics && (
              <button
                type="button"
                onClick={onToggleLyrics}
                title={lyricsEnabled ? "Real-time synced lyrics ON (under Now Playing card)" : "Enable real-time synced lyrics"}
                className={`nv-eq-chip inline-flex items-center gap-1 ${lyricsEnabled ? "active" : ""}`}
              >
                <Captions size={11} />
                <span>CC</span>
              </button>
            )}
            {onToggleHifi && (
              <button
                type="button"
                onClick={onToggleHifi}
                title={hifiPriority ? "Hi-Fi USB Lock ON: pauses hidden camera stream during playback for zero stutter" : "Hi-Fi USB Lock OFF: camera + audio share USB"}
                className={`nv-eq-chip inline-flex items-center gap-1 ${
                  hifiPriority ? "border-emerald-400/45 bg-emerald-500/14 text-emerald-200" : ""
                }`}
              >
                <Zap size={10} />
                <span>{hifiPriority ? "HI-FI" : "SHARE"}</span>
              </button>
            )}
            <span className="nv-eq-divider" aria-hidden="true" />
            <button
              type="button"
              className="nv-eq-chip nv-eq-chip--random"
              title="Randomize playlist order"
              onClick={() => void music.randomizeOrder()}
            >
              ⇄ RND
            </button>
          </div>
        </div>
      </div>

      {/* Playlist Selector Bar (Pinned cleanly above scrollable track list) */}
      <div className="nv-pl-bar">
        <div className={`nv-pl-pick ${pickerOpen ? "open" : ""}`} ref={pickerRef}>
          <button
            type="button"
            className="nv-pl-pick-btn"
            onClick={(e) => {
              e.stopPropagation();
              setPickerOpen((o) => !o);
            }}
          >
            <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M9 18V5l12-2v13" />
              <circle cx="6" cy="18" r="3" />
              <circle cx="18" cy="16" r="3" />
            </svg>
            <span>
              {music.activePlaylist?.name ?? "My Songs"} ({music.activeTracks.length})
            </span>
            <svg width="9" height="9" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round">
              <polyline points="6 9 12 15 18 9" />
            </svg>
          </button>

          {pickerOpen && (
            <div className="nv-pl-pick-menu">
              {music.library.playlists.map((p) => (
                <button
                  key={p.id}
                  type="button"
                  className={`nv-pl-pick-opt ${p.id === music.activePlaylist?.id ? "active" : ""}`}
                  onClick={async () => {
                    setPickerOpen(false);
                    if (p.id === music.activePlaylist?.id) return;
                    await music.switchPlaylist(p.id);
                  }}
                >
                  {p.name} ({p.track_ids.length})
                </button>
              ))}
            </div>
          )}
        </div>

        <div className="flex items-center gap-1 shrink-0">
          <button
            type="button"
            className="nv-pl-btn"
            title="New playlist"
            onClick={() => {
              setPlNameMode("new");
              setPlNameInput("");
              requestAnimationFrame(() => plNameInputRef.current?.focus());
            }}
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round">
              <line x1="12" y1="5" x2="12" y2="19" />
              <line x1="5" y1="12" x2="19" y2="12" />
            </svg>
          </button>
          <button
            type="button"
            className="nv-pl-btn"
            title="Rename playlist"
            onClick={() => {
              setPlNameMode("rename");
              setPlNameInput(music.activePlaylist?.name ?? "");
              requestAnimationFrame(() => plNameInputRef.current?.focus());
            }}
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M11 4H4a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7" />
              <path d="M18.5 2.5a2.121 2.121 0 0 1 3 3L12 15l-4 1 1-4 9.5-9.5z" />
            </svg>
          </button>
          <button
            type="button"
            className={`nv-pl-btn nv-pl-btn--danger ${deleteArmed ? "ring-1 ring-rose-500 text-rose-400" : ""}`}
            title={deleteArmed ? "Click again to delete playlist" : "Delete playlist"}
            onClick={() => void handleDeletePlaylist()}
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <polyline points="3 6 5 6 21 6" />
              <path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6" />
              <path d="M10 11v6" />
              <path d="M14 11v6" />
              <path d="M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2" />
            </svg>
          </button>
        </div>
      </div>

      {/* Inline New / Rename Row */}
      {plNameMode && (
        <div className="nv-pl-name-row">
          <input
            ref={plNameInputRef}
            type="text"
            className="nv-pl-name-input"
            placeholder="Playlist name…"
            maxLength={60}
            value={plNameInput}
            onChange={(e) => setPlNameInput(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                e.preventDefault();
                void commitPlName();
              } else if (e.key === "Escape") {
                e.preventDefault();
                setPlNameMode(null);
              }
            }}
          />
          <button type="button" className="nv-pl-save-btn" onClick={() => void commitPlName()}>
            SAVE
          </button>
          <button type="button" className="nv-pl-cancel-btn" onClick={() => setPlNameMode(null)}>
            ✕
          </button>
        </div>
      )}

      {/* One-click cover sync banner when older imported tracks have no extracted artwork yet */}
      {music.activeTracks.length > 0 && music.activeTracks.every((t) => !t.has_cover) && !music.importProgress && (
        <div className="mx-3 mb-1.5 flex items-center justify-between gap-2 rounded-lg border border-sky-400/20 bg-sky-500/8 px-2.5 py-1.5 text-[11px] text-sky-200/90">
          <span className="truncate">Older imports need artwork sync from your original songs folder</span>
          <button
            type="button"
            onClick={() => coverFolderInputRef.current?.click()}
            className="shrink-0 inline-flex items-center gap-1 rounded-md border border-sky-400/35 bg-sky-500/18 px-2 py-0.5 text-[10px] font-semibold text-sky-100 hover:bg-sky-500/30 transition cursor-pointer"
          >
            <ImageIcon size={11} />
            Sync Covers
          </button>
        </div>
      )}

      {/* Playlist Track List (Clean Apple Music Rows + Smooth Touch Drag-to-Reorder!) */}
      <div className="nv-playlist">
        {music.activeTracks.length === 0 ? (
          <div className="px-4 py-6 text-center text-xs text-slate-400">
            No tracks in "{music.activePlaylist?.name ?? "My Songs"}". Tap <b>+ IMPORT ▾</b> to add songs or a folder.
          </div>
        ) : (
          music.activeTracks.map((t, i) => {
            const isActiveRow = speaker?.track_id === t.id && (speaker?.playing || speaker?.paused);
            const isEditingThis = editingTrackId === t.id;
            const isBeingDragged = dragIdx === i;
            let shiftY = 0;
            if (dragIdx !== null && dragOverIdx !== null && dragIdx !== i) {
              if (dragIdx < dragOverIdx && i > dragIdx && i <= dragOverIdx) {
                shiftY = -dragRowHRef.current;
              } else if (dragIdx > dragOverIdx && i >= dragOverIdx && i < dragIdx) {
                shiftY = dragRowHRef.current;
              }
            }
            return (
              <div
                key={t.id}
                style={{
                  transform: isBeingDragged
                    ? `translate3d(0, ${dragDeltaY.toFixed(1)}px, 0) scale(1.02)`
                    : shiftY !== 0
                      ? `translate3d(0, ${shiftY}px, 0)`
                      : undefined,
                  transition: isBeingDragged ? "none" : "transform 220ms cubic-bezier(0.22, 1, 0.36, 1)",
                  zIndex: isBeingDragged ? 30 : undefined,
                  position: isBeingDragged ? "relative" : undefined,
                }}
              >
                <div
                  onClick={() => {
                    if (!isEditingThis && dragIdx === null) void music.playTrackIndex(i);
                  }}
                  className={`nv-track-item ${isActiveRow ? "playing" : ""} ${
                    isBeingDragged ? "bg-white/[0.12] rounded-2xl shadow-[0_14px_34px_rgba(0,0,0,0.55)] ring-1 ring-white/25" : ""
                  }`}
                >
                  <span className="nv-track-num">{t.is_video ? "▶" : i + 1}</span>
                  <div
                    className="nv-track-thumb"
                    style={{ background: !t.has_cover ? trackGradient(t.name) : undefined }}
                  >
                    {t.has_cover ? (
                      <img src={api.musicCoverUrl(t.id, music.coverVer)} alt="" loading="lazy" />
                    ) : (
                      <Music size={13} className="text-white/55" />
                    )}
                  </div>
                  <div className="flex-1 min-w-0">
                    <div className="nv-track-name" title={`${t.artist !== "—" ? `${t.artist} — ` : ""}${t.name}`}>
                      {t.name}
                    </div>
                    {t.artist && t.artist !== "—" && t.artist !== "iPhone Library" && (
                      <div className="text-[11px] text-white/48 truncate leading-tight mt-0.5">{t.artist}</div>
                    )}
                  </div>
                  {Boolean(t.fav) && <span className="nv-track-fav" title="Favorited">♥</span>}
                  <span className="nv-track-dur">{t.duration_s ? formatMusicTime(t.duration_s) : ""}</span>
                  <button
                    type="button"
                    className="nv-track-act-btn h-7 w-7 flex items-center justify-center rounded-full"
                    title="Track options"
                    onClick={(e) => {
                      e.stopPropagation();
                      triggerHaptic("selection");
                      setActionSheetTrackIdx(i);
                    }}
                  >
                    <MoreHorizontal size={15} />
                  </button>
                  <div
                    role="button"
                    aria-label="Drag to reorder track"
                    title="Drag to reorder"
                    style={{ touchAction: "none" }}
                    onClick={(e) => e.stopPropagation()}
                    onPointerDown={(e) => {
                      e.stopPropagation();
                      const rowEl = (e.currentTarget as HTMLElement).closest(".nv-track-item") as HTMLElement | null;
                      dragRowHRef.current = Math.max(46, rowEl?.getBoundingClientRect().height ?? 56);
                      dragStartYRef.current = e.clientY;
                      dragIdxRef.current = i;
                      dragOverRef.current = i;
                      setDragIdx(i);
                      setDragOverIdx(i);
                      setDragDeltaY(0);
                      triggerHaptic("medium");
                      try {
                        e.currentTarget.setPointerCapture(e.pointerId);
                      } catch {
                        /* ignore */
                      }
                    }}
                    onPointerMove={(e) => {
                      if (dragIdxRef.current === null) return;
                      e.stopPropagation();
                      const dy = e.clientY - dragStartYRef.current;
                      setDragDeltaY(dy);
                      const steps = Math.round(dy / Math.max(40, dragRowHRef.current));
                      const nextIdx = Math.max(0, Math.min(music.activeTracks.length - 1, dragIdxRef.current + steps));
                      if (nextIdx !== dragOverRef.current) {
                        dragOverRef.current = nextIdx;
                        setDragOverIdx(nextIdx);
                        triggerHaptic("selection");
                      }
                    }}
                    onPointerUp={(e) => {
                      if (dragIdxRef.current === null) return;
                      e.stopPropagation();
                      const from = dragIdxRef.current;
                      const to = dragOverRef.current ?? from;
                      dragIdxRef.current = null;
                      dragOverRef.current = null;
                      setDragIdx(null);
                      setDragOverIdx(null);
                      setDragDeltaY(0);
                      try {
                        if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                          e.currentTarget.releasePointerCapture(e.pointerId);
                        }
                      } catch {
                        /* ignore */
                      }
                      if (from !== to) {
                        triggerHaptic("light");
                        void music.reorderTrack(from, to);
                      }
                    }}
                    onPointerCancel={() => {
                      dragIdxRef.current = null;
                      dragOverRef.current = null;
                      setDragIdx(null);
                      setDragOverIdx(null);
                      setDragDeltaY(0);
                    }}
                    className="flex h-8 w-7 items-center justify-center text-white/38 hover:text-white/80 cursor-grab active:cursor-grabbing shrink-0 select-none"
                  >
                    <GripVertical size={15} />
                  </div>
                </div>
                {isEditingThis && (
                  <div
                    className="px-3.5 py-2 bg-white/[0.04] border-y border-white/10 flex items-center gap-1.5"
                    onClick={(e) => e.stopPropagation()}
                  >
                    <input
                      type="text"
                      autoFocus
                      value={editTrackTitle}
                      onChange={(e) => setEditTrackTitle(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") void commitTrackRename(t.id);
                        if (e.key === "Escape") setEditingTrackId(null);
                      }}
                      placeholder="Track title"
                      className="nv-pl-name-input flex-1"
                    />
                    <input
                      type="text"
                      value={editTrackArtist}
                      onChange={(e) => setEditTrackArtist(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") void commitTrackRename(t.id);
                        if (e.key === "Escape") setEditingTrackId(null);
                      }}
                      placeholder="Artist"
                      className="nv-pl-name-input w-24"
                    />
                    <button
                      type="button"
                      onClick={() => void commitTrackRename(t.id)}
                      className="nv-pl-save-btn flex items-center gap-0.5"
                      title="Save track name"
                    >
                      <Check size={11} />
                    </button>
                    <button
                      type="button"
                      onClick={() => setEditingTrackId(null)}
                      className="nv-pl-cancel-btn flex items-center justify-center"
                      title="Cancel"
                    >
                      <X size={11} />
                    </button>
                  </div>
                )}
              </div>
            );
          })
        )}
      </div>
      </div>

      {/* Portal Apple iOS 26 Draggable Glass Sheet: EQ Profiles (Zero Bleed-Through!) */}
      <IosGlassSheet
        open={eqPopoverOpen}
        onClose={() => setEqPopoverOpen(false)}
        title="Speaker Sound EQ"
        subtitle="18 custom sound profiles"
      >
        <div className="space-y-4 pb-2">
          {NOVA_EQ_GROUPS.map((grp) => (
            <div key={grp.group} className="space-y-2">
              <div className="text-[11px] font-semibold uppercase tracking-wider text-white/50">{grp.group}</div>
              <div className="flex flex-wrap gap-2">
                {grp.keys.map((k) => {
                  const chip = NOVA_EQ_CHIPS.find((c) => c.key === k);
                  if (!chip) return null;
                  const active = music.eqMode === k;
                  return (
                    <button
                      key={k}
                      type="button"
                      onClick={() => {
                        triggerHaptic("selection");
                        music.changeEq(k);
                        setEqPopoverOpen(false);
                      }}
                      className={`lg-morph-pill h-9 px-3.5 text-[12px] font-semibold ${active ? "is-active" : ""}`}
                    >
                      {chip.label}
                    </button>
                  );
                })}
              </div>
            </div>
          ))}
        </div>
      </IosGlassSheet>

      {/* Portal Apple iOS 26 Draggable Glass Sheet: Audio Signal Scope / Silk Visualizer */}
      {setVizMode && (
        <IosGlassSheet
          open={scopeMenuOpen}
          onClose={() => setScopeMenuOpen(false)}
          title="Audio Visualizer"
          subtitle={`${SCOPE_OPTS.length} live reactive styles`}
        >
          <div className="grid grid-cols-2 gap-2 pb-2">
            {SCOPE_OPTS.map((opt) => {
              const active = vizMode === opt.key;
              return (
                <button
                  key={opt.key}
                  type="button"
                  onClick={() => {
                    triggerHaptic("selection");
                    setVizMode(opt.key);
                    setScopeMenuOpen(false);
                  }}
                  className={`lg-morph-pill rounded-[16px] h-auto px-3.5 py-2.5 flex flex-col items-start text-left ${
                    active ? "is-active" : ""
                  }`}
                >
                  <span className="text-[13px] font-bold text-white truncate w-full">{opt.short}</span>
                  <span className="text-[10.5px] text-white/55 truncate w-full">{opt.label}</span>
                </button>
              );
            })}
          </div>
        </IosGlassSheet>
      )}

      {/* Portal Apple iOS 26 Draggable Glass Sheet: Per-Track Options */}
      {(() => {
        const idx = actionSheetTrackIdx;
        const tr = idx !== null ? music.activeTracks[idx] : null;
        const otherAlbums = music.library.playlists.filter((p) => p.id !== music.activePlaylist?.id);
        return (
          <IosGlassSheet
            open={Boolean(tr)}
            onClose={() => {
              setActionSheetTrackIdx(null);
            }}
            title={tr?.name ?? "Track"}
            subtitle={tr?.artist && tr.artist !== "—" ? tr.artist : undefined}
          >
            {tr && idx !== null && (
              <div className="space-y-2.5 pb-2">
                <div className="grid grid-cols-2 gap-2">
                  <button
                    type="button"
                    onClick={() => {
                      setActionSheetTrackIdx(null);
                      trackCoverInputRef.current = { tid: tr.id };
                      trackCoverFileRef.current?.click();
                    }}
                    className="lg-morph-pill rounded-[16px] h-11 justify-center gap-2 text-[12.5px] font-semibold"
                  >
                    <ImageIcon size={15} /> Change Cover
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      setActionSheetTrackIdx(null);
                      setEditingTrackId(tr.id);
                      setEditTrackTitle(tr.name);
                      setEditTrackArtist(tr.artist === "—" ? "" : tr.artist);
                    }}
                    className="lg-morph-pill rounded-[16px] h-11 justify-center gap-2 text-[12.5px] font-semibold"
                  >
                    <Pencil size={15} /> Rename
                  </button>
                </div>

                {otherAlbums.length > 0 && (
                  <div className="space-y-1.5 pt-1">
                    <div className="text-[11px] font-semibold uppercase tracking-wider text-white/45">Move to Album</div>
                    <div className="flex flex-wrap gap-2">
                      {otherAlbums.map((al) => (
                        <button
                          key={al.id}
                          type="button"
                          onClick={() => {
                            triggerHaptic("selection");
                            setActionSheetTrackIdx(null);
                            void music.moveTrackToAlbum(tr.id, al.id, false);
                          }}
                          className="lg-morph-pill h-9 px-3.5 text-[12px] font-semibold"
                        >
                          <FolderInput size={13} /> {al.name}
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                <button
                  type="button"
                  onClick={() => {
                    triggerHaptic("warning");
                    setActionSheetTrackIdx(null);
                    void music.removeTrack(idx);
                  }}
                  className="lg-morph-pill rounded-[16px] w-full h-11 justify-center gap-2 text-[13px] font-semibold text-rose-300 border-rose-400/30 bg-rose-500/12 mt-2"
                >
                  <Trash2 size={15} /> Remove Song
                </button>
              </div>
            )}
          </IosGlassSheet>
        );
      })()}
    </section>
  );
}
