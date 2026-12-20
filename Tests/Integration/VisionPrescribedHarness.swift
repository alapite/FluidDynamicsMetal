import Foundation
import MetalKit
import simd

@main @MainActor
struct VisionPrescribedHarness {
    static func main() throws {
        try runLabHarness(["clock": { try ($0 as! PrescribedCheck).clock() }],
                          make: { PrescribedCheck(device:$0,library:$1) })
    }
}

@MainActor
final class PrescribedCheck: LabCheck {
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
