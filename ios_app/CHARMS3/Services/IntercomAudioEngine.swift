import AVFoundation
import Foundation

/// Native Real-Time Two-Way Wi-Fi Telecom / Walkie-Talkie Audio Engine for CHARM-S3.
/// - Downlink: Streams live 16 kHz PCM from ESP32 Port 82 (`GET /mic_stream`) straight into
///   Apple `AVAudioEngine` + `AVAudioPlayerNode` with hardware voice isolation (< 100 ms latency).
/// - Uplink: Captures iPhone mic via `AVAudioEngine.inputNode`, converts to 24 kHz 16-bit mono PCM
///   in 100 ms frames, and posts directly to ESP32 `POST /api/intercom/tx` while cleanly ducking
///   speaker playback to prevent acoustic feedback!
final class IntercomAudioEngine: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = IntercomAudioEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playFormat: AVAudioFormat?

    private var rxSession: URLSession?
    private var rxTask: URLSessionDataTask?
    private var rxHeaderRemaining = 44
    private var rxCarryByte: UInt8? = nil
    private var rxQueuedBuffers = 0

    private var txSession: URLSession
    private var txConverter: AVAudioConverter?
    private var txOutFormat: AVAudioFormat?
    private var txAccum = Data()
    private var txURL: URL?

    private var isActive = false
    private var isTalking = false
    private var tapInstalled = false
    private var rxLevel: Int = 0
    private var txLevel: Int = 0
    private var espBaseHost: String = "http://192.168.4.1"

    private override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 5.0
        self.txSession = URLSession(configuration: cfg)
        super.init()
    }

    func start(espHost: String) -> Bool {
        stop()
        PhoneMusicVault.shared.stopAll()

        let normalized = CharmAPIClient.normalizeBase(espHost)
        guard let hostComps = URLComponents(string: normalized), let host = hostComps.host else {
            return false
        }
        let micURLStr = "http://\(host):82/mic_stream"
        let talkURLStr = "\(normalized)/api/intercom/tx"
        guard let micURL = URL(string: micURLStr), let talkURL = URL(string: talkURLStr) else {
            return false
        }

        // Configure Apple hardware Voice Chat session (loudspeaker + AirPods + hardware AEC)
        let sess = AVAudioSession.sharedInstance()
        do {
            try sess.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try sess.setPreferredSampleRate(24000)
            try sess.setPreferredIOBufferDuration(0.02)
            try sess.setActive(true)
        } catch {
            return false
        }

        let eng = AVAudioEngine()
        let pNode = AVAudioPlayerNode()
        guard let pFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else {
            return false
        }
        // Touch inputNode before eng.start() so CoreAudio initializes the hardware mic bus immediately
        _ = eng.inputNode.outputFormat(forBus: 0)
        eng.attach(pNode)
        eng.connect(pNode, to: eng.mainMixerNode, format: pFmt)
        eng.prepare()

        do {
            try eng.start()
            pNode.volume = 1.0
            pNode.play()
        } catch {
            return false
        }

        let rxCfg = URLSessionConfiguration.ephemeral
        rxCfg.timeoutIntervalForRequest = 30
        rxCfg.timeoutIntervalForResource = 3600
        let rxSess = URLSession(configuration: rxCfg, delegate: self, delegateQueue: nil)

        lock.lock()
        self.espBaseHost = normalized
        self.txURL = talkURL
        self.engine = eng
        self.playerNode = pNode
        self.playFormat = pFmt
        self.rxSession = rxSess
        self.rxHeaderRemaining = 44
        self.rxCarryByte = nil
        self.rxQueuedBuffers = 0
        self.txAccum.removeAll(keepingCapacity: true)
        self.isActive = true
        self.isTalking = false
        self.rxLevel = 0
        self.txLevel = 0
        lock.unlock()

        var req = URLRequest(url: micURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let task = rxSess.dataTask(with: req)
        lock.lock(); self.rxTask = task; lock.unlock()
        task.resume()
        return true
    }

    func setTalking(_ wantTalk: Bool) {
        lock.lock()
        guard isActive, let eng = engine, let pNode = playerNode else {
            lock.unlock()
            return
        }
        if wantTalk == isTalking {
            lock.unlock()
            return
        }
        isTalking = wantTalk
        if !wantTalk { txLevel = 0 }
        lock.unlock()

        if wantTalk {
            // Duck speaker return cleanly for zero echo while user speaks
            pNode.volume = 0.0
            installMicTapIfNeeded(engine: eng)
        } else {
            removeMicTap(engine: eng)
            flushTxBuffer(force: true)
            // Restore ESP32 listener cleanly after short echo-tail clearance
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillListen = self.isActive && !self.isTalking
                let pn = self.playerNode
                self.lock.unlock()
                if stillListen { pn?.volume = 1.0 }
            }
        }
    }

    func stop() {
        lock.lock()
        let eng = engine
        let pNode = playerNode
        let rTask = rxTask
        let rSess = rxSession
        let hadTap = tapInstalled
        isActive = false
        isTalking = false
        tapInstalled = false
        rxLevel = 0
        txLevel = 0
        rxQueuedBuffers = 0
        rxTask = nil
        rxSession = nil
        engine = nil
        playerNode = nil
        txConverter = nil
        txAccum.removeAll(keepingCapacity: false)
        lock.unlock()

        rTask?.cancel()
        rSess?.invalidateAndCancel()
        if hadTap { eng?.inputNode.removeTap(onBus: 0) }
        pNode?.stop()
        eng?.stop()

        // Restore loud media playback category so Music & Voice Notes play cleanly after call ends
        let sess = AVAudioSession.sharedInstance()
        try? sess.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? sess.setActive(true)
    }

    func statusJSON() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return [
            "active": isActive,
            "talking": isTalking,
            "rx_level": rxLevel,
            "tx_level": txLevel
        ]
    }

    // MARK: - Uplink (iPhone Mic -> 24 kHz Mono PCM16 -> ESP32 Speaker)
    private func installMicTapIfNeeded(engine: AVAudioEngine) {
        lock.lock()
        if tapInstalled { lock.unlock(); return }
        tapInstalled = true
        txAccum.removeAll(keepingCapacity: true)
        lock.unlock()

        let input = engine.inputNode
        let hwFmt = input.outputFormat(forBus: 0)
        guard hwFmt.sampleRate > 0,
              let targetFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: hwFmt, to: targetFmt) else {
            return
        }
        lock.lock()
        txOutFormat = targetFmt
        txConverter = conv
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: hwFmt) { [weak self] buffer, _ in
            self?.processMicBuffer(buffer)
        }
    }

    private func removeMicTap(engine: AVAudioEngine) {
        lock.lock()
        let was = tapInstalled
        tapInstalled = false
        lock.unlock()
        if was {
            engine.inputNode.removeTap(onBus: 0)
        }
    }

    private func processMicBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let talkingNow = isActive && isTalking
        let conv = txConverter
        let outFmt = txOutFormat
        lock.unlock()
        guard talkingNow, let conv, let outFmt else { return }

        let ratio = outFmt.sampleRate / max(8000.0, buffer.format.sampleRate)
        let outCap = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCap) else { return }

        var supplied = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }

        let frames = Int(outBuf.frameLength)
        guard frames > 0, let ch0 = outBuf.int16ChannelData?[0] else { return }

        // Measure live voice RMS for pulsing Talk ring
        var sumSq: Double = 0
        for i in 0..<frames {
            let v = Double(ch0[i]) / 32768.0
            sumSq += v * v
        }
        let rms = sqrt(sumSq / Double(frames))
        let db = rms > 0.0005 ? max(-60.0, min(0.0, 20.0 * log10(rms))) : -60.0
        let lvl = max(0, min(100, Int(((db + 60.0) / 52.0) * 100.0)))

        let pcmChunk = Data(bytes: ch0, count: frames * 2)
        var toSend: Data? = nil
        lock.lock()
        txLevel = lvl
        txAccum.append(pcmChunk)
        // Send crisp ~100 ms frames (4800 bytes at 24 kHz mono PCM16)
        if txAccum.count >= 4800 {
            toSend = txAccum
            txAccum = Data(capacity: 5200)
        }
        lock.unlock()

        if let pkt = toSend {
            postPcmToEsp(pkt)
        }
    }

    private func flushTxBuffer(force: Bool) {
        var toSend: Data? = nil
        lock.lock()
        if force && txAccum.count >= 320 {
            toSend = txAccum
            txAccum = Data()
        }
        lock.unlock()
        if let pkt = toSend { postPcmToEsp(pkt) }
    }

    private func postPcmToEsp(_ data: Data) {
        lock.lock()
        let url = txURL
        lock.unlock()
        guard let url, !data.isEmpty else { return }
        var req = URLRequest(url: url, timeoutInterval: 2.5)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        txSession.dataTask(with: req).resume()
    }

    // MARK: - Downlink (`URLSessionDataDelegate`: ESP32 Port 82 WAV Stream -> iPhone Speaker)
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard isActive, let pNode = playerNode, let pFmt = playFormat else {
            lock.unlock()
            return
        }
        var slice = data
        if rxHeaderRemaining > 0 {
            let skip = min(rxHeaderRemaining, slice.count)
            rxHeaderRemaining -= skip
            slice = slice.dropFirst(skip)
        }
        if slice.isEmpty {
            lock.unlock()
            return
        }
        var pcm = Data()
        if let carry = rxCarryByte {
            pcm.append(carry)
            rxCarryByte = nil
        }
        pcm.append(slice)
        if pcm.count % 2 == 1 {
            rxCarryByte = pcm.removeLast()
        }
        let queued = rxQueuedBuffers
        let talkingNow = isTalking
        lock.unlock()

        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return }

        // Prevent drift if Wi-Fi bursts multiple frames
        if queued > 5 { return }

        guard let buf = AVAudioPCMBuffer(pcmFormat: pFmt, frameCapacity: AVAudioFrameCount(sampleCount)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(sampleCount)

        var sumSq: Double = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let s = Float(Int16(littleEndian: samples[i])) / 32768.0
                dst[i] = s
                sumSq += Double(s * s)
            }
        }
        let rms = sqrt(sumSq / Double(sampleCount))
        let db = rms > 0.0005 ? max(-60.0, min(0.0, 20.0 * log10(rms))) : -60.0
        let lvl = talkingNow ? 0 : max(0, min(100, Int(((db + 60.0) / 54.0) * 100.0)))

        lock.lock()
        rxLevel = lvl
        rxQueuedBuffers += 1
        lock.unlock()

        pNode.scheduleBuffer(buf) { [weak self] in
            self?.lock.lock()
            if let s = self { s.rxQueuedBuffers = max(0, s.rxQueuedBuffers - 1) }
            self?.lock.unlock()
        }
    }
}
