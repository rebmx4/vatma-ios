import Foundation
import CryptoKit

enum BrowserFailure: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

enum AddressResolver {
    static let defaultEngine = "google"
    static let engines = ["google", "yandex", "bing", "duckduckgo"]
    private static let searchTargets: [String: (host: String, path: String, key: String, aliases: [String])] = [
        "google": ("www.google.com", "/search", "q", ["google.com", "www.google.ru", "google.ru"]),
        "yandex": ("yandex.ru", "/search/", "text", ["www.yandex.ru", "ya.ru", "www.ya.ru"]),
        "bing": ("www.bing.com", "/search", "q", ["bing.com"]),
        "duckduckgo": ("duckduckgo.com", "/", "q", ["www.duckduckgo.com"]),
    ]

    static func resolve(_ input: String, engine: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitHTTP = trimmed.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
        let text = explicitHTTP ? normalizedCopiedAddress(trimmed) : trimmed
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw BrowserFailure.invalid("Enter an address or search query.")
        }
        if explicitHTTP {
            guard let separator = text.range(of: "://") else {
                throw BrowserFailure.invalid("Invalid HTTP(S) address or embedded credentials.")
            }
            let authority = text[separator.upperBound...].prefix { !"/?#".contains($0) }
            guard !authority.isEmpty, !authority.contains(where: { $0.isWhitespace || $0 == "\\" }) else {
                throw BrowserFailure.invalid("Invalid HTTP(S) address or embedded credentials.")
            }
            return try validated(text)
        }
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains(".") {
            let scheme = String(text[..<colon]).lowercased()
            guard scheme == "https" || scheme == "http" else {
                throw BrowserFailure.invalid("Only HTTP and HTTPS addresses are supported.")
            }
            return try validated(text)
        }
        if !text.contains(where: { $0.isWhitespace }), text.contains(".") || text.hasPrefix("localhost") {
            return try validated("https://" + text)
        }
        let search = searchTargets[engine] ?? searchTargets[defaultEngine]!
        var components = URLComponents()
        components.scheme = "https"
        components.host = search.host
        components.path = search.path
        components.queryItems = [URLQueryItem(name: search.key, value: text)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw BrowserFailure.invalid("Invalid search query.") }
        return url
    }

    private static func normalizedCopiedAddress(_ input: String) -> String {
        let normalized = input.replacingOccurrences(of: "^(https?://)[ \\r\\n]+", with: "$1", options: [.regularExpression, .caseInsensitive])
        let fragment = normalized.firstIndex(of: "#") ?? normalized.endIndex
        guard let query = normalized.firstIndex(of: "?"), query < fragment else { return normalized }
        let start = normalized.index(after: query)
        let parameters = String(normalized[start..<fragment])
            .replacingOccurrences(of: "^[ \\r\\n]+(?=[^\\s&#=]+=)", with: "", options: .regularExpression)
        return String(normalized[..<start]) + parameters + String(normalized[fragment...])
    }

    static func isSearchResults(_ url: URL) -> Bool {
        searchQuery(url) != nil
    }

    static func searchQuery(_ url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let provider = searchTargets.values.first(where: { search in
            (host == search.host || search.aliases.contains(host))
                && path == search.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }) else { return nil }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        return parts.queryItems?.first { $0.name == provider.key && !($0.value ?? "").isEmpty }?.value
    }

    static func validated(_ text: String) throws -> URL {
        guard let components = URLComponents(string: text),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else {
            throw BrowserFailure.invalid("Invalid HTTP(S) address or embedded credentials.")
        }
        return url
    }
}

enum CookieIdentity {
    static func id(profile: String, cookie: HTTPCookie) -> String {
        id(profile: profile, domain: cookie.domain, path: cookie.path, name: cookie.name)
    }

    static func id(profile: String, domain: String, path: String, name: String) -> String {
        let input = [profile, domain, path, name].map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func select(_ cookies: [HTTPCookie], profile: String, ids: Set<String>) -> [HTTPCookie] {
        cookies.filter { ids.contains(id(profile: profile, cookie: $0)) }
    }
}

enum UIResourcePath {
    static func relative(_ target: String) -> String? {
        let raw = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard raw.hasPrefix("/"), !raw.hasPrefix("//"), !raw.contains("%"),
              !raw.contains("\\"), !raw.contains("\0") else { return nil }
        let parts = raw.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(".."), !parts.contains(".") else { return nil }
        return raw == "/" ? "index.html" : String(raw.dropFirst())
    }
}
