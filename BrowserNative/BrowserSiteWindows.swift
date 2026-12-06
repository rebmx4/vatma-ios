import UIKit
import WebKit

extension BrowserController {
    func createSiteWindow(from source: WKWebView, configuration: WKWebViewConfiguration,
                          url: URL?) throws -> WKWebView {
        guard source !== ui, let opener = model.tabs.first(where: { renderers[$0.id] === source }) else {
            throw BrowserFailure.invalid("Only an open website may create a site window.")
        }
        let address: String
        if let url, url.absoluteString != "about:blank" {
            address = try AddressResolver.validated(url.absoluteString).absoluteString
        } else { address = "about:blank" }
        var tab = BrowserTab(profileId: opener.profileId, url: address)
        // A result opened in a new tab keeps the search page that opened it.
        let sourceSearch = source.url.flatMap { AddressResolver.isSearchResults($0) ? $0.absoluteString : nil }
        tab.initialURL = sourceSearch ?? startPageURL(for: opener)?.absoluteString
        if tab.initialURL == nil, address != "about:blank" { tab.initialURL = address }
        tab.privateBrowsing = opener.isPrivate
        if opener.isPrivate { tab.privateSessionID = model.privateSessionID(for: opener) }
        tab.privateDesktopBrowsing = opener.isPrivateDesktop
        tab.webApp = opener.webApp
        tab.appControlsCollapsed = opener.appControlsCollapsed
        model.tabs.append(tab)
        windowOpeners[tab.id] = opener.id
        let selectedBefore = model.activeTabId
        let modeBefore = mode
        let active = model.active
        let presentsInCurrentSession = opener.isPrivateDesktop == active.isPrivateDesktop &&
            opener.isPrivate == active.isPrivate &&
            (!opener.isPrivate || model.privateSessionID(for: opener) == model.privateSessionID(for: active))
        let window = renderer(for: tab, configuration: configuration)
        window.isHidden = true
        captureCurrentPreview { [weak self, weak window] in
            guard let self, let window, self.renderers[tab.id] === window,
                  presentsInCurrentSession, self.model.activeTabId == selectedBefore, self.mode == modeBefore,
                  self.model.tabs.contains(where: { $0.id == tab.id }) else { return }
            self.model.activeTabId = tab.id
            self.shortcutToolbar = ShortcutToolbarScroll()
            self.mode = "browse"; self.panel = nil; self.nativeError = nil
            self.changed()
        }
        // WebKit loads the original request itself, preserving POST bodies and window.opener.
        // Calling load() here would issue a second request and break that relationship.
        return window
    }
}
