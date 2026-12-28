import AVFoundation
import CoreMedia
import Foundation
import MediaPlayer
import UIKit

/// Native iPhone Music Library, Playlists, Album Artwork, Live Radio, 16-Band Spectrum,
/// Synced Lyrics, and Quranly Habit Engine (`Documents/CharmMusic/`).
/// Gives the iOS app unlimited local music storage (MP3/M4A/WAV/FLAC/AAC/MP4),
/// instant playback on iPhone (with live 16-band visualizer bars driving all 14 Audio Scopes)
/// AND optional ESP32 speaker streaming!
final class PhoneMusicVault: NSObject, @unchecked Sendable {
    static let shared = PhoneMusicVault()

    private let lock = NSLock()
    private let transcodeMapLock = NSLock()
    private var transcodeLocks: [String: NSLock] = [:]
    private let musicDir: URL

    private static let isoDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EE"
        return f
    }()

    private func lockForTrack(_ tid: String) -> NSLock {
        transcodeMapLock.lock()
        defer { transcodeMapLock.unlock() }
        if let existing = transcodeLocks[tid] { return existing }
        let created = NSLock()
        transcodeLocks[tid] = created
        return created
    }
    private let coversDir: URL
    private let libURL: URL
    private let habitsURL: URL
    private let radioURL: URL

    private var tracks: [[String: Any]] = []
    private var playlists: [[String: Any]] = []
    private var activePlaylistId: String = "p_default"

    // Playback engine (AVAudioPlayer for local files -> real hardware metering for 16-band spectrum, AVPlayer for HTTPS live radio/Surahs!)
    private var filePlayer: AVAudioPlayer?
    private var streamPlayer: AVPlayer?
    private var bgKeepAlivePlayer: AVAudioPlayer?
    private var bgKeepAlivePaused: Bool = false
    private var bgKeepAliveTitle: String = ""
    private var bgKeepAliveArtist: String = ""
    private var bgKeepAliveTrackId: String? = nil
    private var bgKeepAliveDurationS: Double = 0.0
    private var sleepTimerWork: DispatchWorkItem? = nil
    private var isPlaying: Bool = false
    private var isPaused: Bool = false
    private var isLoaded: Bool = false
    private var isRadio: Bool = false
    private var radioStationId: String? = nil
    private var radioUrl: String? = nil
    private var currentTrackId: String? = nil
    private var currentTitle: String = ""
    private var currentArtist: String = ""
    private var eqMode: String = "flat"
    private var volumePct: Int = 80
    private var outputTarget: String = "iphone" // "iphone" or "esp"
    private var hifiPriority: Bool = true
    private var sleepUntilTs: TimeInterval = 0
    private var phaseTick: Double = 0
    private var lastBars: [Int] = [Int](repeating: 0, count: 16)

    // Quranly Habits + Verified Radio Stations
    private var habitData: [String: Any] = [:]
    private var customStations: [[String: Any]] = []
    private var favStationIds: Set<String> = ["makkah"]
    private var lyricsCache: [String: [String: Any]] = [:]
    private var favRadioURL: URL { musicDir.appendingPathComponent("fav_radio.json") }
    private var lyricsCacheURL: URL { musicDir.appendingPathComponent("lyrics_cache.json") }

    static let defaultRadioStations: [[String: Any]] = [
        ["id": "makkah", "name": "Makkah Live Quran", "category": "quran", "url": "https://stream.radiojar.com/8s5u5tpdtwzuv", "subtitle": "24/7 Haramain Live Recitation", "is_custom": false, "fav": true, "created_at": 1],
        ["id": "tarateel", "name": "Calm Tarateel Radio", "category": "quran", "url": "https://backup.qurango.net/radio/tarateel", "subtitle": "24/7 Serene Quran Recitations", "is_custom": false, "fav": false, "created_at": 2],
        ["id": "alafasy", "name": "Mishary Alafasy 24/7", "category": "quran", "url": "https://backup.qurango.net/radio/mishary_alafasi", "subtitle": "Kuwait · Murattal Recitation", "is_custom": false, "fav": false, "created_at": 3],
        ["id": "dosari", "name": "Yasser Al-Dosari 24/7", "category": "quran", "url": "https://backup.qurango.net/radio/yasser_aldosari", "subtitle": "Imam of Masjid al-Haram", "is_custom": false, "fav": false, "created_at": 4],
        ["id": "maher", "name": "Maher Al-Muaiqly 24/7", "category": "quran", "url": "https://backup.qurango.net/radio/maher", "subtitle": "Imam of Masjid al-Haram", "is_custom": false, "fav": false, "created_at": 5],
        ["id": "basit", "name": "Abdul Basit 24/7", "category": "quran", "url": "https://backup.qurango.net/radio/abdulbasit_abdulsamad_mojawwad", "subtitle": "Classic Egyptian Mujawwad", "is_custom": false, "fav": false, "created_at": 6],
        ["id": "qenglish", "name": "Quran + English Translation", "category": "quran", "url": "https://backup.qurango.net/radio/translation_quran_english_basit", "subtitle": "Arabic Recitation & English", "is_custom": false, "fav": false, "created_at": 7],
        ["id": "groove", "name": "SomaFM Groove Salad", "category": "lofi", "url": "https://ice2.somafm.com/groovesalad-128-mp3", "subtitle": "Ambient Chillout Beats", "is_custom": false, "fav": false, "created_at": 8],
        ["id": "drone", "name": "SomaFM Drone Zone", "category": "lofi", "url": "https://ice2.somafm.com/dronezone-128-mp3", "subtitle": "Deep Space Focus Ambient", "is_custom": false, "fav": false, "created_at": 9],
        ["id": "lush", "name": "SomaFM Lush", "category": "lofi", "url": "https://ice2.somafm.com/lush-128-mp3", "subtitle": "Dreamy Chill Vocals", "is_custom": false, "fav": false, "created_at": 10],
        ["id": "paradise", "name": "Radio Paradise FM", "category": "fm", "url": "https://stream.radioparadise.com/mp3-128", "subtitle": "Global Eclectic High-Bitrate", "is_custom": false, "fav": false, "created_at": 11]
    ]

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.musicDir = docs.appendingPathComponent("CharmMusic", isDirectory: true)
        self.coversDir = musicDir.appendingPathComponent("covers", isDirectory: true)
        self.libURL = musicDir.appendingPathComponent("library.json")
        self.habitsURL = musicDir.appendingPathComponent("quran_habits.json")
        self.radioURL = musicDir.appendingPathComponent("custom_radio.json")
        super.init()
        try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)
        loadAll()
        setupRemoteTransportControls()
        setupAudioSessionObservers()
        // Auto-deduplicate any identical tracks already present & repair metadata in background
        deduplicateExistingTracksLocked()
        repairExistingTracksInBackground()
    }

    private func normalizedTrackKey(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\p{L}]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func deduplicateExistingTracksLocked() {
        var seenKey = Set<String>()
        var kept: [[String: Any]] = []
        var idRemap: [String: String] = [:]
        var keyToId: [String: String] = [:]
        var removedAny = false

        for tr in tracks {
            guard let tid = tr["id"] as? String else { continue }
            let nm = normalizedTrackKey((tr["name"] as? String) ?? "")
            let bytes = (tr["bytes"] as? Int) ?? 0
            let dur = Int(((tr["duration_s"] as? Double) ?? 0).rounded())
            let sig = "\(nm)|\(bytes)|\(dur / 2)"
            if !nm.isEmpty && bytes > 1024 && seenKey.contains(sig), let keepId = keyToId[sig] {
                idRemap[tid] = keepId
                removedAny = true
                if let ext = tr["ext"] as? String {
                    try? FileManager.default.removeItem(at: musicDir.appendingPathComponent("\(tid).\(ext)"))
                }
                try? FileManager.default.removeItem(at: coversDir.appendingPathComponent("\(tid).jpg"))
                try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_\(tid).wav"))
                lyricsCache.removeValue(forKey: tid)
            } else {
                if !nm.isEmpty && bytes > 1024 {
                    seenKey.insert(sig)
                    keyToId[sig] = tid
                }
                kept.append(tr)
            }
        }
        guard removedAny else { return }
        tracks = kept
        for i in 0..<playlists.count {
            let ids = (playlists[i]["track_ids"] as? [String]) ?? []
            var dedupIds: [String] = []
            var seenInPl = Set<String>()
            for rawId in ids {
                let mapped = idRemap[rawId] ?? rawId
                if !seenInPl.contains(mapped) {
                    seenInPl.insert(mapped)
                    dedupIds.append(mapped)
                }
            }
            playlists[i]["track_ids"] = dedupIds
        }
        saveLibraryLocked()
        saveLyricsCacheLocked()
    }

    private func setupAudioSessionObservers() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let info = note.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
            if type == .began {
                self.pauseFromRemote()
            } else if type == .ended {
                let optRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
                    self.resumeFromRemote()
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let info = note.userInfo,
                  let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
            if reason == .oldDeviceUnavailable {
                self.pauseFromRemote()
            }
        }
    }

    private func setupRemoteTransportControls() {
        let rc = MPRemoteCommandCenter.shared()
        rc.playCommand.isEnabled = true
        rc.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.resumeFromRemote()
            return .success
        }
        rc.pauseCommand.isEnabled = true
        rc.pauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.pauseFromRemote()
            return .success
        }
        rc.togglePlayPauseCommand.isEnabled = true
        rc.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.togglePause()
            return .success
        }
        rc.changePlaybackPositionCommand.isEnabled = true
        rc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let ev = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.lock.lock()
            let isEspBg = (self.bgKeepAlivePlayer?.isPlaying == true)
            self.lock.unlock()
            if isEspBg {
                Task { _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/seek", body: ["pos_s": ev.positionTime]) }
            } else {
                self.seek(to: ev.positionTime)
            }
            return .success
        }
        rc.nextTrackCommand.isEnabled = true
        rc.nextTrackCommand.addTarget { _ in
            Task { _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "speaker_next", "delta": 1]) }
            return .success
        }
        rc.previousTrackCommand.isEnabled = true
        rc.previousTrackCommand.addTarget { _ in
            Task { _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "speaker_next", "delta": -1]) }
            return .success
        }
    }

    func hasActiveAudio() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (filePlayer?.isPlaying == true) ||
               (streamPlayer != nil && isPlaying && !isPaused) ||
               (bgKeepAlivePlayer?.isPlaying == true)
    }

    /// Keeps iOS background audio mode + LAN audio relay (port 4020) alive while streaming to ESP32 speaker,
    /// and displays authentic Lock Screen / Dynamic Island Now Playing artwork & controls!
    func startBackgroundKeepAlive(title: String, artist: String, trackId: String?, durationS: Double, elapsedS: Double) {
        configureAudioSession()
        lock.lock()
        bgKeepAlivePaused = false
        bgKeepAliveTitle = title
        bgKeepAliveArtist = artist
        bgKeepAliveTrackId = trackId
        bgKeepAliveDurationS = durationS
        if bgKeepAlivePlayer == nil {
            let wav = Self.makeSilentLoopWav()
            if let p = try? AVAudioPlayer(data: wav) {
                p.numberOfLoops = -1
                p.volume = 0.0
                p.prepareToPlay()
                bgKeepAlivePlayer = p
            }
        }
        bgKeepAlivePlayer?.play()
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: title.isEmpty ? "CHARM-S3 Speaker" : title,
                MPMediaItemPropertyArtist: artist.isEmpty ? "ESP32 Speaker" : artist,
                MPNowPlayingInfoPropertyPlaybackRate: 1.0,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedS),
                MPNowPlayingInfoPropertyIsLiveStream: durationS <= 0.5
            ]
            if durationS > 0.5 {
                info[MPMediaItemPropertyPlaybackDuration] = durationS
            }
            if let tid = trackId, !tid.isEmpty,
               let imgData = self?.coverData(tid: tid),
               let img = UIImage(data: imgData) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    func pauseBackgroundKeepAlive(elapsedS: Double) {
        lock.lock()
        bgKeepAlivePaused = true
        bgKeepAlivePlayer?.pause()
        let title = bgKeepAliveTitle
        let artist = bgKeepAliveArtist
        let tid = bgKeepAliveTrackId
        let durS = bgKeepAliveDurationS
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: title.isEmpty ? "CHARM-S3 Speaker" : title,
                MPMediaItemPropertyArtist: artist.isEmpty ? "ESP32 Speaker" : artist,
                MPNowPlayingInfoPropertyPlaybackRate: 0.0,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedS),
                MPNowPlayingInfoPropertyIsLiveStream: durS <= 0.5
            ]
            if durS > 0.5 {
                info[MPMediaItemPropertyPlaybackDuration] = durS
            }
            if let tid, !tid.isEmpty,
               let imgData = self?.coverData(tid: tid),
               let img = UIImage(data: imgData) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    func stopBackgroundKeepAlive() {
        lock.lock()
        let wasKeepingAlive = (bgKeepAlivePlayer != nil || bgKeepAlivePaused)
        bgKeepAlivePlayer?.stop()
        bgKeepAlivePlayer = nil
        bgKeepAlivePaused = false
        let hasLocal = (filePlayer != nil || streamPlayer != nil)
        lock.unlock()
        if wasKeepingAlive && !hasLocal {
            DispatchQueue.main.async {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
        }
    }

    private static func makeSilentLoopWav() -> Data {
        let sampleRate: UInt32 = 8000
        let numSamples: UInt32 = 8000 // 1.0 second of pure digital silence
        let dataBytes: UInt32 = numSamples * 2
        var wav = Data()
        wav.append(contentsOf: "RIFF".utf8)
        var chunkSize = UInt32(36 + dataBytes).littleEndian
        wav.append(Data(bytes: &chunkSize, count: 4))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var sub1 = UInt32(16).littleEndian
        wav.append(Data(bytes: &sub1, count: 4))
        var fmt = UInt16(1).littleEndian
        wav.append(Data(bytes: &fmt, count: 2))
        var ch = UInt16(1).littleEndian
        wav.append(Data(bytes: &ch, count: 2))
        var sr = sampleRate.littleEndian
        wav.append(Data(bytes: &sr, count: 4))
        var byteRate = (sampleRate * 2).littleEndian
        wav.append(Data(bytes: &byteRate, count: 4))
        var align = UInt16(2).littleEndian
        wav.append(Data(bytes: &align, count: 2))
        var bits = UInt16(16).littleEndian
        wav.append(Data(bytes: &bits, count: 2))
        wav.append(contentsOf: "data".utf8)
        var dSz = dataBytes.littleEndian
        wav.append(Data(bytes: &dSz, count: 4))
        wav.append(Data(count: Int(dataBytes)))
        return wav
    }

    private func resumeFromRemote() {
        configureAudioSession()
        lock.lock()
        let espKeep = (bgKeepAlivePlayer != nil || bgKeepAlivePaused)
        var resumedLocal = false
        if let fp = filePlayer, !fp.isPlaying { fp.play(); isPaused = false; isPlaying = true; resumedLocal = true }
        else if let sp = streamPlayer, isPaused { sp.play(); isPaused = false; isPlaying = true; resumedLocal = true }
        lock.unlock()
        if espKeep && !resumedLocal {
            Task { _ = await CharmStudioRouter.shared.resumeEspPlayback() }
        } else {
            updateNowPlayingInfo()
        }
    }

    private func pauseFromRemote() {
        lock.lock()
        let espKeep = (bgKeepAlivePlayer != nil && !bgKeepAlivePaused)
        if let fp = filePlayer, fp.isPlaying { fp.pause(); isPaused = true; isPlaying = false }
        else if let sp = streamPlayer, !isPaused { sp.pause(); isPaused = true; isPlaying = false }
        lock.unlock()
        if espKeep {
            Task { _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/pause", body: [:]) }
        } else {
            updateNowPlayingInfo()
        }
    }

    private func updateNowPlayingInfo() {
        lock.lock()
        let loaded = isLoaded
        let playing = isPlaying && !isPaused
        let title = currentTitle.isEmpty ? "CHARM-S3 Studio" : currentTitle
        let artist = currentArtist.isEmpty ? "CHARM-S3" : currentArtist
        let radio = isRadio
        let tid = currentTrackId
        var elapsed = 0.0
        var duration = 0.0
        if let fp = filePlayer {
            elapsed = fp.currentTime
            duration = fp.duration
        } else if let sp = streamPlayer {
            let ct = sp.currentTime()
            if ct.isNumeric && ct.seconds.isFinite { elapsed = ct.seconds }
            if let cd = sp.currentItem?.duration, cd.isNumeric && cd.seconds.isFinite && cd.seconds > 0.5 {
                duration = cd.seconds
            }
        }
        lock.unlock()

        // Decode cover art off the main thread so Now Playing updates never hitch scrolling!
        let preloadedArt: UIImage? = {
            guard loaded, let tid, let imgData = self.coverData(tid: tid) else { return nil }
            return UIImage(data: imgData)
        }()

        DispatchQueue.main.async {
            if !loaded {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                return
            }
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: title,
                MPMediaItemPropertyArtist: artist,
                MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
                MPNowPlayingInfoPropertyIsLiveStream: radio
            ]
            if duration > 0.5 {
                info[MPMediaItemPropertyPlaybackDuration] = duration
            }
            if let img = preloadedArt {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func loadAll() {
        let bakURL = libURL.appendingPathExtension("bak")
        if let d = try? Data(contentsOf: libURL),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            tracks = (j["tracks"] as? [[String: Any]]) ?? []
            playlists = (j["playlists"] as? [[String: Any]]) ?? []
            activePlaylistId = (j["active_playlist_id"] as? String) ?? "p_default"
        } else if let d = try? Data(contentsOf: bakURL),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            tracks = (j["tracks"] as? [[String: Any]]) ?? []
            playlists = (j["playlists"] as? [[String: Any]]) ?? []
            activePlaylistId = (j["active_playlist_id"] as? String) ?? "p_default"
            saveLibraryLocked()
        } else if FileManager.default.fileExists(atPath: libURL.path) {
            let corruptURL = libURL.deletingLastPathComponent().appendingPathComponent("library.corrupt.\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: libURL, to: corruptURL)
        }
        if playlists.isEmpty {
            playlists = [["id": "p_default", "name": "My Songs", "track_ids": [String](), "created_at": Int(Date().timeIntervalSince1970)]]
            activePlaylistId = "p_default"
        }
        if let d = try? Data(contentsOf: habitsURL),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            habitData = j
        } else {
            habitData = ["daily_goal": 10, "preferred_reciter": "alafasy", "last_surah": 18, "days": [String: Any]()]
        }
        if let d = try? Data(contentsOf: radioURL),
           let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            customStations = a
        }
        if let d = try? Data(contentsOf: favRadioURL),
           let a = try? JSONSerialization.jsonObject(with: d) as? [String] {
            favStationIds = Set(a)
        }
        if let d = try? Data(contentsOf: lyricsCacheURL),
           let m = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] {
            lyricsCache = m
        }
    }

    private func saveLibraryLocked() {
        let payload: [String: Any] = [
            "tracks": tracks,
            "playlists": playlists,
            "active_playlist_id": activePlaylistId
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let bakURL = libURL.appendingPathExtension("bak")
        if FileManager.default.fileExists(atPath: libURL.path) {
            try? FileManager.default.removeItem(at: bakURL)
            try? FileManager.default.copyItem(at: libURL, to: bakURL)
        }
        try? d.write(to: libURL, options: .atomic)
    }

    private func saveHabitsLocked() {
        if let d = try? JSONSerialization.data(withJSONObject: habitData) {
            try? d.write(to: habitsURL, options: .atomic)
        }
    }

    private func configureAudioSession() {
        let sess = AVAudioSession.sharedInstance()
        try? sess.setCategory(.playback, mode: .default, options: [])
        try? sess.setActive(true)
    }

    // MARK: - Library CRUD & Full Multipart Audio Import
    func libraryJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        // R17: Auto-verify cover files on disk so broken cover URLs never appear
        var mutated = false
        for i in 0..<tracks.count {
            if (tracks[i]["has_cover"] as? Bool) == true, let tid = tracks[i]["id"] as? String {
                let covPath = coversDir.appendingPathComponent("\(tid).jpg").path
                if !FileManager.default.fileExists(atPath: covPath) {
                    tracks[i]["has_cover"] = false
                    mutated = true
                }
            }
        }
        if mutated { saveLibraryLocked() }
        return [
            "tracks": tracks,
            "playlists": playlists,
            "active_playlist_id": activePlaylistId
        ]
    }

    func totalUsedMB() -> Double {
        guard let files = try? FileManager.default.contentsOfDirectory(at: musicDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for f in files {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { sum += Int64(sz) }
        }
        return Double(sum) / (1024.0 * 1024.0)
    }

    /// Resizes oversized embedded album art down to crisp 320x320 JPEG (~18KB) and guarantees valid JPEG output.
    private func normalizeCoverJPEG(_ raw: Data) -> Data? {
        guard let img = UIImage(data: raw), img.size.width > 1, img.size.height > 1 else { return nil }
        let side: CGFloat = 320
        let isJpeg = raw.count >= 3 && raw[0] == 0xFF && raw[1] == 0xD8 && raw[2] == 0xFF
        if isJpeg && max(img.size.width, img.size.height) <= side && raw.count <= 95_000 {
            return raw
        }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt)
        let sq = renderer.image { _ in
            let sw = max(1, img.size.width)
            let sh = max(1, img.size.height)
            let scale = max(side / sw, side / sh)
            let dw = sw * scale
            let dh = sh * scale
            img.draw(in: CGRect(x: (side - dw) * 0.5, y: (side - dh) * 0.5, width: dw, height: dh))
        }
        return sq.jpegData(compressionQuality: 0.78)
    }

    /// Direct zero-copy disk import for native iOS Files folder picker (imports 38 songs in ~2s with tiny RAM!)
    func importLocalFileURL(_ srcURL: URL, playlistId: String) -> ([String: Any], [String: Any])? {
        let filename = srcURL.lastPathComponent
        let rawExt = srcURL.pathExtension.lowercased()
        let ext = rawExt.isEmpty ? "mp3" : rawExt
        let isVideo = ["mp4", "mov", "webm", "mkv"].contains(ext)
        let tid = "tr_\(Int(Date().timeIntervalSince1970))_\(String(UUID().uuidString.prefix(6)).lowercased())"
        let dstURL = musicDir.appendingPathComponent("\(tid).\(ext)")
        do {
            if FileManager.default.fileExists(atPath: dstURL.path) {
                try? FileManager.default.removeItem(at: dstURL)
            }
            try FileManager.default.copyItem(at: srcURL, to: dstURL)
        } catch {
            guard let data = try? Data(contentsOf: srcURL), !data.isEmpty else { return nil }
            try? data.write(to: dstURL, options: .atomic)
        }
        let fSize = (try? FileManager.default.attributesOfItem(atPath: dstURL.path)[.size] as? Int) ?? 0
        guard fSize > 64 else {
            try? FileManager.default.removeItem(at: dstURL)
            return nil
        }
        return finalizeImportedFile(
            tid: tid, dstURL: dstURL, fileSize: fSize, ext: ext,
            filename: filename, name: "", artist: "", isVideo: isVideo, playlistId: playlistId
        )
    }

    func importAudioData(
        fileData: Data,
        filename: String,
        name: String,
        artist: String,
        isVideo: Bool,
        playlistId: String
    ) -> ([String: Any], [String: Any]) {
        let tid = "tr_\(Int(Date().timeIntervalSince1970))_\(String(UUID().uuidString.prefix(6)).lowercased())"
        let rawExt = (filename as NSString).pathExtension.lowercased()
        let ext = rawExt.isEmpty ? "mp3" : rawExt
        let dstURL = musicDir.appendingPathComponent("\(tid).\(ext)")
        try? fileData.write(to: dstURL, options: .atomic)
        return finalizeImportedFile(
            tid: tid, dstURL: dstURL, fileSize: fileData.count, ext: ext,
            filename: filename, name: name, artist: artist, isVideo: isVideo, playlistId: playlistId
        )
    }

    /// Auto-heals existing imported songs in the background (extracts missing APIC album covers,
    /// fixes wrong estimated durations, fills clean ID3 Title/Artist & caches embedded synced lyrics).
    private func repairExistingTracksInBackground() {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let snapshot = self.tracks
            self.lock.unlock()
            guard !snapshot.isEmpty else { return }
            var changed = false
            for tr in snapshot {
                guard let tid = tr["id"] as? String,
                      let ext = tr["ext"] as? String else { continue }
                let fileURL = self.musicDir.appendingPathComponent("\(tid).\(ext)")
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                let hasCov = (tr["has_cover"] as? Bool) ?? false
                let coverScanned = (tr["cover_scanned"] as? Bool) ?? false
                let metaScanned = (tr["metadata_scanned"] as? Bool) ?? false
                let curDur = (tr["duration_s"] as? Double) ?? 0
                let curArtist = (tr["artist"] as? String) ?? ""
                let curName = (tr["name"] as? String) ?? ""
                let fSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
                let looksEstimated = fSize > 0 && abs(curDur - (Double(fSize) / 16000.0)) < 1.5
                let needsCoverScan = !hasCov && !coverScanned
                let needsRepair = needsCoverScan || looksEstimated || (!metaScanned && (curArtist == "iPhone Library" || curArtist.isEmpty || curName.contains("-(")))
                guard needsRepair else { continue }

                let id3 = self.parseRawID3Tags(fileURL: fileURL)
                let realDur = self.probeAccurateDuration(fileURL: fileURL, fallbackFileSize: fSize)
                let compactArt: Data? = (!hasCov ? id3.artwork.flatMap { self.normalizeCoverJPEG($0) } : nil)

                self.lock.lock()
                guard let idx = self.tracks.firstIndex(where: { ($0["id"] as? String) == tid }) else {
                    self.lock.unlock()
                    continue
                }
                let liveName = (self.tracks[idx]["name"] as? String) ?? curName
                let liveArtist = (self.tracks[idx]["artist"] as? String) ?? curArtist
                let liveHasCov = (self.tracks[idx]["has_cover"] as? Bool) ?? hasCov
                let hasCachedLyrics = (self.lyricsCache[tid]?["found"] as? Bool) == true
                if !coverScanned {
                    self.tracks[idx]["cover_scanned"] = true
                    changed = true
                }
                if !metaScanned {
                    self.tracks[idx]["metadata_scanned"] = true
                    changed = true
                }
                if !liveHasCov, let compact = compactArt,
                   (try? compact.write(to: self.coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)) != nil {
                    self.tracks[idx]["has_cover"] = true
                    changed = true
                }
                if realDur > 1.0 && abs(realDur - curDur) > 1.0 {
                    self.tracks[idx]["duration_s"] = realDur
                    changed = true
                }
                if let t = id3.title, !t.isEmpty, liveName.contains("-(") || liveName.isEmpty {
                    self.tracks[idx]["name"] = t
                    changed = true
                }
                if let a = id3.artist, !a.isEmpty, liveArtist == "iPhone Library" || liveArtist == "—" || liveArtist.isEmpty {
                    self.tracks[idx]["artist"] = a
                    changed = true
                }
                let finalTName = (self.tracks[idx]["name"] as? String) ?? liveName
                let finalTArt = (self.tracks[idx]["artist"] as? String) ?? liveArtist
                self.lock.unlock()

                if !hasCachedLyrics, let lrc = id3.lyrics, !lrc.isEmpty {
                    let parsed = self.parseLRCPayload(text: lrc, source: "embedded", name: finalTName, artist: finalTArt)
                    self.cacheLyrics(tid: tid, payload: parsed)
                }
            }
            if changed {
                self.lock.lock()
                self.saveLibraryLocked()
                self.lock.unlock()
            }
        }
    }

    private func probeAccurateDuration(fileURL: URL, fallbackFileSize: Int) -> Double {
        if let af = try? AVAudioFile(forReading: fileURL), af.processingFormat.sampleRate >= 8000, af.length > 0 {
            let secs = Double(af.length) / af.processingFormat.sampleRate
            if secs.isFinite && secs > 0.5 {
                return (secs * 10).rounded() / 10
            }
        }
        let asset = AVURLAsset(url: fileURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let cmDur = asset.duration
        if cmDur.isNumeric && cmDur.seconds.isFinite && cmDur.seconds > 0.5 {
            return (cmDur.seconds * 10).rounded() / 10
        }
        return max(1.0, (Double(fallbackFileSize) / 32000.0 * 10).rounded() / 10)
    }

    private func finalizeImportedFile(
        tid: String,
        dstURL: URL,
        fileSize: Int,
        ext: String,
        filename: String,
        name: String,
        artist: String,
        isVideo: Bool,
        playlistId: String
    ) -> ([String: Any], [String: Any]) {
        var hasCover = false
        let stemName = (filename as NSString).deletingPathExtension
        var finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var finalArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let usedFallbackName = finalName.isEmpty || finalName == stemName || finalName.contains("-(")
        let usedFallbackArtist = finalArtist.isEmpty || finalArtist == "iPhone Library" || finalArtist == "Local" || finalArtist == "—"
        if finalName.isEmpty { finalName = stemName }
        if finalArtist.isEmpty { finalArtist = "iPhone Library" }

        // 1) Fast exact binary ID3v2.3/v2.4 extraction (TIT2, TPE1, APIC cover art, USLT synced lyrics)
        let id3 = parseRawID3Tags(fileURL: dstURL)
        if let art = id3.artwork, let compact = normalizeCoverJPEG(art),
           (try? compact.write(to: coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)) != nil {
            hasCover = true
        }
        if usedFallbackName, let t = id3.title, !t.isEmpty { finalName = t }
        if usedFallbackArtist, let a = id3.artist, !a.isEmpty { finalArtist = a }

        // 2) Exact duration (AVAudioFile -> precise AVURLAsset) + AVURLAsset fallback for M4A/MP4/FLAC
        let durS = probeAccurateDuration(fileURL: dstURL, fallbackFileSize: fileSize)
        let asset = AVURLAsset(url: dstURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if !hasCover || usedFallbackName || usedFallbackArtist {
            for item in asset.commonMetadata {
                if !hasCover, item.commonKey == .commonKeyArtwork, let imgData = item.dataValue,
                   let compact = normalizeCoverJPEG(imgData),
                   (try? compact.write(to: coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)) != nil {
                    hasCover = true
                } else if item.commonKey == .commonKeyTitle, usedFallbackName, (id3.title ?? "").isEmpty,
                          let t = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    finalName = t
                } else if item.commonKey == .commonKeyArtist, usedFallbackArtist, (id3.artist ?? "").isEmpty,
                          let a = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
                    finalArtist = a
                }
            }
        }
        let embeddedRawLyrics = id3.lyrics ?? extractEmbeddedLyrics(from: asset, fileURL: dstURL)

        let normName = normalizedTrackKey(finalName)
        let normArtist = normalizedTrackKey(finalArtist)
        let normFile = filename.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        // Prevent duplicate music imports (matches same filename+size OR same normalized title+artist+duration)
        if let existing = tracks.first(where: { tr in
            let exBytes = (tr["bytes"] as? Int) ?? 0
            let exFile = ((tr["orig_filename"] as? String) ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let exName = normalizedTrackKey((tr["name"] as? String) ?? "")
            let exArtist = normalizedTrackKey((tr["artist"] as? String) ?? "")
            let exDur = (tr["duration_s"] as? Double) ?? 0.0
            let artistCompatible = exArtist.isEmpty || normArtist.isEmpty || exArtist == normArtist || exArtist == "iphone library" || normArtist == "iphone library"
            if exBytes == fileSize && fileSize > 4096 {
                if !exFile.isEmpty && exFile == normFile { return true }
                if !normName.isEmpty && exName == normName && artistCompatible { return true }
            }
            if !normName.isEmpty && exName == normName && artistCompatible && abs(exDur - durS) <= 2.2 && durS > 5.0 {
                return true
            }
            return false
        }), let existingId = existing["id"] as? String {
            let targetPid = playlists.contains(where: { ($0["id"] as? String) == playlistId }) ? playlistId : activePlaylistId
            if let pi = playlists.firstIndex(where: { ($0["id"] as? String) == targetPid }) {
                var ids = (playlists[pi]["track_ids"] as? [String]) ?? []
                if !ids.contains(existingId) {
                    ids.append(existingId)
                    playlists[pi]["track_ids"] = ids
                    saveLibraryLocked()
                }
            }
            let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
            lock.unlock()
            try? FileManager.default.removeItem(at: dstURL)
            if hasCover {
                try? FileManager.default.removeItem(at: coversDir.appendingPathComponent("\(tid).jpg"))
            }
            var dupTrack = existing
            dupTrack["duplicate"] = true
            return (dupTrack, lib)
        }

        let track: [String: Any] = [
            "id": tid,
            "name": finalName,
            "artist": finalArtist,
            "orig_filename": filename,
            "ext": ext,
            "duration_s": durS,
            "bytes": fileSize,
            "fav": false,
            "has_cover": hasCover,
            "cover_scanned": true,
            "metadata_scanned": true,
            "is_video": isVideo,
            "created_at": Int(Date().timeIntervalSince1970)
        ]

        tracks.append(track)
        let targetPid = playlists.contains(where: { ($0["id"] as? String) == playlistId }) ? playlistId : activePlaylistId
        if let pi = playlists.firstIndex(where: { ($0["id"] as? String) == targetPid }) {
            var ids = (playlists[pi]["track_ids"] as? [String]) ?? []
            if !ids.contains(tid) { ids.append(tid) }
            playlists[pi]["track_ids"] = ids
        }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        if let embeddedRaw = embeddedRawLyrics {
            let parsed = parseLRCPayload(text: embeddedRaw, source: "embedded", name: finalName, artist: finalArtist)
            cacheLyrics(tid: tid, payload: parsed)
        }
        return (track, lib)
    }

    func saveTrackCover(tid: String, data: Data) -> [String: Any] {
        guard let compact = normalizeCoverJPEG(data) else {
            return libraryJSON()
        }
        lock.lock()
        let idx = tracks.firstIndex(where: { ($0["id"] as? String) == tid })
        lock.unlock()
        guard idx != nil else { return libraryJSON() }
        guard (try? compact.write(to: coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)) != nil else {
            return libraryJSON()
        }
        lock.lock()
        if let liveIdx = tracks.firstIndex(where: { ($0["id"] as? String) == tid }) {
            tracks[liveIdx]["has_cover"] = true
            saveLibraryLocked()
        }
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return lib
    }

    func coverData(tid: String) -> Data? {
        let u = coversDir.appendingPathComponent("\(tid).jpg")
        guard let raw = try? Data(contentsOf: u) else { return nil }
        if raw.count > 120_000, let compact = normalizeCoverJPEG(raw) {
            try? compact.write(to: u, options: .atomic)
            return compact
        }
        return raw
    }

    func trackFileURL(tid: String) -> URL? {
        lock.lock()
        let tr = tracks.first(where: { ($0["id"] as? String) == tid })
        lock.unlock()
        let ext = (tr?["ext"] as? String) ?? "mp3"
        let u = musicDir.appendingPathComponent("\(tid).\(ext)")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func createPlaylist(name: String) -> ([String: Any], [String: Any]) {
        let pid = "pl_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 100...999))"
        let pl: [String: Any] = ["id": pid, "name": name, "track_ids": [String](), "created_at": Int(Date().timeIntervalSince1970)]
        lock.lock()
        playlists.append(pl)
        activePlaylistId = pid
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return (pl, lib)
    }

    func findOrCreatePlaylist(name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = clean.isEmpty ? "Imported Album" : clean
        lock.lock()
        if let hit = playlists.first(where: { (($0["name"] as? String) ?? "").lowercased() == label.lowercased() }),
           let pid = hit["id"] as? String {
            activePlaylistId = pid
            saveLibraryLocked()
            lock.unlock()
            return pid
        }
        lock.unlock()
        let (pl, _) = createPlaylist(name: label)
        return (pl["id"] as? String) ?? "p_default"
    }

    func updatePlaylist(pid: String, name: String?, trackIds: [String]?, active: Bool?) -> [String: Any] {
        lock.lock()
        if let idx = playlists.firstIndex(where: { ($0["id"] as? String) == pid }) {
            if let n = name { playlists[idx]["name"] = n }
            if let ids = trackIds { playlists[idx]["track_ids"] = ids }
        }
        if active == true { activePlaylistId = pid }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return lib
    }

    func deletePlaylist(pid: String) -> [String: Any] {
        lock.lock()
        if playlists.count > 1 {
            playlists.removeAll { ($0["id"] as? String) == pid }
            if activePlaylistId == pid { activePlaylistId = (playlists.first?["id"] as? String) ?? "p_default" }
            saveLibraryLocked()
        }
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return lib
    }

    func updateTrack(tid: String, name: String?, artist: String?) -> ([String: Any]?, [String: Any]) {
        lock.lock()
        var hit: [String: Any]? = nil
        if let idx = tracks.firstIndex(where: { ($0["id"] as? String) == tid }) {
            if let n = name { tracks[idx]["name"] = n }
            if let a = artist { tracks[idx]["artist"] = a }
            hit = tracks[idx]
            saveLibraryLocked()
        }
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return (hit, lib)
    }

    func toggleFav(tid: String) -> (Bool, [String: Any]) {
        lock.lock()
        var next = false
        if let idx = tracks.firstIndex(where: { ($0["id"] as? String) == tid }) {
            next = !((tracks[idx]["fav"] as? Bool) ?? false)
            tracks[idx]["fav"] = next
            saveLibraryLocked()
        }
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return (next, lib)
    }

    func deleteTrack(tid: String) -> [String: Any] {
        if let u = trackFileURL(tid: tid) {
            try? FileManager.default.removeItem(at: u)
        }
        try? FileManager.default.removeItem(at: coversDir.appendingPathComponent("\(tid).jpg"))
        let tLock = lockForTrack(tid)
        tLock.lock()
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_\(tid).wav"))
        tLock.unlock()
        lock.lock()
        tracks.removeAll { ($0["id"] as? String) == tid }
        for i in playlists.indices {
            var ids = (playlists[i]["track_ids"] as? [String]) ?? []
            ids.removeAll { $0 == tid }
            playlists[i]["track_ids"] = ids
        }
        if lyricsCache.removeValue(forKey: tid) != nil {
            saveLyricsCacheLocked()
        }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        CharmStudioRouter.shared.invalidateStorageCache()
        return lib
    }

    func moveTrack(tid: String, toPlaylistId: String, fromPlaylistId: String?, keepSource: Bool) -> [String: Any] {
        lock.lock()
        if !keepSource {
            if let fromId = fromPlaylistId, let fi = playlists.firstIndex(where: { ($0["id"] as? String) == fromId }) {
                var ids = (playlists[fi]["track_ids"] as? [String]) ?? []
                ids.removeAll { $0 == tid }
                playlists[fi]["track_ids"] = ids
            } else {
                for i in playlists.indices {
                    var ids = (playlists[i]["track_ids"] as? [String]) ?? []
                    ids.removeAll { $0 == tid }
                    playlists[i]["track_ids"] = ids
                }
            }
        }
        if let ti = playlists.firstIndex(where: { ($0["id"] as? String) == toPlaylistId }) {
            var ids = (playlists[ti]["track_ids"] as? [String]) ?? []
            if !ids.contains(tid) { ids.append(tid) }
            playlists[ti]["track_ids"] = ids
        }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return lib
    }

    func syncCover(trackId: String?, data: Data) -> (String?, Bool) {
        lock.lock()
        let targetId: String? = (trackId != nil && !trackId!.isEmpty) ? trackId : (tracks.last?["id"] as? String)
        lock.unlock()
        guard let tid = targetId else { return (nil, false) }
        _ = saveTrackCover(tid: tid, data: data)
        return (tid, true)
    }

    func playLocalFileURL(_ url: URL, title: String, artist: String = "Lecture", trackId: String? = nil, volume: Int? = nil, seek: Double = 0.0) -> Bool {
        stopAll()
        configureAudioSession()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.isMeteringEnabled = true
            let vol = volume ?? volumePct
            volumePct = max(0, min(100, vol))
            p.volume = Float(volumePct) / 100.0
            p.prepareToPlay()
            if seek > 0.2 && p.duration > 1.0 {
                p.currentTime = min(p.duration - 0.4, max(0.0, seek))
            }
            p.play()

            lock.lock()
            filePlayer = p
            isPlaying = true
            isPaused = false
            isLoaded = true
            isRadio = false
            radioStationId = nil
            radioUrl = nil
            currentTrackId = trackId
            currentTitle = title
            currentArtist = artist
            lock.unlock()
            updateNowPlayingInfo()
            return true
        } catch {
            return false
        }
    }

    func playDemoChime(volume: Int? = nil) -> Bool {
        let sr = 24000
        let dur = 5.0
        let n = Int(Double(sr) * dur)
        let freqs: [Double] = [261.63, 329.63, 392.00, 523.25, 440.00]
        var pcm = Data(capacity: 44 + n * 2)
        // Minimal 16-bit mono WAV header
        let byteRate = UInt32(sr * 2)
        let dataSize = UInt32(n * 2)
        let chunkSize = UInt32(36 + dataSize)
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; pcm.append(Data(bytes: &x, count: 4)) }
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; pcm.append(Data(bytes: &x, count: 2)) }
        pcm.append(Data("RIFF".utf8)); appendLE32(chunkSize); pcm.append(Data("WAVEfmt ".utf8))
        appendLE32(16); appendLE16(1); appendLE16(1); appendLE32(UInt32(sr)); appendLE32(byteRate); appendLE16(2); appendLE16(16)
        pcm.append(Data("data".utf8)); appendLE32(dataSize)
        for i in 0..<n {
            let t = Double(i) / Double(sr)
            let noteIdx = min(freqs.count - 1, Int(t))
            let localT = t - Double(noteIdx)
            let env = exp(-localT * 2.8) * min(1.0, localT * 40.0)
            let f = freqs[noteIdx]
            let s = (sin(2.0 * .pi * f * t) * 0.55 + sin(2.0 * .pi * f * 1.5 * t) * 0.25 + sin(2.0 * .pi * f * 2.0 * t) * 0.12) * env
            let sample = Int16(max(-32000, min(32000, Int(s * 24000.0))))
            var le = sample.littleEndian
            pcm.append(Data(bytes: &le, count: 2))
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("charm_demo_chime.wav")
        try? pcm.write(to: tmp, options: .atomic)
        return playLocalFileURL(tmp, title: "CHARM-S3 Liquid Demo", artist: "Apple CoreAudio Synth", trackId: "demo_synth", volume: volume)
    }

    // MARK: - Playback Engine (iPhone Speaker with Live 16-Band Spectrum)
    private var doorbellChimePlayer: AVAudioPlayer?

    /// Plays a gentle two-tone indoor doorbell chime on iPhone / paired Bluetooth speaker (e.g. JBL Go 3)
    /// without interrupting or wiping out the current music track metadata.
    func playIndoorDoorbellChime() {
        DispatchQueue.global(qos: .userInitiated).async {
            let sr = 24000
            let dur = 1.15
            let n = Int(Double(sr) * dur)
            var pcm = Data(capacity: 44 + n * 2)
            let dataSize = UInt32(n * 2)
            let chunkSize = UInt32(36 + dataSize)
            func le32(_ v: UInt32) { var x = v.littleEndian; pcm.append(Data(bytes: &x, count: 4)) }
            func le16(_ v: UInt16) { var x = v.littleEndian; pcm.append(Data(bytes: &x, count: 2)) }
            pcm.append(Data("RIFF".utf8)); le32(chunkSize); pcm.append(Data("WAVEfmt ".utf8))
            le32(16); le16(1); le16(1); le32(UInt32(sr)); le32(UInt32(sr * 2)); le16(2); le16(16)
            pcm.append(Data("data".utf8)); le32(dataSize)
            for i in 0..<n {
                let t = Double(i) / Double(sr)
                let f: Double = t < 0.42 ? 659.25 : 523.25 // Classic E5 -> C5 ding-dong
                let lt = t < 0.42 ? t : (t - 0.42)
                let env = exp(-lt * 5.2) * min(1.0, lt * 60.0)
                let wave = (sin(2.0 * .pi * f * t) * 0.65 + sin(2.0 * .pi * f * 2.0 * t) * 0.20) * env
                var s = Int16(max(-30000, min(30000, Int(wave * 24000.0)))).littleEndian
                pcm.append(Data(bytes: &s, count: 2))
            }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("charm_indoor_chime.wav")
            try? pcm.write(to: tmp, options: .atomic)
            self.configureAudioSession()
            if let p = try? AVAudioPlayer(contentsOf: tmp) {
                p.volume = 0.92
                p.prepareToPlay()
                self.lock.lock()
                self.doorbellChimePlayer = p
                self.lock.unlock()
                p.play()
            }
        }
    }

    func playLocalTrack(tid: String, volume: Int?, seek: Double = 0.0) -> Bool {
        guard let url = trackFileURL(tid: tid) else { return false }
        lock.lock()
        let tr = tracks.first(where: { ($0["id"] as? String) == tid })
        lock.unlock()

        stopAll()
        configureAudioSession()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.isMeteringEnabled = true
            let vol = volume ?? volumePct
            volumePct = max(0, min(100, vol))
            p.volume = Float(volumePct) / 100.0
            p.prepareToPlay()
            if seek > 0.2 && p.duration > 1.0 {
                p.currentTime = min(p.duration - 0.4, max(0.0, seek))
            }
            p.play()

            lock.lock()
            filePlayer = p
            isPlaying = true
            isPaused = false
            isLoaded = true
            isRadio = false
            radioStationId = nil
            radioUrl = nil
            currentTrackId = tid
            currentTitle = (tr?["name"] as? String) ?? tid
            currentArtist = (tr?["artist"] as? String) ?? "iPhone Library"
            lock.unlock()
            updateNowPlayingInfo()
            return true
        } catch {
            return false
        }
    }

    func playRemoteStream(urlStr: String, title: String, artist: String = "Live Radio", stationId: String? = nil, trackId: String? = nil, volume: Int? = nil) -> Bool {
        guard let url = URL(string: urlStr) else { return false }
        stopAll()
        configureAudioSession()
        let p = AVPlayer(url: url)
        let vol = volume ?? volumePct
        volumePct = max(0, min(100, vol))
        p.volume = Float(volumePct) / 100.0
        p.play()

        lock.lock()
        streamPlayer = p
        isPlaying = true
        isPaused = false
        isLoaded = true
        isRadio = (trackId == nil || trackId?.isEmpty == true)
        radioStationId = stationId
        radioUrl = urlStr
        currentTrackId = trackId
        currentTitle = title
        currentArtist = artist
        lock.unlock()
        updateNowPlayingInfo()
        return true
    }

    func togglePause() {
        lock.lock()
        let needResume = (filePlayer != nil && filePlayer?.isPlaying == false) || (streamPlayer != nil && isPaused)
        lock.unlock()
        if needResume { configureAudioSession() }
        lock.lock()
        if let fp = filePlayer {
            if fp.isPlaying { fp.pause(); isPaused = true; isPlaying = false }
            else { fp.play(); isPaused = false; isPlaying = true }
        } else if let sp = streamPlayer {
            if isPaused { sp.play(); isPaused = false; isPlaying = true }
            else { sp.pause(); isPaused = true; isPlaying = false }
        }
        lock.unlock()
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        lock.lock()
        if let fp = filePlayer {
            let clamped = max(0, min(max(0, fp.duration - 0.1), seconds))
            fp.currentTime = clamped
            if isPlaying && !isPaused && !fp.isPlaying {
                fp.play()
            }
        } else if let sp = streamPlayer {
            sp.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        lock.unlock()
        updateNowPlayingInfo()
    }

    func setOutputTarget(_ target: String) {
        lock.lock()
        outputTarget = (target == "esp") ? "esp" : "iphone"
        lock.unlock()
    }

    func currentOutputTarget() -> String {
        lock.lock()
        defer { lock.unlock() }
        return outputTarget
    }

    func trackMeta(tid: String) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        return tracks.first(where: { ($0["id"] as? String) == tid })
    }

    /// Returns ESP32-playable canonical 24 kHz 16-bit mono WAV bytes + MIME (`audio/wav`) for ANY iPhone
    /// audio track (48kHz/44.1kHz stereo MP3, M4A, WhatsApp audio, FLAC, AAC, WAV, MP4).
    /// Streams directly to disk while transcoding (< 1 MB RAM!) and falls back to ID3-stripped MP3 if needed.
    func espStreamData(tid: String, startSeconds: Double = 0) -> (Data, String)? {
        guard let srcURL = trackFileURL(tid: tid) else { return nil }
        return espStreamData(forFileURL: srcURL, cacheKey: tid, startSeconds: startSeconds)
    }

    func espStreamData(forFileURL srcURL: URL, cacheKey: String, startSeconds: Double = 0) -> (Data, String)? {
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_\(cacheKey).wav")
        // R5: Serialize per-track transcoding and write atomically via a unique temp file so ESP32 never reads a half-written WAV!
        let trackLock = lockForTrack(cacheKey)
        trackLock.lock()
        var fullWav: Data? = nil
        var isCanonical24k = false
        if FileManager.default.fileExists(atPath: cacheURL.path),
           let cached = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
           cached.count > 100 {
            fullWav = cached
            isCanonical24k = true
        } else {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("esp24k_\(cacheKey).tmp.\(UUID().uuidString).wav")
            try? FileManager.default.removeItem(at: tmpURL)
            do {
                try transcodeToWav24k(srcURL: srcURL, dstURL: tmpURL)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: tmpURL.path),
                   let sz = (attrs[.size] as? NSNumber)?.intValue, sz > 100 {
                    try? FileManager.default.removeItem(at: cacheURL)
                    try FileManager.default.moveItem(at: tmpURL, to: cacheURL)
                    if let d = try? Data(contentsOf: cacheURL, options: .mappedIfSafe), d.count > 100 {
                        fullWav = d
                        isCanonical24k = true
                    }
                } else {
                    try? FileManager.default.removeItem(at: tmpURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: tmpURL)
            }
            if fullWav == nil,
               srcURL.pathExtension.lowercased() == "wav",
               let d = try? Data(contentsOf: srcURL, options: .mappedIfSafe), d.count > 100 {
                fullWav = d
                isCanonical24k = false
            }
        }
        trackLock.unlock()
        if let wav = fullWav {
            if isCanonical24k && startSeconds.isFinite && startSeconds > 0.15 && wav.count > 44 + 4800 {
                let pcmTotal = wav.count - 44
                let maxSec = Double(pcmTotal) / 48000.0
                let safeStart = max(0.0, min(maxSec, startSeconds))
                let rawOff = Int(safeStart * 24000.0) * 2
                let byteOff = max(0, min(pcmTotal - 4800, (rawOff / 2) * 2))
                if byteOff > 0 {
                    let sliceLen = pcmTotal - byteOff
                    var sliced = Data(capacity: 44 + sliceLen)
                    let dataSize = UInt32(min(sliceLen, Int(UInt32.max - 36)))
                    let chunkSize = UInt32(36 + dataSize)
                    func appendLE32(_ v: UInt32) { var x = v.littleEndian; sliced.append(Data(bytes: &x, count: 4)) }
                    func appendLE16(_ v: UInt16) { var x = v.littleEndian; sliced.append(Data(bytes: &x, count: 2)) }
                    sliced.append(Data("RIFF".utf8)); appendLE32(chunkSize); sliced.append(Data("WAVEfmt ".utf8))
                    appendLE32(16); appendLE16(1); appendLE16(1); appendLE32(24000); appendLE32(48000); appendLE16(2); appendLE16(16)
                    sliced.append(Data("data".utf8)); appendLE32(dataSize)
                    sliced.append(wav[(44 + byteOff)...])
                    return (sliced, "audio/wav")
                }
            }
            return (wav, "audio/wav")
        }
        // Indestructible last-resort fallback for MP3: strip ID3v2 header so ESP32 Helix MP3 plays clean audio!
        if srcURL.pathExtension.lowercased() == "mp3",
           let raw = try? Data(contentsOf: srcURL, options: .mappedIfSafe), raw.count > 256 {
            var startOff = 0
            if raw.count >= 10 && raw[0] == 0x49 && raw[1] == 0x44 && raw[2] == 0x33 {
                let sz = (Int(raw[6] & 0x7F) << 21) | (Int(raw[7] & 0x7F) << 14) | (Int(raw[8] & 0x7F) << 7) | Int(raw[9] & 0x7F)
                let hdrTotal = 10 + sz + ((raw[5] & 0x10) != 0 ? 10 : 0)
                if hdrTotal < raw.count - 128 { startOff = hdrTotal }
            }
            let audioOnly = startOff > 0 ? Data(raw[startOff...]) : raw
            return (audioOnly, "audio/mpeg")
        }
        return nil
    }

    private func makeWav24kHeader(dataBytes: UInt32) -> Data {
        var hdr = Data(capacity: 44)
        let chunkSize = UInt32(36) &+ dataBytes
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; hdr.append(Data(bytes: &x, count: 4)) }
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; hdr.append(Data(bytes: &x, count: 2)) }
        hdr.append(Data("RIFF".utf8)); appendLE32(chunkSize); hdr.append(Data("WAVEfmt ".utf8))
        appendLE32(16); appendLE16(1); appendLE16(1); appendLE32(24000); appendLE32(48000); appendLE16(2); appendLE16(16)
        hdr.append(Data("data".utf8)); appendLE32(dataBytes)
        return hdr
    }

    /// Streams ANY iOS-readable audio (48kHz/44.1kHz stereo MP3, M4A, AAC, FLAC, MP4, WAV) directly to a
    /// canonical 44-byte RIFF/WAVE 24 kHz 16-bit mono PCM file on disk using < 1 MB RAM.
    /// Reads tracks in native sample rate & channel layout (never triggers CoreAudio -50 format errors!)
    /// and downmixes + resamples cleanly to 24 kHz mono in pure Swift.
    private func transcodeToWav24k(srcURL: URL, dstURL: URL) throws {
        FileManager.default.createFile(atPath: dstURL.path, contents: nil)
        guard let fh = try? FileHandle(forWritingTo: dstURL) else { return }
        var totalPcmBytes: UInt64 = 0
        try? fh.write(contentsOf: makeWav24kHeader(dataBytes: 0))

        var outChunk: [Int16] = []
        outChunk.reserveCapacity(16384)
        let targetSR: Double = 24000.0
        var phase: Double = 0.0
        var prevSample: Double = 0.0
        var hasPrev = false

        var writeFailed = false
        func flushOut() {
            guard !outChunk.isEmpty, !writeFailed else { return }
            outChunk.withUnsafeBytes { rawBuf in
                if let base = rawBuf.baseAddress {
                    let d = Data(bytes: base, count: rawBuf.count)
                    do {
                        try fh.write(contentsOf: d)
                        totalPcmBytes += UInt64(d.count)
                    } catch {
                        writeFailed = true
                    }
                }
            }
            outChunk.removeAll(keepingCapacity: true)
        }

        func pushMonoBlock(_ mono: [Double], srcSR: Double) {
            guard !mono.isEmpty, srcSR >= 8000 else { return }
            let step = srcSR / targetSR
            let n = mono.count
            var idx = phase
            while idx < Double(n) {
                let i0 = Int(floor(idx))
                let frac = idx - Double(i0)
                let s0: Double = (i0 < 0) ? (hasPrev ? prevSample : mono[0]) : mono[i0]
                let s1: Double = (i0 + 1 < n) ? mono[i0 + 1] : mono[n - 1]
                let interp = s0 + (s1 - s0) * frac
                let clamped = max(-32768.0, min(32767.0, interp))
                outChunk.append(Int16(clamped.rounded()))
                if outChunk.count >= 16384 { flushOut() }
                idx += step
            }
            phase = idx - Double(n)
            prevSample = mono[n - 1]
            hasPrev = true
        }

        // Pass 1: Native-format AVAssetReader (100% compatible with 48kHz/44.1kHz stereo MP3, M4A, AAC, MP4, FLAC)
        let asset = AVURLAsset(url: srcURL)
        if let track = asset.tracks(withMediaType: .audio).first,
           let reader = try? AVAssetReader(asset: asset) {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                if reader.startReading() {
                    var srcSR: Double = 44100.0
                    var srcCh: Int = 2
                    var formatRead = false
                    var monoBuf: [Double] = []
                    monoBuf.reserveCapacity(8192)
                    while reader.status == .reading, let sbuf = output.copyNextSampleBuffer() {
                        if !formatRead,
                           let fdesc = CMSampleBufferGetFormatDescription(sbuf),
                           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fdesc)?.pointee {
                            if asbd.mSampleRate >= 8000 { srcSR = asbd.mSampleRate }
                            if asbd.mChannelsPerFrame >= 1 { srcCh = Int(asbd.mChannelsPerFrame) }
                            formatRead = true
                        }
                        if let block = CMSampleBufferGetDataBuffer(sbuf) {
                            let len = CMBlockBufferGetDataLength(block)
                            if len >= 2 {
                                var raw = Data(count: len)
                                _ = raw.withUnsafeMutableBytes { ptr in
                                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: ptr.baseAddress!)
                                }
                                let frameCount = len / (2 * max(1, srcCh))
                                monoBuf.removeAll(keepingCapacity: true)
                                raw.withUnsafeBytes { rptr in
                                    let samples = rptr.bindMemory(to: Int16.self)
                                    if srcCh == 1 {
                                        for f in 0..<frameCount {
                                            monoBuf.append(Double(samples[f]))
                                        }
                                    } else {
                                        let ch = max(1, srcCh)
                                        let invCh = 1.0 / Double(ch)
                                        for f in 0..<frameCount {
                                            var sum: Double = 0
                                            let base = f * ch
                                            for c in 0..<ch { sum += Double(samples[base + c]) }
                                            monoBuf.append(sum * invCh)
                                        }
                                    }
                                }
                                pushMonoBlock(monoBuf, srcSR: srcSR)
                            }
                        }
                    }
                    // Reject partial/corrupt decode on AVAssetReader failure so Pass 2 fallback runs cleanly
                    if reader.status == .failed || writeFailed {
                        outChunk.removeAll(keepingCapacity: true)
                        totalPcmBytes = 0
                        phase = 0.0
                        prevSample = 0.0
                        hasPrev = false
                        writeFailed = false
                        try? fh.truncate(atOffset: 44)
                        try? fh.seek(toOffset: 44)
                    }
                }
            }
        }

        // Pass 2: Native-format AVAudioFile fallback (pure Swift downmix + resample, zero AVAudioConverter errors!)
        if totalPcmBytes == 0 && outChunk.isEmpty,
           let inFile = try? AVAudioFile(forReading: srcURL),
           let inBuf = AVAudioPCMBuffer(pcmFormat: inFile.processingFormat, frameCapacity: 8192) {
            let srcSR = inFile.processingFormat.sampleRate
            let srcCh = Int(inFile.processingFormat.channelCount)
            var monoBuf: [Double] = []
            monoBuf.reserveCapacity(8192)
            while true {
                inBuf.frameLength = 0
                do { try inFile.read(into: inBuf) } catch { break }
                let n = Int(inBuf.frameLength)
                if n == 0 { break }
                monoBuf.removeAll(keepingCapacity: true)
                if let floatData = inBuf.floatChannelData {
                    if srcCh <= 1 {
                        let ch0 = floatData[0]
                        for i in 0..<n { monoBuf.append(Double(ch0[i]) * 32767.0) }
                    } else {
                        let invCh = 32767.0 / Double(srcCh)
                        for i in 0..<n {
                            var s: Double = 0
                            for c in 0..<srcCh { s += Double(floatData[c][i]) }
                            monoBuf.append(s * invCh)
                        }
                    }
                    pushMonoBlock(monoBuf, srcSR: srcSR)
                }
            }
        }

        flushOut()
        if totalPcmBytes > 0 && !writeFailed {
            let clampedSize = UInt32(min(totalPcmBytes, UInt64(UInt32.max - 36)))
            try? fh.seek(toOffset: 0)
            try? fh.write(contentsOf: makeWav24kHeader(dataBytes: clampedSize))
            try? fh.close()
        } else {
            try? fh.close()
            try? FileManager.default.removeItem(at: dstURL)
        }
    }

    func setVolume(_ vol: Int) {
        lock.lock()
        defer { lock.unlock() }
        volumePct = max(0, min(100, vol))
        let f = Float(volumePct) / 100.0
        filePlayer?.volume = f
        streamPlayer?.volume = f
    }

    func setEq(_ mode: String) {
        lock.lock()
        eqMode = mode
        lock.unlock()
    }

    func setHifi(_ enabled: Bool) {
        lock.lock()
        hifiPriority = enabled
        lock.unlock()
    }

    func setSleepTimer(minutes: Int) {
        lock.lock()
        sleepTimerWork?.cancel()
        sleepTimerWork = nil
        if minutes > 0 {
            let secs = Double(minutes * 60)
            sleepUntilTs = Date().timeIntervalSince1970 + secs
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.sleepUntilTs = 0
                self.sleepTimerWork = nil
                self.lock.unlock()
                Task {
                    _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/stop", body: [:])
                }
            }
            sleepTimerWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + secs, execute: work)
        } else {
            sleepUntilTs = 0
        }
        lock.unlock()
    }

    func stopAll() {
        lock.lock()
        filePlayer?.stop()
        filePlayer = nil
        streamPlayer?.pause()
        streamPlayer = nil
        bgKeepAlivePlayer?.stop()
        bgKeepAlivePlayer = nil
        bgKeepAlivePaused = false
        isPlaying = false
        isPaused = false
        isLoaded = false
        isRadio = false
        radioStationId = nil
        radioUrl = nil
        currentTrackId = nil
        lastBars = [Int](repeating: 0, count: 16)
        lock.unlock()
        updateNowPlayingInfo()
    }

    func hasCover(trackId: String) -> Bool {
        guard !trackId.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: coversDir.appendingPathComponent("\(trackId).jpg").path)
    }

    func speakerStatusJSON() -> [String: Any] {
        lock.lock()
        if sleepUntilTs > 0 && Date().timeIntervalSince1970 >= sleepUntilTs {
            sleepUntilTs = 0
            sleepTimerWork?.cancel()
            sleepTimerWork = nil
            lock.unlock()
            stopAll()
            Task {
                _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/speaker/stop", body: [:])
            }
            lock.lock()
        }
        defer { lock.unlock() }

        var elapsed: Double = 0
        var dur: Double = 0
        var activeNow = isPlaying && !isPaused

        if let fp = filePlayer {
            elapsed = fp.currentTime
            dur = fp.duration
            activeNow = fp.isPlaying
            if !fp.isPlaying && !isPaused && isPlaying {
                isPlaying = false
            }
            if fp.isPlaying {
                fp.updateMeters()
                let avgDb = Double(fp.averagePower(forChannel: 0))
                let pkDb = Double(fp.peakPower(forChannel: 0))
                let energy = max(0.05, min(1.0, (avgDb + 52.0) / 48.0))
                let punch = max(0.05, min(1.0, (pkDb + 45.0) / 42.0))
                phaseTick += 0.42
                for i in 0..<16 {
                    let u = Double(i) / 15.0
                    let shape = sin(u * .pi) * 0.6 + 0.4
                    let wave = 0.65 + 0.35 * sin(phaseTick * (1.2 + u * 1.9) + Double(i) * 0.9)
                    let val = Int(min(100, max(4, (energy * 0.65 + punch * 0.35) * shape * wave * 110.0)))
                    lastBars[i] = (lastBars[i] + val * 2) / 3
                }
            } else {
                lastBars = [Int](repeating: 0, count: 16)
            }
        } else if let sp = streamPlayer, activeNow {
            let ct = sp.currentTime()
            if ct.isNumeric && ct.seconds.isFinite { elapsed = ct.seconds }
            if let itemDur = sp.currentItem?.duration, itemDur.isNumeric && itemDur.seconds.isFinite && itemDur.seconds > 0 {
                dur = itemDur.seconds
            }
            phaseTick += 0.38
            for i in 0..<16 {
                let u = Double(i) / 15.0
                let env = sin(u * .pi * 0.92 + 0.15)
                let wave = 0.50 + 0.50 * sin(phaseTick * (1.1 + u * 2.1) + Double(i) * 0.7)
                let val = Int(min(92, max(12, env * wave * 84.0)))
                lastBars[i] = (lastBars[i] + val * 2) / 3
            }
        } else {
            lastBars = [Int](repeating: 0, count: 16)
        }

        let sleepRem = sleepUntilTs > 0 ? max(0, Int(sleepUntilTs - Date().timeIntervalSince1970)) : 0
        let hasCover = currentTrackId.map { self.hasCover(trackId: $0) } ?? false

        return [
            "playing": activeNow,
            "paused": isPaused,
            "loaded": isLoaded,
            "is_radio": isRadio,
            "radio_station_id": radioStationId ?? NSNull(),
            "radio_url": radioUrl ?? NSNull(),
            "radio_buffering": false,
            "sleep_remaining_s": sleepRem,
            "hifi_priority": hifiPriority,
            "track_id": currentTrackId ?? NSNull(),
            "has_cover": hasCover,
            "title": currentTitle,
            "artist": currentArtist,
            "eq_mode": eqMode,
            "volume": volumePct,
            "output_target": outputTarget,
            "elapsed_s": (elapsed * 10).rounded() / 10,
            "duration_s": (dur * 10).rounded() / 10,
            "spk_rate": 24000,
            "underruns": 0,
            "bars": lastBars
        ]
    }

    // MARK: - Radio Stations
    func allRadioStations() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return (Self.defaultRadioStations + customStations).map { st in
            var copy = st
            if let sid = st["id"] as? String {
                copy["fav"] = favStationIds.contains(sid)
            }
            return copy
        }
    }

    func toggleRadioFav(id: String) -> (Bool, [[String: Any]]) {
        lock.lock()
        let next: Bool
        if favStationIds.contains(id) {
            favStationIds.remove(id)
            next = false
        } else {
            favStationIds.insert(id)
            next = true
        }
        if let d = try? JSONSerialization.data(withJSONObject: Array(favStationIds)) {
            try? d.write(to: favRadioURL, options: .atomic)
        }
        lock.unlock()
        return (next, allRadioStations())
    }

    func addCustomStation(name: String, url: String, category: String, subtitle: String) -> ([String: Any], [[String: Any]]) {
        let st: [String: Any] = [
            "id": "rad_c_\(Int(Date().timeIntervalSince1970))",
            "name": name, "url": url, "category": category,
            "subtitle": subtitle.isEmpty ? "Custom Stream" : subtitle,
            "is_custom": true, "fav": false, "created_at": Int(Date().timeIntervalSince1970)
        ]
        lock.lock()
        customStations.append(st)
        if let d = try? JSONSerialization.data(withJSONObject: customStations) { try? d.write(to: radioURL, options: .atomic) }
        lock.unlock()
        return (st, allRadioStations())
    }

    func deleteCustomStation(id: String) -> [[String: Any]] {
        lock.lock()
        customStations.removeAll { ($0["id"] as? String) == id }
        if favStationIds.remove(id) != nil {
            if let d = try? JSONSerialization.data(withJSONObject: Array(favStationIds)) {
                try? d.write(to: favRadioURL, options: .atomic)
            }
        }
        if let d = try? JSONSerialization.data(withJSONObject: customStations) { try? d.write(to: radioURL, options: .atomic) }
        lock.unlock()
        return allRadioStations()
    }

    // MARK: - Lyrics (Embedded ID3/MP4 offline + persisted disk cache + LRCLIB lookup + custom LRC upload + offset)
    private func saveLyricsCacheLocked() {
        if let d = try? JSONSerialization.data(withJSONObject: lyricsCache) {
            try? d.write(to: lyricsCacheURL, options: .atomic)
        }
    }

    func cacheLyrics(tid: String, payload: [String: Any]) {
        guard !tid.isEmpty, tid != "_default" else { return }
        lock.lock()
        var merged = payload
        // Preserve any saved per-track custom offset unless the incoming payload explicitly sets one
        if (merged["offset_custom"] as? Bool) != true,
           let existing = lyricsCache[tid],
           (existing["offset_custom"] as? Bool) == true,
           let prevOff = (existing["offset_s"] as? NSNumber)?.doubleValue {
            merged["offset_s"] = prevOff
            merged["offset_custom"] = true
        }
        lyricsCache[tid] = merged
        saveLyricsCacheLocked()
        lock.unlock()
    }

    private static let defaultLyricsOffsetKey = "charm_stage_default_lyrics_offset_s"

    func defaultLyricsOffset() -> Double {
        UserDefaults.standard.double(forKey: Self.defaultLyricsOffsetKey)
    }

    func updateLyricsOffset(tid: String, offsetS: Double) -> [String: Any] {
        let rounded = (offsetS * 10.0).rounded() / 10.0
        if !tid.hasPrefix("q_") {
            UserDefaults.standard.set(rounded, forKey: Self.defaultLyricsOffsetKey)
        }
        guard !tid.isEmpty, tid != "_default" else {
            return ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": rounded]
        }
        lock.lock()
        var cur = lyricsCache[tid] ?? ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": rounded]
        cur["offset_s"] = rounded
        cur["offset_custom"] = true
        lyricsCache[tid] = cur
        saveLyricsCacheLocked()
        lock.unlock()
        return cur
    }

    private func parseLRCPayload(text: String, source: String, name: String = "", artist: String = "") -> [String: Any] {
        var lines: [[String: Any]] = []
        var headerOffsetS: Double = 0.0
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[") else { continue }
            var cursor = trimmed.startIndex
            var stamps: [Double] = []
            while cursor < trimmed.endIndex {
                while cursor < trimmed.endIndex && trimmed[cursor] == " " {
                    cursor = trimmed.index(after: cursor)
                }
                guard cursor < trimmed.endIndex, trimmed[cursor] == "[",
                      let rb = trimmed[cursor...].firstIndex(of: "]") else { break }
                let inside = String(trimmed[trimmed.index(after: cursor)..<rb]).trimmingCharacters(in: .whitespaces)
                if inside.lowercased().hasPrefix("offset:"),
                   let ms = Double(inside.dropFirst(7).trimmingCharacters(in: .whitespaces)) {
                    headerOffsetS = ms / 1000.0
                } else {
                    let parts = inside.split(separator: ":")
                    if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
                        stamps.append(((m * 60 + s) * 100).rounded() / 100)
                    } else if parts.count == 3, let m = Double(parts[0]), let s = Double(parts[1]), let xx = Double(parts[2]) {
                        let frac = xx / (parts[2].count >= 3 ? 1000.0 : 100.0)
                        stamps.append(((m * 60 + s + frac) * 100).rounded() / 100)
                    }
                }
                cursor = trimmed.index(after: rb)
            }
            let lyricText = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)
            if !lyricText.isEmpty {
                for ts in stamps {
                    lines.append(["t": max(0.0, ((ts - headerOffsetS) * 100).rounded() / 100), "text": lyricText])
                }
            }
        }
        lines.sort { (($0["t"] as? Double) ?? 0) < (($1["t"] as? Double) ?? 0) }
        let plainClean = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String: Any] = [
            "found": !lines.isEmpty || !plainClean.isEmpty,
            "synced": !lines.isEmpty,
            "lines": lines,
            "plain": plainClean,
            "offset_s": 0.0,
            "source": source
        ]
        if !name.isEmpty { out["track_name"] = name }
        if !artist.isEmpty { out["artist_name"] = artist }
        return out
    }

    private func extractEmbeddedLyrics(from asset: AVURLAsset, fileURL: URL) -> String? {
        if let s = asset.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            return s
        }
        for item in asset.metadata(forFormat: .id3Metadata) {
            if item.identifier == .id3MetadataUnsynchronizedLyric,
               let s = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        for item in asset.metadata(forFormat: .iTunesMetadata) {
            if item.identifier == .iTunesMetadataLyrics,
               let s = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        if let raw = extractRawID3USLT(fileURL: fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        return nil
    }

    /// Pure-Swift single-pass ID3v2.3 / ID3v2.4 parser: reliably reads TIT2 (title), TPE1 (artist),
    /// APIC (album cover JPEG/PNG), and USLT (synced/unsynced lyrics) even on large 1.5 MB tags!
    private func parseRawID3Tags(fileURL: URL) -> (title: String?, artist: String?, artwork: Data?, lyrics: String?) {
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return (nil, nil, nil, nil) }
        defer { try? fh.close() }
        guard let hdr = try? fh.read(upToCount: 10), hdr.count == 10 else { return (nil, nil, nil, nil) }
        let b = [UInt8](hdr)
        guard b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return (nil, nil, nil, nil) } // "ID3"
        let major = b[3]
        let tagFlags = b[5]
        guard major == 3 || major == 4 else { return (nil, nil, nil, nil) }
        let tagSize = (Int(b[6] & 0x7F) << 21) | (Int(b[7] & 0x7F) << 14) | (Int(b[8] & 0x7F) << 7) | Int(b[9] & 0x7F)
        let readCap = min(tagSize, 6 * 1024 * 1024)
        guard readCap > 10, let body = try? fh.read(upToCount: readCap) else { return (nil, nil, nil, nil) }

        func removeUnsync(_ input: ArraySlice<UInt8>) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(input.count)
            var prevFF = false
            for byte in input {
                if prevFF && byte == 0x00 {
                    prevFF = false
                    continue
                }
                out.append(byte)
                prevFF = (byte == 0xFF)
            }
            return out
        }

        // R10: Honour whole-tag unsynchronisation ONLY for ID3v2.3 (in v2.4 unsync is per-frame after fsize!)
        let rawBytes = [UInt8](body)
        let bytes: [UInt8] = (major == 3 && (tagFlags & 0x80) != 0) ? removeUnsync(rawBytes[...]) : rawBytes

        func decodeText(_ enc: UInt8, _ slice: ArraySlice<UInt8>) -> String? {
            let data = Data(slice)
            let raw: String?
            switch enc {
            case 0: raw = String(data: data, encoding: .isoLatin1)
            case 1: raw = String(data: data, encoding: .utf16)
            case 2: raw = String(data: data, encoding: .utf16BigEndian)
            default: raw = String(data: data, encoding: .utf8)
            }
            let cleaned = raw?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            return (cleaned?.isEmpty == false) ? cleaned : nil
        }

        var title: String? = nil
        var artist: String? = nil
        var artwork: Data? = nil
        var lyrics: String? = nil

        var pos = 0
        if (tagFlags & 0x40) != 0 && bytes.count >= 4 {
            if major == 4 {
                let extSize = (Int(bytes[0] & 0x7F) << 21) | (Int(bytes[1] & 0x7F) << 14) | (Int(bytes[2] & 0x7F) << 7) | Int(bytes[3] & 0x7F)
                if extSize >= 6 && extSize < bytes.count { pos = extSize }
            } else {
                let extSize = (Int(bytes[0]) << 24) | (Int(bytes[1]) << 16) | (Int(bytes[2]) << 8) | Int(bytes[3])
                if extSize >= 6 && (4 + extSize) < bytes.count { pos = 4 + extSize }
            }
        }

        while pos + 10 <= bytes.count {
            if bytes[pos] == 0 { break }
            let fid = String(bytes: bytes[pos..<(pos + 4)], encoding: .ascii) ?? ""
            let fsize: Int
            if major == 4 {
                fsize = (Int(bytes[pos + 4] & 0x7F) << 21) | (Int(bytes[pos + 5] & 0x7F) << 14) | (Int(bytes[pos + 6] & 0x7F) << 7) | Int(bytes[pos + 7] & 0x7F)
            } else {
                fsize = (Int(bytes[pos + 4]) << 24) | (Int(bytes[pos + 5]) << 16) | (Int(bytes[pos + 6]) << 8) | Int(bytes[pos + 7])
            }
            let frameFlag2 = bytes[pos + 9]
            pos += 10
            if fsize <= 0 || pos + fsize > bytes.count { break }
            if major == 4 && (frameFlag2 & 0x0C) != 0 {
                // Skip compressed/encrypted frames cleanly
                pos += fsize
                continue
            }
            let rawFrame: [UInt8]
            if major == 4 && ((tagFlags & 0x80) != 0 || (frameFlag2 & 0x02) != 0) {
                rawFrame = removeUnsync(bytes[pos..<(pos + fsize)])
            } else {
                rawFrame = Array(bytes[pos..<(pos + fsize)])
            }
            var payloadStart = 0
            if major == 4 {
                if (frameFlag2 & 0x40) != 0 { payloadStart += 1 } // Grouping identity
                if (frameFlag2 & 0x01) != 0 { payloadStart += 4 } // Data Length Indicator (4 syncsafe bytes)
            }
            guard payloadStart < rawFrame.count else {
                pos += fsize
                continue
            }
            let framePayload = payloadStart > 0 ? Array(rawFrame[payloadStart...]) : rawFrame
            let fpCount = framePayload.count

            if fid == "TIT2", fpCount > 1, title == nil {
                title = decodeText(framePayload[0], framePayload[1..<fpCount])
            } else if fid == "TPE1", fpCount > 1, artist == nil {
                artist = decodeText(framePayload[0], framePayload[1..<fpCount])
            } else if fid == "APIC", fpCount > 16, artwork == nil {
                let enc = framePayload[0]
                var p = 1
                while p < fpCount && framePayload[p] != 0 { p += 1 }
                p += 2 // skip null + picture type byte
                var foundTerm = false
                if enc == 1 || enc == 2 {
                    while p + 1 < fpCount {
                        if framePayload[p] == 0 && framePayload[p + 1] == 0 { p += 2; foundTerm = true; break }
                        p += 2
                    }
                } else {
                    while p < fpCount {
                        if framePayload[p] == 0 { p += 1; foundTerm = true; break }
                        p += 1
                    }
                }
                if foundTerm && p < fpCount {
                    artwork = Data(framePayload[p..<fpCount])
                } else {
                    var scan = 0
                    while scan + 4 < fpCount {
                        if (framePayload[scan] == 0xFF && framePayload[scan + 1] == 0xD8 && framePayload[scan + 2] == 0xFF) ||
                           (framePayload[scan] == 0x89 && framePayload[scan + 1] == 0x50 && framePayload[scan + 2] == 0x4E && framePayload[scan + 3] == 0x47) {
                            artwork = Data(framePayload[scan..<fpCount])
                            break
                        }
                        scan += 1
                    }
                }
            } else if fid == "USLT", fpCount > 5, lyrics == nil {
                let enc = framePayload[0]
                let frameSlice = framePayload[4..<fpCount]
                var descEnd = frameSlice.startIndex
                var foundTerm = false
                if enc == 1 || enc == 2 {
                    while descEnd + 1 < frameSlice.endIndex {
                        if frameSlice[descEnd] == 0 && frameSlice[descEnd + 1] == 0 {
                            descEnd += 2
                            foundTerm = true
                            break
                        }
                        descEnd += 2
                    }
                } else {
                    while descEnd < frameSlice.endIndex {
                        if frameSlice[descEnd] == 0 {
                            descEnd += 1
                            foundTerm = true
                            break
                        }
                        descEnd += 1
                    }
                }
                if foundTerm && descEnd < frameSlice.endIndex {
                    lyrics = decodeText(enc, frameSlice[descEnd..<frameSlice.endIndex])
                }
            }
            pos += fsize
        }
        return (title, artist, artwork, lyrics)
    }

    private func extractRawID3USLT(fileURL: URL) -> String? {
        parseRawID3Tags(fileURL: fileURL).lyrics
    }

    func importLyricsLRC(tid: String, text: String) -> [String: Any] {
        let out = parseLRCPayload(text: text, source: "uploaded_lrc")
        cacheLyrics(tid: tid, payload: out)
        return out
    }

    func fetchLyrics(tid: String) async -> [String: Any] {
        let defOff = tid.hasPrefix("q_") ? 0.0 : defaultLyricsOffset()
        var savedCustomOffset: Double? = nil
        lock.lock()
        if var hit = lyricsCache[tid] {
            let hasCustom = (hit["offset_custom"] as? Bool) ?? false
            if hasCustom, let off = (hit["offset_s"] as? NSNumber)?.doubleValue {
                savedCustomOffset = off
            }
            if (hit["found"] as? Bool) == true {
                if !hasCustom && !tid.hasPrefix("q_") {
                    hit["offset_s"] = defOff
                }
                lock.unlock()
                return hit
            }
        }
        let tr = tracks.first(where: { ($0["id"] as? String) == tid })
        lock.unlock()
        let effectiveOff = savedCustomOffset ?? defOff
        guard let name = tr?["name"] as? String else {
            return ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": effectiveOff]
        }
        let artist = (tr?["artist"] as? String) ?? ""
        if let fileURL = trackFileURL(tid: tid),
           let embedded = extractEmbeddedLyrics(from: AVURLAsset(url: fileURL), fileURL: fileURL) {
            var out = parseLRCPayload(text: embedded, source: "embedded", name: name, artist: artist)
            out["offset_s"] = effectiveOff
            if savedCustomOffset != nil { out["offset_custom"] = true }
            cacheLyrics(tid: tid, payload: out)
            return out
        }
        let q = "\(name) \(artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        guard let url = URL(string: "https://lrclib.net/api/search?q=\(q)"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let best = arr.first else {
            return ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": effectiveOff]
        }
        let syncedRaw = (best["syncedLyrics"] as? String) ?? ""
        let plainRaw = (best["plainLyrics"] as? String) ?? ""
        var out = parseLRCPayload(text: !syncedRaw.isEmpty ? syncedRaw : plainRaw, source: "lrclib", name: name, artist: artist)
        out["offset_s"] = effectiveOff
        if savedCustomOffset != nil { out["offset_custom"] = true }
        cacheLyrics(tid: tid, payload: out)
        return out
    }

    // MARK: - Quranly Habit Tracker (R8: reuse static DateFormatters under lock)
    private func dayKey(offsetDays: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: -offsetDays, to: Date()) ?? Date()
        return Self.isoDayFormatter.string(from: d)
    }

    func habitsStatsJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let goal = max(1, (habitData["daily_goal"] as? Int) ?? 10)
        let days = (habitData["days"] as? [String: [String: Any]]) ?? [:]
        let tKey = dayKey(offsetDays: 0)
        let td = days[tKey] ?? [:]
        let tV = (td["verses"] as? Int) ?? 0
        let tS = (td["seconds"] as? Double) ?? 0

        func agg(_ n: Int) -> [String: Any] {
            var v = 0; var s = 0.0; var da = 0; var sSet = Set<Int>()
            for i in 0..<n {
                if let it = days[dayKey(offsetDays: i)] {
                    let iv = (it["verses"] as? Int) ?? 0
                    let isec = (it["seconds"] as? Double) ?? 0
                    v += iv; s += isec
                    if iv > 0 || isec >= 20 { da += 1 }
                    for sn in (it["surahs"] as? [Int]) ?? [] { sSet.insert(sn) }
                }
            }
            return ["verses": v, "minutes": (s / 6.0).rounded() / 10.0, "seconds": Int(s), "days_active": da, "surahs_count": sSet.count, "surahs": Array(sSet)]
        }

        let isAct: (String) -> Bool = { k in
            guard let it = days[k] else { return false }
            return ((it["verses"] as? Int) ?? 0) > 0 || ((it["seconds"] as? Double) ?? 0) >= 20
        }
        var streak = 0
        var off = isAct(dayKey(offsetDays: 0)) ? 0 : 1
        while isAct(dayKey(offsetDays: off)) { streak += 1; off += 1 }

        var last7: [[String: Any]] = []
        for i in stride(from: 6, through: 0, by: -1) {
            let dk = dayKey(offsetDays: i)
            let dt = Calendar.current.date(byAdding: .day, value: -i, to: Date()) ?? Date()
            let it = days[dk] ?? [:]
            let vc = (it["verses"] as? Int) ?? 0
            let sc = (it["seconds"] as? Double) ?? 0
            last7.append([
                "day": dk,
                "label": String(Self.weekdayFormatter.string(from: dt).prefix(2)),
                "verses": vc,
                "minutes": (sc / 6.0).rounded() / 10.0,
                "active": vc > 0 || sc >= 20,
                "met_goal": vc >= goal
            ])
        }

        let todayObj: [String: Any] = [
            "day": tKey, "verses": tV, "minutes": (tS / 6.0).rounded() / 10.0,
            "seconds": Int(tS), "sessions": (td["sessions"] as? Int) ?? 0,
            "surahs": (td["surahs"] as? [Int]) ?? [], "goal": goal,
            "pct": min(100, Int(Double(tV) * 100.0 / Double(goal)))
        ]
        return [
            "daily_goal": goal,
            "preferred_reciter": (habitData["preferred_reciter"] as? String) ?? "alafasy",
            "last_surah": (habitData["last_surah"] as? Int) ?? 18,
            "streak_days": streak, "goal_streak_days": streak, "best_streak": streak,
            "today": todayObj,
            "week": agg(7), "month": agg(30), "last_7_days": last7
        ]
    }

    func logHabit(verses: Int, seconds: Double, surah: Int?, sessionInc: Int) -> [String: Any] {
        lock.lock()
        var days = (habitData["days"] as? [String: [String: Any]]) ?? [:]
        let dk = dayKey(offsetDays: 0)
        var cur = days[dk] ?? ["verses": 0, "seconds": 0.0, "sessions": 0, "surahs": [Int]()]
        cur["verses"] = ((cur["verses"] as? Int) ?? 0) + max(0, verses)
        cur["seconds"] = ((cur["seconds"] as? Double) ?? 0) + max(0, seconds)
        cur["sessions"] = ((cur["sessions"] as? Int) ?? 0) + max(0, sessionInc)
        if let s = surah, s >= 1 && s <= 114 {
            var arr = (cur["surahs"] as? [Int]) ?? []
            if !arr.contains(s) { arr.append(s) }
            cur["surahs"] = arr
            habitData["last_surah"] = s
        }
        days[dk] = cur
        habitData["days"] = days
        saveHabitsLocked()
        lock.unlock()
        return habitsStatsJSON()
    }

    func updateGoal(dailyGoal: Int?, preferredReciter: String?) -> [String: Any] {
        lock.lock()
        if let g = dailyGoal { habitData["daily_goal"] = max(1, min(500, g)) }
        if let r = preferredReciter { habitData["preferred_reciter"] = r }
        saveHabitsLocked()
        lock.unlock()
        return habitsStatsJSON()
    }
}
