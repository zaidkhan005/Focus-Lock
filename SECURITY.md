# FOCUS LOCK — Security Policy

## Reporting a vulnerability

FOCUS LOCK is an early-alpha open-source project. Report suspected security
defects privately to the maintainers (open a private security advisory in the
repository, or contact the maintainer through the repository profile) rather
than in a public issue. Include: macOS version, hardware, steps to reproduce,
what you expected, what happened, and whether you used an administrator
account.

Do not test against other people's machines or data.

## Security assumptions

- The macOS installation, System Integrity Protection and code signing are
  trusted.
- The root daemon, its database, the policy file and the LaunchDaemon plist
  are owned by root and not writable by a standard user.
- In Maximum Lock, the daily account is a standard user and administrator
  credentials are held by a separate account.
- An administrator (or the machine owner with physical access) is trusted to
  recover the machine. FOCUS LOCK does not and will not attempt to resist that
  with hidden persistence or malware-like behaviour.
- Network-based enforcement is host-level. No TLS interception is used. A VPN
  or proxy that is allowed to run can carry traffic around host filtering.
- The application control currently terminates prohibited apps after launch;
  it does not prevent launch.

See THREAT_MODEL.md for the full attack list and MACOS_FEASIBILITY.md for
mechanism limits.

## Enforcement invariants

Changes that touch these need tests and a threat-model update:

1. A strict session cannot be stopped, paused, shortened or switched while
   remaining time > 0.
2. Policy edits, rule edits, schedule edits, log deletion, profile import and
   dependency approval are rejected while a strict session is active.
3. A strict session uses a frozen policy snapshot; editing the profile cannot
   change a running session.
4. A wall-clock change backwards never shortens a session; while booted, no
   wall-clock change changes the remaining time.
5. Corrupt or inconsistent session state fails closed: no new session, no
   policy edits, no claim of "not enforced", and the last policy file is kept.
6. Emergency recovery requires an administrator authorization object and is
   always logged with a reason. The unprivileged app cannot write the database.
7. Missing policy state while a network extension is enabled fails closed.
8. Enforcement health is derived only from recorded checks; missing checks
   report "service unavailable", never "fully enforced".
9. XPC callers must be the FOCUS LOCK app (`com.focuslock.app`) signed by the
   daemon's own Team ID. An unsigned daemon accepts no XPC connections (fail
   closed) unless the development variable `FOCUSLOCK_XPC_ALLOW_ANY=1` is set.

## Supply-chain rules

- No third-party Swift packages at present. SQLite is vendored (public domain
  amalgamation, version recorded in RESEARCH.md and DEVELOPMENT_LOG.md).
- Updates must be transparent, free, and must never silently weaken
  enforcement or add hidden allowed domains. Any change to enforcement
  behaviour or security assumptions must be called out in release notes.
- Release builds must use the project's own Developer ID and notarization;
  integrity of downloaded builds is verified by macOS Gatekeeper and can be
  checked with `codesign`/`spctl`, or with `scripts/verify-release.sh` (written,
  not yet run on a Mac). The update design is in docs/UPDATES.md; there is no
  auto-update.
- Schema migrations must be additive and must never relax a strict session or
  the default-deny rule.

## Known limitations (short list)

- Administrator can disable enforcement in Standard Strict (documented; use
  Maximum Lock to remove admin rights from the daily account).
- Forward clock change while the Mac is off can shorten a session (admin).
- Hostname unavailable for some apps/browsers (IP-only flows are denied).
- No launch prevention without the Endpoint Security entitlement.
- VPN/proxy bypass is not blocked.
- macOS enforcement layer has not been tested on hardware yet (see TASKS.md).
  The XPC caller code-signing check compiles in CI but its behaviour with
  signed and unsigned builds is unverified.

## Audits

- Dependency and licence audit: docs/DEPENDENCY_AUDIT.md.
- Privacy review: docs/PRIVACY_REVIEW.md.
- Reproducible-build notes: docs/REPRODUCIBLE_BUILDS.md.
