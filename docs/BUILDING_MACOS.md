# Building and packaging on macOS

Status: **manual, untested procedure.** The macOS targets were written on a
Linux host and have never been compiled. Expect to fix compile errors and
adjust APIs on the first macOS build. Do not treat this page as verified
instructions until DEVELOPMENT_LOG.md records a successful run.

Requirements:

- macOS 13 or later (macOS 15+ for the Login Items & Extensions approval UI).
- Xcode command line tools and a Swift 6.1 toolchain (`swift --version`).
- A paid Apple Developer account with a **Developer ID Application**
  certificate, and Developer ID provisioning profiles for the app and both
  system extensions with the Network Extension capability. Replace
  `TEAMID` everywhere below.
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

If the macOS targets fail to compile (expected on the first attempt), fix the
sources under `Platforms/macOS/` and record the fixes in DEVELOPMENT_LOG.md.
The working cross-platform core is unaffected.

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

## 4. Install the daemon and files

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
database, the policy file and the decision log in
`/Library/Application Support/FocusLock/` (root-owned, 0700 directory, policy
file 0644).

## 5. Approve the system extensions (administrator)

The app does **not yet** request activation. Until the activation flow is
implemented (TASKS.md M3), the extensions must be activated from a small
helper or an Xcode debug session calling `OSSystemExtensionRequest` for
`com.focuslock.app.filter` and `com.focuslock.app.dnsproxy`, then creating and
saving the filter configuration with `NEFilterManager.shared()` and the DNS
proxy configuration with `NEDNSProxyManager.shared()`.

After activation:

1. Approve the extensions in System Settings → General → Login Items &
   Extensions (macOS 15+) or Privacy & Security (older).
2. Confirm with `systemextensionsctl list`.
3. Check the daemon log: `tail -f /Library/Logs/FocusLock/daemon.log`.
4. Open the app. The Diagnostics and Dashboard health panel must show real
   states. "Fully enforced" is only shown when the daemon, content filter, DNS
   proxy and deadline recovery all report `ok`.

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
