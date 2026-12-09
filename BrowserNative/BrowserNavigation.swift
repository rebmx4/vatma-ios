import UIKit
import WebKit

extension BrowserController {
    var currentPageIsLoading: Bool {
        currentRenderer.map { isPageLoading($0) } ?? false
    }

    var pageLoadProgress: Double {
        guard mode == "browse", let page = currentRenderer, page.isLoading else { return 0 }
        return page.estimatedProgress
    }

    func isPageLoading(_ page: WKWebView) -> Bool {
        page.isLoading || blocker.hasPendingLoad(in: page)
    }

    func pageLoadingDidChange(_ page: WKWebView, tabID: String) {
        guard renderers[tabID] === page, let index = model.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        model.tabs[index].loading = isPageLoading(page)
        if page === currentRenderer {
            updateDownloadCard()
            view.setNeedsLayout()
            publish()
        }
    }

    func refreshCurrentPage() {
        guard mode == "browse", !currentPageIsLoading,
              let url = try? AddressResolver.validated(model.active.url) else { return }
        let page = renderer(for: model.active)
        if page.reload() == nil { blocker.load(URLRequest(url: url), in: page) }
        pageLoadingDidChange(page, tabID: model.activeTabId)
    }

    func stopCurrentPageLoading() {
        guard mode == "browse", let page = currentRenderer, currentPageIsLoading else { return }
        continuity.failedNavigation(in: page, navigation: nil)
        blocker.cancelPendingLoad(in: page)
        page.stopLoading()
        pageLoadingDidChange(page, tabID: model.activeTabId)
    }

    func syncCurrentPageOnResume() {
        guard let page = currentRenderer else { return }
        pageLoadingDidChange(page, tabID: model.activeTabId)
        pageRecovery.checkVisiblePage()
    }

    func isAtPage(_ url: URL, in tab: BrowserTab) -> Bool {
        if tab.url == url.absoluteString { return true }
        guard let item = renderers[tab.id]?.backForwardList.currentItem, item.url.absoluteString == tab.url else { return false }
        return item.initialURL == url
    }

    func goToTabStart() throws {
        let tab = model.active
        guard mode == "browse", let target = startPageURL(for: tab) else { return }
        if let page = currentRenderer {
            if isAtPage(target, in: tab), tab.error == nil {
                if !isPageLoading(page) {
                    let scroll = page.scrollView
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: true)
                    expandShortcutToolbar()
                }
                return
            }
            let list = page.backForwardList
            if let item = (list.backList + list.forwardList).first(where: { $0.url == target || $0.initialURL == target }),
               let navigation = page.go(to: item) {
                currentNavigations[ObjectIdentifier(page)] = navigation
                shortcutToolbar = ShortcutToolbarScroll()
                changed()
                return
            }
        }
        try open(URLRequest(url: target))
    }
}

extension BrowserController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if webView === ui {
            let allowed = url.scheme == "http" && url.host == "127.0.0.1" && url.port == Int(server.port)
            decisionHandler(allowed ? .allow : .cancel)
            return
        }
        if ExternalLinkPolicy.isAppInstallationLink(url) {
            decisionHandler(.cancel); return
        }
        // Exporters also navigate a window to an object URL without an HTML download attribute.
        let blobExport = url.scheme?.lowercased() == "blob" && navigationAction.targetFrame?.isMainFrame != false
        if blobExport || (navigationAction.shouldPerformDownload && ["http", "https", "blob", "data"].contains(url.scheme?.lowercased() ?? "")) {
            if navigationAction.targetFrame?.isMainFrame == true {
                expectDownload(webView, url: url, knownNavigation: false)
            }
            decisionHandler(.download); return
        }
        // Web content may navigate its own subframes; the browser address accepts only HTTP(S).
        if navigationAction.targetFrame?.isMainFrame != false {
            if ExternalLinkPolicy.requiresConfirmation(url) {
                decisionHandler(.cancel)
                offerExternalLink(url, from: webView)
                return
            }
            guard url.absoluteString == "about:blank" || (try? AddressResolver.validated(url.absoluteString)) != nil else {
                nativeError = "This navigation requires an unsupported URL scheme."
                publish(); decisionHandler(.cancel); return
            }
            // A new window's destination must not change its opener's navigation state.
            if navigationAction.targetFrame?.isMainFrame == true {
                downloadTransitions.removeValue(forKey: ObjectIdentifier(webView))
                if navigationAction.navigationType == .formSubmitted, AddressResolver.isSearchResults(url),
                   let index = model.tabs.firstIndex(where: { renderers[$0.id] === webView }) {
                    model.tabs[index].searchStartURL = url.absoluteString
                    model.save()
                }
            }
        } else if !ExternalLinkPolicy.allowsSubframe(url) {
            decisionHandler(.cancel); return
        }
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if webView === ui {
            let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 0
            LocalUIServer.diagnostic("Navigation response: \(status), MIME=\(navigationResponse.response.mimeType ?? "nil"), displayable=\(navigationResponse.canShowMIMEType)")
            decisionHandler(.allow); return
        }
        LocalUIServer.diagnostic("Site response: status=\((navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 0), MIME=\(navigationResponse.response.mimeType ?? "nil")")
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let shouldDownload = !navigationResponse.canShowMIMEType || disposition.lowercased().hasPrefix("attachment")
        if navigationResponse.isForMainFrame {
            if shouldDownload, let url = navigationResponse.response.url {
                expectDownload(webView, url: url, knownNavigation: true)
            } else {
                let mime = navigationResponse.response.mimeType?.lowercased()
                inlinePDFURLs[ObjectIdentifier(webView)] = mime == "application/pdf" || mime == "application/x-pdf"
                    ? navigationResponse.response.url : nil
                inlineTextURLs[ObjectIdentifier(webView)] = Self.isDownloadableText(mime) ? navigationResponse.response.url : nil
            }
        }
        decisionHandler(shouldDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        guard webView !== ui else { download.cancel { _ in }; return }
        beginDownload(download, from: webView, mainFrame: navigationAction.targetFrame?.isMainFrame == true,
                      url: navigationAction.request.url)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard webView !== ui else { download.cancel { _ in }; return }
        beginDownload(download, from: webView, mainFrame: navigationResponse.isForMainFrame,
                      url: navigationResponse.response.url)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView !== ui else { return }
        continuity.beganNavigation(in: webView, navigation: navigation)
        if currentRenderer === webView { expandShortcutToolbar() }
        let key = ObjectIdentifier(webView)
        if let id = renderers.first(where: { $0.value === webView })?.key { invalidatePreview(for: id) }
        media.invalidate(webView)
        if let navigation { currentNavigations[key] = navigation }
        if var transition = downloadTransitions[key] {
            let startedID = navigation.map { String(describing: ObjectIdentifier($0)) }
            if transition.transferred || (transition.navigationID != nil && transition.navigationID != startedID) {
                downloadTransitions.removeValue(forKey: key)
            }
            else if transition.navigationID == nil {
                transition.navigationID = startedID
                downloadTransitions[key] = transition
            }
        }
        update(webView)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard webView !== ui else { return }
        update(webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView !== ui else { return }
        continuity.committedNavigation(in: webView)
        pageTranslation.invalidate(webView)
        media.setPageVisible(webView, visible: !webView.isHidden || (panel == "media" && webView === currentRenderer), force: true)
        update(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === ui {
            uiStartup.navigationFinished(navigation)
            reportPageDiagnostics("Navigation finished")
            publish()
        } else {
            reportPageDiagnostics("Site navigation finished", webView: webView)
            media.setPageVisible(webView, visible: !webView.isHidden || (panel == "media" && webView === currentRenderer), force: true)
            downloadTransitions.removeValue(forKey: ObjectIdentifier(webView))
            update(webView, loading: false)
            continuity.finishedNavigation(in: webView, navigation: navigation)
            recordHistory(for: webView)
            pageTranslation.didFinish(webView)
            let finishedURL = webView.url
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self, weak webView] in
                guard let self, let webView, webView === self.currentRenderer,
                      webView.url == finishedURL, !webView.isLoading else { return }
                self.captureCurrentPreview {}
            }
            BrowserSiteResource.metadata(in: webView) { [weak self, weak webView] metadata in
                guard let self, let webView, webView.url == finishedURL,
                      let id = self.renderers.first(where: { $0.value === webView })?.key,
                      let index = self.model.tabs.firstIndex(where: { $0.id == id }) else { return }
                let icons = (metadata["iconCandidates"] as? [String] ?? []) + (metadata["faviconCandidates"] as? [String] ?? [])
                self.model.tabs[index].iconUrl = icons.first ?? ""
                if let name = metadata["siteName"] as? String, !name.isEmpty { self.model.tabs[index].siteName = name }
                self.model.history.updateMetadata(for: self.model.tabs[index])
                self.model.save(); self.publish()
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation: navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation: navigation, error: error)
    }

    private func navigationFailed(_ webView: WKWebView, navigation: WKNavigation?, error: Error) {
        let failure = error as NSError
        if webView === ui {
            uiStartup.navigationFailed(navigation, error: failure)
            return
        }
        if !isPrivateRenderer(webView) {
            LocalUIServer.diagnostic("Site navigation failed: \(failure.domain) \(failure.code), host=\(webView.url?.host ?? "nil")")
        }
        let key = ObjectIdentifier(webView)
        let navigationID = navigation.map { String(describing: ObjectIdentifier($0)) }
        let failingURL = (failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString
            ?? failure.userInfo[NSURLErrorFailingURLStringErrorKey] as? String
        if var transition = downloadTransitions[key],
           transition.isExpectedInterruption(failure, navigationID: navigationID, failingURL: failingURL) {
            if transition.navigationID == nil { transition.navigationID = navigationID; downloadTransitions[key] = transition }
            if !transition.transferred { finishDownloadNavigation(transition.tabID) }
            return
        }
        // A superseded navigation must not overwrite the new navigation's loading/error state.
        if let current = currentNavigations[key], let navigation, current !== navigation { return }
        continuity.failedNavigation(in: webView, navigation: navigation)
        let cancelled = failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled
        update(webView, error: cancelled ? nil : error.localizedDescription, loading: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === ui { uiStartup.processDidTerminate() }
        else {
            continuity.siteProcessEnded(webView)
            pageTranslation.invalidate(webView)
            media.invalidate(webView)
            update(webView, error: BrowserPageRecovery.terminatedMessage, loading: false)
            pageRecovery.processEnded(webView)
        }
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil); return
        }
        guard webView !== ui, let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let host = challenge.protectionSpace.host
        guard SiteTrust.allowsBundledRoots(for: host) else {
            completionHandler(.performDefaultHandling, nil); return
        }
        let trusted = SiteTrust.evaluate(trust, for: host)
        if !isPrivateRenderer(webView) {
            LocalUIServer.diagnostic("Site TLS trust: host=\(challenge.protectionSpace.host), trusted=\(trusted)")
        }
        guard trusted else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView !== ui, navigationAction.targetFrame == nil else { return nil }
        do {
            return try createSiteWindow(from: webView, configuration: configuration, url: navigationAction.request.url)
        } catch { nativeError = error.localizedDescription; publish() }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard webView !== ui, let id = renderers.first(where: { $0.value === webView })?.key else { return }
        try? closeTabs([id], allowBackgroundWorkspace: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard webView === currentRenderer, mode == "browse", presentedViewController == nil else { completionHandler(); return }
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard webView === currentRenderer, mode == "browse", presentedViewController == nil else { completionHandler(false); return }
        let alert = UIAlertController(title: webView.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard webView === currentRenderer, mode == "browse", presentedViewController == nil else { completionHandler(nil); return }
        let alert = UIAlertController(title: webView.url?.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
        present(alert, animated: true)
    }
}
