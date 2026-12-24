# FOCUS LOCK — Development Log

## 2026-12-24 — Milestone 0 (research) and Milestone 1–6 core foundation

### Environment

- Workspace: Linux VM (Ubuntu 24.04, x86_64, gVisor), 2 cores, 4 GB RAM, no
  macOS host, no Apple Developer account.
- Swift 6.1 release toolchain installed under `/tmp/swift` (Ubuntu 24.04
  tarball from download.swift.org; `libncurses.so.6` was missing on the host
  and resolved by linking the present `libncursesw.so.6` in `/tmp/swift-libs`).
  `/tmp` is not durable: reinstall the toolchain before running `swift test`
  after a checkpoint restore.
- SQLite 3.55.0 amalgamation (public domain) vendored under `Vendor/SQLite`
  so no system SQLite headers are needed.

### Repository inspection

- Branch `freebuff/8a91cdadc5f70e1003803a43`, single initial commit
  `6f57df0`. Contents: `README.md` (stub, 12 bytes), `LICENSE` (GPL-3.0).
  No code, tests or CI existed.

### Research

- Read Apple documentation and DTS posts for NEFilterDataProvider,
  NEDNSProxyProvider, URL filters (macOS 26), system extension deployment
  (TN3134), Developer ID NE entitlements (forum 737894), NE entitlement
  approval (forum 816877), system extension authorization and MDM keys,
  NEFilterManager, NEDNSProxyProvider, Endpoint Security entitlement,
  Screen Time/FamilyControls, configuration profiles.
- Read WWDC25 session 234 on the new URL filter API.
- Compared SelfControl, LuLu, Little Snitch, NextDNS, Pi-hole, AdGuard Home,
  OpenSnitch/Portmaster.
- Wrote RESEARCH.md, MACOS_FEASIBILITY.md, THREAT_MODEL.md, ARCHITECTURE.md,
  TECH_STACK_DECISION.md and ADR/0001–0008. Open questions Q1–Q7 recorded.

### Implementation

- `Package.swift`: tools 5.9; targets `CSQLite`, `FocusLockCore`,
  `FocusLockCLI`, test target; macOS-only targets added inside
  `#if os(macOS)` (`FocusLockXPC`, `FocusLockDaemon`, `FocusLockFilter`,
  `FocusLockDNSProxy`, `FocusLockApp`).
- Core modules: `Models`, `DomainRules`, `Scheduler`, `Clock`,
  `SessionEngine`, `Store`, `Service`, `Curiosity`, `LogModels`,
  `DependencyDiscovery`, `Health`.
- CLI: `focuslock-cli` with status, profile, rule, app, check, session,
  schedule, holiday, override, curiosity, dependency, logs, health,
  study-plan, doctor.
- macOS platform sources written: XPC protocol + shared policy file types,
  filter data provider, DNS proxy provider, root daemon (loop, XPC, health
  checks, app termination, admin authorization), SwiftUI app (dashboard,
  profiles view, sessions, logs, curiosity bar, diagnostics, recovery sheet).
- Config templates: app/filter/DNS proxy Info.plist, entitlements,
  LaunchDaemon plist.

### Checks run

- `swift build` (Linux, Swift 6.1): success.
- `swift test` (Linux, Swift 6.1): **76 tests, 0 failures** in 7 suites
  (DependencyDiscoveryTests 5, DomainRulesTests 12, HealthTests 7,
  SchedulerTests 13, ServiceTests 24, SessionEngineTests 9, StoreTests 6).
  During development 3 failures were found and fixed: emergency recovery did
  not handle corrupt state; two test expectations were wrong.
- CLI smoke test on a temporary database: profile create, add rules, check
  (allow), start 30-minute session, check allowed/blocked, `session stop`
  refused with "A strict session is active…", curiosity capture/list,
  dependency suggestion listed, `status` shows active session + health
  "Enforcement service unavailable" (no checks recorded — correct), `doctor`
  reports integrity ok.

### Not verified / not done

- macOS targets were **not compiled or run**: no macOS toolchain, no
  Developer ID signing, no system extension packaging. Expect compile fixes
  on first macOS build.
- Extension activation (OSSystemExtensionRequest, NEFilterManager /
  NEDNSProxyManager save) is not implemented, so the filter cannot run yet.
- No hardware tests; no performance measurements; no packaging/notarization.
- CI workflow not yet executed on GitHub.
- No commits made yet; changes are in the working tree at time of writing.
