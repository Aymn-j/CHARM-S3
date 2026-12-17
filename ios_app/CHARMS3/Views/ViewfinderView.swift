import SwiftUI

struct ViewfinderView: View {
    @Bindable var store: CharmStore
    @Binding var showControlCenter: Bool

    @State private var showGrid = true
    @State private var showSentrySheet = false
    @State private var irLevel: Double = 0
    @State private var evBias: Double = 2
    @State private var draggingIr = false
    @State private var draggingEv = false

    var body: some View {
        ZStack {
            LiquidBackdrop()

            ScrollView {
                VStack(spacing: 14) {
                    // Live Viewfinder Card with Real-Time Apple Vision Face Boxes
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.black)
                            .aspectRatio(4.0 / 3.0, contentMode: .fit)

                        if let frame = store.liveFrame {
                            GeometryReader { geo in
                                ZStack(alignment: .topLeading) {
                                    Image(uiImage: frame)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: geo.size.width, height: geo.size.height)
                                        .clipped()

                                    if showGrid {
                                        RuleOfThirdsGrid()
                                    }

                                    // Sentry Zone ROI Overlay
                                    if store.status?.sentry?.enabled == true {
                                        let zone = store.status?.sentry?.zone ?? "full"
                                        if zone != "full" {
                                            ZoneOverlayRect(zone: zone, size: geo.size)
                                        }
                                    }

                                    // Real-Time Apple Vision Neural Engine Green PERSON Face Boxes
                                    if store.aiFaceBoxesOn || store.status?.sentry?.enabled == true {
                                        ForEach(Array(store.detectedFaces.enumerated()), id: \.offset) { _, box in
                                            let rect = CGRect(
                                                x: box.minX * geo.size.width,
                                                y: box.minY * geo.size.height,
                                                width: box.width * geo.size.width,
                                                height: box.height * geo.size.height
                                            )
                                            ZStack(alignment: .topLeading) {
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .stroke(Color.green, lineWidth: 2)
                                                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                                    .shadow(color: .green.opacity(0.65), radius: 6)
                                                Text("PERSON")
                                                    .font(.system(size: 8, weight: .black, design: .monospaced))
                                                    .foregroundStyle(.black)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.green, in: Capsule())
                                                    .offset(y: -14)
                                            }
                                            .frame(width: max(22, rect.width), height: max(22, rect.height))
                                            .position(x: rect.midX, y: rect.midY)
                                        }
                                    }
                                }
                            }
                            .aspectRatio(4.0 / 3.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "camera.metering.unknown")
                                    .font(.system(size: 38))
                                    .foregroundStyle(.white.opacity(0.35))
                                Text(store.isConnected ? "Connecting to Port 81 stream…" : "Connect iPhone to CHARM-MAGPUCK Wi-Fi")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.75))
                                Text(store.hostURL)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.white.opacity(0.45))
                                Button("Reconnect Stream") {
                                    store.startStream()
                                }
                                .buttonStyle(LiquidGlassPillButtonStyle())
                            }
                            .padding()
                        }

                        // Top-left REC or Face Count HUD Pill
                        VStack {
                            HStack {
                                if store.isRecordingVideo {
                                    HStack(spacing: 6) {
                                        Circle().fill(.red).frame(width: 8, height: 8)
                                        Text(String(format: "REC MP4 · %.1fs · %df", store.videoElapsedS, store.videoFramesCount))
                                            .font(.caption2.monospaced().bold())
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.red.opacity(0.80), in: Capsule())
                                } else if !store.detectedFaces.isEmpty {
                                    HStack(spacing: 5) {
                                        Circle().fill(.green).frame(width: 7, height: 7)
                                        Text("VISION · \(store.detectedFaces.count) FACE\(store.detectedFaces.count == 1 ? "" : "S")")
                                            .font(.caption2.monospaced().bold())
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                                }
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(10)

                        // Bottom Telemetry Strip
                        VStack {
                            Spacer()
                            HStack {
                                Text("\(store.status?.sensor ?? "OV3660") · \(String(format: "%.1f", store.status?.fps ?? 0)) FPS")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.65), in: Capsule())
                                Spacer()
                                if let psram = store.status?.psramFreeKb {
                                    Text("PSRAM \(psram) KB")
                                        .font(.caption2.monospaced())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(.black.opacity(0.65), in: Capsule())
                                }
                            }
                        }
                        .padding(10)
                    }
                    .liquidGlassCard(cornerRadius: 22)

                    // Primary Capture & Recording Deck
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                Task { await store.captureHero() }
                            } label: {
                                Label(store.isCapturing ? "Snapping…" : "Snap 3MP", systemImage: "camera.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(prominent: true))
                            .disabled(store.isCapturing || !store.isConnected)

                            Button {
                                Task { await store.toggleVideoRecording() }
                            } label: {
                                Label(
                                    store.isRecordingVideo ? "Stop MP4" : "Rec Video",
                                    systemImage: store.isRecordingVideo ? "stop.circle.fill" : "video.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(tint: store.isRecordingVideo ? .red : .blue))
                            .disabled(!store.isConnected)
                        }

                        HStack(spacing: 10) {
                            Button {
                                Task { await store.toggleLectureRecording() }
                            } label: {
                                Label(
                                    store.status?.lecture?.recording == true ? "Stop Mic" : "Mic Lecture",
                                    systemImage: "mic.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(tint: store.status?.lecture?.recording == true ? .red : .mint))
                            .disabled(!store.isConnected || store.busyLecture)

                            Button {
                                showSentrySheet = true
                            } label: {
                                Label(
                                    store.status?.sentry?.enabled == true ? "Sentry ON" : "Sentry Guard",
                                    systemImage: "shield.lefthalf.filled"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(LiquidGlassPillButtonStyle(tint: store.status?.sentry?.enabled == true ? .orange : .purple))
                        }

                        VStack(spacing: 6) {
                            Toggle(isOn: $store.autoSaveToPhotos) {
                                Label("Auto-Save 3.15 MP Snaps to iPhone Photos", systemImage: "photo.badge.arrow.down")
                                    .font(.caption.weight(.medium))
                            }
                            .tint(.cyan)

                            Toggle(isOn: $store.aiFaceBoxesOn) {
                                Label("Live Apple Vision Face Boxes", systemImage: "faceid")
                                    .font(.caption.weight(.medium))
                            }
                            .tint(.green)
                        }
                        .padding(.horizontal, 4)
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)

                    // Optics, IR 940nm Night Vision & Exposure
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("OPTICS & NIGHT IR", systemImage: "sun.max.trianglebadge.exclamationmark")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            Button {
                                showGrid.toggle()
                            } label: {
                                Text(showGrid ? "Grid ON" : "Grid OFF")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(.white.opacity(showGrid ? 0.18 : 0.07), in: Capsule())
                            }
                            Button {
                                Task { await store.setCamera(hmirror: true) }
                            } label: {
                                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                    .font(.caption)
                                    .padding(6)
                                    .background(.white.opacity(0.08), in: Circle())
                            }
                            Button {
                                Task { await store.setCamera(vflip: true) }
                            } label: {
                                Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                                    .font(.caption)
                                    .padding(6)
                                    .background(.white.opacity(0.08), in: Circle())
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("IR 940nm Night Vision")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text("\(Int((irLevel / 255.0) * 100))%")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.green)
                            }
                            Slider(value: $irLevel, in: 0...255, step: 5) { editing in
                                draggingIr = editing
                                if !editing {
                                    Task { await store.setCamera(ir: Int(irLevel)) }
                                }
                            }
                            .tint(.green)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Exposure Bias (EV)")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(evBias > 0 ? "+\(Int(evBias))" : "\(Int(evBias))")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.cyan)
                            }
                            Slider(value: $evBias, in: -2...2, step: 1) { editing in
                                draggingEv = editing
                                if !editing {
                                    Task { await store.setCamera(exp: Int(evBias)) }
                                }
                            }
                            .tint(.cyan)
                        }
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 22)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .navigationTitle("CHARM-S3")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.status?.irPwm) { _, newVal in
            if !draggingIr, let v = newVal { irLevel = Double(v) }
        }
        .onChange(of: store.status?.exp) { _, newVal in
            if !draggingEv, let v = newVal { evBias = Double(v) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.isConnected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(store.isConnected ? (store.status?.wifiSta == true ? "Wi-Fi" : "ESP32 AP") : "Offline")
                        .font(.caption.monospaced().bold())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.10), in: Capsule())
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showControlCenter = true
                } label: {
                    Image(systemName: "slider.horizontal.2.square")
                }
            }
        }
        .sheet(isPresented: $showSentrySheet) {
            SentrySetupSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct ZoneOverlayRect: View {
    let zone: String
    let size: CGSize

    var body: some View {
        let rect: CGRect = {
            switch zone {
            case "left":   return CGRect(x: 0, y: 0, width: size.width * 0.45, height: size.height)
            case "center": return CGRect(x: size.width * 0.22, y: size.height * 0.08, width: size.width * 0.56, height: size.height * 0.84)
            case "right":  return CGRect(x: size.width * 0.55, y: 0, width: size.width * 0.45, height: size.height)
            default:       return CGRect(origin: .zero, size: size)
            }
        }()
        RoundedRectangle(cornerRadius: 8)
            .stroke(Color.orange.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }
}

private struct RuleOfThirdsGrid: View {
    var body: some View {
        GeometryReader { geo in
            Path { p in
                let w = geo.size.width
                let h = geo.size.height
                p.move(to: CGPoint(x: w / 3, y: 0))
                p.addLine(to: CGPoint(x: w / 3, y: h))
                p.move(to: CGPoint(x: 2 * w / 3, y: 0))
                p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                p.move(to: CGPoint(x: 0, y: h / 3))
                p.addLine(to: CGPoint(x: w, y: h / 3))
                p.move(to: CGPoint(x: 0, y: 2 * h / 3))
                p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }
            .stroke(.white.opacity(0.24), lineWidth: 0.75)
        }
        .allowsHitTesting(false)
    }
}

struct SentrySetupSheet: View {
    @Bindable var store: CharmStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = store.status?.sentry
        NavigationStack {
            Form {
                Section("AI Vision + ESP32 Motion Sentry") {
                    Toggle("Arm Sentry Guard", isOn: Binding(
                        get: { s?.enabled ?? false },
                        set: { val in Task { await store.updateSentry(enabled: val) } }
                    ))
                    .tint(.orange)

                    Picker("Sensitivity", selection: Binding(
                        get: { s?.sensitivity ?? "balanced" },
                        set: { val in Task { await store.updateSentry(sensitivity: val) } }
                    )) {
                        Text("Low").tag("low")
                        Text("Balanced").tag("balanced")
                        Text("High").tag("high")
                    }
                    .pickerStyle(.segmented)

                    Picker("Zone ROI", selection: Binding(
                        get: { s?.zone ?? "full" },
                        set: { val in Task { await store.updateSentry(zone: val) } }
                    )) {
                        Text("Full").tag("full")
                        Text("Left").tag("left")
                        Text("Center").tag("center")
                        Text("Right").tag("right")
                    }
                    .pickerStyle(.segmented)

                    Picker("Cooldown", selection: Binding(
                        get: { s?.cooldownS ?? 12 },
                        set: { val in Task { await store.updateSentry(cooldownS: val) } }
                    )) {
                        Text("8s").tag(8)
                        Text("12s").tag(12)
                        Text("25s").tag(25)
                    }
                    .pickerStyle(.segmented)

                    Toggle("Alert Chime on Trigger", isOn: Binding(
                        get: { s?.chime ?? true },
                        set: { val in Task { await store.updateSentry(chime: val) } }
                    ))

                    Toggle("Live AI Face Boxes", isOn: $store.aiFaceBoxesOn)
                        .tint(.green)
                }

                Section("Activity (\(s?.detections ?? 0) ESP32 triggers · \(store.detectedFaces.count) live faces)") {
                    if let events = s?.events, !events.isEmpty {
                        ForEach(events) { ev in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(ev.photoId).font(.subheadline.monospaced())
                                    Text(ev.reason).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(ev.motionPct)%").font(.caption.monospaced()).foregroundStyle(.orange)
                            }
                        }
                        Button("Clear Detection Log", role: .destructive) {
                            Task { await store.clearSentryLog() }
                        }
                    } else {
                        Text("When armed, Apple Vision detects faces live at 60 FPS and the ESP32 also watches motion when your phone is closed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Sentry Guard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
