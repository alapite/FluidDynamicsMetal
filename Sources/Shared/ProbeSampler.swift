import Foundation
import Metal
import simd

/// What one probe dispatch samples. `grid` is the texture size at encode time.
struct ProbeRequest: Equatable, Sendable {
    let id: LabSnapshotID
    let cell: SIMD2<Int32>
    let grid: SIMD2<Int32>
}

/// GPU ABI: matches ProbeRequestData in Shaders.metal.
private struct ProbeRequestData {
    var cell: SIMD2<UInt32>
    var slot: UInt32
    var padding: UInt32 = 0
}

/// Copies a completed GPU result off the completion thread without sharing the Metal buffer.
private final class ProbeResultStorage: @unchecked Sendable {
    let buffer: MTLBuffer
    init(buffer: MTLBuffer) { self.buffer = buffer }
    func read(slot: Int) -> ProbeRawSample {
        buffer.contents().advanced(by: slot * MemoryLayout<ProbeRawSample>.stride)
            .assumingMemoryBound(to: ProbeRawSample.self).pointee
    }
}

enum ProbeSamplerError: Error { case resultBufferUnavailable }

/// Samples one cell of the current velocity and final curl, with its four neighbours and the
/// adaptive colour-scale extents, without any synchronous CPU readback. Outstanding work is
/// bounded by `slotCount`; when every slot is busy only the newest request is retained.
@MainActor
final class ProbeSampler {
    static let slotCount = Renderer.MaxBuffers
    private let pipeline: MTLComputePipelineState
    private let storage: ProbeResultStorage
    private var freeSlots: [Int]
    private(set) var pendingRequest: ProbeRequest?
    /// Test hook: treat the next completion as a failed command.
    var failNextCompletionForTesting = false
    /// Test hook: hold completed outcomes instead of delivering them, to reorder delivery.
    var holdsCompletionsForTesting = false
    private(set) var heldCompletionsForTesting: [(ProbeOutcome, @MainActor (ProbeOutcome) -> Void)] = []

    var inFlightCount: Int { Self.slotCount - freeSlots.count }

    init(metal: MetalDevice) throws {
        pipeline = try metal.createComputePipeline(computeFunctionName: "sampleProbe")
        guard let buffer = metal.device.makeBuffer(length: Self.slotCount * MemoryLayout<ProbeRawSample>.stride,
                                                   options: .storageModeShared) else {
            throw ProbeSamplerError.resultBufferUnavailable
        }
        buffer.label = "Probe results"
        storage = ProbeResultStorage(buffer: buffer)
        freeSlots = Array((0..<Self.slotCount).reversed())
    }

    /// Encodes after the step and presentation already in `command`. Returns false, retaining the
    /// request as pending, when no slot is free.
    @discardableResult
    func encode(_ request: ProbeRequest, command: MTLCommandBuffer, velocity: MTLTexture, curl: MTLTexture,
                pressure: MTLTexture? = nil, stages: MTLTexture? = nil,
                statistics: MTLBuffer, deliver: @escaping @MainActor (ProbeOutcome) -> Void) -> Bool {
        guard ProbeMath.contains(cell: request.cell, grid: request.grid),
              velocity.width == Int(request.grid.x), velocity.height == Int(request.grid.y) else {
            deliver(.failed(request.id))
            return true
        }
        guard let slot = freeSlots.popLast() else {
            pendingRequest = request
            return false
        }
        // This request is the newest; anything retained earlier is superseded.
        pendingRequest = nil
        guard let encoder = command.makeComputeCommandEncoder() else {
            freeSlots.append(slot)
            deliver(.failed(request.id))
            return true
        }
        var data = ProbeRequestData(cell: SIMD2(UInt32(request.cell.x), UInt32(request.cell.y)), slot: UInt32(slot))
        encoder.label = "Probe sample"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(velocity, index: 0)
        encoder.setTexture(curl, index: 1)
        encoder.setTexture(pressure ?? curl, index: 2)
        encoder.setTexture(stages ?? curl, index: 3)
        data.padding = stages == nil ? 0 : 1
        encoder.setBuffer(statistics, offset: 0, index: 0)
        encoder.setBuffer(storage.buffer, offset: 0, index: 1)
        encoder.setBytes(&data, length: MemoryLayout<ProbeRequestData>.stride, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        let forcedFailure = failNextCompletionForTesting
        failNextCompletionForTesting = false
        let storage = storage
        let hasPressure = pressure != nil
        command.addCompletedHandler { [weak self] completed in
            // Copy immutable values here; publish on the main actor only.
            let succeeded = completed.status == .completed && !forcedFailure
            let raw = succeeded ? storage.read(slot: slot) : nil
            let outcome = raw.map { ProbeMath.reading(from: $0, id: request.id, cell: request.cell, grid: request.grid,
                                                      hasPressure: hasPressure) }
                ?? .failed(request.id)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.freeSlots.append(slot)
                    if self.holdsCompletionsForTesting {
                        self.heldCompletionsForTesting.append((outcome, deliver))
                    } else {
                        deliver(outcome)
                    }
                }
            }
        }
        return true
    }

    /// Removes and returns the retained newest request, if any.
    func takePendingRequest() -> ProbeRequest? {
        defer { pendingRequest = nil }
        return pendingRequest
    }
    func clearPendingRequest() { pendingRequest = nil }

    /// Test hook: deliver held outcomes in the given order of indices.
    func releaseHeldCompletionsForTesting(order: [Int]) {
        let held = heldCompletionsForTesting
        heldCompletionsForTesting.removeAll()
        for index in order where held.indices.contains(index) { held[index].1(held[index].0) }
    }
}
