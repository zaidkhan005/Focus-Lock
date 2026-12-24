import Foundation

// MARK: - Session state

public enum SessionState: String, Codable, Sendable {
    case active
    case completed
    case endedByRecovery
}

public enum SessionEndReason: String, Codable, Sendable {
    case deadlineReached
    case emergencyRecovery
    case corruptStateRecovery
}

/// The persisted state of a strict session.
///
/// Deadline strategy (see ADR-0003):
///
/// * While the Mac stays booted, remaining time is measured with the
///   monotonic clock only. Wall-clock changes are ignored, so moving the
///   system clock forwards or backwards cannot shorten or extend the session
///   during that boot.
/// * Every checkpoint writes the remaining time together with the wall-clock
///   time of the checkpoint. After a restart the monotonic clock has restarted
///   too, so elapsed time is estimated as `wallNow - checkpointWall`.
///   A wall clock that was moved backwards gives a negative delta, which is
///   clamped to zero: the remaining time is never shortened by a backwards
///   clock change.
/// * A wall clock that was moved forwards while the Mac was off or asleep
///   outside a boot cannot be detected locally without a trusted time source.
///   This is a documented limitation of Standard Strict. It requires
///   administrator access (or physical access), and it is listed in
///   THREAT_MODEL.md. FOCUS LOCK never shortens a session because of a
///   backwards clock change.
public struct SessionRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var profileID: UUID
    public var profileName: String
    public var strictness: Strictness
    public var startedAtWall: Date
    public var initialDuration: TimeInterval
    /// Wall-clock deadline recorded when the session started or re-anchored.
    /// Display only: the authoritative value is computed from the monotonic
    /// anchor (same boot) or the checkpoint (after a restart).
    public var deadlineWall: Date
    /// Remaining time at `anchorMonotonic` for the current boot.
    public var remainingAtAnchor: TimeInterval
    public var anchorMonotonic: TimeInterval
    public var anchorWall: Date
    public var bootID: String
    /// Remaining time at `checkpointWall`, used after a restart.
    public var remainingAtCheckpoint: TimeInterval
    public var checkpointWall: Date
    public var state: SessionState
    public var endReason: SessionEndReason?
    public var endedAtWall: Date?
    public var policy: PolicySnapshot
    public var temporaryExceptions: [TemporaryException]
    /// True when the session was started by the scheduler, false for a manual
    /// session.
    public var scheduled: Bool

    public init(
        id: UUID = UUID(),
        profile: PolicySnapshot,
        duration: TimeInterval,
        clock: FocusClock,
        scheduled: Bool = false
    ) {
        let now = clock.wallNow()
        let clampedDuration = max(1, duration)
        self.id = id
        self.profileID = profile.profileID
        self.profileName = profile.profileName
        self.strictness = profile.strictness
        self.startedAtWall = now
        self.initialDuration = clampedDuration
        self.deadlineWall = now.addingTimeInterval(clampedDuration)
        self.remainingAtAnchor = clampedDuration
        self.anchorMonotonic = clock.monotonicNow()
        self.anchorWall = now
        self.bootID = clock.bootIdentifier()
        self.remainingAtCheckpoint = clampedDuration
        self.checkpointWall = now
        self.state = .active
        self.endReason = nil
        self.endedAtWall = nil
        self.policy = profile
        self.temporaryExceptions = []
        self.scheduled = scheduled
    }
}

// MARK: - Remaining time

public enum TimeSource: String, Codable, Sendable {
    case monotonicSameBoot
    case wallCheckpointAfterReboot
    case ended
}

public struct RemainingInfo: Equatable, Sendable {
    public var remaining: TimeInterval
    public var elapsed: TimeInterval
    public var initialDuration: TimeInterval
    public var timeSource: TimeSource
    public var bootChanged: Bool
    public var wallClockMovedBackward: Bool

    public var remainingFraction: Double {
        guard initialDuration > 0 else { return 0 }
        return max(0, min(1, remaining / initialDuration))
    }

    public var isExpired: Bool { remaining <= 0 }
}

public enum SessionClock {

    /// Computes the remaining time. Never negative, never longer than the
    /// initial duration.
    public static func remaining(for record: SessionRecord, clock: FocusClock) -> RemainingInfo {
        guard record.state == .active else {
            return RemainingInfo(
                remaining: 0,
                elapsed: record.initialDuration,
                initialDuration: record.initialDuration,
                timeSource: .ended,
                bootChanged: false,
                wallClockMovedBackward: false
            )
        }
        let wallNow = clock.wallNow()
        let sameBoot = clock.bootIdentifier() == record.bootID
        let rawRemaining: TimeInterval
        let elapsed: TimeInterval
        let source: TimeSource
        let movedBackward: Bool

        if sameBoot {
            let monoElapsed = max(0, clock.monotonicNow() - record.anchorMonotonic)
            rawRemaining = record.remainingAtAnchor - monoElapsed
            elapsed = record.initialDuration - max(0, min(record.initialDuration, rawRemaining))
            source = .monotonicSameBoot
            movedBackward = wallNow < record.anchorWall.addingTimeInterval(-2.0)
        } else {
            let wallDelta = wallNow.timeIntervalSince(record.checkpointWall)
            let offlineElapsed = max(0, wallDelta)
            rawRemaining = record.remainingAtCheckpoint - offlineElapsed
            elapsed = record.initialDuration - max(0, min(record.initialDuration, rawRemaining))
            source = .wallCheckpointAfterReboot
            movedBackward = wallDelta < -2.0
        }
        let clamped = max(0, min(record.initialDuration, rawRemaining))
        return RemainingInfo(
            remaining: clamped,
            elapsed: elapsed,
            initialDuration: record.initialDuration,
            timeSource: source,
            bootChanged: !sameBoot,
            wallClockMovedBackward: movedBackward
        )
    }

    /// Wall-clock time at which the session will end, as currently estimated.
    public static func estimatedDeadline(for record: SessionRecord, clock: FocusClock) -> Date {
        let info = remaining(for: record, clock: clock)
        return clock.wallNow().addingTimeInterval(info.remaining)
    }

    /// Refreshes the anchors for the current boot. Call after computing the
    /// remaining time and before persisting a checkpoint. Does nothing when
    /// the boot changed (call `rebaseAfterReboot` first).
    public static func reanchor(_ record: inout SessionRecord, clock: FocusClock) {
        guard record.state == .active, clock.bootIdentifier() == record.bootID else { return }
        let info = remaining(for: record, clock: clock)
        let now = clock.wallNow()
        let mono = clock.monotonicNow()
        record.remainingAtAnchor = info.remaining
        record.anchorMonotonic = mono
        record.anchorWall = now
        record.remainingAtCheckpoint = info.remaining
        record.checkpointWall = now
        record.deadlineWall = now.addingTimeInterval(info.remaining)
    }

    /// Rebases a record after a restart. Returns true when the boot changed.
    public static func rebaseAfterReboot(_ record: inout SessionRecord, clock: FocusClock) -> Bool {
        guard record.state == .active else { return false }
        let currentBoot = clock.bootIdentifier()
        guard currentBoot != record.bootID else { return false }
        let info = remaining(for: record, clock: clock)
        let now = clock.wallNow()
        record.bootID = currentBoot
        record.anchorMonotonic = clock.monotonicNow()
        record.anchorWall = now
        record.remainingAtAnchor = info.remaining
        record.remainingAtCheckpoint = info.remaining
        record.checkpointWall = now
        record.deadlineWall = now.addingTimeInterval(info.remaining)
        return true
    }

    /// Returns consistency problems found in a persisted record. An empty
    /// array means the record is internally consistent.
    public static func invariantProblems(for record: SessionRecord) -> [String] {
        var problems: [String] = []
        if record.initialDuration <= 0 {
            problems.append("initialDuration must be positive")
        }
        if record.remainingAtAnchor < -0.001 || record.remainingAtAnchor > record.initialDuration + 0.001 {
            problems.append("remainingAtAnchor is outside the allowed range")
        }
        if record.remainingAtCheckpoint < -0.001 || record.remainingAtCheckpoint > record.initialDuration + 0.001 {
            problems.append("remainingAtCheckpoint is outside the allowed range")
        }
        if record.remainingAtCheckpoint > record.remainingAtAnchor + 1.0 {
            // A separate boot checkpoint must never claim more time left than
            // the last in-boot anchor unless the session was extended, which
            // the product never does.
            problems.append("checkpoint claims more remaining time than the anchor")
        }
        if record.anchorMonotonic < 0 {
            problems.append("anchorMonotonic must not be negative")
        }
        if record.state != .active && record.endedAtWall == nil {
            problems.append("ended session has no end time")
        }
        return problems
    }
}
