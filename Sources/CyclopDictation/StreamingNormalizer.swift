import Foundation

/// `AudioNormalizer` for audio that is still being spoken.
///
/// The wav is normalised once, after the fact, against the peak of the whole
/// take. A live stream has no "whole take" yet, so the gain follows the
/// loudest sample heard so far: it can only fall as the speaker gets louder,
/// never jump back up, and silence before the first word is left alone by the
/// same floor the file path uses.
public struct StreamingNormalizer {
    private var peak: Float = 0

    public init() {}

    public mutating func process(_ samples: [Float]) -> [Float] {
        if let loudest = samples.lazy.map(abs).max() {
            peak = max(peak, loudest)
        }
        guard peak > 0 else { return samples }
        let applied = AudioNormalizer.gain(peak: 20 * log10(peak))
        guard applied > 0 else { return samples }
        let factor = pow(10, applied / 20)
        return samples.map { max(-1, min(1, $0 * factor)) }
    }
}
