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

    enum Configuration: String, CaseIterable { case baseline, overlays, overlaysEngraved = "overlays + Engraved LIC every step", noTrace = "overlays − trace", noLoopMeasure = "overlays − loop measurement", noContours = "overlays − contours", noGlyph = "overlays − loop glyph", noPaths = "overlays − streamline/trail draw" }

    var maxInFlight = 3
    var lastStats = ""
    var lastBusy = 0.0
    func timedRun(_ configuration: Configuration, lesson: ExperimentID, adjustment: ExperimentAdjustment, steps: Int, target: MTLTexture,
                  tools: (grid: MaterialGrid?, flow: FlowLines, loop: CirculationMeasurement, tracer: SeedTracer)) -> [Double] {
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
        var times: [Double] = [], inFlight: [MTLCommandBuffer] = [], all: [MTLCommandBuffer] = []; var cpu = 0.0, wait = 0.0
        for step in 0..<steps {
            let t0 = CACurrentMediaTime()
            let command = metal.newCommandBuffer()
            simulation.encodeStep(command: command, tuning: .lesson, mode: mode, adjustment: adjustment, step: step)
            let overlays = configuration != .baseline
            let lic = configuration == .overlaysEngraved
                ? tools.flow.lic(command: command, velocity: simulation.velocity.ping, key: LICCacheKey(generation: 1, step: step, width: target.width, height: target.height))
                : nil
            visualization.encodePresentation(command: command, simulation: simulation, destination: target, viewport: viewport,
                                             pointSize: pointSize, mode: mode, field: field, options: DisplayOptions(arrows: true),
                                             style: configuration == .overlaysEngraved ? .engraved : .plain, lic: lic,
                                             contourExtent: overlays && configuration != .noContours && lesson == .interactingVortices ? 0.08 : 0) {
                guard overlays else { return }
                if let grid = simulation.materialGrid {
                    grid.encodeDisplay(command: command, destination: target, viewport: viewport, pointSize: pointSize, selected: SIMD2(3, 3), grid: Float(self.n))
                }
                if configuration != .noTrace { tools.flow.encodeTrace(command: command, velocity: simulation.velocity.ping, seed: seed / Float(self.n)) }
                if configuration != .noPaths { tools.flow.encodeDisplay(command: command, destination: target, viewport: viewport, pointSize: pointSize,
                                         tracer: simulation.seedTracer!, streamline: true, trail: true) }
                if lesson == .interactingVortices && configuration != .noGlyph {
                    tools.loop.encodeGlyph(command: command, destination: target, viewport: viewport, pointSize: pointSize,
                                           circle: LoopPreset.bothCores.circle, grid: Float(self.n), handles: true)
                }
            }
            if overlays {   // the measurements a running lesson publishes (every step here: worst case)
                if lesson == .interactingVortices && configuration != .noLoopMeasure {
                    tools.loop.encode(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                                      statistics: visualization.statistics, loops: [LoopPreset.bothCores.circle, LoopPreset.oneCore.circle],
                                      resolution: .fine, to: results, offset: 64 * (step % 3))
                }
            }
            command.commit(); inFlight.append(command); all.append(command)
            let t1 = CACurrentMediaTime(); cpu += t1 - t0
            if inFlight.count == maxInFlight {
                let done = inFlight.removeFirst(); done.waitUntilCompleted(); wait += CACurrentMediaTime() - t1
                times.append((done.gpuEndTime - done.gpuStartTime) * 1000)
            }
        }
        for done in inFlight { done.waitUntilCompleted(); times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
        let iv = all.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
        var busy = 0.0, curS = iv[0].0, curE = iv[0].1
        for (s, e) in iv.dropFirst() { if s > curE { busy += curE - curS; curS = s; curE = e } else { curE = max(curE, e) } }
        busy += curE - curS
        let span = (iv.map { $0.1 }.max()! - iv[0].0)
        let f = Double(steps)
        lastBusy = busy * 1000 / f
        lastStats = String(format: "median %.3f p95 %.3f ms/buffer | span %.3f, GPU busy %.3f, CPU encode %.3f, CPU blocked %.3f ms/frame", median(times), p95(times), span * 1000 / f, busy * 1000 / f, cpu * 1000 / f, wait * 1000 / f)
        return times
    }
    func p95(_ values: [Double]) -> Double { let s = values.sorted(); return s[min(s.count - 1, Int((Double(s.count) * 0.95).rounded(.up)) - 1)] }
    func median(_ values: [Double]) -> Double { let s = values.sorted(); return s[s.count / 2] }

    func timing() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 2048, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let tools = (grid: nil as MaterialGrid?, flow: FlowLines(metal: metal), loop: try CirculationMeasurement(metal: metal), tracer: SeedTracer(metal: metal))
        
        for (lesson, adjustment) in [(ExperimentID.dyeStretching, ExperimentAdjustment.strength(.strong)), (.interactingVortices, .rotation(.same))] {
            for configuration in Configuration.allCases {   // warm-up
                _ = timedRun(configuration, lesson: lesson, adjustment: adjustment, steps: 600, target: target, tools: tools)
            }
            guard lesson == .interactingVortices else { continue }
            let configs: [Configuration] = [.baseline, .overlays, .noTrace, .noLoopMeasure, .noContours, .noGlyph, .noPaths]
            var busy: [Configuration: [Double]] = [:]
            for round in 0..<4 { for config in (round % 2 == 0 ? configs : configs.reversed()) {
                _ = timedRun(config, lesson: lesson, adjustment: adjustment, steps: 600, target: target, tools: tools)
                busy[config, default: []].append(lastBusy)
                print("\(lesson.title) round=\(round) \(config.rawValue): \(lastStats)")
            } }
            let base = median(busy[.baseline]!), all = median(busy[.overlays]!)
            for config in configs {
                let m = median(busy[config]!)
                print(String(format: "SUMMARY %@: GPU busy median %.3f ms/frame, ratio %.3f, vs all overlays %+.3f ms", config.rawValue, m, m / base, m - all))
            }
        }
    }
}
