struct GagarkaMetaCameraStartup {
    enum Phase: String {
        case idle, registration, waitingForDevice, startingSession, checkingPermission
        case requestingPermission, waitingToStream, startingStream, streaming
    }

    enum Action: Equatable { case startSession, checkPermission, startStream }

    var phase = Phase.idle

    mutating func beginCapture(registered: Bool, reusingSession: Bool) {
        if reusingSession {
            phase = .startingSession
        } else {
            phase = registered ? .waitingForDevice : .registration
        }
    }

    mutating func nextAction(registered: Bool, deviceReady: Bool, sessionStarted: Bool, foreground: Bool) -> Action? {
        if phase == .registration, registered { phase = .waitingForDevice }
        guard foreground else { return nil }

        switch phase {
        case .waitingForDevice where deviceReady:
            phase = .startingSession
            return .startSession
        case .startingSession where sessionStarted:
            phase = .checkingPermission
            return .checkPermission
        case .waitingToStream where sessionStarted:
            phase = .startingStream
            return .startStream
        default:
            return nil
        }
    }
}

enum GagarkaLeoVideoPhase {
    case idle, awaitingFirstFrame, recording, saving

    var canStop: Bool { self == .awaitingFirstFrame || self == .recording }

    enum StopAction: Equatable { case cancelStart, saveClip }

    var stopAction: StopAction? {
        switch self {
        case .awaitingFirstFrame: .cancelStart
        case .recording: .saveClip
        case .idle, .saving: nil
        }
    }
}
