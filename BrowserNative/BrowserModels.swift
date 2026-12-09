import UIKit
import WebKit

struct BrowserTab: Codable {
    var id = UUID().uuidString
    var profileId: String
    var url = ""
    var title = ""
    var siteName = ""
    var iconUrl = ""
    var loading = false
    var error: String?
    var webApp: Bool?
    var initialURL: String?
    var searchStartURL: String?
    var shortcutId: String?
    var shortcutStartURL: String?
    var appControlsCollapsed: Bool?
    var privateBrowsing: Bool?
    var privateSessionID: UUID?
    var privateDesktopBrowsing: Bool?
    var isPrivate: Bool { privateBrowsing == true }
    var isPrivateDesktop: Bool { privateDesktopBrowsing == true || shortcutId?.hasPrefix("private:") == true }

    mutating func finishNavigationForDownload() {
        loading = false
        error = nil
    }

    var json: [String: Any] {
        ["id": id, "profileId": profileId, "url": url, "title": title,
         "siteName": siteName, "iconUrl": iconUrl, "loading": loading, "error": error as Any? ?? NSNull(),
         "webApp": webApp ?? false, "privateBrowsing": isPrivate,
         "privateDesktop": isPrivateDesktop,
         "privateSessionID": privateSessionID?.uuidString as Any? ?? NSNull()]
    }
}

struct BrowserPreferences: Codable {
    var searchEngine = AddressResolver.defaultEngine
    var searchEngineWasSelected: Bool?
    var locale = "ru-RU"
    var timezone = "Europe/Moscow"
    var launchTheme: String?
    var interfaceLanguage: String?
}

struct BrowserSession: Codable {
    var tabs: [BrowserTab]
    var activeTabId: String
    var preferences = BrowserPreferences()
    var resumePage: BrowserResumePage?
    var resumeNeutral: Bool?
}

@MainActor
final class BrowserModel {
    static let actualProfile = "actual-device"
    var tabs: [BrowserTab]
    var activeTabId: String
    var preferences: BrowserPreferences
    var resumePage: BrowserResumePage?
    var resumeNeutral = false
    let history: BrowserHistoryStore
    let profiles: [[String: Any]]
    private var stores: [String: WKWebsiteDataStore] = [:]
    private let defaultPrivateSessionID = UUID()
    private let desktopIncognitoSessionID = UUID()
    private var privateStores: [UUID: WKWebsiteDataStore] = [:]
    private var privateSessionProfileIDs: [UUID: String] = [:]
    private let defaults: UserDefaults
    private let sessionKey = "atma.native.session.v1"
    private let desktopTabsKey = "atma.native.private-desktop.tabs.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        history = BrowserHistoryStore(defaults: defaults)
        let catalogue: [[String: Any]]
        if let url = Bundle.main.url(forResource: "profiles", withExtension: "json", subdirectory: "BrowserUI"),
           let data = try? Data(contentsOf: url),
           let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            catalogue = rows.filter {
                guard let id = $0["id"] as? String, id != Self.actualProfile,
                      $0["name"] is String, $0["userAgent"] is String,
                      $0["mobile"] is Bool else { return false }
                return !id.isEmpty
            }
        } else { catalogue = [] }
        profiles = [["id": Self.actualProfile, "name": UIDevice.current.model,
                     "family": "Apple", "actualDevice": true]] + catalogue
        let first = BrowserTab(profileId: Self.actualProfile)
        if let data = defaults.data(forKey: sessionKey), let saved = try? JSONDecoder().decode(BrowserSession.self, from: data),
           !saved.tabs.isEmpty {
            let ids = Set([Self.actualProfile])
            let desktopTabs = defaults.data(forKey: desktopTabsKey)
                .flatMap { try? JSONDecoder().decode([BrowserTab].self, from: $0) } ?? []
            var restoredIDs = Set<String>()
            let restored = (saved.tabs + desktopTabs).filter { !$0.isPrivate && restoredIDs.insert($0.id).inserted }.map { row in
                var tab = row
                if !ids.contains(tab.profileId) { tab.profileId = Self.actualProfile }
                tab.loading = false; tab.error = nil
                return tab
            }
            let ordinary = restored.filter { !$0.isPrivateDesktop }
            tabs = ordinary.isEmpty ? [first] + restored : restored
            activeTabId = ordinary.contains(where: { $0.id == saved.activeTabId })
                ? saved.activeTabId : (ordinary.first ?? first).id
            preferences = saved.preferences
            if let page = saved.resumePage, page.matches(active) { resumePage = page }
            resumeNeutral = saved.resumeNeutral == true
            if !AddressResolver.engines.contains(preferences.searchEngine)
                || preferences.searchEngineWasSelected != true {
                preferences.searchEngine = AddressResolver.defaultEngine
            }
            if !["ru-RU", "en-US"].contains(preferences.locale) { preferences.locale = "ru-RU" }
            if TimeZone(identifier: preferences.timezone) == nil { preferences.timezone = "Europe/Moscow" }
        } else {
            tabs = [first]; activeTabId = first.id; preferences = BrowserPreferences()
        }
        history.importOpenTabsIfNeeded(tabs)
    }

    var activeIndex: Int { tabs.firstIndex { $0.id == activeTabId } ?? 0 }
    var active: BrowserTab { tabs[activeIndex] }
    var workspaceTabs: [BrowserTab] { tabs.filter { $0.isPrivateDesktop == active.isPrivateDesktop } }
    func profile(_ id: String) -> [String: Any]? { profiles.first { $0["id"] as? String == id } }
    func save() {
        let ordinary = tabs.filter { !$0.isPrivate && !$0.isPrivateDesktop }
        let privateDesktop = tabs.filter { !$0.isPrivate && $0.isPrivateDesktop }
        if let data = try? JSONEncoder().encode(privateDesktop) { defaults.set(data, forKey: desktopTabsKey) }
        let retained = ordinary.isEmpty ? [BrowserTab(profileId: Self.actualProfile)] : ordinary
        let retainedActive = retained.contains(where: { $0.id == activeTabId }) ? activeTabId : retained[0].id
        let resumable = resumePage.flatMap { $0.matches(active) ? $0 : nil }
        if let data = try? JSONEncoder().encode(BrowserSession(tabs: retained, activeTabId: retainedActive,
                                                              preferences: preferences, resumePage: resumable, resumeNeutral: resumeNeutral)) {
            defaults.set(data, forKey: sessionKey)
        }
    }

    func store(for tab: BrowserTab) -> WKWebsiteDataStore {
        guard tab.isPrivate else { return persistentStore(privateDesktop: tab.isPrivateDesktop) }
        let id = privateSessionID(for: tab)
        if let store = privateStores[id] { return store }
        let created = WKWebsiteDataStore.nonPersistent()
        privateStores[id] = created
        return created
    }

    func privateSessionID(for tab: BrowserTab) -> UUID {
        tab.privateSessionID ?? (tab.isPrivateDesktop ? desktopIncognitoSessionID : defaultPrivateSessionID)
    }

    func privateProfileID(for sessionID: UUID) -> String {
        privateSessionProfileIDs[sessionID] ?? Self.actualProfile
    }

    func setPrivateProfileID(_ profileID: String, for sessionID: UUID) {
        privateSessionProfileIDs[sessionID] = profileID
    }

    func discardUnusedPrivateSessions() {
        let openSessionIDs = Set(tabs.filter(\.isPrivate).map { privateSessionID(for: $0) })
        privateStores = privateStores.filter { openSessionIDs.contains($0.key) }
        privateSessionProfileIDs = privateSessionProfileIDs.filter { openSessionIDs.contains($0.key) }
    }

    func store(for _: String) -> WKWebsiteDataStore {
        persistentStore(privateDesktop: false)
    }

    private func persistentStore(privateDesktop: Bool) -> WKWebsiteDataStore {
        let scope = privateDesktop ? "private-desktop" : Self.actualProfile
        if let existing = stores[scope] { return existing }
        let key = "atma.native.store." + scope
        let identifier = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(identifier.uuidString, forKey: key)
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        stores[scope] = store
        return store
    }
}
