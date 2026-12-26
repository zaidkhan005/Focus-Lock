import Foundation

// MARK: - Strictness

/// How strongly a profile or session is enforced.
///
/// - `standardStrict`: hard lock for an ordinary, personally owned Mac. The
///   enforcement service and network filter run outside the user interface.
///   An administrator can still disable them (see THREAT_MODEL.md).
/// - `maximumLock`: the same hard lock plus the setup checks that require a
///   standard (non-administrator) daily account and a separate administrator
///   recovery account. FOCUS LOCK verifies this setup and reports it in the
///   enforcement-health panel. It never silently falls back to
///   `standardStrict`.
public enum Strictness: String, Codable, CaseIterable, Sendable {
    case standardStrict
    case maximumLock

    public var displayName: String {
        switch self {
        case .standardStrict: return "Standard Strict"
        case .maximumLock: return "Maximum Lock"
        }
    }
}

// MARK: - Break policy

/// Break configuration for a profile.
///
/// IMPORTANT: A break NEVER releases restrictions in a strict session. The
/// session deadline and all allowlists stay active for the whole session. A
/// break only pauses study-environment prompts and can show a reminder.
public struct BreakPolicy: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case none
        case reminderEvery
    }

    public var mode: Mode
    public var intervalMinutes: Int?
    public var lengthMinutes: Int?

    public init(mode: Mode = .none, intervalMinutes: Int? = nil, lengthMinutes: Int? = nil) {
        self.mode = mode
        self.intervalMinutes = intervalMinutes
        self.lengthMinutes = lengthMinutes
    }

    public static let none = BreakPolicy()
}

/// Pure break-reminder arithmetic. A reminder is only a prompt to rest; it
/// never releases the strict session, the deadline or any allowlist.
public enum BreakReminder {
    /// Returns the next reminder time for an active session, or nil when the
    /// policy has no reminder, the session has ended, or the next reminder
    /// would fall after the deadline.
    public static func nextReminder(startedAt: Date, deadline: Date, policy: BreakPolicy, now: Date) -> Date? {
        guard policy.mode == .reminderEvery,
              let intervalMinutes = policy.intervalMinutes,
              intervalMinutes > 0,
              deadline > startedAt,
              now < deadline else {
            return nil
        }
        let interval = TimeInterval(intervalMinutes) * 60
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        let step = (elapsed / interval).rounded(.down) + 1
        let candidate = startedAt.addingTimeInterval(step * interval)
        return candidate <= deadline ? candidate : nil
    }

    /// Returns all reminder times for an active session that fall after `now`
    /// and not after the deadline, oldest first, at most `limit` entries.
    /// Used by the app to schedule local notifications. Pure arithmetic; a
    /// reminder never unlocks or changes the session.
    public static func reminderTimes(
        startedAt: Date,
        deadline: Date,
        policy: BreakPolicy,
        now: Date,
        limit: Int = 48
    ) -> [Date] {
        guard limit > 0,
              policy.mode == .reminderEvery,
              let intervalMinutes = policy.intervalMinutes,
              intervalMinutes > 0,
              deadline > startedAt,
              now < deadline else {
            return []
        }
        let interval = TimeInterval(intervalMinutes) * 60
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        var step = (elapsed / interval).rounded(.down) + 1
        var result: [Date] = []
        while result.count < limit {
            let candidate = startedAt.addingTimeInterval(step * interval)
            if candidate > deadline { break }
            result.append(candidate)
            step += 1
        }
        return result
    }
}

// MARK: - Application rules

public enum ApplicationRuleAction: String, Codable, Sendable {
    case allow
    case deny
}

/// A rule that matches an application by its bundle identifier.
public struct ApplicationRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var bundleIdentifier: String
    public var displayName: String
    public var action: ApplicationRuleAction
    public var note: String?

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        displayName: String = "",
        action: ApplicationRuleAction,
        note: String? = nil
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = displayName.isEmpty ? bundleIdentifier : displayName
        self.action = action
        self.note = note
    }
}

// MARK: - Study environment

/// Applications and local materials that the optional study-environment
/// launcher opens when a session starts. The launcher only opens items in
/// this list and only if they are also allowed by the profile.
public struct StudyEnvironment: Codable, Equatable, Sendable {
    public var name: String
    /// Bundle identifiers of applications to open.
    public var applicationBundleIdentifiers: [String]
    /// File paths of local materials (PDFs, notes, offline lecture videos).
    public var localFilePaths: [String]
    /// URLs of allowed lecture pages. These need internet access to stream.
    public var lectureURLs: [URL]

    public init(
        name: String = "Study environment",
        applicationBundleIdentifiers: [String] = [],
        localFilePaths: [String] = [],
        lectureURLs: [URL] = []
    ) {
        self.name = name
        self.applicationBundleIdentifiers = applicationBundleIdentifiers
        self.localFilePaths = localFilePaths
        self.lectureURLs = lectureURLs
    }
}

// MARK: - Domain groups

/// A named group of website rules that can be shared by several profiles.
public struct DomainGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var rules: [DomainRule]
    public var note: String?

    public init(id: UUID = UUID(), name: String, rules: [DomainRule] = [], note: String? = nil) {
        self.id = id
        self.name = name
        self.rules = rules
        self.note = note
    }
}

// MARK: - Profile

/// An independent configuration: which websites are allowed, which
/// applications are allowed, how strict a session is, and how it behaves.
///
/// Website policy is deny-by-default: a host is allowed only when a matching
/// allow rule wins (see DomainRules.swift for the exact resolution order).
/// Application policy is deny-by-default when `enforceApplicationAllowlist` is
/// true.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var strictness: Strictness
    public var websiteRules: [DomainRule]
    public var domainGroupIDs: [UUID]
    public var enforceApplicationAllowlist: Bool
    public var applicationRules: [ApplicationRule]
    public var breakPolicy: BreakPolicy
    public var defaultSessionMinutes: Int?
    public var allowTemporaryExceptions: Bool
    public var notificationsEnabled: Bool
    public var loggingEnabled: Bool
    public var studyEnvironment: StudyEnvironment?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        strictness: Strictness = .standardStrict,
        websiteRules: [DomainRule] = [],
        domainGroupIDs: [UUID] = [],
        enforceApplicationAllowlist: Bool = false,
        applicationRules: [ApplicationRule] = [],
        breakPolicy: BreakPolicy = .none,
        defaultSessionMinutes: Int? = 45,
        allowTemporaryExceptions: Bool = false,
        notificationsEnabled: Bool = true,
        loggingEnabled: Bool = true,
        studyEnvironment: StudyEnvironment? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.strictness = strictness
        self.websiteRules = websiteRules
        self.domainGroupIDs = domainGroupIDs
        self.enforceApplicationAllowlist = enforceApplicationAllowlist
        self.applicationRules = applicationRules
        self.breakPolicy = breakPolicy
        self.defaultSessionMinutes = defaultSessionMinutes
        self.allowTemporaryExceptions = allowTemporaryExceptions
        self.notificationsEnabled = notificationsEnabled
        self.loggingEnabled = loggingEnabled
        self.studyEnvironment = studyEnvironment
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Policy snapshot

/// A frozen copy of the policy that applies during a strict session.
///
/// Profile edits are rejected while a strict session is active, and the
/// session uses this snapshot, so an edit (or a profile deletion) can never
/// change an active lock.
public struct PolicySnapshot: Codable, Equatable, Sendable {
    public var profileID: UUID
    public var profileName: String
    public var strictness: Strictness
    /// Resolved rules: profile rules plus rules from every referenced group.
    public var websiteRules: [DomainRule]
    public var enforceApplicationAllowlist: Bool
    public var applicationRules: [ApplicationRule]
    public var allowTemporaryExceptions: Bool
    public var loggingEnabled: Bool
    public var breakPolicy: BreakPolicy
    /// Whether the app may show break reminders as local macOS
    /// notifications. Optional so snapshots saved before this field existed
    /// still decode; nil is treated as true.
    public var notificationsEnabled: Bool?
    public var studyEnvironment: StudyEnvironment?
    public var capturedAt: Date

    public init(profile: Profile, groups: [DomainGroup], now: Date) {
        self.profileID = profile.id
        self.profileName = profile.name
        self.strictness = profile.strictness
        var resolved = profile.websiteRules
        let lookup = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        for groupID in profile.domainGroupIDs {
            if let group = lookup[groupID] {
                resolved.append(contentsOf: group.rules)
            }
        }
        self.websiteRules = resolved
        self.enforceApplicationAllowlist = profile.enforceApplicationAllowlist
        self.applicationRules = profile.applicationRules
        self.allowTemporaryExceptions = profile.allowTemporaryExceptions
        self.loggingEnabled = profile.loggingEnabled
        self.breakPolicy = profile.breakPolicy
        self.notificationsEnabled = profile.notificationsEnabled
        self.studyEnvironment = profile.studyEnvironment
        self.capturedAt = now
    }
}

// MARK: - Temporary exception

/// A user-approved temporary exception that was granted for the active session.
/// Only possible when the profile snapshot sets `allowTemporaryExceptions`.
public struct TemporaryException: Codable, Equatable, Sendable {
    public var host: String
    public var grantedAt: Date
    public var expiresAt: Date

    public init(host: String, grantedAt: Date, expiresAt: Date) {
        self.host = host
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}
