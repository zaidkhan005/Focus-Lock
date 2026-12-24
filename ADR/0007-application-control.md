# ADR-0007: Application control by monitoring and termination; no launch prevention claim

Status: Accepted (2026-12-24). Core policy tested; daemon monitor written, not
compiled.

## Context

Profiles can define an application allowlist (deny by default when enabled).
macOS does not give third-party apps a general "block launch" API without
Endpoint Security, whose entitlement is restricted and granted case by case.

## Decision

- Core: `PolicyEngine.decideApplication` with deny-by-default when the profile
  enables the allowlist; explicit deny always wins; unidentified app is
  denied; network flows from a prohibited app are denied too.
- Daemon: polls `NSWorkspace.shared.runningApplications` while a session with
  an application allowlist runs, logs each decision, and calls
  `forceTerminate()` on prohibited regular apps. It never terminates itself or
  the network extensions.
- Launch prevention is **not** claimed. Health reports application control as
  `degraded` with the text "terminates prohibited apps; launch prevention is
  not active".
- Endpoint Security is not used: the entitlement requires Apple approval and
  is intended for security products. It can be added later for signed builds
  if Apple grants it, which would upgrade health to `ok`.
- Hiding icons or disabling buttons is not enforcement and is not used.

## Consequences

- A prohibited application can run briefly (up to one poll interval).
- The daemon's `NSWorkspace` use from a root LaunchDaemon must be tested on
  macOS hardware (Q3). If it does not work in some boot/login configurations,
  fall back to `proc_listallpids` + bundle path resolution.
- Installation restrictions and system settings restrictions are admin/MDM
  level and are left to Maximum Lock setup and optional configuration profiles.
