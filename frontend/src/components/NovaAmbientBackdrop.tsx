import { useEffect, useRef } from "react";

export type NovaThemeKey = "ember" | "midnight" | "liquid-glass" | "aurora" | "forest";

const AURORA_PALETTES: Record<NovaThemeKey, string[]> = {
  ember: ["#2d0707", "#5c1111", "#3a0b19", "#781d0f", "#140406"],
  midnight: ["#1e1300", "#3a2202", "#140e04", "#2a1803", "#080602"],
  "liquid-glass": ["#0d2254", "#1b3f80", "#2f1b68", "#0d4a6e", "#07112a"],
  aurora: ["#1a0e45", "#093a47", "#36125c", "#113d34", "#09081c"],
  forest: ["#052e16", "#0b4628", "#063b2b", "#134e2a", "#031409"],
};

export function NovaAmbientBackdrop({ theme, auroraOn }: { theme: NovaThemeKey; auroraOn: boolean }) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    if (!auroraOn) return;
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d", { alpha: false });
    if (!ctx) return;

    const palette = AURORA_PALETTES[theme] ?? AURORA_PALETTES.ember;
    const hexRgb = (hex: string) => {
      const r = parseInt(hex.slice(1, 3), 16);
      const g = parseInt(hex.slice(3, 5), 16);
      const b = parseInt(hex.slice(5, 7), 16);
      return `${r},${g},${b}`;
    };
    const rgbs = palette.map(hexRgb);

    let w = 0;
    let h = 0;
    const resize = () => {
      w = Math.max(240, Math.floor(window.innerWidth * 0.5));
      h = Math.max(160, Math.floor(window.innerHeight * 0.5));
      canvas.width = w;
      canvas.height = h;
    };
    resize();
    window.addEventListener("resize", resize, { passive: true });

    const orbs = Array.from({ length: 5 }, (_, i) => ({
      x: Math.random(),
      y: Math.random(),
      r: 0.22 + Math.random() * 0.26,
      vx: (Math.random() - 0.5) * 0.00022,
      vy: (Math.random() - 0.5) * 0.00016,
      phase: Math.random() * Math.PI * 2,
      speed: 0.0008 + Math.random() * 0.0007,
      rgb: rgbs[i % rgbs.length],
    }));

    let raf = 0;
    let lastDraw = 0;
    let ticks = 0;
    const draw = (ts: number) => {
      raf = requestAnimationFrame(draw);
      if (document.hidden || ts - lastDraw < 42) return;
      lastDraw = ts;
      ticks++;

      ctx.fillStyle = theme === "midnight" ? "#000000" : "#050408";
      ctx.fillRect(0, 0, w, h);

      ctx.globalCompositeOperation = "lighter";
      const minDim = Math.min(w, h);
      for (const orb of orbs) {
        orb.x += orb.vx + Math.sin(ticks * 0.006 + orb.phase) * 0.00015;
        orb.y += orb.vy + Math.cos(ticks * 0.005 + orb.phase) * 0.00012;
        if (orb.x < -0.25) orb.x = 1.25;
        if (orb.x > 1.25) orb.x = -0.25;
        if (orb.y < -0.25) orb.y = 1.25;
        if (orb.y > 1.25) orb.y = -0.25;

        const cx = orb.x * w;
        const cy = orb.y * h;
        const rad = orb.r * (0.9 + 0.14 * Math.sin(orb.phase + ticks * orb.speed)) * minDim * 1.35;
        const g = ctx.createRadialGradient(cx, cy, 0, cx, cy, rad);
        g.addColorStop(0, `rgba(${orb.rgb}, 0.50)`);
        g.addColorStop(0.55, `rgba(${orb.rgb}, 0.18)`);
        g.addColorStop(1, `rgba(${orb.rgb}, 0)`);
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(cx, cy, rad, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.globalCompositeOperation = "source-over";
    };
    raf = requestAnimationFrame(draw);
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("resize", resize);
    };
  }, [theme, auroraOn]);

  return (
    <>
      {auroraOn && <canvas ref={canvasRef} id="nova-aurora-canvas" style={{ opacity: 0.72 }} aria-hidden="true" />}
      <div className="nova-backdrop-mesh" style={{ opacity: auroraOn ? 0.58 : 1 }} aria-hidden="true" />
      <div className="nova-grain" aria-hidden="true" />
    </>
  );
}
