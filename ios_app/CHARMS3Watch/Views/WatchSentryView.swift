import SwiftUI

struct WatchSentryView: View {
    @EnvironmentObject private var client: WatchSessionClient

    private var ringColor: Color {
        if client.nightVisionRed {
            return client.sentryArmed ? Color(red: 1.0, green: 0.24, blue: 0.20) : Color.red.opacity(0.28)
        }
        return client.sentryArmed ? Color(red: 0.22, green: 0.85, blue: 0.62) : Color.white.opacity(0.24)
    }

    var body: some View {
        GeometryReader { geo in
            let isLarge = geo.size.width >= 190
            let ringDim: CGFloat = isLarge ? 100 : 80
            let fg: Color = client.nightVisionRed ? Color(red: 1.0, green: 0.34, blue: 0.30) : .white

            ScrollView {
                VStack(spacing: isLarge ? 11 : 8) {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.12), lineWidth: isLarge ? 9 : 7)
                            .frame(width: ringDim, height: ringDim)
                        Circle()
                            .trim(from: 0, to: client.sentryArmed ? 1.0 : 0.18)
                            .stroke(
                                ringColor,
                                style: StrokeStyle(lineWidth: isLarge ? 9 : 7, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .frame(width: ringDim, height: ringDim)
                            .shadow(color: client.sentryArmed ? ringColor.opacity(0.55) : .clear, radius: 10)
                            .animation(.spring(response: 0.4, dampingFraction: 0.75), value: client.sentryArmed)

                        VStack(spacing: 2) {
                            Image(systemName: client.sentryArmed ? "shield.checkered" : "shield.slash")
                                .font(.system(size: isLarge ? 26 : 20, weight: .semibold))
                                .foregroundStyle(client.sentryArmed ? ringColor : fg.opacity(0.6))
                            Text(client.sentryArmed ? "ARMED" : "OFF")
                                .font(.system(size: isLarge ? 11 : 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(fg.opacity(0.9))
                        }
                    }
                    .padding(.top, 4)

                    VStack(spacing: 2) {
                        Text(client.sentryDetections == 0 ? "No alerts yet" : "\(client.sentryDetections) alert\(client.sentryDetections == 1 ? "" : "s")")
                            .font(.system(size: isLarge ? 13 : 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(fg)
                        if !client.sentryLastReason.isEmpty {
                            Text(client.sentryLastReason)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Button {
                        client.toggleSentry()
                    } label: {
                        Text(client.sentryArmed ? "Disarm Guard" : "Arm Guard")
                            .font(.system(size: isLarge ? 14 : 12.5, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, isLarge ? 9 : 7)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(client.sentryArmed ? .red : (client.nightVisionRed ? .red : .green))
                    .watchPrimaryDoubleTap()

                    Button {
                        client.triggerAlarm()
                    } label: {
                        Label("Play Alert", systemImage: "bell.and.waves.left.and.right.fill")
                            .font(.system(size: isLarge ? 13 : 11.5, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(client.nightVisionRed ? .red : .orange)
                }
                .padding(.top, 26)
                .padding(.bottom, 18)
                .padding(.horizontal, 6)
            }
        }
    }
}
