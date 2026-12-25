import Foundation
import MetricKit
import OSLog
import UIKit

/// Production observability & diagnostics hub (§4.5 & §4.6):
/// - Unified `os.Logger` + 500-line in-memory ring buffer flushed to disk on background/crash.
/// - `MXMetricManagerSubscriber` capturing crash & hang diagnostics cleanly.
/// - Pure-Swift ZIP builder for **Settings → Report a Problem** (zero third-party libraries!).
final class CharmDiagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CharmDiagnostics()

    private let logger = Logger(subsystem: "com.charms3.studio", category: "app")
    private let lock = NSLock()
    private var ring: [String] = []
    private let maxLines = 500
    private let logURL: URL
    private let cachedStatusURL: URL
    private var started = false

    private static let tsFmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.logURL = docs.appendingPathComponent("charm_diagnostics.log")
        self.cachedStatusURL = docs.appendingPathComponent("last_status_cache.json")
        super.init()
    }

    func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        lock.unlock()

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
        let line = "[\(Self.tsFmt.string(from: Date()))] [\(level)] \(message)"
        logger.info("\(line, privacy: .public)")
        lock.lock()
        ring.append(line)
        if ring.count > maxLines {
            ring.removeFirst(ring.count - maxLines)
        }
        lock.unlock()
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
        screenshotPNG: Data? = nil
    ) -> URL? {
        flushToDisk()
        let appInfo: [String: Any] = [
            "app_version": appVersionString(),
            "ios_version": UIDevice.current.systemVersion,
            "device_model": UIDevice.current.model,
            "screen": currentScreen,
            "user_note": userNote,
            "generated_at": Self.tsFmt.string(from: Date())
        ]
        let appInfoData = (try? JSONSerialization.data(withJSONObject: appInfo, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        let puckDiagData = (try? JSONSerialization.data(withJSONObject: puckDiag, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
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

            // Local file header
            appendLE32(&archive, 0x0403_4B50)
            appendLE16(&archive, 20)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0) // Store
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, sz)
            appendLE32(&archive, sz)
            appendLE16(&archive, UInt16(nameBytes.count))
            appendLE16(&archive, 0)
            archive.append(nameBytes)
            archive.append(item.data)

            // Central directory entry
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

        // End of central directory record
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
