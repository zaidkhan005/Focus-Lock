# FOCUS LOCK — Task Status

Updated: 2026-12-24. Statuses: Not started · In progress · Implemented ·
Tested · Verified · Blocked. "Tested" means an automated test ran and passed.
"Verified" means acceptance criteria passed on the target platform (macOS).
Nothing on macOS is Verified yet.

Environment used for tests: Ubuntu 24.04 (x86_64, Linux VM, gVisor), Swift
6.1 release toolchain, vendored SQLite 3.55.0. No macOS host, no Apple
Developer account.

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
| CI workflow | Implemented | `.github/workflows/ci.yml` (not yet run on GitHub) |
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
| SwiftUI app compiles and runs on macOS | Blocked | Source written and syntax-parsed only; needs macOS host + Xcode |
| Profile / rules / schedule editors in UI | Not started | CLI covers these for now |
| First-run setup wizard | Implemented (not compiled) | App/SetupWizardView.swift: welcome, limits, install/enable permissions, Maximum Lock account check, health finish step |
| Global curiosity hotkey outside app | Not started | In-app shortcut only (untested) |
| Break reminders UI | Not started | Break policy exists in core; never unlocks |

## Milestone 3 — Real website enforcement

| Task | Status | Notes |
| --- | --- | --- |
| Content filter provider (`NEFilterDataProvider`) | Implemented (not compiled) | Platforms/macOS/Filter; compiles only on macOS |
| DNS proxy provider (`NEDNSProxyProvider`) | Implemented (not compiled) | Platforms/macOS/DNSProxy; UDP only; NXDOMAIN for blocked |
| Shared policy file + decision log protocol | Implemented (not compiled) | Platforms/macOS/Shared |
| Extension activation (`OSSystemExtensionRequest` + `NEFilterManager`/`NEDNSProxyManager` save) | Implemented (not compiled) | App/ExtensionActivationController.swift: activate both extensions, wait for approval, enable both configurations, check state, deactivate |
| Extension heartbeats + daemon heartbeat health checks | Tested (core helpers) / Implemented (providers + daemon) | `HeartbeatWriter`, `LocalFileLog` tested (9 ExtensionSupportTests); providers write heartbeats; daemon checks age + live pid |
| Decision-log rotation without losing records | Tested (helpers) / Implemented (daemon) | Append with `O_APPEND` per record; daemon renames the live file before reading |
| First compile of macOS platform targets | Blocked | No macOS host here; syntax-parsed with `swiftc -parse`; CI macOS job now runs `swift build` to surface real compile errors |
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
| Root daemon + XPC service | Implemented (not compiled) | |
| XPC caller code-signature restriction | Not started | |
| Daemon install/uninstall + LaunchDaemon verification | Not started | Blocked on macOS host / signing |
| Maximum Lock account check + wizard | In progress | Check written in daemon (uncompiled); wizard not started |
| Hardware threat tests (THREAT_MODEL rows needing a Mac) | Blocked | |

## Milestone 5 — Application control

| Task | Status | Notes |
| --- | --- | --- |
| Application allowlist policy + network denial for blocked app | Tested | |
| Daemon monitoring + termination | Implemented (not compiled) | NSWorkspace; fallback to libproc if needed |
| Verify daemon can enumerate/terminate apps in all login states | Blocked | Q3 |
| Endpoint Security launch prevention | Not started | Needs Apple-granted restricted entitlement; not depended on |

## Milestone 6 — Study environment

| Task | Status | Notes |
| --- | --- | --- |
| Plan generation with policy filtering and offline file check | Tested | |
| Launcher in app (NSWorkspace.open) | Not started | |
| Curiosity inbox UI | Implemented (not compiled) | Partial: count + capture bar; full list UI pending |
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
   The macOS platform targets have never been compiled or run, and all
   hardware tests are blocked on this. Every macOS source file passes a
   Swift syntax parse; type errors may remain until the first real build
   (CI macOS job runs `swift build`).
2. **Prompts and entitlements must be verified on a Mac**: system extension
   approval, filter/DNS configuration save, per-browser hostname coverage,
   heartbeat freshness from the daemon.
3. Open research questions Q1–Q7 in RESEARCH.md.
