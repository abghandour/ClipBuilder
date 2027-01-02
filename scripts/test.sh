#!/bin/zsh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
DERIVED_DATA="${CLIPBUILDER_TEST_DERIVED_DATA:-/private/tmp/clipbuilder-tests}"

#   scripts/test.sh                      everything, in two phases
#   scripts/test.sh --failed             only what did not pass in the last full run
#   scripts/test.sh -only-testing:...    what the arguments say, once
#
# In a full run a test that fails is tried once more on an idle Mac, and both
# phases always run. One that passes the second time is named at the end; one
# that fails twice fails the run. The app under test is stopped after
# CLIPBUILDER_TEST_STALL_MINUTES (15) without a finished test.

# Unit and integration tests. The integration suites disable themselves
# when ffmpeg/ffprobe are not installed, so no -skip-testing here.
# CLIPBUILDER_TEST_WORKERS caps the parallel test workers.
WORKERS=()
if [[ -n "${CLIPBUILDER_TEST_WORKERS:-}" ]]; then
    WORKERS=(-maximum-parallel-testing-workers "$CLIPBUILDER_TEST_WORKERS")
fi

RESULTS="$DERIVED_DATA/Results"
# What did not pass in the last full run; no file when none got to its end.
FAILED_LIST="$RESULTS/failed-tests.txt"
STALL_MINUTES="${CLIPBUILDER_TEST_STALL_MINUTES:-15}"
# More failures than this are one real problem, not a busy Mac.
MOST_RETRIES=20
GUARD=""
trap '[[ -n "$GUARD" ]] && kill "$GUARD" 2>/dev/null; true' EXIT
mkdir -p "$RESULTS"

xcode() {
    xcodebuild \
        -quiet \
        -project "$REPO_ROOT/Clip Builder.xcodeproj" \
        -scheme MyApp \
        -configuration Debug \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED_DATA" \
        CODE_SIGN_IDENTITY=- \
        CLIPBUILDER_ID_SUFFIX=.tests \
        "$@"
}

# Stops the app under test when nothing was printed for too long, and after
# the second time xcodebuild too. Building, with no app open, never counts.
guard() {
    local log="$1" bundle="$2" quiet=0 kills=0 last="" now app
    while sleep "${CLIPBUILDER_TEST_GUARD_SECONDS:-60}"; do
        app="$(pgrep -f "$DERIVED_DATA/Build/Products/Debug/Clip Builder.app/Contents/MacOS/" || true)"
        now="$app $(stat -f %z "$log" 2>/dev/null || true)"
        if [[ -z "$app" || "$now" != "$last" ]]; then quiet=0; last="$now"; continue; fi
        quiet=$((quiet + 1))
        (( quiet < STALL_MINUTES )) && continue
        kills=$((kills + 1))
        echo "warning: no test finished for $STALL_MINUTES minutes; stopping the app. Where it was: $bundle.frozen-$kills.txt" >&2
        sample "${(f)app}" 1 -mayDie -file "$bundle.frozen-$kills.txt" >/dev/null 2>&1 || true
        kill -9 ${(f)app} 2>/dev/null || true
        (( kills > 1 )) && pkill -f -- "-resultBundlePath $bundle" || true
        quiet=0
    done
}

# run_tests <result bundle> <test | test-without-building> [arguments]
run_tests() {
    local bundle="$1" action="$2" code=0
    shift 2
    : > "$bundle.log"
    guard "$bundle.log" "$bundle" &
    GUARD=$!
    xcode "$action" -resultBundlePath "$bundle" "${WORKERS[@]}" "$@" 2>&1 | tee "$bundle.log" || code=$?
    kill "$GUARD" 2>/dev/null || true
    GUARD=""
    return $code
}

# enumerate <file> [arguments]: what those arguments run.
enumerate() {
    local file="$1"
    shift
    rm -f "$file"
    xcode test-without-building "$@" -enumerate-tests -test-enumeration-style flat \
        -test-enumeration-format json -test-enumeration-output-path "$file" >/dev/null 2>&1 && [[ -s "$file" ]]
}

bundle_path() { echo "$RESULTS/$(date +%Y-%m-%d_%H-%M-%S)-$1.xcresult"; }

# The full run launches every test at once and saturates the Mac for its
# first fifteen seconds; the suites below measure wall time (the script
# engine's ten-second budget, the main-thread watchdog) and time out in
# that stampede (Siri dub voices: the Shortcuts runner writes no audio
# under that load; the wizard sheet previews scripts on that budget, and the
# feed seam queue waited 50 of its 60 seconds for a turn; the 8K lip sync clip
# takes seconds alone and hit its three-minute limit twice, and the clips made
# side by side waited out two minutes for an encoder). They run in a second phase on an idle host. A targeted
# run (any argument) is a single phase.
TIMING_SUITES=(ScriptEngineTests ScriptReplayTests ScriptValidationTests ScriptExamplesTests
               BuilderScriptSessionTests MainThreadWatchdogTests SourceScanTests WizardReelBatchTests
               BuilderClaudeClientTests BuilderAgentRunTests ProviderAuthTests AssistantModelTests
               MediaSchedulingTests MCPServerTests SyncMergeTests SiriDubVoicesTests
               WizardSheetModelTests FeedSeamsTests LipSyncLargeSourceTests LipSyncSideBySideTests)
SKIP=()
ONLY=()
for suite in "${TIMING_SUITES[@]}"; do
    SKIP+=(-skip-testing:"ClipBuilderTests/$suite")
    ONLY+=(-only-testing:"ClipBuilderTests/$suite")
done

if [[ "${1:-}" == "--failed" ]]; then
    if [[ ! -f "$FAILED_LIST" ]]; then
        echo "error: no full run got to its end, so there is nothing to continue from. Run scripts/test.sh." >&2
        exit 1
    fi
    if [[ ! -s "$FAILED_LIST" ]]; then echo "Nothing failed in the last full run."; exit 0; fi
    BUNDLE="$(bundle_path failed)"
    xcode build-for-testing
    enumerate "$BUNDLE.tests.json" -only-testing:ClipBuilderTests || { echo "error: could not list the tests" >&2; exit 1; }
    # A test renamed or deleted since cannot pass any more.
    python3 "$REPO_ROOT/scripts/test_results.py" existing "$BUNDLE.tests.json" "$FAILED_LIST" > "$BUNDLE.again.txt"
    if [[ ! -s "$BUNDLE.again.txt" ]]; then
        echo "error: none of the tests that failed exist any more. Run scripts/test.sh." >&2
        exit 1
    fi
    AGAIN=(-only-testing:"${(@f)^$(<"$BUNDLE.again.txt")}")
    run_tests "$BUNDLE" test-without-building "${AGAIN[@]}" || true
    python3 "$REPO_ROOT/scripts/test_results.py" pending "$BUNDLE" --expected "$BUNDLE.again.txt" > "$BUNDLE.pending.txt" \
        || { echo "error: the run left no results" >&2; exit 1; }
    cp "$BUNDLE.pending.txt" "$FAILED_LIST"
    if [[ -s "$FAILED_LIST" ]]; then echo "error: $(wc -l < "$FAILED_LIST" | tr -d ' ') still failing" >&2; exit 1; fi
    echo "Everything that failed last time passes now. This was not a full run."
    exit 0
fi
if (( $# > 0 )); then
    run_tests "$(bundle_path chosen)" test -only-testing:ClipBuilderTests "$@"
    exit 0
fi

# Old results are gigabytes; the last few runs are enough.
find "$RESULTS" -mindepth 1 -maxdepth 1 -name '20*' -mtime +3 -exec rm -rf {} +
rm -f "$FAILED_LIST"
STILL=""
SECOND_TRY=""

# phase <name> <test | test-without-building> [arguments]
phase() {
    local name="$1" action="$2" bundle failed missing
    shift 2
    bundle="$(bundle_path "$name")"
    run_tests "$bundle" "$action" "$@" && return 0
    echo "-- did not pass the first time ($name):" >&2
    if ! python3 "$REPO_ROOT/scripts/test_results.py" pending "$bundle" > "$bundle.failed.txt" 2>/dev/null; then
        echo "error: no test ran: the build failed, or the app did not start" >&2
        exit 1
    fi
    enumerate "$bundle.tests.json" "$@" || { echo "error: could not list the tests" >&2; exit 1; }
    python3 "$REPO_ROOT/scripts/test_results.py" pending "$bundle" --listed "$bundle.tests.json" > "$bundle.pending.txt"
    failed=$(wc -l < "$bundle.failed.txt")
    missing=$(wc -l < "$bundle.pending.txt")
    if (( missing == 0 )); then
        echo "error: xcodebuild failed without naming a test; see $bundle.log" >&2
        exit 1
    fi
    if (( failed > MOST_RETRIES )); then
        echo "-- $((failed)) failures: too many to be a busy Mac, not tried again" >&2
        STILL+="$(<"$bundle.pending.txt")"$'\n'
        return 0
    fi
    echo "-- trying $((missing)) again" >&2
    local again=(-only-testing:"${(@f)^$(<"$bundle.pending.txt")}")
    run_tests "$bundle.again.xcresult" test-without-building "${again[@]}" || true
    echo "-- did not pass the second time ($name):" >&2
    if python3 "$REPO_ROOT/scripts/test_results.py" pending "$bundle.again.xcresult" --expected "$bundle.pending.txt" > "$bundle.still.txt"; then
        STILL+="$(<"$bundle.still.txt")"$'\n'
        SECOND_TRY+="$(grep -vxFf "$bundle.still.txt" "$bundle.pending.txt" || true)"$'\n'
    else
        STILL+="$(<"$bundle.pending.txt")"$'\n'
    fi
}

phase main test -only-testing:ClipBuilderTests "${SKIP[@]}"
# The same build: the code may be edited meanwhile.
phase timing test-without-building "${ONLY[@]}"

print -r -- "$STILL" | sed '/^$/d' > "$FAILED_LIST"
SECOND_TRY="$(print -r -- "$SECOND_TRY" | sed '/^$/d')"
if [[ -n "$SECOND_TRY" ]]; then
    echo "Passed on second try:"
    print -r -- "$SECOND_TRY" | sed 's/^/  /'
fi
if [[ -s "$FAILED_LIST" ]]; then
    echo "error: $(wc -l < "$FAILED_LIST" | tr -d ' ') failed twice. After a fix: scripts/test.sh --failed" >&2
    sed 's/^/  /' "$FAILED_LIST" >&2
    exit 1
fi
echo "All tests passed."
