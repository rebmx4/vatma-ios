import Foundation
import CoreFoundation

enum BrowserMediaPolicy {
    static let commands: Set<String> = ["play", "pause", "toggle", "seek", "skip", "pip"]

    static func enteringPiP(_ value: [String: Any]) -> Bool {
        value["fullscreenHandoff"] as? Bool == true || value["pipPending"] as? Bool == true
    }

    static func usesSystemPlayer(_ value: [String: Any]) -> Bool {
        value["pip"] as? Bool == true || value["fullscreen"] as? Bool == true || enteringPiP(value)
    }

    /// A fullscreen exit and WebKit's delayed PiP ownership confirmation can
    /// run back to back. Ordinary inline media still stops immediately.
    static func handoffGrace(_ value: [String: Any]) -> TimeInterval {
        if value["pip"] as? Bool == true { return 0 }
        if value["fullscreen"] as? Bool == true || value["fullscreenHandoff"] as? Bool == true {
            return 1.8 + 0.9 + 0.2
        }
        return value["pipPending"] as? Bool == true ? 2.0 : 0
    }

    static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    static func command(_ body: [String: Any]) throws -> [String: Any] {
        guard let type = body["type"] as? String, commands.contains(type) else { throw BrowserFailure.invalid("Unsupported media command.") }
        if type == "seek" || type == "skip" {
            guard let seconds = number(body["seconds"]), abs(seconds) <= 1_000_000_000 else { throw BrowserFailure.invalid("Invalid playback position.") }
            var result: [String: Any] = ["type": type, "seconds": type == "skip" ? min(600, max(-600, seconds)) : max(0, seconds)]
            if type == "seek", body["resume"] as? Bool == true { result["resume"] = true }
            return result
        }
        return ["type": type]
    }

    static func snapshot(_ body: [String: Any]) throws -> [String: Any] {
        guard body["available"] as? Bool == true else { return ["available": false] }
        guard let time = number(body["currentTime"]), time >= 0, time <= 1_000_000_000,
              let paused = body["paused"] as? Bool else { throw BrowserFailure.invalid("Invalid media state.") }
        let duration = number(body["duration"])
        guard duration == nil || (duration! >= 0 && duration! <= 1_000_000_000) else { throw BrowserFailure.invalid("Invalid media duration.") }
        let rate = number(body["playbackRate"]) ?? 1
        return ["available": true, "title": String((body["title"] as? String ?? "").prefix(200)),
                "paused": paused, "currentTime": time, "duration": duration as Any? ?? NSNull(),
                "playbackRate": rate > 0 && rate <= 16 ? rate : 1,
                "seekable": (duration ?? 0) > 0 && body["seekable"] as? Bool != false,
                "pip": body["pip"] as? Bool == true, "pipAvailable": body["pipAvailable"] as? Bool == true,
                "pipRetry": body["pip"] as? Bool == true && body["pipRetry"] as? Bool == true,
                "fullscreen": body["pip"] as? Bool != true && body["fullscreen"] as? Bool == true,
                "fullscreenHandoff": body["fullscreenHandoff"] as? Bool == true,
                "pipPending": body["pipPending"] as? Bool == true,
                "pipHandoff": body["pipHandoff"] as? Bool == true,
                "downloadable": body["downloadable"] as? Bool == true]
    }

    static func matches(page: URL, scheme: String, host: String, port: Int) -> Bool {
        guard ["http", "https"].contains(page.scheme ?? ""), page.scheme == scheme,
              page.host?.lowercased() == host.lowercased() else { return false }
        if let expected = page.port { return expected == port }
        return port == 0 || port == (scheme == "https" ? 443 : 80)
    }
}

extension BrowserMediaController {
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
        "pip-transition-pause", "pip-play-blocked", "pip-fullscreen-capture",
        "pip-owner-first", "pip-fullscreen-rearm",
        "pip-fullscreen-stale", "pip-transfer-settled",
        "pip-transfer-wait", "pip-pause-event", "pip-native-play",
        "pip-standard-held", "pip-explicit-retry", "pip-webkit-inline", "pip-webkit-end-fullscreen",
        "pip-script-exit", "pip-script-inline", "pip-script-fullscreen-exit", "pip-page-release",
    ]

    // The comparison window can log known events but must never act on
    // web messages, accept arbitrary payloads or become the main player.
    static func allowedDiagnosticEvent(_ body: [String: Any]) -> String? {
        guard body["version"] as? Int == 1 else { return nil }
        if body["pipTrace"] != nil {
            guard body.count == 2, let event = body["pipTrace"] as? String,
                  pipTraceEvents.contains(event) else { return nil }
            return event
        }
        guard let event = body["mediaEvent"] as? String, pageTraceEvents.contains(event) else { return nil }
        return event
    }
}
