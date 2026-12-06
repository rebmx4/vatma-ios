import XCTest
@testable import ATMA

@MainActor
final class BrowserTabStartTests: XCTestCase {
    func testTabStartReturnsToTheSearchQueryInEachWorkspace() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let queryPath = "/a?q=two%20words"
        let root = try await fixture.start(redirects: [queryPath: "/a"])
        let searchURL = try XCTUnwrap(URL(string: queryPath, relativeTo: root)?.absoluteURL)
        for privateDesktop in [false, true] {
            _ = try await fixture.rpc("desktop/scope", body: ["privateDesktop": privateDesktop])
            for (incognito, shortcut) in [(false, false), (true, false), (false, true)] {
                _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": incognito])
                let page = try await fixture.open(root, path: "b", webApp: shortcut)
                let tabID = fixture.controller.model.activeTabId
                fixture.controller.model.tabs[fixture.controller.model.activeIndex].searchStartURL = searchURL.absoluteString
                fixture.controller.publish()
                try await fixture.wait("!document.getElementById('go-start').disabled", in: fixture.controller.ui)
                _ = try await fixture.script("document.getElementById('go-start').click();", in: fixture.controller.ui)
                try await fixture.wait("document.title === 'Page-a' && document.readyState === 'complete'", in: page)
                XCTAssertEqual(fixture.controller.model.activeTabId, tabID)
                XCTAssertEqual(fixture.controller.model.active.isPrivate, incognito)
                XCTAssertEqual(fixture.controller.model.active.isPrivateDesktop, privateDesktop)
                XCTAssertEqual(page.backForwardList.currentItem?.initialURL, searchURL)
            }
        }
    }

    func testTabStartKeepsTheOriginalPageWhenThereWasNoEarlierNavigation() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let page = try await fixture.open(root, path: "b")
        _ = try await fixture.rpc("tabs/start", body: ["tabId": fixture.controller.model.activeTabId])
        XCTAssertEqual(page.url, root.appendingPathComponent("b"))
        XCTAssertFalse(page.canGoBack)
    }

    func testTabStartUsesTheExistingHistoryItemAndAllowsGoingForward() async throws {
        let fixture = try BrowserControllerFixture(); defer { fixture.close() }
        let root = try await fixture.start()
        let page = try await fixture.open(root)
        _ = try await fixture.open(root, path: "b")
        _ = try await fixture.rpc("tabs/start", body: ["tabId": fixture.controller.model.activeTabId])
        try await fixture.wait("document.title === 'Page-a' && document.readyState === 'complete'", in: page)
        XCTAssertTrue(page.canGoForward)
    }
}
