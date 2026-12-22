import CryptoKit
import Foundation
import MetalKit
import simd

/// Visual-mathematics plan V10: the laboratory's sessions and instruments combined.
///
/// Modes (usage: vision-journeys <metallib> <mode>):
///   lifecycle  Background/foreground while Free Play, a physical experiment and a prescribed flow run: nothing
///              advances while inactive and the resumed run ends exactly where an uninterrupted one does.
///   sessions   The pinned transport drives the session on screen, and Free Play comes back intact; a rotation while a
///              prescribed flow covers it is applied when it closes; a late GPU sample never reaches a reopened session.
///   rapid      Rapid mode, session and tool changes without draining, then an exact lesson run; 20 cycles hold memory.
///   failures   Every 2D optional resource refused once while the other instruments are in use.
///   combined   Wall time and peak allocation of instrument combinations through Renderer.draw (no Metal validation).
@main
@MainActor
struct VisionJourneysHarness {
    static func main() throws {
        try runLabHarness(["lifecycle": { ($0 as! JourneysCheck).lifecycle() }, "sessions": { ($0 as! JourneysCheck).sessions() },
                           "rapid": { ($0 as! JourneysCheck).rapid() }, "failures": { ($0 as! JourneysCheck).failures() },
                           "combined": { try ($0 as! JourneysCheck).combined() }]) { JourneysCheck(device: $0, library: $1) }
    }
}

@MainActor
final class JourneysCheck: LabCheck {
    // MARK: helpers

    func fluid(_ r: Renderer) -> [String: String] {
        drainGPU()
        let s = r.simulation!
        func sha(_ bytes: [UInt8]) -> String { SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined() }
        var out: [String: String] = [:]
        for (name, texture) in [("velocity", s.velocity.ping!), ("dye", s.density.ping!), ("pressure", s.pressure.ping!), ("curl", s.finalCurl.ping!)] {
            out[name] = sha(read(texture).withUnsafeBytes { Array($0) })
        }
        for (name, buffer) in [("particles", s.particles.positions), ("particleHistory", s.particles.history)] {
            out[name] = sha(readBuffer(buffer, as: UInt8.self, count: buffer.length))
        }
        return out
    }
    func tracers(_ r: Renderer) -> [[UInt8]] {
        drainGPU()
        return [r.simulation!.materialGrid?.nodes, r.simulation!.seedTracer?.state, r.simulation!.seedTracer?.history]
            .compactMap { $0 }.map { readBuffer($0, as: UInt8.self, count: $0.length) }
    }
    func freePlay(_ width: Int = 320, _ height: Int = 180) -> (Renderer, MTKView) {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: width, height: height), device: device)
        let renderer = Renderer(metalView: view, metal: metal)
        syncLayer(view)
        return (renderer, view)
    }
    /// Outside a window an MTKView does not size its layer, so its drawables would not match `drawableSize`.
    func syncLayer(_ view: MTKView) { (view.layer as! CAMetalLayer).drawableSize = view.drawableSize }
    /// One display tick, retiring its drawable as MTKView.draw() would.
    func tick(_ r: Renderer, _ view: MTKView) { autoreleasepool { r.draw(in: view); view.releaseDrawables() } }
    func pump(_ seconds: Double = 0.02) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    /// The scripted 60-step stroke used by the V0 and V1 drivers, then free evolution.
    func advance(_ r: Renderer, _ view: MTKView, to target: Int) {
        while r.state.stepCount < target {
            let step = r.state.stepCount, size = SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))
            let angle = Float(step) * 0.15
            r.updateMouseInteraction(position: step < 60 ? size / 2 + 0.25 * min(size.x, size.y) * SIMD2(cos(angle), sin(angle)) : nil, in: view)
            tick(r, view)
            require(r.state.stepCount == step + 1, "A running tick accepts exactly one step")
        }
        drainGPU()
    }
    func showTools(_ r: Renderer) {
        r.setWorkspaceView(.investigate)
        r.setGridShown(true); r.setStreamlineShown(true); r.setTrailShown(true); r.setStreakShown(true)
        r.setHistoryShown(true); r.setScience(true); r.setLoopShown(true); r.setInspecting(true)
        require(r.selectProbeCell(SIMD2(40, 40)), "probe cell"); r.setMagnifying(true)
        let s = r.state
        require(s.showsGrid && s.showsPaths && s.showsLoop && s.showsProbe && s.science.enabled && s.history.recording, "All instruments show together")
        r.setInputOwner(.brush)
    }
    func untilPhysical(_ r: Renderer, _ view: MTKView, _ what: String, _ condition: (PhysicalSample?) -> Bool) {
        let deadline = Date().addingTimeInterval(60)
        while !condition(r.state.physical.latest) {
            require(Date() < deadline, "Timed out: \(what)")
            tick(r, view); pump(0.002)
        }
    }
    func resize(_ r: Renderer, _ view: MTKView, _ width: Int, _ height: Int) {
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.releaseDrawables(); syncLayer(view)
        r.mtkView(view, drawableSizeWillChange: view.drawableSize)
        drainGPU()
    }

    // MARK: lifecycle

    func lifecycle() {
        func run(interrupted: Bool) -> ([String: String], [[UInt8]]) {
            let (r, view) = freePlay()
            showTools(r)
            for stop in [70, 100, 160] {
                advance(r, view, to: stop)
                guard interrupted else { continue }
                r.resignActive()
                r.updateMouseInteraction(position: SIMD2(100, 80), in: view)
                r.requestSingleStep()
                for _ in 0..<5 { tick(r, view) }
                pump()
                require(r.state.stepCount == stop && r.state.pendingSteps == 0, "Free Play advanced in the background")
                r.becomeActive()
            }
            return (fluid(r), tracers(r))
        }
        let whole = run(interrupted: false), broken = run(interrupted: true)
        require(whole.0 == broken.0 && whole.1 == broken.1, "Backgrounding changed the fluid or its tracers")
        note("Free Play with every tool: three background visits left step 160 bitwise identical")

        func swirl(interrupted: Bool) -> PhysicalSample {
            let (r, view) = freePlay()
            r.setPhysicalShown(true)
            untilPhysical(r, view, "reset") { $0?.steps == 0 }
            r.setPhysicalRunning(true)
            if interrupted {
                untilPhysical(r, view, "a running step") { ($0?.steps ?? 0) > 0 }
                r.resignActive(); pump(0.1)
                let held = r.state.physical.latest!.steps
                for _ in 0..<5 { tick(r, view); pump() }
                require(r.state.physical.latest!.steps == held && r.state.physical.running, "The physical run advanced in the background")
                r.becomeActive()
            }
            untilPhysical(r, view, "the end time") { $0?.finished == true }
            return r.state.physical.latest!
        }
        let a = swirl(interrupted: false), b = swirl(interrupted: true)
        require(a.steps == b.steps && a.time == b.time && a.energy == b.energy, "Backgrounding changed the physical endpoint")
        note("Decaying swirl: \(a.steps) steps, t = \(a.time) T and E = \(a.energy) with and without a background visit")

        let (r, view) = freePlay()
        r.togglePause(); r.openPrescribed(.gyre(oscillating: true)); r.togglePause()
        // A tick is dropped while the GPU queue is full, and the published time follows every sixth accepted step.
        func untilPrescribed(_ what: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(20)
            while !condition() { require(Date() < deadline, what); tick(r, view); pump(0.002) }
        }
        untilPrescribed("Prescribed flow runs") { r.state.prescribed.time > 0 }
        require(r.state.prescribed.running, "Prescribed flow runs")
        let exact = r.prescribedRun!.time
        r.resignActive()
        for _ in 0..<5 { tick(r, view) }
        require(r.prescribedRun!.time == exact, "The prescribed clock advanced in the background")
        r.becomeActive()
        untilPrescribed("The prescribed clock resumes") { r.prescribedRun!.time > exact }
        note("Oscillating gyre: clock held at \(exact) P in the background")
    }

    // MARK: sessions

    func sessions() {
        // The transport belongs to the session on screen.
        let (r, view) = freePlay()
        showTools(r); advance(r, view, to: 80); r.togglePause()
        let before = fluid(r), marks = tracers(r), field = r.state.field
        func intact(_ what: String) {
            for _ in 0..<3 { tick(r, view) }
            pump(0.05)
            require(r.state.stepCount == 80 && r.state.pendingSteps == 0 && r.state.userPaused, "\(what): Free Play step, queue or pause changed")
            require(fluid(r) == before && tracers(r) == marks, "\(what): Free Play fluid or tracers changed")
            require(r.state.field == field, "\(what): the hidden Free Play field changed")
        }
        r.setPhysicalShown(true)
        untilPhysical(r, view, "reset") { $0?.steps == 0 }
        require(r.state.transportPaused && r.state.transportCanStep, "An idle experiment offers Run and Step")
        r.requestSingleStep()
        untilPhysical(r, view, "one physical step") { $0?.steps == 1 }
        r.togglePause()
        require(r.state.physical.running && !r.state.transportPaused && !r.state.transportCanStep, "Run drives the experiment")
        untilPhysical(r, view, "running") { ($0?.steps ?? 0) > 2 }
        r.togglePause()
        require(!r.state.physical.running, "Pause holds the experiment")
        pump(0.05); r.nextSlab()
        r.restartCurrentSimulation()
        require(r.state.physical.latest == nil && r.state.showsPhysical, "Restart returns the experiment to its start")
        untilPhysical(r, view, "restart") { $0?.steps == 0 }
        r.setPhysicalRunning(true)
        untilPhysical(r, view, "finish") { $0?.finished == true }
        r.togglePause()
        require(r.state.transportFinished && !r.state.physical.running, "A finished experiment does not resume")
        r.setPhysicalShown(false)
        intact("physical transport")
        note("Physical transport: step, run, pause, restart and finish drove only the experiment; Free Play held step 80")

        r.openPrescribed(.saddle)
        r.requestSingleStep(); r.togglePause(); tick(r, view); r.togglePause(); r.nextSlab(); r.restartCurrentSimulation()
        require(r.state.prescribed.time == 0 && r.state.prescribed.shows, "Prescribed transport")
        r.closePrescribed()
        intact("prescribed transport")
        note("Prescribed transport: Free Play held step 80")

        // A late sample from a closed session must not reach the one that replaces it.
        r.setPhysicalShown(true)
        untilPhysical(r, view, "reset") { $0?.steps == 0 }
        r.setPhysicalRunning(true)
        untilPhysical(r, view, "running") { ($0?.steps ?? 0) > 0 }
        r.draw(in: view)                                      // in flight
        r.setPhysicalShown(false); r.setPhysicalShown(true)   // before its completion is delivered
        pump(0.2)
        require(r.state.physical.latest == nil && r.state.physical.trace.isEmpty, "A stale sample reached the reopened experiment: \(r.state.physical.latest?.steps ?? -1) steps")
        r.setPhysicalShown(false)
        intact("reopening")
        note("Reopening: the in-flight sample of the closed experiment was ignored")

        // Rotation while another session covers Free Play. The control rotates without one.
        func rotated(_ cover: (Renderer) -> Void, _ uncover: (Renderer) -> Void) -> [String: String] {
            let (r, view) = freePlay()
            showTools(r); advance(r, view, to: 70); r.togglePause()
            cover(r); tick(r, view)
            resize(r, view, 180, 320)
            tick(r, view); pump(0.05)
            uncover(r); pump(0.05)
            let geometry = GridGeometry2D(width: 180, height: 320)!
            require(r.simulation!.geometry == geometry && r.state.grid == geometry, "Free Play kept the old \(r.simulation!.geometry) grid in a \(geometry) canvas")
            require(r.state.stepCount == 70 && r.state.userPaused, "Rotation changed the step")
            require(r.state.toolNotice?.hasPrefix("Grid resized") == true && r.state.showsGrid, "The tools explain the new grid")
            step(r, view, 1)
            return fluid(r)
        }
        let control = rotated({ _ in }, { _ in })
        require(rotated({ $0.openPrescribed(.rotation) }, { $0.closePrescribed() }) == control, "Rotating under a prescribed flow")
        require(rotated({ $0.setPhysicalShown(true) }, { $0.setPhysicalShown(false) }) == control, "Rotating under a physical experiment")
        note("Rotation under a prescribed flow and a physical experiment matched an uncovered rotation bitwise")
    }

    // MARK: rapid changes

    func rapid() {
        func clean() -> [String: String] {
            let (r, view) = lessonRenderer(.interactingVortices, adjustment: .rotation(.opposite))
            step(r, view, 100); return fluid(r)
        }
        let expected = clean()
        let (r, view) = freePlay()
        func visit() {
            for index in 0..<12 {
                switch index {
                case 0: r.selectMode(.experiment(.interactingVortices)); showTools(r)
                case 1: r.setProjectionShown(true); r.armProjectionCapture(); r.requestSingleStep()
                case 2: r.setComparisonShown(true)
                case 3: r.selectMode(.freePlay); showTools(r)
                case 4: r.setPhysicalShown(true); r.setPhysicalRunning(true)
                case 5: r.choosePhysicalPair(1); r.setPhysicalRunning(true)
                case 6: r.setPhysicalShown(false); r.openPrescribed(.gyre(oscillating: true)); r.togglePause()
                case 7: r.closePrescribed(); r.setComparisonShown(true)
                case 8: r.setInks(true, ribbons: true); r.setBloom(2)
                case 9: r.setInks(false); r.setScience(false); r.setDisplayStyle(.engraved)
                case 10: r.reduceMotion = true; tick(r, view); r.reduceMotion = false
                default: r.setDisplayStyle(.plain); r.selectMode(.experiment(.dyeStretching)); r.selectMode(.freePlay)
                }
                tick(r, view)   // no drain: earlier work may still be in flight
            }
        }
        for _ in 0..<3 { visit() }
        require(r.state.toolFailures.isEmpty && !r.state.science.failed && !r.state.inks.failed && r.state.physical.failure == nil && r.state.comparison.failure == nil,
                "Rapid changes reported a failure")
        r.selectMode(.experiment(.interactingVortices)); r.setExperimentAdjustment(.rotation(.opposite)); showTools(r)
        step(r, view, 100)
        require(fluid(r) == expected, "A lesson after 36 rapid changes differs from a fresh one")
        note("36 rapid changes, then the vortex lesson with every tool: step 100 bitwise equal to a fresh run")

        r.selectMode(.freePlay)
        // Establish the presentation pool at this size before measuring owners (see test_lab_comparison lifecycle).
        autoreleasepool {
            let layer = view.layer as! CAMetalLayer
            layer.drawableSize = view.drawableSize
            let pool = (0..<layer.maximumDrawableCount).compactMap { _ in layer.nextDrawable() }
            require(pool.count == layer.maximumDrawableCount, "drawable pool")
        }
        var sizes: [Int] = []
        for _ in 0..<20 {
            autoreleasepool { visit(); drainGPU(); pump() }
            drainGPU(); pump()
            sizes.append(device.currentAllocatedSize)
        }
        let growth = sizes.last! - sizes[1]
        note("Allocation after each of 20 session cycles: \(sizes) B")
        require(growth <= 1 << 20, "Sustained growth over 20 cycles of every session: \(growth) B")
        note("20 cycles through every 2D session grew \(growth) B after the second")
    }

    // MARK: failures

    func failures() {
        struct Case { let resource: VisionResourceID; let on: (Renderer) -> Void; let off: (Renderer) -> Void
                      let works: (Renderer) -> Bool; let explained: (Renderer) -> Bool }
        let cases = [
            Case(resource: .labTools, on: { $0.setLoopShown(true) }, off: { _ in }, works: { $0.state.showsLoop }, explained: { $0.state.unavailableReason(.loop) != nil }),
            Case(resource: .materialGrid, on: { $0.setGridShown(true) }, off: { _ in }, works: { $0.state.showsGrid }, explained: { $0.state.unavailableReason(.grid) != nil }),
            Case(resource: .seedTracer, on: { $0.setTrailShown(true) }, off: { _ in }, works: { $0.state.showsPaths }, explained: { $0.state.unavailableReason(.paths) != nil }),
            Case(resource: .streakline, on: { $0.setStreakShown(true) }, off: { _ in }, works: { $0.state.paths.showsStreak }, explained: { $0.state.paths.streakFailure }),
            Case(resource: .probeSampler, on: { $0.setInspecting(true) }, off: { _ in }, works: { $0.state.showsProbe }, explained: { $0.state.unavailableReason(.probe) != nil }),
            Case(resource: .operatorTrace, on: { $0.setInspecting(true); $0.setMagnifying(true) }, off: { $0.setMagnifying(false) },
                 works: { $0.operatorTrace != nil }, explained: { $0.state.traceUnavailable }),
            Case(resource: .histories, on: { $0.setHistoryShown(true) }, off: { _ in }, works: { $0.state.history.recording }, explained: { $0.state.history.failure }),
            Case(resource: .scientific, on: { $0.setScience(true) }, off: { _ in }, works: { $0.state.science.enabled }, explained: { $0.state.science.failed }),
            Case(resource: .inks, on: { $0.setInks(true) }, off: { _ in }, works: { $0.inkPair != nil }, explained: { $0.state.inks.failed }),
            Case(resource: .bloom, on: { $0.setInks(true); $0.setBloom(2) }, off: { _ in }, works: { $0.inkPair?.glow != nil }, explained: { $0.state.inks.bloomFailed }),
            Case(resource: .swirlPair, on: { $0.setComparisonShown(true) }, off: { _ in }, works: { $0.swirlPair != nil }, explained: { $0.state.comparison.failure != nil }),
            Case(resource: .prescribed, on: { $0.openPrescribed(.rotation) }, off: { _ in }, works: { $0.state.prescribed.shows }, explained: { !$0.state.prescribed.message.isEmpty })]
        let (reference, referenceView) = freePlay()
        advance(reference, referenceView, to: 30); reference.togglePause()
        let expected = fluid(reference)
        step(reference, referenceView, 1)
        let next = fluid(reference)
        for item in cases {
            let (r, view) = freePlay()
            r.setWorkspaceView(.investigate)
            advance(r, view, to: 30); r.togglePause()
            // Another instrument is already in use; the refusal must not disturb it.
            let companion: CanvasTool? = [.labTools, .materialGrid, .seedTracer, .streakline].contains(item.resource) ? .probe : .grid
            if companion == .probe { r.setInspecting(true) } else { r.setGridShown(true) }
            r.allocationPolicy.failNextAllocationForTesting(item.resource)
            item.on(r)
            require(r.allocationPolicy.armedRefusal == nil, "\(item.resource): the refusal was not consumed")
            require(!item.works(r) && item.explained(r), "\(item.resource): the refusal must be explained, not shown as working")
            require(companion == .probe ? r.state.showsProbe : r.state.showsGrid, "\(item.resource): the refusal removed another instrument")
            require(r.state.stepCount == 30 && fluid(r) == expected, "\(item.resource): the refusal changed the fluid")
            item.off(r); item.on(r)
            require(item.works(r) && !item.explained(r), "\(item.resource): retry")
            if item.resource == .prescribed { r.closePrescribed() }
            step(r, view, 1)
            require(r.state.stepCount == 31 && fluid(r) == next, "\(item.resource): the next step differs")
        }
        note("\(cases.count) resources refused beside another instrument: explained, isolated, fluid unchanged, retry worked, next step exact")

        // The physical session's own resources, together with Free Play's preservation.
        let (r, view) = freePlay()
        advance(r, view, to: 30); r.togglePause()
        r.setPhysicalShown(true)
        untilPhysical(r, view, "reset") { $0?.steps == 0 }
        for resource in [VisionResourceID.stream, .spectrum, .physicalPair] {
            func on() {
                switch resource {
                case .stream: r.setStreamShown(true)
                case .spectrum: r.setSpectrumShown(true)
                default: r.choosePhysicalPair(1)
                }
            }
            func settle(_ done: () -> Bool) {
                let deadline = Date().addingTimeInterval(20)
                while !done() { require(Date() < deadline, "\(resource) did not settle"); tick(r, view); pump(0.002) }
            }
            r.allocationPolicy.failNextAllocationForTesting(resource)
            on()
            switch resource {
            case .stream:
                settle { r.state.physical.streamMessage?.hasPrefix("Unavailable") == true }
                r.setStreamShown(false); on()
                settle { r.state.physical.streamMessage?.hasPrefix("Relative L2") == true && r.physicalSession?.stream != nil }
            case .spectrum:
                settle { r.state.physical.spectrumFailed }
                r.setSpectrumShown(false); on(); settle { r.state.physical.spectrum != nil }
            default:
                settle { r.state.physical.failure != nil && r.state.physical.latest?.steps == 0 }
                on(); settle { r.state.physical.latest?.comparison != nil && r.state.physical.failure == nil }
            }
            require(r.allocationPolicy.armedRefusal == nil, "\(resource) refusal consumed")
        }
        r.setPhysicalShown(false)
        require(r.state.stepCount == 30 && fluid(r) == expected, "Physical refusals changed Free Play")
        note("Streamfunction, spectrum and paired runs refused and retried; Free Play unchanged")

        // Moving LIC falls back to its paused texture beside the other tools.
        let (moving, movingView) = freePlay()
        moving.setGridShown(true); moving.setLoopShown(true); moving.setInputOwner(.brush)
        moving.allocationPolicy.failNextAllocationForTesting(.movingLIC)
        moving.setDisplayStyle(.engraved)
        advance(moving, movingView, to: 30)
        require(moving.movingLIC == nil && moving.state.licStatus.hasPrefix("Paused only"), "LIC refusal: \(moving.state.licStatus)")
        require(fluid(moving) == expected, "LIC refusal changed the fluid")
        moving.setDisplayStyle(.engraved); tick(moving, movingView)
        require(moving.movingLIC != nil && moving.state.licStatus.hasPrefix("Moving"), "LIC retry")
        moving.reduceMotion = true; tick(moving, movingView)
        require(moving.movingLIC == nil && moving.state.licStatus.contains("Reduce Motion"), "Reduce Motion stops moving LIC")
        note("Moving LIC refusal and Reduce Motion both fell back to the paused texture")
    }

    // MARK: combined cost

    func combined() throws {
        let setups: [(String, (Renderer) -> Void)] = [
            ("plain", { _ in }),
            ("instruments", { self.showTools($0) }),
            ("instruments+engraved", { self.showTools($0); $0.setScience(false); $0.setDisplayStyle(.engraved) }),
            ("instruments+inks+bloom", { self.showTools($0); $0.setInks(true, ribbons: true); $0.setBloom(2) }),
            ("mirrored pair", { $0.setComparisonShown(true); $0.togglePause() })]
        func sample(_ size: (Int, Int), _ configure: (Renderer) -> Void) -> (Double, Double, Int) {
            let (r, view) = freePlay(size.0, size.1)
            configure(r)
            require(r.state.shouldAdvance, "configuration must run")
            var peak = 0, last = CACurrentMediaTime(), frames: [Double] = [], start = 0.0
            for index in 0..<360 {
                if index == 60 { drainGPU(); start = CACurrentMediaTime(); last = start }
                let step = r.state.stepCount, angle = Float(step) * 0.15, side = Float(min(size.0, size.1))
                r.updateMouseInteraction(position: step % 120 < 60 ? SIMD2(Float(size.0), Float(size.1)) / 2 + 0.25 * side * SIMD2(cos(angle), sin(angle)) : nil, in: view)
                tick(r, view); RunLoop.main.run(mode: .default, before: Date())
                require(r.state.stepCount == step + 1, "one step per frame")
                let now = CACurrentMediaTime(); if index >= 60 { frames.append(now - last) }; last = now
                peak = max(peak, device.currentAllocatedSize)
            }
            drainGPU()
            return ((CACurrentMediaTime() - start) * 1000 / 300, frames.sorted()[284] * 1000, peak)
        }
        var out: [String: Any] = [:]
        for size in [(320, 180), (1280, 800)] {
            var runs = [[(Double, Double, Int)]](repeating: [], count: setups.count)
            for round in 0..<5 {   // alternate the order so drift affects every configuration
                for index in round % 2 == 0 ? Array(setups.indices) : setups.indices.reversed() {
                    runs[index].append(autoreleasepool { sample(size, setups[index].1) })
                }
            }
            for (index, setup) in setups.enumerated() {
                let wall = runs[index].map(\.0).sorted()[2], p95 = runs[index].map(\.1).sorted()[2], peak = runs[index].map(\.2).max()!
                let ratio = zip(runs[index], runs[0]).map { $0.0 / $1.0 }.sorted()[2]
                out["\(size.0)x\(size.1)/\(setup.0)"] = ["wallMsPerStep": wall, "p95FrameMs": p95, "ratioToPlain": ratio, "peakAllocatedBytes": peak]
                note(String(format: "%dx%d %@: %.3f ms per step, p95 frame %.3f ms, %.3f× plain, peak %d B", size.0, size.1, setup.0, wall, p95, ratio, peak))
            }
        }
        let data = try JSONSerialization.data(withJSONObject: ["combined": out, "thermalState": ProcessInfo.processInfo.thermalState.rawValue], options: [.sortedKeys])
        print("VISION-METRICS " + String(decoding: data, as: UTF8.self))
    }
}
