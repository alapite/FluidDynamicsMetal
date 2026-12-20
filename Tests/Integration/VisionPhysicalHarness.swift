import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionPhysicalHarness {
    static func main() throws {
        try runLabHarness([
            "operators": { try ($0 as! PhysicalChecks).operators() },
        ],make:{ PhysicalChecks(device:$0,library:$1) })
    }
}

@MainActor
final class PhysicalChecks: LabCheck {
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
            func u(_ i: Int,_ j: Int) -> Double { Double(pair[0][j*(w+1)+(s.x == .periodic ? i%w : i)]) }
            func v(_ i: Int,_ j: Int) -> Double { Double(pair[1][(s.y == .periodic ? j%h : j)*w+i]) }
            var flux = 0.0, integral = 0.0, square = 0.0
            for j in 0..<h {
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
        require(MemoryLayout<PhysicalParams>.stride == 112 && MemoryLayout<PhysicalRecord>.stride == 64,"ABI")
        for (x,y) in [(4,5),(8,8)] {
            var s = PhysicalSetup(nx:x,ny:y,lx:1,ly:1,x:.periodic,y:.periodic,nu:0.1,initial:.taylorGreen)
            for scheme in [PhysicalSetup.Integrator.rk2,.rk3] {
                s.integrator = scheme; s.x = .periodic; s.y = .periodic; s.initial = .taylorGreen
                try check(s)
                s.y = .walls; s.initial = .rest; s.gx = 0.8
                try check(s)
                s.x = .inletOutlet; s.inletMean = 0.1; s.initial = .inletProfile(perturbation:0)
                try check(s)
            }
            s.y = .periodic
            require(PhysicalFluid2D(metal:metal,setup:s) == nil,"invalid axis combination")
        }
        note("basis matrices, reset and projected stages")
    }
}
