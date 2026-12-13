import UIKit
import WebKit

/// One material behind the two rows. All hit testing stays in BrowserChromeWebView.
@MainActor
final class BrowserSiteIsland {
    private var material: UIVisualEffectView?
    private var boundsInChrome = CGRect.zero
    private var viewport = CGSize.zero
    private var collapsed = false
    private var webApp = false
    private var theme: String?

    func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard !boundsInChrome.isEmpty, matches(bounds.size) else { return true }
        let dy = min(0, (boundsInChrome.height - 44) / 2)
        return boundsInChrome.insetBy(dx: 0, dy: dy).contains(point)
    }

    private func matches(_ size: CGSize) -> Bool {
        abs(viewport.width - size.width) <= 1 && abs(viewport.height - size.height) <= 1
    }

    func remove() {
        boundsInChrome = .zero
        material?.removeFromSuperview()
        material = nil
    }

    func install(_ body: [String: Any], in browser: BrowserController) -> Any {
        guard body["visible"] as? Bool == true,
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
        let nextCollapsed = body["collapsed"] as? Bool == true
        let nextWebApp = body["webApp"] as? Bool == true
        let animate = material != nil && collapsed != nextCollapsed && !UIAccessibility.isReduceMotionEnabled
        guard browser.mode == "browse", browser.panel == nil, browser.addressEditingTabID == nil,
              nextWebApp == browser.webApp, nextCollapsed == browser.controlsCollapsed,
              abs(viewWidth - browser.ui.bounds.width) <= 1, abs(viewHeight - browser.ui.bounds.height) <= 1 else {
            return "deferred"
        }
        viewport = CGSize(width: viewWidth, height: viewHeight)
        boundsInChrome = CGRect(x: x, y: y, width: width, height: height)
        collapsed = nextCollapsed
        webApp = nextWebApp
        guard #available(iOS 26.0, *), !webApp || collapsed, body["opaque"] as? Bool != true,
              !UIAccessibility.isReduceTransparencyEnabled else {
            material?.removeFromSuperview()
            material = nil
            return false
        }
        let plate = material ?? UIVisualEffectView(effect: nil)
        plate.isUserInteractionEnabled = false
        plate.accessibilityElementsHidden = true
        if material == nil || theme != browser.nativeTheme {
            let glass = UIGlassEffect(style: .regular)
            if browser.nativeTheme == "glass" { glass.tintColor = UIColor.white.withAlphaComponent(0.12) }
            plate.effect = glass
            theme = browser.nativeTheme
        }
        material = plate
        if plate.superview == nil { browser.browserViewport.insertSubview(plate, belowSubview: browser.ui) }
        let update = {
            plate.cornerConfiguration = .uniformCorners(radius: .fixed(min(height / 2, max(0, radius))))
            self.layout(in: browser)
        }
        if animate {
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: update)
        } else {
            update()
        }
        return true
    }

    func layout(in browser: BrowserController) {
        guard let material, let ui = browser.ui else { return }
        let active = browser.mode == "browse" && browser.panel == nil && browser.webApp == webApp &&
            browser.addressEditingTabID != browser.model.activeTabId &&
            matches(ui.bounds.size)
        material.isHidden = !active
        if active {
            let layers = browser.browserViewport.subviews
            if let page = browser.currentRenderer, let site = layers.firstIndex(of: page),
               let plate = layers.firstIndex(of: material), site > plate {
                browser.browserViewport.insertSubview(material, belowSubview: ui)
            }
            material.frame = ui.convert(boundsInChrome, to: browser.browserViewport)
        }
    }
}
