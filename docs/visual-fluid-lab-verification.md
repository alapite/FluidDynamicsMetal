# Visual Fluid Lab — release verification log

This log covers the plan in `docs/plans/2026-12-15-fluid-lab-agent-plan.md`. The ledger is `docs/verification/fluid-lab/STATUS.md`.

## G1 — Speed-and-spin inspector (2026-12-15)

**Result: passed for the automated and simulator criteria.** Full report: [verification/fluid-lab/G1.md](verification/fluid-lab/G1.md).

- **Question taught:** is fast motion the same as spin? In the Two interacting vortices lesson at step 0, the rim of the left vortex at cell (63,127) moves at 0.990 cells/step with ω = −0.0361 per step. The core at (89,127) moves at only 0.0683 but has ω = −0.122. Opposite rotation reverses the right core to ω = +0.0832.
- **Numerical truth:** the production curl shader matches an independent reference exactly on four fixtures. Probe readings equal independent texture readback, and the hand calculation reproduces the displayed value.
- **Non-interference:** with Inspect on and off, the simulation and tracer state are bitwise identical at steps 0, 1, 100 and 600.
- **Cost:** the probe's GPU p95 is 1.017× baseline, within the 1.10 budget, with no new device memory beyond 168 B of results.
- **Matrix:**
  - builds pass
  - integration suite: 56 OK
  - Mac: 74 pass, plus the 2 pre-existing failures
  - iPhone: 15 pass, plus the 1 pre-existing failure
  - iPad: 16 pass
  - `git diff --check` clean
- **NOT TESTED:**
  - physical iPhone or iPad
  - the macOS 26 runtime (the host runs macOS 27)
  - VoiceOver actions, Reduce Motion, large text and Mac arrow keys with automation or real settings
  - the five-learner protocol

User steps and units: `README.md`, section "Speed and spin inspector".

## G2 — Shape and Paths candidate (2026-12-16)

**Result: blocked on the area-drift decision. Not passed.** Full report: [verification/fluid-lab/G2.md](verification/fluid-lab/G2.md).

- **Question taught:** can shape change without area change?
  - The material grid follows the solver's markers bitwise.
  - Exact incompressible fixtures conserve area within 1.4e-6.
  - In the lessons, the area drifts by ×1.27 (gentle) and ×2.91 (strong) by step 120, because the teaching solver is only approximately divergence-free. The text says so; a user decision is needed.
- **Paths:** a steady flow keeps the trail on the streamline (0.000). A changing flow separates them: 15.03 cells in Two vortices at step 100.
- **Non-interference:** bitwise identical with tools on and off at steps 0, 1, 100 and 600 in all three lessons.
- **Cost:**
  - Overlays: 1.04–1.16× in 4 of 5 runs. The matrix run measured 1.321 in vortices, over the 1.25 budget.
  - O1 update: the budget is now scored on GPU busy time per frame, a steadier measure than p95. Vortices overlays measure 1.08–1.18× on a quiet host (see `fluid-lab/O1.md`).
  - Engraved LIC: 1.31–1.63×, so it is kept as a paused-only cached layer.
  - No bloom exists.
- **Matrix:**
  - builds pass
  - integration suite: 66/67 (the one failure is the timing run above)
  - Mac: 86/86 in the rerun after the screen was unlocked (in the matrix run, the UI tests could not start because the screen was locked)
  - iPhone: 18/19 (the baseline landscape failure)
  - iPad: 18/19 (a drag flake that passed 2/2 reruns)
  - `git diff --check` clean

## G3 — First educational collection (2026-12-16)

**Result: blocked, for the same reasons as G2.** Full report: [verification/fluid-lab/G3.md](verification/fluid-lab/G3.md).

- **Question taught:** can two strong vortices cancel?
  - Both cores with opposite rotation: ∮u·dl = 0.00 against −125.06 for one core.
  - Same rotation: ratio 1.271.
- **Numerical truth:** rigid rotation matches 2πr² for r = 12/24/48, with line error ≤ 3.7e-05 and area-route error ≤ 0.05%. Translation gives ≤ 2.1e-06.
- **Journeys:** all three lesson journeys pass from launch on Mac, iPhone and iPad, on the final tree.
- **No adaptive colour inputs:** no reading uses adaptive colour values.
- **NOT TESTED:**
  - hardware
  - the macOS 26 runtime
  - real accessibility settings
  - the five-learner protocol

User steps: `README.md`, section "Material grid, streamlines and circulation loop".

## S1 — Red-black pressure solve and post-projection markers (2026-12-16)

The solver change was authorized by the user. Full report: [verification/fluid-lab/S1.md](verification/fluid-lab/S1.md).

- **Change:** the pressure solve is now 20 red-black over-relaxation sweeps (ω = 1.9) instead of 40 Jacobi iterations. It uses the same 40 passes and the same cost. Markers, the material grid and the seed trail now move with the pressure-corrected velocity. This covers all 2D lessons and Free Play; 3D is unchanged.
- **Area:** the default Stretching cell stays at A/A₀ 1.005 (gentle) and 1.041 (strong, step 100, outline ×1.39), down from 1.27 and 2.91 under the old solver.
- **Matrix:**
  - builds pass
  - Mac 86/86
  - integration suite 67/67 (overlays 1.10 Stretching, 1.19 Vortices)
  - iPhone 18/19 (the baseline landscape failure)
  - iPad 19/19 (after the first-drag test redesign)
  - `git diff --check` clean
- **First-drag test redesigned:** `testFirstFreePlayDragDepositsDyeAtItsStart` now checks a still first press before dragging, and its dye detector no longer rejects dense pale-cyan dye. It passes iPad 4/4 and iPhone 4/4 focused, and iPad 19/19 in the full suite.

## G4 — Solver inspection candidate (2026-12-17)

**Result: passed (automated + simulator).** Full report: [verification/fluid-lab/G4.md](verification/fluid-lab/G4.md).

- **Question taught:** what does pressure correct?
- **Exact reproduction:**
  1. Launch, then choose **Two interacting vortices** (Mac: ⌘3).
  2. In the Lab panel, turn on **Show Equation Explorer**.
  3. While paused, press **Capture next step**, then **Step** (Mac: ⌘→).
  4. Choose **Most (50 to 90%)**. The readout shows the divergence RMS before and after and the % removed (the Vortices fixtures measure 65–86%), and the plot shows the Poisson residual rising while ∇·u falls.
  5. In **Stage**, choose **Divergence before** for the quadrupole pattern, then **Pressure** with iterations **10** for low pressure at both cores.
  6. Open **Why?** and **Show calculation**.
  7. **Clear capture** or **Restart** releases the trace.
- **Numerical truth:**
  - zero input stays exactly zero;
  - the manufactured RHS is recovered to half-precision rounding;
  - the source pressure is a minimum (−3.75);
  - GPU and CPU agree to 3 significant figures;
  - 40 iterations remove 26–93% of the divergence across the lessons, with pressure stored in single precision.
- **Matrix:**
  - builds pass;
  - Mac 88/89 (one resize flake that passed 2/2 reruns);
  - integration 71/71;
  - iPhone 19/20 (baseline landscape);
  - iPad 20/20;
  - `git diff --check` clean.
- **NOT TESTED:** hardware, the macOS 26 runtime, real accessibility settings, the five-learner protocol.

## G5 — Comparison candidate (2026-12-17)

**Result: passed (automated + simulator).** Full report: [verification/fluid-lab/G5.md](verification/fluid-lab/G5.md).

- **Question taught:** which change caused that difference?
- **Exact reproduction:**
  1. Launch, then choose **Two interacting vortices** (Mac: ⌘3).
  2. In the Lab panel, turn on **Compare A and B**. Both runs restart at step 0.
  3. Choose **Rotation**. The setup line reads "A: Same rotation, 40 pressure iterations. B: the same except opposite rotation."
  4. Choose a prediction, then Step three times (Mac: ⌘→). The readout shows "Step 3 (latest; both runs at step 3)" with energy A 4.73e+03 and B 2.45e+03.
  5. Choose **A − B**: the left cores cancel, and the right core shows twice A's spin.
  6. Use ◀ and **Latest** to move the history cursor.
  7. **Restart** returns both runs to step 0. Turning the comparison off releases run B.
  
  For the pressure-iteration example, choose **Stretching dye by stirring**, **Strong**, then **Pressure iterations**, and Run to step 600. B's energy ends at about 12.8× A's. This is a numerical instability, not physics: the warm-started, over-relaxed pressure solve is unstable below about 21 iterations per step, and the **Why?** text says so. Advection and Vortices show the same runaway with 10 iterations.
- **Numerical truth:**
  - identical runs are bitwise equal at 0/1/100/600, and A − B is exactly 0;
  - swapping A and B negates A − B;
  - constant (3, 4) gives energy 12.5 × 65,536 and zero enstrophy.
- **Cost:** 1.128× two serial single-run advances (budget 1.25×); 3.83 MB extra.
- **Matrix:**
  - builds pass;
  - Mac 91/92 (a resize flake that passed 2/2 reruns);
  - integration 76/76;
  - iPhone 20/21 (baseline landscape);
  - iPad 21/21;
  - `git diff --check` clean.
- **NOT TESTED:** hardware, the macOS 26 runtime, real accessibility settings, the five-learner protocol.

## G7 — Integrated laboratory (2026-12-18)

**Result: passed (automated + simulator).** Full report: [verification/fluid-lab/G7.md](verification/fluid-lab/G7.md). The G6 report is [verification/fluid-lab/G6.md](verification/fluid-lab/G6.md); H1–H3 are in the same folder.

- **Question taught:** when dye leaves the slice, has it disappeared? The slice shows concentration on one plane; the Volume view shows opacity accumulated along each line of sight.
- **Exact reproduction:**
  1. On Mac, choose **3D Dye Advection**.
  2. Press **Step** a few times.
  3. Answer the prediction question, then press **Compare with Volume**. The view switches without stepping, and the explanation gives the opacity law 1 − e^(−κcΔs), κ = 10.
  4. Try **Combined**, **Clip** and **Show Streamtubes**.
- **Numerical truth:**
  - the default slice and tracer occlusion is byte-identical to G6 (16/16 images);
  - presentation layers leave evolution bit-identical at steps 0, 1, 100 and 600;
  - up to 6,077 sheet pixels are black on the slice but show dye in the volume.
- **Cost at 2560×1600:**
  - Volume adds about 2 ms per frame, and Combined + clip + tubes adds 9% to p95;
  - 20 2D/3D cycles end 6.2 MiB above baseline.
- **Matrix:**
  - builds pass;
  - Mac 99/102 (two baseline alert failures; the physical journey passed on rerun once simulators left running by an integration test were shut down);
  - integration 91/91;
  - iPhone 21/22 (baseline landscape);
  - iPad 22/22;
  - `git diff --check` clean.
- **NOT TESTED:** hardware, the macOS 26 runtime, real accessibility settings, the five-learner protocol, displayed frame pacing.

## V1 (vision plan) — tools on any 2D grid (2026-12-19)

- **What changed:**
  - The grid, streamline/trail, circulation loop and probe now work in Free Play at the view's own grid size (`GridGeometry2D`), as well as in the three 256² lessons.
  - Lesson geometry is unchanged: lattice 64…192, the same seeds and presets.
  - In Free Play:
    - The lattice spans half the shorter side, centred.
    - The default seed is (w/2, 0.3h).
    - The default loop radius is round(30·shorter/256), with a minimum of 4.
  - One canvas input owner: brush, probe, grid cell, seed or loop.
  - Release at the current step without resetting the fluid.
  - A grid-resize notice appears.
  - An allocation failure is disclosed without touching the fluid.
- **Invariant preserved:** with tools on or off, velocity, dye, pressure, curl, particles, history and existing tracers are bitwise identical. Candidate scenario hashes match the pre-change V0 baseline.
- **Report:** `docs/verification/vision/V1.md`. **Ledger:** `docs/verification/vision/STATUS.md`.
