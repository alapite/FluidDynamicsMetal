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

### 2.2 Outcome (O1)

The trims were adopted, with a clamp guard added to the contour pruning, and the gate statistic was changed to GPU busy time per frame. Results are in [O1.md](O1.md). §2.1's "0.98–1.04×" figures are p95 ratios measured while another session's simulators loaded the GPU; they understate the overlay cost. The independent review ([G2-overlay-review.html](G2-overlay-review.html)) and its check ([G2-overlay-review-check.md](G2-overlay-review-check.md)) correct this.

### 2.1 Follow-up (2026-12-16, after S1, commit `af1c9b5`)

**Conclusion.** On a quiet host the committed overlays cost **0.98–1.04×** baseline (gate method, 8 interleaved runs per lesson), well inside the 1.25× budget. The gate's high readings (1.14–1.19 in 2.0, 1.321 in the G2/G3 matrix) come from **GPU contention**, not from any single overlay. One extra GPU process moves the same build to 1.06–1.12×, and the matrix ran the timing check alongside builds and simulator UI tests. No overlay needs a frozen-only fallback. Two pixel-identical shader trims are worth taking; the three restructurings proposed in 2.0 are not.

**Where the GPU time goes** (Metal System Trace, Vortices, all overlays, 2048², 400 frames, median per encoder; `overlay-system-trace.log`):

| Encoder | Shipped | Prototype | Notes |
|---|---|---|---|
| Field pass, no contours (baseline) | 133 µs | — | |
| Field pass with contours | 322–361 µs | 287 µs | about 190 µs of contour cost before the trim |
| Loop glyph fragment | 128–145 µs | 71 µs | |
| Streamline trace (2 threads × ≤512 serial steps) | 290–330 µs | same | latency-bound, almost no occupancy |
| Loop measurement (2 threadgroups) | 315–355 µs | same | latency-bound, almost no occupancy |
| Streamline and trail draw | about 60–90 µs vertex | same | |

**What each change does to the gate ratio:**

| Experiment | Result | Evidence |
|---|---|---|
| Shipped build, quiet host | 0.975–1.08; most runs 1.00–1.04 | `overlay-prototype-gate.log`, `overlay-trace-first-and-diagnostics.log` |
| Shipped build with a second timing process running | 1.06–1.12 | `overlay-contention.log` |
| Without the trace or the loop measurement, quiet / loaded | 0.98–1.02 / 1.07–1.09 (same as with them) | `overlay-contention.log` |
| (a) Merging overlay passes: amplification test on one empty load/store pass of the 2048² drawable | −0.03 to −0.05 ms per copy, i.e. free on this tile-based GPU | `overlay-amplification.log` |
| (c) Trace encoded before the field pass | **worse**: 1.07–1.14 against 0.98–1.08 for the shipped order in the same runs | `overlay-trace-first-and-diagnostics.log` |
| Contour pruning plus glyph early-out, quiet host | 0.98–1.05, indistinguishable from shipped within gate noise | `overlay-prototype-gate.log` |
| One command buffer in flight instead of 3 | shipped 1.00–1.07; trims within noise | `overlay-one-in-flight.log` |

**What this rules out.**
- **(a) merging passes** saves nothing, because an extra load/store pass is free here.
- **(c) reordering the trace** is counterproductive.
- **Rewriting the trace or the loop measurement for parallelism** would not move the ratio. Both kernels already overlap other work, quiet or loaded.

**What is worth doing.** These are presentation-only, with measurements and pixels unchanged. Patch: `tools/investigation/overlay-shader-prototype.patch`.
1. **Contour level pruning** in `displayField`:
   - Each pixel computes which of the ±25/50/75% levels can lie within 1.3 line widths of its curl value. It runs the existing per-level test only for those, in the same order.
   - Levels are only ever skipped, never added or altered. A 1% slack on the range bounds absorbs float rounding.
2. **Loop-glyph early-out** in `loopGlyphFragment`:
   - Compute `atan2`/`fmod` only on ring pixels of an invalid loop.
   - Test the 8 chevrons only within 12 px of the ring. Every chevron pixel lies within √(7.5² + 9²) ≈ 11.7 px of its anchor on the ring.
3. **Check.** Across 16 full 2048² frames, both changes give 0 of 67,108,864 pixels differing (`PixelDumpHarness.swift`):
   - Same and opposite rotation at steps 0/100/300/600.
   - The both-cores glyph and an invalid edge-clipped glyph.

   A cheaper variant that tests only the nearest level differed on 4,056 pixels, where adjacent levels' lines touch, so it was rejected.

**Gate robustness (proposed, needs sign-off; not changed).** The budget and statistic stay as they are. The suggested change is to the matrix procedure: run `test_lab_gate.py` timing on its own, not concurrently with builds or simulator tests. Record the host load with any over-budget result, and treat a single over-budget run under load as "re-run quietly", not as a product failure. Changing the harness itself, for example to retry or to flag contention, would alter a gate and is left to the user.

Method notes. The `overlay-amplification.log` slopes come from encoding a component 0/1/4 times per frame with one buffer in flight. They are a coarse ±0.05 ms cross-check; the trace numbers are primary. The prototype metallibs were built with `xcrun metal` from scratch copies of `Shaders.metal` (scratchpad only). The shipped Debug metallib and a scratch rebuild of the unmodified shaders gave the same ratios (`overlay-trace-first-and-diagnostics.log`). The harnesses are in `tools/investigation/` (`OverlayGateHarness`, `TraceFirstHarness`, `DrawOnlyHarness`, `SlopeHarness`, `ProfileHarness`/`BaseProfileHarness`, `PixelDumpHarness`, `summarize_gpu_intervals.py`). Each compiles like the other harnesses: `lab_harness.SOURCES` + `LabHarnessSupport.swift` + the harness, run as `<bin> <metallib> timing|slope|profile|dump <dir>`.

### 2.0 First pass (superseded by 2.1)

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
