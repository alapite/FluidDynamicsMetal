import CoreGraphics
import XCTest
import simd

/// Visual-mathematics plan V1: geometry, the allocation seam, the capability table, one input owner and
/// release without reset. Pure state; the GPU side is checked by Tests/Integration/test_vision_workspace.py.
final class VisionWorkspaceTests: XCTestCase {
    func testPrescribedIsIndependentOfTeachingSteps() throws {
        var s = SimulationState()
        XCTAssertTrue(s.consumeStep())
        s.openPrescribed()
        XCTAssertEqual(s.labSession,.prescribed)
        XCTAssertFalse(s.acceptsInput)
        XCTAssertFalse(s.offersPhysical)
        XCTAssertFalse(s.offersProbe)
        XCTAssertEqual(LabPanelModel(state:s).sections.map(\.id),["vision.prescribed"])
        var run = PrescribedSession2D(field:.rotation)
        try run.advance(to:0.003)
        XCTAssertEqual(run.time,0.003)
        XCTAssertEqual(run.history.count,1)
        XCTAssertEqual(s.stepCount,1)
        run.reverse(); try run.advance()
        XCTAssertEqual(run.time,0)
        XCTAssertTrue(run.finished)
        XCTAssertEqual(MemoryLayout<SIMD4<Float>>.stride,16)
        XCTAssertThrowsError(try VelocityExpression("x/0"))
        let expression = try VelocityExpression("-x^2+cos(π)+y*t")
        XCTAssertEqual(try expression.evaluate([1,2],3),4,accuracy:1e-6)
        s.selectMode(.experiment(.advection))
        XCTAssertFalse(s.prescribed.shows)
    }
    func testPlaybackAndInkIdentity() {
        var s = SimulationState()
        s.setPlayback(4)
        s.releaseInks(true)
        let old = s.inkID
        for _ in 0..<3 { XCTAssertFalse(s.playbackTick()) }
        XCTAssertTrue(s.playbackTick()); XCTAssertTrue(s.consumeStep())
        s.releaseInks(true)
        XCTAssertEqual(s.inks.release,1)
        XCTAssertFalse(s.acceptInks(.init(a:1,b:1,shared:1),id:old))
        s.togglePause(); XCTAssertTrue(s.requestSingleStep())
        XCTAssertTrue(s.playbackTick()); XCTAssertTrue(s.consumeStep())
        XCTAssertEqual(s.stepCount,2)
        s.setExposure(100); XCTAssertEqual(s.inks.exposure,4)
        s.selectMode(.experiment(.advection))
        XCTAssertNil(s.inks.release); XCTAssertEqual(s.playback.divisor,1)
    }
    func testFieldSelectionRejectsStaleReadbackAndKeepsRanges() {
        var s = SimulationState()
        s.selectField(.pressure)
        s.adjustScience { $0.enabled = true; $0.scales[1] = ScientificScale(mode:1,extent:0.25) }
        let pressure = s.scienceID
        s.selectField(.velocity)
        s.publishScience(5,truncated:false,id:pressure)
        XCTAssertNil(s.science.peak)
        XCTAssertEqual(s.science.scales[s.scientificIndex].fixed,0)
        s.selectField(.pressure)
        XCTAssertEqual(s.science.scales[s.scientificIndex].fixed,0.25)
        s.setLoopShown(true); s.setContours(true,extent:2); s.setLoopShown(false)
        XCTAssertEqual(s.science.preset,2)
        XCTAssertFalse(s.science.enabled)
    }

    func testWUsesFullCurlAndNoIsotropicExpansion() {
        let a: Float = 0.125
        let rotation = ProbeStencil(left:.init(0,-a),right:.init(0,a),bottom:.init(a,0),top:.init(-a,0))
        XCTAssertEqual(rotation.okuboWeiss,-4*a*a)
        let saddle = ProbeStencil(left:.init(-a,0),right:.init(a,0),bottom:.init(0,a),top:.init(0,-a))
        XCTAssertEqual(saddle.okuboWeiss,4*a*a)
        XCTAssertFalse(PeriodicStream(psi:[0],error:0.021).validated)
        XCTAssertTrue(PeriodicStream(psi:[0],error:0.02).validated)
    }
    func testHistoryReservesInOrderAndCannotResurrectOverwrittenSteps() {
        var h = FlowHistory()
        h.configure(true)
        func reserve(_ step: Int, injected: Bool = false) -> FlowHistory.Entry? {
            h.reserve(generation: 3, step: step, grid: .init(64,128), injected: injected)
        }
        let a = reserve(1)!, b = reserve(2)!
        let v = FlowValues(energy: 1,enstrophy: 2,dye: 3,speed: 4,meanDivergence: 0,maxDivergence: 0,variance: 0.5)
        XCTAssertTrue(h.finish(b,v)); XCTAssertTrue(h.finish(a,nil))
        XCTAssertFalse(h.finish(a,v)); XCTAssertNil(reserve(2))
        h.setBaseline(step: 2)
        let c = reserve(3)!
        XCTAssertTrue(h.finish(c,v)); XCTAssertEqual(h.latest?.values?.uniformity,0)
        _ = reserve(4,injected: true)
        XCTAssertNil(h.baseline)
        for i in 5...2100 { _ = reserve(i) }
        XCTAssertEqual(h.entries.count,2048)
        XCTAssertEqual(h.entries.first?.id.step,53)
        XCTAssertFalse(h.finish(a,v))
        let last = h.latest!
        h.reset()
        XCTAssertFalse(h.finish(last,v))
        XCTAssertTrue(h.entries.isEmpty)
        let plot = LabPlotLayout(series: [LabPlotSeries(name:"test",values:[0,1,nil,4],coordinates:[0,1,2,10])])
        XCTAssertNil(plot.lines[0][0]); XCTAssertNil(plot.lines[0][2])
        XCTAssertEqual(plot.lines[0][1]!.x,0.1,accuracy:1e-8)
    }
    func testPolygonRejectsCrossingAndOutOfBoundsEdits() {
        var loop = PolygonLoop()
        loop.edit(.stroke([.init(10,10),.init(90,90),.init(90,10),.init(10,90)]), in: .lesson)
        XCTAssertNotNil(loop.message)
        XCTAssertTrue(loop.points.isEmpty)
        loop.edit(.rectangle, in: .lesson)
        let original = loop.points
        loop.edit(.move(.init(-200,0)), in: .lesson)
        XCTAssertEqual(loop.points,original)
        loop.edit(.scale(0.5), in: .lesson)
        XCTAssertEqual(loop.area, 51.2*51.2, accuracy: 0.01)
        loop.edit(.undo, in: .lesson)
        XCTAssertFalse(loop.closed)
        loop.edit(.clear, in: .lesson)
        loop.edit(.stroke([.init(20,20),.init(30,20.2),.init(40,20)]), in: .lesson)
        XCTAssertEqual(loop.points.count,2)
        loop.edit(.close, in: .lesson)
        XCTAssertFalse(loop.closed)
    }
    func testStreakOwnsIndependentVisibilityAndRelease() {
        var state = SimulationState()
        state.setStreakShown(true)
        XCTAssertTrue(state.showsPaths)
        XCTAssertFalse(state.paths.showsTrail)
        XCTAssertEqual(state.paths.streakStart, 0)
        state.setTrailShown(true)
        state.setStreakShown(false)
        XCTAssertTrue(state.showsPaths)
        state.setStreakShown(false, failed: true)
        XCTAssertTrue(state.paths.showsTrail)
    }
    private let shapes = [GridGeometry2D(width: 256, height: 256)!, GridGeometry2D(width: 320, height: 180)!,
                          GridGeometry2D(width: 181, height: 319)!]

    // MARK: 1.1 Geometry

    func testGeometryRoundTripsFirstLastAndCentralCellsAtEveryDisplayScale() {
        for g in shapes {
            for scale in [1.0, 2.0, 3.0] {
                // Free Play: the grid is the view in points, the viewport the whole drawable.
                let bounds = CGSize(width: g.width, height: g.height)
                let drawable = CGSize(width: Double(g.width) * scale, height: Double(g.height) * scale)
                let viewport = LabViewport(x: 0, y: 0, width: drawable.width, height: drawable.height)
                let last = SIMD2<Int32>(Int32(g.width - 1), Int32(g.height - 1))
                for cell in [SIMD2<Int32>(0, 0), last, SIMD2(Int32(g.width / 2), Int32(g.height / 2)), SIMD2(0, last.y), SIMD2(last.x, 0)] {
                    let centre = g.cellCentre(cell)
                    let view = g.viewPoint(gridPoint: centre, boundsSize: bounds, drawableSize: drawable, viewport: viewport)!
                    XCTAssertEqual(g.cell(viewPointYDown: view, boundsSize: bounds, drawableSize: drawable, viewport: viewport), cell,
                                   "\(g) ×\(scale) cell \(cell)")
                    let back = g.gridPoint(viewPointYDown: view, boundsSize: bounds, drawableSize: drawable, viewport: viewport)!
                    XCTAssertEqual(back.x, centre.x, accuracy: 1e-3); XCTAssertEqual(back.y, centre.y, accuracy: 1e-3)
                    let n = g.normalizedCentre(of: cell)
                    XCTAssertEqual(n.x, (Float(cell.x) + 0.5) / Float(g.width), accuracy: 1e-7, "x is normalized by the width")
                    XCTAssertEqual(n.y, (Float(cell.y) + 0.5) / Float(g.height), accuracy: 1e-7, "y is normalized by the height")
                    XCTAssertEqual(LabProbeGeometry.normalizedCentre(of: cell, grid: g.grid), n)
                    XCTAssertEqual(g.cell(containing: g.gridPoint(normalized: n)), cell)
                }
                // The exact upper edge clamps to the last valid index; beyond it is outside.
                let corner = CGPoint(x: bounds.width, y: bounds.height)
                XCTAssertEqual(g.cell(viewPointYDown: corner, boundsSize: bounds, drawableSize: drawable, viewport: viewport), last)
                XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: bounds.width + 0.5, y: 1), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
                XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: -0.01, y: 1), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
                XCTAssertEqual(g.cell(containing: g.size), last)
                XCTAssertNil(g.cell(containing: g.size + SIMD2(0.01, 0)))
            }
            // y is flipped exactly once.
            let p = SIMD2<Double>(3.25, 7.5)
            XCTAssertEqual(g.math(p), SIMD2(3.25, Double(g.height) - 7.5))
            XCTAssertEqual(g.gridPoint(math: g.math(p)), p)
            XCTAssertEqual(LabGridGeometry.math(p, gridHeight: Double(g.height)), g.math(p))
        }
    }

    func testGeometryRejectsLetterboxAndHandlesTinyAndInvalidGrids() {
        // A lesson's square viewport centred in a wide view at 2×: both side bands are letterbox.
        let g = GridGeometry2D.lesson
        let bounds = CGSize(width: 700, height: 300), drawable = CGSize(width: 1400, height: 600)
        let viewport = LabViewport(x: 400, y: 0, width: 600, height: 600)
        XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: 199, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
        XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: 501, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
        XCTAssertNil(g.gridPoint(viewPointYDown: CGPoint(x: 199, y: 150), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
        XCTAssertEqual(g.cell(viewPointYDown: CGPoint(x: 500, y: 300), boundsSize: bounds, drawableSize: drawable, viewport: viewport), SIMD2(255, 255))
        XCTAssertEqual(g.cell(viewPointYDown: CGPoint(x: 200, y: 0), boundsSize: bounds, drawableSize: drawable, viewport: viewport), SIMD2(0, 0))
        XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: 300, y: 100), boundsSize: .zero, drawableSize: drawable, viewport: viewport))
        XCTAssertNil(g.cell(viewPointYDown: CGPoint(x: CGFloat.nan, y: 100), boundsSize: bounds, drawableSize: drawable, viewport: viewport))
        // Tiny and invalid dimensions.
        XCTAssertNil(GridGeometry2D(width: 0, height: 4)); XCTAssertNil(GridGeometry2D(width: 3, height: -1))
        for (w, h) in [(1, 1), (1, 3), (2, 2)] {
            let tiny = GridGeometry2D(width: w, height: h)!
            let b = CGSize(width: w, height: h), d = CGSize(width: 2 * w, height: 2 * h)
            let v = LabViewport(x: 0, y: 0, width: d.width, height: d.height)
            XCTAssertEqual(tiny.cell(viewPointYDown: .zero, boundsSize: b, drawableSize: d, viewport: v), SIMD2(0, 0))
            XCTAssertEqual(tiny.cell(viewPointYDown: CGPoint(x: b.width, y: b.height), boundsSize: b, drawableSize: d, viewport: v),
                           SIMD2(Int32(w - 1), Int32(h - 1)))
            for tool in CanvasTool.allCases {
                XCTAssertNotNil(CanvasToolCapabilities.marginReason(tool, grid: tiny), "\(tool) is disabled on \(tiny)")
            }
        }
    }

    func testCirclesAreCircularInCellSpaceAndRespectMargins() {
        // Free Play draws one view point per cell on both axes, so a radius in cells is the same on both axes.
        for g in shapes {
            let viewportPoints = g.sizeDouble   // view bounds in points
            XCTAssertEqual(viewportPoints.x / Double(g.width), viewportPoints.y / Double(g.height))
            let circle = LoopCircle.centred(in: g)
            XCTAssertEqual(circle.centre, g.centre)
            XCTAssertEqual(circle.radius, (30 * Float(g.shorterSide) / 256).rounded())
            XCTAssertTrue(circle.isValid(in: g))
            // Distances are in cells: the margin test uses the same radius on both axes.
            let r = circle.radius
            XCTAssertTrue(LoopCircle(centre: SIMD2(r + 2, r + 2), radius: r).isValid(in: g))
            XCTAssertFalse(LoopCircle(centre: SIMD2(r + 1.9, Float(g.height) / 2), radius: r).isValid(in: g))
            XCTAssertFalse(LoopCircle(centre: SIMD2(Float(g.width) / 2, Float(g.height) - r - 1.9), radius: r).isValid(in: g))
            XCTAssertFalse(LoopCircle(centre: g.centre, radius: LoopCircle.minimumRadius - 0.5).isValid(in: g))
        }
        // A loop that fits the lesson grid can fall outside a short Free Play grid.
        let wide = GridGeometry2D(width: 320, height: 180)!
        XCTAssertTrue(LoopPreset.bothCores.circle.isValid(in: .lesson))
        XCTAssertFalse(LoopCircle(centre: SIMD2(160, 128), radius: 64).isValid(in: wide))
    }

    func testMaterialLatticeKeepsLessonExtentAndScalesToHalfTheShorterSideInFreePlay() {
        XCTAssertEqual(MaterialLatticeLayout.centred(in: .lesson), .lesson)
        XCTAssertEqual(MaterialLatticeLayout.lesson.origin, SIMD2(repeating: 64))
        XCTAssertEqual(MaterialLatticeLayout.lesson.span, 128)
        for id in [0, 7, MaterialLattice.nodeCount - 1] {
            XCTAssertEqual(MaterialLatticeLayout.lesson.initialPosition(id: id), MaterialLattice.initialPosition(id: id))
        }
        let wide = MaterialLatticeLayout.centred(in: GridGeometry2D(width: 320, height: 180)!)
        XCTAssertEqual(wide.span, 90); XCTAssertEqual(wide.origin, SIMD2(115, 45)); XCTAssertEqual(wide.cellSize, 11.25)
        XCTAssertEqual(wide.initialPosition(id: MaterialLattice.nodeCount - 1), SIMD2(205, 135))
        let tall = MaterialLatticeLayout.centred(in: GridGeometry2D(width: 181, height: 319)!)
        XCTAssertEqual(tall.span, 90.5); XCTAssertEqual(tall.origin, SIMD2(45.25, 114.25))
        // Areas are in cells² on both axes: an undeformed Free Play cell measures its own starting area.
        let g = GridGeometry2D(width: 320, height: 180)!
        let nodes = (0..<MaterialLattice.nodeCount).map { id -> MaterialNode in
            let p = g.normalized(wide.initialPosition(id: id)); return MaterialNode(p.x, p.y, 0, 0)
        }
        let assessment = MaterialGridMath.assess(nodes: nodes, cell: MaterialLattice.defaultCell, geometry: g, layout: wide)!
        XCTAssertEqual(assessment.initialArea, 11.25 * 11.25, accuracy: 1e-9)
        XCTAssertEqual(assessment.ratio, 1, accuracy: 1e-5)
        XCTAssertEqual(MaterialLattice.defaultCell, SIMD2(3, 3))
        XCTAssertEqual(MaterialGridMath.cell(containing: wide.initialPosition(id: MaterialLattice.id(column: 3 * MaterialLattice.subdivisions + 4, row: 3 * MaterialLattice.subdivisions + 4)) + 0.5,
                                             nodes: nodes, geometry: g), MaterialLattice.defaultCell)
    }

    func testMaterialGridAndSeedLayoutsMatchTheShaderABI() {
        XCTAssertTrue(MaterialGridLayoutCheck.matches)
        XCTAssertEqual(MemoryLayout<MaterialGridParams>.stride, 24)
        XCTAssertEqual(MemoryLayout<MaterialGridDraw>.stride, 40)
    }

    func testFreePlaySeedIsPlacedPerAxisAndNeedsOneCellOfMargin() {
        let g = GridGeometry2D(width: 320, height: 180)!
        XCTAssertEqual(PathLab.defaultSeed(for: nil, geometry: g), SIMD2(160, 54))
        XCTAssertEqual(PathLab.defaultSeed(for: nil), SIMD2(128, 76.8), "the 256² Free Play seed is unchanged")
        XCTAssertEqual(PathLab.defaultSeed(for: .interactingVortices, geometry: g), SIMD2(89.6, 102.4), "lesson seeds are fixed")
        XCTAssertTrue(PathLab.isValidSeed(SIMD2(319, 179), geometry: g))
        XCTAssertFalse(PathLab.isValidSeed(SIMD2(319.5, 100), geometry: g))
        XCTAssertFalse(PathLab.isValidSeed(SIMD2(200, 179.5), geometry: g))
        XCTAssertTrue(PathLab.isValidSeed(SIMD2(250, 100), geometry: g), "x beyond the old 256 bound is valid on a wide grid")
    }

    // MARK: 1.1 Allocation seam

    @MainActor func testAllocationPolicyIsOneShotAndMatchesOnlyItsResource() {
        let policy = VisionAllocationPolicy()
        for resource in VisionResourceID.allCases { XCTAssertTrue(policy.allow(resource), "default allows \(resource)") }
        policy.failNextAllocationForTesting(.materialGrid)
        for resource in VisionResourceID.allCases where resource != .materialGrid {
            XCTAssertTrue(policy.allow(resource), "a nonmatching \(resource) neither fails nor consumes the refusal")
        }
        XCTAssertEqual(policy.armedRefusal, .materialGrid)
        XCTAssertFalse(policy.allow(.materialGrid))
        XCTAssertNil(policy.armedRefusal)
        XCTAssertTrue(policy.allow(.materialGrid), "one-shot")
        // Separate sessions do not share a refusal.
        let other = VisionAllocationPolicy()
        policy.failNextAllocationForTesting(.seedTracer)
        XCTAssertTrue(other.allow(.seedTracer))
        XCTAssertFalse(policy.allow(.seedTracer))
        // The existing comparison hook keeps its own flag.
        XCTAssertFalse(ComparisonSession.failNextAllocationForTesting)
    }

    func testAllocationFailureHidesOnlyThatToolKeepsTheStepAndCanRetry() {
        var state = SimulationState()
        state.setWorkspaceView(.investigate)
        state.togglePause()
        XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep())
        state.setGridShown(true)
        state.failTool(.grid, reason: "Unavailable: test")
        XCTAssertFalse(state.showsGrid)
        XCTAssertEqual(state.unavailableReason(.grid), "Unavailable: test")
        XCTAssertEqual(state.stepCount, 1, "the step is unchanged")
        XCTAssertTrue(LabPanelModel(state: state).sections.flatMap(\.items).map(\.id).contains("lab.grid.unavailable"))
        state.setGridShown(true)
        XCTAssertTrue(state.showsGrid, "retry succeeds")
        XCTAssertNil(state.unavailableReason(.grid))
    }

    // MARK: 1.2 Capability table and one input owner

    func testCapabilityTableOffersEveryCanvasToolInFreePlayAndEveryLegacyLesson() {
        let modes: [SimulationMode] = [.freePlay] + ExperimentID.allCases.map { .experiment($0) }
        for mode in modes {
            var state = SimulationState(); state.selectMode(mode); state.finishReset()
            XCTAssertEqual(state.labSession, .legacy2D)
            for tool in CanvasTool.allCases { XCTAssertTrue(state.supports(tool), "\(mode) supports \(tool)") }
            XCTAssertTrue(state.offersGrid && state.offersPaths && state.offersLoop && state.offersProbe)
            state.setGridShown(true); state.setStreamlineShown(true); state.setLoopShown(true); state.setInspecting(true)
            XCTAssertTrue(state.showsGrid && state.showsPaths && state.showsLoop && state.showsProbe, "\(mode) shows all four together")
        }
        for session in [LabSession.comparison, .physical, .volume3D] {
            for tool in CanvasTool.allCases { XCTAssertFalse(CanvasToolCapabilities.supports(tool, in: session)) }
        }
        var threeD = SimulationState(); threeD.selectMode(.dyeAdvection3D)
        XCTAssertEqual(threeD.labSession, .volume3D)
        threeD.setGridShown(true); threeD.setInspecting(true)
        XCTAssertFalse(threeD.showsGrid); XCTAssertFalse(threeD.lab.isInspecting)
        // Physical experiments replace the canvas; closing restores the same layers.
        var free = SimulationState()
        free.setGridShown(true); free.setLoopShown(true)
        free.setPhysicalShown(true)
        XCTAssertEqual(free.labSession, .physical); XCTAssertFalse(free.showsGrid); XCTAssertEqual(free.inputOwner, .brush)
        free.setPhysicalShown(false)
        XCTAssertTrue(free.showsGrid); XCTAssertTrue(free.showsLoop)
        // Comparison offers no canvas tool.
        var lesson = SimulationState(); lesson.selectMode(.experiment(.dyeStretching)); lesson.finishReset()
        lesson.setGridShown(true)
        lesson.setComparisonShown(true)
        XCTAssertEqual(lesson.labSession, .comparison); XCTAssertFalse(lesson.offersGrid); XCTAssertFalse(lesson.showsGrid)
    }

    func testLessonPredictionsAndPresetsOnlyWhereMeaningful() {
        var free = SimulationState()
        free.setWorkspaceView(.investigate)
        free.setLoopShown(true)
        let ids = LabPanelModel(state: free).sections.flatMap(\.items).map(\.id)
        XCTAssertFalse(ids.contains("lab.loop.preset")); XCTAssertFalse(ids.contains("lab.loop.predict"))
        XCTAssertTrue(ids.contains("lab.loop.readout"), "Free Play shows its reading immediately")
        free.predictLoop(.nearZero); XCTAssertNil(free.loop.prediction)
        let circle = free.loop.circle
        free.applyLoopPreset(.bothCores); XCTAssertEqual(free.loop.circle, circle, "no lesson presets in Free Play")
        free.setGridShown(true); free.setStreamlineShown(true)
        let all = LabPanelModel(state: free).sections.flatMap(\.items).map(\.id)
        XCTAssertFalse(all.contains("lab.grid.predict")); XCTAssertTrue(all.contains("lab.grid.readout"))
        XCTAssertFalse(all.contains("lab.paths.predict")); XCTAssertTrue(all.contains("lab.paths.readout"))
        var vortices = SimulationState(); vortices.selectMode(.experiment(.interactingVortices)); vortices.finishReset()
        vortices.setLoopShown(true)
        let lessonIDs = LabPanelModel(state: vortices).sections.flatMap(\.items).map(\.id)
        XCTAssertTrue(lessonIDs.contains("lab.loop.preset")); XCTAssertTrue(lessonIDs.contains("lab.loop.predict"))
        XCTAssertFalse(lessonIDs.contains("lab.loop.readout"), "the lesson still asks for a prediction first")
        var advection = SimulationState(); advection.selectMode(.experiment(.advection)); advection.finishReset()
        advection.setGridShown(true); advection.predictShape(.same)
        XCTAssertNil(advection.shape.prediction, "the area prediction belongs to the stretching lesson")
    }

    private func reading(_ state: SimulationState, cell: SIMD2<Int32>) -> ProbeOutcome {
        let id = state.lab.snapshotID(step: state.stepCount)
        return .reading(ProbeReading(id: id, cell: cell, velocity: SIMD2(0.5, 0), curl: -0.1,
                                     stencil: ProbeStencil(left: .zero, right: .zero, bottom: .zero, top: .zero)),
                        ProbeStatistics(id: id, speedMaximum: 1, curlExtent: 0.13))
    }

    func testOneInputOwnerWithIndependentVisibility() {
        var state = SimulationState()
        XCTAssertEqual(state.inputOwner, .brush); XCTAssertTrue(state.acceptsInput)
        XCTAssertNil(LabPanelModel(state: state).sections.first { $0.id == "vision.input" }, "uncluttered default")
        state.setInspecting(true)
        XCTAssertEqual(state.inputOwner, .probe); XCTAssertTrue(state.probeOwnsInput); XCTAssertFalse(state.acceptsInput)
        // Pause, then pin a core reading at this step and compare a second cell.
        state.togglePause()
        XCTAssertTrue(state.selectProbeCell(SIMD2(40, 40), grid: state.grid.grid))
        XCTAssertTrue(state.acceptProbe(reading(state, cell: SIMD2(40, 40))))
        XCTAssertTrue(state.pinProbe()); XCTAssertNotNil(state.lab.pinned)
        XCTAssertTrue(state.selectProbeCell(SIMD2(60, 40), grid: state.grid.grid))
        // Showing a layer does not take input.
        state.setGridShown(true)
        XCTAssertEqual(state.inputOwner, .probe)
        state.setSelectingCell(true)
        XCTAssertEqual(state.inputOwner, .gridCell); XCTAssertTrue(state.shape.selectingCell)
        XCTAssertTrue(state.lab.isInspecting, "the probe stays visible")
        XCTAssertEqual(state.lab.selection, SIMD2(60, 40))
        state.setStreamlineShown(true); state.setPlacingSeed(true)
        XCTAssertEqual(state.inputOwner, .seed); XCTAssertTrue(state.paths.placingSeed); XCTAssertFalse(state.shape.selectingCell)
        // The loop still takes over from Inspect as the active editor, but the pinned reading stays at the same step.
        state.setLoopShown(true)
        XCTAssertEqual(state.inputOwner, .loop); XCTAssertFalse(state.probeOwnsInput); XCTAssertFalse(state.paths.placingSeed)
        XCTAssertNotNil(state.lab.pinned, "a pinned reading stays visible at the same step")
        XCTAssertEqual(state.lab.pinned?.id.step, state.stepCount)
        XCTAssertTrue(state.showsGrid && state.showsPaths && state.showsLoop && state.showsProbe)
        XCTAssertEqual(state.availableInputOwners, [.brush, .probe, .gridCell, .seed, .loop])
        let input = LabPanelModel(state: state).sections.first { $0.id == "vision.input" }
        XCTAssertNotNil(input)
        XCTAssertTrue(input!.items.contains(.choice(id: "vision.input.owner", label: "Canvas input",
                                                    titles: ["Brush", "Probe", "Grid cell", "Seed", "Loop"], selected: 4, compact: true)))
        // Return to brush: overlays stay, input goes to the brush.
        state.setInputOwner(.brush)
        XCTAssertFalse(state.canvasToolActive)
        XCTAssertTrue(state.showsGrid && state.showsPaths && state.showsLoop && state.showsProbe)
        // Hiding the owning tool returns input to the brush; an owner whose tool is hidden is refused.
        state.setInputOwner(.gridCell); state.setGridShown(false)
        XCTAssertEqual(state.inputOwner, .brush)
        state.setInputOwner(.gridCell)
        XCTAssertEqual(state.inputOwner, .brush)
        state.setInspecting(false)
        XCTAssertFalse(state.lab.isInspecting); XCTAssertNil(state.lab.pinned)
        // A mode change starts from the brush.
        state.setInputOwner(.loop); state.selectMode(.experiment(.advection))
        XCTAssertEqual(state.inputOwner, .brush)
    }

    // MARK: 1.4 Navigation

    func testThreeReversibleViewsChangeOnlyThePanels() {
        var state = SimulationState()
        XCTAssertEqual(state.workspaceView, .explore, "Free Play opens uncluttered")
        state.setGridShown(true); state.setLoopShown(true); state.togglePause()
        let scene = (state.stepCount, state.field, state.showsGrid, state.showsLoop, state.inputOwner, state.loop.circle)
        func ids() -> [String] { LabPanelModel(state: state).sections.map(\.id) }
        XCTAssertEqual(ids(), ["vision.input", "lab.physical", "lab.style"])
        state.setWorkspaceView(.learn)
        XCTAssertEqual(ids(), ["vision.input", "vision.learn"])
        state.setWorkspaceView(.investigate)
        XCTAssertEqual(ids(), ["vision.input", "lab.grid", "lab.paths", "lab.loop", "vision.history", "lab.physical", "lab.style"])
        state.setPanelsHidden(true)
        XCTAssertEqual(ids(), [], "Hide panels hides every instrument panel")
        state.setPanelsHidden(false); state.setWorkspaceView(.explore)
        XCTAssertTrue(scene == (state.stepCount, state.field, state.showsGrid, state.showsLoop, state.inputOwner, state.loop.circle),
                      "views never change the scene")
        // Lessons keep every panel they had by default; Learn shows the lesson's own question.
        for lesson in ExperimentID.allCases {
            var l = SimulationState(); l.selectMode(.experiment(lesson)); l.finishReset()
            XCTAssertEqual(l.workspaceView, .investigate)
            l.setWorkspaceView(.learn)
            XCTAssertEqual(LabPanelModel(state: l).sections.map(\.id), [LabPanelModel.lessonQuestionSection(lesson)])
        }
        var threeD = SimulationState(); threeD.selectMode(.dyeAdvection3D)
        threeD.setWorkspaceView(.learn); XCTAssertEqual(threeD.workspaceView, .investigate, "3D keeps its own panel")
    }

    func testLearnAsksForAPredictionBeforeRevealingTheSameStepAnswer() {
        var state = SimulationState()
        state.setWorkspaceView(.learn)
        func items() -> [LabPanelItem] { LabPanelModel(state: state).sections.flatMap(\.items) }
        XCTAssertFalse(items().map(\.id).contains("vision.learn.progress"), "no guidance before a prediction")
        state.predictLearn(.core)
        XCTAssertTrue(items().map(\.id).contains("vision.learn.progress"))
        state.togglePause(); state.setInspecting(true)
        XCTAssertTrue(state.selectProbeCell(SIMD2(40, 40), grid: state.grid.grid))
        XCTAssertTrue(state.acceptProbe(reading(state, cell: SIMD2(40, 40))))
        XCTAssertTrue(state.pinProbe())
        XCTAssertTrue(state.selectProbeCell(SIMD2(50, 40), grid: state.grid.grid))
        let id = state.lab.snapshotID(step: state.stepCount)
        XCTAssertTrue(state.acceptProbe(.reading(ProbeReading(id: id, cell: SIMD2(50, 40), velocity: SIMD2(1, 0), curl: 0.02,
                                                              stencil: nil), ProbeStatistics(id: id, speedMaximum: 1, curlExtent: 0.13))))
        let answer = items().compactMap { item -> String? in if case let .text("vision.learn.answer", text, _) = item { return text }; return nil }
        XCTAssertEqual(answer.count, 1)
        XCTAssertTrue(answer[0].contains("|ω| = 0.100 per step") && answer[0].contains("as you predicted"), answer[0])
        XCTAssertTrue(items().map(\.id).contains("vision.learn.why"))
    }

    // MARK: 1.3 Release without reset

    func testGridResizeRestartsToolsWithANoticeAndDisplayOnlyChangesNothing() {
        var state = SimulationState()
        state.adoptGrid(GridGeometry2D(width: 320, height: 180)!)
        XCTAssertNil(state.toolNotice, "adopting a grid at reset is silent")
        XCTAssertEqual(state.paths.seed, SIMD2(160, 54))
        XCTAssertEqual(state.loop.circle, LoopCircle.centred(in: GridGeometry2D(width: 320, height: 180)!))
        state.setGridShown(true); state.setLoopShown(true)
        state.togglePause()
        for _ in 0..<3 { XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep()) }
        state.noteGridReleased(step: 2, layout: .centred(in: state.grid))
        let generation = state.lab.snapshotGeneration
        XCTAssertFalse(state.gridDidChange(GridGeometry2D(width: 320, height: 180)!), "display-only change")
        XCTAssertNil(state.toolNotice); XCTAssertEqual(state.lab.snapshotGeneration, generation)
        XCTAssertTrue(state.gridDidChange(GridGeometry2D(width: 400, height: 300)!))
        XCTAssertEqual(state.stepCount, 3, "the step is kept")
        XCTAssertTrue(state.toolNotice?.hasPrefix("Grid resized to 400×300 cells at step 3") == true)
        XCTAssertGreaterThan(state.lab.snapshotGeneration, generation, "older readings are obsolete")
        XCTAssertEqual(state.paths.seed, SIMD2(200, 90))
        XCTAssertEqual(state.loop.circle.centre, SIMD2(200, 150))
        XCTAssertTrue(state.showsGrid && state.showsLoop)
        XCTAssertTrue(LabPanelModel(state: state).sections.flatMap(\.items).map(\.id).contains("vision.input.notice"))
        // Shrinking below a tool's stencil margin hides it and says why.
        state.gridDidChange(GridGeometry2D(width: 20, height: 300)!)
        XCTAssertFalse(state.showsGrid); XCTAssertTrue(state.showsLoop)
        XCTAssertNotNil(state.unavailableReason(.grid))
        state.setGridShown(true); XCTAssertFalse(state.showsGrid)
        // Reset clears the notice, samples, pins and the release record.
        state.beginReset(); state.finishReset()
        XCTAssertNil(state.toolNotice); XCTAssertEqual(state.shape.releaseStep, 0); XCTAssertEqual(state.stepCount, 0)
    }

    func testReleaseRecordsStepAndStartingArea() {
        var state = SimulationState()
        state.adoptGrid(GridGeometry2D(width: 320, height: 180)!)
        state.noteGridReleased(step: 42, layout: .centred(in: state.grid))
        XCTAssertEqual(state.shape.releaseStep, 42)
        XCTAssertEqual(state.shape.initialCellArea, 11.25 * 11.25, accuracy: 1e-9)
        XCTAssertTrue(LabToolCopy.gridReleased(state.shape, layoutCells: true).hasPrefix("Released at step 42"))
    }

    func testFreePlayCountsAcceptedStepsWithoutTheLessonLimit() {
        var state = SimulationState()
        XCTAssertNil(state.mode.lessonStepLimit)
        state.togglePause()
        for _ in 0..<(SimulationState.lessonSteps + 5) { XCTAssertTrue(state.requestSingleStep()); XCTAssertTrue(state.consumeStep()) }
        XCTAssertEqual(state.stepCount, SimulationState.lessonSteps + 5)
        XCTAssertFalse(state.complete)
        var lesson = SimulationState(); lesson.selectMode(.experiment(.advection)); lesson.finishReset()
        XCTAssertEqual(lesson.mode.lessonStepLimit, SimulationState.lessonSteps)
    }

    // MARK: V10 — sessions over Free Play

    func testTransportDescribesTheSessionOnScreen() {
        var state = SimulationState(); state.finishReset(); state.togglePause()
        XCTAssertTrue(state.transportPaused && state.transportCanStep && state.transportResetsFluid)
        state.setPhysicalShown(true)
        XCTAssertTrue(state.transportPaused && state.transportCanStep, "An idle experiment can run or step")
        XCTAssertFalse(state.transportResetsFluid, "Restart must not promise to empty the hidden fluid")
        state.setPhysicalRunning(true)
        XCTAssertFalse(state.transportPaused || state.transportCanStep)
        XCTAssertTrue(state.userPaused, "Free Play stays paused underneath")
        var end = PhysicalSample(); end.finished = true
        XCTAssertTrue(state.acceptPhysical(end, generation: state.physical.generation))
        XCTAssertTrue(state.transportFinished && state.transportPaused && !state.transportCanStep)
        state.setPhysicalShown(false)
        XCTAssertTrue(state.transportPaused && state.transportCanStep && !state.transportFinished && state.transportResetsFluid)
    }

    func testPhysicalGenerationsNeverRepeatAcrossReopening() {
        var state = SimulationState(); state.finishReset()
        var seen = Set<UInt64>()
        for _ in 0..<5 {
            state.setPhysicalShown(true)
            XCTAssertTrue(seen.insert(state.physical.generation).inserted, "A reopened experiment reused a generation")
            state.setPhysicalShown(false)
            XCTAssertFalse(state.acceptPhysical(PhysicalSample(), generation: state.physical.generation), "A closed experiment accepts nothing")
        }
        state.setPhysicalShown(true); let old = state.physical.generation
        state.selectMode(.experiment(.advection)); state.finishReset()
        state.selectMode(.freePlay); state.finishReset(); state.setPhysicalShown(true)
        XCTAssertGreaterThan(state.physical.generation, old)
    }

    func testResizeUnderAPhysicalExperimentStillExplainsTheTools() {
        var state = SimulationState(); state.finishReset()
        state.adoptGrid(GridGeometry2D(width: 320, height: 180)!)
        state.setGridShown(true); state.setPhysicalShown(true)
        XCTAssertFalse(state.showsGrid)
        XCTAssertTrue(state.gridDidChange(GridGeometry2D(width: 180, height: 320)!))
        state.setPhysicalShown(false)
        XCTAssertTrue(state.showsGrid && state.toolNotice?.hasPrefix("Grid resized to") == true)
    }
}
