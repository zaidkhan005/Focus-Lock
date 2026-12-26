#!/usr/bin/env bash
# Installs and starts the root FOCUS LOCK LaunchDaemon on macOS.
#
# NOT YET RUN ON A MAC (see TASKS.md). Run with administrator rights:
#   sudo scripts/install-daemon.sh
#
# The daemon binary must be signed with the project's Developer ID together
# with the app. An unsigned or ad-hoc daemon refuses XPC connections (fail
# closed); the enforcement loop still runs. The script never adds the
# development override FOCUSLOCK_XPC_ALLOW_ANY to the LaunchDaemon plist.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: this script runs only on macOS." >&2
    exit 1
fi
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "error: run this script as administrator (sudo scripts/install-daemon.sh)." >&2
    exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DAEMON_SRC="${1:-$ROOT/.build/release/FocusLockDaemon}"
DAEMON_DIR="/Library/Application Support/FocusLock"
PLIST_SRC="$ROOT/Platforms/macOS/Config/com.focuslock.daemon.plist"
PLIST_DST="/Library/LaunchDaemons/com.focuslock.daemon.plist"

# DAEMON_SRC may be a daemon bundle (dist/FocusLockDaemon.app, used with the
# Endpoint Security entitlement) or a plain binary (.build/release/FocusLockDaemon).
IS_BUNDLE=0
if [[ -d "$DAEMON_SRC" && "${DAEMON_SRC##*.}" == "app" ]]; then
    IS_BUNDLE=1
    if [[ ! -x "$DAEMON_SRC/Contents/MacOS/FocusLockDaemon" ]]; then
        echo "error: daemon bundle has no executable at $DAEMON_SRC/Contents/MacOS/FocusLockDaemon" >&2
        exit 1
    fi
elif [[ ! -f "$DAEMON_SRC" ]]; then
    echo "error: daemon binary not found at $DAEMON_SRC" >&2
    echo "Build it first on macOS with: swift build -c release" >&2
    exit 1
fi
if [[ ! -f "$PLIST_SRC" ]]; then
    echo "error: LaunchDaemon plist not found at $PLIST_SRC" >&2
    exit 1
fi
if [[ ! -d "/Applications/FOCUS LOCK.app" ]]; then
    echo "warning: /Applications/FOCUS LOCK.app is not installed yet."
    echo "         The daemon runs anyway, but the app is needed to approve the system extensions."
fi

# Signature check. NSXPCListener.setConnectionCodeSigningRequirement uses the
# daemon's Team ID; an unsigned daemon has none.
TEAM_LINE="$(codesign -dvv "$DAEMON_SRC" 2>&1 | grep '^TeamIdentifier=' || true)"
if [[ -z "$TEAM_LINE" || "$TEAM_LINE" == "TeamIdentifier=not set" ]]; then
    echo "warning: $DAEMON_SRC has no Developer ID Team ID."
    echo "         XPC connections from the app will be refused (fail closed)."
    echo "         Sign the daemon with the project's Developer ID before installing."
else
    echo "Daemon signature: $TEAM_LINE"
fi

echo "Installing directories under /Library/Application Support/FocusLock and /Library/Logs/FocusLock"
install -d -m 0755 -o root -g wheel "$DAEMON_DIR"
install -d -m 0755 -o root -g wheel "/Library/Logs/FocusLock"

if [[ "$IS_BUNDLE" -eq 1 ]]; then
    echo "Installing daemon bundle to $DAEMON_DIR/FocusLockDaemon.app"
    rm -rf "$DAEMON_DIR/FocusLockDaemon.app" "$DAEMON_DIR/FocusLockDaemon"
    /usr/bin/ditto "$DAEMON_SRC" "$DAEMON_DIR/FocusLockDaemon.app"
    chown -R root:wheel "$DAEMON_DIR/FocusLockDaemon.app"
    PROG_PATH="$DAEMON_DIR/FocusLockDaemon.app/Contents/MacOS/FocusLockDaemon"
else
    echo "Installing daemon binary to $DAEMON_DIR/FocusLockDaemon"
    rm -rf "$DAEMON_DIR/FocusLockDaemon.app"
    install -m 0755 -o root -g wheel "$DAEMON_SRC" "$DAEMON_DIR/FocusLockDaemon"
    PROG_PATH="$DAEMON_DIR/FocusLockDaemon"
fi

echo "Installing LaunchDaemon plist to $PLIST_DST"
# The checked-in plist points at the plain binary; rewrite the ProgramArguments
# path when the daemon bundle is installed.
/usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $PROG_PATH" "$PLIST_SRC" >/dev/null 2>&1 || true
if [[ "$(/usr/libexec/PlistBuddy -c "Print :ProgramArguments:0" "$PLIST_SRC" 2>/dev/null || true)" != "$PROG_PATH" ]]; then
    sed "s#<string>/Library/Application Support/FocusLock/FocusLockDaemon</string>#<string>$PROG_PATH</string>#" "$PLIST_SRC" > "$PLIST_DST"
    chmod 0644 "$PLIST_DST"
    chown root:wheel "$PLIST_DST"
else
    install -m 0644 -o root -g wheel "$PLIST_SRC" "$PLIST_DST"
fi

# Replacing an existing job: boot out first (ignore "not loaded").
launchctl bootout system/com.focuslock.daemon 2>/dev/null || true
launchctl bootstrap system "$PLIST_DST"
launchctl enable system/com.focuslock.daemon 2>/dev/null || true

if launchctl print system/com.focuslock.daemon >/dev/null 2>&1; then
    echo "FOCUS LOCK daemon is loaded and kept alive by launchd."
else
    echo "error: launchd did not load com.focuslock.daemon. Check /Library/Logs/FocusLock/daemon.log." >&2
    exit 1
fi

echo "Daemon log: /Library/Logs/FocusLock/daemon.log"
echo "Next steps: install FOCUS LOCK.app in /Applications and run the Setup Wizard."
