import XCTest
import WebKit
@testable import ATMA

extension BrowserRenderingTests {
    func testPlaybackContinuesAcrossPeriodicNativeMediaStateReports() async throws {
        let page = try await openVideo()
        let startValue = try await script("return document.querySelector('video').currentTime;", in: page)
        let start = try XCTUnwrap(startValue as? Double)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let statusValue = try await script("const v=document.querySelector('video'); return {paused:v.paused,time:v.currentTime};", in: page)
        let status = try XCTUnwrap(statusValue as? [String: Any])
        XCTAssertEqual(status["paused"] as? Bool, false, "State reporting must not stop the website's player")
        XCTAssertGreaterThan(try XCTUnwrap(status["time"] as? Double), start + 2)
    }

    func testPiPTraceDoesNotReplacePlaybackStateOrAcceptArbitraryPageData() async throws {
        let page = try await openVideo()
        let received = expectation(description: "PiP diagnostics reached the native bridge")
        let originalTrace = controller.media.didTrace
        defer { controller.media.didTrace = originalTrace }
        var recorded: [String] = []
        controller.media.didTrace = { view, _, events in
            guard view === page else { return }
            recorded = events
            if events.last?.hasSuffix("pip-leave-event") == true { received.fulfill() }
        }
        _ = try await script("""
            const bridge = window.webkit.messageHandlers.atmaMedia;
            bridge.postMessage({version:1,pipTrace:'https://example.invalid/sensitive'});
            bridge.postMessage({version:1,pipTrace:'pip-target-blocked',available:false});
            bridge.postMessage({version:1,pipTrace:'pip-entry-event'});
            bridge.postMessage({version:1,pipTrace:'pip-leave-event'});
            return true;
            """, in: page)
        await fulfillment(of: [received], timeout: 5)
        XCTAssertTrue(recorded.contains { $0.hasSuffix("pip-entry-event") })
        XCTAssertFalse(recorded.contains { $0.contains("sensitive") || $0.contains("pip-target-blocked") })
        XCTAssertEqual(controller.media.state["available"] as? Bool, true)
        XCTAssertEqual(controller.media.state["paused"] as? Bool, false)
        XCTAssertEqual(controller.media.state["pip"] as? Bool, false)
    }
}
