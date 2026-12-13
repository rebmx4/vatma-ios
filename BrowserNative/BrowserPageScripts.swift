import Foundation
import WebKit
import UIKit

@MainActor
enum BrowserPageScripts {
    static let backgroundKey = "atma.media.background"
    static var backgroundEnabled: Bool { UserDefaults.standard.object(forKey: backgroundKey) as? Bool ?? true }
    static let fullscreenPiPGuardKey = "atma.media.youtube.fullscreenPiPGuard"
    static var fullscreenPiPGuard: Bool {
        UserDefaults.standard.object(forKey: fullscreenPiPGuardKey) as? Bool ?? true
    }

    static func setFullscreenPiPGuard(_ enabled: Bool, for views: Dictionary<String, WKWebView>.Values) {
        UserDefaults.standard.set(enabled, forKey: fullscreenPiPGuardKey)
        for view in views { configure(view) }
    }

    // A back/forward cache restore may reuse a document from before the switch changed.
    static func refreshFullscreenPiPGuard(in view: WKWebView) {
        guard let host = view.url?.host?.lowercased(),
              ["m.youtube.com", "www.youtube.com", "youtube.com", "music.youtube.com"].contains(host) else { return }
        view.callAsyncJavaScript("window.__atmaMediaPage?.setFullscreenPiPGuard?.(enabled);",
                                 arguments: ["enabled": fullscreenPiPGuard], in: nil, in: .page, completionHandler: nil)
    }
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
    // A renderer may disappear without an explicit forget(), and its address can be reused.
    private final class PageState {
        var signature: String?
        var identity: [String: Any]?
    }
    private static let pages = NSMapTable<WKWebView, PageState>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    private static func state(for view: WKWebView) -> PageState {
        if let page = pages.object(forKey: view) { return page }
        let page = PageState()
        pages.setObject(page, forKey: view)
        return page
    }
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
        state(for: view).identity = profile
    }

    static func configure(_ view: WKWebView, blocking: Bool = true) {
        let page = state(for: view)
        let identity = page.identity
        let signature = "\(blocking):\(backgroundEnabled):\(fullscreenPiPGuard):\(identity?["id"] as? String ?? "actual"):\(videoAccent):\(videoLabel)"
        let controller = view.configuration.userContentController
        guard page.signature != signature || controller.userScripts.isEmpty else { return }
        // This standalone renderer owns only the site adapters, never the UI RPC.
        controller.removeAllUserScripts()
        install(in: controller, identity: identity, blocking: blocking, background: backgroundEnabled, comparison: false)
        page.signature = signature
        view.callAsyncJavaScript("""
            window.__atmaMediaPage?.setFullscreenPiPGuard?.(guardEnabled);
            window.__atmaYouTubeProtection?.setEnabled(blocking);
            window.__atmaMediaPage?.setBackground(background);
            window.__atmaVideoControls?.setAccent(accent);
            window.__atmaVideoControls?.setLabel?.(label);
            """, arguments: ["blocking": blocking, "background": backgroundEnabled, "guardEnabled": fullscreenPiPGuard,
                              "accent": videoAccent, "label": videoLabel],
                                 in: nil, in: .page, completionHandler: nil)
    }

    static func installComparison(in controller: WKUserContentController, mode: BrowserPiPComparisonMode) {
        guard mode.hasPlayer else { return }
        install(in: controller, identity: nil, blocking: mode.hasBlocker,
                background: mode == .background, comparison: true)
    }

    private static func install(in controller: WKUserContentController, identity: [String: Any]?,
                                blocking: Bool, background: Bool, comparison: Bool) {
        for (name, source) in resources {
            let protection = name == "youtube-protection" || name == "site-ad-protection"
            if comparison && protection && !blocking { continue }
            if name == "device-identity" {
                guard let identity, let data = try? JSONSerialization.data(withJSONObject: identity),
                      let json = String(data: data, encoding: .utf8) else { continue }
                controller.addUserScript(WKUserScript(source: "(\(source))(\(json));", injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: .page))
                continue
            }
            let options: String
            switch name {
            case "site-media":
                let pip = comparison ? "diagnosePiP:true,fullscreenPiPGuard:false" : "fullscreenPiPGuard:\(fullscreenPiPGuard)"
                options = "{background:\(background),screenLocked:\(!UIApplication.shared.isProtectedDataAvailable),\(pip)}"
            case "youtube-protection", "site-ad-protection": options = "{enabled:\(blocking)}"
            case "site-video-controls":
                let label = (try? JSONEncoder().encode(videoLabel)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
                options = "{accent:'\(videoAccent)',shineCSS:\(metalShineCSS),label:\(label)}"
            default: options = "{}"
            }
            controller.addUserScript(WKUserScript(source: "(\(source))(\(options));", injectionTime: .atDocumentStart, forMainFrameOnly: !protection, in: .page))
        }
    }

    static func forget(_ view: WKWebView) {
        pages.removeObject(forKey: view)
    }
}
