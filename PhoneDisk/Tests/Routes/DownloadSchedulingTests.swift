import CryptoKit
import XCTest
@testable import PhoneDisk

final class DownloadSchedulingTests: XCTestCase {
    private let size: Int64 = 268_713_087
    private let checkpoint: Int64 = 67_108_864

    func testHealthyLANUsesOneBackgroundRequestAtEverySize() {
        for fileSize: Int64 in [size, 2_147_483_648, 2_147_483_649, 3_000_000_000, 10_000_000_000, Int64.max] {
            var receipt = TransferReceipt(size: fileSize, sha256: "version", partSize: checkpoint)
            ResumableTransfers.planDownload(&receipt, tailnet: false)
            XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=0-")
            XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), fileSize)
            XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false, legacy: true), checkpoint)
            receipt.confirmed = checkpoint
            ResumableTransfers.planDownload(&receipt, tailnet: false)
            XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=67108864-")
            XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), fileSize)
        }
    }

    func testLargeFileUsesLastConfirmedOffsetAcrossBothRouteChanges() {
        var receipt = TransferReceipt(size: 3_000_000_000, sha256: "version", partSize: checkpoint,
                                      confirmed: 536_870_912, needsBoundedRetry: true)
        ResumableTransfers.planDownload(&receipt, tailnet: true)
        XCTAssertNil(receipt.needsBoundedRetry)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: true), "bytes=536870912-553648127")
        let end = ResumableTransfers.downloadEnd(receipt, tailnet: true)
        ResumableTransfers.confirmDownloadProgress(&receipt, end: end)
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=553648128-")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), receipt.size)
    }

    func testOldReceiptAndInflightPartKeepTheirConfirmedData() throws {
        let data = Data(#"{"size":268713087,"sha256":"old","partSize":67108864,"confirmed":67108864,"boundedDownload":true}"#.utf8)
        var receipt = try JSONDecoder().decode(TransferReceipt.self, from: data)
        XCTAssertNil(receipt.needsBoundedRetry)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=67108864-134217727")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), 2 * checkpoint)
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(receipt.confirmed, checkpoint)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=67108864-")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), size)
    }

    func testCheckpointsForRemoteAndFailedNativeResume() throws {
        var receipt = TransferReceipt(size: size, sha256: "version", partSize: checkpoint)
        ResumableTransfers.planDownload(&receipt, tailnet: true)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: true), "bytes=0-16777215")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: true), 16_777_216)
        receipt.confirmed = 16_777_216
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=16777216-")
        receipt.needsBoundedRetry = true
        let serialized = try PropertyListEncoder().encode(receipt)
        receipt = try PropertyListDecoder().decode(TransferReceipt.self, from: serialized)
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=16777216-83886079")
        receipt.confirmed = 4 * checkpoint
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=268435456-268713086")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), size)
    }

    func testFailedLANUsesOneCheckpointThenStreamsTheRest() {
        let sizes: [(Int64, Int64)] = [
            (size, checkpoint), (2_147_483_648, checkpoint), (2_147_483_649, 536_870_912),
            (3_000_000_000, 536_870_912), (10_000_000_000, 536_870_912), (Int64.max, 536_870_912)
        ]
        for (fileSize, retrySize) in sizes {
            var receipt = TransferReceipt(size: fileSize, sha256: "version", partSize: checkpoint,
                                          confirmed: 16_777_216, needsBoundedRetry: true)
            ResumableTransfers.planDownload(&receipt, tailnet: false)
            let end = 16_777_216 + retrySize
            XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=16777216-\(end - 1)")
            XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), end)
            ResumableTransfers.confirmDownloadProgress(&receipt, end: end)
            XCTAssertNil(receipt.needsBoundedRetry)
            ResumableTransfers.planDownload(&receipt, tailnet: false)
            XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=\(end)-")
            XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), fileSize)
        }
    }

    func testLargeCheckpointEndsAtEOFWithoutOverflow() {
        var receipt = TransferReceipt(size: .max, sha256: "version", partSize: checkpoint,
                                      confirmed: Int64.max - 1, needsBoundedRetry: true)
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=9223372036854775806-9223372036854775806")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), Int64.max)
    }

    func testNativeResumeRequiresTheOriginalURLCredentialVersionAndRange() throws {
        let lan = try XCTUnwrap(URL(string: "https://192.168.1.10:18117/api/v2/file?source=photos-c&path=/movie.mov"))
        let tailnet = try XCTUnwrap(URL(string: "https://100.98.0.10:18117/api/v2/file?source=photos-c&path=/movie.mov"))
        var receipt = TransferReceipt(size: size, sha256: "version", partSize: checkpoint,
                                      confirmed: checkpoint, etag: "\"version\"")
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        let authorization = "Bearer original"
        let fingerprint = SHA256.hash(data: Data(authorization.utf8)).map { String(format:"%02x", Int($0)) }.joined()
        let resume = ResumableTransfers.DownloadResume(url: lan, etag: "\"version\"", start: checkpoint,
            range: "bytes=67108864-", authorization: fingerprint, data: Data([1]))
        var request = URLRequest(url: lan)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        XCTAssertTrue(resume.matches(request, receipt: receipt, tailnet: false))
        XCTAssertFalse(resume.matches(request, receipt: receipt, tailnet: true))
        request.url = tailnet
        XCTAssertFalse(resume.matches(request, receipt: receipt, tailnet: true))
        request.url = lan
        request.setValue("Bearer different", forHTTPHeaderField: "Authorization")
        XCTAssertFalse(resume.matches(request, receipt: receipt, tailnet: false))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        receipt.confirmed += 1
        XCTAssertFalse(resume.matches(request, receipt: receipt, tailnet: false))
        receipt.confirmed = checkpoint
        receipt.etag = "\"new-version\""
        XCTAssertFalse(resume.matches(request, receipt: receipt, tailnet: false))
    }

    func testChangedObjectCannotReuseAReceiptOrAppendAResponse() throws {
        let stored = TransferReceipt(size: 10, sha256: "old", partSize: 5, confirmed: 5, etag: "\"old\"")
        var advertised = TransferReceipt(size: 10, sha256: "old", partSize: 4, etag: "\"old\"")
        XCTAssertTrue(stored.matchesDownload(advertised))
        advertised.size = 11
        XCTAssertFalse(stored.matchesDownload(advertised))
        advertised.size = 10
        advertised.sha256 = "changed"
        XCTAssertFalse(stored.matchesDownload(advertised))
        advertised.etag = "\"changed\""
        XCTAssertFalse(stored.matchesDownload(advertised))
        let changed = try response(206, headers: ["ETag": "\"changed\"", "Content-Range": "bytes 5-9/10"])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(changed, receipt: stored, end: 10, resumed: true)) {
            guard case DiskFailure.response(412) = $0 else { return XCTFail("Expected version mismatch, got \($0)") }
        }
    }

    func testOnlyExpectedHTTPResponsesCanAdvanceAnOffset() throws {
        var receipt = TransferReceipt(size: 10, sha256: "file", partSize: 5, confirmed: 5, etag: "\"file\"")
        let valid = try response(206, headers: ["ETag": "\"file\"", "Content-Range": "bytes 5-9/10"])
        XCTAssertNoThrow(try ResumableTransfers.validateDownloadResponse(valid, receipt: receipt, end: 10, resumed: false))
        let shifted = try response(206, headers: ["ETag": "\"file\"", "Content-Range": "bytes 7-9/10"])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(shifted, receipt: receipt, end: 10, resumed: false)) {
            guard case DiskFailure.rejected = $0 else { return XCTFail("Expected rejection, got \($0)") }
        }
        XCTAssertNoThrow(try ResumableTransfers.validateDownloadResponse(shifted, receipt: receipt, end: 10, resumed: true))
        let wrongSize = try response(206, headers: ["ETag": "\"file\"", "Content-Range": "bytes 5-9/11"])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(wrongSize, receipt: receipt, end: 10, resumed: true)) {
            guard case ResumableTransfers.DownloadPayloadError.invalidResume = $0 else {
                return XCTFail("Expected an invalid resume, got \($0)")
            }
        }
        let wrongMetadata = try response(206, headers: ["ETag": "\"file\"", "Content-Range": "bytes 5-9/10", "X-File-Size": "11"])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(wrongMetadata, receipt: receipt, end: 10, resumed: false))
        let invalidRange = try response(416, headers: ["ETag": "\"file\"", "Content-Range": "bytes */10"])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(invalidRange, receipt: receipt, end: 10, resumed: false)) {
            guard case DiskFailure.response(416) = $0 else { return XCTFail("Expected HTTP 416, got \($0)") }
        }
        let whole = try response(200, headers: ["ETag": "\"file\""])
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(whole, receipt: receipt, end: 10, resumed: false))
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(whole, receipt: receipt, end: 10, resumed: true)) {
            guard case ResumableTransfers.DownloadPayloadError.invalidResume = $0 else {
                return XCTFail("Expected an invalid resume, got \($0)")
            }
        }
        receipt.confirmed = 0
        XCTAssertThrowsError(try ResumableTransfers.validateDownloadResponse(whole, receipt: receipt, end: 5, resumed: false))
        XCTAssertNoThrow(try ResumableTransfers.validateDownloadResponse(whole, receipt: receipt, end: 10, resumed: false))
    }

    func testRecoveryTrimsUncommittedBytesAndRestartsIfCommittedBytesAreMissing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let partial = directory.appendingPathComponent("partial")
        let range = directory.appendingPathComponent("range")
        let ledger = try TransferLedger(directory)
        let id = "download"
        var receipt = TransferReceipt(size: 4, sha256: "file", partSize: 2, confirmed: 2, etag: "\"file\"")
        try ledger.write(id, receipt)
        try Data([1, 2, 99]).write(to: partial)
        try ResumableTransfers.recoverDownloadProgress(&receipt, at: partial)
        XCTAssertEqual(try Data(contentsOf: partial), Data([1, 2]))
        XCTAssertEqual(receipt.confirmed, 2)
        try Data([3]).write(to: range)
        XCTAssertThrowsError(try ResumableTransfers.prepareDownloadWrite(from: range, to: partial, start: 2, end: 4)) {
            guard case DiskFailure.rejected = $0 else { return XCTFail("Expected rejection, got \($0)") }
        }
        XCTAssertThrowsError(try ResumableTransfers.prepareDownloadWrite(from: range, to: partial, start: 2, end: 4, resumed: true)) {
            guard case ResumableTransfers.DownloadPayloadError.invalidResume = $0 else {
                return XCTFail("Expected an invalid resume, got \($0)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: partial), Data([1, 2]))
        try Data([3, 4]).write(to: range)
        try ResumableTransfers.prepareDownloadWrite(from: range, to: partial, start: 2, end: 4)
        XCTAssertEqual(try ledger.read(id)?.confirmed, 2)
        XCTAssertEqual(try Data(contentsOf: partial), Data([1, 2, 3, 4]))
        receipt = try XCTUnwrap(ledger.read(id))
        try ResumableTransfers.recoverDownloadProgress(&receipt, at: partial)
        XCTAssertEqual(try Data(contentsOf: partial), Data([1, 2]))
        try Data([1]).write(to: partial)
        try ResumableTransfers.recoverDownloadProgress(&receipt, at: partial)
        XCTAssertEqual(receipt.confirmed, 0)
        XCTAssertEqual(try Data(contentsOf: partial), Data())
    }

    private func response(_ status: Int, headers: [String: String]) throws -> HTTPURLResponse {
        let url = try XCTUnwrap(URL(string: "https://example.test/api/v2/file"))
        return try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
    }

    func testBackupsWaitForLastManualDownloadOnSameComputerOnly() throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/movie.mov"))
        let backup = DiskJob(id: "backup", name: "photo.jpg", asset: "asset")
        let upload = DiskJob(id: "upload", name: "file.bin")
        var download = DiskJob(id: "first", name: "movie.mov", downloadURL: url)
        var second = DiskJob(id: "second", name: "other.mov", downloadURL: url)
        func pending() -> Bool {
            Transfers.hasPriorityDownload(in: [backup, upload, download, second], computerID: nil)
        }
        XCTAssertTrue(pending())
        second.phase = DiskJob.stopped
        for phase in [DiskJob.waiting, "Подготовка файла", "Скачивание", "Ожидание сети", "Проверка файла"] {
            download.phase = phase
            XCTAssertTrue(pending(), phase)
        }
        for phase in [DiskJob.stopped, "Готово", "Ошибка", DiskJob.verificationInterrupted] {
            download.phase = phase
            XCTAssertFalse(pending(), phase)
        }
        second.phase = "Скачивание"
        XCTAssertTrue(pending())
        second.computerID = "another"
        XCTAssertFalse(pending())
        XCTAssertTrue(Transfers.hasPriorityDownload(in: [second], computerID: "another"))
        second.hiddenFromQueue = true
        XCTAssertFalse(Transfers.hasPriorityDownload(in: [second], computerID: "another"))
    }
}
