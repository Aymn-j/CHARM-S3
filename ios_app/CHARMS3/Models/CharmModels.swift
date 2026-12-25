import Foundation

struct CharmStatus: Codable, Sendable {
    var standalone: Bool?
    var connected: Bool?
    var port: String?
    var statusMsg: String?
    var fw: String?
    var sensor: String?
    var fps: Double?
    var irPwm: Int?
    var exp: Int?
    var chime: Bool?
    var psramFreeKb: Int?
    var storageMode: String?
    var storageUsedKb: Int?
    var storageTotalKb: Int?
    var wifiSta: Bool?
    var wifiAp: Bool?
    var ip: String?
    var rssi: Int?
    var volume: Int?
    var bleMode: Int?
    var bleConnected: Bool?
    var bleOwner: String?
    var telemetry: CameraTelemetry?
    var speaker: SpeakerState?
    var sentry: SentryState?
    var lecture: LectureState?

    enum CodingKeys: String, CodingKey {
        case standalone, connected, port, fw, sensor, fps, exp, chime, ip, rssi, volume
        case telemetry, speaker, sentry, lecture
        case statusMsg = "status_msg"
        case irPwm = "ir_pwm"
        case psramFreeKb = "psram_free_kb"
        case storageMode = "storage_mode"
        case storageUsedKb = "storage_used_kb"
        case storageTotalKb = "storage_total_kb"
        case wifiSta = "wifi_sta"
        case wifiAp = "wifi_ap"
        case bleMode = "ble_mode"
        case bleConnected = "ble_connected"
        case bleOwner = "ble_owner"
    }
}

struct CameraTelemetry: Codable, Sendable {
    var fw: String?
    var camReady: Bool?
    var sensor: String?
    var fps: Double?
    var irPwm: Int?
    var exp: Int?
    var psramFreeKb: Int?
    var heapFreeKb: Int?
    var previewRes: String?
    var heroRes: String?
    var aecRows: Int?
    var vtsRows: Int?
    var agcGain: Int?

    enum CodingKeys: String, CodingKey {
        case fw, sensor, fps, exp
        case camReady = "cam_ready"
        case irPwm = "ir_pwm"
        case psramFreeKb = "psram_free_kb"
        case heapFreeKb = "heap_free_kb"
        case previewRes = "preview_res"
        case heroRes = "hero_res"
        case aecRows = "aec_rows"
        case vtsRows = "vts_rows"
        case agcGain = "agc_gain"
    }
}

struct SpeakerState: Codable, Sendable {
    var playing: Bool?
    var paused: Bool?
    var loaded: Bool?
    var isRadio: Bool?
    var buffering: Bool?
    var trackId: String?
    var title: String?
    var artist: String?
    var volume: Int?
    var elapsedS: Double?
    var bars: [Int]?

    enum CodingKeys: String, CodingKey {
        case playing, paused, loaded, buffering, title, artist, volume, bars
        case isRadio = "is_radio"
        case trackId = "track_id"
        case elapsedS = "elapsed_s"
    }
}

struct SentryEvent: Codable, Sendable, Identifiable {
    var id: String { "\(photoId)-\(ts)" }
    var ts: Int
    var photoId: String
    var reason: String
    var motionPct: Int

    enum CodingKeys: String, CodingKey {
        case ts, reason
        case photoId = "photo_id"
        case motionPct = "motion_pct"
    }
}

struct SentryState: Codable, Sendable {
    var enabled: Bool?
    var detections: Int?
    var cooldownS: Int?
    var sensitivity: String?
    var zone: String?
    var captureMode: String?
    var chime: Bool?
    var showBoxes: Bool?
    var motionPct: Int?
    var events: [SentryEvent]?

    enum CodingKeys: String, CodingKey {
        case enabled, detections, sensitivity, zone, chime, events
        case cooldownS = "cooldown_s"
        case captureMode = "capture_mode"
        case showBoxes = "show_boxes"
        case motionPct = "motion_pct"
    }
}

struct LectureState: Codable, Sendable {
    var recording: Bool?
    var id: String?
    var title: String?
    var elapsedS: Double?
    var bytes: Int?
    var rmsPct: Double?
    var peakPct: Double?
    var peakDb: Double?

    enum CodingKeys: String, CodingKey {
        case recording, id, title, bytes
        case elapsedS = "elapsed_s"
        case rmsPct = "rms_pct"
        case peakPct = "peak_pct"
        case peakDb = "peak_db"
    }
}

struct GalleryPhoto: Codable, Sendable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var size: Int
}

struct LectureRecord: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var title: String
    var durationS: Double
    var sampleRate: Int
    var bytes: Int

    enum CodingKeys: String, CodingKey {
        case id, title, bytes
        case durationS = "duration_s"
        case sampleRate = "sample_rate"
    }
}

struct LecturesResponse: Codable, Sendable {
    var lectures: [LectureRecord]
}

struct MusicTrackItem: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var name: String
    var artist: String
    var durationS: Double
    var bytes: Int

    enum CodingKeys: String, CodingKey {
        case id, name, artist, bytes
        case durationS = "duration_s"
    }
}

struct MusicLibraryResp: Codable, Sendable {
    var tracks: [MusicTrackItem]
}

struct RadioPreset: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var name: String
    var cat: String
    var sub: String
    var url: String
}

struct WifiNetwork: Codable, Sendable, Identifiable, Hashable {
    var id: String { "\(ssid)-\(ch)-\(rssi)" }
    var ssid: String
    var rssi: Int
    var ch: Int
}

struct WifiJoinResponse: Codable, Sendable {
    var ok: Bool
    var ip: String?
    var err: String?
}

struct BleBeacon: Codable, Sendable, Identifiable, Hashable {
    var id: String { addr }
    var name: String
    var addr: String
    var rssi: Int
    var owner: Bool
}

struct SurahInfo: Codable, Sendable, Identifiable, Hashable {
    var id: Int { number }
    var number: Int
    var nameSimple: String
    var nameArabic: String
    var translatedName: String
    var versesCount: Int
}

struct SurahVerse: Codable, Sendable, Identifiable, Hashable {
    var id: String { verseKey }
    var number: Int
    var verseKey: String
    var arabic: String
    var translation: String
}

struct QuranReciterOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let qcomId: Int?
    let mp3Prefix: String
    let fallbackPrefix: String?
    let fallbackPadZero: Bool

    func mp3URL(surah: Int) -> String {
        String(format: "%@%03d.mp3", mp3Prefix, surah)
    }

    func mp3URLs(surah: Int) -> [String] {
        var list = [mp3URL(surah: surah)]
        if let fb = fallbackPrefix {
            let u = fallbackPadZero
                ? String(format: "%@%03d.mp3", fb, surah)
                : "\(fb)\(surah).mp3"
            if !list.contains(u) { list.append(u) }
        }
        return list
    }

    static let all: [QuranReciterOption] = [
        .init(
            id: "alafasy",
            name: "Mishary Alafasy",
            qcomId: 7,
            mp3Prefix: "https://server8.mp3quran.net/afs/",
            fallbackPrefix: "https://download.quranicaudio.com/qdc/mishari_al_afasy/murattal/",
            fallbackPadZero: false
        ),
        .init(
            id: "dosari",
            name: "Yasser Al-Dosari",
            qcomId: 97,
            mp3Prefix: "https://server11.mp3quran.net/yasser/",
            fallbackPrefix: nil,
            fallbackPadZero: true
        ),
        .init(
            id: "maher",
            name: "Maher Al-Muaiqly",
            qcomId: nil,
            mp3Prefix: "https://server12.mp3quran.net/maher/",
            fallbackPrefix: nil,
            fallbackPadZero: true
        ),
        .init(
            id: "basit",
            name: "Abdul Basit",
            qcomId: 2,
            mp3Prefix: "https://server7.mp3quran.net/basit/",
            fallbackPrefix: nil,
            fallbackPadZero: true
        ),
        .init(
            id: "sudais",
            name: "Al-Sudais",
            qcomId: 3,
            mp3Prefix: "https://server11.mp3quran.net/sds/",
            fallbackPrefix: nil,
            fallbackPadZero: true
        )
    ]
}

enum DarkroomPreset: String, CaseIterable, Identifiable, Sendable {
    case pixelHdr = "Pixel HDR+"
    case gold94 = "Gold '94"
    case ccd2002 = "2002 CCD"
    case polaroid = "Polaroid"
    case mono = "Leica Mono"
    case cyber = "Cyber Neon"
    case nvg = "NVG P43"
    case thermal = "Thermal"

    var id: String { rawValue }
}

struct DarkroomAdjustments: Equatable, Sendable {
    var preset: DarkroomPreset = .pixelHdr
    var exposure: Double = 0.0     // -2.0 ... 2.0
    var contrast: Double = 1.06    // 0.6 ... 1.6
    var saturation: Double = 1.08  // 0.0 ... 2.0
    var warmth: Double = 0.0       // -1.0 ... 1.0
    var vignette: Double = 0.25    // 0.0 ... 1.5
}
