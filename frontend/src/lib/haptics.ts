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

/**
 * Installs Telegram-iOS-inspired TouchEffect radial specular finger glow (`--tg-x`, `--tg-y`)
 * + elastic press tracking + native Apple Taptic Engine feedback across interactive glass controls.
 */
export function installGlobalIosHaptics(): () => void {
  let activeEl: HTMLElement | null = null;

  const updateTouchCoords = (el: HTMLElement, ev: PointerEvent) => {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) return;
    const xPct = Math.max(0, Math.min(100, ((ev.clientX - r.left) / r.width) * 100));
    const yPct = Math.max(0, Math.min(100, ((ev.clientY - r.top) / r.height) * 100));
    el.style.setProperty("--tg-x", `${xPct.toFixed(1)}%`);
    el.style.setProperty("--tg-y", `${yPct.toFixed(1)}%`);
  };

  const onPointerDown = (ev: PointerEvent) => {
    const el = ev.target instanceof Element
      ? (ev.target.closest(
          "button, [role='button'], .nova-btn, .nova-seg-btn, .nova-cc-btn, .nova-mobile-orb, .tg-touch-glass, .ios26-glass-pill, .apple-cam-hud-pill, .apple-cam-hud-icon, .apple-mode-half, .nv-ctrl, .nv-chip, .nv-eq-step-btn, .nv-eq-current-btn, .dynamic-island",
        ) as HTMLElement | null)
      : null;
    if (!el || (el as HTMLButtonElement).disabled) return;

    activeEl = el;
    updateTouchCoords(el, ev);
    el.classList.add("is-tg-pressed");

    if (el.closest(".nova-mobile-dock")) return; // Dock manages its own detent haptics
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
      el.classList.contains("apple-cam-hud-pill") ||
      el.classList.contains("apple-cam-hud-icon") ||
      el.classList.contains("apple-mode-half") ||
      el.classList.contains("nv-chip") ||
      el.closest(".ios26-sliding-seg")
    ) {
      triggerHaptic("selection");
    } else {
      triggerHaptic("light");
    }
  };

  const onPointerMove = (ev: PointerEvent) => {
    if (activeEl) updateTouchCoords(activeEl, ev);
  };

  const clearPressed = () => {
    if (activeEl) {
      activeEl.classList.remove("is-tg-pressed");
      activeEl = null;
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
