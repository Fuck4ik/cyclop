import AVFoundation
import XCTest
@testable import CyclopDictation

final class FlacEncoderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("flac-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The same wav AudioRecorder writes: 16 kHz, mono, 16-bit integer PCM.
    /// A tone with a little noise on top, so the encoder has something to
    /// work at rather than a run of identical samples.
    private func makeWav(seconds: Double) throws -> URL {
        let sampleRate = 16_000.0
        let count = Int(sampleRate * seconds)
        var generator = SystemRandomNumberGenerator()
        let samples: [Float] = (0..<count).map { index in
            let tone = 0.4 * sin(2 * .pi * 220 * Float(index) / Float(sampleRate))
            return tone + Float.random(in: -0.05...0.05, using: &generator)
        }

        let url = folder.appendingPathComponent("take.wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: count)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        }
        return url
    }

    private func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    func testProducesFlacSmallerThanTheWav() throws {
        let wav = try makeWav(seconds: 2)
        let encoded = try FlacEncoder.encode(wav: wav)

        XCTAssertEqual(Array(encoded.data.prefix(4)), Array("fLaC".utf8))
        let wavSize = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int)
        XCTAssertLessThan(encoded.data.count, wavSize)
    }

    /// The whole point of FLAC over AAC: the model must hear the very samples
    /// the wav holds, not an approximation of them.
    func testRoundTripIsBitExact() throws {
        let wav = try makeWav(seconds: 1.5)
        let encoded = try FlacEncoder.encode(wav: wav)
        let flac = folder.appendingPathComponent("take.flac")
        try encoded.data.write(to: flac)

        XCTAssertEqual(try samples(of: flac), try samples(of: wav))
    }

    func testReportsTheLengthOfTheSpeech() throws {
        let wav = try makeWav(seconds: 2.5)
        XCTAssertEqual(try FlacEncoder.encode(wav: wav).seconds, 2.5, accuracy: 0.001)
    }

    func testLeavesNothingBehindInTheTemporaryFolder() throws {
        let wav = try makeWav(seconds: 0.5)
        let before = try FileManager.default.contentsOfDirectory(
            atPath: FileManager.default.temporaryDirectory.path
        ).filter { $0.hasPrefix("cyclop-") && $0.hasSuffix(".flac") }
        _ = try FlacEncoder.encode(wav: wav)
        let after = try FileManager.default.contentsOfDirectory(
            atPath: FileManager.default.temporaryDirectory.path
        ).filter { $0.hasPrefix("cyclop-") && $0.hasSuffix(".flac") }
        XCTAssertEqual(after, before)
    }

    func testMissingFileThrows() {
        XCTAssertThrowsError(try FlacEncoder.encode(wav: folder.appendingPathComponent("absent.wav")))
    }
}
