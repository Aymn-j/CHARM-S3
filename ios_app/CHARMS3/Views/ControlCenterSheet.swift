import SwiftUI

struct ControlCenterSheet: View {
    @Bindable var store: CharmStore
    @Environment(\.dismiss) private var dismiss

    @State private var customHost: String = ""
    @State private var wifiSsid: String = ""
    @State private var wifiPass: String = ""
    @State private var wifiStatusMsg: String = ""
    @State private var bleOwner: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera Connection (Bonjour + Direct)") {
                    HStack {
                        TextField("http://192.168.4.1", text: $customHost)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Connect") {
                            store.reconnect(to: customHost)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    ForEach(store.discoveredHosts, id: \.self) { host in
                        Button {
                            customHost = host
                            store.reconnect(to: host)
                        } label: {
                            HStack {
                                Label(host, systemImage: host.contains("192.168.4.1") ? "wifi" : "bonjour")
                                Spacer()
                                if store.hostURL == host {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                        }
                    }

                    if let st = store.status {
                        LabeledContent("Firmware", value: st.fw ?? "magpuck_v2.0")
                        LabeledContent("Storage", value: "\(st.storageMode ?? "ffat") · \((st.storageUsedKb ?? 0) / 1024) / \((st.storageTotalKb ?? 0) / 1024) MB")
                        LabeledContent("IP Address", value: st.ip ?? "—")
                    }
                }

                Section("ESP32 Wi-Fi & 2.4 GHz Survey") {
                    Button {
                        Task { await store.scanWifi() }
                    } label: {
                        Label(store.scanningWifi ? "Scanning 2.4 GHz…" : "Scan Nearby Wi-Fi Networks", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(store.scanningWifi || !store.isConnected)

                    ForEach(store.wifiNetworks.prefix(8)) { net in
                        Button {
                            wifiSsid = net.ssid
                        } label: {
                            HStack {
                                Text(net.ssid.isEmpty ? "(hidden)" : net.ssid)
                                Spacer()
                                Text("Ch \(net.ch) · \(net.rssi) dBm")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    TextField("Phone Hotspot or Home Wi-Fi SSID", text: $wifiSsid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Wi-Fi Password", text: $wifiPass)

                    Button("Join Wi-Fi on ESP32") {
                        Task {
                            wifiStatusMsg = "Joining \(wifiSsid)…"
                            wifiStatusMsg = await store.joinWifi(ssid: wifiSsid, pass: wifiPass)
                        }
                    }
                    .disabled(wifiSsid.trimmingCharacters(in: .whitespaces).isEmpty || !store.isConnected)

                    if !wifiStatusMsg.isEmpty {
                        Text(wifiStatusMsg)
                            .font(.caption.monospaced())
                            .foregroundStyle(.cyan)
                    }
                }

                Section("BLE 5.0 Engine (Shutter & Presence Radar)") {
                    Picker("BLE Mode", selection: Binding(
                        get: { store.status?.bleMode ?? 0 },
                        set: { m in Task { await store.setBle(mode: m, owner: bleOwner) } }
                    )) {
                        Text("Off").tag(0)
                        Text("iPhone Shutter").tag(1)
                        Text("Presence Radar").tag(2)
                    }
                    .pickerStyle(.segmented)

                    if (store.status?.bleMode ?? 0) == 2 {
                        TextField("Owner iPhone Name / MAC", text: $bleOwner)
                            .textInputAutocapitalization(.never)
                        Button(store.scanningBle ? "Scanning BLE…" : "Scan Nearby BLE Devices") {
                            Task { await store.scanBle() }
                        }
                        ForEach(store.bleBeacons.prefix(6)) { b in
                            Button {
                                bleOwner = b.name.isEmpty ? b.addr : b.name
                                Task { await store.setBle(mode: 2, owner: bleOwner) }
                            } label: {
                                HStack {
                                    Text(b.name.isEmpty ? b.addr : b.name)
                                    Spacer()
                                    Text("\(b.rssi) dBm").font(.caption.monospaced())
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Control Center")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                customHost = store.hostURL
                bleOwner = store.status?.bleOwner ?? ""
            }
        }
    }
}
