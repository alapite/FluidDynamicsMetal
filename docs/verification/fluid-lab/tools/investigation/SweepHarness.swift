import Foundation
import MetalKit
import simd
@main @MainActor struct SweepHarness {
    static func main() throws { try runLabHarness(["sweep": { try ($0 as! SweepCheck).run() }], make: { SweepCheck(device: $0, library: $1) }) }
}
/// Scratch: Jacobi-count sweep, markers moved after projection; area and divergence diagnostics.
@MainActor final class SweepCheck: LabCheck {
    /// RMS of the solver's wide divergence and of the bilinear (per-cell) divergence, interior 32...224.
    func divergence(_ v: [SIMD2<Float>]) -> (wide: Double, cell: Double) {
        func u(_ c: Int, _ r: Int) -> SIMD2<Double> { let s = v[r * n + c]; return SIMD2(Double(s.x), Double(s.y)) }
        var w = 0.0, cl = 0.0, k = 0
        for r in 32...224 { for c in 32...224 {
            let wide = 0.5 * (u(c + 1, r).x - u(c - 1, r).x) + 0.5 * (u(c, r + 1).y - u(c, r - 1).y)
            let cell = 0.5 * (u(c + 1, r).x + u(c + 1, r + 1).x - u(c, r).x - u(c, r + 1).x) + 0.5 * (u(c, r + 1).y + u(c + 1, r + 1).y - u(c, r).y - u(c + 1, r).y)
            w += wide * wide; cl += cell * cell; k += 1
        } }
        return ((w / Double(k)).squareRoot(), (cl / Double(k)).squareRoot())
    }
    func run() throws {
        let mode = SimulationMode.experiment(.dyeStretching)
        let stirring = zip(ExperimentRecipes.stirringCenters, [Float(1), -1]).map {
            texture(ExperimentRecipes.vortexTemplate(centers: [$0.0], signs: [$0.1], sigma: ExperimentRecipes.stirringSigma))
        }
        for strength in [StirringStrength.gentle, .strong] {
            let adjustment = ExperimentAdjustment.strength(strength)
            for (iterations, after) in [(40, false), (40, true), (100, true), (200, true), (500, true), (1000, true)] {
                let s = FluidSimulation(width: n, height: n, metal: metal)
                var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
                var jacobiTime = 0.0, line = "\(strength) \(iterations) Jacobi, grid \(after ? "after" : "before"):"
                for step in 0..<120 {
                    c = metal.newCommandBuffer()
                    var data = s.uniform(tuning: .lesson)
                    s.pass("advectVelocity", command: c, data: data, sources: [s.velocity.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
                    s.pass("advect", command: c, data: data, sources: [s.velocity.ping, s.density.ping], destination: s.density.pong); s.density.swap()
                    if !after { s.materialGrid!.encodeAdvance(command: c, velocity: s.velocity.ping, step: step) }
                    data.impulseScalar.x = ExperimentRecipes.stirringAmplitude(step: step, adjustment: adjustment)
                    s.pass("scriptedForce", command: c, data: data, sources: [s.velocity.ping, stirring[step / ExperimentRecipes.phaseLength]], destination: s.velocity.pong); s.velocity.swap()
                    s.pass("vorticity", command: c, data: data, sources: [s.velocity.ping], destination: s.confinementCurl.pong); s.confinementCurl.swap()
                    s.pass("vorticityConfinement", command: c, data: data, sources: [s.velocity.ping, s.confinementCurl.ping], destination: s.velocity.pong); s.velocity.swap()
                    s.pass("divergence", command: c, data: data, sources: [s.velocity.ping], destination: s.divergence.pong); s.divergence.swap()
                    finish(c)
                    let pre: (wide: Double, cell: Double) = step == 119 ? divergence(read(s.velocity.ping)) : (0, 0)
                    c = metal.newCommandBuffer()
                    for _ in 0..<iterations { s.pass("jacobi", command: c, data: data, sources: [s.pressure.ping, s.divergence.ping], destination: s.pressure.pong); s.pressure.swap() }
                    finish(c); jacobiTime += c.gpuEndTime - c.gpuStartTime
                    c = metal.newCommandBuffer()
                    s.pass("gradient", command: c, data: data, sources: [s.pressure.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
                    if after { s.materialGrid!.encodeAdvance(command: c, velocity: s.velocity.ping, step: step) }
                    finish(c)
                    if step == 119 {
                        let post = divergence(read(s.velocity.ping))
                        line += String(format: " pre wide %.2e cell %.2e → post wide %.2e cell %.2e;", pre.wide, pre.cell, post.wide, post.cell)
                    }
                }
                let nodes = readBuffer(s.materialGrid!.nodes, as: MaterialNode.self, count: MaterialLattice.nodeCount)
                let a = MaterialGridMath.assess(nodes: nodes, cell: MaterialLattice.defaultCell)!
                var worst = 0.0, sum = 0.0, count = 0
                for r in 0..<8 { for col in 0..<8 { let b = MaterialGridMath.assess(nodes: nodes, cell: SIMD2(Int32(col), Int32(r)))!
                    if b.reliability == .reliable { count += 1; worst = max(worst, abs(b.ratio - 1)); sum += abs(b.ratio - 1) } } }
                line += String(format: " step 120 cell(4,4) A/A₀ %.3f ×%.2f; reliable cells %d, mean |A/A₀−1| %.3f, worst %.3f; Jacobi %.3f ms/step (%.4f ms/iteration)",
                               a.ratio, a.stretch, count, count > 0 ? sum / Double(count) : 0, worst, jacobiTime * 1000 / 120, jacobiTime * 1000 / 120 / Double(iterations))
                note(line)
            }
        }
    }
}
