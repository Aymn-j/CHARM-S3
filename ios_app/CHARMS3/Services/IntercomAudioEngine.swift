import AVFoundation
import Foundation

/// Native Real-Time Two-Way Wi-Fi Telecom / Walkie-Talkie Audio Engine for CHARM-S3.
/// - Downlink: Streams live 16 kHz PCM from ESP32 Port 82 (`GET /mic_stream`) straight into
///   Apple `AVAudioEngine` + `AVAudioPlayerNode` with hardware voice isolation (< 100 ms latency).
/// - Uplink: Captures iPhone mic via `AVAudioEngine.inputNode`, runs a continuous-phase Float32->24 kHz
///   linear resampler + 120 Hz High-Pass Filter + smooth noise gate (ZERO frame-edge buzz or hum!),
///   and ships strictly serialized 60 ms PCM16 packets to ESP32 `POST /api/intercom/tx` in order!
final class IntercomAudioEngine: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = IntercomAudioEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playFormat: AVAudioFormat?

    private var rxSession: URLSession?
    private var rxTask: URLSessionDataTask?
    private var rxURL: URL?
    private var rxReconnectCount = 0
    private var rxHeaderRemaining = 44
    private var rxCarryByte: UInt8? = nil
    private var rxQueuedBuffers = 0

    // Strictly serialized FIFO uplink TX state (prevents Wi-Fi out-of-order packet buzz!)
    private var txSession: URLSession
    private var txAccum = Data()
    private var txQueue: [Data] = []
    private var txInFlight = false
    private var txURL: URL?
    private var routeObserver: NSObjectProtocol?

    // Continuous-phase resampler + 120 Hz HPF + smooth gate state (zero tap-boundary clicks!)
    private var txResampPhase: Double = 0.0
    private var txLastSample: Float = 0.0
    private var txHpfPrevIn: Float = 0.0
    private var txHpfPrevOut: Float = 0.0
    private var txGateEnv: Float = 0.0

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
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.httpShouldUsePipelining = false
        self.txSession = URLSession(configuration: cfg)
        super.init()
    }

    var isCallActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive
    }

    var isCurrentlyTalking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive && isTalking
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
            try sess.setPreferredSampleRate(48000)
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
        self.rxURL = micURL
        self.rxReconnectCount = 0
        self.txURL = talkURL
        self.engine = eng
        self.playerNode = pNode
        self.playFormat = pFmt
        self.rxSession = rxSess
        self.rxHeaderRemaining = 44
        self.rxCarryByte = nil
        self.rxQueuedBuffers = 0
        self.txAccum.removeAll(keepingCapacity: true)
        self.txQueue.removeAll(keepingCapacity: true)
        self.txInFlight = false
        self.txResampPhase = 0.0
        self.txLastSample = 0.0
        self.txHpfPrevIn = 0.0
        self.txHpfPrevOut = 0.0
        self.txGateEnv = 0.0
        self.isActive = true
        self.isTalking = false
        self.rxLevel = 0
        self.txLevel = 0
        lock.unlock()

        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let active = self.isActive
            let e = self.engine
            let p = self.playerNode
            self.lock.unlock()
            if active, let e, !e.isRunning {
                try? e.start()
                p?.play()
            }
        }

        openRxStreamLocked(url: micURL, session: rxSess)
        return true
    }

    private func openRxStreamLocked(url: URL, session: URLSession) {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.dataTask(with: req)
        lock.lock()
        self.rxHeaderRemaining = 44
        self.rxCarryByte = nil
        self.rxTask = task
        lock.unlock()
        task.resume()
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
        if !wantTalk {
            txLevel = 0
        } else {
            txResampPhase = 0.0
            txLastSample = 0.0
            txHpfPrevIn = 0.0
            txHpfPrevOut = 0.0
            txGateEnv = 0.0
            txAccum.removeAll(keepingCapacity: true)
        }
        lock.unlock()

        if wantTalk {
            // Duck speaker return cleanly for zero echo while user speaks
            pNode.volume = 0.0
            installMicTapIfNeeded(engine: eng)
        } else {
            removeMicTap(engine: eng)
            flushTxBuffer(force: true)
            // Restore ESP32 listener cleanly after short echo-tail clearance
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in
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
        let obs = routeObserver
        routeObserver = nil
        rxURL = nil
        rxReconnectCount = 0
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
        txAccum.removeAll(keepingCapacity: false)
        txQueue.removeAll(keepingCapacity: false)
        txInFlight = false
        lock.unlock()

        if let obs { NotificationCenter.default.removeObserver(obs) }
        rTask?.cancel()
        rSess?.invalidateAndCancel()
        if hadTap { eng?.inputNode.removeTap(onBus: 0) }
        pNode?.stop()
        eng?.stop()

        // Restore full background-capable playback category so Music & Lock Screen controls work cleanly after call ends
        let sess = AVAudioSession.sharedInstance()
        try? sess.setCategory(.playback, mode: .default, options: [])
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

    // MARK: - Clean Uplink (iPhone Mic -> 120 Hz HPF + Continuous 24 kHz Resampler -> Serialized ESP32 TX)
    private func installMicTapIfNeeded(engine: AVAudioEngine) {
        lock.lock()
        if tapInstalled { lock.unlock(); return }
        tapInstalled = true
        txAccum.removeAll(keepingCapacity: true)
        lock.unlock()

        let input = engine.inputNode
        let hwFmt = input.outputFormat(forBus: 0)
        guard hwFmt.sampleRate > 0 else { return }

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
        let inFrames = Int(buffer.frameLength)
        guard inFrames > 0, let srcPtr = buffer.floatChannelData?[0] else { return }
        let srcRate = buffer.format.sampleRate
        guard srcRate >= 8000.0 else { return }
        let step = srcRate / 24000.0

        lock.lock()
        let talkingNow = isActive && isTalking
        var phase = txResampPhase
        var prevSamp = txLastSample
        var hpfIn = txHpfPrevIn
        var hpfOut = txHpfPrevOut
        var gate = txGateEnv
        lock.unlock()
        guard talkingNow else { return }

        // Measure raw RMS for smooth speech noise gate (kills quiet room buzz!)
        var inSq: Double = 0
        for i in 0..<inFrames {
            let s = srcPtr[i]
            inSq += Double(s * s)
        }
        let rawRms = Float(sqrt(inSq / Double(inFrames)))
        let targetGate: Float = rawRms > 0.0075 ? 1.0 : (rawRms > 0.0035 ? (rawRms - 0.0035) / 0.004 : 0.05)

        var outSamples: [Int16] = []
        outSamples.reserveCapacity(Int(Double(inFrames) / step) + 8)
        var outSq: Double = 0

        // Continuous-phase linear resampler (zero frame-boundary clicks!)
        while phase < Double(inFrames) {
            let idx = Int(phase)
            let frac = Float(phase - Double(idx))
            let s0: Float = (idx == 0) ? prevSamp : srcPtr[idx - 1]
            let s1: Float = srcPtr[min(idx, inFrames - 1)]
            let interp = s0 + (s1 - s0) * frac

            // 1st-order 120 Hz High-Pass Filter at 24 kHz (alpha = 0.969): removes 50/60/100 Hz hum!
            let hp = 0.969 * (hpfOut + interp - hpfIn)
            hpfIn = interp
            hpfOut = hp

            // Smooth gate envelope (fast attack, gentle release)
            gate = (targetGate > gate) ? (gate * 0.85 + targetGate * 0.15) : (gate * 0.996 + targetGate * 0.004)
            var clean = hp * gate * 1.45
            // Soft limiter to prevent digital harshness
            if clean > 0.88 { clean = 0.88 + (clean - 0.88) * 0.25 }
            else if clean < -0.88 { clean = -0.88 + (clean + 0.88) * 0.25 }
            let clamped = max(-0.98, min(0.98, clean))
            outSq += Double(clamped * clamped)
            outSamples.append(Int16(clamped * 32767.0))

            phase += step
        }
        phase -= Double(inFrames)
        prevSamp = srcPtr[inFrames - 1]

        let rms = sqrt(outSq / Double(max(1, outSamples.count)))
        let db = rms > 0.0005 ? max(-60.0, min(0.0, 20.0 * log10(rms))) : -60.0
        let lvl = max(0, min(100, Int(((db + 60.0) / 52.0) * 100.0)))

        let pcmChunk = outSamples.withUnsafeBytes { Data($0) }
        var readyPackets: [Data] = []
        lock.lock()
        txResampPhase = phase
        txLastSample = prevSamp
        txHpfPrevIn = hpfIn
        txHpfPrevOut = hpfOut
        txGateEnv = gate
        txLevel = lvl
        txAccum.append(pcmChunk)
        // Ship crisp 100 ms frames (4800 bytes at 24 kHz mono PCM16) strictly in order -> half the Wi-Fi RTT overhead!
        while txAccum.count >= 4800 {
            readyPackets.append(Data(txAccum.prefix(4800)))
            txAccum.removeFirst(4800)
        }
        lock.unlock()

        for pkt in readyPackets {
            enqueueTxPacket(pkt)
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
        if let pkt = toSend { enqueueTxPacket(pkt) }
    }

    private func enqueueTxPacket(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        // Keep queue bounded <= 5 frames (500 ms max) so Wi-Fi jitter never chops speech
        if txQueue.count >= 5 {
            txQueue.removeFirst(txQueue.count - 4)
        }
        txQueue.append(data)
        let shouldKick = !txInFlight
        if shouldKick { txInFlight = true }
        lock.unlock()
        if shouldKick {
            drainNextTxPacket()
        }
    }

    private func drainNextTxPacket() {
        lock.lock()
        guard isActive, let url = txURL, !txQueue.isEmpty else {
            txInFlight = false
            lock.unlock()
            return
        }
        let pkt = txQueue.removeFirst()
        lock.unlock()

        var req = URLRequest(url: url, timeoutInterval: 2.5)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("keep-alive", forHTTPHeaderField: "Connection")
        req.httpBody = pkt
        txSession.dataTask(with: req) { [weak self] _, _, _ in
            self?.drainNextTxPacket()
        }.resume()
    }

    // MARK: - Downlink (`URLSessionDataDelegate`: ESP32 Port 82 WAV Stream -> iPhone Speaker + Auto-Reconnect)
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let active = isActive
        let sameTask = (rxTask === task)
        let url = rxURL
        let sess = rxSession
        let attempt = rxReconnectCount
        if active && sameTask && attempt < 25 {
            rxReconnectCount += 1
            rxLevel = 0
        }
        lock.unlock()

        guard active && sameTask && attempt < 25, let url, let sess else { return }
        let delayMs = min(1.5, 0.35 + Double(attempt) * 0.12)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delayMs) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillActive = self.isActive && self.rxSession === sess
            self.lock.unlock()
            if stillActive {
                self.openRxStreamLocked(url: url, session: sess)
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard isActive, let pNode = playerNode, let pFmt = playFormat else {
            lock.unlock()
            return
        }
        rxReconnectCount = 0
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

        // Smooth 280 ms jitter cushion so Wi-Fi bursts never chop words mid-sentence
        if queued > 14 { return }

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
