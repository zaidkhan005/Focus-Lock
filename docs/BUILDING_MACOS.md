# Building and packaging on macOS

Status: **manual, untested procedure.** The macOS targets compile in the
GitHub Actions macOS CI job (`swift build`, macOS 15) and the core tests pass
there (2026-12-26, run 51951945100, commit 6983820). The packaging, signing
and runtime steps on this page have **not** been run on a Mac. Do not treat
this page as verified instructions until DEVELOPMENT_LOG.md records a
successful run on hardware. For a step-by-step test run, see
[MAC_VERIFICATION.md](MAC_VERIFICATION.md).

`scripts/package-macos.sh` automates steps 2 and 3 (plus optional
notarization) and `scripts/verify-release.sh` verifies a signed build. Both
are syntax-checked with `bash -n` only. The daemon install/uninstall scripts
are described in [INSTALL.md](INSTALL.md) and [UNINSTALL.md](UNINSTALL.md).

Requirements:

- macOS 13 or later (macOS 15+ for the Login Items & Extensions approval UI).
- Xcode command line tools and a Swift 6.1 toolchain (`swift --version`).
- A paid Apple Developer account with a **Developer ID Application**
  certificate, and Developer ID provisioning profiles for the app and both
  system extensions with the Network Extension capability. Replace
  `TEAMID` everywhere below.
- Optional, for Endpoint Security launch prevention: Apple's grant of the
  restricted entitlement `com.apple.developer.endpoint-security.client` and a
  Developer ID provisioning profile that contains it.
- Administrator access on the test Mac.

> Without a signing identity the content filter and DNS proxy entitlements are
> not granted, and the system will not load the extensions. Development-signed
> builds (`get-task-allow`) can be used for local experiments only.

## 1. Build the binaries

```sh
swift build -c release
ls .build/release/FocusLockApp .build/release/FocusLockDaemon \
   .build/release/FocusLockFilter .build/release/FocusLockDNSProxy \
   .build/release/focuslock-cli
```

The macOS targets already compile in CI. If a change breaks the macOS build,
the CI macOS job reports the error lines as annotations and in the job
summary. The working cross-platform core is unaffected.

## 2. Assemble the app bundle

Layout to create under `dist/`:

```
dist/FOCUS LOCK.app/Contents/
  Info.plist                              <- Config/App-Info.plist
  MacOS/FocusLockApp
  embedded.provisionprofile               <- Developer ID profile for com.focuslock.app
  Library/SystemExtensions/
    com.focuslock.app.filter.systemextension/Contents/
      Info.plist                          <- Config/Filter-Info.plist
      MacOS/FocusLockFilter
      embedded.provisionprofile           <- Developer ID profile for com.focuslock.app.filter
    com.focuslock.app.dnsproxy.systemextension/Contents/
      Info.plist                          <- Config/DNSProxy-Info.plist
      MacOS/FocusLockDNSProxy
      embedded.provisionprofile           <- Developer ID profile for com.focuslock.app.dnsproxy
```

Copy the binaries from `.build/release/` into the positions above.
`Config/Filter-Info.plist` and `Config/DNSProxy-Info.plist` set
`NSExtensionPrincipalClass` to `FocusLockFilter.FilterDataProvider` and
`FocusLockDNSProxy.DNSProxyProvider`. Verify the Swift module names if the
linker or extension host rejects them.

## 3. Sign (inside out)

Per Apple DTS "Exporting a Developer ID Network Extension"
(https://developer.apple.com/forums/thread/737894), Developer ID distribution
needs the `-systemextension` entitlement values and Developer ID provisioning
profiles. The entitlements files in `Platforms/macOS/Config/` already use
those values.

```sh
codesign -s "Developer ID Application: NAME (TEAMID)" -f --timestamp -o runtime \
  --entitlements Platforms/macOS/Config/Filter.entitlements \
  "dist/FOCUS LOCK.app/Contents/Library/SystemExtensions/com.focuslock.app.filter.systemextension"
codesign -s "Developer ID Application: NAME (TEAMID)" -f --timestamp -o runtime \
  --entitlements Platforms/macOS/Config/DNSProxy.entitlements \
  "dist/FOCUS LOCK.app/Contents/Library/SystemExtensions/com.focuslock.app.dnsproxy.systemextension"
codesign -s "Developer ID Application: NAME (TEAMID)" -f --timestamp -o runtime \
  --entitlements Platforms/macOS/Config/App.entitlements \
  "dist/FOCUS LOCK.app"
```

Then notarize and staple according to Apple's current notarization workflow.

### 3b. Daemon bundle with Endpoint Security launch prevention (optional)

Endpoint Security needs the restricted entitlement
`com.apple.developer.endpoint-security.client`. macOS honours this
entitlement only when a provisioning profile embedded in an app-like bundle
carries it, so the daemon is installed as `FocusLockDaemon.app`:

```
dist/FocusLockDaemon.app/Contents/
  Info.plist                  <- Config/Daemon-Info.plist (id com.focuslock.daemon)
  MacOS/FocusLockDaemon
  embedded.provisionprofile   <- Developer ID profile with the ES entitlement
```

`ES_ENABLED=1 DAEMON_PROFILE=/path/profile scripts/package-macos.sh` builds and
signs this bundle with `Platforms/macOS/Config/Daemon.entitlements`.
`sudo scripts/install-daemon.sh dist/FocusLockDaemon.app` installs it under
`/Library/Application Support/FocusLock/FocusLockDaemon.app` and points the
LaunchDaemon plist at its executable. macOS may require Full Disk Access
(TCC) for the daemon; if the client does not start, the daemon log says so and
launch prevention stays inactive (polling + termination keep running, health
shows Application control as degraded).

### 3c. Manual update from a signed file

The app menu **FOCUS LOCK → Install Update from File…** installs a newer
signed bundle chosen by the user (`.zip`, `.dmg` or `.app`). The app and the
daemon verify the signature, Team ID, embedded extensions and version; the
daemon refuses while a strict session is active. See [UPDATES.md](UPDATES.md).

## 4. Install the daemon and files

The intended route is `sudo scripts/install-daemon.sh` (see
[INSTALL.md](INSTALL.md)). Pass `dist/FocusLockDaemon.app` when the daemon
was built with the Endpoint Security entitlement. The script checks the
signature and runs the commands below. Manual equivalent:

```sh
sudo mkdir -p "/Library/Application Support/FocusLock" "/Library/Logs/FocusLock"
sudo cp .build/release/FocusLockDaemon "/Library/Application Support/FocusLock/"
sudo chown root:wheel "/Library/Application Support/FocusLock/FocusLockDaemon"
sudo chmod 755 "/Library/Application Support/FocusLock/FocusLockDaemon"
sudo cp Platforms/macOS/Config/com.focuslock.daemon.plist /Library/LaunchDaemons/
sudo chown root:wheel /Library/LaunchDaemons/com.focuslock.daemon.plist
sudo chmod 644 /Library/LaunchDaemons/com.focuslock.daemon.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/com.focuslock.daemon.plist
```

Copy `FOCUS LOCK.app` to `/Applications`. The daemon creates the SQLite
database (0600), the policy file (0644), the decision log and the extension
heartbeats in `/Library/Application Support/FocusLock/` (root-owned, 0755
directory so the extensions can read the policy and write heartbeats and
decision records; only root can modify them).

## 5. Run the setup wizard (approve the system extensions as administrator)

Launch `FOCUS LOCK.app` from `/Applications`. On first launch the setup wizard
opens automatically (it can be reopened from the sidebar **Setup** or the
**FOCUS LOCK** menu).

1. Read the “What is enforced” and limits pages.
2. On “Install and enable”, press **Install and enable extensions…**. macOS
   asks for an administrator password, then asks you to approve the two
   system extensions in System Settings → General → Login Items & Extensions
   (macOS 15+) or Privacy & Security (older). The app shows “Waiting for
   administrator approval”; approve FOCUS LOCK there, return to the wizard
   and press **Check again** if the status does not update by itself.
3. After both extensions are active, the app enables the content filter
   (`NEFilterManager`) and the DNS proxy (`NEDNSProxyManager`) automatically.
   The status rows show the real enabled state.
4. Confirm with `systemextensionsctl list` and check the daemon log:
   `tail -f /Library/Logs/FocusLock/daemon.log`.
5. On the final page the wizard shows the daemon's enforcement health.
   “Fully enforced” appears only when the daemon, content filter, DNS proxy
   and deadline recovery report `ok`. The daemon verifies the extensions
   through their heartbeat files, not through the app's report.

If activation fails, the wizard shows the error text. Common causes: the app
is not in `/Applications`, the extensions are not embedded in
`Contents/Library/SystemExtensions`, or the build is not signed with the
Network Extension entitlements and matching Team ID. These steps have not
been tested on hardware yet (see TASKS.md).

## 6. Uninstall

1. As administrator, stop the daemon:
   `sudo launchctl bootout system/com.focuslock.daemon`.
2. Remove the daemon binary and plist.
3. Deactivate and remove the system extensions (`systemextensionsctl
   uninstall TEAMID com.focuslock.app.filter` and `…dnsproxy`), or remove the
   app and approve removal when macOS asks. Note: an extension left enabled
   without the daemon fails closed (no internet for non-loopback traffic).
4. Remove `/Applications/FOCUS LOCK.app` and, if desired,
   `/Library/Application Support/FocusLock` (local data) and
   `/Library/Logs/FocusLock`.

## 7. First hardware checklist (before any verification claim)

1. Content filter activates on a personally owned Mac without supervision (Q1).
2. Hostname coverage per browser on macOS 26 (Safari, Firefox, Chrome, Edge).
3. DNS proxy answers blocked names with NXDOMAIN and forwards allowed names.
4. Standard-account attempts to disable the filter in System Settings.
5. Daemon `NSWorkspace` termination of a prohibited app.
6. Restart, logout and FileVault recovery of a strict session.
7. Wall-clock changes while booted and while off.
8. Idle/active memory, CPU and battery of daemon, app and extensions on a
   MacBook Air M2 (8 GB).
