# FluidDynamicsMetal: how closely does the app match the vision?

**Assessment date:** 19 December 2026 · **Repository revision:** `7787ab2`

**Design baseline:** [Seeing the mathematics of fluid dynamics](visual-fluid-dynamics.html), 15 December 2026

## Executive finding

FluidDynamicsMetal delivers the central teaching experience in the design report. A learner can pause a vortex, predict where a paddle wheel will spin fastest, compare two locations and inspect the arithmetic behind the answer. The app also lets students examine a pressure solve, compare synchronized simulations and test numerical results against analytical predictions.

**The main gap is the ability to keep investigating the same flow.** A learner who creates a vortex in Free Play can inspect its spin, but must leave that scene to measure circulation or release a material grid. The strongest next step is to make compatible instruments available together while preserving the guided lessons.

The review estimated **75–80% coverage of the overall vision** and **85–90% coverage of the ten ranked priorities**. All ten have working implementations. These estimates reflect judgement about educational value and scope, not a formal completion metric, test pass rate or measurement of student learning.

This is a snapshot based on source code, shaders, test harnesses and recorded verification. The review did not include a fresh interactive session or a new test run.

## The ten original priorities

The rows follow [section 9 of the design report](visual-fluid-dynamics.html#priorities). The estimates make the original review's judgements explicit. For future reviews, compare the capabilities and limitations first.

| Priority | Estimated coverage | What works | What would close the main gap |
|---|---:|---|---|
| 1. Material grid | 95% | Deforming lattice, starting outline, selectable cells, area and perimeter, reliability checks | Allow release in other compatible flows. |
| 2. Probes and wheels | 75% | Velocity arrow, signed curl, wheel, pinned comparison and neighbour arithmetic | Add local pressure, divergence, pressure gradient, strain and material acceleration. |
| 3. Streamlines and LIC | 80% | Frozen streamline, marker history, separation measurement and paused line integral convolution (LIC) | Add streaklines and investigate continuous LIC. |
| 4. Contours and scale locks | 60% | Locked speed and curl scales; signed curl contours with a legend | Add labelled pressure, speed and dye contours with adjustable spacing. |
| 5. Live graphs | 85% | Energy, enstrophy, pressure diagnostics and physical experiment plots | Make histories available outside their dedicated modes. |
| 6. Circulation and Stokes | 90% | Independent boundary and area estimates, discrepancy and adjustable resolution | Support arbitrary closed curves as well as circles. |
| 7. Equations and solver stepping | 85% | Captured solver stages, pressure convergence and before/after divergence | Make equation terms directly selectable and show the removed gradient beside corrected velocity. |
| 8. Synchronized comparison | 90% | Paired steps, shared scales, difference fields and histories | Extend to mirrored input, more parameters and aligned resolution comparisons. |
| 9. Viscosity and boundaries | 90% | Separate physical solver with benchmarked viscosity, walls and cylinder flow | Expand the range of validated experiments and settings. |
| 10. Volumetric rendering | 85% | Mac volume, orthogonal slices, combined view, clipping, orbit and streamtubes | Add vorticity-magnitude surfaces and richer lighting. |

## What a learner can discover

### Speed and spin are different

In **Two interacting vortices**, start with **Same rotation** at step 0. Turn on **Inspect speed and spin**, select **Core**, pin it as A, then select **Rim**. The [recorded readings](verification/fluid-lab/G1.md) are:

| Location | Speed (cells/step) | Signed vorticity ω (per step) |
|---|---:|---:|
| Core | 0.0683 | −0.122 |
| Rim | 0.990 | −0.0361 |

The rim moves about **14.5 times faster**, yet the wheel at the core spins about **3.4 times faster**. The wheel turns at ω/2. The learner can inspect the four neighbouring velocities and reproduce the centred difference for curl. At an edge, the inspector reports that the centred stencil is unavailable.

This is the clearest realization of the report's opening idea: a visible prediction, a surprising result and a calculation that explains it. See [LabInspection.swift](../Sources/Shared/LabInspection.swift) and [ProbeSampler.swift](../Sources/Shared/ProbeSampler.swift).

### A parcel can stretch without growing much

In **Stretching dye by stirring**, the 8×8 material lattice keeps the same neighbours as it deforms. With Strong stirring, the documented default cell at step 100 has an outline about **39% longer** and an area about **4% larger** than at release. Exact incompressible motion would preserve area. The difference gives students a reason to ask about the numerical approximation.

The app flags cells that leave the domain, collapse, cross themselves or lack adequate sampling. That matters because a precise-looking number from a poorly resolved outline could teach the wrong lesson.

The paths tool similarly distinguishes a streamline in a frozen field from a particle's history. It measures their separation. A third curve, the **streakline** formed by releasing markers continuously from a fixed point, remains missing.

See [MaterialGrid.swift](../Sources/Shared/MaterialGrid.swift), [FlowLines.swift](../Sources/Shared/FlowLines.swift) and the [reproduction instructions](../README.md#material-grid-streamlines-and-circulation-loop).

### Two strong vortices can have almost no net circulation

In **Two interacting vortices**, choose **Opposite rotation** and place the circulation loop around **Both cores**. The symmetric example gives approximately zero by two independent routes, even though the one-core reading is about −125 cells²/step.

> Boundary circulation ∮ **u** · d**l** = integrated signed vorticity ∬ ω dA.

The learner can move and resize the circle, vary numerical resolution and inspect the absolute difference between the estimates. This makes Green's circulation theorem, the planar form of Stokes' theorem, testable. The cancellation depends on the signs, symmetry and chosen boundary.

See [CirculationMeasurement.swift](../Sources/Shared/CirculationMeasurement.swift).

### A converged pressure solve and a divergence-free flow are different tests

The **Equation Explorer** captures one step. It exposes starting velocity, transported dye and velocity, forcing, swirl enhancement, divergence, pressure, corrected velocity and final divergence. A graph separates the pressure-equation residual from the divergence remaining in the flow at selected iteration counts.

**Compare two runs** then lets a learner vary initial speed, vortex rotation or pressure iterations while keeping the runs synchronized. It plots kinetic energy and enstrophy and shows differences between fields. In the 10-versus-40-pass example, the app explains why energy growth in the under-solved run reflects numerical instability rather than new physics.

The next teaching opportunity is to connect individual equation terms to local vectors. A learner should be able to select pressure acceleration, see it point against the pressure gradient and compare it with the velocity correction.

See [ProjectionLab.swift](../Sources/Shared/ProjectionLab.swift), [LabPanel.swift](../Sources/Shared/LabPanel.swift) and [ComparisonLab.swift](../Sources/Shared/ComparisonLab.swift).

## Experiment coverage and numerical integrity

The app implements **four of the ten canonical experiments** in the report. It also offers Free Play, dye transport, stretching by stirring and Mac 3D dye advection.

| Design experiment | Current experience | What the learner can test |
|---|---|---|
| Vortex pair | Two interacting vortices | How circulation signs change motion and cancellation |
| Taylor–Green vortex | Decaying swirl | At ν = 0.1 and t = 1 T, measured E/E₀ ≈ 0.6705 versus 0.6703 analytically |
| Poiseuille flow | Body-force-driven channel equivalent | Centre speed ≈ 0.9996 L/T versus the steady prediction of 1 L/T |
| Flow past a cylinder | Benchmarked channel and cylinder | Steady wake at Re = 20 versus oscillating wake at Re = 100 |

The three physical experiments use a [separate solver](../Sources/Shared/PhysicalFluid2D.swift) with explicit units and a [numerical contract](physical-2d-contract.md). Their claims apply to the tested settings and grids. In the original teaching solver, a step is not a second, motion damping is not viscosity and swirl enhancement is a numerical intervention. Preserving these distinctions is a strength.

The six outstanding experiments, in suggested development order, are **double gyre**, **Couette flow**, **Lamb–Oseen vortex**, **Kelvin–Helmholtz instability**, **lid-driven cavity** and **vortex ring**. A prescribed double gyre would introduce chaotic mixing and provide a foundation for learner-defined velocity fields. It should be clearly labelled as prescribed rather than solved.

## Visual presentation

**2D:** Plain and Ink separate quantitative viewing from decorative dye colouring. Ink does not yet provide independently coloured turquoise and amber sources, bloom or dedicated slow playback. Engraved uses genuine LIC to reveal instantaneous flow structure. It runs while paused because continuous recomputation exceeded the [renderer performance budget](../Sources/Shared/Renderer.swift#L677).

Signed curl contours use fixed levels at 25%, 50% and 75% of a locked range. General contour labels and spacing, streamfunction contours and a strain-versus-rotation diagnostic such as Okubo–Weiss remain opportunities. See [Shaders.metal](../Sources/Shared/Shaders.metal).

**3D on Mac:** A learner can switch between a precise cross-section, a ray-marched volume and a combined view without advancing the 64³ simulation. If dye disappears from a slice, the volume can show where it went. The lesson explicitly distinguishes local concentration from accumulated opacity. Clipping, orbit, zoom, tracers and streamtubes support further inspection. iPhone and iPad remain 2D-only. See the [3D volume contract](3d-volume-contract.md).

## Where the learning experience breaks continuity

The app serves all three audiences through Free Play, guided predictions and numerical investigation. Its strongest recurring sequence is **question → prediction → observation → explanation → calculation**. The constraint is where those tools can be used.

| Instrument | Availability at the reviewed revision |
|---|---|
| Speed-and-spin probe | Free Play and interacting vortices |
| Material grid | Stretching lesson |
| Circulation loop | Interacting vortices |
| Streamline and trail | Guided 2D lessons |
| Synchronized comparison | Supported lesson configurations; hand input and other probes disabled |
| Physical experiments | Separate laboratory opened from Free Play |
| Volume and streamtubes | Mac 3D lesson |

These restrictions appear in [SimulationState.swift](../Sources/Shared/SimulationState.swift) and [ComparisonLab.swift](../Sources/Shared/ComparisonLab.swift). A useful future acceptance test is whether someone can create a flow, pause it, inspect spin, measure circulation and release a grid **without losing the scene or advancing the step**. A shared instrument panel could also expose total dye history, mixing efficiency and eventually an energy spectrum.

Of the report's four longer-term ideas, the curl calculation is a partial **operator magnifier**. A **moving observer**, **reverse replay of a prescribed velocity history** and **mathematical flow playground** remain open. The playground could start with rigid rotation **u** = (−y, x) and saddle flow **u** = (x, −y). Both preserve area, but only the first spins a wheel. Applying the same probe and grid to each would make the difference visible.

## Verification and limits of the evidence

The [G7 integrated laboratory report](verification/fluid-lab/G7.md) records the following results from 17–18 December 2026 on an Apple M3 Pro host running macOS 27:

| Check | Recorded result |
|---|---:|
| Mac Debug and iOS Simulator builds | Both passed |
| Integration suite | 91/91 |
| Mac state and UI tests | 99/102 |
| iPhone 17 Pro simulator | 21/22 |
| iPad Pro 13-inch simulator | 22/22 |

The report identifies pre-existing UI failures and records a successful rerun of a physical-lab journey after simulator cleanup. The [verification ledger](verification/fluid-lab/STATUS.md) tracks earlier issues and resolutions, including material-area drift and overlay performance. Automated checks also tested whether inspection changed simulation state, a crucial property for a measuring instrument.

**Still unverified in that record:** physical iPhone and iPad use, the macOS 26 runtime, real accessibility settings and learner comprehension. Numerical agreement and successful UI automation cannot establish whether learners discover the tools or understand what they see.

## Recommended priorities for the next review

1. **Unify compatible instruments.** Demonstrate the same-scene Free Play investigation described above. Keep guided lessons as reproducible starting points.
2. **Complete the geometric probe.** Add a divergence circle, strain ellipse, pressure and pressure-gradient readings, pressure acceleration and material acceleration. Make the sign and units visible.
3. **Improve visual interpretation.** Prioritize labelled multi-field contours, consistent scales and independent dye sources. Evaluate continuous LIC and bloom against performance and legibility.
4. **Expand the experiment library.** Start with the double gyre and Couette flow. Give each new experiment a prediction, a controlled change and a result that can be checked.
5. **Observe real learners before adding more controls.** Include a newcomer, a calculus student, physics and engineering undergraduates, and an experienced computational fluid dynamics user. Ask them to find the wheel unaided, explain the core/rim result, distinguish a trajectory from a streamline, interpret material-area drift and explain the pressure graph.

For a future reassessment, record the new revision and verification date, revisit the ten priority rows and repeat the same-scene investigation. The most meaningful evidence of progress will be whether learners can follow their own question from a visible flow to a defensible measurement.
