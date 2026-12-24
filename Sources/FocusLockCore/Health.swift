import Foundation

// MARK: - Enforcement health

/// An enforcement mechanism that FOCUS LOCK checks.
public enum EnforcementComponent: String, Codable, CaseIterable, Sendable {
    /// The privileged enforcement service (root LaunchDaemon) that owns
    /// session state and the policy database.
    case enforcementService
    /// The Network Extension content filter (NEFilterDataProvider).
    case networkFilter
    /// The Network Extension DNS proxy (NEDNSProxyProvider).
    case dnsProxy
    /// Application control: launch monitoring and termination.
    case applicationControl
    /// Deadline persistence and restart recovery.
    case deadlineRecovery
    /// Maximum Lock setup: standard daily account and separate admin account.
    case accountSetup

    public var displayName: String {
        switch self {
        case .enforcementService: return "Enforcement service"
        case .networkFilter: return "Network filter"
        case .dnsProxy: return "DNS proxy"
        case .applicationControl: return "Application control"
        case .deadlineRecovery: return "Deadline recovery"
        case .accountSetup: return "Account setup"
        }
    }
}

public enum ComponentStatus: String, Codable, Sendable {
    case ok
    case degraded
    case unavailable
    case permissionRequired
    case notApplicable
}

/// The result of one real check. The UI must build health from these checks,
/// not from the fact that the user pressed "Enable".
public struct ComponentHealth: Codable, Equatable, Sendable {
    public var component: EnforcementComponent
    public var status: ComponentStatus
    public var detail: String
    public var checkedAt: Date

    public init(component: EnforcementComponent, status: ComponentStatus, detail: String, checkedAt: Date = Date()) {
        self.component = component
        self.status = status
        self.detail = detail
        self.checkedAt = checkedAt
    }
}

/// The overall enforcement state shown to the user.
public enum OverallEnforcement: String, Codable, Sendable {
    case fullyEnforced
    case partiallyEnforced
    case notEnforced
    case serviceUnavailable
    case permissionRequired
    case networkFilteringUnavailable
    case applicationControlUnavailable

    public var displayName: String {
        switch self {
        case .fullyEnforced: return "Fully enforced"
        case .partiallyEnforced: return "Partially enforced"
        case .notEnforced: return "Not enforced"
        case .serviceUnavailable: return "Enforcement service unavailable"
        case .permissionRequired: return "Permission required"
        case .networkFilteringUnavailable: return "Network filtering unavailable"
        case .applicationControlUnavailable: return "Application control unavailable"
        }
    }
}

public struct EnforcementHealth: Equatable, Sendable {
    public var overall: OverallEnforcement
    public var components: [ComponentHealth]
    /// Which protections are still active, in plain language.
    public var activeProtections: [String]
    /// Which protections are missing or degraded, in plain language.
    public var missingProtections: [String]
    public var checkedAt: Date

    /// The requirements for a session.
    public struct Requirements: Equatable, Sendable {
        public var sessionActive: Bool
        public var networkFilteringRequired: Bool
        public var applicationControlRequired: Bool
        public var dnsProxyExpected: Bool

        public init(
            sessionActive: Bool,
            networkFilteringRequired: Bool = true,
            applicationControlRequired: Bool = false,
            dnsProxyExpected: Bool = true
        ) {
            self.sessionActive = sessionActive
            self.networkFilteringRequired = networkFilteringRequired
            self.applicationControlRequired = applicationControlRequired
            self.dnsProxyExpected = dnsProxyExpected
        }
    }
}

public enum HealthEvaluator {

    /// Derives overall health from actual component checks.
    ///
    /// Precedence:
    /// 1. Enforcement service missing: `.serviceUnavailable` or
    ///    `.permissionRequired`.
    /// 2. Network filtering required and neither network filter nor DNS proxy
    ///    is ok: `.networkFilteringUnavailable`.
    /// 3. Application control required and not ok: `.applicationControlUnavailable`.
    /// 4. Network filter ok, everything else ok, but DNS proxy degraded:
    ///    `.partiallyEnforced` (hostname attribution is incomplete).
    /// 5. Network filter degraded (but ok), or deadline recovery not ok, or
    ///    account setup not ok for Maximum Lock: `.partiallyEnforced`.
    /// 6. Everything required is ok: `.fullyEnforced`.
    /// 7. No enforcement mechanism ok: `.notEnforced`.
    public static func evaluate(components: [ComponentHealth], requirements: EnforcementHealth.Requirements) -> EnforcementHealth {
        let byComponent = Dictionary(components.map { ($0.component, $0) }, uniquingKeysWith: { first, _ in first })
        let checkedAt = components.map { $0.checkedAt }.max() ?? Date()

        func status(_ component: EnforcementComponent) -> ComponentStatus {
            return byComponent[component]?.status ?? .unavailable
        }

        var active: [String] = []
        var missing: [String] = []
        for component in EnforcementComponent.allCases {
            guard let health = byComponent[component] else { continue }
            switch health.status {
            case .ok:
                active.append("\(component.displayName): \(health.detail)")
            case .degraded:
                missing.append("\(component.displayName) degraded: \(health.detail)")
            case .unavailable:
                missing.append("\(component.displayName) unavailable: \(health.detail)")
            case .permissionRequired:
                missing.append("\(component.displayName) needs permission: \(health.detail)")
            case .notApplicable:
                break
            }
        }

        let service = status(.enforcementService)
        let networkFilter = status(.networkFilter)
        let dnsProxy = status(.dnsProxy)
        let appControl = status(.applicationControl)
        let deadline = status(.deadlineRecovery)
        let overall: OverallEnforcement

        if service == .permissionRequired {
            overall = .permissionRequired
        } else if service != .ok {
            overall = .serviceUnavailable
        } else if requirements.networkFilteringRequired && networkFilter != .ok && dnsProxy != .ok {
            overall = .networkFilteringUnavailable
        } else if requirements.applicationControlRequired && appControl != .ok {
            overall = .applicationControlUnavailable
        } else {
            var fully = true
            if requirements.networkFilteringRequired && networkFilter != .ok { fully = false }
            if requirements.networkFilteringRequired && requirements.dnsProxyExpected && dnsProxy != .ok { fully = false }
            if requirements.applicationControlRequired && appControl != .ok { fully = false }
            if deadline != .ok { fully = false }
            if requirements.sessionActive && networkFilter == .unavailable && dnsProxy == .unavailable { fully = false }
            overall = fully ? .fullyEnforced : .partiallyEnforced
        }

        // No mechanism is active at all.
        if service == .ok && networkFilter != .ok && dnsProxy != .ok && appControl != .ok && !requirements.networkFilteringRequired && !requirements.applicationControlRequired {
            return EnforcementHealth(
                overall: .notEnforced,
                components: components,
                activeProtections: active,
                missingProtections: missing,
                checkedAt: checkedAt
            )
        }

        return EnforcementHealth(
            overall: overall,
            components: components,
            activeProtections: active,
            missingProtections: missing,
            checkedAt: checkedAt
        )
    }
}
