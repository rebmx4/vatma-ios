import UIKit

final class BrowserPressButton: UIButton {
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue, !UIAccessibility.isReduceMotionEnabled else { return }
            let scale = min(1.43, 1 + 31 / max(1, bounds.width))
            let target = isHighlighted ? CGAffineTransform(scaleX: scale, y: scale) : .identity
            UIView.animate(withDuration: isHighlighted ? 0.085 : 0.195, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                self.transform = target
            }
        }
    }
}
