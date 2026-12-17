import { useEffect, useRef, useState } from "react";
import {
  Activity,
  Bluetooth,
  Captions,
  Check,
  Copy,
  RefreshCw,
  RotateCcw,
  SlidersHorizontal,
  Sparkles,
  SunMedium,
  Volume2,
  Waves,
  Wifi,
  Zap,
} from "lucide-react";
import { api } from "../lib/api";
import type { StatusResp } from "../lib/types";
import type { NovaThemeKey } from "./NovaAmbientBackdrop";

export type VizMode =
  | "silk_ribbon"
  | "xo_crimson"
  | "chrome_rings"
  | "velvet_bars"
  | "harmonic"
  | "carrier"
  | "phase"
  | "spectrum"
  | "bars_mirror"
  | "spectrogram"
  | "lissajous"
  | "radial_orb"
  | "matrix_3d"
  | "dna_helix";

export const VIZ_MODES: { key: VizMode; label: string; sub: string }[] = [
  { key: "silk_ribbon", label: "Liquid Silk", sub: "Velvet Aurora" },
  { key: "xo_crimson", label: "XO Ember", sub: "After Hours" },
  { key: "chrome_rings", label: "Chrome Rings", sub: "3D Orbital" },
  { key: "velvet_bars", label: "Velvet Bars", sub: "Mirror Glass" },
  { key: "harmonic", label: "Sin / Cos", sub: "Multi-f wave" },
  { key: "carrier", label: "RGB Carrier", sub: "Lo / Mid / Hi" },
  { key: "phase", label: "Phase Ribbon", sub: "Dual Sin+Cos" },
  { key: "spectrum", label: "FFT dB Glow", sub: "20Hz–12kHz" },
  { key: "bars_mirror", label: "Mirror Bars", sub: "Neon Symm" },
  { key: "spectrogram", label: "Spectrogram", sub: "Heatmap dB×Hz" },
  { key: "lissajous", label: "Lissajous XY", sub: "CRT Phase" },
  { key: "radial_orb", label: "Radial Orb", sub: "360° Pulse" },
  { key: "matrix_3d", label: "3D Horizon", sub: "Synth Ridge" },
  { key: "dna_helix", label: "DNA Helix", sub: "Dual Strand" },
];

const THEMES: { key: NovaThemeKey; label: string; dot: string }[] = [
  { key: "ember", label: "Ember", dot: "#ff6b4a" },
  { key: "midnight", label: "Midnight", dot: "#ff9f0a" },
  { key: "liquid-glass", label: "Liquid", dot: "#60b8ff" },
  { key: "aurora", label: "Aurora", dot: "#c084fc" },
  { key: "forest", label: "Forest", dot: "#3dd68c" },
];

export function NovaControlCenter({
  theme,
  setTheme,
  auroraOn,
  setAuroraOn,
  ultraGlass,
  setUltraGlass,
  vizMode,
  setVizMode,
  status,
  volume,
  onChangeVolume,
  irPwm,
  onChangeIrPwm,
  hifiPriority = true,
  onToggleHifi,
  lyricsEnabled = true,
  onToggleLyrics,
  onReinitCam,
  onRefreshAll,
}: {
  theme: NovaThemeKey;
  setTheme: (t: NovaThemeKey) => void;
  auroraOn: boolean;
  setAuroraOn: (v: boolean) => void;
  ultraGlass: boolean;
  setUltraGlass: (v: boolean) => void;
  vizMode: VizMode;
  setVizMode: (m: VizMode) => void;
  status?: StatusResp | null;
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
  const [open, setOpen] = useState(false);
  const [pairToken, setPairToken] = useState<string | null>(null);
  const [copiedPair, setCopiedPair] = useState(false);
  const [busyAction, setBusyAction] = useState<string | null>(null);
  const [wifiNets, setWifiNets] = useState<{ ssid: string; rssi: number; ch: number }[]>([]);
  const [wifiSsid, setWifiSsid] = useState("");
  const [wifiPass, setWifiPass] = useState("");
  const [wifiMsg, setWifiMsg] = useState<string | null>(null);
  const [bleOwner, setBleOwner] = useState("");
  const [bleDevices, setBleDevices] = useState<{ name: string; addr: string; rssi: number; owner: boolean }[]>([]);
  const wrapRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    const onDocClick = (e: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener("click", onDocClick);
    return () => document.removeEventListener("click", onDocClick);
  }, []);

  useEffect(() => {
    if (status?.ble_owner && !bleOwner) setBleOwner(status.ble_owner);
  }, [status?.ble_owner, bleOwner]);

  useEffect(() => {
    if (!open || pairToken || status?.standalone) return;
    api.authSession().then((r) => {
      if (r.token) setPairToken(r.token);
    }).catch(() => {});
  }, [open, pairToken, status?.standalone]);

  const copyPairUrl = async () => {
    if (!pairToken) return;
    const url = `${window.location.origin}/?token=${pairToken}`;
    try {
      await navigator.clipboard.writeText(url);
      setCopiedPair(true);
      setTimeout(() => setCopiedPair(false), 1800);
    } catch {
      /* ignore clipboard deny */
    }
  };

  const connected = Boolean(status?.connected);
  const fps = status?.telemetry?.fps ?? 0;
  const psramMb = ((status?.telemetry?.psram_free_kb ?? 0) / 1024).toFixed(1);
  const underruns = status?.speaker?.underruns ?? status?.telemetry?.spk_underruns ?? 0;

  return (
    <div className="nova-cc-wrap" ref={wrapRef}>
      <button
        type="button"
        onClick={(e) => {
          e.stopPropagation();
          setOpen((v) => !v);
        }}
        className={`nova-cc-btn ${open ? "cc-open" : ""}`}
        title="NOVA OS Control Center — Hardware, Audio, Scopes & Glass"
        aria-label="NOVA Control Center"
      >
        <SlidersHorizontal size={15} />
      </button>

      {open && (
        <div className="nova-cc-panel" onClick={(e) => e.stopPropagation()}>
          {/* Top Header + Live Telemetry Micro-Strip */}
          <div className="space-y-1.5">
            <div className="flex items-center justify-between">
              <span className="cc-title flex items-center gap-1.5">
                <span
                  className={`inline-block h-1.5 w-1.5 rounded-full ${
                    connected ? "bg-emerald-400 animate-pulse" : "bg-amber-400"
                  }`}
                />
                NOVA CONTROL CENTER
              </span>
              <span className="font-mono text-[9.5px] text-white/45">v1.4 GLASS</span>
            </div>

            {status && (
              <div className="grid grid-cols-4 gap-1 rounded-xl border border-white/10 bg-white/[0.04] px-2 py-1.5 text-center font-mono">
                <div>
                  <div className="text-[8.5px] text-white/40 uppercase">Link</div>
                  <div className={`text-[10px] font-bold ${connected ? "text-emerald-300" : "text-amber-300"}`}>
                    {connected ? status.port : status.demo ? "DEMO" : "OFF"}
                  </div>
                </div>
                <div>
                  <div className="text-[8.5px] text-white/40 uppercase">Cam</div>
                  <div className="text-[10px] font-bold text-white/90 num">{fps.toFixed(1)}fps</div>
                </div>
                <div>
                  <div className="text-[8.5px] text-white/40 uppercase">PSRAM</div>
                  <div className="text-[10px] font-bold text-sky-300 num">{psramMb}M</div>
                </div>
                <div>
                  <div className="text-[8.5px] text-white/40 uppercase">Underrun</div>
                  <div className={`text-[10px] font-bold num ${underruns === 0 ? "text-emerald-300" : "text-amber-300"}`}>
                    {underruns}
                  </div>
                </div>
              </div>
            )}
          </div>

          {/* 5 Liquid Glass Accent Orbs */}
          <div className="grid grid-cols-5 gap-1">
            {THEMES.map((t) => (
              <button
                key={t.key}
                type="button"
                onClick={() => setTheme(t.key)}
                className={`cc-theme-dot ${theme === t.key ? "active" : ""}`}
              >
                <span
                  className="h-4 w-4 rounded-full border border-white/25"
                  style={{
                    background: t.dot,
                    boxShadow: theme === t.key ? `0 0 10px ${t.dot}` : undefined,
                  }}
                />
                <span>{t.label}</span>
              </button>
            ))}
          </div>

          {/* 2x2 iOS Control Tiles */}
          <div className="grid grid-cols-2 gap-1.5">
            <button
              type="button"
              onClick={() => setAuroraOn(!auroraOn)}
              className={`cc-tile ${auroraOn ? "active" : ""}`}
            >
              <span className="flex h-6 w-6 items-center justify-center rounded-lg bg-white/10 text-white">
                <Waves size={13} />
              </span>
              <span className="font-mono text-[10px] font-bold tracking-wider uppercase text-white/90">Aurora BG</span>
              <span className="text-[10px] text-white/45">{auroraOn ? "Animated" : "Static"}</span>
            </button>

            <button
              type="button"
              onClick={() => setUltraGlass(!ultraGlass)}
              className={`cc-tile ${ultraGlass ? "active" : ""}`}
            >
              <span className="flex h-6 w-6 items-center justify-center rounded-lg bg-white/10 text-white">
                <Sparkles size={13} />
              </span>
              <span className="font-mono text-[10px] font-bold tracking-wider uppercase text-white/90">Liquid Blur</span>
              <span className="text-[10px] text-white/45">{ultraGlass ? "Ultra iOS26" : "Crisp"}</span>
            </button>

            {onToggleHifi && (
              <button
                type="button"
                onClick={onToggleHifi}
                className={`cc-tile ${hifiPriority ? "active" : ""}`}
                title="Pause hidden camera stream during audio playback so USB-CDC delivers zero-stutter Hi-Fi audio"
              >
                <span className="flex h-6 w-6 items-center justify-center rounded-lg bg-white/10 text-emerald-300">
                  <Zap size={13} />
                </span>
                <span className="font-mono text-[10px] font-bold tracking-wider uppercase text-white/90">Hi-Fi Lock</span>
                <span className="text-[10px] text-white/45">{hifiPriority ? "USB Exclusive" : "Shared"}</span>
              </button>
            )}

            {onToggleLyrics && (
              <button
                type="button"
                onClick={onToggleLyrics}
                className={`cc-tile ${lyricsEnabled ? "active" : ""}`}
                title="Live synced lyrics under Now Playing card"
              >
                <span className="flex h-6 w-6 items-center justify-center rounded-lg bg-white/10 text-violet-300">
                  <Captions size={13} />
                </span>
                <span className="font-mono text-[10px] font-bold tracking-wider uppercase text-white/90">Live Lyrics</span>
                <span className="text-[10px] text-white/45">{lyricsEnabled ? "Synced CC" : "Off"}</span>
              </button>
            )}
          </div>

          {/* Live iOS Capsule Sliders for Speaker Volume & IR940 */}
          {(onChangeVolume || onChangeIrPwm) && (
            <div className="space-y-2 rounded-2xl border border-white/10 bg-white/[0.04] p-2.5">
              {onChangeVolume && typeof volume === "number" && (
                <div className="space-y-1">
                  <div className="flex items-center justify-between text-[10px] font-mono text-white/75">
                    <span className="flex items-center gap-1.5">
                      <Volume2 size={11} className="text-sky-300" /> Speaker Vol
                    </span>
                    <span className="text-sky-300 font-bold num">{volume}%</span>
                  </div>
                  <div className="fmp-panel-vol-wrap">
                    <div className="fmp-panel-vol-fill" style={{ width: `${volume}%` }} />
                    <input
                      type="range"
                      className="fmp-panel-vol-slider"
                      min={0}
                      max={100}
                      value={volume}
                      onChange={(e) => onChangeVolume(Number(e.target.value))}
                    />
                  </div>
                </div>
              )}

              {onChangeIrPwm && typeof irPwm === "number" && (
                <div className="space-y-1">
                  <div className="flex items-center justify-between text-[10px] font-mono text-white/75">
                    <span className="flex items-center gap-1.5">
                      <SunMedium size={11} className="text-emerald-300" /> IR 940nm Fill
                    </span>
                    <span className="text-emerald-300 font-bold num">{Math.round((irPwm / 255) * 100)}%</span>
                  </div>
                  <div className="fmp-panel-vol-wrap">
                    <div
                      className="fmp-panel-vol-fill"
                      style={{
                        width: `${(irPwm / 255) * 100}%`,
                        background: "linear-gradient(90deg, #10b981 0%, #34d399 100%)",
                      }}
                    />
                    <input
                      type="range"
                      className="fmp-panel-vol-slider"
                      min={0}
                      max={255}
                      value={irPwm}
                      onChange={(e) => onChangeIrPwm(Number(e.target.value))}
                    />
                  </div>
                </div>
              )}
            </div>
          )}

          {/* 10 Audio Signal Scope Modes */}
          <div className="space-y-1.5 pt-1 border-t border-white/10">
            <div className="flex items-center justify-between">
              <span className="cc-title flex items-center gap-1">
                <Activity size={10} /> Audio Signal Scope ({VIZ_MODES.length})
              </span>
              <span className="font-mono text-[9px] text-white/35">dB × Hz</span>
            </div>
            <div className="grid grid-cols-2 gap-1">
              {VIZ_MODES.map((m) => (
                <button
                  key={m.key}
                  type="button"
                  onClick={() => setVizMode(m.key)}
                  className={`rounded-xl border px-2 py-1.5 text-left transition cursor-pointer ${
                    vizMode === m.key
                      ? "border-[var(--accent)] bg-[rgba(var(--accent-rgb),0.16)] text-white"
                      : "border-white/10 bg-white/[0.04] text-white/70 hover:bg-white/[0.08]"
                  }`}
                >
                  <div className="text-[10px] font-bold leading-tight truncate">{m.label}</div>
                  <div className="text-[8.5px] font-mono opacity-55 leading-tight mt-0.5 truncate">{m.sub}</div>
                </button>
              ))}
            </div>
          </div>

          {/* Quick Hardware + Phone Pairing Actions */}
          <div className="space-y-1.5 pt-1 border-t border-white/10">
            {(onReinitCam || onRefreshAll) && (
              <div className="grid grid-cols-2 gap-1.5">
                {onReinitCam && (
                  <button
                    type="button"
                    disabled={!connected || busyAction !== null}
                    onClick={async () => {
                      setBusyAction("reinit");
                      try {
                        await onReinitCam();
                      } finally {
                        setBusyAction(null);
                      }
                    }}
                    className="nova-btn h-8 px-2 text-[10.5px] rounded-xl justify-center"
                  >
                    <RotateCcw size={11} /> {busyAction === "reinit" ? "Resetting..." : "Re-Init Cam"}
                  </button>
                )}
                {onRefreshAll && (
                  <button
                    type="button"
                    disabled={busyAction !== null}
                    onClick={async () => {
                      setBusyAction("sync");
                      try {
                        await onRefreshAll();
                      } finally {
                        setBusyAction(null);
                      }
                    }}
                    className="nova-btn h-8 px-2 text-[10.5px] rounded-xl justify-center"
                  >
                    <RefreshCw size={11} /> {busyAction === "sync" ? "Syncing..." : "Sync State"}
                  </button>
                )}
              </div>
            )}

            {(status?.standalone || status?.ios_native) && (
              <div className="space-y-2 pt-1.5 border-t border-white/10">
                {status?.ios_native && (
                  <div className="space-y-1.5 pb-1.5 border-b border-white/10">
                    <div className="flex items-center justify-between">
                      <span className="cc-title flex items-center gap-1">
                        <Zap size={10} /> iOS Camera Link
                      </span>
                      <span className="font-mono text-[9px] text-sky-300 truncate max-w-[140px]">
                        {status.esp_host || "http://192.168.4.1"}
                      </span>
                    </div>
                    <div className="grid grid-cols-2 gap-1">
                      {["http://192.168.4.1", "http://charm.local"].map((h) => (
                        <button
                          key={h}
                          type="button"
                          onClick={async () => {
                            await fetch("/api/ios/host", {
                              method: "POST",
                              headers: { "Content-Type": "application/json" },
                              body: JSON.stringify({ host: h }),
                            });
                            if (onRefreshAll) await onRefreshAll();
                          }}
                          className={`h-7 rounded-lg text-[9.5px] font-mono border cursor-pointer ${
                            (status.esp_host || "") === h
                              ? "border-sky-400/70 bg-sky-500/20 text-white"
                              : "border-white/10 bg-white/[0.04] text-white/70"
                          }`}
                        >
                          {h.replace("http://", "")}
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                <div className="flex items-center justify-between">
                  <span className="cc-title flex items-center gap-1">
                    <Wifi size={10} /> ESP32 Wi-Fi &amp; 2.4 GHz
                  </span>
                  <span className="font-mono text-[9px] text-emerald-300">
                    {status.wifi_sta ? `${status.ip} · ${status.rssi ?? 0}dBm` : `AP · ${status.ip || "192.168.4.1"}`}
                  </span>
                </div>

                <div className="flex gap-1.5">
                  <button
                    type="button"
                    disabled={busyAction !== null}
                    onClick={async () => {
                      setBusyAction("wscan");
                      setWifiMsg(null);
                      try {
                        const list = await api.puckWifiScan();
                        setWifiNets(list);
                        setWifiMsg(`Found ${list.length} networks`);
                      } catch {
                        setWifiMsg("Scan failed");
                      } finally {
                        setBusyAction(null);
                      }
                    }}
                    className="nova-btn h-7 px-2.5 text-[10px] rounded-lg flex-1 justify-center"
                  >
                    <Wifi size={11} /> {busyAction === "wscan" ? "Scanning…" : "Scan Wi-Fi"}
                  </button>
                  <a
                    href="/lite"
                    className="nova-btn h-7 px-2.5 text-[10px] rounded-lg justify-center"
                    title="Open ultra-light backup page"
                  >
                    Lite UI
                  </a>
                </div>

                {wifiNets.length > 0 && (
                  <div className="space-y-1.5">
                    <div
                      className="grid gap-0.5 items-end h-7 px-1 rounded-lg bg-black/35 border border-white/10"
                      style={{ gridTemplateColumns: "repeat(13, minmax(0, 1fr))" }}
                    >
                      {Array.from({ length: 13 }, (_, idx) => {
                        const ch = idx + 1;
                        const cnt = wifiNets.filter((n) => n.ch === ch).length;
                        const pct = Math.min(100, Math.max(12, cnt * 28));
                        return (
                          <div key={ch} className="flex flex-col items-center justify-end h-full">
                            <div
                              className="w-full rounded-t-sm"
                              style={{
                                height: `${pct}%`,
                                background: cnt === 0 ? "rgba(255,255,255,0.12)" : cnt <= 2 ? "#34d399" : "#fbbf24",
                              }}
                              title={`Ch ${ch}: ${cnt} APs`}
                            />
                          </div>
                        );
                      })}
                    </div>
                    <div className="max-h-24 overflow-y-auto space-y-1">
                      {wifiNets.slice(0, 8).map((n, i) => (
                        <button
                          key={`${n.ssid}-${i}`}
                          type="button"
                          onClick={() => setWifiSsid(n.ssid)}
                          className={`w-full flex items-center justify-between px-2 py-1 rounded-lg text-[10px] font-mono border transition cursor-pointer ${
                            wifiSsid === n.ssid
                              ? "border-sky-400/60 bg-sky-500/15 text-white"
                              : "border-white/10 bg-white/[0.03] text-white/75 hover:bg-white/[0.08]"
                          }`}
                        >
                          <span className="truncate max-w-[140px]">{n.ssid || "(hidden)"}</span>
                          <span className="text-[9px] text-white/50">Ch{n.ch} · {n.rssi}dBm</span>
                        </button>
                      ))}
                    </div>
                  </div>
                )}

                <div className="space-y-1">
                  <input
                    type="text"
                    value={wifiSsid}
                    onChange={(e) => setWifiSsid(e.target.value)}
                    placeholder="Phone Hotspot or Home Wi-Fi SSID"
                    className="w-full h-7 px-2 rounded-lg bg-black/40 border border-white/15 text-[10.5px] text-white placeholder:text-white/35 outline-none focus:border-sky-400/60"
                  />
                  <div className="flex gap-1">
                    <input
                      type="password"
                      value={wifiPass}
                      onChange={(e) => setWifiPass(e.target.value)}
                      placeholder="Wi-Fi Password"
                      className="flex-1 h-7 px-2 rounded-lg bg-black/40 border border-white/15 text-[10.5px] text-white placeholder:text-white/35 outline-none focus:border-sky-400/60"
                    />
                    <button
                      type="button"
                      disabled={!wifiSsid.trim() || busyAction !== null}
                      onClick={async () => {
                        setBusyAction("wcfg");
                        setWifiMsg("Connecting…");
                        try {
                          const r = await api.puckWifiConfig(wifiSsid.trim(), wifiPass);
                          setWifiMsg(r.ok ? `Connected: http://${r.ip} (or charm.local)` : (r.err || "Could not connect"));
                          if (onRefreshAll) await onRefreshAll();
                        } catch {
                          setWifiMsg("Timed out — check password");
                        } finally {
                          setBusyAction(null);
                        }
                      }}
                      className="nova-btn nova-btn-primary h-7 px-2.5 text-[10px] rounded-lg shrink-0"
                    >
                      Join
                    </button>
                  </div>
                  {wifiMsg && <div className="text-[9.5px] font-mono text-sky-300/90 px-0.5">{wifiMsg}</div>}
                </div>

                {/* BLE 5.0 Phone Shutter & Presence Auto-Disarm */}
                <div className="space-y-1.5 pt-1.5 border-t border-white/10">
                  <div className="flex items-center justify-between">
                    <span className="cc-title flex items-center gap-1">
                      <Bluetooth size={10} /> BLE 5.0 Engine
                    </span>
                    <span className="font-mono text-[9px] text-white/55">
                      {status.ble_mode === 1
                        ? status.ble_connected
                          ? "HID Paired"
                          : "HID Ready"
                        : status.ble_mode === 2
                          ? "Presence Radar"
                          : "Off"}
                    </span>
                  </div>
                  <div className="grid grid-cols-3 gap-1">
                    {[
                      { m: 0, lbl: "Off" },
                      { m: 1, lbl: "Shutter" },
                      { m: 2, lbl: "Radar" },
                    ].map((b) => (
                      <button
                        key={b.m}
                        type="button"
                        disabled={busyAction !== null}
                        onClick={async () => {
                          setBusyAction(`ble_${b.m}`);
                          try {
                            await api.puckBleConfig({ mode: b.m, owner: bleOwner });
                            if (onRefreshAll) await onRefreshAll();
                          } finally {
                            setBusyAction(null);
                          }
                        }}
                        className={`h-7 rounded-lg text-[10px] font-semibold border transition cursor-pointer ${
                          (status.ble_mode ?? 0) === b.m
                            ? "border-sky-400/70 bg-sky-500/20 text-white"
                            : "border-white/10 bg-white/[0.04] text-white/65 hover:bg-white/[0.08]"
                        }`}
                      >
                        {b.lbl}
                      </button>
                    ))}
                  </div>
                  {(status.ble_mode ?? 0) === 2 && (
                    <div className="space-y-1">
                      <div className="flex gap-1">
                        <input
                          type="text"
                          value={bleOwner}
                          onChange={(e) => setBleOwner(e.target.value)}
                          placeholder="Owner phone name / MAC"
                          className="flex-1 h-7 px-2 rounded-lg bg-black/40 border border-white/15 text-[10px] text-white placeholder:text-white/35 outline-none"
                        />
                        <button
                          type="button"
                          disabled={busyAction !== null}
                          onClick={async () => {
                            setBusyAction("bscan");
                            try {
                              await api.puckBleConfig({ mode: 2, owner: bleOwner });
                              setBleDevices(await api.puckBleScan());
                            } finally {
                              setBusyAction(null);
                            }
                          }}
                          className="nova-btn h-7 px-2 text-[10px] rounded-lg shrink-0"
                        >
                          {busyAction === "bscan" ? "…" : "Scan"}
                        </button>
                      </div>
                      {bleDevices.length > 0 && (
                        <div className="max-h-20 overflow-y-auto space-y-0.5">
                          {bleDevices.slice(0, 6).map((d, i) => (
                            <button
                              key={`${d.addr}-${i}`}
                              type="button"
                              onClick={() => setBleOwner(d.name || d.addr)}
                              className="w-full flex items-center justify-between px-2 py-0.5 rounded bg-white/[0.04] text-[9.5px] font-mono text-white/75 hover:bg-white/10 cursor-pointer"
                            >
                              <span className="truncate max-w-[135px]">{d.name || d.addr}</span>
                              <span className={d.owner ? "text-emerald-300" : "text-white/45"}>{d.rssi}dBm</span>
                            </button>
                          ))}
                        </div>
                      )}
                    </div>
                  )}
                </div>
              </div>
            )}

            {pairToken && !status?.standalone && (
              <button
                type="button"
                onClick={() => void copyPairUrl()}
                className="cc-tile w-full"
                title="Copy authenticated LAN / Tailscale pairing URL for iPhone or BlueStacks"
              >
                <div className="flex items-center justify-between w-full">
                  <span className="font-mono text-[10px] font-bold tracking-wider uppercase text-sky-300">
                    Phone / Tailscale Pair
                  </span>
                  {copiedPair ? <Check size={12} className="text-emerald-400" /> : <Copy size={12} className="text-white/60" />}
                </div>
                <span className="text-[10px] text-white/55 truncate w-full text-left font-mono">
                  {copiedPair ? "Copied ?token=... link!" : `Token: ${pairToken.slice(0, 14)}…`}
                </span>
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
