import SwiftUI
import UIKit

/// Native iOS 26 Settings Sheet accessible from the header on every tab.
/// Clean consumer naming ("CHARM"), Outdoor Guard Mode, Bluetooth Remote & Auto-Disarm,
/// Wi-Fi Guest Welcome Portal, Wireless Updates, Device Health, and Report a Problem.
struct NativeSettingsView: View {
    @ObservedObject var store: CharmNativeStore
    var currentScreenName: String = "App"
    @Environment(\.dismiss) private var dismiss

    @State private var hostInput: String = ""
    @State private var homeWifiSsid: String = ""
    @State private var homeWifiPass: String = ""
    @State private var apSsidInput: String = ""
    @State private var apPassInput: String = ""
    @State private var ownerPinInput: String = ""
    @State private var mqttEnabled: Bool = false
    @State private var mqttHost: String = ""
    @State private var mqttPort: String = "1883"
    @State private var mqttUser: String = ""
    @State private var mqttPass: String = ""
    @State private var bleOwnerInput: String = ""
    @State private var scannedBle: [NativeBleDevice] = []
    @State private var scanningBle: Bool = false
    @State private var busyAction: String? = nil
    @State private var statusBanner: String? = nil
    @State private var showReportSheet: Bool = false
    @State private var showGuestInbox: Bool = false
    @State private var showHealthDetails: Bool = false
    @State private var diagSnapshot: [String: Any] = [:]

    @ViewBuilder
    private var statusBannerSection: some View {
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
    }

    var body: some View {
        NavigationStack {
            List {
                statusBannerSection

                // CHARM Device & Camera Behavior
                Section("CHARM Device") {
                    HStack {
                        Label("Status", systemImage: store.connected ? "wifi" : "wifi.slash")
                            .foregroundStyle(store.connected ? .green : .secondary)
                        Spacer()
                        Text(store.connected ? (store.wifiSta ? "Home Wi-Fi" : "Direct Wi-Fi") : (store.demoOn ? "Demo Mode" : "Offline"))
                            .foregroundStyle(.secondary)
                    }

                    Toggle(isOn: Binding(
                        get: { store.outdoorGuardMode },
                        set: { store.setOutdoorGuardMode($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Outdoor Guard Mode")
                            Text(store.outdoorGuardMode
                                 ? "Music stays indoors on iPhone & Bluetooth speakers; doorbell chimes indoors"
                                 : "Allow music & sounds on CHARM's built-in speaker")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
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
                            Text(store.intercomButtonMode ? "Single press rings your iPhone & Watch" : "Single press snaps photo · Double-tap rings doorbell")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle("Demo Mode (No Hardware)", isOn: Binding(
                        get: { store.demoOn },
                        set: { store.setDemoMode($0) }
                    ))
                }

                // Guest Welcome Portal & Bluetooth Smart Features
                Section("Visitors & Bluetooth") {
                    Button {
                        CharmHaptics.shared.light()
                        showGuestInbox = true
                    } label: {
                        HStack {
                            Label("Guest Messages", systemImage: "bubble.left.and.bubble.right.fill")
                            Spacer()
                            if store.unreadGuestCount > 0 {
                                Text("\(store.unreadGuestCount) new")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange, in: Capsule())
                            } else {
                                Text("\(store.guestMessages.count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink("Wi-Fi Guest Welcome Portal") {
                        guestPortalPage
                    }

                    NavigationLink("Bluetooth & Proximity") {
                        bluetoothPage
                    }

                    Button {
                        store.pingCharmLocator()
                    } label: {
                        Label("Find CHARM (Play Chime)", systemImage: "bell.badge.waveform.fill")
                    }
                    .disabled(!store.connected)
                }

                // Wi-Fi & Wireless Updates
                Section("Wi-Fi & Updates") {
                    HStack {
                        TextField("CHARM address (192.168.4.1 or charm.local)", text: $hostInput)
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
                            Label("Update CHARM Wirelessly", systemImage: "arrow.down.circle.fill")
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
                        Label("CHARM Storage", systemImage: "sdcard")
                        Spacer()
                        Text(store.storageMode == "microsd" ? "MicroSD Card" : "Saved on iPhone")
                            .foregroundStyle(.secondary)
                    }
                }

                // Device Health
                Section("Device Health") {
                    NavigationLink {
                        NativePerformanceHealthView(store: store)
                    } label: {
                        HStack {
                            Label("Performance & Data Health", systemImage: "gauge.with.dots.needle.67percent")
                            Spacer()
                            Text("Live")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.18), in: Capsule())
                        }
                    }

                    DisclosureGroup("System Diagnostics", isExpanded: $showHealthDetails) {
                        healthRow("Live Speed", value: String(format: "%.1f fps", store.measuredFps))
                        healthRow("Wi-Fi Signal", value: store.rssi != 0 ? "\(store.rssi) dBm" : "Direct AP")
                        healthRow("Device Temperature", value: store.chipTempC > 1 ? String(format: "%.1f °C", store.chipTempC) : "—")
                        healthRow("Software", value: store.firmwareVersion.isEmpty ? "—" : store.firmwareVersion)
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

                // Support & Report a Problem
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
                bleOwnerInput = store.bleOwner
                Task { await loadDiag() }
            }
            .sheet(isPresented: $showReportSheet) {
                ReportProblemSheet(currentScreen: currentScreenName, diagSnapshot: diagSnapshot)
            }
            .sheet(isPresented: $showGuestInbox) {
                NativeGuestInboxView(store: store)
            }
        }
        .charmToastOverlay(store.toastMessage)
        .preferredColorScheme(.dark)
    }

    // MARK: - Wi-Fi Guest Welcome Portal Page
    private var guestPortalPage: some View {
        List {
            statusBannerSection
            Section {
                Toggle("Automatic Wi-Fi Welcome Popup", isOn: Binding(
                    get: { store.captivePortalOn },
                    set: { next in
                        Task {
                            _ = await store.updatePortalConfig(enabled: next, ownerPin: ownerPinInput)
                        }
                    }
                ))
                SecureField("Owner 4-Digit PIN (default 1234)", text: $ownerPinInput)
                    .keyboardType(.numberPad)
                Button("Save Portal Settings") {
                    busyAction = "portal"
                    Task {
                        let ok = await store.updatePortalConfig(enabled: store.captivePortalOn, ownerPin: ownerPinInput)
                        busyAction = nil
                        ownerPinInput = ""
                        statusBanner = ok ? "Guest Portal settings saved." : "Could not update Guest Portal."
                    }
                }
                .disabled(!store.connected || busyAction != nil)

                Button("Reset Remembered Owner Devices") {
                    busyAction = "portal_reset"
                    Task {
                        let ok = await store.updatePortalConfig(enabled: store.captivePortalOn, ownerPin: "", clearTrusted: true)
                        busyAction = nil
                        statusBanner = ok ? "Cleared remembered devices. Next Wi-Fi join will show the Guest Portal." : "Could not reset remembered devices."
                    }
                }
                .disabled(!store.connected || busyAction != nil)
            } footer: {
                Text("Your iPhone automatically skips the pop-up once remembered as an Owner device, while guests joining CHARM's Wi-Fi automatically see the Welcome screen to ring your doorbell or leave a message.")
            }
        }
        .navigationTitle("Guest Portal")
    }

    // MARK: - Bluetooth & Proximity Page
    private var bluetoothPage: some View {
        List {
            statusBannerSection
            Section {
                Picker("Bluetooth Mode", selection: Binding(
                    get: { store.bleMode },
                    set: { next in
                        Task { await store.updateBleSettings(mode: next, owner: bleOwnerInput) }
                    }
                )) {
                    Text("Off (Best Battery)").tag(0)
                    Text("Camera Shutter Remote").tag(1)
                    Text("Walk-Up Auto-Disarm").tag(2)
                }
                .pickerStyle(.inline)
            } header: {
                Text("CHARM Built-In Bluetooth")
            } footer: {
                if store.bleMode == 1 {
                    Text("Open iPhone Settings → Bluetooth and pair with CHARM. Pressing CHARM's button will snap photos on your iPhone's own camera from across the room!")
                } else if store.bleMode == 2 {
                    Text("CHARM senses your iPhone, Apple Watch, or tracker when you walk up to the door and automatically pauses Sentry so you don't get alerts for yourself.")
                } else {
                    Text("For Bluetooth music speakers like your JBL Go 3, connect them to your iPhone and tap the AirPlay / Speaker button in the Audio tab.")
                }
            }

            if store.bleMode == 2 {
                Section("Walk-Up Owner Device") {
                    TextField("Device Name or Address (e.g. Ayman's iPhone)", text: $bleOwnerInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save Owner Device") {
                        Task {
                            await store.updateBleSettings(mode: 2, owner: bleOwnerInput)
                            statusBanner = "Saved walk-up recognition device."
                        }
                    }
                    .disabled(!store.connected)

                    Button {
                        scanningBle = true
                        Task {
                            let found = await store.scanBleDevices()
                            scannedBle = found
                            scanningBle = false
                        }
                    } label: {
                        HStack {
                            Label("Scan Nearby Bluetooth Devices", systemImage: "dot.radiowaves.left.and.right")
                            Spacer()
                            if scanningBle { ProgressView() }
                        }
                    }
                    .disabled(!store.connected || scanningBle)

                    ForEach(scannedBle) { dev in
                        Button {
                            bleOwnerInput = dev.name
                            Task {
                                await store.updateBleSettings(mode: 2, owner: dev.name)
                                statusBanner = "CHARM will now recognize \(dev.name) at the door."
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dev.name)
                                        .foregroundStyle(.white)
                                    Text(dev.addr)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(dev.rssi) dBm")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Bluetooth")
    }

    private var wifiSetupPage: some View {
        List {
            statusBannerSection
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
                        Text("Connect CHARM to Home Wi-Fi")
                        Spacer()
                        if busyAction == "wifi" { ProgressView() }
                    }
                }
                .disabled(!store.connected || homeWifiSsid.isEmpty || busyAction != nil)
            }

            Section {
                TextField("Hotspot Name (default CHARM)", text: $apSsidInput)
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
                Text("CHARM Direct Wi-Fi")
            } footer: {
                Text("Tip: Hold CHARM's button for 10 seconds while powering on to reset Wi-Fi settings to default.")
            }
        }
        .navigationTitle("Wi-Fi Setup")
    }

    private var homeAssistantPage: some View {
        List {
            statusBannerSection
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
                Text("Connect CHARM to Home Wi-Fi first. Once enabled, CHARM appears automatically in Home Assistant with Camera, Doorbell, Motion, Night Light, and Temperature.")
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
        statusBanner = "Checking bundled CHARM software…"
        Task {
            let res = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/ota/push", body: [:])
            busyAction = nil
            if (res["ok"] as? Bool) == true {
                CharmHaptics.shared.success()
                statusBanner = "CHARM updated! Restarting wirelessly…"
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

// MARK: - Report a Problem Sheet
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
                    Text("Includes your note, app version, CHARM health stats, and recent activity logs in one small shareable file.")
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
        let iosVer = UIDevice.current.systemVersion
        let devModel = UIDevice.current.model
        Task.detached(priority: .userInitiated) {
            let url = CharmDiagnostics.shared.buildProblemReportZip(
                userNote: note,
                currentScreen: screen,
                puckDiag: diag,
                iosVersion: iosVer,
                deviceModel: devModel
            )
            await MainActor.run {
                self.reportURL = url
                self.building = false
                if url != nil { CharmHaptics.shared.success() }
            }
        }
    }
}

// MARK: - Live Performance & Data Integrity Health Monitor
struct NativePerformanceHealthView: View {
    @ObservedObject var store: CharmNativeStore

    @State private var perf: CharmPerfSnapshot = CharmDiagnostics.shared.perfSnapshot(currentFps: 0)
    @State private var auditItems: [CharmIntegrityItem] = []
    @State private var auditing: Bool = false
    @State private var lastCheckedAt: Date? = nil

    private var allHealthy: Bool {
        !auditItems.isEmpty && auditItems.allSatisfy { $0.healthy }
    }

    private var streamHealthy: Bool {
        perf.mjpegDroppedCorrupt == 0 && (perf.avgRenderMs < 18.0)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: (streamHealthy && (auditItems.isEmpty || allHealthy)) ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle((streamHealthy && (auditItems.isEmpty || allHealthy)) ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((streamHealthy && (auditItems.isEmpty || allHealthy)) ? "Smooth & Healthy" : "Attention Needed")
                            .font(.headline)
                        Text(perf.mjpegDroppedCorrupt == 0
                             ? "Live video pipeline is smooth with zero corrupted frames."
                             : "Blocked \(perf.mjpegDroppedCorrupt) damaged camera frame(s) automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Live Smoothness Monitor") {
                metricRow("Camera Speed", value: store.connected || store.demoOn ? String(format: "%.1f fps", perf.liveFps) : "Idle")
                metricRow("Average Render Time", value: perf.avgRenderMs > 0 ? String(format: "%.1f ms", perf.avgRenderMs) : "—")
                metricRow("Peak Render Time", value: perf.maxRenderMs > 0 ? String(format: "%.1f ms", perf.maxRenderMs) : "—")
                metricRow("Clean Video Frames", value: "\(perf.mjpegFramesOk)")
                metricRow("Corrupt Frames Blocked", value: "\(perf.mjpegDroppedCorrupt)", tint: perf.mjpegDroppedCorrupt == 0 ? .green : .orange)
                metricRow("Auto-Reconnects", value: "\(perf.mjpegReconnects)")
                metricRow("Instant Push Events", value: "\(perf.sseEventsReceived)")
                metricRow("App Memory Usage", value: String(format: "%.1f MB", perf.memoryFootprintMB))
            }

            Section {
                if auditing && auditItems.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Verifying saved photos, music, voice notes & Quran…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(auditItems) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.healthy ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(item.healthy ? .green : .orange)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.area)
                                    .font(.subheadline.weight(.semibold))
                                Text(item.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Button {
                    CharmHaptics.shared.light()
                    runIntegrityAudit()
                } label: {
                    HStack {
                        Label(auditing ? "Checking Data…" : "Run Data Integrity Check", systemImage: "checkmark.arrow.trianglehead.counterclockwise")
                        Spacer()
                        if auditing { ProgressView() }
                    }
                }
                .disabled(auditing)
            } header: {
                Text("Saved Data Integrity")
            } footer: {
                if let ts = lastCheckedAt {
                    Text("Last verified at \(ts.formatted(date: .omitted, time: .standard)). Every photo, song, voice note, and offline Quran chapter is checked for missing or corrupted files.")
                } else {
                    Text("Verifies that all saved photos, music, voice notes, and offline Quran files on your iPhone are intact and uncorrupted.")
                }
            }
        }
        .navigationTitle("Performance & Health")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            perf = CharmDiagnostics.shared.perfSnapshot(currentFps: store.measuredFps)
            runIntegrityAudit()
        }
        .task {
            while !Task.isCancelled {
                perf = CharmDiagnostics.shared.perfSnapshot(currentFps: store.measuredFps)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func metricRow(_ label: String, value: String, tint: Color = .secondary) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(tint)
                .monospacedDigit()
        }
    }

    private func runIntegrityAudit() {
        guard !auditing else { return }
        auditing = true
        Task.detached(priority: .userInitiated) {
            let items = CharmDiagnostics.shared.runDataIntegrityAudit()
            await MainActor.run {
                self.auditItems = items
                self.lastCheckedAt = Date()
                self.auditing = false
                if items.allSatisfy({ $0.healthy }) {
                    CharmHaptics.shared.success()
                } else {
                    CharmHaptics.shared.warning()
                }
            }
        }
    }
}
