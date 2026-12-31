import UIKit
import UserNotifications

/// Keep verified public counts in memory, including while a site is temporarily unavailable.
@MainActor
final class BrowserMessageNotifications {
    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private let prefix = "atma.unread."
    private var previous: [String: Int] = [:]
    private var desiredBadge = 0
    private var displayedBadge: Int?
    private var preferenceRevision: [String: Int] = [:]
    private var revision = 0
    private var pendingOperation: Task<Void, Never>?
    private var requestingDefaultAlerts = false

    var preferences: [String: Bool] {
        ["shortcuts": defaults.object(forKey: prefix + "shortcuts") as? Bool ?? true,
         "appIcon": defaults.bool(forKey: prefix + "appIcon"),
         "alerts": defaults.bool(forKey: prefix + "alerts")]
    }

    private func permitted(_ key: String, _ settings: UNNotificationSettings) -> Bool {
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        return (key == "appIcon" ? settings.badgeSetting : settings.alertSetting) == .enabled
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previousOperation = pendingOperation
        pendingOperation = Task {
            await previousOperation?.value
            await operation()
        }
    }

    private func syncBadge() async {
        let total = preferences["appIcon"] == true ? desiredBadge : 0
        guard displayedBadge != total else { return }
        do {
            try await center.setBadgeCount(total)
            displayedBadge = total
        } catch { displayedBadge = nil }
    }

    func setPreference(_ key: String, enabled: Bool) async -> Bool {
        let version = (preferenceRevision[key] ?? 0) + 1
        preferenceRevision[key] = version
        if enabled && key != "shortcuts" {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                guard (try? await center.requestAuthorization(options: [.alert, .badge])) == true else { return false }
            }
            guard permitted(key, await center.notificationSettings()) else { return false }
        }
        guard preferenceRevision[key] == version else { return false }
        defaults.set(enabled, forKey: prefix + key)
        if key == "alerts" {
            revision += 1
            let providers = Array(previous.keys) + ["avito", "vk"]
            previous = [:]
            if !enabled {
                removeAlerts(providers)
                enqueue { [weak self] in self?.removeAlerts(providers) }
            }
        }
        if key == "appIcon" {
            enqueue { [weak self] in await self?.syncBadge() }
        }
        return true
    }

    func reconcilePermission() async -> Bool {
        let old = preferences
        let versions = preferenceRevision
        guard old["alerts"] == true || old["appIcon"] == true else { return false }
        let settings = await center.notificationSettings()
        for key in ["alerts", "appIcon"] where old[key] == true &&
            versions[key] == preferenceRevision[key] && !permitted(key, settings) {
            _ = await setPreference(key, enabled: false)
        }
        return old != preferences
    }

    private func removeAlerts(_ providers: [String]) {
        let ids = providers.map { prefix + $0 }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func interruptAlerts() {
        revision += 1
        removeAlerts(Array(previous.keys) + ["avito", "vk"])
    }

    func canPresent(_ identifier: String) -> Bool {
        preferences["alerts"] == true && previous.contains { provider, count in
            count > 0 && identifier == prefix + provider
        }
    }

    static func increased(_ counts: [String: Int], from previous: [String: Int]) -> [String] {
        counts.keys.filter { key in
            guard let before = previous[key], let now = counts[key] else { return false }
            return now > before
        }.sorted()
    }

    // Shortcut badges do not require iOS permission. Ask once in context,
    // after an ordinary, pinned site has actually produced a message count.
    private func enableDefaultAlertsIfNeeded(in browser: BrowserController) {
        let key = prefix + "alerts"
        guard !requestingDefaultAlerts, defaults.object(forKey: key) == nil,
              preferences["shortcuts"] == true, !previous.isEmpty else { return }
        requestingDefaultAlerts = true
        let pendingVersion = preferenceRevision["alerts"]
        Task { [weak self, weak browser] in
            guard let self else { return }
            defer { self.requestingDefaultAlerts = false }
            var settings = await self.center.notificationSettings()
            guard let browser, self.preferenceRevision["alerts"] == pendingVersion,
                  self.preferences["shortcuts"] == true, !self.previous.isEmpty,
                  UIApplication.shared.applicationState == .active,
                  !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop else { return }
            if settings.authorizationStatus == .notDetermined {
                _ = try? await self.center.requestAuthorization(options: [.alert, .badge])
                settings = await self.center.notificationSettings()
            }
            guard self.preferenceRevision["alerts"] == pendingVersion, self.defaults.object(forKey: key) == nil,
                  self.preferences["shortcuts"] == true, settings.authorizationStatus != .notDetermined else { return }
            self.defaults.set(self.permitted("alerts", settings), forKey: key)
            browser.publish()
        }
    }

    func update(_ counts: [String: Int], in browser: BrowserController) {
        let old = previous
        previous = counts
        enableDefaultAlertsIfNeeded(in: browser)
        let version = revision
        desiredBadge = counts.values.reduce(0, +)
        let cleared = old.keys.filter { (old[$0] ?? 0) > 0 && (counts[$0] ?? 0) == 0 }
        if !cleared.isEmpty { removeAlerts(cleared) }
        let increases = preferences["alerts"] == true ? Self.increased(counts, from: old) : []
        enqueue { [weak self, weak browser] in
            guard let self else { return }
            if !cleared.isEmpty { self.removeAlerts(cleared.filter { (self.previous[$0] ?? 0) == 0 }) }
            if self.preferences["appIcon"] == true { await self.syncBadge() }
            guard let browser else { return }
            for provider in increases {
                guard self.revision == version, self.preferences["alerts"] == true,
                      UIApplication.shared.applicationState == .active,
                      !browser.model.active.isPrivate, !browser.model.active.isPrivateDesktop,
                      let current = self.previous[provider], current > 0 else { continue }
                let localization = BrowserLocalization(language: browser.interfaceLanguage)
                let content = UNMutableNotificationContent()
                content.title = provider == "vk" ? "VK" : provider == "avito" ? "Avito" : String(provider.dropFirst(5))
                content.body = localization.label("messages.new")
                let request = UNNotificationRequest(identifier: self.prefix + provider, content: content, trigger: nil)
                try? await self.center.add(request)
                if self.revision != version || self.preferences["alerts"] != true ||
                    (self.previous[provider] ?? 0) == 0 ||
                    UIApplication.shared.applicationState != .active ||
                    browser.model.active.isPrivate || browser.model.active.isPrivateDesktop {
                    self.removeAlerts([provider])
                }
            }
        }
    }
}
