import SwiftUI
import UIKit
import WebKit

/// Native iOS 26 `UITabBarController` host wrapping our single persistent `WKWebView`.
/// Built with Xcode 26 SDK (`macos-26`), `UITabBarController` automatically renders Apple's
/// authentic iOS 26 Liquid Glass floating magnifying lens tab bar (exact Bevel effect) with
/// real-time GPU refraction over the live camera & studio content, zero WebView reloads, and
/// instant native tab/badge/sheet-visibility synchronization!
struct StudioWebView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CharmTabHostController {
        CharmTabHostController()
    }

    func updateUIViewController(_ uiViewController: CharmTabHostController, context: Context) {}
}

final class CharmTabHostController: UITabBarController, UITabBarControllerDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    private static let tabKeys = ["camera", "darkroom", "lecture", "quran"]

    private var webView: WKWebView!
    private var activeDownloadURL: URL?
    private var isSyncingFromJS = false

    override func viewDidLoad() {
        super.viewDidLoad()
        self.delegate = self
        let bg = UIColor(red: 0.024, green: 0.047, blue: 0.102, alpha: 1.0)
        view.backgroundColor = bg

        // Configure 4 native iOS 26 Liquid Glass tabs
        let specs: [(String, String, String)] = [
            ("Camera", "camera.aperture", "camera.aperture"),
            ("Darkroom", "slider.horizontal.3", "slider.horizontal.3"),
            ("Audio", "waveform", "waveform"),
            ("Quran", "book.pages", "book.pages.fill")
        ]
        let vcs: [UIViewController] = specs.enumerated().map { idx, spec in
            let vc = UIViewController()
            vc.view.backgroundColor = bg
            let item = UITabBarItem(
                title: spec.0,
                image: UIImage(systemName: spec.1),
                selectedImage: UIImage(systemName: spec.2)
            )
            item.tag = idx
            vc.tabBarItem = item
            return vc
        }
        self.viewControllers = vcs
        self.selectedIndex = 0
        self.overrideUserInterfaceStyle = .dark
        self.tabBar.tintColor = UIColor(red: 0.376, green: 0.722, blue: 1.0, alpha: 1.0)
        self.tabBar.unselectedItemTintColor = UIColor(white: 1.0, alpha: 0.62)

        // Subtly richer, deeper shaded frosted glass tint on the native iOS 26 floating tab bar
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterialDark)
        appearance.backgroundColor = UIColor(red: 0.025, green: 0.045, blue: 0.105, alpha: 0.62)
        self.tabBar.standardAppearance = appearance
        self.tabBar.scrollEdgeAppearance = appearance

        // Build single persistent WKWebView
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.userContentController.add(self, name: "charmHaptic")
        cfg.userContentController.add(self, name: "charmChrome")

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
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsLinkPreview = false
        wv.translatesAutoresizingMaskIntoConstraints = false
        self.webView = wv

        attachWebView(to: vcs[0])

        CharmLocalHTTPServer.shared.whenReady { [weak self] in
            guard let self else { return }
            let port = CharmLocalHTTPServer.shared.port
            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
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
        attachWebView(to: viewController)
        guard !isSyncingFromJS else { return }
        let idx = selectedIndex
        if idx >= 0 && idx < Self.tabKeys.count {
            let key = Self.tabKeys[idx]
            webView.evaluateJavaScript("window.__charmSetTab && window.__charmSetTab('\(key)');", completionHandler: nil)
        }
    }

    // MARK: - JS -> Native Bridge (`charmHaptic` + `charmChrome`)
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "charmHaptic" {
            let kind = (message.body as? String) ?? "light"
            DispatchQueue.main.async {
                switch kind {
                case "selection":
                    let gen = UISelectionFeedbackGenerator()
                    gen.prepare()
                    gen.selectionChanged()
                case "medium":
                    let gen = UIImpactFeedbackGenerator(style: .medium)
                    gen.prepare()
                    gen.impactOccurred()
                case "heavy":
                    let gen = UIImpactFeedbackGenerator(style: .heavy)
                    gen.prepare()
                    gen.impactOccurred()
                case "success":
                    let gen = UINotificationFeedbackGenerator()
                    gen.prepare()
                    gen.notificationOccurred(.success)
                case "warning":
                    let gen = UINotificationFeedbackGenerator()
                    gen.prepare()
                    gen.notificationOccurred(.warning)
                case "error":
                    let gen = UINotificationFeedbackGenerator()
                    gen.prepare()
                    gen.notificationOccurred(.error)
                default:
                    let gen = UIImpactFeedbackGenerator(style: .light)
                    gen.prepare()
                    gen.impactOccurred()
                }
            }
            return
        }

        if message.name == "charmChrome", let dict = message.body as? [String: Any] {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let tabKey = dict["tab"] as? String,
                   let idx = Self.tabKeys.firstIndex(of: tabKey),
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
