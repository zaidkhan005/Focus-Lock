import Foundation
import SwiftUI
import FocusLockCore
import FocusLockXPC

/// Connection from the unprivileged app to the root enforcement daemon.
/// The app never writes the database and has no XPC method that can stop,
/// pause or shorten a strict session.
final class AppModel: ObservableObject {
    @Published var status: DaemonStatusPayload?
    @Published var profiles: [Profile] = []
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

    func refresh() {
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
        proxy.fetchProfiles { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self, let data = data, let profiles = try? self.decoder.decode([Profile].self, from: data) else { return }
                self.profiles = profiles
            }
        }
        fetchLogs()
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
}
