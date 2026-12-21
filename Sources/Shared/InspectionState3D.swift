import Foundation

/// Presentation-only choices. These values never own solver or tracer resources.
enum InspectionPlane3D: Int, CaseIterable {
    case xy = 0, xz = 1, yz = 2

    func worldPosition(s: Float, t: Float, depth: Float) -> SIMD3<Float> {
        switch self {
        case .xy: [s, t, depth]
        case .xz: [s, depth, t]
        case .yz: [depth, t, s]
        }
    }

    /// World axis normal to the sheet: XY → z (2), XZ → y (1), YZ → x (0).
    var normalAxis: Int {
        switch self {
        case .xy: 2
        case .xz: 1
        case .yz: 0
        }
    }
}

/// What the 3D view draws (docs/3d-volume-contract.md). Slice is the default;
/// Volume accumulates dye opacity along each ray; Combined draws the opaque
/// sheet and accumulates only the dye in front of it.
enum InspectionDisplay3D: Int, CaseIterable {
    case slice = 0, volume = 1, combined = 2
}

/// Clip plane linked to the selected sheet. It removes volume dye on one side
/// of the sheet's plane; it never changes the slice, tracers or simulation.
enum VolumeClip3D: Int, CaseIterable {
    /// No clipping.
    case off = 0
    /// Keep dye whose coordinate along the sheet normal is at least the depth.
    case keepAbove = 1
    /// Keep dye whose coordinate along the sheet normal is at most the depth.
    case keepBelow = 2
}

struct CameraState3D: Equatable {
    private(set) var yawDegrees: Double = 25
    private(set) var elevationDegrees: Double = 18
    private(set) var zoomPercent: Double = 100

    // Suppress the synthesized memberwise initializer: all edits must validate.
    init() {}

    /// Native slider endpoints clamp; +180 must not jump to the other endpoint.
    mutating func setYawDegrees(_ value: Double) {
        guard value.isFinite else { return }
        yawDegrees = min(180, max(-180, value))
    }

    /// Canvas orbit crosses the equivalent ±180° seam continuously.
    mutating func setGestureYawDegrees(_ value: Double) {
        guard value.isFinite else { return }
        var wrapped = value.truncatingRemainder(dividingBy: 360)
        if wrapped > 180 { wrapped -= 360 }
        if wrapped < -180 { wrapped += 360 }
        yawDegrees = wrapped
    }

    mutating func setElevationDegrees(_ value: Double) {
        guard value.isFinite else { return }
        elevationDegrees = min(75, max(-75, value))
    }

    mutating func setZoomPercent(_ value: Double) {
        guard value.isFinite else { return }
        zoomPercent = min(150, max(50, value))
    }
}

struct InspectionState3D: Equatable {
    var plane: InspectionPlane3D = .xy
    private(set) var depth: Double = 0.5
    var showTracers = true
    var camera = CameraState3D()
    var display: InspectionDisplay3D = .slice
    var clip: VolumeClip3D = .off
    var showStreamtubes = false
    var showCurlSurface = false
    var lightDye = false
    var surfaceUnavailable = false
    /// Absolute curl in inverse simulation-time units, never normalized per frame.
    var curlThreshold: Float = 1

    init() {}

    mutating func setDepth(_ value: Double) {
        guard value.isFinite else { return }
        depth = min(1, max(0, value))
    }

    mutating func resetCamera() { camera = CameraState3D() }
    mutating func centreSlice() { depth = 0.5 }
}
