# Visual Fluid Lab Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Let a newcomer discover a surprising feature of moving fluid, an undergraduate explain it using vector calculus and a numerical methods student check the calculation, all in the same scene.

**Architecture:** Extend the three existing 256² lessons with optional 2D observation tools. Sample the current solver state on the GPU, share mathematical conventions and lesson state across platforms, and keep input and presentation native. Observing a scene must never advance or perturb the solver.

**Tech Stack:** Swift 6.2+, Metal/MetalKit, AppKit, UIKit, XCTest and the existing Swift/Python GPU harnesses. Xcode 26+, macOS 26 on Apple Silicon, iOS/iPadOS 26.

---

**Status:** Proposed release sequence, 15 December 2026. [Companion design report](../visual-fluid-dynamics.html) · [Agent execution plan and dispatch prompt](2026-12-15-fluid-lab-agent-plan.md). Use the latter for task order, ownership and gates. The report ranks opportunities; this plan orders work by dependencies. A probe comes before a grid because it establishes coordinates, signs, timing and a way to inspect every later visual.

## The experience to build

Open **Two interacting vortices** and ask: **Where would a tiny wheel spin fastest? Is that where the water moves fastest?** Tap the core, pin its reading, then tap the rim. A velocity arrow and a wheel make two different predictions visible. Reveal the formula only after the learner has had a chance to look.

| Depth | Learner action | What appears | Evidence of understanding |
|---|---|---|---|
| Explore | Touch the flow, watch, pause | Dye, arrow, wheel and a direction label | Finds two places where the wheel behaves differently |
| Learn — the design centre | Predict, compare, explain, retry with opposite rotation | Two readings at the same step, one question and the curl equation | Explains why speed alone cannot predict spin |
| Investigate | Inspect neighbours and units | Signed values, finite differences, grid location and step | Reproduces one curl reading within rounding error |

Use progressive disclosure, not three separate workspaces. Free Play still opens directly. A lesson offers **Try it** → **Why?** → **Show calculation**. Opening or closing a layer preserves the scene. On Mac and iPad use a collapsible inspector; on iPhone use a compact readout and expandable sheet that can be dismissed without losing the selection.

## Release 1 — Speed and spin

**Smallest useful release:** one complete lesson on Mac, iPad and iPhone, one frozen reference reading, one movable probe, speed and signed curl legends, and an optional stencil explanation. Keep the default dye rendering and the other experiments available. Defer additional probe quantities until students can interpret these two.

### 1. Establish a numerical reference before drawing the wheel

- [ ] Read `Sources/Shared/ExperimentRecipes.swift`, `Sources/Shared/FluidSimulation.swift` and `Sources/Shared/Shaders.metal` together. Trace step-zero initialization, final velocity and curl, texture axes, grid offsets and the mapping from solver velocity to displacement per step.
- [ ] Add `Tests/Integration/test_probe_metal.py` and `Tests/Integration/ProbeHarness.swift` using the existing Metal harness conventions. Start with failing comparisons against the independent fields below. Run `python3 -m unittest -v Tests.Integration.test_probe_metal` before and after implementing sampling.
- [ ] Use cell coordinates, +x right, +y up, positive curl anticlockwise. The shader uses +y down. Transform the vector and negate the raw curl once at the educational boundary. Keep the current blue anticlockwise/orange clockwise palette. Label values in solver/grid units; do not claim SI or radians per second.
- [ ] Record a reproducible pair of interior sample cells for each rotation setting. Start near the left seed (0.35, 0.50) and one Gaussian width away (0.10). Check the actual combined field; choose points where speed increases while absolute curl decreases. Document exact cells, step and measured values in `docs/visual-fluid-lab-verification.md`. If step zero lacks valid curl, compute it from the seed velocity without stepping.

Reference cases in mathematical grid coordinates, away from boundaries:

| Velocity (u,v) | Speed | Curl ω | Local spin |
|---|---|---|---|
| (3,4) | 5 | 0 | 0 |
| (−y,x) | √(x²+y²) | +2 | +1 |
| (y,−x) | √(x²+y²) | −2 | −1 |
| (x,−y) | √(x²+y²) | 0 | 0 |

For unit cell spacing and mathematical components, the independent reference is:

```swift
func referenceCurl(left: SIMD2<Float>, right: SIMD2<Float>,
                   bottom: SIMD2<Float>, top: SIMD2<Float>) -> Float {
    ((right.y - left.y) - (top.x - bottom.x)) / 2
}
```

Use small integer fixtures exactly representable in half precision. For real fields, derive tolerances from texture quantization and display rounding. Mark the edge stencil unavailable where neighbours are missing. Show a fixed-location symbol for instantaneous spin, not a simulated floating object. If animation is exaggerated, label it illustrative; freeze it on pause and provide a static signed arc for Reduce Motion.

### 2. Make inspection stable across the lesson lifecycle

- [ ] Add failing cases to `Tests/Unit/SimulationStateTests.swift` and `Tests/Unit/RendererContactTests.swift`: inspect versus inject, tap outside the canvas, change field while paused, single step, restart, switch lessons and rapid repositioning.
- [ ] In `Sources/Shared/SimulationState.swift` and `Sources/Shared/SimulationTypes.swift`, store the selected cell, optional reference, depth and scale mode. Pinning pauses and snapshots A. Moving to B keeps A; advancing clears A so comparisons are always same-step. Restart clears samples, preserves display preferences and invalidates pending callbacks. Switching lessons clears locks and probes.
- [ ] In `Sources/Shared/Renderer.swift` and `Sources/Shared/Shaders.metal`, sample at cell centres from the current velocity and matching final curl. Use a small in-flight buffer, publish after GPU completion and discard outdated lesson/step/selection generations. Refresh on a paused tap without invoking `encodeStep`. Show “Sampling…” rather than the last cell’s values. No synchronous full-texture readback.
- [ ] Re-run unit and GPU checks. Compare the same seeded run at steps 0, 1, 100 and 600 with inspection enabled and disabled. Fields must match within the existing regression tolerance.

### 3. Connect the picture to the equation

- [ ] Add HUD scenarios under `Tests/UI/macOS/` and `Tests/UI/iOS/`: open vortices, inspect, pin A, move B, reveal calculation, step, restart, exit. Assert that inspection adds no dye, does not cycle the field and never changes the step on its own.
- [ ] In `Sources/Shared/FieldVisualization.swift` and `Sources/Shared/Shaders.metal`, draw an arrow for velocity and a signed wheel for ω/2. In `Sources/macOS/RenderViewController.swift` and `Sources/iOS/RenderViewController.swift`, route the explicit Inspect tool ahead of existing gestures. Provide keyboard or accessible cell movement, text direction and a way to jump to the two verified points.
- [ ] Add **Auto / Lock** per field. Capture the current speed maximum or symmetric curl extent, show ticks including zero, mark clipped values and give a zero field a finite fallback. Returning to Auto restores existing normalization. Field changes retain each lock for this experiment.
- [ ] Write the lesson in three reveals: “Which wheel will turn faster?” → “Speed measures motion past a point. Spin depends on differences across it.” → “ω = ∂v/∂x − ∂u/∂y; local spin = ω/2.” Show the four sampled components, spacing and substitution. Ask the learner to predict the sign after reversing one vortex.
- [ ] Run the platform matrix below. Capture a paired core/rim example and update `README.md` with the reproduction steps and units.

**Release decision:** Show the prototype to five people (target: one newcomer, three undergraduates, one advanced user). Without coaching, aim for four to place and compare probes, at least two of the three undergraduates to explain a new example correctly, and the advanced user to reconstruct the displayed curl. Record observations, not just preferences. If the wheel is mistaken for a travelling particle, revise the anchor and retest before adding layers. These are proposed usability checks, not completed results.

## Release 2 — Shape, area and paths

**Question:** Can a patch get much longer without getting bigger?

1. Extend **Stretching dye by stirring** with an optional sparse material grid and faint starting outline. Add `Sources/Shared/MaterialGrid.swift` to both app targets. Reuse the sampling convention in `Sources/Shared/ParticleSystem.swift` and `Shaders.metal`; preserve vertex identity instead of recycling markers. Break invalid segments at domain exits.
2. Highlight a cell and show A(step)/A(0). Sample along each edge, compute oriented polygon area, and flag invalid or under-resolved outlines. Compare coarse and refined edge sampling. Explain why a dye brightness threshold cannot measure material area.
3. In **Dye carried by a flow**, overlay a frozen streamline and a recent particle path. Give them different patterns and labels. Add a streakline only after the first distinction is clear.
4. Prototype luminous dye as a display-only option and LIC as a separate frozen-flow layer. Benchmark each against the existing renderer before enabling it during playback. Use arrows for direction. Disable decorative bloom in quantitative views.

**Exit:** Translation preserves spacing; rigid rotation preserves area within a documented integration tolerance; analytic area-preserving shear stretches the grid without changing area. Restart reproduces the initial grid. A learner can explain why a pathline can depart from a frozen streamline. Ship the grid independently if LIC is too expensive.

## Release 3 — Circulation and Green’s theorem

**Question:** Can a loop contain two strong vortices and have almost no net circulation?

1. Return to the vortex pair. Add labelled signed contours and a draggable, resizable circle with an anticlockwise arrow. Keep the circle inside the valid stencil region. Start with one core, then enclose both; compare same and opposite signs.
2. Add `Sources/Shared/CirculationMeasurement.swift` and GPU reductions in `Sources/Shared/Shaders.metal`. Independently integrate tangential velocity along the loop and signed curl over the enclosed area using the same snapshot and grid units. Weight partially covered cells. Do not derive one estimate from the other.
3. Display both estimates, absolute discrepancy and sample density. Reveal ∮ **u**·d**l** = ∬ ω dA after prediction. Avoid relative error near cancellation. Add arbitrary simple closed curves only after circles validate.

**Exit:** Uniform translation yields zero; rigid rotation (−Ωy, Ωx) yields 2Ωπr² for both integrals; reversing Ω reverses both signs. Record errors at multiple radii and sampling densities against analytic values. Agree a tolerance from those results before classroom use. A learner predicts cancellation for a symmetric opposing pair and explains why local spin can remain strong.

## After the first collection

| Next question | Work | Prerequisite |
|---|---|---|
| Where does incompressibility come from? | Step through projection, graph pressure residual and recompute divergence before/after | Verify the discrete operators separately; the pre-projection texture cannot represent the corrected field |
| What changes when one parameter changes? | Synchronized runs, shared scales, difference view, energy and enstrophy histories | Deterministic inputs, aligned snapshots, memory budget for two runs |
| What does viscosity do? | Diffusion, Taylor–Green decay, then walls, cylinder and Reynolds number | Validate physical scaling, boundary conditions and convergence before teaching calibrated quantities |
| What is hidden outside the slice? | Mac volume rendering linked to the existing 3D inspection plane | Profile rendering cost and distinguish integrated opacity from local concentration |

## Verification for each release

Run from the repository root. Use the Mac build before integration tests. Select an available iPhone and iPad simulator separately and set `UDID` to each identifier for the last command.

```bash
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO
python3 -m unittest discover -s Tests/Integration
xcrun simctl list devices available
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination "platform=iOS Simulator,id=$UDID" CODE_SIGNING_ALLOWED=NO
```

Require successful builds and zero unexpected failures; record skips and untested hardware explicitly. Check compact phone layouts, tablet rotation, Mac resizing, VoiceOver labels, larger text, Reduce Motion, keyboard access and physical two-finger gestures. Recheck Free Play, all three 2D lessons and Mac 3D entry/exit. Record hardware, OS, seed, step, numerical error and screenshots in the verification log.

Measure baseline and enabled GPU frame times on the same device and scene over three 600-step runs. Proposed budget: median of run p95 frame times within 10% of baseline for the probe. If exceeded, reduce readout frequency or overlay cost, never solver accuracy. Profile LIC separately. Commit each reviewed milestone only when authorized.

**First work session:** establish the four reference fields, verify the two seed locations and sketch the paused A/B readout. These results determine the exact lesson wording before building controls.
