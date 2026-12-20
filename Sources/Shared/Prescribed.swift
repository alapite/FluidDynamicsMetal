import Foundation
import simd

typealias WorldPoint = SIMD2<Double>

struct PrescribedLab: Equatable, Sendable {
    var shows = false, running = false, follow = false, refined = false, halfStep = false
    var contours = true
    var layer = 0
    var field = PrescribedField.rotation
    var u = "-y", v = "x"
    var message = ""
    var roots: [CriticalPoint] = []
    var rootStatus = "Pending"
    var time = 0.0, elapsed = 0.0
    var reversing = false, finished = false
    var reading = "", errorText = ""
    var samples: [ObserverSample] = []
    var legend: String {
        ["Speed 0…1 units/P","Curl ±3 /P","Okubo–Weiss ±8 /P²","Dye 0…1 · original in white"][layer]
    }
    mutating func refresh(_ run: PrescribedSession2D) {
        let f = PhysicalFormat.number
        time = run.time; reversing = run.reverseIndex != nil; elapsed = run.reverseElapsed
        finished = run.finished
        if finished { running = false }
        let index = run.observer
        let q = follow ? run.points[index] : run.initial[index]
        let point = "(\(f(q.x)), \(f(q.y)))"
        if follow && run.exited.contains(index) {
            reading = "Parcel stopped at open boundary."
        } else if let velocity = try? field.velocity(q,time), let j = try? field.gradient(q,time) {
            let dx = j.columns.0, dy = j.columns.1
            reading = "\(follow ? "Parcel" : "Fixed") \(point) · velocity (\(f(velocity.x)), \(f(velocity.y))) units/P · divergence \(f(dx.x+dy.y))/P · curl \(f(dx.y-dy.x))/P"
        }
        if !run.exited.isEmpty { reading += " · \(run.exited.count) stopped: open boundary." }
        if field.gyre {
            let spread = run.points.map { abs($0.x-1) }.max() ?? 0
            reading += " · max |x−1| \(f(spread)) units"
        }
        let stride = max(1,run.history.count/120)
        samples = Swift.stride(from:0,to:run.history.count,by:stride).map { run.history[$0] }
        if let last = run.history.last, samples.last != last { samples.append(last) }
    }
}

enum PrescribedField: Equatable, Sendable {
    case rotation, saddle, translation, gyre(oscillating: Bool)
    case custom(VelocityExpression,VelocityExpression)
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
        case .custom: return nil
        case .rotation: return -simd_length_squared(p)/2
        case .saddle: return p.x*p.y
        case .translation: return p.y/4
        case .gyre: return -0.1*sin(.pi*gyrePhase(p,t).x)*sin(.pi*p.y)
        }
    }
    var speedBound: Double {
        if case let .custom(u,v) = self { return max(u.bound,v.bound) }
        return 1
    }
    func velocity(_ p: WorldPoint, _ t: Double) throws -> WorldPoint {
        switch self {
        case let .custom(u,v): return try [u.evaluate(p,t),v.evaluate(p,t)]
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

struct ObserverSample: Equatable, Sendable {
    let time: Double
    let point, local, convective, difference: WorldPoint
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
    private(set) var reverseIndex: Int?
    private(set) var history: [ObserverSample] = []
    private(set) var reverseElapsed = 0.0
    private let limit: Double
    private var clockCorrection = 0.0
    var finished: Bool { reverseIndex.map { $0 == 0 } ?? (time == field.end) }
    var observer: Int { field.gyre ? 31 : 1 }
    var rms: Double? {
        let alive = points.indices.filter { !exited.contains($0) }
        guard !alive.isEmpty else { return nil }
        return sqrt(alive.reduce(0) { $0+simd_distance_squared(points[$1],initial[$1]) }/Double(alive.count))
    }
    init(field: PrescribedField, halfStep: Bool = false) {
        self.field = field
        limit = halfStep ? 1.0/240 : 1.0/120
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

    mutating func reverse() {
        guard reverseIndex == nil, !schedule.isEmpty else { return }
        reverseIndex = schedule.count
        history.removeAll(keepingCapacity:true)
    }

    /// Signed h evaluates each stage at t_end − s; the stored interval
    /// supplies the exact endpoints, even for a clipped final interval.
    @discardableResult mutating func advance(to target: Double? = nil) throws -> PrescribedInterval? {
        let stop = min(field.end,target ?? field.end)
        let backward = reverseIndex != nil
        guard backward ? reverseIndex != 0 : time < stop else { return nil }
        let saved = reverseIndex.map { schedule[$0-1] }
        let remaining = stop-time, dt = saved.map { -$0.dt } ?? min(limit,remaining)
        var count = saved?.count ?? max(1,Int(ceil(field.speedBound*256*dt)))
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
            if peak*abs(interval.h) > 0.5/128 {
                if backward { throw PrescribedFailure("Return stage exceeds the saved displacement limit") }
                count *= 2; continue
            }
            let increment = dt-clockCorrection
            let next = saved?.start ?? (dt == remaining ? stop : min(stop,time+increment))
            if !lost.contains(observer) {
                let p = points[observer], q = trial[observer], mid = (time+next)/2
                let m = (p+q)/2
                let local = try (field.velocity(m,next)-field.velocity(m,time))/dt
                let convective = try field.gradient(m,mid)*field.velocity(m,mid)
                let difference = try (field.velocity(q,next)-field.velocity(p,time))/dt
                history.append(.init(time:backward ? reverseElapsed-dt : next,point:q,
                                     local:local,convective:convective,difference:difference))
            }
            points = trial; exited = lost
            if backward { reverseIndex! -= 1; reverseElapsed -= dt }
            else {
                clockCorrection = next == stop ? 0 : (next-time)-increment
                schedule.append(interval)
            }
            time = next
            return interval
        }
        throw PrescribedFailure("Excessive stage speed at t=\(time) P; reduce the velocity.")
    }
}
