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
    private(set) var isReady: Bool = false
    private(set) var port: UInt16 = 4019
    private(set) var lanRelayPort: UInt16 = 4020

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
        stateLock.lock()
        let forceRebind = needsSocketRefresh
        needsSocketRefresh = false
        stateLock.unlock()

        if forceRebind {
            listener?.cancel()
            listener = nil
            if !PhoneMusicVault.shared.hasActiveAudio() {
                lanRelayListener?.cancel()
                lanRelayListener = nil
            }
        } else if let l = listener {
            switch l.state {
            case .ready:
                break
            default:
                l.cancel()
                listener = nil
            }
        }
        start()
    }

    func whenReady(_ block: @escaping () -> Void) {
        stateLock.lock()
        if isReady {
            stateLock.unlock()
            DispatchQueue.main.async(execute: block)
            return
        }
        readyCallbacks.append(block)
        stateLock.unlock()
    }

    private func markReady() {
        stateLock.lock()
        isReady = true
        let cbs = readyCallbacks
        readyCallbacks.removeAll()
        stateLock.unlock()
        for cb in cbs {
            DispatchQueue.main.async(execute: cb)
        }
    }

    func start() {
        registerLifecycleRecovery()
        if let l = listener {
            switch l.state {
            case .failed, .cancelled:
                l.cancel()
                listener = nil
            default:
                break
            }
        }
        if listener == nil {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
                let l = try NWListener(using: params)
                l.stateUpdateHandler = { [weak self] st in
                    switch st {
                    case .ready:
                        if let p = l.port?.rawValue { self?.port = p }
                        self?.markReady()
                    case .failed, .cancelled:
                        if self?.listener === l { self?.listener = nil }
                    default:
                        break
                    }
                }
                l.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                l.start(queue: queue)
                listener = l
            } catch {
                // Fallback to ephemeral loopback port if 4019 busy
                if let l = try? NWListener(using: .tcp) {
                    l.stateUpdateHandler = { [weak self] st in
                        switch st {
                        case .ready:
                            if let p = l.port?.rawValue { self?.port = p }
                            self?.markReady()
                        case .failed, .cancelled:
                            if self?.listener === l { self?.listener = nil }
                        default:
                            break
                        }
                    }
                    l.newConnectionHandler = { [weak self] conn in
                        self?.handleConnection(conn)
                    }
                    l.start(queue: queue)
                    listener = l
                }
            }
        }
        ensureLanAudioRelayReady()
    }

    /// Starts (or auto-recovers after iOS background suspension) the LAN audio relay listener (`0.0.0.0:4020`)
    /// so the ESP32-S3 on `CHARM-MAGPUCK` Wi-Fi can stream MP3/WAV songs & lectures straight off the iPhone!
    func ensureLanAudioRelayReady() {
        if let l = lanRelayListener {
            switch l.state {
            case .ready, .setup, .waiting:
                return
            case .failed, .cancelled:
                l.cancel()
                lanRelayListener = nil
            @unknown default:
                return
            }
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let portObj = NWEndpoint.Port(rawValue: lanRelayPort),
           let l = try? NWListener(using: params, on: portObj) {
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .failed, .cancelled:
                    if self?.lanRelayListener === l { self?.lanRelayListener = nil }
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            lanRelayListener = l
        }
    }

    func ensureLanAudioRelayReadyAsync() async {
        ensureLanAudioRelayReady()
        for _ in 0..<12 {
            if let l = lanRelayListener, case .ready = l.state { return }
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
        listener?.cancel()
        listener = nil
        lanRelayListener?.cancel()
        lanRelayListener = nil
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        let acc = RequestAccumulator()
        receiveNext(conn: conn, acc: acc)
    }

    private final class RequestAccumulator: @unchecked Sendable {
        var buffer = Data()
        var headerEnd: Int? = nil
        var contentLength: Int = 0
        var isChunked: Bool = false
        var sentContinue: Bool = false
    }

    private func receiveNext(conn: NWConnection, acc: RequestAccumulator) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if let data, !data.isEmpty {
                acc.buffer.append(data)
            }

            if acc.headerEnd == nil, let sep = acc.buffer.range(of: Data("\r\n\r\n".utf8)) {
                acc.headerEnd = sep.upperBound
                let hdrText = String(data: acc.buffer[..<sep.lowerBound], encoding: .utf8) ?? ""
                for line in hdrText.components(separatedBy: "\r\n").dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if k == "content-length" {
                            acc.contentLength = Int(v) ?? 0
                        } else if k == "transfer-encoding" && v.lowercased().contains("chunked") {
                            acc.isChunked = true
                        } else if k == "expect" && v.lowercased().contains("100-continue") && !acc.sentContinue {
                            acc.sentContinue = true
                            conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                        }
                    }
                }
            }

            if let hEnd = acc.headerEnd {
                if acc.isChunked {
                    if acc.buffer[hEnd...].range(of: Data("0\r\n\r\n".utf8)) != nil || isComplete || error != nil {
                        self.dispatchRaw(conn: conn, raw: acc.buffer, headerEnd: hEnd, isChunked: true)
                        return
                    }
                } else {
                    let bodyHave = acc.buffer.count - hEnd
                    if bodyHave >= acc.contentLength || isComplete || error != nil {
                        self.dispatchRaw(conn: conn, raw: acc.buffer, headerEnd: hEnd, isChunked: false)
                        return
                    }
                }
            } else if isComplete || error != nil {
                conn.cancel()
                return
            }

            self.receiveNext(conn: conn, acc: acc)
        }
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
            guard let sz = Int(sizeStr, radix: 16), sz > 0 else { break }
            let bodyStart = lineEnd.upperBound
            let bodyEnd = min(data.endIndex, bodyStart + sz)
            out.append(data[bodyStart..<bodyEnd])
            idx = min(data.endIndex, bodyEnd + 2)
        }
        return out
    }

    private func dispatchRaw(conn: NWConnection, raw: Data, headerEnd: Int, isChunked: Bool) {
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

        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let colon = l.firstIndex(of: ":") {
                let k = l[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let rawBody = raw.count > headerEnd ? Data(raw[headerEnd...]) : Data()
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

    private func parseByteRange(_ header: String, total: Int) -> ClosedRange<Int>? {
        guard total > 0 else { return nil }
        let s = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard s.hasPrefix("bytes=") else { return nil }
        let spec = String(s.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            // Suffix range: bytes=-N
            guard let suf = Int(parts[1]), suf > 0 else { return nil }
            let start = max(0, total - suf)
            return start...(total - 1)
        }
        guard let start = Int(parts[0]), start >= 0, start < total else { return nil }
        let end: Int
        if parts[1].isEmpty {
            end = total - 1
        } else if let e = Int(parts[1]) {
            end = min(total - 1, max(start, e))
        } else {
            return nil
        }
        return start...end
    }

    private func sendResponse(conn: NWConnection, req: LocalHTTPRequest? = nil, resp: LocalHTTPResponse) {
        let total = resp.body.count
        var finalStatus = resp.status
        var outBody = resp.body
        var extra = resp.extraHeaders
        extra["Accept-Ranges"] = "bytes"

        if resp.status == 200,
           total > 0,
           let rangeHdr = req?.headers["range"],
           let byteRange = parseByteRange(rangeHdr, total: total) {
            finalStatus = 206
            outBody = Data(resp.body[byteRange.lowerBound...byteRange.upperBound])
            extra["Content-Range"] = "bytes \(byteRange.lowerBound)-\(byteRange.upperBound)/\(total)"
        }

        let isHead = (req?.method == "HEAD")
        let contentLen = outBody.count
        let reason: String = {
            switch finalStatus {
            case 200: return "OK"
            case 204: return "No Content"
            case 206: return "Partial Content"
            case 302: return "Found"
            case 400: return "Bad Request"
            case 404: return "Not Found"
            case 416: return "Range Not Satisfiable"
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

        var wire = Data(hdr.utf8)
        if !isHead {
            wire.append(outBody)
        }
        let closeDelay: Double = wire.count > 262_144 ? 0.35 : 0.08
        conn.send(content: wire, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            self.queue.asyncAfter(deadline: .now() + closeDelay) {
                conn.cancel()
            }
        })
    }

    /// Streams audio files to the ESP32-S3 over local Wi-Fi in sequential 16 KB chunks,
    /// waiting for each chunk's TCP send completion so the ESP32 NEVER gets a premature TCP RST!
    private func sendPacedStreamResponse(conn: NWConnection, resp: LocalHTTPResponse) {
        if resp.status != 200 {
            sendResponse(conn: conn, resp: resp)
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

            // Extract name="..." and optional filename="..."
            var fieldName: String? = nil
            var partFile: String? = nil
            if let nr = hdrStr.range(of: "name=\"") {
                if let endQ = hdrStr[nr.upperBound...].firstIndex(of: "\"") {
                    fieldName = String(hdrStr[nr.upperBound..<endQ])
                }
            }
            if let fr = hdrStr.range(of: "filename=\"") {
                if let endQ = hdrStr[fr.upperBound...].firstIndex(of: "\"") {
                    partFile = String(hdrStr[fr.upperBound..<endQ])
                }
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
