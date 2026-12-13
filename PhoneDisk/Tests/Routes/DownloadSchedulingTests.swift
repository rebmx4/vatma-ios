import XCTest
@testable import PhoneDisk

final class DownloadSchedulingTests: XCTestCase {
    private let size: Int64 = 268_713_087
    private let checkpoint: Int64 = 67_108_864

    func testOneBackgroundRequestForTheWholeLANFile() {
        var receipt = TransferReceipt(size: size, sha256: "version", partSize: checkpoint)
        ResumableTransfers.planDownload(&receipt, tailnet: false)
        XCTAssertEqual(ResumableTransfers.downloadRange(receipt, tailnet: false), "bytes=0-")
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false), size)
        XCTAssertEqual(ResumableTransfers.downloadEnd(receipt, tailnet: false, legacy: true), checkpoint)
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
