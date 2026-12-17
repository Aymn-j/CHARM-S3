import { BookOpen, Camera, Image as ImageIcon, Mic, MonitorPlay, PauseCircle, Sliders, Usb, Wifi } from "lucide-react";
import type { StatusResp } from "../lib/types";
import type { NovaThemeKey } from "./NovaAmbientBackdrop";
import { CharmLogo } from "./CharmLogo";
import { NovaControlCenter, type VizMode } from "./NovaControlCenter";

export function NovaHeader({
  tab,
  setTab,
  photosCount,
  lecturesCount,
  status,
  connected,
  demo,
  onToggleDemo,
  onTogglePauseUsb,
  theme,
  setTheme,
  auroraOn,
  setAuroraOn,
  ultraGlass,
  setUltraGlass,
  vizMode,
  setVizMode,
  volume,
  onChangeVolume,
  irPwm,
  onChangeIrPwm,
  hifiPriority,
  onToggleHifi,
  lyricsEnabled,
  onToggleLyrics,
  onReinitCam,
  onRefreshAll,
}: {
  tab: "camera" | "darkroom" | "lecture" | "quran";
  setTab: (t: "camera" | "darkroom" | "lecture" | "quran") => void;
  photosCount: number;
  lecturesCount: number;
  status: StatusResp | null;
  connected: boolean;
  demo: boolean;
  onToggleDemo: () => Promise<void>;
  onTogglePauseUsb: () => Promise<void>;
  theme: NovaThemeKey;
  setTheme: (t: NovaThemeKey) => void;
  auroraOn: boolean;
  setAuroraOn: (v: boolean) => void;
  ultraGlass: boolean;
  setUltraGlass: (v: boolean) => void;
  vizMode: VizMode;
  setVizMode: (m: VizMode) => void;
  volume?: number;
  onChangeVolume?: (v: number) => void;
  irPwm?: number;
  onChangeIrPwm?: (v: number) => void;
  hifiPriority?: boolean;
  onToggleHifi?: () => void;
  lyricsEnabled?: boolean;
  onToggleLyrics?: () => void;
  onReinitCam?: () => Promise<void>;
  onRefreshAll?: () => Promise<void>;
}) {
  const isRec = Boolean(status?.lecture?.recording);
  const islandClass = isRec
    ? "state-rec"
    : connected
      ? "state-live"
      : demo
        ? "state-demo"
        : "";

  return (
    <header className="nova-topbar">
      <div className="mx-auto max-w-7xl px-3.5 sm:px-6 min-h-14 sm:min-h-16 py-2 flex items-center justify-between gap-2 flex-nowrap">
        {/* Left: Luxury Obsidian Lens Squircle on iPhone/Mobile, Prism Mark on Desktop */}
        <div className="flex items-center gap-2.5 shrink-0 min-w-0">
          <img
            src="/apple-touch-icon.png"
            alt="CHARM-S3"
            className="md:hidden h-9 w-9 rounded-[11px] object-cover ring-1 ring-white/25 shadow-[0_6px_18px_rgba(0,0,0,0.45)] shrink-0"
          />
          <span className="hidden md:inline-flex shrink-0">
            <CharmLogo size={34} />
          </span>
          <span className="leading-tight min-w-0">
            <span className="flex items-center gap-1.5 text-[15px] sm:text-[15px] font-bold text-white tracking-tight">
                CHARM-S3
                <span className="hidden sm:inline-block rounded-full px-1.5 py-0.5 text-[9px] font-mono font-bold uppercase tracking-wider bg-sky-400/15 text-sky-200 border border-sky-300/25">
                  v2.0 GLASS
                </span>
              </span>
              <span className="block text-[10.5px] sm:text-[11px] font-mono text-white/50 whitespace-nowrap truncate max-w-[148px] sm:max-w-none">
                {connected
                  ? `${status?.telemetry?.sensor ?? "OV3660"} · ${(status?.telemetry?.fps ?? 0).toFixed(1)} FPS`
                  : demo
                    ? "iOS Demo Optics"
                    : status?.ios_native
                      ? "iPhone Studio"
                      : `${status?.telemetry?.sensor ?? "OV3660"}${status?.accel ? ` · ${status.accel.replace("NVIDIA DirectML (1-Slot)", "DirectML")}` : ""}`}
              </span>
            </span>
          </div>

          {/* Center: iOS 26 Translucent Segmented Nav Pill (Desktop / Tablet; Mobile uses bottom dock) */}
          <nav className="hidden md:flex stats-view-pill shrink-0">
          <button
            type="button"
            onClick={() => setTab("camera")}
            className={`svp-item ${tab === "camera" ? "active" : ""}`}
          >
            <Camera size={14} /> Live Viewfinder
          </button>

          <button
            type="button"
            onClick={() => setTab("darkroom")}
            className={`svp-item ${tab === "darkroom" ? "active" : ""}`}
          >
            <Sliders size={14} />
            <span>Darkroom</span>
            <span className="rounded-full bg-white/12 px-1.5 py-0.5 text-[10px] font-mono font-bold text-white/85 num">
              {photosCount}
            </span>
          </button>

          <button
            type="button"
            onClick={() => setTab("lecture")}
            className={`svp-item ${tab === "lecture" ? "active" : ""}`}
          >
            <Mic size={14} />
            <span>Audio &amp; Speaker</span>
            {isRec ? (
              <span className="rounded-full bg-rose-500 px-1.5 py-0.5 text-[10px] font-mono font-bold text-white animate-pulse num">
                REC {Math.floor(status?.lecture?.elapsed_s ?? 0)}s
              </span>
            ) : (
              <span className="rounded-full bg-white/12 px-1.5 py-0.5 text-[10px] font-mono font-bold text-white/85 num">
                {lecturesCount}
              </span>
            )}
          </button>

          <button
            type="button"
            onClick={() => setTab("quran")}
            className={`svp-item ${tab === "quran" ? "active" : ""}`}
          >
            <BookOpen size={14} />
            <span>Quran &amp; Radio</span>
            {status?.speaker?.is_radio && status?.speaker?.playing && (
              <span className="h-2 w-2 rounded-full bg-emerald-400 animate-ping" />
            )}
          </button>
        </nav>

        {/* Right: Morphing Dynamic Hardware Island + USB Controls + NOVA Control Center */}
        <div className="flex items-center gap-2 shrink-0">
          {/* Mobile Compact Interactive Status Pill (tapping toggles Demo when offline — zero header crowding!) */}
          <button
            type="button"
            title={status?.status_msg}
            onClick={() => {
              if (!connected && !status?.standalone) void onToggleDemo();
            }}
            className={`md:hidden dynamic-island h-9 px-3 text-[11px] ${islandClass}`}
          >
            <span
              className={`h-2 w-2 rounded-full shrink-0 ${
                isRec
                  ? "bg-rose-500 animate-ping"
                  : connected
                    ? "bg-emerald-400 animate-pulse"
                    : demo
                      ? "bg-sky-400 animate-pulse"
                      : "bg-white/35"
              }`}
            />
            {isRec ? (
              <span>REC {Math.floor(status?.lecture?.elapsed_s ?? 0)}s</span>
            ) : connected ? (
              <span>Live</span>
            ) : demo ? (
              <span>Demo</span>
            ) : (
              <span>Try Demo</span>
            )}
          </button>

          {/* Desktop Full Dynamic Hardware Island */}
          <span title={status?.status_msg} className={`hidden md:inline-flex dynamic-island ${islandClass}`}>
            <span
              className={`h-2 w-2 rounded-full ${
                isRec
                  ? "bg-rose-500 animate-ping"
                  : connected
                    ? "bg-emerald-400 animate-pulse"
                    : demo
                      ? "bg-sky-400 animate-pulse"
                      : "bg-white/30"
              }`}
            />
            {isRec ? (
              <span>MIC REC · {Math.floor(status?.lecture?.elapsed_s ?? 0)}s</span>
            ) : connected ? (
              <span className="flex items-center gap-1.5">
                {status?.standalone ? <Wifi size={12} /> : <Usb size={12} />}
                {status?.standalone ? (status?.wifi_sta ? `Wi-Fi · ${status?.ip || "charm.local"}` : "ESP32 AP") : status?.port} · {(status?.telemetry?.fps ?? 0).toFixed(1)} FPS
              </span>
            ) : demo ? (
              <span className="flex items-center gap-1.5">
                <MonitorPlay size={12} /> Demo Stream
              </span>
            ) : (
              <span className="flex items-center gap-1.5">
                <ImageIcon size={12} className="opacity-60" /> Hardware Offline
              </span>
            )}
          </span>

          {!connected && !status?.standalone && (
            <button
              type="button"
              onClick={() => void onToggleDemo()}
              className="hidden md:inline-flex nova-btn h-9 px-3 text-xs rounded-full"
            >
              {demo ? "Stop Demo" : "Demo Stream"}
            </button>
          )}

          {!status?.standalone && !status?.ios_native && (
            <button
              type="button"
              title="Pause Python COM lock so Arduino / FLASH_CAMERA.bat can upload firmware"
              onClick={() => void onTogglePauseUsb()}
              className={`nova-btn h-9 px-3 text-xs rounded-full ${status?.paused ? "nova-btn-amber" : ""}`}
            >
              <PauseCircle size={14} /> {status?.paused ? "Resume USB" : "Release USB"}
            </button>
          )}

          <NovaControlCenter
            theme={theme}
            setTheme={setTheme}
            auroraOn={auroraOn}
            setAuroraOn={setAuroraOn}
            ultraGlass={ultraGlass}
            setUltraGlass={setUltraGlass}
            vizMode={vizMode}
            setVizMode={setVizMode}
            status={status}
            volume={volume}
            onChangeVolume={onChangeVolume}
            irPwm={irPwm}
            onChangeIrPwm={onChangeIrPwm}
            hifiPriority={hifiPriority}
            onToggleHifi={onToggleHifi}
            lyricsEnabled={lyricsEnabled}
            onToggleLyrics={onToggleLyrics}
            onReinitCam={onReinitCam}
            onRefreshAll={onRefreshAll}
          />
        </div>
      </div>
    </header>
  );
}
