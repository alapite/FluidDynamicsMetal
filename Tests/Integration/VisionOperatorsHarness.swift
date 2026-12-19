import Foundation
import MetalKit

@main @MainActor
struct VisionOperatorsHarness {
    static func main() throws {
        try runLabHarness(["stencils": { try ($0 as! OperatorCheck).stencils() },
                           "steps": { ($0 as! OperatorCheck).steps() }],
                          make: { OperatorCheck(device: $0, library: $1) })
    }
}

@MainActor
final class OperatorCheck: LabCheck {
    private var largestError = [String: Double]()

    func steps() {
        // Compare the two batched blits to independent full stage snapshots, including a force.
        let sim = FluidSimulation(width: n, height: n, metal: metal)
        let trace = ProjectionTrace(metal: metal, width: n, height: n)!
        let local = OperatorTrace(device: device)!
        let command = metal.newCommandBuffer()
        sim.encodeReset(command: command, mode: .freePlay, adjustment: nil)
        local.begin(id: .init(generation: 1, step: 1, selection: 0), cell: SIMD2(104,122))
        sim.encodeStep(command: command, tuning: .lesson,
                       contacts: [FluidContact(position: SIMD2(105,121), impulse: SIMD2(3,-2))],
                       step: 0, trace: trace, local: local)
        finish(command)
        let copied = read(local.texture)
        let stages: [ProjectionSnapshot] = [.start, .transportedVelocity, .forced, .confined, .divergence]
        for (i, stage) in stages.enumerated() {
            require(copied[i] == read(trace.textures[stage]!)[122*n+104], "stage \(stage)")
        }
        require(copied[1] != copied[2], "nonzero input")
        let star = read(trace.textures[.confined]!)
        let k = 122*n+104
        let dx = Double(star[k+1].x) - Double(star[k-1].x)
        let dy = Double(star[k+n].y) - Double(star[k-n].y)
        check(copied[4].x, (dx+dy)/2, half: true)
        let (r, view) = lessonRenderer(.dyeStretching)
        let (control, baseline) = lessonRenderer(.dyeStretching)
        r.setInspecting(true)
        let cell = SIMD2<Int32>(104, 122), index = 122*n + 104
        require(r.selectProbeCell(cell), "selection")
        spin(until: { r.state.lab.current != nil }, "initial reading")
        require(r.state.lab.current?.relativePressure == nil && r.state.lab.current?.material == nil, "no projection")
        r.allocationPolicy.failNextAllocationForTesting(.operatorTrace)
        r.setMagnifying(true)
        r.predictOperator(1)
        require(r.state.traceUnavailable && r.operatorTrace == nil && r.state.stepCount == 0, "one-shot failure")
        require(LabPanelModel(state: r.state).sections.flatMap(\.items).contains {
            if case .text("vision.operators.result", let text, _) = $0 { return text.contains("Unavailable") }
            return false
        }, "show failure")
        require(read(r.simulation!.velocity.ping) == read(control.simulation!.velocity.ping), "failure changed fluid")
        step(r,view,1)
        step(control,baseline,1)
        require(!r.state.traceUnavailable && r.operatorTrace != nil && r.state.stepCount == 1, "retry")
        require(read(r.simulation!.velocity.ping) == read(control.simulation!.velocity.ping), "failure changed fluid")
        var sizes = [Int]()
        for i in 2...21 {
            r.setMagnifying(true)
            let previous = autoreleasepool { read(r.simulation!.velocity.ping)[index] }
            step(r,view,1)
            spin(until: { r.state.lab.current?.id.step == i }, "step \(i)")
            let reading = r.state.lab.current!
            guard let t = reading.stages, let g = reading.pressureGradient else { fatalError("missing stages") }
            require(!r.state.traceUnavailable && t.previous == SIMD2(previous.x,-previous.y), "previous")
            require(reading.velocity == SIMD2<Float>(SIMD2<Float16>(t.confined - g)), "half-rounded correction")
            let stored = autoreleasepool { read(r.simulation!.divergence.ping)[index].x }
            require(t.before == stored, "pre-divergence")
            let field = autoreleasepool { read(r.simulation!.velocity.ping) }
            let vx = (Double(field[index-1].y) - Double(field[index+1].y))/2
            let uy = (Double(field[index-n].x) - Double(field[index+n].x))/2
            let ux = (Double(field[index+1].x) - Double(field[index-1].x))/2
            let vy = (Double(field[index+n].y) - Double(field[index-n].y))/2
            check(reading.curl!, vx-uy, half: true)
            check(reading.stencil!.divergence, ux+vy)
            let x = Double(field[index].x), y = -Double(field[index].y)
            check(reading.material!.x, x - Double(previous.x) + ux*x + uy*y)
            check(reading.material!.y, y + Double(previous.y) + vx*x + vy*y)
            for term in OperatorTerm.allCases { require(!term.describe(reading).contains("Need"), "missing term") }
            r.setMagnifying(false)
            drainGPU()
            require(r.operatorTrace == nil, "retained trace")
            sizes.append(device.currentAllocatedSize)
        }
        require(sizes.last! - sizes[1] <= 1 << 20, "cycle growth \(sizes)")
        step(control,baseline,20)
        require(read(r.simulation!.velocity.ping) == read(control.simulation!.velocity.ping), "changed fluid")
        require(r.selectProbeCell(.init(105,122)), "reselect")
        spin(until: { r.state.lab.current?.cell.x == 105 }, "reselection")
        require(r.state.lab.current?.material == nil, "stale acceleration")
        var lab = PhysicalLab()
        lab.choose(.channel)
        let physical = PhysicalLabSession(metal: metal, lab: lab)!
        let reset = metal.newCommandBuffer()
        physical.encodeReset(command: reset); finish(reset)
        let advance = metal.newCommandBuffer()
        physical.encodeSteps(command: advance, count: 2); finish(advance)
        let setup = physical.setup, u = physical.solver.faceValues().u.map(Double.init)
        let j = setup.nx/2
        let expected = setup.nu * (u[j+setup.nx+1] - 3*u[j]) / (setup.dy * setup.dy)
        let viscous = physical.sample().faceViscosity!
        check(viscous.x, expected); check(viscous.y, 0)
        require(expected < 0, "wall opposes flow")
        note("20 trace cycles, growth \(sizes.last! - sizes[1]) B; wall \(viscous) vs \(expected)")
        note("Maximum absolute component errors: \(largestError)")
    }
    func check(_ value: Float, _ reference: Double, half: Bool = false) {
        let ulp = half ? Double(Float16(reference).ulp) : Double(Float(reference).ulp)
        let error = abs(Double(value) - reference)
        require(value.isFinite && reference.isFinite && error <= 1e-5 + 2 * ulp, "\(value) vs \(reference)")
        let key = half ? "Float16" : "Float32"
        largestError[key] = max(largestError[key, default: 0], error)
    }

    func stencils() throws {
        let sampler = try ProbeSampler(metal: metal)
        let a = 1.0 / 64
        let stats = device.makeBuffer(length: 16, options: .storageModeShared)!
        stats.contents().storeBytes(of: SIMD4<Float>(7, 4, 1, 1), as: SIMD4<Float>.self)
        for (w,h) in [(256,256), (320,180), (181,319)] {
            func texture<T>(_ data: [T], _ format: MTLPixelFormat) -> MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
                d.storageMode = .shared
                let t = device.makeTexture(descriptor: d)!
                data.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0,
                                                 withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
                return t
            }
            for k in 0..<6 {
                var u = [SIMD2<Float16>](), p = [Float]()
                for j in 0..<h {
                    for i in 0..<w {
                        let x = Double(i) + 0.5 - Double(w)/2, y = Double(h)/2 - Double(j) - 0.5
                        let v: SIMD2<Double>
                        switch k {
                        case 1: v = SIMD2(2,-1)
                        case 2: v = a * SIMD2(-y,x)
                        case 3: v = a * SIMD2(x,-y)
                        case 4: v = a * SIMD2(x,y)
                        case 5: v = SIMD2(3,-2)
                        default: v = .zero
                        }
                        let stored = SIMD2(Float16(v.x), -Float16(v.y))
                        require(SIMD2(Double(stored.x), -Double(stored.y)) == v, "lossless")
                        u.append(stored); p.append(Float(3*x - 2*y + 7))
                    }
                }
                let i = w/3, j = h/4, index = j*w+i
                let curl = k == 2 ? 2*a : 0
                let command = metal.newCommandBuffer()
                let request = ProbeRequest(id: .init(generation: 1, step: 1, selection: 0),
                                           cell: .init(Int32(i),Int32(j)), grid: .init(Int32(w),Int32(h)))
                var outcome: ProbeOutcome?
                sampler.encode(request, command: command, velocity: texture(u,.rg16Float),
                               curl: texture(Array(repeating: SIMD2(-Float16(curl),0), count: w*h),.rg16Float),
                               pressure: texture(p,.r32Float), statistics: stats) { outcome = $0 }
                finish(command)
                spin(until: { outcome != nil }, "probe")
                guard case let .reading(r, _) = outcome, let s = r.stencil else { fatalError("missing probe") }
                for (v, offset) in zip(r.neighbourhood, [-w-1,-w,-w+1,-1,0,1,w-1,w,w+1]) {
                    let source = u[index+offset]
                    require(v == SIMD2(Float(source.x), -Float(source.y)), "copied velocity")
                }
                require(r.neighbourhood.count == 9 && r.relativePressure == p[index]-7 && r.curl == Float(curl), "copy")
                check(r.pressureGradient!.x, 3); check(r.pressureGradient!.y, -2)
                check(s.divergence, k == 4 ? 2*a : 0)
                check(r.stencilCurl!, curl); check(r.spin!, curl/2)
                check(s.dx.x, [3,4].contains(k) ? a : 0); check(s.dy.y, k == 3 ? -a : (k == 4 ? a : 0))
                check(s.dx.y, curl/2); check(s.dy.x, -curl/2)
                var paired = r
                paired.stages = OperatorStages(previous: k == 5 ? SIMD2(2,-1) : r.velocity,
                                               transported: .zero, forced: .zero, confined: .zero, before: 0)
                let x = Double(i)+0.5-Double(w)/2, y = Double(h)/2-Double(j)-0.5
                if k == 2 {
                    check(paired.material!.x, -a*a*x); check(paired.material!.y, -a*a*y)
                }
                if k == 5 { require(paired.material == SIMD2(1,-1), "unsteady translation") }
                check(s.stretch, k == 3 ? a : 0)
                require((s.axis != nil) == (k == 3), "isotropy")
                let ellipse = s.radii(shape: true)
                check(ellipse.x * ellipse.y, 1)
                check(ellipse.x, k == 3 ? exp(0.4) : 1)
                check(ellipse.y, k == 3 ? exp(-0.4) : 1)
                check(s.radii(shape: false).x, k == 4 ? exp(0.4) : 1)
                require(s.interval * max(abs(s.divergence)/2, s.stretch) <= 0.4, "interval")
            }
        }
        note("18 affine cases")
        note("Maximum absolute component errors: \(largestError)")
    }
}
