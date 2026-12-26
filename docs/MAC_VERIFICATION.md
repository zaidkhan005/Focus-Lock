# How to run FOCUS LOCK on a Mac and verify it

Status: **run-book written from the design.** None of it has been run on a
Mac yet (no macOS host and no Apple Developer account in the build
environment). Run the steps in order, and write the real results into
`DEVELOPMENT_LOG.md` and `THREAT_MODEL.md`. Change a status from "Blocked" or
"Implemented" to "Verified" only after the step passed on a Mac.

## 0. What you need

- A Mac you own (or can erase) with macOS 13 or later. Two accounts help:
  a standard daily account and a separate administrator account
  (needed to test Maximum Lock and the bypass rows).
- Xcode command line tools: `xcode-select --install`.
- Swift 6.1 toolchain (check with `swift --version`). Use the toolchain that
  matches the project (Swift 6.1).
- A paid Apple Developer account for the full test:
  - a **Developer ID Application** certificate;
  - Developer ID provisioning profiles with the **Network Extension**
    capability for `com.focuslock.app`, `com.focuslock.app.filter` and
    `com.focuslock.app.dnsproxy`;
  - optional: an Apple-granted **Endpoint Security** entitlement
    (`com.apple.developer.endpoint-security.client`) and its profile, for
    launch prevention. Request it from Apple; it can take days or be refused.
    Without it, launch prevention stays inactive and the daemon keeps
    polling + termination (health shows Application control as "degraded").
- No paid account? You can still run the Linux core tests and `focuslock-cli`
  on any Mac. The system extensions will not load without the Network
  Extension entitlements, so steps 4–9 need the paid account.

## 1. Build and run the core tests (no Apple account needed)

```sh
git clone <your fork or this repository> focus-lock
cd focus-lock
swift build
swift test
./.build/debug/focuslock-cli --db /tmp/focuslock-test.sqlite profile list
```

Record the test count and result. These tests use a simulated clock; they
do not need a Mac and are not a hardware test.

## 2. Package and sign the app (and optionally the daemon)

```sh
export TEAM_ID=YOURTEAMID
export SIGNING_IDENTITY="Developer ID Application: YOUR NAME ($TEAM_ID)"
export APP_PROFILE=/path/com.focuslock.app.provisionprofile
export FILTER_PROFILE=/path/com.focuslock.app.filter.provisionprofile
export DNS_PROXY_PROFILE=/path/com.focuslock.app.dnsproxy.provisionprofile
export NOTARY_PROFILE=your-notary-keychain-profile   # optional but recommended
scripts/package-macos.sh
```

For Endpoint Security launch prevention, also set:

```sh
export ES_ENABLED=1
export DAEMON_PROFILE=/path/com.focuslock.daemon.provisionprofile
```

This adds `dist/FocusLockDaemon.app` signed with
`Platforms/macOS/Config/Daemon.entitlements`.

Check the output with `scripts/verify-release.sh "dist/FOCUS LOCK.app"` (set
`EXPECTED_TEAM_ID=$TEAM_ID`) and compare the SHA-256 of the release archive
with the published checksum.

## 3. Install the app and the daemon

```sh
sudo ditto "dist/FOCUS LOCK.app" "/Applications/FOCUS LOCK.app"
sudo scripts/install-daemon.sh                         # plain daemon binary
# or, with ES_ENABLED=1:
sudo scripts/install-daemon.sh "dist/FocusLockDaemon.app"
```

Confirm the daemon runs: `sudo launchctl print system/com.focuslock.daemon`
and `tail -n 30 /Library/Logs/FocusLock/daemon.log`.

## 4. First-run setup and extension approval

Open `/Applications/FOCUS LOCK.app`. The wizard opens. Press **Install and
enable extensions…**, approve both system extensions in System Settings →
General → Login Items & Extensions (or Privacy & Security), return, press
**Check again**. Confirm with `systemextensionsctl list`. Finish the wizard;
the last page shows the daemon's enforcement health.

## 5. Functional checks (record pass/fail for each)

1. Create a profile with one blocked website and a strict session of a few
   minutes; start it. Open the site in Safari, Chrome, Firefox and Edge.
2. DNS proxy: check that a blocked name returns NXDOMAIN and an allowed name
   resolves (`dig @127.0.0.1` is not used; the proxy is the system DNS proxy,
   so use `dig blocked.example` and read the daemon log).
3. Application allowlist: add a prohibited app, start a session, open the
   app. Finder, the Dock, the menu bar and the login window must keep working
   the whole time (the daemon and Endpoint Security never target shell or
   login processes). With polling it starts and is then terminated; with Endpoint
   Security, the launch is denied and the daemon log says `launch prevented`.
   In Diagnostics, Application control must say "Launch prevention
   (Endpoint Security) and termination … are active" only when the
   entitlement really worked.
4. Local block page: while the daemon runs, open
   `http://127.0.0.1:47800/blocked?host=example.com` in a browser. You must
   see the page with the host, the reason and the local-only notice. In the
   app, Dashboard → **Why is a site blocked?…** → **Open local block page**
   must open the same page. `curl -i http://127.0.0.1:47800/` must return
   HTTP 200 with `Content-Security-Policy`; `POST` must return 405. The
   server must not be reachable from another device on the LAN.
5. Break notifications: enable "Show break reminders as macOS notifications"
   in the profile, set break reminders, allow notifications when macOS asks.
   Start a session; reminders must appear as banners every interval and stop
   when the session ends. They must never unlock a site or end the session.
6. Strict session: try to stop, pause, shorten, switch profile, edit the
   profile, start a new session; all must be refused. Quit the app, log out,
   restart the Mac; the session must continue. Change the clock backwards
   while booted; the session must not shorten.
7. Emergency recovery: Diagnostics → Emergency recovery, needs an
   administrator password, writes a log entry. Check the log.
8. Export: Logs → Export CSV / Export JSON; Curiosity Inbox → Export CSV /
   Export JSON. Files must be written locally with no network traffic.
9. Manual update: keep the previous signed build in `/Applications`, download
   the newer signed build in a browser, open **FOCUS LOCK → Install Update
   from File…**, select the `.zip`, `.dmg` or `.app`. The sheet must show the
   verified version; **Install update** must be refused during a strict
   session and must work after the session ends. Try a bundle signed by a
   different Team ID or a modified bundle; it must be rejected.

Useful commands while testing:

```sh
tail -f /Library/Logs/FocusLock/daemon.log
tail -n 50 "/Library/Application Support/FocusLock/decisions.log"
lsof -nP -iTCP:47800 -sTCP:LISTEN        # must show 127.0.0.1:47800 only
```

## 6. Bypass checks (standard account unless noted)

- Try to disable the content filter or DNS proxy in System Settings.
- Try to quit or unload the daemon without administrator rights.
- Try to delete or edit `/Library/Application Support/FocusLock/` files.
- Turn off Wi-Fi: allowed sites fail, blocked sites stay blocked; FOCUS LOCK
  must make no network request itself.
- Check with a network monitor (Little Snitch, `nettop`, `tcpdump` on
  loopback) that the app, daemon and extensions send no data except allowed
  DNS queries from the DNS proxy.
- Note administrator overrides from THREAT_MODEL.md (stop the daemon, remove
  extensions, edit the clock while off, edit the database with root).

## 7. Performance measurements (MacBook Air M2, 8 GB)

Measure and record with numbers, not impressions:

- Idle memory: `ps -o rss= -p $(pgrep -x FocusLockDaemon)` and the app,
  before, during and after a session.
- CPU: `top -l 60 -s 1 -stats pid,command,cpu | grep -E "FocusLock|PID"`
  (average) while idle and while loading 10 allowed sites.
- DNS latency: `dig allowed.example` with the DNS proxy on, versus off.
- Battery: macOS Battery pane energy impact over a 30-minute session, or
  `pmset -g log` before/after.
- Block page: `curl -s -o /dev/null -w '%{time_total}\n' http://127.0.0.1:47800/blocked?host=example.com`.

## 8. Record the results

- `DEVELOPMENT_LOG.md`: date, Mac model, macOS version, commit, commands,
  what passed or failed, log excerpts for failures.
- `THREAT_MODEL.md`: change each row from "not tested" to the result you saw.
- `TASKS.md`: update statuses with the run date and evidence.
- Do not write "Verified" for any row you did not run on a Mac.

## 9. Clean up

```sh
sudo scripts/uninstall-daemon.sh            # add --purge to delete local data
systemextensionsctl uninstall TEAMID com.focuslock.app.filter
systemextensionsctl uninstall TEAMID com.focuslock.app.dnsproxy
```

Then remove `/Applications/FOCUS LOCK.app`, and remove any enabled filter or
DNS proxy configuration in System Settings if macOS still lists it.
