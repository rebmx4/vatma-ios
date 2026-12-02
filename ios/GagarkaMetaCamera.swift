import AVFoundation
import CoreMedia
import MWDATCamera
import MWDATCore
import SwiftUI
import UIKit

@MainActor
final class GagarkaMetaCamera: ObservableObject {
    static let shared = GagarkaMetaCamera()

    @Published private(set) var status = "Подключение через Meta AI"
    @Published private(set) var registrationState: RegistrationState?
    @Published private(set) var preview: UIImage?
    @Published private(set) var isStarting = false
    @Published private(set) var hasSession = false
    @Published private(set) var isStopping = false
    @Published private(set) var hasEligibleDevice = false
    @Published private(set) var discoveredDeviceCount = 0
    @Published private(set) var deviceReport = ""
    @Published private(set) var batteryLabel = "Заряд пока неизвестен"
    @Published private(set) var selectedName: String?
    @Published private(set) var voiceVideoReady = false
    var hasVoiceVideoStream: Bool { voiceVideoStream }
    #if GAGA_META_VOICE_TEST
    @Published private(set) var voiceLaunchEnabled = UserDefaults.standard.bool(forKey: "leo.metaVoiceTest")
    @Published private(set) var voiceLaunchStatus = "Выключен"
    private var voiceStream: VoiceInvocationsStream?
    private let voiceStreamListeners = ListenerTokenBag()
    private let voiceDeviceListeners = ListenerTokenBag()
    private var connectedVoiceDevice: DeviceIdentifier?
    private var voiceStreamDevice: DeviceIdentifier?
    private var deferredVoiceLaunch: Date?

    var hasVoiceLaunchConfiguration: Bool {
        guard let metadata = Bundle.main.infoDictionary?["MWDAT"] as? [String: Any],
              let appID = metadata["MetaAppID"] as? String, let token = metadata["ClientToken"] as? String else {
            return false
        }
        return appID != "0" && !appID.isEmpty && !token.isEmpty
    }
    #endif

    private let wearables: WearablesInterface?
    private let deviceSelector: AutoDeviceSelector?
    private var discoveredDevices = [DeviceIdentifier]()
    private var startup = GagarkaMetaCameraStartup()
    private var session: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private let sessionListeners = ListenerTokenBag()
    private let cameraListeners = ListenerTokenBag()
    private let deviceListeners = ListenerTokenBag()
    private var batteryObservation = UUID()
    private var operationID = UUID()
    private var foreground = true
    private var monitor: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private let clock = ContinuousClock()
    private var phaseStarted = ContinuousClock().now
    private var frameCount = 0
    private var firstFrameAt: ContinuousClock.Instant?
    private var reportedContinuousVideo = false
    private var lastDeviceReport: [String]?
    private var journalPhoto: ((Data?, Date) -> Void)?
    private var photoRequestedAt: Date?
    private var voiceCameraSession = false
    private var voiceVideoStream = false
    private var voiceCaptureDidStop: (() -> Void)?
    private var voiceCameraStopTimeout: Task<Void, Never>?
    private var voiceVideoPhotoTimeout: Task<Void, Never>?
    #if GAGA_LEO_JOURNAL
    enum CommandVideoResult {
        case saved(GagarkaLeoClipWriter.Clip), cancelled, failed(String)
    }

    @Published private(set) var commandVideoPhase = GagarkaLeoVideoPhase.idle
    private var commandVideo: GagarkaLeoClipWriter?
    private var commandVideoStarted: (() -> Void)?
    private var commandVideoEnded: ((CommandVideoResult) -> Void)?
    private var commandVideoLimit: Task<Void, Never>?
    private var commandVideoStartTimeout: Task<Void, Never>?
    private var commandVideoStartDeadline: ContinuousClock.Instant?
    #endif

    private init() {
        do {
            try Wearables.configure()
            let sdk = Wearables.shared
            wearables = sdk
            deviceSelector = AutoDeviceSelector(wearables: sdk)
            registrationState = sdk.registrationState
        } catch {
            wearables = nil
            deviceSelector = nil
            status = error.localizedDescription
        }
    }

    func observeDeviceAvailability() async {
        guard let deviceSelector else { return }
        hasEligibleDevice = deviceSelector.activeDevice != nil
        for await device in deviceSelector.activeDeviceStream() {
            hasEligibleDevice = device != nil
            if startup.phase != .idle { reportDevices() }
            advanceStartup()
        }
    }

    func observeJournalGlasses() async {
        guard let deviceSelector, let wearables else { return }
        defer { deviceListeners.clear() }
        for await identifier in deviceSelector.activeDeviceStream() {
            deviceListeners.clear()
            let observation = UUID()
            batteryObservation = observation
            batteryLabel = "Заряд пока неизвестен"
            selectedName = nil
            guard let identifier, let device = wearables.deviceForIdentifier(identifier) else { continue }
            selectedName = device.nameOrId()
            updateBattery(device.batteryLevel, charging: device.chargingState == .charging)
            device.addDeviceStateListener { [weak self] state in
                let level = state.batteryLevel
                let charging = state.chargingState == .charging
                Task { @MainActor in
                    guard let self, self.batteryObservation == observation else { return }
                    self.updateBattery(level, charging: charging)
                }
            }.store(in: deviceListeners)
        }
    }

    private func updateBattery(_ level: Int?, charging: Bool) {
        guard let level, (0...100).contains(level) else {
            batteryLabel = "Заряд пока неизвестен"
            return
        }
        batteryLabel = charging ? "\(level) % · Заряжаются" : "\(level) %"
    }

    func observeDiscoveredDevices() async {
        guard let wearables else { return }
        for await devices in wearables.devicesStream() {
            discoveredDevices = devices
            discoveredDeviceCount = devices.count
            reportDevices()
        }
    }

    #if GAGA_META_VOICE_TEST
    func observeVoiceLaunchDevices() async {
        guard hasVoiceLaunchConfiguration, let deviceSelector, let wearables else { return }
        defer {
            voiceDeviceListeners.clear()
            connectedVoiceDevice = nil
            refreshVoiceLaunch()
        }
        for await identifier in deviceSelector.activeDeviceStream() {
            voiceDeviceListeners.clear()
            connectedVoiceDevice = nil
            guard let identifier, let device = wearables.deviceForIdentifier(identifier) else {
                refreshVoiceLaunch()
                continue
            }
            if device.linkState == .connected { connectedVoiceDevice = identifier }
            device.addLinkStateListener { [weak self] state in
                let connected = state == .connected
                Task { @MainActor in
                    guard let self, self.deviceSelector?.activeDevice == identifier else { return }
                    self.connectedVoiceDevice = connected ? identifier : nil
                    self.refreshVoiceLaunch()
                }
            }.store(in: voiceDeviceListeners)
            refreshVoiceLaunch()
        }
    }

    func setVoiceLaunchEnabled(_ enabled: Bool) {
        guard hasVoiceLaunchConfiguration else { return }
        voiceLaunchEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "leo.metaVoiceTest")
        if !enabled { deferredVoiceLaunch = nil }
        refreshVoiceLaunch()
    }

    private func refreshVoiceLaunch() {
        if voiceLaunchEnabled, let connectedVoiceDevice, voiceStreamDevice == connectedVoiceDevice { return }
        voiceStream?.stop()
        voiceStream = nil
        voiceStreamDevice = nil
        voiceStreamListeners.clear()
        guard voiceLaunchEnabled, let wearables else {
            voiceLaunchStatus = "Выключен"
            return
        }
        guard let connectedVoiceDevice else {
            voiceLaunchStatus = "Ожидаю подключение Ray-Ban"
            return
        }
        do {
            let stream = try VoiceInvocationsStream(wearables: wearables)
            voiceStream = stream
            stream.invocationsPublisher.listen { [weak self] invocation in
                guard let launch = invocation as? LaunchApp else { return }
                Task { @MainActor in
                    self?.receiveVoiceLaunch()
                    _ = await launch.responseHandle.sendSuccess(actionOutput: nil)
                }
            }.store(in: voiceStreamListeners)
            stream.errorPublisher.listen { [weak self] _ in
                Task { @MainActor in
                    self?.voiceLaunchStatus = "Ошибка канала Meta"
                    BFA7Diagnostics.shared.record("leo.voice_launch.channel_error")
                }
            }.store(in: voiceStreamListeners)
            try stream.start(deviceIdentifier: connectedVoiceDevice)
            voiceStreamDevice = connectedVoiceDevice
            voiceLaunchStatus = "Жду Hey Meta, open Gaga"
        } catch {
            voiceStream?.stop()
            voiceStream = nil
            voiceStreamListeners.clear()
            voiceLaunchStatus = "Канал запуска Meta недоступен"
            BFA7Diagnostics.shared.record("leo.voice_launch.unavailable")
        }
    }

    private func receiveVoiceLaunch() {
        guard voiceLaunchEnabled else { return }
        BFA7Diagnostics.shared.record("leo.voice_launch.received")
        deferredVoiceLaunch = .now
        voiceLaunchStatus = "Команда получена. Жду активный экран"
        startVoiceDialogueIfForeground()
    }

    private func startVoiceDialogueIfForeground() {
        guard foreground, UIApplication.shared.applicationState == .active, let received = deferredVoiceLaunch else { return }
        deferredVoiceLaunch = nil
        let elapsed = Date.now.timeIntervalSince(received)
        guard elapsed <= 15, #available(iOS 26.0, *) else {
            voiceLaunchStatus = "Команда получена, но «Гага» осталась в фоне"
            BFA7Diagnostics.shared.record("leo.voice_launch.foreground_timeout")
            return
        }
        let journal = GagarkaLeoJournal.shared
        if journal.running || journal.busy || journal.pairingInProgress {
            voiceLaunchStatus = "Дневник уже активен или занят"
            return
        }
        voiceLaunchStatus = "Команда получена. Подключаю микрофон Ray-Ban"
        journal.start(singleDialogue: true, voiceLaunchAt: received)
    }
    #endif

    func observeRegistration() async {
        guard let wearables else { return }
        registrationState = wearables.registrationState
        for await state in wearables.registrationStateStream() {
            let changed = state != registrationState
            registrationState = state
            if changed, startup.phase != .idle { reportRegistration(state) }
            advanceStartup()
        }
    }

    func handleCallback(_ url: URL) async {
        guard let wearables, url.scheme == "gaga-meta-dat",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        let id = operationID
        do {
            _ = try await wearables.handleUrl(url)
            guard operationID == id else { return }
            registrationState = wearables.registrationState
            advanceStartup()
        } catch {
            guard operationID == id, startup.phase == .registration else { return }
            fail("registration_callback", error: error)
        }
    }

    func setScenePhase(_ scenePhase: ScenePhase) {
        foreground = scenePhase == .active
        #if GAGA_LEO_JOURNAL
        if scenePhase == .background { stopCommandVideo() }
        if foreground { checkCommandVideoDeadline() }
        #endif
        if scenePhase == .background,
           voiceCameraSession || startup.phase == .startingStream || startup.phase == .streaming {
            stop(reason: "background")
        } else if foreground {
            #if GAGA_META_VOICE_TEST
            startVoiceDialogueIfForeground()
            #endif
            advanceStartup()
        }
    }

    func captureJournalPhoto(reuseVoiceSession: Bool = false, _ completion: @escaping (Data?, Date) -> Void) async {
        if foreground, reuseVoiceSession, voiceVideoReady, let camera, journalPhoto == nil {
            journalPhoto = completion
            let requestedAt = Date.now
            photoRequestedAt = requestedAt
            record("stream_photo", result: "requested")
            if !camera.stream.capturePhoto(format: .jpeg) {
                finishVideoStreamPhoto(nil, operation: operationID)
                return
            }
            let id = operationID
            voiceVideoPhotoTimeout = Task { [weak self] in
                // DAT 1.0.1 can take up to 30 seconds to resolve an in-stream photo.
                try? await Task.sleep(for: .seconds(35))
                guard let self, !Task.isCancelled, self.photoRequestedAt == requestedAt else { return }
                self.record("stream_photo", result: "timeout")
                self.finishVideoStreamPhoto(nil, operation: id)
            }
            return
        }
        guard foreground, canStartCapture(reuseVoiceSession: reuseVoiceSession),
              wearables?.registrationState == .registered, deviceSelector?.activeDevice != nil else {
            completion(nil, .now)
            return
        }
        journalPhoto = completion
        await connectOrPreview(reuseVoiceSession: reuseVoiceSession)
    }

    private func canStartCapture(reuseVoiceSession: Bool) -> Bool {
        guard startup.phase == .idle, !isStopping, voiceCaptureDidStop == nil else { return false }
        guard let session else { return true }
        return reuseVoiceSession && voiceCameraSession && session.state != .stopping && session.state != .stopped
    }

    #if GAGA_LEO_JOURNAL
    func startCommandVideo(onFirstFrame: @escaping () -> Void, completion: @escaping (CommandVideoResult) -> Void) {
        guard let action = commandVideoPhase.startAction(streamReady: voiceVideoReady),
              foreground, action == .reuseStream || canStartCapture(reuseVoiceSession: true),
              journalPhoto == nil,
              wearables?.registrationState == .registered, deviceSelector?.activeDevice != nil else {
            completion(.failed("Камера пока недоступна. Проверь связь с Ray-Ban."))
            return
        }
        guard let url = try? leoTestMediaURL(fileExtension: "mov") else {
            completion(.failed("Не удалось подготовить файл для записи видео."))
            return
        }
        let recording = GagarkaLeoClipWriter(url: url)
        commandVideo = recording
        commandVideoStarted = onFirstFrame
        commandVideoEnded = completion
        commandVideoPhase = .awaitingFirstFrame
        let deadline = clock.now + .seconds(action == .reuseStream ? 8 : 45)
        commandVideoStartDeadline = deadline
        commandVideoStartTimeout = Task { [weak self] in
            try? await ContinuousClock().sleep(until: deadline)
            guard !Task.isCancelled else { return }
            self?.checkCommandVideoDeadline()
        }
        if action == .reuseStream {
            record("clip", result: "reuse_stream")
            return
        }
        voiceVideoStream = true
        Task {
            guard commandVideo === recording else { return }
            await connectOrPreview(reuseVoiceSession: true)
        }
    }

    private func checkCommandVideoDeadline() {
        guard let deadline = commandVideoStartDeadline, clock.now >= deadline,
              commandVideoPhase == .awaitingFirstFrame else { return }
        record("clip_timeout", result: startup.phase.rawValue)
        let message: String
        switch startup.phase {
        case .checkingPermission, .requestingPermission:
            message = "Камера не получила разрешение вовремя. Проверь доступ в Meta AI."
        case .startingStream, .streaming:
            message = "Камера не передала кадр для записи. Проверь подключение и повтори «Ле видео»."
        default:
            message = "Ray-Ban не подготовили сеанс камеры вовремя. Повтори «Ле видео»."
        }
        stop(message: message, reason: "clip_first_frame_timeout")
    }

    func stopCommandVideo() {
        switch commandVideoPhase.stopAction {
        case .saveClip:
            finalizeCommandVideo()
        case .cancelStart:
            record("clip", result: "cancel_start")
            if !voiceVideoReady {
                if startup.phase == .idle {
                    voiceVideoStream = false
                } else if camera != nil {
                    finishVoiceCapture(reason: "voice_video_cancelled") {}
                } else {
                    abortCommandVideo(.cancelled)
                    stop(reason: "voice_video_cancelled")
                    return
                }
            }
            abortCommandVideo(.cancelled)
        case nil:
            break
        }
    }

    func closeVoiceVideoMode() {
        guard voiceVideoStream else { return }
        stopCommandVideo()
        guard voiceVideoStream, voiceCaptureDidStop == nil else { return }
        voiceVideoReady = false
        finishVoiceCapture(reason: "voice_camera_closed") {}
    }

    func stopVoiceMediaTest() {
        if voiceCameraSession || commandVideo != nil { stop(reason: "voice_test_stopped") }
    }

    func appendCommandAudio(_ buffer: AVAudioPCMBuffer, receivedAt: ContinuousClock.Instant) {
        guard commandVideoPhase == .recording else { return }
        commandVideo?.appendAudio(buffer, receivedAt: receivedAt)
    }

    private func appendCommandVideo(_ sample: CMSampleBuffer, receivedAt: ContinuousClock.Instant) {
        guard let commandVideo else { return }
        do {
            if try commandVideo.appendVideo(sample, receivedAt: receivedAt) {
                commandVideoPhase = .recording
                clearCommandVideoDeadline()
                record("clip", result: "first_frame")
                let started = commandVideoStarted
                commandVideoStarted = nil
                started?()
                commandVideoLimit = Task {
                    try? await Task.sleep(for: .seconds(180))
                    if !Task.isCancelled { stopCommandVideo() }
                }
            }
        } catch {
            record("voice_video_error", result: code(error), count: (error as NSError).code)
            abortCommandVideo(.failed("Не удалось записать ролик на iPhone."))
        }
    }

    private func clearCommandVideoDeadline() {
        commandVideoStartTimeout?.cancel()
        commandVideoStartTimeout = nil
        commandVideoStartDeadline = nil
    }

    private func abortCommandVideo(_ result: CommandVideoResult) {
        guard let writing = commandVideo else { return }
        let complete = commandVideoEnded
        commandVideo = nil
        commandVideoStarted = nil
        commandVideoEnded = nil
        commandVideoLimit?.cancel()
        commandVideoLimit = nil
        clearCommandVideoDeadline()
        writing.discard()
        commandVideoPhase = .idle
        complete?(result)
    }

    private func finalizeCommandVideo() {
        guard let writing = commandVideo, let complete = commandVideoEnded else { return }
        commandVideo = nil
        commandVideoStarted = nil
        commandVideoEnded = nil
        commandVideoLimit?.cancel()
        commandVideoLimit = nil
        clearCommandVideoDeadline()
        commandVideoPhase = .saving
        record("clip", result: "saving")
        let id = operationID
        Task {
            let clip = await writing.finish()
            commandVideoPhase = .idle
            if let clip {
                GagarkaLeoMediaLog.record("camera \(id) clip=saved audio=\(clip.audio.rawValue)")
                complete(.saved(clip))
            } else {
                GagarkaLeoMediaLog.record("camera \(id) clip=save_failed")
                complete(.failed("Не удалось сохранить ролик на iPhone."))
            }
        }
    }
    #endif

    func cancelJournalPhoto() {
        if journalPhoto != nil { stop(reason: "journal_photo_cancelled") }
    }

    func connectOrPreview(reuseVoiceSession: Bool = false) async {
        #if GAGA_LEO_JOURNAL
        if #available(iOS 26.0, *), journalPhoto == nil, commandVideo == nil,
           GagarkaLeoJournal.shared.running || GagarkaLeoJournal.shared.busy {
            status = "Останови «Дневник Ле» перед запуском камеры"
            return
        }
        #endif
        guard let wearables, canStartCapture(reuseVoiceSession: reuseVoiceSession),
              registrationState != .registering else { return }
        voiceCameraSession = reuseVoiceSession
        let id = UUID()
        operationID = id
        frameCount = 0
        firstFrameAt = nil
        reportedContinuousVideo = false
        isStarting = true
        lastDeviceReport = nil
        let registered = wearables.registrationState == .registered
        startup.beginCapture(registered: registered, reusingSession: session != nil)
        if session == nil {
            status = registered ? "Жду готовности Ray-Ban в Meta AI" : "Подтверди подключение в Meta AI"
        } else {
            status = "Готовлю камеру в открытом сеансе Ray-Ban"
            record("session", result: "reused")
        }
        phaseStarted = clock.now
        record("attempt", result: "started")
        reportRegistration(wearables.registrationState)
        reportDevices()
        guard operationID == id else { return }
        startMonitoring(operation: id)
        if registered {
            advanceStartup()
        } else {
            do {
                try await wearables.startRegistration()
            } catch {
                if operationID == id { fail("registration", error: error) }
            }
        }
    }

    private func advanceStartup() {
        guard let wearables, let deviceSelector, startup.phase != .idle else { return }
        let previous = startup.phase
        let action = startup.nextAction(
            registered: wearables.registrationState == .registered,
            deviceReady: deviceSelector.activeDevice != nil,
            sessionStarted: session?.state == .started,
            foreground: foreground
        )
        if startup.phase != previous { phaseStarted = clock.now }
        switch action {
        case .startSession:
            startSession(wearables: wearables, selector: deviceSelector)
        case .checkPermission:
            let id = operationID
            permissionTask = Task { [weak self] in await self?.authorizeCamera(wearables: wearables, operation: id) }
        case .startStream:
            startCamera(operation: operationID)
        case nil:
            if previous == .registration, startup.phase == .waitingForDevice {
                status = "Жду готовности Ray-Ban в Meta AI"
            }
        }
    }

    private func startSession(wearables: WearablesInterface, selector: AutoDeviceSelector) {
        status = "Открываю сеанс Ray-Ban"
        record("session", result: "create")
        do {
            let nextSession = try wearables.createSession(deviceSelector: selector)
            session = nextSession
            hasSession = true
            let sessionID = ObjectIdentifier(nextSession)
            nextSession.statePublisher.listen { [weak self] state in
                Task { @MainActor in
                    guard let self, let session = self.session, ObjectIdentifier(session) == sessionID else { return }
                    self.handleSessionState(state)
                }
            }.store(in: sessionListeners)
            nextSession.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    guard let self, let session = self.session, ObjectIdentifier(session) == sessionID,
                          !self.isStopping else { return }
                    self.fail("session", error: error)
                }
            }.store(in: sessionListeners)
            try nextSession.start()
            advanceStartup()
        } catch {
            fail("session_start", error: error)
        }
    }

    private func handleSessionState(_ state: DeviceSessionState) {
        if isStopping {
            if state == .stopped { releaseSession() }
            return
        }
        record("session_state", result: code(state))
        if state == .stopped {
            stop(message: "Сеанс Ray-Ban завершился", reason: "session_stopped")
        } else {
            advanceStartup()
        }
    }

    private func authorizeCamera(wearables: WearablesInterface, operation id: UUID) async {
        guard operationID == id else { return }
        status = "Проверяю разрешение камеры"
        record("permission", result: "check")
        do {
            let current = try await wearables.checkPermissionStatus(.camera)
            guard operationID == id else { return }
            record("permission_check", result: code(current))
            if current != .granted {
                if journalPhoto != nil {
                    stop(message: "Разреши камеру Ray-Ban в Meta AI", reason: "permission_denied")
                    return
                }
                startup.phase = .requestingPermission
                phaseStarted = clock.now
                status = "Разреши доступ к камере в Meta AI"
                record("permission", result: "request")
                let granted = try await wearables.requestPermission(.camera)
                guard operationID == id else { return }
                record("permission_result", result: code(granted))
                guard granted == .granted else {
                    stop(message: "Meta AI не выдала разрешение на камеру", reason: "permission_denied")
                    return
                }
            }
            startup.phase = .waitingToStream
            phaseStarted = clock.now
            status = "Камера разрешена · готовлю видео"
            advanceStartup()
        } catch {
            if operationID == id { fail("permission", error: error) }
        }
    }

    private func startCamera(operation id: UUID) {
        guard operationID == id, let session else { return }
        do {
            let configuration = StreamConfiguration(videoCodec: .raw, resolution: .low, frameRate: 15)
            guard let nextCamera = try session.addCamera(config: configuration) else {
                stop(message: "SDK Meta не открыл камеру очков", reason: "camera_unavailable")
                return
            }
            camera = nextCamera
            if voiceCameraSession, journalPhoto != nil {
                startVoicePhoto(nextCamera.photo, operation: id)
                return
            }
            status = "Жду первый кадр от очков"
            if journalPhoto != nil || voiceVideoStream {
                nextCamera.stream.photoDataPublisher.listen { [weak self] frame in
                    let bytes = frame.data
                    Task { @MainActor in
                        guard let self, self.operationID == id, let completion = self.journalPhoto else { return }
                        if self.voiceVideoStream {
                            self.finishVideoStreamPhoto(bytes, operation: id)
                        } else {
                            self.journalPhoto = nil
                            let time = self.photoRequestedAt ?? .now
                            self.stop(reason: "journal_photo_saved")
                            completion(bytes, time)
                        }
                    }
                }.store(in: cameraListeners)
            }
            let usesVoiceVideo = voiceVideoStream
            nextCamera.stream.videoFramePublisher.listen { [weak self] frame in
                let image: UIImage?
                if usesVoiceVideo {
                    guard CMSampleBufferGetImageBuffer(frame.sampleBuffer) != nil else { return }
                    image = nil
                } else {
                    guard let preview = frame.makeUIImage() else { return }
                    image = preview
                }
                #if GAGA_LEO_JOURNAL
                let sample = frame.sampleBuffer
                let receivedAt = ContinuousClock.now
                #endif
                Task { @MainActor in
                    guard let self, self.operationID == id, self.voiceCaptureDidStop == nil else { return }
                    #if GAGA_LEO_JOURNAL
                    self.checkCommandVideoDeadline()
                    guard self.operationID == id else { return }
                    #endif
                    self.receiveFrame(image)
                    #if GAGA_LEO_JOURNAL
                    self.appendCommandVideo(sample, receivedAt: receivedAt)
                    #endif
                }
            }.store(in: cameraListeners)
            nextCamera.stream.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    guard let self, self.operationID == id, self.voiceCaptureDidStop == nil else { return }
                    if self.voiceVideoStream, error == .photoCaptureFailed {
                        self.record("stream_photo", result: "failed")
                        self.finishVideoStreamPhoto(nil, operation: id)
                        return
                    }
                    self.fail("stream", error: error)
                }
            }.store(in: cameraListeners)
            let stream = nextCamera.stream
            stream.statePublisher.listen { [weak self, weak stream] state in
                Task { @MainActor in
                    guard let self, self.operationID == id else { return }
                    self.record("stream_state", result: self.code(state))
                    if state == .stopped, stream?.state == .stopped, self.voiceCaptureDidStop == nil {
                        self.stop(message: "Поток с камеры очков завершился", reason: "stream_stopped")
                    }
                }
            }.store(in: cameraListeners)
            record("stream", result: "start")
            stream.start()
        } catch {
            fail("camera", error: error)
        }
    }

    private func startVoicePhoto(_ photo: MWDATCamera.Photo, operation id: UUID) {
        status = "Готовлю фото через Bluetooth"
        photo.statePublisher.listen { [weak self, weak photo] state in
            Task { @MainActor in
                guard let self, self.operationID == id, self.journalPhoto != nil,
                      self.photoRequestedAt == nil, state == .started, let photo else { return }
                self.photoRequestedAt = .now
                self.phaseStarted = self.clock.now
                self.status = "Получаю фото через Bluetooth"
                self.record("voice_photo", result: "requested")
                photo.capturePhoto(resolution: .small, quality: .low)
            }
        }.store(in: cameraListeners)
        photo.photoDataPublisher.listen { [weak self] frame in
            Task { @MainActor in
                guard let self, self.operationID == id, let completion = self.journalPhoto else { return }
                self.journalPhoto = nil
                self.finishVoiceCapture(reason: "voice_photo_saved", stopPhoto: true) {
                    completion(frame.imageData, frame.timestamp)
                }
            }
        }.store(in: cameraListeners)
        photo.errorPublisher.listen { [weak self] error in
            Task { @MainActor in
                guard let self, self.operationID == id, self.voiceCaptureDidStop == nil else { return }
                self.fail("voice_photo", error: error)
            }
        }.store(in: cameraListeners)
        photo.start()
    }

    private func finishVideoStreamPhoto(_ bytes: Data?, operation id: UUID) {
        guard operationID == id, let completion = journalPhoto else { return }
        journalPhoto = nil
        voiceVideoPhotoTimeout?.cancel()
        voiceVideoPhotoTimeout = nil
        let time = photoRequestedAt ?? .now
        photoRequestedAt = nil
        completion(bytes, time)
    }

    private func receiveFrame(_ image: UIImage?) {
        if journalPhoto != nil, !voiceVideoStream {
            guard photoRequestedAt == nil else { return }
            photoRequestedAt = .now
            if camera?.stream.capturePhoto(format: .jpeg) != true {
                stop(reason: "journal_photo_rejected")
            }
            return
        }
        frameCount += 1
        if firstFrameAt == nil {
            firstFrameAt = clock.now
            startup.phase = .streaming
            if voiceVideoStream { voiceVideoReady = true }
            isStarting = false
            status = "Камера Ray-Ban передаёт видео"
            record("first_frame", result: "received", count: 1)
        }
        if let firstFrameAt, !reportedContinuousVideo, clock.now - firstFrameAt >= .seconds(10) {
            reportedContinuousVideo = true
            record("frames", result: "after_ten_seconds", count: frameCount)
        }
        if !voiceVideoStream { preview = image }
    }

    private func startMonitoring(operation id: UUID) {
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.operationID == id else { return }
                self.reportDevices()
                self.advanceStartup()
                self.checkStartupDeadline()
            }
        }
    }

    private func checkStartupDeadline() {
        let phase = startup.phase
        let limit: Duration
        switch phase {
        case .registration, .requestingPermission: limit = .seconds(90)
        case .waitingForDevice: limit = .seconds(45)
        case .startingSession, .waitingToStream, .startingStream: limit = .seconds(40)
        case .checkingPermission: limit = .seconds(30)
        case .idle, .streaming: return
        }
        guard foreground, clock.now - phaseStarted >= limit else { return }
        record("timeout", result: code(phase.rawValue), count: Int(limit.components.seconds))
        let message: String
        switch phase {
        case .waitingForDevice: message = "У Meta AI нет активных очков для сеанса"
        case .startingSession: message = "Сеанс Ray-Ban не запустился"
        case .startingStream where voiceCameraSession && journalPhoto != nil:
            message = "Фото с очков не успело передаться через Bluetooth"
        case .startingStream: message = "Видео запущено, первый кадр не пришёл"
        case .waitingToStream: message = "Очки не вернулись к сеансу камеры"
        default: message = "Meta AI не завершила подтверждение"
        }
        stop(message: message, reason: "timeout")
    }

    private func reportDevices() {
        guard let wearables else { return }
        let selected = deviceSelector?.activeDevice != nil
        if hasEligibleDevice != selected { hasEligibleDevice = selected }
        let states = discoveredDevices.map { identifier -> [String] in
            guard let device = wearables.deviceForIdentifier(identifier) else { return ["unavailable", "unknown"] }
            return [code(device.linkState), code(device.compatibility())]
        }
        deviceReport = states.map { $0.joined(separator: " / ") }.joined(separator: " · ")
        guard startup.phase != .idle else { return }
        let snapshot = [selected ? "active" : "waiting"] + states.flatMap { $0 }
        guard snapshot != lastDeviceReport else { return }
        lastDeviceReport = snapshot
        record("selector", result: snapshot[0], count: states.count)
        for (index, state) in states.enumerated() {
            record("link", result: state[0], count: index + 1)
            record("compatibility", result: state[1], count: index + 1)
        }
        if startup.phase == .waitingForDevice, !selected, !states.isEmpty,
           states.allSatisfy({ $0[1] == "deviceupdaterequired" }) {
            stop(message: "Эта версия SDK Meta требует другую прошивку очков", reason: "firmware_required")
        }
    }

    private func reportRegistration(_ state: RegistrationState) {
        let result = state == .registered ? "registered" : state == .registering ? "registering" : "unregistered"
        record("registration", result: result)
    }

    private func code(_ value: Any) -> String {
        let letters = Set("abcdefghijklmnopqrstuvwxyz0123456789_.-")
        let description = String(describing: value).lowercased()
        let name = String(description.prefix { letters.contains($0) }.prefix(70))
        return name.first?.isLetter == true ? name : "unknown"
    }

    private func record(_ event: String, result: String, count: Int? = nil) {
        BFA7Diagnostics.shared.record("meta.camera." + event, result: result, count: count)
        #if GAGA_LEO_JOURNAL
        if voiceCameraSession || voiceVideoStream {
            let details = count.map { " count=\($0)" } ?? ""
            GagarkaLeoMediaLog.record("camera \(operationID) \(event)=\(result)\(details)")
        }
        #endif
    }

    private func fail(_ step: String, error: Error) {
        record(step + "_error", result: code(error), count: (error as NSError).code)
        stop(message: error.localizedDescription, reason: step)
    }

    private func finishVoiceCapture(reason: String, stopPhoto: Bool = false, completion: @escaping () -> Void) {
        guard voiceCaptureDidStop == nil else { return }
        record("attempt", result: reason, count: frameCount)
        monitor?.cancel()
        monitor = nil
        voiceCaptureDidStop = completion
        guard let camera else {
            completeVoiceCameraStop()
            return
        }
        let id = operationID
        voiceCameraStopTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.operationID == id else { return }
            self.stop(reason: "voice_camera_stop_timeout")
        }
        camera.statePublisher.listen { [weak self] state in
            Task { @MainActor in
                guard let self, self.operationID == id, self.voiceCaptureDidStop != nil,
                      state == .stopped else { return }
                self.completeVoiceCameraStop()
            }
        }.store(in: cameraListeners)
        if stopPhoto { camera.photo.stop() }
        if voiceVideoStream { record("stream", result: "stop_camera") }
        camera.stop()
        if camera.state == .stopped { completeVoiceCameraStop() }
    }

    private func completeVoiceCameraStop() {
        let completion = voiceCaptureDidStop
        voiceCaptureDidStop = nil
        let interruptedPhoto = journalPhoto
        journalPhoto = nil
        resetCapture()
        interruptedPhoto?(nil, .now)
        camera = nil
        status = "Камера выключена · сеанс Ray-Ban открыт"
        completion?()
    }

    func stop(message: String = "Камера отключена", reason: String = "stopped") {
        let captureCompletion = voiceCaptureDidStop
        voiceCaptureDidStop = nil
        defer { captureCompletion?() }
        #if GAGA_LEO_JOURNAL
        if commandVideoPhase == .recording {
            finalizeCommandVideo()
        } else {
            abortCommandVideo(.failed(message))
        }
        #endif
        let interruptedPhoto = journalPhoto
        journalPhoto = nil
        photoRequestedAt = nil
        interruptedPhoto?(nil, .now)
        if startup.phase != .idle { record("attempt", result: reason, count: frameCount) }
        if voiceVideoStream { record("stream", result: "stop_session") }
        voiceCameraSession = false
        resetCapture()
        status = message
        guard let session else { releaseSession(); return }
        if session.state == .stopped || session.state == .idle {
            releaseSession()
        } else if !isStopping {
            isStopping = true
            session.stop()
            if session.state == .stopped { releaseSession() }
        }
    }

    private func resetCapture() {
        voiceVideoReady = false
        voiceVideoStream = false
        voiceVideoPhotoTimeout?.cancel()
        voiceVideoPhotoTimeout = nil
        operationID = UUID()
        startup.phase = .idle
        monitor?.cancel()
        monitor = nil
        permissionTask?.cancel()
        permissionTask = nil
        cameraListeners.clear()
        preview = nil
        isStarting = false
        voiceCameraStopTimeout?.cancel()
        voiceCameraStopTimeout = nil
        photoRequestedAt = nil
    }

    private func releaseSession() {
        sessionListeners.clear()
        camera = nil
        session = nil
        hasSession = false
        isStopping = false
    }
}

@MainActor
struct GagarkaMetaCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = GagarkaMetaCamera.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(camera.status)
                        .accessibilityIdentifier("meta-camera-status")
                    if camera.registrationState == .registered {
                        Text("Очков найдено: \(camera.discoveredDeviceCount) · Активные очки: \(camera.hasEligibleDevice ? "да" : "ожидание")")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if !camera.deviceReport.isEmpty {
                            Text(camera.deviceReport)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let preview = camera.preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel("Видео с камеры очков")
                    }
                    if camera.isStarting || camera.hasSession {
                        Button("Стоп") { camera.stop() }
                            .disabled(camera.isStopping)
                    } else {
                        Button(camera.registrationState == .registered ? "Показать видео с очков" : "Подключить через Meta AI") {
                            Task { await camera.connectOrPreview() }
                        }
                        .disabled(camera.registrationState == nil || camera.registrationState == .registering)
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Ray-Ban Meta")
            .toolbar { Button("Готово") { dismiss() } }
        }
        .task { await camera.observeRegistration() }
        .task { await camera.observeDeviceAvailability() }
        .task { await camera.observeDiscoveredDevices() }
        .onChange(of: scenePhase, initial: true) { _, phase in camera.setScenePhase(phase) }
        .onDisappear { camera.stop() }
    }
}
