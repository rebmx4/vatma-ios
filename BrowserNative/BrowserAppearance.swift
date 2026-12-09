import UIKit

enum BrowserAppearancePolicy {
    static let alternateIDs = (1...10).map { String(format: "a1-%02d", $0) }
    static let themes = ["auto", "light", "dark"]

    static func color(_ value: Any?) -> UIColor? {
        guard let hex = value as? String, hex.first == "#", hex.utf8.count == 7,
              let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func assetName(for icon: String) throws -> String? {
        if icon == "default" { return nil }
        guard let index = alternateIDs.firstIndex(of: icon) else {
            throw BrowserFailure.invalid("Unknown application icon.")
        }
        return String(format: "AppIconA1%02d", index + 1)
    }
}

extension BrowserController {
    func applyLaunchAppearance() {
        let saved = model.preferences.launchTheme
        let theme = saved.flatMap { BrowserAppearancePolicy.themes.contains($0) ? $0 : nil } ?? "auto"
        setNativeTheme(theme)
        BrowserPageScripts.setVideoLanguage(interfaceLanguage, for: renderers.values)
    }

    private func setNativeTheme(_ theme: String) {
        nativeTheme = theme
        overrideUserInterfaceStyle = theme == "dark" ? .dark : theme == "light" ? .light : .unspecified
    }

    var nativeStatusBarStyle: UIStatusBarStyle {
        switch nativeTheme {
        case "dark": return .lightContent
        case "light": return .darkContent
        default: return .default
        }
    }

    func applyNativeAppearance(_ body: [String: Any]) throws -> [String: String] {
        guard let theme = body["theme"] as? String, BrowserAppearancePolicy.themes.contains(theme) else {
            throw BrowserFailure.invalid("Theme must be auto, light or dark.")
        }
        setNativeTheme(theme)
        if model.preferences.launchTheme != theme {
            model.preferences.launchTheme = theme
            model.save()
        }
        if let hex = body["accent"] as? String,
           let accent = BrowserAppearancePolicy.color(hex),
           let text = BrowserAppearancePolicy.color(body["accentText"]) {
            downloadCard.applyAccent(accent, text: text)
            BrowserPageScripts.setVideoAccent(hex, for: renderers.values)
        }
        refreshNativeBackdrop()
        return ["theme": theme]
    }

    func refreshNativeBackdrop() {
        let tabOverview = panel == "tabs"
        let desktop = mode == "home" && !isPrivateStart
        let background = UIColor { traits in
            if traits.userInterfaceStyle == .dark { return .black }
            if tabOverview { return UIColor(white: 202.0 / 255.0, alpha: 1) }
            if desktop { return UIColor(red: 238.0 / 255.0, green: 242.0 / 255.0, blue: 246.0 / 255.0, alpha: 1) }
            return UIColor(white: 244.0 / 255.0, alpha: 1)
        }
        view.backgroundColor = background
        ui?.applyBackdrop(background, overWebsite: mode == "browse" && panel == nil)
        view.window?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
        view.window?.backgroundColor = background
        setNeedsStatusBarAppearanceUpdate()
    }

    func setApplicationIcon(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) throws {
        guard let icon = body["icon"] as? String else { throw BrowserFailure.invalid("Missing application icon.") }
        let assetName = try BrowserAppearancePolicy.assetName(for: icon)
        let application = UIApplication.shared
        guard application.supportsAlternateIcons else {
            throw BrowserFailure.invalid("This device does not support alternate application icons.")
        }
        application.setAlternateIconName(assetName) { error in
            DispatchQueue.main.async {
                if let error { reply(nil, error.localizedDescription) }
                else { reply(["icon": icon], nil) }
            }
        }
    }
}
