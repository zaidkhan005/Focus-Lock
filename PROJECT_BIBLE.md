# FOCUS LOCK — Project Bible

This document holds the product constitution. It overrides convenience,
monetization and unnecessary complexity. Any change that breaks a rule here is
a product bug.

## 1. Governing principle

**Decide what matters before temptation arrives. Once the commitment begins,
the system protects it until the agreed time is over.**

The user decides before the session. FOCUS LOCK enforces that decision during
the session.

## 2. Non-negotiable rules

1. **Completely free forever.** No subscriptions, premium tiers, paywalls,
   in-app purchases, paid enforcement components, artificial usage limits,
   mandatory donations, advertisements, monetized analytics, paid cloud
   dependencies, accounts, mandatory login or online licence checks. All
   official features, updates, docs, source and builds stay freely accessible.
   The official project must never introduce a paid edition.
2. **Open source.** GPL-3.0-or-later (subject to dependency compatibility
   review). Complete source, build instructions, dependency and licence
   documentation. Users can build independently. Essential features do not
   depend on inaccessible hosted services. GPL does not stop third parties
   from commercial redistribution; the project's own distribution stays free.
3. **Privacy.** No telemetry by default, no tracking, no advertising IDs, no
   unnecessary collection, no browsing-history transmission, no cloud storage
   requirement, no hidden network requests. All personal data stays local.
4. **Lightweight.** Must suit a MacBook Air M2 with 8 GB RAM: low memory, low
   CPU, fast startup, minimal background work, minimal battery cost, no
   pointless animation, no heavy runtime without a clear justification.
   Measure, do not guess.
5. **Honesty.** Never call the system unbreakable because the UI lacks a stop
   button. Build a threat model, test realistic bypasses, document every
   remaining weakness. Never silently downgrade strict mode to an ordinary
   timer. Never mark unfinished work as complete. Failed or uncertain
   enforcement must be reported, never shown as green.
6. **No malware-like behaviour.** No deceptive persistence, hidden processes,
   concealment from the computer owner, credential theft, fake dialogs or
   stealth reinstallation. The computer owner stays in control.
7. **Fail safe.** When enforcement state is uncertain, keep restrictions and
   report the failure. Releasing restrictions requires certainty.
8. **Transparency.** Every enforcement action and every recovery is logged
   locally with timestamp, destination, result, profile, session, rule,
   mechanism and reason.

## 3. Core features

- **Hard lock (strict sessions).** Once started, a strict session cannot be
  stopped, paused, shortened, restarted to reset the timer, switched to another
  profile, or edited until its deadline. Enforcement lives outside the UI.
  Restart, logout and closing the app do not reset it.
- **Website allowlist.** Deny by default. Exact hosts, subdomains, wildcards,
  groups, priorities, temporary and permanent rules, blocked rules, and
  explanations. Wildcards exclude the apex. Unrelated sites are never allowed
  silently.
- **Dependency discovery.** Blocked dependencies of allowed sites become
  pending suggestions with an explanation and uncertainty; the user approves
  or rejects each one. Nothing is auto-approved.
- **Application allowlist.** Deny by default when enabled. Terminate prohibited
  apps where supported. Never pretend hiding an icon prevents launch.
- **Profiles.** Independent configurations: websites, applications, strictness,
  schedule, durations, break policy (never unlocks), notifications, temporary
  exception policy, logging, optional study environment.
- **Scheduler.** Weekly rules, multiple sessions per day, holidays, temporary
  overrides, manual sessions, deterministic overlap handling, time zone and
  DST handling, missed sessions after shutdown, offline execution.
- **Curiosity capture.** Capture an idea during study without opening a
  browser; local storage, tags, priority, search, review, export.
- **Study environment.** Optional launcher for approved apps, local materials
  and allowed lecture pages. Offline materials work offline; online lectures
  need internet, and the product says so.
- **Logging and transparency.** Local logs with search, filters, CSV/JSON
  export, and deletion outside strict sessions.
- **Enforcement health.** Derived from real checks, showing what is active,
  what is missing and why.
- **Emergency recovery.** Administrator-authorized, documented, always logged,
  never a casual stop button, never remote, never paid.
- **Offline-first.** Internet availability never decides whether enforcement
  works.

## 4. Two strictness levels

- **Standard Strict** — strongest practical lock on an ordinary personally
  owned Mac. Resists ordinary user-level bypasses; an administrator can
  override (documented).
- **Maximum Lock** — Standard Strict plus a verified setup where the daily
  account is a standard user and a separate administrator account exists.

## 5. Definition of release-ready

Core enforcement works; strict sessions work; restart recovery works; offline
operation works; profiles and scheduling work; logs are accurate; permissions
are documented; known bypasses are documented; installation and removal are
tested; build reproducibility (or its limits) is documented; no critical
security defect remains. Anything less is labelled alpha/beta.
