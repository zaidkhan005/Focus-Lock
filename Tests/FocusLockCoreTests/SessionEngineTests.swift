import XCTest
@testable import FocusLockCore

final class SessionEngineTests: XCTestCase {

    private func makeRecord(duration: TimeInterval = 3600, clock: SimulatedClock) -> SessionRecord {
        let profile = Profile(name: "Study", websiteRules: [try! DomainRule(rawPattern: "example.com", action: .allow)])
        let snapshot = PolicySnapshot(profile: profile, groups: [], now: clock.wallNow())
        return SessionRecord(profile: snapshot, duration: duration, clock: clock)
    }

    func testRemainingUsesMonotonicClockAndCountsDown() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(clock: clock)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 3600, accuracy: 0.001)
        clock.advance(seconds: 600)
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 3000, accuracy: 0.001)
        XCTAssertEqual(info.timeSource, .monotonicSameBoot)
        XCTAssertEqual(info.elapsed, 600, accuracy: 0.001)
        // Re-anchoring keeps the same remaining time.
        SessionClock.reanchor(&record, clock: clock)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 3000, accuracy: 0.001)
    }

    func testWallClockForwardJumpDoesNotShortenSessionWhileBooted() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:20:00Z"))
        let record = makeRecord(clock: clock) // 09:00 start + 20m elapsed... started at 09:20 in this setup
        clock.advance(seconds: 20) // 09:20:20
        clock.moveWall(by: 5 * 3600) // user sets clock 5 hours ahead
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 3580, accuracy: 0.5, "monotonic clock ignores the wall jump")
    }

    func testWallClockBackwardJumpDoesNotExtendOrShortenWhileBooted() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:20:00Z"))
        var record = makeRecord(clock: clock)
        clock.advance(seconds: 20)
        clock.moveWall(by: -6 * 3600)
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 3580, accuracy: 0.5)
        XCTAssertTrue(info.wallClockMovedBackward)
        // Re-anchoring after a backwards jump keeps remaining time based on
        // the monotonic clock, not on the moved wall clock.
        SessionClock.reanchor(&record, clock: clock)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 3580, accuracy: 0.5)
        XCTAssertEqual(record.remainingAtAnchor, 3580, accuracy: 0.5)
    }

    func testRestartAfterOfflineTimeReducesRemainingByWallDelta() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(duration: 3600, clock: clock)
        clock.advance(seconds: 300)
        SessionClock.reanchor(&record, clock: clock) // checkpoint at 09:05, 3300s left
        // Reboot; machine is off for 10 minutes.
        clock.restart(offline: 600, newBoot: "boot-2")
        let before = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(before.remaining, 2700, accuracy: 0.5)
        XCTAssertTrue(before.bootChanged)
        XCTAssertEqual(before.timeSource, .wallCheckpointAfterReboot)
        let rebased = SessionClock.rebaseAfterReboot(&record, clock: clock)
        XCTAssertTrue(rebased)
        XCTAssertEqual(record.bootID, "boot-2")
        // After rebasing, the monotonic clock takes over again.
        clock.advance(seconds: 100)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 2600, accuracy: 0.5)
    }

    func testRestartWithBackwardsClockDoesNotShortenOrExtend() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(duration: 3600, clock: clock)
        clock.advance(seconds: 100)
        SessionClock.reanchor(&record, clock: clock) // 3500s left at 09:01:40
        clock.boot = "boot-2"
        clock.monotonic = 3
        // Clock was moved back one hour during shutdown.
        clock.setWall(utc("2026-01-05T08:01:40Z"))
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 3500, accuracy: 0.5, "negative offline delta is clamped to zero")
        XCTAssertTrue(info.wallClockMovedBackward)
        SessionClock.rebaseAfterReboot(&record, clock: clock)
        clock.advance(seconds: 200)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 3300, accuracy: 0.5)
    }

    func testRestartWithForwardClockReducesRemainingDocumentedLimitation() {
        // A wall clock moved forward while the Mac is off cannot be detected
        // without a trusted time source. The engine treats the forward delta
        // as elapsed time. This test documents the limitation.
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(duration: 3600, clock: clock)
        clock.advance(seconds: 60)
        SessionClock.reanchor(&record, clock: clock)
        clock.boot = "boot-2"
        clock.monotonic = 3
        clock.setWall(utc("2026-01-05T10:01:00Z")) // two hours more than real
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 0, accuracy: 0.5)
    }

    func testRemainingIsClampedToInitialDurationAndNeverNegative() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        let record = makeRecord(duration: 60, clock: clock)
        clock.advance(seconds: 10_000)
        XCTAssertEqual(SessionClock.remaining(for: record, clock: clock).remaining, 0, accuracy: 0.001)
        var weird = record
        weird.remainingAtAnchor = 999_999
        XCTAssertEqual(SessionClock.remaining(for: weird, clock: clock).remaining, 60, accuracy: 0.001)
    }

    func testInvariantProblemsDetectTamperedRecord() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(duration: 600, clock: clock)
        XCTAssertTrue(SessionClock.invariantProblems(for: record).isEmpty)
        record.remainingAtAnchor = 5000
        XCTAssertFalse(SessionClock.invariantProblems(for: record).isEmpty)
        record = makeRecord(duration: 600, clock: clock)
        record.remainingAtCheckpoint = 900
        XCTAssertFalse(SessionClock.invariantProblems(for: record).isEmpty, "checkpoint cannot claim more time than the anchor")
    }

    func testCompletedSessionHasZeroRemaining() {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        var record = makeRecord(duration: 60, clock: clock)
        record.state = .completed
        record.endedAtWall = clock.wallNow()
        let info = SessionClock.remaining(for: record, clock: clock)
        XCTAssertEqual(info.remaining, 0)
        XCTAssertEqual(info.timeSource, .ended)
    }

    // MARK: Break reminders

    func testBreakReminderIsNilWhenPolicyIsNoneOrInvalid() {
        let start = utc("2026-01-05T09:00:00Z")
        let deadline = start.addingTimeInterval(3600)
        let now = start.addingTimeInterval(600)
        XCTAssertNil(BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: .none, now: now))
        let zero = BreakPolicy(mode: .reminderEvery, intervalMinutes: 0, lengthMinutes: 5)
        XCTAssertNil(BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: zero, now: now))
        let noInterval = BreakPolicy(mode: .reminderEvery, intervalMinutes: nil, lengthMinutes: 5)
        XCTAssertNil(BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: noInterval, now: now))
    }

    func testBreakReminderFindsNextIntervalAndStopsAtDeadline() {
        let start = utc("2026-01-05T09:00:00Z")
        let deadline = start.addingTimeInterval(3600)
        let policy = BreakPolicy(mode: .reminderEvery, intervalMinutes: 25, lengthMinutes: 5)
        // 10 minutes in: next reminder at 09:25.
        XCTAssertEqual(
            BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: start.addingTimeInterval(600)),
            start.addingTimeInterval(1500)
        )
        // Exactly at a reminder boundary: the following reminder is returned.
        XCTAssertEqual(
            BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: start.addingTimeInterval(1500)),
            start.addingTimeInterval(3000)
        )
        // 30 minutes in: the 09:50 reminder is inside the session.
        XCTAssertEqual(
            BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: start.addingTimeInterval(1800)),
            start.addingTimeInterval(3000)
        )
        // 50 minutes in: the next reminder (10:15) would be after the deadline (10:00).
        XCTAssertNil(BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: start.addingTimeInterval(3000)))
        // The session has ended.
        XCTAssertNil(BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: deadline.addingTimeInterval(1)))
        // A wall clock moved back before the start does not loop or crash.
        XCTAssertEqual(
            BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: start.addingTimeInterval(-600)),
            start.addingTimeInterval(1500)
        )
    }
}
