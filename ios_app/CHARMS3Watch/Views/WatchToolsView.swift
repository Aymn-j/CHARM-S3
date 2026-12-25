import SwiftUI
import WatchKit

struct WatchToolsView: View {
    @EnvironmentObject private var client: WatchSessionClient
    @State private var fillLightMode: Int = 0 // 0 = off, 1 = Pure White, 2 = Warm Amber

    private var irPct: Int {
        Int((Double(client.irPwm) / 255.0 * 100.0).rounded())
    }

    var body: some View {
        let fg: Color = client.nightVisionRed ? Color(red: 1.0, green: 0.34, blue: 0.30) : .white

        ScrollView {
            VStack(spacing: 8) {
                // Big Tactile Voice Note Recorder (Supports Hands-Free Double-Tap!)
                Button {
                    client.toggleVoiceNote()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: client.lectureRecording ? "stop.circle.fill" : "mic.fill")
                            .font(.system(size: 18, weight: .bold))
                        Text(client.lectureRecording ? "Stop Note" : "Voice Note")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(client.lectureRecording ? Color.red : Color.red.opacity(0.32))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.75), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .watchPrimaryDoubleTap()
                .padding(.top, 2)

                // Row 1: IR Night Light + Wrist Studio Fill Light (3,000-nit Ultra 3 Torch!)
                HStack(spacing: 6) {
                    toolTile(
                        title: irPct == 0 ? "IR Off" : "IR \(irPct)%",
                        icon: "sun.max.fill",
                        active: client.irPwm > 0,
                        tint: client.nightVisionRed ? .red : .purple,
                        fg: fg
                    ) {
                        client.cycleIrLight()
                    }
                    toolTile(
                        title: "Fill Light",
                        icon: "flashlight.on.fill",
                        active: fillLightMode > 0,
                        tint: .yellow,
                        fg: fg
                    ) {
                        WKInterfaceDevice.current().play(.click)
                        fillLightMode = 1
                    }
                }

                // Row 2: Ultra Night-Red Mode + Shutter Sound
                HStack(spacing: 6) {
                    toolTile(
                        title: client.nightVisionRed ? "Red On" : "Night Red",
                        icon: "eye.fill",
                        active: client.nightVisionRed,
                        tint: .red,
                        fg: fg
                    ) {
                        WKInterfaceDevice.current().play(.click)
                        withAnimation(.easeInOut(duration: 0.25)) {
                            client.nightVisionRed.toggle()
                        }
                    }
                    toolTile(
                        title: client.chimeEnabled ? "Click On" : "Muted",
                        icon: client.chimeEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                        active: client.chimeEnabled,
                        tint: client.accentColor,
                        fg: fg
                    ) {
                        client.toggleChime()
                    }
                }

                // Row 3: SOS Alert + ESP32 Health Pill
                HStack(spacing: 6) {
                    toolTile(
                        title: "SOS Alert",
                        icon: "exclamationmark.triangle.fill",
                        active: false,
                        tint: client.nightVisionRed ? .red : .orange,
                        fg: fg
                    ) {
                        client.triggerAlarm()
                    }
                    VStack(spacing: 3) {
                        Image(systemName: "cpu")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(client.nightVisionRed ? .red : (client.espConnected ? .green : .gray))
                        Text(client.chipTempC > 1.0 ? "\(Int(client.chipTempC.rounded()))°C" : client.connectionBadge)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(fg)
                        Text("\(client.photosCount) photos")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.top, 26)
            .padding(.bottom, 18)
            .padding(.horizontal, 6)
        }
        .fullScreenCover(isPresented: Binding(
            get: { fillLightMode > 0 },
            set: { if !$0 { fillLightMode = 0 } }
        )) {
            ZStack {
                (fillLightMode == 1 ? Color.white : Color(red: 1.0, green: 0.78, blue: 0.45))
                    .ignoresSafeArea()
                VStack {
                    Spacer()
                    Text(fillLightMode == 1 ? "Studio White · Tap for Warm" : "Warm Amber · Tap to Close")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.black.opacity(0.65))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.10), in: Capsule())
                        .padding(.bottom, 16)
                }
            }
            .onTapGesture {
                WKInterfaceDevice.current().play(.click)
                if fillLightMode == 1 { fillLightMode = 2 }
                else { fillLightMode = 0 }
            }
        }
    }

    private func toolTile(title: String, icon: String, active: Bool, tint: Color, fg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? tint : fg.opacity(0.75))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(fg)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(active ? tint.opacity(0.24) : Color.white.opacity(0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.65) : Color.white.opacity(0.1), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }
}
