import Foundation
import LocalAuthentication
import Security

struct WebsiteLogin: Codable, Identifiable, Equatable {
    var id = UUID()
    let site: String
    let username: String
    var password: String
    let firstSaved: Date
    var updated: Date

    static func siteName(_ value: String) -> String? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 2048,
              let url = URLComponents(string: input.contains("://") ? input : "https://" + input),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, let host = url.url?.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}

enum WebsiteLoginRetention: Int, Codable, CaseIterable {
    case forever = 0
    case threeDays = 3
    case fiveDays = 5
    case fourteenDays = 14

    func keeps(_ login: WebsiteLogin, at date: Date) -> Bool {
        self == .forever || date.timeIntervalSince(login.updated) < TimeInterval(rawValue * 86_400)
    }
}

struct WebsiteLoginArchive: Codable, Equatable {
    var savingEnabled = false
    var retention = WebsiteLoginRetention.forever
    var entries: [WebsiteLogin] = []

    mutating func expire(at date: Date) {
        entries.removeAll { !retention.keeps($0, at: date) }
    }

    mutating func save(site: String, username: String, password: String, now: Date) throws {
        guard savingEnabled, let host = WebsiteLogin.siteName(site), !username.isEmpty, !password.isEmpty,
              username.utf8.count <= 1024, password.utf8.count <= 4096 else { throw WebsiteLoginError.invalid }
        if let index = entries.firstIndex(where: { $0.site == host && $0.username == username }) {
            entries[index].password = password
            entries[index].updated = now
        } else {
            entries.append(WebsiteLogin(site: host, username: username, password: password, firstSaved: now, updated: now))
        }
    }
}

enum WebsiteLoginError: Error { case unavailable, invalid }

@MainActor
struct WebsiteLoginKeychain {
    let privateDesktop: Bool
    let context: LAContext

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "ru.atma.browser.website-logins",
         kSecAttrAccount as String: privateDesktop ? "private-desktop" : "desktop",
         kSecAttrSynchronizable as String: false,
         kSecUseAuthenticationContext as String: context]
    }

    func read() throws -> WebsiteLoginArchive {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return WebsiteLoginArchive() }
        guard status == errSecSuccess, let bytes = item as? Data else { throw WebsiteLoginError.unavailable }
        return try JSONDecoder().decode(WebsiteLoginArchive.self, from: bytes)
    }

    func write(_ archive: WebsiteLoginArchive) throws {
        let data = try JSONEncoder().encode(archive)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            guard let protection = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil
            ) else { throw WebsiteLoginError.unavailable }
            var item = query
            item[kSecAttrAccessControl as String] = protection
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WebsiteLoginError.unavailable }
    }
}
