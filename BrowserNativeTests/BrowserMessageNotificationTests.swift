import XCTest
@testable import ATMA

@MainActor
final class BrowserMessageNotificationTests: XCTestCase {
    func testOnlyLiveTabsMayOwnTheUnreadCount() {
        XCTAssertEqual(BrowserUnread.sourceID(active: "visible", latest: "other", available: ["visible", "other"]), "visible")
        XCTAssertEqual(BrowserUnread.sourceID(active: "loading", latest: "other", available: ["other"]), "other")
        XCTAssertNil(BrowserUnread.sourceID(active: nil, latest: "unloaded", available: ["other"]))
        XCTAssertNil(BrowserUnread.sourceID(active: "closed", latest: "unloaded", available: []))
    }

    func testAlertsRequireAnIncreaseAfterAnObservedBaseline() {
        let threeEach = ["avito": 3, "vk": 3]
        XCTAssertEqual(BrowserMessageNotifications.increased(threeEach, from: [:]), [])
        XCTAssertEqual(BrowserMessageNotifications.increased(threeEach, from: threeEach), [])
        XCTAssertEqual(BrowserMessageNotifications.increased(["avito": 1, "vk": 3], from: threeEach), [])
        XCTAssertEqual(BrowserMessageNotifications.increased(["avito": 4, "vk": 0], from: threeEach), ["avito"])
        XCTAssertEqual(BrowserMessageNotifications.increased(["avito": 1], from: ["avito": 0]), ["avito"])
        XCTAssertEqual(BrowserMessageNotifications.increased([:], from: threeEach), [])
    }

    func testCacheRetainsUnknownButDropsDisabledAndClosedProviders() {
        let counts = ["avito": 3, "vk": 0]
        XCTAssertEqual(BrowserUnread.retainedCounts(counts, providers: ["avito", "vk"], openProviders: ["avito", "vk"]), counts)
        XCTAssertEqual(BrowserUnread.retainedCounts(counts, providers: ["avito"], openProviders: ["avito", "vk"]), ["avito": 3])
        XCTAssertEqual(BrowserUnread.retainedCounts(counts, providers: ["avito", "vk"], openProviders: ["vk"]), ["vk": 0])
        XCTAssertEqual(BrowserUnread.retainedCounts(counts, providers: [], openProviders: ["avito", "vk"]), [:])
    }

    func testOnlySupportedSecureOriginsQualify() throws {
        XCTAssertTrue(BrowserUnread.resourceAvailable)
        XCTAssertEqual(BrowserUnread.provider(for: URL(string: "https://m.vk.ru/mail")), "vk")
        XCTAssertEqual(BrowserUnread.provider(for: URL(string: "https://www.avito.ru/")), "avito")
        XCTAssertNil(BrowserUnread.provider(for: URL(string: "https://vk.com.example.org/")))
        XCTAssertNil(BrowserUnread.provider(for: URL(string: "http://avito.ru/")))
        XCTAssertNil(BrowserUnread.provider(for: nil))
        XCTAssertEqual(BrowserUnread.provider(for: URL(string: "https://mail.example.org/inbox")), "site:mail.example.org")
        XCTAssertNil(BrowserUnread.provider(for: URL(string: "https://example.org:444/")))
        XCTAssertTrue(BrowserUnread.isValidRequest(["avito", "vk", "site:example.org"]))
        XCTAssertFalse(BrowserUnread.isValidRequest(["site:example.org/path"]))
        XCTAssertFalse(BrowserUnread.isValidRequest(["site:vk.com"]))
        XCTAssertFalse(BrowserUnread.isValidRequest(["site:127.0.0.1"]))
        XCTAssertFalse(BrowserUnread.isValidRequest(["site:example.org:443"]))
    }
}
