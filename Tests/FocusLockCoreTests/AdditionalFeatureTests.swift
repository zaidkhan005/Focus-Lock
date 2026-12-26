import XCTest
@testable import FocusLockCore

/// Tests for the pure helpers added for break notifications, launch
/// prevention and the local block page. None of these touches macOS only
/// APIs; the macOS glue is compiled in CI and tested on a Mac.
final class AdditionalFeatureTests: XCTestCase {

    // MARK: Break reminder times

    func testReminderTimesAreOrderedAndBoundedByDeadline() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = start.addingTimeInterval(3_600)
        let policy = BreakPolicy(mode: .reminderEvery, intervalMinutes: 25, lengthMinutes: 5)
        let now = start.addingTimeInterval(600)

        let times = BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: policy, now: now)
        XCTAssertEqual(times.count, 2)
        XCTAssertEqual(times[0], start.addingTimeInterval(1_500))
        XCTAssertEqual(times[1], start.addingTimeInterval(3_000))
        XCTAssertTrue(times.allSatisfy { $0 > now && $0 <= deadline })

        // The limit caps the list; the first entries stay the same.
        let limited = BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: policy, now: now, limit: 1)
        XCTAssertEqual(limited, [start.addingTimeInterval(1_500)])
        XCTAssertTrue(BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: policy, now: now, limit: 0).isEmpty)
    }

    func testReminderTimesMatchNextReminderAndStopAtDeadline() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = start.addingTimeInterval(3_000)
        let policy = BreakPolicy(mode: .reminderEvery, intervalMinutes: 25, lengthMinutes: 5)
        let now = start.addingTimeInterval(100)

        let times = BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: policy, now: now)
        XCTAssertEqual(times, [start.addingTimeInterval(1_500), start.addingTimeInterval(3_000)])
        XCTAssertEqual(times.first, BreakReminder.nextReminder(startedAt: start, deadline: deadline, policy: policy, now: now))

        // No reminders for disabled policies or after the deadline.
        XCTAssertTrue(BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: .none, now: now).isEmpty)
        XCTAssertTrue(BreakReminder.reminderTimes(startedAt: start, deadline: deadline, policy: policy, now: deadline.addingTimeInterval(1)).isEmpty)
        XCTAssertTrue(BreakReminder.reminderTimes(startedAt: deadline, deadline: deadline, policy: policy, now: start).isEmpty)
    }

    func testSnapshotCarriesNotificationsPreference() {
        var profile = Profile(name: "Study", notificationsEnabled: false)
        profile.breakPolicy = BreakPolicy(mode: .reminderEvery, intervalMinutes: 30, lengthMinutes: 5)
        let snapshot = PolicySnapshot(profile: profile, groups: [], now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(snapshot.notificationsEnabled, false)

        // Old snapshots without the key still decode; nil means "allowed".
        let json = """
        {"profileID":"\(UUID().uuidString)","profileName":"Old","strictness":"standardStrict","websiteRules":[],"enforceApplicationAllowlist":false,"applicationRules":[],"allowTemporaryExceptions":false,"loggingEnabled":true,"breakPolicy":{"mode":"none"},"capturedAt":0}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try? decoder.decode(PolicySnapshot.self, from: Data(json.utf8))
        XCTAssertNotNil(decoded)
        XCTAssertNil(decoded?.notificationsEnabled)
    }

    // MARK: Application bundle helpers

    private func makeBundle(_ identifier: String?) throws -> (bundle: URL, executable: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("focuslock-app-\(UUID().uuidString)", isDirectory: true)
        let bundle = root.appendingPathComponent("Demo.app", isDirectory: true)
        let macOS = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        if let identifier = identifier {
            let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Demo"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (bundle, macOS.appendingPathComponent("Demo").path)
    }

    func testBundlePathAndIdentifierFromExecutablePath() throws {
        let (bundle, executable) = try makeBundle("com.example.demo")
        XCTAssertEqual(ApplicationBundle.bundlePath(forExecutablePath: executable), bundle.path)
        XCTAssertEqual(ApplicationBundle.bundleIdentifier(forExecutablePath: executable), "com.example.demo")
        XCTAssertEqual(ApplicationBundle.bundleIdentifier(bundlePath: bundle.path), "com.example.demo")

        // Not inside an app bundle.
        XCTAssertNil(ApplicationBundle.bundlePath(forExecutablePath: "/usr/bin/tool"))
        XCTAssertNil(ApplicationBundle.bundleIdentifier(forExecutablePath: "/usr/bin/tool"))
        // Relative paths are not bundles.
        XCTAssertNil(ApplicationBundle.bundlePath(forExecutablePath: "Demo.app/Contents/MacOS/Demo"))
        // Missing Info.plist or identifier.
        let (noIdentifier, otherExecutable) = try makeBundle(nil)
        XCTAssertNil(ApplicationBundle.bundleIdentifier(forExecutablePath: otherExecutable))
        XCTAssertEqual(ApplicationBundle.bundlePath(forExecutablePath: otherExecutable), noIdentifier.path)
    }

    func testOnlyApplicationsFolderBundlesAreLaunchPreventionTargets() {
        XCTAssertTrue(ApplicationBundle.isUserFacingApplication(executablePath: "/Applications/Safari.app/Contents/MacOS/Safari"))
        XCTAssertTrue(ApplicationBundle.isUserFacingApplication(executablePath: "/System/Applications/Mail.app/Contents/MacOS/Mail"))
        XCTAssertTrue(ApplicationBundle.isUserFacingApplication(executablePath: "/Users/me/Applications/Tool.app/Contents/MacOS/Tool"))
        XCTAssertFalse(ApplicationBundle.isUserFacingApplication(executablePath: "/Library/Application Support/FocusLock/FocusLockDaemon"))
        XCTAssertFalse(ApplicationBundle.isUserFacingApplication(executablePath: "/usr/bin/zsh"))
        XCTAssertFalse(ApplicationBundle.isUserFacingApplication(executablePath: "/Applications/Safari.app"))
    }

    // MARK: Update version comparison

    func testVersionComparisonRequiresAStrictlyNewerCandidate() {
        XCTAssertEqual(AppVersion.compare("0.2.0", "0.1.0"), 1)
        XCTAssertEqual(AppVersion.compare("0.1.0", "0.1.0"), 0)
        XCTAssertEqual(AppVersion.compare("0.1.0", "0.1.1"), -1)
        XCTAssertEqual(AppVersion.compare("0.10.0", "0.9.9"), 1)
        XCTAssertEqual(AppVersion.compare("1.0", "1.0.0"), 0)

        XCTAssertTrue(AppVersion.isNewer(candidateShortVersion: "0.2.0", candidateBuild: 2, currentShortVersion: "0.1.0", currentBuild: 1))
        XCTAssertFalse(AppVersion.isNewer(candidateShortVersion: "0.1.0", candidateBuild: 1, currentShortVersion: "0.1.0", currentBuild: 1))
        XCTAssertFalse(AppVersion.isNewer(candidateShortVersion: "0.1.0", candidateBuild: 3, currentShortVersion: "0.2.0", currentBuild: 1))
        XCTAssertTrue(AppVersion.isNewer(candidateShortVersion: "0.1.0", candidateBuild: 2, currentShortVersion: "0.1.0", currentBuild: 1))
        XCTAssertFalse(AppVersion.isNewer(candidateShortVersion: nil, candidateBuild: nil, currentShortVersion: "0.1.0", currentBuild: 1))
        XCTAssertTrue(AppVersion.isNewer(candidateShortVersion: nil, candidateBuild: 5, currentShortVersion: nil, currentBuild: 4))
    }

    // MARK: Application control safety rules

    func testShellAndFocusLockProcessesAreNeverTargeted() {
        // Bundle ids of shell/login processes and FOCUS LOCK itself.
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.apple.finder", executablePath: nil))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "COM.APPLE.DOCK", executablePath: nil))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.apple.loginwindow", executablePath: nil))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.focuslock.app", executablePath: "/Applications/FOCUS LOCK.app/Contents/MacOS/FocusLockApp"))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.focuslock.app.filter", executablePath: nil))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.focuslock.app.dnsproxy", executablePath: nil))

        // Executables under macOS system locations are protected by path.
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: nil, executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.example.agent", executablePath: "/usr/libexec/example-agent"))
        XCTAssertTrue(ApplicationControlPolicy.isProtected(bundleIdentifier: nil, executablePath: "/bin/sh"))

        // Normal user applications stay controllable, including Safari, so a
        // profile can block distracting apps. The content filter still
        // blocks websites if an app is allowed.
        XCTAssertFalse(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.apple.Safari", executablePath: "/System/Applications/Safari.app/Contents/MacOS/Safari"))
        XCTAssertFalse(ApplicationControlPolicy.isProtected(bundleIdentifier: "ru.keepcoder.Telegram", executablePath: "/Applications/Telegram.app/Contents/MacOS/Telegram"))
        XCTAssertFalse(ApplicationControlPolicy.isProtected(bundleIdentifier: "com.example.student", executablePath: "/Users/me/Applications/Study.app/Contents/MacOS/Study"))
        XCTAssertFalse(ApplicationControlPolicy.isProtected(bundleIdentifier: nil, executablePath: nil))
        XCTAssertFalse(ApplicationControlPolicy.isProtected(bundleIdentifier: "", executablePath: ""))
    }

    // MARK: Local block page

    private func info(allowedException: Bool) -> BlockedPageInfo {
        BlockedPageInfo(
            domain: "news.example.org",
            profileName: "Chemistry <Study>",
            ruleDescription: "default deny",
            remainingSeconds: 3_725,
            temporaryExceptionAllowed: allowedException,
            sessionID: UUID(),
            message: "“news.example.org” is blocked by your profile."
        )
    }

    func testBlockPageShowsSessionDetailsAndEscapesInput() {
        let html = BlockPageHTML.render(host: "news.example.org", info: info(allowedException: true))
        XCTAssertTrue(html.contains("news.example.org"))
        XCTAssertTrue(html.contains("Chemistry &lt;Study&gt;"), "profile name is escaped")
        XCTAssertTrue(html.contains("default deny"))
        XCTAssertTrue(html.contains("1h 02m 05s"))
        XCTAssertTrue(html.contains("Temporary exception…"))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("http://"))
        XCTAssertFalse(html.contains("https://"))
        XCTAssertFalse(html.contains("<form"))
        XCTAssertTrue(html.contains("never shortens the session"))

        let noException = BlockPageHTML.render(host: "news.example.org", info: info(allowedException: false))
        XCTAssertTrue(noException.contains("does not allow temporary exceptions"))
        XCTAssertFalse(noException.contains("Dashboard → “Temporary exception…”"))

        // Host input in the query string is escaped in the generic page.
        let generic = BlockPageHTML.render(host: "<img src=x onerror=alert(1)>", info: nil)
        XCTAssertTrue(generic.contains("&lt;img src=x onerror=alert(1)&gt;"))
        XCTAssertFalse(generic.contains("<img"))
        XCTAssertTrue(generic.contains("is not blocked"))
        XCTAssertTrue(generic.contains("127.0.0.1"))
    }

    func testBlockPageSecurityPolicyAndRemainingText() {
        XCTAssertTrue(BlockPageHTML.contentSecurityPolicy.contains("default-src 'none'"))
        XCTAssertTrue(BlockPageHTML.contentSecurityPolicy.contains("form-action 'none'"))
        XCTAssertEqual(BlockPageHTML.remainingText(0), "00m 00s")
        XCTAssertEqual(BlockPageHTML.remainingText(59), "00m 59s")
        XCTAssertEqual(BlockPageHTML.remainingText(60), "01m 00s")
        XCTAssertEqual(BlockPageHTML.remainingText(3_600), "1h 00m 00s")
        XCTAssertEqual(BlockPageHTML.escape("&<>\"'"), "&amp;&lt;&gt;&quot;&#39;")
    }
}
