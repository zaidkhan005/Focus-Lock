import Foundation
import FocusLockCore

// MARK: - Constants

/// Mach service name of the root enforcement daemon.
public let focusLockDaemonServiceName = "com.focuslock.daemon"

/// Bundle identifier of the unprivileged app.
public let focusLockAppBundleIdentifier = "com.focuslock.app"

/// Shared state directory. Owned by root: the daemon writes, the network
/// extensions read the active policy file and append decision records.
public let focusLockSharedDirectory = URL(fileURLWithPath: "/Library/Application Support/FocusLock", isDirectory: true)

public let focusLockPolicyFileName = "active-policy.json"
public let focusLockDecisionLogFileName = "decision-log.jsonl"
public let focusLockDatabaseFileName = "focuslock.sqlite"

// MARK: - Files shared between the daemon and the network extensions

/// The frozen policy of the active strict session, written by the daemon.
/// When `active` is false, no strict session is running and traffic passes.
/// When the file is missing or unreadable, the extensions fail closed.
public struct ActivePolicyFile: Codable, Equatable, Sendable {
    public var active: Bool
    public var sessionID: UUID?
    public var profileID: UUID?
    public var profileName: String?
    public var strictness: Strictness?
    public var websiteRules: [DomainRule]
    public var applicationRules: [ApplicationRule]
    public var enforceApplicationAllowlist: Bool
    public var allowTemporaryExceptions: Bool
    public var temporaryExceptions: [TemporaryException]
    public var deadlineWall: Date?
    public var generatedAt: Date

    public init(
        active: Bool,
        sessionID: UUID? = nil,
        profileID: UUID? = nil,
        profileName: String? = nil,
        strictness: Strictness? = nil,
        websiteRules: [DomainRule] = [],
        applicationRules: [ApplicationRule] = [],
        enforceApplicationAllowlist: Bool = false,
        allowTemporaryExceptions: Bool = false,
        temporaryExceptions: [TemporaryException] = [],
        deadlineWall: Date? = nil,
        generatedAt: Date = Date()
    ) {
        self.active = active
        self.sessionID = sessionID
        self.profileID = profileID
        self.profileName = profileName
        self.strictness = strictness
        self.websiteRules = websiteRules
        self.applicationRules = applicationRules
        self.enforceApplicationAllowlist = enforceApplicationAllowlist
        self.allowTemporaryExceptions = allowTemporaryExceptions
        self.temporaryExceptions = temporaryExceptions
        self.deadlineWall = deadlineWall
        self.generatedAt = generatedAt
    }

    public static func inactive() -> ActivePolicyFile {
        return ActivePolicyFile(active: false)
    }

    /// Builds the file from an active session record.
    public static func from(record: SessionRecord) -> ActivePolicyFile {
        let policy = record.policy
        return ActivePolicyFile(
            active: true,
            sessionID: record.id,
            profileID: record.profileID,
            profileName: record.profileName,
            strictness: record.strictness,
            websiteRules: policy.websiteRules,
            applicationRules: policy.applicationRules,
            enforceApplicationAllowlist: policy.enforceApplicationAllowlist,
            allowTemporaryExceptions: policy.allowTemporaryExceptions,
            temporaryExceptions: record.temporaryExceptions,
            deadlineWall: record.deadlineWall,
            generatedAt: Date()
        )
    }
}

/// A decision or failure written by a network extension. The daemon drains
/// this file into the SQLite log. The filter sandbox forbids sending network
/// content anywhere else; this file stays local.
public struct ExtensionDecisionRecord: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var mechanism: String
    public var category: LogCategory
    public var destination: String
    public var result: LogResult
    public var hostKnown: Bool
    public var profileID: UUID?
    public var profileName: String?
    public var sessionID: UUID?
    public var ruleID: UUID?
    public var reason: String
    public var detail: String?
    public var failureOrUncertainty: String?

    public init(
        timestamp: Date = Date(),
        mechanism: String,
        category: LogCategory = .network,
        destination: String,
        result: LogResult,
        hostKnown: Bool = true,
        profileID: UUID? = nil,
        profileName: String? = nil,
        sessionID: UUID? = nil,
        ruleID: UUID? = nil,
        reason: String,
        detail: String? = nil,
        failureOrUncertainty: String? = nil
    ) {
        self.timestamp = timestamp
        self.mechanism = mechanism
        self.category = category
        self.destination = destination
        self.result = result
        self.hostKnown = hostKnown
        self.profileID = profileID
        self.profileName = profileName
        self.sessionID = sessionID
        self.ruleID = ruleID
        self.reason = reason
        self.detail = detail
        self.failureOrUncertainty = failureOrUncertainty
    }

    public func asLogEntry() -> LogEntry {
        return LogEntry(
            timestamp: timestamp,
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
    }
}

// MARK: - Network decision helper for extensions

public enum ExtensionPolicyEvaluator {

    /// Evaluates a host and an optional source application against the active
    /// policy file. Mirrors FocusLockService.decideNetwork:
    /// temporary exceptions (exact host), application allowlist, then the
    /// domain rules with default deny.
    public static func evaluate(
        host: String?,
        sourceApplication: String?,
        policy: ActivePolicyFile,
        now: Date,
        mechanism: String
    ) -> DomainDecision {
        let normalized = DomainRules.normalizeForMatching(host ?? "")

        if !normalized.isEmpty, policy.allowTemporaryExceptions {
            let deadline = policy.deadlineWall ?? Date.distantFuture
            if policy.temporaryExceptions.contains(where: { $0.host == normalized && now < $0.expiresAt && now < deadline }) {
                return DomainDecision(
                    allowed: true,
                    host: normalized,
                    ruleDescription: "temporary exception",
                    reason: "Allowed by a temporary exception granted during this session.",
                    defaultDeny: false,
                    mechanism: "temporary-exception"
                )
            }
        }

        if policy.enforceApplicationAllowlist, let app = sourceApplication, !app.isEmpty {
            let appDecision = PolicyEngine.decideApplication(
                bundleIdentifier: app,
                rules: policy.applicationRules,
                enforceAllowlist: true,
                mechanism: mechanism
            )
            if !appDecision.allowed {
                return DomainDecision(
                    allowed: false,
                    host: normalized,
                    ruleID: appDecision.ruleID,
                    ruleDescription: appDecision.ruleDescription,
                    reason: "Blocked because the application \(app) is not allowed: \(appDecision.reason)",
                    defaultDeny: appDecision.defaultDeny,
                    mechanism: mechanism
                )
            }
        }

        return PolicyEngine.decide(host: host, rules: policy.websiteRules, now: now, mechanism: mechanism)
    }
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
    /// Forces the daemon to refresh and checkpoint the session state.
    func refresh(reply: @escaping (String?) -> Void)
}
