# Visual fluid gap closure — verification ledger

- **Plan:** `docs/plans/2026-12-19-visual-fluid-gap-closure.md`
- **Authorized endpoint:** **V7**. Started clean at `52354c8`, pushed through V6.
- **V5 → V6:** `$RUN/V6.patch`; changed paths via `git diff --name-only c913e25 HEAD` (project, prescribed session, canvas, parser, shared renderer/state/shaders, native panels and controllers, harnesses, tests, README, contract and evidence). Next after authorization: `sed -n '/^## V7 /,/^## V8 /p' docs/plans/2026-12-19-visual-fluid-gap-closure.md`, then `docs/physical-2d-contract.md`.
- **Run directory:** `/Users/abiola/Code/Swift/FluidDynamicsMetal/.build/vision/run.1mDtPu` (recorded in `.build/vision/CURRENT_RUN`)
- **History:** V0–V1 started at `648a2fd`, committed as `69ad7e4`. V2 resumed at `0f804dd` on `vision-v0-v1`; local implementation and tests `2f26a39` through `8fc6e3b`, exercise and contract `a73d894`.
- **Host:** Apple M3 Pro, macOS 27.2.1, Xcode 27.3, Swift 6.4.4
- **Simulators:**
  - iPhone 17 Pro (iOS 26.4), `8393A81F-69D4-439E-AF8E-ED7665022800`
  - iPad Pro 13-inch (M5) (iOS 26.4), `98C63B09-8AB0-4B26-B9C4-5277D60FCBD5`

| ID | depends | state | HEAD + snapshot ID | checks/results | evidence | next action |
|---|---|---|---|---|---|---|
| 0.1 Inventory and freeze | — | PASS | 648a2fd + `start`, `V0` | Clean tree; tools and destinations recorded; whole matrix run (see V0 gate) | `V0.md`, `.build/vision/env/tools.txt`, `$RUN/start-*` | — |
| 0.2 Reference kit | 0.1 | PASS | 648a2fd + `V0` | 4 kit tests OK on the frozen copy. The first scenarios run FAILED on a harness check (kept) and was fixed before freezing. | `.build/vision/V0/*.json`, `$RUN/V0-test/.build/vision/V0/` | — |
| V0 gate | 0.1, 0.2 | PASS (2 Mac UI BLOCKED, environment) | 648a2fd + `V0` | Builds PASS; iPhone 22/22, iPad 22/22; Mac state 60/60; Mac UI 40/42 with 0 failed, 2 BLOCKED (other apps' windows overlap the alert; also see rerun); integration 95/95; diff-check clean | `.build/vision/V0/` | — |
| 1.1 Geometry and allocation seam | V0 | PASS | 648a2fd + `V1` | Geometry, letterbox, edge, tiny-grid, circle and lattice unit tests; ABI check; allocation policy one-shot and nonmatching IDs; workspace `allocation` mode (4 resources: refusal, unchanged fluid and step, retry) | `V1.md`; `.build/vision/V1/workspace-allocation.json`, `mac-state.log` | — |
| 1.2 Capability table and one input owner | 1.1 | PASS | 648a2fd + `V1` | Capability-table and one-owner state tests; `invariant` mode bitwise at 0/1/100/600/re-entry/restart; probe, grid, lines, circulation and gate regressions | `.build/vision/V1/workspace-invariant.json`, `focused-*.log`, `rerun-*.log` | — |
| 1.3 Release without reset | 1.2 | PASS | 648a2fd + `V1` | `journey` (state hashes unchanged until Step, then one advance), `resize`, 1,000 Free Play steps, 20 cycles grew 0 B; V0 scenario hashes match | `.build/vision/V1/workspace-{journey,resize,freeplay,cycles}.json`, `focused-test_vision_baseline.log` | — |
| 1.4 Native navigation | 1.2 | PASS | `V1` + `2f26a39` in `V2` | Wide left menu, right inspector and equation above playback; same-scene journey passed on Mac, iPhone and iPad | `V1.md`, `V2.md` | Manual wide menu and accessibility review at V10 |
| V1 gate | 1.1–1.4 | PASS | 648a2fd + `V1`, wide completion in `V2` | Historical integration 103/103, two unrelated Mac alert journeys BLOCKED by environment. Wide follow-up validated with V2. | `V1.md`, `.build/vision/V1/`, `V2.md` | — |
| 2.1 Sample and magnify | V1 | PASS | `d334f4b`, `bef284d` + `V2` | 18 GPU affine cases, pressure mean and gradient, final curl and divergence, edge and step-zero handling | `V2.md`, `.build/vision/V2/operators-4.log` | — |
| 2.2 Glyphs | 2.1 | PASS | `d334f4b`, `bef284d` + `V2` | τ bound, area product, isotropy, half-curl and pressure directions | `V2.md`, `glyph.log`, `operators-4.log` | — |
| 2.3 Equation terms | 2.2 | PASS | `7996d67`, `f0d8a9a`, `8fc6e3b` + `V2` | Five stage samples match trace; correction, acceleration, channel ghost, refusal/retry and 20 cycles (0 B growth); physical F5 passed | `.build/vision/V2/{lab-vision-operators-steps,physical}.log` | — |
| V2 gate | 2.1–2.3 | PASS | `6dc4e44` + `V2` | Both builds, 77 state tests, focused native journeys, operators 2/2, projection 4/4, probe 6/6, invariant, V0 replay and timing passed; maximum busy ratios 1.006 disabled, 1.234 enabled | `V2.md`, `.build/vision/V2/`, `$RUN/V2.patch` (V1→V2) | Push through V2 then 3.1 |
| 3.1 Streakline | V1 | PASS | `909cc52` | GPU translation, switch, wrap, allocation, exit and line regressions passed | `.build/vision/V3/{streak,lines}.log` | — |
| 3.2 Polygon | 3.1 | PASS | `7b5bc62` | Rotation, translation, cancellation and circle regressions passed | `.build/vision/V3/polygons.log` | — |
| 3.3 Histories | 3.2 | PASS | `c112b0d` | 600 samples, rectangular CPU fixtures and comparison passed | `.build/vision/V3/histories.log` | — |
| V3 gate | 3.1–3.3 | PASS | `b2b0ea4` + `V3` | Both builds, 80 state tests, 9 native journeys, invariant, V0 replay, max ratios 0.997 disabled and 1.209 enabled | `V3.md`, `.build/vision/V3/`, `$RUN/V3.patch` | Authorized endpoint reached |
| 4.1 Quantitative fields | V2 | PASS | `3419621`, `7486240` + `V4` | GPU plane, saddle decider, constant, clipping, lock, stitching and retry passed | `.build/vision/V4/fields9.log` | — |
| 4.2 Vortex anatomy | 4.1 | PASS | `1f0f02d`, `2d53e01` + `V4` | Signed W and Taylor–Green reconstruction at 32², 64², 128² passed | `.build/vision/V4/lab-vision-fields-anatomy.log` | — |
| V4 gate | 4.1–4.2 | PASS | `2d53e01` + `V4` | Both builds, 82 state tests, 18 native journeys, V0 replay, invariant and budget; max enabled paired ratio 1.231 | `V4.md`, `.build/vision/V4/`, `$RUN/V4.patch` | Authorized endpoint reached |
| 5.1 Two inks | V3 | PASS | `cf3a85e` + `V5` | Channel isolation, overlap fixtures, ribbons and recovery | `V5.md` | — |
| 5.2 Presentation | 5.1 | PASS | `4d339b9`, `96ebf7f` + `V5` | Pixel-only bloom, repeated taps and equal accepted-step fields | `V5.md` | — |
| 5.3 Moving LIC | 5.2 | PASS | `b586326` + `V5` | Every step, maximum busy ratio 1.077; fallback and cache | `V5.md` | — |
| V5 gate | 5.1–5.3 | PASS | `07b6ce5` + `V5` | Both builds, 83 state tests, three native destinations, 21 integration and 9 workspace/replay checks | `V5.md`, `.build/vision/V5/`, `$RUN/V5.patch` | V6.1 awaits authorization |
| 6.1 Session | V3, V4 | PASS | `233a671`, `cd2d8e0` + `V6` | Exact endpoint, restoration and allocation checks passed | `.build/vision/V6/session1.log` | — |
| 6.2 Double gyre | 6.1 | PASS | `24c3c9e` + `V6` | Fourth order and separator passed | `.build/vision/V6/gyre.log` | — |
| 6.3 Playground | 6.2 | PASS | `fe34ddc`, `a4c88e3` + `V6` | CPU/Metal, parser, native editing and roots passed | `.build/vision/V6/math.log`, `V6.md` | — |
| 6.4 Ride and reverse | 6.3 | PASS | `a4c88e3`, `556c83e` + `V6` | Unsteady return, refinement and heat stencil passed | `.build/vision/V6/session1.log` | — |
| V6 gate | 6.1–6.4 | PASS | `64bd8e4` + `V6` | Both builds, 84 state, 15 UI, 38 integration, 9 workspace/replay; prescribed ratio 1.0203 | `V6.md`, `.build/vision/V6/`, `$RUN/V6.patch` | V7.1 awaits authorization |
| 7.1 Boundaries | V0 | PASS | `e113224` | Matrices and 12 byte-identical V0 fixtures | `.build/vision/V7/71/` | — |
| 7.2 Shear | 7.1 | ACTIVE | `ad21dc9` | FFT projection vs DFT 2.22e−16 | `.build/vision/V7/76b/` | Slow run |
| 7.3 Couette | 7.1 | ACTIVE | `f0e8a4f` | Ghosts, profiles, regression passed | `.build/vision/V7/73/` | Slow run |
| 7.4 Cavity | 7.3 | ACTIVE | `6edd4c7` | Rest, walls and operator passed; 800 cap | `.build/vision/V7/74b/` | Slow run |
| 7.5 Edge velocities | 7.4 | PASS | `ef58e03` | Both schemes, incompatible flux, F1–F5 | `.build/vision/V7/75/` | — |
| 7.6 Lamb–Oseen | 7.5 | ACTIVE | `1e21849` | 64² passed; 256² pilot hit 200 cap | `.build/vision/V7/76b/` | Retest higher cap |
| 7.7 Qualification | 7.1–7.6 | ACTIVE | `1e21849` | Pilot logged on AC | `.build/vision/V7/76b/` | Slow benchmarks |
| 10.2 Human evidence | V1 | NOT TESTED | — | Protocol and blank table prepared; no sessions | `HUMAN.md` | Recruit participants; run on physical devices |
