# Pre-existing failures (separate from the Fluid Lab orders)

These failures reproduce on unmodified HEAD `0c633c1`. They are not caused by the Fluid Lab work, and no test or tolerance was changed to hide them.

| Test | Platform | Behaviour on HEAD | Behaviour on the Fluid Lab tree |
|---|---|---|---|
| `HUDUITests.testThreeDInitializationFailureRestoresTwoD` | Mac | Fails on 2 of 2 runs: "Timed out while evaluating UI query" (`HUDUITests.swift:1120`) | Same failure |
| `HUDUITests.testThreeDTracerAndDepthPreparationFailuresRestoreTwoDAndRetry` | Mac | Fails on 2 of 2 runs: times out waiting for the **Continue in 2D** alert button (`HUDUITests.swift:1157`) | Same failure |
| `HUDUITests.testSpatialTracerVisibilityAndRestart` | Mac | Flaky: failed once ("timed out synthesizing event"), then passed on rerun | Passed |
| `HUDUITests.testLandscapeKeepsFadeAndPauseReachableInsideHUD` | iPhone 17 Pro simulator | Fails on an untouched `git archive HEAD` export: "Fade must be scroll-reachable in landscape" (`HUDUITests.swift:93`) | Same failure |

Logs are in `.build/fluid-lab-evidence/logs/`: `b0-mac-test.log`, `b0-mac-test-rerun.log` and `b0-phone-fade.log`.

The suspected causes have not been investigated, because they are outside the Fluid Lab orders. The Mac 3D failures involve alert presentation on the macOS 27 host. The iPhone failure is the `reveal` helper not reaching the Dye fading slider in landscape. Smallest next step: open a separate task for each, starting with the iPhone `reveal` helper.
