import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import {
  Download,
  EyeOff,
  ListMusic,
  Mic,
  MicOff,
  MoreHorizontal,
  Music,
  Palette,
  Pause,
  Play,
  RefreshCw,
  Repeat,
  RotateCcw,
  Search,
  Shuffle,
  SkipBack,
  SkipForward,
  Sparkles,
  Square,
  Upload,
  X,
} from "lucide-react";
import { formatMusicTime, trackGradient, type NovaMusicController } from "../hooks/useNovaMusicController";
import { api } from "../lib/api";
import { triggerHaptic } from "../lib/haptics";
import type { SpeakerEqMode, SpeakerStatus, TrackLyrics } from "../lib/types";
import { AppleMusicScrubber } from "./AppleMusicScrubber";
import { DynamicSpeakerIcon } from "./NovaWidgets";

export type KaraokeSkin =
  | "apple_glow"
  | "paper_editorial"
  | "aurora_silk"
  | "golden_hour"
  | "sakura_drift"
  | "cassette_88"
  | "obsidian_minimal"
  | "liquid_prism"
  | "chrome_y2k"
  | "viral_flash"
  | "tokyo_rain"
  | "starlight_drift"
  | "polaroid_reel"
  | "kinetic_poster"
  | "lyric_web"
  | "quran_noor"
  | "liquid_ink"
  | "retro_vinyl"
  | "neon_karaoke"
  | "ambient_night";

const KARAOKE_SKINS: { key: KaraokeSkin; label: string; desc: string; swatch: string }[] = [
  { key: "apple_glow", label: "XO Velvet", desc: "Apple Music Liquid Sweep + Scroll River", swatch: "linear-gradient(135deg,#f43f5e,#8b5cf6)" },
  { key: "paper_editorial", label: "Paper Editorial", desc: "Warm Fine-Art Ivory Paper + Ink Sweep", swatch: "linear-gradient(135deg,#faf7f0,#d6cbb8,#1c1917)" },
  { key: "aurora_silk", label: "Aurora Silk", desc: "Drifting Northern Lights + Pearl Sweep", swatch: "linear-gradient(135deg,#10b981,#38bdf8,#8b5cf6)" },
  { key: "golden_hour", label: "Golden Hour", desc: "Warm Amber Sunset Glow + Serif Sweep", swatch: "linear-gradient(135deg,#fb923c,#f43f5e,#451a03)" },
  { key: "sakura_drift", label: "Sakura Drift", desc: "Falling Blossom Petals + Twilight Sky", swatch: "linear-gradient(135deg,#fbcfe8,#f472b6,#1e1b4b)" },
  { key: "cassette_88", label: "Cassette 88", desc: "Translucent Hi-Fi Deck + Spinning Reels", swatch: "linear-gradient(135deg,#f59e0b,#27272a,#09090b)" },
  { key: "obsidian_minimal", label: "Obsidian", desc: "Pure OLED Black Keynote + Hairline", swatch: "linear-gradient(135deg,#ffffff,#3f3f46,#000000)" },
  { key: "liquid_prism", label: "Liquid Prism", desc: "iOS 26 Spatial Glass Cards + Caustics", swatch: "linear-gradient(135deg,#38bdf8,#f472b6,#fde047)" },
  { key: "chrome_y2k", label: "Chrome Y2K", desc: "Viral Metallic Chrome + Beat Stomp", swatch: "linear-gradient(135deg,#f8fafc,#94a3b8,#e879f9)" },
  { key: "viral_flash", label: "Viral Flash", desc: "Noir ↔ Cream Paper Editorial Flip", swatch: "linear-gradient(135deg,#111111 50%,#f7f5f0 50%)" },
  { key: "tokyo_rain", label: "Tokyo Rain", desc: "Lo-Fi Raindrop Window + Neon Bokeh", swatch: "linear-gradient(135deg,#0ea5e9,#ec4899,#0f172a)" },
  { key: "starlight_drift", label: "Starlight", desc: "Deep-Space Cosmos + Shooting Stars", swatch: "linear-gradient(135deg,#312e81,#38bdf8,#020617)" },
  { key: "polaroid_reel", label: "Polaroid Reel", desc: "Aesthetic Instant Film + Caption", swatch: "linear-gradient(135deg,#faf8f4,#fb923c,#1f2937)" },
  { key: "kinetic_poster", label: "Keynote", desc: "Swiss Giant Kinetic Poster Slam", swatch: "linear-gradient(135deg,#ef4444,#ffffff,#09090b)" },
  { key: "lyric_web", label: "Lyric Web", desc: "Disassembled Word Spider-Web", swatch: "linear-gradient(135deg,#38bdf8,#a855f7)" },
  { key: "quran_noor", label: "Noor · Verse", desc: "Sacred Gold & Arabic Calligraphy", swatch: "linear-gradient(135deg,#fbbf24,#065f46)" },
  { key: "liquid_ink", label: "Liquid Ink", desc: "3D Word Choreography + Bokeh", swatch: "linear-gradient(135deg,#fb7185,#38bdf8)" },
  { key: "retro_vinyl", label: "Amber Vinyl", desc: "Candlelight Turntable + Serif", swatch: "linear-gradient(135deg,#f59e0b,#451a03)" },
  { key: "neon_karaoke", label: "Neon Pulse", desc: "Word-by-Word Elastic Neon Wave", swatch: "linear-gradient(135deg,#22d3ee,#e879f9)" },
  { key: "ambient_night", label: "After Hours", desc: "A24 Cinema Subtitles + Ember", swatch: "linear-gradient(135deg,#be123c,#18181b)" },
];

const ARABIC_RE = /[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]/;
const INTERLUDE_RE = /^[\s♪♫🎵🎶•·….\-—]+$/;

function isArabicText(s: string | null | undefined): boolean {
  return Boolean(s && ARABIC_RE.test(s));
}

function isInterludeLine(s: string | null | undefined): boolean {
  return Boolean(s && INTERLUDE_RE.test(s));
}

const COMFORT_MODES: { key: SpeakerEqMode; label: string }[] = [
  { key: "flat", label: "FLAT" },
  { key: "karaoke_cut", label: "KARAOKE CUT" },
  { key: "deep_bass", label: "BASS++" },
  { key: "weeknd", label: "XO NIGHT" },
  { key: "lofi_warm", label: "LO-FI" },
  { key: "night_soft", label: "NIGHT SOFT" },
  { key: "acoustic", label: "ACOUSTIC" },
];

const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

function detectPitchHz(buf: Float32Array, sr: number): number | null {
  let rms = 0;
  for (let i = 0; i < buf.length; i++) rms += buf[i] * buf[i];
  rms = Math.sqrt(rms / buf.length);
  if (rms < 0.015) return null;

  const minLag = Math.floor(sr / 900);
  const maxLag = Math.min(buf.length >> 1, Math.floor(sr / 75));
  let bestLag = -1;
  let bestCorr = 0;
  for (let lag = minLag; lag <= maxLag; lag++) {
    let sum = 0;
    let e1 = 0;
    let e2 = 0;
    for (let i = 0; i < buf.length - maxLag; i += 2) {
      const a = buf[i];
      const b = buf[i + lag];
      sum += a * b;
      e1 += a * a;
      e2 += b * b;
    }
    const denom = Math.sqrt(e1 * e2) || 1;
    const norm = sum / denom;
    if (norm > bestCorr) {
      bestCorr = norm;
      bestLag = lag;
    }
  }
  if (bestLag > 0 && bestCorr > 0.72) {
    return sr / bestLag;
  }
  return null;
}

function hzToNote(hz: number | null): string | null {
  if (!hz || hz < 60 || hz > 1200) return null;
  const midi = Math.round(12 * Math.log2(hz / 440) + 69);
  const name = NOTE_NAMES[((midi % 12) + 12) % 12];
  const octave = Math.floor(midi / 12) - 1;
  return `${name}${octave}`;
}

function AmbientMotesCanvas({
  mode,
  energy,
  active,
}: {
  mode: "noor" | "bokeh" | "amber" | "stars" | "rain" | "prism" | "sakura";
  energy: number;
  active: boolean;
}) {
  const cvRef = useRef<HTMLCanvasElement | null>(null);
  const energyRef = useRef(energy);
  energyRef.current = energy;

  useEffect(() => {
    if (!active) return;
    let raf = 0;
    let lastTs = 0;
    const count =
      mode === "bokeh" || mode === "prism"
        ? 16
        : mode === "rain"
          ? 54
          : mode === "stars"
            ? 64
            : mode === "sakura"
              ? 36
              : 34;
    const pts = Array.from({ length: count }, (_, i) => ({
      x: ((i * 73.13) % 100) / 100,
      y: ((i * 41.79) % 100) / 100,
      r:
        mode === "prism"
          ? 44 + (i % 4) * 28
          : mode === "bokeh"
            ? 28 + (i % 5) * 22
            : mode === "rain"
              ? 12 + (i % 5) * 8
              : mode === "sakura"
                ? 3.2 + (i % 4) * 1.4
                : 0.9 + (i % 4) * 0.8,
      vy:
        mode === "rain"
          ? 0.0085 + (i % 6) * 0.0024
          : mode === "sakura"
            ? 0.0011 + (i % 5) * 0.00038
            : mode === "stars"
              ? 0.00012 + (i % 4) * 0.00008
              : (mode === "bokeh" || mode === "prism" ? 0.00016 : 0.00034) * (0.6 + (i % 5) * 0.22),
      vx:
        mode === "rain"
          ? -0.0014
          : mode === "sakura"
            ? -0.00045 - (i % 3) * 0.00016
            : (i % 2 === 0 ? 1 : -1) * (0.00009 + (i % 3) * 0.00006),
      phase: i * 0.85,
      tint: i % 4,
    }));

    const draw = (ts: number) => {
      raf = requestAnimationFrame(draw);
      if (document.hidden || ts - lastTs < 34) return;
      lastTs = ts;
      const cv = cvRef.current;
      if (!cv) return;
      const rect = cv.getBoundingClientRect();
      const w = Math.max(320, Math.round(rect.width * 0.5));
      const h = Math.max(200, Math.round(rect.height * 0.5));
      if (cv.width !== w || cv.height !== h) {
        cv.width = w;
        cv.height = h;
      }
      const ctx = cv.getContext("2d");
      if (!ctx) return;
      ctx.clearRect(0, 0, w, h);
      const e = energyRef.current;
      const t = ts * 0.001;

      ctx.save();
      ctx.globalCompositeOperation = "lighter";

      if (mode === "rain") {
        // Soft neon Tokyo bokeh orbs behind glass
        const bokehColors = [
          "rgba(56, 189, 248, 0.14)",
          "rgba(236, 72, 153, 0.13)",
          "rgba(251, 191, 36, 0.10)",
          "rgba(168, 85, 247, 0.12)",
        ];
        for (let b = 0; b < 8; b++) {
          const bx = (((b * 0.17 + 0.08) + Math.sin(t * 0.25 + b) * 0.02) % 1) * w;
          const by = (0.2 + (b % 3) * 0.26) * h;
          const br = (28 + (b % 4) * 18) * (1 + e * 0.22);
          const g = ctx.createRadialGradient(bx, by, 0, bx, by, br);
          g.addColorStop(0, bokehColors[b % 4]);
          g.addColorStop(1, "rgba(0,0,0,0)");
          ctx.fillStyle = g;
          ctx.beginPath();
          ctx.arc(bx, by, br, 0, Math.PI * 2);
          ctx.fill();
        }
        // Diagonal falling raindrop streaks on glass
        ctx.lineCap = "round";
        for (const p of pts) {
          p.y += p.vy * (1 + e * 0.55);
          p.x += p.vx;
          if (p.y > 1.08) {
            p.y = -0.08;
            p.x = (p.x + 0.37) % 1;
          }
          if (p.x < -0.05) p.x = 1.05;
          const px = p.x * w;
          const py = p.y * h;
          ctx.strokeStyle =
            p.tint === 0
              ? "rgba(186, 230, 253, 0.34)"
              : p.tint === 1
                ? "rgba(251, 207, 232, 0.26)"
                : "rgba(255, 255, 255, 0.22)";
          ctx.lineWidth = p.tint === 0 ? 1.4 : 0.9;
          ctx.beginPath();
          ctx.moveTo(px, py);
          ctx.lineTo(px - p.r * 0.22, py + p.r);
          ctx.stroke();
        }
        ctx.restore();
        return;
      }

      if (mode === "sakura") {
        ctx.globalCompositeOperation = "source-over";
        for (const p of pts) {
          p.y += p.vy * (1 + e * 0.45);
          p.x += p.vx + Math.sin(t * 1.15 + p.phase) * 0.00075;
          if (p.y > 1.06) {
            p.y = -0.06;
            p.x = (p.x + 0.43) % 1;
          }
          if (p.x < -0.06) p.x = 1.06;
          if (p.x > 1.06) p.x = -0.06;
          const px = p.x * w;
          const py = p.y * h;
          const rot = t * (0.6 + p.tint * 0.18) + p.phase;
          const flutter = 0.55 + 0.45 * Math.abs(Math.cos(t * 1.8 + p.phase));
          ctx.save();
          ctx.translate(px, py);
          ctx.rotate(rot);
          ctx.fillStyle =
            p.tint === 0
              ? `rgba(255, 228, 236, ${(0.76 * flutter).toFixed(3)})`
              : p.tint === 1
                ? `rgba(251, 182, 206, ${(0.68 * flutter).toFixed(3)})`
                : p.tint === 2
                  ? `rgba(244, 114, 182, ${(0.44 * flutter).toFixed(3)})`
                  : `rgba(255, 241, 242, ${(0.82 * flutter).toFixed(3)})`;
          ctx.beginPath();
          ctx.ellipse(0, 0, p.r * 1.35, p.r * 0.65 * flutter, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
        }
        ctx.restore();
        return;
      }

      if (mode === "stars") {
        for (const p of pts) {
          p.y -= p.vy * (1 + e * 1.1);
          p.x += p.vx * 0.5;
          if (p.y < -0.02) p.y = 1.02;
          if (p.x < -0.02) p.x = 1.02;
          if (p.x > 1.02) p.x = -0.02;
          const px = p.x * w;
          const py = p.y * h;
          const twinkle = 0.28 + 0.72 * Math.abs(Math.sin(t * (1.1 + p.tint * 0.35) + p.phase));
          const rad = p.r * (1 + e * 0.25);
          ctx.fillStyle =
            p.tint === 0
              ? `rgba(224, 242, 254, ${(0.85 * twinkle).toFixed(3)})`
              : p.tint === 1
                ? `rgba(245, 208, 254, ${(0.72 * twinkle).toFixed(3)})`
                : `rgba(255, 255, 255, ${(0.78 * twinkle).toFixed(3)})`;
          ctx.beginPath();
          ctx.arc(px, py, rad, 0, Math.PI * 2);
          ctx.fill();
        }
        // Occasional gentle shooting meteor
        const meteorCycle = (t * 0.24) % 1;
        if (meteorCycle < 0.16) {
          const mFrac = meteorCycle / 0.16;
          const mx = (0.18 + mFrac * 0.65) * w;
          const my = (0.14 + mFrac * 0.28) * h;
          const grad = ctx.createLinearGradient(mx, my, mx - 54, my - 22);
          grad.addColorStop(0, "rgba(255,255,255,0.85)");
          grad.addColorStop(1, "rgba(56,189,248,0)");
          ctx.strokeStyle = grad;
          ctx.lineWidth = 1.6;
          ctx.beginPath();
          ctx.moveTo(mx, my);
          ctx.lineTo(mx - 54, my - 22);
          ctx.stroke();
        }
        ctx.restore();
        return;
      }

      for (const p of pts) {
        p.y -= p.vy * (1 + e * 1.4);
        p.x += p.vx + Math.sin(t * 0.6 + p.phase) * 0.00012;
        if (p.y < -0.08) {
          p.y = 1.08;
          p.x = (p.x + 0.37) % 1;
        }
        if (p.x < -0.05) p.x = 1.05;
        if (p.x > 1.05) p.x = -0.05;
        const px = p.x * w;
        const py = p.y * h;
        const twinkle = 0.45 + 0.55 * Math.sin(t * 1.5 + p.phase);
        const rad = p.r * (1 + e * 0.28);

        if (mode === "bokeh" || mode === "prism") {
          const g = ctx.createRadialGradient(px, py, 0, px, py, rad);
          const col =
            mode === "prism"
              ? p.tint === 0
                ? `rgba(56, 189, 248, ${(0.16 * twinkle + e * 0.10).toFixed(3)})`
                : p.tint === 1
                  ? `rgba(244, 114, 182, ${(0.14 * twinkle + e * 0.10).toFixed(3)})`
                  : p.tint === 2
                    ? `rgba(253, 224, 71, ${(0.11 * twinkle + e * 0.08).toFixed(3)})`
                    : `rgba(167, 139, 250, ${(0.15 * twinkle + e * 0.10).toFixed(3)})`
              : p.tint === 0
                ? `rgba(244, 63, 94, ${(0.11 * twinkle + e * 0.09).toFixed(3)})`
                : p.tint === 1
                  ? `rgba(56, 189, 248, ${(0.09 * twinkle + e * 0.08).toFixed(3)})`
                  : `rgba(192, 132, 252, ${(0.10 * twinkle + e * 0.08).toFixed(3)})`;
          g.addColorStop(0, col);
          g.addColorStop(1, "rgba(0,0,0,0)");
          ctx.fillStyle = g;
          ctx.beginPath();
          ctx.arc(px, py, rad, 0, Math.PI * 2);
          ctx.fill();
        } else {
          const alpha = (mode === "noor" ? 0.52 : 0.40) * twinkle + e * 0.18;
          const fill =
            mode === "noor"
              ? p.tint === 2
                ? `rgba(110, 231, 183, ${alpha.toFixed(3)})`
                : `rgba(253, 224, 71, ${alpha.toFixed(3)})`
              : `rgba(251, 191, 36, ${alpha.toFixed(3)})`;
          ctx.fillStyle = fill;
          ctx.beginPath();
          ctx.arc(px, py, rad, 0, Math.PI * 2);
          ctx.fill();
        }
      }
      ctx.restore();
    };
    raf = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(raf);
  }, [mode, active]);

  return (
    <canvas
      ref={cvRef}
      className="pointer-events-none absolute inset-0 w-full h-full opacity-90"
      aria-hidden="true"
    />
  );
}

function LyricWebStage({
  words,
  fullText,
  litFloat,
  energy,
  lineKey,
  isPlaying,
  nextText,
  onSeekNext,
}: {
  words: string[];
  fullText: string;
  litFloat: number;
  energy: number;
  lineKey: string;
  isPlaying: boolean;
  nextText: string | null;
  onSeekNext?: () => void;
}) {
  const cvRef = useRef<HTMLCanvasElement | null>(null);
  const energyRef = useRef(energy);
  const litRef = useRef(litFloat);
  energyRef.current = energy;
  litRef.current = litFloat;

  const isAr = isArabicText(fullText);
  const displayWords = useMemo(() => {
    if (isAr) return [fullText];
    return words.length ? words.slice(0, 14) : [fullText];
  }, [words, fullText, isAr]);

  // Deterministic organic disassembled web coordinates (0..1) per lyric line
  const nodes = useMemo(() => {
    let seed = 0;
    for (let i = 0; i < lineKey.length; i++) seed = (seed * 31 + lineKey.charCodeAt(i)) >>> 0;
    const n = displayWords.length;
    if (n <= 1) {
      return [{ word: displayWords[0] ?? "", x: 0.5, y: 0.48, size: "big" as const, phase: 0 }];
    }
    // Distribute left-to-right with organic vertical wave + spiral scatter so words never overlap
    return displayWords.map((word, i) => {
      const frac = n === 1 ? 0.5 : i / (n - 1);
      const colSpan = 0.14 + frac * 0.72;
      const hash = ((seed ^ ((i + 1) * 2654435761)) >>> 0) % 1000;
      const band = i % 3;
      const baseY = band === 0 ? 0.28 : band === 1 ? 0.52 : 0.72;
      const jitterY = ((hash % 100) / 100 - 0.5) * 0.14;
      const jitterX = (((hash / 10) % 100) / 100 - 0.5) * 0.06;
      const x = Math.max(0.11, Math.min(0.89, colSpan + jitterX));
      const y = Math.max(0.18, Math.min(0.80, baseY + jitterY));
      const isKey = word.length >= 6 || i === n - 1 || i === 0;
      return { word, x, y, size: isKey ? ("big" as const) : ("med" as const), phase: i * 1.15 };
    });
  }, [displayWords, lineKey]);

  const nodesRef = useRef(nodes);
  nodesRef.current = nodes;

  useEffect(() => {
    let raf = 0;
    let lastTs = 0;
    const draw = (ts: number) => {
      raf = requestAnimationFrame(draw);
      if (document.hidden || ts - lastTs < 30) return;
      lastTs = ts;
      const cv = cvRef.current;
      if (!cv) return;
      const rect = cv.getBoundingClientRect();
      const w = Math.max(320, Math.round(rect.width));
      const h = Math.max(200, Math.round(rect.height));
      if (cv.width !== w || cv.height !== h) {
        cv.width = w;
        cv.height = h;
      }
      const ctx = cv.getContext("2d");
      if (!ctx) return;
      ctx.clearRect(0, 0, w, h);

      const list = nodesRef.current;
      const e = energyRef.current;
      const lf = litRef.current;
      const t = ts * 0.0014;

      const pts = list.map((nd) => ({
        x: nd.x * w + Math.sin(t + nd.phase) * (5 + e * 9),
        y: nd.y * h + Math.cos(t * 0.85 + nd.phase) * (4 + e * 8),
      }));

      ctx.save();
      ctx.globalCompositeOperation = "lighter";

      // 1) Subtle anchor spider-web threads radiating from edge corners to outer words
      const anchors = [
        { x: 0, y: 0 },
        { x: w, y: 0 },
        { x: 0, y: h },
        { x: w, y: h },
        { x: w * 0.5, y: 0 },
        { x: w * 0.5, y: h },
      ];
      ctx.lineWidth = 0.75;
      for (const a of anchors) {
        let nearest = pts[0];
        let bestD = 1e12;
        for (const p of pts) {
          const d = (p.x - a.x) ** 2 + (p.y - a.y) ** 2;
          if (d < bestD) {
            bestD = d;
            nearest = p;
          }
        }
        if (nearest) {
          const g = ctx.createLinearGradient(a.x, a.y, nearest.x, nearest.y);
          g.addColorStop(0, "rgba(148, 163, 184, 0.02)");
          g.addColorStop(1, "rgba(103, 232, 249, 0.22)");
          ctx.strokeStyle = g;
          ctx.beginPath();
          ctx.moveTo(a.x, a.y);
          ctx.lineTo(nearest.x, nearest.y);
          ctx.stroke();
        }
      }

      // 2) Cross-constellation gossamer filaments between nearby words
      for (let i = 0; i < pts.length; i++) {
        for (let j = i + 2; j < pts.length; j++) {
          const dx = pts[i].x - pts[j].x;
          const dy = pts[i].y - pts[j].y;
          const dist = Math.hypot(dx, dy);
          if (dist < Math.min(w, h) * 0.62) {
            const alpha = (1 - dist / (Math.min(w, h) * 0.62)) * (0.16 + e * 0.14);
            ctx.strokeStyle = `rgba(192, 132, 252, ${alpha.toFixed(3)})`;
            ctx.lineWidth = 0.85;
            ctx.beginPath();
            ctx.moveTo(pts[i].x, pts[i].y);
            ctx.lineTo(pts[j].x, pts[j].y);
            ctx.stroke();
          }
        }
      }

      // 3) Sequential lyric silk spine connecting word[i] -> word[i+1] + glowing traveling pulse
      for (let i = 0; i < pts.length - 1; i++) {
        const a = pts[i];
        const b = pts[i + 1];
        const litEdge = i < lf;
        const g = ctx.createLinearGradient(a.x, a.y, b.x, b.y);
        if (litEdge) {
          g.addColorStop(0, "rgba(244, 114, 182, 0.72)");
          g.addColorStop(1, "rgba(103, 232, 249, 0.82)");
        } else {
          g.addColorStop(0, "rgba(255, 255, 255, 0.14)");
          g.addColorStop(1, "rgba(255, 255, 255, 0.10)");
        }
        ctx.strokeStyle = g;
        ctx.lineWidth = litEdge ? 1.8 : 1.0;
        ctx.beginPath();
        // Slight organic curve on each spider-web thread
        const mx = (a.x + b.x) * 0.5;
        const my = (a.y + b.y) * 0.5 + Math.sin(t * 1.4 + i) * 14;
        ctx.moveTo(a.x, a.y);
        ctx.quadraticCurveTo(mx, my, b.x, b.y);
        ctx.stroke();

        // Racing photon spark along the currently singing thread
        if (lf >= i && lf < i + 1) {
          const u = lf - i;
          const inv = 1 - u;
          const sx = inv * inv * a.x + 2 * inv * u * mx + u * u * b.x;
          const sy = inv * inv * a.y + 2 * inv * u * my + u * u * b.y;
          const rg = ctx.createRadialGradient(sx, sy, 0, sx, sy, 14);
          rg.addColorStop(0, "rgba(255,255,255,0.95)");
          rg.addColorStop(0.4, "rgba(103,232,249,0.75)");
          rg.addColorStop(1, "rgba(244,114,182,0)");
          ctx.fillStyle = rg;
          ctx.beginPath();
          ctx.arc(sx, sy, 14, 0, Math.PI * 2);
          ctx.fill();
        }
      }

      // 4) Glowing anchor pins at each word node
      for (let i = 0; i < pts.length; i++) {
        const p = pts[i];
        const active = i <= lf;
        ctx.fillStyle = active ? "rgba(103, 232, 249, 0.85)" : "rgba(255, 255, 255, 0.25)";
        ctx.beginPath();
        ctx.arc(p.x, p.y, active ? 3.2 + e * 2.2 : 2, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.restore();
    };
    raf = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(raf);
  }, []);

  const activeWordIdx = Math.min(nodes.length - 1, Math.floor(litFloat));

  return (
    <div className="relative w-full h-full min-h-[340px]">
      <canvas ref={cvRef} className="pointer-events-none absolute inset-0 w-full h-full" aria-hidden="true" />
      <div key={lineKey} className="relative w-full h-full">
        {nodes.map((nd, i) => {
          const isCur = i === activeWordIdx && isPlaying;
          const isLit = i <= litFloat;
          return (
            <span
              key={`${lineKey}-${i}-${nd.word}`}
              dir="auto"
              className={`ks-web-node select-none font-black tracking-tight ${
                isAr
                  ? "ks-arabic-script text-4xl sm:text-6xl text-white drop-shadow-[0_0_28px_rgba(103,232,249,0.6)]"
                  : nd.size === "big"
                    ? "text-2xl sm:text-4xl md:text-5xl"
                    : "text-xl sm:text-3xl md:text-4xl"
              }`}
              style={{
                left: `${(nd.x * 100).toFixed(2)}%`,
                top: `${(nd.y * 100).toFixed(2)}%`,
                animationDelay: `${Math.min(i * 55, 440)}ms`,
                color: isCur ? "#ffffff" : isLit ? "rgba(224, 242, 254, 0.92)" : "rgba(255, 255, 255, 0.34)",
                textShadow: isCur
                  ? "0 0 28px rgba(103,232,249,0.95), 0 0 54px rgba(244,114,182,0.75)"
                  : isLit
                    ? "0 0 18px rgba(103,232,249,0.42)"
                    : "none",
                transform: `translate(-50%, -50%) scale(${isCur ? 1.15 : 1})`,
              }}
            >
              {nd.word}
            </span>
          );
        })}
      </div>
      {nextText && (
        <button
          type="button"
          dir="auto"
          onClick={onSeekNext}
          className="absolute bottom-2 left-1/2 -translate-x-1/2 max-w-2xl truncate text-xs sm:text-sm font-mono tracking-wide text-white/38 hover:text-white/85 transition bg-transparent border-0 cursor-pointer"
        >
          NEXT → {nextText}
        </button>
      )}
    </div>
  );
}

interface NovaKaraokeStageProps {
  open: boolean;
  onClose: () => void;
  preferredSkin?: KaraokeSkin | null;
  music: NovaMusicController;
  speaker: SpeakerStatus | undefined;
  streamActive: boolean;
  onToast: (msg: string) => void;
  onError: (msg: string | null) => void;
}

export function NovaKaraokeStage({
  open,
  onClose,
  preferredSkin = null,
  music,
  speaker,
  streamActive,
  onToast,
  onError,
}: NovaKaraokeStageProps) {
  const stageRef = useRef<HTMLDivElement | null>(null);
  const lrcFileRef = useRef<HTMLInputElement | null>(null);
  const lyricsCacheRef = useRef<Map<string, TrackLyrics>>(new Map());
  const lastPollRef = useRef<{ tid: string | null; elapsed: number; ts: number }>({
    tid: null,
    elapsed: 0,
    ts: performance.now(),
  });

  const [skin, setSkin] = useState<KaraokeSkin>(() => {
    try {
      const s = localStorage.getItem("charm_karaoke_skin");
      if (s === "cotodama") return "liquid_ink";
      if (s && KARAOKE_SKINS.some((k) => k.key === s)) return s as KaraokeSkin;
    } catch {
      /* ignore */
    }
    return "apple_glow";
  });
  const [ambientClean, setAmbientClean] = useState(false);
  const [scrollLyricsMode, setScrollLyricsMode] = useState(false);
  const [isFullscreen, setIsFullscreen] = useState(false);
  const [lyricsData, setLyricsData] = useState<TrackLyrics | null>(null);
  const [lyricsLoading, setLyricsLoading] = useState(false);
  const [smoothElapsed, setSmoothElapsed] = useState(0);
  const [searchOpen, setSearchOpen] = useState(false);
  const [searchQuery, setSearchQuery] = useState("");
  const [toolsOpen, setToolsOpen] = useState(false);
  const [stylesOpen, setStylesOpen] = useState(false);
  const [nowClock, setNowClock] = useState(() => new Date());
  const activeLineRef = useRef<HTMLButtonElement | null>(null);
  const userScrollPauseUntilRef = useRef<number>(0);

  // Interactive Apple Music Swipe-Down-to-Dismiss Sheet Gesture
  const [sheetDragY, setSheetDragY] = useState(0);
  const [sheetDragging, setSheetDragging] = useState(false);
  const [sheetDismissing, setSheetDismissing] = useState(false);
  const sheetStartYRef = useRef(0);
  const sheetStartTsRef = useRef(0);

  useEffect(() => {
    if (open) {
      setSheetDragY(0);
      setSheetDragging(false);
      setSheetDismissing(false);
    }
  }, [open]);

  const dismissStageSmooth = useCallback(() => {
    triggerHaptic("light");
    setSheetDismissing(true);
    setSheetDragging(false);
    window.setTimeout(() => {
      onClose();
      setSheetDismissing(false);
      setSheetDragY(0);
    }, 220);
  }, [onClose]);

  const handleHeaderPointerDown = (e: React.PointerEvent<HTMLElement>) => {
    if ((e.target as HTMLElement).closest("button, input, a")) return;
    sheetStartYRef.current = e.clientY;
    sheetStartTsRef.current = performance.now();
    setSheetDragging(true);
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
  };

  const handleHeaderPointerMove = (e: React.PointerEvent<HTMLElement>) => {
    if (!sheetDragging) return;
    const dy = Math.max(0, e.clientY - sheetStartYRef.current);
    setSheetDragY(dy);
  };

  const handleHeaderPointerEnd = (e: React.PointerEvent<HTMLElement>) => {
    if (!sheetDragging) return;
    const dy = Math.max(0, e.clientY - sheetStartYRef.current);
    const dt = Math.max(16, performance.now() - sheetStartTsRef.current);
    const velocity = dy / dt;
    setSheetDragging(false);
    try {
      if (e.currentTarget.hasPointerCapture(e.pointerId)) {
        e.currentTarget.releasePointerCapture(e.pointerId);
      }
    } catch {
      /* ignore */
    }
    if (dy > 110 || (dy > 44 && velocity > 0.55)) {
      dismissStageSmooth();
    } else {
      setSheetDragY(0);
    }
  };

  // Host-Mic Karaoke Singing Engine state
  const [micArmed, setMicArmed] = useState(false);
  const [micRecording, setMicRecording] = useState(false);
  const [micVu, setMicVu] = useState(0);
  const [micNote, setMicNote] = useState<string | null>(null);
  const [micTakeUrl, setMicTakeUrl] = useState<string | null>(null);
  const micStreamRef = useRef<MediaStream | null>(null);
  const audioCtxRef = useRef<AudioContext | null>(null);
  const micRafRef = useRef<number>(0);
  const recorderRef = useRef<MediaRecorder | null>(null);
  const recChunksRef = useRef<BlobPart[]>([]);

  const lastVolRef = useRef(80);
  if (music.volume > 0) lastVolRef.current = music.volume;

  useEffect(() => {
    try {
      localStorage.setItem("charm_karaoke_skin", skin);
    } catch {
      /* ignore */
    }
  }, [skin]);

  const isPlaying = Boolean(speaker?.playing && !speaker?.paused);
  const activeTid = speaker?.loaded ? (speaker.track_id || music.currentTrack?.id) : music.currentTrack?.id;
  const matchedTrack = activeTid ? music.library.tracks.find((t) => t.id === activeTid) : undefined;
  const dur =
    speaker?.duration_s && speaker.duration_s > 0
      ? speaker.duration_s
      : matchedTrack?.duration_s || (music.currentTrack?.duration_s ?? 0);
  const elapsed = speaker?.elapsed_s ?? 0;
  const pct = dur > 0 ? Math.min(100, (smoothElapsed / dur) * 100) : 0;
  const title = speaker?.loaded ? speaker.title : music.currentTrack?.name ?? "No track loaded";
  const artist = speaker?.loaded ? speaker.artist ?? "—" : music.currentTrack?.artist ?? "—";
  const hasCover = Boolean(speaker?.has_cover || matchedTrack?.has_cover || music.currentTrack?.has_cover);
  const coverUrl = activeTid && hasCover ? api.musicCoverUrl(activeTid, music.coverVer) : null;
  const gradient = trackGradient(title);

  const bands = speaker?.bars && speaker.bars.length === 16 ? speaker.bars : [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  const lowEnergy = isPlaying ? (bands[0] + bands[1] + bands[2] + bands[3]) / 400 : 0;
  const midEnergy = isPlaying ? (bands[4] + bands[5] + bands[6] + bands[7]) / 400 : 0;

  useEffect(() => {
    lastPollRef.current = { tid: activeTid ?? null, elapsed, ts: performance.now() };
    setSmoothElapsed(elapsed);
  }, [activeTid, elapsed]);

  useEffect(() => {
    if (!open || !isPlaying) return;
    let raf = 0;
    let lastEmit = 0;
    const tick = (now: number) => {
      raf = requestAnimationFrame(tick);
      if (document.hidden) return;
      if (now - lastEmit < 16) return;
      lastEmit = now;
      const snap = lastPollRef.current;
      const dt = Math.min(1.1, Math.max(0, (performance.now() - snap.ts) / 1000));
      setSmoothElapsed(snap.elapsed + dt);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [open, isPlaying]);

  useEffect(() => {
    if (!open) return;
    const id = window.setInterval(() => setNowClock(new Date()), 15000);
    return () => window.clearInterval(id);
  }, [open]);

  const loadLyricsForTrack = useCallback(async (tid: string, opts?: { refresh?: boolean; q?: string }) => {
    if (!opts?.refresh && !opts?.q) {
      const cached = lyricsCacheRef.current.get(tid);
      if (cached) {
        setLyricsData(cached);
        return;
      }
    }
    setLyricsLoading(true);
    try {
      const res = await api.musicLyrics(tid, opts);
      lyricsCacheRef.current.set(tid, res);
      setLyricsData(res);
    } catch {
      setLyricsData(null);
    } finally {
      setLyricsLoading(false);
    }
  }, []);

  useEffect(() => {
    if (open && preferredSkin) {
      setSkin(preferredSkin);
    }
  }, [open, preferredSkin]);

  useEffect(() => {
    lyricsCacheRef.current.clear();
  }, [music.coverVer]);

  useEffect(() => {
    if (!open || !activeTid) return;
    setSearchOpen(false);
    setSearchQuery("");
    void loadLyricsForTrack(activeTid);
  }, [open, activeTid, music.coverVer, loadLyricsForTrack]);

  // Esc key & Fullscreen sync
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        if (document.fullscreenElement) {
          void document.exitFullscreen().catch(() => {});
        } else if (ambientClean) {
          setAmbientClean(false);
        } else {
          onClose();
        }
      }
    };
    const onFsChange = () => setIsFullscreen(Boolean(document.fullscreenElement));
    document.addEventListener("keydown", onKey);
    document.addEventListener("fullscreenchange", onFsChange);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("fullscreenchange", onFsChange);
    };
  }, [open, ambientClean, onClose]);

  const stopMicHardware = useCallback(() => {
    if (micRafRef.current) {
      cancelAnimationFrame(micRafRef.current);
      micRafRef.current = 0;
    }
    if (recorderRef.current && recorderRef.current.state !== "inactive") {
      try {
        recorderRef.current.stop();
      } catch {
        /* ignore */
      }
    }
    recorderRef.current = null;
    if (micStreamRef.current) {
      micStreamRef.current.getTracks().forEach((tr) => tr.stop());
      micStreamRef.current = null;
    }
    if (audioCtxRef.current) {
      void audioCtxRef.current.close().catch(() => {});
      audioCtxRef.current = null;
    }
    setMicArmed(false);
    setMicRecording(false);
    setMicVu(0);
    setMicNote(null);
  }, []);

  useEffect(() => {
    if (!open) {
      stopMicHardware();
    }
    return () => {
      stopMicHardware();
    };
  }, [open, stopMicHardware]);

  useEffect(() => {
    return () => {
      if (micTakeUrl) URL.revokeObjectURL(micTakeUrl);
    };
  }, [micTakeUrl]);

  const toggleMicArm = async () => {
    if (micArmed) {
      stopMicHardware();
      return;
    }
    if (!navigator.mediaDevices?.getUserMedia) {
      onError("Microphone capture requires HTTPS or localhost in this browser.");
      return;
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: {
          echoCancellation: true,
          noiseSuppression: true,
          autoGainControl: true,
        },
      });
      micStreamRef.current = stream;
      const ctx = new AudioContext();
      audioCtxRef.current = ctx;
      const src = ctx.createMediaStreamSource(stream);
      const analyser = ctx.createAnalyser();
      analyser.fftSize = 2048;
      src.connect(analyser);
      const timeBuf = new Float32Array(analyser.fftSize);
      setMicArmed(true);

      let frameTick = 0;
      const meterLoop = () => {
        if (!micStreamRef.current) return;
        micRafRef.current = requestAnimationFrame(meterLoop);
        frameTick++;
        if (frameTick % 2 !== 0) return;
        analyser.getFloatTimeDomainData(timeBuf);
        let sumSq = 0;
        for (let i = 0; i < timeBuf.length; i++) sumSq += timeBuf[i] * timeBuf[i];
        const rms = Math.sqrt(sumSq / timeBuf.length);
        setMicVu(Math.min(100, Math.round(rms * 360)));
        if (frameTick % 6 === 0) {
          const hz = detectPitchHz(timeBuf, ctx.sampleRate);
          setMicNote(hzToNote(hz));
        }
      };
      meterLoop();
    } catch (e: unknown) {
      onError(e instanceof Error ? `Mic permission error: ${e.message}` : "Could not open host microphone");
    }
  };

  const toggleMicRecord = () => {
    if (!micStreamRef.current) return;
    if (micRecording && recorderRef.current) {
      recorderRef.current.stop();
      setMicRecording(false);
      return;
    }
    try {
      recChunksRef.current = [];
      const rec = new MediaRecorder(micStreamRef.current);
      rec.ondataavailable = (ev) => {
        if (ev.data && ev.data.size > 0) recChunksRef.current.push(ev.data);
      };
      rec.onstop = () => {
        const blob = new Blob(recChunksRef.current, { type: rec.mimeType || "audio/webm" });
        if (blob.size > 256) {
          const nextUrl = URL.createObjectURL(blob);
          setMicTakeUrl((prev) => {
            if (prev) URL.revokeObjectURL(prev);
            return nextUrl;
          });
          onToast("Vocal Karaoke take ready — play back or download below.");
        }
      };
      recorderRef.current = rec;
      rec.start(250);
      setMicRecording(true);
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Could not start mic recorder");
    }
  };

  const adjustOffset = async (deltaOrReset: number, reset = false) => {
    if (!activeTid) return;
    const curOff = lyricsData?.offset_s ?? 0;
    const nextOff = reset ? 0 : Math.round((curOff + deltaOrReset) * 100) / 100;
    try {
      const updated = await api.musicLyricsOffset(activeTid, nextOff);
      lyricsCacheRef.current.set(activeTid, updated);
      setLyricsData(updated);
    } catch {
      /* ignore */
    }
  };

  const handleUploadLrc = async (file: File) => {
    if (!activeTid) return;
    try {
      const updated = await api.musicUploadLyrics(activeTid, file);
      lyricsCacheRef.current.set(activeTid, updated);
      setLyricsData(updated);
      onToast(`Loaded custom lyrics (${updated.lines.length} lines).`);
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Could not parse .lrc file");
    }
  };

  const toggleFullscreen = async () => {
    if (!stageRef.current) return;
    try {
      if (document.fullscreenElement) {
        await document.exitFullscreen();
      } else {
        await stageRef.current.requestFullscreen();
      }
    } catch {
      /* ignore browser block */
    }
  };

  // Synchronized line index + deduplicated context + word-by-word sweep calculation
  const syncView = useMemo(() => {
    const lines = lyricsData?.lines ?? [];
    type LItem = { t: number; text: string; translation?: string; verse_key?: string };
    const empty = {
      idx: -1,
      repeatCount: 1,
      prev2: null as LItem | null,
      prev1: null as LItem | null,
      cur: null as string | null,
      curTranslation: null as string | null,
      curVerseKey: null as string | null,
      next1: null as LItem | null,
      next2: null as LItem | null,
      linePct: 0,
      words: [] as string[],
      litFloat: 0,
    };
    if (!lyricsData?.found || lines.length === 0) {
      return empty;
    }
    if (!lyricsData.synced) {
      const c = lines[0]?.text ?? null;
      const distinctAfter = lines.filter((ln, j) => j > 0 && ln.text.trim().toLowerCase() !== (c ?? "").trim().toLowerCase());
      return {
        idx: 0,
        repeatCount: 1,
        prev2: null,
        prev1: null,
        cur: c,
        curTranslation: lines[0]?.translation ?? null,
        curVerseKey: lines[0]?.verse_key ?? null,
        next1: distinctAfter[0] ?? null,
        next2: distinctAfter[1] ?? null,
        linePct: 100,
        words: (c ?? "").split(/\s+/).filter(Boolean),
        litFloat: 999,
      };
    }
    const offset = Number(lyricsData.offset_s ?? 0);
    const tNow = smoothElapsed + 0.25 + offset;
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].t <= tNow) idx = i;
      else break;
    }
    if (idx < 0) {
      const c = "♪  " + (lines[0]?.text ?? "Intro");
      return {
        idx: -1,
        repeatCount: 1,
        prev2: null,
        prev1: null,
        cur: c,
        curTranslation: lines[0]?.translation ?? null,
        curVerseKey: lines[0]?.verse_key ?? null,
        next1: lines[1] ?? null,
        next2: lines[2] ?? null,
        linePct: 0,
        words: c.split(/\s+/).filter(Boolean),
        litFloat: 0,
      };
    }
    const curText = lines[idx].text;
    const curTranslation = lines[idx].translation ?? null;
    const curVerseKey = lines[idx].verse_key ?? null;
    const curNorm = curText.trim().toLowerCase();
    // Collapse back-to-back identical lines in context so the same lyric never appears stacked twice
    let repeatCount = 1;
    for (let j = idx - 1; j >= 0 && lines[j].text.trim().toLowerCase() === curNorm; j--) {
      repeatCount++;
    }
    const prevUnique: LItem[] = [];
    for (let j = idx - 1; j >= 0 && prevUnique.length < 2; j--) {
      const norm = lines[j].text.trim().toLowerCase();
      if (!norm || norm === curNorm) continue;
      if (prevUnique.length > 0 && prevUnique[prevUnique.length - 1].text.trim().toLowerCase() === norm) continue;
      prevUnique.push(lines[j]);
    }
    const nextUnique: LItem[] = [];
    for (let j = idx + 1; j < lines.length && nextUnique.length < 2; j++) {
      const norm = lines[j].text.trim().toLowerCase();
      if (!norm || norm === curNorm) continue;
      if (nextUnique.length > 0 && nextUnique[nextUnique.length - 1].text.trim().toLowerCase() === norm) continue;
      nextUnique.push(lines[j]);
    }

    const curT = lines[idx].t;
    const nxtT = lines[idx + 1]?.t ?? Math.max(curT + 3.8, dur);
    const span = Math.max(0.6, nxtT - curT);
    const linePct = Math.max(0, Math.min(100, ((tNow - curT) / span) * 100));
    const words = curText.split(/\s+/).filter(Boolean);
    const litFloat = (linePct / 100) * Math.max(1, words.length);
    return {
      idx,
      repeatCount,
      prev2: prevUnique[1] ?? null,
      prev1: prevUnique[0] ?? null,
      cur: curText,
      curTranslation,
      curVerseKey,
      next1: nextUnique[0] ?? null,
      next2: nextUnique[1] ?? null,
      linePct,
      words,
      litFloat,
    };
  }, [lyricsData, smoothElapsed, dur]);

  const isScrollRiverActive = scrollLyricsMode || skin === "apple_glow";

  useEffect(() => {
    if (!open || !isScrollRiverActive || syncView.idx < 0) return;
    if (Date.now() < userScrollPauseUntilRef.current) return;
    activeLineRef.current?.scrollIntoView({ behavior: "smooth", block: "center" });
  }, [open, isScrollRiverActive, syncView.idx]);

  if (!open) return null;

  const isViralPaper =
    skin === "viral_flash" &&
    !isInterludeLine(syncView.cur) &&
    ((syncView.words.length > 0 && syncView.words.length <= 2) || (syncView.idx >= 0 && syncView.idx % 4 === 3));
  const isLightStage = skin === "paper_editorial" || isViralPaper;
  const sheetScale = sheetDragY > 0 ? Math.max(0.95, 1 - sheetDragY / 3800) : 1;

  return createPortal(
    <div
      ref={stageRef}
      style={{
        transform: sheetDismissing
          ? "translate3d(0, 100%, 0)"
          : sheetDragY > 0
            ? `translate3d(0, ${sheetDragY}px, 0) scale(${sheetScale.toFixed(4)})`
            : undefined,
        borderRadius: sheetDragY > 4 ? "32px 32px 0 0" : undefined,
        transition: sheetDragging
          ? "none"
          : "transform 340ms cubic-bezier(0.22, 1, 0.36, 1), border-radius 260ms ease, background-color 300ms ease",
      }}
      className={`ks-stage-sheet fixed inset-0 z-[999] flex flex-col overflow-hidden select-none ${
        isLightStage ? "ks-light-hud" : ""
      } ${
        skin === "paper_editorial"
          ? "ks-paper-sheet"
          : skin === "viral_flash"
            ? isViralPaper
              ? "ks-viral-paper"
              : "ks-viral-noir"
            : skin === "obsidian_minimal"
              ? "bg-[#000000] text-white"
              : skin === "aurora_silk"
                ? "bg-[#040c12] text-white"
                : skin === "golden_hour"
                  ? "bg-[#140909] text-white"
                  : skin === "sakura_drift"
                    ? "bg-[#110c1e] text-white"
                    : skin === "cassette_88"
                      ? "bg-[#0c0b0e] text-white"
                      : skin === "ambient_night"
                        ? "bg-[#040306] text-white"
                        : skin === "retro_vinyl"
                          ? "bg-[#110a06] text-white"
                          : skin === "quran_noor"
                            ? "bg-[#050d0c] text-white"
                            : skin === "starlight_drift"
                              ? "bg-[#020514] text-white"
                              : skin === "tokyo_rain"
                                ? "bg-[#060916] text-white"
                                : skin === "chrome_y2k"
                                  ? "bg-[#090a12] text-white"
                                  : skin === "kinetic_poster"
                                    ? "bg-[#09090b] text-white"
                                    : skin === "polaroid_reel"
                                      ? "bg-[#100d0b] text-white"
                                      : skin === "liquid_prism"
                                        ? "bg-[#080b18] text-white"
                                        : skin === "lyric_web"
                                          ? "bg-[#05060c] text-white"
                                          : "bg-[#07080e] text-white"
      }`}
    >
      {/* Dynamic Skin Backdrops */}
      {coverUrl && (skin === "apple_glow" || skin === "neon_karaoke" || skin === "liquid_ink" || skin === "liquid_prism" || skin === "polaroid_reel") && (
        <div
          className="pointer-events-none absolute inset-0 scale-115 bg-cover bg-center transition-all duration-1000"
          style={{
            backgroundImage: `url("${coverUrl}")`,
            filter:
              skin === "apple_glow"
                ? "blur(74px) saturate(195%) brightness(0.36)"
                : skin === "liquid_prism"
                  ? "blur(82px) saturate(240%) brightness(0.42)"
                  : skin === "polaroid_reel"
                    ? "blur(68px) saturate(160%) brightness(0.28)"
                    : skin === "neon_karaoke"
                      ? "blur(76px) saturate(220%) brightness(0.26)"
                      : "blur(88px) saturate(175%) brightness(0.24)",
          }}
          aria-hidden="true"
        />
      )}
      {!coverUrl &&
        skin !== "ambient_night" &&
        skin !== "quran_noor" &&
        skin !== "viral_flash" &&
        skin !== "lyric_web" &&
        skin !== "starlight_drift" &&
        skin !== "kinetic_poster" &&
        skin !== "paper_editorial" &&
        skin !== "aurora_silk" &&
        skin !== "golden_hour" &&
        skin !== "sakura_drift" &&
        skin !== "cassette_88" &&
        skin !== "obsidian_minimal" && (
          <div className="pointer-events-none absolute inset-0 opacity-45" style={{ background: gradient }} aria-hidden="true" />
        )}
      {skin === "aurora_silk" && (
        <>
          <div
            className="pointer-events-none absolute -inset-16 ks-aurora-ribbon"
            style={{
              background:
                "radial-gradient(ellipse 68% 42% at 28% 34%, rgba(16, 185, 129, 0.28) 0%, transparent 62%), radial-gradient(ellipse 64% 48% at 76% 62%, rgba(56, 189, 248, 0.26) 0%, transparent 64%), radial-gradient(ellipse 52% 40% at 52% 24%, rgba(139, 92, 246, 0.22) 0%, transparent 60%)",
            }}
            aria-hidden="true"
          />
          <div
            className="pointer-events-none absolute -inset-16 ks-aurora-ribbon"
            style={{
              animationDelay: "-5.5s",
              background:
                "radial-gradient(ellipse 58% 36% at 68% 36%, rgba(45, 212, 191, 0.22) 0%, transparent 62%), radial-gradient(ellipse 50% 42% at 24% 72%, rgba(168, 85, 247, 0.18) 0%, transparent 65%)",
            }}
            aria-hidden="true"
          />
        </>
      )}
      {skin === "golden_hour" && (
        <div
          className="pointer-events-none absolute inset-0"
          style={{
            background: `radial-gradient(circle at 50% 78%, rgba(251, 146, 60, ${(0.34 + lowEnergy * 0.18).toFixed(2)}) 0%, rgba(244, 63, 94, 0.20) 36%, rgba(42, 15, 24, 0.92) 78%)`,
          }}
          aria-hidden="true"
        />
      )}
      {skin === "sakura_drift" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background:
                "radial-gradient(circle at 26% 24%, rgba(244, 114, 182, 0.20) 0%, transparent 52%), radial-gradient(circle at 76% 74%, rgba(129, 140, 248, 0.20) 0%, transparent 58%), linear-gradient(180deg, #161028 0%, #1d1230 52%, #130c22 100%)",
            }}
            aria-hidden="true"
          />
          <AmbientMotesCanvas mode="sakura" energy={midEnergy} active={open} />
        </>
      )}
      {skin === "cassette_88" && (
        <div
          className="pointer-events-none absolute inset-0"
          style={{
            background:
              "radial-gradient(circle at 50% 42%, rgba(245, 158, 11, 0.12) 0%, rgba(24, 24, 27, 0.92) 58%, #09090b 100%)",
          }}
          aria-hidden="true"
        />
      )}
      {skin === "liquid_prism" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background: `radial-gradient(circle at 22% 28%, rgba(56,189,248,${(0.26 + lowEnergy * 0.22).toFixed(2)}) 0%, transparent 52%), radial-gradient(circle at 78% 72%, rgba(244,114,182,${(0.24 + midEnergy * 0.20).toFixed(2)}) 0%, transparent 56%)`,
            }}
            aria-hidden="true"
          />
          <AmbientMotesCanvas mode="prism" energy={lowEnergy + midEnergy * 0.5} active={open} />
        </>
      )}
      {skin === "chrome_y2k" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background: `radial-gradient(circle at 50% 45%, rgba(232,121,249,${(0.14 + lowEnergy * 0.28).toFixed(2)}) 0%, rgba(148,163,184,0.12) 42%, rgba(4,5,10,0.96) 80%)`,
            }}
            aria-hidden="true"
          />
          <div className="pointer-events-none absolute inset-0 ks-y2k-scanlines opacity-55" aria-hidden="true" />
        </>
      )}
      {skin === "starlight_drift" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background: `radial-gradient(circle at 50% 42%, rgba(99,102,241,${(0.18 + midEnergy * 0.16).toFixed(2)}) 0%, rgba(14,165,233,0.08) 46%, rgba(2,5,20,0.96) 85%)`,
            }}
            aria-hidden="true"
          />
          <AmbientMotesCanvas mode="stars" energy={midEnergy} active={open} />
        </>
      )}
      {skin === "tokyo_rain" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background: "linear-gradient(180deg, rgba(14,165,233,0.14) 0%, rgba(15,23,42,0.55) 55%, rgba(236,72,153,0.16) 100%)",
            }}
            aria-hidden="true"
          />
          <AmbientMotesCanvas mode="rain" energy={lowEnergy} active={open} />
        </>
      )}
      {skin === "kinetic_poster" && (
        <div
          className="pointer-events-none absolute inset-0 flex items-center justify-center overflow-hidden"
          aria-hidden="true"
        >
          <span
            className="font-mono font-black text-[42vw] leading-none text-white/[0.035] select-none transition-transform duration-150"
            style={{ transform: `scale(${(1 + lowEnergy * 0.08).toFixed(3)})` }}
          >
            {String(Math.max(1, syncView.idx + 1)).padStart(2, "0")}
          </span>
        </div>
      )}
      {skin === "lyric_web" && (
        <div
          className="pointer-events-none absolute inset-0"
          style={{
            background: `radial-gradient(circle at 50% 48%, rgba(56, 189, 248, ${(0.09 + lowEnergy * 0.16).toFixed(2)}) 0%, rgba(168, 85, 247, ${(0.06 + midEnergy * 0.12).toFixed(2)}) 45%, rgba(4, 5, 11, 0.98) 85%)`,
          }}
          aria-hidden="true"
        />
      )}
      {skin === "neon_karaoke" && (
        <div
          className="pointer-events-none absolute inset-0 transition-opacity duration-150"
          style={{
            background: `radial-gradient(circle at 50% 52%, rgba(56, 189, 248, ${(0.12 + lowEnergy * 0.34).toFixed(2)}) 0%, rgba(232, 121, 249, ${(0.08 + midEnergy * 0.24).toFixed(2)}) 42%, transparent 74%)`,
          }}
          aria-hidden="true"
        />
      )}
      {skin === "quran_noor" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background: `radial-gradient(circle at 50% 42%, rgba(245, 196, 81, ${(0.14 + midEnergy * 0.14).toFixed(2)}) 0%, rgba(16, 85, 72, 0.24) 44%, rgba(4, 11, 12, 0.96) 85%)`,
            }}
            aria-hidden="true"
          />
          {/* Subtle 8-Point Sacred Geometric Star Watermark */}
          <svg
            className="pointer-events-none absolute left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2 w-[540px] h-[540px] opacity-[0.045] ks-noor-spin"
            viewBox="0 0 200 200"
            fill="none"
            stroke="#fbbf24"
            strokeWidth="0.7"
            aria-hidden="true"
          >
            <rect x="42" y="42" width="116" height="116" />
            <rect x="42" y="42" width="116" height="116" transform="rotate(45 100 100)" />
            <circle cx="100" cy="100" r="82" />
            <circle cx="100" cy="100" r="58" />
          </svg>
          <AmbientMotesCanvas mode="noor" energy={midEnergy} active={open} />
        </>
      )}
      {skin === "liquid_ink" && (
        <AmbientMotesCanvas mode="bokeh" energy={lowEnergy} active={open} />
      )}
      {skin === "retro_vinyl" && (
        <>
          <div
            className="pointer-events-none absolute inset-0"
            style={{
              background:
                "radial-gradient(circle at 26% 50%, rgba(245, 158, 11, 0.20) 0%, transparent 52%), radial-gradient(circle at 78% 45%, rgba(217, 119, 6, 0.10) 0%, transparent 58%)",
            }}
            aria-hidden="true"
          />
          <AmbientMotesCanvas mode="amber" energy={lowEnergy} active={open} />
        </>
      )}

      {/* Hidden LRC File Picker */}
      <input
        ref={lrcFileRef}
        type="file"
        accept=".lrc,.txt"
        onChange={(e) => {
          const f = e.target.files?.[0];
          e.target.value = "";
          if (f) void handleUploadLrc(f);
        }}
        style={{ display: "none" }}
      />

      {/* Ambient Clean Reveal Corner Pill (Crystal Liquid Glass) */}
      {ambientClean && (
        <div
          className="absolute right-4 z-30 flex items-center gap-2 opacity-40 hover:opacity-100 transition-opacity"
          style={{ top: "calc(env(safe-area-inset-top) + 12px)" }}
        >
          <button
            type="button"
            onClick={() => setAmbientClean(false)}
            className="lg-morph-pill h-9 px-4 text-[11.5px] font-semibold text-white cursor-pointer"
          >
            Show Controls
          </button>
        </div>
      )}

      {/* Top Apple Music iOS 26 Stage Header — Swipe Down Anywhere Here to Dismiss Smoothly */}
      {!ambientClean && (
        <header
          onPointerDown={handleHeaderPointerDown}
          onPointerMove={handleHeaderPointerMove}
          onPointerUp={handleHeaderPointerEnd}
          onPointerCancel={handleHeaderPointerEnd}
          className={`relative z-20 flex flex-col gap-2.5 px-5 sm:px-7 pb-2 touch-none ${
            isLightStage
              ? "bg-gradient-to-b from-stone-900/[0.06] via-transparent to-transparent text-stone-900"
              : "bg-gradient-to-b from-black/32 via-black/10 to-transparent text-white"
          }`}
          style={{ paddingTop: "calc(env(safe-area-inset-top) + 8px)" }}
        >
          {/* Apple Sheet Grabber */}
          <button
            type="button"
            onClick={dismissStageSmooth}
            aria-label="Dismiss Stage"
            className={`mx-auto w-10 h-1 rounded-full transition cursor-pointer border-0 ${
              isLightStage ? "bg-stone-900/25 hover:bg-stone-900/45" : "bg-white/28 hover:bg-white/45"
            }`}
          />

          <div className="flex items-center justify-between gap-3">
            <div className="flex items-center gap-3 min-w-0 flex-1">
              <div
                className={`h-12 w-12 rounded-[14px] overflow-hidden border flex items-center justify-center shrink-0 shadow-[0_8px_24px_rgba(0,0,0,0.28)] ${
                  isLightStage ? "border-stone-900/12" : "border-white/20"
                }`}
                style={{ background: !coverUrl ? gradient : undefined }}
              >
                {coverUrl ? <img src={coverUrl} alt="" className="h-full w-full object-cover" /> : <Music size={18} className="text-white/80" />}
              </div>
              <div className="min-w-0 flex-1">
                <div className={`text-[16px] font-bold truncate tracking-tight leading-snug ${isLightStage ? "text-stone-900" : "text-white"}`}>
                  {title}
                </div>
                <div className={`text-[12.5px] truncate leading-snug ${isLightStage ? "text-stone-600" : "text-white/60"}`}>
                  {artist !== "—" ? artist : lyricsData?.synced ? "Synced Lyrics" : KARAOKE_SKINS.find((s) => s.key === skin)?.label ?? "Stage"}
                </div>
              </div>
            </div>

            <div className="flex items-center gap-2 shrink-0">
              <button
                type="button"
                onClick={() => {
                  triggerHaptic("selection");
                  setToolsOpen((o) => !o);
                  setStylesOpen(false);
                }}
                className={`lg-morph-pill h-9 w-9 justify-center p-0 ${toolsOpen || micArmed ? "is-active" : ""}`}
                title="Lyrics, Sound EQ & Sing Mic"
              >
                <MoreHorizontal size={17} />
              </button>
              <button
                type="button"
                onClick={dismissStageSmooth}
                title="Close Stage"
                className="lg-morph-pill h-9 w-9 justify-center p-0"
              >
                <X size={17} />
              </button>
            </div>
          </div>
        </header>
      )}

      {/* Center Choreographed Lyric / Quran Verse Stage (Tap open canvas to toggle pure Isolated Zen Mode!) */}
      <main
        onClick={(e) => {
          if ((e.target as HTMLElement).closest("button, input, a")) return;
          setAmbientClean((v) => !v);
        }}
        className="relative z-10 flex-1 min-h-0 flex items-center justify-center px-4 sm:px-10 py-3 overflow-hidden"
      >
        {scrollLyricsMode && skin !== "apple_glow" ? (
          /* Universal Scrollable Tap-to-Seek Lyrics Mode — works over ANY of the 14 Stage Themes! */
          <div className="w-full h-full max-w-4xl flex flex-col items-center justify-center overflow-hidden">
            {lyricsLoading && !lyricsData ? (
              <div className="text-xl text-white/65 animate-pulse font-semibold">Syncing live lyrics…</div>
            ) : lyricsData?.lines && lyricsData.lines.length > 0 ? (
              <div
                onTouchStart={() => {
                  userScrollPauseUntilRef.current = Date.now() + 4000;
                }}
                onWheel={() => {
                  userScrollPauseUntilRef.current = Date.now() + 4000;
                }}
                className="w-full h-full overflow-y-auto no-scrollbar px-2 sm:px-6 py-[26vh] space-y-5"
                style={{
                  WebkitMaskImage: "linear-gradient(180deg, transparent 0%, #000 16%, #000 84%, transparent 100%)",
                  maskImage: "linear-gradient(180deg, transparent 0%, #000 16%, #000 84%, transparent 100%)",
                }}
              >
                {lyricsData.lines.map((ln, li) => {
                  const dist = Math.abs(li - syncView.idx);
                  const isCur = li === syncView.idx;
                  const isPast = li < syncView.idx;
                  const isAr = isArabicText(ln.text);
                  const isGold = skin === "quran_noor" || skin === "retro_vinyl";
                  const isChrome = skin === "chrome_y2k";
                  const isPrism = skin === "liquid_prism";
                  return (
                    <button
                      key={`univ-${li}-${ln.t}`}
                      ref={isCur ? activeLineRef : undefined}
                      type="button"
                      dir="auto"
                      onClick={(e) => {
                        e.stopPropagation();
                        triggerHaptic("selection");
                        userScrollPauseUntilRef.current = 0;
                        void music.seekTo(ln.t);
                      }}
                      style={{
                        opacity: isCur ? 1 : dist === 1 ? (isPast ? 0.36 : 0.56) : dist === 2 ? 0.26 : 0.14,
                        transform: isCur ? "translate3d(0, 0, 0) scale(1.02)" : "translate3d(0, 0, 0) scale(0.975)",
                        willChange: "transform, opacity",
                      }}
                      className={`block w-full text-left border-0 cursor-pointer transition-[transform,opacity] duration-300 ease-out origin-left ${
                        isPrism && isCur
                          ? "ks-prism-card rounded-[24px] px-5 py-4"
                          : "bg-transparent px-1 py-1"
                      } ${isAr ? "ks-arabic-script text-right origin-right" : ""}`}
                    >
                      <span
                        style={
                          isCur && !isAr && !isChrome
                            ? ({
                                "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                                "--sweep-lit": isLightStage ? "#1c1917" : isGold ? "#fef3c7" : "#ffffff",
                                "--sweep-dim": isLightStage
                                  ? "rgba(28, 25, 23, 0.28)"
                                  : isGold
                                    ? "rgba(254, 243, 199, 0.34)"
                                    : "rgba(255, 255, 255, 0.34)",
                              } as React.CSSProperties)
                            : undefined
                        }
                        className={`block font-extrabold tracking-tight leading-[1.22] ${
                          isAr
                            ? isCur
                              ? "text-4xl sm:text-5xl"
                              : "text-2xl sm:text-3xl"
                            : isCur
                              ? "text-[28px] sm:text-5xl"
                              : "text-[20px] sm:text-3xl"
                        } ${
                          isCur && isChrome
                            ? "ks-chrome-text"
                            : isCur && !isAr
                              ? "ks-liquid-sweep"
                              : isLightStage
                                ? "text-stone-900"
                                : isGold
                                  ? "text-amber-50"
                                  : "text-white"
                        }`}
                      >
                        {ln.text}
                      </span>
                      {isCur && ln.translation && (
                        <span className={`mt-1.5 block text-sm sm:text-base font-medium leading-relaxed ${isLightStage ? "text-stone-600" : "text-white/78"}`}>
                          {ln.translation}
                        </span>
                      )}
                    </button>
                  );
                })}
              </div>
            ) : (
              <div className="lg-morph-popover px-6 py-4 text-center text-sm font-semibold text-white/80">
                Tap Tools to search or import synced .LRC lyrics for this song.
              </div>
            )}
          </div>
        ) : skin === "paper_editorial" ? (
          /* Paper Editorial — Museum Fine-Art Warm Ivory Sheet + Charcoal Ink Liquid Sweep */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-4">
            <div className="flex items-center gap-3 text-[10.5px] font-serif uppercase tracking-[0.26em] text-stone-500">
              <span className="h-[1px] w-8 bg-stone-400/50" />
              <span className="truncate max-w-[220px]">{title}</span>
              <span className="h-[1px] w-8 bg-stone-400/50" />
            </div>
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="font-serif text-base sm:text-xl text-stone-500/55 hover:text-stone-800 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            {isInterludeLine(syncView.cur) ? (
              <div className="flex items-center justify-center gap-2 py-6">
                <span className="h-2 w-2 rounded-full bg-stone-700/45 animate-pulse" />
                <span className="h-2 w-2 rounded-full bg-stone-700/45 animate-pulse" style={{ animationDelay: "160ms" }} />
                <span className="h-2 w-2 rounded-full bg-stone-700/45 animate-pulse" style={{ animationDelay: "320ms" }} />
              </div>
            ) : (
              <div
                key={`paper-${syncView.idx}-${syncView.cur}`}
                dir="auto"
                style={
                  !isArabicText(syncView.cur ?? title)
                    ? ({
                        "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                        "--sweep-lit": "#1c1917",
                        "--sweep-dim": "rgba(28, 25, 23, 0.24)",
                      } as React.CSSProperties)
                    : undefined
                }
                className={`ks-paper-glide ${
                  isArabicText(syncView.cur ?? title)
                    ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-stone-900"
                    : "ks-liquid-sweep ks-viral-font text-[34px] sm:text-5xl md:text-6xl font-bold tracking-[-0.015em] leading-[1.18]"
                }`}
              >
                {syncView.cur ?? title}
              </div>
            )}
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="font-serif text-lg sm:text-2xl text-stone-600/60 hover:text-stone-900 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "aurora_silk" ? (
          /* Aurora Silk — Slow Drifting Northern Lights + Luminous Pearl Liquid Sweep */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-4">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl text-teal-100/38 hover:text-teal-50/85 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            {isInterludeLine(syncView.cur) ? (
              <div className="ks-interlude-dots py-5">
                <span />
                <span />
                <span />
              </div>
            ) : (
              <div
                key={`aurora-${syncView.idx}-${syncView.cur}`}
                dir="auto"
                style={
                  !isArabicText(syncView.cur ?? title)
                    ? ({
                        "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                        "--sweep-lit": "#f0fdfa",
                        "--sweep-dim": "rgba(153, 246, 228, 0.28)",
                      } as React.CSSProperties)
                    : undefined
                }
                className={`ks-paper-glide ${
                  isArabicText(syncView.cur ?? title)
                    ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-teal-50"
                    : "ks-liquid-sweep text-[34px] sm:text-5xl md:text-6xl font-extrabold tracking-tight leading-[1.15]"
                }`}
              >
                {syncView.cur ?? title}
              </div>
            )}
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl text-cyan-100/48 hover:text-white transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "golden_hour" ? (
          /* Golden Hour — Warm Sunset Horizon + Dreamy Serif Liquid Sweep */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-4">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="font-serif text-base sm:text-xl text-orange-100/38 hover:text-orange-50/85 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`gold-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              style={
                !isArabicText(syncView.cur ?? title)
                  ? ({
                      "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                      "--sweep-lit": "#fff7ed",
                      "--sweep-dim": "rgba(253, 186, 116, 0.30)",
                    } as React.CSSProperties)
                  : undefined
              }
              className={`ks-paper-glide ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-orange-50"
                  : "ks-liquid-sweep font-serif text-[34px] sm:text-5xl md:text-6xl font-bold tracking-tight leading-[1.18]"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="font-serif text-lg sm:text-2xl text-rose-100/48 hover:text-orange-50 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "sakura_drift" ? (
          /* Sakura Drift — Falling Blossom Petals + Twilight Sky */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-4">
            <span className="text-[11px] font-mono tracking-[0.28em] text-pink-200/60 uppercase">
              ✿ · {title}
            </span>
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl text-pink-100/36 hover:text-pink-50/85 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`sakura-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              style={
                !isArabicText(syncView.cur ?? title)
                  ? ({
                      "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                      "--sweep-lit": "#fff1f2",
                      "--sweep-dim": "rgba(251, 207, 232, 0.30)",
                    } as React.CSSProperties)
                  : undefined
              }
              className={`ks-paper-glide ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-pink-50"
                  : "ks-liquid-sweep text-[32px] sm:text-5xl md:text-6xl font-bold tracking-tight leading-[1.18]"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl text-pink-100/46 hover:text-white transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "cassette_88" ? (
          /* Cassette 88 — Translucent Hi-Fi Tape Deck + Dual Spinning Spools */
          <div className="w-full max-w-4xl flex flex-col items-center justify-center gap-7 px-4">
            <div className="w-full max-w-[330px] rounded-[20px] border border-white/14 bg-zinc-900/75 p-4 shadow-[0_24px_60px_rgba(0,0,0,0.65)]">
              <div className="flex items-center justify-between text-[10px] font-mono tracking-[0.2em] uppercase text-amber-300/75 pb-2.5 border-b border-white/10">
                <span>SIDE A · TYPE II</span>
                <span className="num">{formatMusicTime(smoothElapsed)}</span>
              </div>
              <div className="my-3.5 rounded-[12px] bg-black/75 border border-white/10 px-5 py-4 flex items-center justify-between gap-4">
                {[0, 1].map((spool) => (
                  <svg
                    key={spool}
                    viewBox="0 0 64 64"
                    className="h-14 w-14 ks-reel-spin"
                    style={{ animationPlayState: isPlaying ? "running" : "paused" }}
                  >
                    <circle cx="32" cy="32" r="28" fill="none" stroke="rgba(255,255,255,0.22)" strokeWidth="2.5" />
                    <circle cx="32" cy="32" r="14" fill="rgba(245,158,11,0.16)" stroke="rgba(251,191,36,0.72)" strokeWidth="2" />
                    <line x1="32" y1="18" x2="32" y2="25" stroke="#fff" strokeWidth="2.5" strokeLinecap="round" />
                    <line x1="32" y1="39" x2="32" y2="46" stroke="#fff" strokeWidth="2.5" strokeLinecap="round" />
                    <line x1="18" y1="32" x2="25" y2="32" stroke="#fff" strokeWidth="2.5" strokeLinecap="round" />
                    <line x1="39" y1="32" x2="46" y2="32" stroke="#fff" strokeWidth="2.5" strokeLinecap="round" />
                  </svg>
                ))}
              </div>
              <div className="text-center text-xs font-semibold text-white/85 truncate">{title}</div>
            </div>

            <div className="text-center space-y-3 max-w-2xl">
              <div
                key={`tape-${syncView.idx}-${syncView.cur}`}
                dir="auto"
                style={
                  !isArabicText(syncView.cur ?? title)
                    ? ({
                        "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                        "--sweep-lit": "#fef3c7",
                        "--sweep-dim": "rgba(254, 243, 199, 0.28)",
                      } as React.CSSProperties)
                    : undefined
                }
                className={`ks-paper-glide ${
                  isArabicText(syncView.cur ?? title)
                    ? "ks-arabic-script text-3xl sm:text-5xl font-bold leading-[1.8] text-amber-50"
                    : "ks-liquid-sweep text-2xl sm:text-4xl font-bold tracking-tight leading-snug"
                }`}
              >
                {syncView.cur ?? title}
              </div>
              {syncView.next1 && (
                <button
                  type="button"
                  dir="auto"
                  onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                  className="text-sm sm:text-lg text-zinc-400 hover:text-amber-100 transition bg-transparent border-0 cursor-pointer"
                >
                  {syncView.next1.text}
                </button>
              )}
            </div>
          </div>
        ) : skin === "obsidian_minimal" ? (
          /* Obsidian — Pure OLED Pitch-Black Apple Keynote Minimalism + Hairline */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-7 px-4">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl font-medium text-white/24 hover:text-white/75 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`obs-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              style={
                !isArabicText(syncView.cur ?? title)
                  ? ({
                      "--sweep-pct": `${(isPlaying ? syncView.linePct : 100).toFixed(1)}%`,
                      "--sweep-lit": "#ffffff",
                      "--sweep-dim": "rgba(255, 255, 255, 0.20)",
                    } as React.CSSProperties)
                  : undefined
              }
              className={`ks-paper-glide ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-white"
                  : "ks-liquid-sweep text-[36px] sm:text-6xl md:text-7xl font-bold tracking-[-0.03em] leading-[1.1]"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl font-medium text-white/36 hover:text-white/85 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
            <div className="w-44 h-[1.5px] rounded-full bg-white/12 overflow-hidden">
              <div
                className="h-full bg-white/90"
                style={{ width: `${pct.toFixed(2)}%` }}
              />
            </div>
          </div>
        ) : skin === "liquid_prism" ? (
          /* Liquid Prism — iOS 26 / VisionOS Floating Spatial Crystal Glass Lyric Cards */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-5 px-2">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl font-semibold text-white/40 hover:text-white/80 transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`prism-${syncView.idx}-${syncView.cur}`}
              className="ks-prism-card rounded-[34px] px-7 sm:px-12 py-7 sm:py-10 w-full max-w-3xl space-y-4"
            >
              {isInterludeLine(syncView.cur) ? (
                <div className="ks-interlude-dots py-4 justify-center">
                  <span />
                  <span />
                  <span />
                </div>
              ) : (
                <div
                  dir="auto"
                  className={`font-black tracking-tight leading-[1.15] text-white drop-shadow-[0_4px_24px_rgba(255,255,255,0.32)] ${
                    isArabicText(syncView.cur ?? title)
                      ? "ks-arabic-script text-4xl sm:text-6xl leading-[1.85]"
                      : "text-3xl sm:text-5xl md:text-6xl"
                  }`}
                >
                  {syncView.cur ?? title}
                </div>
              )}
              <div className="mx-auto flex items-center justify-center gap-2 pt-1">
                {coverUrl && <img src={coverUrl} alt="" className="h-5 w-5 rounded-full object-cover border border-white/50" />}
                <span className="text-[11px] font-semibold text-white/75 truncate max-w-[200px]">{title}</span>
              </div>
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl font-bold text-white/58 hover:text-white transition bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "chrome_y2k" ? (
          /* Chrome Y2K — Pure Editorial Metallic Liquid Chrome Typography + Beat Stomp */
          <div className="w-full max-w-5xl flex flex-col items-center text-center space-y-7 px-4">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl font-semibold tracking-wide text-slate-200/32 hover:text-white/75 bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`y2k-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              style={{ transform: `scale(${(1 + lowEnergy * 0.065).toFixed(3)})` }}
              className={`ks-chrome-text ks-poster-slam font-black uppercase tracking-[-0.03em] leading-[1.04] transition-transform duration-100 ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl leading-[1.85]"
                  : "text-[38px] sm:text-7xl md:text-[88px] italic"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl font-semibold tracking-wide text-fuchsia-100/45 hover:text-white bg-transparent border-0 cursor-pointer max-w-2xl"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "polaroid_reel" ? (
          /* Polaroid Reel — Viral TikTok / IG Aesthetic Instant Film Frame + Captions */
          <div className="w-full max-w-4xl flex flex-col items-center justify-center gap-6 px-3">
            <div className="ks-polaroid-frame rounded-[6px] p-3 pb-7 w-52 sm:w-64 shrink-0">
              <div
                className="w-full aspect-square rounded-[2px] overflow-hidden bg-zinc-900 flex items-center justify-center"
                style={{ background: !coverUrl ? gradient : undefined }}
              >
                {coverUrl ? (
                  <img src={coverUrl} alt={title} className="w-full h-full object-cover" />
                ) : (
                  <Music size={48} className="text-white/60" />
                )}
              </div>
              <div className="pt-3 text-center">
                <div className="font-serif text-sm font-bold text-zinc-900 truncate">{title}</div>
                <div className="font-mono text-[10px] text-zinc-500 truncate">{artist !== "—" ? artist : "CHARM-S3 REEL"}</div>
              </div>
            </div>
            <div className="text-center space-y-2.5 max-w-2xl">
              <div
                key={`pol-${syncView.idx}-${syncView.cur}`}
                dir="auto"
                className={`ks-editorial-in font-serif font-bold text-amber-50 drop-shadow-[0_6px_26px_rgba(0,0,0,0.65)] ${
                  isArabicText(syncView.cur ?? title) ? "ks-arabic-script text-3xl sm:text-5xl leading-[1.8]" : "text-2xl sm:text-4xl leading-snug"
                }`}
              >
                {syncView.cur ?? title}
              </div>
              {syncView.next1 && (
                <button
                  type="button"
                  dir="auto"
                  onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                  className="text-sm sm:text-lg font-serif text-white/48 hover:text-white bg-transparent border-0 cursor-pointer"
                >
                  {syncView.next1.text}
                </button>
              )}
            </div>
          </div>
        ) : skin === "kinetic_poster" ? (
          /* Kinetic Poster — Apple Keynote / Swiss Bold Giant Poster Typography */
          <div className="w-full max-w-5xl flex flex-col items-start justify-center text-left px-3 sm:px-8 space-y-5">
            <div className="flex items-center gap-2.5 text-[11px] font-mono uppercase tracking-[0.22em] text-rose-400 font-bold">
              <span className="h-2 w-2 rounded-full bg-rose-500 animate-pulse" />
              <span>{title}</span>
            </div>
            <div
              key={`kp-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              className={`ks-poster-slam font-black tracking-[-0.04em] leading-[0.98] text-white ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl leading-[1.85] text-right w-full"
                  : "text-4xl sm:text-7xl md:text-[84px] uppercase"
              }`}
            >
              {isArabicText(syncView.cur ?? title)
                ? syncView.cur ?? title
                : (syncView.words.length ? syncView.words : [title]).map((w, wi) => {
                    const activeIdx = Math.min(syncView.words.length - 1, Math.floor(syncView.litFloat));
                    return (
                      <span
                        key={`${wi}-${w}`}
                        className={`inline-block mr-[0.22em] transition-colors duration-150 ${
                          wi === activeIdx && isPlaying
                            ? "text-rose-400"
                            : wi <= syncView.litFloat
                              ? "text-white"
                              : "text-white/25"
                        }`}
                      >
                        {w}
                      </span>
                    );
                  })}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-sm sm:text-xl font-bold uppercase tracking-tight text-white/35 hover:text-white/80 bg-transparent border-0 cursor-pointer text-left"
              >
                → {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "starlight_drift" ? (
          /* Starlight Drift — Deep Parallax Cosmos + Ethereal Misty Glowing Verses */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-3">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl text-indigo-100/35 hover:text-white/80 bg-transparent border-0 cursor-pointer"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`star-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              className={`ks-verse-bloom text-sky-50 drop-shadow-[0_0_38px_rgba(125,211,252,0.55)] ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85]"
                  : "text-3xl sm:text-6xl font-semibold tracking-tight leading-[1.2]"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl text-sky-100/48 hover:text-white bg-transparent border-0 cursor-pointer"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "tokyo_rain" ? (
          /* Tokyo Rain — Viral Lo-Fi Raindrop Window + Neon City Reflections */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-4">
            <span className="text-[11px] font-mono tracking-[0.28em] text-sky-200/55 uppercase">
              東京 · {nowClock.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}
            </span>
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className="text-base sm:text-xl text-sky-100/36 hover:text-white/80 bg-transparent border-0 cursor-pointer"
              >
                {syncView.prev1.text}
              </button>
            )}
            <div
              key={`rain-${syncView.idx}-${syncView.cur}`}
              dir="auto"
              className={`ks-cinema-breathe font-bold text-white drop-shadow-[0_0_28px_rgba(56,189,248,0.48)] ${
                isArabicText(syncView.cur ?? title)
                  ? "ks-arabic-script text-4xl sm:text-6xl leading-[1.85]"
                  : "text-[34px] sm:text-5xl md:text-6xl tracking-tight leading-[1.16]"
              }`}
            >
              {syncView.cur ?? title}
            </div>
            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className="text-lg sm:text-2xl font-medium text-pink-100/50 hover:text-white bg-transparent border-0 cursor-pointer"
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "viral_flash" ? (
          /* Viral Flash — High-Contrast Noir <-> Cream Paper Editorial Serif Flip (Instagram / TikTok Kinetic Edit) */
          <div className="w-full max-w-5xl flex flex-col items-center justify-center text-center px-4 space-y-6">
            {isInterludeLine(syncView.cur) ? (
              <div className="ks-interlude-dots py-8">
                <span />
                <span />
                <span />
              </div>
            ) : (
              (() => {
                const rawLine = syncView.cur ?? title;
                const isAr = isArabicText(rawLine);
                const ws = rawLine.split(/\s+/).filter(Boolean);
                // Group into dramatic 1-3 stacked theatrical lines (e.g., "AND WHEN" / "THE" / "SEASONS" or solo "CHANGE")
                const rows: string[] = [];
                if (isAr || ws.length <= 2) {
                  rows.push(rawLine);
                } else if (ws.length <= 5) {
                  rows.push(ws.slice(0, 2).join(" "));
                  if (ws.length >= 4) {
                    rows.push(ws.slice(2, ws.length - 1).join(" "));
                    rows.push(ws[ws.length - 1]);
                  } else {
                    rows.push(ws.slice(2).join(" "));
                  }
                } else {
                  const third = Math.ceil(ws.length / 3);
                  rows.push(ws.slice(0, third).join(" "));
                  rows.push(ws.slice(third, third * 2).join(" "));
                  rows.push(ws.slice(third * 2).join(" "));
                }
                return (
                  <div
                    key={`${syncView.idx}-${rawLine}`}
                    dir="auto"
                    className={`ks-viral-punch flex flex-col items-center gap-1 sm:gap-2 ${
                      isAr
                        ? "ks-arabic-script text-5xl sm:text-7xl font-bold leading-[1.7]"
                        : `ks-viral-font uppercase font-black tracking-[-0.02em] leading-[0.94] ${
                            ws.length <= 2
                              ? "text-6xl sm:text-8xl md:text-[118px]"
                              : "text-4xl sm:text-7xl md:text-[84px]"
                          }`
                    } ${isViralPaper ? "ks-viral-chroma-dark text-[#0b0b0c]" : "ks-viral-chroma-light text-[#f7f5f0]"}`}
                  >
                    {rows.map((r, ri) => (
                      <span
                        key={ri}
                        style={{
                          transform:
                            !isAr && rows.length >= 2
                              ? `scaleX(${(1.03 - Math.abs(ri - (rows.length - 1) / 2) * 0.03).toFixed(3)})`
                              : undefined,
                        }}
                      >
                        {r}
                      </span>
                    ))}
                  </div>
                );
              })()
            )}

            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className={`text-xs sm:text-sm font-mono tracking-[0.2em] uppercase transition bg-transparent border-0 cursor-pointer max-w-2xl truncate ${
                  isViralPaper
                    ? "text-black/35 hover:text-black/75"
                    : "text-white/28 hover:text-white/70"
                }`}
              >
                {syncView.next1.text}
              </button>
            )}
          </div>
        ) : skin === "lyric_web" ? (
          /* Lyric Web — Disassembled Word Constellation & Spider-Web Canvas */
          <LyricWebStage
            words={syncView.words}
            fullText={syncView.cur ?? title}
            litFloat={syncView.litFloat}
            energy={lowEnergy + midEnergy * 0.6}
            lineKey={`${syncView.idx}-${syncView.cur ?? title}`}
            isPlaying={isPlaying}
            nextText={syncView.next1?.text ?? null}
            onSeekNext={syncView.next1 ? () => syncView.next1 && void music.seekTo(syncView.next1.t) : undefined}
          />
        ) : skin === "quran_noor" ? (
          /* Noor · Verse — Sacred Quran / Arabic Calligraphy & Serene Poetry Sanctuary */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-3">
            <div className="inline-flex items-center gap-2.5 rounded-full border border-amber-300/20 bg-amber-400/[0.06] px-4 py-1 text-[11px] font-mono tracking-[0.22em] uppercase text-amber-200/75">
              <span className="text-amber-300/90">❖</span>
              <span className="truncate max-w-[280px]">
                {title}
                {syncView.curVerseKey ? ` · ${syncView.curVerseKey}` : ""}
              </span>
              <span className="text-amber-300/90">❖</span>
            </div>

            {lyricsLoading && !lyricsData ? (
              <div className="text-xl text-amber-100/55 animate-pulse font-serif">Preparing verses…</div>
            ) : (
              <>
                {syncView.prev1 && (
                  <button
                    type="button"
                    dir="auto"
                    onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                    className={`ks-ctx-near max-w-3xl text-amber-100/38 hover:text-amber-100/80 bg-transparent border-0 cursor-pointer ${
                      isArabicText(syncView.prev1.text)
                        ? "ks-arabic-script text-2xl sm:text-3xl leading-[1.8]"
                        : "font-serif text-lg sm:text-xl"
                    }`}
                  >
                    {syncView.prev1.text}
                  </button>
                )}

                {isInterludeLine(syncView.cur) ? (
                  <div className="ks-interlude-dots ks-interlude-dots--gold py-6" aria-label="Recitation pause">
                    <span />
                    <span />
                    <span />
                  </div>
                ) : (
                  <div className="space-y-3 max-w-4xl">
                    <div
                      key={`${syncView.idx}-${syncView.cur}`}
                      dir="auto"
                      className={`ks-verse-bloom text-amber-50 drop-shadow-[0_0_36px_rgba(251,191,36,0.34)] ${
                        isArabicText(syncView.cur ?? title)
                          ? "ks-arabic-script text-4xl sm:text-5xl md:text-[58px] font-bold leading-[1.85] py-1"
                          : "font-serif text-3xl sm:text-5xl font-semibold leading-[1.35] tracking-tight"
                      }`}
                    >
                      {syncView.cur ?? title}
                    </div>
                    {syncView.curTranslation && (
                      <p className="mx-auto max-w-3xl text-sm sm:text-lg font-serif text-amber-100/80 leading-relaxed">
                        {syncView.curTranslation}
                      </p>
                    )}
                  </div>
                )}

                <div className="flex items-center gap-3 opacity-45" aria-hidden="true">
                  <span className="h-[1px] w-16 bg-gradient-to-r from-transparent to-amber-300/80" />
                  <span className="text-amber-300 text-xs">✦</span>
                  <span className="h-[1px] w-16 bg-gradient-to-l from-transparent to-amber-300/80" />
                </div>

                {syncView.next1 && (
                  <button
                    type="button"
                    dir="auto"
                    onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                    className={`ks-ctx-near max-w-3xl text-amber-100/48 hover:text-amber-50 bg-transparent border-0 cursor-pointer ${
                      isArabicText(syncView.next1.text)
                        ? "ks-arabic-script text-2xl sm:text-3xl leading-[1.8]"
                        : "font-serif text-lg sm:text-2xl"
                    }`}
                  >
                    {syncView.next1.text}
                  </button>
                )}
              </>
            )}
          </div>
        ) : skin === "retro_vinyl" ? (
          /* Amber Vinyl — Clean Candlelight Turntable (Zero VU Meters!) + Blurred-Depth Serif River */
          <div className="w-full max-w-5xl grid grid-cols-1 md:grid-cols-12 gap-8 items-center">
            <div className="md:col-span-5 flex flex-col items-center gap-4">
              <div className={`relative w-64 h-64 sm:w-80 sm:h-80 flex items-center justify-center ${isPlaying ? "is-playing" : ""}`}>
                <div
                  className="pointer-events-none absolute -inset-4 rounded-full opacity-55 transition-transform duration-300"
                  style={{
                    background: "radial-gradient(circle, rgba(245,158,11,0.22) 0%, transparent 68%)",
                    transform: `scale(${(1 + lowEnergy * 0.08).toFixed(3)})`,
                  }}
                />
                <div className="fmp-vinyl-disc ks-vinyl-big">
                  <div className="fmp-vinyl-inner ks-vinyl-inner-big" style={{ background: coverUrl ? "#111" : gradient }}>
                    {coverUrl && <img src={coverUrl} alt="" className="fmp-vinyl-img" />}
                    <div className="fmp-vinyl-center-dot" />
                  </div>
                </div>
                <div className="fmp-vinyl-arm" style={{ right: -12, top: -6 }}>
                  <svg width="132" height="198" viewBox="0 0 120 180" style={{ overflow: "visible" }}>
                    <defs>
                      <linearGradient id="ksSilverArm" x1="0%" y1="0%" x2="100%" y2="100%">
                        <stop offset="0%" stopColor="#ffffff" />
                        <stop offset="35%" stopColor="#c4c4cc" />
                        <stop offset="75%" stopColor="#71717a" />
                        <stop offset="100%" stopColor="#27272a" />
                      </linearGradient>
                    </defs>
                    <rect x="76" y="6" width="14" height="10" rx="2" fill="url(#ksSilverArm)" stroke="#18181b" strokeWidth="0.6" />
                    <circle cx="83" cy="30" r="14" fill="url(#ksSilverArm)" stroke="#18181b" strokeWidth="1" />
                    <circle cx="83" cy="30" r="7" fill="#18181b" />
                    <path d="M 83 30 C 83 62, 50 68, 58 102 C 63 124, 44 142, 34 149" fill="none" stroke="url(#ksSilverArm)" strokeWidth="3.6" strokeLinecap="round" />
                    <path d="M 34 149 L 26 163 L 17 158 L 25 144 Z" fill="#1e1e22" stroke="#52525b" strokeWidth="0.9" />
                    <line x1="20" y1="157" x2="22" y2="153" stroke="#f59e0b" strokeWidth="1.2" />
                  </svg>
                </div>
              </div>
              <div className="text-center">
                <div className="font-serif text-base font-semibold text-amber-50/90">{title}</div>
                <div className="font-mono text-[11px] text-amber-200/45">{artist}</div>
              </div>
            </div>

            <div className="md:col-span-7 space-y-5 text-center md:text-left px-2">
              {syncView.prev1 && (
                <button
                  type="button"
                  dir="auto"
                  onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                  className={`ks-ctx-near block w-full text-amber-200/40 hover:text-amber-100/85 bg-transparent border-0 cursor-pointer text-center md:text-left ${
                    isArabicText(syncView.prev1.text) ? "ks-arabic-script text-2xl leading-[1.7]" : "font-serif text-lg sm:text-xl"
                  }`}
                >
                  {syncView.prev1.text}
                </button>
              )}
              {isInterludeLine(syncView.cur) ? (
                <div className="ks-interlude-dots ks-interlude-dots--gold justify-center md:justify-start py-4">
                  <span />
                  <span />
                  <span />
                </div>
              ) : (
                <div
                  key={`${syncView.idx}-${syncView.cur}`}
                  dir="auto"
                  className={`ks-editorial-in text-amber-50 drop-shadow-[0_6px_28px_rgba(251,146,60,0.42)] ${
                    isArabicText(syncView.cur ?? title)
                      ? "ks-arabic-script text-4xl sm:text-5xl font-bold leading-[1.85]"
                      : "font-serif text-3xl sm:text-5xl font-bold leading-tight"
                  }`}
                >
                  {isArabicText(syncView.cur ?? title)
                    ? syncView.cur ?? title
                    : (syncView.words.length ? syncView.words : [title]).map((w, wi) => (
                        <span
                          key={`${wi}-${w}`}
                          className="ks-word-glide inline-block mr-[0.26em]"
                          style={{ animationDelay: `${Math.min(wi * 45, 360)}ms` }}
                        >
                          {w}
                        </span>
                      ))}
                </div>
              )}
              {syncView.next1 && (
                <button
                  type="button"
                  dir="auto"
                  onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                  className={`ks-ctx-near block w-full text-amber-200/52 hover:text-amber-50 bg-transparent border-0 cursor-pointer text-center md:text-left ${
                    isArabicText(syncView.next1.text) ? "ks-arabic-script text-2xl leading-[1.7]" : "font-serif text-lg sm:text-2xl"
                  }`}
                >
                  {syncView.next1.text}
                </button>
              )}
              {syncView.next2 && (
                <p
                  dir="auto"
                  className={`ks-ctx-far text-amber-200/28 ${
                    isArabicText(syncView.next2.text) ? "ks-arabic-script text-xl" : "font-serif text-sm sm:text-base"
                  }`}
                >
                  {syncView.next2.text}
                </p>
              )}
            </div>
          </div>
        ) : skin === "ambient_night" ? (
          /* After Hours — A24 Late-Night Cinema Subtitles with Slow Letter-Space Breathe */
          <div className="w-full max-w-4xl text-center space-y-8 px-4">
            <div className="inline-flex items-center gap-3 rounded-full border border-rose-400/20 bg-rose-500/[0.08] px-4 py-1 font-mono text-[11px] tracking-[0.26em] uppercase text-rose-200/65">
              <span>{nowClock.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}</span>
              <span className="opacity-35">·</span>
              <span className="truncate max-w-[260px]">{title}</span>
            </div>

            {isInterludeLine(syncView.cur) ? (
              <div className="ks-interlude-dots py-5">
                <span />
                <span />
                <span />
              </div>
            ) : (
              <div
                key={`${syncView.idx}-${syncView.cur}`}
                dir="auto"
                className={`ks-cinema-breathe text-white/95 drop-shadow-[0_0_32px_rgba(251,113,133,0.28)] ${
                  isArabicText(syncView.cur ?? title)
                    ? "ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.9]"
                    : "text-3xl sm:text-5xl font-light leading-snug"
                }`}
              >
                {syncView.cur ?? title}
              </div>
            )}

            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className={`ks-ctx-near text-rose-100/32 hover:text-rose-100/75 bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.next1.text) ? "ks-arabic-script text-2xl" : "text-base sm:text-xl font-light"
                }`}
              >
                {syncView.next1.text}
              </button>
            )}
            <div className="mx-auto w-60 h-[2px] rounded-full bg-white/10 overflow-hidden">
              <div
                className="h-full bg-gradient-to-r from-rose-500/80 via-fuchsia-400/80 to-amber-300/80 transition-all duration-200"
                style={{ width: `${pct}%` }}
              />
            </div>
          </div>
        ) : skin === "apple_glow" ? (
          /* XO Velvet — Pure Isolated Apple Music Lyric River on Phone + Split Cover on Desktop! */
          <div className="w-full h-full max-w-6xl grid grid-cols-1 md:grid-cols-12 gap-5 md:gap-10 items-center justify-items-center overflow-hidden">
            <div className={`md:col-span-5 flex-col items-center gap-3 w-full ${syncView.cur ? "hidden md:flex" : "flex"}`}>
              <div
                className={`relative rounded-[28px] overflow-hidden border border-white/25 shadow-[0_28px_80px_rgba(0,0,0,0.82)] transition-transform duration-300 ${
                  syncView.cur ? "w-40 h-40 sm:w-64 sm:h-64" : "w-56 h-56 sm:w-72 sm:h-72"
                }`}
                style={{
                  transform: `scale(${(isPlaying ? 1 + lowEnergy * 0.045 : 0.94).toFixed(3)})`,
                  background: !coverUrl ? gradient : undefined,
                }}
              >
                {coverUrl ? (
                  <img src={coverUrl} alt={title} className="h-full w-full object-cover" />
                ) : (
                  <div className="h-full w-full flex items-center justify-center">
                    <Music size={54} className="text-white/55" />
                  </div>
                )}
                <div
                  className="pointer-events-none absolute inset-0"
                  style={{
                    boxShadow: `inset 0 0 42px rgba(244, 63, 94, ${(0.14 + lowEnergy * 0.34).toFixed(2)})`,
                  }}
                />
              </div>
              <div className="text-center px-3 max-w-full">
                <div className="text-[17px] sm:text-xl font-bold text-white tracking-tight truncate">{title}</div>
                {artist && artist !== "—" && (
                  <div className="text-xs text-white/55 truncate mt-0.5">{artist}</div>
                )}
              </div>
              {!syncView.cur && !lyricsLoading && (
                <div className="flex items-end justify-center gap-1.5 h-8 pt-1" aria-hidden="true">
                  {bands.slice(0, 12).map((b, bi) => (
                    <span
                      key={bi}
                      className="w-1.5 rounded-full bg-gradient-to-t from-sky-400 via-cyan-300 to-white/95 transition-all duration-100"
                      style={{ height: `${isPlaying ? Math.max(20, b) : 18 + (bi % 4) * 10}%` }}
                    />
                  ))}
                </div>
              )}
            </div>

            {(syncView.cur || lyricsLoading) && (
              <div className="md:col-span-7 flex flex-col justify-center h-full max-h-full w-full overflow-hidden">
                {lyricsLoading && !lyricsData ? (
                  <div className="text-xl text-white/55 animate-pulse font-semibold text-center">Syncing live lyrics…</div>
                ) : lyricsData?.lines && lyricsData.lines.length > 0 ? (
                  /* True Apple Music Scrollable Isolated Lyric River — swipe freely (auto-scroll yields 3.6s to your thumb!), tap any line to jump! */
                  <div
                    onTouchStart={() => {
                      userScrollPauseUntilRef.current = Date.now() + 3600;
                    }}
                    onWheel={() => {
                      userScrollPauseUntilRef.current = Date.now() + 3600;
                    }}
                    className="w-full h-full overflow-y-auto no-scrollbar px-2 py-[28vh] space-y-6"
                    style={{
                      WebkitMaskImage: "linear-gradient(180deg, transparent 0%, #000 18%, #000 82%, transparent 100%)",
                      maskImage: "linear-gradient(180deg, transparent 0%, #000 18%, #000 82%, transparent 100%)",
                    }}
                  >
                    {lyricsData.lines.map((ln, li) => {
                      const dist = Math.abs(li - syncView.idx);
                      const isCur = li === syncView.idx;
                      const isPast = li < syncView.idx;
                      const isAr = isArabicText(ln.text);
                      const words = ln.text.split(/\s+/).filter(Boolean);
                      return (
                        <button
                          key={`${li}-${ln.t}`}
                          ref={isCur ? activeLineRef : undefined}
                          type="button"
                          dir="auto"
                          onClick={(e) => {
                            e.stopPropagation();
                            void music.seekTo(ln.t);
                          }}
                          style={{
                            opacity: isCur ? 1 : dist === 1 ? (isPast ? 0.34 : 0.54) : dist === 2 ? 0.24 : 0.13,
                            transform: isCur ? "translate3d(0, 0, 0) scale(1.025)" : "translate3d(0, 0, 0) scale(0.975)",
                            willChange: "transform, opacity",
                          }}
                          className={`block w-full text-left bg-transparent border-0 cursor-pointer transition-[transform,opacity] duration-300 ease-out origin-left ${
                            isAr ? "ks-arabic-script text-right origin-right" : ""
                          }`}
                        >
                          {isInterludeLine(ln.text) ? (
                            isCur ? (
                              <div className="ks-interlude-dots py-2">
                                <span />
                                <span />
                                <span />
                              </div>
                            ) : (
                              <span className="text-lg text-white/35">• • •</span>
                            )
                          ) : isCur && !isAr ? (
                            <span className="inline-flex flex-wrap gap-x-2.5 gap-y-1 text-[30px] sm:text-5xl font-black tracking-tight leading-[1.15]">
                              {words.map((w, wi) => {
                                const wordPct = !isPlaying
                                  ? 100
                                  : Math.max(0, Math.min(100, (syncView.litFloat - wi) * 100));
                                return (
                                  <span
                                    key={`${wi}-${w}`}
                                    className="ks-liquid-sweep"
                                    style={
                                      {
                                        "--sweep-pct": `${wordPct.toFixed(1)}%`,
                                        "--sweep-lit": "#ffffff",
                                        "--sweep-dim": "rgba(255, 255, 255, 0.34)",
                                      } as React.CSSProperties
                                    }
                                  >
                                    {w}
                                  </span>
                                );
                              })}
                            </span>
                          ) : (
                            <span
                              className={`block font-extrabold tracking-tight leading-[1.22] ${
                                isAr
                                  ? isCur
                                    ? "text-4xl sm:text-6xl text-white"
                                    : "text-2xl sm:text-3xl text-white/80"
                                  : isCur
                                    ? "text-[30px] sm:text-5xl text-white"
                                    : "text-[22px] sm:text-3xl text-white/85"
                              }`}
                            >
                              {ln.text}
                            </span>
                          )}
                          {isCur && ln.translation && (
                            <span className="mt-2 block text-sm sm:text-base font-medium text-white/75 leading-relaxed">
                              {ln.translation}
                            </span>
                          )}
                        </button>
                      );
                    })}
                  </div>
                ) : (
                  <div className="text-center text-lg font-semibold text-white/60 px-4">
                    Tap Tools to search or load synced lyrics for this track.
                  </div>
                )}
              </div>
            )}
          </div>
        ) : skin === "liquid_ink" ? (
          /* Liquid Ink — 3D Perspective Elastic Word Choreography over Floating Bokeh */
          <div className="w-full max-w-5xl flex flex-col items-center text-center space-y-6 px-3">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className={`ks-ctx-near max-w-3xl text-white/34 hover:text-white/75 bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.prev1.text) ? "ks-arabic-script text-2xl" : "text-lg sm:text-2xl font-medium"
                }`}
              >
                {syncView.prev1.text}
              </button>
            )}

            {isInterludeLine(syncView.cur) ? (
              <div className="ks-interlude-dots py-6">
                <span />
                <span />
                <span />
              </div>
            ) : (
              <div
                key={`${syncView.idx}-${syncView.cur}`}
                dir="auto"
                style={{ perspective: "800px" }}
                className={`max-w-5xl ${
                  isArabicText(syncView.cur ?? title)
                    ? "ks-verse-bloom ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.9] bg-gradient-to-r from-white via-rose-100 to-sky-100 bg-clip-text text-transparent"
                    : "text-4xl sm:text-6xl md:text-7xl font-black tracking-tighter leading-[1.06] flex flex-wrap justify-center gap-x-4 gap-y-2"
                }`}
              >
                {isArabicText(syncView.cur ?? title)
                  ? syncView.cur ?? title
                  : (syncView.words.length ? syncView.words : [title]).map((w, wi) => {
                      const focal = wi === syncView.words.length - 1 || wi % 4 === 2;
                      return (
                        <span
                          key={`${wi}-${w}`}
                          className={`ks-word-ink ${
                            focal
                              ? "bg-gradient-to-r from-rose-300 via-fuchsia-200 to-sky-300 bg-clip-text text-transparent italic"
                              : "text-white drop-shadow-[0_8px_30px_rgba(255,255,255,0.22)]"
                          }`}
                          style={{ animationDelay: `${Math.min(wi * 52, 420)}ms` }}
                        >
                          {w}
                        </span>
                      );
                    })}
              </div>
            )}

            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className={`ks-ctx-near max-w-3xl text-white/48 hover:text-white bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.next1.text) ? "ks-arabic-script text-2xl" : "text-xl sm:text-3xl font-semibold"
                }`}
              >
                {syncView.next1.text}
              </button>
            )}

            {/* Sleek Minimal Floating Track Badge */}
            <div className="pt-3 flex items-center gap-2.5 rounded-full border border-white/12 bg-white/[0.05] backdrop-blur-xl px-3.5 py-1.5">
              {coverUrl && <img src={coverUrl} alt="" className="h-5 w-5 rounded-full object-cover" />}
              <span className="text-[11px] font-semibold text-white/80 max-w-[180px] truncate">{title}</span>
              <span className="text-[10px] font-mono text-white/40 max-w-[140px] truncate">{artist}</span>
            </div>
          </div>
        ) : (
          /* Neon Pulse — Elastic Word-by-Word Karaoke Wave */
          <div className="w-full max-w-4xl flex flex-col items-center text-center space-y-6 px-2">
            {syncView.prev1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.prev1 && void music.seekTo(syncView.prev1.t)}
                className={`ks-ctx-near text-white/36 hover:text-white/75 max-w-3xl bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.prev1.text) ? "ks-arabic-script text-2xl" : "text-lg sm:text-2xl font-medium"
                }`}
              >
                {syncView.prev1.text}
              </button>
            )}

            {isInterludeLine(syncView.cur) ? (
              <div className="ks-interlude-dots py-5">
                <span />
                <span />
                <span />
              </div>
            ) : isArabicText(syncView.cur ?? title) ? (
              <div
                key={`${syncView.idx}-${syncView.cur}`}
                dir="rtl"
                className="ks-verse-bloom ks-arabic-script text-4xl sm:text-6xl font-bold leading-[1.85] text-white drop-shadow-[0_0_28px_rgba(103,232,249,0.55)]"
              >
                {syncView.cur ?? title}
              </div>
            ) : (
              <div
                key={`${syncView.idx}-${syncView.cur}`}
                className="flex flex-wrap items-center justify-center gap-x-3.5 gap-y-2 max-w-4xl text-3xl sm:text-5xl md:text-6xl font-black tracking-tight leading-[1.15]"
              >
                {(syncView.words.length ? syncView.words : [title]).map((w, wi) => {
                  const activeIdx = Math.min(syncView.words.length - 1, Math.floor(syncView.litFloat));
                  const cls =
                    wi === activeIdx && isPlaying
                      ? "ks-word-active"
                      : wi <= syncView.litFloat
                        ? "ks-word-lit"
                        : "ks-word-dim";
                  return (
                    <span key={`${wi}-${w}`} className={cls}>
                      {w}
                    </span>
                  );
                })}
              </div>
            )}

            {syncView.next1 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next1 && void music.seekTo(syncView.next1.t)}
                className={`ks-ctx-near text-white/52 hover:text-white max-w-3xl bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.next1.text) ? "ks-arabic-script text-2xl" : "text-xl sm:text-3xl font-semibold"
                }`}
              >
                {syncView.next1.text}
              </button>
            )}
            {syncView.next2 && (
              <button
                type="button"
                dir="auto"
                onClick={() => syncView.next2 && void music.seekTo(syncView.next2.t)}
                className={`ks-ctx-far text-white/24 hover:text-white/60 max-w-2xl truncate bg-transparent border-0 cursor-pointer ${
                  isArabicText(syncView.next2.text) ? "ks-arabic-script text-xl" : "text-sm sm:text-lg"
                }`}
              >
                {syncView.next2.text}
              </button>
            )}

            {/* Laser Wing Spectrum Ribbon */}
            <div className="flex items-center justify-center gap-1.5 h-8 pt-2" aria-hidden="true">
              {bands.map((b, bi) => (
                <span
                  key={bi}
                  className="w-1.5 rounded-full bg-gradient-to-t from-sky-400 via-cyan-300 to-fuchsia-400 transition-all duration-75 shadow-[0_0_10px_rgba(56,189,248,0.55)]"
                  style={{ height: `${isPlaying ? Math.max(16, b) : 16}%` }}
                />
              ))}
            </div>
          </div>
        )}
      </main>

      {/* Bottom Authentic Apple Music iOS 26 Stage Deck */}
      {!ambientClean && (
        <footer
          className={`relative z-20 px-5 sm:px-8 pt-1 space-y-3 ${
            isLightStage
              ? "bg-gradient-to-t from-stone-900/[0.08] via-stone-900/[0.02] to-transparent text-stone-900"
              : "bg-gradient-to-t from-black/52 via-black/18 to-transparent text-white"
          }`}
          style={{ paddingBottom: "calc(env(safe-area-inset-bottom) + 12px)" }}
        >
          {/* Floating Upward-Expanding Clear Liquid Glass 20-Theme Gallery */}
          {stylesOpen && (
            <div className="lg-morph-popover p-3 max-h-[44vh] overflow-y-auto no-scrollbar">
              <div className="flex items-center justify-between px-1 pb-2">
                <span className={`text-[11px] font-bold uppercase tracking-[0.16em] ${isLightStage ? "text-stone-700" : "text-white/70"}`}>
                  Stage Themes ({KARAOKE_SKINS.length})
                </span>
                <button
                  type="button"
                  onClick={() => setStylesOpen(false)}
                  className={`text-[11px] font-semibold cursor-pointer bg-transparent border-0 ${
                    isLightStage ? "text-stone-600 hover:text-stone-900" : "text-white/55 hover:text-white"
                  }`}
                >
                  Done
                </button>
              </div>
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-2">
                {KARAOKE_SKINS.map((s) => {
                  const active = skin === s.key;
                  return (
                    <button
                      key={s.key}
                      type="button"
                      onClick={() => {
                        triggerHaptic("selection");
                        setSkin(s.key);
                        setStylesOpen(false);
                      }}
                      className={`lg-morph-pill rounded-[16px] h-auto px-2.5 py-2 flex items-center gap-2.5 text-left ${
                        active ? "is-active" : ""
                      }`}
                    >
                      <span
                        className={`h-6 w-6 rounded-full shrink-0 border ${isLightStage ? "border-stone-900/20" : "border-white/40"}`}
                        style={{ background: s.swatch }}
                      />
                      <span className="min-w-0 flex-1">
                        <span className={`block text-[12px] font-bold truncate ${isLightStage ? "text-stone-900" : "text-white"}`}>{s.label}</span>
                        <span className={`block text-[10px] truncate ${isLightStage ? "text-stone-600" : "text-white/55"}`}>{s.desc}</span>
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          {/* Morph-Expanding Floating Clear Liquid Glass Tools Card */}
          {toolsOpen && (
            <div className="lg-morph-popover p-3 space-y-2.5">
              <div className="flex items-center gap-1.5 flex-nowrap overflow-x-auto no-scrollbar">
                <button
                  type="button"
                  onClick={() => void toggleMicArm()}
                  className={`shrink-0 lg-morph-pill h-8 px-3 text-[11px] font-semibold ${
                    micArmed ? "is-active text-emerald-100" : ""
                  }`}
                >
                  {micArmed ? <Mic size={13} /> : <MicOff size={13} />}
                  {micArmed ? "Mic Live" : "Sing Mic"}
                </button>

                {micArmed && (
                  <>
                    <div className="shrink-0 flex items-center gap-2 rounded-full border border-white/18 bg-white/[0.06] px-2.5 py-1">
                      <div className="w-16 h-1.5 rounded-full bg-white/15 overflow-hidden">
                        <div
                          className="h-full rounded-full bg-gradient-to-r from-emerald-400 via-sky-400 to-rose-400 transition-all duration-75"
                          style={{ width: `${micVu}%` }}
                        />
                      </div>
                      <span className="font-mono text-[10.5px] font-bold text-sky-100 min-w-[24px] text-center">
                        {micNote ?? "—"}
                      </span>
                    </div>
                    <button
                      type="button"
                      onClick={toggleMicRecord}
                      className={`shrink-0 lg-morph-pill h-8 px-3 text-[11px] font-semibold ${
                        micRecording ? "is-active text-rose-100 animate-pulse" : ""
                      }`}
                    >
                      {micRecording ? <Square size={11} /> : <Sparkles size={12} />}
                      {micRecording ? "Stop Take" : "Rec"}
                    </button>
                  </>
                )}

                {activeTid && (
                  <>
                    <div className="shrink-0 inline-flex items-center rounded-full border border-white/16 bg-white/[0.05] text-[10.5px] font-mono overflow-hidden">
                      <button type="button" onClick={() => void adjustOffset(-0.5)} className="px-2.5 py-1.5 hover:bg-white/10 cursor-pointer">
                        -0.5s
                      </button>
                      <button type="button" onClick={() => void adjustOffset(0, true)} className="px-2 py-1.5 border-x border-white/14 text-sky-200 hover:bg-white/10 cursor-pointer">
                        <RotateCcw size={10} className="inline mr-1" />
                        {(lyricsData?.offset_s ?? 0) === 0 ? "0s" : `${(lyricsData?.offset_s ?? 0) > 0 ? "+" : ""}${lyricsData?.offset_s}s`}
                      </button>
                      <button type="button" onClick={() => void adjustOffset(0.5)} className="px-2.5 py-1.5 hover:bg-white/10 cursor-pointer">
                        +0.5s
                      </button>
                    </div>
                    <button
                      type="button"
                      onClick={() => setSearchOpen((o) => !o)}
                      className="shrink-0 lg-morph-pill h-8 px-3 text-[11px] font-semibold"
                    >
                      <Search size={11} /> Lyrics
                    </button>
                    <button
                      type="button"
                      onClick={() => lrcFileRef.current?.click()}
                      className="shrink-0 lg-morph-pill h-8 px-3 text-[11px] font-semibold"
                    >
                      <Upload size={11} /> .LRC
                    </button>
                  </>
                )}
                <button
                  type="button"
                  onClick={() => void toggleFullscreen()}
                  className="hidden sm:inline-flex shrink-0 lg-morph-pill h-8 px-3 text-[11px] font-semibold"
                >
                  {isFullscreen ? "Exit Full" : "Fullscreen"}
                </button>
              </div>

              {micTakeUrl && (
                <div className="flex items-center gap-2 rounded-full border border-white/20 bg-white/[0.06] px-3 py-1">
                  <audio controls src={micTakeUrl} className="h-6 flex-1 min-w-0" />
                  <a
                    href={micTakeUrl}
                    download={`karaoke_${title.replace(/[^a-z0-9]+/gi, "_").slice(0, 32)}.webm`}
                    className="inline-flex items-center gap-1 text-[11px] font-semibold text-white hover:text-sky-200 shrink-0"
                  >
                    <Download size={12} /> Save
                  </a>
                </div>
              )}

              {searchOpen && activeTid && (
                <form
                  onSubmit={(e) => {
                    e.preventDefault();
                    void loadLyricsForTrack(activeTid, { refresh: true, q: searchQuery || title });
                    setSearchOpen(false);
                  }}
                  className="flex items-center gap-2"
                >
                  <input
                    type="text"
                    value={searchQuery}
                    onChange={(e) => setSearchQuery(e.target.value)}
                    placeholder={`Search lyrics (${title})`}
                    className="flex-1 rounded-full border border-white/24 bg-white/[0.06] px-3.5 py-2 text-xs text-white placeholder:text-white/50 focus:outline-none focus:border-white/55"
                  />
                  <button type="submit" className="lg-morph-pill is-active h-9 px-4 text-xs font-semibold">
                    <RefreshCw size={12} /> Match
                  </button>
                </form>
              )}

              {/* Sound EQ Profiles neatly tucked inside Tools glass card */}
              <div className="flex items-center gap-1.5 flex-nowrap overflow-x-auto no-scrollbar pt-0.5">
                {COMFORT_MODES.map((m) => (
                  <button
                    key={m.key}
                    type="button"
                    onClick={() => music.changeEq(m.key)}
                    className={`shrink-0 whitespace-nowrap lg-morph-pill h-8 px-3 text-[11px] font-semibold ${
                      music.eqMode === m.key ? "is-active" : ""
                    }`}
                  >
                    {m.label}
                  </button>
                ))}
              </div>
            </div>
          )}

          {/* Row 1: Silky Apple Music Expanding Touch-Drag Scrubber */}
          <AppleMusicScrubber
            value={smoothElapsed}
            max={dur}
            disabled={dur <= 0}
            lightMode={isLightStage}
            fillClassName={isLightStage ? "bg-stone-900/85" : "bg-white/92"}
            leftLabel={formatMusicTime(smoothElapsed)}
            rightLabel={dur > 0 ? `-${formatMusicTime(Math.max(0, dur - smoothElapsed))}` : "0:00"}
            formatPreview={(sec) => formatMusicTime(sec)}
            onChangeLive={(sec) => {
              lastPollRef.current = { tid: activeTid ?? null, elapsed: sec, ts: performance.now() };
              setSmoothElapsed(sec);
            }}
            onCommit={(sec) => {
              lastPollRef.current = { tid: activeTid ?? null, elapsed: sec, ts: performance.now() };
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

          {/* Row 2: Perfectly Symmetric Apple Music Transport */}
          <div className="flex items-center justify-between max-w-md mx-auto">
            <button
              type="button"
              onClick={() => {
                triggerHaptic("selection");
                music.toggleShuffle();
              }}
              className={`p-2.5 rounded-full cursor-pointer transition active:scale-90 ${
                music.shuffleOn
                  ? isLightStage
                    ? "text-sky-700"
                    : "text-sky-300"
                  : isLightStage
                    ? "text-stone-600 hover:text-stone-900"
                    : "text-white/50 hover:text-white"
              }`}
              title="Shuffle"
            >
              <Shuffle size={18} />
            </button>

            <button
              type="button"
              onClick={() => {
                triggerHaptic("light");
                music.playPrev();
              }}
              disabled={music.activeTracks.length === 0}
              className={`p-2.5 rounded-full cursor-pointer transition active:scale-90 disabled:opacity-35 ${
                isLightStage ? "text-stone-900 hover:text-black" : "text-white/92 hover:text-white"
              }`}
              title="Previous"
            >
              <SkipBack size={26} fill="currentColor" />
            </button>

            <button
              type="button"
              disabled={!streamActive || music.busy}
              onClick={() => {
                triggerHaptic("medium");
                void music.togglePlayPause();
              }}
              className={`flex h-15 w-15 items-center justify-center rounded-full active:scale-92 transition cursor-pointer disabled:opacity-40 ${
                isLightStage
                  ? "bg-stone-900 text-stone-50 shadow-[0_8px_24px_rgba(28,25,23,0.28)]"
                  : "bg-white text-black shadow-[0_8px_28px_rgba(255,255,255,0.28)]"
              }`}
              title={isPlaying ? "Pause" : "Play"}
            >
              {isPlaying ? <Pause size={26} fill="currentColor" /> : <Play size={26} fill="currentColor" style={{ marginLeft: 3 }} />}
            </button>

            <button
              type="button"
              onClick={() => {
                triggerHaptic("light");
                music.playNext();
              }}
              disabled={music.activeTracks.length === 0}
              className={`p-2.5 rounded-full cursor-pointer transition active:scale-90 disabled:opacity-35 ${
                isLightStage ? "text-stone-900 hover:text-black" : "text-white/92 hover:text-white"
              }`}
              title="Next"
            >
              <SkipForward size={26} fill="currentColor" />
            </button>

            <button
              type="button"
              onClick={() => {
                triggerHaptic("selection");
                music.toggleRepeat();
              }}
              className={`p-2.5 rounded-full cursor-pointer transition active:scale-90 ${
                music.repeatOn
                  ? isLightStage
                    ? "text-sky-700"
                    : "text-sky-300"
                  : isLightStage
                    ? "text-stone-600 hover:text-stone-900"
                    : "text-white/50 hover:text-white"
              }`}
              title="Repeat"
            >
              <Repeat size={18} />
            </button>
          </div>

          {/* Row 3: Sleek Apple Music Volume Bar */}
          <div className="flex items-center gap-3 max-w-md mx-auto">
            <button
              type="button"
              onClick={() => music.changeVolume(music.volume === 0 ? lastVolRef.current || 80 : 0)}
              className={`cursor-pointer shrink-0 ${isLightStage ? "text-stone-700 hover:text-stone-900" : "text-white/65 hover:text-white"}`}
              title={music.volume === 0 ? "Unmute" : "Mute"}
            >
              <DynamicSpeakerIcon volume={music.volume} muted={music.volume === 0} size={15} />
            </button>
            <AppleMusicScrubber
              value={music.volume}
              max={100}
              lightMode={isLightStage}
              fillClassName={isLightStage ? "bg-stone-800/85" : "bg-white/85"}
              onChangeLive={(v) => music.changeVolume(Math.round(v))}
              onCommit={(v) => music.changeVolume(Math.round(v))}
              className="flex-1"
            />
            <span className={`font-mono text-[11px] num w-8 text-right ${isLightStage ? "text-stone-700" : "text-white/52"}`}>
              {music.volume}%
            </span>
          </div>

          {/* Row 4: Apple Music Minimalist Bottom Utility Bar (Themes · Scroll Lyrics · Sing · Zen) */}
          <div className="flex items-center justify-between gap-2 max-w-md mx-auto pt-0.5">
            <button
              type="button"
              onClick={() => {
                triggerHaptic("selection");
                setStylesOpen((v) => !v);
                setToolsOpen(false);
              }}
              className={`lg-morph-pill flex-1 justify-center h-9 px-3 text-[11.5px] font-semibold ${stylesOpen ? "is-active" : ""}`}
              title="Choose Stage Theme"
            >
              <Palette size={14} className="shrink-0" />
              <span className="truncate">{KARAOKE_SKINS.find((s) => s.key === skin)?.label ?? "Theme"}</span>
            </button>
            <button
              type="button"
              onClick={() => {
                triggerHaptic("selection");
                setScrollLyricsMode((v) => !v);
              }}
              className={`lg-morph-pill h-9 px-3.5 text-[11.5px] font-semibold shrink-0 ${isScrollRiverActive ? "is-active" : ""}`}
              title="Scrollable Tap-to-Seek Lyrics"
            >
              <ListMusic size={14} /> Lyrics
            </button>
            <button
              type="button"
              onClick={() => {
                triggerHaptic("selection");
                music.changeEq(music.eqMode === "karaoke_cut" ? "flat" : "karaoke_cut");
              }}
              className={`lg-morph-pill h-9 px-3.5 text-[11.5px] font-semibold shrink-0 ${
                music.eqMode === "karaoke_cut" ? "is-active" : ""
              }`}
              title="Toggle Karaoke Vocal Cut"
            >
              <Mic size={14} /> Sing
            </button>
            <button
              type="button"
              onClick={() => {
                triggerHaptic("light");
                setAmbientClean(true);
              }}
              className="lg-morph-pill h-9 w-9 justify-center p-0 shrink-0"
              title="Isolate Lyrics (Zen Focus)"
            >
              <EyeOff size={15} />
            </button>
          </div>
        </footer>
      )}
    </div>,
    document.body,
  );
}
