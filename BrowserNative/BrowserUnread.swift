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
        guard let url, url.scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        if ["vk.com", "vk.ru"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return "vk" }
        if host == "avito.ru" || host.hasSuffix(".avito.ru") { return "avito" }
        // Unrecognized sites are independent HTTPS origins. A number must be
        // explicitly labelled by the site's navigation in the isolated world.
        guard host.utf8.count <= 253,
              host.range(of: #"(?:^|\.)(?:vk\.(?:com|ru)|avito\.ru)\."#, options: .regularExpression) == nil,
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return "site:" + host
    }

    static func isValidRequest(_ keys: [String]) -> Bool {
        guard keys.count <= 34 else { return false }
        return keys.allSatisfy { key in
            if key == "vk" || key == "avito" { return true }
            guard key.hasPrefix("site:"), key.utf8.count <= 258 else { return false }
            return provider(for: URL(string: "https://" + String(key.dropFirst(5)))) == key
        }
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

    // A suspended renderer may never answer. Only the first callback may resume
    // the read, even if WebKit replies after the timeout or after a tab switch.
    @MainActor
    private final class PendingRead {
        var continuation: CheckedContinuation<Any?, Never>?

        func finish(_ raw: Any?) {
            let pending = continuation
            continuation = nil
            pending?.resume(returning: raw)
        }
    }

    private func read(_ source: String, in view: WKWebView, timeout: TimeInterval) async -> Any? {
        await withCheckedContinuation { continuation in
            let pending = PendingRead()
            pending.continuation = continuation
            view.evaluateJavaScript(source, in: nil, in: .defaultClient) { result in
                pending.finish(try? result.get())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { pending.finish(nil) }
        }
    }

    static func sourceID(active: String?, latest: String?, available: Set<String>) -> String? {
        [active, latest].compactMap { $0 }.first(where: available.contains)
    }

    func readings(providers: Set<String>) async -> (counts: [String: Int], statuses: [String: String]) {
        guard let browser, let source = Self.source, !browser.model.active.isPrivateDesktop,
              !browser.model.active.isPrivate, UIApplication.shared.applicationState == .active else { return ([:], [:]) }
        generation += 1
        let request = generation
        var watching = Set<String>()
        let tabs = browser.model.workspaceTabs.reversed().filter { !$0.isPrivate && !$0.isPrivateDesktop }
        let byProvider = Dictionary(grouping: tabs) { tab in
            Self.provider(for: browser.renderers[tab.id]?.url ?? URL(string: tab.url)) ?? ""
        }
        let openProviders = Set(byProvider.keys)
        var result = Self.retainedCounts(known, providers: providers, openProviders: openProviders)
        var statuses: [String: String] = [:]
        // Bound the additional time spent on suspended general sites, even
        // with many tabs. A healthy renderer usually replies within one frame.
        let priority = ["vk", "avito"].filter { providers.contains($0) }
        let declared = providers.filter { $0.hasPrefix("site:") && openProviders.contains($0) }.sorted()
        let additionalTimeout = min(0.8, 1.6 / Double(max(1, declared.count)))
        for provider in priority + declared {
            let generic = provider.hasPrefix("site:")
            let priorSource = latest[provider]
            let siteTabs = byProvider[provider] ?? []
            if generic { result.removeValue(forKey: provider) }
            var candidates = siteTabs.filter { tab in
                guard let view = browser.renderers[tab.id], !view.isLoading, !tab.loading, tab.error == nil else { return false }
                return Self.provider(for: view.url) == provider
            }
            if siteTabs.isEmpty { statuses[provider] = "closed" }
            else if !candidates.isEmpty { statuses[provider] = "unknown" }
            else if siteTabs.contains(where: { $0.loading || browser.renderers[$0.id]?.isLoading == true }) { statuses[provider] = "loading" }
            else if siteTabs.contains(where: { $0.error != nil }) { statuses[provider] = "error" }
            else { statuses[provider] = "unloaded" }
            let selectedSource = Self.sourceID(active: browser.mode == "browse" ? browser.model.activeTabId : nil,
                                               latest: priorSource, available: Set(candidates.map { $0.id }))
            // Prefer the visible site, then the most recently changed tab. A stale duplicate
            // must never override an explicit zero by contributing its old maximum.
            for id in [latest[provider], browser.mode == "browse" ? browser.model.activeTabId : nil] {
                if let id, let index = candidates.firstIndex(where: { $0.id == id }) {
                    let first = candidates.remove(at: index)
                    candidates.insert(first, at: 0)
                }
            }
            var found = false
            for tab in candidates.prefix(generic ? 1 : 4) {
                guard request == generation, !browser.model.active.isPrivateDesktop, !browser.model.active.isPrivate,
                      UIApplication.shared.applicationState == .active else { return (visibleKnown(providers: providers), [:]) }
                guard let view = browser.renderers[tab.id], let page = view.url, Self.provider(for: page) == provider else { continue }
                if !generic { watching.insert(tab.id) }
                guard let raw = await read(source, in: view, timeout: generic ? additionalTimeout : 0.8) else {
                    if !found { statuses[provider] = "error" }
                    continue
                }
                guard browser.renderers[tab.id] === view, view.url == page, !view.isLoading,
                      browser.model.workspaceTabs.contains(where: { $0.id == tab.id && !$0.isPrivate && !$0.isPrivateDesktop && !$0.loading && $0.error == nil }),
                      let value = raw as? [String: Any], value["provider"] as? String == provider,
                      let count = value["count"] as? Int, (0...999).contains(count) else { continue }
                if !found && (selectedSource == nil || tab.id == selectedSource || (!generic && known[provider] == nil)) {
                    found = true
                    result[provider] = count
                    statuses[provider] = "ready"
                    // Retain this choice on return to the desktop unless another tab just changed.
                    if latest[provider] == priorSource { latest[provider] = tab.id }
                    if generic { break }
                }
            }
        }
        guard request == generation, !browser.model.active.isPrivateDesktop, !browser.model.active.isPrivate,
              UIApplication.shared.applicationState == .active else { return (visibleKnown(providers: providers), [:]) }
        for id in observed.subtracting(watching) {
            browser.renderers[id]?.evaluateJavaScript("window.__atmaStopUnread?.()", in: nil, in: .defaultClient, completionHandler: nil)
            observed.remove(id)
        }
        observed = watching
        latest = latest.filter { providers.contains($0.key) && openProviders.contains($0.key) }
        known = result
        browser.messageNotifications.update(result, in: browser)
        return (result, statuses)
    }
}
