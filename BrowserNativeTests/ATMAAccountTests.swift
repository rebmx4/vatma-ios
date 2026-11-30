import XCTest
@testable import ATMA

@MainActor
final class ATMAAccountTests: XCTestCase {
    func testAccountSheetOpensOnlyFromRegularSettings() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let browser = fixture.controller

        let withoutSettings = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(withoutSettings as? Bool, false)

        _ = try await fixture.rpc("panel", body: ["panel": "settings"])
        let opened = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(opened as? Bool, true)
        XCTAssertNotNil(browser.presentedViewController)

        await withCheckedContinuation { continuation in
            browser.dismiss(animated: false) { continuation.resume() }
        }
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        _ = try await fixture.rpc("panel", body: ["panel": "settings"])
        let incognito = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(incognito as? Bool, false)
        XCTAssertNil(browser.presentedViewController)
    }
}
