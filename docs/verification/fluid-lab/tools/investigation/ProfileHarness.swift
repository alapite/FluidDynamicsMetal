import Foundation
import MetalKit
import simd
@main @MainActor struct ProfileHarness {
    static func main() throws { try runLabHarness(["profile": { try ($0 as! ProfileCheck).run() }], make: { ProfileCheck(device: $0, library: $1) }) }
}
/// Scratch: 400 pipelined Vortices frames with every overlay on, for Metal System Trace.
@MainActor final class ProfileCheck: LabCheck {
    func run() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 2048, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: 2048, height: 2048, znear: 0, zfar: 1)
        let pointSize = SIMD2<Float>(1024, 1024)
        let visualization = FieldVisualization(metal: metal), flow = FlowLines(metal: metal), loop = try CirculationMeasurement(metal: metal)
        let results = device.makeBuffer(length: 3 * 64, options: .storageModeShared)!
        let lesson = ExperimentID.interactingVortices, mode = SimulationMode.experiment(lesson), adjustment = ExperimentAdjustment.rotation(.same)
        let seed = PathLab.defaultSeed(for: lesson) / Float(n)
        let s = FluidSimulation(width: n, height: n, metal: metal)
        var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
        var inFlight: [MTLCommandBuffer] = []
        for step in 0..<400 {
            c = metal.newCommandBuffer()
            s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step)
            visualization.encodePresentation(command: c, simulation: s, destination: target, viewport: viewport, pointSize: pointSize,
                                             mode: mode, field: .vorticity, options: DisplayOptions(arrows: true), contourExtent: 0.08) {
                flow.encodeTrace(command: c, velocity: s.velocity.ping, seed: seed)
                flow.encodeDisplay(command: c, destination: target, viewport: viewport, pointSize: pointSize, tracer: s.seedTracer!, streamline: true, trail: true)
                loop.encodeGlyph(command: c, destination: target, viewport: viewport, pointSize: pointSize, circle: LoopPreset.bothCores.circle, grid: Float(self.n), handles: true)
            }
            loop.encode(command: c, velocity: s.velocity.ping, curl: s.finalCurl.ping, statistics: visualization.statistics,
                        loops: [LoopPreset.bothCores.circle, LoopPreset.oneCore.circle], resolution: .fine, to: results, offset: 64 * (step % 3))
            c.commit(); inFlight.append(c)
            if inFlight.count == 3 { inFlight.removeFirst().waitUntilCompleted() }
        }
        inFlight.forEach { $0.waitUntilCompleted() }
        note("profiled 400 frames")
    }
}
