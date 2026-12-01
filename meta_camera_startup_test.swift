@main
struct MetaCameraStartupTest {
    static func main() {
        var startup = GagarkaMetaCameraStartup(phase: .waitingForDevice)
        for _ in 0..<13 {
            precondition(startup.nextAction(registered: true, deviceReady: false,
                                            sessionStarted: false, foreground: true) == nil)
        }
        precondition(startup.phase == .waitingForDevice)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: false, foreground: true) == .startSession)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: false, foreground: true) == nil)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: true) == .checkPermission)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: true) == nil)

        startup.phase = .waitingToStream
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: false) == nil)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: false, foreground: true) == nil)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: true) == .startStream)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: true) == nil)

        startup.phase = .registration
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: false, foreground: false) == nil)
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: false, foreground: true) == .startSession)

        startup.phase = .idle
        precondition(startup.nextAction(registered: true, deviceReady: true,
                                        sessionStarted: true, foreground: true) == nil)
        // Each new capture can reuse the same device session, even while it is resuming.
        for _ in 0..<2 {
            startup.beginCapture(registered: true, reusingSession: true)
            precondition(startup.nextAction(registered: true, deviceReady: true,
                                            sessionStarted: false, foreground: true) == nil)
            precondition(startup.nextAction(registered: true, deviceReady: true,
                                            sessionStarted: true, foreground: true) == .checkPermission)
            startup.phase = .waitingToStream
            precondition(startup.nextAction(registered: true, deviceReady: true,
                                            sessionStarted: true, foreground: true) == .startStream)
            startup.phase = .idle
        }
        precondition(GagarkaLeoVideoPhase.awaitingFirstFrame.stopAction == .cancelStart)
        precondition(GagarkaLeoVideoPhase.recording.stopAction == .saveClip)
        precondition(GagarkaLeoVideoPhase.saving.stopAction == nil)
        precondition(GagarkaLeoVideoPhase.idle.stopAction == nil)
        print("Meta camera startup and clip stop actions passed")
    }
}
