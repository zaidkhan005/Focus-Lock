import XCTest
@testable import FocusLockCore

final class ServiceTests: XCTestCase {

    private var cleanupPaths: [String] = []

    override func tearDown() {
        for path in cleanupPaths { cleanupStore(path) }
        cleanupPaths = []
        super.tearDown()
    }

    private func makeService(wall: String = "2026-01-05T09:00:00Z") throws -> (FocusLockService, SimulatedClock, FocusLockStore) {
        let (store, path) = try makeTempStore()
        cleanupPaths.append(path)
        let clock = SimulatedClock(wall: utc(wall))
        return (FocusLockService(store: store, clock: clock), clock, store)
    }

    private func makeProfile(
        _ service: FocusLockService,
        name: String = "Chemistry Study",
        allowExceptions: Bool = false,
        enforceApps: Bool = false,
        appRules: [ApplicationRule] = [],
        env: StudyEnvironment? = nil
    ) throws -> Profile {
        let rules = [
            try DomainRule(rawPattern: "lectures.example.com", action: .allow, note: "Lectures"),
            try DomainRule(rawPattern: "*.cdn.example.com", action: .allow, note: "Course CDN")
        ]
        var profile = try service.createProfile(
            name: name,
            websiteRules: rules,
            applicationRules: appRules,
            enforceApplicationAllowlist: enforceApps,
            allowTemporaryExceptions: allowExceptions
        )
        if let env = env {
            profile.studyEnvironment = env
            profile = try service.updateProfile(profile)
        }
        return profile
    }

    // MARK: Strict session guards

    func testStrictSessionRejectsAllPolicyAndControlChanges() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        let holiday = Holiday(name: "h", start: clock.wallNow().addingTimeInterval(86_400), end: clock.wallNow().addingTimeInterval(90_000))
        try service.saveHoliday(holiday)
        let scheduleOverride = ScheduleOverride(name: "o", start: clock.wallNow().addingTimeInterval(86_400), end: clock.wallNow().addingTimeInterval(90_000), kind: .skip)
        try service.saveScheduleOverride(scheduleOverride)
        let session = try service.startSession(profileID: profile.id, duration: 3600)
        XCTAssertEqual(session.state, .active)

        clock.advance(seconds: 120)

        XCTAssertThrowsError(try service.updateProfile(profile)) { error in
            XCTAssertTrue(error is FocusLockError)
            if case FocusLockError.strictSessionActive(let remaining) = error {
                XCTAssertEqual(remaining, 3480, accuracy: 1)
            } else { XCTFail("wrong error: \(error)") }
        }
        XCTAssertThrowsError(try service.deleteProfile(id: profile.id))
        XCTAssertThrowsError(try service.addWebsiteRule(profileID: profile.id, rule: try DomainRule(rawPattern: "news.example.org", action: .allow)))
        XCTAssertThrowsError(try service.removeWebsiteRule(profileID: profile.id, ruleID: profile.websiteRules[0].id))
        XCTAssertThrowsError(try service.addApplicationRule(profileID: profile.id, rule: ApplicationRule(bundleIdentifier: "com.apple.Safari", action: .allow)))
        XCTAssertThrowsError(try service.saveDomainGroup(DomainGroup(name: "g")))
        XCTAssertThrowsError(try service.saveScheduleRule(ScheduleRule(name: "r", profileID: profile.id, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 30)))
        XCTAssertThrowsError(try service.saveHoliday(Holiday(name: "h", start: clock.wallNow(), end: clock.wallNow().addingTimeInterval(3600))))
        XCTAssertThrowsError(try service.deleteHoliday(id: holiday.id))
        XCTAssertThrowsError(try service.saveScheduleOverride(ScheduleOverride(name: "o", start: clock.wallNow(), end: clock.wallNow().addingTimeInterval(3600), kind: .skip)))
        XCTAssertThrowsError(try service.deleteScheduleOverride(id: scheduleOverride.id))
        XCTAssertThrowsError(try service.startSession(profileID: profile.id, duration: 600))
        XCTAssertThrowsError(try service.requestStopSession())
        XCTAssertThrowsError(try service.requestPauseSession())
        XCTAssertThrowsError(try service.requestShortenSession(by: 600))
        XCTAssertThrowsError(try service.requestProfileSwitch(to: profile.id))
        XCTAssertThrowsError(try service.deleteAllLogs())
        XCTAssertThrowsError(try service.importProfiles(from: Data("[]".utf8)))

        // The session is still active with the full remaining time.
        let snapshot = try XCTUnwrap(try service.activeSession())
        XCTAssertEqual(snapshot.remaining.remaining, 3480, accuracy: 1)

        // After the deadline everything opens again.
        clock.advance(seconds: 3481)
        _ = try service.refreshSession()
        XCTAssertNil(try service.activeSession())
        XCTAssertNoThrow(try service.updateProfile(profile))
    }

    func testPolicySnapshotIsFrozenDuringSession() throws {
        let (service, _, store) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)

        // Even a direct database edit of the profile cannot change the
        // running session: the session uses its own frozen snapshot.
        var edited = profile
        edited.websiteRules.append(try DomainRule(rawPattern: "news.example.org", action: .allow))
        try store.saveProfile(edited)

        let decision = try service.decideNetwork(host: "news.example.org")
        XCTAssertFalse(decision.allowed)
        XCTAssertTrue(decision.defaultDeny)

        let allowed = try service.decideNetwork(host: "lectures.example.com")
        XCTAssertTrue(allowed.allowed)
        let sub = try service.decideNetwork(host: "video.cdn.example.com")
        XCTAssertTrue(sub.allowed)
        let apex = try service.decideNetwork(host: "cdn.example.com")
        XCTAssertFalse(apex.allowed, "wildcard does not include the apex")
    }

    func testCompletedSessionIsReleasedAtDeadlineAndLogged() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 60)
        clock.advance(seconds: 61)
        let result = try service.refreshSession()
        guard case .completed(let record) = result else {
            XCTFail("expected completion, got \(result)")
            return
        }
        XCTAssertEqual(record.state, .completed)
        XCTAssertEqual(record.endReason, .deadlineReached)
        XCTAssertNil(try service.activeSession())
        let logs = try service.logs(filter: LogFilter(category: .session))
        XCTAssertTrue(logs.contains { $0.reason.contains("deadline was reached") })
        // Network is no longer filtered.
        let decision = try service.decideNetwork(host: "anything.example.org")
        XCTAssertTrue(decision.allowed)
    }

    // MARK: Network decisions and logging

    func testNetworkDecisionsAreLoggedWithProfileRuleAndMechanism() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        let session = try service.startSession(profileID: profile.id, duration: 3600)

        let allowed = try service.decideNetwork(host: "lectures.example.com", port: 443, appBundleID: "com.apple.Safari", mechanism: "content-filter")
        XCTAssertTrue(allowed.allowed)
        XCTAssertEqual(allowed.mechanism, "content-filter")

        let blocked = try service.decideNetwork(host: "news.example.org", port: 443, appBundleID: "com.apple.Safari", mechanism: "content-filter")
        XCTAssertFalse(blocked.allowed)
        XCTAssertTrue(blocked.defaultDeny)

        let entries = try service.logs(filter: LogFilter(category: .network))
        XCTAssertEqual(entries.count, 2)
        let blockedEntry = try XCTUnwrap(entries.first { $0.result == .blocked })
        XCTAssertEqual(blockedEntry.destination, "news.example.org")
        XCTAssertEqual(blockedEntry.profileID, profile.id)
        XCTAssertEqual(blockedEntry.profileName, "Chemistry Study")
        XCTAssertEqual(blockedEntry.sessionID, session.id)
        XCTAssertEqual(blockedEntry.mechanism, "content-filter")
        XCTAssertTrue(blockedEntry.reason.contains("Default deny"))
        XCTAssertEqual(blockedEntry.detail, "port 443, app com.apple.Safari")

        let allowedEntry = try XCTUnwrap(entries.first { $0.result == .allowed })
        XCTAssertEqual(allowedEntry.ruleID, profile.websiteRules[0].id)
        XCTAssertEqual(allowedEntry.profileID, profile.id)
    }

    func testUnknownHostnameIsBlockedAndLoggedAsUncertain() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)
        let decision = try service.decideNetwork(host: nil, appBundleID: "com.google.Chrome", mechanism: "content-filter")
        XCTAssertFalse(decision.allowed)
        XCTAssertTrue(decision.defaultDeny)
        let entry = try XCTUnwrap(try service.logs(filter: LogFilter(category: .network)).first)
        XCTAssertEqual(entry.destination, "(unknown host)")
        XCTAssertEqual(entry.result, .blocked)
        XCTAssertNotNil(entry.failureOrUncertainty)
        XCTAssertTrue(entry.reason.contains("Hostname unavailable"))
    }

    func testApplicationControlDecisions() throws {
        let (service, _, _) = try makeService()
        let safari = ApplicationRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari", action: .allow)
        let profile = try makeProfile(service, enforceApps: true, appRules: [safari])
        _ = try service.startSession(profileID: profile.id, duration: 3600)

        let allowed = try service.decideApplication(bundleIdentifier: "com.apple.Safari", displayName: "Safari", mechanism: "app-control")
        XCTAssertTrue(allowed.allowed)
        let blocked = try service.decideApplication(bundleIdentifier: "com.google.Chrome", displayName: "Google Chrome", mechanism: "app-control")
        XCTAssertFalse(blocked.allowed)
        let unknown = try service.decideApplication(bundleIdentifier: nil, mechanism: "app-control")
        XCTAssertFalse(unknown.allowed)

        // Network from a blocked application is blocked even to an allowed host.
        let flow = try service.decideNetwork(host: "lectures.example.com", appBundleID: "com.google.Chrome")
        XCTAssertFalse(flow.allowed)
        XCTAssertTrue(flow.reason.contains("not allowed"))

        let entries = try service.logs(filter: LogFilter(category: .application))
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.filter { $0.result == .blocked }.count, 2)
        let unknownEntry = try XCTUnwrap(entries.first { $0.destination == "(unknown application)" })
        XCTAssertNotNil(unknownEntry.failureOrUncertainty)
    }

    // MARK: Temporary exceptions

    func testTemporaryExceptionOnlyWhenProfileAllowsIt() throws {
        let (service, clock, _) = try makeService()
        let strict = try makeProfile(service, name: "Strict")
        _ = try service.startSession(profileID: strict.id, duration: 3600)
        XCTAssertThrowsError(try service.grantTemporaryException(host: "news.example.org")) { error in
            XCTAssertEqual(error as? FocusLockError, .temporaryExceptionsNotAllowed)
        }
        try service.emergencyRecovery(authorization: EmergencyAuthorization(authorizedBy: "test", method: "unit-test"), reason: "reset")

        let flexible = try makeProfile(service, name: "Flexible", allowExceptions: true)
        _ = try service.startSession(profileID: flexible.id, duration: 3600)
        XCTAssertFalse(try service.decideNetwork(host: "news.example.org").allowed)

        let exception = try service.grantTemporaryException(host: "news.example.org", until: clock.wallNow().addingTimeInterval(120))
        XCTAssertEqual(exception.host, "news.example.org")
        XCTAssertTrue(try service.decideNetwork(host: "news.example.org").allowed)
        XCTAssertEqual(try service.decideNetwork(host: "news.example.org").mechanism, "temporary-exception")
        XCTAssertFalse(try service.decideNetwork(host: "other.example.org").allowed)
        // Exception is exact-host only.
        XCTAssertFalse(try service.decideNetwork(host: "sub.news.example.org").allowed)

        clock.advance(seconds: 121)
        XCTAssertFalse(try service.decideNetwork(host: "news.example.org").allowed, "exception expired")

        // An exception cannot outlive the session.
        let late = try service.grantTemporaryException(host: "video.example.org", until: clock.wallNow().addingTimeInterval(999_999))
        let snapshot = try XCTUnwrap(try service.activeSession())
        let deadline = SessionClock.estimatedDeadline(for: snapshot.record, clock: clock)
        XCTAssertLessThanOrEqual(late.expiresAt.timeIntervalSince1970, deadline.timeIntervalSince1970 + 0.001)
        XCTAssertThrowsError(try service.grantTemporaryException(host: "*.example.org"))
    }

    func testBlockedPageInfo() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service, allowExceptions: false)
        _ = try service.startSession(profileID: profile.id, duration: 600)
        let info = try XCTUnwrap(try service.blockedPageInfo(forHost: "news.example.org"))
        XCTAssertEqual(info.domain, "news.example.org")
        XCTAssertEqual(info.profileName, "Chemistry Study")
        XCTAssertEqual(info.ruleDescription, "default deny")
        XCTAssertFalse(info.temporaryExceptionAllowed)
        XCTAssertEqual(info.remainingSeconds, 600, accuracy: 1)
        XCTAssertTrue(info.message.contains("does not allow temporary exceptions"))
        XCTAssertNil(try service.blockedPageInfo(forHost: "lectures.example.com"))
    }

    // MARK: Dependency discovery

    func testDependencySuggestionsAreNeverAutoApproved() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)

        let blocked = try service.decideNetwork(host: "cdn.lectures.example.com", appBundleID: "com.apple.Safari")
        XCTAssertFalse(blocked.allowed)
        _ = try service.decideNetwork(host: "cdn.lectures.example.com", appBundleID: "com.apple.Safari")
        let unrelated = try service.decideNetwork(host: "tracker.other.org", appBundleID: "com.apple.Safari")
        XCTAssertFalse(unrelated.allowed)

        let suggestions = try service.dependencySuggestions(status: .pending)
        XCTAssertEqual(suggestions.count, 2, "suggestions exist, but nothing is allowed yet")
        let related = try XCTUnwrap(suggestions.first { $0.host == "cdn.lectures.example.com" })
        XCTAssertEqual(related.confidence, .likely)
        XCTAssertEqual(related.relatedAllowedDomain, "lectures.example.com")
        XCTAssertEqual(related.blockedCount, 2)
        XCTAssertEqual(related.sourceApplications, ["com.apple.Safari"])
        XCTAssertTrue(related.explanation.contains("still blocked until you approve"))
        let other = try XCTUnwrap(suggestions.first { $0.host == "tracker.other.org" })
        XCTAssertEqual(other.confidence, .unknown)
        XCTAssertNil(other.relatedAllowedDomain)

        // The host is still blocked.
        XCTAssertFalse(try service.decideNetwork(host: "cdn.lectures.example.com").allowed)

        // Approving during the strict session is rejected.
        XCTAssertThrowsError(try service.approveDependency(id: related.id))

        // Rejecting is allowed at any time.
        let rejected = try service.rejectDependency(id: other.id)
        XCTAssertEqual(rejected.status, .rejected)
        clock.advance(seconds: 3601)
        _ = try service.refreshSession()

        // Approve after the session adds an exact allow rule to the profile.
        let approved = try service.approveDependency(id: related.id)
        XCTAssertEqual(approved.status, .approved)
        let updated = try XCTUnwrap(try service.profile(id: profile.id))
        XCTAssertTrue(updated.websiteRules.contains { $0.pattern == "cdn.lectures.example.com" && $0.kind == .exact && $0.action == .allow })

        // Rejected dependency does not come back.
        _ = try service.startSession(profileID: profile.id, duration: 600)
        let allowedNow = try service.decideNetwork(host: "cdn.lectures.example.com")
        XCTAssertTrue(allowedNow.allowed)
        _ = try service.decideNetwork(host: "cdn.lectures.example.com")
        XCTAssertEqual(try service.dependencySuggestions(status: .pending).count, 0)
        XCTAssertEqual(try service.dependencySuggestions(status: .rejected).count, 1)
    }

    func testExplicitDenyRuleDoesNotCreateDependencySuggestion() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.addWebsiteRule(profileID: profile.id, rule: try DomainRule(rawPattern: "*.example.org", action: .allow))
        _ = try service.addWebsiteRule(profileID: profile.id, rule: try DomainRule(rawPattern: "ads.example.org", action: .deny))
        _ = try service.startSession(profileID: profile.id, duration: 600)
        let decision = try service.decideNetwork(host: "ads.example.org")
        XCTAssertFalse(decision.allowed)
        XCTAssertFalse(decision.defaultDeny)
        XCTAssertTrue(try service.dependencySuggestions().isEmpty)
    }

    // MARK: Curiosity

    func testCuriosityCaptureSearchReviewAndExport() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        let session = try service.startSession(profileID: profile.id, duration: 3600)

        let first = try service.captureCuriosity(
            text: "Investigate a better way to visualise reaction mechanisms.",
            tags: ["chemistry", "project"],
            priority: .high
        )
        XCTAssertEqual(first.profileID, profile.id)
        XCTAssertEqual(first.sessionID, session.id)
        XCTAssertEqual(first.priority, .high)

        // Capturing does not change session state or policy.
        let snapshot = try XCTUnwrap(try service.activeSession())
        XCTAssertEqual(snapshot.remaining.remaining, 3600, accuracy: 1)

        _ = try service.captureCuriosity(text: "Read about orbital hybridisation", tags: ["reading"])
        XCTAssertThrowsError(try service.captureCuriosity(text: "   ")) { error in
            XCTAssertEqual(error as? FocusLockError, .curiosityTextEmpty)
        }
        XCTAssertEqual(try service.curiosity().count, 2)
        XCTAssertEqual(try service.curiosity(filter: CuriosityFilter(search: "reaction")).count, 1)
        XCTAssertEqual(try service.curiosity(filter: CuriosityFilter(tag: "READING")).count, 1)
        XCTAssertEqual(try service.curiosity(filter: CuriosityFilter(reviewed: false)).count, 2)

        let reviewed = try service.setCuriosityReviewed(id: first.id, reviewed: true)
        XCTAssertTrue(reviewed.reviewed)
        XCTAssertEqual(try service.curiosity(filter: CuriosityFilter(reviewed: true)).count, 1)

        let csv = CuriosityExporter.csv(items: try service.curiosity())
        XCTAssertTrue(csv.contains("reaction mechanisms"))
        let json = try CuriosityExporter.json(items: try service.curiosity())
        let decoded = try JSONDecoder().decode([[String: AnyCodableValue]].self, from: json)
        XCTAssertEqual(decoded.count, 2)

        try service.deleteCuriosity(id: first.id)
        XCTAssertEqual(try service.curiosity().count, 1)
    }

    // MARK: Logs

    func testLogExportAndDeletionGuards() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 60)
        _ = try service.decideNetwork(host: "blocked.example.org")
        _ = try service.decideNetwork(host: "lectures.example.com")

        let csv = try service.exportLogs(format: .csv)
        let csvText = String(decoding: csv, as: UTF8.self)
        XCTAssertTrue(csvText.hasPrefix("id,timestamp,category,destination,result,"))
        XCTAssertTrue(csvText.contains("blocked.example.org"))
        XCTAssertTrue(csvText.contains("lectures.example.com"))

        let json = try service.exportLogs(format: .json)
        let decoded = try JSONDecoder().decode([[String: AnyCodableValue]].self, from: json)
        XCTAssertEqual(decoded.count, try service.logs(limit: 10_000).count)

        XCTAssertThrowsError(try service.deleteAllLogs())
        XCTAssertThrowsError(try service.deleteLogs(before: clock.wallNow()))

        clock.advance(seconds: 61)
        _ = try service.refreshSession()
        try service.deleteAllLogs()
        XCTAssertEqual(try service.logs(limit: 10).count, 0)
    }

    func testLogFilteringBySearchResultAndCategory() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 600)
        _ = try service.decideNetwork(host: "news.example.org")
        _ = try service.decideNetwork(host: "lectures.example.com")
        _ = try service.captureCuriosity(text: "an idea")
        let blocked = try service.logs(filter: LogFilter(result: .blocked))
        XCTAssertTrue(blocked.allSatisfy { $0.result == .blocked })
        XCTAssertEqual(blocked.count, 1)
        XCTAssertEqual(try service.logs(filter: LogFilter(category: .curiosity)).count, 1)
        XCTAssertEqual(try service.logs(filter: LogFilter(search: "lectures.example")).count, 1)
        XCTAssertEqual(try service.logs(filter: LogFilter(category: .network, search: "Default deny")).count, 1)
    }

    // MARK: Recovery, restart and corruption

    func testSaveProfileCreatesUpdatesAndIsLockedDuringSession() throws {
        let (service, _, _) = try makeService()
        let rule = try DomainRule(rawPattern: "lectures.example.com", action: .allow)
        let appRule = ApplicationRule(bundleIdentifier: "com.apple.Safari", action: .allow)
        var draft = Profile(
            name: "  Physics  ",
            strictness: .maximumLock,
            websiteRules: [rule],
            enforceApplicationAllowlist: true,
            applicationRules: [appRule],
            breakPolicy: BreakPolicy(mode: .reminderEvery, intervalMinutes: 25, lengthMinutes: 5),
            defaultSessionMinutes: 90,
            allowTemporaryExceptions: true
        )
        let created = try service.saveProfile(draft)
        XCTAssertEqual(created.name, "Physics", "name is trimmed")
        XCTAssertEqual(created.id, draft.id)
        XCTAssertEqual(created.strictness, .maximumLock)
        XCTAssertEqual(created.websiteRules.count, 1)
        XCTAssertEqual(created.applicationRules.count, 1)
        XCTAssertEqual(created.breakPolicy.intervalMinutes, 25)
        XCTAssertEqual(created.defaultSessionMinutes, 90)
        XCTAssertEqual(try service.profiles().count, 1)

        // Saving the same id updates the profile.
        draft.name = "Physics 2"
        draft.websiteRules = []
        let updated = try service.saveProfile(draft)
        XCTAssertEqual(updated.name, "Physics 2")
        XCTAssertTrue(try XCTUnwrap(try service.profile(id: draft.id)).websiteRules.isEmpty)
        XCTAssertEqual(try service.profiles().count, 1)

        // An empty name is rejected.
        var empty = draft
        empty.id = UUID()
        empty.name = "   "
        XCTAssertThrowsError(try service.saveProfile(empty)) { error in
            XCTAssertEqual(error as? FocusLockError, .profileNameEmpty)
        }

        // A new profile cannot be created and an existing one cannot be
        // edited while a strict session is active.
        _ = try service.startSession(profileID: draft.id, duration: 3600)
        XCTAssertThrowsError(try service.saveProfile(empty))
        XCTAssertThrowsError(try service.saveProfile(draft)) { error in
            guard case FocusLockError.strictSessionActive = error else {
                XCTFail("expected strictSessionActive, got \(error)")
                return
            }
        }
    }

    /// The app and the daemon exchange profiles, schedule rules, holidays,
    /// overrides, dependency suggestions and curiosity items as JSON with
    /// `.secondsSince1970` dates. Each editor payload must survive that round
    /// trip unchanged.
    func testEditorPayloadsRoundTripWithDaemonDateStrategy() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        let holiday = Holiday(name: "Winter break", start: utc("2026-12-24T00:00:00Z"), end: utc("2027-01-02T00:00:00Z"))
        XCTAssertEqual(try decoder.decode(Holiday.self, from: try encoder.encode(holiday)), holiday)

        let override = ScheduleOverride(
            name: "Exam week",
            start: utc("2026-12-20T09:00:00Z"),
            end: utc("2026-12-20T11:00:00Z"),
            kind: .profile,
            profileID: UUID(),
            strictness: .maximumLock,
            priority: 200
        )
        XCTAssertEqual(try decoder.decode(ScheduleOverride.self, from: try encoder.encode(override)), override)

        let skipOverride = ScheduleOverride(
            name: "Trip",
            start: utc("2026-12-28T00:00:00Z"),
            end: utc("2026-12-29T00:00:00Z"),
            kind: .skip
        )
        XCTAssertEqual(try decoder.decode(ScheduleOverride.self, from: try encoder.encode(skipOverride)), skipOverride)

        let suggestion = DependencySuggestion(
            host: "cdn.lectures.example.com",
            profileID: UUID(),
            sessionID: UUID(),
            firstSeen: utc("2026-12-20T09:00:00Z"),
            lastSeen: utc("2026-12-20T09:05:00Z"),
            blockedCount: 3,
            sourceApplications: ["com.apple.Safari"],
            relatedAllowedDomain: "lectures.example.com",
            confidence: .likely,
            explanation: "May be needed by lectures.example.com. Still blocked until you approve."
        )
        let decodedSuggestion = try decoder.decode(DependencySuggestion.self, from: try encoder.encode(suggestion))
        XCTAssertEqual(decodedSuggestion, suggestion)
        XCTAssertEqual(decodedSuggestion.status, .pending)

        let exception = TemporaryException(
            host: "example.com",
            grantedAt: utc("2026-12-20T09:00:00Z"),
            expiresAt: utc("2026-12-20T10:00:00Z")
        )
        XCTAssertEqual(try decoder.decode(TemporaryException.self, from: try encoder.encode(exception)), exception)

        let blockedInfo = BlockedPageInfo(
            domain: "news.example.org",
            profileName: "Chemistry Study",
            ruleDescription: "default deny",
            remainingSeconds: 1234.5,
            temporaryExceptionAllowed: true,
            sessionID: UUID(),
            message: "“news.example.org” is blocked by your Chemistry Study profile."
        )
        XCTAssertEqual(try decoder.decode(BlockedPageInfo.self, from: try encoder.encode(blockedInfo)), blockedInfo)
    }

    func testRestartGapThatConsumesSessionIsLoggedAsPossibleClockAnomaly() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)
        clock.advance(seconds: 600)
        guard case .active = try service.refreshSession() else { XCTFail("should be active"); return }

        // Normal restart with a short offline gap: restart entry only, no anomaly.
        clock.restart(offline: 300, newBoot: "boot-2")
        guard case .active = try service.refreshSession() else { XCTFail("should resume"); return }
        XCTAssertFalse(try service.logs(filter: LogFilter(category: .system)).contains { $0.failureOrUncertainty?.contains("forward clock change") ?? false })
        XCTAssertTrue(try service.logs(filter: LogFilter(category: .system)).contains { $0.detail?.contains("300") ?? false })

        // A gap that is larger than the remaining time completes the session
        // and is flagged for review (a forward clock change while off cannot
        // be detected locally).
        clock.restart(offline: 5000, newBoot: "boot-3")
        guard case .completed = try service.refreshSession() else { XCTFail("should complete"); return }
        XCTAssertTrue(try service.logs(filter: LogFilter(category: .system)).contains {
            $0.result == .failure && ($0.failureOrUncertainty?.contains("Possible forward clock change while off") ?? false)
        })
    }

    func testEmergencyRecoveryEndsSessionAndIsLogged() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        let session = try service.startSession(profileID: profile.id, duration: 3600)
        let authorization = EmergencyAuthorization(authorizedBy: "admin", method: "unit-test")
        try service.emergencyRecovery(authorization: authorization, reason: "System repair needed")
        XCTAssertNil(try service.activeSession())
        let history = try service.completedSessions()
        XCTAssertEqual(history.first?.id, session.id)
        XCTAssertEqual(history.first?.state, .endedByRecovery)
        let recoveryLogs = try service.logs(filter: LogFilter(category: .recovery))
        XCTAssertEqual(recoveryLogs.count, 1)
        XCTAssertTrue(recoveryLogs[0].detail?.contains("System repair needed") ?? false)
        XCTAssertThrowsError(try service.emergencyRecovery(authorization: authorization, reason: "again")) { error in
            XCTAssertEqual(error as? FocusLockError, .noActiveSession)
        }
    }

    func testRestartRecoveryThroughService() throws {
        let (service, clock, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)
        clock.advance(seconds: 600)
        guard case .active = try service.refreshSession() else { XCTFail("should be active"); return }

        // Restart with 300 seconds offline.
        clock.restart(offline: 300, newBoot: "boot-2")
        let result = try service.refreshSession()
        guard case .active(let snapshot) = result else { XCTFail("should resume"); return }
        XCTAssertEqual(snapshot.remaining.remaining, 2700, accuracy: 1)
        XCTAssertEqual(snapshot.record.bootID, "boot-2")
        XCTAssertTrue(try service.logs(filter: LogFilter(category: .system)).contains { $0.reason.contains("restored after restart") })
        // Still locked: policy edits are rejected.
        XCTAssertThrowsError(try service.updateProfile(profile))
        // Still enforcing: blocked host stays blocked.
        XCTAssertFalse(try service.decideNetwork(host: "news.example.org").allowed)

        // Session expires while offline and completes on next start.
        clock.restart(offline: 5000, newBoot: "boot-3")
        let after = try service.refreshSession()
        guard case .completed(let record) = after else { XCTFail("should complete after long offline gap"); return }
        XCTAssertEqual(record.state, .completed)
        XCTAssertNil(try service.activeSession())
    }

    func testCorruptPrimaryCopyRecoversFromMirror() throws {
        let (service, _, store) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)
        try store.database.execute("UPDATE active_session SET data = X'00FF00' WHERE slot = 1;")
        let snapshot = try XCTUnwrap(try service.activeSession())
        XCTAssertEqual(snapshot.remaining.remaining, 3600, accuracy: 1)
        XCTAssertTrue(try service.logs(filter: LogFilter(category: .recovery)).contains { $0.detail?.contains("mirror copy") ?? false })
    }

    func testCorruptBothCopiesFailsClosed() throws {
        let (service, clock, store) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 3600)
        try store.database.execute("UPDATE active_session SET data = X'00' WHERE slot = 1;")
        try store.database.execute("UPDATE active_session_backup SET data = X'00' WHERE slot = 1;")

        XCTAssertThrowsError(try service.activeSession()) { error in
            XCTAssertEqual(error as? FocusLockError, .sessionStateCorrupt)
        }
        // Fail closed: no new session, no policy edits, no release.
        XCTAssertThrowsError(try service.startSession(profileID: profile.id, duration: 60)) { error in
            XCTAssertEqual(error as? FocusLockError, .sessionStateCorrupt)
        }
        XCTAssertThrowsError(try service.updateProfile(profile))
        // A corrupt state cannot be bypassed by waiting.
        clock.advance(seconds: 7200)
        XCTAssertThrowsError(try service.activeSession())
        // The decision path refuses to claim no session is active.
        XCTAssertThrowsError(try service.decideNetwork(host: "news.example.org"))

        // Only administrator emergency recovery clears it, and that is logged.
        try service.emergencyRecovery(authorization: EmergencyAuthorization(authorizedBy: "admin", method: "unit-test"), reason: "repair")
        XCTAssertNil(try service.activeSession())
        XCTAssertTrue(try service.logs(filter: LogFilter(category: .recovery)).contains { $0.reason.contains("Corrupt session state cleared") })
    }

    func testCorruptChainAlsoBlocksDecideApplication() throws {
        let (service, _, store) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 600)
        try store.database.execute("UPDATE active_session SET data = X'00' WHERE slot = 1;")
        try store.database.execute("UPDATE active_session_backup SET data = X'00' WHERE slot = 1;")
        XCTAssertThrowsError(try service.decideApplication(bundleIdentifier: "com.apple.Safari"))
    }

    // MARK: Schedule integration

    func testScheduledSessionStartsAndSurvivesRestart() throws {
        let (service, clock, _) = try makeService(wall: "2026-01-05T09:10:00Z") // Monday
        let profile = try makeProfile(service)
        let rule = ScheduleRule(
            name: "Monday morning",
            profileID: profile.id,
            weekdays: [.monday],
            start: LocalTime(hour: 9, minute: 0),
            durationMinutes: 60,
            timeZoneIdentifier: "UTC"
        )
        try service.saveScheduleRule(rule)

        let record = try XCTUnwrap(try service.applySchedule())
        XCTAssertTrue(record.scheduled)
        XCTAssertEqual(record.profileID, profile.id)
        XCTAssertEqual(record.initialDuration, 3000, accuracy: 1, "session runs until the end of the scheduled window")
        XCTAssertEqual(record.policy.profileName, "Chemistry Study")

        // Applying again does not restart or extend the timer.
        clock.advance(seconds: 100)
        let again = try XCTUnwrap(try service.applySchedule())
        XCTAssertEqual(again.id, record.id)

        // Restart 200s offline: remaining = 3000 - 100 - 200 = 2700.
        clock.restart(offline: 200, newBoot: "boot-2")
        guard case .active(let snapshot) = try service.refreshSession() else { XCTFail("should resume"); return }
        XCTAssertEqual(snapshot.remaining.remaining, 2700, accuracy: 1)

        // After the window end, the session completes and no new one starts.
        clock.advance(seconds: 2701)
        _ = try service.refreshSession()
        XCTAssertNil(try service.applySchedule())
    }

    func testScheduledRuleSkipsOnHolidayAndOverride() throws {
        let (service, _, _) = try makeService(wall: "2026-01-05T09:10:00Z")
        let profile = try makeProfile(service)
        let rule = ScheduleRule(name: "Daily", profileID: profile.id, weekdays: Set(Weekday.allCases), start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "UTC")
        try service.saveScheduleRule(rule)
        try service.saveHoliday(Holiday(name: "Holiday", start: utc("2026-01-05T00:00:00Z"), end: utc("2026-01-06T00:00:00Z")))
        XCTAssertNil(try service.applySchedule())
        try service.saveScheduleOverride(ScheduleOverride(name: "Exam", start: utc("2026-01-06T09:00:00Z"), end: utc("2026-01-06T10:30:00Z"), kind: .profile, profileID: profile.id))
        XCTAssertEqual(try service.activeScheduledWindow(), nil, "09:10 is not inside the exam override")
        XCTAssertEqual(try service.upcomingWindows().first?.name, "Exam")
    }

    // MARK: Health

    func testHealthIsDerivedFromRealChecks() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        _ = try service.startSession(profileID: profile.id, duration: 600)

        // No checks recorded -> never reports success.
        XCTAssertEqual(try service.enforcementHealth().overall, .serviceUnavailable)

        let now = Date()
        func good(_ component: EnforcementComponent) -> ComponentHealth {
            ComponentHealth(component: component, status: .ok, detail: "checked", checkedAt: now)
        }
        try service.saveHealthComponents([
            good(.enforcementService), good(.networkFilter), good(.dnsProxy), good(.deadlineRecovery),
            ComponentHealth(component: .applicationControl, status: .notApplicable, detail: "not required", checkedAt: now),
            ComponentHealth(component: .accountSetup, status: .notApplicable, detail: "Standard Strict", checkedAt: now)
        ])
        let full = try service.enforcementHealth()
        XCTAssertEqual(full.overall, .fullyEnforced)
        XCTAssertEqual(full.missingProtections.count, 0)
        XCTAssertTrue(full.activeProtections.contains { $0.contains("Network filter") })

        // DNS proxy down but network filter up: partially enforced.
        try service.saveHealthComponents([
            good(.enforcementService),
            ComponentHealth(component: .networkFilter, status: .ok, detail: "active", checkedAt: now),
            ComponentHealth(component: .dnsProxy, status: .unavailable, detail: "DNS proxy not running", checkedAt: now),
            good(.deadlineRecovery),
            ComponentHealth(component: .applicationControl, status: .notApplicable, detail: "not required", checkedAt: now),
            ComponentHealth(component: .accountSetup, status: .notApplicable, detail: "Standard Strict", checkedAt: now)
        ])
        let partial = try service.enforcementHealth()
        XCTAssertEqual(partial.overall, .partiallyEnforced)
        XCTAssertTrue(partial.missingProtections.contains { $0.contains("DNS proxy") })
        XCTAssertTrue(partial.activeProtections.contains { $0.contains("Network filter") })

        // Both network mechanisms down: network filtering unavailable.
        try service.saveHealthComponents([
            good(.enforcementService),
            ComponentHealth(component: .networkFilter, status: .unavailable, detail: "system extension not enabled", checkedAt: now),
            ComponentHealth(component: .dnsProxy, status: .unavailable, detail: "not running", checkedAt: now),
            good(.deadlineRecovery),
            ComponentHealth(component: .applicationControl, status: .notApplicable, detail: "not required", checkedAt: now),
            ComponentHealth(component: .accountSetup, status: .notApplicable, detail: "Standard Strict", checkedAt: now)
        ])
        XCTAssertEqual(try service.enforcementHealth().overall, .networkFilteringUnavailable)

        // Application allowlist required but app control unavailable.
        try service.saveHealthComponents([
            good(.enforcementService), good(.networkFilter), good(.dnsProxy), good(.deadlineRecovery),
            ComponentHealth(component: .applicationControl, status: .permissionRequired, detail: "needs approval", checkedAt: now),
            ComponentHealth(component: .accountSetup, status: .notApplicable, detail: "Standard Strict", checkedAt: now)
        ])
        do {
            let profileWithApps = try makeProfile(service, name: "Apps", enforceApps: true, appRules: [ApplicationRule(bundleIdentifier: "com.apple.Safari", action: .allow)])
            try service.emergencyRecovery(authorization: EmergencyAuthorization(authorizedBy: "test", method: "unit-test"), reason: "next case")
            _ = try service.startSession(profileID: profileWithApps.id, duration: 600)
            let health = try service.enforcementHealth()
            XCTAssertEqual(health.overall, .applicationControlUnavailable)
            XCTAssertTrue(health.missingProtections.contains { $0.contains("Application control") })
        }
    }

    // MARK: Study environment

    func testStudyEnvironmentPlanOpensOnlyAllowedExistingItems() throws {
        let (service, _, _) = try makeService()
        let fm = FileManager.default
        let existing = fm.temporaryDirectory.appendingPathComponent("focuslock-material-\(UUID().uuidString).pdf").path
        _ = fm.createFile(atPath: existing, contents: Data("pdf".utf8))
        defer { try? fm.removeItem(atPath: existing) }
        let missing = fm.temporaryDirectory.appendingPathComponent("focuslock-missing-\(UUID().uuidString).pdf").path

        let env = StudyEnvironment(
            name: "Chemistry desk",
            applicationBundleIdentifiers: ["com.apple.Safari", "com.google.Chrome"],
            localFilePaths: [existing, missing],
            lectureURLs: [
                URL(string: "https://lectures.example.com/week1")!,
                URL(string: "https://video.stream.example.org/lecture")!
            ]
        )
        let safari = ApplicationRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari", action: .allow)
        let profile = try makeProfile(service, enforceApps: true, appRules: [safari], env: env)
        _ = try service.startSession(profileID: profile.id, duration: 600)

        let plan = try service.studyEnvironmentPlan()
        XCTAssertEqual(plan.name, "Chemistry desk")
        XCTAssertEqual(plan.applicationsToOpen, ["com.apple.Safari"])
        XCTAssertEqual(plan.filesToOpen, [existing])
        XCTAssertEqual(plan.urlsToOpen.map { $0.host }, ["lectures.example.com"])
        XCTAssertEqual(plan.skippedItems.count, 3)
        XCTAssertTrue(plan.skippedItems.contains { $0.contains("com.google.Chrome") })
        XCTAssertTrue(plan.skippedItems.contains { $0.contains(missing) })
        XCTAssertTrue(plan.skippedItems.contains { $0.contains("video.stream.example.org") })
    }

    func testStudyEnvironmentPlanWithoutEnvironmentThrows() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service)
        XCTAssertThrowsError(try service.studyEnvironmentPlan(profileID: profile.id)) { error in
            XCTAssertEqual(error as? FocusLockError, .studyEnvironmentUnavailable)
        }
    }

    // MARK: Import / export

    func testProfileExportAndImport() throws {
        let (service, _, _) = try makeService()
        let profile = try makeProfile(service, allowExceptions: true)
        let data = try service.exportProfiles()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("Chemistry Study"))

        let (other, _, _) = try makeService(wall: "2026-02-01T09:00:00Z")
        let count = try other.importProfiles(from: data)
        XCTAssertEqual(count, 1)
        let imported = try XCTUnwrap(try other.profiles().first)
        XCTAssertEqual(imported.name, "Chemistry Study")
        XCTAssertEqual(imported.websiteRules.count, profile.websiteRules.count)
        XCTAssertTrue(imported.allowTemporaryExceptions)
        XCTAssertThrowsError(try other.importProfiles(from: Data("not json".utf8))) { error in
            if case FocusLockError.importFailed = error {} else { XCTFail("wrong error \(error)") }
        }
    }
}

/// Minimal JSON value for test assertions without typed models.
enum AnyCodableValue: Decodable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AnyCodableValue])
    case array([AnyCodableValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([String: AnyCodableValue].self) { self = .object(value); return }
        if let value = try? container.decode([AnyCodableValue].self) { self = .array(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "unsupported JSON")
    }
}
