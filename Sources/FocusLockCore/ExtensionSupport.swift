import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Files shared between the daemon and the network extensions
//
// This file is cross-platform so the logic can be tested on Linux. The macOS
// platform targets add the fixed shared directory under
// /Library/Application Support/FocusLock and the XPC protocol.

/// Identifiers written into decision records and heartbeats.
public enum ExtensionMechanism {
    public static let filter = "content-filter"
    public static let dnsProxy = "dns-proxy"
}

/// The extensions rewrite a heartbeat file every few seconds while they run.
/// The daemon treats a fresh heartbeat from a live process as proof that the
/// extension is active. Health never depends on the app's own report.
public let focusLockHeartbeatInterval: TimeInterval = 2.0
public let focusLockHeartbeatMaxAge: TimeInterval = 8.0

public let focusLockPolicyFileName = "active-policy.json"
public let focusLockDecisionLogFileName = "decision-log.jsonl"
public let focusLockDatabaseFileName = "focuslock.sqlite"

public func focusLockHeartbeatFileName(for mechanism: String) -> String {
    return "extension-heartbeat-\(mechanism).json"
}

public func focusLockHeartbeatURL(in directory: URL, for mechanism: String) -> URL {
    return directory.appendingPathComponent(focusLockHeartbeatFileName(for: mechanism))
}

/// Written by an extension every `focusLockHeartbeatInterval` seconds.
public struct ExtensionHeartbeat: Codable, Equatable, Sendable {
    public var mechanism: String
    public var pid: Int32
    public var timestamp: Date
    public var version: String

    public init(mechanism: String, pid: Int32 = getpid(), timestamp: Date = Date(), version: String = "0.1.0") {
        self.mechanism = mechanism
        self.pid = pid
        self.timestamp = timestamp
        self.version = version
    }
}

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

    /// Builds the policy file from an active session record.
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
/// this file into the SQLite log. The sandbox that holds the filter forbids
/// sending network content anywhere else; this file stays local.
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

// MARK: - Local file helpers

/// Small local file helpers shared by the daemon and the extensions.
///
/// Decision records are appended with a fresh `O_APPEND` open each time, so
/// the daemon can rotate the file by renaming it without losing lines that
/// arrive during rotation (they go into the new file). No network or IPC is
/// involved; everything stays in the root-owned shared directory.
public enum LocalFileLog {

    @discardableResult
    public static func appendLine(_ data: Data, to url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, mode_t(0o644))
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var payload = data
        payload.append(0x0A)
        var ok = true
        payload.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let count = write(fd, base.advanced(by: written), payload.count - written)
                if count <= 0 {
                    ok = false
                    break
                }
                written += count
            }
        }
        return ok
    }

    /// Writes a file atomically with mode 0644 so the other FOCUS LOCK
    /// processes can read it. A temporary file is written in the same
    /// directory and then renamed over the destination. POSIX `rename`
    /// replaces an existing file atomically and also works when the
    /// destination does not exist yet (FileManager.replaceItemAt fails in
    /// that case, which would break the first policy or heartbeat write).
    @discardableResult
    public static func writeAtomic(_ data: Data, to url: URL) -> Bool {
        let directory = url.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).\(UInt32.random(in: 0..<UInt32.max)).tmp")
        do {
            try data.write(to: tempURL, options: .atomic)
            guard rename(tempURL.path, url.path) == 0 else {
                try? FileManager.default.removeItem(at: tempURL)
                return false
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
    }
}

/// Periodically rewrites a heartbeat file for one extension.
public final class HeartbeatWriter {
    private let mechanism: String
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.focuslock.heartbeat")
    private var timer: DispatchSourceTimer?

    public init(mechanism: String, fileURL: URL) {
        self.mechanism = mechanism
        self.fileURL = fileURL
    }

    deinit {
        stop()
    }

    public func start() {
        stop()
        writeHeartbeat()
        let newTimer = DispatchSource.makeTimerSource(queue: queue)
        newTimer.schedule(deadline: .now() + focusLockHeartbeatInterval, repeating: focusLockHeartbeatInterval)
        newTimer.setEventHandler { [weak self] in
            self?.writeHeartbeat()
        }
        newTimer.resume()
        timer = newTimer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    /// Writes one heartbeat now. Exposed for tests and for the initial beat.
    /// A fresh encoder is used per write so callers on different threads can
    /// never share one JSONEncoder.
    public func writeHeartbeat() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let heartbeat = ExtensionHeartbeat(mechanism: mechanism)
        guard let data = try? encoder.encode(heartbeat) else { return }
        _ = LocalFileLog.writeAtomic(data, to: fileURL)
    }
}
