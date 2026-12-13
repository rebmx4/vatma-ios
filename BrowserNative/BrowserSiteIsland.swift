import UIKit
import WebKit

/// One material behind the two rows. All hit testing stays in BrowserChromeWebView.
@MainActor
final class BrowserSiteIsland {
    private var material: UIVisualEffectView?
    private var boundsInChrome = CGRect.zero
    private var viewport = CGSize.zero

    func remove() {
        boundsInChrome = .zero
        material?.removeFromSuperview()
        material = nil
    }

    func install(_ body: [String: Any], in browser: BrowserController) -> Any {
        guard #available(iOS 26.0, *), body["visible"] as? Bool == true,
              let x = body["x"] as? Double, let y = body["y"] as? Double,
              let width = body["width"] as? Double, let height = body["height"] as? Double,
              let viewWidth = body["viewportWidth"] as? Double, let viewHeight = body["viewportHeight"] as? Double,
              let radius = body["radius"] as? Double,
              [x, y, width, height, viewWidth, viewHeight, radius].allSatisfy({ $0.isFinite }),
              x >= -1, y >= -1, width > 0, height > 0, height <= Double(BrowserController.footerHeight) + 1,
              x + width <= viewWidth + 1, y + height <= viewHeight + 1 else {
            remove()
            return false
        }
        viewport = CGSize(width: viewWidth, height: viewHeight)
        boundsInChrome = CGRect(x: x, y: y, width: width, height: height)
        let glass = UIGlassEffect(style: .regular)
        if browser.nativeTheme == "glass" { glass.tintColor = UIColor.white.withAlphaComponent(0.12) }
        let plate = material ?? UIVisualEffectView(effect: nil)
        plate.isUserInteractionEnabled = false
        plate.accessibilityElementsHidden = true
        plate.effect = glass
        plate.cornerConfiguration = .uniformCorners(radius: .fixed(min(height / 2, max(0, radius))))
        material = plate
        browser.browserViewport.insertSubview(plate, belowSubview: browser.ui)
        layout(in: browser)
        // Chrome and the page resize in separate processes during keyboard and rotation transitions.
        if plate.isHidden {
            remove()
            return "deferred"
        }
        return true
    }

    func layout(in browser: BrowserController) {
        guard let material, let ui = browser.ui else { return }
        let active = browser.mode == "browse" && browser.panel == nil && !browser.webApp &&
            browser.addressEditingTabID != browser.model.activeTabId &&
            abs(viewport.width - ui.bounds.width) <= 1 && abs(viewport.height - ui.bounds.height) <= 1
        material.isHidden = !active
        if active {
            material.frame = ui.convert(boundsInChrome, to: browser.browserViewport)
        }
    }
}
