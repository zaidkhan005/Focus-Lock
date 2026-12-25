# Updates and integrity verification

Status: **no update mechanism exists yet; this page records the design and
the constraints.** There are no releases and no auto-update. Nothing in this
page is implemented beyond `scripts/verify-release.sh` (written, not yet run
on a Mac).

## Rules from the PROJECT_BIBLE

- Every update stays free, transparent and optional. No paid updates, no
  accounts, no hidden network requests.
- An update must never silently weaken enforcement, remove rules or add
  allowed domains. Any change to enforcement or security assumptions must be
  called out in the release notes ([RELEASE_NOTES.md](RELEASE_NOTES.md)).
- Users can always build from source instead of downloading a binary.
- Updates must be verified before use.

## Intended flow (manual first)

1. The release page lists the new source tag and, when available, a signed
   and notarized `FOCUS LOCK.app` plus SHA-256 checksums.
2. The user downloads the build and verifies it:
   - `scripts/verify-release.sh "/Applications/FOCUS LOCK.app"` checks the
     code signature (`codesign --verify --deep --strict`), Gatekeeper
     (`spctl --assess`), the Team ID, and that both embedded system extensions
     are signed by the same Team ID. Set `EXPECTED_TEAM_ID` to pin the Team ID
     published in the release notes.
   - Compare the SHA-256 of the downloaded file with the published checksum.
3. Quit FOCUS LOCK. Do not update during an active strict session: replacing
   the app or daemon does not shorten a session, but the new build's health
   checks should be confirmed before the next session.
4. Replace `/Applications/FOCUS LOCK.app`, reinstall the daemon with
   `sudo scripts/install-daemon.sh`, and run the Setup Wizard check again.
   macOS may require approval again after extension changes.

## What the app does not do

- No automatic background update check, no silent download, no self-update.
- No version or licence phone-home.
- No network request from the core, the CLI, the daemon or the app, except
  the DNS proxy forwarding allowed DNS queries to the system resolvers.

## If an in-app update check is added later

It must be (and is not now):

- explicit (user presses "Check for updates"), with a visible message before
  any network connection;
- implemented in the unprivileged app only, never in the root daemon;
- fail closed: no update if the manifest signature or checksum is wrong;
- transparent: the manifest lists version, minimum macOS, SHA-256 and the
  Team ID; the release notes are linked locally;
- verified with a detached signature (Ed25519 over canonical manifest JSON, or
  the Developer ID signature plus notarization of the downloaded bundle)
  before anything is installed;
- free and optional: refusing an update never limits any feature.

Until that exists, `docs/RELEASE_NOTES.md` and `scripts/verify-release.sh` are
the whole update story.
