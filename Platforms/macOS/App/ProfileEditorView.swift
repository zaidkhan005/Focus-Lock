import SwiftUI
import FocusLockCore

/// Profile editor sheet: name, strictness, website rules, application rules
/// and break policy. Saving goes through the daemon's `saveProfile` XPC
/// method, which refuses changes during an active strict session.
struct ProfileEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft: Profile
    let isNew: Bool
    let onSave: (Profile) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void
    @State private var newWebsitePattern = ""
    @State private var newWebsiteAction: DomainRuleAction = .allow
    @State private var newWebsitePriority = 100
    @State private var newBundleIdentifier = ""
    @State private var newAppName = ""
    @State private var newAppAction: ApplicationRuleAction = .allow
    @State private var newStudyBundleID = ""
    @State private var newStudyPath = ""
    @State private var newStudyURL = ""
    @State private var formError: String?

    init(
        profile: Profile,
        isNew: Bool,
        onSave: @escaping (Profile) -> Void,
        onDelete: (() -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: profile)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    private var trimmedName: String {
        draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New profile" : "Edit profile")
                .font(.title2.bold())
                .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    basicsSection
                    websiteRulesSection
                    applicationSection
                    studyEnvironmentSection
                    breakSection
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 760, height: 660)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let formError = formError {
                Text(formError).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if let onDelete = onDelete {
                    Button("Delete profile", role: .destructive, action: onDelete)
                        .disabled(model.status?.sessionActive ?? true)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                Button(isNew ? "Create profile" : "Save changes") {
                    onSave(draft)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(16)
    }

    // MARK: Basics

    private var basicsSection: some View {
        GroupBox("Basics") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Profile name", text: $draft.name)
                    .textFieldStyle(.roundedBorder)
                Picker("Strictness", selection: $draft.strictness) {
                    ForEach(Strictness.allCases, id: \.self) { strictness in
                        Text(strictness.displayName).tag(strictness)
                    }
                }
                Stepper(
                    "Default session: \(draft.defaultSessionMinutes ?? 45) minute(s)",
                    value: Binding(
                        get: { draft.defaultSessionMinutes ?? 45 },
                        set: { draft.defaultSessionMinutes = $0 }
                    ),
                    in: 5...720,
                    step: 5
                )
                Toggle("Allow temporary exceptions during a strict session", isOn: $draft.allowTemporaryExceptions)
                Toggle("Enforce the application allowlist", isOn: $draft.enforceApplicationAllowlist)
                Toggle("Log decisions in the local log", isOn: $draft.loggingEnabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Website rules

    private var websiteRulesSection: some View {
        GroupBox("Website rules (deny by default)") {
            VStack(alignment: .leading, spacing: 8) {
                Text("A host is allowed only when an allow rule matches. Use an exact host, wildcard subdomains (*.example.com), or an IP address. HTTPS page paths are never inspected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if draft.websiteRules.isEmpty {
                    Text("No rules: all websites are blocked during a strict session.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(draft.websiteRules) { rule in
                    HStack {
                        Text(rule.describe()).font(.caption)
                        Spacer()
                        Button("Remove") {
                            draft.websiteRules.removeAll { $0.id == rule.id }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("example.com or *.example.com", text: $newWebsitePattern)
                        .textFieldStyle(.roundedBorder)
                    Picker("Action", selection: $newWebsiteAction) {
                        Text("Allow").tag(DomainRuleAction.allow)
                        Text("Block").tag(DomainRuleAction.deny)
                    }
                    .labelsHidden()
                    .frame(width: 90)
                    Stepper("Priority \(newWebsitePriority)", value: $newWebsitePriority, in: 0...1000, step: 10)
                    Button("Add rule") { addWebsiteRule() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Application rules

    @ViewBuilder
    private var applicationSection: some View {
        if draft.enforceApplicationAllowlist {
            GroupBox("Application rules") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("When the allowlist is enforced, only listed applications may run during a session. Prohibited applications are terminated after launch; launch prevention is not available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if draft.applicationRules.isEmpty {
                        Text("No application rules: every application is blocked during a strict session.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(draft.applicationRules) { rule in
                        HStack {
                            Text("\(rule.action == .allow ? "Allow" : "Block") — \(rule.displayName) (\(rule.bundleIdentifier))").font(.caption)
                            Spacer()
                            Button("Remove") {
                                draft.applicationRules.removeAll { $0.id == rule.id }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("Bundle ID (com.apple.Safari)", text: $newBundleIdentifier)
                            .textFieldStyle(.roundedBorder)
                        TextField("Name (optional)", text: $newAppName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160)
                        Picker("Action", selection: $newAppAction) {
                            Text("Allow").tag(ApplicationRuleAction.allow)
                            Text("Block").tag(ApplicationRuleAction.deny)
                        }
                        .labelsHidden()
                        .frame(width: 90)
                        Button("Add") { addApplicationRule() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Study environment

    @ViewBuilder
    private var studyEnvironmentSection: some View {
        GroupBox("Study environment (optional)") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Enable the study-environment launcher for this profile", isOn: studyEnvironmentBinding)
                if draft.studyEnvironment != nil {
                    studyEnvironmentFields
                }
                Text("The launcher opens only items the profile allows. Local files work offline; lecture URLs need internet. Missing or blocked items are listed and never opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var studyEnvironmentFields: some View {
        Group {
            TextField("Environment name", text: Binding(
                get: { draft.studyEnvironment?.name ?? "" },
                set: { draft.studyEnvironment?.name = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            Text("Applications (bundle identifiers)").font(.caption.bold())
            ForEach(draft.studyEnvironment?.applicationBundleIdentifiers ?? [], id: \.self) { bundleID in
                HStack {
                    Text(bundleID).font(.caption)
                    Spacer()
                    Button("Remove") { removeStudyApplication(bundleID) }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Bundle ID (com.apple.Preview)", text: $newStudyBundleID)
                    .textFieldStyle(.roundedBorder)
                Button("Add application") { addStudyApplication() }
            }
        }
        Group {
            Text("Local files").font(.caption.bold())
            ForEach(draft.studyEnvironment?.localFilePaths ?? [], id: \.self) { path in
                HStack {
                    Text(path).font(.caption)
                    Spacer()
                    Button("Remove") { removeStudyPath(path) }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Local path (/Users/me/Documents/notes.pdf)", text: $newStudyPath)
                    .textFieldStyle(.roundedBorder)
                Button("Add file") { addStudyPath() }
            }
        }
        Group {
            Text("Lecture URLs").font(.caption.bold())
            ForEach(draft.studyEnvironment?.lectureURLs ?? [], id: \.self) { url in
                HStack {
                    Text(url.absoluteString).font(.caption)
                    Spacer()
                    Button("Remove") { removeStudyURL(url) }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Lecture URL (https://lectures.example.com/week1)", text: $newStudyURL)
                    .textFieldStyle(.roundedBorder)
                Button("Add URL") { addStudyURL() }
            }
        }
    }

    private var studyEnvironmentBinding: Binding<Bool> {
        Binding(
            get: { draft.studyEnvironment != nil },
            set: { enabled in
                if enabled {
                    ensureStudyEnvironment()
                } else {
                    draft.studyEnvironment = nil
                }
            }
        )
    }

    private func ensureStudyEnvironment() {
        if draft.studyEnvironment == nil {
            draft.studyEnvironment = StudyEnvironment(name: "Study environment")
        }
    }

    private func addStudyApplication() {
        let bundle = newStudyBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty else {
            formError = "Enter an application bundle identifier, for example com.apple.Preview."
            return
        }
        ensureStudyEnvironment()
        if draft.studyEnvironment?.applicationBundleIdentifiers.contains(bundle) != true {
            draft.studyEnvironment?.applicationBundleIdentifiers.append(bundle)
        }
        newStudyBundleID = ""
        formError = nil
    }

    private func removeStudyApplication(_ bundleID: String) {
        draft.studyEnvironment?.applicationBundleIdentifiers.removeAll { $0 == bundleID }
    }

    private func addStudyPath() {
        let path = newStudyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            formError = "Enter the path of a local file or folder."
            return
        }
        ensureStudyEnvironment()
        if draft.studyEnvironment?.localFilePaths.contains(path) != true {
            draft.studyEnvironment?.localFilePaths.append(path)
        }
        newStudyPath = ""
        formError = nil
    }

    private func removeStudyPath(_ path: String) {
        draft.studyEnvironment?.localFilePaths.removeAll { $0 == path }
    }

    private func addStudyURL() {
        let trimmed = newStudyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            formError = "Enter a lecture URL that starts with https:// and has a host name."
            return
        }
        ensureStudyEnvironment()
        if draft.studyEnvironment?.lectureURLs.contains(url) != true {
            draft.studyEnvironment?.lectureURLs.append(url)
        }
        newStudyURL = ""
        formError = nil
    }

    private func removeStudyURL(_ url: URL) {
        draft.studyEnvironment?.lectureURLs.removeAll { $0 == url }
    }

    // MARK: Breaks

    private var breakSection: some View {
        GroupBox("Breaks") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Break reminder", selection: breakModeBinding) {
                    Text("No break reminders").tag(BreakPolicy.Mode.none)
                    Text("Remind me at an interval").tag(BreakPolicy.Mode.reminderEvery)
                }
                if draft.breakPolicy.mode == .reminderEvery {
                    Stepper(
                        "Reminder interval: \(draft.breakPolicy.intervalMinutes ?? 25) minute(s)",
                        value: Binding(
                            get: { draft.breakPolicy.intervalMinutes ?? 25 },
                            set: { draft.breakPolicy.intervalMinutes = $0 }
                        ),
                        in: 5...180,
                        step: 5
                    )
                    Stepper(
                        "Break length: \(draft.breakPolicy.lengthMinutes ?? 5) minute(s)",
                        value: Binding(
                            get: { draft.breakPolicy.lengthMinutes ?? 5 },
                            set: { draft.breakPolicy.lengthMinutes = $0 }
                        ),
                        in: 1...60,
                        step: 1
                    )
                }
                Toggle("Show break reminders as macOS notifications", isOn: $draft.notificationsEnabled)
                Text("A break reminder is only a prompt to rest your eyes. It appears in the FOCUS LOCK window and, if allowed here and in System Settings → Notifications, as a local notification while the app runs. It never unlocks websites, applications or the timer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var breakModeBinding: Binding<BreakPolicy.Mode> {
        Binding(
            get: { draft.breakPolicy.mode },
            set: { mode in
                if mode == .reminderEvery {
                    draft.breakPolicy = BreakPolicy(
                        mode: .reminderEvery,
                        intervalMinutes: draft.breakPolicy.intervalMinutes ?? 25,
                        lengthMinutes: draft.breakPolicy.lengthMinutes ?? 5
                    )
                } else {
                    draft.breakPolicy = .none
                }
            }
        )
    }

    // MARK: Editing helpers

    private func addWebsiteRule() {
        let pattern = newWebsitePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let rule = try DomainRule(rawPattern: pattern, action: newWebsiteAction, priority: newWebsitePriority)
            draft.websiteRules.append(rule)
            newWebsitePattern = ""
            formError = nil
        } catch {
            formError = error.localizedDescription
        }
    }

    private func addApplicationRule() {
        let bundle = newBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty else {
            formError = "Enter an application bundle identifier, for example com.apple.Safari."
            return
        }
        let rule = ApplicationRule(bundleIdentifier: bundle, displayName: newAppName, action: newAppAction)
        draft.applicationRules.append(rule)
        newBundleIdentifier = ""
        newAppName = ""
        formError = nil
    }
}
