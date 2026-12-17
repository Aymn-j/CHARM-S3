import Foundation

enum CharmAPIError: LocalizedError, Sendable {
    case invalidURL
    case invalidResponse
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid camera address."
        case .invalidResponse:
            return "No response from CHARM-S3 camera."
        case let .httpStatus(code, body):
            let clean = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "Camera returned HTTP \(code)" : clean
        }
    }
}

struct CameraPatch: Encodable, Sendable {
    var ir: Int?
    var exp: Int?
    var hmirror: Int?
    var vflip: Int?
}

actor CharmAPIClient {
    private let session: URLSession
    private var baseURLString: String

    init(baseURL: String = "http://192.168.4.1") {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 25
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
        self.baseURLString = Self.normalizeBase(baseURL)
    }

    static func normalizeBase(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = "http://192.168.4.1" }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func setBaseURL(_ raw: String) {
        baseURLString = Self.normalizeBase(raw)
    }

    func currentBaseURL() -> String {
        baseURLString
    }

    func streamURL() -> URL? {
        guard var comps = URLComponents(string: baseURLString) else { return nil }
        // Standalone ESP32 streams MJPEG on dedicated Port 81; Laptop Studio streams on /api/stream
        if comps.port == nil || comps.port == 80 {
            comps.port = 81
            comps.path = "/stream"
        } else {
            comps.path = "/api/stream"
        }
        return comps.url
    }

    func photoURL(name: String) -> URL? {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        return URL(string: "\(baseURLString)/api/photo?name=\(enc)")
    }

    func lectureFileURL(name: String) -> URL? {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        return URL(string: "\(baseURLString)/api/lectures/file?name=\(enc)")
    }

    private func requestData(
        path: String,
        method: String = "GET",
        jsonData: Data? = nil,
        timeout: TimeInterval = 10
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: baseURLString + path) else { throw CharmAPIError.invalidURL }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let jsonData {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = jsonData
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CharmAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw CharmAPIError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return (data, http)
    }

    private func encodeDict(_ dict: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: dict)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        let dec = JSONDecoder()
        return try dec.decode(T.self, from: data)
    }

    func fetchStatus() async throws -> CharmStatus {
        let (data, _) = try await requestData(path: "/api/status", timeout: 4)
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func capturePhoto(saveToFlash: Bool = true) async throws -> (Data, String?) {
        let path = saveToFlash ? "/api/capture?save=1" : "/api/capture"
        let (data, http) = try await requestData(path: path, timeout: 14)
        let saved = http.value(forHTTPHeaderField: "X-Saved-File")
        return (data, saved)
    }

    func fetchGallery() async throws -> [GalleryPhoto] {
        let (data, _) = try await requestData(path: "/api/gallery", timeout: 6)
        return try decodeJSON([GalleryPhoto].self, data: data)
    }

    func downloadPhoto(name: String) async throws -> Data {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let (data, _) = try await requestData(path: "/api/photo?name=\(enc)", timeout: 14)
        return data
    }

    func deletePhoto(name: String) async throws {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        _ = try await requestData(path: "/api/photo?name=\(enc)", method: "DELETE")
    }

    func sendHardwareCommand(_ cmd: String) async throws {
        _ = try await requestData(path: "/api/hardware/command", method: "POST", jsonData: encodeDict(["cmd": cmd]))
    }

    func updateCamera(_ patch: CameraPatch) async throws -> CharmStatus {
        let body = try JSONEncoder().encode(patch)
        let (data, _) = try await requestData(path: "/api/camera", method: "POST", jsonData: body)
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func updateSentry(
        enabled: Bool,
        sensitivity: String,
        zone: String,
        cooldownS: Int,
        chime: Bool,
        showBoxes: Bool
    ) async throws -> CharmStatus {
        let body = try encodeDict([
            "enabled": enabled,
            "armed": enabled,
            "sensitivity": sensitivity,
            "zone": zone,
            "cooldown_s": cooldownS,
            "chime": chime,
            "show_boxes": showBoxes
        ])
        let (data, _) = try await requestData(path: "/api/sentry", method: "POST", jsonData: body)
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func clearSentryLog() async throws -> CharmStatus {
        let (data, _) = try await requestData(path: "/api/sentry/clear", method: "POST")
        return try decodeJSON(CharmStatus.self, data: data)
    }

    // MARK: - Mic-Only Lectures
    func fetchLectures() async throws -> [LectureRecord] {
        let (data, _) = try await requestData(path: "/api/lectures", timeout: 6)
        return try decodeJSON(LecturesResponse.self, data: data).lectures
    }

    func startLecture(title: String) async throws {
        _ = try await requestData(path: "/api/lecture/start", method: "POST", jsonData: encodeDict(["title": title]))
    }

    func stopLecture() async throws {
        _ = try await requestData(path: "/api/lecture/stop", method: "POST")
    }

    func deleteLecture(name: String) async throws {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        _ = try await requestData(path: "/api/lectures/delete?name=\(enc)", method: "DELETE")
    }

    func playLectureOnESP(name: String, volume: Int) async throws -> CharmStatus {
        let (data, _) = try await requestData(
            path: "/api/lectures/play",
            method: "POST",
            jsonData: encodeDict(["name": name, "volume": volume])
        )
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func downloadLectureWAV(name: String) async throws -> Data {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let (data, _) = try await requestData(path: "/api/lectures/file?name=\(enc)", timeout: 25)
        return data
    }

    // MARK: - Offline ESP32 MP3 Library & Upload
    func fetchMusicLibrary() async throws -> [MusicTrackItem] {
        let (data, _) = try await requestData(path: "/api/music/library", timeout: 6)
        return try decodeJSON(MusicLibraryResp.self, data: data).tracks
    }

    func uploadMusicMP3(fileName: String, mp3Data: Data) async throws -> [MusicTrackItem] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let rawStem = (fileName as NSString).deletingPathExtension
        let chars: [Character] = rawStem.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("_") }
        let cleaned = String(chars.prefix(40))
        let safe = (cleaned.isEmpty ? "track_\(Int(Date().timeIntervalSince1970) % 10000)" : String(cleaned)) + ".mp3"
        let enc = safe.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? safe
        guard let url = URL(string: "\(baseURLString)/api/music/upload?name=\(enc)") else {
            throw CharmAPIError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("audio/mpeg", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: req, from: mp3Data)
        guard let http = response as? HTTPURLResponse else { throw CharmAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw CharmAPIError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct UploadResp: Decodable { let library: MusicLibraryResp }
        return try decodeJSON(UploadResp.self, data: data).library.tracks
    }

    func playOfflineTrack(id: String, volume: Int) async throws -> CharmStatus {
        let (data, _) = try await requestData(
            path: "/api/music/play",
            method: "POST",
            jsonData: encodeDict(["track_id": id, "volume": volume])
        )
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func deleteOfflineTrack(id: String) async throws -> [MusicTrackItem] {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        let (data, _) = try await requestData(path: "/api/music/delete?name=\(enc)", method: "DELETE")
        struct DelResp: Decodable { let library: MusicLibraryResp }
        return try decodeJSON(DelResp.self, data: data).library.tracks
    }

    // MARK: - Full 114-Surah Quran.com Catalog
    func fetchAllSurahs() async throws -> [SurahInfo] {
        guard let url = URL(string: "https://api.quran.com/api/v4/chapters?language=en") else {
            throw CharmAPIError.invalidURL
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CharmAPIError.invalidResponse
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["chapters"] as? [[String: Any]] else {
            return []
        }
        return arr.map { c in
            let tr = (c["translated_name"] as? [String: Any])?["name"] as? String ?? ""
            return SurahInfo(
                number: c["id"] as? Int ?? 1,
                nameSimple: c["name_simple"] as? String ?? "Surah",
                nameArabic: c["name_arabic"] as? String ?? "",
                translatedName: tr,
                versesCount: c["verses_count"] as? Int ?? 0
            )
        }
    }

    // MARK: - Radio & Speaker
    func fetchRadioPresets() async throws -> [RadioPreset] {
        let (data, _) = try await requestData(path: "/api/radio/presets", timeout: 6)
        return try decodeJSON([RadioPreset].self, data: data)
    }

    func playRadio(url: String, name: String, trackId: String = "", artist: String = "") async throws -> CharmStatus {
        let (data, _) = try await requestData(
            path: "/api/radio/play",
            method: "POST",
            jsonData: encodeDict(["url": url, "name": name, "track_id": trackId, "artist": artist]),
            timeout: 12
        )
        return (try? decodeJSON(CharmStatus.self, data: data)) ?? CharmStatus()
    }

    func stopRadio() async throws -> CharmStatus {
        let (data, _) = try await requestData(path: "/api/radio/stop", method: "POST")
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func setVolume(_ vol: Int) async throws -> CharmStatus {
        let (data, _) = try await requestData(path: "/api/speaker/volume", method: "POST", jsonData: encodeDict(["volume": vol]))
        return try decodeJSON(CharmStatus.self, data: data)
    }

    // MARK: - Wi-Fi & BLE 5.0
    func scanWifi() async throws -> [WifiNetwork] {
        let (data, _) = try await requestData(path: "/api/wifi/scan", timeout: 14)
        return try decodeJSON([WifiNetwork].self, data: data)
    }

    func joinWifi(ssid: String, pass: String) async throws -> WifiJoinResponse {
        let (data, _) = try await requestData(
            path: "/api/wifi/config",
            method: "POST",
            jsonData: encodeDict(["ssid": ssid, "pass": pass]),
            timeout: 16
        )
        return try decodeJSON(WifiJoinResponse.self, data: data)
    }

    func setBle(mode: Int, owner: String) async throws -> CharmStatus {
        let (data, _) = try await requestData(
            path: "/api/ble",
            method: "POST",
            jsonData: encodeDict(["mode": mode, "owner": owner])
        )
        return try decodeJSON(CharmStatus.self, data: data)
    }

    func scanBle() async throws -> [BleBeacon] {
        let (data, _) = try await requestData(path: "/api/ble/scan", timeout: 10)
        return try decodeJSON([BleBeacon].self, data: data)
    }

    // MARK: - Direct Quran.com v4 Public API (works whenever iPhone has cellular or Wi-Fi internet)
    func fetchSurahVerses(surah: Int) async throws -> [SurahVerse] {
        guard let url = URL(string: "https://api.quran.com/api/v4/verses/by_chapter/\(surah)?language=en&fields=text_uthmani&translations=20&per_page=300") else {
            throw CharmAPIError.invalidURL
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CharmAPIError.invalidResponse
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["verses"] as? [[String: Any]] else {
            return []
        }
        return arr.map { v in
            let num = v["verse_number"] as? Int ?? 0
            let key = v["verse_key"] as? String ?? "\(surah):\(num)"
            let ar = v["text_uthmani"] as? String ?? ""
            let trArr = v["translations"] as? [[String: Any]]
            let rawTr = (trArr?.first?["text"] as? String) ?? ""
            let cleanTr = rawTr.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return SurahVerse(number: num, verseKey: key, arabic: ar, translation: cleanTr)
        }
    }
}
