import SwiftUI

extension View {
    /// Enables hands-free Apple Double-Tap pinch gesture on Apple Watch Ultra 3 / Ultra 2 / Series 9+
    /// while remaining 100% compatible with older Apple Watches running watchOS 10!
    @ViewBuilder
    func watchPrimaryDoubleTap() -> some View {
        if #available(watchOS 11.0, *) {
            self.handGestureShortcut(.primaryAction)
        } else {
            self
        }
    }
}

struct WatchRootTabView: View {
    @EnvironmentObject private var client: WatchSessionClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                WatchCameraView(isActivePage: selectedTab == 0)
                    .tag(0)
                WatchSentryView()
                    .tag(1)
                WatchAudioView(isActivePage: selectedTab == 2)
                    .tag(2)
                WatchToolsView()
                    .tag(3)
            }
            .tabViewStyle(.page)
            .tint(client.accentColor)

            if !client.toastMessage.isEmpty {
                Text(client.toastMessage)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(client.nightVisionRed ? Color(red: 1.0, green: 0.36, blue: 0.32) : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(client.accentColor.opacity(0.35), lineWidth: 0.8))
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                client.refreshStatus()
            }
        }
    }
}
