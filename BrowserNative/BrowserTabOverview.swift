import WebKit

extension BrowserController {
    func newTab(privateBrowsing: Bool = false, sessionID: UUID? = nil, privateDesktop: Bool? = nil) {
        let previous = model.tabs.isEmpty ? nil : model.active
        var tab = BrowserTab(profileId: BrowserModel.actualProfile)
        tab.privateDesktopBrowsing = privateDesktop ?? previous?.isPrivateDesktop ?? false
        tab.privateBrowsing = privateBrowsing
        if privateBrowsing {
            let origin = previous.flatMap { $0.isPrivateDesktop == tab.isPrivateDesktop ? $0 : nil } ?? tab
            let sessionID = sessionID ?? model.privateSessionID(for: origin)
            tab.privateSessionID = sessionID
            tab.profileId = model.privateProfileID(for: sessionID)
        }
        model.tabs.append(tab); model.activeTabId = tab.id; mode = "home"; panel = nil; nativeError = nil
        changed()
    }

    func closeTab(_ id: String) throws {
        guard model.workspaceTabs.contains(where: { $0.id == id }) else { throw BrowserFailure.invalid("Unknown tab.") }
        try closeTabs([id])
    }

    func closeTabs(_ ids: Set<String>, showDesktopWithoutOpener: Bool = false, allowBackgroundWorkspace: Bool = false) throws {
        let active = model.active
        let activeID = active.id
        let scope = active.isPrivateDesktop
        let workspace = model.workspaceTabs
        let allowed = allowBackgroundWorkspace ? model.tabs : workspace
        guard ids.isSubset(of: Set(allowed.map(\.id))) else { throw BrowserFailure.invalid("Unknown tabs.") }
        let remaining = workspace.filter { !ids.contains($0.id) }
        let replacementIndex = workspace.prefix { $0.id != activeID }.filter { !ids.contains($0.id) }.count
        let opener = windowOpeners[activeID].flatMap { id in remaining.first { $0.id == id } }
        let keepOverview = panel == "tabs"
        windowOpeners = windowOpeners.filter { !ids.contains($0.key) && !ids.contains($0.value) }
        continuity.discardFrame(for: ids)
        for id in ids {
            removeRenderer(for: id)
            model.history.forgetTab(id)
            tabPreviewStore.remove(for: id)
            tabPreviewDocuments.removeValue(forKey: id)
        }
        model.tabs.removeAll { ids.contains($0.id) }
        model.discardUnusedPrivateSessions()
        if remaining.isEmpty {
            var blank = BrowserTab(profileId: BrowserModel.actualProfile)
            blank.privateDesktopBrowsing = scope
            model.tabs.append(blank)
            model.activeTabId = blank.id
            mode = "home"
            if !keepOverview { panel = nil }
        } else if ids.contains(activeID) {
            let nearest = remaining[min(replacementIndex, remaining.count - 1)]
            let sameMode = nearest.isPrivate == active.isPrivate ? nearest : remaining.last { $0.isPrivate == active.isPrivate }
            let destination = opener ?? sameMode ?? nearest
            if !showDesktopWithoutOpener || opener != nil {
                try selectTab(destination.id, keepOverview: keepOverview)
                return
            }
            model.activeTabId = destination.id
        }
        if showDesktopWithoutOpener && ids.contains(activeID) {
            returnHome()
            ui.callAsyncJavaScript("window.atmaShowDesktop?.(tabId);", arguments: ["tabId": model.activeTabId],
                                   in: nil, in: .page, completionHandler: nil)
            return
        }
        changed()
    }

    func duplicateOverviewTab(_ id: String) throws {
        let scope = model.active.isPrivateDesktop
        guard let index = model.tabs.firstIndex(where: { $0.id == id && $0.isPrivateDesktop == scope }) else {
            throw BrowserFailure.invalid("Unknown tab.")
        }
        var copy = model.tabs[index]
        copy.id = UUID().uuidString
        copy.privateDesktopBrowsing = copy.isPrivateDesktop
        copy.shortcutId = nil
        copy.initialURL = copy.shortcutStartURL ?? copy.initialURL
        copy.shortcutStartURL = nil
        copy.loading = false
        copy.error = nil
        model.tabs.insert(copy, at: index + 1)
        try selectTab(copy.id, keepOverview: panel == "tabs")
    }

    func tabNavigationHistory(tabID: String) throws -> [String: Any] {
        guard mode == "browse", tabID == model.activeTabId, let list = currentRenderer?.backForwardList else {
            throw BrowserFailure.invalid("Не удалось загрузить историю вкладки")
        }
        let entries: [[String: Any]] = (-list.backList.count...list.forwardList.count).compactMap { offset in
            guard let item = list.item(at: offset),
                  (try? AddressResolver.validated(item.url.absoluteString)) != nil else { return nil }
            return ["offset": offset, "title": item.title ?? "", "url": item.url.absoluteString]
        }
        return ["currentURL": list.currentItem?.url.absoluteString ?? "", "entries": entries]
    }

    func goToTabHistoryItem(tabID: String, currentURL: String, offset: Int, url: String) throws {
        guard mode == "browse", panel == "tab-history", tabID == model.activeTabId, let page = currentRenderer,
              page.backForwardList.currentItem?.url.absoluteString == currentURL,
              offset >= -page.backForwardList.backList.count, offset <= page.backForwardList.forwardList.count,
              let item = page.backForwardList.item(at: offset), item.url.absoluteString == url else {
            throw BrowserFailure.invalid("Не удалось открыть страницу")
        }
        _ = try AddressResolver.validated(url)
        panel = nil
        if offset != 0 { page.go(to: item) }
        changed()
    }

    func openOverviewHistory(tabID: String, url: String) throws {
        let privateDesktop = model.active.isPrivateDesktop
        guard panel == "history", model.history.entries(isPrivateDesktop: privateDesktop).contains(where: { $0.tabID == tabID && $0.url == url }) else {
            throw BrowserFailure.invalid("Unknown history entry.")
        }
        let target = try AddressResolver.validated(url)
        if let tab = model.workspaceTabs.first(where: { $0.id == tabID && !$0.isPrivate }) {
            try selectTab(tabID)
            if tab.url == url { return }
            if let page = renderers[tabID], let item = (Array(page.backForwardList.backList.reversed()) + page.backForwardList.forwardList)
                .first(where: { $0.url == target }) {
                page.go(to: item)
                return
            }
            try open(URLRequest(url: target))
        } else {
            newTab(privateDesktop: privateDesktop)
            try open(URLRequest(url: target), webApp: false)
        }
    }
}
