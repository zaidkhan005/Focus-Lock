import Foundation
import FocusLockCore

#if os(macOS)
import Darwin
#else
import Glibc
#endif

// focuslock-cli: a local command-line client for FocusLockCore. The macOS app
// and the privileged daemon use the same core. This client is useful for
// development, tests on any host and headless management of the local store.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

func printLine(_ text: String = "") {
    print(text)
}

func iso(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

func durationString(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds).rounded(.up))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 { return "\(hours)h \(minutes)m \(secs)s" }
    if minutes > 0 { return "\(minutes)m \(secs)s" }
    return "\(secs)s"
}

func defaultDatabasePath() -> String {
    if let env = ProcessInfo.processInfo.environment["FOCUSLOCK_DB"], !env.isEmpty {
        return env
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    #if os(macOS)
    return home.appendingPathComponent("Library/Application Support/FocusLock/focuslock.sqlite").path
    #else
    return home.appendingPathComponent(".focuslock/focuslock.sqlite").path
    #endif
}

struct ParsedArgs {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []
}

let valueOptions: Set<String> = [
    "--db", "--strictness", "--action", "--priority", "--note", "--name", "--minutes",
    "--days", "--start", "--tz", "--tag", "--search", "--category", "--result", "--limit",
    "--out", "--admin", "--reason", "--from", "--to", "--profile", "--app", "--port"
]

func parse(_ raw: [String]) -> ParsedArgs {
    var parsed = ParsedArgs()
    var index = 0
    while index < raw.count {
        let arg = raw[index]
        if arg.hasPrefix("--") {
            if valueOptions.contains(arg) {
                guard index + 1 < raw.count else { fail("option \(arg) needs a value") }
                parsed.options[arg] = raw[index + 1]
                index += 2
                continue
            }
            parsed.flags.insert(arg)
            index += 1
        } else {
            parsed.positional.append(arg)
            index += 1
        }
    }
    return parsed
}

func requireOption(_ parsed: ParsedArgs, _ name: String) -> String {
    guard let value = parsed.options[name], !value.isEmpty else { fail("missing \(name)") }
    return value
}

func parseDate(_ value: String) -> Date? {
    let isoFormatter = ISO8601DateFormatter()
    isoFormatter.formatOptions = [.withInternetDateTime]
    if let date = isoFormatter.date(from: value) { return date }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: value)
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else {
    printLine("""
    focuslock-cli — local client for FOCUS LOCK

    Usage: focuslock-cli [--db PATH] <command> [options]

    Commands:
      status                              Dashboard summary
      profile list
      profile create NAME [--strictness standardStrict|maximumLock] [--allow-exceptions] [--app-control]
      profile show ID | delete ID
      rule add PROFILE_ID PATTERN [--action allow|deny] [--priority N] [--note TEXT]
      rule list PROFILE_ID
      rule remove PROFILE_ID RULE_ID
      app add PROFILE_ID BUNDLE_ID [--name NAME] [--action allow|deny]
      check HOST [--app BUNDLE]          Evaluate the current policy (active session first)
      session start PROFILE_ID --minutes N
      session status
      session checkpoint
      session stop                       Always refused during a strict session
      session recover --admin NAME --reason TEXT
      session history
      schedule add PROFILE_ID --name NAME --days mon,tue --start HH:MM --minutes N [--tz ID] [--priority N]
      schedule list | delete ID | upcoming | apply
      holiday add NAME --from ISO8601 --to ISO8601 | holiday list
      override add NAME --from ISO8601 --to ISO8601 --kind skip|profile [--profile ID]
      curiosity add TEXT [--tag TAG] [--priority low|normal|high]
      curiosity list [--search TEXT] | export csv|json [--out PATH] | review ID | delete ID
      dependency list [--status pending|approved|rejected]
      dependency approve ID | reject ID
      logs [--category C] [--result R] [--search TEXT] [--limit N]
      logs export csv|json [--out PATH]
      logs delete-all
      health                              Enforcement health from recorded checks
      study-plan [PROFILE_ID]
      doctor                              Storage integrity and counts
    """)
    exit(0)
}

var globalArgs = arguments
var dbPath = defaultDatabasePath()
if let index = globalArgs.firstIndex(of: "--db"), index + 1 < globalArgs.count {
    dbPath = globalArgs[index + 1]
    globalArgs.removeSubrange(index...(index + 1))
}

guard let command = globalArgs.first else { fail("missing command") }
let rest = Array(globalArgs.dropFirst())

let directory = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

let store: FocusLockStore
do {
    store = try FocusLockStore(path: dbPath)
} catch {
    fail("cannot open database at \(dbPath): \(error.localizedDescription)")
}
let service = FocusLockService(store: store)
let parsed = parse(rest)

func run() throws {
    switch command {

    // MARK: status

    case "status":
        printLine("FOCUS LOCK — local status")
        printLine("Database: \(dbPath)")
        do {
            switch try service.refreshSession() {
            case .active(let snapshot):
                let record = snapshot.record
                printLine("Session: ACTIVE — \(record.profileName) (\(record.strictness.displayName))")
                printLine("  Remaining: \(durationString(snapshot.remaining.remaining)) (source: \(snapshot.remaining.timeSource.rawValue))")
                printLine("  Started: \(iso(record.startedAtWall))")
                printLine("  Estimated deadline: \(iso(SessionClock.estimatedDeadline(for: record, clock: service.clock)))")
                if snapshot.remaining.wallClockMovedBackward {
                    printLine("  Note: the wall clock moved backwards. Remaining time was not shortened.")
                }
                if snapshot.remaining.bootChanged {
                    printLine("  Note: restored after a restart from the saved checkpoint.")
                }
                printLine("  Website allow rules: \(record.policy.websiteRules.filter { $0.action == .allow }.count)")
                printLine("  Application allowlist enforced: \(record.policy.enforceApplicationAllowlist ? "yes" : "no")")
                printLine("  Temporary exceptions: \(record.policy.allowTemporaryExceptions ? "allowed by profile" : "not allowed")")
            case .completed(let record):
                printLine("Session: just completed — \(record.profileName)")
            case .none:
                printLine("Session: none")
            }
        } catch FocusLockError.sessionStateCorrupt {
            printLine("Session: STATE CORRUPT — failing closed. Administrator emergency recovery is required.")
        }

        let health = try service.enforcementHealth()
        printLine("Enforcement health: \(health.overall.displayName)")
        for component in health.components {
            printLine("  - \(component.component.displayName): \(component.status.rawValue) — \(component.detail)")
        }

        if let next = try service.upcomingWindows(limit: 5).first {
            printLine("Next scheduled: \(next.name) — \(next.profileNameOrID) at \(iso(next.start)) to \(iso(next.end))")
        } else {
            printLine("Next scheduled: none")
        }
        let pending = try service.dependencySuggestions(status: .pending).count
        let curiosityCount = try service.curiosity().count
        printLine("Pending dependency suggestions: \(pending)")
        printLine("Curiosity inbox items: \(curiosityCount)")
        let blocked = try service.logs(filter: LogFilter(result: .blocked), limit: 5)
        printLine("Recent blocked attempts: \(blocked.count)")
        for entry in blocked {
            printLine("  - \(iso(entry.timestamp)) \(entry.category.rawValue): \(entry.destination) — \(entry.reason)")
        }

    // MARK: profiles

    case "profile":
        guard let sub = parsed.positional.first else { fail("profile needs a subcommand: list, create, show, delete") }
        switch sub {
        case "list":
            let profiles = try service.profiles()
            if profiles.isEmpty { printLine("No profiles. Create one with: profile create \"Chemistry Study\"") }
            for profile in profiles {
                printLine("\(profile.id.uuidString)  \(profile.name)  [\(profile.strictness.displayName)]  rules=\(profile.websiteRules.count) appControl=\(profile.enforceApplicationAllowlist) exceptions=\(profile.allowTemporaryExceptions)")
            }
        case "create":
            guard parsed.positional.count >= 2 else { fail("profile create needs a name") }
            let name = parsed.positional[1]
            let strictnessRaw = parsed.options["--strictness"] ?? "standardStrict"
            guard let strictness = Strictness(rawValue: strictnessRaw) else { fail("unknown strictness \(strictnessRaw)") }
            let profile = try service.createProfile(
                name: name,
                strictness: strictness,
                enforceApplicationAllowlist: parsed.flags.contains("--app-control"),
                allowTemporaryExceptions: parsed.flags.contains("--allow-exceptions")
            )
            printLine("Created profile \(profile.id.uuidString) — \(profile.name)")
        case "show":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("profile show needs a profile id") }
            guard let profile = try service.profile(id: id) else { fail("profile not found") }
            printLine("Profile: \(profile.name) [\(profile.strictness.displayName)] id=\(profile.id.uuidString)")
            printLine("Website rules:")
            if profile.websiteRules.isEmpty { printLine("  (none — default deny)") }
            for rule in profile.websiteRules {
                printLine("  \(rule.id.uuidString)  \(rule.describe())")
            }
            printLine("Application allowlist enforced: \(profile.enforceApplicationAllowlist ? "yes" : "no")")
            for rule in profile.applicationRules {
                printLine("  \(rule.action.rawValue) \(rule.bundleIdentifier) (\(rule.displayName))")
            }
            printLine("Temporary exceptions allowed: \(profile.allowTemporaryExceptions ? "yes" : "no")")
        case "delete":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("profile delete needs a profile id") }
            try service.deleteProfile(id: id)
            printLine("Deleted profile \(id.uuidString)")
        default:
            fail("unknown profile subcommand \(sub)")
        }

    // MARK: rules

    case "rule":
        guard let sub = parsed.positional.first else { fail("rule needs a subcommand: add, list, remove") }
        switch sub {
        case "add":
            guard parsed.positional.count >= 3, let profileID = UUID(uuidString: parsed.positional[1]) else {
                fail("rule add needs PROFILE_ID PATTERN")
            }
            let pattern = parsed.positional[2]
            let action = DomainRuleAction(rawValue: parsed.options["--action"] ?? "allow") ?? .allow
            let priority = Int(parsed.options["--priority"] ?? "100") ?? 100
            do {
                let rule = try DomainRule(rawPattern: pattern, action: action, priority: priority, note: parsed.options["--note"])
                let profile = try service.addWebsiteRule(profileID: profileID, rule: rule)
                printLine("Added rule \(rule.id.uuidString): \(rule.describe()) to \(profile.name)")
            } catch {
                fail(error.localizedDescription)
            }
        case "list":
            guard parsed.positional.count >= 2, let profileID = UUID(uuidString: parsed.positional[1]), let profile = try service.profile(id: profileID) else {
                fail("rule list needs a valid PROFILE_ID")
            }
            for rule in profile.websiteRules {
                printLine("\(rule.id.uuidString)  \(rule.describe())")
            }
        case "remove":
            guard parsed.positional.count >= 3, let profileID = UUID(uuidString: parsed.positional[1]), let ruleID = UUID(uuidString: parsed.positional[2]) else {
                fail("rule remove needs PROFILE_ID RULE_ID")
            }
            _ = try service.removeWebsiteRule(profileID: profileID, ruleID: ruleID)
            printLine("Removed rule \(ruleID.uuidString)")
        default:
            fail("unknown rule subcommand \(sub)")
        }

    // MARK: app rules

    case "app":
        guard let sub = parsed.positional.first, sub == "add", parsed.positional.count >= 3,
              let profileID = UUID(uuidString: parsed.positional[1]) else {
            fail("app add PROFILE_ID BUNDLE_ID [--name NAME] [--action allow|deny]")
        }
        let action = ApplicationRuleAction(rawValue: parsed.options["--action"] ?? "allow") ?? .allow
        let rule = ApplicationRule(bundleIdentifier: parsed.positional[2], displayName: parsed.options["--name"] ?? "", action: action)
        let profile = try service.addApplicationRule(profileID: profileID, rule: rule)
        printLine("Added application rule to \(profile.name): \(rule.action.rawValue) \(rule.bundleIdentifier)")

    // MARK: check

    case "check":
        guard let host = parsed.positional.first else { fail("check needs a HOST") }
        let decision: DomainDecision
        if try service.activeSession() != nil {
            decision = try service.decideNetwork(host: host, port: nil, appBundleID: parsed.options["--app"], mechanism: "cli-check")
        } else {
            let profile: Profile?
            if let idString = parsed.options["--profile"], let id = UUID(uuidString: idString) {
                profile = try service.profile(id: id)
            } else {
                profile = try service.profiles().first
            }
            guard let resolved = profile else { fail("no profile available; create one first") }
            let snapshot = PolicySnapshot(profile: resolved, groups: try service.domainGroups(), now: Date())
            if let app = parsed.options["--app"] {
                let appDecision = PolicyEngine.decideApplication(bundleIdentifier: app, rules: snapshot.applicationRules, enforceAllowlist: snapshot.enforceApplicationAllowlist)
                if !appDecision.allowed {
                    fail("\(appDecision.reason)")
                }
            }
            decision = PolicyEngine.decide(host: host, rules: snapshot.websiteRules, now: Date())
        }
        printLine("\(decision.allowed ? "ALLOW" : "BLOCK")  \(decision.host.isEmpty ? "(unknown host)" : decision.host)")
        printLine("Rule: \(decision.ruleDescription)")
        printLine("Reason: \(decision.reason)")

    // MARK: session

    case "session":
        guard let sub = parsed.positional.first else { fail("session needs a subcommand") }
        switch sub {
        case "start":
            guard parsed.positional.count >= 2, let profileID = UUID(uuidString: parsed.positional[1]) else {
                fail("session start needs PROFILE_ID")
            }
            let minutesString = requireOption(parsed, "--minutes")
            guard let minutes = Int(minutesString), minutes >= 1 else { fail("--minutes must be a positive integer") }
            do {
                let record = try service.startSession(profileID: profileID, duration: TimeInterval(minutes * 60))
                printLine("Strict session started: \(record.id.uuidString)")
                printLine("Profile: \(record.profileName) [\(record.strictness.displayName)]")
                printLine("Duration: \(durationString(record.initialDuration))")
                printLine("Deadline: \(iso(record.deadlineWall))")
                printLine("The session cannot be stopped, paused or shortened before the deadline.")
            } catch {
                fail(error.localizedDescription)
            }
        case "status":
            switch try service.refreshSession() {
            case .active(let snapshot):
                printLine("ACTIVE \(snapshot.record.id.uuidString) profile=\(snapshot.record.profileName) remaining=\(durationString(snapshot.remaining.remaining)) source=\(snapshot.remaining.timeSource.rawValue)")
                if snapshot.remaining.wallClockMovedBackward { printLine("Wall clock moved backwards; remaining time was not shortened.") }
            case .completed(let record):
                printLine("COMPLETED \(record.id.uuidString) — deadline reached, restrictions released.")
            case .none:
                printLine("No active session.")
            }
        case "checkpoint":
            switch try service.refreshSession() {
            case .active(let snapshot):
                printLine("Checkpoint saved: remaining \(durationString(snapshot.remaining.remaining))")
            case .completed(let record):
                printLine("Session completed at its deadline: \(record.id.uuidString)")
            case .none:
                printLine("No active session.")
            }
        case "stop", "pause":
            do {
                if sub == "stop" { try service.requestStopSession() } else { try service.requestPauseSession() }
                printLine("No active session.")
            } catch {
                fail(error.localizedDescription)
            }
        case "recover":
            let admin = requireOption(parsed, "--admin")
            let reason = requireOption(parsed, "--reason")
            // The CLI is a local development tool. In the installed app only
            // the root enforcement daemon can create this authorization after
            // macOS verifies administrator credentials. Requiring an explicit
            // --admin flag here does not make the CLI secure on its own.
            let authorization = EmergencyAuthorization(
                authorizedBy: admin,
                method: "focuslock-cli development recovery (not a security boundary; the installed app uses the root daemon + macOS authorization)",
                timestamp: Date()
            )
            do {
                try service.emergencyRecovery(authorization: authorization, reason: reason)
                printLine("Emergency recovery completed and logged.")
            } catch {
                fail(error.localizedDescription)
            }
        case "history":
            for record in try service.completedSessions() {
                printLine("\(record.id.uuidString)  \(record.profileName)  \(record.state.rawValue)  started=\(iso(record.startedAtWall))  ended=\(record.endedAtWall.map(iso) ?? "-")  reason=\(record.endReason?.rawValue ?? "-")")
            }
        default:
            fail("unknown session subcommand \(sub)")
        }

    // MARK: schedule

    case "schedule":
        guard let sub = parsed.positional.first else { fail("schedule needs a subcommand") }
        switch sub {
        case "add":
            guard parsed.positional.count >= 2, let profileID = UUID(uuidString: parsed.positional[1]) else {
                fail("schedule add needs PROFILE_ID")
            }
            let name = requireOption(parsed, "--name")
            let daysRaw = requireOption(parsed, "--days").lowercased().split(separator: ",").map(String.init)
            let dayMap: [String: Weekday] = ["mon": .monday, "tue": .tuesday, "wed": .wednesday, "thu": .thursday, "fri": .friday, "sat": .saturday, "sun": .sunday]
            var weekdays = Set<Weekday>()
            for day in daysRaw {
                guard let weekday = dayMap[String(day.prefix(3))] else { fail("unknown weekday \(day)") }
                weekdays.insert(weekday)
            }
            let startRaw = requireOption(parsed, "--start").split(separator: ":")
            guard startRaw.count == 2, let hour = Int(startRaw[0]), let minute = Int(startRaw[1]) else {
                fail("--start must be HH:MM")
            }
            let minutes = Int(requireOption(parsed, "--minutes")) ?? 0
            let rule = ScheduleRule(
                name: name,
                profileID: profileID,
                weekdays: weekdays,
                start: LocalTime(hour: hour, minute: minute),
                durationMinutes: minutes,
                priority: Int(parsed.options["--priority"] ?? "100") ?? 100,
                timeZoneIdentifier: parsed.options["--tz"] ?? TimeZone.current.identifier
            )
            try service.saveScheduleRule(rule)
            printLine("Saved schedule rule \(rule.id.uuidString): \(rule.name)")
        case "list":
            for rule in try store.allScheduleRules() {
                let days = Weekday.allCases.filter { rule.weekdays.contains($0) }.map { $0.shortName }.joined(separator: ",")
                printLine("\(rule.id.uuidString)  \(rule.name)  profile=\(rule.profileID.uuidString)  \(days) \(rule.start.displayString) for \(rule.durationMinutes)m  [\(rule.timeZoneIdentifier)] priority=\(rule.priority) enabled=\(rule.enabled)")
            }
        case "delete":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("schedule delete needs an id") }
            try service.deleteScheduleRule(id: id)
            printLine("Deleted schedule rule \(id.uuidString)")
        case "upcoming":
            let windows = try service.upcomingWindows()
            if windows.isEmpty { printLine("No upcoming scheduled sessions in the next 7 days.") }
            for window in windows {
                printLine("\(iso(window.start)) → \(iso(window.end))  \(window.name)  profile=\(window.profileID.uuidString)  [\(window.strictness.displayName)]  \(window.reason)")
            }
        case "apply":
            if let record = try service.applySchedule() {
                printLine("Active session for \(record.profileName): \(durationString(record.initialDuration)) remaining.")
            } else {
                printLine("No scheduled window is active right now.")
            }
        default:
            fail("unknown schedule subcommand \(sub)")
        }

    // MARK: holiday

    case "holiday":
        guard let sub = parsed.positional.first else { fail("holiday needs a subcommand: add, list") }
        switch sub {
        case "add":
            guard parsed.positional.count >= 2 else { fail("holiday add NAME --from ISO8601 --to ISO8601") }
            guard let from = parseDate(requireOption(parsed, "--from")), let to = parseDate(requireOption(parsed, "--to")) else {
                fail("dates must be ISO8601 (for example 2026-12-25T00:00:00Z) or 'yyyy-MM-dd HH:mm'")
            }
            let holiday = Holiday(name: parsed.positional[1], start: from, end: to)
            try service.saveHoliday(holiday)
            printLine("Saved holiday \(holiday.id.uuidString): \(holiday.name)")
        case "list":
            for holiday in try store.allHolidays() {
                printLine("\(holiday.id.uuidString)  \(holiday.name)  \(iso(holiday.start)) → \(iso(holiday.end))")
            }
        default:
            fail("unknown holiday subcommand \(sub)")
        }

    // MARK: override

    case "override":
        guard let sub = parsed.positional.first, sub == "add", parsed.positional.count >= 2 else {
            fail("override add NAME --from ISO8601 --to ISO8601 --kind skip|profile [--profile ID]")
        }
        guard let from = parseDate(requireOption(parsed, "--from")), let to = parseDate(requireOption(parsed, "--to")) else {
            fail("dates must be ISO8601")
        }
        let kindRaw = requireOption(parsed, "--kind")
        guard let kind = ScheduleOverride.Kind(rawValue: kindRaw) else { fail("--kind must be skip or profile") }
        let override = ScheduleOverride(
            name: parsed.positional[1],
            start: from,
            end: to,
            kind: kind,
            profileID: parsed.options["--profile"].flatMap(UUID.init(uuidString:)),
            strictness: Strictness(rawValue: parsed.options["--strictness"] ?? "standardStrict") ?? .standardStrict
        )
        try service.saveScheduleOverride(override)
        printLine("Saved override \(override.id.uuidString)")

    // MARK: curiosity

    case "curiosity":
        guard let sub = parsed.positional.first else { fail("curiosity needs a subcommand") }
        switch sub {
        case "add":
            guard parsed.positional.count >= 2 else { fail("curiosity add needs TEXT") }
            let priority = CuriosityPriority(rawValue: parsed.options["--priority"] ?? "normal") ?? .normal
            let tags = [parsed.options["--tag"]].compactMap { $0 }
            let item = try service.captureCuriosity(text: parsed.positional[1], tags: tags, priority: priority)
            printLine("Captured \(item.id.uuidString) at \(iso(item.createdAt))")
        case "list":
            let filter = CuriosityFilter(search: parsed.options["--search"])
            let items = try service.curiosity(filter: filter)
            if items.isEmpty { printLine("Curiosity inbox is empty.") }
            for item in items {
                let reviewed = item.reviewed ? "reviewed" : "new"
                let tags = item.tags.isEmpty ? "" : " #" + item.tags.joined(separator: " #")
                printLine("\(item.id.uuidString)  \(iso(item.createdAt))  [\(item.priority.rawValue), \(reviewed)]  \(item.text)\(tags)")
            }
        case "review":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("curiosity review needs an id") }
            let item = try service.setCuriosityReviewed(id: id, reviewed: true)
            printLine("Marked reviewed: \(item.id.uuidString)")
        case "delete":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("curiosity delete needs an id") }
            try service.deleteCuriosity(id: id)
            printLine("Deleted curiosity item \(id.uuidString)")
        case "export":
            guard let formatRaw = parsed.positional.dropFirst().first, let format = ExportFormat(rawValue: formatRaw) else {
                fail("curiosity export csv|json [--out PATH]")
            }
            let items = try service.curiosity()
            let data: Data
            if format == .csv {
                data = Data(CuriosityExporter.csv(items: items).utf8)
            } else {
                data = try CuriosityExporter.json(items: items)
            }
            if let out = parsed.options["--out"] {
                try data.write(to: URL(fileURLWithPath: out))
                printLine("Wrote \(items.count) item(s) to \(out)")
            } else {
                FileHandle.standardOutput.write(data)
                printLine("")
            }
        default:
            fail("unknown curiosity subcommand \(sub)")
        }

    // MARK: dependency

    case "dependency":
        guard let sub = parsed.positional.first else { fail("dependency needs a subcommand: list, approve, reject") }
        switch sub {
        case "list":
            let status = parsed.options["--status"].flatMap(DependencyStatus.init(rawValue:))
            let items = try service.dependencySuggestions(status: status)
            if items.isEmpty { printLine("No dependency suggestions.") }
            for item in items {
                printLine("\(item.id.uuidString)  \(item.status.rawValue)  \(item.host)  confidence=\(item.confidence.rawValue)  blocked=\(item.blockedCount)x  profile=\(item.profileID.uuidString)")
                printLine("    \(item.explanation)")
            }
        case "approve":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("dependency approve needs an id") }
            do {
                let item = try service.approveDependency(id: id)
                printLine("Approved \(item.host). Reload the browser to use it.")
            } catch {
                fail(error.localizedDescription)
            }
        case "reject":
            guard parsed.positional.count >= 2, let id = UUID(uuidString: parsed.positional[1]) else { fail("dependency reject needs an id") }
            let item = try service.rejectDependency(id: id)
            printLine("Rejected \(item.host).")
        default:
            fail("unknown dependency subcommand \(sub)")
        }

    // MARK: logs

    case "logs":
        if parsed.positional.first == "export" {
            guard parsed.positional.count >= 2, let format = ExportFormat(rawValue: parsed.positional[1]) else {
                fail("logs export csv|json [--out PATH]")
            }
            let data = try service.exportLogs(format: format, filter: makeLogFilter(parsed))
            if let out = parsed.options["--out"] {
                try data.write(to: URL(fileURLWithPath: out))
                printLine("Wrote log export to \(out)")
            } else {
                FileHandle.standardOutput.write(data)
                printLine("")
            }
        } else if parsed.positional.first == "delete-all" {
            do {
                try service.deleteAllLogs()
                printLine("Deleted all local logs.")
            } catch {
                fail(error.localizedDescription)
            }
        } else {
            let limit = Int(parsed.options["--limit"] ?? "50") ?? 50
            let entries = try service.logs(filter: makeLogFilter(parsed), limit: limit)
            if entries.isEmpty { printLine("No log entries.") }
            for entry in entries {
                let marker = entry.result.rawValue.uppercased()
                printLine("\(iso(entry.timestamp))  [\(marker)]  \(entry.category.rawValue)/\(entry.mechanism)  \(entry.destination)  — \(entry.reason)")
                if let detail = entry.detail, !detail.isEmpty { printLine("    detail: \(detail)") }
                if let uncertainty = entry.failureOrUncertainty, !uncertainty.isEmpty { printLine("    uncertainty: \(uncertainty)") }
            }
        }

    // MARK: health

    case "health":
        let health = try service.enforcementHealth()
        printLine("Overall: \(health.overall.displayName)")
        for component in health.components {
            printLine("  \(component.component.displayName): \(component.status.rawValue) — \(component.detail)")
        }
        printLine("Active protections:")
        if health.activeProtections.isEmpty { printLine("  (none)") }
        for protection in health.activeProtections { printLine("  + \(protection)") }
        printLine("Missing or degraded protections:")
        if health.missingProtections.isEmpty { printLine("  (none)") }
        for protection in health.missingProtections { printLine("  - \(protection)") }

    // MARK: study plan

    case "study-plan":
        let profileID = parsed.positional.dropFirst().first.flatMap(UUID.init(uuidString:))
        do {
            let plan = try service.studyEnvironmentPlan(profileID: profileID)
            printLine("Study environment: \(plan.name)")
            printLine("Applications to open: \(plan.applicationsToOpen.isEmpty ? "(none)" : plan.applicationsToOpen.joined(separator: ", "))")
            printLine("Local files to open: \(plan.filesToOpen.isEmpty ? "(none)" : "")")
            for file in plan.filesToOpen { printLine("  \(file)") }
            printLine("Lecture URLs to open: \(plan.urlsToOpen.isEmpty ? "(none)" : "")")
            for url in plan.urlsToOpen { printLine("  \(url.absoluteString)") }
            if !plan.skippedItems.isEmpty {
                printLine("Skipped:")
                for item in plan.skippedItems { printLine("  - \(item)") }
            }
            printLine("Offline note: online lecture pages need internet access. Local files open without a network.")
        } catch {
            fail(error.localizedDescription)
        }

    // MARK: doctor

    case "doctor":
        printLine("FOCUS LOCK doctor")
        printLine("Database: \(dbPath)")
        if let problem = try store.database.integrityCheck() {
            printLine("Integrity check: FAILED — \(problem)")
        } else {
            printLine("Integrity check: ok")
        }
        printLine("Profile count: \(try service.profiles().count)")
        printLine("Schedule rule count: \(try store.allScheduleRules().count)")
        printLine("Log entries: \(try service.logs(limit: 1_000_000).count)")
        printLine("Curiosity items: \(try service.curiosity().count)")
        printLine("Completed sessions: \(try service.completedSessions().count)")
        switch try store.loadActiveSession() {
        case .none: printLine("Active session state: none")
        case .active(_, let recovered): printLine("Active session state: present\(recovered ? " (restored from mirror copy)" : "")")
        case .corrupt: printLine("Active session state: CORRUPT — fail closed")
        }
        printLine("Clock: wall=\(iso(service.clock.wallNow())) monotonic=\(String(format: "%.3f", service.clock.monotonicNow())) boot=\(service.clock.bootIdentifier())")
        printLine("Host platform: \(osName())")
        printLine("Note: enforcement components are only real when the macOS daemon reports checks. On this host none are recorded.")

    default:
        fail("unknown command \(command). Run without arguments for help.")
    }
}

func osName() -> String {
    #if os(macOS)
    return "macOS"
    #elseif os(Linux)
    return "Linux"
    #else
    return "unknown"
    #endif
}

func makeLogFilter(_ parsed: ParsedArgs) -> LogFilter {
    return LogFilter(
        from: parsed.options["--from"].flatMap(parseDate),
        to: parsed.options["--to"].flatMap(parseDate),
        category: parsed.options["--category"].flatMap(LogCategory.init(rawValue:)),
        result: parsed.options["--result"].flatMap(LogResult.init(rawValue:)),
        profileID: parsed.options["--profile"].flatMap(UUID.init(uuidString:)),
        sessionID: nil,
        search: parsed.options["--search"]
    )
}

extension ScheduleWindow {
    var profileNameOrID: String { profileID.uuidString }
}

do {
    try run()
} catch {
    fail(error.localizedDescription)
}
