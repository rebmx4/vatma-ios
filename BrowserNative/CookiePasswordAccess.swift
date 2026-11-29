import LocalAuthentication
import UIKit

@MainActor
final class CookiePasswordAccess {
    private var context: LAContext?

    func invalidate() {
        context?.invalidate()
        context = nil
    }

    func authenticate(reason: String, reply: @escaping (Any?, String?) -> Void) {
        guard context == nil else { reply("cancelled", nil); return }
        let attempt = LAContext()
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        guard attempt.canEvaluatePolicy(policy, error: nil), attempt.biometryType == .faceID else {
            reply("unavailable", nil)
            return
        }
        attempt.localizedFallbackTitle = ""
        attempt.touchIDAuthenticationAllowableReuseDuration = 0
        context = attempt
        attempt.evaluatePolicy(policy, localizedReason: reason) { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self, self.context === attempt else { reply("cancelled", nil); return }
                self.invalidate()
                reply(granted ? "unlocked" : "cancelled", nil)
            }
        }
    }
}

extension BrowserController {
    @objc func lockCookiePasswords(_ notification: Notification) {
        cookiePasswordAccess.invalidate()
        if panel == "cookies" {
            ui.evaluateJavaScript("window.dispatchEvent(new Event('atma-lock-cookie-passwords'))", completionHandler: nil)
        }
    }
}
