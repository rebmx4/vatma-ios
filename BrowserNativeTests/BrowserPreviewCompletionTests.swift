import XCTest
import UIKit
import WebKit
@testable import ATMA

@MainActor
private final class HeldPreviewWebView: WKWebView {
    let previewURL = URL(string: "https://example.invalid/preview")!
    typealias SnapshotReply = @MainActor @Sendable (UIImage?, (any Error)?) -> Void
    var replies: [SnapshotReply] = []
    override var url: URL? { previewURL }
    override func takeSnapshot(with configuration: WKSnapshotConfiguration?, completionHandler: @escaping @MainActor @Sendable (UIImage?, (any Error)?) -> Void) {
        replies.append(completionHandler)
    }
}

@MainActor
final class BrowserPreviewCompletionTests: XCTestCase {
    private var controller: BrowserController!
    private var window: UIWindow!
    private var page: HeldPreviewWebView!
    private var suite: String!
    private var preferences: UserDefaults!

    override func setUpWithError() throws {
        suite = "atma.tests.preview-completion." + UUID().uuidString
        preferences = UserDefaults(suiteName: suite)!
        controller = BrowserController(model: BrowserModel(defaults: preferences), server: LocalUIServer(defaults: preferences))
        window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        page = HeldPreviewWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 400), configuration: WKWebViewConfiguration())
        controller.view.addSubview(page)
        controller.model.tabs[0].url = page.previewURL.absoluteString
        controller.renderers[controller.model.activeTabId] = page
        controller.mode = "browse"
    }

    override func tearDownWithError() throws {
        page.replies.removeAll()
        controller.ui.stopLoading()
        controller.ui.configuration.userContentController.removeScriptMessageHandler(forName: "atma", contentWorld: .page)
        window.isHidden = true
        window.rootViewController = nil
        controller = nil; window = nil; page = nil
        preferences.removePersistentDomain(forName: suite)
        preferences = nil
    }

    private func waitForInitialInterface() async throws {
        // The local server saves its chosen port asynchronously. Let the original
        // fixture finish startup before timing callbacks or creating a second one.
        let deadline = Date().addingTimeInterval(60)
        while !controller.uiStartup.isReady && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(controller.uiStartup.isReady, "Initial browser did not finish starting")
    }

    func testMissingSnapshotReplyReleasesAllWaitingTransitions() async throws {
        try await waitForInitialInterface()
        let returned = expectation(description: "Optional preview must not block navigation")
        returned.expectedFulfillmentCount = 2
        var calls = 0
        for _ in 0..<2 {
            controller.captureCurrentPreview { [unowned self] in
                calls += 1
                // Observe the release itself. XCTest can resume its waiter after
                // the separate five-second snapshot expiry on a busy simulator.
                if calls == 2 {
                    XCTAssertFalse(controller.previewCaptures.isEmpty)
                    XCTAssertTrue(controller.tabPreviews.isEmpty)
                    page.replies.first?(image(.red), nil)
                    XCTAssertNotNil(controller.tabPreviews[controller.model.activeTabId], "A late reply can still supply the current document image")
                }
                returned.fulfill()
            }
        }
        XCTAssertEqual(page.replies.count, 1, "Waiting transitions must share the same capture")
        await fulfillment(of: [returned], timeout: 3)
        XCTAssertEqual(calls, 2, "A late reply must not repeat navigation")
    }

    func testExpiredReplyCannotFinishOrReplaceANewerCapture() async throws {
        let first = expectation(description: "First transition finishes")
        controller.captureCurrentPreview { first.fulfill() }
        await fulfillment(of: [first], timeout: 3)
        let id = controller.model.activeTabId
        controller.invalidatePreview(for: id)
        var newCalls = 0
        controller.captureCurrentPreview { newCalls += 1 }
        let pending = try XCTUnwrap(controller.previewCaptures[id])
        XCTAssertEqual(page.replies.count, 2)
        page.replies[0](image(.red), nil)
        XCTAssertTrue(controller.previewCaptures[id] === pending)
        XCTAssertEqual(newCalls, 0)
        XCTAssertNil(controller.tabPreviews[id])
        page.replies[1](image(.blue), nil)
        XCTAssertEqual(newCalls, 1)
        XCTAssertNil(controller.previewCaptures[id])
        XCTAssertEqual(controller.tabPreviews[id]?.url, page.previewURL)
    }

    func testPrivateDesktopPreviewsStayInMemoryAndAreHiddenOnExit() throws {
        controller.model.tabs[0].privateDesktopBrowsing = true
        let tab = controller.model.active
        controller.captureCurrentPreview {}
        XCTAssertEqual(page.replies.count, 1)
        page.replies[0](image(.red), nil)
        let preview = try XCTUnwrap(controller.tabPreviewSource(for: tab))
        var ordinary = tab
        ordinary.privateDesktopBrowsing = nil
        XCTAssertNil(controller.tabPreviewStore.preview(for: ordinary))

        controller.captureCurrentPreview {}
        XCTAssertEqual(page.replies.count, 2)
        controller.returnHome(privateDesktop: false)
        XCTAssertFalse(controller.model.active.isPrivateDesktop)
        XCTAssertNil(controller.tabPreviewSource(for: tab))
        page.replies[1](image(.blue), nil)
        controller.returnHome(privateDesktop: true)
        XCTAssertEqual(controller.tabPreviewSource(for: tab), preview)
    }

    func testIncognitoPreviewsNeverUseDiskInEitherWorkspace() throws {
        for privateDesktop in [false, true] {
            controller.model.tabs[0].privateDesktopBrowsing = privateDesktop
            controller.model.tabs[0].privateBrowsing = true
            let tab = controller.model.active
            controller.captureCurrentPreview {}
            let reply = try XCTUnwrap(page.replies.last)
            reply(image(.red), nil)
            XCTAssertNotNil(controller.tabPreviewSource(for: tab))
            var ordinary = tab
            ordinary.privateDesktopBrowsing = nil
            ordinary.privateBrowsing = nil
            XCTAssertNil(controller.tabPreviewStore.preview(for: ordinary))
            controller.invalidatePreview(for: tab.id)
            XCTAssertNil(controller.tabPreviewSource(for: tab))
            page.replies.removeAll()
        }
    }

    func testRelaunchRestoresTheOrdinaryTabAtTheSavedScrollPosition() async throws {
        try await waitForInitialInterface()
        let document = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Saved page</title><body style="min-height:5000px">Saved page</body>
        """
        let server = try BrowserRenderingFixtureServer(resources: ["/resume": Data(document.utf8)])
        defer { server.stop() }
        let url = try await server.start().appendingPathComponent("resume")
        controller.model.tabs[0].url = url.absoluteString
        var saved = BrowserResumePage(tab: controller.model.active)
        saved.verticalOffset = 760
        saved.documentOffset = 760
        controller.model.resumePage = saved
        controller.model.save()

        // The first controller is still alive in this fixture and holds its local listener.
        preferences.removeObject(forKey: "atma.ui.loopback.port")
        let restoredModel = BrowserModel(defaults: preferences)
        XCTAssertEqual(restoredModel.resumePage?.documentOffset, 760)
        let relaunched = BrowserController(model: restoredModel, server: LocalUIServer(defaults: preferences))
        window.rootViewController = relaunched
        relaunched.loadViewIfNeeded()
        defer {
            relaunched.currentRenderer?.stopLoading()
            relaunched.ui.stopLoading()
            relaunched.ui.configuration.userContentController.removeScriptMessageHandler(forName: "atma", contentWorld: .page)
            window.rootViewController = controller
        }
        XCTAssertEqual(relaunched.mode, "browse")
        XCTAssertEqual(relaunched.model.activeTabId, saved.tabID)
        let renderer = try XCTUnwrap(relaunched.currentRenderer)
        let scroll = renderer.scrollView
        var documentOffset: Double?
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if renderer.title == "Saved page", relaunched.uiStartup.isReady {
                documentOffset = try? await renderer.evaluateJavaScript("window.scrollY", in: nil, contentWorld: .defaultClient) as? Double
                if let documentOffset, abs(documentOffset - 760) < 3 {
                    XCTAssertNotEqual(relaunched.server.port, controller.server.port)
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Expected the saved page at 760 CSS px. Document y: \(String(describing: documentOffset)), native y: \(scroll.contentOffset.y), zoom: \(scroll.zoomScale), UI ready: \(relaunched.uiStartup.isReady)")
    }

    func testRelaunchKeepsTheDesktopAndExcludesPrivateDestinations() {
        controller.continuity.rememberDestination()
        XCTAssertNotNil(controller.model.resumePage)
        controller.returnHome()
        let home = BrowserModel(defaults: preferences)
        XCTAssertNil(home.resumePage)
        XCTAssertFalse(home.resumeNeutral)
        for incognito in [true, false] {
            controller.model.tabs[0].privateBrowsing = incognito
            controller.model.tabs[0].privateDesktopBrowsing = !incognito
            controller.mode = "browse"
            controller.changed()
            let restored = BrowserModel(defaults: preferences)
            XCTAssertNil(restored.resumePage)
            XCTAssertTrue(restored.resumeNeutral)
            XCTAssertFalse(restored.active.isPrivate || restored.active.isPrivateDesktop)
        }
    }

    func testBrowserChromeReservesWebsiteMenuSpaceWhileKeepingThePageBehindGlass() {
        for webApp in [false, true] {
            controller.model.tabs[0].webApp = webApp
            controller.changed()
            controller.view.layoutIfNeeded()
            let chrome = controller.ui!
            XCTAssertEqual(chrome.backgroundColor?.cgColor.alpha, 0)
            XCTAssertEqual(chrome.scrollView.backgroundColor?.cgColor.alpha, 0)
            XCTAssertEqual(chrome.underPageBackgroundColor?.cgColor.alpha, 0)
            let bottom = controller.browserViewport.bounds.height
            XCTAssertEqual(chrome.frame.maxY, bottom, accuracy: 0.5)
            if #available(iOS 26.0, *) {
                XCTAssertEqual(page.frame.maxY, bottom, accuracy: 0.5)
                XCTAssertEqual(page.obscuredContentInsets.bottom, controller.expandedFooterHeight, accuracy: 0.5)
                XCTAssertEqual(page.minimumViewportInset.bottom, webApp ? controller.compactFooterHeight : controller.expandedFooterHeight, accuracy: 0.5)
                XCTAssertEqual(page.maximumViewportInset.bottom, controller.expandedFooterHeight, accuracy: 0.5)
            }
            let original = page.frame
            let half = ShortcutToolbarScroll.distance / 2
            controller.trackToolbar(from: 0, to: half, top: 0, bottom: 512)
            XCTAssertEqual(controller.toolbarProgress, webApp ? 0.5 : 0)
            XCTAssertFalse(controller.controlsCollapsed)
            if #available(iOS 26.0, *) {
                let expected = webApp ? (controller.expandedFooterHeight + controller.compactFooterHeight) / 2 : controller.expandedFooterHeight
                XCTAssertEqual(page.obscuredContentInsets.bottom, expected, accuracy: 0.5)
                XCTAssertEqual(page.scrollView.contentInset.bottom, expected, accuracy: 0.5)
            }
            controller.trackToolbar(from: half, to: 2 * half, top: 0, bottom: 512)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(controller.controlsCollapsed, webApp)
            XCTAssertEqual(controller.shortcutToolbar.collapsed, webApp)
            if #available(iOS 26.0, *) {
                XCTAssertEqual(page.frame, original)
                let expected = webApp ? controller.compactFooterHeight : controller.expandedFooterHeight
                XCTAssertEqual(page.obscuredContentInsets.bottom, expected, accuracy: 0.5)
                XCTAssertEqual(page.scrollView.contentInset.bottom, expected, accuracy: 0.5)
            }
            controller.trackToolbar(from: 2 * half, to: 0, top: 0, bottom: 512)
            controller.view.layoutIfNeeded()
            XCTAssertFalse(controller.controlsCollapsed)
        }

        controller.returnHome()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.ui.backgroundColor?.cgColor.alpha, 1)
    }

    func testMediaVisibilityIsIndependentOfTheTemporaryAVKitViewState() {
        page.isHidden = true
        XCTAssertTrue(controller.isMediaPageVisible(page))
        controller.mode = "home"
        XCTAssertFalse(controller.isMediaPageVisible(page))
    }

    private func image(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
    }
}
