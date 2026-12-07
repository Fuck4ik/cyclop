import XCTest
@testable import CyclopDictation

final class HedgedRequestTests: XCTestCase {
    private struct Refused: Error {}

    /// Numbers the attempts, so each test can script what the first and the
    /// second request do.
    private actor Calls {
        private(set) var count = 0
        func next() -> Int {
            count += 1
            return count
        }
    }

    private func sleep(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testQuickAnswerSendsNoBackup() async throws {
        let calls = Calls()
        var backups = 0
        let text = try await HedgedRequest.firstSuccess(
            backupAfter: 0.5, onBackup: { _ in backups += 1 }
        ) {
            _ = await calls.next()
            return "готово"
        }
        XCTAssertEqual(text, "готово")
        let count = await calls.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(backups, 0)
    }

    /// The whole point: a stuck first request must not hold the dictation
    /// hostage once the backup has answered.
    func testLateFirstLosesToTheBackup() async throws {
        let calls = Calls()
        let started = Date()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 0.1) {
            if await calls.next() == 1 {
                try await self.sleep(5)
                return "первый"
            }
            return "второй"
        }
        XCTAssertEqual(text, "второй")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testBackupIsReportedAsLate() async throws {
        let calls = Calls()
        var reasons: [String] = []
        _ = try await HedgedRequest.firstSuccess(backupAfter: 0.05, onBackup: { reason in
            if case .late = reason { reasons.append("late") }
        }) {
            if await calls.next() == 1 { try await self.sleep(5) }
            return "текст"
        }
        XCTAssertEqual(reasons, ["late"])
    }

    /// A failure does not wait out the delay: the backup goes at once.
    func testFailureSendsTheBackupImmediately() async throws {
        let calls = Calls()
        let started = Date()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 5) {
            if await calls.next() == 1 { throw Refused() }
            return "со второй попытки"
        }
        XCTAssertEqual(text, "со второй попытки")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// Two refusals and the caller hears about it — that is what hands the
    /// take over to Whisper.
    func testTwoFailuresThrow() async throws {
        let calls = Calls()
        do {
            _ = try await HedgedRequest.firstSuccess(backupAfter: 5) {
                _ = await calls.next()
                throw Refused()
            }
            XCTFail("expected an error")
        } catch is Refused {}
        let count = await calls.count
        XCTAssertEqual(count, 2)
    }

    /// A late first request that then fails must not end the wait while the
    /// backup is still on its way.
    func testFirstFailingAfterBackupWaitsForTheBackup() async throws {
        let calls = Calls()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 0.05) {
            if await calls.next() == 1 {
                try await self.sleep(0.1)
                throw Refused()
            }
            try await self.sleep(0.3)
            return "дождались"
        }
        XCTAssertEqual(text, "дождались")
    }

    /// The loss the review caught: the late request came back empty first and
    /// cancelled the backup that was carrying the actual words.
    func testEmptyAnswerDoesNotBeatTheOtherRequest() async throws {
        let calls = Calls()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 0.05) {
            if await calls.next() == 1 {
                try await self.sleep(0.1)
                return ""
            }
            try await self.sleep(0.3)
            return "слова"
        }
        XCTAssertEqual(text, "слова")
    }

    /// Silence on its own is still silence — no backup chasing it.
    func testEmptyAnswerAloneIsReturnedAsIs() async throws {
        let calls = Calls()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 5) {
            _ = await calls.next()
            return ""
        }
        XCTAssertEqual(text, "")
        let count = await calls.count
        XCTAssertEqual(count, 1)
    }

    func testEmptyAnswerSurvivesTheOtherFailing() async throws {
        let calls = Calls()
        let text = try await HedgedRequest.firstSuccess(backupAfter: 0.05) {
            if await calls.next() == 1 {
                try await self.sleep(0.1)
                return ""
            }
            try await self.sleep(0.2)
            throw Refused()
        }
        XCTAssertEqual(text, "")
    }

    /// A caller that gave up must not get a second request sent for it.
    func testCancelledCallerSendsNoBackup() async throws {
        let calls = Calls()
        let task = Task {
            try await HedgedRequest.firstSuccess(backupAfter: 5) {
                _ = await calls.next()
                try await self.sleep(5)
                return "поздно"
            }
        }
        try await sleep(0.1)
        task.cancel()
        _ = try? await task.value
        let count = await calls.count
        XCTAssertEqual(count, 1)
    }

    func testNeverMoreThanTwoAttempts() async throws {
        let calls = Calls()
        do {
            _ = try await HedgedRequest.firstSuccess(backupAfter: 0.01) {
                _ = await calls.next()
                try await self.sleep(0.1)
                throw Refused()
            }
        } catch {}
        let count = await calls.count
        XCTAssertEqual(count, 2)
    }
}
