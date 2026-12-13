import UIKit
import WebKit

enum BrowserPiPComparisonMode: String, CaseIterable {
    case webkit, player, blocker, background

    var hasPlayer: Bool { self != .webkit }
    var hasBlocker: Bool { self == .blocker || self == .background }
}

enum BrowserPiPComparisonPolicy {
    private static let hosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com"]
    private static let home = URL(string: "https://m.youtube.com/")!

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              hosts.contains(host), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return true
    }

    // The bundled UI supplies only a mode. Do not forward a tab's entire
    // address, referrer, playlist, search, timestamps or tracking parameters.
    static func startURL(from url: URL?) -> URL {
        guard let url, allows(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == "/watch" else { return home }
        let ids = parts.queryItems?.filter { $0.name == "v" } ?? []
        guard ids.count == 1, let id = ids[0].value, id.utf8.count == 11,
              id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return home }
        return URL(string: "https://m.youtube.com/watch?v=\(id)") ?? home
    }
}

@MainActor
extension BrowserController {
    private var canOpenPiPComparison: Bool {
        panel == "support" && !model.active.isPrivate && !model.active.isPrivateDesktop &&
        presentedViewController == nil && viewIfLoaded?.window != nil
    }

    func preparePiPComparison(_ body: [String: Any], ready: @escaping (BrowserPiPComparison?) -> Void) {
        guard canOpenPiPComparison, body.count == 1, let name = body["mode"] as? String,
              let testMode = BrowserPiPComparisonMode(rawValue: name) else {
            ready(nil)
            return
        }
        let tabID = model.activeTabId
        let prepare: (WKContentRuleList?) -> Void = { [weak self] list in
            // Rule compilation can complete after the user closes Support.
            guard let self, self.canOpenPiPComparison, self.model.activeTabId == tabID else {
                ready(nil)
                return
            }
            ready(BrowserPiPComparison(browser: self, mode: testMode, ruleList: list))
        }
        if testMode.hasBlocker { blocker.rulesForComparison(prepare) }
        else { prepare(nil) }
    }

    func openPiPComparison(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        preparePiPComparison(body) { [weak self] test in
            guard let self, let test, UIApplication.shared.applicationState == .active else {
                reply(nil, CocoaError(.userCancelled).localizedDescription)
                return
            }
            let url = BrowserPiPComparisonPolicy.startURL(from: self.mode == "browse" ? self.currentRenderer?.url : nil)
            let host = UINavigationController(rootViewController: test)
            host.modalPresentationStyle = .fullScreen
            host.overrideUserInterfaceStyle = self.view.traitCollection.userInterfaceStyle
            test.loadViewIfNeeded()
            self.present(host, animated: true)
            test.page.load(URLRequest(url: url))
            reply(true, nil)
        }
    }
}

// Kept separate from BrowserMediaController so the comparison page cannot
// become a regular tab, own remote controls or replace the active player.
@MainActor
private final class PiPComparisonTrace: NSObject, WKScriptMessageHandler {
    private weak var browser: BrowserController?
    private weak var page: WKWebView?
    private let mode: BrowserPiPComparisonMode
    private let id = UUID()
    private let started = ProcessInfo.processInfo.systemUptime
    private var events: [String] = []

    init(browser: BrowserController, page: WKWebView, mode: BrowserPiPComparisonMode) {
        self.browser = browser
        self.page = page
        self.mode = mode
        super.init()
    }

    func record(_ event: String) {
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        events.append("PiP \(mode.rawValue) +\(elapsed) ms: \(event)")
        if events.count > 32 { events.remove(at: 1) }
        browser?.uiStartup.recordMediaDiagnostics(id: id, events: events)
    }

    func finish() {
        page = nil
        record("close")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let page, message.webView === page, message.frameInfo.isMainFrame,
              let url = page.url, BrowserPiPComparisonPolicy.allows(url),
              BrowserMediaPolicy.matches(page: url, scheme: message.frameInfo.securityOrigin.protocol,
                                         host: message.frameInfo.securityOrigin.host, port: message.frameInfo.securityOrigin.port),
              let body = message.body as? [String: Any], body["version"] as? Int == 1,
              let event = BrowserMediaController.allowedDiagnosticEvent(body) else { return }
        record(event)
    }
}

@MainActor
final class BrowserPiPComparison: UIViewController, WKNavigationDelegate {
    private static let lockEvents = [UIApplication.protectedDataWillBecomeUnavailableNotification,
                                     UIApplication.protectedDataDidBecomeAvailableNotification,
                                     UIApplication.didEnterBackgroundNotification]
    let page: WKWebView
    private let mode: BrowserPiPComparisonMode
    private let trace: PiPComparisonTrace
    private var closed = false

    init?(browser: BrowserController, mode: BrowserPiPComparisonMode, ruleList: WKContentRuleList?) {
        guard !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop,
              mode.hasBlocker == (ruleList != nil) else { return nil }
        self.mode = mode
        let config = WKWebViewConfiguration()
        config.websiteDataStore = browser.model.store(for: browser.model.active)
        config.userContentController = WKUserContentController()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        // In all player modes the same script as in ordinary ATMA tabs
        // enforces user intent. Plain WebKit uses only the system policy.
        if mode.hasPlayer { config.mediaTypesRequiringUserActionForPlayback = [] }
        else { config.mediaTypesRequiringUserActionForPlayback = .all }
        if let ruleList { config.userContentController.add(ruleList) }
        BrowserPageScripts.installComparison(in: config.userContentController, mode: mode)
        let view = WKWebView(frame: .zero, configuration: config)
        page = view
        trace = PiPComparisonTrace(browser: browser, page: view, mode: mode)
        super.init(nibName: nil, bundle: nil)
        view.navigationDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = true
        view.accessibilityIdentifier = "atma.pip-comparison.\(mode.rawValue)"
        if mode.hasPlayer {
            view.configuration.userContentController.add(trace, contentWorld: .page, name: "atmaMedia")
            for name in Self.lockEvents {
                NotificationCenter.default.addObserver(self, selector: #selector(screenLockChanged(_:)), name: name, object: nil)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // A delayed navigation-controller layout must not reattach a page
        // that was already stopped while its presentation was pending.
        guard !closed else { return }
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "atma.pip-comparison.close"
        view.backgroundColor = .systemBackground
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        trace.record("open")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // AVKit also covers this controller during fullscreen presentation.
        if isBeingDismissed || navigationController?.isBeingDismissed == true { stop() }
    }

    @objc func close() {
        guard !closed else { return }
        stop()
        dismiss(animated: true)
    }

    // This page intentionally does not join the browser's media bindings.
    // Forward the same lock signals, never a Play or Pause command.
    @objc private func screenLockChanged(_ notification: Notification) {
        guard !closed, mode.hasPlayer, BrowserPiPComparisonPolicy.allows(page.url) else { return }
        let background = notification.name == UIApplication.didEnterBackgroundNotification
        if background && UIApplication.shared.isProtectedDataAvailable { return }
        let locked = background || notification.name == UIApplication.protectedDataWillBecomeUnavailableNotification
        page.callAsyncJavaScript("window.__atmaMediaPage?.setScreenLocked(locked);", arguments: ["locked": locked],
                                 in: nil, in: .page, completionHandler: nil)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        page.stopLoading()
        page.pauseAllMediaPlayback(completionHandler: nil)
        page.closeAllMediaPresentations(completionHandler: nil)
        page.navigationDelegate = nil
        let content = page.configuration.userContentController
        if mode.hasPlayer {
            for name in Self.lockEvents { NotificationCenter.default.removeObserver(self, name: name, object: nil) }
            content.removeScriptMessageHandler(forName: "atmaMedia", contentWorld: .page)
        }
        content.removeAllUserScripts()
        content.removeAllContentRuleLists()
        page.removeFromSuperview()
        trace.finish()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = !closed && navigationAction.targetFrame != nil && !navigationAction.shouldPerformDownload &&
            BrowserPiPComparisonPolicy.allows(navigationAction.request.url)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = !closed && navigationResponse.canShowMIMEType &&
            BrowserPiPComparisonPolicy.allows(navigationResponse.response.url)
        decisionHandler(allowed ? .allow : .cancel)
    }
}
