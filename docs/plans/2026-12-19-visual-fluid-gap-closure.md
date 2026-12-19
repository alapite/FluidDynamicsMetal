# FluidDynamicsMetal: closing the visual mathematics gaps

**Implementation plan · 19 December 2026 · baseline `7787ab2` · all work orders initially TODO**

[Original design](../visual-fluid-dynamics.html) · [Assessment](../visual-fluid-dynamics-assessment.md) · [Prior verification](../verification/fluid-lab/G7.md)

**First useful delivery:** create a vortex in Free Play, pause, compare local spin, measure circulation, release a grid, then advance exactly one step. The learner keeps the same fluid, camera, field and step throughout inspection. No lesson switch, reset or invisible advance is acceptable.

## Instructions to the implementing agent

Copy this prompt with the plan:

```text
Implement docs/plans/2026-12-19-visual-fluid-gap-closure.md in this checkout.
Read AGENTS.md, this plan and docs/verification/vision/STATUS.md if present.
Start at the first ready unfinished order. Default scope is all stages; if
given a stopping gate, include its prerequisites. Work sequentially inline.
Use the defaults and numerical contracts here. Reconcile existing work before
editing. Preserve unrelated changes. Do not commit, switch branches, install
tools, publish or erase data without authorization. Keep the ledger current.
Run the narrow checks for each order, then its gate. Continue automatically
after a pass. If blocked, record the evidence, isolate unfinished UI and
continue independent orders. Do not weaken tests or invent human evidence.
On interruption, leave the next concrete action, files and command. Report
what works, what failed, what was not tested and where evidence lives.
```

### Delivery order

Each numbered order depends on earlier orders **within its stage**, unless marked independent. The table gives minimum cross-stage dependencies. Execute in table order by default. A gate is the union of that stage's order checks and the common gate below. Passing a gate means a workspace candidate, not permission to release.

| Gate | Requires | Deliverable | New focused suite suffix |
|---|---|---|---|
| V0 | — | Baseline, reproducible evidence, fixtures | `baseline` |
| V1 | V0 | Same-scene instruments and native navigation | `workspace` |
| V2 | V1 | Local mathematics, magnifier and equation terms | `operators` |
| V3 | V1 | Three lines, arbitrary circulation and histories | `instruments` |
| V4 | V2 | Quantitative field styles and contours | `fields` |
| V5 | V3 | Two inks, slow playback and moving texture | `ink` |
| V6 | V3, V4 | Prescribed flow, double gyre, moving observer and reversal | `prescribed` |
| V7 | V0 | Four additional validated physical experiments | `physical` |
| V8 | V1, V3, V7 | General comparison and spectra | `comparison` |
| V9 | V0 | Mac vortex ring, lit volume and vorticity surfaces | `volume` |
| V10 | V1–V9 | Integrated journeys, accessibility and learner evidence | `journeys` |

If one independent physical preset or visual layer fails, leave it unexposed, mark that order BLOCKED and continue the others. V8's legacy comparisons can start without V7. V10 automation can run on available features; incomplete gates stay visible.

## Common implementation and verification rules

**Locations.** Paths below use bare filenames for `Sources/Shared/`. New filenames are suggestions; extend an existing type where appropriate. Shared Swift and Metal compile into both apps. Check target membership in `FluidDynamicsMetal.xcodeproj/project.pbxproj`, Swift 6 actor isolation and explicit Swift source lists in `Tests/Integration/*.py` (especially `lab_harness.py`). Register new Metal function names where pipelines are built. Match Swift/Metal offsets, strides, alignment and buffer indices; add a layout assertion for new shared structs. Keep Mac-only controls out of iOS menus. No new packages are required.

**Ownership.** `SimulationState.swift` owns choices and transitions. `LabPanel.swift` builds shared descriptions and dispatches actions. `Sources/{macOS,iOS}/LabPanelView.swift` and both `RenderViewController.swift` files render native controls and route input. `Renderer.swift` schedules work; `FluidSimulation.swift` owns the teaching solver. Keep auxiliary textures in a separate instrument/session owner. Use `LabReadback.swift` and the renderer's existing completion patterns. Never synchronously wait for GPU output on a normal draw. Publish UI changes on the main actor.

**Sampling.** One accepted solver advance produces one history entry, including a single-step request with no drawable. A redraw, paused resize, overlay toggle, GPU retry or delayed completion produces none. Tag samples with session generation, step, grid size and selection revision. Ignore stale results; append histories in step order. Retire GPU resources only after their last command completes. Show “Pending”, “Unavailable: reason” or a graph gap rather than zero or an old reading. Avoid full-field CPU copies during playback. Allocation failure must leave the underlying simulation usable.

**Numerical honesty.** Legacy 2D uses cells and steps, y up, centred differences at spacing 1, 20 red-black sweeps/40 passes. Use full curl for ω; only the wheel uses ω/2. The physical solver uses staggered faces, L and T. Prescribed fields have an explicit clock and no solved pressure. Never silently share stencils, unit labels or elapsed time between solvers. Arithmetic below is a design target; verify against the actual implementation before exposing it.

**Every learner-facing order** needs: a short question, a reproducible starting state, one change, a prediction before the guided answer, a plain-language explanation, units, a worked calculation where applicable and a limitation. Free Play permits immediate readings. Provide stable `vision.<feature>.<action>` accessibility IDs, text alternatives for plots, keyboard/button alternatives to gestures and a Reduce Motion path. Preserve existing IDs and defaults. Add a reproducible README example and update the relevant numerical contract when a feature passes.

### Commands and evidence

Run from the repo root with Xcode 26+, Swift 6.2+, Apple Silicon and the Metal Toolchain. Check `xcodebuild -version`, `xcrun swift --version`, `xcrun -f metal` and `xcrun simctl list devices available`. Use installed iPhone and iPad simulators, preferably iOS 26; record actual names, OS and IDs. Missing tools are blockers for affected checks only.

```bash
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
python3 -m unittest discover -s Tests/Integration -p 'test_vision_workspace.py' -v
python3 -m unittest discover -s Tests/Integration -p 'test_lab_grid.py' -v
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination "platform=iOS Simulator,id=$PHONE_ID" CODE_SIGNING_ALLOWED=NO
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination "platform=iOS Simulator,id=$PAD_ID" CODE_SIGNING_ALLOWED=NO
python3 -m unittest discover -s Tests/Integration -v
git diff --check
```

Set `PHONE_ID` and `PAD_ID` to the selected UDIDs. Replace `workspace` with the table suffix and `grid` with the named regression below. Create `Tests/Integration/test_vision_<suffix>.py` plus `Vision<Name>Harness.swift` using `LabHarnessTestCase`, `LabHarnessSupport.swift` and `test_lab_grid.py` as examples. Assert nonzero test counts, harness success, finite metrics and bounds; a screenshot alone proves no numerical claim. Build Mac before running GPU tests so `default.metallib` is current. Finish simulator UI tests before bundle integration checks. Do not shut down a simulator that was already running.

- **Per order:** write a failing fixture or reproducible before-case, implement the smallest working slice, run the focused checks, then review against the acceptance paragraph. Add pure state tests under `Tests/Unit` and native journeys in `Tests/UI/{macOS,iOS}/HUDUITests.swift`. Use `-only-testing:` with actual target/class names from the project for focused XCTest.
- **Per gate:** both builds, focused suite, affected prior regression suites, Mac state tests and affected UI journeys on each supported platform; `git diff --check`. Run the whole matrix at V0 and V10. Reuse unchanged baseline evidence within a gate. Mac UI requires an unlocked interactive session. Record unsupported checks as NOT TESTED.
- **Observation invariant:** run identical scripted inputs twice with optional tools off/on. Compare raw velocity, dye, pressure, curl, particle positions/history and existing active tracer buffers bitwise at steps 0, 1, 100, 600 where supported. Compare common state only; new instrument-owned buffers may differ. Include pause, reset, rapid selection, resize, mode exit and one simulated allocation failure. For alternate solvers compare at identical physical times or accepted steps. Never alter baseline physics to make an overlay pass.
- **Performance:** on the same host, resolution and seed, warm up 60 frames, measure 300 frames in each of five alternating baseline/candidate pairs without validation. Record median GPU busy time per step, p95 frame time and peak allocation. Target median paired ratio ≤1.10 disabled, ≤1.25 for a standard 2D overlay. For expensive optional visuals record their own cost and enforce the fallbacks below. Repeat 20 enter/exit cycles; after draining, investigate sustained growth or retained new resources. Separate timing from correctness tests.
- **Evidence:** keep raw output in `.build/vision/<order>/`. Write concise tracked reports in `docs/verification/vision/Vn.md` and one `STATUS.md` table: `ID | depends | state | revision + dirty paths | checks/results | evidence | next action`. States: TODO, ACTIVE, PASS, BLOCKED, NOT TESTED. Record reference values, observed errors, hardware and exact commands. A test that fails twice needs investigation; label BASELINE only with matching pre-change evidence. Keep a failed first run even when a rerun passes. Never raise a tolerance merely to get green.

## V0 — Establish what works before changing it

**0.1 Inventory.** Record `git status --short`, `git rev-parse HEAD`, tool versions and available destinations. Read [the assessment](../visual-fluid-dynamics-assessment.md), [prior ledger](../verification/fluid-lab/STATUS.md), [physical contract](../physical-2d-contract.md) and [volume contract](../3d-volume-contract.md). Initialize the ledger with every order in this document. Map existing implementations to them; verify rather than rebuild anything already present. Capture the two schemes' test results and complete integration baseline. Historical failures are leads, not automatic exemptions.

**0.2 Reference kit.** Add deterministic CPU Double fixtures on 256×256, 320×180 and 181×319 grids. Use cell centres relative to the domain centre. Include rest, translation `(2,−1)`, rigid rotation `a(−y,x)`, saddle `a(x,−y)`, dilation `a(x,y)` with `a=1/64`, and pressure `3x−2y+7`. Generate expected results analytically, independently of shader code. Record canonical lesson core/rim values, circulation, grid area, projection traces and pre-change GPU costs. Save reference arrays as metrics/hashes for same-host comparisons, not cross-device golden pixels.

**Pass:** a cleanly repeatable runner distinguishes changed data from a redraw; baseline failures, costs and missing environments are explicit. Reuse `test_lab_gate.py`, `test_probe_metal.py` and `test_renderer_correctness.py`.

## V1 — Keep the same fluid under every compatible tool

**1.1 Geometry first.** Add `GridGeometry2D` with width, height, per-axis inverse dimensions, viewport and conversions between view points, normalized coordinates, cell centres and integer indices. Convert y exactly once. Reject letterbox taps; clamp the exact upper edge to the last valid index. Audit `LabTools.swift`, `MaterialGrid.swift`, `FlowLines.swift`, `CirculationMeasurement.swift`, `LabToolsEngine.swift`, `Renderer.swift` and `Shaders.metal` for `256`, `128`, width-only division, square bounds and hard-coded seeds. Free Play uses view bounds, not the fixed lesson dimensions. Normalize x by width and y by height. Define circles and distances in cell units; scale the default centred square lattice to half the shorter side. Retain the lesson's original 64…192 extent.

**Check:** round-trip first, last and central cells at 1×/2×/3× view scales on all V0 shapes. Test a letterbox, an edge and tiny dimensions. A circle remains circular in cell space. Disable tools with insufficient stencil margin and show why.

**1.2 Decouple visibility, editing and evolution.** Replace scattered `offersGrid/Paths/Loop/Probe` decisions with one tested capability table in `SimulationState.swift`. Free Play and all legacy 2D lessons support all four. Keep lesson-specific predictions and presets only where meaningful. Physical, comparison, prescribed and 3D sessions expose only explicitly validated tools. Use one active input owner (`brush`, `probe`, `gridCell`, `seed`, `loop`); visibility is independent. Selecting a second editor ends the first gesture and clears queued brush contacts, not its overlay. Preserve the old “loop turns Inspect off” behaviour for active editing; keep a previously pinned reading visible at the same step. Make the active tool and return-to-brush action obvious.

**1.3 Release without reset.** In `FluidSimulation.encodeReset/encodeStep/encodeResample` and the renderer's seed reset path, retain automatic lesson tracers and add lazy Free Play allocation. Release or reseed at the current step using a command that writes only tracer resources. Record release step and initial area. Advance allocated tracers once after pressure correction, even hidden. Reset clears samples, pins and history. On a real grid-size change, invalidate incompatible histories and reseed affected tools with a visible “Grid resized” notice; preserve the fluid through the existing resample path. A display-only resize must not reseed. Distinguish Free Play's accepted steps from the 600-step lesson limit.

**1.4 Native navigation.** Keep the launch demonstration and uncluttered Free Play default. Add three reversible views of the current scene: Explore (brush and playback), Learn (one guided question), Investigate (layers, instruments and equations). Reuse `LabPanelItem`; on wide Mac/iPad show collapsible experiment/layer controls left, inspector right and equations above playback. On compact widths use a toolbar and a dismissible contextual sheet. Overlay panels rather than changing the underlying simulation bounds. Preserve scroll/focus, active field, camera and step. Keep transport and “Hide panels” accessible at large text sizes.

**Pass:** automate the first-delivery journey on Mac, iPhone and iPad. Assert unchanged state hashes until Step, then one advance, one grid update and no stray injection. Repeat on portrait/landscape, resize and 1,000 Free Play steps. Run `test_lab_grid.py`, `test_lab_lines.py`, `test_lab_circulation.py`, `test_probe_metal.py` and `test_lab_gate.py`. Record the learner protocol in V10 now and seek observations early if participants are available.

## V2 — Turn the selected point into a mathematics inspector

**2.1 Sample and magnify.** Extend `ProbeSampler.swift`, `LabInspection.swift` and `Shaders.metal`. Fetch final velocity, centre and four neighbours, current pressure and neighbours from one completed step. Report pressure relative to the same spatial mean as the display; no solved pressure before the first projection. Compute `J = [[uₓ,uᵧ],[vₓ,vᵧ]]` from centred differences `(right−left)/2` and `(top−bottom)/2`. Display `tr J`, `ω=vₓ−uᵧ`, `S=(J+Jᵀ)/2`, and `∇p`. Recompute final divergence from corrected velocity; `FluidSimulation.divergence` is pre-projection. Use a 3×3 magnifier with selected neighbours, arrows, numbers, substituted expression and stored-versus-recomputed result. Explain boundary handling; do not invent missing neighbours.

**2.2 Draw one selected glyph plus the wheel.** For a small illustrative interval τ, expand a circle by `exp(τ tr J/2)` in radius; draw a strain ellipse along eigenvectors of S with radii `r exp(τ λᵢ)`. Bound `τ max |λᵢ| ≤ 0.4`, label the exaggeration and leave numeric values unscaled. Isotropic strain has no preferred axis. Draw `∇p` and `−∇p` with distinct labels; the latter is the unit-density legacy pressure correction per unit step. Use a fixed outline and static end shape when paused or Reduce Motion is enabled. Never divide by a zero vector.

**2.3 Acceleration and equation selection.** Capture the previous corrected velocity before advection overwrites it, only while needed. Compute local change `(uₙ−uₙ₋₁)/Δt`, convective term `J uₙ`, and their sum as a first-order material-acceleration estimate. No valid pair means “Need one more step”. In `ProjectionLab.swift`, `ProjectionTrace.swift` and `LabPanel.swift` map selectable terms to measured fields, not just prose. Use transported→forced and forced→confined differences for input and enhancement. Label transport-stage deltas as including numerical damping/interpolation. Show `u*−u_corrected` beside corrected velocity on one scale, with pre/post divergence locked together. Exclude boundary overrides from the gradient identity. Viscosity is conceptual in legacy mode; in the physical lab show the actual face-centred `ν∇²u` with wall ghosts. Mark unavailable terms explicitly.

**Pass:** V0 fixtures give rotation curl `2a`, divergence 0, saddle eigenvalues `±a`, dilation divergence `2a`, pressure gradient `(3,−2)` and rotation acceleration `−a²(x,y)`. Test a time-varying uniform velocity for local change. Compare to Double reference on stored input values within two destination-format ULPs plus `1e−5` absolute for simple stencils. Check pressure correction before half rounding or include its measured rounding bound. Verify the wheel uses half curl. Run `test_probe_metal.py` and `test_lab_projection.py`.

## V3 — Complete geometric experiments and live instruments

**3.1 Streakline.** Add an ordered 1,024-marker ring alongside the existing seed trail. On release add one marker; each accepted step advect older markers using the same corrected velocity and trajectory rule as the seed, then append one at the fixed source. Connect present positions in release order, breaking at exits and never across the ring seam. Distinguish dashed streamline, solid pathline and dotted streakline by style and text. Reseeding clears only that seed's histories. Provide a show/hide control for each line.

**Check:** constant translation aligns all three over their shared extent within 0.1 cell. A switch from horizontal to vertical translation separates the frozen line from earlier emissions. Test pause, reseed, boundary exit and wrap after 1,025 releases.

**3.2 Freeform circulation.** Preserve circles and add a closed polygon editor: tap vertices or draw, undo, close, drag vertex, translate, scale and clear. Include a button-driven rectangle preset and vertex nudge controls. Simplify at 0.25-cell tolerance, cap at 256 vertices, reject intersections, degeneracy and segments outside the existing valid margin. Normalize to counterclockwise orientation once. Integrate bilinearly sampled velocity along each segment using midpoint panels of length ≤0.5 cell at medium quality. Independently sum final signed curl times fractional cell coverage using subcell point-in-polygon tests at 4×4, 8×8, 16×16. Restrict work to the bounding box; coalesce drags and finalize on release. Report both integrals, absolute error and resolution, never relative error near cancellation.

**Check:** translation gives zero; rigid rotation gives `2a × area` within 1% for a ≥32-cell-wide rectangle and triangle at fine resolution. Verify reversed input, concavity, invalid bow tie and cancelling vortex pair. Retain `test_lab_circulation.py`.

**3.3 Histories.** Generalize `FlowDiagnostics.swift` reductions and `LabPlotSeries`. Record energy `½Σ|u|²ΔA`, enstrophy `½Σω²ΔA`, total dye, maximum speed, mean/max absolute corrected divergence and selected material area ratio. Use a 2,048-sample ring for unbounded sessions. Preserve full lesson histories. Plot true step/time coordinates and gaps; provide cursor, units and accessible min/latest/max. Use signed linear plots for signed quantities; exclude zero from log transforms. Define a concentration-uniformity score `1−Var(c)/Var(c₀)` only after an explicit nonuniform baseline; invalidate on injection/reset. Explain that numerical smoothing and dye loss also change it. Add a normalized two-ink mixing measure in V5.

**Pass:** exact constant/zero fixtures, CPU sums within `1e−4` relative plus `1e−6` absolute on small fixtures, no duplicate samples after pause/resume, bounded memory and no stale samples after reset. Run `test_lab_lines.py`, `test_lab_comparison.py` and `test_lab_gate.py`.

## V4 — Generalize scientific rendering

**4.1 Scales and contours.** Move contour settings out of loop ownership into `FieldVisualization.swift` plus shared state. Preserve the existing curl preset. Support pressure relative to mean, speed, signed curl and plain dye. Store per-field Auto/Lock/Manual ranges, units and clipping indicators independent of probe visibility. Use a symmetric zero-centred range for signed fields. Share one range across A/B; label the difference scale separately. Handle constant fields without division by zero.

Implement marching squares at cell centres with linear edge interpolation, deterministic equality rules and a bilinear asymptotic decider for saddle cases. Offer 4/8/12 levels or positive numeric spacing, capped at 32 levels. Use bounded tiled output or a per-pixel contour shader while moving; never allocate worst-case segments for a whole large grid. Stitch and label paused lines at readable intervals, skipping overlaps and panel bounds. Provide numeric legend, sign/style key and arrow overlay. Preserve raw readings under colour and style changes.

**4.2 Vortex anatomy.** Reuse V2 derivatives for `Q=(uₓ−vᵧ)²+(vₓ+uᵧ)²−ω²`. Label positive as strain dominated, negative as rotation dominated, zero neutral; show units and the incompressible 2D assumption. Add “Where will this grid stretch?” with the grid overlay. For streamfunction contours, initially permit only validated incompressible fields: expose the analytic streamfunction from V6 when available; for a periodic, zero-mean solved flow solve `∇²ψ=−ω` with `u=ψᵧ, v=−ψₓ`, remove the constant null mode and report reconstructed velocity error. Suppress the streamline claim when relative L2 error exceeds 2% or boundary assumptions fail.

**Pass:** affine scalar planes yield straight levels within 0.1 cell, saddle topology is stable, constant fields have no spurious lines, clipping is visible and locked colours stay identical for equal values. Rigid rotation and saddle yield `−4a²` and `+4a²`. Verify Taylor–Green streamfunction tangency and legacy curl preset. Run `test_lab_circulation.py` and `test_renderer_correctness.py`.

## V5 — Make motion and mixing easier to see

**5.1 Two inks.** Preserve Plain and existing Ink. Add opt-in “Two inks” in Free Play. Use a separate two-channel passive dye slab, zeroed on first enable with a visible release time. Advect both channels using the same velocity, interpolation and fading as legacy dye; route each existing scalar deposition to the selected turquoise or amber channel without a second force. Keep legacy dye and its history intact. Provide reproducible paired ribbon strokes, separate plain channel views, raw legends and a “Clear inks” control. For nonnegative channels A,B display overlap `Σ2 min(A,B)/Σ(A+B)` (unavailable for no dye), explaining its dependence on unequal totals. Test disjoint, equal and absent ink.

**5.2 Presentation.** Compose in linear colour with bounded exposure, then optional half/quarter-resolution separable bloom with a soft threshold. Never feed glow into statistics or contours. Add 1×, ½×, ¼× playback by scheduling fewer accepted advances, never changing solver Δt, brush strength per accepted step or step count. Queue a tap once, flush on pause/cancel and respect Step. Disable decorative animation under Reduce Motion.

**5.3 Moving LIC.** Keep cached full-quality paused LIC. Prototype half-resolution moving LIC using short symmetric streamline integration, advected seeded noise with small deterministic refresh and a generation-keyed history. Refresh on accepted steps only. Test every second step if needed; fall back to paused-only when median GPU ratio exceeds 1.25 or resources fail. Display the active quality and reason. A fallback protects playback but does not count as verified continuous LIC.

**Pass:** playback rates give identical solver data at equal accepted steps for identical step-indexed inputs. One-channel deposition leaves the other empty. Bloom changes only display pixels. Uniform horizontal flow elongates noise horizontally; no flicker while paused. Run `test_lab_lines.py` and `test_renderer_correctness.py`.

## V6 — Prescribed mathematics and moving observers

**6.1 Session.** Add `PrescribedSession2D` using the physical session's isolated open/close pattern. Pause and retain the original scene. Label “Prescribed velocity — no momentum solve”. Start at t=0 with a 256² grid on `[−1,1]²`, rotation `(−y,x)`, saddle `(x,−y)` and translation. Sample analytic fields at cell centres; use RK4 for marker trajectories, initially Δt=1/120 T, substep to limit motion to 0.5 cell. Stop trajectories at open boundaries with a reason. Use world spacing for derivatives, aspect-correct overlays and V1–V4 instruments. Disable pressure and forcing claims.

**6.2 Double gyre.** On `[0,2]×[0,1]` use 256×128, `A=0.1`, `ε=0` or `0.25`, `Ω=2π/10`, `b=ε sin(Ωt)`, `f=bx²+(1−2b)x`, `ψ=A sin(πf)sin(πy)`. Use **`u=−ψᵧ, v=ψₓ`** for this conventional gyre; give V4 `−ψ` to match its convention. Run 20 T. Release a vertical grid/stripe near x=1. Compare steady and oscillatory separators. Test no normal boundary flow, analytic divergence zero and fourth-order trajectory convergence away from exits.

**6.3 Playground.** Add two expression fields for `u(x,y,t), v(x,y,t)` with presets. Parse only literals, variables, π, parentheses, unary signs, `+ − * /`, integer powers 0…8 and `sin`, `cos`, `exp`. Use a bounded parser (256 characters/component, depth 16, 128 operations); never execute entered source. Compile to validated stack instructions for CPU reference and Metal evaluation. Reject division by zero, nonfinite values, excessive substep needs or invalid input with location; retain the last valid scene. Find isolated critical points by bracketing both components in a cell, refining a bilinear root and classifying Jacobian eigenvalues; mark degenerate roots uncertain. Verify rotation centre, saddle origin, translation with none and bad input.

**6.4 Ride and reverse.** Toggle a fixed crosshair and a following parcel; show synchronized traces of local change, convective term and the finite difference along the trajectory. Pan only the view, offer a stationary camera under Reduce Motion. For reversal store the exact time schedule and immutable field parameters. Integrate in reverse using `−u(x,T−s)` at every RK stage. Compare returned markers and a separately semi-Lagrangian-advected dye patch to the original outline. Report marker RMS distance and normalized dye L1 error; halve Δt to isolate trajectory error, refine the dye grid separately. A separate labelled diffusion experiment must use a validated diffusion operator. Never reverse only the final snapshot.

**Pass:** one full rigid rotation returns interior markers within 0.01 cell; the saddle preserves area before exit; an unsteady forward/reverse test beats negating the final field by at least 10× in marker RMS. Verify the analytic material derivative and explain residual dye blur. V4 and V6 may connect analytic contours here without a circular dependency.

## V7 — Expand physical experiments one benchmark at a time

**7.1 Shared method.** Read [physical-2d-contract.md](../physical-2d-contract.md). Extend `PhysicalBoundaries.swift`, `PhysicalFluid2D.swift`, `Physical2D.metal`, `PhysicalLab.swift` and `PhysicalLabSession.swift`. Keep the staggered grid, matched projection, stage-specific pressure warm starts, existing time-step bounds and final shortened step. Add independent Double references under `Tests/Integration` following `PhysicalReference.swift`. For each order below: validate initialization and ghosts first, run coarse/fine references, compare GPU at the same time, then expose only passing presets with a prediction and plot. Require finite states, contract residuals, wall-normal flux below `1e−5` of characteristic speed and an error table. Do not expose exploratory parameters as calibrated. Orders 7.2–7.5 are independent after 7.1.

**7.2 Couette.** Unit square, periodic x, ν=0.1, no drive, bottom stationary, top U=1. Set tangential ghost `2U−u_inside` at every stage, normal face zero. Start from rest and separately from `u=Uy/H`. Run to 8 T at 16/32/64 cells across. Plot `u(y)` against the exact steady line. Require <1% relative L2 error at 64 and no measurable crossflow above `1e−5 U`. Check transient at t=1 against `U[y/H + Σ 2(−1)^n sin(nπy/H) exp(−ν(nπ/H)²t)/(nπ)]`, n=1…64, with decreasing error.

**7.3 Lamb–Oseen.** Use a centred vortex on `[−4,4]²`, circulation 1, ν=0.05, initial age 1 T, 64/128/256 cells across. Reference `vθ=(1−exp(−r²/(4ν(t+1))))/(2πr)`, zero at origin. Supply analytic time-dependent velocities at open faces and compatible projection conditions; verify net boundary flux before projecting. Compare annular velocity and peak curl at t=0, 0.5, 1 inside r≤2. Require relative velocity L2 <3% at 256, decreasing under refinement, and peak curl within 5% of `1/(4πν(t+1))`. A periodic copy is not the isolated exact solution.

**7.4 Kelvin–Helmholtz.** Doubly periodic unit square, `u=tanh(30(y−0.25))` below 0.5, `u=tanh(30(0.75−y))` above; `v=δ sin(2πx)`, δ=0 or 0.05, ν=0.001. Run to 1 T on 64/128/256. Plot transverse kinetic energy and signed curl. Check the unperturbed crossflow stays below `1e−5` RMS, perturbation grows before t=1 and total energy does not spuriously grow by >1%. Compare early transverse energy at t=0.25 and 0.5 to an independently refined Double run; require <5% relative error at the finest grid. Label late roll-up qualitative, not turbulence.

**7.5 Lid-driven cavity.** Unit square, stationary side/bottom walls, lid U=1, ν=0.01 (Re=100). Reuse moving tangential ghosts, close all normal faces, document stationary corner convention and pressure gauge. Run 32/64/128 until `||u(t)−u(t−1)||₂/max(||u(t)||₂,1e−12)<1e−5` for three successive unit intervals, cap 100 T. Compare vertical u and horizontal v centreline profiles to Ghia, Ghia & Shin (1982), Tables I–II, Re=100, DOI `10.1016/0021-9991(82)90058-4`. Record sampled coordinates and source in the fixture; use interpolated face velocities. Require RMS error <0.03 U at 128 and improvement from 32. If reference data cannot be verified, leave the preset experimental and blocked.

For a self-contained Re=100 regression use these interior samples from those tables, in ascending position. Compute the RMS separately for each component. Preserve all digits in the fixture; any expanded dataset must be checked against the publication.

```text
y along x=0.5: 0.0625   0.1719   0.2813   0.4531   0.5000   0.6172   0.7344   0.8516   0.9766
u/U:          -0.04192 -0.10150 -0.15662 -0.21090 -0.20581 -0.13641  0.00332  0.23151  0.84123
x along y=0.5: 0.0625   0.1563   0.2266   0.5000   0.8047   0.8594   0.9063   0.9531
v/U:           0.09233  0.16077  0.17507  0.05454 -0.24533 -0.22445 -0.16914 -0.10313
```

**Pass:** each advertised preset reaches the validated endpoint through the actual session, displays the same trace as the harness and restores Free Play intact. Run `test_lab_physical.py` after boundary changes. Record time, grid, error, stability and supported settings in the physical contract.

## V8 — Compare causes, resolutions and energy scales

**8.1 Legacy comparison.** Extend `ComparisonLab.swift` and `ComparisonSession.swift` with zero-versus-current swirl and mirrored Free Play input. Clone full current solver state including pressure warm start and tuning; pause while creating B. Route one immutable step-indexed contact batch to both; never inject twice into A. Keep shared camera, scales, pause, step, restart and A−B convention. Store a bounded restart snapshot, not an unlimited event log. Verify identical parameters yield bit-identical fields and zero difference; changing only swirl first affects the confinement stage. On failed B allocation preserve A.

**8.2 Physical comparison.** Start from two validated presets differing only in viscosity or resolution. Use separate sessions; advance both to common sample times spaced 0.1 T with shortened terminal substeps. Compare only equal domain, boundaries, units and time; block legacy grid comparisons without a physical time mapping. Restrict fine scalar cells by area averaging and face fluxes by face-length weighting to the coarse grid before differencing. Compare Taylor–Green decay against the exact curve and establish refinement behaviour. Display native step counts separately. Test identical grids, 2:1 resampling of constant/linear data, mismatched domains and different completion times.

**8.3 Energy spectrum.** Start with periodic, uniform, square physical data only. Reconstruct velocities at centres, subtract means, use a separable normalized 2D FFT (Accelerate on a bounded paused snapshot is sufficient). Sum `½(|û|²+|v̂|²)` in integer-radius wavenumber shells with correct negative-frequency weighting. State whether the plot is mean or integrated energy. Check Parseval to `1e−5` relative versus the same centred fluctuation field, a single sine mode, a constant field and Taylor–Green's diagonal modes. No cascade claim from one image.

**Pass:** run `test_lab_comparison.py` and `test_lab_physical.py`. Demonstrate one mirrored drag, one synchronized physical refinement and one spectrum with accessible numeric summaries.

## V9 — Extend Mac 3D without losing the precise slice

**9.1 Ring recipe.** Read [3D numerical](../3d-numerical-contract.md) and [volume](../3d-volume-contract.md) contracts. Add a separate Mac recipe in `ExperimentRecipes3D.swift` and the existing 3D mode selector. Use cube-centred unit coordinates, ring axis z, radius 0.22, core width 0.055, initial z=−0.15. Seed toroidal dye `exp(−((r−R)²+(z−z₀)²)/w²)`. Initialize co-located azimuthal vorticity from that profile; recover velocity with a discrete vector potential (`−ΔA=ω`, `u=curl A`) using compatible boundaries and the existing projection. Handle the axis without division by zero. Use the current solver's grid and velocity units; scale the initial peak to 0.25 cell/step and verify projection residuals. Keep the original advection preview unchanged.

Implementation default: subtract `(0.5,0.5,0.5)` from the contract's unit-cube positions. Solve once at reset on CPU in Double with edge-centred vector potential, zero tangential A and zero normal derivative of its normal component at walls. Use the 7-point negative Laplacian and conjugate gradients to relative residual `1e−8`; take oriented edge circulation divided by face area to obtain each MAC face velocity. Zero normal boundary faces, rescale peak speed to `0.25 h/dt` (`h=1/64`, `dt=1/60`), then run the existing reset projection. Cache the validated immutable seed off the draw path.

**Check:** no NaN, bounded divergence per existing contract, axial symmetry at reset, dye centroid displacement ≥2 cells along the axis before wall contact within 120 steps. Reversing circulation reverses displacement. Report dye loss and core spread. If it disperses without translating, investigate resolution and initialization; do not add a hidden push. Label the result qualitative.

**9.2 Surfaces and lighting** (independent of 9.1). In `VolumeField3D.swift`, `VolumeRenderer3D.swift`, `Shaders3D.metal` and `InspectionState3D.swift`, derive centred `|curl u|` from actual 3D velocity locations. Add a locked threshold and first-crossing ray isosurface with interpolated hit depth, gradient normal and guarded zero-gradient shading. Add optional ambient plus diffuse directional lighting to volume colour while preserving Beer–Lambert opacity. Respect slice occlusion, clipping, tube depth, camera and drag-quality restoration. Keep unlit Slice as default; use a separate numeric legend for the surface. Skip optional lighting during drag if necessary.

**Pass:** a synthetic sphere intersects within one voxel of analytic depth; rigid rotation yields constant curl magnitude in the interior. Compare unlit baseline slice pixels, all clip directions and front/back occlusion. Exercise restart, 20 mode transitions, the original 1,200-step preview and resource failure. Run `test_lab_volume.py`, `test_fluid3d.py` and `test_inspection3d_state.py`; record integrated performance separately. iOS remains 2D.

## V10 — Verify the combined laboratory

**10.1 Automated journeys.** Run the full V0 matrix and compare failures individually. Automate V1's same-scene journey, probe→magnifier→equation, three-line comparison, polygon cancellation, locked pressure contours, paired inks, prescribed reversal, physical profiles, synchronized comparisons and Mac ring inspection. Assert numeric readouts, step counts and restored state, not just control existence. Exercise background/foreground, rotation, small windows, large text, keyboard reachability, panel dismissal, Reduce Motion, GPU failure and rapid mode changes. Review memory/performance with combinations, not only single overlays.

**10.2 Human evidence.** Prepare `docs/verification/vision/HUMAN.md` at V1. Provide a blank results table with task, device/OS, participant role, unaided outcome, elapsed time, misconception, assistance, severity and retest. Check physical iPhone/iPad gestures, real VoiceOver, macOS 26, display contrast and whether faint ink remains distinguishable. Record only observed outcomes. Invite a newcomer, calculus student, physics undergraduate, engineering student and experienced CFD user when available.

Give each participant the same tasks without naming controls: find where spin is greatest; explain speed versus spin; distinguish a path from a frozen streamline; stretch a parcel and explain area drift; explain damping versus viscosity; interpret residual versus divergence. Ask for a prediction before revealing each result. Score each 0 (unable), 1 (with help), 2 (unaided and correct). Target at least four of five unaided on the first four tasks; report the advanced tasks separately by background. This is formative feedback, not a statistical learning claim. Fix repeated navigation failures and incorrect scientific interpretations; retest affected tasks. Without people or hardware, leave those rows NOT TESTED and continue automated work.

**10.3 Closeout.** Update README navigation, units, verification commands and experiment catalogue. Write a new dated assessment beside the original, preserving the historical baseline. For each of its ten priorities link a concrete journey, source, test, measured outcome and remaining limitation. Include outstanding manual checks, disabled fallbacks and blocked presets. A feature is complete only when its working UI, numerical evidence and failure behaviour match its claim.

### Coverage index for future reviews

| Assessment gap | Orders |
|---|---|
| Same fluid, three depths, cross-platform controls | 1.1–1.4, 10.1–10.2 |
| General grid, wheel, geometric operators and magnifier | 1.2–1.3, 2.1–2.2 |
| Equation terms, pressure decomposition and material derivative | 2.3, 6.4 |
| Streaklines, arbitrary loops, diagnostics and mixing | 3.1–3.3, 5.1 |
| Contours, scale locks, vortex anatomy and streamfunction | 4.1–4.2, 6.2 |
| Luminous dye, slow motion and continuous LIC | 5.1–5.3 |
| Double gyre, expressions, ride and reverse | 6.1–6.4 |
| Couette, Lamb–Oseen, shear instability and cavity | 7.1–7.5 |
| Comparison inputs, physical resolution and Fourier spectrum | 8.1–8.3 |
| Ring, illuminated volume and vorticity surfaces | 9.1–9.2 |
| Learner, accessibility and device validation | 0.1–0.2, 10.1–10.3 |
