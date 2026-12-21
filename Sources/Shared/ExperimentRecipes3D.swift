import Foundation
import simd
import Accelerate

/// Unit cube with its origin translated to the centre. No forcing after reset.
enum RingRecipe3D {
    static func profile(_ x: Double, _ y: Double, _ z: Double) -> Double {
        let dr = hypot(x,y) - 0.22, dz = z + 0.15
        return exp(-(dr*dr + dz*dz)/(0.055*0.055))
    }

    static func source(_ i: Int, _ j: Int, _ k: Int, n: Int, axis: Int) -> Double {
        guard axis != 2 else { return 0 }
        let h = 1 / Double(n)
        let x = (Double(i) + (axis == 0 ? 0.5 : 0))*h - 0.5
        let y = (Double(j) + (axis == 1 ? 0.5 : 0))*h - 0.5
        let r = hypot(x,y)
        return r == 0 ? 0 : profile(x,y,Double(k)*h-0.5) * (axis == 0 ? -y : x)/r
    }

    // Solve for Ax on n × (n+1) × (n+1) x-edges. The y problem is
    // exactly its negative transpose (same cube, exchanged wall conditions).
    // Az has zero RHS. The unused tangential wall rows stay zero throughout.
    static func potential(n: Int) -> (values: [Double], residual: Double)? {
        let plane = n*(n+1), count = plane*(n+1)
        var rhs = [Double](repeating: 0, count: count)
        for k in 1..<n { for j in 1..<n { for i in 0..<n {
            rhs[k*plane+j*n+i] = source(i,j,k,n:n,axis:0)/Double(n*n)
        } } }
        func apply(_ x: [Double], _ out: inout [Double]) {
            for k in 1..<n { for j in 1..<n {
                let start = k*plane+j*n
                for p in start..<(start+n) {
                    out[p] = 6*x[p] - x[p-n] - x[p+n] - x[p-plane] - x[p+plane]
                }
                // Normal component: even ghost reflection at x = 0 and 1.
                out[start] -= x[start] + x[start+1]
                for p in (start+1)..<(start+n-1) { out[p] -= x[p-1] + x[p+1] }
                out[start+n-1] -= x[start+n-2] + x[start+n-1]
            } }
        }
        var x = [Double](repeating: 0, count: count), product = x
        var r = rhs, direction = rhs
        let initial = vDSP.sumOfSquares(rhs)
        if initial == 0 { return (x,0) }
        var rr = initial
        for _ in 0..<512 {
            apply(direction, &product)
            let denominator = vDSP.dot(direction, product)
            guard denominator > 0, denominator.isFinite else { return nil }
            let alpha = rr/denominator
            cblas_daxpy(Int32(count), alpha, direction, 1, &x, 1)
            cblas_daxpy(Int32(count), -alpha, product, 1, &r, 1)
            let next = vDSP.sumOfSquares(r)
            if next <= initial*1e-16 {
                apply(x, &product)
                let error = sqrt(vDSP.sumOfSquares(vDSP.subtract(rhs,product))/initial)
                return error <= 1e-8 ? (x,error) : nil
            }
            cblas_dscal(Int32(count), next/rr, &direction, 1)
            cblas_daxpy(Int32(count), 1, r, 1, &direction, 1)
            rr = next
        }
        return nil
    }

    struct Seed: Sendable {
        let fields: Fluid3DInitialState
        let relativeResidual, divergence: Double
    }

    static let cached = make(n: 64)

    static func make(n: Int) -> Seed? {
        guard n >= 2, let (a,residual) = potential(n:n) else { return nil }
        let plane = n*(n+1), side = Double(n)
        func ax(_ i: Int, _ j: Int, _ k: Int) -> Double { a[k*plane+j*n+i] }
        func ay(_ i: Int, _ j: Int, _ k: Int) -> Double { -ax(j,i,k) }
        var u = [Double](repeating: 0, count: plane*n), v = u, w = u
        var dye = [Float](repeating: 0, count: n*n*n)
        // Oriented circulation / area: each edge has length h.
        for k in 0..<n { for j in 0..<n { for i in 0..<n {
            if i > 0 { u[k*plane+j*(n+1)+i] = (ay(i,j,k)-ay(i,j,k+1))*side }
            if j > 0 { v[k*plane+j*n+i] = (ax(i,j,k+1)-ax(i,j,k))*side }
            if k > 0 { w[(k*n+j)*n+i] = (ay(i+1,j,k)-ay(i,j,k)-ax(i,j+1,k)+ax(i,j,k))*side }
            dye[(k*n+j)*n+i] = Float(profile((Double(i)+0.5)/side-0.5, (Double(j)+0.5)/side-0.5,
                                              (Double(k)+0.5)/side-0.5))
        } } }
        var peak = 0.0, divergence = 0.0
        for k in 0..<n { for j in 0..<n { for i in 0..<n {
            let p = k*plane+j*(n+1)+i, q = k*plane+j*n+i, s = (k*n+j)*n+i
            let centre = SIMD3(u[p]+u[p+1], v[q]+v[q+n], w[s]+w[s+n*n])*0.5
            peak = max(peak, simd_length(centre))
            let flux = (u[p+1]-u[p]) + (v[q+n]-v[q]) + (w[s+n*n]-w[s])
            divergence = max(divergence, abs(flux)*side)
        } } }
        guard peak > 0, peak.isFinite else { return nil }
        let scale = 0.25*60/side/peak
        guard divergence*scale <= 1e-10 else { return nil }
        func scaled(_ values: [Double]) -> [Float] { values.map { Float($0*scale) } }
        return Seed(fields: .init(u: scaled(u), v: scaled(v), w: scaled(w), dye: dye),
                    relativeResidual: residual, divergence: divergence*scale)
    }
}

/// Deterministic initial data for the first volumetric dye-advection lesson.
/// This recipe is applied only by reset; every later velocity is transported
/// and projected by `FluidSimulation3D` without reseeding or explicit dye loss.
enum ExperimentRecipes3D {
    /// One dye-blob and seed-speed recipe. The vector potential, curl
    /// construction, wall handling and bump form are fixed; only these values
    /// vary, inside the envelope in `docs/3d-numerical-contract.md`.
    struct Parameters: Sendable, Equatable {
        /// Maximum reconstructed cell-centred speed, in domain lengths per time unit.
        var maximumVectorSpeed: Float
        var blobCenter: SIMD3<Float>
        var blobRadius: Float
        var blobPeak: Float
    }

    /// The shipped lesson recipe (UAT G-07-2). The seed speed was lowered from the 07-11
    /// value 0.17 by the 2026-11-21 user decision, because 0.17 activated the 1000x
    /// projection-reduction rule within the 1800-step lesson horizon. 0.155 was selected
    /// by contract amendment items 8-9 so that E7' holds (input `dt*||Du*||inf` <= 9e-4,
    /// with the rule never active over 1800 steps; measured 7.49e-4) while the step-10
    /// early-window gate still passes. The blob is larger and sits slightly off the Z=0.5
    /// equator so the step-0 slice (S1/S2) and its later return are clearly visible.
    /// Do not raise the speed without re-measuring E7' over the lesson length and honouring
    /// the Phase 9 solver-cliff record: 0.1575 already measured 9.11e-4.
    static let lesson = Parameters(
        maximumVectorSpeed: 0.155,
        blobCenter: SIMD3<Float>(0.64, 0.44, 0.62),
        blobRadius: 0.24,
        blobPeak: 1
    )

    static var maximumVectorSpeed: Float { lesson.maximumVectorSpeed }
    static var blobCenter: SIMD3<Float> { lesson.blobCenter }
    static var blobRadius: Float { lesson.blobRadius }
    static var blobPeak: Float { lesson.blobPeak }

    /// Samples the analytic curl of the approved smooth vector potential at
    /// each MAC face, normalizes reconstructed cell-centred speed, and returns
    /// one compact off-centre cell-centred dye blob.
    static func initialState(
        for grid: FluidSimulation3DConfiguration,
        parameters: Parameters = ExperimentRecipes3D.lesson
    ) -> Fluid3DInitialState {
        let maximumVectorSpeed = parameters.maximumVectorSpeed
        let blobCenter = parameters.blobCenter
        let blobRadius = parameters.blobRadius
        let blobPeak = parameters.blobPeak
        let nx = grid.nx
        let ny = grid.ny
        let nz = grid.nz
        var u = Array(repeating: Float.zero, count: (nx + 1) * ny * nz)
        var v = Array(repeating: Float.zero, count: nx * (ny + 1) * nz)
        var w = Array(repeating: Float.zero, count: nx * ny * (nz + 1))
        var dye = Array(repeating: Float.zero, count: nx * ny * nz)

        func squaredSine(_ coordinate: Float) -> Float {
            let value = sin(Float.pi * coordinate)
            return value * value
        }

        func squaredSineDerivative(_ coordinate: Float) -> Float {
            Float.pi * sin(2 * Float.pi * coordinate)
        }

        // curl(A) with A=(0.7*f, f*sin^2(pi*y), 0.6*f*sin^2(pi*z)),
        // f=sin^2(pi*x)sin^2(pi*y)sin^2(pi*z).
        for k in 0..<nz {
            let z = (Float(k) + 0.5) / Float(nz)
            let sz = squaredSine(z)
            let dsz = squaredSineDerivative(z)
            for j in 0..<ny {
                let y = (Float(j) + 0.5) / Float(ny)
                let sy = squaredSine(y)
                let dsy = squaredSineDerivative(y)
                for i in 0...nx {
                    let x = Float(i) / Float(nx)
                    let sx = squaredSine(x)
                    let index = (k * ny + j) * (nx + 1) + i
                    u[index] = sx * (0.6 * dsy * sz * sz - sy * sy * dsz)
                }
            }
        }

        for k in 0..<nz {
            let z = (Float(k) + 0.5) / Float(nz)
            let sz = squaredSine(z)
            let dsz = squaredSineDerivative(z)
            for j in 0...ny {
                let y = Float(j) / Float(ny)
                let sy = squaredSine(y)
                for i in 0..<nx {
                    let x = (Float(i) + 0.5) / Float(nx)
                    let sx = squaredSine(x)
                    let dsx = squaredSineDerivative(x)
                    let index = (k * (ny + 1) + j) * nx + i
                    v[index] = 0.7 * sx * sy * dsz - 0.6 * dsx * sy * sz * sz
                }
            }
        }

        for k in 0...nz {
            let z = Float(k) / Float(nz)
            let sz = squaredSine(z)
            for j in 0..<ny {
                let y = (Float(j) + 0.5) / Float(ny)
                let sy = squaredSine(y)
                let dsy = squaredSineDerivative(y)
                for i in 0..<nx {
                    let x = (Float(i) + 0.5) / Float(nx)
                    let sx = squaredSine(x)
                    let dsx = squaredSineDerivative(x)
                    let index = (k * ny + j) * nx + i
                    w[index] = dsx * sy * sy * sz - 0.7 * sx * dsy * sz
                }
            }
        }

        // Do not rely on sin(pi) rounding to impose closed normal walls.
        for k in 0..<nz {
            for j in 0..<ny {
                u[(k * ny + j) * (nx + 1)] = 0
                u[(k * ny + j) * (nx + 1) + nx] = 0
            }
        }
        for k in 0..<nz {
            for i in 0..<nx {
                v[(k * (ny + 1)) * nx + i] = 0
                v[(k * (ny + 1) + ny) * nx + i] = 0
            }
        }
        for j in 0..<ny {
            for i in 0..<nx {
                w[j * nx + i] = 0
                w[(nz * ny + j) * nx + i] = 0
            }
        }

        // Reconstruct the staggered field at cell centres before applying the
        // one documented global speed scale.
        var maximumSpeed: Float = 0
        for k in 0..<nz {
            for j in 0..<ny {
                for i in 0..<nx {
                    let uIndex = (k * ny + j) * (nx + 1) + i
                    let vIndex = (k * (ny + 1) + j) * nx + i
                    let wIndex = (k * ny + j) * nx + i
                    let center = SIMD3<Float>(
                        0.5 * (u[uIndex] + u[uIndex + 1]),
                        0.5 * (v[vIndex] + v[vIndex + nx]),
                        0.5 * (w[wIndex] + w[wIndex + nx * ny])
                    )
                    maximumSpeed = max(maximumSpeed, simd_length(center))
                }
            }
        }
        let speedScale = maximumSpeed > 0 ? maximumVectorSpeed / maximumSpeed : 0
        for index in u.indices { u[index] *= speedScale }
        for index in v.indices { v[index] *= speedScale }
        for index in w.indices { w[index] *= speedScale }

        for k in 0..<nz {
            let z = (Float(k) + 0.5) / Float(nz)
            for j in 0..<ny {
                let y = (Float(j) + 0.5) / Float(ny)
                for i in 0..<nx {
                    let x = (Float(i) + 0.5) / Float(nx)
                    let dx = (x - blobCenter.x) / blobRadius
                    let dy = (y - blobCenter.y) / blobRadius
                    let dz = (z - blobCenter.z) / blobRadius
                    let radiusSquared = dx * dx + dy * dy + dz * dz
                    if radiusSquared < 1 {
                        dye[(k * ny + j) * nx + i] = blobPeak * exp(1 - 1 / (1 - radiusSquared))
                    }
                }
            }
        }

        return Fluid3DInitialState(u: u, v: v, w: w, dye: dye)
    }
}
