import UIKit
import WebKit

extension BrowserController {
    var isPrivateStart: Bool { model.active.isPrivate && mode == "home" && model.active.url.isEmpty }

    func isPrivateRenderer(_ page: WKWebView) -> Bool {
        model.tabs.contains { ($0.isPrivate || $0.isPrivateDesktop) && renderers[$0.id] === page }
    }

    func returnHome(privateDesktop: Bool? = nil) {
        let scope = privateDesktop ?? model.active.isPrivateDesktop
        let leavingPrivateDesktop = model.active.isPrivateDesktop && !scope
        defer { if leavingPrivateDesktop { cancelPrivateDesktopPreviewCaptures() } }
        view.endEditing(true)
        addressEditingTabID = nil
        if model.active.isPrivateDesktop != scope, let id = media.state["ownerTabId"] as? String,
           let owner = renderers[id] {
            owner.pauseAllMediaPlayback(completionHandler: nil)
            owner.closeAllMediaPresentations(completionHandler: nil)
            media.invalidate(owner)
        }
        if model.active.isPrivate || model.active.isPrivateDesktop != scope {
            if let tab = model.tabs.last(where: { !$0.isPrivate && $0.isPrivateDesktop == scope }) {
                model.activeTabId = tab.id
            } else {
                newTab(privateDesktop: scope)
                return
            }
        }
        mode = "home"; panel = nil; nativeError = nil; changed()
    }

    func changePrivateDevice(_ id: String, separateSession: Bool = false) throws {
        guard model.active.isPrivate else { throw BrowserFailure.invalid("Device choice is only available in Incognito.") }
        guard model.profile(id) != nil else { throw BrowserFailure.invalid("Unknown device choice.") }
        let sessionID = separateSession ? UUID() : model.privateSessionID(for: model.active)
        model.setPrivateProfileID(id, for: sessionID)
        if separateSession {
            newTab(privateBrowsing: true, sessionID: sessionID)
            return
        }
        guard model.active.profileId != id else { return }
        if currentRenderer != nil || !model.active.url.isEmpty {
            newTab(privateBrowsing: true, sessionID: sessionID)
            return
        }
        model.tabs[model.activeIndex].profileId = id
        changed()
    }

    func closePrivateTabs() {
        let scope = model.active.isPrivateDesktop
        let ids = Set(model.workspaceTabs.filter(\.isPrivate).map(\.id))
        ids.forEach { id in
            removeRenderer(for: id)
            tabPreviewDocuments.removeValue(forKey: id)
        }
        model.tabs.removeAll { ids.contains($0.id) }
        windowOpeners = windowOpeners.filter { !ids.contains($0.key) && !ids.contains($0.value) }
        model.discardUnusedPrivateSessions()
        if ids.contains(model.activeTabId) {
            if let tab = model.tabs.last(where: { !$0.isPrivate && $0.isPrivateDesktop == scope }) {
                model.activeTabId = tab.id
            } else {
                newTab(privateDesktop: scope)
                return
            }
        }
        returnHome(privateDesktop: scope)
    }

    func observeHistory(_ page: WKWebView, tabID: String) {
        let changed: (WKWebView, Bool) -> Void = { [weak self] page, urlChanged in
            DispatchQueue.main.async { [weak self, weak page] in
                guard let self, let page, self.renderers[tabID] === page else { return }
                self.update(page)
                if urlChanged && !page.isLoading { self.recordHistory(for: page) }
            }
        }
        historyObservations[tabID] = [
            page.observe(\.canGoBack, options: [.new]) { page, _ in changed(page, false) },
            page.observe(\.canGoForward, options: [.new]) { page, _ in changed(page, false) },
            page.observe(\.url, options: [.new]) { page, _ in changed(page, true) },
            page.observe(\.title, options: [.new]) { page, _ in changed(page, false) },
            page.observe(\.estimatedProgress, options: [.old, .new]) { [weak self] page, change in
                guard let before = change.oldValue, let after = change.newValue,
                      (before * 100).rounded() != (after * 100).rounded() else { return }
                DispatchQueue.main.async { [weak self, weak page] in
                    guard let self, let page, self.mode == "browse",
                          self.currentRenderer === page, page.isLoading else { return }
                    self.publish()
                }
            },
            page.observe(\.isLoading, options: [.new]) { [weak self] page, _ in
                DispatchQueue.main.async { [weak self, weak page] in
                    guard let page else { return }
                    self?.pageLoadingDidChange(page, tabID: tabID)
                }
            },
            observeShortcutScroll(in: page)
        ]
    }
}
