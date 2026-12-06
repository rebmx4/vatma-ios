import XCTest
import WebKit
@testable import ATMA

@MainActor
final class BrowserPageProgressTests: XCTestCase {
    func testStopAndFinishClearWebKitProgressFromTheAddressBar() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let root = try await fixture.start(delays: ["/b": 4])
        let page = try await fixture.open(root)
        let ui = try XCTUnwrap(fixture.controller.ui)
        let loading = "document.getElementById('refresh').dataset.loading === 'true' && !document.getElementById('page-load-progress').hidden && Number(document.getElementById('page-load-progress').getAttribute('aria-valuenow')) > 0"
        let idle = "document.getElementById('refresh').dataset.loading === 'false' && document.getElementById('page-load-progress').hidden"
        _ = try await fixture.rpc("open", body: ["url": root.appendingPathComponent("b").absoluteString])
        try await fixture.wait(loading, in: ui)
        let percent = try await fixture.script("return Number(document.getElementById('page-load-progress').getAttribute('aria-valuenow'));", in: ui) as? Double
        XCTAssertLessThan(try XCTUnwrap(percent), 100)
        _ = try await fixture.script("document.getElementById('refresh').click();", in: ui)
        try await fixture.wait(idle, in: ui)
        XCTAssertFalse(page.isLoading)
        _ = try await fixture.open(root, path: "b")
        try await fixture.wait(idle, in: ui)
    }
}
