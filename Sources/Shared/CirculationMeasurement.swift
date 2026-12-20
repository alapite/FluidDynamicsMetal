import Metal
import simd

/// GPU ABI: matches LoopRequest in Shaders.metal (32 bytes).
struct LoopRequestData {
    var centre: SIMD2<Float>
    var radius: Float
    var samples: UInt32
    var coverage: UInt32
    var padding0: UInt32 = 0
    var padding1: UInt32 = 0
    var padding2: UInt32 = 0
    init(_ circle: LoopCircle, resolution: LoopResolution) {
        centre = circle.centre; radius = circle.radius
        samples = UInt32(resolution.boundarySamples); coverage = UInt32(resolution.coverageSamples)
    }
}
/// GPU ABI: matches LoopGlyphDraw in Shaders.metal (32 bytes).
struct LoopGlyphDraw {
    var pointSize: SIMD2<Float>
    var centre: SIMD2<Float>
    var radius: Float
    var valid: UInt32
    var handles: UInt32
    var padding: UInt32 = 0
}

/// Two independent circulation estimators on one snapshot: the anticlockwise line integral of
/// bilinear velocity with midpoint quadrature, and the sum of final curl times subcell coverage.
/// Float32 accumulation on the GPU; the harness checks both against Double CPU references.
@MainActor
final class CirculationMeasurement {
    nonisolated static let polygonGroups = 64
    private let polygonPipeline: MTLComputePipelineState
    private let polygonGlyph: MTLRenderPipelineState
    static let maximumLoops = 2
    static let requestStride = 32   // MemoryLayout<LoopRequestData>.stride; checked by test_lab_circulation
    static let bytesPerResult = maximumLoops * 16
    private let pipeline: MTLComputePipelineState
    private let glyphPipeline: MTLRenderPipelineState
    init(metal: MetalDevice) throws {
        polygonPipeline = try metal.createComputePipeline(computeFunctionName: "measurePolygon")
        polygonGlyph = try metal.createRenderPipeline(vertexFunctionName: "polygonVertex", fragmentFunctionName: "lineFragment",
                                                      pixelFormat: .bgra8Unorm, blending: true)
        pipeline = try metal.createComputePipeline(computeFunctionName: "measureCirculation")
        glyphPipeline = try metal.createRenderPipeline(vertexFunctionName: "loopGlyphVertex", fragmentFunctionName: "loopGlyphFragment",
                                                       pixelFormat: .bgra8Unorm, blending: true)
    }
    func encodePolygon(command: MTLCommandBuffer, velocity: MTLTexture, curl: MTLTexture, statistics: MTLBuffer,
                       polygon: PolygonLoop, resolution: LoopResolution, to buffer: MTLBuffer, offset: Int) {
        let p = polygon.points
        precondition(polygon.closed && p.count >= 3 && p.count <= 256)
        let lo = p.reduce(p[0],simd_min).rounded(.down), hi = p.reduce(p[0],simd_max).rounded(.up)
        var box = SIMD4(UInt32(lo.x),UInt32(lo.y),UInt32(hi.x-lo.x),UInt32(hi.y-lo.y))
        var params = SIMD4(UInt32(p.count),UInt32(4 << resolution.rawValue),UInt32(offset/16),UInt32(Self.polygonGroups))
        let e = command.makeComputeCommandEncoder()!
        e.setComputePipelineState(polygonPipeline)
        e.setTexture(velocity, index: 0); e.setTexture(curl, index: 1)
        p.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        e.setBuffer(buffer, offset: 0, index: 1)
        e.setBytes(&box, length: 16, index: 2); e.setBytes(&params, length: 16, index: 3)
        e.setBuffer(statistics, offset: 0, index: 4)
        e.dispatchThreadgroups(MTLSize(width: Self.polygonGroups,height: 1,depth: 1),
                               threadsPerThreadgroup: MTLSize(width: 256,height: 1,depth: 1))
        e.endEncoding()
    }
    nonisolated static func polygonReading(_ bytes: [UInt8], circle: LoopCircle, resolution: LoopResolution) -> [CirculationReading]? {
        let sums = bytes.values(SIMD4<Float>.self, count: polygonGroups)
        let total = sums.reduce(SIMD4<Double>.zero) { $0 + SIMD4<Double>($1) }
        guard total.x.isFinite, total.y.isFinite, total.z.isFinite, total.z > 0 else { return nil }
        return [CirculationReading(circle: circle, resolution: resolution, lineIntegral: total.x,
                                   areaIntegral: total.y, coveredArea: total.z, curlExtent: sums[0].w)]
    }
    func drawPolygon(_ polygon: PolygonLoop, in e: MTLRenderCommandEncoder,
                     pointSize: SIMD2<Float>, geometry: GridGeometry2D) {
        let p = polygon.points.map { geometry.normalized($0) }
        guard !p.isEmpty else { return }
        var params = SIMD4(UInt32(p.count),0,UInt32(polygon.selected),0), size = pointSize
        e.setRenderPipelineState(polygonGlyph)
        p.withUnsafeBytes { e.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
        e.setVertexBytes(&params, length: 16, index: 1); e.setVertexBytes(&size, length: 8, index: 2)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 2*p.count-(polygon.closed ? 0 : 1))
    }
    /// Writes `loops.count` float4 results (line, area, covered area, curl extent) at `offset`.
    func encode(command: MTLCommandBuffer, velocity: MTLTexture, curl: MTLTexture, statistics: MTLBuffer,
                loops: [LoopCircle], resolution: LoopResolution, to buffer: MTLBuffer, offset: Int) {
        precondition(!loops.isEmpty && loops.count <= Self.maximumLoops && offset % 16 == 0)
        var requests = loops.map { LoopRequestData($0, resolution: resolution) }
        var resultOffset = UInt32(offset / 16)
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Circulation"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(velocity, index: 0); encoder.setTexture(curl, index: 1)
        encoder.setBytes(&requests, length: MemoryLayout<LoopRequestData>.stride * requests.count, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 1)
        encoder.setBytes(&resultOffset, length: 4, index: 2)
        encoder.setBuffer(statistics, offset: 0, index: 3)
        encoder.dispatchThreadgroups(MTLSize(width: loops.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        encoder.endEncoding()
    }
    nonisolated static func readings(from bytes: [UInt8], loops: [LoopCircle], resolution: LoopResolution) -> [CirculationReading]? {
        let values = bytes.values(SIMD4<Float>.self, count: loops.count)
        guard values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        return zip(loops, values).map {
            CirculationReading(circle: $0.0, resolution: resolution, lineIntegral: Double($0.1.x), areaIntegral: Double($0.1.y),
                               coveredArea: Double($0.1.z), curlExtent: $0.1.w)
        }
    }
    /// Square lesson grid of side `grid`.
    func encodeGlyph(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport, pointSize: SIMD2<Float>,
                     circle: LoopCircle, grid: Float, handles: Bool) {
        encodeGlyph(command: command, destination: destination, viewport: viewport, pointSize: pointSize, circle: circle,
                    geometry: GridGeometry2D(width: Int(grid), height: Int(grid))!, handles: handles)
    }
    /// The centre is normalized per axis; the radius (cells) is normalized by the width, which the shader multiplies by
    /// the viewport width in points: points per cell, the same in both directions, so the ring is a circle in cells.
    func encodeGlyph(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport, pointSize: SIMD2<Float>,
                     circle: LoopCircle, geometry: GridGeometry2D, handles: Bool) {
        let encoder = FieldVisualization.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        drawCircle(in:encoder,pointSize:pointSize,circle:circle,geometry:geometry,handles:handles)
        encoder.endEncoding()
    }
    func drawCircle(in encoder: MTLRenderCommandEncoder, pointSize: SIMD2<Float>,
                    circle: LoopCircle, geometry: GridGeometry2D, handles: Bool) {
        var draw = LoopGlyphDraw(pointSize: pointSize, centre: geometry.normalized(circle.centre), radius: circle.radius / Float(geometry.width),
                                 valid: circle.isValid(in: geometry) ? 1 : 0, handles: handles ? 1 : 0)
        encoder.setRenderPipelineState(glyphPipeline)
        encoder.setVertexBytes(&draw, length: MemoryLayout<LoopGlyphDraw>.stride, index: 0)
        encoder.setFragmentBytes(&draw, length: MemoryLayout<LoopGlyphDraw>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }
}
