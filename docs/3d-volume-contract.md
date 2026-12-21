# 3D Volume, Clip Plane and Streamtube Contract (Fluid Lab H1–H2)

This contract adds presentation layers to the Mac 3D lesson. It sits next to
`docs/3d-inspection-contract.md`, which is hash-pinned and unchanged. Coordinates,
camera, sheet sampling, the square-root palette and the tracer rules come from
that document.

These layers only read simulation data. They never write dye, velocity, pressure,
tracer or status data. They never change the solver, the 64³ grid, the 1,200-step
preview or the shader ABI of the existing passes.

## Inspection state

`InspectionState3D` gains three fields. Their defaults leave the existing view
unchanged.

- **`display`**: `slice` (the default), `volume` or `combined`.
- **`clip`**: `off` (the default), `keepAbove` or `keepBelow`.
  - The clip plane is the selected sheet's plane: XY is z = d, XZ is y = d and YZ is x = d.
  - `keepAbove` keeps dye whose coordinate along that normal is at least d.
  - `keepBelow` keeps dye whose coordinate is at most d.
  - Clipping affects only the volume layer.
- **`showStreamtubes`**: `false` by default.

The 3D inspection defaults are restored where they already were: on 3D entry and
on reselection. Restart keeps them.

## Volume (H1)

- **Ray.** For each pixel the ray comes from unprojecting NDC (x, y) at depth 0
  and at depth 1 with the inverse of `worldToClip`. That inverse is computed in
  Double. NDC uses the contract's single top-left raster conversion.
- **Interval.** The ray is cut to:
  - the unit cube, with inclusive slab tests, so a ray parallel to a face counts as inside only when it lies within the face;
  - the clip half-space;
  - the opaque scene depth.
- **Opaque scene depth.** The first render pass draws the sheet (except in `volume`), the tracers and the tubes into a `depth32Float` attachment.
  - A second pass reads that attachment as a texture and stops each ray at the first opaque surface.
  - In `combined`, this means the sheet hides the dye behind it, and the dye in front of the sheet is composited over it.
- **March.**
  - The path length is L = t₁ − t₀ and the segment count is n = ⌈L/Δs⌉, capped at 4096.
  - Each segment has length L/n and is sampled at its midpoint.
  - Concentration c is the cell-centred dye, trilinearly sampled at `clamp(world·64 − 0.5, 0, 63)`.
  - The GPU sampler is used where the device supports 32-bit float filtering; otherwise eight reads, as in the sheet.
  - Each segment's opacity is α = 1 − exp(−κ·clamp(c, 0, 1)·L/n).
  - Colour is the sheet's encoded palette for c, accumulated front to back with premultiplied alpha.
- **Early termination.** The march stops once the remaining transmittance is at or below 1/256.
- **Output.** The result (C, A) is blended as `one, oneMinusSourceAlpha` for both colour and alpha. The drawable's alpha therefore stays 1.
  - A miss, or a ray through empty dye, outputs (0, 0, 0, 0) and leaves the pixel's bits unchanged.
  - Any nonfinite result outputs zero.
- **Production constants.** κ = 10 per unit concentration per cube length, Δs = 1/128 and termination transmittance 1/256.
- **Uniform cube.** For uniform c, the segments sum to L exactly, so the opacity is exactly 1 − exp(−κcL) whatever Δs is.
- **Concentration versus opacity.** The volume shows accumulated opacity along a line of sight. The sheet shows the local concentration on a plane. The two are not the same quantity.
- **Guides.** The cube guides are drawn last, over the volume.

## V9 — ring and optional shading

The Mac ring uses the same 64³ solver and reset projection, with a separate
120-step qualitative recipe. Coordinates below are translated by −½ in each
axis. Sample `exp(−((r−0.22)²+(z+0.15)²)/0.055²)` at centres for dye, and
independently at x and y edges for the azimuthal vorticity source. Solve
`−ΔA = ω` with the seven-point stencil in Double, zero tangential values
and even reflection of the normal component. Symmetry gives
`Ay(i,j,k) = −Ax(j,i,k)`; Az is zero. Check the recomputed relative
residual ≤ 10⁻⁸ and Double divergence ≤ 10⁻¹⁰ after oriented face
circulation and rescaling to peak reconstructed speed 0.234375. The
cached seed is immutable. No post-reset forcing or velocity replacement.

The default Slice pass is unchanged. In Volume and Combined, Curl surface
replaces the dye march with a read-only `r32Float` field. Average the two
bounding faces for each centred velocity component; take central transverse
differences with even wall reflection and spacing 1/64, then the Euclidean
norm of the curl. The threshold is absolute (0.5, 1, 2 or 4 per simulation-time
unit). March between the clipped endpoints, stopping at the first threshold
crossing in either direction. Interpolate linearly between the two bracketing
values. The sheet, tubes and tracers limit the interval through opaque depth.
The hit is opaque blue. A miss is transparent; a clip cut is not a surface.

Surface normals point down the gradient, evaluated one voxel either side
of the hit. Shading uses 0.35 ambient plus 0.65 times the positive cosine
with direction (−0.4, 0.8, 0.5), normalized. A flat gradient gets ambient
alone. Optional dye lighting applies the same factor to colour at segment
midpoints, leaving absorption, transmittance and termination unchanged.
Camera interaction retains quarter ray count, skips dye lighting and
restores full quality on release. A refused curl allocation leaves the
underlying 3D session and dye view available for retry.

## Streamtubes (H2)

- **Seeds.** There are 32 seeds on the selected sheet: the sheet-local lattice s, t = (i + ½)/6 for i, j = 0…5, without its four corners. The order is t outer, s inner.
- **Velocity.** Each frame the tubes are traced through the velocity generation the image represents (`u/v/w.ping`). That field is frozen for the trace. Velocity uses the production reflected MAC sampler (`sampleVelocity`).
- **Integration.** Integration is by arc length, with Δs = 1/128 and at most 128 segments:
  1. v₀ = u(p); stop if |v₀| < 1e−4 or v₀ is nonfinite.
  2. m = clamp(p + ½Δs·v₀/|v₀|, 0, 1), clamped as in the tracer integrator, because outside the cube the reflected extension mirrors the flow.
  3. v₁ = u(m); stop if |v₁| < 1e−4.
  4. q = p + s·v₁/|v₁|, where s = Δs, or the shorter distance to the cube boundary. If s < Δs, the tube ends on the boundary.
- **Drawing.**
  - Each segment is drawn as an 8-sided tube of radius 0.005, with depth testing against the sheet and tracers (`lessEqual`, depth writes on).
  - Ring frames use the central-difference tangent.
  - Colour is #8CE99A, scaled by 0.35 + 0.65·|n·v̂| (headlight shading) so the tube reads as round.
- **Buffers.** The trace writes only `3D streamtube points` and `3D streamtube segment counts`. These are presentation buffers and not evolution resources.

## Acceptance (Tests/Integration/test_lab_volume.py)

**H1**, on an `rgba16Float` target, with both hardware and manual sampling, Δs = 1/64 and 1/256:
- An empty cube leaves every pixel's bits unchanged.
- Missed rays leave pixels exactly clear, and a camera facing away changes nothing.
- A uniform cube matches 1 − exp(−κcL) within 0.01 away from silhouettes. Premultiplied colour matches within 0.01. The view cases are:
  - outside, wide and tall views at 50% and 150% zoom;
  - a camera inside the cube;
  - rays grazing a face;
  - an opaque plane occluder;
  - three clip cases.
- All outputs are finite and lie in [0, 1].
- Affine ramps along x, y and z match an independent fine-step integral within 0.01.
- Long rays terminate at opacity ≥ 1 − 1/256.

**H2:**
- Seed lattices match on all planes.
- Zero flow and |u| = 5e−5 produce no segments.
- Constant flows give straight tubes: distance from the line < 2e−5, spacing error < 2e−5, and they end on the boundary with the exact segment count.
- An affine field matches an independent Double midpoint trace within 1e−4 while one cell inside the walls.

**Production FieldVisualization3D:**
- 24 lesson steps, each with three presentations cycling through 108 display, clip, plane, tube and tracer states, leave every u, v, w and dye generation and every tracer bit-identical to an unpresented run. The tracers move while hidden.
- Combined equals Volume outside the sheet footprint.
- An empty clip half-space shows no dye.
- Tubes behind the opaque sheet are hidden inside its footprint and appear when the camera is reversed.
- A zero viewport defers without error.
- GPU time is recorded, not gated.
