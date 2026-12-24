# ADR-0006: Dependency-aware website allowlisting without automatic approval

Status: Accepted (2026-12-24). Implemented and tested.

## Context

A lecture site often needs third-party domains (login, CDN, video, API). If
the allowlist contains only the main domain, the site breaks. Automatically
allowing every observed domain would silently open unrelated destinations.

## Decision

- Default deny stays. A blocked flow with an identified host that is blocked
  by default deny (no explicit deny rule) creates or updates a **pending**
  suggestion: host, profile, session, first/last seen, blocked count, source
  apps, related allowed domain, confidence, explanation.
- Confidence and relation come from a label-suffix heuristic:
  - `likely`: host is a subdomain of an allowed domain;
  - `possible`: host shares the last two labels with an allowed domain;
  - `unknown`: no relation found (or the host is an IP address).
- The explanation states the uncertainty and tells the user to approve only
  recognised domains.
- Suggestions are never approved automatically. Approval is only possible
  outside a strict session; it adds an exact allow rule to the profile (no
  wildcard). Rejection is remembered; rejected domains are not suggested
  again. Rejecting is allowed at any time because it never weakens
  enforcement.
- Explicit deny rules never produce suggestions.
- Limitation: attribution to an "initiating website" is not truly known at
  the content-filter level (there is no reliable initiator per flow). The
  heuristic uses the profile's allowed domains, not a causal link; this is
  stated in the explanation and documented here.

## Consequences

- Users must review suggestions after a session; the inbox is in the profile,
  suggestions are listed by `focuslock-cli dependency list`.
- Unknown or IP-only dependencies are hard to diagnose for Chromium traffic
  because the hostname is not visible. Logged as uncertain.
