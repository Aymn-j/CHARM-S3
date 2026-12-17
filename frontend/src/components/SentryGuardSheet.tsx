import { Bell, Eye, ShieldCheck, Trash2 } from "lucide-react";
import { api } from "../lib/api";
import { triggerHaptic } from "../lib/haptics";
import type { SentrySensitivity, SentryStatus, SentryZone } from "../lib/types";
import { IosGlassSheet } from "./IosGlassSheet";

interface SentryGuardSheetProps {
  open: boolean;
  onClose: () => void;
  sentry: SentryStatus | undefined;
  isIosNative?: boolean;
  onUpdate: (patch: {
    enabled?: boolean;
    cooldown_s?: number;
    sensitivity?: SentrySensitivity;
    zone?: SentryZone;
    capture_mode?: "photo" | "live_photo";
    chime?: boolean;
    show_boxes?: boolean;
  }) => Promise<void>;
  onClearLog: () => Promise<void>;
  onOpenPhoto: (pid: string) => void;
}

const ZONE_CARDS: { key: SentryZone; label: string; box: { left: string; top: string; width: string; height: string } }[] = [
  { key: "full", label: "Full", box: { left: "6%", top: "8%", width: "88%", height: "84%" } },
  { key: "left", label: "Left", box: { left: "6%", top: "8%", width: "44%", height: "84%" } },
  { key: "center", label: "Center", box: { left: "24%", top: "12%", width: "52%", height: "76%" } },
  { key: "right", label: "Right", box: { left: "50%", top: "8%", width: "44%", height: "84%" } },
];

export function SentryGuardSheet({
  open,
  onClose,
  sentry,
  isIosNative = false,
  onUpdate,
  onClearLog,
  onOpenPhoto,
}: SentryGuardSheetProps) {
  const armed = Boolean(sentry?.enabled);
  const curZone = sentry?.zone ?? "full";
  const curSens = sentry?.sensitivity ?? "balanced";
  const curCap = sentry?.capture_mode ?? "photo";
  const curCool = sentry?.cooldown_s ?? 12;
  const chimeOn = sentry?.chime !== false;
  const boxesOn = sentry?.show_boxes !== false;

  return (
    <IosGlassSheet
      open={open}
      onClose={onClose}
      title="Sentry Guard"
      subtitle={
        armed
          ? `${isIosNative ? "Apple Neural Engine" : "On-Device AI"} · Watching for people`
          : "Auto-snap & alert when someone enters frame"
      }
    >
      <div className="space-y-4">
        {/* Master Arm Toggle Card */}
        <button
          type="button"
          onClick={() => {
            triggerHaptic(armed ? "light" : "success");
            void onUpdate({ enabled: !armed });
          }}
          className={`w-full flex items-center justify-between gap-3 rounded-2xl p-4 border transition cursor-pointer ${
            armed
              ? "bg-emerald-500/18 border-emerald-400/45 shadow-[0_0_24px_rgba(16,185,129,0.20)]"
              : "bg-white/[0.055] border-white/12"
          }`}
        >
          <div className="flex items-center gap-3 min-w-0 text-left">
            <span
              className={`flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl border ${
                armed
                  ? "bg-emerald-400/20 border-emerald-300/50 text-emerald-300"
                  : "bg-white/10 border-white/15 text-white/60"
              }`}
            >
              <ShieldCheck size={22} />
            </span>
            <div className="min-w-0">
              <div className="text-[15px] font-bold text-white leading-tight">
                {armed ? "Sentry Armed" : "Sentry Standby"}
              </div>
              <div className="text-[11.5px] text-white/55 truncate mt-0.5">
                {armed
                  ? `${sentry?.detections ?? 0} alerts · ${sentry?.faces ?? 0} in frame right now`
                  : "Tap to arm automatic person detection"}
              </div>
            </div>
          </div>

          {/* Native-style Apple Switch */}
          <span className={`ios-switch ${armed ? "is-on" : ""}`} aria-hidden="true">
            <span className="ios-switch-thumb" />
          </span>
        </button>

        {/* Visual Interactive Zone Selector */}
        <div className="space-y-2">
          <div className="flex items-center justify-between px-0.5">
            <span className="text-[12px] font-semibold text-white/75">Detection Zone</span>
            <span className="text-[11px] font-medium text-white/45 capitalize">{curZone} Frame</span>
          </div>
          <div className="grid grid-cols-4 gap-2">
            {ZONE_CARDS.map((z) => {
              const active = curZone === z.key;
              return (
                <button
                  key={z.key}
                  type="button"
                  onClick={() => {
                    triggerHaptic("selection");
                    void onUpdate({ zone: z.key });
                  }}
                  className={`flex flex-col items-center gap-1.5 rounded-2xl p-2 border transition cursor-pointer ${
                    active
                      ? "bg-amber-400/16 border-amber-300/55 shadow-[0_0_16px_rgba(251,191,36,0.18)]"
                      : "bg-white/[0.045] border-white/10"
                  }`}
                >
                  <div className="relative w-full aspect-[4/3] rounded-lg bg-black/55 border border-white/10 overflow-hidden">
                    <div
                      className={`absolute rounded-[4px] border ${
                        active
                          ? "border-amber-300 bg-amber-400/28"
                          : "border-white/30 bg-white/10"
                      }`}
                      style={z.box}
                    />
                  </div>
                  <span className={`text-[11px] font-semibold ${active ? "text-amber-200" : "text-white/65"}`}>
                    {z.label}
                  </span>
                </button>
              );
            })}
          </div>
        </div>

        {/* Clean Apple Grouped Settings Rows */}
        <div className="rounded-2xl bg-white/[0.045] border border-white/10 divide-y divide-white/[0.08] overflow-hidden">
          <div className="p-3.5 flex items-center justify-between gap-3">
            <span className="text-[13px] font-semibold text-white/85">Sensitivity</span>
            <div className="nova-seg-group grid grid-cols-3 gap-0.5 w-[186px]">
              {(
                [
                  ["low", "Low"],
                  ["balanced", "Auto"],
                  ["high", "High"],
                ] as const
              ).map(([sk, sl]) => (
                <button
                  key={sk}
                  type="button"
                  onClick={() => {
                    triggerHaptic("selection");
                    void onUpdate({ sensitivity: sk });
                  }}
                  className={`nova-seg-btn text-[11px] ${curSens === sk ? "active" : ""}`}
                >
                  {sl}
                </button>
              ))}
            </div>
          </div>

          <div className="p-3.5 flex items-center justify-between gap-3">
            <span className="text-[13px] font-semibold text-white/85">On Trigger</span>
            <div className="nova-seg-group grid grid-cols-2 gap-0.5 w-[186px]">
              {(
                [
                  ["photo", "3MP Photo"],
                  ["live_photo", "Live Clip"],
                ] as const
              ).map(([ck, cl]) => (
                <button
                  key={ck}
                  type="button"
                  onClick={() => {
                    triggerHaptic("selection");
                    void onUpdate({ capture_mode: ck });
                  }}
                  className={`nova-seg-btn text-[11px] ${curCap === ck ? "active" : ""}`}
                >
                  {cl}
                </button>
              ))}
            </div>
          </div>

          <div className="p-3.5 flex items-center justify-between gap-3">
            <span className="text-[13px] font-semibold text-white/85">Cooldown</span>
            <div className="nova-seg-group grid grid-cols-3 gap-0.5 w-[186px]">
              {[8, 12, 25].map((sec) => (
                <button
                  key={sec}
                  type="button"
                  onClick={() => {
                    triggerHaptic("selection");
                    void onUpdate({ cooldown_s: sec });
                  }}
                  className={`nova-seg-btn text-[11px] font-mono ${curCool === sec ? "active" : ""}`}
                >
                  {sec}s
                </button>
              ))}
            </div>
          </div>

          <button
            type="button"
            onClick={() => {
              triggerHaptic("light");
              void onUpdate({ chime: !chimeOn });
            }}
            className="w-full p-3.5 flex items-center justify-between gap-3 cursor-pointer"
          >
            <span className="flex items-center gap-2.5 text-[13px] font-semibold text-white/85">
              <Bell size={15} className="text-white/55" /> Alert Chime
            </span>
            <span className={`ios-switch ${chimeOn ? "is-on" : ""}`}>
              <span className="ios-switch-thumb" />
            </span>
          </button>

          <button
            type="button"
            onClick={() => {
              triggerHaptic("light");
              void onUpdate({ show_boxes: !boxesOn });
            }}
            className="w-full p-3.5 flex items-center justify-between gap-3 cursor-pointer"
          >
            <span className="flex items-center gap-2.5 text-[13px] font-semibold text-white/85">
              <Eye size={15} className="text-white/55" /> Show AI Detection Boxes
            </span>
            <span className={`ios-switch ${boxesOn ? "is-on" : ""}`}>
              <span className="ios-switch-thumb" />
            </span>
          </button>
        </div>

        {/* Recent Detections Strip */}
        {(sentry?.events?.length ?? 0) > 0 && (
          <div className="space-y-2 pt-1">
            <div className="flex items-center justify-between px-0.5">
              <span className="text-[12px] font-semibold text-white/75">Recent Alerts</span>
              <button
                type="button"
                onClick={() => {
                  triggerHaptic("light");
                  void onClearLog();
                }}
                className="flex items-center gap-1 text-[11.5px] font-semibold text-rose-300/85 hover:text-rose-200 cursor-pointer"
              >
                <Trash2 size={12} /> Clear
              </button>
            </div>
            <div className="flex gap-2.5 overflow-x-auto no-scrollbar pb-1">
              {(sentry?.events ?? []).slice(0, 8).map((ev) => (
                <button
                  key={`${ev.photo_id}_${ev.ts}`}
                  type="button"
                  onClick={() => {
                    onClose();
                    onOpenPhoto(ev.photo_id);
                  }}
                  className="shrink-0 w-28 rounded-2xl border border-white/15 bg-black/50 overflow-hidden text-left active:scale-95 transition cursor-pointer"
                >
                  <img
                    src={api.fileUrl(ev.photo_id, "thumb")}
                    alt={ev.reason}
                    className="w-full h-16 object-cover"
                  />
                  <div className="px-2 py-1.5 text-[10px] font-medium text-white/85 truncate">{ev.reason}</div>
                </button>
              ))}
            </div>
          </div>
        )}
      </div>
    </IosGlassSheet>
  );
}
