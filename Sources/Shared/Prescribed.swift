import Foundation
import simd

typealias WorldPoint = SIMD2<Double>

enum PrescribedField: Equatable, Sendable {
    case rotation, saddle, translation, gyre(oscillating: Bool)
    var gyre: Bool { if case .gyre = self { return true }; return false }
    var origin: WorldPoint { gyre ? .zero : .init(repeating:-1) }
    var size: WorldPoint { [2,gyre ? 1 : 2] }
    var end: Double { gyre ? 20 : 2 * .pi }
    static let presets: [Self] = [.rotation,.saddle,.translation,.gyre(oscillating:false),.gyre(oscillating:true)]
    func gyrePhase(_ p: WorldPoint, _ t: Double) -> WorldPoint {
        let b = self == .gyre(oscillating:true) ? 0.25*sin(.pi*t/5) : 0
        return [p.x+b*p.x*(p.x-2),1+2*b*(p.x-1)]
    }
    /// V4 uses (ψ_y,−ψ_x), the negative of the conventional gyre streamfunction.
    func stream(_ p: WorldPoint, _ t: Double) -> Double? {
        switch self {
        case .rotation: return -simd_length_squared(p)/2
        case .saddle: return p.x*p.y
        case .translation: return p.y/4
        case .gyre: return -0.1*sin(.pi*gyrePhase(p,t).x)*sin(.pi*p.y)
        }
    }
    var speedBound: Double { 1 }
    func velocity(_ p: WorldPoint, _ t: Double) throws -> WorldPoint {
        switch self {
        case .rotation: return [-p.y,p.x]
        case .saddle: return [p.x,-p.y]
        case .translation: return [0.25,0]
        case .gyre:
            let phase = gyrePhase(p,t), a = 0.1*Double.pi
            return [-a*sin(.pi*phase.x)*cos(.pi*p.y),a*cos(.pi*phase.x)*phase.y*sin(.pi*p.y)]
        }
    }
    func contains(_ p: WorldPoint) -> Bool {
        all(p .>= origin) && all(p .<= origin+size)
    }
    func centre(_ x: Int, _ y: Int) -> WorldPoint {
        origin + (WorldPoint(Double(x),Double(y))+0.5)/128
    }
    func gradient(_ p: WorldPoint, _ t: Double) throws -> simd_double2x2 {
        let h = 1.0/128, x = WorldPoint(h,0), y = WorldPoint(0,h)
        let dx = try velocity(p+x,t)-velocity(p-x,t)
        let dy = try velocity(p+y,t)-velocity(p-y,t)
        return .init(dx/(2*h),dy/(2*h))
    }
}

struct PrescribedFailure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

struct PrescribedInterval: Sendable {
    let start, dt: Double
    let count: Int
    var h: Double { dt/Double(count) }
}

/// World coordinates are y-up. The expression clock and all RK stages stay
/// in Double. Tentative trajectories never escape a rejected subdivision.
struct PrescribedSession2D {
    let field: PrescribedField
    let initial: [WorldPoint]
    private(set) var points: [WorldPoint]
    private(set) var exited = Set<Int>()
    private(set) var time = 0.0
    private(set) var schedule: [PrescribedInterval] = []
    var finished: Bool { time == field.end }
    init(field: PrescribedField) {
        self.field = field
        if field.gyre {
            initial = (1...63).map { WorldPoint(1,Double($0)/64) }
        } else {
            initial = [[0.25,0],[0.5,0],[0.9,0],[0,0.25]] + (0...32).map { WorldPoint(0.3,Double($0-16)/64) }
        }
        points = initial
    }

    static func rk4(_ p: WorldPoint, time: Double, h: Double,
                    field: PrescribedField, peak: inout Double) throws -> WorldPoint {
        let a = try field.velocity(p,time)
        let b = try field.velocity(p+a*(h/2),time+h/2)
        let c = try field.velocity(p+b*(h/2),time+h/2)
        let d = try field.velocity(p+c*h,time+h)
        for v in [a,b,c,d] { peak = max(peak,abs(v.x),abs(v.y)) }
        return p + (a+d+(b+c)*2)*(h/6)
    }

    mutating func advance(to target: Double? = nil) throws {
        let stop = min(field.end,target ?? field.end)
        guard time < stop else { return }
        let remaining = stop-time, dt = min(1.0/120,remaining)
        var count = max(1,Int(ceil(field.speedBound*256*dt)))
        while count <= 64 {
            let interval = PrescribedInterval(start:time,dt:dt,count:count)
            var trial = points, lost = exited, peak = 0.0
            for j in 0..<count {
                let t = time+Double(j)*interval.h
                for i in trial.indices where !lost.contains(i) {
                    let q = try Self.rk4(trial[i],time:t,h:interval.h,field:field,peak:&peak)
                    if field.contains(q) { trial[i] = q } else { lost.insert(i) }
                }
            }
            if peak*interval.h > 0.5/128 { count *= 2; continue }
            points = trial; exited = lost
            schedule.append(interval)
            time = dt == remaining ? stop : time+dt
            return
        }
        throw PrescribedFailure("Excessive stage speed at t=\(time) P; reduce the velocity.")
    }
}
