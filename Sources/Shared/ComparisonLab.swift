import Foundation

// Fluid Lab E1–E3: matched-experiment state, copy and panel section. Pure value types; the Renderer owns run B.

enum ComparisonVariable: Int, CaseIterable, Sendable {
    case initialSpeed, rotation, pressureIterations
    var title: String { ["Initial speed", "Rotation", "Pressure iterations"][rawValue] }
    static func offered(for lesson: ExperimentID) -> [ComparisonVariable] {
        switch lesson {
        case .advection: return [.initialSpeed, .pressureIterations]
        case .interactingVortices: return [.rotation, .pressureIterations]
        case .dyeStretching: return [.pressureIterations]
        }
    }
}

/// The two runs' settings. Exactly one of adjustment or pressure passes differs, except for the
/// identical setup used to check that equal runs agree.
struct ComparisonSetup: Equatable, Sendable {
    static let reducedPressurePasses = 10
    /// Equals the solver's production pass count (checked by the state tests); kept here so this file needs no Metal.
    static let productionPressurePasses = 40
    let lesson: ExperimentID
    let variable: ComparisonVariable?
    let adjustmentA: ExperimentAdjustment
    let adjustmentB: ExperimentAdjustment
    let pressurePassesA: Int
    let pressurePassesB: Int

    /// A keeps the lesson's current adjustment and the production 40 iterations; B changes `variable` only.
    static func make(lesson: ExperimentID, adjustment: ExperimentAdjustment, variable: ComparisonVariable) -> ComparisonSetup? {
        guard ComparisonVariable.offered(for: lesson).contains(variable) else { return nil }
        let full = productionPressurePasses
        switch (variable, adjustment) {
        case (.initialSpeed, .speed(let speed)):
            return ComparisonSetup(lesson: lesson, variable: variable, adjustmentA: adjustment,
                                   adjustmentB: .speed(speed == .normal ? .fast : .normal), pressurePassesA: full, pressurePassesB: full)
        case (.rotation, .rotation(let pair)):
            return ComparisonSetup(lesson: lesson, variable: variable, adjustmentA: adjustment,
                                   adjustmentB: .rotation(pair == .same ? .opposite : .same), pressurePassesA: full, pressurePassesB: full)
        case (.pressureIterations, _):
            return ComparisonSetup(lesson: lesson, variable: variable, adjustmentA: adjustment, adjustmentB: adjustment,
                                   pressurePassesA: full, pressurePassesB: reducedPressurePasses)
        default: return nil
        }
    }
    static func identical(lesson: ExperimentID, adjustment: ExperimentAdjustment) -> ComparisonSetup {
        ComparisonSetup(lesson: lesson, variable: nil, adjustmentA: adjustment, adjustmentB: adjustment,
                        pressurePassesA: productionPressurePasses, pressurePassesB: productionPressurePasses)
    }
    /// The same runs with A and B exchanged.
    var swapped: ComparisonSetup {
        ComparisonSetup(lesson: lesson, variable: variable, adjustmentA: adjustmentB, adjustmentB: adjustmentA,
                        pressurePassesA: pressurePassesB, pressurePassesB: pressurePassesA)
    }
}

enum ComparisonPane: Sendable { case a, b, difference }

/// One accepted step of both runs. Pairs are (A, B). Sums run over every cell (ΔA = 1 cell²), edge ring included.
struct ComparisonSample: Equatable, Sendable {
    /// Step 0 plus one entry per accepted lesson step.
    static let historyCapacity = SimulationState.lessonSteps + 1
    let step: Int
    /// ½ Σ |u|² ΔA.
    let energy: SIMD2<Double>
    /// ½ Σ ω² ΔA with the solver's final curl.
    let enstrophy: SIMD2<Double>
    /// ½ Σ ω² ΔA over cells at least two from the edge.
    let interiorEnstrophy: SIMD2<Double>
}

enum ComparisonView: Int, CaseIterable, Sendable {
    case sideBySide, a, b, difference
    var title: String { ["Side by side", "A", "B", "A − B"][rawValue] }
    var panes: [ComparisonPane] {
        switch self {
        case .sideBySide: return [.a, .b, .difference]
        case .a: return [.a]
        case .b: return [.b]
        case .difference: return [.difference]
        }
    }
}

enum ComparisonPrediction: Int, CaseIterable, Sendable {
    case higher, same, lower
    var title: String { ["B higher", "About the same (within 5%)", "B lower"][rawValue] }
    static func observed(ratio: Double) -> ComparisonPrediction { ratio > 1.05 ? .higher : (ratio < 0.95 ? .lower : .same) }
}

struct ComparisonLab: Equatable, Sendable {
    var shows = false
    var variable: ComparisonVariable = .pressureIterations
    var view: ComparisonView = .sideBySide
    /// Set by the Renderer from the drawable: side by side needs a canvas at least 1.2 times as wide as tall.
    var wide = true
    var prediction: ComparisonPrediction?
    var showsWhy = false
    var showsCalculation = false
    /// nil follows the latest sample.
    var cursor: Int?
    private(set) var history: [ComparisonSample] = []
    private(set) var historyGeneration: UInt64?
    /// Why the comparison stopped or could not start; A keeps running alone.
    var failure: String?

    var effectiveView: ComparisonView { !wide && view == .sideBySide ? .a : view }
    var shownSample: ComparisonSample? {
        guard let last = history.last else { return nil }
        guard let cursor else { return last }
        return history[min(max(0, cursor), history.count - 1)]
    }
    mutating func clearHistory(generation: UInt64) { history = []; historyGeneration = generation; cursor = nil }
    /// Accepts the next contiguous sample of the current generation only; at most 601 per side.
    mutating func append(_ sample: ComparisonSample, generation: UInt64) -> Bool {
        guard generation == historyGeneration, sample.step == history.count, history.count < ComparisonSample.historyCapacity else { return false }
        history.append(sample); return true
    }
    mutating func moveCursor(by delta: Int) {
        guard !history.isEmpty else { return }
        let next = (cursor ?? history.count - 1) + delta
        cursor = next >= history.count - 1 ? nil : max(0, next)
    }
}

extension SimulationState {
    var offersComparison: Bool { mode.experiment != nil }
    var offersSwirl: Bool { mode == .freePlay && !showsPhysical && !prescribed.shows && inks.release == nil }
    var comparing: Bool { (offersComparison || offersSwirl) && comparison.shows }
    var comparisonSetup: ComparisonSetup? {
        guard comparing, let lesson = mode.experiment, let adjustment else { return nil }
        return ComparisonSetup.make(lesson: lesson, adjustment: adjustment, variable: comparison.variable)
    }
}

enum ComparisonCopy {
    static let heading = "Compare two runs"
    static let question = "Which change caused that difference?"
    static let prompt = "Predict: by the end of the lesson, B's kinetic energy compared with A's is…"
    static let allocationFailure = "There was not enough GPU memory for a second run. A continues on its own."
    static let sampleFailure = "A comparison step did not complete on the GPU, so both runs restarted together."
    static let help = "Both runs start from the same recipe and advance together, one step each per accepted step. Changing the lesson setting or the compared parameter restarts both. Hand input, probes and other tools are off while comparing."
    static let why = "Everything except the one parameter is identical: the same recipe, grid, step count and settings. So any difference between A and B at the same step was caused by that parameter (and by its effects on later steps). Kinetic energy ½Σ|u|²ΔA measures how much motion there is; enstrophy ½Σω²ΔA measures how much spin. Neither is conserved here: the solver has no explicit viscosity, and numerical smoothing removes energy and enstrophy over time."
    /// Pressure iterations: B's growth is an instability of the solver's shortcut, not physics and not merely leftover divergence.
    static let pressureWhy = "Pressure iterations: B is not a different fluid. Each step's pressure solve starts from the previous step's pressure and over-relaxes every update by a factor of 1.9. That shortcut is stable only with enough iterations per step, about 21 at this setting. With 10, the part of the pressure the solve fails to correct comes back with the opposite sign on the next step and grows, so within about 60 steps B fills with grid-scale noise. The same happens in every lesson, and B's energy and enstrophy rise to a level set by the solver, not by the recipe. This is a numerical instability, not physics. A's 40 iterations are about twice the limit and stay stable."
    static func why(_ variable: ComparisonVariable?) -> String { variable == .pressureIterations ? why + "\n" + pressureWhy : why }
    static let calculation = "Energy E = ½ Σ |u|² ΔA and enstrophy Z = ½ Σ ω² ΔA over every cell, ΔA = 1 cell², the edge ring included (its velocity is zero). ω is the solver's final curl ½(∂v/∂x − ∂u/∂y) by central differences with edge clamping. Units: cells⁴/step² for E and cells²/step² for Z. Reduced on the GPU after every accepted step; at most 601 entries per run (steps 0 to 600). Paused redraws add nothing."

    static func fixed(_ value: Double, _ places: Int) -> String { LabToolCopy.fixed(value, places) }
    static func number(_ value: Double) -> String { ProjectionCopy.scientific(value) }

    static func setup(_ s: ComparisonSetup?) -> String {
        guard let s else { return "This lesson's setting cannot be compared with the chosen parameter." }
        let a = "A: \(s.adjustmentA.title), \(s.pressurePassesA) pressure iterations."
        switch s.variable {
        case .initialSpeed?: return a + " B: the same except initial speed \(s.adjustmentB.title)."
        case .rotation?: return a + " B: the same except \(s.adjustmentB.title.lowercased())."
        case .pressureIterations?: return a + " B: the same except \(s.pressurePassesB) pressure iterations, fewer than the solver needs to stay stable (about 21). Both use the lesson's speed and setting; only the solver changes."
        case nil: return a + " B: identical."
        }
    }
    static func layout(_ comparison: ComparisonLab, field: DisplayField) -> String {
        let order: String
        switch comparison.effectiveView {
        case .sideBySide: order = "Left: A · middle: B · right: A − B."
        case .a: order = comparison.wide || comparison.view == .a ? "Showing A." : "Showing A; side by side needs a wider canvas."
        case .b: order = "Showing B."
        case .difference: order = "Showing A − B."
        }
        let sign: String
        switch field {
        case .density: sign = "A − B: orange where A has more dye, blue where B has more (range ±1)."
        case .pressure: sign = "A − B: each run's pressure relative to its own mean; orange where A is higher."
        case .velocity: sign = "A − B: colour is the speed of the vector difference."
        case .vorticity: sign = "A − B: orange where A turns more clockwise than B, blue where more anticlockwise."
        }
        let difference = field == .velocity ? "Difference scale: 0 to the shared speed maximum." :
            (field == .density ? "Difference scale: ±1." : "Difference scale: ± the shared field extent.")
        return order + " A and B share one colour range for this field. " + sign + " " + difference
    }
    static func readout(_ comparison: ComparisonLab, step: Int) -> String {
        guard let sample = comparison.shownSample else { return "Sampling…" }
        let cursor = comparison.cursor == nil ? "Step \(sample.step) (latest; both runs at step \(step))" : "Step \(sample.step) of \(comparison.history.count - 1) recorded"
        let e = sample.energy, z = sample.enstrophy
        return "\(cursor)\nEnergy: A \(number(e.x)) · B \(number(e.y)) · A − B \(number(e.x - e.y)) cells⁴/step²\nEnstrophy: A \(number(z.x)) · B \(number(z.y)) · A − B \(number(z.x - z.y)) cells²/step²"
    }
    static func feedback(_ comparison: ComparisonLab) -> String {
        guard let prediction = comparison.prediction, let last = comparison.history.last, last.energy.x > 0 else { return "" }
        let ratio = last.energy.y / last.energy.x
        let observed = ComparisonPrediction.observed(ratio: ratio)
        let when = last.step >= SimulationState.lessonSteps ? "At step \(last.step)" : "So far, at step \(last.step)"
        return "You predicted: \(prediction.title). \(when), B's energy is \(fixed(ratio, 3)) × A's" + (observed == prediction ? " — as you predicted." : ".")
    }
    static func plotSummary(_ history: [ComparisonSample], name: String, _ value: (ComparisonSample) -> SIMD2<Double>) -> String {
        let rows = history.filter { $0.step % 100 == 0 || $0.step == history.last?.step }.map {
            "step \($0.step): A \(number(value($0).x)), B \(number(value($0).y))"
        }
        return "\(name) by step: " + rows.joined(separator: "; ") + "."
    }
}
