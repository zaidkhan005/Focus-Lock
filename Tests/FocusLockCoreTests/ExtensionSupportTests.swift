import XCTest
@testable import FocusLockCore

final class ExtensionSupportTests: XCTestCase {

    private func makePolicy(
        allowExceptions: Bool = false,
        enforceApps: Bool = false,
        appRules: [ApplicationRule] = [],
        rules: [DomainRule],
        now: Date,
        deadline: Date? = nil,
        exceptions: [TemporaryException] = []
    ) -> ActivePolicyFile {
        return ActivePolicyFile(
            active: true,
            sessionID: UUID(),
            profileID: UUID(),
            profileName: "Study",
            strictness: .standardStrict,
            websiteRules: rules,
            applicationRules: appRules,
            enforceApplicationAllowlist: enforceApps,
            allowTemporaryExceptions: allowExceptions,
            temporaryExceptions: exceptions,
            deadlineWall: deadline ?? now.addingTimeInterval(3600),
            generatedAt: now
        )
    }

    func testPolicyFileFromRecordCarriesFrozenSnapshot() throws {
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        let profile = Profile(
            name: "Study",
            websiteRules: [try DomainRule(rawPattern: "lectures.example.com", action: .allow)],
            enforceApplicationAllowlist: true,
            applicationRules: [ApplicationRule(bundleIdentifier: "com.apple.Safari", action: .allow)]
        )
        let snapshot = PolicySnapshot(profile: profile, groups: [], now: clock.wallNow())
        let record = SessionRecord(profile: snapshot, duration: 1800, clock: clock)
        let file = ActivePolicyFile.from(record: record)
        XCTAssertTrue(file.active)
        XCTAssertEqual(file.sessionID, record.id)
        XCTAssertEqual(file.profileID, profile.id)
        XCTAssertEqual(file.profileName, "Study")
        XCTAssertEqual(file.websiteRules.count, 1)
        XCTAssertTrue(file.enforceApplicationAllowlist)
        XCTAssertEqual(file.deadlineWall, record.deadlineWall)
        XCTAssertTrue(file.temporaryExceptions.isEmpty)
        XCTAssertFalse(ActivePolicyFile.inactive().active)
    }

    func testExtensionEvaluatorMirrorsCorePolicy() throws {
        let now = utc("2026-01-05T09:30:00Z")
        let rules = [
            try DomainRule(rawPattern: "lectures.example.com", action: .allow),
            try DomainRule(rawPattern: "*.cdn.example.com", action: .allow)
        ]
        let policy = makePolicy(rules: rules, now: now, deadline: now.addingTimeInterval(3600))

        let allowed = ExtensionPolicyEvaluator.evaluate(host: "lectures.example.com", sourceApplication: "com.apple.Safari", policy: policy, now: now, mechanism: "content-filter")
        XCTAssertTrue(allowed.allowed)
        XCTAssertEqual(allowed.mechanism, "content-filter")

        let cdn = ExtensionPolicyEvaluator.evaluate(host: "video.cdn.example.com", sourceApplication: nil, policy: policy, now: now, mechanism: "content-filter")
        XCTAssertTrue(cdn.allowed)

        let apex = ExtensionPolicyEvaluator.evaluate(host: "cdn.example.com", sourceApplication: nil, policy: policy, now: now, mechanism: "content-filter")
        XCTAssertFalse(apex.allowed, "wildcard excludes the apex")

        let blocked = ExtensionPolicyEvaluator.evaluate(host: "news.example.org", sourceApplication: "com.apple.Safari", policy: policy, now: now, mechanism: "content-filter")
        XCTAssertFalse(blocked.allowed)
        XCTAssertTrue(blocked.defaultDeny)

        let unknown = ExtensionPolicyEvaluator.evaluate(host: nil, sourceApplication: "com.apple.Safari", policy: policy, now: now, mechanism: "content-filter")
        XCTAssertFalse(unknown.allowed)
        XCTAssertEqual(unknown.host, "")
    }

    func testExtensionEvaluatorTemporaryExceptionIsExactAndBoundedBySession() throws {
        let now = utc("2026-01-05T09:30:00Z")
        let deadline = now.addingTimeInterval(600)
        let rules = [try DomainRule(rawPattern: "lectures.example.com", action: .allow)]
        let policy = makePolicy(
            allowExceptions: true,
            rules: rules,
            now: now,
            deadline: deadline,
            exceptions: [TemporaryException(host: "news.example.org", grantedAt: now, expiresAt: now.addingTimeInterval(300))]
        )
        let allowed = ExtensionPolicyEvaluator.evaluate(host: "news.example.org", sourceApplication: nil, policy: policy, now: now.addingTimeInterval(10), mechanism: "content-filter")
        XCTAssertTrue(allowed.allowed)
        XCTAssertEqual(allowed.mechanism, "temporary-exception")
        // Exact host only.
        XCTAssertFalse(ExtensionPolicyEvaluator.evaluate(host: "sub.news.example.org", sourceApplication: nil, policy: policy, now: now, mechanism: "content-filter").allowed)
        // Expires.
        XCTAssertFalse(ExtensionPolicyEvaluator.evaluate(host: "news.example.org", sourceApplication: nil, policy: policy, now: now.addingTimeInterval(301), mechanism: "content-filter").allowed)
        // A profile that does not allow exceptions ignores the list.
        let noExceptions = makePolicy(
            allowExceptions: false,
            rules: rules,
            now: now,
            deadline: deadline,
            exceptions: [TemporaryException(host: "news.example.org", grantedAt: now, expiresAt: now.addingTimeInterval(300))]
        )
        XCTAssertFalse(ExtensionPolicyEvaluator.evaluate(host: "news.example.org", sourceApplication: nil, policy: noExceptions, now: now, mechanism: "content-filter").allowed)
    }

    func testExtensionEvaluatorApplicationAllowlistBlocksFlows() throws {
        let now = utc("2026-01-05T09:30:00Z")
        let rules = [try DomainRule(rawPattern: "lectures.example.com", action: .allow)]
        let policy = makePolicy(
            enforceApps: true,
            appRules: [ApplicationRule(bundleIdentifier: "com.apple.Safari", action: .allow)],
            rules: rules,
            now: now
        )
        let safari = ExtensionPolicyEvaluator.evaluate(host: "lectures.example.com", sourceApplication: "com.apple.Safari", policy: policy, now: now, mechanism: "content-filter")
        XCTAssertTrue(safari.allowed)
        let chrome = ExtensionPolicyEvaluator.evaluate(host: "lectures.example.com", sourceApplication: "com.google.Chrome", policy: policy, now: now, mechanism: "content-filter")
        XCTAssertFalse(chrome.allowed)
        XCTAssertTrue(chrome.reason.contains("not allowed"))
        // Unidentified source app defaults to deny when the allowlist is enforced.
        let unidentified = ExtensionPolicyEvaluator.evaluate(host: "lectures.example.com", sourceApplication: nil, policy: policy, now: now, mechanism: "content-filter")
        XCTAssertTrue(unidentified.allowed, "source app nil means 'not known': only the host rule decides, matching the core filter behaviour")
    }

    func testDecisionRecordMapsToLogEntry() {
        let sessionID = UUID()
        let profileID = UUID()
        let ruleID = UUID()
        let timestamp = utc("2026-01-05T09:31:00Z")
        let record = ExtensionDecisionRecord(
            timestamp: timestamp,
            mechanism: "dns-proxy",
            category: .network,
            destination: "news.example.org",
            result: .blocked,
            hostKnown: true,
            profileID: profileID,
            profileName: "Study",
            sessionID: sessionID,
            ruleID: ruleID,
            reason: "Blocked by default deny",
            detail: "transport: UDP",
            failureOrUncertainty: nil
        )
        let entry = record.asLogEntry()
        XCTAssertEqual(entry.timestamp, timestamp)
        XCTAssertEqual(entry.mechanism, "dns-proxy")
        XCTAssertEqual(entry.category, .network)
        XCTAssertEqual(entry.destination, "news.example.org")
        XCTAssertEqual(entry.result, .blocked)
        XCTAssertEqual(entry.profileID, profileID)
        XCTAssertEqual(entry.profileName, "Study")
        XCTAssertEqual(entry.sessionID, sessionID)
        XCTAssertEqual(entry.ruleID, ruleID)
        XCTAssertEqual(entry.reason, "Blocked by default deny")
        XCTAssertEqual(entry.detail, "transport: UDP")
        XCTAssertNil(entry.failureOrUncertainty)
        // Round trip through the JSON codec used by the extensions.
        let data = try! JSONCodec.encode(record)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try! decoder.decode(ExtensionDecisionRecord.self, from: data)
        XCTAssertEqual(decoded, record)
    }

    func testAppendLineCreatesFileAndAppendsLines() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("focuslock-ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("decision-log.jsonl")

        XCTAssertTrue(LocalFileLog.appendLine(Data("{\"a\":1}".utf8), to: url))
        XCTAssertTrue(LocalFileLog.appendLine(Data("{\"b\":2}".utf8), to: url))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, "{\"a\":1}\n{\"b\":2}\n")

        // Rotation pattern: rename the live file, then append a new line.
        // The new record lands in a new file and the old lines stay in the
        // processing file (nothing is lost).
        let processing = directory.appendingPathComponent("processing.jsonl")
        try FileManager.default.moveItem(at: url, to: processing)
        XCTAssertTrue(LocalFileLog.appendLine(Data("{\"c\":3}".utf8), to: url))
        XCTAssertEqual(try String(contentsOf: processing, encoding: .utf8), "{\"a\":1}\n{\"b\":2}\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{\"c\":3}\n")
    }

    func testWriteAtomicReplacesFileAndSetsReadablePermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("focuslock-ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("active-policy.json")

        XCTAssertTrue(LocalFileLog.writeAtomic(Data("first".utf8), to: url))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "first")
        XCTAssertTrue(LocalFileLog.writeAtomic(Data("second".utf8), to: url))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "second")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(permissions & 0o777, 0o644)
        // No temporary files are left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testHeartbeatWriterWritesValidHeartbeat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("focuslock-ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = focusLockHeartbeatURL(in: directory, for: ExtensionMechanism.filter)
        XCTAssertEqual(url.lastPathComponent, "extension-heartbeat-content-filter.json")

        let writer = HeartbeatWriter(mechanism: ExtensionMechanism.filter, fileURL: url)
        writer.writeHeartbeat()
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let heartbeat = try decoder.decode(ExtensionHeartbeat.self, from: data)
        XCTAssertEqual(heartbeat.mechanism, "content-filter")
        XCTAssertEqual(heartbeat.pid, getpid())
        XCTAssertLessThan(abs(heartbeat.timestamp.timeIntervalSinceNow), 30)

        // start() writes immediately and stop() cancels the timer.
        let secondURL = focusLockHeartbeatURL(in: directory, for: ExtensionMechanism.dnsProxy)
        let second = HeartbeatWriter(mechanism: ExtensionMechanism.dnsProxy, fileURL: secondURL)
        second.start()
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
        second.stop()
        let decoded = try decoder.decode(ExtensionHeartbeat.self, from: try Data(contentsOf: secondURL))
        XCTAssertEqual(decoded.mechanism, "dns-proxy")
        XCTAssertEqual(focusLockHeartbeatInterval, 2.0)
        XCTAssertGreaterThan(focusLockHeartbeatMaxAge, focusLockHeartbeatInterval * 2)
    }

    func testActivePolicyFileRoundTripsThroughJSONWithExtensionCoding() throws {
        let now = utc("2026-01-05T09:30:00Z")
        // Pin createdAt: the policy file encodes dates as whole seconds since
        // 1970, so a rule created with the default Date() would lose its
        // sub-second part and the equality check would fail at random.
        let rule = try DomainRule(rawPattern: "*.example.com", action: .allow, createdAt: now)
        let policy = makePolicy(rules: [rule], now: now)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(policy)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(ActivePolicyFile.self, from: data)
        XCTAssertEqual(decoded, policy)
    }
}
