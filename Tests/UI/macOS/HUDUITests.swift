import AppKit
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
        for name in fields { XCTAssertTrue(app.checkBoxes[name].waitForExistence(timeout: 10)) }
        assertSelected("Dye concentration", among: fields)

        app.checkBoxes["Vorticity"].click()
        assertSelected("Vorticity", among: fields)

        app.buttons["Pause simulation"].click()
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        app.checkBoxes["Pressure"].click()
        assertSelected("Pressure", among: fields)
        XCTAssertTrue(app.buttons["Resume simulation"].exists)

        app.buttons["Resume simulation"].click()
        XCTAssertTrue(app.buttons["Pause simulation"].exists)
        assertSelected("Pressure", among: fields)
    }

    func testCanvasShortcutsKeepControlsInSync() {
        let fields = ["Dye concentration", "Pressure", "Velocity", "Vorticity"]
        XCTAssertTrue(app.checkBoxes["Dye concentration"].waitForExistence(timeout: 10))
        // The floating panel can cover the chosen canvas point and keep an NSControl
        // as first responder. Dismiss it before focusing the Metal view explicitly.
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        canvas.typeKey("s", modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        assertSelected("Pressure", among: fields)

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        canvas.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
    }

    func testFocusedExperimentSpaceDoesNotPauseCanvas() {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click(); selector.menuItems["Free Play"].click()
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
    }

    func testTuningDisclosureAndDefaultValuesSurvivePauseAndReopen() {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.sliders["Force"].exists)
        app.buttons["Show Tuning"].click()
        for (name, value) in [("Force", "50%"), ("Dye", "40%"), ("Swirl enhancement", "20%"), ("Dye fading", "17%"), ("Motion damping", "17%")] {
            let slider = app.sliders[name]
            XCTAssertTrue(slider.exists, "\(name) must be visible in Tuning")
            XCTAssertEqual(slider.value as? String, value)
        }
        app.buttons["Pause simulation"].click()
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        let force = app.sliders["Force"]
        XCTAssertTrue(force.isHittable, "Force slider frame: \(force.frame); window: \(app.windows.firstMatch.frame)")
        force.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).click()
        let adjusted = force.value as? String
        XCTAssertNotEqual(adjusted, "50%")
        app.buttons["Hide Tuning"].click()
        XCTAssertFalse(force.exists)
        app.buttons["Show Tuning"].click()
        XCTAssertEqual(app.sliders["Force"].value as? String, adjusted)
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
    }

    func testTuningRemainsOpenAfterCanvasAndFieldChanges() throws {
        XCTAssertTrue(app.buttons["Show Tuning"].waitForExistence(timeout: 10))
        app.buttons["Show Tuning"].click()
        app.checkBoxes["Velocity"].click()
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let panel = app.windows["Simulation Controls"].frame
        let contact = try XCTUnwrap([0.8, 0.2].first { fraction in
            !panel.contains(CGPoint(x: canvas.frame.minX + canvas.frame.width * fraction, y: canvas.frame.midY))
        })
        canvas.coordinate(withNormalizedOffset: CGVector(dx: contact, dy: 0.5)).click()
        XCTAssertTrue(app.buttons["Hide Tuning"].exists)
        XCTAssertTrue(app.sliders["Dye fading"].exists)
        XCTAssertEqual(app.checkBoxes["Velocity"].value as? String, "Selected")
    }

    func testFloatingPanelReopensWithoutChangingState() {
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let canvasFrame = canvas.frame
        app.checkBoxes["Pressure"].click()
        app.buttons["Pause simulation"].click()
        XCTAssertEqual(canvas.frame, canvasFrame)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Resume simulation"].exists)
        XCTAssertEqual(app.checkBoxes["Pressure"].value as? String, "Selected")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertFalse(panel.exists)
    }

    /// LES-06: Window > Minimize must work while the Simulation Controls panel is key.
    func testPanelKeyMinimizeMinimizesCanvas() throws {
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        // Clicking a panel control makes the panel the key window.
        let pause = app.buttons["Pause simulation"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.click()
        XCTAssertTrue(app.buttons["Resume simulation"].waitForExistence(timeout: 5))

        app.menuBars.menuBarItems["Window"].click()
        let minimize = app.menuBars.menuItems["Minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertTrue(minimize.isEnabled, "Window > Minimize must be enabled while the controls panel is key")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        // Not the command(_:) helper: its app.activate() could move key status back to the canvas.
        app.typeKey("m", modifierFlags: .command)
        let gone = NSPredicate(format: "exists == false")
        let panelGone = XCTNSPredicateExpectation(predicate: gone, object: panel)
        XCTAssertEqual(XCTWaiter.wait(for: [panelGone], timeout: 5), .completed,
                       "Command-M from the panel must minimize the canvas, which orders the panel out")
        XCTAssertFalse(canvas.isHittable, "The canvas window must be minimized")
    }

    func testMouseDragProducesVisibleDyeAndPausedResizePreservesIt() throws {
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let canvas = app.windows["FluidDynamicsMetalOSX"]

        func dyePixels() throws -> Int {
            let screenshot = canvas.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.lifetime = .keepAlways
            add(attachment)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
            var count = 0
            // Exclude window chrome and scan only the canvas interior.
            for y in stride(from: bitmap.pixelsHigh / 5, to: bitmap.pixelsHigh * 4 / 5, by: 4) {
                for x in stride(from: bitmap.pixelsWide / 10, to: bitmap.pixelsWide * 9 / 10, by: 4) {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    if color.blueComponent > color.redComponent + 0.03 &&
                       color.blueComponent > color.greenComponent + 0.015 { count += 1 }
                }
            }
            return count
        }

        let preview = canvas.images["freePlayCanvas"]
        XCTAssertTrue(preview.exists, "The launch canvas must expose the preview instruction")
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
        start.click(forDuration: 0.5, thenDragTo: end)
        XCTAssertFalse(preview.exists, "The first drag must dismiss the preview")
        canvas.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertGreaterThan(try dyePixels(), 10, "Real mouse input must deposit visible dye")

        let oldFrame = canvas.frame
        let corner = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -100, dy: -60)))
        XCTAssertNotEqual(canvas.frame.size, oldFrame.size)
        XCTAssertGreaterThan(try dyePixels(), 10, "Paused resize must preserve existing dye")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(app.buttons["Resume simulation"].waitForExistence(timeout: 5))
        app.buttons["Resume simulation"].click()
        XCTAssertTrue(app.buttons["Pause simulation"].exists)
    }

    func testStartingOutlineStaysInPausedCanvasAfterResize() {
        let panel = app.windows["Simulation Controls"]
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        command("4")
        command("p")
        let counter = app.staticTexts["stepCount"]
        let progressed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@", "Step [1-5][0-9]{2}"),
                                                    object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [progressed], timeout: 15), .completed)
        command("p")
        let pausedStep = counter.value as? String
        XCTAssertTrue(app.buttons["Resume simulation"].exists)

        let outline = app.checkBoxes["overlay.startingOutline"]
        let scroll = panel.scrollViews.firstMatch
        for _ in 0..<6 where !outline.isHittable { scroll.swipeUp() }
        XCTAssertTrue(outline.isHittable)
        XCTAssertTrue(outline.isEnabled)
        outline.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 8, dy: 0)).click()
        XCTAssertEqual(outline.value as? Int, 1)

        panel.buttons[XCUIIdentifierCloseWindow].click()
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: canvas.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        capture("Paused starting outline before resize")
        let before = canvas.frame.size
        // The bottom edge can sit against the screen boundary after the window
        // is fitted to the display. Use the straight left edge for resizing.
        let edge = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 1, dy: 0))
        edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: 280, dy: 0)))
        XCTAssertNotEqual(canvas.frame.size, before)
        capture("Paused starting outline after resize")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(counter.value as? String, pausedStep)
        XCTAssertEqual(outline.value as? Int, 1)
    }

    func testEveryLessonWorkflowAndKeyboardCommands() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        for index in 2...4 {
            command(String(index))
            XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
            XCTAssertTrue(app.buttons["transport.step"].isEnabled)
            command(XCUIKeyboardKey.rightArrow.rawValue)
            XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
            app.checkBoxes["field.1"].click()
            XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 1")
            command("r")
            XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
            XCTAssertEqual(app.checkBoxes["field.1"].value as? String, "Selected")
            let adjustment = app.popUpButtons["experimentAdjustment"]
            adjustment.click()
            adjustment.menuItems[["1.5 cells per step", "Opposite rotation", "Strong"][index - 2]].click()
            XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
            command("p")
            XCTAssertFalse(app.buttons["transport.step"].isEnabled)
            command("p")
            XCTAssertTrue(app.buttons["transport.step"].isEnabled)
            for name in ["FluidDynamicsMetalOSX", "Simulation Controls"] {
                let capture = XCTAttachment(screenshot: app.windows[name].screenshot())
                capture.name = "Mac-lesson-\(index)-\(name)"; capture.lifetime = .keepAlways; add(capture)
            }
        }
        command("1")
        XCTAssertEqual(app.popUpButtons["experimentSelector"].value as? String, "Free Play")
        XCTAssertFalse(app.buttons["transport.step"].isEnabled)
    }

    /// G-07-5 / D-15 / D-16: paused 2D selection and Step must update the visible canvas, not just the panel.
    func testDirectPausedLessonSwitchesRefreshCanvas() throws {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        let panel = app.windows["Simulation Controls"]
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        func closePanel() {
            if panel.exists { panel.buttons[XCUIIdentifierCloseWindow].click() }
        }
        func canvasPixels() throws -> Data {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: canvas.screenshot().pngRepresentation))
            let image = try XCTUnwrap(bitmap.cgImage)
            // Canvas interior only: skip the title bar and the window edge.
            let crop = try XCTUnwrap(image.cropping(to: CGRect(
                x: image.width / 10, y: image.height / 6,
                width: image.width * 8 / 10, height: image.height * 7 / 10
            )))
            return try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
        }
        /// Waits for a settled frame: two captures 0.25 s apart must be byte-identical (at most 3 s).
        func settledCapture(_ name: String) throws -> Data {
            closePanel()
            var previous = try canvasPixels()
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                let current = try canvasPixels()
                if current == previous { break }
                previous = current
            }
            let attachment = XCTAttachment(data: previous, uniformTypeIdentifier: "public.png")
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            return previous
        }

        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        var previous = try settledCapture("canvas-0-free-play")
        for (index, key) in ["2", "3", "4", "2"].enumerated() {
            command(key)
            let current = try settledCapture("canvas-\(index + 1)-command-\(key)")
            XCTAssertNotEqual(current, previous,
                              "Command-\(key) (switch \(index + 1)) must replace the canvas with that lesson's fresh step-0 image")
            previous = current
        }
        for step in 1...2 {
            command(XCUIKeyboardKey.rightArrow.rawValue)
            let current = try settledCapture("canvas-step-\(step)")
            XCTAssertNotEqual(current, previous, "Paused Step \(step) must visibly update the canvas")
            previous = current
        }
    }

    func testThreeDGroupedNavigationAndTransport() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()

        let selectorItems = selector.menuItems
        let twoDHeading = selectorItems["2D"]
        let threeDHeading = selectorItems["3D"]
        XCTAssertTrue(twoDHeading.exists)
        XCTAssertTrue(threeDHeading.exists)
        XCTAssertFalse(twoDHeading.isEnabled)
        XCTAssertFalse(threeDHeading.isEnabled)
        let rows = selectorItems.allElementsBoundByIndex
        let expectedRows: [(Int, XCUIElement)] = [
            (0, twoDHeading),
            (1, selectorItems["Free Play"]),
            (2, selectorItems["Dye carried by a flow"]),
            (3, selectorItems["Two interacting vortices"]),
            (4, selectorItems["Stretching dye by stirring"]),
            (6, threeDHeading),
            (7, selectorItems["3D Dye Advection"]),
            (8, selectorItems["3D Vortex Ring"]),
        ]
        XCTAssertEqual(rows.count, 9, "The selector must contain two groups and one native separator")
        for (index, expected) in expectedRows {
            XCTAssertEqual(rows[index].frame, expected.frame, "Unexpected selector row at index \(index)")
        }
        XCTAssertFalse(rows[5].isEnabled, "The group separator must not be selectable")
        XCTAssertTrue(selectorItems["Free Play"].isSelected)
        XCTAssertFalse(twoDHeading.isSelected)
        XCTAssertFalse(threeDHeading.isSelected)
        selectorItems["3D Dye Advection"].click()

        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transport.step"].isEnabled)

        let simulationMenu = app.menuBars.menuBarItems["Simulation"]
        simulationMenu.click()
        let menuItems = app.menuItems
        XCTAssertTrue(menuItems["2D"].exists)
        XCTAssertFalse(menuItems["2D"].isEnabled)
        XCTAssertTrue(menuItems["3D"].exists)
        XCTAssertFalse(menuItems["3D"].isEnabled)
        XCTAssertTrue(menuItems["3D Dye Advection"].exists)
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        let menuScreenshot = XCTAttachment(screenshot: app.screenshot())
        menuScreenshot.name = "Simulation menu with committed 3D selection"
        menuScreenshot.lifetime = .keepAlways
        add(menuScreenshot)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        for (key, title) in [
            ("1", "Free Play"),
            ("2", "Dye carried by a flow"),
            ("3", "Two interacting vortices"),
            ("4", "Stretching dye by stirring")
        ] {
            command(key)
            assertSelectorValue(title, in: selector)
            if key == "1" {
                XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"),
                              "Command-1 must restore fresh, running Free Play")
            } else {
                XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0",
                               "2D lessons selected by Command-2–4 start paused at step 0")
            }
        }

        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)
    }

    func testThreeDPanelFocusAndReturn() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))

        app.checkBoxes["Vorticity"].click()
        app.buttons["Show Tuning"].click()
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        // The mode switch hides 2D-only tuning controls; AppKit may return focus
        // to the panel. Panel-originated Space is covered independently below.
        XCTAssertTrue(app.buttons["Run"].exists)
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")

        XCTAssertEqual(app.staticTexts["lesson3d.heading"].label, "3D Dye Advection")
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "XY slice · Z depth: 50%")
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].label, "XY slice, Z depth 50 percent")
        XCTAssertEqual(app.staticTexts["lesson3d.concentration"].label, "Dye concentration")
        XCTAssertEqual(app.staticTexts["lesson3d.legend"].value as? String,
                       "Less dye → More dye · square-root scale")
        XCTAssertEqual(app.staticTexts["lesson3d.legend"].label,
                       "Dye concentration, less dye to more dye, square-root brightness scale")
        XCTAssertEqual(app.staticTexts["lesson3d.note"].label,
                       "This slice shows dye carried by an evolving 3D flow. Brighter areas contain more dye; a square-root brightness scale makes faint dye easier to see. Dye can move out of the plane and back. Pale-cyan dots are passive tracers. Tracers behind the opaque slice are hidden, even where the slice is black. There is no explicit dye fading, but numerical advection can smooth the dye. Steps count solver advances, not seconds.")
        for hiddenIdentifier in ["field.0", "overlay.0", "tuning.toggle", "about.toggle", "fieldLegend"] {
            XCTAssertFalse(app.descendants(matching: .any)[hiddenIdentifier].exists,
                            "Unsupported 2D content must be absent in 3D: \(hiddenIdentifier)")
        }

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)

        let canvas = app.windows["FluidDynamicsMetalOSX"]

        // Keep the panel out of the canvas event path: S stays inert and Space
        // toggles transport once when the canvas itself owns focus.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        canvas.typeKey("s", modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        canvas.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))

        // Reopen the separate panel before checking the restored Free Play controls.
        command("1")
        assertSelectorValue("Free Play", in: selector)
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
        XCTAssertEqual(app.checkBoxes["Vorticity"].value as? String, "Selected")
        XCTAssertTrue(app.buttons["Hide Tuning"].exists)
        XCTAssertTrue(app.sliders["Force"].exists)
    }

    func testPanelSpaceDoesNotResumePausedThreeD() {
        XCTAssertTrue(app.checkBoxes["Vorticity"].waitForExistence(timeout: 10))
        app.checkBoxes["Vorticity"].click()
        app.buttons["Show Tuning"].click()

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        XCTAssertTrue(app.buttons["Run"].waitForExistence(timeout: 5))
        // Closing the mode menu leaves the controls panel as first responder.
        // Space from that window must not act as a canvas transport shortcut.
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])

        XCTAssertTrue(app.buttons["Run"].exists,
                      "Space originating in Simulation Controls must not resume the canvas")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
    }

    func testThreeDAppearanceCaptures() {
        let contrastVariant = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? "Increase Contrast" : "Standard Contrast"
        for appearance in ["Light", "Dark"] {
            app.terminate()
            app = XCUIApplication()
            app.launchEnvironment["FLUID_TEST_APPEARANCE"] = appearance
            app.launch()

            let selector = app.popUpButtons["experimentSelector"]
            XCTAssertTrue(selector.waitForExistence(timeout: 10))
            selector.click()
            selector.menuItems["3D Dye Advection"].click()
            XCTAssertTrue(app.staticTexts["lesson3d.note"].waitForExistence(timeout: 5))

            for (windowName, suffix) in [("FluidDynamicsMetalOSX", "canvas"),
                                         ("Simulation Controls", "controls panel")] {
                let attachment = XCTAttachment(screenshot: app.windows[windowName].screenshot())
                attachment.name = "3D Dye Advection — \(appearance) appearance — \(contrastVariant) — \(suffix)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testThreeDPanelLayoutPreservesState() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertTrue(app.staticTexts["lesson3d.note"].waitForExistence(timeout: 5),
                      "The factual 3D note must be present in the scrollable panel")

        let step = app.staticTexts["stepCount"]
        let stepButton = app.buttons["transport.step"]
        for _ in 0..<3 { stepButton.click() }
        let reachedThree = NSPredicate(format: "value == %@", "Step 3")
        expectation(for: reachedThree, evaluatedWith: step)
        waitForExpectations(timeout: 5)

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let scrollView = panel.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        scrollView.swipeUp()
        XCTAssertEqual(step.value as? String, "Step 3", "Scrolling the body must not advance the solver")

        let originalPanelOrigin = panel.frame.origin
        // Title-bar height is fixed in points; the Phase 8 scrolling body makes
        // a percentage of total panel height land inside content instead.
        let titleBar = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 8))
        titleBar.click(forDuration: 0.2, thenDragTo: titleBar.withOffset(CGVector(dx: 50, dy: -20)))
        XCTAssertNotEqual(panel.frame.origin, originalPanelOrigin, "The utility panel should remain movable")
        XCTAssertEqual(step.value as? String, "Step 3", "Moving the panel must not advance the solver")

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        XCTAssertEqual(step.value as? String, "Step 3", "Reopening the panel must preserve lesson state")

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let oldFrame = canvas.frame
        let corner = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -80, dy: -50)))
        XCTAssertNotEqual(canvas.frame.size, oldFrame.size)
        XCTAssertEqual(step.value as? String, "Step 3", "Resizing the canvas must not advance the solver")
    }

    func testThreeDConstrainedPanelWrapsTransportAndText() {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-visible-width=256"]
        app.launch()

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(panel.frame.width, 260,
                                 "The constrained panel must respect its narrow content-width target")

        let run = app.buttons["transport.pause"]
        let step = app.buttons["transport.step"]
        let restart = app.buttons["transport.restart"]
        XCTAssertTrue(run.isHittable)
        XCTAssertTrue(step.isHittable)
        XCTAssertTrue(restart.isHittable)
        XCTAssertGreaterThan(restart.frame.minY, run.frame.minY,
                             "Restart must wrap below the Run/Step row at constrained widths")
        XCTAssertTrue(app.staticTexts["lesson3d.note"].exists,
                       "The factual note must remain available in the wrapped, scrollable body")
    }

    func testSpatialInspectionControlsAndKeyboard() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let plane = app.radioGroups["inspection3d.plane"]
        let depth = app.sliders["inspection3d.depth"]
        let centreSlice = app.buttons["inspection3d.centreSlice"]
        let orbit = app.sliders["inspection3d.orbit"]
        let elevation = app.sliders["inspection3d.elevation"]
        let zoom = app.sliders["inspection3d.zoom"]
        let resetCamera = app.buttons["inspection3d.resetCamera"]

        XCTAssertTrue(plane.waitForExistence(timeout: 5))
        XCTAssertTrue(depth.exists)
        XCTAssertTrue(centreSlice.exists)
        XCTAssertTrue(orbit.exists)
        XCTAssertTrue(elevation.exists)
        XCTAssertTrue(zoom.exists)
        XCTAssertTrue(resetCamera.exists)
        XCTAssertEqual(plane.label, "Plane")
        XCTAssertEqual(depth.label, "Z depth")
        XCTAssertEqual(centreSlice.label, "Centre Slice")
        XCTAssertEqual(orbit.label, "Horizontal Orbit")
        XCTAssertEqual(elevation.label, "Elevation")
        XCTAssertEqual(zoom.label, "Zoom")
        XCTAssertEqual(resetCamera.label, "Reset Camera")
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "XY slice · Z depth: 50%")
        XCTAssertEqual(depth.value as? String, "50%")
        XCTAssertEqual(orbit.value as? String, "+25°")
        XCTAssertEqual(elevation.value as? String, "+18°")
        XCTAssertEqual(zoom.value as? String, "100%")

        // Selection retains the popup focus. Tab through the pinned controls and
        // Plane to adjust depth using only keyboard input.
        for _ in 0..<5 { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: []) }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        XCTAssertEqual(depth.value as? String, "49%")
        XCTAssertEqual(app.staticTexts["inspection3d.depthValue"].value as? String, "Z depth: 49%")

        // The next Tab reaches Centre Slice. Space must operate that focused
        // control without also toggling the canvas transport.
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertEqual(depth.value as? String, "50%")
        XCTAssertTrue(app.buttons["Run"].exists)
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")

        plane.radioButtons["XZ"].click()
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "XZ slice · Y depth: 50%")
        XCTAssertEqual(depth.label, "Y depth")
        XCTAssertEqual(app.staticTexts["inspection3d.depthValue"].value as? String, "Y depth: 50%")

        // Camera slider arrows use their own increments, and Centre Slice changes
        // only depth even after the camera and plane have changed. Choosing a
        // plane by pointer leaves keyboard focus on Centre Slice; Tab first reaches
        // Show Tracers, then the next Tab enters Orbit.
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.upArrow, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        XCTAssertEqual(orbit.value as? String, "+30°")
        XCTAssertEqual(elevation.value as? String, "+21°")
        XCTAssertEqual(zoom.value as? String, "105%")

        for _ in 0..<5 { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [.shift]) }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertEqual(depth.value as? String, "50%")
        XCTAssertEqual(orbit.value as? String, "+30°")
        XCTAssertEqual(elevation.value as? String, "+21°")
        XCTAssertEqual(zoom.value as? String, "105%")
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "XZ slice · Y depth: 50%")

        app.buttons["transport.step"].click()
        XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
        resetCamera.click()
        XCTAssertEqual(orbit.value as? String, "+25°")
        XCTAssertEqual(elevation.value as? String, "+18°")
        XCTAssertEqual(zoom.value as? String, "100%")
        XCTAssertEqual(depth.value as? String, "50%")
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "XZ slice · Y depth: 50%")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 1")
        XCTAssertTrue(app.buttons["Resume simulation"].exists,
                      "Reset Camera must preserve the paused transport state at Step 1")
    }

    func testFreePlayStillAndIllustratedExperimentChooser() {
        app.terminate()
        app.launchArguments += ["--free-play-preview-reduce-motion"]
        app.launch()

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let preview = canvas.images["freePlayCanvas"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let still = XCTAttachment(screenshot: canvas.screenshot())
        still.name = "Mac Free Play Reduce Motion still"
        still.lifetime = .keepAlways
        add(still)

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertEqual(selector.value as? String, "Free Play")
        selector.click()
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        menu.name = "Mac illustrated experiment chooser"
        menu.lifetime = .keepAlways
        add(menu)
        XCTAssertTrue(preview.exists, "Opening the chooser must leave the preview visible until selection")
        selector.menuItems["Two interacting vortices"].click()
        XCTAssertEqual(selector.value as? String, "Two interacting vortices")
        XCTAssertFalse(preview.exists)
        command("1")
        XCTAssertEqual(selector.value as? String, "Free Play")
        XCTAssertFalse(preview.exists)
    }

    func testSpatialInspectionLayoutAndModeReturn() throws {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-visible-width=256"]
        app.launch()

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(panel.frame.width, 260)
        XCTAssertTrue(app.buttons["transport.pause"].isHittable)
        XCTAssertTrue(app.buttons["transport.step"].isHittable)
        XCTAssertGreaterThan(app.buttons["transport.restart"].frame.minY,
                             app.buttons["transport.pause"].frame.minY,
                             "Restart must remain available below Run/Step at constrained width")

        let scrollView = panel.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        scrollView.swipeUp()
        XCTAssertTrue(app.sliders["inspection3d.depth"].exists)
        XCTAssertTrue(app.buttons["inspection3d.resetCamera"].exists,
                      "Camera recovery must remain reachable in the scrolling body")

        let plane = app.radioGroups["inspection3d.plane"]
        plane.radioButtons["YZ"].click()
        XCTAssertEqual(app.sliders["inspection3d.depth"].label, "X depth")
        // The 3D menu selection retains the Experiments focus. Traverse through
        // pinned controls and Plane to the offscreen Depth slider by keyboard.
        for _ in 0..<5 { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: []) }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "YZ slice · X depth: 49%")

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "YZ slice · X depth: 49%",
                       "Closing and reopening the panel must preserve inspection state")

        selector.click()
        selector.menuItems["Dye carried by a flow"].click()
        XCTAssertFalse(app.sliders["inspection3d.depth"].exists,
                       "Hidden 3D controls must not remain in the 2D accessibility tree")
        XCTAssertTrue(app.checkBoxes["Dye concentration"].exists)
        command("4")
        XCTAssertEqual(selector.value as? String, "Stretching dye by stirring",
                       "Existing 2D experiment shortcuts must retain their meanings")
        XCTAssertTrue(app.checkBoxes["Vorticity"].exists)
    }

    func testSpatialInspectionGestureIsolation() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let orbit = app.sliders["inspection3d.orbit"]
        let elevation = app.sliders["inspection3d.elevation"]
        let zoom = app.sliders["inspection3d.zoom"]
        let stepCount = app.staticTexts["stepCount"]

        func number(_ slider: XCUIElement) -> Double {
            let string = slider.value as? String ?? ""
            let numeric = string.filter { "0123456789.-".contains($0) }
            return Double(numeric) ?? .nan
        }

        let initialOrbit = number(orbit)
        let initialElevation = number(elevation)
        let initialZoom = number(zoom)
        XCTAssertEqual(stepCount.value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)

        // A paused canvas drag changes only the committed camera, not transport.
        let dragStart = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.56))
        dragStart.click(forDuration: 0.2, thenDragTo: dragStart.withOffset(CGVector(dx: 80, dy: -40)))
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(number(orbit), initialOrbit, "Rightward drag must increase yaw")
        XCTAssertGreaterThan(number(elevation), initialElevation, "Upward drag must increase elevation")
        XCTAssertEqual(number(zoom), initialZoom, accuracy: 0.5)
        XCTAssertEqual(stepCount.value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)
        XCTAssertTrue((-180.0...180.0).contains(number(orbit)))
        XCTAssertTrue((-75.0...75.0).contains(number(elevation)))

        // The separate panel owns its scroll and title-bar drag exclusively.
        let panelScroll = panel.scrollViews.firstMatch
        XCTAssertTrue(panelScroll.waitForExistence(timeout: 5))
        let panelOrbit = number(orbit)
        let panelElevation = number(elevation)
        let panelZoom = number(zoom)
        panelScroll.swipeUp()
        XCTAssertEqual(number(orbit), panelOrbit, accuracy: 0.5)
        XCTAssertEqual(number(elevation), panelElevation, accuracy: 0.5)
        XCTAssertEqual(number(zoom), panelZoom, accuracy: 0.5)
        let oldPanelOrigin = panel.frame.origin
        let closeButton = panel.buttons[XCUIIdentifierCloseWindow]
        let titleBarDragStart = closeButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 40, dy: 0))
        titleBarDragStart.click(
            forDuration: 0.2,
            thenDragTo: titleBarDragStart.withOffset(CGVector(dx: 40, dy: -20))
        )
        XCTAssertNotEqual(panel.frame.origin, oldPanelOrigin)
        XCTAssertEqual(number(orbit), panelOrbit, accuracy: 0.5)
        XCTAssertEqual(number(elevation), panelElevation, accuracy: 0.5)
        XCTAssertEqual(number(zoom), panelZoom, accuracy: 0.5)

        // Canvas scroll zooms within both native bounds and does not advance.
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 0, deltaY: 600)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let afterPositiveScroll = number(zoom)
        XCTAssertTrue([50.0, 150.0].contains(afterPositiveScroll),
                      "A vertical scroll must reach a zoom bound")
        XCTAssertEqual(stepCount.value as? String, "Step 0")

        panel.buttons["inspection3d.resetCamera"].click()
        XCTAssertEqual(number(zoom), 100, accuracy: 0.5)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 600, deltaY: 0)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(number(zoom), 100, accuracy: 0.5,
                       "Horizontal scrolling must not change camera zoom")

        panel.buttons[XCUIIdentifierCloseWindow].click()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 0, deltaY: -600)
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(number(zoom), afterPositiveScroll == 50 ? 150 : 50, accuracy: 0.5,
                       "Opposite vertical scrolling must reach the opposite zoom bound")
        XCTAssertEqual(stepCount.value as? String, "Step 0")

        let guide = app.descendants(matching: .any)["orientationGuide3d"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertEqual(guide.label, "3D orientation guide: X, Y and Z axes")
        let beforeGuideDrag = number(orbit)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let guideStart = guide.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        guideStart.click(forDuration: 0.2,
                        thenDragTo: guideStart.withOffset(CGVector(dx: 40, dy: -20)))
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(number(orbit), beforeGuideDrag,
                             "The hit-transparent guide must pass its drag to the canvas")
        XCTAssertEqual(stepCount.value as? String, "Step 0")

        // Focus the canvas: S stays inert in 3D, and Space toggles transport once.
        let beforeDeactivationOrbit = number(orbit)
        let beforeDeactivationElevation = number(elevation)
        let beforeDeactivationZoom = number(zoom)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.55)).click()
        canvas.typeKey("s", modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(stepCount.value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.55)).click()
        canvas.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"),
                      "Canvas Space must toggle the paused 3D lesson exactly once")

        // Losing and regaining app activation must leave the committed camera
        // intact; choosing a 2D lesson then removes the guide and inspection UI.
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        app.activate()
        if !panel.exists {
            app.typeKey("k", modifierFlags: [.command, .option])
        }
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(number(orbit), beforeDeactivationOrbit, accuracy: 0.5)
        XCTAssertEqual(number(elevation), beforeDeactivationElevation, accuracy: 0.5)
        XCTAssertEqual(number(zoom), beforeDeactivationZoom, accuracy: 0.5)

        selector.click()
        selector.menuItems["Dye carried by a flow"].click()
        XCTAssertFalse(guide.exists, "The orientation guide must be absent in 2D")
        XCTAssertFalse(app.sliders["inspection3d.zoom"].exists)
        XCTAssertTrue(app.checkBoxes["Dye concentration"].exists)
    }

    func testPausedZoomPresentsSuccessiveCanvasFrames() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        panel.buttons[XCUIIdentifierCloseWindow].click()

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let center = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        func centerPixels() throws -> Data {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: canvas.screenshot().pngRepresentation))
            let image = try XCTUnwrap(bitmap.cgImage)
            let crop = try XCTUnwrap(image.cropping(to: CGRect(
                x: image.width / 4, y: image.height / 4,
                width: image.width / 2, height: image.height / 2
            )))
            return try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
        }

        var previous = try centerPixels()
        for _ in 0..<3 {
            center.scroll(byDeltaX: 0, deltaY: 1)
            let current = try centerPixels()
            XCTAssertNotEqual(current, previous, "Each small zoom must update the rendered slice")
            previous = current
        }
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
    }

    func testSpatialTracerVisibilityAndRestart() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let checkbox = app.checkBoxes["inspection3d.showTracers"]
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5))
        XCTAssertEqual(checkbox.label, "Show Tracers")
        XCTAssertEqual(checkbox.value as? String, "Selected",
                       "Tracer visibility must default on for a new 3D session")
        XCTAssertEqual(
            app.staticTexts["inspection3d.tracerHelp"].label,
            "Pale-cyan dots follow the flow, even while hidden."
        )
        XCTAssertEqual(
            app.staticTexts["lesson3d.note"].label,
            "This slice shows dye carried by an evolving 3D flow. Brighter areas contain more dye; a square-root brightness scale makes faint dye easier to see. Dye can move out of the plane and back. Pale-cyan dots are passive tracers. Tracers behind the opaque slice are hidden, even where the slice is black. There is no explicit dye fading, but numerical advection can smooth the dye. Steps count solver advances, not seconds."
        )

        // The mode selector retains focus after choosing the lesson. Follow the
        // documented key-view order through Plane, depth and Centre Slice to the
        // tracer checkbox, then verify focused Space toggles only that control.
        for _ in 0..<7 { app.typeKey(XCUIKeyboardKey.tab, modifierFlags: []) }
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertEqual(checkbox.value as? String, "Not selected")
        XCTAssertTrue(app.buttons["Run"].exists,
                      "Focused checkbox Space must not resume or pause the canvas")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        app.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        XCTAssertEqual(checkbox.value as? String, "Selected")
        XCTAssertTrue(app.buttons["Run"].exists)

        let scrollView = panel.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        for _ in 0..<4 where !checkbox.isHittable { scrollView.swipeUp() }
        XCTAssertTrue(checkbox.isHittable)
        let step = app.staticTexts["stepCount"]
        XCTAssertEqual(step.value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        func cyanPixelCount() throws -> Int {
            let screenshot = canvas.screenshot()
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation))
            var count = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                        continue
                    }
                    if color.redComponent > 0.62,
                       color.greenComponent > 0.86,
                       color.blueComponent > 0.92,
                       color.greenComponent > color.redComponent + 0.12,
                       color.blueComponent > color.greenComponent - 0.04 {
                        count += 1
                    }
                }
            }
            return count
        }

        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        let initiallyVisiblePixels = try cyanPixelCount()

        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        checkbox.click()
        XCTAssertEqual(checkbox.value as? String, "Not selected")
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertFalse(panel.exists)
        let hiddenPixels = try cyanPixelCount()
        XCTAssertLessThan(hiddenPixels, initiallyVisiblePixels,
                          "Hiding tracers must change the paused production image")

        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(step.value as? String, "Step 0",
                       "Changing tracer visibility must not advance the paused lesson")
        checkbox.click()
        XCTAssertEqual(checkbox.value as? String, "Selected")
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let reshownPixels = try cyanPixelCount()
        XCTAssertGreaterThan(reshownPixels, hiddenPixels,
                             "Re-showing tracers must reveal the current marker positions")

        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(step.value as? String, "Step 0")
        let plane = app.radioGroups["inspection3d.plane"]
        plane.radioButtons["YZ"].click()
        let depth = app.sliders["inspection3d.depth"]
        for _ in 0..<4 where !depth.isHittable { scrollView.swipeUp() }
        depth.coordinate(withNormalizedOffset: CGVector(dx: 0.37, dy: 0.5)).click()
        let depthValue = depth.value as? String
        let orbit = app.sliders["inspection3d.orbit"]
        for _ in 0..<4 where !orbit.isHittable { scrollView.swipeUp() }
        orbit.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()
        let orbitValue = orbit.value as? String
        let zoom = app.sliders["inspection3d.zoom"]
        for _ in 0..<4 where !zoom.isHittable { scrollView.swipeUp() }
        zoom.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()
        let zoomValue = zoom.value as? String
        XCTAssertNotEqual(depthValue, "50%")
        XCTAssertNotEqual(orbitValue, "+25°")
        XCTAssertNotEqual(zoomValue, "100%")

        if checkbox.value as? String == "Selected" { checkbox.click() }
        XCTAssertEqual(checkbox.value as? String, "Not selected")
        app.buttons["Run"].click()
        let advanced = expectation(for: NSPredicate(format: "value != %@", "Step 0"), evaluatedWith: step)
        wait(for: [advanced], timeout: 15)
        app.buttons["transport.pause"].click()
        XCTAssertTrue(app.buttons["Resume simulation"].waitForExistence(timeout: 5))
        let pausedAt = step.value as? String
        XCTAssertNotEqual(pausedAt, "Step 0",
                          "Hidden tracers must continue to accompany accepted solver steps")

        if !checkbox.isHittable { scrollView.swipeUp() }
        checkbox.click()
        XCTAssertEqual(checkbox.value as? String, "Selected")
        let pausedVisiblePixels = try cyanPixelCount()
        XCTAssertGreaterThan(pausedVisiblePixels, hiddenPixels)
        XCTAssertEqual(step.value as? String, pausedAt,
                       "Showing hidden tracers while paused must not advance the solver")
        checkbox.click()
        XCTAssertEqual(checkbox.value as? String, "Not selected")
        app.buttons["transport.restart"].click()
        XCTAssertEqual(step.value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists)
        XCTAssertEqual(plane.value as? String, "YZ")
        XCTAssertEqual(depth.value as? String, depthValue)
        XCTAssertEqual(orbit.value as? String, orbitValue)
        XCTAssertEqual(zoom.value as? String, zoomValue)
        XCTAssertEqual(checkbox.value as? String, "Not selected",
                       "Restart must preserve hidden tracer visibility")
        XCTAssertEqual(
            app.buttons["transport.restart"].label,
            "Restart experiment"
        )
        XCTAssertTrue(app.buttons["transport.restart"].exists)

        panel.buttons[XCUIIdentifierCloseWindow].click()
        let hiddenAfterRestart = try cyanPixelCount()
        XCTAssertEqual(hiddenAfterRestart, hiddenPixels,
                       "Restart must reset hidden tracers without making them visible")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        checkbox.click()
        XCTAssertEqual(checkbox.value as? String, "Selected")
        XCTAssertEqual(step.value as? String, "Step 0")
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertGreaterThan(try cyanPixelCount(), hiddenAfterRestart,
                             "Re-showing after Restart must render the reset marker seeds")
    }

    func testThreeDInitializationFailureRestoresTwoD() throws {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-failure=allocation"]
        app.launch()

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(alert.staticTexts.firstMatch.value as? String, "Couldn’t open 3D Dye Advection")
        XCTAssertEqual(
            alert.staticTexts.element(boundBy: 1).value as? String,
            "The 3D simulation could not be prepared. Your 2D simulation is still available. Continue in 2D, or choose 3D Dye Advection again to retry."
        )
        XCTAssertEqual(selector.value as? String, "Free Play")
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
        XCTAssertTrue(app.windows["FluidDynamicsMetalOSX"].exists)
        alert.buttons["Continue in 2D"].click()

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
        start.click(forDuration: 0.3, thenDragTo: end)
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))

        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
    }

    func testThreeDTracerAndDepthPreparationFailuresRestoreTwoDAndRetry() throws {
        for stage in ["tracer-allocation", "depth"] {
            app.terminate()
            app = XCUIApplication()
            app.launchArguments = ["--fluid3d-test-failure=\(stage)"]
            app.launch()

            let selector = app.popUpButtons["experimentSelector"]
            XCTAssertTrue(selector.waitForExistence(timeout: 10))
            selector.click()
            selector.menuItems["3D Dye Advection"].click()

            let alert = app.dialogs.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 10), "Missing \(stage) alert: \(app.debugDescription)")
            XCTAssertEqual(alert.staticTexts.firstMatch.value as? String, "Couldn’t open 3D Dye Advection")
            XCTAssertEqual(
                alert.staticTexts.element(boundBy: 1).value as? String,
                "The 3D simulation could not be prepared. Your 2D simulation is still available. Continue in 2D, or choose 3D Dye Advection again to retry."
            )
            XCTAssertEqual(selector.value as? String, "Free Play",
                           "The prior 2D session must be restored before the \(stage) alert")
            XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
            XCTAssertTrue(app.windows["FluidDynamicsMetalOSX"].exists)
            alert.buttons["Continue in 2D"].click()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
            XCTAssertTrue(selector.waitForExistence(timeout: 10))
            selector.click()
            let retry = selector.menuItems["3D Dye Advection"]
            XCTAssertTrue(retry.waitForExistence(timeout: 5))
            retry.click()
            XCTAssertEqual(selector.value as? String, "3D Dye Advection",
                           "The 3D lesson must be retryable after \(stage) failure")
        }
    }

    func testThreeDActiveDepthFailureRestoresFreePlayBeforeAlertAndRetries() throws {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-failure=active-depth"]
        app.launch()

        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")

        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let oldFrame = canvas.frame
        let corner = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -100, dy: -60)))
        XCTAssertNotEqual(canvas.frame.size, oldFrame.size,
                          "The active depth fault requires a real presentation-size change")

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Missing active depth alert: \(app.debugDescription)")
        XCTAssertEqual(alert.staticTexts.firstMatch.value as? String, "Couldn’t continue 3D Dye Advection")
        XCTAssertEqual(
            alert.staticTexts.element(boundBy: 1).value as? String,
            "The 3D view could not be updated. Free Play has been restored. Continue in 2D, or choose 3D Dye Advection again to retry."
        )
        XCTAssertEqual(selector.value as? String, "Free Play",
                       "Usable Free Play must be committed before the active failure alert")
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection",
                       "The 3D lesson must be retryable after active depth failure")
        XCTAssertTrue(app.buttons["Run"].exists)
    }

    // MARK: H3 — volume view, clip, streamtubes and the disappearing-dye question

    private func enterThreeDVolumePanel() -> (selector: XCUIElement, panel: XCUIElement, scrollView: XCUIElement) {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
        let panel = app.windows["Simulation Controls"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let scrollView = panel.scrollViews.firstMatch
        XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
        return (selector, panel, scrollView)
    }

    /// The controls panel reopens where it was last left, which can be over the middle of the canvas. Returns a start
    /// point at mid-height from which a rightward drag of `distance` stays on the wider uncovered side.
    private func exposedDragStart(on canvas: XCUIElement, beside panel: XCUIElement, distance: CGFloat) -> XCUICoordinate {
        let frame = canvas.frame, cover = panel.frame
        let left = frame.minX...max(frame.minX, min(cover.minX, frame.maxX))
        let right = min(max(cover.maxX, frame.minX), frame.maxX)...frame.maxX
        let side = right.upperBound - right.lowerBound > left.upperBound - left.lowerBound ? right : left
        XCTAssertGreaterThan(side.upperBound - side.lowerBound, distance + 40, "The panel leaves no room to drag on the canvas")
        let x = (side.lowerBound + side.upperBound - distance) / 2
        return canvas.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - frame.minX, dy: frame.height / 2))
    }

    private func reveal(_ element: XCUIElement, in scrollView: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing \(element)")
        for _ in 0..<8 where !element.isHittable { scrollView.swipeUp() }
        for _ in 0..<16 where !element.isHittable { scrollView.swipeDown() }
        XCTAssertTrue(element.isHittable, "Could not scroll to \(element)")
    }

    private static let sliceHelp = "Clip applies to the Volume and Combined views."
    private static let volumeHelp = "Brightness is dye added up along each line of sight, not the concentration at one point."
    private static let combinedHelp = "The opaque slice hides dye behind it; dye in front of it glows over it."

    func testVortexRingSurfaceJourney() {
        let (selector, _, scroll) = enterThreeDVolumePanel()
        selector.click()
        selector.menuItems["3D Vortex Ring"].click()
        waitForText("lesson3d.heading", containing: "Vortex Ring")
        let display = app.radioGroups["lab.volume.display"]
        reveal(display, in: scroll)
        display.radioButtons["Combined"].click()
        let light = app.checkBoxes["vision.surface.light"], surface = app.checkBoxes["vision.surface.show"]
        reveal(light, in: scroll)
        light.click()
        surface.click()
        XCTAssertFalse(light.isEnabled)
        let levels = app.radioGroups["vision.surface.threshold"]
        reveal(levels, in: scroll)
        levels.radioButtons["2"].click()
        waitForText("vision.surface.legend", containing: "2.0 per simulation-time unit")
        app.buttons["transport.step"].click()
        waitForText("stepCount", containing: "Step 1")
        command("r")
        waitForText("stepCount", containing: "Step 0")
        XCTAssertEqual(selector.value as? String, "3D Vortex Ring")
        XCTAssertEqual(levels.value as? String, "2.0 per simulation-time unit")
        waitForText("vision.surface.legend", containing: "2.0 per simulation-time unit")
    }

    func testVolumeViewPredictionComparesWithoutStepping() throws {
        let (_, _, scrollView) = enterThreeDVolumePanel()
        let display = app.radioGroups["lab.volume.display"]
        let clip = app.popUpButtons["lab.volume.clip"]
        let tubes = app.checkBoxes["lab.volume.tubes"]
        let help = app.staticTexts["lab.volume.help"]
        reveal(display, in: scrollView)
        XCTAssertEqual(display.label, "View")
        XCTAssertEqual(help.value as? String, Self.sliceHelp, "Slice stays the default view")
        XCTAssertFalse(clip.isEnabled, "Clip applies only to the volume views")
        XCTAssertEqual(tubes.value as? String, "Not selected")
        XCTAssertFalse(app.staticTexts["lab.volume.explanation"].exists, "The explanation appears only after comparing")

        let step = app.staticTexts["stepCount"]
        for _ in 0..<2 { app.buttons["transport.step"].click() }
        expectation(for: NSPredicate(format: "value == %@", "Step 2"), evaluatedWith: step)
        waitForExpectations(timeout: 5)

        let moved = app.radioButtons["lab.volume.predictMoved"]
        reveal(moved, in: scrollView)
        XCTAssertEqual(app.staticTexts["lab.volume.question"].value as? String,
                       "Dye can drift out of the slice. When it does, has it disappeared?")
        moved.click()
        let compare = app.buttons["lab.volume.compare"]
        reveal(compare, in: scrollView)
        compare.click()
        XCTAssertEqual(help.value as? String, Self.volumeHelp)
        XCTAssertEqual(step.value as? String, "Step 2", "Comparing must not take a step")
        XCTAssertNotEqual(app.buttons["transport.pause"].title, "Pause", "Comparing must keep the lesson paused")
        let explanation = app.staticTexts["lab.volume.explanation"]
        XCTAssertTrue(explanation.waitForExistence(timeout: 5))
        let text = explanation.value as? String ?? ""
        XCTAssertTrue(text.hasPrefix("Your prediction holds: the dye is still in the cube."), text)
        XCTAssertTrue(text.contains("1 − e^(−κcΔs)") && text.contains("≈ 39%"), text)
        let volumeShot = XCTAttachment(screenshot: app.screenshot())
        volumeShot.name = "H3 Volume view after comparing"; volumeShot.lifetime = .keepAlways; add(volumeShot)

        // The explanation changes the stack height. A whole-page swipe can
        // jump past this row; scroll toward the actual segment in small steps.
        let combined = display.radioButtons["Combined"]
        for _ in 0..<20 where !combined.isHittable {
            let offset = scrollView.frame.midY - combined.frame.midY
            scrollView.scroll(byDeltaX:0, deltaY:offset > 0 ? 60 : -60)
        }
        XCTAssertTrue(combined.isHittable)
        combined.click()
        XCTAssertEqual(help.value as? String, Self.combinedHelp)
        XCTAssertTrue(clip.isEnabled)
        clip.click()
        clip.menuItems["Keep Z ≥ 50%"].click()
        XCTAssertEqual(clip.value as? String, "Keep Z ≥ 50%")
        reveal(tubes, in: scrollView)
        tubes.click()
        XCTAssertEqual(tubes.value as? String, "Selected")
        XCTAssertEqual(step.value as? String, "Step 2", "View changes never step the solver")
        let combinedShot = XCTAttachment(screenshot: app.screenshot())
        combinedShot.name = "H3 Combined view, clip and streamtubes"; combinedShot.lifetime = .keepAlways; add(combinedShot)
    }

    func testVolumeChoicesSurvivePlaneSwapCameraResetResizeAndRestartThenResetOnReturn() throws {
        let (selector, _, scrollView) = enterThreeDVolumePanel()
        let display = app.radioGroups["lab.volume.display"]
        let clip = app.popUpButtons["lab.volume.clip"]
        let tubes = app.checkBoxes["lab.volume.tubes"]
        let help = app.staticTexts["lab.volume.help"]
        reveal(display, in: scrollView)
        display.radioButtons["Combined"].click()
        clip.click(); clip.menuItems["Keep Z ≥ 50%"].click()
        reveal(tubes, in: scrollView)
        tubes.click()

        func assertChoicesKept(_ context: String, axis: String = "Z") {
            XCTAssertEqual(help.value as? String, Self.combinedHelp, "Combined kept after \(context)")
            XCTAssertEqual(clip.value as? String, "Keep \(axis) ≥ 50%", "Clip kept after \(context)")
            XCTAssertEqual(tubes.value as? String, "Selected", "Streamtubes kept after \(context)")
        }

        // Plane swap: the clip follows the selected plane.
        let plane = app.radioGroups["inspection3d.plane"]
        reveal(plane, in: scrollView)
        plane.radioButtons["YZ"].click()
        XCTAssertEqual(app.staticTexts["lesson3d.slice"].value as? String, "YZ slice · X depth: 50%")
        assertChoicesKept("plane swap", axis: "X")

        let resetCamera = app.buttons["inspection3d.resetCamera"]
        reveal(resetCamera, in: scrollView)
        resetCamera.click()
        assertChoicesKept("Reset Camera", axis: "X")

        // Orbit by dragging the canvas (fewer rays while dragging), then resize the window.
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let centre = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.click()   // make the canvas window key so the drag reaches it
        centre.click(forDuration: 0.2, thenDragTo: centre.withOffset(CGVector(dx: 80, dy: 20)),
                     withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertFalse(app.dialogs.firstMatch.exists, "Dragging in Combined must not fail")
        let oldFrame = canvas.frame
        let corner = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -80, dy: -50)))
        XCTAssertNotEqual(canvas.frame.size, oldFrame.size, "Resize must change the canvas")
        assertChoicesKept("orbit and resize", axis: "X")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")

        // Restart resets evolution but keeps inspection choices.
        app.buttons["transport.step"].click()
        expectation(for: NSPredicate(format: "value == %@", "Step 1"), evaluatedWith: app.staticTexts["stepCount"])
        waitForExpectations(timeout: 5)
        app.buttons["transport.restart"].click()
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        assertChoicesKept("Restart", axis: "X")

        // Return to 2D, then choose 3D again: inspection defaults return.
        command("1")
        assertSelectorValue("Free Play", in: selector)
        XCTAssertFalse(display.exists && display.isHittable, "3D view controls are hidden in 2D")
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        reveal(display, in: scrollView)
        XCTAssertEqual(help.value as? String, Self.sliceHelp, "Re-entering 3D restores the Slice view")
        XCTAssertEqual(tubes.value as? String, "Not selected")
        XCTAssertEqual(clip.value as? String, "No Clip")
        XCTAssertFalse(app.staticTexts["lab.volume.explanation"].exists, "A new 3D session asks the question afresh")
    }

    func testVolumeReducedTargetFailureRestoresFreePlayBeforeAlertAndRetries() throws {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-failure=volume-target"]
        app.launch()
        let (selector, panel, scrollView) = enterThreeDVolumePanel()
        let display = app.radioGroups["lab.volume.display"]
        reveal(display, in: scrollView)
        display.radioButtons["Volume"].click()

        // The first drag casts fewer rays into a reduced target, whose allocation is made to fail once.
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        let start = exposedDragStart(on: canvas, beside: panel, distance: 120)
        start.click()   // make the canvas window key so the drag reaches it
        if !app.dialogs.firstMatch.exists {
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 30)),
                         withVelocity: .slow, thenHoldForDuration: 1)
        }
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Missing reduced-target failure alert: \(app.debugDescription)")
        XCTAssertEqual(alert.staticTexts.firstMatch.value as? String, "Couldn’t continue 3D Dye Advection")
        XCTAssertEqual(
            alert.staticTexts.element(boundBy: 1).value as? String,
            "The 3D view could not be updated. Free Play has been restored. Continue in 2D, or choose 3D Dye Advection again to retry."
        )
        XCTAssertEqual(selector.value as? String, "Free Play", "Usable Free Play must be committed before the alert")
        XCTAssertTrue(alert.buttons["Continue in 2D"].exists)
        XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"))
        // Dismiss by keyboard, as the active-depth test does: clicking the alert button times out
        // in XCTest's interruption scan on this host (the baseline alert tests fail the same way).
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        XCTAssertEqual(selector.value as? String, "3D Dye Advection", "3D must be retryable after the failure")
        reveal(display, in: scrollView)
        display.radioButtons["Volume"].click()
        start.click()   // make the canvas window key so the drag reaches it
        if !app.dialogs.firstMatch.exists {
            start.click(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 30)),
                         withVelocity: .slow, thenHoldForDuration: 1)
        }
        XCTAssertFalse(app.dialogs.firstMatch.waitForExistence(timeout: 2), "The retried session drags without failing")
        XCTAssertEqual(selector.value as? String, "3D Dye Advection")
    }

    // MARK: G7 — integrated laboratory

    func testThreeDCombinedViewWithStreamtubesRunsTheFull1200StepPreview() throws {
        let (_, _, scrollView) = enterThreeDVolumePanel()
        let display = app.radioGroups["lab.volume.display"]
        reveal(display, in: scrollView)
        display.radioButtons["Combined"].click()
        let tubes = app.checkBoxes["lab.volume.tubes"]
        reveal(tubes, in: scrollView)
        tubes.click()
        let counter = app.staticTexts["stepCount"]
        app.buttons["transport.pause"].click()
        let completion = NSPredicate(format: "value == %@", "Experiment complete. Restart to compare.")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: completion, object: counter)], timeout: 600),
                       .completed, "The 1,200-step preview did not complete in Combined view; counter was \(String(describing: counter.value))")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "G7 Combined view with streamtubes at step 1200"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertFalse(app.buttons["transport.step"].isEnabled)
        command("r")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Step 0"), object: counter)],
                                      timeout: 10), .completed)
        XCTAssertEqual(app.staticTexts["lab.volume.help"].value as? String, Self.combinedHelp, "Restart keeps the Combined view")
        XCTAssertEqual(tubes.value as? String, "Selected", "Restart keeps the streamtubes")
    }

    func testRepeatedTwoDThreeDTransitionsKeepEveryModeUsable() throws {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        let panel = app.windows["Simulation Controls"]
        let counter = app.staticTexts["stepCount"]
        for (cycle, key) in ["1", "2", "3", "4", "1"].enumerated() {
            selector.click()
            selector.menuItems["3D Dye Advection"].click()
            assertSelectorValue("3D Dye Advection", in: selector)
            XCTAssertEqual(counter.value as? String, "Step 0", "Cycle \(cycle): 3D starts at step 0")
            let scrollView = panel.scrollViews.firstMatch
            let display = app.radioGroups["lab.volume.display"]
            reveal(display, in: scrollView)
            XCTAssertEqual(app.staticTexts["lab.volume.help"].value as? String, Self.sliceHelp, "Cycle \(cycle): Slice on entry")
            display.radioButtons[["Volume", "Combined", "Slice"][cycle % 3]].click()
            app.buttons["transport.step"].click()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Step 1"), object: counter)],
                                          timeout: 10), .completed, "Cycle \(cycle): 3D steps")
            command(key)
            XCTAssertNotEqual(selector.value as? String, "3D Dye Advection", "Cycle \(cycle): Command-\(key) leaves 3D")
            XCTAssertFalse(app.dialogs.firstMatch.exists, "Cycle \(cycle): no failure alert")
            if key == "1" {
                XCTAssertTrue(app.buttons["transport.pause"].label.contains("Pause"), "Cycle \(cycle): Free Play runs")
            } else {
                app.buttons["transport.step"].click()
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Step 1"), object: counter)],
                                              timeout: 10), .completed, "Cycle \(cycle): the 2D lesson steps")
            }
        }
    }

    func testLessonCompletion() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("2"); command("p")
        let complete = app.staticTexts["stepCount"]
        let predicate = NSPredicate(format: "value == %@", "Experiment complete. Restart to compare.")
        expectation(for: predicate, evaluatedWith: complete)
        waitForExpectations(timeout: 30)
        XCTAssertFalse(app.buttons["transport.step"].isEnabled); XCTAssertFalse(app.buttons["transport.pause"].isEnabled)
        command("r")
        XCTAssertTrue(app.buttons["transport.step"].isEnabled)
    }

    func testThreeDLessonRunsPastTwoDLengthAndCompletes() {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        selector.click()
        selector.menuItems["3D Dye Advection"].click()
        assertSelectorValue("3D Dye Advection", in: selector)
        let counter = app.staticTexts["stepCount"]
        XCTAssertEqual(counter.value as? String, "Step 0")
        app.buttons["transport.pause"].click()

        let pastTwoD = NSPredicate { object, _ in
            guard let value = (object as? XCUIElement)?.value as? String, value.hasPrefix("Step "),
                  let n = Int(value.dropFirst(5)) else { return false }
            return n > 650
        }
        let pastExpectation = XCTNSPredicateExpectation(predicate: pastTwoD, object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [pastExpectation], timeout: 120), .completed,
                       "3D lesson did not show a numeric step past 650; counter was \(String(describing: counter.value))")

        let completion = NSPredicate(format: "value == %@", "Experiment complete. Restart to compare.")
        let completeExpectation = XCTNSPredicateExpectation(predicate: completion, object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [completeExpectation], timeout: 300), .completed,
                       "3D lesson did not complete; counter was \(String(describing: counter.value))")
        XCTAssertFalse(app.buttons["transport.step"].isEnabled)
        XCTAssertFalse(app.buttons["transport.pause"].isEnabled)
        command("r")
        let restarted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Step 0"), object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [restarted], timeout: 10), .completed)
        XCTAssertTrue(app.buttons["transport.step"].isEnabled)
    }

    /// 07-17 review: Pause's title widened from "Run" to "Resume" after the first step, shifting Step
    /// right so a second click at the same place resumed the lesson. Repeated clicks must keep stepping.
    func testRepeatedStepClicksAtSamePlaceStayPaused() {
        let selector = app.popUpButtons["experimentSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10))
        for (choose, title) in [({ selector.click(); selector.menuItems["3D Dye Advection"].click() }, "3D Dye Advection"),
                                ({ self.command("2") }, "Dye carried by a flow")] as [(() -> Void, String)] {
            choose()
            assertSelectorValue(title, in: selector)
            let counter = app.staticTexts["stepCount"]
            XCTAssertTrue(counter.waitForExistence(timeout: 5))
            let step = app.buttons["transport.step"]
            let pause = app.buttons["transport.pause"]
            let stepFrame = step.frame, pauseFrame = pause.frame
            // A fixed screen point near Step's left edge, as a person clicking repeatedly would.
            // Anchored to the selector, which does not move, so the point stays fixed on screen.
            let anchor = selector.frame
            let target = selector.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: stepFrame.minX + 8 - anchor.minX, dy: stepFrame.midY - anchor.minY))
            for n in 1...3 {
                target.click()
                let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Step \(n)"), object: counter)
                XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 5), .completed, "\(title): click \(n) did not show Step \(n)")
            }
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(counter.value as? String, "Step 3", "\(title): repeated Step clicks resumed the lesson")
            XCTAssertEqual(step.frame, stepFrame, "\(title): Step moved after stepping")
            XCTAssertEqual(pause.frame, pauseFrame, "\(title): Pause/Run/Resume changed size after stepping")
            command("r")
        }
    }

    // MARK: Fluid Lab A5 — speed and spin

    private func waitForText(_ id: String, containing fragment: String, timeout: TimeInterval = 8,
                             file: StaticString = #filePath, line: UInt = #line) {
        let element = app.staticTexts[id]
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(id) should contain “\(fragment)”; got \(String(describing: element.value))", file: file, line: line)
    }
    private func captureProbe(_ name: String) {
        for window in ["FluidDynamicsMetalOSX", "Simulation Controls"] {
            let capture = XCTAttachment(screenshot: app.windows[window].screenshot())
            capture.name = "Mac-probe-\(name)-\(window)"; capture.lifetime = .keepAlways; add(capture)
        }
    }

    func testOperatorPredictionAndMeasuredStep() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        app.checkBoxes["lab.probe.inspect"].click()
        app.buttons["lab.probe.predictCore"].click()
        app.buttons["lab.probe.core"].click()
        waitForText("lab.probe.readout", containing: "cell (89, 127) · step 0")
        app.checkBoxes["vision.operators.show"].click()
        XCTAssertFalse(app.staticTexts["vision.operators.values"].exists)
        app.radioButtons["Spin"].click()
        waitForText("vision.operators.values", containing: "stored -0.12225")
        waitForText("vision.operators.values", containing: "no projection yet")
        waitForText("vision.operators.result", containing: "Need one more step")
        step(1)
        waitForText("vision.operators.values", containing: "Step 1")
        waitForText("vision.operators.result", containing: "cells/step²")
        app.buttons["vision.operators.term.4"].click()
        waitForText("vision.operators.result", containing: "Divergence before")
        XCTAssertEqual(readout("stepCount"), "Step 1")
    }

    func testProbeComparesCoreAndRimAtOneStepWithoutChangingTheScene() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        let inspect = app.checkBoxes["lab.probe.inspect"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 5))
        inspect.click()
        waitForText("lab.probe.prompt", containing: "tiny wheel")
        app.buttons["lab.probe.predictCore"].click()
        app.buttons["lab.probe.core"].click()
        waitForText("lab.probe.readout", containing: "cell (89, 127) · step 0")
        waitForText("lab.probe.readout", containing: "Clockwise spin")
        app.buttons["lab.probe.pin"].click()
        waitForText("lab.probe.pinned", containing: "A (double ring) · cell (89, 127) · step 0")
        app.buttons["lab.probe.rim"].click()
        waitForText("lab.probe.readout", containing: "cell (63, 127) · step 0")
        waitForText("lab.probe.comparison", containing: "B moves faster; A spins faster. Fast motion is not the same as spin.")
        captureProbe("paused-core-rim")
        app.buttons["lab.probe.advance"].click()
        waitForText("lab.probe.prompt", containing: "Speed measures motion past a point")
        app.checkBoxes["lab.probe.calculation"].click()
        waitForText("lab.probe.calculationText", containing: "ω ≈")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0", "Inspecting never advances the lesson")
        // Locks need a sampled range; locking and unlocking keeps the step.
        app.checkBoxes["field.3"].click()
        app.checkBoxes["lab.scale.curl"].click()
        waitForText("lab.scale.summary", containing: "Locked")
        app.checkBoxes["lab.scale.curl"].click()
        waitForText("lab.scale.summary", containing: "Auto")
        // Step clears A so the comparison is always same-step.
        command(XCUIKeyboardKey.rightArrow.rawValue)
        XCTAssertTrue(app.staticTexts["Step 1"].waitForExistence(timeout: 5))
        waitForText("lab.probe.pinned", containing: "A: none pinned")
        waitForText("lab.probe.readout", containing: "step 1")
        // Running shows its step; Pin pauses and waits for the represented step.
        app.buttons["transport.pause"].click()
        app.buttons["lab.probe.pin"].click()
        XCTAssertTrue(app.buttons["Resume simulation"].waitForExistence(timeout: 5), "Pin pauses")
        waitForText("lab.probe.pinned", containing: "A (double ring) · cell (63, 127)")
        captureProbe("pinned-after-run")
        command("r")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        waitForText("lab.probe.pinned", containing: "A: none pinned")
        waitForText("lab.probe.readout", containing: "step 0")
        inspect.click()
        XCTAssertFalse(app.staticTexts["lab.probe.readout"].isHittable, "Leaving Inspect dismisses the inspector")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
    }

    func testProbeOppositeRotationRetryCanvasClicksAndLetterbox() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let adjustment = app.popUpButtons["experimentAdjustment"]
        adjustment.click(); adjustment.menuItems["Opposite rotation"].click()
        app.checkBoxes["lab.probe.inspect"].click()
        app.radioButtons["Right vortex"].click()
        app.buttons["lab.probe.core"].click()
        waitForText("lab.probe.readout", containing: "cell (166, 127)")
        waitForText("lab.probe.readout", containing: "Anticlockwise spin")
        // Clicking the canvas selects a cell and never adds dye, pauses differently or steps.
        let panel = app.windows["Simulation Controls"]
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).click()
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        waitForText("lab.probe.readout", containing: "B · cell (")
        XCTAssertFalse((app.staticTexts["lab.probe.readout"].value as? String ?? "").contains("(166, 127)"), "Canvas click must move B")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
        XCTAssertTrue(app.buttons["Run"].exists || app.buttons["Resume simulation"].exists, "Canvas clicks keep the lesson paused")
        let before = app.staticTexts["lab.probe.readout"].value as? String
        let frame = canvas.frame
        if abs(frame.width - frame.height) > 80 {
            panel.buttons[XCUIIdentifierCloseWindow].click()
            let offset = frame.width > frame.height ? CGVector(dx: 0.01, dy: 0.5) : CGVector(dx: 0.5, dy: 0.99)
            canvas.coordinate(withNormalizedOffset: offset).click()
            app.typeKey("k", modifierFlags: [.command, .option])
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["lab.probe.readout"].value as? String, before, "Letterbox clicks are rejected")
        }
        captureProbe("opposite-right-core")
        command("1")
        XCTAssertEqual(app.checkBoxes["lab.probe.inspect"].value as? Int ?? 0, 0, "Lesson change turns Inspect off")
    }

    // MARK: Fluid Lab B4/C3 — grid, paths and circulation

    private func captureLab(_ name: String) {
        for window in ["FluidDynamicsMetalOSX", "Simulation Controls"] {
            let capture = XCTAttachment(screenshot: app.windows[window].screenshot())
            capture.name = "Mac-lab-\(name)-\(window)"; capture.lifetime = .keepAlways; add(capture)
        }
    }
    private func step(_ count: Int) {
        let before = Int((app.staticTexts["stepCount"].value as? String ?? "Step 0").dropFirst(5)) ?? 0
        for _ in 0..<count { command(XCUIKeyboardKey.rightArrow.rawValue) }
        XCTAssertTrue(app.staticTexts["Step \(before + count)"].waitForExistence(timeout: 10))
    }
    /// Clicks the canvas with the controls panel out of the way, then reopens it.
    private func clickCanvas(_ offset: CGVector) {
        let panel = app.windows["Simulation Controls"]
        panel.buttons[XCUIIdentifierCloseWindow].click()
        app.windows["FluidDynamicsMetalOSX"].coordinate(withNormalizedOffset: offset).click()
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }
    private func readout(_ id: String) -> String { app.staticTexts[id].value as? String ?? "" }

    /// V1 first-delivery journey: create a vortex in Free Play, pause, compare local spin, measure circulation,
    /// release a grid and step once; the three views and Hide panels change only the panels.
    func testFreePlayFirstDeliveryJourneyAndReversibleViews() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        let panel = app.windows["Simulation Controls"]
        let investigate = panel.descendants(matching: .any)["vision.view.investigate"]
        XCTAssertTrue(investigate.waitForExistence(timeout: 5), "The view choice is pinned with the transport")
        XCTAssertFalse(app.checkBoxes["lab.grid.show"].exists, "Explore keeps the instruments out of the way")
        // Stir a vortex with the brush, then pause.
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let canvas = app.windows["FluidDynamicsMetalOSX"]
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
            .click(forDuration: 0.3, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        canvas.typeKey(XCUIKeyboardKey.space, modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Resume simulation"].waitForExistence(timeout: 5))
        let paused = readout("stepCount")
        investigate.click()
        XCTAssertTrue(app.checkBoxes["lab.grid.show"].waitForExistence(timeout: 5), "Investigate offers the Free Play instruments")
        XCTAssertEqual(readout("stepCount"), paused, "Changing view never steps")
        // Compare local spin with the probe at the same step.
        app.checkBoxes["lab.probe.inspect"].click()
        clickCanvas(CGVector(dx: 0.5, dy: 0.5))
        waitForText("lab.probe.readout", containing: paused.lowercased())
        app.checkBoxes["vision.operators.show"].click()
        waitForText("vision.operators.values", containing: "tr J")
        waitForText("vision.operators.result", containing: "Need one more step")
        app.buttons["vision.operators.term.4"].click()
        XCTAssertTrue(app.staticTexts["vision.operators.key"].exists)
        XCTAssertEqual(readout("stepCount"), paused)
        app.checkBoxes["vision.operators.show"].click()
        // Measure circulation and release a material grid without resetting the fluid.
        app.checkBoxes["lab.loop.show"].click()
        waitForText("lab.loop.readout", containing: "∮ u·dl")
        app.checkBoxes["lab.grid.show"].click()
        waitForText("lab.grid.readout", containing: "A/A₀ = 1.000")
        app.buttons["vision.grid.release"].click()
        waitForText("lab.grid.released", containing: "Released")
        XCTAssertEqual(readout("stepCount"), paused, "Release never resets or steps the fluid")
        captureLab("first-delivery-paused")
        step(1)
        waitForText("lab.loop.readout", containing: "Step \((Int(paused.dropFirst(5)) ?? 0) + 1)")
        // Learn and Explore are reversible and change only the panels.
        panel.descendants(matching: .any)["vision.view.learn"].click()
        XCTAssertTrue(app.staticTexts["vision.learn.heading"].waitForExistence(timeout: 5))
        panel.descendants(matching: .any)["vision.view.investigate"].click()
        XCTAssertEqual(app.checkBoxes["lab.grid.show"].value as? Int, 1, "Returning keeps the instruments")
        let hide = app.checkBoxes["vision.panels.hide"]
        hide.click()
        XCTAssertFalse(app.checkBoxes["lab.grid.show"].isHittable, "Hide panels leaves only the toolbar")
        XCTAssertTrue(app.buttons["transport.step"].isHittable, "Transport stays reachable")
        hide.click()
        XCTAssertTrue(app.checkBoxes["lab.grid.show"].waitForExistence(timeout: 5))
        panel.descendants(matching: .any)["vision.view.explore"].click()
        XCTAssertEqual(readout("stepCount"), "Step \((Int(paused.dropFirst(5)) ?? 0) + 1)")
    }

    func testMaterialGridSelectsCellsAndShowsUnreliableStateWithoutReseeding() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("4")
        let adjustment = app.popUpButtons["experimentAdjustment"]
        adjustment.click(); adjustment.menuItems["Strong"].click()
        let show = app.checkBoxes["lab.grid.show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.click()
        waitForText("lab.grid.prompt", containing: "what happens to its area")
        XCTAssertFalse(app.staticTexts["lab.grid.readout"].exists, "The reading waits for a prediction")
        app.buttons["lab.grid.predict.1"].click()
        waitForText("lab.grid.readout", containing: "Cell (4, 4) · step 0")
        waitForText("lab.grid.readout", containing: "A/A₀ = 1.000")
        step(20)
        waitForText("lab.grid.readout", containing: "step 20")
        app.buttons["lab.grid.cell.right"].click()
        waitForText("lab.grid.readout", containing: "Cell (5, 4) · step 20")
        // Selecting by clicking never stirs or steps.
        app.checkBoxes["lab.grid.select"].click()
        clickCanvas(CGVector(dx: 0.36, dy: 0.62))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 20")
        XCTAssertFalse(readout("lab.grid.readout").contains("Cell (5, 4)"), "A canvas click selects another cell")
        captureLab("grid-strong-step20")
        // Strong stirring eventually folds the selected cell: the reading discloses it instead of a ratio.
        app.buttons["transport.pause"].click()
        let unreliable = NSPredicate(format: "value CONTAINS 'Unreliable' OR value CONTAINS 'unreliable'")
        let found = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: unreliable, object: app.staticTexts["lab.grid.readout"])], timeout: 30)
        app.buttons["transport.pause"].click()
        XCTAssertEqual(found, .completed, "Strong stirring must reach an unreliable outline; got \(readout("lab.grid.readout"))")
        let paused = app.staticTexts["stepCount"].value as? String
        app.checkBoxes["lab.grid.why"].click()
        waitForText("lab.grid.whyText", containing: "within a few percent")
        app.checkBoxes["lab.grid.calculation"].click()
        waitForText("lab.grid.calculationText", containing: "32 boundary points")
        // Styles change only the picture.
        for style in ["Ink", "Engraved", "Plain"] {
            app.radioButtons[style].click()
            XCTAssertEqual(app.staticTexts["stepCount"].value as? String, paused, "Changing style never steps or reseeds")
            if style == "Engraved" { captureLab("grid-engraved") }
        }
        command("r")
        waitForText("lab.grid.readout", containing: "step 0")
        XCTAssertEqual(app.checkBoxes["lab.grid.show"].value as? Int, 1, "Restart keeps the grid shown")
    }

    func testPrescribedReturn() {
        let id = "vision.prescribed."
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout:10))
        app.buttons["Pause simulation"].click()
        let before = readout("stepCount")
        app.buttons[id+"open"].click()
        waitForText(id+"roots",containing:"centre")
        app.buttons[id+"preset.4"].click()
        waitForText(id+"question",containing:"stripe")
        app.radioButtons["Bends"].click()
        waitForText(id+"answer",containing:"0.25")
        app.checkBoxes[id+"instruments"].click()
        waitForText(id+"integral",containing:"curl integral")
        app.buttons[id+"step"].click()
        waitForText(id+"clock",containing:"0.0083")
        app.radioButtons["Ride parcel"].click()
        waitForText(id+"probe",containing:"Parcel")
        app.buttons[id+"reverse"].click()
        waitForText(id+"error",containing:"Survivor RMS")
        app.buttons[id+"preset.1"].click()
        waitForText(id+"roots",containing:"saddle")
        app.buttons[id+"apply"].click()
        waitForText(id+"roots",containing:"saddle")
        app.textFields[id+"u"].click()
        app.typeKey("a",modifierFlags:.command)
        app.typeText("1/0")
        app.buttons[id+"apply"].click()
        waitForText(id+"message",containing:"denominator")
        app.buttons[id+"diffuse"].click()
        waitForText(id+"clock",containing:"0.25 P")
        app.buttons[id+"close"].click()
        XCTAssertEqual(readout("stepCount"),before)
    }

    func testInkPlaybackAndEngraving() {
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout:10))
        app.buttons["Pause simulation"].click()
        let original = readout("stepCount")
        app.radioButtons["¼×"].click()
        app.checkBoxes["vision.ink.show"].click()
        waitForText("vision.ink.result",containing:"no dye")
        app.buttons["vision.ink.ribbons"].click()
        waitForText("vision.ink.result",containing:"Overlap: 0")
        app.radioButtons["Half"].click()
        app.radioButtons["B only"].click()
        app.radioButtons["Amber B"].click()
        app.buttons["vision.ink.clear"].click()
        waitForText("vision.ink.result",containing:"no dye")
        app.checkBoxes["vision.ink.show"].click()
        app.radioButtons["Engraved"].click()
        waitForText("vision.lic.quality",containing:"Paused")
        XCTAssertEqual(readout("stepCount"),original)
        app.buttons["Resume simulation"].click()
        waitForText("vision.lic.quality",containing:"Moving")
    }

    func testQuantitativeFields() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout:10))
        command("3")
        app.checkBoxes["vision.fields.show"].click()
        waitForText("vision.fields.legend",containing:"Step 0:")
        app.buttons["vision.fields.quantity.4"].click()
        waitForText("vision.fields.legend",containing:"1/step²")
        app.buttons["vision.fields.halve"].click()
        waitForText("vision.fields.legend",containing:"Clipped:")
        app.checkBoxes["vision.fields.contours"].click()
        XCTAssertEqual(readout("stepCount"),"Step 0")
    }

    func testHistoryCursorTracksAcceptedSteps() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        app.checkBoxes["vision.history.show"].click()
        step(2)
        waitForText("vision.history.readout", containing: "Step 2:")
        app.buttons["vision.history.previous"].click()
        waitForText("vision.history.readout", containing: "Step 1:")
        XCTAssertEqual(readout("stepCount"),"Step 2")
        command("r")
        waitForText("vision.history.readout", containing: "Step to begin")
    }

    func testStreamlineAndTrailShareASeedAndRestartTogether() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("2")
        app.checkBoxes["lab.paths.streamline"].click()
        app.checkBoxes["lab.paths.trail"].click()
        app.checkBoxes["vision.streak.show"].click()
        waitForText("vision.streak.count", containing: "Releases retained: 1.")
        waitForText("lab.paths.prompt", containing: "dashed streamline")
        XCTAssertFalse(app.staticTexts["lab.paths.readout"].exists)
        app.buttons["lab.paths.predict.0"].click()
        waitForText("lab.paths.readout", containing: "Step 0")
        step(30)
        waitForText("lab.paths.readout", containing: "Step 30")
        waitForText("lab.paths.readout", containing: "Trail since step 0")
        captureLab("paths-advection-step30")
        app.buttons["lab.paths.seed.up"].click()
        waitForText("lab.paths.readout", containing: "Trail since step 30")
        app.checkBoxes["lab.paths.place"].click()
        clickCanvas(CGVector(dx: 0.45, dy: 0.4))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 30", "Placing the seed never steps")
        waitForText("lab.paths.readout", containing: "Trail since step 30")
        XCTAssertFalse(readout("lab.paths.readout").contains("seed (179.2, 120.0)"), "A canvas click moves the seed")
        captureLab("paths-seed-placed")
        app.buttons["lab.paths.seed.reset"].click()
        waitForText("lab.paths.readout", containing: "seed (179.2, 128.0)")
        app.checkBoxes["lab.paths.why"].click()
        waitForText("lab.paths.whyText", containing: "frozen at this step")
        app.checkBoxes["lab.paths.calculation"].click()
        waitForText("lab.paths.calculationText", containing: "midpoint steps of 0.5 cell")
        command("3")
        XCTAssertEqual(app.checkBoxes["lab.paths.streamline"].value as? Int, 0, "Changing lesson resets the tools")
    }

    func testCirculationLoopComparesBoundaryAndAreaForOppositeCores() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let adjustment = app.popUpButtons["experimentAdjustment"]
        adjustment.click(); adjustment.menuItems["Opposite rotation"].click()
        app.checkBoxes["lab.loop.show"].click()
        waitForText("lab.loop.prompt", containing: "Opposite rotation")
        XCTAssertFalse(app.staticTexts["lab.loop.readout"].exists, "No number before a prediction")
        app.radioButtons["Both cores"].click()
        app.buttons["lab.loop.predict.2"].click()
        waitForText("lab.loop.readout", containing: "radius 64.0")
        waitForText("lab.loop.readout", containing: "∮ u·dl = 0.00")
        waitForText("lab.loop.readout", containing: "One core alone: −125.")
        waitForText("lab.loop.feedback", containing: "as you predicted")
        captureLab("loop-opposite-both")
        app.checkBoxes["vision.polygon.show"].click()
        app.buttons["vision.polygon.rectangle"].click()
        waitForText("vision.polygon.result", containing: "Step 0")
        app.buttons["vision.polygon.vertexRight"].click()
        waitForText("vision.polygon.result", containing: "absolute error")
        app.checkBoxes["vision.polygon.show"].click()
        app.checkBoxes["lab.loop.calculation"].click()
        waitForText("lab.loop.calculationText", containing: "512 midpoint samples")
        app.buttons["lab.loop.resolution.0"].click()
        waitForText("lab.loop.calculationText", containing: "128 midpoint samples")
        app.buttons["lab.loop.move.right"].click()
        waitForText("lab.loop.readout", containing: "centre (132.0, 128.0)")
        app.checkBoxes["lab.loop.contours"].click()
        waitForText("lab.loop.contourLegend", containing: "locked range")
        // Clicking near the edge recentres the loop where it cannot be measured.
        let frame = app.windows["FluidDynamicsMetalOSX"].frame
        let side = min(frame.width, frame.height) / max(frame.width, 1)
        clickCanvas(CGVector(dx: frame.width >= frame.height ? 0.5 + 0.40 * side : 0.92, dy: 0.5))
        waitForText("lab.loop.readout", containing: "No reading")
        XCTAssertFalse(readout("lab.loop.readout").contains("∮"))
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0", "Loop interaction never steps")
        app.radioButtons["One core"].click()
        waitForText("lab.loop.readout", containing: "radius 30.0")
        adjustment.click(); adjustment.menuItems["Same rotation"].click()
        XCTAssertEqual(app.checkBoxes["lab.loop.show"].value as? Int, 1, "Changing the adjustment restarts but keeps the loop")
        app.radioButtons["Both cores"].click()
        app.buttons["lab.loop.predict.0"].click()
        waitForText("lab.loop.readout", containing: "both cores ÷ one core = 1.27")
        captureLab("loop-same-both")
        app.checkBoxes["lab.loop.why"].click()
        waitForText("lab.loop.whyText", containing: "not of every flow")
    }

    func testEquationExplorerCapturesOneStepAndReplaysEveryStage() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let show = app.checkBoxes["lab.projection.show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.click()
        waitForText("lab.projection.status", containing: "without changing the simulation")
        app.buttons["lab.projection.capture.arm"].click()
        waitForText("lab.projection.status", containing: "Armed")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0", "Arming never steps")
        step(1)
        waitForText("lab.projection.status", containing: "Captured step 0 → 1.")
        XCTAssertFalse(app.staticTexts["lab.projection.readout"].exists, "No number before a prediction")
        app.buttons["lab.projection.predict.1"].click()
        waitForText("lab.projection.readout", containing: "% removed")
        waitForText("lab.projection.feedback", containing: "Measured:")
        XCTAssertTrue(app.descendants(matching: .any)["lab.projection.plot"].exists, "Residual plot")
        for (index, stage) in ["Velocity at the start", "Dye after transport", "Velocity after transport", "external force",
                               "swirl enhancement", "Divergence before", "Pressure", "pressure correction", "Divergence after"].enumerated() {
            app.buttons["lab.projection.stage.\(index + 1)"].click()
            XCTAssertTrue((app.buttons["lab.projection.stage.\(index + 1)"].title).contains(stage))
            waitForText("lab.projection.scale", containing: index == 1 ? "square-root" : "Common scale")
            if index == 5 { captureLab("projection-divergence-before") }
        }
        app.radioButtons["5"].click()
        waitForText("lab.projection.stageReadout", containing: "after 5 iterations")
        captureLab("projection-divergence-after-5")
        app.buttons["lab.projection.stage.7"].click()
        app.radioButtons["0"].click()
        waitForText("lab.projection.stageReadout", containing: "Pressure after 0 iterations")
        app.checkBoxes["lab.projection.calculation"].click()
        waitForText("lab.projection.calculationText", containing: "checkerboard")
        app.checkBoxes["lab.projection.why"].click()
        waitForText("lab.projection.whyText", containing: "not a calibrated viscosity")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 1", "Browsing never steps")
        app.buttons["lab.projection.stage.0"].click()
        app.buttons["lab.projection.capture.clear"].click()
        waitForText("lab.projection.status", containing: "without changing the simulation")
        // Restart clears an armed capture; arming again captures the next step.
        app.buttons["lab.projection.capture.arm"].click()
        app.buttons["transport.restart"].click()
        waitForText("lab.projection.status", containing: "without changing the simulation")
        app.buttons["lab.projection.capture.arm"].click(); step(1)
        waitForText("lab.projection.status", containing: "Captured step 0 → 1.")
        show.click()
        XCTAssertFalse(app.buttons["lab.projection.capture.arm"].exists, "Closing hides the explorer")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 1")
    }

    func testCavityJourney() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        let show = app.checkBoxes["lab.physical.show"]
        show.click()
        let before = app.staticTexts["stepCount"].value as? String
        app.buttons["lab.physical.more.3"].click()
        waitForText("lab.physical.units", containing: "Re = 100")
        app.buttons["lab.physical.predict.0"].click()
        app.buttons["lab.physical.step"].click()
        waitForText("lab.physical.readout", containing: "1 step ·")
        app.buttons["lab.physical.run"].click()
        app.buttons["lab.physical.pause"].click()
        XCTAssertTrue(app.buttons["lab.physical.run"].waitForExistence(timeout: 5))
        app.buttons["lab.physical.run"].click()
        waitForText("lab.physical.readout", containing: "t = 22.000 T · 18040 steps", timeout: 900)
        waitForText("lab.physical.readout", containing: "Main vortex near (0.616, 0.737)")
        waitForText("lab.physical.feedback", containing: "Consistent with the run")
        XCTAssertTrue(app.descendants(matching:.any)["lab.physical.plot"].exists)
        captureLab("cavity-finished")
        app.buttons["lab.physical.restart"].click()
        waitForText("lab.physical.readout", containing: "No resolved vortex yet")
        show.click()
        XCTAssertNotNil(before)
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String,before)
    }

    func testMatchedScalesJourney() {
        let fork = app.checkBoxes["lab.compare.show"]
        XCTAssertTrue(fork.waitForExistence(timeout: 10))
        fork.click()
        waitForText("lab.compare.swirl", containing: "B: zero swirl")
        app.radioButtons["A − B"].click()
        fork.click()
        app.checkBoxes["lab.physical.show"].click()
        waitForText("lab.physical.readout", containing: "0 steps")
        app.radioButtons["Resolution"].click()
        waitForText("vision.physical.pair.summary", containing: "128²")
        app.buttons["lab.physical.step"].click()
        waitForText("vision.physical.pair.summary", containing: "0.1 T")
        app.checkBoxes["vision.spectrum.show"].click()
        waitForText("vision.spectrum.summary", containing: "Peak shell 1:")
    }

    func testPhysicalExperimentJourney() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        let show = app.checkBoxes["lab.physical.show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.click()
        // Opening pauses Free Play: its step counter stays put until the experiment closes.
        let freePlayStep = app.staticTexts["stepCount"].value as? String
        waitForText("lab.physical.units", containing: "ν = 0.1 L²/T")
        waitForText("lab.physical.readout", containing: "t = 0.000 T · 0 steps")
        app.checkBoxes["vision.stream.show"].click()
        waitForText("vision.stream.error",containing:"Streamlines at")
        app.buttons["lab.physical.predict.0"].click()
        app.buttons["lab.physical.step"].click()
        waitForText("lab.physical.readout", containing: "1 step ·")
        app.buttons["lab.physical.run"].click()
        waitForText("lab.physical.readout", containing: "Finished at the verified end time", timeout: 60)
        waitForText("lab.physical.feedback", containing: "Consistent with the run")
        waitForText("lab.physical.readout", containing: "t = 1.000 T")
        XCTAssertTrue(app.descendants(matching: .any)["lab.physical.plot"].exists, "Measured and exact energy plot")
        captureLab("physical-swirl-finished")
        app.radioButtons["Channel flow"].click()
        waitForText("lab.physical.units", containing: "g = 0.8 L/T²")
        app.buttons["lab.physical.run"].click()
        waitForText("lab.physical.readout", containing: "Finished at the verified end time", timeout: 90)
        waitForText("lab.physical.readout", containing: "centre u = 0.99")
        captureLab("physical-channel-finished")
        app.radioButtons["Flow past a cylinder"].click()
        waitForText("lab.physical.units", containing: "Re = UD/ν = 100")
        app.buttons["lab.physical.run"].click()
        waitForText("lab.physical.readout", containing: "t = 6.", timeout: 90)
        app.buttons["lab.physical.pause"].click()
        XCTAssertTrue(app.buttons["lab.physical.run"].waitForExistence(timeout: 5), "Pause is immediate")
        captureLab("physical-cylinder-re100")
        app.checkBoxes["lab.physical.calculation"].click()
        waitForText("lab.physical.calculationText", containing: "St = fD/U")
        app.checkBoxes["lab.physical.legacy"].click()
        waitForText("lab.physical.legacyText", containing: "not viscosity")
        app.radioButtons["Re 20"].click()
        waitForText("lab.physical.units", containing: "Re = UD/ν = 20")
        waitForText("lab.physical.readout", containing: "0 steps")
        app.buttons["lab.physical.run"].click()
        waitForText("lab.physical.readout", containing: "t = 0.", timeout: 10)
        app.buttons["lab.physical.restart"].click()
        waitForText("lab.physical.readout", containing: "t = 0.000 T · 0 steps")
        show.click()
        XCTAssertFalse(app.buttons["lab.physical.run"].exists, "Closing hides the experiment")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, freePlayStep, "Free Play did not advance")
    }

    func testComparisonAdvancesAAndBTogether() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let show = app.checkBoxes["lab.compare.show"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.click()
        waitForText("lab.compare.setup", containing: "10 pressure iterations")
        XCTAssertFalse(app.checkBoxes["lab.loop.show"].exists, "Other tools are off while comparing")
        app.radioButtons["Rotation"].click()
        waitForText("lab.compare.setup", containing: "opposite rotation")
        XCTAssertFalse(app.staticTexts["lab.compare.readout"].exists, "No number before a prediction")
        app.buttons["lab.compare.predict.1"].click()
        waitForText("lab.compare.readout", containing: "Step 0 (latest; both runs at step 0)")
        step(3)
        waitForText("lab.compare.readout", containing: "Step 3 (latest; both runs at step 3)")
        waitForText("lab.compare.feedback", containing: "So far, at step 3")
        captureLab("compare-default-view")
        app.radioButtons["A − B"].click()
        waitForText("lab.compare.layout", containing: "Showing A − B.")
        captureLab("compare-difference")
        app.buttons["lab.compare.cursor.back"].click()
        waitForText("lab.compare.readout", containing: "Step 2 of 3 recorded")
        app.buttons["lab.compare.cursor.latest"].click()
        waitForText("lab.compare.readout", containing: "Step 3 (latest")
        XCTAssertTrue(app.descendants(matching: .any)["lab.compare.energyPlot"].exists, "Energy history")
        app.checkBoxes["lab.compare.calculation"].click()
        waitForText("lab.compare.calculationText", containing: "at most 601 entries")
        app.buttons["transport.restart"].click()
        waitForText("lab.compare.readout", containing: "Step 0 (latest; both runs at step 0)")
        show.click()
        XCTAssertTrue(app.checkBoxes["lab.loop.show"].waitForExistence(timeout: 5), "Tools return after the comparison")
        XCTAssertEqual(app.staticTexts["stepCount"].value as? String, "Step 0")
    }

    // MARK: V10 — combined laboratory

    /// The number after `prefix` in a readout, such as the ∮ of a polygon.
    private func value(after prefix: String, in id: String) -> Double? {
        guard let tail = readout(id).components(separatedBy: prefix).dropFirst().first else { return nil }
        return Double(tail.replacingOccurrences(of: "−", with: "-").prefix { "-0123456789.".contains($0) })
    }
    private func pressureRange() -> String? {
        readout("vision.fields.legend").components(separatedBy: ": ").dropFirst().first?.components(separatedBy: " pressure").first
    }

    /// Probe, magnifier, polygon cancellation and locked pressure contours share one step of one scene.
    func testInstrumentsAgreeOnOneSharedStep() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let adjustment = app.popUpButtons["experimentAdjustment"]
        adjustment.click(); adjustment.menuItems["Opposite rotation"].click()
        app.checkBoxes["lab.probe.inspect"].click(); app.buttons["lab.probe.core"].click()
        waitForText("lab.probe.readout", containing: "cell (89, 127) · step 0")
        app.checkBoxes["lab.loop.show"].click()
        app.checkBoxes["vision.polygon.show"].click(); app.buttons["vision.polygon.rectangle"].click()
        waitForText("vision.polygon.result", containing: "Step 0")
        XCTAssertLessThan(abs(value(after: "∮ u·dl = ", in: "vision.polygon.result") ?? .infinity), 1,
                          "Opposite cores cancel: \(readout("vision.polygon.result"))")
        step(1)
        app.checkBoxes["vision.fields.show"].click(); app.buttons["vision.fields.quantity.1"].click()
        waitForText("vision.fields.legend", containing: "Step 1: ")
        waitForText("vision.fields.legend", containing: "positive solid, negative dashed")
        app.radioButtons["Lock"].click()
        waitForText("vision.fields.legend", containing: "Step 1: ")
        let locked = pressureRange()
        XCTAssertNotNil(locked)
        step(3)
        waitForText("vision.fields.legend", containing: "Step 4: ")
        XCTAssertEqual(pressureRange(), locked, "A locked pressure scale keeps its range as the field changes")
        waitForText("vision.polygon.result", containing: "Step 4")
        waitForText("lab.probe.readout", containing: "cell (89, 127) · step 4")
        captureLab("v10-shared-step")
    }

    /// Menu keys and Space drive the experiment on screen; Free Play waits, and a resize meanwhile is applied to it.
    func testCoveringSessionsHoldFreePlayThroughTransportAndResize() {
        XCTAssertTrue(app.buttons["Pause simulation"].waitForExistence(timeout: 10))
        app.buttons["Pause simulation"].click()
        app.windows["Simulation Controls"].descendants(matching: .any)["vision.view.investigate"].click()
        app.checkBoxes["lab.grid.show"].click()
        waitForText("lab.grid.readout", containing: "A/A₀ = 1.000")
        let held = readout("stepCount")
        app.checkBoxes["lab.physical.show"].click()
        waitForText("lab.physical.readout", containing: "0 steps")
        XCTAssertEqual(app.buttons["transport.restart"].label, "Restart experiment")
        command(XCUIKeyboardKey.rightArrow.rawValue)
        waitForText("lab.physical.readout", containing: "1 step ·")
        command("p")
        waitForText("lab.physical.readout", containing: "Finished at the verified end time", timeout: 60)
        XCTAssertFalse(app.buttons["transport.pause"].isEnabled || app.buttons["transport.step"].isEnabled, "A finished run offers only Restart")
        command("r")
        waitForText("lab.physical.readout", containing: "0 steps")
        app.checkBoxes["lab.physical.show"].click()
        XCTAssertEqual(readout("stepCount"), held, "The physical transport never touched Free Play")
        app.buttons["vision.prescribed.open"].click()
        waitForText("vision.prescribed.roots", containing: "centre")
        command(XCUIKeyboardKey.rightArrow.rawValue)
        waitForText("vision.prescribed.clock", containing: "0.0083")
        let canvas = app.windows["FluidDynamicsMetalOSX"], before = canvas.frame.size
        let corner = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -90, dy: -60)))
        XCTAssertNotEqual(canvas.frame.size, before, "The window must actually resize")
        app.buttons["vision.prescribed.close"].click()
        XCTAssertEqual(readout("stepCount"), held)
        waitForText("vision.input.notice", containing: "Grid resized to")
        waitForText("lab.grid.readout", containing: "A/A₀ = 1.000")
        step(1)
        captureLab("v10-covered-resize")
    }

    func testBackgroundHoldsThePausedInvestigation() {
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        app.checkBoxes["lab.probe.inspect"].click(); app.buttons["lab.probe.core"].click()
        step(2)
        waitForText("lab.probe.readout", containing: "cell (89, 127) · step 2")
        let reading = readout("lab.probe.readout")
        app.typeKey("h", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.windows["Simulation Controls"].waitForExistence(timeout: 5))
        XCTAssertEqual(readout("stepCount"), "Step 2")
        XCTAssertEqual(readout("lab.probe.readout"), reading, "The reading survives the background unchanged")
        step(1)
        waitForText("lab.probe.readout", containing: "step 3")
    }

    /// A narrow panel wraps the instruments instead of clipping them, and Tab reaches them.
    func testConstrainedPanelKeepsInstrumentsReachable() {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["--fluid3d-test-visible-width=256"]
        app.launch()
        XCTAssertTrue(app.popUpButtons["experimentSelector"].waitForExistence(timeout: 10))
        command("3")
        let panel = app.windows["Simulation Controls"]
        XCTAssertLessThanOrEqual(panel.frame.width, 260)
        for id in ["transport.pause", "transport.step", "transport.restart"] { XCTAssertTrue(app.buttons[id].isHittable, id) }
        for name in ["explore", "learn", "investigate"] {
            let view = panel.descendants(matching: .any)["vision.view." + name]
            XCTAssertTrue(view.isHittable && panel.frame.contains(view.frame), "\(name) must fit the narrow panel")
        }
        let scroll = panel.scrollViews.firstMatch
        for id in ["lab.probe.inspect", "lab.grid.show", "lab.loop.show"] {
            let control = app.checkBoxes[id]
            reveal(control, in: scroll)
            XCTAssertTrue(control.frame.minX >= panel.frame.minX && control.frame.maxX <= panel.frame.maxX, "\(id) is clipped")
            control.click()
            XCTAssertEqual(control.value as? Int, 1, id)
        }
        XCTAssertEqual(readout("stepCount"), "Step 0")
        captureLab("v10-narrow-panel")
    }

    private func command(_ key: String) {
        app.activate()
        app.typeKey(key, modifierFlags: .command)
    }

    private func assertSelectorValue(_ expected: String, in selector: XCUIElement,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: selector)
        let result = XCTWaiter.wait(for: [expectation], timeout: 5)
        XCTAssertEqual(result, .completed,
                       "Expected selector value \(expected), got \(String(describing: selector.value))",
                       file: file, line: line)
    }

    private func assertSelected(_ expected: String, among fields: [String], file: StaticString = #filePath, line: UInt = #line) {
        for name in fields {
            XCTAssertEqual(app.checkBoxes[name].value as? String, name == expected ? "Selected" : "Not selected", file: file, line: line)
        }
    }
}
