import Metal

/// Optional passive slab. Reuse the solver's exact dye passes, never its
/// vector force pass. A refused allocation leaves the solver untouched.
@MainActor
final class InkPair {
    private(set) var ping, pong: MTLTexture
    private let moments: MTLComputePipelineState
    private let readback: LabReadback<InkTotals>
    var inFlight: Int { readback.inFlightCount }
    let display: MTLRenderPipelineState
    private(set) var glow: InkBloom?
    func configureBloom(_ divisor: Int, metal: MetalDevice) -> Bool {
        glow = divisor == 0 ? nil : InkBloom(metal:metal,width:ping.width,height:ping.height,divisor:divisor)
        return divisor == 0 || glow != nil
    }
    func present(_ command: MTLCommandBuffer, simulation: FluidSimulation, destination: MTLTexture,
                 viewport: MTLViewport, view: Int, exposure: Float) {
        let blurred = view == 0 ? glow?.encode(command,source:ping,exposure:exposure) : nil
        let e = FieldVisualization.encoder(command:command,destination:destination,viewport:viewport,load:.clear)
        var settings = SIMD4<Float>(Float(view),exposure,blurred == nil ? 0 : 1,0)
        e.setRenderPipelineState(display)
        e.setVertexBuffer(simulation.vertices,offset:0,index:0)
        e.setFragmentTexture(ping,index:0); e.setFragmentTexture(blurred ?? ping,index:1)
        e.setFragmentBytes(&settings,length:16,index:0)
        e.drawIndexedPrimitives(type:.triangle,indexCount:6,indexType:.uint16,indexBuffer:simulation.indices,indexBufferOffset:0)
        e.endEncoding()
    }
    private static let groups = 64
    init?(metal: MetalDevice, geometry: GridGeometry2D) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rg16Float,width:geometry.width,height:geometry.height,mipmapped:false)
        d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
        guard let ping = metal.device.makeTexture(descriptor:d), let pong = metal.device.makeTexture(descriptor:d),
              let moments = try? metal.createComputePipeline(computeFunctionName:"inkTotals"),
              let display = try? metal.createRenderPipeline(vertexFunctionName:"vertexShader",fragmentFunctionName:"inkDisplay",pixelFormat:.bgra8Unorm),
              let readback = LabReadback<InkTotals>(metal:metal,bytesPerSlot:Self.groups*16,label:"Two inks") else { return nil }
        self.ping = ping; self.pong = pong; self.moments = moments; self.readback = readback; self.display = display
    }
    func clear(_ command: MTLCommandBuffer) {
        Slab.clearInitialFields([ping,pong],commandBuffer:command)
    }
    func advect(_ command: MTLCommandBuffer, simulation: FluidSimulation, data: StaticData) {
        simulation.pass("advect",command:command,data:data,sources:[simulation.velocity.ping,ping],destination:pong)
        swap(&ping,&pong)
    }
    func deposit(_ command: MTLCommandBuffer, simulation: FluidSimulation, data: StaticData, channel: Int) {
        var copy = data
        if channel == 1 { copy.impulseScalar = .init(0,data.impulseScalar.x) }
        simulation.pass("applyForceScalar",command:command,data:copy,sources:[ping],destination:pong)
        swap(&ping,&pong)
    }
    func ribbons(_ command: MTLCommandBuffer, simulation: FluidSimulation) {
        clear(command)
        let size = simulation.geometry.size
        var data = simulation.uniform(tuning:.init())
        let width = max(0.5,min(size.x,size.y)*0.018)
        for channel in 0...1 {
            let y = size.y * (channel == 0 ? 0.38 : 0.62)
            let points = (0..<30).map { FluidContact(position:.init(size.x*(0.15+Float($0)*0.7/29),y),impulse:.zero) }
            for batch in Renderer.contactBatches(points) {
                Renderer.writeContacts(batch,tuning:.init(),radius:width*width,to:&data)
                data.impulseScalar = .init(0.75,0)
                deposit(command,simulation:simulation,data:data,channel:channel)
            }
        }
    }
    func measure(_ command: MTLCommandBuffer, deliver: @escaping @MainActor (InkTotals?) -> Void) {
        let groups = Self.groups
        let encoded = readback.encode(command:command,write: { buffer,offset in
            let e = command.makeComputeCommandEncoder()!
            e.setComputePipelineState(moments); e.setTexture(ping,index:0); e.setBuffer(buffer,offset:offset,index:0)
            e.dispatchThreadgroups(.init(width:groups,height:1,depth:1),threadsPerThreadgroup:.init(width:256,height:1,depth:1))
            e.endEncoding()
        },decode: { bytes in
            let t = bytes.values(SIMD4<Float>.self,count:groups).reduce(SIMD4<Double>.zero) { $0+SIMD4<Double>($1) }
            guard t.x.isFinite,t.y.isFinite,t.z.isFinite else { return nil }
            return InkTotals(a:t.x,b:t.y,shared:t.z)
        },deliver:deliver)
        if !encoded { Task { @MainActor in deliver(nil) } }
    }
}
import simd

/// Production GPU evolution shared by the view renderer and offscreen regression harness.
/// All resource mutation is serialized by the caller. No drawable or wall clock is used here.
@MainActor
final class FluidSimulation {
    static let vertexData: [VertexData] = [
        VertexData(position: [-1, -1], texCoord: [0, 1]), VertexData(position: [1, -1], texCoord: [1, 1]),
        VertexData(position: [-1, 1], texCoord: [0, 0]), VertexData(position: [1, 1], texCoord: [1, 0])]
    static let indexData: [UInt16] = [2, 1, 0, 1, 2, 3]
    let metal: MetalDevice
    private(set) var width: Int
    private(set) var height: Int
    private(set) var velocity: Slab
    private(set) var density: Slab
    private(set) var divergence: Slab
    private(set) var confinementCurl: Slab
    private(set) var finalCurl: Slab
    private(set) var pressure: Slab
    private(set) var particles: ParticleSystem
    /// Passive tracers. Lessons create theirs at reset (the Stretching material grid and every lesson's seed marker);
    /// Free Play and the other lessons create them on first use (`ensureMaterialGrid`, `ensureSeedTracer`). Once
    /// created, a tracer advances once per accepted step after the pressure correction, shown or hidden.
    private(set) var materialGrid: MaterialGrid?
    private(set) var seedTracer: SeedTracer?
    var geometry: GridGeometry2D { GridGeometry2D(width: width, height: height)! }
    /// Lessons keep the original 64…192 lattice; Free Play centres one half the shorter side across.
    func materialLayout(for mode: SimulationMode) -> MaterialLatticeLayout {
        mode.experiment != nil ? .lesson : .centred(in: geometry)
    }
    private var stirring: [MTLTexture] = []
    let vertices: MTLBuffer
    let indices: MTLBuffer
    private var shaders: [String: RenderShader] = [:]
    var slabs: [Slab] { [velocity, density, divergence, confinementCurl, finalCurl, pressure] }
    var allTextures: [MTLTexture] { slabs.flatMap { [$0.ping!, $0.pong!] } }

    init?(replicating a: FluidSimulation) {
        metal = a.metal
        width = a.width
        height = a.height
        vertices = a.vertices
        indices = a.indices
        shaders = a.shaders
        guard let velocity = Slab(replicating: a.velocity), let density = Slab(replicating: a.density),
              let pressure = Slab(replicating: a.pressure), let divergence = Slab(replicating: a.divergence),
              let confinement = Slab(replicating: a.confinementCurl), let final = Slab(replicating: a.finalCurl),
              let particles = ParticleSystem(replicating: a.particles) else { return nil }
        self.velocity = velocity
        self.density = density
        self.pressure = pressure
        self.divergence = divergence
        confinementCurl = confinement
        finalCurl = final
        self.particles = particles
        if a.materialGrid != nil && ensureMaterialGrid(policy: nil) == nil { return nil }
        if a.seedTracer != nil && ensureSeedTracer(policy: nil) == nil { return nil }
    }

    func copyState(from a: FluidSimulation, blit: MTLBlitCommandEncoder) {
        for (source, target) in zip(a.allTextures, allTextures) { blit.copy(from: source, to: target) }
        func copy(_ source: MTLBuffer, _ target: MTLBuffer) {
            blit.copy(from: source, sourceOffset: 0, to: target, destinationOffset: 0, size: source.length)
        }
        particles.copyCursor(from: a.particles)
        copy(a.particles.positions, particles.positions)
        copy(a.particles.history, particles.history)
        if let source = a.materialGrid, let materialGrid {
            materialGrid.copyLayout(from: source)
            copy(source.nodes, materialGrid.nodes)
        }
        if let source = a.seedTracer, let seedTracer {
            copy(source.state, seedTracer.state)
            copy(source.history, seedTracer.history)
        }
    }

    init(width: Int, height: Int, metal: MetalDevice = .sharedInstance) {
        self.metal = metal; self.width = width; self.height = height
        particles = ParticleSystem(metal: metal)
        func slab(_ name: String, _ format: MTLPixelFormat = .rg16Float) -> Slab { Slab(width: width, height: height, format: format, name: name, metalDevice: metal) }
        velocity = slab("Velocity"); density = slab("Dye"); divergence = slab("Divergence")
        confinementCurl = slab("Confinement curl"); finalCurl = slab("Final curl")
        // Single precision: pressure reaches |p| ≈ 13 in the lessons, where half-precision spacing would dominate
        // the divergence left after the correction. Same 4 bytes per texel as the rg16Float slabs.
        pressure = slab("Pressure", Self.pressureFormat)
        vertices = metal.buffer(array: Self.vertexData, storageMode: .storageModeShared)
        indices = metal.buffer(array: Self.indexData, storageMode: .storageModeShared)
        for name in ["advect", "advectVelocity", "applyForceVector", "applyForceScalar", "vorticity", "vorticityConfinement", "divergence", "gradient", "resampleField", "scriptedForce"] {
            shaders[name] = RenderShader(fragmentShader: name, vertexShader: "vertexShader", pixelFormat: .rg16Float, metalDevice: metal)
        }
        for name in ["pressureRed", "pressureBlack", "resampleScalar"] {
            shaders[name] = RenderShader(fragmentShader: name, vertexShader: "vertexShader", pixelFormat: Self.pressureFormat, metalDevice: metal)
        }
    }
    /// The pressure slab's format (every other slab is rg16Float).
    nonisolated static let pressureFormat = MTLPixelFormat.r32Float
    func uniform(tuning: SimulationTuning) -> StaticData {
        let zeros: ContactTuple = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
        return StaticData(positions: zeros, impulses: zeros, impulseScalar: .zero,
                          offsets: [1 / Float(width), 1 / Float(height)], screenSize: [Float(width), Float(height)],
                          inkRadius: tuning.radius, tuning: [tuning.dyeRetention, tuning.swirl, tuning.velocityRetention, 0])
    }
    func pass(_ name: String, command: MTLCommandBuffer, data: StaticData, sources: [MTLTexture], destination: MTLTexture) {
        var data = data
        shaders[name]!.calculateWithCommandBuffer(buffer: command, indices: indices, count: 6, texture: destination) { encoder in
            encoder.setVertexBuffer(self.vertices, offset: 0, index: 0)
            for (index, source) in sources.enumerated() { encoder.setFragmentTexture(source, index: index) }
            encoder.setFragmentBytes(&data, length: MemoryLayout<StaticData>.stride, index: 0)
        }
    }
    private func seedTexture(_ values: [SIMD2<Float>]) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        let texture = metal.device.makeTexture(descriptor: descriptor)!
        let halves = values.flatMap { [Float16($0.x), Float16($0.y)] }
        halves.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        return texture
    }
    /// `seed` is the shared streamline/trail seed in grid units; nil uses the lesson default.
    func encodeReset(command: MTLCommandBuffer, mode: SimulationMode, adjustment: ExperimentAdjustment?, seed: SIMD2<Float>? = nil) {
        Slab.clearInitialFields(allTextures, commandBuffer: command)
        particles.encodeReset(command: command)
        let size = SIMD2<Float>(Float(width), Float(height))
        if mode == .experiment(.dyeStretching) {
            if materialGrid == nil { materialGrid = MaterialGrid(metal: metal) }
            materialGrid?.encodeReset(command: command, grid: size, layout: materialLayout(for: mode))
        }
        if let lesson = mode.experiment {
            if seedTracer == nil { seedTracer = SeedTracer(metal: metal) }
            seedTracer?.encodeReset(command: command, seed: (seed ?? PathLab.defaultSeed(for: lesson)) / size, step: 0)
        }
        stirring.removeAll()
        if let id = mode.experiment, let adjustment {
            precondition(width == ExperimentRecipes.gridSize && height == ExperimentRecipes.gridSize)
            let seed = ExperimentRecipes.seed(id, adjustment: adjustment)
            let velocitySeed = seedTexture(seed.velocity), dyeSeed = seedTexture(seed.dye)
            let blit = command.makeBlitCommandEncoder()!
            for target in [velocity.ping!, velocity.pong!] { blit.copy(from: velocitySeed, to: target) }
            for target in [density.ping!, density.pong!] { blit.copy(from: dyeSeed, to: target) }
            blit.endEncoding()
            if id == .dyeStretching {
                // Positive Gaussian psi rotates clockwise in downward-positive texture coordinates.
                stirring = zip(ExperimentRecipes.stirringCenters, [Float(1), -1]).map {
                    seedTexture(ExperimentRecipes.vortexTemplate(centers: [$0.0], signs: [$0.1], sigma: ExperimentRecipes.stirringSigma))
                }
            }
        }
        encodeFinalCurl(command: command, data: uniform(tuning: .lesson))
    }
    func encodeFinalCurl(command: MTLCommandBuffer, data: StaticData) {
        pass("vorticity", command: command, data: data, sources: [velocity.ping], destination: finalCurl.pong); finalCurl.swap()
    }
    /// Red-black over-relaxation sweeps per step (two passes each: the same 40 passes as the former 40 Jacobi iterations).
    static let pressureSweeps = 20
    /// Red or black passes per production step.
    static let pressurePasses = 2 * pressureSweeps
    /// `pressurePasses` alternates red and black passes starting with red; the production default is 40.
    /// `trace` (Fluid Lab D1) copies each stage into its own textures before the slab is reused; it
    /// never changes what the step computes.
    func encodeStep(command: MTLCommandBuffer, tuning: SimulationTuning, contacts: [FluidContact] = [], radius: Float? = nil,
                    mode: SimulationMode = .freePlay, adjustment: ExperimentAdjustment? = nil, step: Int,
                    pressurePasses: Int = FluidSimulation.pressurePasses, trace: ProjectionTrace? = nil,
                    local: OperatorTrace? = nil, inks: InkPair? = nil, channel: Int = 0) {
        var data = uniform(tuning: tuning)
        trace?.record(.start, from: velocity.ping, command: command)
        pass("advectVelocity", command: command, data: data, sources: [velocity.ping, velocity.ping], destination: velocity.pong); velocity.swap()
        pass("advect", command: command, data: data, sources: [velocity.ping, density.ping], destination: density.pong); density.swap()
        inks?.advect(command,simulation:self,data:data)
        trace?.record(.transportedVelocity, from: velocity.ping, command: command)
        // The swap leaves the previous corrected field in pong until forcing.
        local?.recordTransport(previous: velocity.pong, transported: velocity.ping, command: command)
        trace?.record(.transportedDye, from: density.ping, command: command)
        if mode == .freePlay {
            for batch in Renderer.contactBatches(contacts) {
                Renderer.writeContacts(batch, tuning: tuning, radius: radius ?? tuning.radius, to: &data)
                pass("applyForceVector", command: command, data: data, sources: [velocity.ping], destination: velocity.pong); velocity.swap()
                pass("applyForceScalar", command: command, data: data, sources: [density.ping], destination: density.pong); density.swap()
                inks?.deposit(command,simulation:self,data:data,channel:channel)
            }
        } else if mode == .experiment(.dyeStretching), step < 240 {
            data.impulseScalar.x = ExperimentRecipes.stirringAmplitude(step: step, adjustment: adjustment)
            pass("scriptedForce", command: command, data: data, sources: [velocity.ping, stirring[step / ExperimentRecipes.phaseLength]], destination: velocity.pong); velocity.swap()
        }
        trace?.record(.forced, from: velocity.ping, command: command)
        pass("vorticity", command: command, data: data, sources: [velocity.ping], destination: confinementCurl.pong); confinementCurl.swap()
        pass("vorticityConfinement", command: command, data: data, sources: [velocity.ping, confinementCurl.ping], destination: velocity.pong); velocity.swap()
        trace?.record(.confined, from: velocity.ping, command: command)
        pass("divergence", command: command, data: data, sources: [velocity.ping], destination: divergence.pong); divergence.swap()
        trace?.record(.divergence, from: divergence.ping, command: command)
        // Confinement swapped once; divergence only read velocity. Capture before gradient reuses pong.
        local?.recordProjection(forced: velocity.pong, confined: velocity.ping, divergence: divergence.ping, command: command)
        // Warm start: the pressure solve begins from the previous step's final pressure (zero after a reset).
        trace?.recordPressure(after: 0, from: pressure.ping, command: command)
        for index in 0..<max(0, pressurePasses) {
            pass(index.isMultiple(of: 2) ? "pressureRed" : "pressureBlack", command: command, data: data,
                 sources: [pressure.ping, divergence.ping], destination: pressure.pong); pressure.swap()
            trace?.recordPressure(after: index + 1, from: pressure.ping, command: command)
        }
        pass("gradient", command: command, data: data, sources: [pressure.ping, velocity.ping], destination: velocity.pong); velocity.swap()
        trace?.record(.corrected, from: velocity.ping, command: command)
        // Passive markers, the material grid and the seed trail move with the pressure-corrected
        // velocity, the most nearly divergence-free field of the step.
        // They share one concurrent encoder: each only reads that velocity and writes its own buffers, and on a small
        // grid the idle gaps between separate encoders cost more than the work in them.
        let tracers = command.makeComputeCommandEncoder(dispatchType: .concurrent)!
        tracers.label = "Tracer advance"
        particles.advance(in: tracers, velocity: velocity.ping)
        materialGrid?.advance(in: tracers, velocity: velocity.ping, step: step)
        seedTracer?.advance(in: tracers, velocity: velocity.ping)
        tracers.endEncoding()
        encodeFinalCurl(command: command, data: data)
    }
    /// Creates the material grid on first use. Nil when the policy refuses or the buffer cannot be allocated; then
    /// nothing changes. Encodes nothing: release it with `encodeReleaseMaterialGrid`.
    func ensureMaterialGrid(policy: VisionAllocationPolicy?) -> MaterialGrid? {
        if let materialGrid { return materialGrid }
        guard policy?.allow(.materialGrid) ?? true, let created = MaterialGrid(metal: metal) else { return nil }
        materialGrid = created
        return created
    }
    func ensureSeedTracer(policy: VisionAllocationPolicy?) -> SeedTracer? {
        if let seedTracer { return seedTracer }
        guard policy?.allow(.seedTracer) ?? true, let created = SeedTracer(metal: metal) else { return nil }
        seedTracer = created
        return created
    }
    /// Releases the lattice at its starting positions for `mode` at the current step. Writes only the node buffer.
    func encodeReleaseMaterialGrid(command: MTLCommandBuffer, mode: SimulationMode) -> MaterialLatticeLayout? {
        guard let materialGrid else { return nil }
        let layout = materialLayout(for: mode)
        materialGrid.encodeReset(command: command, grid: geometry.size, layout: layout)
        return layout
    }
    /// Releases the seed marker at `seed` (grid units) at `step`. Writes only the tracer buffers.
    func encodeReleaseSeed(command: MTLCommandBuffer, seed: SIMD2<Float>, step: Int) {
        seedTracer?.encodeReset(command: command, seed: geometry.normalized(seed), step: step)
    }
    func field(_ field: DisplayField) -> MTLTexture {
        switch field {
        case .density: return density.ping
        case .pressure: return pressure.ping
        case .velocity: return velocity.ping
        case .vorticity: return finalCurl.ping
        }
    }
    /// Keeps the fluid through a grid-size change. Tracers carry over, but their positions belong to the old grid: the
    /// caller releases them again on this grid (`encodeReleaseMaterialGrid`, `encodeReleaseSeed`).
    func encodeResample(from old: FluidSimulation, command: MTLCommandBuffer) {
        particles = old.particles; materialGrid = old.materialGrid; seedTracer = old.seedTracer
        for (index, pair) in zip(old.slabs, slabs).enumerated() {
            var scale = index == 0 ? SIMD2<Float>(Float(width) / Float(old.width), Float(height) / Float(old.height)) : SIMD2<Float>(repeating: 1)
            let shader = pair.1 === pressure ? shaders["resampleScalar"]! : shaders["resampleField"]!
            for target in [pair.1.ping!, pair.1.pong!] {
                shader.calculateWithCommandBuffer(buffer: command, indices: indices, count: 6, texture: target) { encoder in
                    encoder.setVertexBuffer(self.vertices, offset: 0, index: 0)
                    encoder.setFragmentTexture(pair.0.ping, index: 0)
                    encoder.setFragmentBytes(&scale, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
                }
            }
        }
        // The velocity scale changes with the grid; derive display curl again
        // even when a paused Free Play canvas is resized.
        encodeFinalCurl(command: command, data: uniform(tuning: .lesson))
    }
}
