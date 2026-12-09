import UIKit
import WebKit

enum ExternalLinkPolicy {
    // Installation links must never reach WebKit or UIApplication.open.
    static func isAppInstallationLink(_ url: URL) -> Bool {
        url.scheme?.lowercased().hasPrefix("itms") == true
    }

    static func allowsSubframe(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "about", "blob", "data", "javascript"].contains(scheme)
    }

    // Web documents and local URLs stay within the browser's own policy.
    private static let internalSchemes: Set<String> = [
        "http", "https", "about", "blob", "data", "file", "javascript", "vbscript", "atma-ui"
    ]

    static func requiresConfirmation(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
              !isAppInstallationLink(url) else { return false }
        return !internalSchemes.contains(scheme)
    }
}

extension BrowserController {
    func offerExternalLink(_ url: URL, from page: WKWebView) {
        // A hidden/background page cannot bring another application forward.
        guard ExternalLinkPolicy.requiresConfirmation(url),
              page === currentRenderer, !page.isHidden, panel == nil,
              UIApplication.shared.applicationState == .active,
              presentedViewController == nil else { return }
        let text = BrowserLocalization(language: interfaceLanguage)
        let scheme = url.scheme ?? ""
        let origin = page.url?.host ?? text.label("externalLink.website")
        let message = String(format: text.label("externalLink.message"), origin, scheme)
        let dialog = UIAlertController(title: text.label("externalLink.title"), message: message, preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: text.label("externalLink.cancel"), style: .cancel))
        dialog.addAction(UIAlertAction(title: text.label("externalLink.open"), style: .default) { [weak self] _ in
            UIApplication.shared.open(url, options: [:]) { success in
                guard !success else { return }
                DispatchQueue.main.async {
                    self?.nativeError = text.label("externalLink.unavailable")
                    self?.publish()
                }
            }
        })
        present(dialog, animated: true)
    }
}
