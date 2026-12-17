import Foundation
import CryptoKit
import MetricKit
import UIKit

/// A bounded journal that survives process termination. Only a companion on
/// the selected LAN or Tailscale route receives its own technical events.
@MainActor final class DiskDiagnostics: NSObject, MXMetricManagerSubscriber {
    enum Stage: String, Codable {
        case launch, ready, background, memoryWarning, systemCrash
        case downloadPreparationStarted, downloadReady, downloadFirstByte, downloadRetry
        case downloadStarted, downloadReceived, verificationStarted, verificationFinished, verificationInterrupted
        case transferFailed

        var supportsLegacy: Bool {
            switch self {
            case .downloadPreparationStarted, .downloadReady, .downloadFirstByte, .downloadRetry: return false
            default: return true
            }
        }
    }

    private enum Route: String, Codable {
        case lan, tailscale, internet

        init(_ route: DiskRoute) {
            self = route.isLocal ? .lan : route.isTailnet ? .tailscale : .internet
        }
    }

    private struct Event: Codable {
        let id: UUID
        let time: Int64
        let build: String
        let stage: Stage
        let bytes: Int64?
        let code: Int?
        var job: String?
        var route: Route?
        var durationMs: Int64?
        var retries: Int?
        var confirmedBytes: Int64?
        var repeatedBytes: Int64?
        var background: Bool?

        var legacy: Event? {
            guard stage.supportsLegacy else { return nil }
            return Event(id: id, time: time, build: build, stage: stage, bytes: bytes, code: code)
        }

        var requiresVersion2: Bool {
            !stage.supportsLegacy || job != nil || route != nil || durationMs != nil || retries != nil ||
                confirmedBytes != nil || repeatedBytes != nil || background != nil
        }
    }

    private struct Pending: Codable {
        let computer: String
        let event: Event
        var legacyDelivered: Bool?
    }

    private struct Batch: Encodable {
        let version: Int
        let events: [Event]
    }

    static let shared = DiskDiagnostics(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PhoneDisk", isDirectory: true),
        sync: { Transfers.shared.syncDiagnostics() })

    private static let build: String = {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        guard value.count <= 32, value.range(of: #"\A[0-9]+(?:\.[0-9]+){0,3}\z"#,
                                              options: .regularExpression) != nil else { return "0" }
        return value
    }()
    private let file: URL
    private let sync: (() -> Void)?
    private var pending: [Pending]
    private var sending = Set<String>()
    private var legacyUntil: [String: TimeInterval] = [:]
    private var retryAfter: [String: TimeInterval] = [:]
    private var syncTask: Task<Void, Never>?
    private var syncDeadline: TimeInterval?
    private var ready = false

    init(directory: URL, sync: (() -> Void)? = nil) {
        let location = directory.appendingPathComponent("diagnostics.json")
        file = location
        self.sync = sync
        if let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size <= 128 * 1024, let data = try? Data(contentsOf: location),
           let saved = try? JSONDecoder().decode([Pending].self, from: data) {
            pending = Array(saved.suffix(128))
        } else {
            pending = []
        }
        super.init()
    }

    func start() {
        record(.launch)
        MXMetricManager.shared.add(self)
    }

    func sceneReady() {
        guard !ready else { return }
        ready = true
        record(.ready)
    }

    func record(_ stage: Stage, bytes: Int64? = nil, code: Int? = nil, jobID: String? = nil,
                route: DiskRoute? = nil, durationMs: Int64? = nil, retries: Int? = nil,
                confirmedBytes: Int64? = nil, repeatedBytes: Int64? = nil, background: Bool? = nil,
                computerID: String? = nil) {
        let routedComputer = route.map { $0.companionID ?? "legacy" }
        if let computerID, let routedComputer, computerID != routedComputer { return }
        let computer = computerID ?? routedComputer ??
            PairedComputer.load()?.id ?? (PairedComputer.hasLegacyComputer ? "legacy" : nil)
        guard let computer else { return }
        let currentTime = Int64(Date().timeIntervalSince1970)
        let event = Event(id: UUID(), time: min(max(currentTime, 946_684_800), 4_102_444_800),
                          build: Self.build, stage: stage, bytes: Self.nonNegative(bytes), code: code,
                          job: jobID.flatMap(Self.jobTag), route: route.map(Route.init),
                          durationMs: Self.nonNegative(durationMs),
                          retries: retries.flatMap { (0...1_000_000).contains($0) ? $0 : nil },
                          confirmedBytes: Self.nonNegative(confirmedBytes), repeatedBytes: Self.nonNegative(repeatedBytes),
                          background: background ?? jobID.map { _ in UIApplication.shared.applicationState == .background })
        pending.append(Pending(computer: computer, event: event))
        if pending.count > 128 { pending.removeFirst(pending.count - 128) }
        save()
        scheduleSync(after: 0.5)
    }

    func flush(for computer: String, send: (Data) async throws -> Void) async {
        guard pending.contains(where: { $0.computer == computer }), !sending.contains(computer) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let retry = retryAfter[computer], retry > now {
            scheduleSync(after: retry - now)
            return
        }
        sending.insert(computer)
        defer { sending.remove(computer) }
        // Both companion implementations cap JSON requests at 8 KiB.
        for _ in 0..<9 {
            let legacy = legacyUntil[computer].map { $0 > ProcessInfo.processInfo.systemUptime } ?? false
            let available = pending.lazy.filter { $0.computer == computer }
            let events: [Event]
            let version: Int
            if legacy {
                events = Array(available.filter { $0.legacyDelivered != true }.compactMap { $0.event.legacy }.prefix(16))
                version = 1
            } else {
                events = Array(available.prefix(16).map(\.event))
                version = events.contains(where: \.requiresVersion2) ? 2 : 1
            }
            guard !events.isEmpty else {
                if legacy, !available.isEmpty, let expiry = legacyUntil[computer] {
                    scheduleSync(after: max(0, expiry - ProcessInfo.processInfo.systemUptime))
                }
                return
            }
            do {
                try await send(JSONEncoder().encode(Batch(version: version, events: events)))
            } catch DiskFailure.response(400) where version == 2 {
                legacyUntil[computer] = ProcessInfo.processInfo.systemUptime + 300
                continue
            } catch {
                let delay: TimeInterval
                switch error {
                case DiskFailure.response(404), DiskFailure.response(405): delay = 300
                default: delay = 30
                }
                retryAfter[computer] = ProcessInfo.processInfo.systemUptime + delay
                scheduleSync(after: delay)
                return
            }
            retryAfter.removeValue(forKey: computer)
            if version == 2 { legacyUntil.removeValue(forKey: computer) }
            let sent = Set(events.map(\.id))
            if legacy {
                for index in pending.indices where sent.contains(pending[index].event.id) {
                    pending[index].legacyDelivered = true
                }
            }
            pending.removeAll { sent.contains($0.event.id) && (!legacy || !$0.event.requiresVersion2) }
            save()
        }
        scheduleSync(after: 0.5)
    }

    private static func nonNegative(_ number: Int64?) -> Int64? {
        number.flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func jobTag(_ id: String) -> String? {
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        // Queue IDs are random. Use a separate identifier so the journal
        // cannot be joined to exported filenames that contain the queue ID prefix.
        return SHA256.hash(data: Data(("PhoneDisk diagnostic job " + id).utf8)).prefix(16)
            .map { String(format: "%02x", Int($0)) }.joined()
    }

    private func scheduleSync(after seconds: TimeInterval) {
        guard let sync else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        if let syncDeadline, syncDeadline <= deadline { return }
        syncTask?.cancel()
        syncDeadline = deadline
        syncTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.syncTask = nil
            self?.syncDeadline = nil
            sync()
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(pending).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let signals = payloads.flatMap { $0.crashDiagnostics ?? [] }.prefix(8).map { $0.signal?.intValue }
        Task { @MainActor in
            for signal in signals { self.record(.systemCrash, code: signal) }
            if !signals.isEmpty { Transfers.shared.syncDiagnostics() }
        }
    }
}
