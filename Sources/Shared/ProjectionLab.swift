import Foundation

// Fluid Lab D1/D3: Equation Explorer state, copy and panel section. Pure value types; the Renderer owns
// the GPU trace and publishes its diagnostics through `SimulationState`.

// Value types of the projection trace, kept free of Metal so state-only checks can compile them.

/// Stages of one accepted 2D step, in the order the solver applies them.
struct OperatorStages: Equatable, Sendable {
    let previous, transported, forced, confined: SIMD2<Float>
    let before: Float
}

enum OperatorTerm: Int, CaseIterable, Sendable {
    case acceleration, transport, input, enhancement, correction, viscosity
    var title: String {
        ["Material acceleration", "Transport", "Input", "Swirl enhancement", "Pressure correction", "Viscosity"][rawValue]
    }

    func describe(_ r: ProbeReading) -> String {
        let pair = ProbeReading.pair, f = ProbeReading.number
        if self == .viscosity { return "Unavailable: legacy damping is not viscosity. See ν∇²u on staggered faces in the physical lab." }
        guard let s = r.stencil else { return "Unavailable: boundary override" }
        guard let t = r.stages else { return "Need one more step" }
        func change(_ b: SIMD2<Float>, _ a: SIMD2<Float>) -> String {
            "\(pair(b)) − \(pair(a)) = \(pair(b-a)) cells/step"
        }
        switch self {
        case .acceleration:
            guard let local = r.localChange, let convective = r.convective, let sum = r.material else { return "Need one more step" }
            return "Fixed cell Δu/1 + travel J u = \(pair(local)) + \(pair(convective)) = \(pair(sum)) cells/step². First-order estimate."
        case .transport: return "Transported − previous: \(change(t.transported, t.previous)). Includes numerical damping and interpolation."
        case .input: return "Forced − transported: " + change(t.forced, t.transported)
        case .enhancement: return "Confined − forced: " + change(t.confined, t.forced)
        case .correction:
            return "Removed u* − u: \(change(t.confined, r.velocity)); corrected u: \(pair(r.velocity)) cells/step. Half rounding affects subtraction. Divergence before → after: \(f(t.before)) → \(f(s.divergence)) per step."
        case .viscosity: return "Unavailable"
        }
    }
}

enum ProjectionStage: Int, CaseIterable, Sendable {
    case startVelocity, transportedDye, transportedVelocity, forcedVelocity, confinedVelocity,
         divergenceBefore, pressure, correctedVelocity, divergenceAfter

    var title: String {
        ["Velocity at the start of the step", "Dye after transport", "Velocity after transport",
         "Velocity after external force", "Velocity after swirl enhancement and edge rule",
         "Divergence before pressure", "Pressure", "Velocity after pressure correction",
         "Divergence after pressure"][rawValue]
    }
    /// Stages that have one snapshot per stored pressure iteration.
    var usesIteration: Bool { self == .pressure || self == .divergenceAfter }
    var displayKind: ProjectionDisplay {
        switch self {
        case .transportedDye: return .dye
        case .divergenceBefore, .divergenceAfter: return .divergence
        case .pressure: return .pressure
        default: return .velocity
        }
    }
    /// The equation term each stage gives evidence for, with what kind of quantity is shown.
    func term(lesson: ExperimentID?, swirl: Float) -> String {
        switch self {
        case .startVelocity:
            return "uⁿ: the velocity this step starts from. Compare it with the corrected velocity to see the local change ∂u/∂t ≈ (uⁿ⁺¹ − uⁿ)/Δt, with Δt = one step."
        case .transportedDye:
            return "Dye after the advection term (u·∇)c. This is a transported field, not the derivative itself: each cell takes the dye from where the flow came from one step earlier."
        case .transportedVelocity:
            return "Velocity after the advection term (u·∇)u, applied the same way: a transported field, not an isolated derivative."
        case .forcedVelocity:
            return lesson == .dyeStretching
                ? "After the external force f: the scripted stirring adds velocity during the first 240 steps."
                : "After the external force f. This lesson applies no force, so this stage equals the transported velocity."
        case .confinedVelocity:
            let enhancement = swirl > 0
                ? "Swirl enhancement (vorticity confinement, strength \(Self.number(swirl, 2))) is a numerical choice, not a term of the Navier–Stokes equations."
                : "Swirl enhancement is 0 in lessons, so only the edge rule acts here."
            return enhancement + " The edge rule sets velocity to zero in the outermost ring of cells. Together they give u*, the velocity the pressure must correct."
        case .divergenceBefore:
            return "∇·u*: the incompressibility error the pressure step must remove. Orange cells spread out (sources); blue cells converge (sinks)."
        case .pressure:
            return "p from the Poisson equation ∇²p = ∇·u*, solved by red-black over-relaxation. Shown relative to its own spatial average: only differences in p move fluid."
        case .correctedVelocity:
            return "uⁿ⁺¹ = u* − ∇p: the pressure term subtracts the pressure gradient. This is the velocity the next step starts from."
        case .divergenceAfter:
            return "∇·(u* − ∇p) recomputed from the corrected velocity: what incompressibility error remains. It is not the same as the Poisson residual."
        }
    }
    private static func number(_ value: Float, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }
}

enum ProjectionDisplay: Sendable { case velocity, dye, divergence, pressure }

/// A captured texture of the trace.
enum ProjectionSnapshot: Hashable, Sendable {
    case start, transportedDye, transportedVelocity, forced, confined, divergence, corrected
    case pressure(Int), divergenceAfter(Int), scratch
}

/// Sum, sum of squares, minimum and maximum of one quantity over a set of cells.
struct FieldMoments: Equatable, Sendable {
    var sum: Double, sumOfSquares: Double, minimum: Double, maximum: Double, count: Int
    var mean: Double { count > 0 ? sum / Double(count) : 0 }
    var rms: Double { count > 0 ? (max(0, sumOfSquares) / Double(count)).squareRoot() : 0 }
    var extent: Double { max(abs(minimum), abs(maximum)) }
    var extentAboutMean: Double { max(abs(minimum - mean), abs(maximum - mean)) }
}
/// Every cell, and the interior: cells at least two from the edge, away from the zeroed edge ring.
struct RegionMoments: Equatable, Sendable {
    let all: FieldMoments
    let interior: FieldMoments
}

/// GPU statistics of one capture (D2). Pressure-indexed arrays follow `iterations`.
struct ProjectionDiagnostics: Equatable, Sendable {
    /// Pressure snapshots: the warm-start initializer (0) and after these red or black passes.
    static let iterations = [0, 1, 5, 10, 20, 40]
    let startSpeed, dye, transportedSpeed, forcedSpeed, confinedSpeed: RegionMoments
    /// The divergence texture the solver stored (half precision) and the same quantity recomputed from u*.
    let storedDivergence, divergenceBefore: RegionMoments
    let correctedSpeed, divergenceCorrected: RegionMoments
    let pressure: [RegionMoments]
    let residual: [RegionMoments]
    /// ∇·(u* − ∇pₖ): the divergence that would remain if the solver stopped after k iterations.
    let divergenceAfter: [RegionMoments]

    var velocityExtent: Double {
        [startSpeed, transportedSpeed, forcedSpeed, confinedSpeed, correctedSpeed].map(\.all.maximum).max() ?? 0
    }
    var divergenceExtent: Double { ([storedDivergence.all.extent] + divergenceAfter.map(\.all.extent)).max() ?? 0 }
    var pressureExtent: Double { pressure.map(\.all.extentAboutMean).max() ?? 0 }
}

enum ProjectionPrediction: Int, CaseIterable, Sendable {
    case nearlyAll, most, lessThanHalf
    var title: String { ["Nearly all (more than 90%)", "Most (50 to 90%)", "Less than half"][rawValue] }
    /// Classifies the interior fraction of divergence that the 40 iterations remove.
    static func observed(removedFraction f: Double) -> ProjectionPrediction { f > 0.9 ? .nearlyAll : (f >= 0.5 ? .most : .lessThanHalf) }
}

struct ProjectionLab: Equatable, Sendable {
    enum Status: Equatable, Sendable { case idle, armed, capturing, ready, unavailable }
    var shows = false
    private(set) var armed = false
    /// Step the capture starts from, once the solver has encoded it.
    private(set) var capturedFrom: Int?
    private(set) var captureGeneration: UInt64?
    private(set) var diagnostics: ProjectionDiagnostics?
    private(set) var failure: String?
    /// nil keeps the live field on the canvas.
    var stage: ProjectionStage?
    var iterationIndex = ProjectionDiagnostics.iterations.count - 1
    var prediction: ProjectionPrediction?
    var showsWhy = false
    var showsCalculation = false

    var iteration: Int { ProjectionDiagnostics.iterations[iterationIndex] }
    var status: Status {
        if failure != nil { return .unavailable }
        if diagnostics != nil { return .ready }
        if capturedFrom != nil { return .capturing }
        return armed ? .armed : .idle
    }
    mutating func arm() { clearCapture(); armed = true }
    mutating func clearCapture() { armed = false; capturedFrom = nil; captureGeneration = nil; diagnostics = nil; failure = nil }
    /// The armed capture starts with this accepted step.
    mutating func begin(fromStep step: Int, generation: UInt64) -> Bool {
        guard armed else { return false }
        armed = false; capturedFrom = step; captureGeneration = generation
        return true
    }
    /// Accepts the diagnostics of the current capture only; nil means the GPU work failed.
    mutating func accept(_ value: ProjectionDiagnostics?, fromStep step: Int, generation: UInt64) -> Bool {
        guard capturedFrom == step, captureGeneration == generation, diagnostics == nil, failure == nil else { return false }
        if let value { diagnostics = value } else { failure = ProjectionCopy.gpuFailure }
        return true
    }
    mutating func fail(_ reason: String) { armed = false; diagnostics = nil; failure = reason }
}

extension SimulationState {
    /// Lessons only: their fixed 256² grid bounds the one-step trace to 20 half-float textures (5 MiB).
    var offersProjection: Bool { mode.experiment != nil && !comparing }
    var showsProjection: Bool { offersProjection && projection.shows }
    var canArmProjection: Bool { showsProjection && canStep && !projection.armed && projection.status != .capturing }
    /// The captured stage the paused canvas shows instead of the live field.
    var projectionCanvasStage: ProjectionStage? {
        guard showsProjection, !shouldAdvance, !resetting, projection.status == .ready else { return nil }
        return projection.stage
    }
}

enum ProjectionCopy {
    static let heading = "Equation Explorer"
    static let question = "What does the pressure step correct?"
    static let prompt = "Predict: of the divergence ∇·u* inside the grid, how much do the 40 pressure iterations remove?"
    static let gpuFailure = "The GPU did not complete the capture."
    static let allocationFailure = "There was not enough GPU memory for the capture."
    static let busy = "The previous measurements were still on the GPU."
    static let canvasNote = "Pause to show a captured stage on the canvas. Capturing never changes the simulation."
    static let equations = "Incompressible flow: ∂u/∂t + (u·∇)u = −∇p + f + ν∇²u and ∇·u = 0. This solver applies the terms one after another in each step: transport, force, pressure."
    static let why = "Transport and forcing leave a velocity u* whose divergence is not zero: some cells gain fluid and others lose it. The pressure step solves ∇²p = ∇·u* and subtracts ∇p, which removes most of that divergence. The solver stops after a fixed 40 red-black iterations, far from a converged solve on a 256 × 256 grid: from a zero start the Poisson residual can even rise for the first iterations, because over-relaxation (factor 1.9) first amplifies fine-scale error, while the divergence keeps falling. Velocity and divergence are stored in half precision (pressure in single precision), and ∇·(∇p) uses a wider stencil than the solver's Laplacian, so the residual and the remaining divergence are different measures and neither reaches zero. Swirl enhancement and motion damping are numerical choices, not terms of the equations. Viscosity ν∇²u is shown for context only: this solver has no explicit viscosity, and numerical smoothing is not a calibrated viscosity."
    static let boundary = "Edge rule: velocity is set to zero in the outermost ring of cells after swirl enhancement and after the pressure correction; fields are read with edge clamping, so the pressure has a zero-gradient edge. The pressure gauge is not fixed: only differences in p matter, so p is shown relative to its mean. Initializer: the previous step's final pressure (zero after a restart)."

    static func fixed(_ value: Double, _ places: Int) -> String { LabToolCopy.fixed(value, places) }
    static func scientific(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value == 0 { return "0" }
        return abs(value) >= 0.01 && abs(value) < 1000 ? fixed(value, 4) : String(format: "%.2e", value).replacingOccurrences(of: "-", with: "−")
    }

    static func status(_ projection: ProjectionLab, step: Int, running: Bool) -> String {
        switch projection.status {
        case .idle: return running ? "Pause, then arm a capture of the next step." : "Capture next step copies every stage of one step without changing the simulation."
        case .armed: return "Armed: the next step from step \(step) will be captured. Press Step."
        case .capturing: return "Capturing step \(projection.capturedFrom ?? step) → \((projection.capturedFrom ?? step) + 1)…"
        case .ready:
            let from = projection.capturedFrom ?? 0
            return "Captured step \(from) → \(from + 1)" + (step == from + 1 ? "." : "; the simulation is now at step \(step).")
        case .unavailable: return "Capture unavailable: \(projection.failure ?? gpuFailure) Capture again to retry."
        }
    }
    /// Below this interior RMS the step has nothing meaningful to correct: it is under the resolution of the
    /// half-precision fields near 1 cell/step (2⁻¹¹ ≈ 4.9e−4) by more than two orders of magnitude.
    static let negligibleDivergence = 1e-6
    static let nothingToCorrect = "This step has almost nothing to correct: ∇·u* is below the precision of the stored fields. Step on and capture again."
    /// Interior: cells at least two from the edge. nil when there is nothing meaningful to remove.
    static func removedFraction(_ d: ProjectionDiagnostics) -> Double? {
        let before = d.divergenceBefore.interior.rms, after = d.divergenceCorrected.interior.rms
        return before > negligibleDivergence ? 1 - after / before : nil
    }
    static func summary(_ d: ProjectionDiagnostics) -> String {
        let first = d.residual.first?.all.rms ?? .nan, last = d.residual.last?.all.rms ?? .nan
        var text = "RMS divergence inside the grid: \(scientific(d.divergenceBefore.interior.rms)) before → \(scientific(d.divergenceCorrected.interior.rms)) after 40 iterations"
        if let removed = removedFraction(d) { text += " (\(fixed(100 * removed, 1))% removed)" }
        text += "."
        if removedFraction(d) == nil { text += " " + nothingToCorrect }
        text += "\nEvery cell, including the edge ring: \(scientific(d.divergenceBefore.all.rms)) → \(scientific(d.divergenceCorrected.all.rms)).\nPoisson residual RMS: \(scientific(first)) at 0 iterations → \(scientific(last)) at 40."
        return text
    }
    static func feedback(_ projection: ProjectionLab) -> String {
        guard let prediction = projection.prediction, let d = projection.diagnostics, let removed = removedFraction(d) else { return "" }
        let observed = ProjectionPrediction.observed(removedFraction: removed)
        return "You predicted: \(prediction.title.lowercased()). Measured: \(fixed(100 * removed, 1))% of the interior divergence removed" + (observed == prediction ? " — as you predicted." : ".")
    }
    static func stageReadout(_ projection: ProjectionLab) -> String {
        guard let d = projection.diagnostics, let stage = projection.stage else { return "Live field: choose a stage to show it on the paused canvas." }
        let k = projection.iterationIndex, iterations = projection.iteration
        func speed(_ m: RegionMoments) -> String { "Speed: RMS \(scientific(m.all.rms)), maximum \(scientific(m.all.maximum)) cells/step." }
        switch stage {
        case .startVelocity: return speed(d.startSpeed)
        case .transportedDye: return "Dye: total \(fixed(d.dye.all.sum, 1)), maximum \(fixed(d.dye.all.maximum, 3))."
        case .transportedVelocity: return speed(d.transportedSpeed)
        case .forcedVelocity: return speed(d.forcedSpeed)
        case .confinedVelocity: return speed(d.confinedSpeed)
        case .divergenceBefore:
            return "∇·u*: RMS \(scientific(d.divergenceBefore.interior.rms)) inside the grid, \(scientific(d.divergenceBefore.all.rms)) over every cell; largest |∇·u*| \(scientific(d.divergenceBefore.all.extent)) per step."
        case .pressure:
            let p = d.pressure[k], r = d.residual[k]
            return "Pressure after \(iterations) iteration\(iterations == 1 ? "" : "s"): mean \(scientific(p.all.mean)) (gauge), range about the mean ±\(scientific(p.all.extentAboutMean)). Poisson residual RMS \(scientific(r.all.rms))."
        case .correctedVelocity: return speed(d.correctedSpeed)
        case .divergenceAfter:
            let after = d.divergenceAfter[k], before = d.divergenceBefore.interior.rms
            let share = before > 0 ? " (\(fixed(100 * after.interior.rms / before, 1))% of before)" : ""
            return "If the solver stopped after \(iterations) iteration\(iterations == 1 ? "" : "s"): RMS divergence \(scientific(after.interior.rms)) inside the grid\(share), \(scientific(after.all.rms)) over every cell."
        }
    }
    static func scale(_ projection: ProjectionLab) -> String {
        guard let d = projection.diagnostics, let stage = projection.stage else { return "" }
        switch stage.displayKind {
        case .velocity: return "Common scale for every velocity stage: 0 to \(scientific(d.velocityExtent)) cells/step."
        case .dye: return "Dye uses the usual square-root brightness."
        case .divergence: return "Common scale for divergence before and after: ±\(scientific(d.divergenceExtent)) per step. Orange spreads out, blue converges."
        case .pressure: return "Common scale for every iteration: ±\(scientific(d.pressureExtent)) about each field's mean. Orange is higher pressure, blue lower."
        }
    }
    static func plotSummary(_ d: ProjectionDiagnostics) -> String {
        let rows = ProjectionDiagnostics.iterations.enumerated().map { index, k in
            "\(k): residual \(scientific(d.residual[index].all.rms)), divergence \(scientific(d.divergenceAfter[index].interior.rms))"
        }
        return "Iterations → Poisson residual RMS (every cell) and divergence RMS (inside the grid): " + rows.joined(separator: "; ") + "."
    }
    static let calculation = "Divergence: (∇·u)ᵢⱼ = ½(uᵢ₊₁ⱼ − uᵢ₋₁ⱼ + vᵢⱼ₊₁ − vᵢⱼ₋₁).\nPoisson equation: pᵢ₋₁ⱼ + pᵢ₊₁ⱼ + pᵢⱼ₋₁ + pᵢⱼ₊₁ − 4pᵢⱼ = (∇·u*)ᵢⱼ, one cell spacing, edge clamping.\nEach iteration updates one colour of a checkerboard: p ← p + 1.9 (p_GS − p), where p_GS is the Gauss–Seidel value.\nResidual: r = ∇·u* − ∇²p (RMS over every cell). Correction: u = u* − ½(pᵢ₊₁ⱼ − pᵢ₋₁ⱼ, pᵢⱼ₊₁ − pᵢⱼ₋₁), then the edge rule.\nStatistics are float sums on the GPU of the captured fields: half precision, except single-precision pressure."
}
