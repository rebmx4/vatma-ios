import XCTest
@testable import PhoneDisk

final class FilesLockTests: XCTestCase {
    @MainActor func testColdStartAndProtectedLockPromptOnce() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prompts = 0
        var confirmed = true
        let lock = FilesLock(defaults: defaults) { _ in
            prompts += 1
            return confirmed
        }

        XCTAssertTrue(lock.needsUnlock)
        await lock.unlockAutomatically()
        XCTAssertFalse(lock.needsUnlock)
        lock.enteredBackground()
        await lock.unlockAutomatically()
        XCTAssertEqual(prompts, 1)

        lock.protectedDataWillBecomeUnavailable()
        XCTAssertTrue(lock.needsUnlock)
        confirmed = false
        await lock.unlockAutomatically()
        lock.enteredBackground()
        await lock.unlockAutomatically()
        XCTAssertEqual(prompts, 2)
        XCTAssertTrue(lock.needsUnlock)

        confirmed = true
        await lock.unlock()
        XCTAssertEqual(prompts, 3)
        XCTAssertFalse(lock.needsUnlock)
    }

    @MainActor func testBackgroundInvalidatesPendingAuthenticationAndDoesNotPromptAgain() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var prompts = 0
        weak var activeLock: FilesLock?
        let lock = FilesLock(defaults: defaults) { _ in
            prompts += 1
            if prompts == 1 { activeLock?.enteredBackground() }
            return true
        }
        activeLock = lock
        await lock.unlockAutomatically()
        XCTAssertTrue(lock.needsUnlock)
        await lock.unlockAutomatically()
        XCTAssertEqual(prompts, 1)
        await lock.unlock()
        XCTAssertFalse(lock.needsUnlock)
        XCTAssertEqual(prompts, 2)
    }

    @MainActor func testSettingRequiresConfirmationAndPreservesManualLockAndPairing() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var reasons: [String] = []
        var confirmed = false
        let confirm: @MainActor (String) async -> Bool = { reason in
            reasons.append(reason)
            return confirmed
        }
        let lock = FilesLock(defaults: defaults, confirm: confirm)
        await lock.setChecksOnOpen(false)
        XCTAssertTrue(lock.checksOnOpen)

        confirmed = true
        await lock.setChecksOnOpen(false)
        let reopened = FilesLock(defaults: defaults, confirm: confirm)
        XCTAssertFalse(reopened.checksOnOpen)
        reopened.protectedDataWillBecomeUnavailable()
        await reopened.unlockAutomatically()
        XCTAssertFalse(reopened.needsUnlock)
        XCTAssertEqual(reasons.count, 2)

        reopened.lock()
        let lockedAgain = FilesLock(defaults: defaults, confirm: confirm)
        await lockedAgain.unlockAutomatically()
        XCTAssertTrue(lockedAgain.needsUnlock)
        XCTAssertEqual(reasons.count, 2)
        await reopened.unlockAutomatically()
        XCTAssertTrue(reopened.needsUnlock)
        let paired = await reopened.authorizePairing()
        XCTAssertTrue(paired)
        XCTAssertEqual(reasons.last, "Подтвердите подключение компьютера")
        XCTAssertTrue(reopened.needsUnlock)
        await reopened.unlock()
        XCTAssertFalse(reopened.needsUnlock)
        XCTAssertFalse(FilesLock(defaults: defaults, confirm: confirm).needsUnlock)

        await reopened.setChecksOnOpen(true)
        XCTAssertTrue(FilesLock(defaults: defaults, confirm: confirm).needsUnlock)
    }
}

final class TransferDiagnosticsTests: XCTestCase {
    @MainActor func testEventsStayWithTheirComputerAndPseudonymizeJobID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = DiskDiagnostics(directory: directory)
        let id = "410a1222e36d461cbb40c04d8eb19cdf"
        let lan = DiskRoute(address: "192.168.0.22", port: 18113, companionID: "computer-a")
        let tailnet = DiskRoute(address: "100.64.1.28", port: 18113, companionID: "computer-a")
        disk.record(.downloadReady, bytes: 1_000, jobID: id, route: lan, durationMs: 25,
                    confirmedBytes: 500, background: false)
        disk.record(.downloadFirstByte, jobID: id, route: tailnet, background: true)
        disk.record(.downloadReceived, jobID: id, computerID: "computer-b")
        disk.record(.downloadRetry, jobID: id, route: tailnet, computerID: "computer-b")

        let reopened = DiskDiagnostics(directory: directory)
        var packets: [Data] = []
        await reopened.flush(for: "computer-a") { packets.append($0) }
        XCTAssertEqual(packets.count, 1)
        let data = try XCTUnwrap(packets.first)
        let raw = String(decoding: data, as: UTF8.self)
        for privateValue in [id, "192.168.0.22", "100.64.1.28", "computer-a", "computer-b"] {
            XCTAssertFalse(raw.contains(privateValue))
        }
        let packet = try decode(data)
        XCTAssertEqual(packet.version, 2)
        XCTAssertEqual(packet.events.compactMap { $0["stage"] as? String }, ["downloadReady", "downloadFirstByte"])
        XCTAssertEqual(packet.events.compactMap { $0["route"] as? String }, ["lan", "tailscale"])
        let tag = try XCTUnwrap(packet.events[0]["job"] as? String)
        XCTAssertEqual(tag.count, 32)
        XCTAssertEqual(packet.events[1]["job"] as? String, tag)
        XCTAssertEqual(packet.events[0]["durationMs"] as? Int, 25)
        XCTAssertEqual(packet.events[0]["confirmedBytes"] as? Int, 500)
        XCTAssertEqual(packet.events[1]["background"] as? Bool, true)

        packets.removeAll()
        await reopened.flush(for: "computer-b") { packets.append($0) }
        let other = try decode(XCTUnwrap(packets.first))
        XCTAssertEqual(other.events.compactMap { $0["stage"] as? String }, ["downloadReceived"])
    }

    @MainActor func testLegacyServerReceivesCompatibleEventsAndUpgradeReceivesDetails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = "9e49375652784ccdb426ba9129781f13"
        let disk = DiskDiagnostics(directory: directory)
        disk.record(.downloadReady, jobID: id, computerID: "legacy")
        disk.record(.downloadStarted, bytes: 123, jobID: id, computerID: "legacy")
        var versions: [Int] = []
        var legacy: [[String: Any]] = []
        await disk.flush(for: "legacy") { data in
            let payload = try self.decode(data)
            versions.append(payload.version)
            if payload.version == 2 { throw DiskFailure.response(400) }
            legacy = payload.events
        }
        XCTAssertEqual(versions, [2, 1])
        XCTAssertEqual(legacy.count, 1)
        let projected = try XCTUnwrap(legacy.first)
        XCTAssertEqual(Set(projected.keys), ["id", "time", "build", "stage", "bytes"])
        XCTAssertEqual(projected["stage"] as? String, "downloadStarted")
        XCTAssertEqual(projected["bytes"] as? Int, 123)

        await disk.flush(for: "legacy") { _ in XCTFail("Already delivered to the legacy server") }
        let reopened = DiskDiagnostics(directory: directory)
        var packet: Data?
        await reopened.flush(for: "legacy") { packet = $0 }
        let full = try decode(XCTUnwrap(packet))
        XCTAssertEqual(full.version, 2)
        XCTAssertEqual(full.events.compactMap { $0["stage"] as? String }, ["downloadReady", "downloadStarted"])
        XCTAssertEqual(full.events[1]["id"] as? String, projected["id"] as? String)
        await reopened.flush(for: "legacy") { _ in XCTFail("Already confirmed by the updated server") }
    }

    private func decode(_ data: Data) throws -> (version: Int, events: [[String: Any]]) {
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (try XCTUnwrap(packet["version"] as? Int), try XCTUnwrap(packet["events"] as? [[String: Any]]))
    }
}
