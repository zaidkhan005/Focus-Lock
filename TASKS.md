# FOCUS LOCK — Task Status

Updated: 2026-12-26. Statuses: Not started · In progress · Implemented ·
Tested · Verified · Blocked. "Tested" means an automated test ran and passed.
"Compiled on macOS CI" means `swift build` built the target in the GitHub
Actions macOS job; it has not been run on a Mac.
"Verified" means acceptance criteria passed on the target platform (macOS).
Nothing on macOS is Verified yet: no feature has been run on a Mac with the
system extensions enabled.

Environment used for tests: Ubuntu 24.04 (x86_64, Linux VM, gVisor), Swift
6.1 release toolchain, vendored SQLite 3.55.0. The macOS targets are built in
GitHub Actions on a GitHub-hosted macOS 15 Intel runner (`macos-15-intel`).
No local macOS host, no Apple Developer account.

## Milestone 0 — Research and feasibility

| Task | Status | Notes |
| --- | --- | --- |
| Inspect repository | Verified | Initial commit only (README stub + GPL-3.0 LICENSE) |
| Research macOS Network Extension, Endpoint Security, Screen Time, profiles, daemon | Tested? No — **Implemented (documented)** | RESEARCH.md with sources and dates |
| Feasibility matrix (10 questions per mechanism) | Implemented (documented) | MACOS_FEASIBILITY.md; Q1–Q7 open |
| Existing open-source projects assessed | Implemented (documented) | RESEARCH.md §4 |
| Threat model | Implemented (documented) | THREAT_MODEL.md; core rows tested, OS rows pending |
| Architecture + stack decision + ADRs | Implemented (documented) | ARCHITECTURE.md, TECH_STACK_DECISION.md, ADR/0001–0008 |

## Milestone 1 — Repository foundation

| Task | Status | Notes |
| --- | --- | --- |
| SwiftPM package (`FocusLockCore`, `FocusLockCLI`, vendored `CSQLite`) | Tested | Builds clean on Linux with Swift 6.1 |
| Documentation set | Implemented | README, CONTRIBUTING, AGENTS, PROJECT_BIBLE, ROADMAP, TASKS, DEVELOPMENT_LOG, SECURITY, docs |
| CI workflow | Implemented | `.github/workflows/ci.yml`: Linux job (build, tests, CLI smoke) and macOS job (`swift build` for all targets, core tests). Last green run: 2026-12-26, run 51953894729 on commit ca041aa (99 tests on Linux; macOS job green with all targets built and core tests passing) |
| Test runner script | Implemented | `scripts/run-tests.sh` (not executable-bit verified in git) |

## Milestone 2 — Functional local application

| Task | Status | Notes |
| --- | --- | --- |
| Domain rules (exact, wildcard, IP, priority, temporary, default deny) | Tested | 12 tests in DomainRulesTests |
| Application allowlist policy | Tested | In DomainRulesTests + ServiceTests |
| SQLite store (WAL, transactions, dual-copy session, integrity) | Tested | StoreTests, 9 tests |
| Profiles + group resolution into snapshots | Tested | ServiceTests, StoreTests |
| Scheduler (weekly, holidays, overrides, overlaps, DST, zones, missed) | Tested | SchedulerTests, 13 tests |
| Session deadline engine (monotonic, restart, clock jumps, invariants) | Tested | SessionEngineTests, 9 tests |
| Service guards (stop/pause/shorten/switch/edit blocked) | Tested | ServiceTests |
| Logs, filters, CSV/JSON export, deletion guard | Tested | ServiceTests, StoreTests |
| Curiosity capture, filter, review, export | Tested | ServiceTests |
| Dependency discovery logic | Tested | Core tests; real filter integration not tested |
| Enforcement health evaluator + service derivation | Tested | HealthTests (7) + ServiceTests |
| Study environment plan | Tested | ServiceTests |
| Profile export/import | Tested | ServiceTests |
| CLI (`focuslock-cli`) | Tested | Smoke test on Linux (profile, rules, session, check, stop refused, curiosity, status, doctor) |
| SwiftUI app compiles and runs on macOS | In progress | `swift build` compiles FocusLockApp on the macOS 15 CI runner (2026-12-25, run 51781762393). Not run on a Mac yet. |
| Profile / rules / schedule editors in UI | Implemented (compiled on macOS CI) | Compiles in macOS CI (run 51784903542, commit 81c48d5). App/ProfileEditorView.swift: name, strictness, default minutes, temporary exceptions, application allowlist, website rules (exact/wildcard/IP, allow/block, priority), application rules, study environment (applications, local files, lecture URLs), break policy; save/delete go through daemon XPC `saveProfile`/`deleteProfile`, which use `FocusLockService.saveProfile` (locked during a strict session; core test). App/ScheduleEditorView.swift: weekly rules with profile, weekdays, start, duration, time zone, priority, strictness; delete; holidays (name, start, end) and one-off overrides (skip scheduled sessions or run a strict profile session, with strictness and priority). Holidays and overrides go through daemon XPC `fetchHolidays`/`saveHoliday`/`deleteHoliday`/`fetchScheduleOverrides`/`saveScheduleOverride`/`deleteScheduleOverride`, which call `FocusLockService` (locked during a strict session; core tests). Not run on a Mac |
| First-run setup wizard | Implemented (compiled on macOS CI) | App/SetupWizardView.swift: welcome, limits, install/enable permissions, Maximum Lock account check, health finish step. Compiles in CI; not run on a Mac |
| Global curiosity hotkey outside app | Implemented (compiled on macOS CI) | App/GlobalHotkeyController.swift: Carbon `RegisterEventHotKey` for ⌥⌘I (no Accessibility permission) opens a small capture panel; works while the app runs, in front of another app or without a window. Inactive when the app is not running. Not run on a Mac |
| Dependency suggestions UI | Implemented (compiled on macOS CI) | Compiles in macOS CI (run 51784903542, commit 81c48d5). App/DependencySuggestionsView in FocusLockApp.swift + sidebar item Dependencies: list of suggestions with status, profile, confidence, related allowed domain, blocked count, apps and explanation; Approve/Reject for pending items. Data through daemon XPC `fetchDependencySuggestions`/`approveDependency`/`rejectDependency`, which call `FocusLockService` (approval is refused during a strict session; rejecting is allowed at any time; core tests). JSON round trip of the payloads with the daemon date strategy: core test. Not run on a Mac |
| Temporary exception control in app | Implemented (compiled on macOS CI) | Compiles in macOS CI (run 51785740548, commit b1ae758). Dashboard **Temporary exception…** sheet (one exact host, shown only when the frozen profile allows temporary exceptions) and list of granted exceptions with end time. Daemon XPC `grantTemporaryException` calls `FocusLockService.grantTemporaryException` (core tests: refused when the profile does not allow it, exact host only, never outlives the session), rewrites the policy file at once and logs the grant. Status payload carries `allowTemporaryExceptions` and `temporaryExceptions`. Not run on a Mac |
| Blocked-site info sheet in app | Implemented (compiled on macOS CI) | Compiles in macOS CI (run 51951945100, commit 6983820). Dashboard **Why is a site blocked?…** sheet for an active session: calls daemon XPC `blockedPageInfo` → `FocusLockService.blockedPageInfo` and shows domain, message, profile, blocking rule, remaining time and whether temporary exceptions are allowed; offers Capture as curiosity, Grant temporary exception (when allowed) and **Open local block page**. `BlockedPageInfo` is now `Codable` (round trip tested with the daemon date strategy). Read-only lookup. Not run on a Mac |
| Break reminders UI | Implemented (compiled on macOS CI) | `BreakReminder.nextReminder` (core, 2 tests): Dashboard shows the next reminder time for an active session from the frozen break policy; never unlocks |
| Break reminders as local macOS notifications | Implemented (compiled on macOS CI) | `BreakReminder.reminderTimes` (core; tests `testReminderTimesAreOrderedAndBoundedByDeadline`, `testReminderTimesMatchNextReminderAndStopAtDeadline`), `Profile.notificationsEnabled` with default true and old-snapshot decode test. `App/BreakNotificationController.swift` schedules local `UserNotifications` for an active session when `breakNotificationsEnabled` is not false, asks permission the first time, shows banners in the foreground, and cancels on session end/change. Toggle in the profile editor. Not run on a Mac |
| Local block page (loopback server) | Implemented (compiled on macOS CI) | `BlockPageHTML.render` (core; tests for render, escaping, CSP, remaining text). `Daemon/LocalBlockPageServer.swift` binds 127.0.0.1:47800 only; GET `/` and `/blocked?host=…`; 405/404/431 handling; strict CSP, no-store, nosniff, no-referrer; read-only. App button **Open local block page** in the blocked-site sheet; Diagnostics shows the URL. Not run on a Mac |

## Milestone 3 — Real website enforcement

| Task | Status | Notes |
| --- | --- | --- |
| Content filter provider (`NEFilterDataProvider`) | Implemented (compiled on macOS CI) | Platforms/macOS/Filter; compiles in the macOS CI job; not run on a Mac |
| DNS proxy provider (`NEDNSProxyProvider`) | Implemented (compiled on macOS CI) | Platforms/macOS/DNSProxy; UDP only; NXDOMAIN for blocked; compiles in the macOS CI job; not run on a Mac |
| Shared policy file + decision log protocol | Tested (core helpers) / Implemented (macOS glue, compiled on macOS CI) | Platforms/macOS/Shared; FocusLockXPC compiles in the macOS CI job |
| Extension activation (`OSSystemExtensionRequest` + `NEFilterManager`/`NEDNSProxyManager` save) | Implemented (compiled on macOS CI) | App/ExtensionActivationController.swift: activate both extensions, wait for approval, enable both configurations, check state, deactivate. Not run on a Mac |
| Extension heartbeats + daemon heartbeat health checks | Tested (core helpers) / Implemented (providers + daemon) | `HeartbeatWriter`, `LocalFileLog` tested (9 ExtensionSupportTests); providers write heartbeats; daemon checks age + live pid |
| Decision-log rotation without losing records | Tested (helpers) / Implemented (daemon) | Append with `O_APPEND` per record; daemon renames the live file before reading |
| First compile of macOS platform targets | Tested (CI build) | Passed 2026-12-25 (run 51720756539, commit e568d14; latest green run 51786664860, commit 769625f): `swift build` built all targets (FocusLockCore, CSQLite, FocusLockCLI, FocusLockXPC, FocusLockFilter, FocusLockDNSProxy, FocusLockDaemon, FocusLockApp) on the macOS 15 Intel CI runner; `swift test` ran 90 core tests with 0 failures there. Compile errors that were found and fixed are in DEVELOPMENT_LOG.md |
| Entitlements/Info.plist/daemon plist templates | Implemented | Platforms/macOS/Config; Team IDs must be replaced |
| macOS packaging + notarization | In progress | `scripts/package-macos.sh` (build, assemble app + extensions, sign inside out, optional notarize) and `scripts/verify-release.sh` written and syntax-checked with `bash -n`; **not run on a Mac**. Manual steps in docs/BUILDING_MACOS.md |
| macOS hardware tests (per browser, QUIC, DoH/DoT, redirects, CDN, video, IPv6, VPN, proxy, direct IP) | Blocked | No macOS host |
| Bypass validation (disable filter as standard user, etc.) | Blocked | No macOS host |

## Milestone 4 — Hard lock

| Task | Status | Notes |
| --- | --- | --- |
| Independent session state outside UI | Tested | Core-verified; daemon/app separation untested |
| Frozen policy snapshot | Tested | Direct DB edit cannot change active session |
| Stop/pause/shorten/profile-switch rejection | Tested | |
| Persistent deadline + restart recovery + backwards clock protection | Tested | Simulated boots; hardware unverified |
| Forward clock change while off | Tested (documents limitation) | Admin-level limitation, THREAT_MODEL 7b |
| Corrupt state fail-closed + mirror recovery + logged recovery | Tested | |
| Emergency recovery (authorization object, logged) | Tested (core) | macOS Authorization Services call not tested |
| Root daemon + XPC service | Implemented (compiled on macOS CI) | FocusLockDaemon and FocusLockXPC compile in the macOS CI job; not run on a Mac |
| XPC caller code-signature restriction | Implemented (compiled on macOS CI) | Daemon/main.swift sets `NSXPCListener.setConnectionCodeSigningRequirement`: caller must be identifier `com.focuslock.app` signed by the daemon's own Team ID (read from the daemon's signature). When the daemon has no Team ID, XPC connections are refused (enforcement loop keeps running); `FOCUSLOCK_XPC_ALLOW_ANY=1` skips the check for development only. Not run on a Mac |
| Daemon install/uninstall + LaunchDaemon verification | In progress | `scripts/install-daemon.sh` and `scripts/uninstall-daemon.sh` written and syntax-checked with `bash -n`: root check, directory modes 0755, daemon 0755 root:wheel, plist 0644, signature Team ID check with a warning, `launchctl bootout/bootstrap`, optional `--purge`; uninstall prints the `systemextensionsctl` removal commands. **LaunchDaemon verification is blocked** on a macOS host |
| Maximum Lock account check + wizard | In progress | Account check compiles in the daemon; the wizard has an account step; not run on a Mac |
| Forward clock change while off: anomaly logging | Tested (core) | `refreshSession` logs the offline wall-clock gap; flags restarts whose gap consumed the remaining time as a possible forward clock change, and flags backwards wall-clock changes across a restart. Tests: `testRestartGapThatConsumesSessionIsLoggedAsPossibleClockAnomaly` |
| Hardware threat tests (THREAT_MODEL rows needing a Mac) | Blocked | |

## Milestone 5 — Application control

| Task | Status | Notes |
| --- | --- | --- |
| Application allowlist policy + network denial for blocked app | Tested | |
| Daemon monitoring + termination | Implemented (compiled on macOS CI) | NSWorkspace; never targets macOS shell/login processes (`ApplicationControlPolicy`, core test `testShellAndFocusLockProcessesAreNeverTargeted`) or FOCUS LOCK itself; not run on a Mac; fallback to libproc if needed |
| Verify daemon can enumerate/terminate apps in all login states | Blocked | Q3 |
| Endpoint Security launch prevention | Implemented (compiled on macOS CI) | `Daemon/EndpointSecurityGuard.swift`: `es_new_client` + `es_subscribe(AUTH_EXEC)`; denies user-facing app bundles (inside `/Applications/`) with a bundle id when the frozen policy enforces the app allowlist, via `daemon.launchDecision` → `FocusLockService.decideApplication` (logged, fail closed on errors); allows everything else; clears the ES cache on session/allowlist change; deletes the client on stop. `ApplicationBundle` helpers tested in core (`testBundlePathAndIdentifierFromExecutablePath`, `testOnlyApplicationsFolderBundlesAreLaunchPreventionTargets`). Daemon bundle `Platforms/macOS/Config/Daemon-Info.plist` + `Daemon.entitlements`; `package-macos.sh` `ES_ENABLED=1 DAEMON_PROFILE=…`; `install-daemon.sh` accepts the bundle. Health shows Application control `ok` only when the client really started, else `degraded`. Linked with `.linkedLibrary("EndpointSecurity")` (C library, fixed from framework link error in run 51951677060). **Blocked on Apple-granted restricted entitlement**; not run on a Mac |

## Milestone 6 — Study environment

| Task | Status | Notes |
| --- | --- | --- |
| Plan generation with policy filtering and offline file check | Tested | |
| Launcher in app (NSWorkspace.open) | Implemented (compiled on macOS CI) | Daemon XPC `fetchStudyPlan` returns the policy-filtered plan (JSON `StudyEnvironmentPlan`); app AppModel opens only allowed applications (by bundle id), existing local files and allowed lecture URLs, and reports skipped items in the banner. Not run on a Mac |
| Curiosity inbox UI | Implemented (compiled on macOS CI) | Full list with search, mark reviewed, delete, priority/profile/tag caption; data through daemon XPC `fetchCuriosity`/`setCuriosityReviewed`/`deleteCuriosity`. Export CSV/JSON of the whole inbox from the view through daemon XPC `exportCuriosity` and a save panel (core exporters tested; compiles in macOS CI, run 51786664860, commit 769625f). Study environment is edited in the profile editor. Not run on a Mac |
| Log export in app | Implemented (compiled on macOS CI) | Compiles in macOS CI (run 51786664860, commit 769625f). Logs view has Export CSV / Export JSON buttons for the full local log through daemon XPC `exportLogs` (`FocusLockService.exportLogs`, core tested) and a save panel. The list still shows the newest 100 entries. Nothing is uploaded. Not run on a Mac |
| Offline materials guide | Implemented (documented) | docs/OFFLINE_STUDY.md (workflow, study environment setup, limits) |

## Milestone 7 — Hardening

| Task | Status |
| --- | --- |
| Code review for crash, deadlock and system-break risks (2026-12-26, commit ca041aa) | Implemented (reviewed + core tests + CI) | Fixed: shell processes in termination/ES denial (protected list), ES cache-clear deadlock, bounded ES decision wait, installUpdate off the daemon queue, shared JSONEncoder in extensions/heartbeats, DNS flow close on error and upstream concurrency cap, block page connection cap, POSIX daemon log write, stronger updater checks (`kSecCSCheckNestedCode`, both extension ids), notification idle path, app status polling, hotkey deinit. Details in DEVELOPMENT_LOG.md. Not run on a Mac |
| Security tests on macOS hardware | Blocked |
| Performance measurements (M2 Air 8 GB) | Blocked |
| Dependency/licence audit | Implemented (documented) | docs/DEPENDENCY_AUDIT.md: no third-party Swift packages; vendored SQLite 3.55.0 public domain; Apple frameworks; GPL-3.0-or-later compatibility; manual checks only (no scanner in CI) |
| Privacy review | Implemented (documented, runtime unverified) | docs/PRIVACY_REVIEW.md: data inventory, file owners/modes, no telemetry, DNS proxy forwarding explained; macOS runtime observation still open |
| Install/update validation | Blocked | Install, uninstall and packaging scripts are written and syntax-checked; not run on a Mac |
| Reproducible build investigation | In progress (documented) | docs/REPRODUCIBLE_BUILDS.md: pinned vs unpinned inputs, known Mach-O limits, test plan for a Mac. **Not verified reproducible** |

## Milestone 8 — Public release

| Task | Status |
| --- | --- |
| Signed, notarized free build | Blocked (no Apple Developer account / Mac) |
| Install / uninstall / troubleshooting guides | Implemented (documented, not run on a Mac) | docs/INSTALL.md, docs/UNINSTALL.md, docs/TROUBLESHOOTING.md, docs/BUILDING_MACOS.md, docs/MAC_VERIFICATION.md (run-book for Mac build, tests, threat tests and performance measurement); install/uninstall/package scripts written |
| Release notes and known limitations | Implemented (documented) | docs/RELEASE_NOTES.md: 0.1.0 unreleased early alpha, source only, known limitations |
| Update mechanism with integrity verification | Implemented (compiled on macOS CI) | Manual, offline in-app updater: **FOCUS LOCK → Install Update from File…** (`App/UpdateController.swift`, `Shared/UpdateVerifier.swift`, `Daemon/UpdateInstaller.swift`, core `AppVersion` with test). Verifies identifier, strict signature, Team ID of the running app, embedded extensions signed by the same Team ID, strictly newer version; daemon verifies again and refuses during a strict session or damaged state; swaps bundle with backup/rollback. No network access. Not run on a Mac; docs/UPDATES.md updated |

## Known blockers

1. **No macOS host and no Apple Developer account in this environment.**
   The macOS targets compile in the macOS CI job (2026-12-25) and the core
   tests pass there, but nothing has been run on a Mac: no system extension
   activation, no daemon, no wizard UI. All hardware tests are blocked on
   this. Signing, packaging and notarization need an Apple Developer account.
2. **Prompts and entitlements must be verified on a Mac**: system extension
   approval, filter/DNS configuration save, per-browser hostname coverage,
   heartbeat freshness from the daemon.
3. Open research questions Q1–Q7 in RESEARCH.md.
