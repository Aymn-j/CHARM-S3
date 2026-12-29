import SwiftUI
import UIKit

/// 100% Native iOS 26 `UITabBarController` host for CHARM:
/// - Tab 0 (`Camera`): Native Liquid Glass Camera & Sentry Guard
/// - Tab 1 (`Darkroom`): Native Photos/Videos Gallery & Metal ISP Editor
/// - Tab 2 (`Audio`): Native Music Player, Speaker Router & Voice Notes
/// - Tab 3 (`Quran`): 100% Offline 114-Surah Mushaf, Recitations & Live Radio
/// - Safe transition-chained full-screen modals for Intercom, Stage, Video Player, and Guest Inbox.
struct StudioWebView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CharmTabHostController {
        CharmTabHostController()
    }

    func updateUIViewController(_ uiViewController: CharmTabHostController, context: Context) {}
}

final class CharmTabHostController: UITabBarController, UITabBarControllerDelegate {
    private static let tabKeys = ["camera", "darkroom", "lecture", "quran"]
    private var didCheckLaunchAction = false
    private weak var activeIntercomHost: UIViewController?
    private weak var activeStageHost: UIViewController?
    private weak var activeVideoHost: UIViewController?
    private weak var activeGuestHost: UIViewController?

    private let selectionHaptic = UISelectionFeedbackGenerator()

    override func viewDidLoad() {
        super.viewDidLoad()
        self.delegate = self
        let bg = UIColor(red: 0.024, green: 0.047, blue: 0.102, alpha: 1.0)
        view.backgroundColor = bg

        let cameraHost = UIHostingController(rootView: NativeCameraView(store: CharmNativeStore.shared))
        cameraHost.view.backgroundColor = .black
        cameraHost.tabBarItem = UITabBarItem(
            title: "Camera",
            image: UIImage(systemName: "camera.aperture"),
            selectedImage: UIImage(systemName: "camera.aperture")
        )
        cameraHost.tabBarItem.tag = 0

        let darkroomHost = UIHostingController(rootView: NativeDarkroomView(store: CharmNativeStore.shared))
        darkroomHost.view.backgroundColor = bg
        darkroomHost.tabBarItem = UITabBarItem(
            title: "Darkroom",
            image: UIImage(systemName: "slider.horizontal.3"),
            selectedImage: UIImage(systemName: "slider.horizontal.3")
        )
        darkroomHost.tabBarItem.tag = 1

        let audioHost = UIHostingController(rootView: NativeAudioView(store: CharmNativeStore.shared))
        audioHost.view.backgroundColor = bg
        audioHost.tabBarItem = UITabBarItem(
            title: "Audio",
            image: UIImage(systemName: "waveform"),
            selectedImage: UIImage(systemName: "waveform")
        )
        audioHost.tabBarItem.tag = 2

        let quranHost = UIHostingController(rootView: NativeQuranView(store: CharmNativeStore.shared))
        quranHost.view.backgroundColor = bg
        quranHost.tabBarItem = UITabBarItem(
            title: "Quran",
            image: UIImage(systemName: "book.pages"),
            selectedImage: UIImage(systemName: "book.pages.fill")
        )
        quranHost.tabBarItem.tag = 3

        self.viewControllers = [cameraHost, darkroomHost, audioHost, quranHost]
        self.selectedIndex = 0
        self.overrideUserInterfaceStyle = .dark
        self.tabBar.tintColor = UIColor(red: 0.376, green: 0.722, blue: 1.0, alpha: 1.0)
        self.tabBar.unselectedItemTintColor = UIColor(white: 1.0, alpha: 0.64)

        selectionHaptic.prepare()
        wireNativeStoreCallbacks()

        let initialCount = PhonePhotoVault.shared.listPhotos().count
        if initialCount > 0 {
            darkroomHost.tabBarItem.badgeValue = "\(initialCount)"
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenIntercomNotification),
            name: SentryNotificationManager.openIntercomNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenDarkroomNotification),
            name: SentryNotificationManager.openDarkroomNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenGuestInboxNotification),
            name: SentryNotificationManager.openGuestInboxNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePhotosChangedNotification),
            name: PhonePhotoVault.photosChangedNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didCheckLaunchAction {
            didCheckLaunchAction = true
            if let pending = SentryNotificationManager.shared.consumePendingAction() {
                if pending == "intercom" {
                    presentNativeIntercom(autoAnswer: true)
                } else if pending == "darkroom" {
                    switchToTab(key: "darkroom")
                } else if pending == "guest" {
                    presentNativeGuestInbox()
                }
            }
        }
    }

    private func wireNativeStoreCallbacks() {
        let store = CharmNativeStore.shared
        store.onRequestSwitchTab = { [weak self] key in
            self?.switchToTab(key: key)
        }
        store.onRequestOpenIntercom = { [weak self] in
            self?.presentNativeIntercom(autoAnswer: false)
        }
        store.onRequestOpenStage = { [weak self] trackId in
            self?.presentNativeStage(trackId: trackId, preferredSkin: nil)
        }
        store.onRequestOpenVideoPlayer = { [weak self] photoId in
            self?.presentNativeVideoPlayer(photoId: photoId, loop: false)
        }
        store.onPhotosCountChanged = { [weak self] count in
            guard let vcs = self?.viewControllers, vcs.count > 1 else { return }
            vcs[1].tabBarItem.badgeValue = count > 0 ? "\(count)" : nil
        }
    }

    private func switchToTab(key: String) {
        guard let idx = Self.tabKeys.firstIndex(of: key),
              let vcs = self.viewControllers, idx < vcs.count else { return }
        self.selectedIndex = idx
    }

    // MARK: - Transition-Safe Modal Presenter (Never Drops Presentations During Sheet Dismissal!)
    private func presentSafely(_ makeVC: @escaping () -> UIViewController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var top: UIViewController = self
            while let next = top.presentedViewController {
                if next.isBeingDismissed {
                    if let coord = next.transitionCoordinator {
                        _ = coord.animate(alongsideTransition: nil) { [weak self] _ in
                            self?.presentSafely(makeVC)
                        }
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                            self?.presentSafely(makeVC)
                        }
                    }
                    return
                }
                top = next
            }
            if let coord = top.transitionCoordinator {
                _ = coord.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.presentSafely(makeVC)
                }
                return
            }
            top.present(makeVC(), animated: true)
        }
    }

    private func presentNativeIntercom(autoAnswer: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.activeIntercomHost, !existing.isBeingDismissed {
                return // Never stack duplicate Intercom sessions!
            }
            self.presentSafely { [weak self] in
                weak var hostRef: UIViewController?
                let root = NativeIntercomView(
                    store: CharmNativeStore.shared,
                    autoAnswer: autoAnswer
                ) {
                    hostRef?.dismiss(animated: true)
                }
                let host = UIHostingController(rootView: root)
                hostRef = host
                self?.activeIntercomHost = host
                host.modalPresentationStyle = .overFullScreen
                host.modalTransitionStyle = .coverVertical
                host.view.backgroundColor = .clear
                return host
            }
        }
    }

    private func presentNativeStage(trackId: String?, preferredSkin: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.activeStageHost, !existing.isBeingDismissed {
                return
            }
            self.presentSafely { [weak self] in
                weak var hostRef: UIViewController?
                let root = NativeStageView(
                    store: CharmNativeStore.shared,
                    initialTrackId: trackId,
                    preferredSkin: preferredSkin
                ) {
                    hostRef?.dismiss(animated: true)
                }
                let host = UIHostingController(rootView: root)
                hostRef = host
                self?.activeStageHost = host
                host.modalPresentationStyle = .overFullScreen
                host.modalTransitionStyle = .coverVertical
                host.view.backgroundColor = .clear
                return host
            }
        }
    }

    private func presentNativeGuestInbox() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.activeGuestHost, !existing.isBeingDismissed {
                return
            }
            self.presentSafely { [weak self] in
                let host = UIHostingController(rootView: NativeGuestInboxView(store: CharmNativeStore.shared))
                self?.activeGuestHost = host
                host.modalPresentationStyle = .pageSheet
                return host
            }
        }
    }

    private func presentNativeVideoPlayer(photoId: String, loop: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.activeVideoHost, !existing.isBeingDismissed {
                return
            }
            guard let url = PhonePhotoVault.shared.videoFileURL(id: photoId) else {
                CharmNativeStore.shared.showToast("Video file unavailable")
                return
            }
            let meta = PhonePhotoVault.shared.getPhoto(photoId)
            let mode = (meta?["mode"] as? String) ?? "video"
            let shouldLoop = loop || mode == "timelapse"
            let title = mode == "timelapse" ? "Timelapse" : "Video"
            var subtitle = ""
            if let ts = (meta?["created_at"] as? NSNumber)?.doubleValue, ts > 1000 {
                let f = DateFormatter()
                f.dateStyle = .medium
                f.timeStyle = .short
                subtitle = f.string(from: Date(timeIntervalSince1970: ts))
            }

            self.presentSafely { [weak self] in
                weak var hostRef: UIViewController?
                let root = NativeVideoPlayerView(
                    videoURL: url,
                    title: title,
                    subtitle: subtitle,
                    loop: shouldLoop
                ) {
                    hostRef?.dismiss(animated: true)
                }
                let host = UIHostingController(rootView: root)
                hostRef = host
                self?.activeVideoHost = host
                host.modalPresentationStyle = .overFullScreen
                host.modalTransitionStyle = .crossDissolve
                host.view.backgroundColor = .black
                return host
            }
        }
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        selectionHaptic.selectionChanged()
        selectionHaptic.prepare()
    }

    @objc private func handleOpenIntercomNotification() {
        _ = SentryNotificationManager.shared.consumePendingAction()
        presentNativeIntercom(autoAnswer: true)
    }

    @objc private func handleOpenDarkroomNotification() {
        _ = SentryNotificationManager.shared.consumePendingAction()
        DispatchQueue.main.async { [weak self] in
            self?.switchToTab(key: "darkroom")
        }
    }

    @objc private func handleOpenGuestInboxNotification() {
        _ = SentryNotificationManager.shared.consumePendingAction()
        presentNativeGuestInbox()
    }

    @objc private func handlePhotosChangedNotification() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let count = PhonePhotoVault.shared.listPhotos().count
            if let vcs = self.viewControllers, vcs.count > 1 {
                vcs[1].tabBarItem.badgeValue = count > 0 ? "\(count)" : nil
            }
        }
    }

    @objc private func handleWillEnterForeground() {
        CharmLocalHTTPServer.shared.recoverForForeground()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            CharmNativeStore.shared.refreshLibraryFromVault()
            CharmNativeStore.shared.refreshThumbFromVault()
        }
    }
}
