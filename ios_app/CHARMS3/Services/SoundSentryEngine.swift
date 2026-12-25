import AVFoundation
import Foundation
import SoundAnalysis

/// On-device Apple Neural Engine Sound Sentry powered by `SoundAnalysis.framework` (`SNClassifySoundRequest`).
/// When armed and Intercom is idle, listens to the puck's Port 82 microphone stream (`GET /mic_stream`)
/// to detect door knocks, breaking glass, smoke/fire alarms, baby cries, and sirens with zero cloud dependency!
final class SoundSentryEngine: NSObject, URLSessionDataDelegate, SNResultsObserving, @unchecked Sendable {
    static let shared = SoundSentryEngine()

    private let lock = NSLock()
    private let analysisQueue = DispatchQueue(label: "com.charms3.soundsentry", qos: .utility)
    private var analyzer: SNAudioStreamAnalyzer?
    private var format: AVAudioFormat?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var active: Bool = false
    private var espHost: String = "http://192.168.4.1"
    private var headerRemaining: Int = 44
    private var carryByte: UInt8? = nil
    private var samplePosition: AVAudioFramePosition = 0
    private var lastAlertAt: Date = .distantPast
    private var cooldownS: Double = 15.0
    private var onSoundDetected: (@Sendable (String, Double) -> Void)?

    // Curated high-signal sound categories -> clean plain-English alert titles
    private static let trackedLabels: [String: String] = [
        "knock": "Door Knock",
        "door": "Door Activity",
        "doorbell": "Doorbell",
        "glass": "Breaking Glass",
        "shatter": "Breaking Glass",
        "smoke_detector_smoke_alarm": "Smoke Alarm",
        "fire_alarm": "Fire Alarm",
        "alarm": "Alarm Sound",
        "siren": "Siren Alert",
        "crying_sobbing": "Crying Detected",
        "baby_laughter": "Baby Sound",
        "screaming": "Loud Scream",
        "bark": "Dog Barking"
    ]

    private override init() {
        super.init()
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func start(espHost: String, cooldownS: Double = 15.0, onDetected: @escaping @Sendable (String, Double) -> Void) {
        stop()
        // Never compete with active two-way Intercom on Port 82
        guard !IntercomAudioEngine.shared.isCallActive else { return }

        let norm = CharmAPIClient.normalizeBase(espHost)
        guard let comps = URLComponents(string: norm), let host = comps.host,
              let url = URL(string: "http://\(host):82/mic_stream") else { return }

        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false) else {
            return
        }
        let streamAnalyzer = SNAudioStreamAnalyzer(format: fmt)
        do {
            let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
            req.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 16000)
            req.overlapFactor = 0.5
            try streamAnalyzer.add(req, withObserver: self)
        } catch {
            return
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 3600
        let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)

        lock.lock()
        self.espHost = norm
        self.cooldownS = max(6.0, cooldownS)
        self.onSoundDetected = onDetected
        self.format = fmt
        self.analyzer = streamAnalyzer
        self.session = sess
        self.headerRemaining = 44
        self.carryByte = nil
        self.samplePosition = 0
        self.active = true
        lock.unlock()

        var urlReq = URLRequest(url: url)
        urlReq.cachePolicy = .reloadIgnoringLocalCacheData
        let t = sess.dataTask(with: urlReq)
        lock.lock()
        self.task = t
        lock.unlock()
        t.resume()
    }

    func stop() {
        lock.lock()
        let t = task
        let s = session
        active = false
        task = nil
        session = nil
        analyzer = nil
        onSoundDetected = nil
        carryByte = nil
        lock.unlock()
        t?.cancel()
        s?.invalidateAndCancel()
    }

    // MARK: - URLSessionDataDelegate
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard active, task === dataTask, let fmt = format, let an = analyzer else {
            lock.unlock()
            return
        }
        if IntercomAudioEngine.shared.isCallActive {
            lock.unlock()
            stop()
            return
        }
        var slice = data
        if headerRemaining > 0 {
            let skip = min(headerRemaining, slice.count)
            headerRemaining -= skip
            slice = slice.dropFirst(skip)
        }
        guard !slice.isEmpty else { lock.unlock(); return }
        var pcm = Data()
        if let c = carryByte { pcm.append(c); carryByte = nil }
        pcm.append(slice)
        if pcm.count % 2 == 1 { carryByte = pcm.removeLast() }
        let framePos = samplePosition
        let count = pcm.count / 2
        samplePosition += AVAudioFramePosition(count)
        lock.unlock()

        guard count > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                dst[i] = Float(Int16(littleEndian: s[i])) / 32768.0
            }
        }
        analysisQueue.async {
            an.analyze(buf, atAudioFramePosition: framePos)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let stillActive = active && self.task === task && !IntercomAudioEngine.shared.isCallActive
        let host = espHost
        let cd = cooldownS
        let cb = onSoundDetected
        lock.unlock()
        guard stillActive, let cb else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.isRunning, !IntercomAudioEngine.shared.isCallActive else { return }
            self.start(espHost: host, cooldownS: cd, onDetected: cb)
        }
    }

    // MARK: - SNResultsObserving
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let clsResult = result as? SNClassificationResult else { return }
        for item in clsResult.classifications.prefix(5) {
            guard item.confidence >= 0.62 else { continue }
            let id = item.identifier.lowercased()
            if let label = Self.trackedLabels[id] {
                let now = Date()
                lock.lock()
                let canFire = active && now.timeIntervalSince(lastAlertAt) >= cooldownS
                if canFire { lastAlertAt = now }
                let cb = onSoundDetected
                lock.unlock()
                if canFire {
                    cb?(label, item.confidence)
                }
                break
            }
        }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {}
    func requestDidComplete(_ request: SNRequest) {}
}
