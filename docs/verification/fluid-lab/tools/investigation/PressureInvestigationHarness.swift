import Foundation
import ImageIO
import MetalKit
import UniformTypeIdentifiers
import simd

/// Investigation (not a regression test): why 40 red-black passes remove only part of the divergence, and why
/// 10 passes run away in the Stretching lesson. The production step is rebuilt pass by pass from
/// `FluidSimulation.pass`, so the pressure stage can be swapped (pass count, ω, zero start) without touching
/// production code. `sanity` proves the rebuilt step is bitwise the production step.
/// Usage: pressure-investigation <metallib> <mode> [output directory]
@main @MainActor struct PressureInvestigationHarness {
    static func main() throws {
        try runLabHarness(["sanity": { try ($0 as! PressureCheck).sanity() },
                           "projection": { try ($0 as! PressureCheck).projection() },
                           "drift": { try ($0 as! PressureCheck).drift() },
                           "stability": { try ($0 as! PressureCheck).stability() },
                           "loop": { try ($0 as! PressureCheck).loop() },
                           "loop256": { try ($0 as! PressureCheck).loop(size: 256, omegas: [1.9], starts: [true], passCounts: [16, 20, 22, 24, 28, 32, 40], iterations: 3000) },
                           "endurance": { try ($0 as! PressureCheck).endurance() }],
                          make: { PressureCheck(device: $0, library: $1) })
    }
}

private let kernelSource = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; };
vertex V tri(uint id [[vertex_id]]) { float2 q = float2((id << 1) & 2, id & 2); V o; o.p = float4(q * 2 - 1, 0, 1); return o; }
struct P { float omega; uint parity; uint size; uint pad; };
fragment half2 rbsor(V in [[stage_in]], texture2d<float, access::read> x [[texture(0)]], texture2d<float, access::read> b [[texture(1)]], constant P &p [[buffer(0)]]) {
    int2 c = int2(in.p.xy); int m = int(p.size) - 1;
    float centre = x.read(uint2(c)).x;
    if (uint((c.x + c.y) & 1) != p.parity) return half2(centre, 0);
    float l = x.read(uint2(clamp(c - int2(1, 0), 0, m))).x, r = x.read(uint2(clamp(c + int2(1, 0), 0, m))).x;
    float t = x.read(uint2(clamp(c - int2(0, 1), 0, m))).x, d = x.read(uint2(clamp(c + int2(0, 1), 0, m))).x;
    float gs = (l + r + t + d - b.read(uint2(c)).x) / 4;
    return half2(centre + p.omega * (gs - centre), 0);
}
// The same update with the pressure iterate kept in 32-bit float (r32Float target).
fragment float4 rbsorF(V in [[stage_in]], texture2d<float, access::read> x [[texture(0)]], texture2d<float, access::read> b [[texture(1)]], constant P &p [[buffer(0)]]) {
    int2 c = int2(in.p.xy); int m = int(p.size) - 1;
    float centre = x.read(uint2(c)).x;
    if (uint((c.x + c.y) & 1) != p.parity) return float4(centre, 0, 0, 0);
    float l = x.read(uint2(clamp(c - int2(1, 0), 0, m))).x, r = x.read(uint2(clamp(c + int2(1, 0), 0, m))).x;
    float t = x.read(uint2(clamp(c - int2(0, 1), 0, m))).x, d = x.read(uint2(clamp(c + int2(0, 1), 0, m))).x;
    float gs = (l + r + t + d - b.read(uint2(c)).x) / 4;
    return float4(centre + p.omega * (gs - centre), 0, 0, 0);
}
// The production gradient correction reading any float-readable pressure texture.
fragment half2 gradientF(V in [[stage_in]], texture2d<float, access::read> pr [[texture(0)]], texture2d<float, access::read> w [[texture(1)]], constant P &p [[buffer(0)]]) {
    int2 c = int2(in.p.xy); int m = int(p.size) - 1;
    float pl = pr.read(uint2(clamp(c - int2(1, 0), 0, m))).x, pR = pr.read(uint2(clamp(c + int2(1, 0), 0, m))).x;
    float pb = pr.read(uint2(clamp(c - int2(0, 1), 0, m))).x, pt = pr.read(uint2(clamp(c + int2(0, 1), 0, m))).x;
    float2 result = w.read(uint2(c)).xy - 0.5 * float2(pR - pl, pt - pb);
    if (c.x == 0 || c.y == 0 || c.x == m || c.y == m) result = float2(0);
    return half2(result.x, result.y);
}
"""

/// The pressure stage of one variant.
struct PressureVariant {
    var name: String
    var passes: Int
    var omega: Float = 1.9
    var zeroStart = false
    /// Use the production `pressureRed`/`pressureBlack` pipelines (ω 1.9 only).
    var production = true
    /// Keep the pressure iterate (and its warm start) in an r32Float texture instead of rg16Float.
    var floatPressure = false
}

/// Double-precision fields on the 256² grid, index y * n + x (texture rows, y down), clamp-to-edge.
struct Grid {
    let n: Int
    @inline(__always) func at(_ x: Int, _ y: Int) -> Int { min(max(y, 0), n - 1) * n + min(max(x, 0), n - 1) }
    @inline(__always) func interior(_ x: Int, _ y: Int) -> Bool { x >= 2 && y >= 2 && x < n - 2 && y < n - 2 }
    @inline(__always) func ring(_ x: Int, _ y: Int) -> Bool { x == 0 || y == 0 || x == n - 1 || y == n - 1 }
    /// ½(f(x+1) − f(x−1)): the production divergence, gradient and curl difference.
    func dx(_ f: [Double]) -> [Double] { var o = f; for y in 0..<n { for x in 0..<n { o[y * n + x] = 0.5 * (f[at(x + 1, y)] - f[at(x - 1, y)]) } }; return o }
    func dy(_ f: [Double]) -> [Double] { var o = f; for y in 0..<n { for x in 0..<n { o[y * n + x] = 0.5 * (f[at(x, y + 1)] - f[at(x, y - 1)]) } }; return o }
    /// Adjoints of dx and dy (scatter), for CGLS.
    func dxT(_ f: [Double]) -> [Double] {
        var o = [Double](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n { let v = 0.5 * f[y * n + x]; o[at(x + 1, y)] += v; o[at(x - 1, y)] -= v } }; return o
    }
    func dyT(_ f: [Double]) -> [Double] {
        var o = [Double](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n { let v = 0.5 * f[y * n + x]; o[at(x, y + 1)] += v; o[at(x, y - 1)] -= v } }; return o
    }
    func zeroRing(_ f: [Double]) -> [Double] { var o = f; for y in 0..<n { for x in 0..<n where ring(x, y) { o[y * n + x] = 0 } }; return o }
    func divergence(_ u: [Double], _ v: [Double]) -> [Double] { zip(dx(u), dy(v)).map { $0 + $1 } }
    /// Compact clamped Laplacian, the operator the production solver relaxes.
    func compact(_ p: [Double]) -> [Double] {
        var o = p
        for y in 0..<n { for x in 0..<n { o[y * n + x] = p[at(x - 1, y)] + p[at(x + 1, y)] + p[at(x, y - 1)] + p[at(x, y + 1)] - 4 * p[y * n + x] } }
        return o
    }
    /// The operator the correction actually applies to pressure: p ↦ ∇·(Z ∇p) with the production stencils.
    func consistent(_ p: [Double]) -> [Double] { zip(dx(zeroRing(dx(p))), dy(zeroRing(dy(p)))).map { $0 + $1 } }
    func consistentT(_ r: [Double]) -> [Double] { zip(dxT(zeroRing(dxT(r))), dyT(zeroRing(dyT(r)))).map { $0 + $1 } }
    /// u − ∇p with the outer ring zeroed, as the production `gradient` pass.
    func correct(_ u: [Double], _ v: [Double], _ p: [Double]) -> ([Double], [Double]) {
        let gx = dx(p), gy = dy(p)
        return (zeroRing(zip(u, gx).map { $0 - $1 }), zeroRing(zip(v, gy).map { $0 - $1 }))
    }
    func rms(_ f: [Double], interiorOnly: Bool = true) -> Double {
        var s = 0.0, c = 0
        for y in 0..<n { for x in 0..<n where !interiorOnly || interior(x, y) { s += f[y * n + x] * f[y * n + x]; c += 1 } }
        return (s / Double(c)).squareRoot()
    }
    /// Red-black SOR in Double, the production update (colour (x + y) & 1, red first).
    func sor(_ p: inout [Double], _ b: [Double], omega: Double, sweeps: Int, halfStorage: Bool = false) {
        p.withUnsafeMutableBufferPointer { q in
            b.withUnsafeBufferPointer { r in
                for _ in 0..<sweeps {
                    for colour in 0..<2 {
                        for y in 0..<n { for x in 0..<n where (x + y) & 1 == colour {
                            let c = y * n + x
                            let gs = (q[at(x - 1, y)] + q[at(x + 1, y)] + q[at(x, y - 1)] + q[at(x, y + 1)] - r[c]) / 4
                            q[c] += omega * (gs - q[c])
                            if halfStorage { q[c] = Double(Float(Float16(Float(q[c])))) }
                        } }
                    }
                }
            }
        }
    }
    static func dot(_ a: [Double], _ b: [Double]) -> Double { var s = 0.0; for i in a.indices { s += a[i] * b[i] }; return s }
    /// Conjugate gradients on −L p = −(b − mean b), from `start`; returns the solution and final relative residual.
    func solveCompact(_ b: [Double], start: [Double], tolerance: Double = 1e-11, maxIterations: Int = 6000) -> ([Double], Double) {
        let mean = b.reduce(0, +) / Double(b.count)
        let rhs = b.map { -($0 - mean) }
        var x = start, r = zip(rhs, compact(x)).map { $0 + $1 }, d = r
        var rr = Grid.dot(r, r); let bb = max(1e-300, Grid.dot(rhs, rhs))
        for _ in 0..<maxIterations where rr / bb > tolerance * tolerance {
            let q = compact(d).map { -$0 }
            let alpha = rr / Grid.dot(d, q)
            for i in x.indices { x[i] += alpha * d[i]; r[i] -= alpha * q[i] }
            let next = Grid.dot(r, r); let beta = next / rr; rr = next
            for i in d.indices { d[i] = r[i] + beta * d[i] }
        }
        return (x, (rr / bb).squareRoot())
    }
    /// CGLS: least squares min ‖A p − b‖ for the consistent operator A; returns p and ‖A p − b‖ / ‖b‖.
    func solveConsistent(_ b: [Double], start: [Double], iterations: Int) -> ([Double], Double) {
        var x = start
        var r = zip(b, consistent(x)).map { $0 - $1 }
        var s = consistentT(r), d = s
        var gamma = Grid.dot(s, s)
        for _ in 0..<iterations where gamma > 1e-30 {
            let q = consistent(d)
            let alpha = gamma / max(1e-300, Grid.dot(q, q))
            for i in x.indices { x[i] += alpha * d[i]; r[i] -= alpha * q[i] }
            s = consistentT(r)
            let next = Grid.dot(s, s); let beta = next / gamma; gamma = next
            for i in d.indices { d[i] = s[i] + beta * d[i] }
        }
        return (x, (Grid.dot(r, r) / max(1e-300, Grid.dot(b, b))).squareRoot())
    }
    /// The fraction of ½Σ|u|² outside a [1 2 1]/4 ⊗ [1 2 1]/4 binomial smoothing: grid-scale content.
    func highFrequencyFraction(_ u: [Double], _ v: [Double]) -> Double {
        func smooth(_ f: [Double]) -> [Double] {
            var o = f
            for y in 0..<n { for x in 0..<n {
                var s = 0.0
                for (j, wy) in [(-1, 1.0), (0, 2.0), (1, 1.0)] { for (i, wx) in [(-1, 1.0), (0, 2.0), (1, 1.0)] { s += wx * wy * f[at(x + i, y + j)] } }
                o[y * n + x] = s / 16
            } }
            return o
        }
        let su = smooth(u), sv = smooth(v)
        var hi = 0.0, all = 0.0
        for i in u.indices { hi += pow(u[i] - su[i], 2) + pow(v[i] - sv[i], 2); all += u[i] * u[i] + v[i] * v[i] }
        return all > 0 ? hi / all : 0
    }
    static func half(_ f: [Double]) -> [Double] { f.map { Double(Float(Float16(Float($0)))) } }
}

struct FlowMetrics {
    var energy = 0.0, enstrophy = 0.0, divergence = 0.0, highFrequency = 0.0, edgeEnstrophy = 0.0, maxSpeed = 0.0
    var pressureMean = 0.0, pressureMax = 0.0, finite = true
}

@MainActor final class PressureCheck: LabCheck {
    private var sorPipeline: MTLRenderPipelineState?
    private var sorFloatPipeline: MTLRenderPipelineState?
    private var gradientPipeline: MTLRenderPipelineState?
    /// r32Float pressure ping/pong per simulation, for `floatPressure` variants.
    private var floatPressure: [ObjectIdentifier: [MTLTexture]] = [:]
    private var stirring: [MTLTexture] = []
    lazy var grid = Grid(n: n)
    var output: URL { URL(fileURLWithPath: CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : FileManager.default.currentDirectoryPath) }

    private func prepare() throws {
        guard sorPipeline == nil else { return }
        let library = try device.makeLibrary(source: kernelSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        // The production pressure slab is r32Float (since the 32-bit switch), so the runtime ω kernel writes floats too.
        descriptor.vertexFunction = library.makeFunction(name: "tri"); descriptor.fragmentFunction = library.makeFunction(name: "rbsorF")
        descriptor.colorAttachments[0].pixelFormat = FluidSimulation.pressureFormat
        sorPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.colorAttachments[0].pixelFormat = .rg16Float
        descriptor.fragmentFunction = library.makeFunction(name: "gradientF")
        gradientPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.fragmentFunction = library.makeFunction(name: "rbsorF"); descriptor.colorAttachments[0].pixelFormat = .r32Float
        sorFloatPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        stirring = zip(ExperimentRecipes.stirringCenters, [Float(1), -1]).map {
            texture(ExperimentRecipes.vortexTemplate(centers: [$0.0], signs: [$0.1], sigma: ExperimentRecipes.stirringSigma))
        }
    }
    func lesson(_ id: ExperimentID, _ adjustment: ExperimentAdjustment) -> FluidSimulation {
        let s = FluidSimulation(width: n, height: n, metal: metal)
        floatPressure[ObjectIdentifier(s)] = nil   // an address may be reused after an earlier run
        let c = metal.newCommandBuffer(); s.encodeReset(command: c, mode: .experiment(id), adjustment: adjustment); finish(c)
        return s
    }
    private func clear(_ texture: MTLTexture, _ c: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture; pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0); pass.colorAttachments[0].storeAction = .store
        c.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
    }
    /// The production step up to and including the divergence (u* and b ready; pressure holds the warm start).
    func encodeToDivergence(_ s: FluidSimulation, _ c: MTLCommandBuffer, _ id: ExperimentID, _ adjustment: ExperimentAdjustment, step: Int) {
        var data = s.uniform(tuning: .lesson)
        s.pass("advectVelocity", command: c, data: data, sources: [s.velocity.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
        s.pass("advect", command: c, data: data, sources: [s.velocity.ping, s.density.ping], destination: s.density.pong); s.density.swap()
        if id == .dyeStretching, step < 240 {
            data.impulseScalar.x = ExperimentRecipes.stirringAmplitude(step: step, adjustment: adjustment)
            s.pass("scriptedForce", command: c, data: data, sources: [s.velocity.ping, stirring[step / ExperimentRecipes.phaseLength]], destination: s.velocity.pong); s.velocity.swap()
        }
        s.pass("vorticity", command: c, data: data, sources: [s.velocity.ping], destination: s.confinementCurl.pong); s.confinementCurl.swap()
        s.pass("vorticityConfinement", command: c, data: data, sources: [s.velocity.ping, s.confinementCurl.ping], destination: s.velocity.pong); s.velocity.swap()
        s.pass("divergence", command: c, data: data, sources: [s.velocity.ping], destination: s.divergence.pong); s.divergence.swap()
    }
    func floatTextures(_ s: FluidSimulation, start: [Double]? = nil) -> [MTLTexture] {
        if let existing = floatPressure[ObjectIdentifier(s)], start == nil { return existing }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: n, height: n, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .shared
        let textures = (0..<2).map { _ in device.makeTexture(descriptor: descriptor)! }
        let values = (start ?? [Double](repeating: 0, count: n * n)).map(Float.init)
        for t in textures { values.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) } }
        floatPressure[ObjectIdentifier(s)] = textures
        return textures
    }
    func readFloat(_ t: MTLTexture) -> [Double] {
        var values = [Float](repeating: 0, count: n * n)
        values.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: n * 4, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0) }
        return values.map(Double.init)
    }
    private func draw(_ pipeline: MTLRenderPipelineState, _ c: MTLCommandBuffer, into target: MTLTexture, _ a: MTLTexture, _ b: MTLTexture, omega: Float, parity: Int) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
        let e = c.makeRenderCommandEncoder(descriptor: pass)!
        e.setRenderPipelineState(pipeline)
        var p = (omega, UInt32(parity), UInt32(n), UInt32(0))
        e.setFragmentTexture(a, index: 0); e.setFragmentTexture(b, index: 1)
        e.setFragmentBytes(&p, length: 16, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
    }
    /// The runtime gradient correction from any pressure texture into the velocity slab.
    func encodeRuntimeGradient(_ s: FluidSimulation, _ c: MTLCommandBuffer, pressure: MTLTexture) {
        draw(gradientPipeline!, c, into: s.velocity.pong, pressure, s.velocity.ping, omega: 0, parity: 0); s.velocity.swap()
    }
    func encodePressureAndGradient(_ s: FluidSimulation, _ c: MTLCommandBuffer, _ variant: PressureVariant) {
        let data = s.uniform(tuning: .lesson)
        if variant.floatPressure {
            var t = floatTextures(s)
            if variant.zeroStart { clear(t[0], c) }
            for index in 0..<variant.passes { draw(sorFloatPipeline!, c, into: t[1], t[0], s.divergence.ping, omega: variant.omega, parity: index % 2); t.swapAt(0, 1) }
            floatPressure[ObjectIdentifier(s)] = t
            encodeRuntimeGradient(s, c, pressure: t[0])
            return
        }
        if variant.zeroStart { clear(s.pressure.ping, c) }
        for index in 0..<variant.passes {
            if variant.production {
                s.pass(index.isMultiple(of: 2) ? "pressureRed" : "pressureBlack", command: c, data: data,
                       sources: [s.pressure.ping, s.divergence.ping], destination: s.pressure.pong)
            } else {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = s.pressure.pong; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
                let e = c.makeRenderCommandEncoder(descriptor: pass)!
                e.setRenderPipelineState(sorPipeline!)
                var p = (variant.omega, UInt32(index % 2), UInt32(n), UInt32(0))
                e.setFragmentTexture(s.pressure.ping, index: 0); e.setFragmentTexture(s.divergence.ping, index: 1)
                e.setFragmentBytes(&p, length: 16, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
            }
            s.pressure.swap()
        }
        s.pass("gradient", command: c, data: data, sources: [s.pressure.ping, s.velocity.ping], destination: s.velocity.pong); s.velocity.swap()
    }
    func encodeStep(_ s: FluidSimulation, _ c: MTLCommandBuffer, _ id: ExperimentID, _ adjustment: ExperimentAdjustment, step: Int, _ variant: PressureVariant) {
        encodeToDivergence(s, c, id, adjustment, step: step)
        encodePressureAndGradient(s, c, variant)
    }
    func components(_ t: MTLTexture) -> ([Double], [Double]) {
        let values = read(t); return (values.map { Double($0.x) }, values.map { Double($0.y) })
    }
    func metrics(_ s: FluidSimulation) -> FlowMetrics {
        let (u, v) = components(s.velocity.ping)
        var m = FlowMetrics()
        m.finite = (u + v).allSatisfy(\.isFinite)
        guard m.finite else { return m }
        let w = zip(grid.dx(v), grid.dy(u)).map { $0 - $1 }  // curl, as FlowDiagnostics
        for i in u.indices { m.energy += 0.5 * (u[i] * u[i] + v[i] * v[i]); m.enstrophy += 0.5 * w[i] * w[i]; m.maxSpeed = max(m.maxSpeed, (u[i] * u[i] + v[i] * v[i]).squareRoot()) }
        for y in 0..<n { for x in 0..<n where x < 4 || y < 4 || x >= n - 4 || y >= n - 4 { m.edgeEnstrophy += 0.5 * w[y * n + x] * w[y * n + x] } }
        m.edgeEnstrophy /= max(1e-300, m.enstrophy)
        m.divergence = grid.rms(grid.divergence(u, v))
        m.highFrequency = grid.highFrequencyFraction(u, v)
        let p = floatPressure[ObjectIdentifier(s)].map { readFloat($0[0]) } ?? components(s.pressure.ping).0
        m.pressureMean = p.reduce(0, +) / Double(p.count); m.pressureMax = p.map(abs).max() ?? 0
        return m
    }

    // MARK: sanity — the rebuilt step is the production step

    func sanity() throws {
        try prepare()
        for (id, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.same)), (.dyeStretching, .strength(.strong))] {
            let a = lesson(id, adjustment), b = lesson(id, adjustment), c = lesson(id, adjustment)
            for step in 0..<120 {
                let command = metal.newCommandBuffer()
                a.encodeStep(command: command, tuning: .lesson, mode: .experiment(id), adjustment: adjustment, step: step)
                encodeStep(b, command, id, adjustment, step: step, PressureVariant(name: "rebuilt", passes: 40))
                encodeStep(c, command, id, adjustment, step: step, PressureVariant(name: "runtime ω1.9", passes: 40, production: false))
                finish(command)
            }
            for (name, s) in [("rebuilt", b), ("runtime-kernel ω 1.9", c)] {
                for (field, x, y) in [("velocity", a.velocity.ping!, s.velocity.ping!), ("dye", a.density.ping!, s.density.ping!), ("pressure", a.pressure.ping!, s.pressure.ping!)] {
                    let same = read(x).withUnsafeBytes { Array($0) } == read(y).withUnsafeBytes { Array($0) }
                    require(same, "\(id.title): \(name) \(field) differs from production at step 120")
                }
            }
            // The runtime gradient (used by float-pressure variants) equals the production gradient on the same input.
            let c1 = metal.newCommandBuffer(); encodeToDivergence(a, c1, id, adjustment, step: 120); encodeToDivergence(b, c1, id, adjustment, step: 120); finish(c1)
            let c2 = metal.newCommandBuffer()
            a.pass("gradient", command: c2, data: a.uniform(tuning: .lesson), sources: [a.pressure.ping, a.velocity.ping], destination: a.velocity.pong); a.velocity.swap()
            encodeRuntimeGradient(b, c2, pressure: b.pressure.ping); finish(c2)
            require(read(a.velocity.ping).withUnsafeBytes { Array($0) } == read(b.velocity.ping).withUnsafeBytes { Array($0) }, "\(id.title): runtime gradient differs")
            note("\(id.title): the rebuilt step and the runtime ω = 1.9 kernel are bitwise the production step for 120 steps (velocity, dye, pressure); the runtime gradient equals the production gradient")
        }
    }

    // MARK: projection — what limits the divergence removed in one step

    func projection() throws {
        try prepare()
        print("| Capture | ‖∇·u*‖ | mean b | GPU 40 (half) | Double 40 | ×80 | ×160 | ×640 | ×2560 | converged compact | consistent | consistent → half | half floor of u* | CPU 40, p and u in half | converged compact, p and u in half | Double 40, u in half | GPU 40, p in float |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        for (id, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.same)), (.dyeStretching, .strength(.strong))] {
            let s = lesson(id, adjustment)
            var done = 0
            for target in [0, 99, 299] {
                if target > done {
                    for chunk in stride(from: done, to: target, by: 20) {
                        let c = metal.newCommandBuffer()
                        for step in chunk..<min(target, chunk + 20) { s.encodeStep(command: c, tuning: .lesson, mode: .experiment(id), adjustment: adjustment, step: step) }
                        finish(c)
                    }
                    done = target
                }
                var c = metal.newCommandBuffer(); encodeToDivergence(s, c, id, adjustment, step: target); finish(c)
                let (u, v) = components(s.velocity.ping)
                let b = components(s.divergence.ping).0
                let warm = components(s.pressure.ping).0
                c = metal.newCommandBuffer(); encodePressureAndGradient(s, c, PressureVariant(name: "production", passes: 40)); finish(c)
                done = target + 1
                let (gu, gv) = components(s.velocity.ping)
                let gpu = grid.rms(grid.divergence(gu, gv))
                let before = grid.rms(grid.divergence(u, v))
                let meanB = b.reduce(0, +) / Double(b.count)
                func after(_ p: [Double], half: Bool = false) -> Double {
                    var (cu, cv) = grid.correct(u, v, p)
                    if half { cu = Grid.half(cu); cv = Grid.half(cv) }
                    return grid.rms(grid.divergence(cu, cv))
                }
                var p = warm, sweeps = 0
                var sorColumns: [Double] = []
                var p40 = warm
                for checkpoint in [20, 40, 80, 320, 1280] {
                    grid.sor(&p, b, omega: 1.9, sweeps: checkpoint - sweeps); sweeps = checkpoint
                    sorColumns.append(after(p))
                    if checkpoint == 20 { p40 = p }
                }
                // GPU 40 passes from the same warm start with the iterate in r32Float, on a scratch copy of u*.
                let scratch = FluidSimulation(width: n, height: n, metal: metal)
                floatPressure[ObjectIdentifier(scratch)] = nil
                let uStar = texture(zip(u, v).map { SIMD2(Float($0), Float($1)) })
                let bTexture = texture(b.map { SIMD2(Float($0), 0) })
                var t = floatTextures(scratch, start: warm)
                c = metal.newCommandBuffer()
                let blit = c.makeBlitCommandEncoder()!
                blit.copy(from: uStar, to: scratch.velocity.ping); blit.copy(from: bTexture, to: scratch.divergence.ping); blit.endEncoding()
                for index in 0..<40 { draw(sorFloatPipeline!, c, into: t[1], t[0], scratch.divergence.ping, omega: 1.9, parity: index % 2); t.swapAt(0, 1) }
                encodeRuntimeGradient(scratch, c, pressure: t[0]); finish(c)
                let (fu, fv) = components(scratch.velocity.ping)
                let gpuFloat = grid.rms(grid.divergence(fu, fv))
                var halfP = warm
                grid.sor(&halfP, b, omega: 1.9, sweeps: 20, halfStorage: true)
                let (compactP, compactResidual) = grid.solveCompact(b, start: warm)
                let (consistentP, consistentResidual) = grid.solveConsistent(b, start: compactP, iterations: 3000)
                let fmt = { (x: Double) in String(format: "%.2e", x) }
                print("| \(id.title) \(target)→\(target + 1) | \(fmt(before)) | \(fmt(meanB)) | \(fmt(gpu)) | " + sorColumns.map(fmt).joined(separator: " | ")
                      + " | \(fmt(after(compactP))) (res \(fmt(compactResidual))) | \(fmt(after(consistentP))) (res \(fmt(consistentResidual))) | \(fmt(after(consistentP, half: true))) | \(fmt(halfNoise(u, v))) | \(fmt(after(halfP, half: true))) | \(fmt(after(Grid.half(compactP), half: true))) | \(fmt(after(p40, half: true))) | \(fmt(gpuFloat)) |")
            }
        }
        note("projection: columns after 'mean b' are interior RMS of ∇·u after the correction; SOR columns are ω 1.9 red-black passes 40 (= production) … 2560 in Double from the same warm start; 'converged compact' solves the solver's own equation L p = b − mean b by CG; 'consistent' is the least-squares pressure for the operator the correction applies, ∇·(Z∇p); 'consistent → half' stores that projected velocity in half precision; 'half floor' is the divergence of half-precision rounding noise alone for a field of u*'s magnitude")
    }
    /// RMS divergence of pure half-precision rounding noise for a field of this magnitude: the expected floor.
    func halfNoise(_ u: [Double], _ v: [Double]) -> Double {
        // Independent rounding error per stored component, uniform within half an ulp of each value.
        var generator = SystemRandomNumberGenerator()
        func noise(_ f: [Double]) -> [Double] {
            f.map { value in
                let h = Float16(Float(value)), ulp = Double(h.ulp)
                return Double.random(in: -0.5...0.5, using: &generator) * ulp
            }
        }
        return grid.rms(grid.divergence(noise(u), noise(v)))
    }

    // MARK: drift — pressure magnitude under the warm start

    func drift() throws {
        try prepare()
        print("| Lesson | passes | step | p mean | max |p| | half spacing at max |p| | mean b | ‖∇·u‖ |")
        print("|---|---|---|---|---|---|---|---|")
        for (id, adjustment, passes) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal), 40), (.interactingVortices, .rotation(.same), 40),
                                         (.dyeStretching, .strength(.strong), 40), (.dyeStretching, .strength(.strong), 10)] {
            let s = lesson(id, adjustment)
            for chunk in stride(from: 0, to: 600, by: 50) {
                let c = metal.newCommandBuffer()
                for step in chunk..<(chunk + 50) { encodeStep(s, c, id, adjustment, step: step, PressureVariant(name: "", passes: passes)) }
                finish(c)
                let step = chunk + 50
                guard [50, 100, 200, 300, 600].contains(step) else { continue }
                let m = metrics(s)
                let b = components(s.divergence.ping).0
                let spacing = Double(Float16(Float(m.pressureMax)).ulp)
                print(String(format: "| %@ | %d | %d | %.4f | %.4f | %.2e | %.2e | %.2e |", id.title, passes, step, m.pressureMean, m.pressureMax, spacing,
                             b.reduce(0, +) / Double(b.count), m.divergence))
            }
        }
    }

    // MARK: stability — what makes 10 passes run away

    func stability() throws {
        try prepare()
        let strong = ExperimentAdjustment.strength(.strong)
        var runs: [(ExperimentID, ExperimentAdjustment, PressureVariant)] = []
        for passes in [40, 30, 20, 16, 12, 10, 8, 4, 0] { runs.append((.dyeStretching, strong, PressureVariant(name: "ω1.9 warm ×\(passes)", passes: passes))) }
        runs += [(.dyeStretching, strong, PressureVariant(name: "ω1.0 warm ×10", passes: 10, omega: 1.0, production: false)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.5 warm ×10", passes: 10, omega: 1.5, production: false)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.9 zero ×10", passes: 10, zeroStart: true)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.0 zero ×10", passes: 10, omega: 1.0, zeroStart: true, production: false)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.9 zero ×40", passes: 40, zeroStart: true)),
                 (.dyeStretching, .strength(.gentle), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.dyeStretching, .strength(.normal), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.advection, .speed(.normal), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.advection, .speed(.fast), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.interactingVortices, .rotation(.same), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.interactingVortices, .rotation(.opposite), PressureVariant(name: "ω1.9 warm ×10", passes: 10)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.9 warm ×40, float p", passes: 40, production: false, floatPressure: true)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.9 warm ×16, float p", passes: 16, production: false, floatPressure: true)),
                 (.dyeStretching, strong, PressureVariant(name: "ω1.9 warm ×10, float p", passes: 10, production: false, floatPressure: true))]
        // Candidate "B" settings for a stable pressure-iteration comparison, in every lesson.
        for (id, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.same)), (.dyeStretching, strong)] {
            if id != .dyeStretching { runs.append((id, adjustment, PressureVariant(name: "ω1.9 warm ×40", passes: 40))) }
            runs += [(id, adjustment, PressureVariant(name: "ω1.9 warm ×20", passes: 20)),
                     (id, adjustment, PressureVariant(name: "ω1.9 warm ×24", passes: 24)),
                     (id, adjustment, PressureVariant(name: "ω1.0 warm ×40", passes: 40, omega: 1.0, production: false)),
                     (id, adjustment, PressureVariant(name: "ω1.0 warm ×20", passes: 20, omega: 1.0, production: false)),
                     (id, adjustment, PressureVariant(name: "ω1.0 warm ×10", passes: 10, omega: 1.0, production: false))]
        }
        print("| Lesson | setting | pressure stage | E 100 | E 240 | E 600 | E600/E240 | Z 600 | ‖∇·u‖ 600 | grid-scale share 600 | edge-band share of Z 600 | max |u| 600 | max |p| 600 |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
        var series: [String] = []
        for (id, adjustment, variant) in runs {
            let s = lesson(id, adjustment)
            var history: [Int: FlowMetrics] = [:]
            for chunk in stride(from: 0, to: 600, by: 20) {
                let c = metal.newCommandBuffer()
                for step in chunk..<(chunk + 20) { encodeStep(s, c, id, adjustment, step: step, variant) }
                finish(c)
                history[chunk + 20] = metrics(s)
            }
            let e = { (step: Int) in history[step]!.energy }
            let last = history[600]!
            let fmt = { (x: Double) in String(format: "%.3g", x) }
            print("| \(id.title) | \(adjustment.title) | \(variant.name) | \(fmt(e(100))) | \(fmt(e(240))) | \(fmt(e(600))) | \(String(format: "%.2f", e(600) / e(240))) | \(fmt(last.enstrophy)) | \(fmt(last.divergence)) | \(String(format: "%.3f", last.highFrequency)) | \(String(format: "%.3f", last.edgeEnstrophy)) | \(fmt(last.maxSpeed)) | \(fmt(last.pressureMax)) |")
            series.append("\(id.title) · \(adjustment.title) · \(variant.name): " + stride(from: 20, through: 600, by: 20).map { step in
                let m = history[step]!; return String(format: "%d:E%.3g/Z%.3g/hf%.2f/div%.2e", step, m.energy, m.enstrophy, m.highFrequency, m.divergence)
            }.joined(separator: " "))
            if id == .dyeStretching, adjustment == strong, [40, 10].contains(variant.passes), !variant.zeroStart, variant.production {
                try savePNG(s, name: "stretching-strong-\(variant.passes)-passes-step600")
            }
        }
        print("\nTime series (every 20 steps: E energy, Z enstrophy, hf grid-scale share, div interior RMS):")
        series.forEach { print($0) }
    }


    // MARK: loop — the solve/correct feedback on its own

    /// Linear map of one step with transport switched off: b = ∇·u, p ← SOR_k(warm ? p : 0; b), u ← Z(u − ∇p).
    /// Power iteration on (u, p) gives the per-step growth factor of the dominant mode. Divergence-free u with
    /// p = 0 is a fixed point, so a stable loop shows 1.000 (neutral), and growth shows above 1.
    func loop(size m: Int = 96, omegas: [Double] = [1.0, 1.5, 1.8, 1.9, 1.95], starts: [Bool] = [true, false],
              passCounts: [Int] = [4, 8, 10, 12, 14, 16, 18, 20, 22, 24, 30, 40], iterations: Int = 1200) throws {
        // 96² is a fast survey; the threshold pass count rises with grid size, so `loop256` repeats ω 1.9 at the lesson size.
        let g = Grid(n: m)
        print("Grid \(m)², \(iterations) power iterations, growth averaged over the last \(iterations / 6)")
        print("| ω | start | passes | growth per step | verdict |")
        print("|---|---|---|---|---|")
        var generator = SystemRandomNumberGenerator()
        for omega in omegas {
            for warm in starts {
                for passes in passCounts {
                    var u = g.zeroRing((0..<(m * m)).map { _ in Double.random(in: -1...1, using: &generator) })
                    var v = g.zeroRing((0..<(m * m)).map { _ in Double.random(in: -1...1, using: &generator) })
                    var p = [Double](repeating: 0, count: m * m)
                    var logs: [Double] = []
                    for iteration in 0..<iterations {
                        let b = g.divergence(u, v)
                        if !warm { p = [Double](repeating: 0, count: m * m) }
                        g.sor(&p, b, omega: omega, sweeps: passes / 2)
                        (u, v) = g.correct(u, v, p)
                        let norm = (Grid.dot(u, u) + Grid.dot(v, v) + Grid.dot(p, p)).squareRoot()
                        if iteration >= iterations - iterations / 6 { logs.append(log(norm)) }
                        let scale = 1 / max(1e-300, norm)
                        for i in u.indices { u[i] *= scale; v[i] *= scale; p[i] *= scale }
                    }
                    let growth = exp(logs.reduce(0, +) / Double(logs.count))
                    print(String(format: "| %.2f | %@ | %d | %.5f | %@ |", omega, warm ? "warm" : "zero", passes, growth, growth > 1.0001 ? "**grows**" : "stable"))
                }
            }
        }
    }


    // MARK: endurance — margin of the production setting over a long run

    func endurance() throws {
        try prepare()
        print("| Lesson | pressure stage | ‖∇·u‖ 600 | 1500 | 3000 | E 600 | E 3000 | grid-scale share 3000 | verdict |")
        print("|---|---|---|---|---|---|---|---|---|")
        for (id, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)), (.interactingVortices, .rotation(.same)), (.dyeStretching, .strength(.strong))] {
            for variant in [PressureVariant(name: "ω1.9 warm ×40 (production)", passes: 40), PressureVariant(name: "ω1.9 warm ×24", passes: 24)] {
                let s = lesson(id, adjustment)
                var record: [Int: FlowMetrics] = [:]
                for chunk in stride(from: 0, to: 3000, by: 50) {
                    let c = metal.newCommandBuffer()
                    for step in chunk..<(chunk + 50) { encodeStep(s, c, id, adjustment, step: step, variant) }
                    finish(c)
                    if [600, 1500, 3000].contains(chunk + 50) { record[chunk + 50] = metrics(s) }
                }
                let grows = record[3000]!.divergence > 3 * record[600]!.divergence
                print(String(format: "| %@ | %@ | %.2e | %.2e | %.2e | %.3g | %.3g | %.3f | %@ |", id.title, variant.name, record[600]!.divergence, record[1500]!.divergence,
                             record[3000]!.divergence, record[600]!.energy, record[3000]!.energy, record[3000]!.highFrequency, grows ? "**divergence growing**" : "steady or falling"))
            }
        }
    }

    /// Writes the step-600 vorticity (signed, symmetric range) and speed side by side as a PNG.
    func savePNG(_ s: FluidSimulation, name: String) throws {
        let (u, v) = components(s.velocity.ping)
        let w = zip(grid.dx(v), grid.dy(u)).map { $0 - $1 }  // curl, as FlowDiagnostics
        let speed = zip(u, v).map { ($0 * $0 + $1 * $1).squareRoot() }
        let wMax = max(1e-9, w.map(abs).max()!), sMax = max(1e-9, speed.max()!)
        var bytes = [UInt8](repeating: 255, count: 2 * n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let t = w[y * n + x] / wMax
            let base = Double(0.88), target: (Double, Double, Double) = t < 0 ? (0.08, 0.35, 0.85) : (0.95, 0.38, 0.06)
            let a = min(1, abs(t))
            let left = (y * 2 * n + x) * 4, right = (y * 2 * n + n + x) * 4
            bytes[left] = UInt8(255 * (base + (target.0 - base) * a)); bytes[left + 1] = UInt8(255 * (base + (target.1 - base) * a)); bytes[left + 2] = UInt8(255 * (base + (target.2 - base) * a))
            let g = UInt8(255 * min(1, speed[y * n + x] / sMax)); bytes[right] = g; bytes[right + 1] = g; bytes[right + 2] = g
        } }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: 2 * n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 2 * n * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = output.appendingPathComponent("\(name).png")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil); CGImageDestinationFinalize(destination)
        note("wrote \(url.path) (left: vorticity, ±\(String(format: "%.3g", wMax)) /step; right: speed, 0…\(String(format: "%.3g", sMax)) cells/step)")
    }
}
