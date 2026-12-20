import Foundation
import Accelerate

// Fluid Lab F1: an independent Double-precision reference for the physical 2D solver contract
// (docs/physical-2d-contract.md). Periodic [0, Lx) × [0, Ly) on a staggered (MAC) grid:
//   u[i, j] at (iΔx, (j + ½)Δy), v[i, j] at ((i + ½)Δx, jΔy), p[i, j] at cell centres.
// Conservative centred fluxes, centred diffusion, projected explicit Runge–Kutta, and an exact
// pressure solve of the compact 5-point Laplacian D·G by a separable discrete Fourier transform.
// No production code is used here: GPU results are checked against this and against analytic solutions.

struct PeriodicReference2D {
    var fft: PeriodicFFT?
    enum Integrator: String { case rk2, rk3 }
    let nx: Int, ny: Int
    let dx: Double, dy: Double
    let nu: Double
    var integrator: Integrator = .rk2
    var u: [Double], v: [Double]
    var time = 0.0
    var steps = 0
    /// Largest Δt·max(|u|/Δx + |v|/Δy) and νΔt(1/Δx² + 1/Δy²) used so far.
    var maxAdvectiveNumber = 0.0, maxDiffusionNumber = 0.0

    init(n: Int, length: Double = 2 * .pi, nu: Double, integrator: Integrator = .rk2) {
        nx = n; ny = n; dx = length / Double(n); dy = length / Double(n); self.nu = nu; self.integrator = integrator
        u = [Double](repeating: 0, count: n * n); v = u
        (cosX, sinX) = PeriodicReference2D.dftTables(n)
        (cosY, sinY) = (cosX, sinX)
    }

    @inline(__always) func w(_ i: Int, _ n: Int) -> Int { (i % n + n) % n }
    @inline(__always) func at(_ i: Int, _ j: Int) -> Int { w(j, ny) * nx + w(i, nx) }

    /// Taylor–Green: u = sin x cos y, v = −cos x sin y, times exp(−2νt), sampled at the faces.
    static func taylorGreen(x: Double, y: Double, t: Double, nu: Double) -> (Double, Double) {
        let a = exp(-2 * nu * t)
        return (a * sin(x) * cos(y), -a * cos(x) * sin(y))
    }
    mutating func setTaylorGreen() {
        for j in 0..<ny { for i in 0..<nx {
            u[j * nx + i] = Self.taylorGreen(x: Double(i) * dx, y: (Double(j) + 0.5) * dy, t: 0, nu: nu).0
            v[j * nx + i] = Self.taylorGreen(x: (Double(i) + 0.5) * dx, y: Double(j) * dy, t: 0, nu: nu).1
        } }
    }

    // MARK: operators

    /// Tendency without pressure: −∇·(u⊗u) + ν∇²u.
    func tendency(_ u: [Double], _ v: [Double]) -> ([Double], [Double]) {
        var fu = u, fv = v
        for j in 0..<ny { for i in 0..<nx {
            let c = j * nx + i
            // u-face (i, j)
            let ue = 0.5 * (u[c] + u[at(i + 1, j)]), uw = 0.5 * (u[at(i - 1, j)] + u[c])
            let un = 0.5 * (u[c] + u[at(i, j + 1)]), us = 0.5 * (u[at(i, j - 1)] + u[c])
            let vn = 0.5 * (v[at(i - 1, j + 1)] + v[at(i, j + 1)]), vs = 0.5 * (v[at(i - 1, j)] + v[c])
            let advU = (ue * ue - uw * uw) / dx + (vn * un - vs * us) / dy
            let lapU = (u[at(i + 1, j)] - 2 * u[c] + u[at(i - 1, j)]) / (dx * dx) + (u[at(i, j + 1)] - 2 * u[c] + u[at(i, j - 1)]) / (dy * dy)
            fu[c] = -advU + nu * lapU
            // v-face (i, j)
            let vN = 0.5 * (v[c] + v[at(i, j + 1)]), vS = 0.5 * (v[at(i, j - 1)] + v[c])
            let vE = 0.5 * (v[c] + v[at(i + 1, j)]), vW = 0.5 * (v[at(i - 1, j)] + v[c])
            let uE = 0.5 * (u[at(i + 1, j - 1)] + u[at(i + 1, j)]), uW = 0.5 * (u[at(i, j - 1)] + u[c])
            let advV = (uE * vE - uW * vW) / dx + (vN * vN - vS * vS) / dy
            let lapV = (v[at(i + 1, j)] - 2 * v[c] + v[at(i - 1, j)]) / (dx * dx) + (v[at(i, j + 1)] - 2 * v[c] + v[at(i, j - 1)]) / (dy * dy)
            fv[c] = -advV + nu * lapV
        } }
        return (fu, fv)
    }
    func divergence(_ u: [Double], _ v: [Double]) -> [Double] {
        var d = u
        for j in 0..<ny { for i in 0..<nx {
            d[j * nx + i] = (u[at(i + 1, j)] - u[at(i, j)]) / dx + (v[at(i, j + 1)] - v[at(i, j)]) / dy
        } }
        return d
    }
    /// Makes (u, v) discretely divergence-free: solves D G φ = D u exactly (zero-mean gauge), u −= G φ.
    func project(_ u: [Double], _ v: [Double]) -> ([Double], [Double]) {
        let phi = solvePoisson(divergence(u, v))
        var pu = u, pv = v
        for j in 0..<ny { for i in 0..<nx {
            let c = j * nx + i
            pu[c] -= (phi[c] - phi[at(i - 1, j)]) / dx
            pv[c] -= (phi[c] - phi[at(i, j - 1)]) / dy
        } }
        return (pu, pv)
    }

    // MARK: exact periodic Poisson solve (separable DFT)

    private let cosX: [Double], sinX: [Double], cosY: [Double], sinY: [Double]
    static func dftTables(_ n: Int) -> ([Double], [Double]) {
        var c = [Double](repeating: 0, count: n * n), s = c
        for k in 0..<n { for m in 0..<n { let a = 2 * .pi * Double(k * m % n) / Double(n); c[k * n + m] = cos(a); s[k * n + m] = sin(a) } }
        return (c, s)
    }
    /// Solves (D G) φ = b, the compact Laplacian with periodic wrap, for zero-mean b; φ has zero mean.
    func solvePoisson(_ b: [Double]) -> [Double] {
        if let fft { return fft.solve(b) }
        // Forward DFT along x then y, divide by the operator symbol, inverse.
        var re = b, im = [Double](repeating: 0, count: b.count)
        transform(&re, &im, inverse: false)
        for ky in 0..<ny { for kx in 0..<nx {
            let c = ky * nx + kx
            if kx == 0 && ky == 0 { re[c] = 0; im[c] = 0; continue }
            let sx = sin(.pi * Double(kx) / Double(nx)), sy = sin(.pi * Double(ky) / Double(ny))
            let symbol = -4 * (sx * sx / (dx * dx) + sy * sy / (dy * dy))
            re[c] /= symbol; im[c] /= symbol
        } }
        transform(&re, &im, inverse: true)
        return re.map { $0 / Double(nx * ny) }
    }
    private func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let sign = inverse ? 1.0 : -1.0
        var rowRe = [Double](repeating: 0, count: nx), rowIm = rowRe
        for j in 0..<ny {
            for k in 0..<nx {
                var a = 0.0, b = 0.0
                for m in 0..<nx {
                    let c = cosX[k * nx + m], s = sign * sinX[k * nx + m], x = re[j * nx + m], y = im[j * nx + m]
                    a += x * c - y * s; b += x * s + y * c
                }
                rowRe[k] = a; rowIm[k] = b
            }
            for k in 0..<nx { re[j * nx + k] = rowRe[k]; im[j * nx + k] = rowIm[k] }
        }
        var colRe = [Double](repeating: 0, count: ny), colIm = colRe
        for i in 0..<nx {
            for k in 0..<ny {
                var a = 0.0, b = 0.0
                for m in 0..<ny {
                    let c = cosY[k * ny + m], s = sign * sinY[k * ny + m], x = re[m * nx + i], y = im[m * nx + i]
                    a += x * c - y * s; b += x * s + y * c
                }
                colRe[k] = a; colIm[k] = b
            }
            for k in 0..<ny { re[k * nx + i] = colRe[k]; im[k * nx + i] = colIm[k] }
        }
    }

    // MARK: time stepping

    func maxSpeedRate(_ u: [Double], _ v: [Double]) -> Double {
        // max over cells of |u|/Δx + |v|/Δy with face values averaged to the cell centre.
        var m = 0.0
        for j in 0..<ny { for i in 0..<nx {
            let uc = 0.5 * (u[at(i, j)] + u[at(i + 1, j)]), vc = 0.5 * (v[at(i, j)] + v[at(i, j + 1)])
            m = max(m, abs(uc) / dx + abs(vc) / dy)
        } }
        // Faces can exceed their cell average; include the face maxima for a conservative bound.
        let fu = u.map(abs).max() ?? 0, fv = v.map(abs).max() ?? 0
        return max(m, fu / dx + fv / dy)
    }
    /// Δt from the contract limits: advective number ≤ `courant`, diffusion number ≤ `diffusion`.
    func stableStep(courant: Double = 0.4, diffusion: Double = 0.4) -> Double {
        let rate = maxSpeedRate(u, v)
        let advective = rate > 0 ? courant / rate : .infinity
        let viscous = nu > 0 ? diffusion / (nu * (1 / (dx * dx) + 1 / (dy * dy))) : .infinity
        return min(advective, viscous)
    }
    mutating func step(dt: Double) {
        maxAdvectiveNumber = max(maxAdvectiveNumber, dt * maxSpeedRate(u, v))
        maxDiffusionNumber = max(maxDiffusionNumber, nu * dt * (1 / (dx * dx) + 1 / (dy * dy)))
        func euler(_ a: [Double], _ b: [Double]) -> ([Double], [Double]) {
            let (fa, fb) = tendency(a, b)
            return (zip(a, fa).map { $0 + dt * $1 }, zip(b, fb).map { $0 + dt * $1 })
        }
        func blend(_ x: [Double], _ y: [Double], _ wx: Double) -> [Double] { zip(x, y).map { wx * $0 + (1 - wx) * $1 } }
        switch integrator {
        case .rk2:
            let e0 = euler(u, v); let (u1, v1) = project(e0.0, e0.1)
            let (u2, v2) = euler(u1, v1)
            (u, v) = project(blend(u, u2, 0.5), blend(v, v2, 0.5))
        case .rk3:
            let e0 = euler(u, v); let (u1, v1) = project(e0.0, e0.1)
            let e1 = euler(u1, v1); let (u2, v2) = project(blend(u, e1.0, 0.75), blend(v, e1.1, 0.75))
            let e2 = euler(u2, v2); (u, v) = project(blend(u, e2.0, 1.0 / 3), blend(v, e2.1, 1.0 / 3))
        }
        time += dt; steps += 1
    }
    /// Advances to exactly `t`, shortening the last step.
    mutating func run(to t: Double, courant: Double = 0.4, diffusion: Double = 0.4) {
        while time < t - 1e-14 {
            step(dt: min(stableStep(courant: courant, diffusion: diffusion), t - time))
        }
    }

    // MARK: diagnostics

    /// ½ Σ (u² + v²) ΔxΔy over all faces.
    var energy: Double { 0.5 * (u.reduce(0) { $0 + $1 * $1 } + v.reduce(0) { $0 + $1 * $1 }) * dx * dy }
    var meanVelocity: (Double, Double) { (u.reduce(0, +) / Double(u.count), v.reduce(0, +) / Double(v.count)) }
    var divergenceRMS: Double { let d = divergence(u, v); return (d.reduce(0) { $0 + $1 * $1 } / Double(d.count)).squareRoot() }
    /// ‖u − u_exact‖₂ / ‖u_exact‖₂ over every face, analytic Taylor–Green at the current time.
    var taylorGreenRelativeError: Double {
        var e = 0.0, r = 0.0
        for j in 0..<ny { for i in 0..<nx {
            let a = Self.taylorGreen(x: Double(i) * dx, y: (Double(j) + 0.5) * dy, t: time, nu: nu).0
            let b = Self.taylorGreen(x: (Double(i) + 0.5) * dx, y: Double(j) * dy, t: time, nu: nu).1
            e += pow(u[j * nx + i] - a, 2) + pow(v[j * nx + i] - b, 2); r += a * a + b * b
        } }
        return (e / r).squareRoot()
    }
}

/// Double complex transform, full spectrum. vDSP's inverse is unnormalised.
final class PeriodicFFT {
    private let setup: FFTSetupD
    private let logN: vDSP_Length
    private let inverse: [Double]
    init(n: Int, dx: Double, dy: Double) {
        precondition(n.nonzeroBitCount == 1)
        logN = vDSP_Length(n.trailingZeroBitCount)
        setup = vDSP_create_fftsetupD(logN,FFTRadix(kFFTRadix2))!
        let s = (0..<n).map { sin(Double.pi*Double($0)/Double(n)) }
        var table = [Double](repeating:0,count:n*n)
        for k in 1..<n*n {
            let x = s[k%n]/dx, y = s[k/n]/dy
            table[k] = -0.25/(Double(n*n)*(x*x+y*y))
        }
        inverse = table
    }
    deinit { vDSP_destroy_fftsetupD(setup) }
    func solve(_ b: [Double]) -> [Double] {
        var re = b, im = [Double](repeating:0,count:b.count)
        re.withUnsafeMutableBufferPointer { a in
            im.withUnsafeMutableBufferPointer { b in
                var z = DSPDoubleSplitComplex(realp:a.baseAddress!,imagp:b.baseAddress!)
                vDSP_fft2d_zipD(setup,&z,1,0,logN,logN,FFTDirection(FFT_FORWARD))
                for k in inverse.indices { a[k] *= inverse[k]; b[k] *= inverse[k] }
                vDSP_fft2d_zipD(setup,&z,1,0,logN,logN,FFTDirection(FFT_INVERSE))
            }
        }
        return re
    }
}
