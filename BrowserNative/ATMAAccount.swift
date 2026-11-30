import AuthenticationServices
import GoogleSignIn
import GoogleSignInSwift
import Security
import SwiftUI

@MainActor
extension BrowserController {
    func openATMAAccount(language: String) -> Bool {
        guard panel == "settings", !model.active.isPrivateDesktop, !model.active.isPrivate,
              presentedViewController == nil, view.window != nil,
              UIApplication.shared.applicationState == .active else { return false }
        let host = UIHostingController(rootView: ATMAAccountView(language: language, presenter: self))
        host.overrideUserInterfaceStyle = view.traitCollection.userInterfaceStyle
        host.sheetPresentationController?.prefersGrabberVisible = true
        present(host, animated: true)
        return true
    }
}

@MainActor
private struct ATMAAccountView: View {
    let language: String
    let presenter: UIViewController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var appleAccount: String?
    @State private var googleConnected = false
    @State private var busy = true
    @State private var showsError = false

    private var strings: Bundle {
        Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }

    private func label(_ key: String) -> String {
        strings.localizedString(forKey: key, value: key, table: "ATMAAccount")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(label("ATMA account is optional. Browser data stays separate."))
                    if let appleAccount {
                        connected("Apple", id: "atma-account-apple-connected") {
                            do {
                                try AppleAccountKeychain.remove()
                                if self.appleAccount == appleAccount { self.appleAccount = nil }
                            } catch {
                                showsError = true
                            }
                        }
                    } else {
                        SignInWithAppleButton(.signIn, onRequest: { _ in
                            busy = true
                        }, onCompletion: finishAppleSignIn)
                        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                        .frame(height: 48)
                        .accessibilityIdentifier("atma-account-apple")
                    }
                    if googleConnected {
                        connected("Google", id: "atma-account-google-connected") {
                            GIDSignIn.sharedInstance.signOut()
                            googleConnected = false
                        }
                    } else if GoogleAccount.isConfigured {
                        GoogleSignInButton(scheme: colorScheme == .dark ? .dark : .light, style: .wide) {
                            Task { await signInWithGoogle() }
                        }
                        .frame(minHeight: 48)
                        .accessibilityIdentifier("atma-account-google")
                    }
                }
                .disabled(busy)
                if busy { ProgressView() }
            }
            .navigationTitle(label("ATMA account"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(label("Close")) { dismiss() }
                        .accessibilityIdentifier("atma-account-close")
                }
            }
            .alert(label("Could not complete sign-in"), isPresented: $showsError) {
                Button(label("OK"), role: .cancel) {}
            }
            .task { await restore() }
            .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
                Task { await refreshAppleAccount() }
            }
        }
    }

    private func connected(_ provider: String, id: String, signOut: @escaping () -> Void) -> some View {
        HStack {
            Label(provider, systemImage: "checkmark.circle")
                .accessibilityIdentifier(id)
            Spacer()
            Button(label("Sign out"), role: .destructive, action: signOut)
                .buttonStyle(.borderless)
        }
    }

    private func restore() async {
        defer { busy = false }
        await refreshAppleAccount()
        let google = GIDSignIn.sharedInstance
        guard GoogleAccount.isConfigured, google.hasPreviousSignIn() else { return }
        do {
            _ = try await google.restorePreviousSignIn()
            googleConnected = true
        } catch {
            showsError = true
        }
    }

    private func refreshAppleAccount() async {
        do {
            guard let user = try AppleAccountKeychain.read() else { appleAccount = nil; return }
            let state = try await ASAuthorizationAppleIDProvider().credentialState(forUserID: user)
            if state == .authorized {
                appleAccount = user
            } else {
                try AppleAccountKeychain.remove()
                appleAccount = nil
            }
        } catch {
            showsError = true
        }
    }

    private func finishAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        defer { busy = false }
        do {
            guard let credential = try result.get().credential as? ASAuthorizationAppleIDCredential,
                  !credential.user.isEmpty else { throw AccountError.invalidCredential }
            try AppleAccountKeychain.write(credential.user)
            appleAccount = credential.user
        } catch let error as ASAuthorizationError where error.code == .canceled {
            return
        } catch {
            showsError = true
        }
    }

    private func signInWithGoogle() async {
        guard !busy, GoogleAccount.isConfigured,
              let sheet = presenter.presentedViewController, sheet.view.window != nil else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await GIDSignIn.sharedInstance.signIn(withPresenting: sheet)
            googleConnected = true
        } catch {
            let nsError = error as NSError
            // The SDK defines kGIDSignInErrorCodeCanceled as -5.
            let canceled = nsError.domain == kGIDSignInErrorDomain && nsError.code == -5
            if !canceled {
                showsError = true
            }
        }
    }
}

enum GoogleAccount {
    static func handleCallback(_ url: URL) -> Bool {
        isConfigured && GIDSignIn.sharedInstance.handle(url)
    }

    static var isConfigured: Bool {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
              id.hasSuffix(".apps.googleusercontent.com"),
              let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] else {
            return false
        }
        let callback = id.split(separator: ".").reversed().joined(separator: ".")
        return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(callback) == true }
    }
}

private enum AccountError: Error {
    case invalidCredential, keychain(OSStatus)
}

private enum AppleAccountKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ru.atma.browser.account",
        kSecAttrAccount as String: "apple"
    ]

    static func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
        guard let data = result as? Data, let user = String(data: data, encoding: .utf8), !user.isEmpty else {
            throw AccountError.invalidCredential
        }
        return user
    }

    static func write(_ user: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(user.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AccountError.keychain(updated) }
        var item = query.merging(attributes) { _, value in value }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.keychain(status) }
    }
}
