import XCTest
@testable import ATMA

final class BrowserAppUpdateTests: XCTestCase {
    func testShowsOnlyANewerCompatibleAppStoreVersion() {
        let listing = Data("""
        {"results":[{"trackId":6826668990,"bundleId":"ru.atma.browser","version":"1.0.10","minimumOsVersion":"17.0"}]}
        """.utf8)
        XCTAssertEqual(BrowserAppUpdate.availableVersion(in: listing, installed: "1.0.9", system: "17.0.0"), "1.0.10")
        XCTAssertNil(BrowserAppUpdate.availableVersion(in: listing, installed: "1.0.10", system: "17.0"))
        XCTAssertNil(BrowserAppUpdate.availableVersion(in: listing, installed: "1.1", system: "18.0"))
        XCTAssertNil(BrowserAppUpdate.availableVersion(in: listing, installed: "1.0.9", system: "16.7"))
    }

    func testMissingOrUnrelatedListingsDoNotShowAnUpdate() {
        let unrelated = Data("""
        {"results":[{"trackId":1,"bundleId":"ru.atma.browser","version":"2.0","minimumOsVersion":"17.0"}]}
        """.utf8)
        for data in [unrelated, Data("{\"results\":[]}".utf8), Data()] {
            XCTAssertNil(BrowserAppUpdate.availableVersion(in: data, installed: "1.0", system: "18.0"))
        }
    }
}
