# Dependency and licence audit

Date: 2026-12-25. Scope: everything in this repository and the platform pieces
a FOCUS LOCK build links against.

## Bundled and vendored code

| Component | Where | Version | Licence | Notes |
| --- | --- | --- | --- | --- |
| SQLite amalgamation | `Vendor/SQLite` | 3.55.0 (see `Vendor/SQLite` header and RESEARCH.md) | Public domain | Vendored C source, compiled as `CSQLite` with `SQLITE_THREADSAFE=1`, `SQLITE_OMIT_LOAD_EXTENSION=1`, `SQLITE_DQS=0`. No dynamic loading of extensions. |

## Third-party Swift packages

None. `Package.swift` declares no package dependencies. Everything in
`FocusLockCore`, `FocusLockCLI`, `FocusLockXPC`, `FocusLockDaemon`,
`FocusLockFilter`, `FocusLockDNSProxy` and `FocusLockApp` is project source.

## Apple frameworks used (linked by the build, not redistributed)

- Foundation, SwiftUI, AppKit, Combine
- Security (code signature checks, administrator authorization)
- NetworkExtension, Network, SystemExtensions
- Carbon (global hotkey registration in the app)

These are part of macOS and are used under Apple's SDK licence; FOCUS LOCK
ships no Apple code. Network Extension entitlements need a paid Apple
Developer account to sign; the product itself has no paid feature.

## Build and CI tools

- Swift 6.1 toolchain (Swift licence, Apache 2.0 with Runtime Library
  Exception).
- GitHub Actions runners and actions (`actions/checkout@v4`,
  `swift-actions/setup-swift@v2`).

## Licence compatibility

- Project licence: GNU GPL-3.0-or-later (existing `LICENSE`).
- SQLite is public domain, so it is compatible with GPL-3.0-or-later.
- No GPL-incompatible third-party code is linked.
- The GPL does not stop third parties from redistributing FOCUS LOCK
  commercially; the project's own distribution stays free (PROJECT_BIBLE §2).

## Audit checks performed

- `Package.swift` lists no Swift package dependencies.
- `find Vendor -type f`: SQLite amalgamation and its public-domain header only.
- `grep` for network APIs in core/CLI/daemon: none except the DNS proxy's
  upstream resolver forwarding in `Platforms/macOS/DNSProxy/DNSProxyProvider.swift`.
- No analytics, advertising, crash-reporting or telemetry SDKs.

## Open

- Re-check `Vendor/SQLite` version and licence text on each SQLite update.
- No automated licence scanner runs in CI. The repository has no package
  manifest beyond SwiftPM, so the manual checks above are the full surface.
