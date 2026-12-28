import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import QuartzCore
import UIKit

/// Hardware-accelerated Metal GPU H.264 `.mp4` Video & Timelapse Recorder powered by `AVAssetWriter`.
/// Uses an explicit state machine (`idle`/`recording`/`finishing`), bounded in-flight frame cap,
/// zero-frame rejection, first-frame timestamp rebasing, and aspect-preserving scaling.
final class NativeVideoRecorder: @unchecked Sendable {
    private enum RecorderState {
        case idle
        case recording
        case finishing
    }

    private let encodeQueue = DispatchQueue(label: "com.charms3.videorecorder", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private let pendingLock = NSLock()
    private var pendingFrames: Int = 0
    private let maxPendingFrames: Int = 2

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var startHostTime: CFTimeInterval = 0
    private var lastPtsSeconds: Double = -1.0
    private var fixedPlaybackFps: Double? = nil
    private var frameCount: Int = 0
    private var videoSize: CGSize = .zero
    private var state: RecorderState = .idle

    func start(width: Int = 640, height: Int = 480, fixedPlaybackFps: Double? = nil) throws {
        var thrown: Error?
        encodeQueue.sync {
            if state != .idle || writer != nil {
                thrown = NSError(domain: "CHARM", code: -4, userInfo: [NSLocalizedDescriptionKey: "Recording already in progress or finalizing"])
                return
            }
            let w = max(160, (width / 2) * 2)
            let h = max(120, (height / 2) * 2)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("CHARM_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(4)).mp4")
            try? FileManager.default.removeItem(at: url)

            do {
                let wtr = try AVAssetWriter(outputURL: url, fileType: .mp4)
                wtr.shouldOptimizeForNetworkUse = true
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: w,
                    AVVideoHeightKey: h,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 4_800_000,
                        AVVideoExpectedSourceFrameRateKey: 30,
                        AVVideoMaxKeyFrameIntervalKey: 30,
                        AVVideoAllowFrameReorderingKey: false,
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                    ]
                ]
                let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                inp.expectsMediaDataInRealTime = true

                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: w,
                    kCVPixelBufferHeightKey as String: h,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                let adp = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: attrs)
                guard wtr.canAdd(inp) else {
                    throw NSError(domain: "CHARM", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot attach video encoder"])
                }
                wtr.add(inp)
                guard wtr.startWriting() else {
                    throw wtr.error ?? NSError(domain: "CHARM", code: -2, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter failed to start"])
                }
                wtr.startSession(atSourceTime: .zero)

                self.writer = wtr
                self.input = inp
                self.adaptor = adp
                self.outputURL = url
                self.videoSize = CGSize(width: w, height: h)
                self.startHostTime = CACurrentMediaTime()
                self.lastPtsSeconds = -1.0
                self.fixedPlaybackFps = fixedPlaybackFps
                self.frameCount = 0
                self.state = .recording
            } catch {
                try? FileManager.default.removeItem(at: url)
                thrown = error
            }
        }
        if let err = thrown { throw err }
    }

    /// Bounded FIFO enqueue onto the serial Metal encode queue so RAM never climbs if encoding lags.
    func append(ciImage: CIImage, completion: (@Sendable (Int) -> Void)? = nil) {
        pendingLock.lock()
        if pendingFrames >= maxPendingFrames {
            pendingLock.unlock()
            return
        }
        pendingFrames += 1
        pendingLock.unlock()

        let captureTime = CACurrentMediaTime()
        encodeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.pendingLock.lock()
                self.pendingFrames = max(0, self.pendingFrames - 1)
                self.pendingLock.unlock()
            }
            let count = self.appendLocked(ciImage: ciImage, captureTime: captureTime)
            completion?(count)
        }
    }

    func append(image: UIImage, completion: (@Sendable (Int) -> Void)? = nil) {
        guard let ci = CIImage(image: image) else { return }
        append(ciImage: ci, completion: completion)
    }

    private func appendLocked(ciImage: CIImage, captureTime: CFTimeInterval) -> Int {
        guard state == .recording,
              let wtr = writer,
              wtr.status == .writing,
              let inp = input,
              let adp = adaptor,
              inp.isReadyForMoreMediaData else {
            return frameCount
        }

        let ptsSeconds: Double
        if let fixedFps = fixedPlaybackFps, fixedFps > 0 {
            ptsSeconds = Double(frameCount) / fixedFps
        } else {
            if frameCount == 0 {
                // Rebase startHostTime on frame 0 so any startup delay never freezes frame 0!
                startHostTime = captureTime
                ptsSeconds = 0.0
            } else {
                let rawElapsed = max(0.0, captureTime - startHostTime)
                ptsSeconds = max(rawElapsed, lastPtsSeconds + 0.010)
            }
        }

        guard let pb = makeGPUPixelBuffer(from: ciImage, size: videoSize, pool: adp.pixelBufferPool) else {
            return frameCount
        }
        let pts = CMTime(seconds: ptsSeconds, preferredTimescale: 600)
        if adp.append(pb, withPresentationTime: pts) {
            lastPtsSeconds = ptsSeconds
            frameCount += 1
        }
        return frameCount
    }

    func stop() async throws -> (URL, Int, Double) {
        try await withCheckedThrowingContinuation { cont in
            encodeQueue.async { [weak self] in
                guard let self, self.state == .recording,
                      let wtr = self.writer, let inp = self.input, let url = self.outputURL else {
                    cont.resume(throwing: NSError(domain: "CHARM", code: -3, userInfo: [NSLocalizedDescriptionKey: "Not recording"]))
                    return
                }
                self.state = .finishing
                let totalFrames = self.frameCount
                let realDur = max(0.2, CACurrentMediaTime() - self.startHostTime)
                let outDur: Double
                if let fixedFps = self.fixedPlaybackFps, fixedFps > 0, totalFrames > 0 {
                    outDur = max(0.2, Double(totalFrames) / fixedFps)
                } else {
                    outDur = max(0.2, self.lastPtsSeconds > 0 ? self.lastPtsSeconds : realDur)
                }

                // Never emit a corrupt 0-frame MP4!
                if totalFrames == 0 || wtr.status != .writing {
                    let msg = totalFrames == 0 ? "No camera frames recorded" : "Video writer interrupted"
                    let err = wtr.error ?? NSError(domain: "CHARM", code: -5, userInfo: [NSLocalizedDescriptionKey: msg])
                    wtr.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    if self.writer === wtr {
                        self.writer = nil
                        self.input = nil
                        self.adaptor = nil
                        self.outputURL = nil
                        self.state = .idle
                    }
                    cont.resume(throwing: err)
                    return
                }

                inp.markAsFinished()
                wtr.finishWriting {
                    self.encodeQueue.async {
                        let status = wtr.status
                        let err = wtr.error
                        if self.writer === wtr {
                            self.writer = nil
                            self.input = nil
                            self.adaptor = nil
                            self.outputURL = nil
                            self.state = .idle
                        }
                        if status == .completed {
                            cont.resume(returning: (url, totalFrames, outDur))
                        } else {
                            try? FileManager.default.removeItem(at: url)
                            cont.resume(throwing: err ?? NSError(domain: "CHARM", code: -6, userInfo: [NSLocalizedDescriptionKey: "Video finalize failed"]))
                        }
                    }
                }
            }
        }
    }

    private func makeGPUPixelBuffer(from ciImage: CIImage, size: CGSize, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let status: CVReturn
        if let pool {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        } else {
            let attrs: [String: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(size.width),
                Int(size.height),
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &pb
            )
        }
        guard status == kCVReturnSuccess, let buffer = pb else { return nil }

        let ext = ciImage.extent
        guard ext.width > 0 && ext.height > 0 else { return nil }
        // Uniform aspect-fill center crop prevents squashing/stretching when rotated or cropped!
        let scale = max(size.width / ext.width, size.height / ext.height)
        let scaledW = ext.width * scale
        let scaledH = ext.height * scale
        let tx = (size.width - scaledW) * 0.5
        let ty = (size.height - scaledH) * 0.5
        let normalized = ciImage
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))

        let bounds = CGRect(origin: .zero, size: size)
        ciContext.render(normalized, to: buffer, bounds: bounds, colorSpace: colorSpace)
        return buffer
    }
}
