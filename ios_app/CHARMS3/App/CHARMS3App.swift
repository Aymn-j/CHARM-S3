import SwiftUI

@main
struct CHARMS3App: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CharmDiagnostics.shared.start()
        CharmLocalHTTPServer.shared.start()
        CharmStudioRouter.shared.startBackgroundEngines()
        SentryNotificationManager.shared.configure()
        WatchBridgeManager.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color(red: 0.024, green: 0.047, blue: 0.102)
                    .ignoresSafeArea()
                StudioWebView()
                    .ignoresSafeArea()
            }
            .preferredColorScheme(.dark)
            .tint(Color(red: 0.376, green: 0.722, blue: 1.0))
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    CharmLocalHTTPServer.shared.recoverForForeground()
                    CharmStudioRouter.shared.resumeStreamFromForeground()
                } else if phase == .background {
                    CharmStudioRouter.shared.pauseStreamForBackground()
                }
            }
        }
    }
}
