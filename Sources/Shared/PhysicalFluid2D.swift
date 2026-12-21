import Metal
import simd

// Fluid Lab F2–F4: the physical 2D solver (docs/physical-2d-contract.md). Separate from the legacy lesson
// solver: Float32 staggered faces, conservative centred fluxes, projected Runge–Kutta and a CG pressure solve
// with matched operators. Explicit units: lengths L, times T, ν in L²/T, density 1.

/// GPU ABI: matches `PhysicalParams` in Physical2D.metal (128 bytes).
struct PhysicalParams {
    var nx: Int32 = 0, ny: Int32 = 0, bcx: Int32 = 0, bcy: Int32 = 0
    var dx: Float = 0, dy: Float = 0, nu: Float = 0, gx: Float = 0
    var dt: Float = 0, time: Float = 0, endTime: Float = .infinity, courant: Float = 0.4
    var diffusion: Float = 0.4, inletMean: Float = 0, tolerance: Float = 1e-6, rate: Float = 0
    var initialDt: Float = 0, fluidCount: Float = 0, previousDt: Float = 0, lid: Float = 0
    var halted: UInt32 = 0, haltReason: UInt32 = 0, probeU: UInt32 = 0, probeV: UInt32 = 0
    var step: UInt32 = 0, singular: UInt32 = 0, maxIterations: UInt32 = 0, finished: UInt32 = 0
    var edge: Int32 = 0, referenceSpeed: Float = 1, flux: Float = 0, absoluteFlux: Float = 0
}

/// GPU ABI: matches `PhysicalRecord` in Physical2D.metal (16 floats). One per completed step.
struct PhysicalRecord: Equatable, Sendable {
    var time: Float, dt: Float, energy: Float, rate: Float
    var divergenceRMS: Float, divergenceMax: Float, inletFlux: Float, outletFlux: Float
    var probeU: Float, probeV: Float, iterations: Float, unconverged: Float
    var advectiveNumber: Float, diffusionNumber: Float, maxSpeed: Float, step: Float
}

/// GPU ABI: matches `CGState` in Physical2D.metal.
struct PhysicalCGState {
    var rz: Float = 0, rr: Float = 0
    var iterations: UInt32 = 0, solves: UInt32 = 0, unconverged: UInt32 = 0, totalIterations: UInt32 = 0, peak: UInt32 = 0
}

/// One physical experiment's numerical setup. Every field has explicit units.
struct PhysicalSetup: Equatable, Sendable {
    enum XBoundary: Int32, Sendable { case periodic = 0, inletOutlet = 1, walls = 2, prescribed = 3 }
    enum YBoundary: Int32, Sendable { case periodic = 0, walls = 1, prescribed = 2 }
    enum Edge: Int32, Sendable { case none, translation, unbalanced, oseen }
    enum Integrator: String, Sendable { case rk2 = "RK2", rk3 = "RK3" }
    enum Initial: Equatable, Sendable {
        /// u = sin x cos y, v = −cos x sin y.
        case taylorGreen
        case rest
        case shear(Double)
        case linear
        case translation
        case oseen
        /// u = g y(H − y)/(2ν), the steady channel profile.
        case poiseuille
        /// The parabolic inlet profile everywhere, projected, plus a small fixed asymmetric v bump.
        case inletProfile(perturbation: Double)
    }
    struct Body: Equatable, Sendable { var center: SIMD2<Double>; var diameter: Double }

    var nx: Int, ny: Int
    var lx: Double, ly: Double
    var x: XBoundary, y: YBoundary
    var nu: Double
    var gx = 0.0
    var lid = 0.0
    var inletMean = 0.0
    var body: Body?
    var initial: Initial
    var integrator: Integrator = .rk2
    var courant = 0.4, diffusion = 0.4
    /// RMS post-projection divergence target (T⁻¹) for the CG solve.
    var tolerance = 1e-6
    var maxIterations = 200
    /// Point (L) whose nearest u- and v-faces are recorded every step.
    var probe = SIMD2<Double>(0, 0)
    var edge = Edge.none
    var referenceSpeed = 1.0

    var dx: Double { lx / Double(nx) }
    var dy: Double { ly / Double(ny) }
    var faces: PhysicalFaces? { PhysicalFaces(self) }
}

@MainActor
final class PhysicalFluid2D {
    let setup: PhysicalSetup
    let metal: MetalDevice
    let historyCapacity: Int
    private(set) var u: MTLBuffer, v: MTLBuffer
    private(set) var u0: MTLBuffer, v0: MTLBuffer, uTemp: MTLBuffer, vTemp: MTLBuffer
    /// φ = Δt p in four slots: 0 for the reset projection, 1–3 for the Runge–Kutta stages. Each stage's right-hand side
    /// is a fixed fraction of the step's divergence, so warm-starting every stage from its own last solution works.
    let phi: MTLBuffer, solid: MTLBuffer
    private let warm: MTLBuffer
    private let faces: PhysicalFaces
    /// Iteration cap of the reset projection, whose solve starts cold.
    static let coldIterations = 5000
    private let rhs: MTLBuffer, r: MTLBuffer, z: MTLBuffer, p: MTLBuffer, q: MTLBuffer
    /// Per-cell pressure operator (48 bytes per cell), rebuilt on reset from the mask and boundaries.
    let operatorCells: MTLBuffer
    let params: MTLBuffer, cg: MTLBuffer, history: MTLBuffer
    private let pipelines: [String: MTLComputePipelineState]
    let cells: Int, uCount: Int, vCount: Int
    #if VISION_TESTING
    var projectionInputs: (rhs: MTLBuffer, potential: MTLBuffer) { (rhs, warm) }
    var captureProjection: ((MTLComputeCommandEncoder,Int,MTLBuffer,MTLBuffer) -> Void)?
    #endif

    init?(metal: MetalDevice = .sharedInstance, setup: PhysicalSetup, historyCapacity: Int = 4096) {
        guard let faces = setup.faces, (2...4096).contains(setup.nx), (2...4096).contains(setup.ny),
              historyCapacity > 0, (1...Int(UInt32.max)).contains(setup.maxIterations),
              [setup.dx,setup.dy,setup.courant,setup.diffusion,setup.tolerance].allSatisfy({ Float($0).isFinite && Float($0)>0 }),
              setup.nu >= 0, Float(setup.nu).isFinite else { return nil }
        self.faces = faces
        self.metal = metal; self.setup = setup; self.historyCapacity = historyCapacity
        cells = setup.nx * setup.ny; uCount = (setup.nx + 1) * setup.ny; vCount = setup.nx * (setup.ny + 1)
        let device = metal.device
        func make(_ count: Int, _ stride: Int = 4) -> MTLBuffer? { device.makeBuffer(length: max(16, count * stride), options: .storageModeShared) }
        guard let u = make(uCount), let v = make(vCount), let u0 = make(uCount), let v0 = make(vCount),
              let uTemp = make(uCount), let vTemp = make(vCount), let phi = make(4 * cells), let solid = make(cells, 1),
              let warm = faces.singular ? make(4*cells) : phi,
              let rhs = make(cells), let r = make(cells), let z = make(cells), let p = make(cells), let q = make(cells),
              let operatorCells = make(cells, 48),
              let params = make(1, MemoryLayout<PhysicalParams>.stride), let cg = make(1, MemoryLayout<PhysicalCGState>.stride),
              let history = make(historyCapacity, MemoryLayout<PhysicalRecord>.stride) else { return nil }
        self.u = u; self.v = v; self.u0 = u0; self.v0 = v0; self.uTemp = uTemp; self.vTemp = vTemp
        self.phi = phi; self.solid = solid; self.rhs = rhs; self.r = r; self.z = z; self.p = p; self.q = q
        self.warm = warm
        self.operatorCells = operatorCells; self.params = params; self.cg = cg; self.history = history
        var built: [String: MTLComputePipelineState] = [:]
        for name in ["physicalStageU", "physicalStageV", "physicalDivergence", "physicalCGSolve", "physicalBuildOperator",
                     "physicalCorrectU", "physicalCorrectV", "physicalTimeStep", "physicalDiagnostics", "physicalCheckFlux"] {
            guard let pipeline = try? metal.createComputePipeline(computeFunctionName: name) else { return nil }
            built[name] = pipeline
        }
        pipelines = built
    }

    var allocatedBytes: Int { [u, v, u0, v0, uTemp, vTemp, phi, solid, rhs, r, z, p, q, operatorCells, params, cg, history].reduce(faces.singular ? warm.length : 0) { $0 + $1.length } }

    // MARK: CPU-visible state (shared storage; read only when the GPU is idle)

    var state: PhysicalParams { params.contents().load(as: PhysicalParams.self) }
    var solver: PhysicalCGState { cg.contents().load(as: PhysicalCGState.self) }
    func record(step: Int) -> PhysicalRecord { history.contents().load(fromByteOffset: (step % historyCapacity) * MemoryLayout<PhysicalRecord>.stride, as: PhysicalRecord.self) }
    var latest: PhysicalRecord { record(step: Int(state.step)) }
    func faceValues() -> (u: [Float], v: [Float]) {
        (Array(UnsafeBufferPointer(start: u.contents().assumingMemoryBound(to: Float.self), count: uCount)),
         Array(UnsafeBufferPointer(start: v.contents().assumingMemoryBound(to: Float.self), count: vCount)))
    }
    var haltDescription: String? {
        switch state.haltReason {
        case 1: return "Stopped: the velocity became non-finite, so the time step could not be chosen."
        case 2: return "Stopped: the stable time step collapsed below 10⁻⁷ of its initial value."
        case 3: return "Stopped: incompatible prescribed boundary flux \(state.flux) L²/T."
        default: return nil
        }
    }

    // MARK: reset

    /// Writes the initial condition on the CPU (call only when the GPU is idle), then encodes a projection
    /// and the step-0 record. `endTime` (T) bounds the run; infinity runs until stopped.
    func encodeReset(command: MTLCommandBuffer, endTime: Double = .infinity) {
        let s = setup, nx = s.nx, ny = s.ny, dx = s.dx, dy = s.dy
        let mask = solid.contents().assumingMemoryBound(to: UInt8.self)
        var fluid = 0
        for j in 0..<ny { for i in 0..<nx {
            let centre = SIMD2((Double(i) + 0.5) * dx, (Double(j) + 0.5) * dy)
            let inside = s.body.map { simd_length(centre - $0.center) < $0.diameter / 2 } ?? false
            mask[j * nx + i] = inside ? 1 : 0
            if !inside { fluid += 1 }
        } }
        let uf = u.contents().assumingMemoryBound(to: Float.self), vf = v.contents().assumingMemoryBound(to: Float.self)
        let h = s.ly
        for j in 0..<ny { for i in 0...nx {
            let x = Double(i) * dx, y = (Double(j) + 0.5) * dy
            var value = 0.0
            switch s.initial {
            case .taylorGreen: value = sin(x) * cos(y)
            case .rest: value = 0
            case .shear: value = tanh(30*(y < 0.5 ? y-0.25 : 0.75-y))
            case .linear: value = s.lid*y/h
            case .translation: value = 0.5
            case .oseen: value = PhysicalPresets.vortex(x-4,y-4,time:0).x
            case .poiseuille: value = s.gx * y * (h - y) / (2 * s.nu)
            case .inletProfile: value = 6 * s.inletMean * y * (h - y) / (h * h)
            }
            uf[j * (nx + 1) + i] = Float(value)
        } }
        for j in 0...ny { for i in 0..<nx {
            let x = (Double(i) + 0.5) * dx, y = Double(j) * dy
            var value = 0.0
            switch s.initial {
            case .taylorGreen: value = -cos(x) * sin(y)
            case .shear(let delta): value = delta*sin(2 * .pi*x)
            case .translation: value = -0.25
            case .oseen: value = PhysicalPresets.vortex(x-4,y-4,time:0).y
            case .inletProfile(let amplitude):
                // Fixed asymmetric bump behind the body: breaks the mirror symmetry the same way every run.
                let c = (s.body?.center ?? SIMD2(lx: s.lx, ly: s.ly)) + SIMD2(1.0 * (s.body?.diameter ?? 0.1), 0)
                let d = SIMD2(x, y) - c
                value = amplitude * s.inletMean * exp(-simd_length_squared(d) / (2 * 0.05 * 0.05))
            default: value = 0
            }
            vf[j * nx + i] = Float(value)
        } }
        memset(phi.contents(), 0, phi.length)
        if faces.singular { memset(warm.contents(),0,warm.length) }
        memset(cg.contents(), 0, cg.length)
        memset(history.contents(), 0, history.length)
        // Probe faces nearest the probe point.
        let pi = min(nx, max(0, Int((s.probe.x / dx).rounded()))), pj = min(ny - 1, max(0, Int(s.probe.y / dy)))
        let vi = min(nx - 1, max(0, Int(s.probe.x / dx))), vj = min(ny, max(0, Int((s.probe.y / dy).rounded())))
        var P = PhysicalParams()
        P.nx = Int32(nx); P.ny = Int32(ny); P.bcx = s.x.rawValue; P.bcy = s.y.rawValue
        P.dx = Float(dx); P.dy = Float(dy); P.nu = Float(s.nu); P.gx = Float(s.gx)
        P.lid = Float(s.lid)
        P.edge = s.edge.rawValue; P.referenceSpeed = Float(s.referenceSpeed)
        P.endTime = Float(endTime); P.courant = Float(s.courant); P.diffusion = Float(s.diffusion)
        P.inletMean = Float(s.inletMean); P.tolerance = Float(s.tolerance); P.fluidCount = Float(fluid)
        P.probeU = UInt32(pj * (nx + 1) + pi); P.probeV = UInt32(vj * nx + vi)
        P.singular = faces.singular ? 1 : 0; P.maxIterations = UInt32(s.maxIterations)
        params.contents().storeBytes(of: P, as: PhysicalParams.self)
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Physical reset"
        dispatch(encoder, "physicalBuildOperator", threads: cells) { e in
            e.setBuffer(self.params, offset: 0, index: 0); e.setBuffer(self.solid, offset: 0, index: 1); e.setBuffer(self.operatorCells, offset: 0, index: 2)
        }
        // Impose boundary values (blocked faces, inlet) with a zero-Δt stage, then project.
        encodeStage(encoder, weights: (0, 1), base: (u, v), current: (u, v), output: (uTemp, vTemp), zeroDt: true)
        encodeCopy(encoder, from: (uTemp, vTemp), to: (u, v))
        encodeProjection(encoder, (u, v), slot: 0, budget: Self.coldIterations)
        encodeDiagnostics(encoder, advance: false)
        encoder.endEncoding()
    }

    // MARK: stepping

    /// One full time step (Δt chosen on the GPU). Several may share a command buffer.
    func encodeStep(command: MTLCommandBuffer, count: Int = 1) {
        guard count > 0, let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Physical step"
        let budget = setup.maxIterations
        for _ in 0..<count {
            dispatch(encoder, "physicalTimeStep", threads: 1) { $0.setBuffer(self.params, offset: 0, index: 0) }
            encodeCopy(encoder, from: (u, v), to: (u0, v0))
            switch setup.integrator {
            case .rk2:
                encodeStage(encoder, weights: (0, 1), base: (u0, v0), current: (u0, v0), output: (uTemp, vTemp))
                encodeProjection(encoder, (uTemp, vTemp), slot: 1, budget: budget)
                encodeStage(encoder, weights: (0.5, 0.5), base: (u0, v0), current: (uTemp, vTemp), output: (u, v))
                encodeProjection(encoder, (u, v), slot: 2, budget: budget)
            case .rk3:
                encodeStage(encoder, weights: (0, 1), base: (u0, v0), current: (u0, v0), output: (uTemp, vTemp))
                encodeProjection(encoder, (uTemp, vTemp), slot: 1, budget: budget)
                encodeStage(encoder, weights: (0.75, 0.25), base: (u0, v0), current: (uTemp, vTemp), output: (u, v))
                encodeProjection(encoder, (u, v), slot: 2, budget: budget)
                encodeCopy(encoder, from: (u, v), to: (uTemp, vTemp))
                encodeStage(encoder, weights: (1.0 / 3, 2.0 / 3), base: (u0, v0), current: (uTemp, vTemp), output: (u, v))
                encodeProjection(encoder, (u, v), slot: 3, budget: budget)
            }
            encodeDiagnostics(encoder, advance: true)
        }
        encoder.endEncoding()
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ name: String, threads: Int, configure: (MTLComputeCommandEncoder) -> Void) {
        let pipeline = pipelines[name]!
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let width = min(256, pipeline.maxTotalThreadsPerThreadgroup)
        encoder.dispatchThreadgroups(MTLSize(width: (threads + width - 1) / width, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
    }
    private func encodeCopy(_ encoder: MTLComputeCommandEncoder, from: (MTLBuffer, MTLBuffer), to: (MTLBuffer, MTLBuffer)) {
        // out = 1·from + 0·(…): an exact copy (boundary faces already hold their imposed values).
        encodeStage(encoder, weights: (1, 0), base: from, current: from, output: to, zeroDt: true)
    }
    /// out = base·b + current·(c + Δt N(c)). `zeroDt` imposes boundary values without advancing.
    private func encodeStage(_ encoder: MTLComputeCommandEncoder, weights: (Double, Double), base: (MTLBuffer, MTLBuffer),
                             current: (MTLBuffer, MTLBuffer), output: (MTLBuffer, MTLBuffer), zeroDt: Bool = false) {
        // z/w: times of the input and projected result in fractions of this
        // GPU step. A copy must preserve previously imposed faces verbatim.
        let first = weights.0 == 0
        var w = SIMD4<Float>(Float(weights.0),Float(weights.1),
                            first ? 0 : weights.0 == 1.0/3 ? 0.5 : 1,
                            zeroDt ? 0 : weights.0 == 0.75 ? 0.5 : 1)
        for (name, count, b, out) in [("physicalStageU", uCount, base.0, output.0), ("physicalStageV", vCount, base.1, output.1)] {
            dispatch(encoder, name, threads: count) { e in
                e.setBuffer(self.params, offset: 0, index: 0)
                e.setBytes(&w, length: 16, index: 1)
                e.setBuffer(b, offset: 0, index: 2); e.setBuffer(current.0, offset: 0, index: 3); e.setBuffer(current.1, offset: 0, index: 4)
                e.setBuffer(self.solid, offset: 0, index: 5); e.setBuffer(out, offset: 0, index: 6)
            }
        }
    }
    /// Solves K φ = −Dũ (Jacobi-preconditioned CG to `setup.tolerance`, warm start from this slot's last solution,
    /// at most `budget` iterations; one threadgroup) and corrects ũ −= Gφ.
    private func encodeProjection(_ encoder: MTLComputeCommandEncoder, _ field: (MTLBuffer, MTLBuffer), slot: Int, budget: Int) {
        let phiOffset = slot * cells * 4
        if setup.edge != .none {
            dispatch(encoder,"physicalCheckFlux",threads:1) { e in
                e.setBuffer(self.params,offset:0,index:0); e.setBuffer(field.0,offset:0,index:1); e.setBuffer(field.1,offset:0,index:2)
            }
        }
        dispatch(encoder, "physicalDivergence", threads: cells) { e in
            e.setBuffer(self.params, offset: 0, index: 0); e.setBuffer(field.0, offset: 0, index: 1); e.setBuffer(field.1, offset: 0, index: 2)
            e.setBuffer(self.solid, offset: 0, index: 3); e.setBuffer(self.rhs, offset: 0, index: 4); e.setBuffer(self.warm, offset: phiOffset, index: 5)
        }
        var cap = UInt32(budget)
        encoder.setComputePipelineState(pipelines["physicalCGSolve"]!)
        encoder.setBuffer(params, offset: 0, index: 0); encoder.setBuffer(rhs, offset: 0, index: 1); encoder.setBuffer(warm, offset: phiOffset, index: 2)
        encoder.setBuffer(phi,offset:phiOffset,index:11)
        encoder.setBuffer(solid, offset: 0, index: 3); encoder.setBuffer(r, offset: 0, index: 4); encoder.setBuffer(z, offset: 0, index: 5)
        encoder.setBuffer(p, offset: 0, index: 6); encoder.setBuffer(q, offset: 0, index: 7); encoder.setBuffer(cg, offset: 0, index: 8)
        encoder.setBytes(&cap, length: 4, index: 9); encoder.setBuffer(operatorCells, offset: 0, index: 10)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1024, height: 1, depth: 1))
        for (name, count, buffer) in [("physicalCorrectU", uCount, field.0), ("physicalCorrectV", vCount, field.1)] {
            dispatch(encoder, name, threads: count) { e in
                e.setBuffer(self.params, offset: 0, index: 0); e.setBuffer(self.warm, offset: phiOffset, index: 1)
                e.setBuffer(self.solid, offset: 0, index: 2); e.setBuffer(buffer, offset: 0, index: 3)
            }
        }
        #if VISION_TESTING
        captureProjection?(encoder,slot,field.0,field.1)
        #endif
    }
    private func encodeDiagnostics(_ encoder: MTLComputeCommandEncoder, advance: Bool) {
        var capacity = UInt32(historyCapacity), flag: UInt32 = advance ? 1 : 0
        var shear: UInt32 = 0
        if case .shear = setup.initial { shear = 1 }
        encoder.setBytes(&shear, length: 4, index: 8)
        let pipeline = pipelines["physicalDiagnostics"]!
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(params, offset: 0, index: 0); encoder.setBuffer(u, offset: 0, index: 1); encoder.setBuffer(v, offset: 0, index: 2)
        encoder.setBuffer(solid, offset: 0, index: 3); encoder.setBuffer(cg, offset: 0, index: 4); encoder.setBuffer(history, offset: 0, index: 5)
        encoder.setBytes(&capacity, length: 4, index: 6); encoder.setBytes(&flag, length: 4, index: 7)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 512, height: 1, depth: 1))
    }
}

private extension SIMD2 where Scalar == Double {
    init(lx: Double, ly: Double) { self.init(lx / 2, ly / 2) }
}
