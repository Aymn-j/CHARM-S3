import AVFoundation
import Foundation

/// Mic-Only Lecture Recorder (`Documents/CharmLectures/`).
/// Uses the ESP32-S3's `MSM261DGT003` PDM mic (`+36 dB` Voice AGC) when connected,
/// and seamlessly falls back to the iPhone's built-in microphone (`AVAudioRecorder` 16 kHz WAV)
/// when the ESP32 is offline — so Mic Lecture works literally anywhere!
final class PhoneLectureVault: @unchecked Sendable {
    static let shared = PhoneLectureVault()

    private let lock = NSLock()
    private let dirURL: URL
    private let indexURL: URL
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
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: indexURL),
           let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            records = a
        }
    }

    private func saveIndexLocked() {
        if let d = try? JSONSerialization.data(withJSONObject: records) {
            try? d.write(to: indexURL, options: .atomic)
        }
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
        let sz = (try? localRecURL?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int(el * 32000)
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
        let sess = AVAudioSession.sharedInstance()
        do {
            try sess.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try sess.setActive(true)
        } catch {
            return false
        }
        let id = "LEC_\(Int(Date().timeIntervalSince1970)).wav"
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
            guard rec.record() else { return false }
            lock.lock()
            localRecorder = rec
            localRecId = id
            localRecTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Lecture Note" : title
            localRecStart = Date()
            localRecURL = outURL
            lock.unlock()
            return true
        } catch {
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
        localRecStart = nil
        lock.unlock()

        rec?.stop()
        let dur = max(0.5, Date().timeIntervalSince(start))
        let sz = (try? url?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int(dur * 32000)
        return registerSavedLecture(id: id, title: title, durationS: dur, bytes: sz)
    }

    func saveExternalWAV(id: String, title: String, wavData: Data, durationS: Double) -> [String: Any] {
        let safeId = id.hasSuffix(".wav") ? id : "\(id).wav"
        let dst = dirURL.appendingPathComponent(safeId)
        try? wavData.write(to: dst, options: .atomic)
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
        lock.lock()
        defer { lock.unlock() }
        guard let idx = records.firstIndex(where: { ($0["id"] as? String) == id }) else { return nil }
        records[idx]["title"] = title
        saveIndexLocked()
        return records[idx]
    }

    func deleteLecture(id: String) -> Bool {
        try? FileManager.default.removeItem(at: dirURL.appendingPathComponent(id))
        lock.lock()
        let before = records.count
        records.removeAll { ($0["id"] as? String) == id }
        saveIndexLocked()
        lock.unlock()
        return records.count < before
    }

    func fileData(id: String) -> Data? {
        try? Data(contentsOf: dirURL.appendingPathComponent(id))
    }

    func fileURL(id: String) -> URL? {
        let u = dirURL.appendingPathComponent(id)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}
