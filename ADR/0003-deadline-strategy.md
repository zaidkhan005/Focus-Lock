# ADR-0003: Strict-session deadline and restart recovery

Status: Accepted (2026-12-24). Implemented in SessionEngine.swift, tested.

## Context

A strict session must not be escapable by closing the app, force-quitting,
restarting, logging out, or changing the system clock. The monotonic clock is
the only clock that cannot be adjusted, but it restarts at reboot. No trusted
time source is allowed (offline-first, no cloud).

## Decision

Persist a `SessionRecord` with:
- `initialDuration`, `remainingAtAnchor`, `anchorMonotonic`, `anchorWall`,
  `bootID` (current boot anchor);
- `remainingAtCheckpoint`, `checkpointWall` (for the next boot);
- state, end reason, frozen `PolicySnapshot`, temporary exceptions.

Remaining time:
- Same boot (`clock.bootID == record.bootID`):
  `remaining = remainingAtAnchor - (monotonicNow - anchorMonotonic)`.
  Wall-clock changes are ignored while booted. Checkpoints re-anchor without
  changing the remaining value.
- After restart (`bootID` differs):
  `remaining = remainingAtCheckpoint - max(0, wallNow - checkpointWall)`.
  A backwards wall-clock change produces a negative delta clamped to zero, so
  it never shortens a session. A forwards change while the Mac was off
  reduces remaining time; this is accepted and documented.
- On service start the record is rebased to the new boot.

Persistence: the record is stored in SQLite twice (primary + mirror) with
CRC32 in one transaction. Primary damage → mirror restore. Both damaged →
`.corrupt` → fail closed (`sessionStateCorrupt`) until administrator emergency
recovery. Invariants (ranges, checkpoint <= anchor) are checked on load.

## Alternatives rejected

- Persisted wall-clock deadline only: any clock change shortens/extends it.
- Periodic polling with no persistence: restart resets the timer.
- Online trusted time: violates offline-first and privacy.
- Encrypting/HMACing state with a key hidden in the binary: security by
  obscurity; a root-level attacker can read it; adds complexity without a real
  boundary. The real boundary is file ownership (root) and account separation.

## Consequences / limitations

- A forward clock change while the Mac is off or asleep outside a boot, made
  by an administrator, can shorten a session. Requires admin rights; logged
  as an open limitation in THREAT_MODEL.md row 7b.
- `CLOCK_MONOTONIC` must include sleep time; documented on macOS, to verify
  on M2 hardware (Q5).
- Tests simulate boot changes, wall-clock jumps and corruption.
