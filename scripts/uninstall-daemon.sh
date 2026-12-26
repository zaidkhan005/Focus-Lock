#!/usr/bin/env bash
# Stops and removes the FOCUS LOCK LaunchDaemon on macOS.
#
# NOT YET RUN ON A MAC (see TASKS.md). Run with administrator rights:
#   sudo scripts/uninstall-daemon.sh            # keep local data
#   sudo scripts/uninstall-daemon.sh --purge    # also delete local data and logs
#
# Order matters: deactivate the system extensions BEFORE removing the daemon.
# An enabled content filter without a daemon fails closed (no non-loopback
# internet), which is intentional. This script prints the extension removal
# commands; it does not remove system extensions.
set -euo pipefail

PURGE=0
if [[ "${1:-}" == "--purge" ]]; then
    PURGE=1
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: this script runs only on macOS." >&2
    exit 1
fi
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "error: run this script as administrator (sudo scripts/uninstall-daemon.sh)." >&2
    exit 1
fi

echo "Stopping and removing com.focuslock.daemon"
launchctl bootout system/com.focuslock.daemon 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.focuslock.daemon.plist
rm -f "/Library/Application Support/FocusLock/FocusLockDaemon"
rm -rf "/Library/Application Support/FocusLock/FocusLockDaemon.app"

if [[ "$PURGE" -eq 1 ]]; then
    echo "Deleting local data, database, policy file, logs and logs directory (--purge)."
    rm -rf "/Library/Application Support/FocusLock"
    rm -rf "/Library/Logs/FocusLock"
else
    echo "Local data kept in /Library/Application Support/FocusLock and /Library/Logs/FocusLock."
    echo "Run with --purge to delete it."
fi

echo
echo "Remaining steps (manual, because system extensions are managed by macOS):"
echo "  1. Quit FOCUS LOCK.app."
echo "  2. Remove the extensions as administrator (replace TEAMID with your Team ID):"
echo "       systemextensionsctl uninstall TEAMID com.focuslock.app.filter"
echo "       systemextensionsctl uninstall TEAMID com.focuslock.app.dnsproxy"
echo "     If the extensions are still enabled, remove FOCUS LOCK in System Settings →"
echo "     General → Login Items & Extensions and approve the removal."
echo "  3. Remove /Applications/FOCUS LOCK.app."
echo "  4. Restart the Mac if a filter configuration stays active."
echo
echo "Do not run this with an active strict session unless you are the administrator"
echo "and intend to use the documented administrator override. The action is visible:"
echo "removing the daemon releases enforcement."
