import UIKit
import XCTest

@MainActor
final class HUDUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    func testNamedSelectionAndPausedFieldChanges() {
        let fields = ["Dye concentration", "Pressure", "Velocity", "Vorticity"]
        for name in fields { XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 15)) }
        assertSelected("Dye concentration", among: fields)

        tap(app.buttons["Vorticity"])
        assertSelected("Vorticity", among: fields)

        tap(app.buttons["Pause simulation"])
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        tap(app.buttons["Pressure"])
        assertSelected("Pressure", among: fields)
        XCTAssertTrue(app.buttons["Resume simulation"].exists)

        tap(app.buttons["Resume simulation"])
        XCTAssertTrue(app.buttons["Pause simulation"].exists)
        assertSelected("Pressure", among: fields)
    }

    func testCanvasDoubleTapUpdatesHUDWithoutBreakingFieldSelection() {
        let fields = ["Dye concentration", "Pressure", "Velocity", "Vorticity"]
        XCTAssertTrue(app.buttons["Dye concentration"].waitForExistence(timeout: 15))
        // A point in the upper-left canvas is outside the lower-trailing HUD.
        let canvasPoint = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2))
        canvasPoint.doubleTap()
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        assertSelected("Dye concentration", among: fields)

        tap(app.buttons["Velocity"])
        assertSelected("Velocity", among: fields)
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        app.buttons["Velocity"].doubleTap()
        XCTAssertTrue(app.buttons["Resume simulation"].exists, "HUD-origin double tap must not toggle canvas pause shortcut")
        tap(app.buttons["Resume simulation"])
        XCTAssertTrue(app.buttons["Pause simulation"].exists)
    }

    func testTuningStartsClosedWithSharedDefaultValues() {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.sliders["Force"].exists)
        tap(app.buttons["Show Tuning"])
        for (name, value) in [("Force", "50%"), ("Dye", "40%"), ("Swirl enhancement", "20%"), ("Dye fading", "17%"), ("Motion damping", "17%")] {
            let slider = app.sliders[name]
            XCTAssertTrue(slider.exists)
            XCTAssertEqual(slider.value as? String, value)
        }
    }

    func testTuningPersistsThroughFieldPauseAndCanvasGestures() {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 15))
        tap(app.buttons["Show Tuning"])
        let force = app.sliders["Force"]
        XCTAssertTrue(force.exists)
        reveal(force)
        force.adjust(toNormalizedSliderPosition: 0.75)
        let changed = force.value as? String
        XCTAssertNotEqual(changed, "50%")
        tap(app.buttons["Velocity"])
        tap(app.buttons["Pause simulation"])
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        XCTAssertTrue(app.buttons["Hide Tuning"].exists)
        tap(app.buttons["Hide Tuning"])
        XCTAssertFalse(app.sliders["Force"].exists)
        tap(app.buttons["Show Tuning"])
        XCTAssertEqual(app.sliders["Force"].value as? String, changed)
        app.buttons["Hide Tuning"].doubleTap()
        XCTAssertTrue(app.buttons["Resume simulation"].exists, "A HUD double tap must not toggle the canvas pause shortcut")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).doubleTap()
        XCTAssertTrue(app.buttons["Pause simulation"].exists, "Outside-HUD double tap must still resume")
    }

    func testLandscapeKeepsFadeAndPauseReachableInsideHUD() {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 15))
        tap(app.buttons["Show Tuning"])
        rotate(to: .landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        let fade = app.sliders["Dye fading"]
        reveal(fade)
        XCTAssertTrue(fade.isHittable, "Fade must be scroll-reachable in landscape")
        fade.adjust(toNormalizedSliderPosition: 0.8)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "17%"), object: fade)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        for _ in 0..<8 where !app.buttons["Pause simulation"].isHittable {
            app.scrollViews.firstMatch.swipeDown()
        }
        XCTAssertTrue(app.buttons["Pause simulation"].isHittable)
    }

    func testLandscapeClosedHudStillExposesAllFields() {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 15))
        rotate(to: .landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        for name in ["Dye concentration", "Pressure", "Velocity", "Vorticity"] {
            reveal(app.buttons[name])
            XCTAssertTrue(app.buttons[name].isHittable, "\(name) must be reachable in landscape")
        }
    }

    private func reveal(_ element: XCUIElement) {
        let scroll = app.scrollViews["controlsBody"]
        for _ in 0..<16 {
            let frame = element.frame, visible = scroll.frame.insetBy(dx: 0, dy: 2)
            if element.isHittable && ((frame.minY >= visible.minY && frame.maxY <= visible.maxY) || element.identifier.hasPrefix("transport.")) { return }
            let direction: CGFloat = frame.midY < visible.midY ? -1 : 1
            let distance = min(max(abs(frame.midY - visible.midY), 12), visible.height * 0.5)
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: direction > 0 ? 0.75 : 0.25))
            let end = start.withOffset(CGVector(dx: 0, dy: -direction * distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }
    private func tap(_ element: XCUIElement) { reveal(element); element.tap() }
    /// The compact view menu pinned beside the step counter.
    private func chooseView(_ title: String) {
        app.buttons["vision.view"].tap()
        let item = app.buttons[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "The view menu offers \(title)")
        item.tap()
        let chosen = NSPredicate(format: "value == %@", title)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: chosen, object: app.buttons["vision.view"])], timeout: 5), .completed)
    }
    private func rotate(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let landscape = orientation == .landscapeLeft || orientation == .landscapeRight
        var lastFrame = CGRect.zero
        var stableSince = Date()
        let settled = NSPredicate { [weak self] _, _ in
            guard let frame = self?.app.frame else { return false }
            guard landscape ? frame.width > frame.height : frame.height > frame.width else { return false }
            if frame != lastFrame { lastFrame = frame; stableSince = Date(); return false }
            return Date().timeIntervalSince(stableSince) > 0.5
        }
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 8) == .completed,
                      "Application must actually rotate before checking its layout; app frame: \(app.frame), window frame: \(app.windows.firstMatch.frame)")
    }
    private func chooseLesson(_ title: String) {
        app.buttons["experimentSelector"].tap()
        let lesson = app.buttons[title]
        let menu = app.collectionViews.firstMatch
        XCTAssertTrue(lesson.waitForExistence(timeout: 5) || menu.exists)
        // At large text sizes the menu scrolls and one swipe can pass an item: drag it to the middle of the visible part.
        for _ in 0..<10 where menu.exists {
            let visible = menu.frame.intersection(app.frame)
            guard lesson.exists else { menu.swipeUp(velocity: .slow); continue }
            let offset = visible.midY - lesson.frame.midY
            if lesson.isEnabled, visible.insetBy(dx: 0, dy: -1).contains(lesson.frame) || abs(offset) < visible.height / 6 { break }
            let start = menu.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: menu.frame.width / 2, dy: visible.midY - menu.frame.minY))
            let distance = max(-visible.height * 0.4, min(visible.height * 0.4, offset)), before = lesson.frame.midY
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: 250, thenHoldForDuration: 0.1)
            if menu.exists, lesson.exists, abs(lesson.frame.midY - before) < 1 { break } // the end of the menu
        }
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: lesson)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, "\(title) must be reachable in the experiment menu")
        lesson.tap()
        XCTAssertTrue(app.staticTexts["Step 0"].waitForExistence(timeout: 5))
    }
    // MARK: Fluid Lab A5 — speed and spin

    private func waitForLabel(_ id: String, containing fragment: String, timeout: TimeInterval = 8,
                              file: StaticString = #filePath, line: UInt = #line) {
        let element = app.staticTexts[id]
        let predicate = NSPredicate(format: "label CONTAINS %@", fragment)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(id) should contain “\(fragment)”; got \(element.exists ? element.label : "missing")", file: file, line: line)
    }

    func testOperatorPredictionAndMeasuredStep() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.switches["lab.probe.inspect"])
        tap(app.buttons["lab.probe.predictCore"])
        tap(app.buttons["lab.probe.core"])
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 0")
        tap(app.switches["vision.operators.show"])
        XCTAssertFalse(app.staticTexts["vision.operators.values"].exists)
        tap(app.segmentedControls["vision.operators.predict"].buttons["Spin"])
        waitForLabel("vision.operators.values", containing: "stored -0.12225")
        waitForLabel("vision.operators.values", containing: "no projection yet")
        waitForLabel("vision.operators.result", containing: "Need one more step")
        app.buttons["transport.step"].tap()
        waitForLabel("vision.operators.values", containing: "Step 1")
        waitForLabel("vision.operators.result", containing: "cells/step²")
        tap(app.buttons["vision.operators.term.4"])
        waitForLabel("vision.operators.result", containing: "Divergence before")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 1")
    }

    func testProbeComparesCoreAndRimAtOneStepWithoutChangingTheScene() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        let inspect = app.switches["lab.probe.inspect"]
        tap(inspect)
        waitForLabel("lab.probe.prompt", containing: "tiny wheel")
        tap(app.buttons["lab.probe.predictCore"])
        tap(app.buttons["lab.probe.core"])
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 0")
        waitForLabel("lab.probe.compact", containing: "Clockwise spin")
        tap(app.buttons["lab.probe.pin"])
        waitForLabel("lab.probe.pinned", containing: "A (double ring) · cell (89, 127) · step 0")
        tap(app.buttons["lab.probe.rim"])
        waitForLabel("lab.probe.readout", containing: "cell (63, 127) · step 0")
        waitForLabel("lab.probe.comparison", containing: "Fast motion is not the same as spin.")
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); capture.name = "iOS-probe-core-rim"; capture.lifetime = .keepAlways; add(capture)
        tap(app.buttons["lab.probe.advance"])
        waitForLabel("lab.probe.prompt", containing: "Speed measures motion past a point")
        tap(app.switches["lab.probe.calculation"])
        waitForLabel("lab.probe.calculationText", containing: "ω ≈")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0", "Inspecting never advances the lesson")
        // A canvas tap selects a cell without adding dye or stepping.
        let canvas = app.images["lessonCanvas"]
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        waitForLabel("lab.probe.compact", containing: "B (")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
        app.buttons["transport.step"].tap()
        XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
        waitForLabel("lab.probe.pinned", containing: "A: none pinned")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.buttons["transport.pause"].isHittable)
            waitForLabel("lab.probe.compact", containing: "B (")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "iOS-probe-\(orientation.rawValue)"; shot.lifetime = .keepAlways; add(shot)
        }
        app.buttons["transport.restart"].tap()
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
        tap(inspect)
        XCTAssertFalse(app.staticTexts["lab.probe.compact"].exists && app.staticTexts["lab.probe.compact"].isHittable,
                       "Leaving Inspect dismisses the readout")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
    }

    func testProbeOppositeRotationRetry() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.buttons["experimentAdjustment"])
        app.buttons["Opposite rotation"].tap()
        tap(app.switches["lab.probe.inspect"])
        let vortex = app.segmentedControls["lab.probe.vortex"]
        reveal(vortex); vortex.buttons["Right vortex"].tap()
        tap(app.buttons["lab.probe.core"])
        waitForLabel("lab.probe.readout", containing: "cell (166, 127)")
        waitForLabel("lab.probe.compact", containing: "Anticlockwise spin")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
    }

    // MARK: Fluid Lab B4/C3 — grid, paths and circulation

    private func shot(_ name: String) {
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "iOS-lab-\(name)"; capture.lifetime = .keepAlways; add(capture)
    }
    private func steps(_ count: Int) {
        let step = app.buttons["transport.step"]
        let before = Int(app.staticTexts["stepCount"].label.dropFirst(5)) ?? 0
        for _ in 0..<count { step.tap() }
        XCTAssertTrue(app.staticTexts["Step \(before + count)"].waitForExistence(timeout: 10))
    }

    /// V1 first-delivery journey on iPhone/iPad, in portrait and landscape: stir a vortex in Free Play, pause,
    /// compare local spin, measure circulation, release a grid and step once; views and Hide panels are reversible.
    func testFreePlayFirstDeliveryJourneyAndReversibleViews() {
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            app.terminate(); app.launch()
            rotate(to: orientation)
            defer { XCUIDevice.shared.orientation = .portrait }
            XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["vision.view"].isHittable, "The view choice is pinned with the transport")
            XCTAssertTrue(app.buttons["vision.panels.hide"].isHittable, "Hide panels is pinned with the transport")
            XCTAssertFalse(app.switches["lab.grid.show"].exists, "Explore keeps the instruments out of the way")
            let window = app.windows.firstMatch
            let point = CGVector(dx: 0.3, dy: 0.17)
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.17))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: point), withVelocity: .slow, thenHoldForDuration: 0.05)
            app.buttons["transport.pause"].tap()
            XCTAssertTrue(app.buttons["transport.step"].isEnabled)
            let paused = app.staticTexts["stepCount"].label
            let next = "Step \((Int(paused.dropFirst(5)) ?? 0) + 1)"
            chooseView("Investigate")
            XCTAssertTrue(app.switches["lab.grid.show"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["stepCount"].label, paused, "Changing view never steps")
            tap(app.switches["lab.probe.inspect"])
            window.coordinate(withNormalizedOffset: point).tap()
            waitForLabel("lab.probe.readout", containing: "· " + paused.lowercased())
            tap(app.switches["vision.operators.show"])
            waitForLabel("vision.operators.values", containing: "tr J")
            waitForLabel("vision.operators.result", containing: "Need one more step")
            tap(app.buttons["vision.operators.term.4"])
            XCTAssertTrue(app.staticTexts["vision.operators.key"].exists)
            XCTAssertEqual(app.staticTexts["stepCount"].label, paused)
            tap(app.switches["vision.operators.show"])
            tap(app.switches["lab.loop.show"])
            waitForLabel("lab.loop.readout", containing: "∮ u·dl")
            tap(app.switches["lab.grid.show"])
            waitForLabel("lab.grid.readout", containing: "A/A₀ = 1.000")
            tap(app.buttons["vision.grid.release"])
            waitForLabel("lab.grid.released", containing: "Released")
            XCTAssertEqual(app.staticTexts["stepCount"].label, paused, "Release never resets or steps the fluid")
            shot("first-delivery-\(orientation.rawValue)")
            app.buttons["transport.step"].tap()
            XCTAssertTrue(app.staticTexts[next].waitForExistence(timeout: 10))
            waitForLabel("lab.loop.readout", containing: next)
            chooseView("Learn")
            XCTAssertTrue(app.staticTexts["vision.learn.heading"].waitForExistence(timeout: 5))
            chooseView("Investigate")
            XCTAssertTrue(app.switches["lab.grid.show"].waitForExistence(timeout: 5), "Returning keeps the instruments")
            app.buttons["vision.panels.hide"].tap()
            XCTAssertFalse(app.switches["lab.grid.show"].isHittable, "Hide panels leaves only the toolbar")
            XCTAssertTrue(app.buttons["transport.pause"].isHittable)
            app.buttons["vision.panels.hide"].tap()
            chooseView("Explore")
            XCTAssertEqual(app.staticTexts["stepCount"].label, next)
        }
    }

    func testMaterialGridJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Stretching dye by stirring")
        tap(app.switches["lab.grid.show"])
        waitForLabel("lab.grid.prompt", containing: "what happens to its area")
        XCTAssertFalse(app.staticTexts["lab.grid.readout"].exists, "The reading waits for a prediction")
        tap(app.buttons["lab.grid.predict.1"])
        waitForLabel("lab.grid.readout", containing: "Cell (4, 4) · step 0")
        steps(10)
        waitForLabel("lab.grid.readout", containing: "step 10")
        tap(app.buttons["lab.grid.cell.down"])
        waitForLabel("lab.grid.readout", containing: "Cell (4, 5) · step 10")
        tap(app.switches["lab.grid.select"])
        app.images["lessonCanvas"].coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.32)).tap()
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 10", "Selecting never steps")
        let selected = NSPredicate(format: "NOT (label CONTAINS 'Cell (4, 5)')")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: app.staticTexts["lab.grid.readout"])], timeout: 5),
                       .completed, "A tap selects the cell under the finger")
        let style = app.segmentedControls["lab.style.choice"]
        reveal(style); style.buttons["Ink"].tap()
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 10", "Style never reseeds")
        shot("grid-ink")
        tap(app.switches["lab.grid.why"])
        waitForLabel("lab.grid.whyText", containing: "within a few percent")
    }

    func testPrescribedReturn() {
        let id = "vision.prescribed."
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout:15))
        tap(app.buttons["Pause simulation"])
        let before = app.staticTexts["stepCount"].label
        tap(app.buttons[id+"open"])
        waitForLabel(id+"roots",containing:"centre")
        tap(app.buttons[id+"preset.4"])
        waitForLabel(id+"question",containing:"stripe")
        tap(app.switches[id+"instruments"])
        waitForLabel(id+"integral",containing:"curl integral")
        tap(app.buttons[id+"step"])
        waitForLabel(id+"clock",containing:"0.0083")
        let control = app.segmentedControls[id+"observer"]
        reveal(control); control.buttons["Ride parcel"].tap()
        waitForLabel(id+"probe",containing:"Parcel")
        tap(app.buttons[id+"reverse"])
        waitForLabel(id+"error",containing:"Survivor RMS")
        tap(app.buttons[id+"preset.1"])
        waitForLabel(id+"roots",containing:"saddle")
        tap(app.buttons[id+"apply"])
        waitForLabel(id+"roots",containing:"saddle")
        tap(app.buttons[id+"diffuse"])
        waitForLabel(id+"clock",containing:"0.25 P")
        tap(app.buttons[id+"close"])
        XCTAssertEqual(app.staticTexts["stepCount"].label,before)
    }

    func testInkPlaybackAndEngraving() {
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout:15))
        tap(app.buttons["Pause simulation"])
        let original = app.staticTexts["stepCount"].label
        func choose(_ id: String, _ title: String) {
            let control = app.segmentedControls[id]
            reveal(control); control.buttons[title].tap()
        }
        choose("vision.playback.rate","¼×")
        tap(app.switches["vision.ink.show"])
        waitForLabel("vision.ink.result",containing:"no dye")
        tap(app.buttons["vision.ink.ribbons"])
        waitForLabel("vision.ink.result",containing:"Overlap: 0")
        choose("vision.ink.bloom","Half")
        choose("vision.ink.view","B only")
        choose("vision.ink.channel","Amber B")
        tap(app.buttons["vision.ink.clear"])
        waitForLabel("vision.ink.result",containing:"no dye")
        tap(app.switches["vision.ink.show"])
        choose("lab.style.choice","Engraved")
        waitForLabel("vision.lic.quality",containing:"Paused")
        XCTAssertEqual(app.staticTexts["stepCount"].label,original)
        tap(app.buttons["Resume simulation"])
        waitForLabel("vision.lic.quality",containing:"Moving")
    }

    func testQuantitativeFields() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout:15))
        chooseLesson("Two interacting vortices")
        tap(app.switches["vision.fields.show"])
        waitForLabel("vision.fields.legend",containing:"Step 0:")
        tap(app.buttons["vision.fields.quantity.4"])
        waitForLabel("vision.fields.legend",containing:"1/step²")
        tap(app.buttons["vision.fields.halve"])
        waitForLabel("vision.fields.legend",containing:"Clipped:")
        tap(app.switches["vision.fields.contours"])
        XCTAssertEqual(app.staticTexts["stepCount"].label,"Step 0")
    }

    func testHistoryCursorTracksAcceptedSteps() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.switches["vision.history.show"])
        steps(2)
        waitForLabel("vision.history.readout", containing: "Step 2:")
        tap(app.buttons["vision.history.previous"])
        waitForLabel("vision.history.readout", containing: "Step 1:")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 2")
    }

    func testStreamlineAndTrailJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Dye carried by a flow")
        tap(app.switches["lab.paths.streamline"])
        tap(app.switches["lab.paths.trail"])
        tap(app.switches["vision.streak.show"])
        waitForLabel("vision.streak.count", containing: "Releases retained: 1.")
        tap(app.buttons["lab.paths.predict.0"])
        steps(15)
        waitForLabel("lab.paths.readout", containing: "Step 15")
        waitForLabel("lab.paths.readout", containing: "Trail since step 0")
        tap(app.switches["lab.paths.place"])
        app.images["lessonCanvas"].coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).tap()
        waitForLabel("lab.paths.readout", containing: "Trail since step 15")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 15", "Placing the seed never steps")
        shot("paths-seed")
        tap(app.switches["lab.paths.why"])
        waitForLabel("lab.paths.whyText", containing: "frozen at this step")
    }

    func testCirculationJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.buttons["experimentAdjustment"])
        app.buttons["Opposite rotation"].tap()
        tap(app.switches["lab.loop.show"])
        waitForLabel("lab.loop.prompt", containing: "Opposite rotation")
        let preset = app.segmentedControls["lab.loop.preset"]
        reveal(preset); preset.buttons["Both cores"].tap()
        XCTAssertFalse(app.staticTexts["lab.loop.readout"].exists, "No number before a prediction")
        tap(app.buttons["lab.loop.predict.2"])
        waitForLabel("lab.loop.readout", containing: "∮ u·dl = 0.00")
        waitForLabel("lab.loop.readout", containing: "One core alone: −125.")
        waitForLabel("lab.loop.feedback", containing: "as you predicted")
        shot("loop-opposite-both")
        tap(app.buttons["lab.loop.larger"])
        waitForLabel("lab.loop.readout", containing: "radius 66.0")
        tap(app.switches["lab.loop.calculation"])
        waitForLabel("lab.loop.calculationText", containing: "512 midpoint samples")
        tap(app.switches["vision.polygon.show"])
        tap(app.buttons["vision.polygon.rectangle"])
        waitForLabel("vision.polygon.result", containing: "Step 0")
        tap(app.buttons["vision.polygon.vertexRight"])
        waitForLabel("vision.polygon.result", containing: "absolute error")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0", "Measuring never steps")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.buttons["transport.pause"].isHittable)
            shot("loop-\(orientation.rawValue)")
        }
    }

    func testEquationExplorerJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        // The vortex lesson's first step has a clear divergence to correct (Stretching starts divergence-free).
        chooseLesson("Two interacting vortices")
        tap(app.switches["lab.projection.show"])
        waitForLabel("lab.projection.status", containing: "without changing the simulation")
        tap(app.buttons["lab.projection.capture.arm"])
        waitForLabel("lab.projection.status", containing: "Armed")
        tap(app.buttons["transport.step"])
        waitForLabel("lab.projection.status", containing: "Captured step 0 → 1.")
        XCTAssertFalse(app.staticTexts["lab.projection.readout"].exists, "No number before a prediction")
        tap(app.buttons["lab.projection.predict.2"])
        waitForLabel("lab.projection.readout", containing: "% removed")
        tap(app.buttons["lab.projection.stage.6"])
        waitForLabel("lab.projection.scale", containing: "Common scale for divergence")
        shot("projection-divergence-before")
        tap(app.buttons["lab.projection.stage.7"])
        let iterations = app.segmentedControls["lab.projection.iteration"]
        reveal(iterations); iterations.buttons["10"].tap()
        waitForLabel("lab.projection.stageReadout", containing: "Pressure after 10 iterations")
        shot("projection-pressure-10")
        tap(app.switches["lab.projection.why"])
        waitForLabel("lab.projection.whyText", containing: "not a calibrated viscosity")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 1", "Browsing never steps")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.buttons["transport.pause"].isHittable)
            waitForLabel("lab.projection.status", containing: "Captured step 0 → 1.")
            shot("projection-\(orientation.rawValue)")
        }
        tap(app.buttons["transport.restart"])
        waitForLabel("lab.projection.status", containing: "without changing the simulation")
        tap(app.switches["lab.projection.show"])
        XCTAssertFalse(app.buttons["lab.projection.capture.arm"].exists, "Closing hides the explorer")
    }

    func testCavityJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        tap(app.switches["lab.physical.show"])
        let before = app.staticTexts["stepCount"].label
        tap(app.buttons["lab.physical.more.3"])
        waitForLabel("lab.physical.units", containing: "Re = 100")
        tap(app.buttons["lab.physical.predict.0"])
        tap(app.buttons["lab.physical.step"])
        waitForLabel("lab.physical.readout", containing: "1 step ·")
        tap(app.buttons["lab.physical.run"])
        tap(app.buttons["lab.physical.pause"])
        tap(app.buttons["lab.physical.run"])
        waitForLabel("lab.physical.readout", containing: "t = 22.000 T · 18040 steps", timeout: 900)
        waitForLabel("lab.physical.readout", containing: "Main vortex near (0.616, 0.737)")
        waitForLabel("lab.physical.feedback", containing: "Consistent with the run")
        XCTAssertTrue(app.descendants(matching:.any)["lab.physical.plot"].exists)
        shot("cavity-finished")
        tap(app.buttons["lab.physical.restart"])
        waitForLabel("lab.physical.readout", containing: "No resolved vortex yet")
        tap(app.switches["lab.physical.show"])
        XCTAssertEqual(app.staticTexts["stepCount"].label,before)
    }

    func testMatchedScalesJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        tap(app.switches["lab.compare.show"])
        waitForLabel("lab.compare.swirl", containing: "B: zero swirl")
        let canvas = app.segmentedControls["lab.compare.view"]
        reveal(canvas); canvas.buttons["A − B"].tap()
        tap(app.switches["lab.compare.show"])
        tap(app.switches["lab.physical.show"])
        waitForLabel("lab.physical.readout", containing: "0 steps")
        let pair = app.segmentedControls["vision.physical.pair"]
        reveal(pair); pair.buttons["Resolution"].tap()
        waitForLabel("vision.physical.pair.summary", containing: "128²")
        tap(app.buttons["lab.physical.step"])
        waitForLabel("vision.physical.pair.summary", containing: "0.1 T")
        tap(app.switches["vision.spectrum.show"])
        waitForLabel("vision.spectrum.summary", containing: "Peak shell 1:")
    }

    func testPhysicalExperimentJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        tap(app.switches["lab.physical.show"])
        let freePlayStep = app.staticTexts["stepCount"].label
        waitForLabel("lab.physical.units", containing: "ν = 0.1 L²/T")
        waitForLabel("lab.physical.readout", containing: "t = 0.000 T · 0 steps")
        tap(app.switches["vision.stream.show"])
        waitForLabel("vision.stream.error",containing:"Streamlines at")
        tap(app.buttons["lab.physical.predict.0"])
        tap(app.buttons["lab.physical.run"])
        waitForLabel("lab.physical.readout", containing: "Finished at the verified end time", timeout: 90)
        waitForLabel("lab.physical.feedback", containing: "Consistent with the run")
        shot("physical-swirl")
        let experiment = app.segmentedControls["lab.physical.experiment"]
        reveal(experiment); experiment.buttons["Flow past a cylinder"].tap()
        waitForLabel("lab.physical.units", containing: "Re = UD/ν = 100")
        tap(app.buttons["lab.physical.run"])
        waitForLabel("lab.physical.readout", containing: "t = 2.", timeout: 90)
        tap(app.buttons["lab.physical.pause"])
        XCTAssertTrue(app.buttons["lab.physical.run"].waitForExistence(timeout: 5), "Pause is immediate")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            let canvas = app.images["lessonCanvas"], controls = app.otherElements["simulationControls"]
            XCTAssertTrue(canvas.waitForExistence(timeout: 5))
            XCTAssertFalse(canvas.frame.intersects(controls.frame), "The experiment canvas must not intersect controls")
            shot("physical-cylinder-\(orientation.rawValue)")
        }
        tap(app.buttons["lab.physical.restart"])
        waitForLabel("lab.physical.readout", containing: "t = 0.000 T · 0 steps")
        tap(app.switches["lab.physical.show"])
        XCTAssertFalse(app.buttons["lab.physical.run"].exists, "Closing hides the experiment")
        XCTAssertEqual(app.staticTexts["stepCount"].label, freePlayStep, "Free Play did not advance")
    }

    func testComparisonJourney() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.switches["lab.compare.show"])
        waitForLabel("lab.compare.setup", containing: "10 pressure iterations")
        let variable = app.segmentedControls["lab.compare.variable"]
        reveal(variable); variable.buttons["Rotation"].tap()
        waitForLabel("lab.compare.setup", containing: "opposite rotation")
        tap(app.buttons["lab.compare.predict.1"])
        waitForLabel("lab.compare.readout", containing: "Step 0 (latest")
        for _ in 0..<3 { tap(app.buttons["transport.step"]) }
        waitForLabel("lab.compare.readout", containing: "Step 3 (latest; both runs at step 3)")
        let views = app.segmentedControls["lab.compare.view"]
        reveal(views); views.buttons["A − B"].tap()
        waitForLabel("lab.compare.layout", containing: "Showing A − B.")
        shot("compare-difference")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.buttons["transport.pause"].isHittable)
            waitForLabel("lab.compare.readout", containing: "Step 3 (latest; both runs at step 3)")
            shot("compare-\(orientation.rawValue)")
        }
        tap(app.buttons["transport.restart"])
        waitForLabel("lab.compare.readout", containing: "Step 0 (latest")
        tap(app.switches["lab.compare.show"])
        XCTAssertTrue(app.switches["lab.loop.show"].waitForExistence(timeout: 5), "Tools return after the comparison")
    }

    // MARK: V10 — combined laboratory

    /// The number after `prefix` in a readout, such as the ∮ of a polygon.
    private func value(after prefix: String, in id: String) -> Double? {
        guard let tail = app.staticTexts[id].label.components(separatedBy: prefix).dropFirst().first else { return nil }
        return Double(tail.replacingOccurrences(of: "−", with: "-").prefix { "-0123456789.".contains($0) })
    }
    private func pressureRange() -> String? {
        app.staticTexts["vision.fields.legend"].label.components(separatedBy: ": ").dropFirst().first?.components(separatedBy: " pressure").first
    }

    /// Probe, magnifier, polygon cancellation and locked pressure contours share one step of one scene.
    func testInstrumentsAgreeOnOneSharedStep() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.buttons["experimentAdjustment"]); app.buttons["Opposite rotation"].tap()
        tap(app.switches["lab.probe.inspect"]); tap(app.buttons["lab.probe.core"])
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 0")
        tap(app.switches["lab.loop.show"]); tap(app.switches["vision.polygon.show"]); tap(app.buttons["vision.polygon.rectangle"])
        waitForLabel("vision.polygon.result", containing: "Step 0")
        XCTAssertLessThan(abs(value(after: "∮ u·dl = ", in: "vision.polygon.result") ?? .infinity), 1,
                          "Opposite cores cancel: \(app.staticTexts["vision.polygon.result"].label)")
        app.buttons["transport.step"].tap()
        tap(app.switches["vision.fields.show"]); tap(app.buttons["vision.fields.quantity.1"])
        waitForLabel("vision.fields.legend", containing: "Step 1: ")
        waitForLabel("vision.fields.legend", containing: "positive solid, negative dashed")
        let range = app.segmentedControls["vision.fields.range"]
        reveal(range); range.buttons["Lock"].tap()
        waitForLabel("vision.fields.legend", containing: "Step 1: ")
        let locked = pressureRange()
        XCTAssertNotNil(locked)
        steps(3)
        waitForLabel("vision.fields.legend", containing: "Step 4: ")
        XCTAssertEqual(pressureRange(), locked, "A locked pressure scale keeps its range as the field changes")
        waitForLabel("vision.polygon.result", containing: "Step 4")
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 4")
        shot("v10-shared-step")
    }

    /// The pinned transport drives the experiment on screen; Free Play waits, and a rotation meanwhile is applied to it.
    func testCoveringSessionsHoldFreePlayThroughTransportAndRotation() {
        rotate(to: .portrait)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        app.buttons["transport.pause"].tap()
        chooseView("Investigate")
        tap(app.switches["lab.grid.show"])
        waitForLabel("lab.grid.readout", containing: "A/A₀ = 1.000")
        let held = app.staticTexts["stepCount"].label
        tap(app.switches["lab.physical.show"])
        waitForLabel("lab.physical.readout", containing: "0 steps")
        XCTAssertEqual(app.buttons["transport.restart"].label, "Restart experiment")
        app.buttons["transport.step"].tap()
        waitForLabel("lab.physical.readout", containing: "1 step ·")
        app.buttons["transport.pause"].tap()
        waitForLabel("lab.physical.readout", containing: "Finished at the verified end time", timeout: 90)
        XCTAssertFalse(app.buttons["transport.pause"].isEnabled || app.buttons["transport.step"].isEnabled, "A finished run offers only Restart")
        app.buttons["transport.restart"].tap()
        waitForLabel("lab.physical.readout", containing: "0 steps")
        tap(app.switches["lab.physical.show"])
        XCTAssertEqual(app.staticTexts["stepCount"].label, held, "The physical transport never touched Free Play")
        tap(app.buttons["vision.prescribed.open"])
        waitForLabel("vision.prescribed.roots", containing: "centre")
        app.buttons["transport.step"].tap()
        waitForLabel("vision.prescribed.clock", containing: "0.0083")
        rotate(to: .landscapeLeft)
        tap(app.buttons["vision.prescribed.close"])
        XCTAssertEqual(app.staticTexts["stepCount"].label, held)
        waitForLabel("vision.input.notice", containing: "Grid resized to")
        waitForLabel("lab.grid.readout", containing: "A/A₀ = 1.000")
        steps(1)
        shot("v10-covered-rotation")
    }

    func testBackgroundHoldsThePausedInvestigation() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Two interacting vortices")
        tap(app.switches["lab.probe.inspect"]); tap(app.buttons["lab.probe.core"])
        steps(2)
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 2")
        let reading = app.staticTexts["lab.probe.readout"].label
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.wait(for: .runningBackgroundSuspended, timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 2")
        waitForLabel("lab.probe.readout", containing: "cell (89, 127) · step 2")
        XCTAssertEqual(app.staticTexts["lab.probe.readout"].label, reading, "The reading survives the background unchanged")
        steps(1)
        waitForLabel("lab.probe.readout", containing: "step 3")
    }

    /// At the largest text size the pinned controls stay usable and every instrument is reachable by scrolling.
    func testLargeTextKeepsInstrumentsReachable() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            rotate(to: orientation)
            chooseLesson("Two interacting vortices")
            for id in ["transport.pause", "transport.step", "transport.restart", "vision.view", "vision.panels.hide"] {
                XCTAssertTrue(app.buttons[id].isHittable, "\(id) must stay reachable in \(orientation.rawValue)")
            }
            tap(app.switches["lab.probe.inspect"])
            XCTAssertEqual(app.switches["lab.probe.inspect"].value as? String, "1")
            let body = app.scrollViews["controlsBody"].frame, grid = app.switches["lab.grid.show"]
            XCTAssertGreaterThan(body.height, 80, "The instruments need room to scroll at the largest text size")
            tap(grid)
            XCTAssertGreaterThan(grid.frame.width, 50, "A long label must not squeeze its switch")
            XCTAssertLessThanOrEqual(grid.frame.maxX, body.maxX + 0.5, "The switch must not be clipped")
            waitForLabel("lab.grid.readout", containing: "A/A₀ = 1.000")
            app.buttons["vision.panels.hide"].tap()
            XCTAssertFalse(app.switches["lab.grid.show"].isHittable)
            XCTAssertTrue(app.buttons["transport.step"].isHittable && app.buttons["vision.panels.hide"].isHittable)
            app.buttons["vision.panels.hide"].tap()
            shot("v10-large-text-\(orientation.rawValue)")
        }
    }

    /// Runs only when the simulator's Reduce Motion setting is on.
    func testReduceMotionKeepsEngravingPausedOnly() throws {
        try XCTSkipUnless(UIAccessibility.isReduceMotionEnabled, "Turn on Reduce Motion in the simulator to run this journey")
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout: 15))
        chooseView("Investigate")
        let style = app.segmentedControls["lab.style.choice"]
        reveal(style); style.buttons["Engraved"].tap()
        waitForLabel("vision.lic.quality", containing: "Reduce Motion is on")
        app.buttons["transport.pause"].tap()
        waitForLabel("vision.lic.quality", containing: "Paused · full quality")
    }

    func testEveryLessonWorkflowAndSquareLayout() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        for (index, title) in ["Dye carried by a flow", "Two interacting vortices", "Stretching dye by stirring"].enumerated() {
            chooseLesson(title)
            app.buttons["transport.step"].tap()
            XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
            tap(app.buttons["field.1"])
            XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 1")
            let particles = app.switches["overlay.1"]
            reveal(particles)
            if particles.value as? String == "0" { particles.tap() }
            let trails = app.switches["overlay.2"]
            reveal(trails)
            XCTAssertTrue(trails.isEnabled)
            trails.tap()
            XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 1")
            app.buttons["transport.restart"].tap()
            XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
            XCTAssertEqual(app.buttons["field.1"].value as? String, "Selected")
            tap(app.buttons["experimentAdjustment"])
            let choice = ["1.5 cells per step", "Opposite rotation", "Strong"][index]
            app.buttons[choice].tap()
            XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
            app.buttons["transport.pause"].tap(); XCTAssertFalse(app.buttons["transport.step"].isEnabled)
            app.buttons["transport.pause"].tap(); XCTAssertTrue(app.buttons["transport.step"].isEnabled)
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                rotate(to: orientation)
                let canvas = app.images["lessonCanvas"], controls = app.otherElements["simulationControls"]
                XCTAssertTrue(canvas.waitForExistence(timeout: 5))
                XCTAssertEqual(canvas.frame.width, canvas.frame.height, accuracy: 1)
                XCTAssertFalse(canvas.frame.intersects(controls.frame), "Lesson canvas must not intersect controls")
                XCTAssertTrue(app.buttons["transport.pause"].isHittable)
                let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); capture.name = "iOS-lesson-\(index)-\(orientation.rawValue)"; capture.lifetime = .keepAlways; add(capture)
            }
            rotate(to: .portrait)
        }
        app.buttons["experimentSelector"].tap(); app.buttons["Free Play"].tap()
        XCTAssertFalse(app.buttons["transport.step"].isEnabled)
    }

    func testStartingOutlineControlFollowsDyeLessonTransport() {
        let outline = app.switches["overlay.startingOutline"]
        XCTAssertFalse(outline.exists)
        chooseLesson("Dye carried by a flow")
        reveal(outline)
        XCTAssertFalse(outline.isEnabled)

        app.buttons["transport.step"].tap()
        XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(outline.isEnabled)
        XCTAssertEqual(outline.value as? String, "0")
        outline.tap()
        XCTAssertEqual(outline.value as? String, "1")
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 1")

        app.buttons["transport.pause"].tap()
        XCTAssertFalse(outline.isEnabled)
        app.buttons["transport.pause"].tap()
        XCTAssertTrue(outline.isEnabled)
        XCTAssertEqual(outline.value as? String, "1")

        tap(app.buttons["field.1"])
        XCTAssertFalse(outline.exists)
        tap(app.buttons["field.0"])
        reveal(outline)
        XCTAssertEqual(outline.value as? String, "1")
        app.buttons["transport.restart"].tap()
        XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
        XCTAssertFalse(outline.isEnabled)

        chooseLesson("Stretching dye by stirring")
        reveal(outline)
        XCTAssertEqual(outline.value as? String, "0")
        XCTAssertFalse(outline.isEnabled)
        chooseLesson("Two interacting vortices")
        XCTAssertFalse(outline.exists)
    }

    func testFreePlayPreviewDismissesOnFirstTapAndDoesNotReturn() throws {
        app.terminate()
        app.launchArguments += ["--free-play-preview-reduce-motion"]
        app.launch()
        let preview = app.images["lessonCanvas"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let still = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        still.name = "iPhone Free Play Reduce Motion still"
        still.lifetime = .keepAlways
        add(still)

        let scroll = app.scrollViews["controlsBody"]
        scroll.swipeUp()
        XCTAssertTrue(preview.exists, "Scrolling the controls must preserve the preview")
        let contact = CGVector(dx: 0.24, dy: 0.20)
        app.coordinate(withNormalizedOffset: contact).tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        let window = app.windows.firstMatch
        var hasDye = false
        for _ in 0..<8 {
            if try dyeNear(contact, in: window.screenshot()) {
                hasDye = true
                break
            }
        }
        XCTAssertTrue(hasDye, "The tap that dismissed the preview must deposit blue dye in the live canvas")
        app.buttons["transport.restart"].tap()
        XCTAssertFalse(preview.exists)
        chooseLesson("Dye carried by a flow")
        app.buttons["experimentSelector"].tap()
        app.buttons["Free Play"].tap()
        XCTAssertFalse(preview.exists)
    }

    func testFirstFreePlayDragDepositsDyeAtItsStart() throws {
        let preview = app.images["lessonCanvas"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let start = CGVector(dx: 0.23, dy: 0.17)
        let end = CGVector(dx: 0.68, dy: 0.24)
        // The first contact (which also dismisses the launch preview) is held still before any drag, so the
        // dye it deposits is checked before a drag's flow can carry it away from the start point.
        app.coordinate(withNormalizedOffset: start).press(forDuration: 0.5)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        app.buttons["transport.pause"].tap()
        let first = app.windows.firstMatch.screenshot()
        attach(first, "First Free Play contact")
        XCTAssertTrue(try dyeNear(start, in: first), "The first contact must leave dye at its starting point")

        // A drag from the same start then carries dye along the stroke to its end.
        app.buttons["transport.pause"].tap()
        app.coordinate(withNormalizedOffset: start).press(
            forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: end),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        app.buttons["transport.pause"].tap()
        let dragged = app.windows.firstMatch.screenshot()
        attach(dragged, "First Free Play drag")
        XCTAssertTrue(try dyeNear(end, in: dragged), "The drag must carry dye to the end of the stroke")
    }

    private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
        let capture = XCTAttachment(screenshot: screenshot)
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func dyeNear(_ point: CGVector, in screenshot: XCUIScreenshot) throws -> Bool {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let x = Double(image.width) * point.dx
        let y = Double(image.height) * point.dy
        let crop = try XCTUnwrap(image.cropping(to: CGRect(x: x - 20, y: y - 20, width: 40, height: 40)))
        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        return try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                bytesPerRow: 16 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return stride(from: 0, to: bytes.count, by: 4).contains { offset in
                // The dye scale runs black → deep blue (0.02, 0.32, 0.85) → pale cyan (0.8, 1, 1), so dye always has blue
                // well above red; black, white and grey never do. Comparing blue with green would reject the densest dye,
                // where the two are within a few levels and colour-space conversion decides the order.
                let blue = Int(bytes[offset + 2])
                return blue > Int(bytes[offset]) + 20
            }
        }
    }

    func testExperimentMenuRemainsTwoDOnly() {
        rotate(to: .portrait)
        let selector = app.buttons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 15))
        selector.tap()

        for title in ["Free Play", "Dye carried by a flow", "Two interacting vortices", "Stretching dye by stirring"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5), "The existing 2D mode \(title) must remain available")
        }
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "iOS illustrated experiment chooser"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertFalse(app.buttons["3D Dye Advection"].exists)
        XCTAssertFalse(app.staticTexts["3D"].exists)

        app.buttons["Dye carried by a flow"].tap()
        XCTAssertTrue(app.staticTexts["Step 0"].waitForExistence(timeout: 5))
        app.buttons["transport.step"].tap()
        XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))

        selector.tap()
        XCTAssertTrue(app.buttons["Free Play"].waitForExistence(timeout: 5))
        app.buttons["Free Play"].tap()
        XCTAssertFalse(app.buttons["transport.step"].isEnabled)
    }

    func testLessonCompletion() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        chooseLesson("Dye carried by a flow"); app.buttons["transport.pause"].tap()
        XCTAssertTrue(app.staticTexts["Experiment complete. Restart to compare."].waitForExistence(timeout: 45))
        XCTAssertFalse(app.buttons["transport.step"].isEnabled); XCTAssertFalse(app.buttons["transport.pause"].isEnabled)
        app.buttons["transport.restart"].tap(); XCTAssertTrue(app.buttons["transport.step"].isEnabled)
    }
    func testLargeTextLessonLayout() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        rotate(to: .landscapeLeft)
        chooseLesson("Stretching dye by stirring")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            rotate(to: orientation)
            XCTAssertTrue(app.buttons["transport.step"].isHittable)
            let controls = app.otherElements["simulationControls"]
            let restart = app.buttons["transport.restart"]
            XCTAssertEqual(restart.label, "Restart experiment")
            let restartText = restart.staticTexts["Restart"]
            let stepText = app.buttons["transport.step"].staticTexts["Step"]
            XCTAssertTrue(restartText.exists && stepText.exists)
            XCTAssertLessThanOrEqual(restartText.frame.height, stepText.frame.height + 1,
                                     "Restart should remain on one line at the largest text size")
            for identifier in ["experimentSelector", "transport.pause", "transport.step", "transport.restart"] {
                let button = app.buttons[identifier]
                XCTAssertTrue(controls.frame.contains(button.frame), "Pinned controls must fit inside their panel")
                for title in button.staticTexts.allElementsBoundByIndex {
                    XCTAssertTrue(button.frame.insetBy(dx: -1, dy: -1).contains(title.frame), "Button text must fit without overlapping adjacent controls")
                }
            }
            XCTAssertFalse(app.images["lessonCanvas"].frame.intersects(app.otherElements["simulationControls"].frame))
            let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); capture.name = "iOS-large-text-\(orientation.rawValue)"; capture.lifetime = .keepAlways; add(capture)
        }
        XCUIDevice.shared.orientation = .portrait
    }

    func testLessonPresentationInBothOrientations() {
        XCTAssertTrue(app.buttons["experimentSelector"].waitForExistence(timeout: 15))
        for (index, title) in ["Dye carried by a flow", "Two interacting vortices", "Stretching dye by stirring"].enumerated() {
            rotate(to: .portrait)
            chooseLesson(title)
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                rotate(to: orientation)
                XCTAssertEqual(app.staticTexts["stepCount"].label, "Step 0")
                let canvas = app.images["lessonCanvas"], controls = app.otherElements["simulationControls"]
                XCTAssertEqual(canvas.frame.width, canvas.frame.height, accuracy: 1)
                XCTAssertFalse(canvas.frame.intersects(controls.frame))
                XCTAssertTrue(app.buttons["transport.step"].isHittable)
                let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                capture.name = "lesson-presentation-\(index)-\(orientation.rawValue)"
                capture.lifetime = .keepAlways; add(capture)
            }
        }
        rotate(to: .portrait)
    }

    private func assertSelected(_ expected: String, among fields: [String], file: StaticString = #filePath, line: UInt = #line) {
        for name in fields {
            XCTAssertEqual(app.buttons[name].value as? String, name == expected ? "Selected" : "Not selected", file: file, line: line)
        }
    }
}
