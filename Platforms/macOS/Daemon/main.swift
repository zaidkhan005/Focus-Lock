import Foundation
import FocusLockCore
import FocusLockXPC
import Security

// FocusLockDaemon: the privileged enforcement service.
//
// It is installed as a root LaunchDaemon (see Platforms/macOS/Config/ and
// docs/BUILDING_MACOS.md). It owns the SQLite database, the session state,
// schedule execution, the policy file read by the network extensions, the
// decision-log drain, application control and health checks.
//
// The app talks to it over the Mach service `com.focuslock.daemon` using the
// FocusLockDaemonProtocol XPC interface.

/// Writes one line to stderr (the LaunchDaemon log file). Uses POSIX write
/// and ignores errors: a full disk or a closed stderr must never stop or
/// crash the enforcement daemon. Safe to call from any thread.
func daemonLog(_ message: String) {
    let formatter = ISO8601DateFormatter()
    let line = "[\(formatter.string(from: Date()))] focuslock-daemon: \(message)\n"
    var data = Data(line.utf8)
    data.withUnsafeBytes { buffer in
        guard let base = buffer.baseAddress else { return }
        var written = 0
        while written < data.count {
            let count = write(STDERR_FILENO, base.advanced(by: written), data.count - written)
            if count <= 0 { break }
            written += count
        }
    }
}

/// Team ID of this daemon's code signature, or nil when the daemon is
/// unsigned or ad-hoc signed (development build).
func daemonTeamID() -> String? {
    var selfCode: SecCode?
    guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
    // SecCodeCopySigningInformation takes static code; resolve the running
    // daemon's SecCode to its on-disk static code first.
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let resolved = staticCode else { return nil }
    var information: CFDictionary?
    let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
    guard SecCodeCopySigningInformation(resolved, flags, &information) == errSecSuccess,
          let info = information as? [String: Any],
          let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
          !teamID.isEmpty else {
        return nil
    }
    return teamID
}

/// Code-signing requirement for XPC clients of the root daemon: the caller
/// must be the FOCUS LOCK app signed by the same Team ID as this daemon.
/// Returns nil when the daemon itself has no Team ID (unsigned or ad-hoc
/// development build).
func appClientSigningRequirement() -> String? {
    guard let teamID = daemonTeamID() else { return nil }
    return "anchor apple generic and identifier \"\(focusLockAppBundleIdentifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
}

// Optional development overrides. The installed daemon uses the defaults.
var databasePath = focusLockSharedDirectory.appendingPathComponent(focusLockDatabaseFileName).path
var stateDirectory = focusLockSharedDirectory

let arguments = CommandLine.arguments
var index = 1
while index < arguments.count {
    switch arguments[index] {
    case "--db":
        if index + 1 < arguments.count { databasePath = arguments[index + 1]; index += 2; continue }
    case "--state-dir":
        if index + 1 < arguments.count {
            stateDirectory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            index += 2
            continue
        }
    default:
        break
    }
    index += 1
}

do {
    try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    // The shared directory is root-owned. It must be searchable (0755) so the
    // network extensions can read the policy file and write heartbeats and
    // decision records. The policy and log files themselves are world-readable
    // but only root can write them (the directory is root-owned). The
    // database stays private (0600).
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stateDirectory.path)
    let store = try FocusLockStore(path: databasePath)
    for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databasePath + suffix)
    }
    let service = FocusLockService(store: store)

    // Restrict XPC callers to the signed FOCUS LOCK app (same Team ID). The
    // enforcement loop runs in every case. When the daemon is unsigned, no
    // signature can be verified, so XPC connections are refused unless the
    // explicit development override is set.
    let requirement = appClientSigningRequirement()
    let allowAny = ProcessInfo.processInfo.environment["FOCUSLOCK_XPC_ALLOW_ANY"] == "1"
    let acceptConnections = requirement != nil || allowAny
    let daemon = DaemonService(
        service: service,
        stateDirectory: stateDirectory,
        acceptConnections: acceptConnections,
        teamID: daemonTeamID()
    )

    // Optional Endpoint Security launch prevention. Without the Apple-granted
    // entitlement es_new_client fails and the guard stays inactive; the
    // daemon then keeps polling and terminating prohibited apps after launch.
    let esGuard = EndpointSecurityGuard(
        decide: { [weak daemon] bundleID in daemon?.launchDecision(bundleIdentifier: bundleID) ?? true },
        log: { daemonLog($0) }
    )
    let launchPreventionActive = esGuard.start()
    daemon.setLaunchPreventionActive(launchPreventionActive)
    daemon.onPolicyStateChanged = { [weak esGuard] in esGuard?.clearCache() }

    let listener = NSXPCListener(machServiceName: focusLockDaemonServiceName)
    listener.delegate = daemon
    if let requirement = requirement {
        listener.setConnectionCodeSigningRequirement(requirement)
        daemonLog("XPC caller requirement: \(requirement)")
    } else if allowAny {
        daemonLog("WARNING: FOCUSLOCK_XPC_ALLOW_ANY=1 is set. XPC callers are not signature-checked (development only).")
    } else {
        daemonLog("Daemon has no code-signing Team ID. XPC connections will be refused; enforcement continues. For development only, set FOCUSLOCK_XPC_ALLOW_ANY=1.")
    }
    listener.resume()
    daemon.start()
    daemonLog("started; database=\(databasePath) stateDirectory=\(stateDirectory.path)")
    RunLoop.main.run()
} catch {
    daemonLog("fatal: \(error.localizedDescription)")
    exit(1)
}
