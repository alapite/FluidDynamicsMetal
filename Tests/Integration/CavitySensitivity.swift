import Foundation
import MetalKit

@main @MainActor
struct CavitySensitivity {
    static func main() throws {
        let modes = ["baseline","half","quarter","rk3","loose","tight","strict","cold"]
        var runs: [String:(LabCheck) throws -> Void] = [:]
        for n in [32,64,128,256,512] {
            runs["grid\(n)"] = { ($0 as! CavityCheck).study("grid",n) }
            runs["pilot\(n)"] = { ($0 as! CavityCheck).study("pilot",n) }
        }
        for mode in modes {
            runs[mode] = { check in
                for n in [32,64,128] { (check as! CavityCheck).study(mode,n) }
            }
        }
        try runLabHarness(runs,make:{ CavityCheck(device:$0,library:$1) })
    }
}

@MainActor
final class CavityCheck: LabCheck {
    func study(_ mode: String,_ n: Int) {
        var s = PhysicalPresets.cavity(n)
        switch mode {
        case "half": s.courant = 0.2; s.diffusion = 0.2
        case "quarter": s.courant = 0.1; s.diffusion = 0.1
        case "rk3": s.integrator = .rk3
        case "loose": s.tolerance = 1e-5
        case "tight": s.tolerance = 5e-7
        case "strict": s.tolerance = 1e-7
        case "baseline","cold","grid","pilot": break
        default: preconditionFailure()
        }
        let sim = PhysicalFluid2D(metal:metal,setup:s)!
        let start = Date(), reset = metal.newCommandBuffer()
        sim.encodeReset(command:reset,endTime:100); finish(reset)
        if mode == "pilot" {
            let cmd = metal.newCommandBuffer()
            sim.encodeStep(command:cmd,count:32); finish(cmd)
            note("pilot \(n) elapsed \(Date().timeIntervalSince(start)) time \(sim.state.time) peak \(sim.solver.peak) failed \(sim.solver.unconverged) div \(sim.latest.divergenceRMS)")
            return
        }
        var previous = [Float](), consecutive = 0
        let inputs = sim.projectionInputs
        var peakDiv: Float = 0
        for t in 1...(mode == "baseline" ? 60 : 22) {
            let params = sim.params.contents().assumingMemoryBound(to:PhysicalParams.self)
            params.pointee.endTime = Float(t); params.pointee.finished = 0
            while sim.state.time < Float(t) {
                let old = sim.state.step
                autoreleasepool {
                    let cmd = metal.newCommandBuffer()
                    if mode == "cold" {
                        // Slots are distinct per stage. Clear all before each full step.
                        let blit = cmd.makeBlitCommandEncoder()!
                        blit.fill(buffer:inputs.potential,range:0..<inputs.potential.length,value:0)
                        blit.endEncoding()
                        sim.encodeStep(command:cmd)
                    } else { sim.encodeStep(command:cmd,count:64) }
                    finish(cmd)
                }
                require(sim.state.step>old && sim.state.halted == 0 && sim.solver.unconverged == 0,
                        "\(mode) \(n) t=\(sim.state.time) failed solves=\(sim.solver.unconverged)")
                for k in Int(old)..<Int(sim.state.step) {
                    let record = sim.record(step:k+1)
                    require(record.energy.isFinite && record.divergenceRMS.isFinite,"nonfinite")
                    peakDiv = max(peakDiv,record.divergenceRMS)
                }
            }
            if mode == "grid" {
                let faces = sim.faceValues()
                let current = faces.u+faces.v
                require(current.allSatisfy(\.isFinite),"nonfinite field")
                for i in 0..<n {
                    let row = i*(n+1)
                    require(abs(faces.u[row])<1e-5 && abs(faces.u[row+n])<1e-5 &&
                            abs(faces.v[i])<1e-5 && abs(faces.v[n*n+i])<1e-5,"wall normal")
                }
                if !previous.isEmpty {
                    var diff = 0.0, norm = 0.0
                    for k in current.indices {
                        let x = Double(current[k]), d = x-Double(previous[k])
                        diff += d*d; norm += x*x
                    }
                    let change = sqrt(diff)/max(sqrt(norm),1e-12)
                    consecutive = change<1e-5 ? consecutive+1 : 0
                    note("grid \(n) t \(t) change \(change) steps \(sim.state.step) seconds \(Date().timeIntervalSince(start))")
                }
                previous = current
                if t == 22 {
                    require(consecutive>=3 && peakDiv<1e-4,"not qualified at common time")
                    let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["CAVITY_OUTPUT"]!)
                    let bytes = current.withUnsafeBytes { Data($0) }
                    do { try bytes.write(to:root.appendingPathComponent("\(n).bin"),options:.atomic) }
                    catch { require(false,"field export \(error)") }
                }
            }
            guard [22,30,40,60].contains(t) else { continue }
            require(sim.state.time == Float(t),"missed checkpoint")
            let (u,v) = sim.faceValues()
            let rhs = inputs.rhs.contents().assumingMemoryBound(to:Float.self)
            let slot = s.integrator == .rk2 ? 2 : 3
            let phi = inputs.potential.contents().assumingMemoryBound(to:Float.self)+slot*n*n
            var residual = 0.0, divergence = 0.0
            for j in 0..<n { for i in 0..<n {
                let k = j*n+i, a = k+j
                let div = (Double(u[a+1])-Double(u[a])+Double(v[k+n])-Double(v[k]))*Double(n)
                divergence += div*div
                // Independent closed Neumann stencil, retaining Float inputs in Double.
                let centre = Double(phi[k])
                var lap = 0.0
                if i>0 { lap += Double(phi[k-1])-centre }
                if j>0 { lap += Double(phi[k-n])-centre }
                if i<n-1 { lap += Double(phi[k+1])-centre }
                if j<n-1 { lap += Double(phi[k+n])-centre }
                let r = Double(rhs[k])+Double(n*n)*lap
                residual += r*r
            } }
            func profile(_ coordinates: [Double],_ face: (Int)->Float) -> [Double] {
                coordinates.map { x in
                    let p = x*Double(n)-0.5, k = Int(p)
                    return Double(face(k))+(p-Double(k))*(Double(face(k+1))-Double(face(k)))
                }
            }
            let x = profile([0.0625,0.1719,0.2813,0.4531,0.5,0.6172,0.7344,0.8516,0.9766]) { u[$0*(n+1)+n/2] }
            let y = profile([0.0625,0.1563,0.2266,0.5,0.8047,0.8594,0.9063,0.9531]) { v[n*n/2+$0] }
            let scale = Double(n)
            note("sample \(n) \(t) \(sim.state.step) \(sqrt(Double(sim.solver.rr))/scale) \(sqrt(residual)/scale) \(sqrt(divergence)/scale) \(peakDiv) \(sim.solver.peak) \(Date().timeIntervalSince(start))")
            note("u \(x)")
            note("v \(y)")
        }
    }
}
