export type HapticKind = "light" | "medium" | "heavy" | "selection" | "success" | "warning" | "error";

interface WebKitWindow extends Window {
  webkit?: {
    messageHandlers?: {
      charmHaptic?: {
        postMessage: (kind: string) => void;
      };
    };
  };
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
 * Installs a single lightweight pointerdown listener so every Apple-style button,
 * tab bar pill, segmented control, and Quick-Snap orb fires crisp iPhone Taptic Engine feedback.
 */
export function installGlobalIosHaptics(): () => void {
  const onPointerDown = (ev: PointerEvent) => {
    const el = ev.target instanceof Element ? ev.target.closest("button, [role='button'], .ios-tab-btn, .nova-seg-btn, .nova-mobile-orb") : null;
    if (!el || (el as HTMLButtonElement).disabled) return;
    if (el.classList.contains("nova-mobile-orb") || el.classList.contains("nova-btn-primary")) {
      triggerHaptic("medium");
    } else if (el.classList.contains("ios-tab-btn") || el.classList.contains("nova-seg-btn") || el.classList.contains("svp-item")) {
      triggerHaptic("selection");
    } else {
      triggerHaptic("light");
    }
  };
  window.addEventListener("pointerdown", onPointerDown, { passive: true });
  return () => window.removeEventListener("pointerdown", onPointerDown);
}
