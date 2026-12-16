import Foundation

// Fluid Lab B4/C3: a declarative description of the grid, path, loop and style panels, shared by the Mac and
// iOS controllers. Pure value types; each platform renders the items with native controls and sends actions back.

struct LabPanelButton: Equatable, Sendable {
    let id: String
    let title: String
    var accessibilityLabel: String?
    var enabled = true
}

enum LabPanelItem: Equatable, Sendable {
    case heading(id: String, text: String)
    /// Wrapping text; `prominent` uses the prompt style.
    case text(id: String, text: String, prominent: Bool)
    case toggle(id: String, title: String, on: Bool, enabled: Bool)
    /// Mutually exclusive options. Compact choices render as a segmented control; others as one button per option,
    /// identified `id.index`, with "✓ " before the selected title.
    case choice(id: String, label: String, titles: [String], selected: Int?, compact: Bool)
    case buttons(id: String, [LabPanelButton])

    var id: String {
        switch self {
        case .heading(let id, _), .text(let id, _, _), .toggle(let id, _, _, _), .choice(let id, _, _, _, _), .buttons(let id, _): return id
        }
    }
    /// Identity of the native control this item needs; values may change without rebuilding it.
    var structure: String {
        switch self {
        case .heading(let id, _): return "h:" + id
        case .text(let id, _, let prominent): return "t:\(id):\(prominent)"
        case .toggle(let id, _, _, _): return "s:" + id
        case .choice(let id, _, let titles, _, let compact): return "c:\(id):\(compact):" + titles.joined(separator: "|")
        case .buttons(let id, let buttons): return "b:\(id):" + buttons.map(\.id).joined(separator: "|")
        }
    }
}

struct LabPanelSection: Equatable, Sendable {
    let id: String
    let items: [LabPanelItem]
}

enum LabPanelAction: Equatable, Sendable {
    case toggle(String, Bool)
    case choose(String, Int)
    case press(String)
}

struct LabPanelModel: Equatable, Sendable {
    let sections: [LabPanelSection]
    var structure: [String] { sections.flatMap { section in ["section:" + section.id] + section.items.map(\.structure) } }

    static let seedNudge: Float = 8
    static let loopNudge: Float = 4
    static let loopResize: Float = 2

    init(state: SimulationState) {
        var sections: [LabPanelSection] = []
        let lessonActive = !state.resetting && !state.inactive
        if state.offersGrid { sections.append(Self.grid(state, enabled: lessonActive)) }
        if state.offersPaths { sections.append(Self.paths(state, enabled: lessonActive)) }
        if state.offersLoop { sections.append(Self.loop(state, enabled: lessonActive)) }
        if state.offersStyles {
            sections.append(LabPanelSection(id: "lab.style", items: [
                .heading(id: "lab.style.heading", text: "Field style"),
                .choice(id: "lab.style.choice", label: "Field style", titles: DisplayStyle.allCases.map(\.title),
                        selected: state.style.rawValue, compact: true),
                .text(id: "lab.style.explanation", text: state.style.explanation, prominent: false)
            ]))
        }
        self.sections = sections
    }

    private static func grid(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let shape = state.shape
        var items: [LabPanelItem] = [
            .heading(id: "lab.grid.heading", text: LabToolCopy.gridHeading),
            .text(id: "lab.grid.question", text: LabToolCopy.gridQuestion, prominent: false),
            .toggle(id: "lab.grid.show", title: "Show material grid", on: shape.showsGrid, enabled: true)
        ]
        guard shape.showsGrid else { return LabPanelSection(id: "lab.grid", items: items) }
        items += [
            .toggle(id: "lab.grid.select", title: "Select cell by clicking or tapping", on: shape.selectingCell, enabled: enabled),
            .buttons(id: "lab.grid.cell", [
                LabPanelButton(id: "lab.grid.cell.left", title: "◀", accessibilityLabel: "Select cell to the left", enabled: shape.cell.x > 0),
                LabPanelButton(id: "lab.grid.cell.right", title: "▶", accessibilityLabel: "Select cell to the right", enabled: shape.cell.x < Int32(MaterialLattice.cells - 1)),
                LabPanelButton(id: "lab.grid.cell.up", title: "▲", accessibilityLabel: "Select cell above", enabled: shape.cell.y > 0),
                LabPanelButton(id: "lab.grid.cell.down", title: "▼", accessibilityLabel: "Select cell below", enabled: shape.cell.y < Int32(MaterialLattice.cells - 1))
            ]),
            .text(id: "lab.grid.help", text: LabToolCopy.gridSelectHelp, prominent: false),
            .text(id: "lab.grid.prompt", text: LabToolCopy.gridPrompt, prominent: true),
            .choice(id: "lab.grid.predict", label: "Prediction", titles: ShapePrediction.allCases.map(\.title),
                    selected: shape.prediction?.rawValue, compact: false)
        ]
        guard shape.prediction != nil else { return LabPanelSection(id: "lab.grid", items: items) }
        items.append(.text(id: "lab.grid.readout", text: LabToolCopy.gridReadout(shape, step: state.stepCount), prominent: false))
        let feedback = LabToolCopy.gridFeedback(shape)
        if !feedback.isEmpty { items.append(.text(id: "lab.grid.feedback", text: feedback, prominent: false)) }
        items.append(.toggle(id: "lab.grid.why", title: "Why?", on: shape.showsWhy, enabled: true))
        if shape.showsWhy { items.append(.text(id: "lab.grid.whyText", text: LabToolCopy.gridWhy, prominent: false)) }
        items.append(.toggle(id: "lab.grid.calculation", title: "Show calculation", on: shape.showsCalculation, enabled: true))
        if shape.showsCalculation {
            items.append(.text(id: "lab.grid.calculationText", text: LabToolCopy.gridCalculation(shape.result.value), prominent: false))
        }
        return LabPanelSection(id: "lab.grid", items: items)
    }

    private static func paths(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let paths = state.paths
        var items: [LabPanelItem] = [
            .heading(id: "lab.paths.heading", text: LabToolCopy.pathsHeading),
            .text(id: "lab.paths.question", text: LabToolCopy.pathsQuestion, prominent: false),
            .toggle(id: "lab.paths.streamline", title: "Dashed streamline (velocity now)", on: paths.showsStreamline, enabled: true),
            .toggle(id: "lab.paths.trail", title: "Solid trail (one marker's history)", on: paths.showsTrail, enabled: true)
        ]
        guard state.showsPaths else { return LabPanelSection(id: "lab.paths", items: items) }
        items += [
            .toggle(id: "lab.paths.place", title: "Place seed by clicking or tapping", on: paths.placingSeed, enabled: enabled),
            .buttons(id: "lab.paths.seed", [
                LabPanelButton(id: "lab.paths.seed.left", title: "◀", accessibilityLabel: "Move seed left", enabled: enabled),
                LabPanelButton(id: "lab.paths.seed.right", title: "▶", accessibilityLabel: "Move seed right", enabled: enabled),
                LabPanelButton(id: "lab.paths.seed.up", title: "▲", accessibilityLabel: "Move seed up", enabled: enabled),
                LabPanelButton(id: "lab.paths.seed.down", title: "▼", accessibilityLabel: "Move seed down", enabled: enabled),
                LabPanelButton(id: "lab.paths.seed.reset", title: "Reset seed", enabled: enabled)
            ]),
            .text(id: "lab.paths.help", text: LabToolCopy.pathsSeedHelp, prominent: false),
            .text(id: "lab.paths.prompt", text: LabToolCopy.pathsPrompt, prominent: true),
            .choice(id: "lab.paths.predict", label: "Prediction", titles: PathPrediction.allCases.map(\.title),
                    selected: paths.prediction?.rawValue, compact: false)
        ]
        guard paths.prediction != nil else { return LabPanelSection(id: "lab.paths", items: items) }
        items.append(.text(id: "lab.paths.readout", text: LabToolCopy.pathReadout(paths), prominent: false))
        items.append(.toggle(id: "lab.paths.why", title: "Why?", on: paths.showsWhy, enabled: true))
        if paths.showsWhy { items.append(.text(id: "lab.paths.whyText", text: LabToolCopy.pathsWhy, prominent: false)) }
        items.append(.toggle(id: "lab.paths.calculation", title: "Show calculation", on: paths.showsCalculation, enabled: true))
        if paths.showsCalculation {
            items.append(.text(id: "lab.paths.calculationText", text: LabToolCopy.pathCalculation(paths.result.value), prominent: false))
        }
        return LabPanelSection(id: "lab.paths", items: items)
    }

    private static func loop(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let loop = state.loop
        var items: [LabPanelItem] = [
            .heading(id: "lab.loop.heading", text: LabToolCopy.loopHeading),
            .text(id: "lab.loop.question", text: LabToolCopy.loopQuestion, prominent: false),
            .toggle(id: "lab.loop.show", title: "Show circulation loop", on: loop.shows, enabled: true)
        ]
        guard loop.shows else { return LabPanelSection(id: "lab.loop", items: items) }
        items += [
            .choice(id: "lab.loop.preset", label: "Loop preset", titles: LoopPreset.allCases.map(\.title),
                    selected: loop.preset()?.rawValue, compact: true),
            .buttons(id: "lab.loop.move", [
                LabPanelButton(id: "lab.loop.move.left", title: "◀", accessibilityLabel: "Move loop left", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.right", title: "▶", accessibilityLabel: "Move loop right", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.up", title: "▲", accessibilityLabel: "Move loop up", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.down", title: "▼", accessibilityLabel: "Move loop down", enabled: enabled),
                LabPanelButton(id: "lab.loop.smaller", title: "−", accessibilityLabel: "Make loop smaller", enabled: enabled),
                LabPanelButton(id: "lab.loop.larger", title: "+", accessibilityLabel: "Make loop larger", enabled: enabled)
            ]),
            .text(id: "lab.loop.help", text: "Drag inside the loop to move it, drag its ring to resize it, or click or tap elsewhere to centre it there.", prominent: false),
            .text(id: "lab.loop.prompt", text: LabToolCopy.loopPrompt, prominent: true),
            .choice(id: "lab.loop.predict", label: "Prediction", titles: LoopPrediction.allCases.map(\.title),
                    selected: loop.prediction?.rawValue, compact: false)
        ]
        if loop.prediction != nil {
            items.append(.text(id: "lab.loop.readout", text: LabToolCopy.loopReadout(loop), prominent: false))
            let feedback = LabToolCopy.loopFeedback(loop, rotation: state.adjustment?.rotation)
            if !feedback.isEmpty { items.append(.text(id: "lab.loop.feedback", text: feedback, prominent: false)) }
            items.append(.choice(id: "lab.loop.resolution", label: "Measurement resolution", titles: LoopResolution.allCases.map(\.title),
                                 selected: loop.resolution.rawValue, compact: false))
            items.append(.toggle(id: "lab.loop.why", title: "Why?", on: loop.showsWhy, enabled: true))
            if loop.showsWhy { items.append(.text(id: "lab.loop.whyText", text: LabToolCopy.loopWhy, prominent: false)) }
            items.append(.toggle(id: "lab.loop.calculation", title: "Show calculation", on: loop.showsCalculation, enabled: true))
            if loop.showsCalculation {
                items.append(.text(id: "lab.loop.calculationText", text: LabToolCopy.loopCalculation(loop.result.value?.primary), prominent: false))
            }
        } else if !loop.circle.isValid() {
            items.append(.text(id: "lab.loop.readout", text: LabToolCopy.loopInvalid, prominent: false))
        }
        items.append(.toggle(id: "lab.loop.contours", title: "Curl contours (locked range)", on: loop.showsContours, enabled: true))
        if loop.showsContours { items.append(.text(id: "lab.loop.contourLegend", text: LabToolCopy.contourLegend(loop.contourExtent), prominent: false)) }
        return LabPanelSection(id: "lab.loop", items: items)
    }
}

extension ExperimentAdjustment {
    var rotation: RotationPair? { if case .rotation(let pair) = self { return pair }; return nil }
}

extension Renderer {
    /// Applies one panel action. Unknown identifiers are ignored.
    func perform(_ action: LabPanelAction) {
        let state = self.state
        switch action {
        case .toggle(let id, let on):
            switch id {
            case "lab.grid.show": setGridShown(on)
            case "lab.grid.select": setSelectingCell(on)
            case "lab.grid.why": setShapeWhy(on)
            case "lab.grid.calculation": setShapeCalculation(on)
            case "lab.paths.streamline": setStreamlineShown(on)
            case "lab.paths.trail": setTrailShown(on)
            case "lab.paths.place": setPlacingSeed(on)
            case "lab.paths.why": setPathWhy(on)
            case "lab.paths.calculation": setPathCalculation(on)
            case "lab.loop.show": setLoopShown(on)
            case "lab.loop.why": setLoopWhy(on)
            case "lab.loop.calculation": setLoopCalculation(on)
            case "lab.loop.contours": setContours(on)
            default: break
            }
        case .choose(let id, let index):
            switch id {
            case "lab.style.choice": if let value = DisplayStyle(rawValue: index) { setDisplayStyle(value) }
            case "lab.grid.predict": if let value = ShapePrediction(rawValue: index) { predictShape(value) }
            case "lab.paths.predict": if let value = PathPrediction(rawValue: index) { predictPath(value) }
            case "lab.loop.predict": if let value = LoopPrediction(rawValue: index) { predictLoop(value) }
            case "lab.loop.preset": if let value = LoopPreset(rawValue: index) { applyLoopPreset(value) }
            case "lab.loop.resolution": if let value = LoopResolution(rawValue: index) { setLoopResolution(value) }
            default: break
            }
        case .press(let id):
            let cell = state.shape.cell, seed = state.paths.seed
            let step = LabPanelModel.seedNudge, move = LabPanelModel.loopNudge
            switch id {
            case "lab.grid.cell.left": selectGridCell(cell &+ SIMD2(-1, 0))
            case "lab.grid.cell.right": selectGridCell(cell &+ SIMD2(1, 0))
            case "lab.grid.cell.up": selectGridCell(cell &+ SIMD2(0, -1))
            case "lab.grid.cell.down": selectGridCell(cell &+ SIMD2(0, 1))
            case "lab.paths.seed.left": _ = placeSeed(seed + SIMD2(-step, 0))
            case "lab.paths.seed.right": _ = placeSeed(seed + SIMD2(step, 0))
            case "lab.paths.seed.up": _ = placeSeed(seed + SIMD2(0, -step))
            case "lab.paths.seed.down": _ = placeSeed(seed + SIMD2(0, step))
            case "lab.paths.seed.reset": resetSeed()
            case "lab.loop.move.left": moveLoop(by: SIMD2(-move, 0))
            case "lab.loop.move.right": moveLoop(by: SIMD2(move, 0))
            case "lab.loop.move.up": moveLoop(by: SIMD2(0, -move))
            case "lab.loop.move.down": moveLoop(by: SIMD2(0, move))
            case "lab.loop.smaller": resizeLoop(by: -LabPanelModel.loopResize)
            case "lab.loop.larger": resizeLoop(by: LabPanelModel.loopResize)
            default: break
            }
        }
    }
}
