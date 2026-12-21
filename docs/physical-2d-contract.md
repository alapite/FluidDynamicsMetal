# Physical 2D solver contract (Fluid Lab F1–F5)

This contract defines a **separate** dimensionless solver, `PhysicalFluid2D`. It does not change the legacy 256² lesson solver (`FluidSimulation`), whose step counts, swirl enhancement and motion damping are numerical choices with no physical units. Every quantity below has explicit units: lengths in L, times in T, velocities in L/T, kinematic viscosity ν in L²/T and density 1.

### Matched Taylor–Green samples and paused spectra

The paired path accepts only the verified periodic Taylor–Green presets. Either grid size or viscosity may change. Both solvers clip their last native step to the same Float representation of k/10 T, k = 1…10. Halted, unconverged or unequal-time results do not yield a comparison. Each energy ratio uses its own reset energy and exact exp(−4νt). The reported A − B RMS uses stored MAC faces including both seam copies. Restrict to the coarser grid first: average r coincident normal faces along their length, or r² cells for a scalar, where r is the grid ratio. No physical time is assigned to Free Play.

For a paused periodic square, average adjacent faces to each cell centre and subtract each component's spatial mean. Normalize the full complex 2D FFT by N². Count both frequency signs once, including a single Nyquist representative per axis, and sum ½(|û|² + |v̂|²) in nearest-integer radius shells. Their sum must match the mean of ½|u′|² on those same centres within 10⁻⁵ relative (zero for constant input). This is a mean in L²/T², not the solver's integrated energy. One frame does not measure energy transfer.

## Equations

Incompressible Navier–Stokes with constant density 1:

∂**u**/∂t + ∇·(**u**⊗**u**) = −∇p + ν∇²**u** + **g**, with ∇·**u** = 0.

Here **g** = (g, 0) is an optional uniform driving acceleration, used only by the channel.

## Grid (staggered, MAC)

- **Grid and spacing.** The domain [0, Lx] × [0, Ly] has Nx × Ny cells, with Δx = Lx/Nx and Δy = Ly/Ny. x points right and y points up. These are mathematical axes; the display flips y once, at presentation.
- **Where values live:**
  - u(i, j) at (iΔx, (j+½)Δy), on x-faces;
  - v(i, j) at ((i+½)Δx, jΔy), on y-faces;
  - p(i, j) at cell centres.
- **Storage.** Float32 buffers indexed row by row:
  - u has stride Nx+1 and Ny rows;
  - v has stride Nx and Ny+1 rows;
  - cells have stride Nx.
- **Periodic axes.** On a periodic axis the last face column or row is unused and indices wrap.
- **Divergence**, per cell:
  (Du)(i, j) = (u(i+1, j) − u(i, j))/Δx + (v(i, j+1) − v(i, j))/Δy.
- **Gradient**, per face:
  (Gp)ᵤ(i, j) = (p(i, j) − p(i−1, j))/Δx, and the same for v.
- **Matched operators.** D·G is the compact 5-point Laplacian, so after an exact projection D**u** = 0 to rounding. This is the property the legacy collocated solver lacks (INVESTIGATION-PRESSURE.md).

## Spatial discretization

- **Advection.** Conservative second-order centred fluxes (Harlow–Welch). For u at face (i, j):
  ∂(uu)/∂x ≈ (ū_E² − ū_W²)/Δx and ∂(vu)/∂y ≈ (v̄_N ū_N − v̄_S ū_S)/Δy.
  - ū_E and ū_W are averages of the neighbouring u faces at the adjacent cell centres.
  - ū_N, ū_S, v̄_N and v̄_S are two-point averages at the cell corners (iΔx, (j+1)Δy) and (iΔx, jΔy).
  - v is symmetric.
- **Diffusion.** The centred 5-point Laplacian of each velocity component.

## Time integration

- **Projected explicit Runge–Kutta.** P is the projection. N is the tendency −∇·(**u**⊗**u**) + ν∇²**u** + **g**, with boundary values imposed.
  - **RK2** (Heun, the default):
    **u**¹ = P(**u**ⁿ + ΔtN(**u**ⁿ)), then **u**ⁿ⁺¹ = P(½**u**ⁿ + ½(**u**¹ + ΔtN(**u**¹))).
  - **RK3** (SSP, Shu–Osher): the same projected stages with weights (1), (¾, ¼) and (⅓, ⅔). It is used where RK2's weak instability for centred advection matters; each experiment records which integrator it uses.
- **Step size.** Every step chooses
  Δt = min(C/max(|u|/Δx + |v|/Δy), D/(ν(1/Δx² + 1/Δy²)), t_end − t),
  with C = D = 0.4. The rate is the maximum over all faces of the current state. The last step is shortened to land exactly on t_end.
- **Stability limits recorded in F1** (`logs/lab-physical-reference.log`):
  - **Diffusion.** The grid-scale eigenvalue of ν∇²ₕ is −4ν(1/Δx² + 1/Δy²). Heun is stable for νΔt(1/Δx² + 1/Δy²) ≤ 0.5, and SSP-RK3 for ≤ 0.628. A seeded grid-scale mode grows exactly beyond these limits and decays below them. The contract uses 0.4.
  - **Advection.** Centred differencing has imaginary eigenvalues up to i·(|u|/Δx + |v|/Δy). Heun amplifies a purely imaginary eigenvalue z = iy by √(1 + y⁴/4) per step: at most 1.0032 at C = 0.4. Viscosity must damp that growth. SSP-RK3 is stable for y ≤ √3.
  - **Run-time check.** If the rate is non-finite, or Δt falls below 10⁻⁷ of its initial value, the solver halts and reports why; it does not continue with a corrupt state.
  - **End of run.** When t reaches t_end the GPU sets a `finished` flag; every later kernel returns without writing, and a step with Δt = 0 is not recorded. Run and Step are refused after that; Restart resets.

## Pressure projection

- **Equation.** Each projection solves (D G φ) = D**ũ** on fluid cells for φ = Δt·p, then sets **u** = **ũ** − Gφ on every face that the projection may change.
- **Reference solve (F1).** Exact, by a separable discrete Fourier transform. The gauge is mean φ = 0.
- **GPU solve (F2–F5).** Jacobi-preconditioned conjugate gradients on K = −D G, in Float32, as **one dispatch per solve**: a single 1024-thread threadgroup iterates with device-memory barriers until it stops, so there are no CPU round trips and no encoded iteration budget.
  - **Operator table.** At reset `physicalBuildOperator` stores, per cell, four neighbour coefficients and indices, the outlet Dirichlet term and the inverse diagonal (48 bytes). The operator is applied in difference form Σ c(x_c − x_nb) + e·x_c, which keeps Float32 rounding proportional to the residual, not to |x|.
  - **Warm start.** φ = Δt·p is kept in four slots: one for the reset projection and one per Runge–Kutta stage (stages need different scales). Each slot is rescaled by Δt/Δt_previous before reuse, so a shortened final step does not start from a mis-scaled guess.
  - **Stop:** when the recursive residual, which equals the post-projection divergence, has RMS over fluid cells ≤ τ, or after a maximum iteration count. τ = 10⁻⁶ T⁻¹ for the swirl and channel, cap 200. For the cylinder τ = 10⁻⁴ T⁻¹ (10⁻⁵ in D/U units), cap 4000 (5000 for the cold reset projection): the Float32 divergence floor there is about ε·U/Δx ≈ 1.8·10⁻⁵ T⁻¹, so a tighter τ only spends iterations on rounding noise.
  - **Bookkeeping:** iterations, peak iterations and solves that hit the cap ("unconverged") are counted and reported. Every verified run has 0 unconverged solves.
  - **Singular systems.** Periodic and closed systems are singular. The right-hand side has its fluid mean removed, and the iterate's mean is removed, which is the compatible gauge.

## Boundary conditions

`PhysicalFaces` validates the combination before allocation. Raw x/y pairs
`0/0`, `0/1`, `1/1` mean respectively all periodic, periodic x with fixed
normal y faces, or fixed west / pressure outlet east / fixed south and north.
Other combinations are refused unless explicitly listed below. Only the
pressure outlet anchors the potential. A fixed face is imposed before D and
excluded from G and the operator. For singular systems the published φ has
zero fluid mean; G and warm starts use its pre-shift differences to avoid
rounding both operands again. A body mask requires the inlet/outlet channel.

| Boundary | u | v | p (φ) |
|---|---|---|---|
| Periodic | wrap | wrap | wrap |
| Moving upper wall (y policy 1) | ghost u = 2 U_lid − u | zero | Neumann |
| Closed sides (2/1) | zero, including lid corners | ghost v = −v | Neumann |
| Prescribed edges (3/2) | fixed west/east, reflected about specified south/north value | fixed south/north, reflected about specified west/east value | Neumann |
| No-slip wall at y = 0 or Ly | ghost u = −u (zero at the wall) | v = 0 on the wall face | Neumann (no wall-face term) |
| Inlet x = 0 (channel) | u = 6U y(H−y)/H² at face centres, fixed | ghost v = −v (zero at the inlet) | Neumann |
| Pressure outlet x = Lx | face updated by momentum with ghost u = u (zero gradient), then corrected | ghost v = v | Dirichlet: φ = 0 on the outlet face (ghost φ = −φ) |
| Solid mask (cylinder) | blocked faces u = 0 | blocked faces v = 0 | Neumann across blocked faces; solid cells excluded |

- **Solid mask.** A cell is solid when its centre lies inside the body. A face is blocked when either adjacent cell is solid, so there is no flux through the body (no penetration). Tangential no-slip is enforced by the zero blocked faces, which makes the body a first-order staircase.
- **Pressure operator.** The Laplacian couples a fluid cell only through open faces; the outlet face uses its Dirichlet ghost.
- **Specified velocities.** Impose reset at t=0. For RK2 use input/output offsets (0,1), (1,1); for SSP-RK3 use (0,1), (1,½), (½,1), multiplied by the actual clipped Δt. Ghost = twice the analytic tangential value minus the interior value. Before every singular solve with prescribed data integrate all four normal faces with outward signs. Report raw flux F and halt before mean removal if |F| exceeds 10⁻⁶ max(absolute flux integral, U_ref × perimeter).

## Diagnostics (per step, on the GPU)

- t and Δt.
- Kinetic energy ½Σ(u² + v²)ΔxΔy over all faces.
- The rate max(|u|/Δx + |v|/Δy) and the advective and diffusion numbers.
- RMS and maximum divergence over fluid cells after projection.
- CG iterations used and the number of unconverged solves.
- Inlet and outlet volume flux Σu Δy, and a point probe of v.

## Benchmarks and pass criteria

V7 qualification candidates start at RMS tolerance 10⁻⁶ T⁻¹ and 200 CG
iterations per stage (5000 cold). The periodic unit-square shear uses
projected SSP-RK3, ν = 0.001, C = D = 0.4; compare unique vertical faces
against the independent 512² Double reference at 0.25 and 0.5 T.
The first shear qualification hit 200 iterations at t=0.427534. Allow
800 iterations per stage, retaining the same residual tolerance.
The Re=100 cavity retains 10⁻⁶ T⁻¹ but allows 800 iterations per stage:
the initial 128² pilot hit 200 within four steps (`V7/74/gate.log`).
Lamb–Oseen uses [−4,4]² translated to storage coordinates, Γ=1, ν=0.05,
initial age 1 T, RK2. Evaluate the isolated swirl at MAC faces, imposing its
edge data at every stage. Average adjacent faces to each centre; for r≤2
compare the tangential component with the exact value and use centred
differences of those centre velocities for signed peak curl.
At 256² three early Oseen projections reached 200 iterations. Retain the
10⁻⁶ target and use a 1000-iteration stage cap for this preset.

| Order | Case | Pass |
|---|---|---|
| F1 | Periodic Taylor–Green on [0, 2π]²: u = sin x cos y, v = −cos x sin y, both times e^(−2νt). ν = 0.01 and 0.1, t = 1, grids 32², 64² and 128², Double precision. | Zero mean; divergence at rounding level; energy ratio E(1)/E(0) against e^(−4νt); convergence norms. Result: second-order convergence, energy ratio within 0.13% on 32². |
| F2 | The same Taylor–Green on the GPU in Float32. | Finite; L2 error falls under refinement for both ν; finest relative error < 2%; post-projection RMS divergence < 10⁻⁴ T⁻¹. |
| F3 | Channel periodic in x, no-slip walls, H = 1, ν = 0.1, g = 0.8. Start from rest, and separately from the analytic profile u = g y(H−y)/(2ν). | At t = 8 on 64 cells across, relative profile L2 error < 2%; normal wall flux < 10⁻⁵ of the peak 1.0; error falls under refinement; mass balance reported. |
| F4 | Channel 2.2 × 0.41, cylinder centre (0.2, 0.2), D = 0.1, parabolic inlet with mean U = 1, ν = UD/Re, Re = 20 and 100, 10 and 20 cells per diameter, a fixed small asymmetric initial perturbation. | No penetration; time-averaged inlet/outlet flux mismatch < 1% after the transient; steady wake at Re = 20; alternating wake for ≥ 5 cycles at Re = 100; dominant frequency within 15% across resolutions. |

The F4 geometry follows the Schäfer–Turek 2D benchmark (1996). With mean speed 1 and ν = 0.1/Re it is dynamically similar to their 2D-1 (Re = 20) and 2D-2 (Re = 100) cases, whose reference Strouhal number for 2D-2 is about 0.30. Any comparison with that number is reported for context only: the staircase body here is first order.

## V7.4 cavity acceptance, revision 2 (2026-12-21)

**Scope.** Only the 128² Re=100 velocity experiment is a candidate for
promotion. On the unit square use the discontinuous rightward lid U=1,
ν=0.01, rest start, RK2, C=D=0.4 and the pressure settings above.
No smoothing, corner exclusions from the solver, or changed physics.
The [original test and investigations](verification/vision/V7.md) remain
historical evidence. Revision 1 failed because it required decreasing
error against a finite-grid table. Two independent formulations converge
toward one another while moving away from that table. Revision 2 retains
the historical absolute bound and measures refinement against a separate
solution verified by spectral data. These thresholds were informed by the
investigation; only a fresh run after freezing this revision counts.

**All of the following must pass:**

1. Run the short operator, rest, wall and stage checks first. Generate
   fresh 32², 64², 128² and 256² MAC fields at the common endpoint 22 T,
   clipping steps at each integer T. Require the relative full-vector L2
   change over each of the last three unit intervals to be <10⁻⁵, dividing
   by max(current norm,10⁻¹²). A later steady state cannot substitute.
   Require finite fields, no halt, zero unconverged solves, maximum
   completed-step RMS divergence <10⁻⁴ T⁻¹ and absolute normal speed
   <10⁻⁵ U on all walls at each integer T. Retain the original 100 T
   capped steady-state diagnostic, independent of the common-time run.
2. **Ghia:** retain the exact [plan coordinates and pairings](plans/2026-12-19-visual-fluid-gap-closure.md#v7--expand-physical-experiments-one-benchmark-at-a-time).
   Linearly interpolate native MAC faces. Report every measured value,
   reference, signed and absolute error, maximum and component RMS.
   Each 128² RMS must be <0.03 U. Report the original 32→128 trend;
   improvement against Ghia is no longer a pass condition.
3. **Reference:** regenerate the independent Double steady streamfunction–
   vorticity solutions at 32, 64, 128, 256 and 512 intervals per side.
   Require scaled Newton residual <2e−14, last update <1e−9 and physical
   Poisson/transport max residuals <1e−9 / 2e−5. Against the reflected
   Botella & Peyret Re=100 data (Tables 2, 3, 5), all five absolute
   errors must decrease on each doubling. At 512 require errors <1e−4
   for each velocity extremum, <1e−3 for centre curl and <1e−2 for
   mid-lid curl. CPU wall checks do not qualify GPU wall shear.
4. **Profiles:** for each component compare both the Ghia stations and
   every native centreline sample to the cubic-spline CPU512 profile
   and separately to CPU512 + (CPU512 − CPU256)/3 at the same coordinates.
   Each of the eight RMS sequences must decrease strictly on every GPU
   doubling and each 128² error must be <0.001 U. Report agreement with
   Ghia without requiring a solver to disagree with any given station.
5. **Spectral and vortex checks at 128²:** fit three-point parabolas on
   native centrelines. Absolute error <0.001 U for each of u minimum,
   v maximum and v minimum against −0.2140424, 0.1795728 and −0.2538030.
   Compare bicubic primary ψ minima against CPU512 with zero wall gauge:
   Euclidean position error <0.002 L and relative strength error <0.005.
6. **Spatial order:** restrict pairs of fine normal faces by averaging.
   Use dual-volume-weighted RMS differences over both components at
   distances ≥1/8 L from every wall. Require log₂(D64,128/D128,256) ≥1.8.
   Report whole-domain, wall, lid-corner and bottom-corner rates separately.
   Report secondary vortices and wall curl; quantitative wall shear and
   singular-corner accuracy are outside the supported claims.

Numerical acceptance alone does not authorize UI exposure. V7.7 still
requires the 128² actual-session endpoint, plot, prediction, restoration
and regression checks before promotion. The failed 512² **GPU** pilot
is not a required field or a substitute for the **CPU** reference.

## Results (verified, December 2026)

V7 offers exactly these additional settings. All four finished with zero
unconverged solves. Times are physical T, velocities L/T. Diagnostics use
the unused inlet lane for Eᵥ only in shear; the session reports no inflow.

| Setting | Endpoint | Verification |
|---|---:|---|
| Periodic shear 256², δ=0.05 | 1 | Eᵥ relative errors 0.1052%, 0.3795% at 0.25, 0.5; final RMS divergence 1.98e−5 T⁻¹ |
| Couette 64² from rest, U=1, ν=0.1 | 8 | Relative L2 0.0001154 against transient at 1 and 0.0003062 against steady at 8; zero divergence |
| Isolated Lamb–Oseen 256² | 1 | Maximum relative velocity L2 0.000201 and peak curl error 0.547%; RMS divergence below 1e−6 T⁻¹ |
| Lid-driven cavity 128², Re=100 | 22 | 18,040 steps, centre (u,v) = (−0.208827, 0.057514); renderer faces identical to revision 2 benchmark |

The cavity clips Δt at every integer T, including during interactive runs.
Report the minimum of ψ reconstructed by integrating u from the bottom,
with a local quadratic fit including the mixed derivative. The two plotted
profiles use the native faces at x=0.5 and y=0.5. Signed curl is qualitative
at the lid corners; the experiment does not measure wall shear.

Run after the Mac build, serially:

```bash
python3 -m unittest discover -s Tests/Integration -p 'slow_vision_physical.py' -v
python3 -m unittest discover -s Tests/Integration -p 'test_lab_physical.py' -v
```

Use the [V7 reference environment](verification/vision/V7.md) with NumPy
and SciPy for the slow suite. See V7 for separate historical and revised results.

Logs are in `docs/verification/fluid-lab/logs/lab-physical-*.log`.

- **F1** Double reference: second order; Heun diffusion limit 0.5, SSP-RK3 0.628.
- **F2** GPU Taylor–Green, relative L2 error: ν = 0.01: 6.42e-5, 1.61e-5, 4.02e-6; ν = 0.1: 6.50e-4, 1.61e-4, 4.06e-5 on 32², 64², 128² (order 2.00). RMS divergence ≈ 10⁻⁶ T⁻¹.
- **F3** Channel at t = 8, relative profile L2 error from rest: 5.0e-3, 1.0e-3, 1.7e-4 on 16, 32, 64 cells; wall normal flux exactly 0.
- **F4** Cylinder: Re 20 steady (probe spread < 2·10⁻⁶), recirculation length 0.80 D on both grids; Re 100 St = 0.308 (10 per D) and 0.308 (20 per D), 11 cycles, a 0.2% change between grids; flux mismatch < 1.5·10⁻⁴; 0 unconverged solves.
- **F5** Every offered preset reaches its end time through the UI session in ≤ 32-step frames, and its plotted trace reproduces the benchmark (swirl energy within 0.5% of e^(−4νt), channel centre within 1%, Re 20 steady, Re 100 St 0.310).

## Claims allowed

Only quantities verified by these benchmarks are presented as physical. The lab may say that a viscosity ν produces a measured decay, profile or shedding frequency **in this solver and regime**. It may not claim accuracy outside the tested resolutions, Reynolds numbers or geometries, turbulence, or equivalence to the legacy lesson solver's step counts and damping.

## Face viscosity readout

At a completed physical sample, the inspector reports ν times the five-point Laplacian at u(nx/2,0) and v(nx/2,1), in L/T². These are distinct staggered faces, not a collocated vector. Each second difference uses its own squared spacing. The south u neighbour wraps to ny−1 for periodic y, or is −u(nx/2,0) at a stationary wall. The south v neighbour is the stored normal face. These fixed stencils avoid the cylinder and inlet/outlet for all offered settings.
