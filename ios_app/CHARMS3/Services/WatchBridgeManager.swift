import Foundation
import WatchConnectivity

/// iPhone-side WatchConnectivity hub linking the paired Apple Watch companion app
/// to `CharmStudioRouter` with ultra-low battery overhead (throttled context pushes + on-demand RPC).
final class WatchBridgeManager: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchBridgeManager()

    private let lock = NSLock()
    private var lastPushDate: Date = .distantPast
    private var started = false

    private override init() {
        super.init()
    }

    func start() {
        guard !started, WCSession.isSupported() else { return }
        started = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func pushStateThrottled() {
        lock.lock()
        let now = Date()
        let shouldPush = now.timeIntervalSince(lastPushDate) >= 1.5
        if shouldPush { lastPushDate = now }
        lock.unlock()
        if shouldPush {
            pushStateNow()
        }
    }

    func pushStateNow() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let snap = CharmStudioRouter.shared.watchStateSnapshot()
        try? session.updateApplicationContext(snap)
    }

    func pushAlertToWatch(type: String, title: String) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        var msg = CharmStudioRouter.shared.watchStateSnapshot()
        msg["alert_type"] = type
        msg["title"] = title
        if session.isReachable {
            session.sendMessage(msg, replyHandler: nil, errorHandler: nil)
        } else {
            try? session.updateApplicationContext(msg)
        }
    }

    // MARK: - WCSessionDelegate
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            pushStateNow()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable {
            pushStateNow()
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task {
            let reply = await CharmStudioRouter.shared.handleWatchCommand(message)
            replyHandler(reply)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task {
            _ = await CharmStudioRouter.shared.handleWatchCommand(message)
            self.pushStateNow()
        }
    }
}
