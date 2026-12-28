import SwiftUI
import UIKit

private enum CameraCaptureMode: String, CaseIterable, Identifiable {
    case video = "VIDEO"
    case photo = "PHOTO"
    case lapse = "LAPSE"
    var id: String { rawValue }
}

private enum CameraDrawerKind: String, Equatable {
    case exposure
    case ir
    case timer
    case looks
}

/// 100% Native iOS 26 Liquid Glass Camera Viewfinder & Control Deck.
/// Renders Metal-graded live frames directly from `CharmStudioRouter` (zero HTTP loopback),
/// uses authentic Apple `GlassEffectContainer` + `.glassEffect(.regular.interactive())` morphing controls,
/// and provides zero-flicker throttled IR/EV drawers, swipeable mode selector, and native sheets.
struct NativeCameraView: View {
    @ObservedObject var store: CharmNativeStore

    @State private var captureMode: CameraCaptureMode = .photo
    @State private var openDrawer: CameraDrawerKind? = nil
    @State private var timerSeconds: Int = 0 // 0, 3, 10
    @State private var countdownRemaining: Int = 0
    @State private var countdownTask: Task<Void, Never>? = nil
    @State private var showGrid: Bool = false
    @State private var flashWhiteOpacity: Double = 0.0
    @State private var thumbPop: Bool = false
    @State private var showSentrySheet: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showGuestInbox: Bool = false
    @State private var lapseIntervalS: Double = 2.0
    @State private var pinchStartZoom: Double = 1.0
    @State private var showSlowCaptureRing: Bool = false
    @State private var burstCount: Int = 0
    @State private var isBursting: Bool = false
    @State private var burstTask: Task<Void, Never>? = nil
    @State private var tapFocusPoint: CGPoint? = nil
    @State private var tapFocusHideTask: Task<Void, Never>? = nil

    @Namespace private var glassNS
    @Namespace private var opticNS
    @Namespace private var modeNS

    private var activeOpticKey: String {
        if store.rawViewfinder { return "raw" }
        if store.activePreset == "nvg_p43" || store.activePreset == "wildlife_ir" { return "nvg" }
        return "hdr"
    }

    private var activePresetName: String {
        if store.rawViewfinder { return "RAW" }
        return NativePresetOption.all.first(where: { $0.id == store.activePreset })?.name ?? "Pixel HDR+"
    }

    private var isRecordingAnything: Bool {
        store.isVideoRecording || store.isTimelapseActive
    }

    var body: some View {
        // Main Safe-Area Column strictly locked to screen width; backdrop lives in .background so it NEVER widens layout!
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 14)
                .padding(.top, 6)

            // Live Viewfinder fills the exact center space cleanly on every iPhone size (zero dead gap!)
            ZStack {
                liveViewfinderLayer

                // Top floating status chips (Recording timer / Now Playing / Toast)
                VStack(spacing: 8) {
                    if isRecordingAnything {
                        recordingBadge
                            .transition(.scale(scale: 0.88).combined(with: .opacity))
                    } else if store.spkPlaying && !store.spkTitle.isEmpty {
                        nowPlayingFloatingPill
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let toast = store.toastMessage {
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .charmCapsuleGlass(tint: .blue.opacity(0.35))
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Spacer()
                }
                .padding(.top, 10)

                // 3-2-1 Timer Countdown Overlay
                if countdownRemaining > 0 {
                    Text("\(countdownRemaining)")
                        .font(.system(size: 96, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.65), radius: 18)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.spring(duration: 0.3, bounce: 0.3), value: countdownRemaining)
                        .allowsHitTesting(false)
                }

                // Tap-to-Expose Focus Reticle (§4.2)
                if let pt = tapFocusPoint {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.yellow.opacity(0.92), lineWidth: 1.8)
                        .frame(width: 68, height: 68)
                        .position(pt)
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                        .allowsHitTesting(false)
                }

                // Burst Counter Pill during Long-Press Burst (§4.2)
                if isBursting && burstCount > 0 {
                    Text("BURST · \(burstCount)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .charmCapsuleGlass(tint: .yellow.opacity(0.22))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 14)
                        .transition(.scale.combined(with: .opacity))
                        .allowsHitTesting(false)
                }

                // Expandable Morphing Glass Drawer floats over lower viewfinder edge without jumping video!
                if let drawer = openDrawer {
                    VStack {
                        Spacer()
                        CharmGlassContainer(spacing: 12) {
                            inlineDrawer(for: drawer)
                                .charmGlassID("drawer_\(drawer.rawValue)", in: glassNS)
                                .charmGlassMorph()
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { loc in
                if openDrawer != nil {
                    withAnimation(.spring(duration: 0.32, bounce: 0.2)) {
                        openDrawer = nil
                    }
                } else if store.connected || store.demoOn {
                    handleTapToExpose(at: loc)
                }
            }

            bottomControlDeck
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            viewfinderBackdrop
                .ignoresSafeArea()
        }
        .overlay {
            Color.white
                .opacity(flashWhiteOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .animation(.spring(duration: 0.32, bounce: 0.22), value: isRecordingAnything)
        .animation(.spring(duration: 0.32, bounce: 0.22), value: store.spkPlaying)
        .animation(.spring(duration: 0.28, bounce: 0.2), value: store.toastMessage)
        .animation(.spring(duration: 0.34, bounce: 0.22), value: openDrawer)
        .preferredColorScheme(.dark)
        .onAppear {
            CharmStudioRouter.shared.setNativeCameraActive(true)
            store.refreshThumbFromVault()
            Task { await store.refreshStatusNow() }
        }
        .onDisappear {
            countdownTask?.cancel()
            countdownRemaining = 0
            burstTask?.cancel()
            burstTask = nil
            isBursting = false
            tapFocusHideTask?.cancel()
            tapFocusHideTask = nil
            CharmStudioRouter.shared.setNativeCameraActive(false)
        }
        .sheet(isPresented: $showSentrySheet) {
            NativeSentrySheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettingsSheet) {
            NativeSettingsView(store: store, currentScreenName: "Camera")
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGuestInbox) {
            NativeGuestInboxView(store: store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Ambient Edge-to-Edge Backdrop (strictly clipped to screen geometry!)
    @ViewBuilder
    private var viewfinderBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.02, green: 0.04, blue: 0.09)
                if let img = store.liveFrame, (store.connected || store.demoOn) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: 42)
                        .saturation(1.3)
                        .opacity(0.48)
                } else {
                    RadialGradient(
                        colors: [
                            Color(red: 0.12, green: 0.24, blue: 0.48).opacity(0.45),
                            Color(red: 0.02, green: 0.04, blue: 0.09)
                        ],
                        center: .top,
                        startRadius: 30,
                        endRadius: 520
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: - Live Viewfinder Viewport (Zero broken-image "?" icon, zero tearing!)
    @ViewBuilder
    private var liveViewfinderLayer: some View {
        if let img = store.liveFrame, (store.connected || store.demoOn) {
            GeometryReader { vfGeo in
                let imgSize = img.size
                let aspect = (imgSize.width > 0 && imgSize.height > 0) ? (imgSize.width / imgSize.height) : (4.0 / 3.0)
                let availW = max(1, vfGeo.size.width)
                let availH = max(1, vfGeo.size.height)
                let fitByWidthH = availW / aspect
                let frameW = fitByWidthH <= availH ? availW : (availH * aspect)
                let frameH = fitByWidthH <= availH ? fitByWidthH : availH

                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: frameW, height: frameH)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .overlay {
                        if showGrid {
                            RuleOfThirdsGrid()
                                .stroke(.white.opacity(0.28), lineWidth: 0.75)
                                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        }
                    }
                    .overlay {
                        if store.sentryEnabled && store.sentryShowBoxes {
                            visionBoxesOverlay(width: frameW, height: frameH)
                                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                    }
                    .overlay {
                        if store.isReconnecting {
                            ZStack {
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .fill(.black.opacity(0.42))
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .tint(.white)
                                    Text("Reconnecting…")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .charmCapsuleGlass()
                            }
                            .transition(.opacity)
                        }
                    }
                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
                    .overlay(alignment: .bottom) {
                        // Apple Camera-style smooth Zoom Pill (1x · 1.5x · 2x · 3x)
                        if openDrawer == nil && !store.isReconnecting {
                            zoomBubbleBar
                                .padding(.bottom, 12)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { scale in
                                let next = min(4.0, max(1.0, pinchStartZoom * Double(scale)))
                                store.setZoom(next, persist: false)
                            }
                            .onEnded { _ in
                                pinchStartZoom = store.zoomFactor
                                store.setZoom(store.zoomFactor, persist: true)
                            }
                    )
                    .onAppear { pinchStartZoom = store.zoomFactor }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        } else if store.connected {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("Warming up lens…")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
            .charmRectGlass(cornerRadius: 24)
        } else {
            // High-contrast, clean Disconnected State (Fixes C18!)
            VStack(spacing: 16) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 74, height: 74)
                    .charmCircleGlass(tint: .blue.opacity(0.25))

                VStack(spacing: 6) {
                    Text("Connect to CHARM-MAGPUCK")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)

                    Text("Join your puck's Wi-Fi in Settings, or preview looks live in Demo Mode.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    CharmHaptics.shared.medium()
                    store.setDemoMode(true)
                } label: {
                    Label("Launch Demo Optics", systemImage: "sparkles")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                .charmGlassButton(prominent: true, tint: Color(red: 0.22, green: 0.56, blue: 1.0))
                .padding(.top, 4)
            }
            .padding(26)
            .frame(maxWidth: 330)
            .charmRectGlass(cornerRadius: 28)
        }
    }

    @ViewBuilder
    private func visionBoxesOverlay(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(store.faceBoxes.enumerated()), id: \.offset) { _, box in
                let rect = CGRect(
                    x: box.minX * width,
                    y: box.minY * height,
                    width: box.width * width,
                    height: box.height * height
                )
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.green, lineWidth: 2)
                    .frame(width: max(20, rect.width), height: max(20, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
            }
            ForEach(Array(store.humanBoxes.enumerated()), id: \.offset) { _, box in
                let rect = CGRect(
                    x: box.minX * width,
                    y: box.minY * height,
                    width: box.width * width,
                    height: box.height * height
                )
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.orange, lineWidth: 2)
                    .frame(width: max(24, rect.width), height: max(24, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    // MARK: - Top Liquid Glass Header
    private var topBar: some View {
        CharmGlassContainer(spacing: 12) {
            HStack(spacing: 10) {
                // Status Pill (Live · 26 fps / Demo / Offline)
                Button {
                    CharmHaptics.shared.light()
                    if store.demoOn && !store.connected {
                        store.setDemoMode(false)
                    } else {
                        showSettingsSheet = true
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 8, height: 8)
                            .shadow(color: statusDotColor.opacity(0.8), radius: 5)

                        Text(statusLabelText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .contentTransition(.numericText())
                            .animation(.snappy, value: Int(store.measuredFps.rounded()))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .charmCapsuleGlass(interactive: true)
                }
                .buttonStyle(CharmInteractiveButtonStyle())

                Spacer(minLength: 4)

                // Battery Chip (shown automatically when puck reports battery level, §4.2)
                if let batt = store.batteryPct {
                    HStack(spacing: 4) {
                        Image(systemName: store.batteryCharging ? "battery.100.bolt" : (batt <= 20 ? "battery.25" : "battery.75"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(batt <= 20 ? .red : (store.batteryCharging ? .green : .white))
                        Text("\(batt)%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 36)
                    .charmCapsuleGlass()
                }

                // Quick Action Liquid Glass Pill (Night Vision, Sentry, Intercom, Guest, Settings)
                HStack(spacing: 2) {
                    topIconButton(
                        icon: store.irPwm > 0 ? "moon.stars.fill" : "moon.stars",
                        active: store.irPwm > 0 || activeOpticKey == "nvg",
                        activeTint: .green
                    ) {
                        CharmHaptics.shared.selection()
                        if store.irPwm > 0 {
                            store.setIrPwm(0, immediate: true)
                            if activeOpticKey == "nvg" { store.selectPreset("pixel_hdr") }
                        } else {
                            store.selectPreset("nvg_p43")
                        }
                    }

                    topIconButton(
                        icon: store.sentryEnabled ? "shield.fill" : "shield",
                        active: store.sentryEnabled,
                        activeTint: .orange
                    ) {
                        CharmHaptics.shared.light()
                        showSentrySheet = true
                    }

                    topIconButton(
                        icon: store.intercomRinging ? "phone.arrow.down.left.fill" : "phone.fill",
                        active: store.intercomActive || store.intercomRinging,
                        activeTint: .green
                    ) {
                        CharmHaptics.shared.medium()
                        store.onRequestOpenIntercom?()
                    }
                    .symbolEffect(.bounce, value: store.intercomRinging)

                    Button {
                        CharmHaptics.shared.light()
                        showGuestInbox = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: store.unreadGuestCount > 0 ? "bubble.left.fill" : "bubble.left")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(store.unreadGuestCount > 0 ? Color(red: 0.376, green: 0.722, blue: 1.0) : .white.opacity(0.9))
                                .frame(width: 34, height: 34)
                            if store.unreadGuestCount > 0 {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                    .offset(x: -4, y: 5)
                            }
                        }
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())

                    topIconButton(
                        icon: "slider.horizontal.3",
                        active: false,
                        activeTint: .blue
                    ) {
                        CharmHaptics.shared.light()
                        showSettingsSheet = true
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: 40)
                .charmCapsuleGlass()
            }
        }
    }

    private func topIconButton(
        icon: String,
        active: Bool,
        activeTint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? activeTint : .white.opacity(0.9))
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(CharmInteractiveButtonStyle(pressScale: 0.9))
    }

    private var statusDotColor: Color {
        if store.connected {
            return store.isReconnecting ? .orange : .green
        }
        if store.demoOn { return .cyan }
        return .gray
    }

    private var statusLabelText: String {
        if store.connected {
            let fpsInt = Int(store.measuredFps.rounded())
            if fpsInt > 0 { return "Live · \(fpsInt) fps" }
            return "Live"
        }
        if store.demoOn { return "Demo" }
        return "Offline"
    }

    // MARK: - Live Recording Badge & Now Playing Pill
    private var recordingBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 9))
                .foregroundStyle(.red)
                .symbolEffect(.pulse, isActive: isRecordingAnything)

            Text(formatElapsed(store.recElapsedS))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .charmCapsuleGlass(tint: .red.opacity(0.45))
    }

    private var nowPlayingFloatingPill: some View {
        Button {
            CharmHaptics.shared.medium()
            store.onRequestOpenStage?(store.spkTrackId)
        } label: {
            HStack(spacing: 9) {
                if let cover = store.spkCoverImage {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }

                Text(store.spkTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(maxWidth: 180)

                Image(systemName: "waveform")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.cyan)
                    .symbolEffect(.variableColor.iterative, isActive: store.spkPlaying)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .charmCapsuleGlass(interactive: true)
        }
        .buttonStyle(CharmInteractiveButtonStyle())
    }

    // MARK: - Bottom Liquid Glass Control Deck
    private var bottomControlDeck: some View {
        CharmGlassContainer(spacing: 12) {
            VStack(spacing: 11) {
                // Optical Quick Mode Bubble (RAW | HDR+ | NVG)
                opticBubbleBar

                // 4-Control Quick Pill Strip (EV, Timer, IR, Voice Note)
                quickControlsStrip

                // Hero Shutter Row: Gallery Thumb | Shutter | Film Looks
                HStack(alignment: .center) {
                    galleryThumbButton
                    Spacer()
                    shutterButton
                    Spacer()
                    looksButton
                }
                .padding(.horizontal, 12)

                // Swipeable Apple Camera Mode Selector (VIDEO · PHOTO · LAPSE)
                modeWheel
            }
        }
    }

    // MARK: - Inline Morphing Glass Drawers
    @ViewBuilder
    private func inlineDrawer(for drawer: CameraDrawerKind) -> some View {
        switch drawer {
        case .exposure:
            VStack(spacing: 6) {
                HStack {
                    Label("Brightness", systemImage: "sun.max.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(exposureDisplayString)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.yellow)
                    if abs(store.liveExposure) > 0.5 {
                        Button("Reset") {
                            CharmHaptics.shared.light()
                            store.setLiveExposure(0)
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.cyan)
                        .padding(.leading, 6)
                    }
                }
                CharmGlassSlider(
                    value: Binding(
                        get: { store.liveExposure },
                        set: { store.setLiveExposure($0) }
                    ),
                    range: -50...50,
                    tint: .yellow
                )

                Divider().overlay(.white.opacity(0.14)).padding(.vertical, 2)

                HStack {
                    Label("Face Flatten", systemImage: "camera.metering.center.weighted")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Text("\(Int(store.undistortAmount.rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.cyan)
                }
                CharmGlassSlider(
                    value: Binding(
                        get: { store.undistortAmount },
                        set: { store.setUndistort($0) }
                    ),
                    range: 0...100,
                    tint: .cyan
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .charmRectGlass(cornerRadius: 22)

        case .ir:
            VStack(spacing: 8) {
                HStack {
                    Label("Night Light", systemImage: "moon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(store.irPwm == 0 ? "Off" : "\(Int(round(Double(store.irPwm) / 255.0 * 100)))%")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.cyan)
                }
                CharmGlassSlider(
                    value: Binding(
                        get: { Double(store.irPwm) },
                        set: { store.setIrPwm(Int($0.rounded())) }
                    ),
                    range: 0...255,
                    tint: Color(red: 0.42, green: 0.78, blue: 1.0),
                    onEditingChanged: { dragging in
                        store.setIrDragging(dragging)
                    }
                )
                HStack(spacing: 8) {
                    irQuickChip("Off", pwm: 0)
                    irQuickChip("50%", pwm: 128)
                    irQuickChip("100%", pwm: 255)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .charmRectGlass(cornerRadius: 22)

        case .timer:
            HStack(spacing: 10) {
                Label("Timer", systemImage: "timer")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                ForEach([0, 3, 10], id: \.self) { sec in
                    Button {
                        CharmHaptics.shared.selection()
                        withAnimation(.snappy) { timerSeconds = sec }
                    } label: {
                        Text(sec == 0 ? "Off" : "\(sec)s")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(timerSeconds == sec ? .black : .white)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .background {
                                if timerSeconds == sec {
                                    Capsule().fill(.yellow)
                                } else {
                                    Capsule().fill(.white.opacity(0.12))
                                }
                            }
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .charmRectGlass(cornerRadius: 22)

        case .looks:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(activePresetName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        CharmHaptics.shared.selection()
                        showGrid.toggle()
                    } label: {
                        Label("Grid", systemImage: "grid")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(showGrid ? .yellow : .white.opacity(0.75))
                    }
                }
                .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(NativePresetOption.all) { look in
                            let selected = !store.rawViewfinder && store.activePreset == look.id
                            Button {
                                CharmHaptics.shared.selection()
                                store.selectPreset(look.id)
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(look.accentColor.gradient)
                                        .frame(width: 28, height: 28)
                                        .overlay {
                                            if selected {
                                                Circle().strokeBorder(.white, lineWidth: 2)
                                            }
                                        }
                                    Text(look.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? .white : .white.opacity(0.75))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(selected ? look.accentColor.opacity(0.28) : .white.opacity(0.08))
                                }
                            }
                            .buttonStyle(CharmInteractiveButtonStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
            .charmRectGlass(cornerRadius: 24)
        }
    }

    private func irQuickChip(_ title: String, pwm: Int) -> some View {
        let selected = abs(store.irPwm - pwm) <= 10
        return Button {
            CharmHaptics.shared.selection()
            store.setIrPwm(pwm, immediate: true)
        } label: {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? .black : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background {
                    Capsule().fill(selected ? Color.white : Color.white.opacity(0.12))
                }
        }
        .buttonStyle(CharmInteractiveButtonStyle())
    }

    // MARK: - Smooth Apple Camera Zoom Pill (1x · 1.5x · 2x · 3x)
    private var zoomBubbleBar: some View {
        let stops: [(Double, String)] = [(1.0, "1×"), (1.5, "1.5×"), (2.0, "2×"), (3.0, "3×")]
        let nearestIdx = stops.indices.min(by: { abs(store.zoomFactor - stops[$0].0) < abs(store.zoomFactor - stops[$1].0) }) ?? 0
        let z = store.zoomFactor
        let liveZoomText = abs(z - z.rounded()) < 0.05 ? String(format: "%.0f×", z.rounded()) : String(format: "%.1f×", z)
        return HStack(spacing: 4) {
            ForEach(Array(stops.enumerated()), id: \.offset) { idx, stop in
                let isActive = (idx == nearestIdx)
                Button {
                    CharmHaptics.shared.selection()
                    withAnimation(.spring(duration: 0.28, bounce: 0.2)) {
                        pinchStartZoom = stop.0
                        store.setZoom(stop.0, persist: true)
                    }
                } label: {
                    Text(isActive ? liveZoomText : stop.1)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(isActive ? .yellow : .white.opacity(0.84))
                        .frame(width: 42, height: 30)
                        .background {
                            if isActive {
                                Circle().fill(.white.opacity(0.20))
                            }
                        }
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .charmCapsuleGlass()
    }

    // MARK: - Optical Mode Segmented Liquid Glass Pill (RAW | HDR+ | NVG)
    private var opticBubbleBar: some View {
        let items: [(String, String, Color)] = [
            ("raw", "RAW", .white),
            ("hdr", "HDR+", .yellow),
            ("nvg", "NVG", .green)
        ]
        return HStack(spacing: 4) {
            ForEach(items, id: \.0) { item in
                let isSelected = activeOpticKey == item.0
                Button {
                    CharmHaptics.shared.selection()
                    withAnimation(.spring(duration: 0.3, bounce: 0.22)) {
                        if item.0 == "raw" {
                            store.setRawViewfinder(true)
                        } else if item.0 == "nvg" {
                            store.selectPreset("nvg_p43")
                        } else {
                            store.selectPreset("pixel_hdr")
                        }
                    }
                } label: {
                    Text(item.1)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(isSelected ? item.2 : .white.opacity(0.72))
                        .frame(width: 68, height: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(.white.opacity(0.18))
                                    .matchedGeometryEffect(id: "optic_active", in: opticNS)
                            }
                        }
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(4)
        .charmCapsuleGlass()
    }

    // MARK: - 4-Control Quick Pill Strip
    private var quickControlsStrip: some View {
        HStack(spacing: 8) {
            quickPill(
                id: "ev",
                icon: "sun.max.fill",
                label: abs(store.liveExposure) > 0.5 ? exposureDisplayString : "EV",
                active: openDrawer == .exposure || abs(store.liveExposure) > 0.5,
                tint: .yellow
            ) {
                toggleDrawer(.exposure)
            }

            quickPill(
                id: "timer",
                icon: "timer",
                label: timerSeconds > 0 ? "\(timerSeconds)s" : "Timer",
                active: openDrawer == .timer || timerSeconds > 0,
                tint: .yellow
            ) {
                toggleDrawer(.timer)
            }

            quickPill(
                id: "ir",
                icon: "moon.fill",
                label: store.irPwm > 0 ? "\(Int(round(Double(store.irPwm) / 255.0 * 100)))%" : "IR",
                active: openDrawer == .ir || store.irPwm > 0,
                tint: .cyan
            ) {
                toggleDrawer(.ir)
            }

            quickPill(
                id: "note",
                icon: store.isLectureRecording ? "stop.circle.fill" : "mic.fill",
                label: store.isLectureRecording ? formatElapsed(store.lectureElapsedS) : "Note",
                active: store.isLectureRecording,
                tint: .red
            ) {
                Task { await store.toggleVoiceNote() }
            }
        }
    }

    private func quickPill(
        id: String,
        icon: String,
        label: String,
        active: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(active ? tint : .white.opacity(0.92))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .charmCapsuleGlass(tint: active ? tint.opacity(0.28) : nil, interactive: true)
            .charmGlassID("pill_\(id)", in: glassNS)
        }
        .buttonStyle(CharmInteractiveButtonStyle())
    }

    private func toggleDrawer(_ kind: CameraDrawerKind) {
        CharmHaptics.shared.light()
        withAnimation(.spring(duration: 0.34, bounce: 0.22)) {
            openDrawer = (openDrawer == kind) ? nil : kind
        }
    }

    // MARK: - Gallery Thumbnail, Hero Shutter & Looks Button
    private var galleryThumbButton: some View {
        Button {
            CharmHaptics.shared.light()
            if store.latestThumbIsVideo, let vidId = store.latestThumbId {
                store.onRequestOpenVideoPlayer?(vidId)
            } else {
                store.onRequestSwitchTab?("darkroom")
            }
        } label: {
            ZStack {
                if let thumb = store.latestThumbImage {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            if store.latestThumbIsVideo {
                                Image(systemName: "play.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .background(Circle().fill(.black.opacity(0.55)))
                            }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(.white.opacity(0.35), lineWidth: 1)
                        }
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 52, height: 52)
                        .charmRectGlass(cornerRadius: 14, interactive: true)
                }
            }
            .scaleEffect(thumbPop ? 1.15 : 1.0)
            .animation(.spring(duration: 0.26, bounce: 0.45), value: thumbPop)
        }
        .buttonStyle(CharmInteractiveButtonStyle())
    }

    private var shutterButton: some View {
        ZStack {
            Circle()
                .strokeBorder(isBursting ? Color.yellow : .white.opacity(0.95), lineWidth: 4)
                .frame(width: 76, height: 76)

            if captureMode == .photo {
                Circle()
                    .fill((store.isCapturing || isBursting) ? .white.opacity(0.65) : .white)
                    .frame(width: isBursting ? 54 : 62, height: isBursting ? 54 : 62)
                    .overlay {
                        if showSlowCaptureRing {
                            ProgressView().tint(.black)
                        }
                    }
                    .animation(.spring(duration: 0.2, bounce: 0.25), value: isBursting)
            } else {
                RoundedRectangle(
                    cornerRadius: isRecordingAnything ? 10 : 31,
                    style: .continuous
                )
                .fill(Color.red)
                .frame(
                    width: isRecordingAnything ? 30 : 62,
                    height: isRecordingAnything ? 30 : 62
                )
                .animation(.spring(duration: 0.28, bounce: 0.28), value: isRecordingAnything)
            }
        }
        .contentShape(Circle())
        .onTapGesture {
            guard !isBursting, (store.connected || store.demoOn) else { return }
            handleShutterTap()
        }
        .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
            if !pressing && isBursting {
                stopBurstCapture()
            }
        }, perform: {
            guard captureMode == .photo, (store.connected || store.demoOn) else { return }
            startBurstCapture()
        })
        .opacity((store.connected || store.demoOn) ? 1.0 : 0.45)
    }

    private func handleTapToExpose(at point: CGPoint) {
        CharmHaptics.shared.light()
        tapFocusHideTask?.cancel()
        withAnimation(.spring(duration: 0.22, bounce: 0.25)) {
            tapFocusPoint = point
        }
        // Subtle smart exposure nudge toward balanced lighting when tapping bright/dark areas
        let targetEv: Double = store.liveExposure == 0 ? 8 : 0
        store.setLiveExposure(targetEv)
        tapFocusHideTask = Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) {
                    tapFocusPoint = nil
                }
            }
        }
    }

    private func startBurstCapture() {
        guard !isBursting else { return }
        isBursting = true
        burstCount = 0
        CharmHaptics.shared.heavy()
        burstTask?.cancel()
        burstTask = Task {
            while !Task.isCancelled && isBursting && burstCount < 12 {
                let ok = await store.capturePhoto(quickOverride: true)
                if ok {
                    burstCount += 1
                    CharmHaptics.shared.light()
                    flashWhiteOpacity = 0.28
                    withAnimation(.easeOut(duration: 0.14)) { flashWhiteOpacity = 0.0 }
                    thumbPop = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { thumbPop = false }
                }
                try? await Task.sleep(nanoseconds: 250_000_000) // 4 fps Quick Shot burst (§4.2)
            }
        }
    }

    private func stopBurstCapture() {
        burstTask?.cancel()
        burstTask = nil
        if isBursting {
            let total = burstCount
            isBursting = false
            if total > 0 {
                store.showToast("Saved \(total) burst photos")
            }
            burstCount = 0
        }
    }

    private var looksButton: some View {
        Button {
            toggleDrawer(.looks)
        } label: {
            Image(systemName: "camera.filters")
                .font(.title3.weight(.semibold))
                .foregroundStyle(openDrawer == .looks ? .yellow : .white)
                .frame(width: 52, height: 52)
                .charmCircleGlass(
                    tint: openDrawer == .looks ? .yellow.opacity(0.28) : nil,
                    interactive: true
                )
        }
        .buttonStyle(CharmInteractiveButtonStyle())
    }

    // MARK: - Swipeable Apple Camera Mode Selector
    private var modeWheel: some View {
        HStack(spacing: 6) {
            ForEach(CameraCaptureMode.allCases) { mode in
                let isSelected = captureMode == mode
                Button {
                    guard !isRecordingAnything else { return }
                    CharmHaptics.shared.selection()
                    withAnimation(.spring(duration: 0.3, bounce: 0.22)) {
                        captureMode = mode
                    }
                } label: {
                    Text(mode.rawValue)
                        .font(.footnote.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(isSelected ? .yellow : .white.opacity(0.62))
                        .frame(width: 82, height: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(.white.opacity(0.14))
                                    .matchedGeometryEffect(id: "mode_pill", in: modeNS)
                            }
                        }
                }
                .buttonStyle(CharmInteractiveButtonStyle())
            }
        }
        .padding(4)
        .charmCapsuleGlass()
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { val in
                    guard !isRecordingAnything else { return }
                    let all = CameraCaptureMode.allCases
                    guard let idx = all.firstIndex(of: captureMode) else { return }
                    if val.translation.width < -24, idx + 1 < all.count {
                        CharmHaptics.shared.selection()
                        withAnimation(.spring(duration: 0.3, bounce: 0.22)) { captureMode = all[idx + 1] }
                    } else if val.translation.width > 24, idx - 1 >= 0 {
                        CharmHaptics.shared.selection()
                        withAnimation(.spring(duration: 0.3, bounce: 0.22)) { captureMode = all[idx - 1] }
                    }
                }
        )
    }

    // MARK: - Shutter Execution & Timer
    private func handleShutterTap() {
        if countdownRemaining > 0 {
            countdownTask?.cancel()
            countdownRemaining = 0
            return
        }
        if captureMode == .video {
            Task { await store.toggleVideoRecording() }
            return
        }
        if captureMode == .lapse {
            Task { await store.toggleTimelapseRecording(intervalS: lapseIntervalS) }
            return
        }
        if timerSeconds > 0 {
            countdownRemaining = timerSeconds
            CharmHaptics.shared.light()
            countdownTask = Task {
                while countdownRemaining > 1 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    countdownRemaining -= 1
                    CharmHaptics.shared.medium()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                countdownRemaining = 0
                await triggerPhotoSnap()
            }
        } else {
            Task { await triggerPhotoSnap() }
        }
    }

    private func triggerPhotoSnap() async {
        CharmHaptics.shared.heavy()
        withAnimation(.easeIn(duration: 0.06)) { flashWhiteOpacity = 0.72 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            withAnimation(.easeOut(duration: 0.24)) { flashWhiteOpacity = 0.0 }
        }
        let ringTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { showSlowCaptureRing = true }
        }
        let ok = await store.capturePhoto()
        ringTask.cancel()
        showSlowCaptureRing = false
        if ok {
            thumbPop = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                thumbPop = false
            }
        }
    }

    private var exposureDisplayString: String {
        let ev = store.liveExposure / 25.0 // map -50..50 -> -2.0..+2.0 EV
        return String(format: "%+.1f", ev)
    }

    private func formatElapsed(_ sec: Double) -> String {
        let s = max(0, Int(sec))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

private struct RuleOfThirdsGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3.0
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: rect.height))
            let y = rect.height * CGFloat(i) / 3.0
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return p
    }
}

// MARK: - Native Sentry Guard Sheet
struct NativeSentrySheet: View {
    @ObservedObject var store: CharmNativeStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: store.sentryEnabled ? "shield.checkered" : "shield")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(store.sentryEnabled ? .green : .secondary)
                            .frame(width: 44, height: 44)
                            .charmCircleGlass(tint: store.sentryEnabled ? .green.opacity(0.3) : nil)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.sentryEnabled ? (store.puckGuardingMode ? "Puck is Guarding" : "Sentry Guard Armed") : "Sentry Guard Off")
                                .font(.headline)
                            Text(store.sentryEnabled
                                 ? (store.puckGuardingMode ? "Standalone motion watch active while phone sleeps" : "Watches for faces & people and alerts your iPhone & Watch")
                                 : "Turn on to auto-capture snapshots on motion")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Toggle("", isOn: Binding(
                            get: { store.sentryEnabled },
                            set: { on in
                                CharmHaptics.shared.medium()
                                store.updateSentry(enabled: on)
                            }
                        ))
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                }

                Section("Detection") {
                    Picker("Sensitivity", selection: Binding(
                        get: { store.sentrySensitivity },
                        set: { CharmHaptics.shared.selection(); store.updateSentry(sensitivity: $0) }
                    )) {
                        Text("Low").tag("low")
                        Text("Balanced").tag("balanced")
                        Text("High").tag("high")
                    }
                    .pickerStyle(.segmented)

                    Picker("Watch Zone", selection: Binding(
                        get: { store.sentryZone },
                        set: { CharmHaptics.shared.selection(); store.updateSentry(zone: $0) }
                    )) {
                        Text("Full").tag("full")
                        Text("Center").tag("center")
                        Text("Left").tag("left")
                        Text("Right").tag("right")
                    }
                    .pickerStyle(.segmented)

                    Stepper("Cooldown: \(store.sentryCooldownS)s", value: Binding(
                        get: { store.sentryCooldownS },
                        set: { CharmHaptics.shared.selection(); store.updateSentry(cooldownS: $0) }
                    ), in: 4...60, step: 2)

                    Toggle("Sound Chime on Alert", isOn: Binding(
                        get: { store.sentryChime },
                        set: { store.updateSentry(chime: $0) }
                    ))

                    Toggle("Show Tracking Boxes", isOn: Binding(
                        get: { store.sentryShowBoxes },
                        set: { store.updateSentry(showBoxes: $0) }
                    ))

                    Toggle(isOn: Binding(
                        get: { store.sentrySoundEnabled },
                        set: {
                            CharmHaptics.shared.selection()
                            store.updateSentry(soundSentry: $0)
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sound Sentry")
                            Text("Alerts on knocks, alarms, cries & breaking glass")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button {
                        CharmHaptics.shared.warning()
                        store.testSentryAlarm()
                    } label: {
                        Label("Sound Warning Chime", systemImage: "bell.and.waves.left.and.right.fill")
                    }
                }

                if !store.sentryEvents.isEmpty {
                    Section {
                        ForEach(store.sentryEvents) { ev in
                            SentryEventRow(ev: ev) {
                                dismiss()
                                store.onRequestSwitchTab?("darkroom")
                            }
                        }
                        Button("Clear History", role: .destructive) {
                            CharmHaptics.shared.light()
                            store.clearSentryEvents()
                        }
                    } header: {
                        Text("Recent Alerts (\(store.sentryDetections))")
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

private struct SentryEventRow: View {
    let ev: NativeSentryEvent
    let onTap: () -> Void

    @State private var thumb: UIImage? = nil

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                    if let img = thumb {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipped()
                    } else {
                        Image(systemName: "shield.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange.opacity(0.75))
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(ev.reason.isEmpty ? "Motion Detected" : ev.reason)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Date(timeIntervalSince1970: TimeInterval(ev.ts)).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: ev.photoId) {
            let pid = ev.photoId
            guard !pid.isEmpty else { return }
            let loaded: UIImage? = await Task.detached(priority: .utility) {
                if let (d, _) = PhonePhotoVault.shared.fileData(id: pid, kind: "thumb") {
                    return UIImage(data: d)
                }
                return nil
            }.value
            guard !Task.isCancelled else { return }
            self.thumb = loaded
        }
    }
}

// MARK: - Native Camera & Puck Settings Sheet
struct NativeCameraSettingsSheet: View {
    @ObservedObject var store: CharmNativeStore
    @Environment(\.dismiss) private var dismiss
    @State private var hostDraft: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Puck Connection") {
                    LabeledContent("Status") {
                        Text(store.connected ? "Connected" : (store.demoOn ? "Demo Optics" : "Disconnected"))
                            .foregroundStyle(store.connected ? .green : .secondary)
                    }
                    if store.connected {
                        LabeledContent("Live Speed", value: "\(Int(store.measuredFps.rounded())) fps")
                        LabeledContent("Address", value: store.ipAddress)
                        if store.chipTempC > 1 {
                            LabeledContent("Temperature", value: String(format: "%.1f °C", store.chipTempC))
                        }
                    }

                    HStack {
                        TextField("http://192.168.4.1", text: $hostDraft)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save") {
                            CharmHaptics.shared.light()
                            store.setEspHost(hostDraft)
                        }
                        .disabled(hostDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section("Camera Preferences") {
                    Toggle("Shutter Chime", isOn: Binding(
                        get: { store.chimeOn },
                        set: { CharmHaptics.shared.light(); store.setChime($0) }
                    ))
                    Toggle("Demo Optics Mode", isOn: Binding(
                        get: { store.demoOn },
                        set: { CharmHaptics.shared.light(); store.setDemoMode($0) }
                    ))
                    Toggle("Doorbell Button Rings Phone", isOn: Binding(
                        get: { store.intercomButtonMode },
                        set: { CharmHaptics.shared.light(); store.setIntercomButtonMode($0) }
                    ))
                }

                Section("Storage on iPhone") {
                    LabeledContent("Photos & Videos", value: String(format: "%.1f MB", store.capturesUsedMb))
                    LabeledContent("Music Library", value: String(format: "%.1f MB", store.musicUsedMb))
                    LabeledContent("Voice Notes", value: String(format: "%.1f MB", store.lecturesUsedMb))
                    LabeledContent("Puck Storage", value: store.storageMode == "microsd" ? "MicroSD Card" : "Phone Vault")
                }
            }
            .navigationTitle("Camera Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { hostDraft = store.espHost }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
