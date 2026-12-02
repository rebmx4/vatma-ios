import Accelerate
import AVFoundation
import BackgroundTasks
import CoreLocation
import CoreMotion
import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

@available(iOS 26.0, *)
@MainActor
final class GagarkaLeoJournal: ObservableObject {
    static let shared = GagarkaLeoJournal()
    nonisolated static let uploadTaskIdentifier = "ru.atma.gaga.leo.upload"
    private static let dailyEnabledKey = "leo.dailyUpload.enabled"
    private static let dailyMinuteKey = "leo.dailyUpload.minute"
    private static let dailyConfiguredKey = "leo.dailyUpload.configuredAt"
    private static let dailyAttemptKey = "leo.dailyUpload.lastAttempt"
    private static let uploadSuccessKey = "leo.upload.lastSuccess"
    @Published private(set) var status = "Дневник выключен"
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var paired = GagarkaLeoReceiver.stored() != nil
    @Published private(set) var pending = 0
    @Published private(set) var pendingPhotos = 0
    @Published private(set) var pendingSteps = 0
    @Published private(set) var stepsEnabled = UserDefaults.standard.bool(forKey: "leo.steps.enabled")
    @Published private(set) var stepsToday: Int?
    @Published private(set) var stepStatus: String?
    @Published private(set) var routeTracking = false
    @Published private(set) var routeRevision = 0
    @Published private(set) var routeStatus: String?
    @Published private(set) var transcriptRevision = 0
    @Published private(set) var isMediaTesting = false
    let mediaTester = GagarkaLeoMediaTest()
    private var mediaCommandsVisible = false
    private var resumeMediaCommands = false
    #if GAGA_META_VOICE_TEST
    @Published private(set) var voiceTestAudioStatus: String?
    private var pendingVoiceTest: (started: Date, source: String)?
    #endif
    @Published var capturesPhotos = UserDefaults.standard.bool(forKey: "leo.capturePhotos") {
        didSet {
            UserDefaults.standard.set(capturesPhotos, forKey: "leo.capturePhotos")
            if !capturesPhotos { GagarkaMetaCamera.shared.cancelJournalPhoto() }
        }
    }
    @Published private(set) var photoStatus: String?
    @Published private(set) var lastPhotoData: Data?
    @Published private(set) var inputName: String?
    @Published private(set) var pairingStatus: String?
    @Published private(set) var pairingInProgress = false
    @Published private(set) var speechStatus: String?
    @Published private(set) var speechPhase: String?
    @Published private(set) var microphoneLevel: Int?
    @Published private(set) var inputRate: Int?
    @Published private(set) var rmsLevel: Int?
    @Published private(set) var spectrumBands: [GagarkaLeoSpectrum.Band] = []
    @Published private(set) var latestTranscript: String?
    @Published private(set) var draftTranscript: String?
    @Published var preferPCRecognition = UserDefaults.standard.bool(forKey: "leo.preferPCRecognition") {
        didSet { UserDefaults.standard.set(preferPCRecognition, forKey: "leo.preferPCRecognition") }
    }
    @Published private(set) var speechSeconds: Double = 0
    @Published private(set) var quietSeconds: Double = 0
    @Published private(set) var noSignalSeconds: Double = 0
    @Published private(set) var deliveryStatus: String?
    @Published private(set) var uploading = false
    @Published private(set) var dailyUploadEnabled = UserDefaults.standard.bool(forKey: GagarkaLeoJournal.dailyEnabledKey)
    @Published private(set) var dailyUploadMinute = UserDefaults.standard.object(forKey: GagarkaLeoJournal.dailyMinuteKey) as? Int ?? 21 * 60
    @Published private(set) var lastUpload = UserDefaults.standard.object(forKey: GagarkaLeoJournal.uploadSuccessKey) as? Date

    private let processor = GagarkaLeoVoiceProcessing()
    private let delivery = GagarkaLeoNotesDelivery.shared
    private let location = GagarkaLeoLocation()
    private let audio = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var writer: AsyncStream<AudioPacket>.Continuation?
    private var consumer: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var dailyTimer: Task<Void, Never>?
    private var scheduledRefresh: Date?
    private var foreground = false
    private var preparation: Task<Void, Never>?
    private var preferredUID: String?
    private var commandMicIsPhone = false
    private var lastCommandAudioAt: ContinuousClock.Instant?
    private var attempt = UUID()
    private let pedometer = CMPedometer()
    private var stepUpdates: UUID?
    private var stepDisplayDay: Date?
    private var stepsViewVisible = false
    private lazy var spectrum = GagarkaLeoSpectrum()
    private var conversation = UUID()
    private var lastSpeechEnd: Date?
    private var lastPhotoAttempt: Date?
    private var waitingForPhoto = false
    private var singleDialogueStarted: Date?

    private struct AudioPacket: Sendable {
        let samples: [Float]
        let endTime: Date
        let receivedAt: ContinuousClock.Instant
    }

    func refresh() async {
        pending = await delivery.pendingCount()
        pendingPhotos = await delivery.pendingPhotoCount()
        pendingSteps = await delivery.pendingStepCount()
        updateDailyUpload()
    }

    func saveCallTranscript(_ parts: [GagarkaLeoCallPart], at date: Date) async throws {
        try await delivery.enqueueCall(parts, at: date, timeZone: .current)
        transcriptRevision += 1
        await refresh()
    }

    func setRouteTracking(_ enabled: Bool) {
        routeTracking = enabled
        routeStatus = nil
        location.setRouteRecording(enabled ? { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                do {
                    try await self.delivery.appendRoute(point)
                    self.routeRevision += 1
                } catch {
                    self.routingFailed()
                }
            }
        } : nil, unavailable: { [weak self] in
            self?.routingFailed("Разреши геопозицию «Гаге» в настройках iPhone.")
        })
    }

    private func routingFailed(_ message: String = "Маршрут не сохранился. Проверь свободное место на iPhone.") {
        setRouteTracking(false)
        routeStatus = message
    }

    struct DailySteps: Identifiable {
        let day: Date
        let count: Int?
        var id: Date { day }
    }

    func weeklySteps(endingOn day: Date) async -> [DailySteps] {
        guard canQuerySteps else { return [] }
        let calendar = Calendar.current
        let selected = calendar.startOfDay(for: day)
        var week: [DailySteps] = []
        for offset in -6...0 {
            guard !Task.isCancelled,
                  let start = calendar.date(byAdding: .day, value: offset, to: selected),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { break }
            let count = await querySteps(from: start, to: min(end, .now))
            week.append(DailySteps(day: start, count: count))
        }
        return week
    }

    func pair(_ pairing: String) async -> Bool {
        guard !running, !busy, !pairingInProgress, !uploading else { return false }
        guard let receiver = GagarkaLeoReceiver(pairing: pairing) else {
            pairingStatus = "Код неполный или содержит лишние символы. Отсканируй QR с ПК или вставь код целиком."
            return false
        }
        pairingInProgress = true
        pairingStatus = "Проверяю подключение к Obsidian…"
        defer { pairingInProgress = false }
        do {
            try await delivery.configure(receiver)
            paired = true
            pairingStatus = "Приёмник Obsidian подключён"
            await refresh()
            return true
        } catch GagarkaLeoDeliveryError.rejected {
            pairingStatus = "Приёмник ответил, но отклонил подключение. Используй актуальный QR с ПК."
        } catch GagarkaLeoDeliveryError.storage {
            pairingStatus = "iPhone не смог сохранить подключение. Повтори после разблокировки."
        } catch GagarkaLeoDeliveryError.certificatePin {
            pairingStatus = "Сертификат ПК не совпадает с QR. Открой актуальный QR на ПК."
        } catch GagarkaLeoDeliveryError.certificateTrust {
            pairingStatus = "iPhone не подтвердил сертификат приёмника."
        } catch let error as URLError {
            pairingStatus = "Ошибка подключения к приёмнику (\(error.code.rawValue))."
        } catch {
            pairingStatus = "Приёмник недоступен. Проверь Tailscale и ПК."
        }
        return false
    }

    func start(singleDialogue: Bool = false, voiceLaunchAt: Date? = nil, testMediaCommands: Bool = false) {
        guard !running, !busy, !pairingInProgress else { return }
        isMediaTesting = testMediaCommands
        #if GAGA_META_VOICE_TEST
        if singleDialogue {
            let source = voiceLaunchAt == nil ? "manual" : "meta"
            pendingVoiceTest = (voiceLaunchAt ?? .now, source)
            voiceTestAudioStatus = "Подключаю микрофон"
            BFA7Diagnostics.shared.record("leo.wake.start", result: source)
        }
        #endif
        busy = true
        lastSpeechEnd = nil
        lastPhotoAttempt = nil
        readStatistics(on: .now)
        speechStatus = nil
        draftTranscript = nil
        deliveryStatus = nil
        status = "Готовлю распознавание на iPhone"
        let id = UUID()
        attempt = id
        preparation = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw GagarkaLeoVoiceError.microphone }
                try Task.checkCancellation()
                if testMediaCommands {
                    try await mediaTester.prepare()
                } else if !preferPCRecognition || !paired {
                    try await processor.prepare()
                }
                try Task.checkCancellation()
                guard attempt == id else { return }
                if !testMediaCommands { location.start() }
                singleDialogueStarted = singleDialogue ? .now : nil
                running = true
                watch()
            } catch {
                guard attempt == id else { return }
                isMediaTesting = false
                detach()
                status = error.localizedDescription
            }
            if attempt == id {
                preparation = nil
                busy = false
            }
        }
    }

    func stop() {
        guard running || (busy && preparation != nil) else { return }
        attempt = UUID()
        preparation?.cancel()
        preparation = nil
        watcher?.cancel()
        watcher = nil
        running = false
        if isMediaTesting { mediaTester.stop() }
        isMediaTesting = false
        singleDialogueStarted = nil
        #if GAGA_META_VOICE_TEST
        pendingVoiceTest = nil
        #endif
        GagarkaMetaCamera.shared.cancelJournalPhoto()
        busy = true
        status = "Завершаю запись"
        engine?.stop()
        writer?.finish()
        let recording = consumer
        Task {
            await recording?.value
            detach()
            location.stop()
            do {
                try await delivery.finishDraft()
                status = "Дневник выключен"
                busy = false
                resumeMediaCommandsIfNeeded()
                await refresh()
                return
            } catch {
                status = "Дневник выключен · проверь место на iPhone"
            }
            busy = false
            resumeMediaCommandsIfNeeded()
        }
    }

    private func watch() {
        let id = attempt
        watcher = Task {
            var nextReconnect = Date.distantPast
            var previousCheck = Date()
            var preferPhoneForVideo = false
            while !Task.isCancelled, attempt == id, running {
                let now = Date()
                if let started = singleDialogueStarted, speechPhase == nil {
                    let idleSince = lastSpeechEnd ?? started
                    if now.timeIntervalSince(idleSince) >= (lastSpeechEnd == nil ? 30 : 20) {
                        stop()
                        return
                    }
                }
                let videoOpen = isMediaTesting && GagarkaMetaCamera.shared.hasVoiceVideoStream
                let routeReady = hasSelectedInput
                let noCommandAudio = lastCommandAudioAt.map { ContinuousClock.now - $0 > .milliseconds(1_250) } ?? true
                let inputStopped = engine?.isRunning != true || !routeReady
                    || (videoOpen && commandMicIsPhone && noCommandAudio)
                let usePhone = videoOpen && (preferPhoneForVideo || inputStopped || noCommandAudio)
                if usePhone != preferPhoneForVideo {
                    preferPhoneForVideo = usePhone
                    nextReconnect = .distantPast
                    GagarkaLeoMediaLog.record(usePhone ? "audio using_iphone_during_video" : "audio returning_to_rayban")
                }
                if isMediaTesting { mediaTester.checkAudioInput(routeReady: routeReady, fromPhone: commandMicIsPhone) }
                if !routeReady, !isMediaTesting {
                    recordActivity(at: now, voiced: 0, quiet: 0, noSignal: now.timeIntervalSince(previousCheck))
                }
                previousCheck = now
                if engine != nil, inputStopped || commandMicIsPhone != usePhone {
                    if !isMediaTesting { GagarkaMetaCamera.shared.cancelJournalPhoto() }
                    detach(keepAudioSession: videoOpen)
                    status = usePhone ? "Подключаю микрофон iPhone для команд" : "Пауза · жду Bluetooth-микрофон Ray-Ban"
                }
                if engine == nil, Date() >= nextReconnect {
                    do {
                        try await connect(attempt: id, usePhone: usePhone)
                    } catch {
                        guard !Task.isCancelled, attempt == id else { return }
                        detach(keepAudioSession: videoOpen)
                        status = usePhone ? "Пауза · жду микрофон iPhone" : "Пауза · жду Bluetooth-микрофон Ray-Ban"
                        nextReconnect = Date().addingTimeInterval(videoOpen ? 0.5 : 8)
                    }
                }
                try? await Task.sleep(for: isMediaTesting ? .milliseconds(250) : .seconds(2))
            }
        }
    }

    private var hasSelectedInput: Bool {
        guard let preferredUID else { return false }
        let expectedPort: AVAudioSession.Port = commandMicIsPhone ? .builtInMic : .bluetoothHFP
        return audio.currentRoute.inputs.contains { $0.portType == expectedPort && $0.uid == preferredUID }
    }

    private func connect(attempt id: UUID, usePhone: Bool) async throws {
        let options: AVAudioSession.CategoryOptions = usePhone ? [.mixWithOthers] : [.allowBluetoothHFP, .mixWithOthers]
        try audio.setCategory(.playAndRecord, mode: .default, options: options)
        try audio.setActive(true)
        let inputs = audio.availableInputs?.filter { port in
            if usePhone { return port.portType == .builtInMic }
            let name = port.portName.lowercased()
            return port.portType == .bluetoothHFP &&
                ["ray-ban", "ray ban", "rb meta", "wayfarer", "headliner", "skyler"].contains { name.contains($0) }
        } ?? []
        guard inputs.count == 1, let chosen = inputs.first else { throw GagarkaLeoVoiceError.glasses }
        try audio.setPreferredInput(chosen)
        commandMicIsPhone = usePhone
        preferredUID = chosen.uid
        for _ in 0..<16 where !hasSelectedInput {
            try await Task.sleep(for: .milliseconds(150))
            guard attempt == id else { throw CancellationError() }
        }
        guard hasSelectedInput else { throw GagarkaLeoVoiceError.glasses }
        let recorder = AVAudioEngine()
        let node = recorder.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate >= 8_000, format.channelCount > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw GagarkaLeoVoiceError.format
        }
        let (stream, writer) = AsyncStream.makeStream(of: AudioPacket.self, bufferingPolicy: .bufferingOldest(128))
        self.writer = writer
        engine = recorder
        let capturedPeak = OSAllocatedUnfairLock(initialState: Float.zero)
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { packet, _ in
            guard let channel = packet.floatChannelData?.pointee, packet.frameLength > 0 else { return }
            var peak: Float = 0
            vDSP_maxmgv(channel, 1, &peak, vDSP_Length(packet.frameLength))
            if peak.isFinite {
                capturedPeak.withLock { $0 = max($0, peak) }
            }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(packet.frameLength)))
            let audio = AudioPacket(samples: samples, endTime: Date(), receivedAt: ContinuousClock.now)
            if case .dropped = writer.yield(audio) {
                writer.finish()
            }
        }
        recorder.prepare()
        try recorder.start()
        lastCommandAudioAt = .now
        #if GAGA_META_VOICE_TEST
        if let test = pendingVoiceTest {
            pendingVoiceTest = nil
            let elapsed = max(0, Int(Date.now.timeIntervalSince(test.started) * 1_000))
            voiceTestAudioStatus = "Вход Ray-Ban запущен за \(elapsed) мс"
            BFA7Diagnostics.shared.record("leo.wake.audio_ready", result: test.source, count: elapsed)
        }
        #endif
        inputName = nil
        let rate = format.sampleRate
        inputRate = Int(rate)
        meter = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, engine === recorder else { return }
                let peak = capturedPeak.withLock { value in
                    let measured = value
                    value = 0
                    return measured
                }
                microphoneLevel = hasSelectedInput ? Int((20 * log10(max(0.001, min(1, peak)))).rounded()) : nil
            }
        }
        // Route switches can occur after setPreferredInput returns. Verify the selected source for each packet.
        let commandMode = isMediaTesting
        consumer = Task {
            var samples = [Float]()
            let window = Int(rate * 10)
            var first = Date()
            var timeZone = TimeZone.current
            var fix: GagarkaLeoLocationFix?
            var nextSpectrum = ContinuousClock.now
            defer {
                if !Task.isCancelled, engine === recorder {
                    detach(keepAudioSession: commandMode && GagarkaMetaCamera.shared.hasVoiceVideoStream)
                }
            }
            do {
                for await packet in stream {
                    guard !Task.isCancelled, engine === recorder else { return }
                    if running, !hasSelectedInput {
                        samples.removeAll(keepingCapacity: true)
                        continue
                    }
                    if commandMode {
                        if running, isMediaTesting {
                            lastCommandAudioAt = packet.receivedAt
                            inputName = chosen.portName
                            status = usePhone ? "Слушаю через iPhone" : "Слушаю через Ray-Ban"
                            mediaTester.process(packet.samples, rate: rate, receivedAt: packet.receivedAt, fromPhone: usePhone)
                        }
                        continue
                    }
                    if samples.isEmpty {
                        first = packet.endTime.addingTimeInterval(-Double(packet.samples.count) / rate)
                        timeZone = .current
                        fix = location.snapshot(at: first)
                    }
                    if running {
                        inputName = chosen.portName
                        status = "Слушаю через Ray-Ban"
                    }
                    let instant = ContinuousClock.now
                    if foreground, instant >= nextSpectrum, !packet.samples.isEmpty {
                        nextSpectrum = instant.advanced(by: .milliseconds(250))
                        spectrumBands = spectrum?.bands(packet.samples, sampleRate: rate) ?? []
                        rmsLevel = Int(decibels(vDSP.rootMeanSquare(packet.samples)).rounded())
                    }
                    samples.append(contentsOf: packet.samples)
                    guard samples.count >= window else { continue }
                    let chunk = Array(samples.prefix(window))
                    samples.removeFirst(window)
                    try await recognize(chunk, rate: rate, at: first, timeZone: timeZone, location: fix)
                    first = first.addingTimeInterval(Double(window) / rate)
                    fix = location.snapshot(at: first)
                }
                guard !Task.isCancelled, engine === recorder else { return }
                if !samples.isEmpty {
                    try await recognize(samples, rate: rate, at: first, timeZone: timeZone, location: fix)
                }
                if running { status = "Пауза · iPhone не успевает обработать звук" }
            } catch {
                guard !Task.isCancelled, engine === recorder else { return }
                status = error.localizedDescription
                if running {
                    running = false
                    location.stop()
                }
            }
        }
    }

    private func recognize(_ samples: [Float], rate: Double, at time: Date,
                           timeZone: TimeZone, location fix: GagarkaLeoLocationFix?) async throws {
        let interval = max(1, Int(rate * 0.02))
        var voicedFrames = 0
        var start = 0
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            while start < buffer.count {
                let size = min(interval, buffer.count - start)
                var rms: Float = 0
                vDSP_rmsqv(base + start, 1, &rms, vDSP_Length(size))
                if decibels(rms) >= -56 { voicedFrames += size }
                start += size
            }
        }
        let duration = Double(samples.count) / rate
        let voiced = Double(voicedFrames) / rate
        recordActivity(at: time, voiced: voiced, quiet: duration - voiced)
        guard voiced >= 0.06 else {
            speechStatus = "Ожидаю речь"
            return
        }
        speechPhase = "Расшифровываю на iPhone"
        draftTranscript = nil
        defer { speechPhase = nil }
        let session = attempt
        var source = "iPhone"
        var text = ""
        if preferPCRecognition, paired {
            speechPhase = "Расшифровываю на ПК · GigaAM"
            do {
                let wav = try await processor.wavForPC(samples, rate: rate)
                text = try await delivery.recognizeOnPC(wav)
                if !text.isEmpty { source = "ПК · GigaAM" }
                speechPhase = "GigaAM не вернул текст · пробую iPhone"
            } catch {
                try Task.checkCancellation()
                speechPhase = "ПК недоступен · пробую iPhone"
            }
        }
        let attemptedPC = preferPCRecognition && paired
        if text.isEmpty {
            try await processor.prepare()
            text = try await processor.transcribe(samples, rate: rate) { [weak self] draft in
                guard let self, self.attempt == session else { return }
                self.draftTranscript = draft
            }
        }
        try Task.checkCancellation()
        if text.isEmpty {
            let db = Int(decibels(vDSP.rootMeanSquare(samples)).rounded())
            speechStatus = "\(attemptedPC ? "ПК и iPhone" : "iPhone") не вернули итоговый текст · \(Int(rate)) Гц · \(db) дБFS"
            return
        }
        draftTranscript = nil
        if lastSpeechEnd.map({ time.timeIntervalSince($0) >= 20 }) ?? true {
            conversation = UUID()
            lastPhotoAttempt = nil
        }
        lastSpeechEnd = time.addingTimeInterval(duration)
        try await delivery.enqueue(text: text, at: time, duration: duration, conversation: conversation,
                                   timeZone: timeZone, location: fix)
        transcriptRevision += 1
        latestTranscript = text
        speechStatus = "Текст распознан · \(source)"
        await refresh()
        if capturesPhotos, running {
            await capturePhotoIfDue()
        }
    }

    private func capturePhotoIfDue() async {
        let now = Date()
        guard !waitingForPhoto, lastPhotoAttempt.map({ now.timeIntervalSince($0) >= 9.9 }) ?? true else { return }
        lastPhotoAttempt = now
        guard foreground else {
            photoStatus = "Кадр пропущен · экран заблокирован или «Гага» свёрнута"
            return
        }
        waitingForPhoto = true
        photoStatus = "Камера очков снимает"
        let identity = conversation
        await GagarkaMetaCamera.shared.captureJournalPhoto { [weak self] bytes, time in
            guard let self else { return }
            self.waitingForPhoto = false
            guard let bytes else {
                self.photoStatus = "Кадр не получен · проверь связь и разрешение камеры Ray-Ban"
                return
            }
            Task {
                do {
                    try await self.delivery.savePhoto(bytes, conversation: identity, capturedAt: time)
                    self.lastPhotoData = bytes
                    self.photoStatus = "Кадр сохранён · \(time.formatted(date: .omitted, time: .standard))"
                    await self.refresh()
                } catch { self.photoStatus = "Не удалось сохранить кадр" }
            }
        }
    }

    private func detach(keepAudioSession: Bool = false) {
        if isMediaTesting { mediaTester.endRecognition() }
        #if GAGA_META_VOICE_TEST
        let hadEngine = engine != nil
        #endif
        consumer?.cancel()
        consumer = nil
        meter?.cancel()
        meter = nil
        microphoneLevel = nil
        inputRate = nil
        rmsLevel = nil
        spectrumBands = []
        speechPhase = nil
        writer?.finish()
        writer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        preferredUID = nil
        commandMicIsPhone = false
        lastCommandAudioAt = nil
        inputName = nil
        if keepAudioSession { return }
        do {
            try audio.setActive(false, options: .notifyOthersOnDeactivation)
            #if GAGA_META_VOICE_TEST
            if hadEngine {
                voiceTestAudioStatus = "Аудиосессия выключена"
                BFA7Diagnostics.shared.record("leo.wake.audio_off")
            }
            #endif
        } catch {
            #if GAGA_META_VOICE_TEST
            if hadEngine { BFA7Diagnostics.shared.record("leo.wake.audio_off_failed") }
            #endif
        }
    }

    func setScenePhase(_ phase: ScenePhase) async {
        foreground = phase == .active
        GagarkaMetaCamera.shared.setScenePhase(phase)
        if phase == .background, isMediaTesting {
            resumeMediaCommands = mediaCommandsVisible
            stop()
        }
        if foreground {
            readStatistics(on: .now)
            resumeMediaCommandsIfNeeded()
        }
        updateStepMonitoring()
        await refresh()
    }

    func setMediaCommandsVisible(_ visible: Bool) {
        mediaCommandsVisible = visible
        if !visible {
            resumeMediaCommands = false
            if isMediaTesting { stop() }
        }
    }

    private func resumeMediaCommandsIfNeeded() {
        guard foreground, mediaCommandsVisible, resumeMediaCommands, !running, !busy, !pairingInProgress else { return }
        resumeMediaCommands = false
        start(testMediaCommands: true)
    }

    func setStepsEnabled(_ enabled: Bool) {
        stepsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "leo.steps.enabled")
        if enabled { UserDefaults.standard.set(Date(), forKey: "leo.steps.enabledAt") }
        stepsToday = nil
        stepStatus = nil
        updateStepMonitoring()
        updateDailyUpload()
    }

    func setStepsViewVisible(_ visible: Bool) {
        stepsViewVisible = visible
        updateStepMonitoring()
    }

    func updateStepMonitoring() {
        pedometer.stopUpdates()
        stepUpdates = nil
        guard foreground, stepsViewVisible, stepsEnabled else { return }
        guard CMPedometer.isStepCountingAvailable() else {
            stepStatus = "Шагомер недоступен на этом устройстве"
            return
        }
        let status = CMPedometer.authorizationStatus()
        guard status != .denied, status != .restricted else {
            stepStatus = "Разреши доступ к «Движению и фитнесу» в настройках iPhone"
            return
        }
        let start = Calendar.current.startOfDay(for: .now)
        if stepDisplayDay != start {
            stepDisplayDay = start
            stepsToday = nil
        }
        let observation = UUID()
        stepUpdates = observation
        pedometer.startUpdates(from: start) { [weak self] data, error in
            let count = data?.numberOfSteps.intValue
            let end = data?.endDate
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.stepUpdates == observation else { return }
                guard Calendar.current.isDateInToday(start) else {
                    self.stepsToday = nil
                    self.updateStepMonitoring()
                    return
                }
                if let count, let end {
                    await self.saveStepCount(count, day: start, measuredAt: end)
                } else if failed {
                    self.stepStatus = CMPedometer.authorizationStatus() == .denied
                        ? "Разреши доступ к «Движению и фитнесу» в настройках iPhone"
                        : "Данные шагомера пока недоступны"
                }
            }
        }
    }

    private var canQuerySteps: Bool {
        stepsEnabled && CMPedometer.isStepCountingAvailable() && CMPedometer.authorizationStatus() == .authorized
    }

    var hasPendingUpload: Bool { pending > 0 || pendingPhotos > 0 || pendingSteps > 0 || canQuerySteps }

    private func saveStepCount(_ count: Int, day: Date, measuredAt: Date) async {
        if Calendar.current.isDateInToday(day) { stepsToday = count }
        do {
            try await delivery.saveSteps(count, for: day, measuredAt: measuredAt)
            stepStatus = nil
            pendingSteps = await delivery.pendingStepCount()
            updateDailyUpload()
        } catch { stepStatus = "Не удалось сохранить шаги. Проверь место на iPhone." }
    }

    private func captureStepsBeforeUpload() async {
        guard canQuerySteps else { return }
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var days = [(today, now)]
        if let enabledAt = UserDefaults.standard.object(forKey: "leo.steps.enabledAt") as? Date,
           enabledAt < today, let yesterday = calendar.date(byAdding: .day, value: -1, to: today) {
            days.insert((yesterday, today), at: 0)
        }
        for (start, end) in days {
            let count = await querySteps(from: start, to: end)
            if Task.isCancelled || !stepsEnabled { return }
            if let count { await saveStepCount(count, day: start, measuredAt: end) }
        }
    }

    private func querySteps(from start: Date, to end: Date) async -> Int? {
        await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                continuation.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    private func decibels(_ amplitude: Float) -> Float {
        20 * log10(max(0.001, min(1, amplitude)))
    }

    private func statisticsKey(_ time: Date) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: time)
        return "leo.activity.\(day.year ?? 0).\(day.month ?? 0).\(day.day ?? 0)"
    }

    private func readStatistics(on time: Date) {
        let values = UserDefaults.standard.array(forKey: statisticsKey(time)) as? [Double]
        speechSeconds = values?.first ?? 0
        quietSeconds = values.flatMap { $0.count > 1 ? $0[1] : nil } ?? 0
        noSignalSeconds = values.flatMap { $0.count > 2 ? $0[2] : nil } ?? 0
    }

    private func recordActivity(at time: Date, voiced: Double, quiet: Double, noSignal: Double = 0) {
        let key = statisticsKey(time)
        var values = UserDefaults.standard.array(forKey: key) as? [Double] ?? []
        if values.count < 3 { values += [Double](repeating: 0, count: 3 - values.count) }
        values[0] += voiced
        values[1] += quiet
        values[2] += max(0, noSignal)
        UserDefaults.standard.set(values, forKey: key)
        if Calendar.current.isDateInToday(time) { readStatistics(on: time) }
    }

    func setDailyUploadEnabled(_ enabled: Bool) {
        dailyUploadEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.dailyEnabledKey)
        UserDefaults.standard.set(Date(), forKey: Self.dailyConfiguredKey)
        updateDailyUpload()
    }

    var dailyUploadTime: Date {
        get {
            Calendar.current.date(bySettingHour: dailyUploadMinute / 60, minute: dailyUploadMinute % 60,
                                  second: 0, of: .now) ?? .now
        }
        set {
            let time = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            dailyUploadMinute = (time.hour ?? 21) * 60 + (time.minute ?? 0)
            UserDefaults.standard.set(dailyUploadMinute, forKey: Self.dailyMinuteKey)
            UserDefaults.standard.set(Date(), forKey: Self.dailyConfiguredKey)
            updateDailyUpload()
        }
    }

    private func nextDailyUpload(at now: Date) -> Date? {
        guard dailyUploadEnabled, paired, hasPendingUpload else { return nil }
        let defaults = UserDefaults.standard
        return GagarkaLeoUploadSchedule(minuteOfDay: dailyUploadMinute).nextAttempt(
            after: now, since: defaults.object(forKey: Self.dailyConfiguredKey) as? Date ?? now,
            lastAttempt: defaults.object(forKey: Self.dailyAttemptKey) as? Date
        )
    }

    private func updateDailyUpload() {
        let now = Date()
        let next = nextDailyUpload(at: now)
        if next != scheduledRefresh {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.uploadTaskIdentifier)
            scheduledRefresh = next
            if let next {
                let request = BGAppRefreshTaskRequest(identifier: Self.uploadTaskIdentifier)
                request.earliestBeginDate = max(next, now)
                do {
                    try BGTaskScheduler.shared.submit(request)
                } catch {
                    Logger(subsystem: "ru.atma.gaga", category: "LeoUpload")
                        .warning("Daily background refresh unavailable: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        dailyTimer?.cancel()
        dailyTimer = nil
        guard let next, (foreground || running), !uploading, !pairingInProgress else { return }
        dailyTimer = Task {
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            // Clear the task handle before sending so rescheduling cannot cancel the upload.
            dailyTimer = nil
            await uploadIfDue()
        }
    }

    func handleBackgroundUpload() async {
        scheduledRefresh = nil
        pending = await delivery.pendingCount()
        pendingPhotos = await delivery.pendingPhotoCount()
        pendingSteps = await delivery.pendingStepCount()
        await uploadIfDue()
        updateDailyUpload()
    }

    private func uploadIfDue() async {
        let now = Date()
        guard !Task.isCancelled, !uploading, !pairingInProgress,
              let next = nextDailyUpload(at: now), next <= now else { return }
        UserDefaults.standard.set(now, forKey: Self.dailyAttemptKey)
        await sendPending(allowPhotoCellular: false)
    }

    func sendPending(allowPhotoCellular: Bool = true) async {
        guard paired, !uploading, !pairingInProgress, hasPendingUpload else { return }
        uploading = true
        deliveryStatus = "Выгружаю записи…"
        await captureStepsBeforeUpload()
        let result = await delivery.flush(allowPhotoCellular: allowPhotoCellular)
        pending = await delivery.pendingCount()
        pendingPhotos = await delivery.pendingPhotoCount()
        pendingSteps = await delivery.pendingStepCount()
        if result.sent > 0 || result.photos > 0 || result.stepDays > 0 {
            let time = Date()
            lastUpload = time
            UserDefaults.standard.set(time, forKey: Self.uploadSuccessKey)
        }
        if result.failed {
            deliveryStatus = "Выгрузка не завершена. Проверь Tailscale и доступность ПК."
        } else if result.sent + result.photos + result.stepDays > 0 {
            deliveryStatus = "Принято · Записи \(result.sent) · Фото \(result.photos) · Дни с шагами \(result.stepDays)"
        } else {
            deliveryStatus = "Новых данных для выгрузки нет"
        }
        uploading = false
        updateDailyUpload()
    }
}

@MainActor
private final class GagarkaLeoLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 50
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        return manager
    }()
    private var requested = false
    private var fixes: [CLLocation] = []
    private var route: ((GagarkaLeoRoutePoint) -> Void)?
    private var routeUnavailable: (() -> Void)?
    private var routeStarted = Date.distantFuture
    private var routeSegment = UUID()
    private var previousRouteTime: Date?

    func start() {
        requested = true
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        locationManagerDidChangeAuthorization(manager)
    }

    func stop() {
        requested = false
        fixes.removeAll()
        locationManagerDidChangeAuthorization(manager)
    }

    func setRouteRecording(_ record: ((GagarkaLeoRoutePoint) -> Void)?, unavailable: (() -> Void)? = nil) {
        route = record
        routeUnavailable = record == nil ? nil : unavailable
        routeStarted = record == nil ? .distantFuture : .now
        routeSegment = UUID()
        previousRouteTime = nil
        manager.desiredAccuracy = record == nil ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = record == nil ? 50 : 25
        manager.activityType = record == nil ? .other : .fitness
        manager.pausesLocationUpdatesAutomatically = record == nil
        if record != nil, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        locationManagerDidChangeAuthorization(manager)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if requested || route != nil, status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            fixes.removeAll()
            if status == .denied || status == .restricted { routeUnavailable?() }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let valid = locations.filter { $0.horizontalAccuracy >= 0 && CLLocationCoordinate2DIsValid($0.coordinate) }
        if requested {
            fixes.append(contentsOf: valid)
            if fixes.count > 20 { fixes.removeFirst(fixes.count - 20) }
        }
        guard let route else { return }
        for location in valid where location.timestamp >= routeStarted && location.horizontalAccuracy <= 100 {
            if let previousRouteTime {
                let gap = location.timestamp.timeIntervalSince(previousRouteTime)
                if gap <= 0 { continue }
                if gap > 600 { routeSegment = UUID() }
            }
            previousRouteTime = location.timestamp
            route(GagarkaLeoRoutePoint(segment: routeSegment, time: location.timestamp,
                                      latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
        }
    }

    func snapshot(at time: Date) -> GagarkaLeoLocationFix? {
        guard let point = fixes.last(where: { (0...600).contains(time.timeIntervalSince($0.timestamp)) }) else {
            return nil
        }
        return GagarkaLeoLocationFix(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude,
                                     accuracyMeters: point.horizontalAccuracy)
    }
}

private struct GagarkaLeoUploadHistory: View {
    @State private var entries: [GagarkaLeoNotesDelivery.Entry] = []
    @State private var receipts: [UUID: GagarkaLeoNotesDelivery.Receipt] = [:]
    @State private var errors: Set<UUID> = []
    @State private var storageError = false

    var body: some View {
        List {
            if storageError {
                Text("Не удалось прочитать историю")
            } else if entries.isEmpty {
                Text("Пока нет расшифровок")
            }
            ForEach(entries) { entry in
                Section {
                    Text(entry.text).textSelection(.enabled)
                    if let receipt = receipts[entry.id] {
                        LabeledContent("Приёмник ПК", value: "Сохранено")
                        LabeledContent("Хранилище на ПК", value: receipt.presentInVault ? "Появилось" : "Ожидает синхронизации")
                        LabeledContent("Разбор", value: receipt.analyzed ? "Готов" : "В ожидании")
                        if let url = obsidianURL(receipt.path) {
                            Link("Открыть заметку в Obsidian", destination: url)
                        }
                    } else {
                        LabeledContent("Доставка", value: entry.delivered ? "Принято на ПК" : "Ожидает выгрузки")
                    }
                    if entry.delivered {
                        Button("Проверить в Obsidian") { Task { await check(entry.id) } }
                    }
                    if errors.contains(entry.id) {
                        Text("Статус недоступен. Проверь Tailscale и ПК.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
        .navigationTitle("История расшифровок")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            entries = try await GagarkaLeoNotesDelivery.shared.recentEntries()
            storageError = false
        } catch { storageError = true }
    }

    private func check(_ id: UUID) async {
        do {
            receipts[id] = try await GagarkaLeoNotesDelivery.shared.receipt(for: id)
            errors.remove(id)
        } catch { errors.insert(id) }
    }

    private func obsidianURL(_ path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "vault", value: "ALI"), URLQueryItem(name: "file", value: path)]
        return components.url
    }
}

@available(iOS 26.0, *)
struct GagarkaLeoJournalView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var journal = GagarkaLeoJournal.shared
    @ObservedObject private var glasses = GagarkaMetaCamera.shared
    @State private var pairing = ""
    @State private var showsPairingCode = false
    @State private var scansPairingCode = false
    @State private var scannerMessage: String?
    @FocusState private var editingPairingCode: Bool

    private var pairingDisabled: Bool {
        journal.running || journal.busy || journal.pairingInProgress || journal.uploading
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Состояние", value: journal.status)
                    LabeledContent("Связь с очками", value: glasses.selectedName ?? "Нет активных очков в Meta SDK")
                    LabeledContent("Заряд очков", value: glasses.batteryLabel)
                    if let name = journal.inputName {
                        LabeledContent("Микрофон", value: name)
                    }
                    if let level = journal.microphoneLevel {
                        LabeledContent {
                            ProgressView(value: Double(level + 60), total: 60)
                                .frame(width: 80)
                                .accessibilityValue("\(level) дБFS")
                        } label: {
                            Text("Уровень звука")
                        }
                    }
                    if let speech = journal.speechPhase ?? journal.speechStatus {
                        LabeledContent("Распознавание", value: speech)
                    }
                    if let rate = journal.inputRate {
                        LabeledContent("Дискретизация", value: "\(rate) Гц")
                    }
                    if let rms = journal.rmsLevel {
                        LabeledContent("Средний уровень", value: "\(rms) дБFS")
                    }
                    ForEach(journal.spectrumBands) { band in
                        LabeledContent("\(band.lower)–\(band.upper) Гц") {
                            ProgressView(value: band.level)
                        }
                    }
                    if let text = journal.latestTranscript {
                        Text(text).textSelection(.enabled)
                    }
                    if let draft = journal.draftTranscript {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Черновик распознавания").font(.caption).foregroundStyle(.secondary)
                            Text(draft).textSelection(.enabled)
                        }
                    }
                    LabeledContent("Ожидают отправки", value: "\(journal.pending)")
                    if let delivery = journal.deliveryStatus {
                        LabeledContent("Доставка", value: delivery)
                    }
                    if journal.running || journal.busy {
                        Button("Остановить", role: .destructive) { journal.stop() }
                            .disabled(journal.status == "Завершаю запись")
                    } else {
                        Button("Включить дневник") { journal.start() }
                            .disabled(journal.pairingInProgress)
                        Button("Записать один диалог") { journal.start(singleDialogue: true) }
                            .disabled(journal.pairingInProgress)
                    }
                } footer: {
                    Text("Дневник распознаёт все голоса через микрофон очков. В Obsidian отправляются текст, время и доступное местоположение iPhone.")
                }
                #if GAGA_META_VOICE_TEST
                Section("Тест голосового запуска") {
                    if glasses.hasVoiceLaunchConfiguration {
                        Toggle("Запуск через Hey Meta",
                               isOn: Binding(get: { glasses.voiceLaunchEnabled }, set: glasses.setVoiceLaunchEnabled))
                        LabeledContent("Команда Meta", value: glasses.voiceLaunchStatus)
                    } else {
                        Text("Для проверки нужны настройки бета‑канала Meta.")
                    }
                    if let status = journal.voiceTestAudioStatus {
                        LabeledContent("Аудиосессия", value: status)
                    }
                }
                #endif
                Section {
                    Toggle("Распознавать на ПК", isOn: $journal.preferPCRecognition)
                        .disabled(!journal.paired)
                } footer: {
                    Text("Короткие фрагменты речи идут через Tailscale на твой ПК. GigaAM обрабатывает их без сохранения аудио. При недоступности ПК работает диктовка iPhone.")
                }
                Section("Сегодня · оценка по аудиосигналу") {
                    LabeledContent("Речевая активность", value: Duration.seconds(Int(journal.speechSeconds)).formatted(.time(pattern: .hourMinuteSecond)))
                    LabeledContent("Тишина", value: Duration.seconds(Int(journal.quietSeconds)).formatted(.time(pattern: .hourMinuteSecond)))
                    LabeledContent("Нет сигнала", value: Duration.seconds(Int(journal.noSignalSeconds)).formatted(.time(pattern: .hourMinuteSecond)))
                    NavigationLink("История расшифровок") { GagarkaLeoUploadHistory() }
                    NavigationLink("Статистика и маршрут") { GagarkaLeoJournalStatsView(journal: journal) }
                    NavigationLink("Проверить голосовые команды") {
                        GagarkaLeoMediaTestView(journal: journal, tester: journal.mediaTester)
                    }
                }
                Section {
                    NavigationLink("Импортировать звонок") { GagarkaLeoCallImportView(journal: journal) }
                } footer: {
                    Text("Добавь готовую расшифровку или выбери аудиофайл. Для звонков iPhone используй импорт после разговора.")
                }
                Section {
                    Toggle("Считать шаги", isOn: Binding(get: { journal.stepsEnabled }, set: journal.setStepsEnabled))
                    if journal.stepsEnabled {
                        LabeledContent("Шаги сегодня", value: journal.stepsToday?.formatted() ?? "Ожидаю данные")
                        if let text = journal.stepStatus { Text(text).foregroundStyle(.secondary) }
                    }
                    if journal.pendingSteps > 0 {
                        LabeledContent("Дни с шагами в очереди", value: "\(journal.pendingSteps)")
                    }
                } footer: {
                    Text("Шаги измеряет iPhone. При выгрузке в Obsidian появляется сводка по дате.")
                }
                Section {
                    Toggle("Фото во время разговора", isOn: $journal.capturesPhotos)
                    if let status = journal.photoStatus { Text(status) }
                    if let bytes = journal.lastPhotoData, let image = UIImage(data: bytes) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 120)
                    }
                    if journal.pendingPhotos > 0 {
                        LabeledContent("Фото ждут выгрузки", value: "\(journal.pendingPhotos)")
                    }
                } footer: {
                    Text("Кадр после начала разговора и попытки примерно каждые 10 секунд, пока «Гага» открыта.")
                }
                Section {
                    if let message = journal.pairingStatus {
                        Text(message)
                    } else {
                        Text(journal.paired ? "Приёмник подключён" : "Нужен код приёмника с ПК")
                    }
                    pairingControls
                    Button("Выгрузить сейчас") {
                        Task { await journal.sendPending() }
                    }
                    .disabled(!journal.paired || !journal.hasPendingUpload ||
                              journal.uploading || journal.pairingInProgress)
                    Toggle("Ежедневная выгрузка", isOn: Binding(get: { journal.dailyUploadEnabled },
                                                               set: journal.setDailyUploadEnabled))
                    if journal.dailyUploadEnabled {
                        DatePicker("Время выгрузки", selection: $journal.dailyUploadTime, displayedComponents: .hourAndMinute)
                    }
                    if let time = journal.lastUpload {
                        LabeledContent("Последняя успешная выгрузка", value: time.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: {
                    Text("Obsidian")
                } footer: {
                    Text("Для выгрузки нужны Tailscale и доступный ПК. iOS может запустить фоновую отправку позже выбранного времени.")
                }
            }
            .navigationTitle("Дневник Ле")
            .toolbar { Button("Готово") { dismiss() } }
            .task { await journal.refresh() }
            .task { await glasses.observeJournalGlasses() }
            .onAppear { journal.setStepsViewVisible(true) }
            .onDisappear { journal.setStepsViewVisible(false) }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                journal.updateStepMonitoring()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    editingPairingCode = false
                    showsPairingCode = false
                }
            }
            .sheet(isPresented: $scansPairingCode) {
                NavigationStack {
                    GagarkaQRCodeScanner(importCode: { payload in
                        GagarkaLeoReceiver(pairing: payload) == nil ? nil : payload
                    }) { code in
                        scansPairingCode = false
                        submit(code)
                    } unavailable: {
                        scansPairingCode = false
                        scannerMessage = "Камера недоступна. Можно вставить код."
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("QR для Obsidian")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Отмена") { scansPairingCode = false } }
                }
            }
        }
    }

    private var pairingControls: some View {
        Group {
            if DataScannerViewController.isSupported {
                Button("Сканировать QR с ПК", systemImage: "qrcode.viewfinder") {
                    editingPairingCode = false
                    showsPairingCode = false
                    scannerMessage = nil
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video) {
                            if !pairingDisabled { scansPairingCode = true }
                        } else {
                            scannerMessage = "Разреши камеру в настройках iPhone или вставь код."
                        }
                    }
                }
            }
            if let scannerMessage {
                Text(scannerMessage).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Group {
                    if showsPairingCode {
                        TextField("Код приёмника", text: $pairing)
                    } else {
                        SecureField("Код приёмника", text: $pairing)
                    }
                }
                .font(.system(.body, design: .monospaced))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .focused($editingPairingCode)
                .onSubmit { submit(pairing) }
                Button(showsPairingCode ? "Скрыть" : "Показать код") {
                    editingPairingCode = false
                    showsPairingCode.toggle()
                }
                .buttonStyle(.borderless)
            }
            PasteButton(payloadType: String.self) { values in
                if let code = values.first { submit(code) }
            }
            .labelStyle(.titleOnly)
            .accessibilityLabel("Вставить код и подключиться")
            Button("Связать с Obsidian") { submit(pairing) }
                .disabled(pairing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(pairingDisabled)
    }

    private func submit(_ code: String) {
        guard !pairingDisabled, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editingPairingCode = false
        pairing = code
        scannerMessage = nil
        Task {
            if await journal.pair(code) {
                pairing = ""
                showsPairingCode = false
            }
        }
    }
}

@available(iOS 26.0, *)
private struct GagarkaLeoCallImportView: View {
    @ObservedObject var journal: GagarkaLeoJournal
    @State private var processor = GagarkaLeoVoiceProcessing()
    @State private var callDate = Date.now
    @State private var pastedText = ""
    @State private var audioParts: [GagarkaLeoCallPart] = []
    @State private var choosingFile = false
    @State private var audioFile: URL?
    @State private var saving = false
    @State private var status: String?

    private var parts: [GagarkaLeoCallPart] {
        if !audioParts.isEmpty { return audioParts }
        let text = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [GagarkaLeoCallPart(text: text, offset: 0, duration: nil)]
    }

    var body: some View {
        Form {
            Section {
                DatePicker("Дата и время звонка", selection: $callDate, in: ...Date.now)
                Button("Выбрать аудиофайл") { choosingFile = true }
                    .disabled(audioFile != nil || saving)
                if audioFile != nil {
                    ProgressView("Распознаю на iPhone…")
                }
            } footer: {
                Text("Выбирай файл разговора, записанного с согласия участников. «Гага» обрабатывает звук на iPhone. В очередь Obsidian попадает только текст.")
            }
            Section("Расшифровка") {
                if audioParts.isEmpty {
                    PasteButton(payloadType: String.self) { values in
                        if let text = values.first { pastedText = text }
                    }
                    .accessibilityLabel("Вставить расшифровку")
                    TextEditor(text: $pastedText)
                        .frame(minHeight: 130)
                        .accessibilityLabel("Текст разговора")
                        .privacySensitive()
                } else {
                    ForEach(audioParts.indices, id: \.self) { index in
                        Text(audioParts[index].text)
                            .textSelection(.enabled)
                            .privacySensitive()
                    }
                    Button("Очистить расшифровку", role: .destructive) { audioParts = [] }
                }
            }
            .disabled(audioFile != nil || saving)
            Section {
                Button("Добавить в очередь Obsidian") {
                    let transcript = parts
                    let date = callDate
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await journal.saveCallTranscript(transcript, at: date)
                            audioParts = []
                            pastedText = ""
                            status = "Расшифровка в очереди. Можно выгрузить её из дневника."
                        } catch {
                            status = "Не удалось сохранить текст. Расшифровка осталась на экране."
                        }
                    }
                }
                .disabled(parts.isEmpty || audioFile != nil || saving)
                if let status { Text(status).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Импорт звонка")
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url):
                status = nil
                audioFile = url
            case .failure:
                status = "Не удалось открыть файл. Выбери его снова."
            }
        }
        .task(id: audioFile) {
            guard let url = audioFile else { return }
            defer { audioFile = nil }
            do {
                let transcript = try await processor.transcribeCall(at: url)
                try Task.checkCancellation()
                if transcript.isEmpty {
                    status = "Речь в файле не распознана. Можно вставить готовую расшифровку."
                } else {
                    audioParts = transcript
                    pastedText = ""
                }
            } catch is CancellationError {
                return
            } catch {
                status = "Не удалось расшифровать файл на iPhone. Можно вставить готовый текст."
            }
        }
    }
}
