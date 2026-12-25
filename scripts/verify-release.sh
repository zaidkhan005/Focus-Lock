#!/usr/bin/env bash
# Verifies the integrity and origin of a downloaded FOCUS LOCK build.
#
# NOT YET RUN ON A MAC. On a Mac, run:
#   scripts/verify-release.sh "/Applications/FOCUS LOCK.app"
#
# Checks:
#   1. The app bundle's code signature is valid and strict (codesign).
#   2. Gatekeeper accepts the app for execution (spctl).
#   3. The Team ID of the app matches EXPECTED_TEAM_ID when set.
#   4. The system extensions embedded in the app have the same Team ID.
#
# FOCUS LOCK has no auto-update. Updates are manual downloads, and this
# script is the integrity check that goes with them.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: this script runs only on macOS." >&2
    exit 1
fi

APP="${1:-/Applications/FOCUS LOCK.app}"
if [[ ! -d "$APP" ]]; then
    echo "error: app bundle not found: $APP" >&2
    exit 1
fi

echo "1. Verifying code signature of $APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "2. Checking Gatekeeper assessment"
spctl --assess --type execute --verbose=4 "$APP"

TEAM_LINE="$(codesign -dvv "$APP" 2>&1 | grep '^TeamIdentifier=' || true)"
APP_TEAM="${TEAM_LINE#TeamIdentifier=}"
if [[ -z "$APP_TEAM" || "$APP_TEAM" == "not set" ]]; then
    echo "error: app has no signing Team ID." >&2
    exit 1
fi
echo "3. App Team ID: $APP_TEAM"

if [[ -n "${EXPECTED_TEAM_ID:-}" && "$APP_TEAM" != "$EXPECTED_TEAM_ID" ]]; then
    echo "error: Team ID does not match EXPECTED_TEAM_ID ($EXPECTED_TEAM_ID)." >&2
    exit 1
fi

echo "4. Checking embedded system extensions"
EXT_DIR="$APP/Contents/Library/SystemExtensions"
if [[ ! -d "$EXT_DIR" ]]; then
    echo "error: embedded system extensions are missing." >&2
    exit 1
fi
for ext in "$EXT_DIR"/*.systemextension; do
    [[ -d "$ext" ]] || continue
    codesign --verify --strict --verbose=2 "$ext"
    EXT_TEAM_LINE="$(codesign -dvv "$ext" 2>&1 | grep '^TeamIdentifier=' || true)"
    EXT_TEAM="${EXT_TEAM_LINE#TeamIdentifier=}"
    if [[ "$EXT_TEAM" != "$APP_TEAM" ]]; then
        echo "error: $(basename "$ext") Team ID ($EXT_TEAM) differs from the app Team ID ($APP_TEAM)." >&2
        exit 1
    fi
    echo "   OK: $(basename "$ext") signed by Team ID $EXT_TEAM"
done

echo "All checks passed."
