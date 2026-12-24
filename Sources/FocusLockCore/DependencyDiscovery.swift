import Foundation

// MARK: - Dependency discovery

/// How confident FOCUS LOCK is about why a domain was requested.
public enum DependencyConfidence: String, Codable, Sendable {
    /// The domain is closely related to an allowed domain (same parent domain
    /// or a subdomain of it). Still needs user approval.
    case likely
    /// The domain was seen while an allowed site was loading, but the
    /// relationship is not clear.
    case possible
    /// The domain cannot be attributed to a site. Treat with care.
    case unknown
}

public enum DependencyStatus: String, Codable, Sendable {
    case pending
    case approved
    case rejected
}

/// A domain that was blocked while a strict session was active and that may
/// be needed by an allowed website. Suggestions are NEVER approved
/// automatically. The user approves or rejects each one outside a strict
/// session.
public struct DependencySuggestion: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var host: String
    public var profileID: UUID
    public var sessionID: UUID?
    public var firstSeen: Date
    public var lastSeen: Date
    public var blockedCount: Int
    public var sourceApplications: [String]
    /// An allowed domain that the blocked host seems to be related to, if any.
    public var relatedAllowedDomain: String?
    public var confidence: DependencyConfidence
    public var explanation: String
    public var status: DependencyStatus
    public var decidedAt: Date?

    public init(
        id: UUID = UUID(),
        host: String,
        profileID: UUID,
        sessionID: UUID? = nil,
        firstSeen: Date,
        lastSeen: Date,
        blockedCount: Int = 1,
        sourceApplications: [String] = [],
        relatedAllowedDomain: String? = nil,
        confidence: DependencyConfidence,
        explanation: String,
        status: DependencyStatus = .pending,
        decidedAt: Date? = nil
    ) {
        self.id = id
        self.host = host
        self.profileID = profileID
        self.sessionID = sessionID
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.blockedCount = blockedCount
        self.sourceApplications = sourceApplications
        self.relatedAllowedDomain = relatedAllowedDomain
        self.confidence = confidence
        self.explanation = explanation
        self.status = status
        self.decidedAt = decidedAt
    }
}

public enum DependencyDiscovery {

    /// Finds the allowed domain that is most closely related to a blocked
    /// host, using label suffixes only. This is a heuristic, not a public
    /// suffix list, so the confidence is always reported as uncertain.
    public static func relatedAllowedDomain(for host: String, allowedRules: [DomainRule]) -> (domain: String?, confidence: DependencyConfidence) {
        let normalized = DomainRules.normalizeForMatching(host)
        guard !normalized.isEmpty, !DomainRules.isIPAddress(normalized) else {
            return (nil, .unknown)
        }
        let hostLabels = normalized.split(separator: ".")
        var best: (domain: String, sharedLabels: Int)?
        for rule in allowedRules where rule.action == .allow {
            let base = rule.pattern
            let baseLabels = base.split(separator: ".")
            guard baseLabels.count >= 2 else { continue }
            if normalized == base || normalized.hasSuffix("." + base) {
                // The host itself is allowed by this rule; it should not have
                // been blocked unless a higher-priority deny rule won.
                let shared = baseLabels.count
                if best == nil || shared > best!.sharedLabels {
                    best = (base, shared)
                }
                continue
            }
            // Same parent domain (for example cdn.example.com vs example.com
            // or vs lectures.example.com): share the last two labels.
            if hostLabels.count >= 2, baseLabels.count >= 2 {
                let hostParent = hostLabels.suffix(2).joined(separator: ".")
                let baseParent = baseLabels.suffix(2).joined(separator: ".")
                if hostParent == baseParent {
                    let shared = 2
                    if best == nil || shared > best!.sharedLabels {
                        best = (base, shared)
                    }
                }
            }
        }
        guard let match = best else {
            return (nil, .unknown)
        }
        // "likely" only when the host is a subdomain of the allowed domain.
        if normalized.hasSuffix("." + match.domain) || normalized == match.domain {
            return (match.domain, .likely)
        }
        return (match.domain, .possible)
    }

    /// Builds a suggestion with a plain-language explanation.
    public static func makeSuggestion(
        host: String,
        profileID: UUID,
        sessionID: UUID?,
        allowedRules: [DomainRule],
        sourceApplication: String?,
        now: Date,
        existing: DependencySuggestion?
    ) -> DependencySuggestion {
        let normalized = DomainRules.normalizeForMatching(host)
        if var existing = existing {
            existing.lastSeen = now
            existing.blockedCount += 1
            if let app = sourceApplication, !app.isEmpty, !existing.sourceApplications.contains(app) {
                existing.sourceApplications.append(app)
            }
            return existing
        }
        let relation = relatedAllowedDomain(for: normalized, allowedRules: allowedRules)
        let explanation: String
        switch relation.confidence {
        case .likely:
            explanation = "“\(normalized)” is a subdomain of the allowed domain “\(relation.domain ?? "")”. It may be needed for login, media, API calls or content delivery. It is still blocked until you approve it."
        case .possible:
            explanation = "“\(normalized)” shares a parent domain with the allowed domain “\(relation.domain ?? "")”. It may be a separate service. Approve it only if you recognise it."
        case .unknown:
            explanation = "The request to “\(normalized)” could not be linked to an allowed website with confidence. It may be an unrelated destination. Approve it only if you recognise it."
        }
        return DependencySuggestion(
            host: normalized,
            profileID: profileID,
            sessionID: sessionID,
            firstSeen: now,
            lastSeen: now,
            blockedCount: 1,
            sourceApplications: sourceApplication.map { [$0] } ?? [],
            relatedAllowedDomain: relation.domain,
            confidence: relation.confidence,
            explanation: explanation,
            status: .pending
        )
    }
}
