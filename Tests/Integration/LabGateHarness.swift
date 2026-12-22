import Foundation
import MetalKit
import simd

/// Fluid Lab G2/G3 gate checks: tools on vs off leave the simulation unchanged; overlay GPU budget.
/// Usage: lab-gate <metallib> <mode>
@main
@MainActor
struct LabGateHarness {
    static func main() throws {
        try runLabHarness(["invariance": { try ($0 as! GateCheck).invariance() },
                           "timing": { try ($0 as! GateCheck).timing() }],
                          make: { GateCheck(device: $0, library: $1) })
    }
}

@MainActor
final class GateCheck: LabCheck {
    /// Everything a lesson run produces that a learner can see or a later step reads.
    func snapshot(_ renderer: Renderer) -> [[UInt8]] {
        let s = renderer.simulation!
        var out = [s.velocity.ping, s.density.ping, s.pressure.ping, s.finalCurl.ping].map { t -> [UInt8] in
            read(t).withUnsafeBytes { Array($0) }
        }
        out.append(readBuffer(s.particles.positions, as: UInt8.self, count: s.particles.positions.length))
        if let tracer = s.seedTracer { out.append(readBuffer(tracer.state, as: UInt8.self, count: tracer.state.length)) }
        if let grid = s.materialGrid { out.append(readBuffer(grid.nodes, as: UInt8.self, count: grid.nodes.length)) }
        return out
    }

    func invariance() throws {
        for (lesson, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)),
                                     (.interactingVortices, .rotation(.opposite)),
                                     (.dyeStretching, .strength(.strong))] {
            let (off, offView) = lessonRenderer(lesson, adjustment: adjustment)
            let (on, onView) = lessonRenderer(lesson, adjustment: adjustment)
            on.setDisplayStyle(.engraved)
            on.setStreamlineShown(true); on.setTrailShown(true)
            if lesson == .dyeStretching { on.setGridShown(true); on.setSelectingCell(true) }
            if lesson == .interactingVortices { on.setLoopShown(true); on.applyLoopPreset(.bothCores); on.setContours(true) }
            var checked: [Int] = []
            for target in [0, 1, 100, 600] {
                step(off, offView, target - off.state.stepCount); step(on, onView, target - on.state.stepCount)
                // Paused redraws and measurements on the tool run only.
                on.requestLabSamples()
                for _ in 0..<3 { on.draw(in: onView); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                drainGPU()
                require(off.state.stepCount == target && on.state.stepCount == target, "Step counts diverged")
                let a = snapshot(off), b = snapshot(on)
                require(a.count == b.count && zip(a, b).allSatisfy { $0 == $1 }, "\(lesson.title): tools changed the simulation at step \(target)")
                checked.append(target)
            }
            require(off.labTools == nil, "The plain run must not create lab tools")
            note("\(lesson.title) (\(adjustment.title)): velocity, dye, pressure, curl, particles, seed tracer and grid bitwise equal with every tool on vs off at steps \(checked.map(String.init).joined(separator: ", "))")
        }
    }

    // MARK: Timing (optimized build, no validation)

    enum Configuration: String, CaseIterable { case baseline, overlays, overlaysEngraved = "overlays + Engraved LIC every step" }

    /// One timed run. `busy` is the union of command-buffer GPU intervals per frame: sustained GPU cost, independent of
    /// how far buffers overlap. Per-buffer durations (median, p95) describe latency and its tail.
    struct RunTiming { var busy, median, p95, span, cpuEncode, cpuBlocked: Double }

    func timedRun(_ configuration: Configuration, lesson: ExperimentID, adjustment: ExperimentAdjustment, steps: Int, target: MTLTexture,
                  tools: (grid: MaterialGrid?, flow: FlowLines, loop: CirculationMeasurement, tracer: SeedTracer)) -> RunTiming {
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let visualization = FieldVisualization(metal: metal)
        let mode = SimulationMode.experiment(lesson)
        let reset = metal.newCommandBuffer()
        simulation.encodeReset(command: reset, mode: mode, adjustment: adjustment); finish(reset)
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(target.width), height: Double(target.height), znear: 0, zfar: 1)
        let pointSize = SIMD2<Float>(Float(target.width) / 2, Float(target.height) / 2)
        let results = device.makeBuffer(length: 3 * 64, options: .storageModeShared)!
        let seed = PathLab.defaultSeed(for: lesson)
        let field: DisplayField = lesson == .interactingVortices ? .vorticity : .density
        var times: [Double] = [], inFlight: [MTLCommandBuffer] = [], all: [MTLCommandBuffer] = []
        var cpuEncode = 0.0, cpuBlocked = 0.0
        for step in 0..<steps {
            let encodeStart = CACurrentMediaTime()
            let command = metal.newCommandBuffer()
            simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step)
            let overlays = configuration != .baseline
            let lic = configuration == .overlaysEngraved
                ? tools.flow.lic(command: command, velocity: simulation.velocity.ping, key: LICCacheKey(generation: 1, step: step, width: target.width, height: target.height))
                : nil
            visualization.encodePresentation(command: command, simulation: simulation, destination: target, viewport: viewport,
                                             pointSize: pointSize, mode: mode, field: field, options: DisplayOptions(arrows: true),
                                             style: configuration == .overlaysEngraved ? .engraved : .plain, lic: lic,
                                             contourExtent: overlays && lesson == .interactingVortices ? 0.08 : 0, labOverlay: {
                guard overlays else { return }
                if let grid = simulation.materialGrid {
                    grid.encodeDisplay(command: command, destination: target, viewport: viewport, pointSize: pointSize, selected: SIMD2(3, 3), grid: SIMD2(repeating: Float(self.n)))
                }
                tools.flow.encodeTrace(command: command, velocity: simulation.velocity.ping, seed: seed / Float(self.n))
                tools.flow.encodeDisplay(command: command, destination: target, viewport: viewport, pointSize: pointSize,
                                         tracer: simulation.seedTracer!, streamline: true, trail: true)
                if lesson == .interactingVortices {
                    tools.loop.encodeGlyph(command: command, destination: target, viewport: viewport, pointSize: pointSize,
                                           circle: LoopPreset.bothCores.circle, grid: Float(self.n), handles: true)
                }
            })
            if overlays {   // the measurements a running lesson publishes (every step here: worst case)
                if lesson == .interactingVortices {
                    tools.loop.encode(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                                      statistics: visualization.statistics, loops: [LoopPreset.bothCores.circle, LoopPreset.oneCore.circle],
                                      resolution: .fine, to: results, offset: 64 * (step % 3))
                }
            }
            command.commit(); inFlight.append(command); all.append(command)
            let committed = CACurrentMediaTime(); cpuEncode += committed - encodeStart
            if inFlight.count == 3 {
                let done = inFlight.removeFirst(); done.waitUntilCompleted()
                cpuBlocked += CACurrentMediaTime() - committed
                times.append((done.gpuEndTime - done.gpuStartTime) * 1000)
            }
        }
        for done in inFlight { done.waitUntilCompleted(); times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
        require(all.allSatisfy { $0.status == .completed }, "A timed command buffer did not complete")
        let intervals = all.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
        var busy = 0.0, open = intervals[0]
        for interval in intervals.dropFirst() {
            if interval.0 > open.1 { busy += open.1 - open.0; open = interval } else { open.1 = max(open.1, interval.1) }
        }
        busy += open.1 - open.0
        let perFrame = 1000 / Double(steps), span = intervals.map(\.1).max()! - intervals[0].0
        return RunTiming(busy: busy * perFrame, median: median(times), p95: p95(times), span: span * perFrame,
                         cpuEncode: cpuEncode * perFrame, cpuBlocked: cpuBlocked * perFrame)
    }
    func p95(_ values: [Double]) -> Double { let s = values.sorted(); return s[min(s.count - 1, Int((Double(s.count) * 0.95).rounded(.up)) - 1)] }
    func median(_ values: [Double]) -> Double { let s = values.sorted(); return s[s.count / 2] }

    func timing() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 2048, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let tools = (grid: nil as MaterialGrid?, flow: FlowLines(metal: metal), loop: try CirculationMeasurement(metal: metal), tracer: SeedTracer(metal: metal)!)
        var overBudget: [String] = []
        for (lesson, adjustment) in [(ExperimentID.dyeStretching, ExperimentAdjustment.strength(.strong)), (.interactingVortices, .rotation(.same))] {
            for configuration in Configuration.allCases {   // warm-up
                markUndrawn(target)
                _ = timedRun(configuration, lesson: lesson, adjustment: adjustment, steps: 600, target: target, tools: tools)
                requireFieldDrawn(target, "\(lesson.title) · \(configuration.rawValue)")
            }
            var runs: [Configuration: [RunTiming]] = [:]
            let before = device.currentAllocatedSize
            for _ in 0..<3 { for configuration in Configuration.allCases {
                runs[configuration, default: []].append(timedRun(configuration, lesson: lesson, adjustment: adjustment, steps: 600, target: target, tools: tools))
            } }
            func statistic(_ configuration: Configuration, _ key: KeyPath<RunTiming, Double>) -> Double { median(runs[configuration]!.map { $0[keyPath: key] }) }
            let baseBusy = statistic(.baseline, \.busy), baseP95 = statistic(.baseline, \.p95)
            for configuration in Configuration.allCases {
                let busy = statistic(configuration, \.busy), ratio = busy / baseBusy
                print(String(format: "%@ · %@: run GPU busy ms/frame %@; median %.4f; ratio %.3f", lesson.title, configuration.rawValue,
                             runs[configuration]!.map { String(format: "%.4f", $0.busy) }.joined(separator: ", "), busy, ratio))
                print(String(format: "    diagnostics (medians of runs): buffer median %.4f ms, p95 %.4f ms (p95 ratio %.3f); span %.4f ms/frame; CPU encode %.4f, blocked %.4f ms/frame",
                             statistic(configuration, \.median), statistic(configuration, \.p95), statistic(configuration, \.p95) / baseP95,
                             statistic(configuration, \.span), statistic(configuration, \.cpuEncode), statistic(configuration, \.cpuBlocked)))
                if ratio > 1.25 { overBudget.append("\(lesson.title) · \(configuration.rawValue) \(String(format: "%.3f", ratio))") }
            }
            print("allocated before matched runs \(before) B, after \(device.currentAllocatedSize) B")
        }
        print("device \(device.name); drawable 2048×2048 bgra8; arrows on; LIC capped at \(FlowLines.licMaximumSide) px per side; thermal state \(ProcessInfo.processInfo.thermalState.rawValue)")
        print("budget statistic: median over 3 runs of GPU busy time per frame (union of command-buffer GPU intervals), ≤ 1.25× baseline")
        // Overlays (grid, paths, loop, contours, measurements) must fit the budget; Engraved LIC is reported and,
        // if over, the app keeps it as a frozen paused layer.
        let overlaysOver = overBudget.filter { !$0.contains("LIC") }
        require(overlaysOver.isEmpty, "Overlays exceed the 1.25× GPU busy-time budget: \(overlaysOver)")
        print(overBudget.isEmpty ? "Engraved LIC every step is within budget" : "OVER BUDGET (handled by paused-only LIC): \(overBudget.joined(separator: "; "))")
    }
}
