import Foundation

/// Recognition that listens while the key is still held.
///
/// Every other engine starts after the key comes up, and through the proxy
/// that floor is about three seconds even for a single word. The Live API
/// hears the audio as it is spoken, so when the key comes up there is almost
/// nothing left to do: on real dictations the text arrived 0.3–0.9 seconds
/// after the last word.
///
/// The price is that the speech model behind it takes no prompt — fillers
/// stay in and some English terms come back in Cyrillic — which is what
/// `DictationCleanup` is for, and why this is a mode of its own rather than a
/// replacement for the prompted cloud model.
///
/// It talks to Google directly: the proxy has no WebSocket passthrough, so
/// this takes a Google AI Studio key of its own.
public enum LiveTranscription {
    /// The dedicated speech model. The general live models only answer with
    /// audio; this one answers with text, which is all dictation wants.
    public static let model = "gemini-3.5-transcribe-live"

    public static let endpoint = URL(
        string: "wss://generativelanguage.googleapis.com/ws/"
            + "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    )!

    /// The header the key travels in — not the query string, where it would
    /// end up in any log that prints the URL.
    public static let keyHeader = "x-goog-api-key"

    /// What the microphone path hands over: 16 kHz mono.
    public static let sampleRate = 16_000

    // MARK: - Outgoing

    /// Opens the session. Voice activity detection is off on purpose: the key
    /// is the turn — a pause mid-sentence must not end the dictation, and the
    /// release must end it at once rather than after the server hears enough
    /// silence.
    public static func setupMessage() throws -> Data {
        try encode([
            "setup": [
                "model": "models/\(model)",
                "generationConfig": ["responseModalities": ["TEXT"]],
                "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
            ] as [String: Any],
        ])
    }

    /// The key went down.
    public static func activityStartMessage() throws -> Data {
        try encode(["realtimeInput": ["activityStart": [String: Any]()]])
    }

    /// The key came up: the transcript follows within a second.
    public static func activityEndMessage() throws -> Data {
        try encode(["realtimeInput": ["activityEnd": [String: Any]()]])
    }

    public static func audioMessage(pcm: Data) throws -> Data {
        try encode([
            "realtimeInput": [
                "audio": [
                    "data": pcm.base64EncodedString(),
                    "mimeType": "audio/pcm;rate=\(sampleRate)",
                ]
            ]
        ])
    }

    /// Float samples as 16-bit little-endian PCM, the only raw format the
    /// endpoint takes. Clamped, so a normalised peak that lands a hair over
    /// full scale cannot wrap around into a click.
    public static func pcm16(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            let value = Int16((clamped * Float(Int16.max)).rounded())
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    // MARK: - Incoming

    public enum Event: Equatable {
        case setupComplete
        /// The running guess while the key is held. Revised as more audio
        /// comes in, so it is for showing, never for pasting.
        case interim(String)
        /// A settled piece of the transcript.
        case final(String)
        /// Nothing more is coming for this turn.
        case complete
        case failure(String)
    }

    /// One server message can carry several of these at once, and unknown
    /// fields — voice-activity notices, usage — are simply not events.
    public static func events(from data: Data) -> [Event] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var events: [Event] = []
        if json["setupComplete"] != nil {
            events.append(.setupComplete)
        }
        if let error = json["error"] as? [String: Any] {
            events.append(.failure(error["message"] as? String ?? "live session error"))
        }
        if let content = json["serverContent"] as? [String: Any] {
            if let interim = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String {
                events.append(.interim(interim))
            }
            // Only the input transcription, never the model turn: a model
            // that filled both would paste the dictation twice, and one that
            // moved to the other field falls back to the prompted model on
            // an empty answer instead.
            if let text = (content["inputTranscription"] as? [String: Any])?["text"] as? String {
                events.append(.final(text))
            }
            if content["generationComplete"] as? Bool == true || content["turnComplete"] as? Bool == true {
                events.append(.complete)
            }
        }
        return events
    }

    /// Settled pieces joined into one transcript. A long take can come back
    /// in more than one piece, and the pieces carry no separator of their own.
    public static func join(_ pieces: [String]) -> String {
        pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
