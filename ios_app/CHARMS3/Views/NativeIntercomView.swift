import SwiftUI
import UIKit

/// 100% Native iOS 26 Liquid Glass Full-Screen Intercom Call Screen.
/// Opens immediately on doorbell notification tap (zero WebView wait), renders a 60 Hz
/// audio-reactive Liquid Glass voice orb driven directly by `IntercomAudioEngine`,
/// and supports both Press-and-Hold Walkie-Talkie and Hands-Free Lock modes.
struct NativeIntercomView: View {
    @ObservedObject var store: CharmNativeStore
    var autoAnswer: Bool = false
    var onDismiss: () -> Void

    @State private var isConnecting: Bool = false
    @State private var handsFreeLocked: Bool = false
    @State private var isHoldingTalk: Bool = false
    @GestureState private var isPressingTalk: Bool = false
    @State private var liveRx: Double = 0.0
    @State private var liveTx: Double = 0.0
    @State private var callStartedAt: Date? = nil
    @State private var callSeconds: Int = 0
    @State private var meterTask: Task<Void, Never>? = nil
    @State private var connectTask: Task<Void, Never>? = nil

    private var activeLevel: Double {
        store.intercomTalking ? liveTx : liveRx
    }

    private var accentColor: Color {
        if store.intercomTalking { return Color(red: 0.30, green: 0.68, blue: 1.0) }
        if store.intercomActive { return Color(red: 0.20, green: 0.84, blue: 0.56) }
        if store.intercomRinging { return Color.orange }
        return Color(red: 0.36, green: 0.64, blue: 1.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Header Bar
            CharmGlassContainer(spacing: 12) {
                HStack {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 8, height: 8)
                            .shadow(color: accentColor.opacity(0.85), radius: 6)
                        Text(statusHeaderTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .charmCapsuleGlass()

                    Spacer()

                    Button {
                        CharmHaptics.shared.light()
                        closeScreen()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .charmCircleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            Spacer(minLength: 18)

            // Title + Call Timer
            VStack(spacing: 8) {
                Text("CHARM Intercom")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.white)

                if store.intercomActive {
                    Text(formatCallDuration(callSeconds))
                        .font(.title3.weight(.medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.78))
                        .contentTransition(.numericText())
                        .animation(.snappy, value: callSeconds)
                } else {
                    Text(store.intercomRinging ? "Someone pressed the doorbell" : (store.connected ? "Two-way live voice ready" : "Connect to CHARM Wi-Fi"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 20)

            // Live Audio-Reactive Liquid Glass Voice Orb
            voiceOrb
                .frame(width: 240, height: 240)

            Spacer(minLength: 20)

            // Status Guidance Pill
            Text(guidanceText)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.84))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .charmCapsuleGlass()
                .padding(.horizontal, 20)
                .animation(.snappy, value: guidanceText)

            Spacer(minLength: 20)

            // Bottom Call Controls
            if store.intercomActive {
                activeCallControls
            } else {
                idleCallControls
            }
        }
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ambientBackdrop
                .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if let msg = store.toastMessage, !msg.isEmpty {
                Text(msg)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .charmCapsuleGlass(tint: Color.red.opacity(0.32))
                    .padding(.top, 68)
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: store.toastMessage)
        .preferredColorScheme(.dark)
        .onAppear {
            if store.intercomActive { startMeterLoop() }
            if autoAnswer && !store.intercomActive {
                connectCall()
            }
        }
        .onChange(of: store.intercomActive) { _, active in
            if active {
                startMeterLoop()
            } else {
                meterTask?.cancel()
                meterTask = nil
                liveRx = 0
                liveTx = 0
                callStartedAt = nil
                callSeconds = 0
            }
        }
        .onDisappear {
            connectTask?.cancel()
            connectTask = nil
            meterTask?.cancel()
            meterTask = nil
            if store.intercomActive || isConnecting {
                Task { await store.stopIntercom() }
            }
        }
    }

    // MARK: - Ambient Backdrop (strictly clipped to screen geometry!)
    private var ambientBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.02, green: 0.035, blue: 0.08)

                if let snap = store.liveFrame ?? store.latestThumbImage {
                    let showLiveVideo = store.intercomActive && store.liveFrame != nil && (store.rssi == 0 || store.rssi > -78)
                    Image(uiImage: snap)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: showLiveVideo ? 4 : 50)
                        .saturation(showLiveVideo ? 1.05 : 1.2)
                        .opacity(showLiveVideo ? 0.56 : 0.30)
                        .animation(.easeInOut(duration: 0.3), value: showLiveVideo)
                }

                // Subtle contrast vignette so call controls stay sharp over live video
                LinearGradient(
                    colors: [Color.black.opacity(0.45), Color.black.opacity(0.18), Color.black.opacity(0.58)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [
                        accentColor.opacity(0.30 + activeLevel * 0.24),
                        accentColor.opacity(0.06),
                        .clear
                    ],
                    center: .center,
                    startRadius: 20,
                    endRadius: 340
                )
                .animation(.easeOut(duration: 0.22), value: accentColor)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: - Audio-Reactive Voice Orb
    private var voiceOrb: some View {
        let energy = min(1.0, max(0.0, activeLevel))
        return ZStack {
            // Outer reactive ripple ring
            Circle()
                .strokeBorder(accentColor.opacity(0.28 + energy * 0.42), lineWidth: 2)
                .frame(width: 210 + CGFloat(energy) * 32, height: 210 + CGFloat(energy) * 32)
                .animation(.spring(duration: 0.16, bounce: 0.2), value: energy)

            // Middle reactive ripple ring
            Circle()
                .fill(accentColor.opacity(0.14 + energy * 0.20))
                .frame(width: 162 + CGFloat(energy) * 24, height: 162 + CGFloat(energy) * 24)
                .animation(.spring(duration: 0.14, bounce: 0.25), value: energy)

            // Center Liquid Glass Medallion
            ZStack {
                if store.intercomTalking {
                    Image(systemName: "waveform")
                        .font(.system(size: 46, weight: .semibold))
                        .foregroundStyle(.white)
                        .symbolEffect(.variableColor.iterative, isActive: true)
                } else if store.intercomActive {
                    Image(systemName: "ear.and.waveform")
                        .font(.system(size: 44, weight: .medium))
                        .foregroundStyle(.white)
                        .symbolEffect(.pulse, isActive: liveRx > 0.08)
                } else if store.intercomRinging {
                    Image(systemName: "bell.and.waves.left.and.right.fill")
                        .font(.system(size: 46, weight: .semibold))
                        .foregroundStyle(.orange)
                        .symbolEffect(.pulse, options: .repeating, isActive: true)
                } else {
                    Image(systemName: "phone.fill")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
            .frame(width: 122, height: 122)
            .charmCircleGlass(tint: accentColor.opacity(0.32))
        }
    }

    // MARK: - Active Call Controls (Push-to-Talk + Hands-Free + Ring + End)
    private var activeCallControls: some View {
        let talkActive = store.intercomTalking
        let talkFill = Color(red: 0.20, green: 0.56, blue: 1.0)
        return VStack(spacing: 22) {
            // Hero Hold-to-Talk Liquid Glass Orb Button (fixed centered geometry so icon NEVER jumps on iOS 26!)
            ZStack {
                // Static outer glass disk (no dynamic tint mutation inside GlassEffectContainer!)
                Circle()
                    .fill(.clear)
                    .frame(width: 118, height: 118)
                    .charmCircleGlass(interactive: true)

                // Smooth animated glow fill overlay decoupled from Liquid Glass layout pass
                Circle()
                    .fill(talkActive ? talkFill.opacity(0.68) : Color.white.opacity(0.06))
                    .frame(width: 118, height: 118)
                    .overlay {
                        Circle()
                            .strokeBorder(talkActive ? Color.white.opacity(0.42) : Color.white.opacity(0.14), lineWidth: talkActive ? 1.5 : 0.75)
                    }
                    .animation(.easeInOut(duration: 0.20), value: talkActive)

                // Strictly centered icon + caption with fixed frames
                VStack(spacing: 6) {
                    Image(systemName: talkActive ? "mic.fill" : "mic")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40, alignment: .center)
                    Text(handsFreeLocked ? "Speaking" : (isHoldingTalk ? "Speaking" : "Hold to Talk"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                        .frame(width: 96, height: 16, alignment: .center)
                }
                .frame(width: 118, height: 118, alignment: .center)
                .allowsHitTesting(false)
            }
            .frame(width: 118, height: 118)
            .scaleEffect(talkActive ? 1.05 : 1.0)
            .animation(.spring(duration: 0.22, bounce: 0.26), value: talkActive)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressingTalk) { _, state, _ in
                        state = true
                    }
                    .onChanged { _ in
                        guard !handsFreeLocked else { return }
                        if !isHoldingTalk {
                            isHoldingTalk = true
                            CharmHaptics.shared.medium()
                            store.setIntercomTalking(true)
                        }
                    }
                    .onEnded { _ in
                        releaseHoldTalkIfNeeded()
                    }
            )
            .onChange(of: isPressingTalk) { _, pressing in
                if !pressing {
                    releaseHoldTalkIfNeeded()
                }
            }

            // Secondary Row: Ring Chime | End Call | Hands-Free Lock
            CharmGlassContainer(spacing: 24) {
                HStack(spacing: 28) {
                    // Ring Puck Chime
                    VStack(spacing: 6) {
                        Button {
                            Task { await store.ringIntercomDoorbell() }
                        } label: {
                            Image(systemName: "bell.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 60, height: 60)
                                .charmCircleGlass(interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                        Text("Chime")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }

                    // End Call (Prominent Red Glass)
                    VStack(spacing: 6) {
                        Button {
                            CharmHaptics.shared.heavy()
                            endCallAndClose()
                        } label: {
                            Image(systemName: "phone.down.fill")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 68, height: 68)
                                .charmCircleGlass(tint: .red.opacity(0.85), interactive: true)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                        Text("End")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }

                    // Hands-Free Talk Lock (static glass + decoupled tint overlay so no jump!)
                    VStack(spacing: 6) {
                        Button {
                            CharmHaptics.shared.medium()
                            handsFreeLocked.toggle()
                            isHoldingTalk = false
                            store.setIntercomTalking(handsFreeLocked)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(.clear)
                                    .frame(width: 60, height: 60)
                                    .charmCircleGlass(interactive: true)
                                Circle()
                                    .fill(handsFreeLocked ? Color.blue.opacity(0.62) : Color.clear)
                                    .frame(width: 60, height: 60)
                                    .animation(.easeInOut(duration: 0.18), value: handsFreeLocked)
                                Image(systemName: handsFreeLocked ? "lock.fill" : "lock.open")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28, alignment: .center)
                            }
                            .frame(width: 60, height: 60)
                        }
                        .buttonStyle(CharmInteractiveButtonStyle())
                        Text(handsFreeLocked ? "Locked" : "Hands-Free")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Idle / Incoming Ring Controls
    private var idleCallControls: some View {
        CharmGlassContainer(spacing: 14) {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    if store.intercomRinging {
                        Button {
                            CharmHaptics.shared.medium()
                            Task {
                                await store.stopIntercom()
                                onDismiss()
                            }
                        } label: {
                            Label("Decline", systemImage: "phone.down.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 56)
                        }
                        .charmGlassButton(prominent: true, tint: .red)
                    }

                    Button {
                        connectCall()
                    } label: {
                        HStack(spacing: 10) {
                            if isConnecting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "phone.fill")
                            }
                            Text(store.intercomRinging ? "Answer" : (isConnecting ? "Connecting…" : "Start Intercom"))
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                    }
                    .charmGlassButton(prominent: true, tint: .green)
                    .disabled(isConnecting || !store.connected)
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await store.ringIntercomDoorbell() }
                    } label: {
                        Label("Ring Chime", systemImage: "bell.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .charmCapsuleGlass(interactive: true)
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                    .disabled(!store.connected)

                    Button {
                        CharmHaptics.shared.selection()
                        store.setIntercomButtonMode(!store.intercomButtonMode)
                    } label: {
                        Label(
                            store.intercomButtonMode ? "Button: Ring" : "Button: Snap",
                            systemImage: store.intercomButtonMode ? "bell.badge.fill" : "camera.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .charmCapsuleGlass(
                            tint: store.intercomButtonMode ? .orange.opacity(0.32) : nil,
                            interactive: true
                        )
                    }
                    .buttonStyle(CharmInteractiveButtonStyle())
                    .disabled(!store.connected)
                }
            }
        }
        .padding(.horizontal, 22)
    }

    private func releaseHoldTalkIfNeeded() {
        guard !handsFreeLocked, isHoldingTalk else { return }
        isHoldingTalk = false
        CharmHaptics.shared.light()
        store.setIntercomTalking(false)
    }

    // MARK: - Actions & Live Metering
    private func connectCall() {
        guard !isConnecting else { return }
        CharmHaptics.shared.medium()
        isConnecting = true
        connectTask?.cancel()
        connectTask = Task {
            let ok = await store.startIntercom()
            if Task.isCancelled {
                if ok { await store.stopIntercom() }
                return
            }
            isConnecting = false
            if ok {
                CharmHaptics.shared.success()
                callStartedAt = Date()
                callSeconds = 0
                startMeterLoop()
            } else {
                CharmHaptics.shared.error()
            }
        }
    }

    private func endCallAndClose() {
        connectTask?.cancel()
        connectTask = nil
        handsFreeLocked = false
        isHoldingTalk = false
        Task {
            await store.stopIntercom()
            onDismiss()
        }
    }

    private func closeScreen() {
        let wasConnecting = isConnecting
        connectTask?.cancel()
        connectTask = nil
        handsFreeLocked = false
        isHoldingTalk = false
        Task {
            if store.intercomActive || wasConnecting {
                await store.stopIntercom()
            }
            onDismiss()
        }
    }

    private func startMeterLoop() {
        meterTask?.cancel()
        meterTask = Task {
            while !Task.isCancelled {
                let st = IntercomAudioEngine.shared.statusJSON()
                let rx = Double((st["rx_level"] as? Int) ?? 0) / 100.0
                let tx = Double((st["tx_level"] as? Int) ?? 0) / 100.0
                let act = (st["active"] as? Bool) ?? false
                await MainActor.run {
                    self.liveRx = rx
                    self.liveTx = tx
                    if act {
                        if self.callStartedAt == nil { self.callStartedAt = Date() }
                        if let started = self.callStartedAt {
                            self.callSeconds = max(0, Int(Date().timeIntervalSince(started)))
                        }
                    } else {
                        self.callStartedAt = nil
                        self.callSeconds = 0
                    }
                }
                try? await Task.sleep(nanoseconds: 65_000_000) // ~15 Hz smooth meter
            }
        }
    }

    private var statusHeaderTitle: String {
        if store.intercomTalking { return "Speaking" }
        if store.intercomActive { return "Listening" }
        if store.intercomRinging { return "Incoming Ring" }
        return "Intercom"
    }

    private var guidanceText: String {
        if store.intercomTalking {
            return handsFreeLocked ? "Mic open — tap Locked to listen" : "Release button to hear puck"
        }
        if store.intercomActive {
            return "Hearing puck live — hold mic to talk"
        }
        if store.intercomRinging {
            return "Tap Answer to talk live"
        }
        return "Tap Start Intercom to listen & talk"
    }

    private func formatCallDuration(_ sec: Int) -> String {
        String(format: "%02d:%02d", sec / 60, sec % 60)
    }
}
