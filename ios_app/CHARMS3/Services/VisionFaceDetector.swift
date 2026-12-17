import CoreGraphics
import Foundation
import UIKit
import Vision

/// Hardware-accelerated Apple Neural Engine face detector (`Vision.framework`).
/// Runs smoothly on live ESP32-S3 MJPEG frames with zero extra ML bundle size,
/// returning normalized SwiftUI top-left bounding boxes (0...1) for green PERSON overlays
/// and instant Sentry auto-capture triggers!
actor VisionFaceDetector {
    private var lastRunAt: TimeInterval = 0
    private var busy = false

    func detectFaces(in image: UIImage, minInterval: TimeInterval = 0.22) -> [CGRect]? {
        let now = Date().timeIntervalSinceReferenceDate
        guard !busy, (now - lastRunAt) >= minInterval, let cgImage = image.cgImage else {
            return nil
        }
        busy = true
        lastRunAt = now
        defer { busy = false }

        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            let obs = request.results ?? []
            // Vision uses bottom-left normalized coordinates -> convert to SwiftUI top-left (0...1)
            return obs.map { face in
                let bb = face.boundingBox
                return CGRect(
                    x: max(0, min(1, bb.origin.x)),
                    y: max(0, min(1, 1.0 - bb.origin.y - bb.size.height)),
                    width: max(0, min(1, bb.size.width)),
                    height: max(0, min(1, bb.size.height))
                )
            }
        } catch {
            return []
        }
    }

    /// Checks whether a normalized top-left face box overlaps the selected Sentry Zone ROI.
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
