import Foundation
import UIKit

/// High-speed native MJPEG multipart frame receiver for Port 81 (`http://192.168.4.1:81/stream`).
/// Auto-reconnects cleanly after a brief delay if the ESP32 pauses Port 81 for a 3.15 MP snap
/// or Wi-Fi hiccups, so the live viewfinder never gets stuck black.
final class MJPEGStreamClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private let queue = DispatchQueue(label: "com.charms3.mjpeg", qos: .userInitiated)
    private var buffer = Data()
    private var isRunning = false
    private var activeURL: URL?

    private let onFrame: @Sendable (UIImage, Data) -> Void
    private let onError: @Sendable (String?) -> Void

    init(
        onFrame: @escaping @Sendable (UIImage, Data) -> Void,
        onError: @escaping @Sendable (String?) -> Void
    ) {
        self.onFrame = onFrame
        self.onError = onError
        super.init()
    }

    func start(url: URL) {
        queue.async { [weak self] in
            guard let self else { return }
            self.activeURL = url
            self.isRunning = true
            self.openConnection(url: url)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.activeURL = nil
            self.task?.cancel()
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.buffer.removeAll(keepingCapacity: false)
        }
    }

    private func openConnection(url: URL) {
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
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.isRunning, self.activeURL == url else { return }
            self.openConnection(url: url)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard isRunning else { return }
        buffer.append(data)
        if buffer.count > 1_200_000 {
            buffer.removeAll(keepingCapacity: true)
            return
        }

        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])

        while true {
            guard let startRange = buffer.range(of: soi) else {
                if buffer.count > 2 {
                    buffer.removeSubrange(0..<(buffer.count - 2))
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
            if jpeg.count >= 512, let image = UIImage(data: jpeg) {
                onError(nil)
                onFrame(image, jpeg)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard isRunning else { return }
        if let err = error as NSError?, err.code != NSURLErrorCancelled {
            onError(err.localizedDescription)
        }
        scheduleReconnect()
    }
}
