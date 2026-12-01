import Accelerate
import Foundation

/// FFT on recent PCM from the capture stream, outside the audio tap.
final class GagarkaLeoSpectrum {
    private static let size = 512
    private let fft: vDSP_DFT_Setup
    private let window: [Float]

    init?() {
        let length = vDSP_Length(Self.size)
        guard let fft = vDSP_DFT_zrop_CreateSetup(nil, length, .FORWARD) else { return nil }
        self.fft = fft
        var window = [Float](repeating: 0, count: Self.size)
        vDSP_hann_window(&window, length, Int32(vDSP_HANN_NORM))
        self.window = window
    }

    deinit { vDSP_DFT_DestroySetup(fft) }

    struct Band: Identifiable {
        let lower: Int
        let upper: Int
        let level: Double
        var id: Int { lower }
    }

    func bands(_ samples: [Float], sampleRate: Double) -> [Band] {
        guard samples.count >= Self.size else { return [] }
        let half = Self.size / 2
        let block = samples.suffix(Self.size)
        var even = [Float](repeating: 0, count: half)
        var odd = even
        for (index, value) in block.enumerated() {
            let sample = value * window[index]
            if index.isMultiple(of: 2) { even[index / 2] = sample } else { odd[index / 2] = sample }
        }
        var real = [Float](repeating: 0, count: half)
        var imag = real
        vDSP_DFT_Execute(fft, even, odd, &real, &imag)

        let nyquist = Int(sampleRate / 2)
        let edges = [60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].filter { $0 < nyquist } + [nyquist]
        return zip(edges, edges.dropFirst()).map { lower, upper in
            let first = max(1, Int(ceil(Double(lower) * Double(Self.size) / sampleRate)))
            let end = min(half, Int(ceil(Double(upper) * Double(Self.size) / sampleRate)))
            let power = (first..<max(first, end)).reduce(Float.zero) {
                $0 + real[$1] * real[$1] + imag[$1] * imag[$1]
            } / Float(Self.size * Self.size)
            let db = 10 * log10(Double(max(power, 0.000001)))
            return Band(lower: lower, upper: upper, level: max(0, min(1, (db + 60) / 60)))
        }
    }
}
