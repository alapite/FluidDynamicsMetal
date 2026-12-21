import Foundation
import Metal
import simd

/// Fluid Lab F1–F5: physical 2D solver checks (docs/physical-2d-contract.md).
/// Usage: lab-physical <metallib> <mode>
@main @MainActor struct PhysicalHarness {
    static func main() throws {
        try runLabHarness(["reference": { try ($0 as! PhysicalCheck).reference() },
                           "periodic": { try ($0 as! PhysicalCheck).periodic() },
                           "walls": { try ($0 as! PhysicalCheck).walls() },
                           "cylinder20": { try ($0 as! PhysicalCheck).cylinder(reynolds: 20) },
                           "cylinder100": { try ($0 as! PhysicalCheck).cylinder(reynolds: 100) },
                           "presets": { try ($0 as! PhysicalCheck).presets() }],
                          make: { PhysicalCheck(device: $0, library: $1) })
    }
}

@MainActor final class PhysicalCheck: LabCheck {
    static func sci(_ x: Double) -> String { String(format: "%.3e", x) }

    // MARK: F1 — independent Double reference, periodic Taylor–Green

    func reference() throws {
        print("| ν | integrator | grid | steps | max advective number | max diffusion number | mean (u, v) | RMS ∇·u | E(1)/E(0) | exp(−4ν) | ratio error | relative L2 error | order |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for nu in [0.01, 0.1] {
            for integrator in [PeriodicReference2D.Integrator.rk2, .rk3] {
                var previous: Double?
                var errors: [Double] = []
                for n in [32, 64, 128] {
                    var r = PeriodicReference2D(n: n, nu: nu, integrator: integrator)
                    r.setTaylorGreen()
                    let e0 = r.energy
                    require(r.divergenceRMS < 1e-13, "Initial Taylor–Green is discretely divergence-free (\(r.divergenceRMS))")
                    r.run(to: 1)
                    require(abs(r.time - 1) < 1e-12, "Exact final time (\(r.time))")
                    let ratio = r.energy / e0, exact = exp(-4 * nu)
                    let mean = r.meanVelocity, error = r.taylorGreenRelativeError
                    let order = previous.map { log2($0 / error) }
                    print("| \(nu) | \(integrator.rawValue) | \(n)² | \(r.steps) | \(String(format: "%.3f", r.maxAdvectiveNumber)) | \(String(format: "%.3f", r.maxDiffusionNumber)) | \(Self.sci(mean.0)), \(Self.sci(mean.1)) | \(Self.sci(r.divergenceRMS)) | \(String(format: "%.6f", ratio)) | \(String(format: "%.6f", exact)) | \(Self.sci(abs(ratio - exact) / exact)) | \(Self.sci(error)) | \(order.map { String(format: "%.2f", $0) } ?? "—") |")
                    require(abs(mean.0) < 1e-12 && abs(mean.1) < 1e-12, "Zero mean velocity")
                    require(r.divergenceRMS < 1e-10, "Projected field is divergence-free (\(r.divergenceRMS))")
                    require(r.maxAdvectiveNumber <= 0.4 + 1e-12 && r.maxDiffusionNumber <= 0.4 + 1e-12, "Contract limits respected")
                    require(abs(ratio - exact) / exact < 5e-3, "Energy ratio within 0.5% of exp(−4νt) (\(ratio) vs \(exact))")
                    errors.append(error); previous = error
                }
                require(errors[1] < errors[0] && errors[2] < errors[1], "Error decreases under refinement (\(errors))")
                note("reference ν = \(nu), \(integrator.rawValue): relative L2 errors \(errors.map(Self.sci)) at t = 1 on 32²/64²/128²")
            }
        }
        // Stability limit of the explicit diffusion term: Heun (RK2) needs νΔt(1/Δx² + 1/Δy²) ≤ 0.5 for the
        // grid-scale mode (eigenvalue −4ν(1/Δx² + 1/Δy²)); RK3 ≤ 0.628. Seed a projected grid-scale mode of
        // amplitude 1e−6 on Taylor–Green and measure its growth over 100 fixed steps.
        print("\n| integrator | diffusion number | grid-scale amplitude after 100 steps (seed 1e−6) | verdict |")
        print("|---|---|---|---|")
        for integrator in [PeriodicReference2D.Integrator.rk2, .rk3] {
            for number in [0.4, 0.48, 0.55, 0.65] {
                var r = PeriodicReference2D(n: 32, nu: 0.1, integrator: integrator)
                r.setTaylorGreen()
                let base = r
                var seeded = r
                for j in 0..<r.ny { for i in 0..<r.nx { seeded.u[j * r.nx + i] += 1e-6 * (((i + j) & 1) == 0 ? 1 : -1) } }
                (seeded.u, seeded.v) = seeded.project(seeded.u, seeded.v)
                var a = base, b = seeded
                let dt = number / (0.1 * (1 / (r.dx * r.dx) + 1 / (r.dy * r.dy)))
                for _ in 0..<100 { a.step(dt: dt); b.step(dt: dt) }
                let amplitude = zip(a.u, b.u).map { abs($0 - $1) }.reduce(0.0) { $1.isNaN || $0.isNaN ? .nan : max($0, $1) }
                let grows = !amplitude.isFinite || amplitude > 1e-6
                print("| \(integrator.rawValue) | \(number) | \(Self.sci(amplitude)) | \(grows ? "**grows**" : "decays") |")
                let limit = integrator == .rk2 ? 0.5 : 0.628
                require(grows == (number > limit), "Diffusion stability matches the analytic limit \(limit) at \(number)")
            }
        }
        note("reference: grid-scale diffusion mode grows exactly beyond the analytic limits (RK2 0.5, RK3 0.628); the contract uses 0.4")
    }

    // MARK: shared GPU driver

    /// Optional exact V7 comparison against the same driver in a V0 export.
    func fixture(_ solver: PhysicalFluid2D, name: String) throws {
        guard let root = ProcessInfo.processInfo.environment["PHYSICAL_FIXTURES"] else { return }
        let path = URL(fileURLWithPath:root).appendingPathComponent(name)
        var bytes = Data()
        for b in [solver.u,solver.v,solver.cg,solver.history] {
            bytes.append(b.contents().assumingMemoryBound(to:UInt8.self),count:b.length)
        }
        try bytes.write(to:path)
    }

    /// Runs `solver` to `endTime` in command buffers of `chunk` steps; returns wall-clock seconds.
    @discardableResult
    func run(_ solver: PhysicalFluid2D, to endTime: Double, chunk: Int = 25, until stop: ((PhysicalRecord) -> Bool)? = nil,
             each: ((PhysicalFluid2D) -> Void)? = nil) -> Double {
        let start = Date()
        while true {
            let c = metal.newCommandBuffer(); solver.encodeStep(command: c, count: chunk); finish(c)
            let s = solver.state
            require(s.halted == 0, "Solver halted: \(solver.haltDescription ?? "?") at t = \(s.time)")
            each?(solver)
            if Double(s.time) >= endTime * (1 - 1e-6) || stop?(solver.latest) == true { break }
        }
        return Date().timeIntervalSince(start)
    }
    func make(_ setup: PhysicalSetup, endTime: Double, capacity: Int = 4096) -> PhysicalFluid2D {
        let solver = PhysicalFluid2D(metal: metal, setup: setup, historyCapacity: capacity)!
        let c = metal.newCommandBuffer(); solver.encodeReset(command: c, endTime: endTime); finish(c)
        return solver
    }

    // MARK: F2 — periodic Taylor–Green on the GPU

    func periodic() throws {
        print("| ν | grid | steps | wall s | GPU t | max advective | max diffusion | CG iterations/solve | unconverged | RMS ∇·u | E/E₀ | exp(−4νt) | rel. L2 vs analytic | order | rel. L2 vs Double reference |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for nu in [0.01, 0.1] {
            var errors: [Double] = []
            for n in [32, 64, 128] {
                let setup = PhysicalSetup(nx: n, ny: n, lx: 2 * .pi, ly: 2 * .pi, x: .periodic, y: .periodic, nu: nu, initial: .taylorGreen)
                let solver = make(setup, endTime: 1)
                let e0 = Double(solver.record(step: 0).energy)
                var maxAdvective = 0.0, maxDiffusion = 0.0, maxDivergence = 0.0
                let seconds = run(solver, to: 1, each: { s in
                    let last = Int(s.state.step)
                    for k in max(1, last - 24)...last { let r = s.record(step: k)
                        maxAdvective = max(maxAdvective, Double(r.advectiveNumber)); maxDiffusion = max(maxDiffusion, Double(r.diffusionNumber))
                        maxDivergence = max(maxDivergence, Double(r.divergenceRMS)) }
                })
                let state = solver.state, last = solver.latest, cg = solver.solver
                try fixture(solver,name:"periodic-\(n)-\(nu)")
                let t = Double(state.time)
                require(abs(t - 1) < 1e-5, "Exact final time (\(t))")
                let (u, v) = solver.faceValues()
                require((u + v).allSatisfy(\.isFinite), "Finite fields")
                var err = 0.0, ref = 0.0
                for j in 0..<n { for i in 0..<n {
                    let a = PeriodicReference2D.taylorGreen(x: Double(i) * setup.dx, y: (Double(j) + 0.5) * setup.dy, t: t, nu: nu)
                    let b = PeriodicReference2D.taylorGreen(x: (Double(i) + 0.5) * setup.dx, y: Double(j) * setup.dy, t: t, nu: nu)
                    err += pow(Double(u[j * (n + 1) + i]) - a.0, 2) + pow(Double(v[j * n + i]) - b.1, 2); ref += a.0 * a.0 + b.1 * b.1
                } }
                let error = (err / ref).squareRoot()
                var cpu = PeriodicReference2D(n: n, nu: nu); cpu.setTaylorGreen(); cpu.run(to: 1)
                var dErr = 0.0, dRef = 0.0
                for j in 0..<n { for i in 0..<n {
                    dErr += pow(Double(u[j * (n + 1) + i]) - cpu.u[j * n + i], 2) + pow(Double(v[j * n + i]) - cpu.v[j * n + i], 2)
                    dRef += cpu.u[j * n + i] * cpu.u[j * n + i] + cpu.v[j * n + i] * cpu.v[j * n + i]
                } }
                let order = errors.last.map { log2($0 / error) }
                errors.append(error)
                let perSolve = Double(cg.totalIterations) / Double(max(1, cg.solves))
                print("| \(nu) | \(n)² | \(state.step) | \(String(format: "%.2f", seconds)) | \(String(format: "%.6f", t)) | \(String(format: "%.3f", maxAdvective)) | \(String(format: "%.3f", maxDiffusion)) | \(String(format: "%.1f", perSolve)) | \(cg.unconverged) | \(Self.sci(Double(last.divergenceRMS))) | \(String(format: "%.6f", Double(last.energy) / e0)) | \(String(format: "%.6f", exp(-4 * nu * t))) | \(Self.sci(error)) | \(order.map { String(format: "%.2f", $0) } ?? "—") | \(Self.sci((dErr / dRef).squareRoot())) |")
                require(maxAdvective <= 0.4 + 1e-4 && maxDiffusion <= 0.4 + 1e-4, "Contract limits respected (\(maxAdvective), \(maxDiffusion))")
                require(maxDivergence < 1e-4, "Post-projection RMS divergence < 1e-4 (\(maxDivergence))")
                require(cg.unconverged == 0, "Every pressure solve converged (\(cg.unconverged) did not)")
            }
            require(errors[1] < errors[0] && errors[2] < errors[1], "Error falls under refinement (\(errors))")
            require(errors[2] < 0.02, "Finest relative error < 2% (\(errors[2]))")
            note("periodic ν = \(nu): GPU relative L2 errors \(errors.map(Self.sci)) on 32²/64²/128²")
        }
    }

    // MARK: F3 — wall-bounded channel (Poiseuille)

    func walls() throws {
        print("| start | cells across | steps | wall s | GPU t | CG iterations/solve | rel. L2 vs steady profile | rel. L2 vs exact transient | order | max |v| (wall faces) | max |v| (all) | flux Σu Δy (mean over sections) | analytic gH³/(12ν) | section flux spread | RMS ∇·u |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for fromRest in [true, false] {
            var errors: [Double] = []
            for n in [16, 32, 64] {
                let setup = PhysicalPresets.channel(cellsAcross: n, fromRest: fromRest)
                let solver = make(setup, endTime: 8)
                let seconds = run(solver, to: 8, chunk: 200)
                let state = solver.state, cg = solver.solver, t = Double(state.time)
                try fixture(solver,name:"walls-\(solver.setup.ny)-\(solver.setup.initial)")
                require(abs(t - 8) < 1e-4, "Exact final time (\(t))")
                let (u, v) = solver.faceValues()
                require((u + v).allSatisfy(\.isFinite), "Finite fields")
                let nx = setup.nx, dy = setup.dy
                var eS = 0.0, rS = 0.0, eT = 0.0, rT = 0.0
                var fluxes: [Double] = []
                for i in 0..<nx {
                    var flux = 0.0
                    for j in 0..<n {
                        let y = (Double(j) + 0.5) * dy, value = Double(u[j * (nx + 1) + i])
                        let steady = PhysicalPresets.poiseuille(y: y)
                        let exact = fromRest ? PhysicalPresets.channelFromRest(y: y, t: t) : steady
                        eS += pow(value - steady, 2); rS += steady * steady
                        eT += pow(value - exact, 2); rT += exact * exact
                        flux += value * dy
                    }
                    fluxes.append(flux)
                }
                var wallV = 0.0
                for i in 0..<nx { wallV = max(wallV, abs(Double(v[i])), abs(Double(v[n * nx + i]))) }
                let allV = v.map { abs(Double($0)) }.max() ?? 0
                let steadyError = (eS / rS).squareRoot(), transientError = (eT / rT).squareRoot()
                let order = errors.last.map { log2($0 / steadyError) }
                errors.append(steadyError)
                let meanFlux = fluxes.reduce(0, +) / Double(fluxes.count)
                let spread = (fluxes.max()! - fluxes.min()!) / meanFlux
                let analyticFlux = PhysicalPresets.channelDrive / (12 * PhysicalPresets.channelViscosity)
                print("| \(fromRest ? "rest" : "analytic profile") | \(n) | \(state.step) | \(String(format: "%.2f", seconds)) | \(String(format: "%.4f", t)) | \(String(format: "%.1f", Double(cg.totalIterations) / Double(max(1, cg.solves)))) | \(Self.sci(steadyError)) | \(Self.sci(transientError)) | \(order.map { String(format: "%.2f", $0) } ?? "—") | \(Self.sci(wallV)) | \(Self.sci(allV)) | \(String(format: "%.6f", meanFlux)) | \(String(format: "%.6f", analyticFlux)) | \(Self.sci(spread)) | \(Self.sci(Double(solver.latest.divergenceRMS))) |")
                require(wallV < 1e-5 * 1.0, "Normal wall flux below 1e-5 of the peak speed 1.0 (\(wallV))")
                require(cg.unconverged == 0, "Every pressure solve converged")
                if n == 64 { require(steadyError < 0.02, "64 cells: relative profile error < 2% at t = 8 (\(steadyError))") }
            }
            require(errors[1] < errors[0] && errors[2] < errors[1], "Profile error falls under refinement (\(errors))")
            note("walls, start from \(fromRest ? "rest" : "the analytic profile"): relative profile L2 errors \(errors.map(Self.sci)) at t = 8 on 16/32/64 cells across")
        }
    }

    // MARK: F4 — cylinder in a channel

    struct CylinderRun {
        var cellsPerDiameter: Int, steps: Int, seconds: Double, endTime: Double
        var iterationsPerSolve: Double, peak: Int, unconverged: Int
        var maxDivergenceRMS: Double, maxFluxMismatch: Double, maxSolidFace: Double
        var lateSpread: Double, lateMean: Double, cycles: Int, frequency: Double?, amplitude: Double
        var recirculation: Double?, maxSpeed: Double
    }

    /// Runs one cylinder case and measures it. The wake probe records v at (0.5, 0.2) every step.
    func cylinderRun(reynolds: Double, cellsPerDiameter: Int, endTime: Double, window: Double, integrator: PhysicalSetup.Integrator = .rk2) -> CylinderRun {
        let setup = CylinderExperiment.setup(reynolds: reynolds, cellsPerDiameter: cellsPerDiameter, integrator: integrator)
        let solver = make(setup, endTime: endTime, capacity: 65536)
        var maxDivergence = 0.0, maxMismatch = 0.0, maxSpeed = 0.0
        var series: [(t: Double, v: Double)] = []
        let seconds = run(solver, to: endTime, chunk: 50, each: { s in
            let last = Int(s.state.step)
            for k in (series.count + 1)...max(series.count + 1, last) where k <= last {
                let r = s.record(step: k)
                series.append((Double(r.time), Double(r.probeV)))
                maxDivergence = max(maxDivergence, Double(r.divergenceRMS))
                maxMismatch = max(maxMismatch, abs(Double(r.outletFlux - r.inletFlux)) / Double(r.inletFlux))
                maxSpeed = max(maxSpeed, Double(r.maxSpeed))
            }
        })
        let state = solver.state, cg = solver.solver
        require(state.halted == 0 && abs(Double(state.time) - endTime) < 1e-3, "Reached t = \(endTime) (t = \(state.time))")
        // No penetration: every face touching a solid cell carries exactly zero velocity.
        let (u, v) = solver.faceValues()
        let mask = solver.solid.contents().assumingMemoryBound(to: UInt8.self)
        let nx = setup.nx, ny = setup.ny
        var solidFace = 0.0
        for j in 0..<ny { for i in 0..<nx where mask[j * nx + i] != 0 {
            solidFace = max(solidFace, abs(Double(u[j * (nx + 1) + i])), abs(Double(u[j * (nx + 1) + i + 1])),
                            abs(Double(v[j * nx + i])), abs(Double(v[(j + 1) * nx + i])))
        } }
        // Recirculation length behind the body along the row through the centre: first x where u turns positive.
        let row = Int(CylinderExperiment.center.y / setup.dy), rear = CylinderExperiment.center.x + CylinderExperiment.diameter / 2
        var recirculation: Double?
        var sawNegative = false
        for i in 0...nx {
            let x = Double(i) * setup.dx
            guard x > rear, mask[row * nx + min(i, nx - 1)] == 0 else { continue }
            let value = Double(u[row * (nx + 1) + i])
            if value < 0 { sawNegative = true } else if sawNegative { recirculation = (x - rear) / CylinderExperiment.diameter; break } else { break }
        }
        // Late-time wake signal: the last `window` time units.
        let late = series.filter { $0.t >= endTime - window }
        let mean = late.map(\.v).reduce(0, +) / Double(max(1, late.count))
        let spread = (late.map(\.v).max() ?? 0) - (late.map(\.v).min() ?? 0)
        var ups: [Double] = []
        for k in 1..<late.count {
            let a = late[k - 1].v - mean, b = late[k].v - mean
            if a < 0 && b >= 0 { ups.append(late[k - 1].t + (late[k].t - late[k - 1].t) * (-a) / (b - a)) }
        }
        // Count cycles only for a real oscillation (amplitude above 0.05 U); a steady wake's rounding wiggles are not cycles.
        if spread / 2 <= 0.05 { ups = [] }
        let frequency = ups.count >= 2 ? Double(ups.count - 1) / (ups.last! - ups.first!) : nil
        return CylinderRun(cellsPerDiameter: cellsPerDiameter, steps: Int(state.step), seconds: seconds, endTime: endTime,
                           iterationsPerSolve: Double(cg.totalIterations) / Double(max(1, cg.solves)), peak: Int(cg.peak),
                           unconverged: Int(cg.unconverged), maxDivergenceRMS: maxDivergence, maxFluxMismatch: maxMismatch,
                           maxSolidFace: solidFace, lateSpread: spread, lateMean: mean, cycles: max(0, ups.count - 1),
                           frequency: frequency, amplitude: spread / 2, recirculation: recirculation, maxSpeed: maxSpeed)
    }

    func cylinder(reynolds: Double) throws {
        let steady = reynolds < 40
        let endTime = steady ? 6.0 : 12.0, window = steady ? 1.0 : 4.0
        print("Re = \(Int(reynolds)), ν = \(CylinderExperiment.viscosity(reynolds: reynolds)), t_end = \(endTime), wake window = last \(window) time units")
        print("| cells/D | grid | steps | wall s | CG it/solve | CG peak | unconverged | max RMS ∇·u (T⁻¹) | max flux mismatch | max |u| on solid faces | probe v mean | probe v spread | cycles | f | St = fD/U | recirculation L/D | max speed |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        var runs: [CylinderRun] = []
        for cpd in [10, 20] {
            let r = cylinderRun(reynolds: reynolds, cellsPerDiameter: cpd, endTime: endTime, window: window)
            let g = CylinderExperiment.setup(reynolds: reynolds, cellsPerDiameter: cpd)
            print("| \(cpd) | \(g.nx)×\(g.ny) | \(r.steps) | \(String(format: "%.1f", r.seconds)) | \(String(format: "%.1f", r.iterationsPerSolve)) | \(r.peak) | \(r.unconverged) | \(Self.sci(r.maxDivergenceRMS)) | \(Self.sci(r.maxFluxMismatch)) | \(Self.sci(r.maxSolidFace)) | \(String(format: "%.5f", r.lateMean)) | \(Self.sci(r.lateSpread)) | \(r.cycles) | \(r.frequency.map { String(format: "%.4f", $0) } ?? "—") | \(r.frequency.map { String(format: "%.4f", $0 * CylinderExperiment.diameter / CylinderExperiment.meanSpeed) } ?? "—") | \(r.recirculation.map { String(format: "%.2f", $0) } ?? "—") | \(String(format: "%.3f", r.maxSpeed)) |")
            require(r.unconverged == 0, "Every pressure solve converged (\(r.unconverged) did not)")
            require(r.maxSolidFace == 0, "No penetration: faces touching the body carry zero velocity (\(r.maxSolidFace))")
            require(r.maxFluxMismatch < 0.01, "Outlet flux matches inlet flux within 1% (\(r.maxFluxMismatch))")
            // Reference units for the cylinder are D and U: divergence × D/U is dimensionless.
            require(r.maxDivergenceRMS * CylinderExperiment.referenceTime < 1e-4, "RMS divergence < 1e-4 U/D (\(r.maxDivergenceRMS) T⁻¹)")
            require(r.maxSpeed.isFinite && r.maxSpeed < 5, "Bounded speed (\(r.maxSpeed))")
            runs.append(r)
        }
        if steady {
            for r in runs { require(r.lateSpread < 1e-3, "Re \(reynolds), \(r.cellsPerDiameter) cells/D: steady wake, probe v spread < 1e-3 U over the last \(window) (\(r.lateSpread))") }
            note("Re \(Int(reynolds)): steady wake on both grids; recirculation L/D \(runs.map { $0.recirculation.map { String(format: "%.2f", $0) } ?? "—" })")
        } else {
            for r in runs {
                require(r.cycles >= 5, "Re \(reynolds), \(r.cellsPerDiameter) cells/D: at least 5 shedding cycles in the last \(window) (\(r.cycles))")
                require(r.amplitude > 0.05, "Re \(reynolds), \(r.cellsPerDiameter) cells/D: shedding amplitude above 0.05 U (\(r.amplitude))")
            }
            let f10 = runs[0].frequency!, f20 = runs[1].frequency!
            let change = abs(f10 - f20) / f20
            print("Frequency change between 10 and 20 cells/D: \(String(format: "%.1f", 100 * change))% (limit 15%). St (20 cells/D) = \(String(format: "%.4f", f20 * CylinderExperiment.diameter)); Schäfer–Turek 2D-2 reference St ≈ 0.30 (context only).")
            require(change < 0.15, "Shedding frequency within 15% across resolutions (\(change))")
            note("Re \(Int(reynolds)): St \(runs.map { String(format: "%.4f", $0.frequency! * CylinderExperiment.diameter) }) on 10/20 cells per diameter")
        }
    }

    // MARK: F5 — every offered preset through the UI's session, in frame-sized batches

    func presets() throws {
        print("| experiment | setting | grid | steps | frames (≤ 32 steps each) | GPU s | max GPU ms per 32-step frame | trace points | max trace offset (Δt) | check | measured | exact or criterion |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|")
        for experiment in PhysicalExperiment.allCases {
            for viscosity in experiment.viscosities.indices {
                for resolution in experiment.resolutions.indices {
                    // The 20-per-D cylinder is the slow benchmark grid; F4 already runs it. Here: every other preset.
                    if experiment == .cylinder && resolution > 0 { continue }
                    var lab = PhysicalLab(); lab.shows = true
                    lab.choose(experiment); lab.chooseViscosity(viscosity); lab.chooseResolution(resolution)
                    try preset(lab)
                }
            }
        }
        // Restart mid-run: the next sample is t = 0 with a single trace point and the initial energy.
        var lab = PhysicalLab(); lab.shows = true
        let session = PhysicalLabSession(metal: metal, lab: lab)!
        var c = metal.newCommandBuffer(); session.encodeReset(command: c); finish(c)
        let initial = session.sample()
        c = metal.newCommandBuffer(); session.encodeSteps(command: c, count: 20); finish(c)
        require(session.sample().steps == 20, "20 steps advanced")
        c = metal.newCommandBuffer(); session.encodeReset(command: c); finish(c)
        let restarted = session.sample()
        require(restarted.time == 0 && restarted.steps == 0 && restarted.trace.count == 1 && restarted.energy == initial.energy,
                "Restart returns to t = 0 with the initial energy and a fresh trace")
        note("presets: every offered setting reached its verified end time through the session; restart returns to t = 0")
        try responsiveness()
    }

    /// Replays the Renderer's policy (one buffer in flight; 1–32 steps per frame, halved above 12 ms and doubled below
    /// 4 ms of GPU time) on both cylinder grids, the heaviest presets. A restart or close waits at most one frame.
    private func responsiveness() throws {
        print("")
        print("| grid | reset buffer ms | frames | steps | max frame GPU ms | median frame GPU ms | max single-step ms | substeps range |")
        print("|---|---|---|---|---|---|---|---|")
        for resolution in PhysicalExperiment.cylinder.resolutions.indices {
            var lab = PhysicalLab(); lab.shows = true
            lab.choose(.cylinder); lab.chooseViscosity(1); lab.chooseResolution(resolution)
            let session = PhysicalLabSession(metal: metal, lab: lab)!
            var c = metal.newCommandBuffer(); session.encodeReset(command: c); finish(c)
            let reset = (c.gpuEndTime - c.gpuStartTime) * 1000
            var substeps = 1, frames: [Double] = [], single = 0.0, low = 32, high = 1, steps = 0
            while frames.count < 600 {
                c = metal.newCommandBuffer(); session.encodeSteps(command: c, count: substeps); finish(c)
                let gpu = c.gpuEndTime - c.gpuStartTime
                frames.append(gpu * 1000); steps += substeps
                if substeps == 1 { single = max(single, gpu * 1000) }
                low = min(low, substeps); high = max(high, substeps)
                if gpu < 0.004 { substeps = min(32, substeps * 2) } else if gpu > 0.012 { substeps = max(1, substeps / 2) }
            }
            require(low >= 1 && high <= 32, "Substeps stay within 1–32")
            // Restart takes effect on the next buffer: the sample after a reset is t = 0.
            c = metal.newCommandBuffer(); session.encodeReset(command: c); finish(c)
            require(session.sample().time == 0, "Restart lands on the next buffer")
            let sorted = frames.sorted()
            let grid = "\(session.setup.nx)×\(session.setup.ny)"
            print("| \(grid) | \(String(format: "%.1f", reset)) | \(frames.count) | \(steps) | \(String(format: "%.1f", sorted.last!)) | \(String(format: "%.1f", sorted[sorted.count / 2])) | \(String(format: "%.1f", single)) | \(low)–\(high) |")
        }
        note("responsiveness: one frame of latency, substeps bounded 1–32")
    }

    private func preset(_ lab: PhysicalLab) throws {
        guard let session = PhysicalLabSession(metal: metal, lab: lab) else { require(false, "Session allocates"); return }
        var c = metal.newCommandBuffer(); session.encodeReset(command: c); finish(c)
        var state = lab
        require(state.accept(session.sample(), generation: state.generation), "Reset sample accepted")
        var frames = 0, maxFrame = 0.0, gpu = 0.0
        while !(state.latest?.finished ?? false) {
            c = metal.newCommandBuffer(); session.encodeSteps(command: c, count: 32); finish(c)
            let seconds = c.gpuEndTime - c.gpuStartTime
            gpu += seconds; maxFrame = max(maxFrame, seconds); frames += 1
            let sample = session.sample()
            require(sample.halt == nil, "\(lab.experiment.title): no halt (\(sample.halt ?? ""))")
            require(state.accept(sample, generation: state.generation), "Sample accepted")
            require(frames < 20000, "Run ends")
        }
        let last = state.latest!
        require(abs(last.time - state.endTime) < 1e-4 * state.endTime, "Reached the verified end time")
        require(last.unconverged == 0, "Every pressure solve converged")
        let trace = state.trace, interval = state.endTime / Double(PhysicalLab.historyLimit)
        require(trace.count == PhysicalLab.historyLimit + 1, "Trace has one point per interval (\(trace.count))")
        var offset = 0.0
        for (k, point) in trace.enumerated() where k > 0 { offset = max(offset, (point.time - Double(k) * interval) / max(1e-12, point.dt)) }
        require(offset <= 1.0 + 1e-3, "Each trace point is the first step at or after its time (\(offset) Δt)")
        let setting = lab.experiment.viscosityTitle(state.nu), grid = "\(state.setup.nx)×\(state.setup.ny)"
        var check = "", measured = "", criterion = ""
        switch lab.experiment {
        case .cavity:
            let plot = LabPanelModel.physicalPlot(state)
            require(last.steps == 18040 && last.time == 22 && last.divergenceRMS < 1e-4,"cavity endpoint")
            require(plot.series.count == 2 && plot.series[0].values.compactMap { $0 } == last.profile &&
                    plot.series[1].values.compactMap { $0 } == last.verticalVelocity,"cavity profiles")
            require(last.profile.count == 128 && last.verticalVelocity.count == 128,"centreline lengths")
            let u = (last.profile[63]+last.profile[64])/2
            let v = (last.verticalVelocity[63]+last.verticalVelocity[64])/2
            check = "centre u,v"; measured = String(format:"%.6f, %.6f",u,v)
            criterion = "CPU512 centre ±0.001"
            require(abs(u+0.209119172)<0.001 && abs(v-0.057528701)<0.001,criterion)
            require(last.vortexCentre.map { simd_length($0-SIMD2(0.615773,0.737330))<0.002 } == true,"primary vortex")
        case .shear, .couette, .oseen:
            let values = LabPanelModel.physicalPlot(state).series[0].values.compactMap { $0 }
            require(!values.isEmpty && values.allSatisfy(\.isFinite) && last.divergenceRMS<1e-4,"finite measured plot")
            let peak = values.max()!
            check = "plot peak"; measured = String(peak)
            if lab.experiment == .shear {
                criterion = "Eᵥ grows from 0.000625"
                require(abs(values[0]-0.000625)<1e-8 && peak>values[0] && values.count == trace.count,criterion)
            } else if lab.experiment == .couette {
                criterion = "linear profile"
                require(values.count == 64 && values.indices.allSatisfy { abs(values[$0]-(Double($0)+0.5)/64)<0.01 },criterion)
            } else {
                criterion = "annular peak near r=0.71"
                require(values.count == 64 && abs((Double(values.firstIndex(of:peak)!)+0.5)/32-0.71)<0.05 && abs(peak-0.1606)<0.005,criterion)
            }
        case .taylorGreen:
            let ratio = last.energy / last.initialEnergy, exact = exp(-4 * state.nu * last.time)
            check = "E/E₀ at t = 1"; measured = String(format: "%.5f", ratio); criterion = String(format: "%.5f (±0.5%%)", exact)
            require(abs(ratio / exact - 1) < 0.005, "Swirl energy within 0.5% of exp(−4νt)")
            let plot = LabPanelModel.physicalPlot(state)
            require(plot.series.count == 2 && plot.series[0].values.count == trace.count, "Plot shows measured and exact over the trace")
        case .channel:
            let centre = last.profile[last.profile.count / 2]
            let y = (Double(last.profile.count / 2) + 0.5) / Double(last.profile.count)
            let exact = PhysicalPresets.channelFromRest(y: y, t: last.time, nu: state.nu)
            check = "centre u at t = 8"; measured = String(format: "%.5f", centre); criterion = String(format: "%.5f (±1%%)", exact)
            require(abs(centre / exact - 1) < 0.01, "Channel centre speed within 1% of the exact solution")
        case .cylinder:
            let re = CylinderExperiment.reynolds(viscosity: state.nu)
            let late = trace.filter { $0.time >= state.endTime - (re < 40 ? 1 : 4) }
            let spread = (late.map(\.probeV).max() ?? 0) - (late.map(\.probeV).min() ?? 0)
            require(abs(last.outletFlux / last.inletFlux - 1) < 0.01, "Outflow matches inflow within 1%")
            if re < 40 {
                check = "wake spread, last 1 T"; measured = Self.sci(spread); criterion = "< 1e-3 (steady)"
                require(spread < 1e-3, "Re 20 wake is steady in the plotted trace")
            } else {
                let mean = late.map(\.probeV).reduce(0, +) / Double(late.count)
                var ups: [Double] = []
                for k in 1..<late.count where late[k - 1].probeV < mean && late[k].probeV >= mean { ups.append(late[k].time) }
                let st = ups.count >= 2 ? Double(ups.count - 1) / (ups.last! - ups.first!) * CylinderExperiment.diameter : 0
                check = "St from the plotted trace"; measured = String(format: "%.3f (%d cycles)", st, ups.count - 1); criterion = "≥ 5 cycles; within 15% of F4's 0.308"
                require(ups.count - 1 >= 5 && abs(st / 0.308 - 1) < 0.15, "Re 100 trace shows sustained shedding at the F4 frequency")
            }
        }
        print("| \(lab.experiment.title) | \(setting) | \(grid) | \(last.steps) | \(frames) | \(String(format: "%.2f", gpu)) | \(String(format: "%.1f", maxFrame * 1000)) | \(trace.count) | \(String(format: "%.3f", offset)) | \(check) | \(measured) | \(criterion) |")
    }
}
