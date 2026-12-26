import Foundation
import FocusLockCore

// macOS-only platform glue: fixed shared paths, the XPC interface and the
// status payload. The cross-platform parts (ActivePolicyFile,
// ExtensionPolicyEvaluator, ExtensionDecisionRecord, heartbeat and local log
// helpers) live in FocusLockCore/ExtensionSupport.swift and are tested on
// Linux.

// MARK: - Constants

/// Mach service name of the root enforcement daemon.
public let focusLockDaemonServiceName = "com.focuslock.daemon"

/// Bundle identifier of the unprivileged app.
public let focusLockAppBundleIdentifier = "com.focuslock.app"

/// Shared state directory. Owned by root: the daemon writes, the network
/// extensions read the active policy file, write heartbeats and append
/// decision records.
public let focusLockSharedDirectory = URL(fileURLWithPath: "/Library/Application Support/FocusLock", isDirectory: true)

/// Heartbeat file URL for one extension mechanism in the shared directory.
public func focusLockHeartbeatURL(for mechanism: String) -> URL {
    return focusLockHeartbeatURL(in: focusLockSharedDirectory, for: mechanism)
}

// MARK: - Local block page

/// Loopback port of the daemon's local block page. The server binds to
/// 127.0.0.1 only and serves a read-only page.
public let focusLockBlockPagePort: UInt16 = 47800

/// Loopback host of the local block page.
public let focusLockBlockPageHost = "127.0.0.1"

/// URL of the local block page for one host on this Mac.
public func focusLockBlockPageURL(forHost host: String) -> URL? {
    var components = URLComponents()
    components.scheme = "http"
    components.host = focusLockBlockPageHost
    components.port = Int(focusLockBlockPagePort)
    components.path = "/blocked"
    components.queryItems = [URLQueryItem(name: "host", value: host)]
    return components.url
}

// MARK: - Status payload

public struct DaemonStatusPayload: Codable, Equatable, Sendable {
    public var sessionActive: Bool
    public var sessionID: UUID?
    public var profileID: UUID?
    public var profileName: String?
    public var strictness: Strictness?
    public var remainingSeconds: Double
    public var remainingSource: String?
    public var deadline: Date?
    public var scheduled: Bool
    public var healthOverall: OverallEnforcement
    public var healthDisplay: String
    public var components: [ComponentHealth]
    public var activeProtections: [String]
    public var missingProtections: [String]
    public var pendingDependencies: Int
    public var curiosityCount: Int
    public var blockedAttempts: Int
    public var sessionStateCorrupt: Bool
    /// Start of the active strict session, used for break reminders.
    public var sessionStartedAt: Date?
    /// Break policy of the frozen session snapshot. A break never unlocks.
    public var breakPolicy: BreakPolicy?
    /// Whether the app may show break reminders as local macOS
    /// notifications for this session (frozen profile preference).
    public var breakNotificationsEnabled: Bool?
    /// Whether the frozen session snapshot allows temporary exceptions.
    public var allowTemporaryExceptions: Bool?
    /// Temporary exceptions granted during the active session (exact hosts).
    public var temporaryExceptions: [TemporaryException]
    public var generatedAt: Date

    public init(
        sessionActive: Bool,
        sessionID: UUID? = nil,
        profileID: UUID? = nil,
        profileName: String? = nil,
        strictness: Strictness? = nil,
        remainingSeconds: Double = 0,
        remainingSource: String? = nil,
        deadline: Date? = nil,
        scheduled: Bool = false,
        healthOverall: OverallEnforcement,
        healthDisplay: String,
        components: [ComponentHealth],
        activeProtections: [String],
        missingProtections: [String],
        pendingDependencies: Int,
        curiosityCount: Int,
        blockedAttempts: Int,
        sessionStateCorrupt: Bool,
        sessionStartedAt: Date? = nil,
        breakPolicy: BreakPolicy? = nil,
        breakNotificationsEnabled: Bool? = nil,
        allowTemporaryExceptions: Bool? = nil,
        temporaryExceptions: [TemporaryException] = [],
        generatedAt: Date = Date()
    ) {
        self.sessionActive = sessionActive
        self.sessionID = sessionID
        self.profileID = profileID
        self.profileName = profileName
        self.strictness = strictness
        self.remainingSeconds = remainingSeconds
        self.remainingSource = remainingSource
        self.deadline = deadline
        self.scheduled = scheduled
        self.healthOverall = healthOverall
        self.healthDisplay = healthDisplay
        self.components = components
        self.activeProtections = activeProtections
        self.missingProtections = missingProtections
        self.pendingDependencies = pendingDependencies
        self.curiosityCount = curiosityCount
        self.blockedAttempts = blockedAttempts
        self.sessionStateCorrupt = sessionStateCorrupt
        self.sessionStartedAt = sessionStartedAt
        self.breakPolicy = breakPolicy
        self.breakNotificationsEnabled = breakNotificationsEnabled
        self.allowTemporaryExceptions = allowTemporaryExceptions
        self.temporaryExceptions = temporaryExceptions
        self.generatedAt = generatedAt
    }
}

// MARK: - XPC protocol

/// The only interface between the unprivileged app and the root daemon.
/// Notice what is missing on purpose: there is no stop, pause, shorten,
/// profile switch or policy edit method. Those actions are refused by design
/// while a strict session is active, and the daemon owns the database file so
/// the app cannot bypass the interface.
@objc(FocusLockDaemonProtocol)
public protocol FocusLockDaemonProtocol {
    /// JSON-encoded `DaemonStatusPayload`.
    func fetchStatus(_ reply: @escaping (Data?, String?) -> Void)
    /// JSON-encoded `[Profile]`.
    func fetchProfiles(_ reply: @escaping (Data?, String?) -> Void)
    /// JSON-encoded `[LogEntry]`.
    func fetchRecentLogs(_ limit: Int, reply: @escaping (Data?, String?) -> Void)
    /// Starts a manual strict session. `error` is nil on success.
    func startSession(profileID: String, durationSeconds: Double, reply: @escaping (String?) -> Void)
    /// Captures a curiosity item without leaving the session.
    func captureCuriosity(text: String, tags: [String], priority: String, reply: @escaping (String?) -> Void)
    /// Ends an active session only after macOS verifies administrator
    /// credentials. `error` is nil on success.
    func emergencyRecovery(reason: String, reply: @escaping (String?) -> Void)
    /// Forces the daemon to refresh session state, rewrite the policy file
    /// and re-run its enforcement health checks.
    func refresh(reply: @escaping (String?) -> Void)

    // MARK: Temporary exceptions

    /// Grants a temporary exception for one exact host for the rest of the
    /// active strict session. Only possible when the frozen profile allows
    /// temporary exceptions; always logged; never outlives the session.
    /// Replies with the JSON-encoded `TemporaryException` or an error.
    func grantTemporaryException(host: String, reply: @escaping (Data?, String?) -> Void)

    // MARK: Editing (refused by the daemon during an active strict session)

    /// Creates or replaces a profile from a JSON-encoded `Profile`. Replies
    /// with the saved profile (JSON) or an error.
    func saveProfile(_ profileData: Data, reply: @escaping (Data?, String?) -> Void)
    func deleteProfile(id: String, reply: @escaping (String?) -> Void)
    /// JSON-encoded `[ScheduleRule]`.
    func fetchSchedule(_ reply: @escaping (Data?, String?) -> Void)
    /// Saves one schedule rule (JSON-encoded `ScheduleRule`).
    func saveScheduleRule(_ ruleData: Data, reply: @escaping (String?) -> Void)
    func deleteScheduleRule(id: String, reply: @escaping (String?) -> Void)
    /// JSON-encoded `[Holiday]`.
    func fetchHolidays(_ reply: @escaping (Data?, String?) -> Void)
    /// Saves one holiday (JSON-encoded `Holiday`).
    func saveHoliday(_ holidayData: Data, reply: @escaping (String?) -> Void)
    func deleteHoliday(id: String, reply: @escaping (String?) -> Void)
    /// JSON-encoded `[ScheduleOverride]`.
    func fetchScheduleOverrides(_ reply: @escaping (Data?, String?) -> Void)
    /// Saves one one-off override (JSON-encoded `ScheduleOverride`).
    func saveScheduleOverride(_ overrideData: Data, reply: @escaping (String?) -> Void)
    func deleteScheduleOverride(id: String, reply: @escaping (String?) -> Void)

    // MARK: Dependency suggestions

    /// JSON-encoded `[DependencySuggestion]`, filtered by `status` when not
    /// empty (pending, approved or rejected).
    func fetchDependencySuggestions(_ status: String, reply: @escaping (Data?, String?) -> Void)
    /// Approves a suggestion: adds an exact allow rule to its profile.
    /// Refused by the daemon during an active strict session.
    func approveDependency(id: String, reply: @escaping (String?) -> Void)
    /// Rejects a suggestion. Allowed at any time; never weakens enforcement.
    func rejectDependency(id: String, reply: @escaping (String?) -> Void)

    // MARK: Curiosity inbox

    /// JSON-encoded `[CuriosityItem]`, filtered by `search` when not empty.
    func fetchCuriosity(_ search: String, reply: @escaping (Data?, String?) -> Void)
    func setCuriosityReviewed(id: String, reviewed: Bool, reply: @escaping (String?) -> Void)
    func deleteCuriosity(id: String, reply: @escaping (String?) -> Void)

    // MARK: Study environment

    /// JSON-encoded `StudyEnvironmentPlan` for the active session or for the
    /// given profile id (empty string means the first profile). Read-only:
    /// the app opens only the items in the returned plan.
    func fetchStudyPlan(profileID: String, reply: @escaping (Data?, String?) -> Void)

    // MARK: Blocked-page information

    /// JSON-encoded `BlockedPageInfo` for a host during an active strict
    /// session when the host is blocked. Replies with nil data (and no error)
    /// when the host is allowed or no strict session is active. Read-only.
    func blockedPageInfo(host: String, reply: @escaping (Data?, String?) -> Void)

    // MARK: Local export

    /// CSV or JSON export ("csv" or "json") of all local log entries.
    /// Read-only; the app asks for a save location and writes the file.
    func exportLogs(format: String, reply: @escaping (Data?, String?) -> Void)
    /// CSV or JSON export ("csv" or "json") of the curiosity inbox.
    func exportCuriosity(format: String, reply: @escaping (Data?, String?) -> Void)

    // MARK: Verified manual update

    /// Installs an update of the app bundle that the user chose from a local
    /// file. The daemon verifies the candidate itself (strict code signature,
    /// identifier com.focuslock.app, same Team ID as the daemon, embedded
    /// system extensions, strictly newer version), refuses while a strict
    /// session is active or the session state is damaged, replaces
    /// /Applications/FOCUS LOCK.app and keeps the old bundle on failure.
    /// `error` is nil on success. No network access is used.
    func installUpdate(bundlePath: String, reply: @escaping (String?) -> Void)
}
