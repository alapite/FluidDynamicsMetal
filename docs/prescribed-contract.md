# Prescribed velocity in two dimensions

One **P** is one dimensionless unit of the independent variable `t`. Positions use coordinate units, velocity units/P, acceleration units/P². No conversion to seconds, physical T or teaching steps is defined. The field is imposed, not projected or forced. Opening pauses Free Play and cancels queued input. Closing discards the independent experiment and keeps Free Play paused.

## Coordinates and fields

The cell centre is `origin + (i+½,j+½)/128` with y up. Rotation `(−y,x)`, saddle `(x,−y)`, translation `(0.25,0)` and expressions use 256² cells on [−1,1]², ending at 2π P. The double gyre uses 256×128 on [0,2]×[0,1], ending at 20 P. Its conventional streamfunction is

```
b = ε sin(πt/5)                ε = 0 or 0.25
f = x + b x(x−2)               f_x = 1 + 2b(x−1)
ψ = 0.1 sin(πf) sin(πy)
u = −0.1π sin(πf) cos(πy)
v =  0.1π f_x cos(πf) sin(πy)
```

The mixed partials cancel in divergence. At the vertical walls f is 0 or 2; at the horizontal walls sin(πy) vanishes. For the teaching convention `(ψ_y,−ψ_x)` the contour channel stores **−ψ**. No streamfunction is claimed for an arbitrary expression.

The probe and loop use centred differences with h = 1/128. A positive curl `v_x−u_y` is counterclockwise. `W = (u_x−v_y)²+(v_x+u_y)²−curl²` has the strain/rotation interpretation for incompressible fields. At image borders the texture sampler clamps; use interior points for quantitative comparisons. The square loop compares 16 midpoint samples per side with a separate 16×16 curl integral. In rigid rotation both are `2(16/128)² = 0.03125` units²/P.

## Time, parcels and return

Double-precision outer intervals are at most 1/120 P (1/240 in the refinement experiment). Compensated addition limits clock drift. Clip to the remaining interval, assign the requested endpoint and never emit an empty step. Equal RK4 subdivisions limit each axis to half a velocity cell. Check all four stage velocities, retry a rejected interval with more subdivisions, and refuse above 64. Refinement holds the subdivision count fixed for a given field. A parcel leaving the box stops; return RMS excludes stopped markers.

The violet material lattice and stripe follow the same stages. The yellow streak retains up to 128 releases, one per 12 forward intervals after the initial release. The blue streamline freezes time and uses normalized midpoint steps. The observer plot samples the parcel, even with a fixed camera. Local change holds the midpoint position fixed, convection multiplies the spatial Jacobian by velocity there, and the along-path difference divides the endpoint velocity change by signed elapsed time. One sample per accepted interval until exit; the display subsamples long histories. Riding translates only the view. Reduce Motion leaves the view fixed.

Reverse uses each saved interval in reverse order, with its original subdivision count, evaluating the same immutable field at decreasing stage times. Negative `h` is equivalent to integrating `−u(x,t_end−s)` in increasing return time `s`. A separate R32Float patch uses midpoint semi-Lagrangian backtracing with bilinear interpolation and zero exterior. Normalized L1 is `Σ|returned−original| / Σoriginal`. Refining only this grid doubles each dimension. Repeated interpolation and open-edge loss are irreversible.

**Diffusion only** starts a separate motionless patch. The zero-flux five-point update uses κ = 1/1024 units²/P, Δt = 1/128 P and Δx = 1/128, giving λ = 1/8. Centre weight 1−4λ = ½ and four weights ⅛ form a convex combination; missing neighbours repeat the edge cell. Each action advances 32 steps (¼ P).

## Expressions and critical points

Each component allows decimal literals, x, y, t, π or pi, parentheses, unary signs, `+ − * /`, powers 0…8 and `sin`, `cos`, `exp`. Maximum 256 characters, nesting 16, 128 postfix instructions and 32 stack slots. Each instruction is a float4 (opcode, immediate, source character, reserved). Swift evaluates in Double with the same Float constants as Metal. No entered source is compiled or executed.

Conservative interval checks cover the entire domain and time range, including a near-zero denominator margin of 1e−7. They can reject mathematically safe expressions when terms cancel. Invalid input retains the last accepted scene. Paused root searches bracket both components on adjacent centres, refine a bilinear zero by Newton iteration, and use the Jacobian trace, determinant and discriminant. Near-singular estimates are uncertain. At most 32 candidates are displayed. This local test cannot certify all roots, especially at boundaries, unresolved scales or non-isolated zeros.
