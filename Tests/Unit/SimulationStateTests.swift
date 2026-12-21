import XCTest
import simd

final class SimulationStateTests: XCTestCase {
    func testOperatorChoicesPreserveStepAndRejectInvalidIndices() {
        var state = SimulationState()
        state.setWorkspaceView(.investigate)
        state.setInspecting(true)
        state.setMagnifying(true)
        XCTAssertTrue(state.measuresOperators)
        state.selectOperatorTerm(4)
        state.selectGlyph(2)
        state.selectGlyph(-1)
        state.selectOperatorTerm(99)
        XCTAssertEqual(state.operatorTerm, .correction)
        XCTAssertEqual(state.operatorGlyph, 2)
        XCTAssertNotNil(LabPanelModel.wideEquation(state, width: 1024))
        XCTAssertNil(LabPanelModel.wideEquation(state, width: 420))
        state.setWorkspaceView(.explore)
        XCTAssertFalse(state.measuresOperators)
        XCTAssertEqual(state.stepCount, 0)
    }
    func testSliderPositionsPreserveOriginalDefaultsAndBounds() {
        let tuning = SimulationTuning()
        XCTAssertEqual(tuning.position(for: .force), 0.5, accuracy: 0.00001)
        XCTAssertEqual(tuning.position(for: .dye), 0.4, accuracy: 0.00001)
        XCTAssertEqual(tuning.position(for: .swirl), 0.2, accuracy: 0.00001)
        XCTAssertEqual(tuning.position(for: .fade), 0.17, accuracy: 0.00001)
        var changed = tuning
        for control in TuningControl.allCases {
            changed.setPosition(-1, for: control)
            XCTAssertEqual(changed.position(for: control), 0, accuracy: 0.00001)
            changed.setPosition(2, for: control)
            XCTAssertEqual(changed.position(for: control), 1, accuracy: 0.00001)
            changed.setPosition(0.63, for: control)
            XCTAssertEqual(changed.position(for: control), 0.63, accuracy: 0.0001)
        }
        XCTAssertEqual(changed.force, 1.26, accuracy: 0.0001)
        XCTAssertEqual(changed.dye, 1.26, accuracy: 0.0001)
        XCTAssertEqual(changed.swirl, 1.26, accuracy: 0.0001)
        changed.setPosition(.nan, for: .force)
        XCTAssertEqual(changed.force, 1)
    }

    func testFadeMapsContinuousPositionsAcrossOriginalDetent() {
        var tuning = SimulationTuning()
        for (position, retention) in [(Float(0), Float(1)), (0.17, 0.998), (1, 0.9905), (0.085, 0.999), (0.585, 0.99425)] {
            tuning.setPosition(position, for: .fade)
            XCTAssertEqual(tuning.retention, retention, accuracy: 0.00001)
            XCTAssertEqual(tuning.position(for: .fade), position, accuracy: 0.0001)
        }
        tuning.setPosition(.infinity, for: .fade)
        XCTAssertEqual(tuning.retention, 0.998)
    }

    func testFieldCycleAndPause() {
        var state = SimulationState()
        XCTAssertEqual(state.field, .density)
        XCTAssertTrue(state.shouldAdvance)
        state.togglePause()
        XCTAssertFalse(state.shouldAdvance)
        for field in [DisplayField.pressure, .velocity, .vorticity, .density] {
            state.nextField()
            XCTAssertEqual(state.field, field)
            XCTAssertFalse(state.shouldAdvance)
        }
        state.nextField()
        state.togglePause()
        XCTAssertTrue(state.shouldAdvance)
        XCTAssertEqual(state.field, .pressure)
    }

    func testDirectFieldSelectionPreservesPauseAndInactivity() {
        var state = SimulationState()
        state.selectField(.vorticity)
        XCTAssertEqual(state.field, .vorticity)
        XCTAssertTrue(state.shouldAdvance)

        state.togglePause()
        state.selectField(.pressure)
        state.selectField(.pressure)
        XCTAssertEqual(state.field, .pressure)
        XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.shouldAdvance)

        state.resignActive()
        state.selectField(.velocity)
        XCTAssertEqual(state.field, .velocity)
        XCTAssertTrue(state.inactive)
        state.becomeActive()
        XCTAssertEqual(state.field, .velocity)
        XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.shouldAdvance)
        state.nextField()
        XCTAssertEqual(state.field, .vorticity)
    }

    func testInactivePreservesUserChoiceAndField() {
        var running = SimulationState()
        running.nextField()
        running.resignActive()
        XCTAssertFalse(running.shouldAdvance)
        running.becomeActive()
        XCTAssertTrue(running.shouldAdvance)
        XCTAssertEqual(running.field, .pressure)

        running.togglePause()
        running.resignActive()
        running.becomeActive()
        XCTAssertTrue(running.userPaused)
        XCTAssertFalse(running.shouldAdvance)
        XCTAssertEqual(running.field, .pressure)
    }

    func testPauseChangedDuringInactivityIsStillTheUserChoiceOnReturn() {
        var state = SimulationState()
        state.resignActive()
        state.nextField()
        state.togglePause()
        XCTAssertFalse(state.shouldAdvance)
        state.becomeActive()
        XCTAssertEqual(state.field, .pressure)
        XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.shouldAdvance)
        state.togglePause()
        XCTAssertTrue(state.shouldAdvance)
    }

    func testTuningDefaultsBoundsAndNonFinite() {
        var tuning = SimulationTuning()
        XCTAssertEqual(tuning.force, 1)
        XCTAssertEqual(tuning.dye, 0.8)
        XCTAssertEqual(tuning.radius, 150)
        XCTAssertEqual(tuning.swirl, 0.4)
        XCTAssertEqual(tuning.retention, 0.998)
        XCTAssertEqual(tuning.pressureIterations, 40)
        tuning.force = -1; XCTAssertEqual(tuning.force, 0)
        tuning.force = 3; XCTAssertEqual(tuning.force, 2)
        tuning.dye = -1; XCTAssertEqual(tuning.dye, 0)
        tuning.dye = 3; XCTAssertEqual(tuning.dye, 2)
        tuning.radius = 0; XCTAssertEqual(tuning.radius, 1)
        tuning.radius = 500; XCTAssertEqual(tuning.radius, 400)
        tuning.swirl = -1; XCTAssertEqual(tuning.swirl, 0)
        tuning.swirl = 3; XCTAssertEqual(tuning.swirl, 2)
        tuning.retention = -1; XCTAssertEqual(tuning.retention, 0)
        tuning.retention = 3; XCTAssertEqual(tuning.retention, 1)
        tuning.pressureIterations = 0; XCTAssertEqual(tuning.pressureIterations, 1)
        tuning.pressureIterations = 100; XCTAssertEqual(tuning.pressureIterations, 80)
        tuning.force = .nan; XCTAssertEqual(tuning.force, 1)
        tuning.dye = .infinity; XCTAssertEqual(tuning.dye, 0.8)
        tuning.radius = -.infinity; XCTAssertEqual(tuning.radius, 150)
        tuning.swirl = .nan; XCTAssertEqual(tuning.swirl, 0.4)
        tuning.retention = .infinity; XCTAssertEqual(tuning.retention, 0.998)
    }

    func testResetOnlyChangesTuning() {
        var state = SimulationState()
        state.nextField()
        state.togglePause()
        state.tuning.force = 2
        state.tuning.dye = 0
        state.tuning.radius = 400
        state.tuning.swirl = 2
        state.tuning.retention = 0
        state.tuning.pressureIterations = 80
        state.resetTuning()
        XCTAssertEqual(state.tuning.force, 1)
        XCTAssertEqual(state.tuning.dye, 0.8)
        XCTAssertEqual(state.tuning.radius, 150)
        XCTAssertEqual(state.tuning.swirl, 0.4)
        XCTAssertEqual(state.tuning.retention, 0.998)
        XCTAssertEqual(state.tuning.pressureIterations, 40)
        XCTAssertEqual(state.field, .pressure)
        XCTAssertTrue(state.userPaused)
    }

    func testQueuedStepsAndInactivity() {
        var state = SimulationState()
        XCTAssertFalse(state.requestSingleStep())
        state.togglePause()
        for _ in 0..<31 { XCTAssertTrue(state.requestSingleStep()) }
        for expected in 1...31 { XCTAssertTrue(state.consumeStep()); XCTAssertEqual(state.stepCount, expected); XCTAssertTrue(state.userPaused) }
        XCTAssertFalse(state.consumeStep())
        state.requestSingleStep(); state.resignActive()
        XCTAssertEqual(state.pendingSteps, 0); XCTAssertFalse(state.consumeStep())
        state.becomeActive(); XCTAssertTrue(state.userPaused)
        state.requestSingleStep(); state.togglePause()
        XCTAssertEqual(state.pendingSteps, 0)
    }
    func testLessonTransitionsAndPreferences() {
        var state = SimulationState()
        state.tuning.force = 1.7; state.selectField(.pressure)
        state.setDisplayOptions(DisplayOptions(arrows: true, particles: false, trails: true))
        let saved = state.tuning
        state.selectMode(.experiment(.advection))
        XCTAssertTrue(state.resetting); XCTAssertFalse(state.requestSingleStep())
        state.finishReset()
        XCTAssertTrue(state.userPaused); XCTAssertEqual(state.stepCount, 0)
        XCTAssertEqual(state.adjustment, .speed(.normal)); XCTAssertEqual(state.field, .density)
        XCTAssertEqual(state.tuning, .lesson)
        state.selectField(.velocity); state.setDisplayOptions(DisplayOptions())
        XCTAssertTrue(state.setExperimentAdjustment(.speed(.fast))); state.finishReset()
        state.requestSingleStep(); state.consumeStep(); state.beginReset(); state.finishReset()
        XCTAssertEqual(state.stepCount, 0); XCTAssertEqual(state.pendingSteps, 0)
        XCTAssertEqual(state.adjustment, .speed(.fast)); XCTAssertEqual(state.field, .velocity)
        XCTAssertEqual(state.displayOptions, DisplayOptions())
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        XCTAssertEqual(state.adjustment, .rotation(.same)); XCTAssertEqual(state.field, .vorticity)
        XCTAssertFalse(state.setExperimentAdjustment(.speed(.fast)))
        state.selectMode(.freePlay); state.finishReset()
        XCTAssertTrue(state.shouldAdvance); XCTAssertEqual(state.tuning, saved)
        XCTAssertEqual(state.field, .pressure); XCTAssertTrue(state.displayOptions.arrows)
        state.togglePause(); state.requestSingleStep(); state.beginReset(); state.finishReset()
        XCTAssertTrue(state.userPaused); XCTAssertEqual(state.pendingSteps, 0); XCTAssertEqual(state.tuning, saved)
    }
    func testRingInspectionAndCompletion() {
        XCTAssertFalse(SimulationMode.twoDimensionalModes.contains(.vortexRing3D))
        XCTAssertTrue(SimulationMode.macModes.contains(.vortexRing3D))
        var state = SimulationState()
        state.selectMode(.vortexRing3D)
        state.finishReset()
        XCTAssertEqual(state.inspection3D.plane, .xz)
        XCTAssertEqual(state.inspection3D.display, .slice)
        XCTAssertFalse(state.inspection3D.lightDye || state.inspection3D.showCurlSurface)
        var inspection = state.inspection3D
        inspection.display = .combined
        inspection.showCurlSurface = true
        inspection.curlThreshold = 2
        state.setInspection3D(inspection)
        state.togglePause()
        for _ in 0..<120 { XCTAssertTrue(state.consumeStep()) }
        XCTAssertTrue(state.complete)
        XCTAssertFalse(state.consumeStep())
        state.beginReset()
        state.finishReset()
        XCTAssertEqual(state.inspection3D, inspection)
        state.selectMode(.dyeAdvection3D)
        XCTAssertEqual(state.inspection3D, InspectionState3D())
        XCTAssertEqual(state.mode.lessonStepLimit, 1200)
    }

    func testThreeDEntryAndExactQueuedSteps() {
        var state = SimulationState()
        state.selectMode(.experiment(.advection)); state.finishReset()
        XCTAssertTrue(state.requestSingleStep())

        state.selectMode(.dyeAdvection3D)
        XCTAssertTrue(state.mode.is3D)
        XCTAssertTrue(state.mode.isLesson)
        XCTAssertNil(state.mode.experiment)
        XCTAssertTrue(state.resetting)
        XCTAssertTrue(state.userPaused)
        XCTAssertEqual(state.stepCount, 0)
        XCTAssertEqual(state.pendingSteps, 0)
        XCTAssertFalse(state.acceptsInput)
        state.finishReset()
        XCTAssertTrue(state.canStep)

        for _ in 0..<31 { XCTAssertTrue(state.requestSingleStep()) }
        XCTAssertEqual(state.pendingSteps, 31)
        for expected in 1...31 {
            XCTAssertTrue(state.consumeStep())
            XCTAssertEqual(state.stepCount, expected)
            XCTAssertTrue(state.userPaused)
        }
        XCTAssertEqual(state.pendingSteps, 0)
        XCTAssertFalse(state.consumeStep())
        XCTAssertEqual(state.stepCount, 31)
    }

    func testThreeDReselectAndRestartResetPausedTransport() {
        var state = SimulationState()
        state.selectMode(.dyeAdvection3D); state.finishReset()
        XCTAssertTrue(state.requestSingleStep())
        XCTAssertTrue(state.consumeStep())
        XCTAssertEqual(state.stepCount, 1)
        XCTAssertTrue(state.requestSingleStep())
        XCTAssertEqual(state.pendingSteps, 1)

        state.selectMode(.dyeAdvection3D)
        XCTAssertTrue(state.resetting)
        XCTAssertTrue(state.userPaused)
        XCTAssertEqual(state.stepCount, 0)
        XCTAssertEqual(state.pendingSteps, 0)
        state.finishReset()
        XCTAssertTrue(state.canStep)

        XCTAssertTrue(state.requestSingleStep())
        XCTAssertTrue(state.consumeStep())
        state.requestSingleStep()
        state.beginReset()
        XCTAssertTrue(state.resetting)
        XCTAssertTrue(state.userPaused)
        XCTAssertEqual(state.stepCount, 0)
        XCTAssertEqual(state.pendingSteps, 0)
        state.finishReset()
        XCTAssertTrue(state.canStep)
    }

    func testThreeDInactivityPreservesManualIntent() {
        var state = SimulationState()
        state.selectMode(.dyeAdvection3D); state.finishReset()
        XCTAssertTrue(state.requestSingleStep())
        state.resignActive()
        XCTAssertEqual(state.pendingSteps, 0)
        XCTAssertFalse(state.consumeStep())
        state.becomeActive()
        XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.shouldAdvance)
        XCTAssertEqual(state.stepCount, 0)

        state.togglePause()
        XCTAssertTrue(state.shouldAdvance)
        XCTAssertFalse(state.userPaused)
        state.resignActive()
        XCTAssertFalse(state.shouldAdvance)
        state.becomeActive()
        XCTAssertTrue(state.shouldAdvance)
        XCTAssertFalse(state.userPaused)
        XCTAssertEqual(state.stepCount, 0)

        state.togglePause()
        state.resignActive()
        state.becomeActive()
        XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.shouldAdvance)
    }

    func testThreeDFieldActionsAreNoOps() {
        var state = SimulationState()
        state.selectField(.pressure)
        let options = DisplayOptions(arrows: true, particles: false, trails: true)
        state.setDisplayOptions(options)
        state.selectMode(.dyeAdvection3D); state.finishReset()
        let field = state.field

        state.nextField()
        state.selectField(.velocity)
        state.setDisplayOptions(DisplayOptions())

        XCTAssertEqual(state.field, field)
        XCTAssertEqual(state.displayOptions, options)
        XCTAssertNil(state.adjustment)
        XCTAssertFalse(state.setExperimentAdjustment(.speed(.fast)))
        XCTAssertNil(state.adjustment)
    }

    func testThreeDReturnPreservesTwoDPreferences() {
        var state = SimulationState()
        state.tuning.force = 1.7
        state.selectField(.pressure)
        let options = DisplayOptions(arrows: true, particles: false, trails: true)
        state.setDisplayOptions(options)
        let tuning = state.tuning

        state.selectMode(.dyeAdvection3D); state.finishReset()
        state.selectMode(.freePlay); state.finishReset()
        XCTAssertTrue(state.shouldAdvance)
        XCTAssertEqual(state.tuning, tuning)
        XCTAssertEqual(state.field, .pressure)
        XCTAssertEqual(state.displayOptions, options)

        state.selectMode(.dyeAdvection3D); state.finishReset()
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        XCTAssertTrue(state.userPaused)
        XCTAssertEqual(state.field, .vorticity)
        XCTAssertEqual(state.adjustment, .rotation(.same))
        XCTAssertEqual(state.tuning, .lesson)
        XCTAssertEqual(state.displayOptions, DisplayOptions(arrows: true))
        XCTAssertFalse(state.acceptsInput)
    }

    func testLessonOverlayDefaultsAndOverrides() {
        let presets: [(ExperimentID, DisplayOptions)] = [
            (.advection, DisplayOptions(particles: true, trails: true)),
            (.interactingVortices, DisplayOptions(arrows: true)),
            (.dyeStretching, DisplayOptions())
        ]
        var state = SimulationState()
        let override = DisplayOptions(arrows: true, particles: true, trails: true)
        for (lesson, expected) in presets {
            state.selectMode(.experiment(lesson))
            state.finishReset()
            XCTAssertEqual(state.displayOptions, expected)
            state.selectField(.pressure)
            state.setDisplayOptions(override)
            state.beginReset()
            state.finishReset()
            XCTAssertEqual(state.displayOptions, override)
            XCTAssertEqual(state.field, .pressure)
            XCTAssertTrue(state.setExperimentAdjustment(lesson.choices[0]))
            state.finishReset()
            XCTAssertEqual(state.displayOptions, override)
            XCTAssertEqual(state.field, .pressure)
        }
    }

    func testStartingOutlineGeometry() {
        let advection = ExperimentRecipes.startingOutline(.advection)
        let radius = ExperimentRecipes.advectionDyeSigma * sqrt(2 * log(Float(2)))
        XCTAssertFalse(advection.isEmpty)
        for segment in advection {
            XCTAssertEqual(simd_distance(segment.start, ExperimentRecipes.advectionDye), radius, accuracy: 0.00015)
        }

        let stretching = ExperimentRecipes.startingOutline(.dyeStretching)
        let stroke = stretching.map(\.start)
        let size = ExperimentRecipes.gridSize
        let seed = ExperimentRecipes.seed(.dyeStretching, adjustment: .strength(.normal)).dye
        func halfMaximumBounds(_ samples: [Float]) -> ClosedRange<Float> {
            let first = samples.firstIndex { $0 >= 0.5 }!
            let last = samples.lastIndex { $0 >= 0.5 }!
            func crossing(after index: Int) -> Float {
                let fraction = (0.5 - samples[index]) / (samples[index + 1] - samples[index])
                return (Float(index) + 0.5 + fraction) / Float(size)
            }
            return crossing(after: first - 1)...crossing(after: last)
        }
        let horizontal = halfMaximumBounds((0..<size).map { seed[size * (size / 2) + $0].x })
        let vertical = halfMaximumBounds((0..<size).map { seed[size * $0 + size / 2].x })
        XCTAssertEqual(stroke.map(\.x).min() ?? 0, horizontal.lowerBound, accuracy: 0.000001)
        XCTAssertEqual(stroke.map(\.x).max() ?? 0, horizontal.upperBound, accuracy: 0.000001)
        XCTAssertEqual(stroke.map(\.y).min() ?? 0, vertical.lowerBound, accuracy: 0.000001)
        XCTAssertEqual(stroke.map(\.y).max() ?? 0, vertical.upperBound, accuracy: 0.000001)
        XCTAssertTrue(ExperimentRecipes.startingOutline(.interactingVortices).isEmpty)
        for segments in [advection, stretching] {
            XCTAssertTrue(segments.first?.start == segments.last?.end)
            for (current, next) in zip(segments, segments.dropFirst()) {
                XCTAssertEqual(current.end, next.start)
                XCTAssertEqual(current.distanceAtStart + simd_distance(current.start, current.end),
                               next.distanceAtStart, accuracy: 0.000001)
            }
        }
    }

    func testStartingOutlineVisibilityAndPersistence() {
        var state = SimulationState()
        XCTAssertFalse(state.offersStartingOutline)
        state.selectMode(.experiment(.advection))
        state.finishReset()
        XCTAssertTrue(state.offersStartingOutline)
        XCTAssertFalse(state.setStartingOutline(true))

        XCTAssertTrue(state.requestSingleStep())
        XCTAssertTrue(state.consumeStep())
        XCTAssertTrue(state.setStartingOutline(true))
        XCTAssertEqual(state.stepCount, 1)
        XCTAssertTrue(state.showsStartingOutline)
        XCTAssertTrue(state.requestSingleStep())
        XCTAssertTrue(state.consumeStep())
        XCTAssertTrue(state.showsStartingOutline)

        state.togglePause()
        XCTAssertFalse(state.canToggleStartingOutline)
        XCTAssertFalse(state.showsStartingOutline)
        state.togglePause()
        XCTAssertTrue(state.showsStartingOutline)
        state.selectField(.pressure)
        XCTAssertFalse(state.offersStartingOutline)
        XCTAssertFalse(state.showsStartingOutline)
        state.selectField(.density)
        XCTAssertTrue(state.showsStartingOutline)

        state.beginReset()
        state.finishReset()
        XCTAssertTrue(state.startingOutlineEnabled)
        XCTAssertFalse(state.showsStartingOutline)
        XCTAssertFalse(state.canToggleStartingOutline)
        XCTAssertTrue(state.setExperimentAdjustment(.speed(.fast)))
        state.finishReset()
        XCTAssertTrue(state.startingOutlineEnabled)
        state.togglePause()
        for _ in 0..<SimulationState.lessonSteps { XCTAssertTrue(state.consumeStep()) }
        XCTAssertTrue(state.complete)
        XCTAssertTrue(state.canToggleStartingOutline)
        XCTAssertTrue(state.showsStartingOutline)
        XCTAssertTrue(state.setStartingOutline(false))
        XCTAssertTrue(state.setStartingOutline(true))

        state.selectMode(.experiment(.dyeStretching))
        state.finishReset()
        XCTAssertTrue(state.offersStartingOutline)
        XCTAssertFalse(state.startingOutlineEnabled)
        state.selectMode(.experiment(.interactingVortices))
        state.finishReset()
        state.selectField(.density)
        XCTAssertFalse(state.offersStartingOutline)
    }

    func testCompletionAndRestart() {
        var state = SimulationState()
        state.selectMode(.experiment(.dyeStretching)); state.finishReset(); state.togglePause()
        for _ in 0..<600 { XCTAssertTrue(state.consumeStep()) }
        XCTAssertTrue(state.complete); XCTAssertTrue(state.userPaused)
        XCTAssertFalse(state.requestSingleStep()); XCTAssertFalse(state.consumeStep())
        state.togglePause(); XCTAssertTrue(state.userPaused)
        state.beginReset(); state.finishReset(); XCTAssertFalse(state.complete); XCTAssertTrue(state.canStep)
    }
    func testThreeDLessonCompletesAtItsOwnLength() {
        XCTAssertNil(SimulationMode.freePlay.lessonStepLimit, "Free Play must have no lesson limit")
        for lesson in ExperimentID.allCases {
            XCTAssertEqual(SimulationMode.experiment(lesson).lessonStepLimit, 600, "2D lesson \(lesson) must stay at 600")
        }
        let n = SimulationState.threeDLessonSteps
        XCTAssertTrue([1200, 1500, 1800].contains(n), "3D lesson length must be a preregistered choice")
        XCTAssertEqual(SimulationMode.dyeAdvection3D.lessonStepLimit, n)

        // Running past the 2D length.
        var running = SimulationState()
        running.selectMode(.dyeAdvection3D); running.finishReset(); running.togglePause()
        for _ in 0..<600 { XCTAssertTrue(running.consumeStep()) }
        XCTAssertFalse(running.complete, "3D lesson must not complete at 600")
        XCTAssertEqual(running.status, "Step 600")
        XCTAssertTrue(running.shouldAdvance, "3D lesson must keep advancing after 600")

        // The N-1 boundary.
        for _ in 600..<(n - 1) { XCTAssertTrue(running.consumeStep()) }
        running.togglePause()
        XCTAssertEqual(running.stepCount, n - 1); XCTAssertTrue(running.userPaused)
        XCTAssertEqual(running.status, "Step \(n - 1)")
        XCTAssertTrue(running.requestSingleStep(), "one step at N-1 must be accepted")
        XCTAssertFalse(running.requestSingleStep(), "a second queued step at N-1 must be refused")
        XCTAssertTrue(running.consumeStep())
        XCTAssertEqual(running.stepCount, n)
        XCTAssertTrue(running.complete, "3D lesson must complete at N"); XCTAssertTrue(running.userPaused)
        XCTAssertEqual(running.status, "Experiment complete. Restart to compare.")
        XCTAssertFalse(running.requestSingleStep()); XCTAssertFalse(running.consumeStep())
        running.togglePause(); XCTAssertTrue(running.userPaused, "pause toggle must not resume a completed lesson")
        running.beginReset(); running.finishReset()
        XCTAssertEqual(running.stepCount, 0); XCTAssertEqual(running.status, "Step 0")
        XCTAssertFalse(running.complete); XCTAssertTrue(running.canStep)

        // 2D lessons still accept exactly one queued step at 599.
        var twoD = SimulationState()
        twoD.selectMode(.experiment(.dyeStretching)); twoD.finishReset(); twoD.togglePause()
        for _ in 0..<599 { XCTAssertTrue(twoD.consumeStep()) }
        twoD.togglePause()
        XCTAssertTrue(twoD.requestSingleStep(), "2D at 599 accepts one step")
        XCTAssertFalse(twoD.requestSingleStep(), "2D at 599 refuses a second queued step")
        XCTAssertTrue(twoD.consumeStep()); XCTAssertTrue(twoD.complete); XCTAssertEqual(twoD.stepCount, 600)

        // Free Play never completes.
        var free = SimulationState()
        free.selectMode(.freePlay); free.finishReset()
        for _ in 0..<2000 { XCTAssertTrue(free.consumeStep()) }
        XCTAssertFalse(free.complete, "Free Play must never complete")
    }
    func testRetentionIsolation() {
        var tuning = SimulationTuning()
        tuning.setPosition(1, for: .fade)
        XCTAssertEqual(tuning.velocityRetention, 0.998); XCTAssertEqual(tuning.dyeRetention, 0.9905, accuracy: 0.00001)
        tuning.setPosition(0, for: .damping)
        XCTAssertEqual(tuning.velocityRetention, 1); XCTAssertEqual(tuning.dyeRetention, 0.9905, accuracy: 0.00001)
        tuning.setPosition(.nan, for: .damping); XCTAssertEqual(tuning.velocityRetention, 0.998)
    }
    func testRecipeConstantsAndDeterministicSeeds() {
        XCTAssertEqual(ExperimentRecipes.gridSize, 256)
        XCTAssertEqual(ExperimentRecipes.phaseLength, 120)
        for lesson in ExperimentID.allCases {
            let a = ExperimentRecipes.seed(lesson, adjustment: lesson.defaultAdjustment)
            let b = ExperimentRecipes.seed(lesson, adjustment: lesson.defaultAdjustment)
            XCTAssertEqual(a.velocity, b.velocity); XCTAssertEqual(a.dye, b.dye)
            XCTAssertTrue(a.dye.contains { $0.x > 0.5 })
            XCTAssertTrue(a.velocity.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            for i in 0..<512 { XCTAssertEqual(a.velocity[i], .zero) }
        }
        XCTAssertEqual(ExperimentRecipes.stirringAmplitude(step: 240, adjustment: .strength(.strong)), 0)
        XCTAssertGreaterThan(ExperimentRecipes.stirringAmplitude(step: 60, adjustment: .strength(.strong)), 0.059)
    }

    // MARK: Fluid Lab A2 — inspection, pinning and scales

    private let labGrid = SIMD2<Int32>(256, 256)

    private func labReading(_ state: SimulationState, cell: SIMD2<Int32>? = nil, step: Int? = nil,
                            velocity: SIMD2<Float> = SIMD2(0.5, 0), curl: Float = -0.1,
                            speedMaximum: Float = 1, curlExtent: Float = 0.13) -> ProbeOutcome {
        let id = state.lab.snapshotID(step: step ?? state.stepCount)
        let selected = cell ?? state.lab.selection!
        let reading = ProbeReading(id: id, cell: selected, velocity: velocity, curl: curl,
                                   stencil: ProbeStencil(left: .zero, right: .zero, bottom: .zero, top: .zero))
        return .reading(reading, ProbeStatistics(id: id, speedMaximum: speedMaximum, curlExtent: curlExtent))
    }

    private func vortexLabState() -> SimulationState {
        var state = SimulationState()
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        return state
    }

    func testLabInspectIsOptInAndBlocksInjectionUntilExit() {
        var state = SimulationState()
        XCTAssertFalse(state.lab.isInspecting)
        XCTAssertTrue(state.offersProbe)
        XCTAssertTrue(state.acceptsInput)
        state.setInspecting(true)
        XCTAssertTrue(state.lab.isInspecting)
        XCTAssertFalse(state.acceptsInput, "Inspect routes pointer input ahead of injection")
        XCTAssertTrue(state.shouldAdvance, "Turning Inspect on must not pause Free Play")
        state.setInspecting(false)
        XCTAssertTrue(state.acceptsInput, "Leaving Inspect restores gestures")
        for lesson in ExperimentID.allCases {
            var lessonState = SimulationState()
            lessonState.selectMode(.experiment(lesson))
            XCTAssertTrue(lessonState.offersProbe, "V1.2: every legacy 2D lesson offers the probe")
        }
        var threeD = SimulationState(); threeD.selectMode(.dyeAdvection3D)
        XCTAssertFalse(threeD.offersProbe)
        threeD.setInspecting(true)
        XCTAssertFalse(threeD.lab.isInspecting)
    }

    func testLabInvalidCellsNeverSelectOrInject() {
        var state = SimulationState()
        XCTAssertFalse(state.selectProbeCell(SIMD2(3, 3), grid: labGrid), "Inspect off ignores selection")
        state.setInspecting(true)
        for cell in [SIMD2<Int32>(-1, 0), SIMD2(0, -1), SIMD2(256, 0), SIMD2(0, 256)] {
            XCTAssertFalse(state.selectProbeCell(cell, grid: labGrid))
            XCTAssertNil(state.lab.selection)
        }
        XCTAssertFalse(state.acceptsInput)
        XCTAssertTrue(state.selectProbeCell(SIMD2(0, 255), grid: labGrid))
    }

    func testLabCoreAndRimJumpsUseVerifiedCellsForChosenVortex() {
        var state = vortexLabState()
        XCTAssertFalse(state.jumpProbe(to: .core), "Jumps need Inspect")
        state.setInspecting(true)
        XCTAssertTrue(state.jumpProbe(to: .core))
        XCTAssertEqual(state.lab.selection, VerifiedProbeCells.cell(.core, vortex: .left))
        XCTAssertTrue(state.jumpProbe(to: .rim))
        XCTAssertEqual(state.lab.selection, VerifiedProbeCells.cell(.rim, vortex: .left))
        state.setProbeVortex(.right)
        XCTAssertTrue(state.jumpProbe(to: .core))
        XCTAssertEqual(state.lab.selection, VerifiedProbeCells.cell(.core, vortex: .right))
        var free = SimulationState(); free.setInspecting(true)
        XCTAssertFalse(free.jumpProbe(to: .core), "Verified cells belong to the vortex lesson grid")
    }

    func testLabSelectionGenerationsRejectStaleAndOlderResults() {
        var state = vortexLabState()
        state.setInspecting(true)
        XCTAssertTrue(state.selectProbeCell(SIMD2(10, 10), grid: labGrid))
        let stale = labReading(state)
        XCTAssertTrue(state.selectProbeCell(SIMD2(11, 10), grid: labGrid))
        XCTAssertTrue(state.lab.awaitingReading, "A new selection shows Sampling…, not the previous cell")
        XCTAssertFalse(state.acceptProbe(stale), "A superseded selection is rejected")
        XCTAssertNil(state.lab.current)
        state.togglePause(); state.consumeStep(); state.consumeStep(); state.togglePause()
        let newer = labReading(state, step: 2), older = labReading(state, step: 1)
        XCTAssertTrue(state.acceptProbe(newer))
        XCTAssertFalse(state.acceptProbe(older), "Out-of-order completion cannot replace a newer step")
        XCTAssertEqual(state.lab.current?.id.step, 2)
        XCTAssertFalse(state.acceptProbe(labReading(state, cell: SIMD2(12, 10))), "Reading must describe the selected cell")
    }

    func testLabPinPausesWaitsForRepresentedStepThenKeepsAWhileBMoves() {
        var free = SimulationState()
        free.setInspecting(true)
        XCTAssertTrue(free.selectProbeCell(SIMD2(40, 40), grid: labGrid))
        XCTAssertTrue(free.shouldAdvance)
        let inFlight = labReading(free)          // sampled while running at step 0
        XCTAssertTrue(free.pinProbe())
        XCTAssertTrue(free.userPaused, "Pin pauses")
        XCTAssertTrue(free.lab.pinRequested)
        XCTAssertNil(free.lab.pinned, "Pin waits for the represented step")
        XCTAssertTrue(free.acceptProbe(inFlight))
        XCTAssertEqual(free.lab.pinned?.cell, SIMD2(40, 40))
        XCTAssertFalse(free.lab.pinRequested)

        XCTAssertTrue(free.selectProbeCell(SIMD2(50, 40), grid: labGrid))
        XCTAssertEqual(free.lab.pinned?.cell, SIMD2(40, 40), "Moving B never changes A")
        XCTAssertTrue(free.acceptProbe(labReading(free)))
        XCTAssertTrue(free.lab.comparisonIsSameStep)
    }

    func testLabPinWithPendingStepCapturesTheNewStep() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .core)
        XCTAssertTrue(state.requestSingleStep())
        XCTAssertTrue(state.pinProbe())
        XCTAssertTrue(state.acceptProbe(labReading(state, step: 0)))
        XCTAssertNil(state.lab.pinned, "A reading before the pending step drains is not pinned")
        XCTAssertTrue(state.consumeStep())
        XCTAssertTrue(state.acceptProbe(labReading(state, step: 1)))
        XCTAssertEqual(state.lab.pinned?.id.step, 1)
    }

    func testLabStepAndResumeClearAButKeepSelection() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .core)
        XCTAssertTrue(state.pinProbe())
        XCTAssertTrue(state.acceptProbe(labReading(state)))
        XCTAssertNotNil(state.lab.pinned)
        XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep())
        XCTAssertNil(state.lab.pinned, "Step clears A so comparisons stay same-step")
        XCTAssertNotNil(state.lab.selection)
        XCTAssertTrue(state.pinProbe())
        XCTAssertTrue(state.acceptProbe(labReading(state)))
        state.togglePause()
        XCTAssertNil(state.lab.pinned, "Resume clears A")
        XCTAssertFalse(state.lab.pinRequested)
    }

    func testLabRestartClearsReadingsRetainsLocksLessonChangeClearsBoth() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .core)
        XCTAssertFalse(state.lab.canLockScales, "Locks need a sampled range")
        let beforeRestart = labReading(state)
        XCTAssertTrue(state.acceptProbe(beforeRestart))
        state.setScaleLock(.speed, locked: true); state.setScaleLock(.curl, locked: true)
        XCTAssertEqual(state.lab.speedScale, .locked(1))
        XCTAssertEqual(state.lab.curlScale, .locked(0.13))
        XCTAssertTrue(state.pinProbe())
        state.beginReset(); state.finishReset()
        XCTAssertNil(state.lab.current); XCTAssertNil(state.lab.pinned); XCTAssertFalse(state.lab.pinRequested)
        XCTAssertFalse(state.acceptProbe(beforeRestart), "A completion from before restart is obsolete")
        XCTAssertEqual(state.lab.speedScale, .locked(1), "Restart keeps locks")
        XCTAssertEqual(state.lab.curlScale, .locked(0.13))
        XCTAssertTrue(state.lab.isInspecting)
        XCTAssertTrue(state.setExperimentAdjustment(.rotation(.opposite)))
        XCTAssertEqual(state.lab.curlScale, .locked(0.13), "An adjustment restart keeps locks")
        state.selectMode(.experiment(.advection))
        XCTAssertEqual(state.lab.speedScale, .auto); XCTAssertEqual(state.lab.curlScale, .auto)
        XCTAssertFalse(state.lab.isInspecting)
        XCTAssertNil(state.lab.selection)
    }

    func testLabResizeInvalidatesInFlightPinAndOutOfRangeSelection() {
        var state = SimulationState()
        state.setInspecting(true)
        XCTAssertTrue(state.selectProbeCell(SIMD2(300, 200), grid: SIMD2(400, 300)))
        let pending = labReading(state)
        XCTAssertTrue(state.pinProbe())
        state.invalidateLabSnapshots(grid: SIMD2(256, 256))
        XCTAssertNil(state.lab.selection, "A cell outside the resized grid is dropped")
        XCTAssertFalse(state.lab.pinRequested)
        XCTAssertFalse(state.acceptProbe(pending))
        XCTAssertTrue(state.selectProbeCell(SIMD2(100, 100), grid: SIMD2(256, 256)))
        let kept = state.lab.selection
        state.invalidateLabSnapshots(grid: SIMD2(256, 256))
        XCTAssertEqual(state.lab.selection, kept, "An in-range selection survives a resize")
    }

    func testLabFailedSampleClearsStaleOutput() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .core)
        XCTAssertTrue(state.acceptProbe(labReading(state)))
        XCTAssertTrue(state.acceptProbe(.failed(state.lab.snapshotID(step: state.stepCount))))
        XCTAssertNil(state.lab.current)
        XCTAssertTrue(state.lab.unavailable)
        XCTAssertFalse(state.lab.awaitingReading)
        XCTAssertTrue(state.acceptProbe(labReading(state)))
        XCTAssertFalse(state.lab.unavailable)
    }

    func testLabScalesAreIndependentAndZeroFieldsStayFinite() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .core)
        XCTAssertTrue(state.acceptProbe(labReading(state, speedMaximum: 1e-5, curlExtent: 0)))
        state.setScaleLock(.curl, locked: true)
        XCTAssertEqual(state.lab.curlScale, .locked(1), "A zero range locks to the finite fallback")
        XCTAssertEqual(state.lab.speedScale, .auto, "Locks are independent")
        state.setScaleLock(.curl, locked: false)
        XCTAssertEqual(state.lab.curlScale, .auto)
        state.selectField(.velocity)
        state.setScaleLock(.speed, locked: true)
        state.selectField(.vorticity)
        XCTAssertEqual(state.lab.speedScale, .locked(1), "Field changes keep each lock")
        state.setInspecting(false)
        XCTAssertEqual(state.lab.speedScale, .auto, "Leaving Inspect restores adaptive scaling")
    }

    func testLabSwitchingFieldsKeepsReadings() {
        var state = vortexLabState()
        state.setInspecting(true)
        _ = state.jumpProbe(to: .rim)
        XCTAssertTrue(state.acceptProbe(labReading(state)))
        for field in DisplayField.allCases { state.selectField(field) }
        state.nextField()
        XCTAssertNotNil(state.lab.current, "The probe reads velocity and curl whatever field is shown")
    }

    func testLabLessonRevealsAndPanelModel() {
        var state = vortexLabState()
        var model = ProbePanelModel(state: state)
        XCTAssertTrue(model.offersInspect); XCTAssertFalse(model.showsTools)
        state.setInspecting(true)
        model = ProbePanelModel(state: state)
        XCTAssertTrue(model.showsLessonTools)
        XCTAssertEqual(model.prompt, ProbeLessonCopy.question)
        XCTAssertTrue(model.showsPrediction)
        state.predictProbe(.core)
        XCTAssertEqual(state.lab.stage, .compare)
        _ = state.jumpProbe(to: .core)
        XCTAssertTrue(state.pinProbe())
        XCTAssertTrue(state.acceptProbe(labReading(state, velocity: SIMD2(0.01, 0), curl: -0.13)))
        _ = state.jumpProbe(to: .rim)
        XCTAssertTrue(state.acceptProbe(labReading(state, velocity: SIMD2(0, -0.98), curl: -0.04)))
        model = ProbePanelModel(state: state)
        XCTAssertTrue(model.comparison.contains("same step"), model.comparison)
        XCTAssertTrue(model.canAdvance)
        state.advanceProbeStage()
        XCTAssertEqual(ProbePanelModel(state: state).prompt, ProbeLessonCopy.explain)
        state.advanceProbeStage()
        XCTAssertTrue(state.lab.showsCalculation)
        XCTAssertTrue(ProbePanelModel(state: state).calculation.contains("ω ≈"))
        state.advanceProbeStage()
        XCTAssertEqual(state.lab.stage, .retry)
        state.predictRotation(.anticlockwise)
        XCTAssertTrue(ProbePanelModel(state: state).retryFeedback.contains("Anticlockwise"))
    }

    func testLabGeometryRejectsBothLetterboxAxesAndHonoursDisplayScale() {
        let grid = SIMD2<Int32>(256, 256)
        // Wide canvas: square viewport centred horizontally, 2× display scale.
        let wide = LabViewport(x: 400, y: 0, width: 600, height: 600)
        let bounds = CGSize(width: 700, height: 300), drawable = CGSize(width: 1400, height: 600)
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: 100, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: wide, grid: grid))
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: 600, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: wide, grid: grid))
        XCTAssertEqual(LabProbeGeometry.cell(pointYDown: CGPoint(x: 200, y: 0), boundsSize: bounds, drawableSize: drawable, viewport: wide, grid: grid), SIMD2(0, 0))
        XCTAssertEqual(LabProbeGeometry.cell(pointYDown: CGPoint(x: 350, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: wide, grid: grid), SIMD2(128, 128))
        XCTAssertEqual(LabProbeGeometry.cell(pointYDown: CGPoint(x: 499.99, y: 299.99), boundsSize: bounds, drawableSize: drawable, viewport: wide, grid: grid), SIMD2(255, 255))
        // Tall canvas: square viewport centred vertically, 3× display scale.
        let tall = LabViewport(x: 0, y: 450, width: 900, height: 900)
        let tallBounds = CGSize(width: 300, height: 600), tallDrawable = CGSize(width: 900, height: 1800)
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: 150, y: 100), boundsSize: tallBounds, drawableSize: tallDrawable, viewport: tall, grid: grid))
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: 150, y: 500), boundsSize: tallBounds, drawableSize: tallDrawable, viewport: tall, grid: grid))
        XCTAssertEqual(LabProbeGeometry.cell(pointYDown: CGPoint(x: 150, y: 300), boundsSize: tallBounds, drawableSize: tallDrawable, viewport: tall, grid: grid), SIMD2(128, 128))
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: CGFloat.nan, y: 300), boundsSize: tallBounds, drawableSize: tallDrawable, viewport: tall, grid: grid))
        XCTAssertNil(LabProbeGeometry.cell(pointYDown: CGPoint(x: 1, y: 1), boundsSize: .zero, drawableSize: tallDrawable, viewport: tall, grid: grid))
        let centre = LabProbeGeometry.normalizedCentre(of: SIMD2(0, 255), grid: grid)
        XCTAssertEqual(centre.x, 0.5 / 256, accuracy: 1e-7); XCTAssertEqual(centre.y, 255.5 / 256, accuracy: 1e-7)
    }

    func testLabMathConventionsAndRawConversion() {
        XCTAssertEqual(ProbeMath.referenceCurl(left: SIMD2(0, -1), right: SIMD2(0, 1), bottom: SIMD2(1, 0), top: SIMD2(-1, 0)), 2)
        XCTAssertEqual(ProbeMath.mathVector(fromStorage: SIMD2(3, -4)), SIMD2(3, 4))
        XCTAssertEqual(ProbeMath.mathCurl(fromStorage: 0.25), -0.25)
        let id = LabSnapshotID(generation: 1, step: 3, selection: 2)
        // Anticlockwise rotation in storage components: (−y, −x) with y up.
        let raw = ProbeRawSample(centre: SIMD2(0, 0), left: SIMD2(0, 1), right: SIMD2(0, -1), top: SIMD2(-1, 0),
                                 bottom: SIMD2(1, 0), curl: -2, speedMaximum: 4, curlExtent: 2, valid: 1)
        guard case let .reading(reading, statistics) = ProbeMath.reading(from: raw, id: id, cell: SIMD2(5, 5), grid: labGrid) else {
            return XCTFail("Valid sample must produce a reading")
        }
        XCTAssertEqual(reading.curl, 2); XCTAssertEqual(reading.spin, 1); XCTAssertEqual(reading.stencilCurl, 2)
        XCTAssertEqual(statistics.curlExtent, 2)
        guard case let .reading(edge, _) = ProbeMath.reading(from: raw, id: id, cell: SIMD2(0, 5), grid: labGrid) else {
            return XCTFail("Edge sample keeps its velocity")
        }
        XCTAssertNil(edge.curl); XCTAssertNil(edge.stencil); XCTAssertNil(edge.spin)
        var invalid = raw; invalid.valid = 0
        if case .reading = ProbeMath.reading(from: invalid, id: id, cell: SIMD2(5, 5), grid: labGrid) { XCTFail("Invalid result") }
        var nonFinite = raw; nonFinite.curl = .nan
        if case .reading = ProbeMath.reading(from: nonFinite, id: id, cell: SIMD2(5, 5), grid: labGrid) { XCTFail("Non-finite result") }
        XCTAssertEqual(MemoryLayout<ProbeRawSample>.stride, 152)
        XCTAssertEqual(MemoryLayout<ProbeRawSample>.offset(of: \.before), 144)
        XCTAssertEqual(MemoryLayout<ProbeRawSample>.offset(of: \.pressureMean), 104)
        XCTAssertEqual(MemoryLayout<ProbeRawSample>.offset(of: \.curl), 40)
        XCTAssertEqual(MemoryLayout<ProbeRawSample>.offset(of: \.valid), 52)
        XCTAssertEqual(ProbeMath.rotationDescription(0.1), "Anticlockwise spin")
        XCTAssertEqual(ProbeMath.rotationDescription(-0.1), "Clockwise spin")
        XCTAssertEqual(ProbeMath.rotationDescription(0), "No spin")
        XCTAssertEqual(ProbeMath.format(-0.0412345), "−0.0412")
        XCTAssertEqual(ProbeMath.format(0.98765, signed: false), "0.988")
        XCTAssertEqual(ProbeMath.format(12.34), "+12.3")
    }

    func testLabVerifiedGridMatchesLessonGrid() {
        XCTAssertEqual(VerifiedProbeCells.grid, SIMD2(Int32(ExperimentRecipes.gridSize), Int32(ExperimentRecipes.gridSize)))
        for vortex in ProbeVortex.allCases {
            for landmark in [ProbeLandmark.core, .rim] {
                XCTAssertTrue(ProbeMath.hasCentredStencil(cell: VerifiedProbeCells.cell(landmark, vortex: vortex), grid: VerifiedProbeCells.grid))
            }
        }
    }

    // MARK: Fluid Lab B4/C3 — grid, paths, loop and styles

    /// V1.2 replaced "each tool only in its lesson" with one capability table: Free Play and every legacy 2D lesson
    /// offer the grid, paths, loop and probe (the probe has its own panel).
    func testLabToolsAreOfferedByTheCapabilityTable() {
        var state = SimulationState()
        XCTAssertTrue(state.offersGrid); XCTAssertTrue(state.offersPaths); XCTAssertTrue(state.offersLoop)
        XCTAssertTrue(state.offersStyles)
        XCTAssertEqual(LabPanelModel(state: state).sections.map(\.id), ["lab.physical", "lab.style"],
                       "Free Play opens uncluttered in Explore: the physical experiments (F5) and style, as before")
        state.setWorkspaceView(.investigate)
        XCTAssertEqual(LabPanelModel(state: state).sections.map(\.id), ["lab.grid", "lab.paths", "lab.loop", "vision.history", "lab.physical", "lab.style"],
                       "Free Play offers no Equation Explorer or comparison; Investigate adds every canvas tool")
        for lesson in ExperimentID.allCases {
            state.selectMode(.experiment(lesson))
            XCTAssertEqual(LabPanelModel(state: state).sections.map(\.id),
                           ["lab.grid", "lab.paths", "lab.loop", "vision.history", "lab.projection", "lab.compare", "lab.style"], "\(lesson)")
        }
    }

    func testCanvasToolsBlockStirringAndExcludeEachOther() {
        var state = SimulationState()
        state.selectMode(.experiment(.dyeStretching)); state.finishReset()
        state.setGridShown(true)
        XCTAssertTrue(state.acceptsInput || !state.shouldAdvance)
        state.setSelectingCell(true)
        XCTAssertTrue(state.canvasToolActive); XCTAssertFalse(state.acceptsInput, "Selecting a cell never stirs")
        state.setStreamlineShown(true); state.setPlacingSeed(true)
        XCTAssertTrue(state.paths.placingSeed); XCTAssertFalse(state.shape.selectingCell, "Only one canvas tool at a time")
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        state.setStreamlineShown(true); state.setPlacingSeed(true)
        state.setInspecting(true)
        XCTAssertFalse(state.paths.placingSeed, "Inspect takes over the canvas")
        state.setLoopShown(true)
        XCTAssertFalse(state.probeOwnsInput, "The loop replaces the probe as the active editor")
        XCTAssertEqual(state.inputOwner, .loop)
        XCTAssertTrue(state.lab.isInspecting, "V1.2: the probe's overlay and readings stay visible")
        XCTAssertTrue(state.canvasToolActive)
    }

    func testPredictionGatesReadoutsAndExplanations() {
        var state = SimulationState()
        state.selectMode(.experiment(.interactingVortices))
        state.setLoopShown(true)
        var ids = LabPanelModel(state: state).sections.flatMap(\.items).map(\.id)
        XCTAssertTrue(ids.contains("lab.loop.prompt")); XCTAssertFalse(ids.contains("lab.loop.readout"))
        state.setLoopWhy(true)
        XCTAssertFalse(state.loop.showsWhy, "No explanation before a prediction")
        state.predictLoop(.nearZero); state.setLoopWhy(true)
        ids = LabPanelModel(state: state).sections.flatMap(\.items).map(\.id)
        XCTAssertTrue(ids.contains("lab.loop.readout")); XCTAssertTrue(ids.contains("lab.loop.whyText"))
        // Leaving and re-entering the lesson resets predictions and tools.
        state.selectMode(.freePlay); state.selectMode(.experiment(.interactingVortices))
        XCTAssertNil(state.loop.prediction); XCTAssertFalse(state.loop.shows)
    }

    private func projectionDiagnostics(before: Double, after: Double) -> ProjectionDiagnostics {
        func region(_ rms: Double) -> RegionMoments {
            let count = 252 * 252
            let m = FieldMoments(sum: 0, sumOfSquares: rms * rms * Double(count), minimum: -rms, maximum: rms, count: count)
            return RegionMoments(all: m, interior: m)
        }
        let k = ProjectionTrace.iterations.count
        return ProjectionDiagnostics(startSpeed: region(1), dye: region(1), transportedSpeed: region(1), forcedSpeed: region(1),
                                     confinedSpeed: region(1), storedDivergence: region(before), divergenceBefore: region(before),
                                     correctedSpeed: region(1), divergenceCorrected: region(after),
                                     pressure: Array(repeating: region(1), count: k), residual: Array(repeating: region(before), count: k),
                                     divergenceAfter: Array(repeating: region(after), count: k))
    }

    func testEquationExplorerCapturesOneArmedStepAndRejectsStaleResults() {
        var state = SimulationState()
        XCTAssertFalse(state.offersProjection, "Free Play does not offer the explorer")
        state.setProjectionShown(true)
        XCTAssertFalse(state.showsProjection)
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        XCTAssertFalse(state.armProjection(), "The explorer must be shown first")
        state.setProjectionShown(true)
        XCTAssertTrue(state.canArmProjection)
        XCTAssertTrue(state.armProjection())
        XCTAssertEqual(state.projection.status, .armed)
        XCTAssertFalse(state.canArmProjection, "Already armed")
        XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep())
        let generation = state.lab.snapshotGeneration
        XCTAssertTrue(state.beginProjectionCapture(fromStep: 0))
        XCTAssertFalse(state.beginProjectionCapture(fromStep: 1), "Exactly one step is captured")
        XCTAssertEqual(state.projection.status, .capturing)
        XCTAssertFalse(state.acceptProjection(projectionDiagnostics(before: 1, after: 0.2), fromStep: 1, generation: generation), "Wrong step")
        XCTAssertFalse(state.acceptProjection(projectionDiagnostics(before: 1, after: 0.2), fromStep: 0, generation: generation &+ 1), "Wrong generation")
        XCTAssertTrue(state.acceptProjection(projectionDiagnostics(before: 1, after: 0.2), fromStep: 0, generation: generation))
        XCTAssertEqual(state.projection.status, .ready)
        XCTAssertFalse(state.acceptProjection(nil, fromStep: 0, generation: generation), "A result is accepted once")
        XCTAssertNil(state.projectionCanvasStage, "Live field until a stage is chosen")
        state.selectProjectionStage(.divergenceAfter); state.selectProjectionIteration(2)
        XCTAssertEqual(state.projectionCanvasStage, .divergenceAfter); XCTAssertEqual(state.projection.iteration, 5)
        state.selectProjectionIteration(9); XCTAssertEqual(state.projection.iteration, 5, "Out-of-range iterations are ignored")
        state.togglePause()
        XCTAssertNil(state.projectionCanvasStage, "Running shows the live field")
        state.togglePause()
        // Restart clears the capture and keeps the explorer and the chosen stage.
        state.beginReset(); state.finishReset()
        XCTAssertEqual(state.projection.status, .idle); XCTAssertTrue(state.showsProjection)
        XCTAssertFalse(state.acceptProjection(projectionDiagnostics(before: 1, after: 0.2), fromStep: 0, generation: generation), "Obsolete after restart")
        // Failure is disclosed and can be retried.
        XCTAssertTrue(state.armProjection()); XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep())
        XCTAssertTrue(state.beginProjectionCapture(fromStep: 0))
        XCTAssertTrue(state.acceptProjection(nil, fromStep: 0, generation: state.lab.snapshotGeneration))
        XCTAssertEqual(state.projection.status, .unavailable)
        XCTAssertTrue(ProjectionCopy.status(state.projection, step: 1, running: false).contains("Capture unavailable"))
        XCTAssertTrue(state.canArmProjection)
        state.selectMode(.experiment(.advection))
        XCTAssertEqual(state.projection, ProjectionLab(), "Changing lesson resets the explorer")
    }

    func testEquationExplorerPanelRevealsNumbersAfterPrediction() {
        var state = SimulationState()
        state.selectMode(.experiment(.dyeStretching)); state.finishReset()
        func ids() -> [String] { LabPanelModel(state: state).sections.flatMap(\.items).map(\.id) }
        XCTAssertTrue(ids().contains("lab.projection.show")); XCTAssertFalse(ids().contains("lab.projection.capture"))
        state.setProjectionShown(true)
        XCTAssertTrue(ids().contains("lab.projection.capture")); XCTAssertFalse(ids().contains("lab.projection.prompt"))
        XCTAssertTrue(state.armProjection()); XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep())
        XCTAssertTrue(state.beginProjectionCapture(fromStep: 0))
        XCTAssertTrue(state.acceptProjection(projectionDiagnostics(before: 2e-3, after: 6e-4), fromStep: 0, generation: state.lab.snapshotGeneration))
        XCTAssertTrue(ids().contains("lab.projection.prompt")); XCTAssertFalse(ids().contains("lab.projection.readout"), "No number before a prediction")
        state.predictProjection(.most)
        XCTAssertTrue(ids().contains("lab.projection.readout")); XCTAssertTrue(ids().contains("lab.projection.plot"))
        XCTAssertFalse(ids().contains("lab.projection.iteration"))
        state.selectProjectionStage(.pressure)
        XCTAssertTrue(ids().contains("lab.projection.iteration"), "Pressure stages offer the stored iterations")
        XCTAssertEqual(ProjectionCopy.feedback(state.projection), "You predicted: most (50 to 90%). Measured: 70.0% of the interior divergence removed — as you predicted.")
        let quiet = projectionDiagnostics(before: 1.7e-8, after: 1.7e-8)
        XCTAssertNil(ProjectionCopy.removedFraction(quiet), "A divergence-free step has nothing to score")
        XCTAssertTrue(ProjectionCopy.summary(quiet).contains("almost nothing to correct"))
        XCTAssertEqual(ProjectionPrediction.observed(removedFraction: 0.95), .nearlyAll)
        XCTAssertEqual(ProjectionPrediction.observed(removedFraction: 0.3), .lessThanHalf)
        XCTAssertTrue(ProjectionStage.confinedVelocity.term(lesson: .dyeStretching, swirl: 0).contains("numerical choice") == false)
        XCTAssertTrue(ProjectionStage.confinedVelocity.term(lesson: nil, swirl: 0.4).contains("numerical choice"))
        XCTAssertTrue(ProjectionCopy.why.contains("not a calibrated viscosity"), "Viscosity is labelled conceptual")
        let plot = LabPanelModel(state: state).sections.flatMap(\.items).compactMap { item -> LabPlotLayout? in
            if case .plot(_, _, _, let series, _) = item { return LabPlotLayout(series: series) }; return nil
        }.first
        XCTAssertEqual(plot?.lowerDecade, -4); XCTAssertEqual(plot?.upperDecade, -2)
    }

    func testPhysicalExperimentsOfferOnlyVerifiedRegimes() {
        XCTAssertEqual(PhysicalExperiment.taylorGreen.viscosities, [0.01, 0.1])
        XCTAssertEqual(PhysicalExperiment.channel.viscosities, [0.1])
        XCTAssertEqual(PhysicalExperiment.cylinder.viscosities.map { CylinderExperiment.reynolds(viscosity: $0) }.map { $0.rounded() }, [20, 100])
        XCTAssertEqual(PhysicalExperiment.taylorGreen.resolutions, [32, 64, 128])
        XCTAssertEqual(PhysicalExperiment.channel.resolutions, [16, 32, 64])
        XCTAssertEqual(PhysicalExperiment.cylinder.resolutions, [10, 20])
        XCTAssertEqual(PhysicalExperiment.cavity.resolutions, [128])
        XCTAssertEqual(PhysicalExperiment.cavity.viscosities, [0.01])
        var lab = PhysicalLab()
        lab.choose(.cavity)
        lab.chooseResolution(1)
        lab.chooseViscosity(1)
        XCTAssertEqual(lab.setup, PhysicalPresets.cavity(128))
        XCTAssertEqual(lab.endTime,22)
        // Cylinder presets differ only in ν: geometry, inflow, grid and numerics are identical.
        let low = PhysicalExperiment.cylinder.setup(nu: PhysicalExperiment.cylinder.viscosities[0], resolution: 10)
        var high = PhysicalExperiment.cylinder.setup(nu: PhysicalExperiment.cylinder.viscosities[1], resolution: 10)
        XCTAssertNotEqual(low.nu, high.nu)
        high.nu = low.nu
        XCTAssertEqual(low, high)
        XCTAssertEqual(low.nx, 220); XCTAssertEqual(low.ny, 41)
        XCTAssertEqual(PhysicalExperiment.cylinder.setup(nu: 0.001, resolution: 20).nx, 440)
        XCTAssertEqual(PhysicalExperiment.cylinder.endTime(nu: 0.005), 6)
        XCTAssertEqual(PhysicalExperiment.cylinder.endTime(nu: 0.001), 12)
    }

    func testPhysicalExperimentOpensOnlyInFreePlayAndPausesIt() {
        var state = SimulationState()
        XCTAssertTrue(state.offersPhysical)
        XCTAssertTrue(state.shouldAdvance, "Free Play runs at launch")
        state.setPhysicalShown(true)
        XCTAssertTrue(state.showsPhysical)
        XCTAssertFalse(state.shouldAdvance, "Opening pauses Free Play")
        XCTAssertEqual(state.pendingSteps, 0)
        let model = LabPanelModel(state: state)
        XCTAssertEqual(model.sections.map(\.id), ["lab.physical"], "Free Play tools wait while the experiment is open")
        XCTAssertTrue(model.sections[0].items.contains { $0.id == "lab.physical.readout" })
        state.setPhysicalShown(false)
        XCTAssertFalse(state.showsPhysical)
        XCTAssertEqual(state.stepCount, 0)
        state.selectMode(.experiment(.advection))
        XCTAssertFalse(state.offersPhysical)
        state.setPhysicalShown(true)
        XCTAssertFalse(state.showsPhysical, "Lessons do not offer the physical experiments")
        XCTAssertFalse(LabPanelModel(state: state).sections.contains { $0.id == "lab.physical" })
    }

    func testPhysicalChangesRestartAndStaleSamplesAreIgnored() {
        var state = SimulationState()
        state.setPhysicalShown(true)
        let first = state.physical.generation
        var sample = PhysicalSample(); sample.time = 0.5; sample.steps = 10
        XCTAssertTrue(state.acceptPhysical(sample, generation: first))
        XCTAssertEqual(state.physical.latest?.steps, 10)
        state.setPhysicalRunning(true)
        state.choosePhysicalViscosity(0)
        XCTAssertNotEqual(state.physical.generation, first, "A new ν restarts")
        XCTAssertNil(state.physical.latest); XCTAssertFalse(state.physical.running)
        XCTAssertFalse(state.acceptPhysical(sample, generation: first), "A sample of the old run is ignored")
        let second = state.physical.generation
        state.choosePhysicalResolution(2)
        XCTAssertNotEqual(state.physical.generation, second, "A new resolution restarts")
        state.choosePhysicalExperiment(.cylinder)
        XCTAssertEqual(state.physical.experiment, .cylinder)
        XCTAssertEqual(state.physical.cells, 10, "Cylinder starts on its coarse verified grid")
        XCTAssertEqual(CylinderExperiment.reynolds(viscosity: state.physical.nu).rounded(), 100)
        sample.finished = true
        state.setPhysicalRunning(true)
        XCTAssertTrue(state.acceptPhysical(sample, generation: state.physical.generation))
        XCTAssertFalse(state.physical.running, "Reaching the verified end time stops the run")
        state.setPhysicalRunning(true)
        XCTAssertFalse(state.physical.running, "A finished run cannot run on")
        state.restartPhysical()
        XCTAssertNil(state.physical.latest)
    }

    func testPhysicalCopyStatesUnitsReynoldsAndWhyLegacyIsNotViscosity() {
        var state = SimulationState()
        state.setPhysicalShown(true)
        state.choosePhysicalExperiment(.cylinder)
        let units = PhysicalCopy.units(state.physical)
        XCTAssertTrue(units.contains("ν = 0.001 L²/T"), units)
        XCTAssertTrue(units.contains("Re = UD/ν = 100"), units)
        XCTAssertTrue(units.contains("220 × 41 cells"), units)
        XCTAssertTrue(PhysicalCopy.legacy.contains("not viscosity"))
        XCTAssertTrue(PhysicalCopy.legacy.contains("cannot be converted"))
        state.setPhysicalCalculation(true)
        let items = LabPanelModel(state: state).sections[0].items
        XCTAssertTrue(items.contains { if case .text(let id, let text, _) = $0 { return id == "lab.physical.calculationText" && text.contains("Re = UD/ν = 1 × 0.1 ÷ 0.001 = 100") }; return false })
        XCTAssertEqual(PhysicalExperiment.cylinder.supportedPrediction, 1)
        XCTAssertTrue(PhysicalExperiment.cylinder.predictions[1].contains("Re 100"))
    }

    @MainActor func testComparisonSetupChangesExactlyOneParameter() throws {
        let speed = try XCTUnwrap(ComparisonSetup.make(lesson: .advection, adjustment: .speed(.normal), variable: .initialSpeed))
        XCTAssertEqual(speed.adjustmentB, .speed(.fast)); XCTAssertEqual(speed.pressurePassesA, speed.pressurePassesB)
        XCTAssertEqual(ComparisonSetup.make(lesson: .advection, adjustment: .speed(.fast), variable: .initialSpeed)?.adjustmentB, .speed(.normal))
        let rotation = try XCTUnwrap(ComparisonSetup.make(lesson: .interactingVortices, adjustment: .rotation(.same), variable: .rotation))
        XCTAssertEqual(rotation.adjustmentB, .rotation(.opposite)); XCTAssertEqual(rotation.pressurePassesB, 40)
        let pressure = try XCTUnwrap(ComparisonSetup.make(lesson: .dyeStretching, adjustment: .strength(.strong), variable: .pressureIterations))
        XCTAssertEqual(pressure.adjustmentA, pressure.adjustmentB)
        XCTAssertEqual([pressure.pressurePassesA, pressure.pressurePassesB], [40, 10])
        XCTAssertNil(ComparisonSetup.make(lesson: .dyeStretching, adjustment: .strength(.strong), variable: .rotation))
        XCTAssertNil(ComparisonSetup.make(lesson: .advection, adjustment: .speed(.normal), variable: .rotation))
        XCTAssertEqual(pressure.swapped.swapped, pressure)
        XCTAssertEqual(ComparisonVariable.offered(for: .dyeStretching), [.pressureIterations])
        XCTAssertEqual(ComparisonSession.historyCapacity, 601)
        let production = FluidSimulation.pressurePasses
        XCTAssertEqual(ComparisonSetup.productionPressurePasses, production)
        // Warm-started red-black SOR at ω = 1.9 is stable only above 2 ln 3 / ln(1/(ω − 1)) ≈ 20.9 passes
        // (INVESTIGATION-PRESSURE.md): B's 10 is below it, production's 40 well above, and the copy says so.
        let limit = 2 * log(3.0) / log(1 / 0.9)
        XCTAssertLessThan(Double(ComparisonSetup.reducedPressurePasses), limit)
        XCTAssertGreaterThan(Double(production), 1.5 * limit)
        XCTAssertTrue(ComparisonCopy.setup(pressure).contains("fewer than the solver needs to stay stable"))
        XCTAssertTrue(ComparisonCopy.why(.pressureIterations).contains("numerical instability"))
        XCTAssertFalse(ComparisonCopy.why(.rotation).contains("instability"))
        XCTAssertFalse(ComparisonCopy.why(.pressureIterations).contains("leave more divergence"))
        let panes = ComparisonSession.paneViewports(count: 3, width: 1200, height: 300)
        XCTAssertEqual(panes.map(\.originX), [150, 450, 750]); XCTAssertEqual(panes.map(\.width), [300, 300, 300])
    }

    func testForkAndMatchedSampleLifecycle() {
        var state = SimulationState()
        XCTAssertTrue(state.offersSwirl)
        state.setComparisonShown(true)
        XCTAssertTrue(state.comparing)
        XCTAssertNil(state.comparisonSetup)
        state.setComparisonShown(false)
        state.setPhysicalShown(true)
        XCTAssertFalse(state.offersSwirl)
        let old = state.physical.generation
        state.choosePhysicalPair(1)
        XCTAssertEqual(state.physical.companion?.cells, 128)
        XCTAssertEqual(state.physical.companion?.nu, state.physical.nu)
        XCTAssertFalse(state.acceptPhysical(PhysicalSample(), generation: old))
        state.setSpectrum(true)
        XCTAssertTrue(state.physical.wantsSpectrum)
        state.setPhysicalRunning(true)
        XCTAssertFalse(state.physical.wantsSpectrum)
        state.choosePhysicalPair(2)
        XCTAssertEqual(state.physical.companion?.cells, state.physical.cells)
        XCTAssertNotEqual(state.physical.companion?.nu, state.physical.nu)
        state.choosePhysicalExperiment(.channel)
        XCTAssertNil(state.physical.companion)
    }

    func testComparisonStateHidesOtherToolsAndKeepsHistoryContiguous() {
        var state = SimulationState()
        XCTAssertFalse(state.offersComparison)
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        state.setLoopShown(true); state.setProjectionShown(true)
        func ids() -> [String] { LabPanelModel(state: state).sections.flatMap(\.items).map(\.id) }
        state.setComparisonShown(true)
        XCTAssertTrue(state.comparing); XCTAssertFalse(state.showsLoop); XCTAssertFalse(state.offersProbe)
        XCTAssertFalse(state.offersProjection); XCTAssertFalse(state.offersPaths); XCTAssertFalse(state.canvasToolActive)
        XCTAssertEqual(LabPanelModel(state: state).sections.map(\.id), ["lab.compare", "lab.style"])
        XCTAssertEqual(state.comparisonSetup?.pressurePassesB, 10)
        state.beginReset(); state.finishReset()
        let generation = state.lab.snapshotGeneration
        func sample(_ step: Int, _ a: Double = 2, _ b: Double = 1) -> ComparisonSample {
            ComparisonSample(step: step, energy: SIMD2(a, b), enstrophy: SIMD2(a, b) / 10, interiorEnstrophy: .zero)
        }
        XCTAssertTrue(state.acceptComparisonSample(sample(0), generation: generation))
        XCTAssertFalse(state.acceptComparisonSample(sample(2), generation: generation), "No gaps")
        XCTAssertFalse(state.acceptComparisonSample(sample(1), generation: generation &+ 1), "No stale generation")
        XCTAssertTrue(state.acceptComparisonSample(sample(1), generation: generation))
        XCTAssertFalse(ids().contains("lab.compare.readout"), "No number before a prediction")
        state.predictComparison(.lower)
        XCTAssertTrue(ids().contains("lab.compare.readout")); XCTAssertTrue(ids().contains("lab.compare.energyPlot"))
        XCTAssertEqual(ComparisonCopy.feedback(state.comparison), "You predicted: B lower. So far, at step 1, B's energy is 0.500 × A's — as you predicted.")
        state.moveComparisonCursor(by: -1); XCTAssertEqual(state.comparison.shownSample?.step, 0)
        XCTAssertTrue(ComparisonCopy.readout(state.comparison, step: 1).hasPrefix("Step 0 of 1 recorded"))
        state.moveComparisonCursor(by: 5); XCTAssertNil(state.comparison.cursor, "Forward past the end follows the latest")
        state.setComparisonWide(false)
        XCTAssertEqual(state.comparison.effectiveView, .a, "Compact canvases show one run at a time")
        let views = LabPanelModel(state: state).sections.flatMap(\.items).compactMap { item -> [String]? in
            if case .choice(let id, _, let titles, _, _) = item, id == "lab.compare.view" { return titles }; return nil
        }.first
        XCTAssertEqual(views, ["A", "B", "A − B"])
        // Restart keeps comparing and clears the history.
        state.beginReset(); state.finishReset()
        XCTAssertTrue(state.comparing); XCTAssertTrue(state.comparison.history.isEmpty)
        state.setComparisonShown(false)
        XCTAssertFalse(state.comparing); XCTAssertTrue(ids().contains("lab.loop.show")); XCTAssertFalse(state.comparison.wide, "Layout survives exit")
        state.failComparison(ComparisonCopy.allocationFailure)
        XCTAssertTrue(ids().contains("lab.compare.failure")); XCTAssertFalse(state.comparing)
        state.selectMode(.freePlay)
        XCTAssertFalse(state.offersComparison)
    }

    func testInvalidLoopShowsNoNumberAndPresetsAreValid() {
        for preset in LoopPreset.allCases { XCTAssertTrue(preset.circle.isValid()) }
        var state = SimulationState()
        state.selectMode(.experiment(.interactingVortices)); state.finishReset()
        state.setLoopShown(true)
        state.setLoopCircle(LoopCircle(centre: SIMD2(250, 128), radius: 20))
        XCTAssertEqual(LabToolCopy.loopReadout(state.loop), LabToolCopy.loopInvalid)
        let texts = LabPanelModel(state: state).sections.flatMap(\.items).compactMap { item -> String? in
            if case .text(let id, let text, _) = item, id == "lab.loop.readout" { return text }; return nil
        }
        XCTAssertEqual(texts, [LabToolCopy.loopInvalid], "An invalid loop discloses why, even before a prediction")
        XCTAssertFalse(texts.contains { $0.contains("∮") })
    }

    func testResultSlotsRejectStaleGenerationsSelectionsAndSteps() {
        var slot = LabResultSlot<Int>()
        let selection = slot.selection
        XCTAssertTrue(slot.accept(1, id: LabSnapshotID(generation: 2, step: 5, selection: selection), generation: 2))
        XCTAssertFalse(slot.accept(2, id: LabSnapshotID(generation: 1, step: 6, selection: selection), generation: 2))
        XCTAssertFalse(slot.accept(3, id: LabSnapshotID(generation: 2, step: 4, selection: selection), generation: 2))
        slot.bumpSelection()
        XCTAssertNil(slot.value)
        XCTAssertFalse(slot.accept(4, id: LabSnapshotID(generation: 2, step: 7, selection: selection), generation: 2))
        XCTAssertTrue(slot.accept(nil, id: LabSnapshotID(generation: 2, step: 7, selection: slot.selection), generation: 2))
        XCTAssertTrue(slot.unavailable)
    }

    func testResetClearsResultsButKeepsToolChoices() {
        var state = SimulationState()
        state.selectMode(.experiment(.dyeStretching)); state.finishReset()
        state.setGridShown(true)
        XCTAssertTrue(state.selectGridCell(SIMD2(5, 2)))
        let assessment = MaterialGridMath.assess(nodes: (0..<MaterialLattice.nodeCount).map { id in
            let p = MaterialLattice.initialPosition(id: id) / 256; return SIMD4(p.x, p.y, 0, 0)
        }, cell: SIMD2(5, 2))
        XCTAssertFalse(state.acceptGrid(assessment, id: LabSnapshotID(generation: state.lab.snapshotGeneration &+ 1, step: 0,
                                                                     selection: state.shape.result.selection)), "Another generation is stale")
        XCTAssertTrue(state.acceptGrid(assessment, id: LabSnapshotID(generation: state.lab.snapshotGeneration, step: 0,
                                                                    selection: state.shape.result.selection)))
        XCTAssertNotNil(state.shape.result.value)
        XCTAssertEqual(assessment?.reliability, .reliable)
        XCTAssertEqual(assessment?.ratio ?? 0, 1, accuracy: 1e-6)
        state.beginReset()
        XCTAssertNil(state.shape.result.value)
        XCTAssertTrue(state.shape.showsGrid); XCTAssertEqual(state.shape.cell, SIMD2(5, 2))
    }

    func testStylesExistOnlyInTwoD() {
        var state = SimulationState()
        state.setStyle(.engraved)
        XCTAssertEqual(state.style, .engraved)
        XCTAssertEqual(DisplayStyle.allCases.map(\.title), ["Plain", "Ink", "Engraved"])
    }
}
