import Foundation
import QuartzCore
import UIKit

/// High-speed native MJPEG multipart frame receiver for Port 81 (`http://192.168.4.1:81/stream`).
/// Uses generation-guarded reconnect timers and SOI-first framing so split TCP frames are never
/// silently discarded and stale reconnect timers can never kill a healthy live stream.
final class MJPEGStreamClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private let queue = DispatchQueue(label: "com.charms3.mjpeg", qos: .userInitiated)
    private var buffer = Data()
    private var isRunning = false
    private var activeURL: URL?
    private var connectGen: UInt64 = 0
    private var reconnectWork: DispatchWorkItem?
    private var frameTimestamps: [CFTimeInterval] = []
    private var reconnectDelay: Double = 0.35

    private let onFrame: @Sendable (UIImage, Data, Double) -> Void
    private let onError: @Sendable (String?) -> Void

    init(
        onFrame: @escaping @Sendable (UIImage, Data, Double) -> Void,
        onError: @escaping @Sendable (String?) -> Void
    ) {
        self.onFrame = onFrame
        self.onError = onError
        super.init()
    }

    func start(url: URL) {
        queue.async { [weak self] in
            guard let self else { return }
            self.reconnectWork?.cancel()
            self.reconnectWork = nil
            self.connectGen &+= 1
            self.activeURL = url
            self.isRunning = true
            self.reconnectDelay = 0.35
            self.openConnection(url: url)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.activeURL = nil
            self.connectGen &+= 1
            self.reconnectWork?.cancel()
            self.reconnectWork = nil
            self.task?.cancel()
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.buffer.removeAll(keepingCapacity: false)
            self.frameTimestamps.removeAll(keepingCapacity: false)
        }
    }

    private func openConnection(url: URL) {
        self.reconnectWork?.cancel()
        self.reconnectWork = nil
        self.task?.cancel()
        self.task = nil
        self.session?.invalidateAndCancel()
        self.session = nil
        self.buffer.removeAll(keepingCapacity: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 3600
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let opQueue = OperationQueue()
        opQueue.underlyingQueue = self.queue
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: opQueue)
        self.session = s
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let t = s.dataTask(with: req)
        self.task = t
        t.resume()
    }

    private func scheduleReconnect() {
        guard isRunning, let url = activeURL else { return }
        reconnectWork?.cancel()
        let gen = connectGen
        let delay = reconnectDelay
        reconnectDelay = min(3.5, reconnectDelay * 1.45)
        CharmDiagnostics.shared.recordMjpegReconnect()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.connectGen == gen, self.activeURL == url else { return }
            self.openConnection(url: url)
        }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func recordMeasuredFps() -> Double {
        let now = CACurrentMediaTime()
        frameTimestamps.append(now)
        let cutoff = now - 1.0
        while let first = frameTimestamps.first, first < cutoff {
            frameTimestamps.removeFirst()
        }
        return Double(frameTimestamps.count)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isCurrent: Bool = {
            if let curS = self.session, let curT = self.task {
                return curS === session && curT === dataTask
            }
            return false
        }()
        guard isRunning, isCurrent else { return }
        buffer.append(data)
        if buffer.count > 1_600_000 {
            buffer.removeAll(keepingCapacity: true)
            CharmDiagnostics.shared.recordMjpegFrame(ok: false)
            return
        }

        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let boundary = Data("--frame".utf8)
        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])

        while true {
            // If buffer already starts at an in-flight SOI frame (header without Content-Length),
            // extract that completed SOI..EOI frame BEFORE discarding bytes up to the next --frame boundary!
            if buffer.count >= 4 && buffer[0] == 0xFF && buffer[1] == 0xD8 {
                let bStart = buffer.range(of: boundary)?.lowerBound ?? buffer.count
                if let endRange = buffer.range(of: eoi, in: 2..<bStart) {
                    let frameEnd = endRange.upperBound
                    let jpeg = Data(buffer[0..<frameEnd])
                    buffer.removeSubrange(0..<frameEnd)
                    if jpeg.count >= 512,
                       let image = UIImage(data: jpeg),
                       image.size.width >= 160, image.size.height >= 120 {
                        reconnectDelay = 0.35
                        let fps = recordMeasuredFps()
                        CharmDiagnostics.shared.recordMjpegFrame(ok: true)
                        onError(nil)
                        onFrame(image, jpeg, fps)
                    } else {
                        CharmDiagnostics.shared.recordMjpegFrame(ok: false)
                    }
                    continue
                } else if bStart == buffer.count {
                    break // Still receiving bytes of current SOI frame
                }
                // Boundary arrived without EOI -> corrupt/incomplete frame, discard up to boundary
                CharmDiagnostics.shared.recordMjpegFrame(ok: false)
                buffer.removeSubrange(0..<bStart)
            }

            // Prefer exact Content-Length framing from ESP32 multipart header so truncated/spurious FFD9 bytes NEVER cause half-black frames!
            if let bRange = buffer.range(of: boundary) {
                if bRange.lowerBound > 0 {
                    buffer.removeSubrange(0..<bRange.lowerBound)
                }
                guard let sepRange = buffer.range(of: headerSep) else {
                    break
                }
                let hdrData = buffer[0..<sepRange.lowerBound]
                var expectedLen: Int? = nil
                if let hdrStr = String(data: hdrData, encoding: .utf8) {
                    for line in hdrStr.components(separatedBy: "\r\n") {
                        if line.lowercased().hasPrefix("content-length:") {
                            let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                            if let n = Int(val), n >= 512, n <= 1_200_000 {
                                expectedLen = n
                            }
                        }
                    }
                }
                let bodyStart = sepRange.upperBound
                if let expected = expectedLen {
                    let frameEnd = bodyStart + expected
                    if buffer.count < frameEnd {
                        break // Wait for complete JPEG payload
                    }
                    var jpeg = Data(buffer[bodyStart..<frameEnd])
                    buffer.removeSubrange(0..<frameEnd)
                    // Trim up to 16 trailing 0x00 DMA padding bytes (matches ESP32 isValidJpeg)
                    var endIdx = jpeg.count
                    let minEnd = max(4, endIdx - 16)
                    while endIdx > minEnd && jpeg[endIdx - 1] == 0x00 { endIdx -= 1 }
                    if endIdx < jpeg.count { jpeg = Data(jpeg[0..<endIdx]) }
                    // Strict SOI/EOI & dimension validation rejects torn frames cleanly
                    if jpeg.count >= 512,
                       jpeg[0] == 0xFF, jpeg[1] == 0xD8,
                       (jpeg[jpeg.count - 2] == 0xFF && jpeg[jpeg.count - 1] == 0xD9),
                       let image = UIImage(data: jpeg),
                       image.size.width >= 160, image.size.height >= 120 {
                        reconnectDelay = 0.35
                        let fps = recordMeasuredFps()
                        CharmDiagnostics.shared.recordMjpegFrame(ok: true)
                        onError(nil)
                        onFrame(image, jpeg, fps)
                    } else {
                        CharmDiagnostics.shared.recordMjpegFrame(ok: false)
                    }
                    continue
                }
                // Header had no Content-Length: drop header and fall through to SOI..EOI
                buffer.removeSubrange(0..<bodyStart)
            }

            guard let startRange = buffer.range(of: soi) else {
                if buffer.count > 16 {
                    buffer.removeSubrange(0..<(buffer.count - 16))
                }
                break
            }
            if startRange.lowerBound > 0 {
                buffer.removeSubrange(0..<startRange.lowerBound)
            }
            guard let endRange = buffer.range(of: eoi, in: 2..<buffer.count) else {
                break
            }
            let frameEnd = endRange.upperBound
            let jpeg = Data(buffer[0..<frameEnd])
            buffer.removeSubrange(0..<frameEnd)
            if jpeg.count >= 512,
               let image = UIImage(data: jpeg),
               image.size.width >= 160, image.size.height >= 120 {
                reconnectDelay = 0.35
                let fps = recordMeasuredFps()
                CharmDiagnostics.shared.recordMjpegFrame(ok: true)
                onError(nil)
                onFrame(image, jpeg, fps)
            } else {
                CharmDiagnostics.shared.recordMjpegFrame(ok: false)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let isCurrent: Bool = {
            if let curS = self.session, let curT = self.task {
                return curS === session && curT === task
            }
            return false
        }()
        guard isRunning, isCurrent else { return }
        if let err = error as NSError?, err.code == NSURLErrorCancelled {
            return
        }
        if let err = error as NSError? {
            onError(err.localizedDescription)
        }
        scheduleReconnect()
    }
}
