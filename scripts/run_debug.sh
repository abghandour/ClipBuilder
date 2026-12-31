#!/bin/bash
# Build the Debug app, sign it with this Mac's Apple Development certificate
# and open it. An ad-hoc signature changes with every build, so macOS takes
# each one for a new app and asks again for the Documents folder and every
# keychain item. A certificate keeps "Always Allow" across builds.
#
#   scripts/run_debug.sh            build, sign, open
#   scripts/run_debug.sh --no-open  build and sign only
#
# Local use only: releases go through scripts/release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP="build-debug/Build/Products/Debug/Clip Builder.app"
LOG="build-debug/xcodebuild.log"
mkdir -p build-debug

if pgrep -f "$PWD/$APP/Contents/MacOS/" >/dev/null; then
    echo "The debug app is open. Quit it first." >&2
    exit 1
fi

if ! xcodebuild -project "Clip Builder.xcodeproj" -scheme MyApp -configuration Debug \
    -derivedDataPath build-debug CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM="" PROVISIONING_PROFILE_SPECIFIER="" build-for-testing >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | sort -u >&2 || tail -20 "$LOG" >&2
    exit 1
fi

IDENTITY=$(security find-identity -v -p codesigning | grep "Apple Development" | grep -v REVOKED | awk 'NR==1{print $2}' || true)
if [ -z "$IDENTITY" ]; then
    echo "No Apple Development certificate: left ad-hoc signed, macOS will ask for access again." >&2
else
    ENTITLEMENTS=$(mktemp)
    trap 'rm -f "$ENTITLEMENTS"' EXIT
    codesign -d --entitlements "$ENTITLEMENTS" --xml "$APP" 2>/dev/null
    find "$APP/Contents/MacOS" -name "*.dylib" -print0 \
        | xargs -0 -n1 codesign -f -s "$IDENTITY" --timestamp=none 2>/dev/null
    codesign -f -s "$IDENTITY" --timestamp=none --entitlements "$ENTITLEMENTS" "$APP" 2>/dev/null
    codesign --verify --strict "$APP"
    echo "Signed: $(codesign -dv "$APP" 2>&1 | grep TeamIdentifier)"
fi

# -n: an installed Clip Builder has the same bundle id and would come forward instead.
[ "${1:-}" = "--no-open" ] || open -n "$APP"
