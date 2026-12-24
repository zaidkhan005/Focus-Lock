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
}
