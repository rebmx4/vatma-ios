import Foundation
import MetricKit

/// A bounded journal that survives process termination. Only a companion on
/// the selected LAN or Tailscale route receives its own technical events.
@MainActor final class DiskDiagnostics: NSObject, MXMetricManagerSubscriber {
    enum Stage: String, Codable {
        case launch, ready, background, memoryWarning, systemCrash
        case downloadStarted, downloadReceived, verificationStarted, verificationFinished, verificationInterrupted
        case transferFailed
    }

    private struct Event: Codable {
        let id: UUID
        let time: Int64
        let build: String
        let stage: Stage
        let bytes: Int64?
        let code: Int?
    }

    private struct Pending: Codable {
        let computer: String
        let event: Event
    }

    private struct Batch: Encodable {
        let version = 1
        let events: [Event]
    }

    static let shared = DiskDiagnostics(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PhoneDisk", isDirectory: true))

    private let file: URL
    private var pending: [Pending]
    private var sending = false
    private var lastAttempt: Date?
    private var ready = false

    private init(directory: URL) {
        let location = directory.appendingPathComponent("diagnostics.json")
        file = location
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

    func record(_ stage: Stage, bytes: Int64? = nil, code: Int? = nil) {
        let computer = PairedComputer.load()?.id ?? (PairedComputer.hasLegacyComputer ? "legacy" : nil)
        guard let computer else { return }
        let event = Event(id: UUID(), time: Int64(Date().timeIntervalSince1970),
                          build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
                          stage: stage, bytes: bytes, code: code)
        pending.append(Pending(computer: computer, event: event))
        if pending.count > 128 { pending.removeFirst(pending.count - 128) }
        save()
    }

    func flush(for computer: String, send: (Data) async throws -> Void) async {
        guard !sending, pending.contains(where: { $0.computer == computer }),
              lastAttempt.map({ Date().timeIntervalSince($0) >= 5 }) ?? true else { return }
        sending = true
        lastAttempt = Date()
        defer { sending = false }
        for _ in 0..<4 {
            let events = Array(pending.lazy.filter { $0.computer == computer }.prefix(32).map(\.event))
            guard !events.isEmpty else { return }
            do {
                try await send(JSONEncoder().encode(Batch(events: events)))
            } catch {
                return
            }
            let sent = Set(events.map(\.id))
            pending.removeAll { sent.contains($0.event.id) }
            save()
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
