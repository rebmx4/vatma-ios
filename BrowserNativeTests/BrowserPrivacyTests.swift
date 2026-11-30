import XCTest
import WebKit
@testable import ATMA

@MainActor
final class BrowserPrivacyTests: XCTestCase {
    private func privateTab() throws -> BrowserTab {
        let data = Data(#"{"id":"private-fixture","profileId":"actual-device","url":"https://private.example/secret","title":"Private fixture","siteName":"private.example","iconUrl":"","loading":false,"privateBrowsing":true}"#.utf8)
        return try JSONDecoder().decode(BrowserTab.self, from: data)
    }

    private func preferences() throws -> (UserDefaults, String) {
        let suite = "atma.tests.privacy." + UUID().uuidString
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    func testPrivateAddressesAndIdentityNeverEnterTheRestoredSession() throws {
        let (defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = BrowserModel(defaults: defaults)
        let regular = BrowserTab(profileId: BrowserModel.actualProfile, url: "https://ordinary.example/")
        var hidden = try privateTab()
        hidden.profileId = "windows-chrome"
        let privateSession = model.privateSessionID(for: hidden)
        model.setPrivateProfileID(hidden.profileId, for: privateSession)
        model.tabs = [regular, hidden]; model.activeTabId = hidden.id
        model.save()
        let saved = try XCTUnwrap(defaults.data(forKey: "atma.native.session.v1"))
        let text = try XCTUnwrap(String(data: saved, encoding: .utf8))
        XCTAssertFalse(text.contains("private.example"), "Private addresses must not be written to session storage")
        XCTAssertFalse(text.contains(hidden.id), "The active private tab ID must not leak into persistent state")
        XCTAssertFalse(text.contains(hidden.profileId))
        XCTAssertFalse(text.contains(privateSession.uuidString))
        let restored = BrowserModel(defaults: defaults)
        XCTAssertEqual(restored.tabs.map(\.id), [regular.id])
        XCTAssertEqual(restored.activeTabId, regular.id)
        XCTAssertEqual(restored.privateProfileID(for: privateSession), BrowserModel.actualProfile)
    }

    func testPrivateOnlySessionRestoresOneOrdinaryBlankTab() throws {
        let (defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = BrowserModel(defaults: defaults)
        let hidden = try privateTab()
        model.tabs = [hidden]; model.activeTabId = hidden.id; model.save()
        let restored = BrowserModel(defaults: defaults)
        XCTAssertEqual(restored.tabs.count, 1)
        XCTAssertEqual(restored.active.url, "")
        XCTAssertNotEqual(restored.activeTabId, hidden.id)
    }

    func testPrivateWebsiteRendererNeverUsesTheOrdinaryPersistentStore() throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let controller = fixture.controller
        let regular = controller.renderer(for: controller.model.active)
        let hidden = controller.renderer(for: try privateTab())
        XCTAssertTrue(regular.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(hidden.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(regular.configuration.websiteDataStore === hidden.configuration.websiteDataStore)
    }

    func testStateExposesPrivateModeAndUnavailableHistoryOnABlankTab() throws {
        let (defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = BrowserModel(defaults: defaults)
        model.tabs = [try privateTab()]; model.activeTabId = model.tabs[0].id
        let state = BrowserController(model: model).state()
        XCTAssertEqual(state["privateBrowsing"] as? Bool, true)
        XCTAssertEqual(state["canGoBack"] as? Bool, false)
        XCTAssertEqual(state["canGoForward"] as? Bool, false)
    }

    func testPrivateDesktopHasSeparateTabsAndWebsiteDataInBothModes() throws {
        let (defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = BrowserModel(defaults: defaults)
        let ordinary = model.active
        var privateDesktop = BrowserTab(profileId: BrowserModel.actualProfile, url: "https://desktop.example/")
        privateDesktop.privateDesktopBrowsing = true
        let incognito = try privateTab()
        var desktopIncognito = incognito
        desktopIncognito.id = UUID().uuidString
        desktopIncognito.privateDesktopBrowsing = true
        model.tabs = [ordinary, privateDesktop, incognito, desktopIncognito]
        model.activeTabId = privateDesktop.id
        XCTAssertEqual(model.workspaceTabs.map(\.id), [privateDesktop.id, desktopIncognito.id])
        XCTAssertTrue(model.store(for: privateDesktop).isPersistent)
        XCTAssertFalse(model.store(for: ordinary) === model.store(for: privateDesktop))
        XCTAssertFalse(model.store(for: incognito) === model.store(for: desktopIncognito))
        model.save()

        let restored = BrowserModel(defaults: defaults)
        XCTAssertEqual(restored.active.id, ordinary.id)
        XCTAssertEqual(restored.workspaceTabs.map(\.id), [ordinary.id])
        XCTAssertEqual(restored.tabs.filter(\.isPrivateDesktop).map(\.id), [privateDesktop.id])
    }

    func testClosingIncognitoInPrivateDesktopKeepsOtherIncognitoAndTheCurrentWorkspace() throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let controller = fixture.controller
        controller.newTab(privateBrowsing: true)
        let publicIncognito = controller.model.active.id
        controller.returnHome(privateDesktop: true)
        let desktop = controller.model.active.id
        controller.newTab(privateBrowsing: true)
        let privateIncognito = controller.model.active.id
        XCTAssertThrowsError(try controller.selectTab(publicIncognito))
        XCTAssertEqual(controller.model.workspaceTabs.map(\.id), [desktop, privateIncognito])
        controller.closePrivateTabs()
        XCTAssertEqual(controller.model.active.id, desktop)
        XCTAssertEqual(controller.model.workspaceTabs.map(\.id), [desktop])
        XCTAssertTrue(controller.model.tabs.contains { $0.id == publicIncognito })
    }

    func testDuckDuckGoReplacesTheLegacyDefaultAndPreservesAnExplicitGoogleChoice() throws {
        let (defaults, suite) = try preferences()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = BrowserModel(defaults: defaults)
        model.preferences.searchEngine = "google"
        model.save()
        XCTAssertEqual(BrowserModel(defaults: defaults).preferences.searchEngine, "duckduckgo")
        model.preferences.searchEngineWasSelected = true
        model.save()
        XCTAssertEqual(BrowserModel(defaults: defaults).preferences.searchEngine, "google")
    }

    func testWebsiteLoginRetentionAndOptIn() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var archive = WebsiteLoginArchive()
        XCTAssertThrowsError(try archive.save(site: "example.org", username: "fixture", password: "sample", now: start))
        archive.savingEnabled = true
        XCTAssertThrowsError(try archive.save(site: "https://fixture:sample@example.org", username: "fixture", password: "sample", now: start))
        try archive.save(site: "https://EXAMPLE.org/path", username: "fixture", password: "sample", now: start)
        let update = start.addingTimeInterval(86_400)
        try archive.save(site: "example.org", username: "fixture", password: "replacement", now: update)
        XCTAssertEqual(archive.entries.map(\.site), ["example.org"])
        XCTAssertEqual(archive.entries.first?.firstSaved, start)
        XCTAssertEqual(archive.entries.first?.updated, update)
        for policy in [WebsiteLoginRetention.threeDays, .fiveDays, .fourteenDays] {
            var copy = archive
            copy.retention = policy
            let expiration = update.addingTimeInterval(TimeInterval(policy.rawValue * 86_400))
            copy.expire(at: expiration.addingTimeInterval(-1))
            XCTAssertEqual(copy.entries.count, 1)
            copy.expire(at: expiration)
            XCTAssertTrue(copy.entries.isEmpty)
        }
        XCTAssertEqual(archive.entries.count, 1)
    }

    func testWebsiteLoginRPCRejectsIncognitoAndOtherPanels() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        _ = try await fixture.start()
        let outsideCookies = try await fixture.rpc("website-logins/open")
        XCTAssertEqual(outsideCookies as? Bool, false)
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        _ = try await fixture.rpc("panel", body: ["panel": "cookies"])
        let inIncognito = try await fixture.rpc("website-logins/open")
        XCTAssertEqual(inIncognito as? Bool, false)
        XCTAssertNil(fixture.controller.presentedViewController)
    }

}
