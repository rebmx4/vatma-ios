import XCTest
import WebKit
@testable import ATMA

final class BrowserMediaTests: XCTestCase {
    func testFullscreenAndPiPRequestsShareThePlaybackHandoff() throws {
        for flag in ["pipPending", "fullscreenHandoff", "pip", "fullscreen"] {
            let state = try BrowserMediaPolicy.snapshot(["available": true, "paused": true, "currentTime": 53.0, flag: true])
            XCTAssertTrue(BrowserMediaPolicy.usesSystemPlayer(state))
            if flag == "fullscreen" || flag == "fullscreenHandoff" {
                XCTAssertGreaterThan(BrowserMediaPolicy.handoffGrace(state), 1.8 + 0.9)
            } else {
                XCTAssertEqual(BrowserMediaPolicy.handoffGrace(state), flag == "pip" ? 0 : 2)
            }
            XCTAssertEqual(BrowserMediaPolicy.enteringPiP(state), flag == "pipPending" || flag == "fullscreenHandoff")
            XCTAssertEqual(state["currentTime"] as? Double, 53)
        }
        XCTAssertFalse(BrowserMediaPolicy.usesSystemPlayer(["available": false]))
        XCTAssertEqual(BrowserMediaPolicy.handoffGrace(["available": true, "paused": false]), 0)
    }

    func testCompactSearchLabelPreservesLiteralPlusAndChecksTheProvider() throws {
        let url = try XCTUnwrap(URL(string: "https://google.com/search?q=C%2B%2B+examples"))
        XCTAssertEqual(AddressResolver.searchQuery(url), "C++ examples")
        XCTAssertNil(AddressResolver.searchQuery(try XCTUnwrap(URL(string: "https://example.org/search?q=test"))))
    }

    @MainActor
    func testMediaScriptsAreRestoredWhenTheControllerWasCleared() {
        let page = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        defer { BrowserPageScripts.forget(page) }
        let controller = page.configuration.userContentController
        BrowserPageScripts.configure(page)
        let initial = controller.userScripts.map { $0.source }
        XCTAssertTrue(initial.contains { $0.contains("function installAtmaMediaPage") })
        controller.removeAllUserScripts()
        BrowserPageScripts.configure(page)
        BrowserPageScripts.configure(page)
        XCTAssertEqual(controller.userScripts.map { $0.source }, initial)
    }

    func testOnlyMediaCommandsAndFinitePositionsAreAccepted() throws {
        XCTAssertEqual(try BrowserMediaPolicy.command(["type": "skip", "seconds": -10])["type"] as? String, "skip")
        XCTAssertThrowsError(try BrowserMediaPolicy.command(["type": "navigate", "url": "file:///private"]))
        XCTAssertThrowsError(try BrowserMediaPolicy.command(["type": "seek", "seconds": Double.nan]))
        XCTAssertThrowsError(try BrowserMediaPolicy.command(["type": "seek", "seconds": true]))
        XCTAssertEqual(try BrowserMediaPolicy.command(["type": "toggle"])["type"] as? String, "toggle")
        XCTAssertEqual(try BrowserMediaPolicy.command(["type": "seek", "seconds": 25, "resume": true])["resume"] as? Bool, true)
        XCTAssertNil(try BrowserMediaPolicy.command(["type": "skip", "seconds": 10, "resume": true])["resume"])
    }

    func testPlaybackStateAllowsRemoteScrubbingOnlyForSeekableRecordedMedia() throws {
        let media: [String: Any] = ["available": true, "paused": false, "currentTime": 4.0, "duration": 100.0, "playbackRate": 1.5]
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(media)["seekable"] as? Bool, true)
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(media)["playbackRate"] as? Double, 1.5)
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(media.merging(["seekable": false]) { _, new in new })["seekable"] as? Bool, false)
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(media.merging(["duration": NSNull()]) { _, new in new })["seekable"] as? Bool, false)
    }

    func testUntrustedStateIsBoundedAndNeverReturnsMediaURLs() throws {
        let parsed = try BrowserMediaPolicy.snapshot(["version": 1, "available": true, "title": String(repeating: "x", count: 900),
            "paused": false, "currentTime": 4.0, "duration": 100.0, "pip": false, "pipAvailable": true,
            "url": "https://media.invalid/private-token"])
        XCTAssertEqual((parsed["title"] as? String)?.count, 200)
        XCTAssertNil(parsed["url"])
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(parsed.merging(["fullscreen": true]) { _, new in new })["fullscreen"] as? Bool, true)
        XCTAssertEqual(try BrowserMediaPolicy.snapshot(parsed.merging(["fullscreen": true, "pip": true]) { _, new in new })["fullscreen"] as? Bool, false)
        XCTAssertThrowsError(try BrowserMediaPolicy.snapshot(["version": 1, "available": true, "currentTime": Double.infinity]))
    }

    func testMediaMessageOriginRequiresTheExactMainDocument() {
        let page = URL(string: "https://www.youtube.com/watch?v=fixture")!
        XCTAssertTrue(BrowserMediaPolicy.matches(page: page, scheme: "https", host: "www.youtube.com", port: 443))
        XCTAssertTrue(BrowserMediaPolicy.matches(page: page, scheme: "https", host: "www.youtube.com", port: 0))
        XCTAssertFalse(BrowserMediaPolicy.matches(page: page, scheme: "https", host: "youtube.com.example.invalid", port: 443))
        XCTAssertFalse(BrowserMediaPolicy.matches(page: page, scheme: "http", host: "www.youtube.com", port: 80))
    }
}
