import { useEffect, useMemo, useRef, useState } from "react";
import { Captions, Maximize2 } from "lucide-react";
import { formatMusicTime, trackGradient, type NovaMusicController } from "../hooks/useNovaMusicController";
import { api } from "../lib/api";
import type { SpeakerStatus, TrackLyrics } from "../lib/types";
import { DynamicSpeakerIcon } from "./NovaWidgets";

interface NovaFmpCardProps {
  music: NovaMusicController;
  speaker: SpeakerStatus | undefined;
  streamActive: boolean;
  isIosNative?: boolean;
  mode: "docked" | "floating";
  lyricsEnabled?: boolean;
  onToggleLyrics?: () => void;
  onOpenKaraoke?: () => void;
}

export function NovaFmpCard({
  music,
  speaker,
  streamActive,
  isIosNative = false,
  mode,
  lyricsEnabled = true,
  onToggleLyrics,
  onOpenKaraoke,
}: NovaFmpCardProps) {
  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const trackBarRef = useRef<HTMLDivElement | null>(null);
  const lyricsCacheRef = useRef<Map<string, TrackLyrics>>(new Map());
  const lastPollRef = useRef<{ tid: string | null; elapsed: number; ts: number }>({
    tid: null,
    elapsed: 0,
    ts: performance.now(),
  });
  const [lyricsData, setLyricsData] = useState<TrackLyrics | null>(null);
  const [lyricsLoading, setLyricsLoading] = useState(false);
  const [smoothElapsed, setSmoothElapsed] = useState(0);
  const lastVolRef = useRef(80);
  if (music.volume > 0) lastVolRef.current = music.volume;

  const isPlaying = Boolean(speaker?.playing && !speaker?.paused);
  const dur = speaker?.duration_s ?? 0;
  const elapsed = speaker?.elapsed_s ?? 0;
  const pct = dur > 0 ? Math.min(100, (elapsed / dur) * 100) : 0;
  const title = music.importingMsg ?? (speaker?.loaded ? speaker.title : music.currentTrack?.name ?? "No track");
  const artist = speaker?.loaded ? speaker.artist ?? "—" : music.currentTrack?.artist ?? "—";
  const isFav = Boolean(music.currentTrack?.fav);
  const gradient = trackGradient(speaker?.loaded ? speaker.title : music.currentTrack?.name ?? "");
  const activeTid = speaker?.loaded ? speaker.track_id : music.currentTrack?.id;
  const hasCover = Boolean(speaker?.loaded ? (speaker.has_cover ?? music.currentTrack?.has_cover) : music.currentTrack?.has_cover);
  const coverUrl = activeTid && hasCover ? api.musicCoverUrl(activeTid, music.coverVer) : null;

  useEffect(() => {
    lastPollRef.current = { tid: activeTid ?? null, elapsed, ts: performance.now() };
    setSmoothElapsed(elapsed);
  }, [activeTid, elapsed]);

  useEffect(() => {
    if (!isPlaying || !lyricsEnabled) return;
    const id = window.setInterval(() => {
      const snap = lastPollRef.current;
      const dt = Math.min(0.9, Math.max(0, (performance.now() - snap.ts) / 1000));
      setSmoothElapsed(snap.elapsed + dt);
    }, 80);
    return () => window.clearInterval(id);
  }, [isPlaying, lyricsEnabled]);

  useEffect(() => {
    lyricsCacheRef.current.clear();
  }, [music.coverVer]);

  useEffect(() => {
    if (!lyricsEnabled || !activeTid) {
      setLyricsData(null);
      return;
    }
    const cached = lyricsCacheRef.current.get(activeTid);
    if (cached) {
      setLyricsData(cached);
      return;
    }
    let cancelled = false;
    setLyricsLoading(true);
    api.musicLyrics(activeTid)
      .then((res) => {
        if (cancelled) return;
        lyricsCacheRef.current.set(activeTid, res);
        setLyricsData(res);
      })
      .catch(() => {
        if (!cancelled) setLyricsData(null);
      })
      .finally(() => {
        if (!cancelled) setLyricsLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [activeTid, lyricsEnabled, music.coverVer]);

  const { prevLine, curLine, curTranslation, nextLine, nextTime, linePct } = useMemo(() => {
    const empty = {
      prevLine: null as string | null,
      curLine: null as string | null,
      curTranslation: null as string | null,
      nextLine: null as string | null,
      nextTime: null as number | null,
      linePct: 0,
    };
    if (!lyricsEnabled || !lyricsData?.found || !lyricsData.lines.length) {
      return empty;
    }
    const lines = lyricsData.lines;
    if (!lyricsData.synced) {
      const c = lines[0]?.text ?? null;
      const n = lines.find((ln, j) => j > 0 && ln.text.trim().toLowerCase() !== (c ?? "").trim().toLowerCase());
      return {
        prevLine: null,
        curLine: c,
        curTranslation: lines[0]?.translation ?? null,
        nextLine: n?.text ?? null,
        nextTime: null,
        linePct: 100,
      };
    }
    const tNow = smoothElapsed + 0.25 + Number(lyricsData.offset_s ?? 0);
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].t <= tNow) idx = i;
      else break;
    }
    if (idx < 0) {
      return {
        prevLine: null,
        curLine: "♪  " + (lines[0]?.text ?? ""),
        curTranslation: lines[0]?.translation ?? null,
        nextLine: lines[1]?.text ?? null,
        nextTime: lines[1]?.t ?? null,
        linePct: 0,
      };
    }
    const curText = lines[idx]?.text ?? "";
    const curTrans = lines[idx]?.translation ?? null;
    const curNorm = curText.trim().toLowerCase();
    let prevObj: { t: number; text: string } | null = null;
    for (let j = idx - 1; j >= 0; j--) {
      if (lines[j].text.trim().toLowerCase() !== curNorm) {
        prevObj = lines[j];
        break;
      }
    }
    let nextObj: { t: number; text: string } | null = null;
    for (let j = idx + 1; j < lines.length; j++) {
      if (lines[j].text.trim().toLowerCase() !== curNorm) {
        nextObj = lines[j];
        break;
      }
    }
    const curT = lines[idx].t;
    const nxtT = lines[idx + 1]?.t ?? Math.max(curT + 3.8, dur || 180);
    const span = Math.max(0.6, nxtT - curT);
    const pctFill = Math.max(0, Math.min(100, ((tNow - curT) / span) * 100));
    return {
      prevLine: prevObj?.text ?? null,
      curLine: curText || null,
      curTranslation: curTrans,
      nextLine: nextObj?.text ?? null,
      nextTime: nextObj?.t ?? null,
      linePct: pctFill,
    };
  }, [lyricsEnabled, lyricsData, smoothElapsed, dur]);

  // Floating Mini Pill / Restore FAB (only rendered by floating host when fmpView !== "docked")
  if (mode === "floating") {
    if (music.fmpView === "docked") return null;

    if (music.fmpHidden) {
      return (
        <button
          type="button"
          className="fmp-toggle-fab"
          title="Show NOVA Music Player"
          onClick={() => music.setFmpHidden(false)}
        >
          <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round">
            <path d="M9 18V5l12-2v13" />
            <circle cx="6" cy="18" r="3" />
            <circle cx="18" cy="16" r="3" />
          </svg>
        </button>
      );
    }

    if (music.fmpView === "mini") {
      return (
        <div className={`fmp ${isPlaying ? "is-playing" : ""}`} aria-label="Floating Music Player">
          <div className="fmp-viz-col">
            <div className="fmp-viz-bars">
              <span />
              <span />
              <span />
              <span />
              <span />
            </div>
            <div className="fmp-viz-idle-icon">
              <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
                <path d="M9 18V5l12-2v13" />
                <circle cx="6" cy="18" r="3" />
                <circle cx="18" cy="16" r="3" />
              </svg>
            </div>
          </div>

          <div className="fmp-body">
            <div className="fmp-title">{title}</div>
            <div className="fmp-artist">{artist}</div>
            <div className="fmp-progress-track">
              <div className="fmp-progress-fill" style={{ width: `${pct}%` }} />
            </div>
          </div>

          <div className="fmp-controls">
            <button type="button" className="fmp-btn" disabled={music.activeTracks.length === 0} onClick={music.playPrev} title="Previous">
              <svg width="12" height="12" viewBox="0 0 24 24" fill="currentColor">
                <polygon points="19,20 9,12 19,4" />
                <rect x="5" y="4" width="2.5" height="16" rx="1" />
              </svg>
            </button>
            <button type="button" className="fmp-btn fmp-play-btn" disabled={!streamActive || music.busy} onClick={() => void music.togglePlayPause()} title="Play / Pause">
              {isPlaying ? (
                <svg width="12" height="12" viewBox="0 0 24 24" fill="currentColor">
                  <rect x="5" y="4" width="4" height="16" rx="1" />
                  <rect x="15" y="4" width="4" height="16" rx="1" />
                </svg>
              ) : (
                <svg width="12" height="12" viewBox="0 0 24 24" fill="currentColor">
                  <polygon points="6,3 20,12 6,21" />
                </svg>
              )}
            </button>
            <button type="button" className="fmp-btn" disabled={music.activeTracks.length === 0} onClick={music.playNext} title="Next">
              <svg width="12" height="12" viewBox="0 0 24 24" fill="currentColor">
                <polygon points="5,4 15,12 5,20" />
                <rect x="16.5" y="4" width="2.5" height="16" rx="1" />
              </svg>
            </button>
          </div>

          <button type="button" className="fmp-close" onClick={() => music.setFmpHidden(true)} title="Hide player">
            <svg width="9" height="9" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.8" strokeLinecap="round">
              <line x1="18" y1="6" x2="6" y2="18" />
              <line x1="6" y1="6" x2="18" y2="18" />
            </svg>
          </button>
          <button type="button" className="fmp-expand-btn" onClick={() => music.setFmpView("floating")} title="Expand player card">
            <svg width="9" height="9" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round">
              <polyline points="15 3 21 3 21 9" />
              <polyline points="9 21 3 21 3 15" />
              <line x1="21" y1="3" x2="14" y2="10" />
              <line x1="3" y1="21" x2="10" y2="14" />
            </svg>
          </button>
        </div>
      );
    }
  }

  // Docked view returns null when floated away (replaced by a tiny Dock button in App)
  if (mode === "docked" && music.fmpView !== "docked") return null;

  const handleTrackScrub = (clientX: number) => {
    const el = trackBarRef.current;
    if (!el || !speaker?.loaded || dur <= 0) return;
    const rect = el.getBoundingClientRect();
    const frac = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
    music.seekTo(frac * dur);
  };

  const card = (
    <div className={`fmp-panel ${mode === "floating" ? "fmp-panel--floating" : ""} ${isPlaying ? "is-playing" : ""}`} aria-label="Now Playing Card">
      <input
        ref={fileInputRef}
        type="file"
        multiple
        accept="audio/*,video/mp4,.mp3,.mp4,.m4a,.wav,.ogg,.flac,.aac,.opus,.webm"
        onChange={(e) => {
          const files = Array.from(e.target.files ?? []);
          e.target.value = "";
          void music.importFiles(files);
        }}
        style={{ display: "none" }}
      />

      {/* Top Bar: NOW PLAYING + [+], [◎], [↙↗] */}
      <div className="fmp-panel-header">
        <span className="fmp-panel-label flex items-center gap-1.5">
          {speaker?.is_radio ? (
            <>
              <span className="h-1.5 w-1.5 rounded-full bg-emerald-400 animate-ping" />
              LIVE RADIO
            </>
          ) : (
            "NOW PLAYING"
          )}
        </span>
        <div className="fmp-panel-header-actions">
          <button
            type="button"
            className="fmp-panel-hbtn"
            onClick={() => fileInputRef.current?.click()}
            disabled={music.busy}
            title="Add tracks to active playlist"
          >
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round">
              <line x1="12" y1="5" x2="12" y2="19" />
              <line x1="5" y1="12" x2="19" y2="12" />
            </svg>
          </button>
          <button
            type="button"
            className={`fmp-panel-hbtn ${music.fmpArtMode === "lyrics" ? "text-sky-300 border-sky-300/40 bg-sky-400/15" : ""}`}
            onClick={music.toggleFmpArtMode}
            title={music.fmpArtMode === "lyrics" ? "Show Album Cover" : "Show Synced Lyrics"}
          >
            <Captions size={13} />
          </button>
          {onOpenKaraoke && (
            <button
              type="button"
              className="fmp-panel-hbtn"
              onClick={onOpenKaraoke}
              title="Open Full-Screen Lyric & Quran Stage"
            >
              <Maximize2 size={12} />
            </button>
          )}
          <button
            type="button"
            className="fmp-panel-hbtn"
            onClick={() => music.setFmpView(mode === "docked" ? "mini" : "docked")}
            title={mode === "docked" ? "Collapse to Floating Mini Player" : "Dock back in Audio Studio"}
          >
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round">
              <polyline points="4 14 10 14 10 20" />
              <polyline points="20 10 14 10 14 4" />
              <line x1="10" y1="14" x2="3" y2="21" />
              <line x1="21" y1="3" x2="14" y2="10" />
            </svg>
          </button>
        </div>
      </div>

      {/* Clean Unobstructed Artwork (or Synced Lyrics when toggled) */}
      <div className="fmp-panel-art group">
        {music.fmpArtMode !== "lyrics" ? (
          <div className="fmp-panel-waves">
            <div className="fmp-wave-bg" style={{ background: gradient }} />
            {coverUrl ? (
              <>
                <img src={coverUrl} alt={title} className="fmp-cover-img" />
                {isPlaying && (
                  <div className="fmp-cover-playing-pill" aria-hidden="true">
                    <span />
                    <span />
                    <span />
                  </div>
                )}
              </>
            ) : (
              <button
                type="button"
                onClick={() => {
                  if (music.activeTracks.length === 0 && !speaker?.loaded) {
                    fileInputRef.current?.click();
                  } else {
                    void music.togglePlayPause();
                  }
                }}
                className="fmp-living-stage"
                title={music.activeTracks.length === 0 ? "Tap to add songs from your iPhone" : "Tap to Play / Pause"}
              >
                <div className="fmp-living-orb orb-a" aria-hidden="true" />
                <div className="fmp-living-orb orb-b" aria-hidden="true" />
                <div className="fmp-wave-rings">
                  <div className="fmp-wave-ring r1" />
                  <div className="fmp-wave-ring r2" />
                  <div className="fmp-wave-ring r3" />
                </div>
                <div className="fmp-living-eq" aria-hidden="true">
                  {[0, 1, 2, 3, 4, 5, 6, 7, 8].map((bi) => {
                    const liveVal = speaker?.bars?.[bi * 2] ?? speaker?.bars?.[bi] ?? 0;
                    const hPct = isPlaying ? Math.max(22, Math.min(100, liveVal || 45)) : 20 + ((bi * 17) % 34);
                    return (
                      <span
                        key={bi}
                        className={`fmp-eq-bar ${isPlaying ? "is-live" : "is-idle"}`}
                        style={{
                          height: `${hPct}%`,
                          animationDelay: `${bi * 90}ms`,
                        }}
                      />
                    );
                  })}
                </div>
                <span className="fmp-stage-hint">
                  {music.activeTracks.length === 0 && !speaker?.loaded
                    ? "Tap to Add Music to iPhone"
                    : isPlaying
                      ? "Live CoreAudio"
                      : "Tap to Play"}
                </span>
              </button>
            )}
          </div>
        ) : (
          /* In-Card Velvet Apple-Music / Quran Synced Lyrics Mode */
          <div className="fmp-in-velvet">
            {coverUrl ? (
              <div className="fmp-vinyl-blur-bg" style={{ backgroundImage: `url("${coverUrl}")` }} aria-hidden="true" />
            ) : (
              <div className="fmp-wave-bg" style={{ background: gradient }} />
            )}
            <div className="fmp-in-velvet-scrim" aria-hidden="true" />
            <div className="relative z-[2] flex flex-col justify-center h-full px-4 py-3 text-center space-y-2.5">
              {lyricsLoading && !curLine ? (
                <div className="text-xs font-mono text-white/55 animate-pulse">Syncing lyrics…</div>
              ) : curLine ? (
                (() => {
                  const isInterlude = /^[\s♪♫🎵🎶•·….\-—]+$/.test(curLine);
                  const isRtl = /[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]/.test(curLine);
                  const words = curLine.split(/\s+/).filter(Boolean);
                  return (
                    <>
                      {prevLine && (
                        <div
                          dir="auto"
                          className={`text-[11px] text-white/38 blur-[0.6px] line-clamp-1 transition-all duration-500 ${isRtl ? "ks-arabic-script text-[13px]" : ""}`}
                        >
                          {prevLine}
                        </div>
                      )}
                      {isInterlude ? (
                        <div className="ks-interlude-dots py-2" aria-label="Instrumental interlude">
                          <span />
                          <span />
                          <span />
                        </div>
                      ) : (
                        <div
                          key={curLine}
                          dir="auto"
                          className={`font-extrabold line-clamp-3 flex flex-wrap justify-center gap-x-1.5 gap-y-0.5 ${
                            isRtl ? "ks-arabic-script text-[20px] leading-[1.6]" : "text-[16.5px] leading-snug"
                          }`}
                        >
                          {words.map((w, wi) => (
                            <span
                              key={`${wi}-${w}`}
                              className="ks-word-glide"
                              style={{ animationDelay: `${Math.min(wi * 42, 340)}ms` }}
                            >
                              {w}
                            </span>
                          ))}
                        </div>
                      )}
                      {curTranslation && !isInterlude && (
                        <div className="text-[10.5px] leading-snug text-amber-100/78 line-clamp-2 px-1">
                          {curTranslation}
                        </div>
                      )}
                      {!isInterlude && (
                        <div className="mx-auto w-20 h-[2px] rounded-full bg-white/10 overflow-hidden">
                          <div
                            className="h-full bg-gradient-to-r from-rose-400/80 via-fuchsia-300/90 to-sky-300/80 transition-all duration-150"
                            style={{ width: `${linePct}%` }}
                          />
                        </div>
                      )}
                      {nextLine && (
                        <button
                          type="button"
                          dir="auto"
                          onClick={() => nextTime !== null && void music.seekTo(nextTime)}
                          className={`text-[11.5px] font-medium text-white/50 hover:text-white blur-[0.4px] hover:blur-0 transition-all duration-300 line-clamp-2 cursor-pointer bg-transparent border-0 ${
                            isRtl ? "ks-arabic-script text-[13.5px]" : ""
                          }`}
                          title={nextTime !== null ? "Click to jump to next line" : undefined}
                        >
                          {nextLine}
                        </button>
                      )}
                    </>
                  );
                })()
              ) : (
                <div className="space-y-1">
                  <div className="text-sm font-bold text-white/85">{title}</div>
                  <div className="text-[10.5px] font-mono text-white/45">No synced lyrics yet</div>
                </div>
              )}
            </div>
          </div>
        )}
      </div>

      {/* Info + Heart */}
      <div className="fmp-panel-info">
        <div className="fmp-panel-info-text">
          <div className="fmp-panel-track-title" title={title}>{title}</div>
          <div className="fmp-panel-track-artist" title={artist}>{artist}</div>
        </div>
        <button
          type="button"
          className={`fmp-panel-heart ${isFav ? "active" : ""}`}
          disabled={!music.currentTrack}
          onClick={() => void music.toggleFav()}
          title={isFav ? "Remove from Favorites" : "Favorite track"}
        >
          <svg
            width="16"
            height="16"
            viewBox="0 0 24 24"
            fill={isFav ? "currentColor" : "none"}
            stroke="currentColor"
            strokeWidth="2"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M20.84 4.61a5.5 5.5 0 0 0-7.78 0L12 5.67l-1.06-1.06a5.5 5.5 0 0 0-7.78 7.78l1.06 1.06L12 21.23l7.78-7.78 1.06-1.06a5.5 5.5 0 0 0 0-7.78z" />
          </svg>
        </button>
      </div>

      {/* Times above Scrubber (or LIVE stream bar for Internet Radio) */}
      <div className="fmp-panel-progress-area">
        <div className="fmp-panel-times">
          <span>{formatMusicTime(elapsed)}</span>
          {speaker?.is_radio ? (
            <span className="inline-flex items-center gap-1 text-emerald-300 font-bold">
              <span className="h-1.5 w-1.5 rounded-full bg-emerald-400 animate-pulse" />
              LIVE · {Math.round((speaker.spk_rate ?? 24000) / 1000)} kHz
            </span>
          ) : (
            <span>{formatMusicTime(dur)}</span>
          )}
        </div>
        <div
          ref={trackBarRef}
          className={`fmp-panel-progress-track ${speaker?.is_radio ? "pointer-events-none opacity-80" : ""}`}
          onClick={(e) => {
            if (!speaker?.is_radio) handleTrackScrub(e.clientX);
          }}
        >
          <div
            className="fmp-panel-progress-fill"
            style={{
              width: speaker?.is_radio ? "100%" : `${pct}%`,
              background: speaker?.is_radio
                ? "linear-gradient(90deg, rgba(52,211,153,0.45), rgba(56,189,248,0.85), rgba(167,139,250,0.65))"
                : undefined,
            }}
          />
          {!speaker?.is_radio && <div className="fmp-panel-progress-thumb" style={{ left: `${pct}%` }} />}
        </div>
      </div>

      {/* 5-Button Controls (Big Solid White Play/Pause Circle) */}
      <div className="fmp-panel-controls">
        <button type="button" className={`fmp-panel-ctrl ${music.shuffleOn ? "active" : ""}`} onClick={music.toggleShuffle} title="Shuffle">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
            <polyline points="16 3 21 3 21 8" />
            <line x1="4" y1="20" x2="21" y2="3" />
            <polyline points="21 16 21 21 16 21" />
            <line x1="15" y1="15" x2="21" y2="21" />
          </svg>
        </button>

        <button type="button" className="fmp-panel-ctrl" disabled={music.activeTracks.length === 0} onClick={music.playPrev} title="Previous">
          <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor">
            <polygon points="19,20 9,12 19,4" />
            <rect x="5" y="4" width="3" height="16" rx="1.5" />
          </svg>
        </button>

        <button
          type="button"
          className="fmp-panel-ctrl fmp-panel-play-big"
          disabled={!streamActive || music.busy}
          onClick={() => void music.togglePlayPause()}
          title={isPlaying ? "Pause" : "Play"}
        >
          {isPlaying ? (
            <svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor">
              <rect x="5" y="3" width="4" height="18" rx="1.5" />
              <rect x="15" y="3" width="4" height="18" rx="1.5" />
            </svg>
          ) : (
            <svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor" style={{ marginLeft: 2 }}>
              <polygon points="5,3 19,12 5,21" />
            </svg>
          )}
        </button>

        <button type="button" className="fmp-panel-ctrl" disabled={music.activeTracks.length === 0} onClick={music.playNext} title="Next">
          <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor">
            <polygon points="5,4 15,12 5,20" />
            <rect x="16" y="4" width="3" height="16" rx="1.5" />
          </svg>
        </button>

        <button type="button" className={`fmp-panel-ctrl ${music.repeatOn ? "active" : ""}`} onClick={music.toggleRepeat} title="Repeat">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
            <polyline points="17 1 21 5 17 9" />
            <path d="M3 11V9a4 4 0 0 1 4-4h14" />
            <polyline points="7 23 3 19 7 15" />
            <path d="M21 13v2a4 4 0 0 1-4 4H3" />
          </svg>
        </button>
      </div>

      {/* Slim Liquid Glass Volume Slider with Responsive 3-Wave Speaker Icon */}
      <div className="fmp-panel-volume">
        <button
          type="button"
          onClick={() => music.changeVolume(music.volume === 0 ? lastVolRef.current || 80 : 0)}
          className="text-white/55 hover:text-white transition cursor-pointer shrink-0 p-0.5"
          title={music.volume === 0 ? "Unmute" : "Mute"}
        >
          <DynamicSpeakerIcon volume={0} muted={music.volume === 0} size={13} />
        </button>
        <div className="fmp-panel-vol-wrap">
          <div className="fmp-panel-vol-fill" style={{ width: `${music.volume}%` }} />
          <input
            type="range"
            className="fmp-panel-vol-slider"
            min={0}
            max={100}
            value={music.volume}
            onChange={(e) => music.changeVolume(Number(e.target.value))}
          />
        </div>
        <button
          type="button"
          onClick={() => music.changeVolume(music.volume < 34 ? 50 : music.volume < 67 ? 85 : 100)}
          className="text-white/75 hover:text-white transition cursor-pointer shrink-0 p-0.5"
          title={`Volume ${music.volume}%`}
        >
          <DynamicSpeakerIcon volume={music.volume} size={15} />
        </button>
      </div>

      {mode === "floating" && lyricsEnabled && curLine && (
        <div className="rounded-xl border border-white/10 bg-white/[0.04] px-2.5 py-1.5 text-center space-y-0.5">
          <div className="text-[11px] font-semibold text-white truncate">{curLine}</div>
          {nextLine && <div className="text-[9.5px] text-white/45 truncate">{nextLine}</div>}
        </div>
      )}
    </div>
  );

  if (mode === "docked") {
    return (
      <div className="fmp-dock-stage xl:h-full justify-between">
        {card}

        {/* Apple-Music Style Live Synced Lyrics Stage in the empty footer space */}
        <button
          type="button"
          onClick={() => (lyricsEnabled ? onOpenKaraoke?.() : onToggleLyrics?.())}
          title={lyricsEnabled ? "Click to open Full-Screen Lyric & Quran Stage" : "Enable Live Synced Lyrics"}
          className="w-full max-w-[300px] px-2 flex flex-col items-center justify-center text-center min-h-[46px] rounded-xl hover:bg-white/[0.04] transition cursor-pointer"
        >
          {lyricsEnabled ? (
            lyricsLoading && !lyricsData ? (
              <span className="text-[10.5px] font-mono text-white/45 animate-pulse">
                Syncing live lyrics…
              </span>
            ) : curLine ? (
              <div className="w-full space-y-0.5">
                <div className="text-[12.5px] font-semibold text-white/95 leading-snug truncate drop-shadow-[0_1px_6px_rgba(255,255,255,0.2)]">
                  {curLine}
                </div>
                {nextLine && (
                  <div className="text-[11px] text-white/45 leading-snug truncate">
                    {nextLine}
                  </div>
                )}
              </div>
            ) : (
              <span className="text-[10px] font-mono text-white/35">
                {activeTid ? "Tap for Karaoke Stage / .LRC" : "Select a track for live lyrics"}
              </span>
            )
          ) : (
            <span className="inline-flex items-center gap-1 text-[10px] font-mono text-white/40 hover:text-white/75">
              <Captions size={11} /> Enable Live Synced Lyrics
            </span>
          )}
        </button>

        <div className="flex items-center justify-between gap-3 w-full max-w-[360px] md:max-w-[300px] px-1 pt-1 text-[11px] text-white/55">
          <span className="truncate font-medium">
            {speaker?.output_target === "esp" ? "ESP32 Speaker" : isIosNative ? "iPhone Speaker" : "Speaker Ready"}
          </span>
          <button
            type="button"
            onClick={() => music.setFmpView("floating")}
            className="shrink-0 rounded-full border border-white/15 bg-white/[0.07] px-2.5 py-0.5 text-[10.5px] font-semibold text-white/80 hover:text-white hover:bg-white/15 transition cursor-pointer"
          >
            Mini Player
          </button>
        </div>
      </div>
    );
  }

  return card;
}
