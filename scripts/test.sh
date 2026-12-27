#!/bin/bash
#
# test.sh — BarnHub's tests, as one command. By default it runs the unit tests
# (a few minutes), which is what deploy.sh and CI run. The UI screen walk is a
# rare audit, not a per-release step: it takes 30+ minutes across devices, so
# run it with --ui or --all when you want a full pass over every screen.
#
#   unit      BarnHubTests (unit tests) on an iPhone simulator
#   mac-unit  the same test files built as BarnHubMacTests and run natively on
#             macOS. No window, and safe beside an open BarnHub: the test host
#             gets its own bundle ID, so its data and settings are separate.
#   iphone  ScreenWalkTests on iPhone: opens every screen with sample data and
#           fails if one crashes or doesn't show its content; plus
#           DataResetUITests and BarnHubUITests
#   ipad    ScreenWalkTests and DataResetUITests on iPad
#   mac     ScreenWalkTests on the native Mac app (BarnHubMacUITests). Opt-in:
#           it drives real windows on this Mac and, sharing the app's bundle ID,
#           would quit a BarnHub you have open, so it never runs by default.
#
# Usage:
#   ./scripts/test.sh                      # iOS + macOS unit tests (deploy.sh, CI)
#   ./scripts/test.sh --ui                 # screen walk on iPhone and iPad
#   ./scripts/test.sh --all                # unit + iPhone + iPad + Mac
#   ./scripts/test.sh --unit               # pick steps (flags combine)
#   ./scripts/test.sh --mac-unit           # just the native macOS unit tests
#   ./scripts/test.sh --iphone --ipad --mac   # just the UI screen walk
#   ./scripts/test.sh --iphone --only testHorseScreens   # one screen walk method
#   ./scripts/test.sh --iphone --only DataResetUITests/testDeleteAllData_cancelAtEitherStepKeepsData
#
# Simulators: the newest installed iOS runtime's "iPhone 17" and
# "iPad Pro 13-inch (M5)" (or the closest match). Override the names with
# IPHONE_SIM / IPAD_SIM, and pin a runtime with SIM_OS (e.g. SIM_OS=26.5).
#
# Results go to .build/test-results/<step>.xcresult with a screenshot of each
# failing screen, and the full log beside it. `open` an .xcresult to look.
#
# The Mac step refuses to start while BarnHub is open. Leave the Mac alone while
# it runs; macOS asks for Accessibility access the first time.

set -uo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR" || exit 1
PROJECT="BarnHub.xcodeproj"
OUT_DIR="$PROJECT_DIR/.build/test-results"
DERIVED_DATA="$PROJECT_DIR/.build/TestDerivedData"

STEPS=()
ONLY=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --unit)   STEPS+=(unit mac-unit); shift ;;
        --mac-unit) STEPS+=(mac-unit); shift ;;
        --iphone) STEPS+=(iphone); shift ;;
        --ipad)   STEPS+=(ipad); shift ;;
        --mac)    STEPS+=(mac); shift ;;
        --ui)     STEPS+=(iphone ipad); shift ;;
        --all)    STEPS+=(unit mac-unit iphone ipad mac); shift ;;
        --only)   ONLY="${2:?--only needs a test method name}"; shift 2 ;;
        -h|--help) sed -n '3,38p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)"; exit 2 ;;
    esac
done
[[ ${#STEPS[@]} -eq 0 ]] && STEPS=(unit mac-unit)

# shellcheck source=scripts/find_simulator.sh
source "$PROJECT_DIR/scripts/find_simulator.sh"

IPHONE=$(find_simulator "${IPHONE_SIM:-iPhone 17}" iPhone || true)
IPAD=$(find_simulator "${IPAD_SIM:-iPad Pro 13-inch (M5)}" iPad || true)
describe() { [[ -n "$1" ]] && echo "${1%%|*} (iOS ${1##*|})" || echo "none found"; }
udid() { cut -d'|' -f2 <<<"$1"; }

mkdir -p "$OUT_DIR"
RESULTS=()
FAILED=0

run() {
    local step="$1" filters="$2" filter; shift 2
    local only=()
    # Test identifiers have no spaces, so a space-separated list is safe.
    for filter in $filters; do only+=(-only-testing:"$filter"); done
    local result="$OUT_DIR/$step.xcresult" log="$OUT_DIR/$step.log"
    rm -rf "$result"
    echo "▶︎ $step: $filters"
    local start=$SECONDS
    xcodebuild test \
        -project "$PROJECT" \
        -derivedDataPath "$DERIVED_DATA" \
        -resultBundlePath "$result" \
        "${only[@]}" \
        -parallel-testing-enabled NO \
        -destination-timeout 120 \
        "$@" > "$log" 2>&1
    local status=$? elapsed=$((SECONDS - start))
    if [[ $status -eq 0 ]]; then
        RESULTS+=("✅ $step passed (${elapsed}s)")
        echo "   passed (${elapsed}s)"
    else
        FAILED=1
        RESULTS+=("❌ $step FAILED (${elapsed}s): $result")
        echo "   FAILED (${elapsed}s), log: $log"
        # The failing assertions, so the output says which tests or screens broke.
        grep -E ": error: |error: -\[|\*\* TEST FAILED|\*\* BUILD FAILED" "$log" \
            | sort -u | head -60 | sed 's/^/    /'
    fi
}

# Boot a simulator and wait until it's ready: a cold one can fail the first
# launch of the test host ("SpringBoard probably crashed").
boot() { xcrun simctl bootstatus "$1" -b > /dev/null 2>&1 || true; }

# Ad-hoc signed without entitlements: an unsigned test bundle is "damaged" to
# Gatekeeper, and the app's iCloud entitlements need a profile. Unit tests run
# in a blank host and UI tests use an in-memory store, so they need neither.
MAC_SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
    PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS=)

# BarnHubMacTests lists the BarnHubTests files itself; fail if one was added to
# the iOS target only.
missing_mac_tests() {
    local file
    for file in BarnHubTests/*.swift; do
        [[ $(grep -c "/\* ${file##*/} in Sources \*/," "$PROJECT/project.pbxproj") -ge 2 ]] || echo "${file##*/}"
    done
}

# The UI tests to run in target $1: ScreenWalkTests and any further classes
# given, or just --only (a ScreenWalkTests method, or Class/method).
ui_filter() {
    local target="$1" class; shift
    case "$ONLY" in
        "")  for class in ScreenWalkTests "$@"; do printf '%s ' "$target/$class"; done ;;
        */*) echo "$target/$ONLY" ;;
        *)   echo "$target/ScreenWalkTests/$ONLY" ;;
    esac
}

for step in "${STEPS[@]}"; do
    case "$step" in
        unit)
            [[ -z "$IPHONE" ]] && { FAILED=1; RESULTS+=("❌ unit: no iPhone simulator"); continue; }
            boot "$(udid "$IPHONE")"
            run unit BarnHubTests -scheme BarnHub \
                -destination "platform=iOS Simulator,id=$(udid "$IPHONE")" CODE_SIGNING_ALLOWED=NO ;;
        mac-unit)
            missing=$(missing_mac_tests)
            if [[ -n "$missing" ]]; then
                FAILED=1; RESULTS+=("❌ mac-unit: add to BarnHubTests and BarnHubMacTests: ${missing//$'\n'/ }"); continue
            fi
            run mac-unit BarnHubMacTests -scheme 'BarnHub macOS' -destination "platform=macOS" \
                "${MAC_SIGNING[@]}" TEST_HOST_ID_SUFFIX=.unittests ;;
        iphone)
            [[ -z "$IPHONE" ]] && { FAILED=1; RESULTS+=("❌ iphone: no iPhone simulator"); continue; }
            boot "$(udid "$IPHONE")"
            run iphone "$(ui_filter BarnHubUITests DataResetUITests BarnHubUITests)" -scheme BarnHub \
                -destination "platform=iOS Simulator,id=$(udid "$IPHONE")" CODE_SIGNING_ALLOWED=NO ;;
        ipad)
            [[ -z "$IPAD" ]] && { FAILED=1; RESULTS+=("❌ ipad: no iPad simulator"); continue; }
            boot "$(udid "$IPAD")"
            run ipad "$(ui_filter BarnHubUITests DataResetUITests)" -scheme BarnHub \
                -destination "platform=iOS Simulator,id=$(udid "$IPAD")" CODE_SIGNING_ALLOWED=NO ;;
        mac)
            # Only the Mac app: simulator copies of BarnHub don't count.
            if pgrep -f '/BarnHub\.app/Contents/MacOS/BarnHub' >/dev/null; then
                FAILED=1; RESULTS+=("❌ mac: quit BarnHub first (the tests launch their own copy)"); continue
            fi
            run mac "$(ui_filter BarnHubMacUITests)" -scheme BarnHubMacUITests \
                -destination "platform=macOS" "${MAC_SIGNING[@]}" ;;
    esac
done

echo ""
echo "BarnHub tests (iPhone: $(describe "$IPHONE"), iPad: $(describe "$IPAD"))"
printf '%s\n' "${RESULTS[@]}"
exit $FAILED
