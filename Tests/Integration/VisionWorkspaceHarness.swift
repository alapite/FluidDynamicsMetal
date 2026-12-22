import CryptoKit
import Foundation
import MetalKit
import simd

/// Visual-mathematics plan V1: the same fluid under every compatible tool.
///
/// Modes (usage: vision-workspace <metallib> <mode>):
///   journey     The first-delivery journey in Free Play, landscape and portrait: stir a vortex, pause, compare local
///               spin at two cells, measure circulation, release a grid, then advance exactly one step. Run twice, with
///               and without the tools; the fluid must match bitwise and change only at the Step.
///   invariant   Observation invariant: every lesson and scripted Free Play with tools off and on (including rapid probe
///               selection, pause, reset and mode exit) compared at steps 0, 1, 100 and 600.
///   freeplay    1,000 Free Play steps with tools off and on; tracers keep advancing past the 600-step lesson limit.
///   resize      A real grid resize keeps the fluid and step, reseeds the tools with a notice; a display-only resize
///               changes nothing; landscape ↔ portrait.
///   allocation  One simulated allocation failure per new resource owner: message, unchanged fluid and step, retry.
///   cycles      20 enter/exit cycles of every tool: no sustained allocation growth after draining.
///   timing      Same-candidate GPU cost per step with the tools off and on (run without Metal validation).
///
/// Every mode prints one `VISION-METRICS <json>` line.
@main
@MainActor
struct VisionWorkspaceHarness {
    static func main() throws {
        try runLabHarness(["journey": { try ($0 as! WorkspaceCheck).journey() },
                           "invariant": { try ($0 as! WorkspaceCheck).invariant() },
                           "freeplay": { try ($0 as! WorkspaceCheck).freePlayThousand() },
                           "resize": { try ($0 as! WorkspaceCheck).resize() },
                           "allocation": { try ($0 as! WorkspaceCheck).allocation() },
                           "cycles": { try ($0 as! WorkspaceCheck).cycles() },
                           "timing": { try ($0 as! WorkspaceCheck).timing() }],
                          make: { WorkspaceCheck(device: $0, library: $1) })
    }
}

@MainActor
final class WorkspaceCheck: LabCheck {
    private var metrics: [String: Any] = [:]
    func record(_ key: String, _ value: Any) { metrics[key] = value }
    func emit() {
        let data = try! JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        print("VISION-METRICS " + String(decoding: data, as: UTF8.self))
    }
    func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined() }

    // MARK: state

    /// Solver state common to every candidate path: compared bitwise between tools off and on.
    func common(_ renderer: Renderer) -> [String: String] {
        drainGPU()
        let s = renderer.simulation!
        var out: [String: String] = [:]
        for (name, texture) in [("velocity", s.velocity.ping!), ("dye", s.density.ping!), ("pressure", s.pressure.ping!), ("curl", s.finalCurl.ping!)] {
            out[name] = sha(read(texture).withUnsafeBytes { Array($0) })
        }
        out["particles"] = sha(readBuffer(s.particles.positions, as: UInt8.self, count: s.particles.positions.length))
        out["particleHistory"] = sha(readBuffer(s.particles.history, as: UInt8.self, count: s.particles.history.length))
        return out
    }
    /// Tracer buffers that exist (lesson tracers exist with tools off too and must match; Free Play's are tool-owned).
    func tracers(_ renderer: Renderer) -> [String: String] {
        drainGPU()
        let s = renderer.simulation!
        var out: [String: String] = [:]
        if let tracer = s.seedTracer {
            out["seedTracer"] = sha(readBuffer(tracer.state, as: UInt8.self, count: tracer.state.length)
                                    + readBuffer(tracer.history, as: UInt8.self, count: tracer.history.length))
        }
        if let grid = s.materialGrid { out["materialGrid"] = sha(nodeBytes(grid)) }
        return out
    }
    func nodeBytes(_ grid: MaterialGrid) -> [UInt8] { readBuffer(grid.nodes, as: UInt8.self, count: grid.nodes.length) }
    func nodes(_ grid: MaterialGrid) -> [MaterialNode] { readBuffer(grid.nodes, as: MaterialNode.self, count: MaterialLattice.nodeCount) }

    func freePlay(_ width: Int, _ height: Int) -> (Renderer, MTKView) {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: width, height: height), device: device)
        let renderer = Renderer(metalView: view, metal: metal)
        require(renderer.state.mode == .freePlay && renderer.simulation?.width == width && renderer.simulation?.height == height,
                "Free Play grid must equal the view bounds in points")
        return (renderer, view)
    }
    /// The scripted stroke (same as the V0 driver): a 60-step circular drag around the centre, then free evolution.
    func stroke(_ renderer: Renderer, _ view: MTKView, step: Int) {
        let size = SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))
        if step < 60 {
            let angle = Float(step) * 0.15
            renderer.updateMouseInteraction(position: size / 2 + 0.25 * min(size.x, size.y) * SIMD2(cos(angle), sin(angle)), in: view)
        } else if step == 60 {
            renderer.updateMouseInteraction(position: nil, in: view)
        }
    }
    func advanceFreePlay(_ renderer: Renderer, _ view: MTKView, to target: Int, body: ((Int) -> Void)? = nil) {
        require(renderer.state.shouldAdvance, "Free Play must be running to advance by drawing")
        while renderer.state.stepCount < target {
            let before = renderer.state.stepCount
            body?(before)
            stroke(renderer, view, step: before)
            renderer.draw(in: view)
            require(renderer.state.stepCount == before + 1, "Free Play draw must accept exactly one step")
        }
        drainGPU()
    }
    /// Cell of largest |final curl| at least 16 cells from every edge (room for a radius-12 loop).
    func strongestCurlCell(_ renderer: Renderer) -> SIMD2<Int32> {
        let s = renderer.simulation!
        let curl = read(s.finalCurl.ping!)
        var best = SIMD2<Int32>(Int32(s.width / 2), Int32(s.height / 2)), value: Float = -1
        for row in 16..<(s.height - 16) { for column in 16..<(s.width - 16) {
            let c = abs(curl[row * s.width + column].x)
            if c > value { value = c; best = SIMD2(Int32(column), Int32(row)) }
        } }
        return best
    }
    func waitForProbe(_ renderer: Renderer, cell: SIMD2<Int32>, step: Int) {
        spin(until: { renderer.state.lab.current.map { $0.cell == cell && $0.id.step == step } ?? false }, "probe reading at \(cell)")
    }
    func waitForGrid(_ renderer: Renderer, step: Int) {
        spin(until: { (renderer.state.shape.result.id?.step ?? -1) >= step && renderer.state.shape.result.value != nil }, "grid reading at step \(step)")
    }
    func waitForLoop(_ renderer: Renderer, step: Int) {
        spin(until: { (renderer.state.loop.result.id?.step ?? -1) >= step && renderer.state.loop.result.value != nil }, "loop reading at step \(step)")
    }
    func waitForPaths(_ renderer: Renderer, step: Int) {
        spin(until: { (renderer.state.paths.result.id?.step ?? -1) >= step && renderer.state.paths.result.value != nil }, "path reading at step \(step)")
    }
    func redraw(_ renderer: Renderer, _ view: MTKView, times: Int = 3) {
        for _ in 0..<times { renderer.draw(in: view); RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        drainGPU()
    }
    func showAll(_ renderer: Renderer) {
        if renderer.state.mode == .freePlay {
            renderer.setInks(true,ribbons:true); renderer.setBloom(2)
            require(renderer.inkPair?.glow != nil,"two inks and glow")
        }
        renderer.setGridShown(true); renderer.setStreamlineShown(true); renderer.setTrailShown(true)
        renderer.setStreakShown(true); renderer.setHistoryShown(true)
        renderer.setScience(true)
        require(renderer.state.science.enabled,"quantitative display refused")
        renderer.setLoopShown(true); renderer.setPolygon(true); renderer.editPolygon(.rectangle)
        renderer.setInspecting(true)
        require(renderer.state.paths.showsStreak && renderer.state.history.recording && renderer.state.loop.polygon?.closed == true, "V3 instruments")
        renderer.setWorkspaceView(.investigate)
        renderer.setMagnifying(true)
        require(renderer.selectProbeCell(SIMD2(32,32)), "operator probe selection")
        let s = renderer.state
        require(s.showsGrid && s.showsPaths && s.showsLoop && s.showsProbe, "every tool must show together in \(s.mode)")
    }

    // MARK: journey

    struct JourneyResult { var paused: [String: String]; var stepped: [String: String]; var readings: [String: Any] }

    func journeyRun(width: Int, height: Int, tools: Bool) -> JourneyResult {
        let (renderer, view) = freePlay(width, height)
        advanceFreePlay(renderer, view, to: 80)
        renderer.togglePause()
        require(!renderer.state.shouldAdvance && renderer.state.stepCount == 80, "pause must hold step 80")
        let paused = common(renderer)
        var readings: [String: Any] = [:]
        if tools {
            let geometry = renderer.simulation!.geometry
            // Compare local spin: pin the core, then read a rim cell at the same step.
            renderer.setInspecting(true)
            require(renderer.state.probeOwnsInput, "Inspect owns canvas input")
            let core = strongestCurlCell(renderer)
            let rim = SIMD2<Int32>(min(core.x + 10, Int32(width - 2)), core.y)
            require(renderer.selectProbeCell(core), "select core"); waitForProbe(renderer, cell: core, step: 80)
            renderer.pinProbe()
            spin(until: { renderer.state.lab.pinned?.cell == core }, "pinned core")
            require(renderer.selectProbeCell(rim), "select rim"); waitForProbe(renderer, cell: rim, step: 80)
            let lab = renderer.state.lab
            require(lab.comparisonIsSameStep && lab.pinned!.id.step == 80, "core and rim must be read at the same step")
            let coreCurl = abs(lab.pinned!.curl ?? 0), rimCurl = abs(lab.current!.curl ?? 0)
            require(coreCurl > rimCurl, "spin is greatest at the core: |ω| core \(coreCurl) rim \(rimCurl)")
            readings["probe"] = ["core": [core.x, core.y], "rim": [rim.x, rim.y], "coreCurl": Double(coreCurl), "rimCurl": Double(rimCurl),
                                 "coreSpeed": Double(lab.pinned!.speed), "rimSpeed": Double(lab.current!.speed)]
            require(common(renderer) == paused, "the probe changed the fluid")
            // Measure circulation around the core: the loop takes over input; the pinned reading stays.
            renderer.setLoopShown(true)
            require(renderer.state.inputOwner == .loop && renderer.state.lab.pinned != nil, "loop owns input; pin stays visible")
            renderer.setLoopCircle(LoopCircle(centre: geometry.cellCentre(core), radius: 12))
            require(renderer.state.loopCircleValid, "loop around the core must fit the grid")
            waitForLoop(renderer, step: 80)
            let loop = renderer.state.loop.result.value!.primary
            require(loop.lineIntegral.isFinite && loop.areaIntegral.isFinite && loop.lineIntegral * loop.areaIntegral > 0,
                    "line and area circulation must agree in sign: \(loop.lineIntegral) vs \(loop.areaIntegral)")
            readings["loop"] = ["line": loop.lineIntegral, "area": loop.areaIntegral, "radius": 12]
            require(common(renderer) == paused, "the loop changed the fluid")
            // Release a grid at this step.
            renderer.setGridShown(true)
            require(renderer.state.shape.releaseStep == 80, "the grid is released at the current step")
            waitForGrid(renderer, step: 80)
            let area = renderer.state.shape.result.value!
            require(abs(area.ratio - 1) < 1e-4, "a just-released cell has its starting area: A/A₀ = \(area.ratio)")
            readings["gridReleaseRatio"] = area.ratio
            readings["gridInitialArea"] = area.initialArea
            require(common(renderer) == paused && renderer.state.stepCount == 80, "releasing the grid changed the fluid or step")
            // No stray injection: a held pointer and redraws while paused change nothing.
            renderer.updateMouseInteraction(position: SIMD2(Float(width) / 3, Float(height) / 3), in: view)
            redraw(renderer, view)
            require(common(renderer) == paused && renderer.state.stepCount == 80, "redraws or a held pointer changed the paused fluid")
            readings["releasedNodes"] = sha(nodeBytes(renderer.simulation!.materialGrid!))
        }
        // Advance exactly one step.
        step(renderer, view, 1)
        require(renderer.state.stepCount == 81, "Step must advance exactly once")
        let stepped = common(renderer)
        require(stepped["velocity"] != paused["velocity"], "the Step must change the fluid")
        if tools {
            waitForGrid(renderer, step: 81)
            let afterStep = sha(nodeBytes(renderer.simulation!.materialGrid!))
            require(afterStep != readings["releasedNodes"] as! String, "the grid must advance with the step")
            redraw(renderer, view)
            require(sha(nodeBytes(renderer.simulation!.materialGrid!)) == afterStep && renderer.state.stepCount == 81,
                    "exactly one grid update: redraws must not advance it")
            require(renderer.state.lab.pinned == nil, "an accepted step retires the pinned reading")
            readings["gridRatioAfterStep"] = renderer.state.shape.result.value!.ratio
        }
        return JourneyResult(paused: paused, stepped: stepped, readings: readings)
    }

    func journey() throws {
        var out: [String: Any] = [:]
        for (width, height) in [(320, 180), (180, 320)] {
            let name = "\(width)x\(height)"
            let without = journeyRun(width: width, height: height, tools: false)
            let with = journeyRun(width: width, height: height, tools: true)
            require(with.paused == without.paused, "\(name): fluid at the pause differs with tools")
            require(with.stepped == without.stepped, "\(name): fluid after the Step differs with tools (stray injection?)")
            out[name] = ["paused": with.paused, "stepped": with.stepped, "readings": with.readings]
            note("\(name): journey kept the fluid bitwise through probe, pin, loop and grid release; one Step advanced once; \(with.readings)")
        }
        record("journey", out)
        emit()
    }

    // MARK: invariant

    struct Run { var common: [String: [String: String]] = [:]; var tracers: [String: [String: String]] = [:] }

    func lessonRun(_ lesson: ExperimentID, _ adjustment: ExperimentAdjustment, tools: Bool) -> Run {
        let (renderer, view) = lessonRenderer(lesson, adjustment: adjustment)
        var run = Run()
        if tools {
            showAll(renderer)
            for k in 0..<20 { _ = renderer.selectProbeCell(SIMD2(Int32(20 + 9 * k), Int32(200 - 7 * k))) }   // rapid selection
        }
        for target in [0, 1, 100, 600] {
            step(renderer, view, target - renderer.state.stepCount)
            if tools, target == 100 {
                redraw(renderer, view); renderer.requestLabSamples()
                for k in 0..<10 { _ = renderer.selectProbeCell(SIMD2(Int32(100 + k), Int32(120 - k))) }
                renderer.setInputOwner(.brush); renderer.setInputOwner(.loop); renderer.setInputOwner(.seed)
            }
            run.common["\(target)"] = common(renderer); run.tracers["\(target)"] = tracers(renderer)
        }
        // Reset, then mode exit and re-entry.
        renderer.restartCurrentSimulation()
        if tools { showAll(renderer) }
        step(renderer, view, 1)
        run.common["restart+1"] = common(renderer); run.tracers["restart+1"] = tracers(renderer)
        renderer.selectMode(.experiment(lesson == .advection ? .dyeStretching : .advection))
        renderer.selectMode(.experiment(lesson)); renderer.setExperimentAdjustment(adjustment)
        if tools { showAll(renderer) }
        step(renderer, view, 1)
        run.common["reentry+1"] = common(renderer); run.tracers["reentry+1"] = tracers(renderer)
        return run
    }

    func freePlayRun(tools: Bool, width: Int = 320, height: Int = 180, targets: [Int] = [0, 1, 100, 600]) -> (Run, Renderer, MTKView) {
        let (renderer, view) = freePlay(width, height)
        var run = Run()
        if tools { showAll(renderer); renderer.setInputOwner(.brush) }   // tools visible, brush still stirs
        for target in targets {
            advanceFreePlay(renderer, view, to: target) { step in
                // Rapid probe selection mid-stroke: selection never touches the brush.
                if tools, step == 50 {
                    for k in 0..<10 { _ = renderer.selectProbeCell(SIMD2(Int32(30 + 5 * k), Int32(40 + 3 * k))) }
                }
            }
            run.common["\(target)"] = common(renderer); run.tracers["\(target)"] = tracers(renderer)
        }
        return (run, renderer, view)
    }

    func invariant() throws {
        var out: [String: Any] = [:]
        for (lesson, adjustment) in [(ExperimentID.advection, ExperimentAdjustment.speed(.normal)),
                                     (.interactingVortices, .rotation(.opposite)), (.dyeStretching, .strength(.strong))] {
            let name = "\(lesson)/\(adjustment.title)"
            let off = lessonRun(lesson, adjustment, tools: false), on = lessonRun(lesson, adjustment, tools: true)
            for key in off.common.keys.sorted() {
                require(off.common[key] == on.common[key], "\(name) step \(key): fluid differs with tools on")
                // Lesson tracers exist with tools off; any that exist in both runs must match.
                for (tracer, hash) in off.tracers[key]! {
                    require(on.tracers[key]![tracer] == hash, "\(name) step \(key): \(tracer) differs with tools on")
                }
            }
            out[name] = ["off": off.common, "toolTracers": on.tracers]
            note("\(name): fluid and existing tracers identical with tools off/on at \(off.common.keys.sorted())")
        }
        let (off, _, _) = freePlayRun(tools: false), (on, _, _) = freePlayRun(tools: true)
        require(off.common == on.common, "Free Play fluid differs with tools on")
        let (fork, view) = freePlay(320, 180)
        showAll(fork)
        fork.setInks(false)
        fork.setInputOwner(.brush)
        fork.setComparisonShown(true)
        require(fork.swirlPair != nil, "Free Play pair missing")
        if fork.state.userPaused { fork.togglePause() }
        for target in [0,1,100,600] {
            advanceFreePlay(fork, view, to: target)
            require(common(fork) == off.common["\(target)"], "Mirroring changed A at \(target)")
            require(tracers(fork) == on.tracers["\(target)"], "Mirroring changed active tracers at \(target)")
        }
        note("Mirrored A and active tracer hashes matched at 0/1/100/600")
        out["freePlay/320x180"] = ["off": off.common, "toolTracers": on.tracers]
        note("freePlay/320x180: fluid identical with tools off/on at steps 0, 1, 100, 600 (tool tracers are instrument-owned)")
        record("invariant", out)
        emit()
    }

    // MARK: 1,000 Free Play steps

    func freePlayThousand() throws {
        let targets = [0, 1, 100, 600, 1000]
        let (off, _, _) = freePlayRun(tools: false, targets: targets)
        let (on, renderer, view) = freePlayRun(tools: true, targets: targets)
        require(off.common == on.common, "1,000 Free Play steps: fluid differs with tools on")
        require(renderer.state.stepCount == 1000 && !renderer.state.complete && renderer.state.mode.lessonStepLimit == nil,
                "Free Play counts accepted steps without the lesson limit")
        require(on.tracers["600"]!["materialGrid"] != on.tracers["1000"]!["materialGrid"], "the grid keeps advancing after step 600")
        require(on.tracers["600"]!["seedTracer"] != on.tracers["1000"]!["seedTracer"], "the seed marker keeps advancing after step 600")
        renderer.togglePause()
        renderer.requestLabSamples()
        waitForGrid(renderer, step: 1000); waitForLoop(renderer, step: 1000); waitForPaths(renderer, step: 1000)
        let assessment = renderer.state.shape.result.value!
        let ratio = assessment.ratio
        require(ratio.isFinite, "area ratio after 1,000 steps")
        require(ratio > 0 || assessment.reliability != .reliable, "a folded outline must be reported unreliable, not as a ratio")
        require(LabToolCopy.gridReadout(renderer.state.shape, step: 1000).contains(assessment.reliability.description), "the readout discloses reliability")
        record("freeplay", ["common": on.common, "tracers": on.tracers, "areaRatio1000": ratio,
                            "reliability1000": assessment.reliability.description,
                            "trailStartStep": renderer.labTools?.trailStartStep ?? -1,
                            "loopLine1000": renderer.state.loop.result.value!.primary.lineIntegral])
        note("1,000 Free Play steps: fluid identical off/on; tracers advanced past 600; readings at step 1000 (A/A₀ \(ratio), \(assessment.reliability.description))")
        _ = view
        emit()
    }

    // MARK: resize

    func resizeView(_ renderer: Renderer, _ view: MTKView, width: Int, height: Int, scale: CGFloat = 2) {
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        renderer.mtkView(view, drawableSizeWillChange: CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale))
        drainGPU()
    }

    func resize() throws {
        var out: [String: Any] = [:]
        for (from, to) in [((320, 180), (400, 300)), ((320, 180), (180, 320))] {
            let name = "\(from.0)x\(from.1)->\(to.0)x\(to.1)"
            var hashes: [Bool: [String: [String: String]]] = [:]
            for tools in [false, true] {
                let (renderer, view) = freePlay(from.0, from.1)
                if tools { showAll(renderer); renderer.setInputOwner(.brush) }
                advanceFreePlay(renderer, view, to: 50)
                renderer.togglePause()
                var stage: [String: [String: String]] = ["before": common(renderer)]
                resizeView(renderer, view, width: to.0, height: to.1)
                let geometry = GridGeometry2D(width: to.0, height: to.1)!
                require(renderer.state.stepCount == 50 && renderer.simulation!.geometry == geometry, "\(name): resize keeps the step")
                require(renderer.state.grid == geometry, "\(name): state grid follows the solver")
                stage["resized"] = common(renderer)
                if tools {
                    require(renderer.state.toolNotice?.hasPrefix("Grid resized to \(geometry) cells at step 50") == true,
                            "\(name): a visible notice: \(String(describing: renderer.state.toolNotice))")
                    require(renderer.state.shape.releaseStep == 50, "\(name): grid released again at the current step")
                    require(renderer.simulation!.materialGrid!.layout == .centred(in: geometry), "\(name): lattice laid out for the new grid")
                    let first = nodes(renderer.simulation!.materialGrid!)[0]
                    let expected = geometry.normalized(MaterialLatticeLayout.centred(in: geometry).initialPosition(id: 0))
                    require(abs(first.x - expected.x) < 1e-6 && abs(first.y - expected.y) < 1e-6, "\(name): nodes at the new starting square")
                    require(renderer.state.paths.seed == PathLab.defaultSeed(for: nil, geometry: geometry), "\(name): seed restored for the grid")
                    require(renderer.labTools?.trailStartStep == 50, "\(name): trail restarts at the current step")
                    renderer.requestLabSamples()
                    waitForGrid(renderer, step: 50)
                    require(abs(renderer.state.shape.result.value!.ratio - 1) < 1e-4, "\(name): reseeded cell has its starting area")
                    // A display-only change (same bounds, new drawable scale) keeps tracers, readings and the notice.
                    let tracerHashes = tracers(renderer), generation = renderer.state.lab.snapshotGeneration
                    let notice = renderer.state.toolNotice
                    renderer.mtkView(view, drawableSizeWillChange: CGSize(width: to.0 * 3, height: to.1 * 3))
                    require(tracers(renderer) == tracerHashes && renderer.state.lab.snapshotGeneration == generation
                            && renderer.state.toolNotice == notice && common(renderer) == stage["resized"]!,
                            "\(name): a display-only resize must not reseed")
                }
                renderer.togglePause()
                advanceFreePlay(renderer, view, to: 60)
                stage["resized+10"] = common(renderer)
                hashes[tools] = stage
            }
            require(hashes[false]! == hashes[true]!, "\(name): fluid through the resize differs with tools on")
            out[name] = hashes[true]!
            note("\(name): fluid resampled (not reset) identically with tools off/on; tools reseeded at step 50 with a notice; display-only resize kept everything")
        }
        record("resize", out)
        emit()
    }

    // MARK: allocation failure

    func allocation() throws {
        var out: [String: Any] = [:]
        let cases: [(VisionResourceID, CanvasTool, (Renderer) -> Void, (SimulationState) -> Bool)] = [
            (.materialGrid, .grid, { $0.setGridShown(true) }, { $0.showsGrid }),
            (.seedTracer, .paths, { $0.setTrailShown(true) }, { $0.showsPaths }),
            (.labTools, .loop, { $0.setLoopShown(true) }, { $0.showsLoop }),
            (.probeSampler, .probe, { $0.setInspecting(true) }, { $0.showsProbe })]
        let (reference, referenceView) = freePlay(320, 180)
        advanceFreePlay(reference, referenceView, to: 30)
        reference.togglePause()
        let expected = common(reference)
        step(reference, referenceView, 1)
        let expectedNext = common(reference)
        for (resource, tool, show, shown) in cases {
            let (renderer, view) = freePlay(320, 180)
            renderer.setWorkspaceView(.investigate)   // where the tool toggles and their reasons live
            advanceFreePlay(renderer, view, to: 30)
            renderer.togglePause()
            renderer.allocationPolicy.failNextAllocationForTesting(resource)
            show(renderer)
            require(!shown(renderer.state), "\(resource): a refused allocation must leave \(tool) hidden")
            require(renderer.state.unavailableReason(tool) == Renderer.allocationFailure(tool), "\(resource): the reason is shown")
            require(LabPanelModel(state: renderer.state).sections.flatMap(\.items).contains { $0.id.hasSuffix(".unavailable") },
                    "\(resource): the panel says why")
            require(renderer.state.stepCount == 30 && common(renderer) == expected, "\(resource): fluid or step changed by the failure")
            require(renderer.allocationPolicy.armedRefusal == nil, "\(resource): the refusal is one-shot")
            show(renderer)
            require(shown(renderer.state) && renderer.state.unavailableReason(tool) == nil, "\(resource): retry succeeds")
            if tool == .grid { require(renderer.state.shape.releaseStep == 30, "grid released at the current step on retry") }
            require(common(renderer) == expected, "\(resource): retry changed the fluid")
            step(renderer, view, 1)
            require(renderer.state.stepCount == 31 && common(renderer) == expectedNext, "\(resource): the next step differs from the reference")
            out[resource.rawValue] = ["reason": Renderer.allocationFailure(tool), "step": 30]
            note("\(resource): refusal hid \(tool) with its reason; fluid and step unchanged; retry succeeded; next step matches")
        }
        record("allocation", out)
        emit()
    }

    // MARK: cycles

    func cycles() throws {
        let (renderer, view) = freePlay(320, 180)
        advanceFreePlay(renderer, view, to: 20)
        renderer.togglePause()
        let fluid = common(renderer)
        var sizes: [Int] = []
        for _ in 0..<20 {
            // Match the app's event-loop pool boundary for completed Metal commands.
            weak var releasedPair: InkPair?
            weak var releasedGlow: InkBloom?
            autoreleasepool {
            showAll(renderer)
            releasedPair = renderer.inkPair
            releasedGlow = renderer.inkPair?.glow
            renderer.requestLabSamples(); redraw(renderer, view, times: 2)
            let deadline = Date().addingTimeInterval(15)
            while (renderer.labTools?.inFlightCount ?? 0) != 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
            if let tools = renderer.labTools, tools.inFlightCount != 0 {
                require(false, "readbacks not drained: grid \(tools.grid.inFlightCount) paths \(tools.paths.inFlightCount) loops \(tools.loops.inFlightCount) retry \(tools.retryPending) shows grid \(renderer.state.showsGrid) paths \(renderer.state.showsPaths) loop \(renderer.state.showsLoop) valid \(renderer.state.loopCircleValid)")
            }
            renderer.setGridShown(false); renderer.setStreamlineShown(false); renderer.setTrailShown(false)
            renderer.setStreakShown(false); renderer.setHistoryShown(false); renderer.setPolygon(false)
            renderer.setScience(false)
            renderer.setInks(false)
            require(renderer.inkPair == nil,"ink slab retained")
            renderer.setLoopShown(false); renderer.setInspecting(false)
            redraw(renderer, view, times: 1)
            drainGPU()
            }
            require(releasedPair == nil && releasedGlow == nil,"retained ink owners")
            sizes.append(device.currentAllocatedSize)
        }
        require(common(renderer) == fluid && renderer.state.stepCount == 20, "20 tool cycles changed the paused fluid")
        let growth = sizes.last! - sizes[1]
        require(growth <= 1 << 20, "sustained allocation growth over 20 cycles: \(growth) B (\(sizes))")
        record("cycles", ["allocatedBytes": sizes, "growthAfterSecondCycle": growth])
        note("20 enter/exit cycles: fluid unchanged; allocation after cycle 2 → 20 grew \(growth) B")
        emit()
    }

    // MARK: timing

    func timing() throws {
        struct Config { let name: String; let width: Int; let height: Int; let mode: SimulationMode; let adjustment: ExperimentAdjustment? }
        let configs = [Config(name: "freePlay/320x180", width: 320, height: 180, mode: .freePlay, adjustment: nil),
                       Config(name: "freePlay/1280x800", width: 1280, height: 800, mode: .freePlay, adjustment: nil),
                       Config(name: "interactingVortices/same", width: n, height: n, mode: .experiment(.interactingVortices), adjustment: .rotation(.same))]
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1024, height: 1024, mipmapped: false)
        descriptor.usage = [.renderTarget]; descriptor.storageMode = .private
        let target = device.makeTexture(descriptor: descriptor)!
        let viewport = MTLViewport(originX: 0, originY: 0, width: 1024, height: 1024, znear: 0, zfar: 1)
        let tools = LabToolsEngine(metal: metal)!
        let readback = device.makeBuffer(length: 1 << 20, options: .storageModeShared)!
        func run(_ config: Config, withTools: Bool) -> (median: Double, p95: Double, busy: Double, peak: Int) {
            let simulation = FluidSimulation(width: config.width, height: config.height, metal: metal)
            let visualization = FieldVisualization(metal: metal)
            let local = withTools ? OperatorTrace(device: device)! : nil
            let sampler = withTools ? try! ProbeSampler(metal: metal) : nil
            let reset = metal.newCommandBuffer()
            simulation.encodeReset(command: reset, mode: config.mode, adjustment: config.adjustment)
            let geometry = simulation.geometry
            let seed = PathLab.defaultSeed(for: config.mode.experiment, geometry: geometry)
            var polygon = PolygonLoop()
            polygon.edit(.rectangle, in: geometry)
            let history = withTools ? HistorySampler(metal: metal)! : nil
            let science = withTools ? ScientificRenderer(metal:metal)! : nil
            if withTools {
                _ = simulation.ensureMaterialGrid(policy: nil); _ = simulation.ensureSeedTracer(policy: nil)
                _ = simulation.encodeReleaseMaterialGrid(command: reset, mode: config.mode)
                simulation.encodeReleaseSeed(command: reset, seed: seed, step: 0)
                simulation.seedTracer!.streak = Streakline(metal: metal, seed: geometry.normalized(seed), command: reset)!
            }
            finish(reset)
            var times: [Double] = [], all: [MTLCommandBuffer] = [], inFlight: [MTLCommandBuffer] = [], peak = 0
            for step in 0..<360 {
                let command = metal.newCommandBuffer()
                let angle = Float(step) * 0.15, size = geometry.size
                let contacts = config.mode == .freePlay && step % 120 < 60
                    ? [FluidContact(position: size / 2 + 0.25 * min(size.x, size.y) * SIMD2(cos(angle), sin(angle)), impulse: SIMD2(3, -2))] : []
                let request = ProbeRequest(id: .init(generation: 1, step: step+1, selection: 1), cell: SIMD2(32,32),
                                           grid: SIMD2(Int32(config.width),Int32(config.height)))
                local?.begin(id: request.id, cell: request.cell)
                simulation.encodeStep(command: command, tuning: config.mode == .freePlay ? SimulationTuning() : .lesson, contacts: contacts,
                                      mode: config.mode, adjustment: config.adjustment, step: step, local: local)
                if let science {
                    spin(until: { history!.readback.inFlightCount < Renderer.MaxBuffers }, "history slot")
                    require(history!.encode(command: command, simulation: simulation, cell: MaterialLattice.defaultCell,
                                            alongside: { tools.flowLines.trace(in:$0,velocity:simulation.velocity.ping,seed:geometry.normalized(seed)) }) {
                        if $0 == nil { fatalError("timed history") }
                    }, "history encoding")
                    spin(until: { science.summaryInFlight < Renderer.MaxBuffers }, "field summary slot")
                    visualization.encodeStatistics(command:command,simulation:simulation,includeDye:true)
                    science.encode(command:command,simulation:simulation,statistics:visualization.statistics,
                                   destination:target,viewport:viewport,index:0,scale:ScientificScale(),contours:true,paused:false,
                                   lines: { lines in
                        simulation.materialGrid!.draw(in:lines,pointSize:SIMD2(512,512),selected:MaterialLattice.defaultCell,grid:geometry.size)
                    }) {
                        if $0 == nil { fatalError("timed field maximum") }
                    }
                    // As in Renderer.render: a traced streamline and the lines above it follow in a second pass.
                    let above = FieldVisualization.encoder(command:command,destination:target,viewport:viewport,load:.load)
                    tools.flowLines.draw(in:above,pointSize:SIMD2(512,512),tracer:simulation.seedTracer!,streamline:true,trail:true,streak:true)
                    tools.circulation.drawPolygon(polygon,in:above,pointSize:SIMD2(512,512),geometry:geometry)
                    above.endEncoding()
                } else {
                    visualization.encodePresentation(command: command, simulation: simulation, destination: target, viewport: viewport,
                                                     pointSize: SIMD2(512, 512), mode: config.mode, field: .density, options: DisplayOptions())
                }
                if withTools {
                    // One measurement per accepted step and every overlay, as the renderer does with all tools shown.
                    // encodePresentation → encodeField already reduced these fields, exactly as in
                    // Renderer.draw's statisticsEncoded: true path. Share that one reduction.
                    if let sampler {
                        spin(until: { sampler.inFlightCount < ProbeSampler.slotCount }, "probe slot")
                        require(sampler.encode(request, command: command, velocity: simulation.velocity.ping,
                                               curl: simulation.finalCurl.ping, pressure: simulation.pressure.ping,
                                               stages: local?.result(for: request), statistics: visualization.statistics) { outcome in
                            guard case let .reading(r, _) = outcome, r.stages != nil else { fatalError("timed probe") }
                        }, "timed probe")
                    }
                    tools.circulation.encodePolygon(command: command, velocity: simulation.velocity.ping, curl: simulation.finalCurl.ping,
                                                     statistics: visualization.statistics, polygon: polygon, resolution: .fine, to: readback, offset: 0)
                    simulation.materialGrid!.encodeCopy(command: command, to: readback, offset: 4096)
                    tools.flowLines.encodeCopy(command: command, tracer: simulation.seedTracer!, to: readback, offset: 1 << 17)
                }
                command.commit(); inFlight.append(command)
                if step >= 60 { all.append(command) }
                if inFlight.count == 3 {
                    let done = inFlight.removeFirst(); done.waitUntilCompleted()
                    if all.contains(where: { $0 === done }) { times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
                }
                peak = max(peak, device.currentAllocatedSize)
            }
            for done in inFlight { done.waitUntilCompleted(); times.append((done.gpuEndTime - done.gpuStartTime) * 1000) }
            require(all.allSatisfy { $0.status == .completed }, "A timed command buffer failed")
            let intervals = all.map { ($0.gpuStartTime, $0.gpuEndTime) }.sorted { $0.0 < $1.0 }
            var total = 0.0, open = intervals[0]
            for interval in intervals.dropFirst() { if interval.0 > open.1 { total += open.1 - open.0; open = interval } else { open.1 = max(open.1, interval.1) } }
            total += open.1 - open.0
            let sorted = times.sorted()
            return (sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.95)], total * 1000 / Double(all.count), peak)
        }
        var out: [String: Any] = [:]
        for config in configs {
            var ratios: [Double] = [], offs: [Double] = [], ons: [Double] = [], p95: [Double] = [], busyRatios: [Double] = [], peak = 0
            for _ in 0..<5 {
                let off = run(config, withTools: false), on = run(config, withTools: true)
                offs.append(off.median); ons.append(on.median); p95.append(on.p95)
                ratios.append(on.median / off.median); busyRatios.append(on.busy / off.busy); peak = max(peak, on.peak)
            }
            let median = ratios.sorted()[2]
            out[config.name] = ["pairedRatio": median, "ratios": ratios, "busyRatio": busyRatios.sorted()[2], "offMedians": offs,
                                "onMedians": ons, "onP95ms": p95.sorted()[2], "peakAllocatedBytes": peak]
            note(String(format: "%@: tools on/off median paired ratio %.3f (busy %.3f); off %.4f, on %.4f ms/step", config.name, median,
                        busyRatios.sorted()[2], offs.sorted()[2], ons.sorted()[2]))
        }
        record("timing", out)
        record("device", device.name)
        record("thermalState", ProcessInfo.processInfo.thermalState.rawValue)
        emit()
    }
}
