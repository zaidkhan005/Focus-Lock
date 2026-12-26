# Privacy review

Date: 2026-12-25. Scope: the source tree as written. Status: **design review
complete; runtime behaviour on macOS has not been observed** (no Mac in this
environment).

## Data inventory

| Data | Where | Owner / mode | Leaves the Mac? |
| --- | --- | --- | --- |
| Profiles, website/application rules, schedules, holidays, overrides | SQLite `/Library/Application Support/FocusLock/focuslock.sqlite` | root:wheel 0600 | No |
| Active strict-session state (frozen policy, deadline, temporary exceptions), mirrored copy | Same database (`active_session`, `active_session_backup`) | root:wheel 0600 | No |
| Logs: timestamp, category, destination (host, app bundle id), result, profile/session/rule ids, mechanism, reason, detail, uncertainty | Same database | root:wheel 0600 | No |
| Curiosity items (text, tags, priority, timestamps) | Same database | root:wheel 0600 | No |
| Dependency suggestions (blocked hosts) | Same database | root:wheel 0600 | No |
| Health check results | Same database (`settings` table) | root:wheel 0600 | No |
| Active policy file read by the extensions | `/Library/Application Support/FocusLock/active-policy.json` | root-owned directory 0755; file 0644 | No |
| Extension decision records (host, app, verdict) | `/Library/Application Support/FocusLock/decision-log.jsonl` | root-owned directory 0755; file 0644 | No |
| Extension heartbeats (mechanism, pid, timestamp, version) | Same directory | 0644 | No |
| Daemon log | `/Library/Logs/FocusLock/daemon.log` | root | No |
| "Setup completed" flag | `~/Library/Preferences/com.focuslock.app.plist` | user | No |

The app has no account, no identifier and no cloud storage. The CLI uses the
same local database (or a path you pass with `--db`).

## Network activity

- `FocusLockCore`, `FocusLockCLI`, the daemon and the app make **no outbound
  network requests**. No telemetry, analytics, ads, crash upload or licence
  check exists in the source.
- The **content filter** extension reads only the local policy file and
  appends local decision records. It does not inspect TLS content and does
  not send traffic anywhere.
- The **DNS proxy** extension is a DNS proxy by design: it answers blocked
  names with NXDOMAIN locally and forwards allowed queries to the upstream
  resolvers configured on the Mac. That is user DNS traffic, not telemetry;
  no copy is stored or sent anywhere else. DNS query contents are not logged
  as a whole: decision records contain the queried host, not the response.
- The **local block page** is the only listening socket: the daemon binds
  TCP 47800 on `127.0.0.1` only and answers `GET /` and `GET /blocked?host=…`
  with a static page (inline CSS only, strict Content-Security-Policy, no
  scripts, no forms, no remote URLs, `Cache-Control: no-store`). Other methods
  get 405, other paths 404. It is read-only and cannot change policy. No
  request data is logged or sent anywhere.
- The **manual updater** downloads nothing and makes no network request. It
  reads a file the user selects (`.zip`, `.dmg` or `.app`), checks the code
  signature and Team ID locally, copies the bundle to a temporary directory
  and, after the daemon installs it, removes the temporary copy. The chosen
  path is local data only.
- **Break notifications** are local notifications scheduled by the app on
  this Mac (`UserNotifications`, title and fixed text only: no browsing data,
  no host names, no app names). They are removed when the session ends.
- System extensions are sandboxed by macOS; their entitlements are only the
  Network Extension roles in `Platforms/macOS/Config/*.entitlements`. The
  daemon uses the Endpoint Security entitlement only when the build enables
  it (`Platforms/macOS/Config/Daemon.entitlements`) and receives executable
  paths of launched applications for allow/deny decisions; nothing is sent
  off the Mac.

## Visibility and transparency

- Every enforcement decision inside a strict session is logged locally
  (unless the profile turns logging off) with timestamp, destination, result,
  profile, session, rule, mechanism and reason. Decisions where the hostname
  cannot be identified are logged with an uncertainty field.
- Emergency recovery needs macOS administrator authorization, a mandatory
  reason, and is logged under `.recovery`.
- The health panel is derived from real checks: daemon state, extension
  heartbeats, deadline state, account check. Missing checks report unavailable,
  never healthy.
- Logs and curiosity items can be exported locally (CSV/JSON) and deleted
  outside strict sessions.

## Permissions requested

- Administrator approval for the two system extensions and their Network
  Extension configurations (required for network filtering).
- Notification permission for break reminders (optional; the app asks only
  when a session with break reminders starts, and works without it).
- Endpoint Security launch prevention needs the Apple-granted restricted
  entitlement; macOS may also require Full Disk Access (TCC) for the daemon
  bundle. Without the entitlement the daemon does not use Endpoint Security.
- No Accessibility permission, no Screen Recording, no
  camera/microphone/location/contacts/calendars.
- No LaunchAgent; one root LaunchDaemon (`com.focuslock.daemon`).

## Risks and limits

- The shared directory is root-owned 0755, so any local user can read the
  policy file, heartbeats and the decision log while the Mac runs. They contain
  hosts and app bundle identifiers you chose to allow or block. The database
  (logs, curiosity text) is 0600 root-only.
- The decision log can grow between daemon drains (drained every second) and
  is rotated by rename; the database grows with logs and is bounded only by
  user deletion and rotation of the decision log.
- A local administrator can read the database and change it (documented
  Standard Strict limit; Maximum Lock removes administrator rights from the
  daily account).
- No runtime observation on macOS yet: file modes, sandbox behaviour and
  actual log contents must be checked on a Mac (TASKS.md, Milestone 7).

## Conclusion

The design is local-only and free of telemetry. The open work is the macOS
runtime verification of permissions, file modes and network behaviour listed
in TASKS.md.
