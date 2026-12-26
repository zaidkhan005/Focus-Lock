import Foundation
import NetworkExtension
import Network
import FocusLockCore
import FocusLockXPC

/// DNS proxy provider (NEDNSProxyProvider).
///
/// The system routes DNS queries through this provider while the daemon has
/// the DNS proxy enabled. Queries for blocked domains are answered with
/// NXDOMAIN locally, so the name never resolves. Allowed queries are forwarded
/// to the system's configured upstream resolvers.
///
/// Scope and limits (see MACOS_FEASIBILITY.md):
/// * This provider handles UDP DNS queries. TCP fallback (large responses)
///   and DNS-over-HTTPS / DNS-over-TLS from apps that use their own resolver
///   are not covered by the DNS proxy. The content filter remains the primary
///   enforcement mechanism; the DNS proxy improves hostname coverage and stops
///   resolution early.
/// * An allowed query is forwarded to the first usable upstream resolver. If
///   no upstream answers within the timeout, no response is returned (the
///   query times out, the same as an unreachable resolver).
final class DNSProxyProvider: NEDNSProxyProvider {

    private let policyURL = focusLockSharedDirectory.appendingPathComponent(focusLockPolicyFileName)
    private let decisionLogURL = focusLockSharedDirectory.appendingPathComponent(focusLockDecisionLogFileName)
    private let upstreamQueue = DispatchQueue(label: "com.focuslock.dnsproxy.upstream", attributes: .concurrent)
    private let heartbeat = HeartbeatWriter(
        mechanism: ExtensionMechanism.dnsProxy,
        fileURL: focusLockHeartbeatURL(for: ExtensionMechanism.dnsProxy)
    )
    /// Bounds how many upstream DNS queries wait at the same time, so a burst
    /// of queries cannot create an unbounded number of threads.
    private let upstreamSlots = DispatchSemaphore(value: 8)

    override func startProxy(options: [String: Any]?, completionHandler: @escaping (Error?) -> Void) {
        // The heartbeat file proves to the daemon that this extension is alive.
        heartbeat.start()
        completionHandler(nil)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        heartbeat.stop()
        completionHandler()
    }

    // MARK: Flow handling

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let udpFlow = flow as? NEAppProxyUDPFlow else {
            // TCP DNS fallback is not handled; return false so the system
            // handles the flow normally.
            return false
        }
        udpFlow.open(withLocalEndpoint: nil) { [weak self, weak udpFlow] error in
            if let error = error {
                // Close the claimed flow so the app's query fails cleanly
                // instead of waiting for a timeout.
                udpFlow?.closeWriteWithError(error)
                return
            }
            guard let self = self, let udpFlow = udpFlow else { return }
            self.readDatagrams(from: udpFlow)
        }
        return true
    }

    private func readDatagrams(from flow: NEAppProxyUDPFlow) {
        flow.readDatagrams { [weak self, weak flow] datagrams, endpoints, error in
            guard let self = self, let flow = flow else { return }
            if let error = error {
                flow.closeWriteWithError(error)
                return
            }
            guard let datagrams = datagrams, let endpoints = endpoints, !datagrams.isEmpty else {
                // No datagram ready yet. The flow has no completion callback
                // for "more data", so retry after a short delay.
                self.upstreamQueue.asyncAfter(deadline: .now() + 0.05) { [weak self, weak flow] in
                    guard let self = self, let flow = flow else { return }
                    self.readDatagrams(from: flow)
                }
                return
            }
            self.upstreamQueue.async { [weak self, weak flow] in
                guard let self = self, let flow = flow else { return }
                var replies: [Data] = []
                for datagram in datagrams {
                    if let reply = self.handleQuery(datagram) {
                        replies.append(reply)
                    }
                }
                if replies.isEmpty {
                    self.readDatagrams(from: flow)
                    return
                }
                flow.writeDatagrams(replies, sentBy: endpoints) { _ in
                    self.readDatagrams(from: flow)
                }
            }
        }
    }

    // MARK: Query handling

    private func loadPolicy() -> ActivePolicyFile? {
        guard let data = try? Data(contentsOf: policyURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(ActivePolicyFile.self, from: data)
    }

    private func writeDecision(_ record: ExtensionDecisionRecord) {
        // Queries are handled on a concurrent queue. A shared JSONEncoder is
        // not safe for concurrent use, so each write uses its own encoder.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(record) else { return }
        LocalFileLog.appendLine(data, to: decisionLogURL)
    }

    private func handleQuery(_ query: Data) -> Data? {
        let now = Date()
        guard let parsed = DNSMessage.parseQuestion(query) else {
            // Unparseable query: drop it and record the uncertainty.
            writeDecision(ExtensionDecisionRecord(
                timestamp: now,
                mechanism: "dns-proxy",
                destination: "(unparseable DNS query)",
                result: .blocked,
                hostKnown: false,
                reason: "DNS query could not be parsed; no response was sent.",
                failureOrUncertainty: "Unparseable DNS query."
            ))
            return nil
        }
        let qname = DomainRules.normalizeForMatching(parsed.name)

        guard let policy = loadPolicy() else {
            // Fail closed: no policy state while the DNS proxy is enabled.
            writeDecision(ExtensionDecisionRecord(
                timestamp: now,
                mechanism: "dns-proxy",
                destination: qname.isEmpty ? "(empty name)" : qname,
                result: .blocked,
                hostKnown: !qname.isEmpty,
                reason: "Active policy state is unavailable; DNS query was refused to fail safe.",
                failureOrUncertainty: "Policy file missing or unreadable. Enforcement health must report this."
            ))
            return DNSMessage.syntheticResponse(to: query, questionEnd: parsed.questionEnd, rcode: 2) // SERVFAIL
        }

        guard policy.active else {
            return forward(query)
        }

        // Reverse lookups (in-addr.arpa, ip6.arpa) have no allow rule and are
        // blocked by default deny like any other name.
        let decision = ExtensionPolicyEvaluator.evaluate(
            host: qname,
            sourceApplication: nil,
            policy: policy,
            now: now,
            mechanism: "dns-proxy"
        )
        writeDecision(ExtensionDecisionRecord(
            timestamp: now,
            mechanism: decision.mechanism,
            category: .network,
            destination: qname.isEmpty ? "(empty name)" : qname,
            result: decision.allowed ? .allowed : .blocked,
            hostKnown: !qname.isEmpty,
            profileID: policy.profileID,
            profileName: policy.profileName,
            sessionID: policy.sessionID,
            ruleID: decision.ruleID,
            reason: "DNS query (\(parsed.queryTypeName)): \(decision.reason)",
            detail: "transport: UDP",
            failureOrUncertainty: qname.isEmpty ? "The query name could not be identified; SERVFAIL was returned." : nil
        ))

        if decision.allowed {
            return forward(query)
        }
        // NXDOMAIN for blocked names.
        return DNSMessage.syntheticResponse(to: query, questionEnd: parsed.questionEnd, rcode: 3)
    }

    private func upstreamServers() -> [String] {
        let settings = systemDNSSettings ?? []
        var result: [String] = []
        for entry in settings {
            for server in entry.servers {
                let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, DomainRules.isIPAddress(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        return result
    }

    private func forward(_ query: Data) -> Data? {
        for server in upstreamServers() {
            if let response = forward(query, to: server) {
                return response
            }
        }
        return nil
    }

    private func forward(_ query: Data, to server: String, timeout: TimeInterval = 3.0) -> Data? {
        guard upstreamSlots.wait(timeout: .now() + 1.0) == .success else {
            // Too many upstream queries are waiting already. Returning nil
            // makes this query time out like an unreachable resolver.
            return nil
        }
        defer { upstreamSlots.signal() }
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: Data?
        var finished = false
        // Network.framework expects IPv6 literals without brackets.
        var host = server
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 53, using: .udp)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: query, completion: .contentProcessed { _ in
                    connection.receiveMessage { data, _, _, _ in
                        lock.lock()
                        if !finished {
                            finished = true
                            result = data
                            lock.unlock()
                            semaphore.signal()
                        } else {
                            lock.unlock()
                        }
                    }
                })
            case .failed, .cancelled:
                lock.lock()
                if !finished {
                    finished = true
                    lock.unlock()
                    semaphore.signal()
                } else {
                    lock.unlock()
                }
            default:
                break
            }
        }
        connection.start(queue: upstreamQueue)
        _ = semaphore.wait(timeout: .now() + timeout)
        connection.cancel()
        lock.lock()
        let value = result
        lock.unlock()
        return value
    }
}

// MARK: - Minimal DNS wire format helpers

enum DNSMessage {

    struct Question {
        var name: String
        var questionEnd: Int
        var queryType: UInt16
        var queryTypeName: String
    }

    /// Parses the first question of a standard DNS query. Returns nil for
    /// malformed or compressed queries (queries are not compressed).
    static func parseQuestion(_ data: Data) -> Question? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        // QR bit must be 0 (a query).
        guard bytes[2] & 0x80 == 0 else { return nil }
        let qdCount = Int(bytes[4]) << 8 | Int(bytes[5])
        guard qdCount >= 1 else { return nil }
        var labels: [String] = []
        var index = 12
        var totalNameLength = 0
        while true {
            guard index < bytes.count else { return nil }
            let length = Int(bytes[index])
            index += 1
            if length == 0 { break }
            if length & 0xC0 != 0 { return nil } // compression pointer in a query
            guard length <= 63, index + length <= bytes.count else { return nil }
            totalNameLength += length + 1
            guard totalNameLength <= 255 else { return nil }
            let labelBytes = bytes[index..<(index + length)]
            let label = String(bytes: labelBytes, encoding: .utf8) ?? ""
            labels.append(label)
            index += length
        }
        guard index + 4 <= bytes.count else { return nil }
        let queryType = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
        let questionEnd = index + 4
        let typeName: String
        switch queryType {
        case 1: typeName = "A"
        case 28: typeName = "AAAA"
        case 5: typeName = "CNAME"
        case 65: typeName = "HTTPS"
        default: typeName = "type \(queryType)"
        }
        return Question(name: labels.joined(separator: "."), questionEnd: questionEnd, queryType: queryType, queryTypeName: typeName)
    }

    /// Builds a response with no answers and the given RCODE (2 = SERVFAIL,
    /// 3 = NXDOMAIN). Copies the transaction ID and the question section.
    static func syntheticResponse(to query: Data, questionEnd: Int, rcode: UInt8) -> Data? {
        let bytes = [UInt8](query)
        guard bytes.count >= 12, questionEnd >= 12, questionEnd <= bytes.count else { return nil }
        var response = Array(bytes[0..<questionEnd])
        // QR = 1, keep opcode, set RA = 1.
        response[2] = 0x80 | (bytes[2] & 0x78) | 0x04
        // RD copied, RA set, RCODE in low nibble.
        response[3] = (bytes[3] & 0x01) | 0x80 | (rcode & 0x0F)
        // QDCOUNT copied; ANCOUNT, NSCOUNT, ARCOUNT = 0.
        response[6] = 0; response[7] = 0
        response[8] = 0; response[9] = 0
        response[10] = 0; response[11] = 0
        // Clear TC bit.
        response[2] &= 0xFE
        return Data(response)
    }
}
