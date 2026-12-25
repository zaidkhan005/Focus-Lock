# Uninstalling FOCUS LOCK

Status: **manual procedure, not yet run on a Mac.**

Uninstalling needs administrator rights. This is the documented administrator
override; FOCUS LOCK has no hidden persistence and no self-reinstall.

Order matters:

1. **Quit FOCUS LOCK.app.**
2. **Stop and remove the daemon:**
   ```sh
   sudo scripts/uninstall-daemon.sh           # keeps local data and logs
   sudo scripts/uninstall-daemon.sh --purge   # also deletes local data and logs
   ```
3. **Remove the system extensions** (replace `TEAMID` with the Team ID of the
   signed build):
   ```sh
   systemextensionsctl uninstall TEAMID com.focuslock.app.filter
   systemextensionsctl uninstall TEAMID com.focuslock.app.dnsproxy
   ```
   If macOS says they are still enabled, remove FOCUS LOCK in System Settings →
   General → Login Items & Extensions and approve the removal, or use the app
   (Setup → extensions, deactivation path in `ExtensionActivationController`).
   You can also simply remove the app and approve the extension-removal
   prompt on the next launch of another app that uses extensions; the
   `systemextensionsctl` command above is the direct route.
4. **Remove the app:** `sudo rm -rf "/Applications/FOCUS LOCK.app"`.
5. **Restart the Mac** if a filter configuration stays active.

Do not remove the daemon before the extensions: an enabled content filter or
DNS proxy without a daemon fails closed (no non-loopback internet) until the
extensions are removed or the daemon is reinstalled.

## What is left behind

| Path | Content | Removed by |
| --- | --- | --- |
| `/Library/Application Support/FocusLock/` | SQLite database, active policy file, decision log, heartbeats | `--purge` or `rm -rf` |
| `/Library/Logs/FocusLock/` | daemon log | `--purge` or `rm -rf` |
| `/Library/LaunchDaemons/com.focuslock.daemon.plist` | LaunchDaemon definition | `uninstall-daemon.sh` |
| `/Applications/FOCUS LOCK.app` | app bundle with embedded extensions | step 4 |
| `~/Library/Preferences/com.focuslock.app.plist` | only the "setup completed" flag | `defaults delete com.focuslock.app` |

There are no accounts, cloud copies or remote data to delete.
