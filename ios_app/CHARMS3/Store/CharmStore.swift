import AVFoundation
import CoreGraphics
import Foundation
import Network
import Observation
import SwiftUI
import UIKit

private final class AudioPlayerFinishProxy: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    var onFinish: (@Sendable () -> Void)?
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?()
    }
}

@MainActor
@Observable
final class CharmStore {
    let api: CharmAPIClient
    private let videoRecorder = NativeVideoRecorder()
    private let faceDetector = VisionFaceDetector()
    private let audioFinishProxy = AudioPlayerFinishProxy()
    private var mjpegClient: MJPEGStreamClient?
    private var pollTask: Task<Void, Never>?
    private var darkroomTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?
    private var bonjourBrowser: NWBrowser?

    // Connection & Discovery
    var hostURL: String {
        didSet {
            UserDefaults.standard.set(hostURL, forKey: "charm_host_url")
            Task { await api.setBaseURL(hostURL) }
        }
    }
    var discoveredHosts: [String] = ["http://192.168.4.1", "http://charm.local"]
    var isConnected: Bool = false
    var status: CharmStatus?
    var toastMessage: String?
    var errorMessage: String?

    // Live Viewfinder, Apple Vision Face Boxes & Native H.264 Video Recording
    var liveFrame: UIImage?
    var streamError: String?
    var detectedFaces: [CGRect] = []
    var aiFaceBoxesOn: Bool = true
    var isCapturing: Bool = false
    var autoSaveToPhotos: Bool = true
    var isRecordingVideo: Bool = false
    var videoFramesCount: Int = 0
    var videoElapsedS: Double = 0
    private var videoStartDate: Date?
    private var lastFaceSentryTrigger: Date = .distantPast

    // Gallery & Metal GPU Darkroom
    var photos: [GalleryPhoto] = []
    var selectedPhotoName: String?
    var loadedOrigImage: UIImage?
    var renderedImage: UIImage?
    var darkroomEdit = DarkroomAdjustments()
    var isLoadingPhoto: Bool = false

    // Lectures & Offline ESP32 MP3 Library
    var lectures: [LectureRecord] = []
    var lectureTitle: String = "Lecture Note"
    var busyLecture: Bool = false
    var playingPhoneLectureId: String?
    var offlineTracks: [MusicTrackItem] = []
    var uploadingMusic: Bool = false

    // Radio & Quranly Habit
    var radioPresets: [RadioPreset] = []
    var speakerVolume: Double = 78
    var dailyGoal: Int {
        didSet { UserDefaults.standard.set(dailyGoal, forKey: "charm_q_goal") }
    }
    var todayVerses: Int {
        didSet { saveTodayVerses() }
    }
    var streakDays: Int {
        didSet { UserDefaults.standard.set(streakDays, forKey: "charm_q_streak") }
    }
    var allSurahs: [SurahInfo] = [
        .init(number: 1, nameSimple: "Al-Fatihah", nameArabic: "الفاتحة", translatedName: "The Opener", versesCount: 7),
        .init(number: 2, nameSimple: "Al-Baqarah", nameArabic: "البقرة", translatedName: "The Cow", versesCount: 286),
        .init(number: 18, nameSimple: "Al-Kahf", nameArabic: "الكهف", translatedName: "The Cave", versesCount: 110),
        .init(number: 36, nameSimple: "Ya-Sin", nameArabic: "يس", translatedName: "Ya Sin", versesCount: 83),
        .init(number: 55, nameSimple: "Ar-Rahman", nameArabic: "الرحمن", translatedName: "The Beneficent", versesCount: 78),
        .init(number: 67, nameSimple: "Al-Mulk", nameArabic: "الملك", translatedName: "The Sovereignty", versesCount: 30),
        .init(number: 112, nameSimple: "Al-Ikhlas", nameArabic: "الإخلاص", translatedName: "The Sincerity", versesCount: 4),
        .init(number: 113, nameSimple: "Al-Falaq", nameArabic: "الفلق", translatedName: "The Daybreak", versesCount: 5),
        .init(number: 114, nameSimple: "An-Nas", nameArabic: "الناس", translatedName: "Mankind", versesCount: 6)
    ]
    var selectedSurah: Int = 18
    var selectedReciter: QuranReciterOption = QuranReciterOption.all[0]
    var surahVerses: [SurahVerse] = []
    var loadingVerses: Bool = false

    // Wi-Fi & BLE Control Center
    var wifiNetworks: [WifiNetwork] = []
    var bleBeacons: [BleBeacon] = []
    var scanningWifi: Bool = false
    var scanningBle: Bool = false

    init() {
        let savedHost = UserDefaults.standard.string(forKey: "charm_host_url") ?? "http://192.168.4.1"
        self.hostURL = savedHost
        self.api = CharmAPIClient(baseURL: savedHost)
        let savedGoal = UserDefaults.standard.integer(forKey: "charm_q_goal")
        self.dailyGoal = max(1, savedGoal == 0 ? 10 : savedGoal)
        self.streakDays = UserDefaults.standard.integer(forKey: "charm_q_streak")
        let todayKey = Self.todayISO()
        let savedDay = UserDefaults.standard.string(forKey: "charm_q_day") ?? ""
        self.todayVerses = (savedDay == todayKey) ? UserDefaults.standard.integer(forKey: "charm_q_verses") : 0

        audioFinishProxy.onFinish = { [weak self] in
            Task { @MainActor [weak self] in
                self?.playingPhoneLectureId = nil
            }
        }
    }

    private static func todayISO() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func saveTodayVerses() {
        let tk = Self.todayISO()
        let prevDay = UserDefaults.standard.string(forKey: "charm_q_day") ?? ""
        if prevDay != tk && todayVerses > 0 {
            streakDays = max(1, streakDays + 1)
        } else if todayVerses > 0 && streakDays == 0 {
            streakDays = 1
        }
        UserDefaults.standard.set(tk, forKey: "charm_q_day")
        UserDefaults.standard.set(todayVerses, forKey: "charm_q_verses")
    }

    func photoThumbnailURL(name: String) -> URL? {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        return URL(string: "\(hostURL)/api/photo?name=\(enc)")
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if toastMessage == msg { toastMessage = nil }
        }
    }

    // MARK: - Lifecycle & Polling
    func start() {
        startBonjourDiscovery()
        startStatusPolling()
        startStream()
        Task {
            await refreshAll()
            if let full = try? await api.fetchAllSurahs(), full.count == 114 {
                allSurahs = full
            }
        }
    }

    func reconnect(to newHost: String) {
        hostURL = CharmAPIClient.normalizeBase(newHost)
        stopStream()
        startStream()
        Task {
            await refreshAll()
        }
    }

    private func startBonjourDiscovery() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_http._tcp", domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [String] = ["http://192.168.4.1", "http://charm.local"]
            for res in results {
                if case let .service(name, _, _, _) = res.endpoint,
                   name.lowercased().contains("charm") {
                    let h = "http://\(name).local"
                    if !found.contains(h) { found.append(h) }
                }
            }
            let snapshot = found
            Task { @MainActor [weak self] in
                self?.discoveredHosts = snapshot
            }
        }
        browser.start(queue: .global(qos: .utility))
        bonjourBrowser = browser
    }

    private func startStatusPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                await refreshStatusOnly()
                if isRecordingVideo, let sd = videoStartDate {
                    videoElapsedS = Date().timeIntervalSince(sd)
                }
                let delayMs: UInt64 =
                    (status?.lecture?.recording == true)
                        ? 350
                        : (status?.speaker?.playing == true || status?.sentry?.enabled == true ? 650 : 1800)
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
        }
    }

    func refreshStatusOnly() async {
        do {
            let st = try await api.fetchStatus()
            status = st
            isConnected = true
            if let v = st.speaker?.volume ?? st.volume {
                speakerVolume = Double(v)
            }
        } catch {
            isConnected = false
        }
    }

    func refreshAll() async {
        await refreshStatusOnly()
        await refreshGallery()
        await refreshLectures()
        await refreshOfflineMusic()
        await refreshRadioPresets()
    }

    // MARK: - Native MJPEG Stream, Apple Vision Face Tracking & H.264 MP4 Recording
    func startStream() {
        stopStream()
        let client = MJPEGStreamClient(
            onFrame: { [weak self] img, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.liveFrame = img
                    if self.isRecordingVideo {
                        let c = await self.videoRecorder.append(image: img)
                        self.videoFramesCount = c
                        if let sd = self.videoStartDate {
                            self.videoElapsedS = Date().timeIntervalSince(sd)
                        }
                    }
                    let sentryOn = self.status?.sentry?.enabled == true
                    if sentryOn || self.aiFaceBoxesOn {
                        await self.runVisionFaceCheck(on: img, sentryArmed: sentryOn)
                    } else if !self.detectedFaces.isEmpty {
                        self.detectedFaces = []
                    }
                }
            },
            onError: { [weak self] err in
                Task { @MainActor [weak self] in
                    self?.streamError = err
                }
            }
        )
        mjpegClient = client
        Task {
            if let url = await api.streamURL() {
                client.start(url: url)
            }
        }
    }

    func stopStream() {
        mjpegClient?.stop()
        mjpegClient = nil
    }

    private func runVisionFaceCheck(on image: UIImage, sentryArmed: Bool) async {
        guard let faces = await faceDetector.detectFaces(in: image) else { return }
        detectedFaces = faces

        guard sentryArmed, !faces.isEmpty, !isCapturing else { return }
        let zone = status?.sentry?.zone ?? "full"
        let cooldown = Double(max(4, status?.sentry?.cooldownS ?? 12))
        let matched = faces.contains { VisionFaceDetector.boxMatchesZone($0, zone: zone) }
        guard matched, Date().timeIntervalSince(lastFaceSentryTrigger) >= cooldown else { return }

        lastFaceSentryTrigger = Date()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        showToast("Sentry detected face — snapping 3.15 MP!")
        await captureHero()
    }

    func toggleVideoRecording() async {
        if isRecordingVideo {
            isRecordingVideo = false
            do {
                let (url, frames, dur) = try await videoRecorder.stop()
                try await DarkroomProcessor.saveVideoToLibrary(fileURL: url)
                try? FileManager.default.removeItem(at: url)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast(String(format: "Saved %.1fs MP4 (%d frames) to iPhone Photos!", dur, frames))
            } catch {
                errorMessage = error.localizedDescription
            }
            videoStartDate = nil
            videoFramesCount = 0
            videoElapsedS = 0
        } else {
            guard let frame = liveFrame else {
                errorMessage = "Wait for live viewfinder before recording video."
                return
            }
            do {
                let w = Int(frame.size.width * frame.scale)
                let h = Int(frame.size.height * frame.scale)
                try await videoRecorder.start(width: w, height: h)
                videoStartDate = Date()
                videoFramesCount = 0
                videoElapsedS = 0
                isRecordingVideo = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showToast("Recording H.264 MP4 straight to iPhone…")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Camera Capture & Controls
    func captureHero() async {
        guard !isCapturing else { return }
        isCapturing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        defer { isCapturing = false }
        do {
            let (jpegData, savedName) = try await api.capturePhoto(saveToFlash: true)
            if autoSaveToPhotos, let ui = UIImage(data: jpegData) {
                try? await DarkroomProcessor.savePhotoToLibrary(ui)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Captured 3.15 MP \(savedName ?? "photo")\(autoSaveToPhotos ? " · Saved to Photos" : "")!")
            await refreshGallery()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setCamera(ir: Int? = nil, exp: Int? = nil, hmirror: Bool = false, vflip: Bool = false) async {
        let patch = CameraPatch(
            ir: ir,
            exp: exp,
            hmirror: hmirror ? 1 : nil,
            vflip: vflip ? 1 : nil
        )
        do {
            status = try await api.updateCamera(patch)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateSentry(
        enabled: Bool? = nil,
        sensitivity: String? = nil,
        zone: String? = nil,
        cooldownS: Int? = nil,
        chime: Bool? = nil,
        showBoxes: Bool? = nil
    ) async {
        let cur = status?.sentry
        do {
            status = try await api.updateSentry(
                enabled: enabled ?? (cur?.enabled ?? false),
                sensitivity: sensitivity ?? (cur?.sensitivity ?? "balanced"),
                zone: zone ?? (cur?.zone ?? "full"),
                cooldownS: cooldownS ?? (cur?.cooldownS ?? 12),
                chime: chime ?? (cur?.chime ?? true),
                showBoxes: showBoxes ?? (cur?.showBoxes ?? true)
            )
            if let sb = showBoxes { aiFaceBoxesOn = sb }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearSentryLog() async {
        do {
            status = try await api.clearSentryLog()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Gallery & Off-Main-Thread Metal GPU Darkroom
    func refreshGallery() async {
        do {
            let list = try await api.fetchGallery()
            photos = list.reversed()
            if selectedPhotoName == nil, let first = photos.first {
                await selectPhoto(first.name)
            }
        } catch {
            // Keep existing gallery if offline
        }
    }

    func selectPhoto(_ name: String) async {
        selectedPhotoName = name
        isLoadingPhoto = true
        defer { isLoadingPhoto = false }
        do {
            let data = try await api.downloadPhoto(name: name)
            if let img = UIImage(data: data) {
                loadedOrigImage = img
                reapplyDarkroom()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reapplyDarkroom() {
        guard let orig = loadedOrigImage else { return }
        let edit = darkroomEdit
        darkroomTask?.cancel()
        darkroomTask = Task {
            let out = await Task.detached(priority: .userInitiated) {
                DarkroomProcessor.shared.render(image: orig, adjustments: edit)
            }.value
            if !Task.isCancelled {
                self.renderedImage = out
            }
        }
    }

    func saveCurrentDarkroomToPhotos() async {
        guard let img = renderedImage ?? loadedOrigImage else { return }
        do {
            try await DarkroomProcessor.savePhotoToLibrary(img)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Saved edited 3.15 MP photo to Apple Photos!")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deletePhoto(_ name: String) async {
        do {
            try await api.deletePhoto(name: name)
            photos.removeAll { $0.name == name }
            if selectedPhotoName == name {
                selectedPhotoName = nil
                loadedOrigImage = nil
                renderedImage = nil
                if let next = photos.first {
                    await selectPhoto(next.name)
                }
            }
            showToast("Deleted \(name)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - ESP32 Mic-Only Lecture WAV Recorder
    func refreshLectures() async {
        do {
            lectures = try await api.fetchLectures().reversed()
        } catch {
            // Ignore when disconnected
        }
    }

    func toggleLectureRecording() async {
        guard !busyLecture else { return }
        busyLecture = true
        defer { busyLecture = false }
        do {
            if status?.lecture?.recording == true {
                try await api.stopLecture()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast("Saved 16kHz Voice AGC WAV to ESP32 Flash!")
                await refreshLectures()
                await refreshStatusOnly()
            } else {
                try await api.startLecture(title: lectureTitle)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showToast("Recording Mic-Only Lecture (+36dB AGC)…")
                await refreshStatusOnly()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func playLectureOnPhone(_ lec: LectureRecord) async {
        if playingPhoneLectureId == lec.id {
            audioPlayer?.stop()
            playingPhoneLectureId = nil
            return
        }
        do {
            let wav = try await api.downloadLectureWAV(name: lec.id)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: wav)
            p.delegate = audioFinishProxy
            p.prepareToPlay()
            p.play()
            audioPlayer = p
            playingPhoneLectureId = lec.id
            showToast("Playing \(lec.title) on iPhone")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func playLectureOnESP(_ lec: LectureRecord) async {
        do {
            status = try await api.playLectureOnESP(name: lec.id, volume: Int(speakerVolume))
            showToast("Playing \(lec.title) on ESP32 Speaker")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteLecture(_ lec: LectureRecord) async {
        do {
            try await api.deleteLecture(name: lec.id)
            lectures.removeAll { $0.id == lec.id }
            showToast("Deleted \(lec.title)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Offline ESP32 MP3 Upload & Playback
    func refreshOfflineMusic() async {
        do {
            offlineTracks = try await api.fetchMusicLibrary()
        } catch {
            // Keep existing list
        }
    }

    func uploadMusicFile(from url: URL) async {
        guard !uploadingMusic else { return }
        uploadingMusic = true
        defer { uploadingMusic = false }
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            offlineTracks = try await api.uploadMusicMP3(fileName: url.lastPathComponent, mp3Data: data)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Uploaded \(url.lastPathComponent) straight to ESP32!")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func playOfflineTrack(_ tr: MusicTrackItem) async {
        do {
            status = try await api.playOfflineTrack(id: tr.id, volume: Int(speakerVolume))
            showToast("Playing \(tr.name) offline on ESP32 Speaker")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteOfflineTrack(_ tr: MusicTrackItem) async {
        do {
            offlineTracks = try await api.deleteOfflineTrack(id: tr.id)
            showToast("Deleted \(tr.name)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Radio & Quran Companion
    func refreshRadioPresets() async {
        do {
            radioPresets = try await api.fetchRadioPresets()
        } catch {
            // Keep cached presets
        }
    }

    func playRadioStation(_ station: RadioPreset) async {
        do {
            status = try await api.playRadio(url: station.url, name: station.name)
            showToast("Streaming \(station.name) on ESP32 Speaker")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stopSpeaker() async {
        do {
            status = try await api.stopRadio()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setSpeakerVolume(_ vol: Int) async {
        do {
            status = try await api.setVolume(vol)
        } catch {
            // Ignore rapid slider errors
        }
    }

    func loadSurah(_ num: Int) async {
        selectedSurah = num
        loadingVerses = true
        defer { loadingVerses = false }
        do {
            surahVerses = try await api.fetchSurahVerses(surah: num)
        } catch {
            surahVerses = []
        }
    }

    func playSelectedSurahOnESP(surah: Int, name: String) async {
        let url = selectedReciter.mp3URL(surah: surah)
        let title = String(format: "Surah %03d · %@", surah, name)
        do {
            status = try await api.playRadio(
                url: url,
                name: title,
                trackId: "q_\(surah)_\(selectedReciter.id)",
                artist: selectedReciter.name
            )
            todayVerses += 5
            showToast("Reciting \(name) (\(selectedReciter.name)) on ESP32")
        } catch {
            errorMessage = "Connect ESP32 to Wi-Fi/Hotspot in Control Center to stream Surah audio."
        }
    }

    // MARK: - Wi-Fi & BLE Control Center
    func scanWifi() async {
        scanningWifi = true
        defer { scanningWifi = false }
        do {
            wifiNetworks = try await api.scanWifi()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func joinWifi(ssid: String, pass: String) async -> String {
        do {
            let res = try await api.joinWifi(ssid: ssid, pass: pass)
            if res.ok, let ip = res.ip {
                showToast("Joined Wi-Fi! Open http://\(ip) or charm.local")
                return "Connected! IP: \(ip) (or http://charm.local)"
            }
            return res.err ?? "Could not join Wi-Fi — check password"
        } catch {
            return error.localizedDescription
        }
    }

    func setBle(mode: Int, owner: String) async {
        do {
            status = try await api.setBle(mode: mode, owner: owner)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scanBle() async {
        scanningBle = true
        defer { scanningBle = false }
        do {
            bleBeacons = try await api.scanBle()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
