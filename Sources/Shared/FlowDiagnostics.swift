import Metal
import simd

/// The ring holds CPU scalars only. The GPU returns partial sums plus the 32
/// boundary nodes of the chosen material cell, never an image of the field.
@MainActor
final class HistorySampler {
    nonisolated static let groups = 64
    nonisolated static let bytes = (2*groups+32)*16
    let pipeline: MTLComputePipelineState
    let readback: LabReadback<FlowValues>

    init?(metal: MetalDevice) {
        guard let pipeline = try? metal.createComputePipeline(computeFunctionName: "historyMoments"),
              let readback = LabReadback<FlowValues>(metal: metal, bytesPerSlot: Self.bytes, label: "History moments")
        else { return nil }
        self.pipeline = pipeline; self.readback = readback
    }

    @discardableResult
    func encode(command: MTLCommandBuffer, simulation: FluidSimulation, cell: SIMD2<Int32>,
                alongside: ((MTLComputeCommandEncoder) -> Void)? = nil,
                deliver: @escaping @MainActor (FlowValues?) -> Void) -> Bool {
        let geometry = simulation.geometry, layout = simulation.materialGrid?.layout
        let ids = MaterialLattice.boundary(cell: cell)
        return readback.encode(command: command, write: { buffer, offset in
            let e = command.makeComputeCommandEncoder(dispatchType:.concurrent)!
            alongside?(e)
            e.setComputePipelineState(pipeline)
            e.setTexture(simulation.velocity.ping,index: 0)
            e.setTexture(simulation.finalCurl.ping,index: 1)
            e.setTexture(simulation.density.ping,index: 2)
            e.setBuffer(buffer,offset: offset,index: 0)
            e.setBuffer(simulation.materialGrid?.nodes ?? simulation.vertices,offset: 0,index: 1)
            ids.map(UInt32.init).withUnsafeBytes { e.setBytes($0.baseAddress!,length: $0.count,index: 2) }
            var params = SIMD2(UInt32(Self.groups),layout == nil ? 0 : UInt32(ids.count))
            e.setBytes(&params,length: 8,index: 3)
            e.dispatchThreadgroups(MTLSize(width: Self.groups,height: 1,depth: 1),
                                   threadsPerThreadgroup: MTLSize(width: 256,height: 1,depth: 1))
            e.endEncoding()
        }, decode: { bytes in
            let partials = bytes.values(SIMD4<Float>.self, count: 2*Self.groups)
            var sums = SIMD4<Double>.zero, extra = SIMD4<Double>.zero
            for i in 0..<Self.groups {
                let b = SIMD4<Double>(partials[2*i+1])
                sums += SIMD4<Double>(partials[2*i])
                extra.x = max(extra.x,b.x); extra.y = max(extra.y,b.y)
                extra.z += b.z; extra.w += b.w
            }
            guard (0..<4).allSatisfy({ sums[$0].isFinite && extra[$0].isFinite }) else { return nil }
            let count = Double(geometry.width*geometry.height)
            let interior = max(0,geometry.width-2)*max(0,geometry.height-2)
            guard interior > 0 else { return nil }
            let mean = extra.z/count
            var values = FlowValues(energy: sums.x/2, enstrophy: sums.y/2, dye: sums.z, speed: sqrt(extra.x),
                                    meanDivergence: sums.w/Double(interior), maxDivergence: extra.y,
                                    variance: max(0,extra.w/count-mean*mean))
            if let layout {
                let edge = bytes.values(MaterialNode.self, at: Self.groups*32, count: ids.count)
                var nodes = Array(repeating: MaterialNode.zero, count: MaterialLattice.nodeCount)
                for (id,node) in zip(ids,edge) { nodes[id] = node }
                if let area = MaterialGridMath.assess(nodes: nodes, cell: cell, geometry: geometry, layout: layout),
                   area.reliability == .reliable { values.area = area.ratio }
            }
            return values
        }, deliver: deliver)
    }
}

// Fluid Lab E2: A − B difference with shared display ranges, and per-step GPU energy and enstrophy histories for
// two runs. Read-only: nothing here writes either simulation.

/// Copies one history entry on the completion thread; each step has its own offset, so no slot is reused in flight.
private final class ComparisonHistoryStorage: @unchecked Sendable {
    let buffer: MTLBuffer
    init(buffer: MTLBuffer) { self.buffer = buffer }
    func copy(offset: Int, count: Int) -> [UInt8] {
        Array(UnsafeRawBufferPointer(start: buffer.contents().advanced(by: offset), count: count))
    }
}

@MainActor
final class FlowDiagnostics {
    /// Step 0 plus one entry per accepted lesson step.
    nonisolated static var historyCapacity: Int { ComparisonSample.historyCapacity }
    nonisolated static let bytesPerSample = 4 * 2 * MemoryLayout<SIMD4<Float>>.stride
    /// Shared display statistics for A, B and A − B, 256 bytes apart (constant-buffer offset alignment).
    nonisolated static let statisticsStride = 256
    /// Test hook: treat the next sample as a failed command.
    var failNextSampleForTesting = false

    let difference: MTLTexture
    private let history: ComparisonHistoryStorage
    private let shared: MTLBuffer
    private let modes: MTLBuffer
    private let statistics: MTLComputePipelineState
    private let combine: MTLComputePipelineState
    private let differencePipeline: MTLRenderPipelineState
    private let fieldPipeline: MTLRenderPipelineState

    init?(metal: MetalDevice, width: Int = ExperimentRecipes.gridSize, height: Int = ExperimentRecipes.gridSize) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .private
        guard let difference = metal.device.makeTexture(descriptor: descriptor),
              let history = metal.device.makeBuffer(length: Self.historyCapacity * Self.bytesPerSample, options: .storageModeShared),
              let shared = metal.device.makeBuffer(length: 3 * Self.statisticsStride, options: .storageModePrivate),
              let modes = metal.device.makeBuffer(length: 16, options: .storageModeShared),
              let statistics = try? metal.createComputePipeline(computeFunctionName: "projectionStatistics"),
              let combine = try? metal.createComputePipeline(computeFunctionName: "combineComparisonStatistics"),
              let differencePipeline = try? metal.createRenderPipeline(vertexFunctionName: "vertexShader", fragmentFunctionName: "comparisonDifference", pixelFormat: .rg16Float),
              let fieldPipeline = try? metal.createRenderPipeline(vertexFunctionName: "vertexShader", fragmentFunctionName: "displayField", pixelFormat: .bgra8Unorm)
        else { return nil }
        difference.label = "Comparison A − B"; history.label = "Comparison history"
        self.difference = difference; self.history = ComparisonHistoryStorage(buffer: history); self.shared = shared
        self.modes = modes
        self.statistics = statistics; self.combine = combine; self.differencePipeline = differencePipeline; self.fieldPipeline = fieldPipeline
        let values: [UInt32] = [0, 1, 2, 3]
        values.withUnsafeBytes { modes.contents().copyMemory(from: $0.baseAddress!, byteCount: 16) }
    }

    /// Reduces both runs' velocity and final curl into the history entry for `step` and delivers it on the main actor;
    /// nil means the command failed. Returns false beyond the history capacity.
    @discardableResult
    func encodeSample(command: MTLCommandBuffer, a: FluidSimulation, b: FluidSimulation, step: Int,
                      deliver: @escaping @MainActor (ComparisonSample?) -> Void) -> Bool {
        guard (0..<Self.historyCapacity).contains(step) else { return false }
        let base = step * Self.bytesPerSample
        for (index, (texture, mode)) in [(a.velocity.ping!, 1), (a.finalCurl.ping!, 0), (b.velocity.ping!, 1), (b.finalCurl.ping!, 0)].enumerated() {
            guard let encoder = command.makeComputeCommandEncoder() else { continue }
            encoder.setComputePipelineState(statistics)
            encoder.setTexture(texture, index: 0); encoder.setTexture(texture, index: 1)
            encoder.setBuffer(modes, offset: mode * 4, index: 0)
            encoder.setBuffer(history.buffer, offset: base + index * 32, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
            encoder.endEncoding()
        }
        let forcedFailure = failNextSampleForTesting
        failNextSampleForTesting = false
        let storage = history
        command.addCompletedHandler { completed in
            let bytes = completed.status == .completed && !forcedFailure ? storage.copy(offset: base, count: Self.bytesPerSample) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { deliver(bytes.flatMap { Self.decode($0, step: step) }) }
            }
        }
        return true
    }
    nonisolated static func decode(_ bytes: [UInt8], step: Int) -> ComparisonSample? {
        let v = bytes.values(SIMD4<Float>.self, count: 8)
        // Per run: speed (every cell, interior), then curl (every cell, interior); .y is the sum of squares.
        let energy = SIMD2(Double(v[0].y), Double(v[4].y)) / 2
        let enstrophy = SIMD2(Double(v[2].y), Double(v[6].y)) / 2
        let interior = SIMD2(Double(v[3].y), Double(v[7].y)) / 2
        guard [energy.x, energy.y, enstrophy.x, enstrophy.y, interior.x, interior.y].allSatisfy(\.isFinite) else { return nil }
        return ComparisonSample(step: step, energy: energy, enstrophy: enstrophy, interiorEnstrophy: interior)
    }

    /// Up to three square panes of equal size, centred in a `width` × `height` drawable, left to right.
    nonisolated static func paneViewports(count: Int, width: Double, height: Double) -> [MTLViewport] {
        let side = max(1, min(width / Double(max(1, count)), height))
        let left = (width - side * Double(count)) / 2, top = (height - side) / 2
        return (0..<count).map { MTLViewport(originX: left + Double($0) * side, originY: top, width: side, height: side, znear: 0, zfar: 1) }
    }

    /// Writes A − B for `field` (pressure relative to each run's mean) and draws the panes with shared ranges:
    /// speed, curl and pressure extents are the larger of the two runs'; dye uses its fixed transfer (difference ±1).
    func encodePresentation(command: MTLCommandBuffer, a: FluidSimulation, visualizationA: FieldVisualization,
                            b: FluidSimulation, visualizationB: FieldVisualization,
                            destination: MTLTexture, panes: [(ComparisonPane, MTLViewport)], field: DisplayField) {
        visualizationA.encodeStatistics(command: command, simulation: a)
        visualizationB.encodeStatistics(command: command, simulation: b)
        var choice = UInt32(field.rawValue)
        if let encoder = command.makeComputeCommandEncoder() {
            encoder.setComputePipelineState(combine)
            encoder.setBuffer(visualizationA.statistics, offset: 0, index: 0)
            encoder.setBuffer(visualizationB.statistics, offset: 0, index: 1)
            encoder.setBuffer(shared, offset: 0, index: 2)
            encoder.setBytes(&choice, length: 4, index: 3)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
        }
        let fieldA = a.field(field), fieldB = b.field(field)
        if panes.contains(where: { $0.0 == .difference }) {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = difference; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
            if let encoder = command.makeRenderCommandEncoder(descriptor: pass) {
                encoder.setRenderPipelineState(differencePipeline)
                encoder.setVertexBuffer(a.vertices, offset: 0, index: 0)
                encoder.setFragmentTexture(fieldA, index: 0); encoder.setFragmentTexture(fieldB, index: 1)
                encoder.setFragmentBuffer(shared, offset: 0, index: 0)
                encoder.setFragmentBytes(&choice, length: 4, index: 1)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: a.indices, indexBufferOffset: 0)
                encoder.endEncoding()
            }
        }
        for (index, (pane, viewport)) in panes.enumerated() {
            let texture: MTLTexture, statsOffset: Int
            var paneChoice = choice
            switch pane {
            case .a: texture = fieldA; statsOffset = 0
            case .b: texture = fieldB; statsOffset = Self.statisticsStride
            case .difference: texture = difference; statsOffset = 2 * Self.statisticsStride; paneChoice = field == .velocity ? 2 : 3
            }
            let encoder = FieldVisualization.encoder(command: command, destination: destination, viewport: viewport, load: index == 0 ? .clear : .load)
            encoder.setRenderPipelineState(fieldPipeline)
            encoder.setVertexBuffer(a.vertices, offset: 0, index: 0)
            for slot in 0..<3 { encoder.setFragmentTexture(texture, index: slot) }
            encoder.setFragmentBuffer(shared, offset: statsOffset, index: 0)
            encoder.setFragmentBytes(&paneChoice, length: 4, index: 1)
            var uniforms = SIMD4<Float>.zero
            encoder.setFragmentBytes(&uniforms, length: 16, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: a.indices, indexBufferOffset: 0)
            encoder.endEncoding()
        }
    }
}
