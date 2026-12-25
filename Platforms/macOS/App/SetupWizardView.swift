import SwiftUI
import FocusLockCore
import FocusLockXPC

/// First-run setup wizard. It explains what FOCUS LOCK does, which
/// permissions are needed and why, what is enforced and what is not, and it
/// installs the system extensions and Network Extension configurations.
///
/// The wizard never claims enforcement on its own. The final step shows the
/// daemon's health report, which comes from real heartbeat and state checks.
struct SetupWizardView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activation: ExtensionActivationController
    @AppStorage("focuslock.setupCompleted") private var setupCompleted = false
    let onFinish: () -> Void

    @State private var step: Step = .welcome

    enum Step: Int, CaseIterable, Identifiable {
        case welcome
        case howItWorks
        case permissions
        case accounts
        case finish

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .howItWorks: return "What is enforced"
            case .permissions: return "Install and enable"
            case .accounts: return "Maximum Lock"
            case .finish: return "Enforcement health"
            }
        }

        var isLast: Bool { self == .finish }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch step {
                    case .welcome: welcomeStep
                    case .howItWorks: howItWorksStep
                    case .permissions: permissionsStep
                    case .accounts: accountsStep
                    case .finish: finishStep
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 680, height: 620)
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("FOCUS LOCK setup").font(.headline)
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count) — \(step.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Skip for now") { onFinish() }
                .buttonStyle(.link)
        }
        .padding(16)
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") {
                    if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
                }
            }
            Spacer()
            if step.isLast {
                Button("Finish") {
                    setupCompleted = true
                    onFinish()
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") {
                    if let next = Step(rawValue: step.rawValue + 1) { step = next }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    // MARK: Step 1

    private var welcomeStep: some View {
        Group {
            Text("FOCUS LOCK protects your attention from your own impulse decisions.")
                .font(.title3.bold())
            Text("You decide before the session which websites and applications are allowed. During a strict session, FOCUS LOCK enforces that choice until the deadline. There is no stop button while a session runs.")
            bullet("Free forever: no subscriptions, no accounts, no paid features.")
            bullet("Private and offline: no telemetry, no cloud, all data stays on this Mac.")
            bullet("Open source under the GNU GPL-3.0-or-later.")
            Text("This wizard explains what FOCUS LOCK can enforce, what it cannot enforce, and installs the two system extensions that do the network filtering. You need administrator approval once for the extensions.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Step 2

    private var howItWorksStep: some View {
        // SwiftUI view builders accept at most 10 direct children, so the text
        // is split into two groups.
        Group {
            Group {
                Text("What is enforced during a strict session").font(.title3.bold())
                bullet("Websites: deny by default. Only domains you allow are reachable. Blocking is per host, not per page.")
                bullet("Applications: when the profile enforces an allowlist, prohibited applications are terminated after launch. Launch prevention is not available without a special Apple entitlement, so it is not claimed.")
                bullet("The lock lives outside this app: a root background service owns the session and two system extensions filter network traffic. Closing this window, force-quitting the app, logging out or restarting does not end a session.")
                bullet("The timer uses a monotonic clock. Changing the system clock while the Mac is on does not shorten a session. Changing the clock forward while the Mac is off is an administrator-level limitation and is documented.")
            }
            Group {
                Divider()
                Text("What is not enforced").font(.headline)
                bullet("Exact URLs inside an HTTPS page are not inspected. FOCUS LOCK does not intercept TLS or install certificates.")
                bullet("Some browsers (usually Chromium-based ones) do not report the host name to the filter. Their connections are blocked by default deny unless an IP rule allows them.")
                bullet("VPNs and proxies are not blocked. Creating one normally needs an administrator.")
                bullet("An administrator can stop the service or remove the extensions. This is why Maximum Lock removes administrator rights from the daily account.")
                bullet("Without internet, allowed websites cannot load. Local files and the timer still work, and restrictions stay in place.")
            }
        }
    }

    // MARK: Step 3

    private var permissionsStep: some View {
        Group {
            Text("Permissions needed").font(.title3.bold())
            Text("FOCUS LOCK needs two system extensions from Apple's Network Extension framework. macOS installs them only after an administrator approves them.")
                .foregroundStyle(.secondary)

            GroupBox("Content filter (required)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Decides each new network connection. Without it, website blocking does not work.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    statusRow("Content filter extension", activation.filterState.label, ok: activation.filterState.isActive)
                    statusRow("Content filter configuration", activation.contentFilterEnabled ? "Enabled" : "Not enabled", ok: activation.contentFilterEnabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("DNS proxy (recommended)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stops blocked domain names from resolving and improves blocking for apps that do not report host names.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    statusRow("DNS proxy extension", activation.dnsProxyState.label, ok: activation.dnsProxyState.isActive)
                    statusRow("DNS proxy configuration", activation.dnsProxyEnabled ? "Enabled" : "Not enabled", ok: activation.dnsProxyEnabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Button("Install and enable extensions…") {
                    activation.installAndEnableExtensions()
                }
                .disabled(activation.isBusy)
                Button("Open Login Items & Extensions settings") {
                    activation.openExtensionSettings()
                }
                Button("Check again") {
                    activation.refreshStatus()
                    model.requestDaemonRefresh()
                }
            }

            if let message = activation.lastMessage {
                Banner(text: message, style: .info)
            }
            Text("macOS asks for an administrator password when the extensions are installed. After approval, enable FOCUS LOCK in System Settings if macOS asks. If the button fails because the app is not in /Applications or the extensions are not embedded, the app is not packaged correctly (see docs/BUILDING_MACOS.md).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Step 4

    private var accountsStep: some View {
        Group {
            Text("Maximum Lock (optional, recommended)").font(.title3.bold())
            Text("Standard Strict already stops ordinary user-level attempts to escape a session. An administrator can still stop the service, remove the extensions, change the clock or edit settings. Maximum Lock closes that gap by removing administrator rights from your daily account.")
                .foregroundStyle(.secondary)
            bullet("Keep a separate administrator account for recovery. Do not keep its password at hand during study sessions.")
            bullet("Use a standard (non-administrator) account every day.")
            bullet("Install FOCUS LOCK as the administrator, then switch to the standard account.")
            bullet("Emergency recovery still works from the administrator account. It is logged and needs the administrator password.")
            Divider()
            accountStatus
            Text("FOCUS LOCK never downgrades Maximum Lock silently. If the setup check fails, the health panel reports “Partially enforced” and names the missing item.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var accountStatus: some View {
        if let component = model.status?.components.first(where: { $0.component == .accountSetup }) {
            statusRow(component.component.displayName, component.status.rawValue.capitalized + " — " + component.detail, ok: component.status == .ok)
        } else {
            Text("The daemon has not reported the account check yet. Connect to the service and press “Check again”.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Button("Check again") {
            model.requestDaemonRefresh()
        }
    }

    // MARK: Step 5

    private var finishStep: some View {
        Group {
            Text("Enforcement health").font(.title3.bold())
            if let status = model.status {
                if status.sessionStateCorrupt {
                    Banner(text: "Saved session state is damaged. FOCUS LOCK fails closed and needs administrator emergency recovery.", style: .warning)
                }
                HealthBadge(overall: status.healthOverall)
                ForEach(status.components, id: \.component) { component in
                    statusRow(
                        component.component.displayName,
                        "\(component.status.rawValue.capitalized) — \(component.detail)",
                        ok: component.status == .ok
                    )
                }
                if !status.missingProtections.isEmpty {
                    Divider()
                    Text("Missing or degraded protections").font(.headline)
                    ForEach(status.missingProtections, id: \.self) { item in
                        bullet(item)
                    }
                }
                Text("“Fully enforced” appears only when the daemon, the content filter, the DNS proxy and deadline recovery all report healthy checks. It is never shown just because a button was pressed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Banner(text: model.connectionError ?? "Waiting for the enforcement service. If the service is not installed, website enforcement is not active.", style: .warning)
            }
            HStack {
                Button("Refresh health") {
                    model.requestDaemonRefresh()
                    activation.refreshStatus()
                }
                Button("Open Login Items & Extensions settings") {
                    activation.openExtensionSettings()
                }
            }
            Divider()
            Text("Next steps").font(.headline)
            bullet("Create a profile with the websites and applications you allow in Profiles. Add weekly sessions, holidays and one-off overrides in Schedule. The command-line client can also manage the core.")
            bullet("Start a strict session from Sessions. Confirm the deadline before you start.")
            bullet("If a site is missing a required login or media domain, open Dependencies after the session and approve only the domains you recognise. Approving is locked during a strict session.")
            Text("You can reopen this wizard at any time from the FOCUS LOCK menu.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Small helpers

    @ViewBuilder
    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•")
            Text(text)
        }
    }

    @ViewBuilder
    private func statusRow(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.bold())
                Text(value).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
