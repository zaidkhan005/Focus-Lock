import Foundation

// MARK: - Domain rules
//
// Rule semantics (explicit, no hidden interpretation):
//
//   "example.com"          exact   -> matches example.com only. It does NOT
//                                     allow or block www.example.com or
//                                     lectures.example.com.
//   "*.example.com"        wildcard-> matches subdomains of example.com at any
//                                     depth (www.example.com, a.b.example.com).
//                                     It does NOT match example.com itself and
//                                     it does NOT match notexample.com.
//   "lectures.example.com" exact   -> matches lectures.example.com only.
//   "203.0.113.7"          exact   -> matches that IPv4 address (direct-IP
//                                     connections). Wildcards on IP addresses
//                                     are rejected.
//
// Resolution for a host:
//   1. Keep only rules that match the host and are active at `now`.
//   2. Pick the rule that sorts first by:
//        priority (higher wins),
//        exact before wildcard,
//        longer pattern first (more specific),
//        deny before allow,
//        rule id (for a deterministic result).
//   3. If no rule matches, the result is DENY (default deny).
//
// Blocked rules do not override allowed rules at a higher priority, and
// allowed rules do not override blocked rules at a higher priority. Raise the
// priority of a blocked rule when a blocked subdomain must win over a broad
// allow rule.

public enum DomainRuleKind: String, Codable, Sendable {
    case exact
    case wildcardSubdomains
}

public enum DomainRuleAction: String, Codable, Sendable {
    case allow
    case deny
}

public enum DomainRuleError: Error, Equatable, LocalizedError {
    case empty
    case containsSchemeOrPath
    case containsPort
    case containsWhitespace
    case invalidHostname(String)
    case wildcardNotLeftmost
    case wildcardNeedsParentDomain
    case wildcardOnIPAddress

    public var errorDescription: String? {
        switch self {
        case .empty: return "The domain rule is empty."
        case .containsSchemeOrPath: return "A domain rule must be a host name only, not a URL. Remove the scheme, path, query and fragment."
        case .containsPort: return "A domain rule must not contain a port."
        case .containsWhitespace: return "A domain rule must not contain whitespace."
        case .invalidHostname(let value): return "Invalid host name: \(value)"
        case .wildcardNotLeftmost: return "A wildcard is only allowed as the left-most label, for example *.example.com."
        case .wildcardNeedsParentDomain: return "A wildcard needs a parent domain with at least two labels, for example *.example.com."
        case .wildcardOnIPAddress: return "Wildcards are not allowed on IP addresses."
        }
    }
}

public struct DomainRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Canonical pattern. For wildcard rules this is the base domain without
    /// the leading "*." (for example "example.com" with kind wildcard).
    public var pattern: String
    public var kind: DomainRuleKind
    public var action: DomainRuleAction
    public var priority: Int
    public var note: String?
    public var temporaryUntil: Date?
    public var createdAt: Date

    /// Creates a rule from an already normalized pattern.
    public init(
        id: UUID = UUID(),
        pattern: String,
        kind: DomainRuleKind,
        action: DomainRuleAction,
        priority: Int = 100,
        note: String? = nil,
        temporaryUntil: Date? = nil,
        createdAt: Date = Date()
    ) throws {
        let base: String
        if kind == .wildcardSubdomains {
            if pattern.hasPrefix("*.") {
                base = String(pattern.dropFirst(2))
            } else {
                base = pattern
            }
            if let ip = DomainRules.normalizedIPAddress(base) {
                _ = ip
                throw DomainRuleError.wildcardOnIPAddress
            }
            guard let canonical = DomainRules.canonicalHostname(base) else {
                throw DomainRuleError.invalidHostname(base)
            }
            let labels = canonical.split(separator: ".")
            guard labels.count >= 2 else {
                throw DomainRuleError.wildcardNeedsParentDomain
            }
            self.pattern = canonical
        } else {
            if pattern.contains(":") {
                // IPv6 literal (without port). Keep a canonical form.
                base = pattern
            } else {
                base = pattern
            }
            if let ip = DomainRules.normalizedIPAddress(base) {
                self.pattern = ip
            } else {
                guard let canonical = DomainRules.canonicalHostname(base) else {
                    throw DomainRuleError.invalidHostname(base)
                }
                self.pattern = canonical
            }
        }
        self.id = id
        self.kind = kind
        self.action = action
        self.priority = priority
        self.note = note
        self.temporaryUntil = temporaryUntil
        self.createdAt = createdAt
    }

    /// Creates a rule from a user-facing string such as "example.com",
    /// "*.example.com" or "lectures.example.com". URLs are rejected with a
    /// clear error; nothing is guessed.
    public init(
        id: UUID = UUID(),
        rawPattern: String,
        action: DomainRuleAction = .allow,
        priority: Int = 100,
        note: String? = nil,
        temporaryUntil: Date? = nil,
        createdAt: Date = Date()
    ) throws {
        let trimmed = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw DomainRuleError.empty
        }
        if trimmed.contains("://") {
            throw DomainRuleError.containsSchemeOrPath
        }
        if trimmed.contains("/") || trimmed.contains("?") || trimmed.contains("#") {
            throw DomainRuleError.containsSchemeOrPath
        }
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            throw DomainRuleError.containsWhitespace
        }
        if trimmed.contains("*") && !trimmed.hasPrefix("*.") {
            throw DomainRuleError.wildcardNotLeftmost
        }
        if trimmed.hasPrefix("*.") {
            let base = String(trimmed.dropFirst(2))
            if base.contains("*") {
                throw DomainRuleError.wildcardNotLeftmost
            }
            try self.init(
                id: id,
                pattern: base,
                kind: .wildcardSubdomains,
                action: action,
                priority: priority,
                note: note,
                temporaryUntil: temporaryUntil,
                createdAt: createdAt
            )
            return
        }
        // Reject host:port. IPv6 literals contain several colons and are
        // handled by the IP parser, so only a single colon is treated as port.
        if trimmed.filter({ $0 == ":" }).count == 1 {
            throw DomainRuleError.containsPort
        }
        try self.init(
            id: id,
            pattern: trimmed,
            kind: .exact,
            action: action,
            priority: priority,
            note: note,
            temporaryUntil: temporaryUntil,
            createdAt: createdAt
        )
    }

    /// The pattern as shown to the user.
    public var displayPattern: String {
        switch kind {
        case .exact: return pattern
        case .wildcardSubdomains: return "*.\(pattern)"
        }
    }

    /// Higher means more specific. Exact hosts are more specific than wildcards.
    public var specificity: Int {
        let labelCount = pattern.split(separator: ".").count
        switch kind {
        case .exact: return 1000 + labelCount
        case .wildcardSubdomains: return labelCount
        }
    }

    public func isActive(at now: Date) -> Bool {
        guard let until = temporaryUntil else { return true }
        return now < until
    }

    /// True when the rule matches the given host (without checking time).
    public func matches(host: String) -> Bool {
        let normalized = DomainRules.normalizeForMatching(host)
        guard !normalized.isEmpty else { return false }
        switch kind {
        case .exact:
            return normalized == pattern
        case .wildcardSubdomains:
            // Subdomains only. The apex (pattern itself) is NOT matched.
            return normalized.hasSuffix("." + pattern) && normalized != pattern
        }
    }

    public func describe() -> String {
        let verb = action == .allow ? "Allow" : "Block"
        let scope: String
        switch kind {
        case .exact: scope = "exact host \(pattern)"
        case .wildcardSubdomains: scope = "subdomains of \(pattern) (not \(pattern) itself)"
        }
        var text = "\(verb) \(scope), priority \(priority)"
        if let note = note, !note.isEmpty {
            text += " (note: \(note))"
        }
        if let until = temporaryUntil {
            text += " (temporary until \(ISO8601DateFormatter().string(from: until)))"
        }
        return text
    }
}

// MARK: - Hostname helpers

public enum DomainRules {

    /// Lowercases, removes a trailing dot and strips IPv6 brackets. Does not
    /// validate; used for matching untrusted flow metadata.
    public static func normalizeForMatching(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value
    }

    /// Validates and canonicalizes a DNS host name. Returns nil when the value
    /// is not a valid host name. Wildcard text is not accepted here.
    public static func canonicalHostname(_ input: String) -> String? {
        let value = normalizeForMatching(input)
        guard !value.isEmpty, value.count <= 253 else { return nil }
        if value.contains("*") { return nil }
        // IPv6 literals are not host names.
        if value.contains(":") { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return nil }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return nil }
            let scalars = label.unicodeScalars
            guard let first = scalars.first, let last = scalars.last else { return nil }
            if first == "-" || last == "-" { return nil }
            for scalar in scalars {
                let isAlpha = (scalar.value >= 97 && scalar.value <= 122)
                let isDigit = (scalar.value >= 48 && scalar.value <= 57)
                let isHyphen = scalar == "-"
                if !(isAlpha || isDigit || isHyphen) {
                    return nil
                }
            }
        }
        // A single-label name such as "localhost" is valid in the DNS sense.
        return value
    }

    /// Returns a canonical IP literal when the input is an IPv4 or IPv6
    /// address, otherwise nil.
    public static func normalizedIPAddress(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        if value.contains("%") { return nil } // no scope identifiers
        if isValidIPv4(value) { return value }
        if value.contains(":") && isValidIPv6(value) { return value }
        return nil
    }

    public static func isIPAddress(_ input: String) -> Bool {
        return normalizedIPAddress(input) != nil
    }

    private static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
            guard let number = Int(part), number >= 0, number <= 255 else { return false }
            // Reject leading zeros such as 01 to avoid ambiguous forms.
            if part.count > 1 && part.first == "0" { return false }
        }
        return true
    }

    private static func isValidIPv6(_ value: String) -> Bool {
        // Pragmatic validator: hex groups and at most one "::". Also accepts
        // an embedded IPv4 tail.
        var text = value
        var ipv4Tail = false
        if let lastDot = text.lastIndex(of: ".") {
            // Everything after the last colon is possibly an IPv4 address.
            if let lastColon = text.lastIndex(of: ":"), lastDot > lastColon {
                let tail = String(text[text.index(after: lastColon)...])
                if !isValidIPv4(tail) { return false }
                ipv4Tail = true
                text = String(text[..<text.index(after: lastColon)]) + "0:0"
                // "0:0" stands for two 16-bit groups.
            }
        }
        let doubleColonParts = text.components(separatedBy: "::")
        if doubleColonParts.count > 2 { return false }
        let hasCompression = doubleColonParts.count == 2
        var groupCount = 0
        let groups = doubleColonParts.flatMap { $0.split(separator: ":", omittingEmptySubsequences: false) }
        for (index, piece) in groups.enumerated() {
            if !hasCompression && groups.count == 1 && piece.isEmpty { return false }
            if hasCompression && (index == 0 || index == groups.count - 1) && piece.isEmpty { continue }
            if piece.isEmpty { return false }
            guard piece.count <= 4 else { return false }
            guard piece.allSatisfy({ $0.isHexDigit }) else { return false }
            groupCount += 1
        }
        if ipv4Tail {
            // The replaced IPv4 tail counts as two groups already.
            _ = groupCount
        }
        if hasCompression {
            return groupCount < 8
        }
        return groupCount == 8
    }
}

// MARK: - Domain decision

public struct DomainDecision: Equatable, Sendable {
    public var allowed: Bool
    /// Normalized host that was evaluated (empty when the host was unavailable).
    public var host: String
    public var ruleID: UUID?
    public var ruleDescription: String
    public var reason: String
    public var defaultDeny: Bool
    public var mechanism: String

    public init(
        allowed: Bool,
        host: String,
        ruleID: UUID? = nil,
        ruleDescription: String,
        reason: String,
        defaultDeny: Bool,
        mechanism: String = "core-policy"
    ) {
        self.allowed = allowed
        self.host = host
        self.ruleID = ruleID
        self.ruleDescription = ruleDescription
        self.reason = reason
        self.defaultDeny = defaultDeny
        self.mechanism = mechanism
    }
}

public enum PolicyEngine {

    /// Evaluates a host against a set of rules at a point in time.
    /// Default deny. When `host` is nil or empty the result is deny with the
    /// reason "hostname unavailable"; the result is marked as unknown so logs
    /// and the UI can state that the domain could not be identified.
    public static func decide(
        host: String?,
        rules: [DomainRule],
        now: Date,
        mechanism: String = "core-policy"
    ) -> DomainDecision {
        let normalized = DomainRules.normalizeForMatching(host ?? "")
        guard !normalized.isEmpty else {
            return DomainDecision(
                allowed: false,
                host: "",
                ruleDescription: "none",
                reason: "Hostname unavailable: the connection could not be identified by domain, so default deny applies.",
                defaultDeny: true,
                mechanism: mechanism
            )
        }
        let matching = rules.filter { $0.isActive(at: now) && $0.matches(host: normalized) }
        guard let winner = bestRule(among: matching) else {
            return DomainDecision(
                allowed: false,
                host: normalized,
                ruleDescription: "default deny",
                reason: "No active rule allows \(normalized). Default deny applies.",
                defaultDeny: true,
                mechanism: mechanism
            )
        }
        let allowed = winner.action == .allow
        let reason = allowed
            ? "Allowed by rule: \(winner.describe())"
            : "Blocked by rule: \(winner.describe())"
        return DomainDecision(
            allowed: allowed,
            host: normalized,
            ruleID: winner.id,
            ruleDescription: winner.describe(),
            reason: reason,
            defaultDeny: false,
            mechanism: mechanism
        )
    }

    /// Deterministic rule ranking. See the comment at the top of this file.
    public static func bestRule(among rules: [DomainRule]) -> DomainRule? {
        return rules.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.specificity != rhs.specificity { return lhs.specificity > rhs.specificity }
            if lhs.pattern.count != rhs.pattern.count { return lhs.pattern.count > rhs.pattern.count }
            if lhs.action != rhs.action { return lhs.action == .deny }
            return lhs.id.uuidString < rhs.id.uuidString
        }.first
    }

    /// Evaluates an application against the snapshot. Deny-by-default when
    /// the profile enforces the application allowlist.
    public static func decideApplication(
        bundleIdentifier: String?,
        rules: [ApplicationRule],
        enforceAllowlist: Bool,
        mechanism: String = "core-policy"
    ) -> DomainDecision {
        let bundle = (bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard enforceAllowlist else {
            return DomainDecision(
                allowed: true,
                host: bundle,
                ruleDescription: "application allowlist off",
                reason: "The profile does not enforce an application allowlist.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        guard !bundle.isEmpty else {
            return DomainDecision(
                allowed: false,
                host: "",
                ruleDescription: "default deny",
                reason: "Application could not be identified, so default deny applies.",
                defaultDeny: true,
                mechanism: mechanism
            )
        }
        let matching = rules.filter { $0.bundleIdentifier.lowercased() == bundle }
        // Deny wins at equal specificity; there is no per-app priority field.
        if let deny = matching.first(where: { $0.action == .deny }) {
            return DomainDecision(
                allowed: false,
                host: bundle,
                ruleID: deny.id,
                ruleDescription: "Block application \(deny.displayName) (\(deny.bundleIdentifier))",
                reason: "Blocked by explicit application rule.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        if let allow = matching.first(where: { $0.action == .allow }) {
            return DomainDecision(
                allowed: true,
                host: bundle,
                ruleID: allow.id,
                ruleDescription: "Allow application \(allow.displayName) (\(allow.bundleIdentifier))",
                reason: "Allowed by explicit application rule.",
                defaultDeny: false,
                mechanism: mechanism
            )
        }
        return DomainDecision(
            allowed: false,
            host: bundle,
            ruleDescription: "default deny",
            reason: "No application rule allows \(bundle). Default deny applies.",
            defaultDeny: true,
            mechanism: mechanism
        )
    }
}
