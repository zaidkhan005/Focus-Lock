import Foundation
import NetworkExtension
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
    private var logHandle: FileHandle?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        // Create the decision log file if it does not exist and keep a handle
        // for appending. The daemon drains and truncates this file.
        if !FileManager.default.fileExists(atPath: decisionLogURL.path) {
            FileManager.default.createFile(atPath: decisionLogURL.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: decisionLogURL)
        _ = try? logHandle?.seekToEnd()
        completionHandler(nil)
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        try? logHandle?.close()
        logHandle = nil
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
        guard let handle = logHandle, let data = try? encoder.encode(record) else { return }
        var line = data
        line.append(0x0A)
        try? handle.write(contentsOf: line)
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

        let sourceApp = socketFlow.sourceAppIdentifier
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
