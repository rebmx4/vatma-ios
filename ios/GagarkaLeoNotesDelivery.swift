import CryptoKit
import Foundation
import os
import Security

struct GagarkaLeoReceiver: Codable, Sendable {
    let host: String
    let token: String
    let certificate: String?

    init?(pairing: String) {
        let parts = pairing.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (4...5).contains(parts.count), parts[0] == "leo",
              parts[3].utf8.count == 43,
              parts[3].utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
              }) else { return nil }
        let host = String(parts[2])
        switch parts[1] {
        case "v3":
            guard parts.count == 4,
                  host.range(of: #"\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.ts\.net\z"#,
                             options: .regularExpression) != nil else { return nil }
            self.host = host.lowercased()
            certificate = nil
        case "v2":
            guard parts.count == 5 else { return nil }
            let address = host.split(separator: ".", omittingEmptySubsequences: false)
            let bytes = address.compactMap { UInt8(String($0)) }
            guard address.count == 4, bytes.count == 4, bytes[0] == 100, (64...127).contains(bytes[1]),
                  bytes.map({ String($0) }).joined(separator: ".") == host else { return nil }
            let digest = parts[4].lowercased()
            guard digest.utf8.count == 64, digest.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { return nil }
            self.host = host
            certificate = digest
        default:
            return nil
        }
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
        if let certificate = decoded.certificate {
            return Self(pairing: "leo:v2:\(decoded.host):\(decoded.token):\(certificate)")
        }
        return Self(pairing: "leo:v3:\(decoded.host):\(decoded.token)")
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
        parts.scheme = "https"
        parts.host = host
        if certificate != nil {
            parts.port = 18765
        }
        parts.path = "/v1/transcripts"
        guard let endpoint = parts.url else { throw GagarkaLeoDeliveryError.receiver }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
}

enum GagarkaLeoDeliveryError: Error {
    case storage, receiver, rejected, certificatePin, certificateTrust
}

private final class GagarkaLeoReceiverTrust: NSObject, URLSessionTaskDelegate, Sendable {
    private let receiver: GagarkaLeoReceiver
    private let failure = OSAllocatedUnfairLock<GagarkaLeoDeliveryError?>(initialState: nil)

    init(_ receiver: GagarkaLeoReceiver) { self.receiver = receiver }

    var verificationFailure: GagarkaLeoDeliveryError? {
        failure.withLock { $0 }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let expectedFingerprint = receiver.certificate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let source = challenge.protectionSpace
        guard source.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              source.host == receiver.host, let trust = source.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            failure.withLock { $0 = .certificateTrust }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        guard fingerprint == expectedFingerprint else {
            failure.withLock { $0 = .certificatePin }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // The private IPv4 receiver is authenticated by the exact certificate from the QR.
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GagarkaLeoLocationFix: Codable, Sendable {
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double
}

struct GagarkaLeoRoutePoint: Codable, Sendable {
    let segment: UUID
    let time: Date
    let latitude: Double
    let longitude: Double
}

struct GagarkaLeoCallPart: Sendable {
    var text: String
    let offset: TimeInterval
    let duration: TimeInterval?
}

actor GagarkaLeoNotesDelivery {
    static let shared = GagarkaLeoNotesDelivery()
    private static let noteDuration: TimeInterval = 180

    struct UploadResult: Sendable {
        var sent = 0
        var photos = 0
        var stepDays = 0
        var failed = false
    }

    private struct Steps: Codable {
        let day: String
        let steps: Int
        let measuredAt: Date
    }

    struct Entry: Identifiable, Sendable {
        let id: UUID
        let createdAt: Date
        let text: String
        let delivered: Bool
    }

    struct Receipt: Decodable, Sendable {
        let path: String
        let presentInVault: Bool
        let analyzed: Bool
    }

    struct DayCounts: Sendable {
        var conversations = 0
        var records = 0
    }

    private struct Note: Codable {
        let id: UUID
        let createdAt: Date
        var text: String
        let timeZoneIdentifier: String?
        let utcOffsetMinutes: Int?
        let location: GagarkaLeoLocationFix?
        let conversationID: UUID?
        var durationSeconds: Double?
        var source: String? = nil
        var conversationPart: Int? = nil
    }

    private var http: URLSession?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var uploading = false
    private var receiver: GagarkaLeoReceiver?

    init() {
        let saved = GagarkaLeoReceiver.stored()
        receiver = saved
        http = saved.map { Self.session(GagarkaLeoReceiverTrust($0)) }
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    private static func session(_ trust: GagarkaLeoReceiverTrust) -> URLSession {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: settings, delegate: trust, delegateQueue: nil)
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
        let trust = GagarkaLeoReceiverTrust(receiver)
        let probe = Self.session(trust)
        do {
            let (_, response) = try await probe.data(for: receiver.request())
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GagarkaLeoDeliveryError.rejected }
            try receiver.save()
            http?.finishTasksAndInvalidate()
            self.receiver = receiver
            http = probe
        } catch {
            probe.invalidateAndCancel()
            if let failure = trust.verificationFailure { throw failure }
            throw error
        }
    }

    func enqueue(text: String, at time: Date, duration: Double, conversation: UUID,
                 timeZone: TimeZone, location: GagarkaLeoLocationFix?) throws {
        let offset = timeZone.secondsFromGMT(for: time) / 60
        var note = try draft()
        if let current = note, time.timeIntervalSince(current.createdAt) + duration > Self.noteDuration ||
            current.conversationID != conversation ||
            current.timeZoneIdentifier != timeZone.identifier || current.utcOffsetMinutes != offset ||
            (current.location == nil && location != nil) ||
            current.text.utf8.count + text.utf8.count + 2 > 12_000 {
            try finishDraft()
            note = nil
        }
        var updated = note ?? Note(id: UUID(), createdAt: time, text: "",
                                   timeZoneIdentifier: timeZone.identifier, utcOffsetMinutes: offset, location: location,
                                   conversationID: conversation, durationSeconds: duration)
        updated.durationSeconds = max(0, time.timeIntervalSince(updated.createdAt)) + duration
        updated.text = updated.text.isEmpty ? text : updated.text + "\n\n" + text
        try write(updated, to: draftPath())
    }

    func enqueueCall(_ parts: [GagarkaLeoCallPart], at time: Date, timeZone: TimeZone) throws {
        let conversation = UUID()
        let folder = try queue()
        let staging = folder.appendingPathComponent(".\(conversation.uuidString)", isDirectory: true)
        let destination = folder.appendingPathComponent("\(conversation.uuidString).call", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        var index = 0
        for part in parts {
            let date = time.addingTimeInterval(part.offset)
            var chunk = ""
            var byteCount = 0
            for scalar in part.text.unicodeScalars where scalar.value >= 32 || scalar == "\n" || scalar == "\t" || scalar == "\r" {
                let size = String(scalar).utf8.count
                if byteCount + size > 12_000 {
                    try writeCallPart(chunk, at: date, duration: part.duration, conversation: conversation,
                                      timeZone: timeZone, in: staging, index: &index)
                    chunk = ""
                    byteCount = 0
                }
                chunk.unicodeScalars.append(scalar)
                byteCount += size
            }
            try writeCallPart(chunk, at: date, duration: part.duration, conversation: conversation,
                              timeZone: timeZone, in: staging, index: &index)
        }
        guard index > 0 else { throw GagarkaLeoDeliveryError.storage }
        try FileManager.default.moveItem(at: staging, to: destination)
    }

    private func writeCallPart(_ rawText: String, at date: Date, duration: TimeInterval?, conversation: UUID,
                               timeZone: TimeZone, in folder: URL, index: inout Int) throws {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let note = Note(id: UUID(), createdAt: date, text: text, timeZoneIdentifier: timeZone.identifier,
                        utcOffsetMinutes: timeZone.secondsFromGMT(for: date) / 60, location: nil,
                        conversationID: conversation, durationSeconds: duration.flatMap { $0 > 0 ? $0 : nil },
                        source: "call-transcript", conversationPart: index)
        try write(note, to: folder.appendingPathComponent(note.id.uuidString).appendingPathExtension("json"))
        index += 1
    }

    private func draftPath() throws -> URL {
        try queue().appendingPathComponent("draft.partial")
    }

    private func draft() throws -> Note? {
        let path = try draftPath()
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try decoder.decode(Note.self, from: Data(contentsOf: path))
    }

    private func write(_ note: Note, to path: URL) throws {
        try encoder.encode(note).write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func finishDraft() throws {
        guard let note = try draft() else { return }
        let file = try queue().appendingPathComponent(note.id.uuidString).appendingPathExtension("json")
        try write(note, to: file)
        try FileManager.default.removeItem(at: draftPath())
    }

    func pendingCount() -> Int {
        ((try? pendingFiles().count) ?? 0) + ((try? draft()) == nil ? 0 : 1)
    }

    private func photoFolder() throws -> URL {
        let folder = try queue().appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    private func pendingPhotoFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: photoFolder(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jpg" }
    }

    func pendingPhotoCount() -> Int { (try? pendingPhotoFiles().count) ?? 0 }

    private func stepsFolder() throws -> URL {
        let folder = try queue().appendingPathComponent("Steps", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    private func pendingStepFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: stepsFolder(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
    }

    func pendingStepCount() -> Int { (try? pendingStepFiles().count) ?? 0 }

    func saveSteps(_ count: Int, for date: Date, measuredAt: Date) throws {
        guard count >= 0 else { return }
        let key = Self.dayKey(date)
        let file = try stepsFolder().appendingPathComponent(key).appendingPathExtension("json")
        let uploaded = file.deletingPathExtension().appendingPathExtension("sent")
        for prior in [file, uploaded] {
            if let data = try? Data(contentsOf: prior), let snapshot = try? decoder.decode(Steps.self, from: data) {
                if snapshot.measuredAt >= measuredAt || snapshot.steps == count { return }
                break
            }
        }
        try encoder.encode(Steps(day: key, steps: count, measuredAt: measuredAt))
            .write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func dayKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func routeFile(on date: Date) throws -> URL {
        let folder = try queue().appendingPathComponent("Routes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder.appendingPathComponent(Self.dayKey(date)).appendingPathExtension("jsonl")
    }

    func appendRoute(_ point: GagarkaLeoRoutePoint) throws {
        let url = try routeFile(on: point.time)
        var record = try encoder.encode(point)
        record.insert(10, at: record.startIndex)
        if FileManager.default.fileExists(atPath: url.path) {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: record)
        } else {
            try record.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func route(on date: Date) throws -> [GagarkaLeoRoutePoint] {
        let url = try routeFile(on: date)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try Data(contentsOf: url).split(separator: 10).compactMap {
            try? decoder.decode(GagarkaLeoRoutePoint.self, from: Data($0))
        }.sorted { $0.time < $1.time }
    }

    func savePhoto(_ bytes: Data, conversation: UUID, capturedAt: Date) throws {
        guard (4...4_194_304).contains(bytes.count), bytes.starts(with: [0xff, 0xd8, 0xff]) else {
            throw GagarkaLeoDeliveryError.storage
        }
        let name = "\(conversation.uuidString)_\(Int(capturedAt.timeIntervalSince1970))_\(UUID().uuidString).jpg"
        let path = try photoFolder().appendingPathComponent(name)
        try bytes.write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func pendingFiles() throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: queue(), includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        var pending = files.filter { $0.pathExtension == "json" }
        for call in files where call.pathExtension == "call" {
            let parts = try FileManager.default.contentsOfDirectory(at: call, includingPropertiesForKeys: nil,
                                                                   options: .skipsHiddenFiles)
            pending.append(contentsOf: parts.filter { $0.pathExtension == "json" })
        }
        return pending
    }

    private func historyFolder() throws -> URL {
        let folder = try queue().appendingPathComponent("Delivered", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    func recentEntries() throws -> [Entry] {
        let entries = try storedEntries().map { note, delivered in
            Entry(id: note.id, createdAt: note.createdAt, text: note.text, delivered: delivered)
        }.sorted { $0.createdAt > $1.createdAt }
        return Array(entries.prefix(30))
    }

    func dayCounts(on date: Date) throws -> DayCounts {
        let notes = try storedEntries().map { $0.0 }.filter {
            Calendar.current.isDate($0.createdAt, inSameDayAs: date)
        }
        return DayCounts(conversations: Set(notes.map { $0.conversationID ?? $0.id }).count, records: notes.count)
    }

    private func storedEntries() throws -> [(Note, Bool)] {
        let sent = try FileManager.default.contentsOfDirectory(at: historyFolder(), includingPropertiesForKeys: nil)
        var entries: [UUID: (Note, Bool)] = [:]
        for (files, delivered) in [(try pendingFiles() + [draftPath()], false), (sent, true)] {
            for path in files {
                guard let bytes = try? Data(contentsOf: path),
                      let note = try? decoder.decode(Note.self, from: bytes) else { continue }
                entries[note.id] = (note, delivered)
            }
        }
        return Array(entries.values)
    }

    func receipt(for id: UUID) async throws -> Receipt {
        guard let receiver, let http else { throw GagarkaLeoDeliveryError.receiver }
        var request = try receiver.request()
        request.url?.appendPathComponent(id.uuidString)
        let (data, response) = try await http.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GagarkaLeoDeliveryError.rejected }
        return try decoder.decode(Receipt.self, from: data)
    }

    func recognizeOnPC(_ wav: Data) async throws -> String {
        struct Response: Decodable { let text: String }
        guard let receiver, let http else { throw GagarkaLeoDeliveryError.receiver }
        var request = try receiver.request()
        request.url?.appendPathComponent("recognize")
        request.httpMethod = "POST"
        request.timeoutInterval = 16
        request.httpBody = wav
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await http.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GagarkaLeoDeliveryError.rejected }
        return try decoder.decode(Response.self, from: data).text
    }

    func flush(allowPhotoCellular: Bool) async -> UploadResult {
        guard let receiver, let http, !uploading else { return UploadResult(failed: true) }
        uploading = true
        defer { uploading = false }
        var result = UploadResult()
        do {
            try finishDraft()
            let photos = try pendingPhotoFiles()
            for file in try pendingFiles() {
                try Task.checkCancellation()
                var request = try receiver.request()
                request.httpMethod = "POST"
                request.httpBody = try Data(contentsOf: file)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await http.data(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 201 else {
                    result.failed = true
                    return result
                }
                let archive = try historyFolder().appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: archive.path) {
                    try FileManager.default.removeItem(at: file)
                } else {
                    try FileManager.default.moveItem(at: file, to: archive)
                }
                let parent = file.deletingLastPathComponent()
                if parent.pathExtension == "call", (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) == [] {
                    try? FileManager.default.removeItem(at: parent)
                }
                result.sent += 1
            }
            for file in try pendingStepFiles() {
                try Task.checkCancellation()
                let data = try Data(contentsOf: file)
                var request = try receiver.request()
                request.url?.appendPathComponent("steps")
                request.httpMethod = "POST"
                request.httpBody = data
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await http.data(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 201 else {
                    result.failed = true
                    return result
                }
                let uploaded = file.deletingPathExtension().appendingPathExtension("sent")
                try data.write(to: uploaded, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                if try Data(contentsOf: file) == data {
                    try FileManager.default.removeItem(at: file)
                }
                result.stepDays += 1
            }
            for file in photos {
                try Task.checkCancellation()
                var request = try receiver.request()
                request.url?.appendPathComponent("photo")
                request.url?.appendPathComponent(file.lastPathComponent)
                request.httpMethod = "POST"
                request.allowsCellularAccess = allowPhotoCellular
                request.httpBody = try Data(contentsOf: file)
                request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                let (_, response) = try await http.data(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 201 else {
                    result.failed = true
                    return result
                }
                try FileManager.default.removeItem(at: file)
                result.photos += 1
            }
        } catch {
            result.failed = true
        }
        return result
    }
}
