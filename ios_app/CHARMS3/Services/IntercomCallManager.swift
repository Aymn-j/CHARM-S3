import AVFoundation
import CallKit
import Foundation
import UIKit

/// Native Apple CallKit integration for CHARM Doorbell / Two-Way Intercom.
/// Makes doorbell presses ring like an incoming call on Lock Screen & Apple Watch,
/// auto-clears unanswered calls after 32s so future rings are never blocked, and
/// avoids recursive stop loops or fighting iOS audio deactivation.
final class IntercomCallManager: NSObject, CXProviderDelegate, @unchecked Sendable {
    static let shared = IntercomCallManager()

    private let lock = NSLock()
    private let provider: CXProvider
    private var activeCallUUID: UUID? = nil
    private var unansweredWork: DispatchWorkItem? = nil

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

    func reportIncomingDoorbellCall(callerName: String = "CHARM Doorbell") {
        lock.lock()
        if activeCallUUID != nil {
            lock.unlock()
            return
        }
        let uuid = UUID()
        activeCallUUID = uuid
        unansweredWork?.cancel()
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillSame = (self.activeCallUUID == uuid)
            if stillSame {
                self.activeCallUUID = nil
                self.unansweredWork = nil
            }
            self.lock.unlock()
            if stillSame {
                self.provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
            }
        }
        unansweredWork = timeoutWork
        lock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 32.0, execute: timeoutWork)

        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "CHARM")
        update.localizedCallerName = callerName
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false

        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] err in
            if err != nil {
                self?.lock.lock()
                if self?.activeCallUUID == uuid {
                    self?.activeCallUUID = nil
                    self?.unansweredWork?.cancel()
                    self?.unansweredWork = nil
                }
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
        unansweredWork?.cancel()
        unansweredWork = nil
        lock.unlock()

        provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
    }

    // MARK: - CXProviderDelegate
    func providerDidReset(_ provider: CXProvider) {
        lock.lock()
        activeCallUUID = nil
        unansweredWork?.cancel()
        unansweredWork = nil
        lock.unlock()
        IntercomAudioEngine.shared.stop(restoreSession: false)
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        lock.lock()
        unansweredWork?.cancel()
        unansweredWork = nil
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: SentryNotificationManager.openIntercomNotification, object: nil)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        lock.lock()
        if activeCallUUID == action.callUUID {
            activeCallUUID = nil
            unansweredWork?.cancel()
            unansweredWork = nil
        }
        lock.unlock()
        Task {
            _ = await CharmStudioRouter.shared.invokeNativeAPI(path: "/api/intercom/stop", body: [:])
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let talk = !action.isMuted
        Task { @MainActor in
            CharmNativeStore.shared.setIntercomTalking(talk)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        // IntercomAudioEngine manages live full-loudspeaker audio once answered
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        IntercomAudioEngine.shared.stop(restoreSession: false)
    }
}
