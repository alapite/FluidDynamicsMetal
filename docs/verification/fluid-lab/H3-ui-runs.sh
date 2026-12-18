#!/bin/bash
# H3 Mac UI runs. These drive the real pointer and keyboard: leave the machine alone while they run.
# Run from the repository root: bash docs/verification/fluid-lab/H3-ui-runs.sh
set -u
cd "$(dirname "$0")/../../.."
LOGS=docs/verification/fluid-lab/logs
rm -rf .build/h3-ui-new.xcresult .build/h3-ui-full.xcresult
labx() {
  xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug \
    -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO "$@"
}

# 1. The three new H3 tests (a few minutes).
labx test \
  -only-testing:FluidDynamicsMetalOSXUITests/HUDUITests/testVolumeViewPredictionComparesWithoutStepping \
  -only-testing:FluidDynamicsMetalOSXUITests/HUDUITests/testVolumeChoicesSurvivePlaneSwapCameraResetResizeAndRestartThenResetOnReturn \
  -only-testing:FluidDynamicsMetalOSXUITests/HUDUITests/testVolumeReducedTargetFailureRestoresFreePlayBeforeAlertAndRetries \
  -resultBundlePath .build/h3-ui-new.xcresult > "$LOGS/h3-ui-new.log" 2>&1
echo "New H3 UI tests: $(grep -E 'TEST (SUCCEEDED|FAILED)' "$LOGS/h3-ui-new.log")"

# 2. The whole Mac UI suite, to catch regressions in the existing tests (longer).
labx test -only-testing:FluidDynamicsMetalOSXUITests \
  -resultBundlePath .build/h3-ui-full.xcresult > "$LOGS/h3-ui-full.log" 2>&1
echo "Full Mac UI suite: $(grep -E 'Executed [0-9]+ tests' "$LOGS/h3-ui-full.log" | tail -1)"
