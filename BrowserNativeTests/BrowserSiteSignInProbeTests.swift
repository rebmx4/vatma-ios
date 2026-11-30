import WebKit
import XCTest
@testable import ATMA

@MainActor
final class BrowserSiteSignInProbeTests: XCTestCase {
    func testSignInPopupReturnsToSiteAfterCrossOriginRedirect() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let site = try BrowserRenderingFixtureServer(resources: [
            "/start": Data("""
                <title>Site</title><a id="signin" target="_blank" rel="opener">Sign in</a>
                <script>
                window.addEventListener('message', event => {
                    if (event.origin === location.origin && event.data === 'fixture-authorized') {
                        document.body.dataset.sso = 'returned'
                    }
                })
                </script>
                """.utf8),
            "/return": Data("""
                <title>Return</title><script>
                if (window.opener) {
                    window.opener.postMessage('fixture-authorized', location.origin)
                    window.close()
                }
                </script>
                """.utf8)
        ])
        let siteURL = try await site.start()
        defer { site.stop() }
        let provider = try BrowserRenderingFixtureServer(
            resources: ["/signin": Data("<title>Provider</title><a id='approve' href='/authorize'>Continue</a>".utf8)],
            redirects: ["/authorize": siteURL.appendingPathComponent("return").absoluteString]
        )
        let providerURL = try await provider.start()
        defer { provider.stop() }

        try fixture.controller.open(siteURL.appendingPathComponent("start").absoluteString)
        let opener = try XCTUnwrap(fixture.controller.currentRenderer)
        let openerID = fixture.controller.model.activeTabId
        try await fixture.wait("document.title === 'Site' && document.readyState === 'complete'", in: opener)
        _ = try await fixture.script("""
            const link = document.getElementById('signin'); link.href = providerURL; link.click(); return true;
            """, in: opener, arguments: ["providerURL": providerURL.appendingPathComponent("signin").absoluteString])
        try await waitForAsync { fixture.controller.model.activeTabId != openerID }
        let popup = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title === 'Provider' && document.readyState === 'complete'", in: popup)
        XCTAssertEqual(popup.url?.port, providerURL.port)
        XCTAssertTrue(popup.configuration.websiteDataStore === opener.configuration.websiteDataStore)
        _ = try await fixture.script("document.getElementById('approve').click(); return true;", in: popup)
        try await fixture.wait("document.body.dataset.sso === 'returned'", in: opener)
        try await waitForAsync { fixture.controller.model.activeTabId == openerID }
        XCTAssertTrue(fixture.controller.currentRenderer === opener)
        print("ATMA_SSO_FIXTURE popup=opened other_origin=true callback=received opener=restored")
    }

    func testPublicSignInLaunchWithoutAccountCredentials() async throws {
        for role in ["google", "apple"] {
            let fixture = try BrowserControllerFixture()
            defer { fixture.close() }
            _ = try await fixture.start()
            try fixture.controller.open("https://app.notion.com/login")
            let page = try XCTUnwrap(fixture.controller.currentRenderer)
            let deadline = Date().addingTimeInterval(14)
            var requested = false
            while Date() < deadline && !requested {
                let result = try? await fixture.script("""
                    const button = [...document.querySelectorAll('button,a,[role="button"]')].find(node => {
                        const label = (node.innerText || node.getAttribute('aria-label') || '').trim().toLowerCase();
                        return (label === role || label === 'continue with ' + role || label === 'sign in with ' + role)
                            && node.getClientRects().length > 0;
                    });
                    if (!button) return false;
                    button.click();
                    return true;
                    """, in: page, arguments: ["role": role])
                requested = result as? Bool == true
                if !requested { try await Task.sleep(for: .milliseconds(350)) }
            }
            let allowed = role == "google" ? ["accounts.google.com"] : ["appleid.apple.com", "account.apple.com"]
            var authPage: WKWebView?
            let authDeadline = Date().addingTimeInterval(12)
            while requested && authPage == nil && Date() < authDeadline {
                authPage = fixture.controller.renderers.values.first { allowed.contains($0.url?.host ?? "") }
                if authPage == nil { try await Task.sleep(for: .milliseconds(350)) }
            }
            var block = false
            var form = false
            if let authPage {
                for _ in 0..<7 {
                    let captured = try? await fixture.script("""
                        const message = (document.body?.innerText || '').toLowerCase();
                        return {blocked: ['disallowed_useragent','this browser or app may not be secure',
                            'access blocked','authorization error'].some(word => message.includes(word)),
                            form: Boolean(document.querySelector('input[type=email],input[type=password],input[autocomplete=username]'))
                              || [...document.querySelectorAll('iframe')].some(frame => (frame.src || '').includes('apple.com'))};
                        """, in: authPage) as? [String: Bool]
                    block = captured?["blocked"] == true
                    form = captured?["form"] == true
                    if block || form { break }
                    try await Task.sleep(for: .milliseconds(400))
                }
            }
            print("ATMA_SSO_PROVIDER provider=\(role) button=\(requested) host=\(authPage?.url?.host ?? "not-reached") form=\(form) explicitOAuthBlock=\(block)")
        }
    }

    private func waitForAsync(_ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while !ready() && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(ready())
    }
}
