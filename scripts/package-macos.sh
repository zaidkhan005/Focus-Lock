#!/usr/bin/env bash
# Assembles and signs dist/FOCUS LOCK.app from the SwiftPM release build.
#
# NOT YET RUN ON A MAC. This script encodes the manual steps in
# docs/BUILDING_MACOS.md; verify it on a Mac before you trust it.
#
# Required environment variables:
#   TEAM_ID             Apple Developer Team ID (10 characters)
#   SIGNING_IDENTITY    e.g. "Developer ID Application: NAME (TEAMID)"
#   APP_PROFILE         path to the Developer ID provisioning profile for com.focuslock.app
#   FILTER_PROFILE      path to the profile for com.focuslock.app.filter
#   DNS_PROXY_PROFILE   path to the profile for com.focuslock.app.dnsproxy
#
# Optional:
#   SKIP_BUILD=1        do not run `swift build -c release`
#   NOTARY_PROFILE      keychain profile name for `xcrun notarytool submit --keychain-profile`
#   DIST=dist           output directory
#
# Endpoint Security launch prevention (optional, Apple-granted):
#   ES_ENABLED=1        build dist/FocusLockDaemon.app with the restricted
#                       entitlement com.apple.developer.endpoint-security.client
#   DAEMON_PROFILE      path to the Developer ID provisioning profile for
#                       the Endpoint Security entitlement (needed with ES_ENABLED=1)
# Without ES_ENABLED=1 the daemon is signed without that entitlement and
# reports launch prevention as inactive (polling + termination still run).
#
# Notarization is attempted only when NOTARY_PROFILE is set. Without it the
# app is signed but not notarized; Gatekeeper will warn on other Macs.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: this script runs only on macOS." >&2
    exit 1
fi

: "${TEAM_ID:?Set TEAM_ID to your Apple Developer Team ID.}"
: "${SIGNING_IDENTITY:?Set SIGNING_IDENTITY, for example: Developer ID Application: NAME (TEAMID).}"
: "${APP_PROFILE:?Set APP_PROFILE to the provisioning profile path for com.focuslock.app.}"
: "${FILTER_PROFILE:?Set FILTER_PROFILE to the provisioning profile path for com.focuslock.app.filter.}"
: "${DNS_PROXY_PROFILE:?Set DNS_PROXY_PROFILE to the provisioning profile path for com.focuslock.app.dnsproxy.}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

for profile in "$APP_PROFILE" "$FILTER_PROFILE" "$DNS_PROXY_PROFILE"; do
    if [[ ! -f "$profile" ]]; then
        echo "error: provisioning profile not found: $profile" >&2
        exit 1
    fi
done

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
    echo "Building release binaries with SwiftPM"
    swift build -c release
fi

BUILD_DIR=".build/release"
DIST="${DIST:-dist}"
APP="$DIST/FOCUS LOCK.app"
FILTER_EXT="$APP/Contents/Library/SystemExtensions/com.focuslock.app.filter.systemextension"
DNS_EXT="$APP/Contents/Library/SystemExtensions/com.focuslock.app.dnsproxy.systemextension"

for binary in FocusLockApp FocusLockDaemon FocusLockFilter FocusLockDNSProxy; do
    if [[ ! -f "$BUILD_DIR/$binary" ]]; then
        echo "error: missing release binary $BUILD_DIR/$binary (run: swift build -c release)" >&2
        exit 1
    fi
done

echo "Assembling bundle under $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$FILTER_EXT/Contents/MacOS" "$DNS_EXT/Contents/MacOS"

install -m 0755 "$BUILD_DIR/FocusLockApp" "$APP/Contents/MacOS/FocusLockApp"
install -m 0644 "Platforms/macOS/Config/App-Info.plist" "$APP/Contents/Info.plist"
install -m 0644 "$APP_PROFILE" "$APP/Contents/embedded.provisionprofile"

install -m 0755 "$BUILD_DIR/FocusLockFilter" "$FILTER_EXT/Contents/MacOS/FocusLockFilter"
install -m 0644 "Platforms/macOS/Config/Filter-Info.plist" "$FILTER_EXT/Contents/Info.plist"
install -m 0644 "$FILTER_PROFILE" "$FILTER_EXT/Contents/embedded.provisionprofile"

install -m 0755 "$BUILD_DIR/FocusLockDNSProxy" "$DNS_EXT/Contents/MacOS/FocusLockDNSProxy"
install -m 0644 "Platforms/macOS/Config/DNSProxy-Info.plist" "$DNS_EXT/Contents/Info.plist"
install -m 0644 "$DNS_PROXY_PROFILE" "$DNS_EXT/Contents/embedded.provisionprofile"

# Daemon bundle. Endpoint Security needs the restricted entitlement, which
# macOS authorizes only through a provisioning profile embedded in an
# app-like bundle. Without ES_ENABLED=1 the daemon is a plain signed binary.
if [[ "${ES_ENABLED:-0}" == "1" ]]; then
    : "${DAEMON_PROFILE:?Set DAEMON_PROFILE to the provisioning profile path that contains com.apple.developer.endpoint-security.client.}"
    if [[ ! -f "$DAEMON_PROFILE" ]]; then
        echo "error: provisioning profile not found: $DAEMON_PROFILE" >&2
        exit 1
    fi
    DAEMON_APP="$DIST/FocusLockDaemon.app"
fi

echo "Signing system extensions, then the app (inside out)"
codesign --force --timestamp --options runtime \
    --entitlements "Platforms/macOS/Config/Filter.entitlements" \
    --sign "$SIGNING_IDENTITY" \
    "$FILTER_EXT"
codesign --force --timestamp --options runtime \
    --entitlements "Platforms/macOS/Config/DNSProxy.entitlements" \
    --sign "$SIGNING_IDENTITY" \
    "$DNS_EXT"
codesign --force --timestamp --options runtime \
    --entitlements "Platforms/macOS/Config/App.entitlements" \
    --sign "$SIGNING_IDENTITY" \
    "$APP"

echo "Verifying signatures"
codesign --verify --deep --strict --verbose=2 "$APP"

# The daemon is installed separately with scripts/install-daemon.sh. Sign it
# with the same identity so its Team ID matches the app for the XPC caller
# check and so the app's updater can verify the app as signed by the daemon's
# Team ID.
if [[ "${ES_ENABLED:-0}" == "1" ]]; then
    echo "Building daemon bundle $DAEMON_APP with the Endpoint Security entitlement"
    rm -rf "$DAEMON_APP"
    mkdir -p "$DAEMON_APP/Contents/MacOS"
    install -m 0755 "$BUILD_DIR/FocusLockDaemon" "$DAEMON_APP/Contents/MacOS/FocusLockDaemon"
    install -m 0644 "Platforms/macOS/Config/Daemon-Info.plist" "$DAEMON_APP/Contents/Info.plist"
    install -m 0644 "$DAEMON_PROFILE" "$DAEMON_APP/Contents/embedded.provisionprofile"
    codesign --force --timestamp --options runtime \
        --entitlements "Platforms/macOS/Config/Daemon.entitlements" \
        --sign "$SIGNING_IDENTITY" \
        "$DAEMON_APP"
    codesign --verify --strict --verbose=2 "$DAEMON_APP"
else
    codesign --force --timestamp --options runtime --sign "$SIGNING_IDENTITY" "$BUILD_DIR/FocusLockDaemon"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    ZIP="$DIST/FocusLock-notarize.zip"
    echo "Notarizing with keychain profile $NOTARY_PROFILE"
    /usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
    rm -f "$ZIP"
else
    echo "NOTARY_PROFILE is not set: the app is signed but not notarized."
fi

echo
echo "Done. Copy \"$APP\" to /Applications, then run: sudo scripts/install-daemon.sh"
if [[ "${ES_ENABLED:-0}" == "1" ]]; then
    echo "The daemon bundle at $DAEMON_APP is signed with the Endpoint Security entitlement."
    echo "Install it with: sudo scripts/install-daemon.sh \"$DAEMON_APP\""
else
    echo "The daemon binary at $BUILD_DIR/FocusLockDaemon is signed and ready for install-daemon.sh."
fi
