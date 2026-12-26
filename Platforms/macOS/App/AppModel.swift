import Foundation
import SwiftUI
import AppKit
import FocusLockCore
import FocusLockXPC

/// Connection from the unprivileged app to the root enforcement daemon.
/// The app never writes the database and has no XPC method that can stop,
/// pause or shorten a strict session.
final class AppModel: ObservableObject {
    @Published var status: DaemonStatusPayload?
    @Published var profiles: [Profile] = []
    @Published var scheduleRules: [ScheduleRule] = []
    @Published var holidays: [Holiday] = []
    @Published var scheduleOverrides: [ScheduleOverride] = []
    @Published var dependencySuggestions: [DependencySuggestion] = []
    @Published var curiosityItems: [CuriosityItem] = []
    @Published var logs: [LogEntry] = []
    @Published var connectionError: String?
    @Published var message: String?
    @Published var daemonReachable = false

    private var connection: NSXPCConnection?
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private func proxy() -> FocusLockDaemonProtocol? {
        if connection == nil {
            let newConnection = NSXPCConnection(machServiceName: focusLockDaemonServiceName, options: [])
            newConnection.remoteObjectInterface = NSXPCInterface(with: FocusLockDaemonProtocol.self)
            newConnection.invalidationHandler = { [weak self] in
                DispatchQueue.main.async {
                    self?.daemonReachable = false
                    self?.connectionError = "The enforcement service is not reachable. Strict sessions cannot be started or verified."
                }
            }
            newConnection.interruptionHandler = { [weak self] in
                DispatchQueue.main.async { self?.daemonReachable = false }
            }
            newConnection.resume()
            connection = newConnection
        }
        return connection?.remoteObjectProxyWithErrorHandler { [weak self] error in
            DispatchQueue.main.async {
                self?.daemonReachable = false
                self?.connectionError = error.localizedDescription
            }
        } as? FocusLockDaemonProtocol
    }

    private var statusTimer: DispatchSourceTimer?

    /// Polls the daemon status every two seconds while the app runs, so the
    /// Dashboard deadline, health and break notifications follow sessions
    /// started by the schedule or ended at the deadline. Only the small
    /// status payload is fetched here; lists reload on `refresh()`.
    func startStatusPolling() {
        guard statusTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(400))
        timer.setEventHandler { [weak self] in
            self?.refreshStatus()
        }
        timer.resume()
        statusTimer = timer
    }

    /// Fetches only the daemon status payload.
    func refreshStatus() {
        guard let proxy = proxy() else { return }
        proxy.fetchStatus { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.daemonReachable = false
                    self.connectionError = error
                    return
                }
                self.daemonReachable = true
                self.connectionError = nil
                if let data = data, let payload = try? self.decoder.decode(DaemonStatusPayload.self, from: data) {
                    self.status = payload
                }
            }
        }
    }

    func refresh() {
        guard let proxy = proxy() else { return }
        refreshStatus()
        proxy.fetchProfiles { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let profiles = try? self.decoder.decode([Profile].self, from: data) else { return }
                self.profiles = profiles
            }
        }
        fetchLogs()
        fetchSchedule()
        fetchDependencySuggestions()
        fetchCuriosity(search: "")
    }

    /// Asks the daemon to refresh session state, rewrite the policy file and
    /// re-run its enforcement health checks, then reloads the app's view.
    func requestDaemonRefresh() {
        guard let proxy = proxy() else { return }
        proxy.refresh { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self?.refresh()
            }
        }
    }

    func fetchLogs() {
        guard let proxy = proxy() else { return }
        proxy.fetchRecentLogs(100) { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let entries = try? self.decoder.decode([LogEntry].self, from: data) else { return }
                self.logs = entries
            }
        }
    }

    func startStrictSession(profileID: UUID, minutes: Int) {
        guard let proxy = proxy() else { return }
        proxy.startSession(profileID: profileID.uuidString, durationSeconds: Double(minutes * 60)) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    self?.message = "Session was not started: \(error)"
                } else {
                    self?.message = "Strict session started. It cannot be stopped, paused or shortened before the deadline."
                }
                self?.refresh()
            }
        }
    }

    func capture(text: String, tags: [String], priority: CuriosityPriority) {
        guard let proxy = proxy() else { return }
        proxy.captureCuriosity(text: text, tags: tags, priority: priority.rawValue) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    self?.message = "Idea was not saved: \(error)"
                } else {
                    self?.message = "Idea saved locally. Return to your work."
                }
                self?.refresh()
            }
        }
    }

    func emergencyRecovery(reason: String) {
        guard let proxy = proxy() else { return }
        proxy.emergencyRecovery(reason: reason) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    self?.message = error
                } else {
                    self?.message = "Emergency recovery completed and logged."
                }
                self?.refresh()
            }
        }
    }

    /// Grants a temporary exception for one exact host during the active
    /// strict session. The daemon decides: it refuses the request when the
    /// frozen profile does not allow exceptions, when the host is not a valid
    /// exact host, or when no session is active.
    func grantTemporaryException(host: String) {
        guard let proxy = proxy() else { return }
        proxy.grantTemporaryException(host: host) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.message = "Temporary exception was not granted: \(error)"
                } else if let data = data, let exception = try? self.decoder.decode(TemporaryException.self, from: data) {
                    self.message = "Temporary exception granted for “\(exception.host)”. It ends at \(exception.expiresAt.formatted(date: .omitted, time: .shortened)) or at the session deadline, whichever is first. It is logged."
                } else {
                    self.message = "Temporary exception request finished, but the answer could not be read."
                }
                self.refresh()
            }
        }
    }

    // MARK: - Profile and rule editing

    /// Creates or updates a profile. The daemon refuses the change during a
    /// strict session and returns the reason as the error text.
    func saveProfile(_ profile: Profile) {
        guard let proxy = proxy(), let data = try? encoder.encode(profile) else { return }
        proxy.saveProfile(data) { [weak self] _, error in
            DispatchQueue.main.async {
                self?.message = error.map { "Profile was not saved: \($0)" } ?? "Profile “\(profile.name)” saved."
                self?.refresh()
            }
        }
    }

    func deleteProfile(_ profile: Profile) {
        guard let proxy = proxy() else { return }
        proxy.deleteProfile(id: profile.id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Profile was not deleted: \($0)" } ?? "Profile “\(profile.name)” deleted."
                self?.refresh()
            }
        }
    }

    // MARK: - Schedule editing

    func fetchSchedule() {
        guard let proxy = proxy() else { return }
        proxy.fetchSchedule { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let rules = try? self.decoder.decode([ScheduleRule].self, from: data) else { return }
                self.scheduleRules = rules
            }
        }
        fetchHolidays()
        fetchScheduleOverrides()
    }

    func fetchHolidays() {
        guard let proxy = proxy() else { return }
        proxy.fetchHolidays { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let holidays = try? self.decoder.decode([Holiday].self, from: data) else { return }
                self.holidays = holidays
            }
        }
    }

    func saveHoliday(_ holiday: Holiday) {
        guard let proxy = proxy(), let data = try? encoder.encode(holiday) else { return }
        proxy.saveHoliday(data) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Holiday was not saved: \($0)" } ?? "Holiday “\(holiday.name)” saved."
                self?.fetchHolidays()
            }
        }
    }

    func deleteHoliday(_ holiday: Holiday) {
        guard let proxy = proxy() else { return }
        proxy.deleteHoliday(id: holiday.id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Holiday was not deleted: \($0)" } ?? "Holiday “\(holiday.name)” deleted."
                self?.fetchHolidays()
            }
        }
    }

    func fetchScheduleOverrides() {
        guard let proxy = proxy() else { return }
        proxy.fetchScheduleOverrides { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let overrides = try? self.decoder.decode([ScheduleOverride].self, from: data) else { return }
                self.scheduleOverrides = overrides
            }
        }
    }

    func saveScheduleOverride(_ override: ScheduleOverride) {
        guard let proxy = proxy(), let data = try? encoder.encode(override) else { return }
        proxy.saveScheduleOverride(data) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Schedule override was not saved: \($0)" } ?? "Schedule override “\(override.name)” saved."
                self?.fetchScheduleOverrides()
            }
        }
    }

    func deleteScheduleOverride(_ override: ScheduleOverride) {
        guard let proxy = proxy() else { return }
        proxy.deleteScheduleOverride(id: override.id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Schedule override was not deleted: \($0)" } ?? "Schedule override “\(override.name)” deleted."
                self?.fetchScheduleOverrides()
            }
        }
    }

    // MARK: - Dependency suggestions

    func fetchDependencySuggestions(status: DependencyStatus? = nil) {
        guard let proxy = proxy() else { return }
        proxy.fetchDependencySuggestions(status?.rawValue ?? "") { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let items = try? self.decoder.decode([DependencySuggestion].self, from: data) else { return }
                self.dependencySuggestions = items
            }
        }
    }

    func approveDependency(id: UUID) {
        guard let proxy = proxy() else { return }
        proxy.approveDependency(id: id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Dependency was not approved: \($0)" } ?? "Dependency approved and added to the profile as an exact allow rule."
                self?.refresh()
            }
        }
    }

    func rejectDependency(id: UUID) {
        guard let proxy = proxy() else { return }
        proxy.rejectDependency(id: id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Dependency was not rejected: \($0)" } ?? "Dependency rejected. It stays blocked."
                self?.refresh()
            }
        }
    }

    func saveScheduleRule(_ rule: ScheduleRule) {
        guard let proxy = proxy(), let data = try? encoder.encode(rule) else { return }
        proxy.saveScheduleRule(data) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Schedule rule was not saved: \($0)" } ?? "Schedule rule “\(rule.name)” saved."
                self?.fetchSchedule()
            }
        }
    }

    func deleteScheduleRule(_ rule: ScheduleRule) {
        guard let proxy = proxy() else { return }
        proxy.deleteScheduleRule(id: rule.id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                self?.message = error.map { "Schedule rule was not deleted: \($0)" } ?? "Schedule rule “\(rule.name)” deleted."
                self?.fetchSchedule()
            }
        }
    }

    // MARK: - Curiosity inbox

    func fetchCuriosity(search: String) {
        guard let proxy = proxy() else { return }
        proxy.fetchCuriosity(search) { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let items = try? self.decoder.decode([CuriosityItem].self, from: data) else { return }
                self.curiosityItems = items
            }
        }
    }

    func setCuriosityReviewed(id: UUID, reviewed: Bool) {
        guard let proxy = proxy() else { return }
        proxy.setCuriosityReviewed(id: id.uuidString, reviewed: reviewed) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error { self?.message = "Curiosity item was not updated: \(error)" }
                self?.refresh()
            }
        }
    }

    func deleteCuriosity(id: UUID) {
        guard let proxy = proxy() else { return }
        proxy.deleteCuriosity(id: id.uuidString) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error { self?.message = "Curiosity item was not deleted: \(error)" }
                self?.refresh()
            }
        }
    }

    // MARK: - Verified manual update

    /// Asks the daemon to install a verified update bundle from a local path.
    /// The daemon verifies the bundle again and refuses during a strict
    /// session. The completion runs on the main queue with nil on success,
    /// or an error message.
    func installUpdate(bundlePath: String, completion: @escaping (String?) -> Void) {
        guard let proxy = proxy() else {
            completion("The enforcement service is not reachable.")
            return
        }
        proxy.installUpdate(bundlePath: bundlePath) { error in
            DispatchQueue.main.async {
                completion(error)
            }
        }
    }

    // MARK: - Blocked-page information

    /// Asks the daemon why a host is blocked in the active strict session.
    /// Calls back with the info, with nil when the host is allowed or no
    /// session is active, or with an error text. Read-only.
    func checkBlockedPage(host: String, completion: @escaping (BlockedPageInfo?, String?) -> Void) {
        guard let proxy = proxy() else {
            completion(nil, "The enforcement service is not reachable.")
            return
        }
        proxy.blockedPageInfo(host: host) { [weak self] data, error in
            DispatchQueue.main.async {
                if let error = error {
                    completion(nil, error)
                    return
                }
                guard let data = data else {
                    completion(nil, nil)
                    return
                }
                guard let info = try? self?.decoder.decode(BlockedPageInfo.self, from: data) else {
                    completion(nil, "The blocked-page information could not be read.")
                    return
                }
                completion(info, nil)
            }
        }
    }

    // MARK: - Local export

    /// Fetches a CSV or JSON export of all local logs from the daemon, asks
    /// for a save location and writes the file. The app never reads the
    /// root-owned database directly, and nothing is uploaded.
    func exportLogs(format: ExportFormat) {
        guard let proxy = proxy() else { return }
        proxy.exportLogs(format: format.rawValue) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.message = "Logs were not exported: \(error)"
                    return
                }
                guard let data = data else {
                    self.message = "Logs were not exported: the daemon returned no data."
                    return
                }
                self.saveExport(data, defaultName: "focuslock-logs.\(format.rawValue)", label: "Logs")
            }
        }
    }

    /// Fetches a CSV or JSON export of the whole curiosity inbox from the
    /// daemon, asks for a save location and writes the file.
    func exportCuriosity(format: ExportFormat) {
        guard let proxy = proxy() else { return }
        proxy.exportCuriosity(format: format.rawValue) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.message = "Curiosity inbox was not exported: \(error)"
                    return
                }
                guard let data = data else {
                    self.message = "Curiosity inbox was not exported: the daemon returned no data."
                    return
                }
                self.saveExport(data, defaultName: "focuslock-curiosity.\(format.rawValue)", label: "Curiosity inbox")
            }
        }
    }

    private func saveExport(_ data: Data, defaultName: String, label: String) {
        let panel = NSSavePanel()
        panel.title = "Export \(label.lowercased())"
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            message = "Export cancelled."
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            message = "\(label) exported to \(url.path)."
        } catch {
            message = "\(label) could not be exported: \(error.localizedDescription)"
        }
    }

    // MARK: - Study environment launcher

    /// Asks the daemon for the filtered study plan of a profile (or of the
    /// active session) and opens only the items in that plan. Skipped items
    /// are shown to the user and never opened.
    func openStudyEnvironment(profileID: UUID?) {
        guard let proxy = proxy() else { return }
        proxy.fetchStudyPlan(profileID: profileID?.uuidString ?? "") { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.message = "Study environment was not opened: \(error)"
                    return
                }
                guard let data = data, let plan = try? self.decoder.decode(StudyEnvironmentPlan.self, from: data) else {
                    self.message = "The study environment plan could not be read."
                    return
                }
                self.launchStudyPlan(plan)
            }
        }
    }

    private func launchStudyPlan(_ plan: StudyEnvironmentPlan) {
        let workspace = NSWorkspace.shared
        var opened = 0
        var failed: [String] = []
        for bundleID in plan.applicationsToOpen {
            guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
                failed.append("application \(bundleID) is not installed")
                continue
            }
            workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                if let error = error {
                    DispatchQueue.main.async { self?.message = "Could not open \(bundleID): \(error.localizedDescription)" }
                }
            }
            opened += 1
        }
        for path in plan.filesToOpen {
            if workspace.open(URL(fileURLWithPath: path)) {
                opened += 1
            } else {
                failed.append("could not open \(path)")
            }
        }
        for url in plan.urlsToOpen {
            if workspace.open(url) {
                opened += 1
            } else {
                failed.append("could not open \(url.absoluteString)")
            }
        }
        var summary = "Study environment “\(plan.name)”: opened \(opened) item(s)."
        let skipped = plan.skippedItems + failed
        if !skipped.isEmpty {
            summary += " Skipped: " + skipped.joined(separator: "; ")
        }
        if opened == 0 && skipped.isEmpty {
            summary = "Study environment “\(plan.name)” has no items. Add applications, local files or allowed lecture URLs to the profile."
        }
        message = summary
    }
}
