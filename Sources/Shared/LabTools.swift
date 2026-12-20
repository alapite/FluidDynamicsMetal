import Foundation
import simd

// Fluid Lab releases 2 and 3: pure state, math and copy for the material grid, paths and the
// circulation loop. No Metal here, so the state harnesses can compile this file alone.
//
// Coordinates: "grid units" are continuous texture-cell coordinates with a top-left origin and y
// down, so texel (c, r) covers [c, c + 1) × [r, r + 1). Mathematics uses y up; convert once with
// `LabGridGeometry.math(_:)`. Cell spacing is one.

// MARK: - Shared geometry and result slots

enum LabGridGeometry {
    /// Continuous grid point under a y-down view point, or nil in a letterbox region (see `GridGeometry2D`).
    static func gridPoint(pointYDown point: CGPoint, boundsSize: CGSize, drawableSize: CGSize,
                          viewport: LabViewport, grid: SIMD2<Int32>) -> SIMD2<Float>? {
        GridGeometry2D(grid: grid)?.gridPoint(viewPointYDown: point, boundsSize: boundsSize, drawableSize: drawableSize, viewport: viewport)
    }
    /// y-down grid units → y-up mathematical coordinates with the same origin row flipped.
    static func math(_ p: SIMD2<Double>, gridHeight: Double) -> SIMD2<Double> { SIMD2(p.x, gridHeight - p.y) }
}

/// The latest accepted value of one tool, tagged with the snapshot it represents.
struct LabResultSlot<Value: Equatable & Sendable>: Equatable, Sendable {
    private(set) var selection: UInt64 = 0
    private(set) var id: LabSnapshotID?
    private(set) var value: Value?
    private(set) var unavailable = false

    /// A new selection supersedes in-flight requests and clears the stale value.
    mutating func bumpSelection() { selection &+= 1; id = nil; value = nil; unavailable = false }
    mutating func clear() { id = nil; value = nil; unavailable = false }
    /// Accepts only the current generation and selection, never an older step. A nil value is a
    /// failed or unavailable measurement: stale output is cleared and disclosed.
    @discardableResult
    mutating func accept(_ value: Value?, id: LabSnapshotID, generation: UInt64) -> Bool {
        guard id.generation == generation, id.selection == selection else { return false }
        if let current = self.id, current.step > id.step { return false }
        self.id = id; self.value = value; unavailable = value == nil
        return true
    }
}

// MARK: - Single-scene diagnostics

enum HistoryMetric: Int, CaseIterable, Sendable {
    case energy, enstrophy, dye, speed, meanDivergence, maxDivergence, area, uniformity
    var title: String {
        ["Energy", "Enstrophy", "Total dye", "Peak speed", "Mean |div|", "Peak |div|", "Cell area ratio", "Uniformity"][rawValue]
    }
    var units: String {
        ["cells⁴/step²","cells²/step²","dye × cells²","cells/step","per step","per step","A/A₀","dimensionless"][rawValue]
    }
}

struct FlowValues: Equatable, Sendable {
    let energy, enstrophy, dye, speed, meanDivergence, maxDivergence, variance: Double
    var area: Double?
    var uniformity: Double?

    subscript(metric: HistoryMetric) -> Double? {
        switch metric {
        case .energy: energy
        case .enstrophy: enstrophy
        case .dye: dye
        case .speed: speed
        case .meanDivergence: meanDivergence
        case .maxDivergence: maxDivergence
        case .area: area
        case .uniformity: uniformity
        }
    }
}

/// Reserve in solver order. A completion fills its own slot, never appends.
struct FlowHistory: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let id: LabSnapshotID
        let grid: SIMD2<Int32>
        let areaRevision: UInt64
        let baseline: Double?
        var pending = true
        var values: FlowValues?
    }
    static let capacity = 2048
    private var slots: [Entry] = []
    private var head = 0
    private(set) var revision: UInt64 = 0
    private(set) var areaRevision: UInt64 = 0
    private(set) var recording = false
    private(set) var failure = false
    private(set) var baseline: Double?
    private(set) var cursor: Int?
    var metric = HistoryMetric.energy
    var entries: [Entry] { head == 0 ? slots : Array(slots[head...] + slots[..<head]) }
    var latest: Entry? { slots.isEmpty ? nil : slots[(head+slots.count-1)%slots.count] }
    mutating func reset() {
        slots.removeAll(keepingCapacity: true); head = 0; revision &+= 1
        cursor = nil; baseline = nil
    }
    mutating func configure(_ on: Bool, failed: Bool = false) {
        if recording != on { reset() }
        recording = on; failure = failed
    }
    mutating func changeCell() { areaRevision &+= 1 }
    mutating func moveCursor(_ delta: Int?) {
        guard let delta, let first = slots.isEmpty ? nil : slots[head].id.step, let end = latest?.id.step
            else { cursor = nil; return }
        cursor = min(end,max(first,(cursor ?? end)+delta))
    }
    mutating func setBaseline(step: Int) {
        guard let last = latest, last.id.step == step, let variance = last.values?.variance, variance > 0 else { return }
        baseline = variance
        slots[(head+slots.count-1)%slots.count].values?.uniformity = 0
    }
    mutating func reserve(generation: UInt64, step: Int, grid: SIMD2<Int32>, injected: Bool) -> Entry? {
        guard recording, step > (latest?.id.step ?? -1) else { return nil }
        if injected { baseline = nil }
        let entry = Entry(id: .init(generation: generation, step: step, selection: revision),
                          grid: grid, areaRevision: areaRevision, baseline: baseline)
        if slots.count == Self.capacity {
            slots[head] = entry
            head = (head+1)%Self.capacity
            if let cursor, cursor < slots[head].id.step { self.cursor = slots[head].id.step }
        } else { slots.append(entry) }
        return entry
    }
    @discardableResult mutating func finish(_ entry: Entry, _ values: FlowValues?) -> Bool {
        guard recording, !slots.isEmpty, entry.id.selection == revision else { return false }
        let offset = entry.id.step - slots[head].id.step
        guard offset >= 0 else { return false }
        var i = (head + offset) % slots.count
        if slots[i].id != entry.id {
            guard let index = slots.firstIndex(where: { $0.id == entry.id }) else { return false }
            i = index
        }
        guard slots[i].pending, slots[i].grid == entry.grid else { return false }
        slots[i].pending = false
        slots[i].values = values
        if let variance = values?.variance, let initial = entry.baseline {
            slots[i].values?.uniformity = 1 - variance/initial
        }
        return true
    }
    func value(_ entry: Entry) -> Double? {
        if metric == .area && entry.areaRevision != areaRevision { return nil }
        return entry.values?[metric]
    }
}

// MARK: - Passive ink measurements

struct InkTotals: Sendable, Equatable {
    let a, b, shared: Double
    var overlap: Double? { a+b > 0 ? min(1,max(0,2*shared/(a+b))) : nil }
}

struct InkLab: Equatable, Sendable {
    var release: Int?
    var channel = 0
    var view = 0
    var failed = false
    var exposure: Float = 1
    var bloom = 0
    var bloomFailed = false
    var totals = LabResultSlot<InkTotals>()
}

struct PlaybackClock: Equatable, Sendable {
    private(set) var divisor = 1
    private var phase = 0
    mutating func set(_ divisor: Int) {
        guard [1,2,4].contains(divisor) else { return }
        self.divisor = divisor; phase = 0
    }
    mutating func tick() -> Bool {
        phase = (phase+1)%divisor
        return phase == 0
    }
}

// MARK: - Display styles

enum DisplayStyle: Int, CaseIterable, Sendable {
    case plain, ink, engraved
    var title: String { ["Plain", "Ink", "Engraved"][rawValue] }
    var explanation: String {
        ["Plain colours show the selected field.",
         "Ink is a luminous dye colouring for looking, not measuring. It applies to the dye view only.",
         "Engraved adds line integral convolution: noise smeared along the velocity frozen at this step. It shows direction, not speed, and is never used for readings. To keep the simulation smooth it is drawn while paused; running shows plain colours."][rawValue]
    }
}

// MARK: - Material grid (B1, B2)

enum MaterialLattice {
    static let cells = 8
    static let subdivisions = 8
    static let nodesPerSide = cells * subdivisions + 1          // 65
    static let nodeCount = nodesPerSide * nodesPerSide          // 4225, stable IDs row * 65 + column
    /// The lessons' centred lattice from grid unit 64 to 192: lattice cells are 16 grid cells, nodes 2 apart. Free Play
    /// uses `MaterialLatticeLayout.centred(in:)`, which equals this on the 256² grid.
    static let origin: Float = 64
    static let span: Float = 128
    static var nodeSpacing: Float { span / Float(cells * subdivisions) }
    static var cellSize: Float { span / Float(cells) }
    static func id(column: Int, row: Int) -> Int { row * nodesPerSide + column }
    /// Initial lesson node position in grid units (y down).
    static func initialPosition(id: Int) -> SIMD2<Float> {
        SIMD2(origin + nodeSpacing * Float(id % nodesPerSide), origin + nodeSpacing * Float(id / nodesPerSide))
    }
    static func contains(cell: SIMD2<Int32>) -> Bool { cell.x >= 0 && cell.y >= 0 && cell.x < Int32(cells) && cell.y < Int32(cells) }
    static let defaultCell = SIMD2<Int32>(3, 3)
    /// Boundary node IDs of a lattice cell, anticlockwise in mathematics (y up): down the left
    /// edge, along the bottom, up the right edge, back along the top. `subdivisions` divides 8.
    static func boundary(cell: SIMD2<Int32>, subdivisions s: Int = subdivisions) -> [Int] {
        precondition(subdivisions % s == 0 && s > 0)
        let stride = subdivisions / s
        let left = Int(cell.x) * subdivisions, top = Int(cell.y) * subdivisions
        let right = left + subdivisions, bottom = top + subdivisions
        var ids: [Int] = []
        for k in 0..<s { ids.append(id(column: left, row: top + k * stride)) }
        for k in 0..<s { ids.append(id(column: left + k * stride, row: bottom)) }
        for k in 0..<s { ids.append(id(column: right, row: bottom - k * stride)) }
        for k in 0..<s { ids.append(id(column: right - k * stride, row: top)) }
        return ids
    }
}

/// One GPU node: position in normalized texture coordinates (y down), escaped flag, escape step.
typealias MaterialNode = SIMD4<Float>

enum ShapeReliability: Equatable, Sendable {
    case reliable, exited, degenerate, selfIntersecting, underResolved
    var description: String {
        switch self {
        case .reliable: return "Reliable"
        case .exited: return "Unreliable: part of this cell has left the domain"
        case .degenerate: return "Unreliable: the outline has collapsed"
        case .selfIntersecting: return "Unreliable: the outline crosses itself; add resolution or choose another cell"
        case .underResolved: return "Unreliable: 16 and 32 boundary points disagree by more than 1%"
        }
    }
}

struct CellAreaAssessment: Equatable, Sendable {
    let cell: SIMD2<Int32>
    /// Oriented areas in grid cells², from 32 (fine) and 16 (coarse) boundary points.
    let area: Double
    let coarseArea: Double
    let initialArea: Double
    let perimeter: Double
    let initialPerimeter: Double
    let reliability: ShapeReliability
    var ratio: Double { area / initialArea }
    var stretch: Double { perimeter / initialPerimeter }
    var refinementDisagreement: Double { abs(area - coarseArea) / max(abs(area), 1e-12) }
}

enum MaterialGridMath {
    /// Oriented (shoelace) area of a closed polygon in mathematical coordinates.
    static func signedArea(_ points: [SIMD2<Double>]) -> Double {
        guard points.count >= 3 else { return 0 }
        var sum = 0.0
        for k in points.indices {
            let a = points[k], b = points[(k + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }
    static func perimeter(_ points: [SIMD2<Double>]) -> Double {
        points.indices.reduce(0) { $0 + simd_distance(points[$1], points[($1 + 1) % points.count]) }
    }
    /// True when no two non-adjacent edges intersect (proper or touching).
    static func isSimple(_ points: [SIMD2<Double>]) -> Bool {
        let n = points.count
        guard n >= 3 else { return false }
        func orient(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func onSegment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Bool {
            min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
        }
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % n]
            for j in (i + 1)..<n where j != i + 1 && !(i == 0 && j == n - 1) {
                let c = points[j], d = points[(j + 1) % n]
                let o1 = orient(a, b, c), o2 = orient(a, b, d), o3 = orient(c, d, a), o4 = orient(c, d, b)
                if ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0)) { return false }
                if (o1 == 0 && onSegment(a, b, c)) || (o2 == 0 && onSegment(a, b, d)) ||
                   (o3 == 0 && onSegment(c, d, a)) || (o4 == 0 && onSegment(c, d, b)) { return false }
            }
        }
        return true
    }
    /// Node positions in mathematical grid units (y up). Normalized node coordinates scale per axis.
    static func mathPoints(_ nodes: [MaterialNode], ids: [Int], geometry: GridGeometry2D) -> [SIMD2<Double>] {
        ids.map { geometry.math(geometry.gridPoint(normalized: SIMD2(Double(nodes[$0].x), Double(nodes[$0].y)))) }
    }
    /// Square lesson grid of side `grid`.
    static func mathPoints(_ nodes: [MaterialNode], ids: [Int], grid: Double = 256) -> [SIMD2<Double>] {
        mathPoints(nodes, ids: ids, geometry: GridGeometry2D(width: Int(grid), height: Int(grid))!)
    }
    /// Square lesson grid of side `grid` with the lesson lattice.
    static func assess(nodes: [MaterialNode], cell: SIMD2<Int32>, grid: Double = 256) -> CellAreaAssessment? {
        assess(nodes: nodes, cell: cell, geometry: GridGeometry2D(width: Int(grid), height: Int(grid))!, layout: .lesson)
    }
    static func assess(nodes: [MaterialNode], cell: SIMD2<Int32>, geometry: GridGeometry2D, layout: MaterialLatticeLayout) -> CellAreaAssessment? {
        guard nodes.count == MaterialLattice.nodeCount, MaterialLattice.contains(cell: cell) else { return nil }
        let fineIDs = MaterialLattice.boundary(cell: cell), coarseIDs = MaterialLattice.boundary(cell: cell, subdivisions: 4)
        let fine = mathPoints(nodes, ids: fineIDs, geometry: geometry), coarse = mathPoints(nodes, ids: coarseIDs, geometry: geometry)
        let side = Double(layout.cellSize)
        let area = signedArea(fine), coarseArea = signedArea(coarse)
        let reliability: ShapeReliability
        let length = perimeter(fine)
        if fineIDs.contains(where: { nodes[$0].z != 0 }) { reliability = .exited }
        else if !area.isFinite || !coarseArea.isFinite || !length.isFinite || length <= 1e-6 * side { reliability = .degenerate }
        else if !isSimple(fine) { reliability = .selfIntersecting }
        else if area <= 1e-6 * side * side { reliability = .degenerate }
        else if abs(area - coarseArea) / abs(area) > 0.01 { reliability = .underResolved }
        else { reliability = .reliable }
        return CellAreaAssessment(cell: cell, area: area, coarseArea: coarseArea, initialArea: side * side,
                                  perimeter: length, initialPerimeter: 4 * side, reliability: reliability)
    }
    /// The lattice cell whose current fine outline contains a y-down grid point (square lesson grid of side `grid`).
    static func cell(containing point: SIMD2<Float>, nodes: [MaterialNode], grid: Double = 256) -> SIMD2<Int32>? {
        cell(containing: point, nodes: nodes, geometry: GridGeometry2D(width: Int(grid), height: Int(grid))!)
    }
    static func cell(containing point: SIMD2<Float>, nodes: [MaterialNode], geometry: GridGeometry2D) -> SIMD2<Int32>? {
        guard nodes.count == MaterialLattice.nodeCount else { return nil }
        let p = geometry.math(SIMD2(Double(point.x), Double(point.y)))
        for row in 0..<MaterialLattice.cells { for column in 0..<MaterialLattice.cells {
            let cell = SIMD2<Int32>(Int32(column), Int32(row))
            let polygon = mathPoints(nodes, ids: MaterialLattice.boundary(cell: cell), geometry: geometry)
            var inside = false
            for k in polygon.indices {
                let a = polygon[k], b = polygon[(k + 1) % polygon.count]
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            }
            if inside { return cell }
        } }
        return nil
    }
}

enum ShapePrediction: Int, CaseIterable, Sendable {
    case grows, same, shrinks
    var title: String { ["It grows", "About the same", "It shrinks"][rawValue] }
}

struct ShapeLab: Equatable, Sendable {
    var showsGrid = false
    /// Mirrors `SimulationState.inputOwner == .gridCell`; written only by the state's owner transition.
    var selectingCell = false
    /// Accepted step at which the lattice was last released (V1.3), and one lattice cell's starting area in cells².
    var releaseStep = 0
    var initialCellArea = Double(MaterialLattice.cellSize * MaterialLattice.cellSize)
    private(set) var cell = MaterialLattice.defaultCell
    var result = LabResultSlot<CellAreaAssessment>()
    var prediction: ShapePrediction?
    var showsWhy = false
    var showsCalculation = false
    mutating func select(_ cell: SIMD2<Int32>) -> Bool {
        guard MaterialLattice.contains(cell: cell), cell != self.cell else { return MaterialLattice.contains(cell: cell) }
        self.cell = cell; result.bumpSelection(); return true
    }
}

// MARK: - Paths (B3)

enum FlowLineLimits {
    static let stepLength: Float = 0.5          // grid cells per streamline step
    static let maximumSteps = 512               // each direction
    static let negligibleSpeed: Float = 1e-4    // cells per step
    static let trailCapacity = 1024
}

/// Summary of one frozen streamline and the seed trail, computed on the CPU from a bounded copy.
struct PathComparison: Equatable, Sendable {
    let streamlinePoints: Int
    let trailPoints: Int
    let trailStartStep: Int
    /// Largest distance from a trail point to the current streamline polyline, grid cells.
    let maximumDeparture: Double
    /// Distance from the newest trail point to the polyline.
    let currentDeparture: Double
    let endReasons: (forward: String, backward: String)
    static func == (a: Self, b: Self) -> Bool {
        a.streamlinePoints == b.streamlinePoints && a.trailPoints == b.trailPoints && a.trailStartStep == b.trailStartStep &&
        a.maximumDeparture == b.maximumDeparture && a.currentDeparture == b.currentDeparture &&
        a.endReasons.forward == b.endReasons.forward && a.endReasons.backward == b.endReasons.backward
    }
}

enum FlowLineMath {
    static func distance(from p: SIMD2<Double>, toPolyline line: [SIMD2<Double>]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count > 1 else { return simd_distance(p, first) }
        var best = Double.infinity
        for k in 0..<(line.count - 1) {
            let a = line[k], b = line[k + 1], v = b - a
            let t = simd_length_squared(v) > 0 ? min(1, max(0, simd_dot(p - a, v) / simd_length_squared(v))) : 0
            best = min(best, simd_distance(p, a + v * t))
        }
        return best
    }
    static func endReason(_ code: UInt32) -> String {
        switch code {
        case 1: return "boundary"
        case 2: return "slow flow"
        case 3: return "512 steps"
        default: return "running"
        }
    }
}

enum PathPrediction: Int, CaseIterable, Sendable {
    case follows, departs
    var title: String { ["It follows the dashed line", "It can leave it"][rawValue] }
}

struct PathLab: Equatable, Sendable {
    var showsStreamline = false
    var showsTrail = false
    var showsStreak = false
    var streakFailure = false
    var streakStart: Int?
    /// Mirrors `SimulationState.inputOwner == .seed`; written only by the state's owner transition.
    var placingSeed = false
    /// Shared seed for the streamline and the trail marker, grid units (y down).
    private(set) var seed = SIMD2<Float>(179.2, 128)
    /// Bumped when the seed moves: the trail restarts from the seed.
    private(set) var seedGeneration: UInt64 = 0
    var result = LabResultSlot<PathComparison>()
    var prediction: PathPrediction?
    var showsWhy = false
    var showsCalculation = false
    /// Lesson seeds are fixed on the 256² grid; Free Play's is at (½, 0.3) of its own width and height.
    static func defaultSeed(for lesson: ExperimentID?, geometry: GridGeometry2D = .lesson) -> SIMD2<Float> {
        switch lesson {
        case .advection?: return SIMD2(179.2, 128)            // centre of the dye patch
        case .interactingVortices?: return SIMD2(89.6, 102.4)  // above the left core
        case .dyeStretching?: return SIMD2(128, 76.8)
        case nil: return SIMD2(Float(geometry.width) / 2, Float(geometry.height) * 3 / 10)
        }
    }
    /// A seed needs one cell of margin on every side.
    static func isValidSeed(_ p: SIMD2<Float>, geometry: GridGeometry2D) -> Bool { geometry.contains(point: p, margin: 1) }
    static func isValidSeed(_ p: SIMD2<Float>, grid: Float = 256) -> Bool {
        p.x.isFinite && p.y.isFinite && p.x >= 1 && p.y >= 1 && p.x <= grid - 1 && p.y <= grid - 1
    }
    mutating func placeSeed(_ p: SIMD2<Float>, geometry: GridGeometry2D = .lesson) -> Bool {
        guard Self.isValidSeed(p, geometry: geometry) else { return false }
        seed = p; seedGeneration &+= 1; result.bumpSelection(); return true
    }
    mutating func resetSeed(for lesson: ExperimentID?, geometry: GridGeometry2D = .lesson) {
        seed = Self.defaultSeed(for: lesson, geometry: geometry); seedGeneration &+= 1; result.bumpSelection()
    }
}

// MARK: - Circulation (C1–C3)

/// Quadrature and coverage resolution for both estimators.
enum LoopResolution: Int, CaseIterable, Sendable {
    case coarse, medium, fine
    var boundarySamples: Int { [128, 256, 512][rawValue] }
    var coverageSamples: Int { [4, 8, 8][rawValue] }       // per cell edge
    var title: String { ["Coarse (128 points, 4×4)", "Medium (256 points, 8×8)", "Fine (512 points, 8×8)"][rawValue] }
}

struct LoopCircle: Equatable, Sendable {
    /// Centre in grid units (y down) and radius in cells.
    var centre: SIMD2<Float>
    var radius: Float
    static let minimumRadius: Float = 4
    /// Every boundary sample and every covered cell lies inside the centred-stencil region: two cells from each edge.
    func isValid(in geometry: GridGeometry2D) -> Bool {
        radius >= Self.minimumRadius && geometry.contains(circleCentre: centre, radius: radius, margin: 2)
    }
    /// Square grid of side `grid` (the lessons).
    func isValid(grid: Float = 256) -> Bool {
        centre.x.isFinite && centre.y.isFinite && radius.isFinite && radius >= Self.minimumRadius &&
        centre.x - radius >= 2 && centre.y - radius >= 2 && centre.x + radius <= grid - 2 && centre.y + radius <= grid - 2
    }
    /// Free Play's starting loop: centred, radius 30/256 of the shorter side (at least the minimum).
    static func centred(in geometry: GridGeometry2D) -> LoopCircle {
        LoopCircle(centre: geometry.centre, radius: max(minimumRadius, (30 * Float(geometry.shorterSide) / 256).rounded()))
    }
}

enum LoopPreset: Int, CaseIterable, Sendable {
    case oneCore, bothCores
    var title: String { ["One core", "Both cores"][rawValue] }
    /// Measured on the step-zero seeds by Tests/Integration/test_lab_circulation.py (mode `presets`).
    var circle: LoopCircle {
        switch self {
        case .oneCore: return LoopCircle(centre: SIMD2(89.6, 128), radius: 30)
        case .bothCores: return LoopCircle(centre: SIMD2(128, 128), radius: 64)
        }
    }
}

struct CirculationReading: Equatable, Sendable {
    let circle: LoopCircle
    let resolution: LoopResolution
    /// ∮ u·dl anticlockwise (y up) and ∬ ω dA, in cells²/step.
    let lineIntegral: Double
    let areaIntegral: Double
    let coveredArea: Double
    /// Locked-range candidate for contours: the frame's curl extent, never used as a reading.
    let curlExtent: Float
    var discrepancy: Double { abs(lineIntegral - areaIntegral) }
}

/// One dispatch measures the chosen loop and, for Both cores, the One core loop at the same step.
struct CirculationResult: Equatable, Sendable {
    let primary: CirculationReading
    let reference: CirculationReading?
}

enum LoopPrediction: Int, CaseIterable, Sendable {
    case double, same, nearZero
    var title: String { ["About double one core", "About the same as one core", "Close to zero"][rawValue] }
}

/// Grid points are y down; negative shoelace area means mathematical CCW.
struct PolygonLoop: Equatable, Sendable {
    typealias Point = SIMD2<Float>
    enum Edit {
        case clear, undo, rectangle, close, next, move(Point), nudge(Point), scale(Float)
        case add(Point), drag(Int, Point), stroke([Point])
    }
    private(set) var points: [Point] = []
    private(set) var selected = 0
    private(set) var closed = false
    private(set) var message: String?
    var area: Double {
        guard points.count > 2 else { return 0 }
        return points.indices.reduce(0.0) { sum, i in
            sum - Self.cross(points[0], points[i], points[(i+1)%points.count]) / 2
        }
    }
    private static func cross(_ a: Point, _ b: Point, _ c: Point) -> Double {
        let p = SIMD2<Double>(b) - SIMD2<Double>(a), q = SIMD2<Double>(c) - SIMD2<Double>(a)
        return p.x*q.y - p.y*q.x
    }
    private static func intersects(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        for k in 0...1 where max(a[k],b[k]) < min(c[k],d[k]) || max(c[k],d[k]) < min(a[k],b[k]) { return false }
        return cross(a,b,c)*cross(a,b,d) <= 0 && cross(c,d,a)*cross(c,d,b) <= 0
    }
    private var simple: Bool {
        let n = points.count, edges = closed ? n : max(0,n-1)
        for i in 0..<edges {
            let a = points[i], b = points[(i+1)%n]
            if simd_distance(a,b) < 0.0001 { return false }
            if closed || i+1 < edges {
                let c = points[(i+2)%n]
                if Self.cross(a,b,c) == 0 && simd_dot(a-b,c-b) > 0 { return false }
            }
            for j in (i+1)..<edges where j != i+1 && !(closed && i == 0 && j == edges-1) {
                if Self.intersects(a,b,points[j],points[(j+1)%n]) { return false }
            }
        }
        return !closed || abs(area) > 1e-5
    }

    /// Iterative Ramer–Douglas–Peucker on the open stroke, measured in cells.
    static func simplify(_ p: [Point]) -> [Point] {
        guard p.count > 2 else { return p }
        var keep: Set<Int> = [0,p.count-1], work = [(0,p.count-1)]
        while let (i,j) = work.popLast() {
            let v = p[j]-p[i], d = max(simd_length_squared(v),1e-12)
            var best: Float = 0.25, index = i
            for k in (i+1)..<j {
                let t = min(1,max(0,simd_dot(p[k]-p[i],v)/d))
                let distance = simd_distance(p[k],p[i]+t*v)
                if distance > best { best = distance; index = k }
            }
            if index != i {
                keep.insert(index)
                if keep.count > 256 { return p }
                work += [(i,index),(index,j)]
            }
        }
        return keep.sorted().map { p[$0] }
    }

    mutating func edit(_ edit: Edit, in grid: GridGeometry2D) {
        let old = self
        message = nil
        switch edit {
        case .clear: self = Self()
        case .rectangle:
            let r = Float(grid.shorterSide)/5
            points = [Point(-r,-r),Point(-r,r),Point(r,r),Point(r,-r)].map { grid.centre+$0 }
            selected = 0; closed = true
        case .undo:
            if closed { closed = false } else { _ = points.popLast() }
            selected = max(0,points.count-1)
        case .close:
            guard points.count >= 3 else { message = "Add at least three vertices."; return }
            closed = true
        case .next: selected = (selected+1)%max(1,points.count)
        case .add(let p):
            guard !closed else { return }
            points.append(p); selected = points.count-1
        case .stroke(let stroke):
            guard !closed else { return }
            points += Self.simplify(stroke)
            if points.count > 3, simd_distance(points[0],points.last!) <= 0.25 { points.removeLast() }
            selected = max(0,points.count-1)
        case .drag(let index, let p):
            guard points.indices.contains(index) else { return }
            selected = index; points[index] = p
        case .move(let delta): points = points.map { $0+delta }
        case .nudge(let delta):
            guard points.indices.contains(selected) else { return }
            points[selected] += delta
        case .scale(let factor):
            guard !points.isEmpty else { return }
            let centre = points.reduce(.zero,+)/Float(points.count)
            points = points.map { centre+factor*($0-centre) }
        }
        guard points.count <= 256 else { self = old; message = "Limit: 256 vertices."; return }
        guard points.allSatisfy({ grid.contains(point: $0, margin: 2) }) else {
            self = old; message = "Stay two cells inside the grid."; return
        }
        guard simple else { self = old; message = "Rejected: crossing, overlap or degenerate loop."; return }
        if closed && area < 0 { points.reverse(); selected = points.count-1-selected }
    }
}

struct LoopLab: Equatable, Sendable {
    var polygon: PolygonLoop?
    var shows = false
    private(set) var circle = LoopPreset.oneCore.circle
    var resolution = LoopResolution.fine
    var result = LabResultSlot<CirculationResult>()
    var prediction: LoopPrediction?
    var showsWhy = false
    var showsCalculation = false
    /// Free Play has no presets: its loop starts centred on the current grid.
    init(freePlay geometry: GridGeometry2D? = nil) {
        if let geometry { circle = LoopCircle.centred(in: geometry) }
    }
    mutating func setCircle(_ circle: LoopCircle) {
        guard circle != self.circle, circle.centre.x.isFinite, circle.centre.y.isFinite, circle.radius.isFinite else { return }
        self.circle = circle; result.bumpSelection()
    }
    mutating func setResolution(_ value: LoopResolution) {
        guard value != resolution else { return }
        resolution = value; result.bumpSelection()
    }
    func preset() -> LoopPreset? { LoopPreset.allCases.first { $0.circle == circle } }
}

// MARK: - Copy

enum LabToolCopy {
    static let gridHeading = "Material grid"
    static let gridQuestion = "Can a patch get much longer without getting bigger?"
    static let gridPrompt = "Predict: as the stirring stretches the highlighted cell, what happens to its area?"
    static let gridWhy = "The grid moves exactly like the passive markers, so each cell keeps the same material. In an ideal incompressible fluid stretching and folding can make a cell's outline much longer without changing its area. This solver removes divergence approximately but closely (red-black over-relaxed pressure solve; markers move with the corrected velocity), so a cell's area stays within a few percent while its outline grows much faster; compare how fast each changes. Dye brightness cannot measure area: the solver smooths dye, and a brightness threshold changes with mixing and sampling."
    static let gridSelectHelp = "While Select cell is on, clicking or tapping a grid cell highlights it instead of pausing or switching views."
    static let pathsHeading = "Streamline and trail"
    static let pathsQuestion = "Does a marker follow the line the flow points along right now?"
    static let pathsPrompt = "Predict: will the marker released from the seed stay on the dashed streamline?"
    static let pathsWhy = "The dashed streamline follows the velocity frozen at this step. The solid trail is the real history of one marker released from the same seed. In a steady flow they coincide; when the flow changes, the marker follows the velocity it meets at each step, so its trail can leave any single frozen line."
    static let pathsSeedHelp = "While Place seed is on, clicking or tapping the canvas moves the shared seed; the trail restarts there."
    static let loopHeading = "Circulation loop"
    static let loopQuestion = "Can a loop contain two strong vortices and have almost no net circulation?"
    static let loopPrompt = "Predict for Opposite rotation: a loop around both cores has circulation…"
    static let loopWhy = "Circulation adds the flow along the loop. Green's theorem says it equals the total curl inside: ∮ u·dl = ∬ ω dA. With opposite rotation the two cores contribute curl of opposite sign, so their contributions nearly cancel, even though each core still spins strongly. This cancellation is a property of this symmetric pair and loop, not of every flow."
    static let loopUnits = "Circulation is in cells²/step (velocity in cells/step times length in cells)."
    static let loopInvalid = "No reading: the loop must stay at least two cells inside the edge, with a radius of at least 4 cells."
    static let contoursHelp = "Contours at ±25%, ±50% and ±75% of the locked curl range: solid blue anticlockwise, dashed orange clockwise."
    static let sampling = "Sampling…"

    static func fixed(_ value: Double, _ places: Int) -> String {
        let text = String(format: "%.\(places)f", abs(value))
        return (value < 0 && Double(text) != 0 ? "−" : "") + text
    }

    /// Release step and starting area (V1.3).
    static func gridReleased(_ shape: ShapeLab, layoutCells: Bool) -> String {
        "Released at step \(shape.releaseStep); each lattice cell started as a square of \(fixed(shape.initialCellArea, 1)) cells²." +
            (layoutCells ? " The lattice spans half the canvas's shorter side, centred." : "")
    }
    static func gridReadout(_ shape: ShapeLab, step: Int) -> String {
        let cell = "Cell (\(shape.cell.x + 1), \(shape.cell.y + 1))"
        if shape.result.unavailable { return "\(cell): area unavailable for this step." }
        guard let value = shape.result.value, let id = shape.result.id else { return "\(cell) · \(sampling)" }
        return "\(cell) · step \(id.step)\nArea A/A₀ = \(fixed(value.ratio, 3)) · outline length ×\(fixed(value.stretch, 2))\n\(value.reliability.description)"
    }
    static func gridCalculation(_ value: CellAreaAssessment?) -> String {
        guard let value else { return "" }
        return "A = ½ Σ (xₖ yₖ₊₁ − xₖ₊₁ yₖ) over the ordered outline, in cells².\n32 boundary points: A = \(fixed(value.area, 2)); 16 points: \(fixed(value.coarseArea, 2)); disagreement \(fixed(100 * value.refinementDisagreement, 2))% (limit 1%).\nA₀ = \(fixed(value.initialArea, 0)) cells², so A/A₀ = \(fixed(value.ratio, 4))."
    }
    static func gridFeedback(_ shape: ShapeLab) -> String {
        guard let prediction = shape.prediction, let value = shape.result.value, value.reliability == .reliable else { return "" }
        let observed: ShapePrediction = value.ratio > 1.01 ? .grows : (value.ratio < 0.99 ? .shrinks : .same)
        return "You predicted: \(prediction.title.lowercased()). Measured: area ×\(fixed(value.ratio, 3)) while the outline is ×\(fixed(value.stretch, 2)) longer" +
            (observed == prediction ? " — as you predicted." : ".")
    }
    static func pathReadout(_ paths: PathLab) -> String {
        if paths.result.unavailable { return "Streamline unavailable for this step." }
        guard let value = paths.result.value, let id = paths.result.id else { return sampling }
        return "Step \(id.step) · seed (\(fixed(Double(paths.seed.x), 1)), \(fixed(Double(paths.seed.y), 1)))\nTrail since step \(value.trailStartStep): farthest \(fixed(value.maximumDeparture, 2)) cells from the dashed streamline; now \(fixed(value.currentDeparture, 2))."
    }
    static func pathCalculation(_ value: PathComparison?) -> String {
        guard let value else { return "" }
        return "Streamline: midpoint steps of 0.5 cell along u/|u| through the frozen velocity, both directions, \(value.streamlinePoints) points; stopped by \(value.endReasons.forward) (forward) and \(value.endReasons.backward) (backward). Trail: the marker moves u·Δt per step with the same sampling as the particles, \(value.trailPoints) positions."
    }
    static func loopReadout(_ loop: LoopLab, geometry: GridGeometry2D = .lesson) -> String {
        guard loop.circle.isValid(in: geometry) else { return loopInvalid }
        if loop.result.unavailable { return "Circulation unavailable for this step." }
        guard let result = loop.result.value, let id = loop.result.id else { return sampling }
        let value = result.primary
        var text = "Step \(id.step) · centre (\(fixed(Double(value.circle.centre.x), 1)), \(fixed(Double(value.circle.centre.y), 1))) · radius \(fixed(Double(value.circle.radius), 1))\n∮ u·dl = \(fixed(value.lineIntegral, 2)) · ∬ ω dA = \(fixed(value.areaIntegral, 2)) cells²/step"
        if let reference = result.reference {
            let ratio = abs(reference.lineIntegral) > 1e-9 ? value.lineIntegral / reference.lineIntegral : .nan
            text += "\nOne core alone: \(fixed(reference.lineIntegral, 2)) · both cores ÷ one core = \(ratio.isFinite ? fixed(ratio, 3) : "—")"
        }
        return text
    }
    static func loopCalculation(_ value: CirculationReading?) -> String {
        guard let value else { return "" }
        return "Line: \(value.resolution.boundarySamples) midpoint samples of bilinear velocity, anticlockwise (y up).\nArea: final curl × cell coverage, \(value.resolution.coverageSamples)×\(value.resolution.coverageSamples) subsamples per boundary cell; covered area \(fixed(value.coveredArea, 1)) cells² (πr² = \(fixed(Double.pi * Double(value.circle.radius * value.circle.radius), 1))).\n|difference| = \(fixed(value.discrepancy, 3)) cells²/step. Near cancellation the relative error is not meaningful; compare absolute values.\n\(loopUnits)"
    }
    static func loopFeedback(_ loop: LoopLab, rotation: RotationPair?) -> String {
        guard let prediction = loop.prediction, let value = loop.result.value?.primary,
              let reference = loop.result.value?.reference, abs(reference.lineIntegral) > 1e-9 else { return "" }
        let ratio = value.lineIntegral / reference.lineIntegral
        let observed: LoopPrediction = abs(ratio) < 0.1 ? .nearZero : (abs(ratio) > 1.5 ? .double : .same)
        let pair = rotation == .opposite ? "opposite rotation" : "same rotation"
        return "You predicted: \(prediction.title.lowercased()). With \(pair), both cores ÷ one core = \(fixed(ratio, 3))" + (observed == prediction ? " — as you predicted." : ".")
    }
    static func contourLegend(_ extent: Float?) -> String {
        guard let extent else { return contoursHelp }
        let levels = [0.25, 0.5, 0.75].map { fixed(Double(extent) * $0, 3) }.joined(separator: ", ")
        return "Contours at ω = ±\(levels) per step (locked range ±\(fixed(Double(extent), 3))): solid blue anticlockwise, dashed orange clockwise."
    }
}
