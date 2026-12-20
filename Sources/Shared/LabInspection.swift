import CoreGraphics
import Foundation
import simd

// MARK: - Snapshot identity and readings

/// Identifies the solver snapshot a measurement represents.
struct LabSnapshotID: Equatable, Hashable, Sendable {
    /// Bumped for a new simulation, adjustment, reset or resize.
    let generation: UInt64
    /// Completed logical step represented by the sampled textures.
    let step: Int
    /// Bumped whenever the selected cell changes; invalidates superseded requests.
    let selection: UInt64
}

/// The four neighbours of the centred stencil, in mathematical components (+x right, +y up).
struct ProbeStencil: Equatable, Sendable {
    let left: SIMD2<Float>
    let right: SIMD2<Float>
    let bottom: SIMD2<Float>
    let top: SIMD2<Float>
    var dx: SIMD2<Float> { (right - left) / 2 }
    var dy: SIMD2<Float> { (top - bottom) / 2 }
    var divergence: Float { dx.x + dy.y }
    var shear: Float { (dx.y + dy.x) / 2 }
    var okuboWeiss: Float {
        let omega = dx.y - dy.x
        return 4 * (deviator * deviator + shear * shear) - omega * omega
    }
    var deviator: Float { (dx.x - dy.y) / 2 }
    var stretch: Float { hypot(deviator, shear) }
    var axis: Float? { stretch == 0 ? nil : atan2(shear, deviator) / 2 }
    var interval: Float {
        let rate = max(abs(divergence)/2, stretch)
        return rate > 0 ? min(32, 0.4 / rate) : 32
    }
    func radii(shape: Bool) -> SIMD2<Float> {
        if shape { return SIMD2(exp(interval * stretch), exp(-interval * stretch)) }
        return SIMD2(repeating: exp(interval * divergence / 2))
    }
}

struct ProbeReading: Equatable, Sendable {
    let id: LabSnapshotID
    /// Texture column and row, zero based. Row zero is the top of the canvas.
    let cell: SIMD2<Int32>
    /// Right/up components in solver units (cells per step).
    let velocity: SIMD2<Float>
    /// Production final curl converted to the anticlockwise-positive convention;
    /// nil when the centred stencil is unavailable at the domain edge.
    let curl: Float?
    /// Neighbour velocities used by the displayed stencil; nil at the edge.
    let stencil: ProbeStencil?
    var neighbourhood: [SIMD2<Float>] = []
    var relativePressure: Float?
    var pressureGradient: SIMD2<Float>?
    var pressureNeighbours: [Float] = []
    var stages: OperatorStages?
    var convective: SIMD2<Float>? { stencil.map { $0.dx * velocity.x + $0.dy * velocity.y } }
    var localChange: SIMD2<Float>? { stages.map { velocity - $0.previous } }
    var material: SIMD2<Float>? {
        guard let localChange, let convective else { return nil }
        return localChange + convective
    }

    var spin: Float? { curl.map { $0 / 2 } }
    var speed: Float { simd_length(velocity) }
    /// Curl recomputed independently from the returned neighbour components.
    var stencilCurl: Float? {
        stencil.map { ProbeMath.referenceCurl(left: $0.left, right: $0.right, bottom: $0.bottom, top: $0.top) }
    }
}

extension ProbeReading {
    static func number(_ f: Float) -> String { String(format: "%.5g", f) }
    static func pair(_ v: SIMD2<Float>) -> String { "(\(number(v.x)), \(number(v.y)))" }

    var operatorText: String {
        let f = Self.number, pair = Self.pair
        var lines = ["Step \(id.step) · (u,v) cells/step · y up",
                     relativePressure.map { "p − mean = \(f($0)) cells²/step²" } ?? "Pressure unavailable: no projection yet"]
        guard let s = stencil, let curl, let stencilCurl else {
            return (lines + ["Centre \(pair(velocity)). Edge: missing neighbours; move inward for centred differences."]).joined(separator: "\n")
        }
        for (row, title) in ["Top", "Middle", "Bottom"].enumerated() {
            lines.append(title + ": " + neighbourhood.dropFirst(row*3).prefix(3).map(pair).joined(separator: " "))
        }
        lines += ["Columns J (per step):",
                  "x: [\(pair(s.right)) − \(pair(s.left))]/2 = \(pair(s.dx))",
                  "y: [\(pair(s.top)) − \(pair(s.bottom))]/2 = \(pair(s.dy))",
                  "Area rate tr J = \(f(s.dx.x)) + \(f(s.dy.y)) = \(f(s.divergence))",
                  "ω = \(f(s.dx.y)) − \(f(s.dy.x)) = \(f(stencilCurl)); stored \(f(curl)) (half precision)",
                  "Strain S = [\(f(s.dx.x)), \(f(s.shear)); \(f(s.shear)), \(f(s.dy.y))] per step"]
        if let g = pressureGradient {
            lines += ["Relative p (L R T B): " + pressureNeighbours.map(f).joined(separator: " "),
                      "∇p = ((R−L)/2, (T−B)/2) = \(pair(g)) cells/step²"]
        }
        return lines.joined(separator: "\n")
    }
}

/// Shared drawing coordinates are y-up. The text directly below supplies the numeric alternative.
struct OperatorDiagram: Equatable, Sendable {
    let reading: ProbeReading?
    let glyph: Int
    var caption: String {
        guard let reading, let s = reading.stencil else { return "Centred stencil required" }
        let f = ProbeReading.number
        if glyph == 3 { return "Left: removed u* − u. Right: corrected u. Shared arrow scale. Divergence bars: before above, after below; right is positive." }
        if glyph == 2 {
            guard let g = reading.pressureGradient else { return "Unavailable: no projection yet" }
            return "Upper ∇p points uphill. Lower −∇p = \(ProbeReading.pair(-g)) cells/step of correction (unit density, one step). Equal scale; dots mean zero."
        }
        let radii = s.radii(shape: glyph == 1)
        let explanation = glyph == 0 ? "Area only: radius × exp(τ tr J/2)." :
            "Shape only: remove tr J/2 from S’s diagonal. Rates ±\(f(s.stretch))/step; area stays fixed. " +
            (s.axis == nil ? "No preferred axis." : "Major axis \(f(s.axis!)) rad.")
        return "\(explanation) Dashed: original. Exaggerated τ = \(f(s.interval)) steps; radii ×\(ProbeReading.pair(radii)). Local illustration, not a forecast."
    }

    func draw(_ c: CGContext, in rect: CGRect) {
        guard let reading, reading.neighbourhood.count == 9 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: rect.midX, y: rect.midY)
        let scale = min(rect.width / 300, rect.height / 150)
        c.scaleBy(x: scale, y: scale)
        c.setStrokeColor(CGColor(gray: 0.55, alpha: 1))
        if glyph == 3 {
            guard let t = reading.stages, let s = reading.stencil else { return }
            let removed = t.confined - reading.velocity
            let speed = max(simd_length(removed), reading.speed)
            arrow(c, -75, 24, removed, speed, 40)
            arrow(c, 75, 24, reading.velocity, speed, 40)
            let extent = max(abs(t.before), abs(s.divergence))
            c.setLineWidth(4)
            for (y, d) in [(-36, t.before), (-56, s.divergence)] {
                let w = extent > 0 ? CGFloat(d / extent)*130 : 0
                c.move(to: CGPoint(x: 0, y: CGFloat(y)))
                c.addLine(to: CGPoint(x: w, y: CGFloat(y)))
                c.strokePath()
            }
            return
        }
        let peak = reading.neighbourhood.map(simd_length).max() ?? 0
        for (i, v) in reading.neighbourhood.enumerated() {
            let x = CGFloat(i % 3 - 1)*46 - 75, y = CGFloat(1 - i/3)*46
            c.setLineWidth(i == 4 ? 3 : 1)
            c.stroke(CGRect(x: x-21, y: y-21, width: 42, height: 42))
            arrow(c, x, y, v, peak, 16)
        }
        if glyph == 2 {
            guard let g = reading.pressureGradient else { return }
            arrow(c, 75, 34, g, simd_length(g), 30)
            arrow(c, 75, -34, -g, simd_length(g), 30)
        } else if let s = reading.stencil {
            c.translateBy(x: 75, y: 0)
            c.setLineDash(phase: 0, lengths: [4, 3])
            c.strokeEllipse(in: CGRect(x: -42,y: -42,width: 84,height: 84))
            c.setLineDash(phase: 0, lengths: [])
            if glyph == 1, let angle = s.axis { c.rotate(by: CGFloat(angle)) }
            let radii = s.radii(shape: glyph == 1)
            let a = 42 * CGFloat(radii.x), b = 42 * CGFloat(radii.y)
            c.setStrokeColor(CGColor(red: 0.1, green: 0.65, blue: 0.85, alpha: 1))
            c.setLineWidth(2)
            c.strokeEllipse(in: CGRect(x: -a,y: -b,width: 2*a,height: 2*b))
        }
    }

    func arrow(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ v: SIMD2<Float>, _ peak: Float, _ radius: CGFloat) {
        guard peak > 0, simd_length(v) > 0 else { c.strokeEllipse(in: CGRect(x: x-1,y: y-1,width: 2,height: 2)); return }
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: x, y: y)
        c.rotate(by: CGFloat(atan2(v.y, v.x)))
        let r = radius * CGFloat(simd_length(v) / peak), h = min(5,r)
        c.setLineWidth(2)
        c.move(to: CGPoint(x: -r,y: 0)); c.addLine(to: CGPoint(x: r,y: 0))
        c.addLine(to: CGPoint(x: r-h,y: h)); c.move(to: CGPoint(x: r,y: 0)); c.addLine(to: CGPoint(x: r-h,y: -h))
        c.strokePath()
    }
}

/// Adaptive colour-scale extents of the sampled snapshot, in solver units.
struct ProbeStatistics: Equatable, Sendable {
    let id: LabSnapshotID
    /// Largest speed in the field (cells per step).
    let speedMaximum: Float
    /// Largest absolute curl in the field (per step).
    let curlExtent: Float
}

enum ProbeOutcome: Sendable {
    case reading(ProbeReading, ProbeStatistics)
    case failed(LabSnapshotID)
    var id: LabSnapshotID {
        switch self {
        case let .reading(reading, _): return reading.id
        case let .failed(id): return id
        }
    }
}

/// Raw GPU result. GPU ABI: matches ProbeResult in Shaders.metal (8-byte alignment).
/// Vectors are storage components: +x right, +y down. `top` is the row above (row − 1).
struct ProbeRawSample: Equatable, Sendable {
    var centre: SIMD2<Float>
    var left: SIMD2<Float>
    var right: SIMD2<Float>
    var top: SIMD2<Float>
    var bottom: SIMD2<Float>
    var curl: Float
    var speedMaximum: Float
    var curlExtent: Float
    var valid: UInt32
    var nw = SIMD2<Float>.zero, ne = SIMD2<Float>.zero, sw = SIMD2<Float>.zero, se = SIMD2<Float>.zero
    var pressureLR = SIMD2<Float>.zero, pressureTB = SIMD2<Float>.zero, pressureMean = SIMD2<Float>.zero
    var previous = SIMD2<Float>.zero, transported = SIMD2<Float>.zero, forced = SIMD2<Float>.zero
    var confined = SIMD2<Float>.zero, before = SIMD2<Float>.zero
}

// MARK: - Mathematical conventions

enum ProbeMath {
    /// Independent centred-difference reference for unit cell spacing and mathematical components.
    static func referenceCurl(left: SIMD2<Float>, right: SIMD2<Float>,
                              bottom: SIMD2<Float>, top: SIMD2<Float>) -> Float {
        ((right.y - left.y) - (top.x - bottom.x)) / 2
    }
    /// Storage uses +y down; mathematics uses +y up. Convert once at the educational boundary.
    static func mathVector(fromStorage value: SIMD2<Float>) -> SIMD2<Float> { SIMD2(value.x, -value.y) }
    /// Production curl is computed in y-down coordinates, so its sign is reversed.
    static func mathCurl(fromStorage value: Float) -> Float { -value }
    /// A centred stencil needs a neighbour on every side.
    static func hasCentredStencil(cell: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        cell.x >= 1 && cell.y >= 1 && cell.x <= grid.x - 2 && cell.y <= grid.y - 2
    }
    static func contains(cell: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        cell.x >= 0 && cell.y >= 0 && cell.x < grid.x && cell.y < grid.y
    }

    static func reading(from raw: ProbeRawSample, id: LabSnapshotID, cell: SIMD2<Int32>,
                        grid: SIMD2<Int32>, hasPressure: Bool = false) -> ProbeOutcome {
        let values = [raw.centre.x, raw.centre.y, raw.left.x, raw.left.y, raw.right.x, raw.right.y,
                      raw.top.x, raw.top.y, raw.bottom.x, raw.bottom.y, raw.curl, raw.speedMaximum, raw.curlExtent]
        guard raw.valid == 1, values.allSatisfy(\.isFinite), contains(cell: cell, grid: grid) else { return .failed(id) }
        let interior = hasCentredStencil(cell: cell, grid: grid)
        let stencil = interior ? ProbeStencil(left: mathVector(fromStorage: raw.left),
                                              right: mathVector(fromStorage: raw.right),
                                              bottom: mathVector(fromStorage: raw.bottom),
                                              top: mathVector(fromStorage: raw.top)) : nil
        var reading = ProbeReading(id: id, cell: cell, velocity: mathVector(fromStorage: raw.centre),
                                   curl: interior ? mathCurl(fromStorage: raw.curl) : nil, stencil: stencil)
        if interior {
            reading.neighbourhood = [raw.nw, raw.top, raw.ne, raw.left, raw.centre, raw.right, raw.sw, raw.bottom, raw.se]
                .map(mathVector(fromStorage:))
            guard reading.neighbourhood.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return .failed(id) }
        }
        if raw.before.y == 1 && id.step > 0 {
            guard [raw.previous, raw.transported, raw.forced, raw.confined, raw.before]
                .allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return .failed(id) }
            reading.stages = OperatorStages(previous: mathVector(fromStorage: raw.previous),
                                            transported: mathVector(fromStorage: raw.transported),
                                            forced: mathVector(fromStorage: raw.forced),
                                            confined: mathVector(fromStorage: raw.confined), before: raw.before.x)
        }
        if hasPressure && id.step > 0 {
            let mean = raw.pressureMean.y
            reading.relativePressure = raw.pressureMean.x - mean
            guard reading.relativePressure?.isFinite == true else { return .failed(id) }
            if interior {
                let lr = raw.pressureLR, tb = raw.pressureTB
                let gradient = SIMD2(lr.y - lr.x, tb.x - tb.y) / 2
                reading.pressureNeighbours = [lr.x, lr.y, tb.x, tb.y].map { $0 - mean }
                guard gradient.x.isFinite, gradient.y.isFinite, reading.pressureNeighbours.allSatisfy(\.isFinite)
                    else { return .failed(id) }
                reading.pressureGradient = gradient
            }
        }
        return .reading(reading, ProbeStatistics(id: id, speedMaximum: raw.speedMaximum, curlExtent: raw.curlExtent))
    }

    /// Text for a signed rotation, never relying on colour alone.
    static func rotationDescription(_ curl: Float?) -> String {
        guard let curl else { return "Spin unavailable at the edge" }
        if abs(curl) < 0.0005 { return "No spin" }
        return curl > 0 ? "Anticlockwise spin" : "Clockwise spin"
    }

    /// Displayed rounding: three significant figures with an explicit sign.
    static func format(_ value: Float, signed: Bool = true) -> String {
        guard value.isFinite else { return "—" }
        if value == 0 { return "0" }
        let magnitude = abs(value)
        let decimals = max(0, min(6, 2 - Int(floor(log10(Double(magnitude))))))
        let text = String(format: "%.\(decimals)f", Double(magnitude))
        if Double(text) == 0 { return "0" }
        guard signed else { return text }
        return (value < 0 ? "−" : "+") + text
    }
}

// MARK: - Pointer to cell mapping

enum LabProbeGeometry {
    /// Converts a y-down point in view points to a grid cell once (see `GridGeometry2D`). Letterbox regions and invalid
    /// geometry return nil.
    static func cell(pointYDown point: CGPoint, boundsSize: CGSize, drawableSize: CGSize,
                     viewport: LabViewport, grid: SIMD2<Int32>) -> SIMD2<Int32>? {
        GridGeometry2D(grid: grid)?.cell(viewPointYDown: point, boundsSize: boundsSize, drawableSize: drawableSize, viewport: viewport)
    }
    /// Cell centre in normalized texture coordinates (top-left origin), per axis.
    static func normalizedCentre(of cell: SIMD2<Int32>, grid: SIMD2<Int32>) -> SIMD2<Float> {
        (SIMD2<Float>(Float(cell.x), Float(cell.y)) + 0.5) / SIMD2<Float>(Float(grid.x), Float(grid.y))
    }
}

// MARK: - Verified lesson cells

enum ProbeVortex: Int, CaseIterable, Sendable {
    case left, right
    var title: String { self == .left ? "Left vortex" : "Right vortex" }
}
enum ProbeLandmark: Sendable { case core, rim }

/// Interior cells measured by Tests/Integration/test_probe_metal.py (mode `seeded-pairs`) on the
/// step-zero Two interacting vortices seeds. At each rim the speed is higher and the absolute curl
/// lower than at the matching core, after displayed rounding. Do not edit without rerunning the scan.
enum VerifiedProbeCells {
    /// Equals ExperimentRecipes.gridSize (checked by SimulationStateTests); literal keeps this file standalone.
    static let grid = SIMD2<Int32>(256, 256)
    static func cell(_ landmark: ProbeLandmark, vortex: ProbeVortex) -> SIMD2<Int32> {
        switch (landmark, vortex) {
        case (.core, .left): return SIMD2(89, 127)
        case (.rim, .left): return SIMD2(63, 127)
        case (.core, .right): return SIMD2(166, 127)
        case (.rim, .right): return SIMD2(192, 127)
        }
    }
}

// MARK: - Inspection state

enum LabScale: Equatable, Sendable {
    case auto
    case locked(Float)
    var lockedExtent: Float? { if case let .locked(value) = self { return value }; return nil }
    /// A zero field still needs a finite range; one solver unit is the fallback extent.
    static func lockExtent(capturing value: Float) -> Float {
        value.isFinite && value > 1e-5 ? value : 1
    }
}

enum LabScaleField: Sendable { case speed, curl }

enum ProbeLessonStage: Int, CaseIterable, Sendable {
    /// Ask where a tiny wheel would spin fastest.
    case predict
    /// Pin the core, then compare the rim at the same step.
    case compare
    /// Speed measures motion past a point; spin depends on differences across it.
    case explain
    /// Show the four neighbours, spacing and substitution.
    case calculation
    /// Predict the sign after reversing one vortex, then check it.
    case retry
}

enum ProbePrediction: Int, Sendable { case core, rim }
enum RotationPrediction: Int, Sendable { case clockwise, anticlockwise }

struct LabInspection: Equatable {
    private(set) var isInspecting = false
    private(set) var selection: SIMD2<Int32>?
    private(set) var selectionGeneration: UInt64 = 0
    private(set) var snapshotGeneration: UInt64 = 0
    /// Latest accepted reading B for the current selection.
    private(set) var current: ProbeReading?
    /// Pinned reading A; always from the same step as the comparison when shown.
    private(set) var pinned: ProbeReading?
    private(set) var pinRequested = false
    /// The last request for the current selection failed; no stale values are kept.
    private(set) var unavailable = false
    private(set) var statistics: ProbeStatistics?
    private(set) var speedScale: LabScale = .auto
    private(set) var curlScale: LabScale = .auto
    private(set) var vortex: ProbeVortex = .left
    private(set) var stage: ProbeLessonStage = .predict
    private(set) var prediction: ProbePrediction?
    private(set) var rotationPrediction: RotationPrediction?
    private(set) var showsCalculation = false

    var awaitingReading: Bool { selection != nil && current == nil && !unavailable }
    /// Snapshot identity a new measurement would carry at `step`.
    func snapshotID(step: Int) -> LabSnapshotID {
        LabSnapshotID(generation: snapshotGeneration, step: step, selection: selectionGeneration)
    }
    var comparisonIsSameStep: Bool {
        guard let pinned, let current else { return false }
        return pinned.id.step == current.id.step && pinned.id.generation == current.id.generation
    }

    mutating func setInspecting(_ value: Bool) {
        guard value != isInspecting else { return }
        isInspecting = value
        clearSelectionAndReadings()
        if !value {
            speedScale = .auto; curlScale = .auto; statistics = nil; showsCalculation = false
        }
    }
    /// Returns false for invalid cells; they never change the selection.
    @discardableResult mutating func select(_ cell: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        guard isInspecting, ProbeMath.contains(cell: cell, grid: grid) else { return false }
        guard cell != selection else { return true }
        selection = cell
        selectionGeneration &+= 1
        current = nil
        unavailable = false
        return true
    }
    @discardableResult mutating func move(by delta: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        guard let selection else {
            return select(SIMD2(grid.x / 2, grid.y / 2), grid: grid)
        }
        let target = SIMD2(min(max(0, selection.x + delta.x), grid.x - 1), min(max(0, selection.y + delta.y), grid.y - 1))
        return select(target, grid: grid)
    }
    mutating func setVortex(_ value: ProbeVortex) { vortex = value }
    mutating func requestPin() { pinRequested = true }
    /// Completes a pending pin only with a reading for the represented, fully drained step.
    mutating func completePinIfReady(step: Int, pendingSteps: Int) {
        guard pinRequested, pendingSteps == 0, let current, current.id.step == step,
              current.id.generation == snapshotGeneration, current.id.selection == selectionGeneration else { return }
        pinned = current
        pinRequested = false
        if stage == .predict || stage == .compare { stage = .compare }
    }
    mutating func clearPinned() { pinned = nil; pinRequested = false }
    /// Called whenever an accepted step changes the represented snapshot.
    mutating func stepAccepted() { pinned = nil }
    /// New simulation, adjustment, reset or resize: every outstanding request becomes obsolete.
    mutating func invalidateSnapshots(grid: SIMD2<Int32>?) {
        snapshotGeneration &+= 1
        current = nil; pinned = nil; pinRequested = false; unavailable = false; statistics = nil
        if let grid, let selection, !ProbeMath.contains(cell: selection, grid: grid) {
            self.selection = nil
            selectionGeneration &+= 1
        }
    }
    /// Lesson change clears readings and locks and returns the tool to its default.
    mutating func resetForModeChange() {
        self = LabInspection(snapshotGeneration: snapshotGeneration &+ 1,
                             selectionGeneration: selectionGeneration &+ 1)
    }
    private init(snapshotGeneration: UInt64, selectionGeneration: UInt64) {
        self.snapshotGeneration = snapshotGeneration
        self.selectionGeneration = selectionGeneration
    }
    init() {}

    /// Accepts only results for the live generation, current selection and a step at least as new
    /// as the displayed one. Returns whether the outcome was published.
    @discardableResult mutating func accept(_ outcome: ProbeOutcome) -> Bool {
        let id = outcome.id
        guard isInspecting, id.generation == snapshotGeneration, id.selection == selectionGeneration,
              selection != nil else { return false }
        if let current, current.id.step > id.step { return false }
        if let statistics, statistics.id.step > id.step, case .reading = outcome { return false }
        switch outcome {
        case let .reading(reading, statistics):
            guard reading.cell == selection else { return false }
            current = reading
            self.statistics = statistics
            unavailable = false
        case .failed:
            current = nil
            unavailable = true
        }
        return true
    }

    // Colour scales
    func scale(_ field: LabScaleField) -> LabScale { field == .speed ? speedScale : curlScale }
    var canLockScales: Bool { statistics != nil }
    mutating func setScale(_ field: LabScaleField, locked: Bool) {
        let value: LabScale
        if locked {
            guard let statistics else { return }
            value = .locked(LabScale.lockExtent(capturing: field == .speed ? statistics.speedMaximum : statistics.curlExtent))
        } else {
            value = .auto
        }
        if field == .speed { speedScale = value } else { curlScale = value }
    }

    // Lesson reveals
    mutating func predict(_ value: ProbePrediction) {
        prediction = value
        if stage == .predict { stage = .compare }
    }
    mutating func advanceStage() {
        switch stage {
        case .predict: stage = .compare
        case .compare: stage = .explain
        case .explain: stage = .calculation; showsCalculation = true
        case .calculation: stage = .retry
        case .retry: break
        }
    }
    mutating func setShowsCalculation(_ value: Bool) {
        showsCalculation = value
        if value, stage.rawValue < ProbeLessonStage.calculation.rawValue { stage = .calculation }
    }
    mutating func predictRotation(_ value: RotationPrediction) { rotationPrediction = value }

    private mutating func clearSelectionAndReadings() {
        if selection != nil { selectionGeneration &+= 1 }
        selection = nil; current = nil; pinned = nil; pinRequested = false; unavailable = false
    }
}

// MARK: - Lesson copy

enum ProbeLessonCopy {
    static let question = "Where would a tiny wheel spin fastest? Is that where the water moves fastest?"
    static let compare = "Choose Core, pin it as A, then choose Rim as B. Both readings come from the same paused step."
    static let explain = "Speed measures motion past a point. Spin depends on differences across it: the core turns while barely moving; the fast rim slides past with less turning."
    static let formula = "ω = ∂v/∂x − ∂u/∂y; local spin = ω/2"
    static let retry = "Choose Opposite rotation, then probe the right vortex core. Predict first: which way will its wheel turn?"
    static let wheel = "The wheel stays fixed at the selected cell. It turns at the local spin ω/2 radians per step; it is not carried by the flow."
    static let units = "Solver units: velocity in cells per step, curl and spin per step, cell spacing 1. Not SI units."
    static let unavailable = "Reading unavailable. Select the cell again."
    static let sampling = "Sampling…"
    static let edge = "Edge cell: the centred stencil needs a neighbour on every side, so curl is unavailable."
    static let inspectHelp = "Inspect replaces drawing: click or tap the canvas to choose a cell. Inspecting never adds dye or advances the simulation."

    static func readout(_ reading: ProbeReading?, label: String, unavailable: Bool = false) -> String {
        guard let reading else { return "\(label): \(unavailable ? Self.unavailable : Self.sampling)" }
        let v = reading.velocity
        var text = "\(label) · cell (\(reading.cell.x), \(reading.cell.y)) · step \(reading.id.step)\n"
        text += "Velocity (u, v) = (\(ProbeMath.format(v.x)), \(ProbeMath.format(v.y))) · speed \(ProbeMath.format(reading.speed, signed: false)) cells/step\n"
        if let curl = reading.curl, let spin = reading.spin {
            text += "Curl ω = \(ProbeMath.format(curl)) per step · spin ω/2 = \(ProbeMath.format(spin)) · \(ProbeMath.rotationDescription(curl))"
        } else {
            text += Self.edge
        }
        return text
    }

    static func calculation(_ reading: ProbeReading?) -> String {
        guard let reading, let stencil = reading.stencil, let curl = reading.curl else {
            return "Select an interior cell to see the calculation."
        }
        let f = { ProbeMath.format($0) }
        let recomputed = reading.stencilCurl ?? curl
        return """
        \(formula)
        Cell spacing Δx = Δy = 1 cell. Neighbours of (\(reading.cell.x), \(reading.cell.y)):
        right v = \(f(stencil.right.y)), left v = \(f(stencil.left.y))
        top u = \(f(stencil.top.x)), bottom u = \(f(stencil.bottom.x))
        ω ≈ [(\(f(stencil.right.y))) − (\(f(stencil.left.y)))]/2 − [(\(f(stencil.top.x))) − (\(f(stencil.bottom.x)))]/2 = \(f(recomputed))
        Solver value: \(f(curl)) per step (stored in half precision); spin ω/2 = \(f(curl / 2)).
        """
    }

    static func prompt(for stage: ProbeLessonStage) -> String {
        switch stage {
        case .predict: return question
        case .compare: return compare
        case .explain: return explain
        case .calculation: return formula
        case .retry: return retry
        }
    }
}

// MARK: - Shared panel presentation

/// Platform-neutral text and visibility for the Mac and mobile inspectors.
struct ProbePanelModel: Equatable {
    let offersInspect: Bool
    let showsTools: Bool
    let showsLessonTools: Bool
    let showsPrediction: Bool
    let showsRetry: Bool
    let canPin: Bool
    let canLockScales: Bool
    let speedLocked: Bool
    let curlLocked: Bool
    let canAdvance: Bool
    let advanceTitle: String
    let prompt: String
    let readout: String
    let compactReadout: String
    let pinnedReadout: String
    let comparison: String
    let showsCalculation: Bool
    let calculation: String
    let retryFeedback: String
    let scaleSummary: String
    let wheelNote: String

    init(state: SimulationState) {
        let lab = state.lab
        offersInspect = state.offersProbe
        showsTools = lab.isInspecting && state.offersProbe
        showsLessonTools = showsTools && state.mode == .experiment(.interactingVortices)
        showsPrediction = showsLessonTools && lab.stage == .predict
        showsRetry = showsLessonTools && lab.stage == .retry
        canPin = showsTools && lab.selection != nil && !state.resetting && !state.inactive
        canLockScales = showsTools && lab.canLockScales
        speedLocked = lab.speedScale != .auto
        curlLocked = lab.curlScale != .auto
        prompt = showsLessonTools ? ProbeLessonCopy.prompt(for: lab.stage) : ProbeLessonCopy.inspectHelp
        let selectionText: String
        if lab.selection == nil {
            selectionText = "B: choose a cell on the canvas" + (showsLessonTools ? " or press Core or Rim." : ".")
        } else {
            selectionText = ProbeLessonCopy.readout(lab.current, label: "B", unavailable: lab.unavailable)
        }
        readout = selectionText
        if let current = lab.current {
            compactReadout = "B (\(current.cell.x), \(current.cell.y)) speed \(ProbeMath.format(current.speed, signed: false)) · "
                + (current.spin.map { "spin \(ProbeMath.format($0)) · " + ProbeMath.rotationDescription(current.curl) } ?? "spin unavailable")
        } else {
            compactReadout = lab.selection == nil ? "Inspect: choose a cell" : (lab.unavailable ? ProbeLessonCopy.unavailable : ProbeLessonCopy.sampling)
        }
        if let pinned = lab.pinned {
            pinnedReadout = ProbeLessonCopy.readout(pinned, label: "A (double ring)")
        } else {
            pinnedReadout = lab.pinRequested ? "A: pinning at the represented step…" : "A: none pinned. Pin pauses and saves the current reading."
        }
        if let a = lab.pinned, let b = lab.current, lab.comparisonIsSameStep, let spinA = a.spin, let spinB = b.spin {
            let faster = b.speed > a.speed ? "B" : (a.speed > b.speed ? "A" : "neither")
            let spinsMore = abs(spinB) > abs(spinA) ? "B" : (abs(spinA) > abs(spinB) ? "A" : "neither")
            comparison = "Compared at the same step \(b.id.step): \(faster) moves faster; \(spinsMore) spins faster."
                + (faster != spinsMore && faster != "neither" && spinsMore != "neither" ? " Fast motion is not the same as spin." : "")
        } else if lab.pinned != nil, lab.current != nil, !lab.comparisonIsSameStep {
            comparison = "A and B come from different steps; pin again to compare."
        } else {
            comparison = "Pin A, then choose B to compare at the same step."
        }
        switch lab.stage {
        case .predict: canAdvance = showsLessonTools && lab.prediction != nil; advanceTitle = "Compare"
        case .compare: canAdvance = showsLessonTools && lab.comparisonIsSameStep; advanceTitle = "Why?"
        case .explain: canAdvance = showsLessonTools; advanceTitle = "Show calculation"
        case .calculation: canAdvance = showsLessonTools; advanceTitle = "Try opposite rotation"
        case .retry: canAdvance = false; advanceTitle = "Try opposite rotation"
        }
        showsCalculation = showsTools && lab.showsCalculation
        calculation = ProbeLessonCopy.calculation(lab.current) + "\n" + ProbeLessonCopy.units
        if let guess = lab.rotationPrediction {
            let predicted = guess == .anticlockwise ? "Anticlockwise" : "Clockwise"
            var text = "You predicted: \(predicted)."
            if state.adjustment == .rotation(.opposite), lab.selection == VerifiedProbeCells.cell(.core, vortex: .right),
               let curl = lab.current?.curl {
                let observed = curl > 0 ? RotationPrediction.anticlockwise : .clockwise
                text += " Observed: \(ProbeMath.rotationDescription(curl)) (ω = \(ProbeMath.format(curl)) per step). "
                    + (observed == guess ? "Your prediction matches." : "Your prediction does not match; reversing the vortex reversed the sign of ω.")
            } else {
                text += " Now choose Opposite rotation, Right vortex and Core to check."
            }
            retryFeedback = text
        } else {
            retryFeedback = "Predict first: which way will the reversed right vortex's wheel turn?"
        }
        let statistics = lab.statistics
        let stepText = statistics.map { " at step \($0.id.step)" } ?? ""
        switch state.field {
        case .velocity:
            let extent = lab.speedScale.lockedExtent ?? statistics?.speedMaximum
            scaleSummary = extent.map {
                "Speed colour scale: 0 → \(ProbeMath.format($0, signed: false)) cells/step"
                    + (lab.speedScale == .auto ? " (Auto, adapts each frame\(stepText))." : " (Locked; faster values are striped as clipped).")
            } ?? "Speed colour scale: Auto. Inspect a cell to read its range."
        case .vorticity:
            let extent = lab.curlScale.lockedExtent ?? statistics?.curlExtent
            scaleSummary = extent.map {
                "Curl colour scale: \(ProbeMath.format(-$0)) · 0 · \(ProbeMath.format($0)) per step, orange clockwise, blue anticlockwise"
                    + (lab.curlScale == .auto ? " (Auto, adapts each frame\(stepText))." : " (Locked; larger magnitudes are striped as clipped).")
            } ?? "Curl colour scale: Auto. Inspect a cell to read its range."
        case .density, .pressure:
            scaleSummary = "Scale locks apply to the Velocity and Vorticity views."
        }
        wheelNote = ProbeLessonCopy.wheel
    }
}
