# Fluid Lab: seven-release agent implementation plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Ship seven independently verifiable increments of FluidDynamicsMetal. Someone can play immediately, an undergraduate can predict and explain a result, and an advanced learner can reproduce the calculation.

**Architecture:** Keep one simulation and reveal three depths of explanation. Share Swift state, numerical contracts and Metal code between native clients. Observation is read-only; comparison and physical experiments get explicit, isolated simulation sessions. The Mac volume view uses the existing 3D state.

**Tech Stack:** Xcode 26+, Swift 6.2+ in Swift 6 mode, Metal, AppKit, UIKit, XCTest and Python-driven Swift GPU harnesses. No package manager required.

---

**Planning baseline:** 15 December 2026. All orders start **TODO**. This is an execution specification, not evidence of completed work. [Design report](../visual-fluid-dynamics.html) · [Lesson brief, reference stencil and usability protocol](2026-12-15-visual-fluid-lab.md). This file controls execution order and resolves scope ambiguities. Repository instructions and explicit user constraints take precedence.

## 1. Give this prompt to a coordinating agent

```text
Implement docs/plans/2026-12-15-fluid-lab-agent-plan.md from the first
unfinished order through G7. Read AGENTS.md, this plan and the latest ledger.
You may delegate the named work orders to agents. Use one coordinator and
one writer per file; do the same work inline if delegation is unavailable.
Start at B0 on a fresh run. Reconcile existing evidence on resume. Dispatch
only ready orders, verify the combined changes, and keep the ledger current.
Use the defaults here without asking me to choose routine design details.
Continue automatically after each verified gate. Preserve user changes.
Do not commit, switch branches, push, publish, install tools or erase data
without separate authorization. Do not claim unavailable hardware checks.
When blocked, continue independent work. At a true stop report the exact
failed gate, evidence, smallest unblock and next ready ID. End with a concise
list of shipped-in-workspace features, checks, open risks and evidence paths.
```

For a shorter assignment replace `G7` with `G1`, `G2`, etc. **Default first useful delivery: G1.** Completing G3 delivers the first educational collection. Gates certify a workspace candidate, not an App Store release.

| Gate | Learner question | Result required |
|---|---|---|
| G1 | Is fast motion the same as spin? | Verified two-point comparison on all 2D clients |
| G2 | Can shape change without area change? | Material grid, path comparison, ink and frozen LIC |
| G3 | Can two strong vortices cancel? | Independent boundary and area measurements |
| G4 | What does pressure correct? | Replayable projection trace and equation explorer |
| G5 | Which change caused that difference? | Matched A/B experiments and histories |
| G6 | How does viscosity change a flow? | Validated diffusion, walls, cylinder and Reynolds control |
| G7 | Where did the dye go? | Mac volume, slice and streamtube inspection |

## 2. Operating contract

**Coordinator owns** `FluidDynamicsMetal.xcodeproj/project.pbxproj`, shared integration edits, all test source lists, the ledger, `README.md`, and gate decisions. No competing edits to the same file. Default to serial execution. The only concurrent writers allowed are the Mac and mobile halves of a UI order after their shared API is frozen, or isolated new-file implementations with no shared edits. Use serial execution if isolation would require unauthorized branch or worktree changes. Serialize Xcode builds, simulator UI runs and GPU timings. Parallel read-only review is fine.

**Dependencies:** `Needs` is an AND list. Limit work to the requested gate and its recursive prerequisites. Start the first ready ID in printed order. Independent numerical orders can proceed when another branch is blocked; do not integrate against an unverified API. For example, when targeting G7, H1–H3 can run after G3 if F4 stalls. When targeting G6 they are out of scope. Every order's acceptance checks plus the common checks below are mandatory. No implicit human approval between orders.

**Worker prompt** (coordinator substitutes the bracketed values):

```text
Implement only [ID] from docs/plans/2026-12-15-fluid-lab-agent-plan.md.
Read sections 2–4, your order, its parent evidence [paths] and AGENTS.md.
Write only [paths]. Use [frozen API and coordinate contract]. First add a
failing behaviour check, capture why it fails, implement the minimum vertical
change, then rerun focused checks. Ask the coordinator for project/source-list
edits before compiling. Return changed paths, API changes, exact commands
and outcomes, numeric results, remaining risks and a five-step reproduction.
No commits, new scope, weakened assertions or unrelated cleanup.
```

**Ledger:** On execution create `docs/verification/fluid-lab/STATUS.md` with one row per order in this document. Only the coordinator writes it. Put evidence in `docs/verification/fluid-lab/<ID>.md`. Link logs, small representative captures and measurements; keep bulky build products outside versioned files. The gate report is the release verification log; link it from `docs/visual-fluid-lab-verification.md`. Use this schema:

```text
ID | state | owner | input revision + dirty-file digest | evidence | next action
state = TODO / ACTIVE / VERIFY / DONE / BLOCKED
evidence = date, OS/device/toolchain, seed/settings/step, changed paths,
           red result, green commands + counts/skips, observed vs expected,
           screenshots/timing if relevant, limitations, reviewer finding
```

On restart inspect `git status --short --untracked-files=all`, actual files, failed logs and latest evidence. Use `git rev-parse HEAD` plus hashes of relevant changed and untracked inputs; HEAD alone is insufficient. Reconcile interrupted ACTIVE work before retrying. Recheck affected gates after contract changes. Never discard a partial patch blindly. If the plan files are untracked, ensure any isolated worker can read them and its parent changes.

**Recovery:** Reproduce failures narrowly; distinguish baseline failures from regressions. Make up to two evidence-driven repair passes per failure, then get a fresh review or perform a distinct inline review. Retry only with new evidence. Mark unresolved work BLOCKED, include the failing command and smallest repair, then run remaining ready orders. An unavailable required build, target simulator, Metal device or numeric check blocks its gate. Missing physical touch hardware, exact-version runtime or volunteer feedback is separately **NOT TESTED**; keep a follow-up list and continue engineering. Never substitute simulator results for physical evidence. Escalate only permission, conflicting user work, unavailable prerequisites or a genuine change of requirements. Never silently relax a tolerance, disable a test or drop a required feature.

## 3. Shared contracts and file map

Paths below use `S = Sources/Shared`, `I = Tests/Integration`. Swift filenames without a directory belong in S. New names are proposed; reuse an equivalent implementation if already present. Each numerical order creates or extends `I/test_lab_<topic>.py` and its `.swift` companion, following `I/test_renderer_correctness.py`. For the probe use `I/test_probe_metal.py` and `I/ProbeHarness.swift` as in the brief. Test production kernels from the freshly built app metallib. Test math against independent CPU formulas, not a second invocation of production code.

| Owner | Permitted surface when assigned |
|---|---|
| State | `SimulationTypes.swift`, `SimulationState.swift`, `ExperimentRecipes.swift`, proposed value types; `Tests/Unit/SimulationStateTests.swift` |
| Renderer | `Renderer.swift`, `FieldVisualization.swift`, `Shaders.metal`, assigned observation code; `Tests/Unit/RendererContactTests.swift` |
| Solver | `FluidSimulation.swift`, `Slab.swift`, `ParticleSystem.swift`, approved kernels or new solver files |
| Mac UI | `Sources/macOS/RenderViewController.swift`, `Sources/macOS/AppDelegate.swift`, `Tests/UI/macOS/HUDUITests.swift` |
| Mobile UI | `Sources/iOS/RenderViewController.swift`, `Tests/UI/iOS/HUDUITests.swift` |
| 3D | `FieldVisualization3D.swift`, `Shaders3D.metal`, `InspectionState3D.swift`, `Camera3D.swift`, `VolumeField3D.swift`; renderer edits serialized |

**Before compiling new files:** add shared sources to both app targets and the Mac state test target where referenced. Search `Tests/Integration/*.py` for explicit `swiftc` lists and update all affected harnesses, including optimized builds. Match Metal entry names, texture formats, buffer indices and Swift/Metal alignment. Keep `StaticData`/`BufferData` aligned; prefer separate inspection uniforms. Avoid unrelated project rewrites.

**Snapshot contract:** use immutable Sendable values. The following is the minimum interface shape, not a mandate to duplicate existing types.

```swift
struct LabSnapshotID: Equatable, Sendable {
    let generation: UInt64   // new simulation, adjustment, reset or resize
    let step: Int            // completed logical step represented by textures
    let selection: UInt64    // invalidates superseded requests
}
struct ProbeReading: Sendable {
    let id: LabSnapshotID
    let cell: SIMD2<Int32>   // texture column and row, zero based
    let velocity: SIMD2<Float> // right/up, solver units
    let curl: Float?         // nil when centred stencil is unavailable
    var spin: Float? { curl.map { $0 / 2 } }
}
```

- Convert pointer → drawable pixels → `Renderer.viewport(in:)` → texture coordinates once; reject letterbox regions. Convert y-down storage to y-up mathematics once. Positive displayed curl is anticlockwise (blue); negative clockwise (orange). Cell spacing is one for 2D solver diagnostics. Do not mix normalized coordinates and cell derivatives. Physical mode has its own explicit units.
- Read `velocity.ping` and `finalCurl.ping` after reset or the accepted step, never `confinementCurl`. `Renderer.draw` saves a pre-step counter; tag results with the actual represented step. Respect ping/pong swaps. Use `drawPresentationOnly(in:)` for paused edits without consuming steps, contacts or tracer history. Step-driven measurements must also work without a drawable.
- Bound outstanding buffers by available in-flight slots. Capture only safe immutable values in completions, publish on MainActor after success, reject obsolete generations and older results. Coalesce running observations; show their step. Exact comparisons require pause. On failure clear stale output, disclose unavailable values and keep the base scene usable. No synchronous full-field CPU readback in interaction paths.
- Keep 600-step 2D lessons and the 1,200-step Mac 3D preview intact. Preserve Free Play defaults, gestures, focus, preview dismissal, restart rules and accessibility. New tools are opt-in. New experiments use distinct IDs and their own explicit duration. Use native controls, text alternatives, signed labels and stable accessibility IDs `lab.<feature>.<action>`.

## 4. Common execution and gate checks

For each feature: (1) capture the parent baseline; (2) add the acceptance test and confirm its intended failure; (3) implement state and math before UI; (4) run the focused tests and inspect fixture values; (5) review the integrated diff against the question; (6) record evidence. For baseline, research and gate orders capture measurements rather than manufacturing failing tests. An agent may split a large order into these checkpoints and resume from evidence.

Run in the repo root. Shell function for the following commands:

```bash
labx() {
  xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme "$1" \
    -configuration Debug -destination "$2" CODE_SIGNING_ALLOWED=NO "$3"
}
labx FluidDynamicsMetalOSX 'platform=macOS,arch=arm64' build
labx FluidDynamicsMetaliOS 'generic/platform=iOS Simulator' build
labx FluidDynamicsMetalOSX 'platform=macOS,arch=arm64' test
python3 -m unittest discover -s Tests/Integration
xcrun simctl list devices available
```

Select available supported iPhone and iPad simulator IDs from that output into `PHONE` and `PAD` respectively. Never reuse stale IDs.

```bash
labx FluidDynamicsMetaliOS "platform=iOS Simulator,id=${PHONE:?select iPhone}" test
labx FluidDynamicsMetaliOS "platform=iOS Simulator,id=${PAD:?select iPad}" test
git diff --check
```

For focused GPU work rebuild Mac first, then `python3 -m unittest -v Tests.Integration.test_probe_metal` or the corresponding `test_lab_<topic>` module. For state run Mac tests; for UI run the affected destinations. **Every G order** runs the entire matrix above on the integrated tree, requires successful commands, zero unexpected failures, no skipped required coverage, and checks untracked files too. Record failures and skips by name. Do not mistake zero discovered tests for success.

**Every UI order** implements a prediction, a manipulation, a short explanation and optional calculation on both platforms unless labelled Mac-only. Capture paused and running states; verify compact portrait, landscape, iPad rotation, Mac resizing, keyboard focus, VoiceOver labels, Reduce Motion and large text. Exercise restart, field change, foregrounding, pending Step, rapid tool toggles and mode exit. Check that panels do not inject input. Gate reviewers verify screenshots and label unperformed checks honestly.

**Every gate** updates the user guide with an exact reproduction, reviews mathematical labels, reruns existing Free Play, lessons and Mac 3D transitions, and records a distinct reviewer or inline-review verdict. Compare read-only diagnostics on/off at steps 0, 1, 100 and 600 on the same device; require unchanged simulation/tracer outputs within existing tolerances. For performance use an optimized build without Metal validation, same drawable and device, one warmup then three matched 600-step runs, median of run p95 GPU times and peak allocation. Disabled tools must not run extra passes. Probe budget ≤1.10× baseline. Other overlays target ≤1.25×; if over, reduce presentation sampling or offer frozen-only expensive layers. Retain measurement accuracy. Record before/after results and actual fallback. Grade learning separately using the companion brief’s five-person protocol; do not invent learner feedback.

## 5. Work orders

### B0 — Establish a reproducible starting point
Needs: none

Coordinator: inventory dirty files, Xcode/Swift/Metal availability, schemes, simulator IDs and prior verification docs. Run §4. Capture the two vortex presets, seed settings, step-zero field statistics, baseline 600-step timings and HUD images. Record the shader stencil, velocity displacement factor and relevant reset/render call order. **Pass:** reproducible baseline with no unexplained failures affecting the next orders. Preserve unrelated failures in a separate ledger entry.

### A1 — Numerical truth set
Needs: B0

Numerics, probe harness: generate 256² constant translation, both rigid rotations and saddle flow from the brief. Compare interior curl against the independent four-neighbour formula using quantized inputs. For exactly representable small integer fixtures require exact 0, +2, −2 and 0; test edge rejection. Scan the actual seeded pair for each sign, find a core and faster rim with smaller absolute curl, and record cell indices plus velocities and curl. **Pass:** both pairs survive displayed rounding; the sample labels come from these fixtures, not invented values.

### A2 — Selection, pinning and scale state
Needs: B0

State: introduce `LabInspection.swift` and unit-test Inspect/Off, Core/Rim jumps, selection generations and independent speed/curl Auto/Lock. Pin pauses, waits for the represented step, then saves A; move B without changing A. Step/resume clears A. Restart clears readings, retains locks; lesson change clears both. Invalid cells never inject. **Pass:** test stale completion after resize/restart, zero ranges, switching fields and pending steps, including an in-flight pin.

### A3 — GPU sampling bridge
Needs: A1, A2

Renderer: implement `ProbeSampler.swift` and a small compute result for velocity, final curl and four neighbour components. Follow §3; independently recompute the displayed stencil from returned components. On busy slots retain only the newest request. **Pass:** verify step 0 and 1, rapid movement, delayed/out-of-order completion, no drawable, simulated failed command and cold restart. Sample matches A1 within half-precision rounding; no stale UI or leaked slots.

### A4 — Wheel, arrow and comparable legends
Needs: A3

Renderer: render a fixed-location arrow and wheel, static arc on pause or Reduce Motion, signed direction label and optional illustrative animation using local spin ω/2. Lock the current nonnegative speed maximum or symmetric curl extent; show ticks, zero and clipped values. **Pass:** image samples match the existing palette, constant speeds retain colour across changing maxima when locked, zero is finite and switching Auto restores adaptive scaling.

### A5 — Ship the teaching interaction
Needs: A4

Mac UI and mobile UI: expose Inspect in Two interacting vortices and as an explicit Free Play tool. Route Inspect ahead of injection, pause and cycling; restore gestures on exit. Add `lab.probe.pin`, `.core`, `.rim` and `.calculation` under the same prefix. Implement the brief’s prediction → two readings → stencil → opposite-sign retry. **Pass:** UI automation navigates both verified pairs without precision tapping, compares on one step, dismisses the inspector and resumes. Cover both letterbox axes and display scaling.

### G1 — Speed and Spin candidate
Needs: A5

Coordinator: run §4. Reconstruct one reading by hand from the visible neighbour values within displayed rounding. Record core/rim captures, opposite rotation, timing and accessibility results. Verify the wheel is anchored and the speed arrow can be long with zero spin. Hand off the snapshot contract and measured error floor.

### B1 — Material transport
Needs: G1

Solver, `MaterialGrid.swift`, topic `grid`: seed a centred 8×8-cell lattice at lesson reset with stable IDs and eight subdivisions per edge. Advance with the same velocity sampling, direction and step displacement as passive markers, once per accepted step even when hidden. Never recycle or connect escaped nodes. **Pass:** zero flow stays fixed, constant flow travels the predicted distance, restart reproduces coordinates, paused redraw is inert and hidden/visible runs agree.

### B2 — Shape and area
Needs: B1

Renderer and state, topic `grid`: draw deformed lines plus a faint starting outline. Compute signed polygon area for a selected cell using ordered boundary samples; compare four versus eight subdivisions. Flag exits, degenerate/self-intersecting outlines or >1% sampling disagreement as unreliable. **Pass:** analytic translation, rotation and unit-determinant shear preserve sampled polygon area within 0.1% on exact transformed fixtures. Report actual integration drift separately, including an under-resolved case.

### B3 — Paths, ink and engraved flow
Needs: G1

Renderer, `FlowLines.swift`, topic `lines`: trace frozen streamlines with midpoint steps of half a cell in both directions, stopping at boundaries, negligible speed or 512 steps. Contrast dashed instantaneous curves with solid recent tracer histories. Add a deterministic noise LIC pass using a bounded symmetric kernel, cached by snapshot and viewport, and a luminous dye transfer function. Keep artistic effects out of measurements. **Pass:** constant flow straight, rotation tangent, zero flow finite, manufactured changing flow separates paths; frozen LIC stable across redraws and invalidated after Step. No requirement for animated LIC or multiple dye species.

### B4 — Guided grid and path experiments
Needs: B2, B3

Both UIs: add Grid, Select Cell and area ratio to Stretching; Streamline, Trail and a shared seed to Advection. Add Ink and Engraved style options with a plain field fallback. Explain why brightness is not material area and why a frozen line is not a history. **Pass:** a learner can select a cell without drawing, compare start/current, see unreliable state and toggle styles while paused without reseeding.

### G2 — Shape and Paths candidate
Needs: B4

Run §4. Save mild/strong stirring at equal steps, one steady and one changing-flow comparison, area refinement table and render costs. Confirm quantitative views suppress bloom. If LIC exceeds budget retain it as a cached paused layer.

### C1 — Independent circulation estimators
Needs: G2

Numerics, `CirculationMeasurement.swift`, topic `circulation`: start with a circle fully inside the valid stencil. Integrate bilinear tangential velocity counterclockwise with midpoint quadrature; independently reduce final curl times cell coverage using subcell sampling. Accumulate in Float32, CPU reference in Double. Compare 128/256/512 boundary samples and 4×4/8×8 coverage. **Pass:** for radii 12, 24, 48 cells, translation gives zero within 0.001 solver circulation units; rigid rotation ±1 matches ±2πr² within 1% at finest settings, both routes. Report absolute discrepancy near zero. Test subcell centre shifts and invalid radii.

### C2 — Signed contours and loop interaction
Needs: C1

Renderer and state, topic `circulation`: generate reproducible signed curl contours at ±25%, ±50%, ±75% of a locked symmetric range; handle saddle cells deterministically. Add a centre handle, radius handle, direction arrows and enclosed shading. Reuse A3 invalidation; compute only on valid snapshots. **Pass:** radial test contours enclose the right signs, zero fields remain uncluttered, invalid loops show no numeric result, stale results cannot cross a drag or reset.

### C3 — Discover Green’s theorem
Needs: C2

Both UIs: add One core/Both cores presets, draggable circle and accessible radius/centre controls. Prompt for the opposing pair prediction before showing ∮u·dl and ∬ω dA side by side, then error, units and resolution. **Pass:** mirrored opposite-sign seeds yield near-cancellation relative to a single core; same signs reinforce. Capture observed ratios and ensure the explanation does not assert exact cancellation in arbitrary flows.

### G3 — First educational collection
Needs: C3

Run §4 and reproduce all three lesson journeys from launch. Publish fixture tables, controls, limits and three annotated examples. Confirm no reading uses adaptive colour values as numerical inputs. This is the recommended first distribution candidate.

### D1 — Capture one projection without changing it
Needs: G3

Solver, `ProjectionTrace.swift`, topic `projection`: while paused arm Capture next step. On exactly one accepted step copy stage snapshots before slab reuse: transported dye/velocity, forced velocity, confinement, pre-projection divergence, pressure and corrected velocity. Keep pressure at 0, 1, 5, 10, 20, 40 iterations; record actual initializer and boundary rules. Cap storage to one step. **Pass:** trace off allocates no snapshots; capture consumes one step; browsing, clearing or restarting cannot mutate fields or replay forces.

### D2 — Distinguish residual from divergence
Needs: D1

Numerics, topic `projection`: derive the actual discrete pressure operator and right-hand side from `Shaders.metal`. Compute RMS residual and separately recompute pre/post divergence from velocity; include boundary policy and pressure gauge. Compare with a Double CPU stencil applied to captured quantized data. **Pass:** zero input stays zero, manufactured pressure recovers its discrete RHS within rounding, and one nontrivial fixture shows improvement. Report plateaus; do not require monotonic reduction or equate residual with divergence.

### D3 — Equation Explorer
Needs: D2

Both UIs: add a stage list, iteration selector, common-scale before/after and residual plot. Map local change, advection, pressure, external force and incompressibility to actual evidence; distinguish transported fields from isolated derivatives. Label enhancement and damping as numerical choices and viscosity as conceptual until F2. **Pass:** users can replay all stored stages at fixed step, recover from unavailable capture, and close without disturbing transport.

### G4 — Solver inspection candidate
Needs: D3

Run §4. Check CPU/GPU comparisons, bounded trace memory over repeated capture, pressure sign, residual labels and no regressions to the default 40 iterations.

### E1 — Paired deterministic sessions
Needs: G4

Solver and state, `ComparisonSession.swift`, topic `comparison`: create independent 256² A/B resources from the same recipe and seed; allow exactly one difference: initial speed, rotation sign or pressure iterations 10 vs 40. Use one transport clock and one logical acceptance for both. No live hand input. Restart both on parameter change. **Pass:** identical cases agree at 0/1/100/600; no shared writable textures, no one-sided advance on failed preparation, clean recovery to one session.

### E2 — Difference and histories
Needs: E1

Renderer, `FlowDiagnostics.swift`, topic `comparison`: render A, B and vector difference A−B with matched coordinates and shared ranges. Reduce ½Σ|u|²ΔA and ½Σω²ΔA on GPU for each step, storing at most 601 labelled entries per side including step 0. **Pass:** equal sessions give zero, swapping negates the difference, constant (3,4) gives energy 12.5 times domain area, zero interior enstrophy. State the edge convention. Paused redraws never append samples.

### E3 — Matched experiment controls
Needs: E2

Both UIs: side by side on wide layouts, A/B/Δ switch on compact screens. Show changed parameter, shared step, common scale, history cursor and numeric values. Preserve sessions on rotation and release B on exit. **Pass:** synchronized step/restart/completion, chart values accessible without colour, pressure comparison isolated from speed controls, low-memory fallback preserves A or recovers to an explained clean restart.

### G5 — Comparison candidate
Needs: E3

Run §4. Record equal-run evidence, one causal example, peak allocations and dual-session timing against two serial equivalent advances. Reduce draw frequency rather than changing one solver's step count.

### F1 — Specify and verify a physical reference
Needs: G5

Numerics, `docs/physical-2d-contract.md`, topic `physical`: define a separate dimensionless solver on a staggered grid with matched divergence/gradient, density 1, explicit Δx, Δy, Δt, ν and boundary conditions. Start with periodic [0,2π]², u=sin x cos y, v=−cos x sin y, amplitude exp(−2νt). Use Double reference, ν=0.01 and 0.1 at t=1, grids 32²/64²/128². Set exact final time with shortened last step. **Pass:** independent reference checks zero mean, divergence and energy ratio exp(−4νt); record stability limits and convergence norms before GPU work.

### F2 — Periodic viscous solver
Needs: F1

Solver, `PhysicalFluid2D.swift`, new `Physical2D.metal`, topic `physical`: implement Float32 face velocities, conservative momentum transport, centred diffusion and a pressure projection with compatible operators and gauge. Begin with second-order centred fluxes and projected RK2. Enforce Δt·max(|u|/Δx+|v|/Δy) ≤0.4 and νΔt(1/Δx²+1/Δy²) ≤0.4; substep or pause with diagnostic on instability. Disable legacy damping and enhancement. **Pass:** finite, finer grids reduce L2 velocity error for both cases, finest relative error <2%, post-projection RMS divergence <10⁻⁴ in reference units. Verify against F1, not just screenshots.

### F3 — Wall boundary benchmark
Needs: F2

Solver, `PhysicalBoundaries.swift`, topic `walls`: add periodic streamwise channel, impermeable no-slip walls, constant driving acceleration g. Check steady u(y)=g·y(H−y)/(2ν) with H=1, ν=0.1, g=0.8. Start from rest and separately test persistence of the analytic profile. **Pass:** at t=8 relative profile L2 error <2% on 64 cells across the gap, normal wall flux negligible (<10⁻⁵ of peak reference speed), error decreases under refinement. Report mass balance.

### F4 — Cylinder benchmark
Needs: F3

Solver, `CylinderExperiment.swift`, topic `cylinder`: implement a no-slip solid mask with blocked face fluxes and a pressure operator respecting the mask. Use a documented channel benchmark: 2.2×0.41, centre (0.2,0.2), diameter 0.1, parabolic inlet mean U=1, no-slip walls, pressure outlet, ν=UD/Re. Compare Re=20 and 100, 10 and 20 cells per diameter, fixed small initial asymmetric perturbation. Log wake transverse velocity, inlet/outlet flux and grid sensitivity. **Pass:** no penetration, time-averaged flux mismatch <1% after transient, steady low-Re wake and sustained alternating high-Re signal for five cycles, dominant frequency within 15% across resolutions. Extend observation before diagnosing a transient. If unmet block the shedding claim and G6; never script the effect.

### F5 — Physical experiment interface
Needs: F4

Both UIs: expose Taylor–Green, channel and cylinder as separate experiments with time, resolution, units, viscosity and derived Re. Change only ν for cylinder presets; restart on change. Plot analytic vs measured decay/profile and wake signal. Explain why a legacy step count and motion damping cannot be converted to viscosity. **Pass:** end-to-end preset tests, bounded substeps per draw, responsive cancel/restart, no changes to existing 2D defaults or promised real-time rate.

### G6 — Physical modelling candidate
Needs: F5

Run §4. Publish equation, discretization, boundary, convergence and time-to-result tables. Review analytic constants and units separately. Block promotional claims outside tested regimes. G7 development may proceed independently of this numerical review.

### H1 — Mac volume reference
Needs: G3

3D, topic `volume`: read `docs/3d-inspection-contract.md` and `docs/3d-numerical-contract.md`. Reuse the camera and existing 64³ dye texture. Implement ray/box intersection, front-to-back premultiplied compositing with opacity 1−exp(−κcΔs), and early termination. Default stays Slice. **Pass:** empty cube transparent, misses clean, uniform cube matches analytic opacity within 0.01 away from silhouettes at two sample sizes, camera inside/outside and grazing rays finite.

### H2 — Slice, clip and streamtubes
Needs: H1

3D, `Streamtubes3D.swift`, topic `volume`: add clip plane linked to selected slice and an explicit combined mode respecting opaque slice occlusion. Trace sparse instantaneous tubes through a frozen 3D velocity field with midpoint integration, at most 32 seeds × 128 segments, stop at domain exit/near-zero velocity. **Pass:** constant flow yields straight tubes, zero flow none, hidden tracers still advance, camera reversal respects depth, changing plane does not alter simulation.

### H3 — Mac inspection journey
Needs: H2

Mac UI only: offer Slice, Volume, Combined, clip and tube controls. Ask whether dye leaving a plane disappeared; compare the volume without stepping. Preserve focus, orbit/zoom, keyboard shortcuts, restart semantics and Continue in 2D recovery. Lower ray count during drag and restore quality on release, leaving solver resolution fixed. **Pass:** UI tests cover entry, resize, plane swap, reset camera, restart, simulated allocation failure and return to 2D. Mobile builds without 3D controls.

### G7 — Integrated laboratory
Needs: G6, H3

Run §4 plus a complete 1,200-step Mac preview and repeated 2D/3D transitions. Compare the default slice and tracer occlusion against baseline. Record volume quality/performance and verify the educational distinction between local concentration and accumulated opacity. Audit G1–G6 evidence against the final tree, rerunning invalidated checks. Finish with a release matrix, open manual checks and exact commands to resume any blocked work.

## 6. Boundaries of this assignment

Keep the existing native app structure. Arbitrary expression parsing, freehand self-intersecting integration loops, turbulent spectra, new 3D solvers, cloud features, automatic publishing and external dependencies are outside this plan. Record interesting follow-ups separately. If a new finding invalidates an assumption, document the smallest compatible correction and the evidence; ask only when it changes the agreed educational outcome or requires authorization.
