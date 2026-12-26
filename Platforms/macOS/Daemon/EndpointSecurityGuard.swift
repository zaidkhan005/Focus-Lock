import Foundation
import EndpointSecurity
import FocusLockCore
import FocusLockXPC

/// Optional Endpoint Security launch prevention (`AUTH_EXEC`).
///
/// Requires the restricted entitlement
/// `com.apple.developer.endpoint-security.client`, which Apple must grant and
/// which only works when it is authorized by a provisioning profile embedded
/// in an app-like bundle (see docs/BUILDING_MACOS.md). Without it,
/// `es_new_client` fails, this guard reports inactive, and the daemon keeps
/// its polling + termination fallback. Launch prevention is never claimed
/// unless the client was created and subscribed.
///
/// A denial is made only for user-facing application bundles (in an
/// Applications folder) with a bundle identifier, when the frozen session
/// policy enforces the application allowlist. The decision itself comes from
/// `FocusLockService.decideApplication` (through the daemon's serial queue),
/// so it is logged like every other application decision. macOS shell and
/// login processes and FOCUS LOCK's own processes are always allowed
/// (`ApplicationControlPolicy`), so launch prevention cannot make the Mac
/// unusable.
///
/// Every AUTH_EXEC message gets a response: the Endpoint Security handler
/// must never block, so cache clearing runs on its own queue and the daemon
/// answers launch decisions with a bounded wait.
final class EndpointSecurityGuard {

    private let decide: (String) -> Bool
    private let log: (String) -> Void
    private let lock = NSLock()
    private let cacheQueue = DispatchQueue(label: "com.focuslock.daemon.es-cache")
    private var client: OpaquePointer?
    private var active = false

    init(decide: @escaping (String) -> Bool, log: @escaping (String) -> Void) {
        self.decide = decide
        self.log = log
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    /// Creates the client and subscribes to `AUTH_EXEC`. Returns true when
    /// launch prevention is active.
    @discardableResult
    func start() -> Bool {
        var newClient: OpaquePointer?
        // Strong capture: the handler is owned by the Endpoint Security
        // system, not by Swift, so there is no reference cycle, and the guard
        // stays alive to answer every message.
        let result = es_new_client(&newClient) { client, message in
            self.handle(client: client, message: message)
        }
        guard result.rawValue == ES_NEW_CLIENT_RESULT_SUCCESS.rawValue, let client = newClient else {
            log("Endpoint Security launch prevention is not active (es_new_client: \(describe(result))). The daemon keeps polling and terminating prohibited applications after launch.")
            return false
        }
        var events: [es_event_type_t] = [ES_EVENT_TYPE_AUTH_EXEC]
        let subscribeResult = es_subscribe(client, &events, UInt32(events.count))
        guard subscribeResult.rawValue == ES_RETURN_SUCCESS.rawValue else {
            log("Endpoint Security subscribe(AUTH_EXEC) failed (\(describe(subscribeResult))). Launch prevention is not active.")
            es_delete_client(client)
            return false
        }
        lock.lock()
        self.client = client
        active = true
        lock.unlock()
        log("Endpoint Security launch prevention is active (AUTH_EXEC).")
        return true
    }

    /// Called on the Endpoint Security handler thread. The message pointer is
    /// only valid during this call, so the response is sent synchronously.
    private func handle(client: OpaquePointer, message: UnsafePointer<es_message_t>) {
        guard message.pointee.event_type.rawValue == ES_EVENT_TYPE_AUTH_EXEC.rawValue else {
            _ = es_respond_auth_result(client, message, ES_AUTH_RESULT_ALLOW, false)
            return
        }
        let target = message.pointee.event.exec.target
        let path = Self.string(from: target.pointee.executable.pointee.path)
        var allow = true
        if ApplicationBundle.isUserFacingApplication(executablePath: path),
           let bundleID = ApplicationBundle.bundleIdentifier(forExecutablePath: path),
           !ApplicationControlPolicy.isProtected(bundleIdentifier: bundleID, executablePath: path) {
            allow = decide(bundleID)
        }
        if allow {
            _ = es_respond_auth_result(client, message, ES_AUTH_RESULT_ALLOW, true)
        } else {
            _ = es_respond_auth_result(client, message, ES_AUTH_RESULT_DENY, true)
            log("launch prevented for \(path)")
        }
    }

    /// Clears Endpoint Security cached decisions. Called by the daemon when
    /// the session or allowlist state changes, so a decision cached in an
    /// earlier state cannot survive a session start or end. It runs on its
    /// own queue: `es_clear_cache` can wait for in-flight messages, and the
    /// daemon queue that calls this must stay free to answer them.
    func clearCache() {
        cacheQueue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let current = self.client
            self.lock.unlock()
            if let current = current {
                _ = es_clear_cache(current)
            }
        }
    }

    func stop() {
        lock.lock()
        let current = client
        client = nil
        active = false
        lock.unlock()
        if let current = current {
            es_delete_client(current)
        }
    }

    private static func string(from token: es_string_token_t) -> String {
        guard let data = token.data, token.length > 0 else { return "" }
        let buffer = UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: token.length)
        return String(decoding: buffer, as: UTF8.self)
    }

    private func describe(_ result: es_new_client_result_t) -> String {
        if result.rawValue == ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED.rawValue { return "missing Endpoint Security entitlement" }
        if result.rawValue == ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED.rawValue { return "not running as root" }
        if result.rawValue == ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED.rawValue { return "not permitted (Full Disk Access or TCC)" }
        if result.rawValue == ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS.rawValue { return "too many Endpoint Security clients" }
        return String(describing: result)
    }

    private func describe(_ result: es_return_t) -> String {
        if result.rawValue == ES_RETURN_SUCCESS.rawValue { return "success" }
        if result.rawValue == ES_RETURN_ERROR.rawValue { return "error" }
        return String(describing: result)
    }
}
