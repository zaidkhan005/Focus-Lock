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
| `App/` | `FocusLockApp` | Unprivileged SwiftUI client, first-run setup wizard, extension activation controller (`ExtensionActivationController`) |
| `Config/` | — | Info.plist, entitlements and LaunchDaemon plist templates |

Status:

- All files here pass a Swift syntax parse (`swiftc -parse`) only. The macOS
  targets have **not been compiled or run**: this environment has no macOS
  SDK. The CI macOS job runs `swift build` to surface real compile errors.
- Activation flow is implemented in the app: system extension requests for
  both extensions, content filter and DNS proxy configuration save, status
  checks and deactivation. Untested on hardware.
- The daemon checks extension liveness through heartbeat files written by the
  extensions every 2 seconds (age, mechanism name, live pid).

Known gaps:

- The app has no profile/rule/schedule editors; the CLI and core cover those.
- XPC caller code-signature restriction is a TODO for signed builds.
- Compile or runtime errors are likely on the first macOS build; record fixes
  in DEVELOPMENT_LOG.md.

See `../../docs/BUILDING_MACOS.md` and `../../ARCHITECTURE.md`.
