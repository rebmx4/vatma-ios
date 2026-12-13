import XCTest
import WebKit
@testable import ATMA

@MainActor
final class BrowserPrivateNavigationTests: XCTestCase {
    func testShortcutToolbarNeedsSustainedScrollAndIgnoresOverscroll() {
        var toolbar = ShortcutToolbarScroll()
        let step = ShortcutToolbarScroll.distance / 4
        XCTAssertFalse(toolbar.track(from: -20, to: 0, top: 0, bottom: 200))
        XCTAssertTrue(toolbar.track(from: 0, to: step, top: 0, bottom: 200))
        XCTAssertEqual(toolbar.progress, 0.25)
        XCTAssertTrue(toolbar.track(from: step, to: 3 * step, top: 0, bottom: 200))
        XCTAssertEqual(toolbar.progress, 0.75)
        XCTAssertTrue(toolbar.track(from: 3 * step, to: 2 * step, top: 0, bottom: 200))
        XCTAssertEqual(toolbar.progress, 0.5)
        XCTAssertTrue(toolbar.track(from: 2 * step, to: 205, top: 0, bottom: 200))
        XCTAssertTrue(toolbar.collapsed)
        XCTAssertFalse(toolbar.track(from: 205, to: 240, top: 0, bottom: 200))
        XCTAssertFalse(toolbar.track(from: 240, to: 200, top: 0, bottom: 200))
        XCTAssertTrue(toolbar.track(from: 200, to: 200 - step, top: 0, bottom: 200))
        XCTAssertEqual(toolbar.progress, 0.75)
        XCTAssertTrue(toolbar.track(from: 200 - step, to: -5, top: 0, bottom: 200))
        XCTAssertFalse(toolbar.collapsed)
        XCTAssertEqual(toolbar.progress, 0)
    }

    func testPrivateCookiesRemainSeparateAndDisappearWhenTheSessionEnds() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let ordinaryID = fixture.controller.model.activeTabId
        let ordinary = try await fixture.open(root)
        _ = try await fixture.script("document.cookie='session=ordinary;path=/';localStorage.setItem('session','ordinary');return true;", in: ordinary)
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        let hidden = try await fixture.open(root)
        let initialPrivate = try await fixture.script("return {cookie:document.cookie,local:localStorage.getItem('session')};", in: hidden) as? [String: Any]
        XCTAssertEqual(initialPrivate?["cookie"] as? String, "")
        XCTAssertTrue(initialPrivate?["local"] is NSNull)
        _ = try await fixture.script("document.cookie='session=private;path=/';localStorage.setItem('session','private');return true;", in: hidden)
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        let second = try await fixture.open(root)
        let shared = try await fixture.script("return document.cookie;", in: second) as? String
        XCTAssertEqual(shared, "session=private", "Private tabs share only their current private session")
        _ = try await fixture.rpc("tabs/private/close")
        XCTAssertFalse(fixture.controller.model.tabs.contains { $0.json["privateBrowsing"] as? Bool == true })
        _ = try await fixture.rpc("tabs/select", body: ["tabId": ordinaryID])
        let preserved = try await fixture.script("return {cookie:document.cookie,local:localStorage.getItem('session')};", in: ordinary) as? [String: Any]
        XCTAssertEqual(preserved?["cookie"] as? String, "session=ordinary")
        XCTAssertEqual(preserved?["local"] as? String, "ordinary")
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        let fresh = try await fixture.open(root)
        let after = try await fixture.script("return {cookie:document.cookie,local:localStorage.getItem('session')};", in: fresh) as? [String: Any]
        XCTAssertEqual(after?["cookie"] as? String, "")
        XCTAssertTrue(after?["local"] is NSNull)
    }

    func testPrivateStartFollowsThemeAndHomeReturnsToTheOrdinaryDesktop() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        _ = try await fixture.start()
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        try await fixture.wait("document.body.dataset.surface==='incognito'", in: fixture.controller.ui)
        let start = try await fixture.script("""
            const {translate} = await import(new URL('/assets/i18n.js', location.href).href);
            return {
                title: document.querySelector('.incognito-card h1').textContent,
                expectedTitle: translate('Инкогнито', document.documentElement.lang),
                input: !!document.getElementById('incognito-address'),
                device: !!document.getElementById('incognito-device')
            };
            """, in: fixture.controller.ui) as? [String: Any]
        XCTAssertEqual(start?["title"] as? String, try XCTUnwrap(start?["expectedTitle"] as? String))
        XCTAssertEqual(start?["input"] as? Bool, true)
        XCTAssertEqual(start?["device"] as? Bool, true)
        for theme in ["dark", "light"] {
            let colors = try await fixture.script("document.body.dataset.theme=theme;document.body.dataset.wallpaper='solid';return {bar:getComputedStyle(document.getElementById('browser-bar')).backgroundColor,button:getComputedStyle(document.getElementById('tabs-button')).color};", in: fixture.controller.ui, arguments: ["theme": theme]) as? [String: Any]
            XCTAssertEqual(colors?["bar"] as? String, theme == "dark" ? "rgb(0, 0, 0)" : "rgb(244, 244, 244)")
            XCTAssertEqual(colors?["button"] as? String, theme == "dark" ? "rgb(242, 242, 242)" : "rgb(34, 34, 34)")
        }
        _ = try await fixture.rpc("home")
        XCTAssertEqual(fixture.controller.state()["privateBrowsing"] as? Bool, false)
        try await fixture.wait("document.body.dataset.surface==='home'", in: fixture.controller.ui)
    }

    func testShortcutKeepsItsPageAliveAcrossHomeAndAnotherShortcut() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let firstURL = root.appendingPathComponent("a").absoluteString
        let secondURL = root.appendingPathComponent("b").absoluteString
        _ = try await fixture.rpc("shortcut/open", body: ["url": firstURL, "shortcutId": "public:custom-a"])
        let firstID = fixture.controller.model.activeTabId
        let first = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title==='Page-a'", in: first)
        _ = try await fixture.script("window.__uploadProgress=42;return true;", in: first)

        _ = try await fixture.rpc("home")
        _ = try await fixture.rpc("shortcut/open", body: ["url": secondURL, "shortcutId": "public:custom-b"])
        let secondID = fixture.controller.model.activeTabId
        let second = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title==='Page-b'", in: second)
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertTrue(fixture.controller.renderers[firstID] === first)

        _ = try await fixture.rpc("home")
        _ = try await fixture.rpc("shortcut/open", body: ["url": firstURL, "shortcutId": "public:custom-a"])
        XCTAssertEqual(fixture.controller.model.activeTabId, firstID)
        XCTAssertTrue(fixture.controller.currentRenderer === first)
        let progress = try await fixture.script("return window.__uploadProgress;", in: first) as? Int
        XCTAssertEqual(progress, 42)
        XCTAssertEqual(fixture.controller.model.tabs.count, 2)

        _ = try await fixture.rpc("home")
        let editedURL = root.appendingPathComponent("c").absoluteString
        _ = try await fixture.rpc("shortcut/open", body: ["url": editedURL, "shortcutId": "public:custom-a"])
        let editedID = fixture.controller.model.activeTabId
        XCTAssertNotEqual(editedID, firstID, "Editing a shortcut URL must open its new target")
        XCTAssertNil(fixture.controller.model.tabs.first { $0.id == firstID }?.shortcutId)
        let edited = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title==='Page-c'", in: edited)
    }

    func testReturnToTabStartAfterTheOriginalHistoryEntryIsReplaced() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let initial = root.appendingPathComponent("a").absoluteString
        let destination = root.appendingPathComponent("b").absoluteString
        for shortcut in [false, true] {
            if shortcut {
                _ = try await fixture.rpc("shortcut/open", body: ["url": initial, "shortcutId": "public:start-test"])
            } else {
                _ = try await fixture.open(root)
            }
            let page = try XCTUnwrap(fixture.controller.currentRenderer)
            let tabID = fixture.controller.model.activeTabId
            try await fixture.wait("document.title==='Page-a'", in: page)
            _ = try await fixture.script("location.replace(destination);", in: page, arguments: ["destination": destination])
            try await fixture.wait("document.title==='Page-b'", in: page)
            try await fixture.wait("!document.getElementById('go-start').disabled", in: fixture.controller.ui)
            _ = try await fixture.script("document.getElementById('go-start').click();", in: fixture.controller.ui)
            try await fixture.wait("document.title==='Page-a'", in: page)
            XCTAssertEqual(fixture.controller.model.activeTabId, tabID)
            XCTAssertEqual(page.url?.absoluteString, initial)
        }
    }

    func testSwitchingOpenTabsKeepsEachLivePage() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let first = try await fixture.open(root, path: "a")
        let firstID = fixture.controller.model.activeTabId
        _ = try await fixture.script("window.__inProgress='first';return true;", in: first)

        _ = try await fixture.rpc("tabs/new")
        let second = try await fixture.open(root, path: "b")
        let secondID = fixture.controller.model.activeTabId
        _ = try await fixture.script("window.__inProgress='second';return true;", in: second)

        _ = try await fixture.rpc("tabs/select", body: ["tabId": firstID])
        XCTAssertTrue(fixture.controller.currentRenderer === first)
        let firstProgress = try await fixture.script("return window.__inProgress;", in: first) as? String
        XCTAssertEqual(firstProgress, "first")

        _ = try await fixture.rpc("tabs/select", body: ["tabId": secondID])
        XCTAssertTrue(fixture.controller.currentRenderer === second)
        let secondProgress = try await fixture.script("return window.__inProgress;", in: second) as? String
        XCTAssertEqual(secondProgress, "second")
    }

    func testOpeningAnAddressFromHomeKeepsTheShortcutPage() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let shortcut = ["url": root.appendingPathComponent("a").absoluteString, "shortcutId": "public:custom-a"]
        _ = try await fixture.rpc("shortcut/open", body: shortcut)
        let shortcutID = fixture.controller.model.activeTabId
        let page = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title==='Page-a'", in: page)
        _ = try await fixture.script("history.pushState({},'', '#upload'); window.__uploadProgress=42; return true;", in: page)
        _ = try await fixture.rpc("home")

        let other = try await fixture.open(root, path: "b")
        XCTAssertFalse(other === page)
        _ = try await fixture.rpc("home")
        _ = try await fixture.rpc("shortcut/open", body: shortcut)

        XCTAssertEqual(fixture.controller.model.activeTabId, shortcutID)
        XCTAssertTrue(fixture.controller.currentRenderer === page)
        let progress = try await fixture.script("return [location.hash, window.__uploadProgress];", in: page) as? [Any]
        XCTAssertEqual(progress?.first as? String, "#upload")
        XCTAssertEqual(progress?.last as? Int, 42)
    }

    func testDeviceChoiceIsRestrictedToIncognitoAndLeavesOrdinaryTabUnchanged() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let ordinaryID = fixture.controller.model.activeTabId
        let ordinary = try await fixture.open(root)
        let ordinaryAgent = try await fixture.script("return navigator.userAgent;", in: ordinary) as? String
        let ordinaryIdentity = try await fixture.script("return {platform:navigator.platform,touch:navigator.maxTouchPoints,width:screen.width,dpr:devicePixelRatio};", in: ordinary) as? [String: Any]
        XCTAssertFalse(ordinaryAgent?.isEmpty ?? true)
        let profile = try XCTUnwrap(fixture.controller.model.profiles.first { $0["mobile"] as? Bool == false })
        let profileID = try XCTUnwrap(profile["id"] as? String)
        do { _ = try await fixture.rpc("private-device", body: ["profileId": profileID]); XCTFail("Normal tabs must reject device changes") }
        catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        _ = try await fixture.rpc("private-device", body: ["profileId": profileID])
        let privatePage = try await fixture.open(root)
        XCTAssertEqual(privatePage.customUserAgent, profile["userAgent"] as? String)
        XCTAssertEqual(privatePage.configuration.defaultWebpagePreferences.preferredContentMode, .desktop)
        XCTAssertFalse(privatePage.configuration.websiteDataStore.isPersistent)
        let masked = try await fixture.script("return {platform:navigator.platform,cores:navigator.hardwareConcurrency,touch:navigator.maxTouchPoints,width:screen.width,height:screen.height,dpr:devicePixelRatio};", in: privatePage) as? [String: Any]
        XCTAssertEqual(masked?["platform"] as? String, profile["platform"] as? String)
        XCTAssertEqual(masked?["cores"] as? Int, profile["cores"] as? Int)
        XCTAssertEqual(masked?["touch"] as? Int, profile["touch"] as? Int)
        XCTAssertEqual(masked?["width"] as? Int, profile["width"] as? Int)
        XCTAssertEqual(masked?["height"] as? Int, profile["height"] as? Int)
        XCTAssertEqual((masked?["dpr"] as? NSNumber)?.doubleValue, (profile["dpr"] as? NSNumber)?.doubleValue)
        _ = try await fixture.rpc("tabs/select", body: ["tabId": ordinaryID])
        XCTAssertEqual(fixture.controller.model.active.profileId, BrowserModel.actualProfile)
        let systemPage = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        XCTAssertEqual(ordinary.customUserAgent, systemPage.customUserAgent)
        XCTAssertEqual(ordinary.configuration.defaultWebpagePreferences.preferredContentMode, .recommended)
        let currentAgent = try await fixture.script("return navigator.userAgent;", in: ordinary) as? String
        XCTAssertEqual(currentAgent, ordinaryAgent)
        let currentIdentity = try await fixture.script("return {platform:navigator.platform,touch:navigator.maxTouchPoints,width:screen.width,dpr:devicePixelRatio};", in: ordinary) as? [String: Any]
        XCTAssertEqual(currentIdentity?["platform"] as? String, ordinaryIdentity?["platform"] as? String)
        XCTAssertEqual(currentIdentity?["touch"] as? Int, ordinaryIdentity?["touch"] as? Int)
        XCTAssertEqual(currentIdentity?["width"] as? Int, ordinaryIdentity?["width"] as? Int)
        XCTAssertEqual((currentIdentity?["dpr"] as? NSNumber)?.doubleValue,
                       (ordinaryIdentity?["dpr"] as? NSNumber)?.doubleValue)
    }

    func testManualPrivateTabsUseTheLastExplicitDeviceChoiceInTheirSession() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let controller = fixture.controller
        let profile = try XCTUnwrap(controller.model.profile("windows-chrome"))
        let userAgent = try XCTUnwrap(profile["userAgent"] as? String)
        let privateTab = ["privateBrowsing": true]

        _ = try await fixture.rpc("tabs/new", body: privateTab)
        _ = try await fixture.rpc("private-device", body: ["profileId": "windows-chrome"])
        let firstID = controller.model.activeTabId
        let sessionID = try XCTUnwrap(controller.model.active.privateSessionID)
        let first = try await fixture.open(root)

        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(controller.model.active.profileId, "windows-chrome")
        XCTAssertEqual(controller.model.active.privateSessionID, sessionID)
        let second = try await fixture.open(root, path: "b")
        XCTAssertEqual(second.customUserAgent, userAgent)
        XCTAssertEqual(second.configuration.defaultWebpagePreferences.preferredContentMode, .desktop)
        XCTAssertTrue(second.configuration.websiteDataStore === first.configuration.websiteDataStore)

        let secondID = controller.model.activeTabId
        _ = try await fixture.rpc("private-device", body: ["profileId": BrowserModel.actualProfile])
        XCTAssertNotEqual(controller.model.activeTabId, secondID)
        XCTAssertTrue(controller.renderers[secondID] === second)
        XCTAssertEqual(second.customUserAgent, userAgent)

        _ = try await fixture.rpc("tabs/select", body: ["tabId": firstID])
        XCTAssertTrue(controller.currentRenderer === first)
        XCTAssertEqual(controller.model.active.profileId, "windows-chrome")
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(controller.model.active.profileId, BrowserModel.actualProfile)
        XCTAssertEqual(controller.model.active.privateSessionID, sessionID)

        _ = try await fixture.rpc("tabs/select", body: ["tabId": firstID])
        _ = try await fixture.rpc("private-device", body: ["profileId": "windows-chrome"])
        XCTAssertTrue(controller.currentRenderer === first)
        _ = try await fixture.rpc("tabs/new")
        XCTAssertFalse(controller.model.active.isPrivate)
        XCTAssertNil(controller.model.active.privateSessionID)
        XCTAssertEqual(controller.model.active.profileId, BrowserModel.actualProfile)
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(controller.model.active.profileId, "windows-chrome")
        XCTAssertEqual(controller.model.active.privateSessionID, sessionID)
    }

    func testSeparatePrivateSessionsKeepTheirOwnChoiceAndDiscardItWhenClosed() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        _ = try await fixture.start()
        let model = fixture.controller.model
        let ordinaryID = model.activeTabId
        let privateTab = ["privateBrowsing": true]

        _ = try await fixture.rpc("tabs/new", body: privateTab)
        _ = try await fixture.rpc("private-device", body: ["profileId": "windows-chrome"])
        let mainID = model.activeTabId
        let mainSession = try XCTUnwrap(model.active.privateSessionID)

        _ = try await fixture.rpc("private-device", body: ["profileId": "iphone-se", "separateSession": true])
        let separateID = model.activeTabId
        let separateSession = try XCTUnwrap(model.active.privateSessionID)
        XCTAssertNotEqual(mainSession, separateSession)
        XCTAssertEqual(model.active.profileId, "iphone-se")
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(model.active.privateSessionID, separateSession)
        XCTAssertEqual(model.active.profileId, "iphone-se")

        _ = try await fixture.rpc("tabs/select", body: ["tabId": ordinaryID])
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        let siblingID = model.activeTabId
        XCTAssertEqual(model.active.privateSessionID, mainSession)
        XCTAssertEqual(model.active.profileId, "windows-chrome")
        _ = try await fixture.rpc("tabs/close", body: ["tabId": siblingID])
        _ = try await fixture.rpc("tabs/close", body: ["tabId": mainID])

        _ = try await fixture.rpc("tabs/select", body: ["tabId": ordinaryID])
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(model.active.profileId, BrowserModel.actualProfile)
        _ = try await fixture.rpc("tabs/select", body: ["tabId": separateID])
        _ = try await fixture.rpc("tabs/new", body: privateTab)
        XCTAssertEqual(model.active.privateSessionID, separateSession)
        XCTAssertEqual(model.active.profileId, "iphone-se")

        _ = try await fixture.rpc("tabs/private/close")
        XCTAssertEqual(model.privateProfileID(for: separateSession), BrowserModel.actualProfile)
    }

    func testRealHistoryAndCompactHomeGlyphFollowNavigation() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let page = try await fixture.open(root, webApp: true)
        try await fixture.wait("document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        let compactGlyph = try await fixture.script("return getComputedStyle(document.querySelector('.home-glyph')).display!=='none' && !document.querySelector('#go-home img');", in: fixture.controller.ui) as? Bool
        XCTAssertEqual(compactGlyph, true)
        _ = try await fixture.open(root, path: "b", webApp: true)
        try await fixture.wait("!document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        page.goBack(); try await fixture.wait("document.title==='Page-a'", in: page)
        try await fixture.wait("document.getElementById('go-back').disabled && !document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        _ = try await fixture.open(root, path: "c", webApp: true)
        try await fixture.wait("document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        let state = fixture.controller.state()
        XCTAssertEqual(state["canGoBack"] as? Bool, true)
        XCTAssertEqual(state["canGoForward"] as? Bool, false)
    }

    func testFreshTabHistoryTracksPushStateReplaceStateAndSameDocumentBackForward() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let page = try await fixture.open(root)
        try await fixture.wait("document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        _ = try await fixture.script("history.replaceState({},'', '#replaced'); return true;", in: page)
        try await fixture.wait("document.getElementById('address').value.endsWith('#replaced') && document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        _ = try await fixture.script("history.pushState({},'', '#next'); return true;", in: page)
        try await fixture.wait("document.getElementById('address').value.endsWith('#next') && !document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        XCTAssertTrue(fixture.controller.model.active.url.hasSuffix("#next"))
        page.goBack()
        try await fixture.wait("document.getElementById('address').value.endsWith('#replaced') && document.getElementById('go-back').disabled && !document.getElementById('go-forward').disabled", in: fixture.controller.ui)
        page.goForward()
        try await fixture.wait("document.getElementById('address').value.endsWith('#next') && !document.getElementById('go-back').disabled && document.getElementById('go-forward').disabled", in: fixture.controller.ui)
    }

    func testPrivatePopupInheritsItsOpenerProfileAndTemporaryWebsiteSession() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let controller = fixture.controller
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        _ = try await fixture.rpc("private-device", body: ["profileId": "windows-chrome"])
        let openerSession = try XCTUnwrap(controller.model.active.privateSessionID)
        let opener = try await fixture.open(root)

        _ = try await fixture.rpc("private-device", body: ["profileId": BrowserModel.actualProfile])
        _ = try await fixture.rpc("private-device", body: ["profileId": "iphone-se", "separateSession": true])
        XCTAssertNotEqual(controller.model.active.privateSessionID, openerSession)
        let popup = try controller.createSiteWindow(from: opener, configuration: opener.configuration, url: nil)
        let created = try XCTUnwrap(controller.model.tabs.last)
        XCTAssertTrue(created.isPrivate)
        XCTAssertEqual(created.profileId, "windows-chrome")
        XCTAssertEqual(created.privateSessionID, openerSession)
        XCTAssertEqual(popup.customUserAgent, opener.customUserAgent)
        XCTAssertFalse(popup.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(popup.configuration.websiteDataStore === opener.configuration.websiteDataStore)

        _ = try await fixture.rpc("tabs/select", body: ["tabId": created.id])
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        XCTAssertEqual(controller.model.active.privateSessionID, openerSession)
        XCTAssertEqual(controller.model.active.profileId, BrowserModel.actualProfile)
    }
}
