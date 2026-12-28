import Combine
import Foundation
import QuartzCore
import SwiftUI
import UIKit

struct NativeTrackSummary: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let artist: String
    let durationS: Double
    let hasCover: Bool
    let fav: Bool
}

struct NativeLyricLine: Identifiable, Equatable, Sendable {
    let id: Int
    let time: Double
    let text: String
    let translation: String
    let verseKey: String
}

struct NativeSentryEvent: Identifiable, Equatable, Sendable {
    let id: String
    let ts: Int
    let photoId: String
    let reason: String
    let faces: Int
}

struct NativeGuestMessage: Identifiable, Equatable, Sendable {
    let id: Int
    let sender: String
    let text: String
    let ts: Int
}

struct NativeBleDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let addr: String
    let rssi: Int
    let isOwner: Bool
}

struct NativePresetOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let shortTag: String
    let subtitle: String
    let accentHex: UInt32

    var accentColor: Color {
        let r = Double((accentHex >> 16) & 0xFF) / 255.0
        let g = Double((accentHex >> 8) & 0xFF) / 255.0
        let b = Double(accentHex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static let all: [NativePresetOption] = [
        NativePresetOption(id: "pixel_hdr", name: "Pixel HDR+", shortTag: "HDR+", subtitle: "Crisp neutral dynamic range", accentHex: 0x60B8FF),
        NativePresetOption(id: "gold94", name: "Gold '94", shortTag: "GOLD", subtitle: "Warm Kodak 200 golden tones", accentHex: 0xF5B951),
        NativePresetOption(id: "ccd2002", name: "2002 CCD", shortTag: "CCD", subtitle: "Punchy early digicam color", accentHex: 0x52D9F5),
        NativePresetOption(id: "polaroid", name: "Polaroid 600", shortTag: "600", subtitle: "Creamy faded instant film", accentHex: 0xF2A27A),
        NativePresetOption(id: "leica_mono", name: "Leica Mono", shortTag: "MONO", subtitle: "High-contrast silver B&W", accentHex: 0xCBD5E1),
        NativePresetOption(id: "cyber_neon", name: "Cyber Neon", shortTag: "NEON", subtitle: "Cool twilight cinema highlights", accentHex: 0xA87BFF),
        NativePresetOption(id: "nvg_p43", name: "NVG P43", shortTag: "NVG", subtitle: "Phosphor green night vision", accentHex: 0x34D399),
        NativePresetOption(id: "wildlife_ir", name: "Wild IR", shortTag: "W-IR", subtitle: "High-contrast white infrared", accentHex: 0xE2E8F0),
        NativePresetOption(id: "flir_thermal", name: "Thermal AI", shortTag: "THERM", subtitle: "Ironbow heat signature palette", accentHex: 0xFB923C)
    ]
}

/// Central `@MainActor` observable hub connecting all native iOS 26 Liquid Glass screens
/// (`NativeCameraView`, `NativeIntercomView`, `NativeStageView`, `NativeVideoPlayerView`)
/// directly to `CharmStudioRouter`, `PhonePhotoVault`, `PhoneMusicVault`, and `IntercomAudioEngine`.
@MainActor
final class CharmNativeStore: ObservableObject {
    static let shared = CharmNativeStore()

    // Connection & Hardware Telemetry
    @Published var connected: Bool = false
    @Published var demoOn: Bool = false
    @Published var measuredFps: Double = 0.0
    @Published var espHost: String = "http://192.168.4.1"
    @Published var wifiSta: Bool = false
    @Published var ipAddress: String = "192.168.4.1"
    @Published var rssi: Int = 0
    @Published var irPwm: Int = 0
    @Published var hwExp: Int = 2
    @Published var chimeOn: Bool = true
    @Published var chipTempC: Double = 0.0
    @Published var psramFreeKb: Int = 0
    @Published var firmwareVersion: String = ""
    @Published var batteryPct: Int? = nil
    @Published var batteryCharging: Bool = false
    @Published var highResCapture: Bool = UserDefaults.standard.bool(forKey: "charm_highres_capture")
    @Published var cameraRotation: Int = UserDefaults.standard.integer(forKey: "charm_camera_rotation")
    @Published var outdoorGuardMode: Bool = UserDefaults.standard.bool(forKey: "charm_outdoor_guard")
    @Published var captivePortalOn: Bool = true
    @Published var bleMode: Int = 0
    @Published var bleConnected: Bool = false
    @Published var bleOwner: String = ""
    @Published var guestMessages: [NativeGuestMessage] = []
    @Published var unreadGuestCount: Int = 0
    @Published var storageMode: String = "iphone_vault"
    @Published var photosCount: Int = 0
    @Published var capturesUsedMb: Double = 0.0
    @Published var musicUsedMb: Double = 0.0
    @Published var lecturesUsedMb: Double = 0.0

    // Live Camera & Viewfinder
    @Published var liveFrame: UIImage? = nil
    var lastFrameAt: CFTimeInterval = 0
    @Published var isReconnecting: Bool = false
    @Published var rawViewfinder: Bool = false
    @Published var activePreset: String = "pixel_hdr"
    @Published var liveExposure: Double = 0.0
    @Published var zoomFactor: Double = 1.0
    @Published var undistortAmount: Double = 25.0
    @Published var isCapturing: Bool = false
    @Published var isVideoRecording: Bool = false
    @Published var isTimelapseActive: Bool = false
    @Published var recElapsedS: Double = 0.0
    @Published var recFrames: Int = 0
    @Published var isLectureRecording: Bool = false
    @Published var lectureElapsedS: Double = 0.0
    @Published var latestThumbImage: UIImage? = nil
    @Published var latestThumbId: String? = nil
    @Published var latestThumbIsVideo: Bool = false
    @Published var faceBoxes: [CGRect] = []
    @Published var humanBoxes: [CGRect] = []
    @Published var toastMessage: String? = nil

    // Sentry Guard
    @Published var sentryEnabled: Bool = false
    @Published var sentrySensitivity: String = "balanced"
    @Published var sentryZone: String = "full"
    @Published var sentryCooldownS: Int = 12
    @Published var sentryChime: Bool = true
    @Published var sentryShowBoxes: Bool = true
    @Published var sentrySoundEnabled: Bool = false
    @Published var puckGuardingMode: Bool = false
    @Published var sentryDetections: Int = 0
    @Published var sentryLastReason: String = ""
    @Published var sentryEvents: [NativeSentryEvent] = []

    // Intercom Call
    @Published var intercomActive: Bool = false
    @Published var intercomRinging: Bool = false
    @Published var intercomTalking: Bool = false
    @Published var intercomRxLevel: Int = 0
    @Published var intercomTxLevel: Int = 0
    @Published var intercomButtonMode: Bool = false

    // Music / Now Playing / Stage
    @Published var spkPlaying: Bool = false
    @Published var spkPaused: Bool = false
    @Published var spkLoaded: Bool = false
    @Published var spkTrackId: String = ""
    @Published var spkTitle: String = ""
    @Published var spkArtist: String = ""
    @Published var spkDurationS: Double = 0.0
    @Published var spkElapsedS: Double = 0.0
    @Published var spkElapsedStamp: CFTimeInterval = CACurrentMediaTime()
    @Published var spkVolume: Int = 80
    @Published var spkOutputTarget: String = "iphone"
    @Published var spkBars: [Int] = Array(repeating: 6, count: 16)
    @Published var spkCoverImage: UIImage? = nil
    @Published var coverPalette: [Color] = [
        Color(red: 0.16, green: 0.25, blue: 0.52),
        Color(red: 0.08, green: 0.12, blue: 0.26),
        Color(red: 0.36, green: 0.16, blue: 0.44)
    ]
    @Published var tracks: [NativeTrackSummary] = []
    @Published var lyricsFound: Bool = false
    @Published var lyricsSynced: Bool = false
    @Published var lyricsIsQuran: Bool = false
    @Published var lyricsOffsetS: Double = PhoneMusicVault.shared.defaultLyricsOffset()
    @Published var lyricsLines: [NativeLyricLine] = []
    @Published var lyricsPlain: String = ""
    @Published var lyricsLoading: Bool = false
    @Published var shuffleEnabled: Bool = false
    @Published var repeatMode: Int = 0 // 0 off, 1 all, 2 one

    private var lastLoadedCoverId: String = ""
    private var lastLoadedLyricsId: String = ""
    private var lastIrSentAt: CFTimeInterval = 0
    private var pendingIrTask: Task<Void, Never>? = nil
    private var toastHideTask: Task<Void, Never>? = nil
    private var isDraggingIr: Bool = false
    private var isDraggingVolume: Bool = false
    private var seekHoldUntil: CFTimeInterval = 0
    private var lastLoadedThumbId: String = ""

    // Navigation callbacks wired by CharmTabHostController
    var onRequestSwitchTab: ((String) -> Void)?
    var onRequestOpenIntercom: (() -> Void)?
    var onRequestOpenStage: ((String?) -> Void)?
    var onRequestOpenVideoPlayer: ((String) -> Void)?
    var onPhotosCountChanged: ((Int) -> Void)?

    private init() {
        if let cached = CharmDiagnostics.shared.loadStatusCache() {
            applyStatusSnapshot(cached)
        }
        refreshThumbFromVault()
        refreshLibraryFromVault()
        if cameraRotation != 0 {
            let rot = cameraRotation
            Task {
                _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: ["rotate": rot])
            }
        }
        NotificationCenter.default.addObserver(
            forName: PhonePhotoVault.photosChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshThumbFromVault()
            }
        }
    }

    // MARK: - Live Frame & Status Push (called by CharmStudioRouter)
    func receiveLiveFrame(_ image: UIImage, fps: Double) {
        self.liveFrame = image
        self.lastFrameAt = CACurrentMediaTime()
        if fps > 0.1 {
            let roundedFps = (fps * 2.0).rounded() / 2.0
            if abs(self.measuredFps - roundedFps) >= 0.45 {
                self.measuredFps = roundedFps
            }
        }
        if self.isReconnecting {
            self.isReconnecting = false
        }
    }

    func receiveLiveSentryBoxes(faces: [CGRect], humans: [CGRect]) {
        if self.faceBoxes != faces { self.faceBoxes = faces }
        if self.humanBoxes != humans { self.humanBoxes = humans }
    }

    private func setIfChanged<T: Equatable>(_ kp: ReferenceWritableKeyPath<CharmNativeStore, T>, _ next: T) {
        if self[keyPath: kp] != next {
            self[keyPath: kp] = next
        }
    }

    func applyStatusSnapshot(_ payload: [String: Any]) {
        setIfChanged(\.connected, (payload["connected"] as? Bool) ?? false)
        setIfChanged(\.demoOn, (payload["demo"] as? Bool) ?? false)
        setIfChanged(\.espHost, (payload["esp_host"] as? String) ?? espHost)
        setIfChanged(\.wifiSta, (payload["wifi_sta"] as? Bool) ?? false)
        setIfChanged(\.ipAddress, (payload["ip"] as? String) ?? "192.168.4.1")
        setIfChanged(\.rssi, (payload["rssi"] as? Int) ?? 0)
        setIfChanged(\.storageMode, (payload["storage_mode"] as? String) ?? "iphone_vault")
        if let og = payload["outdoor_guard"] as? Bool { setIfChanged(\.outdoorGuardMode, og) }
        if let cp = payload["captive_portal"] as? Bool { setIfChanged(\.captivePortalOn, cp) }
        if let bm = payload["ble_mode"] as? Int { setIfChanged(\.bleMode, bm) }
        if let bc = payload["ble_connected"] as? Bool { setIfChanged(\.bleConnected, bc) }
        if let bo = payload["ble_owner"] as? String { setIfChanged(\.bleOwner, bo) }
        if let ugc = payload["unread_guest_count"] as? Int { setIfChanged(\.unreadGuestCount, ugc) }
        if let gArr = payload["guest_messages"] as? [[String: Any]] {
            let mapped: [NativeGuestMessage] = gArr.compactMap { g in
                let gid = (g["id"] as? Int) ?? 0
                let sender = (g["sender"] as? String) ?? "Guest"
                let text = (g["text"] as? String) ?? ""
                let ts = (g["ts"] as? Int) ?? 0
                guard !text.isEmpty else { return nil }
                return NativeGuestMessage(id: gid, sender: sender, text: text, ts: ts)
            }
            setIfChanged(\.guestMessages, mapped)
        }

        if let fw = payload["fw"] as? String, !fw.isEmpty {
            setIfChanged(\.firmwareVersion, fw)
        }
        if let bp = payload["batt_pct"] as? Int {
            setIfChanged(\.batteryPct, bp)
            setIfChanged(\.batteryCharging, (payload["charging"] as? Bool) ?? false)
        } else {
            setIfChanged(\.batteryPct, nil)
        }

        if let tel = payload["telemetry"] as? [String: Any] {
            if let fw = tel["fw"] as? String, !fw.isEmpty {
                setIfChanged(\.firmwareVersion, fw)
            }
            if let bp = tel["batt_pct"] as? Int {
                setIfChanged(\.batteryPct, bp)
                setIfChanged(\.batteryCharging, (tel["charging"] as? Bool) ?? false)
            }
            if let f = tel["fps"] as? Double, f > 0.1 {
                let roundedF = (f * 2.0).rounded() / 2.0
                if abs(measuredFps - roundedF) >= 0.45 { measuredFps = roundedF }
            } else if !connected && !demoOn {
                setIfChanged(\.measuredFps, 0)
            }
            if !isDraggingIr, let ir = tel["ir_pwm"] as? Int {
                setIfChanged(\.irPwm, ir)
            }
            if let exp = tel["exp"] as? Int { setIfChanged(\.hwExp, exp) }
            if let ch = tel["chime"] as? Bool { setIfChanged(\.chimeOn, ch) }
            if let tc = tel["chip_temp_c"] as? Double { setIfChanged(\.chipTempC, tc) }
            if let pf = tel["psram_free_kb"] as? Int { setIfChanged(\.psramFreeKb, pf) }
        }

        if let st = payload["storage"] as? [String: Any] {
            setIfChanged(\.capturesUsedMb, (st["captures_mb"] as? Double) ?? capturesUsedMb)
            setIfChanged(\.musicUsedMb, (st["music_mb"] as? Double) ?? musicUsedMb)
            setIfChanged(\.lecturesUsedMb, (st["lectures_mb"] as? Double) ?? lecturesUsedMb)
        }

        if let le = payload["live_edit"] as? [String: Any] {
            if let p = le["preset"] as? String, !p.isEmpty { setIfChanged(\.activePreset, p) }
            if let ev = (le["exposure"] as? NSNumber)?.doubleValue {
                setIfChanged(\.liveExposure, ev)
            }
            if let z = (le["zoom"] as? NSNumber)?.doubleValue {
                setIfChanged(\.zoomFactor, max(1.0, min(4.0, z)))
            }
            if let u = (le["undistort"] as? NSNumber)?.doubleValue {
                setIfChanged(\.undistortAmount, max(0.0, min(100.0, u)))
            }
        }

        if let vid = payload["video"] as? [String: Any] {
            let vOn = (vid["active"] as? Bool) ?? false
            setIfChanged(\.isVideoRecording, vOn)
            if vOn {
                setIfChanged(\.recElapsedS, (vid["elapsed_s"] as? Double) ?? 0)
                setIfChanged(\.recFrames, (vid["frames_captured"] as? Int) ?? 0)
            }
        }
        if let lap = payload["timelapse"] as? [String: Any] {
            let lOn = (lap["active"] as? Bool) ?? false
            setIfChanged(\.isTimelapseActive, lOn)
            if lOn {
                setIfChanged(\.recElapsedS, (lap["elapsed_s"] as? Double) ?? 0)
                setIfChanged(\.recFrames, (lap["frames_captured"] as? Int) ?? 0)
            }
        }
        if let lec = payload["lecture"] as? [String: Any] {
            setIfChanged(\.isLectureRecording, (lec["recording"] as? Bool) ?? false)
            setIfChanged(\.lectureElapsedS, (lec["elapsed_s"] as? Double) ?? 0)
        }

        if let sen = payload["sentry"] as? [String: Any] {
            setIfChanged(\.sentryEnabled, (sen["enabled"] as? Bool) ?? false)
            setIfChanged(\.sentrySensitivity, (sen["sensitivity"] as? String) ?? "balanced")
            setIfChanged(\.sentryZone, (sen["zone"] as? String) ?? "full")
            setIfChanged(\.sentryCooldownS, (sen["cooldown_s"] as? Int) ?? 12)
            setIfChanged(\.sentryChime, (sen["chime"] as? Bool) ?? true)
            setIfChanged(\.sentryShowBoxes, (sen["show_boxes"] as? Bool) ?? true)
            setIfChanged(\.sentrySoundEnabled, (sen["sound_sentry"] as? Bool) ?? false)
            setIfChanged(\.puckGuardingMode, (sen["puck_guarding"] as? Bool) ?? false)
            setIfChanged(\.sentryDetections, (sen["detections"] as? Int) ?? 0)
            setIfChanged(\.sentryLastReason, (sen["last_reason"] as? String) ?? "")

            if let fArr = sen["face_boxes"] as? [[Double]] {
                let nextF: [CGRect] = fArr.compactMap { b in
                    guard b.count >= 4 else { return nil }
                    return CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
                }
                setIfChanged(\.faceBoxes, nextF)
            }
            if let hArr = sen["motion_boxes"] as? [[Double]] {
                let nextH: [CGRect] = hArr.compactMap { b in
                    guard b.count >= 4 else { return nil }
                    return CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
                }
                setIfChanged(\.humanBoxes, nextH)
            }
            if let evArr = sen["events"] as? [[String: Any]] {
                let nextEv: [NativeSentryEvent] = evArr.enumerated().map { idx, e in
                    let ts = (e["ts"] as? Int) ?? 0
                    let pid = (e["photo_id"] as? String) ?? ""
                    return NativeSentryEvent(
                        id: "\(ts)_\(pid)_\(idx)",
                        ts: ts,
                        photoId: pid,
                        reason: (e["reason"] as? String) ?? "Person Detected",
                        faces: (e["faces"] as? Int) ?? 1
                    )
                }
                setIfChanged(\.sentryEvents, nextEv)
            }
        }

        if let ic = payload["intercom"] as? [String: Any] {
            setIfChanged(\.intercomActive, (ic["active"] as? Bool) ?? false)
            setIfChanged(\.intercomRinging, (ic["ringing"] as? Bool) ?? false)
            setIfChanged(\.intercomTalking, (ic["talking"] as? Bool) ?? false)
            setIfChanged(\.intercomRxLevel, (ic["rx_level"] as? Int) ?? 0)
            setIfChanged(\.intercomTxLevel, (ic["tx_level"] as? Int) ?? 0)
            setIfChanged(\.intercomButtonMode, (ic["button_mode"] as? Bool) ?? false)
        }

        if let spk = payload["speaker"] as? [String: Any] {
            applySpeakerPayload(spk)
        }

        // Stream reconnect watchdog while connected
        if connected && !demoOn && !intercomActive && lastFrameAt > 0 {
            let age = CACurrentMediaTime() - lastFrameAt
            setIfChanged(\.isReconnecting, age > 2.6)
        } else if !connected && !demoOn {
            setIfChanged(\.isReconnecting, false)
        }

        // Fast lock-only ID check: only decode thumbnail JPEG off-main when photo count/latest ID actually changed!
        let sum = PhonePhotoVault.shared.latestPhotoSummary()
        let nextCount = sum?.count ?? 0
        if nextCount != photosCount || (sum?.id ?? "") != lastLoadedThumbId {
            refreshThumbFromVault()
        }
    }

    private var lastAutoAdvanceAt: CFTimeInterval = 0

    func applySpeakerPayload(_ spk: [String: Any]) {
        let prevPlaying = spkPlaying
        let prevPaused = spkPaused
        let prevTrackId = spkTrackId
        let prevDur = spkDurationS
        let tid = (spk["track_id"] as? String) ?? ""
        let wasSameTrack = (tid == spkTrackId && !tid.isEmpty)
        let prevEst = interpolatedPlaybackTime()
        let nextPlaying = (spk["playing"] as? Bool) ?? false
        let nextPaused = (spk["paused"] as? Bool) ?? false
        let nextLoaded = (spk["loaded"] as? Bool) ?? false
        let isRadioNow = (spk["is_radio"] as? Bool) ?? false
        setIfChanged(\.spkPlaying, nextPlaying)
        setIfChanged(\.spkPaused, nextPaused)
        setIfChanged(\.spkLoaded, nextLoaded)
        setIfChanged(\.spkTrackId, tid)
        setIfChanged(\.spkTitle, (spk["title"] as? String) ?? "")
        setIfChanged(\.spkArtist, (spk["artist"] as? String) ?? "")
        let rawDur = (spk["duration_s"] as? Double) ?? 0.0
        if isRadioNow {
            setIfChanged(\.spkDurationS, 0.0)
        } else if rawDur > 0.2 {
            setIfChanged(\.spkDurationS, rawDur)
        } else if !tid.isEmpty, let tr = tracks.first(where: { $0.id == tid }), tr.durationS > 0.2 {
            setIfChanged(\.spkDurationS, tr.durationS)
        } else if !nextLoaded || !wasSameTrack {
            setIfChanged(\.spkDurationS, 0.0)
        }
        if CACurrentMediaTime() >= seekHoldUntil {
            let incomingEl = (spk["elapsed_s"] as? Double) ?? 0.0
            let isMinorBackwardJitter = wasSameTrack && nextPlaying && !nextPaused && incomingEl < prevEst && (prevEst - incomingEl) < 2.2
            let isMinorForwardJitter = wasSameTrack && nextPlaying && !nextPaused && incomingEl >= prevEst && (incomingEl - prevEst) < 1.0
            if !isMinorBackwardJitter && !isMinorForwardJitter {
                spkElapsedS = incomingEl
                spkElapsedStamp = CACurrentMediaTime()
            }
        }
        if !isDraggingVolume, let v = spk["volume"] as? Int {
            setIfChanged(\.spkVolume, v)
        }
        if let target = spk["output_target"] as? String, !target.isEmpty {
            setIfChanged(\.spkOutputTarget, target)
        }
        if let bars = spk["bars"] as? [Int], bars.count == 16, bars != spkBars {
            spkBars = bars
        }

        if !tid.isEmpty && tid != lastLoadedCoverId {
            loadCover(for: tid)
        } else if tid.isEmpty && lastLoadedCoverId != "" {
            lastLoadedCoverId = ""
            spkCoverImage = nil
        }
        if !tid.isEmpty && tid != lastLoadedLyricsId {
            Task { await self.loadLyrics(for: tid) }
        }

        // Handle natural end-of-track Repeat One / Repeat All cleanly
        let now = CACurrentMediaTime()
        if prevPlaying && !prevPaused && !nextPlaying && !nextPaused
            && !isRadioNow && !prevTrackId.isEmpty && prevDur > 3.0
            && prevEst >= prevDur - 1.8 && (now - lastAutoAdvanceAt) > 3.0 {
            if repeatMode == 2 {
                lastAutoAdvanceAt = now
                let replayId = prevTrackId
                Task { await self.playTrack(replayId) }
            } else if repeatMode == 1 {
                lastAutoAdvanceAt = now
                Task { await self.stepTrack(delta: 1) }
            }
        }
    }

    var interpolatedElapsedS: Double {
        interpolatedPlaybackTime()
    }

    func interpolatedPlaybackTime(at now: CFTimeInterval = CACurrentMediaTime()) -> Double {
        guard spkPlaying && !spkPaused else { return spkElapsedS }
        let dt = max(0, now - spkElapsedStamp)
        let est = spkElapsedS + dt
        return spkDurationS > 0.2 ? min(spkDurationS, est) : est
    }

    func refreshThumbFromVault() {
        Task.detached(priority: .utility) {
            let info = PhonePhotoVault.shared.latestThumbInfo()
            let count = info?.count ?? PhonePhotoVault.shared.listPhotos().count
            await MainActor.run {
                if count != self.photosCount {
                    self.photosCount = count
                    self.onPhotosCountChanged?(count)
                }
                if let info {
                    if info.id != self.lastLoadedThumbId || self.latestThumbImage == nil {
                        self.lastLoadedThumbId = info.id
                        self.latestThumbId = info.id
                        self.latestThumbImage = info.image
                        self.latestThumbIsVideo = info.isVideo
                    }
                } else {
                    self.lastLoadedThumbId = ""
                    self.latestThumbId = nil
                    self.latestThumbImage = nil
                    self.latestThumbIsVideo = false
                }
            }
        }
    }

    func refreshLibraryFromVault() {
        let lib = PhoneMusicVault.shared.libraryJSON()
        let rawTracks = (lib["tracks"] as? [[String: Any]]) ?? []
        let parsed: [NativeTrackSummary] = rawTracks.compactMap { t in
            guard let id = t["id"] as? String else { return nil }
            let name = (t["name"] as? String) ?? id
            let artist = (t["artist"] as? String) ?? ""
            let dur = (t["duration_s"] as? Double) ?? Double((t["duration_s"] as? Int) ?? 0)
            let hasCov = (t["has_cover"] as? Bool) ?? false
            let fav = (t["fav"] as? Bool) ?? false
            return NativeTrackSummary(id: id, name: name, artist: artist, durationS: dur, hasCover: hasCov, fav: fav)
        }
        tracks = parsed
        // Pre-fill active track info even before playback begins so Stage never shows 0:00 / 0:00!
        if spkTrackId.isEmpty, let first = parsed.first {
            spkTrackId = first.id
            spkTitle = first.name
            spkArtist = first.artist
            spkDurationS = first.durationS
            loadCover(for: first.id)
            Task { await loadLyrics(for: first.id) }
        }
    }

    func showToast(_ message: String) {
        toastHideTask?.cancel()
        withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
            toastMessage = message
        }
        toastHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Camera Actions
    func setRawViewfinder(_ raw: Bool) {
        rawViewfinder = raw
        CharmStudioRouter.shared.setNativeRawMode(raw)
    }

    func selectPreset(_ presetId: String) {
        activePreset = presetId
        rawViewfinder = false
        CharmStudioRouter.shared.setNativeRawMode(false)
        var body: [String: Any] = ["preset": presetId]
        if let def = PhonePhotoVault.presetsDict[presetId] {
            for (k, v) in def where k != "label" && k != "desc" {
                body[k] = v
            }
            if let ev = def["exposure"] as? Int {
                liveExposure = Double(ev)
            }
        }
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: body)
            if presetId == "nvg_p43" || presetId == "wildlife_ir" {
                setIrPwm(255, immediate: true)
            } else if irPwm > 0 && presetId == "pixel_hdr" {
                setIrPwm(0, immediate: true)
            }
            await refreshStatusNow()
        }
    }

    func setLiveExposure(_ value: Double) {
        let clamped = max(-50, min(50, value))
        liveExposure = clamped
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: ["exposure": Int(clamped.rounded())])
        }
    }

    func setZoom(_ z: Double, persist: Bool = true) {
        let clamped = max(1.0, min(4.0, z))
        zoomFactor = clamped
        CharmStudioRouter.shared.setNativeZoom(clamped)
        if persist {
            Task {
                _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: ["zoom": (clamped * 100.0).rounded() / 100.0])
            }
        }
    }

    func setUndistort(_ amount: Double) {
        let clamped = max(0.0, min(100.0, amount))
        undistortAmount = clamped
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: ["undistort": Int(clamped.rounded())])
        }
    }

    func setIrDragging(_ dragging: Bool) {
        isDraggingIr = dragging
        if !dragging {
            setIrPwm(irPwm, immediate: true)
        }
    }

    func setIrPwm(_ pwm: Int, immediate: Bool = false) {
        let clamped = max(0, min(255, pwm))
        irPwm = clamped
        let now = CACurrentMediaTime()
        pendingIrTask?.cancel()
        if immediate || (now - lastIrSentAt) >= 0.13 {
            lastIrSentAt = now
            Task {
                _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/hardware/command", body: ["cmd": "IR \(clamped)"])
            }
        } else {
            pendingIrTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 130_000_000)
                guard !Task.isCancelled, let self else { return }
                self.lastIrSentAt = CACurrentMediaTime()
                _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/hardware/command", body: ["cmd": "IR \(clamped)"])
            }
        }
    }

    func setDemoMode(_ on: Bool) {
        demoOn = on
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/demo", body: ["on": on])
            await refreshStatusNow()
        }
    }

    func setHighResCapture(_ on: Bool) {
        highResCapture = on
        UserDefaults.standard.set(on, forKey: "charm_highres_capture")
    }

    func setCameraRotation(_ deg: Int) {
        let norm = ((deg % 360) + 360) % 360
        cameraRotation = norm
        UserDefaults.standard.set(norm, forKey: "charm_camera_rotation")
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/live-edit", body: ["rotate": norm])
        }
    }

    func setChimeEnabled(_ on: Bool) {
        setChime(on)
    }

    func capturePhoto(quickOverride: Bool? = nil) async -> Bool {
        guard !isCapturing else { return false }
        isCapturing = true
        defer { isCapturing = false }
        let useQuick = quickOverride ?? !highResCapture
        let res = await CharmStudioRouter.shared.invokeNativeAPI(
            path: "/api/capture",
            body: ["mode": useQuick ? "quick" : "photo", "quick": useQuick]
        )
        refreshThumbFromVault()
        if res["id"] != nil {
            CharmHaptics.shared.success()
            return true
        }
        CharmHaptics.shared.error()
        showToast("Couldn't take photo — try again")
        return false
    }

    func toggleVideoRecording() async {
        if isVideoRecording {
            isVideoRecording = false
            CharmHaptics.shared.medium()
            let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/video/stop", body: [:])
            refreshThumbFromVault()
            if res["item"] != nil {
                showToast("Saved video to Darkroom")
            }
        } else {
            CharmHaptics.shared.heavy()
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/video/start", body: ["target_fps": 24])
            isVideoRecording = true
            recElapsedS = 0
            recFrames = 0
        }
        await refreshStatusNow()
    }

    func toggleTimelapseRecording(intervalS: Double = 2.0) async {
        if isTimelapseActive {
            isTimelapseActive = false
            CharmHaptics.shared.medium()
            let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/timelapse/stop", body: [:])
            refreshThumbFromVault()
            if res["item"] != nil {
                showToast("Saved timelapse to Darkroom")
            }
        } else {
            CharmHaptics.shared.heavy()
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/timelapse/start", body: ["interval_s": intervalS])
            isTimelapseActive = true
            recElapsedS = 0
            recFrames = 0
        }
        await refreshStatusNow()
    }

    func toggleVoiceNote() async {
        if isLectureRecording {
            isLectureRecording = false
            CharmHaptics.shared.medium()
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/lecture/stop", body: [:])
            showToast("Voice note saved in Audio")
        } else {
            CharmHaptics.shared.medium()
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/lecture/start", body: ["title": "Quick Voice Note"])
            isLectureRecording = true
            showToast("Recording voice note…")
        }
        await refreshStatusNow()
    }

    // MARK: - Sentry Actions
    func updateSentry(
        enabled: Bool? = nil,
        sensitivity: String? = nil,
        zone: String? = nil,
        cooldownS: Int? = nil,
        chime: Bool? = nil,
        showBoxes: Bool? = nil,
        soundSentry: Bool? = nil
    ) {
        var body: [String: Any] = [:]
        if let enabled { sentryEnabled = enabled; body["enabled"] = enabled }
        if let sensitivity { sentrySensitivity = sensitivity; body["sensitivity"] = sensitivity }
        if let zone { sentryZone = zone; body["zone"] = zone }
        if let cooldownS { sentryCooldownS = cooldownS; body["cooldown_s"] = cooldownS }
        if let chime { sentryChime = chime; body["chime"] = chime }
        if let showBoxes { sentryShowBoxes = showBoxes; body["show_boxes"] = showBoxes }
        if let soundSentry { sentrySoundEnabled = soundSentry; body["sound_sentry"] = soundSentry }
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/sentry", body: body)
            await refreshStatusNow()
        }
    }

    func clearSentryEvents() {
        sentryDetections = 0
        sentryEvents = []
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/sentry/clear", body: [:])
        }
    }

    func testSentryAlarm() {
        Task {
            _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "sentry_alarm"])
        }
    }

    // MARK: - Intercom Actions
    func startIntercom() async -> Bool {
        let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/intercom/start", body: [:])
        if let ic = res["intercom"] as? [String: Any] {
            intercomActive = (ic["active"] as? Bool) ?? true
            intercomRinging = false
            return intercomActive
        }
        if let detail = res["detail"] as? String {
            showToast(detail)
        }
        return false
    }

    func stopIntercom() async {
        intercomActive = false
        intercomTalking = false
        intercomRinging = false
        _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/intercom/stop", body: [:])
    }

    func setIntercomTalking(_ talking: Bool) {
        guard intercomTalking != talking else { return }
        intercomTalking = talking
        IntercomAudioEngine.shared.setTalking(talking)
    }

    func ringIntercomDoorbell() async {
        CharmHaptics.shared.medium()
        _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/intercom/ring", body: [:])
        showToast("Doorbell chime sent")
    }

    func setIntercomButtonMode(_ doorbellMode: Bool) {
        intercomButtonMode = doorbellMode
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(
                path: "/api/intercom/config",
                body: ["button_mode": doorbellMode]
            )
        }
    }

    // MARK: - Music & Stage Actions
    func prepareTrackForStage(trackId: String?) {
        refreshLibraryFromVault()
        let activeId = (trackId?.isEmpty == false ? trackId! : nil) ?? (!spkTrackId.isEmpty ? spkTrackId : tracks.first?.id)
        guard let tid = activeId, !tid.isEmpty else { return }
        if tid != spkTrackId {
            if let meta = tracks.first(where: { $0.id == tid }) {
                spkTrackId = meta.id
                spkTitle = meta.name
                spkArtist = meta.artist
                spkDurationS = meta.durationS
            }
        }
        loadCover(for: tid)
        Task { await loadLyrics(for: tid) }
    }

    func playTrack(_ tid: String, seek: Double = 0.0) async {
        refreshLibraryFromVault()
        let effectiveTarget = (outdoorGuardMode && spkOutputTarget == "esp") ? "iphone" : spkOutputTarget
        if effectiveTarget != spkOutputTarget { spkOutputTarget = effectiveTarget }
        if let tr = tracks.first(where: { $0.id == tid }) {
            spkTrackId = tr.id
            spkTitle = tr.name
            spkArtist = tr.artist
            spkDurationS = tr.durationS
            spkElapsedS = seek
            spkElapsedStamp = CACurrentMediaTime()
            seekHoldUntil = CACurrentMediaTime() + 1.4
            spkLoaded = true
            spkPlaying = true
            spkPaused = false
            loadCover(for: tid)
            Task { await loadLyrics(for: tid) }
        }
        var body: [String: Any] = ["track_id": tid, "target": effectiveTarget, "volume": spkVolume]
        if seek > 0.2 { body["seek"] = seek }
        let res = await CharmStudioRouter.shared.invokeNativeAPI(
            path: "/api/music/play",
            body: body
        )
        if let spk = res["speaker"] as? [String: Any] {
            applySpeakerPayload(spk)
        } else if let detail = res["detail"] as? String {
            spkPlaying = false
            showToast(detail)
        }
    }

    func togglePlayPause() async {
        if !spkLoaded {
            let tid = !spkTrackId.isEmpty ? spkTrackId : (tracks.first?.id ?? "")
            guard !tid.isEmpty else { return }
            await playTrack(tid)
            return
        }
        let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/pause", body: [:])
        if let spk = res["speaker"] as? [String: Any] {
            applySpeakerPayload(spk)
        }
    }

    func skipTrack(delta: Int) async {
        await stepTrack(delta: delta)
    }

    func stepTrack(delta: Int) async {
        refreshLibraryFromVault()
        guard !tracks.isEmpty else { return }
        let curIdx = tracks.firstIndex(where: { $0.id == spkTrackId }) ?? 0
        let nextIdx: Int
        if shuffleEnabled && tracks.count > 1 {
            var candidate = Int.random(in: 0..<tracks.count)
            if candidate == curIdx { candidate = (curIdx + 1) % tracks.count }
            nextIdx = candidate
        } else {
            nextIdx = (curIdx + delta + tracks.count) % tracks.count
        }
        await playTrack(tracks[nextIdx].id)
    }

    func seek(to seconds: Double) async {
        let clamped = spkDurationS > 0.2 ? max(0, min(spkDurationS - 0.2, seconds)) : max(0, seconds)
        let now = CACurrentMediaTime()
        seekHoldUntil = now + 1.5
        spkElapsedS = clamped
        spkElapsedStamp = now
        let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/seek", body: ["pos_s": clamped])
        if let spk = res["speaker"] as? [String: Any] {
            applySpeakerPayload(spk)
        }
    }

    func setVolumeDragging(_ dragging: Bool) {
        isDraggingVolume = dragging
    }

    func setVolume(_ vol: Int) {
        let clamped = max(0, min(100, vol))
        spkVolume = clamped
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/volume", body: ["volume": clamped])
        }
    }

    private var outputSwitchSeq: UInt64 = 0

    func setOutputTarget(_ target: String) async {
        if target == "esp" && outdoorGuardMode {
            spkOutputTarget = "iphone"
            showToast("Outdoor Guard Mode keeps audio on iPhone & Bluetooth speakers")
            return
        }
        outputSwitchSeq &+= 1
        let mySeq = outputSwitchSeq
        let wasPlaying = spkPlaying && !spkPaused
        let curId = spkTrackId
        let resumePos = interpolatedPlaybackTime()
        spkOutputTarget = target
        let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/output", body: ["target": target])
        guard outputSwitchSeq == mySeq else { return }
        if let detail = res["detail"] as? String, !detail.isEmpty {
            showToast(detail)
        }
        if let spk = res["speaker"] as? [String: Any] {
            applySpeakerPayload(spk)
        }
        guard outputSwitchSeq == mySeq else { return }
        if wasPlaying && !curId.isEmpty {
            if curId.hasPrefix("q_") {
                let parts = curId.split(separator: "_").map(String.init)
                if parts.count >= 3, let sNum = Int(parts[1]) {
                    let qRes = await CharmStudioRouter.shared.invokeNativeAPI(
                        path: "/api/quran/import",
                        body: ["surah": sNum, "reciter": parts[2], "target": spkOutputTarget, "seek": resumePos]
                    )
                    guard outputSwitchSeq == mySeq else { return }
                    if let spk = qRes["speaker"] as? [String: Any] {
                        applySpeakerPayload(spk)
                    }
                    return
                }
            }
            await playTrack(curId, seek: resumePos)
        }
    }

    func setOutdoorGuardMode(_ on: Bool) {
        outdoorGuardMode = on
        UserDefaults.standard.set(on, forKey: "charm_outdoor_guard")
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/outdoor-guard", body: ["enabled": on])
            if on && spkOutputTarget == "esp" {
                await setOutputTarget("iphone")
            } else {
                await refreshStatusNow()
            }
        }
    }

    func markGuestsRead() {
        unreadGuestCount = 0
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/guest/read", body: [:])
        }
    }

    func clearGuestMessages() {
        guestMessages = []
        unreadGuestCount = 0
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/guest/clear", body: [:])
            await refreshStatusNow()
        }
    }

    func updatePortalConfig(enabled: Bool, ownerPin: String, clearTrusted: Bool = false) async -> Bool {
        captivePortalOn = enabled
        var body: [String: Any] = ["captive_portal": enabled]
        if ownerPin.count >= 4 { body["owner_pin"] = ownerPin }
        if clearTrusted { body["clear_trusted"] = true }
        let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/portal/config", body: body)
        await refreshStatusNow()
        return (res["ok"] as? Bool) == true
    }

    func updateBleSettings(mode: Int, owner: String) async {
        bleMode = mode
        bleOwner = owner
        _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/ble", body: ["mode": mode, "owner": owner])
        await refreshStatusNow()
    }

    func scanBleDevices() async -> [NativeBleDevice] {
        let res = await CharmStudioRouter.shared.invokeNativeAPI(method: "GET", path: "/api/ble/scan-list", body: [:])
        let arr = (res["devices"] as? [[String: Any]]) ?? []
        return arr.map { d in
            let addr = (d["addr"] as? String) ?? UUID().uuidString
            let name = (d["name"] as? String) ?? ""
            return NativeBleDevice(
                id: addr,
                name: name.isEmpty ? addr : name,
                addr: addr,
                rssi: (d["rssi"] as? Int) ?? -99,
                isOwner: (d["owner"] as? Bool) ?? false
            )
        }
    }

    func pingCharmLocator() {
        CharmHaptics.shared.medium()
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/hardware/command", body: ["cmd": "CHIME 1"])
            showToast("Pinged CHARM")
        }
    }

    func nudgeLyricsOffset(delta: Double) {
        let next = ((lyricsOffsetS + delta) * 10.0).rounded() / 10.0
        lyricsOffsetS = max(-15.0, min(15.0, next))
        let tid = spkTrackId
        let savedVal = lyricsOffsetS
        Task {
            _ = PhoneMusicVault.shared.updateLyricsOffset(tid: tid.isEmpty ? "_default" : tid, offsetS: savedVal)
        }
        showToast("Lyrics timing saved (\(String(format: "%+.1fs", savedVal)))")
    }

    func loadLyrics(for tid: String, force: Bool = false) async {
        guard !tid.isEmpty else { return }
        if !force && tid == lastLoadedLyricsId && (lyricsFound || !lyricsLines.isEmpty) { return }
        lastLoadedLyricsId = tid
        lyricsLoading = true
        let lyr = await PhoneMusicVault.shared.fetchLyrics(tid: tid)
        guard tid == spkTrackId || spkTrackId.isEmpty else { return }
        lyricsLoading = false
        lyricsFound = (lyr["found"] as? Bool) ?? false
        lyricsSynced = (lyr["synced"] as? Bool) ?? false
        lyricsIsQuran = (lyr["is_quran"] as? Bool) ?? false
        lyricsOffsetS = (lyr["offset_s"] as? NSNumber)?.doubleValue ?? PhoneMusicVault.shared.defaultLyricsOffset()
        lyricsPlain = (lyr["plain"] as? String) ?? ""
        let rawLines = (lyr["lines"] as? [[String: Any]]) ?? []
        lyricsLines = rawLines.enumerated().map { idx, row in
            NativeLyricLine(
                id: idx,
                time: (row["t"] as? Double) ?? Double((row["t"] as? Int) ?? 0),
                text: (row["text"] as? String) ?? "",
                translation: (row["translation"] as? String) ?? "",
                verseKey: (row["verse_key"] as? String) ?? ""
            )
        }
    }

    func setEspHost(_ host: String) {
        espHost = CharmAPIClient.normalizeBase(host)
        CharmStudioRouter.shared.setEspHost(espHost)
        showToast("Updated puck address")
    }

    func setChime(_ on: Bool) {
        chimeOn = on
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/hardware/command", body: ["cmd": "CHIME \(on ? 1 : 0)"])
        }
    }

    func refreshStatusNow() async {
        let snap = CharmStudioRouter.shared.currentStatusSnapshot()
        applyStatusSnapshot(snap)
    }

    // MARK: - Cover & Dynamic Ambient Palette Sampler
    private func loadCover(for tid: String) {
        lastLoadedCoverId = tid
        if let data = PhoneMusicVault.shared.coverData(tid: tid), let img = UIImage(data: data) {
            spkCoverImage = img
            coverPalette = Self.extractPalette(from: img)
        } else {
            spkCoverImage = nil
            coverPalette = [
                Color(red: 0.16, green: 0.25, blue: 0.52),
                Color(red: 0.08, green: 0.12, blue: 0.26),
                Color(red: 0.36, green: 0.16, blue: 0.44)
            ]
        }
    }

    private static func extractPalette(from image: UIImage) -> [Color] {
        guard let cg = image.cgImage else {
            return [.indigo, .blue, .purple]
        }
        let w = 6
        let h = 6
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return [.indigo, .blue, .purple]
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        func sample(_ x: Int, _ y: Int) -> Color {
            let idx = (y * w + x) * 4
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            // Lift overly dark album covers slightly so Liquid Glass always has rich color to refract
            let boost = (r + g + b) < 0.35 ? 0.14 : 0.0
            return Color(red: min(1, r + boost), green: min(1, g + boost), blue: min(1, b + boost))
        }
        return [sample(1, 1), sample(4, 2), sample(2, 4)]
    }
}
