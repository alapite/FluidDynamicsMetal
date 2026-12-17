import Foundation
import MetalKit
import simd
@main @MainActor struct SlopeHarness {
    static func main() throws { try runLabHarness(["slope": { try ($0 as! SlopeCheck).run() }], make: { SlopeCheck(device: $0, library: $1) }) }
}
/// Scratch: per-component overlay cost by amplification (component encoded K times per frame).
@MainActor final class SlopeCheck: LabCheck {
    func run() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 2048, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: 2048, height: 2048, znear: 0, zfar: 1)
        let pointSize = SIMD2<Float>(1024, 1024)
        let visualization = FieldVisualization(metal: metal), flow = FlowLines(metal: metal), loop = try CirculationMeasurement(metal: metal)
        let results = device.makeBuffer(length: 3 * 64, options: .storageModeShared)!
        typealias Extra = (MTLCommandBuffer, FluidSimulation) -> Void
        let lesson = ExperimentID.interactingVortices, mode = SimulationMode.experiment(lesson), adjustment = ExperimentAdjustment.rotation(.same)
        let seed = PathLab.defaultSeed(for: lesson) / Float(n)
        let components: [(String, Extra)] = [
            ("empty load/store pass", { c, _ in FieldVisualization.encoder(command: c, destination: target, viewport: viewport, load: .load).endEncoding() }),
            ("streamline trace (compute)", { c, s in flow.encodeTrace(command: c, velocity: s.velocity.ping, seed: seed) }),
            ("streamline+trail display pass", { c, s in flow.encodeDisplay(command: c, destination: target, viewport: viewport, pointSize: pointSize, tracer: s.seedTracer!, streamline: true, trail: true) }),
            ("loop glyph pass", { c, _ in loop.encodeGlyph(command: c, destination: target, viewport: viewport, pointSize: pointSize, circle: LoopPreset.bothCores.circle, grid: Float(self.n), handles: true) }),
            ("loop measurement, 2 fine loops", { c, s in loop.encode(command: c, velocity: s.velocity.ping, curl: s.finalCurl.ping, statistics: visualization.statistics, loops: [LoopPreset.bothCores.circle, LoopPreset.oneCore.circle], resolution: .fine, to: results, offset: 0) }),
            ("field pass, no contours", { c, s in visualization.encodeField(command: c, simulation: s, destination: target, viewport: viewport, field: .vorticity) }),
            ("field pass with contours", { c, s in visualization.encodeField(command: c, simulation: s, destination: target, viewport: viewport, field: .vorticity, contourExtent: 0.08) }),
            ("arrows pass", { c, s in visualization.encodeArrows(command: c, simulation: s, destination: target, viewport: viewport, pointSize: pointSize, sparse: true) }),
        ]
        func frames(_ extra: Extra?, copies: Int) -> Double {
            let s = FluidSimulation(width: n, height: n, metal: metal)
            var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
            var times: [Double] = []
            for step in 0..<260 {
                c = metal.newCommandBuffer()
                s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step)
                visualization.encodePresentation(command: c, simulation: s, destination: target, viewport: viewport, pointSize: pointSize,
                                                 mode: mode, field: .vorticity, options: DisplayOptions(arrows: true)) {
                    if let extra { for _ in 0..<copies { extra(c, s) } }
                }
                finish(c)
                if step >= 20 { times.append((c.gpuEndTime - c.gpuStartTime) * 1000) }
            }
            let sorted = times.sorted(); return sorted[sorted.count / 2]
        }
        for round in 0..<2 {
            let base = frames(nil, copies: 0)
            note(String(format: "round %d baseline median %.4f ms", round, base))
            for (name, extra) in components {
                let one = frames(extra, copies: 1), four = frames(extra, copies: 4), base2 = frames(nil, copies: 0)
                let b = (base + base2) / 2
                note(String(format: "  %@: +1 → %+.4f ms, +4 → %+.4f ms (slope %.4f ms/copy)", name, one - b, four - b, (four - b) / 4))
            }
        }
    }
}
