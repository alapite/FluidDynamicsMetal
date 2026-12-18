# Fluid Lab ledger

Written by the coordinator only. Input base for every row: HEAD `0c633c1`. "Code digest" is the SHA-256 (first 12 hex digits) of `git diff` excluding README and docs, plus the untracked files under Sources and Tests. The work was committed on branch `fluid-lab-g1` together with this ledger; the digest identifies the code in that commit.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| B0 | done | coordinator | `0c633c1`, clean | [B0.md](B0.md) | none. Baseline HUD images were not re-captured; the visual baseline is from `49ddb91`. |
| BASE-FAIL | open (pre-existing) | unassigned | `0c633c1`, clean | [BASELINE-FAILURES.md](BASELINE-FAILURES.md) | Separate tasks: 2 Mac 3D alert tests, 1 iPhone landscape `reveal` test |
| A1 | done | coordinator | `0c633c1` + `b06043f1470c` | [A1.md](A1.md), [logs/probe-fixtures.log](logs/probe-fixtures.log), [logs/probe-seeded-pairs.log](logs/probe-seeded-pairs.log) | none |
| A2 | done | coordinator | `0c633c1` + `b06043f1470c` | [A2.md](A2.md) | none |
| A3 | done | coordinator | `0c633c1` + `b06043f1470c` | [A3.md](A3.md), [logs/probe-sampler.log](logs/probe-sampler.log), [logs/probe-regression.log](logs/probe-regression.log) | none |
| A4 | done | coordinator | `0c633c1` + `b06043f1470c` | [A4.md](A4.md), [logs/probe-legends.log](logs/probe-legends.log) | none |
| A5 | done | coordinator | `0c633c1` + `b06043f1470c` | [A5.md](A5.md), [captures/](captures/) | Confirm the root cause of the one-off "Pin pauses" failure if it recurs |
| G1 | passed (automated + simulator); hardware, accessibility settings and learner checks NOT TESTED | coordinator | `0c633c1` + `b06043f1470c` | [G1.md](G1.md), [logs/probe-timing.log](logs/probe-timing.log), [../../visual-fluid-lab-verification.md](../../visual-fluid-lab-verification.md) | Committed as `17d3754` on `fluid-lab-g1`. |

Rows B1–G3 below: input `17d3754` (branch `fluid-lab-g1`) plus uncommitted work, code digest `11f7a9be8fa9`. Not committed.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| B1 | done | coordinator | `17d3754` + `11f7a9be8fa9` | [B1.md](B1.md), [logs/lab-grid-transport.log](logs/lab-grid-transport.log) | none |
| B2 | done; lesson area drift is an open risk | coordinator | `17d3754` + `11f7a9be8fa9` | [B2.md](B2.md), [logs/lab-grid-area.log](logs/lab-grid-area.log) | User decision on the solver's approximate incompressibility (see G2) |
| B3 | done | coordinator | `17d3754` + `11f7a9be8fa9` | [B3.md](B3.md), [logs/lab-lines-streamlines.log](logs/lab-lines-streamlines.log), [logs/lab-lines-trails.log](logs/lab-lines-trails.log), [logs/lab-lines-lic.log](logs/lab-lines-lic.log) | none |
| B4 | done on Mac, iPhone and iPad (final tree) | coordinator | `17d3754` + `11f7a9be8fa9` | [B4.md](B4.md), [captures/](captures/) | none |
| G2 | **unblocked by S1 (drift) and O1 (timing)**; originally blocked: area-drift risk needed a user decision; timing margin 4/5 (Mac rerun 86/86 pass) | coordinator | `17d3754` + `11f7a9be8fa9` | [G2.md](G2.md), [logs/g2-matrix-status.txt](logs/g2-matrix-status.txt), [logs/lab-gate-invariance.log](logs/lab-gate-invariance.log), [logs/g2-timing-rerun.log](logs/g2-timing-rerun.log) | User decision on drift |
| C1 | done | coordinator | `17d3754` + `11f7a9be8fa9` | [C1.md](C1.md), [logs/lab-circulation-estimators.log](logs/lab-circulation-estimators.log) | none |
| C2 | done | coordinator | `17d3754` + `11f7a9be8fa9` | [C2.md](C2.md), [logs/lab-circulation-contours.log](logs/lab-circulation-contours.log), [logs/lab-circulation-lifecycle.log](logs/lab-circulation-lifecycle.log) | none |
| C3 | done on Mac, iPhone and iPad (final tree) | coordinator | `17d3754` + `11f7a9be8fa9` | [C3.md](C3.md), [logs/lab-circulation-presets.log](logs/lab-circulation-presets.log) | none |
| G3 | **unblocked by S1 and O1** (originally blocked, same as G2) | coordinator | `17d3754` + `11f7a9be8fa9` | [G3.md](G3.md) | **Paused at G3 for user check-in.** After the unblock, the next ready ID is D1 (out of the requested scope). |
| FLAKE-IPAD | observed once | unassigned | `17d3754` + `11f7a9be8fa9` | [logs/g2-6-ipad-test.log](logs/g2-6-ipad-test.log), [logs/g2-ipad-drag-1.log](logs/g2-ipad-drag-1.log), [logs/g2-ipad-drag-2.log](logs/g2-ipad-drag-2.log) | `testFirstFreePlayDragDepositsDyeAtItsStart` failed once in the matrix and passed 2/2 reruns; watch for recurrence |
| BASE-FAIL (Mac 3D) | passed once on the Fluid Lab tree | unassigned | `17d3754` + `11f7a9be8fa9` | [logs/g2-4-mac-test-rerun.log](logs/g2-4-mac-test-rerun.log) | Both Mac 3D alert tests passed in the unlocked rerun; they failed 2/2 on master before. They may be timing-sensitive; keep the BASE-FAIL row open until they are seen passing repeatedly. |
| S1 | done | coordinator | `612f4de` + uncommitted solver change | [S1.md](S1.md), [logs/s1-matrix-status.txt](logs/s1-matrix-status.txt) | none. The area drift (B2/G2 risk) is resolved. `testFirstFreePlayDragDepositsDyeAtItsStart` was redesigned at the user's request; iPad 19/19. |
| O1 | done; not committed | coordinator | `af1c9b5` + uncommitted overlay change | [O1.md](O1.md), [logs/o1-before-after-quiet.log](logs/o1-before-after-quiet.log), [logs/o1-integration.log](logs/o1-integration.log) | none. The G2 overlay gate now scores GPU busy time per frame (user-approved plan), ≤1.25×; Vortices 1.08–1.18× quiet. The glyph and contour shader trims are pixel-identical. Mac 84/86, iPhone 18/19 and iPad 19/19, all failures BASE-FAIL. |

Rows D1–G4 below: input `671f803` (branch `fluid-lab-g1`) plus uncommitted work, code digest `ae2ba4220a93`. Not committed.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| D1 | done | coordinator | `671f803` + `ae2ba4220a93` | [D1.md](D1.md), [logs/lab-projection-capture.log](logs/lab-projection-capture.log), [logs/lab-projection-lifecycle.log](logs/lab-projection-lifecycle.log) | none |
| D2 | done | coordinator | `671f803` + `ae2ba4220a93` | [D2.md](D2.md), [logs/lab-projection-numerics.log](logs/lab-projection-numerics.log), [logs/lab-projection-fixtures.log](logs/lab-projection-fixtures.log) | none |
| D3 | done on Mac, iPhone and iPad simulators | coordinator | `671f803` + `ae2ba4220a93` | [D3.md](D3.md), [captures/](captures/) | none |
| G4 | **passed** (automated + simulator); hardware, accessibility settings and learner checks NOT TESTED | coordinator | `671f803` + `ae2ba4220a93` | [G4.md](G4.md), [logs/g4-matrix-status.txt](logs/g4-matrix-status.txt) | Next ready: E1 |
| FLAKE-MAC-RESIZE | observed once | unassigned | `671f803` + `ae2ba4220a93` | [logs/g4-mac-test.log](logs/g4-mac-test.log), [logs/g4-mac-resize-rerun-1.log](logs/g4-mac-resize-rerun-1.log) | `testMouseDragProducesVisibleDyeAndPausedResizePreservesIt`: the corner drag did not resize the window once; passed 2/2 reruns. Watch for recurrence. |

Rows E1–G5 below: input `671f803` (branch `fluid-lab-g1`) plus uncommitted D1–E3 work, code digest `83c177301f5c`. Not committed.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| E1 | done | coordinator | `671f803` + `83c177301f5c` | [E1.md](E1.md), [logs/lab-comparison-paired.log](logs/lab-comparison-paired.log), [logs/lab-comparison-lifecycle.log](logs/lab-comparison-lifecycle.log) | none |
| E2 | done | coordinator | `671f803` + `83c177301f5c` | [E2.md](E2.md), [logs/lab-comparison-difference.log](logs/lab-comparison-difference.log) | none |
| E3 | done on Mac, iPhone and iPad simulators | coordinator | `671f803` + `83c177301f5c` | [E3.md](E3.md), [captures/](captures/) | none |
| G5 | **passed** (automated + simulator); hardware, accessibility settings and learner checks NOT TESTED | coordinator | `671f803` + `83c177301f5c` | [G5.md](G5.md), [logs/g5-matrix-status.txt](logs/g5-matrix-status.txt), [logs/lab-comparison-causal.log](logs/lab-comparison-causal.log), [logs/lab-comparison-timing.log](logs/lab-comparison-timing.log) | Next ready ID: F1 (out of the requested scope). Commit needs user authorization. |
| FLAKE-MAC-RESIZE | observed twice (G4, G5), different tests | unassigned | `671f803` + `83c177301f5c` | [logs/g5-mac-test.log](logs/g5-mac-test.log), [logs/g5-mac-3d-rerun-1.log](logs/g5-mac-3d-rerun-1.log) | Window drag-resize sometimes does not change the frame (993×770) under full-suite load; each case passed 2/2 isolated reruns. Separate test-robustness task. |

Row below: input `043f0d2` (branch `fluid-lab-g1`) plus uncommitted pressure work, digest `a0fabe5dd968` (first 12 hex digits of SHA-256 of `git diff HEAD -- Sources Tests`). Not committed.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| PRESSURE-INV | investigation done; 32-bit pressure and corrected comparison wording applied; matrix passed except recorded flakes and BASE-FAIL | coordinator | `043f0d2` + `a0fabe5dd968` | [INVESTIGATION-PRESSURE.md](INVESTIGATION-PRESSURE.md), [logs/p32-matrix-status.txt](logs/p32-matrix-status.txt), [logs/p32-attempt1/](logs/p32-attempt1/) | Commit needs user authorization. |
| FLAKE-MAC-RESIZE | recurring: matrix plus isolated reruns | unassigned | `043f0d2` + `a0fabe5dd968`, and `043f0d2` itself | [logs/p32-mac-test.log](logs/p32-mac-test.log), `logs/p32-mac-resize-rerun-*.log`, `logs/p32-mac-resize-baseline-043f0d2-*.log` | `testThreeDActiveDepthFailureRestoresFreePlayBeforeAlertAndRetries` fails about half the time in isolation: 3 of 6 on this code, 2 of 4 on committed `043f0d2`, always with the frame unchanged at 993×770. `testMouseDragProducesVisibleDyeAndPausedResizePreservesIt` failed in the matrix and passed 2 of 2 reruns. Not caused by the pressure change. Separate test-robustness task. |

Rows below: input `16d28c2` plus the F1–G6 work, committed together with these rows on `fluid-lab-g1`.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| F1 | done | coordinator | `16d28c2` + this commit | [F1.md](F1.md), [logs/lab-physical-reference.log](logs/lab-physical-reference.log), [contract](../../physical-2d-contract.md) | none |
| F2 | done | coordinator | `16d28c2` + this commit | [F2.md](F2.md), [logs/lab-physical-periodic.log](logs/lab-physical-periodic.log) | none |
| F3 | done | coordinator | `16d28c2` + this commit | [F3.md](F3.md), [logs/lab-physical-walls.log](logs/lab-physical-walls.log) | none |
| F4 | done | coordinator | `16d28c2` + this commit | [F4.md](F4.md), [logs/lab-physical-cylinder20.log](logs/lab-physical-cylinder20.log), [logs/lab-physical-cylinder100.log](logs/lab-physical-cylinder100.log) | none |
| F5 | done on Mac, iPhone and iPad simulators | coordinator | `16d28c2` + this commit | [F5.md](F5.md), [logs/lab-physical-presets.log](logs/lab-physical-presets.log), `captures/F5-*` | none |
| G6 | **passed** (automated + simulator); hardware, accessibility settings and learner checks NOT TESTED | coordinator | `16d28c2` + this commit | [G6.md](G6.md), [logs/g6-matrix-status.txt](logs/g6-matrix-status.txt) | Next gate per plan: G7 (needs G6, H3). |
| FLAKE-MAC-RESIZE | recurring in the G6 matrix (2 tests) and 1 of 2 isolated reruns | unassigned | `16d28c2` + this commit | [logs/g6-mac-test.log](logs/g6-mac-test.log), `logs/g6-mac-resize-rerun-*.log` | Separate test-robustness task. |

Rows below: input `04a597d` plus uncommitted H1–H2 work, digest `28617b2ab025` (first 12 hex digits of SHA-256 of `git diff HEAD -- Sources Tests`). Not committed.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| H1 | done (automated, Mac) | coordinator | `04a597d` + `28617b2ab025` | [H1.md](H1.md), [logs/lab-volume-volume.log](logs/lab-volume-volume.log), [contract](../../3d-volume-contract.md) | none |
| H2 | done (automated, Mac) | coordinator | `04a597d` + `28617b2ab025` | [H2.md](H2.md), [logs/lab-volume-tubes.log](logs/lab-volume-tubes.log), [logs/lab-volume-presentation.log](logs/lab-volume-presentation.log), [logs/h2-3d-regression.log](logs/h2-3d-regression.log) | Next ready: H3 (Mac controls and UI tests). Commit needs user authorization. |
| H3 | done (Mac, automated and UI) | coordinator | `1cbbbd9` + uncommitted H3 work | [H3.md](H3.md), [logs/lab-volume-interactive.log](logs/lab-volume-interactive.log), [logs/h3-ui-rerun-2.log](logs/h3-ui-rerun-2.log), [logs/h3-ui-rerun-3.log](logs/h3-ui-rerun-3.log) | none |
| G7 | **passed** (automated + simulator); 4 recorded failures, none caused by this work (2 BASE-FAIL Mac alerts, BASE-FAIL iPhone landscape, HOST-SLOW physical journey); hardware, macOS 26, accessibility settings and learner checks NOT TESTED | coordinator | `1cbbbd9` + uncommitted H3/G7 work | [G7.md](G7.md), [logs/g7-matrix-status.txt](logs/g7-matrix-status.txt) | Rerun `testPhysicalExperimentJourney` on an idle host; manual checks in G7.md |
