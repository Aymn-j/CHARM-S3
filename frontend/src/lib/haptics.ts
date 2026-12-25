export type HapticKind = "light" | "medium" | "heavy" | "selection" | "success" | "warning" | "error";

interface WebKitWindow extends Window {
  webkit?: {
    messageHandlers?: {
      charmHaptic?: {
        postMessage: (kind: string) => void;
      };
      charmChrome?: {
        postMessage: (payload: Record<string, unknown>) => void;
      };
      charmNative?: {
        postMessage: (payload: Record<string, unknown>) => void;
      };
    };
  };
}

export function isNativeIosWebView(): boolean {
  try {
    const w = window as unknown as WebKitWindow;
    return Boolean(w.webkit?.messageHandlers?.charmChrome);
  } catch {
    return false;
  }
}

export function openNativeModal(payload: Record<string, unknown>): boolean {
  try {
    const w = window as unknown as WebKitWindow;
    const handler = w.webkit?.messageHandlers?.charmNative;
    if (handler) {
      handler.postMessage(payload);
      return true;
    }
    return false;
  } catch {
    return false;
  }
}

export function syncNativeIosChrome(payload: { tab?: string; photos?: number; hideTabBar?: boolean }): void {
  try {
    const w = window as unknown as WebKitWindow;
    w.webkit?.messageHandlers?.charmChrome?.postMessage(payload);
  } catch {
    /* ignore */
  }
}

export function triggerHaptic(kind: HapticKind = "light"): void {
  try {
    const w = window as unknown as WebKitWindow;
    const handler = w.webkit?.messageHandlers?.charmHaptic;
    if (handler) {
      handler.postMessage(kind);
      return;
    }
    if (typeof navigator !== "undefined" && "vibrate" in navigator) {
      navigator.vibrate(kind === "heavy" || kind === "medium" ? 14 : 6);
    }
  } catch {
    /* ignore */
  }
}

const INTERACTIVE_GLASS_SELECTOR = [
  "button",
  "[role='button']",
  ".nova-btn",
  ".nova-seg-btn",
  ".nova-cc-btn",
  ".nova-mobile-orb",
  ".tg-touch-glass",
  ".ios26-glass-pill",
  ".lg-morph-pill",
  ".apple-cam-hud-pill",
  ".apple-cam-hud-icon",
  ".apple-mode-half",
  ".nv-ctrl",
  ".nv-eq-chip",
  ".nv-eq-step-btn",
  ".nv-eq-current-btn",
  ".dynamic-island",
].join(", ");

/**
 * Installs authentic Apple iOS 26 Liquid Glass interactive physics across the whole app:
 * - Touch-point luminous whitish specular bloom (`--tg-x`, `--tg-y`)
 * - Gentle glassy magnification on press (`.is-tg-pressed`)
 * - Rubber-band magnetic finger drag (`--tg-dx`, `--tg-dy`, `.is-tg-dragging`) with elastic spring snap-back
 * - Native Apple Taptic Engine feedback on press
 */
export function installGlobalIosHaptics(): () => void {
  let activeEl: HTMLElement | null = null;
  let activeRect: DOMRect | null = null;
  let startX = 0;
  let startY = 0;
  let allowMagneticDrag = false;

  const updateTouchCoords = (el: HTMLElement, rect: DOMRect, clientX: number, clientY: number) => {
    if (rect.width <= 0 || rect.height <= 0) return;
    const xPct = Math.max(0, Math.min(100, ((clientX - rect.left) / rect.width) * 100));
    const yPct = Math.max(0, Math.min(100, ((clientY - rect.top) / rect.height) * 100));
    el.style.setProperty("--tg-x", `${xPct.toFixed(1)}%`);
    el.style.setProperty("--tg-y", `${yPct.toFixed(1)}%`);
  };

  const rubberBand = (delta: number, limit: number): number => {
    const sign = delta < 0 ? -1 : 1;
    const abs = Math.abs(delta);
    // Subtle Apple viscous glass drag: crisp resistance so elements feel physically anchored
    return sign * ((abs * 0.22 * limit) / (abs * 0.22 + limit));
  };

  const onPointerDown = (ev: PointerEvent) => {
    const el = ev.target instanceof Element
      ? (ev.target.closest(INTERACTIVE_GLASS_SELECTOR) as HTMLElement | null)
      : null;
    if (!el || (el as HTMLButtonElement).disabled) return;

    activeEl = el;
    activeRect = el.getBoundingClientRect();
    startX = ev.clientX;
    startY = ev.clientY;
    // Allow rubber-band magnetic finger drag on glass pills, HUD controls & buttons (not inside segmented sliders or range inputs)
    allowMagneticDrag =
      !el.closest(".ios26-sliding-seg") &&
      !el.closest(".apple-mode-pill-shell") &&
      !el.closest(".nova-mobile-dock") &&
      !el.classList.contains("tg-shutter-ring") &&
      !el.classList.contains("no-magnetic-drag");

    updateTouchCoords(el, activeRect, ev.clientX, ev.clientY);
    el.style.setProperty("--tg-dx", "0px");
    el.style.setProperty("--tg-dy", "0px");
    el.classList.add("is-tg-pressed");

    if (el.closest(".nova-mobile-dock")) return;
    if (
      el.classList.contains("nova-mobile-orb") ||
      el.classList.contains("nova-btn-primary") ||
      el.classList.contains("tg-shutter-core") ||
      el.classList.contains("nv-ctrl-play")
    ) {
      triggerHaptic("medium");
    } else if (
      el.classList.contains("nova-seg-btn") ||
      el.classList.contains("svp-item") ||
      el.classList.contains("ios-mode-chip") ||
      el.classList.contains("ios26-glass-pill") ||
      el.classList.contains("lg-morph-pill") ||
      el.classList.contains("apple-cam-hud-pill") ||
      el.classList.contains("apple-cam-hud-icon") ||
      el.classList.contains("apple-mode-half") ||
      el.classList.contains("nv-eq-chip") ||
      el.closest(".ios26-sliding-seg")
    ) {
      triggerHaptic("selection");
    } else {
      triggerHaptic("light");
    }
  };

  const onPointerMove = (ev: PointerEvent) => {
    if (!activeEl || !activeRect) return;
    updateTouchCoords(activeEl, activeRect, ev.clientX, ev.clientY);
    if (!allowMagneticDrag) return;
    const rawDx = ev.clientX - startX;
    const rawDy = ev.clientY - startY;
    if (Math.hypot(rawDx, rawDy) > 4.5) {
      activeEl.classList.add("is-tg-dragging");
      const dx = rubberBand(rawDx, 10);
      const dy = rubberBand(rawDy, 8);
      activeEl.style.setProperty("--tg-dx", `${dx.toFixed(1)}px`);
      activeEl.style.setProperty("--tg-dy", `${dy.toFixed(1)}px`);
    }
  };

  const clearPressed = () => {
    if (activeEl) {
      activeEl.classList.remove("is-tg-dragging");
      activeEl.classList.remove("is-tg-pressed");
      activeEl.style.setProperty("--tg-dx", "0px");
      activeEl.style.setProperty("--tg-dy", "0px");
      activeEl = null;
      activeRect = null;
      allowMagneticDrag = false;
    }
  };

  window.addEventListener("pointerdown", onPointerDown, { passive: true });
  window.addEventListener("pointermove", onPointerMove, { passive: true });
  window.addEventListener("pointerup", clearPressed, { passive: true });
  window.addEventListener("pointercancel", clearPressed, { passive: true });
  return () => {
    window.removeEventListener("pointerdown", onPointerDown);
    window.removeEventListener("pointermove", onPointerMove);
    window.removeEventListener("pointerup", clearPressed);
    window.removeEventListener("pointercancel", clearPressed);
  };
}
