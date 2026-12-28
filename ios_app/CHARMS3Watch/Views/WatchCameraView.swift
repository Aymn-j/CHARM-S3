import SwiftUI
import WatchKit

struct WatchCameraView: View {
    @EnvironmentObject private var client: WatchSessionClient
    @Environment(\.scenePhase) private var scenePhase
    let isActivePage: Bool

    @State private var timer3s: Bool = false
    @State private var countdown: Int = 0
    @State private var shutterFlash: Bool = false
    @State private var crownIdx: Double = 0
    @State private var showLookHud: Bool = false
    @State private var lookHideWork: DispatchWorkItem?
    @State private var countdownTask: Task<Void, Never>? = nil
    @FocusState private var crownFocused: Bool

    private var activeLookLabel: String {
        WatchSessionClient.filmOptions.first(where: { $0.id == client.preset })?.label ?? "Pixel HDR+"
    }

    var body: some View {
        GeometryReader { geo in
            // Adapts gracefully from 40mm SE up to 49mm Apple Watch Ultra 3!
            let isLarge = geo.size.width >= 190
            let shutterOuter: CGFloat = isLarge ? 62 : 52
            let shutterInner: CGFloat = isLarge ? 50 : 40
            let sideBtnSize: CGFloat = isLarge ? 40 : 32
            let fgAccent: Color = client.nightVisionRed ? Color(red: 1.0, green: 0.25, blue: 0.22) : .white

            ZStack {
                Color(red: 0.02, green: 0.035, blue: 0.08).ignoresSafeArea()

                if let img = client.liveThumb {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                        .colorMultiply(client.nightVisionRed ? Color(red: 1.0, green: 0.28, blue: 0.24) : .white)
                        .overlay(
                            LinearGradient(
                                colors: [Color.black.opacity(0.55), .clear, Color.black.opacity(0.72)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .ignoresSafeArea()
                        )
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: isLarge ? 38 : 30, weight: .light))
                            .foregroundStyle(fgAccent.opacity(0.32))
                        Text(client.isPhoneReachable ? "Ready" : "Open iPhone App")
                            .font(.system(size: isLarge ? 12 : 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(fgAccent.opacity(0.55))
                    }
                }

                if shutterFlash {
                    (client.nightVisionRed ? Color.red.opacity(0.45) : Color.white.opacity(0.45))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                if countdown > 0 {
                    Text("\(countdown)")
                        .font(.system(size: isLarge ? 64 : 52, weight: .bold, design: .rounded))
                        .foregroundStyle(client.nightVisionRed ? .red : .yellow)
                        .shadow(color: .black.opacity(0.85), radius: 8)
                }

                if showLookHud {
                    VStack {
                        Spacer()
                        Text(activeLookLabel)
                            .font(.system(size: isLarge ? 13 : 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(fgAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(fgAccent.opacity(0.32), lineWidth: 0.8))
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                VStack {
                    HStack {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(client.nightVisionRed ? Color.red : (client.espConnected ? Color.green : (client.demoOn ? Color.cyan : Color.gray)))
                                .frame(width: 6, height: 6)
                            Text(client.connectionBadge)
                                .font(.system(size: isLarge ? 11 : 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(fgAccent)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())

                        Spacer()

                        Button {
                            timer3s.toggle()
                            WKInterfaceDevice.current().play(.click)
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "timer")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(timer3s ? "3s" : "Off")
                                    .font(.system(size: isLarge ? 11 : 10, weight: .bold, design: .rounded))
                            }
                            .foregroundStyle(timer3s ? (client.nightVisionRed ? .red : .yellow) : fgAccent.opacity(0.8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 28)

                    Spacer()

                    HStack(alignment: .center, spacing: isLarge ? 16 : 12) {
                        // Video Record Toggle
                        Button {
                            client.toggleVideo()
                        } label: {
                            Image(systemName: client.videoActive ? "stop.fill" : "video.fill")
                                .font(.system(size: isLarge ? 15 : 13, weight: .semibold))
                                .foregroundStyle(client.videoActive ? .white : .red)
                                .frame(width: sideBtnSize, height: sideBtnSize)
                                .background(
                                    Circle().fill(client.videoActive ? Color.red : Color.white.opacity(0.14))
                                )
                        }
                        .buttonStyle(.plain)

                        // Concentric Shutter (Supports Hands-Free Apple Watch Double-Tap!)
                        Button {
                            fireShutter()
                        } label: {
                            ZStack {
                                Circle()
                                    .strokeBorder(fgAccent, lineWidth: 3)
                                    .frame(width: shutterOuter, height: shutterOuter)
                                Circle()
                                    .fill(client.busyShutter ? fgAccent.opacity(0.5) : fgAccent)
                                    .frame(width: shutterInner, height: shutterInner)
                                    .scaleEffect(client.busyShutter ? 0.86 : 1.0)
                                    .animation(.spring(response: 0.22, dampingFraction: 0.7), value: client.busyShutter)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(countdown > 0 || client.busyShutter)
                        .watchPrimaryDoubleTap()

                        // Cycle Film Look (Also controlled smoothly via Digital Crown!)
                        Button {
                            let opts = WatchSessionClient.filmOptions
                            let next = (Int(crownIdx.rounded()) + 1) % opts.count
                            crownIdx = Double(next)
                            client.schedulePresetChange(opts[next].id)
                            WKInterfaceDevice.current().play(.click)
                            flashLookHud()
                        } label: {
                            Image(systemName: "camera.filters")
                                .font(.system(size: isLarge ? 15 : 13, weight: .semibold))
                                .foregroundStyle(client.accentColor)
                                .frame(width: sideBtnSize, height: sideBtnSize)
                                .background(Circle().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .focusable(isActivePage)
        .focused($crownFocused)
        .digitalCrownRotation(
            $crownIdx,
            from: 0.0,
            through: Double(max(0, WatchSessionClient.filmOptions.count - 1)),
            by: 1.0,
            sensitivity: .low,
            isContinuous: true,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: isActivePage) { _, active in
            crownFocused = active
            if !active {
                countdownTask?.cancel()
                countdownTask = nil
                countdown = 0
            }
        }
        .onChange(of: client.preset) { _, newPreset in
            if let idx = WatchSessionClient.filmOptions.firstIndex(where: { $0.id == newPreset }),
               Int(crownIdx.rounded()) != idx {
                crownIdx = Double(idx)
            }
        }
        .onDisappear {
            countdownTask?.cancel()
            countdownTask = nil
            countdown = 0
            lookHideWork?.cancel()
        }
        .onChange(of: crownIdx) { _, val in
            guard isActivePage else { return }
            let opts = WatchSessionClient.filmOptions
            let idx = max(0, min(opts.count - 1, Int(val.rounded())))
            if opts[idx].id != client.preset {
                client.schedulePresetChange(opts[idx].id)
                flashLookHud()
            }
        }
        .onAppear {
            crownFocused = isActivePage
            if let idx = WatchSessionClient.filmOptions.firstIndex(where: { $0.id == client.preset }) {
                crownIdx = Double(idx)
            }
        }
        .task(id: "\(isActivePage)-\(scenePhase == .active)") {
            guard isActivePage && scenePhase == .active else { return }
            while !Task.isCancelled {
                client.requestLiveThumb()
                try? await Task.sleep(nanoseconds: 650_000_000)
            }
        }
    }

    private func flashLookHud() {
        withAnimation(.easeOut(duration: 0.15)) { showLookHud = true }
        lookHideWork?.cancel()
        let w = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) { showLookHud = false }
        }
        lookHideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }

    private func fireShutter() {
        if !timer3s {
            triggerImmediateSnap()
            return
        }
        countdownTask?.cancel()
        countdown = 3
        WKInterfaceDevice.current().play(.click)
        countdownTask = Task {
            for step in [2, 1] {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    countdown = step
                    WKInterfaceDevice.current().play(.click)
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                countdown = 0
                countdownTask = nil
                triggerImmediateSnap()
            }
        }
    }

    private func triggerImmediateSnap() {
        shutterFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            shutterFlash = false
        }
        client.triggerSnap()
    }
}
