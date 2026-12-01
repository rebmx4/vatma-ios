import AVFoundation
import Accelerate
import CoreMedia
import Foundation
import Speech

@available(iOS 26.0, *)
extension GagarkaLeoVoiceProcessing {
    func transcribeCall(at url: URL) async throws -> [GagarkaLeoCallPart] {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        try await prepare()
        if let locale = speechLocale {
            let module = Speech.SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            do {
                let parts = try await recognizeCall(url, module: module, results: module.results, text: { $0.text })
                if !parts.isEmpty || dictationLocale == nil { return parts }
            } catch {
                try Task.checkCancellation()
                if dictationLocale == nil { throw error }
            }
        }
        try await prepareDictation()
        guard let locale = dictationLocale else { throw GagarkaLeoVoiceError.locale }
        let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        return try await recognizeCall(url, module: module, results: module.results, text: { $0.text })
    }

    private func recognizeCall<Results: AsyncSequence & Sendable>(
        _ url: URL, module: any SpeechModule, results: Results,
        text: @escaping @Sendable (Results.Element) -> AttributedString
    ) async throws -> [GagarkaLeoCallPart] where Results.Element: SpeechModuleResult {
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let analyzer = SpeechAnalyzer(modules: [module])
        let transcription = Task {
            var parts: [GagarkaLeoCallPart] = []
            for try await result in results where result.isFinal {
                let phrase = String(text(result).characters).trimmingCharacters(in: .whitespacesAndNewlines)
                let time = result.range.start.seconds
                guard !phrase.isEmpty, time.isFinite else { continue }
                let start = floor(max(0, time) / 180) * 180
                if let last = parts.last, last.offset == start {
                    parts[parts.count - 1].text += " " + phrase
                } else {
                    parts.append(GagarkaLeoCallPart(text: phrase, offset: start,
                                                   duration: max(0, min(180, duration - start))))
                }
            }
            return parts
        }
        defer { transcription.cancel() }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: end)
                return try await transcription.value
            }
            await analyzer.cancelAndFinishNow()
            return []
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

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
    private var speechLocale: Locale?
    private var dictationLocale: Locale?
    private var dictationReady = false

    func prepare() async throws {
        guard speechLocale == nil, !dictationReady else { return }
        let russian = Locale(identifier: "ru-RU")
        dictationLocale = await DictationTranscriber.supportedLocale(equivalentTo: russian)
        if Speech.SpeechTranscriber.isAvailable,
           let locale = await Speech.SpeechTranscriber.supportedLocale(equivalentTo: russian) {
            do {
                try await install(Speech.SpeechTranscriber(locale: locale, preset: .progressiveTranscription))
                speechLocale = locale
                return
            } catch {
                try Task.checkCancellation()
                if dictationLocale == nil { throw error }
            }
        }
        try await prepareDictation()
    }

    private func install(_ module: any SpeechModule) async throws {
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
    }

    private func prepareDictation() async throws {
        guard let locale = dictationLocale else { throw GagarkaLeoVoiceError.locale }
        guard !dictationReady else { return }
        try await install(DictationTranscriber(locale: locale, preset: .progressiveLongDictation))
        dictationReady = true
    }

    func transcribe(_ samples: [Float], rate: Double,
                    onDraft: @escaping @MainActor @Sendable (String?) -> Void) async throws -> String {
        guard !samples.isEmpty else { return "" }
        let audio = try buffer(samples, rate: rate)
        if let locale = speechLocale {
            let module = Speech.SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            do {
                let text = try await recognize(audio, module: module, results: module.results, text: { $0.text },
                                               onDraft: onDraft)
                if !text.isEmpty || dictationLocale == nil { return text }
            } catch {
                try Task.checkCancellation()
                if dictationLocale == nil { throw error }
            }
        }
        try await prepareDictation()
        guard let locale = dictationLocale else { throw GagarkaLeoVoiceError.locale }
        let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        return try await recognize(audio, module: module, results: module.results, text: { $0.text }, onDraft: onDraft)
    }

    func wavForPC(_ samples: [Float], rate: Double) throws -> Data {
        guard !samples.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                                           sampleRate: 16_000, channels: 1, interleaved: true) else {
            throw GagarkaLeoVoiceError.format
        }
        let pcm = try convert(buffer(samples, rate: rate), to: format)
        let bytes = Int(pcm.frameLength) * 2
        guard bytes > 0, let frames = pcm.audioBufferList.pointee.mBuffers.mData else {
            throw GagarkaLeoVoiceError.format
        }
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
        }
        append(UInt32(bytes + 36))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(16_000))
        append(UInt32(32_000))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(bytes))
        wav.append(frames.assumingMemoryBound(to: UInt8.self), count: bytes)
        return wav
    }

    private func buffer(_ samples: [Float], rate: Double) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = audio.floatChannelData?.pointee else { throw GagarkaLeoVoiceError.format }
        audio.frameLength = audio.frameCapacity
        // Gain is applied only to the copy passed to speech recognition. The meter still shows the real microphone level.
        let finite = samples.map { $0.isFinite ? max(-1, min(1, $0)) : 0 }
        let dc = finite.reduce(Float.zero, +) / Float(finite.count)
        let centered = finite.map { $0 - dc }
        let rms = vDSP.rootMeanSquare(centered)
        let peak = centered.reduce(Float.zero) { max($0, abs($1)) }
        let gain = rms > 0 && peak > 0 ? max(1, min(12, 0.06 / rms, 0.85 / peak)) : 1
        for index in centered.indices {
            channel[index] = max(-1, min(1, centered[index] * gain))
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

    private func recognize<Results: AsyncSequence & Sendable>(
        _ input: AVAudioPCMBuffer, module: any SpeechModule, results: Results,
        text: @escaping @Sendable (Results.Element) -> AttributedString,
        onDraft: @escaping @MainActor @Sendable (String?) -> Void
    ) async throws -> String where Results.Element: SpeechModuleResult {
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw GagarkaLeoVoiceError.format
        }
        let audio = try convert(input, to: format)
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, writer) = AsyncStream.makeStream(of: AnalyzerInput.self)
        writer.yield(AnalyzerInput(buffer: audio))
        writer.finish()
        let transcription = Task {
            var strings = [String]()
            for try await result in results {
                let phrase = String(text(result).characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if result.isFinal {
                    if !phrase.isEmpty { strings.append(phrase) }
                } else {
                    await onDraft(phrase.isEmpty ? nil : phrase)
                }
            }
            return strings.joined(separator: " ")
        }
        defer { transcription.cancel() }
        do {
            try await analyzer.start(inputSequence: stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await transcription.value
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
