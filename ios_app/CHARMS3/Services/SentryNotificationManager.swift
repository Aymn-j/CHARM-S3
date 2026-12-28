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
    static let openGuestInboxNotification = Notification.Name("CharmOpenGuestInbox")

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
        content.title = "CHARM Doorbell"
        content.body = "Someone pressed the doorbell — tap to answer live!"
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

    func postGuestMessageAlert(sender: String, text: String) {
        configure()
        let content = UNMutableNotificationContent()
        let who = sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Visitor" : sender
        content.title = "CHARM Guest Message · \(who)"
        content.body = text
        content.sound = .default
        content.userInfo = ["action": "guest"]
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let req = UNNotificationRequest(
            identifier: "charm_guest_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 100...999))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    func postIntruderAlert(reason: String, jpegData: Data, focusBox: CGRect? = nil) {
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

        if let thumbData = makeNotificationThumb(jpegData: jpegData, focusBox: focusBox) {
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

    private func makeNotificationThumb(jpegData: Data, focusBox: CGRect?) -> Data? {
        guard let img = UIImage(data: jpegData), img.size.width > 1, img.size.height > 1 else { return nil }
        var sourceImg = img
        // R12: Center-crop generously around the detected face/person so notifications highlight the visitor clearly
        if let box = focusBox, let cg = img.cgImage, box.width > 0.01, box.height > 0.01 {
            let imgW = CGFloat(cg.width)
            let imgH = CGFloat(cg.height)
            let side = max(box.width * imgW, box.height * imgH) * 2.2
            let clampedSide = max(min(imgW, imgH) * 0.45, min(min(imgW, imgH), side))
            let cx = box.midX * imgW
            let cy = box.midY * imgH
            let rx = max(0, min(imgW - clampedSide, cx - clampedSide * 0.5))
            let ry = max(0, min(imgH - clampedSide, cy - clampedSide * 0.5))
            let cropRect = CGRect(x: rx, y: ry, width: clampedSide, height: clampedSide).integral
            if let cropped = cg.cropping(to: cropRect) {
                sourceImg = UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
            }
        }
        let maxDim: CGFloat = 360.0
        let scale = min(maxDim / sourceImg.size.width, maxDim / sourceImg.size.height)
        let targetSize = CGSize(
            width: max(1, (sourceImg.size.width * scale).rounded()),
            height: max(1, (sourceImg.size.height * scale).rounded())
        )
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: fmt)
        let scaled = renderer.image { _ in
            sourceImg.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return scaled.jpegData(compressionQuality: 0.72)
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
            } else if routeAction == "guest" || reqId.hasPrefix("charm_guest_") {
                self.lock.lock()
                self.pendingAction = "guest"
                self.lock.unlock()
                await MainActor.run {
                    NotificationCenter.default.post(name: Self.openGuestInboxNotification, object: nil)
                }
            } else if routeAction == "darkroom" || reqId.hasPrefix("charm_sentry_") {
                self.lock.lock()
                self.pendingAction = "darkroom"
                self.lock.unlock()
                await MainActor.run {
                    NotificationCenter.default.post(name: Self.openDarkroomNotification, object: nil)
                }
            }
            await MainActor.run {
                completionHandler()
            }
        }
    }
}
