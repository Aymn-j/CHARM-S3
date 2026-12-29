import CoreGraphics
import CryptoKit
import Foundation
import Network
import QuartzCore
import UIKit

/// Complete Native iOS Studio Router bridging the embedded 1:1 Apple Liquid Glass React Studio
/// to Apple Metal CoreImage, Apple Vision Face Detection, AVAssetWriter H.264 MP4,
/// PhotoKit, iPhone Music/Lecture Vaults, and the live ESP32-S3 hardware over Wi-Fi!
final class CharmStudioRouter: @unchecked Sendable {
    static let shared = CharmStudioRouter()

    private let lock = NSLock()
    private let api: CharmAPIClient
    private let faceDetector = VisionFaceDetector()
    private let lumaGate = LumaMotionGate()
    private let videoRecorder = NativeVideoRecorder()
    private let renderQueue = DispatchQueue(label: "com.charms3.render", qos: .userInitiated)
    private var isRenderingFrame: Bool = false
    private var mjpegClient: MJPEGStreamClient?
    private var espPollTask: Task<Void, Never>?
    private var espSseTask: Task<Void, Never>?
    private var sseConnected: Bool = false

    // Live hardware + stream state
    private var espHost: String
    private var espConnected: Bool = false
    private var lastEspSeenDate: Date = .distantPast
    private var espStatus: [String: Any] = [:]
    private var demoOn: Bool = false
    private var latestRawFrame: UIImage?
    private var latestNativeFrame: UIImage?
    private var latestRawJpeg: Data?
    private var latestRenderedJpeg: Data?
    private var latestHist: [String: Any] = PhonePhotoVault.shared.defaultHistogram()
    private var liveEdit: [String: Any] = PhonePhotoVault.defaultEdit
    private var hudFocusPeaking: Bool = false
    private var hudZebra: Bool = false
    private var fpsMeasured: Double = 0
    private var lastFrameDate: Date = .distantPast
    private var lastStreamKickDate: Date = .distantPast
    private var captureInFlight: Bool = false
    private var activeStreamViewers: Int = 0
    private var nativeCameraActive: Bool = false
    private var nativeRawMode: Bool = false
    private var nativeDemoTask: Task<Void, Never>?
    private var frameSeq: UInt64 = 0
    private var histTick: Int = 0
    private var mjpegRunning: Bool = false
    private var streamIdleWork: DispatchWorkItem?

    // Live Apple Vision Face Detection + Sentry State
    private var sentryEnabled: Bool = false
    private var sentryCooldownS: Int = 12
    private var sentrySensitivity: String = "balanced"
    private var sentryZone: String = "full"
    private var sentryCapMode: String = "photo"
    private var sentryChime: Bool = true
    private var sentryShowBoxes: Bool = true
    private var sentryDetections: Int = 0
    private var sentryEvents: [[String: Any]] = []
    private var liveFaceBoxes: [[Double]] = []
    private var liveHumanBoxes: [[Double]] = []
    private var lastSentryTrigger: Date = .distantPast
    private var sentryConfirmStreak: Int = 0
    private var sentryVisionBusy: Bool = false
    private var lastVisionDispatchAt: Date = .distantPast
    private var sentrySoundEnabled: Bool = false
    private var puckGuardingMode: Bool = false
    private var espSpeakerStreaming: Bool = false
    private var espLastTrackId: String = ""
    private var espLastTitle: String = ""
    private var espLastArtist: String = ""
    private var espLastDurationS: Double = 0.0
    private var espPlayStartDate: Date = .distantPast
    private var espSeekBaseS: Double = 0.0
    private var espPausedPosS: Double = 0.0
    private var espPausedTrackId: String = ""
    private var espPausedStreamUrl: String = ""
    private var espPausedIsRadio: Bool = false
    private var lastSeenIntercomRingSeq: Int = -1
    private var suppressSelfRingUntil: Date = .distantPast
    private var outdoorGuardMode: Bool = UserDefaults.standard.bool(forKey: "charm_outdoor_guard")
    private var guestMessages: [[String: Any]] = []
    private var lastSeenGuestId: Int = 0
    private var unreadGuestCount: Int = 0

    // Native Video & Timelapse Recording State
    private var videoActive: Bool = false
    private var timelapseActive: Bool = false
    private var recStartDate: Date?
    private var recFramesCount: Int = 0
    private var recTargetFps: Int = 15
    private var recIntervalS: Double = 2.0
    private var lastLapseTick: Date = .distantPast
    private var espLectureActive: Bool = false

    // Quran.com v4 Cached 114 Chapters
    private var quranChaptersCache: [[String: Any]]?

    // R7: Cached storage totals (recomputed on mutation or every 30s, never walking disk every second!)
    private var cachedCapMb: Double = 0.0
    private var cachedLecMb: Double = 0.0
    private var cachedMusMb: Double = 0.0
    private var lastStorageScanDate: Date = .distantPast
    private var lastStatusCacheSaveAt: Date = .distantPast

    func invalidateStorageCache() {
        lock.lock()
        lastStorageScanDate = .distantPast
        lock.unlock()
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: "charm_host_url") ?? "http://192.168.4.1"
        self.espHost = CharmAPIClient.normalizeBase(saved)
        self.api = CharmAPIClient(baseURL: self.espHost)
    }

    func startBackgroundEngines() {
        startEspPolling()
        startEspSseListener()
        // Wait for an active camera viewer or armed Sentry before opening Port 81 (saves ESP32 + iPhone battery!)
        scheduleStreamIdleCheck()
    }

    func pauseStreamForBackground() {
        lock.lock()
        streamIdleWork?.cancel()
        streamIdleWork = nil
        mjpegRunning = false
        let client = mjpegClient
        mjpegClient = nil
        let wasVideo = videoActive
        let wasLapse = timelapseActive
        let sArmed = sentryEnabled
        let sSens = sentrySensitivity
        let sZone = sentryZone
        let sCd = sentryCooldownS
        let sChime = sentryChime
        let sBoxes = sentryShowBoxes
        if sArmed { puckGuardingMode = true }
        lock.unlock()
        client?.stop()
        // §4.3: Hand Sentry cleanly to the puck when app backgrounds ("Puck is guarding")
        if sArmed {
            Task {
                _ = try? await self.api.updateSentry(
                    enabled: true, sensitivity: sSens, zone: sZone,
                    cooldownS: sCd, chime: sChime, showBoxes: sBoxes, mode: "active"
                )
            }
            pushStatusToNativeStore()
        }
        // R6: Auto-finalize any active video or timelapse recording before iOS suspends the app!
        if wasVideo {
            Task { _ = await self.invokeLocalJSON(path: "/api/video/stop") }
        } else if wasLapse {
            Task { _ = await self.invokeLocalJSON(path: "/api/timelapse/stop") }
        }
    }

    func resumeStreamFromForeground() {
        lock.lock()
        let needsCam = activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive
        let sArmed = sentryEnabled
        let sSens = sentrySensitivity
        let sZone = sentryZone
        let sCd = sentryCooldownS
        let sChime = sentryChime
        let sBoxes = sentryShowBoxes
        puckGuardingMode = false
        lock.unlock()
        if needsCam {
            ensureMjpegRunning()
        }
        if sArmed {
            Task {
                _ = try? await self.api.updateSentry(
                    enabled: true, sensitivity: sSens, zone: sZone,
                    cooldownS: sCd, chime: sChime, showBoxes: sBoxes, mode: "passive"
                )
            }
            pushStatusToNativeStore()
        }
        updateNativeDemoLoop()
    }

    func setNativeCameraActive(_ active: Bool) {
        lock.lock()
        let changed = (nativeCameraActive != active)
        nativeCameraActive = active
        let cachedImg = nativeRawMode ? latestRawFrame : nil
        let cachedJpg = latestRenderedJpeg ?? latestRawJpeg
        let fps = fpsMeasured
        lock.unlock()
        if active {
            ensureMjpegRunning()
            if let img = cachedImg ?? (cachedJpg.flatMap { UIImage(data: $0) }) {
                DispatchQueue.main.async {
                    CharmNativeStore.shared.receiveLiveFrame(img, fps: fps)
                }
            }
            if changed { pushStatusToNativeStore() }
        } else {
            scheduleStreamIdleCheck()
        }
        updateNativeDemoLoop()
    }

    func setNativeRawMode(_ raw: Bool) {
        lock.lock()
        nativeRawMode = raw
        let rawImg = latestRawFrame
        let curEdit = liveEdit
        let fps = fpsMeasured
        lock.unlock()
        if let rawImg {
            renderQueue.async {
                let out = raw ? rawImg : PhonePhotoVault.shared.renderImage(rawImg, edit: curEdit)
                DispatchQueue.main.async {
                    CharmNativeStore.shared.receiveLiveFrame(out, fps: fps)
                }
            }
        }
    }

    func setNativeZoom(_ zoom: Double) {
        let clamped = max(1.0, min(4.0, zoom))
        lock.lock()
        liveEdit["zoom"] = clamped
        let rawImg = latestRawFrame
        let curEdit = liveEdit
        let raw = nativeRawMode
        let fps = fpsMeasured
        lock.unlock()
        if let rawImg, !raw {
            renderQueue.async {
                let out = PhonePhotoVault.shared.renderImage(rawImg, edit: curEdit)
                DispatchQueue.main.async {
                    CharmNativeStore.shared.receiveLiveFrame(out, fps: fps)
                }
            }
        }
    }

    private func updateNativeDemoLoop() {
        lock.lock()
        let shouldRun = nativeCameraActive && demoOn && !espConnected
        let existing = nativeDemoTask
        if !shouldRun {
            nativeDemoTask = nil
        }
        lock.unlock()
        if !shouldRun {
            existing?.cancel()
            return
        }
        if existing != nil { return }
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.lock.lock()
                let keep = self.nativeCameraActive && self.demoOn && !self.espConnected
                let curEdit = self.liveEdit
                let raw = self.nativeRawMode
                self.lock.unlock()
                if !keep { break }
                let demoImg = PhonePhotoVault.shared.makeDemoFrame(phase: Date().timeIntervalSinceReferenceDate * 1.4)
                let outImg = raw ? demoImg : PhonePhotoVault.shared.renderImage(demoImg, edit: curEdit)
                self.lock.lock()
                self.latestNativeFrame = outImg
                self.lock.unlock()
                await MainActor.run {
                    CharmNativeStore.shared.receiveLiveFrame(outImg, fps: 20.0)
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            self?.lock.lock()
            self?.nativeDemoTask = nil
            self?.lock.unlock()
        }
        lock.lock()
        nativeDemoTask = task
        lock.unlock()
    }

    func currentStatusSnapshot() -> [String: Any] {
        buildStatusPayload()
    }

    func pushStatusToNativeStore() {
        let snap = buildStatusPayload()
        DispatchQueue.main.async {
            CharmNativeStore.shared.applyStatusSnapshot(snap)
        }
    }

    func invokeNativeAPI(method: String = "POST", path: String, body: [String: Any] = [:]) async -> [String: Any] {
        let resp = await invokeLocalJSON(method: method, path: path, body: body)
        pushStatusToNativeStore()
        if let obj = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any] {
            return obj
        }
        return [:]
    }

    func setEspHost(_ raw: String) {
        let norm = CharmAPIClient.normalizeBase(raw)
        lock.lock()
        espHost = norm
        let needsCam = activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive
        lock.unlock()
        UserDefaults.standard.set(norm, forKey: "charm_host_url")
        Task {
            await api.setBaseURL(norm)
            if needsCam {
                self.startMjpegIntake()
            }
            self.startEspSseListener()
        }
    }

    private func ensureMjpegRunning() {
        lock.lock()
        streamIdleWork?.cancel()
        streamIdleWork = nil
        let already = mjpegRunning && mjpegClient != nil
        lock.unlock()
        if !already {
            startMjpegIntake()
        }
    }

    private func scheduleStreamIdleCheck() {
        lock.lock()
        streamIdleWork?.cancel()
        if activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive {
            streamIdleWork = nil
            lock.unlock()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillIdle = self.activeStreamViewers == 0 && !self.nativeCameraActive && !self.sentryEnabled && !self.videoActive && !self.timelapseActive
            let client = stillIdle ? self.mjpegClient : nil
            if stillIdle {
                self.mjpegClient = nil
                self.mjpegRunning = false
            }
            self.lock.unlock()
            client?.stop()
        }
        streamIdleWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    private func startEspPolling() {
        espPollTask?.cancel()
        espPollTask = Task {
            while !Task.isCancelled {
                // Yield ESP32 Port 80 completely while user is speaking on Two-Way Intercom!
                if !IntercomAudioEngine.shared.isCurrentlyTalking {
                    await pollEspOnce()
                }
                lock.lock(); let hasSse = sseConnected; lock.unlock()
                let sleepNs: UInt64
                if IntercomAudioEngine.shared.isCallActive {
                    sleepNs = 2_400_000_000
                } else if hasSse {
                    sleepNs = 3_000_000_000 // FW3: SSE delivers instant push deltas, so status poll slows to 3s!
                } else {
                    sleepNs = 1_100_000_000
                }
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    // FW3: Server-Sent Events subscriber (`GET /api/events`) for instant (<50ms) doorbell, sentry & speaker pushes!
    private func startEspSseListener() {
        espSseTask?.cancel()
        espSseTask = Task.detached(priority: .utility) { [weak self] in
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 35
            cfg.timeoutIntervalForResource = 3600
            let sess = URLSession(configuration: cfg)
            while !Task.isCancelled {
                guard let self else { break }
                self.lock.lock()
                let host = self.espHost
                let isConn = self.espConnected || Date().timeIntervalSince(self.lastEspSeenDate) < 12.0
                self.lock.unlock()
                if !isConn {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                guard let url = URL(string: "\(host)/api/events") else {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    continue
                }
                var req = URLRequest(url: url, timeoutInterval: 35)
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                req.cachePolicy = .reloadIgnoringLocalCacheData
                do {
                    let (bytes, resp) = try await sess.bytes(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        self.lock.lock(); self.sseConnected = true; self.lock.unlock()
                        var curEvent = "message"
                        var curData = ""
                        var lineBytes: [UInt8] = []
                        lineBytes.reserveCapacity(256)
                        // Byte-level SSE line parser preserves blank lines (\n\n) that URLSession.AsyncBytes.lines skips!
                        for try await byte in bytes {
                            if Task.isCancelled { break }
                            if byte == 0x0A { // '\n'
                                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                                let line = String(decoding: lineBytes, as: UTF8.self)
                                lineBytes.removeAll(keepingCapacity: true)
                                if line.isEmpty {
                                    if !curData.isEmpty {
                                        CharmDiagnostics.shared.recordSseEvent()
                                        await self.handleSseEvent(name: curEvent, data: curData)
                                    }
                                    curEvent = "message"
                                    curData = ""
                                } else if line.hasPrefix("event:") {
                                    curEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                                } else if line.hasPrefix("data:") {
                                    let part = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                                    curData = curData.isEmpty ? part : (curData + "\n" + part)
                                    if curData.count > 32768 { curData = "" }
                                }
                            } else if lineBytes.count < 16384 {
                                lineBytes.append(byte)
                            }
                        }
                    }
                } catch {}
                self.lock.lock(); self.sseConnected = false; self.lock.unlock()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            sess.invalidateAndCancel()
        }
    }

    private func handleSseEvent(name: String, data: String) async {
        let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]) ?? [:]
        switch name {
        case "doorbell":
            let ringSeq = (obj["ring_seq"] as? Int) ?? 0
            var fire = false
            lock.lock()
            lastEspSeenDate = Date()
            espConnected = true
            if ringSeq > 0 && ringSeq != lastSeenIntercomRingSeq {
                lastSeenIntercomRingSeq = ringSeq
                if Date() > suppressSelfRingUntil { fire = true }
            }
            lock.unlock()
            if fire {
                lock.lock(); let og = outdoorGuardMode; lock.unlock()
                if og { PhoneMusicVault.shared.playIndoorDoorbellChime() }
                IntercomCallManager.shared.reportIncomingDoorbellCall()
                SentryNotificationManager.shared.postIntercomCallAlert()
                WatchBridgeManager.shared.pushAlertToWatch(type: "doorbell", title: "Doorbell Ringing")
                await MainActor.run {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
            pushStatusToNativeStore()
        case "guest":
            guard let gid = obj["id"] as? Int, gid > 0 else {
                lock.lock(); lastEspSeenDate = Date(); lock.unlock()
                return
            }
            let sender = (obj["sender"] as? String) ?? "Visitor"
            let text = (obj["text"] as? String) ?? ""
            let ts = (obj["ts"] as? Int) ?? Int(Date().timeIntervalSince1970)
            var isNew = false
            lock.lock()
            if !text.isEmpty && gid != lastSeenGuestId && (gid > lastSeenGuestId || gid < lastSeenGuestId) {
                if gid > lastSeenGuestId || !guestMessages.contains(where: { ($0["id"] as? Int) == gid && ($0["text"] as? String) == text }) {
                    lastSeenGuestId = max(lastSeenGuestId, gid)
                    isNew = true
                    guestMessages.insert(["id": gid, "sender": sender, "text": text, "ts": ts], at: 0)
                    if guestMessages.count > 30 { guestMessages = Array(guestMessages.prefix(30)) }
                    unreadGuestCount += 1
                }
            }
            let og = outdoorGuardMode
            lock.unlock()
            if isNew {
                if og { PhoneMusicVault.shared.playIndoorDoorbellChime() }
                SentryNotificationManager.shared.postGuestMessageAlert(sender: sender, text: text)
                WatchBridgeManager.shared.pushAlertToWatch(type: "sentry", title: "\(sender): \(text)")
            }
            pushStatusToNativeStore()
        case "sentry":
            lock.lock(); lastEspSeenDate = Date(); lock.unlock()
            await pollEspOnce()
        case "speaker":
            lock.lock()
            lastEspSeenDate = Date()
            if var spk = espStatus["speaker"] as? [String: Any] {
                if let el = obj["elapsed_s"] as? Double { spk["elapsed_s"] = el }
                if let pl = obj["playing"] as? Bool { spk["playing"] = pl }
                if let v = obj["volume"] as? Int { spk["volume"] = v }
                espStatus["speaker"] = spk
            }
            lock.unlock()
            pushStatusToNativeStore()
        case "telemetry":
            lock.lock()
            lastEspSeenDate = Date()
            if let rssi = obj["rssi"] as? Int { espStatus["rssi"] = rssi }
            if var tel = espStatus["telemetry"] as? [String: Any] {
                if let t = obj["chip_temp_c"] as? Double { tel["chip_temp_c"] = t }
                if let r = obj["rssi"] as? Int { tel["rssi"] = r }
                if let f = obj["fps_sensor"] as? Double { tel["fps_sensor"] = f }
                if let u = obj["uptime_s"] as? Int { tel["uptime_s"] = u }
                if let kb = obj["int_free_kb"] as? Int { tel["int_free_kb"] = kb }
                espStatus["telemetry"] = tel
            }
            lock.unlock()
            pushStatusToNativeStore()
        default:
            lock.lock(); lastEspSeenDate = Date(); lock.unlock()
        }
    }

    private func pollEspOnce() async {
        lock.lock()
        let host = espHost
        lock.unlock()
        guard let url = URL(string: "\(host)/api/status") else { return }
        var req = URLRequest(url: url, timeoutInterval: 2.8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                lock.lock()
                let wasConnected = espConnected
                espConnected = true
                lastEspSeenDate = Date()
                espStatus = json
                let icDict = json["intercom"] as? [String: Any]
                let ringSeq = (icDict?["ring_seq"] as? Int) ?? 0
                let isRinging = (icDict?["ringing"] as? Bool) ?? false
                var fireCallAlert = false
                if lastSeenIntercomRingSeq < 0 {
                    lastSeenIntercomRingSeq = ringSeq
                } else if ringSeq < lastSeenIntercomRingSeq {
                    // CHARM rebooted: reset ring sequence tracker cleanly!
                    lastSeenIntercomRingSeq = ringSeq
                    if isRinging && ringSeq > 0 && Date() > suppressSelfRingUntil {
                        fireCallAlert = true
                    }
                } else if ringSeq > lastSeenIntercomRingSeq && isRinging {
                    lastSeenIntercomRingSeq = ringSeq
                    if Date() > suppressSelfRingUntil {
                        fireCallAlert = true
                    }
                }
                let og = outdoorGuardMode
                lock.unlock()
                if fireCallAlert {
                    if og { PhoneMusicVault.shared.playIndoorDoorbellChime() }
                    IntercomCallManager.shared.reportIncomingDoorbellCall()
                    SentryNotificationManager.shared.postIntercomCallAlert()
                    WatchBridgeManager.shared.pushAlertToWatch(type: "doorbell", title: "Doorbell Ringing")
                    await MainActor.run {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                }
                if !wasConnected {
                    Task {
                        await self.api.refreshAuthTokenIfNeeded()
                        await self.syncGuestMessagesFromCharm()
                    }
                }
                if let gLastId = json["guest_last_id"] as? Int {
                    lock.lock(); let prevId = lastSeenGuestId; lock.unlock()
                    if gLastId > prevId {
                        Task { await self.syncGuestMessagesFromCharm() }
                    }
                }
                WatchBridgeManager.shared.pushStateThrottled()
                pushStatusToNativeStore()
                lock.lock()
                let shouldCache = Date().timeIntervalSince(lastStatusCacheSaveAt) > 15.0
                if shouldCache { lastStatusCacheSaveAt = Date() }
                lock.unlock()
                if shouldCache {
                    CharmDiagnostics.shared.saveStatusCache(buildStatusPayload())
                }
                updateNativeDemoLoop()
                return
            }
        } catch {}
        lock.lock()
        // Grace window: don't drop connected flag on a single busy MJPEG frame poll timeout
        if Date().timeIntervalSince(lastEspSeenDate) > 8.0 {
            espConnected = false
        }
        lock.unlock()
        WatchBridgeManager.shared.pushStateThrottled()
        pushStatusToNativeStore()
        updateNativeDemoLoop()
    }

    private func startMjpegIntake() {
        lock.lock()
        let oldClient = mjpegClient
        let client = MJPEGStreamClient(
            onFrame: { [weak self] img, rawJpeg, rollingFps in
                self?.ingestLiveFrame(img, rawJpeg: rawJpeg, rollingFps: rollingFps)
            },
            onError: { _ in }
        )
        mjpegClient = client
        mjpegRunning = true
        lock.unlock()
        oldClient?.stop()
        Task {
            if let url = await api.streamURL() {
                self.lock.lock()
                let stillOwner = (self.mjpegClient === client && self.mjpegRunning)
                self.lock.unlock()
                if stillOwner {
                    client.start(url: url)
                }
            }
        }
    }

    private func ingestLiveFrame(_ img: UIImage, rawJpeg: Data, rollingFps: Double) {
        let now = Date()
        lock.lock()
        let dt = now.timeIntervalSince(lastFrameDate)
        lastFrameDate = now
        if rollingFps > 0.1 {
            fpsMeasured = fpsMeasured <= 0.1 ? rollingFps : (fpsMeasured * 0.65 + rollingFps * 0.35)
        } else if dt > 0.01 && dt < 2.0 {
            let inst = 1.0 / dt
            fpsMeasured = fpsMeasured <= 0.1 ? inst : (fpsMeasured * 0.8 + inst * 0.2)
        }
        let currentFps = fpsMeasured
        latestRawFrame = img
        latestRawJpeg = rawJpeg
        frameSeq &+= 1
        histTick += 1
        let doHist = (histTick % 3 == 0)
        let viewers = activeStreamViewers
        let nativeOn = nativeCameraActive
        let rawMode = nativeRawMode
        let curEdit = liveEdit
        let sOn = sentryEnabled
        let vRec = videoActive
        let tRec = timelapseActive
        let lapseInt = recIntervalS
        let canLapse = now.timeIntervalSince(lastLapseTick) >= lapseInt
        if tRec && canLapse { lastLapseTick = now }
        lock.unlock()

        // Direct Metal GPU Video Encode (100% FIFO frame order — NEVER drops or scrambles timestamps!)
        if vRec || (tRec && canLapse) {
            if let styledCI = PhonePhotoVault.shared.renderCIImage(img, edit: curEdit) {
                self.videoRecorder.append(ciImage: styledCI) { [weak self] c in
                    guard let self else { return }
                    self.lock.lock()
                    self.recFramesCount = c
                    self.lock.unlock()
                }
            }
        }

        // Non-blocking Metal GPU Viewfinder ISP on dedicated queue (latest-frame-wins so live preview hits full 24-27 fps!)
        if viewers > 0 || nativeOn {
            lock.lock()
            let busy = isRenderingFrame
            if !busy { isRenderingFrame = true }
            lock.unlock()
            if !busy {
                renderQueue.async { [weak self] in
                    guard let self else { return }
                    let t0 = CACurrentMediaTime()
                    let needStyled = viewers > 0 || !rawMode
                    let styled = needStyled ? PhonePhotoVault.shared.renderImage(img, edit: curEdit) : img
                    let nativeDisplay = rawMode ? img : styled
                    CharmDiagnostics.shared.recordFrameRender(ms: (CACurrentMediaTime() - t0) * 1000.0)

                    if nativeOn {
                        DispatchQueue.main.async {
                            CharmNativeStore.shared.receiveLiveFrame(nativeDisplay, fps: currentFps)
                        }
                    }

                    var styledJpeg: Data? = nil
                    var hist: [String: Any]? = nil
                    if viewers > 0 {
                        styledJpeg = styled.jpegData(compressionQuality: vRec ? 0.72 : 0.80) ?? rawJpeg
                        hist = (!vRec && doHist) ? PhonePhotoVault.shared.computeHistogram(for: styled) : nil
                    }

                    self.lock.lock()
                    self.latestNativeFrame = nativeDisplay
                    if let styledJpeg { self.latestRenderedJpeg = styledJpeg }
                    if let hist { self.latestHist = hist }
                    self.isRenderingFrame = false
                    self.lock.unlock()
                }
            }
        }

        // §4.3 Two-stage Sentry: fast 64x48 luma gate first (no Task per frame!), then Vision at 0.28s on motion / 2.0s static
        if sOn {
            let (motionScore, meanLuma) = lumaGate.evaluate(img)
            let wantInterval: TimeInterval = motionScore >= 0.025 ? 0.28 : 2.0
            lock.lock()
            let canSpawn = !sentryVisionBusy && now.timeIntervalSince(lastVisionDispatchAt) >= wantInterval
            if canSpawn {
                sentryVisionBusy = true
                lastVisionDispatchAt = now
            }
            let curIr = ((espStatus["telemetry"] as? [String: Any])?["ir_pwm"] as? Int) ?? (espStatus["ir_pwm"] as? Int) ?? 0
            let rotDeg = (curEdit["rotate"] as? Int) ?? Int((curEdit["rotate"] as? Double) ?? 0)
            lock.unlock()
            if canSpawn {
                let lowLight = (meanLuma < 0.28) || (curIr > 0)
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    await self.runVisionSentry(
                        on: img,
                        rawJpeg: rawJpeg,
                        sentryOn: true,
                        rotationDegrees: rotDeg,
                        lowLightBoost: lowLight
                    )
                    self.lock.lock()
                    self.sentryVisionBusy = false
                    self.lock.unlock()
                }
            }
        }
    }

    private func runVisionSentry(
        on img: UIImage,
        rawJpeg: Data,
        sentryOn: Bool,
        rotationDegrees: Int = 0,
        lowLightBoost: Bool = false
    ) async {
        lock.lock()
        let sens = sentrySensitivity
        lock.unlock()
        guard let det = await faceDetector.detectPeople(
            in: img,
            sensitivity: sens,
            rotationDegrees: rotationDegrees,
            lowLightBoost: lowLightBoost,
            minInterval: 0.24
        ) else { return }
        let fBoxes: [[Double]] = det.faces.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        let hBoxes: [[Double]] = det.humans.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        let allBoxes = det.faces + det.humans
        let requiredStreak = VisionFaceDetector.thresholds(for: sens).confirmFrames

        // Push tracking boxes straight to native Camera HUD with zero polling delay
        let fRects = det.faces
        let hRects = det.humans
        await MainActor.run {
            CharmNativeStore.shared.receiveLiveSentryBoxes(faces: fRects, humans: hRects)
        }

        lock.lock()
        liveFaceBoxes = fBoxes
        liveHumanBoxes = hBoxes
        let zone = sentryZone
        let cd = Double(max(4, sentryCooldownS))
        let lastTrig = lastSentryTrigger
        let inZoneHit = sentryOn && allBoxes.contains(where: { VisionFaceDetector.boxMatchesZone($0, zone: zone) })
        if inZoneHit {
            sentryConfirmStreak += 1
        } else {
            sentryConfirmStreak = 0
        }
        let canTrigger = inZoneHit && sentryConfirmStreak >= requiredStreak && Date().timeIntervalSince(lastTrig) >= cd
        if canTrigger {
            lastSentryTrigger = Date()
            sentryConfirmStreak = 0
        }
        let curEdit = liveEdit
        let shouldChime = sentryChime
        let isDemo = demoOn
        let isConn = espConnected
        lock.unlock()

        if canTrigger {
            await MainActor.run {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            // D6: Save the EXACT triggering frame immediately so the alert NEVER shows an empty room!
            let triggerJpeg = (!rawJpeg.isEmpty && !PhonePhotoVault.isCorruptedCapture(jpegData: rawJpeg))
                ? rawJpeg
                : (img.jpegData(compressionQuality: 0.88) ?? rawJpeg)
            if !triggerJpeg.isEmpty {
                let item = PhonePhotoVault.shared.saveCapturedPhoto(
                    jpegData: triggerJpeg, mode: "sentry_person", edit: curEdit, saveToApplePhotos: true
                )
                let pid = (item["id"] as? String) ?? ""
                let reason = !det.faces.isEmpty
                    ? "Person Face (\(det.faces.count))"
                    : "Person Body (\(det.humans.count))"
                let evTs = Int(Date().timeIntervalSince1970)
                let ev: [String: Any] = [
                    "ts": evTs,
                    "photo_id": pid,
                    "reason": reason,
                    "faces": det.faces.count,
                    "motion_pct": 100
                ]
                lock.lock()
                sentryDetections += 1
                sentryEvents.insert(ev, at: 0)
                if sentryEvents.count > 12 { sentryEvents = Array(sentryEvents.prefix(12)) }
                lock.unlock()
                let alertJpeg = (!pid.isEmpty ? PhonePhotoVault.shared.fileData(id: pid, kind: "rendered")?.0 : nil) ?? triggerJpeg
                SentryNotificationManager.shared.postIntruderAlert(
                    reason: reason,
                    jpegData: alertJpeg,
                    focusBox: det.faces.first ?? det.humans.first
                )
                WatchBridgeManager.shared.pushAlertToWatch(type: "sentry", title: reason)
                lock.lock(); let og = outdoorGuardMode; lock.unlock()
                if og {
                    PhoneMusicVault.shared.playIndoorDoorbellChime()
                } else if shouldChime && isConn && !isDemo {
                    Task { try? await self.api.sendHardwareCommand("CHIME 1") }
                }
                // Background 3MP hero shot attached to this event without blocking the instant alert
                if isConn && !isDemo {
                    Task.detached(priority: .utility) { [weak self] in
                        guard let self, let heroJpeg = await self.grabCaptureJpeg(),
                              !PhonePhotoVault.isCorruptedCapture(jpegData: heroJpeg) else { return }
                        let heroItem = PhonePhotoVault.shared.saveCapturedPhoto(
                            jpegData: heroJpeg, mode: "sentry_hero", edit: curEdit, saveToApplePhotos: false
                        )
                        if let heroPid = heroItem["id"] as? String, !heroPid.isEmpty {
                            self.lock.lock()
                            if let idx = self.sentryEvents.firstIndex(where: { ($0["photo_id"] as? String) == pid }) {
                                self.sentryEvents[idx]["hero_photo_id"] = heroPid
                            }
                            self.lock.unlock()
                        }
                    }
                }
            }
        }
    }

    private func grabCaptureJpeg(quick: Bool = false) async -> Data? {
        lock.lock()
        let isDemo = demoOn
        let fallback = latestRawJpeg
        captureInFlight = true
        lock.unlock()
        defer {
            lock.lock()
            captureInFlight = false
            let needsKick = (activeStreamViewers > 0 || nativeCameraActive) && espConnected && Date().timeIntervalSince(lastFrameDate) > 1.2
            lock.unlock()
            if needsKick {
                startMjpegIntake()
            }
        }
        if !isDemo {
            // Auto-validate captured frame against OV3660 green vertical stripes & rainbow MCU blocks; retry cleanly once!
            for _ in 0..<2 {
                if let (data, _) = try? await api.capturePhoto(saveToFlash: false, quick: quick),
                   data.count > 1024,
                   !PhonePhotoVault.isCorruptedCapture(jpegData: data) {
                    return data
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        if let fb = fallback, !PhonePhotoVault.isCorruptedCapture(jpegData: fb) { return fb }
        if let fb = fallback { return fb }
        return PhonePhotoVault.shared.makeDemoFrame(phase: Date().timeIntervalSinceReferenceDate).jpegData(compressionQuality: 0.90)
    }

    // MARK: - On-Demand Deduplicated Live MJPEG Streamer to WKWebView (`GET /api/stream`)
    func serveMjpegStream(conn: NWConnection, rawMode: Bool) {
        lock.lock()
        activeStreamViewers += 1
        lock.unlock()
        ensureMjpegRunning()

        final class OnceRelease: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func run(_ block: () -> Void) {
                lock.lock()
                let go = !done
                done = true
                lock.unlock()
                if go { block() }
            }
        }
        let releaseOnce = OnceRelease()
        let finish: @Sendable () -> Void = { [weak self] in
            releaseOnce.run {
                conn.cancel()
                self?.releaseStreamViewer()
            }
        }
        // Passive receive detects client EOF/disconnect immediately even when ESP32 is offline!
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { _, _, isComp, err in
            if isComp || err != nil { finish() }
        }

        let hdr = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\nCache-Control: no-store, no-cache\r\nPragma: no-cache\r\nAccess-Control-Allow-Origin: *\r\n\r\n"
        conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
            if err != nil {
                finish()
                return
            }
            self?.pumpNextMjpegFrame(conn: conn, rawMode: rawMode, lastSentSeq: 0, isFirst: true, finish: finish)
        })
    }

    private func releaseStreamViewer() {
        lock.lock()
        activeStreamViewers = max(0, activeStreamViewers - 1)
        lock.unlock()
        scheduleStreamIdleCheck()
    }

    private func pumpNextMjpegFrame(conn: NWConnection, rawMode: Bool, lastSentSeq: UInt64, isFirst: Bool = false, finish: @escaping @Sendable () -> Void) {
        switch conn.state {
        case .cancelled, .failed:
            finish()
            return
        default:
            break
        }
        let now = Date()
        lock.lock()
        let isDemo = demoOn
        let curSeq = frameSeq
        let rawJ = latestRawJpeg
        let rendJ = latestRenderedJpeg
        let curEdit = liveEdit
        let shouldAutoHeal = espConnected && !captureInFlight && !isDemo &&
            now.timeIntervalSince(lastFrameDate) > 3.5 &&
            now.timeIntervalSince(lastStreamKickDate) > 4.0
        if shouldAutoHeal {
            lastStreamKickDate = now
        }
        lock.unlock()

        if shouldAutoHeal {
            startMjpegIntake()
        }

        var frameData: Data?
        var nextSeq = curSeq
        if curSeq > 0 && (curSeq != lastSentSeq || isFirst) {
            frameData = rawMode ? rawJ : (rendJ ?? rawJ)
        } else if isFirst, let cached = rawMode ? rawJ : (rendJ ?? rawJ) {
            frameData = cached
        } else if curSeq == 0 && isDemo {
            let demoImg = PhonePhotoVault.shared.makeDemoFrame(phase: Date().timeIntervalSinceReferenceDate * 1.4)
            let styled = rawMode ? demoImg : PhonePhotoVault.shared.renderImage(demoImg, edit: curEdit)
            frameData = styled.jpegData(compressionQuality: 0.80)
            let h = PhonePhotoVault.shared.computeHistogram(for: styled)
            lock.lock(); latestHist = h; latestRawFrame = demoImg; lock.unlock()
            nextSeq = 0
        }

        guard let jpg = frameData else {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.pumpNextMjpegFrame(conn: conn, rawMode: rawMode, lastSentSeq: lastSentSeq, isFirst: isFirst, finish: finish)
            }
            return
        }

        let prefix = isFirst ? "--frame\r\n" : "\r\n--frame\r\n"
        let partHdr = "\(prefix)Content-Type: image/jpeg\r\nContent-Length: \(jpg.count)\r\n\r\n"
        var pkt = Data(partHdr.utf8)
        pkt.append(jpg)
        let delayS = (curSeq == 0 && isDemo) ? 0.065 : 0.016
        conn.send(content: pkt, completion: .contentProcessed { [weak self] err in
            if err != nil {
                finish()
                return
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delayS) {
                self?.pumpNextMjpegFrame(conn: conn, rawMode: rawMode, lastSentSeq: nextSeq, isFirst: false, finish: finish)
            }
        })
    }

    // MARK: - Complete HTTP API & Static Asset Dispatcher
    func handle(_ req: LocalHTTPRequest) async -> LocalHTTPResponse {
        if req.method == "OPTIONS" {
            return LocalHTTPResponse.text("", status: 204)
        }
        // LAN Audio Relay routes for ESP32-S3 wireless playback (port 4020, zero ESP32 storage!)
        if req.path.hasPrefix("/esp-stream/music/") {
            let tid = String(req.path.dropFirst("/esp-stream/music/".count)).removingPercentEncoding ?? ""
            let seekS = Double(req.query["seek"] ?? "0") ?? 0.0
            if let (data, mime) = PhoneMusicVault.shared.espStreamData(tid: tid, startSeconds: seekS) {
                return .bytes(data, contentType: mime)
            }
            return .text("Track not found", status: 404)
        }
        if req.path.hasPrefix("/esp-stream/lecture/") {
            let lid = String(req.path.dropFirst("/esp-stream/lecture/".count)).removingPercentEncoding ?? ""
            if let wavURL = PhoneLectureVault.shared.fileURL(id: lid) {
                return .file(wavURL, contentType: "audio/wav")
            }
            return .text("Lecture not found", status: 404)
        }
        if req.path.hasPrefix("/esp-stream/quran/") {
            let tail = String(req.path.dropFirst("/esp-stream/quran/".count)).removingPercentEncoding ?? ""
            let parts = tail.split(separator: "/").map(String.init)
            if parts.count >= 2, let surah = Int(parts[1]) {
                let recId = parts[0]
                let seekS = Double(req.query["seek"] ?? "0") ?? 0.0
                if let localURL = QuranOfflineVault.shared.exactLocalAudioURL(surah: surah, reciter: recId),
                   let (data, mime) = PhoneMusicVault.shared.espStreamData(
                       forFileURL: localURL,
                       cacheKey: "q_\(surah)_\(recId)",
                       startSeconds: seekS
                   ) {
                    return .bytes(data, contentType: mime)
                }
            }
            return .text("Offline Quran audio not found", status: 404)
        }
        if !req.path.hasPrefix("/api/") {
            return serveStaticAsset(path: req.path)
        }

        let path = req.path
        let method = req.method
        let jsonBody = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]

        // Auth & Status
        if path == "/api/auth/session" {
            return .json(["required": false, "authenticated": true, "token": ""])
        }
        if path == "/api/status" {
            return .json(buildStatusPayload())
        }
        if path == "/api/diag" {
            if let diag = try? await api.fetchDiag() {
                return .json(diag)
            }
            lock.lock(); let es = espStatus; let conn = espConnected; lock.unlock()
            return .json([
                "connected": conn,
                "fw": (es["fw"] as? String) ?? "",
                "uptime_s": (es["uptime_s"] as? Int) ?? 0,
                "last_reset": (es["last_reset"] as? String) ?? "offline"
            ])
        }
        if path == "/api/ios/host" && method == "POST" {
            if let h = jsonBody["host"] as? String { setEspHost(h) }
            return .json(buildStatusPayload())
        }
        if path == "/api/demo" && method == "POST" {
            let on = (jsonBody["on"] as? Bool) ?? false
            lock.lock(); demoOn = on; lock.unlock()
            updateNativeDemoLoop()
            pushStatusToNativeStore()
            return .json(["demo": on])
        }
        if path == "/api/hardware/release" {
            return .json(["paused": false])
        }
        if path == "/api/hardware/command" && method == "POST" {
            if let cmd = jsonBody["cmd"] as? String {
                try? await api.sendHardwareCommand(cmd)
                let upper = cmd.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let parts = upper.split(separator: " ")
                if parts.count >= 2, let val = Int(parts[1]) {
                    lock.lock()
                    var tel = (espStatus["telemetry"] as? [String: Any]) ?? [:]
                    if parts[0] == "IR" {
                        let clamped = max(0, min(255, val))
                        espStatus["ir_pwm"] = clamped
                        tel["ir_pwm"] = clamped
                        espStatus["telemetry"] = tel
                    } else if parts[0] == "CHIME" {
                        let on = (val != 0)
                        espStatus["chime"] = on
                        tel["chime"] = on
                        espStatus["telemetry"] = tel
                    }
                    lock.unlock()
                }
            }
            return .json(["ok": true])
        }
        if path == "/api/calibrate/dark" {
            let dc: [String: Any] = ["active": false, "width": 0, "height": 0, "frames": 0, "hot_pixels": 0]
            return .json(["dark_cal": dc])
        }
        if path == "/api/histogram" {
            if let pid = req.query["photo_id"], !pid.isEmpty,
               let (jpg, _) = PhonePhotoVault.shared.fileData(id: pid, kind: "rendered"),
               let img = UIImage(data: jpg) {
                return .json(PhonePhotoVault.shared.computeHistogram(for: img))
            }
            lock.lock(); let h = latestHist; lock.unlock()
            return .json(h)
        }
        if path == "/api/hud" && method == "POST" {
            lock.lock()
            if let fp = jsonBody["focus_peaking"] as? Bool { hudFocusPeaking = fp }
            if let zb = jsonBody["zebra"] as? Bool { hudZebra = zb }
            let hudObj: [String: Any] = ["focus_peaking": hudFocusPeaking, "zebra": hudZebra]
            lock.unlock()
            return .json(["hud": hudObj])
        }
        if path == "/api/live-edit" && method == "POST" {
            lock.lock()
            for (k, v) in jsonBody { liveEdit[k] = v }
            let out = liveEdit
            lock.unlock()
            return .json(["live_edit": out])
        }

        // Capture & Photos Darkroom
        if path == "/api/capture" && method == "POST" {
            let mode = (jsonBody["mode"] as? String) ?? "photo"
            let quick = (jsonBody["quick"] as? Bool) ?? (mode == "quick" || mode == "burst")
            lock.lock()
            var edit = liveEdit
            lock.unlock()
            if let reqEdit = jsonBody["edit"] as? [String: Any] {
                for (k, v) in reqEdit { edit[k] = v }
            }
            guard let jpg = await grabCaptureJpeg(quick: quick) else {
                return .json(["detail": "Camera frame unavailable"], status: 503)
            }
            let item = PhonePhotoVault.shared.saveCapturedPhoto(
                jpegData: jpg, mode: mode, edit: edit, saveToApplePhotos: true
            )
            return .json(item)
        }
        if path == "/api/photos" && method == "GET" {
            return .json(["photos": PhonePhotoVault.shared.listPhotos()])
        }
        if path.hasPrefix("/api/photos/") {
            let tail = String(path.dropFirst("/api/photos/".count))
            let comps = tail.split(separator: "/").map(String.init)
            guard let pid = comps.first?.removingPercentEncoding else { return .json(["err": "bad_id"], status: 400) }
            if comps.count == 1 {
                if method == "GET" {
                    if let p = PhonePhotoVault.shared.getPhoto(pid) { return .json(p) }
                    return .json(["detail": "Not found"], status: 404)
                }
                if method == "DELETE" {
                    _ = PhonePhotoVault.shared.deletePhoto(id: pid)
                    return .json(["deleted": pid])
                }
            } else if comps.count == 2 {
                let sub = comps[1]
                if sub == "file" {
                    let kind = req.query["kind"] ?? "rendered"
                    // R4: Stream MP4 videos via FileHandle range reads instead of loading entire video into RAM!
                    if (kind == "live_mp4" || kind == "live"), let vURL = PhonePhotoVault.shared.videoFileURL(id: pid) {
                        return .file(vURL, contentType: "video/mp4")
                    }
                    if let (data, mime) = PhonePhotoVault.shared.fileData(id: pid, kind: kind) {
                        return .bytes(data, contentType: mime)
                    }
                    return .text("Not found", status: 404)
                }
                if sub == "previews" {
                    return .json(["previews": PhonePhotoVault.shared.filterPreviewsBase64(id: pid)])
                }
                if sub == "preview" && method == "POST" {
                    let ed = (jsonBody["edit"] as? [String: Any]) ?? PhonePhotoVault.defaultEdit
                    let rev = (jsonBody["revision"] as? Int) ?? 1
                    if let jpg = PhonePhotoVault.shared.previewPhotoJPEG(id: pid, edit: ed) {
                        return .bytes(jpg, contentType: "image/jpeg", extraHeaders: ["X-Charm-Revision": "\(rev)"])
                    }
                    return .text("Preview failed", status: 404)
                }
                if sub == "edit" && method == "POST" {
                    if let updated = PhonePhotoVault.shared.updatePhotoEdit(id: pid, edit: jsonBody) {
                        return .json(updated)
                    }
                    return .json(["detail": "Not found"], status: 404)
                }
            }
        }

        // Native H.264 MP4 Video & Timelapse
        if path == "/api/video/start" && method == "POST" {
            let fps = (jsonBody["target_fps"] as? Int) ?? 24
            lock.lock()
            let f = latestRawFrame ?? PhonePhotoVault.shared.makeDemoFrame(phase: 0)
            lock.unlock()
            let w = Int(f.size.width * f.scale)
            let h = Int(f.size.height * f.scale)
            do {
                try videoRecorder.start(width: w, height: h, fixedPlaybackFps: nil)
            } catch {
                return .json(["detail": error.localizedDescription], status: 409)
            }
            lock.lock()
            videoActive = true
            recTargetFps = fps
            recFramesCount = 0
            recStartDate = Date()
            lock.unlock()
            ensureMjpegRunning()
            return .json(["video": videoStatusJSON()])
        }
        if path == "/api/video/stop" && method == "POST" {
            lock.lock()
            videoActive = false
            let curEdit = liveEdit
            let thumb = latestRenderedJpeg ?? latestRawJpeg ?? PhonePhotoVault.shared.makeDemoFrame(phase: 0).jpegData(compressionQuality: 0.85)!
            lock.unlock()
            scheduleStreamIdleCheck()
            if let (url, frames, dur) = try? await videoRecorder.stop() {
                let realFps = ((Double(frames) / max(0.2, dur)) * 10).rounded() / 10
                let item = PhonePhotoVault.shared.saveCapturedPhoto(
                    jpegData: thumb, mode: "video", edit: curEdit, videoURL: url,
                    extraMeta: ["duration_s": (dur * 10).rounded() / 10, "frames": frames, "actual_fps": realFps],
                    saveToApplePhotos: true
                )
                try? FileManager.default.removeItem(at: url)
                return .json(["item": item, "video": videoStatusJSON()])
            }
            return .json(["detail": "No active recording"], status: 400)
        }
        if path == "/api/timelapse/start" && method == "POST" {
            let intervalS = (jsonBody["interval_s"] as? Double) ?? Double((jsonBody["interval_s"] as? Int) ?? 2)
            lock.lock()
            let f = latestRawFrame ?? PhonePhotoVault.shared.makeDemoFrame(phase: 0)
            lock.unlock()
            do {
                try videoRecorder.start(width: Int(f.size.width * f.scale), height: Int(f.size.height * f.scale), fixedPlaybackFps: 15.0)
            } catch {
                return .json(["detail": error.localizedDescription], status: 409)
            }
            lock.lock()
            timelapseActive = true
            recIntervalS = max(0.5, intervalS)
            recFramesCount = 0
            recStartDate = Date()
            lastLapseTick = .distantPast
            lock.unlock()
            ensureMjpegRunning()
            return .json(["timelapse": timelapseStatusJSON()])
        }
        if path == "/api/timelapse/stop" && method == "POST" {
            lock.lock()
            timelapseActive = false
            let curEdit = liveEdit
            let thumb = latestRenderedJpeg ?? latestRawJpeg ?? PhonePhotoVault.shared.makeDemoFrame(phase: 0).jpegData(compressionQuality: 0.85)!
            lock.unlock()
            scheduleStreamIdleCheck()
            if let (url, frames, dur) = try? await videoRecorder.stop() {
                let item = PhonePhotoVault.shared.saveCapturedPhoto(
                    jpegData: thumb, mode: "timelapse", edit: curEdit, videoURL: url,
                    extraMeta: ["duration_s": (dur * 10).rounded() / 10, "frames": frames, "actual_fps": 15.0],
                    saveToApplePhotos: true
                )
                try? FileManager.default.removeItem(at: url)
                return .json(["item": item, "timelapse": timelapseStatusJSON()])
            }
            return .json(["detail": "No active timelapse"], status: 400)
        }

        // Sentry Guard
        if path == "/api/sentry" && method == "POST" {
            lock.lock()
            if let en = jsonBody["enabled"] as? Bool {
                sentryEnabled = en
                if !en {
                    sentryConfirmStreak = 0
                    liveFaceBoxes = []
                    liveHumanBoxes = []
                }
            }
            if let cd = jsonBody["cooldown_s"] as? Int { sentryCooldownS = max(4, min(120, cd)) }
            if let sv = jsonBody["sensitivity"] as? String {
                if sentrySensitivity != sv { sentryConfirmStreak = 0 }
                sentrySensitivity = sv
            }
            if let zv = jsonBody["zone"] as? String { sentryZone = zv }
            if let cm = jsonBody["capture_mode"] as? String { sentryCapMode = cm }
            if let ch = jsonBody["chime"] as? Bool { sentryChime = ch }
            if let sb = jsonBody["show_boxes"] as? Bool { sentryShowBoxes = sb }
            if let snd = jsonBody["sound_sentry"] as? Bool { sentrySoundEnabled = snd }
            let en = sentryEnabled; let sv = sentrySensitivity; let zv = sentryZone
            let cd = sentryCooldownS; let ch = sentryChime; let sb = sentryShowBoxes
            let sndOn = sentrySoundEnabled
            let host = espHost
            if !en { lumaGate.reset(); puckGuardingMode = false }
            lock.unlock()
            if en { ensureMjpegRunning() } else { scheduleStreamIdleCheck() }
            if en || sndOn { SentryNotificationManager.shared.requestPermissionIfNeeded() }
            updateSoundSentryState(enabled: en && sndOn, host: host, cooldownS: Double(cd))
            // D4: Put ESP32 sentry into passive mode while phone streams Vision so puck never locks camera mid-stream!
            _ = try? await api.updateSentry(enabled: en, sensitivity: sv, zone: zv, cooldownS: cd, chime: ch, showBoxes: sb, mode: en ? "passive" : nil)
            WatchBridgeManager.shared.pushStateNow()
            return .json(["sentry": sentryStatusJSON()])
        }
        if path == "/api/sentry/clear" && method == "POST" {
            lock.lock(); sentryDetections = 0; sentryEvents = []; lock.unlock()
            _ = try? await api.clearSentryLog()
            return .json(["sentry": sentryStatusJSON()])
        }

        // Mic-Only Lectures (ESP32 PDM mic + iPhone fallback!)
        if path == "/api/lectures" && method == "GET" {
            return .json(["lectures": PhoneLectureVault.shared.listLectures()])
        }
        if path == "/api/lecture/start" && method == "POST" {
            let title = (jsonBody["title"] as? String) ?? "Lecture Note"
            lock.lock(); let isConn = espConnected; lock.unlock()
            if isConn, (try? await api.startLecture(title: title)) != nil {
                lock.lock(); espLectureActive = true; lock.unlock()
                return .json(["lecture": lectureStatusJSON()])
            }
            _ = PhoneLectureVault.shared.startLocalRecording(title: title)
            return .json(["lecture": lectureStatusJSON()])
        }
        if path == "/api/lecture/stop" && method == "POST" {
            lock.lock(); let useEsp = espLectureActive; espLectureActive = false; lock.unlock()
            if useEsp {
                let exactRec = try? await api.stopLecture()
                let targetRec: LectureRecord?
                if let exactRec {
                    targetRec = exactRec
                } else {
                    targetRec = (try? await api.fetchLectures())?.last
                }
                if let newest = targetRec,
                   let wav = try? await api.downloadLectureWAV(name: newest.id) {
                    let saved = PhoneLectureVault.shared.saveExternalWAV(id: newest.id, title: newest.title, wavData: wav, durationS: newest.durationS)
                    return .json(["item": saved, "lecture": lectureStatusJSON()])
                }
                return .json(["detail": "Could not download CHARM voice recording.", "lecture": lectureStatusJSON()], status: 503)
            }
            let item = PhoneLectureVault.shared.stopLocalRecording()
            return .json(["item": item, "lecture": lectureStatusJSON()])
        }
        if path.hasPrefix("/api/lectures/") {
            let tail = String(path.dropFirst("/api/lectures/".count))
            let comps = tail.split(separator: "/").map(String.init)
            guard let lid = comps.first?.removingPercentEncoding else { return .json(["err": "bad_id"], status: 400) }
            if comps.count == 1 {
                if method == "PATCH", let t = jsonBody["title"] as? String, let it = PhoneLectureVault.shared.renameLecture(id: lid, title: t) {
                    return .json(["item": it])
                }
                if method == "DELETE" {
                    _ = PhoneLectureVault.shared.deleteLecture(id: lid)
                    return .json(["deleted": lid])
                }
            } else if comps.count == 2 {
                if comps[1] == "file", let wavURL = PhoneLectureVault.shared.fileURL(id: lid) {
                    return .file(wavURL, contentType: "audio/wav")
                }
                if comps[1] == "play_speaker" {
                    let vol = (jsonBody["volume"] as? Int) ?? 80
                    let reqTarget = (jsonBody["target"] as? String) ?? "esp"
                    lock.lock()
                    let og = outdoorGuardMode
                    let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
                    lock.unlock()
                    let wantTarget = (reqTarget == "esp" && og) ? "iphone" : reqTarget
                    if wantTarget == "esp" {
                        guard isConn else {
                            return .json(["detail": "Connect to CHARM Wi-Fi to play on CHARM speaker."], status: 503)
                        }
                        guard let ip = CharmLocalHTTPServer.localWiFiIPv4() else {
                            return .json(["detail": "Could not detect iPhone Wi-Fi IP for CHARM audio bridge."], status: 503)
                        }
                        PhoneMusicVault.shared.stopAll()
                        await CharmLocalHTTPServer.shared.ensureLanAudioRelayReadyAsync()
                        let lecList = PhoneLectureVault.shared.listLectures()
                        let lecMeta = lecList.first(where: { ($0["id"] as? String) == lid })
                        let lecTitle = (lecMeta?["title"] as? String) ?? lid
                        let lecDur = (lecMeta?["duration_s"] as? Double) ?? 0.0
                        let enc = lid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? lid
                        let streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/lecture/\(enc)"
                        _ = try? await api.setVolume(vol)
                        do {
                            _ = try await api.playRadio(url: streamUrl, name: lecTitle, trackId: lid, artist: "Voice Note")
                            lock.lock()
                            espSpeakerStreaming = true
                            espLastTrackId = lid
                            espLastTitle = lecTitle
                            espLastArtist = "Voice Note"
                            espLastDurationS = lecDur
                            espPlayStartDate = Date()
                            espSeekBaseS = 0.0
                            espPausedPosS = 0.0
                            espPausedTrackId = lid
                            espPausedStreamUrl = ""
                            espPausedIsRadio = false
                            espStatus["speaker"] = ["playing": true, "track_id": lid, "title": lecTitle, "artist": "Voice Note", "elapsed_s": 0.0] as [String: Any]
                            lock.unlock()
                            PhoneMusicVault.shared.startBackgroundKeepAlive(
                                title: lecTitle, artist: "Voice Note", trackId: nil, durationS: lecDur, elapsedS: 0
                            )
                            return .json(["speaker": activeSpeakerStatusJSON()])
                        } catch {
                            return .json(["detail": "CHARM speaker failed to open stream (\(error.localizedDescription))"], status: 503)
                        }
                    }
                    lock.lock()
                    espSpeakerStreaming = false
                    espPausedTrackId = ""
                    espPausedStreamUrl = ""
                    espPausedIsRadio = false
                    lock.unlock()
                    if let url = PhoneLectureVault.shared.fileURL(id: lid) {
                        _ = PhoneMusicVault.shared.playLocalFileURL(url, title: lid, artist: "Voice Note", trackId: lid, volume: vol)
                    }
                    return .json(["speaker": activeSpeakerStatusJSON()])
                }
            }
        }

        // Music Library, Multipart Upload, Playlists, Artwork, Lyrics & Speaker
        if path == "/api/music/library" && method == "GET" {
            return .json(PhoneMusicVault.shared.libraryJSON())
        }
        if path == "/api/music/import" && method == "POST" {
            let ct = req.headers["content-type"] ?? ""
            let mp = CharmLocalHTTPServer.parseMultipart(body: req.body, contentType: ct)
            guard let fData = mp.fileData, !fData.isEmpty else {
                return .json(["detail": "Missing audio file"], status: 400)
            }
            let fn = mp.filename ?? "song.mp3"
            let nm = mp.fields["name"] ?? ""
            let art = mp.fields["artist"] ?? ""
            let isVid = mp.fields["is_video"] == "true"
            let pid = mp.fields["playlist_id"] ?? "p_default"
            let (tr, lib) = PhoneMusicVault.shared.importAudioData(
                fileData: fData, filename: fn, name: nm, artist: art, isVideo: isVid, playlistId: pid
            )
            // Keep songs on iPhone storage when ESP32 has no SD card;
            // if an SD card is detected on ESP32 (`storage_mode == "microsd"` or `"sd"`) and file is MP3, mirror automatically!
            lock.lock()
            let sm = (espStatus["storage_mode"] as? String)?.lowercased() ?? ""
            let espHasSd = espConnected && (sm == "sd" || sm == "microsd")
            lock.unlock()
            if espHasSd && fn.lowercased().hasSuffix(".mp3") {
                let espApi = api
                Task {
                    _ = try? await espApi.uploadMusicMP3(fileName: fn, mp3Data: fData)
                }
            }
            return .json(["track": tr, "library": lib, "preprocess_ms": 120, "sd_synced": espHasSd])
        }
        if path == "/api/music/playlists" && method == "POST" {
            let nm = (jsonBody["name"] as? String) ?? "Playlist"
            let (pl, lib) = PhoneMusicVault.shared.createPlaylist(name: nm)
            return .json(["playlist": pl, "library": lib])
        }
        if path.hasPrefix("/api/music/playlists/") {
            let pid = String(path.dropFirst("/api/music/playlists/".count)).removingPercentEncoding ?? ""
            if method == "PATCH" {
                let lib = PhoneMusicVault.shared.updatePlaylist(
                    pid: pid,
                    name: jsonBody["name"] as? String,
                    trackIds: jsonBody["track_ids"] as? [String],
                    active: jsonBody["active"] as? Bool
                )
                return .json(["library": lib])
            }
            if method == "DELETE" {
                return .json(["library": PhoneMusicVault.shared.deletePlaylist(pid: pid)])
            }
        }
        if path == "/api/speaker/output" && method == "POST" {
            let reqTarget = (jsonBody["target"] as? String) ?? "iphone"
            lock.lock(); let og = outdoorGuardMode; lock.unlock()
            if reqTarget == "esp" && og {
                PhoneMusicVault.shared.setOutputTarget("iphone")
                return .json([
                    "detail": "Outdoor Guard Mode keeps audio indoors on iPhone & Bluetooth speakers.",
                    "speaker": activeSpeakerStatusJSON()
                ])
            }
            PhoneMusicVault.shared.setOutputTarget(reqTarget)
            if reqTarget == "iphone" {
                lock.lock()
                espSpeakerStreaming = false
                espSeekBaseS = 0.0
                espPausedTrackId = ""
                espPausedStreamUrl = ""
                espPausedPosS = 0.0
                espPausedIsRadio = false
                lock.unlock()
                PhoneMusicVault.shared.stopBackgroundKeepAlive()
                _ = try? await api.stopRadio()
            } else {
                PhoneMusicVault.shared.stopAll()
            }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/music/play" && method == "POST" {
            let tid = (jsonBody["track_id"] as? String) ?? ""
            let vol = jsonBody["volume"] as? Int
            let seekReq = (jsonBody["seek"] as? NSNumber)?.doubleValue ?? 0.0
            let reqTarget = (jsonBody["target"] as? String) ?? PhoneMusicVault.shared.currentOutputTarget()
            lock.lock()
            let og = outdoorGuardMode
            let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
            lock.unlock()
            let target = (reqTarget == "esp" && og) ? "iphone" : reqTarget
            if target == "esp" {
                guard isConn else {
                    return .json(["detail": "Connect to CHARM Wi-Fi to play on CHARM speaker."], status: 503)
                }
                guard let ip = CharmLocalHTTPServer.localWiFiIPv4() else {
                    return .json(["detail": "Could not detect iPhone Wi-Fi IP for CHARM stream."], status: 503)
                }
                PhoneMusicVault.shared.stopAll()
                await CharmLocalHTTPServer.shared.ensureLanAudioRelayReadyAsync()
                // Pre-warm/transcode WAV off the cooperative thread pool before CHARM opens TCP so byte 0 arrives in < 5ms!
                let prepared: (Data, String)? = await Task.detached(priority: .userInitiated) {
                    PhoneMusicVault.shared.espStreamData(tid: tid)
                }.value
                guard prepared != nil else {
                    return .json(["detail": "Could not prepare audio track for CHARM speaker."], status: 503)
                }
                let meta = PhoneMusicVault.shared.trackMeta(tid: tid)
                let title = (meta?["name"] as? String) ?? tid
                let artist = (meta?["artist"] as? String) ?? "iPhone Library"
                let durS = (meta?["duration_s"] as? Double) ?? 0.0
                let clampedSeek = durS > 1.0 ? max(0.0, min(durS - 0.5, seekReq)) : max(0.0, seekReq)
                let enc = tid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tid
                let seekSuffix = clampedSeek > 0.2 ? String(format: "?seek=%.2f", clampedSeek) : ""
                let streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/music/\(enc)\(seekSuffix)"
                if let v = vol { _ = try? await api.setVolume(v) }
                do {
                    _ = try await api.playRadio(url: streamUrl, name: title, trackId: tid, artist: artist)
                    lock.lock()
                    espSpeakerStreaming = true
                    espLastTrackId = tid
                    espLastTitle = title
                    espLastArtist = artist
                    espLastDurationS = durS
                    espPlayStartDate = Date()
                    espSeekBaseS = clampedSeek
                    espPausedPosS = clampedSeek
                    espPausedTrackId = tid
                    espPausedStreamUrl = ""
                    espPausedIsRadio = false
                    espStatus["speaker"] = ["playing": true, "track_id": tid, "title": title, "artist": artist, "elapsed_s": 0.0] as [String: Any]
                    lock.unlock()
                    PhoneMusicVault.shared.startBackgroundKeepAlive(
                        title: title, artist: artist, trackId: tid, durationS: durS, elapsedS: clampedSeek
                    )
                    return .json(["speaker": activeSpeakerStatusJSON()])
                } catch {
                    return .json(["detail": "CHARM speaker failed to open stream (\(error.localizedDescription))"], status: 503)
                }
            }
            lock.lock()
            espSpeakerStreaming = false
            espSeekBaseS = 0.0
            espPausedTrackId = ""
            espPausedStreamUrl = ""
            espPausedPosS = 0.0
            espPausedIsRadio = false
            lock.unlock()
            PhoneMusicVault.shared.stopBackgroundKeepAlive()
            _ = try? await api.stopRadio()
            _ = PhoneMusicVault.shared.playLocalTrack(tid: tid, volume: vol, seek: seekReq)
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/music/sync_cover" && method == "POST" {
            let mp = CharmLocalHTTPServer.parseMultipart(body: req.body, contentType: req.headers["content-type"] ?? "")
            if let d = mp.fileData {
                let (tid, ok) = PhoneMusicVault.shared.syncCover(trackId: mp.fields["track_id"], data: d)
                return .json(["updated": ok, "track_id": tid ?? NSNull(), "has_cover": ok])
            }
            return .json(["updated": false, "track_id": NSNull(), "has_cover": false])
        }
        if path.hasPrefix("/api/music/tracks/") {
            let tail = String(path.dropFirst("/api/music/tracks/".count))
            let comps = tail.split(separator: "/").map(String.init)
            guard let tid = comps.first?.removingPercentEncoding else { return .json(["err": "bad_id"], status: 400) }
            if comps.count == 1 {
                if method == "PATCH" {
                    let (tr, lib) = PhoneMusicVault.shared.updateTrack(tid: tid, name: jsonBody["name"] as? String, artist: jsonBody["artist"] as? String)
                    return .json(["track": tr ?? [:], "library": lib])
                }
                if method == "DELETE" {
                    let lib = PhoneMusicVault.shared.deleteTrack(tid: tid)
                    return .json(["library": lib])
                }
            } else if comps.count == 2 {
                if comps[1] == "fav" {
                    let (fav, lib) = PhoneMusicVault.shared.toggleFav(tid: tid)
                    return .json(["id": tid, "fav": fav, "library": lib])
                }
                if comps[1] == "move" && method == "POST" {
                    let toPid = (jsonBody["to_playlist_id"] as? String) ?? "p_default"
                    let fromPid = jsonBody["from_playlist_id"] as? String
                    let keep = (jsonBody["keep_source"] as? Bool) ?? false
                    let lib = PhoneMusicVault.shared.moveTrack(tid: tid, toPlaylistId: toPid, fromPlaylistId: fromPid, keepSource: keep)
                    return .json(["library": lib])
                }
                if comps[1] == "cover" {
                    if method == "GET", let d = PhoneMusicVault.shared.coverData(tid: tid) {
                        return .bytes(d, contentType: "image/jpeg")
                    }
                    if method == "POST" {
                        let mp = CharmLocalHTTPServer.parseMultipart(body: req.body, contentType: req.headers["content-type"] ?? "")
                        if let d = mp.fileData {
                            let lib = PhoneMusicVault.shared.saveTrackCover(tid: tid, data: d)
                            let tracksArr = (lib["tracks"] as? [[String: Any]]) ?? []
                            let tr = tracksArr.first(where: { ($0["id"] as? String) == tid }) ?? [:]
                            return .json(["track": tr, "library": lib])
                        }
                    }
                    return .text("No cover", status: 404)
                }
                if comps[1] == "lyrics" {
                    if method == "PATCH" {
                        let off = (jsonBody["offset_s"] as? Double) ?? Double((jsonBody["offset_s"] as? Int) ?? 0)
                        return .json(PhoneMusicVault.shared.updateLyricsOffset(tid: tid, offsetS: off))
                    }
                    if method == "POST" {
                        let mp = CharmLocalHTTPServer.parseMultipart(body: req.body, contentType: req.headers["content-type"] ?? "")
                        if let d = mp.fileData, let txt = String(data: d, encoding: .utf8) {
                            return .json(PhoneMusicVault.shared.importLyricsLRC(tid: tid, text: txt))
                        }
                        return .json(["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": 0])
                    }
                    let lyr = await PhoneMusicVault.shared.fetchLyrics(tid: tid)
                    return .json(lyr)
                }
            }
        }

        // Speaker Controls
        if path == "/api/speaker/play" && method == "POST" {
            let mp = CharmLocalHTTPServer.parseMultipart(body: req.body, contentType: req.headers["content-type"] ?? "")
            let vol = Int(mp.fields["volume"] ?? "") ?? 80
            if mp.fields["demo_track"] == "true" || mp.fileData == nil {
                _ = PhoneMusicVault.shared.playDemoChime(volume: vol)
            } else if let fData = mp.fileData {
                let fn = mp.filename ?? "audio.mp3"
                let title = mp.fields["title"] ?? fn
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("charm_adhoc_\(Int(Date().timeIntervalSince1970)).\((fn as NSString).pathExtension)")
                try? fData.write(to: tmp, options: .atomic)
                _ = PhoneMusicVault.shared.playLocalFileURL(tmp, title: title, artist: "Ad-Hoc Track", trackId: nil, volume: vol)
            }
            return .json(["speaker": PhoneMusicVault.shared.speakerStatusJSON()])
        }
        if path == "/api/speaker/pause" {
            lock.lock()
            let espOn = espSpeakerStreaming
            let hasPausedEsp = !espOn && (!espPausedTrackId.isEmpty || !espPausedStreamUrl.isEmpty)
            let curPos = espSeekBaseS + max(0.0, Date().timeIntervalSince(espPlayStartDate))
            let durS = espLastDurationS
            if espOn {
                espSpeakerStreaming = false
                espPausedPosS = durS > 1.0 ? min(durS - 0.5, curPos) : curPos
                if !espLastTrackId.isEmpty { espPausedTrackId = espLastTrackId }
            }
            lock.unlock()
            if espOn {
                PhoneMusicVault.shared.pauseBackgroundKeepAlive(elapsedS: curPos)
                _ = try? await api.stopRadio()
            } else if hasPausedEsp && !((PhoneMusicVault.shared.speakerStatusJSON()["loaded"] as? Bool) ?? false) {
                _ = await resumeEspPlayback()
            } else {
                PhoneMusicVault.shared.togglePause()
            }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/stop" {
            lock.lock()
            espSpeakerStreaming = false
            espSeekBaseS = 0.0
            espPausedPosS = 0.0
            espPausedTrackId = ""
            espPausedStreamUrl = ""
            espPausedIsRadio = false
            lock.unlock()
            PhoneMusicVault.shared.stopAll()
            _ = try? await api.stopRadio()
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/seek" {
            let pos = (jsonBody["pos_s"] as? NSNumber)?.doubleValue ?? 0.0
            lock.lock()
            let espOn = espSpeakerStreaming
            let tid = espLastTrackId
            let title = espLastTitle
            let artist = espLastArtist
            let durS = espLastDurationS
            lock.unlock()
            if espOn && !tid.isEmpty, let ip = CharmLocalHTTPServer.localWiFiIPv4() {
                let clamped = durS > 0 ? max(0.0, min(durS - 0.5, pos)) : max(0.0, pos)
                let seekParam = String(format: "%.2f", clamped)
                let streamUrl: String
                if tid.hasPrefix("q_") {
                    let parts = tid.split(separator: "_").map(String.init)
                    if parts.count >= 3, let sNum = Int(parts[1]) {
                        let recId = parts[2]
                        streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/quran/\(recId)/\(sNum)?seek=\(seekParam)"
                    } else {
                        let enc = tid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tid
                        streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/music/\(enc)?seek=\(seekParam)"
                    }
                } else {
                    let enc = tid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tid
                    streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/music/\(enc)?seek=\(seekParam)"
                }
                await CharmLocalHTTPServer.shared.ensureLanAudioRelayReadyAsync()
                lock.lock()
                espSeekBaseS = clamped
                espPlayStartDate = Date()
                espStatus["speaker"] = ["playing": true, "track_id": tid, "title": title, "artist": artist, "elapsed_s": 0.0] as [String: Any]
                lock.unlock()
                _ = try? await api.playRadio(url: streamUrl, name: title, trackId: tid, artist: artist)
                PhoneMusicVault.shared.startBackgroundKeepAlive(
                    title: title, artist: artist, trackId: tid, durationS: durS, elapsedS: clamped
                )
            } else {
                PhoneMusicVault.shared.seek(to: pos)
            }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/volume" {
            if let v = jsonBody["volume"] as? Int {
                PhoneMusicVault.shared.setVolume(v)
                _ = try? await api.setVolume(v)
            }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/eq" {
            if let m = jsonBody["eq_mode"] as? String { PhoneMusicVault.shared.setEq(m) }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/hifi" {
            if let en = jsonBody["enabled"] as? Bool { PhoneMusicVault.shared.setHifi(en) }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }
        if path == "/api/speaker/sleep" {
            if let mins = jsonBody["minutes"] as? Int { PhoneMusicVault.shared.setSleepTimer(minutes: mins) }
            return .json(["speaker": activeSpeakerStatusJSON()])
        }

        // Quran Companion & 24/7 Live Radio
        if path == "/api/quran/catalog" {
            let surahs = await fetchQuranChaptersCached()
            let reciters: [[String: Any]] = [
                ["key": "alafasy", "name": "Mishary Rashid Alafasy", "short": "Alafasy", "style": "Murattal", "exact_sync": true],
                ["key": "dosari", "name": "Yasser Al-Dosari", "short": "Al-Dosari", "style": "Masjid al-Haram", "exact_sync": true],
                ["key": "basit", "name": "Abdul Basit", "short": "Abdul Basit", "style": "Murattal", "exact_sync": true],
                ["key": "maher", "name": "Maher Al-Muaiqly", "short": "Al-Muaiqly", "style": "Masjid al-Haram", "exact_sync": false],
                ["key": "sudais", "name": "Abdur-Rahman as-Sudais", "short": "Al-Sudais", "style": "Masjid al-Haram", "exact_sync": true]
            ]
            let shortcuts: [[String: Any]] = [
                ["surah": 18, "label": "Al-Kahf", "badge": "Friday Sunnah", "title": "Al-Kahf", "tag": "Friday Sunnah"],
                ["surah": 67, "label": "Al-Mulk", "badge": "Night Protection", "title": "Al-Mulk", "tag": "Night Protection"],
                ["surah": 36, "label": "Ya-Sin", "badge": "Heart of Quran", "title": "Ya-Sin", "tag": "Heart of Quran"],
                ["surah": 55, "label": "Ar-Rahman", "badge": "Mercy & Peace", "title": "Ar-Rahman", "tag": "Mercy & Peace"],
                ["surah": 1, "label": "Al-Fatihah", "badge": "Opening", "title": "Al-Fatihah", "tag": "Opening"],
                ["surah": 112, "label": "Al-Ikhlas", "badge": "Quick Sync", "title": "Al-Ikhlas", "tag": "Quick Sync"]
            ]
            return .json(["surahs": surahs, "reciters": reciters, "shortcuts": shortcuts, "habits": PhoneMusicVault.shared.habitsStatsJSON()])
        }
        if path == "/api/quran/habits" && method == "GET" {
            return .json(PhoneMusicVault.shared.habitsStatsJSON())
        }
        if path == "/api/quran/habits/log" && method == "POST" {
            let st = PhoneMusicVault.shared.logHabit(
                verses: (jsonBody["verses"] as? Int) ?? 0,
                seconds: (jsonBody["seconds"] as? Double) ?? 0,
                surah: jsonBody["surah"] as? Int,
                sessionInc: (jsonBody["session_inc"] as? Int) ?? 0
            )
            return .json(st)
        }
        if path == "/api/quran/habits/goal" && method == "PATCH" {
            let st = PhoneMusicVault.shared.updateGoal(
                dailyGoal: jsonBody["daily_goal"] as? Int,
                preferredReciter: jsonBody["preferred_reciter"] as? String
            )
            return .json(st)
        }
        if path.hasPrefix("/api/quran/surah/") {
            let tail = String(path.dropFirst("/api/quran/surah/".count))
            let firstComp = tail.split(separator: "/").first.map(String.init) ?? "1"
            let num = Int(firstComp) ?? 1
            let versesResp = await fetchSurahVersesPayload(surah: num)
            return .json(versesResp)
        }
        if path == "/api/quran/link-track" && method == "POST" {
            let tid = (jsonBody["track_id"] as? String) ?? ""
            let surah = (jsonBody["surah"] as? Int) ?? 18
            let vResp = await fetchSurahVersesPayload(surah: surah)
            let lyr = buildQuranLyricsPayload(vResp: vResp, surah: surah, reciterName: "Quran Recitation")
            PhoneMusicVault.shared.cacheLyrics(tid: tid, payload: lyr)
            return .json(["track_id": tid, "lyrics": lyr, "library": PhoneMusicVault.shared.libraryJSON()])
        }
        if path == "/api/quran/offline-status" && method == "GET" {
            let recKey = req.query["reciter"] ?? "alafasy"
            let nums = Array(QuranOfflineVault.shared.offlineSurahNumbers(reciter: recKey)).sorted()
            return .json([
                "reciter": recKey,
                "offline_surahs": nums,
                "downloaded_count": QuranOfflineVault.shared.downloadedCount(),
                "used_mb": (QuranOfflineVault.shared.offlineAudioUsedMB() * 100).rounded() / 100
            ])
        }
        if path == "/api/quran/download" && method == "POST" {
            let surah = (jsonBody["surah"] as? Int) ?? 1
            let recKey = (jsonBody["reciter"] as? String) ?? "alafasy"
            let rec = QuranReciterOption.all.first(where: { $0.id == recKey }) ?? QuranReciterOption.all[0]
            if let savedURL = await QuranOfflineVault.shared.downloadSurahAudio(surah: surah, reciter: rec) {
                let dur = QuranOfflineVault.shared.audioDurationSeconds(for: savedURL)
                return .json([
                    "ok": true,
                    "surah": surah,
                    "reciter": rec.id,
                    "duration_s": dur,
                    "offline_surahs": Array(QuranOfflineVault.shared.offlineSurahNumbers(reciter: rec.id)).sorted()
                ])
            }
            return .json([
                "ok": false,
                "detail": "Connect to Wi-Fi or cellular once to download this Surah for offline listening."
            ], status: 503)
        }
        if path == "/api/quran/delete-offline" && method == "POST" {
            if (jsonBody["all"] as? Bool) == true {
                QuranOfflineVault.shared.deleteAllDownloadedAudio()
            } else if let surah = jsonBody["surah"] as? Int {
                let recKey = (jsonBody["reciter"] as? String) ?? "alafasy"
                QuranOfflineVault.shared.deleteDownloadedAudio(surah: surah, reciter: recKey)
            }
            return .json(["ok": true, "used_mb": (QuranOfflineVault.shared.offlineAudioUsedMB() * 100).rounded() / 100])
        }
        if path == "/api/quran/import" && method == "POST" {
            let surah = max(1, min(114, (jsonBody["surah"] as? Int) ?? 1))
            let recKey = (jsonBody["reciter"] as? String) ?? "alafasy"
            let seekReq = (jsonBody["seek"] as? NSNumber)?.doubleValue ?? 0.0
            let reqRec = QuranReciterOption.all.first(where: { $0.id == recKey }) ?? QuranReciterOption.all[0]
            let vResp = await fetchSurahVersesPayload(surah: surah)
            let nameS = (vResp["name_simple"] as? String) ?? "Surah \(surah)"

            // 100% Offline-First Resolution:
            // 1) Local downloaded or bundled MP3 for chosen reciter
            // 2) If missing, download & cache permanently offline (works whenever internet is available)
            // 3) If truly offline, fall back to any saved offline reciter for this Surah (e.g. bundled Alafasy)
            var effectiveRec = reqRec
            var localURL = QuranOfflineVault.shared.exactLocalAudioURL(surah: surah, reciter: reqRec.id)
            var statusNote: String? = nil
            if localURL == nil {
                localURL = await QuranOfflineVault.shared.downloadSurahAudio(surah: surah, reciter: reqRec)
            }
            if localURL == nil, let fb = QuranOfflineVault.shared.fallbackAnyLocalAudioURL(surah: surah) {
                localURL = fb.url
                effectiveRec = fb.reciter
                statusNote = "Offline mode: playing saved \(fb.reciter.name) recitation"
            }

            let tid = "q_\(surah)_\(effectiveRec.id)"
            let title = String(format: "Surah %03d · %@", surah, nameS)
            QuranOfflineVault.shared.saveLastRead(surah: surah, reciter: effectiveRec.id)

            guard let audioURL = localURL else {
                let lyr = buildQuranLyricsPayload(vResp: vResp, surah: surah, reciterName: reqRec.name, durationS: 0.0)
                PhoneMusicVault.shared.cacheLyrics(tid: tid, payload: lyr)
                return .json([
                    "offline_missing": true,
                    "detail": "Audio for \(nameS) isn't saved offline yet. Connect to internet once and tap Download — you can still read all 114 Surahs offline right now!",
                    "lyrics": lyr,
                    "speaker": activeSpeakerStatusJSON(),
                    "habits": PhoneMusicVault.shared.habitsStatsJSON()
                ])
            }

            let durS = QuranOfflineVault.shared.audioDurationSeconds(for: audioURL)
            let lyr = buildQuranLyricsPayload(vResp: vResp, surah: surah, reciterName: effectiveRec.name, durationS: durS)
            PhoneMusicVault.shared.cacheLyrics(tid: tid, payload: lyr)

            // Route to CHARM speaker via local iPhone LAN relay (ZERO internet needed!) OR locally on iPhone / JBL Go 3
            let reqTarget = (jsonBody["target"] as? String) ?? PhoneMusicVault.shared.currentOutputTarget()
            lock.lock()
            let og = outdoorGuardMode
            let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
            lock.unlock()
            let target = (reqTarget == "esp" && og) ? "iphone" : reqTarget
            if target == "esp" && isConn, let ip = CharmLocalHTTPServer.localWiFiIPv4() {
                PhoneMusicVault.shared.stopAll()
                await CharmLocalHTTPServer.shared.ensureLanAudioRelayReadyAsync()
                let prepared: (Data, String)? = await Task.detached(priority: .userInitiated) {
                    PhoneMusicVault.shared.espStreamData(forFileURL: audioURL, cacheKey: tid)
                }.value
                if prepared != nil {
                    let clampedSeek = durS > 1.0 ? max(0.0, min(durS - 0.5, seekReq)) : max(0.0, seekReq)
                    let seekSuffix = clampedSeek > 0.2 ? String(format: "?seek=%.2f", clampedSeek) : ""
                    let streamUrl = "http://\(ip):\(CharmLocalHTTPServer.shared.lanRelayPort)/esp-stream/quran/\(effectiveRec.id)/\(surah)\(seekSuffix)"
                    if (try? await api.playRadio(url: streamUrl, name: title, trackId: tid, artist: effectiveRec.name)) != nil {
                        lock.lock()
                        espSpeakerStreaming = true
                        espLastTrackId = tid
                        espLastTitle = title
                        espLastArtist = effectiveRec.name
                        espLastDurationS = durS
                        espPlayStartDate = Date()
                        espSeekBaseS = clampedSeek
                        espPausedPosS = clampedSeek
                        espPausedTrackId = tid
                        espPausedStreamUrl = ""
                        espPausedIsRadio = false
                        lock.unlock()
                        PhoneMusicVault.shared.startBackgroundKeepAlive(
                            title: title, artist: effectiveRec.name, trackId: tid, durationS: durS, elapsedS: clampedSeek
                        )
                    } else {
                        _ = PhoneMusicVault.shared.playLocalFileURL(audioURL, title: title, artist: effectiveRec.name, trackId: tid, seek: seekReq)
                    }
                } else {
                    _ = PhoneMusicVault.shared.playLocalFileURL(audioURL, title: title, artist: effectiveRec.name, trackId: tid, seek: seekReq)
                }
            } else {
                lock.lock()
                espSpeakerStreaming = false
                espSeekBaseS = 0.0
                espPausedTrackId = ""
                espPausedStreamUrl = ""
                espPausedPosS = 0.0
                espPausedIsRadio = false
                lock.unlock()
                PhoneMusicVault.shared.stopBackgroundKeepAlive()
                if isConn { _ = try? await api.stopRadio() }
                _ = PhoneMusicVault.shared.playLocalFileURL(audioURL, title: title, artist: effectiveRec.name, trackId: tid, seek: seekReq)
            }
            let habits = PhoneMusicVault.shared.logHabit(verses: 0, seconds: 0, surah: surah, sessionInc: 1)
            let trackObj: [String: Any] = [
                "id": tid, "name": title, "artist": effectiveRec.name, "duration_s": durS, "bytes": 0,
                "fav": false, "has_cover": false, "is_video": false, "created_at": Int(Date().timeIntervalSince1970)
            ]
            var respDict: [String: Any] = [
                "track": trackObj,
                "reused": false,
                "offline": true,
                "duration_s": durS,
                "playlist_id": "p_default",
                "library": PhoneMusicVault.shared.libraryJSON(),
                "lyrics": lyr,
                "speaker": activeSpeakerStatusJSON(),
                "habits": habits
            ]
            if let note = statusNote { respDict["note"] = note }
            return .json(respDict)
        }
        if path == "/api/radio/stations" {
            if method == "GET" {
                return .json(["stations": PhoneMusicVault.shared.allRadioStations(), "speaker": PhoneMusicVault.shared.speakerStatusJSON()])
            }
            if method == "POST" {
                let (st, all) = PhoneMusicVault.shared.addCustomStation(
                    name: (jsonBody["name"] as? String) ?? "Radio",
                    url: (jsonBody["url"] as? String) ?? "",
                    category: (jsonBody["category"] as? String) ?? "custom",
                    subtitle: (jsonBody["subtitle"] as? String) ?? "Custom Stream"
                )
                return .json(["station": st, "stations": all])
            }
        }
        if path.hasPrefix("/api/radio/stations/") {
            let tail = String(path.dropFirst("/api/radio/stations/".count))
            let comps = tail.split(separator: "/").map(String.init)
            let sid = comps.first?.removingPercentEncoding ?? ""
            if comps.count == 2 && comps[1] == "fav" && method == "POST" {
                let (fav, all) = PhoneMusicVault.shared.toggleRadioFav(id: sid)
                return .json(["id": sid, "fav": fav, "stations": all])
            }
            if comps.count == 1 && method == "DELETE" {
                return .json(["stations": PhoneMusicVault.shared.deleteCustomStation(id: sid)])
            }
        }
        if path.hasPrefix("/api/radio/proxy/") {
            let sid = String(path.dropFirst("/api/radio/proxy/".count)).removingPercentEncoding ?? ""
            if let hit = PhoneMusicVault.shared.allRadioStations().first(where: { ($0["id"] as? String) == sid }),
               let url = hit["url"] as? String, !url.isEmpty {
                return LocalHTTPResponse(status: 302, contentType: "text/plain", body: Data(), extraHeaders: ["Location": url])
            }
            return .text("Station not found", status: 404)
        }
        if path == "/api/radio/play" && method == "POST" {
            var url = (jsonBody["url"] as? String) ?? ""
            var name = (jsonBody["name"] as? String) ?? "Live Radio"
            let sid = jsonBody["station_id"] as? String
            if url.isEmpty, let sid {
                if let hit = PhoneMusicVault.shared.allRadioStations().first(where: { ($0["id"] as? String) == sid }) {
                    url = (hit["url"] as? String) ?? ""
                    name = (hit["name"] as? String) ?? name
                }
            }
            let reqTarget = (jsonBody["target"] as? String) ?? PhoneMusicVault.shared.currentOutputTarget()
            lock.lock()
            let og = outdoorGuardMode
            let espSta = (espStatus["wifi_sta"] as? Bool) == true
            let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
            lock.unlock()
            let target = (reqTarget == "esp" && og) ? "iphone" : reqTarget
            if target == "esp" && espSta && isConn {
                PhoneMusicVault.shared.stopAll()
                _ = try? await api.playRadio(url: url, name: name)
                lock.lock()
                espSpeakerStreaming = true
                espLastTrackId = sid ?? ""
                espLastTitle = name
                espLastArtist = "24/7 Live Radio"
                espLastDurationS = 0.0
                espPlayStartDate = Date()
                espSeekBaseS = 0.0
                espPausedPosS = 0.0
                espPausedTrackId = sid ?? ""
                espPausedStreamUrl = url
                espPausedIsRadio = true
                lock.unlock()
                PhoneMusicVault.shared.startBackgroundKeepAlive(
                    title: name, artist: "24/7 Live Radio", trackId: nil, durationS: 0.0, elapsedS: 0.0
                )
            } else {
                lock.lock()
                espSpeakerStreaming = false
                espSeekBaseS = 0.0
                espPausedTrackId = ""
                espPausedStreamUrl = ""
                espPausedIsRadio = false
                lock.unlock()
                PhoneMusicVault.shared.stopBackgroundKeepAlive()
                if isConn { _ = try? await api.stopRadio() }
                _ = PhoneMusicVault.shared.playRemoteStream(urlStr: url, title: name, artist: "24/7 Live Radio", stationId: sid)
            }
            return .json(["station": NSNull(), "speaker": activeSpeakerStatusJSON()])
        }

        // Direct ESP32 Wi-Fi & BLE Control Center Proxies + Two-Way Live Intercom
        if path == "/api/intercom/start" && method == "POST" {
            lock.lock(); let host = espHost; let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0; lock.unlock()
            guard isConn else {
                return .json(["detail": "Connect to CHARM-MAGPUCK Wi-Fi to start Live Intercom."], status: 503)
            }
            // D9: Explicitly request microphone permission before touching AVAudioEngine!
            let micOk = await IntercomAudioEngine.shared.ensureMicPermission()
            guard micOk else {
                return .json(["detail": "Allow microphone in Settings to use Intercom."], status: 503)
            }
            // §4.4: Keep live low-FPS video behind Intercom when Wi-Fi signal is strong; pause automatically on weak RSSI!
            lock.lock()
            let curRssi = (espStatus["rssi"] as? Int) ?? 0
            let weakWifi = (curRssi != 0 && curRssi < -78)
            var pausedMjpeg: MJPEGStreamClient? = nil
            if weakWifi {
                pausedMjpeg = mjpegClient
                mjpegClient = nil
                mjpegRunning = false
            }
            let shouldResumeCam = activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive
            lock.unlock()
            pausedMjpeg?.stop()
            if !weakWifi {
                ensureMjpegRunning()
            }

            SoundSentryEngine.shared.stop()
            if let url = URL(string: "\(host)/api/intercom/start") {
                var r = URLRequest(url: url, timeoutInterval: 4.0)
                r.httpMethod = "POST"
                _ = try? await URLSession.shared.data(for: r)
            }
            SentryNotificationManager.shared.requestPermissionIfNeeded()
            // D10: Check return value of IntercomAudioEngine.start() and surface human error cleanly!
            let started = IntercomAudioEngine.shared.start(espHost: host)
            guard started else {
                if let url = URL(string: "\(host)/api/intercom/stop") {
                    var r = URLRequest(url: url, timeoutInterval: 2.5)
                    r.httpMethod = "POST"
                    _ = try? await URLSession.shared.data(for: r)
                }
                if shouldResumeCam { startMjpegIntake() }
                let msg = IntercomAudioEngine.shared.lastError ?? "Could not start live intercom audio."
                return .json(["detail": msg], status: 503)
            }
            return .json(["intercom": intercomStatusJSON()])
        }
        if path == "/api/intercom/stop" && method == "POST" {
            IntercomAudioEngine.shared.stop()
            IntercomCallManager.shared.endActiveCallIfNeeded()
            lock.lock()
            let host = espHost
            let shouldResumeCam = activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive
            lock.unlock()
            if let url = URL(string: "\(host)/api/intercom/stop") {
                var r = URLRequest(url: url, timeoutInterval: 3.0)
                r.httpMethod = "POST"
                _ = try? await URLSession.shared.data(for: r)
            }
            if shouldResumeCam {
                startMjpegIntake()
            }
            lock.lock()
            let resumeSound = sentryEnabled && sentrySoundEnabled
            let sndCd = Double(sentryCooldownS)
            lock.unlock()
            if resumeSound {
                updateSoundSentryState(enabled: true, host: host, cooldownS: sndCd)
            }
            return .json(["intercom": intercomStatusJSON()])
        }
        if path == "/api/intercom/talk" && method == "POST" {
            let talking = (jsonBody["talking"] as? Bool) ?? false
            IntercomAudioEngine.shared.setTalking(talking)
            return .json(["intercom": intercomStatusJSON()])
        }
        if path == "/api/intercom/ring" && method == "POST" {
            lock.lock()
            let host = espHost
            suppressSelfRingUntil = Date().addingTimeInterval(4.5)
            lock.unlock()
            if let url = URL(string: "\(host)/api/intercom/ring") {
                var r = URLRequest(url: url, timeoutInterval: 4.0)
                r.httpMethod = "POST"
                _ = try? await URLSession.shared.data(for: r)
            }
            return .json(["intercom": intercomStatusJSON()])
        }
        if path == "/api/intercom/config" && method == "POST" {
            lock.lock(); let host = espHost; lock.unlock()
            if let url = URL(string: "\(host)/api/intercom/config") {
                var r = URLRequest(url: url, timeoutInterval: 4.0)
                r.httpMethod = "POST"
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = req.body
                _ = try? await URLSession.shared.data(for: r)
            }
            await pollEspOnce()
            return .json(["intercom": intercomStatusJSON()])
        }

        if path == "/api/wifi/scan" {
            if let nets = try? await api.scanWifi() {
                let arr: [[String: Any]] = nets.map { ["ssid": $0.ssid, "rssi": $0.rssi, "ch": $0.ch] }
                return .json(arr)
            }
            return .json([[String: Any]]())
        }
        if path == "/api/wifi/config" && method == "POST" {
            let ssid = (jsonBody["ssid"] as? String) ?? ""
            let pass = (jsonBody["pass"] as? String) ?? ""
            if let r = try? await api.joinWifi(ssid: ssid, pass: pass) {
                return .json(["ok": r.ok, "ip": r.ip ?? "", "err": r.err ?? ""])
            }
            return .json(["ok": false, "ip": "", "err": "ESP32 unreachable"], status: 503)
        }
        if path == "/api/wifi/ap-config" && method == "POST" {
            let apSsid = (jsonBody["ap_ssid"] as? String) ?? ""
            let apPass = (jsonBody["ap_pass"] as? String) ?? ""
            if let r = try? await api.updateApConfig(apSsid: apSsid, apPass: apPass) {
                return .json(r)
            }
            return .json(["ok": false, "detail": "Puck did not respond to hotspot update."], status: 503)
        }
        if path == "/api/mqtt/config" && method == "POST" {
            let en = (jsonBody["enabled"] as? Bool) ?? false
            let host = (jsonBody["host"] as? String) ?? ""
            let port = (jsonBody["port"] as? Int) ?? 1883
            let user = (jsonBody["user"] as? String) ?? ""
            let pass = (jsonBody["pass"] as? String) ?? ""
            if let r = try? await api.updateMqttConfig(enabled: en, host: host, port: port, user: user, pass: pass) {
                return .json(r)
            }
            return .json(["ok": false, "detail": "Could not save Home Assistant settings to puck."], status: 503)
        }
        if path == "/api/ota/push" && method == "POST" {
            lock.lock()
            let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
            let shouldResumeCam = activeStreamViewers > 0 || nativeCameraActive || sentryEnabled || videoActive || timelapseActive
            lock.unlock()
            guard isConn else {
                return .json(["ok": false, "detail": "Connect to CHARM Wi-Fi first."], status: 503)
            }
            let fwURL = Bundle.main.url(forResource: "charm_magpuck_v2", withExtension: "bin")
                ?? Bundle.main.resourceURL?.appendingPathComponent("charm_magpuck_v2.bin")
            guard let fwURL, FileManager.default.fileExists(atPath: fwURL.path),
                  let binData = try? Data(contentsOf: fwURL), binData.count > 65536 else {
                return .json(["ok": false, "detail": "No CHARM update is bundled inside this app version yet."], status: 404)
            }
            lock.lock()
            let pausedMjpeg = mjpegClient
            mjpegClient = nil
            mjpegRunning = false
            lock.unlock()
            pausedMjpeg?.stop()
            PhoneMusicVault.shared.stopAll()
            IntercomAudioEngine.shared.stop()
            SoundSentryEngine.shared.stop()
            let digest = SHA256.hash(data: binData)
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            CharmDiagnostics.shared.log("OTA: pushing \(binData.count) bytes sha256=\(hex.prefix(12))")
            do {
                let res = try await api.pushOtaFirmware(binData: binData, sha256Hex: hex)
                return .json(res)
            } catch {
                CharmDiagnostics.shared.log("OTA failed: \(error.localizedDescription)")
                if shouldResumeCam { startMjpegIntake() }
                return .json(["ok": false, "detail": "Wireless update failed: \(error.localizedDescription)"], status: 503)
            }
        }
        if path == "/api/ble" && method == "POST" {
            let m = (jsonBody["mode"] as? Int) ?? 0
            let o = (jsonBody["owner"] as? String) ?? ""
            if (try? await api.setBle(mode: m, owner: o)) != nil {
                lock.lock()
                espStatus["ble_mode"] = m
                espStatus["ble_owner"] = o
                lock.unlock()
            }
            return .json(buildStatusPayload())
        }
        if path == "/api/ble/scan" {
            if let devs = try? await api.scanBle() {
                let arr: [[String: Any]] = devs.map { ["name": $0.name, "addr": $0.addr, "rssi": $0.rssi, "owner": $0.owner] }
                return .json(arr)
            }
            return .json([[String: Any]]())
        }
        if path == "/api/ble/scan-list" {
            var devs = (try? await api.scanBle()) ?? []
            if devs.isEmpty {
                // ESP32 starts async 2s BLE scan on first call — wait briefly and fetch results!
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                devs = (try? await api.scanBle()) ?? []
            }
            let arr: [[String: Any]] = devs.map { ["name": $0.name, "addr": $0.addr, "rssi": $0.rssi, "owner": $0.owner] }
            return .json(["devices": arr])
        }
        if path == "/api/outdoor-guard" && method == "POST" {
            let on = (jsonBody["enabled"] as? Bool) ?? false
            lock.lock(); outdoorGuardMode = on; lock.unlock()
            UserDefaults.standard.set(on, forKey: "charm_outdoor_guard")
            if on {
                PhoneMusicVault.shared.setOutputTarget("iphone")
                lock.lock()
                espSpeakerStreaming = false
                espPausedTrackId = ""
                espPausedStreamUrl = ""
                lock.unlock()
                _ = try? await api.stopRadio()
            }
            return .json(["ok": true, "outdoor_guard": on])
        }
        if path == "/api/guest/read" && method == "POST" {
            lock.lock(); unreadGuestCount = 0; lock.unlock()
            return .json(["ok": true])
        }
        if path == "/api/guest/clear" && method == "POST" {
            lock.lock(); guestMessages = []; unreadGuestCount = 0; lock.unlock()
            try? await api.clearGuestMessages()
            return .json(["ok": true])
        }
        if path == "/api/portal/config" && method == "POST" {
            let en = (jsonBody["captive_portal"] as? Bool) ?? true
            let pin = jsonBody["owner_pin"] as? String
            let clearTr = (jsonBody["clear_trusted"] as? Bool) ?? false
            if let r = try? await api.updatePortalConfig(captivePortal: en, ownerPin: pin, clearTrusted: clearTr) {
                lock.lock()
                espStatus["captive_portal"] = en
                lock.unlock()
                return .json(r)
            }
            return .json(["ok": false], status: 503)
        }

        return .json(["ok": true])
    }

    // MARK: - Status Builders & Static WebApp Server
    private func buildStatusPayload() -> [String: Any] {
        lock.lock()
        let conn = espConnected
        let isDemo = demoOn
        let host = espHost
        let es = espStatus
        let fps = fpsMeasured > 0.1 ? fpsMeasured : ((es["fps"] as? Double) ?? 0.0)
        let curEdit = liveEdit
        let hudF = hudFocusPeaking
        let hudZ = hudZebra
        lock.unlock()

        var tel: [String: Any] = (es["telemetry"] as? [String: Any]) ?? [
            "cam_ready": conn || isDemo,
            "sensor": (es["sensor"] as? String) ?? "OV3660",
            "fps": (fps * 10).rounded() / 10,
            "ir_pwm": (es["ir_pwm"] as? Int) ?? 0,
            "exp": (es["exp"] as? Int) ?? 2,
            "chime": (es["chime"] as? Bool) ?? true,
            "psram_free_kb": (es["psram_free_kb"] as? Int) ?? 6300,
            "spk_ready": true,
            "spk_rate": 24000,
            "preview_res": "vga",
            "hero_res": "qxga"
        ]
        // Always report the phone's honest received stream FPS so header & viewfinder match reality!
        if fps > 0.1 {
            tel["fps"] = (fps * 10).rounded() / 10
        }

        // R7: Cache disk usage totals for 30 seconds instead of re-walking 3 folders every second!
        lock.lock()
        let needStorageScan = Date().timeIntervalSince(lastStorageScanDate) >= 30.0
        var capMb = cachedCapMb
        var lecMb = cachedLecMb
        var musMb = cachedMusMb
        lock.unlock()
        if needStorageScan {
            capMb = PhonePhotoVault.shared.totalUsedMB()
            lecMb = PhoneLectureVault.shared.totalUsedMB()
            musMb = PhoneMusicVault.shared.totalUsedMB()
            lock.lock()
            cachedCapMb = capMb
            cachedLecMb = lecMb
            cachedMusMb = musMb
            lastStorageScanDate = Date()
            lock.unlock()
        }

        let hudDict: [String: Any] = ["focus_peaking": hudF, "zebra": hudZ]
        let darkCalDict: [String: Any] = ["active": false, "width": 0, "height": 0, "frames": 0, "hot_pixels": 0]
        let storageDict: [String: Any] = [
            "captures_mb": (capMb * 100).rounded() / 100,
            "lectures_mb": (lecMb * 100).rounded() / 100,
            "music_mb": (musMb * 100).rounded() / 100,
            "total_used_mb": ((capMb + lecMb + musMb) * 100).rounded() / 100,
            "disk_free_gb": 32.0,
            "disk_total_gb": 128.0
        ]
        return [
            "standalone": false,
            "ios_native": true,
            "esp_host": host,
            "connected": conn,
            "port": conn ? ((es["wifi_sta"] as? Bool) == true ? "ESP32 Wi-Fi" : "ESP32 AP") : "iPhone Studio",
            "paused": false,
            "demo": isDemo,
            "status_msg": conn ? "Connected (\(host))" : (isDemo ? "iOS Demo Stream" : "Connect to CHARM-MAGPUCK Wi-Fi"),
            "accel": "Apple Metal + Vision",
            "storage_mode": (es["storage_mode"] as? String) ?? "iphone_vault",
            "wifi_sta": (es["wifi_sta"] as? Bool) ?? false,
            "wifi_ap": (es["wifi_ap"] as? Bool) ?? false,
            "ip": (es["ip"] as? String) ?? "192.168.4.1",
            "rssi": (es["rssi"] as? Int) ?? 0,
            "fw": (es["fw"] as? String) ?? "",
            "batt_pct": es["batt_pct"] ?? NSNull(),
            "charging": (es["charging"] as? Bool) ?? false,
            "ble_mode": (es["ble_mode"] as? Int) ?? 0,
            "ble_connected": (es["ble_connected"] as? Bool) ?? false,
            "ble_owner": (es["ble_owner"] as? String) ?? "",
            "outdoor_guard": { lock.lock(); defer { lock.unlock() }; return outdoorGuardMode }(),
            "captive_portal": (es["captive_portal"] as? Bool) ?? true,
            "guest_messages": { lock.lock(); defer { lock.unlock() }; return guestMessages }(),
            "unread_guest_count": { lock.lock(); defer { lock.unlock() }; return unreadGuestCount }(),
            "telemetry": tel,
            "presets": PhonePhotoVault.presetsDict,
            "live_edit": curEdit,
            "hud": hudDict,
            "sentry": sentryStatusJSON(),
            "video": videoStatusJSON(),
            "timelapse": timelapseStatusJSON(),
            "lecture": lectureStatusJSON(),
            "intercom": intercomStatusJSON(),
            "speaker": activeSpeakerStatusJSON(),
            "dark_cal": darkCalDict,
            "storage": storageDict
        ]
    }

    private func sentryStatusJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        var zRect: [Double] = [0, 0, 1, 1]
        if sentryZone == "left" { zRect = [0, 0, 0.45, 1] }
        else if sentryZone == "center" { zRect = [0.22, 0.08, 0.56, 0.84] }
        else if sentryZone == "right" { zRect = [0.55, 0, 0.45, 1] }
        return [
            "enabled": sentryEnabled,
            "cooldown_s": sentryCooldownS,
            "sensitivity": sentrySensitivity,
            "zone": sentryZone,
            "capture_mode": sentryCapMode,
            "chime": sentryChime,
            "show_boxes": sentryShowBoxes,
            "sound_sentry": sentrySoundEnabled,
            "puck_guarding": puckGuardingMode,
            "detections": sentryDetections,
            "last_trigger_ts": Int(lastSentryTrigger.timeIntervalSince1970),
            "last_reason": (sentryEvents.first?["reason"] as? String) ?? "",
            "last_photo_id": sentryEvents.first?["photo_id"] ?? NSNull(),
            "faces": liveFaceBoxes.count + liveHumanBoxes.count,
            "motion_pct": (liveFaceBoxes.isEmpty && liveHumanBoxes.isEmpty) ? 0 : 100,
            "face_boxes": liveFaceBoxes,
            "motion_boxes": liveHumanBoxes,
            "zone_rect": zRect,
            "events": sentryEvents
        ]
    }

    private func updateSoundSentryState(enabled: Bool, host: String, cooldownS: Double) {
        if enabled && !IntercomAudioEngine.shared.isCallActive {
            SoundSentryEngine.shared.start(espHost: host, cooldownS: cooldownS) { [weak self] soundLabel, _ in
                guard let self else { return }
                Task {
                    await self.handleSoundSentryAlert(label: soundLabel)
                }
            }
        } else {
            SoundSentryEngine.shared.stop()
        }
    }

    private func handleSoundSentryAlert(label: String) async {
        lock.lock()
        let curEdit = liveEdit
        let shouldChime = sentryChime
        let isConn = espConnected
        let isDemo = demoOn
        lock.unlock()

        let snap = await grabCaptureJpeg(quick: true)
        var pid = ""
        if let jpg = snap {
            let item = PhonePhotoVault.shared.saveCapturedPhoto(
                jpegData: jpg, mode: "sentry_sound", edit: curEdit, saveToApplePhotos: true
            )
            pid = (item["id"] as? String) ?? ""
            SentryNotificationManager.shared.postIntruderAlert(reason: "Sound: \(label)", jpegData: jpg)
        }
        let ev: [String: Any] = [
            "ts": Int(Date().timeIntervalSince1970),
            "photo_id": pid,
            "reason": "Sound: \(label)",
            "faces": 0,
            "motion_pct": 100
        ]
        lock.lock()
        sentryDetections += 1
        sentryEvents.insert(ev, at: 0)
        if sentryEvents.count > 12 { sentryEvents = Array(sentryEvents.prefix(12)) }
        lock.unlock()
        if shouldChime && isConn && !isDemo {
            try? await api.sendHardwareCommand("CHIME 1")
        }
        WatchBridgeManager.shared.pushStateNow()
        pushStatusToNativeStore()
    }

    private func syncGuestMessagesFromCharm() async {
        guard let list = try? await api.fetchGuestMessages() else { return }
        var newestAlert: (String, String)? = nil
        lock.lock()
        let prevMax = lastSeenGuestId
        var nextMax = prevMax
        var addedCount = 0
        for m in list {
            if let gid = m["id"] as? Int {
                if gid > nextMax { nextMax = gid }
                if prevMax > 0 && gid > prevMax {
                    addedCount += 1
                    if newestAlert == nil {
                        newestAlert = ((m["sender"] as? String) ?? "Visitor", (m["text"] as? String) ?? "")
                    }
                }
            }
        }
        guestMessages = list
        lastSeenGuestId = nextMax
        if addedCount > 0 { unreadGuestCount += addedCount }
        let og = outdoorGuardMode
        lock.unlock()
        if let (who, msg) = newestAlert, !msg.isEmpty {
            if og { PhoneMusicVault.shared.playIndoorDoorbellChime() }
            SentryNotificationManager.shared.postGuestMessageAlert(sender: who, text: msg)
        }
        pushStatusToNativeStore()
    }

    private func activeSpeakerStatusJSON() -> [String: Any] {
        var base = PhoneMusicVault.shared.speakerStatusJSON()
        lock.lock()
        let espSpk = espStatus["speaker"] as? [String: Any]
        let sinceStart = Date().timeIntervalSince(espPlayStartDate)
        // Auto-clear espSpeakerStreaming cleanly once ESP32 confirms stream finished after startup buffer
        var finishedNow = false
        if espSpeakerStreaming && sinceStart > 3.5 {
            if let rp = espSpk?["playing"] as? Bool, !rp {
                espSpeakerStreaming = false
                espSeekBaseS = 0.0
                finishedNow = true
            } else if espLastDurationS > 1.0 && (espSeekBaseS + sinceStart) > espLastDurationS + 3.0 {
                espSpeakerStreaming = false
                espSeekBaseS = 0.0
                finishedNow = true
            }
        }
        let espOn = espSpeakerStreaming && (espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0)
        let espPaused = !espOn && (!espPausedTrackId.isEmpty || !espPausedStreamUrl.isEmpty)
        let fallbackTid = espLastTrackId
        let fallbackTitle = espLastTitle
        let fallbackArtist = espLastArtist
        let fallbackDur = espLastDurationS
        let seekBase = espSeekBaseS
        let pausedPos = espPausedPosS
        let pausedIsRadio = espPausedIsRadio
        lock.unlock()
        if finishedNow {
            PhoneMusicVault.shared.stopBackgroundKeepAlive()
        }
        if espOn {
            let remotePlaying = sinceStart < 3.5 ? true : ((espSpk?["playing"] as? Bool) ?? true)
            let remoteTid = (espSpk?["track_id"] as? String) ?? ""
            let remoteMatches = !fallbackTid.isEmpty ? (remoteTid == fallbackTid) : (sinceStart >= 3.5)
            let remoteTitle = remoteMatches ? ((espSpk?["title"] as? String) ?? "") : ""
            let remoteArtist = remoteMatches ? ((espSpk?["artist"] as? String) ?? "") : ""
            let remoteEl = remoteMatches ? ((espSpk?["elapsed_s"] as? Double) ?? 0.0) : 0.0
            let streamEl = (remoteMatches && remoteEl > 0.2) ? remoteEl : max(0.0, sinceStart)
            let smoothEl = seekBase + streamEl
            let clampedEl = fallbackDur > 0.5 ? min(fallbackDur, smoothEl) : smoothEl
            base["playing"] = remotePlaying
            base["paused"] = false
            base["loaded"] = true
            base["is_radio"] = pausedIsRadio
            let activeTid = (remoteMatches && !remoteTid.isEmpty) ? remoteTid : fallbackTid
            base["track_id"] = activeTid.isEmpty ? (NSNull() as Any) : (activeTid as Any)
            base["has_cover"] = !activeTid.isEmpty && PhoneMusicVault.shared.hasCover(trackId: activeTid)
            base["title"] = remoteTitle.isEmpty ? (fallbackTitle.isEmpty ? "CHARM Speaker" : fallbackTitle) : remoteTitle
            base["artist"] = remoteArtist.isEmpty ? (fallbackArtist.isEmpty ? "CHARM Speaker" : fallbackArtist) : remoteArtist
            base["elapsed_s"] = (clampedEl * 10.0).rounded() / 10.0
            base["duration_s"] = (fallbackDur * 10.0).rounded() / 10.0
            if let bars = espSpk?["bars"] as? [Int], bars.count == 16 {
                base["bars"] = bars
            }
            base["output_target"] = "esp"
        } else if espPaused && !((base["loaded"] as? Bool) ?? false) {
            base["playing"] = false
            base["paused"] = true
            base["loaded"] = true
            base["is_radio"] = pausedIsRadio
            base["track_id"] = fallbackTid.isEmpty ? (NSNull() as Any) : (fallbackTid as Any)
            base["has_cover"] = !fallbackTid.isEmpty && PhoneMusicVault.shared.hasCover(trackId: fallbackTid)
            base["title"] = fallbackTitle.isEmpty ? "ESP32 Speaker" : fallbackTitle
            base["artist"] = fallbackArtist.isEmpty ? "ESP32 Speaker" : fallbackArtist
            base["elapsed_s"] = (pausedPos * 10.0).rounded() / 10.0
            base["duration_s"] = (fallbackDur * 10.0).rounded() / 10.0
            base["output_target"] = "esp"
        }
        return base
    }

    /// D7: Cleanly resumes a paused ESP32 track or radio stream from its saved timestamp (used by Lock Screen & Watch).
    func resumeEspPlayback() async -> Bool {
        lock.lock()
        let tid = espPausedTrackId
        let streamUrl = espPausedStreamUrl
        let pos = espPausedPosS
        let title = espLastTitle
        let artist = espLastArtist
        let isRadio = espPausedIsRadio
        let isConn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
        lock.unlock()
        guard isConn else { return false }

        if !streamUrl.isEmpty {
            do {
                _ = try await api.playRadio(url: streamUrl, name: title.isEmpty ? "Live Stream" : title, trackId: tid, artist: artist)
                lock.lock()
                espSpeakerStreaming = true
                espPlayStartDate = Date()
                espSeekBaseS = 0.0
                lock.unlock()
                PhoneMusicVault.shared.startBackgroundKeepAlive(
                    title: title, artist: artist, trackId: isRadio ? nil : tid, durationS: 0.0, elapsedS: 0.0
                )
                pushStatusToNativeStore()
                return true
            } catch {
                return false
            }
        }
        if !tid.isEmpty {
            if tid.hasPrefix("q_") {
                let parts = tid.split(separator: "_").map(String.init)
                if parts.count >= 3, let sNum = Int(parts[1]) {
                    let resp = await invokeLocalJSON(
                        path: "/api/quran/import",
                        body: ["surah": sNum, "reciter": parts[2], "target": "esp", "seek": pos]
                    )
                    pushStatusToNativeStore()
                    return (200..<300).contains(resp.status)
                }
            }
            let resp = await invokeLocalJSON(path: "/api/music/play", body: ["track_id": tid, "target": "esp", "seek": pos])
            pushStatusToNativeStore()
            return (200..<300).contains(resp.status)
        }
        return false
    }

    private func videoStatusJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let el = (videoActive && recStartDate != nil) ? Date().timeIntervalSince(recStartDate!) : 0
        return [
            "active": videoActive, "compiling": false, "with_audio": false,
            "target_fps": recTargetFps, "quality": "balanced", "resolution": "vga",
            "frames_captured": videoActive ? recFramesCount : 0,
            "fps": el > 0.2 ? ((Double(recFramesCount) / el) * 10).rounded() / 10 : 0.0,
            "elapsed_s": (el * 10).rounded() / 10,
            "bytes": videoActive ? recFramesCount * 18000 : 0,
            "rms_pct": 0, "peak_pct": 0, "peak_db": -60, "last_photo_id": NSNull()
        ]
    }

    private func timelapseStatusJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let el = (timelapseActive && recStartDate != nil) ? Date().timeIntervalSince(recStartDate!) : 0
        return [
            "active": timelapseActive, "compiling": false, "with_audio": false,
            "interval_s": recIntervalS, "out_fps": 12,
            "frames_captured": timelapseActive ? recFramesCount : 0,
            "max_frames": 600, "elapsed_s": (el * 10).rounded() / 10, "last_photo_id": NSNull()
        ]
    }

    private func lectureStatusJSON() -> [String: Any] {
        lock.lock()
        let espRec = espLectureActive
        let esLec = espStatus["lecture"] as? [String: Any]
        lock.unlock()
        if espRec, let esLec { return esLec }
        return PhoneLectureVault.shared.localStatusJSON()
    }

    private func intercomStatusJSON() -> [String: Any] {
        let local = IntercomAudioEngine.shared.statusJSON()
        lock.lock()
        let esIc = espStatus["intercom"] as? [String: Any]
        lock.unlock()
        let localActive = (local["active"] as? Bool) ?? false
        let localTalking = (local["talking"] as? Bool) ?? false
        let localRx = (local["rx_level"] as? Int) ?? 0
        let localTx = (local["tx_level"] as? Int) ?? 0
        let soundSentryUsingMic = SoundSentryEngine.shared.isRunning
        return [
            "active": localActive || (!soundSentryUsingMic && ((esIc?["active"] as? Bool) ?? false)),
            "client_connected": localActive,
            "ringing": (esIc?["ringing"] as? Bool) ?? false,
            "ring_seq": (esIc?["ring_seq"] as? Int) ?? 0,
            "talking": localTalking,
            "rx_level": localActive ? localRx : ((esIc?["mic_level"] as? Int) ?? 0),
            "tx_level": localTx,
            "button_mode": (esIc?["button_mode"] as? Bool) ?? false,
            "stream_port": 82
        ]
    }

    private func fetchQuranChaptersCached() async -> [[String: Any]] {
        let offline = QuranOfflineVault.shared.allChaptersJSON()
        if !offline.isEmpty { return offline }
        lock.lock(); let cached = quranChaptersCache; lock.unlock()
        if let cached { return cached }
        if let list = try? await api.fetchAllSurahs(), !list.isEmpty {
            let mapped: [[String: Any]] = list.map {
                ["number": $0.number, "name_simple": $0.nameSimple, "name_arabic": $0.nameArabic,
                 "translated_name": $0.translatedName, "verses_count": $0.versesCount,
                 "revelation_place": "makkah", "bismillah_pre": $0.number != 1 && $0.number != 9]
            }
            lock.lock(); quranChaptersCache = mapped; lock.unlock()
            return mapped
        }
        return []
    }

    private func buildQuranLyricsPayload(vResp: [String: Any], surah: Int, reciterName: String, durationS: Double = 0.0) -> [String: Any] {
        let verses = (vResp["verses"] as? [[String: Any]]) ?? []
        var weights: [Double] = []
        weights.reserveCapacity(verses.count)
        for v in verses {
            let ar = (v["arabic"] as? String) ?? ""
            let chars = max(12.0, Double(ar.count))
            weights.append(chars)
        }
        let totalWeight = max(1.0, weights.reduce(0, +))
        let hasBismillahIntro = (surah != 1 && surah != 9 && durationS > 15.0)
        let introLead = hasBismillahIntro ? min(4.8, durationS * 0.08) : 0.0
        let usableDur = max(0.0, durationS - introLead)

        var lines: [[String: Any]] = []
        var t = introLead
        for (idx, v) in verses.enumerated() {
            let ar = (v["arabic"] as? String) ?? ""
            let tr = (v["translation"] as? String) ?? ""
            let vk = (v["verse_key"] as? String) ?? "\(surah):\(idx + 1)"
            lines.append(["t": (t * 10.0).rounded() / 10.0, "text": ar, "translation": tr, "verse_key": vk])
            if usableDur > 2.0 {
                t += usableDur * (weights[idx] / totalWeight)
            } else {
                let words = max(4, ar.split(separator: " ").count)
                t += max(3.5, Double(words) * 0.65)
            }
        }
        let nameSimple = (vResp["name_simple"] as? String) ?? "Surah \(surah)"
        let nameArabic = (vResp["name_arabic"] as? String) ?? ""
        return [
            "found": !lines.isEmpty,
            "synced": !lines.isEmpty,
            "exact_sync": durationS > 2.0,
            "is_quran": true,
            "surah": surah,
            "surah_name": nameSimple,
            "surah_arabic": nameArabic,
            "quran_meta": [
                "surah": surah,
                "name_simple": nameSimple,
                "name_arabic": nameArabic,
                "reciter": reciterName
            ],
            "track_name": nameSimple,
            "artist_name": reciterName,
            "lines": lines,
            "plain": "",
            "offset_s": 0.0,
            "source": "offline_uthmani"
        ]
    }

    private func fetchSurahVersesPayload(surah: Int) async -> [String: Any] {
        let offline = QuranOfflineVault.shared.surahVersesPayload(surah: surah)
        if let v = offline["verses"] as? [[String: Any]], !v.isEmpty {
            return offline
        }
        let verses = (try? await api.fetchSurahVerses(surah: surah)) ?? []
        let chapters = await fetchQuranChaptersCached()
        let meta = chapters.first(where: { ($0["number"] as? Int) == surah })
        let mappedVerses: [[String: Any]] = verses.map {
            ["number": $0.number, "verse_key": $0.verseKey, "arabic": $0.arabic, "translation": $0.translation]
        }
        return [
            "number": surah,
            "surah": surah,
            "name_simple": (meta?["name_simple"] as? String) ?? "Surah \(surah)",
            "name_arabic": (meta?["name_arabic"] as? String) ?? "",
            "translated_name": (meta?["translated_name"] as? String) ?? "",
            "verses_count": verses.count,
            "bismillah_pre": surah != 1 && surah != 9,
            "verses": mappedVerses
        ]
    }

    private func serveStaticAsset(path: String) -> LocalHTTPResponse {
        guard let webRoot = Bundle.main.resourceURL?.appendingPathComponent("WebApp", isDirectory: true) else {
            return .text("WebApp bundle missing", status: 404)
        }
        var rel = path == "/" ? "index.html" : String(path.dropFirst())
        if rel.contains("..") { rel = "index.html" }
        var fileURL = webRoot.appendingPathComponent(rel)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            fileURL = webRoot.appendingPathComponent("index.html")
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return .text("Not Found", status: 404)
        }
        let ext = fileURL.pathExtension.lowercased()
        let mime: String = {
            switch ext {
            case "html": return "text/html; charset=utf-8"
            case "js":   return "application/javascript; charset=utf-8"
            case "css":  return "text/css; charset=utf-8"
            case "svg":  return "image/svg+xml"
            case "png":  return "image/png"
            case "jpg", "jpeg": return "image/jpeg"
            case "webmanifest", "json": return "application/manifest+json"
            default:     return "application/octet-stream"
            }
        }()
        return .bytes(data, contentType: mime)
    }

    // MARK: - Apple Watch Companion State Snapshot, Live Thumbnail & Command RPC
    /// Strictly PropertyList-safe snapshot pushed over `WCSession.updateApplicationContext`.
    func watchStateSnapshot() -> [String: Any] {
        let spk = activeSpeakerStatusJSON()
        let lec = lectureStatusJSON()
        lock.lock()
        let conn = espConnected || Date().timeIntervalSince(lastEspSeenDate) < 10.0
        let isDemo = demoOn
        let preset = (liveEdit["preset"] as? String) ?? "pixel_hdr"
        let vidOn = videoActive
        let sArmed = sentryEnabled
        let sDet = sentryDetections
        let sReason = (sentryEvents.first?["reason"] as? String) ?? ""
        let tel = espStatus["telemetry"] as? [String: Any]
        let irPwm = (tel?["ir_pwm"] as? Int) ?? (espStatus["ir_pwm"] as? Int) ?? 0
        let chimeOn = (tel?["chime"] as? Bool) ?? (espStatus["chime"] as? Bool) ?? true
        let tempC = (tel?["chip_temp_c"] as? Double) ?? 0.0
        let host = espHost
        lock.unlock()

        let habits = PhoneMusicVault.shared.habitsStatsJSON()
        let qStreak = (habits["streak_days"] as? Int) ?? 0
        let qToday = habits["today"] as? [String: Any]
        let qTodayPct = (qToday?["pct"] as? Int) ?? 0

        return [
            "connected": conn,
            "demo": isDemo,
            "preset": preset,
            "video_active": vidOn,
            "lecture_recording": (lec["recording"] as? Bool) ?? false,
            "sentry_armed": sArmed,
            "sentry_detections": sDet,
            "sentry_last_reason": sReason,
            "spk_playing": (spk["playing"] as? Bool) ?? false,
            "spk_title": (spk["title"] as? String) ?? "",
            "spk_target": (spk["output_target"] as? String) ?? "iphone",
            "spk_volume": (spk["volume"] as? Int) ?? 78,
            "ir_pwm": irPwm,
            "chime": chimeOn,
            "chip_temp_c": (tempC * 10.0).rounded() / 10.0,
            "photos_count": PhonePhotoVault.shared.listPhotos().count,
            "quran_streak": qStreak,
            "quran_today_pct": qTodayPct,
            "esp_host": host,
            "ts": Int(Date().timeIntervalSince1970)
        ]
    }

    /// Downscales the latest graded viewfinder frame to ~5 KB JPEG (`<=180px`, aspect-preserving, 1x scale) for Watch preview.
    func latestWatchThumbnailJPEG() -> Data? {
        lock.lock()
        let nativeImg = latestNativeFrame
        let rawImg = latestRawFrame
        let srcData = latestRenderedJpeg ?? latestRawJpeg
        let isDemo = demoOn
        let curEdit = liveEdit
        lock.unlock()

        let srcImage: UIImage?
        if let nativeImg {
            srcImage = nativeImg
        } else if let d = srcData, let img = UIImage(data: d) {
            srcImage = img
        } else if let rawImg {
            srcImage = rawImg
        } else if isDemo {
            let demo = PhonePhotoVault.shared.makeDemoFrame(phase: Date().timeIntervalSinceReferenceDate * 1.4)
            srcImage = PhonePhotoVault.shared.renderImage(demo, edit: curEdit)
        } else {
            return nil
        }

        guard let img = srcImage, img.size.width > 1, img.size.height > 1 else { return nil }
        let maxSide: CGFloat = 180.0
        let scale = min(maxSide / img.size.width, maxSide / img.size.height)
        let targetSize = CGSize(
            width: max(1, (img.size.width * scale).rounded()),
            height: max(1, (img.size.height * scale).rounded())
        )
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: fmt)
        let small = renderer.image { _ in
            img.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return small.jpegData(compressionQuality: 0.48)
    }

    private func invokeLocalJSON(method: String = "POST", path: String, body: [String: Any] = [:]) async -> LocalHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        let req = LocalHTTPRequest(
            method: method,
            path: path,
            query: [:],
            headers: ["content-type": "application/json"],
            body: data
        )
        return await handle(req)
    }

    func handleWatchCommand(_ msg: [String: Any]) async -> [String: Any] {
        let cmd = (msg["cmd"] as? String) ?? "status"
        var ok = true
        var extraMsg = ""

        switch cmd {
        case "thumb_req":
            ensureMjpegRunning()
            scheduleStreamIdleCheck()
            var snap = watchStateSnapshot()
            if let t = latestWatchThumbnailJPEG() {
                snap["thumb"] = t
            }
            return snap

        case "snap":
            let resp = await invokeLocalJSON(path: "/api/capture", body: ["mode": "photo", "quick": true])
            ok = (200..<300).contains(resp.status)

        case "video_toggle":
            lock.lock(); let active = videoActive; lock.unlock()
            let resp = await invokeLocalJSON(path: active ? "/api/video/stop" : "/api/video/start", body: ["target_fps": 15])
            ok = (200..<300).contains(resp.status)

        case "preset_set":
            if let rawPreset = msg["preset"] as? String, !rawPreset.isEmpty {
                let aliasMap: [String: String] = [
                    "kodak_94": "gold94",
                    "ccd_2002": "ccd2002",
                    "trix_400": "leica_mono",
                    "natural": "pixel_hdr"
                ]
                let canonical = aliasMap[rawPreset] ?? rawPreset
                var patch: [String: Any] = ["preset": canonical]
                if let pDef = PhonePhotoVault.presetsDict[canonical] {
                    for k in ["exposure", "contrast", "highlights", "shadows", "warmth", "saturation", "vignette", "grain", "sharpness"] {
                        if let val = pDef[k] { patch[k] = val }
                    }
                }
                _ = await invokeLocalJSON(path: "/api/live-edit", body: patch)
                pushStatusToNativeStore()
            }

        case "sentry_toggle":
            lock.lock(); let curSentry = sentryEnabled; lock.unlock()
            let want = (msg["enabled"] as? Bool) ?? !curSentry
            _ = await invokeLocalJSON(path: "/api/sentry", body: ["enabled": want])

        case "sentry_alarm":
            try? await api.sendHardwareCommand("CHIME 1")
            _ = PhoneMusicVault.shared.playDemoChime(volume: 95)

        case "intercom_stop":
            _ = await invokeLocalJSON(path: "/api/intercom/stop")

        case "speaker_toggle":
            lock.lock()
            let espOn = espSpeakerStreaming
            let hasPausedEsp = !espOn && (!espPausedTrackId.isEmpty || !espPausedStreamUrl.isEmpty)
            lock.unlock()
            if espOn {
                _ = await invokeLocalJSON(path: "/api/speaker/pause")
            } else if hasPausedEsp && !((PhoneMusicVault.shared.speakerStatusJSON()["loaded"] as? Bool) ?? false) {
                ok = await resumeEspPlayback()
            } else {
                let spk = PhoneMusicVault.shared.speakerStatusJSON()
                let isLoaded = (spk["loaded"] as? Bool) ?? false
                if isLoaded {
                    _ = await invokeLocalJSON(path: "/api/speaker/pause")
                } else {
                    let lib = PhoneMusicVault.shared.libraryJSON()
                    if let tracks = lib["tracks"] as? [[String: Any]], let first = tracks.first, let tid = first["id"] as? String {
                        let target = PhoneMusicVault.shared.currentOutputTarget()
                        let resp = await invokeLocalJSON(path: "/api/music/play", body: ["track_id": tid, "target": target])
                        ok = (200..<300).contains(resp.status)
                    } else {
                        ok = false
                        extraMsg = "Add a song or pick Quran"
                    }
                }
            }

        case "speaker_stop":
            _ = await invokeLocalJSON(path: "/api/speaker/stop")

        case "speaker_next":
            let delta = (msg["delta"] as? Int) ?? 1
            let lib = PhoneMusicVault.shared.libraryJSON()
            let tracks = (lib["tracks"] as? [[String: Any]]) ?? []
            if !tracks.isEmpty {
                let curSpk = activeSpeakerStatusJSON()
                let curId = (curSpk["track_id"] as? String) ?? ""
                let curIdx = tracks.firstIndex(where: { ($0["id"] as? String) == curId }) ?? -1
                let nextIdx = (curIdx + delta + tracks.count) % tracks.count
                if let nextId = tracks[nextIdx]["id"] as? String {
                    let target = PhoneMusicVault.shared.currentOutputTarget()
                    let resp = await invokeLocalJSON(path: "/api/music/play", body: ["track_id": nextId, "target": target])
                    ok = (200..<300).contains(resp.status)
                }
            } else {
                ok = false
            }

        case "speaker_volume":
            if let v = msg["volume"] as? Int {
                _ = await invokeLocalJSON(path: "/api/speaker/volume", body: ["volume": max(0, min(100, v))])
            }

        case "speaker_output":
            if let t = msg["target"] as? String {
                _ = await invokeLocalJSON(path: "/api/speaker/output", body: ["target": t])
            }

        case "quick_quran":
            if let surah = msg["surah"] as? Int {
                _ = await invokeLocalJSON(path: "/api/quran/import", body: ["surah": surah, "reciter": "alafasy"])
            } else if let radio = msg["radio"] as? String, radio == "makkah" {
                _ = await invokeLocalJSON(path: "/api/radio/play", body: ["station_id": "makkah", "name": "Makkah Live"])
            }

        case "lecture_toggle":
            let lec = lectureStatusJSON()
            let rec = (lec["recording"] as? Bool) ?? false
            let resp = await invokeLocalJSON(
                path: rec ? "/api/lecture/stop" : "/api/lecture/start",
                body: rec ? [:] : ["title": "Watch Note"]
            )
            ok = (200..<300).contains(resp.status)

        case "ir_cycle":
            if let pwm = msg["pwm"] as? Int {
                try? await api.sendHardwareCommand("IR \(max(0, min(255, pwm)))")
            }

        case "chime_toggle":
            let want = (msg["enabled"] as? Bool) ?? true
            try? await api.sendHardwareCommand("CHIME \(want ? 1 : 0)")

        default:
            break
        }

        var out = watchStateSnapshot()
        out["ok"] = ok
        if !extraMsg.isEmpty { out["msg"] = extraMsg }
        return out
    }
}
