import XCTest
@testable import FocusLockCore

final class SchedulerTests: XCTestCase {

    private let profileA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let profileB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!

    func testWeeklyWindowBecomesActiveAndEnds() {
        // 2026-01-05 is a Monday.
        let rule = ScheduleRule(
            name: "Morning study",
            profileID: profileA,
            weekdays: [.monday, .wednesday],
            start: LocalTime(hour: 9, minute: 0),
            durationMinutes: 60,
            timeZoneIdentifier: "UTC"
        )
        let scheduler = Scheduler(rules: [rule])
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-05T08:59:59Z")))
        let active = scheduler.activeWindow(at: utc("2026-01-05T09:30:00Z"))
        XCTAssertEqual(active?.sourceID, rule.id)
        let end = active?.end
        XCTAssertEqual(end, utc("2026-01-05T10:00:00Z"))
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-05T10:00:00Z")))
        // Tuesday is not selected.
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-06T09:30:00Z")))
        // Wednesday is selected.
        XCTAssertNotNil(scheduler.activeWindow(at: utc("2026-01-07T09:30:00Z")))
    }

    func testMultipleSessionsPerDayAndUpcoming() {
        let first = ScheduleRule(name: "AM", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 50, timeZoneIdentifier: "UTC")
        let second = ScheduleRule(name: "PM", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 14, minute: 0), durationMinutes: 90, timeZoneIdentifier: "UTC")
        let scheduler = Scheduler(rules: [first, second])
        let upcoming = scheduler.upcoming(from: utc("2026-01-05T08:00:00Z"), days: 1, limit: 10)
        XCTAssertEqual(upcoming.map { $0.name }, ["AM", "PM"])
        XCTAssertEqual(upcoming[0].start, utc("2026-01-05T09:00:00Z"))
        XCTAssertEqual(upcoming[1].start, utc("2026-01-05T14:00:00Z"))
    }

    func testOverlappingWindowsResolveDeterministically() {
        let low = ScheduleRule(name: "Low", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 120, priority: 100, timeZoneIdentifier: "UTC")
        let high = ScheduleRule(name: "High", profileID: profileB, weekdays: [.monday], start: LocalTime(hour: 9, minute: 30), durationMinutes: 60, priority: 200, timeZoneIdentifier: "UTC")
        let scheduler = Scheduler(rules: [low, high])
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-05T09:15:00Z"))?.name, "Low")
        // The higher-priority window wins while both are active.
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-05T09:45:00Z"))?.name, "High")
        // After High ends, Low is still running.
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-05T10:30:00Z"))?.name, "Low")
        // Same start and priority: profile UUID string decides.
        let a = ScheduleRule(name: "A", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 12, minute: 0), durationMinutes: 30, priority: 100, timeZoneIdentifier: "UTC")
        let b = ScheduleRule(name: "B", profileID: profileB, weekdays: [.monday], start: LocalTime(hour: 12, minute: 0), durationMinutes: 30, priority: 100, timeZoneIdentifier: "UTC")
        XCTAssertEqual(Scheduler(rules: [b, a]).activeWindow(at: utc("2026-01-05T12:10:00Z"))?.name, "A")
    }

    func testUpcomingDoesNotReplaceAnEarlierRunningWindow() {
        let first = ScheduleRule(name: "First", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 120, priority: 100, timeZoneIdentifier: "UTC")
        let second = ScheduleRule(name: "Second", profileID: profileB, weekdays: [.monday], start: LocalTime(hour: 10, minute: 0), durationMinutes: 60, priority: 500, timeZoneIdentifier: "UTC")
        let scheduler = Scheduler(rules: [first, second])
        let upcoming = scheduler.upcoming(from: utc("2026-01-05T07:00:00Z"), days: 1, limit: 10)
        XCTAssertEqual(upcoming.map { $0.name }, ["First"], "a session that starts during an earlier strict window does not start")
    }

    func testHolidaySkipsScheduledStartOnly() {
        let rule = ScheduleRule(name: "Daily", profileID: profileA, weekdays: Set(Weekday.allCases), start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "UTC")
        let holiday = Holiday(name: "Break", start: utc("2026-01-05T00:00:00Z"), end: utc("2026-01-06T00:00:00Z"))
        let scheduler = Scheduler(rules: [rule], holidays: [holiday])
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-05T09:30:00Z")))
        XCTAssertNotNil(scheduler.activeWindow(at: utc("2026-01-06T09:30:00Z")))
    }

    func testSkipOverrideSkipsWindowsButDoesNotEndActiveOne() {
        let rule = ScheduleRule(name: "Daily", profileID: profileA, weekdays: Set(Weekday.allCases), start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "UTC")
        // Override covers the scheduled start of Jan 5.
        let skip = ScheduleOverride(name: "Holiday override", start: utc("2026-01-05T00:00:00Z"), end: utc("2026-01-06T00:00:00Z"), kind: .skip)
        let scheduler = Scheduler(rules: [rule], overrides: [skip])
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-05T09:30:00Z")))
        XCTAssertNotNil(scheduler.activeWindow(at: utc("2026-01-06T09:30:00Z")))
        // An override that begins after the session started does not end it.
        let lateSkip = ScheduleOverride(name: "Late", start: utc("2026-01-05T09:20:00Z"), end: utc("2026-01-05T09:40:00Z"), kind: .skip)
        let schedulerLate = Scheduler(rules: [rule], overrides: [lateSkip])
        XCTAssertEqual(schedulerLate.activeWindow(at: utc("2026-01-05T09:30:00Z"))?.name, "Daily")
    }

    func testProfileOverrideTakesPrecedence() {
        let rule = ScheduleRule(name: "Daily", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "UTC")
        let override = ScheduleOverride(name: "Exam week", start: utc("2026-01-05T09:00:00Z"), end: utc("2026-01-05T11:00:00Z"), kind: .profile, profileID: profileB, strictness: .maximumLock)
        let scheduler = Scheduler(rules: [rule], overrides: [override])
        let active = scheduler.activeWindow(at: utc("2026-01-05T09:30:00Z"))
        XCTAssertEqual(active?.profileID, profileB)
        XCTAssertEqual(active?.strictness, .maximumLock)
        XCTAssertTrue(active?.isOverride == true)
        // Still active after the weekly window would have ended.
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-05T10:30:00Z"))?.profileID, profileB)
    }

    func testTimeZoneRuleStaysInOwnZone() {
        // 09:00 in Tokyo is 00:00 UTC. 2026-01-05 is a Monday in both.
        let rule = ScheduleRule(name: "Tokyo", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "Asia/Tokyo")
        let scheduler = Scheduler(rules: [rule])
        let active = scheduler.activeWindow(at: utc("2026-01-05T00:30:00Z"))
        XCTAssertEqual(active?.start, utc("2026-01-05T00:00:00Z"))
        XCTAssertEqual(active?.end, utc("2026-01-05T01:00:00Z"))
    }

    func testDSTGapShiftsStartForward() {
        // America/New_York springs forward on 2026-03-08: 02:00 -> 03:00.
        // 02:30 does not exist. The window must still start at the first
        // instant with those digits, which Foundation normalizes to 03:30 EDT.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let day = calendar.dateComponents([.year, .month, .day], from: utc("2026-03-08T12:00:00Z"))
        let resolved = Scheduler.resolve(day: day, time: LocalTime(hour: 2, minute: 30), timeZone: calendar.timeZone)
        XCTAssertNotNil(resolved)
        let comps = calendar.dateComponents([.hour, .minute], from: resolved!)
        XCTAssertEqual(comps.hour, 3)
        XCTAssertEqual(comps.minute, 30)
        XCTAssertEqual(resolved, utc("2026-03-08T07:30:00Z"))
    }

    func testDSTFoldChoosesEarlierInstant() {
        // America/New_York falls back on 2026-11-01: 01:30 occurs twice.
        // The earlier instant is 01:30 EDT = 05:30 UTC.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let day = calendar.dateComponents([.year, .month, .day], from: utc("2026-11-01T12:00:00Z"))
        let resolved = Scheduler.resolve(day: day, time: LocalTime(hour: 1, minute: 30), timeZone: calendar.timeZone)
        XCTAssertEqual(resolved, utc("2026-11-01T05:30:00Z"))
        let rule = ScheduleRule(name: "Fold", profileID: profileA, weekdays: [.sunday], start: LocalTime(hour: 1, minute: 30), durationMinutes: 30, timeZoneIdentifier: "America/New_York")
        let active = Scheduler(rules: [rule]).activeWindow(at: utc("2026-11-01T05:45:00Z"))
        XCTAssertEqual(active?.start, utc("2026-11-01T05:30:00Z"))
    }

    func testMissedWindowIsActiveWhenEvaluatedLater() {
        // The daemon was off at 09:00; it starts at 09:20 inside the window.
        let rule = ScheduleRule(name: "Study", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, timeZoneIdentifier: "UTC")
        let scheduler = Scheduler(rules: [rule])
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-05T09:20:00Z"))?.name, "Study")
    }

    func testDisabledRuleNeverStarts() {
        let rule = ScheduleRule(name: "Off", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 9, minute: 0), durationMinutes: 60, enabled: false, timeZoneIdentifier: "UTC")
        XCTAssertNil(Scheduler(rules: [rule]).activeWindow(at: utc("2026-01-05T09:30:00Z")))
    }

    func testWindowCrossingMidnight() {
        let rule = ScheduleRule(name: "Night", profileID: profileA, weekdays: [.monday], start: LocalTime(hour: 23, minute: 30), durationMinutes: 90, timeZoneIdentifier: "UTC")
        let scheduler = Scheduler(rules: [rule])
        // Tuesday 00:30 is still inside the Monday window.
        XCTAssertEqual(scheduler.activeWindow(at: utc("2026-01-06T00:30:00Z"))?.name, "Night")
        XCTAssertNil(scheduler.activeWindow(at: utc("2026-01-06T01:00:00Z")))
    }
}
