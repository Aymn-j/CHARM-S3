import SwiftUI

@main
struct CHARMS3WatchApp: App {
    @StateObject private var client = WatchSessionClient.shared

    var body: some Scene {
        WindowGroup {
            WatchRootTabView()
                .environmentObject(client)
                .tint(Color(red: 0.376, green: 0.722, blue: 1.0))
        }
    }
}
