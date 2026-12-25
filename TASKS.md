# FOCUS LOCK — Task Status

Updated: 2026-12-25. Statuses: Not started · In progress · Implemented ·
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
| CI workflow | Implemented | `.github/workflows/ci.yml`: Linux job (build, tests, CLI smoke) and macOS job (`swift build` for all targets, core tests). Last green run: 2026-12-25, run 51720756539 |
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
| SwiftUI app compiles and runs on macOS | In progress | `swift build` compiles FocusLockApp on the macOS 15 CI runner (2026-12-25). Not run on a Mac yet. |
| Profile / rules / schedule editors in UI | Not started | CLI covers these for now |
| First-run setup wizard | Implemented (compiled on macOS CI) | App/SetupWizardView.swift: welcome, limits, install/enable permissions, Maximum Lock account check, health finish step. Compiles in CI; not run on a Mac |
| Global curiosity hotkey outside app | Not started | In-app shortcut only (untested) |
| Break reminders UI | Not started | Break policy exists in core; never unlocks |

## Milestone 3 — Real website enforcement

| Task | Status | Notes |
| --- | --- | --- |
| Content filter provider (`NEFilterDataProvider`) | Implemented (compiled on macOS CI) | Platforms/macOS/Filter; compiles in the macOS CI job; not run on a Mac |
| DNS proxy provider (`NEDNSProxyProvider`) | Implemented (compiled on macOS CI) | Platforms/macOS/DNSProxy; UDP only; NXDOMAIN for blocked; compiles in the macOS CI job; not run on a Mac |
| Shared policy file + decision log protocol | Tested (core helpers) / Implemented (macOS glue, compiled on macOS CI) | Platforms/macOS/Shared; FocusLockXPC compiles in the macOS CI job |
| Extension activation (`OSSystemExtensionRequest` + `NEFilterManager`/`NEDNSProxyManager` save) | Implemented (compiled on macOS CI) | App/ExtensionActivationController.swift: activate both extensions, wait for approval, enable both configurations, check state, deactivate. Not run on a Mac |
| Extension heartbeats + daemon heartbeat health checks | Tested (core helpers) / Implemented (providers + daemon) | `HeartbeatWriter`, `LocalFileLog` tested (9 ExtensionSupportTests); providers write heartbeats; daemon checks age + live pid |
| Decision-log rotation without losing records | Tested (helpers) / Implemented (daemon) | Append with `O_APPEND` per record; daemon renames the live file before reading |
| First compile of macOS platform targets | Tested (CI build) | Passed 2026-12-25 (run 51720756539, commit e568d14): `swift build` built all targets (FocusLockCore, CSQLite, FocusLockCLI, FocusLockXPC, FocusLockFilter, FocusLockDNSProxy, FocusLockDaemon, FocusLockApp) on the macOS 15 Intel CI runner; `swift test` ran 85 core tests with 0 failures there. Compile errors that were found and fixed are in DEVELOPMENT_LOG.md |
| Entitlements/Info.plist/daemon plist templates | Implemented | Platforms/macOS/Config; Team IDs must be replaced |
| macOS packaging + notarization | Not started | docs/BUILDING_MACOS.md describes the manual flow |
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
| XPC caller code-signature restriction | Not started | |
| Daemon install/uninstall + LaunchDaemon verification | Not started | Blocked on macOS host / signing |
| Maximum Lock account check + wizard | In progress | Account check compiles in the daemon; the wizard has an account step; not run on a Mac |
| Hardware threat tests (THREAT_MODEL rows needing a Mac) | Blocked | |

## Milestone 5 — Application control

| Task | Status | Notes |
| --- | --- | --- |
| Application allowlist policy + network denial for blocked app | Tested | |
| Daemon monitoring + termination | Implemented (compiled on macOS CI) | NSWorkspace; not run on a Mac; fallback to libproc if needed |
| Verify daemon can enumerate/terminate apps in all login states | Blocked | Q3 |
| Endpoint Security launch prevention | Not started | Needs Apple-granted restricted entitlement; not depended on |

## Milestone 6 — Study environment

| Task | Status | Notes |
| --- | --- | --- |
| Plan generation with policy filtering and offline file check | Tested | |
| Launcher in app (NSWorkspace.open) | Not started | |
| Curiosity inbox UI | Implemented (compiled on macOS CI) | Partial: count + capture bar; full list UI pending; not run on a Mac |
| Offline materials guide | Not started | |

## Milestone 7 — Hardening

| Task | Status |
| --- | --- |
| Security tests on macOS hardware | Blocked |
| Performance measurements (M2 Air 8 GB) | Blocked |
| Dependency/licence audit | Not started (no third-party Swift deps; SQLite public domain) |
| Privacy review | Not started (design is local-only) |
| Install/update validation | Not started |
| Reproducible build investigation | Not started |

## Milestone 8 — Public release

| Task | Status |
| --- | --- |
| Signed, notarized free build | Not started |
| Install / uninstall / troubleshooting guides | Not started (manual build doc exists) |
| Release notes and known limitations | Not started |
| Update mechanism with integrity verification | Not started |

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
