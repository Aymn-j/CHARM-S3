import SwiftUI

struct WatchAudioView: View {
    @EnvironmentObject private var client: WatchSessionClient
    @Environment(\.scenePhase) private var scenePhase
    let isActivePage: Bool

    @State private var crownVol: Double = 78.0
    @State private var eqPhase: Double = 0.0
    @FocusState private var crownFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let isLarge = geo.size.width >= 190
            let fg: Color = client.nightVisionRed ? Color(red: 1.0, green: 0.34, blue: 0.30) : .white

            ZStack(alignment: .trailing) {
                VStack(spacing: isLarge ? 7 : 4) {
                    // Track Title + Live Animated Equalizer + Speaker Target Pill
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            if client.spkPlaying {
                                HStack(spacing: 2) {
                                    ForEach(0..<4, id: \.self) { i in
                                        let h = 4.0 + 9.0 * abs(sin(eqPhase + Double(i) * 1.15))
                                        Capsule()
                                            .fill(client.accentColor)
                                            .frame(width: 2.5, height: h)
                                    }
                                }
                                .frame(height: 14)
                            }
                            Text(client.spkTitle.isEmpty ? "Ready to Play" : client.spkTitle)
                                .font(.system(size: isLarge ? 13.5 : 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(fg)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)

                        HStack(spacing: 5) {
                            Button {
                                client.toggleOutputTarget()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: client.spkTarget == "esp" ? "hifispeaker.fill" : "iphone")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(client.spkTarget == "esp" ? "CHARM" : "iPhone")
                                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                                }
                                .foregroundStyle(client.spkTarget == "esp" ? client.accentColor : fg.opacity(0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if client.quranStreak > 0 || client.quranTodayPct > 0 {
                                HStack(spacing: 3) {
                                    Image(systemName: "flame.fill")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(client.nightVisionRed ? .red : .orange)
                                    Text("\(client.quranStreak)d · \(client.quranTodayPct)%")
                                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(fg.opacity(0.8))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }
                    }

                    // Apple Music-Style Transport (Double-Tap = Play/Pause!)
                    HStack(spacing: isLarge ? 14 : 10) {
                        Button {
                            client.skipTrack(delta: -1)
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: isLarge ? 14 : 12, weight: .semibold))
                                .foregroundStyle(fg)
                                .frame(width: isLarge ? 36 : 30, height: isLarge ? 36 : 30)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            client.togglePlayPause()
                        } label: {
                            Image(systemName: client.spkPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isLarge ? 18 : 15, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: isLarge ? 48 : 40, height: isLarge ? 48 : 40)
                                .background(Circle().fill(fg))
                        }
                        .buttonStyle(.plain)
                        .watchPrimaryDoubleTap()

                        Button {
                            client.skipTrack(delta: 1)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: isLarge ? 14 : 12, weight: .semibold))
                                .foregroundStyle(fg)
                                .frame(width: isLarge ? 36 : 30, height: isLarge ? 36 : 30)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }

                    // Crown Volume Readout
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(client.accentColor)
                        Text("\(Int(crownVol.rounded()))%")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(fg.opacity(0.9))
                        Text("· Turn Crown")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    // 2x2 Quick Quran & Live Radio Grid (fits cleanly from 40mm SE to 49mm Ultra!)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        quickChip("Makkah", icon: "dot.radiowaves.left.and.right", tint: client.nightVisionRed ? .red : .green, fg: fg, isLarge: isLarge) {
                            client.playMakkahLive()
                        }
                        quickChip("Kahf", icon: "book.fill", tint: client.accentColor, fg: fg, isLarge: isLarge) {
                            client.playQuickSurah(18)
                        }
                        quickChip("Mulk", icon: "moon.stars.fill", tint: client.nightVisionRed ? .red : .indigo, fg: fg, isLarge: isLarge) {
                            client.playQuickSurah(67)
                        }
                        quickChip("Stop", icon: "stop.fill", tint: .red, fg: fg, isLarge: isLarge) {
                            client.stopSpeaker()
                        }
                    }
                }
                .padding(.top, isLarge ? 22 : 16)
                .padding(.bottom, isLarge ? 12 : 8)
                .padding(.horizontal, 6)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

                // Right-Edge Crown Volume Pill Bar
                VStack {
                    Spacer()
                    ZStack(alignment: .bottom) {
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 4, height: isLarge ? 80 : 62)
                        Capsule()
                            .fill(client.accentColor)
                            .frame(width: 4, height: max(4, (isLarge ? 80 : 62) * CGFloat(crownVol / 100.0)))
                    }
                    Spacer()
                }
                .padding(.trailing, 2)
                .allowsHitTesting(false)
            }
        }
        .focusable(isActivePage)
        .focused($crownFocused)
        .digitalCrownRotation(
            $crownVol,
            from: 0.0,
            through: 100.0,
            by: 2.0,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: isActivePage) { _, active in
            crownFocused = active
        }
        .onChange(of: crownVol) { _, val in
            guard isActivePage else { return }
            let iv = Int(val.rounded())
            if iv != client.spkVolume {
                client.scheduleVolume(iv)
            }
        }
        .onChange(of: client.spkVolume) { _, externalVol in
            if abs(Int(crownVol.rounded()) - externalVol) >= 2 {
                crownVol = Double(externalVol)
            }
        }
        .onAppear {
            crownFocused = isActivePage
            crownVol = Double(client.spkVolume)
        }
        .task(id: "\(isActivePage)-\(client.spkPlaying)-\(scenePhase == .active)") {
            guard isActivePage && client.spkPlaying && scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        eqPhase += 0.65
                    }
                }
            }
        }
    }

    private func quickChip(_ title: String, icon: String, tint: Color, fg: Color, isLarge: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: isLarge ? 12 : 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: isLarge ? 9 : 8, weight: .semibold, design: .rounded))
                    .foregroundStyle(fg)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, isLarge ? 7 : 5)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
