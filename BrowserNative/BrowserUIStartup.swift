import UIKit
import WebKit

@MainActor
final class BrowserUIStartup: NSObject {
    private unowned let browser: BrowserController
    private let cover = UIView()
    private let message = UILabel()
    private let retryButton = UIButton(type: .system)
    private var startupID: UUID?
    private var attemptID: String?
    private var navigation: WKNavigation?
    private var timeout: Task<Void, Never>?
    private var scheduledRetry: Task<Void, Never>?
    private var retryCount = 0
    private var backgrounded = false
    private var failed = false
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
        retryButton.setTitle("Повторить", for: .normal)
        retryButton.addAction(UIAction { [weak self] _ in self?.start(recreateUI: true) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [message, retryButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(stack)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resumed(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(suspended(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.trailingAnchor, constant: -24)
        ])
    }

    func start(recreateUI: Bool = false) {
        guard startupID == nil else { return }
        let id = UUID()
        startupID = id
        retryCount = 0
        failed = false
        if cover.superview == nil {
            cover.frame = browser.view.bounds
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            browser.view.addSubview(cover)
        }
        message.text = "Загрузка ATMA…"
        retryButton.isHidden = true
        if recreateUI { browser.installBrowserUI() }
        browser.ui.accessibilityElementsHidden = true
        load(startup: id)
    }

    func receiveReady(attemptID: String, stylesReady: Bool) {
        guard attemptID == self.attemptID, browser.server.port != 0 else { return }
        guard stylesReady else { retry("Missing UI stylesheets"); return }
        clearNavigation()
        startupID = nil
        cover.removeFromSuperview()
        browser.ui.accessibilityElementsHidden = false
    }

    func navigationFailed(_ navigation: WKNavigation?, error: NSError) {
        guard let navigation, navigation === self.navigation else { return }
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        retry("Navigation failed: \(error.domain) \(error.code)")
    }

    func processDidTerminate() {
        if attemptID != nil {
            retry("WebKit UI process terminated", recreateUI: true)
        } else if startupID == nil {
            start(recreateUI: true)
        }
    }

    private func listenerInterrupted() {
        if attemptID != nil {
            retry("Local UI listener was interrupted")
        } else if startupID == nil {
            start()
        }
    }

    private func load(startup: UUID) {
        clearNavigation()
        browser.ui.stopLoading()
        browser.server.start(onInterruption: { [weak self] in self?.listenerInterrupted() }) { [weak self] result in
            guard let self, self.startupID == startup else { return }
            switch result {
            case .success(let url):
                guard url.port == Int(self.browser.server.port) else {
                    self.retry("Local UI listener stopped before navigation")
                    return
                }
                self.navigate(to: url)
            case .failure(let error):
                self.showFailure("Local UI server: \(error.localizedDescription)")
            }
        }
    }

    private func navigate(to rootURL: URL) {
        let id = UUID().uuidString
        let url = rootURL.appending(queryItems: [
            URLQueryItem(name: "startup", value: id),
            URLQueryItem(name: "desktopRegion", value: Locale.autoupdatingCurrent.region?.identifier)
        ])
        attemptID = id
        navigation = browser.ui.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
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
        LocalUIServer.diagnostic("Retrying startup: \(reason)")
        retryCount += 1
        let rebuild = recreateUI || retryCount == 2
        clearNavigation()
        browser.ui.stopLoading()
        message.text = "Восстанавливаем интерфейс ATMA…"
        let delay = retryCount == 1 ? 150 : 500
        scheduledRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self, self.startupID == startupID else { return }
            self.scheduledRetry = nil
            if rebuild {
                self.browser.installBrowserUI()
                self.browser.ui.accessibilityElementsHidden = true
            }
            self.load(startup: startupID)
        }
    }

    private func showFailure(_ reason: String) {
        clearNavigation()
        scheduledRetry?.cancel()
        scheduledRetry = nil
        startupID = nil
        failed = true
        browser.ui.stopLoading()
        LocalUIServer.diagnostic("Startup failed: \(reason)")
        message.text = "Не удалось загрузить интерфейс ATMA."
        retryButton.isHidden = false
    }

    @objc private func suspended(_ notification: Notification) {
        backgrounded = true
        timeout?.cancel()
        timeout = nil
    }

    @objc private func resumed(_ notification: Notification) {
        backgrounded = false
        if failed { start(recreateUI: true) }
        else { watchNavigation() }
    }

    private func clearNavigation() {
        attemptID = nil
        navigation = nil
        timeout?.cancel()
        timeout = nil
    }
}

extension BrowserController {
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
        let replacement = WKWebView(frame: .zero, configuration: configuration)
        replacement.accessibilityIdentifier = "atma.ui"
        replacement.navigationDelegate = self
        replacement.isOpaque = false
        replacement.backgroundColor = .systemBackground
        replacement.scrollView.isScrollEnabled = false
        replacement.scrollView.contentInsetAdjustmentBehavior = .never
        let previous = ui
        ui = replacement
        if let previous {
            previous.configuration.userContentController.removeScriptMessageHandler(forName: "atma", contentWorld: .page)
            previous.navigationDelegate = nil
            previous.stopLoading()
            browserViewport.insertSubview(replacement, aboveSubview: previous)
            previous.removeFromSuperview()
            addressEditingTabID = nil
        } else {
            browserViewport.addSubview(replacement)
        }
        view.setNeedsLayout()
    }
}
