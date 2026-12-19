# Review: visual mathematics gap-closure plan

**Reviewed document:** [2026-12-19-visual-fluid-gap-closure.md](2026-12-19-visual-fluid-gap-closure.md)
**Date:** 19 December 2026 · **Checked against:** `a109181` (clean tree)
**Method:** the plan was read in full, and its mathematics was recomputed by hand. Its claims were compared with the source code. No builds or tests were run.

## Verdict

The plan is strong and ready to use after the corrections below. Its rules on numerical honesty, sampling and evidence are unusually good.

### What was checked and found correct

- **Fixture mathematics.** Rigid rotation `a(−y,x)` gives curl `2a`, divergence 0 and material acceleration `J·u = −a²(x,y)`. The saddle's eigenvalues are `±a`, dilation has divergence `2a`, and the pressure plane's gradient is `(3,−2)`.
- **Fixture representability.** With `a = 1/64` and cell centres measured from the domain centre, every fixture velocity is exactly representable in `rg16Float` on the 256², 320×180 and 181×319 grids. The plan should say this explicitly, so nobody later changes `a` and adds rounding error to the reference comparison.
- **Legacy stencils.** The `vorticity` shader (`Sources/Shared/Shaders.metal:225`) computes the full curl `vₓ − uᵧ` with spacing 1. The `gradient` shader (line 289) zeroes boundary cells after subtraction, which matches the plan's instruction to leave boundary overrides out of the gradient identity.
- **Couette transient.** The plan's series `U[y/H + Σ 2(−1)ⁿ sin(nπy/H) exp(−ν(nπ/H)²t)/(nπ)]` is right for a start from rest. At ν = 0.1 the n = 1 mode has decayed to about 4·10⁻⁴ by t = 8, so the steady comparison is sound.
- **Lamb–Oseen.** The plan's `v_θ` and its peak vorticity `1/(4πν(t+1))` are correct.
- **Double gyre.** There is no flow through any wall: `f = 0` at x = 0, `f = 2` at x = 2, and `sin(πy)` vanishes at y = 0 and y = 1. The conventional `u = −ψᵧ` matches V4's `u = ψᵧ` convention once V4 is handed `−ψ`.
- **Taylor–Green streamfunction.** `ψ = sin x sin y` reproduces the physical preset under V4's convention.
- **Vortex ring scaling.** `0.25 h/dt` with `h = 1/64` and `dt = 1/60` equals 0.234 domain lengths per time unit, which matches the 3D numerical contract. A rough estimate of how fast the ring moves on its own (about 0.6 of the peak core speed) suggests it will easily travel the required 2 cells within 120 steps, unless numerical spreading of the core dominates.
- **Referenced files and suites.** Every source file, contract and integration test the plan names exists in the repository.

## Fix before starting

### 1. V7 underestimates the new boundary work

`PhysicalFluid2D` currently supports only `XBoundary {periodic, inletOutlet}` and `YBoundary {periodic, walls}` (`Sources/Shared/PhysicalFluid2D.swift:35–36`). The new presets need boundaries that do not exist yet:

| Preset | Boundaries it needs | Present today? |
|---|---|---|
| Kelvin–Helmholtz | Periodic on both axes | Yes |
| Couette | Periodic x; walls on y, with the top wall moving | Moving wall: no |
| Lid-driven cavity | Walls on x and y; moving lid | Walls on x and moving lid: no |
| Lamb–Oseen | Time-dependent fixed velocities on all four sides, with a net-flux compatibility condition for the projection | No |

Each new configuration touches the projection and its pressure conditions. Make 7.1 a separate order with its own regression: F1–F3 from `docs/physical-2d-contract.md` must give unchanged results after the boundary changes. The statement that 7.2–7.5 are "independent after 7.1" understates Lamb–Oseen, which needs the most new infrastructure. Suggested order: Kelvin–Helmholtz (no new boundaries) → Couette → cavity → Lamb–Oseen.

### 2. The rigid-rotation return test cannot pass as written

The V6 check asks markers to return within 0.01 cell after one full turn of `(−y,x)` at Δt = 1/120. One turn takes 2π, which is 753.98 steps of that size. Without a shortened final step, the markers stop up to one step short or long of the full turn. At radius 1 that is up to about 1/120 world units, roughly one cell on the 256² grid. Require a shortened final step, as the physical solver already does (`t_end − t` in its Δt bound).

### 3. "Q" is really the Okubo–Weiss parameter

`Q = (uₓ − vᵧ)² + (vₓ + uᵧ)² − ω²`, with positive values meaning "strain dominated", is the Okubo–Weiss parameter W. The usual Q-criterion has the opposite sign: in 2D incompressible flow, `Q = −W/4`, and positive Q means rotation dominates. Call it W or "Okubo–Weiss". Otherwise a learner who later meets the Q-criterion will have learned the opposite sign. The expected fixture values (`−4a²` for rotation, `+4a²` for the saddle) stay as they are under W.

### 4. The baseline commit is out of date

The header names `7787ab2`, but HEAD is `a109181`, a merge commit. The only differences between them are this plan and `docs/visual-fluid-dynamics-assessment.md`, so no code has changed. V0 evidence should still record the real revision.

### 5. "Do not commit" clashes with ten gates of work

With no commits allowed:

- the ledger's "revision + dirty paths" column would never change, while the list of dirty paths grows to dozens of files;
- the uncommitted diff becomes too large to review gate by gate;
- the paired baseline/candidate performance runs and observation-invariant comparisons need a baseline build, and the plan does not say how to produce one.

Either allow one commit per gate on a feature branch, or say exactly how the baseline is built (for example, a `git worktree` of the baseline revision under `.build/vision/baseline/`).

## Make these precise

6. **The time unit "T" in prescribed sessions is undefined.** "Δt = 1/120 T" and "Run 20 T" borrow the physical solver's unit, but prescribed sessions have their own clock. Define the unit. The gyre's period is 10 time units, so 20 T means two periods.
7. **Lamb–Oseen peak curl.** The 5% requirement doesn't name a resolution. At 64 cells across `[−4,4]`, the initial core radius `√(4ν)` ≈ 0.45 is only about 3.6 cells, so the cell-centre peak will be noticeably low. Suggest 256, matching the velocity criterion.
8. **Kelvin–Helmholtz reference and test runtime.**
   - Name the resolution and method of the "independently refined Double run", for example a MAC grid at 512² in Double, or a spectral solver.
   - With δ = 0.05 the flow is already nonlinear early, which affects the t = 0.25 and 0.5 comparisons. Either use a smaller δ for the quantitative check, or state that both runs are compared in the nonlinear regime.
   - The current physical suite takes about 6 minutes. Running the cavity at 128² to steady state is limited by the viscous time step (Δt ≈ 1.5·10⁻³ at ν = 0.01), and the cap of 100 T allows tens of thousands of steps. Together with the Double references, this calls for a separate slow suite with a stated time budget.
9. **Ghia, Ghia & Shin data.** As far as I recall, the plan's digits match Tables I–II for Re = 100. However, in the full Table II, v = −0.10313 at x = 0.9531 does not fall smoothly between its neighbours, −0.08864 at 0.9453 and −0.07391 at 0.9609. I believe this is a known oddity in the table, but I'm only moderately sure. Check it against the publication, and report the error at each point as well as the RMS. With 8 samples, a 0.02 deviation at that one point uses about a quarter of the 0.03 RMS budget.
10. **The strain ellipse (2.2).** Radii `r·exp(τλᵢ)` from the full strain-rate tensor S already include expansion: the product of the radii grows as `exp(τ tr J)`. Drawn over the expansion circle, the expansion appears twice. Either use only the shape-changing (trace-free) part of S for the ellipse, or say that the ellipse replaces the circle.
11. **The tolerance "two destination-format ULPs" (V2).** Velocity, curl and divergence live in `rg16Float` textures, but probe readback is Float. Say which format the tolerance means.
12. **The vortex ring (9.1).** The text says "co-located azimuthal vorticity", but the implementation default stores the vector potential on cell edges. Vorticity must be sampled on those same edges as the right-hand side of the solve.
13. **The simulated allocation failure.** The observation invariant asks for one, but no mechanism exists. Name a test-only fault-injection hook in V1, so every later gate uses the same one.

## Scope

The opening prompt says to run every stage, continuing automatically after each pass. That is a lot of work for one pass, and context limits will force several hand-offs even with the ledger. Since the first useful delivery (same scene, pause, inspect, measure, release, one step) is V1, consider making V1 or V3 the default stopping gate and requiring approval before going further.

## Not covered by this review

- No build, unit, UI or integration test was run.
- Performance targets and simulator availability were not checked.
- The Ghia values were compared from memory, not against the publication.
