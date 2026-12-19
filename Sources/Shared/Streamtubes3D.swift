import Metal
import simd

enum Streamtubes3DError: Error, LocalizedError {
    case functionUnavailable(String)
    case bufferAllocationFailed
    case encoderUnavailable
    case invalidInput

    var errorDescription: String? {
        switch self {
        case .functionUnavailable(let name): "Unable to create the 3D streamtube pipelines: missing function \(name)"
        case .bufferAllocationFailed: "Unable to allocate the 3D streamtube buffers"
        case .encoderUnavailable: "Unable to create the 3D streamtube trace encoder"
        case .invalidInput: "3D streamtube velocity textures or seed plane are invalid"
        }
    }
}

/// Sparse instantaneous streamtubes (docs/3d-volume-contract.md). Each frame the
/// tubes are traced through the represented velocity generation, which is frozen
/// for the trace; the trace writes only these presentation buffers.
@MainActor
final class Streamtubes3D {
    static let seedCount = 32
    static let maxSegments = 128
    /// Arc length of one midpoint segment, in cube lengths.
    static let stepLength: Float = 1.0 / 128
    /// Tracing stops where |u| falls below this speed (cube lengths per time unit).
    static let minimumSpeed: Float = 1e-4
    static let radius: Float = 0.005
    static let sides = 8
    static let pointsPerTube = maxSegments + 1

    private struct TraceUniforms: BitwiseCopyable {
        var params: SIMD4<Float>   // stepLength, minimumSpeed, spacing, 0
        var grid: SIMD4<UInt32>    // nx, ny, nz, maxSegments
    }

    private struct DrawUniforms: BitwiseCopyable {
        var worldToClip: simd_float4x4
        var eye: SIMD4<Float>      // xyz eye, w radius
        var layout: SIMD4<UInt32>  // seedCount, maxSegments, sides, pointsPerTube
    }

    let points: MTLBuffer
    let counts: MTLBuffer
    private let tracePipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState

    init(metal: MetalDevice, pixelFormat: MTLPixelFormat = FieldVisualization3D.destinationPixelFormat) throws {
        let device = metal.device, library = metal.defaultLibrary
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw Streamtubes3DError.functionUnavailable(name) }
            return function
        }
        tracePipeline = try device.makeComputePipelineState(function: try function("fluid3DTraceStreamtubes"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "3D streamtubes"
        descriptor.vertexFunction = try function("fluid3DStreamtubeVertex")
        descriptor.fragmentFunction = try function("fluid3DStreamtubeFragment")
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.depthAttachmentPixelFormat = .depth32Float
        drawPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        guard let points = device.makeBuffer(length: Self.seedCount * Self.pointsPerTube * 16, options: .storageModeShared),
              let counts = device.makeBuffer(length: Self.seedCount * 4, options: .storageModeShared) else {
            throw Streamtubes3DError.bufferAllocationFailed
        }
        points.label = "3D streamtube points"; counts.label = "3D streamtube segment counts"
        memset(counts.contents(), 0, counts.length)
        self.points = points; self.counts = counts
    }

    /// A 6 × 6 sheet-local lattice without its four corners, on the selected plane.
    static func seeds(plane: InspectionPlane3D, depth: Float) -> [SIMD3<Float>] {
        var seeds: [SIMD3<Float>] = []
        for j in 0..<6 {
            for i in 0..<6 where !((i == 0 || i == 5) && (j == 0 || j == 5)) {
                seeds.append(plane.worldPosition(s: (Float(i) + 0.5) / 6, t: (Float(j) + 0.5) / 6, depth: depth))
            }
        }
        return seeds
    }

    /// Traces every tube through the given MAC velocity generation.
    func encodeTrace(command: MTLCommandBuffer, u: MTLTexture, v: MTLTexture, w: MTLTexture,
                     plane: InspectionPlane3D, depth: Float) throws {
        let nx = w.width, ny = w.height, nz = u.depth
        guard depth.isFinite, (0...1).contains(depth), nx > 0, nx == ny, ny == nz,
              u.width == nx + 1, v.height == ny + 1, w.depth == nz + 1 else {
            throw Streamtubes3DError.invalidInput
        }
        guard let encoder = command.makeComputeCommandEncoder() else { throw Streamtubes3DError.encoderUnavailable }
        encoder.label = "3D streamtube trace"
        var uniforms = TraceUniforms(params: SIMD4(Self.stepLength, Self.minimumSpeed, 1 / Float(nx), 0),
                                     grid: SIMD4(UInt32(nx), UInt32(ny), UInt32(nz), UInt32(Self.maxSegments)))
        var seeds = Self.seeds(plane: plane, depth: depth).map { SIMD4<Float>($0, 1) }
        encoder.setComputePipelineState(tracePipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<TraceUniforms>.stride, index: 0)
        encoder.setBytes(&seeds, length: seeds.count * 16, index: 1)
        encoder.setBuffer(points, offset: 0, index: 2)
        encoder.setBuffer(counts, offset: 0, index: 3)
        encoder.setTexture(u, index: 0); encoder.setTexture(v, index: 1); encoder.setTexture(w, index: 2)
        encoder.dispatchThreads(MTLSize(width: Self.seedCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: Self.seedCount, height: 1, depth: 1))
        encoder.endEncoding()
    }

    /// Draws the traced tubes with depth testing; the caller sets the depth state.
    func encodeDraw(encoder: MTLRenderCommandEncoder, worldToClip: simd_float4x4, eye: SIMD3<Float>) {
        var uniforms = DrawUniforms(worldToClip: worldToClip, eye: SIMD4(eye, Self.radius),
                                    layout: SIMD4(UInt32(Self.seedCount), UInt32(Self.maxSegments), UInt32(Self.sides), UInt32(Self.pointsPerTube)))
        encoder.pushDebugGroup("3D streamtubes")
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<DrawUniforms>.stride, index: 0)
        encoder.setVertexBuffer(points, offset: 0, index: 1)
        encoder.setVertexBuffer(counts, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Self.seedCount * Self.maxSegments * Self.sides * 6)
        encoder.popDebugGroup()
    }

    /// The traced polylines (seed first). Read only after the trace's command completes.
    func tracedTubes() -> [[SIMD3<Float>]] {
        let p = points.contents().bindMemory(to: SIMD4<Float>.self, capacity: Self.seedCount * Self.pointsPerTube)
        let c = counts.contents().bindMemory(to: UInt32.self, capacity: Self.seedCount)
        return (0..<Self.seedCount).map { seed in
            (0...Int(min(c[seed], UInt32(Self.maxSegments)))).map { SIMD3(p[seed * Self.pointsPerTube + $0].x, p[seed * Self.pointsPerTube + $0].y, p[seed * Self.pointsPerTube + $0].z) }
        }
    }
}
