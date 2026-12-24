import Foundation

// MARK: - Schedule models

/// Weekdays use ISO numbering: Monday = 1 ... Sunday = 7.
public enum Weekday: Int, Codable, CaseIterable, Sendable {
    case monday = 1
    case tuesday = 2
    case wednesday = 3
    case thursday = 4
    case friday = 5
    case saturday = 6
    case sunday = 7

    public var shortName: String {
        switch self {
        case .monday: return "Mon"
        case .tuesday: return "Tue"
        case .wednesday: return "Wed"
        case .thursday: return "Thu"
        case .friday: return "Fri"
        case .saturday: return "Sat"
        case .sunday: return "Sun"
        }
    }

    /// Converts `Calendar` weekday (1 = Sunday ... 7 = Saturday).
    public init(calendarWeekday: Int) {
        let value = ((calendarWeekday + 5) % 7) + 1
        self = Weekday(rawValue: value) ?? .monday
    }
}

public struct LocalTime: Codable, Equatable, Comparable, Sendable, Hashable {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
    }

    public static func < (lhs: LocalTime, rhs: LocalTime) -> Bool {
        if lhs.hour != rhs.hour { return lhs.hour < rhs.hour }
        return lhs.minute < rhs.minute
    }

    public var displayString: String {
        return String(format: "%02d:%02d", hour, minute)
    }
}

/// A weekly recurring window that starts a strict session.
public struct ScheduleRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var profileID: UUID
    public var weekdays: Set<Weekday>
    public var start: LocalTime
    public var durationMinutes: Int
    /// Higher priority wins when windows overlap at the same time.
    public var priority: Int
    public var enabled: Bool
    public var timeZoneIdentifier: String
    public var strictness: Strictness

    public init(
        id: UUID = UUID(),
        name: String,
        profileID: UUID,
        weekdays: Set<Weekday>,
        start: LocalTime,
        durationMinutes: Int,
        priority: Int = 100,
        enabled: Bool = true,
        timeZoneIdentifier: String = TimeZone.current.identifier,
        strictness: Strictness = .standardStrict
    ) {
        self.id = id
        self.name = name
        self.profileID = profileID
        self.weekdays = weekdays
        self.start = start
        self.durationMinutes = max(1, durationMinutes)
        self.priority = priority
        self.enabled = enabled
        self.timeZoneIdentifier = timeZoneIdentifier
        self.strictness = strictness
    }
}

/// A holiday range. Scheduled session windows whose start instant falls in
/// `[start, end)` are skipped. Create `start` and `end` as instants in the
/// user's time zone (for example 00:00 on the first day to 00:00 on the day
/// after the last day).
public struct Holiday: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var start: Date
    public var end: Date

    public init(id: UUID = UUID(), name: String, start: Date, end: Date) {
        self.id = id
        self.name = name
        if end > start {
            self.start = start
            self.end = end
        } else {
            self.start = end
            self.end = start
        }
    }
}

/// A temporary override of the schedule.
///
/// * `.skip`: scheduled windows whose start falls in `[start, end)` are
///   skipped. Does NOT end an already active scheduled strict session.
/// * `.profile`: a strict window for `profileID` in `[start, end)`. It takes
///   precedence over scheduled windows that start inside the override range.
///
/// An override never shortens or ends an active strict session that already
/// started before the override.
public struct ScheduleOverride: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case skip
        case profile
    }

    public var id: UUID
    public var name: String
    public var start: Date
    public var end: Date
    public var kind: Kind
    public var profileID: UUID?
    public var strictness: Strictness
    public var priority: Int

    public init(
        id: UUID = UUID(),
        name: String,
        start: Date,
        end: Date,
        kind: Kind,
        profileID: UUID? = nil,
        strictness: Strictness = .standardStrict,
        priority: Int = 100
    ) {
        self.id = id
        self.name = name
        self.start = start
        self.end = end
        self.kind = kind
        self.profileID = profileID
        self.strictness = strictness
        self.priority = priority
    }
}

/// A resolved schedule window.
public struct ScheduleWindow: Equatable, Sendable {
    public var sourceID: UUID
    public var name: String
    public var profileID: UUID
    public var strictness: Strictness
    public var start: Date
    public var end: Date
    public var isOverride: Bool
    public var priority: Int
    public var reason: String

    public init(
        sourceID: UUID,
        name: String,
        profileID: UUID,
        strictness: Strictness,
        start: Date,
        end: Date,
        isOverride: Bool,
        priority: Int,
        reason: String
    ) {
        self.sourceID = sourceID
        self.name = name
        self.profileID = profileID
        self.strictness = strictness
        self.start = start
        self.end = end
        self.isOverride = isOverride
        self.priority = priority
        self.reason = reason
    }
}

// MARK: - Scheduler

/// Deterministic schedule evaluation.
///
/// Rules:
/// * Windows are computed from weekly rules in each rule's own time zone.
/// * A scheduled window is skipped when its start instant falls inside a
///   holiday or inside any override range (`.skip` or `.profile`).
/// * Overrides of kind `.profile` create strict windows.
/// * Overlapping windows are resolved by: override before schedule, then
///   higher priority, then earlier start, then longer window, then lower
///   profile UUID string.
/// * An already active strict session continues to its own end. A later
///   window that starts during it is listed as upcoming but will not replace
///   the active session.
/// * Windows that are missed because the Mac was off are still active when
///   the daemon starts inside the window, because activity is computed from
///   the clock, not from app state.
public struct Scheduler: Sendable {
    public var rules: [ScheduleRule]
    public var holidays: [Holiday]
    public var overrides: [ScheduleOverride]

    public init(rules: [ScheduleRule] = [], holidays: [Holiday] = [], overrides: [ScheduleOverride] = []) {
        self.rules = rules
        self.holidays = holidays
        self.overrides = overrides
    }

    // MARK: Local time resolution

    /// Resolves a local date + time in a time zone.
    ///
    /// * Time zone changes: the rule's own time zone identifier is used, so a
    ///   rule defined for "09:00 Europe/Berlin" stays at 09:00 Berlin time
    ///   even when the Mac is in another time zone. "floating" rules should
    ///   use the current system time zone identifier when they are created.
    /// * DST gap (spring forward): Calendar shifts the nonexistent local time
    ///   forward by the gap (02:30 becomes 03:30). The returned instant is the
    ///   first instant with those wall-clock digits.
    /// * DST fold (fall back, ambiguous time): the earlier instant (the one
    ///   with the larger UTC offset) is chosen.
    public static func resolve(day: DateComponents, time: LocalTime, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = day.year
        components.month = day.month
        components.day = day.day
        components.hour = time.hour
        components.minute = time.minute
        components.second = 0
        guard let candidate = calendar.date(from: components) else { return nil }

        // Ambiguous local time: choose the earlier instant. The earlier
        // instant corresponds to the larger UTC offset.
        let year = day.year ?? 2000
        var jan = DateComponents(); jan.year = year; jan.month = 1; jan.day = 15; jan.hour = 12
        var jul = DateComponents(); jul.year = year; jul.month = 7; jul.day = 15; jul.hour = 12
        if let janDate = calendar.date(from: jan), let julDate = calendar.date(from: jul) {
            let offsets = [timeZone.secondsFromGMT(for: janDate), timeZone.secondsFromGMT(for: julDate)]
            let larger = offsets.max() ?? 0
            let smaller = offsets.min() ?? 0
            if larger != smaller {
                let actual = timeZone.secondsFromGMT(for: candidate)
                if actual == smaller {
                    let earlier = candidate.addingTimeInterval(TimeInterval(smaller - larger))
                    let check = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: earlier)
                    if check.year == components.year, check.month == components.month,
                       check.day == components.day, check.hour == time.hour, check.minute == time.minute {
                        return earlier
                    }
                }
            }
        }
        return candidate
    }

    // MARK: Window generation

    private func isSkipped(start: Date) -> Bool {
        for holiday in holidays {
            if start >= holiday.start && start < holiday.end { return true }
        }
        for override in overrides {
            if start >= override.start && start < override.end { return true }
        }
        return false
    }

    private func overrideWindow(_ override: ScheduleOverride) -> ScheduleWindow? {
        guard override.kind == .profile, let profileID = override.profileID, override.end > override.start else {
            return nil
        }
        return ScheduleWindow(
            sourceID: override.id,
            name: override.name,
            profileID: profileID,
            strictness: override.strictness,
            start: override.start,
            end: override.end,
            isOverride: true,
            priority: override.priority,
            reason: "Schedule override “\(override.name)”"
        )
    }

    /// Generates rule windows for local days from `dayOffset` to `dayOffset + days`.
    private func ruleWindows(for rule: ScheduleRule, around now: Date, dayOffset: Int = -1, days: Int = 9) -> [ScheduleWindow] {
        guard rule.enabled else { return [] }
        guard let timeZone = TimeZone(identifier: rule.timeZoneIdentifier) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var windows: [ScheduleWindow] = []
        for offset in dayOffset...(dayOffset + days) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { continue }
            let comps = calendar.dateComponents([.year, .month, .day], from: day)
            guard let weekdayRaw = calendar.dateComponents([.weekday], from: day).weekday else { continue }
            let weekday = Weekday(calendarWeekday: weekdayRaw)
            guard rule.weekdays.contains(weekday) else { continue }
            guard let start = Scheduler.resolve(day: comps, time: rule.start, timeZone: timeZone) else { continue }
            let end = start.addingTimeInterval(TimeInterval(rule.durationMinutes * 60))
            guard !isSkipped(start: start) else { continue }
            windows.append(
                ScheduleWindow(
                    sourceID: rule.id,
                    name: rule.name,
                    profileID: rule.profileID,
                    strictness: rule.strictness,
                    start: start,
                    end: end,
                    isOverride: false,
                    priority: rule.priority,
                    reason: "Weekly rule “\(rule.name)” (\(rule.start.displayString) \(rule.timeZoneIdentifier))"
                )
            )
        }
        return windows
    }

    /// Deterministic ranking: lower rank comes first and wins.
    public static func ranksBefore(_ lhs: ScheduleWindow, _ rhs: ScheduleWindow) -> Bool {
        if lhs.isOverride != rhs.isOverride { return lhs.isOverride }
        if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.end != rhs.end { return lhs.end > rhs.end }
        return lhs.profileID.uuidString < rhs.profileID.uuidString
    }

    /// Winning window active at `now`, or nil.
    public func activeWindow(at now: Date) -> ScheduleWindow? {
        var candidates: [ScheduleWindow] = []
        for rule in rules {
            candidates.append(contentsOf: ruleWindows(for: rule, around: now, dayOffset: -1, days: 1))
        }
        for override in overrides {
            if let window = overrideWindow(override), window.start <= now, now < window.end {
                candidates.append(window)
            }
        }
        let active = candidates.filter { $0.start <= now && now < $0.end }
        return active.sorted(by: Scheduler.ranksBefore).first
    }

    /// Upcoming windows starting from `now`, in order. A window that starts
    /// while an earlier upcoming window is active is skipped because the
    /// earlier strict session continues to its own end.
    public func upcoming(from now: Date, days: Int = 7, limit: Int = 20) -> [ScheduleWindow] {
        var candidates: [ScheduleWindow] = []
        for rule in rules {
            candidates.append(contentsOf: ruleWindows(for: rule, around: now, dayOffset: 0, days: days + 1))
        }
        for override in overrides {
            if let window = overrideWindow(override), window.end > now {
                candidates.append(window)
            }
        }
        var future = candidates.filter { $0.end > now }
        future.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return Scheduler.ranksBefore(lhs, rhs)
        }
        var accepted: [ScheduleWindow] = []
        var occupiedUntil = now
        for window in future {
            if window.start < occupiedUntil { continue }
            accepted.append(window)
            occupiedUntil = window.end
            if accepted.count >= limit { break }
        }
        return accepted
    }
}
