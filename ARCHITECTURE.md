# FOCUS LOCK — Architecture

Date: 2026-12-25. This describes the intended system and marks which parts are
built and verified.

## 1. Principles

1. The interface is an unprivileged client. It never keeps the lock alive and
   cannot directly deactivate enforcement.
2. The privileged daemon owns the database, the session state, the schedule
   and the policy file.
3. Network enforcement runs in Network Extension system extensions, in a
   global context independent of the logged-in user.
4. All data is local. No network calls are made by the app, daemon, core or
   CLI.
5. Fail safe: when enforcement state is uncertain (corrupt state, missing
   policy file, failed checks), report the failure and do not release
   restrictions.
6. Every decision and failure is logged with the rule, profile, session,
   mechanism and reason.

## 2. Components

```
+---------------------------+
|  FocusLockApp (SwiftUI)   |  unprivileged, standard-user context
|  dashboard, editors,      |
|  sessions, inbox, diag    |
+-------------+-------------+
              | XPC: status, start session, capture, study plan, admin recovery;
              | editing (guarded in core). Caller must be com.focuslock.app,
              | same Team ID (setConnectionCodeSigningRequirement).
              v
+---------------------------+        +--------------------------------------+
| FocusLockDaemon (root)    |------->| SQLite DB (root-owned, WAL, FULL sync)|
|  FocusLockCore:           |        |  profiles, groups, schedules,        |
|   FocusLockService        |        |  sessions, logs, curiosity,          |
|   Scheduler, SessionClock |        |  dependency suggestions, settings    |
|  health checks            |        +--------------------------------------+
|  app monitor (terminate)  |------->| active-policy.json (root-owned, 0644)|
|  admin recovery (Security)|        +------------------+-------------------+
+---------------------------+                           |
                                                        | read-only
                           +----------------------------+----------------------------+
                           v                                                         v
              +-----------------------------+                     +-----------------------------+
              | FocusLockFilter (sysext)    |                     | FocusLockDNSProxy (sysext)  |
              | NEFilterDataProvider        |                     | NEDNSProxyProvider          |
              | per-flow allow/drop         |                     | NXDOMAIN / forward          |
              +--------------+--------------+                     +--------------+--------------+
                             | append JSONL                                        | append JSONL
                             +------------------+-----------------------------------+
                                                v
                                    decision-log.jsonl (drained by daemon into logs)

FocusLockCore: portable Swift library used by daemon, app, CLI (and extensions
for rule evaluation types). Vendored SQLite C amalgamation.
```

Targets in `Package.swift`:

| Target | Platform | Status |
| --- | --- | --- |
| `CSQLite` | all | Built (vendored SQLite 3.55.0 amalgamation, public domain) |
| `FocusLockCore` | all | Built and tested on Linux |
| `FocusLockCLI` | all | Built and smoke-tested on Linux |
| `FocusLockXPC` (shared types) | macOS | Compiles in macOS CI; not run on a Mac |
| `FocusLockDaemon` | macOS | Compiles in macOS CI; not run on a Mac |
| `FocusLockFilter` | macOS | Compiles in macOS CI; not run on a Mac |
| `FocusLockDNSProxy` | macOS | Compiles in macOS CI; not run on a Mac |
| `FocusLockApp` | macOS | Compiles in macOS CI; not run on a Mac |

## 3. Core modules (verified)

- **DomainRules.swift** — rule parsing and validation (exact host, wildcard
  subdomains, IPv4/IPv6 exact), deterministic matching and ranking, default
  deny, application policy (deny by default when enforced).
- **Models.swift** — `Profile`, `Strictness` (Standard Strict / Maximum Lock),
  `DomainGroup`, `ApplicationRule`, `BreakPolicy`, `BreakReminder` (pure
  next-reminder arithmetic; never unlocks), `StudyEnvironment`,
  `PolicySnapshot`, `TemporaryException`.
- **Scheduler.swift** — weekly rules in their own IANA time zones, DST gap and
  fold handling, holidays, temporary overrides, deterministic overlap
  resolution, upcoming windows, missed-window recovery.
- **SessionEngine.swift** — `SessionRecord`, monotonic/checkpoint deadline
  arithmetic, restart rebase, invariant checks.
- **Service.swift** — `FocusLockService` facade: profile/rule/schedule
  mutations with strict-session guards (including `saveProfile` for the app
  editor), session start/refresh/complete with restart clock-anomaly logs,
  emergency recovery, network and application decisions with logging,
  blocked-page info, temporary exceptions, dependency suggestions, curiosity,
  dependency approval, logs and exports, profile import/export, health derived
  from checks, study-environment plan.
- **Store.swift** — SQLite wrapper (bound parameters, immediate transactions,
  savepoints), schema, repositories, dual-copy active session with CRC32,
  integrity check.
- **DependencyDiscovery.swift** — heuristic relation of a blocked host to an
  allowed domain with confidence and explanation; pending suggestions only.
- **Curiosity.swift**, **LogModels.swift** — models, filtering, CSV/JSON
  export.
- **Health.swift** — component health and overall state derivation.
- **Clock.swift** — `FocusClock`, `SystemClock` (monotonic clock,
  `kern.bootsessionuuid` on macOS / boot id on Linux).

## 4. Session lifecycle

1. User (or scheduler) starts a session. The service validates: no active
   session, no corrupt state, valid profile, duration in range.
2. A `PolicySnapshot` is frozen: profile rules plus domain-group rules,
   application rules, exception policy, logging flag, break policy, study
   environment.
3. A `SessionRecord` is created with a monotonic anchor and an initial
   duration. It is stored twice (primary + mirror) with CRC32 in one
   transaction. A session-start log entry is written.
4. The daemon writes `active-policy.json` (atomic replace) from the active
   snapshot.
5. While active:
   - daemon loop (1 s): `applySchedule`, `refreshSession` (rebase, complete at
     deadline, re-anchor and checkpoint), rewrite policy file, drain extension
     decisions, terminate prohibited applications.
   - content filter and DNS proxy read the policy file on each decision and
     append decision records (JSONL).
   - app and CLI see remaining time via daemon/core; edits, stop, pause,
     shorten, profile switch, new session start, log deletion, profile import
     and dependency approval are rejected while remaining > 0.
6. At remaining = 0 the service marks the session completed, stores it in
   history and clears the active copies in one transaction. The daemon writes
   an inactive policy file.

## 5. Deadline strategy

Detailed in ADR-0003. Summary:

- **Same boot:** `remaining = remainingAtAnchor - (monotonicNow - anchorMonotonic)`.
  Wall-clock changes (forward or backward) have no effect. Checkpointing
  (re-anchoring) preserves the remaining value.
- **After restart:** the monotonic clock restarted, so
  `remaining = remainingAtCheckpoint - max(0, wallNow - checkpointWall)`.
  A backwards wall-clock change gives a negative delta, clamped to 0: it can
  never shorten the session. A forwards change while the Mac was off or
  asleep outside a boot reduces remaining time; this cannot be detected
  without a trusted time source and is a documented admin-level limitation.
- **Corruption:** primary copy CRC/decode failure falls back to the mirror
  copy; both failing yields `.corrupt`; the service throws
  `sessionStateCorrupt`, opens no new session, permits no policy edits, and
  keeps the last policy file (fail closed). Only administrator emergency
  recovery clears it.

## 6. Schedule semantics

- Weekly windows: weekdays (ISO Mon=1..Sun=7), local start time, duration in
  elapsed minutes, time zone identifier.
- DST gap: Calendar shifts the time forward by the gap; DST fold: the earlier
  instant is chosen.
- Holidays skip windows whose start falls in `[start, end)`.
- Overrides skip windows starting inside their range, or define a profile
  window that takes precedence.
- Overlap ranking: override > schedule; higher priority; earlier start; longer
  end; lower profile UUID.
- An active session always continues to its own end; a later window does not
  replace it. A window missed while the Mac was off is active when the daemon
  starts inside it.
- `BreakPolicy` never releases restrictions; breaks only affect study prompts
  and notifications. The app shows the next reminder time in the Dashboard
  and, when the frozen profile allows it, schedules local macOS notifications
  for the remaining reminder times (`BreakReminder.reminderTimes`). Nothing
  else is sent and nothing unlocks.

## 7. Rule semantics

Documented at the top of `DomainRules.swift`. Brief:

- `example.com` exact; `*.example.com` subdomains only (not apex, not
  `notexample.com`); `lectures.example.com` exact.
- `allow`/`deny` with priority (higher wins), then exact over wildcard, longer
  pattern, deny over allow, rule id.
- No matching rule → deny.
- Unknown hostname (IP-only flow) → deny and log as uncertain.
- IP literals supported as exact rules.
- URLs, ports, whitespace and malformed wildcards are rejected with clear
  errors; nothing is guessed.

## 8. Storage

SQLite (vendored 3.55.0), WAL, `synchronous=FULL`, foreign keys on, busy
timeout 5 s, bound parameters only, immediate transactions with savepoints.
Tables: `schema_version`, `profiles`, `domain_groups`, `schedule_rules`,
`holidays`, `schedule_overrides`, `active_session`, `active_session_backup`,
`sessions`, `logs` (indexed by timestamp), `curiosity`,
`dependency_suggestions`, `settings`. JSON payloads are versioned by type
(secondsSince1970 dates). Schema versioning hook exists; migrations for v2+
must be additive and must never weaken enforcement (see SECURITY.md).

## 9. Enforcement health

Components: enforcement service, network filter, DNS proxy, application
control, deadline recovery, account setup. Each has a status (`ok`,
`degraded`, `unavailable`, `permissionRequired`, `notApplicable`) and a detail
text from a real check. Overall precedence is in `HealthEvaluator`:
service/permission → network filtering → application control → partially →
fully. No checks recorded → "service unavailable", never green. The daemon
writes check results every 15 s; the app only displays them.

## 10. Data flow for dependency discovery

1. While a strict session runs, a blocked flow with an identified host and no
   explicit deny rule (default deny) creates or updates a pending suggestion
   with: host, profile, session, first/last seen, count, source apps, related
   allowed domain (label-suffix heuristic), confidence (`likely` for a
   subdomain, `possible` for a shared parent, `unknown` otherwise) and a plain
   explanation.
2. Nothing is approved automatically. The host stays blocked.
3. The user approves (outside a strict session) or rejects at any time.
   Approval adds an exact allow rule to the profile; rejection is remembered.

## 11. Study environment

`StudyEnvironmentPlan` contains only: applications allowed by the active
snapshot (or profile), local files that exist, and lecture URLs whose host is
allowed. Everything else is listed as skipped with a reason. Local files work
offline; lecture URLs need internet and this is stated to the user.

The daemon computes the plan (`fetchStudyPlan` XPC) and the app opens only its
items with `NSWorkspace`, then shows what was opened and skipped. The plan is
read-only; it cannot change policy or a session.

## 12. Extension activation and first-run wizard (App)

`ExtensionActivationController` (in the signed app) owns the activation
sequence, because `OSSystemExtensionRequest` and the Network Extension
configuration objects belong to the container app:

1. `activationRequest` for `com.focuslock.app.filter` and
   `com.focuslock.app.dnsproxy`. macOS asks an administrator for approval.
2. On completion, the app creates and enables the filter configuration
   (`NEFilterManager`, `NEFilterProviderConfiguration` with sockets and
   browsers, no packet filter) and the DNS proxy configuration
   (`NEDNSProxyManager`, `NEDNSProxyProviderProtocol`), then reloads them.
3. `refreshStatus()` reads the real enabled state from both managers.
4. `deactivateExtensions()` disables both configurations and requests removal
   of both system extensions.

`SetupWizardView` is shown on first launch (flag in `UserDefaults`) and can be
reopened from the sidebar or menu. Steps: welcome; what is and is not enforced;
permissions (install button, live status, System Settings shortcut); Maximum
Lock account check; final health report from the daemon.

The daemon has no Network Extension entitlement and does not read the app's
configurations. It independently verifies the extensions through heartbeat
files (`extension-heartbeat-<mechanism>.json`, rewritten every 2 s):
missing file, wrong mechanism, dead pid or age > 8 s all report the component
as unavailable. The app's report is never used as proof of health.

## 13. Extension-host communication files

- `active-policy.json` — daemon writes atomically (temporary file + POSIX
  rename, 0644); extensions read it per decision. Missing/unreadable while an
  extension runs → fail closed (drop / SERVFAIL) and log the failure.
- `decision-log.jsonl` — extensions append one JSON record per line using a
  fresh `O_APPEND` open; the daemon renames the live file to a processing
  name, reads it, then deletes it. Records written during rotation land in
  the new live file and are not lost.
- `extension-heartbeat-<mechanism>.json` — extension liveness, 2 s interval.

## 14. Deployment (macOS)

- `/Applications/FOCUS LOCK.app` — SwiftUI app, `com.focuslock.app`.
- `FOCUS LOCK.app/Contents/Library/SystemExtensions/com.focuslock.app.filter.systemextension`
  and `…dnsproxy.systemextension` — Network Extension system extensions.
- `/Library/Application Support/FocusLock/FocusLockDaemon` — root LaunchDaemon
  binary; plist `com.focuslock.daemon.plist`.
- `/Library/Application Support/FocusLock/focuslock.sqlite`,
  `active-policy.json`, `decision-log.jsonl`.
- `/Library/Logs/FocusLock/daemon.log`.

See docs/BUILDING_MACOS.md and docs/INSTALL.md. The activation wizard, the
packaging script (`scripts/package-macos.sh`) and the daemon install/uninstall
scripts exist and are syntax-checked/compiled in CI, but no signed or
notarized build has been produced and none of the scripts has been run on a
Mac (TASKS.md M3/M8).

## 15. XPC interface and caller restriction

`FocusLockDaemonProtocol` (`Platforms/macOS/Shared/FocusLockXPC.swift`):

- Read/admin: `fetchStatus`, `fetchProfiles`, `fetchRecentLogs`,
  `fetchSchedule`, `fetchHolidays`, `fetchScheduleOverrides`,
  `fetchDependencySuggestions`, `fetchCuriosity`, `fetchStudyPlan`,
  `blockedPageInfo`, `exportLogs`, `exportCuriosity` (CSV or JSON of all
  local data; the app asks for a save location and writes the file).
- Actions that cannot weaken a lock: `startSession`, `captureCuriosity`,
  `setCuriosityReviewed`, `deleteCuriosity`, `rejectDependency`, `refresh`.
- User-authorized session action: `grantTemporaryException` (one exact host,
  only when the frozen profile sets `allowTemporaryExceptions`, ends at the
  session deadline at the latest, always logged, daemon rewrites the policy
  file immediately). The status payload carries `allowTemporaryExceptions`
  and the granted `temporaryExceptions` so the app can show them.
- Editing (guarded by `FocusLockService`; refused during a strict session):
  `saveProfile`, `deleteProfile`, `saveScheduleRule`, `deleteScheduleRule`,
  `saveHoliday`, `deleteHoliday`, `saveScheduleOverride`,
  `deleteScheduleOverride`, `approveDependency`.
- Emergency: `emergencyRecovery` (macOS administrator authorization inside
  the daemon, mandatory reason, logged).
- Deliberately absent: stop, pause, shorten, profile switch, policy snapshot
  edit, log deletion, profile import.

Caller restriction: the listener sets `setConnectionCodeSigningRequirement`
to `anchor apple generic and identifier "com.focuslock.app" and certificate
leaf[subject.OU] = "<daemon Team ID>"`. The Team ID is read from the daemon's
own signature. Without a Team ID the daemon refuses XPC connections (fail
closed; the enforcement loop continues) unless the development variable
`FOCUSLOCK_XPC_ALLOW_ANY=1` is set, which the install script never adds.

## 16. App client features

- Dashboard: session state, remaining time, health components, break
  reminder time, counts. During an active session whose profile allows
  temporary exceptions, a **Temporary exception…** sheet asks for one exact
  host; granted exceptions are listed with their end time. The daemon
  decides and refuses when the profile does not allow exceptions. A
  **Why is a site blocked?…** sheet looks up one host in the active session
  (`blockedPageInfo` XPC → `FocusLockService.blockedPageInfo`): blocking
  rule, profile, remaining time and the allowed next actions (capture as
  curiosity, or grant an exact-host temporary exception when the frozen
  profile allows it). It changes nothing by itself.
- Profiles: profile cards + editor sheet (name, strictness, default duration,
  temporary exceptions, application allowlist, website rules, application
  rules, study environment, break policy). Saving sends the whole `Profile`
  to the daemon.
- Schedule: weekly rule form and saved-rule list with delete; holiday
  editor (name, start, end) and one-off override editor (skip, or a strict
  profile session, with strictness and priority). All edits are refused by
  the daemon during a strict session.
- Dependencies: list of blocked domains that may be needed by an allowed
  site, with confidence, related allowed domain, blocked count and apps.
  Approve adds an exact allow rule to the profile (refused during a strict
  session); reject is allowed at any time. Nothing is approved automatically.
- Sessions: start a strict session (confirm dialog), open the study
  environment.
- Curiosity Inbox: list, search, mark reviewed, delete, export the whole
  inbox as CSV or JSON. The capture bar and the global ⌥⌘I Carbon hotkey
  (active while FOCUS LOCK runs) save ideas via the daemon.
- Logs and Diagnostics: recent log entries with full-log CSV/JSON export,
  emergency recovery sheet with a mandatory reason.
- None of these UI paths exists yet on a Mac runtime; they are compiled in
  the macOS CI job only.

## 17. New macOS components (local block page, notifications, updater, ES)

- **Local block page** (`Daemon/LocalBlockPageServer.swift`): the daemon runs
  an `NWListener` bound to `127.0.0.1:47800` only. It answers `GET /` and
  `GET /blocked?host=…` with `BlockPageHTML.render` (core, tested on Linux),
  headers `Content-Security-Policy` (no scripts, no forms, no remote URLs),
  `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`,
  `Referrer-Policy: no-referrer`. Other methods get 405, other paths 404,
  oversized requests 431. It never changes state. The app opens it from the
  **Why is a site blocked?…** sheet. macOS content filters cannot inject a
  page into blocked connections, so the filter still drops the flow.
- **Break notifications** (`App/BreakNotificationController.swift`): local
  `UserNotifications` requests scheduled from `reminderTimes` for an active
  session when the frozen profile preference is on; cancelled when the
  session changes or ends. Title and fixed text only. Never unlocks.
- **Manual updater** (`Shared/UpdateVerifier.swift`,
  `Daemon/UpdateInstaller.swift`, `App/UpdateController.swift`, core
  `AppVersion`): **FOCUS LOCK → Install Update from File…** verifies a locally
  selected bundle (identifier, strict signature, Team ID = running app,
  embedded extensions with same Team ID, newer version), then XPC
  `installUpdate` makes the daemon verify it again, refuse during a strict
  session or damaged state, and swap the bundle in `/Applications` with a
  backup and rollback. No network access.
- **Endpoint Security launch prevention**
  (`Daemon/EndpointSecurityGuard.swift`): optional `es_new_client` +
  `es_subscribe(AUTH_EXEC)`. A denial is requested only for user-facing app
  bundles (inside an `/Applications/` folder) with a bundle identifier and
  only when the frozen policy enforces the application allowlist; the
  decision comes from `FocusLockService.decideApplication` (logged). The ES
  cache is cleared whenever the session/allowlist state changes. Without the
  Apple-granted entitlement the guard stays inactive and health reports
  Application control as degraded; the polling + termination mechanism
  continues.
