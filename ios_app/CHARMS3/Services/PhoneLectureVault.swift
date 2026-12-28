import AVFoundation
import Foundation

/// Mic-Only Lecture & Voice Note Vault (`Documents/CharmLectures/`).
/// Hardened with strict filename sanitization, atomic index backups with corrupt-index recovery,
/// live file size attributes, and memory-mapped reads.
final class PhoneLectureVault: @unchecked Sendable {
    static let shared = PhoneLectureVault()

    private let lock = NSLock()
    private let dirURL: URL
    private let indexURL: URL
    private let backupIndexURL: URL
    private var records: [[String: Any]] = []

    private var localRecorder: AVAudioRecorder?
    private var localRecId: String = ""
    private var localRecTitle: String = ""
    private var localRecStart: Date?
    private var localRecURL: URL?

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.dirURL = docs.appendingPathComponent("CharmLectures", isDirectory: true)
        self.indexURL = dirURL.appendingPathComponent("index.json")
        self.backupIndexURL = dirURL.appendingPathComponent("index.json.bak")
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        loadIndexWithRecoveryLocked()
    }

    private func sanitizedFileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("..") else {
            return nil
        }
        let candidate = dirURL.appendingPathComponent(trimmed).standardizedFileURL
        guard candidate.deletingLastPathComponent() == dirURL.standardizedFileURL else {
            return nil
        }
        return trimmed
    }

    private func loadIndexWithRecoveryLocked() {
        if let d = try? Data(contentsOf: indexURL),
           let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            records = a.filter { ($0["id"] as? String).flatMap(sanitizedFileName) != nil }
            return
        }
        if let d = try? Data(contentsOf: backupIndexURL),
           let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            records = a.filter { ($0["id"] as? String).flatMap(sanitizedFileName) != nil }
            saveIndexLocked()
            return
        }
        // Corrupt primary + missing backup: preserve corrupt file and rebuild from WAV files on disk
        if FileManager.default.fileExists(atPath: indexURL.path) {
            let corruptURL = dirURL.appendingPathComponent("index.corrupt.\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: indexURL, to: corruptURL)
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey]) {
            var rebuilt: [[String: Any]] = []
            for f in files where f.pathExtension.lowercased() == "wav" {
                let sz = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? NSNumber)?.intValue ?? 0
                guard sz > 64 else { continue }
                let dur = max(0.5, (Double(max(0, sz - 44)) / 32000.0 * 10.0).rounded() / 10.0)
                let created = Int(((try? f.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()).timeIntervalSince1970)
                rebuilt.append([
                    "id": f.lastPathComponent,
                    "title": f.deletingPathExtension().lastPathComponent,
                    "created_at": created,
                    "duration_s": dur,
                    "sample_rate": 16000,
                    "bytes": sz,
                    "enhanced_bytes": sz,
                    "raw_bytes": sz,
                    "peak_db": -6.0,
                    "agc_gain_db": 32.0,
                    "noise_floor_db": -56.0,
                    "meta": ["ios_vault": true, "recovered": true]
                ])
            }
            rebuilt.sort { (($0["created_at"] as? Int) ?? 0) > (($1["created_at"] as? Int) ?? 0) }
            records = rebuilt
            if !rebuilt.isEmpty { saveIndexLocked() }
        }
    }

    private func saveIndexLocked() {
        guard let d = try? JSONSerialization.data(withJSONObject: records) else { return }
        if FileManager.default.fileExists(atPath: indexURL.path) {
            try? FileManager.default.removeItem(at: backupIndexURL)
            try? FileManager.default.copyItem(at: indexURL, to: backupIndexURL)
        }
        try? d.write(to: indexURL, options: .atomic)
    }

    private func diskFileSize(_ url: URL?) -> Int? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    func listLectures() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    func totalUsedMB() -> Double {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for f in files {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { sum += Int64(sz) }
        }
        return Double(sum) / (1024.0 * 1024.0)
    }

    var isLocalRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return localRecorder?.isRecording == true
    }

    func localStatusJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        guard let rec = localRecorder, rec.isRecording, let start = localRecStart else {
            return [
                "recording": false, "id": "", "title": "", "elapsed_s": 0.0,
                "bytes": 0, "sample_rate": 16000, "rms_pct": 0.0, "peak_pct": 0.0, "peak_db": -66.0
            ]
        }
        rec.updateMeters()
        let avgDb = Double(rec.averagePower(forChannel: 0))
        let pkDb = Double(rec.peakPower(forChannel: 0))
        let rmsPct = max(0, min(100, ((avgDb + 66.0) / 60.0) * 100.0))
        let pkPct = max(0, min(100, ((pkDb + 66.0) / 60.0) * 100.0))
        let el = Date().timeIntervalSince(start)
        let sz = diskFileSize(localRecURL) ?? Int(el * 32000)
        return [
            "recording": true,
            "id": localRecId,
            "title": localRecTitle,
            "elapsed_s": (el * 10).rounded() / 10,
            "bytes": sz,
            "sample_rate": 16000,
            "rms_pct": rmsPct.rounded(),
            "peak_pct": pkPct.rounded(),
            "peak_db": (pkDb * 10).rounded() / 10
        ]
    }

    func startLocalRecording(title: String) -> Bool {
        lock.lock()
        if localRecorder?.isRecording == true {
            lock.unlock()
            return false
        }
        lock.unlock()

        let sess = AVAudioSession.sharedInstance()
        do {
            try sess.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try sess.setActive(true)
        } catch {
            return false
        }
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        let id = "LEC_\(Int(Date().timeIntervalSince1970))_\(suffix).wav"
        let outURL = dirURL.appendingPathComponent(id)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        do {
            let rec = try AVAudioRecorder(url: outURL, settings: settings)
            rec.isMeteringEnabled = true
            guard rec.record() else {
                try? FileManager.default.removeItem(at: outURL)
                return false
            }
            lock.lock()
            localRecorder = rec
            localRecId = id
            localRecTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Voice Note" : title
            localRecStart = Date()
            localRecURL = outURL
            lock.unlock()
            return true
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            return false
        }
    }

    func stopLocalRecording() -> [String: Any] {
        lock.lock()
        let rec = localRecorder
        let id = localRecId
        let title = localRecTitle
        let start = localRecStart ?? Date()
        let url = localRecURL
        localRecorder = nil
        localRecId = ""
        localRecTitle = ""
        localRecStart = nil
        localRecURL = nil
        lock.unlock()

        guard let rec, let safeId = sanitizedFileName(id) else {
            return ["ok": false, "err": "not_recording"]
        }
        rec.stop()
        let dur = max(0.5, Date().timeIntervalSince(start))
        let sz = diskFileSize(url) ?? Int(dur * 32000)
        return registerSavedLecture(id: safeId, title: title, durationS: dur, bytes: sz)
    }

    func saveExternalWAV(id: String, title: String, wavData: Data, durationS: Double) -> [String: Any] {
        let baseName = (id as NSString).lastPathComponent
        let withExt = baseName.lowercased().hasSuffix(".wav") ? baseName : "\(baseName).wav"
        let safeId = sanitizedFileName(withExt) ?? "LEC_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(4)).wav"
        let dst = dirURL.appendingPathComponent(safeId)
        do {
            try wavData.write(to: dst, options: .atomic)
        } catch {
            return ["ok": false, "err": "write_failed"]
        }
        return registerSavedLecture(id: safeId, title: title, durationS: durationS, bytes: wavData.count)
    }

    private func registerSavedLecture(id: String, title: String, durationS: Double, bytes: Int) -> [String: Any] {
        let item: [String: Any] = [
            "id": id,
            "title": title.isEmpty ? id : title,
            "created_at": Int(Date().timeIntervalSince1970),
            "duration_s": (durationS * 10).rounded() / 10,
            "sample_rate": 16000,
            "bytes": bytes,
            "enhanced_bytes": bytes,
            "raw_bytes": bytes,
            "peak_db": -6.0,
            "agc_gain_db": 32.0,
            "noise_floor_db": -56.0,
            "meta": ["ios_vault": true]
        ]
        lock.lock()
        records.removeAll { ($0["id"] as? String) == id }
        records.insert(item, at: 0)
        saveIndexLocked()
        lock.unlock()
        return item
    }

    func renameLecture(id: String, title: String) -> [String: Any]? {
        guard let safeId = sanitizedFileName(id) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let idx = records.firstIndex(where: { ($0["id"] as? String) == safeId }) else { return nil }
        records[idx]["title"] = title
        saveIndexLocked()
        return records[idx]
    }

    func deleteLecture(id: String) -> Bool {
        guard let safeId = sanitizedFileName(id) else { return false }
        try? FileManager.default.removeItem(at: dirURL.appendingPathComponent(safeId))
        lock.lock()
        let before = records.count
        records.removeAll { ($0["id"] as? String) == safeId }
        let removed = records.count < before
        if removed { saveIndexLocked() }
        lock.unlock()
        return removed
    }

    func fileData(id: String) -> Data? {
        guard let safeId = sanitizedFileName(id) else { return nil }
        return try? Data(contentsOf: dirURL.appendingPathComponent(safeId), options: .mappedIfSafe)
    }

    func fileURL(id: String) -> URL? {
        guard let safeId = sanitizedFileName(id) else { return nil }
        let u = dirURL.appendingPathComponent(safeId)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}
