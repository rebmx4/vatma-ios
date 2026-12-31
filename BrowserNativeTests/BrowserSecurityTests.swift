import XCTest
@testable import ATMA

final class BrowserSecurityTests: XCTestCase {
    func testBundledRussianRootIsLimitedToNamedSiteDomains() {
        for host in ["vk.com", "id.vk.ru", "dzen.ru", "ya.ru", "passport.yandex.ru",
                     "video.rutube.ru", "ok.ru", "m.ok.ru",
                     "vtb.ru", "online.vtb.ru", "tbank.ru", "www.tbank.ru", "sber.ru",
                     "online.sberbank.ru", "www.sberbank.com", "ONLINE.VTB.RU"] {
            XCTAssertTrue(SiteTrust.allowsBundledRoots(for: host), host)
        }
        for host in ["example.com", "fakevk.com", "vk.com.evil.test", "evilrutube.ru", ".ok.ru", "ok.ru.",
                     "myya.ru", "yandex.ru.evil.test",
                     "fakevtb.ru", "vtb.ru.evil.test", "tbank.ru.evil.test", "sberbank1.ru",
                     "gazprombank.ru", ""] {
            XCTAssertFalse(SiteTrust.allowsBundledRoots(for: host), host)
        }
    }

    func testAddressRejectsScriptAndEmbeddedCredentials() throws {
        for input in ["javascript:alert(1)", "data:text/html,hello", "file:///etc/passwd",
                      "https://user:secret@example.com", "ftp://example.com"] {
            XCTAssertThrowsError(try AddressResolver.resolve(input, engine: "google"), input)
        }
        XCTAssertEqual(try AddressResolver.resolve("example.com/a", engine: "google").absoluteString,
                       "https://example.com/a")
        let search = try AddressResolver.resolve("two words & more", engine: "google")
        XCTAssertEqual(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                       "two words & more")
    }

    func testCopiedAddressAcrossLineBreaksKeepsTheHostPathAndParameters() throws {
        let expected = "https://www.youtube.com/live/Example_123?si=demo_Ab7-Example"
        for input in ["https://\nwww.youtube.com/live/Example_123?\nsi=demo_Ab7-Example", "https:// www.youtube.com/live/Example_123? si=demo_Ab7-Example"] {
            XCTAssertEqual(try AddressResolver.resolve(input, engine: "google").absoluteString, expected)
        }
        XCTAssertEqual(try AddressResolver.resolve("https://example.com/path? a=one%20two&b=C%2B%2B#section", engine: "google").absoluteString,
                       "https://example.com/path?a=one%20two&b=C%2B%2B#section")
        for input in ["https://ex ample.com/", "https://exa\nmple.com/", "https://\nuser:pass@example.com", "ftp://\nexample.com", "https://"] {
            XCTAssertThrowsError(try AddressResolver.resolve(input, engine: "google"), input)
        }
        let query = "  find these links with spaces  "
        let search = try AddressResolver.resolve(query, engine: "google")
        XCTAssertEqual(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, query.trimmingCharacters(in: .whitespaces))
        XCTAssertThrowsError(try AddressResolver.resolve("find these\nlinks", engine: "google"))
        let nested = "https://example.com/path?next=https://nested.example/?q=2&b=3#fragment?query=1"
        XCTAssertEqual(try AddressResolver.resolve(nested, engine: "google").absoluteString, nested)
    }

    func testCookieIdentityIncludesProfileDomainPathAndName() {
        let root = CookieIdentity.id(profile: "one", domain: ".example.com", path: "/", name: "sid")
        XCTAssertNotEqual(root, CookieIdentity.id(profile: "one", domain: ".example.com", path: "/admin", name: "sid"))
        XCTAssertNotEqual(root, CookieIdentity.id(profile: "two", domain: ".example.com", path: "/", name: "sid"))
        XCTAssertEqual(root.count, 64)
        XCTAssertEqual(root, CookieIdentity.id(profile: "one", domain: ".example.com", path: "/", name: "sid"))
        XCTAssertNotEqual(CookieIdentity.id(profile: "a|b", domain: "c", path: "/", name: "x"),
                          CookieIdentity.id(profile: "a", domain: "b|c", path: "/", name: "x"))
    }

    func testSearchResultsRecognitionKeepsTheExactQuery() throws {
        for engine in AddressResolver.engines {
            let search = try AddressResolver.resolve("Учебник C++", engine: engine)
            XCTAssertTrue(AddressResolver.isSearchResults(search), engine)
            XCTAssertEqual(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "Учебник C++")
            XCTAssertTrue(search.absoluteString.contains("C%2B%2B"), engine)
        }
        XCTAssertFalse(AddressResolver.isSearchResults(try AddressResolver.validated("https://www.google.com/")))
        XCTAssertFalse(AddressResolver.isSearchResults(try AddressResolver.validated("https://www.google.com/search?q=")))
    }

    func testCookieSelectionDoesNotDeleteSameNameAtAnotherPath() throws {
        let root = try XCTUnwrap(HTTPCookie(properties: [.domain: "example.com", .path: "/", .name: "sid", .value: "root"]))
        let admin = try XCTUnwrap(HTTPCookie(properties: [.domain: "example.com", .path: "/admin", .name: "sid", .value: "admin"]))
        let selected = CookieIdentity.select([root, admin], profile: "p", ids: [CookieIdentity.id(profile: "p", cookie: admin)])
        XCTAssertEqual(selected.map(\.path), ["/admin"])
        XCTAssertTrue(CookieIdentity.select([root], profile: "different", ids: [CookieIdentity.id(profile: "p", cookie: root)]).isEmpty)
    }

    func testResourcePathRejectsTraversalAndEncodedTraversal() {
        for path in ["/../secret", "/%2e%2e/secret", "/%252e%252e/secret", "/a\\b", "//secret", "/a/./b"] {
            XCTAssertNil(UIResourcePath.relative(path), path)
        }
        XCTAssertEqual(UIResourcePath.relative("/?context=ios"), "index.html")
        XCTAssertEqual(UIResourcePath.relative("/app.js?v=1"), "app.js")
    }
}
