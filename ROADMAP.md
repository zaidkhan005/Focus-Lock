# FOCUS LOCK — Roadmap

Status legend: Not started · In progress · Implemented (code exists, not
verified) · Tested (automated test ran) · Verified (acceptance criteria
passed on target hardware) · Blocked (needs hardware/credentials).

Current date: 2026-12-25. See TASKS.md for the live task list.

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

Core and CLI are tested. The native app (with profile/rule/schedule editors,
curiosity inbox, study-environment launcher, break reminders and a global
hotkey) compiles in the macOS CI job but has not been run on a Mac.

- [x] Local SQLite database with migrations, WAL, transactions, integrity check. (Tested)
- [x] Profiles, website rules, application rules, domain groups. (Tested)
- [x] Scheduler models and deterministic evaluation. (Tested)
- [x] Dashboard summary (`focuslock-cli status`). (Tested)
- [x] Local logs, filtering, CSV/JSON export. (Tested)
- [x] Curiosity capture, search, review, export. (Tested)
- [x] Profile import/export. (Tested)
- [x] Command-line client end to end. (Tested smoke)
- [ ] SwiftUI app compiled and run on macOS. (Compiles in macOS CI; not yet run on a Mac)
- [x] Profile/rule/schedule editors in the UI, including holidays and one-off overrides and a dependency suggestions view. (Implemented; compiles in macOS CI since run 51784903542, not run on a Mac)
- [x] First-run setup wizard source (permissions, limitations, health). (Implemented; compiles in macOS CI, not run on a Mac)
- [x] Global curiosity capture hotkey (outside the app window). (Implemented with Carbon hotkey; compiles in macOS CI, active only while the app runs, not run on a Mac)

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
- [x] XPC caller Team-ID restriction. (Implemented with `setConnectionCodeSigningRequirement`; compiles in macOS CI, not run on a Mac)
- [ ] Daemon install/uninstall scripts and LaunchDaemon verification. (Scripts written and syntax-checked; verification blocked on a Mac)
- [ ] Maximum Lock setup wizard. (Source exists: wizard step + daemon account check; not run on a Mac)
- [ ] Real-hardware threat tests (rows 1–26 of THREAT_MODEL.md that need a Mac). (Blocked)
- [x] Forward clock change while off: anomaly logging. (Core: restart gap logged; possible forward-clock flag; tested)

Acceptance: closing/force-quitting the UI, restarting, logging out, changing
the clock backwards, and editing files as the daily user do not release a
strict session on the target Mac; documented admin overrides remain.

## Milestone 5 — Application control — **In progress**

- [x] Application allowlist policy (deny by default). (Tested)
- [x] Network decisions deny flows from prohibited apps. (Tested)
- [x] Daemon monitor + terminate source. (Implemented; compiles in macOS CI, not run on a Mac)
- [ ] Verify NSWorkspace access from the root daemon on macOS; fallback to
      libproc if needed. (Blocked)
- [x] Optional Endpoint Security launch prevention (only if Apple grants the
      entitlement). (Implemented; compiles in macOS CI, not run on a Mac; blocked on the Apple-granted entitlement)

Acceptance: prohibited app is terminated within ~2 s of launch during a
session; allowed apps keep running; health states that launch prevention is
not active.

## Milestone 6 — Study environment — **In progress**

- [x] Study-environment plan (apps/files/URLs filtered by policy; offline
      check for files). (Tested)
- [x] Launcher in the app (open allowed apps, local files, lecture URLs). (Implemented; compiles in macOS CI, not run on a Mac)
- [x] Curiosity inbox UI. (Implemented; compiles in macOS CI, not run on a Mac)
- [x] Offline materials workflow documented for users. (docs/OFFLINE_STUDY.md)

Acceptance: starting a session opens only approved items; blocked items are
listed and never opened; local materials open with Wi-Fi off.

## Milestone 7 — Hardening — **In progress**

- [x] Dependency/licence audit documented (docs/DEPENDENCY_AUDIT.md).
- [x] Privacy review documented (docs/PRIVACY_REVIEW.md; runtime unverified).
- [ ] Reproducible build investigation (docs/REPRODUCIBLE_BUILDS.md notes;
      not verified reproducible).
- [ ] Security testing on hardware; performance measurement on the MacBook Air M2
  8 GB (idle/active memory, CPU, battery, startup, enforcement latency,
  log-write overhead, DB size, reboot recovery); recovery testing; installation
  and update validation. (Blocked on a Mac)

Targets to measure (not yet measured): daemon idle RSS < 40 MB, app idle RSS
< 80 MB, no sustained CPU when idle, filter verdict latency in the low
milliseconds, DB growth bounded by log rotation.

## Milestone 8 — Public release — **In progress (documentation only)**

- [x] Install / uninstall / troubleshooting guides (docs/INSTALL.md,
      docs/UNINSTALL.md, docs/TROUBLESHOOTING.md; written, not yet run on a Mac).
- [x] Release notes and known limitations (docs/RELEASE_NOTES.md; 0.1.0
      unreleased early alpha, source only).
- [x] Manual, offline in-app updater from a verified signed file plus update
      design (docs/UPDATES.md; scripts/verify-release.sh written, not run on a
      Mac). Compiles in macOS CI; not run on a Mac. No online update check.
- [ ] Free signed and notarized macOS build. (Blocked: needs an Apple
      Developer account and a Mac; scripts/package-macos.sh is written and
      syntax-checked only.)
