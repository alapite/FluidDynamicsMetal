# Investigation: incomplete pressure projection and the 10-iteration runaway

Date: 2026-12-17. Branch `fluid-lab-g1` at 043f0d2, with no production code changed. This is an investigation, not a gate.

## Questions

This investigates two findings from the G5 report.

1. **Incomplete projection.** One step's 40 red-black passes remove only 26–80% of the divergence (D2 fixture table).
2. **The 10-iteration runaway.** At 10 pressure iterations, Stretching (Strong) runs away. At step 600, B's energy is 12.9× A's and its enstrophy is about 550× A's, and B's energy keeps rising after forcing ends.

## Method

The tool is `tools/investigation/PressureInvestigationHarness.swift`, run by `tools/investigation/pressure_investigation.py`. It compiles against the production sources and the built Mac Debug metallib.

- **Replica step.** The tool rebuilds the production step pass by pass with `FluidSimulation.pass`, so the pressure stage can be swapped: pass count, ω, warm or zero start, and 16-bit or 32-bit pressure.
- **`sanity`** (log: `logs/pressure-investigation-sanity.log`). For 120 steps of all three lessons, the replica and a runtime-compiled copy of the red-black kernel are **bitwise equal** to the production `encodeStep` in velocity, dye and pressure. The runtime gradient pass, used by the 32-bit pressure variants, is bitwise equal to the production gradient.
- **Reproduces G5.** The stability run reproduces the G5 numbers exactly. At 40 passes E = 3.04e4 and Z = 182; at 10 passes E = 3.90e5 and Z = 1.01e5.
- **`projection`.** Captures u*, b and the warm-start pressure at the D2 fixture steps, then re-solves them on the CPU in Double. Columns:
  - SOR at 40 to 2560 passes;
  - CG to convergence on the solver's own equation;
  - a least-squares solve with the operator the correction actually applies, labelled "consistent";
  - variants with 16-bit storage;
  - a GPU solve with a 32-bit pressure iterate.
- **`drift`.** Pressure mean, max |p| and mean(b) over 600 steps.
- **`stability`.** 600-step runs of 34 pressure-stage variants across all lessons. Records energy E, enstrophy Z, interior divergence, grid-scale share and edge-band share. Writes step-600 images.
- **`loop` and `loop256`.** The solve–correct feedback on its own: a linear map with transport off, analysed by power iteration on (u, p). Run on a 96² grid for ω and pass-count surveys, and on 256² at ω 1.9.
- **`endurance`.** 3000-step runs at 40 and 24 passes.

All divergence figures are the interior RMS (cells 2…N−3) of the production central-difference divergence. All logs are in `logs/pressure-investigation-*.log`.

## Finding 1: what limits the divergence removed in one step

### Evidence

From `logs/pressure-investigation-projection.log`, at the warm-started steady-state captures (step 99→100):

| Capture | before | GPU 40 (production) | same, 32-bit pressure | converged solve of the solver's equation | consistent solve | velocity storage floor |
|---|---|---|---|---|---|---|
| Advection | 3.84e-4 | 2.08e-4 | 1.52e-4 | 1.22e-4 | 6.1e-6 | 8.9e-5 |
| Vortices | 6.10e-4 | 1.10e-4 | 7.95e-5 | 5.81e-5 | 2.7e-6 | 5.2e-5 |
| Stretching | 4.99e-3 | 1.78e-3 | 7.47e-4 | 6.72e-4 | 8.4e-6 | 2.3e-4 |

The 299→300 captures show the same ordering. A CPU model that keeps pressure and velocity in half precision reproduces the GPU column to 3 significant figures in every row, so the decomposition below is the GPU's own behaviour.

### Causes, largest first

1. **Stencil mismatch (dominant; independent of the number of iterations).** The solver relaxes the compact 5-point Laplacian. The divergence and gradient passes are central differences, though, so the correction actually applies the wide 2-cell Laplacian.
   - Solving the solver's equation exactly (CG, relative residual 1e-11) leaves 6.7e-4 in Stretching. Plain SOR in Double already reaches 7.1e-4 at 40 passes and stops improving after about 80.
   - A pressure solved for the operator the correction actually applies removes **98–99.9%** (the "consistent" column).
   - So the D2 "% removed" figure is capped well below 100% by the discretisation (an "approximate projection"), not by the solver.
2. **16-bit pressure storage (the main avoidable loss; largest in Stretching).**
   - Stirring drives |p| up to 13 (25 at 10 passes), where half-precision spacing is 7.8e-3 to 1.6e-2.
   - Keeping only the pressure iterate in 32-bit float cuts the post-projection divergence by 26–58%: Stretching 1.78e-3 → 7.47e-4, Advection 2.08e-4 → 1.52e-4, Vortices 1.10e-4 → 7.95e-5.
   - It has no effect on stability (see Finding 2).
3. **16-bit velocity storage (floor).** Storing even an exactly projected velocity in half precision leaves 5e-5 to 2.3e-4 of divergence. That is 13% of what remains after the production step in Stretching, and 43–47% in Advection and Vortices.
4. **Convergence (only right after a reset).**
   - From a zero start, ω 1.9 needs many passes. For Vortices 0→1: 2.58e-4 at 40 passes, 1.11e-4 at 80, 3.9e-5 converged.
   - Once warm-started, convergence is no longer the limit: going from 40 to 2560 passes changes the result by under 5%.

### Ruled out

- **Neumann incompatibility and drift of the pressure mean.** mean(b) stays at 1e-11 to 1e-9. The pressure mean stays between −0.005 and −0.15 and does not grow (`logs/pressure-investigation-drift.log`).
- **Confinement.** The lessons run with swirl = 0.

### Not re-measured

The earlier D2 observation that the residual rises in the first sweeps from a zero start was not measured again here. It is consistent with the complex SOR eigenvalues described in Finding 2.

## Finding 2: the runaway is a numerical instability, not physics

### Evidence

From `logs/pressure-investigation-stability.log`, at step 600:

| Run | E | Z | ‖∇·u‖ | grid-scale share |
|---|---|---|---|---|
| Stretching Strong, production ω 1.9, warm, 40 passes | 3.04e4 | 182 | 6.4e-4 | 0.001 |
| … 30 / 24 / 20 passes | 3.03e4 | 184–186 | 6.6–7.4e-4 | 0.001 |
| … **16** passes | 2.80e5 | 1.76e4 | 0.91 | 0.05 |
| … **10** passes (G5's B) | 3.90e5 | 1.01e5 | 1.75 | 0.26 |
| … 10 passes, 32-bit pressure | 3.89e5 | 9.9e4 | 1.74 | 0.25 |
| … 10 passes, **ω 1.0** (Gauss–Seidel), warm | 1.40e4 | 91.7 | 1.1e-2 | 0.000 |
| … 10 passes, ω 1.5, warm | 2.88e4 | 163 | 5.1e-3 | 0.001 |
| … 10 passes, ω 1.9, **zero start** | 540 | 20.4 | 1.1e-3 | 0.008 |
| Advection, 10 passes | 3.76e5 | 8.67e4 | 1.72 | 0.25 |
| Vortices (same / opposite), 10 passes | 3.94e5 / 3.90e5 | ~1.0e5 | 1.75 | 0.26 |
| Advection, **20** passes | 2.13e4 (40 passes: 1.01e4) | 21 (27.2) | 0.157 (2.4e-4), rising ~10× per 100 steps | 0.001 |
| Vortices, **20** passes | 1.35e4 (40 passes: 2.95e3) | 10.3 (16.5) | 0.150 (1.1e-4), rising | 0.001 |

### What the evidence shows

- **It is the solver, not the lesson.** At 10 passes, every lesson and every setting ends in the same state: E ≈ 3.8e5, ‖∇·u‖ ≈ 1.7, max |u| ≈ 12 cells/step and a 25% grid-scale share. In `captures/stretching-strong-10-passes-step600.png` the vorticity is uniform grid-scale noise over the whole domain; `captures/stretching-strong-40-passes-step600.png` shows the expected stirred vortices.
- **Onset.** Stretching at 10 passes departs from the 40-pass run between steps 40 and 60, while forcing is still on. Advection departs within its first 40 steps with no forcing at all.
- **It is not precision.** A 32-bit pressure iterate changes nothing.
- **It needs both a warm start and ω > 1.** Zero start is stable at any count, and so is ω ≤ 1.5 at 10 passes.

### Mechanism (`logs/pressure-investigation-loop*.log`)

With transport switched off, the solve–correct loop alone grows. Growth per step on 256², ω 1.9, warm start:

| Passes | 16 | 20 | 22 | 24 | 28 | 32 | 40 |
|---|---|---|---|---|---|---|---|
| Growth per step | 1.205 | 1.031 | 1.000 | 1.000 | 1.000 | 1.000 | 1.000 |

On 96², the loop never grows with a zero start or with ω ≤ 1.5. At ω 1.8 it grows below 10 passes, and at ω 1.95 it grows up to 30 passes.

**Simple model.** It reproduces every threshold above, including the ~21-pass boundary at ω 1.9 and the slow ~3%/step growth at 20 passes seen in the Advection and Vortices runs.

- The warm start re-applies the part of last step's pressure that the truncated solve fails to remove: a factor s per mode, after k sweeps.
- With pressure potential φ left in the velocity, one step is (φ, p_prev) ↦ (s(φ − p_prev), s·p_prev + (1−s)φ). Its eigenvalues are μ = s ± √(s² − s).
  - For 0 ≤ s < 1, as with Gauss–Seidel, |μ| = √s < 1: the loop is stable. My earlier note assumed this case and was wrong to conclude that warm start could not cause growth.
  - Over-relaxed SOR gives most modes complex eigenvalues of magnitude ω − 1. After k sweeps, s rotates through negative values, and the loop has |μ| > 1 whenever s < −1/3.
- This gives instability when **(ω − 1)^(passes/2) > 1/3**, that is, passes < 2·ln 3 / ln(1/(ω−1)):

| ω | Predicted threshold (passes) | Measured |
|---|---|---|
| 1.9 | 20.9 | grows at 20, stable at 22 |
| 1.8 | 9.8 | grows at 8, stable at 10 |
| 1.5 | 3.2 | stable at 4 |
| 1.95 | 42.8 | grows at 30, borderline stable at 40 on 96² |

The runaway saturates rather than overflowing. This is plausibly because semi-Lagrangian bilinear advection cannot create values outside its neighbours' range, but that part is not tested.

### Production margin

40 passes is about 2× the 21-pass threshold. Its 3000-step endurance runs show the divergence steady or falling in all three lessons: Advection 2.4e-4 → 1.2e-4, Vortices 1.1e-4 → 9.7e-5, Stretching 6.4e-4 → 1.6e-4 (`logs/pressure-investigation-endurance.log`). 24 passes also held for 3000 steps. **The production solver is not at risk.**

## What this means for the shipped Lab

- **G5's "Pressure iterations" comparison** shows a solver instability, not "less converged, so more divergence". The copy says "fewer pressure iterations leave more divergence", which describes the mechanism wrongly. G5.md attributes B's growth to "uncorrected divergence". The cause is the warm-start feedback.
- **The comparison is offered in all three lessons**, and Advection and Vortices blow up the same way (E 3.8e5 against 1.0e4 and 3.0e3). The G5 causal table measured only Stretching.
- **The Equation Explorer's "% removed"** is capped by the stencil mismatch, so the shortfall it shows is mostly discretisation, not too few iterations.

## Options

**A. Correct the copy and the docs only; no solver or setting change.**
- Say that B is numerically unstable: reusing last step's pressure with an over-relaxed shortcut amplifies an error each step, and the noise comes from the solver, not the fluid.
- Say that "% removed" is limited by the grid's difference operators.
- Correct G5.md and E1.md and add the Advection and Vortices measurements.
- Cheapest. This keeps a real numerical-methods lesson, now described correctly.

**B. Make the comparison show the intended effect.** Use plain Gauss–Seidel (ω 1.0) for B's 10 passes. It is stable, leaves 17× A's divergence in Stretching (1.1e-2 against 6.4e-4) and halves the energy.
- This changes two things in B (pass count and ω). It needs a per-run relaxation value in place of the `pressureRelaxation` constant, plus updated E1/E3 tests and copy.

**C. Optional accuracy gain: store pressure in 32-bit float** (r32Float).
- 26–58% less post-projection divergence, no stability effect.
- r32Float is also 4 bytes per texel, like today's rg16Float, but the timing cost is **not measured**.
- Every pressure reader would need checking: the field display, the projection trace, the comparison difference.

**Not recommended.** Fixing the stencil mismatch itself, with a staggered (MAC) grid or a solve on the wide operator, is a large change. On a collocated grid, solving the wide operator invites checkerboard pressure.

## Outcome: changes applied 2026-12-17

The user chose to correct the comparison wording and to store pressure in 32-bit float (options A and C). The solver algorithm, ω, the pass counts and the warm start are unchanged.

- **32-bit pressure.**
  - The pressure slab is `r32Float` (`FluidSimulation.pressureFormat`). Like rg16Float it is 4 bytes per texel, so memory is unchanged.
  - `pressureRed` and `pressureBlack` now return `float4`.
  - A new `resampleScalar` pass keeps pressure in single precision on resize.
  - The projection-trace pressure snapshots are `r32Float`, so their blit copies stay exact.
  - Every pressure reader already sampled with a nearest filter or read texels directly, so none needs 32-bit float filtering.
- **Comparison wording.**
  - The setup line now says B's 10 iterations are "fewer than the solver needs to stay stable (about 21)".
  - With Pressure iterations chosen, the Why? text adds a paragraph that calls the runaway a numerical instability of the warm-started, over-relaxed solve. It says the runaway happens in every lesson and that A's 40 iterations are about twice the limit.
  - The general Why? text no longer says that "fewer pressure iterations leave more divergence".
  - A unit test checks the limit formula against the pass counts and checks the copy.
- **Defects found by the first test matrix and fixed** (attempt-1 logs in `logs/p32-attempt1/`):
  - **The swapped A − B pressure was not exactly negated.** With single-precision inputs, fast-math reassociation of (a − b) − m in `comparisonDifference` made the swapped run differ in the last bit. The function now uses `#pragma METAL fp math_mode(safe)`, so it runs IEEE arithmetic.
  - **Test readers assumed half precision.** The texture readers in `test_educational_release.swift`, `ProbeHarness.swift` and `LabHarnessSupport.swift` read every texture as halves. Reading 32-bit pressure that way produced NaN bit patterns, and the "outline toggle leaves fluid identical" comparison failed. They now read r32Float as floats. The fill helper and the manufactured-pressure fixture write floats.
- **Docs.** G5.md, E1.md and `docs/visual-fluid-lab-verification.md` are corrected. The Equation Explorer's Why? and calculation texts now say pressure is single precision. Its other wording, including "far from a converged solve", is unchanged.

### Re-measured with 32-bit production pressure

Logs: `logs/pressure-32bit-*.log`. The `pressure-investigation-*` logs above are the pre-change evidence and are kept as they were. In `pressure-32bit-projection.log`, the column headed "GPU 40 (half)" is now the production solve with 32-bit pressure.

- **Replica still bitwise.** The rebuilt step and runtime kernel are still bitwise equal to production (`pressure-32bit-sanity.log`).
- **Divergence after the correction**, interior RMS, production 40 passes (`pressure-32bit-projection.log` and `pressure-32bit-endurance.log`):

| Capture | before (16-bit p) | after (32-bit p) |
|---|---|---|
| Advection, step 99→100 | 2.08e-4 | 1.39e-4 |
| Vortices, step 99→100 | 1.10e-4 | 7.21e-5 |
| Stretching Strong, step 99→100 | 1.78e-3 | 3.41e-4 |
| Stretching Strong, step 600 | 6.40e-4 | 4.59e-4 |
| Stretching Strong, step 3000 | 1.58e-4 | 1.23e-4 |

  The step-99→100 inputs differ slightly between the two builds, because the trajectories diverge once pressure is stored differently.
- **Flow statistics unchanged.** Energy and enstrophy are unchanged to 3 significant figures: Stretching Strong at step 600 is E 3.04e4, Z 182; Advection 1.01e4; Vortices 2.95e3.
- **Stability limit unchanged.** At 10 passes every lesson still runs away (E ≈ 3.8e5). At 20 passes Advection and Vortices still grow slowly. The 3000-step endurance runs at 40 and 24 passes stay steady or falling in every lesson.
- **Divergence removed.** The D2 fixture removal fractions, shown in the Equation Explorer, rise from 26–80% to 26–93% (`logs/p32-lab-projection-fixtures.log`).
- **Comparison timing.** The G5 timing gate still passes. A comparison costs 1.101 × two serial runs, against 1.128 at G5. The single-run GPU busy time per step is 1.59 ms, against 1.63 ms at G5 (`logs/p32-lab-comparison-timing.log`). These come from different sessions, not a controlled A/B, so they show only that there is no visible slowdown.
- **G5 causal example, Stretching Strong at step 600** (`logs/p32-lab-comparison-causal.log`): A 3.04e4 and B 3.89e5, so B ÷ A = 12.806 (12.854 at G5). Enstrophy is 182 against 9.90e4.

### Test matrix (final code, digest `a0fabe5dd968`; `logs/p32-matrix-status.txt`)

| Stage | Result |
|---|---|
| Mac and iOS Simulator builds | pass |
| Mac state and UI tests | 90 of 92 pass. The 2 failures are FLAKE-MAC-RESIZE (window frame unchanged at 993×770). On rerun the drag test passed 2 of 2. The 3D depth-fault test failed 3 of 6 runs here and 2 of 4 on committed `043f0d2`, so it is pre-existing. |
| Integration (`python3 -m unittest discover -s Tests/Integration`) | 76 of 76 pass |
| iPhone 17 Pro simulator | 20 of 21 pass; the 1 failure is BASE-FAIL `testLandscapeKeepsFadeAndPauseReachableInsideHUD` (line 93), the same as at G4 and G5 |
| iPad Pro 13" simulator | 21 of 21 pass |
| `git diff --check` | clean |

The first matrix attempt (`logs/p32-attempt1/`) found the two defects listed above. Its Mac tests passed 92 of 92. It was stopped after its integration stage so that the iOS stages would run on the fixed code.

Physical iPhone and iPad, and the macOS 26 runtime, are NOT TESTED.

## Files

- Tool: `docs/verification/fluid-lab/tools/investigation/PressureInvestigationHarness.swift` and `pressure_investigation.py`. Modes: sanity, projection, drift, stability, loop, loop256, endurance.
- Logs: `docs/verification/fluid-lab/logs/pressure-investigation-{sanity,projection,drift,stability,loop,loop256,endurance}.log`.
- Logs after the 32-bit switch: `docs/verification/fluid-lab/logs/pressure-32bit-{sanity,projection,drift,stability,endurance}.log`.
- Images: `docs/verification/fluid-lab/captures/stretching-strong-{40,10}-passes-step600.png` (16-bit pressure) and `…-step600-32bit.png` (after the switch). Left: vorticity, symmetric scale. Right: speed.
