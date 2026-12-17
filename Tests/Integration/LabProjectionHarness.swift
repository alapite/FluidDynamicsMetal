import Foundation
import MetalKit
import simd

/// Fluid Lab D1–D2 checks: a projection capture copies one step without changing it, its storage is bounded and
/// released, and its GPU diagnostics agree with an independent Double CPU stencil on the captured half-precision data.
/// Usage: lab-projection <metallib> <mode>
@main
@MainActor
struct LabProjectionHarness {
    static func main() throws {
        try runLabHarness(["capture": { try ($0 as! ProjectionCheck).capture() },
                           "lifecycle": { try ($0 as! ProjectionCheck).lifecycle() },
                           "numerics": { try ($0 as! ProjectionCheck).numerics() },
                           "fixtures": { try ($0 as! ProjectionCheck).fixtures() }],
                          make: { ProjectionCheck(device: $0, library: $1) })
    }
}

@MainActor
final class ProjectionCheck: LabCheck {
    static let lessons: [(ExperimentID, ExperimentAdjustment)] = [(.advection, .speed(.normal)), (.interactingVortices, .rotation(.opposite)),
                                                                  (.dyeStretching, .strength(.strong))]
    func snapshot(_ renderer: Renderer) -> [[UInt8]] {
        let s = renderer.simulation!
        var out = [s.velocity.ping, s.density.ping, s.pressure.ping, s.finalCurl.ping, s.divergence.ping].map { t -> [UInt8] in
            read(t).withUnsafeBytes { Array($0) }
        }
        out.append(readBuffer(s.particles.positions, as: UInt8.self, count: s.particles.positions.length))
        if let tracer = s.seedTracer { out.append(readBuffer(tracer.state, as: UInt8.self, count: tracer.state.length)) }
        if let grid = s.materialGrid { out.append(readBuffer(grid.nodes, as: UInt8.self, count: grid.nodes.length)) }
        return out
    }
    func bytes(_ texture: MTLTexture) -> [UInt8] { read(texture).withUnsafeBytes { Array($0) } }
    func waitForCapture(_ renderer: Renderer, _ what: String) {
        spin(until: { [.ready, .unavailable].contains(renderer.state.projection.status) }, what)
    }

    // MARK: D1 — capture without changing the step

    func capture() throws {
        for (lesson, adjustment) in Self.lessons {
            let (off, offView) = lessonRenderer(lesson, adjustment: adjustment)
            let (on, onView) = lessonRenderer(lesson, adjustment: adjustment)
            on.setProjectionShown(true)
            require(on.projectionTrace == nil, "Showing the explorer must not allocate a trace")
            var checked: [Int] = []
            for (target, captureFrom) in [(1, 0), (100, 50), (600, 599)] {
                step(off, offView, target - off.state.stepCount)
                step(on, onView, captureFrom - on.state.stepCount)
                let s = on.simulation!
                let startVelocity = bytes(s.velocity.ping), startPressure = bytes(s.pressure.ping)
                on.armProjectionCapture()
                require(on.state.projection.status == .armed && on.projectionTrace != nil, "Arming allocates the trace")
                require(on.state.stepCount == captureFrom, "Arming must not step")
                step(on, onView, 1)
                waitForCapture(on, "capture at \(captureFrom)")
                require(on.state.projection.status == .ready, "\(lesson.title): capture failed: \(on.state.projection.failure ?? "")")
                require(on.state.stepCount == captureFrom + 1, "A capture consumes exactly one step")
                let trace = on.projectionTrace!
                require(bytes(trace.textures[.start]!) == startVelocity, "Start snapshot equals the velocity before the step")
                require(bytes(trace.textures[.pressure(0)]!) == startPressure, "Pressure at 0 iterations is the warm start")
                require(bytes(trace.textures[.corrected]!) == bytes(s.velocity.ping), "Corrected snapshot equals the solver's velocity")
                require(bytes(trace.textures[.pressure(40)]!) == bytes(s.pressure.ping), "Pressure at 40 iterations equals the solver's pressure")
                require(bytes(trace.textures[.divergence]!) == bytes(s.divergence.ping), "Divergence snapshot equals the solver's divergence")
                require(bytes(trace.textures[.transportedDye]!) == bytes(s.density.ping), "Lessons do not force dye after transport")
                require(bytes(trace.textures[.scratch]!) == bytes(s.velocity.ping), "u* − ∇p₄₀ from the copies equals the solver's corrected velocity")
                // Browse every stage and iteration, then draw each one; none may touch the simulation.
                let before = snapshot(on)
                let target2D = renderTarget()
                for stage in ProjectionStage.allCases {
                    on.selectProjectionStage(stage)
                    for index in ProjectionTrace.iterations.indices where stage.usesIteration || index == 0 {
                        on.selectProjectionIteration(index)
                        let command = metal.newCommandBuffer()
                        on.visualization.encodeProjectionStage(command: command, texture: trace.texture(for: stage, iteration: on.state.projection.iteration)!,
                            destination: target2D, viewport: MTLViewport(originX: 0, originY: 0, width: 256, height: 256, znear: 0, zfar: 1),
                            display: stage.displayKind, diagnostics: on.state.projection.diagnostics!, iterationIndex: index,
                            vertices: s.vertices, indices: s.indices)
                        finish(command)
                        on.draw(in: onView)
                    }
                }
                drainGPU()
                require(snapshot(on) == before, "\(lesson.title): browsing stages changed the simulation")
                on.selectProjectionStage(nil)
                step(on, onView, target - on.state.stepCount)
                let a = snapshot(off), b = snapshot(on)
                require(a.count == b.count && zip(a, b).allSatisfy { $0 == $1 }, "\(lesson.title): capturing changed the simulation at step \(target)")
                checked.append(target)
            }
            require(off.projectionTrace == nil, "The plain run must not allocate a trace")
            note("\(lesson.title) (\(adjustment.title)): captures of steps 0→1, 50→51 and 599→600 equal the solver's own stages (start, warm-start pressure, divergence, pressure after 40, corrected velocity, transported dye); browsing every stage left every field unchanged; velocity, dye, pressure, curl, divergence, particles, seed tracer and grid bitwise equal with vs without capture at steps \(checked.map(String.init).joined(separator: ", "))")
        }
    }

    // MARK: D1/D3 — allocation, clearing, restart and failure recovery

    func lifecycle() throws {
        let (renderer, view) = lessonRenderer(.dyeStretching, adjustment: .strength(.normal))
        step(renderer, view, 10)
        renderer.armProjectionCapture()
        require(renderer.projectionTrace == nil && renderer.state.projection.status == .idle, "Arming needs the explorer shown")
        renderer.setProjectionShown(true)
        var identity: ObjectIdentifier?
        var bytesHeld: Int?
        for round in 0..<5 {
            renderer.armProjectionCapture()
            let trace = renderer.projectionTrace!
            if let identity { require(ObjectIdentifier(trace) == identity, "Repeated captures reuse one trace") } else { identity = ObjectIdentifier(trace) }
            if let bytesHeld { require(trace.snapshotBytes == bytesHeld, "Trace storage must stay constant") } else { bytesHeld = trace.snapshotBytes }
            step(renderer, view, 1); waitForCapture(renderer, "round \(round)")
            require(renderer.state.projection.status == .ready && renderer.state.projection.capturedFrom == 10 + round, "Round \(round) captured")
        }
        require(bytesHeld == 20 * 256 * 256 * 4, "Trace is 20 256² textures of 4 bytes per texel (\(bytesHeld!) bytes)")
        note("lifecycle: 5 repeated captures reused one trace of \(bytesHeld!) bytes (20 textures of 256², rg16Float with r32Float pressure)")

        // Clearing and restarting release the trace without touching the fields.
        renderer.selectProjectionStage(.pressure)
        let before = snapshot(renderer)
        renderer.clearProjectionCapture()
        require(renderer.projectionTrace == nil && renderer.state.projection.status == .idle, "Clear releases the trace")
        drainGPU()
        require(snapshot(renderer) == before, "Clearing changed the simulation")
        renderer.armProjectionCapture(); step(renderer, view, 1); waitForCapture(renderer, "after clear")
        let fresh = lessonRenderer(.dyeStretching, adjustment: .strength(.normal)).0
        renderer.restartCurrentSimulation()
        drainGPU()
        require(renderer.projectionTrace == nil && renderer.state.projection.status == .idle && renderer.state.stepCount == 0, "Restart clears the capture")
        require(renderer.state.showsProjection, "Restart keeps the explorer open")
        require(snapshot(renderer) == snapshot(fresh), "Restart after a capture must equal a fresh lesson")
        note("lifecycle: clear released the trace with fields bitwise unchanged; restart released it and equals a fresh lesson at step 0")

        // A failed capture is disclosed and can be retried.
        renderer.armProjectionCapture()
        renderer.projectionTrace!.readback.failNextCompletionForTesting = true
        step(renderer, view, 1); waitForCapture(renderer, "forced failure")
        require(renderer.state.projection.status == .unavailable && renderer.state.projection.diagnostics == nil, "A failed capture shows as unavailable")
        require(renderer.state.projectionCanvasStage == nil, "No stage is drawn from a failed capture")
        let message = ProjectionCopy.status(renderer.state.projection, step: renderer.state.stepCount, running: false)
        require(message.contains("Capture unavailable"), "Failure copy: \(message)")
        require(renderer.state.canArmProjection, "A failed capture can be retried")
        renderer.armProjectionCapture(); step(renderer, view, 1); waitForCapture(renderer, "retry")
        require(renderer.state.projection.status == .ready, "Retry after failure succeeds")
        note("lifecycle: forced GPU failure → \"\(message)\"; retry captured step \(renderer.state.projection.capturedFrom!)")

        // Armed, then Run: the first running step is captured and the run continues.
        renderer.armProjectionCapture()
        let from = renderer.state.stepCount
        renderer.togglePause()
        // Offscreen views have no display link: draw the running frames explicitly.
        for _ in 0..<3 { renderer.draw(in: view); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        require(renderer.state.stepCount == from + 3, "Three running steps")
        renderer.togglePause(); drainGPU(); waitForCapture(renderer, "running capture")
        require(renderer.state.projection.capturedFrom == from && renderer.state.projection.status == .ready, "Run captures the first accepted step")
        require(renderer.state.projectionCanvasStage == .pressure, "Paused canvas shows the selected stage")
        renderer.togglePause()
        require(renderer.state.projectionCanvasStage == nil, "Running canvas shows the live field")
        renderer.togglePause()
        renderer.setProjectionShown(false)
        require(renderer.projectionTrace == nil && renderer.state.projection == ProjectionLab(), "Closing the explorer releases everything")
        renderer.selectMode(.experiment(.advection))
        require(renderer.state.projection == ProjectionLab(), "Changing lesson resets the explorer")
        renderer.selectMode(.freePlay)
        require(!renderer.state.offersProjection, "Free Play does not offer the explorer")
        note("lifecycle: armed + Run captured step \(from) → \(from + 1) and kept running; closing released the trace; Free Play does not offer it")
    }

    // MARK: D2 — independent CPU stencil, zero input, manufactured pressure, sign

    /// Field values as Double, index i + j·n, from the half-precision texture.
    func doubles(_ texture: MTLTexture) -> [SIMD2<Double>] { read(texture).map { SIMD2(Double($0.x), Double($0.y)) } }
    func clamped(_ a: [SIMD2<Double>], _ x: Int, _ y: Int) -> SIMD2<Double> { a[min(n - 1, max(0, y)) * n + min(n - 1, max(0, x))] }
    func divergence(_ u: [SIMD2<Double>], _ x: Int, _ y: Int) -> Double {
        0.5 * (clamped(u, x + 1, y).x - clamped(u, x - 1, y).x + clamped(u, x, y + 1).y - clamped(u, x, y - 1).y)
    }
    func laplacian(_ p: [SIMD2<Double>], _ x: Int, _ y: Int) -> Double {
        clamped(p, x - 1, y).x + clamped(p, x + 1, y).x + clamped(p, x, y - 1).x + clamped(p, x, y + 1).x - 4 * clamped(p, x, y).x
    }
    func rms(_ values: [Double]) -> Double { (values.reduce(0) { $0 + $1 * $1 } / Double(max(1, values.count))).squareRoot() }
    var cells: [(Int, Int)] { (0..<(n * n)).map { ($0 % n, $0 / n) } }
    func interior(_ c: (Int, Int)) -> Bool { c.0 >= 2 && c.1 >= 2 && c.0 < n - 2 && c.1 < n - 2 }
    /// The production correction u* − ½(∇p) with the edge rule, rounded to half like the texture it writes.
    func corrected(_ u: [SIMD2<Double>], _ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
        cells.map { x, y in
            if x == 0 || y == 0 || x == n - 1 || y == n - 1 { return .zero }
            let g = 0.5 * SIMD2(clamped(p, x + 1, y).x - clamped(p, x - 1, y).x, clamped(p, x, y + 1).x - clamped(p, x, y - 1).x)
            let v = u[y * n + x] - g
            return SIMD2(Double(Float16(v.x)), Double(Float16(v.y)))
        }
    }
    func close(_ gpu: Double, _ cpu: Double, _ what: String, relative: Double = 2e-3, absolute: Double = 1e-9) {
        require(abs(gpu - cpu) <= max(absolute, relative * abs(cpu)), "\(what): GPU \(gpu) vs CPU \(cpu)")
    }

    /// Captures one step of `simulation` directly (no Renderer) and returns the trace and its diagnostics.
    func captureStep(_ simulation: FluidSimulation, mode: SimulationMode, adjustment: ExperimentAdjustment?, step: Int,
                     prepare: ((ProjectionTrace, MTLCommandBuffer) -> Void)? = nil) -> (ProjectionTrace, ProjectionDiagnostics) {
        let trace = ProjectionTrace(metal: metal, width: simulation.width, height: simulation.height)!
        let command = metal.newCommandBuffer()
        var result: ProjectionDiagnostics?
        var delivered = false
        if let prepare { prepare(trace, command) } else {
            simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step, trace: trace)
        }
        require(trace.encodeDiagnostics(command: command, simulation: simulation) { result = $0; delivered = true }, "Readback slot free")
        finish(command)
        spin(until: { delivered }, "diagnostics delivery")
        require(result != nil, "Diagnostics decoded")
        return (trace, result!)
    }
    func checkAgainstCPU(_ trace: ProjectionTrace, _ d: ProjectionDiagnostics, label: String) -> [String] {
        let b = doubles(trace.textures[.divergence]!), u = doubles(trace.textures[.confined]!), solverCorrected = doubles(trace.textures[.corrected]!)
        close(d.storedDivergence.all.rms, rms(b.map(\.x)), "\(label) stored divergence RMS")
        close(d.divergenceBefore.all.rms, rms(cells.map { divergence(u, $0.0, $0.1) }), "\(label) ∇·u* RMS")
        close(d.divergenceBefore.interior.rms, rms(cells.filter(interior).map { divergence(u, $0.0, $0.1) }), "\(label) interior ∇·u* RMS")
        close(d.divergenceCorrected.all.rms, rms(cells.map { divergence(solverCorrected, $0.0, $0.1) }), "\(label) ∇·u RMS")
        var rows: [String] = []
        for (index, k) in ProjectionTrace.iterations.enumerated() {
            let p = doubles(trace.textures[.pressure(k)]!)
            let residual = cells.map { b[$0.1 * n + $0.0].x - laplacian(p, $0.0, $0.1) }
            let after = corrected(u, p)
            let remaining = cells.filter(interior).map { divergence(after, $0.0, $0.1) }
            close(d.residual[index].all.rms, rms(residual), "\(label) residual RMS at \(k)", relative: 5e-3, absolute: 1e-7)
            close(d.divergenceAfter[index].interior.rms, rms(remaining), "\(label) remaining divergence at \(k)", relative: 5e-3, absolute: 1e-7)
            close(d.pressure[index].all.mean, p.map(\.x).reduce(0, +) / Double(n * n), "\(label) pressure mean at \(k)", relative: 1e-3, absolute: 1e-6)
            // The displayed divergence texture is the production pass applied to the same corrected velocity.
            let shown = doubles(trace.textures[.divergenceAfter(k)]!)
            let worst = cells.map { abs(shown[$0.1 * n + $0.0].x - divergence(after, $0.0, $0.1)) }.max() ?? 0
            require(worst <= 2e-3 * max(1e-3, d.velocityExtent), "\(label) displayed divergence at \(k) differs by \(worst)")
            rows.append("| \(label) | \(k) | \(ProjectionCopy.scientific(d.residual[index].all.rms)) | \(ProjectionCopy.scientific(rms(residual))) | \(ProjectionCopy.scientific(d.divergenceAfter[index].interior.rms)) | \(ProjectionCopy.scientific(rms(remaining))) | \(ProjectionCopy.scientific(d.divergenceAfter[index].all.rms)) |")
        }
        return rows
    }

    func numerics() throws {
        print("| Fixture | Iterations | Residual RMS (GPU) | Residual RMS (CPU) | Interior ∇·u RMS (GPU) | (CPU) | Every-cell ∇·u RMS (GPU) |")
        print("|---|---|---|---|---|---|---|")
        // Zero input stays zero.
        let zero = FluidSimulation(width: n, height: n, metal: metal)
        let reset = metal.newCommandBuffer(); zero.encodeReset(command: reset, mode: .freePlay, adjustment: nil); finish(reset)
        let (zeroTrace, z) = captureStep(zero, mode: .freePlay, adjustment: nil, step: 0)
        let zeros = [z.divergenceBefore.all, z.storedDivergence.all, z.divergenceCorrected.all, z.correctedSpeed.all] + z.residual.map(\.all) + z.pressure.map(\.all) + z.divergenceAfter.map(\.all)
        require(zeros.allSatisfy { $0.sumOfSquares == 0 && $0.minimum == 0 && $0.maximum == 0 }, "Zero input must stay exactly zero")
        checkAgainstCPU(zeroTrace, z, label: "zero").forEach { print($0) }
        note("numerics: zero velocity → divergence, pressure, residual and corrected velocity exactly 0 at every stored iteration")

        // Manufactured pressure: the residual kernel recovers the discrete right-hand side.
        let manufacturedSimulation = FluidSimulation(width: n, height: n, metal: metal)
        let c = metal.newCommandBuffer(); manufacturedSimulation.encodeReset(command: c, mode: .freePlay, adjustment: nil); finish(c)
        let manufactured: [SIMD2<Float>] = cells.map { x, y in
            let s = Double(x) / Double(n), t = Double(y) / Double(n)
            return SIMD2(Float(Float16(0.8 * cos(2 * .pi * s) * cos(4 * .pi * t) + 0.3 * sin(6 * .pi * s * t))), 0)
        }
        let p = manufactured.map { SIMD2(Double($0.x), Double($0.y)) }
        let rhs = cells.map { laplacian(p, $0.0, $0.1) }
        let pTexture = scalarTexture(manufactured.map(\.x)), bTexture = texture(rhs.map { SIMD2(Float($0), 0) })
        let (_, m) = captureStep(manufacturedSimulation, mode: .freePlay, adjustment: nil, step: 0) { trace, command in
            for k in ProjectionTrace.iterations { trace.record(.pressure(k), from: pTexture, command: command) }
            trace.record(.divergence, from: bTexture, command: command)
            for snapshot in [ProjectionSnapshot.start, .transportedVelocity, .transportedDye, .forced, .confined, .corrected] {
                trace.record(snapshot, from: manufacturedSimulation.velocity.ping, command: command)
            }
        }
        let quantization = rms(rhs.map { $0 - Double(Float16($0)) })
        let relative = m.residual[0].all.rms / rms(rhs)
        require(relative < 2e-3, "Manufactured pressure: residual RMS / RHS RMS = \(relative)")
        note("numerics: manufactured p = 0.8 cos 2πs cos 4πt + 0.3 sin 6πst → residual RMS \(ProjectionCopy.scientific(m.residual[0].all.rms)) vs RHS RMS \(ProjectionCopy.scientific(rms(rhs))) (ratio \(ProjectionCopy.scientific(relative)); half rounding of the RHS alone \(ProjectionCopy.scientific(quantization)))")

        // Pressure sign: an outward source has low pressure at its centre.
        let source = FluidSimulation(width: n, height: n, metal: metal)
        let s = metal.newCommandBuffer(); source.encodeReset(command: s, mode: .freePlay, adjustment: nil); finish(s)
        let radial = texture(self.field { x, y in
            let r = SIMD2(x - Double(n) / 2, y - Double(n) / 2)
            return 0.02 * r * exp(-simd_length_squared(r) / (2 * 20 * 20))
        })
        let blit = metal.newCommandBuffer(); let encoder = blit.makeBlitCommandEncoder()!
        for target in [source.velocity.ping!, source.velocity.pong!] { encoder.copy(from: radial, to: target) }
        encoder.endEncoding(); finish(blit)
        let (sourceTrace, sd) = captureStep(source, mode: .freePlay, adjustment: nil, step: 0)
        let p40 = doubles(sourceTrace.textures[.pressure(40)]!)
        let centre = p40[(n / 2) * n + n / 2].x - sd.pressure[5].all.mean
        require(centre < 0, "An outward source must have below-average pressure at its centre (\(centre))")
        require(sd.divergenceCorrected.interior.rms < 0.5 * sd.divergenceBefore.interior.rms, "The projection must reduce a source's divergence")
        checkAgainstCPU(sourceTrace, sd, label: "source").forEach { print($0) }
        note("numerics: outward Gaussian source → p − mean at the centre \(ProjectionCopy.scientific(centre)) (negative: ∇²p = ∇·u* > 0 makes a pressure minimum, and u = u* − ∇p points inward); interior divergence RMS \(ProjectionCopy.scientific(sd.divergenceBefore.interior.rms)) → \(ProjectionCopy.scientific(sd.divergenceCorrected.interior.rms))")
        require(FluidSimulation.pressurePasses == 40, "Production keeps 40 pressure iterations")
    }

    // MARK: D2 — lesson fixtures

    func fixtures() throws {
        print("| Fixture | Iterations | Residual RMS (GPU) | Residual RMS (CPU) | Interior ∇·u RMS (GPU) | (CPU) | Every-cell ∇·u RMS (GPU) |")
        print("|---|---|---|---|---|---|---|")
        var improved = 0
        var summary: [String] = []
        for (lesson, adjustment) in Self.lessons {
            let simulation = FluidSimulation(width: n, height: n, metal: metal)
            let c = metal.newCommandBuffer(); simulation.encodeReset(command: c, mode: .experiment(lesson), adjustment: adjustment); finish(c)
            var step = 0
            for target in [1, 100, 300] {
                let advance = metal.newCommandBuffer()
                while step < target - 1 {
                    simulation.encodeStep(command: advance, tuning: .lesson, mode: .experiment(lesson), adjustment: adjustment, step: step); step += 1
                }
                finish(advance)
                let (trace, d) = captureStep(simulation, mode: .experiment(lesson), adjustment: adjustment, step: step); step += 1
                let label = "\(lesson.title) \(step - 1)→\(step)"
                checkAgainstCPU(trace, d, label: label).forEach { print($0) }
                let r = d.residual.map(\.all.rms)
                let plateau = r[4] > 0 && r[5] / r[4] > 0.9 ? "; residual plateaus from 20 to 40 (×\(ProjectionCopy.fixed(r[5] / r[4], 2)))" : ""
                if r[5] < r[0], d.divergenceCorrected.interior.rms < d.divergenceBefore.interior.rms { improved += 1 }
                summary.append("\(label): interior ∇·u RMS \(ProjectionCopy.scientific(d.divergenceBefore.interior.rms)) → \(ProjectionCopy.scientific(d.divergenceCorrected.interior.rms)) (\(ProjectionCopy.fixed(100 * (ProjectionCopy.removedFraction(d) ?? 0), 1))% removed); every cell \(ProjectionCopy.scientific(d.divergenceBefore.all.rms)) → \(ProjectionCopy.scientific(d.divergenceCorrected.all.rms)); residual \(ProjectionCopy.scientific(r[0])) → \(ProjectionCopy.scientific(r[5]))\(plateau)")
            }
        }
        summary.forEach { note($0) }
        require(improved >= 1, "At least one nontrivial fixture must show improvement")
        note("fixtures: \(improved) of 9 captures reduce both the residual and the interior divergence")
    }
}
