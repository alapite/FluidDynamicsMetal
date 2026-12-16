import Foundation
import MetalKit
import simd
import ImageIO
import UniformTypeIdentifiers

@main @MainActor struct CaptureHarness {
    static func main() throws { try runLabHarness(["capture": { try ($0 as! CaptureCheck).run() }], make: { CaptureCheck(device: $0, library: $1) }) }
}
/// Scratch evidence generator: gentle vs strong grid images at equal steps and the 16/32-point refinement table.
@MainActor final class CaptureCheck: LabCheck {
    func png(_ target: MTLTexture, _ path: String) {
        let w = target.width, h = target.height
        var bytes = rawPixels(target)
        for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }   // BGRA → RGBA
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil); CGImageDestinationFinalize(dest)
    }
    func run() throws {
        let out = CommandLine.arguments[3]
        let visualization = FieldVisualization(metal: metal)
        print("| Strength | Step | 32-point A/A₀ | 16-point A/A₀ | disagreement | outline × | reliability |")
        print("|---|---|---|---|---|---|---|")
        for strength in [StirringStrength.gentle, .strong] {
            let s = FluidSimulation(width: n, height: n, metal: metal), mode = SimulationMode.experiment(.dyeStretching)
            let adjustment = ExperimentAdjustment.strength(strength)
            var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
            var done = 0
            for checkpoint in [60, 90, 100, 110, 120, 180, 240] {
                c = metal.newCommandBuffer()
                for step in done..<checkpoint { s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
                finish(c); done = checkpoint
                let nodes = readBuffer(s.materialGrid!.nodes, as: MaterialNode.self, count: MaterialLattice.nodeCount)
                let a = MaterialGridMath.assess(nodes: nodes, cell: MaterialLattice.defaultCell)!
                print(String(format: "| %@ | %d | %.4f | %.4f | %.2f%% | %.2f | %@ |", "\(strength)", checkpoint, a.ratio, a.coarseArea / a.initialArea,
                             100 * a.refinementDisagreement, a.stretch, "\(a.reliability)"))
                if checkpoint == 100 || checkpoint == 120 {
                    let target = renderTarget(side: 1024)
                    let viewport = MTLViewport(originX: 0, originY: 0, width: 1024, height: 1024, znear: 0, zfar: 1)
                    c = metal.newCommandBuffer()
                    visualization.encodePresentation(command: c, simulation: s, destination: target, viewport: viewport, pointSize: SIMD2(512, 512),
                                                     mode: mode, field: .density, options: DisplayOptions()) {
                        s.materialGrid!.encodeDisplay(command: c, destination: target, viewport: viewport, pointSize: SIMD2(512, 512),
                                                      selected: MaterialLattice.defaultCell, grid: Float(self.n))
                    }
                    finish(c)
                    png(target, "\(out)/grid-\(strength)-step\(checkpoint).png")
                }
            }
        }
    }
}
