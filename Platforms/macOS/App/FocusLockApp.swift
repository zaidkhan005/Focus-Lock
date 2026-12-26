import SwiftUI
import AppKit
import FocusLockCore
import FocusLockXPC

@main
struct FocusLockApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var activation = ExtensionActivationController()
    @StateObject private var hotkey = GlobalHotkeyController()
    @StateObject private var notifications = BreakNotificationController()
    @StateObject private var update = UpdateController()
    @AppStorage("focuslock.setupCompleted") private var setupCompleted = false
    @State private var showWizard = false
    @State private var showUpdate = false

    var body: some Scene {
        WindowGroup {
            ContentView(showWizard: $showWizard, showUpdate: $showUpdate)
                .environmentObject(model)
                .environmentObject(activation)
                .environmentObject(notifications)
                .environmentObject(update)
                .frame(minWidth: 980, minHeight: 640)
                .task {
                    hotkey.onCapture = { text, priority in
                        model.capture(text: text, tags: [], priority: priority)
                    }
                    hotkey.register()
                    if !setupCompleted {
                        showWizard = true
                    }
                    model.startStatusPolling()
                    model.refresh()
                    activation.refreshStatus()
                }
        }
        .commands {
            CommandMenu("FOCUS LOCK") {
                Button("Setup Wizard…") {
                    showWizard = true
                    model.refresh()
                    activation.refreshStatus()
                }
                Button("Install Update from File…") {
                    update.reset()
                    showUpdate = true
                }
                Button("Refresh") {
                    model.refresh()
                    activation.refreshStatus()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }
}

// MARK: - Root view

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activation: ExtensionActivationController
    @EnvironmentObject private var notifications: BreakNotificationController
    @EnvironmentObject private var update: UpdateController
    @Binding var showWizard: Bool
    @Binding var showUpdate: Bool
    @State private var selection: SidebarItem? = .dashboard
    @State private var captureText = ""
    @State private var capturePriority: CuriosityPriority = .normal
    @State private var showRecovery = false
    @State private var recoveryReason = ""

    enum SidebarItem: String, CaseIterable, Identifiable {
        case dashboard = "Dashboard"
        case profiles = "Profiles"
        case schedule = "Schedule"
        case dependencies = "Dependencies"
        case sessions = "Sessions"
        case logs = "Logs"
        case curiosity = "Curiosity Inbox"
        case setup = "Setup"
        case diagnostics = "Diagnostics"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .dashboard: return "lock.shield"
            case .profiles: return "person.crop.rectangle.stack"
            case .schedule: return "calendar"
            case .dependencies: return "puzzlepiece.extension"
            case .sessions: return "timer"
            case .logs: return "list.bullet.rectangle"
            case .curiosity: return "lightbulb"
            case .setup: return "wand.and.stars"
            case .diagnostics: return "stethoscope"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .listStyle(.sidebar)
            .navigationTitle("FOCUS LOCK")
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Decide before. Enforce during.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !model.daemonReachable {
                        Label("Service not reachable", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let error = model.connectionError {
                        Banner(text: error, style: .warning)
                    }
                    if let message = model.message {
                        Banner(text: message, style: .info)
                    }
                    switch selection ?? .dashboard {
                    case .dashboard: DashboardView()
                    case .profiles: ProfilesView()
                    case .schedule: ScheduleEditorView()
                    case .dependencies: DependencySuggestionsView()
                    case .sessions: SessionsView()
                    case .logs: LogsView()
                    case .curiosity: CuriosityView()
                    case .setup: SetupSummaryView(openWizard: { showWizard = true })
                    case .diagnostics:
                        DiagnosticsView(showRecovery: $showRecovery, recoveryReason: $recoveryReason)
                            .sheet(isPresented: $showRecovery) {
                                RecoverySheet(reason: $recoveryReason) {
                                    model.emergencyRecovery(reason: recoveryReason)
                                    recoveryReason = ""
                                    showRecovery = false
                                } onCancel: {
                                    showRecovery = false
                                }
                            }
                    }
                    CaptureBar(captureText: $captureText, capturePriority: $capturePriority) {
                        model.capture(text: captureText, tags: [], priority: capturePriority)
                        captureText = ""
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle((selection ?? .dashboard).rawValue)
            .toolbar {
                ToolbarItem {
                    Button {
                        model.refresh()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .sheet(isPresented: $showWizard) {
            SetupWizardView(onFinish: { showWizard = false })
                .environmentObject(model)
                .environmentObject(activation)
        }
        .sheet(isPresented: $showUpdate) {
            UpdateSheet(onClose: { showUpdate = false })
                .environmentObject(model)
                .environmentObject(update)
        }
        .onChange(of: model.status) { status in
            notifications.sync(status: status)
        }
        .onAppear {
            notifications.refreshAuthorization()
        }
    }
}

// MARK: - Setup summary (reopens the wizard)

struct SetupSummaryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activation: ExtensionActivationController
    let openWizard: () -> Void

    var body: some View {
        GroupBox("First-run setup") {
            VStack(alignment: .leading, spacing: 8) {
                Text("The setup wizard explains what FOCUS LOCK enforces, installs and enables the two system extensions, and shows whether enforcement is fully or partially active.")
                HStack {
                    Button("Open Setup Wizard…") {
                        activation.refreshStatus()
                        model.requestDaemonRefresh()
                        openWizard()
                    }
                    Button("Open Login Items & Extensions settings") {
                        activation.openExtensionSettings()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Extension status") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Content filter extension: \(activation.filterState.label)")
                Text("Content filter configuration: \(activation.contentFilterEnabled ? "Enabled" : "Not enabled")")
                Text("DNS proxy extension: \(activation.dnsProxyState.label)")
                Text("DNS proxy configuration: \(activation.dnsProxyEnabled ? "Enabled" : "Not enabled")")
                if let message = activation.lastMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                Button("Check again") {
                    activation.refreshStatus()
                    model.requestDaemonRefresh()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Small components

struct Banner: View {
    enum Style { case info, warning }
    let text: String
    let style: Style

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: style == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(style == .warning ? Color.orange : Color.accentColor)
            Text(text).font(.callout)
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(style == .warning ? Color.orange.opacity(0.12) : Color.accentColor.opacity(0.10)))
    }
}

struct HealthBadge: View {
    let overall: OverallEnforcement

    private var color: Color {
        switch overall {
        case .fullyEnforced: return .green
        case .partiallyEnforced: return .yellow
        case .notEnforced, .serviceUnavailable, .permissionRequired, .networkFilteringUnavailable, .applicationControlUnavailable: return .red
        }
    }

    var body: some View {
        Label(overall.displayName, systemImage: overall == .fullyEnforced ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
            .font(.headline)
            .foregroundStyle(color)
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showException = false
    @State private var showBlockedCheck = false

    var body: some View {
        Group {
            if let status = model.status {
            if status.sessionStateCorrupt {
                Banner(text: "Saved strict-session state is damaged. FOCUS LOCK fails closed. Administrator emergency recovery is required from Diagnostics.", style: .warning)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    if status.sessionActive {
                        Label("Strict session active", systemImage: "lock.fill")
                            .font(.title2.bold())
                        HStack(alignment: .firstTextBaseline, spacing: 18) {
                            stat("Profile", status.profileName ?? "—")
                            stat("Remaining", formatRemaining(status.remainingSeconds))
                            stat("Strictness", status.strictness?.displayName ?? "—")
                            stat("Started by", status.scheduled ? "Schedule" : "User")
                        }
                        if status.remainingSource == "wallCheckpointAfterReboot" {
                            Text("This session resumed after a restart from its saved checkpoint.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("There is no stop, pause or shorten control while a strict session runs. The deadline is fixed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let policy = status.breakPolicy,
                           policy.mode == .reminderEvery,
                           let startedAt = status.sessionStartedAt,
                           let deadline = status.deadline {
                            BreakReminderBox(startedAt: startedAt, deadline: deadline, policy: policy)
                        }
                        HStack(alignment: .center, spacing: 10) {
                            Button("Why is a site blocked?…") {
                                showBlockedCheck = true
                            }
                            Text("See the blocking rule, the remaining time and your options for one host. Read-only.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if status.allowTemporaryExceptions == true {
                            HStack(alignment: .center, spacing: 10) {
                                Button("Temporary exception…") {
                                    showException = true
                                }
                                Text("Allow one exact host until the session deadline. It is logged and never outlives the session.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !status.temporaryExceptions.isEmpty {
                            Divider()
                            Text("Temporary exceptions in this session").font(.caption.bold())
                            ForEach(status.temporaryExceptions, id: \.host) { exception in
                                Text("• \(exception.host) — ends \(exception.expiresAt.formatted(date: .omitted, time: .shortened)) or at the session deadline")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Label("No active strict session", systemImage: "lock.open")
                            .font(.title2.bold())
                        Text("Start a strict session from Sessions. Decisions are made before the session; FOCUS LOCK enforces them until the deadline.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Enforcement health") {
                VStack(alignment: .leading, spacing: 8) {
                    HealthBadge(overall: status.healthOverall)
                    ForEach(status.components, id: \.component) { component in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: symbol(for: component.status))
                                .foregroundStyle(color(for: component.status))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(component.component.displayName).font(.callout.bold())
                                Text(component.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !status.missingProtections.isEmpty {
                        Divider()
                        Text("Missing or degraded").font(.caption.bold())
                        ForEach(status.missingProtections, id: \.self) { item in
                            Text("• \(item)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 14) {
                statCard("Blocked attempts (recent)", "\(status.blockedAttempts)")
                statCard("Pending dependency suggestions", "\(status.pendingDependencies)")
                statCard("Curiosity inbox", "\(status.curiosityCount)")
            }
            } else {
                ProgressView("Waiting for the enforcement service…")
            }
        }
        .sheet(isPresented: $showException) {
            TemporaryExceptionSheet(
                onGrant: { host in
                    model.grantTemporaryException(host: host)
                    showException = false
                },
                onCancel: { showException = false }
            )
        }
        .sheet(isPresented: $showBlockedCheck) {
            BlockedSiteSheet(onClose: { showBlockedCheck = false })
                .environmentObject(model)
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit())
        }
    }

    private func statCard(_ title: String, _ value: String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.title.bold().monospacedDigit())
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func symbol(for status: ComponentStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .unavailable: return "xmark.octagon.fill"
        case .permissionRequired: return "hand.raised.fill"
        case .notApplicable: return "minus.circle"
        }
    }

    private func color(for status: ComponentStatus) -> Color {
        switch status {
        case .ok: return .green
        case .degraded: return .yellow
        case .unavailable, .permissionRequired: return .red
        case .notApplicable: return .secondary
        }
    }
}

// MARK: - Profiles

struct ProfilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editorProfile: Profile?
    @State private var editorIsNew = false
    @State private var showEditor = false

    private var sessionActive: Bool { model.status?.sessionActive ?? false }
    private var editingDisabled: Bool { !model.daemonReachable || sessionActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Profiles").font(.title2.bold())
                Spacer()
                Button("New profile…") {
                    editorProfile = Profile(name: "", defaultSessionMinutes: 45)
                    editorIsNew = true
                    showEditor = true
                }
                .disabled(editingDisabled)
            }
            if sessionActive {
                Banner(text: "A strict session is active. Profiles, rules and schedules are locked until the deadline.", style: .info)
            }
            if model.profiles.isEmpty {
                Text("No profiles yet. Create one with “New profile…”. A profile lists the websites and applications that are allowed during a strict session.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.profiles) { profile in
                profileCard(profile)
            }
        }
        .sheet(isPresented: $showEditor) {
            if let profile = editorProfile {
                ProfileEditorSheet(
                    profile: profile,
                    isNew: editorIsNew,
                    onSave: { saved in
                        model.saveProfile(saved)
                        showEditor = false
                    },
                    onDelete: editorIsNew ? nil : {
                        model.deleteProfile(profile)
                        showEditor = false
                    },
                    onCancel: { showEditor = false }
                )
            }
        }
    }

    private func profileCard(_ profile: Profile) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(profile.name).font(.headline)
                    Text(profile.strictness.displayName).font(.caption.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Edit…") {
                        editorProfile = profile
                        editorIsNew = false
                        showEditor = true
                    }
                    .disabled(editingDisabled)
                }
                websiteSummary(profile)
                applicationSummary(profile)
                breakSummary(profile)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func websiteSummary(_ profile: Profile) -> some View {
        Text("Website rules").font(.caption.bold())
        if profile.websiteRules.isEmpty {
            Text("Deny all websites (default deny).").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(profile.websiteRules) { rule in
            Text("• \(rule.describe())").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func applicationSummary(_ profile: Profile) -> some View {
        if profile.enforceApplicationAllowlist {
            Text("Application allowlist enforced").font(.caption.bold())
            if profile.applicationRules.isEmpty {
                Text("No application rules: all applications are blocked during a session.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(profile.applicationRules) { rule in
                Text("• \(rule.action == .allow ? "Allow" : "Block") \(rule.displayName) (\(rule.bundleIdentifier))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func breakSummary(_ profile: Profile) -> some View {
        if profile.breakPolicy.mode == .reminderEvery {
            Text("Break reminder every \(profile.breakPolicy.intervalMinutes ?? 0) minute(s). A break never unlocks.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let env = profile.studyEnvironment {
            Text("Study environment: \(env.name) — \(env.applicationBundleIdentifiers.count) application(s), \(env.localFilePaths.count) local file(s), \(env.lectureURLs.count) lecture URL(s).")
                .font(.caption).foregroundStyle(.secondary)
        }
        if profile.allowTemporaryExceptions {
            Text("Temporary exceptions are allowed during a strict session (exact host only; logged; never outlives the session).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Dependency suggestions

/// Lists domains that were blocked while a strict session was active and that
/// may be needed by an allowed website. Nothing is allowed automatically.
/// Approval adds an exact allow rule to the profile and is refused by the
/// daemon during an active strict session.
struct DependencySuggestionsView: View {
    @EnvironmentObject private var model: AppModel

    private var sessionActive: Bool { model.status?.sessionActive ?? false }
    private var approvingDisabled: Bool { !model.daemonReachable || sessionActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dependency suggestions").font(.title2.bold())
            Text("When a strict session blocks a domain that may be needed by an allowed website, FOCUS LOCK suggests it here. Nothing is allowed automatically. Approve only domains you recognise.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if sessionActive {
                Banner(text: "A strict session is active. Approving a dependency is locked until the deadline. You can reject suggestions at any time.", style: .info)
            }
            if model.dependencySuggestions.isEmpty {
                Text("No dependency suggestions yet.").foregroundStyle(.secondary)
            }
            ForEach(model.dependencySuggestions) { suggestion in
                suggestionRow(suggestion)
            }
        }
        .onAppear { model.fetchDependencySuggestions() }
    }

    private func suggestionRow(_ suggestion: DependencySuggestion) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(suggestion.host).font(.headline)
                        Text(suggestion.status.rawValue)
                            .font(.caption.bold())
                            .foregroundStyle(statusColor(suggestion.status))
                    }
                    Text(detail(suggestion))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(suggestion.explanation).font(.caption)
                }
                Spacer()
                if suggestion.status == .pending {
                    Button("Approve") {
                        model.approveDependency(id: suggestion.id)
                    }
                    .disabled(approvingDisabled)
                    Button("Reject", role: .destructive) {
                        model.rejectDependency(id: suggestion.id)
                    }
                    .disabled(!model.daemonReachable)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detail(_ suggestion: DependencySuggestion) -> String {
        let profileName = model.profiles.first(where: { $0.id == suggestion.profileID })?.name ?? suggestion.profileID.uuidString
        var parts: [String] = [
            profileName,
            "confidence \(suggestion.confidence.rawValue)",
            "blocked \(suggestion.blockedCount)x",
            "last seen \(suggestion.lastSeen.formatted(date: .abbreviated, time: .shortened))"
        ]
        if let related = suggestion.relatedAllowedDomain {
            parts.append("related to \(related)")
        }
        if !suggestion.sourceApplications.isEmpty {
            parts.append("apps: " + suggestion.sourceApplications.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    private func statusColor(_ status: DependencyStatus) -> Color {
        switch status {
        case .pending: return .orange
        case .approved: return .green
        case .rejected: return .gray
        }
    }
}

// MARK: - Sessions

struct SessionsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pendingProfile: Profile?
    @State private var minutes = 45

    var body: some View {
        if let status = model.status, status.sessionActive {
            Banner(text: "A strict session is active. View remaining time on the Dashboard. No exit control exists by design.", style: .info)
        }
        ForEach(model.profiles) { profile in
            GroupBox(profile.name) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.strictness.displayName).font(.caption.bold())
                        Text("\(profile.websiteRules.filter { $0.action == .allow }.count) allowed website rule(s)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Start strict session…") {
                        pendingProfile = profile
                        minutes = profile.defaultSessionMinutes ?? 45
                    }
                    .disabled((model.status?.sessionActive ?? true) || !model.daemonReachable)
                    Button("Open study environment") {
                        model.openStudyEnvironment(profileID: profile.id)
                    }
                    .disabled(!model.daemonReachable)
                }
            }
        }
        .confirmationDialog(
            "Start a strict session?",
            isPresented: Binding(get: { pendingProfile != nil }, set: { if !$0 { pendingProfile = nil } }),
            presenting: pendingProfile
        ) { profile in
            Button("Start \(minutes) minute strict session") {
                model.startStrictSession(profileID: profile.id, minutes: minutes)
                pendingProfile = nil
            }
            Button("Cancel", role: .cancel) { pendingProfile = nil }
        } message: { profile in
            Text("Profile: \(profile.name). Once the session starts, it cannot be stopped, paused, shortened, or switched to another profile until the deadline. Closing this app does not end it. A restart does not reset it.")
        }
    }
}

// MARK: - Logs

struct LogsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent log entries").font(.headline)
                Spacer()
                Button("Export CSV") { model.exportLogs(format: .csv) }
                    .disabled(!model.daemonReachable)
                Button("Export JSON") { model.exportLogs(format: .json) }
                    .disabled(!model.daemonReachable)
            }
            Text("The list shows the newest 100 entries. Export writes the full local log to a file you choose. Logs stay on this Mac; nothing is uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        if model.logs.isEmpty {
            Text("No log entries.").foregroundStyle(.secondary)
        }
        ForEach(model.logs) { entry in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(entry.result.rawValue.uppercased())
                        .font(.caption.bold())
                        .foregroundStyle(entry.result == .blocked ? Color.red : (entry.result == .allowed ? Color.green : Color.secondary))
                    Text("\(entry.category.rawValue)/\(entry.mechanism)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(entry.timestamp.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
                Text(entry.destination).font(.callout.bold())
                Text(entry.reason).font(.caption)
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
                if let uncertainty = entry.failureOrUncertainty, !uncertainty.isEmpty {
                    Text("Uncertainty: \(uncertainty)").font(.caption2).foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 4)
            Divider()
        }
        }
    }
}

// MARK: - Curiosity

struct CuriosityView: View {
    @EnvironmentObject private var model: AppModel
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Captured ideas: \(model.curiosityItems.count)").font(.headline)
                Spacer()
                TextField("Search ideas and tags", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit { model.fetchCuriosity(search: search) }
                Button("Search") { model.fetchCuriosity(search: search) }
                Button("Show all") {
                    search = ""
                    model.fetchCuriosity(search: "")
                }
                Button("Export CSV") { model.exportCuriosity(format: .csv) }
                    .disabled(!model.daemonReachable)
                Button("Export JSON") { model.exportCuriosity(format: .json) }
                    .disabled(!model.daemonReachable)
            }
            Text("Use the capture bar below, or press ⌥⌘I from any application while FOCUS LOCK is running. Capturing never opens a browser and never changes the session. Review and delete ideas here. Export writes the whole inbox to a CSV or JSON file you choose; nothing is uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.curiosityItems.isEmpty {
                Text("No captured ideas match.").foregroundStyle(.secondary)
            }
            ForEach(model.curiosityItems) { item in
                curiosityRow(item)
            }
        }
    }

    private func curiosityRow(_ item: CuriosityItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                    Text(curiosityDetail(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !item.reviewed {
                    Button("Mark reviewed") {
                        model.setCuriosityReviewed(id: item.id, reviewed: true)
                    }
                }
                Button("Delete", role: .destructive) {
                    model.deleteCuriosity(id: item.id)
                }
            }
            Divider()
        }
    }

    private func curiosityDetail(_ item: CuriosityItem) -> String {
        var parts: [String] = [
            item.createdAt.formatted(date: .abbreviated, time: .shortened),
            item.priority.rawValue,
            item.reviewed ? "reviewed" : "new"
        ]
        if let profileName = item.profileName { parts.append("profile: \(profileName)") }
        if !item.tags.isEmpty { parts.append("tags: " + item.tags.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

struct CaptureBar: View {
    @Binding var captureText: String
    @Binding var capturePriority: CuriosityPriority
    let onCapture: () -> Void

    var body: some View {
        GroupBox("Curiosity capture — write the idea, do not chase it") {
            HStack {
                TextField("What do you want to look up after the session?", text: $captureText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onCapture)
                Picker("Priority", selection: $capturePriority) {
                    Text("Low").tag(CuriosityPriority.low)
                    Text("Normal").tag(CuriosityPriority.normal)
                    Text("High").tag(CuriosityPriority.high)
                }
                .frame(width: 120)
                Button("Capture") { onCapture() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

// MARK: - Diagnostics

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showRecovery: Bool
    @Binding var recoveryReason: String

    var body: some View {
        GroupBox("Service") {
            VStack(alignment: .leading, spacing: 6) {
                Text("XPC service: \(focusLockDaemonServiceName)")
                Text("Daemon reachable: \(model.daemonReachable ? "yes" : "no")")
                Text("Local block page (loopback only): http://\(focusLockBlockPageHost):\(focusLockBlockPagePort)/blocked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let status = model.status {
                    Text("Health check time: \(status.generatedAt.formatted(date: .abbreviated, time: .standard))")
                    Text("Last status generation: \(status.generatedAt.formatted(date: .omitted, time: .standard))")
                }
                Text("The app is an unprivileged client. The daemon owns the database and session state, so closing or force-quitting the app does not release a strict session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Emergency recovery") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Emergency recovery ends an active strict session early. It always requires administrator authorization from macOS, and it is always logged. It is not a stop button.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Emergency recovery…", role: .destructive) {
                    showRecovery = true
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct RecoverySheet: View {
    @Binding var reason: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Emergency recovery").font(.title2.bold())
            Text("This ends the active strict session early. macOS will ask for administrator credentials. The action and your reason are saved in the local log.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Reason (required)", text: $reason)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Continue to administrator approval", action: onConfirm)
                    .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

/// Sheet for granting one exact-host temporary exception during an active
/// strict session. The daemon checks the frozen profile policy and the host
/// format, writes the policy file, and logs the grant. There is no control
/// here that changes the deadline or ends the session.
struct TemporaryExceptionSheet: View {
    @State private var host = ""
    let onGrant: (String) -> Void
    let onCancel: () -> Void

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Temporary exception").font(.title2.bold())
            Text("A temporary exception allows one exact host name for the rest of this strict session. It ends at the session deadline at the latest, cannot contain a wildcard, and is saved in the local log. Use it only for a site your profile allows you to open for study.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Exact host (for example example.com)", text: $host)
                .textFieldStyle(.roundedBorder)
            Text("The rest of the profile stays locked. The deadline does not change.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Grant exception") {
                    onGrant(trimmedHost)
                }
                .disabled(trimmedHost.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

/// Read-only "why is this blocked?" lookup for one host during an active
/// strict session. It shows the core's blocked-page information and offers
/// only safe actions: capture the idea as curiosity, or grant an exact-host
/// temporary exception when the frozen profile allows it.
struct BlockedSiteSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var host = ""
    @State private var info: BlockedPageInfo?
    @State private var result: String?
    let onClose: () -> Void

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Why is a site blocked?").font(.title2.bold())
            Text("Enter one host name to see the rule that blocks it, the remaining time and the options your profile allows. This check changes nothing.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Host (for example example.com)", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { check() }
                Button("Check") { check() }
                    .disabled(trimmedHost.isEmpty)
            }
            if let info = info {
                Divider()
                Text(info.domain).font(.headline)
                Text(info.message).font(.callout)
                Text("Profile: \(info.profileName) · Rule: \(info.ruleDescription) · Remaining: \(formatRemaining(info.remainingSeconds))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Capture as curiosity") {
                        model.capture(text: "Look up \(info.domain)", tags: [], priority: .normal)
                        result = "Idea saved locally. Return to your work."
                    }
                    if info.temporaryExceptionAllowed {
                        Button("Grant temporary exception") {
                            model.grantTemporaryException(host: info.domain)
                            result = "Temporary exception request sent for “\(info.domain)”. See the Dashboard banner for the answer."
                        }
                    }
                    Button("Open local block page") {
                        if let url = focusLockBlockPageURL(forHost: info.domain) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Text(info.temporaryExceptionAllowed ? "A temporary exception allows this exact host until the session deadline. It is logged." : "This profile does not allow temporary exceptions. Capture the idea and return to your work.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let result = result {
                Text(result).font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Close", action: onClose)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func check() {
        let query = trimmedHost
        guard !query.isEmpty else { return }
        info = nil
        result = nil
        model.checkBlockedPage(host: query) { found, error in
            if let error = error {
                result = "The check failed: \(error)"
            } else if let found = found {
                info = found
            } else {
                result = "“\(query)” is not blocked by the current strict session, or no strict session is active."
            }
        }
    }
}

// MARK: - Manual update sheet

/// "Install Update from File…" sheet. The updater is manual and offline: the
/// user downloads a release in a browser, selects it here, FOCUS LOCK
/// verifies the signature, Team ID, embedded extensions and version, and
/// the daemon installs the verified app bundle. No network request is made.
struct UpdateSheet: View {
    @EnvironmentObject private var update: UpdateController
    @EnvironmentObject private var model: AppModel
    let onClose: () -> Void

    private var isWorking: Bool {
        if case .working = update.phase { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Install update from file").font(.title2.bold())
            Text("Installed version: \(update.currentVersionText)")
                .font(.callout)
            Text("FOCUS LOCK does not check the internet and does not download updates. Download a newer signed release in your browser, then select the .zip, .dmg or FOCUS LOCK.app here. The update is accepted only when it is signed by the same Developer ID Team ID as this app, contains both system extensions signed by that Team ID, and is newer than the installed version. The daemon installs it and refuses while a strict session is active.")
                .font(.caption)
                .foregroundStyle(.secondary)
            phaseView
            HStack {
                Button("Choose update file…") {
                    update.chooseUpdate()
                }
                .disabled(isWorking)
                if case .verified = update.phase {
                    Button("Install update") {
                        update.install(using: model)
                    }
                }
                Spacer()
                Button("Close") {
                    update.reset()
                    onClose()
                }
            }
        }
        .padding(24)
        .frame(width: 620)
    }

    @ViewBuilder
    private var phaseView: some View {
        switch update.phase {
        case .idle:
            EmptyView()
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text).font(.callout)
            }
        case .verified(_, let shortVersion, let build):
            Banner(text: "Verified: version \(shortVersion ?? "?") (build \(build.map(String.init) ?? "?")). Ready to install. The daemon verifies it again and refuses during a strict session.", style: .info)
        case .installed:
            Banner(text: "Update installed in /Applications. Quit FOCUS LOCK and open it again to use the new version. If the release notes list daemon changes, also run: sudo scripts/install-daemon.sh", style: .info)
        case .failed(let message):
            Banner(text: message, style: .warning)
        }
    }
}

func formatRemaining(_ seconds: Double) -> String {
    let total = Int(max(0, seconds).rounded(.up))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 { return String(format: "%dh %02dm %02ds", hours, minutes, secs) }
    return String(format: "%02dm %02ds", minutes, secs)
}

/// Break reminder display for an active strict session. It only computes a
/// reminder time from the frozen break policy; it has no control that can
/// unlock the session.
struct BreakReminderBox: View {
    let startedAt: Date
    let deadline: Date
    let policy: BreakPolicy

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            let next = BreakReminder.nextReminder(startedAt: startedAt, deadline: deadline, policy: policy, now: context.date)
            VStack(alignment: .leading, spacing: 2) {
                if let next = next {
                    Text("Next break reminder: \(next.formatted(date: .omitted, time: .shortened)) (in \(formatRemaining(next.timeIntervalSince(context.date))))")
                        .font(.caption.bold())
                } else {
                    Text("No more break reminders before the deadline.").font(.caption.bold())
                }
                Text("A break reminder is only a prompt to rest. It never unlocks websites, applications or the timer.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
