import AVFoundation
import CoreVideo
import Foundation

@main
struct LeoClipWriterTest {
    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let withSound = try await record(in: folder, audioOffset: 0.02)
        precondition(withSound.audio == .included, "Expected audio, got \(withSound.audio)")
        let mixed = AVURLAsset(url: withSound.url)
        let videoTracks = try await mixed.loadTracks(withMediaType: .video)
        let audioTracks = try await mixed.loadTracks(withMediaType: .audio)
        precondition(videoTracks.count == 1 && audioTracks.count == 1)
        let reader = try AVAssetReader(asset: mixed)
        let audioOutput = AVAssetReaderTrackOutput(track: audioTracks[0], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(audioOutput) else { preconditionFailure("Cannot read the audio track") }
        reader.add(audioOutput)
        precondition(reader.startReading())
        var hasSignal = false
        while let sample = audioOutput.copyNextSampleBuffer() {
            guard let bytes = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(bytes)
            guard length > 0 else { continue }
            var pcm = [UInt8](repeating: 0, count: length)
            let copied = pcm.withUnsafeMutableBytes { destination in
                CMBlockBufferCopyDataBytes(bytes, atOffset: 0, dataLength: length, destination: destination.baseAddress!)
            }
            if copied == noErr, pcm.contains(where: { $0 != 0 }) {
                hasSignal = true
                break
            }
        }
        precondition(hasSignal, "The sound track contained no audible samples (\(reader.status.rawValue), \(String(describing: reader.error)))")
        reader.cancelReading()

        for offset in [nil, 2.0] as [Double?] {
            let withoutSound = try await record(in: folder, audioOffset: offset)
            precondition(withoutSound.audio == .unavailable)
            let saved = AVURLAsset(url: withoutSound.url)
            let video = try await saved.loadTracks(withMediaType: .video)
            let audio = try await saved.loadTracks(withMediaType: .audio)
            precondition(video.count == 1 && audio.isEmpty)
        }
        let leftovers = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        precondition(leftovers.count == 3 && leftovers.allSatisfy { $0.pathExtension == "mov" })
        print("Leo clips passed with real audio samples, no microphone, and audio arriving after the clip")
    }

    @MainActor
    private static func record(in folder: URL, audioOffset: Double?) async throws -> GagarkaLeoClipWriter.Clip {
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        let writer = GagarkaLeoClipWriter(url: url)
        let start = ContinuousClock.now
        for index in 0..<15 {
            let elapsed = Double(index) / 15
            let frame = try makeFrame(index: index)
            let first = try writer.appendVideo(frame, receivedAt: start + .seconds(elapsed))
            if index == 0 { precondition(first) }
            if let audioOffset {
                let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
                let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
                audio.frameLength = 512
                let channel = audio.floatChannelData!.pointee
                for sample in 0..<Int(audio.frameLength) {
                    channel[sample] = Float(sin(Double(sample) * 2 * .pi * 200 / format.sampleRate)) * 0.25
                }
                writer.appendAudio(audio, receivedAt: start + .seconds(elapsed + audioOffset + 0.064))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let clip = await writer.finish() else { preconditionFailure("Video did not save") }
        return clip
    }

    private static func makeFrame(index: Int) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess,
              let pixel else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(pixel, [])
        if let base = CVPixelBufferGetBaseAddress(pixel) {
            memset(base, Int32(index * 5), CVPixelBufferGetDataSize(pixel))
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
                                                           formatDescriptionOut: &description) == noErr,
              let description else { throw CocoaError(.fileWriteUnknown) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 15),
                                        presentationTimeStamp: CMTime(value: Int64(index), timescale: 15),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
                                                      formatDescription: description, sampleTiming: &timing,
                                                      sampleBufferOut: &sample) == noErr,
              let sample else { throw CocoaError(.fileWriteUnknown) }
        return sample
    }
}
