# FOCUS LOCK — Technology Stack Decision

Date: 2026-12-24. ADRs: [ADR/0001](ADR/0001-native-swift-macos.md) … [ADR/0008](ADR/0008-maximum-lock-accounts.md).

## Constraints

- Enforcement must use macOS OS-level mechanisms (Network Extension, root
  service), so some Swift + Apple frameworks are unavoidable.
- Must run well on a MacBook Air M2 with 8 GB RAM (low memory, low CPU, low
  battery cost).
- Offline-first, privacy-preserving, GPL-3.0-or-later, no proprietary
  dependencies.
- The development fleet for this milestone is Linux only, so the core logic
  must be testable without macOS.

## Options considered

| Option | Enforcement access | Resource use | Complexity | Verdict |
| --- | --- | --- | --- | --- |
| Swift + SwiftUI + Network Extension system extensions + SwiftPM | Direct, native | Lowest (no web runtime, no bundled runtime) | Medium; macOS targets need Xcode/Developer ID for packaging | **Chosen** |
| Tauri / Electron + Rust sidecar + Network Extension helper | Needs a Swift/ObjC helper anyway for NE | Web runtime adds memory and startup cost; two stacks | High (JS + Rust + Swift + XPC) | Rejected |
| Rust for everything (core + platform shims) | NE providers require Apple frameworks; Es/Rust bindings incomplete; extra FFI layer | Comparable, but no benefit on macOS | High | Rejected for v1; Rust core could be revisited if cross-platform is ever required |
| Pure SwiftUI app with Screen Time APIs only | Not available for third-party self-control on macOS (Q2) | Low | Low | Rejected: cannot enforce |
| Self-hosted DNS server (Pi-hole style) + hosts file | Not per-app, admin-editable, needs extra hardware or sudo | Medium | Low | Rejected as primary; DNS proxy covers DNS locally |

## Chosen stack

- **Language:** Swift 5 language mode with Swift 6.1 toolchain. No third-party
  Swift packages; Foundation only in the core.
- **UI:** SwiftUI (macOS 13+), native window/sidebar, no web view, no heavy
  animation.
- **Enforcement:** Network Extension content filter + DNS proxy (system
  extensions, Developer ID), root LaunchDaemon, XPC with a narrow protocol,
  Security.framework Authorization Services for emergency recovery.
- **Storage:** SQLite. The build uses a vendored amalgamation (SQLite 3.55.0,
  public domain) compiled into the package, avoiding a system dependency and
  keeping the same behaviour on Linux and macOS. WAL + `synchronous=FULL` +
  transactions.
- **Build:** SwiftPM (`Package.swift`). macOS-only targets are added only
  when the manifest is evaluated on macOS. Distribution packaging for the
  signed app/extensions is a macOS task (Xcode archive or codesign script);
  see docs/BUILDING_MACOS.md.
- **CI:** GitHub Actions: core build + tests + CLI smoke test on Ubuntu 24.04
  (Swift 6.1) and `swift test` on macOS.
- **Browser extensions:** none. Enforcement is OS-level; no browser extension
  is required or trusted.

## Why not a lightweight app framework or Rust core?

- The UI is a client of the daemon; SwiftUI is the lightest native option on
  macOS. A web runtime would add tens to hundreds of MB of memory and startup
  time for no enforcement benefit.
- A Rust core would need C ABI or FFI bridging into the Swift app and
  extensions, adding two toolchains and unsafe glue. The core is small
  (rules, scheduling, session math, SQLite) and Foundation + SQLite cover it.
  If a Windows/Linux port is ever required, the core algorithms are isolated
  in `FocusLockCore` and could be ported.
- Swift currently has no built-in SQLite module on Linux; vendoring the
  amalgamation gives identical behaviour on both platforms and keeps the
  build offline-friendly.

## Trade-offs accepted

- Paid Apple Developer account is needed for Developer ID-signed Network
  Extension entitlements and notarization (a maintainer cost, never a user
  cost).
- Building/running the macOS enforcement layer requires a Mac; the Linux CI
  verifies only the core.
- Launch prevention for applications is not available without the Endpoint
  Security entitlement (case-by-case Apple approval); application control is
  monitor + terminate.
- Host-level filtering cannot see URL paths inside HTTPS without TLS
  interception, which is deliberately excluded.

## Measurements

None yet. Performance targets and the measurement plan are in ROADMAP.md
(M7). No benchmark claim is made in this document.
