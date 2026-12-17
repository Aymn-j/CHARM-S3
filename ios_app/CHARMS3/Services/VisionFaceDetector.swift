import CoreGraphics
import Foundation
import UIKit
import Vision

struct VisionDetections: Sendable {
    let faces: [CGRect]
    let humans: [CGRect]
}

/// Hardware-accelerated Apple Neural Engine AI Detector (`Vision.framework`).
/// Runs BOTH `VNDetectFaceRectanglesRequest` (faces) AND `VNDetectHumanRectanglesRequest`
/// (full-body people, even facing away or in dim lighting) in a single Neural Engine pass!
actor VisionFaceDetector {
    private var lastRunAt: TimeInterval = 0
    private var busy = false

    func detectPeople(in image: UIImage, minInterval: TimeInterval = 0.22) -> VisionDetections? {
        let now = Date().timeIntervalSinceReferenceDate
        guard !busy, (now - lastRunAt) >= minInterval, let cgImage = image.cgImage else {
            return nil
        }
        busy = true
        lastRunAt = now
        defer { busy = false }

        let faceReq = VNDetectFaceRectanglesRequest()
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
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
            let faces = (faceReq.results ?? []).map { toTopLeft($0.boundingBox) }
            let humans = (humanReq.results ?? []).filter { $0.confidence >= 0.45 }.map { toTopLeft($0.boundingBox) }
            return VisionDetections(faces: faces, humans: humans)
        } catch {
            return VisionDetections(faces: [], humans: [])
        }
    }

    /// Checks whether a normalized top-left bounding box overlaps the selected Sentry Zone ROI.
    static func boxMatchesZone(_ box: CGRect, zone: String) -> Bool {
        let cx = box.midX
        switch zone {
        case "left":   return cx <= 0.45
        case "center": return cx >= 0.22 && cx <= 0.78
        case "right":  return cx >= 0.55
        default:       return true
        }
    }
}
