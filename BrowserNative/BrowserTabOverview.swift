import WebKit

struct OverviewHistoryEntry {
    let tabID: String
    let url: String
    let title: String
    let item: WKBackForwardListItem?

    var json: [String: String] { ["tabId": tabID, "url": url, "title": title] }
}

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
        for id in ids {
            removeRenderer(for: id)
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

    func overviewHistory() -> [OverviewHistoryEntry] {
        var entries: [OverviewHistoryEntry] = []
        let ordered = model.tabs[model.activeIndex...] + model.tabs[..<model.activeIndex]
        for tab in ordered where !tab.isPrivate && tab.isPrivateDesktop == model.active.isPrivateDesktop {
            let list = renderers[tab.id]?.backForwardList
            var seen: Set<String> = []
            let current = list?.currentItem
            let page = current?.url.absoluteString ?? tab.url
            if (try? AddressResolver.validated(page)) != nil {
                seen.insert(page)
                entries.append(OverviewHistoryEntry(tabID: tab.id, url: page, title: current?.title ?? tab.title, item: current))
            }
            let items = Array((list?.backList ?? []).reversed()) + (list?.forwardList ?? [])
            for item in items {
                let url = item.url.absoluteString
                guard (try? AddressResolver.validated(url)) != nil, seen.insert(url).inserted else { continue }
                entries.append(OverviewHistoryEntry(tabID: tab.id, url: url, title: item.title ?? "", item: item))
                if entries.count >= 100 { break }
            }
            if entries.count >= 100 { break }
        }
        return entries
    }

    func openOverviewHistory(tabID: String, url: String) throws {
        guard let entry = overviewHistory().first(where: { $0.tabID == tabID && $0.url == url }) else {
            throw BrowserFailure.invalid("Unknown history entry.")
        }
        try selectTab(tabID)
        if let page = renderers[tabID], let item = entry.item, page.backForwardList.currentItem !== item {
            page.go(to: item)
        }
    }
}
