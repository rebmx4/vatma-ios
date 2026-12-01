import AVFoundation
import Speech
import SwiftUI
import UIKit

@MainActor
final class GagarkaLeoMediaTest: ObservableObject {
    @Published private(set) var status = "Тест выключен"
    @Published private(set) var heard = ""
    @Published private(set) var photoData: Data?
    @Published private(set) var videoURL: URL?
    @Published private(set) var videoActive = false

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
        guard let request, !samples.isEmpty else { return }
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
        request.append(buffer)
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
        next.contextualStrings = ["Ле фото", "Ле видео", "Лео фото", "Стоп"]
        request = next
        status = videoActive ? "Видео записывается. Скажи «Стоп»" : "Слушаю команды через Ray-Ban"
        task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            let segments = result?.bestTranscription.segments
            let text = segments?.suffix(4).map(\.substring).joined(separator: " ")
            let last = segments?.last
            let end = last.map { $0.timestamp + $0.duration }
            let ended = result?.isFinal == true || error != nil
            let failed = result == nil
            Task { @MainActor in
                guard let self, self.session == sessionID else { return }
                if let text, let end { self.recognize(text, end: end) }
                if ended {
                    self.endRecognition()
                    if failed { self.retryAfter = .now.addingTimeInterval(1) }
                }
            }
        }
    }

    private func recognize(_ text: String, end: TimeInterval) {
        heard = text
        guard end >= lastCommandEnd + 0.12,
              let command = GagarkaLeoMediaCommand.latest(in: text, canStop: videoActive) else { return }
        lastCommandEnd = end
        BFA7Diagnostics.shared.record("leo.media_test.command", result: command.rawValue)
        switch command {
        case .photo: takePhoto()
        case .video: startVideo()
        case .stop: stopVideo()
        }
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
        endRecognition()
        GagarkaMetaCamera.shared.stopVoiceMediaTest()
        status = "Тест выключен"
    }

    private func takePhoto() {
        guard !videoActive, !photoActive else { return }
        photoActive = true
        let start = generation
        status = "Команда «Фото» получена. Жду снимок по Bluetooth"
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
        guard !videoActive, !photoActive else { return }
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
                    Button("Остановить видео вручную", role: .destructive) { tester.stopVideo() }
                }
            } footer: {
                Text("Скажи «Ле, фото» или «Ле, видео». Во время видео скажи «Стоп». Держи «Гагу» открытой.")
            }
            if let photo = tester.photoData.flatMap({ UIImage(data: $0) }) {
                Section("Фото с очков") {
                    Image(uiImage: photo).resizable().scaledToFit().frame(maxHeight: 240)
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
        .onDisappear {
            if journal.isMediaTesting { journal.stop() }
        }
    }
}

@MainActor
final class GagarkaLeoTestVideoWriter {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var last: CMTime?
    private let url: URL

    init() throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        var folder = root.appendingPathComponent("LeoMediaTests", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try folder.setResourceValues(policy)
        url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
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
