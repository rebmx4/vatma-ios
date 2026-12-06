import UIKit
import WebKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var updateNotice: BrowserAppUpdateNotice?

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        GoogleAccount.handleCallback(url)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = BrowserController()
        self.window = window
        window.makeKeyAndVisible()
        updateNotice = BrowserAppUpdateNotice(window: window)
        return true
    }
}

@MainActor
final class BrowserController: UIViewController {
    let model: BrowserModel
    let server = LocalUIServer()
    lazy var uiStartup = BrowserUIStartup(browser: self)
    lazy var pageRecovery = BrowserPageRecovery(browser: self)
    let blocker = SiteBlocker()
    let downloads = DownloadService()
    let downloadCard = DownloadCard(material: .systemThickMaterial)
    let documentDownload = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    let documentDownloadButton = BrowserPressButton(type: .system)
    let documentClose = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    let documentCloseButton = BrowserPressButton(type: .system)
    var activeDownloadDocument: UIDocumentInteractionController?
    var downloadLanguage = Locale.preferredLanguages.first?.components(separatedBy: "-").first ?? "en"
    private var downloadCardBottom: NSLayoutConstraint!
    lazy var pageTranslation = BrowserPageTranslation(browser: self)
    lazy var media: BrowserMediaController = {
        let controller = BrowserMediaController()
        controller.isActive = { [weak self] in self?.currentRenderer === $0 }
        controller.didChange = { [weak self] in self?.publish() }
        return controller
    }()
    let browserViewport = UIView()
    private var keyboardBottomConstraint: NSLayoutConstraint!
    private var windowBottomConstraint: NSLayoutConstraint!
    var ui: BrowserChromeWebView!
    var renderers: [String: WKWebView] = [:]
    var historyObservations: [String: [NSKeyValueObservation]] = [:]
    var windowOpeners: [String: String] = [:]
    var mode = "home"
    var panel: String?
    var nativeError: String?
    var addressEditingTabID: String?
    var tabPreviews: [String: TabPreview] = [:]
    let tabPreviewStore = TabPreviewStore()
    var previewCaptures: [String: TabPreviewCapture] = [:]
    var tabPreviewVersion = 0
    var tabPreviewDocuments: [String: Int] = [:]
    private var lastLayoutDiagnostic = ""
    private var stateSequence = 0
    var lastUIAction = "none"
    var nativeTheme = "auto"
    var currentNavigations: [ObjectIdentifier: WKNavigation] = [:]
    var inlinePDFURLs: [ObjectIdentifier: URL] = [:]
    var inlineTextURLs: [ObjectIdentifier: URL] = [:]
    var downloadTransitions: [ObjectIdentifier: DownloadNavigationTransition] = [:]
    static let footerHeight: CGFloat = 128
    var webApp: Bool { mode == "browse" && model.active.webApp == true }
    var shortcutToolbar = ShortcutToolbarScroll()
    var controlsCollapsed: Bool { webApp && panel == nil && addressEditingTabID == nil && shortcutToolbar.collapsed && !currentPageIsLoading }
    var currentFooterHeight: CGFloat {
        if isPrivateStart { return 64 + view.safeAreaInsets.bottom }
        if webApp { return (controlsCollapsed ? 40 : 52) + max(6, view.safeAreaInsets.bottom) }
        return Self.footerHeight
    }

    init(model: BrowserModel? = nil) {
        self.model = model ?? BrowserModel()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        model = BrowserModel()
        super.init(coder: coder)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { nativeStatusBarStyle }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        browserViewport.translatesAutoresizingMaskIntoConstraints = false
        browserViewport.clipsToBounds = true
        view.addSubview(browserViewport)
        pageRecovery.observeTaps(in: browserViewport)
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        let safe = view.safeAreaLayoutGuide
        keyboardBottomConstraint = browserViewport.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        windowBottomConstraint = browserViewport.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            browserViewport.topAnchor.constraint(equalTo: safe.topAnchor),
            browserViewport.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            browserViewport.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            windowBottomConstraint
        ])
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardPresentationChanged(_:)), name: name, object: nil)
        }
        installBrowserUI()
        configureDocumentControls(in: browserViewport)
        downloadCard.translatesAutoresizingMaskIntoConstraints = false
        browserViewport.addSubview(downloadCard)
        downloadCardBottom = downloadCard.bottomAnchor.constraint(equalTo: browserViewport.bottomAnchor, constant: -12)
        let idealWidth = downloadCard.widthAnchor.constraint(equalToConstant: 370)
        idealWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([downloadCardBottom, idealWidth,
            downloadCard.centerXAnchor.constraint(equalTo: browserViewport.centerXAnchor),
            downloadCard.widthAnchor.constraint(lessThanOrEqualTo: browserViewport.widthAnchor, constant: -24)])
        blocker.didChange = { [weak self] in self?.publish() }
        downloads.didChange = { [weak self] in
            guard let self else { return }
            self.updateDownloadCard()
            self.publish()
        }
        uiStartup.start()
        if LocalUIServer.diagnosticsEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.reportPageDiagnostics("15 seconds") }
        }
    }

    @objc private func keyboardPresentationChanged(_ notification: Notification) {
        guard view.window != nil, notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
        let visible = notification.name == UIResponder.keyboardWillShowNotification
        if LocalUIServer.diagnosticsEnabled { LocalUIServer.diagnostic("Keyboard presentation: visible=\(visible)") }
        guard keyboardBottomConstraint.isActive != visible else { return }
        view.layoutIfNeeded()
        // The keyboard guide can retain an accessory-height inset after dismissal.
        // Track the guide only while the system keyboard is presented.
        if visible {
            windowBottomConstraint.isActive = false
            keyboardBottomConstraint.isActive = true
        } else {
            keyboardBottomConstraint.isActive = false
            windowBottomConstraint.isActive = true
        }
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        UIView.animate(withDuration: duration, delay: 0, options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded()
        }
    }

    func reportPageDiagnostics(_ stage: String, webView: WKWebView? = nil) {
        guard LocalUIServer.diagnosticsEnabled, let page = webView ?? ui else { return }
        if isPrivateRenderer(page) { return }
        LocalUIServer.diagnostic("\(stage): loading=\(page.isLoading), host=\(page.url?.host ?? "nil"), port=\(page.url?.port ?? 0)")
        page.evaluateJavaScript("JSON.stringify({ready:document.readyState,title:document.title,bodyChildren:document.body?.children.length||0,home:!!document.getElementById('go-home'),mode:document.body?.dataset.mode,heading:document.querySelector('h1')?.textContent?.slice(0,100),errors:window.__atmaStartupErrors||[]})") { result, error in
            if let error {
                let failure = error as NSError
                LocalUIServer.diagnostic("DOM evaluation: \(failure.domain) \(failure.code)")
            } else { LocalUIServer.diagnostic("DOM: \(result as? String ?? "nil")") }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = browserViewport.bounds
        let browsing = mode == "browse" && panel == nil
        ui.layout(in: frame, browsing: browsing, editing: addressEditingTabID == model.activeTabId, footerHeight: currentFooterHeight)
        for (id, renderer) in renderers {
            renderer.isHidden = !browsing || id != model.activeTabId
            media.setPageVisible(renderer, visible: !renderer.isHidden || (panel == "media" && id == model.activeTabId))
            renderer.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width,
                                    height: max(0, frame.height - currentFooterHeight))
        }
        let cardOffset = browsing ? currentFooterHeight + 6 : max(12, view.safeAreaInsets.bottom + 8)
        if downloadCardBottom.constant != -cardOffset { downloadCardBottom.constant = -cardOffset }
        layoutDocumentControls(in: frame)
        browserViewport.bringSubviewToFront(downloadCard)
        updateDownloadCard()
        if LocalUIServer.diagnosticsEnabled {
            let geometry = "mode=\(mode), root=\(view.bounds), viewport=\(browserViewport.frame), ui=\(ui.frame), keyboard=\(view.keyboardLayoutGuide.layoutFrame), safe=\(view.safeAreaInsets), footer=\(currentFooterHeight)"
            if geometry != lastLayoutDiagnostic { lastLayoutDiagnostic = geometry; LocalUIServer.diagnostic("Layout: " + geometry) }
        }
        publish()
    }

    var currentRenderer: WKWebView? { renderers[model.activeTabId] }

    func renderer(for tab: BrowserTab, configuration: WKWebViewConfiguration? = nil) -> WKWebView {
        if let renderer = renderers[tab.id] { return renderer }
        // Keep WebKit's supplied window configuration, including its opener relationship.
        let config = configuration ?? WKWebViewConfiguration()
        config.websiteDataStore = model.store(for: tab)
        // A popup must not share script handlers or mutable script lists with its opener.
        config.userContentController = WKUserContentController()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        // The page adapter gates intent without preventing WebKit metadata preload.
        config.mediaTypesRequiringUserActionForPlayback = []
        let privateProfile = tab.isPrivate && tab.profileId != BrowserModel.actualProfile
            ? model.profile(tab.profileId) : nil
        if let mobile = privateProfile?["mobile"] as? Bool {
            config.defaultWebpagePreferences.preferredContentMode = mobile ? .mobile : .desktop
        } else { config.defaultWebpagePreferences.preferredContentMode = .recommended }
        // Website content receives only a bounded media-state handler, never UI RPC.
        let renderer = WKWebView(frame: .zero, configuration: config)
        renderer.accessibilityIdentifier = "atma.site." + tab.id
        renderer.navigationDelegate = self
        renderer.uiDelegate = self
        renderer.allowsBackForwardNavigationGestures = true
        renderer.scrollView.contentInsetAdjustmentBehavior = .never
        if let userAgent = privateProfile?["userAgent"] as? String {
            renderer.customUserAgent = userAgent
        }
        if let privateProfile { BrowserPageScripts.setPrivateIdentity(privateProfile, for: renderer) }
        media.register(renderer, tabID: tab.id)
        blocker.apply(to: renderer)
        renderers[tab.id] = renderer
        observeHistory(renderer, tabID: tab.id)
        browserViewport.insertSubview(renderer, belowSubview: ui)
        return renderer
    }

    func open(_ input: String, webApp: Bool? = nil) throws {
        let url = try AddressResolver.resolve(input, engine: model.preferences.searchEngine)
        if mode == "home", !model.active.url.isEmpty || currentRenderer != nil {
            newTab(privateBrowsing: model.active.isPrivate)
        }
        try open(URLRequest(url: url), webApp: webApp)
    }

    func open(_ request: URLRequest, webApp: Bool? = nil, shortcutId: String? = nil) throws {
        guard let url = request.url else { throw BrowserFailure.invalid("Missing navigation URL.") }
        _ = try AddressResolver.validated(url.absoluteString)
        if let webApp {
            model.tabs[model.activeIndex].webApp = webApp
        }
        shortcutToolbar = ShortcutToolbarScroll()
        // End the native WebKit input session before shrinking its view into chrome.
        view.endEditing(true)
        addressEditingTabID = nil
        if model.active.initialURL == nil {
            model.tabs[model.activeIndex].initialURL = startPageURL(for: model.active)?.absoluteString ?? url.absoluteString
        }
        if AddressResolver.isSearchResults(url) { model.tabs[model.activeIndex].searchStartURL = url.absoluteString }
        model.tabs[model.activeIndex].url = url.absoluteString
        model.tabs[model.activeIndex].error = nil
        if let shortcutId {
            model.tabs[model.activeIndex].shortcutId = shortcutId
            model.tabs[model.activeIndex].shortcutStartURL = url.absoluteString
        }
        mode = "browse"; panel = nil; nativeError = nil
        let renderer = renderer(for: model.active)
        blocker.load(request, in: renderer)
        changed()
    }

    func startPageURL(for tab: BrowserTab) -> URL? {
        for saved in [tab.searchStartURL, tab.shortcutStartURL, tab.initialURL].compactMap({ $0 }) {
            if let url = try? AddressResolver.validated(saved) { return url }
        }
        if let list = renderers[tab.id]?.backForwardList {
            for item in list.backList {
                if let url = try? AddressResolver.validated(item.url.absoluteString) { return url }
            }
        }
        return try? AddressResolver.validated(tab.url)
    }

    func openShortcut(_ input: String, shortcutId: String) throws {
        guard shortcutId.utf8.count <= 256 else { throw BrowserFailure.invalid("Invalid shortcut ID.") }
        let url = try AddressResolver.resolve(input, engine: model.preferences.searchEngine)
        let scope = shortcutId.hasPrefix("private:")
        guard scope == model.active.isPrivateDesktop else {
            throw BrowserFailure.invalid("Shortcut belongs to a different desktop.")
        }
        if let index = model.tabs.firstIndex(where: { !$0.isPrivate && $0.isPrivateDesktop == scope && $0.shortcutId == shortcutId }) {
            let tab = model.tabs[index]
            if tab.shortcutStartURL == url.absoluteString {
                try selectTab(tab.id)
                return
            }
            // An edited shortcut starts a new page; keep the old tab as a normal tab.
            model.tabs[index].privateDesktopBrowsing = tab.isPrivateDesktop
            model.tabs[index].initialURL = tab.shortcutStartURL ?? tab.initialURL
            model.tabs[index].shortcutId = nil
            model.tabs[index].shortcutStartURL = nil
        }
        if model.active.isPrivate || !model.active.url.isEmpty || model.active.shortcutId != nil || currentRenderer != nil { newTab() }
        try open(URLRequest(url: url), webApp: true, shortcutId: shortcutId)
    }

    func selectTab(_ id: String, keepOverview: Bool = false) throws {
        guard model.workspaceTabs.contains(where: { $0.id == id }) else { throw BrowserFailure.invalid("Unknown tab.") }
        shortcutToolbar = ShortcutToolbarScroll()
        model.activeTabId = id
        if !keepOverview { panel = nil }
        let tab = model.active
        mode = tab.url.isEmpty ? "home" : "browse"
        if !tab.url.isEmpty, renderers[id] == nil {
            // about:blank is an internal site-window document, not an address-bar input.
            let url: URL?
            if tab.url == "about:blank" { url = URL(string: tab.url) }
            else { url = try? AddressResolver.validated(tab.url) }
            if let url { blocker.load(URLRequest(url: url), in: renderer(for: tab)) }
        }
        changed()
    }

    func removeRenderer(for id: String, closingTab: Bool = true) {
        if closingTab { downloads.tabClosed(id) }
        historyObservations.removeValue(forKey: id)?.forEach { $0.invalidate() }
        invalidatePreview(for: id)
        if let renderer = renderers.removeValue(forKey: id) {
            pageTranslation.invalidate(renderer)
            blocker.forget(renderer)
            media.unregister(renderer)
            renderer.stopLoading()
            cleanupNavigation(for: renderer)
            renderer.removeFromSuperview()
        }
    }

    func changed() {
        if isViewLoaded { refreshNativeBackdrop() }
        model.save()
        view.setNeedsLayout()
        publish()
        pageTranslation.reconcile()
    }

    func state() -> [String: Any] {
        stateSequence += 1
        let tab = model.active
        let startURL = startPageURL(for: tab)
        let frame = browserViewport.bounds
        return ["sequence": stateSequence, "id": "ios", "deviceName": UIDevice.current.model, "profileId": tab.profileId,
                "mode": mode, "panel": panel as Any? ?? NSNull(), "url": tab.url, "title": tab.title,
                "siteName": tab.siteName, "iconUrl": tab.iconUrl,
                "width": frame.width, "height": frame.height, "footerHeight": currentFooterHeight,
                "safeAreaBottom": windowBottomConstraint?.isActive == true ? view.safeAreaInsets.bottom : 0,
                "webApp": webApp, "controlsCollapsed": controlsCollapsed, "privateBrowsing": tab.isPrivate,
                "privateDesktop": tab.isPrivateDesktop,
                "canGoBack": mode == "browse" && currentRenderer?.canGoBack == true,
                "canGoForward": mode == "browse" && currentRenderer?.canGoForward == true,
                "canGoToTabStart": mode == "browse" && startURL != nil,
                "atTabStart": startURL.map { isAtPage($0, in: tab) } ?? false,
                "canDownloadPDF": mode == "browse" && currentRenderer.flatMap(pdfDownloadURL(for:)) != nil,
                "loading": currentPageIsLoading, "error": nativeError as Any? ?? tab.error as Any? ?? NSNull(),
                "loadProgress": pageLoadProgress,
                "translationStatus": pageTranslation.status, "translationOffered": pageTranslation.offered,
                "capabilities": ["incognito": true, "cookies": true, "downloads": true, "tabs": true,
                                 "persistentProfiles": false, "contentBlocking": blocker.available, "media": true,
                                 "pageTranslation": BrowserPageTranslation.available,
                                 "fullFingerprintEmulation": false, "localeEmulation": false,
                                 "timezoneEmulation": false, "sync": false, "push": false,
                                 "messageBadges": true,
                                 "translation": false, "googleAccount": false, "probe": false],
                "searchEngine": model.preferences.searchEngine, "locale": Locale.autoupdatingCurrent.identifier.replacingOccurrences(of: "_", with: "-"),
                "preferredLanguages": Locale.preferredLanguages,
                "timezone": TimeZone.autoupdatingCurrent.identifier, "profiles": model.profiles,
                "tabs": tabOverviewState(), "tabPreviewVersion": tabPreviewVersion,
                "activeTabId": model.activeTabId, "media": media.state, "downloadsVersion": downloads.completionVersion,
                "downloadTasks": panel == "files" ? downloads.rows : [], "downloadLabels": downloadLabels]
    }

    func publish() {
        guard ui != nil, ui.url?.host == "127.0.0.1", ui.url?.port == Int(server.port) else { return }
        refreshDocumentControls()
        let snapshot = state()
        if LocalUIServer.diagnosticsEnabled {
            ui.accessibilityValue = "seq=\(stateSequence); mode=\(mode); panel=\(panel ?? "none"); action=\(lastUIAction)"
        }
        ui.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('atma-native-state', {detail: state}));",
                              arguments: ["state": snapshot], in: nil, in: .page, completionHandler: nil)
    }

    func update(_ webView: WKWebView, error: String? = nil, loading: Bool? = nil) {
        guard let entry = renderers.first(where: { $0.value === webView }),
              let index = model.tabs.firstIndex(where: { $0.id == entry.key }) else { return }
        if let url = webView.url, ["http", "https"].contains(url.scheme ?? "") || url.absoluteString == "about:blank" {
            let tab = model.tabs[index]
            if tab.initialURL == nil, url.absoluteString != "about:blank" {
                model.tabs[index].initialURL = startPageURL(for: tab)?.absoluteString ?? url.absoluteString
            }
            if model.tabs[index].url != url.absoluteString { model.tabs[index].iconUrl = "" }
            model.tabs[index].url = url.absoluteString
            model.tabs[index].siteName = url.host ?? ""
        }
        model.tabs[index].title = webView.title ?? ""
        model.tabs[index].loading = loading ?? isPageLoading(webView)
        model.tabs[index].error = error
        model.save(); publish()
    }
}
