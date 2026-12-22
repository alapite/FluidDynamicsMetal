# Visual fluid gap closure — verification ledger

- **Plan:** `docs/plans/2026-12-19-visual-fluid-gap-closure.md`
- **Authorized endpoint:** **V10**, started at pushed `92c877d`, committed as `80c8fea` to `577c956`. Its overlay failure was fixed on 22 December and no automated check is open. Snapshot `$RUN/V10`, patch `$RUN/V10.patch` against `V9`. [V10 evidence and changed paths](V10.md).
- **Correction (V10):** tools-off ratios recorded from V4 to V9 are invalid; the test had stopped drawing the field. Corrected V10 result against V0: at most 1.002×. See [V10](V10.md).
- **V8 → V9:** snapshot `$RUN/V9`, patch `$RUN/V9.patch` against `V8`. [V9 evidence](V9.md).
- **V6 → V7:** `$RUN/V7-final.patch` against V6, snapshot `$RUN/V7-final`; original `$RUN/V7.patch` and `$RUN/V7` retained. [V7 evidence](V7.md).
- **Run directory:** `/Users/abiola/Code/Swift/FluidDynamicsMetal/.build/vision/run.1mDtPu` (recorded in `.build/vision/CURRENT_RUN`)
- **History:** V0–V1 started at `648a2fd`, committed as `69ad7e4`. V2 resumed at `0f804dd` on `vision-v0-v1`; local implementation and tests `2f26a39` through `8fc6e3b`, exercise and contract `a73d894`.
- **Host:** Apple M3 Pro, macOS 27.2.1, Xcode 27.3, Swift 6.4.4
- **Simulators:**
  - iPhone 17 Pro (iOS 26.4), `8393A81F-69D4-439E-AF8E-ED7665022800`
  - iPad Pro 13-inch (M5) (iOS 26.4), `98C63B09-8AB0-4B26-B9C4-5277D60FCBD5`

| ID | depends | state | HEAD + snapshot ID | checks/results | evidence | next action |
|---|---|---|---|---|---|---|
| 10.1 Automated journeys | V1–V9 | PASS (2 Mac UI BLOCKED at V10, passed 22 December) | 92c877d + `V10` | New journeys passed on Mac, iPhone and iPad; five defects fixed; every failure in the matrix compared individually | [V10](V10.md), `.build/vision/V10/session/` | — |
| 10.2 Human evidence | V1 | NOT TESTED | 92c877d + `V10` | Six-task protocol and blank tables ready; no sessions or physical devices | [HUMAN](HUMAN.md) | Recruit participants; run on physical devices |
| 10.3 Closeout | 10.1 | PASS | 92c877d + `V10` | README, dated assessment and this ledger updated; original assessment unchanged | `docs/visual-fluid-dynamics-assessment-2026-12-21.md` | — |
| V10 follow-up: overlay cost | V10 | PASS | 577c956 + follow-up change | 320×180 all tools on: 7 of 7 runs under 1.25× (1.115–1.205). Pixels and state identical in 36 combinations; integration 136/136; 89 state; iPhone and iPad 34 each | [V10](V10.md#follow-up-22-december-overlay-cost-reduced), `.build/vision/overlay/session/` | — |
| V10 gate | 10.1–10.3 | PASS across runs; 10.2 human evidence NOT TESTED | 92c877d + `V10` | Both builds; 89 state; Mac UI 53/55, 2 BLOCKED; iPhone and iPad 34 + Reduce Motion; integration 135/136; slow 5/5. At V10 the 320×180 overlay budget failed 5 of 7 runs (1.203–1.297×); fixed in the follow-up. Fluid Lab gate budget corrected, 3/3. Follow-up Mac UI 52/55 in the full run: 2 BLOCKED, and the volume reduced-target alert test FAILED because the controls panel covered its drag point. Test corrected; all 3 passed when rerun on a clear desktop | [V10](V10.md) | 10.2 |
| 9.1 Vortex ring | V0 | Focused PASS | df494fc, a30ce79 | 120 steps, +7.675 / −7.369 cells | [V9](V9.md) | Gate regression |
| 9.2 Curl surface and lighting | V0 | Focused PASS | 9bf5688, e132045, 7016125 | Sphere depth error 0.0772 voxel; rigid curl, clip, opacity and transitions | [V9](V9.md) | Gate regression |
| V9 gate | 9.1, 9.2 | PASS | d6c48d6 + `V9` | Both builds; 86 state, 7 Mac UI, 32 3D, 1 inspection, 12 volume and 12 baseline/workspace tests passed | [V9](V9.md), `.build/vision/V9/session/` | Stop at V9 |
| 8.1 Mirrored swirl | V7 | Focused PASS | d8f3d68 | Warm fork, refusal, drag, zero difference, confinement split | `.build/vision/V8/drag.log` | Gate regression |
| 8.2 Physical pairs | 8.1 | Focused PASS | 9eee240 | Ten matched samples; at 1 T absolute E/E₀ error 2.16e−4 → 5.44e−5 | `.build/vision/V8/matched.log` | Gate regression |
| 8.3 Periodic spectrum | 8.2 | Focused PASS | cef6b96, 39e5354 | Shell 1; Parseval 1.28e−14; 20 cycles 0 B growth after drawable pool correction | [V8](V8.md) | Gate regression |
| V8 gate | 8.1–8.3 | PASS across runs | 39e5354 + `V8` | Both builds, 85 state, 3 journeys per platform, comparison 6/6 across runs, physical 6/6, frozen replay and invariance. Small-grid overlay 1.280× FAILED combined, 1.227× PASS isolated | [V8](V8.md), `.build/vision/V8/session/` | Stop at V8 |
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
| 7.2 Shear | 7.1 | PASS | `458e8a4` | 256² errors below 0.38% | V7.md | — |
| 7.3 Couette | 7.1 | PASS | `f0e8a4f` | 64² final L2 0.0306% | V7.md | — |
| 7.4 Cavity (revision 1) | 7.3 | FAIL | `11b21e1` | Ghia RMS increases; all 17 GPU256 values closer to independent CPU512 than Ghia | V7.md | Historical result retained |
| 7.4 Cavity (revision 2) | 7.3 | PASS | `4eddf34` | Fresh 128² numerical gate; interior order 2.113, maximum profile RMS 0.000207 | V7.md | Promoted at 128² only |
| 7.5 Edge velocities | 7.4 | PASS | `ef58e03` | Both schemes, incompatible flux, F1–F5 | `.build/vision/V7/75/` | — |
| 7.6 Lamb–Oseen | 7.5 | PASS | `e15ab16` | 256² peak error ≤0.547% | V7.md | — |
| 7.7 Qualification | 7.1–7.6 | PASS | `482291e` / V7-final | 5/5 slow, 6/6 F1–F5, 121 broader checks; four settings promoted | V7.md | — |
