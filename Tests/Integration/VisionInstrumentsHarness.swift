import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionInstrumentsHarness {
    static func main() throws {
        try runLabHarness(["emissions": { ($0 as! InstrumentsCheck).emissions() },
                           "histories": { ($0 as! InstrumentsCheck).histories() },
                           "polygons": { try ($0 as! InstrumentsCheck).polygons() }],
                          make: { InstrumentsCheck(device: $0, library: $1) })
    }
}

@MainActor
final class InstrumentsCheck: LabCheck {
    func histories() {
        let w = 37, h = 23, count = w*h
        let simulation = FluidSimulation(width: w,height: h,metal: metal)
        let sampler = HistorySampler(metal: metal)!
        var worst = 0.0
        func check(_ value: Double, _ exact: Double) {
            let error = abs(value-exact)
            require(value.isFinite && error <= 1e-6+1e-4*abs(exact), "\(value) vs \(exact)")
            worst = max(worst,error)
        }
        for k in 0..<3 {
            let velocity: [SIMD2<Float16>] = (0..<count).map { i in
                if k == 0 { return .zero }
                if k == 1 { return SIMD2(2,-1) }
                return SIMD2(Float16(i%w)/32,Float16(i/w)/64)
            }
            let concentration = (0..<count).map { k == 2 ? Float16($0%7)/8 : Float16(k)/2 }
            let omega: Float16 = k == 2 ? 0.125 : 0
            let command = metal.newCommandBuffer()
            let blit = command.makeBlitCommandEncoder()!
            for (texture, field) in [(simulation.velocity.ping!,velocity),
                                     (simulation.density.ping!,concentration.map { SIMD2($0,0) }),
                                     (simulation.finalCurl.ping!,Array(repeating: SIMD2(omega,0),count: count))] {
                let buffer = field.withUnsafeBytes { device.makeBuffer(bytes:$0.baseAddress!,length:$0.count,options:.storageModeShared)! }
                blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: w*4, sourceBytesPerImage: count*4,
                          sourceSize: MTLSize(width:w,height:h,depth:1), to:texture,destinationSlice:0,
                          destinationLevel:0,destinationOrigin:MTLOrigin())
            }
            blit.endEncoding()
            var measured: FlowValues?
            sampler.encode(command: command,simulation: simulation,cell: .zero) { measured = $0 }
            finish(command); spin(until: { measured != nil }, "moments")
            let m = measured!, c = concentration.map(Double.init)
            let speeds = velocity.map { simd_length_squared(SIMD2<Double>($0)) }
            let total = c.reduce(0,+), mean = total/Double(count)
            check(m.energy,speeds.reduce(0,+)/2); check(m.speed,sqrt(speeds.max()!))
            check(m.dye,total); check(m.enstrophy,Double(omega*omega)*Double(count)/2)
            check(m.meanDivergence,k == 2 ? 3.0/64 : 0); check(m.maxDivergence,m.meanDivergence)
            check(m.variance,c.reduce(0) { $0+($1-mean)*($1-mean) }/Double(count))
        }
        let (r,view) = lessonRenderer(.dyeStretching)
        let before = read(r.simulation!.velocity.ping)
        r.allocationPolicy.failNextAllocationForTesting(.histories)
        r.setHistoryShown(true)
        require(r.state.history.failure && !r.state.history.recording && r.state.stepCount == 0, "refusal")
        require(before == read(r.simulation!.velocity.ping), "refusal changed velocity")
        r.setHistoryShown(true)
        step(r,view,1)
        spin(until: { r.state.history.latest?.values != nil }, "recorded")
        let initial = r.state.history.latest!.values!
        require(initial.area != nil && initial.variance > 0 && initial.uniformity == nil, "material and dye")
        r.markDyeBaseline()
        step(r,view,1)
        spin(until: { r.state.history.latest?.values != nil }, "second sample")
        let second = r.state.history.latest!.values!
        check(second.uniformity!,1-second.variance/initial.variance)
        r.draw(in:view); drainGPU()
        require(r.state.history.entries.count == 2, "redraw")
        r.historySampler!.readback.failNextCompletionForTesting = true
        step(r,view,1)
        spin(until: { r.state.history.latest?.pending == false }, "failure")
        require(r.state.history.latest?.values == nil && r.state.history.entries.count == 3, "gap")
        r.restartCurrentSimulation()
        require(r.state.history.entries.isEmpty && r.state.history.baseline == nil, "reset")
        step(r,view,600)
        spin(until: { r.historySampler!.readback.inFlightCount == 0 }, "drained")
        let all = r.state.history.entries
        require(all.map(\.id.step) == Array(1...600) && all.allSatisfy { !$0.pending && $0.values != nil }, "complete history: \(all.filter { $0.values == nil }.count) gaps")
        r.setHistoryShown(false)
        require(r.historySampler == nil, "retained history")
        note("600 accepted samples; maximum fixture error \(worst)")
    }
    func polygons() throws {
        let measurement = try CirculationMeasurement(metal: metal)
        let stats = device.makeBuffer(length: 16, options: .storageModeShared)!
        let output = device.makeBuffer(length: CirculationMeasurement.polygonGroups*16, options: .storageModeShared)!
        let a = 1.0/64
        let rotation = texture(field { x,y in a*SIMD2(128-y,x-128) })
        let translation = texture(field { _,_ in SIMD2(2,-1) })
        let curl = texture(Array(repeating: SIMD2(-Float(2*a),0), count: n*n))
        let zero = texture(Array(repeating: .zero, count: n*n))
        func measure(_ polygon: PolygonLoop, _ v: MTLTexture, _ w: MTLTexture, _ resolution: LoopResolution) -> CirculationReading {
            let command = metal.newCommandBuffer()
            measurement.encodePolygon(command: command, velocity: v, curl: w, statistics: stats,
                                      polygon: polygon, resolution: resolution, to: output, offset: 0)
            finish(command)
            let bytes = Array(UnsafeRawBufferPointer(start: output.contents(), count: output.length))
            return CirculationMeasurement.polygonReading(bytes, circle: LoopPreset.oneCore.circle, resolution: resolution)![0]
        }
        typealias P = SIMD2<Float>
        let square = [P(70,80),P(150,80),P(150,144),P(70,144)]
        let shapes: [([P],Double)] = [(square,5120),(Array(square.reversed()),5120),
                                      ([P(70,80),P(150,80),P(70,144)],2560),
                                      ([P(70,80),P(150,80),P(150,144),P(110,112),P(70,144)],3840)]
        for (points,area) in shapes {
            var loop = PolygonLoop()
            for p in points { loop.edit(.add(p), in: .lesson) }
            loop.edit(.close, in: .lesson)
            require(loop.closed && loop.area == area, "orientation \(loop)")
            let rest = measure(loop,translation,zero,.medium)
            require(abs(rest.lineIntegral)<1e-4 && rest.areaIntegral==0, "translation")
            for quality in LoopResolution.allCases {
                let r = measure(loop,rotation,curl,quality)
                let exact = 2*a*area
                require(abs(r.lineIntegral/exact-1)<0.01 && abs(r.areaIntegral/exact-1)<0.01, "rotation \(r)")
                note("\(quality) expected \(exact) line \(r.lineIntegral) curl \(r.areaIntegral)")
            }
        }
        let (r,_) = lessonRenderer(.interactingVortices, adjustment: .rotation(.opposite))
        r.setLoopShown(true); r.setPolygon(true); r.editPolygon(.rectangle)
        spin(until: { r.state.loop.result.value != nil }, "polygon")
        let reading = r.state.loop.result.value!.primary
        require(abs(reading.lineIntegral)<0.01 && abs(reading.areaIntegral)<0.01, "cancellation \(reading)")
        note("vortex cancellation \(reading.lineIntegral), \(reading.areaIntegral)")
    }
    func emissions() {
        let tracer = SeedTracer(metal: metal)!
        let seed = SIMD2<Float>(0.5,0.5)
        let reset = metal.newCommandBuffer()
        tracer.encodeReset(command: reset, seed: seed, step: 0)
        let ring = Streakline(metal: metal, seed: seed, command: reset)!
        tracer.streak = ring
        finish(reset)
        func release(_ v: SIMD2<Float>, _ count: Int) -> [SIMD2<Float>] {
            let velocity = texture(Array(repeating: v, count: n*n))
            let command = metal.newCommandBuffer()
            for _ in 0..<count { tracer.encodeAdvance(command: command, velocity: velocity) }
            finish(command)
            let p = readBuffer(ring.positions, as: SIMD2<Float>.self, count: 1024)
            return (0..<ring.count).map { p[(Int(ring.order.x)+$0)%1024] * Float(n) }
        }
        let straight = release(SIMD2(1,0), 32)
        let trail = readBuffer(tracer.history, as: SIMD2<Float>.self, count: 33)
        require(straight.count == 33, "one per step plus seed")
        for i in 0...32 {
            require(simd_distance(straight[i], trail[32-i]*256) < 0.1 && abs(straight[i].y-128) < 0.1, "translation")
        }
        let turn = release(SIMD2(0,1), 16)
        require(turn.first == SIMD2(160,144) && turn[32] == SIMD2(128,144) && turn.last == SIMD2(128,128), "turn")
        require(release(SIMD2(8,0),20).first == SIMD2(repeating: -256), "exit")
        let restart = metal.newCommandBuffer()
        tracer.encodeReset(command: restart, seed: seed, step: 68)
        finish(restart)
        require(ring.count == 1, "reset")
        let wrapped = release(SIMD2(1.0/16,0),1024)
        require(wrapped.count == 1024 && ring.next == 1 && wrapped.last == SIMD2(128,128), "wrap")
        for i in 0..<1024 { require(abs(wrapped[i].x-128-Float(1023-i)/16) < 0.1, "chronology") }
        let (r, view) = lessonRenderer(.advection)
        let fluid = read(r.simulation!.velocity.ping)
        r.allocationPolicy.failNextAllocationForTesting(.streakline)
        r.setStreakShown(true)
        require(r.state.paths.streakFailure && r.state.stepCount == 0 && read(r.simulation!.velocity.ping) == fluid, "failure")
        r.setStreakShown(true)
        let actual = r.simulation!.seedTracer!.streak!
        r.draw(in: view); drainGPU()
        require(actual.count == 1, "redraw")
        r.setStreakShown(false); step(r,view,1)
        require(actual.count == 2, "hidden")
        r.setStreakShown(true)
        require(r.placeSeed(SIMD2(100,120)) && actual.count == 1 && r.state.stepCount == 1, "reseed")
        note("1025 releases, translation, turn, exit, pause, refusal and reseed")
    }
}
