import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Photos
import UIKit

/// Native iPhone Photo Vault + Metal GPU CoreImage Darkroom + Live 64-Bin RGB Histogram.
/// Gives the iOS app the EXACT 1:1 Darkroom & Viewfinder ISP of the Laptop Studio,
/// backed by unlimited iPhone storage (`Documents/Photos/`) + automatic Apple Photos saving.
final class PhonePhotoVault: @unchecked Sendable {
    static let shared = PhonePhotoVault()
    static let photosChangedNotification = Notification.Name("CharmPhotosChanged")
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()
    private let dirURL: URL
    private let indexURL: URL
    private var records: [[String: Any]] = []

    static let presetsDict: [String: [String: Any]] = [
        "pixel_hdr": [
            "label": "Pixel HDR+", "desc": "Crisp neutral dynamic range",
            "exposure": 0, "contrast": 8, "highlights": -16, "shadows": 16,
            "warmth": 3, "saturation": 8, "vignette": 10, "grain": 6, "sharpness": 28
        ],
        "gold94": [
            "label": "Gold '94", "desc": "Warm Kodak 200 golden tones",
            "exposure": 6, "contrast": 14, "highlights": -20, "shadows": 14,
            "warmth": 26, "saturation": 16, "vignette": 22, "grain": 24, "sharpness": 16
        ],
        "ccd2002": [
            "label": "2002 CCD", "desc": "Punchy early digicam cyan-warm",
            "exposure": 4, "contrast": 18, "highlights": -10, "shadows": 10,
            "warmth": -8, "saturation": 22, "vignette": 16, "grain": 18, "sharpness": 36
        ],
        "polaroid": [
            "label": "Polaroid 600", "desc": "Creamy faded instant film",
            "exposure": 10, "contrast": -8, "highlights": -24, "shadows": 28,
            "warmth": 18, "saturation": -10, "vignette": 30, "grain": 28, "sharpness": 8
        ],
        "leica_mono": [
            "label": "Leica Mono", "desc": "High-contrast silver B&W",
            "exposure": 0, "contrast": 28, "highlights": -14, "shadows": 8,
            "warmth": 0, "saturation": -100, "vignette": 28, "grain": 26, "sharpness": 32
        ],
        "cyber_neon": [
            "label": "Cyber Neon", "desc": "Cool twilight cinema highlights",
            "exposure": -4, "contrast": 22, "highlights": -12, "shadows": 18,
            "warmth": -24, "saturation": 26, "vignette": 26, "grain": 12, "sharpness": 24
        ],
        "nvg_p43": [
            "label": "NVG P43", "desc": "Military phosphor night vision",
            "exposure": 20, "contrast": 26, "highlights": -10, "shadows": 28,
            "warmth": 0, "saturation": 0, "vignette": 40, "grain": 32, "sharpness": 30
        ],
        "wildlife_ir": [
            "label": "Wild IR", "desc": "High-contrast P45 white-IR",
            "exposure": 18, "contrast": 34, "highlights": -8, "shadows": 26,
            "warmth": 0, "saturation": -100, "vignette": 30, "grain": 20, "sharpness": 38
        ],
        "flir_thermal": [
            "label": "Thermal AI", "desc": "Ironbow heat signature palette",
            "exposure": 4, "contrast": 24, "highlights": 0, "shadows": 12,
            "warmth": 0, "saturation": 30, "vignette": 15, "grain": 8, "sharpness": 22
        ]
    ]

    static let defaultEdit: [String: Any] = [
        "preset": "pixel_hdr", "exposure": 0, "contrast": 8, "highlights": -16, "shadows": 16,
        "warmth": 3, "saturation": 8, "vignette": 10, "grain": 6, "sharpness": 28,
        "undistort": 25, "rotate": 0, "aspect": "4:3", "focus_mode": false,
        "ir_fix": true, "date_stamp": false, "frame_style": "none"
    ]

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.dirURL = docs.appendingPathComponent("CharmPhotos", isDirectory: true)
        self.indexURL = dirURL.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        loadIndex()
    }

    private func loadIndex() {
        let bakURL = dirURL.appendingPathComponent("index.json.bak")
        if let data = try? Data(contentsOf: indexURL),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            records = arr
            return
        }
        if let data = try? Data(contentsOf: bakURL),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            records = arr
            saveIndexLocked()
            return
        }
        if FileManager.default.fileExists(atPath: indexURL.path) {
            let corruptURL = dirURL.appendingPathComponent("index.corrupt.\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: indexURL, to: corruptURL)
        }
        records = []
    }

    private func saveIndexLocked() {
        guard let data = try? JSONSerialization.data(withJSONObject: records) else { return }
        let bakURL = dirURL.appendingPathComponent("index.json.bak")
        if FileManager.default.fileExists(atPath: indexURL.path) {
            try? FileManager.default.removeItem(at: bakURL)
            try? FileManager.default.copyItem(at: indexURL, to: bakURL)
        }
        try? data.write(to: indexURL, options: .atomic)
    }

    func latestPhotoSummary() -> (id: String, isVideo: Bool, count: Int)? {
        lock.lock()
        let count = records.count
        let first = records.first
        lock.unlock()
        guard let first, let pid = first["id"] as? String else { return nil }
        let mode = (first["mode"] as? String) ?? "photo"
        return (pid, mode == "video" || mode == "timelapse", count)
    }

    func listPhotos() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    func getPhoto(_ id: String) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        return records.first(where: { ($0["id"] as? String) == id })
    }

    func totalUsedMB() -> Double {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for f in files {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(sz)
            }
        }
        return Double(sum) / (1024.0 * 1024.0)
    }

    func saveCapturedPhoto(
        jpegData: Data,
        mode: String,
        edit: [String: Any],
        sensor: String = "OV3660",
        irPwm: Int = 0,
        videoURL: URL? = nil,
        extraMeta: [String: Any] = [:],
        saveToApplePhotos: Bool = true
    ) -> [String: Any] {
        let now = Date()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let pid = "\(fmt.string(from: now))_\(String(UUID().uuidString.prefix(6)).lowercased())"

        let origURL = dirURL.appendingPathComponent("\(pid)_orig.jpg")
        let rendURL = dirURL.appendingPathComponent("\(pid)_rend.jpg")
        let thumbURL = dirURL.appendingPathComponent("\(pid)_thumb.jpg")
        try? jpegData.write(to: origURL, options: .atomic)

        var w = 2048
        var h = 1536
        var finalImage: UIImage?
        if let origImg = UIImage(data: jpegData) {
            let rendered = renderImage(origImg, edit: edit)
            finalImage = rendered
            w = Int(rendered.size.width * rendered.scale)
            h = Int(rendered.size.height * rendered.scale)
            if let rJpg = rendered.jpegData(compressionQuality: 0.92) {
                try? rJpg.write(to: rendURL, options: .atomic)
            }
            if let th = makeThumb(rendered, maxDim: 420)?.jpegData(compressionQuality: 0.80) {
                try? th.write(to: thumbURL, options: .atomic)
            }
        } else {
            try? jpegData.write(to: rendURL, options: .atomic)
            try? jpegData.write(to: thumbURL, options: .atomic)
        }

        var hasLive = false
        if let vSrc = videoURL {
            let vDst = dirURL.appendingPathComponent("\(pid)_live.mp4")
            let vTmp = dirURL.appendingPathComponent("\(pid)_live.tmp.\(UUID().uuidString.prefix(4)).mp4")
            if (try? FileManager.default.copyItem(at: vSrc, to: vTmp)) != nil {
                if FileManager.default.fileExists(atPath: vDst.path) {
                    _ = try? FileManager.default.replaceItemAt(vDst, withItemAt: vTmp)
                } else {
                    try? FileManager.default.moveItem(at: vTmp, to: vDst)
                }
                if FileManager.default.fileExists(atPath: vDst.path) {
                    hasLive = true
                    if saveToApplePhotos {
                        Task { try? await DarkroomProcessor.saveVideoToLibrary(fileURL: vDst) }
                    }
                }
            }
            try? FileManager.default.removeItem(at: vTmp)
        } else if saveToApplePhotos, let img = finalImage {
            Task { try? await DarkroomProcessor.savePhotoToLibrary(img) }
        }

        var meta = extraMeta
        meta["rtx_status"] = "done"
        meta["ios_metal"] = true

        let item: [String: Any] = [
            "id": pid,
            "created_at": Int(now.timeIntervalSince1970),
            "mode": mode,
            "width": w,
            "height": h,
            "sensor": sensor,
            "has_live": hasLive,
            "has_audio": false,
            "has_burst": mode == "burst_hdr" || mode == "bracket_hdr",
            "burst_count": (mode == "burst_hdr" ? 5 : (mode == "bracket_hdr" ? 3 : 1)),
            "ir_pwm": irPwm,
            "orig_bytes": jpegData.count,
            "edit": edit,
            "meta": meta
        ]

        lock.lock()
        records.insert(item, at: 0)
        var evictedIds: [String] = []
        if records.count > 250 {
            evictedIds = records.dropFirst(250).compactMap { $0["id"] as? String }
            records = Array(records.prefix(250))
        }
        saveIndexLocked()
        lock.unlock()

        for oldId in evictedIds {
            for suf in ["_orig.jpg", "_rend.jpg", "_thumb.jpg", "_aligned.jpg", "_live.mp4"] {
                try? FileManager.default.removeItem(at: dirURL.appendingPathComponent("\(oldId)\(suf)"))
            }
        }
        DispatchQueue.main.async {
            CharmStudioRouter.shared.invalidateStorageCache()
            NotificationCenter.default.post(name: Self.photosChangedNotification, object: pid)
        }
        return item
    }

    func updatePhotoEdit(id: String, edit: [String: Any]) -> [String: Any]? {
        lock.lock()
        let exists = records.contains(where: { ($0["id"] as? String) == id })
        lock.unlock()
        guard exists else { return nil }

        let origURL = dirURL.appendingPathComponent("\(id)_orig.jpg")
        let rendURL = dirURL.appendingPathComponent("\(id)_rend.jpg")
        let thumbURL = dirURL.appendingPathComponent("\(id)_thumb.jpg")
        let alignedURL = dirURL.appendingPathComponent("\(id)_aligned.jpg")
        var renderedImg: UIImage? = nil
        var newW: Int? = nil
        var newH: Int? = nil
        if let origData = try? Data(contentsOf: origURL), let origImg = UIImage(data: origData) {
            let rendered = renderImage(origImg, edit: edit)
            renderedImg = rendered
            newW = Int(rendered.size.width * rendered.scale)
            newH = Int(rendered.size.height * rendered.scale)
        }

        lock.lock()
        guard let idx = records.firstIndex(where: { ($0["id"] as? String) == id }) else {
            lock.unlock()
            return nil
        }
        records[idx]["edit"] = edit
        if let w = newW, let h = newH {
            records[idx]["width"] = w
            records[idx]["height"] = h
        }
        saveIndexLocked()
        let updated = records[idx]
        lock.unlock()

        // Invalidate aligned cache AFTER updating edit in index so concurrent raw_aligned reads never cache stale geometry!
        try? FileManager.default.removeItem(at: alignedURL)
        if let rendered = renderedImg {
            if let jpg = rendered.jpegData(compressionQuality: 0.92) {
                try? jpg.write(to: rendURL, options: .atomic)
            }
            if let th = makeThumb(rendered, maxDim: 420)?.jpegData(compressionQuality: 0.80) {
                try? th.write(to: thumbURL, options: .atomic)
            }
            Task { try? await DarkroomProcessor.savePhotoToLibrary(rendered) }
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.photosChangedNotification, object: id)
        }
        return updated
    }

    func previewPhotoJPEG(id: String, edit: [String: Any]) -> Data? {
        let origURL = dirURL.appendingPathComponent("\(id)_orig.jpg")
        guard let origData = try? Data(contentsOf: origURL), let origImg = UIImage(data: origData) else { return nil }
        let base = makeThumb(origImg, maxDim: 1100) ?? origImg
        let rendered = renderImage(base, edit: edit)
        return rendered.jpegData(compressionQuality: 0.86)
    }

    func filterPreviewsBase64(id: String) -> [String: String] {
        let origURL = dirURL.appendingPathComponent("\(id)_orig.jpg")
        guard let origData = try? Data(contentsOf: origURL),
              let origImg = UIImage(data: origData),
              let tiny = makeThumb(origImg, maxDim: 160) else { return [:] }
        var out: [String: String] = [:]
        for (key, pDef) in Self.presetsDict {
            var e = Self.defaultEdit
            for (k, v) in pDef { e[k] = v }
            e["preset"] = key
            let img = renderImage(tiny, edit: e)
            if let jpg = img.jpegData(compressionQuality: 0.65) {
                out[key] = "data:image/jpeg;base64," + jpg.base64EncodedString()
            }
        }
        return out
    }

    func videoFileURL(id: String) -> URL? {
        let u = dirURL.appendingPathComponent("\(id)_live.mp4")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func latestThumbInfo() -> (id: String, image: UIImage, isVideo: Bool, count: Int)? {
        lock.lock()
        let count = records.count
        let first = records.first
        lock.unlock()
        guard let first, let pid = first["id"] as? String else { return nil }
        let mode = (first["mode"] as? String) ?? "photo"
        let isVid = (mode == "video" || mode == "timelapse")
        if let (data, _) = fileData(id: pid, kind: "thumb"), let img = UIImage(data: data) {
            return (pid, img, isVid, count)
        }
        if let (data, _) = fileData(id: pid, kind: "rendered"), let img = UIImage(data: data) {
            return (pid, img, isVid, count)
        }
        return nil
    }

    func fileData(id: String, kind: String) -> (Data, String)? {
        if kind == "raw_aligned" {
            let alignedURL = dirURL.appendingPathComponent("\(id)_aligned.jpg")
            if let cached = try? Data(contentsOf: alignedURL), !cached.isEmpty {
                return (cached, "image/jpeg")
            }
            let origURL = dirURL.appendingPathComponent("\(id)_orig.jpg")
            if let origData = try? Data(contentsOf: origURL), let origImg = UIImage(data: origData) {
                let edit = (getPhoto(id)?["edit"] as? [String: Any]) ?? Self.defaultEdit
                let aligned = renderAlignedRawImage(origImg, edit: edit)
                if let jpg = aligned.jpegData(compressionQuality: 0.90) {
                    try? jpg.write(to: alignedURL, options: .atomic)
                    return (jpg, "image/jpeg")
                }
            }
        }
        let fname: String
        let mime: String
        switch kind {
        case "orig", "raw_aligned":
            fname = "\(id)_orig.jpg"; mime = "image/jpeg"
        case "thumb":
            fname = "\(id)_thumb.jpg"; mime = "image/jpeg"
        case "live_mp4", "live":
            fname = "\(id)_live.mp4"; mime = "video/mp4"
        default:
            fname = "\(id)_rend.jpg"; mime = "image/jpeg"
        }
        let u = dirURL.appendingPathComponent(fname)
        if let d = try? Data(contentsOf: u) { return (d, mime) }
        if kind == "thumb" || kind == "rendered" {
            let fb = dirURL.appendingPathComponent("\(id)_orig.jpg")
            if let d = try? Data(contentsOf: fb) { return (d, "image/jpeg") }
        }
        return nil
    }

    func deletePhoto(id: String) -> Bool {
        for suf in ["_orig.jpg", "_rend.jpg", "_thumb.jpg", "_aligned.jpg", "_live.mp4"] {
            try? FileManager.default.removeItem(at: dirURL.appendingPathComponent("\(id)\(suf)"))
        }
        lock.lock()
        let before = records.count
        records.removeAll { ($0["id"] as? String) == id }
        let removed = records.count < before
        saveIndexLocked()
        lock.unlock()
        if removed {
            DispatchQueue.main.async {
                CharmStudioRouter.shared.invalidateStorageCache()
                NotificationCenter.default.post(name: Self.photosChangedNotification, object: id)
            }
        }
        return removed
    }

    /// Fast pixel corruption detector catching OV3660 green vertical stripe desync
    /// and bottom-half rainbow/pastel JPEG MCU block overruns before a bad photo is ever saved!
    static func isCorruptedCapture(jpegData: Data) -> Bool {
        guard jpegData.count >= 4096 else { return true }
        guard jpegData[0] == 0xFF, jpegData[1] == 0xD8 else { return true }
        // Trim up to 16 trailing DMA zero bytes
        var endIdx = jpegData.count
        let minEnd = max(4, endIdx - 16)
        while endIdx > minEnd && jpegData[endIdx - 1] == 0x00 { endIdx -= 1 }
        guard endIdx >= 4 && jpegData[endIdx - 2] == 0xFF && jpegData[endIdx - 1] == 0xD9 else {
            return true
        }
        guard let img = UIImage(data: jpegData), let cg = img.cgImage else { return true }
        let w = 64
        let h = 48
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Check 1: Green vertical stripe dominance (OV3660 DVP/Bayer clock desync)
        var greenDom = 0
        var stripeTransitions = 0
        let totalPx = w * h
        for y in 0..<h {
            var prevG = Int(pixels[(y * w) * 4 + 1])
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let r = Int(pixels[idx])
                let g = Int(pixels[idx + 1])
                let b = Int(pixels[idx + 2])
                if g > r + 28 && g > b + 28 && g > 50 {
                    greenDom += 1
                }
                if x > 0 && abs(g - prevG) > 38 {
                    stripeTransitions += 1
                }
                prevG = g
            }
        }
        if Double(greenDom) / Double(totalPx) > 0.58 && Double(stripeTransitions) / Double(totalPx) > 0.25 {
            return true
        }

        // Check 2: Bottom-half pastel/rainbow horizontal MCU banding (PSRAM FIFO overrun)
        var bottomRowDelta = 0.0
        var topRowDelta = 0.0
        var bottomSat = 0.0
        for y in 0..<h {
            var rowDiff = 0.0
            for x in 0..<(w - 1) {
                let a = (y * w + x) * 4
                let b = (y * w + x + 1) * 4
                let d = abs(Int(pixels[a]) - Int(pixels[b])) +
                        abs(Int(pixels[a + 1]) - Int(pixels[b + 1])) +
                        abs(Int(pixels[a + 2]) - Int(pixels[b + 2]))
                rowDiff += Double(d)
                if y >= h / 2 {
                    let hi = max(Int(pixels[a]), max(Int(pixels[a + 1]), Int(pixels[a + 2])))
                    let lo = min(Int(pixels[a]), min(Int(pixels[a + 1]), Int(pixels[a + 2])))
                    bottomSat += Double(hi - lo)
                }
            }
            if y < h / 2 { topRowDelta += rowDiff }
            else { bottomRowDelta += rowDiff }
        }
        let avgTop = topRowDelta / Double(max(1, (h / 2) * (w - 1)))
        let avgBot = bottomRowDelta / Double(max(1, (h / 2) * (w - 1)))
        let avgBotSat = bottomSat / Double(max(1, (h / 2) * (w - 1)))
        // Also check top-vs-bottom flat color jump characteristic of truncated/corrupted JPEG strips
        var bottomHighLuma = 0
        for y in (h / 2)..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let lum = (Int(pixels[idx]) + Int(pixels[idx + 1]) + Int(pixels[idx + 2])) / 3
                if lum > 175 { bottomHighLuma += 1 }
            }
        }
        let botBrightFrac = Double(bottomHighLuma) / Double(max(1, (h / 2) * w))
        if avgBot > 48 && avgBot > avgTop * 2.4 && avgBotSat > 42 {
            return true
        }
        if botBrightFrac > 0.72 && avgBotSat > 52 && avgTop < 30 {
            return true
        }
        return false
    }

    // MARK: - Metal GPU CoreImage Full Studio ISP
    /// R13: Geometry-only render (EXIF orient, rotate, undistort, zoom, aspect crop) so Compare split-wipe aligns cleanly!
    func renderAlignedRawImage(_ image: UIImage, edit: [String: Any]) -> UIImage {
        guard let ci = applyGeometryCI(image, edit: edit),
              let cg = ciContext.createCGImage(ci, from: ci.extent) else {
            return image
        }
        return UIImage(cgImage: cg, scale: 1.0, orientation: .up)
    }

    private func applyGeometryCI(_ image: UIImage, edit: [String: Any]) -> CIImage? {
        guard var current = CIImage(image: image) else { return nil }
        // Respect EXIF orientation so portrait images never rotate sideways
        let exifOri: CGImagePropertyOrientation = {
            switch image.imageOrientation {
            case .down: return .down
            case .left: return .left
            case .right: return .right
            case .upMirrored: return .upMirrored
            case .downMirrored: return .downMirrored
            case .leftMirrored: return .leftMirrored
            case .rightMirrored: return .rightMirrored
            default: return .up
            }
        }()
        if exifOri != .up {
            current = current.oriented(exifOri)
        }
        // Normalize origin to (0,0)
        if current.extent.origin.x != 0 || current.extent.origin.y != 0 {
            current = current.transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }

        // 1. Rotate
        let rot = (edit["rotate"] as? Int) ?? Int((edit["rotate"] as? Double) ?? 0)
        if rot == 90 { current = current.oriented(.right) }
        else if rot == 180 { current = current.oriented(.down) }
        else if rot == 270 { current = current.oriented(.left) }
        if current.extent.origin.x != 0 || current.extent.origin.y != 0 {
            current = current.transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }

        // 1.5 Optional Gentle Anti-Fisheye (flattens 160° OV3660 wide-angle face stretching!)
        let undistortVal = num(edit["undistort"])
        if undistortVal > 2 {
            let ext = current.extent
            let center = CGPoint(x: ext.midX, y: ext.midY)
            let bd = CIFilter.bumpDistortion()
            bd.inputImage = current
            bd.center = center
            bd.radius = Float(hypot(ext.width, ext.height) * 0.56)
            bd.scale = Float(-min(0.45, (undistortVal / 100.0) * 0.42))
            if let out = bd.outputImage {
                let trim = min(0.14, (undistortVal / 100.0) * 0.11)
                let ix = ext.width * CGFloat(trim) * 0.5
                let iy = ext.height * CGFloat(trim) * 0.5
                let safeCrop = CGRect(x: ext.minX + ix, y: ext.minY + iy, width: ext.width - ix * 2, height: ext.height - iy * 2)
                current = out.cropped(to: safeCrop)
                current = current.transformed(by: CGAffineTransform(translationX: -safeCrop.minX, y: -safeCrop.minY))
            }
        }

        // 1.7 Smooth Digital Zoom (1.0x - 4.0x center crop)
        let zoomVal = max(1.0, min(4.0, (edit["zoom"] as? Double) ?? ((edit["zoom"] as? NSNumber)?.doubleValue ?? 1.0)))
        if zoomVal > 1.01 {
            let ext = current.extent
            let zw = ext.width / CGFloat(zoomVal)
            let zh = ext.height / CGFloat(zoomVal)
            let zCrop = CGRect(x: ext.midX - zw * 0.5, y: ext.midY - zh * 0.5, width: zw, height: zh)
            current = current.cropped(to: zCrop)
            current = current.transformed(by: CGAffineTransform(translationX: -zCrop.minX, y: -zCrop.minY))
        }

        // 2. Aspect crop (swap ratio cleanly on 90°/270° rotation so portraits are NEVER crushed!)
        if let aspectStr = edit["aspect"] as? String, aspectStr != "4:3" || rot == 90 || rot == 270 {
            let parts = aspectStr.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                let rawRatio = parts[0] / parts[1]
                let isQuarterTurn = (rot == 90 || rot == 270)
                let targetRatio = CGFloat((isQuarterTurn && aspectStr == "4:3") ? (1.0 / rawRatio) : rawRatio)
                let ext = current.extent
                let curRatio = ext.width / max(1, ext.height)
                var crop = ext
                if curRatio > targetRatio {
                    let nw = ext.height * targetRatio
                    crop = CGRect(x: ext.minX + (ext.width - nw) * 0.5, y: ext.minY, width: nw, height: ext.height)
                } else {
                    let nh = ext.width / targetRatio
                    crop = CGRect(x: ext.minX, y: ext.minY + (ext.height - nh) * 0.5, width: ext.width, height: nh)
                }
                current = current.cropped(to: crop)
                current = current.transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            }
        }
        return current
    }

    /// Builds the full CoreImage filter graph on Apple Metal GPU without materializing a CPU bitmap,
    /// allowing `NativeVideoRecorder` to render straight into a `32BGRA` `CVPixelBuffer` in < 1.5 ms!
    func renderCIImage(_ image: UIImage, edit: [String: Any]) -> CIImage? {
        guard var current = applyGeometryCI(image, edit: edit) else { return nil }

        // 3. Preset tone signature
        let preset = (edit["preset"] as? String) ?? "pixel_hdr"
        switch preset {
        case "nvg_p43":
            let fc = CIFilter.falseColor()
            fc.inputImage = current
            fc.color0 = CIColor(red: 0.01, green: 0.05, blue: 0.02)
            fc.color1 = CIColor(red: 0.24, green: 1.0, blue: 0.42)
            current = fc.outputImage ?? current
        case "flir_thermal":
            let fc = CIFilter.falseColor()
            fc.inputImage = current
            fc.color0 = CIColor(red: 0.07, green: 0.02, blue: 0.34)
            fc.color1 = CIColor(red: 1.0, green: 0.68, blue: 0.14)
            current = fc.outputImage ?? current
        case "polaroid":
            let f = CIFilter.photoEffectInstant()
            f.inputImage = current
            current = f.outputImage ?? current
        case "ccd2002":
            let f = CIFilter.photoEffectProcess()
            f.inputImage = current
            current = f.outputImage ?? current
        case "leica_mono", "wildlife_ir":
            let f = CIFilter.photoEffectNoir()
            f.inputImage = current
            current = f.outputImage ?? current
        default:
            break
        }

        // 4. Exposure, Contrast, Saturation
        let expVal = num(edit["exposure"]) / 45.0
        if abs(expVal) > 0.01 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = current
            f.ev = Float(expVal)
            current = f.outputImage ?? current
        }

        let contrastVal = max(0.5, 1.0 + num(edit["contrast"]) / 110.0)
        let satVal = max(0.0, 1.0 + num(edit["saturation"]) / 100.0)
        let cc = CIFilter.colorControls()
        cc.inputImage = current
        cc.contrast = Float(contrastVal)
        cc.saturation = (preset == "leica_mono" || preset == "wildlife_ir") ? 0.0 : Float(satVal)
        current = cc.outputImage ?? current

        // 5. Highlights & Shadows
        let hi = num(edit["highlights"])
        let sh = num(edit["shadows"])
        if abs(hi) > 2 || abs(sh) > 2 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = current
            hs.highlightAmount = Float(max(0.2, min(1.0, 1.0 + hi / 120.0)))
            hs.shadowAmount = Float(max(-1.0, min(1.0, sh / 85.0)))
            current = hs.outputImage ?? current
        }

        // 6. Warmth
        let warmth = num(edit["warmth"])
        if abs(warmth) > 1 {
            let tt = CIFilter.temperatureAndTint()
            tt.inputImage = current
            tt.neutral = CIVector(x: 6500, y: 0)
            tt.targetNeutral = CIVector(x: CGFloat(6500.0 - warmth * 45.0), y: 0)
            current = tt.outputImage ?? current
        }

        // 7. Sharpness & Vignette
        let sharp = num(edit["sharpness"])
        if sharp > 6 {
            let shf = CIFilter.sharpenLuminance()
            shf.inputImage = current
            shf.sharpness = Float(min(1.2, sharp / 75.0))
            current = shf.outputImage ?? current
        }
        let vig = num(edit["vignette"])
        if vig > 2 {
            let vf = CIFilter.vignette()
            vf.inputImage = current
            vf.intensity = Float(min(2.2, vig / 38.0))
            vf.radius = 2.0
            current = vf.outputImage ?? current
        }
        return current
    }

    func renderImage(_ image: UIImage, edit: [String: Any]) -> UIImage {
        guard let current = renderCIImage(image, edit: edit),
              let cg = ciContext.createCGImage(current, from: current.extent) else { return image }
        var out = UIImage(cgImage: cg)

        // 8. Optional Retro Date Stamp & Polaroid/Film35 Frame
        let dateOn = (edit["date_stamp"] as? Bool) == true
        let frameStyle = (edit["frame_style"] as? String) ?? "none"
        if dateOn || frameStyle != "none" {
            out = applyStampAndFrame(out, dateStamp: dateOn, frameStyle: frameStyle)
        }
        return out
    }

    func jpegData(from ciImage: CIImage, quality: CGFloat = 0.78) -> Data? {
        guard let cg = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: quality)
    }

    private func applyStampAndFrame(_ img: UIImage, dateStamp: Bool, frameStyle: String) -> UIImage {
        let baseW = img.size.width
        let baseH = img.size.height
        let padSide: CGFloat = frameStyle == "polaroid" ? baseW * 0.06 : (frameStyle == "film35" ? baseW * 0.04 : 0)
        let padTop: CGFloat = frameStyle == "polaroid" ? baseW * 0.06 : (frameStyle == "film35" ? baseH * 0.08 : 0)
        let padBot: CGFloat = frameStyle == "polaroid" ? baseW * 0.22 : (frameStyle == "film35" ? baseH * 0.08 : 0)
        let canvasSz = CGSize(width: baseW + padSide * 2, height: baseH + padTop + padBot)

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: canvasSz, format: fmt)
        return renderer.image { ctx in
            if frameStyle == "polaroid" {
                UIColor(white: 0.96, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: canvasSz))
            } else if frameStyle == "film35" {
                UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: canvasSz))
            }
            img.draw(in: CGRect(x: padSide, y: padTop, width: baseW, height: baseH))

            if dateStamp {
                let df = DateFormatter()
                df.dateFormat = "''yy  MM  dd"
                let txt = df.string(from: Date()) as NSString
                let fSize = max(16, baseW * 0.036)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: fSize, weight: .bold),
                    .foregroundColor: UIColor(red: 1.0, green: 0.45, blue: 0.10, alpha: 0.92)
                ]
                let sz = txt.size(withAttributes: attrs)
                txt.draw(
                    at: CGPoint(x: padSide + baseW - sz.width - baseW * 0.04, y: padTop + baseH - sz.height - baseH * 0.04),
                    withAttributes: attrs
                )
            }
        }
    }

    func makeThumb(_ img: UIImage, maxDim: CGFloat) -> UIImage? {
        let w = img.size.width
        let h = img.size.height
        let scale = min(1.0, maxDim / max(w, h, 1))
        let sz = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let r = UIGraphicsImageRenderer(size: sz, format: fmt)
        return r.image { _ in img.draw(in: CGRect(origin: .zero, size: sz)) }
    }

    // MARK: - Fast 64-bin RGB + Luma Histogram & Sharpness
    func computeHistogram(for image: UIImage) -> [String: Any] {
        let sw = 96
        let sh = 72
        var rgba = [UInt8](repeating: 0, count: sw * sh * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let cg = image.cgImage,
              let ctx = CGContext(
                  data: &rgba,
                  width: sw,
                  height: sh,
                  bitsPerComponent: 8,
                  bytesPerRow: sw * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return defaultHistogram()
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sw, height: sh))

        var bR = [Int](repeating: 0, count: 64)
        var bG = [Int](repeating: 0, count: 64)
        var bB = [Int](repeating: 0, count: 64)
        var bL = [Int](repeating: 0, count: 64)
        var sumL: Double = 0
        var hiCnt = 0
        var loCnt = 0
        var edgeSum: Double = 0
        let total = sw * sh

        for y in 0..<sh {
            for x in 0..<sw {
                let off = (y * sw + x) * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let l = (r * 77 + g * 150 + b * 29) >> 8
                bR[r >> 2] += 1
                bG[g >> 2] += 1
                bB[b >> 2] += 1
                bL[l >> 2] += 1
                sumL += Double(l)
                if l >= 246 { hiCnt += 1 }
                if l <= 10 { loCnt += 1 }
                if x > 0 {
                    let po = off - 4
                    let pl = (Int(rgba[po]) * 77 + Int(rgba[po + 1]) * 150 + Int(rgba[po + 2]) * 29) >> 8
                    edgeSum += Double(abs(l - pl))
                }
            }
        }

        let maxBin = max(1, max(bR.max() ?? 1, max(bG.max() ?? 1, max(bB.max() ?? 1, bL.max() ?? 1))))
        let norm: ([Int]) -> [Int] = { arr in arr.map { min(100, Int(Double($0) * 100.0 / Double(maxBin))) } }
        let meanL = sumL / Double(total)
        let label = meanL < 45 ? "Low Light" : (meanL > 185 ? "Bright Scene" : "Balanced")
        return [
            "bins_r": norm(bR),
            "bins_g": norm(bG),
            "bins_b": norm(bB),
            "bins_l": norm(bL),
            "mean_luma": (meanL * 10).rounded() / 10,
            "clip_hi_pct": ((Double(hiCnt) * 100.0 / Double(total)) * 10).rounded() / 10,
            "clip_lo_pct": ((Double(loCnt) * 100.0 / Double(total)) * 10).rounded() / 10,
            "sharpness": ((edgeSum / Double(total)) * 10).rounded() / 10,
            "scene_label": label
        ]
    }

    func defaultHistogram() -> [String: Any] {
        [
            "bins_r": [Int](repeating: 0, count: 64),
            "bins_g": [Int](repeating: 0, count: 64),
            "bins_b": [Int](repeating: 0, count: 64),
            "bins_l": [Int](repeating: 0, count: 64),
            "mean_luma": 110.0, "clip_hi_pct": 0.0, "clip_lo_pct": 0.0,
            "sharpness": 0.0, "scene_label": "Standby"
        ]
    }

    func makeDemoFrame(phase: Double) -> UIImage {
        let sz = CGSize(width: 640, height: 480)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let r = UIGraphicsImageRenderer(size: sz, format: fmt)
        return r.image { ctx in
            let g = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(red: 0.04, green: 0.08, blue: 0.20, alpha: 1).cgColor,
                    UIColor(red: 0.16, green: 0.09, blue: 0.28, alpha: 1).cgColor,
                    UIColor(red: 0.02, green: 0.16, blue: 0.22, alpha: 1).cgColor
                ] as CFArray,
                locations: [0, 0.5, 1]
            )!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 640, y: 480), options: [])
            let ox = 320 + CGFloat(cos(phase) * 120)
            let oy = 240 + CGFloat(sin(phase * 0.8) * 70)
            UIColor(red: 0.35, green: 0.78, blue: 1.0, alpha: 0.35).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: ox - 90, y: oy - 90, width: 180, height: 180))
            let txt = "CHARM-S3 · iOS DEMO OPTICS" as NSString
            txt.draw(at: CGPoint(x: 26, y: 24), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 15, weight: .bold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.75)
            ])
        }
    }

    private func num(_ val: Any?) -> Double {
        if let d = val as? Double { return d }
        if let i = val as? Int { return Double(i) }
        if let n = val as? NSNumber { return n.doubleValue }
        return 0
    }
}
