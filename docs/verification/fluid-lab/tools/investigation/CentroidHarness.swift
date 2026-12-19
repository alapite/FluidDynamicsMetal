import Foundation
import MetalKit
import simd
@main @MainActor struct CentroidHarness {
    static func main() throws { try runLabHarness(["centroid": { try ($0 as! CentroidCheck).run() }], make: { CentroidCheck(device: $0, library: $1) }) }
}
/// Scratch: dye-centroid displacement and dye distribution per Two vortices adjustment.
@MainActor final class CentroidCheck: LabCheck {
    func centroid(_ d: [SIMD2<Float>]) -> SIMD2<Float> {
        var sum: Float = 0, c = SIMD2<Float>.zero
        for y in 0..<n { for x in 0..<n { let v = d[y * n + x].x; sum += v; c += SIMD2(Float(x) + 0.5, Float(y) + 0.5) * v } }
        return c / max(sum, 1e-5) / Float(n)
    }
    func run() throws {
        var results: [String: [SIMD2<Float>]] = [:]
        for adjustment in ExperimentID.interactingVortices.choices {
            let s = FluidSimulation(width: n, height: n, metal: metal), mode = SimulationMode.experiment(.interactingVortices)
            var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
            let start = centroid(read(s.density.ping)); var line = "\(adjustment.title): start \(start)"
            var seq: [SIMD2<Float>] = []
            for checkpoint in stride(from: 30, through: 600, by: 30) {
                c = metal.newCommandBuffer()
                for step in (checkpoint - 30)..<checkpoint { s.encodeStep(command: c, tuning: .lesson, mode: mode, adjustment: adjustment, step: step) }
                finish(c)
                let now = centroid(read(s.density.ping)); seq.append(now - start)
                if [60, 120, 240, 600].contains(checkpoint) { line += String(format: " | step %d centroid shift (%.4f, %.4f) |shift| %.4f", checkpoint, now.x - start.x, now.y - start.y, simd_length(now - start)) }
            }
            results[adjustment.title] = seq; note(line)
        }
        let keys = results.keys.sorted()
        for (i, step) in stride(from: 30, through: 600, by: 30).enumerated() {
            let a = results[keys[0]]![i], b = results[keys[1]]![i]
            note(String(format: "step %3d: %@ |shift| %.4f, %@ |shift| %.4f, |difference of magnitudes| %.4f, distance between shift vectors %.4f",
                        step, keys[0], simd_length(a), keys[1], simd_length(b), abs(simd_length(a) - simd_length(b)), simd_length(a - b)))
        }
    }
}
