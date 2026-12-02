import AVFoundation
import Contacts
import Speech
import SwiftUI
import Translation
import UIKit

@MainActor
final class GagarkaLeoMediaTest: ObservableObject {
    @Published private(set) var status = "Тест выключен"
    @Published private(set) var heard = ""
    @Published private(set) var photoData: Data?
    @Published private(set) var photoURLs: [URL] = []
    @Published private(set) var clips: [GagarkaLeoClipWriter.Clip] = []
    @Published private(set) var audioActive = false
    @Published private(set) var audioURL: URL?
    @Published private(set) var translationRequest: TranslationRequest?
    @Published private(set) var translatedText: String?
    @Published private(set) var audioInputMessage: String?

    struct TranslationRequest: Identifiable {
        let id = UUID()
        let text: String
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var session = UUID()
    private var lastCommandPosition = 0
    private var lastCommandWordCount = 0
    private var lastAudioAt: ContinuousClock.Instant?
    private var audioInputState: String?
    private var videoStartedInRecognition = false
    private var queuedVideo = false
    private var firstFormat: AVAudioFormat?
    private var retryAfter = Date.distantPast
    private var generation = UUID()
    private var testing = false
    private var photoActive = false
    private var audioFile: AVAudioFile?
    private var audioDeadline: Task<Void, Never>?
    private var spokenAction: Task<Void, Never>?
    private var handledRequest: (recognition: UUID, position: Int)?
    private var armedUntil = Date.distantPast
    private let synthesizer = AVSpeechSynthesizer()

    private var videoPhase: GagarkaLeoVideoPhase { GagarkaMetaCamera.shared.commandVideoPhase }

    func prepare() async throws {
        let permission: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard permission == .authorized else { throw MediaTestError.speechPermission }
        guard recognizer?.supportsOnDeviceRecognition == true else { throw MediaTestError.localSpeech }
        retryAfter = .distantPast
        testing = true
        lastAudioAt = nil
        audioInputState = nil
        audioInputMessage = nil
        GagarkaLeoMediaLog.record("voice session_started")
        heard = ""
        status = "Жду микрофон Ray-Ban"
    }

    func process(_ samples: [Float], rate: Double, receivedAt: ContinuousClock.Instant, fromPhone: Bool) {
        guard testing, !samples.isEmpty else { return }
        let now = ContinuousClock().now
        if videoPhase.canStop, let lastAudioAt, now - lastAudioAt > .milliseconds(750) {
            GagarkaLeoMediaLog.record("audio samples_resumed_after_gap")
        }
        lastAudioAt = now
        recordAudioState(fromPhone ? "iphone_commands" : "rayban_samples")
        if request == nil, Date.now >= retryAfter { beginRecognition() }
        let recordingVideo = videoPhase == .recording
        guard request != nil || audioActive || recordingVideo else { return }
        if firstFormat?.sampleRate != rate {
            firstFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
        }
        guard let firstFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: firstFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?.pointee else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: source.count) }
        }
        if audioActive, !fromPhone { appendAudio(buffer) }
        if !synthesizer.isSpeaking || videoPhase.canStop || audioActive { request?.append(buffer) }
        if recordingVideo, !fromPhone {
            GagarkaMetaCamera.shared.appendCommandAudio(buffer, receivedAt: receivedAt)
        }
    }

    func checkAudioInput(routeReady: Bool, fromPhone: Bool) {
        guard testing else { return }
        if !routeReady {
            recordAudioState(fromPhone ? "iphone_no_samples" : "rayban_route_missing")
        } else if lastAudioAt.map({ ContinuousClock().now - $0 > .seconds(2) }) ?? true {
            recordAudioState(fromPhone ? "iphone_no_samples" : "rayban_no_samples")
        }
    }

    private func recordAudioState(_ state: String) {
        guard audioInputState != state else { return }
        audioInputState = state
        switch state {
        case "iphone_commands": audioInputMessage = "Микрофон iPhone · только команды"
        case "iphone_no_samples": audioInputMessage = "Пока нет звука с микрофона iPhone"
        case "rayban_route_missing": audioInputMessage = "Жду микрофон Ray-Ban"
        case "rayban_no_samples": audioInputMessage = "Пока нет звука с микрофона Ray-Ban"
        default: audioInputMessage = nil
        }
        GagarkaLeoMediaLog.record("audio \(state)")
    }

    private func beginRecognition() {
        guard let recognizer, recognizer.isAvailable else {
            status = "Распознавание команд сейчас недоступно"
            retryAfter = .now.addingTimeInterval(2)
            return
        }
        let sessionID = UUID()
        session = sessionID
        lastCommandPosition = 0
        lastCommandWordCount = 0
        videoStartedInRecognition = false
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.contextualStrings = GagarkaLeoMediaCommand.recognitionPhrases
        request = next
        if status == "Жду микрофон Ray-Ban" || status == "Распознавание команд сейчас недоступно" {
            status = "Слушаю команды"
        }
        task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            let segments = result?.bestTranscription.segments
            let text = segments?.suffix(4).map(\.substring).joined(separator: " ")
            let fullText = result?.bestTranscription.formattedString
            let ended = result?.isFinal == true || error != nil
            let failed = result == nil
            Task { @MainActor in
                guard let self, self.session == sessionID else { return }
                if let text, let fullText {
                    self.recognize(text, fullText: fullText, recognition: sessionID,
                                   isFinal: result?.isFinal == true)
                }
                if ended, self.session == sessionID {
                    self.endRecognition()
                    if failed { self.retryAfter = .now.addingTimeInterval(self.videoPhase.canStop ? 0.25 : 1) }
                }
            }
        }
    }

    private func recognize(_ text: String, fullText: String, recognition: UUID, isFinal: Bool) {
        heard = text
        let candidate = GagarkaLeoMediaCommand.request(in: fullText)
        let pendingRequest: (position: Int, action: GagarkaLeoMediaCommand.Request)? = candidate.flatMap {
            handledRequest?.recognition == recognition && handledRequest?.position == $0.position ? nil : $0
        }
        if videoPhase.canStop || audioActive,
           let words = GagarkaLeoMediaCommand.freshStopWordCount(in: fullText, after: lastCommandWordCount,
                                                                pendingRequestStart: pendingRequest?.position,
                                                                acceptingRevisionOfStart: videoStartedInRecognition) {
            lastCommandWordCount = words
            lastCommandPosition = fullText.utf16.count
            if let candidate { handledRequest = (recognition, candidate.position) }
            perform(.stop)
            return
        }
        if let candidate, candidate.position >= lastCommandPosition {
            if pendingRequest != nil {
                schedule(candidate.action, position: candidate.position, recognition: recognition, isFinal: isFinal)
            }
            return
        }
        spokenAction?.cancel()
        let words = GagarkaLeoMediaCommand.wordCount(in: fullText)
        let armed = Date.now < armedUntil
        guard let command = GagarkaLeoMediaCommand.latest(in: text, canStop: false, armed: armed),
              words > lastCommandWordCount || (armed && words == 1 && command != .wake) else { return }
        lastCommandWordCount = words
        lastCommandPosition = fullText.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        perform(command)
    }

    private func perform(_ command: GagarkaLeoMediaCommand) {
        spokenAction?.cancel()
        armedUntil = command == .wake ? .now.addingTimeInterval(8) : .distantPast
        BFA7Diagnostics.shared.record("leo.media_test.command", result: command.rawValue)
        GagarkaLeoMediaLog.record("command \(command.rawValue)")
        switch command {
        case .photo: takePhoto()
        case .video:
            startVideo()
            if videoPhase.canStop {
                videoStartedInRecognition = true
                return
            }
        case .audio: startAudio()
        case .closeCamera: closeCamera()
        case .wake:
            status = "Лео слушает"
            return
        case .stop:
            if audioActive { stopAudio() }
            else {
                stopVideo()
                return
            }
        }
        // The next command starts with a fresh transcript on the same Ray-Ban audio input.
        // Apple Speech can revise or replace earlier words in a running recognition task.
        endRecognition()
    }

    private func schedule(_ action: GagarkaLeoMediaCommand.Request, position: Int,
                          recognition: UUID, isFinal: Bool) {
        spokenAction?.cancel()
        let id = generation
        spokenAction = Task { [weak self] in
            if !isFinal { try? await Task.sleep(for: .milliseconds(1_100)) }
            guard let self, !Task.isCancelled, self.testing, self.generation == id else { return }
            self.spokenAction = nil
            self.handledRequest = (recognition, position)
            self.armedUntil = .distantPast
            switch action {
            case .translate(let text):
                self.translatedText = nil
                self.translationRequest = TranslationRequest(text: text)
                self.status = "Перевожу на английский"
            case .call(let text):
                await self.call(text, generation: id)
            }
        }
    }

    private func call(_ spoken: String, generation id: UUID) async {
        let number: String
        if let parsed = GagarkaLeoMediaCommand.telephoneNumber(spoken) {
            number = parsed
        } else {
            let store = CNContactStore()
            do {
                let allowed = try await store.requestAccess(for: .contacts)
                guard !Task.isCancelled, testing, generation == id else { return }
                guard allowed else {
                    status = "Для звонка назови номер или разреши доступ к контактам"
                    return
                }
                let name = spoken.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
                let contacts = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name),
                                                        keysToFetch: [CNContactPhoneNumbersKey as CNKeyDescriptor])
                let numbers = Set(contacts.flatMap(\.phoneNumbers).compactMap {
                    GagarkaLeoMediaCommand.telephoneNumber($0.value.stringValue)
                })
                guard numbers.count == 1, let only = numbers.first else {
                    status = "Назови номер целиком: у контакта нет одного подходящего номера"
                    return
                }
                number = only
            } catch {
                guard !Task.isCancelled, testing, generation == id else { return }
                status = "Не удалось прочитать контакты. Назови номер"
                return
            }
        }
        guard !Task.isCancelled, testing, generation == id, let url = URL(string: "tel:" + number) else { return }
        status = "Подтверди звонок на iPhone"
        let opened = await UIApplication.shared.open(url)
        if !opened, testing, generation == id { status = "iPhone не открыл звонок" }
    }

    @available(iOS 18.0, *)
    func translate(with session: TranslationSession) async {
        guard let request = translationRequest else { return }
        do {
            let result = try await session.translate(request.text)
            guard !Task.isCancelled, testing, translationRequest?.id == request.id else { return }
            translatedText = result.targetText
            status = "Перевод готов"
        } catch {
            guard !Task.isCancelled, testing, translationRequest?.id == request.id else { return }
            status = "Перевод недоступен. Проверь, загружены ли русский и английский языки"
        }
    }

    func speakTranslation() {
        guard let translatedText else { return }
        let words = AVSpeechUtterance(string: translatedText)
        words.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(words)
    }

    func closeCamera() {
        queuedVideo = false
        GagarkaMetaCamera.shared.closeVoiceVideoMode()
        status = "Выключаю камеру"
    }

    private func startAudio() {
        guard audioInputState != "iphone_commands" else {
            status = "Для диктофона нужен микрофон Ray-Ban. Закрой поток камеры, чтобы вернуть его."
            return
        }
        guard !audioActive, videoPhase == .idle else { return }
        audioActive = true
        status = "Записываю звук с Ray-Ban. Скажи «Стоп»"
        audioDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { self?.stopAudio() }
        }
    }

    private func appendAudio(_ buffer: AVAudioPCMBuffer) {
        do {
            if audioFile == nil {
                let url = try leoTestMediaURL(fileExtension: "caf")
                audioFile = try AVAudioFile(forWriting: url, settings: buffer.format.settings,
                                            commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            guard let audioFile, audioFile.processingFormat == buffer.format else {
                stopAudio()
                return
            }
            try audioFile.write(from: buffer)
        } catch {
            stopAudio()
            status = "Запись звука прервалась"
        }
    }

    func stopAudio() {
        guard audioActive else { return }
        audioActive = false
        audioDeadline?.cancel()
        audioDeadline = nil
        if let file = audioFile, file.length > 0 { audioURL = file.url }
        let saved = audioFile.map { $0.length > 0 } ?? false
        audioFile = nil
        status = saved ? "Аудиозапись сохранена на iPhone" : "Аудио не записано"
    }

    func endRecognition() {
        session = UUID()
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        firstFormat = nil
    }

    func stop() {
        if testing { GagarkaLeoMediaLog.record("voice session_ended") }
        testing = false
        photoActive = false
        queuedVideo = false
        generation = UUID()
        spokenAction?.cancel()
        spokenAction = nil
        armedUntil = .distantPast
        translationRequest = nil
        synthesizer.stopSpeaking(at: .immediate)
        stopAudio()
        endRecognition()
        GagarkaMetaCamera.shared.stopVoiceMediaTest()
        status = "Тест выключен"
    }

    private func takePhoto() {
        guard !photoActive, videoPhase == .idle || GagarkaMetaCamera.shared.voiceVideoReady else { return }
        photoActive = true
        let start = generation
        status = GagarkaMetaCamera.shared.voiceVideoReady ? "Снимаю фото с активной камеры" :
            "Команда «Фото» получена. Жду снимок по Bluetooth"
        Task {
            guard testing, generation == start else { return }
            await GagarkaMetaCamera.shared.captureJournalPhoto(reuseVoiceSession: true) { [weak self] bytes, _ in
                guard let self, self.generation == start else { return }
                self.photoActive = false
                guard let bytes, UIImage(data: bytes) != nil else {
                    self.status = "Кадр не получен. Проверь связь и разрешение камеры."
                    BFA7Diagnostics.shared.record("leo.media_test.photo", result: "unavailable")
                    GagarkaLeoMediaLog.record("photo failed")
                    return
                }
                self.photoData = bytes
                do {
                    let file = try leoTestMediaURL(fileExtension: "jpg")
                    try bytes.write(to: file, options: .atomic)
                    self.photoURLs.append(file)
                    self.status = "Фото сохранено на iPhone"
                    GagarkaLeoMediaLog.record("photo saved")
                } catch {
                    self.status = "Фото получено. Сохранить файл не удалось."
                    GagarkaLeoMediaLog.record("photo save_failed")
                }
                BFA7Diagnostics.shared.record("leo.media_test.photo", result: "received")
            }
        }
    }

    private func startVideo() {
        if videoPhase == .saving, GagarkaMetaCamera.shared.voiceVideoReady, !photoActive, !audioActive {
            queuedVideo = true
            status = "Следующий ролик начнётся после сохранения текущего"
            return
        }
        guard videoPhase == .idle, !photoActive, !audioActive else { return }
        let id = generation
        status = "Команда «Видео» получена. Жду первый кадр"
        GagarkaLeoMediaLog.record("video audio_at_start=\(audioInputState ?? "unknown")")
        GagarkaMetaCamera.shared.startCommandVideo(onFirstFrame: { [weak self] in
            guard let self, self.generation == id else { return }
            self.status = "Видео записывается. Скажи «Стоп»"
        }) { [weak self] result in
            guard let self else { return }
            if case .saved(let clip) = result { self.clips.append(clip) }
            guard self.generation == id else { return }
            switch result {
            case .saved(let clip):
                let connection = GagarkaMetaCamera.shared.voiceVideoReady ? " · камера готова к следующему ролику" : ""
                self.status = "Видео сохранено · \(clip.audio.label)\(connection)"
            case .cancelled:
                self.status = "Запуск видео отменён"
            case .failed(let message):
                self.status = message
            }
            if self.queuedVideo {
                self.queuedVideo = false
                if GagarkaMetaCamera.shared.voiceVideoReady { self.startVideo() }
            }
        }
    }

    func stopVideo() {
        guard let action = videoPhase.stopAction else { return }
        endRecognition()
        status = action == .cancelStart ? "Отменяю запуск видео" : "Сохраняю ролик"
        GagarkaLeoMediaLog.record("video \(action == .cancelStart ? "cancel_requested" : "save_requested")")
        GagarkaMetaCamera.shared.stopCommandVideo()
    }

    enum MediaTestError: LocalizedError {
        case speechPermission, localSpeech

        var errorDescription: String? {
            switch self {
            case .speechPermission: "Разреши распознавание речи в настройках iPhone."
            case .localSpeech: "На iPhone недоступно локальное распознавание русского языка."
            }
        }
    }
}

@MainActor
enum GagarkaLeoMediaLog {
    private static let key = "leo.media.localDiagnosticLog"

    static func record(_ event: String) {
        let lines = UserDefaults.standard.stringArray(forKey: key) ?? []
        let line = "\(Date.now.ISO8601Format()) \(event)"
        UserDefaults.standard.set(Array(lines.suffix(199)) + [line], forKey: key)
    }

    static var report: String {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).joined(separator: "\n")
    }
}

@available(iOS 26.0, *)
struct GagarkaLeoMediaTestView: View {
    @ObservedObject var journal: GagarkaLeoJournal
    @ObservedObject var tester: GagarkaLeoMediaTest
    @ObservedObject private var camera = GagarkaMetaCamera.shared
    @State private var translationConfiguration: TranslationSession.Configuration?

    init(journal: GagarkaLeoJournal, tester: GagarkaLeoMediaTest) {
        self.journal = journal
        self.tester = tester
    }

    var body: some View {
        Form {
            Section {
                if journal.isMediaTesting {
                    Button("Завершить тест", role: .destructive) { journal.stop() }
                } else {
                    Button("Слушать команды") { journal.start(testMediaCommands: true) }
                        .disabled(journal.running || journal.busy || journal.pairingInProgress)
                }
                LabeledContent("Микрофон", value: journal.isMediaTesting
                               ? (tester.audioInputMessage ?? journal.status) : "Тест выключен")
                Text(tester.status)
                if !tester.heard.isEmpty {
                    LabeledContent("Услышано", value: tester.heard).privacySensitive()
                }
                if let action = camera.commandVideoPhase.stopAction {
                    Button(action == .cancelStart ? "Отменить запуск" : "Стоп и сохранить ролик") {
                        tester.stopVideo()
                    }
                }
                if camera.voiceVideoReady {
                    LabeledContent("Камера", value: "Видеопоток активен")
                    if camera.commandVideoPhase == .idle {
                        Button("Отключить камеру от iPhone", role: .destructive) { tester.closeCamera() }
                    }
                }
                if tester.audioActive {
                    Button("Остановить аудио", role: .destructive) { tester.stopAudio() }
                }
            } footer: {
                Text("Команды «Ле, фото», «Лео, снимай», «Для фото» и «Для видео». «Стоп» сохраняет ролик и оставляет камеру подключённой.")
            }
            if let photo = tester.photoData.flatMap({ UIImage(data: $0) }) {
                Section("Фото с очков") {
                    Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 240)
                    ForEach(Array(tester.photoURLs.enumerated().reversed()), id: \.element) { index, file in
                        ShareLink(item: file) { Label("Фото \(index + 1)", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            if let audio = tester.audioURL {
                Section("Звук с очков") {
                    ShareLink(item: audio) { Label("Открыть или сохранить аудио", systemImage: "waveform") }
                }
            }
            if let translation = tester.translatedText {
                Section("Перевод на английский") {
                    Text(translation)
                    Button("Озвучить перевод") { tester.speakTranslation() }
                }
            }
            if !tester.clips.isEmpty {
                Section("Ролики") {
                    ForEach(Array(tester.clips.enumerated().reversed()), id: \.element.url) { index, clip in
                        ShareLink(item: clip.url) {
                            VStack(alignment: .leading) {
                                Label("Ролик \(index + 1)", systemImage: "square.and.arrow.up")
                                Text(clip.audio.label).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Скопировать журнал команд") { UIPasteboard.general.string = GagarkaLeoMediaLog.report }
                    .disabled(GagarkaLeoMediaLog.report.isEmpty)
            }
        }
        .navigationTitle("Команды Ле")
        .onChange(of: tester.translationRequest?.id) { _, id in
            if id == nil {
                translationConfiguration = nil
            } else if translationConfiguration == nil {
                translationConfiguration = .init(source: .init(identifier: "ru"), target: .init(identifier: "en"))
            } else {
                translationConfiguration?.invalidate()
            }
        }
        .translationTask(translationConfiguration) { session in
            await tester.translate(with: session)
        }
        .onAppear { journal.setMediaCommandsVisible(true) }
        .onDisappear { journal.setMediaCommandsVisible(false) }
    }
}

func leoTestMediaURL(fileExtension: String) throws -> URL {
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
    var folder = root.appendingPathComponent("LeoMediaTests", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                           attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var policy = URLResourceValues()
    policy.isExcludedFromBackup = true
    try folder.setResourceValues(policy)
    return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
}
