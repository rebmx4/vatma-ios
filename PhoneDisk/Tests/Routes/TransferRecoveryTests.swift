import XCTest
@testable import PhoneDisk

final class TransferRecoveryTests: XCTestCase {
    private func next(_ status: Int? = nil, network: URLError.Code? = nil, attempt: Int = 0,
                      connected: Bool = true, backup: Bool = false, legacy: Bool = false,
                      delay: Int? = nil) -> TransferRecovery.Action {
        TransferRecovery.action(network: network, status: status, attempt: attempt,
            hasRoute: connected, automatic: backup, canRenew: legacy, retryAfter: delay)
    }

    func testOfflineWaitOutlivesRetryBudgetWithoutARequestLoop() {
        for count in [0, 1, 6, 30] {
            XCTAssertEqual(next(network: .notConnectedToInternet, attempt: count, connected: false), .awaitRoute)
        }
        XCTAssertEqual(next(network: .networkConnectionLost), .retry(after: 1))
        XCTAssertEqual(next(network: .timedOut, attempt: 5), .retry(after: 30))
        XCTAssertEqual(next(network: .timedOut, attempt: 6), .fail)
        XCTAssertEqual(next(network: .serverCertificateUntrusted, connected: false), .fail)
    }

    func testRetryAfterAndBackoffAreBothRespected() {
        let now = Date(timeIntervalSince1970: 784111770)
        XCTAssertEqual(TransferRecovery.retryAfter(" Sun, 06 Nov 1994 08:49:37 GMT ", now: now), 7)
        XCTAssertEqual(TransferRecovery.retryAfter("12"), 12)
        XCTAssertNil(TransferRecovery.retryAfter("-3"))
        XCTAssertNil(TransferRecovery.retryAfter("tomorrow"))
        XCTAssertEqual(next(429, delay: 42), .retry(after: 42))
        XCTAssertEqual(next(503, attempt: 4, delay: 2), .retry(after: 16))
        XCTAssertEqual(next(503, delay: Int.max), .fail)
        XCTAssertEqual(next(503, attempt: 6), .fail)
    }

    func testPermanentErrorsDoNotRetryOrRenewPairedCredentials() {
        for status in [400, 401, 403, 404, 409, 507] {
            XCTAssertEqual(next(status), .fail)
        }
        XCTAssertEqual(next(401, legacy: true), .retry(after: 1))
        XCTAssertEqual(next(401, attempt: 1, legacy: true), .fail)
        XCTAssertEqual(next(404, backup: true), .retry(after: 1))
        XCTAssertEqual(next(412), .retry(after: 1))
        XCTAssertEqual(next(416, attempt: 2), .retry(after: 4))
    }

    func testOnlyRecoverLiveManualJobsOnRouteOrForegroundChanges() {
        var job = DiskJob(id: "test", name: "sample", downloadURL: URL(string: "https://example.test/file"))
        for phase in ["Ожидание сети", "Скачивание", "Проверка файла", "Подготовка файла",
                      "ПК занят. Повторю автоматически", "Уточнение версии файла"] {
            job.phase = phase
            XCTAssertTrue(TransferRecovery.eligibleForRecovery(job, retryPending: false))
            XCTAssertFalse(TransferRecovery.eligibleForRecovery(job, retryPending: true))
        }
        for phase in ["Ошибка", "Нет доступа", DiskJob.stopped, DiskJob.verificationInterrupted, "Готово"] {
            job.phase = phase
            XCTAssertFalse(TransferRecovery.eligibleForRecovery(job, retryPending: false))
        }
        job.phase = DiskJob.waiting
        job.hiddenFromQueue = true
        XCTAssertFalse(TransferRecovery.eligibleForRecovery(job, retryPending: false))
        let upload = DiskJob(id: "up", name: "sample", phase: "Ожидание сети")
        XCTAssertTrue(TransferRecovery.eligibleForRecovery(upload, retryPending: false))
        let backup = DiskJob(id: "auto", name: "sample", asset: "local")
        XCTAssertFalse(TransferRecovery.eligibleForRecovery(backup, retryPending: false))
    }

    func testMissingDownloadCallbackRetriesOnlyUncommittedWork() {
        for error: URLError.Code? in [nil, .cancelled] {
            XCTAssertTrue(TransferRecovery.interruptedDownload(stillRunning: true, handover: false,
                committed: false, error: error, hasOtherError: false))
            XCTAssertFalse(TransferRecovery.interruptedDownload(stillRunning: true, handover: true,
                committed: false, error: error, hasOtherError: false))
            XCTAssertFalse(TransferRecovery.interruptedDownload(stillRunning: false, handover: false,
                committed: false, error: error, hasOtherError: false))
            XCTAssertFalse(TransferRecovery.interruptedDownload(stillRunning: true, handover: false,
                committed: true, error: error, hasOtherError: false))
            XCTAssertFalse(TransferRecovery.interruptedDownload(stillRunning: true, handover: false,
                committed: false, error: error, hasOtherError: true))
        }
    }

    func testLegacyPublicationRecoversOnlyAnInactiveCurrentDownload() throws {
        let documents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: documents) }
        var job = DiskJob(id: "123456789012", name: "sample.bin", downloadURL: URL(string: "https://example.test/file"),
                          phase: "Скачивание", localName: "12345678-sample.bin")
        let file = documents.appendingPathComponent("12345678-sample.bin")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: file)
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .complete)
        XCTAssertNil(TransferRecovery.legacyPublication(job, in: documents, active: true))
        for phase in [DiskJob.stopped, DiskJob.verificationInterrupted, "Готово", "Ошибка", "Проверка файла"] {
            job.phase = phase
            XCTAssertNil(TransferRecovery.legacyPublication(job, in: documents, active: false))
        }
        job.phase = "Скачивание"
        job.hiddenFromQueue = true
        XCTAssertNil(TransferRecovery.legacyPublication(job, in: documents, active: false))
        job.hiddenFromQueue = false
        job.computerID = "other-computer"
        XCTAssertNil(TransferRecovery.legacyPublication(job, in: documents, active: false))
        job.computerID = nil
        job.localName = nil
        XCTAssertNil(TransferRecovery.legacyPublication(job, in: documents, active: false))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testLegacyPublicationRequiresTheExactRegularFileInDocuments() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let documents = directory.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outside = directory.appendingPathComponent("outside.bin")
        try Data([42]).write(to: outside)
        var job = DiskJob(id: "123456789012", name: "sample.bin", downloadURL: URL(string: "https://example.test/file"),
                          phase: "Скачивание", localName: "12345678-sample.bin")
        let file = documents.appendingPathComponent("12345678-sample.bin")
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .retry)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .retry)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .retry)
        job.localName = "../outside.bin"
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .retry)
        job.name = "child/../../outside.bin"
        job.localName = "12345678-child/../../outside.bin"
        XCTAssertEqual(TransferRecovery.legacyPublication(job, in: documents, active: false), .retry)
        XCTAssertEqual(try Data(contentsOf: outside), Data([42]))
    }

    func testTimingTracksRouteChangesAndRetriesButNotEveryChunk() {
        var timing = DownloadTiming()
        XCTAssertNil(timing.transferDuration)
        XCTAssertTrue(timing.beginRequest(routeKey: "lan", offset: 0, now: 10))
        XCTAssertEqual(timing.firstByte(now: 10.25), 250)
        XCTAssertNil(timing.firstByte(now: 10.5))
        XCTAssertFalse(timing.beginRequest(routeKey: "lan", offset: 1024, now: 20))
        XCTAssertNil(timing.firstByte(now: 20.01))
        XCTAssertTrue(timing.beginRequest(routeKey: "lan", offset: 1024, now: 21))
        XCTAssertEqual(timing.firstByte(now: 21.25), 250)
        XCTAssertTrue(timing.beginRequest(routeKey: "tailscale", offset: 2048, now: 22))
        XCTAssertTrue(timing.beginRequest(routeKey: "lan", offset: 3072, now: 23))
    }
}
