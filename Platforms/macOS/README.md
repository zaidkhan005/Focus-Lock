# macOS platform layer

These targets compile only on macOS (`Package.swift` adds them inside
`#if os(macOS)`). They **compile in the GitHub Actions macOS CI job**
(macOS 15, `swift build`), but they have **not been run on a Mac**. Status is
tracked in TASKS.md.

| Directory | Target | Purpose |
| --- | --- | --- |
| `Shared/` | `FocusLockXPC` | XPC protocol, status payload, shared policy file format, extension decision record, `ExtensionPolicyEvaluator` |
| `Daemon/` | `FocusLockDaemon` | Root LaunchDaemon: owns SQLite DB, session loop, schedule, policy file, decision-log drain, application termination, health checks, administrator-authorized emergency recovery |
| `Filter/` | `FocusLockFilter` | Network Extension content filter (`NEFilterDataProvider`) system extension |
| `DNSProxy/` | `FocusLockDNSProxy` | Network Extension DNS proxy (`NEDNSProxyProvider`) system extension |
| `App/` | `FocusLockApp` | Unprivileged SwiftUI client, first-run setup wizard, extension activation controller (`ExtensionActivationController`) |
| `Config/` | — | Info.plist, entitlements and LaunchDaemon plist templates |

Status:

- All targets here compile in the CI macOS job (2026-12-25). This
  environment has no macOS SDK, so local builds on Linux cannot compile them.
- Activation flow is implemented in the app: system extension requests for
  both extensions, content filter and DNS proxy configuration save, status
  checks and deactivation. Compiles in CI; untested on hardware.
- The daemon checks extension liveness through heartbeat files written by the
  extensions every 2 seconds (age, mechanism name, live pid).

Known gaps:

- The app has no profile/rule/schedule editors; the CLI and core cover those.
- XPC caller code-signature restriction is a TODO for signed builds.
- Runtime behaviour is untested: extension activation, filter and DNS proxy,
  daemon, XPC and the app UI have not been run on a Mac.

See `../../docs/BUILDING_MACOS.md` and `../../ARCHITECTURE.md`.
