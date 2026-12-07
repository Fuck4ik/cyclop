import Foundation

/// One request, and a second copy of it when the first is late or fails.
///
/// Someone is waiting with the cursor in place, so the tail matters more
/// than the average: the proxy can hold a request 20–30 seconds on a
/// credential that is cooling down while the next one answers in five.
public enum HedgedRequest {
    /// Why the second copy went out, for the log.
    public enum Backup {
        case late
        case failed(Error)
    }

    /// Runs `attempt`, and runs it a second time when the delay passes or the
    /// first one fails — whichever comes first. The first text back wins and
    /// the other request is cancelled; an error surfaces only once every
    /// attempt has failed. Never more than two, so an endpoint that is really
    /// down costs one extra refusal before the caller's own fallback.
    ///
    /// An empty text does not win while the other request is still out: the
    /// caller reads it as silence and throws the recording away, and an empty
    /// candidate tends to come back faster than a real transcript would.
    public static func firstSuccess(
        backupAfter delay: TimeInterval,
        onBackup: (Backup) -> Void = { _ in },
        _ attempt: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            func launch() {
                group.addTask {
                    do { return .text(try await attempt()) } catch { return .failed(error) }
                }
            }
            launch()
            group.addTask {
                // Cancelled once a text arrives; the error only means "stop
                // waiting", and the outcome is ignored after a backup exists.
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                return .backupDue
            }

            var running = 1
            var backedUp = false
            var heardSilence = false
            var lastError: Error?

            // A caller that gave up does not want a second request on its
            // behalf — its own cancellation is what failed the first one.
            func backUp(_ reason: Backup) -> Bool {
                guard !backedUp, !Task.isCancelled else { return false }
                backedUp = true
                running += 1
                onBackup(reason)
                launch()
                return true
            }

            while let outcome = try await group.next() {
                switch outcome {
                case .text(let text):
                    running -= 1
                    if text.isEmpty, running > 0 {
                        heardSilence = true
                        continue
                    }
                    group.cancelAll()
                    return text
                case .failed(let error):
                    running -= 1
                    lastError = error
                    if backUp(.failed(error)) { continue }
                    guard running == 0 else { continue }
                    group.cancelAll()
                    if heardSilence { return "" }
                    throw error
                case .backupDue:
                    _ = backUp(.late)
                }
            }
            if heardSilence { return "" }
            throw lastError ?? CancellationError()
        }
    }

    private enum Outcome {
        case text(String)
        case failed(Error)
        case backupDue
    }
}
