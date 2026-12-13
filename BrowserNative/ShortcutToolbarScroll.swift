import UIKit
import WebKit

struct ShortcutToolbarScroll {
    private(set) var collapsed = false
    private var travel: CGFloat = 0

    mutating func track(from previous: CGFloat, to current: CGFloat, top: CGFloat, bottom: CGFloat) -> Bool {
        let next = min(bottom, max(top, current))
        let delta = next - min(bottom, max(top, previous))
        if next <= top + 3 {
            travel = 0
            if collapsed { collapsed = false; return true }
            return false
        }
        travel = collapsed ? min(0, travel + delta) : max(0, travel + delta)
        guard (collapsed ? travel <= -22 : travel >= 28) else { return false }
        collapsed.toggle()
        travel = 0
        return true
    }
}

extension BrowserController {
    func observeShortcutScroll(in page: WKWebView) -> NSKeyValueObservation {
        page.scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak self, weak page] _, change in
            guard let previous = change.oldValue?.y, let current = change.newValue?.y, current != previous else { return }
            DispatchQueue.main.async { [weak self, weak page] in
                guard let self, let page, self.currentRenderer === page,
                      self.webApp, self.panel == nil, self.addressEditingTabID == nil,
                      !self.currentPageIsLoading, !page.scrollView.isZooming,
                      page.scrollView.isDragging || page.scrollView.isDecelerating else { return }
                let scroll = page.scrollView
                let top = -scroll.adjustedContentInset.top
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                guard bottom > top else { return }
                self.trackToolbar(from: previous, to: current, top: top, bottom: bottom)
            }
        }
    }

    func trackToolbar(from previous: CGFloat, to current: CGFloat, top: CGFloat, bottom: CGFloat) {
        guard webApp else { return }
        if shortcutToolbar.track(from: previous, to: current, top: top, bottom: bottom) {
            layoutShortcutToolbar()
        }
    }

    func expandShortcutToolbar() {
        let wasCollapsed = controlsCollapsed
        shortcutToolbar = ShortcutToolbarScroll()
        if wasCollapsed { layoutShortcutToolbar() }
    }

    private func layoutShortcutToolbar() {
        view.setNeedsLayout()
        if UIAccessibility.isReduceMotionEnabled { view.layoutIfNeeded() }
        else {
            UIView.animate(withDuration: 0.24, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
        }
    }
}
