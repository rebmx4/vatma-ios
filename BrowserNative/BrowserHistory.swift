import Foundation
import WebKit

struct BrowserHistoryEntry: Codable {
    let id: UUID
    let tabID: String
    let url: String
    let visitedAt: Date?
    var title: String
    var iconURL: String

    init(tab: BrowserTab, visitedAt: Date?) {
        id = UUID(); tabID = tab.id; url = tab.url; self.visitedAt = visitedAt
        title = String(tab.title.prefix(1024)); iconURL = String(tab.iconUrl.prefix(2048))
    }

    var json: [String: Any] {
        ["id": id.uuidString, "tabId": tabID, "url": url, "title": title, "iconUrl": iconURL,
         "visitedAt": visitedAt.map { $0.timeIntervalSince1970 } as Any? ?? NSNull()]
    }
}

@MainActor
final class BrowserHistoryStore {
    private static let key = "atma.native.history.v1"
    private static let limit = 400
    private let defaults: UserDefaults
    private var ordinary: [BrowserHistoryEntry]
    private var privateDesktop: [BrowserHistoryEntry] = []
    private var lastVisit: [String: (url: String, id: UUID)] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([BrowserHistoryEntry].self, from: $0) }
        ordinary = Array((stored ?? []).prefix(Self.limit))
    }

    func importOpenTabsIfNeeded(_ tabs: [BrowserTab]) {
        let valid = tabs.filter { !$0.isPrivate && !$0.isPrivateDesktop && Self.recordable($0.url) }
        if defaults.data(forKey: Self.key) == nil {
            ordinary = valid.prefix(Self.limit).map { BrowserHistoryEntry(tab: $0, visitedAt: nil) }
            save()
        }
        for tab in valid {
            if let visit = ordinary.first(where: { $0.tabID == tab.id && $0.url == tab.url }) {
                lastVisit[tab.id] = (visit.url, visit.id)
            }
        }
    }

    func entries(isPrivateDesktop: Bool) -> [BrowserHistoryEntry] { isPrivateDesktop ? privateDesktop : ordinary }

    func record(_ tab: BrowserTab, at date: Date = Date()) {
        guard !tab.isPrivate, Self.recordable(tab.url) else { return }
        if lastVisit[tab.id]?.url == tab.url { updateMetadata(for: tab); return }
        let entry = BrowserHistoryEntry(tab: tab, visitedAt: date)
        lastVisit[tab.id] = (entry.url, entry.id)
        var entries = entries(isPrivateDesktop: tab.isPrivateDesktop)
        entries.insert(entry, at: 0)
        setEntries(Array(entries.prefix(Self.limit)), isPrivateDesktop: tab.isPrivateDesktop)
    }

    func updateMetadata(for tab: BrowserTab) {
        guard !tab.isPrivate, let visit = lastVisit[tab.id], visit.url == tab.url else { return }
        var entries = entries(isPrivateDesktop: tab.isPrivateDesktop)
        guard let index = entries.firstIndex(where: { $0.id == visit.id }) else { return }
        let title = tab.title.isEmpty ? entries[index].title : String(tab.title.prefix(1024))
        let iconURL = tab.iconUrl.isEmpty ? entries[index].iconURL : String(tab.iconUrl.prefix(2048))
        guard entries[index].title != title || entries[index].iconURL != iconURL else { return }
        entries[index].title = title
        entries[index].iconURL = iconURL
        setEntries(entries, isPrivateDesktop: tab.isPrivateDesktop)
    }

    func forgetTab(_ id: String) { lastVisit.removeValue(forKey: id) }
    func clear(isPrivateDesktop: Bool) { setEntries([], isPrivateDesktop: isPrivateDesktop) }

    private func setEntries(_ entries: [BrowserHistoryEntry], isPrivateDesktop: Bool) {
        if isPrivateDesktop { privateDesktop = entries }
        else { ordinary = entries; save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(ordinary) { defaults.set(data, forKey: Self.key) }
    }

    private static func recordable(_ url: String) -> Bool {
        url.utf8.count <= 8192 && (try? AddressResolver.validated(url)) != nil
    }
}

extension BrowserController {
    func recordHistory(for page: WKWebView) {
        guard let tab = model.tabs.first(where: { renderers[$0.id] === page }), (page.url?.absoluteString == tab.url) else { return }
        model.history.record(tab)
    }
}
