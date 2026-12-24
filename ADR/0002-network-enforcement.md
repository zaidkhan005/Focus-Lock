# ADR-0002: Website enforcement via Network Extension content filter + DNS proxy

Status: Accepted (2026-12-24). Sources in RESEARCH.md §2.1–2.2.

## Context

FOCUS LOCK needs a default-deny website allowlist that applies system-wide,
independently of the UI, across browsers and native apps, and works on a
personally owned Mac without supervision or MDM.

Options:
(a) `/etc/hosts` editing — admin-owned, bypassed by apps using their own DNS,
not per-app, weak.
(b) Browser extensions — user can disable them or switch browsers.
(c) Network Extension content filter (`NEFilterDataProvider`) as a system
extension — documented for macOS 10.15+, Developer ID distribution with the
`-systemextension` entitlement, global context, survives logout.
(d) DNS proxy (`NEDNSProxyProvider`) — intercepts system DNS, cannot see
DoH/DoT used by apps.
(e) URL filter (macOS 26+) — deny-list of URLs, system applies it; not an
allowlist and not offline for large sets.

## Decision

Use (c) as the primary mechanism and (d) as a complement. Both are packaged as
system extensions. No TLS interception. No browser extension. No `/etc/hosts`.

## Consequences

- Host-level filtering only; URL paths inside HTTPS are not visible.
- Hostnames are only available for Network.framework/NSURLSession flows
  (Safari, Firefox, many native apps). Chromium IP-only flows are blocked by
  default deny unless an IP rule matches. Documented in MACOS_FEASIBILITY.md.
- Requires a paid Apple Developer account for the entitlements and Developer
  ID signing, and administrator approval to install the system extensions.
- Content filter and DNS proxy both read a root-owned policy file written by
  the daemon. If the file is missing while an extension is enabled, the
  extension fails closed (blocks / SERVFAIL) and logs the failure.
