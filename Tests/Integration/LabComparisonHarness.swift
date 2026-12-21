import Foundation
import MetalKit
import QuartzCore
import simd

/// Fluid Lab E1–E2 and G5 checks: paired runs, difference, histories, lifecycle and dual-session timing.
/// Usage: lab-comparison <metallib> <mode>
@main
@MainActor
struct LabComparisonHarness {
    static func main() throws {
        try runLabHarness(["paired": { try ($0 as! ComparisonCheck).paired() },
                           "matched": { ($0 as! ComparisonCheck).matched() },
                           "difference": { try ($0 as! ComparisonCheck).differenceAndHistories() },
                           "lifecycle": { try ($0 as! ComparisonCheck).lifecycle() },
                           "causal": { try ($0 as! ComparisonCheck).causal() },
                           "timing": { try ($0 as! ComparisonCheck).timing() }],
                          make: { ComparisonCheck(device: $0, library: $1) })
    }
}

@MainActor
final class ComparisonCheck: LabCheck {
    func matched() {
        pairLifecycle()
        let setup = PhysicalLab().setup
        let n = setup.nx
        let constant = [Float](repeating: 3, count: n*(n+1))
        let still = EnergySpectrum.measure(setup, u: constant, v: constant)!
        require(still.shells.allSatisfy { $0 == 0 }, "Remove uniform velocity")
        let sine = constant.indices.map { Float(sin(6*Double.pi*Double($0/(n+1))/Double(n))) }
        let mode = EnergySpectrum.measure(setup, u: sine, v: constant)!
        require(abs(mode.shells[3]-0.25) < 1e-6 && mode.relativeError < 1e-5, "Both signs of sine mode")
        var walls = setup
        walls.y = .walls
        require(EnergySpectrum.measure(walls, u: sine, v: constant) == nil, "Reject walls")
        for location in [MatchedGrid.Location.cell, .u, .v] {
            func linear(_ n: Int) -> [Float] {
                var data = [Float]()
                for j in 0..<(n + (location == .v ? 1 : 0)) {
                    for i in 0..<(n + (location == .u ? 1 : 0)) {
                        let x = Float(i) + (location == .u ? 0 : 0.5)
                        let y = Float(j) + (location == .v ? 0 : 0.5)
                        data.append(3 + (x-2*y)/Float(n))
                    }
                }
                return data
            }
            let fine = linear(8)
            require(MatchedGrid.restrict(fine, from: 8, to: 4, at: location) == linear(4).map(Double.init), "Linear restriction")
            require(MatchedGrid.restrict(fine.map { _ in 7 }, from: 8, to: 4, at: location).allSatisfy { $0 == 7 }, "Constant restriction")
        }
        var lab = PhysicalLab()
        var wrong = lab.setup
        wrong.lx *= 2
        require(!MatchedGrid.compatible(lab.setup, wrong), "Domain mismatch")
        for mode in [0,1,2] {
            lab.pairMode = mode
            let a = PhysicalLabSession(metal: metal, lab: lab)!
            let pair = PhysicalPair(metal: metal, a: a, other: lab.companion ?? lab)!
            let reset = metal.newCommandBuffer()
            a.encodeReset(command: reset)
            pair.b.encodeReset(command: reset)
            finish(reset)
            let spectrum = EnergySpectrum.snapshot(a.solver)!
            let expected = 0.25 * pow(cos(Double.pi/Double(n)),2)
            require(abs(spectrum.shells[1]-expected) < 1e-6 && spectrum.relativeError < 1e-5, "Centred diagonal modes")
            note(spectrum.summary)
            for k in 1...10 {
                let command = metal.newCommandBuffer()
                pair.advance(command)
                finish(command)
                let s = pair.sample()
                require(s.halt == nil && s.comparison != nil && s.finished == (k == 10), "Matched sample \(k): \(String(describing:s.halt))")
                note(s.comparison ?? "missing")
                let b = pair.b.sample()
                let error = abs(s.energy/s.initialEnergy - exp(-4*a.setup.nu*s.time))
                let other = abs(b.energy/b.initialEnergy - exp(-4*pair.b.setup.nu*b.time))
                require(max(error,other) < 0.001, "Exact decay")
                if mode == 0 { require(a.solver.faceValues() == pair.b.solver.faceValues(), "Identical grids") }
                if mode == 1 && k == 10 { require(other < error && s.steps < b.steps, "Refinement") }
            }
            let extra = metal.newCommandBuffer()
            var p = a.solver.state
            p.finished = 0
            p.endTime = 1.1
            a.solver.params.contents().storeBytes(of: p, as: PhysicalParams.self)
            a.encodeSteps(command: extra, count: 1)
            finish(extra)
            require(pair.sample().halt != nil, "Unequal times rejected")
        }
    }
    func pairLifecycle() {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), device: device)
        let r = Renderer(metalView: view, metal: metal)
        r.selectMode(.freePlay)
        func frame() {
            r.draw(in: view)
            drainGPU()
            // Direct delegate calls bypass MTKView.draw's drawable retirement.
            view.releaseDrawables()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        // Establish the presentation pool before measuring optional owners,
        // just as the workspace allocation fixture does for its offscreen view.
        let cold = device.currentAllocatedSize
        for _ in 0..<20 { autoreleasepool { frame() } }
        note("Plain Free Play warm-up: \(view.drawableSize), \(cold) → \(device.currentAllocatedSize) B")
        // CAMetalLayer lazily grows its pool as presentation overlaps GPU
        // completion. Measure its actual footprint independently of both pairs.
        autoreleasepool {
            let layer = view.layer as! CAMetalLayer
            layer.drawableSize = view.drawableSize
            let pool = (0..<layer.maximumDrawableCount).compactMap { _ in layer.nextDrawable() }
            note("Layer pool: \(pool.map { $0.texture.allocatedSize }) B; device \(device.currentAllocatedSize) B")
        }
        r.setPhysicalShown(true)
        r.allocationPolicy.failNextAllocationForTesting(.physicalPair)
        r.choosePhysicalPair(1)
        frame()
        require(r.state.physical.failure != nil && r.state.physical.latest?.steps == 0, "Pair refusal keeps A usable")
        r.allocationPolicy.failNextAllocationForTesting(.spectrum)
        r.setSpectrumShown(true)
        frame()
        require(r.state.physical.spectrumFailed, "Spectrum failure visible")
        r.setPhysicalShown(false)
        var sizes: [Int] = []
        for cycle in 0..<20 {
            weak var fork: SwirlPair?
            weak var owner: PhysicalLabSession?
            weak var branch: FluidSimulation?
            weak var snapshot: FluidSimulation?
            autoreleasepool {
                r.setComparisonShown(true)
                fork = r.swirlPair
                require(fork != nil, "Swirl fork")
                branch = fork?.b
                snapshot = fork?.snapshot
                r.setComparisonShown(false)
                let afterFork = device.currentAllocatedSize
                r.setPhysicalShown(true)
                r.choosePhysicalPair(1)
                frame()
                owner = r.physicalSession
                let afterPair = device.currentAllocatedSize
                require(r.state.physical.latest?.comparison != nil, "Pair reset")
                let before = owner!.solver.faceValues()
                r.setSpectrumShown(true)
                frame()
                require(r.state.physical.spectrum != nil && before == owner!.solver.faceValues(), "Passive spectrum")
                r.setPhysicalShown(false)
                note("cycle \(cycle): fork \(afterFork), pair \(afterPair), closed \(device.currentAllocatedSize)")
            }
            drainGPU()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            require(fork == nil && owner == nil && branch == nil && snapshot == nil, "Pair retained")
            sizes.append(device.currentAllocatedSize)
        }
        let growth = sizes.last! - sizes[1]
        require(growth <= 1<<20, "Sustained growth \(sizes)")
        note("20 fork, pair and spectrum cycles: \(growth) B growth, \(sizes)")
    }
    func fields(_ s: FluidSimulation) -> [[UInt8]] {
        var out = [s.velocity.ping, s.density.ping, s.pressure.ping, s.finalCurl.ping].map { t -> [UInt8] in read(t).withUnsafeBytes { Array($0) } }
        out.append(readBuffer(s.particles.positions, as: UInt8.self, count: s.particles.positions.length))
        return out
    }
    func lesson(_ id: ExperimentID, _ adjustment: ExperimentAdjustment) -> FluidSimulation {
        let s = FluidSimulation(width: n, height: n, metal: metal)
        let c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: .experiment(id), adjustment: adjustment); finish(c)
        return s
    }
    /// Advances A and the session from `from` to `to` exactly as the Renderer does: A, then B, then the sample.
    func advance(_ a: FluidSimulation, _ session: ComparisonSession, from: Int, to: Int, samples: inout [ComparisonSample]) {
        var received: [ComparisonSample?] = []
        // At most 10 steps per command buffer, as the Renderer commits one step per frame.
        for chunk in stride(from: from, to: to, by: 10) {
            let command = metal.newCommandBuffer()
            for step in chunk..<min(to, chunk + 10) {
                a.encodeStep(command: command, tuning: .lesson, mode: .experiment(session.setup.lesson), adjustment: session.setup.adjustmentA,
                             step: step, pressurePasses: session.setup.pressurePassesA)
                session.encodeStep(command: command, step: step)
                session.encodeSample(command: command, a: a, step: step + 1) { received.append($0) }
            }
            finish(command)
        }
        spin(until: { received.count == to - from }, "samples \(from)…\(to)")
        require(received.allSatisfy { $0 != nil }, "Every sample decodes")
        samples += received.compactMap { $0 }
    }
    func startSamples(_ a: FluidSimulation, _ session: ComparisonSession) -> [ComparisonSample] {
        var first: ComparisonSample?
        var delivered = false
        let command = metal.newCommandBuffer()
        session.encodeReset(command: command, seed: nil)
        session.encodeSample(command: command, a: a, step: 0) { first = $0; delivered = true }
        finish(command); spin(until: { delivered }, "step 0 sample")
        return [first!]
    }
    func differenceValues(_ a: FluidSimulation, _ session: ComparisonSession, field: DisplayField) -> [SIMD2<Float>] {
        let target = renderTarget()
        let command = metal.newCommandBuffer()
        let visualization = FieldVisualization(metal: metal)
        session.encodePresentation(command: command, a: a, visualizationA: visualization, destination: target,
                                   panes: [(.difference, MTLViewport(originX: 0, originY: 0, width: 256, height: 256, znear: 0, zfar: 1))], field: field)
        finish(command)
        return read(session.difference)
    }

    // MARK: E1 — identical cases agree; independence

    func paired() throws {
        mirroredDrag()
        for (id, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.opposite)),
                                 (.dyeStretching, .strength(.strong))] {
            let a = lesson(id, adjustment)
            let session = ComparisonSession(metal: metal, setup: .identical(lesson: id, adjustment: adjustment))!
            var samples = startSamples(a, session)
            let aTextures = Set(a.allTextures.map(ObjectIdentifier.init)), bTextures = Set(session.b.allTextures.map(ObjectIdentifier.init))
            require(aTextures.isDisjoint(with: bTextures), "A and B must not share a texture")
            require(a.particles.positions !== session.b.particles.positions && a.particles.history !== session.b.particles.history, "A and B must not share particle buffers")
            var checked: [Int] = []
            for target in [0, 1, 100, 600] {
                if target > 0 { advance(a, session, from: samples.count - 1, to: target, samples: &samples) }
                require(fields(a) == fields(session.b), "\(id.title): identical runs differ at step \(target)")
                let sample = samples[target]
                require(sample.step == target && sample.energy.x == sample.energy.y && sample.enstrophy.x == sample.enstrophy.y, "\(id.title): histories differ at \(target)")
                for field in DisplayField.allCases {
                    let d = differenceValues(a, session, field: field)
                    let bad = d.enumerated().filter { $0.element != .zero }
                    require(bad.isEmpty, "\(id.title): A − B of \(field.title) must be zero at \(target): \(bad.count) cells differ, first \(bad.prefix(3).map { "\($0.offset): \($0.element)" })")
                }
                checked.append(target)
            }
            require(samples.count == ComparisonSession.historyCapacity, "601 samples including step 0 (\(samples.count))")
            note("\(id.title) (\(adjustment.title)): identical A and B bitwise equal (velocity, dye, pressure, curl, particles), equal energy and enstrophy, and A − B exactly zero for all four fields at steps \(checked.map(String.init).joined(separator: ", ")); no texture or particle buffer shared; \(samples.count) samples")
        }
    }

    // MARK: E2 — difference sign, constant field, history rules

    func mirroredDrag() {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 256, height: 192), device: device)
        let r = Renderer(metalView: view, metal: metal)
        r.selectMode(.freePlay)
        r.setTuningPosition(0, for: .swirl)
        if r.state.userPaused { r.togglePause() }
        func drag(_ x: Float) {
            r.updateTouchInteraction(contacts: [.init(position: [x, 94], impulse: [4, -2])], in: view)
            r.draw(in: view)
            drainGPU()
        }
        drag(100)
        let before = fields(r.simulation)
        require(read(r.simulation.pressure.ping).contains { $0.x != 0 }, "Warm pressure")
        r.allocationPolicy.failNextAllocationForTesting(.swirlPair)
        r.setComparisonShown(true)
        require(r.swirlPair == nil && fields(r.simulation) == before, "Failed fork preserves A")
        r.setComparisonShown(true)
        let pair = r.swirlPair!
        require(r.state.userPaused && fields(pair.b) == before, "Fork at pause")
        r.togglePause()
        for x in 101...108 { drag(Float(x)) }
        require(fields(r.simulation) == fields(pair.b) && fields(pair.b) != before, "Mirrored drag")
        let c = metal.newCommandBuffer()
        pair.diagnostics.encodePresentation(command: c, a: r.simulation, visualizationA: FieldVisualization(metal: metal),
            b: pair.b, visualizationB: pair.visualization, destination: renderTarget(),
            panes: [(.difference, MTLViewport(originX: 0, originY: 0, width: 256, height: 192, znear: 0, zfar: 1))], field: .velocity)
        finish(c)
        require(read(pair.diagnostics.difference).allSatisfy { $0 == .zero }, "Zero velocity difference")
        r.restartCurrentSimulation()
        drainGPU()
        require(fields(r.simulation) == before && fields(pair.b) == before, "Restart at warm fork")
        let a = ProjectionTrace(metal: metal, width: 256, height: 192)!
        let b = ProjectionTrace(metal: metal, width: 256, height: 192)!
        let command = metal.newCommandBuffer()
        var tuning = pair.tuning
        tuning.swirl = 1
        r.simulation.encodeStep(command: command, tuning: tuning, step: pair.start, trace: a)
        pair.b.encodeStep(command: command, tuning: pair.tuning, step: pair.start, trace: b)
        finish(command)
        for stage in [ProjectionStage.startVelocity, .transportedVelocity, .forcedVelocity, .confinedVelocity] {
            let same = read(a.texture(for: stage, iteration: 0)!) == read(b.texture(for: stage, iteration: 0)!)
            require(same == (stage != .confinedVelocity), "Swirl isolation \(stage)")
        }
        note("256×192: warm fork, eight mirrored drag steps, zero A−B, restart, first change at confinement")
    }

    func differenceAndHistories() throws {
        // Swapping A and B negates the difference.
        let setup = ComparisonSetup.make(lesson: .interactingVortices, adjustment: .rotation(.same), variable: .rotation)!
        var results: [[[SIMD2<Float>]]] = []
        for s in [setup, setup.swapped] {
            let a = lesson(.interactingVortices, s.adjustmentA)
            let session = ComparisonSession(metal: metal, setup: s)!
            var samples = startSamples(a, session)
            advance(a, session, from: 0, to: 50, samples: &samples)
            results.append(DisplayField.allCases.map { differenceValues(a, session, field: $0) })
        }
        for (index, field) in DisplayField.allCases.enumerated() {
            let d = results[0][index], e = results[1][index]
            require(zip(d, e).allSatisfy { $0 == -$1 }, "Swapping A and B must negate A − B for \(field.title)")
            require(d.contains { $0 != .zero }, "Same vs opposite rotation must differ in \(field.title)")
        }
        note("difference: swapping A and B negates A − B exactly for dye, pressure (relative to each mean), velocity and vorticity at step 50 (same vs opposite rotation)")

        // Constant (3, 4): energy 12.5 × area; zero enstrophy everywhere, the interior included.
        let a = lesson(.advection, .speed(.normal))
        let session = ComparisonSession(metal: metal, setup: .identical(lesson: .advection, adjustment: .speed(.normal)))!
        let constant = texture(Array(repeating: SIMD2<Float>(3, 4), count: n * n))
        let c = metal.newCommandBuffer(); let blit = c.makeBlitCommandEncoder()!
        for s in [a, session.b] { blit.copy(from: constant, to: s.velocity.ping) }
        blit.endEncoding()
        for s in [a, session.b] { s.encodeFinalCurl(command: c, data: s.uniform(tuning: .lesson)) }
        var sample: ComparisonSample?
        session.encodeSample(command: c, a: a, step: 0) { sample = $0 }
        finish(c); spin(until: { sample != nil }, "constant sample")
        let area = Double(n * n)
        require(sample!.energy.x == 12.5 * area && sample!.energy.y == 12.5 * area, "Constant (3, 4): energy \(sample!.energy) vs \(12.5 * area)")
        require(sample!.enstrophy == .zero && sample!.interiorEnstrophy == .zero, "Constant (3, 4): enstrophy \(sample!.enstrophy)")
        note("difference: constant (3, 4) → energy \(sample!.energy.x) = 12.5 × \(Int(area)) cells²; enstrophy 0 over every cell and the interior. Edge convention: sums over every cell, ΔA = 1, edge ring included")

        // History rules: contiguous, current generation, at most 601.
        var lab = ComparisonLab()
        lab.clearHistory(generation: 7)
        let zero = ComparisonSample(step: 0, energy: .zero, enstrophy: .zero, interiorEnstrophy: .zero)
        require(lab.append(zero, generation: 7) && !lab.append(zero, generation: 7), "Step 0 once")
        require(!lab.append(ComparisonSample(step: 2, energy: .zero, enstrophy: .zero, interiorEnstrophy: .zero), generation: 7), "No gaps")
        require(!lab.append(ComparisonSample(step: 1, energy: .zero, enstrophy: .zero, interiorEnstrophy: .zero), generation: 6), "No stale generation")
        for step in 1...600 { require(lab.append(ComparisonSample(step: step, energy: .zero, enstrophy: .zero, interiorEnstrophy: .zero), generation: 7), "step \(step)") }
        require(!lab.append(ComparisonSample(step: 601, energy: .zero, enstrophy: .zero, interiorEnstrophy: .zero), generation: 7), "At most 601 entries")
        note("difference: history accepts steps 0…600 once each in order, rejects gaps, stale generations and a 602nd entry")
    }

    // MARK: E1/E3 — Renderer lifecycle

    func lifecycle() throws {
        let (renderer, view) = lessonRenderer(.interactingVortices, adjustment: .rotation(.same))
        step(renderer, view, 3)
        let before = fields(renderer.simulation)
        // Low memory: B cannot be created, A is untouched and runs alone.
        ComparisonSession.failNextAllocationForTesting = true
        renderer.setComparisonShown(true)
        require(!renderer.state.comparing && renderer.comparison == nil, "Allocation failure must not start a comparison")
        require(renderer.state.comparison.failure == ComparisonCopy.allocationFailure, "Allocation failure is explained")
        require(renderer.state.stepCount == 3 && fields(renderer.simulation) == before, "Allocation failure preserves A")
        note("lifecycle: refused B allocation → \"\(ComparisonCopy.allocationFailure)\"; A unchanged at step 3")

        renderer.setLoopShown(true); renderer.setInspecting(true)
        renderer.setComparisonShown(true)
        require(renderer.state.comparing && renderer.comparison != nil && renderer.state.stepCount == 0, "Comparison restarts both at step 0")
        require(!renderer.state.showsLoop && !renderer.state.lab.isInspecting && !renderer.state.offersPaths && !renderer.state.offersProjection, "Other tools are off while comparing")
        require(renderer.comparison!.setup.adjustmentB == .rotation(.opposite) || renderer.state.comparison.variable == .pressureIterations, "B differs in one parameter")
        renderer.perform(.choose("lab.compare.variable", 0))
        require(renderer.state.comparison.variable == .rotation && renderer.comparison!.setup.adjustmentB == .rotation(.opposite), "Rotation comparison")
        spin(until: { renderer.state.comparison.history.count == 1 }, "step 0 sample")
        step(renderer, view, 5)
        spin(until: { renderer.state.comparison.history.count == 6 }, "six samples")
        for _ in 0..<3 { renderer.draw(in: view); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        drainGPU(); RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        require(renderer.state.comparison.history.count == 6 && renderer.state.stepCount == 5, "Paused redraws append no samples and take no steps")
        require(renderer.state.comparison.history.map(\.step) == Array(0...5), "Samples are labelled 0…5")
        // One clock: A and B equal a fresh pair advanced 5 steps.
        let a = lesson(.interactingVortices, .rotation(.same)), b = lesson(.interactingVortices, .rotation(.opposite))
        let c = metal.newCommandBuffer()
        for s in 0..<5 {
            a.encodeStep(command: c, tuning: .lesson, mode: .experiment(.interactingVortices), adjustment: .rotation(.same), step: s)
            b.encodeStep(command: c, tuning: .lesson, mode: .experiment(.interactingVortices), adjustment: .rotation(.opposite), step: s)
        }
        finish(c)
        require(fields(renderer.simulation) == fields(a) && fields(renderer.comparison!.b) == fields(b), "Comparison runs equal independent runs at step 5")
        note("lifecycle: one clock — after 5 accepted steps A and B equal independent same- and opposite-rotation runs; paused redraws added no sample")

        // Restart, setting change and variable change restart both.
        renderer.restartCurrentSimulation()
        spin(until: { renderer.state.comparison.history.count == 1 }, "restart sample")
        require(renderer.state.stepCount == 0 && renderer.state.comparison.history[0].step == 0, "Restart clears the history")
        renderer.setExperimentAdjustment(.rotation(.opposite))
        require(renderer.comparison!.setup.adjustmentA == .rotation(.opposite) && renderer.comparison!.setup.adjustmentB == .rotation(.same), "A follows the lesson setting; B the opposite")
        renderer.perform(.choose("lab.compare.variable", 1))
        require(renderer.comparison!.setup.pressurePassesB == 10 && renderer.comparison!.setup.adjustmentB == .rotation(.opposite), "Pressure comparison keeps the setting")
        spin(until: { renderer.state.comparison.history.count == 1 }, "variable sample")

        // A failed sample restarts both and explains why.
        step(renderer, view, 2)
        spin(until: { renderer.state.comparison.history.count == 3 }, "three samples")
        renderer.comparison!.failNextSampleForTesting = true
        step(renderer, view, 1)
        spin(until: { renderer.state.comparison.failure != nil }, "failure")
        spin(until: { renderer.state.comparison.history.count == 1 }, "restart after failure")
        require(renderer.state.stepCount == 0 && renderer.state.comparing && renderer.state.comparison.failure == ComparisonCopy.sampleFailure, "Clean explained restart")
        note("lifecycle: restart, setting and parameter changes restart both; a failed sample → \"\(ComparisonCopy.sampleFailure)\"")

        // Completion together; exit releases B and keeps A.
        step(renderer, view, 600)
        spin(until: { renderer.state.comparison.history.count == 601 }, "601 samples", timeout: 60)
        require(renderer.state.complete && !renderer.state.canStep, "Both complete at 600")
        var probe = renderer.state; require(!probe.requestSingleStep(), "No step past completion")
        let finalA = fields(renderer.simulation)
        renderer.perform(.press("lab.compare.cursor.back50"))
        require(renderer.state.comparison.shownSample?.step == 550, "Cursor back 50")
        renderer.perform(.press("lab.compare.cursor.latest"))
        require(renderer.state.comparison.shownSample?.step == 600, "Cursor latest")
        renderer.setComparisonShown(false)
        require(renderer.comparison == nil && !renderer.state.comparing && renderer.state.stepCount == 600 && fields(renderer.simulation) == finalA, "Exit releases B and keeps A")
        require(renderer.state.offersPaths && renderer.state.offersLoop, "Tools return after the comparison")
        note("lifecycle: both completed at step 600 with 601 samples; cursor moved to 550 and back; exit released B, A kept at step 600 unchanged")
    }

    // MARK: G5 — one causal example per variable

    func causal() throws {
        print("| Lesson | B differs in | Step | Energy A | Energy B | B ÷ A | Enstrophy A | Enstrophy B |")
        print("|---|---|---|---|---|---|---|---|")
        for (id, adjustment, variable) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal), ComparisonVariable.initialSpeed),
                                           (.interactingVortices, .rotation(.same), .rotation),
                                           (.dyeStretching, .strength(.strong), .pressureIterations)] {
            let setup = ComparisonSetup.make(lesson: id, adjustment: adjustment, variable: variable)!
            let a = lesson(id, setup.adjustmentA)
            let session = ComparisonSession(metal: metal, setup: setup)!
            var samples = startSamples(a, session)
            advance(a, session, from: 0, to: 600, samples: &samples)
            for step in [0, 100, 300, 600] {
                let s = samples[step]
                print("| \(id.title) | \(variable.title): \(ComparisonCopy.setup(setup).split(separator: "B:").last!.trimmingCharacters(in: .whitespaces)) | \(step) | \(ComparisonCopy.number(s.energy.x)) | \(ComparisonCopy.number(s.energy.y)) | \(ComparisonCopy.fixed(s.energy.y / max(1e-30, s.energy.x), 3)) | \(ComparisonCopy.number(s.enstrophy.x)) | \(ComparisonCopy.number(s.enstrophy.y)) |")
            }
            require(samples[600].energy.x != samples[600].energy.y, "\(id.title): the changed parameter must change the outcome")
        }
        note("causal: each single-parameter change gives a different energy history (table above)")
    }

    // MARK: G5 — dual-session timing (optimized, no validation)

    struct Run { var busy: Double; var allocated: Int }
    func run(_ kind: String, steps: Int, target: MTLTexture) -> Run {
        let setup = ComparisonSetup.make(lesson: .interactingVortices, adjustment: .rotation(.same), variable: .rotation)!
        let a = lesson(.interactingVortices, .rotation(.same)), b = lesson(.interactingVortices, .rotation(.opposite))
        let visualizationA = FieldVisualization(metal: metal), visualizationB = FieldVisualization(metal: metal)
        let before = device.currentAllocatedSize
        let session = kind.hasPrefix("comparison") ? ComparisonSession(metal: metal, setup: setup) : nil
        if let session { _ = startSamples(a, session) }
        let allocated = device.currentAllocatedSize - before
        let full = MTLViewport(originX: 0, originY: 0, width: Double(target.width), height: Double(target.height), znear: 0, zfar: 1)
        let panes = Array(zip([ComparisonPane.a, .b, .difference], ComparisonSession.paneViewports(count: 3, width: Double(target.width), height: Double(target.height))))
        let point = SIMD2<Float>(Float(target.width) / 2, Float(target.height) / 2)
        var all: [MTLCommandBuffer] = [], inFlight: [MTLCommandBuffer] = []
        func submit(_ command: MTLCommandBuffer) {
            command.commit(); all.append(command); inFlight.append(command)
            if inFlight.count == 3 { inFlight.removeFirst().waitUntilCompleted() }
        }
        for step in 0..<steps {
            switch kind {
            case "single":
                let c = metal.newCommandBuffer()
                a.encodeStep(command: c, tuning: .lesson, mode: .experiment(.interactingVortices), adjustment: .rotation(.same), step: step)
                visualizationA.encodePresentation(command: c, simulation: a, destination: target, viewport: full, pointSize: point,
                                                  mode: .experiment(.interactingVortices), field: .vorticity, options: DisplayOptions())
                submit(c)
            case "two serial":
                for (s, v, adj) in [(a, visualizationA, ExperimentAdjustment.rotation(.same)), (b, visualizationB, .rotation(.opposite))] {
                    let c = metal.newCommandBuffer()
                    s.encodeStep(command: c, tuning: .lesson, mode: .experiment(.interactingVortices), adjustment: adj, step: step)
                    v.encodePresentation(command: c, simulation: s, destination: target, viewport: full, pointSize: point,
                                         mode: .experiment(.interactingVortices), field: .vorticity, options: DisplayOptions())
                    submit(c)
                }
            default:
                let c = metal.newCommandBuffer()
                a.encodeStep(command: c, tuning: .lesson, mode: .experiment(.interactingVortices), adjustment: .rotation(.same), step: step)
                session!.encodeStep(command: c, step: step)
                session!.encodeSample(command: c, a: a, step: step + 1) { _ in }
                if kind == "comparison" || step % 2 == 0 {
                    session!.encodePresentation(command: c, a: a, visualizationA: visualizationA, destination: target, panes: panes, field: .vorticity)
                }
                submit(c)
            }
        }
        for c in inFlight { c.waitUntilCompleted() }
        require(all.allSatisfy { $0.status == .completed }, "A timed command buffer did not complete")
        let intervals = all.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
        var busy = 0.0, open = intervals[0]
        for interval in intervals.dropFirst() {
            if interval.0 > open.1 { busy += open.1 - open.0; open = interval } else { open.1 = max(open.1, interval.1) }
        }
        busy += open.1 - open.0
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return Run(busy: busy * 1000 / Double(steps), allocated: allocated)
    }
    func timing() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 1024, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let kinds = ["single", "two serial", "comparison", "comparison, drawn every other step"]
        for kind in kinds { _ = run(kind, steps: 600, target: target) }   // warm-up
        var busy: [String: [Double]] = [:], allocated: [String: Int] = [:]
        for _ in 0..<3 { for kind in kinds { let r = run(kind, steps: 600, target: target); busy[kind, default: []].append(r.busy); allocated[kind] = r.allocated } }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let serial = median(busy["two serial"]!)
        for kind in kinds {
            let m = median(busy[kind]!)
            print(String(format: "%@: run GPU busy ms/step %@; median %.4f; ÷ two serial %.3f", kind,
                         busy[kind]!.map { String(format: "%.4f", $0) }.joined(separator: ", "), m, m / serial))
        }
        print("comparison resources (B run, difference texture, history, statistics): \(allocated["comparison"]!) bytes allocated")
        print("device \(device.name); drawable 2048×1024 bgra8; Two interacting vortices, same vs opposite rotation; one warm-up then 3 matched 600-step runs; thermal state \(ProcessInfo.processInfo.thermalState.rawValue)")
        print("budget statistic: median over 3 runs of GPU busy time per step; comparison ≤ 1.25 × two serial single-run advances (each with its own full-canvas draw)")
        let ratio = median(busy["comparison"]!) / serial
        if ratio > 1.25 {
            let reduced = median(busy["comparison, drawn every other step"]!) / serial
            require(reduced <= 1.25, "Comparison exceeds 1.25× two serial advances even when drawn every other step (\(ratio), \(reduced))")
            print(String(format: "OVER BUDGET at every-step drawing (%.3f); drawing every other step: %.3f", ratio, reduced))
        } else {
            print(String(format: "comparison within budget at every-step drawing (%.3f)", ratio))
        }
    }
}
