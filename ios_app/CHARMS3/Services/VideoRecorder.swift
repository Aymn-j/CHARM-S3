import AVFoundation
import CoreVideo
import Foundation
import QuartzCore
import UIKit

/// Native iOS H.264 `.mp4` Video Recorder powered by `AVAssetWriter`.
/// Captures frames directly from the live ESP32-S3 MJPEG viewfinder into a real `.mp4` file
/// ready to save straight into the iPhone Photos Library — zero ESP32 Flash used!
actor NativeVideoRecorder {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var startHostTime: CFTimeInterval = 0
    private var frameCount: Int = 0
    private var videoSize: CGSize = .zero
    private(set) var isRecording: Bool = false

    func start(width: Int = 640, height: Int = 480) throws {
        guard !isRecording else { return }
        let w = max(160, (width / 2) * 2)
        let h = max(120, (height / 2) * 2)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CHARM_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        let wtr = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_800_000,
                AVVideoExpectedSourceFrameRateKey: 20,
                AVVideoMaxKeyFrameIntervalKey: 20,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        inp.expectsMediaDataInRealTime = true

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h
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
        self.frameCount = 0
        self.isRecording = true
    }

    func append(image: UIImage) -> Int {
        guard isRecording,
              let inp = input,
              let adp = adaptor,
              inp.isReadyForMoreMediaData,
              let cg = image.cgImage else {
            return frameCount
        }
        let elapsed = max(0, CACurrentMediaTime() - startHostTime)
        let pts = CMTime(seconds: elapsed, preferredTimescale: 600)
        guard let pb = makePixelBuffer(from: cg, size: videoSize, pool: adp.pixelBufferPool) else {
            return frameCount
        }
        if adp.append(pb, withPresentationTime: pts) {
            frameCount += 1
        }
        return frameCount
    }

    func stop() async throws -> (URL, Int, Double) {
        guard isRecording, let wtr = writer, let inp = input, let url = outputURL else {
            throw NSError(domain: "CHARM", code: -3, userInfo: [NSLocalizedDescriptionKey: "Not recording"])
        }
        isRecording = false
        let totalFrames = frameCount
        let duration = max(0.2, CACurrentMediaTime() - startHostTime)
        inp.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            wtr.finishWriting {
                cont.resume()
            }
        }
        writer = nil
        input = nil
        adaptor = nil
        outputURL = nil
        return (url, totalFrames, duration)
    }

    private func makePixelBuffer(from cgImage: CGImage, size: CGSize, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let status: CVReturn
        if let pool {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        } else {
            status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(size.width),
                Int(size.height),
                kCVPixelFormatType_32ARGB,
                nil,
                &pb
            )
        }
        guard status == kCVReturnSuccess, let buffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(origin: .zero, size: size))
        return buffer
    }
}
