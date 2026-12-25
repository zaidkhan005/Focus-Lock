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
- **Application control degraded**: this is expected. Launch prevention needs
  the Apple-granted Endpoint Security entitlement; prohibited apps are
  terminated after launch.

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

## Break reminders do not show outside the app

Break reminders appear in the FOCUS LOCK window (Dashboard) only. They never
unlock anything. System notifications are not implemented.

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
