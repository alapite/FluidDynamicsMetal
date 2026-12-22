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

struct ScientificScale: Equatable, Sendable {
    var mode = 0 // auto, lock, manual
    var extent: Float = 1
    var count = 8
    var spacing: Float = 0
    var fixed: Float { mode == 0 ? 0 : extent }
}

struct ScientificFields: Equatable, Sendable {
    var enabled = false
    var failed = false
    var contours = true
    var anatomy = false
    var preset: Float?
    var scales = Array(repeating: ScientificScale(), count: 5)
    var peak: Float?
    var sampled: LabSnapshotID?
    var revision: UInt64 = 0
    var truncated = false
    mutating func invalidate() { revision &+= 1; peak = nil; sampled = nil; truncated = false }
}

struct DisplayOptions: Equatable {
    var arrows = false
    var particles = false
    var trails = false
}

enum SimulationMode: Equatable {
    case freePlay, experiment(ExperimentID), dyeAdvection3D, vortexRing3D
    var experiment: ExperimentID? { if case let .experiment(id) = self { return id }; return nil }
    var is3D: Bool { self == .dyeAdvection3D || self == .vortexRing3D }
    var isLesson: Bool { self != .freePlay }
    /// The step at which this mode's lesson completes; nil for Free Play, which never completes.
    var lessonStepLimit: Int? {
        switch self {
        case .freePlay: return nil
        case .experiment: return SimulationState.lessonSteps
        case .dyeAdvection3D: return SimulationState.threeDLessonSteps
        case .vortexRing3D: return 120
        }
    }
    static var twoDimensionalModes: [SimulationMode] { [.freePlay] + ExperimentID.allCases.map { .experiment($0) } }
    static var macModes: [SimulationMode] { twoDimensionalModes + [.dyeAdvection3D, .vortexRing3D] }
    // Compatibility list for existing positional 2D selectors. Platform UI should use an explicit list.
    static var allCases: [SimulationMode] { twoDimensionalModes }
    var title: String {
        switch self {
        case .freePlay: return "Free Play"
        case let .experiment(id): return id.title
        case .dyeAdvection3D: return "3D Dye Advection"
        case .vortexRing3D: return "3D Vortex Ring"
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
    private(set) var magnifying = false
    private(set) var operatorPrediction: Int?
    mutating func predictOperator(_ index: Int) {
        if (0...2).contains(index) { operatorPrediction = index }
    }
    private(set) var operatorGlyph = 0
    mutating func selectGlyph(_ index: Int) { if (0...2).contains(index) { operatorGlyph = index } }
    var measuresOperators: Bool { magnifying && showsProbe && workspaceView == .investigate && !panelsHidden }
    private(set) var traceUnavailable = false
    private(set) var operatorTerm = OperatorTerm.acceleration
    mutating func selectOperatorTerm(_ index: Int) {
        if let term = OperatorTerm(rawValue: index) { operatorTerm = term }
    }
    mutating func setTraceUnavailable(_ value: Bool) { traceUnavailable = value }
    mutating func setMagnifying(_ on: Bool) { magnifying = on; traceUnavailable = false }
    /// Releases 2 and 3: material grid, streamline/trail and circulation loop. Observation only.
    private(set) var shape = ShapeLab()
    private(set) var paths = PathLab()
    private(set) var history = FlowHistory()
    mutating func configureHistory(_ enabled: Bool, failed: Bool = false) { history.configure(enabled, failed: failed) }
    mutating func selectMetric(_ metric: HistoryMetric) { history.metric = metric }
    mutating func moveHistoryCursor(_ delta: Int?) { history.moveCursor(delta) }
    mutating func setDyeBaseline() { history.setBaseline(step: stepCount) }
    mutating func reserveHistory(injected: Bool) -> FlowHistory.Entry? {
        history.reserve(generation: lab.snapshotGeneration, step: stepCount, grid: grid.grid, injected: injected)
    }
    mutating func finishHistory(_ entry: FlowHistory.Entry, _ values: FlowValues?) -> Bool {
        guard lab.snapshotGeneration == entry.id.generation, entry.grid == grid.grid else { return false }
        return history.finish(entry,values)
    }
    private(set) var loop = LoopLab()
    private(set) var science = ScientificFields()
    var scientificIndex: Int { science.anatomy ? 4 : field.rawValue }
    var quantitativeDisplay: Bool { science.enabled && supports(.probe) && projectionCanvasStage == nil }
    var displayLegend: String {
        if prescribed.shows { return prescribed.legend }
        if displaysInks { return inks.view == 0 ? "Turquoise A + amber B · linear light" : "Black 0 → white 1 dye" }
        guard quantitativeDisplay else { return field.legend + "\n" + field.scaleNote }
        let key = ["Dark → light: dye","Blue − / orange +: relative pressure","Dark → light: speed",
                   "Orange − / blue +: curl","Blue − rotation / orange + strain: W"][scientificIndex]
        return key + "\nLinear scale · stripes mark clipping"
    }
    var scienceID: LabSnapshotID { .init(generation: lab.snapshotGeneration, step: stepCount, selection: science.revision) }
    mutating func adjustScience(_ change: (inout ScientificFields) -> Void) {
        change(&science); science.invalidate()
    }
    mutating func publishScience(_ peak: Float?, truncated: Bool, id: LabSnapshotID) {
        guard science.enabled, id.generation == lab.snapshotGeneration, id.selection == science.revision,
              id.step >= (science.sampled?.step ?? -1) else { return }
        science.peak = peak; science.sampled = id; science.truncated = truncated
    }
    /// Release 4: Equation Explorer. Observation only: its trace copies one step's stages.
    private(set) var projection = ProjectionLab()
    /// Release 5: matched A/B runs. Run B is a separate simulation owned by the Renderer.
    private(set) var comparison = ComparisonLab()
    /// Release 6: physical experiments, a separate solver owned by the Renderer. Free Play only; while open, the
    /// Free Play solver is paused and untouched.
    private(set) var physical = PhysicalLab()
    var prescribed = PrescribedLab()
    mutating func openPrescribed() {
        guard mode == .freePlay, !showsPhysical else { return }
        userPaused = true; pendingSteps = 0
        prescribed.shows = true
    }
    /// Presentation style; never an input to a reading.
    private(set) var style = DisplayStyle.plain
    private(set) var licStatus = ""
    mutating func reportLIC(_ message: String) { licStatus = message }
    private(set) var inks = InkLab()
    private(set) var playback = PlaybackClock()
    mutating func setPlayback(_ divisor: Int) { if labSession == .legacy2D { playback.set(divisor) } }
    mutating func playbackTick() -> Bool { !shouldAdvance || labSession != .legacy2D || playback.tick() }
    mutating func setBloom(_ divisor: Int, failed: Bool = false) {
        inks.bloom = divisor; inks.bloomFailed = failed
    }
    mutating func setExposure(_ value: Float) { inks.exposure = min(4,max(0.25,value)) }
    var displaysInks: Bool { mode == .freePlay && !showsPhysical && inks.release != nil && field == .density && !science.enabled }
    mutating func releaseInks(_ on: Bool, failed: Bool = false, reveal: Bool = true) {
        inks.release = on ? stepCount : nil; inks.failed = failed
        if !on { inks.bloom = 0; inks.bloomFailed = false }
        inks.totals.bumpSelection()
        if on && reveal { field = .density; science.enabled = false; science.preset = nil }
    }
    mutating func selectInk(_ channel: Int) { inks.channel = channel }
    mutating func viewInk(_ view: Int) {
        inks.view = view; field = .density; science.enabled = false; science.preset = nil
    }
    var inkID: LabSnapshotID { .init(generation:lab.snapshotGeneration,step:stepCount,selection:inks.totals.selection) }
    mutating func acceptInks(_ value: InkTotals?, id: LabSnapshotID) -> Bool {
        inks.release != nil && inks.totals.accept(value,id:id,generation:lab.snapshotGeneration)
    }
    /// V1.4: which reversible view of the current scene the panels show. Never touches the simulation, field or step.
    private(set) var workspaceView: WorkspaceView = .explore
    /// V1.4: every instrument panel hidden; transport, the view choice and this switch stay reachable.
    private(set) var panelsHidden = false
    /// V1.4 Learn view in Free Play: the learner's prediction for "where is spin greatest?".
    private(set) var learnPrediction: ProbePrediction?
    /// V1.2: the single owner of canvas pointer input. Tool visibility is independent of it.
    private(set) var inputOwner: CanvasInputOwner = .brush
    /// V1.1: the legacy 2D solver grid the canvas tools measure (Free Play: view bounds in points; lessons: 256²).
    private(set) var grid = GridGeometry2D.lesson
    /// V1.3: a visible explanation of the last automatic tool change, such as "Grid resized"; cleared by the next
    /// explicit tool action, reset or mode change.
    private(set) var toolNotice: String?
    /// V1.3: an optional tool whose resources could not be allocated, with the reason. The fluid is unaffected.
    private(set) var toolFailures: [CanvasTool: String] = [:]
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
    var acceptsInput: Bool { mode == .freePlay && shouldAdvance && inputOwner == .brush }
    /// The session the legacy canvas tools would act on (V1.2 capability table input).
    var labSession: LabSession {
        if mode.is3D { return .volume3D }
        if comparing { return .comparison }
        if showsPhysical { return .physical }
        if prescribed.shows { return .prescribed }
        return .legacy2D
    }
    func supports(_ tool: CanvasTool) -> Bool { CanvasToolCapabilities.supports(tool, in: labSession) }
    /// Why a supported tool cannot run on the current grid, or nil when it can.
    func unavailableReason(_ tool: CanvasTool) -> String? {
        guard supports(tool) else { return nil }
        if let failure = toolFailures[tool] { return failure }
        return CanvasToolCapabilities.marginReason(tool, grid: grid)
    }
    func offers(_ tool: CanvasTool) -> Bool { supports(tool) }
    var offersGrid: Bool { supports(.grid) }
    var offersPaths: Bool { supports(.paths) }
    var offersLoop: Bool { supports(.loop) }
    var offersStyles: Bool { !mode.is3D }
    var showsGrid: Bool { offersGrid && shape.showsGrid }
    var showsPaths: Bool { offersPaths && (paths.showsStreamline || paths.showsTrail || paths.showsStreak) }
    var showsLoop: Bool { offersLoop && loop.shows }
    var showsProbe: Bool { offersProbe && lab.isInspecting }
    /// Lesson-specific predictions and presets; Free Play shows readings immediately.
    var gridHasLesson: Bool { mode == .experiment(.dyeStretching) }
    var pathsHaveLesson: Bool { mode.experiment != nil }
    var loopHasLesson: Bool { mode == .experiment(.interactingVortices) }
    /// While a canvas tool owns input, canvas clicks and taps go to it instead of pausing, switching views or adding dye.
    var canvasToolActive: Bool { inputOwner != .brush }
    var probeOwnsInput: Bool { inputOwner == .probe && showsProbe }
    /// Input owners whose tools are visible, for the "Canvas input" control; brush is always first.
    var availableInputOwners: [CanvasInputOwner] {
        var owners: [CanvasInputOwner] = [.brush]
        if showsProbe { owners.append(.probe) }
        if showsGrid { owners.append(.gridCell) }
        if showsPaths { owners.append(.seed) }
        if showsLoop { owners.append(.loop) }
        return owners
    }
    /// Gives canvas input to one owner. The previous owner's gesture ends (the renderer clears queued brush contacts);
    /// its overlay and readings stay. An owner whose tool is hidden falls back to the brush.
    mutating func setInputOwner(_ owner: CanvasInputOwner) {
        let target = availableInputOwners.contains(owner) ? owner : .brush
        inputOwner = target
        shape.selectingCell = target == .gridCell
        paths.placingSeed = target == .seed
    }
    /// Re-validates the owner after a visibility or session change.
    private mutating func settleInputOwner() { setInputOwner(inputOwner) }
    mutating func setStyle(_ value: DisplayStyle) { guard offersStyles else { return }; style = value }
    // V1.4 navigation
    mutating func setWorkspaceView(_ value: WorkspaceView) { guard !mode.is3D else { return }; workspaceView = value }
    mutating func setPanelsHidden(_ value: Bool) { panelsHidden = value }
    mutating func predictLearn(_ value: ProbePrediction) { guard mode == .freePlay else { return }; learnPrediction = value }
    private mutating func noteToolAction() { toolNotice = nil }
    /// Records an allocation failure: the tool stays hidden and says why; showing it again retries.
    mutating func failTool(_ tool: CanvasTool, reason: String) {
        toolFailures[tool] = reason
        switch tool {
        case .grid: shape.showsGrid = false
        case .paths: paths.showsStreamline = false; paths.showsTrail = false; paths.showsStreak = false
        case .loop: loop.shows = false
        case .probe: lab.setInspecting(false)
        }
        settleInputOwner()
    }
    private mutating func canShow(_ tool: CanvasTool) -> Bool {
        guard supports(tool), CanvasToolCapabilities.marginReason(tool, grid: grid) == nil else { return false }
        toolFailures[tool] = nil; noteToolAction(); return true
    }
    // Material grid
    mutating func setGridShown(_ value: Bool) {
        guard offersGrid, !value || canShow(.grid) else { return }
        shape.showsGrid = value
        settleInputOwner()
    }
    /// The lattice was released at `step` (reset, first show in Free Play, explicit release or resize).
    mutating func noteGridReleased(step: Int, layout: MaterialLatticeLayout) {
        history.changeCell()
        shape.releaseStep = step
        shape.initialCellArea = Double(layout.cellSize * layout.cellSize)
        shape.result.clear()
    }
    mutating func setSelectingCell(_ value: Bool) {
        guard offersGrid, shape.showsGrid || !value else { return }
        if value { setInputOwner(.gridCell) } else if inputOwner == .gridCell { setInputOwner(.brush) }
    }
    @discardableResult mutating func selectGridCell(_ cell: SIMD2<Int32>) -> Bool {
        let previous = shape.cell
        guard offersGrid && !resetting && shape.select(cell) else { return false }
        if cell != previous { history.changeCell() }
        return true
    }
    mutating func predictShape(_ value: ShapePrediction) { guard gridHasLesson else { return }; shape.prediction = value }
    mutating func setShapeWhy(_ value: Bool) { shape.showsWhy = value && shape.prediction != nil }
    mutating func setShapeCalculation(_ value: Bool) { shape.showsCalculation = value }
    @discardableResult mutating func acceptGrid(_ value: CellAreaAssessment?, id: LabSnapshotID) -> Bool {
        guard showsGrid, value.map({ $0.cell == shape.cell }) ?? true else { return false }
        return shape.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Streamline and trail
    mutating func setStreamlineShown(_ value: Bool) {
        guard offersPaths, !value || canShow(.paths) else { return }
        paths.showsStreamline = value; settleInputOwner()
    }
    mutating func setTrailShown(_ value: Bool) {
        guard offersPaths, !value || canShow(.paths) else { return }
        paths.showsTrail = value; settleInputOwner()
    }
    mutating func setStreakShown(_ value: Bool, failed: Bool = false) {
        guard offersPaths, !value || canShow(.paths) else { return }
        paths.showsStreak = value && !failed
        paths.streakFailure = failed
        if paths.showsStreak && paths.streakStart == nil { paths.streakStart = stepCount }
        settleInputOwner()
    }
    mutating func noteStreakReset() {
        if paths.streakStart != nil { paths.streakStart = stepCount }
    }
    mutating func setPlacingSeed(_ value: Bool) {
        guard offersPaths, showsPaths || !value else { return }
        if value { setInputOwner(.seed) } else if inputOwner == .seed { setInputOwner(.brush) }
    }
    @discardableResult mutating func placeSeed(_ point: SIMD2<Float>) -> Bool {
        offersPaths && !resetting && paths.placeSeed(point, geometry: grid)
    }
    mutating func resetSeed() { guard offersPaths else { return }; paths.resetSeed(for: mode.experiment, geometry: grid) }
    mutating func predictPath(_ value: PathPrediction) { guard pathsHaveLesson else { return }; paths.prediction = value }
    mutating func setPathWhy(_ value: Bool) { paths.showsWhy = value && paths.prediction != nil }
    mutating func setPathCalculation(_ value: Bool) { paths.showsCalculation = value }
    @discardableResult mutating func acceptPath(_ value: PathComparison?, id: LabSnapshotID) -> Bool {
        guard showsPaths else { return false }
        return paths.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Circulation loop
    /// Showing the loop makes it the active editor (it takes over from Inspect, as before); a probe reading stays visible.
    mutating func setLoopShown(_ value: Bool) {
        guard offersLoop, !value || canShow(.loop) else { return }
        loop.shows = value
        if value { setInputOwner(.loop) } else { settleInputOwner() }
    }
    mutating func setLoopCircle(_ circle: LoopCircle) { guard showsLoop, !resetting else { return }; loop.setCircle(circle) }
    var loopCircleValid: Bool { loop.polygon?.closed ?? loop.circle.isValid(in: grid) }
    mutating func setPolygon(_ on: Bool) {
        guard showsLoop else { return }
        loop.polygon = on ? PolygonLoop() : nil
        loop.result.bumpSelection()
        setInputOwner(.loop)
    }
    mutating func editPolygon(_ edit: PolygonLoop.Edit) {
        guard showsLoop, var polygon = loop.polygon else { return }
        polygon.edit(edit, in: grid)
        loop.polygon = polygon
        loop.result.bumpSelection()
    }
    mutating func applyLoopPreset(_ preset: LoopPreset) { guard loopHasLesson else { return }; setLoopCircle(preset.circle) }
    mutating func setLoopResolution(_ value: LoopResolution) { guard offersLoop else { return }; loop.setResolution(value) }
    /// Contours need a locked symmetric range: the current frame's curl extent, captured once.
    mutating func setContours(_ value: Bool, extent: Float?) {
        guard showsLoop else { return }
        if value, let extent, extent.isFinite, extent > 0 { science.preset = extent; science.enabled = false }
        else if !value { science.preset = nil }
    }
    mutating func predictLoop(_ value: LoopPrediction) { guard loopHasLesson else { return }; loop.prediction = value }
    mutating func setLoopWhy(_ value: Bool) { loop.showsWhy = value && loop.prediction != nil }
    mutating func setLoopCalculation(_ value: Bool) { loop.showsCalculation = value }
    @discardableResult mutating func acceptLoop(_ value: CirculationResult?, id: LabSnapshotID) -> Bool {
        guard showsLoop, value.map({ $0.primary.circle == loop.circle && $0.primary.resolution == loop.resolution }) ?? true else { return false }
        return loop.result.accept(value, id: id, generation: lab.snapshotGeneration)
    }
    // Matched comparison
    mutating func restoreFork(step: Int, tuning: SimulationTuning) {
        stepCount = step
        self.tuning = tuning
        pendingSteps = 0
        userPaused = true
        invalidateLabSnapshots(grid: SIMD2(Int32(grid.width), Int32(grid.height)))
    }
    /// Starting turns the other lesson tools off; the Renderer restarts both runs afterwards.
    mutating func setComparisonShown(_ value: Bool) {
        guard offersComparison || offersSwirl || !value else { return }
        let wide = comparison.wide
        if value {
            if let lesson = mode.experiment, !ComparisonVariable.offered(for: lesson).contains(comparison.variable) {
                comparison.variable = ComparisonVariable.offered(for: lesson)[0]
            }
            comparison.shows = true; comparison.failure = nil
            history.configure(false)
            lab.setInspecting(false); setInputOwner(.brush)
            loop.shows = false; science.preset = nil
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
    /// Inspect is offered wherever the capability table allows it: Free Play and every legacy 2D lesson.
    var offersProbe: Bool { supports(.probe) }
    /// Turning Inspect on shows the probe and gives it canvas input; the loop, grid and paths stay visible.
    mutating func setInspecting(_ value: Bool) {
        guard offersProbe || !value else { return }
        if value, !canShow(.probe) { return }
        lab.setInspecting(value)
        if value { setInputOwner(.probe) } else { settleInputOwner() }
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
    /// V1.3: the solver grid changed size while the fluid was kept (Free Play window resize). Every tool reading and
    /// history becomes obsolete; seeds and loops are restored for the new grid and a visible notice says so. Returns
    /// whether the size actually changed: a display-only change (same grid) changes nothing.
    @discardableResult mutating func gridDidChange(_ geometry: GridGeometry2D) -> Bool {
        guard geometry != grid else { return false }
        // The switches, not `showsGrid` and friends: a session covering Free Play hides the tools without turning them off.
        let toolsShown = shape.showsGrid || paths.showsStreamline || paths.showsTrail || paths.showsStreak || loop.shows || lab.isInspecting
        adoptGrid(geometry)
        history.reset()
        if loop.polygon != nil { loop.polygon = PolygonLoop() }
        noteStreakReset()
        lab.invalidateSnapshots(grid: geometry.grid)
        shape.result.clear(); paths.result.clear(); loop.result.clear()
        projection.clearCapture()
        toolNotice = toolsShown ? "Grid resized to \(geometry) cells at step \(stepCount): the tools restarted on the new grid. The fluid was resampled, not reset." : nil
        return true
    }
    /// Takes the grid a reset or resize produced. Free Play's seed and loop are placed for it; tools that no longer
    /// fit their stencil margin are hidden (their sections say why).
    mutating func adoptGrid(_ geometry: GridGeometry2D) {
        guard geometry != grid else { return }
        grid = geometry
        if mode == .freePlay {
            paths.resetSeed(for: nil, geometry: geometry)
            loop.setCircle(.centred(in: geometry))
        }
        for tool in CanvasTool.allCases where CanvasToolCapabilities.marginReason(tool, grid: geometry) != nil {
            switch tool {
            case .grid: shape.showsGrid = false
            case .paths: paths.showsStreamline = false; paths.showsTrail = false; paths.showsStreak = false
            case .loop: loop.shows = false
            case .probe: lab.setInspecting(false)
            }
        }
        settleInputOwner()
    }
    mutating func setScaleLock(_ field: LabScaleField, locked: Bool) { lab.setScale(field, locked: locked) }
    mutating func predictProbe(_ value: ProbePrediction) { lab.predict(value) }
    mutating func advanceProbeStage() { lab.advanceStage() }
    mutating func setProbeCalculation(_ value: Bool) { lab.setShowsCalculation(value) }
    mutating func predictRotation(_ value: RotationPrediction) { lab.predictRotation(value) }
    var status: String {
        if prescribed.shows {
            let time = prescribed.diffusionSteps>0 ? Double(prescribed.diffusionSteps)/128 : prescribed.time
            return "t = \(PhysicalFormat.number(time)) P"
        }
        return complete ? "Experiment complete. Restart to compare." : "Step \(stepCount)"
    }
    // The transport acts on the session on screen, never on a Free Play fluid hidden behind it.
    var transportPaused: Bool { prescribed.shows ? !prescribed.running : showsPhysical ? !physical.running : userPaused }
    var transportFinished: Bool {
        prescribed.shows ? prescribed.finished || prescribed.diffusionSteps>0 : showsPhysical ? physical.finished : complete
    }
    var transportCanStep: Bool {
        prescribed.shows || showsPhysical ? transportPaused && !transportFinished && !inactive : canStep
    }
    /// Restart empties Free Play only when Free Play itself is on screen.
    var transportResetsFluid: Bool { mode == .freePlay && !prescribed.shows && !showsPhysical }
    mutating func nextField() {
        guard !mode.is3D else { return }
        selectField(DisplayField(rawValue: (field.rawValue + 1) % DisplayField.allCases.count)!)
    }
    mutating func selectField(_ field: DisplayField) {
        guard !mode.is3D else { return }
        self.field = field
        science.anatomy = false; science.invalidate()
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
        playback.set(playback.divisor)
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
        playback.set(playback.divisor)
        science.invalidate()
        history.reset()
        resetting = true; pendingSteps = 0; stepCount = 0; if mode.isLesson { userPaused = true }
        lab.invalidateSnapshots(grid: nil)
        operatorPrediction = nil
        traceUnavailable = false
        lab.clearPinned()
        toolNotice = nil
        shape.releaseStep = 0
        if !paths.showsStreak { paths.streakStart = nil }
        noteStreakReset()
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
        history = FlowHistory()
        inputOwner = .brush; toolFailures = [:]
        // Free Play opens uncluttered; lessons keep every panel they had (Investigate).
        workspaceView = mode == .freePlay ? .explore : .investigate
        magnifying = false
        operatorPrediction = nil
        operatorTerm = .acceleration
        operatorGlyph = 0
        learnPrediction = nil
        if mode.experiment != nil || mode.is3D { grid = .lesson }
        shape = ShapeLab(); loop = mode == .freePlay ? LoopLab(freePlay: grid) : LoopLab()
        science = ScientificFields()
        inks = InkLab()
        licStatus = ""
        playback = PlaybackClock()
        paths = PathLab(); paths.resetSeed(for: mode.experiment, geometry: grid); projection = ProjectionLab()
        let wide = comparison.wide; comparison = ComparisonLab(); comparison.wide = wide
        physical = PhysicalLab(after: physical)
        prescribed = PrescribedLab()
        if let lesson = mode.experiment {
            adjustment = lesson.defaultAdjustment; tuning = .lesson
            field = lesson.defaultField; displayOptions = lesson.defaultDisplayOptions; userPaused = true
        } else if mode.is3D {
            adjustment = nil; userPaused = true; inspection3D = InspectionState3D()
            if mode == .vortexRing3D { inspection3D.plane = .xz }
        } else {
            adjustment = nil; tuning = freePlayTuning; field = freePlayField; displayOptions = freePlayOptions; userPaused = false
        }
        beginReset()
    }
    // Physical experiments
    var offersPhysical: Bool { mode == .freePlay && !prescribed.shows }
    var showsPhysical: Bool { offersPhysical && physical.shows }
    /// Opening pauses Free Play (pending steps are dropped) and turns off the tools that act on it; closing leaves
    /// Free Play paused at the same step.
    mutating func setPhysicalShown(_ value: Bool) {
        guard offersPhysical || !value else { return }
        if value {
            userPaused = true; pendingSteps = 0
            lab.setInspecting(false)
            physical.shows = true; physical.restart()
            setInputOwner(.brush)
        } else {
            let experiment = physical.experiment
            // Keep counting: a sample still in flight must not match a session opened later.
            physical = PhysicalLab(after: physical); physical.choose(experiment)
            settleInputOwner()
        }
    }
    mutating func failPhysical(_ reason: String) { physical = PhysicalLab(after: physical); physical.failure = reason }
    mutating func choosePhysicalExperiment(_ value: PhysicalExperiment) { guard showsPhysical else { return }; physical.choose(value) }
    mutating func choosePhysicalViscosity(_ index: Int) { guard showsPhysical else { return }; physical.chooseViscosity(index) }
    mutating func choosePhysicalResolution(_ index: Int) { guard showsPhysical else { return }; physical.chooseResolution(index) }
    mutating func setPhysicalRunning(_ value: Bool) {
        guard showsPhysical, !physical.finished || !value else { return }
        if value { setStream(false); setSpectrum(false) }
        physical.running = value
    }
    mutating func setStream(_ on: Bool, message: String? = nil) {
        guard !on || (showsPhysical && !physical.running && physical.experiment == .taylorGreen) else { return }
        physical.wantsStream = on; physical.streamMessage = message
    }
    mutating func restartPhysical() { guard showsPhysical else { return }; physical.restart() }
    mutating func setSpectrum(_ on: Bool, result: EnergySpectrum? = nil, failed: Bool = false) {
        guard !on || (showsPhysical && !physical.running && physical.experiment == .taylorGreen) else { return }
        physical.wantsSpectrum = on
        physical.spectrum = result
        physical.spectrumFailed = failed
    }
    mutating func choosePhysicalPair(_ index: Int) {
        guard showsPhysical, physical.experiment == .taylorGreen, (0...2).contains(index) else { return }
        physical.pairMode = index
        physical.restart()
    }
    mutating func refusePhysicalPair() {
        physical.pairMode = 0
        physical.failure = ComparisonCopy.allocationFailure
    }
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

// MARK: - V1.2 canvas tool capabilities

/// The legacy 2D solver's canvas instruments.
enum CanvasTool: String, CaseIterable, Sendable {
    case grid, paths, loop, probe
    var title: String {
        switch self {
        case .grid: return "material grid"
        case .paths: return "streamline and trail"
        case .loop: return "circulation loop"
        case .probe: return "probe"
        }
    }
}

/// Who receives canvas pointer input. Exactly one at a time; tool visibility is separate.
enum CanvasInputOwner: String, CaseIterable, Sendable {
    case brush, probe, gridCell, seed, loop
    var title: String {
        switch self {
        case .brush: return "Brush"
        case .probe: return "Probe"
        case .gridCell: return "Grid cell"
        case .seed: return "Seed"
        case .loop: return "Loop"
        }
    }
    /// What a click or tap on the canvas does with this owner.
    var help: String {
        switch self {
        case .brush: return "Canvas input: Brush. Drag to stir; in a lesson, click or tap to pause."
        case .probe: return "Canvas input: Probe. Click or tap a cell to read it; arrow keys move it."
        case .gridCell: return "Canvas input: Grid cell. Click or tap a material-grid cell to measure its area."
        case .seed: return "Canvas input: Seed. Click or tap to move the shared streamline and trail seed."
        case .loop: return "Canvas input: Loop. Drag inside to move it, drag its ring to resize it."
        }
    }
}

/// The kinds of session a canvas tool could act on.
enum LabSession: String, Sendable { case legacy2D, comparison, physical, prescribed, volume3D }

/// The one table of which sessions offer which canvas tools (V1.2). Free Play and every legacy 2D lesson offer all
/// four; comparison, physical and 3D sessions offer none until a tool is validated there.
enum CanvasToolCapabilities {
    static func supports(_ tool: CanvasTool, in session: LabSession) -> Bool {
        switch session {
        case .legacy2D: return true
        case .comparison, .physical, .prescribed, .volume3D: return false
        }
    }
    /// Shorter grid side each tool needs for its stencils: the probe and seed one cell of margin around a cell, the loop
    /// its 4-cell minimum radius plus 2 cells of margin, the material grid lattice cells at least two cells across.
    static func minimumSide(_ tool: CanvasTool) -> Int {
        switch tool {
        case .probe, .paths: return 3
        case .loop: return 2 * (Int(LoopCircle.minimumRadius) + 2)
        case .grid: return 2 * MaterialLattice.cells * 2
        }
    }
    static func marginReason(_ tool: CanvasTool, grid: GridGeometry2D) -> String? {
        guard grid.shorterSide < minimumSide(tool) else { return nil }
        return "Unavailable: the canvas is \(grid) cells; the \(tool.title) needs at least \(minimumSide(tool)) cells on its shorter side. Enlarge the window."
    }
}

// MARK: - V1.4 navigation

/// Three reversible views of the same scene. Switching never changes the fluid, field, camera or step.
enum WorkspaceView: Int, CaseIterable, Sendable {
    /// Brush and playback, with the experiment and style controls that were always there.
    case explore
    /// One guided question.
    case learn
    /// Layers, instruments and equations.
    case investigate
    var title: String { ["Explore", "Learn", "Investigate"][rawValue] }
    var identifier: String { ["explore", "learn", "investigate"][rawValue] }
    var help: String {
        switch self {
        case .explore: return "Explore: stir with the brush and use playback. Tools you switched on stay on the canvas."
        case .learn: return "Learn: one guided question about this scene."
        case .investigate: return "Investigate: every layer, instrument and equation for this scene."
        }
    }
}
