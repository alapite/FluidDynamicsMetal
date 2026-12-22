import CryptoKit
import Foundation
import MetalKit
import simd

/// Visual-mathematics plan V0: the reference kit and the frozen-baseline driver.
///
/// Modes (usage: vision-baseline <metallib> <mode>):
///   fixtures   CPU Double fixtures on 256², 320×180 and 181×319 grids (rest, translation, rigid rotation, saddle,
///              dilation; pressure 3x − 2y + 7) with analytic expectations, a lossless Float16/Float32 round trip and the
///              production vorticity, divergence and gradient shaders applied to them.
///   lessons    Canonical lesson readings: probe core/rim, circulation, material-grid area and a projection trace.
///   scenarios  SHA-256 state hashes at steps 0, 1, 100 and 600 for every lesson and scripted Free Play, run twice;
///              paused redraws and measurements must not change them, a step must.
///   timing     Pre-change GPU cost per accepted step (run without Metal validation).
///
/// Every mode prints one `VISION-METRICS <json>` line. This driver uses only renderer entry points that later orders
/// keep, so the same file replays against the frozen V0 copy and the working candidate. Do not change its inputs or
/// definitions after V0; add new checks to the later `test_vision_<suffix>.py` suites instead.
@main
@MainActor
struct VisionBaselineHarness {
    static func main() throws {
        try runLabHarness(["fixtures": { try ($0 as! BaselineCheck).fixtures() },
                           "lessons": { try ($0 as! BaselineCheck).lessons() },
                           "scenarios": { try ($0 as! BaselineCheck).scenarios() },
                           "timing": { try ($0 as! BaselineCheck).timing() }],
                          make: { BaselineCheck(device: $0, library: $1) })
    }
}

// MARK: - Fixture definitions (independent of shader code)

enum VisionFixture: String, CaseIterable {
    case rest, translation, rotation, saddle, dilation
    /// Kept fixed: every fixture velocity is then an integer multiple of 1/128 with magnitude ≤ 2.5 on the three grids,
    /// exactly representable in rg16Float.
    static let a = 1.0 / 64
    /// Mathematical velocity (x right, y up) at a point relative to the domain centre, in cells/step.
    func velocity(_ x: Double, _ y: Double) -> SIMD2<Double> {
        let a = Self.a
        switch self {
        case .rest: return .zero
        case .translation: return SIMD2(2, -1)
        case .rotation: return SIMD2(-a * y, a * x)
        case .saddle: return SIMD2(a * x, -a * y)
        case .dilation: return SIMD2(a * x, a * y)
        }
    }
    /// J = [[uₓ, u_y], [vₓ, v_y]] as (uₓ, u_y, vₓ, v_y).
    var jacobian: SIMD4<Double> {
        let a = Self.a
        switch self {
        case .rest, .translation: return .zero
        case .rotation: return SIMD4(0, -a, a, 0)
        case .saddle: return SIMD4(a, 0, 0, -a)
        case .dilation: return SIMD4(a, 0, 0, a)
        }
    }
    var curl: Double { jacobian.z - jacobian.y }
    var divergence: Double { jacobian.x + jacobian.w }
    /// Eigenvalues of the strain-rate tensor S = (J + Jᵀ)/2, ascending.
    var strainEigenvalues: SIMD2<Double> {
        let j = jacobian, sxx = j.x, syy = j.w, sxy = (j.y + j.z) / 2
        let mean = (sxx + syy) / 2, radius = (((sxx - syy) / 2) * ((sxx - syy) / 2) + sxy * sxy).squareRoot()
        return SIMD2(mean - radius, mean + radius)
    }
    /// Convective (and, for these steady fields, material) acceleration J·u at a point.
    func acceleration(_ x: Double, _ y: Double) -> SIMD2<Double> {
        let j = jacobian, u = velocity(x, y)
        return SIMD2(j.x * u.x + j.y * u.y, j.z * u.x + j.w * u.y)
    }
}

struct FixtureGrid: CustomStringConvertible {
    let width: Int, height: Int
    var description: String { "\(width)x\(height)" }
    static let all = [FixtureGrid(width: 256, height: 256), FixtureGrid(width: 320, height: 180), FixtureGrid(width: 181, height: 319)]
    /// Cell centre of storage texel (column, row) relative to the domain centre, y up: row 0 is the top of the canvas.
    func centre(column: Int, row: Int) -> SIMD2<Double> {
        let j = height - 1 - row
        return SIMD2(Double(column) + 0.5 - Double(width) / 2, Double(j) + 0.5 - Double(height) / 2)
    }
    static func pressure(_ p: SIMD2<Double>) -> Double { 3 * p.x - 2 * p.y + 7 }
}

// MARK: - Checks

@MainActor
final class BaselineCheck: LabCheck {
    private var metrics: [String: Any] = [:]
    func record(_ key: String, _ value: Any) { metrics[key] = value }
    func emit() {
        let data = try! JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        print("VISION-METRICS " + String(decoding: data, as: UTF8.self))
    }
    func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined() }

    func texture(_ values: [SIMD2<Double>], width: Int, height: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        let halves = values.flatMap { [Float16($0.x), Float16($0.y)] }
        halves.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        return texture
    }
    func scalarTexture(_ values: [Float], width: Int, height: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]; descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        return texture
    }

    // MARK: fixtures

    func fixtures() throws {
        var summary: [String: Any] = [:]
        for grid in FixtureGrid.all {
            let w = grid.width, h = grid.height
            let sim = FluidSimulation(width: w, height: h, metal: metal)
            let data = sim.uniform(tuning: .lesson)
            // Pressure plane, Float32 storage; every value is exact (half-integer coordinates, |p| < 1000).
            var pressure: [Float] = []
            for row in 0..<h { for column in 0..<w {
                let value = FixtureGrid.pressure(grid.centre(column: column, row: row))
                require(Double(Float(value)) == value, "\(grid) pressure \(value) is not exact in Float32")
                pressure.append(Float(value))
            } }
            let pressureTexture = scalarTexture(pressure, width: w, height: h)
            var gridSummary: [String: Any] = ["pressureSHA256": sha(pressure.withUnsafeBytes { Array($0) })]
            for fixture in VisionFixture.allCases {
                // Storage components: (u, −v), y down.
                var storage: [SIMD2<Double>] = [], maxSpeed = 0.0
                for row in 0..<h { for column in 0..<w {
                    let u = fixture.velocity(grid.centre(column: column, row: row).x, grid.centre(column: column, row: row).y)
                    for component in [u.x, u.y] {
                        require(Double(Float16(component)) == component, "\(grid) \(fixture) value \(component) does not round-trip through Float16")
                        require((component * 128).rounded() == component * 128, "\(grid) \(fixture) value \(component) is not a multiple of 1/128")
                    }
                    maxSpeed = max(maxSpeed, abs(u.x), abs(u.y))
                    storage.append(SIMD2(u.x, -u.y))
                } }
                require(maxSpeed <= 2.5, "\(grid) \(fixture) component magnitude \(maxSpeed) exceeds 2.5")
                // CPU centred differences at spacing 1 on the stored values reproduce the analytic derivatives exactly.
                func stored(_ c: Int, _ r: Int) -> SIMD2<Double> { let s = storage[r * w + c]; return SIMD2(s.x, -s.y) }
                var cpuError = 0.0
                for row in 1..<(h - 1) { for column in 1..<(w - 1) {
                    let ux = (stored(column + 1, row).x - stored(column - 1, row).x) / 2
                    let vx = (stored(column + 1, row).y - stored(column - 1, row).y) / 2
                    let uy = (stored(column, row - 1).x - stored(column, row + 1).x) / 2   // row − 1 is one cell up
                    let vy = (stored(column, row - 1).y - stored(column, row + 1).y) / 2
                    let j = fixture.jacobian
                    cpuError = max(cpuError, abs(ux - j.x), abs(uy - j.y), abs(vx - j.z), abs(vy - j.w))
                    let p = grid.centre(column: column, row: row), u = stored(column, row)
                    let acc = SIMD2(ux * u.x + uy * u.y, vx * u.x + vy * u.y), exact = fixture.acceleration(p.x, p.y)
                    cpuError = max(cpuError, abs(acc.x - exact.x), abs(acc.y - exact.y))
                } }
                require(cpuError == 0, "\(grid) \(fixture): CPU centred differences differ from the analytic Jacobian by \(cpuError)")
                // Production shaders on the stored field.
                let velocity = texture(storage, width: w, height: h)
                let command = metal.newCommandBuffer()
                sim.pass("vorticity", command: command, data: data, sources: [velocity], destination: sim.finalCurl.pong)
                sim.pass("divergence", command: command, data: data, sources: [velocity], destination: sim.divergence.pong)
                sim.pass("gradient", command: command, data: data, sources: [pressureTexture, velocity], destination: sim.velocity.pong)
                finish(command)
                let curl = read(sim.finalCurl.pong), divergence = read(sim.divergence.pong), corrected = read(sim.velocity.pong)
                var curlError = 0.0, divergenceError = 0.0, gradientError = 0.0
                for row in 1..<(h - 1) { for column in 1..<(w - 1) {
                    let i = row * w + column
                    curlError = max(curlError, abs(-Double(curl[i].x) - fixture.curl))          // stored curl is clockwise-positive
                    divergenceError = max(divergenceError, abs(Double(divergence[i].x) - fixture.divergence))
                    let expected = storage[i] - SIMD2(3, 2)                                          // u − ∇p in storage components
                    gradientError = max(gradientError, abs(Double(corrected[i].x) - expected.x), abs(Double(corrected[i].y) - expected.y))
                } }
                require(curlError == 0 && divergenceError == 0 && gradientError == 0,
                        "\(grid) \(fixture): production stencils differ (curl \(curlError), divergence \(divergenceError), gradient \(gradientError))")
                let strain = fixture.strainEigenvalues
                gridSummary[fixture.rawValue] = [
                    "velocitySHA256": sha(storage.flatMap { [Float16($0.x), Float16($0.y)] }.withUnsafeBytes { Array($0) }),
                    "curl": fixture.curl, "divergence": fixture.divergence, "strainEigenvalues": [strain.x, strain.y],
                    "jacobian": [fixture.jacobian.x, fixture.jacobian.y, fixture.jacobian.z, fixture.jacobian.w],
                    "accelerationAtCorner": { let p = grid.centre(column: 0, row: 0), q = fixture.acceleration(p.x, p.y); return [q.x, q.y] }(),
                    "maxComponent": maxSpeed, "productionInteriorMaxError": [curlError, divergenceError, gradientError]]
                note("\(grid) \(fixture.rawValue): Float16 round trip exact; CPU Jacobian and J·u exact; production curl \(fixture.curl), divergence \(fixture.divergence) and u − ∇p exact in the interior")
            }
            summary[grid.description] = gridSummary
        }
        record("a", VisionFixture.a)
        record("fixtures", summary)
        record("pressureGradient", [3.0, -2.0])
        emit()
    }

    // MARK: lessons

    func lessons() throws {
        // Probe core/rim on the step-0 vortex seeds, from the texture and through the production probe path.
        var probe: [String: Any] = [:]
        for pair in RotationPair.allCases {
            let (renderer, _) = lessonRenderer(.interactingVortices, adjustment: .rotation(pair))
            drainGPU()
            let velocity = read(renderer.simulation.velocity.ping), curl = read(renderer.simulation.finalCurl.ping)
            renderer.setInspecting(true)
            for vortex in ProbeVortex.allCases {
                renderer.setProbeVortex(vortex)
                for landmark in [ProbeLandmark.core, .rim] {
                    let cell = VerifiedProbeCells.cell(landmark, vortex: vortex), i = Int(cell.y) * n + Int(cell.x)
                    let speed = Double(simd_length(SIMD2(velocity[i].x, -velocity[i].y))), curlValue = -Double(curl[i].x)
                    require(renderer.jumpProbe(to: landmark), "Jump to \(landmark)")
                    spin(until: { renderer.state.lab.current?.cell == cell }, "probe reading at \(cell)")
                    let reading = renderer.state.lab.current!
                    require(Double(reading.speed) == speed && reading.curl.map(Double.init) == curlValue,
                            "Probe path differs from the texture at \(cell): \(reading.speed), \(String(describing: reading.curl)) vs \(speed), \(curlValue)")
                    probe["\(pair)/\(vortex)/\(landmark)"] = ["cell": [Int(cell.x), Int(cell.y)], "speed": speed, "curl": curlValue]
                }
            }
        }
        let core = probe["same/left/core"] as! [String: Any], rim = probe["same/left/rim"] as! [String: Any]
        let speedRatio = (rim["speed"] as! Double) / (core["speed"] as! Double)
        let curlRatio = abs(core["curl"] as! Double) / abs(rim["curl"] as! Double)
        require(speedRatio > 1 && curlRatio > 1, "Rim must be faster and core must spin faster")
        note(String(format: "Same rotation, left vortex: rim/core speed %.2f, core/rim |curl| %.2f", speedRatio, curlRatio))
        record("probe", probe)

        // Circulation around one core and both cores at step 0.
        var circulation: [String: Any] = [:]
        for pair in RotationPair.allCases {
            let (renderer, _) = lessonRenderer(.interactingVortices, adjustment: .rotation(pair))
            renderer.setLoopShown(true); renderer.applyLoopPreset(.bothCores)
            spin(until: { renderer.state.loop.result.value != nil }, "circulation reading")
            let value = renderer.state.loop.result.value!
            circulation["\(pair)"] = ["bothCoresLine": value.primary.lineIntegral, "bothCoresArea": value.primary.areaIntegral,
                                      "oneCoreLine": value.reference!.lineIntegral, "oneCoreArea": value.reference!.areaIntegral,
                                      "coveredArea": value.primary.coveredArea, "loopArea": Double.pi * 64 * 64]
            note(String(format: "%@ rotation: one core ∮ %.3f / ∬ %.3f, both cores ∮ %.3f / ∬ %.3f cells²/step", "\(pair)",
                        value.reference!.lineIntegral, value.reference!.areaIntegral, value.primary.lineIntegral, value.primary.areaIntegral))
        }
        record("circulation", circulation)

        // Material-grid default cell, Strong stirring, step 100.
        let (stretch, stretchView) = lessonRenderer(.dyeStretching, adjustment: .strength(.strong))
        stretch.setGridShown(true)
        step(stretch, stretchView, 100)
        stretch.requestLabSamples()
        spin(until: { stretch.state.shape.result.id?.step == 100 && stretch.state.shape.result.value != nil }, "grid area at step 100")
        let area = stretch.state.shape.result.value!
        record("gridArea", ["step": 100, "cell": [Int(area.cell.x), Int(area.cell.y)], "ratio": area.ratio, "stretch": area.stretch,
                            "area": area.area, "coarseArea": area.coarseArea, "reliability": "\(area.reliability)"])
        note(String(format: "Strong stirring step 100, cell (4, 4): A/A₀ %.4f, outline ×%.3f, %@", area.ratio, area.stretch, "\(area.reliability)"))

        // One projection trace from step 0 of Two interacting vortices (same rotation).
        let (projection, projectionView) = lessonRenderer(.interactingVortices, adjustment: .rotation(.same))
        projection.setProjectionShown(true); projection.armProjectionCapture()
        step(projection, projectionView, 1)
        spin(until: { [.ready, .unavailable].contains(projection.state.projection.status) }, "projection capture")
        let diagnostics = projection.state.projection.diagnostics!
        record("projection", ["iterations": ProjectionDiagnostics.iterations,
                              "residualRMS": diagnostics.residual.map(\.all.rms),
                              "divergenceAfterInteriorRMS": diagnostics.divergenceAfter.map(\.interior.rms),
                              "divergenceBeforeRMS": diagnostics.divergenceBefore.all.rms,
                              "divergenceCorrectedRMS": diagnostics.divergenceCorrected.all.rms])
        note("Projection trace step 0→1: residual RMS \(diagnostics.residual.map { String(format: "%.3g", $0.all.rms) }.joined(separator: ", ")) at passes \(ProjectionDiagnostics.iterations)")
        emit()
    }

    // MARK: scenarios

    /// Everything the solver owns that a learner can see or a later step reads.
    func stateHashes(_ renderer: Renderer) -> [String: String] {
        drainGPU()
        let s = renderer.simulation!
        var out: [String: String] = [:]
        for (name, texture) in [("velocity", s.velocity.ping!), ("dye", s.density.ping!), ("pressure", s.pressure.ping!), ("curl", s.finalCurl.ping!)] {
            out[name] = sha(read(texture).withUnsafeBytes { Array($0) })
        }
        out["particles"] = sha(readBuffer(s.particles.positions, as: UInt8.self, count: s.particles.positions.length))
        out["particleHistory"] = sha(readBuffer(s.particles.history, as: UInt8.self, count: s.particles.history.length))
        if let tracer = s.seedTracer {
            out["seedTracer"] = sha(readBuffer(tracer.state, as: UInt8.self, count: tracer.state.length)
                                    + readBuffer(tracer.history, as: UInt8.self, count: tracer.history.length))
        }
        if let grid = s.materialGrid { out["materialGrid"] = sha(readBuffer(grid.nodes, as: UInt8.self, count: grid.nodes.length)) }
        return out
    }

    struct Scenario { let name: String; let make: () -> (Renderer, MTKView); let freePlay: Bool }

    /// The scripted Free Play stroke: a 60-step circular drag around the canvas centre, then free evolution.
    func freePlayInput(_ renderer: Renderer, _ view: MTKView, step: Int) {
        let size = SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))
        if step < 60 {
            let angle = Float(step) * 0.15
            renderer.updateMouseInteraction(position: size / 2 + 0.25 * min(size.x, size.y) * SIMD2(cos(angle), sin(angle)), in: view)
        } else if step == 60 {
            renderer.updateMouseInteraction(position: nil, in: view)
        }
    }
    /// Advances a running Free Play renderer one accepted step per draw, with the scripted input.
    func advanceFreePlay(_ renderer: Renderer, _ view: MTKView, to target: Int) {
        while renderer.state.stepCount < target {
            let before = renderer.state.stepCount
            freePlayInput(renderer, view, step: before)
            renderer.draw(in: view)
            require(renderer.state.stepCount == before + 1, "Free Play draw must accept exactly one step")
        }
        drainGPU()
    }

    func run(_ scenario: Scenario) -> [String: [String: String]] {
        let (renderer, view) = scenario.make()
        var hashes: [String: [String: String]] = [:]
        for target in [0, 1, 100, 600] {
            if scenario.freePlay { advanceFreePlay(renderer, view, to: target) } else { step(renderer, view, target - renderer.state.stepCount) }
            require(renderer.state.stepCount == target, "\(scenario.name): step \(renderer.state.stepCount) ≠ \(target)")
            hashes["\(target)"] = stateHashes(renderer)
        }
        return hashes
    }

    func scenarios() throws {
        func lesson(_ id: ExperimentID, _ adjustment: ExperimentAdjustment) -> Scenario {
            Scenario(name: "\(id)/\(adjustment.title)", make: { self.lessonRenderer(id, adjustment: adjustment) }, freePlay: false)
        }
        func freePlay(_ width: Int, _ height: Int) -> Scenario {
            Scenario(name: "freePlay/\(width)x\(height)", make: {
                let view = MTKView(frame: CGRect(x: 0, y: 0, width: width, height: height), device: self.device)
                let renderer = Renderer(metalView: view, metal: self.metal)
                return (renderer, view)
            }, freePlay: true)
        }
        let all = [lesson(.advection, .speed(.normal)), lesson(.interactingVortices, .rotation(.same)),
                   lesson(.interactingVortices, .rotation(.opposite)), lesson(.dyeStretching, .strength(.strong)),
                   freePlay(320, 180), freePlay(181, 319)]
        var results: [String: Any] = [:]
        for scenario in all {
            let first = run(scenario), second = run(scenario)
            require(first == second, "\(scenario.name) is not repeatable: \(first) vs \(second)")
            for (a, b) in [("0", "1"), ("1", "100"), ("100", "600")] {
                // The first Free Play contact has no previous position, so its impulse is zero: it adds dye only.
                require(first[a]!["velocity"] != first[b]!["velocity"] || first[a]!["dye"] != first[b]!["dye"],
                        "\(scenario.name): velocity and dye unchanged from step \(a) to \(b)")
            }
            results[scenario.name] = first
            note("\(scenario.name): repeatable state hashes at steps 0, 1, 100, 600; every interval changes velocity or dye")
        }

        // A paused redraw or measurement changes nothing; one Step changes the state and the counter by one.
        let (renderer, view) = lessonRenderer(.interactingVortices, adjustment: .rotation(.opposite))
        renderer.setLoopShown(true); renderer.applyLoopPreset(.bothCores)
        step(renderer, view, 3)
        let before = stateHashes(renderer)
        for _ in 0..<3 { renderer.draw(in: view); renderer.requestLabSamples(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        require(renderer.state.stepCount == 3 && stateHashes(renderer) == before, "A paused redraw changed the state or the step")
        step(renderer, view, 1)
        let after = stateHashes(renderer)
        require(renderer.state.stepCount == 4 && after["velocity"] != before["velocity"], "One Step must advance exactly once")
        note("Paused redraws and measurements leave every hash and the step unchanged; one Step changes velocity and the step by one")

        // A paused Free Play redraw ignores a held pointer.
        let (free, freeView) = all[4].make()
        advanceFreePlay(free, freeView, to: 10)
        free.togglePause()
        let pausedHashes = stateHashes(free)
        free.updateMouseInteraction(position: SIMD2(100, 100), in: freeView)
        for _ in 0..<3 { free.draw(in: freeView) }
        require(free.state.stepCount == 10 && stateHashes(free) == pausedHashes, "Paused Free Play redraw injected input or advanced")
        note("Paused Free Play: redraws with a held pointer leave the state and step unchanged")
        record("scenarios", results)
        emit()
    }

    // MARK: timing

    func timing() throws {
        struct Config { let name: String; let width: Int; let height: Int; let mode: SimulationMode; let adjustment: ExperimentAdjustment? }
        let configs = [Config(name: "interactingVortices/same", width: n, height: n, mode: .experiment(.interactingVortices), adjustment: .rotation(.same)),
                       Config(name: "dyeStretching/strong", width: n, height: n, mode: .experiment(.dyeStretching), adjustment: .strength(.strong)),
                       Config(name: "freePlay/320x180", width: 320, height: 180, mode: .freePlay, adjustment: nil),
                       Config(name: "freePlay/1280x800", width: 1280, height: 800, mode: .freePlay, adjustment: nil)]
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1024, height: 1024, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: 1024, height: 1024, znear: 0, zfar: 1)
        var out: [String: Any] = [:]
        for config in configs {
            var stepMedians: [Double] = [], frameP95: [Double] = [], busy: [Double] = [], peak = 0
            for _ in 0..<5 {
                let simulation = FluidSimulation(width: config.width, height: config.height, metal: metal)
                let visualization = FieldVisualization(metal: metal)
                let reset = metal.newCommandBuffer()
                simulation.encodeReset(command: reset, mode: config.mode, adjustment: config.adjustment); finish(reset)
                markUndrawn(target)
                var times: [Double] = [], all: [MTLCommandBuffer] = [], inFlight: [MTLCommandBuffer] = []
                for step in 0..<360 {
                    let command = metal.newCommandBuffer()
                    let angle = Float(step) * 0.15, size = SIMD2<Float>(Float(config.width), Float(config.height))
                    let contacts = config.mode == .freePlay && step % 120 < 60
                        ? [FluidContact(position: size / 2 + 0.25 * min(size.x, size.y) * SIMD2(cos(angle), sin(angle)), impulse: SIMD2(3, -2))] : []
                    simulation.encodeStep(command: command, tuning: config.mode == .freePlay ? SimulationTuning() : .lesson, contacts: contacts,
                                          mode: config.mode, adjustment: config.adjustment, step: step)
                    visualization.encodePresentation(command: command, simulation: simulation, destination: target, viewport: viewport,
                                                     pointSize: SIMD2(512, 512), mode: config.mode, field: .density, options: DisplayOptions(),
                                                     style: .plain, lic: nil, contourExtent: 0, labOverlay: {})
                    command.commit(); inFlight.append(command)
                    if step >= 60 { all.append(command) }
                    if inFlight.count == 3 {
                        let done = inFlight.removeFirst(); done.waitUntilCompleted()
                        if all.contains(where: { $0 === done }) { times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
                    }
                    peak = max(peak, device.currentAllocatedSize)
                }
                for done in inFlight { done.waitUntilCompleted(); times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
                require(all.allSatisfy { $0.status == .completed }, "A timed command buffer failed")
                let intervals = all.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
                var total = 0.0, open = intervals[0]
                for interval in intervals.dropFirst() { if interval.0 > open.1 { total += open.1 - open.0; open = interval } else { open.1 = max(open.1, interval.1) } }
                total += open.1 - open.0
                let sorted = times.sorted()
                stepMedians.append(sorted[sorted.count / 2]); frameP95.append(sorted[Int(Double(sorted.count) * 0.95)])
                busy.append(total * 1000 / Double(all.count))
            }
            requireFieldDrawn(target, config.name)
            let median = stepMedians.sorted()[2]
            out[config.name] = ["medianGPUmsPerStep": median, "runMedians": stepMedians, "p95ms": frameP95.sorted()[2],
                                "busyMsPerStep": busy.sorted()[2], "peakAllocatedBytes": peak]
            note(String(format: "%@: median GPU %.4f ms/step (runs %@), p95 %.4f ms, busy %.4f ms/step, peak %d B", config.name, median,
                        stepMedians.map { String(format: "%.4f", $0) }.joined(separator: ", "), frameP95.sorted()[2], busy.sorted()[2], peak))
        }
        record("timing", out)
        record("device", device.name)
        record("thermalState", ProcessInfo.processInfo.thermalState.rawValue)
        emit()
    }
}
