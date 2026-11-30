import Foundation
import Security

struct GagarkaLeoReceiver: Codable, Sendable {
    let host: String
    let token: String

    init?(pairing: String) {
        let parts = pairing.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "leo", parts[1] == "v1",
              parts[3].utf8.count == 43,
              parts[3].utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
              }) else { return nil }
        let address = parts[2].split(separator: ".", omittingEmptySubsequences: false)
        let bytes = address.compactMap(UInt8.init)
        guard address.count == 4, bytes.count == 4, bytes[0] == 100, (64...127).contains(bytes[1]),
              bytes.map({ String($0) }).joined(separator: ".") == parts[2] else { return nil }
        host = String(parts[2])
        token = String(parts[3])
    }

    private static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ru.atma.gaga.leo-notes",
         kSecAttrAccount as String: "tailscale-receiver"]
    }

    static func stored() -> Self? {
        var query = key
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let data = value as? Data,
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return Self(pairing: "leo:v1:\(decoded.host):\(decoded.token)")
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        var item = Self.key
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let inserted = SecItemAdd(item as CFDictionary, nil)
        if inserted == errSecDuplicateItem {
            let attributes = [kSecValueData as String: data]
            guard SecItemUpdate(Self.key as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
                throw GagarkaLeoDeliveryError.storage
            }
        } else if inserted != errSecSuccess {
            throw GagarkaLeoDeliveryError.storage
        }
    }

    func request() throws -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host
        parts.port = 18765
        parts.path = "/v1/transcripts"
        guard let endpoint = parts.url else { throw GagarkaLeoDeliveryError.receiver }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
}

enum GagarkaLeoDeliveryError: Error { case storage, receiver, rejected }

private final class GagarkaLeoNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor GagarkaLeoNotesDelivery {
    static let shared = GagarkaLeoNotesDelivery()

    private struct Note: Codable {
        let id: UUID
        let createdAt: Date
        let text: String
    }

    private let http: URLSession
    private let encoder: JSONEncoder
    private var uploading = false
    private var receiver = GagarkaLeoReceiver.stored()

    init() {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        http = URLSession(configuration: settings, delegate: GagarkaLeoNoRedirect(), delegateQueue: nil)
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
    }

    private func queue() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        var path = support.appendingPathComponent("LeoNotesOutbox", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try path.setResourceValues(attributes)
        return path
    }

    func configure(_ receiver: GagarkaLeoReceiver) async throws {
        let (_, response) = try await http.data(for: receiver.request())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GagarkaLeoDeliveryError.rejected }
        try receiver.save()
        self.receiver = receiver
    }

    func enqueue(text: String, at time: Date) throws {
        let note = Note(id: UUID(), createdAt: time, text: text)
        let file = try queue().appendingPathComponent(note.id.uuidString).appendingPathExtension("json")
        try encoder.encode(note).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func pendingCount() -> Int {
        (try? pendingFiles().count) ?? 0
    }

    private func pendingFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: queue(), includingPropertiesForKeys: nil,
                                                   options: .skipsHiddenFiles).filter { $0.pathExtension == "json" }
    }

    @discardableResult
    func flush() async -> Bool {
        guard let receiver, !uploading else { return false }
        uploading = true
        defer { uploading = false }
        do {
            for file in try pendingFiles() {
                var request = try receiver.request()
                request.httpMethod = "POST"
                request.httpBody = try Data(contentsOf: file)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await http.data(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 201 else {
                    return false
                }
                try FileManager.default.removeItem(at: file)
            }
            return true
        } catch {
            return false
        }
    }
}
