import AVFoundation
import Foundation

/// 100% Offline Quran Vault for CHARM-S3.
/// Bundles all 114 Surahs (all 6,236 verified Uthmani Arabic ayahs + Sahih International English translations)
/// directly inside the app bundle, plus pre-bundled starter recitations and a persistent on-device
/// offline audio cache so reading and reciting work seamlessly in Airplane Mode or on CHARM Wi-Fi.
final class QuranOfflineVault: @unchecked Sendable {
    static let shared = QuranOfflineVault()

    private let lock = NSLock()
    private let audioDir: URL
    private var loadedBundle = false
    private var chaptersCache: [[String: Any]] = []
    private var versesMapCache: [String: [[Any]]] = [:]

    private let lastSurahKey = "charm_quran_last_surah"
    private let lastReciterKey = "charm_quran_last_reciter"
    private let fontSizeKey = "charm_quran_arabic_font_pt"
    private let bookmarksKey = "charm_quran_bookmarks_v1"

    /// Pre-bundled Mishary Alafasy starter Surahs shipped inside `Resources/QuranAudio/`.
    static let bundledStarterSurahs: [Int] = [1, 67, 97, 103, 108, 109, 110, 111, 112, 113, 114]

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let root = docs.appendingPathComponent("CharmStudio", isDirectory: true)
        audioDir = root.appendingPathComponent("quran_audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
    }

    // MARK: - Bundled 114-Surah Uthmani Text & Translation (Zero Internet)

    private func ensureLoadedLocked() {
        guard !loadedBundle else { return }
        loadedBundle = true
        let candidateURLs: [URL?] = [
            Bundle.main.url(forResource: "quran_offline", withExtension: "json"),
            Bundle.main.resourceURL?.appendingPathComponent("quran_offline.json")
        ]
        var loadedData: Data? = nil
        for u in candidateURLs.compactMap({ $0 }) {
            if let d = try? Data(contentsOf: u), !d.isEmpty {
                loadedData = d
                break
            }
        }
        guard let data = loadedData,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if let rawCh = root["chapters"] as? [[String: Any]] {
            chaptersCache = rawCh.compactMap { c in
                guard let n = (c["n"] as? NSNumber)?.intValue ?? (c["number"] as? Int) else { return nil }
                return [
                    "number": n,
                    "name_simple": (c["s"] as? String) ?? (c["name_simple"] as? String) ?? "Surah \(n)",
                    "name_arabic": (c["a"] as? String) ?? (c["name_arabic"] as? String) ?? "",
                    "translated_name": (c["t"] as? String) ?? (c["translated_name"] as? String) ?? "",
                    "verses_count": (c["v"] as? NSNumber)?.intValue ?? (c["verses_count"] as? Int) ?? 0,
                    "revelation_place": (c["p"] as? String) ?? (c["revelation_place"] as? String) ?? "makkah",
                    "bismillah_pre": (c["b"] as? Bool) ?? (n != 1 && n != 9)
                ]
            }
            .sorted { (($0["number"] as? Int) ?? 0) < (($1["number"] as? Int) ?? 0) }
        }
        if let rawVerses = root["verses"] as? [String: [[Any]]] {
            versesMapCache = rawVerses
        }
    }

    func allChaptersJSON() -> [[String: Any]] {
        lock.lock()
        ensureLoadedLocked()
        let out = chaptersCache
        lock.unlock()
        return out
    }

    func chapterMeta(surah: Int) -> [String: Any]? {
        let clamped = max(1, min(114, surah))
        lock.lock()
        ensureLoadedLocked()
        let hit = chaptersCache.first(where: { ($0["number"] as? Int) == clamped })
        lock.unlock()
        return hit
    }

    func surahVersesPayload(surah: Int) -> [String: Any] {
        let clamped = max(1, min(114, surah))
        lock.lock()
        ensureLoadedLocked()
        let meta = chaptersCache.first(where: { ($0["number"] as? Int) == clamped })
        let rawArr = versesMapCache[String(clamped)] ?? []
        lock.unlock()

        var mapped: [[String: Any]] = []
        mapped.reserveCapacity(rawArr.count)
        for item in rawArr {
            guard item.count >= 2 else { continue }
            let vnum = (item[0] as? NSNumber)?.intValue ?? (mapped.count + 1)
            let ar = (item[1] as? String) ?? ""
            let tr = item.count >= 3 ? ((item[2] as? String) ?? "") : ""
            mapped.append([
                "number": vnum,
                "verse_key": "\(clamped):\(vnum)",
                "arabic": ar,
                "translation": tr
            ])
        }

        return [
            "number": clamped,
            "surah": clamped,
            "name_simple": (meta?["name_simple"] as? String) ?? "Surah \(clamped)",
            "name_arabic": (meta?["name_arabic"] as? String) ?? "",
            "translated_name": (meta?["translated_name"] as? String) ?? "",
            "revelation_place": (meta?["revelation_place"] as? String) ?? "makkah",
            "verses_count": mapped.count,
            "bismillah_pre": (meta?["bismillah_pre"] as? Bool) ?? (clamped != 1 && clamped != 9),
            "verses": mapped,
            "offline": true
        ]
    }

    // MARK: - Offline Audio Resolution (Downloaded Cache + Bundled Starter Pack)

    func bundledAudioURL(surah: Int, reciter: String) -> URL? {
        let stem = String(format: "%@_%03d", reciter, surah)
        let fname = "\(stem).mp3"
        if let folderURL = Bundle.main.resourceURL?.appendingPathComponent("QuranAudio", isDirectory: true).appendingPathComponent(fname),
           FileManager.default.fileExists(atPath: folderURL.path) {
            return folderURL
        }
        if let u = Bundle.main.url(forResource: stem, withExtension: "mp3", subdirectory: "QuranAudio") {
            return u
        }
        if let u = Bundle.main.url(forResource: stem, withExtension: "mp3") {
            return u
        }
        return nil
    }

    func downloadedAudioURL(surah: Int, reciter: String) -> URL? {
        let stem = String(format: "%@_%03d", reciter, surah)
        for ext in ["mp3", "m4a", "wav"] {
            let u = audioDir.appendingPathComponent("\(stem).\(ext)")
            if FileManager.default.fileExists(atPath: u.path),
               let sz = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.intValue,
               sz > 4096 {
                return u
            }
        }
        return nil
    }

    /// Returns a local offline audio URL for the exact requested reciter (downloaded first, then bundled).
    func exactLocalAudioURL(surah: Int, reciter: String) -> URL? {
        if let dl = downloadedAudioURL(surah: surah, reciter: reciter) {
            return dl
        }
        return bundledAudioURL(surah: surah, reciter: reciter)
    }

    /// Fallback when offline and the selected reciter isn't cached yet: returns any saved offline reciter for this Surah.
    func fallbackAnyLocalAudioURL(surah: Int) -> (url: URL, reciter: QuranReciterOption)? {
        for rec in QuranReciterOption.all {
            if let u = exactLocalAudioURL(surah: surah, reciter: rec.id) {
                return (u, rec)
            }
        }
        return nil
    }

    func isDownloaded(surah: Int, reciter: String) -> Bool {
        downloadedAudioURL(surah: surah, reciter: reciter) != nil
    }

    func isBundled(surah: Int, reciter: String) -> Bool {
        bundledAudioURL(surah: surah, reciter: reciter) != nil
    }

    func hasOfflineAudio(surah: Int, reciter: String) -> Bool {
        exactLocalAudioURL(surah: surah, reciter: reciter) != nil
    }

    func offlineSurahNumbers(reciter: String) -> Set<Int> {
        var set = Set<Int>()
        for s in Self.bundledStarterSurahs {
            if bundledAudioURL(surah: s, reciter: reciter) != nil {
                set.insert(s)
            }
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey]) {
            let prefix = "\(reciter)_"
            for f in files {
                let name = f.deletingPathExtension().lastPathComponent
                guard name.hasPrefix(prefix) else { continue }
                if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, sz > 4096,
                   let num = Int(name.dropFirst(prefix.count)), (1...114).contains(num) {
                    set.insert(num)
                }
            }
        }
        return set
    }

    func downloadedCount() -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.filter { f in
            ((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 4096
        }.count
    }

    func offlineAudioUsedMB() -> Double {
        guard let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for f in files {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(sz)
            }
        }
        return Double(sum) / (1024.0 * 1024.0)
    }

    func audioDurationSeconds(for url: URL) -> Double {
        if let af = try? AVAudioFile(forReading: url), af.processingFormat.sampleRate >= 8000, af.length > 0 {
            let secs = Double(af.length) / af.processingFormat.sampleRate
            if secs.isFinite && secs > 0.5 { return (secs * 10).rounded() / 10 }
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let cmDur = asset.duration
        if cmDur.isNumeric && cmDur.seconds.isFinite && cmDur.seconds > 0.5 {
            return (cmDur.seconds * 10).rounded() / 10
        }
        return 0.0
    }

    // MARK: - Download, Import & Manage Offline Audio

    func downloadSurahAudio(surah: Int, reciter: QuranReciterOption) async -> URL? {
        let clamped = max(1, min(114, surah))
        if let existing = exactLocalAudioURL(surah: clamped, reciter: reciter.id) {
            return existing
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 14
        cfg.timeoutIntervalForResource = 120
        cfg.allowsCellularAccess = true
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let dstURL = audioDir.appendingPathComponent(String(format: "%@_%03d.mp3", reciter.id, clamped))
        let tmpURL = audioDir.appendingPathComponent(String(format: "%@_%03d.tmp.%@.mp3", reciter.id, clamped, UUID().uuidString))

        for urlStr in reciter.mp3URLs(surah: clamped) {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("CHARM-S3/2.0", forHTTPHeaderField: "User-Agent")
            do {
                let (dlTmp, resp) = try await session.download(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    try? FileManager.default.removeItem(at: dlTmp)
                    continue
                }
                let sz = (try? FileManager.default.attributesOfItem(atPath: dlTmp.path)[.size] as? NSNumber)?.intValue ?? 0
                guard sz > 4096 else {
                    try? FileManager.default.removeItem(at: dlTmp)
                    continue
                }
                try? FileManager.default.removeItem(at: tmpURL)
                try FileManager.default.moveItem(at: dlTmp, to: tmpURL)
                try? FileManager.default.removeItem(at: dstURL)
                try FileManager.default.moveItem(at: tmpURL, to: dstURL)
                return dstURL
            } catch {
                try? FileManager.default.removeItem(at: tmpURL)
                continue
            }
        }
        return nil
    }

    func importCustomSurahAudio(from srcURL: URL, surah: Int, reciter: String) -> URL? {
        let clamped = max(1, min(114, surah))
        let rawExt = srcURL.pathExtension.lowercased()
        let ext = ["mp3", "m4a", "wav"].contains(rawExt) ? rawExt : "mp3"
        let dstURL = audioDir.appendingPathComponent(String(format: "%@_%03d.%@", reciter, clamped, ext))
        deleteDownloadedAudio(surah: clamped, reciter: reciter)
        do {
            try FileManager.default.copyItem(at: srcURL, to: dstURL)
            let sz = (try? FileManager.default.attributesOfItem(atPath: dstURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if sz > 4096 { return dstURL }
            try? FileManager.default.removeItem(at: dstURL)
        } catch {
            if let d = try? Data(contentsOf: srcURL), d.count > 4096 {
                try? d.write(to: dstURL, options: .atomic)
                return dstURL
            }
        }
        return nil
    }

    func deleteDownloadedAudio(surah: Int, reciter: String) {
        let stem = String(format: "%@_%03d", reciter, surah)
        for ext in ["mp3", "m4a", "wav"] {
            try? FileManager.default.removeItem(at: audioDir.appendingPathComponent("\(stem).\(ext)"))
        }
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_q_\(surah)_\(reciter).wav")
        )
    }

    func deleteAllDownloadedAudio() {
        if let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    // MARK: - Reading Position, Font Size & Bookmarks (100% Offline)

    func saveLastRead(surah: Int, reciter: String) {
        UserDefaults.standard.set(max(1, min(114, surah)), forKey: lastSurahKey)
        UserDefaults.standard.set(reciter, forKey: lastReciterKey)
    }

    func lastReadSurah() -> Int {
        let v = UserDefaults.standard.integer(forKey: lastSurahKey)
        return (1...114).contains(v) ? v : 1
    }

    func lastReadReciter() -> String {
        let r = UserDefaults.standard.string(forKey: lastReciterKey) ?? "alafasy"
        return QuranReciterOption.all.contains(where: { $0.id == r }) ? r : "alafasy"
    }

    func savedArabicFontSize() -> Double {
        let v = UserDefaults.standard.double(forKey: fontSizeKey)
        return v >= 18 && v <= 40 ? v : 25.0
    }

    func setArabicFontSize(_ size: Double) {
        UserDefaults.standard.set(max(18.0, min(40.0, size)), forKey: fontSizeKey)
    }

    func bookmarkedVerseKeys() -> [String] {
        (UserDefaults.standard.stringArray(forKey: bookmarksKey)) ?? []
    }

    @discardableResult
    func toggleBookmark(verseKey: String) -> [String] {
        var list = bookmarkedVerseKeys()
        if let idx = list.firstIndex(of: verseKey) {
            list.remove(at: idx)
        } else {
            list.insert(verseKey, at: 0)
            if list.count > 40 { list = Array(list.prefix(40)) }
        }
        UserDefaults.standard.set(list, forKey: bookmarksKey)
        return list
    }
}
