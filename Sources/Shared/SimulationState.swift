import Foundation

enum DisplayField: Int, CaseIterable {
    case density, pressure, velocity, vorticity
    var title: String { ["Dye concentration", "Pressure", "Velocity", "Vorticity"][rawValue] }
    var explanation: String {
        ["Dye marks material carried by the flow.",
         "Shows the pressure correction relative to its spatial average, in simulation units.",
         "Arrows show direction; colour shows speed.",
         "Colour distinguishes local clockwise and anticlockwise rotation."][rawValue]
    }
    var legend: String {
        ["Less dye → More dye", "Lower → Average → Higher", "Slower → Faster",
         "Clockwise (orange) → Zero → Anticlockwise (blue)"][rawValue]
    }
    var palette: [SIMD3<Float>] {
        switch self {
        case .density: return [[0,0,0], [0.02,0.32,0.85], [0.8,1,1]]
        case .velocity: return [[0.09,0.02,0.18], [0.02,0.65,0.60], [1,0.92,0.20]]
        case .pressure: return [[0.08,0.35,0.85], [0.88,0.88,0.88], [0.95,0.38,0.06]]
        case .vorticity: return [[0.95,0.38,0.06], [0.88,0.88,0.88], [0.08,0.35,0.85]]
        }
    }
    var scaleNote: String { self == .density ? "Brightness uses a square-root scale to reveal faint dye." : "Colour scale adjusts to this frame." }
}

struct DisplayOptions: Equatable {
    var arrows = false
    var particles = false
    var trails = false
}

enum SimulationMode: Equatable {
    case freePlay, experiment(ExperimentID), dyeAdvection3D
    var experiment: ExperimentID? { if case let .experiment(id) = self { return id }; return nil }
    var is3D: Bool { self == .dyeAdvection3D }
    var isLesson: Bool { self != .freePlay }
    /// The step at which this mode's lesson completes; nil for Free Play, which never completes.
    var lessonStepLimit: Int? {
        switch self {
        case .freePlay: return nil
        case .experiment: return SimulationState.lessonSteps
        case .dyeAdvection3D: return SimulationState.threeDLessonSteps
        }
    }
    static var twoDimensionalModes: [SimulationMode] { [.freePlay] + ExperimentID.allCases.map { .experiment($0) } }
    static var macModes: [SimulationMode] { twoDimensionalModes + [.dyeAdvection3D] }
    // Compatibility list for existing positional 2D selectors. Platform UI should use an explicit list.
    static var allCases: [SimulationMode] { twoDimensionalModes }
    var title: String {
        switch self {
        case .freePlay: return "Free Play"
        case let .experiment(id): return id.title
        case .dyeAdvection3D: return "3D Dye Advection"
        }
    }
}

enum ExperimentID: Int, CaseIterable {
    case advection, interactingVortices, dyeStretching
    var title: String { ["Dye carried by a flow", "Two interacting vortices", "Stretching dye by stirring"][rawValue] }
    var question: String {
        ["Where will this patch of dye travel?", "How does reversing one vortex change their motion?",
         "How can a narrow stripe spread through the fluid?"][rawValue]
    }
    var notice: String {
        ["The flow carries the dye. Change the starting speed and compare its position after the same number of steps.",
         "Compare the movement of the rotating regions when they turn in the same direction and in opposite directions.",
         "Stirring stretches and folds the stripe. Stronger stirring changes its shape more quickly. The solver also smooths fine details; this is not a measurement of molecular diffusion."][rawValue]
    }
    var adjustmentTitle: String { ["Initial flow speed", "Rotation", "Stirring strength"][rawValue] }
    var choices: [ExperimentAdjustment] {
        switch self {
        case .advection: return FlowSpeed.allCases.map { .speed($0) }
        case .interactingVortices: return RotationPair.allCases.map { .rotation($0) }
        case .dyeStretching: return StirringStrength.allCases.map { .strength($0) }
        }
    }
    var defaultAdjustment: ExperimentAdjustment {
        switch self {
        case .advection: return .speed(.normal)
        case .interactingVortices: return .rotation(.same)
        case .dyeStretching: return .strength(.normal)
        }
    }
    var defaultDisplayOptions: DisplayOptions {
        switch self {
        case .advection: return DisplayOptions(particles: true, trails: true)
        case .interactingVortices: return DisplayOptions(arrows: true)
        case .dyeStretching: return DisplayOptions()
        }
    }
    var supportsStartingOutline: Bool { self == .advection || self == .dyeStretching }
    var defaultField: DisplayField { self == .interactingVortices ? .vorticity : .density }
}
enum FlowSpeed: Float, CaseIterable { case slow = 0.5, normal = 1, fast = 1.5 }
enum RotationPair: Int, CaseIterable { case same, opposite }
enum StirringStrength: Float, CaseIterable { case gentle = 0.5, normal = 1, strong = 1.5 }
enum ExperimentAdjustment: Equatable {
    case speed(FlowSpeed), rotation(RotationPair), strength(StirringStrength)
    var title: String {
        switch self {
        case let .speed(value): return "\(value.rawValue) cells per step"
        case .rotation(.same): return "Same rotation"
        case .rotation(.opposite): return "Opposite rotation"
        case .strength(.gentle): return "Gentle"
        case .strength(.normal): return "Normal"
        case .strength(.strong): return "Strong"
        }
    }
}
enum LearningCopy {
    static let about = "These are two-dimensional qualitative simulations. Steps count solver advances, not physical time. Repeat the same settings and step count on the same device to compare. Numerical advection can smooth fields even with fading and damping set to zero. The pressure correction and boundary treatment are approximate; these are not quantitatively validated physical predictions."
    static let trails = "Trails show recent paths followed by marker particles."
    static let fading = "Zero means no explicit fading or damping. Numerical advection can still smooth the fields."
    static let adjustment = "Changing this restarts the experiment."
}

enum TuningControl: Int, CaseIterable {
    case force, dye, swirl, fade, damping
    var title: String { ["Force", "Dye", "Swirl enhancement", "Dye fading", "Motion damping"][rawValue] }
    var identifier: String { ["force", "dye", "swirl", "fade", "damping"][rawValue] }
}
struct SimulationTuning: Equatable {
    private static func bounded(_ value: Float, default fallback: Float, min lower: Float, max upper: Float) -> Float {
        value.isFinite ? Swift.min(upper, Swift.max(lower, value)) : fallback
    }
    var force: Float = 1 { didSet { force = Self.bounded(force, default: 1, min: 0, max: 2) } }
    var dye: Float = 0.8 { didSet { dye = Self.bounded(dye, default: 0.8, min: 0, max: 2) } }
    var radius: Float = 150 { didSet { radius = Self.bounded(radius, default: 150, min: 1, max: 400) } }
    var swirl: Float = 0.4 { didSet { swirl = Self.bounded(swirl, default: 0.4, min: 0, max: 2) } }
    var dyeRetention: Float = 0.998 { didSet { dyeRetention = Self.bounded(dyeRetention, default: 0.998, min: 0, max: 1) } }
    var velocityRetention: Float = 0.998 { didSet { velocityRetention = Self.bounded(velocityRetention, default: 0.998, min: 0, max: 1) } }
    // Source compatibility for older clients; production uses the independent channels.
    var retention: Float { get { dyeRetention } set { dyeRetention = newValue; velocityRetention = newValue } }
    var pressureIterations: Int = 40 { didSet { pressureIterations = Swift.min(80, Swift.max(1, pressureIterations)) } }
    static var lesson: Self {
        var result = Self(); result.dyeRetention = 1; result.velocityRetention = 1; result.swirl = 0; result.dye = 0
        return result
    }
    mutating func setPosition(_ position: Float, for control: TuningControl) {
        let defaults: [Float] = [0.5, 0.4, 0.2, 0.17, 0.17]
        let p = Self.bounded(position, default: defaults[control.rawValue], min: 0, max: 1)
        let retention: Float = p == 0.17 ? 0.998 : p < 0.17 ? 1 - 0.002 * p / 0.17 : 0.998 - 0.0075 * (p - 0.17) / 0.83
        switch control {
        case .force: force = 2 * p
        case .dye: dye = 2 * p
        case .swirl: swirl = 2 * p
        case .fade: dyeRetention = retention
        case .damping: velocityRetention = retention
        }
    }
    func position(for control: TuningControl) -> Float {
        switch control {
        case .force: return force / 2
        case .dye: return dye / 2
        case .swirl: return swirl / 2
        case .fade, .damping:
            let r = control == .fade ? dyeRetention : velocityRetention
            let p: Float = r >= 0.998 ? (1 - r) * (0.17 / 0.002) : 0.17 + (0.998 - r) * (0.83 / 0.0075)
            return Swift.min(1, Swift.max(0, p))
        }
    }
}

struct SimulationState {
    private(set) var field: DisplayField = .density
    private(set) var userPaused = false
    private(set) var inactive = false
    private(set) var mode: SimulationMode = .freePlay
    private(set) var adjustment: ExperimentAdjustment?
    private(set) var displayOptions = DisplayOptions()
    private(set) var startingOutlineEnabled = false
    private(set) var inspection3D = InspectionState3D()
    /// Fluid Lab speed-and-spin probe. Observation only: it never advances or perturbs the solver.
    private(set) var lab = LabInspection()
    /// Releases 2 and 3: material grid, streamline/trail and circulation loop. Observation only.
    private(set) var shape = ShapeLab()
    private(set) var paths = PathLab()
    private(set) var loop = LoopLab()
    /// Release 4: Equation Explorer. Observation only: its trace copies one step's stages.
    private(set) var projection = ProjectionLab()
    /// Release 5: matched A/B runs. Run B is a separate simulation owned by the Renderer.
    private(set) var comparison = ComparisonLab()
    /// Release 6: physical experiments, a separate solver owned by the Renderer. Free Play only; while open, the
    /// Free Play solver is paused and untouched.
    private(set) var physical = PhysicalLab()
    /// Presentation style; never an input to a reading.
    private(set) var style = DisplayStyle.plain
    private(set) var stepCount = 0
    private(set) var pendingSteps = 0
    private(set) var resetting = false
    var tuning = SimulationTuning()
    private var freePlayTuning = SimulationTuning()
    private var freePlayField: DisplayField = .density
    private var freePlayOptions = DisplayOptions()
    /// Length of the three 2D lessons, in accepted steps.
    static let lessonSteps = 600
    /// Length of the 3D Dye Advection lesson, in accepted steps. It equals the derivedLessonSteps
    /// measured by the evolution-visibility fixture on the shipped recipe (seed speed 0.155) under
    /// the "Larger-blob, square-root display and 3D lesson-length amendment" in
    /// docs/3d-numerical-contract.md (07-15 evidence: fade at step 300, return at step 950).
    /// Phase 9 must reconcile it with LES-05's 600 steps (ROADMAP Phase 9 handoff from 07-16).
    static let threeDLessonSteps = 1200
    var complete: Bool {
        guard let limit = mode.lessonStepLimit else { return false }
        return stepCount >= limit
    }
    var shouldAdvance: Bool { !userPaused && !inactive && !resetting && !complete }
    var canStep: Bool { userPaused && !inactive && !resetting && !complete }
    var offersStartingOutline: Bool { mode.experiment?.supportsStartingOutline == true && field == .density }
    var canToggleStartingOutline: Bool { offersStartingOutline && userPaused && stepCount > 0 && !resetting && !inactive }
    var showsStartingOutline: Bool { startingOutlineEnabled && offersStartingOutline && userPaused && stepCount > 0 && !resetting }
    @discardableResult mutating func setStartingOutline(_ enabled: Bool) -> Bool {
        guard canToggleStartingOutline, startingOutlineEnabled != enabled else { return false }
        startingOutlineEnabled = enabled
        return true
    }
    var acceptsInput: Bool { mode == .freePlay && shouldAdvance && !lab.isInspecting && !canvasToolActive }
    var offersGrid: Bool { mode == .experiment(.dyeStretching) && !comparing }
    var offersPaths: Bool { mode.experiment != nil && !comparing }
    var offersLoop: Bool { mode == .experiment(.interactingVortices) && !comparing }
    var offersStyles: Bool { !mode.is3D }
    var showsGrid: Bool { offersGrid && shape.showsGrid }
    var showsPaths: Bool { offersPaths && (paths.showsStreamline || paths.showsTrail) }
    var showsLoop: Bool { offersLoop && loop.shows }
    /// While a canvas tool is active, canvas clicks and taps go to it instead of pausing,
    /// switching views or adding dye. The probe takes precedence.
    var canvasToolActive: Bool {
        lab.isInspecting || showsLoop || (offersPaths && paths.placingSeed) || (offersGrid && shape.selectingCell)
    }
    mutating func setStyle(_ value: DisplayStyle) { guard offersStyles else { return }; style = value }
    // Material grid
    mutating func setGridShown(_ value: Bool) {
        guard offersGrid else { return }
        shape.showsGrid = value
        if !value { shape.selectingCell = false }
    }
    mutating func setSelectingCell(_ value: Bool) {
        guard offersGrid, shape.showsGrid || !value else { return }
        shape.selectingCell = value
        if value { lab.setInspecting(false); paths.placingSeed = false }
    }
    @discardableResult mutating func selectGridCell(_ cell: SIMD2<Int32>) -> Bool { offersGrid && !resetting && shape.select(cell) }
    mutating func predictShape(_ value: ShapePrediction) { guard offersGrid else { return }; shape.prediction = value }
    mutating func setShapeWhy(_ value: Bool) { shape.showsWhy = value && shape.prediction != nil }
    mutating func setShapeCalculation(_ value: Bool) { shape.showsCalculation = value }
    @discardableResult mutating func acceptGrid(_ value: CellAreaAssessment?, id: LabSnapshotID) -> Bool {
        guard showsGrid, value.map({ $0.cell == shape.cell }) ?? true else { return false }
        return shape.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Streamline and trail
    mutating func setStreamlineShown(_ value: Bool) { guard offersPaths else { return }; paths.showsStreamline = value; settlePaths() }
    mutating func setTrailShown(_ value: Bool) { guard offersPaths else { return }; paths.showsTrail = value; settlePaths() }
    private mutating func settlePaths() {
        if !paths.showsStreamline && !paths.showsTrail { paths.placingSeed = false }
    }
    mutating func setPlacingSeed(_ value: Bool) {
        guard offersPaths, showsPaths || !value else { return }
        paths.placingSeed = value
        if value { lab.setInspecting(false); shape.selectingCell = false }
    }
    @discardableResult mutating func placeSeed(_ point: SIMD2<Float>) -> Bool { offersPaths && !resetting && paths.placeSeed(point) }
    mutating func resetSeed() { guard offersPaths else { return }; paths.resetSeed(for: mode.experiment) }
    mutating func predictPath(_ value: PathPrediction) { guard offersPaths else { return }; paths.prediction = value }
    mutating func setPathWhy(_ value: Bool) { paths.showsWhy = value && paths.prediction != nil }
    mutating func setPathCalculation(_ value: Bool) { paths.showsCalculation = value }
    @discardableResult mutating func acceptPath(_ value: PathComparison?, id: LabSnapshotID) -> Bool {
        guard showsPaths else { return false }
        return paths.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Circulation loop
    mutating func setLoopShown(_ value: Bool) {
        guard offersLoop else { return }
        loop.shows = value
        if value { lab.setInspecting(false) } else { loop.showsContours = false; loop.contourExtent = nil }
    }
    mutating func setLoopCircle(_ circle: LoopCircle) { guard showsLoop, !resetting else { return }; loop.setCircle(circle) }
    mutating func applyLoopPreset(_ preset: LoopPreset) { setLoopCircle(preset.circle) }
    mutating func setLoopResolution(_ value: LoopResolution) { guard offersLoop else { return }; loop.setResolution(value) }
    /// Contours need a locked symmetric range: the current frame's curl extent, captured once.
    mutating func setContours(_ value: Bool, extent: Float?) {
        guard showsLoop else { return }
        if value, let extent, extent.isFinite, extent > 0 { loop.showsContours = true; loop.contourExtent = extent }
        else if !value { loop.showsContours = false; loop.contourExtent = nil }
    }
    mutating func predictLoop(_ value: LoopPrediction) { guard offersLoop else { return }; loop.prediction = value }
    mutating func setLoopWhy(_ value: Bool) { loop.showsWhy = value && loop.prediction != nil }
    mutating func setLoopCalculation(_ value: Bool) { loop.showsCalculation = value }
    @discardableResult mutating func acceptLoop(_ value: CirculationResult?, id: LabSnapshotID) -> Bool {
        guard showsLoop, value.map({ $0.primary.circle == loop.circle && $0.primary.resolution == loop.resolution }) ?? true else { return false }
        return loop.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Matched comparison
    /// Starting turns the other lesson tools off; the Renderer restarts both runs afterwards.
    mutating func setComparisonShown(_ value: Bool) {
        guard offersComparison || !value else { return }
        let wide = comparison.wide
        if value {
            if let lesson = mode.experiment, !ComparisonVariable.offered(for: lesson).contains(comparison.variable) {
                comparison.variable = ComparisonVariable.offered(for: lesson)[0]
            }
            comparison.shows = true; comparison.failure = nil
            lab.setInspecting(false); shape.selectingCell = false; paths.placingSeed = false
            loop.shows = false; loop.showsContours = false; loop.contourExtent = nil
            projection = ProjectionLab()
        } else {
            comparison = ComparisonLab(); comparison.wide = wide
        }
    }
    /// B could not be created: A continues alone and the reason is shown.
    mutating func failComparison(_ reason: String) {
        let wide = comparison.wide
        comparison = ComparisonLab(); comparison.wide = wide; comparison.failure = reason
    }
    /// The comparison keeps running after an explained clean restart.
    mutating func noteComparisonFailure(_ reason: String) { comparison.failure = reason }
    mutating func setComparisonVariable(_ value: ComparisonVariable) {
        guard comparing, let lesson = mode.experiment, ComparisonVariable.offered(for: lesson).contains(value) else { return }
        comparison.variable = value
    }
    mutating func setComparisonView(_ value: ComparisonView) { guard comparing else { return }; comparison.view = value }
    mutating func setComparisonWide(_ value: Bool) { comparison.wide = value }
    mutating func predictComparison(_ value: ComparisonPrediction) { guard comparing else { return }; comparison.prediction = value }
    mutating func setComparisonWhy(_ value: Bool) { comparison.showsWhy = value && comparison.prediction != nil }
    mutating func setComparisonCalculation(_ value: Bool) { comparison.showsCalculation = value }
    mutating func moveComparisonCursor(by delta: Int) { comparison.moveCursor(by: delta) }
    mutating func showLatestComparisonSample() { comparison.cursor = nil }
    @discardableResult mutating func acceptComparisonSample(_ sample: ComparisonSample, generation: UInt64) -> Bool {
        comparing && generation == lab.snapshotGeneration && comparison.append(sample, generation: generation)
    }
    // Equation Explorer
    mutating func setProjectionShown(_ value: Bool) {
        guard offersProjection || !value else { return }
        if value { projection.shows = true } else { projection = ProjectionLab() }
    }
    @discardableResult mutating func armProjection() -> Bool {
        guard canArmProjection else { return false }
        projection.arm(); return true
    }
    mutating func clearProjectionCapture() { projection.clearCapture() }
    /// Called for the accepted step the solver is about to encode; true when that step is captured.
    mutating func beginProjectionCapture(fromStep step: Int) -> Bool {
        showsProjection && projection.begin(fromStep: step, generation: lab.snapshotGeneration)
    }
    @discardableResult mutating func acceptProjection(_ value: ProjectionDiagnostics?, fromStep step: Int, generation: UInt64) -> Bool {
        guard showsProjection, generation == lab.snapshotGeneration else { return false }
        return projection.accept(value, fromStep: step, generation: generation)
    }
    mutating func failProjection(_ reason: String) { if showsProjection { projection.fail(reason) } }
    mutating func selectProjectionStage(_ stage: ProjectionStage?) { guard showsProjection else { return }; projection.stage = stage }
    mutating func selectProjectionIteration(_ index: Int) {
        guard showsProjection, ProjectionDiagnostics.iterations.indices.contains(index) else { return }
        projection.iterationIndex = index
    }
    mutating func predictProjection(_ value: ProjectionPrediction) { guard showsProjection else { return }; projection.prediction = value }
    mutating func setProjectionWhy(_ value: Bool) { projection.showsWhy = value && projection.prediction != nil }
    mutating func setProjectionCalculation(_ value: Bool) { projection.showsCalculation = value }
    /// Inspect is an explicit Free Play tool and part of Two interacting vortices.
    var offersProbe: Bool { (mode == .freePlay || mode == .experiment(.interactingVortices)) && !comparing }
    mutating func setInspecting(_ value: Bool) {
        guard offersProbe || !value else { return }
        lab.setInspecting(value)
        if value { shape.selectingCell = false; paths.placingSeed = false; loop.shows = false; loop.showsContours = false; loop.contourExtent = nil }
    }
    @discardableResult mutating func selectProbeCell(_ cell: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        guard offersProbe, !resetting else { return false }
        return lab.select(cell, grid: grid)
    }
    @discardableResult mutating func moveProbe(by delta: SIMD2<Int32>, grid: SIMD2<Int32>) -> Bool {
        guard offersProbe, lab.isInspecting, !resetting else { return false }
        return lab.move(by: delta, grid: grid)
    }
    /// Jumps to a verified lesson cell; only the vortex lesson grid has them.
    @discardableResult mutating func jumpProbe(to landmark: ProbeLandmark) -> Bool {
        guard mode == .experiment(.interactingVortices) else { return false }
        return selectProbeCell(VerifiedProbeCells.cell(landmark, vortex: lab.vortex), grid: VerifiedProbeCells.grid)
    }
    mutating func setProbeVortex(_ vortex: ProbeVortex) { lab.setVortex(vortex) }
    /// Pin pauses, then saves A once a reading represents the fully drained step.
    @discardableResult mutating func pinProbe() -> Bool {
        guard offersProbe, lab.isInspecting, lab.selection != nil, !resetting, !inactive else { return false }
        if !userPaused { userPaused = true; pendingSteps = 0 }
        lab.requestPin()
        lab.completePinIfReady(step: stepCount, pendingSteps: pendingSteps)
        return true
    }
    @discardableResult mutating func acceptProbe(_ outcome: ProbeOutcome) -> Bool {
        guard lab.accept(outcome) else { return false }
        lab.completePinIfReady(step: stepCount, pendingSteps: pendingSteps)
        return true
    }
    /// Resize or replaced resources: outstanding measurements become obsolete.
    mutating func invalidateLabSnapshots(grid: SIMD2<Int32>?) { lab.invalidateSnapshots(grid: grid) }
    mutating func setScaleLock(_ field: LabScaleField, locked: Bool) { lab.setScale(field, locked: locked) }
    mutating func predictProbe(_ value: ProbePrediction) { lab.predict(value) }
    mutating func advanceProbeStage() { lab.advanceStage() }
    mutating func setProbeCalculation(_ value: Bool) { lab.setShowsCalculation(value) }
    mutating func predictRotation(_ value: RotationPrediction) { lab.predictRotation(value) }
    var status: String { complete ? "Experiment complete. Restart to compare." : "Step \(stepCount)" }
    mutating func nextField() {
        guard !mode.is3D else { return }
        field = DisplayField(rawValue: (field.rawValue + 1) % DisplayField.allCases.count)!
    }
    mutating func selectField(_ field: DisplayField) {
        guard !mode.is3D else { return }
        self.field = field
    }
    mutating func setDisplayOptions(_ options: DisplayOptions) {
        guard !mode.is3D else { return }
        displayOptions = options
    }
    mutating func setInspection3D(_ inspection: InspectionState3D) {
        guard mode.is3D else { return }
        inspection3D = inspection
    }
    mutating func togglePause() {
        guard !complete else { return }
        userPaused.toggle()
        if !userPaused { pendingSteps = 0; lab.clearPinned() }
    }
    @discardableResult mutating func requestSingleStep() -> Bool {
        guard canStep else { return false }
        if let limit = mode.lessonStepLimit, pendingSteps >= limit - stepCount { return false }
        pendingSteps += 1; return true
    }
    mutating func cancelPendingSteps() { pendingSteps = 0 }
    // Called once for each encoded step, independently of drawable availability.
    @discardableResult mutating func consumeStep() -> Bool {
        guard shouldAdvance || (canStep && pendingSteps > 0) else { return false }
        if userPaused { pendingSteps -= 1 }
        stepCount += 1
        lab.stepAccepted()
        if complete { userPaused = true; pendingSteps = 0 }
        return true
    }
    mutating func resignActive() { inactive = true; pendingSteps = 0 }
    mutating func becomeActive() { inactive = false }
    mutating func resetTuning() {
        guard !mode.is3D else { return }
        tuning = mode == .freePlay ? SimulationTuning() : .lesson
    }
    mutating func beginReset() {
        resetting = true; pendingSteps = 0; stepCount = 0; if mode.isLesson { userPaused = true }
        lab.invalidateSnapshots(grid: nil)
        shape.result.clear(); paths.result.clear(); loop.result.clear()
        projection.clearCapture()
        comparison.clearHistory(generation: lab.snapshotGeneration)
    }
    mutating func finishReset() { resetting = false }
    mutating func selectMode(_ mode: SimulationMode) {
        if self.mode == .freePlay { freePlayTuning = tuning; freePlayField = field; freePlayOptions = displayOptions }
        self.mode = mode
        startingOutlineEnabled = false
        lab.resetForModeChange()
        shape = ShapeLab(); loop = LoopLab(); paths = PathLab(); paths.resetSeed(for: mode.experiment); projection = ProjectionLab()
        let wide = comparison.wide; comparison = ComparisonLab(); comparison.wide = wide
        physical = PhysicalLab()
        if let lesson = mode.experiment {
            adjustment = lesson.defaultAdjustment; tuning = .lesson
            field = lesson.defaultField; displayOptions = lesson.defaultDisplayOptions; userPaused = true
        } else if mode.is3D {
            adjustment = nil; userPaused = true; inspection3D = InspectionState3D()
        } else {
            adjustment = nil; tuning = freePlayTuning; field = freePlayField; displayOptions = freePlayOptions; userPaused = false
        }
        beginReset()
    }
    // Physical experiments
    var offersPhysical: Bool { mode == .freePlay }
    var showsPhysical: Bool { offersPhysical && physical.shows }
    /// Opening pauses Free Play (pending steps are dropped) and turns off the tools that act on it; closing leaves
    /// Free Play paused at the same step.
    mutating func setPhysicalShown(_ value: Bool) {
        guard offersPhysical || !value else { return }
        if value {
            userPaused = true; pendingSteps = 0
            lab.setInspecting(false); shape.selectingCell = false; paths.placingSeed = false
            physical.shows = true; physical.restart()
        } else {
            let experiment = physical.experiment
            physical = PhysicalLab(); physical.choose(experiment)
        }
    }
    mutating func failPhysical(_ reason: String) { physical = PhysicalLab(); physical.failure = reason }
    mutating func choosePhysicalExperiment(_ value: PhysicalExperiment) { guard showsPhysical else { return }; physical.choose(value) }
    mutating func choosePhysicalViscosity(_ index: Int) { guard showsPhysical else { return }; physical.chooseViscosity(index) }
    mutating func choosePhysicalResolution(_ index: Int) { guard showsPhysical else { return }; physical.chooseResolution(index) }
    mutating func setPhysicalRunning(_ value: Bool) { guard showsPhysical, !physical.finished || !value else { return }; physical.running = value }
    mutating func restartPhysical() { guard showsPhysical else { return }; physical.restart() }
    mutating func predictPhysical(_ index: Int) {
        guard showsPhysical, physical.experiment.predictions.indices.contains(index) else { return }
        physical.prediction = index
    }
    mutating func setPhysicalWhy(_ value: Bool) { physical.showsWhy = value }
    mutating func setPhysicalCalculation(_ value: Bool) { physical.showsCalculation = value }
    mutating func setPhysicalLegacy(_ value: Bool) { physical.showsLegacy = value }
    @discardableResult mutating func acceptPhysical(_ sample: PhysicalSample, generation: UInt64) -> Bool {
        guard showsPhysical else { return false }
        return physical.accept(sample, generation: generation)
    }

    @discardableResult mutating func setExperimentAdjustment(_ value: ExperimentAdjustment) -> Bool {
        guard let lesson = mode.experiment, lesson.choices.contains(value) else { return false }
        adjustment = value; beginReset(); return true
    }
}
