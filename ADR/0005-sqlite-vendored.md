# ADR-0005: Local storage with SQLite (vendored amalgamation)

Status: Accepted (2026-12-24). Implemented and tested.

## Context

Profiles, rules, schedules, sessions, logs, curiosity items, dependency
suggestions and settings must be stored locally, survive crashes, support
transactions and export/import. The core must build on Linux and macOS without
extra system dependencies.

## Decision

- Use SQLite, vendored as the public-domain amalgamation (SQLite 3.55.0) under
  `Vendor/SQLite/sqlite3.c` and compiled into the package as `CSQLite`.
- `WAL` journal, `synchronous=FULL`, foreign keys on, busy timeout, bound
  parameters only, `BEGIN IMMEDIATE` transactions with savepoints.
- Feature tables plus a `schema_version` table. JSON payloads for structured
  records; indexed columns for filtering (timestamp, category, result,
  profile, session).
- Active session stored in two rows (`active_session` and
  `active_session_backup`) with a CRC32 checksum, written in one transaction.
- A `PRAGMA integrity_check` is exposed as `SQLiteDatabase.integrityCheck()`.
- Export: logs CSV/JSON, curiosity CSV/JSON, profiles JSON. Import: profiles
  JSON (rejected during a strict session).

## Consequences

- No external dependency; identical behaviour on Linux and macOS; offline
  builds.
- Amalgamation adds ~10 MB of source (not memory); SQLite is a few hundred KB
  of runtime memory.
- CRC32 detects corruption, not tampering; tamper resistance comes from root
  ownership and account separation, not from the checksum.
- Schema migrations for future versions must be additive and must never
  weaken enforcement (SECURITY.md).
