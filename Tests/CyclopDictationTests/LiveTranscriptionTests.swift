import XCTest
@testable import CyclopDictation

final class LiveTranscriptionTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Outgoing

    /// The key is the turn: with the server's own voice detection on, a pause
    /// mid-sentence would end the dictation early.
    func testSetupAsksForTextAndTurnsVoiceDetectionOff() throws {
        let setup = try XCTUnwrap(try json(LiveTranscription.setupMessage())["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-3.5-transcribe-live")
        let generation = try XCTUnwrap(setup["generationConfig"] as? [String: Any])
        XCTAssertEqual(generation["responseModalities"] as? [String], ["TEXT"])
        let input = try XCTUnwrap(setup["realtimeInputConfig"] as? [String: Any])
        let detection = try XCTUnwrap(input["automaticActivityDetection"] as? [String: Any])
        XCTAssertEqual(detection["disabled"] as? Bool, true)
    }

    func testActivityMessagesMarkTheTurn() throws {
        let start = try XCTUnwrap(try json(LiveTranscription.activityStartMessage())["realtimeInput"] as? [String: Any])
        XCTAssertNotNil(start["activityStart"])
        let end = try XCTUnwrap(try json(LiveTranscription.activityEndMessage())["realtimeInput"] as? [String: Any])
        XCTAssertNotNil(end["activityEnd"])
    }

    func testAudioMessageCarriesPcmAtSixteenKilohertz() throws {
        let pcm = Data([1, 2, 3, 4])
        let input = try XCTUnwrap(try json(LiveTranscription.audioMessage(pcm: pcm))["realtimeInput"] as? [String: Any])
        let audio = try XCTUnwrap(input["audio"] as? [String: Any])
        XCTAssertEqual(audio["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(audio["data"] as? String, pcm.base64EncodedString())
    }

    func testPcmIsLittleEndianSixteenBit() {
        let data = LiveTranscription.pcm16([0, 1, -1, 0.5])
        let values = stride(from: 0, to: data.count, by: 2).map {
            Int16(littleEndian: data.subdata(in: $0..<$0 + 2).withUnsafeBytes { $0.load(as: Int16.self) })
        }
        XCTAssertEqual(values, [0, 32767, -32767, 16384])
    }

    /// A normalised peak a hair over full scale must not wrap into a click.
    func testPcmClampsInsteadOfWrapping() {
        let data = LiveTranscription.pcm16([1.5, -2])
        let values = stride(from: 0, to: data.count, by: 2).map {
            Int16(littleEndian: data.subdata(in: $0..<$0 + 2).withUnsafeBytes { $0.load(as: Int16.self) })
        }
        XCTAssertEqual(values, [32767, -32767])
    }

    // MARK: - Incoming

    private func events(_ text: String) -> [LiveTranscription.Event] {
        LiveTranscription.events(from: Data(text.utf8))
    }

    func testSetupComplete() {
        XCTAssertEqual(events(#"{"setupComplete": {}}"#), [.setupComplete])
    }

    /// Captured from a real session: the running guess, then the settled
    /// text, then the end of the turn — each in its own message.
    func testRealSessionSequence() {
        XCTAssertEqual(
            events(#"{"serverContent": {"interimInputTranscription": {"text": "Ну давай"}}}"#),
            [.interim("Ну давай")]
        )
        XCTAssertEqual(
            events(#"{"serverContent": {"inputTranscription": {"text": "Ну давай попробуем."}}}"#),
            [.final("Ну давай попробуем.")]
        )
        XCTAssertEqual(events(#"{"serverContent": {"generationComplete": true}}"#), [.complete])
    }

    func testVoiceActivityNoticesAreNotEvents() {
        XCTAssertEqual(
            events(#"{"serverContent": {}, "voiceActivity": {"type": "ACTIVITY_END", "audioOffset": "9.02s"}}"#),
            []
        )
    }

    func testTextAndEndInOneMessage() {
        XCTAssertEqual(
            events(#"{"serverContent": {"inputTranscription": {"text": "всё"}, "turnComplete": true}}"#),
            [.final("всё"), .complete]
        )
    }

    /// Only the input transcription counts: a model that also answered in its
    /// own turn would otherwise paste the dictation twice.
    func testModelTurnTextIsIgnored() {
        XCTAssertEqual(
            events(#"{"serverContent": {"modelTurn": {"parts": [{"text": "эхо"}]}}}"#),
            []
        )
    }

    func testErrorBecomesFailure() {
        XCTAssertEqual(
            events(#"{"error": {"message": "quota"}}"#),
            [.failure("quota")]
        )
    }

    func testGarbageIsNoEvents() {
        XCTAssertEqual(events("not json"), [])
    }

    func testPiecesJoinWithOneSpace() {
        XCTAssertEqual(LiveTranscription.join([" Первое. ", "", "Второе."]), "Первое. Второе.")
        XCTAssertEqual(LiveTranscription.join([]), "")
    }
}

final class StreamingNormalizerTests: XCTestCase {
    func testQuietSpeechIsLiftedToTheSameTargetAsTheFile() {
        var normalizer = StreamingNormalizer()
        let out = normalizer.process([0.1, -0.05])
        // -3 dBFS, as AudioNormalizer targets for the wav.
        XCTAssertEqual(out[0], pow(10, -3 / 20), accuracy: 0.001)
    }

    func testLoudInputIsNeverMadeQuieter() {
        var normalizer = StreamingNormalizer()
        XCTAssertEqual(normalizer.process([0.9, -0.8]), [0.9, -0.8])
    }

    func testSilenceBeforeTheFirstWordIsLeftAlone() {
        var normalizer = StreamingNormalizer()
        XCTAssertEqual(normalizer.process([0.001, -0.001]), [0.001, -0.001])
    }

    /// The gain follows the loudest sample so far and only ever falls.
    func testGainFallsAsTheSpeakerGetsLouder() {
        var normalizer = StreamingNormalizer()
        let first = normalizer.process([0.1])[0]
        _ = normalizer.process([0.4])
        let again = normalizer.process([0.1])[0]
        XCTAssertLessThan(again, first)
    }

    func testOutputStaysInRange() {
        var normalizer = StreamingNormalizer()
        _ = normalizer.process([0.1])
        let out = normalizer.process([0.1, 0.12])
        XCTAssertTrue(out.allSatisfy { abs($0) <= 1 })
    }
}
