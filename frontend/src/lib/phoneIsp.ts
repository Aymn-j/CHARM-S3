/**
 * Client-Side Phone / Offline Cleanup ISP Engine (`CHARM-S3 v1.4`)
 * Runs 100% locally in iPhone Safari PWA, Android Capacitor/BlueStacks, or Laptop browser
 * with zero Python backend required — calibrates raw GC2145/OV3660 JPEGs on device.
 */
import type { AspectRatio, EditParams } from "./types";

const clamp01 = (v: number) => (v < 0 ? 0 : v > 1 ? 1 : v);

function aspectTarget(aspect: AspectRatio | undefined): number {
  switch (aspect) {
    case "16:9":
      return 16 / 9;
    case "1:1":
      return 1;
    case "3:4":
      return 3 / 4;
    case "9:16":
      return 9 / 16;
    default:
      return 4 / 3;
  }
}

export async function processRawFileOnDevice(
  fileOrBlob: Blob,
  edit: EditParams,
  maxEdge = 1600,
): Promise<{ blob: Blob; url: string; width: number; height: number; ms: number }> {
  const t0 = performance.now();
  const bmp = await createImageBitmap(fileOrBlob);
  let sw = bmp.width;
  let sh = bmp.height;
  if (Math.max(sw, sh) > maxEdge) {
    const sc = maxEdge / Math.max(sw, sh);
    sw = Math.max(64, Math.round(sw * sc));
    sh = Math.max(64, Math.round(sh * sc));
  }

  // Draw initial rotated canvas
  const rot = ((edit.rotate ?? 0) % 360 + 360) % 360;
  const swap = rot === 90 || rot === 270;
  const rawCanvas = document.createElement("canvas");
  rawCanvas.width = sw;
  rawCanvas.height = sh;
  const rawCtx = rawCanvas.getContext("2d", { willReadFrequently: true });
  if (!rawCtx) throw new Error("Canvas 2D unavailable");
  rawCtx.drawImage(bmp, 0, 0, sw, sh);
  bmp.close();

  const srcData = rawCtx.getImageData(0, 0, sw, sh);
  const s = srcData.data;

  // 1. Shades-of-Gray + black-floor estimation on strided grid
  let p2r = 1, p2g = 1, p2b = 1;
  let rPow = 0, gPow = 0, bPow = 0, cnt = 0;
  for (let y = 0; y < sh; y += 6) {
    for (let x = 0; x < sw; x += 6) {
      const i = (y * sw + x) * 4;
      const r = s[i] / 255;
      const g = s[i + 1] / 255;
      const b = s[i + 2] / 255;
      if (r < p2r) p2r = r;
      if (g < p2g) p2g = g;
      if (b < p2b) p2b = b;
      const mx = Math.max(r, g, b);
      const purple = Math.min(r, b) - g;
      if (mx > 0.04 && mx < 0.78 && purple < 0.06) {
        rPow += Math.pow(Math.max(r, 1e-4), 4);
        gPow += Math.pow(Math.max(g, 1e-4), 4);
        bPow += Math.pow(Math.max(b, 1e-4), 4);
        cnt++;
      }
    }
  }
  let gR = 1, gG = 1, gB = 1;
  if (edit.ir_fix && cnt > 20) {
    const lr = Math.pow(rPow / cnt, 0.25);
    const lg = Math.pow(gPow / cnt, 0.25);
    const lb = Math.pow(bPow / cnt, 0.25);
    const mean = (lr + lg + lb) / 3;
    gR = Math.min(1.8, Math.max(0.65, (mean / Math.max(lr, 1e-4)) * 1.03));
    gG = Math.min(1.8, Math.max(0.65, (mean / Math.max(lg, 1e-4)) * 0.96));
    gB = Math.min(1.8, Math.max(0.65, (mean / Math.max(lb, 1e-4)) * 1.02));
  }
  const pMin = Math.min(p2r, p2g, p2b);
  const offR = Math.min(0.18, Math.max(0, p2r - pMin)) * 0.9;
  const offG = Math.min(0.18, Math.max(0, p2g - pMin)) * 0.9;
  const offB = Math.min(0.18, Math.max(0, p2b - pMin)) * 0.9;

  // 2. Output dimensions after rotate + aspect crop (R14: swap aspect on 90/270 rotation)
  const rw = swap ? sh : sw;
  const rh = swap ? sw : sh;
  const baseAr = aspectTarget(edit.aspect);
  const targetAr = swap ? 1 / baseAr : baseAr;
  let cw = rw, ch = rh, cx0 = 0, cy0 = 0;
  if (Math.abs(rw / rh - targetAr) > 0.02) {
    if (rw / rh > targetAr) {
      cw = Math.max(64, Math.round(rh * targetAr));
      cx0 = Math.floor((rw - cw) / 2);
    } else {
      ch = Math.max(64, Math.round(rw / targetAr));
      cy0 = Math.floor((rh - ch) / 2);
    }
  }

  const outCanvas = document.createElement("canvas");
  outCanvas.width = cw;
  outCanvas.height = ch;
  const outCtx = outCanvas.getContext("2d");
  if (!outCtx) throw new Error("Canvas 2D output unavailable");
  const outImg = outCtx.createImageData(cw, ch);
  const d = outImg.data;

  // Fisheye undistort coefficients matching camera_isp.py
  const undS = Math.max(0, Math.min(1, (edit.undistort ?? 25) / 100));
  const thetaEdge = 0.05 + 0.95 * undS;
  const tanEdge = Math.tan(thetaEdge);
  const zoom = 1 / (1 + 0.14 * undS);
  const scx = (sw - 1) * 0.5;
  const scy = (sh - 1) * 0.5;
  const normR = Math.hypot(scx, scy) || 1;

  const expMult = Math.pow(2, (edit.exposure ?? 0) / 50);
  const conMult = 1 + (edit.contrast ?? 0) / 125;
  const hiAmt = (edit.highlights ?? 0) / 100;
  const shAmt = (edit.shadows ?? 0) / 100;
  const satMult = Math.max(0, 1 + (edit.saturation ?? 0) / 100);
  const warmShift = (edit.warmth ?? 0) / 400;
  const vigAmt = (edit.vignette ?? 0) / 100;
  const preset = edit.preset;

  for (let y = 0; y < ch; y++) {
    const oy = y + cy0;
    for (let x = 0; x < cw; x++) {
      const ox = x + cx0;
      // Rotate back into source orientation
      let ux = ox;
      let uy = oy;
      if (rot === 90) {
        ux = oy;
        uy = sh - 1 - ox;
      } else if (rot === 180) {
        ux = sw - 1 - ox;
        uy = sh - 1 - oy;
      } else if (rot === 270) {
        ux = sw - 1 - oy;
        uy = ox;
      }

      // Fisheye Undistort
      let sx = ux;
      let sy = uy;
      if (undS >= 0.03) {
        const dx = ((ux - scx) * zoom) / normR;
        const dy = ((uy - scy) * zoom) / normR;
        const ru = Math.hypot(dx, dy);
        const rSafe = Math.max(ru, 1e-5);
        const sRect = Math.atan(rSafe * tanEdge) / (rSafe * thetaEdge);
        const scale = (1 - 0.18 * undS) * sRect + 0.18 * undS * Math.pow(Math.max(sRect, 1e-4), 0.78);
        sx = Math.min(sw - 1, Math.max(0, Math.round(scx + dx * normR * scale)));
        sy = Math.min(sh - 1, Math.max(0, Math.round(scy + dy * normR * scale)));
      }

      const si = (sy * sw + sx) * 4;
      let r = clamp01((s[si] / 255 - offR) / Math.max(1 - offR, 0.7)) * gR;
      let g = clamp01((s[si + 1] / 255 - offG) / Math.max(1 - offG, 0.7)) * gG;
      let b = clamp01((s[si + 2] / 255 - offB) / Math.max(1 - offB, 0.7)) * gB;

      // IR blowout clamp
      if (edit.ir_fix) {
        const lumPre = 0.299 * r + 0.587 * g + 0.114 * b;
        const purp = Math.max(0, Math.min(r, b) - g);
        const hl = clamp01((lumPre - 0.5) / 0.28) * clamp01(purp / 0.065) * 0.9;
        if (hl > 0.02) {
          r = r * (1 - hl) + lumPre * hl;
          g = g * (1 - hl) + lumPre * hl;
          b = b * (1 - hl) + lumPre * hl;
        }
      }

      // Exposure + highlights/shadows + contrast
      r = clamp01(r * expMult);
      g = clamp01(g * expMult);
      b = clamp01(b * expMult);

      let lum = 0.299 * r + 0.587 * g + 0.114 * b;
      let lumAdj = lum;
      if (Math.abs(hiAmt) > 0.005) {
        const mh = Math.pow(clamp01((lum - 0.52) / 0.48), 1.4);
        lumAdj = clamp01(lumAdj + hiAmt * 0.3 * mh);
      }
      if (Math.abs(shAmt) > 0.005) {
        const ms = Math.pow(clamp01((0.55 - lum) / 0.55), 1.4);
        lumAdj = clamp01(lumAdj + shAmt * 0.34 * ms);
      }
      if (Math.abs(lumAdj - lum) > 1e-4) {
        const rat = Math.min(2.2, Math.max(0.35, (lumAdj + 0.055) / (lum + 0.055)));
        const rem = lumAdj - lum * rat;
        r = clamp01(r * rat + rem);
        g = clamp01(g * rat + rem);
        b = clamp01(b * rat + rem);
      }

      r = clamp01((r - 0.5) * conMult + 0.5);
      g = clamp01((g - 0.5) * conMult + 0.5);
      b = clamp01((b - 0.5) * conMult + 0.5);

      if (
        preset !== "ir_noir" &&
        preset !== "trix_400" &&
        preset !== "leica_mono" &&
        preset !== "nvg_p43" &&
        preset !== "wildlife_ir" &&
        preset !== "flir_thermal"
      ) {
        lum = 0.299 * r + 0.587 * g + 0.114 * b;
        r = clamp01(lum + (r - lum) * satMult + warmShift);
        g = clamp01(lum + (g - lum) * satMult);
        b = clamp01(lum + (b - lum) * satMult - warmShift);
      }

      // Film presets parity (canonical v2 IDs + legacy aliases)
      lum = 0.299 * r + 0.587 * g + 0.114 * b;
      if (preset === "gold94" || preset === "kodak_94") {
        const shad = clamp01(1 - lum * 2.2);
        const high = clamp01((lum - 0.52) / 0.48);
        r = clamp01(r * 0.96 + 0.018 + 0.036 * high - 0.008 * shad);
        g = clamp01(g * 0.96 + 0.018 + 0.014 * high + 0.004 * shad);
        b = clamp01(b * 0.96 + 0.018 + 0.018 * shad - 0.042 * high);
      } else if (preset === "ccd2002" || preset === "ccd_2002") {
        const high = clamp01((lum - 0.54) / 0.46);
        r = clamp01(r * 0.965);
        g = clamp01(g * 1.01 + 0.01 * high);
        b = clamp01(b * 1.045 + 0.022 * high);
      } else if (preset === "wildlife_ir" || preset === "ir_noir") {
        const ir = clamp01(0.66 * r + 0.25 * g + 0.09 * b);
        const irS = ir * ir * (3 - 2 * ir);
        const m = 0.58 * ir + 0.42 * irS;
        r = clamp01(m * 1.015);
        g = m;
        b = clamp01(m * 0.962);
      } else if (preset === "nvg_p43") {
        const m = clamp01(Math.pow(0.28 * r + 0.62 * g + 0.10 * b, 0.88));
        r = clamp01(m * 0.14);
        g = clamp01(m * 1.08);
        b = clamp01(m * 0.28);
      } else if (preset === "flir_thermal") {
        const t = clamp01(lum);
        if (t < 0.33) {
          const u = t / 0.33;
          r = clamp01(0.08 + 0.42 * u);
          g = clamp01(0.02 + 0.06 * u);
          b = clamp01(0.25 + 0.45 * u);
        } else if (t < 0.66) {
          const u = (t - 0.33) / 0.33;
          r = clamp01(0.50 + 0.48 * u);
          g = clamp01(0.08 + 0.42 * u);
          b = clamp01(0.70 - 0.60 * u);
        } else {
          const u = (t - 0.66) / 0.34;
          r = 1.0;
          g = clamp01(0.50 + 0.50 * u);
          b = clamp01(0.10 + 0.86 * u);
        }
      } else if (preset === "polaroid" || preset === "polaroid_fade") {
        const shad = clamp01(1 - lum * 2.0);
        r = clamp01(r * 0.94 + 0.02 + 0.022 * (1 - shad) - 0.01 * shad);
        g = clamp01(g * 0.94 + 0.02 + 0.012 * shad + 0.008 * (1 - shad));
        b = clamp01(b * 0.94 + 0.02 + 0.018 * shad - 0.026 * (1 - shad));
      } else if (preset === "cyber_neon" || preset === "cyber_teal") {
        const shad = clamp01(1 - lum * 1.9);
        const high = clamp01((lum - 0.6) / 0.4);
        r = clamp01(r + 0.045 * high - 0.052 * shad);
        g = clamp01(g + 0.026 * shad + 0.006 * high);
        b = clamp01(b + 0.088 * shad - 0.025 * high);
      } else if (preset === "velvia_50") {
        r = clamp01(r * 1.03 - 0.01 * (1 - lum));
        g = clamp01(g * 1.04);
        b = clamp01(b * 1.02 + 0.01 * clamp01(lum - 0.4));
      } else if (preset === "leica_mono" || preset === "trix_400") {
        const bw = clamp01(0.42 * r + 0.46 * g + 0.12 * b);
        const bws = bw * bw * (3 - 2 * bw);
        const m = 0.45 * bw + 0.55 * bws;
        r = m;
        g = m;
        b = m;
      }

      if (vigAmt > 0.01) {
        const nx = (x - cw * 0.5) / Math.max(1, cw * 0.5);
        const ny = (y - ch * 0.5) / Math.max(1, ch * 0.5);
        const r2 = nx * nx + ny * ny;
        const vf = Math.max(0.14, 1 - 0.52 * vigAmt * Math.pow(r2, 1.15));
        r *= vf;
        g *= vf;
        b *= vf;
      }

      const di = (y * cw + x) * 4;
      d[di] = Math.round(clamp01(r) * 255);
      d[di + 1] = Math.round(clamp01(g) * 255);
      d[di + 2] = Math.round(clamp01(b) * 255);
      d[di + 3] = 255;
    }
  }

  outCtx.putImageData(outImg, 0, 0);
  const blob = await new Promise<Blob>((resolve, reject) =>
    outCanvas.toBlob((b) => (b ? resolve(b) : reject(new Error("Encode failed"))), "image/jpeg", 0.94),
  );
  return {
    blob,
    url: URL.createObjectURL(blob),
    width: cw,
    height: ch,
    ms: Math.round(performance.now() - t0),
  };
}
