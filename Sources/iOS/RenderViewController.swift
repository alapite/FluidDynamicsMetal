//
//  RenderViewController.swift
//  FluidDynamicsMetal
//
//  Created by Andrei-Sergiu Pițiș on 19/08/2017.
//  Copyright © 2017 Andrei-Sergiu Pițiș. All rights reserved.
//

import UIKit
import MetalKit


class RenderViewController: UIViewController, UIGestureRecognizerDelegate {

    var renderer: Renderer!
    private var freePlayPreview: FreePlayPreviewView?
    private lazy var experimentThumbnails: [String: UIImage] = Dictionary(
        uniqueKeysWithValues: SimulationMode.twoDimensionalModes.compactMap { mode in
            guard let image = UIImage(named: mode.thumbnailName), let pixels = image.cgImage else { return nil }
            let thumbnail = UIImage(cgImage: pixels, scale: 3, orientation: image.imageOrientation)
            return (mode.thumbnailName, thumbnail.withRenderingMode(.alwaysOriginal))
        }
    )
    private let experimentSelector = UIButton(type: .system)
    private let stepButton = UIButton(type: .system)
    private let restartButton = UIButton(type: .system)
    private let stepLabel = UILabel()
    private let lessonStack = UIStackView()
    private let question = UILabel()
    private let notice = UILabel()
    private let adjustmentLabel = UILabel()
    private let adjustmentSelector = UIButton(type: .system)
    private let colourLegend = ColourLegendView()
    private let canvasAccessibility = UIView()
    private let legend = UILabel()
    private let explanation = UILabel()
    private let aboutButton = UIButton(type: .system)
    private let aboutText = UILabel()
    private let startingOutlineSwitch = UISwitch()
    private let startingOutlineRow = UIStackView()
    private var overlaySwitches: [UISwitch] = []
    // Fluid Lab speed-and-spin probe
    private let probeStack = UIStackView()
    private let probeTools = UIStackView()
    private let probeLessonTools = UIStackView()
    private let probeInspectSwitch = UISwitch()
    private let probeCompact = UILabel()
    private let probePrompt = UILabel()
    private let probePredictionRow = UIStackView()
    private let probePredictCoreButton = UIButton(type: .system)
    private let probePredictRimButton = UIButton(type: .system)
    private let probeVortexControl = UISegmentedControl(items: ProbeVortex.allCases.map(\.title))
    private let probeJumpRow = UIStackView()
    private let probeCoreButton = UIButton(type: .system)
    private let probeRimButton = UIButton(type: .system)
    private let probePinButton = UIButton(type: .system)
    private let probeReadout = UILabel()
    private let probePinned = UILabel()
    private let probeComparison = UILabel()
    private let probeAdvanceButton = UIButton(type: .system)
    private let probeCalculationSwitch = UISwitch()
    private let probeCalculation = UILabel()
    private let probeRetryRow = UIStackView()
    private let probePredictClockwiseButton = UIButton(type: .system)
    private let probePredictAnticlockwiseButton = UIButton(type: .system)
    private let probeRetryFeedback = UILabel()
    private let probeSpeedLockSwitch = UISwitch()
    private let probeCurlLockSwitch = UISwitch()
    private let probeScaleSummary = UILabel()
    private let probeWheelNote = UILabel()
    private var displayedProbeModel: ProbePanelModel?
    // Fluid Lab grid, paths, loop and style panels (shared model, B4/C3)
    private let labPanel = LabPanelView()
    private let layers = UIButton(configuration: .filled())
    private let equation = UILabel()
    private weak var labTouch: UITouch?
    private let bodyStack = UIStackView()
    private let pinnedStack = UIStackView()
    private let transport = UIStackView()
    private var lastComplete = false
    private var touchOrder: [UITouch] = []
    private var positions: [UITouch: CGPoint] = [:]
    private var previousPositions: [UITouch: CGPoint] = [:]
    private var startPositions: [UITouch: CGPoint] = [:]
    private var activeTouches: Set<UITouch> = []
    private var pendingHolds: [UITouch: DispatchWorkItem] = [:]
    private var lastCanvasSize: CGSize = .zero
    private let hud = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let caption = UILabel()
    private let fieldStack = UIStackView()
    private let controlsScroll = UIScrollView()
    /// V1.4: Explore / Learn / Investigate and Hide panels, pinned with the transport (the compact toolbar).
    /// The experiment selector's row also holds the compact view menu and an icon Hide panels button, so the
    /// pinned toolbar keeps its V0 height and the scrolling panel keeps its room on iPhone in landscape.
    private let selectorRow = UIStackView()
    private let viewMenuButton = UIButton(type: .system)
    private let hidePanelsButton = UIButton(type: .system)
    private let pauseButton = UIButton(type: .system)
    private let tuningButton = UIButton(type: .system)
    private let tuningStack = UIStackView()
    private var tuningSliders: [TuningControl: UISlider] = [:]
    private var tuningValues: [TuningControl: UILabel] = [:]
    private var isTuningExpanded = false
    private var fieldButtons: [DisplayField: UIButton] = [:]
    private var hudWidth: NSLayoutConstraint?
    private var hudHeight: NSLayoutConstraint?
    var metalView: MTKView {
        return view as! MTKView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        renderer = Renderer(metalView: metalView)
        metalView.delegate = renderer

        metalView.isMultipleTouchEnabled = true

        installControls()
        installFreePlayPreview()
        renderer.stateDidChange = { [weak self] in self?.refreshTransport(); self?.refreshProbeControls(); self?.refreshLabPanel() }
        renderer.reduceMotion = UIAccessibility.isReduceMotionEnabled

        let doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.numberOfTouchesRequired = 1
        doubleTapGesture.delegate = self
        view.addGestureRecognizer(doubleTapGesture)

        let gestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(changeSource))
        gestureRecognizer.numberOfTapsRequired = 2
        gestureRecognizer.numberOfTouchesRequired = 2
        gestureRecognizer.delegate = self
        view.addGestureRecognizer(gestureRecognizer)

        // A two-finger shortcut takes precedence over a one-finger double tap.
        doubleTapGesture.require(toFail: gestureRecognizer)
        let singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        singleTapGesture.delegate = self
        singleTapGesture.require(toFail: doubleTapGesture)
        singleTapGesture.require(toFail: gestureRecognizer)
        view.addGestureRecognizer(singleTapGesture)

        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateAppearance), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateTextSize), name: UIContentSizeCategory.didChangeNotification, object: nil)
    }

    private func installFreePlayPreview() {
        guard FreePlayPreviewPlayback.claimLaunchPreview() else { return }
        let preview = FreePlayPreviewView(reduceMotion: FreePlayPreviewPlayback.usesStill(
            reduceMotion: UIAccessibility.isReduceMotionEnabled))
        preview.frame = metalView.bounds
        preview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        metalView.insertSubview(preview, belowSubview: canvasAccessibility)
        freePlayPreview = preview
        canvasAccessibility.accessibilityHint = FreePlayPreviewPlayback.instruction
        updateControlLayout()
        preview.playback.setActive(UIApplication.shared.applicationState == .active)
    }

    private func dismissFreePlayPreview() {
        guard let preview = freePlayPreview else { return }
        freePlayPreview = nil
        preview.playback.stop()
        preview.removeFromSuperview()
        canvasAccessibility.accessibilityHint = nil
        if renderer.state.mode == .freePlay { canvasAccessibility.isHidden = true }
    }

    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled { freePlayPreview?.playback.showStill() }
        renderer.reduceMotion = UIAccessibility.isReduceMotionEnabled
    }

    private func label(_ label: UILabel, _ text: String, style: UIFont.TextStyle = .subheadline) {
        label.text = text; label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true; label.numberOfLines = 0
    }
    private func configureButton(_ button: UIButton, title: String, id: String, action: Selector? = nil) {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = .secondarySystemBackground
        configuration.baseForegroundColor = .tintColor
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak button] attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: button?.traitCollection)
            return attributes
        }
        button.configuration = configuration
        button.setTitle(title, for: .normal)
        button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 0
        button.accessibilityIdentifier = id
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        if let action { button.addTarget(self, action: action, for: .touchUpInside) }
    }
    private func installControls() {
        hud.translatesAutoresizingMaskIntoConstraints = false; hud.layer.cornerRadius = 12; hud.clipsToBounds = true
        hud.accessibilityIdentifier = "simulationControls"
        canvasAccessibility.isUserInteractionEnabled = false
        canvasAccessibility.isAccessibilityElement = true
        canvasAccessibility.accessibilityIdentifier = "lessonCanvas"
        canvasAccessibility.accessibilityLabel = "Fluid experiment canvas"
        canvasAccessibility.accessibilityTraits = .image
        metalView.addSubview(canvasAccessibility)
        metalView.addSubview(hud)
        for stack in [pinnedStack, bodyStack, lessonStack, fieldStack, tuningStack] { stack.axis = .vertical; stack.spacing = 8 }
        // Keep transport usable within the reserved area; explanatory text in the
        // scroll view retains the full accessibility text-size range.
        pinnedStack.maximumContentSizeCategory = .extraExtraExtraLarge
        configureButton(experimentSelector, title: "Free Play", id: "experimentSelector")
        experimentSelector.accessibilityLabel = "Experiments"; experimentSelector.showsMenuAsPrimaryAction = true
        configureButton(pauseButton, title: "Pause", id: "transport.pause", action: #selector(pauseFromHUD(_:)))
        configureButton(stepButton, title: "Step", id: "transport.step", action: #selector(singleStep))
        configureButton(restartButton, title: "Reset fluid", id: "transport.restart", action: #selector(restart))
        transport.axis = .horizontal; transport.spacing = 8
        transport.addArrangedSubview(pauseButton); transport.addArrangedSubview(stepButton); transport.addArrangedSubview(restartButton)
        NSLayoutConstraint.activate([
            pauseButton.widthAnchor.constraint(equalTo: stepButton.widthAnchor),
            restartButton.widthAnchor.constraint(equalTo: stepButton.widthAnchor, multiplier: 1.25)
        ])
        label(stepLabel, "Step 0", style: .caption1); stepLabel.accessibilityIdentifier = "stepCount"
        configureButton(viewMenuButton, title: "Explore ▾", id: "vision.view"); viewMenuButton.showsMenuAsPrimaryAction = true
        viewMenuButton.accessibilityLabel = "View"
        configureButton(hidePanelsButton, title: "Hide panels", id: "vision.panels.hide", action: #selector(toggleHidePanels))
        for control in [viewMenuButton, hidePanelsButton] {
            control.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
            control.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak control] attributes in
                var attributes = attributes
                attributes.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: control?.traitCollection)
                return attributes
            }
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        hidePanelsButton.configuration?.title = nil
        hidePanelsButton.configuration?.image = UIImage(systemName: "rectangle.dashed")
        hidePanelsButton.setTitle(nil, for: .normal)
        hidePanelsButton.accessibilityLabel = "Hide panels"
        hidePanelsButton.showsLargeContentViewer = true; hidePanelsButton.largeContentTitle = "Hide panels"
        experimentSelector.setContentHuggingPriority(.defaultLow, for: .horizontal)
        experimentSelector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The experiment title gets the spare width, never the icon.
        hidePanelsButton.widthAnchor.constraint(lessThanOrEqualToConstant: 60).isActive = true
        selectorRow.axis = .horizontal; selectorRow.spacing = 6; selectorRow.alignment = .center
        for view in [experimentSelector, viewMenuButton, hidePanelsButton] { selectorRow.addArrangedSubview(view) }
        equation.accessibilityIdentifier = "vision.workspace.equation"
        label(equation, "", style: .caption1)
        for view in [selectorRow, equation, transport, stepLabel] { pinnedStack.addArrangedSubview(view) }
        layers.setTitle("Experiments & layers", for: .normal)
        layers.showsMenuAsPrimaryAction = true
        layers.accessibilityIdentifier = "vision.workspace.layers"
        layers.translatesAutoresizingMaskIntoConstraints = false
        metalView.addSubview(layers)
        NSLayoutConstraint.activate([layers.leadingAnchor.constraint(equalTo: metalView.safeAreaLayoutGuide.leadingAnchor, constant: 16),
                                     layers.topAnchor.constraint(equalTo: metalView.safeAreaLayoutGuide.topAnchor, constant: 16)])
        label(probeCompact, "", style: .caption1); probeCompact.accessibilityIdentifier = "lab.probe.compact"
        probeCompact.numberOfLines = 2; probeCompact.isHidden = true
        pinnedStack.addArrangedSubview(probeCompact)
        label(question, "", style: .headline); question.accessibilityIdentifier = "lesson.question"
        label(notice, ""); label(adjustmentLabel, "")
        let noticeHeading = UILabel(); label(noticeHeading, "What to notice", style: .headline)
        let hint = UILabel(); label(hint, LearningCopy.adjustment, style: .caption1)
        configureButton(adjustmentSelector, title: "", id: "experimentAdjustment"); adjustmentSelector.showsMenuAsPrimaryAction = true
        for view in [question, noticeHeading, notice, adjustmentLabel, adjustmentSelector, hint] { lessonStack.addArrangedSubview(view) }
        bodyStack.addArrangedSubview(lessonStack)
        label(caption, "View", style: .caption1); bodyStack.addArrangedSubview(caption)
        for field in DisplayField.allCases {
            let button = UIButton(type: .system); button.tag = field.rawValue
            configureButton(button, title: field.title, id: "field.\(field.rawValue)", action: #selector(selectField(_:)))
            fieldButtons[field] = button
        }
        for fields in [[DisplayField.density, .pressure], [.velocity, .vorticity]] {
            let row = UIStackView(arrangedSubviews: fields.compactMap { fieldButtons[$0] }); row.distribution = .fillEqually; row.spacing = 8; fieldStack.addArrangedSubview(row)
        }
        bodyStack.addArrangedSubview(fieldStack)
        label(explanation, "", style: .caption1); label(legend, "", style: .caption1); legend.accessibilityIdentifier = "fieldLegend"
        bodyStack.addArrangedSubview(explanation); bodyStack.addArrangedSubview(colourLegend); bodyStack.addArrangedSubview(legend)
        colourLegend.heightAnchor.constraint(equalToConstant: 12).isActive = true
        installProbeControls()
        for (index, title) in ["Velocity arrows", "Particles", "Trails"].enumerated() {
            let name = UILabel(); label(name, title)
            let toggle = UISwitch(); toggle.tag = index; toggle.accessibilityLabel = title; toggle.accessibilityIdentifier = "overlay.\(index)"
            toggle.addTarget(self, action: #selector(changeOverlay), for: .valueChanged); overlaySwitches.append(toggle)
            let row = UIStackView(arrangedSubviews: [name, toggle]); row.keepSwitchWhole(toggle)
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true; bodyStack.addArrangedSubview(row)
        }
        let trailsHint = UILabel(); label(trailsHint, LearningCopy.trails, style: .caption1); bodyStack.addArrangedSubview(trailsHint)
        let outlineName = UILabel()
        label(outlineName, "Show starting outline")
        startingOutlineSwitch.accessibilityLabel = outlineName.text
        startingOutlineSwitch.accessibilityIdentifier = "overlay.startingOutline"
        startingOutlineSwitch.addTarget(self, action: #selector(changeStartingOutline), for: .valueChanged)
        startingOutlineRow.addArrangedSubview(outlineName)
        startingOutlineRow.addArrangedSubview(startingOutlineSwitch)
        startingOutlineRow.alignment = .center
        startingOutlineRow.spacing = 8
        startingOutlineRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        bodyStack.addArrangedSubview(startingOutlineRow)
        configureButton(tuningButton, title: "Show Tuning", id: "tuning.toggle", action: #selector(toggleTuning(_:)))
        bodyStack.addArrangedSubview(tuningButton)
        for control in TuningControl.allCases {
            let name = UILabel(); label(name, control.title)
            let value = UILabel(); label(value, ""); value.textAlignment = .right; value.setContentCompressionResistancePriority(.required, for: .horizontal)
            tuningValues[control] = value
            let heading = UIStackView(arrangedSubviews: [name, value]); heading.spacing = 4
            let slider = UISlider(); slider.tag = control.rawValue; slider.isContinuous = true
            slider.accessibilityLabel = control.title; slider.accessibilityIdentifier = "tuning.\(control.identifier)"
            slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            slider.addTarget(self, action: #selector(changeTuning(_:)), for: .valueChanged); tuningSliders[control] = slider
            let row = UIStackView(arrangedSubviews: [heading, slider]); row.axis = .vertical; row.spacing = 8; tuningStack.addArrangedSubview(row)
        }
        let fadingHint = UILabel(); label(fadingHint, LearningCopy.fading, style: .caption1); tuningStack.addArrangedSubview(fadingHint)
        tuningStack.isHidden = true; bodyStack.addArrangedSubview(tuningStack)
        configureButton(aboutButton, title: "About this simulation", id: "about.toggle", action: #selector(toggleAbout))
        label(aboutText, LearningCopy.about, style: .caption1); aboutText.isHidden = true
        bodyStack.addArrangedSubview(aboutButton); bodyStack.addArrangedSubview(aboutText)
        for view in [pinnedStack, bodyStack, controlsScroll] { view.translatesAutoresizingMaskIntoConstraints = false }
        controlsScroll.addSubview(bodyStack); hud.contentView.addSubview(pinnedStack); hud.contentView.addSubview(controlsScroll)
        hudWidth = hud.widthAnchor.constraint(equalToConstant: 340); hudHeight = hud.heightAnchor.constraint(equalToConstant: 380)
        let safe = metalView.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            hud.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            hud.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -16), hudWidth!, hudHeight!,
            pinnedStack.leadingAnchor.constraint(equalTo: hud.contentView.leadingAnchor, constant: 12),
            pinnedStack.trailingAnchor.constraint(equalTo: hud.contentView.trailingAnchor, constant: -12),
            pinnedStack.topAnchor.constraint(equalTo: hud.contentView.topAnchor, constant: 12),
            controlsScroll.topAnchor.constraint(equalTo: pinnedStack.bottomAnchor, constant: 8),
            controlsScroll.leadingAnchor.constraint(equalTo: hud.contentView.leadingAnchor, constant: 12),
            controlsScroll.trailingAnchor.constraint(equalTo: hud.contentView.trailingAnchor, constant: -12),
            controlsScroll.bottomAnchor.constraint(equalTo: hud.contentView.bottomAnchor, constant: -12),
            bodyStack.leadingAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.trailingAnchor),
            bodyStack.topAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.topAnchor),
            bodyStack.bottomAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.bottomAnchor),
            bodyStack.widthAnchor.constraint(equalTo: controlsScroll.frameLayoutGuide.widthAnchor)
        ])
        controlsScroll.accessibilityIdentifier = "controlsBody"
        updateAppearance(); refreshControls()
    }
    private func fieldTitle(_ field: DisplayField) -> String { field.title }

    // MARK: Fluid Lab probe

    private func switchRow(_ title: String, _ toggle: UISwitch, id: String, action: Selector) -> UIStackView {
        let name = UILabel(); label(name, title)
        toggle.accessibilityLabel = title; toggle.accessibilityIdentifier = id
        toggle.addTarget(self, action: action, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [name, toggle]); row.keepSwitchWhole(toggle)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return row
    }
    private func installProbeControls() {
        for stack in [probeStack, probeTools, probeLessonTools] { stack.axis = .vertical; stack.spacing = 8 }
        let heading = UILabel(); label(heading, "Speed and spin", style: .headline)
        let inspectRow = switchRow("Inspect speed and spin", probeInspectSwitch, id: "lab.probe.inspect", action: #selector(toggleProbe))
        probeInspectSwitch.accessibilityHint = ProbeLessonCopy.inspectHelp
        for (view, id, style) in [(probePrompt, "lab.probe.prompt", UIFont.TextStyle.subheadline), (probeReadout, "lab.probe.readout", .caption1),
                                  (probePinned, "lab.probe.pinned", .caption1), (probeComparison, "lab.probe.comparison", .caption1),
                                  (probeCalculation, "lab.probe.calculationText", .caption1), (probeRetryFeedback, "lab.probe.retryFeedback", .caption1),
                                  (probeScaleSummary, "lab.scale.summary", .caption1), (probeWheelNote, "lab.probe.wheelNote", .caption1)] {
            label(view, "", style: style); view.accessibilityIdentifier = id
        }
        probeWheelNote.text = ProbeLessonCopy.wheel
        configureButton(probePredictCoreButton, title: "At the centre", id: "lab.probe.predictCore", action: #selector(predictProbeCore))
        configureButton(probePredictRimButton, title: "Where it moves fastest", id: "lab.probe.predictRim", action: #selector(predictProbeRim))
        configureButton(probeCoreButton, title: "Core", id: "lab.probe.core", action: #selector(jumpProbeCore))
        configureButton(probeRimButton, title: "Rim", id: "lab.probe.rim", action: #selector(jumpProbeRim))
        configureButton(probePinButton, title: "Pin as A", id: "lab.probe.pin", action: #selector(pinProbe))
        configureButton(probeAdvanceButton, title: "Why?", id: "lab.probe.advance", action: #selector(advanceProbe))
        configureButton(probePredictClockwiseButton, title: "Clockwise", id: "lab.probe.predictClockwise", action: #selector(predictClockwise))
        configureButton(probePredictAnticlockwiseButton, title: "Anticlockwise", id: "lab.probe.predictAnticlockwise", action: #selector(predictAnticlockwise))
        probeCoreButton.accessibilityLabel = "Jump to vortex core"; probeRimButton.accessibilityLabel = "Jump to vortex rim"
        probePinButton.accessibilityHint = "Pauses and saves the current reading as A"
        probeVortexControl.selectedSegmentIndex = 0; probeVortexControl.accessibilityIdentifier = "lab.probe.vortex"
        probeVortexControl.accessibilityLabel = "Vortex for Core and Rim"
        probeVortexControl.addTarget(self, action: #selector(changeProbeVortex), for: .valueChanged)
        for (row, views) in [(probePredictionRow, [probePredictCoreButton, probePredictRimButton]),
                             (probeJumpRow, [probeCoreButton, probeRimButton]),
                             (probeRetryRow, [probePredictClockwiseButton, probePredictAnticlockwiseButton])] {
            row.axis = .horizontal; row.spacing = 8; row.distribution = .fillEqually
            views.forEach(row.addArrangedSubview)
        }
        for view in [probePredictionRow, probeVortexControl, probeJumpRow] { probeLessonTools.addArrangedSubview(view) }
        let calculationRow = switchRow("Show calculation", probeCalculationSwitch, id: "lab.probe.calculation", action: #selector(toggleProbeCalculation))
        let speedRow = switchRow("Lock speed colour scale", probeSpeedLockSwitch, id: "lab.scale.speed", action: #selector(toggleSpeedLock))
        let curlRow = switchRow("Lock curl colour scale", probeCurlLockSwitch, id: "lab.scale.curl", action: #selector(toggleCurlLock))
        for view in [probePrompt, probeLessonTools, probePinButton, probeReadout, probePinned, probeComparison, probeAdvanceButton,
                     calculationRow, probeCalculation, probeRetryRow, probeRetryFeedback, speedRow, curlRow, probeScaleSummary, probeWheelNote] {
            probeTools.addArrangedSubview(view)
        }
        for view in [heading, inspectRow, probeTools] { probeStack.addArrangedSubview(view) }
        bodyStack.addArrangedSubview(probeStack)
        labPanel.perform = { [weak self] action in
            guard let self else { return }
            self.dismissFreePlayPreview(); self.cancelPendingHolds(); self.clearTouches()
            self.renderer.perform(action)
            self.refreshLabPanel()
        }
        bodyStack.addArrangedSubview(labPanel)
    }

    private func refreshLabPanel() {
        guard renderer != nil else { return }
        let s = renderer.state
        colourLegend.isHidden = s.quantitativeDisplay || s.displaysInks || s.prescribed.shows
        fieldStack.isHidden = s.prescribed.shows
        for toggle in overlaySwitches { toggle.superview?.isHidden = s.prescribed.shows }
        tuningButton.isHidden = s.mode != .freePlay || s.prescribed.shows
        tuningStack.isHidden = tuningButton.isHidden || !isTuningExpanded
        legend.text = s.displayLegend
        explanation.text = s.prescribed.shows ? "Prescribed velocity — no momentum solve" : s.quantitativeDisplay && s.science.anatomy ? "Okubo–Weiss W · 1/step²" : s.field.explanation
        let options = [("Grid", "lab.grid.show", s.showsGrid), ("Streamline", "lab.paths.streamline", s.paths.showsStreamline),
                       ("Loop", "lab.loop.show", s.showsLoop)]
        layers.menu = UIMenu(children: (experimentSelector.menu?.children ?? []) + options.map { title, id, on in
            UIAction(title: title, state: on ? .on : .off) { [weak self] _ in
                self?.renderer.perform(.toggle(id, !on))
                self?.refreshLabPanel()
            }
        })
        let model = LabPanelModel(state: renderer.state)
        // Directly after the speed-and-spin inspector, which itself follows the lesson text in lessons.
        let arranged = bodyStack.arrangedSubviews
        if let probe = arranged.firstIndex(of: probeStack), let index = arranged.firstIndex(of: labPanel) {
            let desired = index < probe ? probe : probe + 1
            if index != desired { bodyStack.insertArrangedSubview(labPanel, at: desired) }
        }
        if labPanel.apply(model) { updateControlLayout() }
        labPanel.isHidden = model.sections.isEmpty || renderer.state.mode.is3D
        if !renderer.state.canvasToolActive { labTouch = nil }
    }

    private func refreshProbeControls() {
        guard renderer != nil else { return }
        let model = ProbePanelModel(state: renderer.state)
        guard model != displayedProbeModel else { return }
        let layoutChanged = displayedProbeModel.map {
            $0.offersInspect != model.offersInspect || $0.showsTools != model.showsTools || $0.showsLessonTools != model.showsLessonTools
                || $0.showsPrediction != model.showsPrediction || $0.showsRetry != model.showsRetry || $0.showsCalculation != model.showsCalculation
        } ?? true
        displayedProbeModel = model
        // Lessons show the inspector under their text; Free Play keeps existing controls in place.
        let arranged = bodyStack.arrangedSubviews
        let desired = renderer.state.mode.isLesson ? (arranged.firstIndex(of: lessonStack) ?? 0) + 1 : arranged.count - 1
        if arranged.firstIndex(of: probeStack) != desired { bodyStack.insertArrangedSubview(probeStack, at: desired) }
        probeStack.isHidden = !model.offersInspect
        probeInspectSwitch.isOn = model.showsTools
        probeTools.isHidden = !model.showsTools
        probeLessonTools.isHidden = !model.showsLessonTools
        probePredictionRow.isHidden = !model.showsPrediction
        probeCompact.isHidden = !model.showsTools
        probeCompact.text = model.compactReadout
        probePrompt.text = model.prompt
        probeVortexControl.selectedSegmentIndex = renderer.state.lab.vortex.rawValue
        probePinButton.isEnabled = model.canPin
        probeReadout.text = model.readout
        probePinned.text = model.pinnedReadout
        probeComparison.text = model.comparison
        probeAdvanceButton.setTitle(model.advanceTitle, for: .normal)
        probeAdvanceButton.isHidden = !model.showsLessonTools || model.showsRetry
        probeAdvanceButton.isEnabled = model.canAdvance
        probeCalculationSwitch.isOn = model.showsCalculation
        probeCalculation.isHidden = !model.showsCalculation
        probeCalculation.text = model.calculation
        probeRetryRow.isHidden = !model.showsRetry
        probeRetryFeedback.isHidden = !model.showsRetry
        probeRetryFeedback.text = model.retryFeedback
        probeSpeedLockSwitch.isOn = model.speedLocked; probeCurlLockSwitch.isOn = model.curlLocked
        probeSpeedLockSwitch.isEnabled = model.canLockScales || model.speedLocked
        probeCurlLockSwitch.isEnabled = model.canLockScales || model.curlLocked
        probeScaleSummary.text = model.scaleSummary
        canvasAccessibility.accessibilityCustomActions = model.showsTools ? [
            ("left", SIMD2<Int32>(-1, 0)), ("right", SIMD2(1, 0)), ("up", SIMD2(0, -1)), ("down", SIMD2(0, 1))
        ].map { name, delta in
            UIAccessibilityCustomAction(name: "Move probe \(name)") { [weak self] _ in self?.renderer.moveProbe(by: delta) ?? false }
        } : nil
        canvasAccessibility.accessibilityValue = model.showsTools ? model.compactReadout : nil
        if layoutChanged { updateControlLayout() }
    }
    @objc private func toggleProbe() {
        dismissFreePlayPreview(); cancelPendingHolds(); clearTouches()
        renderer.setInspecting(probeInspectSwitch.isOn)
        refreshControls()
    }
    @objc private func predictProbeCore() { renderer.predictProbe(.core) }
    @objc private func predictProbeRim() { renderer.predictProbe(.rim) }
    @objc private func jumpProbeCore() { renderer.jumpProbe(to: .core) }
    @objc private func jumpProbeRim() { renderer.jumpProbe(to: .rim) }
    @objc private func pinProbe() { clearTouches(); renderer.pinProbe(); refreshControls() }
    @objc private func advanceProbe() { renderer.advanceProbeStage() }
    @objc private func toggleProbeCalculation() { renderer.setProbeCalculation(probeCalculationSwitch.isOn) }
    @objc private func predictClockwise() { renderer.predictRotation(.clockwise) }
    @objc private func predictAnticlockwise() { renderer.predictRotation(.anticlockwise) }
    @objc private func toggleSpeedLock() { renderer.setScaleLock(.speed, locked: probeSpeedLockSwitch.isOn) }
    @objc private func toggleCurlLock() { renderer.setScaleLock(.curl, locked: probeCurlLockSwitch.isOn) }
    @objc private func changeProbeVortex() {
        guard let vortex = ProbeVortex(rawValue: probeVortexControl.selectedSegmentIndex) else { return }
        renderer.setProbeVortex(vortex)
    }

    @objc private func updateAppearance() {
        hud.effect = UIAccessibility.isReduceTransparencyEnabled ? nil : UIBlurEffect(style: .systemMaterial)
        hud.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .systemBackground : .clear
    }

    @objc private func updateTextSize() { refreshControls() }

    /// On a phone with large text the view choice becomes an icon, so the experiment title keeps readable lines
    /// and the instruments keep room to scroll. VoiceOver hears the same label and value.
    private func refreshViewButton() {
        let view = renderer.state.workspaceView
        let phone = traitCollection.verticalSizeClass == .compact || traitCollection.horizontalSizeClass == .compact
        let compact = phone && traitCollection.preferredContentSizeCategory > .extraLarge
        let title = compact ? nil : view.title + "\u{00A0}▾"
        // Layout calls this, and writing a configuration asks for layout again: write only a change.
        guard viewMenuButton.configuration?.title != title || viewMenuButton.largeContentTitle != view.title else { return }
        viewMenuButton.configuration?.title = title; viewMenuButton.setTitle(title, for: .normal)
        let icon = [WorkspaceView.explore: "hand.draw", .learn: "questionmark.circle", .investigate: "magnifyingglass"][view]!
        viewMenuButton.configuration?.image = compact ? UIImage(systemName: icon) : nil
        viewMenuButton.showsLargeContentViewer = compact; viewMenuButton.largeContentTitle = view.title
    }

    private func updateControlLayout() {
        guard renderer != nil else { return }
        refreshViewButton()
        let safe = metalView.safeAreaLayoutGuide.layoutFrame
        guard safe.width > 32, safe.height > 32 else { return }
        let text = LabPanelModel.wideEquation(renderer.state, width: safe.width)
        layers.isHidden = text == nil
        equation.isHidden = text == nil
        equation.text = text
        // A physical experiment has its own canvas, laid out like a lesson's beside or above the controls.
        let lesson = renderer.state.mode.experiment != nil || renderer.state.showsPhysical || renderer.state.prescribed.shows
        let landscape = safe.width > safe.height
        let width: CGFloat
        if lesson {
            width = landscape ? min(safe.width * 0.6, max(safe.width * 0.4, 280)) - 24 : safe.width - 32
        } else { width = min(360, safe.width - 32) }
        hudWidth?.constant = width
        let pinnedHeight = pinnedStack.systemLayoutSizeFitting(CGSize(width: width - 24, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let height: CGFloat
        if renderer.state.panelsHidden {
            // Hide panels: only the toolbar (transport, view choice, Show panels) stays over the canvas.
            height = min(safe.height - 32, pinnedHeight + 24)
        } else if lesson {
            height = landscape ? safe.height - 32 : min(safe.height * 0.6, max(safe.height * 0.4, pinnedHeight + (traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 140 : 72)))
        } else { height = min(safe.height - 32, max(pinnedHeight + 100, safe.height * 0.65)) }
        hudHeight?.constant = height
        let available = landscape
            ? CGRect(x: safe.minX, y: safe.minY, width: max(1, safe.width - width - 32), height: safe.height)
            : CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: max(1, safe.height - height - 32))
        if lesson {
            let side = min(available.width, available.height)
            canvasAccessibility.frame = CGRect(x: available.midX - side / 2, y: available.midY - side / 2, width: side, height: side)
            canvasAccessibility.isHidden = false
            if renderer.lessonAvailableRect != available { renderer.lessonAvailableRect = available }
        } else {
            canvasAccessibility.frame = available
            canvasAccessibility.isHidden = freePlayPreview == nil && !renderer.state.lab.isInspecting
            if let preview = freePlayPreview {
                preview.artworkAvailableFrame = metalView.convert(available, to: preview)
            }
            if renderer.lessonAvailableRect != nil { renderer.lessonAvailableRect = nil }
        }
    }
    @objc private func singleStep() { renderer.requestSingleStep() }
    @objc private func restart() {
        dismissFreePlayPreview()
        clearTouches()
        renderer.restartCurrentSimulation()
        refreshControls()
    }
    @objc private func changeStartingOutline() {
        renderer.setStartingOutline(startingOutlineSwitch.isOn)
    }
    @objc private func changeOverlay() {
        dismissFreePlayPreview()
        renderer.setDisplayOptions(DisplayOptions(arrows: overlaySwitches[0].isOn, particles: overlaySwitches[1].isOn, trails: overlaySwitches[2].isOn)); refreshControls()
    }
    @objc private func toggleAbout() { aboutText.isHidden.toggle(); updateControlLayout() }
    private func refreshTransport() {
        let state = renderer.state
        if startingOutlineRow.isHidden == state.offersStartingOutline {
            startingOutlineRow.isHidden = !state.offersStartingOutline
        }
        startingOutlineSwitch.isEnabled = state.canToggleStartingOutline
        startingOutlineSwitch.isOn = state.startingOutlineEnabled
        if stepLabel.text != state.status { stepLabel.text = state.status }
        let title = state.transportPaused ? (state.mode.experiment != nil && state.stepCount == 0 ? "Run" : "Resume") : "Pause"
        if pauseButton.title(for: .normal) != title {
            pauseButton.setTitle(title, for: .normal)
        }
        let pauseLabel = state.transportPaused ? "Resume simulation" : "Pause simulation"
        if pauseButton.accessibilityLabel != pauseLabel { pauseButton.accessibilityLabel = pauseLabel }
        if pauseButton.isEnabled == state.transportFinished { pauseButton.isEnabled = !state.transportFinished }
        if stepButton.isEnabled != state.transportCanStep { stepButton.isEnabled = state.transportCanStep }
        let restartTitle = state.transportResetsFluid ? "Reset fluid" : "Restart"
        if restartButton.title(for: .normal) != restartTitle { restartButton.setTitle(restartTitle, for: .normal) }
        let restartLabel = state.transportResetsFluid ? "Reset fluid" : "Restart experiment"
        if restartButton.accessibilityLabel != restartLabel { restartButton.accessibilityLabel = restartLabel }
        if lastComplete != state.complete { lastComplete = state.complete; updateControlLayout() }
    }

    private func selectWorkspaceView(_ value: WorkspaceView) {
        dismissFreePlayPreview()
        renderer.setWorkspaceView(value)
        refreshControls()
        updateControlLayout()
    }
    @objc private func toggleHidePanels() {
        renderer.setPanelsHidden(!renderer.state.panelsHidden)
        refreshControls()
        updateControlLayout()
    }
    private func refreshControls() {
        for (field, button) in fieldButtons {
            let selected = renderer.state.field == field
            button.setTitle(selected ? "✓ \(fieldTitle(field))" : fieldTitle(field), for: .normal)
            button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(selected ? .semibold : .regular)
            button.layer.borderWidth = selected ? 2 : 0
            button.layer.borderColor = view.tintColor.cgColor
            button.tintColor = selected ? view.tintColor : .label
            button.accessibilityLabel = fieldTitle(field)
            button.accessibilityValue = selected ? "Selected" : "Not selected"
        }
        refreshTransport()
        let state = renderer.state
        refreshViewButton()
        viewMenuButton.accessibilityValue = state.workspaceView.title
        viewMenuButton.accessibilityHint = WorkspaceView.allCases.map(\.help).joined(separator: " ")
        viewMenuButton.isHidden = state.mode.is3D
        viewMenuButton.menu = UIMenu(title: "View", children: WorkspaceView.allCases.map { item in
            UIAction(title: item.title, identifier: UIAction.Identifier("vision.view.\(item.identifier)"),
                     state: item == state.workspaceView ? .on : .off) { [weak self] _ in self?.selectWorkspaceView(item) }
        })
        hidePanelsButton.configuration?.image = UIImage(systemName: state.panelsHidden ? "rectangle.on.rectangle" : "rectangle.dashed")
        hidePanelsButton.accessibilityLabel = "Hide panels"
        hidePanelsButton.accessibilityValue = state.panelsHidden ? "On" : "Off"
        if controlsScroll.isHidden != state.panelsHidden { controlsScroll.isHidden = state.panelsHidden; view.setNeedsLayout() }
        experimentSelector.setTitle(state.mode.title + "\u{00A0}▾", for: .normal)
        experimentSelector.menu = UIMenu(title: "Experiments", children: SimulationMode.twoDimensionalModes.map { mode in
            UIAction(title: mode.title, image: experimentThumbnails[mode.thumbnailName], state: mode == state.mode ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.dismissFreePlayPreview()
                self.clearTouches()
                self.renderer.selectMode(mode)
                self.refreshControls()
            }
        })
        lessonStack.isHidden = state.mode == .freePlay
        if let lesson = state.mode.experiment {
            question.text = lesson.question; notice.text = lesson.notice; adjustmentLabel.text = lesson.adjustmentTitle
            adjustmentSelector.setTitle(state.adjustment!.title + " ▾", for: .normal); adjustmentSelector.accessibilityLabel = lesson.adjustmentTitle
            adjustmentSelector.menu = UIMenu(children: lesson.choices.map { adjustment in
                UIAction(title: adjustment.title, state: adjustment == state.adjustment ? .on : .off) { [weak self] _ in
                    self?.clearTouches(); self?.renderer.setExperimentAdjustment(adjustment); self?.refreshControls()
                }
            })
        }
        colourLegend.field = state.field
        explanation.text = state.field.explanation; legend.text = state.field.legend + "\n" + state.field.scaleNote
        refreshProbeControls()
        refreshLabPanel()
        for (toggle, value) in zip(overlaySwitches, [state.displayOptions.arrows, state.displayOptions.particles, state.displayOptions.trails]) { toggle.isOn = value }
        overlaySwitches[2].isEnabled = state.displayOptions.particles
        tuningButton.isHidden = state.mode != .freePlay || state.prescribed.shows; tuningStack.isHidden = tuningButton.isHidden || !isTuningExpanded
        refreshTuningValues()
        updateControlLayout()
    }

    @objc private func toggleTuning(_ sender: UIButton) {
        isTuningExpanded.toggle()
        tuningStack.isHidden = !isTuningExpanded
        tuningButton.setTitle(isTuningExpanded ? "Hide Tuning" : "Show Tuning", for: .normal)
        refreshControls()
    }

    @objc private func changeTuning(_ sender: UISlider) {
        dismissFreePlayPreview()
        guard let control = TuningControl(rawValue: sender.tag) else { return }
        renderer.setTuningPosition(sender.value, for: control)
        refreshTuningValues()
    }

    private func refreshTuningValues() {
        for control in TuningControl.allCases {
            let position = renderer.state.tuning.position(for: control)
            tuningSliders[control]?.value = position
            let value = "\(Int((position * 100).rounded()))%"
            tuningValues[control]?.text = value
            tuningSliders[control]?.accessibilityValue = value
        }
    }

    @objc private func selectField(_ sender: UIButton) {
        guard let field = DisplayField(rawValue: sender.tag) else { return }
        dismissFreePlayPreview()
        renderer.selectField(field)
        refreshControls()
    }

    @objc private func pauseFromHUD(_ sender: UIButton) {
        dismissFreePlayPreview()
        cancelPendingHolds()
        clearTouches()
        renderer.togglePause()
        refreshControls()
    }

    private func isHUDTouch(_ touch: UITouch) -> Bool {
        var touchedView = touch.view
        while let candidate = touchedView {
            if candidate === hud || candidate === layers { return true }
            touchedView = candidate.superview
        }
        return hud.bounds.contains(touch.location(in: hud))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !isHUDTouch(touch)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var prefersStatusBarHidden: Bool {
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateControlLayout()
        guard renderer != nil, metalView.bounds.size != lastCanvasSize else { return }
        lastCanvasSize = metalView.bounds.size
        cancelPendingHolds()
        for touch in touchOrder {
            let location = touch.location(in: metalView)
            positions[touch] = location
            previousPositions[touch] = location
            startPositions[touch] = location
        }
        renderer.clearInput()
        // A continuing contact starts with zero displacement at its new location.
        submitTouches()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()

        print("Got Memory Warning")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if renderer.state.canvasToolActive, !renderer.state.probeOwnsInput {
            // Lab tools take one finger: it selects, places or drags instead of stirring.
            guard labTouch == nil, let touch = touches.first(where: { !isHUDTouch($0) }) else { return }
            dismissFreePlayPreview()
            if renderer.labPointer(.began, atPointYDown: touch.location(in: metalView), in: metalView) { labTouch = touch }
            return
        }
        guard renderer.state.acceptsInput else { return }
        for touch in touches where !isHUDTouch(touch) {
            dismissFreePlayPreview()
            if positions[touch] == nil {
                touchOrder.append(touch)
            }
            let location = touch.location(in: metalView)
            positions[touch] = location
            previousPositions[touch] = location
            startPositions[touch] = location
            let hold = DispatchWorkItem { [weak self, weak touch] in
                guard let self = self, let touch = touch, self.positions[touch] != nil, self.renderer.state.acceptsInput else { return }
                self.pendingHolds.removeValue(forKey: touch)
                self.activeTouches.insert(touch)
                self.submitTouches()
            }
            pendingHolds[touch] = hold
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: hold)
        }
        submitTouches()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let labTouch, touches.contains(labTouch) {
            renderer.labPointer(.moved, atPointYDown: labTouch.location(in: metalView), in: metalView)
            return
        }
        guard renderer.state.acceptsInput else { return }
        for touch in touches where positions[touch] != nil {
            let location = touch.location(in: metalView)
            let start = startPositions[touch] ?? location
            if !activeTouches.contains(touch) && hypot(location.x - start.x, location.y - start.y) >= 3 {
                pendingHolds.removeValue(forKey: touch)?.cancel()
                activeTouches.insert(touch)
                previousPositions[touch] = start
            } else if activeTouches.contains(touch) {
                previousPositions[touch] = positions[touch]
            }
            positions[touch] = location
        }
        submitTouches()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        removeTouches(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        renderer.clearInput()
        removeTouches(touches)
    }

    private func removeTouches(_ touches: Set<UITouch>) {
        if let labTouch, touches.contains(labTouch) {
            self.labTouch = nil
            renderer.labPointer(.ended, atPointYDown: labTouch.location(in: metalView), in: metalView)
        }
        for touch in touches {
            pendingHolds.removeValue(forKey: touch)?.cancel()
            activeTouches.remove(touch)
            startPositions.removeValue(forKey: touch)
            positions.removeValue(forKey: touch)
            previousPositions.removeValue(forKey: touch)
        }
        touchOrder.removeAll { touches.contains($0) }
        submitTouches()
    }

    private func submitTouches() {
        guard renderer.state.acceptsInput else { renderer.clearInput(); return }
        let contacts = touchOrder.compactMap { touch -> FluidContact? in
            guard activeTouches.contains(touch) else { return nil }
            guard let location = positions[touch] else { return nil }
            let previous = previousPositions[touch] ?? location
            return FluidContact(position: SIMD2<Float>(Float(location.x), Float(location.y)),
                                impulse: SIMD2<Float>(Float(location.x - previous.x), Float(location.y - previous.y)))
        }
        renderer.updateTouchInteraction(contacts: contacts, in: metalView)
    }

    @objc func changeSource() {
        guard !renderer.state.inactive, !renderer.state.canvasToolActive else { return }
        cancelPendingHolds()
        dismissFreePlayPreview()
        renderer.nextSlab()
        refreshControls()
    }

    @objc final func doubleTap() {
        guard !renderer.state.inactive, !renderer.state.canvasToolActive else { return }
        dismissFreePlayPreview()
        cancelPendingHolds()
        clearTouches()
        renderer.togglePause()
        refreshControls()
    }

    @objc private func singleTap(_ recognizer: UITapGestureRecognizer) {
        if renderer.state.canvasToolActive, !renderer.state.probeOwnsInput { return }   // handled by the lab touch
        if renderer.state.probeOwnsInput {
            guard !hud.bounds.contains(recognizer.location(in: hud)) else { return }
            dismissFreePlayPreview()
            renderer.selectProbe(atPointYDown: recognizer.location(in: metalView), in: metalView)
            return
        }
        guard renderer.state.acceptsInput else { return }
        let point = recognizer.location(in: metalView)
        guard !hud.bounds.contains(recognizer.location(in: hud)) else { return }
        dismissFreePlayPreview()
        renderer.enqueueTap(at: SIMD2<Float>(Float(point.x), Float(point.y)), in: metalView)
    }

    private func cancelPendingHolds() {
        for hold in pendingHolds.values { hold.cancel() }
        pendingHolds.removeAll()
    }

    private func clearTouches() {
        cancelPendingHolds()
        touchOrder.removeAll()
        positions.removeAll()
        previousPositions.removeAll()
        startPositions.removeAll()
        activeTouches.removeAll()
        renderer.clearInput()
    }

    @objc final func willResignActive() {
        freePlayPreview?.playback.setActive(false)
        clearTouches()
        renderer.resignActive()
    }

    @objc final func didBecomeActive() {
        freePlayPreview?.playback.setActive(true)
        renderer.becomeActive()
        refreshControls()
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        return UIFont.systemFont(ofSize: pointSize, weight: weight)
    }
}

private final class ColourLegendView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var field: DisplayField = .density { didSet { update() } }
    private func update() {
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = field.palette.map { UIColor(red: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: 1).cgColor }
        gradient.startPoint = CGPoint(x: 0, y: 0.5); gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer.borderWidth = 1; layer.borderColor = UIColor.label.cgColor
    }
    override func layoutSubviews() { super.layoutSubviews(); update() }
}
