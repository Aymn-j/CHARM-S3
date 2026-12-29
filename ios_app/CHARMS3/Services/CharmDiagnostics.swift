import Darwin
import Foundation
import MetricKit
import OSLog
import UIKit

struct CharmPerfSnapshot: Sendable {
    let liveFps: Double
    let avgRenderMs: Double
    let maxRenderMs: Double
    let mjpegFramesOk: Int
    let mjpegDroppedCorrupt: Int
    let mjpegReconnects: Int
    let sseEventsReceived: Int
    let memoryFootprintMB: Double
}

struct CharmIntegrityItem: Identifiable, Sendable {
    let id: String
    let area: String
    let healthy: Bool
    let summary: String
}

/// Production observability, live smoothness telemetry & data-integrity verifier:
/// - Thread-safe `os.Logger` + 500-line ring buffer flushed to disk on background/crash.
/// - Live frame smoothness, GPU render latency, stream integrity, and memory footprint tracking.
/// - On-demand full vault integrity check verifying photos, music, voice notes, and offline Quran files.
/// - Pure-Swift ZIP builder for **Settings → Report a Problem**.
final class CharmDiagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CharmDiagnostics()

    private let logger = Logger(subsystem: "com.charms3.studio", category: "app")
    private let lock = NSLock()
    private var ring: [String] = []
    private let maxLines = 500
    private let logURL: URL
    private let cachedStatusURL: URL
    private var started = false

    // MainActor-cached device info (safe to read from background Task.detached)
    private var cachedIosVersion: String = ProcessInfo.processInfo.operatingSystemVersionString
    private var cachedDeviceModel: String = "iPhone"

    // Live smoothness & integrity telemetry counters
    private var renderSamplesMs: [Double] = []
    private var mjpegFramesOk: Int = 0
    private var mjpegDroppedCorrupt: Int = 0
    private var mjpegReconnects: Int = 0
    private var sseEventsReceived: Int = 0

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.logURL = docs.appendingPathComponent("charm_diagnostics.log")
        self.cachedStatusURL = docs.appendingPathComponent("last_status_cache.json")
        super.init()
    }

    private static func isoTimestampNow() -> String {
        Date().formatted(
            .iso8601
                .year().month().day()
                .dateSeparator(.dash)
                .time(includingFractionalSeconds: true)
                .timeSeparator(.colon)
        )
    }

    func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let ver = UIDevice.current.systemVersion
            let mod = UIDevice.current.model
            self.lock.lock()
            self.cachedIosVersion = ver
            self.cachedDeviceModel = mod
            self.lock.unlock()
        }

        MXMetricManager.shared.add(self)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.flushToDisk()
        }
        log("CHARM-S3 diagnostics started (v\(appVersionString()))")
    }

    func log(_ message: String, level: String = "INFO") {
        let line = "[\(Self.isoTimestampNow())] [\(level)] \(message)"
        logger.info("\(line, privacy: .public)")
        lock.lock()
        ring.append(line)
        if ring.count > maxLines {
            ring.removeFirst(ring.count - maxLines)
        }
        lock.unlock()
    }

    // MARK: - Live Smoothness & Stream Telemetry
    func recordFrameRender(ms: Double) {
        guard ms.isFinite && ms >= 0 else { return }
        lock.lock()
        renderSamplesMs.append(ms)
        if renderSamplesMs.count > 60 {
            renderSamplesMs.removeFirst(renderSamplesMs.count - 60)
        }
        lock.unlock()
    }

    func recordMjpegFrame(ok: Bool) {
        lock.lock()
        if ok { mjpegFramesOk += 1 } else { mjpegDroppedCorrupt += 1 }
        lock.unlock()
    }

    func recordMjpegReconnect() {
        lock.lock()
        mjpegReconnects += 1
        lock.unlock()
    }

    func recordSseEvent() {
        lock.lock()
        sseEventsReceived += 1
        lock.unlock()
    }

    func perfSnapshot(currentFps: Double) -> CharmPerfSnapshot {
        lock.lock()
        let samples = renderSamplesMs
        let okFrames = mjpegFramesOk
        let badFrames = mjpegDroppedCorrupt
        let reconn = mjpegReconnects
        let sse = sseEventsReceived
        lock.unlock()

        let avgMs = samples.isEmpty ? 0.0 : (samples.reduce(0, +) / Double(samples.count))
        let maxMs = samples.max() ?? 0.0
        return CharmPerfSnapshot(
            liveFps: currentFps,
            avgRenderMs: (avgMs * 10).rounded() / 10,
            maxRenderMs: (maxMs * 10).rounded() / 10,
            mjpegFramesOk: okFrames,
            mjpegDroppedCorrupt: badFrames,
            mjpegReconnects: reconn,
            sseEventsReceived: sse,
            memoryFootprintMB: currentMemoryFootprintMB()
        )
    }

    private func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0.0 }
        let mb = Double(info.phys_footprint) / (1024.0 * 1024.0)
        return (mb * 10).rounded() / 10
    }

    // MARK: - Full On-Device Data Integrity Audit
    func runDataIntegrityAudit() -> [CharmIntegrityItem] {
        var results: [CharmIntegrityItem] = []

        // 1. Photos & Videos
        let photos = PhonePhotoVault.shared.listPhotos()
        var missingPhotos = 0
        for p in photos {
            if let pid = p["id"] as? String {
                let hasLive = (p["has_live"] as? Bool) == true
                if hasLive {
                    guard let vurl = PhonePhotoVault.shared.videoFileURL(id: pid),
                          let sz = (try? FileManager.default.attributesOfItem(atPath: vurl.path)[.size] as? NSNumber)?.intValue,
                          sz >= 1024 else {
                        missingPhotos += 1
                        continue
                    }
                } else {
                    let imgData = PhonePhotoVault.shared.fileData(id: pid, kind: "orig")?.0
                        ?? PhonePhotoVault.shared.fileData(id: pid, kind: "thumb")?.0
                    guard let d = imgData, d.count >= 4, d[0] == 0xFF, d[1] == 0xD8 else {
                        missingPhotos += 1
                        continue
                    }
                }
            }
        }
        results.append(CharmIntegrityItem(
            id: "photos",
            area: "Photos & Videos",
            healthy: missingPhotos == 0,
            summary: missingPhotos == 0
                ? "\(photos.count) items verified · 0 corrupted or missing"
                : "\(photos.count) items · \(missingPhotos) corrupted or missing"
        ))

        // 2. Music Library
        let lib = PhoneMusicVault.shared.libraryJSON()
        let tracks = (lib["tracks"] as? [[String: Any]]) ?? []
        var missingTracks = 0
        for t in tracks {
            if let tid = t["id"] as? String {
                guard let url = PhoneMusicVault.shared.trackFileURL(tid: tid),
                      let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                      sz >= 1024 else {
                    missingTracks += 1
                    continue
                }
            }
        }
        results.append(CharmIntegrityItem(
            id: "music",
            area: "Music Library",
            healthy: missingTracks == 0,
            summary: missingTracks == 0
                ? "\(tracks.count) tracks verified · all audio files intact"
                : "\(tracks.count) tracks · \(missingTracks) corrupted or missing"
        ))

        // 3. Voice Notes
        let lectures = PhoneLectureVault.shared.listLectures()
        var missingLectures = 0
        for lec in lectures {
            if let lid = lec["id"] as? String {
                guard let url = PhoneLectureVault.shared.fileURL(id: lid),
                      let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                      sz >= 44 else {
                    missingLectures += 1
                    continue
                }
            }
        }
        results.append(CharmIntegrityItem(
            id: "lectures",
            area: "Voice Notes",
            healthy: missingLectures == 0,
            summary: missingLectures == 0
                ? "\(lectures.count) recordings verified · 0 corrupted or missing"
                : "\(lectures.count) recordings · \(missingLectures) corrupted or missing"
        ))

        // 4. Offline Quran Text & Audio
        let qReport = QuranOfflineVault.shared.verifyOfflineIntegrity()
        results.append(CharmIntegrityItem(
            id: "quran_text",
            area: "Offline Quran Text",
            healthy: qReport.surahs == 114 && qReport.verses == 6236,
            summary: qReport.surahs == 114 && qReport.verses == 6236
                ? "All 114 Surahs (6,236 verses) intact"
                : "\(qReport.surahs) Surahs (\(qReport.verses) verses) loaded"
        ))
        results.append(CharmIntegrityItem(
            id: "quran_audio",
            area: "Offline Quran Audio",
            healthy: qReport.corruptAudioRemoved == 0,
            summary: qReport.corruptAudioRemoved == 0
                ? "\(qReport.validAudioCount) recitations verified · 0 corrupt"
                : "\(qReport.validAudioCount) healthy · repaired \(qReport.corruptAudioRemoved) corrupt file(s)"
        ))

        log("Data integrity audit: photos=\(photos.count)(miss \(missingPhotos)), music=\(tracks.count)(miss \(missingTracks)), lectures=\(lectures.count)(miss \(missingLectures)), quran=\(qReport.surahs)/\(qReport.verses) audio=\(qReport.validAudioCount)")
        return results
    }

    func recentLogsText() -> String {
        lock.lock()
        let snap = ring
        lock.unlock()
        return snap.joined(separator: "\n")
    }

    func flushToDisk() {
        let text = recentLogsText()
        try? Data(text.utf8).write(to: logURL, options: .atomic)
    }

    // MARK: - Cold-Launch Status Snapshot Cache (§4.5)
    func saveStatusCache(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? data.write(to: cachedStatusURL, options: .atomic)
    }

    func loadStatusCache() -> [String: Any]? {
        guard let data = try? Data(contentsOf: cachedStatusURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    func appVersionString() -> String {
        let v = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0"
        let b = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
        return "\(v) (\(b))"
    }

    // MARK: - MetricKit Subscriber
    func didReceive(_ payloads: [MXMetricPayload]) {
        log("MetricKit received \(payloads.count) metric payload(s)", level: "METRIC")
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            let crashes = p.crashDiagnostics?.count ?? 0
            let hangs = p.hangDiagnostics?.count ?? 0
            log("MetricKit diagnostic: crashes=\(crashes), hangs=\(hangs)", level: "DIAG")
        }
        flushToDisk()
    }

    // MARK: - Report a Problem ZIP Builder (§4.6)
    func buildProblemReportZip(
        userNote: String,
        currentScreen: String,
        puckDiag: [String: Any],
        screenshotPNG: Data? = nil,
        iosVersion: String? = nil,
        deviceModel: String? = nil
    ) -> URL? {
        flushToDisk()
        lock.lock()
        let ver = iosVersion ?? cachedIosVersion
        let mod = deviceModel ?? cachedDeviceModel
        lock.unlock()

        let perf = perfSnapshot(currentFps: 0)
        let appInfo: [String: Any] = [
            "app_version": appVersionString(),
            "ios_version": ver,
            "device_model": mod,
            "screen": currentScreen,
            "user_note": userNote,
            "generated_at": Self.isoTimestampNow(),
            "memory_mb": perf.memoryFootprintMB,
            "avg_render_ms": perf.avgRenderMs,
            "mjpeg_ok": perf.mjpegFramesOk,
            "mjpeg_dropped": perf.mjpegDroppedCorrupt,
            "mjpeg_reconnects": perf.mjpegReconnects,
            "sse_events": perf.sseEventsReceived
        ]
        let appInfoData = (JSONSerialization.isValidJSONObject(appInfo)
            ? (try? JSONSerialization.data(withJSONObject: appInfo, options: [.prettyPrinted, .sortedKeys]))
            : nil) ?? Data("{}".utf8)
        let puckDiagData = (JSONSerialization.isValidJSONObject(puckDiag)
            ? (try? JSONSerialization.data(withJSONObject: puckDiag, options: [.prettyPrinted, .sortedKeys]))
            : nil) ?? Data("{}".utf8)
        let logsData = Data(recentLogsText().utf8)

        var entries: [(name: String, data: Data)] = [
            ("app_info.json", appInfoData),
            ("puck_diag.json", puckDiagData),
            ("app_logs.txt", logsData)
        ]
        if let png = screenshotPNG, !png.isEmpty {
            entries.append(("screenshot.png", png))
        }

        let zipData = Self.makeStoreZip(entries: entries)
        let fname = "CHARM-S3_Report_\(Int(Date().timeIntervalSince1970)).zip"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(fname)
        do {
            try zipData.write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    /// Pure-Swift valid ZIP archive (Store method 0 + IEEE 802.3 CRC-32, zero external dependencies).
    private static func makeStoreZip(entries: [(name: String, data: Data)]) -> Data {
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1)
                }
            }
            return ~crc
        }
        func appendLE16(_ d: inout Data, _ v: UInt16) {
            var x = v.littleEndian; d.append(Data(bytes: &x, count: 2))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            var x = v.littleEndian; d.append(Data(bytes: &x, count: 4))
        }

        var archive = Data()
        var centralDir = Data()
        var count: UInt16 = 0

        for item in entries {
            let nameBytes = Data(item.name.utf8)
            let localOff = UInt32(archive.count)
            let crc = crc32(item.data)
            let sz = UInt32(item.data.count)

            appendLE32(&archive, 0x0403_4B50)
            appendLE16(&archive, 20)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, sz)
            appendLE32(&archive, sz)
            appendLE16(&archive, UInt16(nameBytes.count))
            appendLE16(&archive, 0)
            archive.append(nameBytes)
            archive.append(item.data)

            appendLE32(&centralDir, 0x0201_4B50)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, crc)
            appendLE32(&centralDir, sz)
            appendLE32(&centralDir, sz)
            appendLE16(&centralDir, UInt16(nameBytes.count))
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, 0)
            appendLE32(&centralDir, localOff)
            centralDir.append(nameBytes)
            count &+= 1
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        appendLE32(&archive, 0x0605_4B50)
        appendLE16(&archive, 0)
        appendLE16(&archive, 0)
        appendLE16(&archive, count)
        appendLE16(&archive, count)
        appendLE32(&archive, cdSize)
        appendLE32(&archive, cdOffset)
        appendLE16(&archive, 0)
        return archive
    }
}
