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
    @Published private(set) var videoURL: URL?
    @Published private(set) var videoActive = false
    @Published private(set) var audioActive = false
    @Published private(set) var audioURL: URL?
    @Published private(set) var translationRequest: TranslationRequest?
    @Published private(set) var translatedText: String?

    struct TranslationRequest: Identifiable {
        let id = UUID()
        let text: String
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var session = UUID()
    private var lastCommandEnd: TimeInterval = -.infinity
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

    func prepare() async throws {
        let permission: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard permission == .authorized else { throw MediaTestError.speechPermission }
        guard recognizer?.supportsOnDeviceRecognition == true else { throw MediaTestError.localSpeech }
        lastCommandEnd = -.infinity
        retryAfter = .distantPast
        testing = true
        heard = ""
        status = "Жду микрофон Ray-Ban"
    }

    func process(_ samples: [Float], rate: Double) {
        if request == nil, Date.now >= retryAfter { beginRecognition() }
        guard (request != nil || audioActive), !samples.isEmpty else { return }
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
        if audioActive { appendAudio(buffer) }
        if !synthesizer.isSpeaking { request?.append(buffer) }
    }

    private func beginRecognition() {
        guard let recognizer, recognizer.isAvailable else {
            status = "Распознавание команд сейчас недоступно"
            retryAfter = .now.addingTimeInterval(2)
            return
        }
        let sessionID = UUID()
        session = sessionID
        lastCommandEnd = -.infinity
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.contextualStrings = ["Ле фото", "Ле видео", "Лео фото", "Лео диктофон",
                                  "Лео выключи камеру", "Лео переведи", "Лео позвони", "Стоп"]
        request = next
        if !videoActive, !audioActive, !photoActive { status = "Слушаю команды через Ray-Ban" }
        task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            let segments = result?.bestTranscription.segments
            let text = segments?.suffix(4).map(\.substring).joined(separator: " ")
            let fullText = result?.bestTranscription.formattedString
            let last = segments?.last
            let end = last.map { $0.timestamp + $0.duration }
            let ended = result?.isFinal == true || error != nil
            let failed = result == nil
            Task { @MainActor in
                guard let self, self.session == sessionID else { return }
                if let text, let fullText, let end {
                    self.recognize(text, fullText: fullText, end: end, recognition: sessionID,
                                   isFinal: result?.isFinal == true)
                }
                if ended {
                    self.endRecognition()
                    if failed { self.retryAfter = .now.addingTimeInterval(1) }
                }
            }
        }
    }

    private func recognize(_ text: String, fullText: String, end: TimeInterval,
                           recognition: UUID, isFinal: Bool) {
        heard = text
        if let candidate = GagarkaLeoMediaCommand.request(in: fullText) {
            if handledRequest?.recognition != recognition || handledRequest?.position != candidate.position {
                schedule(candidate.action, position: candidate.position, recognition: recognition, isFinal: isFinal)
            }
            return
        }
        spokenAction?.cancel()
        guard end >= lastCommandEnd + 0.12,
              let command = GagarkaLeoMediaCommand.latest(in: text, canStop: videoActive || audioActive,
                                                         armed: Date.now < armedUntil) else { return }
        lastCommandEnd = end
        armedUntil = command == .wake ? .now.addingTimeInterval(8) : .distantPast
        BFA7Diagnostics.shared.record("leo.media_test.command", result: command.rawValue)
        switch command {
        case .photo: takePhoto()
        case .video: startVideo()
        case .audio: startAudio()
        case .closeCamera: closeCamera()
        case .wake: status = "Лео слушает"
        case .stop:
            if audioActive { stopAudio() }
            else { stopVideo() }
        }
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
        GagarkaMetaCamera.shared.closeVoiceVideoMode()
        status = "Выключаю камеру"
    }

    private func startAudio() {
        guard !audioActive, !videoActive else { return }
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
        testing = false
        photoActive = false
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
        guard !photoActive, !videoActive || GagarkaMetaCamera.shared.voiceVideoReady else { return }
        photoActive = true
        let start = generation
        status = GagarkaMetaCamera.shared.voiceVideoReady ? "Снимаю фото с активной камеры" :
            "Команда «Фото» получена. Жду снимок по Bluetooth"
        Task {
            guard testing, generation == start else { return }
            await GagarkaMetaCamera.shared.captureJournalPhoto(reuseVoiceSession: true) { [weak self] bytes, _ in
                guard let self, self.generation == start else { return }
                self.photoActive = false
                if let bytes, UIImage(data: bytes) != nil {
                    self.photoData = bytes
                    self.status = "Фото снято"
                    BFA7Diagnostics.shared.record("leo.media_test.photo", result: "received")
                } else {
                    self.status = "Кадр не получен. Проверь связь и разрешение камеры."
                    BFA7Diagnostics.shared.record("leo.media_test.photo", result: "unavailable")
                }
            }
        }
    }

    private func startVideo() {
        guard !videoActive, !photoActive, !audioActive else { return }
        videoActive = true
        status = "Команда «Видео» получена. Жду камеру"
        GagarkaMetaCamera.shared.startCommandVideo(onFirstFrame: { [weak self] in
            self?.status = "Видео записывается. Скажи «Стоп»"
        }) { [weak self] file in
            guard let self else { return }
            self.videoActive = false
            if let file {
                self.videoURL = file
                if self.testing { self.status = "Видео сохранено на iPhone" }
            } else if self.testing {
                self.status = "Видео не сохранилось. Проверь связь с камерой."
            }
            BFA7Diagnostics.shared.record("leo.media_test.video", result: file == nil ? "unavailable" : "saved")
        }
    }

    func stopVideo() {
        guard videoActive else { return }
        status = "Останавливаю видео"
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
                LabeledContent("Микрофон", value: journal.isMediaTesting ? journal.status : "Тест выключен")
                Text(tester.status)
                if !tester.heard.isEmpty {
                    LabeledContent("Услышано", value: tester.heard).privacySensitive()
                }
                if tester.videoActive {
                    Button("Сохранить ролик", role: .destructive) { tester.stopVideo() }
                }
                if camera.voiceVideoReady {
                    LabeledContent("Камера", value: "Видеопоток активен")
                    Button("Выключить камеру", role: .destructive) { tester.closeCamera() }
                }
                if tester.audioActive {
                    Button("Остановить аудио", role: .destructive) { tester.stopAudio() }
                }
            } footer: {
                Text("Скажи «Лео, фото», «Лео, видео», «Лео, диктофон», «Лео, переведи…» или «Лео, позвони…». «Стоп» сохраняет запись. Камера остаётся включённой в видеорежиме до команды «Лео, выключи камеру».")
            }
            if let photo = tester.photoData.flatMap({ UIImage(data: $0) }) {
                Section("Фото с очков") {
                    Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 240)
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
            if let clip = tester.videoURL {
                Section {
                    ShareLink(item: clip) { Label("Открыть или сохранить ролик", systemImage: "square.and.arrow.up") }
                } footer: {
                    Text("Проверочный ролик без звуковой дорожки хранится на iPhone.")
                }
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

@MainActor
final class GagarkaLeoTestVideoWriter {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var last: CMTime?
    private let url: URL

    init() throws {
        url = try leoTestMediaURL(fileExtension: "mov")
    }

    func append(_ frame: CMSampleBuffer) throws -> Bool {
        guard let description = CMSampleBufferGetFormatDescription(frame),
              CMSampleBufferGetImageBuffer(frame) != nil else { return false }
        let time = CMSampleBufferGetPresentationTimeStamp(frame)
        guard time.isNumeric, last.map({ time > $0 }) ?? true else { return false }
        if writer == nil {
            let size = CMVideoFormatDescriptionGetDimensions(description)
            let video = try AVAssetWriter(outputURL: url, fileType: .mov)
            let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height)
            ])
            track.expectsMediaDataInRealTime = true
            guard video.canAdd(track) else { throw CocoaError(.fileWriteUnknown) }
            video.add(track)
            writer = video
            input = track
            guard video.startWriting() else { throw video.error ?? CocoaError(.fileWriteUnknown) }
            video.startSession(atSourceTime: time)
        }
        guard let input, input.isReadyForMoreMediaData else { return false }
        guard input.append(frame) else { throw writer?.error ?? CocoaError(.fileWriteUnknown) }
        let first = last == nil
        last = time
        return first
    }

    func finish() async -> URL? {
        if let writer, writer.status == .writing, last != nil {
            input?.markAsFinished()
            await writer.finishWriting()
            if writer.status == .completed { return url }
        } else {
            writer?.cancelWriting()
        }
        try? FileManager.default.removeItem(at: url)
        return nil
    }
}

private func leoTestMediaURL(fileExtension: String) throws -> URL {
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
