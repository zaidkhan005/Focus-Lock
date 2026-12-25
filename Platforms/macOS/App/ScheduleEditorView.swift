import SwiftUI
import FocusLockCore

/// Weekly schedule editor. A schedule rule starts a strict session
/// automatically inside its time window. Rules are stored by the daemon and
/// are locked during an active strict session. Holidays and one-off overrides
/// are managed with the command-line client for now.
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
        }
        .onAppear {
            if profileID == nil {
                profileID = model.profiles.first?.id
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
}
