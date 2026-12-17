import { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { X } from "lucide-react";
import { syncNativeIosChrome, triggerHaptic } from "../lib/haptics";

interface IosGlassSheetProps {
  open: boolean;
  onClose: () => void;
  title: string;
  subtitle?: string;
  headerRight?: React.ReactNode;
  children: React.ReactNode;
}

/**
 * Genuine Apple iOS 26 Draggable Liquid Glass Bottom Sheet.
 * Supports 1:1 finger-tracked swipe-down dismissal with rubber-band upward pull
 * and crisp velocity-aware spring settling.
 */
export function IosGlassSheet({
  open,
  onClose,
  title,
  subtitle,
  headerRight,
  children,
}: IosGlassSheetProps) {
  const [dragY, setDragY] = useState(0);
  const [dragging, setDragging] = useState(false);
  const startYRef = useRef(0);
  const lastYRef = useRef(0);
  const lastTsRef = useRef(0);
  const velRef = useRef(0);

  useEffect(() => {
    if (open) {
      setDragY(0);
      setDragging(false);
      syncNativeIosChrome({ hideTabBar: true });
      return () => {
        syncNativeIosChrome({ hideTabBar: false });
      };
    }
    return undefined;
  }, [open]);

  if (!open) return null;

  const onDragStart = (e: React.PointerEvent<HTMLDivElement>) => {
    e.currentTarget.setPointerCapture(e.pointerId);
    startYRef.current = e.clientY;
    lastYRef.current = e.clientY;
    lastTsRef.current = performance.now();
    velRef.current = 0;
    setDragging(true);
  };

  const onDragMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!dragging) return;
    const now = performance.now();
    const dt = Math.max(1, now - lastTsRef.current);
    velRef.current = (e.clientY - lastYRef.current) / dt; // px/ms
    lastYRef.current = e.clientY;
    lastTsRef.current = now;

    const dy = e.clientY - startYRef.current;
    if (dy < 0) {
      // Authentic iOS upward rubber-band resistance
      setDragY(-Math.pow(-dy, 0.62));
    } else {
      setDragY(dy);
    }
  };

  const onDragEnd = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!dragging) return;
    try {
      e.currentTarget.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    setDragging(false);
    if (dragY > 95 || velRef.current > 0.55) {
      triggerHaptic("light");
      onClose();
    } else {
      setDragY(0);
    }
  };

  const backdropAlpha = Math.max(0.1, 0.56 * (1 - Math.max(0, dragY) / 420));

  const sheetContent = (
    <div className="ios-sheet-root" role="dialog" aria-modal="true" aria-label={title}>
      <div
        className="ios-sheet-backdrop"
        style={{ backgroundColor: `rgba(3, 6, 14, ${backdropAlpha.toFixed(3)})` }}
        onClick={() => {
          triggerHaptic("light");
          onClose();
        }}
      />
      <div
        className="ios-sheet-surface"
        style={{
          transform: `translate3d(0, ${dragY.toFixed(1)}px, 0)`,
          transition: dragging ? "none" : "transform 420ms cubic-bezier(0.22, 1.18, 0.36, 1)",
        }}
      >
        {/* Draggable Grabber + Header */}
        <div
          className="ios-sheet-drag-zone"
          onPointerDown={onDragStart}
          onPointerMove={onDragMove}
          onPointerUp={onDragEnd}
          onPointerCancel={onDragEnd}
        >
          <div className="ios-sheet-grabber" />
          <div className="flex items-center justify-between gap-3 px-5 pt-2 pb-3 border-b border-white/10">
            <div className="min-w-0">
              <h3 className="text-[16px] font-bold text-white tracking-tight truncate">{title}</h3>
              {subtitle && <p className="text-[11.5px] text-white/50 truncate">{subtitle}</p>}
            </div>
            <div className="flex items-center gap-2 shrink-0">
              {headerRight}
              <button
                type="button"
                onClick={() => {
                  triggerHaptic("light");
                  onClose();
                }}
                className="flex h-8 w-8 items-center justify-center rounded-full bg-white/10 border border-white/15 text-white/75 active:scale-90 transition cursor-pointer"
                aria-label="Close"
              >
                <X size={15} />
              </button>
            </div>
          </div>
        </div>

        {/* Scrollable Sheet Content */}
        <div className="ios-sheet-body">{children}</div>
      </div>
    </div>
  );

  return typeof document !== "undefined" ? createPortal(sheetContent, document.body) : sheetContent;
}
