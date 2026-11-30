import Foundation
import SwiftUI
import WebKit

enum GagarkaDestination: String {
    case glasses, records, capture, voice, settings
}

struct GagarkaDashboard: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var document = GagarkaDashboard.bundledDocument
    @State private var webViewFailed = false

    let isVisible: Bool
    let open: (GagarkaDestination) -> Void

    private static let endpoint = URL(string: "https://vatma.ru/gaga/ios/index.html")!
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()
    private static let format = "<meta name=\"gaga-interface\" content=\"1\">"
    private static let policy = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"

    private static var bundledDocument: String? {
        guard let file = Bundle.main.url(forResource: "GagarkaDashboard", withExtension: "html"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return validated(text)
    }

    private var active: Bool { isVisible && scenePhase == .active }

    var body: some View {
        Group {
            if let document, !webViewFailed {
                DashboardWebView(document: document, open: open, onFailure: { webViewFailed = true })
            } else {
                GagarkaToday(showRecords: { open(.records) }, showGlasses: { open(.glasses) })
            }
        }
        .background(GagarkaPalette.canvas)
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                await updateDocument()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private static func validated(_ html: String) -> String? {
        guard html.hasPrefix("<!doctype html>"), html.contains(format),
              let head = html.range(of: "<head>") else { return nil }
        var result = html
        result.insert(contentsOf: policy, at: head.upperBound)
        return result
    }

    @MainActor private func updateDocument() async {
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await Self.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == Self.endpoint,
                  http.statusCode == 200, http.mimeType == "text/html" else { return }
            let limit = 64 * 1024
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return }
                data.append(byte)
            }
            guard !Task.isCancelled, let html = String(data: data, encoding: .utf8),
                  let updated = Self.validated(html), updated != document else { return }
            document = updated
            webViewFailed = false
        } catch {
            // Keep the last usable interface while the server is unavailable.
        }
    }
}

private struct DashboardWebView: UIViewRepresentable {
    let document: String
    let open: (GagarkaDestination) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.open = open
        coordinator.onFailure = onFailure
        guard coordinator.document != document else { return }
        coordinator.document = document
        webView.loadHTMLString(document, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var document: String?
        var open: ((GagarkaDestination) -> Void)?
        var onFailure: (() -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url, navigationAction.targetFrame?.isMainFrame == true else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .other && url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard navigationAction.navigationType == .linkActivated, url.scheme == "gaga-ui",
                  url.path.isEmpty, url.query == nil, url.fragment == nil, url.port == nil,
                  url.user == nil, url.password == nil,
                  let host = url.host, let destination = GagarkaDestination(rawValue: host) else { return }
            open?(destination)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure?() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure?() }
    }
}
