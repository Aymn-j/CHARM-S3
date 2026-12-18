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
    private let musicDir: URL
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
            self.seek(to: ev.positionTime)
            return .success
        }
    }

    private func resumeFromRemote() {
        lock.lock()
        if let fp = filePlayer, !fp.isPlaying { fp.play(); isPaused = false; isPlaying = true }
        else if let sp = streamPlayer, isPaused { sp.play(); isPaused = false; isPlaying = true }
        lock.unlock()
        updateNowPlayingInfo()
    }

    private func pauseFromRemote() {
        lock.lock()
        if let fp = filePlayer, fp.isPlaying { fp.pause(); isPaused = true; isPlaying = false }
        else if let sp = streamPlayer, !isPaused { sp.pause(); isPaused = true; isPlaying = false }
        lock.unlock()
        updateNowPlayingInfo()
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
        }
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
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
            if let tid, let imgData = self?.coverData(tid: tid), let img = UIImage(data: imgData) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func loadAll() {
        if let d = try? Data(contentsOf: libURL),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            tracks = (j["tracks"] as? [[String: Any]]) ?? []
            playlists = (j["playlists"] as? [[String: Any]]) ?? []
            activePlaylistId = (j["active_playlist_id"] as? String) ?? "p_default"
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
        if let d = try? JSONSerialization.data(withJSONObject: payload) {
            try? d.write(to: libURL, options: .atomic)
        }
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

        var durS: Double = max(1.0, Double(fileData.count) / 16000.0)
        var hasCover = false
        let stemName = (filename as NSString).deletingPathExtension
        var finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var finalArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let usedFallbackName = finalName.isEmpty || finalName == stemName
        let usedFallbackArtist = finalArtist.isEmpty || finalArtist == "iPhone Library" || finalArtist == "Local" || finalArtist == "—"
        if finalName.isEmpty { finalName = stemName }
        if finalArtist.isEmpty { finalArtist = "iPhone Library" }

        // Extract real duration, embedded ID3/MP4 Title, Artist, Cover Art & Synced Lyrics via AVURLAsset
        let asset = AVURLAsset(url: dstURL)
        let cmDur = asset.duration
        if cmDur.isNumeric && cmDur.seconds.isFinite && cmDur.seconds > 0.5 {
            durS = (cmDur.seconds * 10).rounded() / 10
        }
        for item in asset.commonMetadata {
            if item.commonKey == .commonKeyArtwork, let imgData = item.dataValue {
                try? imgData.write(to: coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)
                hasCover = true
            } else if item.commonKey == .commonKeyTitle, usedFallbackName,
                      let t = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                finalName = t
            } else if item.commonKey == .commonKeyArtist, usedFallbackArtist,
                      let a = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
                finalArtist = a
            }
        }
        if let embeddedRaw = extractEmbeddedLyrics(from: asset, fileURL: dstURL) {
            let parsed = parseLRCPayload(text: embeddedRaw, source: "embedded", name: finalName, artist: finalArtist)
            cacheLyrics(tid: tid, payload: parsed)
        }

        let track: [String: Any] = [
            "id": tid,
            "name": finalName,
            "artist": finalArtist,
            "ext": ext,
            "duration_s": durS,
            "bytes": fileData.count,
            "fav": false,
            "has_cover": hasCover,
            "is_video": isVideo,
            "created_at": Int(Date().timeIntervalSince1970)
        ]

        lock.lock()
        tracks.append(track)
        let targetPid = playlists.contains(where: { ($0["id"] as? String) == playlistId }) ? playlistId : activePlaylistId
        if let pi = playlists.firstIndex(where: { ($0["id"] as? String) == targetPid }) {
            var ids = (playlists[pi]["track_ids"] as? [String]) ?? []
            ids.append(tid)
            playlists[pi]["track_ids"] = ids
        }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return (track, lib)
    }

    func saveTrackCover(tid: String, data: Data) -> [String: Any] {
        try? data.write(to: coversDir.appendingPathComponent("\(tid).jpg"), options: .atomic)
        lock.lock()
        if let idx = tracks.firstIndex(where: { ($0["id"] as? String) == tid }) {
            tracks[idx]["has_cover"] = true
            saveLibraryLocked()
        }
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
        return lib
    }

    func coverData(tid: String) -> Data? {
        try? Data(contentsOf: coversDir.appendingPathComponent("\(tid).jpg"))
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
        lock.lock()
        tracks.removeAll { ($0["id"] as? String) == tid }
        for i in playlists.indices {
            var ids = (playlists[i]["track_ids"] as? [String]) ?? []
            ids.removeAll { $0 == tid }
            playlists[i]["track_ids"] = ids
        }
        saveLibraryLocked()
        let lib = ["tracks": tracks, "playlists": playlists, "active_playlist_id": activePlaylistId] as [String: Any]
        lock.unlock()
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

    func playLocalFileURL(_ url: URL, title: String, artist: String = "Lecture", trackId: String? = nil, volume: Int? = nil) -> Bool {
        stopAll()
        configureAudioSession()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.isMeteringEnabled = true
            let vol = volume ?? volumePct
            volumePct = max(0, min(100, vol))
            p.volume = Float(volumePct) / 100.0
            p.prepareToPlay()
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
    func playLocalTrack(tid: String, volume: Int?) -> Bool {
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
            fp.currentTime = max(0, min(fp.duration, seconds))
        } else if let sp = streamPlayer {
            sp.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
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
    /// audio track (MP3, M4A, WhatsApp audio, FLAC, AAC, WAV, MP4).
    /// Using canonical 24 kHz mono WAV strips embedded ID3v2 album art (eliminating MP3 cover-art clicks!)
    /// and hits the ESP32-S3's zero-math 1:1 WAV fast path — identical to our rock-solid Voice Note pipeline!
    func espStreamData(tid: String, startSeconds: Double = 0) -> (Data, String)? {
        guard let srcURL = trackFileURL(tid: tid) else { return nil }
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_\(tid).wav")
        var fullWav: Data? = nil
        if FileManager.default.fileExists(atPath: cacheURL.path),
           let cached = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
           cached.count > 100 {
            fullWav = cached
        } else {
            try? FileManager.default.removeItem(at: cacheURL)
            do {
                try transcodeToWav24k(srcURL: srcURL, dstURL: cacheURL)
                if let d = try? Data(contentsOf: cacheURL, options: .mappedIfSafe), d.count > 100 {
                    fullWav = d
                }
            } catch {}
            if fullWav == nil,
               srcURL.pathExtension.lowercased() == "wav",
               let d = try? Data(contentsOf: srcURL, options: .mappedIfSafe), d.count > 100 {
                fullWav = d
            }
        }
        guard let wav = fullWav else { return nil }
        if startSeconds > 0.15 && wav.count > 44 + 4800 {
            let pcmTotal = wav.count - 44
            let rawOff = Int(startSeconds * 24000.0) * 2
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

    /// Transcodes any iOS-readable audio (M4A, AAC, FLAC, MP4, CAF, WAV, WhatsApp audio) to a guaranteed
    /// canonical 44-byte RIFF/WAVE 24 kHz 16-bit mono PCM file that the ESP32-S3 plays directly.
    private func transcodeToWav24k(srcURL: URL, dstURL: URL) throws {
        var pcmBytes = Data()
        if let inFile = try? AVAudioFile(forReading: srcURL),
           let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
           let converter = AVAudioConverter(from: inFile.processingFormat, to: outFmt),
           let inBuf = AVAudioPCMBuffer(pcmFormat: inFile.processingFormat, frameCapacity: 8192),
           let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: 8192) {
            var eof = false
            while !eof {
                outBuf.frameLength = 0
                var err: NSError?
                let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
                    do {
                        inBuf.frameLength = 0
                        try inFile.read(into: inBuf)
                        if inBuf.frameLength == 0 {
                            eof = true
                            outStatus.pointee = .endOfStream
                            return nil
                        }
                        outStatus.pointee = .haveData
                        return inBuf
                    } catch {
                        eof = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                }
                if outBuf.frameLength > 0, let ch0 = outBuf.int16ChannelData?[0] {
                    pcmBytes.append(Data(bytes: ch0, count: Int(outBuf.frameLength) * 2))
                }
                if status == .endOfStream || status == .error { break }
            }
        }

        // Fallback via AVAssetReader for tricky M4A / MP4 / WhatsApp containers
        if pcmBytes.isEmpty {
            let asset = AVURLAsset(url: srcURL)
            if let track = asset.tracks(withMediaType: .audio).first,
               let reader = try? AVAssetReader(asset: asset) {
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 24000,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                if reader.canAdd(output) {
                    reader.add(output)
                    reader.startReading()
                    while reader.status == .reading, let sbuf = output.copyNextSampleBuffer() {
                        if let block = CMSampleBufferGetDataBuffer(sbuf) {
                            let len = CMBlockBufferGetDataLength(block)
                            if len > 0 {
                                var chunk = Data(count: len)
                                _ = chunk.withUnsafeMutableBytes { ptr in
                                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: ptr.baseAddress!)
                                }
                                pcmBytes.append(chunk)
                            }
                        }
                    }
                }
            }
        }
        guard !pcmBytes.isEmpty else { return }

        var wav = Data(capacity: 44 + pcmBytes.count)
        let dataSize = UInt32(min(pcmBytes.count, Int(UInt32.max - 36)))
        let chunkSize = UInt32(36 + dataSize)
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        wav.append(Data("RIFF".utf8)); appendLE32(chunkSize); wav.append(Data("WAVEfmt ".utf8))
        appendLE32(16); appendLE16(1); appendLE16(1); appendLE32(24000); appendLE32(48000); appendLE16(2); appendLE16(16)
        wav.append(Data("data".utf8)); appendLE32(dataSize)
        wav.append(pcmBytes)
        try wav.write(to: dstURL, options: .atomic)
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
        sleepUntilTs = minutes > 0 ? (Date().timeIntervalSince1970 + Double(minutes * 60)) : 0
        lock.unlock()
    }

    func stopAll() {
        lock.lock()
        filePlayer?.stop()
        filePlayer = nil
        streamPlayer?.pause()
        streamPlayer = nil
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
            lock.unlock()
            stopAll()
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
        let all = Self.defaultRadioStations + customStations
        lock.unlock()
        return (st, all)
    }

    func deleteCustomStation(id: String) -> [[String: Any]] {
        lock.lock()
        customStations.removeAll { ($0["id"] as? String) == id }
        if let d = try? JSONSerialization.data(withJSONObject: customStations) { try? d.write(to: radioURL, options: .atomic) }
        let all = Self.defaultRadioStations + customStations
        lock.unlock()
        return all
    }

    // MARK: - Lyrics (Embedded ID3/MP4 offline + persisted disk cache + LRCLIB lookup + custom LRC upload + offset)
    private func saveLyricsCacheLocked() {
        if let d = try? JSONSerialization.data(withJSONObject: lyricsCache) {
            try? d.write(to: lyricsCacheURL, options: .atomic)
        }
    }

    func cacheLyrics(tid: String, payload: [String: Any]) {
        lock.lock()
        lyricsCache[tid] = payload
        saveLyricsCacheLocked()
        lock.unlock()
    }

    func updateLyricsOffset(tid: String, offsetS: Double) -> [String: Any] {
        lock.lock()
        var cur = lyricsCache[tid] ?? ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": 0.0]
        cur["offset_s"] = offsetS
        lyricsCache[tid] = cur
        saveLyricsCacheLocked()
        lock.unlock()
        return cur
    }

    private func parseLRCPayload(text: String, source: String, name: String = "", artist: String = "") -> [String: Any] {
        var lines: [[String: Any]] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[") else { continue }
            var cursor = trimmed.startIndex
            var stamps: [Double] = []
            while cursor < trimmed.endIndex, trimmed[cursor] == "[" {
                guard let rb = trimmed[cursor...].firstIndex(of: "]") else { break }
                let inside = String(trimmed[trimmed.index(after: cursor)..<rb])
                let parts = inside.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
                    stamps.append(((m * 60 + s) * 100).rounded() / 100)
                }
                cursor = trimmed.index(after: rb)
            }
            let lyricText = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)
            if !lyricText.isEmpty {
                for ts in stamps {
                    lines.append(["t": ts, "text": lyricText])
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

    /// Pure-Swift ID3v2.3 / ID3v2.4 USLT frame reader so embedded synced lyrics ALWAYS load 100% offline.
    private func extractRawID3USLT(fileURL: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fh.close() }
        guard let hdr = try? fh.read(upToCount: 10), hdr.count == 10 else { return nil }
        let b = [UInt8](hdr)
        guard b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return nil } // "ID3"
        let major = b[3]
        guard major == 3 || major == 4 else { return nil }
        let tagSize = (Int(b[6] & 0x7F) << 21) | (Int(b[7] & 0x7F) << 14) | (Int(b[8] & 0x7F) << 7) | Int(b[9] & 0x7F)
        let readCap = min(tagSize, 4 * 1024 * 1024)
        guard readCap > 10, let body = try? fh.read(upToCount: readCap) else { return nil }
        let bytes = [UInt8](body)
        var pos = 0
        while pos + 10 <= bytes.count {
            if bytes[pos] == 0 { break }
            let fid = String(bytes: bytes[pos..<(pos + 4)], encoding: .ascii) ?? ""
            let fsize: Int
            if major == 4 {
                fsize = (Int(bytes[pos + 4] & 0x7F) << 21) | (Int(bytes[pos + 5] & 0x7F) << 14) | (Int(bytes[pos + 6] & 0x7F) << 7) | Int(bytes[pos + 7] & 0x7F)
            } else {
                fsize = (Int(bytes[pos + 4]) << 24) | (Int(bytes[pos + 5]) << 16) | (Int(bytes[pos + 6]) << 8) | Int(bytes[pos + 7])
            }
            pos += 10
            if fsize <= 0 || pos + fsize > bytes.count { break }
            if fid == "USLT", fsize > 5 {
                let enc = bytes[pos]
                let frameSlice = bytes[(pos + 4)..<(pos + fsize)] // skip 1B encoding + 3B lang
                var descEnd = frameSlice.startIndex
                if enc == 1 || enc == 2 {
                    while descEnd + 1 < frameSlice.endIndex {
                        if frameSlice[descEnd] == 0 && frameSlice[descEnd + 1] == 0 {
                            descEnd += 2
                            break
                        }
                        descEnd += 2
                    }
                } else {
                    while descEnd < frameSlice.endIndex {
                        if frameSlice[descEnd] == 0 {
                            descEnd += 1
                            break
                        }
                        descEnd += 1
                    }
                }
                if descEnd < frameSlice.endIndex {
                    let payloadData = Data(frameSlice[descEnd..<frameSlice.endIndex])
                    let decoded: String?
                    switch enc {
                    case 0: decoded = String(data: payloadData, encoding: .isoLatin1)
                    case 1: decoded = String(data: payloadData, encoding: .utf16)
                    case 2: decoded = String(data: payloadData, encoding: .utf16BigEndian)
                    default: decoded = String(data: payloadData, encoding: .utf8)
                    }
                    if let txt = decoded, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return txt
                    }
                }
            }
            pos += fsize
        }
        return nil
    }

    func importLyricsLRC(tid: String, text: String) -> [String: Any] {
        let out = parseLRCPayload(text: text, source: "uploaded_lrc")
        cacheLyrics(tid: tid, payload: out)
        return out
    }

    func fetchLyrics(tid: String) async -> [String: Any] {
        lock.lock()
        if let hit = lyricsCache[tid] { lock.unlock(); return hit }
        let tr = tracks.first(where: { ($0["id"] as? String) == tid })
        lock.unlock()
        guard let name = tr?["name"] as? String else {
            return ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": 0]
        }
        let artist = (tr?["artist"] as? String) ?? ""
        // 1) Check embedded lyrics directly inside the audio file first (100% offline!)
        if let fileURL = trackFileURL(tid: tid),
           let embedded = extractEmbeddedLyrics(from: AVURLAsset(url: fileURL), fileURL: fileURL) {
            let out = parseLRCPayload(text: embedded, source: "embedded", name: name, artist: artist)
            cacheLyrics(tid: tid, payload: out)
            return out
        }
        // 2) Online LRCLIB fallback when no embedded lyrics exist
        let q = "\(name) \(artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        guard let url = URL(string: "https://lrclib.net/api/search?q=\(q)"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let best = arr.first else {
            return ["found": false, "synced": false, "lines": [[String: Any]](), "plain": "", "offset_s": 0]
        }
        let syncedRaw = (best["syncedLyrics"] as? String) ?? ""
        let plainRaw = (best["plainLyrics"] as? String) ?? ""
        let out = parseLRCPayload(text: !syncedRaw.isEmpty ? syncedRaw : plainRaw, source: "lrclib", name: name, artist: artist)
        cacheLyrics(tid: tid, payload: out)
        return out
    }

    // MARK: - Quranly Habit Tracker
    private func dayKey(offsetDays: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: -offsetDays, to: Date()) ?? Date()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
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

        let df = DateFormatter()
        df.dateFormat = "EE"
        var last7: [[String: Any]] = []
        for i in stride(from: 6, through: 0, by: -1) {
            let dk = dayKey(offsetDays: i)
            let dt = Calendar.current.date(byAdding: .day, value: -i, to: Date()) ?? Date()
            let it = days[dk] ?? [:]
            let vc = (it["verses"] as? Int) ?? 0
            let sc = (it["seconds"] as? Double) ?? 0
            last7.append([
                "day": dk,
                "label": String(df.string(from: dt).prefix(2)),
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
