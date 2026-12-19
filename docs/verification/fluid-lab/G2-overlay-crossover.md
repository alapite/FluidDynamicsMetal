# G2 overlay timing: independent follow-up, 2026-12-16

**Decision:** Keep live overlays, the 1.25× threshold and paused-only LIC. Run timing separately from other GPU jobs. Record sustained cost alongside the existing gate. The historical 1.321× failure is real; its exact cause is unconfirmed. No product or gate edits in this experiment.

## What failed

The original [matrix](logs/g2-matrix-integration.log) and [rerun](logs/g2-timing-rerun.log) are a better matched pair than comparing the matrix directly with the post-S1 experiments in [§2.1](INVESTIGATION-G2.md). The solver and marker order subsequently changed.

| Vortices | Baseline ms | Overlays ms | Ratio |
|---|---:|---:|---:|
| Matrix | 3.2679 | 4.3160 | 1.321 |
| Rerun | 3.2692 | 3.7811 | 1.157 |
| [After S1](logs/s1-lab-gate-timing.log) | 3.2319 | 3.8564 | 1.193 |

Between matrix and rerun the baseline changed by 0.04%, while overlay duration fell 12.4%. It was not just an unusually small denominator. All three matrix overlay samples exceeded the corresponding rerun samples. At that baseline the budget was 4.085 ms and the median missed by 0.231 ms. The [second-process experiment](logs/investigation/overlay-contention.log) raises absolute durations but gives only 1.077–1.118× for the two Vortices processes. It supports sensitivity to competing work, not proof that it caused 1.321×. No synchronized utilization or frequency trace accompanies the failure.

## Full sequence and order check

Apple M3 Pro, `af1c9b5`, Apple Metal 32023.928, optimized Swift harness, no Metal debug layer. Both libraries compiled directly from the same 2D Metal source, one with the supplied patch. These are scratch builds, not a full Xcode validation. No concurrent builds or load generators launched during measurements.

The scratch `OverlayGateHarness` omits the every-step LIC run and the budget assertion. I ran the **unmodified** `Tests/Integration/LabGateHarness.swift` timing mode including both, with the original warmups, 600-step runs, three in-flight buffers, 2048² destination and median of three p95s. [Full log](logs/investigation/crossover-gate.log):

| Order | Stretching | Vortices |
|---|---:|---:|
| Stock | 1.048 | 0.996 |
| Trim | 1.037 | 1.008 |
| Trim | 1.060 | 0.982 |
| Stock | 1.026 | 1.035 |

All four passed. LIC every step cost 1.299–1.402× including overlays. The budget exception for that mode is appropriate only because playback already uses the fallback.

Next I ran all six permutations of baseline, overlays and overlays+LIC once per lesson per library after warmup. The [diagnostic](logs/investigation/crossover-order.log) preserves the per-command p95 and additionally divides the elapsed time from the first GPU start to the last GPU end by 600. On block 0's first line the first three spans are warmups; use only the span immediately preceding the lesson name. This measures sustained frame spacing including idle gaps, not exclusive shader time, display FPS or input latency. The table uses ratios of six-run medians, not a replacement gate.

| Lesson / library | p95 ratio | Baseline → overlay span ms/frame | Span ratio |
|---|---:|---:|---:|
| Vortices stock | 1.021 | 1.741 → 2.025 | 1.163 |
| Vortices trim | 1.031 | 1.745 → 1.992 | 1.141 |
| Stretching stock | 1.030 | 1.787 → 2.001 | 1.120 |
| Stretching trim | 1.028 | 1.797 → 1.997 | 1.111 |

No individual permutation exceeded 1.10× p95 or 1.21× span. Sequence alone did not reproduce the failure. Overlapping command buffers mean a near-unity p95 ratio can coexist with measurable throughput cost. Do not add encoder medians to predict frame time. A negative [amplification slope](logs/investigation/overlay-amplification.log) means no positive cost was resolved in that test, not that arbitrary load/store passes are free.

## Patch assessment

The [trace](logs/investigation/overlay-system-trace.log) shows a smaller loop fragment median (128–145 → 71 µs) and field fragment median (322–361 → 287 µs). The [trace-first](logs/investigation/overlay-trace-first-and-diagnostics.log) and [one-in-flight](logs/investigation/overlay-one-in-flight.log) variants give no reason to move the trace earlier. The crossover's ~0.033 ms Vortices span difference is only suggestive: stock ran first, one sample per order, and even Stretching moved slightly although neither affected shader branch is active there.

**Prefer the glyph optimization first** if trimming code paths. Dash phase only affects invalid ring pixels. Chevron support is bounded by √(7.5²+9²) < 12 pixels; the independent handle drawing still runs. Contour pruning preserves overlapping levels in order, but adds four float→int bounds conversions. If adopted, clamp the scaled bounds before conversion or fall back to all six tests for extreme ratios: a finite positive extent alone does not guarantee a representable integer quotient. No evidence of a visible defect in the tested presets.

[Pixel results](logs/investigation/crossover-pixels.log): byte-identical SHA-256 comparisons for 64 BGRA frames. Two signs, four steps (0/100/300/600), both-cores and invalid edge loops, at (side, extent) = (2048, 0.0784), (777, 0.08), (513, 0.00001), (321, 0.012). This is fixture coverage, not a proof for every device, zoom or arbitrary input.

## Reproduce and handle recurrence

From the repo root, run sequentially with the supplied [patch](tools/investigation/overlay-shader-prototype.patch) and `PixelDumpHarness.swift` present. The [driver](tools/investigation/overlay_crossover.py) uses temporary copies only. `gate` retains the assertion; `order` is diagnostic, not pass/fail evidence for the gate.

```bash
python3 docs/verification/fluid-lab/tools/investigation/overlay_crossover.py gate
python3 docs/verification/fluid-lab/tools/investigation/overlay_crossover.py order
python3 docs/verification/fluid-lab/tools/investigation/overlay_crossover.py pixels
```

If another failure occurs, preserve the original result and log the competing jobs, thermal state, absolute p95s and GPU span per configuration. Repeat once in isolation on the same build. Keep both results. If repeatable, profile the failing condition and compare with the same build without the competing job. Do not silently retry to green or relax the gate based on these data.
