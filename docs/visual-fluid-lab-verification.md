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
