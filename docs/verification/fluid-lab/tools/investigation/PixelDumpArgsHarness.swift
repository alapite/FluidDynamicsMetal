import Foundation
import MetalKit
import simd
@main @MainActor struct CompareHarness {
    static func main() throws { try runLabHarness(["dump": { try ($0 as! DumpCheck).run() }], make: { DumpCheck(device: $0, library: $1) }) }
}
/// Scratch: dumps Vortices frames (curl field + contours + loop glyph) at fixed steps for pixel comparison.
@MainActor final class DumpCheck: LabCheck {
    func run() throws {
        let out = CommandLine.arguments[3]
        let side = Int(CommandLine.arguments[4])!
        let target = renderTarget(side: side)
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(side), height: Double(side), znear: 0, zfar: 1)
        let pointSize = SIMD2<Float>(Float(side) / 2, Float(side) / 2)
        let visualization = FieldVisualization(metal: metal), loop = try CirculationMeasurement(metal: metal)
        for adjustment in [ExperimentAdjustment.rotation(.same), .rotation(.opposite)] {
            let s = FluidSimulation(width: n, height: n, metal: metal), mode = SimulationMode.experiment(.interactingVortices)
            var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
            var done = 0
            for checkpoint in [0, 100, 300, 600] {
                c = metal.newCommandBuffer()
                for step in done..<checkpoint { s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
                finish(c); done = checkpoint
                for (name, circle, valid) in [("both", LoopPreset.bothCores.circle, true), ("invalid", LoopCircle(centre: SIMD2(20, 128), radius: 40), false)] {
                    c = metal.newCommandBuffer()
                    visualization.encodePresentation(command: c, simulation: s, destination: target, viewport: viewport, pointSize: pointSize,
                                                     mode: mode, field: .vorticity, options: DisplayOptions(arrows: true), contourExtent: Float(CommandLine.arguments[5])!) {
                        loop.encodeGlyph(command: c, destination: target, viewport: viewport, pointSize: pointSize, circle: circle, grid: Float(self.n), handles: true)
                    }
                    finish(c)
                    _ = valid
                    var bytes = rawPixels(target)
                    let url = URL(fileURLWithPath: "\(out)/\(adjustment.title)-\(checkpoint)-\(name).raw")
                    try Data(bytes: &bytes, count: bytes.count).write(to: url)
                }
            }
        }
        note("dumped")
    }
}
