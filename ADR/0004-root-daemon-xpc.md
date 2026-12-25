# ADR-0004: Root LaunchDaemon owns state; the app is an unprivileged XPC client

Status: Accepted (2026-12-24). Daemon/app source compiles in the macOS CI job
(2026-12-25); not run on a Mac yet.

## Context

The dashboard must never keep the lock alive. Closing or crashing the UI must
not release restrictions. The user interface must not be able to deactivate
enforcement directly.

## Decision

- `FocusLockDaemon` runs as root via a LaunchDaemon plist (`UserName root`,
  `RunAtLoad`, `KeepAlive`, Mach service `com.focuslock.daemon`).
- It owns the SQLite database (root-owned, under
  `/Library/Application Support/FocusLock/`), the session state, the schedule
  loop, the policy file for the extensions, application monitoring and health
  checks.
- The app connects over XPC using a narrow protocol: `fetchStatus`,
  `fetchProfiles`, `fetchRecentLogs`, `startSession`, `captureCuriosity`,
  `emergencyRecovery`, `refresh`. There is no stop, pause, shorten, profile
  switch or policy edit method.
- `emergencyRecovery` always asks macOS to verify administrator credentials
  (Authorization Services, `system.privilege.admin`) inside the daemon before
  ending a session; the action is always logged with a reason.
- System extensions are loaded by the system independently of the app and of
  the logged-in user; they read the policy file.

## Consequences

- Closing/force-quitting the UI does nothing to the lock (core-verified state
  separation; OS behaviour to be tested).
- An administrator can still stop the daemon or remove the extension; this is
  accepted for Standard Strict and is why Maximum Lock removes admin rights
  from the daily account.
- The XPC interface currently relies on the safety-by-design of its methods.
  Restricting callers to the app's code signature (Team ID requirement) is a
  TODO for signed builds (TASKS.md, M4).
- Profile editing through the UI is not implemented yet; the CLI and core
  cover profile/rule/schedule management. The app's profiles view is
  read-only.
