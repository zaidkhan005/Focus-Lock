# Contributing to FOCUS LOCK

FOCUS LOCK is GPL-3.0-or-later and free forever. Contributions must keep it
that way: no paid features, no telemetry, no accounts, no cloud dependency,
no hidden network requests.

## Ground rules

1. Read PROJECT_BIBLE.md first. The constitution overrides convenience.
2. Be honest in code, docs and commits. Never claim a test ran if it did not.
   Never mark a feature complete because code exists.
3. Do not add third-party Swift packages without an ADR. The current build
   has none (SQLite is vendored, public domain).
4. Do not add network requests to the app, daemon, core or CLI.
5. Never weaken strict mode. If a change could release restrictions early or
   skip a guard, it needs a threat-model update and tests.
6. Keep core logic in `FocusLockCore` so it can be tested on any host. Apple
   framework code belongs in `Platforms/macOS`.

## Development

```sh
# Requirements: Swift 6.1 (Linux or macOS)
swift build
swift test
./.build/debug/focuslock-cli            # help
```

On Linux, install a Swift toolchain (tested with 6.1 on Ubuntu 24.04). CI
runs core tests on Linux and macOS. macOS platform targets compile only on
macOS and need the entitlements described in docs/BUILDING_MACOS.md.

## Tests

- Add or update tests in `Tests/FocusLockCoreTests` for every core behaviour.
- Use `SimulatedClock` to test time, restarts, wall-clock jumps and
  corruption; do not use sleeps.
- Report the actual command and result in your pull request.

## Commits and pull requests

- Small commits with a clear reason.
- Do not push to `main`; use a branch and a pull request.
- Do not merge pull requests without the maintainer's permission.
- Update TASKS.md and DEVELOPMENT_LOG.md when status changes.

## Documentation

When behaviour or a limitation changes, update the matching document:
RESEARCH.md (new facts with sources/dates), MACOS_FEASIBILITY.md (mechanism
limits), THREAT_MODEL.md (attacks and results), ARCHITECTURE.md, and an ADR
for significant decisions.

## Licence

By contributing you agree that your contributions are licensed under
GPL-3.0-or-later.
