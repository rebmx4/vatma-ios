import Foundation
import LocalAuthentication
import Security

enum VaultBiometrics {
    private static let legacyService = "ru.atma.browser.private-desktop"
    private static let service = "ru.atma.browser.private-desktop.device-owner"

    static func status() -> [String: Any] {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let kind: String
        switch context.biometryType {
        case .faceID: kind = "faceID"
        case .touchID: kind = "touchID"
        default: kind = "none"
        }
        let available = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return ["available": available, "kind": kind]
    }

    private static func account(_ body: [String: Any]) throws -> String {
        guard let value = body["vaultId"] as? String, UUID(uuidString: value) != nil else {
            throw BrowserFailure.invalid("Invalid private desktop identifier.")
        }
        return value
    }

    private static func query(_ vaultId: String, service: String, context: LAContext) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: vaultId,
         kSecUseAuthenticationContext as String: context]
    }

    private static func store(_ data: Data, vaultId: String, context: LAContext) -> OSStatus {
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .userPresence, nil) else { return errSecParam }
        var item = query(vaultId, service: service, context: context)
        item[kSecAttrAccessControl as String] = control
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil)
    }

    private static func read(_ vaultId: String, service: String, context: LAContext) -> (OSStatus, Data?) {
        var request = query(vaultId, service: service, context: context)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        return (status, result as? Data)
    }

    @MainActor private static func authenticate(_ policy: LAPolicy, reason: String, text: BrowserLocalization) async throws -> LAContext {
        let context = LAContext()
        guard context.canEvaluatePolicy(policy, error: nil),
              try await context.evaluatePolicy(policy, localizedReason: reason) else {
            throw BrowserFailure.invalid(text.label("Device authentication is unavailable."))
        }
        context.interactionNotAllowed = true
        return context
    }

    @MainActor static func enroll(_ body: [String: Any], language: String, reply: @escaping (Any?, String?) -> Void) throws {
        let vaultId = try account(body)
        guard let encoded = body["secret"] as? String,
              let secret = Data(base64Encoded: encoded), secret.count == 32 else {
            throw BrowserFailure.invalid("Invalid private desktop key.")
        }
        let text = BrowserLocalization(language: language)
        Task {
            do {
                let context = try await authenticate(.deviceOwnerAuthentication,
                    reason: text.label("Protect your private desktop in ATMA"), text: text)
                defer { context.invalidate() }
                guard store(secret, vaultId: vaultId, context: context) == errSecSuccess else {
                    throw BrowserFailure.invalid(text.label("Could not protect the private desktop key."))
                }
                reply(["enrolled": true], nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    @MainActor static func unlock(_ body: [String: Any], language: String, reply: @escaping (Any?, String?) -> Void) throws {
        let vaultId = try account(body)
        let text = BrowserLocalization(language: language)
        Task {
            do {
                let reason = text.label("Unlock your private desktop in ATMA")
                let context = try await authenticate(.deviceOwnerAuthentication, reason: reason, text: text)
                defer { context.invalidate() }
                let (status, current) = read(vaultId, service: service, context: context)
                let data: Data
                if status == errSecItemNotFound {
                    let legacy = try await authenticate(.deviceOwnerAuthenticationWithBiometrics, reason: reason, text: text)
                    defer { legacy.invalidate() }
                    guard let previous = read(vaultId, service: legacyService, context: legacy).1,
                          previous.count == 32 else {
                        throw BrowserFailure.invalid(text.label("Could not unlock the private desktop key."))
                    }
                    _ = store(previous, vaultId: vaultId, context: context)
                    data = previous
                } else {
                    guard status == errSecSuccess, let current, current.count == 32 else {
                        throw BrowserFailure.invalid(text.label("Could not unlock the private desktop key."))
                    }
                    data = current
                }
                reply(["secret": data.base64EncodedString()], nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }
}
