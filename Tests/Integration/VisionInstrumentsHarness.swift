import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionInstrumentsHarness {
    static func main() throws {
        try runLabHarness(["emissions": { ($0 as! InstrumentsCheck).emissions() },
                           "polygons": { try ($0 as! InstrumentsCheck).polygons() }],
                          make: { InstrumentsCheck(device: $0, library: $1) })
    }
}

@MainActor
final class InstrumentsCheck: LabCheck {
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
