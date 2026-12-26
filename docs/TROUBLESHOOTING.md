# Troubleshooting

Status: **written from the design; none of these steps has been verified on a
Mac yet.** Use them as a checklist, and record real results in
DEVELOPMENT_LOG.md.

## The app says "The enforcement service is not reachable"

- Check the daemon: `sudo launchctl print system/com.focuslock.daemon`.
- Check the log: `tail -n 50 /Library/Logs/FocusLock/daemon.log`.
- `Daemon has no code-signing Team ID. XPC connections will be refused;` means
  the installed daemon is unsigned or ad-hoc signed. The daemon refuses every
  XPC caller instead of accepting unverified ones. Sign the daemon with the
  project's Developer ID (same Team ID as the app) and reinstall it with
  `sudo scripts/install-daemon.sh`.
- `rejected an XPC connection` means the app's signature does not satisfy the
  daemon's requirement (`com.focuslock.app`, same Team ID). Rebuild and sign
  the app and daemon with one Team ID.
- For local development only, the daemon accepts the variable
  `FOCUSLOCK_XPC_ALLOW_ANY=1` to skip the signature check. Do not ship or keep
  that setting on a real installation.

## Health shows "Partially enforced" or "Not enforced"

Read the component list; each item names the missing part.

- **Content filter / DNS proxy unavailable**: the extension is not approved or
  not running. Open the wizard → **Install and enable extensions…**, approve in
  System Settings, press **Check again**. Confirm with
  `systemextensionsctl list`.
- **Heartbeat file is unreadable / process is not running / last heartbeat
  was N seconds ago**: the extension is not alive or cannot write to
  `/Library/Application Support/FocusLock/`. The directory must be root-owned
  with mode 0755 so the extensions can read the policy file and write
  heartbeats. Reinstall the daemon to recreate it.
- **Deadline recovery unavailable**: the saved session state is damaged. The
  app says so on the Dashboard. FOCUS LOCK fails closed; use administrator
  emergency recovery from **Diagnostics**.
- **Account check degraded**: Maximum Lock needs a standard daily account and
  a separate administrator account. This is informational for Standard Strict.
- **Application control degraded**: launch prevention is not active. It needs
  the Apple-granted Endpoint Security entitlement and a daemon bundle signed
  with `Platforms/macOS/Config/Daemon.entitlements` and its provisioning
  profile (see BUILDING_MACOS.md). Prohibited apps are still terminated after
  launch. The daemon log says why the Endpoint Security client did not start
  (`es_new_client: missing Endpoint Security entitlement`, `not permitted`, …).
- **Application control ok**: the Endpoint Security client really started and
  subscribed to launch events; prohibited app launches are denied.

## The system extension request fails

- The app must be in `/Applications` and embed both extensions under
  `Contents/Library/SystemExtensions`.
- The app and extensions must be signed with the Network Extension
  entitlements in `Platforms/macOS/Config/` and matching Developer ID
  provisioning profiles.
- Check the module names in `Filter-Info.plist` and `DNSProxy-Info.plist`
  (`NSExtensionPrincipalClass` is `FocusLockFilter.FilterDataProvider` and
  `FocusLockDNSProxy.DNSProxyProvider`).
- After an update, macOS may ask you to restart; the wizard reports
  "Installed; restart required to finish".

## A site I allowed does not load

- Exact hosts only match themselves. `example.com` does not allow
  `www.example.com`; add `*.example.com` or the exact host.
- HTTPS page paths are not inspected; blocking is per host.
- Chromium-based browsers often connect by IP address, so the content filter
  may see no hostname and deny the flow. The DNS proxy helps when the query
  passes through it. Check the log entry: "hostname could not be identified".
- After the session, the daemon lists pending dependency suggestions. Open
  **Dependencies** in the app (or use the CLI: `dependency list`,
  `dependency approve ID`) and approve only domains you recognise. Approval
  is refused during a strict session and adds an exact allow rule to the
  profile. Rejecting is allowed at any time.
- Without internet, allowed websites cannot load. Local files still open.

## The session cannot be stopped

That is the product. A strict session cannot be stopped, paused or shortened
before its deadline. Closing the app, logging out or restarting does not end
it. The only early exit is **Diagnostics → Emergency recovery**, which needs
administrator approval and is logged with a reason. The documented
administrator overrides (stopping the daemon, removing the extensions,
changing the clock while off) are listed in THREAT_MODEL.md.

## Break reminders do not show as notifications

- The profile must have **Show break reminders as macOS notifications** on
  and a break mode other than off. Existing sessions keep the profile as it
  was when they started.
- Allow notifications for FOCUS LOCK in System Settings → Notifications. If
  permission was denied, the app cannot show reminders; it still shows the
  next reminder in the FOCUS LOCK window.
- Notifications are local (scheduled by the app on this Mac). They never
  unlock anything and stop when the session ends.

## The local block page does not open

- It is served by the daemon on the loopback interface only:
  `http://127.0.0.1:47800/blocked?host=example.com`. Check the daemon:
  `tail -n 50 /Library/Logs/FocusLock/daemon.log` for `local block page`.
- `lsof -nP -iTCP:47800 -sTCP:LISTEN` must show `127.0.0.1:47800`. If another
  program holds the port, the server logs `local block page failed`.
- The content filter drops blocked connections without changing the traffic
  (macOS cannot inject a page into filtered connections). WebKit browsers can
  show the system block page; other browsers show a connection error. The
  local block page is a separate read-only page you open yourself.

## The update is refused

- The app and the daemon accept only a newer bundle signed by the same
  Developer ID Team ID as the installed app, with both system extensions
  signed by that Team ID. Unsigned or ad-hoc builds cannot be updated in the
  app; follow docs/UPDATES.md manually.
- Updates are refused while a strict session is active or the session state
  is damaged. Finish (or recover) the session first.
- The daemon is not replaced by the updater. Run `sudo scripts/install-daemon.sh`
  when the release notes list daemon changes.

## Export and backup

- Logs: in the app, open **Logs** and press **Export CSV** or **Export JSON**.
  The daemon builds the full export and the app asks where to save it.
  Alternative: `focuslock-cli --db PATH logs export csv|json --out FILE` (run
  as root for the installed database).
- Curiosity inbox: in the app, open **Curiosity Inbox** and press
  **Export CSV** or **Export JSON**. Alternative: `focuslock-cli --db PATH
  curiosity export csv|json --out FILE`.
- Profiles: `focuslock-cli --db PATH profile list` shows ids; copying the
  SQLite database under `/Library/Application Support/FocusLock/` as root
  backs up everything, including session state.

## macOS platform layer has never been run

If the daemon, extensions or UI behave differently from this page, that is
expected for an early-alpha build. Record the version, steps and log lines in
DEVELOPMENT_LOG.md and update TASKS.md.
