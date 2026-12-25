# FOCUS LOCK — Roadmap

Status legend: Not started · In progress · Implemented (code exists, not
verified) · Tested (automated test ran) · Verified (acceptance criteria
passed on target hardware) · Blocked (needs hardware/credentials).

Current date: 2026-12-24. See TASKS.md for the live task list.

## Milestone 0 — Research and feasibility — **Done (documented)**

Deliverables: RESEARCH.md, MACOS_FEASIBILITY.md, THREAT_MODEL.md,
ARCHITECTURE.md, TECH_STACK_DECISION.md, ADR/0001–0008, ROADMAP.md.

Acceptance criteria:
- [x] macOS mechanisms researched from current Apple sources with dates.
- [x] Entitlements, approval, supervision/MDM and admin requirements listed per mechanism.
- [x] Network-filtering capability matrix (HTTPS, QUIC, DoH/DoT, VPN, proxy, IP, etc.).
- [x] Existing projects assessed (licence, model, limits).
- [x] Hard-lock architecture chosen and recorded (ADR-0003, ADR-0004, ADR-0008).
- [x] Unresolved questions listed (Q1–Q7).
- [x] Stack chosen (TECH_STACK_DECISION.md).

## Milestone 1 — Repository foundation — **Done**

- [x] Package layout (`FocusLockCore`, `FocusLockCLI`, `CSQLite`, platform dirs).
- [x] GPL-3.0 licence kept (existing LICENSE); vendored SQLite noted (public domain).
- [x] README, CONTRIBUTING, AGENTS, PROJECT_BIBLE, ARCHITECTURE, ROADMAP, TASKS, DEVELOPMENT_LOG, SECURITY, THREAT_MODEL, docs.
- [x] ADRs.
- [x] CI workflow (Linux core + CLI smoke; macOS core).
- [x] `.gitignore`, test script.

## Milestone 2 — Functional local application — **In progress**

Core and CLI are tested. The native app compiles in the macOS CI job but has
not been run on a Mac, and it is missing profile/schedule editors.

- [x] Local SQLite database with migrations, WAL, transactions, integrity check. (Tested)
- [x] Profiles, website rules, application rules, domain groups. (Tested)
- [x] Scheduler models and deterministic evaluation. (Tested)
- [x] Dashboard summary (`focuslock-cli status`). (Tested)
- [x] Local logs, filtering, CSV/JSON export. (Tested)
- [x] Curiosity capture, search, review, export. (Tested)
- [x] Profile import/export. (Tested)
- [x] Command-line client end to end. (Tested smoke)
- [ ] SwiftUI app compiled and run on macOS. (Compiles in macOS CI; not yet run on a Mac)
- [ ] Profile/rule/schedule editors in the UI. (Not started)
- [x] First-run setup wizard source (permissions, limitations, health). (Implemented; compiles in macOS CI, not run on a Mac)
- [ ] Global curiosity capture hotkey (outside the app window). (Not started)

Acceptance: a user can create a profile, add allow rules, start a strict
session, see it enforced and logged, and capture ideas on the target Mac.
Not met until macOS verification.

## Milestone 3 — Real website enforcement — **In progress**

- [x] Core rule engine + deny-by-default + wildcards. (Tested)
- [x] Extension policy evaluator (shared file format). (Tested at core level; macOS glue compiles in CI)
- [x] Content filter provider source. (Implemented; compiles in macOS CI, not run on a Mac)
- [x] DNS proxy provider source. (Implemented; compiles in macOS CI, not run on a Mac)
- [x] Dependency discovery logic. (Tested at core level)
- [x] Diagnostics/health model. (Tested at core level)
- [x] Activation flow: OSSystemExtensionRequest for both extensions and
      NEFilterManager/NEDNSProxyManager configuration save. (Implemented; compiles in macOS CI, not run on a Mac)
- [x] Extension heartbeats + daemon heartbeat health checks. (Core helpers tested; providers/daemon compile in CI, not run on a Mac)
- [ ] Extension decision log drain verified on macOS. (Implemented, not tested)
- [ ] macOS hardware tests: per-browser hostname coverage (Safari, Firefox,
      Chrome, Edge, Arc), QUIC, DoH/DoT, redirects, CDN, video, IPv6,
      direct-IP, VPN/proxy, unknown host. (Blocked: no macOS host)
- [ ] Bypass validation: standard-user attempts to disable the filter. (Blocked)

Acceptance: on an M2 Mac, an allowlisted lecture site loads; every other host
is blocked across Safari, Firefox and Chrome; restart keeps the block; the
health panel accurately reports what is enforced.

## Milestone 4 — Hard lock — **In progress**

- [x] Independent session state and frozen policy snapshot. (Tested)
- [x] Guards against stop/pause/shorten/switch/edit/new session during strict mode. (Tested)
- [x] Persistent deadlines, monotonic + checkpoint strategy. (Tested)
- [x] Restart recovery and clock-jump behaviour. (Tested in simulation)
- [x] Corrupt state fail-closed and mirror recovery. (Tested)
- [x] Emergency recovery path with authorization object and logging. (Core tested)
- [x] Root daemon + XPC source, admin authorization source. (Implemented; compiles in macOS CI, not run on a Mac)
- [ ] XPC caller Team-ID restriction. (Not started)
- [ ] Daemon install/uninstall scripts and LaunchDaemon verification. (Not started)
- [ ] Maximum Lock setup wizard. (Not started)
- [ ] Real-hardware threat tests (rows 1–26 of THREAT_MODEL.md that need a Mac). (Blocked)
- [ ] Forward clock change while off: optional anomaly logging. (Not started)

Acceptance: closing/force-quitting the UI, restarting, logging out, changing
the clock backwards, and editing files as the daily user do not release a
strict session on the target Mac; documented admin overrides remain.

## Milestone 5 — Application control — **In progress**

- [x] Application allowlist policy (deny by default). (Tested)
- [x] Network decisions deny flows from prohibited apps. (Tested)
- [x] Daemon monitor + terminate source. (Implemented; compiles in macOS CI, not run on a Mac)
- [ ] Verify NSWorkspace access from the root daemon on macOS; fallback to
      libproc if needed. (Blocked)
- [ ] Optional Endpoint Security launch prevention (only if Apple grants the
      entitlement). (Not started; do not depend on it)

Acceptance: prohibited app is terminated within ~2 s of launch during a
session; allowed apps keep running; health states that launch prevention is
not active.

## Milestone 6 — Study environment — **In progress**

- [x] Study-environment plan (apps/files/URLs filtered by policy; offline
      check for files). (Tested)
- [ ] Launcher in the app (open allowed apps, local files, lecture URLs). (Not started)
- [ ] Curiosity inbox UI. (Partial source; compiles in macOS CI, not run on a Mac)
- [ ] Offline materials workflow documented for users. (Not started)

Acceptance: starting a session opens only approved items; blocked items are
listed and never opened; local materials open with Wi-Fi off.

## Milestone 7 — Hardening — **Not started**

- Security testing on hardware; performance measurement on the MacBook Air M2
  8 GB (idle/active memory, CPU, battery, startup, enforcement latency,
  log-write overhead, DB size, reboot recovery); recovery testing; dependency
  audit; privacy review; installation and update validation; reproducible
  build investigation.

Targets to measure (not yet measured): daemon idle RSS < 40 MB, app idle RSS
< 80 MB, no sustained CPU when idle, filter verdict latency in the low
milliseconds, DB growth bounded by log rotation.

## Milestone 8 — Public release — **Not started**

Free signed and notarized macOS build, source, install/uninstall/troubleshooting
guides, known limitations, release notes, update mechanism with integrity
verification and explicit disclosure when an update changes enforcement.
