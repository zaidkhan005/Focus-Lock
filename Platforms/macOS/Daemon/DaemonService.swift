import Foundation
import FocusLockCore
import FocusLockXPC
import AppKit
import Security
import Darwin

/// Root enforcement service: XPC endpoint and periodic enforcement loop.
final class DaemonService: NSObject, NSXPCListenerDelegate, FocusLockDaemonProtocol {

    private let service: FocusLockService
    private let stateDirectory: URL
    /// False when the daemon has no code-signing identity and no development
    /// override is set. The enforcement loop keeps running, but no XPC
    /// connection is accepted (fail closed).
    private let acceptConnections: Bool
    private let teamID: String?
    private var launchPreventionActive = false
    private var lastPolicyState = ""
    private var blockPageServer: LocalBlockPageServer?
    /// Called on the daemon queue when the session or allowlist state
    /// changes, so the Endpoint Security guard can clear cached decisions.
    var onPolicyStateChanged: (() -> Void)?
    private let queue = DispatchQueue(label: "com.focuslock.daemon.queue")
    private let extensionQueue = DispatchQueue(label: "com.focuslock.daemon.extensions", attributes: .concurrent)
    private var timer: DispatchSourceTimer?
    private var healthTimer: DispatchSourceTimer?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    /// Name of the signed system extension bundle identifier. Must match the
    /// bundle identifiers in Info.plist and the provisioning profiles.
    private let filterBundleIdentifier = "com.focuslock.app.filter"
    private let dnsProxyBundleIdentifier = "com.focuslock.app.dnsproxy"

    init(service: FocusLockService, stateDirectory: URL, acceptConnections: Bool = true, teamID: String? = nil) {
        self.service = service
        self.stateDirectory = stateDirectory
        self.acceptConnections = acceptConnections
        self.teamID = teamID
        super.init()
    }

    private var policyFileURL: URL { stateDirectory.appendingPathComponent(focusLockPolicyFileName) }
    private var decisionLogURL: URL { stateDirectory.appendingPathComponent(focusLockDecisionLogFileName) }

    // MARK: Lifecycle

    func start() {
        // Local read-only block page on the loopback interface only.
        let server = LocalBlockPageServer(
            info: { [weak self] host in self?.blockPageInfo(forHost: host) },
            log: { daemonLog($0) }
        )
        blockPageServer = server
        server.start()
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
        //
        // Caller restriction: main.swift sets a code-signing requirement on
        // the listener (same Team ID as the daemon, identifier
        // com.focuslock.app) when the daemon has a signing identity. Without
        // a signing identity the listener accepts nothing unless the
        // development override is set.
        guard acceptConnections else {
            daemonLog("rejected an XPC connection: caller signature cannot be verified and FOCUSLOCK_XPC_ALLOW_ANY is not set")
            return false
        }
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
        let state = currentPolicyState()
        if state != lastPolicyState {
            lastPolicyState = state
            onPolicyStateChanged?()
        }
        writePolicyFile()
        drainExtensionDecisions()
        enforceApplicationPolicy()
    }

    /// Fingerprint of the state that affects application launch decisions.
    private func currentPolicyState() -> String {
        guard let snapshot = try? service.activeSession() else { return "inactive" }
        let record = snapshot.record
        let exceptions = record.temporaryExceptions
            .map { "\($0.host)@\($0.expiresAt.timeIntervalSince1970)" }
            .joined(separator: ",")
        return "\(record.id.uuidString)|\(record.policy.enforceApplicationAllowlist)|\(record.policy.applicationRules.count)|\(exceptions)"
    }

    // MARK: Services used by the block page server and the ES guard

    /// Blocked-page information for the local block page. Called from the
    /// block page server's queue, so it hops onto the daemon queue.
    func blockPageInfo(forHost host: String) -> BlockedPageInfo? {
        var result: BlockedPageInfo?
        queue.sync {
            _ = try? service.refreshSession()
            result = (try? service.blockedPageInfo(forHost: host)) ?? nil
        }
        return result
    }

    /// Launch decision for the Endpoint Security guard. Returns true when the
    /// application may start. Called from the ES handler thread; the policy
    /// check runs on the daemon queue and is logged. Damaged state fails
    /// closed (deny for user-facing apps).
    ///
    /// The wait is bounded: an Endpoint Security client that does not answer
    /// AUTH_EXEC messages in time is killed by macOS and would stall every
    /// app launch. If the daemon queue does not answer within 1.5 s (for
    /// example during a large export), the launch is allowed and logged, and
    /// the daemon's polling termination handles the app. This keeps the Mac
    /// usable; the shell and FOCUS LOCK processes never reach this function.
    func launchDecision(bundleIdentifier: String) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var result: Bool?
        queue.async { [weak self] in
            guard let self = self else {
                lock.lock(); result = true; lock.unlock()
                semaphore.signal()
                return
            }
            var allowed = true
            do {
                if let snapshot = try self.service.activeSession(),
                   snapshot.record.policy.enforceApplicationAllowlist {
                    let decision = try self.service.decideApplication(bundleIdentifier: bundleIdentifier, mechanism: "endpoint-security")
                    allowed = decision.allowed
                }
            } catch {
                allowed = false
            }
            lock.lock(); result = allowed; lock.unlock()
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 1.5) == .timedOut {
            daemonLog("launch decision for \(bundleIdentifier) timed out; launch allowed so the Mac stays usable. Polling termination still applies.")
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        return result ?? true
    }

    func setLaunchPreventionActive(_ active: Bool) {
        queue.async { [weak self] in
            self?.launchPreventionActive = active
        }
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
        guard let data = try? encoder.encode(payload) else {
            daemonLog("writeAtomically policy: encoding failed")
            return
        }
        // LocalFileLog.writeAtomic writes a temporary file and renames it over
        // the destination (mode 0644). It also works when the policy file does
        // not exist yet, which is the normal state on first start.
        if !LocalFileLog.writeAtomic(data, to: policyFileURL) {
            daemonLog("writeAtomically policy failed")
        }
    }

    /// Reads decision records appended by the network extensions and stores
    /// them in the local log. The live file is renamed before reading
    /// (rotation). Extensions open the live path fresh for each append, so a
    /// record written during rotation goes into a new file and is not lost.
    private func drainExtensionDecisions() {
        let path = decisionLogURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        let processingURL = stateDirectory.appendingPathComponent(".decision-log.processing.\(getpid()).jsonl")
        try? FileManager.default.removeItem(at: processingURL)
        do {
            try FileManager.default.moveItem(at: decisionLogURL, to: processingURL)
        } catch {
            return
        }
        defer { try? FileManager.default.removeItem(at: processingURL) }
        guard let contents = try? String(contentsOf: processingURL, encoding: .utf8), !contents.isEmpty else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for line in contents.split(separator: "\n") {
            guard let data = line.data(using: .utf8) else { continue }
            if let record = try? decoder.decode(ExtensionDecisionRecord.self, from: data) {
                _ = try? service.store.appendLog(record.asLogEntry())
            }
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
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bundleID = app.bundleIdentifier else { continue }
            if bundleID == focusLockAppBundleIdentifier { continue }
            if bundleID == filterBundleIdentifier || bundleID == dnsProxyBundleIdentifier { continue }
            // Never terminate the desktop shell, the login window, other
            // macOS system processes or FOCUS LOCK itself: a profile
            // allowlist must not be able to break the Mac.
            if ApplicationControlPolicy.isProtected(bundleIdentifier: bundleID, executablePath: app.executableURL?.path) { continue }
            let decision: DomainDecision?
            do {
                decision = try service.decideApplication(bundleIdentifier: bundleID, displayName: app.localizedName, mechanism: "app-control")
            } catch {
                decision = nil
            }
            guard let resolved = decision, !resolved.allowed else { continue }
            if app.forceTerminate() {
                daemonLog("terminated prohibited application \(bundleID)")
            } else {
                daemonLog("could not terminate prohibited application \(bundleID)")
            }
        }
    }

    // MARK: Health checks

    /// Refreshes all enforcement health from real, local checks. The daemon
    /// has no Network Extension entitlement, so it does not query
    /// NEFilterManager or NEDNSProxyManager (those belong to the app). Instead
    /// it checks the heartbeat files that the extensions rewrite every two
    /// seconds and confirms that the heartbeat process is still alive.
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

        components.append(heartbeatHealth(
            component: .networkFilter,
            mechanism: ExtensionMechanism.filter,
            checkedAt: checkedAt,
            missingText: "Content filter extension is not running. Install and approve it in the Setup Wizard.",
            runningText: "Content filter extension is running and enforcing."
        ))
        components.append(heartbeatHealth(
            component: .dnsProxy,
            mechanism: ExtensionMechanism.dnsProxy,
            checkedAt: checkedAt,
            missingText: "DNS proxy extension is not running. Install and approve it in the Setup Wizard.",
            runningText: "DNS proxy extension is running."
        ))

        // Application control: polling + termination always runs while the
        // daemon runs. Launch prevention is reported as active only when the
        // Endpoint Security client was really created and subscribed; without
        // the Apple-granted entitlement the status stays "degraded".
        let appControl: ComponentHealth
        if launchPreventionActive {
            appControl = ComponentHealth(
                component: .applicationControl,
                status: .ok,
                detail: "Launch prevention (Endpoint Security) and termination of prohibited applications are active.",
                checkedAt: checkedAt
            )
        } else {
            appControl = ComponentHealth(
                component: .applicationControl,
                status: .degraded,
                detail: "Monitors running applications and terminates prohibited ones. Launch prevention is not active (needs the Apple-granted Endpoint Security entitlement).",
                checkedAt: checkedAt
            )
        }

        let accountGroup = DispatchGroup()
        let accountLock = NSLock()
        var accountHealth: ComponentHealth?
        accountGroup.enter()
        checkAccountSetup { health in
            accountLock.lock()
            accountHealth = health
            accountLock.unlock()
            accountGroup.leave()
        }
        accountGroup.notify(queue: queue) { [weak self] in
            guard let self = self else { return }
            var all = components
            accountLock.lock()
            let account = accountHealth
            accountLock.unlock()
            if let account = account { all.append(account) }
            all.append(appControl)
            try? self.service.saveHealthComponents(all)
        }
    }

    /// A heartbeat file proves that an extension is running. Missing file,
    /// old timestamp, wrong mechanism name or dead process all mean the
    /// mechanism is unavailable; never report ok without evidence.
    private func heartbeatHealth(
        component: EnforcementComponent,
        mechanism: String,
        checkedAt: Date,
        missingText: String,
        runningText: String
    ) -> ComponentHealth {
        let url = focusLockHeartbeatURL(for: mechanism)
        guard let data = try? Data(contentsOf: url) else {
            return ComponentHealth(component: component, status: .unavailable, detail: missingText, checkedAt: checkedAt)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let heartbeat = try? decoder.decode(ExtensionHeartbeat.self, from: data), heartbeat.mechanism == mechanism else {
            return ComponentHealth(component: component, status: .unavailable, detail: "Heartbeat file is unreadable. \(missingText)", checkedAt: checkedAt)
        }
        if kill(heartbeat.pid, 0) != 0 {
            return ComponentHealth(component: component, status: .unavailable, detail: "Heartbeat process is not running. \(missingText)", checkedAt: checkedAt)
        }
        let age = checkedAt.timeIntervalSince(heartbeat.timestamp)
        if age > focusLockHeartbeatMaxAge {
            return ComponentHealth(component: component, status: .unavailable, detail: "Last heartbeat was \(Int(age)) seconds ago. \(missingText)", checkedAt: checkedAt)
        }
        if age < -30 {
            return ComponentHealth(component: component, status: .degraded, detail: "Heartbeat timestamp is in the future; the wall clock may have changed. \(runningText)", checkedAt: checkedAt)
        }
        return ComponentHealth(component: component, status: .ok, detail: runningText, checkedAt: checkedAt)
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
            sessionStateCorrupt: corrupt,
            sessionStartedAt: session?.record.startedAtWall,
            breakPolicy: session?.record.policy.breakPolicy,
            breakNotificationsEnabled: session.map { $0.record.policy.notificationsEnabled ?? true },
            allowTemporaryExceptions: session?.record.policy.allowTemporaryExceptions,
            temporaryExceptions: session?.record.temporaryExceptions ?? []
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

    func refresh(reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                _ = try self.service.refreshSession()
                _ = try self.service.applySchedule()
                self.writePolicyFile()
                self.refreshHealth()
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func grantTemporaryException(host: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                let exception = try self.service.grantTemporaryException(host: host)
                // Rewrite the policy file right away so the extensions see the
                // exact-host exception without waiting for the next tick.
                self.writePolicyFile()
                reply(try self.encoder.encode(exception), nil)
                daemonLog("temporary exception granted for \(exception.host)")
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    /// Installs a verified app update chosen by the user from a local file.
    /// Refused while a strict session is active or the session state is
    /// damaged. The daemon verifies the candidate itself before replacing
    /// /Applications/FOCUS LOCK.app.
    func installUpdate(bundlePath: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let teamID = self.teamID, !teamID.isEmpty else {
                reply("The daemon has no code-signing Team ID. Updates are refused (fail closed).")
                return
            }
            do {
                if case .corrupt = try self.service.store.loadActiveSession() {
                    reply("Saved strict-session state is damaged. Repair it before installing an update.")
                    return
                }
                if try self.service.activeSession() != nil {
                    reply("A strict session is active. Updates are not installed until the deadline.")
                    return
                }
            } catch {
                reply("Updates are not installed while the session state cannot be read.")
                return
            }
            guard bundlePath.hasPrefix("/"), !bundlePath.contains("..") else {
                reply("Invalid update path.")
                return
            }
            let candidate = URL(fileURLWithPath: bundlePath, isDirectory: true)
            // Copying and verifying a bundle takes time. Do it off the daemon
            // queue so the enforcement loop and launch decisions keep running.
            DispatchQueue.global(qos: .userInitiated).async {
                if let error = UpdateInstaller.install(candidate: candidate, expectedTeamID: teamID) {
                    reply(error)
                    daemonLog("update was not installed: \(error)")
                } else {
                    reply(nil)
                    daemonLog("app bundle updated at \(UpdateInstaller.installPath)")
                }
            }
        }
    }

    // MARK: Editing (guards live in FocusLockService)

    func saveProfile(_ profileData: Data, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                let profile = try self.decoder.decode(Profile.self, from: profileData)
                let saved = try self.service.saveProfile(profile)
                reply(try self.encoder.encode(saved), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func deleteProfile(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid profile id."); return }
            do {
                try self.service.deleteProfile(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func fetchSchedule(_ reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                reply(try self.encoder.encode(try self.service.store.allScheduleRules()), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func saveScheduleRule(_ ruleData: Data, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                let rule = try self.decoder.decode(ScheduleRule.self, from: ruleData)
                try self.service.saveScheduleRule(rule)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func deleteScheduleRule(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid schedule rule id."); return }
            do {
                try self.service.deleteScheduleRule(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func fetchHolidays(_ reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                reply(try self.encoder.encode(try self.service.store.allHolidays()), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func saveHoliday(_ holidayData: Data, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                let holiday = try self.decoder.decode(Holiday.self, from: holidayData)
                try self.service.saveHoliday(holiday)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func deleteHoliday(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid holiday id."); return }
            do {
                try self.service.deleteHoliday(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func fetchScheduleOverrides(_ reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                reply(try self.encoder.encode(try self.service.store.allScheduleOverrides()), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func saveScheduleOverride(_ overrideData: Data, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            do {
                let override = try self.decoder.decode(ScheduleOverride.self, from: overrideData)
                try self.service.saveScheduleOverride(override)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func deleteScheduleOverride(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid schedule override id."); return }
            do {
                try self.service.deleteScheduleOverride(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func fetchDependencySuggestions(_ status: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
                let parsed: DependencyStatus?
                if trimmed.isEmpty {
                    parsed = nil
                } else if let value = DependencyStatus(rawValue: trimmed) {
                    parsed = value
                } else {
                    reply(nil, "Unknown dependency status: \(trimmed)")
                    return
                }
                reply(try self.encoder.encode(try self.service.dependencySuggestions(status: parsed)), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func approveDependency(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid dependency suggestion id."); return }
            do {
                _ = try self.service.approveDependency(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func rejectDependency(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid dependency suggestion id."); return }
            do {
                _ = try self.service.rejectDependency(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func fetchCuriosity(_ search: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
                let filter = CuriosityFilter(search: trimmed.isEmpty ? nil : trimmed)
                reply(try self.encoder.encode(try self.service.curiosity(filter: filter)), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func setCuriosityReviewed(id: String, reviewed: Bool, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid curiosity item id."); return }
            do {
                _ = try self.service.setCuriosityReviewed(id: uuid, reviewed: reviewed)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func deleteCuriosity(id: String, reply: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply("Daemon is shutting down."); return }
            guard let uuid = UUID(uuidString: id) else { reply("Invalid curiosity item id."); return }
            do {
                try self.service.deleteCuriosity(id: uuid)
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func blockedPageInfo(host: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            do {
                _ = try self.service.refreshSession()
                if let info = try self.service.blockedPageInfo(forHost: host) {
                    reply(try self.encoder.encode(info), nil)
                } else {
                    // Allowed host, or no strict session is active.
                    reply(nil, nil)
                }
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func exportLogs(format: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            guard let parsed = ExportFormat(rawValue: format) else {
                reply(nil, "Unknown export format: \(format)")
                return
            }
            do {
                reply(try self.service.exportLogs(format: parsed), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func exportCuriosity(format: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            guard let parsed = ExportFormat(rawValue: format) else {
                reply(nil, "Unknown export format: \(format)")
                return
            }
            do {
                let items = try self.service.curiosity()
                switch parsed {
                case .csv:
                    reply(Data(CuriosityExporter.csv(items: items).utf8), nil)
                case .json:
                    reply(try CuriosityExporter.json(items: items), nil)
                }
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func fetchStudyPlan(profileID: String, reply: @escaping (Data?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { reply(nil, "Daemon is shutting down."); return }
            let requested: UUID?
            if profileID.isEmpty {
                requested = nil
            } else if let uuid = UUID(uuidString: profileID) {
                requested = uuid
            } else {
                reply(nil, "Invalid profile id.")
                return
            }
            do {
                let plan = try self.service.studyEnvironmentPlan(profileID: requested)
                reply(try self.encoder.encode(plan), nil)
            } catch {
                reply(nil, error.localizedDescription)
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
        let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
        // The C strings and the item must stay alive for the whole call.
        var status: OSStatus = errAuthorizationDenied
        rightName.withCString { rightPointer in
            prompt.withCString { promptPointer in
                var item = AuthorizationItem(
                    name: rightPointer,
                    valueLength: prompt.utf8.count,
                    value: UnsafeMutableRawPointer(mutating: promptPointer),
                    flags: 0
                )
                withUnsafeMutablePointer(to: &item) { itemPointer in
                    var rights = AuthorizationRights(count: 1, items: itemPointer)
                    status = AuthorizationCopyRights(auth, &rights, nil, flags, nil)
                }
            }
        }
        return status == errAuthorizationSuccess
    }
}
