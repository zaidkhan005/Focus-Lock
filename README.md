# FOCUS LOCK

An offline-first, open-source digital self-control system for macOS.

FOCUS LOCK protects your attention from your own impulse decisions. You choose
before the session which applications and websites are allowed. During a strict
session, FOCUS LOCK enforces that choice until the deadline.

> **Decide what matters before temptation arrives. Once the commitment begins,
> the system protects it until the agreed time is over.**

FOCUS LOCK is free forever under the GNU GPL-3.0-or-later: no subscriptions, no
accounts, no telemetry, no cloud dependency.

## Status (honest, as of 2026-12-25)

This repository is at **early alpha**. The following parts exist and are
tested on Linux with Swift 6.1:

- `FocusLockCore`: policy engine with deny-by-default domain rules and
  wildcards, application allowlist, profiles, scheduler (time zones, DST,
  holidays, overrides, overlaps), strict-session deadline engine with restart
  recovery and clock-tamper handling, dependency discovery, curiosity capture,
  local logs with CSV/JSON export, enforcement health evaluation, extension
  policy evaluation, heartbeats, local log helpers, and a SQLite store with a
  mirrored session state.
- `focuslock-cli`: a local command-line client for the whole core. It runs on
  macOS and Linux.
- 89 automated tests (`swift test`).

Written for macOS. The targets **compile in the macOS CI job** (macOS 15,
GitHub Actions) and the 89 core tests also pass there, but **nothing has been
run on a Mac yet** (this environment is a Linux VM with no macOS SDK and no
Apple Developer signing credentials):

- `Platforms/macOS/Filter`: Network Extension content filter provider.
- `Platforms/macOS/DNSProxy`: Network Extension DNS proxy provider.
- `Platforms/macOS/Daemon`: root enforcement daemon with XPC service,
  schedule loop, application termination, heartbeat-based health checks and
  administrator-authorized emergency recovery.
- `Platforms/macOS/App`: SwiftUI app (dashboard, profile/rule/schedule
  editors, sessions, study-environment launcher, logs, curiosity inbox with
  search/review/delete, a global ⌥⌘I capture hotkey, break reminders,
  diagnostics) with the **extension activation flow** (system extension
  request plus content filter and DNS proxy configuration) and the
  **first-run setup wizard**.

Not built yet: signed/notarized app packaging, and all macOS hardware tests.
The macOS targets compile in CI, but extension activation, the daemon and the
app UI have not been run on hardware. See [TASKS.md](TASKS.md),
[ROADMAP.md](ROADMAP.md) and [docs/RELEASE_NOTES.md](docs/RELEASE_NOTES.md).

## Quick start (core and CLI on any host)

Requirements: Swift 6.1 toolchain. SQLite is vendored (public domain
amalgamation) so nothing else is needed.

```sh
swift build
swift test

DB=/tmp/focuslock-demo.sqlite
CLI=.build/debug/focuslock-cli

PROFILE=$($CLI --db $DB profile create "Chemistry Study" --allow-exceptions | grep -oE '[0-9A-F-]{36}' | head -1)
$CLI --db $DB rule add $PROFILE "lectures.example.com" --note "Lectures"
$CLI --db $DB rule add $PROFILE "*.cdn.example.com"
$CLI --db $DB session start $PROFILE --minutes 45      # the lock starts here
$CLI --db $DB check lectures.example.com               # ALLOW
$CLI --db $DB check news.example.org                   # BLOCK (default deny) and a pending suggestion
$CLI --db $DB session stop                             # refused: locked until the deadline
$CLI --db $DB curiosity add "Look up reaction mechanism visualisations" --tag chemistry
$CLI --db $DB status
```

Run `focuslock-cli` with no arguments for the full command list.

## Documentation

| Document | What it covers |
| --- | --- |
| [PROJECT_BIBLE.md](PROJECT_BIBLE.md) | Product constitution and non-negotiables |
| [RESEARCH.md](RESEARCH.md) | macOS enforcement research, sources, dates, existing projects |
| [MACOS_FEASIBILITY.md](MACOS_FEASIBILITY.md) | Mechanism-by-mechanism feasibility and limits |
| [THREAT_MODEL.md](THREAT_MODEL.md) | Attacks, expected vs actual results, remaining limits |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Components, data flow, storage, deadline strategy |
| [TECH_STACK_DECISION.md](TECH_STACK_DECISION.md) | Stack choice and trade-offs |
| [ADR/](ADR/) | Architecture decision records |
| [ROADMAP.md](ROADMAP.md) | Milestones and measurable acceptance criteria |
| [TASKS.md](TASKS.md) | Current task status |
| [DEVELOPMENT_LOG.md](DEVELOPMENT_LOG.md) | Dated development history |
| [docs/BUILDING_MACOS.md](docs/BUILDING_MACOS.md) | How to build and package on macOS |
| [docs/INSTALL.md](docs/INSTALL.md) | Install flow (not yet run on a Mac) |
| [docs/UNINSTALL.md](docs/UNINSTALL.md) | Uninstall order and cleanup |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Common problems and checks |
| [docs/OFFLINE_STUDY.md](docs/OFFLINE_STUDY.md) | Offline study workflow and study environment |
| [docs/RELEASE_NOTES.md](docs/RELEASE_NOTES.md) | Unreleased 0.1.0 notes and known limitations |
| [docs/UPDATES.md](docs/UPDATES.md) | Update and integrity-verification design |
| [docs/DEPENDENCY_AUDIT.md](docs/DEPENDENCY_AUDIT.md) | Dependency and licence audit |
| [docs/PRIVACY_REVIEW.md](docs/PRIVACY_REVIEW.md) | Privacy review and data inventory |
| [docs/REPRODUCIBLE_BUILDS.md](docs/REPRODUCIBLE_BUILDS.md) | Reproducible-build investigation notes |
| [SECURITY.md](SECURITY.md) | Reporting vulnerabilities and security assumptions |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to contribute |

## Privacy

No telemetry. No analytics. No accounts. No network requests from the core,
the CLI or the daemon. All profiles, rules, logs, captured ideas and session
state stay in a local SQLite database.

## Licence

GNU GPL-3.0-or-later. The vendored SQLite amalgamation is public domain.
See [LICENSE](LICENSE).
