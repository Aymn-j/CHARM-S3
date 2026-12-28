import Foundation
import SwiftUI
import UIKit
import WatchConnectivity
import WatchKit

/// Dual-path Apple Watch controller:
/// - Primary: `WCSession` to iPhone CHARM-S3 Hub (instant commands + Metal live thumbnail + Apple Vision Sentry)
/// - Fallback: Direct HTTP to `http://192.168.4.1` when Watch connects straight to `CHARM-MAGPUCK` Wi-Fi without iPhone!
final class WatchSessionClient: NSObject, ObservableObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchSessionClient()

    struct FilmOption: Identifiable, Equatable {
        let id: String
        let label: String
    }

    static let filmOptions: [FilmOption] = [
        FilmOption(id: "pixel_hdr", label: "Pixel HDR+"),
        FilmOption(id: "gold94", label: "Gold '94"),
        FilmOption(id: "ccd2002", label: "2002 CCD"),
        FilmOption(id: "polaroid", label: "Polaroid 600"),
        FilmOption(id: "leica_mono", label: "Leica Mono"),
        FilmOption(id: "nvg_p43", label: "NVG P43"),
        FilmOption(id: "flir_thermal", label: "Thermal")
    ]

    @Published var isPhoneReachable: Bool = false
    @Published var isDirectWifi: Bool = false
    @Published var espConnected: Bool = false
    @Published var demoOn: Bool = false
    @Published var preset: String = "pixel_hdr"
    @Published var videoActive: Bool = false
    @Published var lectureRecording: Bool = false
    @Published var sentryArmed: Bool = false
    @Published var sentryDetections: Int = 0
    @Published var sentryLastReason: String = ""
    @Published var spkPlaying: Bool = false
    @Published var spkTitle: String = ""
    @Published var spkTarget: String = "esp"
    @Published var spkVolume: Int = 78
    @Published var irPwm: Int = 0
    @Published var chimeEnabled: Bool = true
    @Published var chipTempC: Double = 0.0
    @Published var photosCount: Int = 0
    @Published var quranStreak: Int = 0
    @Published var quranTodayPct: Int = 0
    @Published var nightVisionRed: Bool = false
    @Published var liveThumb: UIImage? = nil
    @Published var toastMessage: String = ""
    @Published var busyShutter: Bool = false

    var accentColor: Color {
        nightVisionRed ? Color(red: 1.0, green: 0.22, blue: 0.20) : Color(red: 0.376, green: 0.722, blue: 1.0)
    }

    private var directHost = "http://192.168.4.1"
    private var volumeDebounceWork: DispatchWorkItem?
    private var presetDebounceWork: DispatchWorkItem?
    private var toastClearWork: DispatchWorkItem?
    private var shutterTimeoutWork: DispatchWorkItem?
    private let thumbLock = NSLock()
    private var isFetchingThumb: Bool = false

    private override init() {
        super.init()
        if WCSession.isSupported() {
            let s = WCSession.default
            s.delegate = self
            s.activate()
        }
    }

    var connectionBadge: String {
        if espConnected { return isDirectWifi && !isPhoneReachable ? "Direct" : "Live" }
        if demoOn { return "Demo" }
        if isPhoneReachable { return "iPhone" }
        return "Offline"
    }

    var isLiveOrDemo: Bool {
        espConnected || demoOn
    }

    func showToast(_ text: String) {
        DispatchQueue.main.async {
            self.toastMessage = text
            self.toastClearWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                withAnimation(.easeOut(duration: 0.25)) {
                    self?.toastMessage = ""
                }
            }
            self.toastClearWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
        }
    }

    func refreshStatus() {
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "status"], hapticOnSuccess: nil)
        } else {
            Task { await pollDirectEspStatus() }
        }
    }

    func requestLiveThumb() {
        thumbLock.lock()
        if isFetchingThumb {
            thumbLock.unlock()
            return
        }
        isFetchingThumb = true
        thumbLock.unlock()

        if WCSession.isSupported() && WCSession.default.isReachable {
            WCSession.default.sendMessage(["cmd": "thumb_req"], replyHandler: { [weak self] reply in
                guard let self else { return }
                self.thumbLock.lock()
                self.isFetchingThumb = false
                self.thumbLock.unlock()
                self.applySnapshot(reply)
                if let d = reply["thumb"] as? Data, let img = UIImage(data: d) {
                    DispatchQueue.main.async {
                        self.liveThumb = img
                    }
                }
            }, errorHandler: { [weak self] _ in
                guard let self else { return }
                self.thumbLock.lock()
                self.isFetchingThumb = false
                self.thumbLock.unlock()
            })
        } else {
            Task { [weak self] in
                guard let self else { return }
                await self.pollDirectEspStatus()
                self.thumbLock.lock()
                self.isFetchingThumb = false
                self.thumbLock.unlock()
            }
        }
    }

    func triggerSnap() {
        Task { await triggerSnapAsync() }
    }

    func triggerSnapAsync() async {
        let alreadyBusy: Bool = await MainActor.run {
            if self.busyShutter { return true }
            self.busyShutter = true
            self.shutterTimeoutWork?.cancel()
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.busyShutter else { return }
                self.busyShutter = false
                WKInterfaceDevice.current().play(.failure)
                self.showToast("Capture timed out")
            }
            self.shutterTimeoutWork = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.5, execute: timeout)
            WKInterfaceDevice.current().play(.click)
            return false
        }
        guard !alreadyBusy else { return }

        if WCSession.isSupported() && WCSession.default.isReachable {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                WCSession.default.sendMessage(["cmd": "snap"], replyHandler: { [weak self] reply in
                    self?.applySnapshot(reply)
                    let ok = (reply["ok"] as? Bool) ?? true
                    DispatchQueue.main.async {
                        self?.shutterTimeoutWork?.cancel()
                        self?.busyShutter = false
                        WKInterfaceDevice.current().play(ok ? .success : .failure)
                        self?.showToast(ok ? "Saved Photo" : "Snap failed")
                        cont.resume()
                    }
                }, errorHandler: { [weak self] _ in
                    Task {
                        await self?.directSnap()
                        cont.resume()
                    }
                })
            }
        } else {
            await directSnap()
        }
    }

    func toggleVideo() {
        sendPhoneCommand(["cmd": "video_toggle"], hapticOnSuccess: .start)
    }

    func schedulePresetChange(_ key: String) {
        DispatchQueue.main.async { self.preset = key }
        presetDebounceWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.sendPhoneCommand(["cmd": "preset_set", "preset": key], hapticOnSuccess: nil)
        }
        presetDebounceWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: w)
    }

    func toggleSentry() {
        let next = !sentryArmed
        DispatchQueue.main.async { self.sentryArmed = next }
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "sentry_toggle", "enabled": next], hapticOnSuccess: next ? .start : .stop)
        } else {
            Task { await directPost("/api/sentry", body: ["enabled": next]) }
        }
    }

    func triggerAlarm() {
        Task { await triggerAlarmAsync() }
    }

    func triggerAlarmAsync() async {
        await MainActor.run {
            WKInterfaceDevice.current().play(.notification)
            self.showToast("Alert Sent")
        }
        if WCSession.isSupported() && WCSession.default.isReachable {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                WCSession.default.sendMessage(["cmd": "sentry_alarm"], replyHandler: { [weak self] reply in
                    self?.applySnapshot(reply)
                    DispatchQueue.main.async {
                        WKInterfaceDevice.current().play(.notification)
                        cont.resume()
                    }
                }, errorHandler: { [weak self] _ in
                    Task {
                        await self?.directPost("/api/hardware/command", body: ["cmd": "CHIME 1"])
                        cont.resume()
                    }
                })
            }
        } else {
            await directPost("/api/hardware/command", body: ["cmd": "CHIME 1"])
        }
    }

    func togglePlayPause() {
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "speaker_toggle"], hapticOnSuccess: .click)
        } else {
            Task {
                if spkPlaying {
                    await directPost("/api/radio/stop", body: [:])
                } else {
                    await directPost("/api/radio/play", body: [
                        "url": "https://stream.radiojar.com/8s5u5tpdtwzuv",
                        "name": "Makkah Live"
                    ])
                }
            }
        }
    }

    func skipTrack(delta: Int) {
        sendPhoneCommand(["cmd": "speaker_next", "delta": delta], hapticOnSuccess: .click)
    }

    func stopSpeaker() {
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "speaker_stop"], hapticOnSuccess: .stop)
        } else {
            Task { await directPost("/api/radio/stop", body: [:]) }
        }
    }

    func toggleOutputTarget() {
        let next = (spkTarget == "esp") ? "iphone" : "esp"
        DispatchQueue.main.async { self.spkTarget = next }
        sendPhoneCommand(["cmd": "speaker_output", "target": next], hapticOnSuccess: .click)
        showToast(next == "esp" ? "CHARM Speaker" : "iPhone Speaker")
    }

    func scheduleVolume(_ vol: Int) {
        let clamped = max(0, min(100, vol))
        DispatchQueue.main.async { self.spkVolume = clamped }
        volumeDebounceWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if WCSession.isSupported() && WCSession.default.isReachable {
                self.sendPhoneCommand(["cmd": "speaker_volume", "volume": clamped], hapticOnSuccess: nil)
            } else {
                Task { await self.directPost("/api/speaker/volume", body: ["volume": clamped]) }
            }
        }
        volumeDebounceWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: w)
    }

    func playQuickSurah(_ surah: Int) {
        sendPhoneCommand(["cmd": "quick_quran", "surah": surah], hapticOnSuccess: .start)
        showToast(surah == 18 ? "Al-Kahf" : (surah == 67 ? "Al-Mulk" : "Surah \(surah)"))
    }

    func playMakkahLive() {
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "quick_quran", "radio": "makkah"], hapticOnSuccess: .start)
        } else {
            Task {
                await directPost("/api/radio/play", body: [
                    "url": "https://stream.radiojar.com/8s5u5tpdtwzuv",
                    "name": "Makkah Live"
                ])
            }
        }
        showToast("Makkah Live")
    }

    func toggleVoiceNote() {
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "lecture_toggle"], hapticOnSuccess: lectureRecording ? .stop : .start)
        } else {
            Task {
                let path = lectureRecording ? "/api/lecture/stop" : "/api/lecture/start"
                await directPost(path, body: lectureRecording ? [:] : ["title": "Watch Note"])
            }
        }
    }

    func cycleIrLight() {
        let nextPwm: Int = irPwm == 0 ? 128 : (irPwm < 220 ? 255 : 0)
        DispatchQueue.main.async { self.irPwm = nextPwm }
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "ir_cycle", "pwm": nextPwm], hapticOnSuccess: .click)
        } else {
            Task { await directPost("/api/camera", body: ["ir": nextPwm]) }
        }
        let pct = Int((Double(nextPwm) / 255.0 * 100.0).rounded())
        showToast(nextPwm == 0 ? "IR Off" : "IR \(pct)%")
    }

    func toggleChime() {
        let next = !chimeEnabled
        DispatchQueue.main.async { self.chimeEnabled = next }
        if WCSession.isSupported() && WCSession.default.isReachable {
            sendPhoneCommand(["cmd": "chime_toggle", "enabled": next], hapticOnSuccess: .click)
        } else {
            Task { await directPost("/api/hardware/command", body: ["cmd": "CHIME \(next ? 1 : 0)"]) }
        }
        showToast(next ? "Click On" : "Muted")
    }

    // MARK: - Transport Helpers
    private func sendPhoneCommand(_ payload: [String: Any], hapticOnSuccess: WKHapticType?) {
        guard WCSession.isSupported(), WCSession.default.isReachable else {
            showToast("Open iPhone app")
            return
        }
        WCSession.default.sendMessage(payload, replyHandler: { [weak self] reply in
            self?.applySnapshot(reply)
            if let h = hapticOnSuccess {
                DispatchQueue.main.async { WKInterfaceDevice.current().play(h) }
            }
            if let m = reply["msg"] as? String, !m.isEmpty {
                self?.showToast(m)
            }
        }, errorHandler: { [weak self] _ in
            DispatchQueue.main.async {
                self?.isPhoneReachable = false
                WKInterfaceDevice.current().play(.failure)
            }
        })
    }

    private func pollDirectEspStatus() async {
        guard let url = URL(string: "\(directHost)/api/status") else { return }
        var req = URLRequest(url: url, timeoutInterval: 2.2)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let spk = json["speaker"] as? [String: Any]
                let sen = json["sentry"] as? [String: Any]
                let lec = json["lecture"] as? [String: Any]
                let tel = json["telemetry"] as? [String: Any]
                DispatchQueue.main.async {
                    self.isDirectWifi = true
                    self.espConnected = true
                    self.sentryArmed = (sen?["enabled"] as? Bool) ?? self.sentryArmed
                    self.sentryDetections = (sen?["detections"] as? Int) ?? self.sentryDetections
                    self.spkPlaying = (spk?["playing"] as? Bool) ?? false
                    self.spkTitle = (spk?["title"] as? String) ?? ""
                    self.spkVolume = (spk?["volume"] as? Int) ?? self.spkVolume
                    self.spkTarget = "esp"
                    self.lectureRecording = (lec?["recording"] as? Bool) ?? false
                    self.irPwm = (tel?["ir_pwm"] as? Int) ?? (json["ir_pwm"] as? Int) ?? self.irPwm
                    self.chimeEnabled = (tel?["chime"] as? Bool) ?? self.chimeEnabled
                    self.chipTempC = (tel?["chip_temp_c"] as? Double) ?? self.chipTempC
                }
                return
            }
        } catch {}
        DispatchQueue.main.async {
            self.isDirectWifi = false
            if !self.isPhoneReachable { self.espConnected = false }
        }
    }

    private func directSnap() async {
        guard let url = URL(string: "\(directHost)/api/capture?save=1") else {
            DispatchQueue.main.async {
                self.shutterTimeoutWork?.cancel()
                self.busyShutter = false
            }
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 8.0)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let ok = (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            let img = UIImage(data: data)
            DispatchQueue.main.async {
                self.shutterTimeoutWork?.cancel()
                self.busyShutter = false
                if let img { self.liveThumb = img }
                WKInterfaceDevice.current().play(ok ? .success : .failure)
                self.showToast(ok ? "Saved on CHARM" : "CHARM Offline")
            }
        } catch {
            DispatchQueue.main.async {
                self.shutterTimeoutWork?.cancel()
                self.busyShutter = false
                WKInterfaceDevice.current().play(.failure)
                self.showToast("Offline")
            }
        }
    }

    private func directPost(_ path: String, body: [String: Any]) async {
        guard let url = URL(string: "\(directHost)\(path)") else { return }
        var req = URLRequest(url: url, timeoutInterval: 3.5)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await URLSession.shared.data(for: req)
        await pollDirectEspStatus()
    }

    private func applySnapshot(_ dict: [String: Any]) {
        DispatchQueue.main.async {
            if let v = dict["connected"] as? Bool { self.espConnected = v }
            if let v = dict["demo"] as? Bool { self.demoOn = v }
            if let v = dict["preset"] as? String { self.preset = v }
            if let v = dict["video_active"] as? Bool { self.videoActive = v }
            if let v = dict["lecture_recording"] as? Bool { self.lectureRecording = v }
            if let v = dict["sentry_armed"] as? Bool { self.sentryArmed = v }
            if let v = dict["sentry_detections"] as? Int { self.sentryDetections = v }
            if let v = dict["sentry_last_reason"] as? String { self.sentryLastReason = v }
            if let v = dict["spk_playing"] as? Bool { self.spkPlaying = v }
            if let v = dict["spk_title"] as? String { self.spkTitle = v }
            if let v = dict["spk_target"] as? String { self.spkTarget = v }
            if let v = dict["spk_volume"] as? Int { self.spkVolume = v }
            if let v = dict["ir_pwm"] as? Int { self.irPwm = v }
            if let v = dict["chime"] as? Bool { self.chimeEnabled = v }
            if let v = dict["chip_temp_c"] as? Double { self.chipTempC = v }
            if let v = dict["photos_count"] as? Int { self.photosCount = v }
            if let v = dict["quran_streak"] as? Int { self.quranStreak = v }
            if let v = dict["quran_today_pct"] as? Int { self.quranTodayPct = v }
            if let h = dict["esp_host"] as? String, !h.isEmpty { self.directHost = h }
        }
    }

    // MARK: - WCSessionDelegate
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            self.isPhoneReachable = session.isReachable
        }
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty { applySnapshot(ctx) }
        refreshStatus()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.isPhoneReachable = session.isReachable
        }
        if session.isReachable { refreshStatus() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        applySnapshot(applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleIncomingPayload(message)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleIncomingPayload(userInfo)
    }

    private func handleIncomingPayload(_ payload: [String: Any]) {
        applySnapshot(payload)
        if let alertType = payload["alert_type"] as? String {
            let title = (payload["title"] as? String) ?? "CHARM-S3 Alert"
            DispatchQueue.main.async {
                if alertType == "doorbell" {
                    WKInterfaceDevice.current().play(.notification)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                        WKInterfaceDevice.current().play(.directionUp)
                    }
                } else {
                    WKInterfaceDevice.current().play(.retry)
                }
                self.showToast(title)
            }
        }
    }
}
