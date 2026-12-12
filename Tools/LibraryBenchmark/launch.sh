#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Explicitly choose a test device. This runs the app in a disposable defaults suite.
: "${DESTINATION:?Set DESTINATION to platform=iOS Simulator,id=<UDID> or platform=iOS,id=<UDID>}"
derived=$(mktemp -d)
trap 'rm -rf "$derived"' EXIT
options=(-project Ideator.xcodeproj -scheme Ideator -destination "$DESTINATION" -configuration Debug
         -derivedDataPath "$derived" -parallel-testing-enabled NO -jobs 2)
if [[ $DESTINATION == *Simulator* ]]; then options+=(CODE_SIGNING_ALLOWED=NO); fi
xcodebuild "${options[@]}" build-for-testing
for count in 100 1000 10000; do
    log="$derived/$count.log"
    TEST_RUNNER_IDEALOOM_LAUNCH_SIZE="$count" xcodebuild "${options[@]}" test-without-building \
        -only-testing:IdeatorUITests/IdeatorUITests/testLaunchPerformance | tee "$log"
    grep -Fq "Prepared $count lists for launch measurement" "$log" || {
        echo "The requested launch fixture was not loaded." >&2
        exit 1
    }
    grep -F 'measured [Clock Monotonic Time' "$log"
done
