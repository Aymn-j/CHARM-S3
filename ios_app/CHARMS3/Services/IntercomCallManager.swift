import AVFoundation
import CallKit
import Foundation
import UIKit

/// Native Apple CallKit integration for CHARM-S3 Doorbell / Two-Way Intercom.
/// Makes puck doorbell presses ring like a real incoming phone call on the Lock Screen
/// and paired Apple Watch with native Answer & Decline buttons (while keeping local
/// notifications as a reliable fallback for free-Apple-ID sideloaded builds).
final class IntercomCallManager: NSObject, CXProviderDelegate, @unchecked Sendable {
    static let shared = IntercomCallManager()

    private let lock = NSLock()
    private let provider: CXProvider
    private let callController = CXCallController()
    private var activeCallUUID: UUID? = nil

    private override init() {
        let cfg = CXProviderConfiguration()
        cfg.supportsVideo = false
        cfg.maximumCallsPerCallGroup = 1
        cfg.maximumCallGroups = 1
        cfg.supportedHandleTypes = [.generic]
        cfg.includesCallsInRecents = false
        cfg.ringtoneSound = nil
        self.provider = CXProvider(configuration: cfg)
        super.init()
        self.provider.setDelegate(self, queue: nil)
    }

    func reportIncomingDoorbellCall(callerName: String = "CHARM-S3 Doorbell") {
        lock.lock()
        if activeCallUUID != nil {
            lock.unlock()
            return
        }
        let uuid = UUID()
        activeCallUUID = uuid
        lock.unlock()

        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "CHARM-S3 Puck")
        update.localizedCallerName = callerName
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false

        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] err in
            if err != nil {
                self?.lock.lock()
                if self?.activeCallUUID == uuid { self?.activeCallUUID = nil }
                self?.lock.unlock()
            }
        }
    }

    func endActiveCallIfNeeded() {
        lock.lock()
        guard let uuid = activeCallUUID else {
            lock.unlock()
            return
        }
        activeCallUUID = nil
        lock.unlock()

        let endAction = CXEndCallAction(call: uuid)
        let tx = CXTransaction(action: endAction)
        callController.request(tx) { [weak self] _ in
            self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
        }
    }

    // MARK: - CXProviderDelegate
    func providerDidReset(_ provider: CXProvider) {
        lock.lock()
        activeCallUUID = nil
        lock.unlock()
        IntercomAudioEngine.shared.stop()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: SentryNotificationManager.openIntercomNotification, object: nil)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        lock.lock()
        if activeCallUUID == action.callUUID { activeCallUUID = nil }
        lock.unlock()
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/intercom/stop", body: [:])
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        IntercomAudioEngine.shared.setTalking(!action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        // IntercomAudioEngine manages live full-loudspeaker audio once answered
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        IntercomAudioEngine.shared.stop()
    }
}
