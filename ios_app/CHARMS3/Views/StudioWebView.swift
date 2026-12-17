import SwiftUI
import UIKit
import WebKit

/// Edge-to-edge native `WKWebView` presenting the exact 1:1 Apple Liquid Glass CHARM-S3 Studio
/// served locally at `http://127.0.0.1:4019/` from `Bundle.main/WebApp/` and powered by
/// native Swift Metal CoreImage, Apple Vision, AVAssetWriter, PhotoKit, and iPhone Vaults.
struct StudioWebView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.userContentController.add(context.coordinator, name: "charmHaptic")

        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        let bg = UIColor(red: 0.024, green: 0.047, blue: 0.102, alpha: 1.0)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.bounces = true
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false

        context.coordinator.webView = webView
        CharmLocalHTTPServer.shared.whenReady {
            let port = CharmLocalHTTPServer.shared.port
            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        private var activeDownloadURL: URL?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "charmHaptic" else { return }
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
        }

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
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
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
            // Retry once cleanly if loopback socket was still warming up
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let port = CharmLocalHTTPServer.shared.port
                if let url = URL(string: "http://127.0.0.1:\(port)/") {
                    webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            guard let vc = topViewController() else { completionHandler(); return }
            let alert = UIAlertController(title: "CHARM-S3", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            vc.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            guard let vc = topViewController() else { completionHandler(false); return }
            let alert = UIAlertController(title: "CHARM-S3", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            vc.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (String?) -> Void
        ) {
            guard let vc = topViewController() else { completionHandler(nil); return }
            let alert = UIAlertController(title: "CHARM-S3", message: prompt, preferredStyle: .alert)
            alert.addTextField { tf in tf.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
            vc.present(alert, animated: true)
        }

        private func presentShareSheet(items: [Any]) {
            guard let vc = topViewController() else { return }
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let pop = sheet.popoverPresentationController, let view = vc.view {
                pop.sourceView = view
                pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
            vc.present(sheet, animated: true)
        }

        private func topViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let keyWin = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
            var top = keyWin?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            return top
        }
    }
}
