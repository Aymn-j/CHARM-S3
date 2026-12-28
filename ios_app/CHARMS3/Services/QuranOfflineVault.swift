import AVFoundation
import Foundation

/// 100% Offline Quran Vault for CHARM-S3.
/// Bundles all 114 Surahs (all 6,236 verified Uthmani Arabic ayahs + Sahih International English translations)
/// plus 11 pre-bundled Mishary Alafasy recitations and an atomic, corruption-proof offline audio cache.
final class QuranOfflineVault: @unchecked Sendable {
    static let shared = QuranOfflineVault()

    private let lock = NSLock()
    private let audioDir: URL
    private var loadedBundle = false
    private var chaptersCache: [[String: Any]] = []
    private var versesMapCache: [String: [[Any]]] = [:]
    private var inFlightDownloads: [String: Task<URL?, Never>] = [:]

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

    private func sanitizedReciterId(_ raw: String) -> String {
        let cleaned = raw.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" }
        return cleaned.isEmpty ? "alafasy" : cleaned
    }

    /// Strict header + AVAudioFile validation so captive-portal HTML error pages can NEVER poison the offline cache!
    func isValidAudioFile(at url: URL) -> Bool {
        guard let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
              sz > 4096 else {
            return false
        }
        guard let fh = try? FileHandle(forReadingFrom: url),
              let hdr = try? fh.read(upToCount: 16) else {
            return false
        }
        try? fh.close()
        if hdr.count >= 4 {
            // Reject HTML / XML / JSON captive portal responses immediately
            if let prefix = String(data: hdr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               prefix.hasPrefix("<") || prefix.hasPrefix("{") || prefix.hasPrefix("http") {
                return false
            }
            let isId3 = hdr[0] == 0x49 && hdr[1] == 0x44 && hdr[2] == 0x33
            let isMpegSync = hdr[0] == 0xFF && (hdr[1] & 0xE0) == 0xE0
            let isRiff = hdr[0] == 0x52 && hdr[1] == 0x49 && hdr[2] == 0x46 && hdr[3] == 0x46
            let isMp4 = hdr.count >= 8 && hdr[4] == 0x66 && hdr[5] == 0x74 && hdr[6] == 0x79 && hdr[7] == 0x70
            if isId3 || isMpegSync || isRiff || isMp4 {
                return true
            }
        }
        if let af = try? AVAudioFile(forReading: url), af.length > 0 {
            return true
        }
        return false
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

    /// Scans all 114 bundled Surahs + bundled/downloaded audio files and auto-removes any corrupt downloads.
    func verifyOfflineIntegrity() -> (surahs: Int, verses: Int, validAudioCount: Int, corruptAudioRemoved: Int) {
        lock.lock()
        ensureLoadedLocked()
        let chCount = chaptersCache.count
        let vCount = versesMapCache.values.reduce(0) { $0 + $1.count }
        lock.unlock()

        var validAudio = 0
        var corruptRemoved = 0
        for s in Self.bundledStarterSurahs {
            if let u = bundledAudioURL(surah: s, reciter: "alafasy"), isValidAudioFile(at: u) {
                validAudio += 1
            }
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: nil) {
            for f in files {
                if f.lastPathComponent.contains(".tmp.") {
                    try? FileManager.default.removeItem(at: f)
                    continue
                }
                if isValidAudioFile(at: f) {
                    validAudio += 1
                } else {
                    try? FileManager.default.removeItem(at: f)
                    corruptRemoved += 1
                }
            }
        }
        return (chCount, vCount, validAudio, corruptRemoved)
    }

    // MARK: - Offline Audio Resolution (Downloaded Cache + Bundled Starter Pack)

    func bundledAudioURL(surah: Int, reciter: String) -> URL? {
        let rec = sanitizedReciterId(reciter)
        let stem = String(format: "%@_%03d", rec, surah)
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
        let rec = sanitizedReciterId(reciter)
        let stem = String(format: "%@_%03d", rec, surah)
        for ext in ["mp3", "m4a", "wav"] {
            let u = audioDir.appendingPathComponent("\(stem).\(ext)")
            if FileManager.default.fileExists(atPath: u.path) {
                if isValidAudioFile(at: u) {
                    return u
                } else {
                    try? FileManager.default.removeItem(at: u)
                }
            }
        }
        return nil
    }

    func exactLocalAudioURL(surah: Int, reciter: String) -> URL? {
        if let dl = downloadedAudioURL(surah: surah, reciter: reciter) {
            return dl
        }
        return bundledAudioURL(surah: surah, reciter: reciter)
    }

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
        let rec = sanitizedReciterId(reciter)
        var set = Set<Int>()
        for s in Self.bundledStarterSurahs {
            if bundledAudioURL(surah: s, reciter: rec) != nil {
                set.insert(s)
            }
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey]) {
            let prefix = "\(rec)_"
            for f in files where !f.lastPathComponent.contains(".tmp.") {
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
            !f.lastPathComponent.contains(".tmp.") &&
            ((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 4096
        }.count
    }

    func offlineAudioUsedMB() -> Double {
        guard let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for f in files where !f.lastPathComponent.contains(".tmp.") {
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

    // MARK: - Coalesced, Validated, Atomic Download & Custom Import

    func downloadSurahAudio(surah: Int, reciter: QuranReciterOption) async -> URL? {
        let clamped = max(1, min(114, surah))
        let recId = sanitizedReciterId(reciter.id)
        if let existing = exactLocalAudioURL(surah: clamped, reciter: recId) {
            return existing
        }

        let key = "\(recId)_\(clamped)"
        lock.lock()
        if let existingTask = inFlightDownloads[key] {
            lock.unlock()
            return await existingTask.value
        }
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            defer {
                self.lock.lock()
                self.inFlightDownloads.removeValue(forKey: key)
                self.lock.unlock()
            }
            return await self.performValidatedDownload(surah: clamped, reciter: reciter, recId: recId)
        }
        inFlightDownloads[key] = task
        lock.unlock()
        return await task.value
    }

    private func performValidatedDownload(surah: Int, reciter: QuranReciterOption, recId: String) async -> URL? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 14
        cfg.timeoutIntervalForResource = 120
        cfg.allowsCellularAccess = true
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let dstURL = audioDir.appendingPathComponent(String(format: "%@_%03d.mp3", recId, surah))

        for urlStr in reciter.mp3URLs(surah: surah) {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("CHARM-S3/2.0", forHTTPHeaderField: "User-Agent")
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(String(format: "quran_dl_%@_%03d_%@.mp3", recId, surah, UUID().uuidString))
            do {
                let (dlTmp, resp) = try await session.download(for: req)
                defer {
                    try? FileManager.default.removeItem(at: dlTmp)
                    try? FileManager.default.removeItem(at: tmpURL)
                }
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continue
                }
                let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if ct.hasPrefix("text/") || ct.contains("html") || ct.contains("json") {
                    continue
                }
                let sz = (try? FileManager.default.attributesOfItem(atPath: dlTmp.path)[.size] as? NSNumber)?.intValue ?? 0
                if http.expectedContentLength > 0 && Int64(sz) < http.expectedContentLength {
                    continue
                }
                try FileManager.default.moveItem(at: dlTmp, to: tmpURL)
                guard isValidAudioFile(at: tmpURL) else { continue }

                if FileManager.default.fileExists(atPath: dstURL.path) {
                    _ = try FileManager.default.replaceItemAt(dstURL, withItemAt: tmpURL)
                } else {
                    try FileManager.default.moveItem(at: tmpURL, to: dstURL)
                }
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
        let recId = sanitizedReciterId(reciter)
        let rawExt = srcURL.pathExtension.lowercased()
        guard ["mp3", "m4a", "wav"].contains(rawExt) else { return nil }
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quran_imp_\(UUID().uuidString).\(rawExt)")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        do {
            try FileManager.default.copyItem(at: srcURL, to: tmpURL)
        } catch {
            return nil
        }
        guard isValidAudioFile(at: tmpURL) else { return nil }

        let dstURL = audioDir.appendingPathComponent(String(format: "%@_%03d.%@", recId, clamped, rawExt))
        do {
            if FileManager.default.fileExists(atPath: dstURL.path) {
                _ = try FileManager.default.replaceItemAt(dstURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: dstURL)
            }
            // Remove sibling extensions & stale ESP32 WAV cache only AFTER new file succeeded
            let stem = String(format: "%@_%03d", recId, clamped)
            for ext in ["mp3", "m4a", "wav"] where ext != rawExt {
                try? FileManager.default.removeItem(at: audioDir.appendingPathComponent("\(stem).\(ext)"))
            }
            try? FileManager.default.removeItem(
                at: FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_q_\(clamped)_\(recId).wav")
            )
            return dstURL
        } catch {
            return nil
        }
    }

    func deleteDownloadedAudio(surah: Int, reciter: String) {
        let recId = sanitizedReciterId(reciter)
        let stem = String(format: "%@_%03d", recId, surah)
        for ext in ["mp3", "m4a", "wav"] {
            try? FileManager.default.removeItem(at: audioDir.appendingPathComponent("\(stem).\(ext)"))
        }
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appendingPathComponent("esp24k_q_\(surah)_\(recId).wav")
        )
    }

    func deleteAllDownloadedAudio() {
        if let files = try? FileManager.default.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
        if let temps = try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil) {
            for f in temps where f.lastPathComponent.hasPrefix("esp24k_q_") && f.pathExtension == "wav" {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    // MARK: - Reading Position, Font Size & Bookmarks (100% Offline)

    func saveLastRead(surah: Int, reciter: String) {
        UserDefaults.standard.set(max(1, min(114, surah)), forKey: lastSurahKey)
        UserDefaults.standard.set(sanitizedReciterId(reciter), forKey: lastReciterKey)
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
