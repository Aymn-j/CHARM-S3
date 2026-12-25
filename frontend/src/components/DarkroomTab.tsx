import { useEffect, useRef, useState } from "react";
import { BarChart2, Columns, Download, Focus, Grid, Image as ImageIcon, Mic, Play, RotateCw, Smartphone, Trash2 } from "lucide-react";
import { DEFAULT_EDIT } from "../App";
import { api } from "../lib/api";
import { isNativeIosWebView, openNativeModal, triggerHaptic } from "../lib/haptics";
import { processRawFileOnDevice } from "../lib/phoneIsp";
import type { AiQuality, AspectRatio, EditParams, FrameStyle, PhotoItem } from "../lib/types";
import { ApplePhotosVideoPlayer } from "./ApplePhotosVideoPlayer";
import { FilmDial } from "./FilmDial";
import { NovaSlider } from "./NovaWidgets";

interface DarkroomTabProps {
  photos: PhotoItem[];
  selectedPhoto: PhotoItem | null;
  setSelectedId: (id: string | null) => void;
  imgVer: number;
  livePlaySeq: number;
  darkEdit: EditParams;
  setDarkEdit: (e: EditParams) => void;
  presetsList: [string, { label: string; desc: string }][];
  applyPresetToEdit: (base: EditParams, key: string) => EditParams;
  aspectOptions: { key: AspectRatio; label: string; ratio: number }[];
  playingLive: boolean;
  startLivePlayback: (on: boolean) => void;
  showOrig: boolean;
  setShowOrig: (v: boolean) => void;
  compareSplit: boolean;
  setCompareSplit: (v: boolean) => void;
  splitPct: number;
  setSplitPct: (v: number) => void;
  busyApply: boolean;
  onSaveDarkroom: () => Promise<void>;
  onDelete: (id: string) => Promise<void>;
  onToast?: (msg: string) => void;
}

export function DarkroomTab({
  photos,
  selectedPhoto,
  setSelectedId,
  imgVer,
  livePlaySeq,
  darkEdit,
  setDarkEdit,
  presetsList,
  applyPresetToEdit,
  aspectOptions,
  playingLive,
  startLivePlayback,
  showOrig,
  setShowOrig,
  compareSplit,
  setCompareSplit,
  splitPct,
  setSplitPct,
  busyApply,
  onSaveDarkroom,
  onDelete,
  onToast,
}: DarkroomTabProps) {
  const [showCompareGrid, setShowCompareGrid] = useState(false);
  const [liveLocked, setLiveLocked] = useState(false);
  const [contactPreviews, setContactPreviews] = useState<Record<string, Record<string, string>>>({});
  const [loadingPreviews, setLoadingPreviews] = useState(false);

  // Sub-30ms Stage B Darkroom Live Preview state
  const [previewBlobUrl, setPreviewBlobUrl] = useState<string | null>(null);
  const [previewLatencyMs, setPreviewLatencyMs] = useState<number | null>(null);
  const previewUrlRef = useRef<string | null>(null);
  const revRef = useRef(0);

  // Client-side Phone / No-Laptop Local Raw Cleanup state
  const phoneInputRef = useRef<HTMLInputElement | null>(null);
  const [offlineResult, setOfflineResult] = useState<{ url: string; width: number; height: number; ms: number; name: string } | null>(null);
  const offlineUrlRef = useRef<string | null>(null);
  const [offlineBusy, setOfflineBusy] = useState(false);

  const selectedPreviews = selectedPhoto ? contactPreviews[selectedPhoto.id] : undefined;

  useEffect(() => {
    return () => {
      if (previewUrlRef.current) URL.revokeObjectURL(previewUrlRef.current);
      if (offlineUrlRef.current) URL.revokeObjectURL(offlineUrlRef.current);
    };
  }, []);

  // Reset live preview URL when selected photo switches or after Apply Edits saves a fresh render
  useEffect(() => {
    if (previewUrlRef.current) {
      URL.revokeObjectURL(previewUrlRef.current);
      previewUrlRef.current = null;
    }
    setPreviewBlobUrl(null);
    setPreviewLatencyMs(null);
    setLiveLocked(false);
  }, [selectedPhoto?.id, imgVer]);

  // Trigger <30ms Stage B preview whenever sliders/preset/geometry deviate from saved photo edit
  const canonicalEditJson = (edit?: Partial<EditParams> | null): string => {
    const merged: Record<string, unknown> = { ...DEFAULT_EDIT, ...(edit ?? {}) };
    const sorted: Record<string, unknown> = {};
    for (const k of Object.keys(merged).sort()) {
      if (merged[k] !== undefined) sorted[k] = merged[k];
    }
    return JSON.stringify(sorted);
  };
  const savedEditJson = selectedPhoto ? canonicalEditJson(selectedPhoto.edit) : "";
  const curEditJson = canonicalEditJson(darkEdit);
  const hasUnsavedChanges = Boolean(selectedPhoto && savedEditJson !== curEditJson);

  useEffect(() => {
    if (!hasUnsavedChanges) {
      if (previewUrlRef.current) {
        URL.revokeObjectURL(previewUrlRef.current);
        previewUrlRef.current = null;
      }
      setPreviewBlobUrl(null);
      setPreviewLatencyMs(null);
      return;
    }
    if (!selectedPhoto) return;
    const rev = ++revRef.current;
    const ctrl = new AbortController();
    const timer = window.setTimeout(async () => {
      const t0 = performance.now();
      try {
        const res = await api.previewPhoto(selectedPhoto.id, darkEdit, rev, ctrl.signal);
        if (ctrl.signal.aborted || res.revision < revRef.current) return;
        const nextUrl = URL.createObjectURL(res.blob);
        if (previewUrlRef.current) URL.revokeObjectURL(previewUrlRef.current);
        previewUrlRef.current = nextUrl;
        setPreviewBlobUrl(nextUrl);
        setPreviewLatencyMs(Math.round(performance.now() - t0));
      } catch (e: unknown) {
        if ((e as { name?: string })?.name === "AbortError") return;
      }
    }, 85);
    return () => {
      window.clearTimeout(timer);
      ctrl.abort();
    };
  }, [selectedPhoto?.id, curEditJson, hasUnsavedChanges]);

  useEffect(() => {
    if (!showCompareGrid || !selectedPhoto || contactPreviews[selectedPhoto.id]) return;
    let alive = true;
    setLoadingPreviews(true);
    api
      .photoFilterPreviews(selectedPhoto.id)
      .then((res) => {
        if (alive) {
          setContactPreviews((prev) => ({ ...prev, [selectedPhoto.id]: res.previews }));
        }
      })
      .catch(() => {})
      .finally(() => {
        if (alive) setLoadingPreviews(false);
      });
    return () => {
      alive = false;
    };
  }, [showCompareGrid, selectedPhoto?.id, contactPreviews]);

  const handleLocalPhoneFile = async (file: File) => {
    setOfflineBusy(true);
    try {
      const res = await processRawFileOnDevice(file, darkEdit, 1600);
      if (offlineUrlRef.current) URL.revokeObjectURL(offlineUrlRef.current);
      offlineUrlRef.current = res.url;
      setOfflineResult({ url: res.url, width: res.width, height: res.height, ms: res.ms, name: file.name });
      onToast?.(`On-Device Phone ISP cleaned ${file.name} in ${res.ms} ms!`);
    } catch {
      onToast?.("Could not decode local image on device.");
    } finally {
      setOfflineBusy(false);
    }
  };

  const curAiQ: AiQuality =
    darkEdit.ai_quality ??
    (darkEdit.rtx_ai === false ? "fast" : darkEdit.super_res ? "ultra" : "balanced");

  const setAiQuality = (q: AiQuality) => {
    setDarkEdit({
      ...darkEdit,
      ai_quality: q,
      rtx_ai: q !== "fast",
      super_res: q === "ultra",
    });
  };

  const alignedRawUrl = selectedPhoto
    ? api.fileUrl(selectedPhoto.id, "raw_aligned", imgVer, {
        undistort: darkEdit.undistort,
        rotate: darkEdit.rotate ?? 0,
        aspect: darkEdit.aspect ?? "4:3",
      })
    : "";

  const mainViewportSrc = selectedPhoto
    ? showOrig
      ? alignedRawUrl
      : playingLive && selectedPhoto.has_live
        ? `${api.fileUrl(selectedPhoto.id, "live", imgVer)}&play=${livePlaySeq}`
        : previewBlobUrl || api.fileUrl(selectedPhoto.id, "rendered", imgVer)
    : "";

  const curRtxStatus = String(selectedPhoto?.meta?.rtx_status ?? "done");
  const isRtxWorking = curRtxStatus === "queued" || curRtxStatus === "running" || curRtxStatus === "upgrading";

  return (
    <div className="grid grid-cols-1 lg:grid-cols-12 gap-4 lg:h-[calc(100vh-92px)] lg:min-h-[600px] lg:max-h-[820px] items-stretch pb-28 lg:pb-0">
      {/* Contact Sheet: Compact Horizontal Apple Photos Filmstrip on Phone, Vertical Grid on Desktop */}
      <div className="order-2 lg:order-1 lg:col-span-3 nova-panel p-3.5 flex flex-col lg:h-full min-h-0 overflow-hidden">
        <div className="shrink-0 flex items-center justify-between gap-2 flex-wrap mb-2.5">
          <div>
            <span className="text-[12px] font-bold text-white/85 tracking-tight block">Library</span>
            <span className="text-[11px] text-white/45 num">{photos.length} {photos.length === 1 ? "photo" : "photos"}</span>
          </div>
          <div className="flex items-center gap-1.5">
            <input
              ref={phoneInputRef}
              type="file"
              accept="image/*"
              className="hidden"
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) void handleLocalPhoneFile(f);
                e.target.value = "";
              }}
            />
            <button
              type="button"
              onClick={() => phoneInputRef.current?.click()}
              disabled={offlineBusy}
              title="Import and edit any photo from your device"
              className="ios26-glass-pill h-9 px-3.5 text-xs font-semibold"
            >
              <Smartphone size={13} /> {offlineBusy ? "Importing..." : "Import"}
            </button>
            {photos.length > 0 && !isNativeIosWebView() && (
              <a
                href={api.exportZipUrl()}
                download="CHARM-S3_Gallery_Export.zip"
                className="ios26-glass-pill h-9 px-3.5 text-xs font-semibold"
              >
                <Download size={13} /> ZIP
              </a>
            )}
          </div>
        </div>

        {offlineResult && (
          <div className="shrink-0 mb-2.5 rounded-xl border border-sky-400/35 bg-sky-950/35 p-2.5 space-y-2">
            <div className="flex items-center justify-between text-[10px] font-mono text-sky-200">
              <span>ON-DEVICE CLEANED ({offlineResult.ms} ms)</span>
              <button
                type="button"
                onClick={() => {
                  if (offlineUrlRef.current) URL.revokeObjectURL(offlineUrlRef.current);
                  offlineUrlRef.current = null;
                  setOfflineResult(null);
                }}
                className="underline cursor-pointer"
              >
                Close
              </button>
            </div>
            <img src={offlineResult.url} alt="On-device ISP" className="w-full aspect-[4/3] object-cover rounded-lg bg-black" />
            <div className="flex items-center justify-between text-[11px]">
              <span className="text-white/60 font-mono">
                {offlineResult.width}×{offlineResult.height}
              </span>
              <a
                href={offlineResult.url}
                download={`charm_phone_${offlineResult.name.replace(/\.[^.]+$/, "")}.jpg`}
                className="nova-btn h-7 px-2.5 text-[11px] rounded-full"
              >
                <Download size={11} /> Save Photo
              </a>
            </div>
          </div>
        )}

        {photos.length === 0 ? (
          <div className="py-12 text-center text-white/40 space-y-2">
            <ImageIcon size={32} className="mx-auto text-white/25" />
            <p className="text-xs">No photos captured yet. Switch to Live Viewfinder and snap one.</p>
          </div>
        ) : (
          <div className="flex-1 min-h-0 overflow-x-auto lg:overflow-x-hidden lg:overflow-y-auto no-scrollbar lg:pr-1">
            <div className="flex lg:grid lg:grid-cols-2 gap-2.5 snap-x snap-mandatory lg:snap-none">
            {photos.map((p) => {
              const active = selectedPhoto?.id === p.id;
              const pStatus = String(p.meta?.rtx_status ?? "");
              const pWorking = pStatus === "queued" || pStatus === "running" || pStatus === "upgrading";
              return (
                <div
                  key={p.id}
                  onClick={() => setSelectedId(p.id)}
                  className={`group relative shrink-0 w-[112px] lg:w-auto snap-start rounded-[18px] overflow-hidden border transition cursor-pointer bg-black/50 ${
                    active
                      ? "border-[var(--accent)] ring-2 ring-[rgba(var(--accent-rgb),0.45)] scale-[1.01]"
                      : "border-white/12 hover:border-white/30"
                  }`}
                >
                  <img
                    src={api.fileUrl(p.id, "thumb", imgVer)}
                    loading="lazy"
                    decoding="async"
                    alt={p.id}
                    className="w-full aspect-[4/3] object-cover bg-black/60"
                  />
                  <div className="absolute top-1.5 left-1.5 flex flex-wrap gap-1">
                    {p.mode === "raw_yuv" && (
                      <span className="rounded bg-indigo-500/90 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        RAW YUV
                      </span>
                    )}
                    {p.mode === "bracket_hdr" && (
                      <span className="rounded bg-violet-500/90 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        BRACKET HDR
                      </span>
                    )}
                    {p.mode === "video" && (
                      <span className="rounded bg-rose-500/95 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        VIDEO{p.meta?.duration_s ? ` ${String(p.meta.duration_s)}s` : ""}
                      </span>
                    )}
                    {p.mode === "timelapse" && (
                      <span className="rounded bg-cyan-400/95 text-slate-950 px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        LAPSE {p.burst_count}f
                      </span>
                    )}
                    {p.mode === "sentry_person" && (
                      <span className="rounded bg-rose-500/90 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        PERSON
                      </span>
                    )}
                    {p.has_live && p.mode !== "video" && p.mode !== "timelapse" && (
                      <span className="rounded bg-amber-500/95 text-black px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        LIVE
                      </span>
                    )}
                    {p.has_audio && (
                      <span className="rounded bg-emerald-400/90 text-slate-950 px-1 py-0.5 text-[9px] font-mono font-bold" title="Synced audio captured">
                        ♪
                      </span>
                    )}
                    {p.has_burst && (
                      <span className="rounded bg-emerald-500/95 text-black px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        HDR+ {p.burst_count}×
                      </span>
                    )}
                    {pWorking && (
                      <span className="rounded bg-sky-500/90 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold animate-pulse">
                        RTX...
                      </span>
                    )}
                    {pStatus === "failed" && (
                      <span className="rounded bg-amber-600/90 text-white px-1.5 py-0.5 text-[9px] font-mono font-bold">
                        RETRY
                      </span>
                    )}
                  </div>
                  <div className="px-2 py-1.5 bg-black/45 border-t border-white/10 flex items-center justify-between text-[10px] text-white/55 num">
                    <span className="truncate">
                      {new Date(p.created_at * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}
                    </span>
                    <button
                      type="button"
                      onClick={(e) => {
                        e.stopPropagation();
                        void onDelete(p.id);
                      }}
                      className="text-white/40 hover:text-rose-400 cursor-pointer"
                      title="Delete photo"
                    >
                      <Trash2 size={12} />
                    </button>
                  </div>
                </div>
              );
            })}
            </div>
          </div>
        )}
      </div>

      {/* Darkroom Viewport + 10-Slider Inspector (First on Phone so you see & edit immediately!) */}
      <div className="order-1 lg:order-2 lg:col-span-9 lg:h-full min-h-0 flex flex-col">
        {selectedPhoto ? (
          <div className="grid grid-cols-1 md:grid-cols-12 gap-4 lg:h-full min-h-0 items-stretch flex-1">
            {/* Viewport */}
            <div className="md:col-span-7 nova-panel flex flex-col md:h-full min-h-0 overflow-hidden">
              <div className="shrink-0 px-3.5 py-2.5 border-b border-white/[0.08] bg-white/[0.02] flex items-center justify-between gap-2">
                <div className="flex items-center gap-2 text-xs text-white/70 min-w-0">
                  <span className="hidden md:inline font-mono text-white/55 num">
                    {selectedPhoto.width}×{selectedPhoto.height}
                  </span>
                  {previewBlobUrl && hasUnsavedChanges ? (
                    <span className="rounded-full bg-sky-500/20 border border-sky-400/40 text-sky-200 px-2.5 py-0.5 text-[10.5px] font-semibold">
                      Edited{previewLatencyMs !== null ? "" : ""}
                    </span>
                  ) : (
                    <span className="md:hidden text-[12px] font-semibold text-white/85">Preview</span>
                  )}
                </div>
                <div className="flex items-center gap-1.5 shrink-0">
                  {selectedPhoto.has_live && (
                    <button
                      type="button"
                      onClick={() => {
                        const next = !liveLocked;
                        setLiveLocked(next);
                        startLivePlayback(next);
                      }}
                      title="Toggle Live Photo loop"
                      className={`px-2.5 py-1 rounded-full text-xs font-bold flex items-center gap-1 cursor-pointer border transition ${
                        playingLive
                          ? "bg-amber-400 text-black border-amber-300 shadow-[0_0_12px_rgba(251,191,36,0.45)]"
                          : "bg-amber-500/20 text-amber-200 border-amber-400/40 hover:bg-amber-500/35"
                      }`}
                    >
                      <Play size={11} /> Live
                    </button>
                  )}
                  <button
                    type="button"
                    onClick={() => {
                      setCompareSplit(!compareSplit);
                      setShowOrig(false);
                    }}
                    className={`ios26-glass-pill px-3 h-9 text-xs font-semibold ${compareSplit ? "is-active" : ""}`}
                  >
                    <Columns size={13} /> Compare
                  </button>
                  <button
                    type="button"
                    onPointerDown={() => setShowOrig(true)}
                    onPointerUp={() => setShowOrig(false)}
                    onPointerLeave={() => setShowOrig(false)}
                    onPointerCancel={() => setShowOrig(false)}
                    className={`ios26-glass-pill px-3 h-9 text-xs font-semibold ${showOrig ? "is-active" : ""}`}
                  >
                    Original
                  </button>
                </div>
              </div>

              <div
                className="relative bg-[#030306] flex-1 min-h-[260px] flex items-center justify-center select-none overflow-hidden"
                onMouseEnter={() => {
                  if (selectedPhoto.has_live && !compareSplit && !liveLocked) startLivePlayback(true);
                }}
                onMouseLeave={() => {
                  if (selectedPhoto.has_live && !liveLocked) startLivePlayback(false);
                }}
              >
                <img
                  src={mainViewportSrc}
                  alt={selectedPhoto.id}
                  className={
                    (selectedPhoto.mode === "video" || selectedPhoto.mode === "timelapse") && !showOrig && !compareSplit
                      ? "hidden"
                      : "w-full h-full object-contain"
                  }
                />
                {(selectedPhoto.mode === "video" || selectedPhoto.mode === "timelapse") && !showOrig && !compareSplit && (
                  isNativeIosWebView() ? (
                    <div
                      onClick={() => {
                        triggerHaptic("medium");
                        openNativeModal({
                          action: "openVideo",
                          photoId: selectedPhoto.id,
                          loop: selectedPhoto.mode === "timelapse",
                        });
                      }}
                      className="relative w-full h-full flex items-center justify-center bg-black cursor-pointer select-none"
                    >
                      <img
                        src={api.fileUrl(selectedPhoto.id, "rendered", imgVer)}
                        alt={selectedPhoto.id}
                        className="w-full h-full object-contain opacity-92"
                      />
                      <button
                        type="button"
                        className="absolute flex items-center gap-2.5 px-6 h-14 rounded-full bg-white/16 backdrop-blur-2xl border border-white/35 text-white font-semibold text-base shadow-[0_12px_36px_rgba(0,0,0,0.55)] active:scale-95 transition-transform"
                      >
                        <Play size={22} className="fill-white" />
                        <span>{selectedPhoto.mode === "timelapse" ? "Play Timelapse" : "Play Video"}</span>
                      </button>
                    </div>
                  ) : (
                    <ApplePhotosVideoPlayer
                      key={`${selectedPhoto.id}_${imgVer}`}
                      src={api.fileUrl(selectedPhoto.id, "live_mp4", imgVer)}
                      poster={api.fileUrl(selectedPhoto.id, "rendered", imgVer)}
                      loop={selectedPhoto.mode === "timelapse"}
                    />
                  )
                )}
                {compareSplit && !showOrig && !(playingLive && selectedPhoto.has_live) && (
                  <>
                    <img
                      src={alignedRawUrl}
                      alt="Aligned Raw Split"
                      style={{ clipPath: `inset(0 ${100 - splitPct}% 0 0)` }}
                      className="absolute inset-0 w-full h-full object-contain pointer-events-none"
                    />
                    <div style={{ left: `${splitPct}%` }} className="absolute inset-y-0 w-0.5 bg-white/90 shadow pointer-events-none" />
                    <span className="absolute top-3 left-3 ios26-glass-pill px-3 py-1 text-[11px] font-semibold">
                      Original
                    </span>
                    <span className="absolute top-3 right-3 ios26-glass-pill is-active px-3 py-1 text-[11px] font-semibold">
                      {previewBlobUrl && hasUnsavedChanges ? "Edited" : "Enhanced"}
                    </span>
                  </>
                )}
              </div>

              {compareSplit && (
                <div className="shrink-0 px-3.5 py-2 bg-white/[0.06] backdrop-blur-2xl border-t border-white/16">
                  <NovaSlider compact label="RAW vs RTX SPLIT" value={splitPct} min={5} max={95} unit="%" onChange={setSplitPct} />
                </div>
              )}

              {selectedPhoto.meta &&
                (selectedPhoto.meta.snr_db !== undefined ||
                  selectedPhoto.meta.sharpness !== undefined ||
                  selectedPhoto.meta.merged !== undefined ||
                  isRtxWorking ||
                  curRtxStatus === "failed") && (
                  <div className="hidden md:flex shrink-0 px-3.5 py-1.5 bg-black/35 border-t border-white/10 flex-wrap items-center gap-2.5 text-[10.5px] font-mono text-white/60 num">
                    <span className="flex items-center gap-1 font-semibold text-white/85">
                      <BarChart2 size={11} /> Stats:
                    </span>
                    {selectedPhoto.meta.snr_db !== undefined && <span>SNR {String(selectedPhoto.meta.snr_db)} dB</span>}
                    {selectedPhoto.meta.sharpness !== undefined && <span>Sharp {String(selectedPhoto.meta.sharpness)}</span>}
                    {selectedPhoto.meta.merged !== undefined && <span>Stack {String(selectedPhoto.meta.merged)}×</span>}
                    {isRtxWorking && <span className="text-sky-400 font-semibold animate-pulse">Enhancing...</span>}
                    {curRtxStatus === "failed" && <span className="text-amber-300 font-semibold">Tap Save to retry</span>}
                  </div>
                )}

              {selectedPhoto.has_audio && !selectedPhoto.has_live && (
                <div className="shrink-0 px-3.5 py-1.5 bg-black/45 border-t border-white/10 flex items-center gap-2.5">
                  <span className="flex items-center gap-1 text-[10.5px] font-mono text-emerald-300 shrink-0">
                    <Mic size={11} /> Audio
                  </span>
                  <audio
                    controls
                    preload="metadata"
                    src={api.fileUrl(selectedPhoto.id, "audio", imgVer)}
                    className="h-7 flex-1 min-w-0"
                  />
                </div>
              )}

              <div className="shrink-0 px-3 py-2.5 bg-black/25 border-t border-white/10 flex items-center justify-between gap-2 flex-wrap">
                <span className="hidden md:inline text-[11px] text-white/50">
                  {hasUnsavedChanges ? "Unsaved changes" : "Non-destructive edit"}
                </span>
                <div className="flex items-center gap-1.5 flex-wrap w-full md:w-auto justify-between md:justify-end">
                  <a
                    href={api.fileUrl(selectedPhoto.id, "rendered", imgVer)}
                    download={`${selectedPhoto.id}.jpg`}
                    className="nova-btn h-8 px-3 text-[11.5px] rounded-full"
                  >
                    <Download size={12} /> Share / Save
                  </a>
                  {selectedPhoto.has_audio && (
                    <a
                      href={api.fileUrl(selectedPhoto.id, "audio", imgVer)}
                      download={`${selectedPhoto.id}_audio.wav`}
                      className="nova-btn h-8 px-3 text-[11.5px] rounded-full border-emerald-300/35 bg-emerald-500/14 text-emerald-100"
                    >
                      <Download size={12} /> Audio
                    </a>
                  )}
                  {selectedPhoto.has_live && (
                    <>
                      <a
                        href={api.fileUrl(selectedPhoto.id, "live_mp4")}
                        download={`${selectedPhoto.id}_video.mp4`}
                        className="nova-btn h-8 px-3 text-[11.5px] rounded-full border-sky-300/35 bg-sky-500/16 text-sky-100"
                      >
                        <Download size={12} /> Save MP4
                      </a>
                      {!isNativeIosWebView() && (
                        <a
                          href={api.fileUrl(selectedPhoto.id, "live_gif")}
                          download={`${selectedPhoto.id}_loop.gif`}
                          className="hidden md:inline-flex nova-btn nova-btn-amber h-7 px-2.5 text-[11px] rounded-full"
                        >
                          <Download size={12} /> GIF
                        </a>
                      )}
                    </>
                  )}
                </div>
              </div>
            </div>

            {/* Darkroom Adjustments Panel */}
            <div className="md:col-span-5 nova-panel p-3.5 flex flex-col md:h-full min-h-0 overflow-hidden">
              <div className="shrink-0 flex items-center justify-between gap-2 flex-wrap pb-2 border-b border-white/[0.08]">
                <span className="text-[13px] font-bold text-white tracking-tight">Edit</span>
                <div className="flex items-center gap-1.5">
                  <button
                    type="button"
                    onClick={() => setShowCompareGrid((v) => !v)}
                    className={`nova-seg-btn px-2.5 h-7 text-[11px] rounded-full ${showCompareGrid ? "active" : ""}`}
                    title={`Preview this photo across all ${presetsList.length} retro & tactical looks side-by-side`}
                  >
                    <Grid size={11} /> {showCompareGrid ? "Hide Grid" : `All ${presetsList.length} Looks`}
                  </button>
                  <button
                    type="button"
                    disabled={busyApply}
                    onClick={() => void onSaveDarkroom()}
                    className="nova-btn nova-btn-primary h-7 px-3 text-[11px] rounded-full"
                  >
                    {busyApply ? "Rendering..." : "Apply Edits"}
                  </button>
                </div>
              </div>

              <div className="flex-1 min-h-0 overflow-y-auto pr-0.5 space-y-2.5 mt-2.5">
                {showCompareGrid && (
                  <div className="rounded-xl border border-white/10 bg-black/40 p-2.5 space-y-2">
                    <div className="flex items-center justify-between text-[10px] font-mono text-white/55">
                      <span>LIVE {presetsList.length}-LOOK CONTACT COMPARE</span>
                      {loadingPreviews && <span className="text-sky-300 animate-pulse">Rendering previews...</span>}
                    </div>
                    <div className="grid grid-cols-2 gap-1.5 max-h-56 overflow-y-auto pr-0.5">
                      {presetsList.map(([key, p]) => {
                        const thumbUrl = selectedPreviews?.[key];
                        const active = darkEdit.preset === key;
                        return (
                          <button
                            key={key}
                            type="button"
                            onClick={() => setDarkEdit(applyPresetToEdit(darkEdit, key))}
                            className={`group relative rounded-lg overflow-hidden border text-left transition cursor-pointer ${
                              active
                                ? "border-[var(--accent)] ring-1 ring-[var(--accent)]"
                                : "border-white/10 hover:border-white/30"
                            }`}
                          >
                            {thumbUrl ? (
                              <img src={thumbUrl} alt={p.label} className="w-full aspect-[4/3] object-cover bg-black" />
                            ) : (
                              <div className="w-full aspect-[4/3] bg-white/[0.04] animate-pulse" />
                            )}
                            <div className="px-1.5 py-1 bg-black/75 text-[10px] font-semibold text-white truncate">
                              {p.label}
                            </div>
                          </button>
                        );
                      })}
                    </div>
                  </div>
                )}

                <FilmDial
                  compact
                  presetsList={presetsList}
                  activeKey={darkEdit.preset}
                  onSelect={(key) => setDarkEdit(applyPresetToEdit(darkEdit, key))}
                  title="FILM LOOK DIAL"
                  badge=""
                />

                <div className="grid grid-cols-2 gap-x-3 gap-y-2 pt-0.5">
                  <NovaSlider compact label="Exposure" value={darkEdit.exposure} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, exposure: v })} />
                  <NovaSlider compact label="Contrast" value={darkEdit.contrast} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, contrast: v })} />
                  <NovaSlider compact label="Highlights" value={darkEdit.highlights} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, highlights: v })} />
                  <NovaSlider compact label="Shadows" value={darkEdit.shadows} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, shadows: v })} />
                  <NovaSlider compact label="Warmth" value={darkEdit.warmth} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, warmth: v })} />
                  <NovaSlider compact label="Saturation" value={darkEdit.saturation} min={-100} max={100} onChange={(v) => setDarkEdit({ ...darkEdit, saturation: v })} />
                  <NovaSlider compact label="Vignette" value={darkEdit.vignette} min={0} max={100} unit="%" onChange={(v) => setDarkEdit({ ...darkEdit, vignette: v })} />
                  <NovaSlider compact label="Film Grain" value={darkEdit.grain} min={0} max={100} unit="%" onChange={(v) => setDarkEdit({ ...darkEdit, grain: v })} />
                  <NovaSlider compact label="Sharpness" value={darkEdit.sharpness} min={0} max={100} unit="%" onChange={(v) => setDarkEdit({ ...darkEdit, sharpness: v })} />
                  <NovaSlider compact label="Fisheye Fix" value={darkEdit.undistort} min={0} max={100} unit="%" onChange={(v) => setDarkEdit({ ...darkEdit, undistort: v })} />
                </div>

                <div className="pt-1 space-y-2 border-t border-white/[0.08]">
                  <div className="grid grid-cols-12 gap-2">
                    <div className="col-span-9">
                      <span className="nova-label mb-1">Aspect Ratio Crop</span>
                      <div className="nova-seg-group grid grid-cols-5 gap-0.5">
                        {aspectOptions.map((a) => (
                          <button
                            key={a.key}
                            type="button"
                            onClick={() => setDarkEdit({ ...darkEdit, aspect: a.key })}
                            className={`nova-seg-btn text-[10.5px] font-mono ${(darkEdit.aspect ?? "4:3") === a.key ? "active" : ""}`}
                          >
                            {a.key}
                          </button>
                        ))}
                      </div>
                    </div>
                    <div className="col-span-3">
                      <span className="nova-label mb-1">Rotate</span>
                      <button
                        type="button"
                        onClick={() => setDarkEdit({ ...darkEdit, rotate: ((darkEdit.rotate ?? 0) + 90) % 360 })}
                        className="nova-seg-btn w-full h-[32px] text-[10.5px] font-mono"
                      >
                        <RotateCw size={11} /> {darkEdit.rotate ?? 0}°
                      </button>
                    </div>
                  </div>

                  <div className="grid grid-cols-2 gap-2">
                    <div>
                      <span className="nova-label mb-1">Frame Border</span>
                      <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                        {(["none", "polaroid", "film35"] as FrameStyle[]).map((fs) => (
                          <button
                            key={fs}
                            type="button"
                            onClick={() => setDarkEdit({ ...darkEdit, frame_style: fs })}
                            className={`nova-seg-btn text-[10.5px] capitalize ${darkEdit.frame_style === fs ? "active" : ""}`}
                          >
                            {fs === "film35" ? "35mm" : fs}
                          </button>
                        ))}
                      </div>
                    </div>

                    <div>
                      <span className="nova-label mb-1">AI Engine (Apply)</span>
                      <div className="nova-seg-group grid grid-cols-3 gap-0.5">
                        {[
                          ["fast", "Fast"],
                          ["balanced", "DnCNN"],
                          ["ultra", "2× ESR"],
                        ].map(([k, lbl]) => (
                          <button
                            key={k}
                            type="button"
                            onClick={() => setAiQuality(k as AiQuality)}
                            className={`nova-seg-btn text-[10px] font-mono whitespace-nowrap px-1 ${curAiQ === k ? "active" : ""}`}
                          >
                            {lbl}
                          </button>
                        ))}
                      </div>
                    </div>
                  </div>

                  <div className="grid grid-cols-3 gap-1.5">
                    <button
                      type="button"
                      onClick={() => setDarkEdit({ ...darkEdit, focus_mode: !darkEdit.focus_mode })}
                      className={`nova-seg-btn h-7 text-[10.5px] ${darkEdit.focus_mode ? "active-emerald" : ""}`}
                    >
                      <Focus size={11} /> Bokeh: {darkEdit.focus_mode ? "ON" : "OFF"}
                    </button>
                    <button
                      type="button"
                      onClick={() => setDarkEdit({ ...darkEdit, ir_fix: !darkEdit.ir_fix })}
                      className={`nova-seg-btn h-7 text-[10.5px] ${darkEdit.ir_fix ? "active-emerald" : ""}`}
                    >
                      AWB: {darkEdit.ir_fix ? "ON" : "OFF"}
                    </button>
                    <button
                      type="button"
                      onClick={() => setDarkEdit({ ...darkEdit, date_stamp: !darkEdit.date_stamp })}
                      className={`nova-seg-btn h-7 text-[10.5px] ${darkEdit.date_stamp ? "active" : ""}`}
                    >
                      Stamp: {darkEdit.date_stamp ? "ON" : "OFF"}
                    </button>
                  </div>
                </div>
              </div>
            </div>
          </div>
        ) : (
          <div className="nova-panel p-12 flex-1 flex items-center justify-center text-center text-white/45 text-sm">
            Select a photo from the Contact Sheet to open it in the Vintage Darkroom, or click <b>Phone ISP</b> above to clean any raw JPEG offline on-device.
          </div>
        )}
      </div>
    </div>
  );
}
