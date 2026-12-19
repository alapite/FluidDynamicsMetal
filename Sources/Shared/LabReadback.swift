import Foundation
import Metal

/// Copies completed GPU bytes off the completion thread without sharing the Metal buffer.
private final class LabReadbackStorage: @unchecked Sendable {
    let buffer: MTLBuffer
    let bytesPerSlot: Int
    init(buffer: MTLBuffer, bytesPerSlot: Int) { self.buffer = buffer; self.bytesPerSlot = bytesPerSlot }
    func copy(slot: Int) -> [UInt8] {
        Array(UnsafeRawBufferPointer(start: buffer.contents().advanced(by: slot * bytesPerSlot), count: bytesPerSlot))
    }
}

/// Bounded asynchronous readback shared by the release 2 and 3 tools. At most `slotCount`
/// requests are outstanding; when every slot is busy the caller keeps a pending flag and asks
/// again after the next delivery. Values are decoded from an immutable copy on the completion
/// thread and delivered on the main actor; nil means the command failed.
@MainActor
final class LabReadback<Value: Sendable> {
    static var slotCount: Int { Renderer.MaxBuffers }
    let bytesPerSlot: Int
    private let storage: LabReadbackStorage
    private var freeSlots: [Int]
    /// Test hook: treat the next completion as a failed command.
    var failNextCompletionForTesting = false
    var inFlightCount: Int { Self.slotCount - freeSlots.count }

    init?(metal: MetalDevice, bytesPerSlot: Int, label: String) {
        guard let buffer = metal.device.makeBuffer(length: Self.slotCount * bytesPerSlot, options: .storageModeShared) else { return nil }
        buffer.label = label
        self.bytesPerSlot = bytesPerSlot
        storage = LabReadbackStorage(buffer: buffer, bytesPerSlot: bytesPerSlot)
        freeSlots = Array((0..<Self.slotCount).reversed())
    }

    /// `write` encodes GPU work that fills `bytesPerSlot` bytes of the buffer at the offset.
    /// Returns false, encoding nothing, when no slot is free.
    @discardableResult
    func encode(command: MTLCommandBuffer, write: (MTLBuffer, Int) -> Void,
                decode: @escaping @Sendable ([UInt8]) -> Value?, deliver: @escaping @MainActor (Value?) -> Void) -> Bool {
        guard let slot = freeSlots.popLast() else { return false }
        write(storage.buffer, slot * bytesPerSlot)
        let forcedFailure = failNextCompletionForTesting
        failNextCompletionForTesting = false
        let storage = storage
        command.addCompletedHandler { [weak self] completed in
            let value = completed.status == .completed && !forcedFailure ? decode(storage.copy(slot: slot)) : nil
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.freeSlots.append(slot)
                    deliver(value)
                }
            }
        }
        return true
    }
}

extension Array where Element == UInt8 {
    /// Reinterprets little-endian bytes as `count` values of `T` starting at `offset`.
    func values<T>(_: T.Type, at offset: Int = 0, count: Int) -> [T] {
        withUnsafeBytes { raw in
            (0..<count).map { raw.loadUnaligned(fromByteOffset: offset + $0 * MemoryLayout<T>.stride, as: T.self) }
        }
    }
}
