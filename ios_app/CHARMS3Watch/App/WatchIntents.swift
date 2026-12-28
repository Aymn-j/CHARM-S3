import AppIntents
import Foundation

@available(watchOS 10.0, *)
struct CharmQuickShutterIntent: AppIntent {
    static var title: LocalizedStringResource = "Take CHARM-S3 Photo"
    static var description = IntentDescription("Snap an instant Quick Shot on your CHARM-S3 camera.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WatchSessionClient.shared.triggerSnapAsync()
        return .result()
    }
}

@available(watchOS 10.0, *)
struct CharmPushToTalkIntent: AppIntent {
    static var title: LocalizedStringResource = "Ring CHARM-S3 Intercom"
    static var description = IntentDescription("Open CHARM-S3 Intercom or send a quick alert from Apple Watch.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await WatchSessionClient.shared.triggerAlarmAsync()
        return .result()
    }
}

@available(watchOS 10.0, *)
struct CharmWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CharmQuickShutterIntent(),
            phrases: ["Snap on \(.applicationName)", "Take photo with \(.applicationName)"],
            shortTitle: "Quick Shot",
            systemImageName: "camera.circle.fill"
        )
        AppShortcut(
            intent: CharmPushToTalkIntent(),
            phrases: ["Intercom on \(.applicationName)", "Ring \(.applicationName)"],
            shortTitle: "Intercom Alert",
            systemImageName: "phone.fill"
        )
    }
}
