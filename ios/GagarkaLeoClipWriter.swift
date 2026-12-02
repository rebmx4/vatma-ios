import AVFoundation
import Foundation

@MainActor
final class GagarkaLeoClipWriter {
    enum Audio: String {
        case included, interrupted, unavailable, mergeFailed

        var label: String {
            switch self {
            case .included: "Звук с Ray-Ban"
            case .interrupted: "Звук с Ray-Ban прерывался"
            case .unavailable: "Микрофон Ray-Ban не передал звук"
            case .mergeFailed: "Не удалось добавить звук с Ray-Ban"
            }
        }
    }

    struct Clip {
        let url: URL
        let audio: Audio
    }

    private let url: URL
    private let audioURL: URL
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var lastFrameTime: CMTime?
    private var firstFrameReceivedAt: ContinuousClock.Instant?
    private var audioFile: AVAudioFile?
    private var audioStart: ContinuousClock.Instant?
    private var audioInterrupted = false

    init(url: URL) {
        self.url = url
        audioURL = url.deletingPathExtension().appendingPathExtension("caf")
    }

    func appendVideo(_ frame: CMSampleBuffer, receivedAt: ContinuousClock.Instant) throws -> Bool {
        guard let description = CMSampleBufferGetFormatDescription(frame),
              CMSampleBufferGetImageBuffer(frame) != nil else { return false }
        let time = CMSampleBufferGetPresentationTimeStamp(frame)
        guard time.isNumeric, lastFrameTime.map({ time > $0 }) ?? true else { return false }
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
            videoInput = track
            guard video.startWriting() else { throw video.error ?? CocoaError(.fileWriteUnknown) }
            video.startSession(atSourceTime: time)
        }
        guard let videoInput, videoInput.isReadyForMoreMediaData else { return false }
        guard videoInput.append(frame) else { throw writer?.error ?? CocoaError(.fileWriteUnknown) }
        let first = lastFrameTime == nil
        if first { firstFrameReceivedAt = receivedAt }
        lastFrameTime = time
        return first
    }

    func appendAudio(_ buffer: AVAudioPCMBuffer, receivedAt: ContinuousClock.Instant) {
        guard let firstFrameReceivedAt, buffer.frameLength > 0 else { return }
        let rate = buffer.format.sampleRate
        let packetStart = receivedAt - .seconds(Double(buffer.frameLength) / rate)
        guard packetStart >= firstFrameReceivedAt else { return }
        do {
            if audioFile == nil {
                audioFile = try AVAudioFile(forWriting: audioURL, settings: buffer.format.settings,
                                            commonFormat: .pcmFormatFloat32, interleaved: false)
                audioStart = packetStart
            }
            guard let audioFile, let audioStart, audioFile.processingFormat == buffer.format else {
                audioInterrupted = true
                return
            }
            let expectedFrames = Int64((seconds(from: audioStart, to: packetStart) * rate).rounded())
            let missingFrames = expectedFrames - audioFile.length
            if missingFrames > Int64(rate * 0.2) {
                audioInterrupted = true
                try fillSilence(missingFrames, in: audioFile)
            }
            try audioFile.write(from: buffer)
        } catch {
            audioInterrupted = true
        }
    }

    private func fillSilence(_ frames: Int64, in file: AVAudioFile) throws {
        guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
              let channel = silence.floatChannelData?.pointee else { throw CocoaError(.fileWriteUnknown) }
        channel.update(repeating: 0, count: Int(silence.frameCapacity))
        var remaining = frames
        while remaining > 0 {
            silence.frameLength = AVAudioFrameCount(min(remaining, Int64(silence.frameCapacity)))
            try file.write(from: silence)
            remaining -= Int64(silence.frameLength)
        }
    }

    func finish() async -> Clip? {
        defer { try? FileManager.default.removeItem(at: audioURL) }
        let hasAudio = (audioFile?.length ?? 0) > 0
        audioFile = nil
        guard let writer, writer.status == .writing, lastFrameTime != nil else {
            discard()
            return nil
        }
        videoInput?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard hasAudio, let firstFrameReceivedAt, let audioStart else {
            return Clip(url: url, audio: .unavailable)
        }
        let offset = CMTime(seconds: seconds(from: firstFrameReceivedAt, to: audioStart), preferredTimescale: 48000)
        do {
            let clip = try await mergeAudio(at: offset)
            if clip.url != url { try? FileManager.default.removeItem(at: url) }
            return clip
        } catch {
            return Clip(url: url, audio: .mergeFailed)
        }
    }

    private func mergeAudio(at offset: CMTime) async throws -> Clip {
        let video = AVURLAsset(url: url)
        let audio = AVURLAsset(url: audioURL)
        let composition = AVMutableComposition()
        guard let sourceVideo = try await video.loadTracks(withMediaType: .video).first,
              let sourceAudio = try await audio.loadTracks(withMediaType: .audio).first,
              let targetVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let targetAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let videoRange = try await sourceVideo.load(.timeRange)
        let audioRange = try await sourceAudio.load(.timeRange)
        let duration = CMTimeMinimum(audioRange.duration, videoRange.duration - offset)
        guard duration.isNumeric, duration > .zero else { return Clip(url: url, audio: .unavailable) }
        try targetVideo.insertTimeRange(videoRange, of: sourceVideo, at: .zero)
        targetVideo.preferredTransform = try await sourceVideo.load(.preferredTransform)
        try targetAudio.insertTimeRange(CMTimeRange(start: audioRange.start, duration: duration), of: sourceAudio, at: offset)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let mixed = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        do {
            if #available(iOS 18.0, macOS 15.0, *) {
                try await export.export(to: mixed, as: .mov)
            } else {
                export.outputURL = mixed
                export.outputFileType = .mov
                await export.export()
                guard export.status == .completed else { throw export.error ?? CocoaError(.fileWriteUnknown) }
            }
        } catch {
            try? FileManager.default.removeItem(at: mixed)
            throw error
        }
        let incomplete = audioInterrupted || offset.seconds > 0.5 || (videoRange.duration - offset - duration).seconds > 0.5
        return Clip(url: mixed, audio: incomplete ? .interrupted : .included)
    }

    func discard() {
        writer?.cancelWriting()
        audioFile = nil
        try? FileManager.default.removeItem(at: audioURL)
        try? FileManager.default.removeItem(at: url)
    }

    private func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
