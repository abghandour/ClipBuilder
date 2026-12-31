#!/bin/bash
# Build the code as it is now and open the app. Closes the debug copy that is
# open first; an installed Clip Builder is left alone.
#
#   ./launch.sh
set -euo pipefail
cd "$(dirname "$0")"

debug_pids() { pgrep -f "$PWD/build-debug/Build/Products/Debug/Clip Builder.app/Contents/MacOS/" || true; }

PIDS=$(debug_pids)
if [ -n "$PIDS" ]; then
    echo "Closing the open debug app…"
    # A normal Quit, so the app saves and can still ask about running work.
    for PID in $PIDS; do
        osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($PID).terminate" >/dev/null
    done
    for _ in $(seq 1 30); do
        [ -z "$(debug_pids)" ] && break
        sleep 0.5
    done
    if [ -n "$(debug_pids)" ]; then
        echo "The app did not close. Close its open window or finish its running work, then try again." >&2
        exit 1
    fi
fi

echo "Building… (the first build takes a few minutes)"
scripts/run_debug.sh
echo "Clip Builder is open."
