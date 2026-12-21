import Metal
import simd
import Foundation

/// Bright-pass and horizontal blur share a dispatch. Both intermediate
/// surfaces are linear light and never bound as solver inputs.
@MainActor
final class InkBloom {
    let horizontal, vertical: MTLTexture
    let pipeline: MTLComputePipelineState
    init?(metal: MetalDevice, width: Int, height: Int, divisor: Int) {
        guard divisor == 2 || divisor == 4 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,
            width:(width+divisor-1)/divisor,height:(height+divisor-1)/divisor,mipmapped:false)
        d.usage = [.shaderRead,.shaderWrite]; d.storageMode = .private
        guard let h = metal.device.makeTexture(descriptor:d), let v = metal.device.makeTexture(descriptor:d),
              let pipeline = try? metal.createComputePipeline(computeFunctionName:"blurInks") else { return nil }
        horizontal = h; vertical = v; self.pipeline = pipeline
    }
    func encode(_ command: MTLCommandBuffer, source: MTLTexture, exposure: Float) -> MTLTexture {
        for axis in 0...1 {
            let e = command.makeComputeCommandEncoder()!
            var cfg = SIMD2(Float(axis),exposure)
            e.setComputePipelineState(pipeline)
            e.setTexture(axis == 0 ? source : horizontal,index:0)
            e.setTexture(axis == 0 ? horizontal : vertical,index:1)
            e.setBytes(&cfg,length:8,index:0)
            e.dispatchThreads(.init(width:vertical.width,height:vertical.height,depth:1),threadsPerThreadgroup:.init(width:16,height:16,depth:1))
            e.endEncoding()
        }
        return vertical
    }
}

struct ContourSample: Sendable {
    let peak: Float
    let truncated: Bool
    let segments: [SIMD4<Float>]
    let levels: [Float]

    /// Join equal edge crossings within a level, never through a junction.
    func labels(size: SIMD2<Float>, grid: SIMD2<Float>) -> [(SIMD2<Float>,Float)] {
        var links: [SIMD3<Float>:[Int]] = [:]
        func end(_ i: Int) -> SIMD3<Float> {
            let p = segments[i/2]
            return i%2 == 0 ? .init(p.x,p.y,levels[i/2]) : .init(p.z,p.w,levels[i/2])
        }
        for i in 0..<2*segments.count { links[end(i),default:[]].append(i) }
        var visited = Set<Int>(), result: [(SIMD2<Float>,Float)] = []
        let starts = (0..<2*segments.count).sorted { a,b in
            let p = end(a), q = end(b)
            let da = links[p]!.count, db = links[q]!.count
            if da != db { return da < db }
            if p.z != q.z { return p.z < q.z }
            return p.y == q.y ? p.x < q.x : p.y < q.y
        }
        for start in starts where !visited.contains(start/2) {
            var i = start, distance: Float = 0
            while visited.insert(i/2).inserted {
                let p = end(i), q = end(i^1)
                let a = SIMD2(p.x,p.y)/grid*size, b = SIMD2(q.x,q.y)/grid*size
                distance += simd_distance(a,b)
                if distance >= 80 {
                    result.append((b/size,p.z)); distance = -100
                }
                guard let pair = links[q], pair.count == 2 else { break }
                i = pair[0] == (i^1) ? pair[1] : pair[0]
            }
        }
        return result
    }
}

@MainActor
final class ScientificRenderer {
    private let maximum, segments: MTLComputePipelineState
    private let display, dye: MTLRenderPipelineState
    private let scratch: MTLBuffer
    private let summary, detail: LabReadback<ContourSample>
    var summaryInFlight: Int { summary.inFlightCount }
    private static let bytes = 16 + 8192*32
    init?(metal: MetalDevice) {
        guard let maximum = try? metal.createComputePipeline(computeFunctionName: "scienceMaximum"),
              let segments = try? metal.createComputePipeline(computeFunctionName: "scienceSegments"),
              let display = try? metal.createRenderPipeline(vertexFunctionName: "vertexShader", fragmentFunctionName: "scienceDisplay", pixelFormat: .bgra8Unorm),
              let dye = try? metal.createRenderPipeline(vertexFunctionName: "vertexShader", fragmentFunctionName: "scienceDye", pixelFormat: .bgra8Unorm),
              let scratch = metal.device.makeBuffer(length: Self.bytes,options: .storageModePrivate),
              let summary = LabReadback<ContourSample>(metal: metal,bytesPerSlot: 16,label: "Scale"),
              let detail = LabReadback<ContourSample>(metal: metal,bytesPerSlot: Self.bytes,label: "Paused contours") else { return nil }
        self.maximum = maximum; self.segments = segments; self.display = display
        self.dye = dye
        self.scratch = scratch; self.summary = summary; self.detail = detail
    }
    func encode(command: MTLCommandBuffer, simulation: FluidSimulation, statistics: MTLBuffer,
                destination: MTLTexture, viewport: MTLViewport, index: Int, scale: ScientificScale,
                contours: Bool, paused: Bool, trace: ((MTLComputeCommandEncoder) -> Void)? = nil,
                lines: ((MTLRenderCommandEncoder) -> Void)? = nil,
                deliver: (@MainActor (ContourSample?) -> Void)?) {
        let t = simulation.field(DisplayField(rawValue: index) ?? .velocity)
        var cfg = SIMD4(Float(index),scale.fixed,contours ? Float(scale.spacing > 0 ? 32 : scale.count) : 0,scale.spacing)
        let collect = paused && contours && deliver != nil
        let sharedDye = index == 0 && !collect
        let source = sharedDye ? statistics : scratch
        let base = sharedDye ? 16 : 0
        if !sharedDye {
            let clear = command.makeBlitCommandEncoder()!
            clear.fill(buffer: scratch,range: 0..<16,value: 0); clear.endEncoding()
        }
        for (pass,pipeline) in (collect ? [maximum,segments] : [maximum]).enumerated() {
            if sharedDye && trace == nil { break }
            // Both dispatches only read the solver and write disjoint buffers.
            // Segment extraction starts in a later encoder after the maximum.
            let e = command.makeComputeCommandEncoder(dispatchType: .concurrent)!
            if pass == 0 { trace?(e) }
            if sharedDye { e.endEncoding(); break }
            e.setComputePipelineState(pipeline); e.setTexture(t,index: 0)
            e.setBuffer(statistics,offset: 0,index: 0); e.setBytes(&cfg,length: 16,index: 1)
            e.setBuffer(scratch,offset: 0,index: 2)
            e.dispatchThreads(.init(width:t.width,height:t.height,depth:1),threadsPerThreadgroup:.init(width:16,height:16,depth:1))
            e.endEncoding()
        }
        let e = FieldVisualization.encoder(command: command,destination: destination,viewport: viewport,load: .clear)
        e.setRenderPipelineState(index == 0 ? dye : display); e.setVertexBuffer(simulation.vertices,offset: 0,index: 0)
        e.setFragmentTexture(t,index: 0); e.setFragmentBuffer(statistics,offset: 0,index: 0)
        e.setFragmentBytes(&cfg,length: 16,index: 1); e.setFragmentBuffer(source,offset: base,index: 2)
        e.drawIndexedPrimitives(type: .triangle,indexCount: 6,indexType: .uint16,indexBuffer: simulation.indices,indexBufferOffset: 0)
        lines?(e)
        e.endEncoding()
        guard let deliver else { return }
        let reader = collect ? detail : summary
        let ok = reader.encode(command: command,write: { buffer,offset in
            let b = command.makeBlitCommandEncoder()!
            b.copy(from: source,sourceOffset: base,to: buffer,destinationOffset: offset,size: reader.bytesPerSlot)
            b.endEncoding()
        },decode: { bytes in
            let peak = bytes.values(Float.self,count:1)[0]
            guard peak.isFinite else { return nil }
            let n = Int(bytes.values(UInt32.self,at:4,count:1)[0])
            let data = bytes.values(SIMD4<Float>.self,at:16,count:2*min(8192,n))
            let ids = stride(from:0,to:data.count,by:2)
            return ContourSample(peak:peak,truncated:n>8192,segments:ids.map { data[$0] },levels:ids.map { data[$0+1].x })
        }, deliver:deliver)
        if !ok { Task { @MainActor in deliver(nil) } }
    }
}

/// GPU ABI: matches ProbeGlyph in Shaders.metal (48-byte stride, 8-byte alignment).
/// kind: 0 live wheel, 1 velocity arrow, 2 pinned wheel, 3 sampling or edge ring.
/// Sizes are view points; `direction` is a unit vector with +y down on screen.
struct ProbeGlyph: Equatable {
    var centre: SIMD2<Float>
    var direction: SIMD2<Float>
    var length: Float
    var radius: Float
    var phase: Float
    var spin: Float
    var kind: UInt32
    var alpha: Float
    var padding = SIMD2<Float>.zero
}

@MainActor
final class FieldVisualization {
    let metal: MetalDevice
    let statistics: MTLBuffer
    private var partials: MTLBuffer
    private var partialCapacity = 1
    private let reduceFields: MTLComputePipelineState
    private let reduceStatistics: MTLComputePipelineState
    private let fieldPipeline: MTLRenderPipelineState
    private var outlineBuffers: [ExperimentID: (buffer: MTLBuffer, count: Int)] = [:]
    private let outlinePipeline: MTLRenderPipelineState
    private let arrowPipeline: MTLRenderPipelineState
    private let probePipeline: MTLRenderPipelineState
    init?(sharing source: FieldVisualization, cells: Int) {
        let capacity = (cells + 255) / 256
        guard let statistics = source.metal.device.makeBuffer(length: 32, options: .storageModePrivate),
              let partials = source.metal.device.makeBuffer(length: capacity * 32, options: .storageModePrivate) else { return nil }
        self.statistics = statistics
        self.partials = partials
        partialCapacity = capacity
        metal = source.metal
        reduceFields = source.reduceFields
        reduceStatistics = source.reduceStatistics
        fieldPipeline = source.fieldPipeline
        outlinePipeline = source.outlinePipeline
        arrowPipeline = source.arrowPipeline
        probePipeline = source.probePipeline
    }
    init(metal: MetalDevice = .sharedInstance) {
        self.metal = metal
        // First float4 is unchanged for probes/comparison. The second holds
        // the optional quantitative dye maximum and three zero words.
        statistics = metal.device.makeBuffer(length: 32, options: .storageModePrivate)!
        partials = metal.device.makeBuffer(length: 32, options: .storageModePrivate)!
        func compute(_ name: String) -> MTLComputePipelineState {
            do { return try metal.createComputePipeline(computeFunctionName: name) }
            catch { fatalError("Metal compute pipeline initialization failed (function: \(name)): \(error)") }
        }
        reduceFields = compute("reduceFieldTiles"); reduceStatistics = compute("reduceFieldStatistics")
        do {
            fieldPipeline = try metal.createRenderPipeline(vertexFunctionName: "vertexShader", fragmentFunctionName: "displayField", pixelFormat: .bgra8Unorm)
            outlinePipeline = try metal.createRenderPipeline(vertexFunctionName: "startingOutlineVertex",
                fragmentFunctionName: "startingOutlineFragment", pixelFormat: .bgra8Unorm, blending: true)
            arrowPipeline = try metal.createRenderPipeline(vertexFunctionName: "arrowVertex", fragmentFunctionName: "arrowFragment", pixelFormat: .bgra8Unorm, blending: true)
            probePipeline = try metal.createRenderPipeline(vertexFunctionName: "probeGlyphVertex", fragmentFunctionName: "probeGlyphFragment", pixelFormat: .bgra8Unorm, blending: true)
        } catch { fatalError("Field visualization pipeline initialization failed: \(error)") }
    }
    func encodeStatistics(command: MTLCommandBuffer, simulation: FluidSimulation, includeDye: Bool = false) {
        let groups = (simulation.width * simulation.height + 255) / 256
        if groups > partialCapacity {
            partialCapacity = groups
            partials = metal.device.makeBuffer(length: groups * 32, options: .storageModePrivate)!
        }
        let encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(reduceFields)
        encoder.setTexture(simulation.pressure.ping, index: 0)
        encoder.setTexture(simulation.velocity.ping, index: 1)
        encoder.setTexture(simulation.finalCurl.ping, index: 2)
        encoder.setTexture(includeDye ? simulation.density.ping : nil, index: 3)
        encoder.setBuffer(partials, offset: 0, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        encoder.setComputePipelineState(reduceStatistics)
        var counts = SIMD2<UInt32>(UInt32(groups), UInt32(simulation.width * simulation.height))
        encoder.setBuffer(statistics, offset: 0, index: 1)
        encoder.setBytes(&counts, length: 8, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        encoder.endEncoding()
    }
    static func encoder(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport, load: MTLLoadAction) -> MTLRenderCommandEncoder {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setViewport(viewport)
        let x = max(0, Int(viewport.originX)), y = max(0, Int(viewport.originY))
        encoder.setScissorRect(MTLScissorRect(x: x, y: y, width: max(1, min(destination.width - x, Int(viewport.width))), height: max(1, min(destination.height - y, Int(viewport.height)))))
        return encoder
    }
    /// `scaleLocks` holds fixed speed and curl extents; zero keeps the adaptive (Auto) scale.
    /// `style` and `lic` are presentation only. `contourExtent` > 0 draws signed curl contours at
    /// ±25/50/75% of that locked range.
    func encodeField(command: MTLCommandBuffer, simulation: FluidSimulation, destination: MTLTexture, viewport: MTLViewport, field: DisplayField,
                     scaleLocks: SIMD2<Float> = .zero, style: DisplayStyle = .plain, lic: MTLTexture? = nil, contourExtent: Float = 0) {
        encodeStatistics(command: command, simulation: simulation)
        let encoder = Self.encoder(command: command, destination: destination, viewport: viewport, load: .clear)
        encoder.setRenderPipelineState(fieldPipeline)
        encoder.setVertexBuffer(simulation.vertices, offset: 0, index: 0)
        encoder.setFragmentTexture(simulation.field(field), index: 0)
        encoder.setFragmentTexture(simulation.finalCurl.ping, index: 1)
        let engraved = style == .engraved && lic != nil
        encoder.setFragmentTexture(engraved ? lic : simulation.field(field), index: 2)
        encoder.setFragmentBuffer(statistics, offset: 0, index: 0)
        var choice = UInt32(field.rawValue)
        encoder.setFragmentBytes(&choice, length: 4, index: 1)
        let shownStyle: DisplayStyle = style == .ink ? .ink : (engraved ? .engraved : .plain)
        var uniforms = SIMD4<Float>(scaleLocks.x.isFinite ? max(0, scaleLocks.x) : 0, scaleLocks.y.isFinite ? max(0, scaleLocks.y) : 0,
                                    Float(shownStyle.rawValue), contourExtent.isFinite ? max(0, contourExtent) : 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: simulation.indices, indexBufferOffset: 0)
        encoder.endEncoding()
    }
    /// Fluid Lab D3: one captured stage with the common scale of its group. Reads only the trace texture.
    func encodeProjectionStage(command: MTLCommandBuffer, texture: MTLTexture, destination: MTLTexture, viewport: MTLViewport,
                               display: ProjectionDisplay, diagnostics d: ProjectionDiagnostics, iterationIndex: Int,
                               vertices: MTLBuffer, indices: MTLBuffer) {
        let floor: Float = 1e-6
        var choice: UInt32, stats = SIMD4<Float>(0, 1, 1, 1), uniforms = SIMD4<Float>.zero
        switch display {
        case .dye: choice = 0
        case .velocity: choice = 2; uniforms.x = max(floor, Float(d.velocityExtent))
        case .divergence: choice = 3; uniforms.y = max(floor, Float(d.divergenceExtent))
        case .pressure:
            choice = 1
            stats = SIMD4(Float(d.pressure[iterationIndex].all.mean), 1, 1, max(floor, Float(d.pressureExtent)))
        }
        let encoder = Self.encoder(command: command, destination: destination, viewport: viewport, load: .clear)
        encoder.setRenderPipelineState(fieldPipeline)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        for index in 0..<3 { encoder.setFragmentTexture(texture, index: index) }
        encoder.setFragmentBytes(&stats, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentBytes(&choice, length: 4, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: indices, indexBufferOffset: 0)
        encoder.endEncoding()
    }
    func encodePresentation(command: MTLCommandBuffer, simulation: FluidSimulation, destination: MTLTexture,
                            viewport: MTLViewport, pointSize: SIMD2<Float>, mode: SimulationMode,
                            field: DisplayField, options: DisplayOptions, showsStartingOutline: Bool = false,
                            scaleLocks: SIMD2<Float> = .zero, probeGlyphs: [ProbeGlyph] = [],
                            style: DisplayStyle = .plain, lic: MTLTexture? = nil, contourExtent: Float = 0,
                            quantitative: (() -> Void)? = nil, labOverlay: (() -> Void)? = nil) {
        if let quantitative {
            encodeStatistics(command: command, simulation: simulation, includeDye: field == .density)
            quantitative()
        } else {
            encodeField(command: command, simulation: simulation, destination: destination, viewport: viewport, field: field,
                        scaleLocks: scaleLocks, style: style, lic: lic, contourExtent: contourExtent)
        }
        if showsStartingOutline, let lesson = mode.experiment, lesson.supportsStartingOutline, field == .density {
            encodeStartingOutline(command: command, destination: destination, viewport: viewport,
                                  pointSize: pointSize, lesson: lesson)
        }
        if options.particles {
            simulation.particles.encodeDisplay(command: command, destination: destination, viewport: viewport,
                                               pointSize: pointSize, trails: options.trails, sparse: mode.experiment == .advection)
        }
        if options.arrows || field == .velocity {
            encodeArrows(command: command, simulation: simulation, destination: destination, viewport: viewport,
                         pointSize: pointSize, sparse: mode.experiment == .interactingVortices)
        }
        labOverlay?()
        if !probeGlyphs.isEmpty {
            encodeProbeGlyphs(command: command, destination: destination, viewport: viewport, pointSize: pointSize, glyphs: probeGlyphs)
        }
    }
    /// Draws the fixed-location probe wheel and arrow. Presentation only; never feeds measurements.
    func encodeProbeGlyphs(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport,
                           pointSize: SIMD2<Float>, glyphs: [ProbeGlyph]) {
        guard !glyphs.isEmpty else { return }
        let encoder = Self.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        encoder.setRenderPipelineState(probePipeline)
        var glyphs = glyphs
        encoder.setVertexBytes(&glyphs, length: MemoryLayout<ProbeGlyph>.stride * glyphs.count, index: 0)
        var size = pointSize
        encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: glyphs.count)
        encoder.endEncoding()
    }
    private func encodeStartingOutline(command: MTLCommandBuffer, destination: MTLTexture,
                                       viewport: MTLViewport, pointSize: SIMD2<Float>, lesson: ExperimentID) {
        if outlineBuffers[lesson] == nil {
            let segments = ExperimentRecipes.startingOutline(lesson)
            let buffer = segments.withUnsafeBytes { bytes in
                bytes.baseAddress.flatMap { metal.device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
            }
            guard let buffer else { return }
            buffer.label = "Step-zero dye contour: \(lesson.title)"
            outlineBuffers[lesson] = (buffer, segments.count)
        }
        guard let outline = outlineBuffers[lesson] else { return }
        let encoder = Self.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        encoder.setRenderPipelineState(outlinePipeline)
        encoder.setVertexBuffer(outline.buffer, offset: 0, index: 0)
        var size = pointSize
        encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: outline.count)
        encoder.endEncoding()
    }

    func encodeArrows(command: MTLCommandBuffer, simulation: FluidSimulation, destination: MTLTexture, viewport: MTLViewport, pointSize: SIMD2<Float>, sparse: Bool = false) {
        let spacing: Float = sparse ? 64 : 32
        let maximum = sparse ? 8 : 32
        let columns = max(1, min(maximum, Int(pointSize.x / spacing)))
        let rows = max(1, min(maximum, Int(pointSize.y / spacing)))
        var parameters = SIMD4<Float>(pointSize.x, pointSize.y, Float(columns), Float(rows))
        let encoder = Self.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        encoder.setRenderPipelineState(arrowPipeline)
        encoder.setVertexTexture(simulation.velocity.ping, index: 0)
        encoder.setVertexBytes(&parameters, length: 16, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: columns * rows)
        encoder.endEncoding()
    }
}
