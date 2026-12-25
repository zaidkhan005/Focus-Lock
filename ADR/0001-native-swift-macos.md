# ADR-0001: Native Swift with SwiftUI for the macOS app and enforcement layer

Status: Accepted (2026-12-24). See TECH_STACK_DECISION.md.

## Context

Enforcement needs Network Extension system extensions, a root LaunchDaemon,
XPC and Apple authorization APIs. The target is a MacBook Air M2 with 8 GB RAM.
The UI is an unprivileged client of the daemon. Development and CI for the
core logic run on Linux.

## Decision

- Use Swift (Swift 6.1 toolchain, Swift 5 language mode) with Foundation for
  the core library, SwiftUI for the app, NetworkExtension for the system
  extensions, and SwiftPM for the build.
- No third-party Swift packages. No web runtime.
- Split the code into a portable `FocusLockCore` library and macOS-only
  platform targets that the package manifest adds only on macOS.

## Consequences

- Lowest memory/CPU/startup cost; direct access to all required APIs.
- Core logic is testable on Linux (`swift test`, 89 tests) but the macOS
  targets cannot be compiled in the current Linux environment; they need a
  Mac and Apple signing credentials. CI includes a macOS job for `swift test`.
- Distribution packaging (app bundle, system extension bundles, codesign,
  notarization) must be scripted or done in Xcode on macOS.
