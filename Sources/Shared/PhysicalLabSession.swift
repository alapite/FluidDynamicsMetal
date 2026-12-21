import Accelerate
import Metal
import QuartzCore

/// Uniform MAC restriction: average cells over area and normal velocities only
/// along coincident faces. The two periodic seam copies remain explicit.
enum MatchedGrid {
    enum Location { case cell, u, v }

    static func restrict<C: RandomAccessCollection>(_ values: C, from n: Int, to m: Int, at location: Location) -> [Double]
        where C.Element == Float, C.Index == Int {
        let x = location == .u ? 1 : 0, y = location == .v ? 1 : 0
        precondition(m > 0 && n % m == 0 && values.count == (n+x)*(n+y))
        let ratio = n/m
        let width = x == 1 ? 1 : ratio, height = y == 1 ? 1 : ratio
        var result = [Double]()
        for j in 0..<(m+y) {
            for i in 0..<(m+x) {
                var sum = 0.0
                for dy in 0..<height {
                    for dx in 0..<width { sum += Double(values[(j*ratio+dy)*(n+x)+i*ratio+dx]) }
                }
                result.append(sum / Double(width*height))
            }
        }
        return result
    }

    static func compatible(_ a: PhysicalSetup, _ b: PhysicalSetup) -> Bool {
        let preset = PhysicalExperiment.taylorGreen
        for s in [a,b] {
            guard preset.resolutions.contains(s.nx), preset.viscosities.contains(s.nu),
                  s == preset.setup(nu: s.nu, resolution: s.nx) else { return false }
        }
        return a.nu == b.nu || a.nx == b.nx
    }
}

@MainActor
final class PhysicalPair {
    let a, b: PhysicalLabSession
    private(set) var index = 0

    init?(metal: MetalDevice, a: PhysicalLabSession, other: PhysicalLab) {
        guard MatchedGrid.compatible(a.setup, other.setup), a.endTime == other.endTime,
              let b = PhysicalLabSession(metal: metal, lab: other) else { return nil }
        self.a = a
        self.b = b
    }

    /// Called only between completed submissions. The GPU shortens the last
    /// step and ignores surplus dispatches independently for each branch.
    func advance(_ command: MTLCommandBuffer) {
        index += 1
        for session in [a,b] {
            var p = session.solver.state
            p.endTime = Float(index)/10
            p.finished = 0
            session.solver.params.contents().storeBytes(of: p, as: PhysicalParams.self)
            // Worst verified preset: 128², ν=0.1, diffusion limit 0.00482 T.
            session.encodeSteps(command: command, count: 32)
        }
    }

    func sample() -> PhysicalSample {
        var first = a.sample()
        let second = b.sample()
        guard first.time == second.time, first.time == Double(Float(index)/10),
              first.halt == nil, second.halt == nil, first.unconverged == 0, second.unconverged == 0 else {
            first.halt = first.halt ?? second.halt ?? "Comparison stopped: no converged common time."
            return first
        }
        first.finished = index == 10
        let n = min(a.setup.nx, b.setup.nx)
        func restricted(_ session: PhysicalLabSession) -> [Double] {
            let side = session.setup.nx
            func faces(_ buffer: MTLBuffer) -> UnsafeBufferPointer<Float> {
                UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float.self), count: side*(side+1))
            }
            return MatchedGrid.restrict(faces(session.solver.u), from: side, to: n, at: .u)
                + MatchedGrid.restrict(faces(session.solver.v), from: side, to: n, at: .v)
        }
        let delta = zip(restricted(a), restricted(b)).map(-)
        let rms = sqrt(delta.reduce(0) { $0 + $1*$1 } / Double(delta.count))
        func line(_ session: PhysicalLabSession, _ sample: PhysicalSample) -> String {
            let s = session.setup
            let exact = exp(-4*s.nu*sample.time)
            let ratio = sample.energy/sample.initialEnergy
            return "\(s.nx)² ν \(s.nu), \(sample.steps) steps, " +
                String(format: "E/E₀ %.7f, exact %.7f, error %+.3g", ratio, exact, ratio-exact)
        }
        first.comparison = String(format: "%.1f T · A − B face RMS %.5g L/T", first.time, rms)
            + "\nA: " + line(a, first) + "\nB: " + line(b, second)
        return first
    }
}

struct EnergySpectrum: Equatable, Sendable {
    let shells: [Double]
    let meanEnergy: Double
    let relativeError: Double

    var summary: String {
        let peak = shells.indices.max { shells[$0] < shells[$1] } ?? 0
        let label = meanEnergy == 0 ? "No fluctuations" :
            String(format: "Peak shell %d: %.7g L²/T²", peak, shells[peak])
        return label + String(format: ". Mean fluctuation energy %.7g L²/T². Parseval relative error %.3g.",
                              meanEnergy, relativeError) +
            " Which scale dominates? Subtract the mean, then sum ½(|û|² + |v̂|²) by nearest integer radius. Modes (±1, ±1) have radius √2, in shell 1. One snapshot cannot establish a cascade."
    }

    @MainActor static func snapshot(_ solver: PhysicalFluid2D) -> Self? {
        let faces = solver.faceValues()
        return measure(solver.setup, u: faces.u, v: faces.v)
    }

    static func measure(_ setup: PhysicalSetup, u: [Float], v: [Float]) -> Self? {
        let n = setup.nx, count = n*n
        guard setup.x == .periodic, setup.y == .periodic, setup.body == nil, setup.ny == n,
              setup.lx == setup.ly, (2...256).contains(n), n.nonzeroBitCount == 1,
              u.count == count+n, v.count == count+n else { return nil }
        let logN = vDSP_Length(n.trailingZeroBitCount)
        guard let fft = vDSP_create_fftsetupD(logN, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetupD(fft) }
        var bins = [Double](repeating: 0, count: Int((Double(n)/sqrt(2)).rounded())+1)
        var energy = 0.0
        for horizontal in [true, false] {
            var real = [Double](repeating: 0, count: count), imaginary = real
            for k in 0..<count {
                let face = k + k/n
                real[k] = horizontal ? (Double(u[face])+Double(u[face+1]))/2 : (Double(v[k])+Double(v[k+n]))/2
            }
            let mean = real.reduce(0,+)/Double(count)
            for k in real.indices {
                real[k] -= mean
                energy += real[k]*real[k]/(2*Double(count))
            }
            // Full complex transform includes both signs and each Nyquist bin exactly once.
            real.withUnsafeMutableBufferPointer { r in
                imaginary.withUnsafeMutableBufferPointer { i in
                    var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_fft2d_zipD(fft, &split, 1, vDSP_Stride(n), logN, logN, FFTDirection(FFT_FORWARD))
                }
            }
            for k in 0..<count {
                let x = k%n, y = k/n
                let shell = Int(hypot(Double(min(x,n-x)), Double(min(y,n-y))).rounded())
                bins[shell] += (real[k]*real[k]+imaginary[k]*imaginary[k]) / (2*Double(count*count))
            }
        }
        let sum = bins.reduce(0,+)
        let error = energy == 0 ? abs(sum) : abs(sum-energy)/energy
        guard energy.isFinite, error <= 1e-5 else { return nil }
        return Self(shells: bins, meanEnergy: energy, relativeError: error)
    }
}

/// Periodic MAC grid: ψ and ω live at vertices; forward differences
/// reconstruct the original normal face velocities without interpolation.
struct PeriodicStream: Sendable {
    let psi: [Float]
    let error: Double
    var validated: Bool { error.isFinite && error <= 0.02 }
    static func solve(_ setup: PhysicalSetup, u: [Float], v: [Float]) -> Self? {
        let w = setup.nx, h = setup.ny, count = w*h
        guard setup.x == .periodic, setup.y == .periodic, setup.body == nil,
              w > 1, h > 1, u.count == (w+1)*h, v.count == w*(h+1) else { return nil }
        let dx = setup.dx, dy = setup.dy
        var rhs = [Double](repeating:0,count:count)
        var energy = 0.0, mean = SIMD2<Double>.zero, seam = 0.0
        for j in 0..<h { for i in 0..<w {
            let k = j*w+i, a = j*(w+1)+i
            let velocity = SIMD2(Double(u[a]),Double(v[k]))
            mean += velocity; energy += velocity.x*velocity.x + velocity.y*velocity.y
            if i == 0 { seam = max(seam,abs(Double(u[a+w])-velocity.x)) }
            if j == 0 { seam = max(seam,abs(Double(v[k+count])-velocity.y)) }
            rhs[k] = (velocity.y-Double(v[j*w+(i+w-1)%w]))/dx
                   - (velocity.x-Double(u[((j+h-1)%h)*(w+1)+i]))/dy
        } }
        let rms = sqrt(energy/Double(count))
        guard rms.isFinite, rms > 0, seam < 1e-5*rms,
              max(abs(mean.x),abs(mean.y)) < 1e-5*rms*Double(count) else { return nil }
        // Solve −Δψ = ω in the mean-free subspace by conjugate gradients.
        let dc = rhs.reduce(0,+)/Double(count)
        var r = rhs.map { $0-dc }, p = r, x = [Double](repeating:0,count:count), ap = x
        var rr = r.reduce(0) { $0+$1*$1 }
        let tolerance = rr*1e-12
        for _ in 0..<2*max(w,h) {
            if rr <= tolerance || Task.isCancelled { break }
            var pap = 0.0
            for j in 0..<h { for i in 0..<w {
                let k = j*w+i
                ap[k] = (2*p[k]-p[j*w+(i+w-1)%w]-p[j*w+(i+1)%w])/(dx*dx)
                      + (2*p[k]-p[(k+count-w)%count]-p[(k+w)%count])/(dy*dy)
                pap += p[k]*ap[k]
            } }
            guard pap > 0 else { return nil }
            let alpha = rr/pap
            var next = 0.0
            for k in x.indices {
                x[k] += alpha*p[k]; r[k] -= alpha*ap[k]; next += r[k]*r[k]
            }
            for k in x.indices { p[k] = r[k]+(next/rr)*p[k] }
            rr = next
        }
        let average = x.reduce(0,+)/Double(count)
        let psi = x.map { Float($0-average) }
        var residual = 0.0
        for j in 0..<h { for i in 0..<w {
            let k = j*w+i
            let du = Double(psi[(k+w)%count]-psi[k])/dy-Double(u[j*(w+1)+i])
            let dv = -Double(psi[j*w+(i+1)%w]-psi[k])/dx-Double(v[k])
            residual += du*du+dv*dv
        } }
        return Self(psi:psi,error:sqrt(residual/energy))
    }
}

// Fluid Lab F5: one running physical experiment on the GPU, its canvas and its read-back samples. The Renderer keeps at
// most one of its command buffers in flight, so CPU writes (reset) and reads (samples) only happen while it is idle.

@MainActor
final class PhysicalLabSession {
    let experiment: PhysicalExperiment
    let setup: PhysicalSetup
    let endTime: Double
    let solver: PhysicalFluid2D
    private let texture: MTLTexture
    private let display: MTLComputePipelineState
    private let canvas: MTLRenderPipelineState
    private let metal: MetalDevice
    var stream: MTLTexture?
    func install(_ solution: PeriodicStream) -> Bool {
        guard solution.validated else { return false }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:setup.nx,height:setup.ny,mipmapped:false)
        desc.storageMode = .shared; desc.usage = .shaderRead
        guard let image = metal.device.makeTexture(descriptor:desc) else { return false }
        solution.psi.withUnsafeBytes {
            image.replace(region:MTLRegionMake2D(0,0,setup.nx,setup.ny),mipmapLevel:0,
                          withBytes:$0.baseAddress!,bytesPerRow:4*setup.nx)
        }
        stream = image
        return true
    }
    /// GPU seconds spent on this run, measured from completed command buffers.
    private(set) var gpuSeconds = 0.0
    /// Next trace time index and the first step record not yet scanned.
    private var nextTraceIndex = 0, nextRecord = 0

    init?(metal: MetalDevice = .sharedInstance, lab: PhysicalLab) {
        self.metal = metal
        experiment = lab.experiment; setup = lab.setup; endTime = lab.endTime
        // Long runs keep every step's record (the cylinder's 12 T on 20 cells per D needs about 18 000).
        guard let solver = PhysicalFluid2D(metal: metal, setup: setup, historyCapacity: 32768) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: setup.nx, height: setup.ny, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .private
        guard let texture = metal.device.makeTexture(descriptor: descriptor),
              let display = try? metal.createComputePipeline(computeFunctionName: "physicalDisplay"),
              let canvas = try? metal.createRenderPipeline(vertexFunctionName: "physicalCanvasVertex",
                                                          fragmentFunctionName: "physicalCanvasFragment", pixelFormat: .bgra8Unorm)
        else { return nil }
        self.solver = solver; self.texture = texture; self.display = display; self.canvas = canvas
    }

    /// Width ÷ height of the canvas: the domain's, times the copies drawn along a periodic channel.
    var aspect: Double { setup.lx / setup.ly * Double(Self.style(for: experiment).w) }

    func encodeReset(command: MTLCommandBuffer) {
        gpuSeconds = 0; nextTraceIndex = 0; nextRecord = 0
        solver.encodeReset(command: command, endTime: endTime)
    }
    func encodeSteps(command: MTLCommandBuffer, count: Int) { solver.encodeStep(command: command, count: count) }
    func addGPUTime(_ seconds: Double) { gpuSeconds += max(0, seconds) }

    /// Draws the field into `viewport` of `destination`: vorticity for the swirl and the cylinder, speed for the channel.
    func encodeCanvas(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport) {
        if let encoder = command.makeComputeCommandEncoder() {
            encoder.setComputePipelineState(display)
            encoder.setBuffer(solver.params, offset: 0, index: 0); encoder.setBuffer(solver.u, offset: 0, index: 1)
            encoder.setBuffer(solver.v, offset: 0, index: 2); encoder.setBuffer(solver.solid, offset: 0, index: 3)
            encoder.setTexture(texture, index: 0)
            encoder.dispatchThreadgroups(MTLSize(width: (setup.nx + 15) / 16, height: (setup.ny + 15) / 16, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(canvas)
        var style = Self.style(for: experiment)
        if stream != nil { style.x = -1 }
        encoder.setFragmentTexture(stream ?? texture, index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&style, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
    }
    /// Fixed display scales: the swirl's initial peak vorticity 2 T⁻¹, the channel's steady centre speed 1 L/T, and
    /// 40 T⁻¹ (4 U/D) for the cylinder wake.
    nonisolated static func style(for experiment: PhysicalExperiment) -> SIMD4<Float> {
        switch experiment {
        case .taylorGreen: return SIMD4(0, 2, 1, 1)
        // The channel is periodic along the flow, so 12 copies of its 0.25 × 1 cell show an exact 3 × 1 stretch.
        case .channel: return SIMD4(1, 1, 1, 12)
        case .cylinder: return SIMD4(0, 40, 1.5, 1)
        case .shear: return SIMD4(0,30,1,1)
        case .couette: return SIMD4(1,1,1,1)
        case .oseen: return SIMD4(0,1.6,1,1)
        case .cavity: return SIMD4(0,6,1,1)
        }
    }
    nonisolated static func scaleDescription(_ experiment: PhysicalExperiment) -> String {
        switch experiment {
        case .taylorGreen: return "Colour: vorticity ω, blue clockwise to orange anticlockwise, full colour at ±2 T⁻¹."
        case .channel: return "Colour: speed |u|, dark to yellow, full yellow at 1 L/T (the steady centre speed). The flow runs left to right; the periodic channel is drawn 3 L long."
        case .cylinder: return "Colour: vorticity ω, blue clockwise to orange anticlockwise, full colour at ±40 T⁻¹; the cylinder is grey. Inflow on the left."
        case .shear, .oseen: return "Vorticity: blue clockwise, orange anticlockwise, full colour at ±\(experiment == .shear ? "30" : "1.6") T⁻¹."
        case .couette: return "Speed: dark at rest to yellow at 1 L/T."
        case .cavity: return "Signed vorticity: blue clockwise, orange anticlockwise. Colour saturates at ±6 T⁻¹. Coordinates start at the bottom left."
        }
    }

    /// Fixed MAC faces away from inlet, outlet and cylinder in all offered presets.
    /// Called only at the existing idle sampling point; no field copy or GPU wait.
    private func faceViscosity() -> SIMD2<Float> {
        let nx = setup.nx, i = nx / 2
        let u = solver.u.contents().assumingMemoryBound(to: Float.self)
        let v = solver.v.contents().assumingMemoryBound(to: Float.self)
        let dx = Float(setup.dx), dy = Float(setup.dy)
        func viscous(_ a: UnsafePointer<Float>, _ k: Int, _ stride: Int, _ south: Float) -> Float {
            let xx = (a[k+1] - 2*a[k] + a[k-1]) / (dx*dx)
            let yy = (a[k+stride] - 2*a[k] + south) / (dy*dy)
            return Float(setup.nu) * (xx + yy)
        }
        let south = setup.y == .periodic ? u[(setup.ny-1)*(nx+1)+i] : -u[i]
        return SIMD2(viscous(u, i, nx+1, south), viscous(v, nx+i, nx, v[i]))
    }

    private func sampleCavity(_ sample: inout PhysicalSample) {
        let n = setup.nx
        let u = solver.u.contents().assumingMemoryBound(to:Float.self)
        let v = solver.v.contents().assumingMemoryBound(to:Float.self)
        sample.profile = (0..<n).map { Double(u[$0*(n+1)+n/2]) }
        sample.verticalVelocity = (0..<n).map { Double(v[n*n/2+$0]) }
        // Integrate up each column; recover the local 3×3 stencil only at
        // the minimum, including the mixed derivative for a tilted vortex.
        var column = [Double](repeating:0,count:n+1)
        var minimum = 0.0, x = 0, y = 0
        for j in 1..<n {
            for i in 1..<n {
                column[i] += Double(u[(j-1)*(n+1)+i])*setup.dy
                if column[i] < minimum { minimum = column[i]; x = i; y = j }
            }
        }
        guard minimum < -1e-8 else { return }
        func psi(_ i: Int, _ j: Int) -> Double {
            (0..<j).reduce(0.0) { $0+Double(u[$1*(n+1)+i])*setup.dy }
        }
        let east = psi(x+1,y), west = psi(x-1,y), north = psi(x,y+1), south = psi(x,y-1)
        let xx = east+west-2*minimum, yy = north+south-2*minimum
        let xy = (psi(x+1,y+1)-psi(x-1,y+1)-psi(x+1,y-1)+psi(x-1,y-1))/4
        let det = xx*yy-xy*xy
        guard xx>0, det>0 else { return }
        let dx = (xy*(north-south)-yy*(east-west))/(2*det)
        let dy = (xy*(east-west)-xx*(north-south))/(2*det)
        guard max(abs(dx),abs(dy))<1 else { return }
        sample.vortexCentre = SIMD2(Double(x)+dx,Double(y)+dy)/Double(n)
    }

    /// Reads the latest record and the fields. Call only when no command buffer of this session is in flight.
    func sample() -> PhysicalSample {
        let state = solver.state, record = solver.latest, cg = solver.solver
        var s = PhysicalSample()
        s.faceViscosity = faceViscosity()
        s.time = Double(state.time); s.dt = Double(record.dt); s.steps = Int(state.step)
        s.energy = Double(record.energy); s.initialEnergy = Double(solver.record(step: 0).energy)
        s.divergenceRMS = Double(record.divergenceRMS)
        s.iterationsPerSolve = Double(cg.totalIterations) / Double(max(1, cg.solves)); s.unconverged = Int(cg.unconverged)
        s.inletFlux = Double(record.inletFlux); s.outletFlux = Double(record.outletFlux); s.probeV = Double(record.probeV)
        if experiment == .shear { s.inletFlux = 0 }
        if experiment == .oseen {
            let n = setup.nx, h = setup.dx
            let u = solver.u.contents().assumingMemoryBound(to:Float.self)
            let v = solver.v.contents().assumingMemoryBound(to:Float.self)
            var bins = [Double](repeating:0,count:n/4), counts = bins
            for j in n/4..<3*n/4 { for i in n/4..<3*n/4 {
                let x = (Double(i)+0.5)*h-4, y = (Double(j)+0.5)*h-4
                let r = hypot(x,y), k = Int(r/h)
                guard k < bins.count else { continue }
                let a = j*(n+1)+i, b = j*n+i
                bins[k] += (x*Double(v[b]+v[b+n])-y*Double(u[a]+u[a+1]))/(2*r)
                counts[k] += 1
            } }
            s.profile = zip(bins,counts).map { $0/$1 }
        }
        if experiment == .channel || experiment == .couette {
            let u = solver.u.contents().assumingMemoryBound(to: Float.self)
            s.profile = (0..<setup.ny).map { Double(u[$0 * (setup.nx + 1)]) }
        }
        s.finished = state.finished != 0 || Double(state.time) >= endTime * (1 - 1e-6)
        s.halt = solver.haltDescription
        if experiment == .cavity {
            sampleCavity(&s)
            s.finished = Double(state.time) >= endTime
            if s.unconverged > 0 || !s.divergenceRMS.isFinite || s.divergenceRMS >= 1e-4 {
                s.halt = "Stopped: cavity projection failed its accuracy check."
            }
        }
        s.wallSeconds = gpuSeconds
        // Scan every new step record (the history holds 32 768, more than any verified run) for trace times crossed.
        let initial = max(1e-30, Double(solver.record(step: 0).energy))
        let interval = endTime / Double(PhysicalLab.historyLimit)
        let last = Int(state.step)
        if nextRecord <= last {
            for k in max(nextRecord, last - solver.historyCapacity + 1)...last {
                let r = solver.record(step: k)
                while nextTraceIndex <= PhysicalLab.historyLimit, Double(r.time) >= Double(nextTraceIndex) * interval * (1 - 1e-6) {
                    s.trace.append(PhysicalTracePoint(time: Double(r.time), energyRatio: Double(r.energy) / initial, probeV: Double(r.probeV), transverse: experiment == .shear ? Double(r.inletFlux) : 0, dt: Double(r.dt)))
                    nextTraceIndex += 1
                }
            }
            nextRecord = last + 1
        }
        return s
    }
}
