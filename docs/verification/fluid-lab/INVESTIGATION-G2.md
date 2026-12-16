# G2/G3 open items — investigation (2026-12-16)

These are scratch experiments; no product code was changed. Logs are in `logs/investigation/` and harnesses in `tools/investigation/`. Each harness compiles like the integration harnesses: `lab_harness.SOURCES` + `LabHarnessSupport.swift` + the harness, run as `<binary> <default.metallib> <mode>`. They ran on an M3 Pro with an optimized build.

## 1. Material-area drift

**Resolved:** the user chose option B, implemented in [S1.md](S1.md).

**Cause.** The default cell's area grows (strong stirring ×2.91 by step 120) for three reasons, in decreasing order of effect:
1. **Jacobi converges slowly on large-scale pressure error.** The 40 warm-started iterations remove the small-scale divergence but leave the slowly varying part, which is what expands a whole cell.
2. **Markers move before projection.** They use the self-advected velocity, which has not had its divergence removed.
3. **The operators don't match, and the arithmetic is half precision.** Divergence and gradient use the wide two-cell difference, while Jacobi solves the compact five-point Laplacian. Even 1000 iterations leave RMS divergence at about 60% of its pre-projection value (`sweep.log`: strong 4.7e-3 before, 2.7e-3 after). That residual is mostly fine-scale and averages out over a cell.

**Default cell (4,4) at step 120, Stretching** (`sweep.log`, `sor.log`). Every row except "shipped" moves the grid after projection.

| Pressure solve | passes / step | gentle A/A₀ | strong A/A₀ | strong: worst reliable cell \|A/A₀−1\| |
|---|---|---|---|---|
| shipped (40 Jacobi, grid before projection) | 40 | 1.273 | 2.913 | 3.430 |
| 40 Jacobi | 40 | 1.146 | 2.014 | 1.262 |
| 100 Jacobi | 100 | 1.061 | 1.445 | 0.473 |
| 200 Jacobi | 200 | 1.037 | 1.230 | 0.341 |
| 1000 Jacobi | 1000 | 1.027 | 1.113 | 0.288 |
| red-black SOR ω 1.9, 20 sweeps | 40 | 1.005 | 1.034 | 0.054 |
| red-black SOR ω 1.95, 20 sweeps | 40 | 1.001 | 1.012 | 0.017 |
| red-black SOR ω 1.9, 40 sweeps | 80 | 1.002 | 1.012 | 0.015 |

- **Cost.** Red-black SOR uses the same Laplacian, the same edge clamp and the same warm start as the shipped Jacobi. It also uses the same number of full-screen passes, so its pressure cost was within noise of the shipped solver (about 1.0–1.7 ms/step measured per command buffer). It stayed finite and stable to step 600 in both strengths.
- **Under-resolved flags.** With SOR, strong stirring flags the default cell under-resolved at step 120 (×1.76), so the lesson's example step would move earlier.

**Options:**
- **A. Move markers, grid and seed trail after projection.** The fluid stays bitwise unchanged and only the passive markers move differently, in every lesson. Strong drift falls 2.91 → 2.01, which is not enough on its own.
- **B. A + red-black SOR (ω ≈ 1.9, 20 sweeps) in place of 40 Jacobi.** Drift falls to ≤ 3.4% at about the same cost.
  - **Fluid output changes in every 2D lesson.** All recorded lesson numbers must be re-derived and their tests re-baselined. That covers the G1 probe values, the C3 ratios, the README examples, and any pinned regression values in `test_renderer_correctness` and `test_educational_release`.
  - **Recommended if the lesson must show near-constant area.**
- **C. B for the Stretching lesson only.** The blast radius is smaller, but lessons would use different solvers, which needs explaining.
- **D. Keep the current honest-drift explanation.**

## 2. Overlay timing margin

Vortices lesson, 2048² target, same method as the gate (`breakdown*.log`; noise ≈ ±5%):

| Configuration | ratio to baseline |
|---|---|
| all overlays (standalone) | 1.14–1.19 |
| drawing only, no measurement | 1.16–1.17 |
| measurement only | 1.06–1.08 |
| all overlays, loop measured every 4th step | 1.17–1.18 |
| streamline trace / paths / loop glyph / contours alone | each ≈ 1.06–1.10 |
| 3 empty load-and-store passes on the drawable | ≈ 1.05 |

- **My earlier suggestion was wrong.** I had proposed measuring the loop less often while running. That does not help: the loop measurement overlaps the drawing.
- **The real cost is spread across drawing.** Several separate render passes each reload and store the 2048² drawable. Then a serial two-thread streamline trace, the loop glyph and the contours each add about 0.2 ms.
- **The matrix failure (1.321)** came after about 20 minutes of continuous GPU load. Standalone, the overlays never exceed 1.19.

Options, all presentation-only (measurements unchanged):
- **(a)** Encode the grid, paths and loop glyph into one render pass instead of one pass each. This saves about two drawable load/store cycles.
- **(b)** Cut the contour cost or draw contours only while paused. They are already drawn inside the field pass, so their cost is the extra per-pixel curl sampling.
- **(c)** Run the streamline trace before the field render, so it can overlap.

The expected gain is roughly 0.05–0.1 of the ratio. That would give the gate a margin of about 0.1–0.15 rather than eliminating load sensitivity.
