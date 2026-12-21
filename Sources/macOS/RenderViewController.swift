//
//  RenderViewController.swift
//  FluidDynamicsMetalOSX
//
//  Created by Andrei-Sergiu Pițiș on 16/12/2017.
//  Copyright © 2017 Andrei-Sergiu Pițiș. All rights reserved.
//

import AppKit
import MetalKit

/// Utility panel that stays non-miniaturizable itself but forwards Window > Minimize
/// (Command-M) to the canvas window, so the existing willMiniaturize path orders the
/// panel out and freezes evolution while the panel is key.
private final class SimulationControlsPanel: NSPanel {
    weak var canvasWindow: NSWindow?

    private var canForwardMinimize: Bool {
        guard let window = canvasWindow else { return false }
        return window.styleMask.contains(.miniaturizable) && !window.isMiniaturized
    }

    override func performMiniaturize(_ sender: Any?) {
        guard canForwardMinimize, let window = canvasWindow else {
            NSSound.beep()
            return
        }
        window.performMiniaturize(sender)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSWindow.performMiniaturize(_:)) { return canForwardMinimize }
        return super.validateMenuItem(item)
    }
}

class RenderViewController: NSViewController, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private enum InspectionSliderKind: Int {
        case depth
        case orbit
        case elevation
        case zoom
    }

    private static let selectableModes: [(identity: String, mode: SimulationMode)] = [
        ("freePlay", .freePlay),
        ("advection", .experiment(.advection)),
        ("interactingVortices", .experiment(.interactingVortices)),
        ("dyeStretching", .experiment(.dyeStretching)),
        ("dyeAdvection3D", .dyeAdvection3D),
        ("vortexRing3D", .vortexRing3D),
    ]

    var renderer: Renderer!
    private var freePlayPreview: FreePlayPreviewView?
    private var canvasAccessibilityBeforePreview: (isElement: Bool, role: NSAccessibility.Role?)?
    private let experimentSelector = NSPopUpButton()
    private lazy var experimentThumbnails: [String: NSImage] = Dictionary(
        uniqueKeysWithValues: Self.selectableModes.compactMap { entry in
            guard let image = NSImage(named: NSImage.Name(entry.mode.thumbnailName))?.copy() as? NSImage else {
                return nil
            }
            image.size = NSSize(width: 32, height: 32)
            image.isTemplate = false
            return (entry.identity, image)
        }
    )
    private let stepButton = NSButton(title: "Step", target: nil, action: nil)
    private let restartButton = NSButton(title: "Reset fluid", target: nil, action: nil)
    private let stepLabel = NSTextField(wrappingLabelWithString: "Step 0")
    private let lessonGroup = NSStackView()
    private let question = NSTextField(wrappingLabelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let adjustmentLabel = NSTextField(labelWithString: "")
    private let adjustmentSelector = NSPopUpButton()
    private let colourLegend = ColourLegendView()
    private let threeDColourLegend = ColourLegendView()
    private let legend = NSTextField(wrappingLabelWithString: "")
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let twoDBodyStack = NSStackView()
    private let threeDBodyStack = NSStackView()
    private let threeDIntroStack = NSStackView()
    private let threeDLegendStack = NSStackView()
    private let threeDHeading = NSTextField(wrappingLabelWithString: "3D Dye Advection")
    private let ringNote = NSTextField(wrappingLabelWithString: "Qualitative · Predict which way the ring will travel along Z. The XZ slice cuts the ring twice. Step to follow both cores, or choose Volume. Circulation carries the ring without a continuing push. One cell is 1/64 of the cube. Numerical smoothing widens the core and loses dye over 120 steps.")
    private let threeDSlice = NSTextField(wrappingLabelWithString: "XY slice · Z depth: 50%")
    private let threeDConcentration = NSTextField(labelWithString: "Dye concentration")
    private let threeDLegend = NSTextField(wrappingLabelWithString: "Less dye → More dye · square-root scale")
    private let threeDNote = NSTextField(wrappingLabelWithString: "This slice shows dye carried by an evolving 3D flow. Brighter areas contain more dye; a square-root brightness scale makes faint dye easier to see. Dye can move out of the plane and back. Pale-cyan dots are passive tracers. Tracers behind the opaque slice are hidden, even where the slice is black. There is no explicit dye fading, but numerical advection can smooth the dye. Steps count solver advances, not seconds.")
    private let inspectionSliceStack = NSStackView()
    private let inspectionTracerStack = NSStackView()
    private let inspectionCameraStack = NSStackView()
    private let inspectionPlaneControl = NSSegmentedControl(
        labels: ["XY", "XZ", "YZ"], trackingMode: .selectOne, target: nil, action: nil
    )
    private let inspectionDepthSlider = InspectionSlider3D(frame: .zero)
    private let inspectionDepthValue = NSTextField(labelWithString: "Z depth: 50%")
    private let inspectionCentreSliceButton = NSButton(title: "Centre Slice", target: nil, action: nil)
    private let inspectionShowTracersButton = NSButton(
        checkboxWithTitle: "Show Tracers", target: nil, action: nil
    )
    private let inspectionTracerHelp = NSTextField(
        wrappingLabelWithString: "Pale-cyan dots follow the flow, even while hidden."
    )
    // H3 — volume view, clip plane, streamtubes and the disappearing-dye question.
    private let inspectionViewStack = NSStackView()
    private let volumeDisplayControl = NSSegmentedControl(
        labels: ["Slice", "Volume", "Combined"], trackingMode: .selectOne, target: nil, action: nil
    )
    private let volumeClipPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let volumeTubesButton = NSButton(checkboxWithTitle: "Show Streamtubes", target: nil, action: nil)
    private let curlSurfaceButton = NSButton(checkboxWithTitle: "Curl surface", target: nil, action: nil)
    private let dyeLightButton = NSButton(checkboxWithTitle: "Light dye", target: nil, action: nil)
    private let curlLevels = NSSegmentedControl(labels: ["0.5", "1", "2", "4"], trackingMode: .selectOne, target: nil, action: nil)
    private let curlLegend = NSTextField(wrappingLabelWithString: "")
    private let volumeViewHelp = NSTextField(wrappingLabelWithString: "")
    private let volumeQuestion = NSTextField(
        wrappingLabelWithString: "Dye can drift out of the slice. When it does, has it disappeared?"
    )
    private let volumePredictGone = NSButton(radioButtonWithTitle: "Yes, it has gone", target: nil, action: nil)
    private let volumePredictMoved = NSButton(radioButtonWithTitle: "No, it left the plane", target: nil, action: nil)
    private let volumeCompareButton = NSButton(title: "Compare with Volume", target: nil, action: nil)
    private let volumeExplanation = NSTextField(wrappingLabelWithString: "")
    private enum VolumePrediction { case gone, moved }
    private var volumePrediction: VolumePrediction?
    private var volumeCompared = false
    private let inspectionOrbitSlider = InspectionSlider3D(frame: .zero)
    private let inspectionOrbitValue = NSTextField(labelWithString: "+25°")
    private let inspectionElevationSlider = InspectionSlider3D(frame: .zero)
    private let inspectionElevationValue = NSTextField(labelWithString: "+18°")
    private let inspectionZoomSlider = InspectionSlider3D(frame: .zero)
    private let inspectionZoomValue = NSTextField(labelWithString: "100%")
    private let inspectionResetCameraButton = NSButton(title: "Reset Camera", target: nil, action: nil)
    private let orientationGuide = OrientationGuide3DView(frame: .zero)
    private let aboutButton = NSButton(title: "About this simulation", target: nil, action: nil)
    private let aboutText = NSTextField(wrappingLabelWithString: LearningCopy.about)
    private let startingOutlineButton = NSButton(checkboxWithTitle: "Show starting outline", target: nil, action: nil)
    // Fluid Lab speed-and-spin probe
    private let probeGroup = NSStackView()
    private let probeToolsGroup = NSStackView()
    private let probeLessonGroup = NSStackView()
    private let probeInspectButton = NSButton(checkboxWithTitle: "Inspect speed and spin", target: nil, action: nil)
    private let probePrompt = NSTextField(wrappingLabelWithString: "")
    private let probePredictionRow = NSStackView()
    private let probePredictCoreButton = NSButton(title: "At the centre", target: nil, action: nil)
    private let probePredictRimButton = NSButton(title: "Where it moves fastest", target: nil, action: nil)
    private let probeVortexControl = NSSegmentedControl(labels: ProbeVortex.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let probeJumpRow = NSStackView()
    private let probeCoreButton = NSButton(title: "Core", target: nil, action: nil)
    private let probeRimButton = NSButton(title: "Rim", target: nil, action: nil)
    private let probePinButton = NSButton(title: "Pin as A", target: nil, action: nil)
    private let probeReadout = NSTextField(wrappingLabelWithString: "")
    private let probePinned = NSTextField(wrappingLabelWithString: "")
    private let probeComparison = NSTextField(wrappingLabelWithString: "")
    private let probeAdvanceButton = NSButton(title: "Why?", target: nil, action: nil)
    private let probeCalculationButton = NSButton(checkboxWithTitle: "Show calculation", target: nil, action: nil)
    private let probeCalculation = NSTextField(wrappingLabelWithString: "")
    private let probeRetryRow = NSStackView()
    private let probePredictClockwiseButton = NSButton(title: "Clockwise", target: nil, action: nil)
    private let probePredictAnticlockwiseButton = NSButton(title: "Anticlockwise", target: nil, action: nil)
    private let probeRetryFeedback = NSTextField(wrappingLabelWithString: "")
    private let probeSpeedLockButton = NSButton(checkboxWithTitle: "Lock speed colour scale", target: nil, action: nil)
    private let probeCurlLockButton = NSButton(checkboxWithTitle: "Lock curl colour scale", target: nil, action: nil)
    private let probeScaleSummary = NSTextField(wrappingLabelWithString: "")
    private let probeWheelNote = NSTextField(wrappingLabelWithString: ProbeLessonCopy.wheel)
    private var probeDragActive = false
    // Fluid Lab grid, paths, loop and style panels (shared model, B4/C3)
    private let labPanel = LabPanelView()
    private let layers = NSPopUpButton(frame: .zero, pullsDown: true)
    private let equation = NSTextField(labelWithString: "")
    private var labPointerActive = false
    private var displayedProbeModel: ProbePanelModel?
    private var overlayButtons: [NSButton] = []
    private let bodyStack = NSStackView()
    private let pinnedStack = NSStackView()
    /// V1.4: Explore / Learn / Investigate and Hide panels, pinned with the transport so they stay reachable.
    private let workspaceRow = NSStackView()
    private var workspaceButtons: [WorkspaceView: NSButton] = [:]
    private let hidePanelsButton = NSButton(checkboxWithTitle: "Hide panels", target: nil, action: nil)
    private var displayedLesson: ExperimentID?
    private var displayedInspection: InspectionState3D?
    private var mouseHeld = false
    private var rebaseDrag = false
    private var inspectionDragActive = false
    private var inspectionDragLastPoint: CGPoint?
    private var rebaseInspectionDrag = false
    private var lastCanvasSize: CGSize = .zero
    private var canvasTrackingArea: NSTrackingArea?
    private let hud = NSView()
    private let fieldGroup = NSStackView()
    private let controlsScroll = NSScrollView()
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let tuningButton = NSButton(title: "Show Tuning", target: nil, action: nil)
    private let transportStack = NSStackView()
    private let primaryTransportRow = NSStackView()
    private let restartTransportRow = NSStackView()
    private let tuningGroup = NSStackView()
    private var tuningSliders: [TuningControl: NSSlider] = [:]
    private var tuningValues: [TuningControl: NSTextField] = [:]
    private var isTuningExpanded = false
    private var fieldButtons: [DisplayField: NSButton] = [:]
    private var controlsPanel: SimulationControlsPanel?
    private weak var simulationMenu: NSMenu?
    private var panelConfigured = false
    private var canvasFrameFitted = false
    private var restorePanelAfterMinimize = false
    private var modeTransitionInProgress = false
    private var modeTransitionSource: SimulationMode?
    private var isPresentingModeFailure = false
    private var hudWidth: NSLayoutConstraint?
    private var hudHeight: NSLayoutConstraint?
#if DEBUG
    private var testVisibleWidthOverride: CGFloat? {
        let prefix = "--fluid3d-test-visible-width="
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
              let width = argument.split(separator: "=", maxSplits: 1).last.flatMap({ Double($0) }),
              width >= 256 else { return nil }
        return CGFloat(width)
    }
#endif
    var metalView: MTKView {
        return view as! MTKView
    }

    var eventMonitor: Any?

    override func viewDidLoad() {
        super.viewDidLoad()
        Task.detached(priority: .utility) { _ = RingRecipe3D.cached }

        renderer = Renderer(metalView: metalView, threeDFactory: makeThreeDSessionFactory())
        metalView.delegate = renderer

        installControls()
        installFreePlayPreview()
        renderer.stateDidChange = { [weak self] in
            self?.refreshTransport()
            self?.refreshInspectionControls()
            self?.refreshProbeControls()
            self?.refreshLabPanel()
        }
        renderer.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        renderer.modeOutcomeDidChange = { [weak self] outcome in
            guard let self else { return }
            let sourceMode = self.modeTransitionSource
            self.modeTransitionSource = nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshControls()
                if outcome.errorMessage != nil, outcome.requestedMode.is3D {
                    self.presentThreeDModeFailure(outcome: outcome, sourceMode: sourceMode)
                }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(resignActive), name: NSApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in
            guard let self else { return $0 }
            guard $0.window == self.view.window || $0.window == self.controlsPanel else { return $0 }
            guard $0.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return $0 }
            // AppKit may forward a focused button's Space through keyDown to the
            // controller. Activate it here so that forwarding cannot also pause.
            if $0.keyCode == 0x31, let button = $0.window?.firstResponder as? NSButton {
                button.performClick(nil); return nil
            }
            if $0.keyCode == 0x30 {
                DispatchQueue.main.async { [weak self] in self?.revealFocusedInspectionControl() }
                return $0
            }
            if $0.window?.firstResponder is NSControl || $0.window?.firstResponder is NSTextView { return $0 }
            // The separate controls panel owns its keys too. In particular,
            // AppKit can make the panel itself first responder after a mode
            // change; Space there must not fall through to canvas transport.
            if $0.window == self.controlsPanel { return $0 }
            if $0.keyCode == 0x31 || $0.keyCode == 0x01 {
                self.keyDown(with: $0)
                return nil
            }
            if self.renderer.state.probeOwnsInput, (0x7B...0x7E).contains($0.keyCode) {
                self.keyDown(with: $0)
                return nil
            }
            return $0
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        freePlayPreview?.playback.setActive(NSApp.isActive)
        view.window?.contentMinSize = NSSize(width: 320, height: 240)
        if let window = view.window {
            fitCanvasWindowToScreenOnce(window)
            NotificationCenter.default.addObserver(self, selector: #selector(canvasBecameMain),
                                                   name: NSWindow.didBecomeMainNotification, object: window)
            if window.isMainWindow { showControlsPanel() }
        }
    }

    private func installFreePlayPreview() {
        guard FreePlayPreviewPlayback.claimLaunchPreview() else { return }
        let preview = FreePlayPreviewView(reduceMotion: FreePlayPreviewPlayback.usesStill(
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
        preview.frame = metalView.bounds
        preview.autoresizingMask = [.width, .height]
        metalView.addSubview(preview, positioned: .below, relativeTo: nil)
        canvasAccessibilityBeforePreview = (metalView.isAccessibilityElement(), metalView.accessibilityRole())
        metalView.setAccessibilityElement(true)
        metalView.setAccessibilityRole(.image)
        metalView.setAccessibilityIdentifier("freePlayCanvas")
        freePlayPreview = preview
        refreshCanvasAccessibility()
    }

    private func refreshCanvasAccessibility() {
        if freePlayPreview != nil {
            metalView.setAccessibilityLabel("Fluid simulation canvas")
            metalView.setAccessibilityHelp(FreePlayPreviewPlayback.instruction)
        } else if !renderer.state.mode.is3D {
            metalView.setAccessibilityLabel(nil)
            metalView.setAccessibilityHelp(nil)
        }
    }

    @discardableResult
    private func dismissFreePlayPreview() -> Bool {
        guard let preview = freePlayPreview else { return false }
        freePlayPreview = nil
        preview.playback.stop()
        preview.removeFromSuperview()
        if let beforePreview = canvasAccessibilityBeforePreview {
            metalView.setAccessibilityElement(beforePreview.isElement)
            metalView.setAccessibilityRole(beforePreview.role)
            metalView.setAccessibilityIdentifier(nil)
            canvasAccessibilityBeforePreview = nil
        }
        refreshCanvasAccessibility()
        return true
    }

    @objc private func reduceMotionChanged() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { freePlayPreview?.playback.showStill() }
        renderer.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The storyboard positions the canvas with struts designed for a smaller
    /// screen; on some displays that leaves the bottom edge, including the
    /// resize corner, off-screen. Keep the top-left where possible and shrink
    /// only when the window cannot fit the visible frame.
    private func fitCanvasWindowToScreenOnce(_ window: NSWindow) {
        guard !canvasFrameFitted, let screen = window.screen ?? NSScreen.main else { return }
        canvasFrameFitted = true
        let fitted = Self.frame(window.frame, fittedTo: screen.visibleFrame)
        if fitted != window.frame { window.setFrame(fitted, display: true) }
    }

    static func frame(_ frame: NSRect, fittedTo visible: NSRect) -> NSRect {
        guard visible.width > 0, visible.height > 0 else { return frame }
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let top = min(frame.maxY, visible.maxY)
        let originY = max(visible.minY, top - height)
        let originX = min(max(frame.minX, visible.minX), visible.maxX - width)
        return NSRect(x: originX, y: originY, width: width, height: height)
    }

    @objc private func canvasBecameMain() {
        if !panelConfigured { showControlsPanel() }
    }

    private func showControlsPanel() {
        guard let panel = controlsPanel, let window = view.window else { return }
        if !panelConfigured {
            panelConfigured = true
            panel.canvasWindow = window
            updateControlLayout()
            let restored = panel.setFrameUsingName("SimulationControls")
            if !restored {
                panel.setFrameTopLeftPoint(NSPoint(x: window.frame.maxX - panel.frame.width - 16,
                                                  y: window.frame.maxY - 48))
            }
            panel.setFrameAutosaveName("SimulationControls")
            NotificationCenter.default.addObserver(self, selector: #selector(canvasWillClose), name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(canvasWillMinimize), name: NSWindow.willMiniaturizeNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(canvasDidRestore), name: NSWindow.didDeminiaturizeNotification, object: window)
            installControlsMenu()
        }
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let frame = panel.frame
            panel.setFrameOrigin(NSPoint(x: min(max(frame.minX, visible.minX), visible.maxX - frame.width),
                                         y: min(max(frame.minY, visible.minY), visible.maxY - frame.height)))
        }
        panel.orderFront(nil)
    }

    @objc private func canvasWillClose() {
        dismissFreePlayPreview()
        mouseHeld = false
        rebaseDrag = false
        clearInspectionDrag()
        controlsPanel?.delegate = nil
        controlsPanel?.close()
    }

    @objc private func canvasWillMinimize() {
        freePlayPreview?.playback.setActive(false)
        mouseHeld = false
        rebaseDrag = false
        clearInspectionDrag()
        renderer.resignActive()
        NSCursor.arrow.set()
        restorePanelAfterMinimize = controlsPanel?.isVisible == true
        controlsPanel?.orderOut(nil)
    }

    @objc private func canvasDidRestore() {
        if NSApp.isActive {
            freePlayPreview?.playback.setActive(true)
            renderer.becomeActive()
        }
        if restorePanelAfterMinimize { showControlsPanel() }
        updateCanvasCursor()
    }

    @objc private func resignActive() {
        freePlayPreview?.playback.setActive(false)
        mouseHeld = false
        rebaseDrag = false
        clearInspectionDrag()
        renderer.resignActive()
        NSCursor.arrow.set()
    }

    @objc private func becomeActive() {
        if view.window?.isMiniaturized != true {
            freePlayPreview?.playback.setActive(true)
            renderer.becomeActive()
        }
        updateCanvasCursor()
    }

    private func installControlsMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let viewItem: NSMenuItem
        if let existing = mainMenu.items.first(where: { $0.title == "View" }) {
            viewItem = existing
        } else {
            viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
            viewItem.submenu = NSMenu(title: "View")
            let index = mainMenu.items.firstIndex(where: { $0.title == "Window" }) ?? mainMenu.items.count
            mainMenu.insertItem(viewItem, at: index)
        }
        let item = NSMenuItem(title: "Hide Simulation Controls", action: #selector(toggleControlsPanel(_:)), keyEquivalent: "k")
        item.keyEquivalentModifierMask = [.command, .option]
        item.target = self
        viewItem.submenu?.addItem(item)
        // Storyboard text-editing menus ship Cmd-P (Print) and Cmd-R (Align Right).
        // Reserve the documented simulation equivalents before installing our commands.
        func clearConflicts(_ menu: NSMenu) {
            for item in menu.items {
                if item.keyEquivalentModifierMask == .command,
                   ["p", "r", "1", "2", "3", "4", String(UnicodeScalar(NSRightArrowFunctionKey)!)].contains(item.keyEquivalent) {
                    item.keyEquivalent = ""
                }
                if let submenu = item.submenu { clearConflicts(submenu) }
            }
        }
        clearConflicts(mainMenu)
        let simulationMenu = NSMenu(title: "Simulation")
        let root = NSMenuItem(title: "Simulation", action: nil, keyEquivalent: "")
        root.submenu = simulationMenu; mainMenu.insertItem(root, at: min(2, mainMenu.items.count))
        for (title, action, key) in [("Pause", #selector(togglePause(_:)), "p"), ("Step", #selector(singleStep(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!)), ("Reset fluid", #selector(restart(_:)), "r")] {
            let command = NSMenuItem(title: title, action: action, keyEquivalent: key)
            command.target = self; command.keyEquivalentModifierMask = .command; simulationMenu.addItem(command)
        }
        simulationMenu.addItem(.separator())
        appendModeGroup("2D", modes: SimulationMode.twoDimensionalModes, to: simulationMenu,
                        menuActions: true)
        simulationMenu.addItem(.separator())
        appendModeGroup("3D", modes: [.dyeAdvection3D, .vortexRing3D], to: simulationMenu, menuActions: true)
        self.simulationMenu = simulationMenu
        refreshModeSelection()

    }

    private func makeThreeDSessionFactory() -> Renderer3DSessionFactory {
#if DEBUG
        let argumentPrefix = "--fluid3d-test-failure="
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(argumentPrefix) }),
           let stage = argument.split(separator: "=", maxSplits: 1).last.map(String.init),
           ["allocation", "pipeline", "reset", "tracer-allocation", "depth", "active-depth", "volume-target"].contains(stage) {
            var pendingFailure: String? = stage
            var depthPreparationCount = 0
            func inject(_ requestedStage: String) throws {
                guard pendingFailure == requestedStage else { return }
                pendingFailure = nil
                throw NSError(domain: "FluidDynamicsMetalUITestFailure", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Injected 3D preparation failure"])
            }
            return Renderer3DSessionFactory(
                makeSimulation: { metal in
                    try inject("allocation")
                    return try FluidSimulation3D(metal: metal)
                },
                makeVisualization: { metal in
                    try inject("pipeline")
                    var resources = FieldVisualization3D.SpatialResourceAllocator.production
                    resources.makeDepthAttachment = { device, descriptor in
                        depthPreparationCount += 1
                        do {
                            if depthPreparationCount == 1 { try inject("depth") }
                            if depthPreparationCount > 1 { try inject("active-depth") }
                        } catch {
                            return nil
                        }
                        return device.makeTexture(descriptor: descriptor)
                    }
                    resources.makeVolumeTarget = { device, descriptor in
                        do { try inject("volume-target") } catch { return nil }
                        return device.makeTexture(descriptor: descriptor)
                    }
                    return try FieldVisualization3D(metal: metal, resources: resources)
                },
                makeTracers: { metal in
                    try inject("tracer-allocation")
                    return try TracerSystem3D(metal: metal)
                },
                encodeReset: { simulation, command in
                    try inject("reset")
                    return try simulation.encodeReset(command: command)
                }
            )
        }
#endif
        return Renderer3DSessionFactory()
    }

    private static func identity(for mode: SimulationMode) -> String? {
        selectableModes.first(where: { $0.mode == mode })?.identity
    }

    private static func mode(for item: NSMenuItem?) -> SimulationMode? {
        guard let identity = item?.representedObject as? String else { return nil }
        return selectableModes.first(where: { $0.identity == identity })?.mode
    }

    private static func shortcut(for mode: SimulationMode) -> String {
        switch mode {
        case .freePlay: return "1"
        case .experiment(.advection): return "2"
        case .experiment(.interactingVortices): return "3"
        case .experiment(.dyeStretching): return "4"
        case .dyeAdvection3D, .vortexRing3D: return ""
        }
    }

    private func appendModeGroup(_ title: String, modes: [SimulationMode], to menu: NSMenu,
                                menuActions: Bool) {
        let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        heading.representedObject = "mode-group.\(title)"
        heading.isEnabled = false
        menu.addItem(heading)
        for mode in modes {
            let shortcut = menuActions ? Self.shortcut(for: mode) : ""
            let item = NSMenuItem(title: mode.title,
                                  action: menuActions ? #selector(selectExperimentMenu(_:)) : nil,
                                  keyEquivalent: shortcut)
            item.representedObject = Self.identity(for: mode)
            if menuActions {
                item.target = self
                if !shortcut.isEmpty { item.keyEquivalentModifierMask = [.command] }
            }
            menu.addItem(item)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            guard let identity = item.representedObject as? String else { continue }
            item.image = experimentThumbnails[identity]
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        // A native pop-up mirrors the selected item's image onto its closed
        // button, so keep the artwork on the items only while the menu is open.
        for item in menu.items { item.image = nil }
    }

    @objc private func toggleControlsPanel(_ sender: Any?) {
        if controlsPanel?.isVisible == true {
            controlsPanel?.orderOut(nil)
        } else {
            showControlsPanel()
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if (menuItem.representedObject as? String)?.hasPrefix("mode-group.") == true { return false }
        if menuItem.action == #selector(toggleControlsPanel(_:)) {
            menuItem.title = controlsPanel?.isVisible == true ? "Hide Simulation Controls" : "Show Simulation Controls"
        }
        if menuItem.action == #selector(singleStep(_:)) { return !modeTransitionInProgress && renderer.state.canStep }
        if menuItem.action == #selector(togglePause(_:)) {
            menuItem.title = pauseButton.title
            return !modeTransitionInProgress && !renderer.state.complete
        }
        if menuItem.action == #selector(restart(_:)) { menuItem.title = restartButton.title }
        if menuItem.action == #selector(selectExperimentMenu(_:)) {
            guard let mode = Self.mode(for: menuItem) else { return false }
            menuItem.state = renderer.state.mode == mode ? .on : .off
            return !modeTransitionInProgress && view.window?.isVisible == true
        }
        return view.window?.isVisible == true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    private func installControls() {
        let panel = SimulationControlsPanel(contentRect: NSRect(x: 0, y: 0, width: 248, height: 196),
                                            styleMask: [.titled, .closable, .utilityWindow],
                                            backing: .buffered, defer: false)
        panel.title = "Simulation Controls"
        panel.backgroundColor = .windowBackgroundColor
        panel.identifier = NSUserInterfaceItemIdentifier("simulationControls")
        panel.isFloatingPanel = true
        panel.isMovable = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        hud.translatesAutoresizingMaskIntoConstraints = false
        hudWidth = hud.widthAnchor.constraint(equalToConstant: 248)
        hudHeight = hud.heightAnchor.constraint(equalToConstant: 196)
        NSLayoutConstraint.activate([hudWidth!, hudHeight!])
        panel.contentView = hud
        controlsPanel = panel

        orientationGuide.translatesAutoresizingMaskIntoConstraints = false
        orientationGuide.isHidden = true
        metalView.addSubview(orientationGuide)
        NSLayoutConstraint.activate([
            orientationGuide.leadingAnchor.constraint(equalTo: metalView.leadingAnchor, constant: 16),
            orientationGuide.bottomAnchor.constraint(equalTo: metalView.bottomAnchor, constant: -16),
            orientationGuide.widthAnchor.constraint(equalToConstant: 64),
            orientationGuide.heightAnchor.constraint(equalToConstant: 64),
        ])
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        metalView.addTrackingArea(trackingArea)
        canvasTrackingArea = trackingArea

        func vertical(_ stack: NSStackView) {
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        }
        func button(_ button: NSButton, _ action: Selector, _ id: String) {
            button.target = self; button.action = action; button.bezelStyle = .rounded
            button.setAccessibilityIdentifier(id)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        }
        let experimentMenu = NSMenu(title: "Experiments")
        appendModeGroup("2D", modes: SimulationMode.twoDimensionalModes, to: experimentMenu,
                        menuActions: false)
        experimentMenu.addItem(.separator())
        appendModeGroup("3D", modes: [.dyeAdvection3D, .vortexRing3D], to: experimentMenu, menuActions: false)
        experimentMenu.delegate = self
        experimentSelector.menu = experimentMenu
        experimentSelector.target = self; experimentSelector.action = #selector(selectExperiment(_:))
        experimentSelector.setAccessibilityLabel("Experiments"); experimentSelector.setAccessibilityIdentifier("experimentSelector")
        button(pauseButton, #selector(togglePause(_:)), "transport.pause")
        button(stepButton, #selector(singleStep(_:)), "transport.step")
        button(restartButton, #selector(restart(_:)), "transport.restart")
        // Size Pause for its widest title so Run/Resume/Pause changes never move Step under the
        // pointer (07-17: a second Step click landed on the widened "Resume" and ran the lesson).
        let pauseTitles = ["Run", "Resume", "Pause"]
        let pauseWidth = pauseTitles.map { title -> CGFloat in
            pauseButton.title = title; return pauseButton.fittingSize.width
        }.max() ?? 0
        pauseButton.title = "Pause"
        pauseButton.widthAnchor.constraint(equalToConstant: ceil(pauseWidth)).isActive = true
        primaryTransportRow.orientation = .horizontal
        primaryTransportRow.alignment = .centerY
        primaryTransportRow.spacing = 4
        primaryTransportRow.addArrangedSubview(pauseButton)
        primaryTransportRow.addArrangedSubview(stepButton)
        restartTransportRow.orientation = .horizontal
        restartTransportRow.alignment = .centerY
        restartTransportRow.addArrangedSubview(restartButton)
        transportStack.orientation = .horizontal
        transportStack.alignment = .centerY
        transportStack.spacing = 4
        transportStack.addArrangedSubview(primaryTransportRow)
        transportStack.addArrangedSubview(restartTransportRow)
        stepLabel.setAccessibilityIdentifier("stepCount")
        vertical(pinnedStack)
        equation.setAccessibilityIdentifier("vision.workspace.equation")
        // Keep the counter and equation together above playback.
        let status = NSStackView(views: [stepLabel, equation])
        status.orientation = .horizontal
        status.spacing = 12
        for view in [experimentSelector, status, transportStack] { pinnedStack.addArrangedSubview(view) }
        layers.setAccessibilityIdentifier("vision.workspace.layers")
        layers.translatesAutoresizingMaskIntoConstraints = false
        metalView.addSubview(layers)
        NSLayoutConstraint.activate([layers.leadingAnchor.constraint(equalTo: metalView.leadingAnchor, constant: 16),
                                     layers.topAnchor.constraint(equalTo: metalView.topAnchor, constant: 16)])
        layers.addItem(withTitle: "Experiments & layers")
        for (i, title) in (SimulationMode.twoDimensionalModes.map(\.title) + ["Grid", "Streamline", "Loop"]).enumerated() {
            layers.addItem(withTitle: title)
            layers.lastItem?.tag = i
            layers.lastItem?.target = self
            layers.lastItem?.action = #selector(selectLayer(_:))
        }
        for item in WorkspaceView.allCases {
            let control = NSButton(title: item.title, target: self, action: #selector(selectWorkspaceView(_:)))
            control.tag = item.rawValue; control.setButtonType(.toggle); control.bezelStyle = .rounded; control.controlSize = .small
            control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            control.setAccessibilityIdentifier("vision.view.\(item.identifier)"); control.setAccessibilityLabel(item.title)
            control.toolTip = item.help
            workspaceButtons[item] = control; workspaceRow.addArrangedSubview(control)
        }
        workspaceRow.orientation = .horizontal; workspaceRow.distribution = .fillEqually; workspaceRow.spacing = 2
        workspaceRow.setAccessibilityIdentifier("vision.view")
        hidePanelsButton.target = self; hidePanelsButton.action = #selector(toggleHidePanels(_:))
        hidePanelsButton.setAccessibilityIdentifier("vision.panels.hide")
        pinnedStack.addArrangedSubview(workspaceRow)
        // Live readouts rewrap during playback. Keep the pause-and-pin target stationary.
        let actions = NSStackView(views: [hidePanelsButton, probePinButton])
        actions.orientation = .horizontal
        actions.distribution = .gravityAreas
        pinnedStack.addArrangedSubview(actions)
        workspaceRow.widthAnchor.constraint(equalTo: pinnedStack.widthAnchor).isActive = true
        vertical(bodyStack); vertical(twoDBodyStack); vertical(threeDBodyStack)
        vertical(threeDIntroStack); vertical(threeDLegendStack)
        vertical(fieldGroup); vertical(lessonGroup); vertical(tuningGroup)
        threeDBodyStack.spacing = 16
        threeDIntroStack.spacing = 8
        threeDLegendStack.spacing = 4
        threeDHeading.font = .systemFont(ofSize: 17, weight: .semibold)
        threeDHeading.setAccessibilityIdentifier("lesson3d.heading")
        threeDHeading.setAccessibilityLabel("3D Dye Advection")
        threeDSlice.font = .systemFont(ofSize: 11, weight: .regular)
        threeDSlice.setAccessibilityIdentifier("lesson3d.slice")
        threeDSlice.setAccessibilityLabel("XY slice, Z depth 50 percent")
        threeDConcentration.font = .systemFont(ofSize: 11, weight: .semibold)
        threeDConcentration.setAccessibilityIdentifier("lesson3d.concentration")
        threeDConcentration.setAccessibilityLabel("Dye concentration")
        threeDLegend.font = .systemFont(ofSize: 11, weight: .regular)
        threeDLegend.setAccessibilityIdentifier("lesson3d.legend")
        threeDLegend.setAccessibilityLabel("Dye concentration, less dye to more dye, square-root brightness scale")
        threeDNote.font = .systemFont(ofSize: 13, weight: .regular)
        threeDNote.setAccessibilityIdentifier("lesson3d.note")
        threeDNote.setAccessibilityLabel(threeDNote.stringValue)
        threeDNote.usesSingleLineMode = false
        threeDNote.maximumNumberOfLines = 0
        threeDNote.lineBreakMode = .byWordWrapping
        let noteParagraph = NSMutableParagraphStyle()
        noteParagraph.lineHeightMultiple = 1.5
        threeDNote.attributedStringValue = NSAttributedString(
            string: threeDNote.stringValue,
            attributes: [
                .font: threeDNote.font!,
                .paragraphStyle: noteParagraph,
                .foregroundColor: NSColor.labelColor,
            ]
        )
        threeDIntroStack.addArrangedSubview(threeDHeading)
        threeDIntroStack.addArrangedSubview(threeDSlice)
        threeDLegendStack.addArrangedSubview(threeDConcentration)
        threeDLegendStack.addArrangedSubview(threeDColourLegend)
        threeDLegendStack.addArrangedSubview(threeDLegend)
        configureInspectionControls()
        threeDBodyStack.addArrangedSubview(threeDIntroStack)
        threeDBodyStack.addArrangedSubview(threeDLegendStack)
        threeDBodyStack.addArrangedSubview(inspectionSliceStack)
        threeDBodyStack.addArrangedSubview(inspectionTracerStack)
        threeDBodyStack.addArrangedSubview(inspectionCameraStack)
        threeDBodyStack.addArrangedSubview(inspectionViewStack)
        threeDBodyStack.addArrangedSubview(threeDNote)
        ringNote.setAccessibilityIdentifier("vision.ring.note")
        ringNote.setAccessibilityLabel(ringNote.stringValue)
        ringNote.isHidden = true
        threeDBodyStack.addArrangedSubview(ringNote)
        ringNote.widthAnchor.constraint(equalTo: threeDBodyStack.widthAnchor).isActive = true
        colourLegend.setAccessibilityElement(false)
        threeDColourLegend.setAccessibilityElement(false)
        question.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        question.setAccessibilityIdentifier("lesson.question")
        let noticeHeading = NSTextField(labelWithString: "What to notice")
        noticeHeading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        adjustmentSelector.target = self; adjustmentSelector.action = #selector(changeAdjustment(_:))
        adjustmentSelector.setAccessibilityIdentifier("experimentAdjustment")
        for view in [question, noticeHeading, notice, adjustmentLabel, adjustmentSelector, NSTextField(wrappingLabelWithString: LearningCopy.adjustment)] { lessonGroup.addArrangedSubview(view) }
        twoDBodyStack.addArrangedSubview(lessonGroup)
        twoDBodyStack.addArrangedSubview(NSTextField(labelWithString: "View"))
        for field in DisplayField.allCases {
            let item = NSButton(title: field.title, target: self, action: #selector(selectField(_:)))
            item.tag = field.rawValue; item.setButtonType(.toggle); item.bezelStyle = .rounded
            item.setAccessibilityIdentifier("field.\(field.rawValue)"); fieldButtons[field] = item
        }
        for fields in [[DisplayField.density, .pressure], [.velocity, .vorticity]] {
            let row = NSStackView(views: fields.compactMap { fieldButtons[$0] }); row.distribution = .fillEqually
            fieldGroup.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: fieldGroup.widthAnchor).isActive = true
        }
        twoDBodyStack.addArrangedSubview(fieldGroup); twoDBodyStack.addArrangedSubview(explanation); twoDBodyStack.addArrangedSubview(colourLegend); twoDBodyStack.addArrangedSubview(legend)
        colourLegend.heightAnchor.constraint(equalToConstant: 12).isActive = true
        threeDColourLegend.heightAnchor.constraint(equalToConstant: 12).isActive = true
        legend.setAccessibilityIdentifier("fieldLegend")
        installProbeControls(button: button, vertical: vertical)
        twoDBodyStack.addArrangedSubview(probeGroup)
        labPanel.perform = { [weak self] action in
            guard let self, !self.modeTransitionInProgress else { return }
            self.dismissFreePlayPreview()
            self.renderer.perform(action)
            self.refreshLabPanel()
            self.updateCanvasCursor()
        }
        twoDBodyStack.addArrangedSubview(labPanel)
        for (index, title) in ["Velocity arrows", "Particles", "Trails"].enumerated() {
            let item = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeOverlay(_:)))
            item.tag = index; item.setAccessibilityIdentifier("overlay.\(index)"); overlayButtons.append(item); twoDBodyStack.addArrangedSubview(item)
        }
        twoDBodyStack.addArrangedSubview(NSTextField(wrappingLabelWithString: LearningCopy.trails))
        startingOutlineButton.target = self
        startingOutlineButton.action = #selector(changeStartingOutline(_:))
        startingOutlineButton.setAccessibilityIdentifier("overlay.startingOutline")
        twoDBodyStack.addArrangedSubview(startingOutlineButton)
        button(tuningButton, #selector(toggleTuning(_:)), "tuning.toggle")
        twoDBodyStack.addArrangedSubview(tuningButton)
        for control in TuningControl.allCases {
            let label = NSTextField(labelWithString: control.title), value = NSTextField(labelWithString: "")
            value.alignment = .right; tuningValues[control] = value
            let heading = NSStackView(views: [label, value]); heading.distribution = .fill
            let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(changeTuning(_:)))
            slider.isContinuous = true; slider.tag = control.rawValue
            slider.setAccessibilityLabel(control.title); slider.setAccessibilityIdentifier("tuning.\(control.identifier)")
            tuningSliders[control] = slider
            let row = NSStackView(views: [heading, slider]); vertical(row)
            tuningGroup.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: tuningGroup.widthAnchor).isActive = true
            slider.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
        tuningGroup.addArrangedSubview(NSTextField(wrappingLabelWithString: LearningCopy.fading))
        tuningGroup.isHidden = true; twoDBodyStack.addArrangedSubview(tuningGroup)
        button(aboutButton, #selector(toggleAbout(_:)), "about.toggle")
        aboutText.isHidden = true; twoDBodyStack.addArrangedSubview(aboutButton); twoDBodyStack.addArrangedSubview(aboutText)
        bodyStack.addArrangedSubview(twoDBodyStack)
        bodyStack.addArrangedSubview(threeDBodyStack)
        for stack in [pinnedStack, bodyStack, twoDBodyStack, threeDBodyStack,
                      threeDIntroStack, threeDLegendStack, inspectionSliceStack,
                      inspectionTracerStack, inspectionCameraStack] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            for child in stack.arrangedSubviews where child !== inspectionShowTracersButton {
                child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        for child in lessonGroup.arrangedSubviews { child.widthAnchor.constraint(equalTo: lessonGroup.widthAnchor).isActive = true }
        controlsScroll.drawsBackground = false; controlsScroll.hasVerticalScroller = true; controlsScroll.autohidesScrollers = true
        controlsScroll.translatesAutoresizingMaskIntoConstraints = false; controlsScroll.documentView = bodyStack
        hud.addSubview(pinnedStack); hud.addSubview(controlsScroll)
        NSLayoutConstraint.activate([
            pinnedStack.leadingAnchor.constraint(equalTo: hud.leadingAnchor, constant: 16),
            pinnedStack.trailingAnchor.constraint(equalTo: hud.trailingAnchor, constant: -16),
            pinnedStack.topAnchor.constraint(equalTo: hud.topAnchor, constant: 12),
            controlsScroll.leadingAnchor.constraint(equalTo: hud.leadingAnchor, constant: 16),
            controlsScroll.trailingAnchor.constraint(equalTo: hud.trailingAnchor, constant: -16),
            controlsScroll.topAnchor.constraint(equalTo: pinnedStack.bottomAnchor, constant: 12),
            controlsScroll.bottomAnchor.constraint(equalTo: hud.bottomAnchor, constant: -12),
            bodyStack.widthAnchor.constraint(equalTo: controlsScroll.contentView.widthAnchor)
        ])
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAppearance), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reduceMotionChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateAppearance()
        refreshControls()
    }

    private func fieldTitle(_ field: DisplayField) -> String { field.title }

    // MARK: Fluid Lab probe

    private func installProbeControls(button: (NSButton, Selector, String) -> Void, vertical: (NSStackView) -> Void) {
        for stack in [probeGroup, probeToolsGroup, probeLessonGroup] { vertical(stack) }
        probeInspectButton.target = self; probeInspectButton.action = #selector(toggleProbe(_:))
        probeInspectButton.setAccessibilityIdentifier("lab.probe.inspect")
        probeInspectButton.setAccessibilityHelp(ProbeLessonCopy.inspectHelp)
        let heading = NSTextField(labelWithString: "Speed and spin")
        heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        let ids: [(NSTextField, String)] = [(probePrompt, "lab.probe.prompt"), (probeReadout, "lab.probe.readout"),
            (probePinned, "lab.probe.pinned"), (probeComparison, "lab.probe.comparison"),
            (probeCalculation, "lab.probe.calculationText"), (probeRetryFeedback, "lab.probe.retryFeedback"),
            (probeScaleSummary, "lab.scale.summary"), (probeWheelNote, "lab.probe.wheelNote")]
        for (field, id) in ids {
            field.setAccessibilityIdentifier(id)
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.isSelectable = true
        }
        probePrompt.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button(probePredictCoreButton, #selector(predictProbeCore(_:)), "lab.probe.predictCore")
        button(probePredictRimButton, #selector(predictProbeRim(_:)), "lab.probe.predictRim")
        button(probeCoreButton, #selector(jumpProbeCore(_:)), "lab.probe.core")
        button(probeRimButton, #selector(jumpProbeRim(_:)), "lab.probe.rim")
        button(probePinButton, #selector(pinProbe(_:)), "lab.probe.pin")
        button(probeAdvanceButton, #selector(advanceProbe(_:)), "lab.probe.advance")
        button(probePredictClockwiseButton, #selector(predictClockwise(_:)), "lab.probe.predictClockwise")
        button(probePredictAnticlockwiseButton, #selector(predictAnticlockwise(_:)), "lab.probe.predictAnticlockwise")
        probeCoreButton.setAccessibilityLabel("Jump to vortex core")
        probeRimButton.setAccessibilityLabel("Jump to vortex rim")
        probePinButton.setAccessibilityHelp("Pause and save the current reading as A")
        probeVortexControl.target = self; probeVortexControl.action = #selector(changeProbeVortex(_:))
        probeVortexControl.selectedSegment = 0
        probeVortexControl.setAccessibilityIdentifier("lab.probe.vortex")
        probeVortexControl.setAccessibilityLabel("Vortex for Core and Rim")
        for (checkbox, action, id) in [(probeCalculationButton, #selector(toggleProbeCalculation(_:)), "lab.probe.calculation"),
                                       (probeSpeedLockButton, #selector(toggleSpeedLock(_:)), "lab.scale.speed"),
                                       (probeCurlLockButton, #selector(toggleCurlLock(_:)), "lab.scale.curl")] {
            checkbox.target = self; checkbox.action = action; checkbox.setAccessibilityIdentifier(id)
        }
        for (row, views) in [(probePredictionRow, [probePredictCoreButton, probePredictRimButton]),
                             (probeJumpRow, [probeCoreButton, probeRimButton]),
                             (probeRetryRow, [probePredictClockwiseButton, probePredictAnticlockwiseButton])] {
            row.orientation = .horizontal; row.spacing = 4; row.alignment = .centerY
            views.forEach(row.addArrangedSubview)
        }
        for view in [probePredictionRow, probeVortexControl, probeJumpRow] { probeLessonGroup.addArrangedSubview(view) }
        for view in [probePrompt, probeLessonGroup, probeReadout, probePinned, probeComparison, probeAdvanceButton,
                     probeCalculationButton, probeCalculation, probeRetryRow, probeRetryFeedback,
                     probeSpeedLockButton, probeCurlLockButton, probeScaleSummary, probeWheelNote] {
            probeToolsGroup.addArrangedSubview(view)
        }
        for view in [heading, probeInspectButton, probeToolsGroup] { probeGroup.addArrangedSubview(view) }
        for stack in [probeGroup, probeToolsGroup, probeLessonGroup] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            for child in stack.arrangedSubviews where child is NSTextField || child is NSStackView || child === probeVortexControl {
                child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }

    @objc private func selectLayer(_ item: NSMenuItem) {
        let modes = SimulationMode.twoDimensionalModes
        if modes.indices.contains(item.tag) { changeMode(modes[item.tag]); return }
        let state = renderer.state
        switch item.tag - modes.count {
        case 0: renderer.setGridShown(!state.showsGrid)
        case 1: renderer.setStreamlineShown(!state.paths.showsStreamline)
        default: renderer.setLoopShown(!state.showsLoop)
        }
        refreshLabPanel()
    }

    private func refreshWideControls() {
        let state = renderer.state
        let text = LabPanelModel.wideEquation(state, width: metalView.bounds.width)
        layers.isHidden = text == nil
        equation.isHidden = text == nil
        equation.stringValue = text ?? ""
        let checks = SimulationMode.twoDimensionalModes.map { $0 == state.mode } +
            [state.showsGrid, state.paths.showsStreamline, state.showsLoop]
        for (item, on) in zip(layers.itemArray.dropFirst(), checks) { item.state = on ? .on : .off }
    }

    private func refreshLabPanel() {
        refreshWideControls()
        let state = renderer.state
        colourLegend.isHidden = state.quantitativeDisplay || state.displaysInks || state.prescribed.shows
        for button in fieldButtons.values { button.isEnabled = !state.prescribed.shows }
        for button in overlayButtons { button.isHidden = state.prescribed.shows }
        tuningButton.isHidden = state.mode != .freePlay || state.prescribed.shows
        tuningGroup.isHidden = tuningButton.isHidden || !isTuningExpanded
        legend.stringValue = state.displayLegend
        explanation.stringValue = state.prescribed.shows ? "Prescribed velocity — no momentum solve" : state.quantitativeDisplay && state.science.anatomy ? "Okubo–Weiss W · 1/step²" : state.field.explanation
        let model = LabPanelModel(state: renderer.state)
        if labPanel.apply(model) { updateControlLayout() }
        labPanel.isHidden = model.sections.isEmpty || renderer.state.mode.is3D
    }

    private func labPointer(_ phase: Renderer.LabPointerPhase, _ event: NSEvent) -> Bool {
        let point = metalView.convert(event.locationInWindow, from: nil)
        return renderer.labPointer(phase, atPointYDown: CGPoint(x: point.x, y: metalView.bounds.height - point.y), in: metalView)
    }

    private func refreshProbeControls() {
        let model = ProbePanelModel(state: renderer.state)
        probePinButton.isHidden = !model.showsTools || renderer.state.panelsHidden
        guard model != displayedProbeModel else { return }
        let visibilityChanged = displayedProbeModel.map {
            $0.offersInspect != model.offersInspect || $0.showsTools != model.showsTools
                || $0.showsLessonTools != model.showsLessonTools || $0.showsPrediction != model.showsPrediction
                || $0.showsRetry != model.showsRetry || $0.showsCalculation != model.showsCalculation
        } ?? true
        displayedProbeModel = model
        probeGroup.isHidden = !model.offersInspect || renderer.state.mode.is3D
        probeInspectButton.state = model.showsTools ? .on : .off
        probeToolsGroup.isHidden = !model.showsTools
        probeLessonGroup.isHidden = !model.showsLessonTools
        probePredictionRow.isHidden = !model.showsPrediction
        probePrompt.stringValue = model.prompt
        probeVortexControl.selectedSegment = renderer.state.lab.vortex.rawValue
        probePinButton.isEnabled = model.canPin
        probeReadout.stringValue = model.readout
        probeReadout.setAccessibilityLabel(model.readout)
        probePinned.stringValue = model.pinnedReadout
        probeComparison.stringValue = model.comparison
        probeAdvanceButton.title = model.advanceTitle
        probeAdvanceButton.isHidden = !model.showsLessonTools || model.showsRetry
        probeAdvanceButton.isEnabled = model.canAdvance
        probeCalculationButton.state = model.showsCalculation ? .on : .off
        probeCalculation.isHidden = !model.showsCalculation
        probeCalculation.stringValue = model.calculation
        probeRetryRow.isHidden = !model.showsRetry
        probeRetryFeedback.isHidden = !model.showsRetry
        probeRetryFeedback.stringValue = model.retryFeedback
        probeSpeedLockButton.state = model.speedLocked ? .on : .off
        probeCurlLockButton.state = model.curlLocked ? .on : .off
        probeSpeedLockButton.isEnabled = model.canLockScales || model.speedLocked
        probeCurlLockButton.isEnabled = model.canLockScales || model.curlLocked
        probeScaleSummary.stringValue = model.scaleSummary
        if visibilityChanged { updateControlLayout() }
        updateCanvasCursor()
    }

    @objc private func toggleProbe(_ sender: NSButton) {
        guard !modeTransitionInProgress else { return }
        dismissFreePlayPreview()
        mouseHeld = false; rebaseDrag = false; probeDragActive = false; labPointerActive = false
        renderer.clearInput()
        renderer.setInspecting(sender.state == .on)
        refreshControls()
    }
    @objc private func predictProbeCore(_ sender: Any?) { renderer.predictProbe(.core) }
    @objc private func predictProbeRim(_ sender: Any?) { renderer.predictProbe(.rim) }
    @objc private func jumpProbeCore(_ sender: Any?) { renderer.jumpProbe(to: .core) }
    @objc private func jumpProbeRim(_ sender: Any?) { renderer.jumpProbe(to: .rim) }
    @objc private func pinProbe(_ sender: Any?) { renderer.pinProbe(); refreshTransport() }
    @objc private func advanceProbe(_ sender: Any?) { renderer.advanceProbeStage() }
    @objc private func toggleProbeCalculation(_ sender: NSButton) { renderer.setProbeCalculation(sender.state == .on) }
    @objc private func predictClockwise(_ sender: Any?) { renderer.predictRotation(.clockwise) }
    @objc private func predictAnticlockwise(_ sender: Any?) { renderer.predictRotation(.anticlockwise) }
    @objc private func toggleSpeedLock(_ sender: NSButton) { renderer.setScaleLock(.speed, locked: sender.state == .on) }
    @objc private func toggleCurlLock(_ sender: NSButton) { renderer.setScaleLock(.curl, locked: sender.state == .on) }
    @objc private func changeProbeVortex(_ sender: NSSegmentedControl) {
        guard let vortex = ProbeVortex(rawValue: sender.selectedSegment) else { return }
        renderer.setProbeVortex(vortex)
    }
    private func selectProbe(atWindowLocation location: NSPoint) {
        let point = metalView.convert(location, from: nil)
        guard metalView.bounds.contains(point) else { return }
        renderer.selectProbe(atPointYDown: CGPoint(x: point.x, y: metalView.bounds.height - point.y), in: metalView)
    }

    private func configureInspectionControls() {
        inspectionSliceStack.orientation = .vertical
        inspectionSliceStack.alignment = .leading
        inspectionSliceStack.spacing = 8
        inspectionTracerStack.orientation = .vertical
        inspectionTracerStack.alignment = .leading
        inspectionTracerStack.spacing = 8
        inspectionShowTracersButton.target = self
        inspectionShowTracersButton.action = #selector(toggleInspectionTracers(_:))
        inspectionCameraStack.orientation = .vertical
        inspectionCameraStack.alignment = .leading
        inspectionCameraStack.spacing = 8

        let sliceHeading = NSTextField(labelWithString: "Slice")
        sliceHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        let cameraHeading = NSTextField(labelWithString: "Camera")
        cameraHeading.font = .systemFont(ofSize: 13, weight: .semibold)

        let planeLabel = NSTextField(labelWithString: "Plane")
        planeLabel.setAccessibilityLabel("Plane")
        planeLabel.setContentHuggingPriority(.required, for: .horizontal)
        inspectionPlaneControl.setAccessibilityLabel("Plane")
        inspectionPlaneControl.setAccessibilityIdentifier("inspection3d.plane")
        inspectionPlaneControl.target = self
        inspectionPlaneControl.action = #selector(changeInspectionPlane(_:))
        for plane in InspectionPlane3D.allCases {
            inspectionPlaneControl.setSelected(plane == .xy, forSegment: plane.rawValue)
        }
        inspectionPlaneControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        inspectionPlaneControl.setAccessibilityValue("XY")
        let planeRow = NSStackView(views: [planeLabel, inspectionPlaneControl])
        planeRow.orientation = .horizontal
        planeRow.alignment = .centerY
        planeRow.distribution = .fill
        planeRow.spacing = 8

        let depthLabel = NSTextField(labelWithString: "Depth")
        inspectionDepthSlider.minValue = 0
        inspectionDepthSlider.maxValue = 100
        inspectionDepthSlider.doubleValue = 50
        inspectionDepthSlider.keyboardIncrement = 1
        inspectionDepthSlider.isContinuous = true
        inspectionDepthSlider.tag = InspectionSliderKind.depth.rawValue
        inspectionDepthSlider.target = self
        inspectionDepthSlider.action = #selector(changeInspectionSlider(_:))
        inspectionDepthSlider.setAccessibilityLabel("Z depth")
        inspectionDepthSlider.setAccessibilityIdentifier("inspection3d.depth")
        inspectionDepthSlider.setAccessibilityHelp("Move the XY slice along Z. Centre Slice returns the depth to 50%.")
        inspectionDepthSlider.setAccessibilityValue("50%")
        inspectionDepthValue.alignment = .right
        inspectionDepthValue.setAccessibilityIdentifier("inspection3d.depthValue")
        inspectionDepthValue.setAccessibilityLabel("Z depth: 50%")
        let depthRow = inspectionSliderRow(label: depthLabel, value: inspectionDepthValue,
                                           slider: inspectionDepthSlider)

        configureInspectionButton(inspectionCentreSliceButton, action: #selector(centreInspectionSlice(_:)),
                                  identifier: "inspection3d.centreSlice")
        inspectionCentreSliceButton.setAccessibilityHelp(
            "Set the current slice depth to 50% without changing its plane or the camera."
        )
        inspectionSliceStack.addArrangedSubview(sliceHeading)
        inspectionSliceStack.addArrangedSubview(planeRow)
        inspectionSliceStack.addArrangedSubview(depthRow)
        inspectionSliceStack.addArrangedSubview(inspectionCentreSliceButton)

        inspectionShowTracersButton.setAccessibilityLabel("Show Tracers")
        inspectionShowTracersButton.setAccessibilityIdentifier("inspection3d.showTracers")
        inspectionShowTracersButton.setAccessibilityHelp(
            "Show or hide passive markers. Hidden markers keep moving with simulation steps."
        )
        inspectionTracerHelp.font = .systemFont(ofSize: 11, weight: .regular)
        inspectionTracerHelp.setAccessibilityIdentifier("inspection3d.tracerHelp")
        inspectionTracerHelp.setAccessibilityLabel(inspectionTracerHelp.stringValue)
        inspectionTracerStack.addArrangedSubview(inspectionShowTracersButton)
        inspectionTracerStack.addArrangedSubview(inspectionTracerHelp)

        let orbitLabel = NSTextField(labelWithString: "Horizontal Orbit")
        inspectionOrbitSlider.minValue = -180
        inspectionOrbitSlider.maxValue = 180
        inspectionOrbitSlider.doubleValue = 25
        inspectionOrbitSlider.keyboardIncrement = 5
        inspectionOrbitSlider.isContinuous = true
        inspectionOrbitSlider.tag = InspectionSliderKind.orbit.rawValue
        inspectionOrbitSlider.target = self
        inspectionOrbitSlider.action = #selector(changeInspectionSlider(_:))
        inspectionOrbitSlider.setAccessibilityLabel("Horizontal Orbit")
        inspectionOrbitSlider.setAccessibilityIdentifier("inspection3d.orbit")
        inspectionOrbitValue.alignment = .right
        inspectionOrbitValue.setAccessibilityIdentifier("inspection3d.orbitValue")
        let orbitRow = inspectionSliderRow(label: orbitLabel, value: inspectionOrbitValue,
                                           slider: inspectionOrbitSlider)

        let elevationLabel = NSTextField(labelWithString: "Elevation")
        inspectionElevationSlider.minValue = -75
        inspectionElevationSlider.maxValue = 75
        inspectionElevationSlider.doubleValue = 18
        inspectionElevationSlider.keyboardIncrement = 3
        inspectionElevationSlider.isContinuous = true
        inspectionElevationSlider.tag = InspectionSliderKind.elevation.rawValue
        inspectionElevationSlider.target = self
        inspectionElevationSlider.action = #selector(changeInspectionSlider(_:))
        inspectionElevationSlider.setAccessibilityLabel("Elevation")
        inspectionElevationSlider.setAccessibilityIdentifier("inspection3d.elevation")
        inspectionElevationValue.alignment = .right
        inspectionElevationValue.setAccessibilityIdentifier("inspection3d.elevationValue")
        let elevationRow = inspectionSliderRow(label: elevationLabel, value: inspectionElevationValue,
                                               slider: inspectionElevationSlider)

        let zoomLabel = NSTextField(labelWithString: "Zoom")
        inspectionZoomSlider.minValue = 50
        inspectionZoomSlider.maxValue = 150
        inspectionZoomSlider.doubleValue = 100
        inspectionZoomSlider.keyboardIncrement = 5
        inspectionZoomSlider.isContinuous = true
        inspectionZoomSlider.tag = InspectionSliderKind.zoom.rawValue
        inspectionZoomSlider.target = self
        inspectionZoomSlider.action = #selector(changeInspectionSlider(_:))
        inspectionZoomSlider.setAccessibilityLabel("Zoom")
        inspectionZoomSlider.setAccessibilityIdentifier("inspection3d.zoom")
        inspectionZoomValue.alignment = .right
        inspectionZoomValue.setAccessibilityIdentifier("inspection3d.zoomValue")
        let zoomRow = inspectionSliderRow(label: zoomLabel, value: inspectionZoomValue,
                                          slider: inspectionZoomSlider)

        configureInspectionButton(inspectionResetCameraButton, action: #selector(resetInspectionCamera(_:)),
                                  identifier: "inspection3d.resetCamera")
        inspectionResetCameraButton.setAccessibilityHelp(
            "Restore the starting camera view without changing the slice or experiment."
        )
        let gestureHelp = NSTextField(wrappingLabelWithString:
            "Drag the canvas to orbit. Scroll to zoom. You can also use the camera sliders."
        )
        gestureHelp.font = .systemFont(ofSize: 11, weight: .regular)
        gestureHelp.setAccessibilityLabel(gestureHelp.stringValue)

        inspectionCameraStack.addArrangedSubview(cameraHeading)
        inspectionCameraStack.addArrangedSubview(orbitRow)
        inspectionCameraStack.addArrangedSubview(elevationRow)
        inspectionCameraStack.addArrangedSubview(zoomRow)
        inspectionCameraStack.addArrangedSubview(inspectionResetCameraButton)
        inspectionCameraStack.addArrangedSubview(gestureHelp)

        inspectionPlaneControl.nextKeyView = inspectionDepthSlider
        inspectionDepthSlider.nextKeyView = inspectionCentreSliceButton
        inspectionCentreSliceButton.nextKeyView = inspectionShowTracersButton
        inspectionShowTracersButton.nextKeyView = inspectionOrbitSlider
        configureVolumeControls()
        inspectionOrbitSlider.nextKeyView = inspectionElevationSlider
        inspectionElevationSlider.nextKeyView = inspectionZoomSlider
        inspectionZoomSlider.nextKeyView = inspectionResetCameraButton
        inspectionResetCameraButton.nextKeyView = volumeDisplayControl
    }

    private func configureVolumeControls() {
        inspectionViewStack.orientation = .vertical
        inspectionViewStack.alignment = .leading
        inspectionViewStack.spacing = 8
        let heading = NSTextField(labelWithString: "View")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)

        volumeDisplayControl.target = self
        volumeDisplayControl.action = #selector(changeVolumeDisplay(_:))
        volumeDisplayControl.setSelected(true, forSegment: InspectionDisplay3D.slice.rawValue)
        volumeDisplayControl.setAccessibilityLabel("View")
        volumeDisplayControl.setAccessibilityIdentifier("lab.volume.display")
        volumeDisplayControl.setAccessibilityValue("Slice")
        volumeDisplayControl.setAccessibilityHelp(
            "Slice shows dye on one plane. Volume adds up dye along each line of sight. "
                + "Combined shows the opaque slice with the dye in front of it."
        )

        volumeClipPopUp.target = self
        volumeClipPopUp.action = #selector(changeVolumeClip(_:))
        volumeClipPopUp.addItems(withTitles: ["No Clip", "Keep Z ≥ 50%", "Keep Z ≤ 50%"])
        volumeClipPopUp.setAccessibilityLabel("Clip")
        volumeClipPopUp.setAccessibilityIdentifier("lab.volume.clip")
        volumeClipPopUp.setAccessibilityHelp("Hide the volume dye on one side of the selected slice plane.")
        let clipLabel = NSTextField(labelWithString: "Clip")
        clipLabel.setContentHuggingPriority(.required, for: .horizontal)
        let clipRow = NSStackView(views: [clipLabel, volumeClipPopUp])
        clipRow.orientation = .horizontal
        clipRow.alignment = .centerY
        clipRow.spacing = 8

        volumeTubesButton.target = self
        volumeTubesButton.action = #selector(toggleVolumeTubes(_:))
        volumeTubesButton.setAccessibilityLabel("Show Streamtubes")
        volumeTubesButton.setAccessibilityIdentifier("lab.volume.tubes")
        volumeTubesButton.setAccessibilityHelp(
            "Show 32 green tubes that follow the flow at this step, starting on the selected slice."
        )
        volumeViewHelp.font = .systemFont(ofSize: 11, weight: .regular)
        volumeViewHelp.setAccessibilityIdentifier("lab.volume.help")
        let shading = NSStackView(views: [curlSurfaceButton, dyeLightButton])
        shading.spacing = 8
        curlSurfaceButton.setAccessibilityIdentifier("vision.surface.show")
        dyeLightButton.setAccessibilityIdentifier("vision.surface.light")
        curlLevels.setAccessibilityIdentifier("vision.surface.threshold")
        curlLevels.setAccessibilityLabel("Locked curl magnitude per simulation-time unit")
        curlLegend.setAccessibilityIdentifier("vision.surface.legend")
        curlLegend.font = .preferredFont(forTextStyle: .caption1)
        for control in [curlSurfaceButton, dyeLightButton, curlLevels] as [NSControl] {
            control.target = self
            control.action = #selector(changeVolumeShading(_:))
        }

        volumeQuestion.font = .systemFont(ofSize: 13, weight: .regular)
        volumeQuestion.setAccessibilityIdentifier("lab.volume.question")
        volumeQuestion.setAccessibilityLabel(volumeQuestion.stringValue)
        for (button, identifier) in [(volumePredictGone, "lab.volume.predictGone"), (volumePredictMoved, "lab.volume.predictMoved")] {
            button.target = self
            button.action = #selector(chooseVolumePrediction(_:))
            button.setAccessibilityLabel(button.title)
            button.setAccessibilityIdentifier(identifier)
        }
        configureInspectionButton(volumeCompareButton, action: #selector(compareWithVolume(_:)),
                                  identifier: "lab.volume.compare")
        volumeCompareButton.setAccessibilityHelp("Switch to the Volume view without taking a step.")
        volumeExplanation.font = .systemFont(ofSize: 11, weight: .regular)
        volumeExplanation.setAccessibilityIdentifier("lab.volume.explanation")
        volumeExplanation.isHidden = true

        for view in [heading, volumeDisplayControl, clipRow, volumeTubesButton, shading, curlLevels, curlLegend, volumeViewHelp,
                     volumeQuestion, volumePredictGone, volumePredictMoved, volumeCompareButton, volumeExplanation] as [NSView] {
            inspectionViewStack.addArrangedSubview(view)
        }
        for wrapped in [volumeViewHelp, volumeQuestion, volumeExplanation, curlLegend] {
            wrapped.widthAnchor.constraint(equalTo: inspectionViewStack.widthAnchor).isActive = true
        }

        volumeDisplayControl.nextKeyView = volumeClipPopUp
        volumeClipPopUp.nextKeyView = volumeTubesButton
        volumeTubesButton.nextKeyView = curlSurfaceButton
        curlSurfaceButton.nextKeyView = dyeLightButton
        dyeLightButton.nextKeyView = curlLevels
        curlLevels.nextKeyView = volumePredictGone
        volumePredictGone.nextKeyView = volumePredictMoved
        volumePredictMoved.nextKeyView = volumeCompareButton
        volumeCompareButton.nextKeyView = experimentSelector
    }

    private static let thresholds: [Float] = [0.5, 1, 2, 4]

    @objc private func changeVolumeShading(_ sender: NSControl) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D else { return }
        var inspection = renderer.state.inspection3D
        inspection.showCurlSurface = curlSurfaceButton.state == .on
        inspection.lightDye = dyeLightButton.state == .on
        if Self.thresholds.indices.contains(curlLevels.selectedSegment) {
            inspection.curlThreshold = Self.thresholds[curlLevels.selectedSegment]
        }
        renderer.setInspection3D(inspection)
        refreshVolumeControls(renderer.state.inspection3D)
    }

    @objc private func changeVolumeDisplay(_ sender: NSSegmentedControl) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D,
              let display = InspectionDisplay3D(rawValue: sender.selectedSegment) else { return }
        var inspection = renderer.state.inspection3D
        inspection.display = display
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func changeVolumeClip(_ sender: NSPopUpButton) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D,
              let clip = VolumeClip3D(rawValue: sender.indexOfSelectedItem) else { return }
        var inspection = renderer.state.inspection3D
        inspection.clip = clip
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func toggleVolumeTubes(_ sender: NSButton) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D else { return }
        var inspection = renderer.state.inspection3D
        inspection.showStreamtubes = sender.state == .on
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func chooseVolumePrediction(_ sender: NSButton) {
        volumePrediction = sender === volumePredictGone ? .gone : .moved
        refreshVolumeQuestion()
    }

    /// Shows the volume without stepping, so the same instant can be compared.
    @objc private func compareWithVolume(_ sender: Any?) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D else { return }
        var inspection = renderer.state.inspection3D
        inspection.display = .volume
        renderer.setInspection3D(inspection)
        volumeCompared = true
        refreshInspectionControls()
        refreshVolumeQuestion()
    }

    private func refreshVolumeQuestion() {
        volumePredictGone.state = volumePrediction == .gone ? .on : .off
        volumePredictMoved.state = volumePrediction == .moved ? .on : .off
        guard volumeCompared else {
            volumeExplanation.isHidden = true
            return
        }
        let verdict: String
        switch volumePrediction {
        case .moved: verdict = "Your prediction holds: the dye is still in the cube. "
        case .gone: verdict = "The dye has not disappeared: it is still in the cube. "
        case nil: verdict = ""
        }
        volumeExplanation.stringValue = verdict
            + "The slice shows dye concentration on one plane only. The Volume view adds up dye along every line "
            + "of sight, so dye that left the plane still shows. Its brightness is accumulated opacity: a stretch of "
            + "length Δs at concentration c blocks 1 − e^(−κcΔs) of what lies behind it, with κ = 10. For example, "
            + "c = 0.2 across a quarter of the cube blocks 1 − e^(−0.5) ≈ 39%."
        volumeExplanation.setAccessibilityLabel(volumeExplanation.stringValue)
        volumeExplanation.isHidden = false
    }

    private func refreshVolumeControls(_ inspection: InspectionState3D) {
        let (_, axis) = Self.sliceLabels(for: inspection.plane)
        let percentage = Int((inspection.depth * 100).rounded())
        volumeDisplayControl.setSelected(true, forSegment: inspection.display.rawValue)
        let displayName = ["Slice", "Volume", "Combined"][inspection.display.rawValue]
        volumeDisplayControl.setAccessibilityValue(displayName)
        volumeClipPopUp.item(at: 1)?.title = "Keep \(axis) ≥ \(percentage)%"
        volumeClipPopUp.item(at: 2)?.title = "Keep \(axis) ≤ \(percentage)%"
        volumeClipPopUp.selectItem(at: inspection.clip.rawValue)
        volumeClipPopUp.isEnabled = inspection.display != .slice
        volumeTubesButton.state = inspection.showStreamtubes ? .on : .off
        volumeTubesButton.setAccessibilityValue(inspection.showStreamtubes ? "Selected" : "Not selected")
        let visible = inspection.display != .slice
        let surface = visible && inspection.showCurlSurface
        curlSurfaceButton.isEnabled = visible
        curlSurfaceButton.state = inspection.showCurlSurface ? .on : .off
        dyeLightButton.isEnabled = visible && !surface
        dyeLightButton.state = inspection.lightDye ? .on : .off
        curlLevels.selectedSegment = Self.thresholds.firstIndex(of: inspection.curlThreshold) ?? 1
        curlLevels.setAccessibilityValue("\(inspection.curlThreshold) per simulation-time unit")
        curlLevels.isHidden = !surface
        curlLegend.isHidden = !visible || (!surface && !inspection.surfaceUnavailable)
        curlLegend.stringValue = inspection.surfaceUnavailable ?
            "Curl field unavailable. Dye is still visible. Select Curl surface to retry." :
            "Blue: |curl u| = \(inspection.curlThreshold) per simulation-time unit. Predict what raising this fixed level reveals. Only the first crossing is visible. For rigid spin at 1 radian per unit, curl magnitude is 2."
        curlLegend.setAccessibilityLabel(curlLegend.stringValue)
        switch inspection.display {
        case .slice:
            volumeViewHelp.stringValue = "Clip applies to the Volume and Combined views."
        case .volume:
            volumeViewHelp.stringValue = "Brightness is dye added up along each line of sight, not the concentration at one point."
        case .combined:
            volumeViewHelp.stringValue = "The opaque slice hides dye behind it; dye in front of it glows over it."
        }
        if surface {
            volumeViewHelp.stringValue = "The blue surface shows rotation, not dye. A slice or tube in front hides it."
        } else if visible && inspection.lightDye {
            volumeViewHelp.stringValue = "Lighting changes colour, not opacity. Dragging temporarily turns lighting off."
        }
        volumeViewHelp.setAccessibilityLabel(volumeViewHelp.stringValue)
    }

    private func configureInspectionButton(_ button: NSButton, action: Selector, identifier: String) {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.setAccessibilityLabel(button.title)
        button.setAccessibilityIdentifier(identifier)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
    }

    private func inspectionSliderRow(
        label: NSTextField,
        value: NSTextField,
        slider: InspectionSlider3D
    ) -> NSStackView {
        let heading = NSStackView(views: [label, value])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.distribution = .fill
        heading.spacing = 8
        value.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [heading, slider])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 4
        heading.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        slider.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        return row
    }

    @objc private func changeInspectionPlane(_ sender: NSSegmentedControl) {
        guard renderer.state.mode.is3D,
              let plane = InspectionPlane3D(rawValue: sender.selectedSegment) else { return }
        var inspection = renderer.state.inspection3D
        inspection.plane = plane
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func changeInspectionSlider(_ sender: InspectionSlider3D) {
        guard renderer.state.mode.is3D,
              let kind = InspectionSliderKind(rawValue: sender.tag) else { return }
        var inspection = renderer.state.inspection3D
        switch kind {
        case .depth:
            inspection.setDepth(sender.doubleValue / 100)
        case .orbit:
            inspection.camera.setYawDegrees(sender.doubleValue)
        case .elevation:
            inspection.camera.setElevationDegrees(sender.doubleValue)
        case .zoom:
            inspection.camera.setZoomPercent(sender.doubleValue)
        }
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func centreInspectionSlice(_ sender: Any?) {
        guard renderer.state.mode.is3D else { return }
        renderer.centreSlice3D()
        refreshInspectionControls()
    }

    @objc private func toggleInspectionTracers(_ sender: NSButton) {
        guard !modeTransitionInProgress, renderer.state.mode.is3D else { return }
        var inspection = renderer.state.inspection3D
        inspection.showTracers = sender.state == .on
        renderer.setInspection3D(inspection)
        refreshInspectionControls()
    }

    @objc private func resetInspectionCamera(_ sender: Any?) {
        guard renderer.state.mode.is3D else { return }
        renderer.resetCamera3D()
        refreshInspectionControls()
    }

    private func refreshInspectionControls() {
        guard renderer.state.mode.is3D else {
            displayedInspection = nil
            return
        }
        let inspection = renderer.state.inspection3D
        threeDHeading.stringValue = renderer.state.mode.title
        threeDHeading.setAccessibilityLabel(threeDHeading.stringValue)
        ringNote.isHidden = renderer.state.mode != .vortexRing3D
        threeDNote.isHidden = !ringNote.isHidden
        let previous = displayedInspection
        guard previous != inspection else { return }
        displayedInspection = inspection
        if previous == nil {
            // A new 3D session asks the question afresh.
            volumePrediction = nil
            volumeCompared = false
            refreshVolumeQuestion()
        }

        if previous?.plane != inspection.plane || previous?.depth != inspection.depth
            || previous?.showTracers != inspection.showTracers || previous?.display != inspection.display
            || previous?.showStreamtubes != inspection.showStreamtubes {
            refreshSliceAndTracerControls(inspection)
        }
        refreshVolumeControls(inspection)
        if previous?.camera != inspection.camera {
            refreshCameraControls(inspection.camera)
        }
    }

    private func refreshSliceAndTracerControls(_ inspection: InspectionState3D) {
        let (planeName, depthAxis) = Self.sliceLabels(for: inspection.plane)
        let percentage = Int((inspection.depth * 100).rounded())
        let descriptor = "\(planeName) slice · \(depthAxis) depth: \(percentage)%"
        threeDSlice.stringValue = descriptor
        threeDSlice.setAccessibilityLabel("\(planeName) slice, \(depthAxis) depth \(percentage) percent")
        let tracerVisibility = inspection.showTracers ? "shown" : "hidden"
        let view: String
        switch inspection.display {
        case .slice: view = "3D dye concentration, \(planeName) slice at \(depthAxis) depth \(percentage) percent. "
        case .volume: view = "3D dye volume, accumulated along each line of sight. "
        case .combined: view = "3D dye volume in front of the opaque \(planeName) slice at \(depthAxis) depth \(percentage) percent. "
        }
        metalView.setAccessibilityLabel(
            view + "Tracers \(tracerVisibility)." + (inspection.showStreamtubes ? " Streamtubes shown." : "")
        )
        metalView.setAccessibilityHelp(
            "Drag to orbit and scroll to zoom, or use the labelled camera controls in Simulation Controls."
        )
        inspectionPlaneControl.setSelected(true, forSegment: inspection.plane.rawValue)
        inspectionPlaneControl.setAccessibilityValue(planeName)
        inspectionShowTracersButton.state = inspection.showTracers ? .on : .off
        inspectionShowTracersButton.setAccessibilityValue(
            inspection.showTracers ? "Selected" : "Not selected"
        )

        inspectionDepthSlider.doubleValue = inspection.depth * 100
        inspectionDepthSlider.setAccessibilityLabel("\(depthAxis) depth")
        inspectionDepthSlider.setAccessibilityHelp(
            "Move the \(planeName) slice along \(depthAxis). Centre Slice returns the depth to 50%."
        )
        inspectionDepthSlider.setAccessibilityValue("\(percentage)%")
        inspectionDepthValue.stringValue = "\(depthAxis) depth: \(percentage)%"
        inspectionDepthValue.setAccessibilityLabel(inspectionDepthValue.stringValue)
    }

    private func refreshCameraControls(_ camera: CameraState3D) {
        orientationGuide.cameraState = camera
        let yawValue = Self.signedDegrees(camera.yawDegrees)
        let elevationValue = Self.signedDegrees(camera.elevationDegrees)
        let zoomValue = "\(Int(camera.zoomPercent.rounded()))%"
        inspectionOrbitSlider.doubleValue = camera.yawDegrees
        inspectionOrbitSlider.setAccessibilityValue(yawValue)
        inspectionOrbitValue.stringValue = yawValue
        inspectionElevationSlider.doubleValue = camera.elevationDegrees
        inspectionElevationSlider.setAccessibilityValue(elevationValue)
        inspectionElevationValue.stringValue = elevationValue
        inspectionZoomSlider.doubleValue = camera.zoomPercent
        inspectionZoomSlider.setAccessibilityValue(zoomValue)
        inspectionZoomValue.stringValue = zoomValue
    }

    private static func signedDegrees(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return "\(rounded >= 0 ? "+" : "")\(rounded)°"
    }

    private static func sliceLabels(for plane: InspectionPlane3D) -> (String, String) {
        switch plane {
        case .xy: ("XY", "Z")
        case .xz: ("XZ", "Y")
        case .yz: ("YZ", "X")
        }
    }

    private func revealFocusedInspectionControl() {
        guard let window = controlsPanel,
              let focusedView = window.firstResponder as? NSView,
              focusedView.isDescendant(of: threeDBodyStack) else { return }
        _ = focusedView.scrollToVisible(focusedView.bounds)
    }

    @objc private func updateAppearance() {
        colourLegend.needsDisplay = true
        threeDColourLegend.needsDisplay = true
        orientationGuide.needsDisplay = true
    }

    private func updateControlLayout() {
        guard renderer != nil else { return }
        let visibleFrame = controlsPanel?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        var availableWidth = visibleFrame?.width ?? 384
#if DEBUG
        if let testVisibleWidthOverride {
            availableWidth = min(availableWidth, testVisibleWidthOverride)
        }
#endif
        let width = min(368, max(240, availableWidth - 16))
        hudWidth?.constant = width
        hud.layoutSubtreeIfNeeded()
        let horizontalTransportWidth = primaryTransportRow.fittingSize.width
            + restartTransportRow.fittingSize.width + transportStack.spacing
        let shouldWrapRestart = width - 32 < horizontalTransportWidth
        transportStack.orientation = shouldWrapRestart ? .vertical : .horizontal
        transportStack.alignment = shouldWrapRestart ? .leading : .centerY
        hud.layoutSubtreeIfNeeded()
        let wanted = pinnedStack.fittingSize.height + bodyStack.fittingSize.height + 36
        let available = max(240, (visibleFrame?.height ?? 800) - 80)
        let height = min(available, max(240, wanted))
        hudHeight?.constant = height

        if let panel = controlsPanel {
            let targetSize = NSSize(width: width, height: height)
            let currentSize = panel.contentView?.bounds.size ?? .zero
            if abs(currentSize.width - targetSize.width) > 0.5 || abs(currentSize.height - targetSize.height) > 0.5 {
                let previousFrame = panel.frame
                panel.setContentSize(targetSize)
                let newFrame = panel.frame
                let targetX = min(max(previousFrame.minX, visibleFrame?.minX ?? previousFrame.minX),
                                  max(visibleFrame?.minX ?? previousFrame.minX,
                                      (visibleFrame?.maxX ?? newFrame.maxX) - newFrame.width))
                let targetY = min(max(previousFrame.maxY - newFrame.height,
                                      visibleFrame?.minY ?? previousFrame.minY),
                                  max(visibleFrame?.minY ?? previousFrame.minY,
                                      (visibleFrame?.maxY ?? newFrame.maxY) - newFrame.height))
                panel.setFrameOrigin(NSPoint(x: targetX, y: targetY))
            }
        }
    }
    @objc private func selectExperiment(_ sender: NSPopUpButton) {
        guard let mode = Self.mode(for: sender.selectedItem) else {
            refreshModeSelection()
            return
        }
        changeMode(mode)
    }
    @objc private func selectExperimentMenu(_ sender: NSMenuItem) {
        guard let mode = Self.mode(for: sender) else { return }
        changeMode(mode)
    }
    private func changeMode(_ mode: SimulationMode) {
        guard !modeTransitionInProgress else { return }
        // V1.4 preserves keyboard focus across a mode change: the control that chose the mode keeps focus
        // (AppKit would otherwise move it while the panel's rows change), so the documented key-view order holds.
        let focused = controlsPanel?.firstResponder as? NSView
        defer { restoreFocus(focused) }
        dismissFreePlayPreview()
        modeTransitionSource = renderer.state.mode
        modeTransitionInProgress = true
        refreshTransport()
        mouseHeld = false
        rebaseDrag = false
        clearInspectionDrag()
        renderer.clearInput()
        renderer.selectMode(mode)
        modeTransitionInProgress = false
        refreshControls()
    }
    private func restoreFocus(_ view: NSView?) {
        guard let view, let panel = controlsPanel else { return }
        let restore = { [weak panel, weak view] in
            guard let panel, let view, view.window === panel, !view.isHiddenOrHasHiddenAncestor,
                  view.canBecomeKeyView, panel.firstResponder !== view else { return }
            panel.makeFirstResponder(view)
        }
        restore()
        DispatchQueue.main.async { restore() }
    }
    @objc private func singleStep(_ sender: Any?) {
        guard !modeTransitionInProgress else { return }
        renderer.requestSingleStep()
    }
    @objc private func restart(_ sender: Any?) {
        guard !modeTransitionInProgress else { return }
        dismissFreePlayPreview()
        if renderer.state.mode.is3D {
            modeTransitionSource = renderer.state.mode
            modeTransitionInProgress = true
            refreshTransport()
            mouseHeld = false
            renderer.restartCurrentSimulation()
            modeTransitionInProgress = false
            refreshControls()
            return
        }
        mouseHeld = false
        renderer.restartCurrentSimulation()
        refreshControls()
    }
    @objc private func changeAdjustment(_ sender: NSPopUpButton) {
        guard !renderer.state.mode.is3D, let lesson = renderer.state.mode.experiment else { return }
        renderer.setExperimentAdjustment(lesson.choices[sender.indexOfSelectedItem]); refreshControls()
    }
    @objc private func changeStartingOutline(_ sender: NSButton) {
        renderer.setStartingOutline(sender.state == .on)
    }
    @objc private func changeOverlay(_ sender: NSButton) {
        dismissFreePlayPreview()
        renderer.setDisplayOptions(DisplayOptions(arrows: overlayButtons[0].state == .on, particles: overlayButtons[1].state == .on, trails: overlayButtons[2].state == .on)); refreshControls()
    }
    @objc private func toggleAbout(_ sender: Any?) { aboutText.isHidden.toggle(); updateControlLayout() }
    private func refreshTransport() {
        let state = renderer.state
        startingOutlineButton.isHidden = !state.offersStartingOutline
        startingOutlineButton.isEnabled = !modeTransitionInProgress && state.canToggleStartingOutline
        startingOutlineButton.state = state.startingOutlineEnabled ? .on : .off
        stepLabel.stringValue = state.status
        pauseButton.title = state.transportPaused ? (state.mode.isLesson && state.stepCount == 0 ? "Run" : "Resume") : "Pause"
        pauseButton.setAccessibilityLabel(state.transportPaused ? "Resume simulation" : "Pause simulation")
        pauseButton.isEnabled = !modeTransitionInProgress && !state.transportFinished
        stepButton.isEnabled = !modeTransitionInProgress && state.transportCanStep
        experimentSelector.isEnabled = !modeTransitionInProgress
        restartButton.isEnabled = !modeTransitionInProgress
        restartButton.title = state.mode == .freePlay && !state.prescribed.shows ? "Reset fluid" : "Restart experiment"
        restartButton.setAccessibilityLabel(restartButton.title)
    }

    @objc private func selectWorkspaceView(_ sender: NSButton) {
        guard !renderer.state.mode.is3D, let value = WorkspaceView(rawValue: sender.tag) else { return }
        dismissFreePlayPreview()
        renderer.setWorkspaceView(value)
        refreshControls()
        updateControlLayout()
    }
    @objc private func toggleHidePanels(_ sender: NSButton) {
        renderer.setPanelsHidden(sender.state == .on)
        refreshControls()
        updateControlLayout()
    }
    @objc private func selectField(_ sender: NSButton) {
        guard !renderer.state.mode.is3D else { return }
        guard let field = DisplayField(rawValue: sender.tag) else { return }
        dismissFreePlayPreview()
        renderer.selectField(field)
        refreshControls()
    }

    @objc private func togglePause(_ sender: NSButton) {
        guard !modeTransitionInProgress else { return }
        changePauseState()
    }

    @objc private func toggleTuning(_ sender: NSButton) {
        isTuningExpanded.toggle()
        tuningGroup.isHidden = !isTuningExpanded
        tuningButton.title = isTuningExpanded ? "Hide Tuning" : "Show Tuning"
        refreshControls()
    }

    @objc private func changeTuning(_ sender: NSSlider) {
        guard let control = TuningControl(rawValue: sender.tag) else { return }
        dismissFreePlayPreview()
        renderer.setTuningPosition(Float(sender.doubleValue), for: control)
        refreshTuningValues()
    }

    private func refreshTuningValues() {
        for control in TuningControl.allCases {
            let position = renderer.state.tuning.position(for: control)
            tuningSliders[control]?.floatValue = position
            let value = "\(Int((position * 100).rounded()))%"
            tuningValues[control]?.stringValue = value
            tuningSliders[control]?.setAccessibilityValue(value)
        }
    }

    private func refreshModeSelection() {
        guard let identity = Self.identity(for: renderer.state.mode) else { return }
        let popupItems = experimentSelector.menu?.items ?? []
        var selectedItem: NSMenuItem?
        for item in popupItems {
            guard let mode = Self.mode(for: item) else { continue }
            let isSelected = Self.identity(for: mode) == identity
            item.state = isSelected ? .on : .off
            if isSelected { selectedItem = item }
        }
        if let selectedItem { experimentSelector.select(selectedItem) }
        for item in simulationMenu?.items ?? [] {
            guard let mode = Self.mode(for: item) else { continue }
            item.state = mode == renderer.state.mode ? .on : .off
        }
    }

    private func presentThreeDModeFailure(
        outcome: RendererModeOutcome,
        sourceMode: SimulationMode?
    ) {
        guard !isPresentingModeFailure else { return }
        isPresentingModeFailure = true
        NSLog("3D lesson failure: %@", outcome.errorMessage ?? "unknown 3D failure")

        let alert = NSAlert()
        alert.alertStyle = .warning
        if outcome.failureContext == .activeSession {
            alert.messageText = "Couldn’t continue 3D Dye Advection"
            alert.informativeText = "The 3D view could not be updated. Free Play has been restored. Continue in 2D, or choose 3D Dye Advection again to retry."
        } else {
            let restoredFreePlay = sourceMode?.is3D == true && outcome.committedMode == .freePlay
            alert.messageText = "Couldn’t open 3D Dye Advection"
            alert.informativeText = restoredFreePlay
                ? "The 3D simulation could not be prepared. Free Play has been restored. Continue in 2D, or choose 3D Dye Advection again to retry."
                : "The 3D simulation could not be prepared. Your 2D simulation is still available. Continue in 2D, or choose 3D Dye Advection again to retry."
        }
        alert.addButton(withTitle: "Continue in 2D")
        alert.buttons.first?.keyEquivalent = "\r"
        alert.buttons.first?.keyEquivalentModifierMask = []

        let alertWindow = alert.window
        let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alertWindow else { return event }
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        defer {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        }
        _ = alert.runModal()
        isPresentingModeFailure = false
        refreshControls()
    }

    private func refreshControls() {
        refreshModeSelection()
        for (field, button) in fieldButtons {
            let selected = renderer.state.field == field
            button.state = selected ? .on : .off
            button.title = selected ? "✓ \(fieldTitle(field))" : fieldTitle(field)
            button.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: selected ? .semibold : .regular)
            button.contentTintColor = selected ? .controlAccentColor : .labelColor
            button.setAccessibilityLabel(fieldTitle(field))
            button.setAccessibilityValue(selected ? "Selected" : "Not selected")
        }
        refreshTransport()
        let state = renderer.state
        let isThreeD = state.mode.is3D
        twoDBodyStack.isHidden = isThreeD || state.panelsHidden
        threeDBodyStack.isHidden = !isThreeD
        workspaceRow.isHidden = isThreeD; hidePanelsButton.isHidden = isThreeD
        hidePanelsButton.state = state.panelsHidden ? .on : .off
        for (item, control) in workspaceButtons {
            let selected = state.workspaceView == item
            control.state = selected ? .on : .off
            control.setAccessibilityValue(selected ? "Selected" : "Not selected")
        }
        threeDColourLegend.isThreeD = isThreeD
        if isThreeD {
            restartButton.nextKeyView = inspectionPlaneControl
            updateInspectionFocusOrder()
        } else {
            restartButton.nextKeyView = nil
            refreshCanvasAccessibility()
        }
        orientationGuide.isHidden = !isThreeD
        refreshInspectionControls()
        stepButton.setAccessibilityHelp(isThreeD ? "Advance the 3D simulation by one step" : nil)
        restartButton.setAccessibilityHelp(
            isThreeD ? "Return the 3D experiment to step 0. Keep the camera, slice and tracer visibility." : nil
        )
        lessonGroup.isHidden = state.mode == .freePlay || state.mode.is3D
        if let lesson = state.mode.experiment {
            question.stringValue = lesson.question; notice.stringValue = lesson.notice; adjustmentLabel.stringValue = lesson.adjustmentTitle
            adjustmentSelector.setAccessibilityLabel(lesson.adjustmentTitle)
            if displayedLesson != lesson { adjustmentSelector.removeAllItems(); adjustmentSelector.addItems(withTitles: lesson.choices.map(\.title)) }
            adjustmentSelector.selectItem(at: lesson.choices.firstIndex(of: state.adjustment!)!)
        }
        displayedLesson = state.mode.experiment
        explanation.stringValue = state.field.explanation
        refreshProbeControls()
        refreshLabPanel()
        colourLegend.field = state.field
        legend.stringValue = state.displayLegend
        let options = state.displayOptions
        for (button, value) in zip(overlayButtons, [options.arrows, options.particles, options.trails]) { button.state = value ? .on : .off }
        overlayButtons[2].isEnabled = options.particles
        tuningButton.isHidden = state.mode != .freePlay || state.prescribed.shows
        tuningGroup.isHidden = tuningButton.isHidden || !isTuningExpanded
        refreshTuningValues()
        updateControlLayout()
        updateCanvasCursor()
    }

    private func updateInspectionFocusOrder() {
        controlsPanel?.recalculateKeyViewLoop()
    }

    isolated deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard renderer != nil, metalView.bounds.size != lastCanvasSize else { return }
        refreshWideControls()
        lastCanvasSize = metalView.bounds.size
        renderer.clearInput()
        if inspectionDragActive {
            rebaseInspectionDrag = true
        } else if mouseHeld {
            rebaseDrag = true
        }
        updateControlLayout()
    }

    override func mouseDown(with event: NSEvent) {
        if renderer.state.mode.is3D {
            guard !modeTransitionInProgress,
                  event.window === metalView.window else { return }
            let point = metalView.convert(event.locationInWindow, from: nil)
            guard metalView.bounds.contains(point) else { return }
            inspectionDragActive = true
            inspectionDragLastPoint = point
            rebaseInspectionDrag = false
            renderer.setVolumeInteraction(true)
            NSCursor.closedHand.set()
            return
        }

        guard event.window === metalView.window else { return }
        let point = metalView.convert(event.locationInWindow, from: nil)
        guard metalView.bounds.contains(point) else { return }
        if renderer.state.probeOwnsInput {
            dismissFreePlayPreview()
            mouseHeld = false
            probeDragActive = true
            selectProbe(atWindowLocation: event.locationInWindow)
            return
        }
        if renderer.state.canvasToolActive {
            dismissFreePlayPreview()
            mouseHeld = false
            labPointerActive = labPointer(.began, event)
            return
        }
        dismissFreePlayPreview()
        mouseHeld = true
        rebaseDrag = false
        guard renderer.state.shouldAdvance else { return }

        let position = SIMD2<Float>(Float(point.x), Float(metalView.bounds.height - point.y))
        // The renderer queues a released click only if no accepted step saw it.
        renderer.updateMouseInteraction(position: position, in: metalView)
    }

    override func rightMouseDown(with event: NSEvent) {
        dismissPreviewForSecondaryClick(event)
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        dismissPreviewForSecondaryClick(event)
        super.otherMouseDown(with: event)
    }

    private func dismissPreviewForSecondaryClick(_ event: NSEvent) {
        guard freePlayPreview != nil, event.window === metalView.window else { return }
        let point = metalView.convert(event.locationInWindow, from: nil)
        if metalView.bounds.contains(point) { dismissFreePlayPreview() }
    }

    override func mouseDragged(with event: NSEvent) {
        if renderer.state.mode.is3D {
            guard inspectionDragActive, event.window === metalView.window else { return }
            let point = metalView.convert(event.locationInWindow, from: nil)
            guard point.x.isFinite, point.y.isFinite else { return }
            if rebaseInspectionDrag || inspectionDragLastPoint == nil {
                inspectionDragLastPoint = point
                rebaseInspectionDrag = false
                NSCursor.closedHand.set()
                return
            }

            guard let previous = inspectionDragLastPoint else { return }
            inspectionDragLastPoint = point
            let deltaX = point.x - previous.x
            let deltaY = point.y - previous.y
            guard deltaX.isFinite, deltaY.isFinite else { return }

            var inspection = renderer.state.inspection3D
            inspection.camera.setGestureYawDegrees(
                inspection.camera.yawDegrees + Double(deltaX) * 0.30
            )
            inspection.camera.setElevationDegrees(
                inspection.camera.elevationDegrees + Double(deltaY) * 0.30
            )
            renderer.setInspection3D(inspection)
            NSCursor.closedHand.set()
            return
        }

        if probeDragActive {
            if renderer.state.probeOwnsInput { selectProbe(atWindowLocation: event.locationInWindow) }
            return
        }
        if labPointerActive {
            _ = labPointer(.moved, event)
            return
        }
        guard mouseHeld, renderer.state.shouldAdvance else { return }
        let point = metalView.convert(event.locationInWindow, from: nil)

        let position = SIMD2<Float>(Float(point.x), Float(metalView.bounds.height - point.y))
        if rebaseDrag {
            renderer.clearInput()
            rebaseDrag = false
        }
        renderer.updateMouseInteraction(position: position, in: metalView)
    }

    override func mouseUp(with event: NSEvent) {
        if renderer.state.mode.is3D {
            clearInspectionDrag()
            updateCanvasCursor()
            return
        }

        if probeDragActive {
            probeDragActive = false
            return
        }
        if labPointerActive {
            labPointerActive = false
            _ = labPointer(.ended, event)
            return
        }
        mouseHeld = false
        rebaseDrag = false
        renderer.updateMouseInteraction(position: nil, in: metalView)
    }

    override func scrollWheel(with event: NSEvent) {
        guard renderer.state.mode.is3D else {
            super.scrollWheel(with: event)
            return
        }
        guard event.window === metalView.window else {
            super.scrollWheel(with: event)
            return
        }
        let point = metalView.convert(event.locationInWindow, from: nil)
        guard metalView.bounds.contains(point) else {
            super.scrollWheel(with: event)
            return
        }

        let rawDelta = event.hasPreciseScrollingDeltas
            ? Double(event.scrollingDeltaY)
            : Double(event.deltaY)
        let delta = event.isDirectionInvertedFromDevice ? -rawDelta : rawDelta
        guard delta.isFinite, delta != 0 else { return }
        let divisor = event.hasPreciseScrollingDeltas ? 240.0 : 12.0
        let magnification = exp(delta / divisor)
        guard magnification.isFinite, magnification > 0 else { return }

        var inspection = renderer.state.inspection3D
        let zoom = inspection.camera.zoomPercent * magnification
        guard zoom.isFinite else { return }
        inspection.camera.setZoomPercent(zoom)
        renderer.setInspection3D(inspection)
    }

    override func mouseEntered(with event: NSEvent) {
        updateCanvasCursor()
    }

    override func mouseExited(with event: NSEvent) {
        if inspectionDragActive {
            NSCursor.closedHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCanvasCursor()
    }

    private func clearInspectionDrag() {
        renderer.setVolumeInteraction(false)
        inspectionDragActive = false
        inspectionDragLastPoint = nil
        rebaseInspectionDrag = false
    }

    private func updateCanvasCursor() {
        guard let window = metalView.window else {
            NSCursor.arrow.set()
            return
        }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let canvasPoint = metalView.convert(windowPoint, from: nil)
        if renderer.state.canvasToolActive, !renderer.state.mode.is3D, metalView.bounds.contains(canvasPoint) {
            NSCursor.crosshair.set()
            return
        }
        guard renderer.state.mode.is3D, metalView.bounds.contains(canvasPoint) else {
            NSCursor.arrow.set()
            return
        }
        (inspectionDragActive ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 0x31:
            changePauseState()
        case 0x01:
            changeSource()
        case 0x7B where renderer.state.probeOwnsInput: renderer.moveProbe(by: SIMD2(-1, 0))
        case 0x7C where renderer.state.probeOwnsInput: renderer.moveProbe(by: SIMD2(1, 0))
        case 0x7D where renderer.state.probeOwnsInput: renderer.moveProbe(by: SIMD2(0, 1))
        case 0x7E where renderer.state.probeOwnsInput: renderer.moveProbe(by: SIMD2(0, -1))
        default:
            break
        }
    }

    private func changeSource() {
        guard !renderer.state.mode.is3D else { return }
        dismissFreePlayPreview()
        renderer.nextSlab()
        refreshControls()
    }

    private func changePauseState() {
        guard !modeTransitionInProgress else { return }
        dismissFreePlayPreview()
        renderer.togglePause()
        if mouseHeld { rebaseDrag = true }
        refreshControls()
    }
}

private final class ColourLegendView: NSView {
    var field: DisplayField = .density { didSet { needsDisplay = true } }
    var isThreeD = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        if isThreeD {
            // Paint one column per backing pixel from the same transfer the slice
            // shaders use, so the legend cannot diverge from the displayed colours.
            // The horizontal axis stays linear in concentration.
            let backingScale = window?.backingScaleFactor ?? 1
            let columnCount = max(1, Int((bounds.width * backingScale).rounded()))
            let columnWidth = bounds.width / CGFloat(columnCount)
            for column in 0..<columnCount {
                let concentration = Float((Double(column) + 0.5) / Double(columnCount))
                let color = FieldVisualization3D.encodedColor(for: concentration)
                NSColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y),
                        blue: CGFloat(color.z), alpha: 1).setFill()
                NSRect(x: bounds.minX + CGFloat(column) * columnWidth, y: bounds.minY,
                       width: columnWidth, height: bounds.height).fill()
            }
        } else {
            let colors = field.palette.map {
                NSColor(srgbRed: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: 1)
            }
            NSGradient(colors: colors)?.draw(in: bounds, angle: 0)
        }
        NSColor.labelColor.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
