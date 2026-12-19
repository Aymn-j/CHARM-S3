import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Native iOS 26 `UITabBarController` host combining:
/// - Tab 0 (`Camera`): 100% Native SwiftUI `NativeCameraView` with iOS 26 Liquid Glass & direct Metal live frames
/// - Tabs 1–3 (`Darkroom`, `Audio`, `Quran`): single persistent `WKWebView` (zero reload on tab switch)
/// - Full-screen Native SwiftUI modals for Intercom Call (`NativeIntercomView`),
///   Now Playing & Synced Lyrics Stage (`NativeStageView`), and Apple Photos Video Player (`NativeVideoPlayerView`).
struct StudioWebView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CharmTabHostController {
        CharmTabHostController()
    }

    func updateUIViewController(_ uiViewController: CharmTabHostController, context: Context) {}
}

final class CharmTabHostController: UITabBarController, UITabBarControllerDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler, UIDocumentPickerDelegate {
    private static let tabKeys = ["camera", "darkroom", "lecture", "quran"]

    private var webView: WKWebView!
    private var activeDownloadURL: URL?
    private var isSyncingFromJS = false
    private var isWebLoaded = false
    private var didCheckLaunchAction = false
    private var pendingImportCreateAlbum = false
    private var pendingImportPlaylistId = "p_default"

    // Persistent pre-warmed Apple Taptic Engine generators (< 2ms haptic latency!)
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let heavyHaptic = UIImpactFeedbackGenerator(style: .heavy)
    private let notifyHaptic = UINotificationFeedbackGenerator()

    override func viewDidLoad() {
        super.viewDidLoad()
        self.delegate = self
        let bg = UIColor(red: 0.024, green: 0.047, blue: 0.102, alpha: 1.0)
        view.backgroundColor = bg

        // Tab 0: 100% Native iOS 26 Liquid Glass Camera ViewController
        let cameraHost = UIHostingController(rootView: NativeCameraView(store: CharmNativeStore.shared))
        cameraHost.view.backgroundColor = .black
        cameraHost.tabBarItem = UITabBarItem(
            title: "Camera",
            image: UIImage(systemName: "camera.aperture"),
            selectedImage: UIImage(systemName: "camera.aperture")
        )
        cameraHost.tabBarItem.tag = 0

        // Tabs 1-3: Persistent WebApp studio tabs (Darkroom, Audio, Quran)
        let webSpecs: [(Int, String, String, String)] = [
            (1, "Darkroom", "slider.horizontal.3", "slider.horizontal.3"),
            (2, "Audio", "waveform", "waveform"),
            (3, "Quran", "book.pages", "book.pages.fill")
        ]
        let webVCs: [UIViewController] = webSpecs.map { spec in
            let vc = UIViewController()
            vc.view.backgroundColor = bg
            let item = UITabBarItem(
                title: spec.1,
                image: UIImage(systemName: spec.2),
                selectedImage: UIImage(systemName: spec.3)
            )
            item.tag = spec.0
            vc.tabBarItem = item
            return vc
        }

        let allVCs: [UIViewController] = [cameraHost] + webVCs
        self.viewControllers = allVCs
        self.selectedIndex = 0
        self.overrideUserInterfaceStyle = .dark
        self.tabBar.tintColor = UIColor(red: 0.376, green: 0.722, blue: 1.0, alpha: 1.0)
        self.tabBar.unselectedItemTintColor = UIColor(white: 1.0, alpha: 0.64)
        // Leave UITabBar appearance untouched on iOS 26 so Apple's native crystal Liquid Glass renders purely!

        // Build single persistent WKWebView (attached to Darkroom tab so Camera stays 100% native)
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.userContentController.add(self, name: "charmHaptic")
        cfg.userContentController.add(self, name: "charmChrome")
        cfg.userContentController.add(self, name: "charmPickMedia")
        cfg.userContentController.add(self, name: "charmNative")

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = bg
        wv.scrollView.backgroundColor = bg
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.scrollView.bounces = true
        wv.scrollView.delaysContentTouches = false
        wv.scrollView.canCancelContentTouches = true
        wv.scrollView.decelerationRate = .normal
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsLinkPreview = false
        wv.translatesAutoresizingMaskIntoConstraints = false
        self.webView = wv

        selectionHaptic.prepare()
        lightHaptic.prepare()
        mediumHaptic.prepare()

        attachWebView(to: webVCs[0])
        wireNativeStoreCallbacks()

        let initialCount = PhonePhotoVault.shared.listPhotos().count
        if initialCount > 0 {
            webVCs[0].tabBarItem.badgeValue = "\(initialCount)"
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
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )

        CharmLocalHTTPServer.shared.whenReady { [weak self] in
            guard let self else { return }
            let port = CharmLocalHTTPServer.shared.port
            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didCheckLaunchAction {
            didCheckLaunchAction = true
            // Handle cold-launch Lock Screen doorbell notification immediately (< 30 ms, no WebView wait!)
            if let pending = SentryNotificationManager.shared.consumePendingAction() {
                if pending == "intercom" {
                    presentNativeIntercom(autoAnswer: true)
                } else if pending == "darkroom" {
                    switchToTab(key: "darkroom")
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
        if idx > 0 {
            attachWebView(to: vcs[idx])
            triggerJSAction("typeof window.__charmSetTab === 'function'", "window.__charmSetTab('\(key)');")
            if key == "darkroom" {
                webView.evaluateJavaScript("window.__charmRefreshPhotos && window.__charmRefreshPhotos();", completionHandler: nil)
            }
        }
    }

    // MARK: - Native Full-Screen Modal Presenters (Intercom, Stage, Video Player)
    private func topPresenter() -> UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            top = next
        }
        return top
    }

    private func presentNativeIntercom(autoAnswer: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let presenter = self.topPresenter()
            weak var hostRef: UIViewController?
            let root = NativeIntercomView(
                store: CharmNativeStore.shared,
                autoAnswer: autoAnswer
            ) {
                hostRef?.dismiss(animated: true)
            }
            let host = UIHostingController(rootView: root)
            hostRef = host
            host.modalPresentationStyle = .overFullScreen
            host.modalTransitionStyle = .coverVertical
            host.view.backgroundColor = .clear
            presenter.present(host, animated: true)
        }
    }

    private func presentNativeStage(trackId: String?, preferredSkin: String?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let presenter = self.topPresenter()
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
            host.modalPresentationStyle = .overFullScreen
            host.modalTransitionStyle = .coverVertical
            host.view.backgroundColor = .clear
            presenter.present(host, animated: true)
        }
    }

    private func presentNativeVideoPlayer(photoId: String, loop: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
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

            let presenter = self.topPresenter()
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
            host.modalPresentationStyle = .overFullScreen
            host.modalTransitionStyle = .crossDissolve
            host.view.backgroundColor = .black
            presenter.present(host, animated: true)
        }
    }

    private func attachWebView(to vc: UIViewController) {
        if webView.superview === vc.view { return }
        webView.removeFromSuperview()
        vc.view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: vc.view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor)
        ])
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        let idx = selectedIndex
        guard idx > 0 else {
            // Tab 0 is 100% NativeCameraView — never attach WKWebView here!
            return
        }
        attachWebView(to: viewController)
        guard !isSyncingFromJS else { return }
        if idx < Self.tabKeys.count {
            let key = Self.tabKeys[idx]
            webView.evaluateJavaScript("window.__charmSetTab && window.__charmSetTab('\(key)');", completionHandler: nil)
            if key == "darkroom" {
                webView.evaluateJavaScript("window.__charmRefreshPhotos && window.__charmRefreshPhotos();", completionHandler: nil)
            }
        }
    }

    // MARK: - JS -> Native Bridge (`charmHaptic`, `charmChrome`, `charmPickMedia`, `charmNative`)
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "charmHaptic" {
            let kind = (message.body as? String) ?? "light"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch kind {
                case "selection":
                    self.selectionHaptic.selectionChanged()
                    self.selectionHaptic.prepare()
                case "medium":
                    self.mediumHaptic.impactOccurred()
                    self.mediumHaptic.prepare()
                case "heavy":
                    self.heavyHaptic.impactOccurred()
                    self.heavyHaptic.prepare()
                case "success":
                    self.notifyHaptic.notificationOccurred(.success)
                    self.notifyHaptic.prepare()
                case "warning":
                    self.notifyHaptic.notificationOccurred(.warning)
                    self.notifyHaptic.prepare()
                case "error":
                    self.notifyHaptic.notificationOccurred(.error)
                    self.notifyHaptic.prepare()
                default:
                    self.lightHaptic.impactOccurred()
                    self.lightHaptic.prepare()
                }
            }
            return
        }

        if message.name == "charmNative", let dict = message.body as? [String: Any] {
            let action = (dict["action"] as? String) ?? ""
            switch action {
            case "openStage":
                let tid = dict["trackId"] as? String
                let skin = dict["skin"] as? String
                presentNativeStage(trackId: tid, preferredSkin: skin)
            case "openIntercom":
                let autoAns = (dict["autoAnswer"] as? Bool) ?? false
                presentNativeIntercom(autoAnswer: autoAns)
            case "openVideo":
                if let pid = dict["photoId"] as? String, !pid.isEmpty {
                    let loop = (dict["loop"] as? Bool) ?? false
                    presentNativeVideoPlayer(photoId: pid, loop: loop)
                }
            default:
                break
            }
            return
        }

        if message.name == "charmChrome", let dict = message.body as? [String: Any] {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Only honor JS tab switches when user is actively on a WebView tab (never hijack Native Camera!)
                if self.selectedIndex > 0,
                   let tabKey = dict["tab"] as? String,
                   let idx = Self.tabKeys.firstIndex(of: tabKey),
                   idx > 0,
                   idx != self.selectedIndex,
                   let vcs = self.viewControllers, idx < vcs.count {
                    self.isSyncingFromJS = true
                    self.selectedIndex = idx
                    self.attachWebView(to: vcs[idx])
                    self.isSyncingFromJS = false
                }
                if let photoCount = dict["photos"] as? Int,
                   let vcs = self.viewControllers, vcs.count > 1 {
                    vcs[1].tabBarItem.badgeValue = photoCount > 0 ? "\(photoCount)" : nil
                }
                if let hideBar = dict["hideTabBar"] as? Bool {
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut]) {
                        self.tabBar.alpha = hideBar ? 0.0 : 1.0
                    }
                    self.tabBar.isUserInteractionEnabled = !hideBar
                }
            }
            return
        }

        if message.name == "charmPickMedia", let dict = message.body as? [String: Any] {
            let mode = (dict["mode"] as? String) ?? "files"
            let createAlbum = (dict["createAlbum"] as? Bool) ?? false
            let playlistId = (dict["playlistId"] as? String) ?? "p_default"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingImportCreateAlbum = createAlbum
                self.pendingImportPlaylistId = playlistId
                let types: [UTType] = (mode == "folder") ? [.folder] : [.audio, .mp3, .mpeg4Audio, .wav, .movie, .mpeg4Movie]
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
                picker.delegate = self
                picker.allowsMultipleSelection = (mode != "folder")
                self.present(picker, animated: true)
            }
        }
    }

    // MARK: - Native Zero-Copy iOS Files Picker (Folder + Multi-Audio Import!)
    private func emitImportEvent(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__charmNativeImportEvent && window.__charmNativeImportEvent(\(json));", completionHandler: nil)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        CharmLocalHTTPServer.shared.start()
        guard !urls.isEmpty else { return }
        let createAlbum = pendingImportCreateAlbum
        let defaultPid = pendingImportPlaylistId
        let allowedExts: Set<String> = ["mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "mp4", "mov", "webm", "mkv", "caf", "aiff"]

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var scopedURLs: [URL] = []
            defer {
                for u in scopedURLs { u.stopAccessingSecurityScopedResource() }
            }

            var audioFiles: [URL] = []
            var folderName: String? = nil

            for url in urls {
                if url.startAccessingSecurityScopedResource() {
                    scopedURLs.append(url)
                }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    if folderName == nil { folderName = url.lastPathComponent }
                    if let enumerator = FileManager.default.enumerator(
                        at: url,
                        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for case let child as URL in enumerator {
                            let name = child.lastPathComponent
                            if name.hasPrefix("._") { continue }
                            if allowedExts.contains(child.pathExtension.lowercased()) {
                                audioFiles.append(child)
                            }
                        }
                    }
                } else {
                    let name = url.lastPathComponent
                    if !name.hasPrefix("._") && allowedExts.contains(url.pathExtension.lowercased()) {
                        audioFiles.append(url)
                    }
                }
            }

            audioFiles.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            guard !audioFiles.isEmpty else {
                self.emitImportEvent(["type": "error", "message": "No audio files found in that folder."])
                return
            }

            let targetPid: String
            let targetAlbumLabel: String
            if createAlbum, let fn = folderName, !fn.isEmpty {
                targetPid = PhoneMusicVault.shared.findOrCreatePlaylist(name: fn)
                targetAlbumLabel = fn
            } else {
                targetPid = defaultPid
                targetAlbumLabel = folderName ?? "My Songs"
            }

            let total = audioFiles.count
            var added = 0
            for (idx, fileURL) in audioFiles.enumerated() {
                self.emitImportEvent([
                    "type": "progress",
                    "done": idx,
                    "total": total,
                    "currentName": fileURL.lastPathComponent,
                    "folderName": targetAlbumLabel
                ])
                if PhoneMusicVault.shared.importLocalFileURL(fileURL, playlistId: targetPid) != nil {
                    added += 1
                }
            }
            await MainActor.run {
                CharmNativeStore.shared.refreshLibraryFromVault()
            }
            self.emitImportEvent([
                "type": "done",
                "added": added,
                "total": total,
                "albumName": targetAlbumLabel
            ])
        }
    }

    // MARK: - WKNavigationDelegate & WKDownloadDelegate
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        if let url = navigationAction.request.url,
           let host = url.host,
           host != "127.0.0.1" && host != "localhost" && (url.scheme == "http" || url.scheme == "https"),
           navigationAction.navigationType == .linkActivated {
            UIApplication.shared.open(url)
            decisionHandler(.cancel, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let cleanName = suggestedFilename.isEmpty ? "charm_export.dat" : suggestedFilename
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent(cleanName)
        try? FileManager.default.removeItem(at: dst)
        activeDownloadURL = dst
        completionHandler(dst)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let fileURL = activeDownloadURL else { return }
        activeDownloadURL = nil
        DispatchQueue.main.async { [weak self] in
            self?.presentShareSheet(items: [fileURL])
        }
    }

    private func triggerJSAction(_ jsCheck: String, _ jsInvoke: String, retriesLeft: Int = 8) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let wv = self.webView else { return }
            wv.evaluateJavaScript("Boolean(\(jsCheck))") { [weak self] result, _ in
                if let ready = result as? Bool, ready {
                    wv.evaluateJavaScript(jsInvoke, completionHandler: nil)
                } else if retriesLeft > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.triggerJSAction(jsCheck, jsInvoke, retriesLeft: retriesLeft - 1)
                    }
                }
            }
        }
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

    @objc private func handleWillEnterForeground() {
        CharmLocalHTTPServer.shared.recoverForForeground()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let wv = self.webView else { return }
            CharmNativeStore.shared.refreshLibraryFromVault()
            CharmNativeStore.shared.refreshThumbFromVault()
            // Heal any cover images that turned into "?" during iOS background socket suspension
            let healJS = """
            (function(){
              var imgs = document.querySelectorAll('img');
              var t = Date.now();
              for (var i = 0; i < imgs.length; i++) {
                var im = imgs[i];
                if (im.src && im.src.indexOf('/api/') !== -1 && im.complete && im.naturalWidth === 0) {
                  var sep = im.src.indexOf('?') === -1 ? '?' : '&';
                  im.src = im.src.replace(/([?&])_heal=\\d+/g, '') + sep + '_heal=' + t;
                }
              }
            })();
            """
            wv.evaluateJavaScript(healJS, completionHandler: nil)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isWebLoaded = false
        CharmLocalHTTPServer.shared.recoverForForeground()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let port = CharmLocalHTTPServer.shared.port
            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isWebLoaded = true
        // Keep hidden WebView parked on Darkroom while Tab 0 (NativeCameraView) is active
        if selectedIndex == 0 {
            webView.evaluateJavaScript("window.__charmSetTab && window.__charmSetTab('darkroom');", completionHandler: nil)
        }
        guard let pending = SentryNotificationManager.shared.consumePendingAction() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if pending == "intercom" {
                self?.presentNativeIntercom(autoAnswer: true)
            } else if pending == "darkroom" {
                self?.switchToTab(key: "darkroom")
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let port = CharmLocalHTTPServer.shared.port
            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }
    }

    // MARK: - WKUIDelegate
    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: "CHARM-S3", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: "CHARM-S3", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: "CHARM-S3", message: prompt, preferredStyle: .alert)
        alert.addTextField { tf in tf.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
        present(alert, animated: true)
    }

    private func presentShareSheet(items: [Any]) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }
}
