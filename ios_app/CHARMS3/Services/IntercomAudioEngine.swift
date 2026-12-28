import AVFoundation
import Foundation
import Network

/// Standard Intel/DVI 4:1 IMA-ADPCM codec matching ESP32 `puck_intercom.h` bit-for-bit.
/// Cuts two-way intercom Wi-Fi airtime by 4x for dramatically better range and zero stutter!
private struct ImaAdpcmCodec {
    static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]
    static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
        598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878,
        2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
        6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    var pred: Int = 0
    var index: Int = 0

    mutating func reset() { pred = 0; index = 0 }

    mutating func encodeNibble(_ sample: Int16) -> UInt8 {
        var step = Self.stepTable[index]
        var diff = Int(sample) - pred
        var nib: UInt8 = 0
        if diff < 0 { nib = 8; diff = -diff }
        var vpdiff = step >> 3
        if diff >= step { nib |= 4; diff -= step; vpdiff += step }
        step >>= 1
        if diff >= step { nib |= 2; diff -= step; vpdiff += step }
        step >>= 1
        if diff >= step { nib |= 1; vpdiff += step }
        pred += (nib & 8) != 0 ? -vpdiff : vpdiff
        pred = max(-32768, min(32767, pred))
        index = max(0, min(88, index + Self.indexTable[Int(nib & 15)]))
        return nib & 0x0F
    }

    mutating func encodeFramedPacket(pcmBytes: Data, seq: UInt16) -> Data {
        let sampleCount = (pcmBytes.count / 2) & ~1
        let pairs = sampleCount / 2
        let payloadLen = UInt16(4 + pairs)
        var out = Data(capacity: 4 + Int(payloadLen))
        var seqLE = seq.littleEndian
        var lenLE = payloadLen.littleEndian
        var predLE = Int16(max(-32768, min(32767, pred))).littleEndian
        out.append(Data(bytes: &seqLE, count: 2))
        out.append(Data(bytes: &lenLE, count: 2))
        out.append(Data(bytes: &predLE, count: 2))
        out.append(UInt8(max(0, min(88, index))))
        out.append(0)
        pcmBytes.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<pairs {
                let lo = encodeNibble(Int16(littleEndian: samples[i * 2]))
                let hi = encodeNibble(Int16(littleEndian: samples[i * 2 + 1]))
                out.append(lo | (hi << 4))
            }
        }
        return out
    }

    static func decodeBlock(_ payload: Data) -> [Int16] {
        guard payload.count >= 5 else { return [] }
        let b = [UInt8](payload)
        var pred = Int(Int16(bitPattern: UInt16(b[0]) | (UInt16(b[1]) << 8)))
        var idx = max(0, min(88, Int(b[2])))
        var out: [Int16] = []
        out.reserveCapacity((b.count - 4) * 2)
        for i in 4..<b.count {
            let byte = b[i]
            for nib in [byte & 0x0F, (byte >> 4) & 0x0F] {
                let step = stepTable[idx]
                var vpdiff = step >> 3
                if (nib & 4) != 0 { vpdiff += step }
                if (nib & 2) != 0 { vpdiff += (step >> 1) }
                if (nib & 1) != 0 { vpdiff += (step >> 2) }
                pred += (nib & 8) != 0 ? -vpdiff : vpdiff
                pred = max(-32768, min(32767, pred))
                idx = max(0, min(88, idx + indexTable[Int(nib & 15)]))
                out.append(Int16(pred))
            }
        }
        return out
    }
}

/// Native Real-Time Two-Way Wi-Fi Telecom / Walkie-Talkie Audio Engine for CHARM-S3.
/// - Downlink: Streams live 16 kHz PCM from ESP32 Port 82 (`GET /mic_stream`) straight into
///   Apple `AVAudioEngine` + `AVAudioPlayerNode` with adaptive RX loudness boost, sample-accurate
///   jitter control, HTTP status validation, and auto-reconnect (never permanently gives up!).
/// - Uplink: Captures iPhone mic in full-loudspeaker room mode with adaptive far-field Speech AGC,
///   250 ms hold timer, 120 Hz HPF, soft-knee limiter, anti-alias downsample to 24 kHz,
///   and strictly serialized FIFO TX packets with fast-fail timeout & clean cancellation.
final class IntercomAudioEngine: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = IntercomAudioEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playFormat: AVAudioFormat?

    private var rxSession: URLSession?
    private var rxTask: URLSessionDataTask?
    private var rxURL: URL?
    private var rxFallbackWavURL: URL?
    private var rxUseAdpcm: Bool = true
    private var rxAdpcmBuf = Data()
    private var rxReconnectCount = 0
    private var rxHeaderRemaining = 44
    private var rxCarryByte: UInt8? = nil
    private var rxQueuedFrames: Int = 0
    private var rxAgcGain: Float = 2.6
    private var rxRejected = false

    // FW6: Persistent Port 83 TCP ADPCM uplink + HTTP fallback
    private let txTcpQueue = DispatchQueue(label: "com.charms3.intercom.tx83", qos: .userInteractive)
    private var txTcpConn: NWConnection?
    private var txTcpReady: Bool = false
    private var txTcpHost: String = "192.168.4.1"
    private var txAdpcm = ImaAdpcmCodec()
    private var txSeq: UInt16 = 1

    // Strictly serialized FIFO uplink TX state with generation guard
    private var txSession: URLSession
    private var txAccum = Data()
    private var txQueue: [Data] = []
    private var txInFlight = false
    private var txURL: URL?
    private var txGeneration: UInt64 = 0
    private var talkSeq: UInt64 = 0
    private var routeObserver: NSObjectProtocol?
    private var interruptObserver: NSObjectProtocol?

    // Continuous-phase resampler + 120 Hz HPF + adaptive far-field AGC & gate
    private var txResampPhase: Double = 0.0
    private var txLastSample: Float = 0.0
    private var txHpfPrevIn: Float = 0.0
    private var txHpfPrevOut: Float = 0.0
    private var txGateEnv: Float = 0.16
    private var txNoiseFloor: Float = 0.0018
    private var txHoldSamples: Int = 0
    private var txAgcGain: Float = 3.5

    private var isActive = false
    private var isTalking = false
    private var tapInstalled = false
    private var rxLevel: Int = 0
    private var txLevel: Int = 0
    private var espBaseHost: String = "http://192.168.4.1"
    private var lastErrorMessage: String? = nil

    var lastError: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastErrorMessage
    }

    func ensureMicPermission() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .denied:
                lock.lock(); lastErrorMessage = "Allow microphone in Settings to talk."; lock.unlock()
                return false
            case .undetermined:
                let granted = await AVAudioApplication.requestRecordPermission()
                if !granted {
                    lock.lock(); lastErrorMessage = "Allow microphone in Settings to talk."; lock.unlock()
                }
                return granted
            @unknown default:
                return false
            }
        } else {
            let sess = AVAudioSession.sharedInstance()
            switch sess.recordPermission {
            case .granted:
                return true
            case .denied:
                lock.lock(); lastErrorMessage = "Allow microphone in Settings to talk."; lock.unlock()
                return false
            case .undetermined:
                let granted = await withCheckedContinuation { cont in
                    sess.requestRecordPermission { ok in cont.resume(returning: ok) }
                }
                if !granted {
                    lock.lock(); lastErrorMessage = "Allow microphone in Settings to talk."; lock.unlock()
                }
                return granted
            @unknown default:
                return false
            }
        }
    }

    private override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 0.9
        cfg.timeoutIntervalForResource = 2.0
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
        stop(restoreSession: false)
        lock.lock(); lastErrorMessage = nil; lock.unlock()
        PhoneMusicVault.shared.stopAll()

        let normalized = CharmAPIClient.normalizeBase(espHost)
        guard let hostComps = URLComponents(string: normalized), let host = hostComps.host else {
            lock.lock(); lastErrorMessage = "Camera address unavailable."; lock.unlock()
            return false
        }
        let adpcmURLStr = "http://\(host):82/mic_adpcm"
        let wavURLStr = "http://\(host):82/mic_stream"
        let talkURLStr = "\(normalized)/api/intercom/tx"
        guard let adpcmURL = URL(string: adpcmURLStr),
              let wavURL = URL(string: wavURLStr),
              let talkURL = URL(string: talkURLStr) else {
            lock.lock(); lastErrorMessage = "Could not connect to puck voice channel."; lock.unlock()
            return false
        }

        // Half-duplex room speakerphone mode: full loudspeaker output + full far-field iPhone mic sensitivity!
        // (Avoids `.voiceChat` near-field cheek suppression & quiet earpiece call volume!)
        let sess = AVAudioSession.sharedInstance()
        do {
            try sess.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetooth])
            try sess.setPreferredSampleRate(48000)
            try sess.setPreferredIOBufferDuration(0.02)
            try sess.setActive(true)
            let hasExternalOutput = sess.currentRoute.outputs.contains { out in
                out.portType != .builtInReceiver && out.portType != .builtInSpeaker
            }
            if !hasExternalOutput {
                try? sess.overrideOutputAudioPort(.speaker)
            }
            if sess.isInputGainSettable {
                try? sess.setInputGain(1.0)
            }
        } catch {
            lock.lock(); lastErrorMessage = "Allow microphone in Settings or close other calls."; lock.unlock()
            return false
        }

        let eng = AVAudioEngine()
        let pNode = AVAudioPlayerNode()
        guard let pFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else {
            lock.lock(); lastErrorMessage = "Audio format unsupported."; lock.unlock()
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
            lock.lock(); lastErrorMessage = "Could not start live audio. Try again."; lock.unlock()
            return false
        }

        let rxCfg = URLSessionConfiguration.ephemeral
        rxCfg.timeoutIntervalForRequest = 12
        rxCfg.timeoutIntervalForResource = 3600
        let rxSess = URLSession(configuration: rxCfg, delegate: self, delegateQueue: nil)

        lock.lock()
        self.espBaseHost = normalized
        self.rxURL = adpcmURL
        self.rxFallbackWavURL = wavURL
        self.rxUseAdpcm = true
        self.rxAdpcmBuf.removeAll(keepingCapacity: true)
        self.rxReconnectCount = 0
        self.rxRejected = false
        self.txURL = talkURL
        self.txTcpHost = host
        self.txAdpcm.reset()
        self.txSeq = 1
        self.txGeneration &+= 1
        self.engine = eng
        self.playerNode = pNode
        self.playFormat = pFmt
        self.rxSession = rxSess
        self.rxHeaderRemaining = 44
        self.rxCarryByte = nil
        self.rxQueuedFrames = 0
        self.rxAgcGain = 2.6
        self.txAccum.removeAll(keepingCapacity: true)
        self.txQueue.removeAll(keepingCapacity: true)
        self.txInFlight = false
        self.txResampPhase = 0.0
        self.txLastSample = 0.0
        self.txHpfPrevIn = 0.0
        self.txHpfPrevOut = 0.0
        self.txGateEnv = 0.16
        self.txNoiseFloor = 0.0018
        self.txHoldSamples = 0
        self.txAgcGain = 3.5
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
            let talking = self.isTalking
            let e = self.engine
            let p = self.playerNode
            if active && e === eng && talking {
                self.tapInstalled = false
            }
            self.lock.unlock()
            if active, let e, e === eng {
                if !e.isRunning {
                    try? e.start()
                    p?.play()
                }
                if talking {
                    self.removeMicTap(engine: e)
                    self.installMicTapIfNeeded(engine: e)
                }
            }
        }

        interruptObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .ended else { return }
            self.lock.lock()
            let active = self.isActive
            let e = self.engine
            let p = self.playerNode
            self.lock.unlock()
            if active, let e, !e.isRunning {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? e.start()
                p?.play()
            }
        }

        openTxTcpSocket(host: host)
        openRxStreamLocked(url: adpcmURL, session: rxSess, adpcm: true)
        return true
    }

    private func openTxTcpSocket(host: String) {
        lock.lock()
        let old = txTcpConn
        txTcpConn = nil
        txTcpReady = false
        lock.unlock()
        old?.cancel()

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 83)!, using: params)
        conn.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            self.lock.lock()
            let same = (self.txTcpConn === conn)
            switch st {
            case .ready:
                if same { self.txTcpReady = true }
                self.lock.unlock()
                if same {
                    // Passive receive detects firmware's 4s idle FIN immediately so first spoken word never clips!
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 16) { [weak self] _, _, isComp, err in
                        if isComp || err != nil {
                            self?.lock.lock()
                            if self?.txTcpConn === conn {
                                self?.txTcpReady = false
                                self?.txTcpConn = nil
                            }
                            self?.lock.unlock()
                            conn.cancel()
                        }
                    }
                }
                return
            case .failed, .cancelled:
                if same {
                    self.txTcpReady = false
                    self.txTcpConn = nil
                }
            default:
                break
            }
            self.lock.unlock()
        }
        lock.lock()
        txTcpConn = conn
        lock.unlock()
        conn.start(queue: txTcpQueue)
    }

    private func openRxStreamLocked(url: URL, session: URLSession, adpcm: Bool) {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.dataTask(with: req)
        lock.lock()
        guard self.isActive && self.rxSession === session else {
            lock.unlock()
            task.cancel()
            return
        }
        self.rxUseAdpcm = adpcm
        self.rxAdpcmBuf.removeAll(keepingCapacity: true)
        self.rxHeaderRemaining = adpcm ? 0 : 44
        self.rxCarryByte = nil
        self.rxRejected = false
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
        talkSeq &+= 1
        let mySeq = talkSeq
        let needReconnectTcp = wantTalk && (txTcpConn == nil || !txTcpReady)
        let hostForTcp = txTcpHost
        if !wantTalk {
            txLevel = 0
        } else {
            txResampPhase = 0.0
            txLastSample = 0.0
            txHpfPrevIn = 0.0
            txHpfPrevOut = 0.0
            txGateEnv = 0.25
            txHoldSamples = 0
            txAgcGain = 3.5
            txAccum.removeAll(keepingCapacity: true)
        }
        lock.unlock()

        if needReconnectTcp && !hostForTcp.isEmpty {
            openTxTcpSocket(host: hostForTcp)
        }

        if wantTalk {
            // Duck speaker return cleanly for zero feedback while user speaks
            pNode.volume = 0.0
            installMicTapIfNeeded(engine: eng)
        } else {
            removeMicTap(engine: eng)
            flushTxBuffer(force: true)
            // Guarded echo-tail unmute prevents rapid press/release races
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillListen = self.isActive && !self.isTalking && self.talkSeq == mySeq
                let pn = self.playerNode
                self.lock.unlock()
                if stillListen { pn?.volume = 1.0 }
            }
        }
    }

    func stop(restoreSession: Bool = true) {
        lock.lock()
        let wasActive = isActive
        let eng = engine
        let pNode = playerNode
        let rTask = rxTask
        let rSess = rxSession
        let hadTap = tapInstalled
        let obs = routeObserver
        let iObs = interruptObserver
        let tcpConn = txTcpConn
        txTcpConn = nil
        txTcpReady = false
        routeObserver = nil
        interruptObserver = nil
        rxURL = nil
        rxFallbackWavURL = nil
        rxAdpcmBuf.removeAll(keepingCapacity: false)
        rxReconnectCount = 0
        rxRejected = false
        txGeneration &+= 1
        talkSeq &+= 1
        isActive = false
        isTalking = false
        tapInstalled = false
        rxLevel = 0
        txLevel = 0
        rxQueuedFrames = 0
        rxTask = nil
        rxSession = nil
        engine = nil
        playerNode = nil
        txAccum.removeAll(keepingCapacity: false)
        txQueue.removeAll(keepingCapacity: false)
        txInFlight = false
        if hadTap { eng?.inputNode.removeTap(onBus: 0) }
        pNode?.stop()
        eng?.stop()
        lock.unlock()

        txSession.getAllTasks { tasks in
            for t in tasks { t.cancel() }
        }
        if let obs { NotificationCenter.default.removeObserver(obs) }
        if let iObs { NotificationCenter.default.removeObserver(iObs) }
        rTask?.cancel()
        rSess?.invalidateAndCancel()
        tcpConn?.cancel()

        // Restore full background-capable playback category only when tearing down an active call (never fight CallKit deactivation!)
        if wasActive && restoreSession {
            let sess = AVAudioSession.sharedInstance()
            try? sess.setCategory(.playback, mode: .default, options: [])
            try? sess.setActive(true)
        }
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

    // MARK: - Far-Field Uplink (iPhone Mic -> 120 Hz HPF + Adaptive Noise Floor + Speech AGC + 24 kHz TX)
    private func installMicTapIfNeeded(engine: AVAudioEngine) {
        lock.lock()
        defer { lock.unlock() }
        guard isActive && self.engine === engine && !tapInstalled else { return }
        let input = engine.inputNode
        let hwFmt = input.outputFormat(forBus: 0)
        guard hwFmt.sampleRate >= 8000.0 && hwFmt.channelCount > 0 else { return }
        input.removeTap(onBus: 0)
        txAccum.removeAll(keepingCapacity: true)
        tapInstalled = true
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFmt) { [weak self] buffer, _ in
            self?.processMicBuffer(buffer)
        }
    }

    private func removeMicTap(engine: AVAudioEngine) {
        lock.lock()
        let was = tapInstalled
        tapInstalled = false
        if was {
            engine.inputNode.removeTap(onBus: 0)
        }
        lock.unlock()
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
        var noiseFloor = txNoiseFloor
        var holdLeft = txHoldSamples
        var agc = txAgcGain
        lock.unlock()
        guard talkingNow else { return }

        // Resample first (with 3-tap anti-alias filter when downsampling) + run 120 Hz HPF BEFORE RMS metering
        var hpSamples: [Float] = []
        hpSamples.reserveCapacity(Int(Double(inFrames) / step) + 8)
        var hpSq: Double = 0

        let isExact2x = abs(step - 2.0) < 0.01
        while phase < Double(inFrames) {
            let idx = Int(phase)
            let frac = Float(phase - Double(idx))
            let interp: Float
            if isExact2x {
                // Phase-continuous 3-tap anti-aliasing LPF for 48 kHz -> 24 kHz (eliminates 47 Hz boundary click!)
                let sPrev: Float = (idx == 0) ? prevSamp : srcPtr[idx - 1]
                let sCur: Float = srcPtr[min(idx, inFrames - 1)]
                let sNext: Float = (idx + 1 < inFrames) ? srcPtr[idx + 1] : sCur
                interp = 0.25 * sPrev + 0.50 * sCur + 0.25 * sNext
            } else {
                let s0: Float = srcPtr[min(idx, inFrames - 1)]
                let s1: Float = (idx + 1 < inFrames) ? srcPtr[idx + 1] : s0
                interp = s0 + (s1 - s0) * frac
            }

            // 1st-order 120 Hz High-Pass Filter at 24 kHz (alpha = 0.969): removes 50/60/100 Hz hum!
            let hp = 0.969 * (hpfOut + interp - hpfIn)
            hpfIn = interp
            hpfOut = hp
            hpSamples.append(hp)
            hpSq += Double(hp * hp)

            phase += step
        }
        phase -= Double(inFrames)
        prevSamp = srcPtr[inFrames - 1]

        let nOut = hpSamples.count
        guard nOut > 0 else { return }
        let hpRms = Float(sqrt(hpSq / Double(nOut)))

        // Adaptive noise floor (picks up distant voices at -55 dBFS cleanly without amplifying dead hum!)
        if hpRms < noiseFloor * 1.8 {
            noiseFloor = noiseFloor * 0.94 + hpRms * 0.06
        } else {
            noiseFloor = noiseFloor * 0.996 + hpRms * 0.004
        }
        noiseFloor = max(0.0004, min(0.010, noiseFloor))
        let openThresh = max(0.0012, noiseFloor * 2.1)
        let closeThresh = max(0.0007, noiseFloor * 1.35)

        let targetGate: Float
        if hpRms >= openThresh {
            targetGate = 1.0
            holdLeft = 6000 // ~250 ms hold at 24 kHz so distant word endings NEVER clip!
        } else if holdLeft > 0 {
            holdLeft = max(0, holdLeft - nOut)
            targetGate = 1.0
        } else if hpRms > closeThresh {
            targetGate = 0.16 + 0.84 * ((hpRms - closeThresh) / max(0.0002, openThresh - closeThresh))
        } else {
            targetGate = 0.14 // Gentle floor keeps quiet distant speech intelligible
        }

        // Far-field Speech AGC (boosts soft 4-8 ft speech up to 16x toward crisp 0.22 RMS!)
        if hpRms > closeThresh {
            let desired = max(1.6, min(16.0, 0.22 / max(hpRms, 0.0008)))
            agc = (desired < agc) ? (agc * 0.70 + desired * 0.30) : (agc * 0.94 + desired * 0.06)
        }

        var outSamples: [Int16] = []
        outSamples.reserveCapacity(nOut)
        var outSq: Double = 0
        for hp in hpSamples {
            // Fast 5 ms attack, smooth ~180 ms release
            gate = (targetGate > gate) ? (gate * 0.92 + targetGate * 0.08) : (gate * 0.9997 + targetGate * 0.0003)
            var clean = hp * gate * agc
            if clean > 0.84 { clean = 0.84 + (clean - 0.84) * 0.22 }
            else if clean < -0.84 { clean = -0.84 + (clean + 0.84) * 0.22 }
            let clamped = max(-0.98, min(0.98, clean))
            outSq += Double(clamped * clamped)
            outSamples.append(Int16(clamped * 32767.0))
        }

        let rms = sqrt(outSq / Double(nOut))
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
        txNoiseFloor = noiseFloor
        txHoldSamples = holdLeft
        txAgcGain = agc
        txLevel = lvl
        txAccum.append(pcmChunk)
        // Ship crisp 100 ms frames (4800 bytes at 24 kHz mono PCM16) strictly in order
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
            var pkt = txAccum
            // Zero-pad short trailing words up to 2400 B so ESP32 plays "Hi!"/"Yes!" immediately
            if pkt.count < 2400 {
                pkt.append(Data(count: 2400 - pkt.count))
            }
            toSend = pkt
            txAccum = Data()
        }
        lock.unlock()
        if let pkt = toSend { enqueueTxPacket(pkt) }
    }

    private func enqueueTxPacket(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        // Keep queue bounded <= 6 frames (600 ms max) for weak Wi-Fi range tolerance
        if txQueue.count >= 6 {
            txQueue.removeFirst(txQueue.count - 5)
        }
        txQueue.append(data)
        let shouldKick = !txInFlight
        let gen = txGeneration
        if shouldKick { txInFlight = true }
        lock.unlock()
        if shouldKick {
            drainNextTxPacket(gen: gen)
        }
    }

    private func drainNextTxPacket(gen: UInt64) {
        lock.lock()
        guard isActive, txGeneration == gen, let url = txURL, !txQueue.isEmpty else {
            if txGeneration == gen { txInFlight = false }
            lock.unlock()
            return
        }
        let pkt = txQueue.removeFirst()
        let useTcp = txTcpReady && txTcpConn != nil
        let conn = txTcpConn
        let seq = txSeq
        if useTcp {
            txSeq &+= 1
            if txSeq == 0 { txSeq = 1 }
        }
        let framedAdpcm: Data? = useTcp ? txAdpcm.encodeFramedPacket(pcmBytes: pkt, seq: seq) : nil
        lock.unlock()

        // FW6: Primary path — persistent Port 83 TCP ADPCM (4x less airtime, zero HTTP overhead!)
        if let conn, let adpcmPkt = framedAdpcm {
            conn.send(content: adpcmPkt, completion: .contentProcessed { [weak self] err in
                guard let self else { return }
                if err != nil {
                    self.lock.lock()
                    if self.txTcpConn === conn {
                        self.txTcpReady = false
                        self.txTcpConn = nil
                    }
                    let host = self.txTcpHost
                    let active = self.isActive
                    let sameGen = (self.txGeneration == gen)
                    self.lock.unlock()
                    conn.cancel()
                    if active { self.openTxTcpSocket(host: host) }
                    // Retry this packet via HTTP fallback so the first word isn't dropped on TCP timeout!
                    if active && sameGen {
                        var req = URLRequest(url: url, timeoutInterval: 0.9)
                        req.httpMethod = "POST"
                        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                        req.httpBody = pkt
                        self.txSession.dataTask(with: req) { [weak self] _, _, _ in
                            self?.drainNextTxPacket(gen: gen)
                        }.resume()
                        return
                    }
                }
                self.drainNextTxPacket(gen: gen)
            })
            return
        }

        // Seamless backward-compatible fallback for older firmware: HTTP POST /api/intercom/tx
        var req = URLRequest(url: url, timeoutInterval: 0.9)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = pkt
        txSession.dataTask(with: req) { [weak self] _, _, _ in
            self?.drainNextTxPacket(gen: gen)
        }.resume()
    }

    // MARK: - Downlink (`URLSessionDataDelegate`: Port 82 ADPCM / WAV Stream -> Boosted iPhone Speaker + Auto-Reconnect)
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock()
            let wasAdpcm = rxUseAdpcm
            if wasAdpcm && http.statusCode == 404, let fb = rxFallbackWavURL {
                // Auto-downgrade cleanly to legacy WAV stream on un-flashed older firmware
                rxURL = fb
                rxUseAdpcm = false
            }
            rxRejected = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let active = isActive
        let sameTask = (rxTask === task)
        let url = rxURL
        let sess = rxSession
        let useAdpcm = rxUseAdpcm
        let attempt = rxReconnectCount
        if active && sameTask {
            rxReconnectCount = min(attempt + 1, 20)
            rxLevel = 0
        }
        lock.unlock()

        guard active && sameTask, let url, let sess else { return }
        // Never permanently die when user walks temporarily out of Wi-Fi range!
        let delayS = min(2.0, 0.25 + Double(min(attempt, 14)) * 0.12)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delayS) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillActive = self.isActive && self.rxSession === sess
            self.lock.unlock()
            if stillActive {
                self.openRxStreamLocked(url: url, session: sess, adpcm: useAdpcm)
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard isActive, !rxRejected, rxTask === dataTask, let pNode = playerNode, let pFmt = playFormat else {
            lock.unlock()
            return
        }
        rxReconnectCount = 0
        let adpcmMode = rxUseAdpcm
        var decodedSamples: [Int16] = []
        var rawPcm = Data()
        if adpcmMode {
            rxAdpcmBuf.append(data)
            while rxAdpcmBuf.count >= 4 {
                let b0 = rxAdpcmBuf[rxAdpcmBuf.startIndex + 2]
                let b1 = rxAdpcmBuf[rxAdpcmBuf.startIndex + 3]
                let plen = Int(UInt16(b0) | (UInt16(b1) << 8))
                if plen < 5 || plen > 2048 {
                    rxAdpcmBuf.removeAll(keepingCapacity: true)
                    break
                }
                if rxAdpcmBuf.count < 4 + plen { break }
                let payload = Data(rxAdpcmBuf[(rxAdpcmBuf.startIndex + 4)..<(rxAdpcmBuf.startIndex + 4 + plen)])
                rxAdpcmBuf.removeFirst(4 + plen)
                decodedSamples.append(contentsOf: ImaAdpcmCodec.decodeBlock(payload))
            }
        } else {
            var slice = data
            if rxHeaderRemaining > 0 {
                let skip = min(rxHeaderRemaining, slice.count)
                rxHeaderRemaining -= skip
                slice = slice.dropFirst(skip)
            }
            if !slice.isEmpty {
                if let carry = rxCarryByte {
                    rawPcm.append(carry)
                    rxCarryByte = nil
                }
                rawPcm.append(slice)
                if rawPcm.count % 2 == 1 {
                    rxCarryByte = rawPcm.removeLast()
                }
            }
        }
        let queuedFrames = rxQueuedFrames
        let talkingNow = isTalking
        var rxAgc = rxAgcGain
        lock.unlock()

        let pcm: Data = adpcmMode
            ? decodedSamples.withUnsafeBytes { Data($0) }
            : rawPcm
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return }
        // Skip scheduling while talking so echo-ducked silence doesn't pile up
        if talkingNow { return }
        // Sample-accurate 350 ms jitter cap (5600 frames @ 16 kHz)
        if queuedFrames > 5600 { return }

        guard let buf = AVAudioPCMBuffer(pcmFormat: pFmt, frameCapacity: AVAudioFrameCount(sampleCount)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(sampleCount)

        // Compute raw chunk RMS for gentle RX speech boost / AGC
        var rawSq: Double = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let s = Float(Int16(littleEndian: samples[i])) / 32768.0
                rawSq += Double(s * s)
            }
        }
        let rawRms = Float(sqrt(rawSq / Double(sampleCount)))
        if rawRms > 0.008 {
            let desired = max(1.6, min(4.2, 0.25 / rawRms))
            rxAgc = (desired < rxAgc) ? (rxAgc * 0.72 + desired * 0.28) : (rxAgc * 0.92 + desired * 0.08)
        }

        var sumSq: Double = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                var s = (Float(Int16(littleEndian: samples[i])) / 32768.0) * rxAgc
                if s > 0.86 { s = 0.86 + (s - 0.86) * 0.22 }
                else if s < -0.86 { s = -0.86 + (s + 0.86) * 0.22 }
                s = max(-0.98, min(0.98, s))
                dst[i] = s
                sumSq += Double(s * s)
            }
        }
        let rms = sqrt(sumSq / Double(sampleCount))
        let db = rms > 0.0005 ? max(-60.0, min(0.0, 20.0 * log10(rms))) : -60.0
        let lvl = max(0, min(100, Int(((db + 60.0) / 54.0) * 100.0)))

        lock.lock()
        guard isActive && playerNode === pNode && engine?.isRunning == true else {
            lock.unlock()
            return
        }
        rxAgcGain = rxAgc
        rxLevel = lvl
        rxQueuedFrames += sampleCount
        pNode.scheduleBuffer(buf) { [weak self] in
            self?.lock.lock()
            if let s = self { s.rxQueuedFrames = max(0, s.rxQueuedFrames - sampleCount) }
            self?.lock.unlock()
        }
        lock.unlock()
    }
}
