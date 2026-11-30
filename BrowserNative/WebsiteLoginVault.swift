import LocalAuthentication
import SwiftUI
import UIKit

@MainActor
final class WebsiteLoginVault: NSObject, ObservableObject {
    @Published private(set) var archive: WebsiteLoginArchive?
    @Published var showsError = false
    private weak var browser: BrowserController?
    private var context: LAContext?
    private var keychain: WebsiteLoginKeychain?
    private weak var host: UIViewController?

    init(browser: BrowserController) {
        self.browser = browser
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(background(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(resign(_:)), name: UIApplication.willResignActiveNotification, object: nil)
    }

    func open(fromCookies: Bool, reply: @escaping (Any?, String?) -> Void) {
        guard context == nil, host == nil, let browser, browser.presentedViewController == nil,
              UIApplication.shared.applicationState == .active, !browser.model.active.isPrivate,
              browser.panel == (fromCookies ? "cookies" : "settings") else {
            reply(false, nil)
            return
        }
        let tab = browser.model.active
        let initialSite = fromCookies ? nil : WebsiteLogin.siteName(tab.url)
        guard fromCookies || (browser.mode == "browse" && initialSite != nil) else {
            reply(false, nil)
            return
        }
        let session = LAContext()
        var availabilityError: NSError?
        guard session.canEvaluatePolicy(.deviceOwnerAuthentication, error: &availabilityError) else {
            reply(nil, NSLocalizedString("Set an iPhone passcode to use website passwords.", comment: ""))
            return
        }
        context = session
        Task { [weak self, weak browser] in
            guard let self else { reply(false, nil); return }
            do {
                let confirmed = try await session.evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: NSLocalizedString("Unlock website passwords in ATMA", comment: ""))
                for _ in 0..<12 where self.context === session && UIApplication.shared.applicationState == .inactive {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard confirmed, self.context === session, let browser, browser.model.activeTabId == tab.id,
                      fromCookies || browser.model.active.url == tab.url,
                      browser.panel == (fromCookies ? "cookies" : "settings"),
                      browser.presentedViewController == nil, browser.view.window != nil,
                      UIApplication.shared.applicationState == .active else {
                    if self.context === session { self.close() }
                    reply(false, nil)
                    return
                }
                session.interactionNotAllowed = true
                let store = WebsiteLoginKeychain(privateDesktop: tab.isPrivateDesktop, context: session)
                let stored = try store.read()
                var visible = stored
                visible.expire(at: Date())
                if visible != stored { try store.write(visible) }
                self.keychain = store
                self.archive = visible
                self.showsError = false
                let sheet = UIHostingController(rootView: WebsiteLoginView(vault: self, initialSite: initialSite))
                sheet.isModalInPresentation = true
                self.host = sheet
                browser.present(sheet, animated: true)
                reply(true, nil)
            } catch {
                guard self.context === session else { reply(false, nil); return }
                let opened = session.interactionNotAllowed
                self.close()
                reply(opened ? nil : false, opened ? NSLocalizedString("Could not access website passwords.", comment: "") : nil)
            }
        }
    }

    func change(_ update: (inout WebsiteLoginArchive) throws -> Void) -> Bool {
        guard var value = archive, let keychain else { return false }
        do {
            value.expire(at: Date())
            try update(&value)
            value.expire(at: Date())
            if value != archive { try keychain.write(value); archive = value }
            return true
        } catch {
            showsError = true
            return false
        }
    }

    func removeExpired() {
        guard let archive, archive.entries.contains(where: { !archive.retention.keeps($0, at: Date()) }) else { return }
        if !change({ _ in }) { close() }
    }

    func copy(_ id: UUID, password: Bool) {
        removeExpired()
        guard let login = archive?.entries.first(where: { $0.id == id }) else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": password ? login.password : login.username]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
    }

    @objc private func background(_ notification: Notification) { close() }

    @objc private func resign(_ notification: Notification) {
        if host != nil { close() }
    }

    func close() {
        if let host {
            let cover = UIView(frame: host.view.bounds)
            cover.backgroundColor = .systemBackground
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.view.addSubview(cover)
            host.view.accessibilityElementsHidden = true
            host.dismiss(animated: false)
        }
        host = nil
        context?.invalidate()
        context = nil
        keychain = nil
        archive = nil
        showsError = false
    }
}
