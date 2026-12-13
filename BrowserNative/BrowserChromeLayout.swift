import UIKit
import WebKit

extension BrowserController {
    func isMediaPageVisible(_ page: WKWebView) -> Bool {
        // AVKit may temporarily hide the view while presenting the player.
        page === currentRenderer && ((mode == "browse" && panel == nil) || panel == "media")
    }

    var controlsCollapsed: Bool {
        mode == "browse" && panel == nil && addressEditingTabID == nil &&
            shortcutToolbar.collapsed && !currentPageIsLoading
    }

    var expandedFooterHeight: CGFloat {
        if isPrivateStart { return 64 + view.safeAreaInsets.bottom }
        return webApp ? 52 + max(6, chromeBottomInset) : Self.footerHeight
    }

    var compactFooterHeight: CGFloat { 40 + max(6, chromeBottomInset / 3) }
    var currentFooterHeight: CGFloat { controlsCollapsed ? compactFooterHeight : expandedFooterHeight }

    /// Keep the scrollable surface behind the chrome. The unobscured viewport,
    /// rather than the frame of the player or its WKWebView, follows the bar.
    func layoutWebsite(_ page: WKWebView, in bounds: CGRect) {
        guard bounds.height > 0, bounds.width > 0 else { return }
        let maximum = min(expandedFooterHeight, max(0, bounds.height - 1))
        let minimum = min(compactFooterHeight, maximum)
        let bottom = controlsCollapsed ? minimum : maximum
        var frame = bounds
        var scrollMargin = bottom
        if #available(iOS 26.0, *) {
            let large = UIEdgeInsets(top: 0, left: 0, bottom: maximum, right: 0)
            let small = UIEdgeInsets(top: 0, left: 0, bottom: minimum, right: 0)
            if page.frame != frame { page.frame = frame }
            if minimum < maximum && (page.minimumViewportInset != small || page.maximumViewportInset != large) {
                page.setMinimumViewportInset(small, maximumViewportInset: large)
            }
            let inset = controlsCollapsed ? small : large
            if page.obscuredContentInsets != inset { page.obscuredContentInsets = inset }
        } else {
            // Older WebKit cannot move fixed app navigation above a floating toolbar.
            if webApp {
                frame.size.height -= bottom
                scrollMargin = 0
                browserViewport.backgroundColor = page.themeColor ?? page.underPageBackgroundColor
            }
            if page.frame != frame { page.frame = frame }
        }
        let scroll = page.scrollView
        if scroll.contentInset.bottom != scrollMargin { scroll.contentInset.bottom = scrollMargin }
        if scroll.verticalScrollIndicatorInsets.bottom != scrollMargin {
            scroll.verticalScrollIndicatorInsets.bottom = scrollMargin
        }
    }
}
