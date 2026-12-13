import Foundation
import WebKit
import AVFoundation
import MediaPlayer
import UIKit

private final class BrowserRemoteAvailability: @unchecked Sendable {
    struct State: Sendable {
        var hasMedia = false
        var canSeek = false
        var generation = 0
    }
    private let lock = NSLock()
    private var value = State()
    func read() -> State { lock.withLock { value } }
    func update(_ state: State) { lock.withLock { value = state } }
}

@MainActor
final class BrowserMediaController: NSObject, WKScriptMessageHandler {
    private var bindings: [ObjectIdentifier: BrowserMediaBinding] = [:]
    private weak var owner: WKWebView?
    private var snapshot: [String: Any] = ["available": false]
    private var generation = 0
    private var interruptedGeneration: Int?
    private var pendingPlayGeneration: Int?
    private let remoteAvailability = BrowserRemoteAvailability()
    var didChange: (() -> Void)?
    var isActive: ((WKWebView) -> Bool)?
    var didTrace: ((WKWebView, UUID, [String]) -> Void)?
    var checkPageAfterPresentation: ((WKWebView) -> Void)?
    private static let pageTraceEvents: Set<String> = [
        "presentation-fullscreen", "presentation-pip", "presentation-inline",
        "pip-seek-web", "pip-seek-site", "pip-seeked",
        "pip-request-timeout", "pip-request-rejected", "pip-element-detached", "fullscreen-handoff-expired",
    ]
    private static let pipTraceEvents: Set<String> = [
        "pip-entry-event", "pip-leave-event", "pip-mode-pending", "pip-stale-reference",
        "pip-source-changed", "pip-guard-pause", "pip-target-available", "pip-target-blocked",
        "pip-target-hidden", "pip-target-active", "pip-target-unsupported",
        "pip-mode-conflict", "pip-mode-reconciled", "pip-request-coalesced",
        "pip-transition-pause", "pip-play-blocked",
        "pip-inline-return", "pip-fullscreen-stale", "pip-transfer-settled",
        "pip-transfer-wait", "pip-pause-event", "pip-native-play",
    ]
    private var observers: [NSObjectProtocol] = []
    var state: [String: Any] {
        var value = snapshot
        value["backgroundEnabled"] = BrowserPageScripts.backgroundEnabled
        value["ownerTabId"] = owner.flatMap { bindings[ObjectIdentifier($0)]?.tabID } as Any? ?? NSNull()
        return value
    }

    override init() {
        super.init()
        // Leave activation to WebKit until the user presses Play or iOS allows resumption.
        do { try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
        catch { snapshot["error"] = error.localizedDescription }
        installRemoteControls(); observeAudioLifecycle()
    }

    convenience init(browser: BrowserController) {
        self.init()
        isActive = { [weak browser] in browser?.currentRenderer === $0 }
        didChange = { [weak browser] in browser?.publish() }
        checkPageAfterPresentation = { [weak browser] view in
            guard let browser, browser.currentRenderer === view else { return }
            browser.pageRecovery.checkVisiblePage()
        }
        didTrace = { [weak browser] view, id, events in
            guard let browser, !browser.isPrivateRenderer(view) else { return }
            browser.uiStartup.recordMediaDiagnostics(id: id, events: events)
        }
    }

    func register(_ view: WKWebView, tab: BrowserTab) {
        bindings[ObjectIdentifier(view)] = BrowserMediaBinding(view, tab)
        view.configuration.userContentController.add(self, contentWorld: .page, name: "atmaMedia")
    }

    func unregister(_ view: WKWebView) {
        if owner === view { tracePresentation("native-unregister-close") }
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.closeAllMediaPresentations(completionHandler: nil)
        invalidate(view)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "atmaMedia", contentWorld: .page)
        bindings.removeValue(forKey: ObjectIdentifier(view)); BrowserPageScripts.forget(view)
    }

    func invalidate(_ view: WKWebView) {
        bindings[ObjectIdentifier(view)]?.invalidate()
        guard owner === view else { return }
        generation += 1; owner = nil; snapshot = ["available": false]
        interruptedGeneration = nil; pendingPlayGeneration = nil
        updateRemote(); didChange?()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let view = message.webView,
              bindings[ObjectIdentifier(view)]?.view === view, let page = view.url,
              BrowserMediaPolicy.matches(page: page, scheme: message.frameInfo.securityOrigin.protocol,
                                         host: message.frameInfo.securityOrigin.host, port: message.frameInfo.securityOrigin.port),
              let body = message.body as? [String: Any], body["version"] as? Int == 1 else { return }
        let isCurrentPage = isActive?(view) == true
        guard owner === view || isCurrentPage else { return }
        // Diagnostic-only messages must never claim a player, replace its snapshot or trigger recovery.
        if body["pipTrace"] != nil {
            guard body.count == 2, let event = body["pipTrace"] as? String,
                  Self.pipTraceEvents.contains(event) else { return }
            recordTrace(event, from: view)
            return
        }
        guard let value = try? BrowserMediaPolicy.snapshot(body) else { return }
        if let event = body["mediaEvent"] as? String, Self.pageTraceEvents.contains(event) {
            recordTrace(event, from: view)
        }
        bindings[ObjectIdentifier(view)]?.observe(value, event: body["mediaEvent"] as? String) { [weak self, weak view] in
            guard let self, let view, self.owner === view, !BrowserMediaPolicy.usesSystemPlayer(self.snapshot) else { return }
            self.checkPageAfterPresentation?(view)
        }
        let systemPresentation = BrowserMediaPolicy.usesSystemPlayer(value)
        guard owner === view || (value["available"] as? Bool == true
                                 && (value["paused"] as? Bool == false || systemPresentation)) else { return }
        accept(value, from: view)
    }

    private func tracePresentation(_ event: String) {
        guard let owner, let binding = bindings[ObjectIdentifier(owner)] else { return }
        let recent = !binding.trace.isEmpty && ProcessInfo.processInfo.systemUptime - binding.lastTraceEvent <= 90
        guard recent || snapshot["pip"] as? Bool == true || snapshot["fullscreen"] as? Bool == true else { return }
        recordTrace(event, from: owner)
    }

    private func recordTrace(_ event: String, from view: WKWebView) {
        guard let binding = bindings[ObjectIdentifier(view)], binding.allowsDiagnostics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - binding.lastTraceEvent > 90 || binding.trace.isEmpty {
            binding.traceID = UUID()
            binding.traceStart = now
            binding.trace.removeAll()
        }
        binding.lastTraceEvent = now
        let elapsed = Int((now - binding.traceStart) * 1000)
        binding.trace.append("Media +\(elapsed) ms: \(event)")
        // Keep both sides of a failed transition and the following retry.
        if binding.trace.count > 48 { binding.trace.removeFirst() }
        didTrace?(view, binding.traceID, binding.trace)
    }

    func activate(_ view: WKWebView?, reply: @escaping (Any?, String?) -> Void) {
        guard let view, let binding = bindings[ObjectIdentifier(view)], let page = view.url else { reply(state, nil); return }
        let revision = binding.revision
        view.evaluateJavaScript("window.__atmaMediaPage?.state()") { [weak self, weak view] result, error in
            guard let self, let view, self.bindings[ObjectIdentifier(view)] === binding,
                  binding.revision == revision, view.url == page, self.isActive?(view) == true else {
                reply(nil, "Media page is no longer open."); return
            }
            guard let body = result as? [String: Any], let value = try? BrowserMediaPolicy.snapshot(body), value["available"] as? Bool == true else {
                if let error, self.owner == nil { reply(nil, error.localizedDescription) }
                else { reply(self.state, nil) }; return
            }
            self.accept(value, from: view); reply(self.state, nil)
        }
    }

    func command(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) throws {
        let command = try BrowserMediaPolicy.command(body)
        guard let view = owner else { throw BrowserFailure.invalid("Open a video and activate the player first.") }
        let type = command["type"] as? String
        if type == "pause" { tracePresentation("native-pause-command") }
        if type == "toggle" { tracePresentation("native-toggle-command") }
        if type == "play" { tracePresentation("native-play-command") }
        if type == "pip" { tracePresentation("native-pip-command") }
        if type == "pause" || type == "toggle" { pendingPlayGeneration = nil }
        let requestsPlay = type == "play" || (type == "toggle" && snapshot["paused"] as? Bool == true) || command["resume"] as? Bool == true
        let version = generation
        if requestsPlay || type == "toggle" {
            do { try AVAudioSession.sharedInstance().setActive(true) }
            catch {
                if requestsPlay, interruptedGeneration == version { pendingPlayGeneration = version }
            }
        }
        send("return await window.__atmaMediaPage.command(command);", arguments: ["command": command], to: view) { [weak self] value, error in
            if requestsPlay, let self, self.interruptedGeneration == version, self.generation == version {
                let playing = (value as? [String: Any])?["paused"] as? Bool == false
                self.pendingPlayGeneration = playing ? nil : version
            }
            reply(value, error)
        }
    }

    private func send(_ script: String, arguments: [String: Any], to view: WKWebView,
                      reply: @escaping (Any?, String?) -> Void) {
        let version = generation
        view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self, weak view] result in
            guard let self, let view, self.owner === view, self.generation == version else { reply(nil, "Media page changed during the command."); return }
            switch result {
            case .success(let body):
                guard let body = body as? [String: Any], let value = try? BrowserMediaPolicy.snapshot(body) else { reply(nil, "Invalid media state."); return }
                self.accept(value, from: view); reply(self.state, nil)
            case .failure(let error): reply(nil, error.localizedDescription)
            }
        }
    }

    func setBackground(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: BrowserPageScripts.backgroundKey)
        for entry in bindings.values {
            if let view = entry.view { BrowserPageScripts.configure(view) }
        }
        didChange?()
    }

    func downloadFile(tabID: String, downloads: DownloadService) async throws {
        guard let view = owner, let binding = bindings[ObjectIdentifier(view)], binding.tabID == tabID else {
            throw BrowserFailure.invalid("Media page is no longer open.")
        }
        let revision = binding.revision
        let source = try await view.evaluateJavaScript("window.__atmaMediaPage?.downloadURL() ?? ''")
        guard owner === view, bindings[ObjectIdentifier(view)] === binding, binding.revision == revision,
              let address = source as? String, let url = try? AddressResolver.validated(address) else {
            throw BrowserFailure.invalid("У этого видео нет прямой ссылки на файл.")
        }
        await downloads.start(url, in: view, tabID: tabID)
    }

    func setPageVisible(_ view: WKWebView, visible: Bool, force: Bool = false) {
        guard let binding = bindings[ObjectIdentifier(view)], force || binding.pageVisible != visible else { return }
        let grace = owner === view ? BrowserMediaPolicy.handoffGrace(snapshot) : 0
        if !visible && grace > 0 { recordTrace("native-handoff-wait", from: view) }
        binding.visibilityChanged(visible, grace: grace) { [weak self, weak view, weak binding] in
            guard let self, let view, let binding, binding.pageVisible == false,
                  self.bindings[ObjectIdentifier(view)] === binding else { return }
            if self.owner === view {
                let leaving = UIApplication.shared.applicationState != .active || !UIApplication.shared.isProtectedDataAvailable
                if self.snapshot["pip"] as? Bool == true || (leaving && self.snapshot["pipHandoff"] as? Bool == true) ||
                    (self.isActive?(view) == true && self.snapshot["fullscreen"] as? Bool == true) { return }
                if !binding.trace.isEmpty { self.recordTrace("native-hidden-pause", from: view) }
            }
            view.pauseAllMediaPlayback(completionHandler: nil)
        }
        view.callAsyncJavaScript("window.__atmaMediaPage?.setPageVisible(visible);", arguments: ["visible": visible],
                                 in: nil, in: .page, completionHandler: nil)
    }

    private func setScreenLocked(_ locked: Bool) {
        tracePresentation(locked ? "native-locked" : "native-unlocked")
        for binding in bindings.values {
            binding.view?.callAsyncJavaScript("window.__atmaMediaPage?.setScreenLocked(locked);", arguments: ["locked": locked],
                                              in: nil, in: .page, completionHandler: nil)
        }
    }

    private func observeAudioLifecycle() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let flags = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let suspended = notification.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? Bool == true
            MainActor.assumeIsolated {
                if !suspended { self?.handleAudioInterruption(type, shouldResume: AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume)) }
            }
        })
        for name in [UIApplication.protectedDataWillBecomeUnavailableNotification, UIApplication.protectedDataDidBecomeAvailableNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let locked = notification.name == UIApplication.protectedDataWillBecomeUnavailableNotification
                MainActor.assumeIsolated { self?.setScreenLocked(locked) }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tracePresentation("native-background")
                if !UIApplication.shared.isProtectedDataAvailable { self.setScreenLocked(true) }
                guard !BrowserPageScripts.backgroundEnabled, self.snapshot["pip"] as? Bool != true,
                      self.snapshot["pipHandoff"] as? Bool != true else { return }
                let grace = BrowserMediaPolicy.handoffGrace(self.snapshot)
                if grace > 0 {
                    let generation = self.generation
                    try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
                    guard self.generation == generation, UIApplication.shared.applicationState != .active,
                          !BrowserPageScripts.backgroundEnabled, self.snapshot["pip"] as? Bool != true,
                          self.snapshot["pipHandoff"] as? Bool != true else { return }
                }
                self.tracePresentation("native-background-pause")
                try? self.command(["type": "pause"]) { _, _ in }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            let disconnected = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            guard disconnected else { return }
            Task { @MainActor in
                self?.tracePresentation("native-audio-disconnected")
                try? self?.command(["type": "pause"]) { _, _ in }
            }
        })
    }

    private func handleAudioInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        switch type {
        case .began:
            guard interruptedGeneration == nil, let view = owner, snapshot["available"] as? Bool == true else { return }
            tracePresentation("native-interruption-began")
            interruptedGeneration = generation
            guard snapshot["paused"] as? Bool != true else { return }
            view.callAsyncJavaScript("window.__atmaMediaPage?.beginInterruption();", arguments: [:],
                                     in: nil, in: .page, completionHandler: nil)
        case .ended:
            guard interruptedGeneration == generation, let view = owner else { return }
            tracePresentation("native-interruption-ended")
            let explicitlyRequested = pendingPlayGeneration == generation
            let version = generation
            interruptedGeneration = nil
            pendingPlayGeneration = nil
            view.evaluateJavaScript("window.__atmaMediaPage?.canResumeInterruption() === true") { [weak self, weak view] result, _ in
                guard let self, let view, self.owner === view, self.generation == version,
                      self.interruptedGeneration == nil else { return }
                var resume = explicitlyRequested || (shouldResume && result as? Bool == true)
                if resume {
                    do { try AVAudioSession.sharedInstance().setActive(true) }
                    catch { resume = false }
                }
                self.send("return await window.__atmaMediaPage.endInterruption(resume, explicitlyRequested);",
                          arguments: ["resume": resume, "explicitlyRequested": explicitlyRequested], to: view) { _, _ in }
            }
        @unknown default: break
        }
    }

    private func accept(_ value: [String: Any], from view: WKWebView) {
        if owner === view, interruptedGeneration == generation, value["available"] as? Bool != true {
            return
        }
        if owner !== view {
            tracePresentation("native-owner-replaced")
            owner?.pauseAllMediaPlayback(completionHandler: nil)
            owner?.closeAllMediaPresentations(completionHandler: nil)
            generation += 1; owner = view
            interruptedGeneration = nil; pendingPlayGeneration = nil
        }
        snapshot = value
        updateRemote(); didChange?()
    }

    private func updateRemote() {
        let center = MPRemoteCommandCenter.shared(), available = owner != nil && snapshot["available"] as? Bool == true
        let seekable = available && snapshot["seekable"] as? Bool == true
        remoteAvailability.update(.init(hasMedia: available, canSeek: seekable, generation: generation))
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand] { command.isEnabled = available }
        for command in [center.skipForwardCommand, center.skipBackwardCommand, center.changePlaybackPositionCommand] { command.isEnabled = seekable }
        guard available else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: snapshot["title"] as? String ?? "ATMA",
                                  MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot["currentTime"] as? Double ?? 0,
                                   MPNowPlayingInfoPropertyPlaybackRate: snapshot["paused"] as? Bool == true ? 0.0 : (snapshot["playbackRate"] as? Double ?? 1)]
        if let duration = snapshot["duration"] as? Double, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        } else { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func installRemoteControls() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, type: String, seconds: Double? = nil) {
            command.addTarget { [weak self, remoteAvailability] event in
                let availability = remoteAvailability.read()
                guard self != nil, availability.hasMedia else { return .noActionableNowPlayingItem }
                guard !["seek", "skip"].contains(type) || availability.canSeek else { return .commandFailed }
                let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
                guard type != "seek" || position?.isFinite == true else { return .commandFailed }
                Task { @MainActor in
                    guard let self, self.generation == availability.generation else { return }
                    var body: [String: Any] = ["type": type]
                    if let seconds { body["seconds"] = seconds }
                    if let position {
                        body["seconds"] = position
                        body["resume"] = true
                        if let owner = self.owner, self.snapshot["pip"] as? Bool == true {
                            self.recordTrace("pip-seek-native", from: owner)
                        }
                    }
                    try? self.command(body) { _, _ in }
                }
                return .success
            }
        }
        center.skipForwardCommand.preferredIntervals = [10]; center.skipBackwardCommand.preferredIntervals = [10]
        add(center.playCommand, type: "play"); add(center.pauseCommand, type: "pause")
        add(center.togglePlayPauseCommand, type: "toggle"); add(center.skipForwardCommand, type: "skip", seconds: 10)
        add(center.skipBackwardCommand, type: "skip", seconds: -10); add(center.changePlaybackPositionCommand, type: "seek")
    }
}
