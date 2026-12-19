import Foundation
import MetalKit
import simd

/// Fluid Lab B3: frozen streamlines, seed trail and engraved LIC. Usage: lab-lines <metallib> <mode>
@main
@MainActor
struct LabLinesHarness {
    static func main() throws {
        try runLabHarness(["streamlines": { try ($0 as! LinesCheck).streamlines() },
                           "trails": { try ($0 as! LinesCheck).trails() },
                           "lic": { try ($0 as! LinesCheck).lic() }],
                          make: { LinesCheck(device: $0, library: $1) })
    }
}

@MainActor
final class LinesCheck: LabCheck {
    lazy var flowLines = FlowLines(metal: metal)
    /// Traces from a y-down grid point and returns (points in grid units, counts, reasons).
    func trace(_ velocity: MTLTexture, seed: SIMD2<Float>) -> (points: [SIMD2<Double>], info: [SIMD2<UInt32>]) {
        let command = metal.newCommandBuffer()
        flowLines.encodeTrace(command: command, velocity: velocity, seed: seed / Float(n)); finish(command)
        let raw = readBuffer(flowLines.points, as: SIMD2<Float>.self, count: FlowLines.pointCount)
        let info = readBuffer(flowLines.info, as: SIMD2<UInt32>.self, count: 2)
        let m = FlowLineLimits.maximumSteps
        let points = raw[(m - Int(info[1].x))...(m + Int(info[0].x))].map { SIMD2(Double($0.x), Double($0.y)) * Double(n) }
        return (points, info)
    }

    func streamlines() throws {
        // Constant flow: straight, evenly spaced, stopped by the boundary in both directions.
        let v = SIMD2<Double>(0.6, 0.3)
        var (points, info) = trace(texture(field { _, _ in v }), seed: SIMD2(128, 128))
        let direction = simd_normalize(SIMD2(v.x, -v.y))     // y-down screen direction
        let seed = SIMD2<Double>(128, 128)
        var off = 0.0, spacing = 0.0
        for (k, p) in points.enumerated() {
            let q = p - seed
            off = max(off, abs(q.x * direction.y - q.y * direction.x))
            if k > 0 { spacing = max(spacing, abs(simd_distance(p, points[k - 1]) - 0.5)) }
        }
        require(off < 2e-3 && spacing < 2e-3 && info[0].y == 1 && info[1].y == 1, "Constant flow streamline must be straight and end at the boundary")
        note("constant flow: \(points.count) points, max offset from the straight line \(String(format: "%.1e", off)) cells, step error \(String(format: "%.1e", spacing)); both ends stopped by boundary")

        // Rigid rotation: the streamline is tangent to circles about the centre.
        (points, info) = trace(texture(field { x, y in SIMD2(-0.02 * (y - 128), 0.02 * (x - 128)) }), seed: SIMD2(168, 128))
        var radial = 0.0, tangent = 0.0
        for (k, p) in points.enumerated() {
            radial = max(radial, abs(simd_distance(p, seed) - 40))
            if k > 0 {
                let step = simd_normalize(p - points[k - 1]), r = simd_normalize((p + points[k - 1]) / 2 - seed)
                tangent = max(tangent, abs(simd_dot(step, r)))
            }
        }
        require(radial < 0.05 && tangent < 0.01 && info[0].y == 3 && info[1].y == 3, "Rotation streamline must stay tangent (radius error \(radial), cos \(tangent))")
        note("rigid rotation, radius 40: \(points.count) points (512 steps each way), max radius error \(String(format: "%.3f", radial)) cells, max |cos(step, radius)| \(String(format: "%.1e", tangent))")

        // Zero flow: a single finite point.
        (points, info) = trace(texture([SIMD2<Float>](repeating: .zero, count: n * n)), seed: SIMD2(100.5, 50.25))
        require(points.count == 1 && points[0].x.isFinite && info[0] == SIMD2(0, 2) && info[1] == SIMD2(0, 2), "Zero flow must stop at once with a finite seed")
        note("zero flow: single finite point at the seed; both directions stopped by slow flow")
    }

    func trails() throws {
        // Manufactured flows: the marker either stays on the final frozen streamline or leaves it.
        func compare(_ name: String, steps: Int, velocity: (Int) -> SIMD2<Double>) -> PathComparison {
            guard let tracer = SeedTracer(metal: metal) else { require(false, "Seed tracer allocation failed"); fatalError() }
            let seed = SIMD2<Float>(128, 128) / Float(n)
            var command = metal.newCommandBuffer()
            tracer.encodeReset(command: command, seed: seed, step: 0); finish(command)
            var last: MTLTexture!
            for step in 0..<steps {
                last = texture(field { _, _ in velocity(step) })
                command = metal.newCommandBuffer(); tracer.encodeAdvance(command: command, velocity: last); finish(command)
            }
            let readback = device.makeBuffer(length: FlowLines.readbackBytes, options: .storageModeShared)!
            command = metal.newCommandBuffer()
            flowLines.encodeTrace(command: command, velocity: last, seed: seed)
            flowLines.encodeCopy(command: command, tracer: tracer, to: readback, offset: 0); finish(command)
            let bytes = Array(UnsafeRawBufferPointer(start: readback.contents(), count: FlowLines.readbackBytes))
            let result = FlowLines.comparison(from: bytes, grid: Double(n), trailStartStep: 0)!
            note("\(name): trail \(result.trailPoints) positions, farthest \(String(format: "%.3f", result.maximumDeparture)) cells from the step-\(steps) streamline through the seed")
            return result
        }
        let steady = compare("steady uniform flow (0.4, 0.15)", steps: 150) { _ in SIMD2(0.4, 0.15) }
        let turning = compare("turning uniform flow, 0.5 cells/step rotating 0.02 rad/step", steps: 150) { t in
            SIMD2(0.5 * cos(0.02 * Double(t)), 0.5 * sin(0.02 * Double(t)))
        }
        require(steady.maximumDeparture < 0.01, "In a steady flow the trail must lie on the streamline")
        require(turning.maximumDeparture > 5, "In a changing flow the trail must separate from the frozen streamline")

        // The seed marker moves exactly like a passive particle.
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let mode = SimulationMode.experiment(.interactingVortices), adjustment = ExperimentAdjustment.rotation(.same)
        var command = metal.newCommandBuffer()
        simulation.encodeReset(command: command, mode: mode, adjustment: adjustment); finish(command)
        let start = readBuffer(simulation.particles.positions, as: SIMD2<Float>.self, count: ParticleSystem.count)[70]
        command = metal.newCommandBuffer()
        simulation.seedTracer!.encodeReset(command: command, seed: start, step: 0)
        for step in 0..<200 { simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
        finish(command)
        let marker = readBuffer(simulation.particles.positions, as: SIMD2<Float>.self, count: ParticleSystem.count)[70]
        let tracer = readBuffer(simulation.seedTracer!.state, as: SeedTracerState.self, count: 1)[0]
        require(marker == tracer.position && tracer.count == 201, "The seed marker must match a passive marker bitwise")
        note("seed marker vs passive marker 70, 200 vortex steps: bitwise equal; 201 trail samples")

        // Lessons through the Renderer: steady (Advection) and changing (Two interacting vortices).
        for (lesson, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.same))] {
            let (renderer, view) = lessonRenderer(lesson, adjustment: adjustment)
            renderer.setStreamlineShown(true); renderer.setTrailShown(true)
            var line = "\(lesson.title):"
            for target in [100, 300] {
                step(renderer, view, target - renderer.state.stepCount)
                spin(until: { renderer.state.paths.result.id?.step == target }, "path reading at \(target)")
                let value = renderer.state.paths.result.value!
                line += " step \(target) farthest \(String(format: "%.2f", value.maximumDeparture)) cells (now \(String(format: "%.2f", value.currentDeparture)));"
            }
            // Moving the seed restarts the trail at the current step without stepping.
            let seedBefore = renderer.state.paths.seed
            require(renderer.placeSeed(seedBefore + SIMD2(6, 0)), "Seed move")
            spin(until: { renderer.state.paths.result.value?.trailStartStep == 300 }, "restarted trail")
            require(renderer.state.stepCount == 300 && renderer.state.paths.result.value!.trailPoints == 1, "Seed move must restart the trail")
            note(line + " moving the seed restarts the trail at step 300")
        }
    }

    func lic() throws {
        let velocity = texture(field { x, y in SIMD2(-0.02 * (y - 128), 0.02 * (x - 128)) })
        func bytes(_ texture: MTLTexture) -> [UInt8] {
            let buffer = device.makeBuffer(length: texture.width * texture.height * 2, options: .storageModeShared)!
            let command = metal.newCommandBuffer(); let blit = command.makeBlitCommandEncoder()!
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: texture.width * 2, destinationBytesPerImage: texture.width * texture.height * 2)
            blit.endEncoding(); finish(command)
            return Array(UnsafeRawBufferPointer(start: buffer.contents(), count: buffer.length))
        }
        let key = LICCacheKey(generation: 1, step: 5, width: 600, height: 600)
        var command = metal.newCommandBuffer()
        let first = flowLines.lic(command: command, velocity: velocity, key: key)!; finish(command)
        let firstBytes = bytes(first)
        command = metal.newCommandBuffer()
        let again = flowLines.lic(command: command, velocity: velocity, key: key)!; finish(command)
        require(again === first && flowLines.licComputations == 1 && bytes(again) == firstBytes, "Paused redraws must reuse the cached LIC")
        command = metal.newCommandBuffer()
        _ = flowLines.lic(command: command, velocity: velocity, key: LICCacheKey(generation: 1, step: 6, width: 600, height: 600)); finish(command)
        require(flowLines.licComputations == 2, "A new step must invalidate the LIC cache")
        let other = FlowLines(metal: metal)
        command = metal.newCommandBuffer()
        let independent = other.lic(command: command, velocity: velocity, key: key)!; finish(command)
        require(bytes(independent) == firstBytes, "LIC must be deterministic")
        command = metal.newCommandBuffer()
        let still = other.lic(command: command, velocity: texture([SIMD2<Float>](repeating: .zero, count: n * n)),
                              key: LICCacheKey(generation: 2, step: 0, width: 300, height: 300))!; finish(command)
        let values: [Float] = bytes(still).withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }.map { Float($0) }
        require(values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, "Zero-flow LIC must be finite noise")
        note("LIC 600×600: cached across redraws (1 pass), recomputed after Step (2 passes), bitwise deterministic across engines; zero flow finite in [0, 1]")

        // Field styles: Ink only recolours dye; Engraved modulates; measurement views never get bloom (no bloom pass exists).
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let visualization = FieldVisualization(metal: metal)
        command = metal.newCommandBuffer()
        simulation.encodeReset(command: command, mode: .experiment(.advection), adjustment: .speed(.normal)); finish(command)
        func image(_ field: DisplayField, _ style: DisplayStyle) -> [UInt8] {
            let target = renderTarget()
            let c = metal.newCommandBuffer()
            let viewport = MTLViewport(originX: 0, originY: 0, width: 256, height: 256, znear: 0, zfar: 1)
            let lic = style == .engraved ? flowLines.lic(command: c, velocity: simulation.velocity.ping,
                                                         key: LICCacheKey(generation: 9, step: 0, width: 256, height: 256)) : nil
            visualization.encodeField(command: c, simulation: simulation, destination: target, viewport: viewport, field: field, style: style, lic: lic)
            finish(c); return rawPixels(target)
        }
        for field in [DisplayField.velocity, .vorticity, .pressure] {
            require(image(field, .ink) == image(field, .plain), "Ink must not change the \(field.title) view")
        }
        let plainDye = image(.density, .plain), inkDye = image(.density, .ink), engraved = image(.velocity, .engraved)
        require(plainDye != inkDye && engraved != image(.velocity, .plain), "Ink must recolour dye and Engraved must modulate")
        note("styles: Ink recolours only the dye view (velocity, vorticity and pressure images bitwise unchanged); Engraved modulates the field; no bloom pass exists")
    }
}
