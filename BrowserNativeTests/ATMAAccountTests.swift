import XCTest
@testable import ATMA

@MainActor
final class ATMAAccountTests: XCTestCase {
    func testAccountSheetOpensOnlyFromRegularSettings() async throws {
        XCTAssertTrue(GoogleAccount.isConfigured)
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let browser = fixture.controller

        let withoutSettings = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(withoutSettings as? Bool, false)

        _ = try await fixture.rpc("panel", body: ["panel": "settings"])
        let opened = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(opened as? Bool, true)
        let sheet = try XCTUnwrap(browser.presentedViewController)
        let didPresent = try await waitUntil {
            sheet.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil
        }
        XCTAssertTrue(didPresent)
        browser.dismiss(animated: false)
        let didDismiss = try await waitUntil { browser.presentedViewController == nil }
        XCTAssertTrue(didDismiss)
        _ = try await fixture.rpc("tabs/new", body: ["privateBrowsing": true])
        _ = try await fixture.rpc("panel", body: ["panel": "settings"])
        let incognito = try await fixture.rpc("atma-account/open", body: ["language": "ru"])
        XCTAssertEqual(incognito as? Bool, false)
        XCTAssertNil(browser.presentedViewController)
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}
