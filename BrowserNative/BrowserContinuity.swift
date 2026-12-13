import UIKit
import WebKit

struct BrowserResumePage: Codable {
    let tabID: String
    let url: String
    var verticalOffset: Double?
    var documentOffset: Double?

    init(tab: BrowserTab) {
        tabID = tab.id
        url = tab.url
    }

    func matches(_ tab: BrowserTab) -> Bool {
        !tab.isPrivate && !tab.isPrivateDesktop && tab.id == tabID && tab.url == url
    }

    @MainActor func offset(in scroll: UIScrollView) -> CGPoint? {
        guard let verticalOffset, verticalOffset.isFinite else { return nil }
        let top = -scroll.adjustedContentInset.top
        let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        return CGPoint(x: scroll.contentOffset.x, y: min(bottom, max(top, CGFloat(verticalOffset) + top)))
    }
}

@MainActor
final class BrowserContinuity {
    private struct Frame: Codable {
        let tabID: String?
        let url: String?
        let verticalOffset: Double?
        let screenSize: CGSize
        let rect: CGRect
        let dark: Bool
        let jpeg: Data
    }

    private unowned let browser: BrowserController
    private let frameURL = URL.cachesDirectory.appendingPathComponent("ATMAStartupFrame.json")
    private let imageView = UIImageView()
    private var visibleFrame: Frame?
    private var restoring: BrowserResumePage?
    private var navigation: WKNavigation?
    private var frameTimeout: Task<Void, Never>?
    private var captureID: UUID?
    private weak var interruptedRenderer: WKWebView?

    init(browser: BrowserController) {
        self.browser = browser
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = false
        imageView.accessibilityElementsHidden = true
        imageView.isUserInteractionEnabled = true
    }

    func restorePage() {
        guard let saved = browser.model.resumePage, saved.matches(browser.model.active),
              (try? AddressResolver.validated(saved.url)) != nil else { return }
        restoring = saved
        do { try browser.selectTab(saved.tabID) }
        catch { restoring = nil }
    }

    func rememberDestination() {
        let tab = browser.model.active
        let privateScreen = tab.isPrivate || tab.isPrivateDesktop
        if privateScreen { captureID = nil }
        browser.model.resumeNeutral = privateScreen
        if browser.mode == "browse", !privateScreen, (try? AddressResolver.validated(tab.url)) != nil {
            if browser.model.resumePage?.matches(tab) != true { browser.model.resumePage = BrowserResumePage(tab: tab) }
        } else {
            browser.model.resumePage = nil
        }
        if let restoring, browser.mode != "browse" || browser.panel != nil || privateScreen || restoring.tabID != tab.id {
            finishRestoring()
        }
        if let frame = visibleFrame, privateScreen || browser.panel != nil
            || (frame.tabID == nil && browser.mode != "home")
            || (frame.tabID != nil && (browser.mode != "browse" || frame.tabID != tab.id || frame.url != tab.url)) {
            removeFrame()
        }
    }

    func prepareFrame(in container: UIView) {
        guard !browser.model.resumeNeutral, let data = try? Data(contentsOf: frameURL),
              let frame = try? JSONDecoder().decode(Frame.self, from: data),
              frame.tabID == restoring?.tabID, frame.url == restoring?.url,
              frame.verticalOffset == restoring?.verticalOffset,
              let image = UIImage(data: frame.jpeg) else { return }
        imageView.image = image
        visibleFrame = frame
        container.insertSubview(imageView, at: 0)
        layoutFrame()
    }

    func layoutFrame() {
        guard let frame = visibleFrame else { return }
        let dark = browser.traitCollection.userInterfaceStyle == .dark
        let size = browser.view.bounds.size
        if let container = imageView.superview {
            imageView.frame = browser.view.convert(frame.rect, to: container)
        }
        imageView.isHidden = abs(frame.screenSize.width - size.width) > 1
            || abs(frame.screenSize.height - size.height) > 1 || frame.dark != dark
        if frame.tabID != nil, imageView.superview === browser.browserViewport {
            guard let page = browser.currentRenderer, page.superview === browser.browserViewport,
                  frame.tabID == browser.model.activeTabId, frame.url == browser.model.active.url else {
                removeFrame()
                return
            }
            let pageRect = page.convert(page.bounds, to: browser.view)
            imageView.isHidden = imageView.isHidden || !pageRect.insetBy(dx: -1, dy: -1).contains(frame.rect)
        }
    }

    func interfaceReady() {
        guard let frame = visibleFrame, !imageView.isHidden else {
            removeFrame()
            return
        }
        if frame.tabID == nil {
            browser.view.addSubview(imageView)
        } else {
            guard let page = browser.currentRenderer, page.superview === browser.browserViewport,
                  frame.tabID == browser.model.activeTabId, frame.url == browser.model.active.url else {
                removeFrame()
                return
            }
            // The website snapshot must stay beneath the live address bar and glass.
            browser.browserViewport.insertSubview(imageView, aboveSubview: page)
        }
        layoutFrame()
        if restoring == nil { fadeFrame(); return }
        frameTimeout?.cancel()
        frameTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.removeFrame()
        }
    }

    func removeFrame() {
        frameTimeout?.cancel()
        frameTimeout = nil
        visibleFrame = nil
        imageView.removeFromSuperview()
        imageView.image = nil
        imageView.alpha = 1
        imageView.isUserInteractionEnabled = true
    }

    private func fadeFrame() {
        guard let image = imageView.image, !UIAccessibility.isReduceMotionEnabled else { removeFrame(); return }
        imageView.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.16, animations: { self.imageView.alpha = 0 }) { [weak self] _ in
            guard let self, self.imageView.image === image else { return }
            self.removeFrame()
        }
    }

    func beganNavigation(in page: WKWebView, navigation next: WKNavigation?) {
        guard restoring != nil, page === browser.currentRenderer else { return }
        if navigation != nil { finishRestoring() }
        else { navigation = next }
    }

    func finishedNavigation(in page: WKWebView, navigation finished: WKNavigation?) {
        guard let restoring, let finished, navigation == nil || finished === navigation,
              page === browser.currentRenderer else { return }
        guard restoring.matches(browser.model.active), page.url?.absoluteString == restoring.url else {
            finishRestoring(); return
        }
        navigation = finished
        let scale = max(page.scrollView.zoomScale, 0.01)
        let offset = restoring.documentOffset ?? ((restoring.verticalOffset ?? 0) / Double(scale))
        guard offset.isFinite, offset > 0 else {
            completeRestoring(); return
        }
        let script = """
        const scroller = document.scrollingElement;
        if (!scroller) return false;
        const before = window.scrollY;
        for (let attempt = 0; attempt < 8; attempt++) {
            await new Promise(resolve => setTimeout(resolve, 50));
            if (location.href !== url || window.scrollY !== before) return false;
            const bottom = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
            if (bottom < offset && attempt < 7) continue;
            window.scrollTo({left: window.scrollX, top: Math.min(offset, bottom), behavior: 'instant'});
            return true;
        }
        return false;
        """
        page.callAsyncJavaScript(script, arguments: ["url": restoring.url, "offset": offset],
                                 in: nil, in: .defaultClient) { [weak self, weak page] result in
            guard let self, let page, self.navigation === finished, page === self.browser.currentRenderer,
                  page.url?.absoluteString == restoring.url else { return }
            let scroll = page.scrollView
            if case .failure = result, !scroll.isTracking, !scroll.isDecelerating,
               let point = restoring.offset(in: scroll) {
                scroll.setContentOffset(point, animated: false)
            }
            self.completeRestoring()
        }
    }

    func committedNavigation(in page: WKWebView) {
        if let restoring, page === browser.currentRenderer, page.url?.absoluteString != restoring.url {
            removeFrame()
        }
    }

    private func completeRestoring() {
        browser.uiStartup.logTiming("Restored site ready")
        restoring = nil
        navigation = nil
        if browser.uiStartup.isReady, visibleFrame != nil { fadeFrame() }
    }

    func failedNavigation(in page: WKWebView, navigation failed: WKNavigation?) {
        guard restoring != nil, page === browser.currentRenderer,
              (failed == nil || navigation == nil || failed === navigation) else { return }
        finishRestoring()
    }

    private func finishRestoring() {
        restoring = nil
        navigation = nil
        removeFrame()
    }

    func savePosition() {
        rememberDestination()
        if restoring == nil, browser.panel == nil, var saved = browser.model.resumePage,
           let page = browser.currentRenderer, page.url?.absoluteString == saved.url, !browser.isPageLoading(page) {
            let scroll = page.scrollView
            let top = -scroll.adjustedContentInset.top
            let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let offset = Double(min(bottom, max(top, scroll.contentOffset.y)) - top)
            if saved.verticalOffset != offset { saved.documentOffset = nil }
            saved.verticalOffset = offset
            browser.model.resumePage = saved
        }
        browser.model.save()
    }

    func captureFrame() {
        savePosition()
        guard browser.uiStartup.isReady, browser.panel == nil, browser.addressEditingTabID == nil,
              browser.presentedViewController == nil, !browser.model.resumeNeutral, restoring == nil else { return }
        let site = browser.model.resumePage
        guard site != nil || browser.mode == "home" else { return }
        guard let surface = site == nil ? browser.ui : browser.currentRenderer,
              surface.window != nil, !surface.isHidden, surface.bounds.width > 0, surface.bounds.height > 0,
              site == nil || (!browser.isPageLoading(surface) && surface.url?.absoluteString == site?.url) else { return }
        let id = UUID()
        captureID = id
        if let site { saveDocumentPosition(in: surface, for: site) }
        let size = browser.view.bounds.size
        let rect = surface.convert(surface.bounds, to: browser.view)
        let dark = browser.traitCollection.userInterfaceStyle == .dark
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(min(surface.bounds.width, 900)))
        surface.takeSnapshot(with: configuration) { [weak self, weak surface] image, _ in
            guard let self, let surface, self.captureID == id, !self.browser.model.resumeNeutral,
                  self.browser.panel == nil, self.browser.view.bounds.size == size,
                  self.browser.model.resumePage?.tabID == site?.tabID, self.browser.model.resumePage?.url == site?.url,
                  self.browser.model.resumePage?.verticalOffset == site?.verticalOffset,
                  site == nil ? self.browser.mode == "home" && surface === self.browser.ui
                    : surface === self.browser.currentRenderer && surface.url?.absoluteString == site?.url,
                  let jpeg = image?.jpegData(compressionQuality: 0.72), jpeg.count <= 1_000_000 else { return }
            let frame = Frame(tabID: site?.tabID, url: site?.url, verticalOffset: site?.verticalOffset,
                              screenSize: size, rect: rect, dark: dark, jpeg: jpeg)
            if let data = try? JSONEncoder().encode(frame) {
                try? data.write(to: self.frameURL, options: [.atomic, .completeFileProtection])
            }
        }
    }

    private func saveDocumentPosition(in surface: WKWebView, for site: BrowserResumePage) {
        surface.evaluateJavaScript("window.scrollY", in: nil, in: .defaultClient) { [weak self, weak surface] result in
            guard let self, let surface, surface === self.browser.currentRenderer, self.browser.mode == "browse",
                  var current = self.browser.model.resumePage, current.matches(self.browser.model.active),
                  current.tabID == site.tabID, current.url == site.url, current.verticalOffset == site.verticalOffset,
                  case .success(let value) = result, let pixels = value as? Double, pixels.isFinite, pixels >= 0 else { return }
            current.documentOffset = pixels
            self.browser.model.resumePage = current
            self.browser.model.save()
        }
    }

    func discardFrame(for tabIDs: Set<String>) {
        discardWebsiteFrame(matching: tabIDs.contains)
    }

    func discardWebsiteFrame(matching matches: (String) -> Bool = { _ in true }) {
        if let id = browser.model.resumePage?.tabID, matches(id) { captureID = nil }
        if let id = visibleFrame?.tabID, matches(id) { removeFrame() }
        if let data = try? Data(contentsOf: frameURL),
           let id = (try? JSONDecoder().decode(Frame.self, from: data))?.tabID, matches(id) {
            try? FileManager.default.removeItem(at: frameURL)
        }
    }

    func siteProcessEnded(_ page: WKWebView) {
        failedNavigation(in: page, navigation: nil)
        if UIApplication.shared.applicationState != .active, page === browser.currentRenderer,
           browser.model.resumePage?.matches(browser.model.active) == true {
            interruptedRenderer = page
        }
    }

    func restoreInterruptedPage() {
        guard let page = interruptedRenderer else { return }
        interruptedRenderer = nil
        guard page === browser.currentRenderer, browser.mode == "browse", browser.panel == nil,
              let saved = browser.model.resumePage, saved.matches(browser.model.active),
              let url = try? AddressResolver.validated(saved.url) else { return }
        restoring = saved
        prepareFrame(in: browser.view)
        interfaceReady()
        browser.blocker.load(URLRequest(url: url), in: page)
    }
}
