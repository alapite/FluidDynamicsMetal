# Visual fluid gap closure — verification ledger

- **Plan:** `docs/plans/2026-12-19-visual-fluid-gap-closure.md`
- **Authorized endpoint:** **V1** (assignment “V0 through V1”). Stop after V1 and hand off V2.
- **Run directory:** `/Users/abiola/Code/Swift/FluidDynamicsMetal/.build/vision/run.1mDtPu` (recorded in `.build/vision/CURRENT_RUN`)
- **HEAD:** base `648a2fd` on `master`. At the user's request, V0–V1 was committed as `69ad7e4` on branch `vision-v0-v1` and pushed to `origin` (2026-12-19). `master` is unchanged.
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
| 1.4 Native navigation | 1.2 | ACTIVE (views, Hide panels and Learn PASS; wide layout TODO) | 648a2fd + `V1` | Views, Hide panels and Learn question done; new journey PASS on Mac, iPhone and iPad (both orientations); iPhone 23/23, iPad 23/23, Mac UI 41/43 (2 BLOCKED, environment). Wide three-region Mac/iPad layout **not built**. | `.build/vision/V1/{iphone-test-3,ipad-test-4,mac-ui-2}.log` | Build the wide layout (inspector right, equations above playback) without breaking existing journeys |
| V1 gate | 1.1–1.4 | PASS for 1.1–1.3 and the implemented 1.4 scope; 1.4 wide layout TODO; 2 Mac UI journeys BLOCKED (environment) | 648a2fd + `V1` (`$RUN/V1.patch`) | Builds PASS; integration 103/103; tools-off paired ratio 0.999–1.010 (≤1.10); tools-on median 1.18–1.19, busy 1.24 (≤1.25, thin); diff-check clean. First runs that failed are kept: harness compiles, iOS layout, Mac 3D focus. | `V1.md`, `.build/vision/V1/` | Stop at the endpoint. Hand off V2 (2.1) as described in V1.md, “V2 readiness”. |
| 2.1–2.3 Mathematics inspector | V1 | TODO | — | — | — | Out of this assignment's scope (endpoint V1). See V1.md, “V2 readiness”. |
| 10.2 Human evidence | V1 | NOT TESTED | — | Protocol and blank table prepared; no sessions | `HUMAN.md` | Recruit participants; run on physical devices |
