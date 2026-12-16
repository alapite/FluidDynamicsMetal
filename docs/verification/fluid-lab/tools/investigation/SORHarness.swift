import Foundation
import MetalKit
import simd
@main @MainActor struct SORHarness {
    static func main() throws { try runLabHarness(["sor": { try ($0 as! SORCheck).run() }], make: { SORCheck(device: $0, library: $1) }) }
}
let sorSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; };
vertex V tri(uint id [[vertex_id]]) { float2 q = float2((id << 1) & 2, id & 2); V o; o.p = float4(q * 2 - 1, 0, 1); return o; }
struct P { float omega; uint parity; uint size; uint useHalf; };
fragment half2 rbsor(V in [[stage_in]], texture2d<float, access::read> x [[texture(0)]], texture2d<float, access::read> b [[texture(1)]], constant P &p [[buffer(0)]]) {
    int2 c = int2(in.p.xy); int m = int(p.size) - 1;
    float centre = x.read(uint2(c)).x;
    if (uint((c.x + c.y) & 1) != p.parity) return half2(centre, 0);
    float l = x.read(uint2(clamp(c - int2(1, 0), 0, m))).x, r = x.read(uint2(clamp(c + int2(1, 0), 0, m))).x;
    float t = x.read(uint2(clamp(c - int2(0, 1), 0, m))).x, d = x.read(uint2(clamp(c + int2(0, 1), 0, m))).x;
    float gs = (l + r + t + d - b.read(uint2(c)).x) / 4;
    return half2(centre + p.omega * (gs - centre), 0);
}
"""
/// Scratch: red-black SOR pressure sweeps (same Laplacian and edge clamp as production Jacobi) vs Jacobi.
@MainActor final class SORCheck: LabCheck {
    var pipeline: MTLRenderPipelineState!
    func sor(_ c: MTLCommandBuffer, _ s: FluidSimulation, omega: Float, sweeps: Int) {
        for i in 0..<(2 * sweeps) {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = s.pressure.pong; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
            let e = c.makeRenderCommandEncoder(descriptor: pass)!
            e.setRenderPipelineState(pipeline)
            var p = (omega, UInt32(i % 2), UInt32(n), UInt32(0))
            e.setFragmentTexture(s.pressure.ping, index: 0); e.setFragmentTexture(s.divergence.ping, index: 1)
            e.setFragmentBytes(&p, length: 16, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
            s.pressure.swap()
        }
    }
    func run() throws {
        let lib = try device.makeLibrary(source: sorSource, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "tri"); d.fragmentFunction = lib.makeFunction(name: "rbsor"); d.colorAttachments[0].pixelFormat = .rg16Float
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let mode = SimulationMode.experiment(.dyeStretching)
        let stirring = zip(ExperimentRecipes.stirringCenters, [Float(1), -1]).map {
            texture(ExperimentRecipes.vortexTemplate(centers: [$0.0], signs: [$0.1], sigma: ExperimentRecipes.stirringSigma))
        }
        enum Solver { case jacobi(Int), sor(Float, Int) }
        let variants: [(String, Solver)] = [("Jacobi 40", .jacobi(40)), ("RB-SOR ω1.5 ×20", .sor(1.5, 20)), ("RB-SOR ω1.8 ×20", .sor(1.8, 20)),
                                            ("RB-SOR ω1.9 ×20", .sor(1.9, 20)), ("RB-SOR ω1.95 ×20", .sor(1.95, 20)), ("RB-SOR ω1.9 ×40", .sor(1.9, 40)), ("Jacobi 1000", .jacobi(1000))]
        for strength in [StirringStrength.gentle, .strong] {
            let adjustment = ExperimentAdjustment.strength(strength)
            for (name, solver) in variants {
                let s = FluidSimulation(width: n, height: n, metal: metal)
                var c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: mode, adjustment: adjustment); finish(c)
                var t = 0.0
                for step in 0..<600 {
                    c = metal.newCommandBuffer()
                    var data = s.uniform(tuning: .lesson)
                    s.pass("advectVelocity", command: c, data: data, sources: [s.velocity.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
                    s.pass("advect", command: c, data: data, sources: [s.velocity.ping, s.density.ping], destination: s.density.pong); s.density.swap()
                    if step < 240 {
                        data.impulseScalar.x = ExperimentRecipes.stirringAmplitude(step: step, adjustment: adjustment)
                        s.pass("scriptedForce", command: c, data: data, sources: [s.velocity.ping, stirring[step / ExperimentRecipes.phaseLength]], destination: s.velocity.pong); s.velocity.swap()
                    }
                    s.pass("vorticity", command: c, data: data, sources: [s.velocity.ping], destination: s.confinementCurl.pong); s.confinementCurl.swap()
                    s.pass("vorticityConfinement", command: c, data: data, sources: [s.velocity.ping, s.confinementCurl.ping], destination: s.velocity.pong); s.velocity.swap()
                    s.pass("divergence", command: c, data: data, sources: [s.velocity.ping], destination: s.divergence.pong); s.divergence.swap()
                    finish(c); c = metal.newCommandBuffer()
                    switch solver {
                    case .jacobi(let k): for _ in 0..<k { s.pass("jacobi", command: c, data: data, sources: [s.pressure.ping, s.divergence.ping], destination: s.pressure.pong); s.pressure.swap() }
                    case .sor(let w, let k): sor(c, s, omega: w, sweeps: k)
                    }
                    finish(c); t += c.gpuEndTime - c.gpuStartTime
                    c = metal.newCommandBuffer()
                    s.pass("gradient", command: c, data: data, sources: [s.pressure.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
                    s.materialGrid!.encodeAdvance(command: c, velocity: s.velocity.ping, step: step)
                    finish(c)
                    if [120, 240, 600].contains(step + 1) {
                        let nodes = readBuffer(s.materialGrid!.nodes, as: MaterialNode.self, count: MaterialLattice.nodeCount)
                        let a = MaterialGridMath.assess(nodes: nodes, cell: MaterialLattice.defaultCell)!
                        let v = read(s.velocity.ping); let finite = v.allSatisfy { $0.x.isFinite && $0.y.isFinite }
                        let maxSpeed = v.map { Double(simd_length($0)) }.max()!
                        var reliable = 0, worst = 0.0
                        for r in 0..<8 { for col in 0..<8 { let b = MaterialGridMath.assess(nodes: nodes, cell: SIMD2(Int32(col), Int32(r)))!
                            if b.reliability == .reliable { reliable += 1; worst = max(worst, abs(b.ratio - 1)) } } }
                        note(String(format: "%@ %@ step %d: cell(4,4) A/A₀ %.3f ×%.2f %@; reliable %d worst %.3f; max speed %.3f finite %@; pressure %.3f ms/step",
                                    "\(strength)", name, step + 1, a.ratio, a.stretch, "\(a.reliability)", reliable, worst, maxSpeed, "\(finite)", t * 1000 / Double(step + 1)))
                    }
                }
            }
        }
    }
}
