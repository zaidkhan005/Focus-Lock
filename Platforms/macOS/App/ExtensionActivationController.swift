import Foundation
import Combine
import SystemExtensions
import NetworkExtension
import AppKit

/// Drives installation and activation of the two Network Extension system
/// extensions and the Network Extension configurations that belong to the
/// app. It runs only in the app bundle that embeds the extensions.
///
/// Flow:
/// 1. `installAndEnableExtensions()` submits an `OSSystemExtensionRequest`
///    for `com.focuslock.app.filter` and `com.focuslock.app.dnsproxy`. macOS
///    asks an administrator to approve them (System Settings → General →
///    Login Items & Extensions on macOS 15+, Privacy & Security on older).
/// 2. When both requests finish, `configureAndEnableNetworkExtensions()`
///    creates and enables the content filter configuration
///    (`NEFilterManager`) and the DNS proxy configuration
///    (`NEDNSProxyManager`).
/// 3. The daemon independently verifies that the extensions are alive by
///    checking their heartbeat files. The app never reports health as "ok"
///    on the daemon's behalf.
///
/// The delegate callbacks use the main queue. All published properties are
/// updated on the main thread.
final class ExtensionActivationController: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {

    enum ExtensionState: Equatable {
        case unknown
        case notInstalled
        case activating
        case waitingForApproval
        case active
        case needsRestart
        case failed(String)

        var label: String {
            switch self {
            case .unknown: return "Not checked yet"
            case .notInstalled: return "Not installed"
            case .activating: return "Requesting activation…"
            case .waitingForApproval: return "Waiting for administrator approval in System Settings"
            case .active: return "Installed and active"
            case .needsRestart: return "Installed; restart required to finish"
            case .failed(let message): return "Failed: \(message)"
            }
        }

        var isActive: Bool {
            if case .active = self { return true }
            return false
        }
    }

    @Published private(set) var filterState: ExtensionState = .unknown
    @Published private(set) var dnsProxyState: ExtensionState = .unknown
    @Published private(set) var contentFilterEnabled = false
    @Published private(set) var dnsProxyEnabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var lastMessage: String?

    static let filterBundleIdentifier = "com.focuslock.app.filter"
    static let dnsProxyBundleIdentifier = "com.focuslock.app.dnsproxy"

    private enum Mode {
        case activate
        case deactivate
    }

    private var mode: Mode = .activate
    private var pendingIdentifiers: [String] = []
    private var anyNeedsRestart = false

    // MARK: - Activation

    /// Asks macOS to install and activate both system extensions. The user
    /// must approve them as an administrator. On approval, the Network
    /// Extension configurations are enabled automatically.
    ///
    /// This must be called from an app in /Applications that embeds the
    /// extensions under Contents/Library/SystemExtensions.
    func installAndEnableExtensions() {
        guard !isBusy else { return }
        mode = .activate
        isBusy = true
        anyNeedsRestart = false
        pendingIdentifiers = [Self.filterBundleIdentifier, Self.dnsProxyBundleIdentifier]
        filterState = .activating
        dnsProxyState = .activating
        lastMessage = "Requesting system extension activation. macOS may ask for an administrator password and approval in System Settings."
        for identifier in pendingIdentifiers {
            let request = OSSystemExtensionRequest.activationRequest(
                forExtensionWithIdentifier: identifier,
                queue: .main
            )
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    /// Asks macOS to remove both system extensions and disables the Network
    /// Extension configurations first. Requires administrator approval.
    func deactivateExtensions() {
        guard !isBusy else { return }
        mode = .deactivate
        isBusy = true
        anyNeedsRestart = false
        pendingIdentifiers = [Self.filterBundleIdentifier, Self.dnsProxyBundleIdentifier]
        lastMessage = "Disabling content filter and DNS proxy, then requesting extension removal…"
        disableConfigurations { [weak self] in
            guard let self = self else { return }
            for identifier in self.pendingIdentifiers {
                let request = OSSystemExtensionRequest.deactivationRequest(
                    forExtensionWithIdentifier: identifier,
                    queue: .main
                )
                request.delegate = self
                OSSystemExtensionManager.shared.submitRequest(request)
            }
        }
    }

    // MARK: - Network Extension configurations (owned by this app)

    /// Creates and enables the content filter configuration, then the DNS
    /// proxy configuration. Called automatically after both system extensions
    /// finish activating.
    private func configureAndEnableNetworkExtensions() {
        lastMessage = "Enabling the content filter configuration…"
        isBusy = true
        enableContentFilter { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if case .failure(let error) = result {
                    self.lastMessage = "Content filter could not be enabled: \(error.localizedDescription)"
                } else {
                    self.lastMessage = "Content filter enabled. Enabling the DNS proxy configuration…"
                }
                self.enableDNSProxy { dnsResult in
                    DispatchQueue.main.async {
                        if case .failure(let error) = dnsResult {
                            if case .failure = result {
                                self.lastMessage = "Neither configuration could be enabled: \(error.localizedDescription)"
                            } else {
                                self.lastMessage = "Content filter is enabled, but the DNS proxy could not be enabled: \(error.localizedDescription)"
                            }
                        } else if case .failure(let error) = result {
                            self.lastMessage = "DNS proxy enabled, but the content filter could not be enabled: \(error.localizedDescription)"
                        } else {
                            self.lastMessage = "Content filter and DNS proxy are enabled. FOCUS LOCK asks the daemon to re-check enforcement health."
                        }
                        self.isBusy = false
                        self.refreshStatus()
                    }
                }
            }
        }
    }

    private func enableContentFilter(completion: @escaping (Result<Void, Error>) -> Void) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { error in
            if let error = error {
                completion(.failure(error))
                return
            }
            if manager.providerConfiguration == nil {
                let configuration = NEFilterProviderConfiguration()
                configuration.filterSockets = true
                configuration.filterBrowsers = true
                configuration.filterPackets = false
                configuration.vendorConfiguration = ["mode": "allowlist"]
                manager.providerConfiguration = configuration
            }
            manager.localizedDescription = "FOCUS LOCK"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                // Reload so the saved configuration takes effect.
                manager.loadFromPreferences { _ in completion(.success(())) }
            }
        }
    }

    private func enableDNSProxy(completion: @escaping (Result<Void, Error>) -> Void) {
        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { error in
            if let error = error {
                completion(.failure(error))
                return
            }
            if manager.providerConfiguration == nil {
                manager.providerConfiguration = NEDNSProxyProviderProtocol()
            }
            manager.localizedDescription = "FOCUS LOCK"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                manager.loadFromPreferences { _ in completion(.success(())) }
            }
        }
    }

    private func disableConfigurations(completion: @escaping () -> Void) {
        let group = DispatchGroup()
        group.enter()
        let filter = NEFilterManager.shared()
        filter.loadFromPreferences { _ in
            filter.isEnabled = false
            filter.saveToPreferences { _ in group.leave() }
        }
        group.enter()
        let dns = NEDNSProxyManager.shared()
        dns.loadFromPreferences { _ in
            dns.isEnabled = false
            dns.saveToPreferences { _ in group.leave() }
        }
        group.notify(queue: .main) { completion() }
    }

    // MARK: - Status

    /// Reads the real configuration state from NetworkExtension. Only a
    /// loaded, enabled configuration is reported as enabled.
    func refreshStatus() {
        let filter = NEFilterManager.shared()
        filter.loadFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let enabled = (error == nil) && filter.isEnabled
                self.contentFilterEnabled = enabled
                if enabled { self.filterState = .active }
            }
        }
        let dns = NEDNSProxyManager.shared()
        dns.loadFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let enabled = (error == nil) && dns.isEnabled
                self.dnsProxyEnabled = enabled
                if enabled { self.dnsProxyState = .active }
            }
        }
    }

    /// Opens the macOS settings page where system extensions are approved.
    func openExtensionSettings() {
        let urlString: String
        if #available(macOS 15.0, *) {
            urlString = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        } else {
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Security"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - OSSystemExtensionRequestDelegate

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        setState(.waitingForApproval, for: request.identifier)
        isBusy = false
        lastMessage = "Approve “FOCUS LOCK” in System Settings, then return here and press “Check again”."
    }

    func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        let needsRestart = (result == .willCompleteAfterReboot)
        if needsRestart { anyNeedsRestart = true }
        let identifier = request.identifier
        if let index = pendingIdentifiers.firstIndex(of: identifier) {
            pendingIdentifiers.remove(at: index)
        }
        switch mode {
        case .deactivate:
            if pendingIdentifiers.isEmpty {
                filterState = .notInstalled
                dnsProxyState = .notInstalled
                contentFilterEnabled = false
                dnsProxyEnabled = false
                isBusy = false
                lastMessage = anyNeedsRestart
                    ? "Extensions will be removed after the next restart."
                    : "Extensions were removed."
            }
        case .activate:
            setState(needsRestart ? .needsRestart : .active, for: identifier)
            if pendingIdentifiers.isEmpty {
                if anyNeedsRestart {
                    isBusy = false
                    lastMessage = "Restart your Mac to finish installing the extensions, then reopen FOCUS LOCK and run the check again."
                } else {
                    configureAndEnableNetworkExtensions()
                }
            }
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let identifier = request.identifier
        if let index = pendingIdentifiers.firstIndex(of: identifier) {
            pendingIdentifiers.remove(at: index)
        }
        let message = error.localizedDescription
        setState(.failed(message), for: identifier)
        if pendingIdentifiers.isEmpty {
            isBusy = false
            lastMessage = "Extension request failed: \(message)"
        }
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        return .replace
    }

    private func setState(_ state: ExtensionState, for identifier: String) {
        if identifier == Self.filterBundleIdentifier {
            filterState = state
        } else if identifier == Self.dnsProxyBundleIdentifier {
            dnsProxyState = state
        }
    }
}
