# AGENTS.md — Instructions for autonomous agents working on FOCUS LOCK

## Mission

Build FOCUS LOCK: an uncompromising, offline-first, free, open-source
self-control system for macOS that protects a strict-session commitment even
when the user later wants to abandon it. Deliver working software, not only
documents. Be honest about what is verified.

## Read first

1. PROJECT_BIBLE.md (non-negotiable rules)
2. TASKS.md (current status, blockers)
3. ARCHITECTURE.md and ADR/0003 (hard lock), ADR/0004 (daemon/XPC)
4. THREAT_MODEL.md and MACOS_FEASIBILITY.md before touching enforcement
5. DEVELOPMENT_LOG.md (latest environment notes)

## Environment notes

- The workspace is a Linux VM. Swift may be installed under `/tmp/swift` with
  `/tmp/swift-libs` for `libncurses.so.6`; both are outside the workspace and
  may not survive a runner restart. Reinstall if `swift` is missing.
- macOS targets are compiled only when the manifest is evaluated on macOS
  (`#if os(macOS)` in Package.swift). On Linux only `FocusLockCore`, `CSQLite`,
  `FocusLockCLI` and tests build.
- No Apple Developer account, no macOS host. Do not claim macOS verification.

## Commands

```sh
export LD_LIBRARY_PATH=/tmp/swift-libs PATH=/tmp/swift/usr/bin:$PATH   # Linux VM only
swift build
swift test
```

Then update DEVELOPMENT_LOG.md with what actually ran.

## Status vocabulary

Not started · In progress · Implemented (code exists, unverified) · Tested
(automated test ran) · Verified (acceptance passed on target hardware) ·
Blocked (state why). Never use a stronger status than the evidence.

## Rules

- Work in dependency order; fix blockers and continue with independent work.
- Create small commits on the current feature branch. Do not push to `main`.
  Do not merge pull requests without explicit permission.
- Do not run `git push --force`, reset or delete user work.
- Keep the product free, offline and privacy-preserving. No telemetry, no
  accounts, no paid components, no hidden requests.
- Never use malware-like persistence, stealth, credential capture or
  concealment. Administrator-level overrides stay documented and logged.
- Strict mode must never silently downgrade and must never release early
  because the UI closed, the daemon crashed or the network is gone.
- When enforcement state is uncertain, fail closed and report it in health.
- Every new core behaviour needs a test using `SimulatedClock`, not sleeps.
- Run the smallest relevant check after a change; report real results only.
- Update TASKS.md, DEVELOPMENT_LOG.md and affected docs/ADRs with each change.

## Next tasks (see TASKS.md and ROADMAP.md M3)

1. Write the activation flow (OSSystemExtensionRequest for both extensions,
   NEFilterManager and NEDNSProxyManager configuration save) and a setup
   wizard in the app.
2. Compile and fix the macOS targets on a Mac; record results.
3. Package app + daemon + extensions; codesign, notarize; test on M2 Air.
4. Run the hardware threat tests and fill "Actual result" in THREAT_MODEL.md.
5. Profile/rule/schedule editors in the SwiftUI app.
6. Performance measurements against M7 targets.
