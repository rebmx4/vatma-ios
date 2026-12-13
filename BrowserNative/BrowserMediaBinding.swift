import Foundation
import WebKit

/// WebKit can report an intermediate inline frame while AVKit is handing
/// the same player to PiP. Keep the handoff local to this document.
@MainActor
final class BrowserMediaBinding {
    weak var view: WKWebView?
    let tabID: String
    let allowsDiagnostics: Bool
    var revision = 0
    var pageVisible: Bool?
    var traceID = UUID()
    var traceStart: TimeInterval = 0
    var lastTraceEvent: TimeInterval = 0
    var trace: [String] = []
    private var pendingProbe: DispatchWorkItem?
    private var pendingPause: DispatchWorkItem?

    init(_ view: WKWebView, _ tab: BrowserTab) {
        self.view = view
        tabID = tab.id
        allowsDiagnostics = !tab.isPrivate && !tab.isPrivateDesktop
    }

    func invalidate() {
        revision += 1
        pageVisible = nil
        trace.removeAll()
        pendingProbe?.cancel()
        pendingPause?.cancel()
    }

    func observe(_ value: [String: Any], event: String?, probe: @escaping () -> Void) {
        if value["pip"] as? Bool == true { pendingPause?.cancel() }
        if BrowserMediaPolicy.usesSystemPlayer(value) {
            pendingProbe?.cancel()
            return
        }
        guard let event, ["presentation-inline", "pip-request-timeout", "pip-request-rejected",
                          "pip-element-detached", "fullscreen-handoff-expired"].contains(event) else { return }
        pendingProbe?.cancel()
        let work = DispatchWorkItem(block: probe)
        pendingProbe = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    func visibilityChanged(_ visible: Bool, protectTransition: Bool, pause: @escaping () -> Void) {
        pendingPause?.cancel()
        pageVisible = visible
        guard !visible else { return }
        guard protectTransition else { pause(); return }
        // Outlast the adapter's bounded 1.8 second request, then recheck
        // ownership. A confirmed PiP, navigation or restored tab cancels this.
        let work = DispatchWorkItem(block: pause)
        pendingPause = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }
}
