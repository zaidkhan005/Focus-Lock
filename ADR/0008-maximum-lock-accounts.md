# ADR-0008: Maximum Lock by separating the daily account from the administrator account

Status: Accepted (2026-12-24). Account check is in the daemon and the setup
wizard has an account step; both compile in the macOS CI job (2026-12-25)
but have not been run on a Mac.

## Context

On a personally owned Mac, an administrator can stop the daemon, remove the
system extensions, change the clock, edit the root-owned database or change
DNS. No legitimate unmanaged mechanism prevents that without supervision or
MDM. FOCUS LOCK refuses malware-like self-defence.

## Decision

- Two strictness levels:
  - **Standard Strict**: hard lock for an ordinary Mac. Resists all ordinary
    user-level attempts; an administrator can override (documented).
  - **Maximum Lock**: the same enforcement plus a setup check from the daemon:
    the console (daily) user is not in the admin group, and at least one
    separate administrator account exists. Health reports `degraded` with a
    clear reason when the check fails; the session never silently downgrades
    to Standard Strict.
- Setup instructions (wizard to be implemented in M4/M5): create/keep a
  separate administrator account; convert the daily account to standard;
  install and approve the app, daemon and extensions as administrator.
- Emergency recovery requires administrator authorization
  (`system.privilege.admin`), is always available to the administrator, and
  is always logged with a reason.
- Optional stronger configuration (documented, not required): configuration
  profiles installed by the admin or MDM-supervised device with pre-approved
  extensions and `NonRemovableFromUISystemExtensions`. A root user can still
  remove extensions with `systemextensionsctl`.

## Consequences

- Maximum Lock gives real resistance against the daily user on an unmanaged
  Mac without MDM.
- The administrator (or anyone with the admin password) can end a session
  through emergency recovery or by disabling enforcement. This is intentional
  and transparent.
- The daemon's console-user detection uses `stat /dev/console` and
  `dscl . -read /Groups/admin GroupMembership`; must be verified on macOS
  hardware.
- Nothing protects against Recovery Mode or physical access; not attempted.
