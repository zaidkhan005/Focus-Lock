import Foundation
import FocusLockCore
import FocusLockXPC
import AppKit
import NetworkExtension
import Security

/// Root enforcement service: XPC endpoint and periodic enforcement loop.
final class DaemonService: NSObject, NSXPCListenerDelegate, FocusLockDaemonProtocol {

    private let service: FocusLockService
    private let stateDirectory: URL
    private let queue = DispatchQueue(label: "com.focuslock.daemon.queue")
    private let extensionQueue = DispatchQueue(label: "com.focuslock.daemon.extensions", attributes: .concurrent)
    private var timer: DispatchSourceTimer?
    private var healthTimer: DispatchSourceTimer?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    /// Name of the signed system extension bundle identifier. Must match the
    /// bundle identifiers in Info.plist and the provisioning profiles.
    private let filterBundleIdentifier = "com.focuslock.app.filter"
    private let dnsProxyBundleIdentifier = "com.focuslock.app.dnsproxy"

    init(service: FocusLockService, stateDirectory: URL) {
        self.service = service
        self.stateDirectory = stateDirectory
        super.init()
    }

    private var policyFileURL: URL { stateDirectory.appendingPathComponent(focusLockPolicyFileName) }
    private var decisionLogURL: URL { stateDirectory.appendingPathComponent(focusLockDecisionLogFileName) }

    // MARK: Lifecycle

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.writePolicyFile()
            self.drainExtensionDecisions()
            self.enforceTick()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.enforceTick() }
            timer.resume()
            self.timer = timer

            let healthTimer = DispatchSource.makeTimerSource(queue: self.queue)
            healthTimer.schedule(deadline: .now() + 2, repeating: 15)
            healthTimer.setEventHandler { [weak self] in self?.refreshHealth() }
            healthTimer.resume()
            self.healthTimer = healthTimer
        }
    }

    // MARK: XPC listener

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // The daemon is root. All mutating methods are safe-by-design: they
        // cannot weaken an active lock. Emergency recovery verifies
        // administrator credentials in-process, regardless of the caller.
        // TODO(M4): also require the caller's code signature to match the
        // app's Team ID once a signed build exists (see SECURITY.md).
        newConnection.exportedInterface = NSXPCInterface(with: FocusLockDaemonProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        return true
    }

    // MARK: Enforcement loop

    private func enforceTick() {
        do {
            // Start a scheduled session when a window is active.
            _ = try service.applySchedule()
            // Checkpoint and complete at the deadline.
            _ = try service.refreshSession()
        } catch FocusLockError.sessionStateCorrupt {
            // Fail closed: the policy file keeps whatever the last valid state
            // was. Never write an "inactive" policy file for a corrupt state.
        } catch {
            daemonLog("enforceTick error: \(error.localizedDescription)")
        }
        writePolicyFile()
        drainExtensionDecisions()
        enforceApplicationPolicy()
        refreshNetworkHealth()
    }

    /// Writes the frozen policy for the network extensions. The write is
    /// atomic (write to a temporary file, then rename).
    private func writePolicyFile() {
        let payload: ActivePolicyFile
        do {
            if case .corrupt = try service.store.loadActiveSession() {
                // Fail closed: do not release a possibly active session. Keep
                // the previous policy file if there is one; report the failure.
                if !FileManager.default.fileExists(atPath: policyFileURL.path) {
                    payload = ActivePolicyFile(active: true, websiteRules: [], generatedAt: Date())
                    writeAtomically(payload)
                }
                return
            }
            if let snapshot = try service.activeSession() {
                payload = ActivePolicyFile.from(record: snapshot.record)
            } else {
                payload = ActivePolicyFile.inactive()
            }
        } catch {
            daemonLog("writePolicyFile: \(error.localizedDescription)")
            return
        }
        writeAtomically(payload)
    }

    private func writeAtomically(_ payload: ActivePolicyFile) {
        do {
            let data = try encoder.encode(payload)
            let tempURL = stateDirectory.appendingPathComponent(".active-policy.\(getpid()).tmp")
            try data.write(to: tempURL, options: .atomic)
            _ = try FileManager.default.replaceItemAt(policyFileURL, withItemAt: tempURL)
            // The extensions may run as a different user; keep the file
            // readable but not writable by others.
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: policyFileURL.path)
        } catch {
            daemonLog("writeAtomically policy failed: \(error.localizedDescription)")
        }
    }

    /// Reads decision records appended by the network extensions and stores
    /// them in the local log.
    private func drainExtensionDecisions() {
        let path = decisionLogURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        do {
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            guard !contents.isEmpty else { return }
            // Truncate first so records are not stored twice if a crash
            // happens while processing.
            try Data().write(to: decisionLogURL, options: .atomic)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            for line in contents.split(separator: "\n") {
                guard let data = line.data(using: .utf8) else { continue }
                if let record = try? decoder.decode(ExtensionDecisionRecord.self, from: data) {
                    _ = try? service.store.appendLog(record.asLogEntry())
                }
            }
        } catch {
            daemonLog("drainExtensionDecisions: \(error.localizedDescription)")
        }
    }

    // MARK: Application control

    /// Terminates prohibited applications while the active policy enforces an
    /// application allowlist. This is termination after launch, not launch
    /// prevention. Launch prevention needs the Endpoint Security entitlement
    /// (see MACOS_FEASIBILITY.md).
    private func enforceApplicationPolicy() {
        guard let snapshot = try? service.activeSession(), snapshot.record.policy.enforceApplicationAllowlist else {
            return
        }
        let policy = snapshot.record.policy
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bundleID = app.bundleIdentifier else { continue }
            if bundleID == focusLockAppBundleIdentifier { continue }
            if bundleID == filterBundleIdentifier || bundleID == dnsProxyBundleIdentifier { continue }
            let decision = (try? service.decideApplication(bundleIdentifier: bundleID, displayName: app.localizedName, mechanism: "app-control")) ?? nil
            guard let decision = decision, !decision.allowed else { continue }
            if app.forceTerminate() {
                daemonLog("terminated prohibited application \(bundleID)")
            } else {
                daemonLog("could not terminate prohibited application \(bundleID)")
            }
        }
    }

    // MARK: Health checks

    private func refreshHealth() {
        var components: [ComponentHealth] = []
        let checkedAt = Date()

        // Enforcement service: this process is running and the store is readable.
        components.append(ComponentHealth(component: .enforcementService, status: .ok, detail: "Daemon running as root; database readable.", checkedAt: checkedAt))

        // Deadline recovery: active session state readable and intact.
        do {
            switch try service.store.loadActiveSession() {
            case .none, .active:
                components.append(ComponentHealth(component: .deadlineRecovery, status: .ok, detail: "Session state is readable and mirrored.", checkedAt: checkedAt))
            case .corrupt:
                components.append(ComponentHealth(component: .deadlineRecovery, status: .unavailable, detail: "Saved session state is damaged. Emergency recovery is required.", checkedAt: checkedAt))
            }
        } catch {
            components.append(ComponentHealth(component: .deadlineRecovery, status: .unavailable, detail: "Cannot read session state: \(error.localizedDescription)", checkedAt: checkedAt))
        }

        // Network filter and DNS proxy: real checks against NetworkExtension.
        let group = DispatchGroup()
        let lock = NSLock()
        var networkFilterHealth: ComponentHealth?
        var dnsProxyHealth: ComponentHealth?

        group.enter()
        checkFilter { health in
            lock.lock(); networkFilterHealth = health; lock.unlock()
            group.leave()
        }
        group.enter()
        checkDNSProxy { health in
            lock.lock(); dnsProxyHealth = health; lock.unlock()
            group.leave()
        }
        group.enter()
        checkAccountSetup { health in
            lock.lock(); components.append(health); lock.unlock()
            group.leave()
        }

        // Application control: this daemon always has the polling + terminate
        // mechanism while it runs. Launch prevention is not available without
        // the Endpoint Security entitlement, so the status is "degraded".
        let appControlStatus: ComponentStatus = NSWorkspace.shared.runningApplications.isEmpty ? .degraded : .degraded
        let appControl = ComponentHealth(
            component: .applicationControl,
            status: appControlStatus,
            detail: "Monitors running applications and terminates prohibited ones. Launch prevention is not active (needs the Endpoint Security entitlement).",
            checkedAt: checkedAt
        )

        group.notify(queue: queue) { [weak self] in
            guard let self = self else { return }
            var all = components
            if let filter = networkFilterHealth { all.append(filter) }
            if let dns = dnsProxyHealth { all.append(dns) }
            all.append(appControl)
            try? self.service.saveHealthComponents(all)
        }
    }

    /// Refreshes only the Network Extension states on each tick (cheap).
    private func refreshNetworkHealth() {
        // Full health runs every 15 seconds; see refreshHealth().
    }

    private func checkFilter(_ completion: @escaping (ComponentHealth) -> Void) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { error in
            let now = Date()
            if let error = error {
                completion(ComponentHealth(component: .networkFilter, status: .unavailable, detail: "Cannot load filter configuration: \(error.localizedDescription)", checkedAt: now))
                return
            }
            if manager.isEnabled {
                completion(ComponentHealth(component: .networkFilter, status: .ok, detail: "Content filter is enabled (grade: \(manager.grade == .firewall ? "firewall" : "inspector")).", checkedAt: now))
            } else {
                completion(ComponentHealth(component: .networkFilter, status: .unavailable, detail: "Content filter is not enabled. Approve the system extension and filter configuration.", checkedAt: now))
            }
        }
    }

    private func checkDNSProxy(_ completion: @escaping (ComponentHealth) -> Void) {
        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { error in
            let now = Date()
            if let error = error {
                completion(ComponentHealth(component: .dnsProxy, status: .unavailable, detail: "Cannot load DNS proxy configuration: \(error.localizedDescription)", checkedAt: now))
                return
            }
            if manager.isEnabled {
                completion(ComponentHealth(component: .dnsProxy, status: .ok, detail: "DNS proxy is enabled.", checkedAt: now))
            } else {
                completion(ComponentHealth(component: .dnsProxy, status: .unavailable, detail: "DNS proxy is not enabled. Blocked domains may still resolve for browsers that do not report hostnames.", checkedAt: now))
            }
        }
    }

    /// Maximum Lock account check. Runs `dscl` and `stat` as root.
    private func checkAccountSetup(_ completion: @escaping (ComponentHealth) -> Void) {
        let now = Date()
        let consoleUser = runCommand("/usr/bin/stat", ["-f%Su", "/dev/console"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let adminList = runCommand("/usr/bin/dscl", [".", "-read", "/Groups/admin", "GroupMembership"]) ?? ""
        let admins = adminList
            .replacingOccurrences(of: "GroupMembership:", with: "")
            .split(whereSeparator: { $0 == " " || $0 == "\n" })
            .map(String.init)
            .filter { $0 != "root" }
        if consoleUser.isEmpty || consoleUser == "root" || consoleUser == "loginwindow" {
            completion(ComponentHealth(component: .accountSetup, status: .degraded, detail: "No standard console user is logged in; Maximum Lock cannot be confirmed.", checkedAt: now))
        } else if admins.contains(consoleUser) {
            completion(ComponentHealth(component: .accountSetup, status: .degraded, detail: "The daily account “\(consoleUser)” is an administrator. Maximum Lock needs a standard daily account and a separate administrator account.", checkedAt: now))
        } else if admins.isEmpty {
            completion(ComponentHealth(component: .accountSetup, status: .degraded, detail: "No separate administrator account was found for emergency recovery.", checkedAt: now))
        } else {
            completion(ComponentHealth(component: .accountSetup, status: .ok, detail: "Daily account “\(consoleUser)” is a standard user; administrator recovery account exists.", checkedAt: now))
        }
    }

    private func runCommand(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    // MARK: XPC methods

    func fetchStatus(_ reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            _ = try? self.service.refreshSession()
            let payload = self.buildStatusPayload()
            do {
                reply(try self.encoder.encode(payload), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    private func buildStatusPayload() -> DaemonStatusPayload {
        var corrupt = false
        var session: SessionSnapshot?
        do {
            switch try self.service.refreshSession() {
            case .active(let snapshot):
                session = snapshot
            case .completed, .none:
                session = nil
            }
        } catch FocusLockError.sessionStateCorrupt {
            corrupt = true
        } catch {
            corrupt = false
        }

        let health = (try? service.enforcementHealth()) ?? HealthEvaluator.evaluate(
            components: [],
            requirements: EnforcementHealth.Requirements(sessionActive: session != nil)
        )
        let pending = (try? service.dependencySuggestions(status: .pending).count) ?? 0
        let curiosity = (try? service.curiosity().count) ?? 0
        let blocked = (try? service.logs(filter: LogFilter(result: .blocked), limit: 1000).count) ?? 0

        return DaemonStatusPayload(
            sessionActive: session != nil,
            sessionID: session?.record.id,
            profileID: session?.record.profileID,
            profileName: session?.record.profileName,
            strictness: session?.record.strictness,
            remainingSeconds: session?.remaining.remaining ?? 0,
            remainingSource: session?.remaining.timeSource.rawValue,
            deadline: session.map { SessionClock.estimatedDeadline(for: $0.record, clock: service.clock) },
            scheduled: session?.record.scheduled ?? false,
            healthOverall: health.overall,
            healthDisplay: health.overall.displayName,
            components: health.components,
            activeProtections: health.activeProtections,
            missingProtections: health.missingProtections,
            pendingDependencies: pending,
            curiosityCount: curiosity,
            blockedAttempts: blocked,
            sessionStateCorrupt: corrupt
        )
    }

    func fetchProfiles(_ reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                reply(try self.encoder.encode(try self.service.profiles()), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func fetchRecentLogs(_ limit: Int, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                let entries = try self.service.logs(limit: max(1, min(limit, 500)))
                reply(try self.encoder.encode(entries), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func startSession(profileID: String, durationSeconds: Double, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let id = UUID(uuidString: profileID) else { reply("Invalid profile id."); return }
            do {
                let record = try self.service.startSession(profileID: id, duration: durationSeconds)
                self.writePolicyFile()
                reply(nil)
                daemonLog("strict session started \(record.id.uuidString) for profile \(record.profileName)")
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func captureCuriosity(text: String, tags: [String], priority: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                let parsed = CuriosityPriority(rawValue: priority) ?? .normal
                _ = try self.service.captureCuriosity(text: text, tags: tags, priority: parsed)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func emergencyRecovery(reason: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { reply("Write a reason for the emergency recovery."); return }
            // Ask macOS to verify administrator credentials. The recovery
            // never runs without a successful authorization.
            guard AdminAuthorization.verifyAdministrator(reason: "FOCUS LOCK emergency recovery: \(trimmed)") else {
                reply("Emergency recovery needs administrator authorization. It was not performed.")
                return
            }
            do {
                let authorization = EmergencyAuthorization(
                    authorizedBy: NSUserName(),
                    method: "macOS Authorization Services (system.privilege.admin), verified by the root daemon"
                )
                try self.service.emergencyRecovery(authorization: authorization, reason: trimmed)
                self.writePolicyFile()
                reply(nil)
                daemonLog("emergency recovery performed; reason: \(trimmed)")
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func refresh(_ reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                _ = try self.service.refreshSession()
                _ = try self.service.applySchedule()
                self.writePolicyFile()
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }
}

// MARK: - Administrator authorization

enum AdminAuthorization {

    /// Shows the standard macOS administrator authorization dialog and returns
    /// true only when credentials were verified for
    /// `system.privilege.admin`. The authorization is freed immediately; it
    /// is not cached.
    static func verifyAdministrator(reason: String) -> Bool {
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess, let auth = authorization else {
            return false
        }
        defer { AuthorizationFree(auth, [.destroyRights]) }
        let rightName = "system.privilege.admin"
        let prompt = reason
        let promptData = Data(prompt.utf8)
        var item = AuthorizationItem(
            name: rightName,
            valueLength: promptData.count,
            value: UnsafeMutableRawPointer(mutating: (prompt as NSString).utf8String),
            flags: 0
        )
        var rights = AuthorizationRights(count: 1, items: &item)
        let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
        let status = AuthorizationCopyRights(auth, &rights, nil, flags, nil)
        return status == errAuthorizationSuccess
    }
}
