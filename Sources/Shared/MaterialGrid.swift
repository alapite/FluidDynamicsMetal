import Metal
import simd

/// GPU ABI: matches MaterialGridParams in Shaders.metal (16 bytes).
private struct MaterialGridParams {
    var origin: Float = MaterialLattice.origin
    var spacing: Float = MaterialLattice.nodeSpacing
    var nodesPerSide = UInt32(MaterialLattice.nodesPerSide)
    var step: UInt32 = 0
}
/// GPU ABI: matches MaterialGridDraw in Shaders.metal (32 bytes).
private struct MaterialGridDraw {
    var pointSize: SIMD2<Float>
    var selected: SIMD2<Int32>
    var origin: Float = MaterialLattice.origin
    var spacing: Float = MaterialLattice.nodeSpacing
    var nodesPerSide = UInt32(MaterialLattice.nodesPerSide)
    var grid: Float
}

/// A centred 8×8-cell material lattice, eight subdivisions per edge, with stable node IDs. Nodes
/// move with the same velocity sampling and displacement as the passive markers, once per
/// accepted step, whether or not the grid is visible. Escaped nodes are frozen and flagged.
@MainActor
final class MaterialGrid {
    static let instanceCount = 2 * (MaterialLattice.cells + 1) * (MaterialLattice.nodesPerSide - 1)
        + 32 + 4 * (MaterialLattice.nodesPerSide - 1) + 32
    let nodes: MTLBuffer
    private let resetPipeline: MTLComputePipelineState
    private let advancePipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    private let metal: MetalDevice

    init(metal: MetalDevice) {
        self.metal = metal
        nodes = metal.device.makeBuffer(length: MaterialLattice.nodeCount * MemoryLayout<MaterialNode>.stride, options: .storageModePrivate)!
        nodes.label = "Material grid nodes"
        do {
            resetPipeline = try metal.createComputePipeline(computeFunctionName: "resetMaterialGrid")
            advancePipeline = try metal.createComputePipeline(computeFunctionName: "advanceMaterialGrid")
            drawPipeline = try metal.createRenderPipeline(vertexFunctionName: "materialGridVertex", fragmentFunctionName: "lineFragment",
                                                          pixelFormat: .bgra8Unorm, blending: true)
        } catch { fatalError("Material grid pipeline initialization failed: \(error)") }
    }
    private func dispatch(_ encoder: MTLComputeCommandEncoder) {
        encoder.dispatchThreads(MTLSize(width: MaterialLattice.nodeCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    }
    func encodeReset(command: MTLCommandBuffer, grid: SIMD2<Float>) {
        var parameters = MaterialGridParams(), size = grid
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Material grid reset"
        encoder.setComputePipelineState(resetPipeline)
        encoder.setBuffer(nodes, offset: 0, index: 0)
        encoder.setBytes(&parameters, length: MemoryLayout<MaterialGridParams>.stride, index: 1)
        encoder.setBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        dispatch(encoder); encoder.endEncoding()
    }
    /// `step` is the step being completed; an escaping node records step + 1.
    func encodeAdvance(command: MTLCommandBuffer, velocity: MTLTexture, step: Int) {
        var parameters = MaterialGridParams(step: UInt32(max(0, step)))
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Material grid advance"
        encoder.setComputePipelineState(advancePipeline)
        encoder.setBuffer(nodes, offset: 0, index: 0)
        encoder.setBytes(&parameters, length: MemoryLayout<MaterialGridParams>.stride, index: 1)
        encoder.setTexture(velocity, index: 0)
        dispatch(encoder); encoder.endEncoding()
    }
    /// Copies every node into `buffer` at `offset` for a bounded asynchronous readback.
    func encodeCopy(command: MTLCommandBuffer, to buffer: MTLBuffer, offset: Int) {
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: nodes, sourceOffset: 0, to: buffer, destinationOffset: offset, size: nodes.length)
        blit.endEncoding()
    }
    /// Test and fixture hook: replaces every node.
    func encodeUpload(_ values: [MaterialNode], command: MTLCommandBuffer) {
        precondition(values.count == MaterialLattice.nodeCount)
        let staging = values.withUnsafeBytes { metal.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: staging, sourceOffset: 0, to: nodes, destinationOffset: 0, size: nodes.length)
        blit.endEncoding()
    }
    func encodeDisplay(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport, pointSize: SIMD2<Float>,
                       selected: SIMD2<Int32>?, grid: Float) {
        var draw = MaterialGridDraw(pointSize: pointSize, selected: selected ?? SIMD2(-1, -1), grid: grid)
        let encoder = FieldVisualization.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        encoder.label = "Material grid"
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setVertexBuffer(nodes, offset: 0, index: 0)
        encoder.setVertexBytes(&draw, length: MemoryLayout<MaterialGridDraw>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: Self.instanceCount)
        encoder.endEncoding()
    }
}
