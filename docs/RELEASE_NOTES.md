# Release notes and known limitations

## 0.1.0 — unreleased early alpha (source only)

No signed, notarized build exists yet. There is no download and no release
tag. The source builds and passes the core tests (89 tests, Linux and macOS CI,
Swift 6.1); the macOS app, daemon and network extensions compile in the macOS
CI job but have **not been run on a Mac**.

### What exists in the source tree

- Core policy engine: deny-by-default website rules (exact, wildcard
  subdomains, IP addresses, priorities, temporary rules, blocks), application
  allowlists, profiles, domain groups, temporary exceptions.
- Strict-session engine: frozen policy snapshot, locked stop/pause/shorten/
  profile switch/edit/new session, persistent deadline with mirrored state,
  restart recovery, monotonic-clock protection against wall-clock changes
  while booted, fail-closed corrupt state handling, administrator-authorized
  emergency recovery that is always logged.
- Scheduler: weekly rules, holidays, overrides, overlaps, IANA time zones and
  DST, missed windows.
- Local SQLite store (WAL, transactions, integrity check), local logs with
  CSV/JSON export and deletion guard, dependency suggestions, curiosity inbox
  with export, profile export/import, enforcement health evaluation.
- `focuslock-cli`: full local client for the core (runs on macOS and Linux).
- macOS layer (compiles in CI, not run on hardware): root LaunchDaemon with
  XPC service and code-signing caller restriction, Network Extension content
  filter and DNS proxy system extensions with heartbeats and local decision
  logs, SwiftUI app with setup wizard, profile/rule/schedule editors,
  curiosity inbox, study-environment launcher, break reminder box, global
  ⌥⌘I capture hotkey, extension activation flow and emergency recovery.
- Scripts (syntax-checked only, not run on a Mac): daemon install/uninstall,
  app packaging/signing/notarization, release verification.

### Known limitations

- **Not verified on macOS hardware.** No system extension has been approved or
  run, no daemon or app has been launched, no administrator dialog has been
  shown. Every hardware test in THREAT_MODEL.md is still "not tested".
- **No signed or notarized build**; requires an Apple Developer account.
- **Administrator overrides (Standard Strict):** an administrator can stop the
  daemon, remove the extensions, change the clock while the Mac is off, or
  edit the database. Maximum Lock removes administrator rights from the daily
  account but cannot stop an administrator.
- **Forward clock change while off** shortens a session; it cannot be detected
  locally without a trusted time source. Restarts that consume the remaining
  time are flagged in the log for review.
- **Hostname coverage:** HTTPS paths are not inspected and TLS is never
  intercepted. Some apps and browsers connect by IP address; those flows are
  denied by default deny unless an IP rule allows them. The DNS proxy covers
  UDP DNS only (no TCP fallback, no DoH/DoT).
- **Application control terminates after launch;** launch prevention needs the
  Endpoint Security entitlement and is not claimed.
- **VPNs and proxies** that are allowed to run can carry traffic around host
  filtering.
- **Break reminders** appear only in the app window. They never unlock
  anything. System notifications are not implemented.
- **Global hotkey** works only while FOCUS LOCK is running (no menu bar
  helper). When the app is not running, the in-window capture bar still works.
- **Study environments** are edited in the profile editor (applications,
  local files, lecture URLs) and opened from Sessions. Holidays and one-off
  schedule overrides are edited in Schedule; dependency suggestions are
  reviewed in Dependencies. The CLI offers the same operations.
- **No updates yet:** no automatic update check, no auto-install. Any future
  update must be manual, transparent and verified (see [UPDATES.md](UPDATES.md)).
- **Performance on a MacBook Air M2 (8 GB)** is not measured.
