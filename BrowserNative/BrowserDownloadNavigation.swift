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

    func configureDocumentControls(in viewport: UIView) {
        configureDocumentButton(documentDownloadButton, in: documentDownload, size: 50, symbol: "arrow.down.to.line")
        configureDocumentButton(documentCloseButton, in: documentClose, size: 44, symbol: "xmark")
        documentDownloadButton.accessibilityIdentifier = "download-document"
        documentCloseButton.accessibilityIdentifier = "close-document"
        documentDownloadButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Task {
                do { try await self.downloadCurrentAddress() }
                catch { self.showDownloadFeedback(error.localizedDescription) }
            }
        }, for: .touchUpInside)
        documentCloseButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            do { try self.dismissInlineDocument() }
            catch { self.showDownloadFeedback(error.localizedDescription) }
        }, for: .touchUpInside)
        viewport.addSubview(documentDownload)
        viewport.addSubview(documentClose)
    }

    func layoutDocumentControls(in frame: CGRect) {
        // The download control stays aligned with Home in regular and saved-site chrome.
        let sideInset: CGFloat = frame.width >= 700 ? 35 : 17
        let homeX = webApp ? frame.width - 33.5 : frame.midX + (min(580, frame.width - 2 * sideInset) - 12) / 12
        documentDownload.frame = CGRect(x: homeX - 25, y: frame.maxY - currentFooterHeight - 58, width: 50, height: 50)
        documentClose.frame = CGRect(x: frame.maxX - 56, y: frame.minY + 10, width: 44, height: 44)
    }

    private func configureDocumentButton(_ button: UIButton, in control: UIVisualEffectView, size: CGFloat, symbol: String) {
        control.isHidden = true
        control.layer.cornerRadius = size / 2
        control.layer.cornerCurve = .continuous
        control.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        control.layer.borderWidth = 0.6
        control.clipsToBounds = true
        button.frame = CGRect(x: 0, y: 0, width: size, height: size)
        button.configuration = .plain()
        button.configuration?.image = UIImage(systemName: symbol)
        button.configuration?.baseForegroundColor = .label
        control.contentView.addSubview(button)
    }

    func refreshDocumentControls() {
        guard mode == "browse", panel == nil, addressEditingTabID == nil,
              let page = currentRenderer, let url = page.url else {
            documentDownload.isHidden = true
            documentClose.isHidden = true
            return
        }
        let text = Self.sameDocument(inlineTextURLs[ObjectIdentifier(page)], url)
        let pdf = pdfDownloadURL(for: page) != nil
        documentDownload.isHidden = model.active.loading || !(pdf || text)
        documentClose.isHidden = !isInlineDocument(page, url: url)
        documentCloseButton.accessibilityLabel = downloadLabels["closeDocument"] ?? "Close document"
        if !documentDownload.isHidden {
            documentDownloadButton.accessibilityLabel = pdf ? (downloadLabels["downloadPDF"] ?? "Download PDF")
                : (downloadLabels["save"] ?? "Download")
        }
    }

    private static func sameDocument(_ first: URL?, _ second: URL) -> Bool {
        guard let first else { return false }
        if first == second { return true }
        var left = URLComponents(url: first, resolvingAgainstBaseURL: false)
        var right = URLComponents(url: second, resolvingAgainstBaseURL: false)
        left?.fragment = nil
        right?.fragment = nil
        return left != nil && left == right
    }

    private func isInlineDocument(_ page: WKWebView, url: URL) -> Bool {
        let key = ObjectIdentifier(page)
        return Self.sameDocument(inlinePDFURLs[key], url) || Self.sameDocument(inlineTextURLs[key], url)
            || (["http", "https"].contains(url.scheme ?? "") && url.pathExtension.lowercased() == "pdf")
    }

    func dismissInlineDocument() throws {
        guard mode == "browse", panel == nil, let page = currentRenderer, let url = page.url,
              isInlineDocument(page, url: url) else { return }
        // A site may first open an about:blank popup or add fragment-only history entries.
        let previous = page.backForwardList.backList.last {
            ["http", "https"].contains($0.url.scheme ?? "") && !Self.sameDocument($0.url, url)
        }
        if let previous, page.go(to: previous) != nil { return }
        try closeTabs([model.activeTabId], showDesktopWithoutOpener: true)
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
        if Self.sameDocument(inlinePDFURLs[ObjectIdentifier(page)], url) { return url }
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
