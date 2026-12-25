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

## 2026-12-24 — Extension activation flow, setup wizard, heartbeats (second pass)

### Environment

Same Linux VM and Swift 6.1 toolchain under `/tmp/swift` as above. No macOS
SDK, no Apple Developer account. The macOS Swift sources can only be
syntax-parsed here (`swiftc -parse`); they cannot be type-checked or linked.

### Implemented

- `Platforms/macOS/App/ExtensionActivationController.swift`: activates
  `com.focuslock.app.filter` and `com.focuslock.app.dnsproxy` through
  `OSSystemExtensionRequest` delegates (approval, result, failure, replace),
  enables the content filter (`NEFilterManager` +
  `NEFilterProviderConfiguration`: sockets, browsers, no packets) and the DNS
  proxy (`NEDNSProxyManager` + `NEDNSProxyProviderProtocol`), reads real
  enabled state, deactivation path, opens the Login Items & Extensions pane.
- `Platforms/macOS/App/SetupWizardView.swift`: 5-step first-run wizard
  (welcome, what is enforced / not enforced, permissions with live status and
  install button, Maximum Lock account check, final daemon health report).
  Skippable; reopenable from the sidebar “Setup” section and the FOCUS LOCK
  menu; completion stored in `UserDefaults`.
- `FocusLockApp.swift`: wizard wiring, activation environment object, “Setup”
  sidebar item, moved recovery sheet to Diagnostics, fixed session button
  `disabled` precedence bug.
- `AppModel.requestDaemonRefresh()` triggers daemon health refresh.
- Heartbeats: extensions rewrite `extension-heartbeat-<mechanism>.json`
  every 2 s. The daemon no longer calls `NEFilterManager`/`NEDNSProxyManager`
  (it has no entitlement to read the app's configurations); it checks the
  heartbeat age, the mechanism name and that the heartbeat pid is alive.
- Decision-log rotation: extensions append each record with a fresh
  `O_APPEND` open; the daemon renames the live file before reading. Earlier
  code held a long-lived handle, which would have lost records or left null
  bytes after truncation.
- Moved shared extension logic into `FocusLockCore/ExtensionSupport.swift`
  (`ActivePolicyFile`, `ExtensionPolicyEvaluator`, `ExtensionDecisionRecord`,
  `LocalFileLog`, `HeartbeatWriter`) so it is testable on Linux. Shared
  macOS file keeps XPC protocol, status payload and constants.
- Daemon `main.swift`: creates the shared directory with mode 0755 and sets
the database files to 0600 (extensions must be able to read the policy file
and write heartbeats/decision records).
- CI: the macOS job now runs `swift build` (compiles the platform targets
  with real Apple frameworks) before `swift test`.

### Bugs found and fixed in this pass

- `LocalFileLog.writeAtomic` used `FileManager.replaceItemAt`, which fails
  when the destination file does not exist. That broke the first heartbeat
  write in tests and would have broken the first policy-file write and the
  daemon's policy writer on macOS. Replaced with POSIX `rename`; the daemon's
  policy writer now uses `LocalFileLog.writeAtomic`.
- DNS proxy wrapped IPv6 upstream addresses in brackets for `NWEndpoint.Host`;
  Network.framework expects the literal without brackets. Fixed.
- Two default-action buttons in one wizard step; removed the duplicate.
- Daemon application-monitor had a doubled optional from `try?` on an
  optional-returning call; rewritten with an explicit `do/catch`.
- Argument order in a new test (`Profile` initializer).

### Checks run

- `swift build` and `swift test` (Linux, Swift 6.1): **85 tests, 0 failures**
  (9 suites; 9 new tests in ExtensionSupportTests: policy file mapping,
  evaluator parity with core, temporary exceptions, app allowlist, decision
  record to log mapping, append/rotation, atomic write permissions, heartbeat
  writer, JSON round trip).
- `swiftc -parse` on all 11 macOS Swift files: all pass (syntax only).
- `swift build` does not compile the macOS targets on Linux (manifest adds
  them inside `#if os(macOS)`), so **no type-check or link was done**.

### Not verified / not done

- The macOS targets are still not compiled: the requested “compile the macOS
  targets and fix errors” step is **blocked on this host** (no macOS SDK).
  The first real compile will happen on a Mac or in the macOS CI job.
- No runtime test of extension activation, System Settings approval,
  heartbeat freshness, or the wizard UI.
- Profile/rule/schedule editors, packaging/notarization and hardware tests
  remain open.

## 2026-12-25 — First macOS compile in CI

### Environment

- Linux VM as before; no local macOS SDK. The macOS targets were compiled and
  the core tests were run in GitHub Actions (`core-macos` job) on a
  GitHub-hosted `macos-15-intel` runner (macOS 15 SDK, Xcode 16.4, Swift 6.1).
- The `macos-15` arm64 runner failed to be acquired (“The job was not
  acquired by Runner of type hosted”) on 4 of 5 attempts, so the job now uses
  the Intel label.
- Compiler errors were read from check-run annotations and a temporary paste
  of the build log (the step log needs a login to download).

### Compile errors found and fixed

- `Filter/main.swift`, `DNSProxy/main.swift`: `NSExtensionMain` does not
  exist in Swift. System extensions start with
  `NEProvider.startSystemExtensionMode()` + `dispatchMain()`.
- `FilterDataProvider.swift`: `NEFilterFlow.sourceAppIdentifier` is
  unavailable on macOS. Resolve the source app from `sourceAppAuditToken`
  with `SecCodeCopyGuestWithAttributes` / `SecCodeCopySigningInformation`
  (`SourceAppIdentifier`); `Security` is linked to `FocusLockFilter`.
- `DNSProxyProvider.swift`: `NEAppProxyFlow` has no `closeWrite`; the API is
  `closeWriteWithError(nil)`. Removed a needless `?? []` on `entry.servers`.
- `SetupWizardView.swift`: the “What is enforced” step had 12 direct children
  in one view builder (limit 10). Split into two groups.
- `FocusLockApp.swift`: explicit `Color.` in the Banner `foregroundStyle`
  ternary.
- `DaemonService.swift`: XPC method label `refresh(_:)` did not match the
  protocol requirement `refresh(reply:)`. Rewrote the Authorization Services
  call with `withCString` and `withUnsafeMutablePointer` so the right name,
  prompt and `AuthorizationItem` stay alive for the call (two compiler
  warnings about pointer lifetime).
- `ExtensionActivationController.swift`: `NEDNSProxyManager` has
  `providerProtocol`, not `providerConfiguration`; removed `filterBrowsers`
  (deprecated, not supported on macOS).
- A flaky Linux round-trip test was fixed earlier on this branch (it did not
  pin `createdAt` on a decoded rule).

### Checks run

- GitHub Actions run 51720756539 (commit e568d14), `core-linux` job: Linux
  build, 85 tests, CLI smoke test — passed.
- Same run, `core-macos` job (`macos-15-intel`): `swift build` built CSQLite,
  FocusLockCore, FocusLockCLI, FocusLockXPC, FocusLockFilter,
  FocusLockDNSProxy, FocusLockDaemon and FocusLockApp; `swift test` ran the
  85 core tests on macOS with 0 failures. Passed.
- Earlier runs on this branch found the compile errors listed above.
- CI cleanup: removed the temporary paste.rs upload step and the unused
  ci-logs branch push steps; kept the error annotations and the job summary.
  The macOS job uses `macos-15-intel` because the arm64 runner was not
  acquired.

### Not verified / not done

- No target has been run on a Mac. System extension activation, the filter
  and DNS proxy at runtime, daemon and XPC, the administrator authorization
  dialog, the wizard UI, heartbeat freshness and application termination are
  untested.
- Packaging, codesigning, notarization and hardware threat tests remain
  open (need an Apple Developer account and a Mac).
- Core tests ran on macOS with the debug SwiftPM build; release build and
  M2 Air performance are not measured.
