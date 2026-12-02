import WebKit
import XCTest
@testable import ATMA

@MainActor
final class BrowserUIStartupTests: XCTestCase {
    func testMissingStylesheetRetriesWithoutChangingOrigin() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let browser = fixture.controller
        failStylesheet(forAttempts: 1, in: browser.ui)

        XCTAssertFalse(browser.uiStartup.isReady)
        try await fixture.wait("sessionStorage.getItem('atma-test-startup-attempts') === '2'", in: browser.ui)
        let deadline = Date().addingTimeInterval(8)
        while !browser.uiStartup.isReady && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(browser.uiStartup.isReady)
        let url = try XCTUnwrap(browser.ui.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first { $0.name == "desktopRegion" }?.value,
                       Locale.autoupdatingCurrent.region?.identifier)
        let ready = try await fixture.script("""
            return !!document.body.dataset.mode && [...document.styleSheets].some(sheet => sheet.href?.endsWith('/incognito.css'));
            """, in: browser.ui)
        XCTAssertEqual(ready as? Bool, true)
    }

    func testFinalStartupAttemptRebuildsInterfaceAtTheSameOrigin() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let browser = fixture.controller
        let original = try XCTUnwrap(browser.ui)
        failStylesheet(forAttempts: 2, in: original)

        let deadline = Date().addingTimeInterval(18)
        var originalPort: Int?
        while !browser.uiStartup.isReady && Date() < deadline {
            if browser.ui === original, let port = original.url?.port { originalPort = port }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(browser.uiStartup.isReady)
        XCTAssertFalse(browser.ui === original)
        XCTAssertEqual(try XCTUnwrap(browser.ui.url?.port), try XCTUnwrap(originalPort))
    }

    func testTemporarilyOccupiedSavedPortRecoversWithoutMovingTheOrigin() async throws {
        let reservation = try BrowserRenderingFixtureServer(resources: [:])
        let reserved = try await reservation.start()
        let port = try XCTUnwrap(reserved.port)
        let suite = "atma.tests.loopback." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); reservation.stop() }
        defaults.set(port, forKey: "atma.ui.loopback.port")
        let browserServer = LocalUIServer(defaults: defaults)
        async let first = start(browserServer)
        async let second = start(browserServer)
        try await Task.sleep(for: .milliseconds(380))
        XCTAssertEqual(browserServer.port, 0)
        reservation.stop()

        let (one, two) = try await (first, second)
        XCTAssertEqual(one, two)
        XCTAssertEqual(one.port, port)
        XCTAssertEqual(defaults.integer(forKey: "atma.ui.loopback.port"), port)
        let (html, response) = try await URLSession.shared.data(from: one)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: html, as: UTF8.self).contains("go-home"))
    }

    func testTerminatedChromeIsRecreatedWithoutLosingLocalDataOrWebsite() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let root = try await fixture.start()
        let controller = fixture.controller
        try await waitUntilReady(controller)
        let site = try await fixture.open(root)
        let oldChrome = try XCTUnwrap(controller.ui)
        let origin = try XCTUnwrap(oldChrome.url?.port)
        _ = try await fixture.script("localStorage.setItem('atma-test-chrome-recovery', 'preserved'); return true;", in: oldChrome)

        controller.uiStartup.processDidTerminate()
        XCTAssertFalse(controller.ui === oldChrome)
        XCTAssertTrue(controller.currentRenderer === site)
        try await waitUntilReady(controller)
        XCTAssertEqual(controller.ui.url?.port, origin)
        let stored = try await fixture.script("""
            const value = localStorage.getItem('atma-test-chrome-recovery');
            localStorage.removeItem('atma-test-chrome-recovery'); return value;
            """, in: controller.ui)
        XCTAssertEqual(stored as? String, "preserved")
        XCTAssertTrue(controller.currentRenderer === site)
    }

    private func start(_ server: LocalUIServer) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            server.start { continuation.resume(with: $0) }
        }
    }

    private func failStylesheet(forAttempts numberOfAttempts: Int, in view: WKWebView) {
        let source = """
        if (location.protocol === 'http:') {
            const key = 'atma-test-startup-attempts';
            const attempts = Number(sessionStorage.getItem(key)) + 1;
            sessionStorage.setItem(key, String(attempts));
            if (attempts <= \(numberOfAttempts)) {
                const sheet = Object.getOwnPropertyDescriptor(HTMLLinkElement.prototype, 'sheet').get;
                Object.defineProperty(HTMLLinkElement.prototype, 'sheet', {
                    get() { return this.getAttribute('href') === '/incognito.css' ? null : sheet.call(this); }
                });
            }
        }
        """
        view.configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }

    private func waitUntilReady(_ controller: BrowserController) async throws {
        let deadline = Date().addingTimeInterval(18)
        while !controller.uiStartup.isReady && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(controller.uiStartup.isReady)
    }
}
