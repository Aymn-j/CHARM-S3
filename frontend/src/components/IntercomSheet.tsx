import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { BellRing, Lock, Mic, PhoneCall, PhoneOff, Radio, Unlock, Volume2, X } from "lucide-react";
import { api } from "../lib/api";
import { triggerHaptic } from "../lib/haptics";
import type { StatusResp } from "../lib/types";

interface IntercomSheetProps {
  open: boolean;
  autoConnect?: boolean;
  status: StatusResp | null;
  onClose: () => void;
  onRefreshStatus: () => Promise<void>;
  onError: (msg: string | null) => void;
  onToast: (msg: string) => void;
}

function fmtCallSec(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  return `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
}

export function IntercomSheet({
  open,
  autoConnect = true,
  status,
  onClose,
  onRefreshStatus,
  onError,
  onToast,
}: IntercomSheetProps) {
  const [connecting, setConnecting] = useState(false);
  const [liveLocal, setLiveLocal] = useState(false);
  const [talking, setTalking] = useState(false);
  const [handsFreeLock, setHandsFreeLock] = useState(false);
  const [callSec, setCallSec] = useState(0);
  const [ringBusy, setRingBusy] = useState(false);
  const [btnModeBusy, setBtnModeBusy] = useState(false);
  const [webMicLevel, setWebMicLevel] = useState(0);
  const [webFallbackNote, setWebFallbackNote] = useState<string | null>(null);

  // Browser Web-Audio fallback refs (used when opened in Safari/Chrome directly on 192.168.4.1)
  const rxAudioRef = useRef<HTMLAudioElement | null>(null);
  const webCtxRef = useRef<AudioContext | null>(null);
  const webStreamRef = useRef<MediaStream | null>(null);
  const webProcRef = useRef<ScriptProcessorNode | null>(null);
  const webTalkingRef = useRef(false);
  const webPcmBufRef = useRef<number[]>([]);
  const startedOnceRef = useRef(false);

  const isNativeIos = Boolean(status?.ios_native);
  const isStandalone = Boolean(status?.standalone);
  const canCall = Boolean(status?.connected || isStandalone);
  const ic = status?.intercom;
  const isConnected = liveLocal || Boolean(ic?.client_connected || (isStandalone && ic?.active));
  const rxLevel = Math.max(0, Math.min(100, Number(ic?.rx_level ?? ic?.mic_level ?? 0)));
  const txLevel = Math.max(0, Math.min(100, isNativeIos ? Number(ic?.tx_level ?? 0) : webMicLevel));
  const buttonMode = Boolean(ic?.button_mode);

  const stopWebMicUplink = useCallback(() => {
    webTalkingRef.current = false;
    setWebMicLevel(0);
    if (webProcRef.current) {
      try {
        webProcRef.current.disconnect();
      } catch {
        /* ignore */
      }
      webProcRef.current = null;
    }
    if (webStreamRef.current) {
      webStreamRef.current.getTracks().forEach((t) => t.stop());
      webStreamRef.current = null;
    }
    if (webCtxRef.current) {
      void webCtxRef.current.close().catch(() => {});
      webCtxRef.current = null;
    }
    webPcmBufRef.current = [];
    if (rxAudioRef.current) {
      rxAudioRef.current.muted = false;
    }
  }, []);

  const startWebMicUplink = useCallback(async () => {
    if (!navigator.mediaDevices?.getUserMedia) {
      setWebFallbackNote("Browser microphone requires the CHARM-S3 iPhone app (listening to ESP32 still works live).");
      return false;
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 },
      });
      const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
      const ctx = new AudioCtx();
      const src = ctx.createMediaStreamSource(stream);
      const proc = ctx.createScriptProcessor(2048, 1, 1);
      const srcRate = ctx.sampleRate || 48000;
      const targetRate = 24000;
      const ratio = srcRate / targetRate;
      webPcmBufRef.current = [];
      webTalkingRef.current = true;
      if (rxAudioRef.current) rxAudioRef.current.muted = true;

      proc.onaudioprocess = (ev) => {
        if (!webTalkingRef.current) return;
        const input = ev.inputBuffer.getChannelData(0);
        let sumSq = 0;
        const outLen = Math.floor(input.length / ratio);
        for (let i = 0; i < outLen; i++) {
          const idx = i * ratio;
          const i0 = Math.floor(idx);
          const i1 = Math.min(input.length - 1, i0 + 1);
          const frac = idx - i0;
          const s = input[i0] * (1 - frac) + input[i1] * frac;
          sumSq += s * s;
          const clamped = Math.max(-1, Math.min(1, s));
          webPcmBufRef.current.push(Math.round(clamped * 32767));
        }
        const rms = Math.sqrt(sumSq / Math.max(1, outLen));
        const db = rms > 0.0005 ? Math.max(-60, Math.min(0, 20 * Math.log10(rms))) : -60;
        setWebMicLevel(Math.max(0, Math.min(100, Math.round(((db + 60) / 52) * 100))));

        // Ship 2400 samples (100 ms @ 24 kHz mono PCM16 = 4800 bytes)
        if (webPcmBufRef.current.length >= 2400) {
          const batch = webPcmBufRef.current.splice(0, 2400);
          const arr = new Int16Array(batch);
          void fetch("/api/intercom/tx", {
            method: "POST",
            headers: { "Content-Type": "application/octet-stream" },
            body: arr.buffer,
          }).catch(() => {});
        }
      };

      src.connect(proc);
      proc.connect(ctx.destination);
      webStreamRef.current = stream;
      webCtxRef.current = ctx;
      webProcRef.current = proc;
      setWebFallbackNote(null);
      return true;
    } catch {
      setWebFallbackNote("Microphone permission denied or blocked in browser — use the CHARM-S3 iPhone app for full two-way voice.");
      return false;
    }
  }, []);

  const startCall = useCallback(async () => {
    if (!canCall) {
      onError("Connect to CHARM-MAGPUCK Wi-Fi to start Live Intercom.");
      return;
    }
    setConnecting(true);
    setWebFallbackNote(null);
    try {
      await api.intercomStart();
      setLiveLocal(true);
      setCallSec(0);
      if (!isNativeIos && rxAudioRef.current) {
        rxAudioRef.current.src = `${api.intercomMicStreamUrl()}?t=${Date.now()}`;
        rxAudioRef.current.muted = false;
        void rxAudioRef.current.play().catch(() => {});
      }
      await onRefreshStatus();
      triggerHaptic("success");
    } catch (e: unknown) {
      setLiveLocal(false);
      onError(e instanceof Error ? e.message : "Could not connect Intercom");
    } finally {
      setConnecting(false);
    }
  }, [canCall, isNativeIos, onError, onRefreshStatus]);

  const endCall = useCallback(
    async (closeAfter = true) => {
      setTalking(false);
      setHandsFreeLock(false);
      setLiveLocal(false);
      stopWebMicUplink();
      if (rxAudioRef.current) {
        rxAudioRef.current.pause();
        rxAudioRef.current.removeAttribute("src");
      }
      try {
        await api.intercomStop();
      } catch {
        /* ignore */
      }
      await onRefreshStatus();
      triggerHaptic("light");
      if (closeAfter) onClose();
    },
    [onClose, onRefreshStatus, stopWebMicUplink],
  );

  const setTalkState = useCallback(
    async (want: boolean) => {
      if (!isConnected) return;
      if (want === talking) return;
      setTalking(want);
      triggerHaptic(want ? "medium" : "light");
      if (isNativeIos) {
        try {
          await api.intercomTalk(want);
        } catch {
          setTalking(false);
        }
      } else if (want) {
        const ok = await startWebMicUplink();
        if (!ok) setTalking(false);
      } else {
        stopWebMicUplink();
      }
    },
    [isConnected, isNativeIos, startWebMicUplink, stopWebMicUplink, talking],
  );

  // Auto-start call when sheet opens
  useEffect(() => {
    if (!open) {
      startedOnceRef.current = false;
      return;
    }
    if (autoConnect && canCall && !startedOnceRef.current) {
      startedOnceRef.current = true;
      void startCall();
    }
  }, [open, autoConnect, canCall, startCall]);

  // Clean shutdown if unmounted while live
  useEffect(() => {
    return () => {
      stopWebMicUplink();
    };
  }, [stopWebMicUplink]);

  // Live call duration timer
  useEffect(() => {
    if (!open || !isConnected) {
      setCallSec(0);
      return;
    }
    const id = window.setInterval(() => setCallSec((s) => s + 1), 1000);
    return () => window.clearInterval(id);
  }, [open, isConnected]);

  // Fast 180 ms audio level refresh while Intercom Sheet is open
  useEffect(() => {
    if (!open || !isConnected) return;
    const id = window.setInterval(() => {
      void onRefreshStatus();
    }, 180);
    return () => window.clearInterval(id);
  }, [open, isConnected, onRefreshStatus]);

  if (!open || typeof document === "undefined") return null;

  const activeLevel = talking ? txLevel : rxLevel;
  const ringScale = 1 + Math.min(0.32, (activeLevel / 100) * 0.3);

  const handleRingEsp = async () => {
    setRingBusy(true);
    triggerHaptic("medium");
    try {
      await api.intercomRing();
      onToast("Chiming CHARM-S3 speaker...");
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Could not chime ESP32");
    } finally {
      setRingBusy(false);
    }
  };

  const handleToggleButtonMode = async (next: boolean) => {
    setBtnModeBusy(true);
    triggerHaptic("selection");
    try {
      await api.intercomConfig({ button_mode: next });
      await onRefreshStatus();
      onToast(next ? "ESP32 button set to 1-Press Call." : "ESP32 button set to Camera + Double-Tap Call.");
    } catch (e: unknown) {
      onError(e instanceof Error ? e.message : "Could not update button mode");
    } finally {
      setBtnModeBusy(false);
    }
  };

  return createPortal(
    <div
      className="fixed inset-0 z-[100] flex flex-col justify-between bg-[#050812]/94 backdrop-blur-3xl text-white select-none overflow-y-auto"
      style={{
        paddingTop: "max(16px, env(safe-area-inset-top))",
        paddingBottom: "max(22px, env(safe-area-inset-bottom))",
      }}
    >
      {/* Hidden browser audio receiver for Standalone Web mode */}
      {!isNativeIos && <audio ref={rxAudioRef} autoPlay playsInline className="hidden" />}

      {/* Ambient Living Aura Behind Call */}
      <div
        className="pointer-events-none fixed inset-0 -z-10 transition-opacity duration-500"
        style={{
          background: talking
            ? "radial-gradient(circle at 50% 62%, rgba(56,189,248,0.22), transparent 58%), radial-gradient(circle at 50% 20%, rgba(251,191,36,0.12), transparent 55%)"
            : isConnected
              ? "radial-gradient(circle at 50% 62%, rgba(16,185,129,0.22), transparent 58%), radial-gradient(circle at 50% 20%, rgba(56,189,248,0.10), transparent 55%)"
              : "radial-gradient(circle at 50% 50%, rgba(148,163,184,0.10), transparent 60%)",
        }}
      />

      {/* Top Glass Header */}
      <div className="mx-auto w-full max-w-md px-5 pt-2 flex items-center justify-between gap-3">
        <div className="flex items-center gap-2.5 min-w-0">
          <div
            className={`flex h-9 w-9 shrink-0 items-center justify-center rounded-full border ${
              talking
                ? "bg-sky-400/20 border-sky-300/50 text-sky-200"
                : isConnected
                  ? "bg-emerald-400/20 border-emerald-300/50 text-emerald-200"
                  : "bg-white/10 border-white/20 text-white/75"
            }`}
          >
            <Radio size={17} className={isConnected ? "animate-pulse" : ""} />
          </div>
          <div className="min-w-0">
            <h2 className="text-[16px] font-bold tracking-tight text-white truncate">CHARM-S3 Live Intercom</h2>
            <p className="text-[11.5px] font-medium text-white/60 flex items-center gap-1.5">
              <span
                className={`inline-block h-1.5 w-1.5 rounded-full ${
                  talking ? "bg-sky-400" : isConnected ? "bg-emerald-400" : "bg-white/35"
                }`}
              />
              {connecting
                ? "Connecting..."
                : talking
                  ? `Speaking to ESP32 · ${fmtCallSec(callSec)}`
                  : isConnected
                    ? `Listening Live · ${fmtCallSec(callSec)}`
                    : "Ready to Connect"}
            </p>
          </div>
        </div>

        <button
          type="button"
          onClick={() => void endCall(true)}
          className="tg-touch-glass flex h-9 w-9 items-center justify-center rounded-full bg-white/[0.08] border border-white/18 text-white/85 cursor-pointer"
          aria-label="Close Intercom"
        >
          <X size={16} />
        </button>
      </div>

      {/* Center Live Video Window + Walkie-Talkie Hold-to-Talk Core */}
      <div className="mx-auto w-full max-w-md px-5 py-4 flex-1 flex flex-col items-center justify-center gap-5">
        {/* Live Camera Video Feed (See & Talk Simultaneously!) */}
        <div className="relative w-full aspect-[16/10] rounded-[24px] overflow-hidden border border-white/18 bg-black/70 shadow-[0_18px_50px_rgba(0,0,0,0.65)]">
          {canCall ? (
            <img
              src={api.streamUrl(false, { w: 480, q: 72, fps: 12 })}
              alt="Live Intercom Camera"
              className="w-full h-full object-cover"
            />
          ) : (
            <div className="w-full h-full flex flex-col items-center justify-center gap-2 text-white/45 px-6 text-center">
              <PhoneCall size={26} />
              <span className="text-xs">Connect to CHARM-MAGPUCK Wi-Fi to view live camera &amp; talk.</span>
            </div>
          )}

          {/* Floating Status Pill on Video */}
          <div className="absolute top-3 left-3 flex items-center gap-1.5 rounded-full bg-black/55 backdrop-blur-xl border border-white/18 px-3 py-1 text-[11px] font-semibold">
            {talking ? (
              <>
                <Mic size={12} className="text-sky-300 animate-pulse" />
                <span className="text-sky-100">You are speaking</span>
              </>
            ) : isConnected ? (
              <>
                <Volume2 size={12} className="text-emerald-300" />
                <span className="text-emerald-100">Hearing ESP32</span>
              </>
            ) : (
              <span className="text-white/70">Standby</span>
            )}
          </div>

          {/* Live 10-bar compact voice meter */}
          {isConnected && (
            <div className="absolute bottom-3 right-3 flex items-end gap-[3px] h-5 px-2.5 py-1 rounded-full bg-black/55 backdrop-blur-xl border border-white/15">
              {[0.38, 0.65, 0.92, 1.0, 0.85, 0.62, 0.44].map((w, idx) => {
                const h = Math.max(22, Math.min(100, Math.round(activeLevel * w * 1.15)));
                return (
                  <span
                    key={idx}
                    className={`w-[3px] rounded-full transition-all duration-100 ${
                      talking ? "bg-sky-300" : "bg-emerald-300"
                    }`}
                    style={{ height: `${h}%` }}
                  />
                );
              })}
            </div>
          )}
        </div>

        {/* Giant Apple Walkie-Talkie Hold-to-Talk Button */}
        <div className="relative flex flex-col items-center gap-4 my-1">
          {isConnected ? (
            <>
              <div className="relative flex items-center justify-center">
                {/* Outer reactive sound wave ring */}
                <div
                  className="pointer-events-none absolute h-40 w-40 rounded-full transition-transform duration-100"
                  style={{
                    transform: `scale(${ringScale})`,
                    background: talking
                      ? "radial-gradient(circle, rgba(56,189,248,0.28) 0%, transparent 72%)"
                      : "radial-gradient(circle, rgba(16,185,129,0.25) 0%, transparent 72%)",
                  }}
                />
                <button
                  type="button"
                  onPointerDown={(e) => {
                    e.preventDefault();
                    if (handsFreeLock) {
                      setHandsFreeLock(false);
                      void setTalkState(false);
                    } else {
                      void setTalkState(true);
                    }
                  }}
                  onPointerUp={() => {
                    if (!handsFreeLock) void setTalkState(false);
                  }}
                  onPointerCancel={() => {
                    if (!handsFreeLock) void setTalkState(false);
                  }}
                  onPointerLeave={() => {
                    if (!handsFreeLock && talking) void setTalkState(false);
                  }}
                  style={{ touchAction: "none" }}
                  className={`relative z-10 flex h-36 w-36 flex-col items-center justify-center gap-1.5 rounded-full border-2 transition-all duration-150 cursor-pointer active:scale-95 ${
                    talking
                      ? "bg-gradient-to-b from-sky-400/90 to-blue-600/90 border-sky-200/80 text-white shadow-[0_0_42px_rgba(56,189,248,0.65),inset_0_2px_0_rgba(255,255,255,0.5)] scale-[1.04]"
                      : "bg-gradient-to-b from-white/[0.14] to-white/[0.05] border-white/30 text-white shadow-[0_16px_40px_rgba(0,0,0,0.55),inset_0_1.5px_0_rgba(255,255,255,0.38)] hover:border-emerald-300/60"
                  }`}
                >
                  <Mic size={36} strokeWidth={1.85} />
                  <span className="text-[12px] font-bold tracking-wider uppercase">
                    {talking ? (handsFreeLock ? "Tap to Listen" : "Talking...") : "Hold to Talk"}
                  </span>
                </button>
              </div>

              {/* Action Row: Hands-Free Lock · Ring ESP32 · End Call */}
              <div className="flex items-center justify-center gap-2.5">
                <button
                  type="button"
                  onClick={() => {
                    const nextLock = !handsFreeLock;
                    setHandsFreeLock(nextLock);
                    void setTalkState(nextLock);
                  }}
                  className={`ios26-glass-pill h-10 px-4 text-xs font-semibold gap-1.5 ${
                    handsFreeLock ? "is-active" : ""
                  }`}
                >
                  {handsFreeLock ? <Unlock size={14} /> : <Lock size={14} />}
                  {handsFreeLock ? "Mic Locked" : "Hands-Free"}
                </button>

                <button
                  type="button"
                  disabled={ringBusy}
                  onClick={() => void handleRingEsp()}
                  className="ios26-glass-pill h-10 px-4 text-xs font-semibold gap-1.5"
                >
                  <BellRing size={14} className={ringBusy ? "animate-bounce" : ""} />
                  Ring
                </button>

                <button
                  type="button"
                  onClick={() => void endCall(true)}
                  className="tg-touch-glass flex h-10 items-center gap-1.5 rounded-full bg-rose-500/85 border border-rose-300/60 px-4 text-xs font-bold text-white shadow-[0_6px_22px_rgba(244,63,94,0.45)] cursor-pointer"
                >
                  <PhoneOff size={14} /> End
                </button>
              </div>
            </>
          ) : (
            <button
              type="button"
              disabled={connecting || !canCall}
              onClick={() => void startCall()}
              className="tg-touch-glass flex h-14 items-center gap-2.5 rounded-full bg-emerald-500/85 border border-emerald-300/60 px-8 text-sm font-bold text-white shadow-[0_10px_30px_rgba(16,185,129,0.45)] disabled:opacity-40 cursor-pointer"
            >
              <PhoneCall size={18} />
              {connecting ? "Connecting..." : "Connect Live Intercom"}
            </button>
          )}

          {webFallbackNote && (
            <p className="text-center text-[11px] text-amber-200/85 max-w-[300px] leading-relaxed">{webFallbackNote}</p>
          )}
        </div>
      </div>

      {/* Bottom Glass Card: ESP32 Physical Button Mode Switch */}
      <div className="mx-auto w-full max-w-md px-5">
        <div className="rounded-[22px] bg-white/[0.06] border border-white/14 border-t-white/26 px-4 py-3 space-y-2.5 shadow-[inset_0_1px_0_rgba(255,255,255,0.16)]">
          <div className="flex items-center justify-between gap-2">
            <span className="text-[12.5px] font-semibold text-white/90">ESP32 Button</span>
            <div className="ios26-sliding-seg grid-cols-2 w-[212px] p-[3px]">
              <span
                className={`ios26-sliding-thumb ${buttonMode ? "is-emerald" : ""}`}
                style={{
                  width: "calc(50% - 3px)",
                  transform: `translate3d(${buttonMode ? "100%" : "0%"}, 0, 0)`,
                }}
                aria-hidden="true"
              />
              <button
                type="button"
                disabled={btnModeBusy || !canCall}
                onClick={() => void handleToggleButtonMode(false)}
                className={`relative z-[2] h-7 rounded-full text-[11px] font-semibold transition-colors cursor-pointer ${
                  !buttonMode ? "text-white" : "text-white/55"
                }`}
              >
                2× Tap Call
              </button>
              <button
                type="button"
                disabled={btnModeBusy || !canCall}
                onClick={() => void handleToggleButtonMode(true)}
                className={`relative z-[2] h-7 rounded-full text-[11px] font-semibold transition-colors cursor-pointer ${
                  buttonMode ? "text-emerald-200" : "text-white/55"
                }`}
              >
                1-Press Call
              </button>
            </div>
          </div>
          <p className="text-[11px] text-white/55 leading-snug">
            {buttonMode
              ? "Pressing the button on your ESP32 once rings your iPhone & Watch immediately."
              : "1 press snaps a photo. Double-tap the ESP32 button anytime to ring your iPhone & Watch."}
          </p>
        </div>
      </div>
    </div>,
    document.body,
  );
}
