import Foundation
import UIKit
import UserNotifications

/// Delivers rich local notifications (with intruder JPEG thumbnails + actionable wrist buttons)
/// that iOS automatically mirrors straight onto the user's paired Apple Watch!
final class SentryNotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = SentryNotificationManager()

    static let categoryId = "CHARM_SENTRY_ALERT"
    static let actionAlarm = "CHARM_SENTRY_ALARM"
    static let actionDisarm = "CHARM_SENTRY_DISARM"

    private var configured = false

    private override init() {
        super.init()
    }

    func configure() {
        guard !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let alarmAction = UNNotificationAction(
            identifier: Self.actionAlarm,
            title: "Play Alarm",
            options: []
        )
        let disarmAction = UNNotificationAction(
            identifier: Self.actionDisarm,
            title: "Disarm Guard",
            options: [.destructive]
        )
        let cat = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [alarmAction, disarmAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([cat])
    }

    func requestPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func postIntercomCallAlert() {
        configure()
        let content = UNMutableNotificationContent()
        content.title = "CHARM-S3 Intercom Call"
        content.body = "Someone pressed the call button — open CHARM-S3 to talk live!"
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: "charm_intercom_\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    func postIntruderAlert(reason: String, jpegData: Data) {
        configure()
        let content = UNMutableNotificationContent()
        content.title = "CHARM-S3 Guard Alert"
        content.body = "\(reason) detected"
        content.sound = .default
        content.categoryIdentifier = Self.categoryId

        if let thumbData = makeNotificationThumb(jpegData: jpegData) {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("sentry_alert_\(UUID().uuidString.prefix(8)).jpg")
            do {
                try thumbData.write(to: tmpURL, options: .atomic)
                let att = try UNNotificationAttachment(identifier: "snap", url: tmpURL, options: nil)
                content.attachments = [att]
            } catch {}
        }

        let req = UNNotificationRequest(
            identifier: "charm_sentry_\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func makeNotificationThumb(jpegData: Data) -> Data? {
        guard let img = UIImage(data: jpegData) else { return nil }
        let targetSize = CGSize(width: 360, height: 270)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let scaled = renderer.image { _ in
            img.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return scaled.jpegData(compressionQuality: 0.65)
    }

    // Show banners even while app is open in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // Handle Apple Watch / iPhone notification action taps ("Play Alarm" / "Disarm Guard")
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actId = response.actionIdentifier
        Task {
            if actId == Self.actionAlarm {
                _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "sentry_alarm"])
            } else if actId == Self.actionDisarm {
                _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "sentry_toggle", "enabled": false])
            }
            completionHandler()
        }
    }
}
