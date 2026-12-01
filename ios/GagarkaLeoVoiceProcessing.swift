import AVFoundation
import Foundation
import Speech

enum GagarkaLeoVoiceError: LocalizedError {
    case microphone, glasses, format, locale

    var errorDescription: String? {
        switch self {
        case .microphone: "Разреши «Гаге» доступ к микрофону."
        case .glasses: "Подключи Ray-Ban как Bluetooth-гарнитуру."
        case .format: "Микрофон очков сейчас недоступен."
        case .locale: "Русское распознавание недоступно на этом iPhone."
        }
    }
}

@available(iOS 26.0, *)
actor GagarkaLeoVoiceProcessing {
    private var russian: Locale?

    func prepare() async throws {
        guard russian == nil else { return }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ru-RU")) else {
            throw GagarkaLeoVoiceError.locale
        }
        let module = DictationTranscriber(locale: locale, preset: .shortDictation)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
        russian = locale
    }

    func transcribe(_ samples: [Float], rate: Double) async throws -> String {
        guard let russian else { throw GagarkaLeoVoiceError.locale }
        guard !samples.isEmpty else { return "" }
        return try await recognize(samples, rate: rate, locale: russian)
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

    private func recognize(_ samples: [Float], rate: Double, locale: Locale) async throws -> String {
        let module = DictationTranscriber(locale: locale, preset: .shortDictation)
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw GagarkaLeoVoiceError.format
        }
        let audio = try convert(buffer(samples, rate: rate), to: format)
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
