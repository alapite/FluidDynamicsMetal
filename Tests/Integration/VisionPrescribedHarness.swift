import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionPrescribedHarness {
    static func main() throws {
        try runLabHarness(["clock": { try ($0 as! PrescribedCheck).clock() },
                           "gyre": { try ($0 as! PrescribedCheck).gyre() }],
                          make: { PrescribedCheck(device:$0,library:$1) })
    }
}

@MainActor
final class PrescribedCheck: LabCheck {
    func gyre() throws {
        for oscillating in [false,true] {
            let field = PrescribedField.gyre(oscillating:oscillating)
            for t in [0.0,2.5,7.5,13.0] {
                for i in 0...64 {
                    let x = Double(i)/64
                    for side in [0.0,1.0] {
                        let u = try field.velocity([2*side,x],t).x
                        let v = try field.velocity([2*x,side],t).y
                        require(abs(u)+abs(v)<1e-12,"normal flux")
                    }
                    let p = WorldPoint(2*x,0.34), h = 0.00001
                    let dx = try field.velocity(p+[h,0],t)-field.velocity(p-[h,0],t)
                    let dy = try field.velocity(p+[0,h],t)-field.velocity(p-[0,h],t)
                    require(abs(dx.x+dy.y)/(2*h)<1e-8,"divergence")
                    let psiY = (field.stream(p+[0,h],t)!-field.stream(p-[0,h],t)!)/(2*h)
                    let velocity = try field.velocity(p,t)
                    require(abs(psiY-velocity.x)<1e-8,"stream sign")
                }
            }
            func integrate(_ n: Int) throws -> WorldPoint {
                var p = WorldPoint(0.61,0.37), peak = 0.0
                let h = 2.0/Double(n)
                for k in 0..<n { p = try PrescribedSession2D.rk4(p,time:Double(k)*h,h:h,field:field,peak:&peak) }
                return p
            }
            let exact = try integrate(4096)
            let ratio = try simd_distance(integrate(32),exact)/simd_distance(integrate(64),exact)
            require((13...19).contains(ratio),"RK4 ratio \(ratio)")
            var run = PrescribedSession2D(field:field)
            while !run.finished { try run.advance() }
            let spread = run.points.map { abs($0.x-1) }.max()!
            require(run.time == 20 && run.exited.isEmpty && (oscillating ? spread>0.1 : spread<1e-5),"separator \(spread)")
            note("gyre oscillating \(oscillating) ratio \(ratio), spread \(spread)")
        }
    }
    func clock() throws {
        var run = PrescribedSession2D(field:.rotation)
        while !run.finished { try run.advance() }
        let final = 2*Double.pi
        require(run.time == final && run.schedule.count == 754,"exact clock")
        require(run.schedule.prefix(753).allSatisfy { $0.dt == 1.0/120 },"full intervals")
        require(abs(run.schedule.last!.dt-(final-753.0/120))<1e-12,"clipped interval")
        try run.advance()
        require(run.schedule.count == 754,"advanced past endpoint")
        for i in 0..<3 {
            let error = simd_distance(run.points[i],run.initial[i])*128
            require(error < 0.01 && !run.exited.contains(i),"rotation")
            note("rotation radius \(run.initial[i].x) error \(error) cells")
        }
        var saddle = PrescribedSession2D(field:.saddle)
        for _ in 0..<30 { try saddle.advance() }
        let area = saddle.points[0].x*saddle.points[3].y
        require(abs(area-0.0625)<1e-10,"saddle area")
        require(saddle.exited.contains(2),"open boundary")
    }
}
