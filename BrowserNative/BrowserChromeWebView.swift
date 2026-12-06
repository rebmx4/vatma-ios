import UIKit
import WebKit

final class BrowserChromeWebView: WKWebView {
    static let animationOverhang: CGFloat = 12
    var passthroughTop: CGFloat = 0

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        point.y >= passthroughTop && super.point(inside: point, with: event)
    }

    func layout(in frame: CGRect, browsing: Bool, editing: Bool, footerHeight: CGFloat) {
        let overhang = UIAccessibility.isReduceMotionEnabled ? 0 : Self.animationOverhang
        let height = min(frame.height, editing ? max(264, footerHeight) : footerHeight + overhang)
        passthroughTop = browsing && !editing ? max(0, height - footerHeight) : 0
        self.frame = browsing ? CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height) : frame
    }
}
