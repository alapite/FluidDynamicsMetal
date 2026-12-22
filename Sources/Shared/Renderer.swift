import Foundation
import MetalKit

@MainActor
struct Renderer3DSessionFactory {
    let makeSimulation: (MetalDevice) throws -> FluidSimulation3D
    let makeVisualization: (MetalDevice) throws -> FieldVisualization3D
    let makeTracers: (MetalDevice) throws -> TracerSystem3D
    let encodeReset: (FluidSimulation3D, MTLCommandBuffer) throws -> PressureProjection3D.StatusSlot
    let encodeTracerReset: (TracerSystem3D, MTLCommandBuffer) throws -> Void
    let encodeTracerAdvance: (
        TracerSystem3D,
        FluidSimulation3D,
        MTLCommandBuffer,
        PressureProjection3D.StatusSlot
    ) throws -> Void

    init(
        makeSimulation: @escaping (MetalDevice) throws -> FluidSimulation3D = { try FluidSimulation3D(metal: $0) },
        makeVisualization: @escaping (MetalDevice) throws -> FieldVisualization3D = { try FieldVisualization3D(metal: $0) },
        makeTracers: @escaping (MetalDevice) throws -> TracerSystem3D = { try TracerSystem3D(metal: $0) },
        encodeReset: @escaping (FluidSimulation3D, MTLCommandBuffer) throws -> PressureProjection3D.StatusSlot = {
            try $0.encodeReset(command: $1)
        },
        encodeTracerReset: @escaping (TracerSystem3D, MTLCommandBuffer) throws -> Void = {
            try $0.encodeReset(command: $1)
        },
        encodeTracerAdvance: @escaping (
            TracerSystem3D,
            FluidSimulation3D,
            MTLCommandBuffer,
            PressureProjection3D.StatusSlot
        ) throws -> Void = {
            try $0.encodeAdvance(command: $2, simulation: $1, status: $3)
        }
    ) {
        self.makeSimulation = makeSimulation
        self.makeVisualization = makeVisualization
        self.makeTracers = makeTracers
        self.encodeReset = encodeReset
        self.encodeTracerReset = encodeTracerReset
        self.encodeTracerAdvance = encodeTracerAdvance
    }
}

enum RendererModeFailureContext: Equatable {
    case preparation
    case activeSession
}

struct RendererModeOutcome: Equatable {
    let requestedMode: SimulationMode
    let committedMode: SimulationMode
    let errorMessage: String?
    let failureContext: RendererModeFailureContext?
    var succeeded: Bool { errorMessage == nil }
}

private struct RendererModeFailure: LocalizedError {
    let stage: String
    let reason: String
    var errorDescription: String? { "\(stage): \(reason)" }
}

private enum Renderer3DTransitionIntent {
    case selection
    case restart
}

private struct Renderer3DStepCompletion: Sendable {
    let generation: Int
    let failureMessage: String?
    let status: PressureProjection3D.StatusSlot
}

private final class Renderer3DCompletionMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [Renderer3DStepCompletion] = []

    func enqueue(_ completion: Renderer3DStepCompletion) {
        lock.lock()
        records.append(completion)
        lock.unlock()
    }

    func takeAll() -> [Renderer3DStepCompletion] {
        lock.lock()
        defer { lock.unlock() }
        let result = records
        records.removeAll(keepingCapacity: true)
        return result
    }
}

@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    static let MaxBuffers = 3
    nonisolated static let ContactCapacity = 10
    nonisolated static let ScreenScaleAdjustment: Float = 1
    private let semaphore = DispatchSemaphore(value: MaxBuffers)
    private let metal: MetalDevice
    private weak var metalView: MTKView?
    private(set) var simulation: FluidSimulation!
    private(set) var simulation3D: FluidSimulation3D?
    private(set) var visualization3D: FieldVisualization3D?
    private(set) var tracers3D: TracerSystem3D?
    private(set) var latestCompleted3DStatus: PressureProjection3D.StatusSlot?
    private(set) var reset3DStatus: PressureProjection3D.StatusSlot?
    private var submitted3DStatuses: [(Int, PressureProjection3D.StatusSlot)] = []
    private(set) var state = SimulationState()
    private(set) var encoded3DStepCount = 0
    private(set) var completed3DStepCount = 0
    var stateDidChange: (() -> Void)?
    private(set) var lastModeOutcome: RendererModeOutcome?
    var modeOutcomeDidChange: ((RendererModeOutcome) -> Void)?
    /// Point-space rectangle available to a lesson; iOS reserves controls outside this area.
    var lessonAvailableRect: CGRect? { didSet { updateComparisonLayout(); redrawIfPaused() } }
    private var mouseInput = MouseInputState()
    private var unconsumedClick: SIMD2<Float>?
    private var touchContacts: [FluidContact] = []
    private var pendingTapContacts: [FluidContact] = []
    private var touchRadius: Float?
    private var stepDrainScheduled = false
    private var drawingQueuedStep = false
    /// Set while a presentation-only redraw runs inside MTKView.draw(), so the
    /// delegate entry can never consume a pending step or input for that frame.
    private var drawingPresentationOnly = false
    private var inspectionRedrawPending = false
    private var inspectionRedrawScheduled = false
    /// Live 3D frames submitted from the display loop and not yet completed.
    /// Running frames may pipeline two deep so CPU encoding overlaps the
    /// previous frame's GPU work; paused inspection redraws wait for zero so
    /// camera changes are never queued behind stale frames.
    private var interactive3DFramesInFlight = 0
    private static let maximumRunning3DFramesInFlight = 2
    private var sessionGeneration = 0
    let visualization: FieldVisualization
    private let threeDFactory: Renderer3DSessionFactory
    /// Created on first use of Inspect, so a disabled probe adds no passes or allocations.
    private(set) var probeSampler: ProbeSampler?
    private(set) var operatorTrace: OperatorTrace?
    private(set) var historySampler: HistorySampler?
    private(set) var inkPair: InkPair?
    private(set) var movingLIC: MovingLIC?
    private var motionRefused = false
    private var scientific: ScientificRenderer?
    private var contourLabels: [CATextLayer] = []
    private var labelID: LabSnapshotID?
    private weak var tracedCommand: MTLCommandBuffer?
    /// A running probe samples once per accepted step; paused requests use a standalone buffer.
    private var probeNeedsSample = false
    /// Accumulated illustrative wheel angle: local spin ω/2 radians per accepted step.
    private(set) var probeSpinPhase: Float = 0
    private var probePhaseStep: Int?
    /// Release 2 and 3 tools: created on first use; nothing runs while every tool is off.
    private(set) var labTools: LabToolsEngine?
    /// V1.1: session-owned allocation policy for optional instrument resources (one-shot test refusals only).
    let allocationPolicy = VisionAllocationPolicy()
    /// Fluid Lab D1: the one-step projection trace, allocated only while a capture is armed, running or shown.
    private(set) var projectionTrace: ProjectionTrace?
    /// Fluid Lab E1: run B and the comparison resources, only while comparing.
    private(set) var comparison: ComparisonSession?
    private(set) var swirlPair: SwirlPair?
    /// Fluid Lab F5: the open physical experiment. At most one of its command buffers is in flight, so resets (CPU
    /// writes) and samples (CPU reads) only touch idle buffers.
    private(set) var physicalSession: PhysicalLabSession?
    private var physicalPair: PhysicalPair?
    private var physicalInFlight = false
    private var physicalNeedsReset = true
    private var physicalStepRequested = false
    private var physicalGeneration: UInt64 = 0
    /// Physical steps per frame, adapted to keep about 4–12 ms of GPU time per frame; never more than 32.
    private(set) var physicalSubsteps = 1
    private var physicalLastNotice = 0.0
    private var labNeedsSample = false
    private enum LoopDrag { case move(SIMD2<Float>), resize }
    private var loopDrag: LoopDrag?
    private var polygonStroke: [SIMD2<Float>] = []
    private var polygonVertex: Int?
    /// Reduce Motion replaces the turning wheel with its static signed arc.
    var reduceMotion = false {
        didSet {
            guard oldValue != reduceMotion else { return }
            if reduceMotion { movingLIC = nil }
            redrawIfPaused()
        }
    }
    /// Grid of the current 2D simulation, in cells.
    var probeGrid: SIMD2<Int32>? { simulation.map { SIMD2(Int32($0.width), Int32($0.height)) } }
    private let completionMailbox = Renderer3DCompletionMailbox()

    /// Current ownership, including every submitted slot before callback drain.
    /// This never reads GPU memory or waits; harnesses order their own staging.
    var diagnostic3DStatuses: [(String, PressureProjection3D.StatusSlot)] {
        var result: [(String, PressureProjection3D.StatusSlot)] = []
        if let reset3DStatus { result.append(("status/reset", reset3DStatus)) }
        if let latestCompleted3DStatus, latestCompleted3DStatus !== reset3DStatus {
            result.append(("status/latest", latestCompleted3DStatus))
        }
        result += submitted3DStatuses.map { ("status/submitted-\($0.0)", $0.1) }
        return result
    }

    var diagnostic3DEvolutionMetadata: [String: String] {
        ["mode": state.mode.title, "steps": "\(state.stepCount)",
         "encoded": "\(encoded3DStepCount)", "completed": "\(completed3DStepCount)",
         "pending": "\(state.pendingSteps)", "paused": "\(state.userPaused)",
         "inactive": "\(state.inactive)", "resetting": "\(state.resetting)",
         "complete": "\(state.complete)", "drainScheduled": "\(stepDrainScheduled)",
         "sessionGeneration": "\(sessionGeneration)",
         "mouseInput": String(describing: mouseInput),
         "touchCount": "\(touchContacts.count)", "tapCount": "\(pendingTapContacts.count)",
         "touchRadius": String(describing: touchRadius),
         "failure": "\(lastModeOutcome?.errorMessage != nil)",
         "statusRoles": diagnostic3DStatuses.map(\.0).joined(separator: ",")]
    }

    init(
        metalView: MTKView,
        metal: MetalDevice = .sharedInstance,
        threeDFactory: Renderer3DSessionFactory = Renderer3DSessionFactory()
    ) {
        self.metal = metal
        self.threeDFactory = threeDFactory
        visualization = FieldVisualization(metal: metal)
        super.init()
        self.metalView = metalView
        metalView.device = metal.device
        metalView.colorPixelFormat = .bgra8Unorm
        metalView.framebufferOnly = true
        metalView.preferredFramesPerSecond = 60
        replaceSimulation(reset: true)
    }
    func nextSlab() {
        guard !state.prescribed.shows, !state.showsPhysical else { return }   // the fluid's field is not on screen
        state.nextField(); redrawIfPaused(); stateDidChange?()
    }
    func selectField(_ field: DisplayField) { state.selectField(field); redrawIfPaused(); stateDidChange?() }
    func setDisplayOptions(_ options: DisplayOptions) { state.setDisplayOptions(options); redrawIfPaused(); stateDidChange?() }
    func setStartingOutline(_ enabled: Bool) {
        guard state.setStartingOutline(enabled) else { return }
        redrawIfPaused()
        stateDidChange?()
    }
    func setInspection3D(_ inspection: InspectionState3D) {
        var inspection = inspection
        if let visualization3D {
            if inspection.showCurlSurface {
                if visualization3D.curlField == nil, allocationPolicy.allow(.curlSurface) {
                    visualization3D.curlField = CurlField3D(metal: metal)
                }
                inspection.surfaceUnavailable = visualization3D.curlField == nil
                inspection.showCurlSurface = !inspection.surfaceUnavailable
            } else {
                visualization3D.curlField = nil
            }
        }
        let previous = state.inspection3D
        state.setInspection3D(inspection)
        guard state.inspection3D != previous else { return }
        requestInspectionRedraw()
        stateDidChange?()
    }
    /// True while the camera is being dragged: the volume casts a quarter of its
    /// rays (`VolumeSettings3D.interactive`) and returns to full quality on release.
    /// It never changes the solver grid, step or tracers.
    private(set) var volumeInteractionActive = false
    var volumeRayScale: Int { volumeInteractionActive ? VolumeSettings3D.interactive.rayScale : VolumeSettings3D.production.rayScale }
    func setVolumeInteraction(_ active: Bool) {
        guard volumeInteractionActive != active else { return }
        volumeInteractionActive = active
        if state.mode.is3D, state.inspection3D.display != .slice { requestInspectionRedraw() }
    }
    func resetCamera3D() {
        var inspection = state.inspection3D
        inspection.resetCamera()
        setInspection3D(inspection)
    }
    func centreSlice3D() {
        var inspection = state.inspection3D
        inspection.centreSlice()
        setInspection3D(inspection)
    }
    func togglePause() {
        if state.prescribed.shows { prescribedAction("run"); return }
        if state.showsPhysical { setPhysicalRunning(!state.physical.running); return }
        state.togglePause()
        clearInput()
        updateScheduling()
        if state.mode.is3D {
            requestInspectionRedraw()
        } else if state.showsStartingOutline || state.lab.isInspecting || labToolsShown || state.style == .engraved {
            redrawIfPaused()
            if state.lab.isInspecting, !state.shouldAdvance { requestProbeSample() }
            if labToolsShown, !state.shouldAdvance { requestLabSamples() }
        }
        stateDidChange?()
    }
    func setTuningPosition(_ position: Float, for control: TuningControl) {
        guard state.mode == .freePlay else { return }
        state.tuning.setPosition(position, for: control)
    }
    func selectMode(_ mode: SimulationMode) {
        if state.showsPhysical { setPhysicalShown(false) }
        if state.prescribed.shows { closePrescribed() }
        volumeInteractionActive = false   // a new mode never inherits a drag in progress
        if mode.is3D {
            transitionTo3D(mode, intent: .selection)
            return
        }
        cancelStepDrain()
        clearInput()
        state.cancelPendingSteps()
        state.selectMode(mode)
        scientific = nil; clearContourLabels()
        historySampler = nil
        resetProbeTransientState()
        resetLabTransientState()
        replaceSimulation(reset: true)
        simulation3D = nil
        visualization3D = nil
        tracers3D = nil
        latestCompleted3DStatus = nil
        reset3DStatus = nil
        submitted3DStatuses.removeAll()
        encoded3DStepCount = 0
        completed3DStepCount = 0
        publishModeOutcome(requested: mode, error: nil)
        stateDidChange?()
    }
    func setExperimentAdjustment(_ adjustment: ExperimentAdjustment) {
        guard state.setExperimentAdjustment(adjustment) else { return }
        replaceSimulation(reset: true); stateDidChange?()
    }
    func restartCurrentSimulation() {
        if let swirlPair {
            cancelStepDrain()
            clearInput()
            let command = metal.newCommandBuffer()
            guard let blit = command.makeBlitCommandEncoder() else { return }
            swirlPair.restart(simulation, blit: blit)
            blit.endEncoding()
            command.commit()
            state.restoreFork(step: swirlPair.start, tuning: swirlPair.tuning)
            updateScheduling()
            redrawIfPaused()
            stateDidChange?()
            return
        }
        if state.prescribed.shows { prescribedAction("reset"); return }
        if state.showsPhysical { restartPhysical(); return }
        if state.mode.is3D {
            transitionTo3D(state.mode, intent: .restart)
            return
        }
        cancelStepDrain()
        clearInput()
        state.beginReset()
        replaceSimulation(reset: true)
        stateDidChange?()
    }
    func requestSingleStep() {
        if state.prescribed.shows { prescribedAction("step"); return }
        if state.showsPhysical { stepPhysical(); return }
        guard state.requestSingleStep() else { return }
        scheduleStepDrain()
    }
    private func scheduleStepDrain() {
        guard !stepDrainScheduled, state.pendingSteps > 0 else { return }
        stepDrainScheduled = true
        let generation = sessionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.stepDrainScheduled = false
            if self.state.pendingSteps > 0, let view = self.metalView {
                if view.delegate === self, view.isPaused {
                    // MTKView retires its current drawable only at the end of
                    // draw(), so reading it outside draw() reuses an
                    // already-presented drawable that never reaches the screen.
                    self.drawingQueuedStep = true
                    view.draw()
                    self.drawingQueuedStep = false
                } else {
                    self.draw(in: view)
                }
            }
            self.scheduleStepDrain()
        }
    }
    private func cancelStepDrain() {
        sessionGeneration &+= 1
        stepDrainScheduled = false
    }
    func resignActive() {
        state.resignActive()
        clearInput()
        if state.mode.is3D {
            withAllBuffersDrained {}
            processCompleted3DSteps()
        }
        updateScheduling()
        stateDidChange?()
    }
    func becomeActive() { state.becomeActive(); updateScheduling(); redrawIfPaused(); stateDidChange?() }
    private func updateScheduling() {
        metalView?.isPaused = state.prescribed.shows ? (!state.prescribed.running || state.inactive) : !(state.shouldAdvance || state.showsPhysical)
    }

    private func requestInspectionRedraw() {
        guard !state.shouldAdvance, !state.inactive, !state.resetting else { return }
        inspectionRedrawPending = true
        scheduleInspectionRedraw()
    }

    private func scheduleInspectionRedraw() {
        guard inspectionRedrawPending, !inspectionRedrawScheduled, interactive3DFramesInFlight == 0 else { return }
        inspectionRedrawScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inspectionRedrawScheduled = false
                guard self.inspectionRedrawPending, self.interactive3DFramesInFlight == 0 else { return }
                self.inspectionRedrawPending = false
                guard self.state.mode.is3D, !self.state.shouldAdvance, let view = self.metalView else { return }
                if view.delegate === self {
                    // MTKView retires its current drawable at the end of draw().
                    view.draw()
                } else {
                    self.drawPresentationOnly(in: view)
                }
            }
        }
    }
    private func redrawIfPaused() {
        guard !state.shouldAdvance, !state.inactive, !state.resetting,
              state.mode.is3D
                ? simulation3D != nil && visualization3D != nil && tracers3D != nil
                : simulation != nil,
              let view = metalView else { return }
        if state.mode.is3D, view.delegate === self {
            requestInspectionRedraw()
        } else if view.delegate === self {
            // Paused 2D presentation must read the drawable inside MTKView.draw():
            // MTKView retires its current drawable only at the end of draw(), so
            // a read outside it reuses an already-presented drawable.
            drawingPresentationOnly = true
            defer { drawingPresentationOnly = false }
            view.draw()
        } else {
            drawPresentationOnly(in: view)
        }
    }
    func clearInput() {
        unconsumedClick = nil; mouseInput.clear(); touchContacts.removeAll(); pendingTapContacts.removeAll(); touchRadius = nil
    }
    func updateMouseInteraction(position: SIMD2<Float>?, in view: MTKView) {
        guard state.acceptsInput else { clearInput(); return }
        if let position {
            if !mouseInput.isDown { unconsumedClick = position }
        } else if let click = unconsumedClick {
            pendingTapContacts.append(.init(position:click,impulse:.zero))
            unconsumedClick = nil
        }
        touchContacts = []; touchRadius = nil; mouseInput.update(position: position)
    }
    func updateTouchInteraction(contacts: [FluidContact], in view: MTKView) {
        guard state.acceptsInput else { clearInput(); return }
        mouseInput.clear(); touchContacts = contacts
        let scale = Float(max(1, min(view.bounds.width, view.bounds.height)) / 375)
        touchRadius = 150 * scale * scale
    }
    func enqueueTap(at position: SIMD2<Float>, in view: MTKView) {
        guard state.acceptsInput else { return }
        pendingTapContacts.append(FluidContact(position: position, impulse: .zero))
        let scale = Float(max(1, min(view.bounds.width, view.bounds.height)) / 375)
        touchRadius = 150 * scale * scale
    }
    private func withAllBuffersDrained<T>(_ body: () -> T) -> T {
        for _ in 0..<Self.MaxBuffers { semaphore.wait() }
        defer { for _ in 0..<Self.MaxBuffers { semaphore.signal() } }
        return body()
    }
    private func replaceSimulation(reset: Bool) {
        guard let view = metalView else { return }
        let width = state.mode.experiment == nil ? max(1, Int(view.bounds.width)) : ExperimentRecipes.gridSize
        let height = state.mode.experiment == nil ? max(1, Int(view.bounds.height)) : ExperimentRecipes.gridSize
        // A display-only change (same grid in points) keeps everything, including tracer positions and histories.
        if !reset, simulation?.width == width, simulation?.height == height { return }
        if swirlPair != nil {
            swirlPair = nil
            if state.mode == .freePlay { state.setComparisonShown(false) }
        }
        movingLIC = nil; motionRefused = false
        resetProbeTransientState()
        let geometry = GridGeometry2D(width: width, height: height)!
        let resized = !reset && simulation != nil
        if resized { state.gridDidChange(geometry) } else { state.adoptGrid(geometry) }
        if !reset { state.invalidateLabSnapshots(grid: SIMD2(Int32(width), Int32(height))) }
        labTools?.resetTransientState()   // also invalidates the LIC cache; tracer release below sets the trail start
        withAllBuffersDrained {
            let old = simulation
            let next = FluidSimulation(width: width, height: height, metal: metal)
            let command = metal.newCommandBuffer()
            if !reset, let old { next.encodeResample(from: old, command: command) }
            else { next.encodeReset(command: command, mode: state.mode, adjustment: state.adjustment, seed: state.paths.seed) }
            // V1.3: shown tools whose tracers a reset does not create are released at step 0; on a resize every carried
            // tracer is released again on the new grid at the current step. Only tracer buffers are written.
            prepareTracers(on: next, command: command, releaseExisting: !reset)
            if reset { prepareComparison(command: command, a: next) }
            command.commit(); command.waitUntilCompleted()
            precondition(command.status == .completed, "Fluid resource replacement failed: \(String(describing: command.error))")
            simulation = next
            inkPair = nil
            clearInput()
            state.finishReset()
        }
        if reset { projectionTrace = nil }
        if state.inks.release != nil { setInks(true,restoring:true) }
        if let pending = pendingTracerFailure { pendingTracerFailure = nil; state.failTool(pending.0, reason: pending.1) }
        updateScheduling(); redrawIfPaused()
        requestProbeSample()
        requestLabSamples()
    }

    private func transitionTo3D(_ mode: SimulationMode, intent: Renderer3DTransitionIntent) {
        let wasAlready3D = state.mode.is3D
        projectionTrace = nil; comparison = nil; swirlPair = nil
        cancelStepDrain()
        clearInput()
        state.cancelPendingSteps()
        var failureMessage: String?
        withAllBuffersDrained {
            do {
                let candidate: FluidSimulation3D
                do { candidate = try threeDFactory.makeSimulation(metal) }
                catch { throw RendererModeFailure(stage: "3D resources", reason: Self.message(for: error)) }
                guard candidate.configuration == .production else {
                    throw RendererModeFailure(
                        stage: "3D resources",
                        reason: "expected fixed production grid 64x64x64, got "
                            + "\(candidate.configuration.nx)x\(candidate.configuration.ny)x\(candidate.configuration.nz)"
                    )
                }

                let candidateVisualization: FieldVisualization3D
                do { candidateVisualization = try threeDFactory.makeVisualization(metal) }
                catch { throw RendererModeFailure(stage: "3D presentation pipeline", reason: Self.message(for: error)) }
                let candidateTracers: TracerSystem3D
                do { candidateTracers = try threeDFactory.makeTracers(metal) }
                catch { throw RendererModeFailure(stage: "3D tracer resources", reason: Self.message(for: error)) }
                let drawableSize = metalView.flatMap { Self.drawablePixelSize(for: $0) }
                do {
                    try candidateVisualization.prepareInspection(
                        width: drawableSize?.width ?? 0,
                        height: drawableSize?.height ?? 0
                    )
                } catch {
                    throw RendererModeFailure(
                        stage: "3D presentation depth",
                        reason: Self.message(for: error)
                    )
                }

                let command = metal.newCommandBuffer()
                let status: PressureProjection3D.StatusSlot
                do {
                    if mode == .vortexRing3D {
                        guard let seed = RingRecipe3D.cached else {
                            throw FluidSimulation3DError.invalidConfiguration("Ring potential failed validation")
                        }
                        status = try candidate.encodeReset(command: command, initialState: seed.fields)
                    } else {
                        status = try threeDFactory.encodeReset(candidate, command)
                    }
                }
                catch { throw RendererModeFailure(stage: "3D initial reset encoding", reason: Self.message(for: error)) }
                do { try threeDFactory.encodeTracerReset(candidateTracers, command) }
                catch {
                    throw RendererModeFailure(
                        stage: "3D initial tracer reset encoding",
                        reason: Self.message(for: error)
                    )
                }
                command.commit()
                command.waitUntilCompleted()
                guard command.status == .completed else {
                    throw RendererModeFailure(
                        stage: "3D initial reset command",
                        reason: command.error.map(String.init(describing:)) ?? "command did not complete"
                    )
                }
                let diagnostics = status.diagnostics()
                guard diagnostics.failure == .none, diagnostics.converged, !diagnostics.capHit,
                      diagnostics.trueResidualDTInf.isFinite, diagnostics.trueResidualDTInf <= 1e-5,
                      diagnostics.projectedDivergenceDTInf.isFinite, diagnostics.projectedDivergenceDTInf <= 1e-5,
                      diagnostics.identityDTError.isFinite, diagnostics.identityDTError <= 2e-5,
                      diagnostics.maximumWallNormalValue == 0 else {
                    throw RendererModeFailure(
                        stage: "3D initial reset projection",
                        reason: "\(diagnostics.failure); converged=\(diagnostics.converged), capHit=\(diagnostics.capHit), "
                            + "residual=\(diagnostics.trueResidualDTInf), divergence=\(diagnostics.projectedDivergenceDTInf), "
                            + "identity=\(diagnostics.identityDTError), wall=\(diagnostics.maximumWallNormalValue)"
                    )
                }

                var candidateState = state
                switch intent {
                case .selection:
                    candidateState.selectMode(mode)
                case .restart:
                    candidateState.beginReset()
                    candidateVisualization.curlField = visualization3D?.curlField
                }
                candidateState.finishReset()
                simulation3D = candidate
                visualization3D = candidateVisualization
                tracers3D = candidateTracers
                latestCompleted3DStatus = status
                reset3DStatus = status
                submitted3DStatuses.removeAll()
                state = candidateState
                movingLIC = nil
                inkPair = nil
                scientific = nil; clearContourLabels()
                historySampler = nil
                encoded3DStepCount = 0
                completed3DStepCount = 0
            } catch {
                if wasAlready3D { restoreUsableTwoDState() }
                state.cancelPendingSteps()
                failureMessage = Self.message(for: error)
            }
        }
        publishModeOutcome(
            requested: mode,
            error: failureMessage,
            failureContext: failureMessage == nil ? nil : .preparation
        )
        updateScheduling()
        redrawIfPaused()
        stateDidChange?()
    }

    private func restoreUsableTwoDState() {
        guard let view = metalView else { return }
        let wasInactive = state.inactive
        var recovered = state
        recovered.selectMode(.freePlay)
        recovered.beginReset()
        let width = recovered.mode.experiment == nil ? max(1, Int(view.bounds.width)) : ExperimentRecipes.gridSize
        let height = recovered.mode.experiment == nil ? max(1, Int(view.bounds.height)) : ExperimentRecipes.gridSize
        let next = FluidSimulation(width: width, height: height, metal: metal)
        let command = metal.newCommandBuffer()
        next.encodeReset(command: command, mode: recovered.mode, adjustment: recovered.adjustment)
        command.commit(); command.waitUntilCompleted()
        precondition(command.status == .completed, "2D recovery reset failed: \(String(describing: command.error))")
        simulation = next
        simulation3D = nil
        visualization3D = nil
        tracers3D = nil
        latestCompleted3DStatus = nil
        reset3DStatus = nil
        submitted3DStatuses.removeAll()
        recovered.finishReset()
        if wasInactive { recovered.resignActive() }
        state = recovered
        encoded3DStepCount = 0
        completed3DStepCount = 0
    }

    private func publishModeOutcome(
        requested: SimulationMode,
        error: String?,
        failureContext: RendererModeFailureContext? = nil
    ) {
        let outcome = RendererModeOutcome(
            requestedMode: requested,
            committedMode: state.mode,
            errorMessage: error,
            failureContext: failureContext
        )
        lastModeOutcome = outcome
        modeOutcomeDidChange?(outcome)
    }

    private static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return String(describing: error)
    }
    func viewport(in view: MTKView) -> MTLViewport {
        let scaleX = view.drawableSize.width / max(1, view.bounds.width)
        let scaleY = view.drawableSize.height / max(1, view.bounds.height)
        var rect = view.bounds
        if state.mode.experiment != nil {
            let available = lessonAvailableRect ?? view.bounds
            let side = max(1, min(available.width, available.height))
            rect = CGRect(x: available.midX - side / 2, y: available.midY - side / 2, width: side, height: side)
        }
        return MTLViewport(originX: rect.minX * scaleX, originY: rect.minY * scaleY,
                           width: rect.width * scaleX, height: rect.height * scaleY, znear: 0, zfar: 1)
    }
    private func spatialViewport(
        in view: MTKView,
        drawable: CAMetalDrawable
    ) -> (viewport: MTLViewport, pointScale: Float)? {
        let bounds = view.bounds
        let width = drawable.texture.width
        let height = drawable.texture.height
        guard width > 0, height > 0,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let pointScale = Double(width) / Double(bounds.width)
        guard pointScale.isFinite, pointScale > 0 else { return nil }
        return (
            MTLViewport(
                originX: 0,
                originY: 0,
                width: Double(width),
                height: Double(height),
                znear: 0,
                zfar: 1
            ),
            Float(pointScale)
        )
    }
    private func render(command: MTLCommandBuffer, drawable: CAMetalDrawable, view: MTKView) throws {
        if state.mode.is3D {
            guard let simulation3D, let visualization3D, let tracers3D else {
                throw RendererModeFailure(stage: "3D presentation", reason: "active 3D resources are unavailable")
            }
            guard let spatialViewport = spatialViewport(in: view, drawable: drawable) else { return }
            do {
                try visualization3D.encodeInspection(
                    command: command,
                    simulation: simulation3D,
                    tracers: tracers3D,
                    destination: drawable.texture,
                    viewport: spatialViewport.viewport,
                    inspection: state.inspection3D,
                    pointScale: spatialViewport.pointScale,
                    increaseContrast: false,
                    volumeSettings: volumeInteractionActive ? .interactive : .production
                )
            } catch {
                throw RendererModeFailure(
                    stage: "3D presentation",
                    reason: "\(Self.message(for: error)) "
                        + "(drawable=\(drawable.texture.width)x\(drawable.texture.height), "
                        + "viewDrawable=\(view.drawableSize), bounds=\(view.bounds), "
                        + "viewport=\(spatialViewport.viewport.originX),\(spatialViewport.viewport.originY),"
                        + "\(spatialViewport.viewport.width)x\(spatialViewport.viewport.height))"
                )
            }
            return
        }
        renderTwoD(command: command, drawable: drawable, view: view)
    }
    private func renderTwoD(command: MTLCommandBuffer, drawable: CAMetalDrawable, view: MTKView) {
        let viewport = viewport(in: view)
        if state.shouldAdvance || state.comparing || state.projectionCanvasStage != nil || labelID != state.scienceID {
            clearContourLabels()
        }
        if let pair = swirlPair, state.comparing {
            pair.diagnostics.encodePresentation(command: command, a: simulation, visualizationA: visualization,
                b: pair.b, visualizationB: pair.visualization, destination: drawable.texture,
                panes: [(state.comparison.effectiveView.panes[0], viewport)], field: state.field)
            return
        }
        if let comparison, state.comparing {
            let panes = state.comparison.effectiveView.panes
            comparison.encodePresentation(command: command, a: simulation, visualizationA: visualization, destination: drawable.texture,
                                          panes: Array(zip(panes, comparisonViewports(count: panes.count, in: view))), field: state.field)
            return
        }
        if let stage = state.projectionCanvasStage, let trace = projectionTrace, let diagnostics = state.projection.diagnostics,
           let texture = trace.texture(for: stage, iteration: state.projection.iteration) {
            visualization.encodeProjectionStage(command: command, texture: texture, destination: drawable.texture, viewport: viewport,
                                                display: stage.displayKind, diagnostics: diagnostics,
                                                iterationIndex: state.projection.iterationIndex, vertices: simulation.vertices,
                                                indices: simulation.indices)
            return
        }
        let scaleX = view.drawableSize.width / max(1, view.bounds.width)
        let scaleY = view.drawableSize.height / max(1, view.bounds.height)
        let pointSize = SIMD2<Float>(Float(viewport.width / scaleX), Float(viewport.height / scaleY))
        var lic: MTLTexture?
        if state.style == .engraved && !state.science.enabled && !state.displaysInks {
            if state.shouldAdvance {
                if movingLIC?.key?.step == state.stepCount && movingLIC?.key?.generation == state.lab.snapshotGeneration {
                    lic = movingLIC?.output
                }
            } else {
                let key = LICCacheKey(generation: state.lab.snapshotGeneration, step: state.stepCount,
                                      width: Int(viewport.width), height: Int(viewport.height))
                lic = ensureLabTools()?.flowLines.lic(command: command, velocity: simulation.velocity.ping, key: key)
                state.reportLIC(lic == nil ? "Unavailable: paused LIC allocation failed." : "Paused · full quality, cached, up to 1024 px per side.")
            }
        }
        let contourExtent = state.science.preset ?? 0
        var trace: ((MTLComputeCommandEncoder) -> Void)?
        if tracedCommand !== command, state.showsPaths, state.paths.showsStreamline, let tools = labTools {
            // Start the serial streamline walk before the independent field
            // presentation. Its points also serve this command's readback.
            let seed = simulation.geometry.normalized(state.paths.seed)
            let velocity = simulation.velocity.ping!
            if state.quantitativeDisplay {
                trace = { tools.flowLines.trace(in:$0,velocity:velocity,seed:seed) }
            } else { tools.flowLines.encodeTrace(command:command,velocity:velocity,seed:seed) }
            tracedCommand = command
        }
        let destination = drawable.texture
        var quantitative: (() -> Void)?
        let combineLines = state.quantitativeDisplay && !state.displayOptions.particles && !state.displayOptions.arrows
            && state.field != .velocity && !state.showsStartingOutline
        // The streamline walk is serial and slow. When this command traces one, only the flow lines wait for it: the
        // field and material grid draw meanwhile, and everything above them follows in a second pass, in the same order.
        let linesFollow = combineLines && state.showsPaths && state.paths.showsStreamline && tracedCommand === command
        if state.displaysInks, let pair = inkPair {
            quantitative = { [self] in
                pair.present(command,simulation:simulation,destination:destination,viewport:viewport,
                             view:state.inks.view,exposure:state.inks.exposure)
            }
        } else if state.science.enabled, let scientific {
            let id = state.scienceID, index = state.scientificIndex, settings = state.science
            let paused = !state.shouldAdvance
            quantitative = { [self,weak view] in
                scientific.encode(command: command, simulation: simulation, statistics: visualization.statistics,
                                  destination: destination, viewport: viewport, index: index, scale: settings.scales[index],
                                  contours: settings.contours, paused: paused,
                                  trace: trace,
                                  lines: combineLines ? { self.drawLabLines(in:$0,pointSize:pointSize,above:!linesFollow) } : nil) { [weak self] sample in
                    guard let self, let view, self.scientific === scientific, self.state.science.enabled else { return }
                    let previous = self.state.science
                    self.state.publishScience(sample?.peak,truncated: sample?.truncated ?? false,id: id)
                    if paused && !self.state.shouldAdvance && self.state.scienceID == id && self.state.supports(.probe),
                       self.state.projectionCanvasStage == nil, let sample {
                        self.placeLabels(sample, view:view, size:pointSize, id:id)
                    }
                    if previous != self.state.science && (paused || id.step%6 == 0) { self.stateDidChange?() }
                }
            }
        }
        visualization.encodePresentation(command: command, simulation: simulation, destination: destination,
                                         viewport: viewport, pointSize: pointSize, mode: state.mode,
                                         field: state.field, options: state.displayOptions,
                                         showsStartingOutline: state.showsStartingOutline,
                                         scaleLocks: probeScaleLocks, probeGlyphs: probeGlyphs() + seedGlyphs(),
                                         style: state.style == .engraved && lic == nil ? .plain : state.style, lic: lic,
                                         contourExtent: contourExtent, quantitative: quantitative) { [self] in
            if (!combineLines || linesFollow) && labToolsShown {
                let lines = FieldVisualization.encoder(command:command,destination:destination,viewport:viewport,load:.load)
                drawLabLines(in:lines,pointSize:pointSize,grid:!linesFollow)
                lines.endEncoding()
            }
        }
    }

    // MARK: Fluid Lab physical experiments (F5)

    /// Opening pauses Free Play; the session is created on the next frame. Closing releases it once idle.
    func setPhysicalShown(_ value: Bool) {
        if value && swirlPair != nil { setComparisonShown(false) }
        clearContourLabels()
        streamTask?.cancel(); streamTask = nil
        if value {
            guard state.offersPhysical, !state.showsPhysical else { return }
            cancelStepDrain(); clearInput()
            state.setPhysicalShown(true)
            physicalNeedsReset = true; physicalStepRequested = false
        } else {
            guard state.showsPhysical else { return }
            state.setPhysicalShown(false)
            physicalPair = nil
            if !physicalInFlight { physicalSession = nil }
            redrawIfPaused()
        }
        updateScheduling(); stateDidChange?()
    }
    func choosePhysicalExperiment(_ value: PhysicalExperiment) { state.choosePhysicalExperiment(value); stateDidChange?() }
    func choosePhysicalViscosity(_ index: Int) { state.choosePhysicalViscosity(index); stateDidChange?() }
    func choosePhysicalResolution(_ index: Int) { state.choosePhysicalResolution(index); stateDidChange?() }
    func setPhysicalRunning(_ value: Bool) { state.setPhysicalRunning(value); stateDidChange?() }
    func stepPhysical() {
        guard state.showsPhysical, !state.physical.running, !state.physical.finished else { return }
        setStreamShown(false)
        state.setSpectrum(false)
        physicalStepRequested = true
    }
    private var streamTask: Task<Void,Never>?
    func setStreamShown(_ on: Bool) {
        streamTask?.cancel(); streamTask = nil
        physicalSession?.stream = nil
        state.setStream(on); stateDidChange?()
    }
    /// Called with the session idle. Copy the bounded paused face arrays once;
    /// the solve runs off the main actor and never reads GPU storage itself.
    private func prepareStream(_ session: PhysicalLabSession, lab: PhysicalLab) {
        guard lab.wantsStream else {
            streamTask?.cancel(); streamTask = nil; session.stream = nil
            return
        }
        guard streamTask == nil, lab.streamMessage == nil, let steps = lab.latest?.steps else { return }
        let faces = session.solver.faceValues(), setup = session.setup
        streamTask = Task { [weak self,weak session] in
            let result = await Task.detached(priority:.userInitiated) {
                PeriodicStream.solve(setup,u:faces.u,v:faces.v)
            }.value
            guard !Task.isCancelled, let self, let session else { return }
            self.streamTask = nil
            guard self.physicalSession === session, self.state.physical.generation == lab.generation,
                  self.state.physical.wantsStream, self.state.physical.latest?.steps == steps else { return }
            let message: String
            if let result {
                let error = String(format:"Relative L2 velocity error %.4g%%.",100*result.error)
                if !result.validated { message = error+" Above 2%; lines suppressed." }
                else if self.allocationPolicy.allow(.stream), session.install(result) {
                    message = error+" Streamlines at ψ intervals of 0.2 L²/T."
                } else { message = "Unavailable: streamfunction texture allocation failed. Toggle to retry." }
            } else { message = "Unavailable: requires nonzero periodic flow with zero mean." }
            self.state.setStream(true,message:message); self.stateDidChange?()
        }
    }
    func restartPhysical() { state.restartPhysical(); stateDidChange?() }
    func choosePhysicalPair(_ index: Int) { state.choosePhysicalPair(index); stateDidChange?() }
    func setSpectrumShown(_ on: Bool) { state.setSpectrum(on); stateDidChange?() }
    func predictPhysical(_ index: Int) { state.predictPhysical(index); stateDidChange?() }
    func setPhysicalWhy(_ value: Bool) { state.setPhysicalWhy(value); stateDidChange?() }
    func setPhysicalCalculation(_ value: Bool) { state.setPhysicalCalculation(value); stateDidChange?() }
    func setPhysicalLegacy(_ value: Bool) { state.setPhysicalLegacy(value); stateDidChange?() }

    /// One frame of the physical experiment: rebuild or reset when its settings changed, else advance up to
    /// `physicalSubsteps` steps while running (one for Step), then draw the canvas. Free Play is not touched.
    private func drawPhysical(in view: MTKView) {
        clearInput()
        guard !physicalInFlight else { return }
        let lab = state.physical
        if let session = physicalSession, session.experiment != lab.experiment || session.setup != lab.setup || session.endTime != lab.endTime {
            physicalSession = nil
        }
        if physicalSession == nil {
            guard let session = PhysicalLabSession(metal: metal, lab: lab) else {
                state.failPhysical(PhysicalCopy.allocationFailure); updateScheduling(); stateDidChange?(); return
            }
            physicalSession = session; physicalNeedsReset = true; physicalSubsteps = 1
        }
        if physicalGeneration != lab.generation { physicalNeedsReset = true }
        guard let session = physicalSession, let drawable = view.currentDrawable else { return }
        if lab.wantsSpectrum, !lab.running, !physicalNeedsReset, !physicalStepRequested,
           lab.latest?.steps == Int(session.solver.state.step), lab.spectrum == nil, !lab.spectrumFailed {
            let result = allocationPolicy.allow(.spectrum) ? EnergySpectrum.snapshot(session.solver) : nil
            state.setSpectrum(true, result: result, failed: result == nil)
            stateDidChange?()
        }
        prepareStream(session,lab:lab)
        let command = metal.newCommandBuffer()
        command.label = "Physical experiment"
        let generation = lab.generation
        var advanced = true
        if physicalNeedsReset {
            physicalPair = nil
            if let other = lab.companion {
                if allocationPolicy.allow(.physicalPair), let pair = PhysicalPair(metal: metal, a: session, other: other) {
                    physicalPair = pair
                    pair.b.encodeReset(command: command)
                } else {
                    state.refusePhysicalPair()
                    stateDidChange?()
                }
            }
            session.encodeReset(command: command)
            physicalNeedsReset = false; physicalGeneration = generation
        } else if let physicalPair, (lab.running || physicalStepRequested), !lab.finished {
            physicalPair.advance(command)
        } else if lab.running, !lab.finished {
            session.encodeSteps(command: command, count: physicalSubsteps)
        } else if physicalStepRequested, !lab.finished {
            session.encodeSteps(command: command, count: 1)
        } else {
            advanced = false
        }
        physicalStepRequested = false
        session.encodeCanvas(command: command, destination: drawable.texture, viewport: physicalViewport(in: view, aspect: session.aspect))
        command.present(drawable)
        physicalInFlight = true
        let substeps = physicalSubsteps, running = lab.running
        command.addCompletedHandler { [weak self] buffer in
            let gpu = buffer.gpuEndTime - buffer.gpuStartTime
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.physicalInFlight = false
                    guard self.state.showsPhysical, self.physicalSession === session else {
                        if !self.state.showsPhysical { self.physicalSession = nil }
                        return
                    }
                    guard advanced else { return }
                    session.addGPUTime(gpu)
                    if running, substeps == self.physicalSubsteps {
                        if gpu < 0.004 { self.physicalSubsteps = min(32, substeps * 2) } else if gpu > 0.012 { self.physicalSubsteps = max(1, substeps / 2) }
                    }
                    let sample = self.physicalPair?.sample() ?? session.sample()
                    guard self.state.acceptPhysical(sample, generation: generation) else { return }
                    // Readouts refresh at about 10 Hz while running; immediately for a step, a reset or the end.
                    let now = CACurrentMediaTime()
                    if !running || sample.finished || sample.halt != nil || now - self.physicalLastNotice > 0.1 {
                        self.physicalLastNotice = now
                        self.stateDidChange?()
                    }
                }
            }
        }
        command.commit()
    }

    /// The largest rectangle of the domain's aspect ratio inside the canvas area.
    private(set) var prescribedRun: PrescribedSession2D?
    private(set) var prescribedCanvas: PrescribedCanvas?
    private var rootTask: Task<Void,Never>?

    func closePrescribed() {
        rootTask?.cancel(); rootTask = nil
        prescribedCanvas = nil; prescribedRun = nil; state.prescribed = PrescribedLab()
        if state.mode == .freePlay { replaceSimulation(reset: false) }   // a resize or rotation while Free Play was covered
        updateScheduling(); redrawIfPaused(); stateDidChange?()
    }
    func editExpression(_ id: String, _ value: String) {
        if id == "vision.prescribed.u" { state.prescribed.u = value }
        if id == "vision.prescribed.v" { state.prescribed.v = value }
    }
    func openPrescribed(_ field: PrescribedField, half: Bool = false, fine: Bool = false) {
        if swirlPair != nil { setComparisonShown(false) }
        guard state.mode == .freePlay, !state.showsPhysical else { return }
        guard allocationPolicy.allow(.prescribed), let canvas = PrescribedCanvas(metal:metal,field:field,refined:fine) else {
            state.prescribed.message = "Unavailable: prescribed allocation failed. Retry to open."
            stateDidChange?(); return
        }
        cancelStepDrain(); clearInput(); clearContourLabels()
        state.openPrescribed()
        var lab = state.prescribed
        lab.diffusionSteps = 0
        lab.prediction = nil
        lab.field = field; lab.halfStep = half; lab.refined = fine
        lab.running = false; lab.errorText = ""; lab.message = ""
        switch field {
        case .rotation: lab.u = "-y"; lab.v = "x"
        case .saddle: lab.u = "x"; lab.v = "-y"
        case .translation: lab.u = "0.25"; lab.v = "0"
        default: break
        }
        let run = PrescribedSession2D(field:field,halfStep:half)
        lab.refresh(run); state.prescribed = lab
        prescribedRun = run; prescribedCanvas = canvas
        let command = metal.newCommandBuffer()
        canvas.encode(command,interval:nil,time:0)
        command.commit()
        locateRoots()
        updateScheduling(); redrawIfPaused(); stateDidChange?()
    }
    private func locateRoots() {
        rootTask?.cancel()
        guard let canvas = prescribedCanvas, let run = prescribedRun else { return }
        let field = run.field, time = run.time
        state.prescribed.roots = []; state.prescribed.rootStatus = "Pending"
        rootTask = Task { [weak self,weak canvas] in
            let worker = Task.detached(priority:.userInitiated) { try? field.roots(at:time) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, let canvas, self.prescribedCanvas === canvas,
                  self.prescribedRun?.time == time, !self.state.prescribed.running else { return }
            let roots = result ?? []
            self.state.prescribed.roots = roots
            let f = PhysicalFormat.number
            self.state.prescribed.rootStatus = result == nil ? "Unavailable: root sampling failed" :
                roots.isEmpty ? "No bracketed roots" : roots.prefix(4).map {
                    "\($0.kind) (\(f($0.position.x)), \(f($0.position.y)))"
                }.joined(separator:" · ")+(roots.count>4 ? " · more on canvas" : "")
            self.redrawIfPaused(); self.stateDidChange?()
        }
    }
    func prescribedAction(_ key: String, index: Int = 0) {
        if key == "open" { openPrescribed(.rotation); return }
        guard state.prescribed.shows, let canvas = prescribedCanvas else { return }
        let lab = state.prescribed
        if lab.diffusionSteps > 0 && !["close","diffuse","reset","preset","apply"].contains(key) { return }
        switch key {
        case "diffuse":
            guard !lab.running else { return }
            if lab.diffusionSteps == 0 {
                guard let zero = try? VelocityExpression("0") else { return }
                openPrescribed(.custom(zero,zero))
                guard prescribedCanvas !== canvas else { return }
                rootTask?.cancel()
                state.prescribed.roots = []
                state.prescribed.follow = false; state.prescribed.instruments = false
                state.prescribed.layer = 3
            }
            guard let heat = prescribedCanvas else { return }
            state.prescribed.diffusionSteps += 32
            let steps = state.prescribed.diffusionSteps
            state.prescribed.errorText = "Pending"
            let cmd = metal.newCommandBuffer()
            heat.diffusePatch(cmd,count:32)
            heat.measure(cmd) { [weak self,weak heat] value in
                guard let self, let heat, self.prescribedCanvas === heat, self.state.prescribed.diffusionSteps == steps else { return }
                self.state.prescribed.errorText = "Dye L1: "+(value.map(PhysicalFormat.number) ?? "unavailable: readback failed")
                self.stateDidChange?()
            }
            cmd.commit()
        case "reset" where lab.diffusionSteps > 0: openPrescribed(.rotation); return
        case "close": closePrescribed(); return
        case "preset":
            guard PrescribedField.presets.indices.contains(index) else { return }
            openPrescribed(PrescribedField.presets[index]); return
        case "apply":
            do {
                let u = try VelocityExpression(lab.u)
                do { openPrescribed(.custom(u,try VelocityExpression(lab.v))); return }
                catch { state.prescribed.message = "v · \(error)" }
            } catch { state.prescribed.message = "u · \(error)" }
        case "reset","half","fine":
            openPrescribed(lab.field,half:key == "half" ? !lab.halfStep : lab.halfStep,
                           fine:key == "fine" ? !lab.refined : lab.refined); return
        case "layer": if (0...3).contains(index) { state.prescribed.layer = index }
        case "observer": state.prescribed.follow = index == 1
        case "component": if (0...1).contains(index) { state.prescribed.component = index }
        case "predict": state.prescribed.prediction = index
        case "contours": state.prescribed.contours.toggle()
        case "instruments": state.prescribed.instruments.toggle()
        case "reverse":
            guard !lab.running, lab.time > 0, !lab.reversing else { return }
            prescribedRun?.reverse(); state.prescribed.running = true
            state.prescribed.errorText = "Returning · dye L1 pending"
        case "run":
            guard !lab.finished else { return }
            state.prescribed.running.toggle()
            if lab.running { locateRoots() }
        case "step":
            guard !lab.running, !lab.finished else { return }
            let command = metal.newCommandBuffer()
            advancePrescribed(command,canvas:canvas)
            command.commit()
            locateRoots()
        default: return
        }
        if let run = prescribedRun { state.prescribed.refresh(run) }
        updateScheduling(); redrawIfPaused(); stateDidChange?()
    }
    private func advancePrescribed(_ command: MTLCommandBuffer, canvas: PrescribedCanvas) {
        do {
            guard let interval = try prescribedRun?.advance(), let run = prescribedRun else { return }
            canvas.encode(command,interval:interval,time:run.time)
            if run.finished && run.reverseIndex != nil {
                let rms = run.rms
                canvas.measure(command) { [weak self,weak canvas] value in
                    guard let self, let canvas, self.prescribedCanvas === canvas else { return }
                    let f = PhysicalFormat.number
                    self.state.prescribed.errorText = "Survivor RMS \(rms.map(f) ?? "unavailable") units · dye L1 \(value.map(f) ?? "unavailable: readback failed")"
                    self.stateDidChange?()
                }
            }
            if run.finished || run.history.count.isMultiple(of:6) {
                state.prescribed.refresh(run)
                if run.finished { updateScheduling(); locateRoots() }
                stateDidChange?()
            }
        } catch {
            state.prescribed.running = false; state.prescribed.message = "\(error)"
            updateScheduling(); stateDidChange?()
        }
    }
    private func drawPrescribed(in view: MTKView, presentationOnly: Bool) {
        guard let canvas = prescribedCanvas, semaphore.wait(timeout:.now()) == .success else { return }
        let command = metal.newCommandBuffer()
        if !presentationOnly && state.prescribed.running { advancePrescribed(command,canvas:canvas) }
        if let run = prescribedRun, let drawable = view.currentDrawable {
            let viewport = physicalViewport(in:view,aspect:run.field.gyre ? 2 : 1)
            canvas.draw(command,target:drawable.texture,viewport:viewport,geometry:simulation,run:run,
                        lab:state.prescribed,reduceMotion:reduceMotion)
            command.present(drawable)
        }
        command.addCompletedHandler { [semaphore] _ in semaphore.signal() }
        command.commit()
    }
    private func physicalViewport(in view: MTKView, aspect: Double) -> MTLViewport {
        let scaleX = view.drawableSize.width / max(1, view.bounds.width)
        let scaleY = view.drawableSize.height / max(1, view.bounds.height)
        let available = (lessonAvailableRect ?? view.bounds).insetBy(dx: 8, dy: 8)
        var width = available.width, height = width / aspect
        if height > available.height { height = available.height; width = height * aspect }
        let rect = CGRect(x: available.midX - width / 2, y: available.midY - height / 2, width: max(1, width), height: max(1, height))
        return MTLViewport(originX: rect.minX * scaleX, originY: rect.minY * scaleY,
                           width: rect.width * scaleX, height: rect.height * scaleY, znear: 0, zfar: 1)
    }

    // MARK: Fluid Lab matched comparison

    /// Creates run B before touching A, so a refused allocation leaves A exactly as it was.
    func setComparisonShown(_ value: Bool) {
        guard value else {
            comparison = nil; swirlPair = nil; state.setComparisonShown(false)
            redrawIfPaused(); stateDidChange?(); return
        }
        guard state.offersComparison || state.offersSwirl, !state.comparing else { return }
        if state.mode == .freePlay, let simulation {
            let pair = allocationPolicy.allow(.swirlPair) ? withAllBuffersDrained {
                SwirlPair(metal: metal, a: simulation, source: visualization, step: state.stepCount, tuning: state.tuning)
            } : nil
            guard let pair else {
                state.failComparison(ComparisonCopy.allocationFailure)
                stateDidChange?()
                return
            }
            cancelStepDrain()
            clearInput()
            state.cancelPendingSteps()
            if !state.userPaused { state.togglePause() }
            swirlPair = pair
            historySampler = nil
            state.setComparisonShown(true)
            state.setComparisonWide(false)
            state.setComparisonView(.a)
            updateScheduling()
            redrawIfPaused()
            stateDidChange?()
            return
        }
        guard let lesson = state.mode.experiment, let adjustment = state.adjustment else { return }
        var variable = state.comparison.variable
        if !ComparisonVariable.offered(for: lesson).contains(variable) { variable = ComparisonVariable.offered(for: lesson)[0] }
        guard let setup = ComparisonSetup.make(lesson: lesson, adjustment: adjustment, variable: variable),
              let session = ComparisonSession(metal: metal, setup: setup) else {
            state.failComparison(ComparisonCopy.allocationFailure); stateDidChange?(); return
        }
        cancelStepDrain(); clearInput()
        comparison = session; projectionTrace = nil
        historySampler = nil
        state.setComparisonShown(true); state.setComparisonVariable(variable)
        updateComparisonLayout()
        state.beginReset(); replaceSimulation(reset: true)
        stateDidChange?()
    }
    func setComparisonVariable(_ value: ComparisonVariable) {
        guard state.comparing, value != state.comparison.variable else { return }
        state.setComparisonVariable(value)
        restartCurrentSimulation()
    }
    func setComparisonView(_ value: ComparisonView) { state.setComparisonView(value); redrawIfPaused(); stateDidChange?() }
    func predictComparison(_ value: ComparisonPrediction) { state.predictComparison(value); stateDidChange?() }
    func setComparisonWhy(_ value: Bool) { state.setComparisonWhy(value); stateDidChange?() }
    func setComparisonCalculation(_ value: Bool) { state.setComparisonCalculation(value); stateDidChange?() }
    func moveComparisonCursor(by delta: Int) { state.moveComparisonCursor(by: delta); stateDidChange?() }
    func showLatestComparisonSample() { state.showLatestComparisonSample(); stateDidChange?() }
    /// Square panes laid out in view points within the lesson's free area, like `viewport(in:)`, then
    /// converted per axis: the drawable need not share the view's aspect ratio.
    private func comparisonViewports(count: Int, in view: MTKView) -> [MTLViewport] {
        let scaleX = view.drawableSize.width / max(1, view.bounds.width)
        let scaleY = view.drawableSize.height / max(1, view.bounds.height)
        let available = lessonAvailableRect ?? view.bounds
        return ComparisonSession.paneViewports(count: count, width: available.width, height: available.height).map {
            MTLViewport(originX: (available.minX + $0.originX) * scaleX, originY: (available.minY + $0.originY) * scaleY,
                        width: $0.width * scaleX, height: $0.height * scaleY, znear: 0, zfar: 1)
        }
    }
    /// Side by side needs a free canvas area at least 1.2 times as wide as tall.
    private func updateComparisonLayout() {
        if swirlPair != nil { return }
        guard let view = metalView else { return }
        let available = lessonAvailableRect ?? view.bounds
        guard available.width > 0, available.height > 0 else { return }
        let wide = available.width >= 1.2 * available.height
        if state.comparison.wide != wide { state.setComparisonWide(wide); stateDidChange?() }
    }
    /// Called inside a reset: B restarts with A in the same command buffer and records step 0.
    private func prepareComparison(command: MTLCommandBuffer, a: FluidSimulation) {
        guard let setup = state.comparisonSetup else { comparison = nil; return }
        if comparison?.setup != setup { comparison = ComparisonSession(metal: metal, setup: setup) }
        guard let comparison else { state.failComparison(ComparisonCopy.allocationFailure); return }
        comparison.encodeReset(command: command, seed: state.paths.seed)
        encodeComparisonSample(command: command, session: comparison, step: 0, a: a)
    }
    private func encodeComparisonSample(command: MTLCommandBuffer, session: ComparisonSession, step: Int, a: FluidSimulation? = nil) {
        guard let a = a ?? simulation else { return }
        let generation = state.lab.snapshotGeneration
        session.encodeSample(command: command, a: a, step: step) { [weak self] sample in
            self?.receiveComparisonSample(sample, generation: generation)
        }
    }
    func receiveComparisonSample(_ sample: ComparisonSample?, generation: UInt64) {
        guard state.comparing, generation == state.lab.snapshotGeneration else { return }
        guard let sample else {
            state.noteComparisonFailure(ComparisonCopy.sampleFailure)
            restartCurrentSimulation(); return
        }
        guard state.acceptComparisonSample(sample, generation: generation) else { return }
        if !state.shouldAdvance || sample.step % 6 == 0 || state.complete { stateDidChange?() }
    }

    // MARK: Fluid Lab Equation Explorer

    func setProjectionShown(_ value: Bool) {
        state.setProjectionShown(value)
        if !state.showsProjection { projectionTrace = nil }
        redrawIfPaused(); stateDidChange?()
    }
    /// Paused only: the next accepted step, by Step or Run, is captured. The trace is reused across captures.
    func armProjectionCapture() {
        guard state.canArmProjection, let simulation else { return }
        if let trace = projectionTrace, trace.width != simulation.width || trace.height != simulation.height { projectionTrace = nil }
        if projectionTrace == nil { projectionTrace = ProjectionTrace(metal: metal, width: simulation.width, height: simulation.height) }
        if projectionTrace == nil { state.failProjection(ProjectionCopy.allocationFailure) } else { state.armProjection() }
        redrawIfPaused(); stateDidChange?()
    }
    /// Releases the trace; the simulation is not touched.
    func clearProjectionCapture() {
        state.clearProjectionCapture(); projectionTrace = nil
        redrawIfPaused(); stateDidChange?()
    }
    func selectProjectionStage(_ stage: ProjectionStage?) { state.selectProjectionStage(stage); redrawIfPaused(); stateDidChange?() }
    func selectProjectionIteration(_ index: Int) { state.selectProjectionIteration(index); redrawIfPaused(); stateDidChange?() }
    func predictProjection(_ value: ProjectionPrediction) { state.predictProjection(value); stateDidChange?() }
    func setProjectionWhy(_ value: Bool) { state.setProjectionWhy(value); stateDidChange?() }
    func setProjectionCalculation(_ value: Bool) { state.setProjectionCalculation(value); stateDidChange?() }
    private func encodeProjectionDiagnostics(command: MTLCommandBuffer, fromStep step: Int) {
        let generation = state.lab.snapshotGeneration
        guard let trace = projectionTrace, let simulation, trace.width == simulation.width, trace.height == simulation.height else {
            state.failProjection(ProjectionCopy.allocationFailure); return
        }
        let encoded = trace.encodeDiagnostics(command: command, simulation: simulation) { [weak self] value in
            self?.receiveProjection(value, fromStep: step, generation: generation)
        }
        if !encoded { state.failProjection(ProjectionCopy.busy) }
    }
    func receiveProjection(_ value: ProjectionDiagnostics?, fromStep step: Int, generation: UInt64) {
        guard state.acceptProjection(value, fromStep: step, generation: generation) else { return }
        redrawIfPaused(); stateDidChange?()
    }

    // MARK: Fluid Lab material grid, paths and circulation

    var labToolsShown: Bool { state.showsGrid || state.showsPaths || state.showsLoop }
    private func ensureLabTools() -> LabToolsEngine? {
        if labTools == nil, allocationPolicy.allow(.labTools) { labTools = LabToolsEngine(metal: metal) }
        return labTools
    }
    private var pendingTracerFailure: (CanvasTool, String)?
    /// Snapshot each readback last encoded. A retry re-encodes only readbacks whose snapshot is not already requested,
    /// so one shared retry flag cannot keep the three readbacks re-requesting each other (and every slot busy) while
    /// paused. Cleared by any explicit tool change.
    private var labRequested: [CanvasTool: LabSnapshotID] = [:]
    static func allocationFailure(_ tool: CanvasTool) -> String {
        "Unavailable: the \(tool.title) could not be allocated. The fluid and step are unchanged; turn it on again to retry."
    }
    /// Creates (if needed) and releases the tracers shown tools need on `simulation`, in `command`. With
    /// `releaseExisting`, tracers that already exist are released again too (grid resize). Writes only tracer buffers.
    private func prepareTracers(on simulation: FluidSimulation, command: MTLCommandBuffer, releaseExisting: Bool) {
        let step = state.stepCount
        let hadGrid = simulation.materialGrid != nil, hadSeed = simulation.seedTracer != nil
        if state.showsGrid || (releaseExisting && hadGrid) {
            if simulation.ensureMaterialGrid(policy: allocationPolicy) != nil {
                if !hadGrid || releaseExisting, let layout = simulation.encodeReleaseMaterialGrid(command: command, mode: state.mode) {
                    state.noteGridReleased(step: step, layout: layout); labTools?.latestNodes = nil
                } else if hadGrid {
                    state.noteGridReleased(step: 0, layout: simulation.materialLayout(for: state.mode))
                }
            } else { pendingTracerFailure = (.grid, Self.allocationFailure(.grid)) }
        }
        if state.showsPaths || (releaseExisting && hadSeed) {
            if simulation.ensureSeedTracer(policy: allocationPolicy) != nil {
                if !hadSeed || releaseExisting {
                    simulation.encodeReleaseSeed(command: command, seed: state.paths.seed, step: step)
                    labTools?.trailStartStep = step
                } else { labTools?.trailStartStep = 0 }
                if state.paths.showsStreak, let tracer = simulation.seedTracer, tracer.streak == nil {
                    if allocationPolicy.allow(.streakline) {
                        tracer.streak = Streakline(metal: metal, seed: simulation.geometry.normalized(state.paths.seed), command: command)
                    }
                    if tracer.streak == nil { state.setStreakShown(false, failed: true) }
                }
            } else { pendingTracerFailure = (.paths, Self.allocationFailure(.paths)) }
        }
    }
    /// Shows a tool's tracer on the live simulation, creating and releasing it at the current step if needed.
    /// Returns false (and records why) when it cannot be allocated; the fluid and step are untouched.
    private func showTracer(_ tool: CanvasTool) -> Bool {
        guard let simulation else { return false }
        guard ensureLabTools() != nil else { state.failTool(tool, reason: Self.allocationFailure(tool)); return false }
        let exists = tool == .grid ? simulation.materialGrid != nil : simulation.seedTracer != nil
        if exists { return true }
        let created = tool == .grid ? simulation.ensureMaterialGrid(policy: allocationPolicy) != nil
                                    : simulation.ensureSeedTracer(policy: allocationPolicy) != nil
        guard created else { state.failTool(tool, reason: Self.allocationFailure(tool)); return false }
        releaseTracer(tool, on: simulation)
        return true
    }
    private func releaseTracer(_ tool: CanvasTool, on simulation: FluidSimulation) {
        let command = metal.newCommandBuffer()
        command.label = tool == .grid ? "Release material grid" : "Release seed marker"
        if tool == .grid {
            if let layout = simulation.encodeReleaseMaterialGrid(command: command, mode: state.mode) {
                state.noteGridReleased(step: state.stepCount, layout: layout); labTools?.latestNodes = nil
            }
        } else {
            simulation.encodeReleaseSeed(command: command, seed: state.paths.seed, step: state.stepCount)
            labTools?.trailStartStep = state.stepCount
        }
        command.commit()
    }
    /// Releases the material grid again at its starting square at the current step (fluid untouched).
    func releaseGrid() {
        guard state.showsGrid, !state.resetting, let simulation, simulation.materialGrid != nil else { return }
        releaseTracer(.grid, on: simulation)
        labToolChanged()
    }
    /// Gives canvas input to `owner`; ends the previous gesture and clears queued brush contacts, keeping overlays.
    func setInputOwner(_ owner: CanvasInputOwner) {
        let wasProbe = state.inputOwner == .probe
        state.setInputOwner(owner)
        if wasProbe, state.inputOwner != .probe { resetProbeTransientState() }
        loopDrag = nil
        polygonStroke = []; polygonVertex = nil
        clearInput()
        redrawIfPaused()
        stateDidChange?()
    }
    private func resetLabTransientState() {
        labNeedsSample = false; loopDrag = nil; labRequested.removeAll()
        polygonStroke = []; polygonVertex = nil
        labTools?.resetTransientState()
    }
    private func labToolChanged(sample: Bool = true) {
        labRequested.removeAll()
        if sample { requestLabSamples() }
        redrawIfPaused()
        stateDidChange?()
    }
    /// Turning on a canvas tool turns Inspect off; keep the probe's transient state consistent.
    private func changeCanvasTool(_ change: () -> Void) {
        let wasInspecting = state.lab.isInspecting
        change()
        if wasInspecting, !state.lab.isInspecting { resetProbeTransientState() }
        clearInput()
    }
    func setDisplayStyle(_ value: DisplayStyle) {
        movingLIC = nil; motionRefused = false
        state.reportLIC("")
        state.setStyle(value); redrawIfPaused(); stateDidChange?()
    }
    private func advanceLIC(_ command: MTLCommandBuffer, in view: MTKView) {
        guard state.style == .engraved, state.labSession == .legacy2D,
              !state.science.enabled, !state.displaysInks else { movingLIC = nil; return }
        guard state.shouldAdvance else { return }
        if reduceMotion {
            state.reportLIC("Paused only · Reduce Motion is on.")
            return
        }
        let vp = viewport(in:view)
        let size = MovingLIC.size(width:Int(vp.width),height:Int(vp.height))
        if let layer = movingLIC, layer.output.width != size.x || layer.output.height != size.y { movingLIC = nil }
        if movingLIC == nil && !motionRefused {
            if allocationPolicy.allow(.movingLIC) { movingLIC = MovingLIC(metal:metal,size:size) }
            motionRefused = movingLIC == nil
        }
        guard let movingLIC else {
            state.reportLIC("Paused only · moving texture allocation failed. Select Engraved again to retry.")
            return
        }
        movingLIC.advance(command,velocity:simulation.velocity.ping,generation:state.lab.snapshotGeneration,step:state.stepCount)
        state.reportLIC("Moving · half resolution, capped at 1024 px · every step.")
    }
    func setGridShown(_ value: Bool) {
        if value {
            guard state.offersGrid, CanvasToolCapabilities.marginReason(.grid, grid: state.grid) == nil else { stateDidChange?(); return }
            guard showTracer(.grid) else { stateDidChange?(); return }
        }
        changeCanvasTool { state.setGridShown(value) }; labToolChanged()
    }
    func setSelectingCell(_ value: Bool) { changeCanvasTool { state.setSelectingCell(value) }; labToolChanged(sample: false) }
    @discardableResult func selectGridCell(_ cell: SIMD2<Int32>) -> Bool {
        guard state.selectGridCell(cell) else { return false }
        labToolChanged(); return true
    }
    func predictShape(_ value: ShapePrediction) { state.predictShape(value); stateDidChange?() }
    func setShapeWhy(_ value: Bool) { state.setShapeWhy(value); stateDidChange?() }
    func setShapeCalculation(_ value: Bool) { state.setShapeCalculation(value); stateDidChange?() }
    func setStreamlineShown(_ value: Bool) {
        if value {
            guard state.offersPaths, CanvasToolCapabilities.marginReason(.paths, grid: state.grid) == nil, showTracer(.paths) else { stateDidChange?(); return }
        }
        changeCanvasTool { state.setStreamlineShown(value) }; labToolChanged()
    }
    func setTrailShown(_ value: Bool) {
        if value {
            guard state.offersPaths, CanvasToolCapabilities.marginReason(.paths, grid: state.grid) == nil, showTracer(.paths) else { stateDidChange?(); return }
        }
        changeCanvasTool { state.setTrailShown(value) }; labToolChanged()
    }
    func setStreakShown(_ value: Bool) {
        if value {
            guard state.offersPaths, CanvasToolCapabilities.marginReason(.paths, grid: state.grid) == nil,
                  showTracer(.paths), let tracer = simulation?.seedTracer else { stateDidChange?(); return }
            if tracer.streak == nil {
                let command = metal.newCommandBuffer()
                let seed = state.grid.normalized(state.paths.seed)
                guard allocationPolicy.allow(.streakline), let ring = Streakline(metal: metal, seed: seed, command: command)
                else { state.setStreakShown(false, failed: true); stateDidChange?(); return }
                tracer.streak = ring
                command.commit()
            }
        }
        changeCanvasTool { state.setStreakShown(value) }; labToolChanged()
    }
    func setPlacingSeed(_ value: Bool) { changeCanvasTool { state.setPlacingSeed(value) }; labToolChanged(sample: false) }
    @discardableResult func placeSeed(_ point: SIMD2<Float>) -> Bool {
        guard state.placeSeed(point) else { return false }
        restartTrail(); labToolChanged(); return true
    }
    func resetSeed() { state.resetSeed(); restartTrail(); labToolChanged() }
    func predictPath(_ value: PathPrediction) { state.predictPath(value); stateDidChange?() }
    func setPathWhy(_ value: Bool) { state.setPathWhy(value); stateDidChange?() }
    func setPathCalculation(_ value: Bool) { state.setPathCalculation(value); stateDidChange?() }
    /// Releases the seed marker again from the current seed at the current step.
    private func restartTrail() {
        state.noteStreakReset()
        guard let simulation, simulation.seedTracer != nil else { return }
        releaseTracer(.paths, on: simulation)
    }
    func setLoopShown(_ value: Bool) {
        if value {
            guard state.offersLoop, CanvasToolCapabilities.marginReason(.loop, grid: state.grid) == nil else { stateDidChange?(); return }
            guard ensureLabTools() != nil else { state.failTool(.loop, reason: Self.allocationFailure(.loop)); stateDidChange?(); return }
        }
        changeCanvasTool { state.setLoopShown(value) }; labToolChanged()
    }
    func setPolygon(_ on: Bool) {
        polygonStroke = []; polygonVertex = nil
        changeCanvasTool { state.setPolygon(on) }; labToolChanged()
    }
    func editPolygon(_ edit: PolygonLoop.Edit) { state.editPolygon(edit); labToolChanged() }
    func setLoopCircle(_ circle: LoopCircle) { state.setLoopCircle(circle); labToolChanged() }
    func applyLoopPreset(_ preset: LoopPreset) { state.applyLoopPreset(preset); labToolChanged() }
    func moveLoop(by delta: SIMD2<Float>) {
        var circle = state.loop.circle; circle.centre += delta; setLoopCircle(circle)
    }
    func resizeLoop(by delta: Float) {
        var circle = state.loop.circle; circle.radius = max(LoopCircle.minimumRadius, circle.radius + delta); setLoopCircle(circle)
    }
    func setLoopResolution(_ value: LoopResolution) { state.setLoopResolution(value); labToolChanged() }
    func setContours(_ value: Bool) {
        state.setContours(value, extent: state.loop.result.value?.primary.curlExtent)
        if state.science.preset != nil { scientific = nil; clearContourLabels() }
        redrawIfPaused(); stateDidChange?()
    }
    private func clearContourLabels() {
        for label in contourLabels { label.removeFromSuperlayer() }
        contourLabels.removeAll(); labelID = nil
    }
    private func placeLabels(_ sample: ContourSample, view: MTKView, size: SIMD2<Float>, id: LabSnapshotID) {
        clearContourLabels()
        guard !sample.segments.isEmpty, !sample.truncated else { return }
        let vp = viewport(in:view)
        let sx = view.bounds.width/max(1,view.drawableSize.width), sy = view.bounds.height/max(1,view.drawableSize.height)
        var excluded = view.subviews.filter { !$0.isHidden }.map(\.frame)
        let canvas = CGRect(x:vp.originX*sx,y:vp.originY*sy,width:vp.width*sx,height:vp.height*sy)
        for (p,value) in sample.labels(size:size,grid:state.grid.size) {
            let x = canvas.minX+CGFloat(p.x)*canvas.width
            var y = canvas.minY+CGFloat(p.y)*canvas.height
            #if os(macOS)
            if !view.isFlipped { y = view.bounds.height-y }
            #endif
            let rect = CGRect(x:x-40,y:y-9,width:80,height:18)
            guard canvas.contains(rect), !excluded.contains(where: { $0.intersects(rect) }) else { continue }
            let label = CATextLayer()
            label.string = String(format:"%.4g",value); label.fontSize = 12
            label.alignmentMode = .center; label.contentsScale = 1/max(sx,0.01)
            label.backgroundColor = CGColor(gray:0,alpha:0.82); label.foregroundColor = CGColor(gray:1,alpha:1)
            label.frame = rect; label.cornerRadius = 4
            #if os(macOS)
            view.layer?.addSublayer(label)
            #else
            view.layer.addSublayer(label)
            #endif
            excluded.append(rect.insetBy(dx:-12,dy:-8)); contourLabels.append(label)
            if contourLabels.count == 18 { break }
        }
        labelID = id
    }
    func setScience(_ on: Bool) {
        guard !on || state.supports(.probe) else { return }
        if !on { scientific = nil; clearContourLabels() }
        else if scientific == nil && allocationPolicy.allow(.scientific) { scientific = ScientificRenderer(metal:metal) }
        let active = scientific != nil
        state.adjustScience {
            $0.enabled = active; $0.failed = on && !active
            if active { $0.preset = nil }
        }
        redrawIfPaused(); stateDidChange?()
    }
    func changeScience(_ edit: (inout ScientificFields, Int) -> Void) {
        let index = state.scientificIndex
        state.adjustScience { edit(&$0,index) }
        redrawIfPaused(); stateDidChange?()
    }
    func predictLoop(_ value: LoopPrediction) { state.predictLoop(value); stateDidChange?() }
    /// V1.4: a reversible view of the same scene; the fluid, field, camera, step and tool layers are untouched.
    func setWorkspaceView(_ value: WorkspaceView) { state.setWorkspaceView(value); stateDidChange?() }
    func setHistoryShown(_ on: Bool) {
        guard !on || state.supports(.probe) else { return }
        if on && historySampler == nil && allocationPolicy.allow(.histories) { historySampler = HistorySampler(metal: metal) }
        if !on { historySampler = nil }
        state.configureHistory(on && historySampler != nil, failed: on && historySampler == nil)
        stateDidChange?()
    }
    func setInks(_ on: Bool, ribbons: Bool = false, restoring: Bool = false) {
        if on && swirlPair != nil { setComparisonShown(false) }
        guard state.mode == .freePlay, let simulation else { return }
        defer { redrawIfPaused(); stateDidChange?() }
        if !on { inkPair = nil; state.releaseInks(false); return }
        if inkPair == nil && allocationPolicy.allow(.inks) {
            inkPair = InkPair(metal:metal,geometry:simulation.geometry)
        }
        guard let inkPair else { state.releaseInks(false,failed:true); return }
        let reveal = !restoring && (state.inks.release == nil || ribbons)
        if reveal { scientific = nil; clearContourLabels() }
        state.releaseInks(true,reveal:reveal)
        let command = metal.newCommandBuffer()
        if ribbons { inkPair.ribbons(command,simulation:simulation) } else { inkPair.clear(command) }
        measureInks(command,pair:inkPair)
        command.commit()
        if state.inks.bloom != 0 && inkPair.glow == nil { setBloom(state.inks.bloom) }
    }
    func selectInk(_ index: Int) { state.selectInk(index); stateDidChange?() }
    func setPlayback(_ divisor: Int) { state.setPlayback(divisor); stateDidChange?() }
    func setExposure(_ exposure: Float) { state.setExposure(exposure); redrawIfPaused(); stateDidChange?() }
    func setBloom(_ divisor: Int) {
        guard let inkPair else { return }
        let allowed = divisor == 0 || allocationPolicy.allow(.bloom)
        let ok = allowed && inkPair.configureBloom(divisor,metal:metal)
        if !ok { _ = inkPair.configureBloom(0,metal:metal) }
        state.setBloom(ok ? divisor : 0,failed:!ok)
        redrawIfPaused(); stateDidChange?()
    }
    func viewInk(_ index: Int) {
        scientific = nil; clearContourLabels()
        state.viewInk(index); redrawIfPaused(); stateDidChange?()
    }
    private func measureInks(_ command: MTLCommandBuffer, pair: InkPair) {
        let id = state.inkID
        pair.measure(command) { [weak self,weak pair] value in
            guard let self, let pair, self.inkPair === pair, self.state.acceptInks(value,id:id) else { return }
            if !self.state.shouldAdvance || id.step%6 == 0 { self.stateDidChange?() }
        }
    }
    func chooseHistory(_ metric: HistoryMetric) { state.selectMetric(metric); stateDidChange?() }
    func moveHistory(_ delta: Int?) { state.moveHistoryCursor(delta); stateDidChange?() }
    func markDyeBaseline() { state.setDyeBaseline(); stateDidChange?() }
    private func encodeHistory(_ command: MTLCommandBuffer, injected: Bool) {
        guard let sampler = historySampler, let entry = state.reserveHistory(injected: injected) else { return }
        let encoded = sampler.encode(command: command, simulation: simulation, cell: state.shape.cell, alongside: { [self] e in
            guard state.showsPaths, state.paths.showsStreamline, let tools = labTools else { return }
            tools.flowLines.trace(in:e,velocity:simulation.velocity.ping,seed:simulation.geometry.normalized(state.paths.seed))
            tracedCommand = command
        }) { [weak self, weak sampler] values in
            guard let self, let sampler, self.historySampler === sampler,
                  self.state.finishHistory(entry, values) else { return }
            if !self.state.shouldAdvance || entry.id.step % 6 == 0 { self.stateDidChange?() }
        }
        if !encoded { _ = state.finishHistory(entry,nil) }
    }
    func setMagnifying(_ on: Bool) {
        state.setMagnifying(on)
        if !on { operatorTrace = nil }
        else if state.measuresOperators { prepareOperatorTrace() }
        stateDidChange?()
    }
    private func prepareOperatorTrace() {
        if operatorTrace == nil && allocationPolicy.allow(.operatorTrace) {
            operatorTrace = OperatorTrace(device: metal.device)
        }
        state.setTraceUnavailable(operatorTrace == nil)
    }
    func selectOperatorTerm(_ index: Int) { state.selectOperatorTerm(index); stateDidChange?() }
    func predictOperator(_ index: Int) { state.predictOperator(index); stateDidChange?() }
    func selectGlyph(_ index: Int) { state.selectGlyph(index); stateDidChange?() }
    func setPanelsHidden(_ value: Bool) { state.setPanelsHidden(value); stateDidChange?() }
    func predictLearn(_ value: ProbePrediction) { state.predictLearn(value); stateDidChange?() }
    func setLoopWhy(_ value: Bool) { state.setLoopWhy(value); stateDidChange?() }
    func setLoopCalculation(_ value: Bool) { state.setLoopCalculation(value); stateDidChange?() }

    enum LabPointerPhase { case began, moved, ended }
    /// Routes a canvas pointer to the active release 2/3 tool. Returns false when none is active,
    /// so the platform keeps its normal canvas behaviour. The probe is handled separately.
    @discardableResult func labPointer(_ phase: LabPointerPhase, atPointYDown point: CGPoint, in view: MTKView) -> Bool {
        guard !state.mode.is3D, state.canvasToolActive, !state.probeOwnsInput, let simulation else { return false }
        let viewport = viewport(in: view)
        let geometry = simulation.geometry
        let p = geometry.gridPoint(viewPointYDown: point, boundsSize: view.bounds.size, drawableSize: view.drawableSize,
            viewport: LabViewport(x: viewport.originX, y: viewport.originY, width: viewport.width, height: viewport.height))
        if state.inputOwner == .loop, state.showsLoop {
            if let polygon = state.loop.polygon {
                switch phase {
                case .began:
                    polygonStroke = []; polygonVertex = nil
                    guard let p else { return true }
                    polygonStroke = [p]
                    if polygon.closed {
                        let nearest = polygon.points.indices.min { simd_distance(p,polygon.points[$0]) < simd_distance(p,polygon.points[$1]) }
                        if let nearest, simd_distance(p,polygon.points[nearest]) <= 8 { polygonVertex = nearest }
                    }
                case .moved:
                    guard let p, let last = polygonStroke.last else { return true }
                    if polygon.closed {
                        if let polygonVertex { state.editPolygon(.drag(polygonVertex,p)) }
                        else { state.editPolygon(.move(p-last)) }
                        polygonStroke = [p]
                    } else if polygonStroke.count <= 512 && simd_distance(last,p) >= 0.25 {
                        polygonStroke.append(p)
                        if polygonStroke.count > 512 { polygonStroke = PolygonLoop.simplify(polygonStroke) }
                    }
                    redrawIfPaused()
                case .ended:
                    guard let first = polygonStroke.first else { return true }
                    if !polygon.closed { state.editPolygon(.stroke(polygonStroke)) }
                    else if let polygonVertex { state.editPolygon(.drag(polygonVertex,p ?? first)) }
                    polygonStroke = []; polygonVertex = nil
                    labToolChanged()
                }
                return true
            }
            let circle = state.loop.circle
            switch phase {
            case .began:
                guard let p else { loopDrag = nil; return true }
                let distance = simd_distance(p, circle.centre), band = max(3, 0.15 * circle.radius)
                if abs(distance - circle.radius) <= band { loopDrag = .resize }
                else if distance < circle.radius { loopDrag = .move(circle.centre - p) }
                else { loopDrag = .move(.zero); setLoopCircle(LoopCircle(centre: p, radius: circle.radius)) }
            case .moved:
                guard let p, let drag = loopDrag else { return true }
                switch drag {
                case let .move(offset): setLoopCircle(LoopCircle(centre: p + offset, radius: circle.radius))
                case .resize: setLoopCircle(LoopCircle(centre: circle.centre, radius: max(LoopCircle.minimumRadius, simd_distance(p, circle.centre))))
                }
            case .ended: loopDrag = nil
            }
            return true
        }
        if state.inputOwner == .seed, state.showsPaths {
            if phase != .ended, let p { placeSeed(p) }
            return true
        }
        if state.inputOwner == .gridCell, state.showsGrid {
            if phase == .began, let p, let nodes = labTools?.latestNodes,
               let cell = MaterialGridMath.cell(containing: p, nodes: nodes, geometry: geometry) { selectGridCell(cell) }
            return true
        }
        return false
    }

    /// Running: measure after the next accepted step. Paused: measure now, without consuming a
    /// step, contact or tracer history, and without needing a drawable.
    func requestLabSamples() {
        guard labToolsShown, !state.mode.is3D, !state.resetting, labTools != nil else { return }
        if state.shouldAdvance { labNeedsSample = true; return }
        guard simulation != nil else { return }
        let command = metal.newCommandBuffer()
        command.label = "Paused lab measurements"
        encodeLabMeasurements(command: command, statisticsEncoded: false)
        command.commit()
    }
    private func encodeLabMeasurements(command: MTLCommandBuffer, statisticsEncoded: Bool) {
        guard let tools = labTools, let simulation, labToolsShown else { labNeedsSample = false; return }
        labNeedsSample = false
        let step = state.stepCount, generation = state.lab.snapshotGeneration, geometry = simulation.geometry
        if state.showsGrid, let materialGrid = simulation.materialGrid {
            let id = LabSnapshotID(generation: generation, step: step, selection: state.shape.result.selection)
            let cell = state.shape.cell, layout = materialGrid.layout
            if labRequested[.grid] != id {
            let encoded = tools.grid.encode(command: command, write: { materialGrid.encodeCopy(command: command, to: $0, offset: $1) },
                decode: { bytes in
                    let nodes = bytes.values(MaterialNode.self, count: MaterialLattice.nodeCount)
                    return GridSnapshot(nodes: nodes, assessment: MaterialGridMath.assess(nodes: nodes, cell: cell, geometry: geometry, layout: layout))
                }, deliver: { [weak self] value in self?.receiveGrid(value, id: id) })
            if encoded { labRequested[.grid] = id } else { tools.retryPending = true }
            }
        }
        if state.showsPaths, let tracer = simulation.seedTracer {
            let id = LabSnapshotID(generation: generation, step: step, selection: state.paths.result.selection)
            let start = tools.trailStartStep, flowLines = tools.flowLines
            if labRequested[.paths] != id {
            if tracedCommand !== command {
                flowLines.encodeTrace(command: command, velocity: simulation.velocity.ping, seed: geometry.normalized(state.paths.seed))
            }
            let grid = geometry.sizeDouble
            let encoded = tools.paths.encode(command: command, write: { flowLines.encodeCopy(command: command, tracer: tracer, to: $0, offset: $1) },
                decode: { FlowLines.comparison(from: $0, grid: grid, trailStartStep: start) },
                deliver: { [weak self] value in self?.receivePath(value, id: id) })
            if encoded { labRequested[.paths] = id } else { tools.retryPending = true }
            }
        }
        if state.showsLoop, state.loopCircleValid, polygonStroke.isEmpty {
            if !statisticsEncoded { visualization.encodeStatistics(command: command, simulation: simulation) }
            let id = LabSnapshotID(generation: generation, step: step, selection: state.loop.result.selection)
            if labRequested[.loop] != id {
            let polygon = state.loop.polygon
            let loops = [state.loop.circle] + (polygon == nil && state.loopHasLesson && state.loop.preset() == .bothCores ? [LoopPreset.oneCore.circle] : [])
            let resolution = state.loop.resolution, circulation = tools.circulation, statistics = visualization.statistics
            let encoded = tools.loops.encode(command: command, write: {
                    if let polygon {
                        circulation.encodePolygon(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                                                  statistics: statistics, polygon: polygon, resolution: resolution, to: $0, offset: $1)
                        return
                    }
                    circulation.encode(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                                       statistics: statistics, loops: loops, resolution: resolution, to: $0, offset: $1)
                }, decode: {
                    if polygon != nil { return CirculationMeasurement.polygonReading($0, circle: loops[0], resolution: resolution) }
                    return CirculationMeasurement.readings(from: $0, loops: loops, resolution: resolution)
                },
                deliver: { [weak self] value in
                    self?.receiveLoop(value.map { CirculationResult(primary: $0[0], reference: $0.count > 1 ? $0[1] : nil) }, id: id)
                })
            if encoded { labRequested[.loop] = id } else { tools.retryPending = true }
            }
        }
    }
    private func publishLabResult(step: Int) {
        if !state.shouldAdvance { redrawIfPaused() }
        if !state.shouldAdvance || step % 6 == 0 { stateDidChange?() }
    }
    private func retryLabIfNeeded() {
        guard let tools = labTools, tools.retryPending else { return }
        tools.retryPending = false
        requestLabSamples()
    }
    func receiveGrid(_ value: GridSnapshot?, id: LabSnapshotID) {
        if let value, id.generation == state.lab.snapshotGeneration { labTools?.latestNodes = value.nodes }
        let assessment = value?.assessment
        if (value == nil || assessment != nil), state.acceptGrid(assessment, id: id) { publishLabResult(step: id.step) }
        retryLabIfNeeded()
    }
    func receivePath(_ value: PathComparison?, id: LabSnapshotID) {
        if state.acceptPath(value, id: id) { publishLabResult(step: id.step) }
        retryLabIfNeeded()
    }
    func receiveLoop(_ value: CirculationResult?, id: LabSnapshotID) {
        if state.acceptLoop(value, id: id) { publishLabResult(step: id.step) }
        retryLabIfNeeded()
    }
    /// `grid` draws the material grid; `above` draws the flow lines and loop that lie over it.
    private func drawLabLines(in lines: MTLRenderCommandEncoder, pointSize: SIMD2<Float>, grid: Bool = true, above: Bool = true) {
        guard let simulation, labToolsShown else { return }
        let geometry = simulation.geometry
        // Share tile storage across all line layers instead of loading and
        // storing the entire presentation target for each instrument.
        if grid, state.showsGrid, let materialGrid = simulation.materialGrid {
            materialGrid.draw(in: lines, pointSize: pointSize,
                                       selected: state.shape.cell, grid: geometry.size)
        }
        guard above else { return }
        if state.showsPaths, let tools = labTools, let tracer = simulation.seedTracer {
            tools.flowLines.draw(in: lines, pointSize: pointSize,
                                          tracer: tracer, streamline: state.paths.showsStreamline, trail: state.paths.showsTrail,
                                          streak: state.paths.showsStreak)
        }
        if state.showsLoop, let tools = labTools {
            if var polygon = state.loop.polygon {
                if !polygon.closed && !polygonStroke.isEmpty { polygon.edit(.stroke(polygonStroke), in: geometry) }
                tools.circulation.drawPolygon(polygon, in: lines,
                                             pointSize: pointSize, geometry: geometry)
                return
            }
            tools.circulation.drawCircle(in: lines, pointSize: pointSize,
                                          circle: state.loop.circle, geometry: geometry, handles: state.inputOwner == .loop)
        }
    }
    /// The shared seed, drawn with the probe's ring glyph.
    func seedGlyphs() -> [ProbeGlyph] {
        guard state.showsPaths, let simulation else { return [] }
        return [ProbeGlyph(centre: simulation.geometry.normalized(state.paths.seed), direction: SIMD2(1, 0), length: 0, radius: 8,
                           phase: 0, spin: 0, kind: 3, alpha: 1)]
    }

    // MARK: Fluid Lab probe

    /// Fixed extents for the displayField shader; zero keeps adaptive (Auto) scaling.
    var probeScaleLocks: SIMD2<Float> {
        SIMD2(state.lab.speedScale.lockedExtent ?? 0, state.lab.curlScale.lockedExtent ?? 0)
    }

    func setInspecting(_ value: Bool) {
        guard !state.mode.is3D else { return }
        if value, probeSampler == nil {
            probeSampler = allocationPolicy.allow(.probeSampler) ? try? ProbeSampler(metal: metal) : nil
            guard probeSampler != nil else { state.failTool(.probe, reason: Self.allocationFailure(.probe)); stateDidChange?(); return }
        }
        state.setInspecting(value)
        resetProbeTransientState()
        clearInput()
        redrawIfPaused()
        stateDidChange?()
    }
    /// Converts a y-down point in view points to a cell; letterbox regions are rejected.
    @discardableResult func selectProbe(atPointYDown point: CGPoint, in view: MTKView) -> Bool {
        guard state.probeOwnsInput, !state.mode.is3D, let grid = probeGrid else { return false }
        let viewport = viewport(in: view)
        guard let cell = LabProbeGeometry.cell(
            pointYDown: point, boundsSize: view.bounds.size, drawableSize: view.drawableSize,
            viewport: LabViewport(x: viewport.originX, y: viewport.originY, width: viewport.width, height: viewport.height),
            grid: grid) else { return false }
        return selectProbeCell(cell)
    }
    @discardableResult func selectProbeCell(_ cell: SIMD2<Int32>) -> Bool {
        guard let grid = probeGrid else { return false }
        let previous = state.lab.selectionGeneration
        guard state.selectProbeCell(cell, grid: grid) else { return false }
        probeSelectionChanged(previous)
        return true
    }
    @discardableResult func moveProbe(by delta: SIMD2<Int32>) -> Bool {
        guard let grid = probeGrid else { return false }
        let previous = state.lab.selectionGeneration
        guard state.moveProbe(by: delta, grid: grid) else { return false }
        probeSelectionChanged(previous)
        return true
    }
    @discardableResult func jumpProbe(to landmark: ProbeLandmark) -> Bool {
        let previous = state.lab.selectionGeneration
        guard state.jumpProbe(to: landmark) else { return false }
        probeSelectionChanged(previous)
        return true
    }
    func setProbeVortex(_ vortex: ProbeVortex) { state.setProbeVortex(vortex); stateDidChange?() }
    func pinProbe() {
        let wasAdvancing = state.shouldAdvance
        guard state.pinProbe() else { return }
        clearInput()
        updateScheduling()
        // A running probe may not have sampled the final step yet; sample the paused snapshot.
        if wasAdvancing || state.lab.pinRequested { requestProbeSample() }
        redrawIfPaused()
        stateDidChange?()
    }
    func setScaleLock(_ field: LabScaleField, locked: Bool) {
        state.setScaleLock(field, locked: locked); redrawIfPaused(); stateDidChange?()
    }
    func predictProbe(_ value: ProbePrediction) { state.predictProbe(value); stateDidChange?() }
    func advanceProbeStage() { state.advanceProbeStage(); stateDidChange?() }
    func setProbeCalculation(_ value: Bool) { state.setProbeCalculation(value); stateDidChange?() }
    func predictRotation(_ value: RotationPrediction) { state.predictRotation(value); stateDidChange?() }

    private func probeSelectionChanged(_ previousGeneration: UInt64) {
        if state.lab.selectionGeneration != previousGeneration {
            probeSpinPhase = 0; probePhaseStep = nil
            requestProbeSample()
            redrawIfPaused()
        }
        stateDidChange?()
    }
    private func resetProbeTransientState() {
        operatorTrace = nil
        probeNeedsSample = false
        probeSpinPhase = 0; probePhaseStep = nil
        probeSampler?.clearPendingRequest()
    }
    /// Running: sample after the next accepted step. Paused: sample now without consuming a step,
    /// contact or tracer history, and without needing a drawable.
    func requestProbeSample() {
        guard state.lab.isInspecting, state.lab.selection != nil, !state.mode.is3D, !state.resetting else { return }
        if state.shouldAdvance { probeNeedsSample = true; return }
        guard let simulation, probeSampler != nil else { return }
        let command = metal.newCommandBuffer()
        command.label = "Paused probe sample"
        visualization.encodeStatistics(command: command, simulation: simulation)
        encodeProbeSample(command: command, statisticsEncoded: true)
        command.commit()
    }
    private func encodeProbeSample(command: MTLCommandBuffer, statisticsEncoded: Bool) {
        guard state.lab.isInspecting, let cell = state.lab.selection, let sampler = probeSampler,
              let simulation, let grid = probeGrid else { return }
        if !statisticsEncoded { visualization.encodeStatistics(command: command, simulation: simulation) }
        probeNeedsSample = false
        let request = ProbeRequest(id: state.lab.snapshotID(step: state.stepCount), cell: cell, grid: grid)
        sampler.encode(request, command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                       pressure: simulation.pressure.ping,
                       stages: operatorTrace?.result(for: request),
                       statistics: visualization.statistics) { [weak self] outcome in
            self?.receiveProbe(outcome)
        }
    }
    /// Publishes on the main actor after GPU success; obsolete generations and older steps are rejected.
    func receiveProbe(_ outcome: ProbeOutcome) {
        if state.acceptProbe(outcome) {
            if case let .reading(reading, _) = outcome {
                if let previous = probePhaseStep, reading.id.step > previous, !reduceMotion, let spin = reading.spin {
                    probeSpinPhase = (probeSpinPhase + spin * Float(reading.id.step - previous))
                        .truncatingRemainder(dividingBy: 2 * .pi)
                }
                probePhaseStep = reading.id.step
            }
            if !state.shouldAdvance { redrawIfPaused() }
            // Running readouts refresh at the step counter's 10 Hz cadence; paused, pinned and
            // failed results publish immediately.
            if !state.shouldAdvance || outcome.id.step % 6 == 0 || state.lab.pinRequested || state.lab.unavailable {
                stateDidChange?()
            }
        }
        // Only the newest retained request matters; re-sample the live state.
        if probeSampler?.takePendingRequest() != nil { requestProbeSample() }
    }

    /// Overlay glyphs at fixed cell locations: B's wheel and arrow, then pinned A.
    func probeGlyphs() -> [ProbeGlyph] {
        let lab = state.lab
        guard lab.isInspecting, !state.mode.is3D, let grid = probeGrid else { return [] }
        let speedExtent = lab.speedScale.lockedExtent ?? lab.statistics?.speedMaximum ?? 1
        func glyphs(for reading: ProbeReading?, cell: SIMD2<Int32>, pinned: Bool) -> [ProbeGlyph] {
            let centre = LabProbeGeometry.normalizedCentre(of: cell, grid: grid)
            guard let reading, reading.cell == cell else {
                return [ProbeGlyph(centre: centre, direction: SIMD2(1, 0), length: 0, radius: 14, phase: 0, spin: 0,
                                   kind: 3, alpha: 0.9)]
            }
            var result: [ProbeGlyph] = []
            let speed = reading.speed
            if speed > 1e-6, speedExtent > 0 {
                // Screen y is down; the mathematical v component points up.
                let direction = SIMD2<Float>(reading.velocity.x, -reading.velocity.y) / speed
                let length = 16 + 40 * min(1, speed / speedExtent)
                result.append(ProbeGlyph(centre: centre, direction: direction, length: length, radius: 0, phase: 0,
                                         spin: 0, kind: 1, alpha: pinned ? 0.7 : 1))
            }
            let animated = !pinned && !reduceMotion && state.shouldAdvance
            result.append(ProbeGlyph(centre: centre, direction: SIMD2(1, 0), length: 0, radius: 14,
                                     phase: animated ? probeSpinPhase : 0, spin: reading.spin ?? 0,
                                     kind: reading.curl == nil ? 3 : (pinned ? 2 : 0), alpha: pinned ? 0.85 : 1))
            return result
        }
        var result: [ProbeGlyph] = []
        if let pinned = lab.pinned { result += glyphs(for: pinned, cell: pinned.cell, pinned: true) }
        if let selection = lab.selection { result += glyphs(for: lab.current, cell: selection, pinned: false) }
        return result
    }

    func draw(in view: MTKView) {
        if drawingPresentationOnly {
            draw(in: view, presentationOnly: true)
            return
        }
        // The live display loop may skip a tick while the GPU is busy. Explicit
        // draws and queued single steps continue to submit each accepted step.
        let interactive3D = state.mode.is3D && view.delegate === self && !drawingQueuedStep
        draw(in: view, presentationOnly: interactive3D && !state.shouldAdvance, interactive3D: interactive3D)
    }

    func drawPresentationOnly(in view: MTKView) {
        draw(in: view, presentationOnly: true)
    }

    private func draw(in view: MTKView, presentationOnly: Bool, interactive3D: Bool = false) {
        guard !state.inactive, !state.resetting,
              state.mode.is3D
                ? simulation3D != nil && visualization3D != nil && tracers3D != nil
                : simulation != nil else { return }
        if state.prescribed.shows {
            drawPrescribed(in:view,presentationOnly:presentationOnly); return
        }
        if state.showsPhysical {
            drawPhysical(in: view)
            return
        }
        // A skipped display tick consumes neither input nor a solver step.
        if !presentationOnly && !state.playbackTick() { return }
        if interactive3D {
            let limit = presentationOnly ? 1 : Self.maximumRunning3DFramesInFlight
            guard interactive3DFramesInFlight < limit else {
                if presentationOnly { inspectionRedrawPending = true }
                return
            }
            guard semaphore.wait(timeout: .now()) == .success else {
                if presentationOnly { inspectionRedrawPending = true }
                return
            }
        } else {
            semaphore.wait()
        }
        let drawable: CAMetalDrawable?
        if presentationOnly {
            guard let currentDrawable = view.currentDrawable else {
                semaphore.signal()
                return
            }
            drawable = currentDrawable
        } else {
            drawable = nil
        }
        let command = metal.newCommandBuffer()
        if interactive3D {
            interactive3DFramesInFlight += 1
            command.addCompletedHandler { [weak self] _ in
                RunLoop.main.perform(inModes: [.common]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.interactive3DFramesInFlight = max(0, self.interactive3DFramesInFlight - 1)
                        self.scheduleInspectionRedraw()
                    }
                }
            }
        }
        let step = state.stepCount
        var threeDStatus: PressureProjection3D.StatusSlot?
        if presentationOnly {
            // Presentation-only frames deliberately preserve pending work and
            // do not advance simulation or tracer state.
        } else if state.mode.is3D {
            let eligible = state.shouldAdvance || (state.canStep && state.pendingSteps > 0)
            if eligible {
                do {
                    guard let simulation3D else {
                        throw RendererModeFailure(stage: "3D advance", reason: "active 3D simulation is unavailable")
                    }
                    guard let tracers3D else {
                        throw RendererModeFailure(stage: "3D tracer advance", reason: "active 3D tracers are unavailable")
                    }
                    let status = try simulation3D.encodeStep(command: command)
                    threeDStatus = status
                    try threeDFactory.encodeTracerAdvance(
                        tracers3D,
                        simulation3D,
                        command,
                        status
                    )
                } catch {
                    registerCommandCompletion(command, threeDStatus: threeDStatus, generation: sessionGeneration)
                    command.commit()
                    failActiveThreeDSession(error)
                    return
                }
                guard state.consumeStep() else {
                    registerCommandCompletion(command, threeDStatus: threeDStatus, generation: sessionGeneration)
                    command.commit()
                    failActiveThreeDSession(RendererModeFailure(
                        stage: "3D advance",
                        reason: "simulation state rejected a step after its GPU commands were encoded"
                    ))
                    return
                }
                encoded3DStepCount += 1
            } else {
                clearInput()
            }
        } else if state.consumeStep() {
            var contacts = touchContacts + pendingTapContacts; pendingTapContacts.removeAll()
            if let mouse = mouseInput.contactForFrame() {
                contacts.append(mouse); unconsumedClick = nil
            }
            let capturing = state.beginProjectionCapture(fromStep: step)
            var local: OperatorTrace?
            if state.measuresOperators, let cell = state.lab.selection {
                prepareOperatorTrace()
                local = operatorTrace
                local?.begin(id: state.lab.snapshotID(step: state.stepCount), cell: cell)
            } else { operatorTrace = nil }
            let batch = BrushBatch(step: step, contacts: contacts, radius: touchRadius)
            simulation.encodeStep(command: command, tuning: state.tuning, contacts: batch.contacts, radius: batch.radius,
                                  mode: state.mode, adjustment: state.adjustment, step: batch.step,
                                  pressurePasses: comparison?.setup.pressurePassesA ?? FluidSimulation.pressurePasses,
                                  trace: capturing ? projectionTrace : nil, local: local, inks: inkPair, channel:state.inks.channel)
            swirlPair?.advance(batch, command: command, tuning: state.tuning)
            if let inkPair { measureInks(command,pair:inkPair) }
            if state.style == .engraved || movingLIC != nil { advanceLIC(command,in:view) }
            if historySampler != nil {
                encodeHistory(command, injected: state.mode == .freePlay && state.tuning.dye > 0 && contacts.contains { $0.position != .zero })
            }
            if capturing { encodeProjectionDiagnostics(command: command, fromStep: step) }
            if let comparison {
                // One logical acceptance advances both runs in the same command buffer.
                comparison.encodeStep(command: command, step: step, tuning: state.tuning)
                encodeComparisonSample(command: command, session: comparison, step: state.stepCount)
            }
        } else {
            clearInput()
        }
        let advanced = !presentationOnly && state.stepCount != step
        let currentDrawable = drawable ?? view.currentDrawable
        if let currentDrawable {
            do {
                try render(command: command, drawable: currentDrawable, view: view)
                if !state.mode.is3D, advanced || probeNeedsSample {
                    encodeProbeSample(command: command, statisticsEncoded: true)
                }
                if !state.mode.is3D, advanced || labNeedsSample {
                    encodeLabMeasurements(command: command, statisticsEncoded: true)
                }
                command.present(currentDrawable)
            } catch {
                registerCommandCompletion(command, threeDStatus: threeDStatus, generation: sessionGeneration)
                command.commit()
                failActiveThreeDSession(error)
                return
            }
        } else if !state.mode.is3D, advanced || probeNeedsSample {
            // Step-driven measurements do not need a drawable.
            encodeProbeSample(command: command, statisticsEncoded: false)
        }
        if currentDrawable == nil, !state.mode.is3D, advanced || labNeedsSample {
            encodeLabMeasurements(command: command, statisticsEncoded: false)
        }
        registerCommandCompletion(command, threeDStatus: threeDStatus, generation: sessionGeneration)
        command.commit()
        if !presentationOnly { updateScheduling() }
        // Live counters refresh at 10 Hz; paused steps/completion notify immediately.
        if !presentationOnly, state.stepCount != step,
           (!state.shouldAdvance || state.stepCount % 6 == 0) { stateDidChange?() }
    }

    private func registerCommandCompletion(
        _ command: MTLCommandBuffer,
        threeDStatus: PressureProjection3D.StatusSlot?,
        generation: Int
    ) {
        guard let threeDStatus else {
            command.addCompletedHandler { [semaphore] _ in semaphore.signal() }
            return
        }
        let mailbox = completionMailbox
        submitted3DStatuses.append((encoded3DStepCount, threeDStatus))
        command.addCompletedHandler { [weak self, semaphore] completedCommand in
            let failureMessage = Self.stepCompletionFailure(command: completedCommand, status: threeDStatus)
            mailbox.enqueue(Renderer3DStepCompletion(
                generation: generation,
                failureMessage: failureMessage,
                status: threeDStatus
            ))
            semaphore.signal()
            DispatchQueue.main.async { [weak self] in self?.processCompleted3DSteps() }
        }
    }

    nonisolated private static func stepCompletionFailure(
        command: MTLCommandBuffer,
        status: PressureProjection3D.StatusSlot
    ) -> String? {
        guard command.status == .completed else {
            return "3D step command failed: \(command.error.map(String.init(describing:)) ?? "command did not complete")"
        }
        let diagnostics = status.diagnostics()
        guard diagnostics.failure == .none, diagnostics.converged, !diagnostics.capHit,
              diagnostics.trueResidualDTInf.isFinite, diagnostics.trueResidualDTInf <= 1e-5,
              diagnostics.projectedDivergenceDTInf.isFinite, diagnostics.projectedDivergenceDTInf <= 1e-5,
              diagnostics.identityDTError.isFinite, diagnostics.identityDTError <= 2e-5,
              diagnostics.maximumWallNormalValue == 0 else {
            return "3D step projection failed: \(diagnostics.failure); converged=\(diagnostics.converged), "
                + "capHit=\(diagnostics.capHit), residual=\(diagnostics.trueResidualDTInf), "
                + "divergence=\(diagnostics.projectedDivergenceDTInf), identity=\(diagnostics.identityDTError), "
                + "wall=\(diagnostics.maximumWallNormalValue)"
        }
        return nil
    }

    private func processCompleted3DSteps() {
        for completion in completionMailbox.takeAll() where completion.generation == sessionGeneration {
            submitted3DStatuses.removeAll { $0.1 === completion.status }
            if let failureMessage = completion.failureMessage {
                failActiveThreeDSession(message: failureMessage)
                return
            }
            latestCompleted3DStatus = completion.status
            completed3DStepCount += 1
        }
        scheduleInspectionRedraw()
    }

    private func failActiveThreeDSession(_ error: Error) {
        failActiveThreeDSession(message: Self.message(for: error))
    }

    private func failActiveThreeDSession(message: String) {
        let requested = state.mode
        cancelStepDrain()
        clearInput()
        state.cancelPendingSteps()
        withAllBuffersDrained {
            restoreUsableTwoDState()
        }
        publishModeOutcome(
            requested: requested,
            error: message,
            failureContext: .activeSession
        )
        updateScheduling()
        redrawIfPaused()
        stateDidChange?()
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if state.prescribed.shows { redrawIfPaused(); return }
        defer { updateComparisonLayout() }
        guard view.bounds.width.isFinite, view.bounds.height.isFinite, view.bounds.width > 0, view.bounds.height > 0 else { return }
        if state.mode == .freePlay { replaceSimulation(reset: false) }
        if state.mode.is3D, let visualization3D,
           let drawableSize = Self.drawablePixelSize(size) {
            do {
                try visualization3D.prepareInspection(width: drawableSize.width, height: drawableSize.height)
            } catch {
                failActiveThreeDSession(RendererModeFailure(
                    stage: "3D presentation depth",
                    reason: Self.message(for: error)
                ))
                return
            }
        }
        redrawIfPaused()
    }
    private static func drawablePixelSize(_ size: CGSize) -> (width: Int, height: Int)? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width < CGFloat(Int.max), size.height < CGFloat(Int.max) else { return nil }
        let width = Int(size.width.rounded(.down))
        let height = Int(size.height.rounded(.down))
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
    private static func drawablePixelSize(for view: MTKView) -> (width: Int, height: Int)? {
        if let drawable = view.currentDrawable,
           drawable.texture.width > 0, drawable.texture.height > 0 {
            return (drawable.texture.width, drawable.texture.height)
        }
        return drawablePixelSize(view.drawableSize)
    }
    nonisolated static func contactBatches(_ contacts: [FluidContact]) -> [[FluidContact]] {
        return stride(from: 0, to: contacts.count, by: ContactCapacity).map {
            Array(contacts[$0..<min($0 + ContactCapacity, contacts.count)])
        }
    }

    nonisolated static func writeContacts(_ contacts: [FluidContact], tuning: SimulationTuning, radius: Float, to data: inout StaticData) {
        data.positions = (SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>())
        data.impulses = (SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>(), SIMD2<Float>())
        data.impulseScalar = contacts.isEmpty ? SIMD2<Float>() : SIMD2<Float>(tuning.dye, 0.0)
        withUnsafeMutableBytes(of: &data.positions) { bytes in
            let slots = bytes.bindMemory(to: SIMD2<Float>.self)
            for (index, contact) in contacts.prefix(Renderer.ContactCapacity).enumerated() {
                // Zero is the shader's unused-slot sentinel; preserve a contact at the origin.
                let position = contact.position.x == 0 && contact.position.y == 0 ? SIMD2<Float>(0.01, 0.01) : contact.position
                slots[index] = position / Renderer.ScreenScaleAdjustment
            }
        }
        withUnsafeMutableBytes(of: &data.impulses) { bytes in
            let slots = bytes.bindMemory(to: SIMD2<Float>.self)
            for (index, contact) in contacts.prefix(Renderer.ContactCapacity).enumerated() {
                slots[index] = contact.impulse * tuning.force / Renderer.ScreenScaleAdjustment
            }
        }
        data.inkRadius = radius
    }


}
