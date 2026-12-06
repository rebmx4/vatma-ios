import XCTest
import WebKit
@testable import ATMA

@MainActor
final class BrowserPageRecoveryTests: XCTestCase {
    func testRestoringAnUnresponsivePageKeepsTheTabAndItsDataStore() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let root = try await fixture.start()
        let otherPage = try await fixture.open(root)
        let otherTab = fixture.controller.model.activeTabId
        _ = try await fixture.rpc("tabs/new")
        let stalledPage = try await fixture.open(root, path: "b", webApp: true)
        let tab = fixture.controller.model.activeTabId

        fixture.controller.pageRecovery.restoreCurrentPage(otherPage)
        XCTAssertTrue(fixture.controller.currentRenderer === stalledPage)
        fixture.controller.pageRecovery.restoreCurrentPage(stalledPage)
        let recoveredPage = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title === 'Page-b' && document.readyState === 'complete'", in: recoveredPage)
        XCTAssertFalse(recoveredPage === stalledPage)
        XCTAssertTrue(recoveredPage.configuration.websiteDataStore === stalledPage.configuration.websiteDataStore)
        XCTAssertEqual(fixture.controller.model.activeTabId, tab)
        XCTAssertTrue(fixture.controller.webApp)
        XCTAssertTrue(fixture.controller.renderers[otherTab] === otherPage)
    }
}
