# macOS platform layer

These targets compile only on macOS (`Package.swift` adds them inside
`#if os(macOS)`). They were written on a Linux host and have **not been
compiled or run**. Status is tracked in TASKS.md.

| Directory | Target | Purpose |
| --- | --- | --- |
| `Shared/` | `FocusLockXPC` | XPC protocol, status payload, shared policy file format, extension decision record, `ExtensionPolicyEvaluator` |
| `Daemon/` | `FocusLockDaemon` | Root LaunchDaemon: owns SQLite DB, session loop, schedule, policy file, decision-log drain, application termination, health checks, administrator-authorized emergency recovery |
| `Filter/` | `FocusLockFilter` | Network Extension content filter (`NEFilterDataProvider`) system extension |
| `DNSProxy/` | `FocusLockDNSProxy` | Network Extension DNS proxy (`NEDNSProxyProvider`) system extension |
| `App/` | `FocusLockApp` | Unprivileged SwiftUI client |
| `Config/` | — | Info.plist, entitlements and LaunchDaemon plist templates |

Known gaps:

- Extension activation (OSSystemExtensionRequest / NEFilterManager /
  NEDNSProxyManager save) is not implemented yet.
- The app has no profile/rule/schedule editors; the CLI and core cover those.
- XPC caller code-signature restriction is a TODO for signed builds.
- Compile errors are likely on the first macOS build; record fixes in
  DEVELOPMENT_LOG.md.

See `../../docs/BUILDING_MACOS.md` and `../../ARCHITECTURE.md`.
