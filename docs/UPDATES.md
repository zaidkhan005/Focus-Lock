# Updates and integrity verification

Status: **manual, file-based in-app updater implemented; no automatic update,
no network access.** The code compiles in macOS CI, but the updater has not
been run on a Mac yet (no macOS host, no Apple Developer account).

## Rules from the PROJECT_BIBLE

- Every update stays free, transparent and optional. No paid updates, no
  accounts, no hidden network requests.
- An update must never silently weaken enforcement, remove rules or add
  allowed domains. Any change to enforcement or security assumptions must be
  called out in the release notes ([RELEASE_NOTES.md](RELEASE_NOTES.md)).
- Users can always build from source instead of downloading a binary.
- Updates must be verified before use.

## How the updater works (manual, offline)

FOCUS LOCK never checks the internet and never downloads anything by itself.

1. You download a newer release in your browser (`.zip`, `.dmg` or a
   `FOCUS LOCK.app` bundle) and, when published, compare its SHA-256 with the
   release checksum. `scripts/verify-release.sh` verifies a bundle outside
   the app.
2. In FOCUS LOCK open the menu **FOCUS LOCK → Install Update from File…**
   and select the downloaded file.
3. The app extracts it to a temporary directory and verifies the candidate
   with `UpdateVerifier` (`Platforms/macOS/Shared/UpdateVerifier.swift`):
   - readable `Contents/Info.plist` with identifier `com.focuslock.app`;
   - strict, deep code-signature check of the bundle
     (`SecStaticCodeCheckValidity`, all architectures);
   - a Developer ID Team ID equal to the running app's Team ID;
   - `Contents/Library/SystemExtensions` with at least one
     `.systemextension`, each validly signed by the same Team ID;
   - a version strictly newer than the installed app (`AppVersion.isNewer`,
     short version first, then build number).
4. The app asks the root daemon to install it (`installUpdate` XPC call).
   The daemon verifies the candidate again itself, refuses while a strict
   session is active or the saved session state is damaged, copies it into
   `/Applications` under a temporary name, verifies that copy, moves the old
   `FOCUS LOCK.app` aside, moves the new one into place and removes the old
   one on success. On any failure the old bundle is put back.
5. Quit FOCUS LOCK and open it again. The running daemon is not replaced; if
   the release notes list daemon or extension changes, run
   `sudo scripts/install-daemon.sh` (with `dist/FocusLockDaemon.app` when the
   Endpoint Security bundle is used) and check the Setup Wizard again.

The updater refuses, with a message, when: the running app is not signed
with a Developer ID (no Team ID), the bundle is signed by another Team ID,
the signature is invalid, the embedded extensions are missing or not signed
by the same Team ID, the version is not newer, a strict session is active,
or the session state cannot be read. Refusing an update never limits any
feature.

## Bypass checks to run on a Mac

- Select a modified bundle: the app and the daemon both reject it.
- Select a bundle signed by another Team ID: rejected.
- Select an older or equal version: rejected.
- Select during a strict session: rejected; the session is unchanged.
- Watch the network: selecting a file and installing must make no network
  request.

## What the app does not do

- No automatic background update check, no silent download, no self-update.
- No version or licence phone-home.
- No network request from the core, the CLI, the daemon or the app, except
  the DNS proxy forwarding allowed DNS queries to the system resolvers.

## If an online update check is added later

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
