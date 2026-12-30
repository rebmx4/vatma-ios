import XCTest
import WebKit
@testable import ATMA

@MainActor
final class BrowserLocalizationTests: XCTestCase {
    func testDownloadActionsAcrossLanguagesAndThemes() throws {
        let card = DownloadCard(material: .systemThickMaterial)
        func buttons(in view: UIView) -> [UIButton] {
            if let button = view as? UIButton { return [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        for theme in [UIUserInterfaceStyle.light, .dark] {
            card.overrideUserInterfaceStyle = theme
            for language in BrowserPageTranslation.interfaceLanguages {
                let labels = try XCTUnwrap(DownloadCard.translations[language])
                let open = try XCTUnwrap(labels["show"]), list = try XCTUnwrap(labels["downloads"])
                card.show(key: "\(theme.rawValue)/\(language)", title: "Report.pdf", detail: "",
                          progress: nil, primary: open, secondary: "×", listLabel: list,
                          listAction: {}, action: {}, secondaryAction: {})
                let controls = buttons(in: card)
                let queue = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "download-list" })
                XCTAssertFalse(queue.isHidden)
                XCTAssertNotNil(queue.configuration?.image)
                XCTAssertTrue(queue.configuration?.title?.isEmpty ?? true)
                XCTAssertEqual(queue.accessibilityLabel, list)
                XCTAssertTrue(controls.contains { !$0.isHidden && $0.configuration?.title == open })
            }
        }
    }

    func testNativeLabelsMatchTheSelectedInterfaceLanguage() throws {
        let keys = ["appUpdate.action", "appUpdate.version", "appUpdate.dismiss", "externalLink.title",
                    "externalLink.message", "externalLink.website", "externalLink.cancel", "externalLink.open",
                    "externalLink.unavailable", "pageRecovery.title", "pageRecovery.message", "pageRecovery.wait",
                    "pageRecovery.restore", "startup.hint", "startup.loading", "startup.reopening", "startup.tryAgain",
                    "startup.unavailable", "startup.copyReport", "startup.copied", "startup.reportUnavailable",
                    "video.pictureInPicture", "messages.new"]
        for language in BrowserLocalization.languages {
            let localization = BrowserLocalization(language: language)
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let strings = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let expected = strings.localizedString(forKey: key, value: "", table: nil)
                XCTAssertNotEqual(expected, key, "\(language): \(key)")
                XCTAssertFalse(expected.isEmpty, "\(language): \(key)")
                XCTAssertEqual(localization.label(key), expected)
            }
            let message = String(format: localization.label("externalLink.message"), "example.com", "mailto")
            XCTAssertTrue(message.contains("example.com") && message.contains("mailto"), language)
        }
        XCTAssertEqual(BrowserLocalization(language: "en").label("appUpdate.action"), "Update ATMA")
        XCTAssertEqual(BrowserLocalization(language: "ru").label("appUpdate.action"), "Обновить ATMA")
        XCTAssertEqual(BrowserLocalization.deviceLanguage(preferred: ["zh-Hant", "zh-HK", "pt-PT"]), "pt-BR")
        XCTAssertEqual(BrowserLocalization.deviceLanguage(preferred: ["zh-Hans-HK", "en-US"]), "zh-Hans")
        XCTAssertEqual(BrowserLocalization.deviceLanguage(preferred: ["fi-FI"]), "en")
    }

    func testInterfaceLanguagesCanBeSelectedAndPersist() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let ui = try XCTUnwrap(fixture.controller.ui)
        _ = try await fixture.rpc("panel", body: ["panel": "settings"])
        try await fixture.wait("!!document.getElementById('interface-language')", in: ui)

        let layout = try await fixture.script("""
            const cards = Array.from(document.querySelectorAll('#sheet-content > .setting-card'));
            return cards.map(card => Array.from(card.children, row =>
                row.id || row.querySelector('select')?.id).join(',')).join('|');
            """, in: ui, arguments: [:]) as? String
        XCTAssertEqual(layout, "settings-new-tab,open-appearance,search-engine,open-atma-account,settings-edit|" +
            "open-incognito,open-private-desktop|open-history,open-downloads,open-notifications,open-cookies-settings|" +
            "open-support,interface-language,open-about,open-privacy")

        let languages = [
            ("en", "Home"), ("es", "Inicio"), ("de", "Startseite"), ("fr", "Accueil"), ("pt-BR", "Início"),
            ("it", "Home"), ("zh-Hans", "首页"), ("ko", "홈"), ("ru", "Рабочий стол"), ("ja", "ホーム"),
        ]
        for (locale, home) in languages {
            let selected = try await fixture.script("""
                const select = document.getElementById('interface-language');
                select.value = locale;
                select.dispatchEvent(new Event('change', {bubbles:true}));
                await Promise.resolve();
                return document.documentElement.lang === locale &&
                    document.getElementById('go-home').getAttribute('aria-label') === home &&
                    localStorage.getItem('atma-interface-language') === locale;
                """, in: ui, arguments: ["locale": locale, "home": home]) as? Bool
            XCTAssertEqual(selected, true, "ATMA should switch and save \(locale)")
            for _ in 0..<50 where fixture.controller.interfaceLanguage != locale {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(fixture.controller.interfaceLanguage, locale)
            XCTAssertEqual(fixture.controller.model.preferences.interfaceLanguage, locale)
        }

        ui.reload()
        try await fixture.wait("!!document.body.dataset.mode && document.documentElement.lang === 'ja'", in: ui)
    }
}
