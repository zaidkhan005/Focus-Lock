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
| `App/` | `FocusLockApp` | Unprivileged SwiftUI client: dashboard, profile/rule/schedule editors (incl. holidays and one-off overrides), dependency suggestions, sessions with study launcher, curiosity inbox, global ⌥⌘I hotkey, break reminders, setup wizard, extension activation controller, diagnostics |
| `Config/` | — | Info.plist, entitlements and LaunchDaemon plist templates |

Status:

- All targets here compile in the CI macOS job (2026-12-25, run 51781762393).
  This environment has no macOS SDK, so local builds on Linux cannot compile
  them.
- Activation flow is implemented in the app: system extension requests for
  both extensions, content filter and DNS proxy configuration save, status
  checks and deactivation. Compiles in CI; untested on hardware.
- The daemon checks extension liveness through heartbeat files written by the
  extensions every 2 seconds (age, mechanism name, live pid).
- XPC callers are restricted with `NSXPCListener.setConnectionCodeSigningRequirement`
  to identifier `com.focuslock.app` and the daemon's own Team ID. An unsigned
  daemon refuses XPC connections (fail closed; enforcement loop keeps
  running) unless `FOCUSLOCK_XPC_ALLOW_ANY=1` is set for development.
- The app editors (profiles, rules, schedules), curiosity inbox, study
  launcher, break reminder box and global hotkey use daemon XPC methods that
  call `FocusLockService`; strict-session guards live in the core.

Known gaps:

- Runtime behaviour is untested: extension activation, filter and DNS proxy,
  daemon, XPC caller check, hotkey and the app UI have not been run on a Mac.
- Holidays and one-off schedule overrides are edited in the Schedule view;
  dependency suggestions are reviewed in the Dependencies view. Both use
  daemon XPC methods that call `FocusLockService`, so the strict-session
  guards live in the core. Study environments are edited in the profile
  editor and opened from Sessions.
- No signed or notarized build yet; scripts are written but not run on a Mac.

See `../../docs/BUILDING_MACOS.md`, `../../docs/INSTALL.md` and
`../../ARCHITECTURE.md`.
