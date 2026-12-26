import Foundation
import Network
import NetworkExtension
import Security
import FocusLockCore
import FocusLockXPC

/// Content filter data provider (NEFilterDataProvider).
///
/// The system delivers every new TCP and UDP flow (including QUIC/HTTP/3,
/// which arrives as UDP) to `handleNewFlow`. The provider reads the active
/// policy file written by the daemon and returns allow or drop verdicts.
///
/// Limitations (documented in MACOS_FEASIBILITY.md):
/// * `remoteHostname` is only filled in for flows created through
///   Network.framework or NSURLSession (Safari, Firefox, and many native
///   apps). Chromium-based browsers often connect by IP address, so the
///   hostname is unavailable and default deny blocks the flow. The DNS proxy
///   and WebKit-based browsers provide the hostname in those cases.
/// * The provider does not inspect TLS content and never installs
///   certificates. Blocking is per host (domain), not per URL path.
/// * The sandbox forbids sending user network content anywhere. This provider
///   only reads the local policy file and appends local decision records.
final class FilterDataProvider: NEFilterDataProvider {

    private let policyURL = focusLockSharedDirectory.appendingPathComponent(focusLockPolicyFileName)
    private let decisionLogURL = focusLockSharedDirectory.appendingPathComponent(focusLockDecisionLogFileName)
    private let heartbeat = HeartbeatWriter(
        mechanism: ExtensionMechanism.filter,
        fileURL: focusLockHeartbeatURL(for: ExtensionMechanism.filter)
    )

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        // The heartbeat file proves to the daemon that this extension is alive.
        // The daemon checks its age on every health refresh.
        heartbeat.start()
        completionHandler(nil)
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        heartbeat.stop()
        completionHandler()
    }

    // MARK: Policy loading

    private func loadPolicy() -> ActivePolicyFile? {
        guard let data = try? Data(contentsOf: policyURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ActivePolicyFile.self, from: data)
    }

    private func writeDecision(_ record: ExtensionDecisionRecord) {
        // The system calls handleNewFlow on several threads at once. A shared
        // JSONEncoder is not safe for concurrent use, so each write uses its
        // own encoder.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(record) else { return }
        LocalFileLog.appendLine(data, to: decisionLogURL)
    }

    // MARK: Flow handling

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socketFlow = flow as? NEFilterSocketFlow else {
            return .allow()
        }
        let remoteHost: String = {
            if let endpoint = socketFlow.remoteEndpoint as? NWHostEndpoint {
                return endpoint.hostname
            }
            if let endpoint = socketFlow.remoteEndpoint {
                return "\(endpoint)"
            }
            return ""
        }()

        // Localhost traffic is always allowed: the app and the local block
        // page use loopback, and filtering it could lock out diagnostics.
        if remoteHost == "127.0.0.1" || remoteHost == "::1" || remoteHost == "localhost" {
            return .allow()
        }

        // NEFilterFlow.sourceAppIdentifier is iOS-only (marked unavailable in
        // macOS). On macOS the source application comes from
        // sourceAppAuditToken, resolved to the code signing identifier (the
        // bundle identifier for standard signed apps).
        let sourceApp: String? = socketFlow.sourceAppAuditToken.flatMap {
            SourceAppIdentifier.signingIdentifier(fromAuditToken: $0)
        }
        let now = Date()

        guard let policy = loadPolicy() else {
            // Fail closed: the filter is enabled but the daemon has not
            // written a policy file. Do not silently allow traffic.
            writeDecision(ExtensionDecisionRecord(
                timestamp: now,
                mechanism: "content-filter",
                destination: remoteHost.isEmpty ? "(unknown host)" : remoteHost,
                result: .blocked,
                hostKnown: false,
                reason: "Active policy state is unavailable; traffic was blocked to fail safe.",
                detail: "source app: \(sourceApp ?? "unknown")",
                failureOrUncertainty: "Policy file missing or unreadable. Enforcement health must report this."
            ))
            return .drop()
        }

        guard policy.active else {
            return .allow()
        }

        let hostname: String? = socketFlow.remoteHostname
        let decision = ExtensionPolicyEvaluator.evaluate(
            host: hostname,
            sourceApplication: sourceApp,
            policy: policy,
            now: now,
            mechanism: "content-filter"
        )
        let hostKnown = !decision.host.isEmpty
        writeDecision(ExtensionDecisionRecord(
            timestamp: now,
            mechanism: decision.mechanism,
            category: .network,
            destination: hostKnown ? decision.host : (remoteHost.isEmpty ? "(unknown host)" : "(unidentified host, address \(remoteHost))"),
            result: decision.allowed ? .allowed : .blocked,
            hostKnown: hostKnown,
            profileID: policy.profileID,
            profileName: policy.profileName,
            sessionID: policy.sessionID,
            ruleID: decision.ruleID,
            reason: decision.reason,
            detail: "source app: \(sourceApp ?? "unknown"), port: \(socketFlow.remoteEndpoint.map { String(describing: $0) } ?? "unknown")",
            failureOrUncertainty: hostKnown ? nil : "The hostname could not be identified for this flow. It was blocked by default deny."
        ))
        return decision.allowed ? .allow() : .drop()
    }
}

/// Resolves the source application of a flow from its audit token.
/// NEFilterFlow.sourceAppIdentifier is not available on macOS, so the code
/// signing identifier is read with the Security framework. Returns nil when
/// the process cannot be resolved; callers must not treat nil as allowed.
enum SourceAppIdentifier {

    static func signingIdentifier(fromAuditToken token: Data) -> String? {
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let guestCode = code else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(guestCode, [], &staticCode) == errSecSuccess,
              let resolvedStaticCode = staticCode else {
            return nil
        }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(resolvedStaticCode, flags, &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return nil
        }
        if let identifier = info[kSecCodeInfoIdentifier as String] as? String, !identifier.isEmpty {
            return identifier
        }
        return nil
    }
}
