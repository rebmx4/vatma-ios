import UIKit
import WebKit

@MainActor
final class BrowserUIStartup: NSObject {
    enum Trigger: String {
        case launch, webContentTerminated, interfaceUnresponsive, listenerInterrupted, manualRetry, foregroundAfterFailure
    }

    private unowned let browser: BrowserController
    private let cover = UIView()
    private let message = UILabel()
    private let restartHint = UILabel()
    private let retryButton = BrowserPressButton(type: .system)
    private let diagnosticsButton = BrowserPressButton(type: .system)
    private let journal = BrowserStartupJournal()
    private var diagnostics: [String] = []
    private var startupID: UUID?
    private var attemptID: String?
    private var navigation: WKNavigation?
    private var timeout: Task<Void, Never>?
    private var scheduledRetry: Task<Void, Never>?
    private var retryCount = 0
    private var backgrounded = false
    private var failed = false
    private var startupTime: TimeInterval?
    private var text: BrowserLocalization { BrowserLocalization(language: browser.interfaceLanguage) }
    var isReady: Bool { browser.server.port != 0 && cover.superview == nil }

    init(browser: BrowserController) {
        self.browser = browser
        super.init()
        cover.backgroundColor = .systemBackground
        cover.accessibilityViewIsModal = true
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = .label
        restartHint.font = .preferredFont(forTextStyle: .subheadline)
        restartHint.adjustsFontForContentSizeCategory = true
        restartHint.textAlignment = .center
        restartHint.numberOfLines = 0
        restartHint.textColor = .secondaryLabel
        retryButton.addAction(UIAction { [weak self] _ in self?.start(.manualRetry) }, for: .touchUpInside)
        diagnosticsButton.addAction(UIAction { [weak self] _ in self?.copyDiagnostics() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [message, restartHint, retryButton, diagnosticsButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resumed(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(leavingForeground(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(suspended(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.trailingAnchor, constant: -24)
        ])
    }

    func start(_ trigger: Trigger = .launch) {
        guard startupID == nil else { return }
        let id = UUID()
        startupID = id
        startupTime = ProcessInfo.processInfo.systemUptime
        retryCount = 0
        failed = false
        diagnostics = [trigger.rawValue]
        if trigger != .launch { saveIncident(id) }
        if cover.superview == nil {
            cover.backgroundColor = browser.view.backgroundColor ?? .systemBackground
            cover.frame = browser.view.bounds
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            browser.view.addSubview(cover)
        }
        message.text = trigger == .launch ? nil : text.label("startup.loading")
        if trigger == .launch { browser.continuity.prepareFrame(in: cover) }
        else { browser.continuity.removeFrame() }
        restartHint.isHidden = true
        retryButton.isHidden = true
        diagnosticsButton.isHidden = true
        restartHint.text = text.label("startup.hint")
        retryButton.setTitle(text.label("startup.tryAgain"), for: .normal)
        diagnosticsButton.setTitle(text.label("startup.copyReport"), for: .normal)
        let restartServer = trigger == .manualRetry || trigger == .foregroundAfterFailure
        if restartServer || trigger == .webContentTerminated || trigger == .interfaceUnresponsive { browser.installBrowserUI() }
        browser.ui.accessibilityElementsHidden = true
        load(startup: id, restartServer: restartServer)
    }

    func receiveReady(attemptID: String, stylesReady: Bool) {
        guard attemptID == self.attemptID, browser.server.port != 0 else { return }
        guard stylesReady else { retry("Missing UI stylesheets"); return }
        logTiming("Browser interface ready")
        if let startupID, retryCount > 0 || diagnostics.first != Trigger.launch.rawValue {
            diagnostics.append("Interface ready")
            saveIncident(startupID)
        }
        clearNavigation()
        startupID = nil
        browser.continuity.interfaceReady()
        cover.removeFromSuperview()
        browser.ui.accessibilityElementsHidden = false
    }

    func navigationFailed(_ navigation: WKNavigation?, error: NSError) {
        guard let navigation, navigation === self.navigation else { return }
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        retry("Navigation failed: \(Self.errorCode(error))")
    }

    func navigationFinished(_ navigation: WKNavigation?) {
        guard let navigation, navigation === self.navigation else { return }
        diagnostics.append("Navigation finished")
    }

    func processDidTerminate() {
        if attemptID != nil {
            retry("WebKit UI process terminated", recreateUI: true)
        } else if startupID == nil {
            start(.webContentTerminated)
        }
    }

    private func listenerInterrupted() {
        if attemptID != nil {
            retry("Local UI listener was interrupted")
        } else if startupID == nil {
            start(.listenerInterrupted)
        }
    }

    private func load(startup: UUID, restartServer: Bool) {
        clearNavigation()
        browser.ui.stopLoading()
        diagnostics.append("Attempt \(retryCount + 1)" + (restartServer ? " (listener restart)" : ""))
        browser.server.start(restart: restartServer, onInterruption: { [weak self] in self?.listenerInterrupted() }) { [weak self] result in
            guard let self, self.startupID == startup else { return }
            switch result {
            case .success(let url):
                guard url.port == Int(self.browser.server.port) else {
                    self.retry("Local UI listener stopped before navigation")
                    return
                }
                self.logTiming("Local UI listener ready")
                self.navigate(to: url)
            case .failure(let error):
                self.showFailure("Local UI server: \(Self.errorCode(error as NSError))")
            }
        }
    }

    func logTiming(_ stage: String) {
        guard LocalUIServer.diagnosticsEnabled, let startupTime else { return }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - startupTime) * 1000)
        LocalUIServer.diagnostic("\(stage): +\(elapsed) ms from native startup")
    }

    private func navigate(to rootURL: URL) {
        let id = UUID().uuidString
        let url = rootURL.appending(queryItems: [
            URLQueryItem(name: "startup", value: id),
            URLQueryItem(name: "desktopRegion", value: Locale.autoupdatingCurrent.region?.identifier)
        ])
        attemptID = id
        navigation = browser.ui.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        guard navigation != nil else { retry("Navigation did not start"); return }
        watchNavigation()
    }

    private func watchNavigation() {
        timeout?.cancel()
        guard !backgrounded, let id = attemptID else { return }
        let seconds = retryCount == 0 ? 10 : 12
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.attemptID == id else { return }
            self.retry("UI did not signal readiness")
        }
    }

    private func retry(_ reason: String, recreateUI: Bool = false) {
        guard let startupID, retryCount < 2 else { showFailure(reason); return }
        diagnostics.append(reason)
        LocalUIServer.diagnostic("Retrying startup: \(reason)")
        saveIncident(startupID)
        retryCount += 1
        let restartServer = retryCount == 2
        let rebuild = recreateUI || restartServer
        clearNavigation()
        browser.ui.stopLoading()
        browser.continuity.removeFrame()
        message.text = text.label("startup.reopening")
        let delay = retryCount == 1 ? 150 : 500
        scheduledRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self, self.startupID == startupID else { return }
            self.scheduledRetry = nil
            if rebuild {
                self.browser.installBrowserUI()
                self.browser.ui.accessibilityElementsHidden = true
            }
            self.load(startup: startupID, restartServer: restartServer)
        }
    }

    private func showFailure(_ reason: String) {
        let incidentID = startupID
        clearNavigation()
        scheduledRetry?.cancel()
        scheduledRetry = nil
        startupID = nil
        failed = true
        browser.ui.stopLoading()
        browser.continuity.removeFrame()
        diagnostics.append(reason)
        if let incidentID { saveIncident(incidentID) }
        NSLog("[ATMA UI] Startup failed: %@", diagnostics.joined(separator: " | "))
        message.text = text.label("startup.unavailable")
        restartHint.isHidden = false
        retryButton.isHidden = false
        diagnosticsButton.isHidden = false
    }

    private func copyDiagnostics() {
        UIPasteboard.general.setItems([["public.utf8-plain-text": journal.report() ?? ([versionHeading] + diagnostics).joined(separator: "\n")]],
                                      options: [.localOnly: true])
        diagnosticsButton.setTitle(text.label("startup.copied"), for: .normal)
    }

    func recordPageRecovery(_ event: String) {
        guard !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop else { return }
        journal.record(id: UUID(), version: versionHeading, events: [event])
    }

    func recordMediaDiagnostics(id: UUID, events: [String]) {
        guard !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop else { return }
        journal.record(id: id, version: versionHeading, events: events)
    }

    func supportReport() -> String? { journal.report() }

    func shareSupportReport() throws {
        guard let report = supportReport(), browser.presentedViewController == nil else {
            throw BrowserFailure.invalid(text.label("startup.reportUnavailable"))
        }
        let activity = UIActivityViewController(activityItems: [report], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = browser.view
            popover.sourceRect = CGRect(x: browser.view.bounds.midX, y: browser.view.bounds.midY, width: 1, height: 1)
        }
        browser.present(activity, animated: true)
    }

    private func saveIncident(_ id: UUID) {
        journal.record(id: id, version: versionHeading, events: diagnostics)
    }

    private var versionHeading: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "ATMA \(version) (\(build)), iOS \(UIDevice.current.systemVersion)"
    }

    private static func errorCode(_ error: NSError) -> String {
        switch error.domain {
        case NSURLErrorDomain: return "URL \(error.code)"
        case WKError.errorDomain: return "WebKit \(error.code)"
        case NSPOSIXErrorDomain: return "POSIX \(error.code)"
        case NSCocoaErrorDomain: return "Cocoa \(error.code)"
        default: return "code \(error.code)"
        }
    }

    @objc private func leavingForeground(_ notification: Notification) {
        browser.unread.interruptObservation()
        browser.continuity.captureFrame()
    }

    @objc private func suspended(_ notification: Notification) {
        backgrounded = true
        browser.continuity.savePosition()
        timeout?.cancel()
        timeout = nil
        browser.pageRecovery.pauseChecks()
    }

    @objc private func resumed(_ notification: Notification) {
        backgrounded = false
        if failed { start(.foregroundAfterFailure) }
        else {
            watchNavigation()
            browser.continuity.restoreInterruptedPage()
            browser.syncCurrentPageOnResume()
            browser.unread.requestRefresh()
            Task { [weak browser = self.browser] in
                guard let browser else { return }
                if await browser.messageNotifications.reconcilePermission() { browser.publish() }
            }
        }
    }

    private func clearNavigation() {
        attemptID = nil
        navigation = nil
        timeout?.cancel()
        timeout = nil
    }
}

extension BrowserController {
    func reportPageDiagnostics(_ stage: String, webView: WKWebView? = nil) {
        guard LocalUIServer.diagnosticsEnabled, let page = webView ?? ui else { return }
        if isPrivateRenderer(page) { return }
        LocalUIServer.diagnostic("\(stage): loading=\(page.isLoading), host=\(page.url?.host ?? "nil"), port=\(page.url?.port ?? 0)")
        page.evaluateJavaScript("JSON.stringify({ready:document.readyState,title:document.title,bodyChildren:document.body?.children.length||0,home:!!document.getElementById('go-home'),mode:document.body?.dataset.mode,heading:document.querySelector('h1')?.textContent?.slice(0,100),errors:window.__atmaStartupErrors||[]})") { result, error in
            if let error {
                let failure = error as NSError
                LocalUIServer.diagnostic("DOM evaluation: \(failure.domain) \(failure.code)")
            } else { LocalUIServer.diagnostic("DOM: \(result as? String ?? "nil")") }
        }
    }

    func installBrowserUI() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        if LocalUIServer.diagnosticsEnabled {
            let source = """
            window.__atmaStartupErrors = [];
            const recordStartupError = value => {
                if (window.__atmaStartupErrors.length < 20) window.__atmaStartupErrors.push(String(value).slice(0, 300));
            };
            addEventListener('error', event => recordStartupError(event.message || ('resource: ' + (event.target.src || event.target.href || event.target.tagName))), true);
            addEventListener('unhandledrejection', event => recordStartupError(event.reason));
            """
            configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "atma")
        let replacement = BrowserChromeWebView(frame: .zero, configuration: configuration)
        replacement.accessibilityIdentifier = "atma.ui"
        replacement.navigationDelegate = self
        replacement.isOpaque = false
        replacement.scrollView.isOpaque = false
        replacement.scrollView.isScrollEnabled = false
        replacement.scrollView.contentInsetAdjustmentBehavior = .never
        let previous = ui
        ui = replacement
        if let previous {
            previous.siteIsland.remove()
            previous.configuration.userContentController.removeScriptMessageHandler(forName: "atma", contentWorld: .page)
            previous.navigationDelegate = nil
            previous.stopLoading()
            browserViewport.insertSubview(replacement, aboveSubview: previous)
            previous.removeFromSuperview()
            addressEditingTabID = nil
        } else {
            browserViewport.addSubview(replacement)
        }
        refreshNativeBackdrop()
        view.setNeedsLayout()
    }
}
