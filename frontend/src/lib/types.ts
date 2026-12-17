export type FrameStyle = "none" | "polaroid" | "film35";
export type AspectRatio = "4:3" | "16:9" | "1:1" | "3:4" | "9:16";
export type SentryZone = "full" | "left" | "center" | "right";
export type SentrySensitivity = "low" | "balanced" | "high";
export type AiQuality = "fast" | "balanced" | "ultra";

export interface EditParams {
  preset: string;
  exposure: number;
  contrast: number;
  highlights: number;
  shadows: number;
  warmth: number;
  saturation: number;
  vignette: number;
  grain: number;
  sharpness: number;
  undistort: number;
  rotate?: number;
  aspect?: AspectRatio;
  focus_mode?: boolean;
  ir_fix: boolean;
  rtx_ai?: boolean;
  ai_quality?: AiQuality;
  super_res?: boolean;
  date_stamp: boolean;
  frame_style: FrameStyle;
}

export interface PresetDef extends Partial<EditParams> {
  label: string;
  desc: string;
}

export interface Telemetry {
  cam_ready?: boolean;
  cam_err?: number;
  sensor?: string;
  stream?: boolean;
  fps?: number;
  av_stream?: boolean;
  mic_only?: boolean;
  preview_res?: string;
  hero_res?: string;
  ir_pwm?: number;
  exp?: number;
  contrast?: number;
  sat?: number;
  brightness?: number;
  agc_gain?: number;
  aec_val?: number;
  aec_rows?: number;
  vts_rows?: number;
  agc_raw?: number;
  manual_exp?: number;
  storage_mode?: string;
  chime?: boolean;
  spk_ready?: boolean;
  spk_rate?: number;
  spk_underruns?: number;
  psram_free_kb?: number;
  heap_free_kb?: number;
  ffat_used_kb?: number;
  ffat_total_kb?: number;
  wifi_ip?: string;
  frames?: number;
}

export interface DarkCalStatus {
  active: boolean;
  width: number;
  height: number;
  frames: number;
  hot_pixels: number;
  created_at?: string;
  mean_bias_pct?: number;
}

export interface SentryEventItem {
  ts: number;
  photo_id: string;
  reason: string;
  faces: number;
  motion_pct: number;
  has_live?: boolean;
}

export interface SentryStatus {
  enabled: boolean;
  cooldown_s: number;
  sensitivity?: SentrySensitivity;
  zone?: SentryZone;
  capture_mode?: "photo" | "live_photo";
  chime?: boolean;
  show_boxes?: boolean;
  detections: number;
  last_trigger_ts: number;
  last_reason: string;
  last_photo_id: string | null;
  faces: number;
  motion_pct: number;
  face_boxes?: number[][];
  motion_boxes?: number[][];
  zone_rect?: number[];
  events?: SentryEventItem[];
}

export interface TimelapseStatus {
  active: boolean;
  compiling: boolean;
  with_audio?: boolean;
  interval_s: number;
  out_fps: number;
  frames_captured: number;
  max_frames: number;
  elapsed_s: number;
  last_photo_id: string | null;
}

export interface VideoStatus {
  active: boolean;
  compiling: boolean;
  with_audio?: boolean;
  target_fps?: number;
  quality?: "compact" | "balanced" | "high";
  resolution?: "qvga" | "vga";
  frames_captured: number;
  fps: number;
  elapsed_s: number;
  bytes: number;
  rms_pct: number;
  peak_pct: number;
  peak_db: number;
  last_photo_id: string | null;
}

export interface HudStatus {
  focus_peaking: boolean;
  zebra: boolean;
}

export interface LectureStatus {
  recording: boolean;
  id: string | null;
  title: string;
  elapsed_s: number;
  bytes: number;
  sample_rate: number;
  rms_pct: number;
  peak_pct?: number;
  peak_db: number;
}

export interface LectureItem {
  id: string;
  created_at: number;
  title: string;
  duration_s: number;
  sample_rate: number;
  bytes: number;
  meta: Record<string, unknown>;
}

export type SpeakerEqMode =
  | "flat"
  | "bass"
  | "deep_bass"
  | "weeknd"
  | "lofi_warm"
  | "cinema"
  | "rnb_glow"
  | "treble"
  | "vocal"
  | "vocal_boost"
  | "voice_hd"
  | "studio_ref"
  | "night_soft"
  | "classical"
  | "electronic"
  | "acoustic"
  | "pop"
  | "jazz"
  | "voice"
  | "karaoke_cut";

export interface MusicTrack {
  id: string;
  name: string;
  artist: string;
  duration_s: number;
  is_video: boolean;
  fav?: boolean;
  has_cover?: boolean;
  created_at: number;
}

export interface MusicPlaylist {
  id: string;
  name: string;
  track_ids: string[];
  created_at: number;
  sort_order?: number;
}

export interface MusicLibrary {
  playlists: MusicPlaylist[];
  tracks: MusicTrack[];
  active_playlist_id: string;
}

export interface SpeakerStatus {
  playing: boolean;
  paused?: boolean;
  loaded?: boolean;
  is_radio?: boolean;
  radio_station_id?: string | null;
  radio_url?: string | null;
  radio_error?: string | null;
  radio_buffering?: boolean;
  sleep_remaining_s?: number;
  hifi_priority?: boolean;
  track_id?: string | null;
  has_cover?: boolean;
  title: string;
  artist?: string;
  eq_mode?: SpeakerEqMode;
  volume: number;
  output_target?: "iphone" | "esp";
  elapsed_s: number;
  duration_s: number;
  spk_rate?: number;
  underruns?: number;
  bars?: number[];
}

export interface LyricLine {
  t: number;
  text: string;
  translation?: string;
  verse_key?: string;
  ayah?: number;
}

export interface QuranMeta {
  surah: number;
  name_simple: string;
  name_arabic: string;
  translated_name: string;
  reciter?: string;
  reciter_name?: string;
  verses_count?: number;
}

export interface TrackLyrics {
  found: boolean;
  synced: boolean;
  exact_sync?: boolean;
  lines: LyricLine[];
  plain?: string;
  track_name?: string;
  artist_name?: string;
  offset_s?: number;
  source?: string;
  quran_meta?: QuranMeta;
}

export interface SurahMeta {
  number: number;
  name_simple: string;
  name_arabic: string;
  translated_name: string;
  verses_count: number;
  revelation_place: string;
  bismillah_pre: boolean;
}

export interface QuranReciter {
  key: string;
  name: string;
  short: string;
  style: string;
  origin: string;
  exact_sync: boolean;
}

export interface QuranShortcut {
  surah: number;
  label: string;
  badge: string;
  accent: string;
}

export interface QuranVerse {
  number: number;
  verse_key: string;
  arabic: string;
  translation: string;
}

export interface SurahVersesResp extends SurahMeta {
  source?: string;
  verses: QuranVerse[];
}

export interface QuranHabitDayBar {
  day: string;
  label: string;
  verses: number;
  minutes: number;
  active: boolean;
  met_goal: boolean;
}

export interface QuranHabitStats {
  daily_goal: number;
  preferred_reciter: string;
  last_surah: number;
  streak_days: number;
  goal_streak_days: number;
  best_streak: number;
  today: {
    day: string;
    verses: number;
    minutes: number;
    seconds: number;
    sessions: number;
    surahs: number[];
    goal: number;
    pct: number;
  };
  week: {
    verses: number;
    minutes: number;
    seconds: number;
    days_active: number;
    surahs_count: number;
    surahs: number[];
  };
  month: {
    verses: number;
    minutes: number;
    seconds: number;
    days_active: number;
    surahs_count: number;
    surahs: number[];
  };
  last_7_days: QuranHabitDayBar[];
}

export interface QuranCatalogResp {
  surahs: SurahMeta[];
  reciters: QuranReciter[];
  shortcuts: QuranShortcut[];
  habits: QuranHabitStats;
}

export interface RadioStation {
  id: string;
  name: string;
  category: string;
  url: string;
  subtitle: string;
  is_custom: boolean;
  fav: boolean;
  created_at: number;
}

export interface IntercomStatus {
  active: boolean;
  client_connected?: boolean;
  ringing: boolean;
  ring_seq: number;
  talking: boolean;
  rx_level?: number;
  tx_level?: number;
  mic_level?: number;
  button_mode: boolean;
  stream_port?: number;
}

export interface StorageStats {
  captures_mb: number;
  lectures_mb: number;
  music_mb: number;
  total_used_mb: number;
  disk_free_gb: number;
  disk_total_gb: number;
}

export interface StatusResp {
  version?: string;
  standalone?: boolean;
  ios_native?: boolean;
  esp_host?: string;
  wifi_sta?: boolean;
  wifi_ap?: boolean;
  ip?: string;
  rssi?: number;
  ble_mode?: number;
  ble_connected?: boolean;
  ble_owner?: string;
  lan_mode?: boolean;
  connected: boolean;
  port: string | null;
  paused: boolean;
  demo: boolean;
  status_msg: string;
  accel?: string;
  dark_cal?: DarkCalStatus;
  sentry?: SentryStatus;
  timelapse?: TimelapseStatus;
  video?: VideoStatus;
  hud?: HudStatus;
  lecture?: LectureStatus;
  intercom?: IntercomStatus;
  speaker?: SpeakerStatus;
  storage?: StorageStats;
  telemetry: Telemetry;
  live_edit: EditParams;
  presets: Record<string, PresetDef>;
}

export interface PhotoItem {
  id: string;
  created_at: number;
  mode: "photo" | "raw_yuv" | "burst_hdr" | "bracket_hdr" | "live_photo" | "sentry_person" | "timelapse" | "video";
  width: number;
  height: number;
  sensor: string;
  has_live: boolean;
  has_audio: boolean;
  has_burst: boolean;
  burst_count: number;
  ir_pwm: number;
  orig_bytes: number;
  edit: EditParams;
  meta: Record<string, unknown>;
}

export interface AuthSessionResp {
  authenticated: boolean;
  lan_mode: boolean;
  loopback: boolean;
  token: string | null;
}

export interface HistogramData {
  bins_r: number[];
  bins_g: number[];
  bins_b: number[];
  bins_l: number[];
  mean_luma: number;
  clip_hi_pct: number;
  clip_lo_pct: number;
  sharpness: number;
  focus_box?: number[] | null;
  iso_est?: number | null;
  scene_label?: string;
}
