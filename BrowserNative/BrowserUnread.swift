import UIKit
import WebKit

@MainActor
final class BrowserUnread: NSObject, WKScriptMessageHandler {
    private weak var browser: BrowserController?
    private var observed = Set<String>()
    private var latest: [String: String] = [:]
    private var known: [String: Int] = [:]
    private var generation = 0
    private static let source: String? = {
        guard let url = Bundle.main.url(forResource: "site-unread", withExtension: "js", subdirectory: "BrowserUI/assets") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
    static var resourceAvailable: Bool { source != nil }

    init(browser: BrowserController) {
        self.browser = browser
        super.init()
    }

    static func provider(for url: URL?) -> String? {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        if ["vk.com", "vk.ru"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return "vk" }
        if host == "avito.ru" || host.hasSuffix(".avito.ru") { return "avito" }
        return nil
    }

    func interruptObservation() {
        generation += 1
        browser?.messageNotifications.interruptAlerts()
    }

    func forget(_ id: String) {
        generation += 1
        observed.remove(id)
        latest = latest.filter { $0.value != id }
    }

    func requestRefresh() {
        guard let browser, !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop else { return }
        browser.ui?.evaluateJavaScript("window.atmaMessageBadgesChanged?.()", completionHandler: nil)
    }

    // This isolated handler accepts only an invalidation, never a count supplied by a page.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "atmaUnread", message.frameInfo.isMainFrame, message.body as? String == "changed",
              UIApplication.shared.applicationState == .active, let browser,
              !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop,
              let view = message.webView, let url = view.url, let provider = Self.provider(for: url),
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host.lowercased() == url.host?.lowercased(),
              let tab = browser.model.workspaceTabs.first(where: { browser.renderers[$0.id] === view }),
              !tab.isPrivate, !tab.isPrivateDesktop, observed.contains(tab.id) else { return }
        if latest[provider] == nil || (browser.mode == "browse" && browser.model.activeTabId == tab.id) {
            latest[provider] = tab.id
        }
        requestRefresh()
    }

    static func retainedCounts(_ known: [String: Int], providers: Set<String>, openProviders: Set<String>) -> [String: Int] {
        known.filter { providers.contains($0.key) && openProviders.contains($0.key) }
    }

    private func visibleKnown(providers: Set<String>) -> [String: Int] {
        guard let browser, !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop,
              UIApplication.shared.applicationState == .active else { return [:] }
        let openProviders = Set(browser.model.workspaceTabs.filter { !$0.isPrivate && !$0.isPrivateDesktop }
            .compactMap { tab in
                Self.provider(for: URL(string: tab.url)) ?? Self.provider(for: browser.renderers[tab.id]?.url)
            })
        return Self.retainedCounts(known, providers: providers, openProviders: openProviders)
    }

    func counts(providers: Set<String>) async -> [String: Int] {
        guard let browser, let source = Self.source, !browser.model.active.isPrivateDesktop,
              !browser.model.active.isPrivate, UIApplication.shared.applicationState == .active else { return [:] }
        generation += 1
        let request = generation
        var watching = Set<String>()
        let tabs = browser.model.workspaceTabs.reversed().filter { !$0.isPrivate && !$0.isPrivateDesktop }
        let openProviders = Set(tabs.compactMap { tab in
            Self.provider(for: URL(string: tab.url)) ?? Self.provider(for: browser.renderers[tab.id]?.url)
        })
        var result = Self.retainedCounts(known, providers: providers, openProviders: openProviders)
        for provider in providers.sorted() {
            let priorSource = latest[provider]
            let siteTabs = tabs.filter { tab in
                Self.provider(for: URL(string: tab.url)) == provider || Self.provider(for: browser.renderers[tab.id]?.url) == provider
            }
            let selectedSource = [browser.mode == "browse" ? browser.model.activeTabId : nil, priorSource]
                .compactMap { $0 }.first { id in siteTabs.contains { $0.id == id } }
            var candidates = siteTabs.filter { tab in
                guard let view = browser.renderers[tab.id], !view.isLoading, !tab.loading, tab.error == nil else { return false }
                return Self.provider(for: view.url) == provider
            }
            // Prefer the visible site, then the most recently changed tab. A stale duplicate
            // must never override an explicit zero by contributing its old maximum.
            for id in [latest[provider], browser.mode == "browse" ? browser.model.activeTabId : nil] {
                if let id, let index = candidates.firstIndex(where: { $0.id == id }) {
                    let first = candidates.remove(at: index)
                    candidates.insert(first, at: 0)
                }
            }
            var found = false
            for tab in candidates.prefix(4) {
                guard request == generation, !browser.model.active.isPrivateDesktop, !browser.model.active.isPrivate,
                      UIApplication.shared.applicationState == .active else { return visibleKnown(providers: providers) }
                guard let view = browser.renderers[tab.id], let page = view.url, Self.provider(for: page) == provider else { continue }
                watching.insert(tab.id)
                guard let raw = try? await view.evaluateJavaScript(source, in: nil, contentWorld: .defaultClient),
                      browser.renderers[tab.id] === view, view.url == page, !view.isLoading,
                      browser.model.workspaceTabs.contains(where: { $0.id == tab.id && !$0.isPrivate && !$0.isPrivateDesktop && !$0.loading && $0.error == nil }),
                      let value = raw as? [String: Any], value["provider"] as? String == provider,
                      let count = value["count"] as? Int, (0...999).contains(count) else { continue }
                if !found && (selectedSource == nil || tab.id == selectedSource || known[provider] == nil) {
                    found = true
                    result[provider] = count
                    // Retain this choice on return to the desktop unless another tab just changed.
                    if latest[provider] == priorSource { latest[provider] = tab.id }
                }
            }
        }
        guard request == generation, !browser.model.active.isPrivateDesktop, !browser.model.active.isPrivate,
              UIApplication.shared.applicationState == .active else { return visibleKnown(providers: providers) }
        for id in observed.subtracting(watching) {
            browser.renderers[id]?.evaluateJavaScript("window.__atmaStopUnread?.()", in: nil, in: .defaultClient, completionHandler: nil)
            observed.remove(id)
        }
        observed = watching
        latest = latest.filter { providers.contains($0.key) && openProviders.contains($0.key) }
        known = result
        browser.messageNotifications.update(result, in: browser)
        return result
    }
}
