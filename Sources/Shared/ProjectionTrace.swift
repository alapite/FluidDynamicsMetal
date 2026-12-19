import Metal
import simd

/// A single selected texel per stage, ordered on the solver queue. A redraw can
/// sample these again, but only for the exact selection and advance that wrote them.
@MainActor
final class OperatorTrace {
    let texture: MTLTexture
    private var id: LabSnapshotID?
    private var origin = MTLOrigin()
    private var written = 0

    init?(device: MTLDevice) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 5, height: 1, mipmapped: false)
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        self.texture = texture
    }
    func begin(id: LabSnapshotID, cell: SIMD2<Int32>) {
        self.id = id
        origin = MTLOrigin(x: Int(cell.x), y: Int(cell.y), z: 0)
        written = 0
    }
    func result(for request: ProbeRequest) -> MTLTexture? {
        id == request.id && written == 5 ? texture : nil
    }
    func recordTransport(previous: MTLTexture, transported: MTLTexture, command: MTLCommandBuffer) {
        copy([previous, transported], command)
    }
    func recordProjection(forced: MTLTexture, confined: MTLTexture, divergence: MTLTexture, command: MTLCommandBuffer) {
        guard written == 2 else { return }
        copy([forced, confined, divergence], command)
    }
    private func copy(_ sources: [MTLTexture], _ command: MTLCommandBuffer) {
        guard let blit = command.makeBlitCommandEncoder() else { return }
        for source in sources {
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
                      sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: texture,
                      destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: written, y: 0, z: 0))
            written += 1
        }
        blit.endEncoding()
    }
}

// Fluid Lab D1–D2: one captured 2D step and its projection diagnostics. Observation only. During the
// captured step the solver copies each stage into the trace's own textures before the slab is reused;
// every later computation, display and readback reads those copies. Nothing here writes a simulation
// texture, so browsing, clearing or restarting cannot change the flow or replay a force.

/// The stored pressure iterations of one captured step and the textures they come from.
@MainActor
final class ProjectionTrace {
    /// Pressure snapshots: the warm-start initializer (0) and after these red or black passes.
    nonisolated static var iterations: [Int] { ProjectionDiagnostics.iterations }
    /// (first texture, second texture, statistics mode), in readback order.
    nonisolated static let requests: [(ProjectionSnapshot, ProjectionSnapshot?, UInt32)] = {
        var list: [(ProjectionSnapshot, ProjectionSnapshot?, UInt32)] = [
            (.start, nil, 1), (.transportedDye, nil, 0), (.transportedVelocity, nil, 1), (.forced, nil, 1), (.confined, nil, 1),
            (.divergence, nil, 0), (.confined, nil, 2), (.corrected, nil, 1), (.corrected, nil, 2)]
        for k in iterations { list += [(.pressure(k), nil, 0), (.pressure(k), .divergence, 3), (.scratch, nil, 2)] }
        return list
    }()
    nonisolated static let bytesPerRequest = 2 * MemoryLayout<SIMD4<Float>>.stride
    nonisolated static var readbackBytes: Int { requests.count * bytesPerRequest }

    let width: Int, height: Int
    private(set) var textures: [ProjectionSnapshot: MTLTexture] = [:]
    let readback: LabReadback<ProjectionDiagnostics>
    private let statistics: MTLComputePipelineState
    private let modes: MTLBuffer
    /// Bytes held by the snapshot textures (rg16Float, and r32Float for pressure: 4 bytes per texel either way).
    var snapshotBytes: Int { textures.count * width * height * 4 }

    init?(metal: MetalDevice, width: Int, height: Int) {
        self.width = width; self.height = height
        guard let statistics = try? metal.createComputePipeline(computeFunctionName: "projectionStatistics"),
              let readback = LabReadback<ProjectionDiagnostics>(metal: metal, bytesPerSlot: Self.readbackBytes, label: "Projection diagnostics"),
              let modes = metal.device.makeBuffer(length: 16, options: .storageModeShared) else { return nil }
        self.statistics = statistics; self.readback = readback; self.modes = modes
        let values: [UInt32] = [0, 1, 2, 3]
        values.withUnsafeBytes { modes.contents().copyMemory(from: $0.baseAddress!, byteCount: 16) }
        var all: [ProjectionSnapshot] = [.start, .transportedDye, .transportedVelocity, .forced, .confined, .divergence, .corrected, .scratch]
        all += Self.iterations.flatMap { [ProjectionSnapshot.pressure($0), .divergenceAfter($0)] }
        for snapshot in all {
            // Pressure snapshots match the solver's single-precision slab so the blit copies are exact.
            var format = MTLPixelFormat.rg16Float
            if case .pressure = snapshot { format = FluidSimulation.pressureFormat }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .private
            guard let texture = metal.device.makeTexture(descriptor: descriptor) else { return nil }
            texture.label = "Projection trace \(snapshot)"
            textures[snapshot] = texture
        }
    }

    /// Copies `source` into the snapshot before the solver reuses the slab. Encoded in step order.
    func record(_ snapshot: ProjectionSnapshot, from source: MTLTexture, command: MTLCommandBuffer) {
        guard let target = textures[snapshot], let blit = command.makeBlitCommandEncoder() else { return }
        blit.copy(from: source, to: target)
        blit.endEncoding()
    }
    /// Records pressure after `passes` red or black passes when that count is stored.
    func recordPressure(after passes: Int, from source: MTLTexture, command: MTLCommandBuffer) {
        if Self.iterations.contains(passes) { record(.pressure(passes), from: source, command: command) }
    }

    func texture(for stage: ProjectionStage, iteration: Int) -> MTLTexture? {
        switch stage {
        case .startVelocity: return textures[.start]
        case .transportedDye: return textures[.transportedDye]
        case .transportedVelocity: return textures[.transportedVelocity]
        case .forcedVelocity: return textures[.forced]
        case .confinedVelocity: return textures[.confined]
        case .divergenceBefore: return textures[.divergence]
        case .pressure: return textures[.pressure(iteration)]
        case .correctedVelocity: return textures[.corrected]
        case .divergenceAfter: return textures[.divergenceAfter(iteration)]
        }
    }

    /// After the captured step: for each stored iteration k forms u* − ∇pₖ with the production gradient
    /// pass, stores its divergence (production divergence pass) for display, and reduces every requested
    /// statistic on the GPU into one readback slot. Reads only trace textures. Returns false when no
    /// readback slot is free.
    @discardableResult
    func encodeDiagnostics(command: MTLCommandBuffer, simulation: FluidSimulation,
                           deliver: @escaping @MainActor (ProjectionDiagnostics?) -> Void) -> Bool {
        let data = simulation.uniform(tuning: .lesson)
        let textures = textures
        let width = width, height = height
        return readback.encode(command: command, write: { buffer, offset in
            for (index, request) in Self.requests.enumerated() {
                if request.1 == .divergence, case let .pressure(k) = request.0, let p = textures[.pressure(k)] {
                    // Production passes on copies: gradient into scratch, then its divergence for display.
                    simulation.pass("gradient", command: command, data: data, sources: [p, textures[.confined]!], destination: textures[.scratch]!)
                    simulation.pass("divergence", command: command, data: data, sources: [textures[.scratch]!], destination: textures[.divergenceAfter(k)]!)
                }
                guard let encoder = command.makeComputeCommandEncoder() else { continue }
                encoder.setComputePipelineState(self.statistics)
                encoder.setTexture(textures[request.0], index: 0)
                encoder.setTexture(textures[request.1 ?? request.0], index: 1)
                encoder.setBuffer(self.modes, offset: Int(request.2) * 4, index: 0)
                encoder.setBuffer(buffer, offset: offset + index * Self.bytesPerRequest, index: 1)
                encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                encoder.endEncoding()
            }
        }, decode: { bytes in Self.decode(bytes, width: width, height: height) }, deliver: deliver)
    }

    nonisolated static func decode(_ bytes: [UInt8], width: Int, height: Int) -> ProjectionDiagnostics? {
        let count = requests.count
        guard bytes.count >= count * bytesPerRequest else { return nil }
        let values = bytes.values(SIMD4<Float>.self, count: 2 * count)
        let cells = width * height, interior = max(0, width - 4) * max(0, height - 4)
        func moments(_ v: SIMD4<Float>, _ n: Int) -> FieldMoments {
            FieldMoments(sum: Double(v.x), sumOfSquares: Double(v.y), minimum: Double(v.z), maximum: Double(v.w), count: n)
        }
        let regions = (0..<count).map { RegionMoments(all: moments(values[2 * $0], cells), interior: moments(values[2 * $0 + 1], interior)) }
        guard regions.allSatisfy({ [$0.all.sum, $0.all.sumOfSquares, $0.interior.sum, $0.interior.sumOfSquares].allSatisfy(\.isFinite) }) else { return nil }
        let k = iterations.count
        return ProjectionDiagnostics(startSpeed: regions[0], dye: regions[1], transportedSpeed: regions[2], forcedSpeed: regions[3],
                                     confinedSpeed: regions[4], storedDivergence: regions[5], divergenceBefore: regions[6],
                                     correctedSpeed: regions[7], divergenceCorrected: regions[8],
                                     pressure: (0..<k).map { regions[9 + 3 * $0] }, residual: (0..<k).map { regions[10 + 3 * $0] },
                                     divergenceAfter: (0..<k).map { regions[11 + 3 * $0] })
    }
}
