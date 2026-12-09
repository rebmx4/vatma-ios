import Foundation

struct BrowserLocalization {
    static let languages: Set<String> = ["ru", "en", "es", "de", "fr", "pt-BR", "it", "zh-Hans", "ko", "ja"]

    private let bundle: Bundle?
    private static let english = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))

    init(language: String) {
        bundle = Self.languages.contains(language)
            ? Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
            : nil
    }

    func label(_ key: String) -> String {
        let translation = bundle?.localizedString(forKey: key, value: nil, table: nil)
        if let translation, translation != key { return translation }
        return Self.english?.localizedString(forKey: key, value: nil, table: nil) ?? key
    }

    static func deviceLanguage(preferred: [String] = Locale.preferredLanguages) -> String {
        for tag in preferred {
            let parts = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .split(whereSeparator: { $0 == "-" || $0 == "_" })
            guard let code = parts.first else { continue }
            if code == "zh" {
                if parts.contains("hans") || parts.dropFirst().allSatisfy({ !["hant", "tw", "hk", "mo"].contains($0) }) {
                    return "zh-Hans"
                }
            } else if code == "pt" {
                return "pt-BR"
            } else if languages.contains(String(code)) {
                return String(code)
            }
        }
        return "en"
    }
}

@MainActor
extension BrowserController {
    func applyInterfaceLanguage(_ language: String, preference: String?) {
        interfaceLanguage = language
        if let preference {
            let saved = preference == "auto" ? nil : language
            if model.preferences.interfaceLanguage != saved {
                model.preferences.interfaceLanguage = saved
                model.save()
            }
        }
        BrowserPageScripts.setVideoLanguage(language, for: renderers.values)
        pageTranslation.setTarget(language)
        updateDownloadCard()
        updateNotice?.refreshLabels(language: language)
    }
}
