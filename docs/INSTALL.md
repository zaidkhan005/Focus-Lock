# Installing FOCUS LOCK on macOS

Status: **manual procedure, not yet run on a Mac.** The macOS targets compile
in the macOS CI job and the core tests pass there. No part of this page has
been verified on hardware. Treat it as the intended install flow; record any
difference you find in DEVELOPMENT_LOG.md.

There is no prebuilt official download yet (Milestone 8 is open). You build
from source.

## Requirements

- A Mac with macOS 13 or later (macOS 15+ for the current Login Items &
  Extensions settings pane).
- Xcode command line tools and Swift 6.1 (`swift --version`).
- A paid Apple Developer account with a **Developer ID Application**
  certificate and Developer ID provisioning profiles for `com.focuslock.app`,
  `com.focuslock.app.filter` and `com.focuslock.app.dnsproxy` (Network
  Extension capability). The system will not load unsigned or ad-hoc signed
  network extensions.
- Administrator access.

## 1. Build, sign and assemble the app

```sh
export TEAM_ID=YOURTEAMID
export SIGNING_IDENTITY="Developer ID Application: YOUR NAME ($TEAM_ID)"
export APP_PROFILE=/path/to/com.focuslock.app.provisionprofile
export FILTER_PROFILE=/path/to/com.focuslock.app.filter.provisionprofile
export DNS_PROXY_PROFILE=/path/to/com.focuslock.app.dnsproxy.provisionprofile
# Optional: export NOTARY_PROFILE=your-notarytool-keychain-profile
scripts/package-macos.sh
```

The script runs `swift build -c release`, builds
`dist/FOCUS LOCK.app` with both system extensions embedded, signs inside out,
verifies the signatures, signs the daemon binary, and notarizes when
`NOTARY_PROFILE` is set. See [BUILDING_MACOS.md](BUILDING_MACOS.md) for the
manual equivalent of each step.

## 2. Install the app

```sh
sudo cp -R "dist/FOCUS LOCK.app" /Applications/
```

## 3. Install and start the root daemon

```sh
sudo scripts/install-daemon.sh
```

The script copies the signed `FocusLockDaemon` to
`/Library/Application Support/FocusLock/`, installs
`/Library/LaunchDaemons/com.focuslock.daemon.plist`, and starts it with
`launchctl`. It refuses to continue when the daemon has no Team ID, because
the daemon would then refuse all XPC connections from the app (fail closed).

Check the log: `tail -f /Library/Logs/FocusLock/daemon.log`. A signed,
correctly installed daemon logs `XPC caller requirement: anchor apple generic
and identifier "com.focuslock.app" and certificate leaf[subject.OU] = "…"`.

## 4. Create a profile and start a session

Either use the app (sidebar → **Profiles** → **New profile…**, add allowed
website rules, **Schedule** for weekly rules) or the command-line client:

```sh
CLI=.build/release/focuslock-cli
DB="/Library/Application Support/FocusLock/focuslock.sqlite"

sudo "$CLI" --db "$DB" profile create "Chemistry Study" --allow-exceptions
sudo "$CLI" --db "$DB" profile list          # copy the profile id
sudo "$CLI" --db "$DB" rule add PROFILE_ID "lectures.example.com" --note "Lectures"
sudo "$CLI" --db "$DB" rule add PROFILE_ID "*.cdn.example.com"
```

Then start a strict session from the app (**Sessions**) or with
`sudo "$CLI" --db "$DB" session start PROFILE_ID --minutes 45`. The app talks
to the daemon over XPC; the database is owned by root.

## 5. Approve the system extensions (Setup Wizard)

Open FOCUS LOCK from `/Applications`. The first-run wizard opens. Follow the
pages, press **Install and enable extensions…**, approve both extensions in
System Settings → General → Login Items & Extensions (macOS 15+) or Privacy &
Security (older), then press **Check again**.

## 6. Confirm what is really enforced

- `systemextensionsctl list` shows both extensions as `[activated enabled]`.
- The app Dashboard shows **Enforcement health** from the daemon, not from a
  button you pressed. "Fully enforced" requires the daemon, the content
  filter, the DNS proxy and deadline recovery to report `ok`.
- `focuslock-cli --db "/Library/Application Support/FocusLock/focuslock.sqlite" doctor`
  and `health` show the recorded checks.

## Optional: Maximum Lock

Keep a separate administrator account for recovery, use a standard account
every day, and install FOCUS LOCK as the administrator. The daemon checks
this and reports it in the health panel. Standard Strict already resists
standard-user bypasses; an administrator can still disable enforcement
(documented in THREAT_MODEL.md).
