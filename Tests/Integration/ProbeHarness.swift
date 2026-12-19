import Foundation
import MetalKit

/// Speed-and-spin probe checks against the freshly built app metallib.
/// Usage: probe-check <default.metallib> <mode> [output-directory]
@main
@MainActor
struct ProbeHarness {
    static func main() throws {
        let device = MTLCreateSystemDefaultDevice()!
        let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
        let check = ProbeCheck(device: device, library: library)
        let output = CommandLine.arguments.count > 3 ? URL(fileURLWithPath: CommandLine.arguments[3]) : nil
        switch CommandLine.arguments[2] {
        case "fixtures": try check.fixtures()
        case "seeded-pairs": try check.seededPairs()
        case "sampler": try check.sampler()
        case "legends": try check.legends()
        case "regression": try check.regression()
        case "timing": try check.timing()
        default: fatalError("Unknown probe check \(CommandLine.arguments[2])")
        }
        _ = output
    }
}

func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
    if !condition() {
        FileHandle.standardError.write(("FAIL: " + message() + "\n").data(using: .utf8)!)
        exit(1)
    }
}

@MainActor
final class ProbeCheck {
    let device: MTLDevice
    let library: MTLLibrary
    let metal: MetalDevice
    let n = ExperimentRecipes.gridSize
    var grid: SIMD2<Int32> { SIMD2(Int32(n), Int32(n)) }

    init(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        self.library = library
        metal = MetalDevice(device: device, library: library)
    }

    func finish(_ command: MTLCommandBuffer) {
        command.commit(); command.waitUntilCompleted()
        require(command.status == .completed, "GPU failure: \(String(describing: command.error))")
    }

    /// Storage-component rg16Float texture with exactly representable values.
    func texture(_ values: [SIMD2<Float>], width: Int? = nil, height: Int? = nil) -> MTLTexture {
        let w = width ?? n, h = height ?? n
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        let halves = values.flatMap { [Float16($0.x), Float16($0.y)] }
        halves.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4)
        }
        return texture
    }

    func read(_ texture: MTLTexture) -> [SIMD2<Float>] {
        let w = texture.width, h = texture.height
        let buffer = device.makeBuffer(length: w * h * 4, options: .storageModeShared)!
        let command = metal.newCommandBuffer()
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        finish(command)
        if texture.pixelFormat == .r32Float {    // pressure: one float per texel
            let floats = buffer.contents().bindMemory(to: Float.self, capacity: w * h)
            return (0..<(w * h)).map { SIMD2(floats[$0], 0) }
        }
        let halves = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 2)
        return (0..<(w * h)).map { SIMD2(Float(halves[2 * $0]), Float(halves[2 * $0 + 1])) }
    }

    /// Runs the production `vorticity` fragment shader exactly as FluidSimulation does.
    func productionCurl(_ velocity: MTLTexture) -> [Float] {
        let simulation = FluidSimulation(width: velocity.width, height: velocity.height, metal: metal)
        let command = metal.newCommandBuffer()
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: velocity, to: simulation.velocity.ping)
        blit.endEncoding()
        simulation.encodeFinalCurl(command: command, data: simulation.uniform(tuning: .lesson))
        finish(command)
        return read(simulation.finalCurl.ping).map(\.x)
    }

    // MARK: A1 fixtures

    enum Fixture: String, CaseIterable {
        case translation, anticlockwise, clockwise, saddle
        /// Mathematical (u, v) at integer coordinates x = column − 128, y = 127 − row.
        func velocity(x: Float, y: Float) -> SIMD2<Float> {
            switch self {
            case .translation: return SIMD2(3, 4)
            case .anticlockwise: return SIMD2(-y, x)
            case .clockwise: return SIMD2(y, -x)
            case .saddle: return SIMD2(x, -y)
            }
        }
        var expectedCurl: Float { [0, 2, -2, 0][Self.allCases.firstIndex(of: self)!] }
    }

    func fixtureField(_ fixture: Fixture) -> [SIMD2<Float>] {
        var values = [SIMD2<Float>](repeating: .zero, count: n * n)
        for row in 0..<n { for column in 0..<n {
            let math = fixture.velocity(x: Float(column - 128), y: Float(127 - row))
            values[row * n + column] = SIMD2(math.x, -math.y)   // storage is y-down
        } }
        return values
    }

    func fixtures() throws {
        var report: [String] = []
        for fixture in Fixture.allCases {
            let storage = fixtureField(fixture)
            let input = texture(storage)
            let quantized = read(input)
            require(quantized == storage, "\(fixture) fixture must be exactly representable in half precision")
            let curl = productionCurl(input)
            var checked = 0, rejected = 0
            for row in 0..<n { for column in 0..<n {
                let cell = SIMD2<Int32>(Int32(column), Int32(row))
                guard ProbeMath.hasCentredStencil(cell: cell, grid: grid) else { rejected += 1; continue }
                let math = { (c: Int, r: Int) in ProbeMath.mathVector(fromStorage: quantized[r * self.n + c]) }
                let reference = ProbeMath.referenceCurl(left: math(column - 1, row), right: math(column + 1, row),
                                                        bottom: math(column, row + 1), top: math(column, row - 1))
                let production = ProbeMath.mathCurl(fromStorage: curl[row * n + column])
                require(reference == fixture.expectedCurl, "\(fixture) reference curl \(reference) at \(cell)")
                require(production == fixture.expectedCurl, "\(fixture) production curl \(production) at \(cell); expected exactly \(fixture.expectedCurl)")
                checked += 1
            } }
            require(checked == (n - 2) * (n - 2) && rejected == 4 * n - 4, "\(fixture) stencil coverage \(checked)/\(rejected)")
            report.append("\(fixture.rawValue): \(checked) interior cells exactly \(fixture.expectedCurl); \(rejected) edge cells rejected")
        }
        // The edge must be rejected rather than reported: the clamped production stencil is wrong there.
        let edgeCurl = ProbeMath.mathCurl(fromStorage: productionCurl(texture(fixtureField(.anticlockwise)))[127 * n])
        require(edgeCurl != 2, "Clamped edge stencil unexpectedly matched the analytic value")
        require(!ProbeMath.hasCentredStencil(cell: SIMD2(0, 127), grid: grid), "Column 0 must be rejected")
        require(!ProbeMath.hasCentredStencil(cell: SIMD2(255, 127), grid: grid), "Column 255 must be rejected")
        require(!ProbeMath.hasCentredStencil(cell: SIMD2(127, 0), grid: grid), "Row 0 must be rejected")
        require(!ProbeMath.hasCentredStencil(cell: SIMD2(127, 255), grid: grid), "Row 255 must be rejected")
        require(ProbeMath.hasCentredStencil(cell: SIMD2(1, 254), grid: grid), "Cell (1, 254) is interior")
        report.append("edge (0,127) production clamped value \(edgeCurl) ≠ 2 → rejected as unavailable")
        report.forEach { print($0) }
        print("PASS: fixtures")
    }

    // MARK: A1 seeded pairs

    struct CellValues {
        let cell: SIMD2<Int32>
        let velocity: SIMD2<Float>
        let curl: Float
        var speed: Float { simd_length(velocity) }
    }

    func seededFields(_ pair: RotationPair, steps: Int = 0) -> (velocity: [SIMD2<Float>], curl: [Float]) {
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let mode = SimulationMode.experiment(.interactingVortices)
        let command = metal.newCommandBuffer()
        simulation.encodeReset(command: command, mode: mode, adjustment: .rotation(pair))
        finish(command)
        for step in 0..<steps {
            let command = metal.newCommandBuffer()
            simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: .rotation(pair), step: step)
            finish(command)
        }
        return (read(simulation.velocity.ping), read(simulation.finalCurl.ping).map(\.x))
    }

    func values(_ fields: (velocity: [SIMD2<Float>], curl: [Float]), _ cell: SIMD2<Int32>) -> CellValues {
        let index = Int(cell.y) * n + Int(cell.x)
        return CellValues(cell: cell, velocity: ProbeMath.mathVector(fromStorage: fields.velocity[index]),
                          curl: ProbeMath.mathCurl(fromStorage: fields.curl[index]))
    }

    func describe(_ v: CellValues) -> String {
        "cell (\(v.cell.x), \(v.cell.y)) u=\(v.velocity.x) v=\(v.velocity.y) speed=\(v.speed) curl=\(v.curl)"
    }

    func seededPairs() throws {
        var lines: [String] = []
        for pair in RotationPair.allCases {
            let fields = seededFields(pair)
            for vortex in ProbeVortex.allCases {
                // Scan: core is the largest |curl| within six cells of the nominal seed centre.
                let nominal = ExperimentRecipes.vortexCenters[vortex.rawValue] * Float(n) - 0.5
                var core: CellValues?
                for row in Int(nominal.y) - 6...Int(nominal.y) + 6 { for column in Int(nominal.x) - 6...Int(nominal.x) + 6 {
                    let candidate = values(fields, SIMD2(Int32(column), Int32(row)))
                    if core == nil || abs(candidate.curl) > abs(core!.curl) { core = candidate }
                } }
                // Rim: the fastest cell on the core's row, moving away from the other vortex,
                // between 0.75 and 1.25 Gaussian widths out.
                let direction: Int32 = vortex == .left ? -1 : 1
                let width = ExperimentRecipes.vortexSigma * Float(n)
                var rim: CellValues?
                for offset in Int32((0.75 * width).rounded())...Int32((1.25 * width).rounded()) {
                    let candidate = values(fields, SIMD2(core!.cell.x + direction * offset, core!.cell.y))
                    if rim == nil || candidate.speed > rim!.speed { rim = candidate }
                }
                let verifiedCore = values(fields, VerifiedProbeCells.cell(.core, vortex: vortex))
                let verifiedRim = values(fields, VerifiedProbeCells.cell(.rim, vortex: vortex))
                lines.append("\(pair) \(vortex) scan core: \(describe(core!))")
                lines.append("\(pair) \(vortex) scan rim:  \(describe(rim!))")
                lines.append("\(pair) \(vortex) verified core: \(describe(verifiedCore))")
                lines.append("\(pair) \(vortex) verified rim:  \(describe(verifiedRim))")
                // The verified cells must be the scan result or at least as clear a contrast, and the
                // contrast must survive the three-significant-figure rounding shown to learners.
                func rounded(_ value: Float) -> Float { Float(ProbeMath.format(value, signed: false))! }
                require(ProbeMath.hasCentredStencil(cell: verifiedCore.cell, grid: grid) &&
                        ProbeMath.hasCentredStencil(cell: verifiedRim.cell, grid: grid), "Verified cells must be interior")
                require(rounded(verifiedRim.speed) > rounded(verifiedCore.speed),
                        "\(pair) \(vortex): rim speed must exceed core speed after rounding")
                require(rounded(abs(verifiedRim.curl)) < rounded(abs(verifiedCore.curl)),
                        "\(pair) \(vortex): rim |curl| must be below core |curl| after rounding")
                require(abs(verifiedCore.curl) >= 0.95 * abs(core!.curl),
                        "\(pair) \(vortex): verified core must be within 5% of the scanned peak |curl|")
                require(verifiedRim.speed >= 0.95 * rim!.speed,
                        "\(pair) \(vortex): verified rim must be within 5% of the scanned rim speed")
                let expectedSign: Float = vortex == .left || pair == .same ? -1 : 1
                require(verifiedCore.curl * expectedSign > 0, "\(pair) \(vortex): core sign must be \(expectedSign)")
            }
        }
        lines.forEach { print($0) }
        print("PASS: seeded-pairs")
    }

    // MARK: A3 sampling bridge through the production Renderer (hidden view: no drawable)

    func spin(until condition: () -> Bool, _ what: String, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            require(Date() < deadline, "Timed out waiting for \(what)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
    }
    func drainGPU() {
        let command = metal.newCommandBuffer(); command.commit(); command.waitUntilCompleted()
    }

    func vortexRenderer(_ pair: RotationPair = .same) -> (Renderer, MTKView) {
        let view = MTKView(frame: .zero, device: device)
        let renderer = Renderer(metalView: view, metal: metal)
        renderer.selectMode(.experiment(.interactingVortices))
        if pair != .same { renderer.setExperimentAdjustment(.rotation(pair)) }
        return (renderer, view)
    }

    /// Checks one published reading against an independent readback of the same textures.
    func checkAgainstReadback(_ renderer: Renderer, _ reading: ProbeReading, _ label: String) -> Float {
        drainGPU()
        let velocity = read(renderer.simulation.velocity.ping), curl = read(renderer.simulation.finalCurl.ping).map(\.x)
        let c = Int(reading.cell.x), r = Int(reading.cell.y)
        let math = { (c: Int, r: Int) in ProbeMath.mathVector(fromStorage: velocity[r * self.n + c]) }
        require(reading.velocity == math(c, r), "\(label): velocity differs from texture readback")
        require(reading.curl == ProbeMath.mathCurl(fromStorage: curl[r * n + c]), "\(label): curl must be finalCurl.ping")
        let stencil = reading.stencil!
        require(stencil.left == math(c - 1, r) && stencil.right == math(c + 1, r) &&
                stencil.top == math(c, r - 1) && stencil.bottom == math(c, r + 1), "\(label): neighbour components differ")
        // The displayed stencil, recomputed from returned components, agrees with the stored half value.
        let error = abs(reading.stencilCurl! - reading.curl!)
        let halfStep = Float(Float16(reading.curl!).ulp)
        require(error <= halfStep, "\(label): stencil \(reading.stencilCurl!) vs solver \(reading.curl!) exceeds half ulp \(halfStep)")
        return error
    }

    func sampler() throws {
        var report: [String] = []
        // Disabled tools allocate and run nothing.
        let (idle, _) = vortexRenderer()
        idle.requestSingleStep()
        spin(until: { idle.state.stepCount == 1 }, "idle step")
        require(idle.probeSampler == nil, "Probe sampler must not exist until Inspect is used")

        let (renderer, _) = vortexRenderer()
        renderer.setInspecting(true)
        let sampler = renderer.probeSampler!
        require(renderer.jumpProbe(to: .core), "Core jump")
        spin(until: { renderer.state.lab.current != nil }, "step-0 core reading")
        var reading = renderer.state.lab.current!
        require(reading.id.step == 0 && reading.cell == VerifiedProbeCells.cell(.core, vortex: .left), "Step-0 core identity")
        var maxError = checkAgainstReadback(renderer, reading, "step 0 core")
        require(renderer.state.stepCount == 0, "Sampling while paused must not advance")

        renderer.requestSingleStep()
        spin(until: { renderer.state.lab.current?.id.step == 1 }, "step-1 reading after Step")
        reading = renderer.state.lab.current!
        maxError = max(maxError, checkAgainstReadback(renderer, reading, "step 1 core"))
        report.append("step 0/1 core readings equal texture readback; stencil max |Δω| = \(maxError)")

        // Rapid movement: only the final selection is ever published.
        for column in Int32(60)..<Int32(90) { renderer.selectProbeCell(SIMD2(column, 127)) }
        spin(until: { renderer.state.lab.current?.cell == SIMD2(89, 127) && sampler.inFlightCount == 0 }, "final rapid selection")
        maxError = max(maxError, checkAgainstReadback(renderer, renderer.state.lab.current!, "rapid final"))
        report.append("30 rapid selections: final cell published, \(sampler.inFlightCount) slots in flight afterwards")

        // Delayed and out-of-order completion: an older step cannot replace a newer one.
        sampler.holdsCompletionsForTesting = true
        renderer.requestProbeSample()                    // step 1
        renderer.requestSingleStep()                     // samples step 2
        spin(until: { sampler.heldCompletionsForTesting.count == 2 }, "two held completions")
        require(renderer.state.lab.current?.id.step == 1, "Held completions must not publish")
        sampler.holdsCompletionsForTesting = false
        sampler.releaseHeldCompletionsForTesting(order: [1, 0])
        spin(until: { sampler.inFlightCount == 0 }, "slots returned")
        require(renderer.state.lab.current?.id.step == 2, "Out-of-order older result replaced newer: \(String(describing: renderer.state.lab.current?.id))")
        report.append("out-of-order completions: step 2 kept, step 1 rejected")

        // Simulated failed command clears stale output and keeps the scene usable.
        sampler.failNextCompletionForTesting = true
        renderer.selectProbeCell(SIMD2(100, 100))
        spin(until: { renderer.state.lab.unavailable }, "failure published")
        require(renderer.state.lab.current == nil, "A failed sample must not leave stale values")
        renderer.selectProbeCell(SIMD2(101, 100))
        spin(until: { renderer.state.lab.current != nil }, "recovery after failure")
        report.append("simulated failed command: output cleared, next selection recovers")

        // Cold restart: a completion encoded before restart is obsolete.
        sampler.holdsCompletionsForTesting = true
        renderer.requestProbeSample()
        spin(until: { sampler.heldCompletionsForTesting.count >= 1 }, "pre-restart completion held")
        let staleGeneration = renderer.state.lab.snapshotGeneration
        renderer.restartCurrentSimulation()
        spin(until: { sampler.heldCompletionsForTesting.count >= 2 }, "post-restart completion held")
        sampler.holdsCompletionsForTesting = false
        sampler.releaseHeldCompletionsForTesting(order: [1, 0])
        spin(until: { sampler.inFlightCount == 0 }, "slots after restart")
        let afterRestart = renderer.state.lab.current!
        require(afterRestart.id.generation != staleGeneration && afterRestart.id.step == 0, "Restart must publish only the new generation")
        maxError = max(maxError, checkAgainstReadback(renderer, afterRestart, "after restart"))
        report.append("cold restart: stale generation \(staleGeneration) rejected; step-0 reading of generation \(afterRestart.id.generation) accepted")

        // Pin waits for the represented step, then B moves without changing A.
        renderer.jumpProbe(to: .core)
        spin(until: { renderer.state.lab.current?.cell == VerifiedProbeCells.cell(.core, vortex: .left) }, "core before pin")
        renderer.pinProbe()
        spin(until: { renderer.state.lab.pinned != nil }, "pin")
        renderer.jumpProbe(to: .rim)
        spin(until: { renderer.state.lab.current?.cell == VerifiedProbeCells.cell(.rim, vortex: .left) }, "rim after pin")
        let a = renderer.state.lab.pinned!, b = renderer.state.lab.current!
        require(a.id.step == b.id.step && renderer.state.lab.comparisonIsSameStep, "A and B must share a step")
        require(b.speed > a.speed && abs(b.curl!) < abs(a.curl!), "Rim must be faster and spin less than core")
        report.append(String(format: "pinned core A speed %.4f |ω| %.4f vs rim B speed %.4f |ω| %.4f at step %d",
                             a.speed, abs(a.curl!), b.speed, abs(b.curl!), b.id.step))

        // Running: one sample per accepted step with bounded slots and no drawable.
        renderer.togglePause()
        let view = MTKView(frame: .zero, device: device)
        var peak = 0
        for _ in 0..<40 {
            renderer.draw(in: view)
            peak = max(peak, sampler.inFlightCount)
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        renderer.togglePause()
        spin(until: { sampler.inFlightCount == 0 && renderer.state.lab.current?.id.step == renderer.state.stepCount }, "running samples drained")
        require(peak <= ProbeSampler.slotCount, "In-flight probes exceeded slots")
        maxError = max(maxError, checkAgainstReadback(renderer, renderer.state.lab.current!, "running final"))
        report.append("running 40 steps without drawable: peak \(peak)/\(ProbeSampler.slotCount) slots, final step \(renderer.state.stepCount) published, 0 leaked")

        // Opposite rotation: the right core reverses sign.
        renderer.setExperimentAdjustment(.rotation(.opposite))
        renderer.setProbeVortex(.right)
        renderer.jumpProbe(to: .core)
        spin(until: { renderer.state.lab.current?.cell == VerifiedProbeCells.cell(.core, vortex: .right) }, "opposite right core")
        let right = renderer.state.lab.current!
        require(right.curl! > 0, "Reversed right vortex must spin anticlockwise")
        report.append("opposite rotation right core ω = \(right.curl!) (anticlockwise)")
        report.append("maximum |stencil − solver| over all checked readings = \(maxError) (≤ one half-precision ulp each)")
        report.forEach { print($0) }
        print("PASS: sampler")
    }

    // MARK: A4 legends, locks and glyphs

    func render(field: DisplayField, velocity: [SIMD2<Float>]? = nil, curl: [SIMD2<Float>]? = nil,
                locks: SIMD2<Float>, glyphs: [ProbeGlyph] = []) -> [SIMD4<Float>] {
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let visualization = FieldVisualization(metal: metal)
        let command = metal.newCommandBuffer()
        Slab.clearInitialFields(simulation.allTextures, commandBuffer: command)
        let blit = command.makeBlitCommandEncoder()!
        if let velocity { blit.copy(from: texture(velocity), to: simulation.velocity.ping) }
        if let curl { blit.copy(from: texture(curl), to: simulation.finalCurl.ping) }
        blit.endEncoding()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: n, height: n, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
        let target = device.makeTexture(descriptor: descriptor)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(n), height: Double(n), znear: 0, zfar: 1)
        visualization.encodeField(command: command, simulation: simulation, destination: target, viewport: viewport, field: field, scaleLocks: locks)
        visualization.encodeProbeGlyphs(command: command, destination: target, viewport: viewport, pointSize: SIMD2(Float(n), Float(n)), glyphs: glyphs)
        finish(command)
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        bytes.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: n * 4, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0) }
        return (0..<(n * n)).map { SIMD4(Float(bytes[4 * $0 + 2]), Float(bytes[4 * $0 + 1]), Float(bytes[4 * $0]), Float(bytes[4 * $0 + 3])) / 255 }
    }
    func close(_ a: SIMD4<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 2.5 / 255) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance && abs(a.z - b.z) <= tolerance && a.w.isFinite
    }

    func legends() throws {
        var report: [String] = []
        let palette = DisplayField.velocity.palette
        // Speed 0.5 everywhere, with a 16×16 block at speed `peak` in the corner.
        func speeds(peak: Float) -> [SIMD2<Float>] {
            (0..<(n * n)).map { ($0 % n < 16 && $0 / n < 16) ? SIMD2(peak, 0) : SIMD2(0.5, 0) }
        }
        let probe = 128 * n + 128, block = 4 * n + 4
        let autoOne = render(field: .velocity, velocity: speeds(peak: 1), locks: .zero)
        require(close(autoOne[probe], palette[1]), "Auto t=0.5 must match legend midpoint \(palette[1]): \(autoOne[probe])")
        require(close(autoOne[block], palette[2]), "Auto maximum must match legend end \(palette[2]): \(autoOne[block])")
        let autoTwo = render(field: .velocity, velocity: speeds(peak: 2), locks: .zero)
        require(!close(autoTwo[probe], palette[1]), "Auto must adapt when the maximum changes")
        let locked = render(field: .velocity, velocity: speeds(peak: 2), locks: SIMD2(1, 0))
        require(close(locked[probe], SIMD3(autoOne[probe].x, autoOne[probe].y, autoOne[probe].z), 1.5 / 255), "Locked speed must keep the same colour for the same speed")
        let blockPixels = (0..<16).flatMap { r in (0..<16).map { locked[r * n + $0] } }
        let darkened = blockPixels.filter { close($0, palette[2] * 0.55, 3 / 255) }.count
        let plain = blockPixels.filter { close($0, palette[2]) }.count
        require(darkened > 40 && plain > 40, "Clipped values must be striped (\(darkened) dark, \(plain) plain)")
        require(close(render(field: .velocity, velocity: speeds(peak: 1), locks: SIMD2(1, 0))[block], palette[2]),
                "Exactly the locked maximum is not clipped")
        report.append("speed: Auto midpoint/end match legend palette; Lock keeps colour when max 1→2; clipped block striped \(darkened)/256")
        // Curl: symmetric lock and zero fields stay finite.
        let curlPalette = DisplayField.vorticity.palette
        let zeroAuto = render(field: .vorticity, curl: [SIMD2<Float>](repeating: .zero, count: n * n), locks: .zero)
        let zeroLocked = render(field: .vorticity, curl: [SIMD2<Float>](repeating: .zero, count: n * n), locks: SIMD2(0, LabScale.lockExtent(capturing: 0)))
        require(close(zeroAuto[probe], curlPalette[1]) && close(zeroLocked[probe], curlPalette[1]), "Zero curl must be the finite neutral colour")
        let raw: [SIMD2<Float>] = (0..<(n * n)).map { $0 % n < 128 ? SIMD2(-0.25, 0) : SIMD2(0.25, 0) }
        let curlLocked = render(field: .vorticity, curl: raw, locks: SIMD2(0, 0.25))
        // Storage −0.25 is mathematical +0.25: anticlockwise blue; storage +0.25 is clockwise orange.
        require(close(curlLocked[128 * n + 10], curlPalette[2]) && close(curlLocked[128 * n + 200], curlPalette[0]),
                "Locked curl ends must match the legend: blue anticlockwise, orange clockwise")
        report.append("curl: zero field neutral and finite (Auto and Lock fallback 1); symmetric lock ends match legend")
        // Glyphs: a long arrow with zero spin, a signed static arc and nothing outside the anchor.
        let centre = LabProbeGeometry.normalizedCentre(of: SIMD2(128, 128), grid: grid)
        let zeroSpin = render(field: .density, locks: .zero, glyphs: [
            ProbeGlyph(centre: centre, direction: SIMD2(1, 0), length: 56, radius: 0, phase: 0, spin: 0, kind: 1, alpha: 1),
            ProbeGlyph(centre: centre, direction: SIMD2(1, 0), length: 0, radius: 14, phase: 0, spin: 0, kind: 0, alpha: 1)])
        require(zeroSpin[128 * n + 128 + 50].x > 0.8, "Long arrow must reach 50 points from the anchor")
        require(zeroSpin[128 * n + 128 - 14].x > 0.8, "Wheel ring at the anchor")
        require(zeroSpin[20 * n + 20].x < 0.01, "Glyphs stay at the anchor")
        func colouredPixels(_ spin: Float) -> (blue: Int, orange: Int) {
            let image = render(field: .density, locks: .zero, glyphs: [ProbeGlyph(centre: centre, direction: SIMD2(1, 0), length: 0,
                                                                                    radius: 14, phase: 0, spin: spin, kind: 0, alpha: 1)])
            return (image.filter { $0.z > 0.8 && $0.x < 0.6 }.count, image.filter { $0.x > 0.8 && $0.z < 0.4 }.count)
        }
        let positive = colouredPixels(0.05), negative = colouredPixels(-0.05), none = colouredPixels(0)
        require(positive.blue > 20 && positive.orange == 0, "Positive spin arc must be blue: \(positive)")
        require(negative.orange > 20 && negative.blue == 0, "Negative spin arc must be orange: \(negative)")
        require(none.blue == 0 && none.orange == 0, "Zero spin has no signed arc")
        report.append("glyphs: 56-pt arrow with zero-spin wheel; signed arcs blue \(positive.blue)px / orange \(negative.orange)px; zero spin unsigned")
        report.forEach { print($0) }
        print("PASS: legends")
    }

    // MARK: Gate check: read-only diagnostics do not change simulation or tracers

    func snapshot(_ renderer: Renderer) -> [UInt8] {
        drainGPU()
        let simulation = renderer.simulation!
        var bytes: [UInt8] = []
        for texture in [simulation.velocity.ping!, simulation.density.ping!, simulation.finalCurl.ping!, simulation.pressure.ping!] {
            bytes += read(texture).withUnsafeBytes { Array($0) }
        }
        for buffer in [simulation.particles.positions, simulation.particles.history] {
            let shared = device.makeBuffer(length: buffer.length, options: .storageModeShared)!
            let command = metal.newCommandBuffer(); let blit = command.makeBlitCommandEncoder()!
            blit.copy(from: buffer, sourceOffset: 0, to: shared, destinationOffset: 0, size: buffer.length); blit.endEncoding(); finish(command)
            bytes += Array(UnsafeRawBufferPointer(start: shared.contents(), count: buffer.length))
        }
        return bytes
    }

    func regression() throws {
        let (plain, view) = vortexRenderer()
        let (inspected, _) = vortexRenderer()
        inspected.setInspecting(true)
        inspected.jumpProbe(to: .core)
        inspected.setScaleLock(.curl, locked: false)
        spin(until: { inspected.state.lab.current != nil }, "initial reading")
        var lines: [String] = []
        plain.togglePause(); inspected.togglePause()
        var step = 0
        for checkpoint in [0, 1, 100, 600] {
            while step < checkpoint {
                plain.draw(in: view); inspected.draw(in: view); step += 1
                if step % 50 == 0 { inspected.jumpProbe(to: step % 100 == 0 ? .core : .rim) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.0005))
            }
            require(plain.state.stepCount == checkpoint && inspected.state.stepCount == checkpoint, "Step counts diverged at \(checkpoint)")
            let a = snapshot(plain), b = snapshot(inspected)
            require(a == b, "Inspect changed simulation or tracer state at step \(checkpoint)")
            lines.append("step \(checkpoint): velocity, dye, curl, pressure, particle positions and history bitwise identical (\(a.count) bytes)")
        }
        require(plain.probeSampler == nil, "Disabled probe allocated a sampler")
        spin(until: { inspected.probeSampler?.inFlightCount == 0 }, "final probe drain")
        lines.forEach { print($0) }
        print("PASS: regression")
    }

    // MARK: Gate timing: probe GPU budget (run without MTL_DEBUG_LAYER, optimized build)

    /// One frame = production step + presentation into the same offscreen drawable, optionally
    /// with the probe sample and glyphs. Returns GPU milliseconds per frame for `steps` frames.
    func timedRun(probe: Bool, steps: Int, target: MTLTexture) -> [Double] {
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let visualization = FieldVisualization(metal: metal)
        let sampler = probe ? try! ProbeSampler(metal: metal) : nil
        let mode = SimulationMode.experiment(.interactingVortices), adjustment = ExperimentAdjustment.rotation(.same)
        let reset = metal.newCommandBuffer()
        simulation.encodeReset(command: reset, mode: mode, adjustment: adjustment); finish(reset)
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(target.width), height: Double(target.height), znear: 0, zfar: 1)
        let pointSize = SIMD2<Float>(Float(target.width) / 2, Float(target.height) / 2)
        let cell = VerifiedProbeCells.cell(.core, vortex: .left)
        let glyphs = [ProbeGlyph(centre: LabProbeGeometry.normalizedCentre(of: cell, grid: grid), direction: SIMD2(1, 0), length: 40,
                                 radius: 0, phase: 0, spin: 0, kind: 1, alpha: 1),
                      ProbeGlyph(centre: LabProbeGeometry.normalizedCentre(of: cell, grid: grid), direction: SIMD2(1, 0), length: 0,
                                 radius: 14, phase: 0.3, spin: -0.06, kind: 0, alpha: 1)]
        var times: [Double] = []
        var inFlight: [MTLCommandBuffer] = []
        for step in 0..<steps {
            let command = metal.newCommandBuffer()
            simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step)
            visualization.encodePresentation(command: command, simulation: simulation, destination: target, viewport: viewport,
                                             pointSize: pointSize, mode: mode, field: .vorticity, options: DisplayOptions(arrows: true),
                                             probeGlyphs: probe ? glyphs : [])
            if let sampler {
                let id = LabSnapshotID(generation: 1, step: step + 1, selection: 1)
                sampler.encode(ProbeRequest(id: id, cell: cell, grid: grid), command: command, velocity: simulation.velocity.ping,
                               curl: simulation.finalCurl.ping, statistics: visualization.statistics) { _ in }
            }
            command.commit()
            inFlight.append(command)
            if inFlight.count == 3 {   // same in-flight depth as Renderer.MaxBuffers
                let done = inFlight.removeFirst(); done.waitUntilCompleted()
                times.append((done.gpuEndTime - done.gpuStartTime) * 1000)
                RunLoop.main.run(until: Date())   // return probe slots
            }
        }
        for done in inFlight { done.waitUntilCompleted(); times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        return times
    }
    func p95(_ values: [Double]) -> Double { let s = values.sorted(); return s[min(s.count - 1, Int((Double(s.count) * 0.95).rounded(.up)) - 1)] }
    func median(_ values: [Double]) -> Double { let s = values.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2 }

    func timing() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 2048, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!   // same drawable for both configurations
        _ = timedRun(probe: false, steps: 600, target: target)      // warm-up (pipelines, caches)
        _ = timedRun(probe: true, steps: 600, target: target)
        var baseline: [Double] = [], probed: [Double] = []
        var allocation: [String] = []
        for run in 0..<3 {   // interleaved matched runs
            let before = device.currentAllocatedSize
            baseline.append(p95(timedRun(probe: false, steps: 600, target: target)))
            let middle = device.currentAllocatedSize
            probed.append(p95(timedRun(probe: true, steps: 600, target: target)))
            allocation.append("run \(run + 1): allocated before \(before) B, after baseline \(middle) B, after probe \(device.currentAllocatedSize) B")
        }
        let ratio = median(probed) / median(baseline)
        print(String(format: "baseline run p95 GPU ms: %@; median %.4f", baseline.map { String(format: "%.4f", $0) }.joined(separator: ", "), median(baseline)))
        print(String(format: "probe    run p95 GPU ms: %@; median %.4f", probed.map { String(format: "%.4f", $0) }.joined(separator: ", "), median(probed)))
        print(String(format: "ratio %.4f (budget ≤ 1.10); device %@; drawable 2048×2048 bgra8; field Vorticity + arrows", ratio, device.name))
        print("probe result buffer: \(ProbeSampler.slotCount * MemoryLayout<ProbeRawSample>.stride) B; glyphs use setVertexBytes (no allocation)")
        allocation.forEach { print($0) }
        require(ratio <= 1.10, "Probe exceeds the 1.10× GPU budget")
        print("PASS: timing")
    }
}
