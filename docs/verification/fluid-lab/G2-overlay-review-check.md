# Check of the independent G2 overlay review (2026-12-16)

Reviewed: `G2-overlay-review.html`, `G2-overlay-review.json`, `G2-overlay-crossover.md`, `tools/investigation/overlay_crossover.py` and the `crossover-*.log` files. Host: M3 Pro, `af1c9b5`, product code unchanged.

## Verified against raw logs

- **Historical pair:**
  - Matrix 3.2679 → 4.3160 ms (1.321×) and rerun 3.2692 → 3.7811 ms (1.157×) are both correct.
  - The baseline moved 0.04% between them and the overlays fell 12.4%.
  - Every matrix overlay sample (4.06 ms or more) exceeds every rerun sample (3.91 ms or less).
  - The budget was 4.085 ms; the failing median exceeded it by 0.231 ms.
- **Production gate:** four runs in the order stock, trim, trim, stock. Every run passed. Every-step LIC measured 1.299–1.402×.
- **Order diagnostic:** recomputed from the 72 raw rows, all four table rows match exactly. Per-permutation maxima: p95 1.098×, span 1.207×.
- **Pixels:** 64 frame pairs over 4 fixtures, all identical. The pixel total, 82,627,888, is correct.
- **Their critiques of the earlier investigation (INVESTIGATION-G2.md §2.1) are fair:**
  - The scratch harness dropped the LIC run and the budget assertion.
  - "An extra pass is free" overstated a negative slope.
  - Contention was presented as the cause without proof.

## Strengthened

- **The span metric is GPU throughput, not CPU** (`review-check-pipeline.log`).
  - With 3 buffers in flight, the union of GPU busy intervals equals the span to within 0.3%.
  - CPU encoding takes 0.5–0.9 ms/frame, and the CPU spends 0.9–1.5 ms/frame blocked on the GPU.
  - The "includes idle gaps" caveat therefore doesn't apply here.
  - Vortices overlays add 0.29–0.32 ms/frame of GPU time, 1.14–1.18× baseline; Stretching adds 0.20 ms, about 1.11×.
- **The contour guard is not needed on this GPU** (`review-check-extreme-extent.log`).
  - The concern is realistic: the extent is the loop's `curlExtent`, frozen when contours are switched on (`Renderer.setContours`), so it can be any tiny positive value.
  - At extent 1e-30, where quotients reach about 1e29, contours draw (387,813 pixels) and stock and trim are identical.
  - At 1e-38 neither draws (a denormal extent, pre-existing).
  - The clamp is still cheap insurance for other GPUs.

## Missed by both investigations

- **The gate's p95 is a tail statistic, and its level is not stable.**
  - The median buffer is 1.2–1.6 ms, while the p95 is 4.0–4.6 ms.
  - With the same code, the Vortices baseline p95 was 3.23 ms in `s1-lab-gate-timing.log` and 4.08–4.18 ms in today's runs, about 27% higher.
  - A heavier tail adds roughly the same time to both configurations, which compresses the ratio. Today the p95 ratio is about 1.02 while GPU busy time is 1.14–1.18×.
  - So the gate can fail spuriously (1.321) and can also pass while hiding real cost. "All four fresh runs passed" is therefore weaker evidence than presented.
  - The cause of today's heavier tail is unknown. Other GPU clients were present: two simulators booted by another session, and SimRenderServer bursts in the earlier trace.
- **Per-component GPU busy cost** (`review-check-component-busy.log`, Vortices, 4 rounds each, run-to-run spread about ±0.1 ms, so treat these as rough):

  | Component | GPU time |
  |---|---|
  | Streamline/trail draw | about 0.11–0.13 ms (both libraries; the most consistent) |
  | Loop glyph | 0.06–0.13 ms |
  | Contours | 0.05–0.07 ms |
  | Loop measurement | 0.04–0.07 ms |
  | Trace | 0.00–0.06 ms |

  Overlays measured 2.059 ms with stock shaders and 1.984 ms with the trim, against a 1.74 ms baseline, about 0.075 ms less with the trim. That is within noise but consistent with the trace.

## Net assessment

- **Supported:** keep live overlays; keep LIC paused-only; adopt the glyph early-out first and the contour pruning second; defer pass merging, trace-first scheduling and kernel rewrites; record the 1.321 result as a real failure with an unresolved cause; isolate timing runs.
- **Disputed:**
  - "Retain the p95 gate, keep span diagnostic only." GPU busy time per frame is the steadier measure (about ±5% here, against p95 baselines moving 27% between sessions), and it measures overlay cost directly. Gating on it, with p95 kept as a hitch diagnostic, would fix both failure modes. That is a gate change and needs sign-off.
  - Multi-device data would still be needed before setting a second threshold, as the review says.
