import Foundation
import FocusLockCore
import FocusLockXPC

// FocusLockDaemon: the privileged enforcement service.
//
// It is installed as a root LaunchDaemon (see Platforms/macOS/Config/ and
// docs/BUILDING_MACOS.md). It owns the SQLite database, the session state,
// schedule execution, the policy file read by the network extensions, the
// decision-log drain, application control and health checks.
//
// The app talks to it over the Mach service `com.focuslock.daemon` using the
// FocusLockDaemonProtocol XPC interface.

func daemonLog(_ message: String) {
    let formatter = ISO8601DateFormatter()
    FileHandle.standardError.write(Data("[\(formatter.string(from: Date()))] focuslock-daemon: \(message)\n".utf8))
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
    let store = try FocusLockStore(path: databasePath)
    let service = FocusLockService(store: store)
    let daemon = DaemonService(service: service, stateDirectory: stateDirectory)

    let listener = NSXPCListener(machServiceName: focusLockDaemonServiceName)
    listener.delegate = daemon
    listener.resume()
    daemon.start()
    daemonLog("started; database=\(databasePath) stateDirectory=\(stateDirectory.path)")
    RunLoop.main.run()
} catch {
    daemonLog("fatal: \(error.localizedDescription)")
    exit(1)
}
