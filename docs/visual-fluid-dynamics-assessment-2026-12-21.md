# FluidDynamicsMetal: how closely does the app match the vision now?

**Assessment date:** 21 December 2026 · **Revision:** `92c877d` plus the V10 changes listed in [V10](verification/vision/V10.md) · **Updated:** 22 December 2026, after the overlay cost was reduced

**Compared with:** the [assessment of 19 December](visual-fluid-dynamics-assessment.md) (revision `7787ab2`), which is kept unchanged, and the design report [Seeing the mathematics of fluid dynamics](visual-fluid-dynamics.html)

## Summary

The main gap in the first assessment is closed. A learner can stir a vortex in Free Play, pause it, compare spin at two places, measure circulation and release a material grid without leaving the scene or advancing the step. Automated journeys check this on Mac, iPhone and iPad simulators.

Every one of the ten priorities gained the capability the first assessment asked for. All six missing experiments now exist. Three limits remain:

- **Nobody has tried it.** No learner session, physical iPhone or iPad, real VoiceOver or macOS 26 check has been run. The [protocol](verification/vision/HUMAN.md) is ready and its results table is empty.
- **Overlay cost has little room on the smallest grid**, though it is now within its limit. See [Performance](#performance).
- **Some claims are deliberately narrow.** Physical experiments offer only benchmarked settings, and 3D stays Mac-only.

This document gives no coverage percentages. The earlier ones were judgements, and a new set would look like a measurement. The table below lists what can be checked instead.

## The ten priorities

“Journey” names a method in both `Tests/UI/{macOS,iOS}/HUDUITests.swift` files unless marked. “Test” files are in `Tests/Integration/`.

| Priority | What changed | Journey | Source | Test | Measured outcome | Remaining limitation |
|---|---|---|---|---|---|---|
| 1. Material grid | Release at the current step in Free Play and every 2D lesson | `testFreePlayFirstDeliveryJourneyAndReversibleViews` | [MaterialGrid](../Sources/Shared/MaterialGrid.swift) | `test_lab_grid.py`, `test_vision_workspace.py` | Fluid bitwise identical with tools on or off at steps 0, 1, 100 and 600; one Step is one grid update | Needs a grid of at least 32 cells. The small area drift is the solver's |
| 2. Probes and wheels | 3×3 magnifier, pressure, divergence, strain, material acceleration, pressure correction | `testOperatorPredictionAndMeasuredStep` | [ProbeSampler](../Sources/Shared/ProbeSampler.swift), [LabInspection](../Sources/Shared/LabInspection.swift) | `test_vision_operators.py` | 18 linear-field cases with exact copied values; largest rounding error 9.5×10⁻⁷ | Centred values are unavailable at edges; acceleration needs one completed step |
| 3. Streamlines and LIC | Streakline of 1,024 markers; engraving that moves every step | `testStreamlineAndTrailShareASeedAndRestartTogether` (Mac), `testStreamlineAndTrailJourney` (iOS), `testInkPlaybackAndEngraving` | [FlowLines](../Sources/Shared/FlowLines.swift) | `test_vision_instruments.py`, `test_vision_ink.py` | Streak and trail agree within 0.1 cell in a steady flow; moving LIC cost at most 1.08× GPU busy time | Moving LIC runs at half resolution; paused-only with Reduce Motion or after an allocation refusal |
| 4. Contours and scale locks | Labelled dye, pressure, speed, curl and Okubo–Weiss contours with Auto, Lock and Manual ranges | `testQuantitativeFields`, `testInstrumentsAgreeOnOneSharedStep` | [Shaders](../Sources/Shared/Shaders.metal), [LabPanel](../Sources/Shared/LabPanel.swift) | `test_vision_fields.py` | Contour endpoints within 0.1 cell; a locked pressure range stayed the same from step 1 to 4 | At most 32 levels; labels are omitted when lines are dense. Streamfunction contours exist only for the paused, periodic decaying swirl |
| 5. Live graphs | Energy, enstrophy, dye and mixing histories in any 2D run | `testHistoryCursorTracksAcceptedSteps` | [FlowDiagnostics](../Sources/Shared/FlowDiagnostics.swift) | `test_vision_instruments.py` | 600 samples kept; error against a CPU sum at most 1.5×10⁻¹⁶ | Uniformity also rises when dye is lost, so read it with total dye |
| 6. Circulation and Stokes | Editable polygons as well as circles | `testCirculationLoopComparesBoundaryAndAreaForOppositeCores` (Mac), `testCirculationJourney` (iOS), `testInstrumentsAgreeOnOneSharedStep` | [CirculationMeasurement](../Sources/Shared/CirculationMeasurement.swift) | `test_vision_instruments.py`, `test_lab_circulation.py` | Rectangle and exact answer both 160; opposite vortices give at most 1.4×10⁻⁵ cells²/step | Simple polygons only, up to 256 vertices, two cells inside the edge |
| 7. Equations and solver stepping | Equation terms are selectable at a cell, beside their arrows | `testOperatorPredictionAndMeasuredStep`; `testEquationExplorerCapturesOneStepAndReplaysEveryStage` (Mac), `testEquationExplorerJourney` (iOS) | [ProjectionLab](../Sources/Shared/ProjectionLab.swift), [ProjectionTrace](../Sources/Shared/ProjectionTrace.swift) | `test_vision_operators.py`, `test_lab_projection.py` | Five stage samples match the full trace exactly | Moving to another cell needs another step before stage differences appear |
| 8. Synchronized comparison | Mirrored Free Play; physical runs matched every 0.1 T across grid or viscosity | `testMatchedScalesJourney`; `testComparisonAdvancesAAndBTogether` (Mac), `testComparisonJourney` (iOS) | [ComparisonLab](../Sources/Shared/ComparisonLab.swift), [PhysicalLabSession](../Sources/Shared/PhysicalLabSession.swift) | `test_lab_comparison.py` | Equal settings give exactly zero difference; energy error at 1 T falls from 2.16×10⁻⁴ (64²) to 5.44×10⁻⁵ (128²) | Physical matching covers the decaying swirl only. Resizing ends a mirrored comparison |
| 9. Viscosity and boundaries | Kelvin–Helmholtz, Couette, Lamb–Oseen and lid-driven cavity | `testPhysicalExperimentJourney`, `testCoveringSessionsHoldFreePlayThroughTransportAndResize` (Mac), `…AndRotation` (iOS) | [PhysicalFluid2D](../Sources/Shared/PhysicalFluid2D.swift), [PhysicalLab](../Sources/Shared/PhysicalLab.swift) | `test_lab_physical.py`, `test_vision_physical.py`, `slow_vision_physical.py` | At 256², shear energy error at most 0.38% and Lamb–Oseen peak error at most 0.55%; Couette 0.031% at 64²; cavity profile RMS 0.00021 at 128² | Cavity at 128² only; revision 1 of its test still fails (below) |
| 10. Volumetric rendering | Curl-magnitude surface, dye lighting and a vortex ring | `testVortexRingSurfaceJourney` (Mac only) | [VolumeRenderer3D](../Sources/Shared/VolumeRenderer3D.swift) | `test_lab_volume.py` | Surface depth error 0.077 voxel; ring travels +7.7 cells in 120 steps | Mac only; the ring loses about 16% of its dye; lighting pauses while dragging |

## Experiments

The first assessment listed six missing experiments: double gyre, Couette flow, Lamb–Oseen vortex, Kelvin–Helmholtz instability, lid-driven cavity and vortex ring. All six are present. The double gyre is labelled as prescribed, not solved.

Three of the report's longer-term ideas also work now: a **moving observer** that rides a parcel, **reverse replay** of a prescribed motion and a **playground** for typed velocity formulas. After an oscillating gyre is run and reversed, markers return within 7.5×10⁻¹⁶ units; replaying the frozen final field instead misses by 0.11. Dye does not return cleanly, because interpolation blurs it, and the app says so.

## Continuity

| Instrument | 19 December | Now |
|---|---|---|
| Speed-and-spin probe | Free Play, one lesson | Free Play and all 2D lessons |
| Material grid | One lesson | Free Play and all 2D lessons |
| Circulation loop | One lesson | Free Play and all 2D lessons, with polygons |
| Streamline and trail | 2D lessons | Free Play and all 2D lessons, with streaklines |
| Synchronized comparison | Lesson configurations, no hand input | Also Free Play with mirrored brush input |
| Physical experiments | Separate laboratory | Separate laboratory; Free Play is held and restored |
| Volume and streamtubes | Mac 3D lesson | Both Mac 3D lessons |

## Defects found while combining the tools

The V10 journeys found defects that single-tool tests had missed. All are fixed and have regression tests:

1. **Pinned Run, Step and Restart acted on the hidden Free Play fluid** while a physical experiment was on screen.
2. **Free Play kept its old grid** if the window was resized or the device rotated under a prescribed experiment.
3. **No resize notice appeared** after the same change under a physical experiment.
4. **A late physical reading could be accepted** after closing and reopening the laboratory, because run numbers repeated.
5. **Large text on iPhone** squeezed and clipped switches and left 9 points of scrolling room in landscape.

## Performance

On an M3 Pro, with instruments off, the app costs the same as before this work: 0.997 to 1.002 times the original GPU time. Combining instruments took at most 2.9 ms per step and a mirrored pair 5.0 ms, against a 16.7 ms frame at 60 Hz.

**All overlay budgets are now met.** Overlays should cost at most 1.25 times the same view without them. On 21 December the smallest grid usually missed this, at 1.20 to 1.30×; it was fixed the next day without changing the picture or the limit.

| Check | Result | State |
|---|---|---|
| Workspace instruments, smallest grid (320×180) | 1.12 to 1.21× over seven runs | Passes |
| Workspace instruments, other grids | 0.74 to 0.76× and 1.10 to 1.13× | Passes |
| Fluid Lab gate, both lessons | 1.06 to 1.14× over three runs | Passes |

The smallest grid still has little room for another overlay. Two other timing checks had stopped drawing the fluid since stage V4 because of a mistake in the tests. They are corrected and now refuse to time an undrawn frame. The [V10 record](verification/vision/V10.md) explains this and which earlier figures it invalidates.

## Verification

| Suite | Result |
|---|---|
| Mac state tests | 89 of 89 passed |
| Mac interface journeys | All 55 have passed, across several runs. Two were BLOCKED by other apps' windows until a rerun on a clear desktop; a third failed once because the controls panel covered the canvas, and that test was corrected |
| iPhone and iPad simulator journeys | 34 passed on each; the one skipped journey passed separately with Reduce Motion on |
| Integration checks | 136 of 136 passed on 22 December |
| Slow physical qualification | 5 of 5 passed |
| Original scenario hashes | All unchanged |

The first full integration pass had three failures: the overlay check above, a timing check that was measuring the wrong picture, and a timing assumption in a new test. All three are now corrected. The [V10 record](verification/vision/V10.md) keeps all of them.

## What stays switched off or limited

- **Cavity revision 1:** its rule, that error against the 1982 published table must shrink on finer grids, still **fails**. The solver converges to an independent spectral solution instead. Revision 2 tests that and passes; both results are kept in [V7](verification/vision/V7.md). Only 128² is offered.
- **Moving engraving** falls back to paused-only with Reduce Motion or if its texture is refused.
- **Any instrument refused by the GPU** reports it, leaves the fluid and step unchanged, and retries when switched on again.
- **Streamfunction and energy spectrum** are refused for flows that are not periodic.
- **3D** is not offered on iPhone or iPad.

## Not tested

| Check | State |
|---|---|
| Learners: the six tasks in the [protocol](verification/vision/HUMAN.md) | NOT TESTED |
| Physical iPhone and iPad gestures, including two-finger | NOT TESTED |
| Real VoiceOver and Full Keyboard Access | NOT TESTED |
| macOS 26 runtime (the test host runs macOS 27.2.1) | NOT TESTED |
| Display contrast; faint ink against the background | NOT TESTED |
| Displayed frame rate (GPU command times are not frame rate) | NOT TESTED |

## What to do next

1. **Watch five people use it** before adding any control. The app now has many instruments, and whether learners can find them is the largest unknown.
2. **Check it on a real iPhone, iPad and macOS 26 Mac.**
3. **Measure the smallest grid again** before adding another overlay; it has the least room.
