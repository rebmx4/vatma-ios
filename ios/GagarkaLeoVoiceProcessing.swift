import AVFoundation
import FluidAudio
import Foundation
import Speech

enum GagarkaLeoVoiceError: LocalizedError {
    case microphone, glasses, format, locale, enrollment, profile

    var errorDescription: String? {
        switch self {
        case .microphone: "Разреши «Гаге» доступ к микрофону."
        case .glasses: "Подключи Ray-Ban как Bluetooth-гарнитуру."
        case .format: "Микрофон очков сейчас недоступен."
        case .locale: "Русское распознавание недоступно на этом iPhone."
        case .enrollment: "Нужен образец с одним голосом. Повтори настройку в тихом месте."
        case .profile: "Сначала запиши образец своего голоса."
        }
    }
}

enum GagarkaLeoTranscription: Sendable {
    case noSpeech
    case unverifiedSpeaker
    case emptyDictation
    case text(String)
}

enum GagarkaLeoSpeechPhase: String, Sendable {
    case detectingSpeech = "Ищу речь"
    case checkingSpeaker = "Сверяю голос с образцом"
    case dictating = "Расшифровываю речь"
}

@available(iOS 26.0, *)
actor GagarkaLeoVoiceProcessing {
    private let diarizer = DiarizerManager()
    private var prepared = false
    private var russian: Locale?
    private static let similarityThreshold: Float = 0.76

    private var profilePath: URL {
        get throws {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            return support.appendingPathComponent("LeoVoiceProfile.json")
        }
    }

    var hasProfile: Bool {
        (try? profilePath.checkResourceIsReachable()) == true
    }

    func prepare(forEnrollment: Bool) async throws {
        if !prepared {
            let models = try await DiarizerModels.downloadIfNeeded()
            diarizer.initialize(models: models)
            prepared = true
        }
        if !forEnrollment, russian == nil {
            guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ru-RU")) else {
                throw GagarkaLeoVoiceError.locale
            }
            let module = DictationTranscriber(locale: locale, preset: .shortDictation)
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await installation.downloadAndInstall()
            }
            russian = locale
        }
    }

    func enroll(_ raw: [Float], rate: Double) throws {
        let samples = try normalized(raw, rate: rate)
        diarizer.speakerManager.reset()
        let distinct = try diarizer.performCompleteDiarization(samples).segments.filter {
            $0.endTimeSeconds - $0.startTimeSeconds >= 0.55
        }
        guard Set(distinct.map(\.speakerId)).count == 1 else { throw GagarkaLeoVoiceError.enrollment }
        let spoken = distinct.flatMap { slice(samples, start: $0.startTimeSeconds, end: $0.endTimeSeconds) }
        guard spoken.count >= 64_000 else { throw GagarkaLeoVoiceError.enrollment }
        let voiceprint = try diarizer.extractSpeakerEmbedding(from: spoken)
        guard diarizer.validateEmbedding(voiceprint) else { throw GagarkaLeoVoiceError.enrollment }
        var path = try profilePath
        try JSONEncoder().encode(voiceprint).write(to: path, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try? path.setResourceValues(attributes)
    }

    func transcribe(_ raw: [Float], rate: Double,
                    report: @Sendable (GagarkaLeoSpeechPhase) async -> Void) async throws -> GagarkaLeoTranscription {
        guard let russian else { throw GagarkaLeoVoiceError.locale }
        guard let data = try? Data(contentsOf: profilePath),
              let voiceprint = try? JSONDecoder().decode([Float].self, from: data) else {
            throw GagarkaLeoVoiceError.profile
        }
        await report(.detectingSpeech)
        let samples = try normalized(raw, rate: rate)
        guard samples.count >= 24_000 else { return .noSpeech }
        diarizer.speakerManager.reset()
        let spans = try diarizer.performCompleteDiarization(samples).segments
        guard !spans.isEmpty else { return .noSpeech }
        await report(.checkingSpeaker)

        var cleanParts: [(speaker: String, audio: ArraySlice<Float>)] = []
        var audioBySpeaker: [String: [Float]] = [:]
        var lastEndBySpeaker: [String: Float] = [:]
        for part in spans.sorted(by: { $0.startTimeSeconds < $1.startTimeSeconds }) {
            let start = max(lastEndBySpeaker[part.speakerId] ?? 0, part.startTimeSeconds)
            let end = part.endTimeSeconds
            guard end - start >= 0.55,
                  !spans.contains(where: { $0.speakerId != part.speakerId &&
                      min($0.endTimeSeconds, end) - max($0.startTimeSeconds, start) > 0.08 }) else { continue }
            let captured = slice(samples, start: start, end: end)
            guard captured.count >= 8_800 else { continue }
            cleanParts.append((part.speakerId, captured))
            audioBySpeaker[part.speakerId, default: []].append(contentsOf: captured)
            lastEndBySpeaker[part.speakerId] = end
        }

        // Compare the combined clean speech of each speaker, including short pauses between words.
        let accepted = Set(audioBySpeaker.keys.filter { speaker in
            guard let sample = audioBySpeaker[speaker], sample.count >= 19_200,
                  let embedding = try? diarizer.extractSpeakerEmbedding(from: sample) else { return false }
            return similarity(voiceprint, embedding) >= Self.similarityThreshold
        })
        guard !accepted.isEmpty else { return .unverifiedSpeaker }

        var ownSpeech: [Float] = []
        for part in cleanParts where accepted.contains(part.speaker) {
            if !ownSpeech.isEmpty { ownSpeech.append(contentsOf: repeatElement(0, count: 2400)) }
            ownSpeech.append(contentsOf: part.audio)
        }
        await report(.dictating)
        let text = try await recognize(ownSpeech, locale: russian)
        return text.isEmpty ? .emptyDictation : .text(text)
    }

    private func similarity(_ reference: [Float], _ sample: [Float]) -> Float {
        guard !reference.isEmpty, reference.count == sample.count else { return -1 }
        var product: Float = 0, left: Float = 0, right: Float = 0
        for index in reference.indices {
            product += reference[index] * sample[index]
            left += reference[index] * reference[index]
            right += sample[index] * sample[index]
        }
        guard left > 0, right > 0 else { return -1 }
        return product / sqrt(left * right)
    }

    private func slice(_ samples: [Float], start: Float, end: Float) -> ArraySlice<Float> {
        let lower = min(samples.count, max(0, Int(start * 16_000)))
        let upper = max(lower, min(samples.count, Int(end * 16_000)))
        return samples[lower..<upper]
    }

    private func normalized(_ samples: [Float], rate: Double) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        if rate == 16_000 { return samples }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw GagarkaLeoVoiceError.format
        }
        let output = try convert(buffer(samples, rate: rate), to: target)
        guard let channel = output.floatChannelData?.pointee else { throw GagarkaLeoVoiceError.format }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    private func buffer(_ samples: [Float], rate: Double) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = audio.floatChannelData?.pointee else { throw GagarkaLeoVoiceError.format }
        audio.frameLength = audio.frameCapacity
        samples.withUnsafeBufferPointer {
            if let start = $0.baseAddress { channel.update(from: start, count: $0.count) }
        }
        return audio
    }

    private func convert(_ input: AVAudioPCMBuffer, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if input.format == target { return input }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * target.sampleRate / input.format.sampleRate)) + 32
        guard let converter = AVAudioConverter(from: input.format, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw GagarkaLeoVoiceError.format
        }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            state.pointee = sent ? .endOfStream : .haveData
            if sent { return nil }
            sent = true
            return input
        }
        guard status != .error, output.frameLength > 0 else { throw GagarkaLeoVoiceError.format }
        return output
    }

    private func recognize(_ samples: [Float], locale: Locale) async throws -> String {
        let module = DictationTranscriber(locale: locale, preset: .shortDictation)
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw GagarkaLeoVoiceError.format
        }
        let audio = try convert(buffer(samples, rate: 16_000), to: format)
        let (stream, writer) = AsyncStream.makeStream(of: AnalyzerInput.self)
        writer.yield(AnalyzerInput(buffer: audio))
        writer.finish()
        let results = Task {
            var strings = [String]()
            for try await result in module.results where result.isFinal {
                strings.append(String(result.text.characters))
            }
            return strings.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { results.cancel() }
        do {
            if let end = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await results.value
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
