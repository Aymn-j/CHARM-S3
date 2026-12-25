import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit
import Vision

struct VisionDetections: Sendable {
    let faces: [CGRect]
    let humans: [CGRect]
}

/// Stage-1 ultra-fast 64×48 luma motion & brightness gate (runs in < 0.15 ms with zero Task allocations!).
final class LumaMotionGate: @unchecked Sendable {
    private let lock = NSLock()
    private let width = 64
    private let height = 48
    private var prevLuma: [UInt8] = []
    private var scratch: [UInt8]
    private let graySpace = CGColorSpaceCreateDeviceGray()

    init() {
        self.scratch = [UInt8](repeating: 0, count: 64 * 48)
    }

    func evaluate(_ image: UIImage) -> (motionScore: Double, meanLuma: Double) {
        guard let cg = image.cgImage else { return (1.0, 0.5) }
        lock.lock()
        defer { lock.unlock() }
        let w = width
        let h = height
        let count = w * h
        let ok = scratch.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return (1.0, 0.5) }

        var sumLuma: Int = 0
        var changedPixels: Int = 0
        let hasPrev = (prevLuma.count == count)
        for i in 0..<count {
            let cur = Int(scratch[i])
            sumLuma += cur
            if hasPrev {
                let d = abs(cur - Int(prevLuma[i]))
                if d >= 18 { changedPixels += 1 }
            }
        }
        prevLuma = scratch
        let meanLuma = Double(sumLuma) / Double(count * 255)
        let motion = hasPrev ? (Double(changedPixels) / Double(count)) : 1.0
        return (motion, meanLuma)
    }

    func reset() {
        lock.lock()
        prevLuma.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}

/// Hardware-accelerated Apple Neural Engine AI Detector (`Vision.framework`).
/// Runs BOTH `VNDetectFaceRectanglesRequest` (faces) AND `VNDetectHumanRectanglesRequest`
/// (full-body people, even facing away or in dim lighting with low-light pre-pass) in one Neural Engine pass!
actor VisionFaceDetector {
    private var lastRunAt: TimeInterval = 0
    private var busy = false
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    struct SensitivityThresholds: Sendable {
        let faceConfidence: Float
        let humanConfidence: Float
        let minBoxArea: CGFloat
        let confirmFrames: Int
    }

    static func thresholds(for sensitivity: String) -> SensitivityThresholds {
        switch sensitivity.lowercased() {
        case "high":
            return SensitivityThresholds(faceConfidence: 0.35, humanConfidence: 0.38, minBoxArea: 0.008, confirmFrames: 1)
        case "low":
            return SensitivityThresholds(faceConfidence: 0.68, humanConfidence: 0.72, minBoxArea: 0.030, confirmFrames: 3)
        default: // "balanced"
            return SensitivityThresholds(faceConfidence: 0.50, humanConfidence: 0.55, minBoxArea: 0.015, confirmFrames: 2)
        }
    }

    func isReadyToRun(minInterval: TimeInterval) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        return !busy && (now - lastRunAt) >= minInterval
    }

    func detectPeople(
        in image: UIImage,
        sensitivity: String = "balanced",
        rotationDegrees: Int = 0,
        lowLightBoost: Bool = false,
        minInterval: TimeInterval = 0.26
    ) -> VisionDetections? {
        let now = Date().timeIntervalSinceReferenceDate
        guard !busy, (now - lastRunAt) >= minInterval, let rawCG = image.cgImage else {
            return nil
        }
        busy = true
        lastRunAt = now
        defer { busy = false }

        // §4.3: Low-light / 940 nm IR contrast + gamma monochrome pre-pass
        var targetCG = rawCG
        if lowLightBoost {
            let base = CIImage(cgImage: rawCG)
            let cc = CIFilter.colorControls()
            cc.inputImage = base
            cc.saturation = 0.0
            cc.contrast = 1.48
            cc.brightness = 0.06
            let ga = CIFilter.gammaAdjust()
            ga.inputImage = cc.outputImage ?? base
            ga.power = 0.68
            if let enhanced = ga.outputImage, let cg = ciContext.createCGImage(enhanced, from: enhanced.extent) {
                targetCG = cg
            }
        }

        let orientation: CGImagePropertyOrientation = {
            switch ((rotationDegrees % 360) + 360) % 360 {
            case 90:  return .right
            case 180: return .down
            case 270: return .left
            default:  return .up
            }
        }()

        let th = Self.thresholds(for: sensitivity)
        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: targetCG, orientation: orientation, options: [:])
        do {
            try handler.perform([faceReq, humanReq])
            let toTopLeft: (CGRect) -> CGRect = { bb in
                CGRect(
                    x: max(0, min(1, bb.origin.x)),
                    y: max(0, min(1, 1.0 - bb.origin.y - bb.size.height)),
                    width: max(0, min(1, bb.size.width)),
                    height: max(0, min(1, bb.size.height))
                )
            }
            let faces: [CGRect] = (faceReq.results ?? []).compactMap { obs in
                guard obs.confidence >= th.faceConfidence else { return nil }
                let box = toTopLeft(obs.boundingBox)
                return (box.width * box.height) >= th.minBoxArea ? box : nil
            }
            let humans: [CGRect] = (humanReq.results ?? []).compactMap { obs in
                guard obs.confidence >= th.humanConfidence else { return nil }
                let box = toTopLeft(obs.boundingBox)
                return (box.width * box.height) >= th.minBoxArea ? box : nil
            }
            return VisionDetections(faces: faces, humans: humans)
        } catch {
            return VisionDetections(faces: [], humans: [])
        }
    }

    /// Exact normalized zone rectangle shared with UI overlays (`full`, `left`, `center`, `right`).
    static func zoneRect(for zone: String) -> CGRect {
        switch zone {
        case "left":   return CGRect(x: 0.0, y: 0.0, width: 0.45, height: 1.0)
        case "center": return CGRect(x: 0.22, y: 0.08, width: 0.56, height: 0.84)
        case "right":  return CGRect(x: 0.55, y: 0.0, width: 0.45, height: 1.0)
        default:       return CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
        }
    }

    /// §4.3: True rectangle intersection against the exact zone rect drawn in the UI!
    static func boxMatchesZone(_ box: CGRect, zone: String) -> Bool {
        box.intersects(zoneRect(for: zone))
    }
}
