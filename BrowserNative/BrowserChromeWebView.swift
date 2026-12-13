import UIKit
import WebKit

final class BrowserChromeWebView: WKWebView {
    static let animationOverhang: CGFloat = 12
    var passthroughTop: CGFloat = 0
    let siteIsland = BrowserSiteIsland()
    private var overlayMode = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard point.y >= passthroughTop, super.point(inside: point, with: event) else { return false }
        return !overlayMode || siteIsland.contains(point, in: bounds)
    }

    func applyBackdrop(_ color: UIColor, overWebsite: Bool) {
        // The top animation overhang shares space with the website below it.
        let backdrop = overWebsite ? UIColor.clear : color
        backgroundColor = backdrop
        scrollView.backgroundColor = backdrop
        underPageBackgroundColor = overWebsite ? .clear : nil
    }

    func layout(in frame: CGRect, browsing: Bool, editing: Bool, footerHeight: CGFloat) {
        overlayMode = browsing && !editing
        let overhang = UIAccessibility.isReduceMotionEnabled ? 0 : Self.animationOverhang
        let height = min(frame.height, editing ? max(264, footerHeight) : footerHeight + overhang)
        passthroughTop = browsing && !editing ? max(0, height - footerHeight) : 0
        self.frame = browsing ? CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height) : frame
    }
}
