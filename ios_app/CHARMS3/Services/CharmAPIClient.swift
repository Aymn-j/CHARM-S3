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
    private let uploadSession: URLSession
    private var baseURLString: String
    private var apiToken: String = UserDefaults.standard.string(forKey: "charm_puck_api_token") ?? ""

    init(baseURL: String = "http://192.168.4.1") {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 25
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)

        let upCfg = URLSessionConfiguration.default
        upCfg.timeoutIntervalForRequest = 60
        upCfg.timeoutIntervalForResource = 120
        upCfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        upCfg.waitsForConnectivity = false
        self.uploadSession = URLSession(configuration: upCfg)

        self.baseURLString = Self.normalizeBase(baseURL)
    }

    private func buildURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard var comps = URLComponents(string: baseURLString + path) else { return nil }
        if !queryItems.isEmpty {
            var existing = comps.queryItems ?? []
            existing.append(contentsOf: queryItems)
            comps.queryItems = existing
        }
        return comps.url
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
        buildURL(path: "/api/photo", queryItems: [URLQueryItem(name: "name", value: name)])
    }

    func lectureFileURL(name: String) -> URL? {
        buildURL(path: "/api/lectures/file", queryItems: [URLQueryItem(name: "name", value: name)])
    }

    private func requestData(
        path: String,
        queryItems: [URLQueryItem] = [],
        method: String = "GET",
        jsonData: Data? = nil,
        timeout: TimeInterval = 10
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = buildURL(path: path, queryItems: queryItems) else { throw CharmAPIError.invalidURL }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if !apiToken.isEmpty {
            req.setValue(apiToken, forHTTPHeaderField: "X-Charm-Token")
        }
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

    func capturePhoto(saveToFlash: Bool = true, quick: Bool = false) async throws -> (Data, String?) {
        var items: [URLQueryItem] = []
        if saveToFlash { items.append(URLQueryItem(name: "save", value: "1")) }
        if quick { items.append(URLQueryItem(name: "mode", value: "quick")) }
        let (data, http) = try await requestData(path: "/api/capture", queryItems: items, timeout: quick ? 4 : 14)
        let saved = http.value(forHTTPHeaderField: "X-Saved-File")
        return (data, saved)
    }

    func fetchDiag() async throws -> [String: Any] {
        let (data, _) = try await requestData(path: "/api/diag", timeout: 4)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func refreshAuthTokenIfNeeded() async {
        guard let (data, _) = try? await requestData(path: "/api/auth/session", timeout: 3),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = obj["token"] as? String, !tok.isEmpty else { return }
        if tok != apiToken {
            apiToken = tok
            UserDefaults.standard.set(tok, forKey: "charm_puck_api_token")
        }
    }

    func updateApConfig(apSsid: String, apPass: String) async throws -> [String: Any] {
        let (data, _) = try await requestData(
            path: "/api/wifi/ap-config",
            method: "POST",
            jsonData: encodeDict(["ap_ssid": apSsid, "ap_pass": apPass]),
            timeout: 8
        )
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["ok": true]
    }

    func updateMqttConfig(enabled: Bool, host: String, port: Int, user: String, pass: String) async throws -> [String: Any] {
        let (data, _) = try await requestData(
            path: "/api/mqtt/config",
            method: "POST",
            jsonData: encodeDict([
                "enabled": enabled,
                "host": host,
                "port": port,
                "user": user,
                "pass": pass
            ]),
            timeout: 8
        )
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["ok": true]
    }

    func pushOtaFirmware(binData: Data, sha256Hex: String) async throws -> [String: Any] {
        guard let url = buildURL(path: "/api/ota") else { throw CharmAPIError.invalidURL }
        var req = URLRequest(url: url, timeoutInterval: 115)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(sha256Hex, forHTTPHeaderField: "X-Firmware-SHA256")
        if !apiToken.isEmpty {
            req.setValue(apiToken, forHTTPHeaderField: "X-Charm-Token")
        }
        let (data, response) = try await uploadSession.upload(for: req, from: binData)
        guard let http = response as? HTTPURLResponse else { throw CharmAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw CharmAPIError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["ok": true]
    }

    func fetchGallery() async throws -> [GalleryPhoto] {
        let (data, _) = try await requestData(path: "/api/gallery", timeout: 6)
        return try decodeJSON([GalleryPhoto].self, data: data)
    }

    func downloadPhoto(name: String) async throws -> Data {
        let (data, _) = try await requestData(path: "/api/photo", queryItems: [URLQueryItem(name: "name", value: name)], timeout: 14)
        return data
    }

    func deletePhoto(name: String) async throws {
        _ = try await requestData(path: "/api/photo", queryItems: [URLQueryItem(name: "name", value: name)], method: "DELETE")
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
        showBoxes: Bool,
        mode: String? = nil
    ) async throws -> CharmStatus {
        var payload: [String: Any] = [
            "enabled": enabled,
            "armed": enabled,
            "sensitivity": sensitivity,
            "zone": zone,
            "cooldown_s": cooldownS,
            "chime": chime,
            "show_boxes": showBoxes
        ]
        if let mode, !mode.isEmpty {
            payload["mode"] = mode
        }
        let body = try encodeDict(payload)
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

    @discardableResult
    func stopLecture() async throws -> LectureRecord? {
        let (data, _) = try await requestData(path: "/api/lecture/stop", method: "POST")
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let item = json["item"] as? [String: Any],
           let id = item["id"] as? String, !id.isEmpty {
            return LectureRecord(
                id: id,
                title: (item["title"] as? String) ?? id,
                durationS: (item["duration_s"] as? NSNumber)?.doubleValue ?? 0.0,
                sampleRate: (item["sample_rate"] as? Int) ?? 16000,
                bytes: (item["bytes"] as? Int) ?? 0
            )
        }
        return nil
    }

    func deleteLecture(name: String) async throws {
        _ = try await requestData(path: "/api/lectures/delete", queryItems: [URLQueryItem(name: "name", value: name)], method: "DELETE")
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
        let (data, _) = try await requestData(path: "/api/lectures/file", queryItems: [URLQueryItem(name: "name", value: name)], timeout: 25)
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
        guard let url = buildURL(path: "/api/music/upload", queryItems: [URLQueryItem(name: "name", value: safe)]) else {
            throw CharmAPIError.invalidURL
        }
        var req = URLRequest(url: url, timeoutInterval: 110)
        req.httpMethod = "POST"
        req.setValue("audio/mpeg", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await uploadSession.upload(for: req, from: mp3Data)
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
        let (data, _) = try await requestData(path: "/api/music/delete", queryItems: [URLQueryItem(name: "name", value: id)], method: "DELETE")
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

    func fetchGuestMessages() async throws -> [[String: Any]] {
        let (data, _) = try await requestData(path: "/api/guest/messages", timeout: 5)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let arr = obj["messages"] as? [[String: Any]] {
            return arr
        }
        return []
    }

    func clearGuestMessages() async throws {
        _ = try await requestData(path: "/api/guest/clear", method: "POST", timeout: 5)
    }

    func updatePortalConfig(captivePortal: Bool, ownerPin: String?, clearTrusted: Bool = false) async throws -> [String: Any] {
        var body: [String: Any] = ["captive_portal": captivePortal]
        if let pin = ownerPin, pin.count >= 4 {
            body["owner_pin"] = pin
        }
        if clearTrusted {
            body["clear_trusted"] = true
        }
        let (data, _) = try await requestData(
            path: "/api/portal/config",
            method: "POST",
            jsonData: encodeDict(body),
            timeout: 6
        )
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["ok": true]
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
