import XCTest
@testable import FocusLockCore

final class DomainRulesTests: XCTestCase {

    func testExactRuleMatchesOnlyThatHost() throws {
        let rule = try DomainRule(rawPattern: "example.com", action: .allow)
        XCTAssertEqual(rule.kind, .exact)
        XCTAssertTrue(rule.matches(host: "example.com"))
        XCTAssertTrue(rule.matches(host: "EXAMPLE.COM."))
        XCTAssertFalse(rule.matches(host: "www.example.com"))
        XCTAssertFalse(rule.matches(host: "lectures.example.com"))
        XCTAssertFalse(rule.matches(host: "notexample.com"))
    }

    func testWildcardMatchesSubdomainsOnlyNotApex() throws {
        let rule = try DomainRule(rawPattern: "*.example.com", action: .allow)
        XCTAssertEqual(rule.kind, .wildcardSubdomains)
        XCTAssertEqual(rule.pattern, "example.com")
        XCTAssertEqual(rule.displayPattern, "*.example.com")
        XCTAssertTrue(rule.matches(host: "www.example.com"))
        XCTAssertTrue(rule.matches(host: "a.b.example.com"))
        XCTAssertFalse(rule.matches(host: "example.com"), "wildcard must not include the apex")
        XCTAssertFalse(rule.matches(host: "notexample.com"))
        XCTAssertFalse(rule.matches(host: "example.com.evil.test"))
    }

    func testDefaultDenyWhenNoRuleMatches() throws {
        let rules = [try DomainRule(rawPattern: "example.com", action: .allow)]
        let decision = PolicyEngine.decide(host: "news.example.org", rules: rules, now: Date())
        XCTAssertFalse(decision.allowed)
        XCTAssertTrue(decision.defaultDeny)
        XCTAssertEqual(decision.ruleDescription, "default deny")
    }

    func testAllowedRuleWinsAndReportsRule() throws {
        let rule = try DomainRule(rawPattern: "lectures.example.com", action: .allow, priority: 100, note: "Chemistry lectures")
        let decision = PolicyEngine.decide(host: "lectures.example.com", rules: [rule], now: Date())
        XCTAssertTrue(decision.allowed)
        XCTAssertEqual(decision.ruleID, rule.id)
        XCTAssertFalse(decision.defaultDeny)
        XCTAssertTrue(decision.reason.contains("Chemistry lectures"))
    }

    func testHigherPriorityDenyWinsOverBroadAllow() throws {
        let allow = try DomainRule(rawPattern: "*.example.com", action: .allow, priority: 100)
        let deny = try DomainRule(rawPattern: "ads.example.com", action: .deny, priority: 200)
        let decision = PolicyEngine.decide(host: "ads.example.com", rules: [allow, deny], now: Date())
        XCTAssertFalse(decision.allowed)
        XCTAssertEqual(decision.ruleID, deny.id)
        XCTAssertFalse(decision.defaultDeny)
    }

    func testMoreSpecificAllowWinsAtEqualPriority() throws {
        let wildcard = try DomainRule(rawPattern: "*.example.com", action: .allow, priority: 100)
        let exactDeny = try DomainRule(rawPattern: "www.example.com", action: .deny, priority: 100)
        let decision = PolicyEngine.decide(host: "www.example.com", rules: [wildcard, exactDeny], now: Date())
        XCTAssertFalse(decision.allowed, "exact host is more specific than a wildcard at equal priority")
    }

    func testDenyWinsTieWithinSameKindAndPriority() throws {
        let allow = try DomainRule(rawPattern: "example.com", action: .allow, priority: 100)
        let deny = try DomainRule(rawPattern: "example.com", action: .deny, priority: 100)
        let decision = PolicyEngine.decide(host: "example.com", rules: [allow, deny], now: Date())
        XCTAssertFalse(decision.allowed)
        XCTAssertEqual(decision.ruleID, deny.id)
    }

    func testTemporaryRuleExpires() throws {
        let now = utc("2026-01-10T10:00:00Z")
        let expires = now.addingTimeInterval(600)
        let rule = try DomainRule(rawPattern: "temporary.example.com", action: .allow, temporaryUntil: expires)
        XCTAssertTrue(PolicyEngine.decide(host: "temporary.example.com", rules: [rule], now: now).allowed)
        XCTAssertTrue(PolicyEngine.decide(host: "temporary.example.com", rules: [rule], now: expires.addingTimeInterval(-1)).allowed)
        XCTAssertFalse(PolicyEngine.decide(host: "temporary.example.com", rules: [rule], now: expires).allowed)
    }

    func testUnknownHostIsBlockedAndMarkedUnknown() {
        let rules = [try! DomainRule(rawPattern: "example.com", action: .allow)]
        for host in [nil, "", "   "] as [String?] {
            let decision = PolicyEngine.decide(host: host, rules: rules, now: Date())
            XCTAssertFalse(decision.allowed)
            XCTAssertTrue(decision.defaultDeny)
            XCTAssertEqual(decision.host, "")
            XCTAssertTrue(decision.reason.lowercased().contains("hostname unavailable"))
        }
    }

    func testIPAddressesAndPorts() throws {
        let ipRule = try DomainRule(rawPattern: "203.0.113.7", action: .allow)
        XCTAssertEqual(ipRule.kind, .exact)
        XCTAssertTrue(ipRule.matches(host: "203.0.113.7"))
        XCTAssertFalse(ipRule.matches(host: "203.0.113.8"))
        XCTAssertThrowsError(try DomainRule(rawPattern: "*.203.0.113.0")) { error in
            XCTAssertEqual(error as? DomainRuleError, .wildcardOnIPAddress)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "example.com:443")) { error in
            XCTAssertEqual(error as? DomainRuleError, .containsPort)
        }
        let v6 = try DomainRule(rawPattern: "2001:db8::1", action: .deny)
        XCTAssertTrue(v6.matches(host: "[2001:db8::1]"))
        XCTAssertFalse(v6.matches(host: "2001:db8::2"))
    }

    func testInvalidPatternsAreRejectedExplicitly() {
        XCTAssertThrowsError(try DomainRule(rawPattern: "https://example.com")) { error in
            XCTAssertEqual(error as? DomainRuleError, .containsSchemeOrPath)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "example.com/path")) { error in
            XCTAssertEqual(error as? DomainRuleError, .containsSchemeOrPath)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "exa mple.com")) { error in
            XCTAssertEqual(error as? DomainRuleError, .containsWhitespace)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "*example.com")) { error in
            XCTAssertEqual(error as? DomainRuleError, .wildcardNotLeftmost)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "*.com")) { error in
            XCTAssertEqual(error as? DomainRuleError, .wildcardNeedsParentDomain)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "a.*.example.com")) { error in
            XCTAssertEqual(error as? DomainRuleError, .wildcardNotLeftmost)
        }
        XCTAssertThrowsError(try DomainRule(rawPattern: "-bad.example.com"))
        XCTAssertThrowsError(try DomainRule(rawPattern: "a..example.com"))
        XCTAssertNoThrow(try DomainRule(rawPattern: "*.sub.example.co.uk", action: .allow))
    }

    func testApplicationPolicyDenyByDefaultWhenEnforced() {
        let allow = ApplicationRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari", action: .allow)
        let deny = ApplicationRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari", action: .deny)
        let allowed = PolicyEngine.decideApplication(bundleIdentifier: "com.apple.Safari", rules: [allow], enforceAllowlist: true)
        XCTAssertTrue(allowed.allowed)
        let unknown = PolicyEngine.decideApplication(bundleIdentifier: "com.google.Chrome", rules: [allow], enforceAllowlist: true)
        XCTAssertFalse(unknown.allowed)
        XCTAssertTrue(unknown.defaultDeny)
        let denied = PolicyEngine.decideApplication(bundleIdentifier: "com.apple.Safari", rules: [allow, deny], enforceAllowlist: true)
        XCTAssertFalse(denied.allowed, "deny wins over allow for the same application")
        let off = PolicyEngine.decideApplication(bundleIdentifier: "com.google.Chrome", rules: [], enforceAllowlist: false)
        XCTAssertTrue(off.allowed)
        let unidentified = PolicyEngine.decideApplication(bundleIdentifier: nil, rules: [allow], enforceAllowlist: true)
        XCTAssertFalse(unidentified.allowed)
    }
}
