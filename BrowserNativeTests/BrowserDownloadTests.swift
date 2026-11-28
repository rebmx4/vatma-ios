import XCTest
import UIKit
@testable import ATMA

final class BrowserDownloadTests: XCTestCase {
    @MainActor
    func testInlinePDFCloseReturnsToTheWebsiteAndItsOpener() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let controller = fixture.controller
        let server = try documentServer()
        defer { server.stop() }
        let root = try await server.start()
        _ = try await fixture.rpc("shortcut/open", body: [
            "url": root.appendingPathComponent("a").absoluteString, "shortcutId": "document-source"
        ])
        let page = try XCTUnwrap(controller.currentRenderer)
        let tabID = controller.model.activeTabId
        try await fixture.wait("document.title === 'Page-a'", in: page)
        XCTAssertTrue(controller.documentClose.isHidden)

        _ = try await fixture.script("document.getElementById('document').click(); return true;", in: page)
        try await waitForInlinePDF(controller)
        XCTAssertEqual(controller.documentCloseButton.accessibilityIdentifier, "close-document")
        controller.documentCloseButton.sendActions(for: .touchUpInside)
        try await fixture.wait("location.pathname === '/a' && document.title === 'Page-a'", in: page)
        XCTAssertTrue(controller.currentRenderer === page)

        let url = root.appendingPathComponent("inline.pdf")
        let popup = try controller.createSiteWindow(from: page, configuration: page.configuration, url: url)
        popup.load(URLRequest(url: url))
        try await waitForInlinePDF(controller)
        XCTAssertNotEqual(controller.model.activeTabId, tabID)
        controller.documentCloseButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(controller.model.activeTabId, tabID)
        XCTAssertTrue(controller.currentRenderer === page)
        XCTAssertEqual(controller.model.tabs.map(\.id), [tabID])
    }

    @MainActor
    func testInlinePDFCloseWithoutHistoryShowsDesktopAndShortcutCanReopen() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let controller = fixture.controller
        let server = try documentServer()
        defer { server.stop() }
        let root = try await server.start()
        let request = ["url": root.appendingPathComponent("inline.pdf").absoluteString, "shortcutId": "document"]
        _ = try await fixture.rpc("shortcut/open", body: request)
        try await waitForInlinePDF(controller)
        let documentTab = controller.model.activeTabId
        XCTAssertFalse(controller.currentRenderer?.canGoBack ?? true)
        controller.documentCloseButton.sendActions(for: .touchUpInside)
        try await fixture.wait("document.body.dataset.surface === 'home'", in: controller.ui)
        XCTAssertFalse(controller.model.tabs.contains { $0.id == documentTab })
        XCTAssertTrue(controller.documentClose.isHidden)

        _ = try await fixture.rpc("shortcut/open", body: request)
        try await waitForInlinePDF(controller)
        XCTAssertNotEqual(controller.model.activeTabId, documentTab)
        XCTAssertEqual(controller.model.active.shortcutId, "document")
    }

    @MainActor
    private func documentServer() throws -> BrowserRenderingFixtureServer {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            context.cgContext.fill(CGRect(x: 20, y: 20, width: 40, height: 40))
        }
        return try BrowserRenderingFixtureServer(resources: [
            "/a": Data("""
                <!doctype html><title>Page-a</title>
                <a id="document" href="/inline.pdf">PDF</a>
                """.utf8),
            "/inline.pdf": pdf
        ])
    }

    @MainActor
    private func waitForInlinePDF(_ controller: BrowserController) async throws {
        for _ in 0..<150 {
            if !controller.documentClose.isHidden, !controller.documentDownload.isHidden,
               controller.currentRenderer?.url?.pathExtension == "pdf" { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw BrowserFailure.invalid("Timed out waiting for the inline PDF controls.")
    }

    @MainActor
    func testGoogleDocsMobileViewExportsPDFInTheSameAccount() throws {
        let view = try XCTUnwrap(URL(string: "https://docs.google.com/document/u/0/d/Document-ID/mobilebasic?resourcekey=key&tab=t.0#heading"))
        let export = try XCTUnwrap(BrowserController.googleDocsPDFExport(view))
        XCTAssertEqual(export.absoluteString, "https://docs.google.com/document/u/0/d/Document-ID/export?resourcekey=key&format=pdf")
        let unrelated = try XCTUnwrap(URL(string: "https://docs.google.com.example.org/document/d/Document-ID/edit"))
        XCTAssertNil(BrowserController.googleDocsPDFExport(unrelated))
        let unpublishedExport = try XCTUnwrap(URL(string: "https://docs.google.com/document/d/e/Published-ID/pub"))
        XCTAssertNil(BrowserController.googleDocsPDFExport(unpublishedExport))
    }

    @MainActor
    func testInlineDocumentButtonRecognizesTextButExcludesWebPages() {
        XCTAssertTrue(BrowserController.isDownloadableText("text/plain"))
        XCTAssertTrue(BrowserController.isDownloadableText("text/csv"))
        XCTAssertTrue(BrowserController.isDownloadableText("application/vnd.openxmlformats-officedocument.wordprocessingml.document"))
        XCTAssertFalse(BrowserController.isDownloadableText("text/html"))
        XCTAssertFalse(BrowserController.isDownloadableText("application/xhtml+xml"))
        XCTAssertFalse(BrowserController.isDownloadableText("image/png"))
    }

    @MainActor
    private func pending(_ service: DownloadService) async throws -> DownloadService.Transfer {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if let task = service.tasks.first(where: { $0.status == "confirm" }) { return task }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw BrowserFailure.invalid("Timed out waiting for a download confirmation.")
    }

    @MainActor
    func testDownloadingCurrentAddressLeavesItsTabOpenAndPreservesFileBytes() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        _ = try await fixture.start()
        let resource = "atma-download-" + UUID().uuidString + ".html"
        let body = Data("<!doctype html><title>Download sample</title><p>Keep this tab open.</p>".utf8)
        let server = try BrowserRenderingFixtureServer(resources: ["/" + resource: body])
        defer { server.stop() }
        let url = try await server.start().appendingPathComponent(resource)
        _ = try await fixture.rpc("open", body: ["url": url.absoluteString])
        let page = try XCTUnwrap(fixture.controller.currentRenderer)
        try await fixture.wait("document.title === 'Download sample'", in: page)
        let service = fixture.controller.downloads
        _ = try await fixture.rpc("download-current")
        let initial = try await pending(service)
        XCTAssertEqual(initial.expected, Int64(body.count))
        XCTAssertEqual(initial.name, resource)
        XCTAssertFalse(try (service.list()["files"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == resource })
        _ = try await fixture.rpc("download/cancel", body: ["id":initial.id])
        XCTAssertEqual(initial.status, "cancelled")
        _ = try await fixture.rpc("download/retry", body: ["id":initial.id])
        let retry = try await pending(service)
        let previousCompletion = service.completionVersion
        _ = try await fixture.rpc("download/confirm", body: ["id":retry.id])
        let deadline = Date().addingTimeInterval(12)
        while service.completionVersion == previousCompletion && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThan(service.completionVersion, previousCompletion)
        let files = try XCTUnwrap(service.list()["files"] as? [[String: Any]])
        let file = try XCTUnwrap(files.first { $0["name"] as? String == resource })
        let id = try XCTUnwrap(file["id"] as? String)
        let saved = try service.fileURL(id: id)
        defer { try? FileManager.default.removeItem(at: saved) }
        XCTAssertEqual(try Data(contentsOf: saved), body)
        XCTAssertTrue(fixture.controller.currentRenderer === page)
        XCTAssertEqual(page.url, url)
        XCTAssertEqual(service.notice?.fileID, id)
        _ = try await fixture.rpc("panel", body: ["panel":"files"])
        _ = try await fixture.rpc("file/delete", body: ["fileId":id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
    }

    func testDownloadTerminalStatePreservesTabMetadata() {
        var tab = BrowserTab(profileId: "profile")
        tab.url = "https://a.test/file"; tab.title = "Attachment"
        tab.loading = true; tab.error = "interrupted provisional navigation"
        let id = tab.id
        tab.finishNavigationForDownload()
        XCTAssertFalse(tab.loading)
        XCTAssertNil(tab.error)
        XCTAssertEqual(tab.id, id)
        XCTAssertEqual(tab.profileId, "profile")
        XCTAssertEqual(tab.url, "https://a.test/file")
        XCTAssertEqual(tab.title, "Attachment")
    }

    @MainActor
    func testNavigatingToGeneratedFileDownloadsBytesWithoutReplacingThePage() async throws {
        let fixture = try BrowserControllerFixture()
        defer { fixture.close() }
        let root = try await fixture.start()
        let page = try await fixture.open(root)
        let pageURL = page.url
        let contents = UUID().uuidString
        let service = fixture.controller.downloads
        let previousVersion = service.completionVersion
        let previous = try XCTUnwrap(service.list()["files"] as? [[String: Any]])
        let oldIDs = Set(previous.compactMap { $0["id"] as? String })
        _ = try await fixture.script("""
            const url = URL.createObjectURL(new Blob([contents], {type:'application/octet-stream'}));
            setTimeout(() => location.assign(url), 0);
            return true;
            """, in: page, arguments: ["contents": contents])
        let task = try await pending(service)
        service.confirm(task.id)
        let deadline = Date().addingTimeInterval(12)
        while service.completionVersion == previousVersion && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let rows = try XCTUnwrap(service.list()["files"] as? [[String: Any]])
        let ids = rows.compactMap { $0["id"] as? String }.filter { !oldIDs.contains($0) }
        XCTAssertEqual(ids.count, 1)
        let savedURL = try service.fileURL(id: XCTUnwrap(ids.first))
        defer { try? FileManager.default.removeItem(at: savedURL) }
        XCTAssertEqual(try Data(contentsOf: savedURL), Data(contents.utf8))
        XCTAssertEqual(page.url, pageURL)
    }

    @MainActor
    func testRepeatedDownloadsKeepBothFilesAndLargeVideoCanBeSavedToPhotos() throws {
        let service = DownloadService()
        let name = "ATMA-" + UUID().uuidString + ".mp4"
        let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: first); try? FileManager.default.removeItem(at: second) }
        let large = Data(repeating: 42, count: 8 * 1024 * 1024 + 1)
        try large.write(to: first)
        try Data([1, 2, 3]).write(to: second)
        let saved = try service.publishFile(first, suggestedFilename: name)
        defer { try? FileManager.default.removeItem(at: saved) }
        let duplicate = try service.publishFile(second, suggestedFilename: name)
        defer { try? FileManager.default.removeItem(at: duplicate) }
        XCTAssertNotEqual(saved, duplicate)
        XCTAssertEqual(try Data(contentsOf: saved), large)
        XCTAssertEqual(try Data(contentsOf: duplicate), Data([1, 2, 3]))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: saved.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: duplicate.path)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_750_000_000)], ofItemAtPath: duplicate.path)
        let rows = try XCTUnwrap(service.list()["files"] as? [[String: Any]])
        let names = Set([saved.lastPathComponent, duplicate.lastPathComponent])
        let copies = rows.filter { names.contains($0["name"] as? String ?? "") }
        XCTAssertEqual(copies.compactMap { $0["name"] as? String }, [duplicate.lastPathComponent, saved.lastPathComponent])
        let id = try XCTUnwrap(rows.first { $0["name"] as? String == name }?["id"] as? String)
        let duplicateID = try XCTUnwrap(copies.first?["id"] as? String)
        XCTAssertEqual(try service.fileURL(id: duplicateID), duplicate)
        let preview = try service.preview(id: id)
        XCTAssertNil(preview["base64"])
        XCTAssertEqual(preview["canSaveToPhotos"] as? Bool, true)
    }

    func testOnlyExpectedNavigationPolicyInterruptionIsSuppressed() {
        let transition = DownloadNavigationTransition(tabID: "tab", url: "https://a.test/file", navigationID: "nav-1")
        let interruption = NSError(domain: "WebKitErrorDomain", code: 102)
        XCTAssertTrue(transition.isExpectedInterruption(interruption, navigationID: "nav-1", failingURL: nil))
        XCTAssertFalse(transition.isExpectedInterruption(interruption, navigationID: "nav-2", failingURL: transition.url))
        XCTAssertFalse(transition.isExpectedInterruption(NSError(domain: "other", code: 102), navigationID: "nav-1", failingURL: nil))
        XCTAssertFalse(transition.isExpectedInterruption(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet), navigationID: "nav-1", failingURL: nil))
    }

    func testActionDownloadBeforeNavigationStartRequiresExactFailingURL() {
        let transition = DownloadNavigationTransition(tabID: "tab", url: "https://a.test/file", navigationID: nil)
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        XCTAssertTrue(transition.isExpectedInterruption(cancelled, navigationID: "new-nav", failingURL: transition.url))
        XCTAssertFalse(transition.isExpectedInterruption(cancelled, navigationID: "new-nav", failingURL: "https://b.test/file"))
        XCTAssertFalse(transition.isExpectedInterruption(cancelled, navigationID: nil, failingURL: nil))
    }

    func testUnicodeFilenameAndCollisionSuffixFitByteBudget() {
        let suffix = "12345678-1234-1234-1234-123456789ABC"
        for stem in [String(repeating: "я", count: 300), String(repeating: "👩🏽‍💻", count: 100)] {
            let original = stem + ".mp4"
            let ordinary = DownloadFilename.make(original)
            let collision = DownloadFilename.make(original, suffix: suffix)
            XCTAssertLessThanOrEqual(ordinary.utf8.count, DownloadFilename.maximumBytes)
            XCTAssertLessThanOrEqual(collision.utf8.count, DownloadFilename.maximumBytes)
            XCTAssertTrue(collision.hasSuffix("-" + suffix + ".mp4"))
            XCTAssertTrue(ordinary.hasSuffix(".mp4"))
        }
        XCTAssertLessThanOrEqual(DownloadFilename.make("name." + String(repeating: "界", count: 200), suffix: suffix).utf8.count,
                                 DownloadFilename.maximumBytes)
    }

    func testFilenameCannotAddPathOrHiddenComponents() {
        XCTAssertEqual(DownloadFilename.make("../../.hidden"), "download")
        XCTAssertEqual(DownloadFilename.make("/folder/report.txt"), "report.txt")
        XCTAssertFalse(DownloadFilename.make("a\\b.txt").contains("\\"))
    }
}
