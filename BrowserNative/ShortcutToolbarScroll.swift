import UIKit
import WebKit

struct ShortcutToolbarScroll {
    static let distance: CGFloat = 84
    private(set) var progress: CGFloat = 0
    var collapsed: Bool { progress == 1 }

    @discardableResult
    mutating func move(to position: CGFloat) -> Bool {
        let next = min(1, max(0, position))
        guard next != progress else { return false }
        progress = next
        return true
    }

    mutating func track(from previous: CGFloat, to current: CGFloat, top: CGFloat, bottom: CGFloat) -> Bool {
        guard bottom > top else { return move(to: 0) }
        let next = min(bottom, max(top, current))
        let delta = next - min(bottom, max(top, previous))
        if next <= top { return move(to: 0) }
        // Follow actual travel in both directions. Rubber-banding at either end
        // contributes no distance, even when the toolbar changes the scroll inset.
        return move(to: (progress * Self.distance + delta) / Self.distance)
    }
}

/// One display link per active gesture, including the deceleration and snap.
/// The link owns this object only while running. The browser is never retained.
@MainActor
final class ShortcutToolbarMotion: NSObject {
    private weak var browser: BrowserController?
    private weak var page: WKWebView?
    private var link: CADisplayLink?
    private var revision = 0
    private var animation: (start: CFTimeInterval, duration: CFTimeInterval, from: CGFloat, to: CGFloat)?
    private(set) var expandingByTap = false

    init(browser: BrowserController) { self.browser = browser }

    func follow(_ page: WKWebView) {
        guard let browser else { return }
        expandingByTap = false
        animation = nil
        arm(page, browser)
    }

    func expand(_ page: WKWebView) {
        guard let browser else { return }
        expandingByTap = true
        arm(page, browser)
        settle(browser.toolbarProgress, at: CACurrentMediaTime(), to: 0)
    }

    private func arm(_ page: WKWebView, _ browser: BrowserController) {
        self.page = page
        revision = browser.toolbarRevision
        if link == nil {
            let clock = CADisplayLink(target: self, selector: #selector(step(_:)))
            clock.add(to: .main, forMode: .common)
            link = clock
        }
    }

    private func settle(_ progress: CGFloat, at time: CFTimeInterval, to target: CGFloat) {
        animation = (time, 0.12 + 0.12 * Double(abs(target - progress)), progress, target)
    }

    func stop() {
        link?.invalidate()
        link = nil
        page = nil
        animation = nil
        expandingByTap = false
    }

    @objc private func step(_ clock: CADisplayLink) {
        guard let browser, let page, browser.currentRenderer === page,
              revision == browser.toolbarRevision else { stop(); return }
        guard browser.canMoveToolbar else {
            if !browser.shortcutToolbar.collapsed { browser.shortcutToolbar = ShortcutToolbarScroll() }
            stop()
            return
        }
        let scroll = page.scrollView
        if animation == nil {
            let progress = browser.toolbarProgress
            guard progress > 0, progress < 1 else { stop(); return }
            if scroll.isDragging || scroll.isDecelerating { return }
            settle(progress, at: clock.timestamp, to: progress >= 0.5 ? 1 : 0)
        }
        guard let animation else { return }
        let t = UIAccessibility.isReduceMotionEnabled ? 1 : min(1, max(0, (clock.targetTimestamp - animation.start) / animation.duration))
        let inverse = CGFloat(1 - t)
        let value = animation.to + (animation.from - animation.to) * inverse * inverse * inverse
        if browser.shortcutToolbar.move(to: value) { browser.applyToolbarProgress() }
        revision = browser.toolbarRevision
        if t >= 1 { stop() }
    }
}

extension BrowserController {
    func observeShortcutScroll(in page: WKWebView) -> NSKeyValueObservation {
        page.scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak self, weak page] _, change in
            guard let previous = change.oldValue?.y, let current = change.newValue?.y, current != previous else { return }
            DispatchQueue.main.async { [weak self, weak page] in
                guard let self, let page, self.currentRenderer === page, self.canMoveToolbar else { return }
                let scroll = page.scrollView
                guard !scroll.isZooming, scroll.isDragging || scroll.isDecelerating else { return }
                if self.toolbarMotion.expandingByTap && !scroll.isDragging { return }
                let top = -scroll.adjustedContentInset.top
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                self.trackToolbar(from: previous, to: current, top: top, bottom: bottom)
            }
        }
    }

    func trackToolbar(from previous: CGFloat, to current: CGFloat, top: CGFloat, bottom: CGFloat) {
        guard canMoveToolbar, let page = currentRenderer else { return }
        var next = shortcutToolbar
        guard next.track(from: previous, to: current, top: top, bottom: bottom) else { return }
        shortcutToolbar = next
        applyToolbarProgress()
        toolbarMotion.follow(page)
    }

    func expandShortcutToolbar(animated: Bool = false) {
        if animated, let page = currentRenderer, toolbarProgress > 0, !UIAccessibility.isReduceMotionEnabled {
            toolbarMotion.expand(page)
            return
        }
        toolbarMotion.stop()
        let wasMoving = shortcutToolbar.progress > 0
        shortcutToolbar = ShortcutToolbarScroll()
        if wasMoving { applyToolbarProgress() }
    }

    func applyToolbarProgress() {
        // The menu and the glass must follow the same progress. Don't broadcast
        // the tab list, re-layout the player, or persist browser state per pixel.
        guard let page = currentRenderer, webApp else { return }
        layoutWebsite(page, in: browserViewport.bounds)
        if let ui, ui.url?.host == "127.0.0.1", ui.url?.port == Int(server.port) {
            ui.callAsyncJavaScript("window.atmaToolbarProgress?.(progress, revision);",
                                   arguments: ["progress": toolbarProgress, "revision": toolbarRevision],
                                   in: nil, in: .page, completionHandler: nil)
        }
        if toolbarProgress == 0 || toolbarProgress == 1 { view.setNeedsLayout() }
    }
}
