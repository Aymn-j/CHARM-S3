import SwiftUI
import UIKit

/// Native iOS 26 Settings Sheet accessible from the header on every tab (§4.1.4 & §4.6).
/// Moves all technical stats into "Device Health", keeps controls clean and plain-English,
/// and provides Wi-Fi setup, wireless Puck Update, Home Assistant, and Report a Problem.
struct NativeSettingsView: View {
    @ObservedObject var store: CharmNativeStore
    var currentScreenName: String = "App"
    @Environment(\.dismiss) private var dismiss

    @State private var hostInput: String = ""
    @State private var homeWifiSsid: String = ""
    @State private var homeWifiPass: String = ""
    @State private var apSsidInput: String = ""
    @State private var apPassInput: String = ""
    @State private var mqttEnabled: Bool = false
    @State private var mqttHost: String = ""
    @State private var mqttPort: String = "1883"
    @State private var mqttUser: String = ""
    @State private var mqttPass: String = ""
    @State private var busyAction: String? = nil
    @State private var statusBanner: String? = nil
    @State private var showReportSheet: Bool = false
    @State private var showHealthDetails: Bool = false
    @State private var diagSnapshot: [String: Any] = [:]

    var body: some View {
        NavigationStack {
            List {
                if let banner = statusBanner, !banner.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(Color(red: 0.376, green: 0.722, blue: 1.0))
                            Text(banner)
                                .font(.subheadline)
                            Spacer()
                            Button { statusBanner = nil } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // Connection & Camera Behavior
                Section("Camera & Puck") {
                    HStack {
                        Label("Status", systemImage: store.connected ? "wifi" : "wifi.slash")
                            .foregroundStyle(store.connected ? .green : .secondary)
                        Spacer()
                        Text(store.connected ? (store.wifiSta ? "Home Wi-Fi" : "Direct Wi-Fi") : (store.demoOn ? "Demo Mode" : "Offline"))
                            .foregroundStyle(.secondary)
                    }

                    Toggle(isOn: Binding(
                        get: { store.highResCapture },
                        set: { store.setHighResCapture($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("High-Detail Photos")
                            Text(store.highResCapture ? "Captures full resolution (takes ~1 second)" : "Instant Quick Shot with zero shutter lag")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("Mount Rotation", selection: Binding(
                        get: { store.cameraRotation },
                        set: { store.setCameraRotation($0) }
                    )) {
                        Text("0°").tag(0)
                        Text("90°").tag(90)
                        Text("180°").tag(180)
                        Text("270°").tag(270)
                    }

                    Toggle("Shutter Chime", isOn: Binding(
                        get: { store.chimeOn },
                        set: { store.setChimeEnabled($0) }
                    ))

                    Toggle(isOn: Binding(
                        get: { store.intercomButtonMode },
                        set: { store.setIntercomButtonMode($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Button Rings Doorbell")
                            Text(store.intercomButtonMode ? "Pressing puck button rings your iPhone & Watch" : "Pressing puck button takes a photo")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle("Demo Mode (No Hardware)", isOn: Binding(
                        get: { store.demoOn },
                        set: { store.setDemoMode($0) }
                    ))
                }

                // Wi-Fi & Wireless Updates (Phase H)
                Section("Wi-Fi & Updates") {
                    HStack {
                        TextField("Puck address (192.168.4.1 or charm.local)", text: $hostInput)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Connect") {
                            CharmHaptics.shared.medium()
                            store.setEspHost(hostInput)
                            statusBanner = "Connecting to \(hostInput)…"
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.376, green: 0.722, blue: 1.0))
                    }

                    NavigationLink("Home Wi-Fi & Hotspot") {
                        wifiSetupPage
                    }

                    NavigationLink("Home Assistant") {
                        homeAssistantPage
                    }

                    Button {
                        runWirelessPuckUpdate()
                    } label: {
                        HStack {
                            Label("Update Puck Wirelessly", systemImage: "arrow.down.circle.fill")
                            Spacer()
                            if busyAction == "ota" {
                                ProgressView()
                            } else {
                                Text(store.firmwareVersion.isEmpty ? "Ready" : store.firmwareVersion)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!store.connected || busyAction != nil)
                }

                // Storage
                Section("Storage") {
                    HStack {
                        Label("Photos & Videos", systemImage: "photo.on.rectangle")
                        Spacer()
                        Text(String(format: "%.1f MB", store.capturesUsedMb))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Music Library", systemImage: "music.note")
                        Spacer()
                        Text(String(format: "%.1f MB", store.musicUsedMb))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Voice Notes", systemImage: "waveform")
                        Spacer()
                        Text(String(format: "%.1f MB", store.lecturesUsedMb))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("Puck Storage", systemImage: "sdcard")
                        Spacer()
                        Text(store.storageMode == "microsd" ? "MicroSD Card" : "Saved on iPhone")
                            .foregroundStyle(.secondary)
                    }
                }

                // Device Health (All technical telemetry lives cleanly here!)
                Section("Device Health") {
                    DisclosureGroup("System Diagnostics", isExpanded: $showHealthDetails) {
                        healthRow("Live Speed", value: String(format: "%.1f fps", store.measuredFps))
                        healthRow("Wi-Fi Signal", value: store.rssi != 0 ? "\(store.rssi) dBm" : "Direct AP")
                        healthRow("Puck Temperature", value: store.chipTempC > 1 ? String(format: "%.1f °C", store.chipTempC) : "—")
                        healthRow("Firmware", value: store.firmwareVersion.isEmpty ? "—" : store.firmwareVersion)
                        if let u = diagSnapshot["uptime_s"] as? Int {
                            healthRow("Uptime", value: formatUptime(u))
                        }
                        if let r = diagSnapshot["last_reset"] as? String {
                            healthRow("Last Startup", value: r)
                        }
                        if let kb = diagSnapshot["int_free_kb"] as? Int {
                            healthRow("Free Memory", value: "\(kb) KB")
                        }
                        if let capMs = diagSnapshot["last_capture_ms"] as? Int, capMs > 0 {
                            healthRow("Last Capture", value: "\(capMs) ms")
                        }
                        Button("Refresh Diagnostics") {
                            Task { await loadDiag() }
                        }
                    }
                }

                // Support & Report a Problem (§4.6)
                Section("Support") {
                    Button {
                        CharmHaptics.shared.light()
                        showReportSheet = true
                    } label: {
                        Label("Report a Problem", systemImage: "exclamationmark.bubble.fill")
                    }

                    HStack {
                        Text("App Version")
                        Spacer()
                        Text(CharmDiagnostics.shared.appVersionString())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        CharmHaptics.shared.light()
                        dismiss()
                    }
                }
            }
            .onAppear {
                hostInput = store.espHost
                Task { await loadDiag() }
            }
            .sheet(isPresented: $showReportSheet) {
                ReportProblemSheet(currentScreen: currentScreenName, diagSnapshot: diagSnapshot)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var wifiSetupPage: some View {
        List {
            Section("Join Home Wi-Fi") {
                TextField("Home Wi-Fi Name (SSID)", text: $homeWifiSsid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Wi-Fi Password", text: $homeWifiPass)
                Button {
                    guard !homeWifiSsid.isEmpty else { return }
                    busyAction = "wifi"
                    Task {
                        let res = await CharmStudioRouter.shared.invokeNativeAPI(
                            path: "/api/wifi/config",
                            body: ["ssid": homeWifiSsid, "pass": homeWifiPass]
                        )
                        busyAction = nil
                        if (res["ok"] as? Bool) == true {
                            let ip = (res["ip"] as? String) ?? "charm.local"
                            statusBanner = "Joined Home Wi-Fi (\(ip))"
                        } else {
                            statusBanner = "Could not connect to \(homeWifiSsid). Check password."
                        }
                    }
                } label: {
                    HStack {
                        Text("Connect Puck to Home Wi-Fi")
                        Spacer()
                        if busyAction == "wifi" { ProgressView() }
                    }
                }
                .disabled(!store.connected || homeWifiSsid.isEmpty || busyAction != nil)
            }

            Section {
                TextField("Hotspot Name (default CHARM-MAGPUCK)", text: $apSsidInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Hotspot Password (min 8 chars)", text: $apPassInput)
                Button("Save Hotspot Credentials") {
                    guard apPassInput.isEmpty || apPassInput.count >= 8 else {
                        statusBanner = "Hotspot password must be at least 8 characters."
                        return
                    }
                    busyAction = "ap"
                    Task {
                        let res = await CharmStudioRouter.shared.invokeNativeAPI(
                            path: "/api/wifi/ap-config",
                            body: ["ap_ssid": apSsidInput, "ap_pass": apPassInput]
                        )
                        busyAction = nil
                        statusBanner = ((res["ok"] as? Bool) == true)
                            ? "Hotspot updated. Reconnect on next restart."
                            : "Could not save hotspot settings."
                    }
                }
                .disabled(!store.connected || (apSsidInput.isEmpty && apPassInput.isEmpty) || busyAction != nil)
            } header: {
                Text("Puck Direct Hotspot")
            } footer: {
                Text("Tip: Hold the puck button for 10 seconds while powering on to reset Wi-Fi settings to default.")
            }
        }
        .navigationTitle("Wi-Fi Setup")
    }

    private var homeAssistantPage: some View {
        List {
            Section {
                Toggle("Enable Home Assistant", isOn: $mqttEnabled)
                TextField("Broker IP (e.g. 192.168.1.50)", text: $mqttHost)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Port (1883)", text: $mqttPort)
                    .keyboardType(.numberPad)
                TextField("Username (optional)", text: $mqttUser)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password (optional)", text: $mqttPass)
                Button("Save Home Assistant Settings") {
                    busyAction = "mqtt"
                    Task {
                        let res = await CharmStudioRouter.shared.invokeNativeAPI(
                            path: "/api/mqtt/config",
                            body: [
                                "enabled": mqttEnabled,
                                "host": mqttHost,
                                "port": Int(mqttPort) ?? 1883,
                                "user": mqttUser,
                                "pass": mqttPass
                            ]
                        )
                        busyAction = nil
                        statusBanner = ((res["ok"] as? Bool) == true)
                            ? "Home Assistant settings saved."
                            : "Could not update Home Assistant settings."
                    }
                }
                .disabled(!store.connected || busyAction != nil)
            } footer: {
                Text("Connect the puck to Home Wi-Fi first. Once enabled, CHARM-S3 appears automatically in Home Assistant with Camera, Doorbell, Motion, Night Light, and Temperature.")
            }
        }
        .navigationTitle("Home Assistant")
    }

    private func healthRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func loadDiag() async {
        let res = await CharmStudioRouter.shared.invokeNativeAPI(method: "GET", path: "/api/diag", body: [:])
        diagSnapshot = res
    }

    private func runWirelessPuckUpdate() {
        busyAction = "ota"
        statusBanner = "Checking bundled puck firmware…"
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/ota/push", body: [:])
            busyAction = nil
            if (res["ok"] as? Bool) == true {
                CharmHaptics.shared.success()
                statusBanner = "Puck updated! Restarting wirelessly…"
            } else {
                CharmHaptics.shared.error()
                statusBanner = (res["detail"] as? String) ?? "Wireless update unavailable on this build."
            }
        }
    }

    private func formatUptime(_ secs: Int) -> String {
        let h = secs / 3600
        let m = (secs % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m \(secs % 60)s"
    }
}

// MARK: - Report a Problem Sheet (§4.6)
struct ReportProblemSheet: View {
    let currentScreen: String
    let diagSnapshot: [String: Any]
    @Environment(\.dismiss) private var dismiss

    @State private var noteText: String = ""
    @State private var reportURL: URL? = nil
    @State private var building: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("What happened?") {
                    TextField("Describe what felt off (e.g. voice cut out, photo looked dark…)", text: $noteText, axis: .vertical)
                        .lineLimit(4...8)
                }

                Section {
                    if let url = reportURL {
                        ShareLink(item: url) {
                            Label("Share Diagnostic File", systemImage: "square.and.arrow.up")
                                .font(.headline)
                        }
                    } else {
                        Button {
                            buildReport()
                        } label: {
                            HStack {
                                Label("Prepare Diagnostic File", systemImage: "doc.zipper")
                                Spacer()
                                if building { ProgressView() }
                            }
                        }
                        .disabled(building)
                    }
                } footer: {
                    Text("Includes your note, app version, puck health stats, and recent activity logs in one small shareable file.")
                }
            }
            .navigationTitle("Report a Problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func buildReport() {
        building = true
        let note = noteText
        let screen = currentScreen
        let diag = diagSnapshot
        Task.detached(priority: .userInitiated) {
            let url = CharmDiagnostics.shared.buildProblemReportZip(
                userNote: note,
                currentScreen: screen,
                puckDiag: diag
            )
            await MainActor.run {
                self.reportURL = url
                self.building = false
                if url != nil { CharmHaptics.shared.success() }
            }
        }
    }
}
