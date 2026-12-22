import Metal
import simd

/// Normalized positions in release order. Negative coordinates mark exited parcels.
/// Only the head slot is overwritten; the other threads each own a distinct slot.
@MainActor
final class Streakline {
    static let capacity = 1024
    let positions: MTLBuffer
    private let pipeline: MTLComputePipelineState
    private(set) var seed: SIMD2<Float>
    private(set) var count = 0
    private(set) var next = 0
    var order: SIMD2<UInt32> { SIMD2(UInt32((next + Self.capacity - count) % Self.capacity), UInt32(count)) }

    init?(metal: MetalDevice, seed: SIMD2<Float>, command: MTLCommandBuffer) {
        guard let buffer = metal.device.makeBuffer(length: Self.capacity * 8, options: .storageModePrivate),
              let pipeline = try? metal.createComputePipeline(computeFunctionName: "advanceStreak") else { return nil }
        positions = buffer; self.pipeline = pipeline; self.seed = seed
        reset(command, seed)
    }
    func reset(_ command: MTLCommandBuffer, _ seed: SIMD2<Float>) {
        self.seed = seed; count = 0; next = 0
        advance(command, nil)
    }
    func advance(_ command: MTLCommandBuffer, _ velocity: MTLTexture?) {
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        advance(in: encoder, velocity)
        encoder.endEncoding()
    }
    func advance(in encoder: MTLComputeCommandEncoder, _ velocity: MTLTexture?) {
        var source = seed, slot = UInt32(next)
        count = min(Self.capacity, count + 1)
        next = (next + 1) % Self.capacity
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(positions, offset: 0, index: 0)
        encoder.setBytes(&source, length: 8, index: 1)
        encoder.setBytes(&slot, length: 4, index: 2)
        encoder.setTexture(velocity, index: 0)
        encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
    }
}

/// GPU ABI: matches SeedTracerState in Shaders.metal (16 bytes).
struct SeedTracerState {
    var position: SIMD2<Float>
    var count: UInt32
    var startStep: UInt32
}
/// GPU ABI: matches FlowLineDraw in Shaders.metal (24 bytes).
private struct FlowLineDraw {
    var pointSize: SIMD2<Float>
    var maximum = UInt32(FlowLineLimits.maximumSteps)
    var capacity = UInt32(FlowLineLimits.trailCapacity)
    var streamline: UInt32
    var trail: UInt32
}
/// GPU ABI: matches LICParams in Shaders.metal (24 bytes).
private struct LICParams {
    var outputSize: SIMD2<Float>
    var halfLength: UInt32
    var step: Float
    var negligible: Float
    var padding: Float = 0
}

/// One marker released from the shared seed. It moves exactly like a passive particle, once per
/// accepted step once allocated (every lesson; Free Play from the first time paths are shown), and records its history
/// for the trail.
@MainActor
final class SeedTracer {
    var streak: Streakline?
    let state: MTLBuffer
    let history: MTLBuffer
    private let resetPipeline: MTLComputePipelineState
    private let advancePipeline: MTLComputePipelineState
    /// Nil when the tracer buffers cannot be allocated; the simulation is unaffected.
    init?(metal: MetalDevice) {
        guard let state = metal.device.makeBuffer(length: MemoryLayout<SeedTracerState>.stride, options: .storageModePrivate),
              let history = metal.device.makeBuffer(length: FlowLineLimits.trailCapacity * 8, options: .storageModePrivate) else { return nil }
        self.state = state; self.history = history
        state.label = "Seed tracer"; history.label = "Seed trail history"
        do {
            resetPipeline = try metal.createComputePipeline(computeFunctionName: "resetSeedTracer")
            advancePipeline = try metal.createComputePipeline(computeFunctionName: "advanceSeedTracer")
        } catch { fatalError("Seed tracer pipeline initialization failed: \(error)") }
    }
    /// `seed` is in normalized texture coordinates (y down).
    func encodeReset(command: MTLCommandBuffer, seed: SIMD2<Float>, step: Int) {
        streak?.reset(command, seed)
        var seed = seed, start = UInt32(max(0, step))
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Seed tracer reset"
        encoder.setComputePipelineState(resetPipeline)
        encoder.setBuffer(state, offset: 0, index: 0); encoder.setBuffer(history, offset: 0, index: 1)
        encoder.setBytes(&seed, length: 8, index: 2); encoder.setBytes(&start, length: 4, index: 3)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
    }
    func encodeAdvance(command: MTLCommandBuffer, velocity: MTLTexture) {
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Seed tracer advance"
        advance(in: encoder, velocity: velocity)
        encoder.endEncoding()
    }
    func advance(in encoder: MTLComputeCommandEncoder, velocity: MTLTexture) {
        streak?.advance(in: encoder, velocity)
        var capacity = UInt32(FlowLineLimits.trailCapacity)
        encoder.setComputePipelineState(advancePipeline)
        encoder.setBuffer(state, offset: 0, index: 0); encoder.setBuffer(history, offset: 0, index: 1)
        encoder.setBytes(&capacity, length: 4, index: 2); encoder.setTexture(velocity, index: 0)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    }
}

/// Snapshot key for the cached LIC layer: one simulation state and one output size.
struct LICCacheKey: Equatable {
    let generation: UInt64
    let step: Int
    let width: Int
    let height: Int
}

/// Moving LIC has separate noise history and output; paused LIC is always
/// recomputed from the frozen snapshot by FlowLines, never from this history.
@MainActor
final class MovingLIC {
    private var noise, next: MTLTexture
    let output: MTLTexture
    private let advect, convolve: MTLComputePipelineState
    private(set) var key: LICCacheKey?
    private(set) var passes = 0
    static let cadence = 1
    static func size(width: Int, height: Int) -> SIMD2<Int> {
        let scale = max(2,Double(max(width,height))/1024)
        return .init(max(1,Int(ceil(Double(width)/scale))),max(1,Int(ceil(Double(height)/scale))))
    }
    init?(metal: MetalDevice, size: SIMD2<Int>) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r16Float,width:size.x,height:size.y,mipmapped:false)
        d.usage = [.shaderRead,.shaderWrite]; d.storageMode = .private
        guard let noise = metal.device.makeTexture(descriptor:d), let next = metal.device.makeTexture(descriptor:d),
              let output = metal.device.makeTexture(descriptor:d),
              let advect = try? metal.createComputePipeline(computeFunctionName:"transportNoise"),
              let convolve = try? metal.createComputePipeline(computeFunctionName:"movingLIC") else { return nil }
        self.noise = noise; self.next = next; self.output = output; self.advect = advect; self.convolve = convolve
    }
    func advance(_ command: MTLCommandBuffer, velocity: MTLTexture, generation: UInt64, step: Int,
                 cadence: Int = MovingLIC.cadence) {
        let new = LICCacheKey(generation:generation,step:step,width:output.width,height:output.height)
        if key == new { return }
        let reset = key?.generation != generation || key?.step != step-1
        var flags = SIMD2<UInt32>(UInt32(truncatingIfNeeded:step),reset ? 1 : 0)
        let grid = MTLSize(width:output.width,height:output.height,depth:1)
        let group = MTLSize(width:16,height:16,depth:1)
        let e = command.makeComputeCommandEncoder()!
        e.setComputePipelineState(advect)
        e.setTexture(velocity,index:0); e.setTexture(noise,index:1); e.setTexture(next,index:2)
        e.setBytes(&flags,length:8,index:0)
        e.dispatchThreads(grid,threadsPerThreadgroup:group)
        swap(&noise,&next)
        key = new
        if reset || step.isMultiple(of:cadence) {
            e.setComputePipelineState(convolve)
            e.setTexture(noise,index:1); e.setTexture(output,index:2)
            e.dispatchThreads(grid,threadsPerThreadgroup:group)
            passes += 1
        }
        e.endEncoding()
    }
}

/// Frozen streamlines through the seed, their display with the seed trail, and the cached
/// deterministic LIC layer. Nothing here feeds a measurement except the streamline points,
/// which are traced from the solver velocity at the represented step.
@MainActor
final class FlowLines {
    nonisolated static let pointCount = 2 * FlowLineLimits.maximumSteps + 1
    nonisolated static let readbackBytes = pointCount * 8 + 16 + 16 + FlowLineLimits.trailCapacity * 8
    static let licHalfLength = 12
    static let licMaximumSide = 1024
    let points: MTLBuffer
    let info: MTLBuffer
    private let tracePipeline: MTLComputePipelineState
    private let drawPipeline: MTLRenderPipelineState
    private let licPipeline: MTLComputePipelineState
    private let metal: MetalDevice
    private(set) var licTexture: MTLTexture?
    private(set) var licKey: LICCacheKey?
    /// Number of LIC passes encoded, for cache tests.
    private(set) var licComputations = 0

    init(metal: MetalDevice) {
        self.metal = metal
        points = metal.device.makeBuffer(length: Self.pointCount * 8, options: .storageModePrivate)!
        info = metal.device.makeBuffer(length: 16, options: .storageModePrivate)!
        points.label = "Frozen streamline"; info.label = "Streamline counts"
        do {
            tracePipeline = try metal.createComputePipeline(computeFunctionName: "traceStreamline")
            licPipeline = try metal.createComputePipeline(computeFunctionName: "computeLIC")
            drawPipeline = try metal.createRenderPipeline(vertexFunctionName: "flowLineVertex", fragmentFunctionName: "lineFragment",
                                                          pixelFormat: .bgra8Unorm, blending: true)
        } catch { fatalError("Flow line pipeline initialization failed: \(error)") }
    }
    /// `seed` is in normalized texture coordinates (y down).
    func encodeTrace(command: MTLCommandBuffer, velocity: MTLTexture, seed: SIMD2<Float>) {
        let encoder = command.makeComputeCommandEncoder()!
        encoder.label = "Trace streamline"
        trace(in:encoder,velocity:velocity,seed:seed)
        encoder.endEncoding()
    }
    func trace(in encoder: MTLComputeCommandEncoder, velocity: MTLTexture, seed: SIMD2<Float>) {
        var seed = seed
        var limits = SIMD4<Float>(FlowLineLimits.stepLength, Float(FlowLineLimits.maximumSteps), FlowLineLimits.negligibleSpeed, 0)
        encoder.setComputePipelineState(tracePipeline)
        encoder.setTexture(velocity, index: 0)
        encoder.setBytes(&seed, length: 8, index: 0)
        encoder.setBuffer(points, offset: 0, index: 1); encoder.setBuffer(info, offset: 0, index: 2)
        encoder.setBytes(&limits, length: 16, index: 3)
        encoder.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
    }
    /// Copies streamline points, counts, tracer state and trail history (readbackBytes) to `buffer`.
    func encodeCopy(command: MTLCommandBuffer, tracer: SeedTracer, to buffer: MTLBuffer, offset: Int) {
        let blit = command.makeBlitCommandEncoder()!
        var at = offset
        for source in [points, info, tracer.state, tracer.history] {
            let length = source === info || source === tracer.state ? 16 : source.length
            blit.copy(from: source, sourceOffset: 0, to: buffer, destinationOffset: at, size: min(length, source.length))
            at += length
        }
        blit.endEncoding()
    }
    func encodeDisplay(command: MTLCommandBuffer, destination: MTLTexture, viewport: MTLViewport, pointSize: SIMD2<Float>,
                       tracer: SeedTracer, streamline: Bool, trail: Bool, streak: Bool = false) {
        let encoder = FieldVisualization.encoder(command: command, destination: destination, viewport: viewport, load: .load)
        draw(in:encoder,pointSize:pointSize,tracer:tracer,streamline:streamline,trail:trail,streak:streak)
        encoder.endEncoding()
    }
    func draw(in encoder: MTLRenderCommandEncoder, pointSize: SIMD2<Float>, tracer: SeedTracer,
              streamline: Bool, trail: Bool, streak: Bool) {
        guard streamline || trail || streak else { return }
        var draw = FlowLineDraw(pointSize: pointSize, streamline: streamline ? 1 : 0, trail: trail ? 1 : 0)
        encoder.setRenderPipelineState(drawPipeline)
        encoder.setVertexBuffer(points, offset: 0, index: 0); encoder.setVertexBuffer(info, offset: 0, index: 1)
        encoder.setVertexBuffer(tracer.state, offset: 0, index: 2); encoder.setVertexBuffer(tracer.history, offset: 0, index: 3)
        encoder.setVertexBytes(&draw, length: MemoryLayout<FlowLineDraw>.stride, index: 4)
        let ring = streak ? tracer.streak : nil
        var order = ring?.order ?? .zero
        encoder.setVertexBuffer(ring?.positions ?? tracer.history, offset: 0, index: 5)
        encoder.setVertexBytes(&order, length: 8, index: 6)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6,
                               instanceCount: 2 * FlowLineLimits.maximumSteps + FlowLineLimits.trailCapacity - 1 + max(0, Int(order.y)-1))
    }
    /// Returns the LIC texture for `key`, computing it into `command` only when the snapshot or the
    /// output size changed. Paused redraws reuse the cache; a Step invalidates it.
    func lic(command: MTLCommandBuffer, velocity: MTLTexture, key: LICCacheKey) -> MTLTexture? {
        if key == licKey, let licTexture { return licTexture }
        let width = max(1, min(Self.licMaximumSide, key.width)), height = max(1, min(Self.licMaximumSide, key.height))
        if licTexture?.width != width || licTexture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .private
            licTexture = metal.device.makeTexture(descriptor: descriptor)
            licTexture?.label = "Engraved LIC layer"
        }
        guard let licTexture, let encoder = command.makeComputeCommandEncoder() else { return nil }
        var parameters = LICParams(outputSize: SIMD2(Float(width), Float(height)), halfLength: UInt32(Self.licHalfLength),
                                   step: FlowLineLimits.stepLength, negligible: FlowLineLimits.negligibleSpeed)
        encoder.label = "Engraved LIC"
        encoder.setComputePipelineState(licPipeline)
        encoder.setTexture(velocity, index: 0); encoder.setTexture(licTexture, index: 1)
        encoder.setBytes(&parameters, length: MemoryLayout<LICParams>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        licKey = key; licComputations += 1
        return licTexture
    }
    func invalidateLIC() { licKey = nil }
}

extension FlowLines {
    /// Decodes a readback produced by `encodeCopy` into a comparison in grid units.
    /// Square grid of side `grid` (the lessons).
    nonisolated static func comparison(from bytes: [UInt8], grid: Double, trailStartStep: Int) -> PathComparison? {
        comparison(from: bytes, grid: SIMD2(grid, grid), trailStartStep: trailStartStep)
    }
    /// Normalized points scale per axis: x by the grid width, y by its height.
    nonisolated static func comparison(from bytes: [UInt8], grid: SIMD2<Double>, trailStartStep: Int) -> PathComparison? {
        guard bytes.count >= readbackBytes else { return nil }
        let maximum = FlowLineLimits.maximumSteps, capacity = FlowLineLimits.trailCapacity
        let points = bytes.values(SIMD2<Float>.self, count: pointCount)
        let info = bytes.values(SIMD2<UInt32>.self, at: pointCount * 8, count: 2)
        let tracer = bytes.values(SeedTracerState.self, at: pointCount * 8 + 16, count: 1)[0]
        let history = bytes.values(SIMD2<Float>.self, at: pointCount * 8 + 32, count: capacity)
        let forward = Int(info[0].x), backward = Int(info[1].x)
        guard forward <= maximum, backward <= maximum, tracer.count >= 1 else { return nil }
        let line = points[(maximum - backward)...(maximum + forward)].map { SIMD2(Double($0.x), Double($0.y)) * grid }
        let count = Int(min(tracer.count, UInt32(capacity))), oldest = Int(tracer.count) > capacity ? Int(tracer.count) % capacity : 0
        let trail = (0..<count).map { history[(oldest + $0) % capacity] }.map { SIMD2(Double($0.x), Double($0.y)) * grid }
        guard line.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), trail.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let departures = trail.map { FlowLineMath.distance(from: $0, toPolyline: line) }
        return PathComparison(streamlinePoints: line.count, trailPoints: trail.count, trailStartStep: trailStartStep,
                              maximumDeparture: departures.max() ?? 0, currentDeparture: departures.last ?? 0,
                              endReasons: (FlowLineMath.endReason(info[0].y), FlowLineMath.endReason(info[1].y)))
    }
}
