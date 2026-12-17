import Foundation

// Fluid Lab F4: flow past a circular cylinder in a channel (docs/physical-2d-contract.md). The geometry follows the
// Schäfer–Turek 2D benchmark (channel 2.2 × 0.41, cylinder diameter 0.1 centred at (0.2, 0.2), parabolic inlet with
// mean speed 1); only ν changes between presets, so Re = U D / ν. The body is a staircase of whole cells, so results
// are first-order near the surface and are compared across resolutions, not to the benchmark's literature values.
enum CylinderExperiment {
    static let length = 2.2, height = 0.41, diameter = 0.1, meanSpeed = 1.0
    static let center = SIMD2(0.2, 0.2)
    /// Wake probe (L) where the cross-stream velocity v is recorded: 3 diameters behind the cylinder centre.
    static let probe = SIMD2(0.5, 0.2)
    /// Fixed asymmetric start: a v bump of 0.1 U behind the cylinder, the same every run.
    static let perturbation = 0.1

    static func viscosity(reynolds: Double) -> Double { meanSpeed * diameter / reynolds }
    static func reynolds(viscosity nu: Double) -> Double { meanSpeed * diameter / nu }

    /// `cellsPerDiameter` 10 gives 220 × 41 cells (Δx = Δy = 0.01); 20 gives 440 × 82.
    static func setup(reynolds: Double, cellsPerDiameter: Int, integrator: PhysicalSetup.Integrator = .rk2) -> PhysicalSetup {
        let nx = Int((length / diameter).rounded()) * cellsPerDiameter, ny = Int((height / diameter * Double(cellsPerDiameter)).rounded())
        var s = PhysicalSetup(nx: nx, ny: ny, lx: length, ly: height, x: .inletOutlet, y: .walls,
                              nu: viscosity(reynolds: reynolds), inletMean: meanSpeed,
                              body: .init(center: center, diameter: diameter), initial: .inletProfile(perturbation: perturbation),
                              integrator: integrator, probe: probe)
        s.tolerance = tolerance
        s.maxIterations = 4000
        return s
    }
    /// RMS target for the CG residual, which equals the remaining divergence −D u (T⁻¹). Face velocities are Float32, so
    /// a divergence evaluated from them carries rounding of about ε·U_max/Δx ≈ 1.8 × 10⁻⁵ T⁻¹ per cell on the 220 × 41
    /// grid (twice that on 440 × 82). A target near that floor makes CG spend hundreds of iterations on rounding noise,
    /// so the target is 10⁻⁴ T⁻¹: 10⁻⁵ in the cylinder's reference units (D/U = 0.1 T).
    static let tolerance = 1e-4
    /// Reference time D/U (T), used to state divergence in the cylinder's reference units.
    static var referenceTime: Double { diameter / meanSpeed }
}
