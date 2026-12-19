import Foundation
import MetalKit
import simd

/// Fluid Lab C1–C3: circulation estimators, contours, loop lifecycle and lesson presets.
/// Usage: lab-circulation <metallib> <mode>
@main
@MainActor
struct LabCirculationHarness {
    static func main() throws {
        try runLabHarness(["estimators": { try ($0 as! CirculationCheck).estimators() },
                           "contours": { try ($0 as! CirculationCheck).contours() },
                           "lifecycle": { try ($0 as! CirculationCheck).lifecycle() },
                           "presets": { try ($0 as! CirculationCheck).presets() }],
                          make: { CirculationCheck(device: $0, library: $1) })
    }
}

@MainActor
final class CirculationCheck: LabCheck {
    lazy var measurement = try! CirculationMeasurement(metal: metal)
    lazy var visualization = FieldVisualization(metal: metal)

    /// Loads storage velocity into a simulation and derives final curl with the production shader.
    func simulation(velocity: [SIMD2<Float>]) -> FluidSimulation {
        let simulation = FluidSimulation(width: n, height: n, metal: metal)
        let command = metal.newCommandBuffer()
        Slab.clearInitialFields(simulation.allTextures, commandBuffer: command)
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: texture(velocity), to: simulation.velocity.ping); blit.endEncoding()
        simulation.encodeFinalCurl(command: command, data: simulation.uniform(tuning: .lesson))
        visualization.encodeStatistics(command: command, simulation: simulation)
        finish(command)
        return simulation
    }
    func gpu(_ simulation: FluidSimulation, _ loops: [LoopCircle], _ resolution: LoopResolution) -> [CirculationReading] {
        let buffer = device.makeBuffer(length: CirculationMeasurement.bytesPerResult, options: .storageModeShared)!
        let command = metal.newCommandBuffer()
        measurement.encode(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                           statistics: visualization.statistics, loops: loops, resolution: resolution, to: buffer, offset: 0)
        finish(command)
        return CirculationMeasurement.readings(from: Array(UnsafeRawBufferPointer(start: buffer.contents(), count: buffer.length)),
                                               loops: loops, resolution: resolution)!
    }
    /// Independent Double reference from texture readback: (line, area, covered area).
    func cpu(_ velocity: [SIMD2<Float>], _ curl: [SIMD2<Float>], _ loop: LoopCircle, _ resolution: LoopResolution) -> (Double, Double, Double) {
        func texel(_ c: Int, _ r: Int) -> SIMD2<Double> {
            let v = velocity[max(0, min(n - 1, r)) * n + max(0, min(n - 1, c))]
            return SIMD2(Double(v.x), -Double(v.y))
        }
        func bilinear(_ x: Double, _ y: Double) -> SIMD2<Double> {
            let fx = x - 0.5, fy = y - 0.5, c = Int(floor(fx)), r = Int(floor(fy)), tx = fx - Double(c), ty = fy - Double(r)
            return (texel(c, r) * (1 - tx) + texel(c + 1, r) * tx) * (1 - ty) + (texel(c, r + 1) * (1 - tx) + texel(c + 1, r + 1) * tx) * ty
        }
        let cx = Double(loop.centre.x), cy = Double(loop.centre.y), r = Double(loop.radius), N = resolution.boundarySamples
        var line = 0.0
        for k in 0..<N {
            let t = (Double(k) + 0.5) / Double(N) * 2 * .pi
            let u = bilinear(cx + r * cos(t), cy - r * sin(t))
            line += (u.x * -sin(t) + u.y * cos(t)) * r * 2 * .pi / Double(N)
        }
        var area = 0.0, covered = 0.0
        let S = resolution.coverageSamples
        for row in Int(floor(cy - r)) - 1...Int(ceil(cy + r)) + 1 { for column in Int(floor(cx - r)) - 1...Int(ceil(cx + r)) + 1 {
            var inside = 0
            for j in 0..<(S * S) {
                let qx = Double(column) + (Double(j % S) + 0.5) / Double(S), qy = Double(row) + (Double(j / S) + 0.5) / Double(S)
                if (qx - cx) * (qx - cx) + (qy - cy) * (qy - cy) < r * r { inside += 1 }
            }
            let coverage = Double(inside) / Double(S * S)
            area += -Double(curl[row * n + column].x) * coverage; covered += coverage
        } }
        return (line, area, covered)
    }

    func estimators() throws {
        require(MemoryLayout<LoopRequestData>.stride == 32 && MemoryLayout<LoopGlyphDraw>.stride == 32, "Loop GPU ABI strides must match Shaders.metal")
        let translation = field { _, _ in SIMD2(0.3, -0.2) }
        let rotation = { (omega: Double) in self.field { x, y in SIMD2(-omega * (y - 128), omega * (x - 128)) } }
        var table = ["| Field | r | Resolution | ∮ u·dl GPU | ∬ ω dA GPU | Analytic | Line error | Area error | GPU−CPU (line, area) |",
                     "|---|---|---|---|---|---|---|---|---|"]
        for (name, velocity, omega) in [("translation (0.3, −0.2)", translation, 0.0), ("rotation Ω = +1", rotation(1), 1.0), ("rotation Ω = −1", rotation(-1), -1.0)] {
            let simulation = simulation(velocity: velocity)
            let v = read(simulation.velocity.ping), w = read(simulation.finalCurl.ping)
            for radius in [Float(12), 24, 48] {
                for resolution in LoopResolution.allCases {
                    for centre in [SIMD2<Float>(128, 128), SIMD2(128.25, 127.5), SIMD2(127.63, 128.81)] {
                        let loop = LoopCircle(centre: centre, radius: radius)
                        require(loop.isValid(), "Fixture loop must be valid")
                        let g = gpu(simulation, [loop], resolution)[0], c = cpu(v, w, loop, resolution)
                        let analytic = 2 * omega * .pi * Double(radius * radius)
                        let lineError = abs(g.lineIntegral - analytic), areaError = abs(g.areaIntegral - analytic)
                        let scale = max(1, abs(analytic))
                        require(abs(g.lineIntegral - c.0) <= 1e-4 * scale + 1e-5 && abs(g.areaIntegral - c.1) <= 1e-4 * scale + 1e-5,
                                "\(name) r \(radius) \(resolution): GPU (\(g.lineIntegral), \(g.areaIntegral)) vs CPU (\(c.0), \(c.1))")
                        if omega == 0 {
                            require(lineError <= 0.001 && areaError <= 0.001, "Translation must give zero within 0.001: \(g.lineIntegral), \(g.areaIntegral)")
                        } else if resolution == .fine {
                            require(lineError <= 0.01 * abs(analytic) && areaError <= 0.01 * abs(analytic),
                                    "\(name) r \(radius): line \(g.lineIntegral) area \(g.areaIntegral) vs \(analytic)")
                        }
                        if centre == SIMD2(128, 128) || resolution == .fine {
                            let shift = centre == SIMD2(128, 128) ? "" : " @(\(centre.x), \(centre.y))"
                            table.append("| \(name) | \(Int(radius))\(shift) | \(resolution.boundarySamples), \(resolution.coverageSamples)×\(resolution.coverageSamples) | \(String(format: "%.4f", g.lineIntegral)) | \(String(format: "%.4f", g.areaIntegral)) | \(String(format: "%.4f", analytic)) | \(String(format: "%.2e", lineError)) | \(String(format: "%.2e", areaError)) | \(String(format: "%.1e", abs(g.lineIntegral - c.0))), \(String(format: "%.1e", abs(g.areaIntegral - c.1))) |")
                        }
                    }
                }
            }
        }
        table.forEach { print($0) }
        // Invalid loops never produce a reading.
        for loop in [LoopCircle(centre: SIMD2(128, 128), radius: 3), LoopCircle(centre: SIMD2(128, 128), radius: 127),
                     LoopCircle(centre: SIMD2(5, 128), radius: 4), LoopCircle(centre: SIMD2(128, .nan), radius: 10)] {
            require(!loop.isValid(), "Loop \(loop) must be invalid")
        }
        note("invalid: radius 3, radius 127, centre 5 cells from the edge and a NaN centre are all rejected before measuring")
    }

    func contours() throws {
        func curlImage(_ omega: (Double, Double) -> Double, extent: Float) -> [SIMD4<Float>] {
            let simulation = FluidSimulation(width: n, height: n, metal: metal)
            let raw: [SIMD2<Float>] = (0..<(n * n)).map { i in
                SIMD2(Float(-omega(Double(i % n) + 0.5, Double(n) - (Double(i / n) + 0.5))), 0)   // stored = −mathematical
            }
            let command = metal.newCommandBuffer()
            Slab.clearInitialFields(simulation.allTextures, commandBuffer: command)
            let blit = command.makeBlitCommandEncoder()!; blit.copy(from: texture(raw), to: simulation.finalCurl.ping); blit.endEncoding()
            let target = renderTarget(side: 512)
            visualization.encodeField(command: command, simulation: simulation, destination: target,
                                      viewport: MTLViewport(originX: 0, originY: 0, width: 512, height: 512, znear: 0, zfar: 1),
                                      field: .density, contourExtent: extent)
            finish(command)
            return pixels(target)
        }
        let A = 0.2, sigma = 30.0
        let gaussian = { (sign: Double) in { (x: Double, y: Double) in sign * A * exp(-((x - 128) * (x - 128) + (y - 128) * (y - 128)) / (2 * sigma * sigma)) } }
        func isBlue(_ p: SIMD4<Float>) -> Bool { p.z > 0.45 && p.x < 0.25 }
        func isOrange(_ p: SIMD4<Float>) -> Bool { p.x > 0.45 && p.z < 0.2 }
        for (sign, label) in [(1.0, "anticlockwise"), (-1.0, "clockwise")] {
            let image = curlImage(gaussian(sign), extent: Float(A))
            var hits: [Double] = []
            for level in [0.25, 0.5, 0.75] {
                let radius = sigma * sqrt(-2 * log(level)) * 2            // pixels: 2 per cell
                let found = (0..<360).filter { k in
                    let t = Double(k) * .pi / 180
                    let row = Int((256 - radius * sin(t)).rounded()), column = Int((256 + radius * cos(t)).rounded())
                    let p = (max(-2, -row)...2).flatMap { dr in (-2...2).map { dc in image[(row + dr) * 512 + column + dc] } }
                    return p.contains(where: sign > 0 ? isBlue : isOrange)
                }.count
                hits.append(Double(found) / 360)
            }
            let opposite = image.filter(sign > 0 ? isOrange : isBlue).count
            require(hits.allSatisfy { $0 > (sign > 0 ? 0.95 : 0.45) } && opposite == 0, "\(label) contours: coverage \(hits), wrong-sign pixels \(opposite)")
            note("\(label) Gaussian, levels 25/50/75%: contour found on \(hits.map { String(format: "%.0f%%", 100 * $0) }.joined(separator: ", ")) of rays at the analytic radii (dashed when clockwise); wrong-sign pixels 0")
        }
        let zero = curlImage({ _, _ in 0 }, extent: 0.2), none = curlImage({ _, _ in 0 }, extent: 0)
        require(zero == none, "A zero field must draw no contours")
        let saddle = { (x: Double, y: Double) in 0.1 + 0.00002 * ((x - 128) * (x - 128) - (y - 128) * (y - 128)) }
        require(curlImage(saddle, extent: 0.2) == curlImage(saddle, extent: 0.2), "Saddle contours must be reproducible")
        note("zero field: image identical with and without contours; saddle at the +50% level renders identically twice")
    }

    func lifecycle() throws {
        let (renderer, view) = lessonRenderer(.interactingVortices, adjustment: .rotation(.opposite))
        renderer.setLoopShown(true)
        spin(until: { renderer.state.loop.result.value != nil }, "first loop reading")
        let first = renderer.state.loop.result.value!.primary
        require(first.circle == LoopPreset.oneCore.circle && renderer.state.stepCount == 0, "Initial reading is One core at step 0")
        // Rapid drags: only the final circle is ever accepted.
        for k in 1...20 { renderer.setLoopCircle(LoopCircle(centre: SIMD2(89.6 + Float(k), 128), radius: 30)) }
        let final = LoopCircle(centre: SIMD2(109.6, 128), radius: 30)
        spin(until: { renderer.state.loop.result.value?.primary.circle == final && renderer.labTools!.inFlightCount == 0 }, "final dragged circle")
        require(renderer.state.loop.result.selection >= 20, "Each drag bumps the loop selection")
        note("20 rapid loop moves while paused: only the final circle published; \(renderer.labTools!.inFlightCount) slots in flight afterwards")
        // A restart in flight cannot publish the old generation.
        let generation = renderer.state.lab.snapshotGeneration
        renderer.setLoopCircle(LoopCircle(centre: SIMD2(128, 128), radius: 64))
        renderer.restartCurrentSimulation()
        spin(until: { renderer.state.loop.result.value != nil }, "post-restart reading")
        require(renderer.state.loop.result.id!.generation != generation && renderer.state.loop.circle.radius == 64, "Restart keeps the loop and rejects old results")
        note("restart with a measurement in flight: old generation \(generation) rejected; loop kept; new reading at step 0")
        // Invalid loops show no number.
        renderer.setLoopCircle(LoopCircle(centre: SIMD2(250, 128), radius: 20))
        for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        require(renderer.state.loop.result.value == nil && LabToolCopy.loopReadout(renderer.state.loop) == LabToolCopy.loopInvalid,
                "An invalid loop must show no numeric result")
        note("loop leaving the valid region: no measurement encoded, readout “\(LabToolCopy.loopInvalid)”")
        // Running without a drawable: bounded slots, newest step published.
        renderer.applyLoopPreset(.bothCores)
        renderer.togglePause()
        var peak = 0
        for _ in 0..<40 { renderer.draw(in: view); peak = max(peak, renderer.labTools!.inFlightCount); RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        renderer.togglePause()
        spin(until: { renderer.labTools!.inFlightCount == 0 && renderer.state.loop.result.id?.step == renderer.state.stepCount }, "running readings")
        require(peak <= 3 * Renderer.MaxBuffers, "Lab readbacks exceeded their slots")
        note("running 40 steps with Both cores: peak \(peak) slots in use across tools, final step \(renderer.state.stepCount) published")
        // Contours lock the range from the reading and never adapt.
        renderer.setContours(true)
        let extent = renderer.state.loop.contourExtent
        require(extent != nil && extent! > 0, "Contours capture a locked range")
        step(renderer, view, 30)
        require(renderer.state.loop.contourExtent == extent, "The contour range must stay locked across steps")
        note("contours: range locked at ±\(String(format: "%.4f", extent!)) when switched on; unchanged after 30 more steps")
    }

    func presets() throws {
        var table = ["| Rotation | Step | One core ∮ | One core ∬ | Both cores ∮ | Both cores ∬ | Both ÷ one |", "|---|---|---|---|---|---|---|"]
        for pair in RotationPair.allCases {
            let (renderer, view) = lessonRenderer(.interactingVortices, adjustment: .rotation(pair))
            renderer.setLoopShown(true)
            renderer.applyLoopPreset(.bothCores)
            for target in [0, 100, 300, 600] {
                if target > 0 { step(renderer, view, target - renderer.state.stepCount) }
                spin(until: { renderer.state.loop.result.id?.step == target && renderer.state.loop.result.value?.reference != nil }, "preset readings at \(target)")
                let result = renderer.state.loop.result.value!
                let one = result.reference!, both = result.primary
                table.append("| \(pair == .same ? "Same" : "Opposite") | \(target) | \(String(format: "%.2f", one.lineIntegral)) | \(String(format: "%.2f", one.areaIntegral)) | \(String(format: "%.3f", both.lineIntegral)) | \(String(format: "%.3f", both.areaIntegral)) | \(String(format: "%.3f", both.lineIntegral / one.lineIntegral)) |")
                if target == 0 {
                    let ratio = both.lineIntegral / one.lineIntegral
                    if pair == .opposite { require(abs(ratio) < 0.01, "Opposite cores must nearly cancel at step 0 (\(ratio))") }
                    else { require(ratio > 1.1, "Same-sign cores must reinforce at step 0 (\(ratio))") }
                }
            }
        }
        table.forEach { print($0) }
    }
}
