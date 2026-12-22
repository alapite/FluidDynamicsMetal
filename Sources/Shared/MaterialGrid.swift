import Metal
import simd

/// GPU ABI: matches MaterialGridParams in Shaders.metal (24 bytes: float2 origin, spacing, nodesPerSide, step, pad).
struct MaterialGridParams {
    var origin: SIMD2<Float> = SIMD2(repeating: MaterialLattice.origin)
    var spacing: Float = MaterialLattice.nodeSpacing
    var nodesPerSide = UInt32(MaterialLattice.nodesPerSide)
    var step: UInt32 = 0
    var padding: UInt32 = 0
}
/// GPU ABI: matches MaterialGridDraw in Shaders.metal (40 bytes). Origin and spacing are grid units; `grid` is the
/// solver grid's width and height, so x is normalized by the width and y by the height.
struct MaterialGridDraw {
    var pointSize: SIMD2<Float>
    var selected: SIMD2<Int32>
    var origin: SIMD2<Float> = SIMD2(repeating: MaterialLattice.origin)
    var grid: SIMD2<Float>
    var spacing: Float = MaterialLattice.nodeSpacing
    var nodesPerSide = UInt32(MaterialLattice.nodesPerSide)
}
enum MaterialGridLayoutCheck {
    static let paramsStride = 24
    static let drawStride = 40
    static var matches: Bool {
        MemoryLayout<MaterialGridParams>.stride == paramsStride && MemoryLayout<MaterialGridDraw>.stride == drawStride
            && MemoryLayout<MaterialGridDraw>.offset(of: \.grid) == 24 && MemoryLayout<MaterialGridDraw>.offset(of: \.spacing) == 32
    }
}

/// A centred 8×8-cell material lattice, eight subdivisions per edge, with stable node IDs. Nodes
/// move with the same velocity sampling and displacement as the passive markers, once per
/// accepted step, whether or not the grid is visible. Escaped nodes are frozen and flagged.
/// The lattice's layout (`MaterialLatticeLayout`) is fixed at release: 64…192 in the lessons, half the shorter side
/// centred in Free Play.
@MainActor
final class MaterialGrid {
    static let instanceCount = 2 * (MaterialLattice.cells + 1) * (MaterialLattice.nodesPerSide - 1)
        + 32 + 4 * (MaterialLattice.nodesPerSide - 1) + 32
    let nodes: MTLBuffer
    private let resetPipeline: MTLComputePipelineState
    private let advancePipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    private let metal: MetalDevice
    /// Where the current nodes were released, in grid units.
    private(set) var layout = MaterialLatticeLayout.lesson
    func copyLayout(from source: MaterialGrid) { layout = source.layout }

    /// Nil when the node buffer cannot be allocated; the simulation is unaffected.
    init?(metal: MetalDevice) {
        precondition(MaterialGridLayoutCheck.matches, "MaterialGridParams/MaterialGridDraw layout differs from Shaders.metal")
        self.metal = metal
        guard let nodes = metal.device.makeBuffer(length: MaterialLattice.nodeCount * MemoryLayout<MaterialNode>.stride,
                                                  options: .storageModePrivate) else { return nil }
        self.nodes = nodes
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
    /// Releases every node at its starting position for `layout`. Writes only the node buffer.
    func encodeReset(command: MTLCommandBuffer, grid: SIMD2<Float>, layout: MaterialLatticeLayout = .lesson) {
        self.layout = layout
        var parameters = MaterialGridParams(origin: layout.origin, spacing: layout.nodeSpacing), size = grid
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
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Material grid advance"
        advance(in: encoder, velocity: velocity, step: step)
        encoder.endEncoding()
    }
    func advance(in encoder: MTLComputeCommandEncoder, velocity: MTLTexture, step: Int) {
        var parameters = MaterialGridParams(step: UInt32(max(0, step)))
        encoder.setComputePipelineState(advancePipeline)
        encoder.setBuffer(nodes, offset: 0, index: 0)
        encoder.setBytes(&parameters, length: MemoryLayout<MaterialGridParams>.stride, index: 1)
        encoder.setTexture(velocity, index: 0)
        dispatch(encoder)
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
                       selected: SIMD2<Int32>?, grid: SIMD2<Float>) {
        let encoder = FieldVisualization.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        draw(in:encoder,pointSize:pointSize,selected:selected,grid:grid)
        encoder.endEncoding()
    }
    func draw(in encoder: MTLRenderCommandEncoder, pointSize: SIMD2<Float>, selected: SIMD2<Int32>?, grid: SIMD2<Float>) {
        var draw = MaterialGridDraw(pointSize: pointSize, selected: selected ?? SIMD2(-1, -1), origin: layout.origin,
                                    grid: grid, spacing: layout.nodeSpacing)
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setVertexBuffer(nodes, offset: 0, index: 0)
        encoder.setVertexBytes(&draw, length: MemoryLayout<MaterialGridDraw>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: Self.instanceCount)
    }
}
