import Darwin
import Foundation
import Network
import UIKit

struct LocalHTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
}

struct LocalHTTPResponse: Sendable {
    let status: Int
    let contentType: String
    let body: Data
    let extraHeaders: [String: String]
    let fileURL: URL?

    init(status: Int, contentType: String, body: Data, extraHeaders: [String: String] = [:], fileURL: URL? = nil) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
        self.fileURL = fileURL
    }

    static func json(_ obj: [String: Any], status: Int = 200) -> LocalHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return LocalHTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data, extraHeaders: [:])
    }

    static func json(_ arr: [[String: Any]], status: Int = 200) -> LocalHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
        return LocalHTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data, extraHeaders: [:])
    }

    static func text(_ s: String, status: Int = 200, contentType: String = "text/plain; charset=utf-8") -> LocalHTTPResponse {
        LocalHTTPResponse(status: status, contentType: contentType, body: Data(s.utf8), extraHeaders: [:])
    }

    static func bytes(_ data: Data, contentType: String, status: Int = 200, extraHeaders: [String: String] = [:]) -> LocalHTTPResponse {
        LocalHTTPResponse(status: status, contentType: contentType, body: data, extraHeaders: extraHeaders)
    }

    static func file(_ url: URL, contentType: String, status: Int = 200, extraHeaders: [String: String] = [:]) -> LocalHTTPResponse {
        LocalHTTPResponse(status: status, contentType: contentType, body: Data(), extraHeaders: extraHeaders, fileURL: url)
    }
}

/// Pure Apple `Network.framework` (`NWListener`) HTTP/1.1 loopback server (`127.0.0.1:4019`).
/// Serves the embedded 1:1 Apple Liquid Glass Studio from `Bundle.main/WebApp/` AND routes
/// every `/api/*` request (including large multipart audio uploads & long-lived MJPEG streams!)
/// straight into our native iOS Swift hardware & AI engines.
final class CharmLocalHTTPServer: @unchecked Sendable {
    static let shared = CharmLocalHTTPServer()

    private var listener: NWListener?
    private var lanRelayListener: NWListener?
    private let queue = DispatchQueue(label: "com.charms3.localhttp", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()
    private var readyCallbacks: [() -> Void] = []
    private var lifecycleRegistered = false
    private var needsSocketRefresh = false
    private var lastRecoveryAt: Date = .distantPast
    private static let maxLocalBodyBytes = 300 * 1024 * 1024
    private static let maxLanHeaderBytes = 65_536
    private var _isReady: Bool = false
    private var _port: UInt16 = 4019
    private var mainRetryCount: Int = 0
    private var lanRetryCount: Int = 0
    var isReady: Bool {
        stateLock.lock(); defer { stateLock.unlock() }; return _isReady
    }
    var port: UInt16 {
        stateLock.lock(); defer { stateLock.unlock() }; return _port
    }
    let lanRelayPort: UInt16 = 4020

    private init() {}

    private func registerLifecycleRecovery() {
        stateLock.lock()
        if lifecycleRegistered { stateLock.unlock(); return }
        lifecycleRegistered = true
        stateLock.unlock()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // Only mark socket for fresh rebind if app wasn't kept awake by active background audio
            if !PhoneMusicVault.shared.hasActiveAudio() {
                self.stateLock.lock()
                self.needsSocketRefresh = true
                self.stateLock.unlock()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recoverForForeground()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recoverForForeground()
        }
    }

    func recoverForForeground() {
        let now = Date()
        let audioBusy = PhoneMusicVault.shared.hasActiveAudio()
        stateLock.lock()
        let forceRebind = needsSocketRefresh
        if !forceRebind && now.timeIntervalSince(lastRecoveryAt) < 0.5 {
            stateLock.unlock()
            return
        }
        lastRecoveryAt = now
        needsSocketRefresh = false
        var cancelMain: NWListener? = nil
        var cancelLan: NWListener? = nil

        if forceRebind {
            cancelMain = listener
            listener = nil
            mainRetryCount = 0
            if !audioBusy {
                cancelLan = lanRelayListener
                lanRelayListener = nil
                lanRetryCount = 0
            }
        } else if let l = listener {
            switch l.state {
            case .ready, .setup, .waiting:
                break
            case .failed, .cancelled:
                cancelMain = l
                listener = nil
                mainRetryCount = 0
            @unknown default:
                break
            }
        }
        stateLock.unlock()

        cancelMain?.cancel()
        cancelLan?.cancel()
        if cancelMain != nil || cancelLan != nil {
            queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.start()
            }
        } else {
            start()
        }
    }

    func whenReady(_ block: @escaping () -> Void) {
        stateLock.lock()
        if _isReady {
            stateLock.unlock()
            DispatchQueue.main.async(execute: block)
            return
        }
        readyCallbacks.append(block)
        stateLock.unlock()
    }

    private func markReady() {
        stateLock.lock()
        _isReady = true
        mainRetryCount = 0
        let cbs = readyCallbacks
        readyCallbacks.removeAll()
        stateLock.unlock()
        for cb in cbs {
            DispatchQueue.main.async(execute: cb)
        }
    }

    func start() {
        registerLifecycleRecovery()
        stateLock.lock()
        var staleMain: NWListener? = nil
        if let l = listener {
            switch l.state {
            case .failed, .cancelled:
                staleMain = l
                listener = nil
            default:
                break
            }
        }
        let needMain = (listener == nil)
        let targetPort = _port
        let useEphemeral = (mainRetryCount >= 2)
        stateLock.unlock()
        staleMain?.cancel()

        if needMain {
            var created: NWListener? = nil
            if !useEphemeral {
                do {
                    let params = NWParameters.tcp
                    params.allowLocalEndpointReuse = true
                    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: targetPort)!)
                    created = try NWListener(using: params)
                } catch {
                    created = nil
                }
            }
            if created == nil {
                let fallbackParams = NWParameters.tcp
                fallbackParams.allowLocalEndpointReuse = true
                fallbackParams.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
                created = try? NWListener(using: fallbackParams)
            }
            if let l = created {
                l.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready:
                        if let p = l.port?.rawValue {
                            self.stateLock.lock()
                            self._port = p
                            self.stateLock.unlock()
                        }
                        self.markReady()
                    case .failed:
                        var shouldRetry = false
                        self.stateLock.lock()
                        if self.listener === l {
                            self.listener = nil
                            if self.mainRetryCount < 3 {
                                self.mainRetryCount += 1
                                shouldRetry = true
                            }
                        }
                        self.stateLock.unlock()
                        l.cancel()
                        if shouldRetry {
                            self.queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                                self?.start()
                            }
                        }
                    case .cancelled:
                        self.stateLock.lock()
                        if self.listener === l { self.listener = nil }
                        self.stateLock.unlock()
                    default:
                        break
                    }
                }
                l.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn, isLanRelay: false)
                }
                stateLock.lock()
                if listener == nil {
                    listener = l
                    stateLock.unlock()
                    l.start(queue: queue)
                } else {
                    stateLock.unlock()
                    l.cancel()
                }
            }
        }
        ensureLanAudioRelayReady()
    }

    /// Starts (or auto-recovers after iOS background suspension) the LAN audio relay listener (`0.0.0.0:4020`)
    /// so the ESP32-S3 on `CHARM-MAGPUCK` Wi-Fi can stream MP3/WAV songs & lectures straight off the iPhone!
    func ensureLanAudioRelayReady() {
        stateLock.lock()
        var staleLan: NWListener? = nil
        if let l = lanRelayListener {
            switch l.state {
            case .ready, .setup, .waiting:
                stateLock.unlock()
                return
            case .failed, .cancelled:
                staleLan = l
                lanRelayListener = nil
            @unknown default:
                stateLock.unlock()
                return
            }
        }
        let relayPort = lanRelayPort
        stateLock.unlock()
        staleLan?.cancel()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let portObj = NWEndpoint.Port(rawValue: relayPort),
           let l = try? NWListener(using: params, on: portObj) {
            l.stateUpdateHandler = { [weak self] st in
                guard let self else { return }
                switch st {
                case .ready:
                    self.stateLock.lock()
                    self.lanRetryCount = 0
                    self.stateLock.unlock()
                case .failed:
                    var shouldRetry = false
                    self.stateLock.lock()
                    if self.lanRelayListener === l {
                        self.lanRelayListener = nil
                        if self.lanRetryCount < 3 {
                            self.lanRetryCount += 1
                            shouldRetry = true
                        }
                    }
                    self.stateLock.unlock()
                    l.cancel()
                    if shouldRetry {
                        self.queue.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                            self?.ensureLanAudioRelayReady()
                        }
                    }
                case .cancelled:
                    self.stateLock.lock()
                    if self.lanRelayListener === l { self.lanRelayListener = nil }
                    self.stateLock.unlock()
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn, isLanRelay: true)
            }
            stateLock.lock()
            if lanRelayListener == nil {
                lanRelayListener = l
                stateLock.unlock()
                l.start(queue: queue)
            } else {
                stateLock.unlock()
                l.cancel()
            }
        }
    }

    func ensureLanAudioRelayReadyAsync() async {
        ensureLanAudioRelayReady()
        for _ in 0..<12 {
            stateLock.lock()
            let cur = lanRelayListener
            stateLock.unlock()
            if let l = cur, case .ready = l.state { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// Detects the iPhone's active Wi-Fi IPv4 address (`en0`), prioritizing the ESP32 AP subnet (`192.168.4.x`).
    static func localWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var bestAP: String? = nil
        var bestLan: String? = nil
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: cur.pointee.ifa_name)
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostBuf)
                    if ip.hasPrefix("192.168.4.") {
                        bestAP = ip
                    } else if name == "en0" || ip.hasPrefix("192.168.") || ip.hasPrefix("10.") {
                        bestLan = ip
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return bestAP ?? bestLan
    }

    func stop() {
        stateLock.lock()
        let l1 = listener
        let l2 = lanRelayListener
        listener = nil
        lanRelayListener = nil
        stateLock.unlock()
        l1?.cancel()
        l2?.cancel()
    }

    private func handleConnection(_ conn: NWConnection, isLanRelay: Bool) {
        let connQueue = DispatchQueue(label: "com.charms3.localhttp.conn", target: queue)
        let acc = RequestAccumulator(isLanRelay: isLanRelay, connQueue: connQueue)
        conn.start(queue: connQueue)
        resetIdleTimer(conn: conn, acc: acc)
        receiveNext(conn: conn, acc: acc)
    }

    private final class RequestAccumulator: @unchecked Sendable {
        let isLanRelay: Bool
        let connQueue: DispatchQueue
        var buffer = Data()
        var headerEnd: Int? = nil
        var contentLength: Int = 0
        var isChunked: Bool = false
        var sentContinue: Bool = false
        var idleWork: DispatchWorkItem? = nil
        var finished: Bool = false

        init(isLanRelay: Bool, connQueue: DispatchQueue) {
            self.isLanRelay = isLanRelay
            self.connQueue = connQueue
        }
    }

    private func resetIdleTimer(conn: NWConnection, acc: RequestAccumulator) {
        acc.idleWork?.cancel()
        let work = DispatchWorkItem { [weak acc] in
            guard let acc, !acc.finished else { return }
            acc.finished = true
            conn.cancel()
        }
        acc.idleWork = work
        acc.connQueue.asyncAfter(deadline: .now() + 15.0, execute: work)
    }

    private enum ChunkCheckStatus {
        case complete
        case incomplete
        case invalid
    }

    private func receiveNext(conn: NWConnection, acc: RequestAccumulator) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if acc.finished { return }
            if let data, !data.isEmpty {
                acc.buffer.append(data)
                self.resetIdleTimer(conn: conn, acc: acc)
            }

            let maxCap = acc.isLanRelay ? Self.maxLanHeaderBytes : Self.maxLocalBodyBytes
            if acc.buffer.count > maxCap {
                acc.finished = true
                acc.idleWork?.cancel()
                self.sendResponse(conn: conn, resp: .text("Payload Too Large", status: 413))
                return
            }

            if acc.headerEnd == nil, let sep = acc.buffer.range(of: Data("\r\n\r\n".utf8)) {
                acc.headerEnd = sep.upperBound
                let hdrText = String(data: acc.buffer[..<sep.lowerBound], encoding: .utf8) ?? ""
                for line in hdrText.components(separatedBy: "\r\n").dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if k == "content-length" {
                            acc.contentLength = max(0, Int(v) ?? 0)
                        } else if k == "transfer-encoding" && v.lowercased().contains("chunked") {
                            acc.isChunked = true
                        } else if k == "expect" && v.lowercased().contains("100-continue") && !acc.sentContinue {
                            acc.sentContinue = true
                            conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                        }
                    }
                }
                if acc.contentLength > maxCap {
                    acc.finished = true
                    acc.idleWork?.cancel()
                    self.sendResponse(conn: conn, resp: .text("Payload Too Large", status: 413))
                    return
                }
            } else if acc.headerEnd == nil && acc.buffer.count > Self.maxLanHeaderBytes {
                acc.finished = true
                acc.idleWork?.cancel()
                self.sendResponse(conn: conn, resp: .text("Header Too Large", status: 431))
                return
            }

            if let hEnd = acc.headerEnd {
                if acc.isChunked {
                    switch self.checkChunkedBody(acc.buffer, from: hEnd) {
                    case .complete:
                        acc.finished = true
                        acc.idleWork?.cancel()
                        self.dispatchRaw(conn: conn, raw: acc.buffer, headerEnd: hEnd, contentLength: nil, isChunked: true, isLanRelay: acc.isLanRelay)
                        return
                    case .invalid:
                        acc.finished = true
                        acc.idleWork?.cancel()
                        self.sendResponse(conn: conn, resp: .text("Bad Chunked Body", status: 400))
                        return
                    case .incomplete:
                        if isComplete || error != nil {
                            acc.finished = true
                            acc.idleWork?.cancel()
                            conn.cancel()
                            return
                        }
                    }
                } else {
                    let bodyHave = acc.buffer.count - hEnd
                    if bodyHave >= acc.contentLength {
                        acc.finished = true
                        acc.idleWork?.cancel()
                        self.dispatchRaw(conn: conn, raw: acc.buffer, headerEnd: hEnd, contentLength: acc.contentLength, isChunked: false, isLanRelay: acc.isLanRelay)
                        return
                    } else if isComplete || error != nil {
                        acc.finished = true
                        acc.idleWork?.cancel()
                        conn.cancel()
                        return
                    }
                }
            } else if isComplete || error != nil {
                acc.finished = true
                acc.idleWork?.cancel()
                conn.cancel()
                return
            }

            self.receiveNext(conn: conn, acc: acc)
        }
    }

    private func checkChunkedBody(_ data: Data, from start: Int) -> ChunkCheckStatus {
        var idx = start
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { return .incomplete }
            let sizeStr = String(data: data[idx..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !sizeStr.isEmpty, sizeStr.count <= 8,
                  let sz = Int(sizeStr, radix: 16), sz >= 0, sz <= Self.maxLocalBodyBytes else {
                return .invalid
            }
            if sz == 0 {
                let tailStart = lineEnd.upperBound
                if tailStart + 2 <= data.endIndex && data[tailStart] == 13 && data[tailStart + 1] == 10 {
                    return .complete
                }
                return data.range(of: Data("\r\n\r\n".utf8), in: lineEnd.lowerBound..<data.endIndex) != nil ? .complete : .incomplete
            }
            let remaining = data.endIndex - lineEnd.upperBound
            if remaining < sz + 2 { return .incomplete }
            idx = lineEnd.upperBound + sz + 2
        }
        return .incomplete
    }

    private func decodeChunked(_ data: Data) -> Data {
        var out = Data()
        var idx = data.startIndex
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { break }
            let sizeStr = String(data: data[idx..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            guard sizeStr.count <= 8,
                  let sz = Int(sizeStr, radix: 16), sz > 0, sz <= Self.maxLocalBodyBytes else { break }
            let bodyStart = lineEnd.upperBound
            let avail = data.endIndex - bodyStart
            if avail <= 0 { break }
            let take = min(avail, sz)
            let bodyEnd = bodyStart + take
            out.append(data[bodyStart..<bodyEnd])
            idx = (data.endIndex - bodyEnd >= 2) ? (bodyEnd + 2) : data.endIndex
        }
        return out
    }

    private func dispatchRaw(conn: NWConnection, raw: Data, headerEnd: Int, contentLength: Int?, isChunked: Bool, isLanRelay: Bool) {
        let headerStr = String(data: raw[..<(headerEnd - 4)], encoding: .utf8) ?? ""
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { conn.cancel(); return }
        let parts = reqLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { conn.cancel(); return }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        var path = rawTarget
        var query: [String: String] = [:]
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            let qs = String(rawTarget[rawTarget.index(after: qIdx)...])
            for pair in qs.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                query[k] = v
            }
        }

        // R1: Port 4020 LAN relay is strictly restricted to ESP32 audio streaming (`GET /esp-stream/*`).
        if isLanRelay {
            guard (method == "GET" || method == "HEAD") && path.hasPrefix("/esp-stream/") else {
                sendResponse(conn: conn, resp: .text("Forbidden", status: 403))
                return
            }
        }

        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let colon = l.firstIndex(of: ":") {
                let k = l[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let rawBody: Data
        if raw.count > headerEnd {
            if let cl = contentLength, !isChunked {
                let end = min(raw.count, headerEnd + cl)
                rawBody = Data(raw[headerEnd..<end])
            } else {
                rawBody = Data(raw[headerEnd...])
            }
        } else {
            rawBody = Data()
        }
        let body = isChunked ? decodeChunked(rawBody) : rawBody
        let req = LocalHTTPRequest(method: method, path: path, query: query, headers: headers, body: body)

        // Special streaming route: live MJPEG viewfinder
        if method == "GET" && path == "/api/stream" {
            let rawMode = (query["raw"] == "1" || query["raw"] == "true")
            CharmStudioRouter.shared.serveMjpegStream(conn: conn, rawMode: rawMode)
            return
        }

        // Special paced LAN audio streaming route for ESP32-S3 (never cancels TCP early!)
        if method == "GET" && path.hasPrefix("/esp-stream/") {
            Task {
                let resp = await CharmStudioRouter.shared.handle(req)
                self.sendPacedStreamResponse(conn: conn, resp: resp)
            }
            return
        }

        Task {
            let resp = await CharmStudioRouter.shared.handle(req)
            self.sendResponse(conn: conn, req: req, resp: resp)
        }
    }

    private enum ByteRangeParse {
        case valid(ClosedRange<Int>)
        case unsatisfiable
        case ignore
    }

    private func parseByteRange(_ header: String, total: Int) -> ByteRangeParse {
        let s = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard s.hasPrefix("bytes=") else { return .ignore }
        guard total > 0 else { return .unsatisfiable }
        let spec = String(s.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return .unsatisfiable }
        if parts[0].isEmpty {
            guard let suf = Int(parts[1]), suf > 0 else { return .unsatisfiable }
            let start = max(0, total - suf)
            return .valid(start...(total - 1))
        }
        guard let start = Int(parts[0]), start >= 0 else { return .unsatisfiable }
        if start >= total { return .unsatisfiable }
        if parts[1].isEmpty {
            return .valid(start...(total - 1))
        }
        guard let e = Int(parts[1]), e >= start else { return .unsatisfiable }
        return .valid(start...min(total - 1, e))
    }

    private func sendResponse(conn: NWConnection, req: LocalHTTPRequest? = nil, resp: LocalHTTPResponse) {
        let fileSize: Int? = resp.fileURL.flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.intValue
        }
        let total = fileSize ?? resp.body.count
        var finalStatus = resp.status
        var extra = resp.extraHeaders
        extra["Accept-Ranges"] = "bytes"
        var byteRange: ClosedRange<Int>? = nil

        if resp.status == 200, let rangeHdr = req?.headers["range"] {
            switch parseByteRange(rangeHdr, total: total) {
            case let .valid(r):
                finalStatus = 206
                byteRange = r
                extra["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound)/\(total)"
            case .unsatisfiable:
                finalStatus = 416
                extra["Content-Range"] = "bytes */\(total)"
            case .ignore:
                break
            }
        }

        let isHead = (req?.method == "HEAD")
        let contentLen: Int
        if finalStatus == 416 {
            contentLen = 0
        } else if let r = byteRange {
            contentLen = r.count
        } else {
            contentLen = total
        }

        let reason: String = {
            switch finalStatus {
            case 200: return "OK"
            case 204: return "No Content"
            case 206: return "Partial Content"
            case 302: return "Found"
            case 400: return "Bad Request"
            case 403: return "Forbidden"
            case 404: return "Not Found"
            case 413: return "Payload Too Large"
            case 416: return "Range Not Satisfiable"
            case 431: return "Request Header Fields Too Large"
            case 503: return "Service Unavailable"
            default:  return "Error"
            }
        }()
        var hdr = "HTTP/1.1 \(finalStatus) \(reason)\r\n"
        hdr += "Content-Type: \(resp.contentType)\r\n"
        hdr += "Content-Length: \(contentLen)\r\n"
        hdr += "Access-Control-Allow-Origin: *\r\n"
        hdr += "Access-Control-Allow-Methods: GET, HEAD, POST, PATCH, DELETE, OPTIONS\r\n"
        hdr += "Access-Control-Allow-Headers: Content-Type, X-Charm-Token, Range\r\n"
        hdr += "Access-Control-Expose-Headers: Content-Range, Accept-Ranges, Content-Length\r\n"
        hdr += "Connection: close\r\n"
        for (k, v) in extra {
            hdr += "\(k): \(v)\r\n"
        }
        hdr += "\r\n"

        // R4: Stream file-backed responses (e.g. MP4 video ranges) directly via FileHandle without loading into RAM!
        if let fUrl = resp.fileURL, !isHead, finalStatus != 416, contentLen > 0 {
            let startOff = UInt64(byteRange?.lowerBound ?? 0)
            guard let fh = try? FileHandle(forReadingFrom: fUrl) else {
                conn.cancel()
                return
            }
            try? fh.seek(toOffset: startOff)
            conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
                if err != nil {
                    try? fh.close()
                    conn.cancel()
                    return
                }
                self?.sendNextFileChunk(conn: conn, handle: fh, remaining: contentLen)
            })
            return
        }

        var wire = Data(hdr.utf8)
        if !isHead && finalStatus != 416 {
            if let r = byteRange {
                wire.append(resp.body[r.lowerBound...r.upperBound])
            } else {
                wire.append(resp.body)
            }
        }
        let closeDelay: Double = wire.count > 262_144 ? 0.35 : 0.08
        conn.send(content: wire, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            self.queue.asyncAfter(deadline: .now() + closeDelay) {
                conn.cancel()
            }
        })
    }

    private func sendNextFileChunk(conn: NWConnection, handle: FileHandle, remaining: Int) {
        if remaining <= 0 {
            try? handle.close()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                self.queue.asyncAfter(deadline: .now() + 0.15) { conn.cancel() }
            })
            return
        }
        let toRead = min(65_536, remaining)
        guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
            try? handle.close()
            conn.cancel()
            return
        }
        let nextRem = remaining - chunk.count
        conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            self?.sendNextFileChunk(conn: conn, handle: handle, remaining: nextRem)
        })
    }

    /// Streams audio files to the ESP32-S3 over local Wi-Fi in sequential 16 KB chunks,
    /// waiting for each chunk's TCP send completion so the ESP32 NEVER gets a premature TCP RST!
    private func sendPacedStreamResponse(conn: NWConnection, resp: LocalHTTPResponse) {
        if resp.status != 200 {
            sendResponse(conn: conn, resp: resp)
            return
        }
        if let fUrl = resp.fileURL,
           let fileSize = (try? FileManager.default.attributesOfItem(atPath: fUrl.path)[.size] as? NSNumber)?.intValue,
           let fh = try? FileHandle(forReadingFrom: fUrl) {
            var hdr = "HTTP/1.1 200 OK\r\n"
            hdr += "Content-Type: \(resp.contentType)\r\n"
            hdr += "Content-Length: \(fileSize)\r\n"
            hdr += "Connection: close\r\n\r\n"
            conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
                if err != nil { try? fh.close(); conn.cancel(); return }
                self?.sendNextPacedFileChunk(conn: conn, handle: fh, remaining: fileSize)
            })
            return
        }
        var hdr = "HTTP/1.1 200 OK\r\n"
        hdr += "Content-Type: \(resp.contentType)\r\n"
        hdr += "Content-Length: \(resp.body.count)\r\n"
        hdr += "Connection: close\r\n\r\n"
        let hdrData = Data(hdr.utf8)
        conn.send(content: hdrData, completion: .contentProcessed { [weak self] err in
            if err != nil { conn.cancel(); return }
            self?.sendNextStreamChunk(conn: conn, body: resp.body, offset: 0)
        })
    }

    private func sendNextPacedFileChunk(conn: NWConnection, handle: FileHandle, remaining: Int) {
        switch conn.state {
        case .cancelled, .failed:
            try? handle.close()
            return
        default:
            break
        }
        if remaining <= 0 {
            try? handle.close()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { _, _, _, _ in conn.cancel() }
                self.queue.asyncAfter(deadline: .now() + 30.0) { conn.cancel() }
            })
            return
        }
        let toRead = min(16384, remaining)
        guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else {
            try? handle.close()
            conn.cancel()
            return
        }
        let nextRem = remaining - chunk.count
        conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil { try? handle.close(); conn.cancel(); return }
            self?.sendNextPacedFileChunk(conn: conn, handle: handle, remaining: nextRem)
        })
    }

    private func sendNextStreamChunk(conn: NWConnection, body: Data, offset: Int) {
        switch conn.state {
        case .cancelled, .failed:
            return
        default:
            break
        }
        if offset >= body.count {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                // Clean TCP half-close: wait for ESP32's own FIN once it finishes draining all PCM bytes!
                conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { _, _, _, _ in
                    conn.cancel()
                }
                self.queue.asyncAfter(deadline: .now() + 30.0) {
                    conn.cancel()
                }
            })
            return
        }
        let chunkSize = 16384
        let end = min(body.count, offset + chunkSize)
        let slice = Data(body[offset..<end])
        conn.send(content: slice, completion: .contentProcessed { [weak self] err in
            if err != nil { conn.cancel(); return }
            self?.sendNextStreamChunk(conn: conn, body: body, offset: end)
        })
    }

    /// Parses simple multipart/form-data fields & uploaded binary file cleanly.
    static func parseMultipart(body: Data, contentType: String) -> (fields: [String: String], fileData: Data?, filename: String?) {
        guard let bRange = contentType.range(of: "boundary=") else { return ([:], nil, nil) }
        var boundary = String(contentType[bRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        if let semi = boundary.firstIndex(of: ";") { boundary = String(boundary[..<semi]) }
        boundary = boundary.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let delim = Data("--\(boundary)".utf8)
        let crlf2 = Data("\r\n\r\n".utf8)

        var fields: [String: String] = [:]
        var fileData: Data? = nil
        var filename: String? = nil

        var searchStart = body.startIndex
        while let found = body.range(of: delim, in: searchStart..<body.endIndex) {
            let partStart = found.upperBound
            guard partStart < body.endIndex else { break }
            // Check closing "--"
            if body.count >= partStart + 2 && body[partStart] == 45 && body[partStart + 1] == 45 { break }
            let nextDelim = body.range(of: delim, in: partStart..<body.endIndex)?.lowerBound ?? body.endIndex
            searchStart = nextDelim

            guard let hdrEnd = body.range(of: crlf2, in: partStart..<nextDelim) else { continue }
            let hdrStr = String(data: body[partStart..<hdrEnd.lowerBound], encoding: .utf8) ?? ""
            var dataEnd = nextDelim
            if dataEnd >= hdrEnd.upperBound + 2 && body[dataEnd - 2] == 13 && body[dataEnd - 1] == 10 {
                dataEnd -= 2
            }
            let partData = Data(body[hdrEnd.upperBound..<dataEnd])

            // R3: Extract name="..." and optional filename="..." without matching `name=` inside `filename=`
            var fieldName: String? = nil
            var partFile: String? = nil
            let nsHdr = hdrStr as NSString
            let fullRange = NSRange(location: 0, length: nsHdr.length)
            if let nameRx = try? NSRegularExpression(pattern: "(?:^|[;\\s])name=\"([^\"]+)\""),
               let m = nameRx.firstMatch(in: hdrStr, range: fullRange), m.numberOfRanges > 1 {
                fieldName = nsHdr.substring(with: m.range(at: 1))
            }
            if let fileRx = try? NSRegularExpression(pattern: "(?:^|[;\\s])filename=\"([^\"]+)\""),
               let m = fileRx.firstMatch(in: hdrStr, range: fullRange), m.numberOfRanges > 1 {
                partFile = nsHdr.substring(with: m.range(at: 1))
            }

            if let pf = partFile, !pf.isEmpty {
                fileData = partData
                filename = pf
            } else if let fn = fieldName {
                fields[fn] = String(data: partData, encoding: .utf8) ?? ""
            }
        }
        return (fields, fileData, filename)
    }
}
