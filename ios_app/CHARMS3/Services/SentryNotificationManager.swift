import Foundation
import UIKit
import UserNotifications

/// Delivers rich local notifications (with intruder JPEG thumbnails + actionable wrist buttons
/// + instant tap-to-open Intercom / Darkroom deep-linking even from Lock Screen cold launch!)
/// that iOS automatically mirrors straight onto the user's paired Apple Watch!
final class SentryNotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = SentryNotificationManager()

    static let categoryId = "CHARM_SENTRY_ALERT"
    static let actionAlarm = "CHARM_SENTRY_ALARM"
    static let actionDisarm = "CHARM_SENTRY_DISARM"

    static let categoryIntercom = "CHARM_INTERCOM_CALL"
    static let actionAnswer = "CHARM_INTERCOM_ANSWER"
    static let actionDecline = "CHARM_INTERCOM_DECLINE"

    static let openIntercomNotification = Notification.Name("CharmOpenIntercom")
    static let openDarkroomNotification = Notification.Name("CharmOpenDarkroom")

    private let lock = NSLock()
    private var configured = false
    private var pendingAction: String? = nil

    private override init() {
        super.init()
    }

    func consumePendingAction() -> String? {
        lock.lock()
        let act = pendingAction
        pendingAction = nil
        lock.unlock()
        return act
    }

    func configure() {
        lock.lock()
        if configured { lock.unlock(); return }
        configured = true
        lock.unlock()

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
        let sentryCat = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [alarmAction, disarmAction],
            intentIdentifiers: [],
            options: []
        )

        let answerAction = UNNotificationAction(
            identifier: Self.actionAnswer,
            title: "Answer Call",
            options: [.foreground]
        )
        let declineAction = UNNotificationAction(
            identifier: Self.actionDecline,
            title: "Decline",
            options: [.destructive]
        )
        let intercomCat = UNNotificationCategory(
            identifier: Self.categoryIntercom,
            actions: [answerAction, declineAction],
            intentIdentifiers: [],
            options: []
        )

        center.setNotificationCategories([sentryCat, intercomCat])
    }

    func requestPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func postIntercomCallAlert() {
        configure()
        let content = UNMutableNotificationContent()
        content.title = "CHARM-S3 Intercom Call"
        content.body = "Someone pressed the call button — tap to answer live!"
        content.sound = .default
        content.categoryIdentifier = Self.categoryIntercom
        content.userInfo = ["action": "intercom"]
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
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
        content.body = "\(reason) detected — tap to view snapshot"
        content.sound = .default
        content.categoryIdentifier = Self.categoryId
        content.userInfo = ["action": "darkroom"]
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }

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

    // Show banners + play sound even while app is open in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    // Handle iPhone & Apple Watch notification taps (Answer Call, Decline, View Snapshot, Alarm, Disarm)
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actId = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let routeAction = (userInfo["action"] as? String) ?? ""
        let reqId = response.notification.request.identifier

        Task {
            if actId == Self.actionAlarm {
                _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "sentry_alarm"])
            } else if actId == Self.actionDisarm {
                _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "sentry_toggle", "enabled": false])
            } else if actId == Self.actionDecline {
                _ = await CharmStudioRouter.shared.handleWatchCommand(["cmd": "intercom_stop"])
            } else if actId == Self.actionAnswer || routeAction == "intercom" || reqId.hasPrefix("charm_intercom_") {
                self.lock.lock()
                self.pendingAction = "intercom"
                self.lock.unlock()
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.openIntercomNotification, object: nil)
                }
            } else if routeAction == "darkroom" || reqId.hasPrefix("charm_sentry_") {
                self.lock.lock()
                self.pendingAction = "darkroom"
                self.lock.unlock()
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.openDarkroomNotification, object: nil)
                }
            }
            completionHandler()
        }
    }
}
