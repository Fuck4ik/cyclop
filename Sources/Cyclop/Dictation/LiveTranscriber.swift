import CyclopDictation
import Foundation

/// One Live API session per take: opened when the key goes down, fed while it
/// is held, asked for the text when it comes up.
///
/// Every piece of state lives on one serial queue. Audio arrives on the
/// render thread, messages on URLSession's, and the answer is awaited from
/// the main actor — a queue is the one place all three can meet without the
/// render thread ever waiting on a lock the network holds.
final class LiveTranscriber: @unchecked Sendable {
    enum Failure: LocalizedError {
        case notConfigured
        case timedOut
        case nothingHeard
        case closed(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "live recognition has no key"
            case .timedOut: return "live recognition did not answer in time"
            case .nothingHeard: return "live recognition returned nothing"
            case .closed(let reason): return "live session closed: \(reason)"
            }
        }
    }

    static var isConfigured: Bool { !CloudCredentials.liveKey.isEmpty }

    private let queue = DispatchQueue(label: "com.cyclop.dictation.live")
    private let session: URLSession
    private let socket: URLSessionWebSocketTask

    // Everything below is touched on `queue` only.
    private var ready = false
    private var ended = false
    private var queued: [Data] = []
    private var batch: [Float] = []
    private var samplesSent = 0
    private var normalizer = StreamingNormalizer()
    private var pieces: [String] = []
    private var outcome: Result<String, Error>?
    private var waiter: CheckedContinuation<String, Error>?

    /// A tenth of a second per message: small enough that the server is
    /// never far behind the voice, large enough not to drown it in frames.
    private static let batchSize = LiveTranscription.sampleRate / 10

    init() throws {
        let key = CloudCredentials.liveKey
        guard !key.isEmpty else { throw Failure.notConfigured }
        var request = URLRequest(url: LiveTranscription.endpoint)
        request.setValue(key, forHTTPHeaderField: LiveTranscription.keyHeader)
        session = URLSession(configuration: .ephemeral)
        socket = session.webSocketTask(with: request)
    }

    /// Connects and asks for a session. Audio appended before the server
    /// agrees is held and sent in order the moment it does: the connection
    /// takes most of a second, and the first words are spoken during it.
    func start() {
        socket.resume()
        transmit(try? LiveTranscription.setupMessage())
        receive()
    }

    /// Called from the render thread with 16 kHz mono samples.
    func append(_ samples: [Float]) {
        queue.async { [self] in
            // A session that already failed will not be asked again; holding
            // the rest of the take for it would only grow memory.
            guard !ended, outcome == nil else { return }
            batch += normalizer.process(samples)
            if batch.count >= Self.batchSize { flushBatch() }
        }
    }

    /// The key came up. Resolves with the cleaned transcript, or throws so
    /// the caller can fall back to the prompted model with the wav.
    func finish() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if let outcome {
                    continuation.resume(with: outcome)
                    return
                }
                waiter = continuation
                guard !ended else { return }
                flushBatch()
                ended = true
                if ready { transmit(try? LiveTranscription.activityEndMessage()) }
                // Measured at 0.3–0.9 s after the last word for takes up to a
                // minute and a half. The margin grows with the take, and a
                // session still connecting when the key came up gets it too.
                let seconds = Double(samplesSent) / Double(LiveTranscription.sampleRate)
                queue.asyncAfter(deadline: .now() + 4 + 0.03 * seconds) { [self] in
                    settle(.failure(Failure.timedOut))
                }
            }
        }
    }

    /// The take was thrown away before it was sent anywhere.
    func cancel() {
        queue.async { [self] in
            ended = true
            settle(.failure(CancellationError()))
        }
    }

    // MARK: - Queue-only

    private func flushBatch() {
        guard !batch.isEmpty else { return }
        samplesSent += batch.count
        let message = try? LiveTranscription.audioMessage(pcm: LiveTranscription.pcm16(batch))
        batch.removeAll(keepingCapacity: true)
        if ready {
            transmit(message)
        } else if let message {
            queued.append(message)
        }
    }

    private func becomeReady() {
        guard !ready else { return }
        ready = true
        transmit(try? LiveTranscription.activityStartMessage())
        queued.forEach { transmit($0) }
        queued.removeAll()
        // A take shorter than the handshake ended while nobody was listening.
        if ended { transmit(try? LiveTranscription.activityEndMessage()) }
    }

    private func handle(_ event: LiveTranscription.Event) {
        switch event {
        case .setupComplete:
            becomeReady()
        case .interim:
            break
        case .final(let text):
            pieces.append(text)
        case .complete:
            // Only the end of the take counts; with activity detection off the
            // server has no other reason to finish, but a stray one must not
            // cut the transcript short.
            guard ended else { return }
            let raw = LiveTranscription.join(pieces)
            // Empty from a take that cleared the recorder's minimum is more
            // likely a glitch than silence, and the prompted model gets a
            // second listen for the price of a few seconds.
            settle(raw.isEmpty ? .failure(Failure.nothingHeard) : .success(DictationCleanup.clean(raw)))
        case .failure(let message):
            settle(.failure(Failure.closed(message)))
        }
    }

    /// The first outcome sticks; the socket closes with it.
    private func settle(_ result: Result<String, Error>) {
        guard outcome == nil else { return }
        outcome = result
        waiter?.resume(with: result)
        waiter = nil
        socket.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    // MARK: - Socket

    /// Sends are queued by the task in call order, so audio cannot overtake
    /// the setup or the end of the turn.
    private func transmit(_ message: Data?) {
        guard let message, let text = String(data: message, encoding: .utf8) else { return }
        socket.send(.string(text)) { [weak self] error in
            guard let self, let error else { return }
            queue.async { self.settle(.failure(Failure.closed(error.localizedDescription))) }
        }
    }

    private func receive() {
        socket.receive { [weak self] result in
            guard let self else { return }
            queue.async {
                switch result {
                case .success(let message):
                    let data: Data
                    switch message {
                    case .data(let bytes): data = bytes
                    case .string(let text): data = Data(text.utf8)
                    @unknown default: return
                    }
                    LiveTranscription.events(from: data).forEach(self.handle)
                    if self.outcome == nil { self.receive() }
                case .failure(let error):
                    let reason = self.socket.closeReason.flatMap { String(data: $0, encoding: .utf8) }
                    self.settle(.failure(Failure.closed(reason ?? error.localizedDescription)))
                }
            }
        }
    }
}
