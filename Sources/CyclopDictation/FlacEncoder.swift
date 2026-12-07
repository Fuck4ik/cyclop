import AVFoundation
import Foundation

/// Packs a dictation wav into FLAC for the upload.
///
/// The recording stays a wav on disk — history plays it back and the local
/// worker falls back to it — and only the bytes that go over the network
/// shrink. FLAC rather than AAC because it is lossless: the model hears
/// exactly the samples it heard before, so the speed-up cannot cost a word.
public enum FlacEncoder {
    public struct Encoded {
        public let data: Data
        /// Length of the speech, for sizing the hedge delay.
        public let seconds: Double
    }

    public static func encode(wav url: URL) throws -> Encoded {
        let input = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: input.processingFormat,
            frameCapacity: AVAudioFrameCount(input.length)
        ) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try input.read(into: buffer)

        // AudioToolbox only encodes into a file, so the FLAC takes a detour
        // through the temporary folder on its way into memory.
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("cyclop-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: temporary) }

        // Scoped so the writer is released — and the file finalised — before
        // the bytes are read back.
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: input.fileFormat.sampleRate,
                AVNumberOfChannelsKey: input.fileFormat.channelCount,
                // Matches the 16-bit source, so the round trip is exact.
                AVLinearPCMBitDepthKey: 16,
            ]
            let output = try AVAudioFile(
                forWriting: temporary,
                settings: settings,
                commonFormat: input.processingFormat.commonFormat,
                interleaved: input.processingFormat.isInterleaved
            )
            try output.write(from: buffer)
        }

        return Encoded(
            data: try Data(contentsOf: temporary),
            seconds: Double(input.length) / input.fileFormat.sampleRate
        )
    }
}
