import UIKit

enum BrowserAppUpdate {
    private static let appID = 6826668990
    static let storeURL = URL(string: "https://apps.apple.com/app/id\(appID)")!

    private struct Lookup: Decodable {
        struct App: Decodable {
            let trackId: Int
            let bundleId: String
            let version: String
            let minimumOsVersion: String
        }
        let results: [App]
    }

    static func availableVersion(in data: Data, installed: String, system: String) -> String? {
        guard let installed = versionParts(installed), let system = versionParts(system),
              let lookup = try? JSONDecoder().decode(Lookup.self, from: data) else { return nil }
        return lookup.results.first { app in
            guard app.trackId == appID, app.bundleId == "ru.atma.browser",
                  let version = versionParts(app.version), let minimum = versionParts(app.minimumOsVersion) else { return false }
            return installed.lexicographicallyPrecedes(version) && !system.lexicographicallyPrecedes(minimum)
        }?.version
    }

    private static func versionParts(_ version: String) -> [Int]? {
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { part in
            part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
        }
        guard (1...3).contains(pieces.count), pieces.count == numbers.count else { return nil }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    @MainActor
    static func check(session: URLSession) async -> String? {
        guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let region = Locale.autoupdatingCurrent.region?.identifier.lowercased() ?? ""
        let country = region.utf8.count == 2 && region.utf8.allSatisfy { (97...122).contains($0) } ? region : "us"
        var lookup = URLComponents(string: "https://itunes.apple.com/lookup")!
        lookup.queryItems = [URLQueryItem(name: "id", value: String(appID)), URLQueryItem(name: "country", value: country)]
        guard let url = lookup.url else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return availableVersion(in: data, installed: installed, system: UIDevice.current.systemVersion)
    }
}

private final class BrowserUpdateBlurView: UIVisualEffectView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

@MainActor
final class BrowserAppUpdateNotice: NSObject {
    private weak var window: UIWindow?
    private var banner: UIVisualEffectView?
    private var labels: (version: String, update: UIButton, close: UIButton)?
    private var checkTask: Task<Void, Never>?
    private var needsCheck = true
    private let session = URLSession(configuration: .ephemeral)

    init(window: UIWindow) {
        self.window = window
        super.init()
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(activate(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(enterBackground(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        if UIApplication.shared.applicationState == .active { activate(nil) }
    }

    @objc private func activate(_ notification: Notification?) {
        guard needsCheck else { return }
        needsCheck = false
        checkTask = Task { [weak self, session] in
            guard let version = await BrowserAppUpdate.check(session: session), !Task.isCancelled else { return }
            self?.show(version)
        }
    }

    @objc private func enterBackground(_ notification: Notification) {
        needsCheck = true
        checkTask?.cancel()
        checkTask = nil
        banner?.removeFromSuperview()
        banner = nil
        labels = nil
    }

    private func show(_ version: String) {
        guard let window, banner == nil else { return }
        let card: UIVisualEffectView
        if #available(iOS 26.0, *) {
            card = UIVisualEffectView(effect: UIGlassEffect(style: .clear))
        } else {
            card = BrowserUpdateBlurView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            card.clipsToBounds = true
            card.layer.borderWidth = 0.5
            card.layer.borderColor = UIColor.white.withAlphaComponent(0.48).cgColor
        }
        card.translatesAutoresizingMaskIntoConstraints = false

        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "arrow.down.circle")
        configuration.imagePadding = 10
        configuration.titleAlignment = .leading
        configuration.baseForegroundColor = .label
        let update = BrowserPressButton(type: .system)
        update.configuration = configuration
        update.addAction(UIAction { _ in
            UIApplication.shared.open(BrowserAppUpdate.storeURL)
        }, for: .touchUpInside)
        update.contentHorizontalAlignment = .leading
        update.accessibilityIdentifier = "atma.app-update.action"

        let close = BrowserPressButton(type: .system)
        close.tintColor = .secondaryLabel
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.dismiss() }, for: .touchUpInside)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismiss))
        swipe.direction = .up
        card.addGestureRecognizer(swipe)

        let row = UIStackView(arrangedSubviews: [update, close])
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        window.addSubview(card)
        banner = card
        labels = (version, update, close)
        let browser = window.rootViewController as? BrowserController
        refreshLabels(language: browser?.interfaceLanguage ?? BrowserLocalization.deviceLanguage())
        let safe = window.safeAreaLayoutGuide
        let availableWidth = card.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -24)
        availableWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            card.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 480), availableWidth,
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -3),
            update.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
        ])
        window.layoutIfNeeded()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        card.transform = CGAffineTransform(translationX: 0, y: -card.frame.maxY)
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            card.transform = .identity
        }
    }

    func refreshLabels(language: String) {
        guard let labels, var configuration = labels.update.configuration else { return }
        let text = BrowserLocalization(language: language)
        configuration.title = text.label("appUpdate.action")
        configuration.subtitle = String(format: text.label("appUpdate.version"), labels.version)
        labels.update.configuration = configuration
        labels.close.accessibilityLabel = text.label("appUpdate.dismiss")
    }

    @objc private func dismiss() {
        guard let card = banner else { return }
        banner = nil
        labels = nil
        card.isUserInteractionEnabled = false
        if UIAccessibility.isReduceMotionEnabled { card.removeFromSuperview(); return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            card.transform = CGAffineTransform(translationX: 0, y: -card.frame.maxY)
        } completion: { _ in
            card.removeFromSuperview()
        }
    }
}
