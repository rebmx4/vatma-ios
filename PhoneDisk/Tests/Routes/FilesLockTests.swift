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
