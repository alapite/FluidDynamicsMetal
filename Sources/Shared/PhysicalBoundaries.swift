import Foundation

/// Correction boundary, ordered west/east/south/north. Only an outlet
/// anchors pressure. Reject unsupported combinations before GPU allocation.
struct PhysicalFaces: Equatable, Sendable {
    enum Kind { case periodic, fixed, pressureOutlet }
    let west, east, south, north: Kind
    var singular: Bool { ![west,east,south,north].contains(.pressureOutlet) }
    init?(_ s: PhysicalSetup) {
        guard (s.edge != .none) == (s.x == .prescribed && s.y == .prescribed),
              Float(s.referenceSpeed).isFinite, Float(s.referenceSpeed)>0 else { return nil }
        guard Float(s.lid).isFinite, s.lid == 0 || (s.y == .walls && s.x != .inletOutlet) else { return nil }
        switch (s.x,s.y) {
        case (.periodic,.periodic):
            west = .periodic; east = .periodic; south = .periodic; north = .periodic
        case (.periodic,.walls):
            west = .periodic; east = .periodic; south = .fixed; north = .fixed
        case (.inletOutlet,.walls):
            west = .fixed; east = .pressureOutlet; south = .fixed; north = .fixed
        case (.walls,.walls):
            west = .fixed; east = .fixed; south = .fixed; north = .fixed
        case (.prescribed,.prescribed):
            west = .fixed; east = .fixed; south = .fixed; north = .fixed
        default: return nil
        }
        if s.body != nil && east != .pressureOutlet { return nil }
    }
}

// Fluid Lab F1–F3 presets for the physical 2D solver (docs/physical-2d-contract.md). Metal-free.

enum PhysicalPresets {
    static func vortex(_ x: Double,_ y: Double,time: Double) -> SIMD2<Double> {
        let r2 = x*x+y*y
        guard r2>0 else { return .zero }
        return SIMD2(-y,x)*(-expm1(-r2/(0.2*(time+1)))/(2*Double.pi*r2))
    }
    static func oseen(_ n: Int) -> PhysicalSetup {
        // Maximum of (1−exp(−z))/sqrt(z) solves exp(z) = 1+2z.
        let peak = vortex(sqrt(0.2*1.25643120862617),0,time:0).y
        return PhysicalSetup(nx:n,ny:n,lx:8,ly:8,x:.prescribed,y:.prescribed,nu:0.05,
                             initial:.oseen,maxIterations:1000,edge:.oseen,referenceSpeed:peak)
    }
    static func cavity(_ n: Int) -> PhysicalSetup {
        PhysicalSetup(nx:n,ny:n,lx:1,ly:1,x:.walls,y:.walls,nu:0.01,lid:1,initial:.rest,maxIterations:800)
    }
    static func couette(_ n: Int, steady: Bool = false) -> PhysicalSetup {
        PhysicalSetup(nx:n,ny:n,lx:1,ly:1,x:.periodic,y:.walls,nu:0.1,lid:1,initial:steady ? .linear : .rest)
    }
    static func shear(_ n: Int, delta: Double) -> PhysicalSetup {
        PhysicalSetup(nx:n,ny:n,lx:1,ly:1,x:.periodic,y:.periodic,nu:0.001,initial:.shear(delta),integrator:.rk3,maxIterations:800)
    }
    /// Periodic Taylor–Green on [0, 2π]²: u = sin x cos y e^(−2νt), v = −cos x sin y e^(−2νt).
    static func taylorGreen(cells n: Int, nu: Double) -> PhysicalSetup {
        PhysicalSetup(nx: n, ny: n, lx: 2 * .pi, ly: 2 * .pi, x: .periodic, y: .periodic, nu: nu, initial: .taylorGreen,
                      probe: SIMD2(.pi / 2, .pi / 2))
    }

    /// Channel of height H = 1, periodic along x (square cells, 8 columns), no-slip walls at y = 0 and 1,
    /// driven by a uniform acceleration g. Steady profile u = g y(H − y)/(2ν); peak g H²/(8ν).
    static let channelHeight = 1.0, channelViscosity = 0.1, channelDrive = 0.8
    static func channel(cellsAcross n: Int, fromRest: Bool = true, nu: Double = channelViscosity, drive: Double = channelDrive) -> PhysicalSetup {
        let dy = channelHeight / Double(n), columns = 8
        return PhysicalSetup(nx: columns, ny: n, lx: Double(columns) * dy, ly: channelHeight, x: .periodic, y: .walls,
                             nu: nu, gx: drive, initial: fromRest ? .rest : .poiseuille, probe: SIMD2(0, channelHeight / 2))
    }
    /// The analytic steady channel profile at height y.
    static func poiseuille(y: Double, nu: Double = channelViscosity, drive: Double = channelDrive, height: Double = channelHeight) -> Double {
        drive * y * (height - y) / (2 * nu)
    }
    /// Start-from-rest channel profile at time t: the steady profile minus its decaying odd sine modes.
    static func channelFromRest(y: Double, t: Double, nu: Double = channelViscosity, drive: Double = channelDrive, height: Double = channelHeight) -> Double {
        var u = poiseuille(y: y, nu: nu, drive: drive, height: height)
        for n in stride(from: 1, through: 199, by: 2) {
            let k = Double(n) * .pi / height
            u -= 4 * drive / (nu * height * k * k * k) * sin(k * y) * exp(-nu * k * k * t)
        }
        return u
    }
}
