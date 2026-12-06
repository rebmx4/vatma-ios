import UIKit
import WebKit

@MainActor
final class BrowserPageRecovery: NSObject, UIGestureRecognizerDelegate {
    static let terminatedMessage = "WebKit ended this tab's content process. Reload the tab to continue."
    private unowned let browser: BrowserController
    private var currentProbe: UUID?
    private var timeout: Task<Void, Never>?
    private var nextProbe = Date.distantPast

    init(browser: BrowserController) { self.browser = browser }

    func observeTaps(in view: UIView) {
        let tap = UITapGestureRecognizer(target: self, action: #selector(touched))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    @objc private func touched() { checkVisiblePage() }

    func pauseChecks() {
        currentProbe = nil
        timeout?.cancel()
        timeout = nil
        nextProbe = .distantPast
    }

    func checkVisiblePage() {
        guard UIApplication.shared.applicationState == .active, browser.mode == "browse",
              browser.panel == nil, browser.addressEditingTabID == nil, browser.presentedViewController == nil,
              currentProbe == nil, Date() >= nextProbe, let ui = browser.ui,
              browser.uiStartup.isReady,
              ui.url?.host == "127.0.0.1", ui.url?.port == Int(browser.server.port) else { return }
        nextProbe = Date().addingTimeInterval(2)
        let tabID = browser.model.activeTabId
        probe(ui, stillCurrent: { [weak self, weak ui] in
            guard let self, let ui else { return false }
            return self.browser.ui === ui && self.browser.uiStartup.isReady
        }, response: { [weak self] in self?.checkSite(tabID: tabID) },
           unresponsive: { [weak self] in self?.browser.uiStartup.start(.interfaceUnresponsive) })
    }

    private func checkSite(tabID: String) {
        guard browser.model.activeTabId == tabID, browser.mode == "browse", browser.panel == nil,
              browser.addressEditingTabID == nil,
              let page = browser.currentRenderer, let document = page.url,
              !browser.isPageLoading(page) else { return }
        if browser.model.active.error == Self.terminatedMessage {
            offerRecovery(for: page)
            return
        }
        probe(page, stillCurrent: { [weak self, weak page] in
            guard let self, let page else { return false }
            return self.browser.currentRenderer === page && self.browser.mode == "browse" && self.browser.panel == nil
                && self.browser.addressEditingTabID == nil && self.browser.presentedViewController == nil
                && page.url == document && !self.browser.isPageLoading(page)
        }, response: {}, unresponsive: { [weak self, weak page] in
            guard let self, let page else { return }
            self.browser.uiStartup.recordPageRecovery("Site WebKit did not respond to two checks")
            self.offerRecovery(for: page)
        })
    }

    private func probe(_ view: WKWebView, retry: Bool = true, stillCurrent: @escaping () -> Bool,
                       response: @escaping () -> Void, unresponsive: @escaping () -> Void) {
        let id = UUID()
        currentProbe = id
        timeout = Task { [weak self, weak view] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.currentProbe == id, !Task.isCancelled else { return }
            self.currentProbe = nil
            self.timeout = nil
            guard UIApplication.shared.applicationState == .active, let view, stillCurrent() else { return }
            if retry {
                self.probe(view, retry: false, stillCurrent: stillCurrent, response: response, unresponsive: unresponsive)
            } else { unresponsive() }
        }
        view.evaluateJavaScript("true", in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.currentProbe == id else { return }
            self.currentProbe = nil
            self.timeout?.cancel()
            self.timeout = nil
            if case .success = result, UIApplication.shared.applicationState == .active, stillCurrent() { response() }
        }
    }

    func processEnded(_ page: WKWebView) {
        guard page === browser.currentRenderer else { return }
        pauseChecks()
        browser.uiStartup.recordPageRecovery("Site WebKit process terminated")
        offerRecovery(for: page)
    }

    private func offerRecovery(for page: WKWebView) {
        browser.expandShortcutToolbar()
        guard UIApplication.shared.applicationState == .active, browser.mode == "browse", browser.panel == nil,
              browser.presentedViewController == nil, page === browser.currentRenderer,
              (try? AddressResolver.validated(browser.model.active.url)) != nil else { return }
        nextProbe = Date().addingTimeInterval(12)
        let alert = UIAlertController(
            title: NSLocalizedString("pageRecovery.title", value: "Page isn’t responding", comment: "Unresponsive website"),
            message: NSLocalizedString("pageRecovery.message", value: "You can reopen the current page.", comment: "Website recovery"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("pageRecovery.wait", value: "Wait", comment: "Cancel website recovery"), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("pageRecovery.restore", value: "Recover tab", comment: "Recover website tab"), style: .default) { [weak self, weak page] _ in
            guard let page else { return }
            self?.restoreCurrentPage(page)
        })
        browser.present(alert, animated: true)
    }

    func restoreCurrentPage(_ page: WKWebView) {
        guard browser.mode == "browse", page === browser.currentRenderer,
              let url = try? AddressResolver.validated(browser.model.active.url) else { return }
        let tab = browser.model.active
        browser.removeRenderer(for: tab.id, closingTab: false)
        try? browser.open(URLRequest(url: url))
    }
}
