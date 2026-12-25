import Foundation

// MARK: - Errors and authorization

public enum FocusLockError: Error, Equatable, LocalizedError {
    case profileNotFound
    case profileNameEmpty
    case invalidDuration
    case strictSessionActive(remainingSeconds: TimeInterval)
    case noActiveSession
    case sessionStateCorrupt
    case temporaryExceptionsNotAllowed
    case invalidTemporaryException(String)
    case dependencyNotFound
    case dependencyAlreadyDecided
    case scheduleRuleInvalid(String)
    case curiosityTextEmpty
    case studyEnvironmentUnavailable
    case importFailed(String)

    public var errorDescription: String? {
        switch self {
        case .profileNotFound: return "The profile does not exist."
        case .profileNameEmpty: return "A profile needs a name."
        case .invalidDuration: return "The session duration must be between 1 second and 7 days."
        case .strictSessionActive(let remaining):
            let minutes = Int((remaining / 60).rounded(.up))
            return "A strict session is active with about \(minutes) minute(s) left. This action is locked until the session deadline."
        case .noActiveSession: return "There is no active session."
        case .sessionStateCorrupt:
            return "The saved session state is damaged. FOCUS LOCK fails closed and requires administrator emergency recovery."
        case .temporaryExceptionsNotAllowed:
            return "This profile does not allow temporary exceptions during a strict session."
        case .invalidTemporaryException(let reason): return reason
        case .dependencyNotFound: return "The dependency suggestion does not exist."
        case .dependencyAlreadyDecided: return "The dependency suggestion was already approved or rejected."
        case .scheduleRuleInvalid(let reason): return reason
        case .curiosityTextEmpty: return "Write something to capture."
        case .studyEnvironmentUnavailable: return "This profile has no study environment."
        case .importFailed(let reason): return "Import failed: \(reason)"
        }
    }
}

/// Proof that an administrator approved an emergency recovery. The privileged
/// enforcement daemon creates this only after macOS has verified an
/// administrator's credentials. The unprivileged app cannot write the policy
/// database, so it cannot use this path.
public struct EmergencyAuthorization: Equatable, Sendable {
    public let authorizedBy: String
    public let method: String
    public let timestamp: Date

    public init(authorizedBy: String, method: String, timestamp: Date = Date()) {
        self.authorizedBy = authorizedBy
        self.method = method
        self.timestamp = timestamp
    }
}

// MARK: - Supporting result types

public struct SessionSnapshot: Equatable, Sendable {
    public var record: SessionRecord
    public var remaining: RemainingInfo
}

public enum SessionRefreshResult: Equatable, Sendable {
    case none
    case active(SessionSnapshot)
    case completed(SessionRecord)
}

public struct BlockedPageInfo: Codable, Equatable, Sendable {
    public var domain: String
    public var profileName: String
    public var ruleDescription: String
    public var remainingSeconds: TimeInterval
    public var temporaryExceptionAllowed: Bool
    public var sessionID: UUID
    public var message: String
}

public struct StudyEnvironmentPlan: Codable, Equatable, Sendable {
    public var name: String
    public var applicationsToOpen: [String]
    public var filesToOpen: [String]
    public var urlsToOpen: [URL]
    public var skippedItems: [String]
}

// MARK: - Service

/// The main local API used by the app, the daemon and the CLI. It enforces
/// product rules in one place: strict sessions cannot be edited, profiles
/// cannot change during a strict session, and every decision is logged.
public final class FocusLockService {
    public let store: FocusLockStore
    public let clock: FocusClock
    private var corruptStateLogged = false

    public init(store: FocusLockStore, clock: FocusClock = SystemClock()) {
        self.store = store
        self.clock = clock
    }

    // MARK: Internal helpers

    private func now() -> Date {
        return clock.wallNow()
    }

    @discardableResult
    private func log(
        _ category: LogCategory,
        destination: String,
        result: LogResult,
        mechanism: String,
        reason: String,
        profileID: UUID? = nil,
        profileName: String? = nil,
        sessionID: UUID? = nil,
        ruleID: UUID? = nil,
        detail: String? = nil,
        failureOrUncertainty: String? = nil
    ) -> LogEntry? {
        let entry = LogEntry(
            timestamp: now(),
            category: category,
            destination: destination,
            result: result,
            profileID: profileID,
            profileName: profileName,
            sessionID: sessionID,
            ruleID: ruleID,
            mechanism: mechanism,
            reason: reason,
            detail: detail,
            failureOrUncertainty: failureOrUncertainty
        )
        return try? store.appendLog(entry)
    }

    /// Loads the active record. Throws `.sessionStateCorrupt` when both copies
    /// of the saved state are damaged, so callers fail closed.
    public func loadActiveRecord() throws -> SessionRecord? {
        switch try store.loadActiveSession() {
        case .none:
            return nil
        case .active(let record, let recoveredFromBackup):
            let problems = SessionClock.invariantProblems(for: record)
            if !problems.isEmpty {
                try logCorruptStateOnce(detail: "Invariant failure: " + problems.joined(separator: "; "))
                throw FocusLockError.sessionStateCorrupt
            }
            if recoveredFromBackup {
                try logCorruptStateOnce(detail: "Primary session copy was damaged; restored from mirror copy.")
            }
            return record
        case .corrupt:
            try logCorruptStateOnce(detail: "Both the primary and mirror session copies are damaged.")
            throw FocusLockError.sessionStateCorrupt
        }
    }

    private func logCorruptStateOnce(detail: String) throws {
        guard !corruptStateLogged else { return }
        corruptStateLogged = true
        _ = try? store.appendLog(
            LogEntry(
                timestamp: now(),
                category: .recovery,
                destination: "session-state",
                result: .failure,
                mechanism: "session-engine",
                reason: "Saved strict-session state is damaged. Failing closed; administrator emergency recovery is required.",
                detail: detail,
                failureOrUncertainty: detail
            )
        )
    }

    private func guardNoActiveStrictSession() throws {
        if let record = try loadActiveRecord() {
            let info = SessionClock.remaining(for: record, clock: clock)
            if info.remaining > 0 {
                throw FocusLockError.strictSessionActive(remainingSeconds: info.remaining)
            }
        }
    }

    // MARK: Profiles

    public func createProfile(
        name: String,
        strictness: Strictness = .standardStrict,
        websiteRules: [DomainRule] = [],
        applicationRules: [ApplicationRule] = [],
        enforceApplicationAllowlist: Bool = false,
        allowTemporaryExceptions: Bool = false
    ) throws -> Profile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FocusLockError.profileNameEmpty }
        let profile = Profile(
            name: trimmed,
            strictness: strictness,
            websiteRules: websiteRules,
            enforceApplicationAllowlist: enforceApplicationAllowlist,
            applicationRules: applicationRules,
            allowTemporaryExceptions: allowTemporaryExceptions,
            createdAt: now(),
            updatedAt: now()
        )
        try store.saveProfile(profile)
        return profile
    }

    @discardableResult
    public func updateProfile(_ profile: Profile) throws -> Profile {
        try guardNoActiveStrictSession()
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FocusLockError.profileNameEmpty }
        guard try store.profile(id: profile.id) != nil else { throw FocusLockError.profileNotFound }
        var updated = profile
        updated.name = trimmed
        updated.updatedAt = now()
        try store.saveProfile(updated)
        return updated
    }

    /// Creates or replaces a profile from a complete `Profile` value. Used by
    /// the app's profile editor so rules, break policy and study environment
    /// are saved together. Rejected during an active strict session: the
    /// running session keeps its frozen snapshot in any case.
    @discardableResult
    public func saveProfile(_ profile: Profile) throws -> Profile {
        try guardNoActiveStrictSession()
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FocusLockError.profileNameEmpty }
        if try store.profile(id: profile.id) != nil {
            return try updateProfile(profile)
        }
        var created = profile
        created.name = trimmed
        created.createdAt = now()
        created.updatedAt = now()
        try store.saveProfile(created)
        return created
    }

    public func deleteProfile(id: UUID) throws {
        try guardNoActiveStrictSession()
        guard try store.profile(id: id) != nil else { throw FocusLockError.profileNotFound }
        try store.deleteProfile(id: id)
    }

    public func profiles() throws -> [Profile] {
        return try store.allProfiles()
    }

    public func profile(id: UUID) throws -> Profile? {
        return try store.profile(id: id)
    }

    /// Adds a website rule to a profile. Only allowed outside a strict session.
    @discardableResult
    public func addWebsiteRule(profileID: UUID, rule: DomainRule) throws -> Profile {
        try guardNoActiveStrictSession()
        guard var profile = try store.profile(id: profileID) else { throw FocusLockError.profileNotFound }
        profile.websiteRules.append(rule)
        return try updateProfile(profile)
    }

    @discardableResult
    public func removeWebsiteRule(profileID: UUID, ruleID: UUID) throws -> Profile {
        try guardNoActiveStrictSession()
        guard var profile = try store.profile(id: profileID) else { throw FocusLockError.profileNotFound }
        profile.websiteRules.removeAll { $0.id == ruleID }
        return try updateProfile(profile)
    }

    @discardableResult
    public func addApplicationRule(profileID: UUID, rule: ApplicationRule) throws -> Profile {
        try guardNoActiveStrictSession()
        guard var profile = try store.profile(id: profileID) else { throw FocusLockError.profileNotFound }
        profile.applicationRules.append(rule)
        return try updateProfile(profile)
    }

    // MARK: Domain groups

    public func saveDomainGroup(_ group: DomainGroup) throws {
        try guardNoActiveStrictSession()
        try store.saveDomainGroup(group)
    }

    public func domainGroups() throws -> [DomainGroup] {
        return try store.allDomainGroups()
    }

    public func deleteDomainGroup(id: UUID) throws {
        try guardNoActiveStrictSession()
        try store.deleteDomainGroup(id: id)
    }

    // MARK: Schedule editing

    public func saveScheduleRule(_ rule: ScheduleRule) throws {
        try guardNoActiveStrictSession()
        guard rule.durationMinutes > 0 else { throw FocusLockError.scheduleRuleInvalid("Duration must be positive.") }
        guard !rule.weekdays.isEmpty else { throw FocusLockError.scheduleRuleInvalid("Choose at least one weekday.") }
        guard TimeZone(identifier: rule.timeZoneIdentifier) != nil else {
            throw FocusLockError.scheduleRuleInvalid("Unknown time zone: \(rule.timeZoneIdentifier)")
        }
        guard try store.profile(id: rule.profileID) != nil else { throw FocusLockError.profileNotFound }
        try store.saveScheduleRule(rule)
    }

    public func deleteScheduleRule(id: UUID) throws {
        try guardNoActiveStrictSession()
        try store.deleteScheduleRule(id: id)
    }

    public func saveHoliday(_ holiday: Holiday) throws {
        try guardNoActiveStrictSession()
        try store.saveHoliday(holiday)
    }

    public func deleteHoliday(id: UUID) throws {
        try guardNoActiveStrictSession()
        try store.deleteHoliday(id: id)
    }

    public func saveScheduleOverride(_ override: ScheduleOverride) throws {
        try guardNoActiveStrictSession()
        if override.kind == .profile {
            guard let profileID = override.profileID else {
                throw FocusLockError.scheduleRuleInvalid("A profile override needs a profile.")
            }
            guard try store.profile(id: profileID) != nil else { throw FocusLockError.profileNotFound }
        }
        guard override.end > override.start else {
            throw FocusLockError.scheduleRuleInvalid("The override must end after it starts.")
        }
        try store.saveScheduleOverride(override)
    }

    public func deleteScheduleOverride(id: UUID) throws {
        try guardNoActiveStrictSession()
        try store.deleteScheduleOverride(id: id)
    }

    public func scheduler() throws -> Scheduler {
        return Scheduler(
            rules: try store.allScheduleRules(),
            holidays: try store.allHolidays(),
            overrides: try store.allScheduleOverrides()
        )
    }

    public func activeScheduledWindow() throws -> ScheduleWindow? {
        return try scheduler().activeWindow(at: now())
    }

    public func upcomingWindows(days: Int = 7, limit: Int = 20) throws -> [ScheduleWindow] {
        return try scheduler().upcoming(from: now(), days: days, limit: limit)
    }

    /// Starts the scheduled session when a window is active and no session is
    /// running. Called by the enforcement service on a timer and on startup.
    /// Returns the active record (existing or newly started), or nil.
    @discardableResult
    public func applySchedule() throws -> SessionRecord? {
        if var existing = try loadActiveRecord() {
            let info = SessionClock.remaining(for: existing, clock: clock)
            if info.remaining > 0 {
                return existing
            }
            // The session should have ended; complete it first.
            try completeExpired(&existing)
            return nil
        }
        guard let window = try activeScheduledWindow() else { return nil }
        guard let profile = try store.profile(id: window.profileID) else {
            _ = log(
                .schedule,
                destination: window.profileID.uuidString,
                result: .failure,
                mechanism: "scheduler",
                reason: "Scheduled window “\(window.name)” references a missing profile; no session was started.",
                failureOrUncertainty: "Profile not found."
            )
            return nil
        }
        let groups = try store.allDomainGroups()
        let effectiveStrictness: Strictness = profile.strictness == .maximumLock ? .maximumLock : window.strictness
        var snapshot = PolicySnapshot(profile: profile, groups: groups, now: now())
        snapshot.strictness = effectiveStrictness
        let duration = max(1, window.end.timeIntervalSince(now()))
        let record = SessionRecord(profile: snapshot, duration: duration, clock: clock, scheduled: true)
        try store.saveActiveSession(record)
        _ = log(
            .session,
            destination: profile.name,
            result: .info,
            mechanism: "scheduler",
            reason: "Scheduled strict session started by “\(window.name)”. Ends \(ISO8601DateFormatter().string(from: window.end)).",
            profileID: profile.id,
            profileName: profile.name,
            sessionID: record.id
        )
        return record
    }

    // MARK: Sessions

    /// Starts a manual strict session. Rejected when a strict session is
    /// already active or when the saved session state is corrupt.
    @discardableResult
    public func startSession(profileID: UUID, duration: TimeInterval) throws -> SessionRecord {
        if let existing = try loadActiveRecord() {
            let info = SessionClock.remaining(for: existing, clock: clock)
            if info.remaining > 0 {
                throw FocusLockError.strictSessionActive(remainingSeconds: info.remaining)
            }
            var expired = existing
            try completeExpired(&expired)
        }
        guard duration >= 1, duration <= 7 * 24 * 3600 else {
            throw FocusLockError.invalidDuration
        }
        guard let profile = try store.profile(id: profileID) else {
            throw FocusLockError.profileNotFound
        }
        let groups = try store.allDomainGroups()
        let snapshot = PolicySnapshot(profile: profile, groups: groups, now: now())
        let record = SessionRecord(profile: snapshot, duration: duration, clock: clock, scheduled: false)
        try store.saveActiveSession(record)
        _ = log(
            .session,
            destination: profile.name,
            result: .info,
            mechanism: "session-engine",
            reason: "Strict session started by the user for \(Int(duration)) second(s). Strictness: \(record.strictness.displayName).",
            profileID: profile.id,
            profileName: profile.name,
            sessionID: record.id
        )
        return record
    }

    /// Returns the active session after checking the clock. Does not write.
    public func activeSession() throws -> SessionSnapshot? {
        guard let record = try loadActiveRecord() else { return nil }
        let info = SessionClock.remaining(for: record, clock: clock)
        guard info.remaining > 0 else { return nil }
        return SessionSnapshot(record: record, remaining: info)
    }

    /// Refreshes and checkpoints the session state. Completes the session at
    /// its deadline. Rebases after a restart. Returns what happened.
    public func refreshSession() throws -> SessionRefreshResult {
        guard var record = try loadActiveRecord() else { return .none }
        // Values from before the reboot rebase, used for restart anomaly logs.
        let preRebase = SessionClock.remaining(for: record, clock: clock)
        let remainingBeforeRestart = record.remainingAtCheckpoint
        let offlineWallDelta = clock.wallNow().timeIntervalSince(record.checkpointWall)
        let bootChanged = SessionClock.rebaseAfterReboot(&record, clock: clock)
        if bootChanged {
            _ = log(
                .system,
                destination: "session-state",
                result: .info,
                mechanism: "session-engine",
                reason: "Session restored after restart. Remaining time is based on the last checkpoint; a backwards wall-clock change cannot shorten it.",
                profileID: record.profileID,
                profileName: record.profileName,
                sessionID: record.id,
                detail: "Offline wall-clock gap since the last checkpoint: \(Int(offlineWallDelta)) second(s)."
            )
            if preRebase.wallClockMovedBackward {
                _ = log(
                    .system,
                    destination: "session-state",
                    result: .info,
                    mechanism: "session-engine",
                    reason: "Wall clock moved backwards across the restart. Remaining time was not shortened.",
                    profileID: record.profileID,
                    profileName: record.profileName,
                    sessionID: record.id,
                    failureOrUncertainty: "Clock anomaly: the wall clock is earlier than the last checkpoint. This is logged for review."
                )
            } else if remainingBeforeRestart > 0, offlineWallDelta >= remainingBeforeRestart {
                // The gap since the last checkpoint used up the session. A
                // normal shutdown does this too, so this is a flag, not proof
                // of tampering. A forward clock change while off cannot be
                // detected locally (documented Standard Strict limitation).
                _ = log(
                    .system,
                    destination: "session-state",
                    result: .failure,
                    mechanism: "session-engine",
                    reason: "The session deadline was reached while the Mac was off or restarting. Remaining time at the last checkpoint was \(Int(remainingBeforeRestart)) second(s) and the offline wall-clock gap was \(Int(offlineWallDelta)) second(s).",
                    profileID: record.profileID,
                    profileName: record.profileName,
                    sessionID: record.id,
                    failureOrUncertainty: "Possible forward clock change while off; it cannot be detected locally. This is logged for review."
                )
            }
        }
        let info = SessionClock.remaining(for: record, clock: clock)
        if info.remaining <= 0 {
            try completeExpired(&record)
            return .completed(record)
        }
        SessionClock.reanchor(&record, clock: clock)
        try store.saveActiveSession(record)
        let refreshed = SessionClock.remaining(for: record, clock: clock)
        return .active(SessionSnapshot(record: record, remaining: refreshed))
    }

    private func completeExpired(_ record: inout SessionRecord) throws {
        let wallNow = now()
        record.remainingAtAnchor = 0
        record.remainingAtCheckpoint = 0
        record.checkpointWall = wallNow
        record.anchorWall = wallNow
        record.anchorMonotonic = clock.monotonicNow()
        record.bootID = clock.bootIdentifier()
        record.deadlineWall = wallNow
        record.state = .completed
        record.endReason = .deadlineReached
        record.endedAtWall = wallNow
        try store.finishSession(record)
        _ = log(
            .session,
            destination: record.profileName,
            result: .info,
            mechanism: "session-engine",
            reason: "Strict session ended because its deadline was reached. Restrictions are released.",
            profileID: record.profileID,
            profileName: record.profileName,
            sessionID: record.id
        )
    }

    /// Ends an active session after an administrator-authorized emergency
    /// recovery. This is the only code path that can end a strict session
    /// before its deadline. It is always logged as a critical recovery event.
    public func emergencyRecovery(authorization: EmergencyAuthorization, reason: String) throws {
        // Recovery must work even when the saved state is damaged, so it
        // inspects the raw store result instead of failing on load.
        let loaded: ActiveSessionLoad
        do {
            _ = try loadActiveRecord()
            loaded = try store.loadActiveSession()
        } catch FocusLockError.sessionStateCorrupt {
            loaded = .corrupt
        }
        switch loaded {
        case .none:
            throw FocusLockError.noActiveSession
        case .corrupt:
            try store.clearActiveSession()
            _ = try store.appendLog(
                LogEntry(
                    timestamp: now(),
                    category: .recovery,
                    destination: "session-state",
                    result: .info,
                    mechanism: "recovery",
                    reason: "Corrupt session state cleared by administrator emergency recovery.",
                    detail: "Authorized by \(authorization.authorizedBy) via \(authorization.method). Reason: \(reason)"
                )
            )
            corruptStateLogged = false
            return
        case .active(var record, _):
            let wallNow = now()
            record.remainingAtAnchor = 0
            record.remainingAtCheckpoint = 0
            record.checkpointWall = wallNow
            record.anchorWall = wallNow
            record.anchorMonotonic = clock.monotonicNow()
            record.bootID = clock.bootIdentifier()
            record.state = .endedByRecovery
            record.endReason = .emergencyRecovery
            record.endedAtWall = wallNow
            try store.finishSession(record)
            _ = log(
                .recovery,
                destination: record.profileName,
                result: .info,
                mechanism: "recovery",
                reason: "Strict session ended early by administrator emergency recovery.",
                profileID: record.profileID,
                profileName: record.profileName,
                sessionID: record.id,
                detail: "Authorized by \(authorization.authorizedBy) via \(authorization.method). Reason: \(reason)"
            )
        }
    }

    public func completedSessions() throws -> [SessionRecord] {
        return try store.allSessions()
    }

    // MARK: Locked controls (must always fail during a strict session)

    public func requestStopSession() throws {
        if let record = try loadActiveRecord(), SessionClock.remaining(for: record, clock: clock).remaining > 0 {
            throw FocusLockError.strictSessionActive(remainingSeconds: SessionClock.remaining(for: record, clock: clock).remaining)
        }
        throw FocusLockError.noActiveSession
    }

    public func requestPauseSession() throws {
        try requestStopSession()
    }

    public func requestShortenSession(by seconds: TimeInterval) throws {
        if let record = try loadActiveRecord(), SessionClock.remaining(for: record, clock: clock).remaining > 0 {
            throw FocusLockError.strictSessionActive(remainingSeconds: SessionClock.remaining(for: record, clock: clock).remaining)
        }
        throw FocusLockError.noActiveSession
    }

    public func requestProfileSwitch(to profileID: UUID) throws {
        if let record = try loadActiveRecord(), SessionClock.remaining(for: record, clock: clock).remaining > 0 {
            throw FocusLockError.strictSessionActive(remainingSeconds: SessionClock.remaining(for: record, clock: clock).remaining)
        }
        throw FocusLockError.profileNotFound
    }

    // MARK: Network decisions

    /// Decides whether a network connection to `host` is allowed right now.
    /// Outside a strict session everything is allowed (FOCUS LOCK does not
    /// filter without a session). Inside a strict session the frozen snapshot
    /// applies with deny-by-default. Every decision inside a session is
    /// logged, and a blocked domain without an explicit deny rule creates a
    /// pending dependency suggestion for the user to review later.
    public func decideNetwork(
        host: String?,
        port: Int? = nil,
        appBundleID: String? = nil,
        mechanism: String = "core-policy"
    ) throws -> DomainDecision {
        let wallNow = now()
        guard var record = try loadActiveRecord() else {
            return DomainDecision(
                allowed: true,
                host: DomainRules.normalizeForMatching(host ?? ""),
                ruleDescription: "no session",
                reason: "No strict session is active; FOCUS LOCK is not filtering.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        let info = SessionClock.remaining(for: record, clock: clock)
        if info.remaining <= 0 {
            try completeExpired(&record)
            return DomainDecision(
                allowed: true,
                host: DomainRules.normalizeForMatching(host ?? ""),
                ruleDescription: "session ended",
                reason: "The strict session reached its deadline; restrictions are released.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        let snapshot = record.policy
        let normalizedHost = DomainRules.normalizeForMatching(host ?? "")

        // Temporary exception (exact host only, active and within session).
        if !normalizedHost.isEmpty, snapshot.allowTemporaryExceptions {
            if record.temporaryExceptions.contains(where: { $0.host == normalizedHost && wallNow < $0.expiresAt && wallNow < SessionClock.estimatedDeadline(for: record, clock: clock) }) {
                let decision = DomainDecision(
                    allowed: true,
                    host: normalizedHost,
                    ruleDescription: "temporary exception",
                    reason: "Allowed by a temporary exception that expires during this session.",
                    defaultDeny: false,
                    mechanism: "temporary-exception"
                )
                logNetworkDecision(decision, snapshot: snapshot, sessionID: record.id, port: port, app: appBundleID, mechanism: "temporary-exception", hostWasKnown: true)
                return decision
            }
        }

        // If the initiating application is blocked, block regardless of domain.
        if snapshot.enforceApplicationAllowlist, let app = appBundleID, !app.isEmpty {
            let appDecision = PolicyEngine.decideApplication(
                bundleIdentifier: app,
                rules: snapshot.applicationRules,
                enforceAllowlist: true,
                mechanism: mechanism
            )
            if !appDecision.allowed {
                let decision = DomainDecision(
                    allowed: false,
                    host: normalizedHost,
                    ruleID: appDecision.ruleID,
                    ruleDescription: appDecision.ruleDescription,
                    reason: "Blocked because the application \(app) is not allowed: \(appDecision.reason)",
                    defaultDeny: appDecision.defaultDeny,
                    mechanism: mechanism
                )
                logNetworkDecision(decision, snapshot: snapshot, sessionID: record.id, port: port, app: appBundleID, mechanism: mechanism, hostWasKnown: !normalizedHost.isEmpty)
                return decision
            }
        }

        let decision = PolicyEngine.decide(host: host, rules: snapshot.websiteRules, now: wallNow, mechanism: mechanism)
        let hostKnown = !decision.host.isEmpty
        logNetworkDecision(decision, snapshot: snapshot, sessionID: record.id, port: port, app: appBundleID, mechanism: mechanism, hostWasKnown: hostKnown)

        if !decision.allowed && decision.defaultDeny && hostKnown {
            try recordDependencySuggestion(
                host: decision.host,
                snapshot: snapshot,
                sessionID: record.id,
                app: appBundleID,
                now: wallNow
            )
        }
        return decision
    }

    private func logNetworkDecision(
        _ decision: DomainDecision,
        snapshot: PolicySnapshot,
        sessionID: UUID,
        port: Int?,
        app: String?,
        mechanism: String,
        hostWasKnown: Bool
    ) {
        guard snapshot.loggingEnabled else { return }
        var detailParts: [String] = []
        if let port = port { detailParts.append("port \(port)") }
        if let app = app, !app.isEmpty { detailParts.append("app \(app)") }
        let destination = hostWasKnown ? decision.host : "(unknown host)"
        let uncertainty: String? = hostWasKnown
            ? nil
            : "The hostname could not be identified. The connection was blocked by default deny; the destination cannot be named."
        _ = log(
            .network,
            destination: destination,
            result: decision.allowed ? .allowed : .blocked,
            mechanism: mechanism,
            reason: decision.reason,
            profileID: snapshot.profileID,
            profileName: snapshot.profileName,
            sessionID: sessionID,
            ruleID: decision.ruleID,
            detail: detailParts.isEmpty ? nil : detailParts.joined(separator: ", "),
            failureOrUncertainty: uncertainty
        )
    }

    private func recordDependencySuggestion(
        host: String,
        snapshot: PolicySnapshot,
        sessionID: UUID,
        app: String?,
        now: Date
    ) throws {
        let existing = try store.allDependencySuggestions().first {
            $0.host == host && $0.profileID == snapshot.profileID
        }
        if let existing = existing, existing.status != .pending {
            // The user already decided about this domain. Do not ask again.
            return
        }
        let suggestion = DependencyDiscovery.makeSuggestion(
            host: host,
            profileID: snapshot.profileID,
            sessionID: sessionID,
            allowedRules: snapshot.websiteRules,
            sourceApplication: app,
            now: now,
            existing: existing
        )
        try store.saveDependencySuggestion(suggestion)
    }

    // MARK: Application decisions

    public func decideApplication(
        bundleIdentifier: String?,
        displayName: String? = nil,
        mechanism: String = "core-policy"
    ) throws -> DomainDecision {
        guard var record = try loadActiveRecord() else {
            return DomainDecision(
                allowed: true,
                host: (bundleIdentifier ?? "").lowercased(),
                ruleDescription: "no session",
                reason: "No strict session is active; FOCUS LOCK is not filtering.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        let info = SessionClock.remaining(for: record, clock: clock)
        if info.remaining <= 0 {
            try completeExpired(&record)
            return DomainDecision(
                allowed: true,
                host: (bundleIdentifier ?? "").lowercased(),
                ruleDescription: "session ended",
                reason: "The strict session reached its deadline; restrictions are released.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        let snapshot = record.policy
        let decision = PolicyEngine.decideApplication(
            bundleIdentifier: bundleIdentifier,
            rules: snapshot.applicationRules,
            enforceAllowlist: snapshot.enforceApplicationAllowlist,
            mechanism: mechanism
        )
        guard snapshot.loggingEnabled else { return decision }
        let destination = (bundleIdentifier ?? "").isEmpty ? "(unknown application)" : (bundleIdentifier ?? "")
        let uncertainty: String? = (bundleIdentifier ?? "").isEmpty && snapshot.enforceApplicationAllowlist
            ? "The application could not be identified. The launch was blocked by default deny."
            : nil
        _ = log(
            .application,
            destination: destination,
            result: decision.allowed ? .allowed : .blocked,
            mechanism: mechanism,
            reason: decision.reason,
            profileID: snapshot.profileID,
            profileName: snapshot.profileName,
            sessionID: record.id,
            ruleID: decision.ruleID,
            detail: displayName,
            failureOrUncertainty: uncertainty
        )
        return decision
    }

    // MARK: Blocked page and temporary exceptions

    /// Everything needed to show the blocked page for a host during an active
    /// strict session.
    public func blockedPageInfo(forHost host: String) throws -> BlockedPageInfo? {
        guard let snapshot = try activeSession() else { return nil }
        let decision = PolicyEngine.decide(host: host, rules: snapshot.record.policy.websiteRules, now: now())
        guard !decision.allowed else { return nil }
        let domain = decision.host.isEmpty ? DomainRules.normalizeForMatching(host) : decision.host
        let canException = snapshot.record.policy.allowTemporaryExceptions
        let message = canException
            ? "“\(domain)” is blocked by your \(snapshot.record.profileName) profile. This profile allows temporary exceptions. If you need this site for study, you can grant a temporary exception for the rest of this session; it is logged."
            : "“\(domain)” is blocked by your \(snapshot.record.profileName) profile. This profile does not allow temporary exceptions. Write down what you wanted to look up instead; the idea is saved for after the session."
        return BlockedPageInfo(
            domain: domain,
            profileName: snapshot.record.profileName,
            ruleDescription: decision.ruleDescription,
            remainingSeconds: snapshot.remaining.remaining,
            temporaryExceptionAllowed: canException,
            sessionID: snapshot.record.id,
            message: message
        )
    }

    /// Grants a temporary exception for an exact host during the active strict
    /// session. Only possible when the session's frozen profile snapshot
    /// allows temporary exceptions. The exception never outlives the session.
    @discardableResult
    public func grantTemporaryException(host: String, until: Date? = nil) throws -> TemporaryException {
        guard var record = try loadActiveRecord() else { throw FocusLockError.noActiveSession }
        let info = SessionClock.remaining(for: record, clock: clock)
        guard info.remaining > 0 else { throw FocusLockError.noActiveSession }
        guard record.policy.allowTemporaryExceptions else {
            throw FocusLockError.temporaryExceptionsNotAllowed
        }
        let normalized = DomainRules.normalizeForMatching(host)
        guard let canonical = DomainRules.canonicalHostname(normalized), !canonical.contains("*") else {
            throw FocusLockError.invalidTemporaryException("Enter one exact host name without a wildcard, for example example.com.")
        }
        let wallNow = now()
        let deadline = SessionClock.estimatedDeadline(for: record, clock: clock)
        let requested = until ?? deadline
        guard requested > wallNow else {
            throw FocusLockError.invalidTemporaryException("The exception must end after it starts.")
        }
        let expiresAt = min(requested, deadline)
        if let index = record.temporaryExceptions.firstIndex(where: { $0.host == canonical }) {
            record.temporaryExceptions[index].expiresAt = max(record.temporaryExceptions[index].expiresAt, expiresAt)
        } else {
            record.temporaryExceptions.append(TemporaryException(host: canonical, grantedAt: wallNow, expiresAt: expiresAt))
        }
        try store.saveActiveSession(record)
        _ = log(
            .network,
            destination: canonical,
            result: .allowed,
            mechanism: "temporary-exception",
            reason: "Temporary exception granted by the user until \(ISO8601DateFormatter().string(from: expiresAt)) or the session deadline, whichever is earlier.",
            profileID: record.profileID,
            profileName: record.profileName,
            sessionID: record.id
        )
        return record.temporaryExceptions.first(where: { $0.host == canonical })!
    }

    // MARK: Dependency suggestions

    public func dependencySuggestions(status: DependencyStatus? = nil) throws -> [DependencySuggestion] {
        let all = try store.allDependencySuggestions()
        guard let status = status else { return all }
        return all.filter { $0.status == status }
    }

    /// Approves a dependency and adds an exact allow rule to the profile.
    /// Rejected during an active strict session because the profile is frozen.
    @discardableResult
    public func approveDependency(id: UUID) throws -> DependencySuggestion {
        try guardNoActiveStrictSession()
        guard var suggestion = try store.dependencySuggestion(id: id) else {
            throw FocusLockError.dependencyNotFound
        }
        guard suggestion.status == .pending else {
            throw FocusLockError.dependencyAlreadyDecided
        }
        guard var profile = try store.profile(id: suggestion.profileID) else {
            throw FocusLockError.profileNotFound
        }
        let rule = try DomainRule(
            rawPattern: suggestion.host,
            action: .allow,
            priority: 100,
            note: "Dependency approved after session \(suggestion.sessionID?.uuidString ?? "unknown")"
        )
        if !profile.websiteRules.contains(where: { $0.pattern == rule.pattern && $0.kind == rule.kind && $0.action == .allow && $0.temporaryUntil == nil }) {
            profile.websiteRules.append(rule)
            profile.updatedAt = now()
            try store.saveProfile(profile)
        }
        suggestion.status = .approved
        suggestion.decidedAt = now()
        try store.saveDependencySuggestion(suggestion)
        _ = log(
            .network,
            destination: suggestion.host,
            result: .info,
            mechanism: "dependency-discovery",
            reason: "Dependency approved by the user and added as an exact allow rule to profile “\(profile.name)”.",
            profileID: profile.id,
            profileName: profile.name,
            sessionID: suggestion.sessionID
        )
        return suggestion
    }

    /// Rejects a dependency. Allowed at any time because it never weakens
    /// enforcement.
    @discardableResult
    public func rejectDependency(id: UUID) throws -> DependencySuggestion {
        guard var suggestion = try store.dependencySuggestion(id: id) else {
            throw FocusLockError.dependencyNotFound
        }
        guard suggestion.status == .pending else {
            throw FocusLockError.dependencyAlreadyDecided
        }
        suggestion.status = .rejected
        suggestion.decidedAt = now()
        try store.saveDependencySuggestion(suggestion)
        return suggestion
    }

    public func deleteDependencySuggestion(id: UUID) throws {
        try store.deleteDependencySuggestion(id: id)
    }

    // MARK: Curiosity capture

    /// Captures an idea without leaving the session. Capturing never changes
    /// policy or session state.
    @discardableResult
    public func captureCuriosity(
        text: String,
        tags: [String] = [],
        priority: CuriosityPriority = .normal
    ) throws -> CuriosityItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FocusLockError.curiosityTextEmpty }
        let active = try activeSession()
        let cleanTags = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let item = CuriosityItem(
            text: trimmed,
            createdAt: now(),
            profileID: active?.record.profileID,
            profileName: active?.record.profileName,
            sessionID: active?.record.id,
            tags: cleanTags,
            priority: priority
        )
        try store.saveCuriosity(item)
        _ = log(
            .curiosity,
            destination: "curiosity-inbox",
            result: .info,
            mechanism: "curiosity-capture",
            reason: "Idea captured during \(active == nil ? "no session" : "session") and stored locally.",
            profileID: item.profileID,
            profileName: item.profileName,
            sessionID: item.sessionID
        )
        return item
    }

    public func curiosity(filter: CuriosityFilter = CuriosityFilter()) throws -> [CuriosityItem] {
        return try store.allCuriosity().filter { filter.matches($0) }
    }

    @discardableResult
    public func setCuriosityReviewed(id: UUID, reviewed: Bool) throws -> CuriosityItem {
        guard var item = try store.curiosityItem(id: id) else {
            throw FocusLockError.dependencyNotFound
        }
        item.reviewed = reviewed
        try store.saveCuriosity(item)
        return item
    }

    public func deleteCuriosity(id: UUID) throws {
        try store.deleteCuriosity(id: id)
    }

    // MARK: Logs

    public func logs(filter: LogFilter = LogFilter(), limit: Int = 1000) throws -> [LogEntry] {
        return try store.logs(filter: filter, limit: limit)
    }

    public func exportLogs(format: ExportFormat, filter: LogFilter = LogFilter()) throws -> Data {
        // Query all matching entries (newest first), then present oldest first.
        let entries = try store.logs(filter: filter, limit: 1_000_000).reversed()
        switch format {
        case .csv:
            return Data(LogExporter.csv(entries: Array(entries)).utf8)
        case .json:
            return try LogExporter.json(entries: Array(entries))
        }
    }

    public func deleteLogs(before date: Date) throws {
        try guardNoActiveStrictSession()
        try store.deleteLogs(before: date)
    }

    public func deleteAllLogs() throws {
        try guardNoActiveStrictSession()
        try store.deleteAllLogs()
    }

    // MARK: Profile export / import

    public func exportProfiles() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(try store.allProfiles())
    }

    /// Imports profiles from JSON exported by `exportProfiles`. Profiles with
    /// the same id are replaced. Rejected during an active strict session.
    @discardableResult
    public func importProfiles(from data: Data) throws -> Int {
        try guardNoActiveStrictSession()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let profiles: [Profile]
        do {
            profiles = try decoder.decode([Profile].self, from: data)
        } catch {
            throw FocusLockError.importFailed("The file is not a FOCUS LOCK profile export: \(error.localizedDescription)")
        }
        for profile in profiles {
            guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FocusLockError.importFailed("A profile has an empty name.")
            }
        }
        try store.database.transaction {
            for profile in profiles {
                try store.saveProfile(profile)
            }
        }
        return profiles.count
    }

    // MARK: Enforcement health

    /// Persists the latest real check results, written by the platform layer.
    public func saveHealthComponents(_ components: [ComponentHealth]) throws {
        let data = try JSONCodec.encode(components)
        try store.setSetting(key: "enforcement_health", value: data.base64EncodedString())
    }

    public func loadHealthComponents() throws -> [ComponentHealth] {
        guard let encoded = try store.setting(key: "enforcement_health"),
              let data = Data(base64Encoded: encoded) else {
            return []
        }
        return (try? JSONCodec.decode([ComponentHealth].self, from: data)) ?? []
    }

    /// Builds enforcement health from the latest checks. When no checks have
    /// been recorded, every component is unavailable and the overall state is
    /// "service unavailable"; this is deliberate and never reports success.
    public func enforcementHealth() throws -> EnforcementHealth {
        let active = try? activeSession()
        let requirements: EnforcementHealth.Requirements
        if let active = active {
            requirements = EnforcementHealth.Requirements(
                sessionActive: true,
                networkFilteringRequired: true,
                applicationControlRequired: active.record.policy.enforceApplicationAllowlist,
                dnsProxyExpected: true
            )
        } else {
            requirements = EnforcementHealth.Requirements(
                sessionActive: false,
                networkFilteringRequired: true,
                applicationControlRequired: false,
                dnsProxyExpected: true
            )
        }
        var components = try loadHealthComponents()
        let present = Set(components.map { $0.component })
        for component in EnforcementComponent.allCases where !present.contains(component) {
            let detail: String
            switch component {
            case .accountSetup:
                detail = "No Maximum Lock account check has been recorded."
            default:
                detail = "No check has been recorded yet."
            }
            let status: ComponentStatus = component == .accountSetup ? .notApplicable : .unavailable
            components.append(ComponentHealth(component: component, status: status, detail: detail, checkedAt: now()))
        }
        return HealthEvaluator.evaluate(components: components, requirements: requirements)
    }

    // MARK: Study environment

    /// Computes what the study-environment launcher may open. Uses the active
    /// session snapshot when a session is running, otherwise the profile.
    /// Items that are not allowed, or local files that do not exist, are
    /// listed in `skippedItems` and never opened.
    public func studyEnvironmentPlan(profileID: UUID? = nil) throws -> StudyEnvironmentPlan {
        let active = try activeSession()
        let environment: StudyEnvironment?
        let enforceApps: Bool
        let appRules: [ApplicationRule]
        let websiteRules: [DomainRule]
        let profileName: String

        if let active = active {
            let policy = active.record.policy
            environment = policy.studyEnvironment
            enforceApps = policy.enforceApplicationAllowlist
            appRules = policy.applicationRules
            websiteRules = policy.websiteRules
            profileName = policy.profileName
            if let requested = profileID, requested != policy.profileID {
                throw FocusLockError.studyEnvironmentUnavailable
            }
        } else {
            let profile: Profile?
            if let requested = profileID {
                profile = try store.profile(id: requested)
            } else {
                profile = try store.allProfiles().first
            }
            guard let resolved = profile else { throw FocusLockError.studyEnvironmentUnavailable }
            let groups = try store.allDomainGroups()
            let snapshot = PolicySnapshot(profile: resolved, groups: groups, now: now())
            environment = snapshot.studyEnvironment
            enforceApps = snapshot.enforceApplicationAllowlist
            appRules = snapshot.applicationRules
            websiteRules = snapshot.websiteRules
            profileName = snapshot.profileName
        }

        guard let env = environment else { throw FocusLockError.studyEnvironmentUnavailable }

        var plan = StudyEnvironmentPlan(
            name: env.name,
            applicationsToOpen: [],
            filesToOpen: [],
            urlsToOpen: [],
            skippedItems: []
        )
        let fileManager = FileManager.default
        for bundleID in env.applicationBundleIdentifiers {
            let decision = PolicyEngine.decideApplication(
                bundleIdentifier: bundleID,
                rules: appRules,
                enforceAllowlist: enforceApps
            )
            if decision.allowed {
                plan.applicationsToOpen.append(bundleID)
            } else {
                plan.skippedItems.append("Application \(bundleID) is not allowed by profile “\(profileName)”.")
            }
        }
        for path in env.localFilePaths {
            if fileManager.fileExists(atPath: path) {
                plan.filesToOpen.append(path)
            } else {
                plan.skippedItems.append("Local file not found: \(path)")
            }
        }
        for url in env.lectureURLs {
            let host = url.host ?? ""
            let decision = PolicyEngine.decide(host: host, rules: websiteRules, now: now())
            if decision.allowed {
                plan.urlsToOpen.append(url)
            } else {
                plan.skippedItems.append("Lecture URL \(url.absoluteString) is blocked by profile “\(profileName)” (\(decision.ruleDescription)).")
            }
        }
        return plan
    }
}
