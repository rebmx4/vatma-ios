import Foundation
import WebKit
import UIKit

@MainActor
enum BrowserPageScripts {
    static let backgroundKey = "atma.media.background"
    static var backgroundEnabled: Bool { UserDefaults.standard.object(forKey: backgroundKey) as? Bool ?? true }
    private static let resources = ["site-media", "youtube-protection", "site-ad-protection", "site-video-controls", "device-identity"].compactMap { name -> (String, String)? in
        guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "BrowserUI/assets"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return (name, source)
    }
    private static let metalShineCSS: String = {
        guard let url = Bundle.main.url(forResource: "metal-shine", withExtension: "css", subdirectory: "BrowserUI/assets"),
              let css = try? String(contentsOf: url, encoding: .utf8),
              let data = try? JSONEncoder().encode(css) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }()
    private static var signatures: [ObjectIdentifier: String] = [:]
    private static var privateIdentities: [ObjectIdentifier: [String: Any]] = [:]
    private static var videoAccent = ""
    private static var videoLabel = BrowserLocalization(language: BrowserLocalization.deviceLanguage()).label("video.pictureInPicture")

    static func setVideoLanguage(_ language: String, for views: Dictionary<String, WKWebView>.Values) {
        let label = BrowserLocalization(language: language).label("video.pictureInPicture")
        guard label != videoLabel else { return }
        videoLabel = label
        for view in views { configure(view) }
    }

    static func setVideoAccent(_ accent: String, for views: Dictionary<String, WKWebView>.Values) {
        guard accent != videoAccent else { return }
        videoAccent = accent
        for view in views { configure(view) }
    }

    static func setPrivateIdentity(_ profile: [String: Any], for view: WKWebView) {
        privateIdentities[ObjectIdentifier(view)] = profile
    }

    static func configure(_ view: WKWebView, blocking: Bool = true) {
        let key = ObjectIdentifier(view)
        let identity = privateIdentities[key]
        let signature = "\(blocking):\(backgroundEnabled):\(identity?["id"] as? String ?? "actual"):\(videoAccent):\(videoLabel)"
        guard signatures[key] != signature else { return }
        signatures[key] = signature
        let controller = view.configuration.userContentController
        // This standalone renderer owns only the site adapters, never the UI RPC.
        controller.removeAllUserScripts()
        for (name, source) in resources {
            if name == "device-identity" {
                guard let identity, let data = try? JSONSerialization.data(withJSONObject: identity),
                      let json = String(data: data, encoding: .utf8) else { continue }
                controller.addUserScript(WKUserScript(source: "(\(source))(\(json));", injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: .page))
                continue
            }
            let options: String
            switch name {
            case "site-media": options = "{background:\(backgroundEnabled),screenLocked:\(!UIApplication.shared.isProtectedDataAvailable)}"
            case "youtube-protection", "site-ad-protection": options = "{enabled:\(blocking)}"
            case "site-video-controls":
                let label = (try? JSONEncoder().encode(videoLabel)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
                options = "{accent:'\(videoAccent)',shineCSS:\(metalShineCSS),label:\(label)}"
            default: options = "{}"
            }
            let allFrames = ["youtube-protection", "site-ad-protection"].contains(name)
            controller.addUserScript(WKUserScript(source: "(\(source))(\(options));", injectionTime: .atDocumentStart, forMainFrameOnly: !allFrames, in: .page))
        }
        view.callAsyncJavaScript("""
            window.__atmaYouTubeProtection?.setEnabled(blocking);
            window.__atmaMediaPage?.setBackground(background);
            window.__atmaVideoControls?.setAccent(accent);
            window.__atmaVideoControls?.setLabel?.(label);
            """, arguments: ["blocking": blocking, "background": backgroundEnabled, "accent": videoAccent, "label": videoLabel],
                                 in: nil, in: .page, completionHandler: nil)
    }

    static func forget(_ view: WKWebView) {
        let key = ObjectIdentifier(view)
        signatures.removeValue(forKey: key)
        privateIdentities.removeValue(forKey: key)
    }
}
