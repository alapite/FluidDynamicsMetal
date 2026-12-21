import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionPhysicalHarness {
    static func main() throws {
        try runLabHarness([
            "operators": { try ($0 as! PhysicalChecks).operators() },
            "shear": { ($0 as! PhysicalChecks).shear() },
            "shearReference": { ($0 as! PhysicalChecks).reference() },
            "shearLong": { ($0 as! PhysicalChecks).shear(long:true) },
            "couette": { try ($0 as! PhysicalChecks).couette() },
            "couetteLong": { try ($0 as! PhysicalChecks).couette(long:true) },
            "cavity": { try ($0 as! PhysicalChecks).cavity() },
            "cavityLong": { try ($0 as! PhysicalChecks).cavity(long:true) },
            "cavityHistory": { try ($0 as! PhysicalChecks).cavity(long:true, historicalTrend:false) },
            "oseen": { ($0 as! PhysicalChecks).oseen() },
            "oseenLong": { ($0 as! PhysicalChecks).oseen(long:true) },
            "pilot": { ($0 as! PhysicalChecks).pilot() },
            "sessions": { ($0 as! PhysicalChecks).sessions() },
        ],make:{ PhysicalChecks(device:$0,library:$1) })
    }
}

@MainActor
final class PhysicalChecks: LabCheck {
    func sessions() {
        let view = MTKView(frame:CGRect(x:0,y:0,width:320,height:180),device:device)
        let renderer = Renderer(metalView:view,metal:metal)
        renderer.enqueueTap(at:.init(120,80),in:view)
        renderer.setGridShown(true); renderer.setTrailShown(true)
        renderer.draw(in:view)
        let sim = renderer.simulation!
        func snapshot() -> [[UInt8]] {
            drainGPU()
            let fields = [sim.velocity.ping!,sim.density.ping!,sim.finalCurl.ping!,sim.pressure.ping!]
            let buffers = [sim.particles.positions,sim.particles.history,sim.materialGrid!.nodes,sim.seedTracer!.history,sim.seedTracer!.state]
            return fields.map { read($0).withUnsafeBytes { Array($0) } } + buffers.map { readBuffer($0,as:UInt8.self,count:$0.length) }
        }
        let before = snapshot()
        for experiment in [PhysicalExperiment.shear,.couette,.oseen,.cavity] {
            renderer.setPhysicalShown(true)
            renderer.choosePhysicalExperiment(experiment)
            renderer.predictPhysical(experiment.supportedPrediction)
            renderer.setPhysicalRunning(true)
            let start = Date()
            while !renderer.state.physical.finished {
                autoreleasepool {
                    renderer.draw(in:view)
                    drainGPU()
                    RunLoop.main.run(until:Date(timeIntervalSinceNow:0.001))
                }
                require(Date().timeIntervalSince(start)<400 && renderer.state.physical.latest?.halt == nil,"session stalled \(experiment)")
            }
            let lab = renderer.state.physical
            let last = lab.latest!
            require(last.time == lab.endTime && last.unconverged == 0 && lab.trace.count == PhysicalLab.historyLimit+1,"endpoint")
            let plot = LabPanelModel.physicalPlot(lab)
            let expected = experiment == .shear ? lab.trace.map(\.transverse) : last.profile
            require(!expected.isEmpty && plot.series.first?.values.compactMap { $0 } == expected,"trace")
            if experiment == .cavity {
                let session = renderer.physicalSession!
                let fields = session.solver.faceValues()
                require(last.steps == 18040 && last.time == 22 && last.divergenceRMS<1e-4,"qualified cavity endpoint")
                require(last.profile == (0..<128).map { Double(fields.u[$0*129+64]) } &&
                        last.verticalVelocity == (0..<128).map { Double(fields.v[64*128+$0]) } &&
                        plot.series[1].values.compactMap { $0 } == last.verticalVelocity,"native cavity profiles")
                require(last.vortexCentre.map { simd_length($0-SIMD2(0.615773,0.737330))<0.002 } == true,"vortex")
                require(PhysicalCopy.feedback(lab).contains("Consistent with the run"),"prediction")
                if let path = ProcessInfo.processInfo.environment["CAVITY_SESSION_OUTPUT"] {
                    let data = (fields.u+fields.v).withUnsafeBytes { Data($0) }
                    do { try data.write(to:URL(fileURLWithPath:path)) }
                    catch { require(false,"cavity export \(error)") }
                }
                note("cavity GPU seconds \(last.wallSeconds) allocated \(session.solver.allocatedBytes) centre \(last.vortexCentre!)")
            }
            note("\(experiment) t=\(last.time) steps=\(last.steps) peak=\(expected.max()!) seconds=\(Date().timeIntervalSince(start))")
            renderer.setPhysicalShown(false)
            require(renderer.physicalSession == nil && renderer.simulation === sim && snapshot() == before,"Free Play changed")
        }
        var sizes: [Int] = []
        for _ in 0..<20 {
            weak var owner: PhysicalLabSession?
            autoreleasepool {
                renderer.setPhysicalShown(true)
                renderer.choosePhysicalExperiment(.cavity)
                renderer.draw(in:view)
                owner = renderer.physicalSession
                require(owner != nil,"missing physical session")
                drainGPU()
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.005))
                renderer.setPhysicalShown(false)
            }
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.005))
            require(owner == nil,"physical session retained")
            sizes.append(device.currentAllocatedSize)
        }
        let growth = sizes.last!-sizes[1]
        require(growth<=1<<20 && snapshot() == before,"physical allocation growth \(sizes)")
        note("20 cycles growth \(growth) B")
    }
    func pilot() {
        var ref = shearCPU(512)
        let start = Date()
        for _ in 0..<5 { ref.step(dt:ref.stableStep(courant:0.2,diffusion:0.2)) }
        note("CPU 512: 5 steps t=\(ref.time) projected seconds to 0.5 = \(Date().timeIntervalSince(start)*0.5/ref.time)")
        for (label,setup,end) in [("Couette",PhysicalPresets.couette(64),8.0),("cavity",PhysicalPresets.cavity(128),100),
                                  ("shear",PhysicalPresets.shear(256,delta:0.05),1),("oseen",PhysicalPresets.oseen(256),1)] {
            let sim = make(setup,to:end)
            let cmd = metal.newCommandBuffer(), start = Date()
            sim.encodeStep(command:cmd,count:16); finish(cmd)
            let dt = Date().timeIntervalSince(start)
            note("\(label) \(setup.nx) 16 steps t=\(sim.state.time) seconds=\(dt) steps/s=\(16/dt) estimate=\(end*dt/Double(sim.state.time)) peak=\(sim.solver.peak) unconverged=\(sim.solver.unconverged) div=\(sim.latest.divergenceRMS)")
            require(sim.state.step == 16 && sim.solver.unconverged == 0 && sim.latest.divergenceRMS<1e-4,"pilot failed: \(label)")
        }
    }
    func oseen(long: Bool = false) {
        var prior = Array(repeating:Double.infinity,count:3)
        for n in long ? [64,128,256] : [64] {
            let sim = make(PhysicalPresets.oseen(n),to:1)
            let h = 8.0/Double(n)
            for (index,t) in (long ? [0.0,0.5,1] : [0,0.01]).enumerated() {
                if t>0 { run(sim,to:t) }
                let (u,v) = sim.faceValues()
                func centre(_ i: Int,_ j: Int) -> SIMD2<Double> {
                    let a = j*(n+1)+i, b = j*n+i
                    return SIMD2(Double(u[a])+Double(u[a+1]),Double(v[b])+Double(v[b+n]))/2
                }
                var sq = 0.0, norm = 0.0, peak = 0.0
                for j in 1..<n-1 { for i in 1..<n-1 {
                    let x = (Double(i)+0.5)*h-4, y = (Double(j)+0.5)*h-4
                    let radius = hypot(x,y)
                    if radius>2 { continue }
                    let exact = -expm1(-radius*radius/(0.2*(1+t)))/(2*Double.pi*radius)
                    let tangent = simd_dot(centre(i,j),SIMD2(-y,x))/radius
                    let curl = (centre(i+1,j).y-centre(i-1,j).y-centre(i,j+1).x+centre(i,j-1).x)/(2*h)
                    peak = max(peak,curl)
                    sq += (tangent-exact)*(tangent-exact); norm += exact*exact
                } }
                let velocityError = sqrt(sq/norm), curlError = abs(peak*0.2*Double.pi*(1+t)-1)
                note("Oseen \(n) t=\(t) L2=\(velocityError) peak=\(peak) curlError=\(curlError) flux=\(sim.state.flux) div=\(sim.latest.divergenceRMS) CG=\(sim.solver.peak)")
                require(velocityError<prior[index] && sim.latest.divergenceRMS<1e-4 && sim.state.halted == 0 && sim.solver.unconverged == 0,"vortex refinement")
                prior[index] = velocityError
                if n == 256 { require(velocityError<0.03 && curlError<0.05,"isolated vortex error") }
                for j in 0..<n {
                    let y = (Double(j)+0.5)*h-4, r2 = 16+y*y
                    let exact = y*expm1(-r2/(0.2*(t+1)))/(2*Double.pi*r2)
                    require(abs(Double(u[j*(n+1)])-exact)<1e-7 && abs(Double(v[j])+exact)<1e-7,"boundary sample")
                }
            }
        }
    }
    func cavity(long: Bool = false, historicalTrend: Bool = true) throws {
        var errors: [SIMD2<Double>] = []
        for n in long ? [32,64,128] : [16,128] {
            var setup = PhysicalPresets.cavity(n)
            setup.lid = 0
            let rest = make(setup,to:0.001); run(rest,to:0.001)
            require(rest.latest.energy == 0,"closed rest")
            setup.lid = 1
            let sim = make(setup,to:100)
            let ghost = try ghosts(sim)
            require(ghost[0].y == 0 && ghost.dropFirst().allSatisfy { $0.y == 2 },"lid corners")
            var last = [Float](), consecutive = 0
            let start = Date()
            for t in 1...(long ? 100 : 1) {
                run(sim,to:long ? Double(t) : 0.01,chunk:long ? 64 : 4)
                let (u,v) = sim.faceValues()
                for i in 0..<n {
                    require(abs(u[i*(n+1)])<1e-5 && abs(u[i*(n+1)+n])<1e-5 &&
                            abs(v[i])<1e-5 && abs(v[n*n+i])<1e-5,"wall flux")
                }
                let g = try ghosts(sim)
                for j in 1..<n {
                    require(g[j].z == -v[j*n] && g[j].w == -v[j*n+n-1],"side reflection")
                }
                let current = u+v
                require(current.allSatisfy(\.isFinite) && sim.latest.divergenceRMS<1e-4,"cavity divergence")
                if !last.isEmpty {
                    var square = 0.0, norm = 0.0
                    for k in current.indices {
                        let x = Double(current[k]), d = x-Double(last[k])
                        square += d*d; norm += x*x
                    }
                    let change = sqrt(square)/max(sqrt(norm),1e-12)
                    consecutive = change<1e-5 ? consecutive+1 : 0
                    note("cavity \(n) t \(t) change \(change) div \(sim.latest.divergenceRMS)")
                }
                last = current
                if consecutive == 3 { break }
            }
            note("cavity \(n) t \(sim.state.time) steps \(sim.state.step) seconds \(Date().timeIntervalSince(start)) peak \(sim.solver.peak) div \(sim.latest.divergenceRMS)")
            guard long else { continue }
            require(consecutive == 3,"cavity not steady")
            let (u,v) = sim.faceValues()
            func compare(_ coords: [Double],_ reference: [Double],_ name: String,_ value: (Int)->Float) -> Double {
                var square = 0.0, maximum = 0.0
                for (x,exact) in zip(coords,reference) {
                    let cell = x*Double(n)-0.5, j = Int(floor(cell)), fraction = cell-Double(j)
                    let measured = (1-fraction)*Double(value(j))+fraction*Double(value(j+1))
                    let e = measured-exact
                    note(String(format:"%d %@ %.4f %.5f %.9f %+.9f %.9f",n,name,x,exact,measured,e,abs(e)))
                    square += e*e; maximum = max(maximum,abs(e))
                }
                let rms = sqrt(square/Double(coords.count))
                note("\(n) \(name) maximum \(maximum) RMS \(rms)")
                return rms
            }
            let a = compare([0.0625,0.1719,0.2813,0.4531,0.5000,0.6172,0.7344,0.8516,0.9766],
                            [-0.04192,-0.10150,-0.15662,-0.21090,-0.20581,-0.13641,0.00332,0.23151,0.84123],"u") { u[$0*(n+1)+n/2] }
            let b = compare([0.0625,0.1563,0.2266,0.5000,0.8047,0.8594,0.9063,0.9531],
                            [0.09233,0.16077,0.17507,0.05454,-0.24533,-0.22445,-0.16914,-0.08864],"v") { v[n*n/2+$0] }
            errors.append([a,b])
        }
        if long {
            let improved = all(errors[2] .< errors[0])
            note("Ghia 32 to 128 both improved: \(improved)")
            require(max(errors[2].x,errors[2].y)<0.03,"Ghia absolute RMS")
            if historicalTrend { require(improved,"Ghia refinement") }
        }
    }
    func ghosts(_ sim: PhysicalFluid2D) throws -> [SIMD4<Float>] {
        let n = min(sim.setup.nx,sim.setup.ny)
        let buf = device.makeBuffer(length:n*16,options:.storageModeShared)!
        let cmd = metal.newCommandBuffer(), e = cmd.makeComputeCommandEncoder()!
        e.setComputePipelineState(try metal.createComputePipeline(computeFunctionName:"physicalGhosts"))
        for (i,b) in [sim.params,sim.solid,sim.u,sim.v,buf].enumerated() { e.setBuffer(b,offset:0,index:i) }
        e.dispatchThreads(.init(width:n,height:1,depth:1),threadsPerThreadgroup:.init(width:16,height:1,depth:1))
        e.endEncoding(); finish(cmd)
        return readBuffer(buf,as:SIMD4<Float>.self,count:n)
    }
    func couette(long: Bool = false) throws {
        var errors: [Double] = []
        for n in long ? [16,32,64] : [16] {
            for steady in [false,true] {
                let sim = make(PhysicalPresets.couette(n,steady:steady),to:8)
                let g = try ghosts(sim), initial = sim.faceValues()
                for i in 0..<n {
                    let top = initial.u[(n-1)*(n+1)+i]
                    require(g[i].x == -initial.u[i] && g[i].y+top == 2,"no-slip ghost/advective average")
                }
                for t in long ? [1.0,8.0] : [0.01] {
                    run(sim,to:t)
                    let (u,v) = sim.faceValues()
                    var sq = 0.0, norm = 0.0
                    for j in 0..<n {
                        let y = (Double(j)+0.5)/Double(n)
                        var exact = y
                        if !steady && t<8 {
                            for k in 1...64 {
                                let a = Double(k)*Double.pi
                                exact += (k%2 == 0 ? 2 : -2)*sin(a*y)*exp(-0.1*a*a*t)/a
                            }
                        }
                        let diff = Double(u[j*(n+1)])-exact
                        sq += diff*diff; norm += exact*exact
                    }
                    let error = sqrt(sq/norm)
                    require(v.allSatisfy { abs($0)<1e-5 } && sim.latest.divergenceRMS<1e-5,"crossflow")
                    require(steady ? error<1e-6 : u[(n-1)*(n+1)]>0,"wall diffusion")
                    if !steady && t == 1 { errors.append(error) }
                    if t == 8 && n == 64 { require(error<0.01,"final profile") }
                    note("Couette \(n) steadyStart=\(steady) t=\(t) L2=\(error) div=\(sim.latest.divergenceRMS) steps=\(sim.state.step)")
                }
            }
        }
        if long { require(errors[2]<errors[1] && errors[1]<errors[0],"transient refinement") }
    }
    func shearCPU(_ n: Int) -> PeriodicReference2D {
        var ref = PeriodicReference2D(n:n,length:1,nu:0.001,integrator:.rk3)
        for j in 0..<n { for i in 0..<n {
            let x = (Double(i)+0.5)/Double(n), y = (Double(j)+0.5)/Double(n)
            ref.u[j*n+i] = tanh(30*(0.25-abs(y-0.5)))
            ref.v[j*n+i] = 0.05*sin(2*Double.pi*x)
        } }
        ref.fft = PeriodicFFT(n:n,dx:ref.dx,dy:ref.dy)
        return ref
    }
    func reference() {
        var ref = shearCPU(512)
        for t in [0.25,0.5] {
            ref.run(to:t,courant:0.2,diffusion:0.2)
            let e = ref.v.reduce(0) { $0+$1*$1 }*0.5*ref.dx*ref.dy
            require(e.isFinite && e>0 && ref.divergenceRMS<1e-9,"reference")
            note("reference \(t) \(e) steps \(ref.steps) div \(ref.divergenceRMS)")
        }
    }
    func shear(long: Bool = false) {
        var a = shearCPU(16), b = a
        b.fft = nil
        for i in a.u.indices { a.u[i] += 0.2*sin(Double(i)); b.u[i] = a.u[i] }
        let p = a.project(a.u,a.v), q = b.project(b.u,b.v)
        let diff = zip(p.0+p.1,q.0+q.1).map { abs($0-$1) }.max()!
        require(diff<1e-11,"FFT projection \(diff)")
        note("FFT projection infinity error \(diff)")
        let expected = (ProcessInfo.processInfo.environment["SHEAR_REFERENCE"] ?? "").split(separator:",").compactMap { Double($0) }
        if long { require(expected.count == 2,"missing 512 reference") }
        for n in long ? [64,128,256] : [16,64] {
            for delta in [0.0,0.05] {
                let sim = make(PhysicalPresets.shear(n,delta:delta),to:1)
                let initial = sim.latest.energy
                let ref = shearCPU(n), faces = sim.faceValues()
                for j in 0..<n { for i in 0..<n {
                    let k = j*n+i
                    require(abs(Double(faces.u[j*(n+1)+i])-ref.u[k])<1e-6 &&
                            abs(Double(faces.v[k])-(delta == 0 ? 0 : ref.v[k]))<1e-6,"MAC initial")
                } }
                var grew = false
                for (index,t) in (long ? [0.25,0.5,1.0] : [0.01]).enumerated() {
                    run(sim,to:t)
                    let values = sim.faceValues().v.prefix(n*n)
                    let e = values.reduce(0.0) { $0+Double($1)*Double($1) }/(2*Double(n*n))
                    require(abs(e-Double(sim.latest.inletFlux))<1e-6,"GPU transverse trace differs from unique faces")
                    if delta == 0 { require(sqrt(2*e)<1e-5,"crossflow") }
                    else if t<1 { grew = grew || e>delta*delta/4 }
                    let error = long && delta>0 && index<2 ? abs(e/expected[index]-1) : nil
                    if n == 256, let error { require(error<0.05,"256 shear error \(error)") }
                    note("shear \(n) δ \(delta) t \(t) Ev \(e) error \(error.map(String.init(describing:)) ?? "—") div \(sim.latest.divergenceRMS) peak CG \(sim.solver.peak)")
                }
                if long && delta>0 { require(grew,"no growth") }
                require(sim.state.step<sim.historyCapacity,"history wrap")
                for k in 0...Int(sim.state.step) {
                    let r = sim.record(step:k)
                    require(r.energy<=initial*1.01 && r.divergenceRMS<1e-4 && r.unconverged == 0,"energy/divergence")
                }
            }
        }
    }
    func make(_ setup: PhysicalSetup, to time: Double) -> PhysicalFluid2D {
        let sim = PhysicalFluid2D(metal:metal,setup:setup)!
        let cmd = metal.newCommandBuffer()
        sim.encodeReset(command:cmd,endTime:time); finish(cmd)
        return sim
    }

    func run(_ sim: PhysicalFluid2D, to time: Double, chunk: Int = 32) {
        // Only change the endpoint between completed command buffers.
        let params = sim.params.contents().assumingMemoryBound(to:PhysicalParams.self)
        params.pointee.endTime = Float(time); params.pointee.finished = 0
        while sim.state.time < Float(time) {
            let old = sim.state.time, cmd = metal.newCommandBuffer()
            sim.encodeStep(command:cmd,count:chunk); finish(cmd)
            require(sim.state.halted == 0 && sim.state.time > old,"\(sim.haltDescription ?? "stalled") t=\(old)")
            require(sim.solver.unconverged == 0,"CG cap at \(sim.state.time), peak \(sim.solver.peak)")
            require(sim.latest.energy.isFinite && sim.latest.divergenceRMS.isFinite,"invalid fields")
        }
        require(sim.state.time == Float(time),"missed endpoint")
    }

    /// Independent basis construction: gradient on native faces followed by
    /// a cell divergence. No production stencil coefficients used here.
    func basis(_ s: PhysicalSetup, column: Int) -> [Double] {
        let w = s.nx, h = s.ny
        func p(_ i: Int,_ j: Int) -> Double { j*w+i == column ? 1 : 0 }
        func x(_ i: Int,_ j: Int) -> Double {
            if i == 0 || i == w {
                if s.x == .periodic { return (p(0,j)-p(w-1,j))/s.dx }
                if s.x == .inletOutlet && i == w { return -2*p(w-1,j)/s.dx }
                return 0
            }
            return (p(i,j)-p(i-1,j))/s.dx
        }
        func y(_ i: Int,_ j: Int) -> Double {
            if j == 0 || j == h { return s.y == .periodic ? (p(i,0)-p(i,h-1))/s.dy : 0 }
            return (p(i,j)-p(i,j-1))/s.dy
        }
        return (0..<w*h).map { k in
            let i = k%w, j = k/w
            return (x(i,j)-x(i+1,j))/s.dx+(y(i,j)-y(i,j+1))/s.dy
        }
    }

    func stages(_ sim: PhysicalFluid2D, end: Double) throws -> [[[Float]]] {
        let copy = try metal.createComputePipeline(computeFunctionName:"physicalSnapshot")
        let buffers = (0..<4).map { _ in [sim.u,sim.v].map { device.makeBuffer(length:$0.length,options:.storageModeShared)! } }
        sim.captureProjection = { e,slot,u,v in
            e.setComputePipelineState(copy)
            for (a,b) in zip([u,v],buffers[slot]) {
                e.setBuffer(a,offset:0,index:0); e.setBuffer(b,offset:0,index:1)
                e.dispatchThreads(.init(width:a.length/4,height:1,depth:1),threadsPerThreadgroup:.init(width:64,height:1,depth:1))
            }
        }
        let cmd = metal.newCommandBuffer()
        sim.encodeReset(command:cmd,endTime:end)
        sim.encodeStep(command:cmd); finish(cmd)
        sim.captureProjection = nil
        return buffers.prefix(sim.setup.integrator == .rk2 ? 3 : 4).map { pair in
            pair.map { Array(UnsafeBufferPointer(start:$0.contents().assumingMemoryBound(to:Float.self),count:$0.length/4)) }
        }
    }
    func check(_ s: PhysicalSetup) throws {
        let w = s.nx, h = s.ny, n = w*h
        let sim = PhysicalFluid2D(metal:metal,setup:s)!
        let snapshots = try stages(sim,end:0.001)
        require(sim.solver.solves == snapshots.count && sim.solver.unconverged == 0,"projection count")
        let matrix = (0..<n).map { basis(s,column:$0) }
        for k in 0..<n {
            let row = sim.operatorCells.contents()+48*k
            let c = row.load(as:SIMD4<Float>.self), index = row.load(fromByteOffset:16,as:SIMD4<Int32>.self)
            var actual = [Double](repeating:0,count:n)
            actual[k] = Double(row.load(fromByteOffset:32,as:Float.self))
            for d in 0..<4 {
                actual[k] += Double(c[d]); actual[Int(index[d])] -= Double(c[d])
            }
            for j in 0..<n {
                require(abs(actual[j]-matrix[j][k])<1e-4 && matrix[j][k] == matrix[k][j],"matrix \(k),\(j)")
            }
            let expected = s.x == .inletOutlet && k%w == w-1 ? 2/(s.dx*s.dx) : 0
            require(abs(actual.reduce(0,+)-expected)<1e-4,"constant mode")
        }
        for (slot,pair) in snapshots.enumerated() {
            let stageTime = slot == 0 ? 0.0 : slot == 2 && s.integrator == .rk3 ? 0.0005 : 0.001
            func u(_ i: Int,_ j: Int) -> Double { Double(pair[0][j*(w+1)+(s.x == .periodic ? i%w : i)]) }
            func v(_ i: Int,_ j: Int) -> Double { Double(pair[1][(s.y == .periodic ? j%h : j)*w+i]) }
            var flux = 0.0, integral = 0.0, square = 0.0
            for j in 0..<h {
                if s.x == .prescribed {
                    for i in 0...w { require(abs(u(i,j)-(0.5+stageTime))<2e-6,"stage u \(slot)") }
                }
                if s.x == .walls { require(u(0,j) == 0 && u(w,j) == 0,"closed sides") }
                flux += (u(w,j)-u(0,j))*s.dy
                if s.x == .inletOutlet {
                    let y = (Double(j)+0.5)/Double(h)
                    require(abs(u(0,j)-6*s.inletMean*y*(1-y))<1e-6,"inlet")
                }
                for i in 0..<w {
                    let div = (u(i+1,j)-u(i,j))/s.dx+(v(i,j+1)-v(i,j))/s.dy
                    integral += div*s.dx*s.dy; square += div*div
                }
            }
            for i in 0..<w {
                if s.y == .prescribed {
                    for j in 0...h { require(abs(v(i,j)-(-0.25+2*stageTime))<2e-6,"stage v \(slot)") }
                }
                flux += (v(i,h)-v(i,0))*s.dx
                if s.y == .walls { require(v(i,0) == 0 && v(i,h) == 0,"wall normal") }
            }
            require(abs(flux-integral)<1e-8 && sqrt(square/Double(n))<1e-4,"stage \(slot) flux or divergence")
            if s.x != .inletOutlet {
                let p = sim.phi.contents().assumingMemoryBound(to:Float.self)
                let mean = (0..<n).reduce(0.0) { $0+Double(p[slot*n+$1]) }/Double(n)
                require(abs(mean)<1e-6,"gauge \(mean)")
            }
        }
    }
    func operators() throws {
        require(MemoryLayout<PhysicalParams>.stride == 128 && MemoryLayout<PhysicalParams>.offset(of:\.edge) == 112 &&
                MemoryLayout<PhysicalRecord>.stride == 64,"ABI")
        for (x,y) in [(4,5),(8,8)] {
            var s = PhysicalSetup(nx:x,ny:y,lx:1,ly:1,x:.periodic,y:.periodic,nu:0.1,initial:.taylorGreen)
            for scheme in [PhysicalSetup.Integrator.rk2,.rk3] {
                s.integrator = scheme; s.x = .periodic; s.y = .periodic; s.initial = .taylorGreen
                try check(s)
                s.y = .walls; s.initial = .rest; s.gx = 0.8
                try check(s)
                s.lid = 1; try check(s); s.lid = 0
                s.x = .walls; s.lid = 1; try check(s); s.lid = 0
                var edge = PhysicalSetup(nx:x,ny:y,lx:1,ly:1,x:.prescribed,y:.prescribed,nu:0.1,initial:.translation,integrator:scheme,edge:.translation)
                try check(edge)
                let sim = make(edge,to:0.123)
                run(sim,to:0.123)
                let ghost = try ghosts(sim)
                require(sim.state.flux == 0 && sim.state.absoluteFlux>0 && abs(ghost[0].y-0.623)<1e-5 &&
                        abs(ghost[0].w+0.004)<1e-5,"time-dependent ghosts")
                edge.edge = .unbalanced
                let invalid = make(edge,to:1)
                require(invalid.state.haltReason == 3 && invalid.solver.solves == 0 && abs(invalid.state.flux+1)<1e-6 &&
                        invalid.haltDescription?.contains("flux") == true,"incompatible flux erased")
                s.x = .inletOutlet; s.inletMean = 0.1; s.initial = .inletProfile(perturbation:0)
                try check(s)
            }
            s.y = .periodic
            require(PhysicalFluid2D(metal:metal,setup:s) == nil,"invalid axis combination")
        }
        note("basis matrices, reset and projected stages")
    }
}
