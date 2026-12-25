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

## 2026-12-25 — Remaining unblocked work: editors, hotkey, XPC restriction, scripts, guides

### Environment

- The Linux VM `/tmp` was wiped between runs; Swift 6.1 was reinstalled under
  `/tmp/swift` from the official Ubuntu 24.04 release tarball, with
  `/tmp/swift-libs/libncurses.so.6` symlinked to `libncursesw.so.6`.
- No macOS host and no Apple Developer account. macOS compile feedback again
  came from the GitHub Actions `core-macos` job.

### Implemented (core, tested on Linux and macOS CI)

- `FocusLockService.saveProfile(_:)`: create-or-update a complete `Profile`
  (rules, break policy, study environment); rejected during a strict session.
  Test: `testSaveProfileCreatesUpdatesAndIsLockedDuringSession`.
- Restart clock-anomaly logging in `refreshSession`: the restart entry records
  the offline wall-clock gap; a backwards wall-clock change across a restart
  is flagged; a gap that consumes the remaining time is logged as a result
  `.failure` with a possible forward-clock-change uncertainty (it is a flag
  for review, not proof of tampering). Test:
  `testRestartGapThatConsumesSessionIsLoggedAsPossibleClockAnomaly`.
- `BreakReminder.nextReminder(startedAt:deadline:policy:now:)`: pure
  next-reminder arithmetic; 2 tests in `SessionEngineTests`.
- `StudyEnvironmentPlan` is now `Codable` (returned over XPC).

### Implemented (macOS layer, compiles in CI, not run on a Mac)

- XPC protocol and daemon: `saveProfile`, `deleteProfile`, `fetchSchedule`,
  `saveScheduleRule`, `deleteScheduleRule`, `fetchCuriosity`,
  `setCuriosityReviewed`, `deleteCuriosity`, `fetchStudyPlan`. Editing goes
  through `FocusLockService` guards; no stop/pause/shorten/switch method was
  added. Status payload carries `sessionStartedAt` and `breakPolicy`.
- XPC caller restriction: `Daemon/main.swift` reads the daemon's own Team ID
  from its code signature (`SecCodeCopySelf` -> `SecCodeCopyStaticCode` ->
  `SecCodeCopySigningInformation`) and sets
  `NSXPCListener.setConnectionCodeSigningRequirement` to
  `anchor apple generic and identifier "com.focuslock.app" and certificate
  leaf[subject.OU] = "<Team ID>"`. Without a Team ID the listener refuses
  connections (fail closed; enforcement loop keeps running) unless
  `FOCUSLOCK_XPC_ALLOW_ANY=1` is set for development. The install script
  never adds that variable.
- App: `ProfileEditorView.swift` (name, strictness, default minutes,
  temporary exceptions, application allowlist, website rules with
  exact/wildcard/IP, allow/block, priority; application rules; study
  environment: applications, local files, lecture URLs; break policy),
  `ScheduleEditorView.swift` (weekly rule form, saved rules with delete),
  rewritten `ProfilesView` and `CuriosityView` (search, mark reviewed,
  delete), `SessionsView` study launcher, `BreakReminderBox` on the Dashboard
  (`TimelineView`), `GlobalHotkeyController.swift` (Carbon
  `RegisterEventHotKey` ⌥⌘I with an AppKit capture panel; no Accessibility
  permission; active while the app runs). `Package.swift` links Carbon for
  the app.
- Scripts (syntax-checked with `bash -n`, not run on a Mac):
  `scripts/install-daemon.sh`, `scripts/uninstall-daemon.sh`,
  `scripts/package-macos.sh`, `scripts/verify-release.sh` (all executable).
- Docs: `docs/INSTALL.md`, `docs/UNINSTALL.md`, `docs/TROUBLESHOOTING.md`,
  `docs/OFFLINE_STUDY.md`, `docs/RELEASE_NOTES.md`, `docs/UPDATES.md`,
  `docs/DEPENDENCY_AUDIT.md`, `docs/PRIVACY_REVIEW.md`,
  `docs/REPRODUCIBLE_BUILDS.md`.

### Compile errors found and fixed (macOS CI)

- Run 51781231242: `Daemon/main.swift:30`: `SecCodeCopySigningInformation`
  takes a `SecStaticCode`, not a `SecCode`. Resolve with
  `SecCodeCopyStaticCode` first (same as `SourceAppIdentifier` in the filter).
- Run 51781437822: `GlobalHotkeyController.swift:35`: Carbon
  `eventNotHandledErr` is imported as `Int`; the handler closure returns
  `OSStatus`. Cast to `OSStatus(eventNotHandledErr)` / `OSStatus(noErr)`.

### Checks run

- Linux (Swift 6.1): `swift build`; `swift test` — **89 tests, 0 failures**
  (ServiceTests 26, SessionEngineTests 11, plus the earlier suites). One test
  written in this pass failed first (the anomaly check used the clamped
  remaining time instead of the pre-restart checkpoint value) and was fixed.
- `swiftc -parse` on all macOS Swift files: parse only.
- `bash -n` on all scripts: pass.
- GitHub Actions run 51781762393 (commit eaf7505): `core-linux` passed (build,
  89 tests, CLI smoke); `core-macos` (`macos-15-intel`) passed: `swift build`
  built CSQLite, FocusLockCore, FocusLockCLI, FocusLockXPC, FocusLockFilter,
  FocusLockDNSProxy, FocusLockDaemon and FocusLockApp; `swift test` ran 89
  tests on macOS with 0 failures.
- GitHub Actions run 51782673923 (commit 3a6523b, includes the study
  environment editor and wizard text): `core-linux` and `core-macos` both
  passed; all macOS targets built and the 89 core tests passed on macOS.
  `swiftc -parse` on the edited `ProfileEditorView.swift`: pass.

### Not verified / not done

- Nothing new was run on a Mac: editors, hotkey panel, XPC caller check with
  signed and unsigned builds, study launcher, break reminder box, scripts.
- Still blocked: signing/notarization (Apple Developer account), all hardware
  threat tests, performance measurements, Endpoint Security launch prevention
  (Apple-granted entitlement).
- Not implemented: in-app holiday/override editing (CLI/core only), system
  notifications for break reminders, an update mechanism (design only), CI on
  arm64 macOS runners (Intel runner used).

## 2026-12-25 — In-app holidays, one-off overrides and dependency suggestions

### What changed

- XPC protocol (`Platforms/macOS/Shared/FocusLockXPC.swift`): added
  `fetchHolidays`, `saveHoliday`, `deleteHoliday`, `fetchScheduleOverrides`,
  `saveScheduleOverride`, `deleteScheduleOverride`, `fetchDependencySuggestions`,
  `approveDependency`, `rejectDependency`.
- Daemon (`Platforms/macOS/Daemon/DaemonService.swift`): implemented the new
  methods on its queue. Edits call `FocusLockService` (`saveHoliday`,
  `deleteHoliday`, `saveScheduleOverride`, `deleteScheduleOverride`,
  `approveDependency`, `rejectDependency`), so the strict-session guards live
  in the core. Approving a dependency adds an exact allow rule to the profile
  and is refused during a strict session; rejecting never weakens enforcement.
  Unknown status filters return an error instead of a silent empty list.
- App model (`Platforms/macOS/App/AppModel.swift`): published `holidays`,
  `scheduleOverrides`, `dependencySuggestions`; fetch on refresh; save/delete
  with success or error messages.
- App UI:
  - `ScheduleEditorView.swift`: holiday editor (name, start, end) and one-off
    override editor (kind skip or profile, profile picker, strictness,
    priority, start, end), with saved lists and delete. End must be after
    start. Locked during a strict session or when the daemon is unreachable.
  - `FocusLockApp.swift`: new sidebar item **Dependencies** and
    `DependencySuggestionsView` (status, profile, confidence, related allowed
    domain, blocked count, apps, explanation; Approve disabled during a
    strict session and when the daemon is unreachable; Reject always enabled
    while reachable).
  - `SetupWizardView.swift`: next steps mention holidays/overrides in Schedule
    and the Dependencies view for approvals.
- Core tests (`Tests/FocusLockCoreTests/ServiceTests.swift`):
  - `testStrictSessionRejectsAllPolicyAndControlChanges` now also asserts that
    `deleteHoliday` and `deleteScheduleOverride` are refused during a strict
    session (saved holidays/overrides are created before the session).
  - New `testEditorPayloadsRoundTripWithDaemonDateStrategy`: `Holiday`,
    `ScheduleOverride` (profile and skip kinds) and `DependencySuggestion`
    survive a JSON encode/decode round trip with `.secondsSince1970` (the
    daemon's strategy). This guards the new XPC payloads at core level.
- Docs: ARCHITECTURE.md §15/§16, Platforms/macOS/README.md,
  docs/RELEASE_NOTES.md, docs/TROUBLESHOOTING.md, TASKS.md, ROADMAP.md.

### Checks run

- Linux (Swift 6.1): `swift build` — pass; `swift test` — **90 tests,
  0 failures** (one new test added).
- `swiftc -parse` on the edited macOS files (`FocusLockXPC.swift`,
  `DaemonService.swift`, `AppModel.swift`, `ScheduleEditorView.swift`,
  `FocusLockApp.swift`): pass (parse only; not a type check).
- macOS CI result for this change: recorded in the next entry.

### Not verified / not done

- Nothing new was run on a Mac. The macOS targets still compile only in the
  GitHub Actions macOS job until this change passes there.
- Remaining product gaps (unchanged): system notifications for break
  reminders (in-window reminders only, by design), in-app updater (manual
  update design only), Endpoint Security launch prevention (needs the
  Apple-granted entitlement), signed/notarized build and all hardware tests
  (no Mac, no Apple Developer account).

### macOS CI result for the holiday/override and dependency suggestion change

- GitHub Actions run 51784903542 (commit 81c48d5): both jobs completed
  successfully. `core-linux` passed (build, 90 tests, CLI smoke);
  `core-macos` (job 160092697521, `macos-15-intel`) passed: `swift build`
  built all targets (FocusLockCore, CSQLite, FocusLockCLI, FocusLockXPC,
  FocusLockFilter, FocusLockDNSProxy, FocusLockDaemon, FocusLockApp) and
  `swift test` ran 90 tests with 0 failures. No compile errors or new
  warnings in the annotations.
- This confirms the new XPC protocol methods, the daemon implementations and
  the SwiftUI holiday/override and dependency views **compile**. They have
  still not been run on a Mac.

## 2026-12-25 — Temporary exception control in the app

### What changed

- Gap found: the core implements `grantTemporaryException` and
  `blockedPageInfo`, and the profile editor has an "Allow temporary
  exceptions during a strict session" toggle, but no app path could grant
  one (the CLI has no command either). The feature was unreachable.
- XPC protocol (`Platforms/macOS/Shared/FocusLockXPC.swift`): added
  `grantTemporaryException(host:reply:)`; `DaemonStatusPayload` now carries
  `allowTemporaryExceptions` (frozen snapshot) and `temporaryExceptions`
  (granted exact hosts with start and end time).
- Daemon (`Platforms/macOS/Daemon/DaemonService.swift`): `grantTemporaryException`
  calls `FocusLockService.grantTemporaryException` (refused unless the frozen
  profile allows exceptions; exact host only; expiry capped at the session
  deadline; logged), rewrites the policy file immediately so the extensions
  see the exception, and replies with the JSON-encoded `TemporaryException`.
  `buildStatusPayload` fills the two new fields.
- App model (`Platforms/macOS/App/AppModel.swift`): `grantTemporaryException(host:)`
  posts the result (host, end time) or the daemon's error as the banner
  message and refreshes.
- App UI (`Platforms/macOS/App/FocusLockApp.swift`): Dashboard shows a
  **Temporary exception…** button only while a session is active and the
  frozen profile allows exceptions; the sheet asks for one exact host and
  states that the deadline does not change. Granted exceptions are listed
  with their end time. No stop, pause, shorten or deadline control was added.
- Core test: `testEditorPayloadsRoundTripWithDaemonDateStrategy` now also
  round-trips `TemporaryException`.
- Docs: ARCHITECTURE.md §15/§16, TASKS.md.

### Checks run

- Linux (Swift 6.1): `swift test` — pass (90 tests, 0 failures).
- `swiftc -parse` on the edited macOS files (FocusLockXPC, DaemonService,
  AppModel, ScheduleEditorView, FocusLockApp, SetupWizardView): pass (parse
  only; not a type check).
- macOS CI result for this change: recorded in the next entry.

### Not verified / not done

- Nothing new was run on a Mac.
- Note: temporary exceptions are honoured by the core evaluator and the
  policy file, but whether the content filter/DNS proxy see the rewritten
  policy before a browser retry is a runtime behaviour that needs a Mac.
- The detailed blocked page (`blockedPageInfo`) and a local 127.0.0.1 block
  page are still not shown in the app or served by an extension (M3 item).

### macOS CI result for the temporary exception control

- GitHub Actions run 51785740548 (commit b1ae758): both jobs completed
  successfully. `core-linux` passed; `core-macos` (job 160095327507,
  `macos-15-intel`) passed: all targets built and 90 tests passed on macOS.
  The new XPC method, status payload fields and Dashboard sheet **compile**;
  they have not been run on a Mac.

## 2026-12-25 — CSV/JSON export from the app (logs and curiosity inbox)

### What changed

- Gap found: log and curiosity export existed only in the CLI, which needs
  `sudo` for the installed root-owned database. The app had no export path.
- XPC protocol (`Platforms/macOS/Shared/FocusLockXPC.swift`): added read-only
  `exportLogs(format:reply:)` and `exportCuriosity(format:reply:)` ("csv" or
  "json").
- Daemon (`Platforms/macOS/Daemon/DaemonService.swift`): `exportLogs` calls
  `FocusLockService.exportLogs(format:)`; `exportCuriosity` uses
  `CuriosityExporter.csv`/`.json`. Unknown formats return an error.
- App model (`Platforms/macOS/App/AppModel.swift`): `exportLogs(format:)` and
  `exportCuriosity(format:)` fetch the export from the daemon, then open an
  `NSSavePanel`, write the file atomically and report the path (or the error
  or cancellation) in the banner.
- App UI (`Platforms/macOS/App/FocusLockApp.swift`): Logs view has Export CSV
  and Export JSON buttons for the full log; Curiosity Inbox has the same for
  the whole inbox. Buttons are disabled when the daemon is unreachable.
- Docs: ARCHITECTURE.md §15/§16, TASKS.md, docs/TROUBLESHOOTING.md.

### Checks run

- Linux (Swift 6.1): core tests unchanged (core exporters already tested in
  `testLogExportAndDeletionGuards` and
  `testCuriosityCaptureSearchReviewAndExport`).
- `swiftc -parse` on FocusLockXPC, DaemonService, AppModel, FocusLockApp:
  pass (parse only; not a type check).
- macOS CI result for this change: recorded in the next entry.

### Not verified / not done

- Nothing new was run on a Mac. The save panel path is untested at runtime.
- Still open: detailed blocked page (`blockedPageInfo`) is not shown anywhere
  in the app; no local 127.0.0.1 block page exists (M3 item). System
  notifications for break reminders are not implemented (in-window reminders
  only, by design). No in-app updater (manual update design only). Endpoint
  Security launch prevention and all packaging/signing/hardware tests remain
  blocked on a Mac and an Apple Developer account.

### macOS CI result for CSV/JSON export from the app

- GitHub Actions run 51786359469 (commit 9843eac): both jobs completed
  successfully. `core-macos` (job 160097290172, `macos-15-intel`) passed:
  all targets built and 90 tests passed on macOS; `core-linux` (job
  160097290576) passed. The export XPC methods and the save-panel flow
  **compile**; they have not been run on a Mac.

## 2026-12-25 — "Why is a site blocked?" sheet in the app

### What changed

- Gap found: `FocusLockService.blockedPageInfo(forHost:)` existed and was
  tested, and MACOS_FEASIBILITY.md said it was "shown in the app", but no
  app view used it and the key `blockedPageInfo` is not exposed over XPC.
- Core (`Sources/FocusLockCore/Service.swift`): `BlockedPageInfo` is now
  `Codable` (no behaviour change).
- XPC protocol (`Platforms/macOS/Shared/FocusLockXPC.swift`): added read-only
  `blockedPageInfo(host:reply:)`. It replies with JSON-encoded
  `BlockedPageInfo` when the host is blocked in the active session, or with
  nil data and no error when the host is allowed or no session is active.
- Daemon (`Platforms/macOS/Daemon/DaemonService.swift`): refreshes the
  session, calls `FocusLockService.blockedPageInfo(forHost:)` and replies.
- App model (`Platforms/macOS/App/AppModel.swift`): `checkBlockedPage(host:completion:)`.
- App UI (`Platforms/macOS/App/FocusLockApp.swift`): Dashboard shows a
  **Why is a site blocked?…** button while a strict session is active. The
  sheet asks for one host, shows the domain, message, profile, blocking rule,
  remaining time and exception availability, and offers **Capture as
  curiosity** and (only when allowed) **Grant temporary exception**. No
  control here changes the session or the policy directly; the daemon
  decides every action.
- Core test: `testEditorPayloadsRoundTripWithDaemonDateStrategy` now also
  round-trips `BlockedPageInfo` (90 tests total, unchanged count).
- Docs: ARCHITECTURE.md §15/§16, MACOS_FEASIBILITY.md §5, TASKS.md.

### Checks run

- Linux (Swift 6.1): `swift test` — 90 tests, 0 failures.
- `swiftc -parse` on FocusLockXPC, DaemonService, AppModel, FocusLockApp:
  pass (parse only; not a type check).
- macOS CI result for this change: recorded in the next entry.

### Not verified / not done

- Nothing new was run on a Mac.
- Still open: a local block page (127.0.0.1) served for the system block page
  (M3 item); system notifications for break reminders (in-window only, by
  design); in-app updater (manual update design only); Endpoint Security
  launch prevention; signed/notarized build; all hardware tests (no Mac, no
  Apple Developer account).

### macOS CI result for the blocked-site information sheet

- GitHub Actions run 51786664860 (commit 769625f): both jobs completed
  successfully. `core-linux` (job 160098264490) passed; `core-macos` (job 160098264337, `macos-15-intel`) passed: all targets
  built and 90 tests passed on macOS. No compile errors or new warnings in
  the annotations. The `blockedPageInfo` XPC method and the
  **Why is a site blocked?…** sheet **compile**; they have not been run on
  a Mac. The macOS runner was queued for several minutes before it started;
  the job itself then passed.

## Summary of this session (2026-12-25)

Commits on `freebuff/8a91cdadc5f70e1003803a43` (all pushed, none on `main`):

- `81c48d5` in-app holiday editor, one-off override editor and Dependencies
  view (dependency suggestions); green CI run 51784903542.
- `c90d3fb` status-doc record for run 51784903542.
- `b1ae758` in-app temporary exception control on the Dashboard; green CI
  run 51785740548.
- `9843eac` CSV/JSON export of logs and the curiosity inbox from the app;
  green CI run 51786359469.
- `769625f` "Why is a site blocked?" sheet wired to
  `FocusLockService.blockedPageInfo`; green CI run 51786664860.

Checks: Linux `swift build` and `swift test` — 90 tests, 0 failures;
`swiftc -parse` on edited macOS files; GitHub Actions `core-linux` and
`core-macos` both green on every code commit above (all eight targets built,
90 tests on macOS).

Still not done, and why (do not mark these as done without new evidence):

- Anything that needs a running Mac: app UI, wizard, extension activation,
  filter, DNS proxy, daemon, XPC caller check, admin dialog, hotkey, study
  launcher, save panel, temporary exception end-to-end. No macOS host.
- Signing, notarization, packaging and install/uninstall script runs: need an
  Apple Developer account and a Mac.
- Hardware threat tests, bypass validation, performance on the M2 Air 8 GB:
  need a Mac.
- Endpoint Security launch prevention: needs an Apple-granted entitlement.
- Local 127.0.0.1 block page for the system block page: not implemented
  (M3 item); the app now shows `blockedPageInfo` in a sheet instead.
- System notifications for break reminders: not implemented by design
  (in-window reminders only, never unlocks).
- In-app updater: not implemented by design (manual, transparent update
  design in docs/UPDATES.md; verify script not run on a Mac).
- CI licence scanner: not implemented (manual audit in
  docs/DEPENDENCY_AUDIT.md).
