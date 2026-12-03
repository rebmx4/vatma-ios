import Foundation

struct BrowserStartupJournal {
    private struct Incident: Codable {
        let id: UUID
        let time: Date
        let version: String
        let events: [String]
    }

    private static let key = "atma.native.startup-journal.v1"
    private static let limit = 12
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func record(id: UUID, version: String, events: [String]) {
        var entries = incidents
        let previous = entries.first { $0.id == id }
        entries.removeAll { $0.id == id }
        entries.insert(Incident(id: id, time: previous?.time ?? Date(), version: version, events: events), at: 0)
        if let data = try? JSONEncoder().encode(Array(entries.prefix(Self.limit))) {
            defaults.set(data, forKey: Self.key)
        }
    }

    func report() -> String? {
        let entries = incidents
        guard !entries.isEmpty else { return nil }
        let format = ISO8601DateFormatter()
        return entries.map { entry in
            ([format.string(from: entry.time), entry.version] + entry.events).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private var incidents: [Incident] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([Incident].self, from: data)) ?? []
    }
}
