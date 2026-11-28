import UIKit
import WebKit
import Photos
import UniformTypeIdentifiers

extension BrowserController {
    static func isDownloadableText(_ mime: String?) -> Bool {
        guard let mime, !["text/html", "application/xhtml+xml"].contains(mime) else { return false }
        return mime.hasPrefix("text/") || UTType(mimeType: mime)?.conforms(to: .text) == true ||
            ["application/msword", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"].contains(mime)
    }

    func configureDocumentDownload() {
        documentDownload.isHidden = true
        documentDownload.layer.cornerRadius = 25
        documentDownload.layer.cornerCurve = .continuous
        documentDownload.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        documentDownload.layer.borderWidth = 0.6
        documentDownload.clipsToBounds = true
        documentDownloadButton.frame = CGRect(x: 0, y: 0, width: 50, height: 50)
        documentDownloadButton.accessibilityIdentifier = "download-document"
        documentDownloadButton.configuration = .plain()
        documentDownloadButton.configuration?.image = UIImage(systemName: "arrow.down.to.line")
        documentDownloadButton.configuration?.baseForegroundColor = .label
        documentDownloadButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Task {
                do { try await self.downloadCurrentAddress() }
                catch { self.showDownloadFeedback(error.localizedDescription) }
            }
        }, for: .touchUpInside)
        documentDownload.contentView.addSubview(documentDownloadButton)
    }

    func refreshDocumentDownload() {
        guard mode == "browse", panel == nil, addressEditingTabID == nil, !model.active.loading,
              let page = currentRenderer, let url = page.url else {
            documentDownload.isHidden = true
            return
        }
        let pdf = pdfDownloadURL(for: page) != nil
        documentDownload.isHidden = !pdf && inlineTextURLs[ObjectIdentifier(page)] != url
        if !documentDownload.isHidden {
            documentDownloadButton.accessibilityLabel = pdf ? (downloadLabels["downloadPDF"] ?? "Download PDF")
                : (downloadLabels["save"] ?? "Download")
        }
    }

    static func googleDocsPDFExport(_ url: URL) -> URL? {
        guard url.scheme == "https", url.host == "docs.google.com", url.user == nil, url.password == nil,
              (url.port == nil || url.port == 443),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        guard path.first == "document" else { return nil }
        let hasAccount = path.count >= 3 && path[1] == "u" && path[2].range(of: #"^[0-9]+$"#, options: .regularExpression) != nil
        let marker = hasAccount ? 3 : 1
        guard (path.count == marker + 2 || path.count == marker + 3),
              path[marker] == "d",
              path[marker + 1].range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              (path.count == marker + 2 || ["edit", "mobilebasic", "preview", "view", "export"].contains(path.last ?? "")) else { return nil }
        parts.path = "/" + path.prefix(marker + 2).joined(separator: "/") + "/export"
        parts.queryItems = (parts.queryItems ?? []).filter { ["resourcekey", "authuser"].contains($0.name) }
            + [URLQueryItem(name: "format", value: "pdf")]
        parts.fragment = nil
        return parts.url
    }

    func pdfDownloadURL(for page: WKWebView) -> URL? {
        guard let url = page.url, ["http", "https"].contains(url.scheme ?? "") else { return nil }
        if inlinePDFURLs[ObjectIdentifier(page)] == url { return url }
        return Self.googleDocsPDFExport(url)
    }

    func downloadCurrentAddress() async throws {
        guard mode == "browse", let page = currentRenderer, let url = page.url,
              ["http", "https"].contains(url.scheme ?? "") else {
            throw BrowserFailure.invalid("Open a web address before downloading.")
        }
        if let pdf = pdfDownloadURL(for: page) {
            await downloads.start(pdf, in: page, tabID: model.activeTabId, requiresPDF: true)
        } else {
            await downloads.start(url, in: page, tabID: model.activeTabId)
        }
    }

    func confirmDownloadInFiles(_ id: String) throws {
        let file = try downloads.fileURL(id: id)
        let location = UIDevice.current.userInterfaceIdiom == .pad ? "onIPad" : "onIPhone"
        let labels = downloadLabels
        let device = labels[location] ?? (location == "onIPad" ? "On My iPad" : "On My iPhone")
        // Downloads already live in the Documents directory exposed to Files.
        let path = "\(device) › ATMA › \(file.deletingLastPathComponent().lastPathComponent)"
        showDownloadFeedback(labels["savedFiles"] ?? "Saved to Files", detail: "\(path)\n\(file.lastPathComponent)")
    }

    func saveDownloadToPhotos(_ id: String) async throws {
        let file = try downloads.fileURL(id: id)
        let type = UTType(filenameExtension: file.pathExtension)
        let resource: PHAssetResourceType
        if type?.conforms(to: .image) == true { resource = .photo }
        else if type?.conforms(to: .movie) == true { resource = .video }
        else { throw BrowserFailure.invalid("Unsupported Photos format.") }
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
            throw BrowserFailure.invalid("Разрешите ATMA добавлять файлы в «Фото» в настройках iOS.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: resource, fileURL: file, options: nil)
        }
    }

    func expectDownload(_ webView: WKWebView, url: URL, knownNavigation: Bool) {
        guard let tabID = renderers.first(where: { $0.value === webView })?.key else { return }
        let key = ObjectIdentifier(webView)
        let navigationID = knownNavigation ? currentNavigations[key].map { String(describing: ObjectIdentifier($0)) } : nil
        downloadTransitions[key] = DownloadNavigationTransition(tabID: tabID, url: url.absoluteString, navigationID: navigationID)
    }

    func beginDownload(_ download: WKDownload, from webView: WKWebView, mainFrame: Bool, url: URL?) {
        guard let tabID = renderers.first(where: { $0.value === webView })?.key else {
            download.cancel { _ in }; return
        }
        if mainFrame {
            let key = ObjectIdentifier(webView)
            // A newer navigation may already have replaced this download's provisional load.
            if var transition = downloadTransitions[key], transition.url == url?.absoluteString {
                transition.transferred = true
                downloadTransitions[key] = transition
                finishDownloadNavigation(tabID)
            }
        }
        downloads.attach(download, tabID: tabID, page: webView)
    }

    func finishDownloadNavigation(_ tabID: String) {
        guard let index = model.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        model.tabs[index].finishNavigationForDownload()
        model.save(); publish()
    }

    func cleanupNavigation(for webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        currentNavigations.removeValue(forKey: key)
        inlinePDFURLs.removeValue(forKey: key)
        inlineTextURLs.removeValue(forKey: key)
        downloadTransitions.removeValue(forKey: key)
    }
}
