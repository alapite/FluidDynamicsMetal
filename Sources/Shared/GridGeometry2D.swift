import CoreGraphics
import Foundation
import simd

// Visual-mathematics plan V1.1: one description of a 2D solver grid and where it is drawn, shared by every
// instrument. Pure value types, no Metal, so the state tests can compile this file alone.
//
// Coordinates:
// - grid units: continuous texel coordinates, top-left origin, y down; texel (c, r) covers [c, c + 1) × [r, r + 1);
// - normalized: grid units divided per axis by (width, height), the texture coordinates every shader samples;
// - mathematics: y up, the same origin column, the row flipped exactly once with the grid height;
// - view points: y-down points of the canvas view; the viewport is in drawable pixels.
// Cell spacing is one in both directions, so a circle in grid units is a circle in cell space.

/// A viewport in drawable pixels (top-left origin), as MTLViewport stores it.
struct LabViewport: Equatable, Sendable {
    var x: Double, y: Double, width: Double, height: Double
}

struct GridGeometry2D: Equatable, Sendable, CustomStringConvertible {
    let width: Int
    let height: Int

    init?(width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        self.width = width; self.height = height
    }
    init?(grid: SIMD2<Int32>) { self.init(width: Int(grid.x), height: Int(grid.y)) }
    /// The fixed 256 × 256 lesson grid.
    static let lesson = GridGeometry2D(width: 256, height: 256)!

    var description: String { "\(width)×\(height)" }
    var grid: SIMD2<Int32> { SIMD2(Int32(width), Int32(height)) }
    var size: SIMD2<Float> { SIMD2(Float(width), Float(height)) }
    var sizeDouble: SIMD2<Double> { SIMD2(Double(width), Double(height)) }
    /// Per-axis inverse dimensions: x is normalized by the width and y by the height.
    var inverseSize: SIMD2<Float> { SIMD2(1 / Float(width), 1 / Float(height)) }
    var shorterSide: Int { min(width, height) }
    var centre: SIMD2<Float> { size / 2 }

    // MARK: grid ↔ normalized ↔ mathematics

    func normalized(_ gridPoint: SIMD2<Float>) -> SIMD2<Float> { gridPoint / size }
    func gridPoint(normalized point: SIMD2<Float>) -> SIMD2<Float> { point * size }
    func gridPoint(normalized point: SIMD2<Double>) -> SIMD2<Double> { point * sizeDouble }
    func cellCentre(_ cell: SIMD2<Int32>) -> SIMD2<Float> { SIMD2(Float(cell.x), Float(cell.y)) + 0.5 }
    func normalizedCentre(of cell: SIMD2<Int32>) -> SIMD2<Float> { normalized(cellCentre(cell)) }
    func contains(cell: SIMD2<Int32>) -> Bool { cell.x >= 0 && cell.y >= 0 && cell.x < Int32(width) && cell.y < Int32(height) }
    /// The cell containing a grid point. Points exactly on the far edge belong to the last cell; points outside are nil.
    func cell(containing p: SIMD2<Float>) -> SIMD2<Int32>? {
        guard p.x.isFinite, p.y.isFinite, p.x >= 0, p.y >= 0, p.x <= Float(width), p.y <= Float(height) else { return nil }
        return SIMD2(Int32(min(Float(width - 1), p.x.rounded(.down))), Int32(min(Float(height - 1), p.y.rounded(.down))))
    }
    /// y-down grid units → y-up mathematical units; the only place the row is flipped.
    func math(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, Double(height) - p.y) }
    func gridPoint(math p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, Double(height) - p.y) }

    // MARK: view ↔ grid

    /// Continuous grid point under a y-down view point: points → drawable pixels → viewport → grid. Letterbox (outside
    /// the viewport) and invalid geometry return nil; the viewport's own edges are inside.
    func gridPoint(viewPointYDown point: CGPoint, boundsSize: CGSize, drawableSize: CGSize, viewport: LabViewport) -> SIMD2<Float>? {
        guard boundsSize.width > 0, boundsSize.height > 0, drawableSize.width > 0, drawableSize.height > 0,
              viewport.width > 0, viewport.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let px = Double(point.x) * Double(drawableSize.width) / Double(boundsSize.width)
        let py = Double(point.y) * Double(drawableSize.height) / Double(boundsSize.height)
        let tx = (px - viewport.x) / viewport.width, ty = (py - viewport.y) / viewport.height
        guard tx.isFinite, ty.isFinite, tx >= 0, ty >= 0, tx <= 1, ty <= 1 else { return nil }
        return SIMD2(Float(tx * Double(width)), Float(ty * Double(height)))
    }
    /// The cell under a view point; letterbox taps are rejected and the exact upper edge (right or bottom of the
    /// viewport) clamps to the last valid index.
    func cell(viewPointYDown point: CGPoint, boundsSize: CGSize, drawableSize: CGSize, viewport: LabViewport) -> SIMD2<Int32>? {
        guard boundsSize.width > 0, boundsSize.height > 0, drawableSize.width > 0, drawableSize.height > 0,
              viewport.width > 0, viewport.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let px = Double(point.x) * Double(drawableSize.width) / Double(boundsSize.width)
        let py = Double(point.y) * Double(drawableSize.height) / Double(boundsSize.height)
        let tx = (px - viewport.x) / viewport.width, ty = (py - viewport.y) / viewport.height
        guard tx.isFinite, ty.isFinite, tx >= 0, ty >= 0, tx <= 1, ty <= 1 else { return nil }
        return SIMD2(Int32(min(Double(width - 1), floor(tx * Double(width)))), Int32(min(Double(height - 1), floor(ty * Double(height)))))
    }
    /// The y-down view point of a grid point, the inverse of `gridPoint(viewPointYDown:…)`.
    func viewPoint(gridPoint p: SIMD2<Float>, boundsSize: CGSize, drawableSize: CGSize, viewport: LabViewport) -> CGPoint? {
        guard boundsSize.width > 0, boundsSize.height > 0, drawableSize.width > 0, drawableSize.height > 0 else { return nil }
        let px = viewport.x + Double(p.x) / Double(width) * viewport.width
        let py = viewport.y + Double(p.y) / Double(height) * viewport.height
        return CGPoint(x: px * Double(boundsSize.width) / Double(drawableSize.width), y: py * Double(boundsSize.height) / Double(drawableSize.height))
    }

    // MARK: margins

    /// True when a point lies at least `margin` cells inside every edge.
    func contains(point p: SIMD2<Float>, margin: Float) -> Bool {
        p.x.isFinite && p.y.isFinite && p.x >= margin && p.y >= margin && p.x <= Float(width) - margin && p.y <= Float(height) - margin
    }
    /// True when a whole circle (grid units, radius in cells) lies at least `margin` cells inside every edge.
    func contains(circleCentre c: SIMD2<Float>, radius r: Float, margin: Float) -> Bool {
        r.isFinite && r >= 0 && contains(point: c, margin: margin + r)
    }
}

/// Where the 8 × 8 material lattice starts and how far apart its nodes are, in grid units (y down).
struct MaterialLatticeLayout: Equatable, Sendable {
    var origin: SIMD2<Float>
    var span: Float
    var nodeSpacing: Float { span / Float(MaterialLattice.cells * MaterialLattice.subdivisions) }
    var cellSize: Float { span / Float(MaterialLattice.cells) }
    /// The lessons' original lattice: grid units 64…192 on the 256² grid.
    static let lesson = MaterialLatticeLayout(origin: SIMD2(repeating: 64), span: 128)
    /// A centred square lattice half the grid's shorter side across; on the lesson grid it equals `lesson`.
    static func centred(in geometry: GridGeometry2D) -> MaterialLatticeLayout {
        let span = Float(geometry.shorterSide) / 2
        return MaterialLatticeLayout(origin: geometry.centre - span / 2, span: span)
    }
    func initialPosition(id: Int) -> SIMD2<Float> {
        origin + nodeSpacing * SIMD2(Float(id % MaterialLattice.nodesPerSide), Float(id / MaterialLattice.nodesPerSide))
    }
}

// MARK: - Allocation failure seam (V1.1)

/// Optional resources an instrument session may allocate. Each owner asks the session's policy first and takes the same
/// failable path for a refusal as for a nil allocation.
enum VisionResourceID: String, CaseIterable, Sendable {
    case labTools, materialGrid, seedTracer, probeSampler, operatorTrace, streakline, histories, scientific, stream
    case inks, bloom, movingLIC, prescribed, swirlPair, physicalPair, spectrum, curlSurface
}

/// Session-owned allocation policy. It allows everything except a matching one-shot test refusal; it never touches
/// production solver steps and keeps no global state.
@MainActor
final class VisionAllocationPolicy {
    private var refusal: VisionResourceID?
    /// Consumes a matching one-shot refusal; any other resource is allowed and the refusal stays armed.
    func allow(_ resource: VisionResourceID) -> Bool {
        guard refusal == resource else { return true }
        refusal = nil
        return false
    }
    var armedRefusal: VisionResourceID? { refusal }
#if DEBUG || VISION_TESTING
    /// Test hook: refuse the next allocation of `resource` only.
    func failNextAllocationForTesting(_ resource: VisionResourceID) { refusal = resource }
#endif
}
