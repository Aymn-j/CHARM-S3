import CoreImage
import CoreImage.CIFilterBuiltins
import Photos
import UIKit

/// Hardware-accelerated Apple Metal `CIContext` Darkroom processor + `PHPhotoLibrary` saver.
final class DarkroomProcessor: @unchecked Sendable {
    static let shared = DarkroomProcessor()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func render(image: UIImage, adjustments: DarkroomAdjustments) -> UIImage {
        guard var current = CIImage(image: image) else { return image }

        // 1. Base Preset Color Grade
        switch adjustments.preset {
        case .pixelHdr:
            let vib = CIFilter.vibrance()
            vib.inputImage = current
            vib.amount = 0.25
            current = vib.outputImage ?? current
        case .gold94:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = current
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5400, y: 8)
            current = temp.outputImage ?? current
        case .ccd2002:
            let mono = CIFilter.photoEffectProcess()
            mono.inputImage = current
            current = mono.outputImage ?? current
        case .polaroid:
            let inst = CIFilter.photoEffectInstant()
            inst.inputImage = current
            current = inst.outputImage ?? current
        case .mono:
            let noir = CIFilter.photoEffectNoir()
            noir.inputImage = current
            current = noir.outputImage ?? current
        case .cyber:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = current
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 7800, y: -18)
            current = temp.outputImage ?? current
        case .nvg:
            let fc = CIFilter.falseColor()
            fc.inputImage = current
            fc.color0 = CIColor(red: 0.01, green: 0.06, blue: 0.02)
            fc.color1 = CIColor(red: 0.25, green: 1.0, blue: 0.45)
            current = fc.outputImage ?? current
        case .thermal:
            let fc = CIFilter.falseColor()
            fc.inputImage = current
            fc.color0 = CIColor(red: 0.08, green: 0.02, blue: 0.35)
            fc.color1 = CIColor(red: 1.0, green: 0.65, blue: 0.12)
            current = fc.outputImage ?? current
        }

        // 2. Exposure
        if abs(adjustments.exposure) > 0.01 {
            let exp = CIFilter.exposureAdjust()
            exp.inputImage = current
            exp.ev = Float(adjustments.exposure)
            current = exp.outputImage ?? current
        }

        // 3. Contrast & Saturation
        let cc = CIFilter.colorControls()
        cc.inputImage = current
        cc.contrast = Float(adjustments.contrast)
        cc.saturation = Float(adjustments.saturation)
        current = cc.outputImage ?? current

        // 4. Warmth shift
        if abs(adjustments.warmth) > 0.01 {
            let t = CIFilter.temperatureAndTint()
            t.inputImage = current
            t.neutral = CIVector(x: 6500, y: 0)
            t.targetNeutral = CIVector(x: 6500 - adjustments.warmth * 1800, y: 0)
            current = t.outputImage ?? current
        }

        // 5. Vignette
        if adjustments.vignette > 0.02 {
            let vig = CIFilter.vignette()
            vig.inputImage = current
            vig.intensity = Float(adjustments.vignette)
            vig.radius = 2.0
            current = vig.outputImage ?? current
        }

        guard let cg = ciContext.createCGImage(current, from: current.extent) else {
            return image
        }
        return UIImage(cgImage: cg, scale: image.scale, orientation: image.imageOrientation)
    }

    static func savePhotoToLibrary(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "CHARM", code: 403, userInfo: [NSLocalizedDescriptionKey: "Photos permission denied — allow in iOS Settings"])
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    static func saveVideoToLibrary(fileURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw NSError(domain: "CHARM", code: 404, userInfo: [NSLocalizedDescriptionKey: "Video file not found on device"])
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "CHARM", code: 403, userInfo: [NSLocalizedDescriptionKey: "Photos permission denied — allow in iOS Settings"])
        }
        var created = false
        try await PHPhotoLibrary.shared().performChanges {
            created = (PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL) != nil)
        }
        if !created {
            throw NSError(domain: "CHARM", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not save video to Apple Photos"])
        }
    }
}
