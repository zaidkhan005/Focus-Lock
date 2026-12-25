import SwiftUI
import FocusLockCore

/// Schedule editor: weekly rules, holidays and one-off overrides. A schedule
/// rule starts a strict session automatically inside its time window. Rules,
/// holidays and overrides are stored by the daemon and are locked during an
/// active strict session.
struct ScheduleEditorView: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var profileID: UUID?
    @State private var weekdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    @State private var startDate = Date()
    @State private var durationMinutes = 60
    @State private var timeZoneIdentifier = TimeZone.current.identifier
    @State private var priority = 100
    @State private var strictness: Strictness = .standardStrict

    @State private var holidayName = ""
    @State private var holidayStart = Date()
    @State private var holidayEnd = Date().addingTimeInterval(86_400)

    @State private var overrideName = ""
    @State private var overrideKind: ScheduleOverride.Kind = .skip
    @State private var overrideProfileID: UUID?
    @State private var overrideStart = Date()
    @State private var overrideEnd = Date().addingTimeInterval(7_200)
    @State private var overrideStrictness: Strictness = .standardStrict
    @State private var overridePriority = 100

    private var sessionActive: Bool { model.status?.sessionActive ?? false }
    private var editingDisabled: Bool { !model.daemonReachable || sessionActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Scheduled strict sessions").font(.title2.bold())
            if sessionActive {
                Banner(text: "A strict session is active. Schedule changes are locked until the deadline.", style: .info)
            }
            if model.profiles.isEmpty {
                Text("Create a profile first. A schedule rule starts a session for one profile.").foregroundStyle(.secondary)
            }
            newRuleBox
            savedRules
            holidaysBox
            overridesBox
        }
        .onAppear {
            if profileID == nil {
                profileID = model.profiles.first?.id
            }
            if overrideProfileID == nil {
                overrideProfileID = model.profiles.first?.id
            }
        }
    }

    // MARK: New rule form

    private var newRuleBox: some View {
        GroupBox("New weekly rule") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Rule name", text: $name)
                        .textFieldStyle(.roundedBorder)
                    Picker("Profile", selection: $profileID) {
                        ForEach(model.profiles) { profile in
                            Text(profile.name).tag(Optional(profile.id))
                        }
                    }
                    .frame(maxWidth: 260)
                    .disabled(model.profiles.isEmpty)
                }
                HStack(spacing: 10) {
                    ForEach(Weekday.allCases, id: \.self) { day in
                        Toggle(day.shortName, isOn: weekdayBinding(day))
                            .toggleStyle(.checkbox)
                    }
                }
                HStack {
                    DatePicker("Start", selection: $startDate, displayedComponents: .hourAndMinute)
                    Stepper("Duration: \(durationMinutes) min", value: $durationMinutes, in: 5...1440, step: 5)
                    Stepper("Priority \(priority)", value: $priority, in: 0...1000, step: 10)
                }
                HStack {
                    TextField("Time zone (e.g. Europe/Berlin)", text: $timeZoneIdentifier)
                        .textFieldStyle(.roundedBorder)
                    Picker("Strictness", selection: $strictness) {
                        ForEach(Strictness.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .frame(maxWidth: 220)
                }
                HStack {
                    Button("Add schedule rule") { addRule() }
                        .disabled(editingDisabled)
                    Text("Scheduled sessions start on their own. There is no stop button while one runs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Saved rules

    @ViewBuilder
    private var savedRules: some View {
        Text("Saved schedule rules").font(.headline)
        if model.scheduleRules.isEmpty {
            Text("No schedule rules yet.").foregroundStyle(.secondary)
        }
        ForEach(model.scheduleRules) { rule in
            ruleRow(rule)
        }
    }

    private func ruleRow(_ rule: ScheduleRule) -> some View {
        GroupBox {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.name).font(.headline)
                    Text(ruleSummary(rule))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Delete") {
                    model.deleteScheduleRule(rule)
                }
                .disabled(editingDisabled)
            }
        }
    }

    private func ruleSummary(_ rule: ScheduleRule) -> String {
        let days = Weekday.allCases.filter { rule.weekdays.contains($0) }.map { $0.shortName }.joined(separator: ",")
        let profile = model.profiles.first(where: { $0.id == rule.profileID })?.name ?? rule.profileID.uuidString
        let enabled = rule.enabled ? "" : " · disabled"
        return "\(profile) · \(days) \(rule.start.displayString) for \(rule.durationMinutes) min · \(rule.timeZoneIdentifier) · \(rule.strictness.displayName) · priority \(rule.priority)\(enabled)"
    }

    // MARK: Holidays

    private var holidaysBox: some View {
        GroupBox("Holidays") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scheduled session windows that start inside a holiday are skipped. A holiday never shortens or ends an active strict session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.holidays.isEmpty {
                    Text("No holidays yet.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.holidays) { holiday in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(holiday.name).font(.callout.bold())
                            Text(dateRange(holiday.start, holiday.end))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Delete") {
                            model.deleteHoliday(holiday)
                        }
                        .disabled(editingDisabled)
                    }
                }
                Divider()
                TextField("Holiday name (e.g. Winter break)", text: $holidayName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    DatePicker("Starts", selection: $holidayStart, displayedComponents: [.date, .hourAndMinute])
                    DatePicker("Ends", selection: $holidayEnd, displayedComponents: [.date, .hourAndMinute])
                }
                HStack {
                    Button("Add holiday") { addHoliday() }
                        .disabled(editingDisabled)
                    Text("For full days, use 00:00 on the first day to 00:00 on the day after the last day. The end is excluded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: One-off overrides

    private var overridesBox: some View {
        GroupBox("One-off overrides") {
            VStack(alignment: .leading, spacing: 8) {
                Text("“Skip” cancels scheduled sessions that start inside the range. “Profile” runs one strict session for the chosen profile during the whole range instead. An override never shortens or ends an active strict session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.scheduleOverrides.isEmpty {
                    Text("No one-off overrides yet.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.scheduleOverrides) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.callout.bold())
                            Text(overrideSummary(item))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Delete") {
                            model.deleteScheduleOverride(item)
                        }
                        .disabled(editingDisabled)
                    }
                }
                Divider()
                TextField("Override name (e.g. Exam week)", text: $overrideName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Picker("Kind", selection: $overrideKind) {
                        Text("Skip scheduled sessions").tag(ScheduleOverride.Kind.skip)
                        Text("Run a strict profile session").tag(ScheduleOverride.Kind.profile)
                    }
                    .frame(maxWidth: 320)
                    if overrideKind == .profile {
                        Picker("Profile", selection: $overrideProfileID) {
                            ForEach(model.profiles) { profile in
                                Text(profile.name).tag(Optional(profile.id))
                            }
                        }
                        .frame(maxWidth: 260)
                        .disabled(model.profiles.isEmpty)
                        Picker("Strictness", selection: $overrideStrictness) {
                            ForEach(Strictness.allCases, id: \.self) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .frame(maxWidth: 220)
                    }
                    Stepper("Priority \(overridePriority)", value: $overridePriority, in: 0...1000, step: 10)
                }
                HStack {
                    DatePicker("Starts", selection: $overrideStart, displayedComponents: [.date, .hourAndMinute])
                    DatePicker("Ends", selection: $overrideEnd, displayedComponents: [.date, .hourAndMinute])
                }
                Button("Add override") { addOverride() }
                    .disabled(editingDisabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func overrideSummary(_ item: ScheduleOverride) -> String {
        let range = dateRange(item.start, item.end)
        switch item.kind {
        case .skip:
            return "Skip scheduled sessions · \(range)"
        case .profile:
            let profileName = model.profiles.first(where: { $0.id == item.profileID })?.name ?? (item.profileID?.uuidString ?? "no profile")
            return "Strict session for \(profileName) · \(item.strictness.displayName) · priority \(item.priority) · \(range)"
        }
    }

    private func dateRange(_ start: Date, _ end: Date) -> String {
        "\(start.formatted(date: .abbreviated, time: .shortened)) → \(end.formatted(date: .abbreviated, time: .shortened))"
    }

    // MARK: Actions

    private func weekdayBinding(_ day: Weekday) -> Binding<Bool> {
        Binding(
            get: { weekdays.contains(day) },
            set: { isOn in
                if isOn {
                    weekdays.insert(day)
                } else {
                    weekdays.remove(day)
                }
            }
        )
    }

    private func addRule() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            model.message = "Schedule rule was not saved: give the rule a name."
            return
        }
        guard let selectedProfile = profileID else {
            model.message = "Schedule rule was not saved: create a profile first."
            return
        }
        guard !weekdays.isEmpty else {
            model.message = "Schedule rule was not saved: choose at least one weekday."
            return
        }
        let components = Calendar.current.dateComponents([.hour, .minute], from: startDate)
        let start = LocalTime(hour: components.hour ?? 9, minute: components.minute ?? 0)
        let rule = ScheduleRule(
            name: trimmedName,
            profileID: selectedProfile,
            weekdays: weekdays,
            start: start,
            durationMinutes: durationMinutes,
            priority: priority,
            enabled: true,
            timeZoneIdentifier: timeZoneIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            strictness: strictness
        )
        model.saveScheduleRule(rule)
        name = ""
    }

    private func addHoliday() {
        let trimmedName = holidayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            model.message = "Holiday was not saved: give the holiday a name."
            return
        }
        guard holidayEnd > holidayStart else {
            model.message = "Holiday was not saved: the end must be after the start."
            return
        }
        model.saveHoliday(Holiday(name: trimmedName, start: holidayStart, end: holidayEnd))
        holidayName = ""
    }

    private func addOverride() {
        let trimmedName = overrideName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            model.message = "Schedule override was not saved: give the override a name."
            return
        }
        guard overrideEnd > overrideStart else {
            model.message = "Schedule override was not saved: the end must be after the start."
            return
        }
        var selectedProfile: UUID?
        if overrideKind == .profile {
            guard let chosen = overrideProfileID else {
                model.message = "Schedule override was not saved: create a profile first."
                return
            }
            selectedProfile = chosen
        }
        let item = ScheduleOverride(
            name: trimmedName,
            start: overrideStart,
            end: overrideEnd,
            kind: overrideKind,
            profileID: selectedProfile,
            strictness: overrideStrictness,
            priority: overridePriority
        )
        model.saveScheduleOverride(item)
        overrideName = ""
    }
}
