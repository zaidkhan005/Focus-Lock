import XCTest
@testable import FocusLockCore

final class StoreTests: XCTestCase {

    func testProfileAndGroupRoundTripAndCascadeRules() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        let rule = try DomainRule(rawPattern: "*.example.com", action: .allow, priority: 120, note: "note")
        let profile = Profile(name: "Study", websiteRules: [rule], allowTemporaryExceptions: true)
        try store.saveProfile(profile)
        let loaded = try XCTUnwrap(try store.profile(id: profile.id))
        XCTAssertEqual(loaded.name, "Study")
        XCTAssertEqual(loaded.websiteRules.count, 1)
        XCTAssertEqual(loaded.websiteRules[0].pattern, "example.com")
        XCTAssertEqual(loaded.websiteRules[0].kind, .wildcardSubdomains)
        XCTAssertEqual(loaded.websiteRules[0].priority, 120)
        XCTAssertTrue(loaded.allowTemporaryExceptions)

        let group = DomainGroup(name: "Shared", rules: [rule])
        try store.saveDomainGroup(group)
        XCTAssertEqual(try store.allDomainGroups().count, 1)
        try store.deleteDomainGroup(id: group.id)
        XCTAssertTrue(try store.allDomainGroups().isEmpty)
        try store.deleteProfile(id: profile.id)
        XCTAssertNil(try store.profile(id: profile.id))
    }

    func testActiveSessionDualCopyRecoveryAndCorruption() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        let clock = SimulatedClock(wall: utc("2026-01-05T09:00:00Z"))
        let profile = Profile(name: "Study")
        let record = SessionRecord(profile: PolicySnapshot(profile: profile, groups: [], now: clock.wallNow()), duration: 600, clock: clock)

        XCTAssertEqual(try store.loadActiveSession(), .none)
        try store.saveActiveSession(record)
        guard case .active(let loaded, let recovered) = try store.loadActiveSession() else {
            XCTFail("expected active")
            return
        }
        XCTAssertFalse(recovered)
        XCTAssertEqual(loaded.id, record.id)
        XCTAssertEqual(loaded.policy.profileName, "Study")

        // Damage the primary copy: mirror restores it.
        try store.database.execute("UPDATE active_session SET data = X'DEAD' WHERE slot = 1;")
        guard case .active(let fromMirror, let recoveredMirror) = try store.loadActiveSession() else {
            XCTFail("expected active from mirror")
            return
        }
        XCTAssertTrue(recoveredMirror)
        XCTAssertEqual(fromMirror.id, record.id)
        // Primary copy was healed.
        guard case .active(_, let recoveredAfterHeal) = try store.loadActiveSession() else {
            XCTFail("expected healed active")
            return
        }
        XCTAssertFalse(recoveredAfterHeal)

        // Damage CRC instead of data.
        try store.database.execute("UPDATE active_session SET crc = crc + 1 WHERE slot = 1;")
        guard case .active(let fromCrc, let recoveredCrc) = try store.loadActiveSession() else {
            XCTFail("expected active after CRC mismatch")
            return
        }
        XCTAssertTrue(recoveredCrc)
        XCTAssertEqual(fromCrc.id, record.id)

        // Damage both: corrupt.
        try store.database.execute("UPDATE active_session SET data = X'00' WHERE slot = 1;")
        try store.database.execute("UPDATE active_session_backup SET data = X'00' WHERE slot = 1;")
        XCTAssertEqual(try store.loadActiveSession(), .corrupt)

        // Finish clears the active state and records history.
        var finished = record
        finished.state = .completed
        finished.endReason = .deadlineReached
        finished.endedAtWall = clock.wallNow()
        try store.finishSession(finished)
        XCTAssertEqual(try store.loadActiveSession(), .none)
        XCTAssertEqual(try store.allSessions().count, 1)
        XCTAssertEqual(try store.allSessions()[0].id, record.id)
    }

    func testLogsRoundTripFilteringAndOrdering() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        let base = utc("2026-01-05T09:00:00Z")
        let first = try store.appendLog(LogEntry(timestamp: base, category: .network, destination: "one.example.com", result: .blocked, mechanism: "content-filter", reason: "first"))
        _ = try store.appendLog(LogEntry(timestamp: base.addingTimeInterval(10), category: .network, destination: "two.example.com", result: .allowed, mechanism: "content-filter", reason: "second"))
        XCTAssertNotNil(first.id)

        let all = try store.logs()
        XCTAssertEqual(all.map { $0.destination }, ["two.example.com", "one.example.com"], "newest first")
        let filtered = try store.logs(filter: LogFilter(result: .blocked))
        XCTAssertEqual(filtered.count, 1)
        let searched = try store.logs(filter: LogFilter(search: "FIRST"))
        XCTAssertEqual(searched.count, 1)
        let window = try store.logs(filter: LogFilter(from: base, to: base.addingTimeInterval(5)))
        XCTAssertEqual(window.count, 1)

        try store.deleteLogs(before: base.addingTimeInterval(5))
        XCTAssertEqual(try store.logs().count, 1)
        try store.deleteAllLogs()
        XCTAssertTrue(try store.logs().isEmpty)
    }

    func testCuriosityAndDependencyRoundTrip() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        let item = CuriosityItem(text: "Remember this", tags: ["a"], priority: .high)
        try store.saveCuriosity(item)
        XCTAssertEqual(try store.curiosityItem(id: item.id)?.text, "Remember this")
        var toggled = item
        toggled.reviewed = true
        try store.saveCuriosity(toggled)
        XCTAssertEqual(try store.allCuriosity().first?.reviewed, true)

        let suggestion = DependencySuggestion(host: "cdn.example.com", profileID: UUID(), firstSeen: Date(), lastSeen: Date(), confidence: .likely, explanation: "why")
        try store.saveDependencySuggestion(suggestion)
        XCTAssertEqual(try store.allDependencySuggestions().count, 1)
        try store.deleteDependencySuggestion(id: suggestion.id)
        XCTAssertTrue(try store.allDependencySuggestions().isEmpty)
    }

    func testDatabaseIntegrityAndPersistenceAcrossReopen() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        let profile = Profile(name: "Persistent")
        try store.saveProfile(profile)
        XCTAssertNil(try store.database.integrityCheck())
        // Reopen the same file with a new store instance.
        let reopened = try FocusLockStore(path: path)
        XCTAssertEqual(try reopened.profile(id: profile.id)?.name, "Persistent")
        XCTAssertNil(try reopened.database.integrityCheck())
    }

    func testSettingsRoundTrip() throws {
        let (store, path) = try makeTempStore()
        defer { cleanupStore(path) }
        XCTAssertNil(try store.setting(key: "k"))
        try store.setSetting(key: "k", value: "v")
        XCTAssertEqual(try store.setting(key: "k"), "v")
        try store.setSetting(key: "k", value: nil)
        XCTAssertNil(try store.setting(key: "k"))
    }
}

final class HealthTests: XCTestCase {

    private func component(_ component: EnforcementComponent, _ status: ComponentStatus) -> ComponentHealth {
        return ComponentHealth(component: component, status: status, detail: "test", checkedAt: Date())
    }

    private let idle = EnforcementHealth.Requirements(sessionActive: false)
    private let active = EnforcementHealth.Requirements(sessionActive: true)

    func testServiceUnavailableWhenServiceMissingOrDown() {
        let health = HealthEvaluator.evaluate(components: [], requirements: idle)
        XCTAssertEqual(health.overall, .serviceUnavailable)
        let permission = HealthEvaluator.evaluate(
            components: [component(.enforcementService, .permissionRequired), component(.networkFilter, .ok), component(.dnsProxy, .ok), component(.deadlineRecovery, .ok)],
            requirements: active
        )
        XCTAssertEqual(permission.overall, .permissionRequired)
    }

    func testFullyEnforcedOnlyWhenEverythingRequiredIsOk() {
        let health = HealthEvaluator.evaluate(
            components: [
                component(.enforcementService, .ok), component(.networkFilter, .ok), component(.dnsProxy, .ok),
                component(.deadlineRecovery, .ok), component(.applicationControl, .notApplicable), component(.accountSetup, .notApplicable)
            ],
            requirements: active
        )
        XCTAssertEqual(health.overall, .fullyEnforced)
    }

    func testNetworkFilteringUnavailableWhenBothMechanismsFail() {
        let health = HealthEvaluator.evaluate(
            components: [
                component(.enforcementService, .ok), component(.networkFilter, .unavailable), component(.dnsProxy, .degraded),
                component(.deadlineRecovery, .ok)
            ],
            requirements: active
        )
        XCTAssertEqual(health.overall, .networkFilteringUnavailable)
    }

    func testDNSProxyOnlyIsPartiallyEnforced() {
        let health = HealthEvaluator.evaluate(
            components: [
                component(.enforcementService, .ok), component(.networkFilter, .unavailable), component(.dnsProxy, .ok),
                component(.deadlineRecovery, .ok)
            ],
            requirements: active
        )
        XCTAssertEqual(health.overall, .partiallyEnforced)
        XCTAssertTrue(health.activeProtections.contains { $0.contains("DNS proxy") })
        XCTAssertTrue(health.missingProtections.contains { $0.contains("Network filter") })
    }

    func testDeadlineRecoveryFailureIsPartial() {
        let health = HealthEvaluator.evaluate(
            components: [
                component(.enforcementService, .ok), component(.networkFilter, .ok), component(.dnsProxy, .ok), component(.deadlineRecovery, .degraded)
            ],
            requirements: active
        )
        XCTAssertEqual(health.overall, .partiallyEnforced)
    }

    func testApplicationControlRequired() {
        let base = [component(.enforcementService, .ok), component(.networkFilter, .ok), component(.dnsProxy, .ok), component(.deadlineRecovery, .ok)]
        let required = EnforcementHealth.Requirements(sessionActive: true, networkFilteringRequired: true, applicationControlRequired: true, dnsProxyExpected: true)
        XCTAssertEqual(HealthEvaluator.evaluate(components: base + [component(.applicationControl, .unavailable)], requirements: required).overall, .applicationControlUnavailable)
        XCTAssertEqual(HealthEvaluator.evaluate(components: base + [component(.applicationControl, .ok)], requirements: required).overall, .fullyEnforced)
        // Not required: an unavailable app control does not lower health.
        XCTAssertEqual(HealthEvaluator.evaluate(components: base + [component(.applicationControl, .unavailable)], requirements: active).overall, .fullyEnforced)
    }

    func testNotEnforcedWhenNothingWorks() {
        let none = EnforcementHealth.Requirements(sessionActive: false, networkFilteringRequired: false, applicationControlRequired: false, dnsProxyExpected: false)
        let health = HealthEvaluator.evaluate(
            components: [component(.enforcementService, .ok), component(.networkFilter, .unavailable), component(.dnsProxy, .unavailable)],
            requirements: none
        )
        XCTAssertEqual(health.overall, .notEnforced)
    }
}

final class DependencyDiscoveryTests: XCTestCase {

    func testSubdomainOfAllowedDomainIsLikely() throws {
        let rules = [try DomainRule(rawPattern: "lectures.example.com", action: .allow)]
        let result = DependencyDiscovery.relatedAllowedDomain(for: "cdn.lectures.example.com", allowedRules: rules)
        XCTAssertEqual(result.domain, "lectures.example.com")
        XCTAssertEqual(result.confidence, .likely)
    }

    func testSameParentDomainIsPossibleNotLikely() throws {
        let rules = [try DomainRule(rawPattern: "lectures.example.com", action: .allow)]
        let result = DependencyDiscovery.relatedAllowedDomain(for: "cdn.example.com", allowedRules: rules)
        XCTAssertEqual(result.domain, "lectures.example.com")
        XCTAssertEqual(result.confidence, .possible)
        let explanation = DependencyDiscovery.makeSuggestion(
            host: "cdn.example.com", profileID: UUID(), sessionID: nil, allowedRules: rules, sourceApplication: "com.apple.Safari", now: Date(), existing: nil
        ).explanation
        XCTAssertTrue(explanation.contains("shares a parent domain"))
        XCTAssertTrue(explanation.contains("only if you recognise it"))
    }

    func testUnrelatedDomainIsUnknownAndIPsAreUnknown() throws {
        let rules = [try DomainRule(rawPattern: "example.com", action: .allow)]
        let result = DependencyDiscovery.relatedAllowedDomain(for: "tracker.other.org", allowedRules: rules)
        XCTAssertNil(result.domain)
        XCTAssertEqual(result.confidence, .unknown)
        let ip = DependencyDiscovery.relatedAllowedDomain(for: "203.0.113.7", allowedRules: rules)
        XCTAssertEqual(ip.confidence, .unknown)
    }

    func testSuggestionUpdateAggregatesCountsAndApplications() throws {
        let rules = [try DomainRule(rawPattern: "*.example.com", action: .allow)]
        let profileID = UUID()
        let sessionID = UUID()
        let t0 = utc("2026-01-05T09:00:00Z")
        let first = DependencyDiscovery.makeSuggestion(host: "api.example.com", profileID: profileID, sessionID: sessionID, allowedRules: rules, sourceApplication: "com.apple.Safari", now: t0, existing: nil)
        XCTAssertEqual(first.status, .pending)
        XCTAssertEqual(first.blockedCount, 1)
        let second = DependencyDiscovery.makeSuggestion(host: "api.example.com", profileID: profileID, sessionID: sessionID, allowedRules: rules, sourceApplication: "com.google.Chrome", now: t0.addingTimeInterval(30), existing: first)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.blockedCount, 2)
        XCTAssertEqual(second.sourceApplications, ["com.apple.Safari", "com.google.Chrome"])
        XCTAssertEqual(second.firstSeen, t0)
        XCTAssertEqual(second.lastSeen, t0.addingTimeInterval(30))
        XCTAssertEqual(second.status, .pending)
    }

    func testSuggestionForHostAllowedByWildcardIsLikely() throws {
        // api.example.com matches *.example.com, so it would only be blocked
        // by a higher-priority deny rule. Discovery can still attribute it.
        let rules = [try DomainRule(rawPattern: "*.example.com", action: .allow)]
        let result = DependencyDiscovery.relatedAllowedDomain(for: "api.example.com", allowedRules: rules)
        XCTAssertEqual(result.domain, "example.com")
        XCTAssertEqual(result.confidence, .likely)
    }
}
