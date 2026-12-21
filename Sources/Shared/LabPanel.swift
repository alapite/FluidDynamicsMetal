import CoreGraphics
import Foundation

// Fluid Lab B4/C3: a declarative description of the grid, path, loop and style panels, shared by the Mac and
// iOS controllers. Pure value types; each platform renders the items with native controls and sends actions back.

struct LabPanelButton: Equatable, Sendable {
    let id: String
    let title: String
    var accessibilityLabel: String?
    var enabled = true
}

/// One line of a panel plot; nil values are gaps.
struct LabPlotSeries: Equatable, Sendable {
    let name: String
    let values: [Double?]
    var dashed = false
    /// A plot whose series include a linear one uses a linear vertical axis (signed values, profiles).
    var linear = false
    var coordinates: [Double]?
    var cursor: Double?
}

enum LabPanelItem: Equatable, Sendable {
    case expression(id: String, label: String, value: String)
    case diagram(OperatorDiagram)
    case heading(id: String, text: String)
    /// Wrapping text; `prominent` uses the prompt style.
    case text(id: String, text: String, prominent: Bool)
    case toggle(id: String, title: String, on: Bool, enabled: Bool)
    /// Mutually exclusive options. Compact choices render as a segmented control; others as one button per option,
    /// identified `id.index`, with "✓ " before the selected title.
    case choice(id: String, label: String, titles: [String], selected: Int?, compact: Bool)
    case buttons(id: String, [LabPanelButton])
    /// A small logarithmic line plot. `summary` is its complete text alternative.
    case plot(id: String, title: String, xLabels: [String], series: [LabPlotSeries], summary: String)

    var id: String {
        switch self {
        case .expression(let id,_,_): return id
        case .diagram(let d): return d.glyph == 3 ? "vision.operators.comparison" : "vision.operators.diagram"
        case .heading(let id, _), .text(let id, _, _), .toggle(let id, _, _, _), .choice(let id, _, _, _, _), .buttons(let id, _),
             .plot(let id, _, _, _, _): return id
        }
    }
    /// Identity of the native control this item needs; values may change without rebuilding it.
    var structure: String {
        switch self {
        case .expression: return "expression:"+id
        case .diagram: return id
        case .heading(let id, _): return "h:" + id
        case .text(let id, _, let prominent): return "t:\(id):\(prominent)"
        case .toggle(let id, _, _, _): return "s:" + id
        case .choice(let id, _, let titles, _, let compact): return "c:\(id):\(compact):" + titles.joined(separator: "|")
        case .buttons(let id, let buttons): return "b:\(id):" + buttons.map(\.id).joined(separator: "|")
        case .plot(let id, _, _, _, _): return "p:" + id
        }
    }
}

struct LabPanelSection: Equatable, Sendable {
    let id: String
    let items: [LabPanelItem]
}

enum LabPanelAction: Equatable, Sendable {
    case edit(String,String)
    case toggle(String, Bool)
    case choose(String, Int)
    case press(String)
}

struct LabPanelModel: Equatable, Sendable {
    static func wideEquation(_ state: SimulationState, width: CGFloat) -> String? {
        guard width >= 960, state.workspaceView == .investigate, !state.panelsHidden,
              state.supports(.probe) else { return nil }
        return "u = u* − ∇p    ·    ω = vₓ − uᵧ"
    }
    let sections: [LabPanelSection]
    var structure: [String] { sections.flatMap { section in ["section:" + section.id] + section.items.map(\.structure) } }

    static let seedNudge: Float = 8
    static let loopNudge: Float = 4
    static let loopResize: Float = 2

    init(state: SimulationState) {
        var sections: [LabPanelSection] = []
        let lessonActive = !state.resetting && !state.inactive
        if state.panelsHidden && !state.mode.is3D {
            self.sections = []
            return
        }
        if state.prescribed.shows {
            self.sections = [Self.prescribed(state.prescribed)]
            return
        }
        if state.showsPhysical {
            // The physical experiment replaces the canvas; Free Play's tools wait until it closes.
            self.sections = [Self.physical(state)]
            return
        }
        if let input = Self.input(state) { sections.append(input) }
        if state.showsProbe && state.workspaceView == .investigate { sections.append(Self.operators(state)) }
        if state.workspaceView == .learn, let learn = Self.learn(state) { sections.append(learn) }
        if state.offersGrid { sections.append(Self.grid(state, enabled: lessonActive)) }
        if state.offersPaths { sections.append(Self.paths(state, enabled: lessonActive)) }
        if state.offersLoop { sections.append(Self.loop(state, enabled: lessonActive)) }
        if state.supports(.probe) && state.workspaceView == .investigate { sections.append(Self.history(state)) }
        if state.offersProjection { sections.append(Self.projection(state, enabled: lessonActive)) }
        if state.offersComparison { sections.append(Self.comparison(state, enabled: lessonActive)) }
        if state.offersPhysical { sections.append(Self.physical(state)) }
        if state.offersStyles {
            var status: [LabPanelItem] = []
            if state.style == .engraved {
                let hidden = state.science.enabled || state.displaysInks || state.labSession != .legacy2D || state.projectionCanvasStage != nil
                let title = hidden ? "Engraved hidden by the current field layer." : (state.licStatus.isEmpty ? "Pending display" : state.licStatus)
                status.append(.text(id:"vision.lic.quality",text:title,prominent:true))
            }
            sections.append(LabPanelSection(id: "lab.style", items: Self.inks(state) + Self.science(state) + [
                .heading(id: "lab.style.heading", text: "Field style"),
                .choice(id: "lab.style.choice", label: "Field style", titles: DisplayStyle.allCases.map(\.title),
                        selected: state.style.rawValue, compact: true),
                .text(id: "lab.style.explanation", text: state.style.explanation, prominent: false)
            ] + status))
        }
        self.sections = sections.filter { Self.visible($0.id, in: state) }
    }

    private static func inks(_ state: SimulationState) -> [LabPanelItem] {
        guard state.labSession == .legacy2D else { return [] }
        let playback = LabPanelItem.choice(id:"vision.playback.rate",label:"Playback · same step size",
                                            titles:["1×","½×","¼×"],selected:[1,2,4].firstIndex(of:state.playback.divisor),compact:true)
        guard state.mode == .freePlay else { return [playback] }
        let ink = state.inks
        var items: [LabPanelItem] = [playback,.toggle(id:"vision.ink.show",title:"Two inks",on:ink.release != nil,enabled:true)]
        if ink.failed { items.append(.text(id:"vision.ink.failure",text:"Unavailable: ink allocation failed. Toggle to retry.",prominent:false)) }
        guard let start = ink.release else { return items }
        var result = ink.totals.unavailable ? "Unavailable: ink readback failed." : "Pending"
        if let t = ink.totals.value, let id = ink.totals.id {
            let f = PhysicalFormat.number
            result = "Step \(id.step): A \(f(t.a)), B \(f(t.b)) dye × cells². Overlap: "+(t.overlap.map(f) ?? "unavailable — no dye")
        }
        items += [
            .text(id:"vision.ink.question",text:"Released at step \(start). Will separated ribbons overlap? Pause, predict, then release the pair. Run and stir.",prominent:false),
            .choice(id:"vision.ink.channel",label:"Brush",titles:["Turquoise A","Amber B"],selected:ink.channel,compact:true),
            .choice(id:"vision.ink.view",label:"Ink view",titles:["Together","A only","B only"],selected:state.displaysInks ? ink.view : nil,compact:true),
            .buttons(id:"vision.ink.actions",[.init(id:"vision.ink.ribbons",title:"Paired ribbons"),.init(id:"vision.ink.clear",title:"Clear inks")]),
            .text(id:"vision.ink.result",text:result,prominent:true),
            .text(id:"vision.ink.key",text:"Single channels: black 0 to white 1 dye, brighter values saturate. Overlap = 2Σmin(A,B)/Σ(A+B). A=1, B=3 gives 0.5 even together. Unequal amounts limit the score. The probe and history retain legacy dye. Resize or switching off clears both inks.",prominent:false)
        ]
        if ink.view == 0 {
            items += [
                .choice(id:"vision.ink.exposure",label:"Exposure",titles:["½","1","2"],selected:[Float(0.5),1,2].firstIndex(of:ink.exposure),compact:true),
                .choice(id:"vision.ink.bloom",label:"Bloom resolution",titles:["Off","Half","Quarter"],selected:[0,2,4].firstIndex(of:ink.bloom),compact:true),
                .text(id:"vision.ink.glow",text:ink.bloomFailed ? "Unavailable: bloom allocation failed. Choose a resolution to retry." : "Does a brighter ribbon contain more ink? Pause, predict, then double exposure. Only colour changes, not overlap. Half and quarter refer to grid resolution.",prominent:false)
            ]
        }
        return items
    }

    private static func science(_ state: SimulationState) -> [LabPanelItem] {
        guard state.supports(.probe), state.workspaceView == .investigate else { return [] }
        let s = state.science, i = state.scientificIndex, scale = s.scales[i]
        var items: [LabPanelItem] = [.toggle(id:"vision.fields.show",title:"Quantitative colour",on:s.enabled,enabled:true)]
        if s.failed { items.append(.text(id:"vision.fields.failure",text:"Unavailable: field allocation failed. Toggle to retry.",prominent:false)) }
        if s.preset != nil { items.append(.toggle(id:"vision.fields.preset",title:"Locked curl preset",on:true,enabled:true)) }
        guard s.enabled else { return items }
        let f = ProbeReading.number
        let peak = s.sampled?.generation == state.lab.snapshotGeneration ? s.peak : nil
        let extent = scale.fixed > 0 ? scale.fixed : (peak ?? 0)
        let signed = i != 0 && i != 2
        let units = ["dye","pressure relative to mean (solver units)","cells/step","1/step","1/step²"][i]
        let range = (signed ? "−"+f(extent) : "0")+" … "+f(extent)+" "+units
        let spacing = scale.spacing > 0 ? scale.spacing : extent/Float(1+scale.count/(signed ? 2 : 1))
        let clip = (peak ?? 0)>extent ? "Clipped: striped regions." : "No clipping."
        var text = "Pending"
        if let id = s.sampled, peak != nil {
            text = "Step \(id.step): \(range). \(clip) Plain linear colour overrides styles. "
            if extent == 0 { text += "Constant zero; no levels. " }
            if s.contours && extent > 0 { text += "Interval \(f(spacing)); positive solid, negative dashed. Up to 32 levels. " }
            if s.truncated { text += "Dense contours: labels omitted." }
        } else if s.sampled != nil { text = "Unavailable: scale readback failed." }
        items += [
            .text(id:"vision.fields.question",text:"Will the same colour mean the same speed after a step? Predict, then lock the scale and compare.",prominent:false),
            .choice(id:"vision.fields.quantity",label:"Quantity",titles:["Dye","Pressure","Speed","Curl","Okubo–Weiss W"],selected:i,compact:false),
            .text(id:"vision.fields.legend",text:text,prominent:true),
            .choice(id:"vision.fields.range",label:"Range",titles:["Auto","Lock","Manual"],selected:scale.mode,compact:true),
            .buttons(id:"vision.fields.bounds",[
                .init(id:"vision.fields.halve",title:"Range ÷ 2"),.init(id:"vision.fields.double",title:"Range × 2")]),
            .toggle(id:"vision.fields.contours",title:"Contour lines",on:s.contours,enabled:true)
        ]
        if s.contours {
            items.append(.choice(id:"vision.fields.levels",label:"Levels",titles:["4","8","12","Spacing"],selected:scale.spacing>0 ? 3 : scale.count/4-1,compact:true))
            if scale.spacing > 0 {
                items.append(.buttons(id:"vision.fields.interval",[
                    .init(id:"vision.fields.finer",title:"Interval ÷ 2"),.init(id:"vision.fields.coarser",title:"Interval × 2")]))
            }
        }
        if i == 4 {
            items.append(.text(id:"vision.fields.anatomy",text:"Where will this grid stretch? Predict, then show the material grid. For incompressible 2D flow W = (uₓ−vᵧ)² + (vₓ+uᵧ)² − ω². Orange positive: strain dominates. Blue negative: rotation dominates. Zero: neutral. Rigid spin at 0.1/step gives −0.04/step². Q = −W/4. Grey rim: no centred stencil. This is local, not a trajectory. Streamfunction unavailable: nonperiodic walls.",prominent:false))
        }
        return items
    }

    private static func history(_ state: SimulationState) -> LabPanelSection {
        let h = state.history, metric = h.metric
        var items: [LabPanelItem] = [.toggle(id: "vision.history.show", title: "Record flow histories", on: h.recording, enabled: true)]
        if h.failure { items.append(.text(id: "vision.history.failure", text: "Unavailable: history allocation failed. Toggle to retry.", prominent: false)) }
        if h.recording {
            let entries = h.entries, values = entries.map { h.value($0) }, valid = values.compactMap { $0 }
            let cursor = h.cursor ?? h.latest?.id.step
            let selected = entries.first { $0.id.step == cursor }
            func number(_ x: Double?) -> String { x.map(PhysicalFormat.number) ?? "gap" }
            func read(_ entry: FlowHistory.Entry?) -> String {
                guard let entry else { return "Step to begin" }
                return entry.pending ? "Pending" : number(h.value(entry))
            }
            let summary = "Step \(cursor.map(String.init) ?? "—"): \(read(selected)) \(metric.units). Min \(number(valid.min())) · latest \(read(h.latest)) · max \(number(valid.max()))."
            items += [
                .text(id: "vision.history.question", text: "Will spin fade faster than motion? Predict, then step and compare enstrophy (½Σω²) with energy (½Σ|u|²). Each cell has unit area.", prominent: true),
                .choice(id: "vision.history.metric", label: "Quantity", titles: HistoryMetric.allCases.map(\.title), selected: metric.rawValue, compact: false),
                .plot(id: "vision.history.plot", title: "\(metric.title) · \(metric.units)",
                      xLabels: ["Step \(entries.first?.id.step ?? 0)", "\(entries.last?.id.step ?? 0)"],
                      series: [LabPlotSeries(name: metric.title, values: values, linear: true,
                                             coordinates: entries.map { Double($0.id.step) }, cursor: cursor.map(Double.init))], summary: summary),
                .text(id: "vision.history.readout", text: summary, prominent: true),
                .buttons(id: "vision.history.actions", [
                    LabPanelButton(id: "vision.history.previous", title: "Previous", enabled: cursor != entries.first?.id.step),
                    LabPanelButton(id: "vision.history.next", title: "Next", enabled: cursor != h.latest?.id.step),
                    LabPanelButton(id: "vision.history.latest", title: "Latest", enabled: h.cursor != nil)
                ])
            ]
            var help = "Last 2,048 steps. Gaps mean no reliable sample. Turning recording off clears the plot."
            if metric == .area { help += " Show the grid and choose a cell. A new selection or release starts a new area series." }
            if metric == .meanDivergence || metric == .maxDivergence { help += " Corrected velocity, centred interior cells only." }
            if metric == .uniformity {
                let validBaseline = h.latest?.id.step == state.stepCount && (h.latest?.values?.variance ?? 0) > 0
                items.append(.buttons(id: "vision.history.reference", [
                    LabPanelButton(id: "vision.history.baseline", title: "Set dye baseline", enabled: validBaseline && state.userPaused)
                ]))
                help += " Pause on nonuniform dye. 1 − Var(c)/Var(c₀): halving variance scores 0.5. Numerical smoothing and dye loss also raise it. Injection or reset invalidates the baseline."
                help += h.baseline == nil ? " No baseline." : " Baseline variance \(number(h.baseline))."
            }
            items.append(.text(id: "vision.history.help", text: help, prominent: false))
        }
        return LabPanelSection(id: "vision.history", items: items)
    }

    private static func operators(_ state: SimulationState) -> LabPanelSection {
        var items: [LabPanelItem] = [.toggle(id: "vision.operators.show", title: "Magnify 3×3", on: state.magnifying, enabled: true)]
        if state.magnifying {
            let lab = state.lab
            let reading = lab.current.flatMap { $0.id == lab.snapshotID(step: state.stepCount) ? $0 : nil }
            let status = lab.unavailable ? "Unavailable: probe failed" : (lab.selection == nil ? "Select a cell" : "Pending")
            items.append(.text(id: "vision.operators.question",
                               text: "Which local rate is largest here? Predict, then move one cell right and compare.", prominent: true))
            if state.mode.experiment != nil {
                let names = ["Spin", "Area", "Shape"]
                items.append(.choice(id: "vision.operators.predict", label: "Largest rate", titles: names,
                                     selected: state.operatorPrediction, compact: true))
                guard let prediction = state.operatorPrediction else {
                    return LabPanelSection(id: "vision.operators", items: items)
                }
                var feedback = status
                if let s = reading?.stencil, let spin = reading?.spin {
                    let rates = [abs(spin), abs(s.divergence)/2, s.stretch]
                    let largest = rates.max()
                    let winners = rates.indices.filter { rates[$0] == largest }
                    let result = winners.map { names[$0] }.joined(separator: " / ")
                    feedback = "\(winners.contains(prediction) ? "Yes" : "Compare"): \(result). Wheel speed, isotropic radius rate and shape stretch (absolute, per step): " +
                        rates.map(ProbeReading.number).joined(separator: ", ")
                } else if reading != nil { feedback = "Unavailable: edge cell" }
                items.append(.text(id: "vision.operators.feedback", text: feedback, prominent: false))
            }
            items.append(.choice(id: "vision.operators.glyph", label: "Local effect", titles: ["Area", "Shape", "Pressure"],
                                 selected: state.operatorGlyph, compact: true))
            let diagram = OperatorDiagram(reading: reading, glyph: state.operatorGlyph)
            items.append(.diagram(diagram))
            items.append(.text(id: "vision.operators.caption", text: diagram.caption, prominent: false))
            items.append(.text(id: "vision.operators.values", text: reading?.operatorText ?? status, prominent: false))
            items.append(.choice(id: "vision.operators.term", label: "Equation term", titles: OperatorTerm.allCases.map(\.title),
                                 selected: state.operatorTerm.rawValue, compact: false))
            let term = state.traceUnavailable ? "Unavailable: stage allocation failed. Retry with Step." :
                (reading.map(state.operatorTerm.describe) ?? status)
            items.append(.text(id: "vision.operators.result", text: term, prominent: true))
            if state.operatorTerm == .correction {
                let comparison = OperatorDiagram(reading: reading, glyph: 3)
                items.append(.diagram(comparison))
                items.append(.text(id: "vision.operators.key", text: comparison.caption, prominent: false))
            }
        }
        return LabPanelSection(id: "vision.operators", items: items)
    }

    /// Lesson sections that carry that lesson's guided question (the Learn view).
    static func lessonQuestionSection(_ lesson: ExperimentID) -> String {
        switch lesson {
        case .advection: return "lab.paths"
        case .interactingVortices: return "lab.loop"
        case .dyeStretching: return "lab.grid"
        }
    }
    /// V1.4: which sections each view shows. Explore keeps everything Free Play always had (experiments and style);
    /// Learn one guided question; Investigate every layer, instrument and equation.
    static func visible(_ id: String, in state: SimulationState) -> Bool {
        if state.mode.is3D { return true }
        switch state.workspaceView {
        case .explore: return ["vision.input", "lab.physical", "lab.style"].contains(id)
        case .learn:
            if let lesson = state.mode.experiment { return id == "vision.input" || id == lessonQuestionSection(lesson) }
            return ["vision.input", "vision.learn"].contains(id)
        case .investigate: return id != "vision.learn"
        }
    }

    /// V1.4 Learn in Free Play: where does a vortex spin fastest? Uses the probe's same-step comparison.
    private static func learn(_ state: SimulationState) -> LabPanelSection? {
        guard state.mode == .freePlay else { return nil }
        var items: [LabPanelItem] = [
            .heading(id: "vision.learn.heading", text: LearnCopy.question),
            .text(id: "vision.learn.setup", text: LearnCopy.setup, prominent: false),
            .choice(id: "vision.learn.predict", label: "Prediction", titles: LearnCopy.choices,
                    selected: state.learnPrediction?.rawValue, compact: false)
        ]
        guard let prediction = state.learnPrediction else { return LabPanelSection(id: "vision.learn", items: items) }
        let lab = state.lab
        guard state.showsProbe, lab.comparisonIsSameStep, let a = lab.pinned, let b = lab.current, let ca = a.curl, let cb = b.curl else {
            items.append(.text(id: "vision.learn.progress", text: LearnCopy.progress, prominent: true))
            return LabPanelSection(id: "vision.learn", items: items)
        }
        items.append(.text(id: "vision.learn.answer", text: LearnCopy.answer(a: a, b: b, curlA: ca, curlB: cb, prediction: prediction), prominent: false))
        items.append(.text(id: "vision.learn.why", text: LearnCopy.why, prominent: false))
        return LabPanelSection(id: "vision.learn", items: items)
    }

    /// V1.2: which tool receives canvas input, a return-to-brush action and the last automatic change.
    private static func input(_ state: SimulationState) -> LabPanelSection? {
        let owners = state.availableInputOwners
        let probeFailure = state.supports(.probe) ? state.toolFailures[.probe] : nil
        guard owners.count > 1 || state.toolNotice != nil || probeFailure != nil else { return nil }
        var items: [LabPanelItem] = []
        if let notice = state.toolNotice { items.append(.text(id: "vision.input.notice", text: notice, prominent: true)) }
        // The probe has its own panel; its allocation failure is reported here.
        if let probeFailure { items.append(.text(id: "vision.probe.unavailable", text: probeFailure, prominent: false)) }
        if owners.count > 1 {
            items += [
                .choice(id: "vision.input.owner", label: "Canvas input", titles: owners.map(\.title),
                        selected: owners.firstIndex(of: state.inputOwner), compact: true),
                .text(id: "vision.input.help", text: state.inputOwner.help, prominent: false),
                .buttons(id: "vision.input.actions", [
                    LabPanelButton(id: "vision.input.brush", title: "Return to brush",
                                   accessibilityLabel: "Return canvas input to the brush", enabled: state.inputOwner != .brush)
                ])
            ]
        }
        return LabPanelSection(id: "vision.input", items: items)
    }
    private static func unavailable(_ state: SimulationState, _ tool: CanvasTool, id: String) -> [LabPanelItem] {
        state.unavailableReason(tool).map { [.text(id: id, text: $0, prominent: false)] } ?? []
    }

    private static func grid(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let shape = state.shape
        let fits = CanvasToolCapabilities.marginReason(.grid, grid: state.grid) == nil
        var items: [LabPanelItem] = [
            .heading(id: "lab.grid.heading", text: LabToolCopy.gridHeading),
            .text(id: "lab.grid.question", text: LabToolCopy.gridQuestion, prominent: false),
            .toggle(id: "lab.grid.show", title: "Show material grid", on: shape.showsGrid, enabled: fits || shape.showsGrid)
        ] + unavailable(state, .grid, id: "lab.grid.unavailable")
        guard shape.showsGrid else { return LabPanelSection(id: "lab.grid", items: items) }
        items += [
            .buttons(id: "lab.grid.release", [
                LabPanelButton(id: "vision.grid.release", title: "Release grid here",
                               accessibilityLabel: "Release the material grid again at its starting square at this step", enabled: enabled)
            ]),
            .text(id: "lab.grid.released", text: LabToolCopy.gridReleased(shape, layoutCells: state.mode.experiment == nil), prominent: false),
            .toggle(id: "lab.grid.select", title: "Select cell by clicking or tapping", on: shape.selectingCell, enabled: enabled),
            .buttons(id: "lab.grid.cell", [
                LabPanelButton(id: "lab.grid.cell.left", title: "◀", accessibilityLabel: "Select cell to the left", enabled: shape.cell.x > 0),
                LabPanelButton(id: "lab.grid.cell.right", title: "▶", accessibilityLabel: "Select cell to the right", enabled: shape.cell.x < Int32(MaterialLattice.cells - 1)),
                LabPanelButton(id: "lab.grid.cell.up", title: "▲", accessibilityLabel: "Select cell above", enabled: shape.cell.y > 0),
                LabPanelButton(id: "lab.grid.cell.down", title: "▼", accessibilityLabel: "Select cell below", enabled: shape.cell.y < Int32(MaterialLattice.cells - 1))
            ]),
            .text(id: "lab.grid.help", text: LabToolCopy.gridSelectHelp, prominent: false)
        ]
        if state.gridHasLesson {
            items += [
                .text(id: "lab.grid.prompt", text: LabToolCopy.gridPrompt, prominent: true),
                .choice(id: "lab.grid.predict", label: "Prediction", titles: ShapePrediction.allCases.map(\.title),
                        selected: shape.prediction?.rawValue, compact: false)
            ]
            guard shape.prediction != nil else { return LabPanelSection(id: "lab.grid", items: items) }
        }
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
            .toggle(id: "lab.paths.trail", title: "Solid trail (one marker's history)", on: paths.showsTrail, enabled: true),
            .toggle(id: "vision.streak.show", title: "Dotted streakline (continuous source)", on: paths.showsStreak, enabled: enabled)
        ] + unavailable(state, .paths, id: "lab.paths.unavailable")
        if paths.streakFailure {
            items.append(.text(id: "vision.streak.failure", text: "Unavailable: marker allocation failed. Toggle to retry.", prominent: false))
        }
        if paths.showsStreak, let start = paths.streakStart {
            items.append(.text(id: "vision.streak.count", text: "Source at step \(start) · Releases retained: \(min(1024, state.stepCount-start+1)). One marker per step, newest at the seed. Exits break the line.", prominent: false))
        }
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
            .text(id: "lab.paths.help", text: LabToolCopy.pathsSeedHelp, prominent: false)
        ]
        if state.pathsHaveLesson {
            items += [
                .text(id: "lab.paths.prompt", text: LabToolCopy.pathsPrompt, prominent: true),
                .choice(id: "lab.paths.predict", label: "Prediction", titles: PathPrediction.allCases.map(\.title),
                        selected: paths.prediction?.rawValue, compact: false)
            ]
            guard paths.prediction != nil else { return LabPanelSection(id: "lab.paths", items: items) }
        }
        items.append(.text(id: "lab.paths.readout", text: LabToolCopy.pathReadout(paths), prominent: false))
        if paths.showsStreak {
            items.append(.text(id: "vision.streak.why", text: "Turn the flow: will all three still agree? The dots join different ages now, not one particle’s past. At 2 cells/step, a three-step-old marker travels 6 cells in steady translation. Closely spaced dots are thinned.", prominent: false))
        }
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
        ] + unavailable(state, .loop, id: "lab.loop.unavailable")
        guard loop.shows else { return LabPanelSection(id: "lab.loop", items: items) }
        items.append(.toggle(id: "vision.polygon.show", title: "Edit polygon", on: loop.polygon != nil, enabled: enabled))
        if let polygon = loop.polygon {
            let n = polygon.points.count
            func button(_ id: String, _ title: String, _ active: Bool = true) -> LabPanelButton {
                LabPanelButton(id: "vision.polygon."+id, title: title, enabled: active && enabled)
            }
            let location = n == 0 ? "No vertices" : "Vertex \(polygon.selected+1)/\(n): \(ProbeReading.pair(polygon.points[polygon.selected])) cells from top left"
            items += [
                .text(id: "vision.polygon.help", text: "Will both spins cancel? Predict, then enclose them. Tap vertices or draw, then Close. Drag a corner or move the loop. Two-cell margin; 256 vertices.", prominent: false),
                .buttons(id: "vision.polygon.edit", [button("rectangle","Rectangle"),button("close","Close",!polygon.closed),
                                                       button("undo","Undo",n>0),button("clear","Clear")]),
                .text(id: "vision.polygon.status", text: location + (polygon.message.map { "\n"+$0 } ?? ""), prominent: false),
                .buttons(id: "vision.polygon.select", [button("next","Next vertex",n>0),button("shrink","Shrink",n>0),button("grow","Grow",n>0)])
            ]
            for (id, label) in [("vertex","Nudge vertex"), ("move","Translate loop")] {
                items.append(.text(id: "vision.polygon."+id+"Label", text: label+" · 1 cell", prominent: false))
                items.append(.buttons(id: "vision.polygon."+id, ["Left","Right","Up","Down"].map { button(id+$0,$0,n>0) }))
            }
            items.append(.choice(id: "lab.loop.resolution", label: "Coverage per cell", titles: ["Coarse 4×4","Medium 8×8","Fine 16×16"],
                                 selected: loop.resolution.rawValue, compact: false))
            var reading = polygon.closed ? (loop.result.unavailable ? "Unavailable: measurement failed" : "Pending") : "Open loop"
            if polygon.closed, let r = loop.result.value?.primary, let id = loop.result.id, id.step == state.stepCount {
                let f = LabToolCopy.fixed
                reading = "Step \(id.step) · anticlockwise · \(4 << r.resolution.rawValue)² subcells\n∮ u·dl = \(f(r.lineIntegral,5)); Σ ωA = \(f(r.areaIntegral,5)); absolute error \(f(r.discrepancy,5)) cells²/step. Covered \(f(r.coveredArea,3)) cells². A short edge adds tangential speed × length. Opposite curl can cancel; finite coverage and interpolation cause differences."
            }
            items.append(.text(id: "vision.polygon.result", text: reading, prominent: true))
            return LabPanelSection(id: "lab.loop", items: items)
        }
        if state.loopHasLesson {
            items.append(.choice(id: "lab.loop.preset", label: "Loop preset", titles: LoopPreset.allCases.map(\.title),
                                 selected: loop.preset()?.rawValue, compact: true))
        }
        items += [
            .buttons(id: "lab.loop.move", [
                LabPanelButton(id: "lab.loop.move.left", title: "◀", accessibilityLabel: "Move loop left", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.right", title: "▶", accessibilityLabel: "Move loop right", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.up", title: "▲", accessibilityLabel: "Move loop up", enabled: enabled),
                LabPanelButton(id: "lab.loop.move.down", title: "▼", accessibilityLabel: "Move loop down", enabled: enabled),
                LabPanelButton(id: "lab.loop.smaller", title: "−", accessibilityLabel: "Make loop smaller", enabled: enabled),
                LabPanelButton(id: "lab.loop.larger", title: "+", accessibilityLabel: "Make loop larger", enabled: enabled)
            ]),
            .text(id: "lab.loop.help", text: "While Canvas input is Loop, drag inside the loop to move it, drag its ring to resize it, or click or tap elsewhere to centre it there.", prominent: false)
        ]
        if state.loopHasLesson {
            items += [
                .text(id: "lab.loop.prompt", text: LabToolCopy.loopPrompt, prominent: true),
                .choice(id: "lab.loop.predict", label: "Prediction", titles: LoopPrediction.allCases.map(\.title),
                        selected: loop.prediction?.rawValue, compact: false)
            ]
        }
        if (loop.prediction != nil || !state.loopHasLesson) && state.loopCircleValid {
            items.append(.text(id: "lab.loop.readout", text: LabToolCopy.loopReadout(loop, geometry: state.grid), prominent: false))
            let feedback = state.loopHasLesson ? LabToolCopy.loopFeedback(loop, rotation: state.adjustment?.rotation) : ""
            if !feedback.isEmpty { items.append(.text(id: "lab.loop.feedback", text: feedback, prominent: false)) }
            items.append(.choice(id: "lab.loop.resolution", label: "Measurement resolution", titles: LoopResolution.allCases.map(\.title),
                                 selected: loop.resolution.rawValue, compact: false))
            items.append(.toggle(id: "lab.loop.why", title: "Why?", on: loop.showsWhy, enabled: true))
            if loop.showsWhy { items.append(.text(id: "lab.loop.whyText", text: LabToolCopy.loopWhy, prominent: false)) }
            items.append(.toggle(id: "lab.loop.calculation", title: "Show calculation", on: loop.showsCalculation, enabled: true))
            if loop.showsCalculation {
                items.append(.text(id: "lab.loop.calculationText", text: LabToolCopy.loopCalculation(loop.result.value?.primary), prominent: false))
            }
        } else if !state.loopCircleValid {
            items.append(.text(id: "lab.loop.readout", text: LabToolCopy.loopInvalid, prominent: false))
        }
        items.append(.toggle(id: "lab.loop.contours", title: "Curl contours (locked range)", on: state.science.preset != nil, enabled: true))
        if state.science.preset != nil { items.append(.text(id: "lab.loop.contourLegend", text: LabToolCopy.contourLegend(state.science.preset), prominent: false)) }
        return LabPanelSection(id: "lab.loop", items: items)
    }
}

extension LabPanelModel {
    fileprivate static func projection(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let projection = state.projection
        var items: [LabPanelItem] = [
            .heading(id: "lab.projection.heading", text: ProjectionCopy.heading),
            .text(id: "lab.projection.question", text: ProjectionCopy.question, prominent: false),
            .toggle(id: "lab.projection.show", title: "Show Equation Explorer", on: projection.shows, enabled: true)
        ]
        guard state.showsProjection else { return LabPanelSection(id: "lab.projection", items: items) }
        items += [
            .text(id: "lab.projection.equations", text: ProjectionCopy.equations, prominent: false),
            .buttons(id: "lab.projection.capture", [
                LabPanelButton(id: "lab.projection.capture.arm", title: "Capture next step", enabled: enabled && state.canArmProjection),
                LabPanelButton(id: "lab.projection.capture.clear", title: "Clear capture", enabled: projection.status != .idle)
            ]),
            .text(id: "lab.projection.status", text: ProjectionCopy.status(projection, step: state.stepCount, running: state.shouldAdvance), prominent: false)
        ]
        guard projection.status == .ready, let diagnostics = projection.diagnostics else { return LabPanelSection(id: "lab.projection", items: items) }
        items += [
            .text(id: "lab.projection.prompt", text: ProjectionCopy.prompt, prominent: true),
            .choice(id: "lab.projection.predict", label: "Prediction", titles: ProjectionPrediction.allCases.map(\.title),
                    selected: projection.prediction?.rawValue, compact: false)
        ]
        guard projection.prediction != nil else { return LabPanelSection(id: "lab.projection", items: items) }
        let feedback = ProjectionCopy.feedback(projection)
        items.append(.text(id: "lab.projection.readout", text: ProjectionCopy.summary(diagnostics), prominent: false))
        if !feedback.isEmpty { items.append(.text(id: "lab.projection.feedback", text: feedback, prominent: false)) }
        items.append(.plot(id: "lab.projection.plot", title: "Pressure iterations (logarithmic scale)",
                           xLabels: ProjectionTrace.iterations.map(String.init), series: [
                               LabPlotSeries(name: "Poisson residual RMS", values: diagnostics.residual.map { $0.all.rms }, coordinates: ProjectionTrace.iterations.map(Double.init)),
                               LabPlotSeries(name: "Divergence RMS inside the grid", values: diagnostics.divergenceAfter.map { $0.interior.rms }, dashed: true, coordinates: ProjectionTrace.iterations.map(Double.init))
                           ], summary: ProjectionCopy.plotSummary(diagnostics)))
        items.append(.choice(id: "lab.projection.stage", label: "Stage on the canvas", titles: ["Live field"] + ProjectionStage.allCases.map(\.title),
                             selected: (projection.stage?.rawValue ?? -1) + 1, compact: false))
        if let stage = projection.stage, stage.usesIteration {
            items.append(.choice(id: "lab.projection.iteration", label: "Pressure iterations", titles: ProjectionTrace.iterations.map(String.init),
                                 selected: projection.iterationIndex, compact: true))
        }
        let term = projection.stage?.term(lesson: state.mode.experiment, swirl: state.tuning.swirl) ?? "The canvas shows the live simulation."
        items.append(.text(id: "lab.projection.term", text: term, prominent: false))
        let readout = ProjectionCopy.stageReadout(projection)
        items.append(.text(id: "lab.projection.stageReadout", text: state.shouldAdvance ? ProjectionCopy.canvasNote + "\n" + readout : readout, prominent: false))
        items.append(.text(id: "lab.projection.scale", text: projection.stage == nil ? "The live field uses its usual scale." : ProjectionCopy.scale(projection), prominent: false))
        items.append(.toggle(id: "lab.projection.why", title: "Why?", on: projection.showsWhy, enabled: true))
        if projection.showsWhy { items.append(.text(id: "lab.projection.whyText", text: ProjectionCopy.why + "\n" + ProjectionCopy.boundary, prominent: false)) }
        items.append(.toggle(id: "lab.projection.calculation", title: "Show calculation", on: projection.showsCalculation, enabled: true))
        if projection.showsCalculation { items.append(.text(id: "lab.projection.calculationText", text: ProjectionCopy.calculation, prominent: false)) }
        return LabPanelSection(id: "lab.projection", items: items)
    }
}

extension LabPanelModel {
    static func prescribed(_ lab: PrescribedLab) -> LabPanelSection {
        let f = PhysicalFormat.number
        let titles = ["Rotation","Saddle","Translation","Steady double gyre","Oscillating double gyre"]
        let id = "vision.prescribed."
        if lab.diffusionSteps>0 {
            return LabPanelSection(id:"vision.prescribed",items:[
                .heading(id:id+"heading",text:"Diffusion only · zero velocity"),
                .text(id:id+"clock",text:"\(f(Double(lab.diffusionSteps)/128)) P · \(lab.errorText)",prominent:true),
                .text(id:id+"heat",text:"Will the patch widen without stirring? Each heat step keeps half the centre and takes ⅛ from each neighbour. κ = 1/1024 units²/P, Δt = 1/128 P, zero normal flux. This is separate from interpolation blur.",prominent:false),
                .buttons(id:id+"heatActions",[.init(id:id+"diffuse",title:"Advance ¼ P"),.init(id:id+"reset",title:"Rotation")]),
                .buttons(id:id+"exit",[.init(id:id+"close",title:"Back to Free Play")])
            ])
        }
        let time = "t = \(f(lab.time)) P"+(lab.reversing ? " · return s = \(f(lab.elapsed)) P" : "")
        var items: [LabPanelItem] = [
            .heading(id:id+"heading",text:"Prescribed velocity — no momentum solve"),
            .text(id:id+"clock",text:time,prominent:true),
            .buttons(id:id+"transport",[
                .init(id:id+"run",title:lab.running ? "Pause" : "Run",enabled:!lab.finished),
                .init(id:id+"step",title:"Step",enabled:!lab.running && !lab.finished),
                .init(id:id+"reset",title:"Reset")]),
            .buttons(id:id+"exit",[.init(id:id+"close",title:"Back to Free Play")]),
            .text(id:id+"units",text:"P is one unit of expression time, not seconds or solver steps. No pressure or brush forces. Coordinates increase right and up. Open edges stop parcels.",prominent:false),
            .choice(id:id+"preset",label:"Velocity",titles:titles,selected:PrescribedField.presets.firstIndex(of:lab.field),compact:false),
            .text(id:id+"question",text:lab.field.gyre ?
                "Will the x = 1 stripe stay vertical? Compare steady and oscillating at 20 P on [0,2] × [0,1]. Two 10 P forcing periods; arrows show instantaneous velocity, not a parcel’s path." :
                "Predict where the green parcels will be at 2π P on [−1,1]². Compare rotation (−y,x) with the saddle (x,−y).",prominent:false),
            .choice(id:id+"predict",label:"Prediction",titles:lab.field.gyre ? ["Stays vertical","Bends"] : ["All return","Some move away"],selected:lab.prediction,compact:true),
            .text(id:id+"answer",text:lab.prediction == nil ? "Choose a prediction to see the reasoning." : lab.field.reasoning,prominent:false),
            .choice(id:id+"layer",label:"Field",titles:["Speed","Curl","W","Dye"],selected:lab.layer,compact:true),
            .text(id:id+"legend",text:lab.legend+" · amber positive, blue negative; saturated at limits. Derivatives use 1/128 spacing.",prominent:false),
            .toggle(id:id+"contours",title:"Streamfunction contours",on:lab.contours && lab.field.stream(.zero,0) != nil,enabled:lab.field.stream(.zero,0) != nil),
            .choice(id:id+"observer",label:"Crosshair",titles:["Fixed","Ride parcel"],selected:lab.follow ? 1 : 0,compact:true),
            .text(id:id+"probe",text:lab.reading,prominent:true),
            .toggle(id:id+"instruments",title:"Material grid, three lines and loop",on:lab.instruments,enabled:true),
            .text(id:id+"roots",text:lab.running ? "Pause to locate stationary points." : "Pink · "+lab.rootStatus+" · bilinear estimate, up to 32.",prominent:false),
            .text(id:id+"ride",text:"Does steady velocity mean zero acceleration? Compare the parcel traces. In rotation ∂u/∂t = 0 but (u·∇)u = (−x,−y). Riding pans only the camera; Reduce Motion holds it still.",prominent:false),
            .choice(id:id+"component",label:"Acceleration component",titles:["x","y"],selected:lab.component,compact:true)
        ]
        if lab.instruments {
            items.append(.text(id:id+"integral",text:"\(lab.instrumentText). Violet grid · white path · blue frozen streamline · yellow releases from the fixed seed (forward only). Where will the grid stretch? For incompressible flow W > 0 indicates strain, W < 0 rotation.",prominent:false))
        }
        let samples = lab.samples
        if let last = samples.last {
            let lines = [("Local",\ObserverSample.local),("Convective",\ObserverSample.convective),("Along parcel",\ObserverSample.difference)]
            let series = lines.map { name,key in
                LabPlotSeries(name:name,values:samples.map { $0[keyPath:key][lab.component] },linear:true,coordinates:samples.map(\.time))
            }
            let summary = lines.map { name,key in "\(name) \(f(last[keyPath:key][lab.component]))" }.joined(separator:" · ")
            items.append(.plot(id:id+"trace",title:"Parcel \(lab.component == 0 ? "x" : "y") acceleration · units/P²",xLabels:["0",f(last.time)+" P"],series:series,summary:summary))
        }
        items += [
            .buttons(id:id+"return",[.init(id:id+"reverse",title:"Reverse saved motion",enabled:!lab.running && lab.time>0 && !lab.reversing)]),
            .text(id:id+"error",text:lab.errorText.isEmpty ? "Pause after running. Which returns more closely: markers or dye? Reversal replays every stage. Interpolation blurs the patch; white marks its original edge. L1 = total absolute difference / initial dye." : lab.errorText,prominent:true),
            .toggle(id:id+"half",title:"Half time interval · restart",on:lab.halfStep,enabled:true),
            .toggle(id:id+"fine",title:"Double dye resolution · restart",on:lab.refined,enabled:true),
            .buttons(id:id+"heatActions",[.init(id:id+"diffuse",title:"Start diffusion only · new patch",enabled:!lab.running)]),
            .heading(id:id+"playground",text:"Velocity playground"),
            .text(id:id+"syntax",text:"Apply to [−1,1]². Use x, y, t, π, + − * /, ^0…8, sin, cos, exp. Bounds are checked over the full run; uncertain denominators are refused.",prominent:false),
            .heading(id:id+"horizontal",text:"u(x,y,t) · horizontal"),
            .expression(id:id+"u",label:"u(x,y,t)",value:lab.u),
            .heading(id:id+"vertical",text:"v(x,y,t) · vertical"),
            .expression(id:id+"v",label:"v(x,y,t)",value:lab.v),
            .buttons(id:id+"submit",[.init(id:id+"apply",title:"Apply expressions")]),
            .text(id:id+"message",text:lab.message,prominent:true)
        ]
        return LabPanelSection(id:"vision.prescribed",items:items)
    }
    fileprivate static func physical(_ state: SimulationState) -> LabPanelSection {
        let lab = state.physical
        var items: [LabPanelItem] = [
            .heading(id: "lab.physical.heading", text: PhysicalCopy.heading),
            .text(id: "lab.physical.intro", text: PhysicalCopy.intro, prominent: false),
            .toggle(id: "lab.physical.show", title: PhysicalCopy.open, on: lab.shows, enabled: !state.inactive)
        ]
        if !lab.shows {
            items.append(.buttons(id:"vision.prescribed.entry",[.init(id:"vision.prescribed.open",title:"Prescribed velocity")]))
            if !state.prescribed.message.isEmpty { items.append(.text(id:"vision.prescribed.failure",text:state.prescribed.message,prominent:false)) }
        }
        if let failure = lab.failure { items.append(.text(id: "lab.physical.failure", text: failure, prominent: false)) }
        guard lab.shows else {
            if state.offersSwirl {
                items += comparison(state, enabled: !state.resetting && !state.inactive).items
            }
            items.append(.toggle(id: "lab.physical.legacy", title: PhysicalCopy.legacyHeading, on: lab.showsLegacy, enabled: true))
            if lab.showsLegacy { items.append(.text(id: "lab.physical.legacyText", text: PhysicalCopy.legacy, prominent: false)) }
            return LabPanelSection(id: "lab.physical", items: items)
        }
        let experiment = lab.experiment
        let split = PhysicalExperiment.shear.rawValue
        items += [
            .choice(id: "lab.physical.experiment", label: "Experiment", titles: PhysicalExperiment.allCases.prefix(split).map(\.title),
                    selected: experiment.rawValue < split ? experiment.rawValue : nil, compact: true),
            .choice(id: "lab.physical.more", label: "More experiments", titles: PhysicalExperiment.allCases.dropFirst(split).map(\.title),
                    selected: experiment.rawValue >= split ? experiment.rawValue-split : nil, compact: false),
            .text(id: "lab.physical.question", text: experiment.question, prominent: true),
            .choice(id: "lab.physical.viscosity", label: experiment == .cylinder ? "Reynolds number" : "Viscosity",
                    titles: experiment.viscosities.map(experiment.viscosityTitle), selected: lab.viscosityIndex, compact: true),
            .choice(id: "lab.physical.resolution", label: "Resolution", titles: experiment.resolutions.map(experiment.resolutionTitle),
                    selected: lab.resolutionIndex, compact: true),
            .text(id: "lab.physical.units", text: PhysicalCopy.units(lab), prominent: false),
            .text(id: "lab.physical.scale", text: PhysicalLabSession.scaleDescription(experiment), prominent: false),
            .text(id: "lab.physical.prompt", text: "Predict first, then run:", prominent: true),
            .choice(id: "lab.physical.predict", label: "Prediction", titles: experiment.predictions, selected: lab.prediction, compact: false)
        ]
        let canAdvance = !lab.finished
        items.append(.buttons(id: "lab.physical.controls", [
            lab.running ? LabPanelButton(id: "lab.physical.pause", title: "Pause", accessibilityLabel: "Pause the experiment")
                        : LabPanelButton(id: "lab.physical.run", title: "Run", accessibilityLabel: "Run the experiment", enabled: canAdvance),
            LabPanelButton(id: "lab.physical.step", title: "Step", accessibilityLabel: "Advance one time step", enabled: !lab.running && canAdvance),
            LabPanelButton(id: "lab.physical.restart", title: "Restart", accessibilityLabel: "Restart the experiment from t = 0")
        ]))
        items.append(.text(id: "lab.physical.readout", text: PhysicalCopy.readout(lab), prominent: false))
        if experiment == .taylorGreen {
            items.append(.choice(id: "vision.physical.pair", label: "Compare every 0.1 T",
                                 titles: ["Off", "Resolution", "Viscosity"], selected: lab.pairMode, compact: true))
            if let summary = lab.latest?.comparison {
                items.append(.text(id: "vision.physical.pair.summary", text: summary, prominent: true))
            }
            items.append(.toggle(id:"vision.stream.show",title:"Paused streamfunction ψ",on:lab.wantsStream,enabled:!lab.running && lab.latest != nil))
            items.append(.toggle(id: "vision.spectrum.show", title: "Paused energy spectrum (A)",
                                 on: lab.wantsSpectrum, enabled: !lab.running && lab.latest != nil))
            if lab.wantsSpectrum {
                if let spectrum = lab.spectrum {
                    items.append(.plot(id: "vision.spectrum.plot", title: "Mean fluctuation energy by shell · L²/T²",
                        xLabels: ["0", "\(spectrum.shells.count - 1)"], series: [
                            LabPlotSeries(name: "Shell energy", values: spectrum.shells.map(Optional.some), linear: true)
                        ], summary: spectrum.summary))
                    items.append(.text(id: "vision.spectrum.summary", text: spectrum.summary, prominent: true))
                } else {
                    items.append(.text(id: "vision.spectrum.status", text: lab.spectrumFailed ?
                        "Unavailable: snapshot allocation or energy check failed. Toggle to retry." : "Pending", prominent: false))
                }
            }
            if lab.wantsStream {
                items.append(.text(id:"vision.stream.error",text:(lab.streamMessage ?? "Pending")+" For periodic zero-mean flow, ∇²ψ = −ω. Velocity (ψᵧ, −ψₓ) follows level lines because its dot product with ∇ψ is zero. Step or Run clears the overlay.",prominent:true))
            }
        }
        if let v = lab.latest?.faceViscosity {
            items.append(.text(id: "vision.physical.viscosity",
                               text: "ν∇²u at mid-column: u-face row 0, v-face row 1 = \(ProbeReading.pair(v)) L/T². Periodic wrap or reflected no-slip ghost below u.", prominent: false))
        }
        let feedback = PhysicalCopy.feedback(lab)
        if !feedback.isEmpty { items.append(.text(id: "lab.physical.feedback", text: feedback, prominent: false)) }
        let plot = Self.physicalPlot(lab)
        items.append(.plot(id: "lab.physical.plot", title: PhysicalCopy.plotTitle(experiment), xLabels: plot.xLabels, series: plot.series, summary: plot.summary))
        items.append(.toggle(id: "lab.physical.why", title: "Why?", on: lab.showsWhy, enabled: true))
        if lab.showsWhy { items.append(.text(id: "lab.physical.whyText", text: PhysicalCopy.why(experiment), prominent: false)) }
        items.append(.toggle(id: "lab.physical.calculation", title: "Show calculation", on: lab.showsCalculation, enabled: true))
        if lab.showsCalculation { items.append(.text(id: "lab.physical.calculationText", text: PhysicalCopy.calculation(lab), prominent: false)) }
        items.append(.toggle(id: "lab.physical.legacy", title: PhysicalCopy.legacyHeading, on: lab.showsLegacy, enabled: true))
        if lab.showsLegacy { items.append(.text(id: "lab.physical.legacyText", text: PhysicalCopy.legacy, prominent: false)) }
        return LabPanelSection(id: "lab.physical", items: items)
    }

    /// Measured against exact: the swirl's energy ratio (log axis), the channel's profile and the cylinder's wake signal.
    /// Time histories are sampled at evenly spaced times, so the horizontal axis is uniform in t.
    static func physicalPlot(_ lab: PhysicalLab) -> (xLabels: [String], series: [LabPlotSeries], summary: String) {
        let trace = lab.trace
        let span = "t = \(String(format: "%.2f", trace.last?.time ?? 0)) T"
        switch lab.experiment {
        case .cavity:
            let u = lab.latest?.profile ?? [], v = lab.latest?.verticalVelocity ?? []
            let series = [
                LabPlotSeries(name:"u at x = 0.5",values:u.map { $0 },linear:true),
                LabPlotSeries(name:"v at y = 0.5",values:v.map { $0 },dashed:true,linear:true)
            ]
            let summary = String(format:"Solid u minimum %.4f L/T. Dashed v ranges from %.4f to %.4f L/T.",
                                 u.min() ?? 0,v.min() ?? 0,v.max() ?? 0)
            return (["0 L","1 L"],series,summary)
        case .shear:
            let energy = LabPlotSeries(name:"Eᵥ",values:trace.map { $0.transverse },coordinates:trace.map(\.time))
            return (["0 T",span],[energy],PhysicalCopy.readout(lab))
        case .oseen, .couette:
            let p = lab.latest?.profile ?? []
            let rings = lab.experiment == .oseen
            var curves = [LabPlotSeries(name:rings ? "Mean vθ" : "u",values:p.map { $0 },linear:true)]
            if !rings {
                let line: [Double?] = p.indices.map { (Double($0)+0.5)/Double(p.count) }
                curves.append(LabPlotSeries(name:"Steady u",values:line,dashed:true,linear:true))
            }
            return (rings ? ["r = 0","2 L"] : ["Bottom","Lid"],curves,PhysicalCopy.readout(lab))
        case .taylorGreen:
            let measured = trace.map { $0.energyRatio as Double? }
            let exact = trace.map { exp(-4 * lab.nu * $0.time) as Double? }
            let summary = trace.last.map { "At t = \(String(format: "%.3f", $0.time)) T, measured E/E₀ = \(String(format: "%.4f", $0.energyRatio)), exact \(String(format: "%.4f", exp(-4 * lab.nu * $0.time)))." } ?? "No samples yet."
            return (["t = 0", span], [LabPlotSeries(name: "measured E/E₀", values: measured, coordinates: trace.map(\.time)),
                                      LabPlotSeries(name: "exact e^(−4νt)", values: exact, dashed: true, coordinates: trace.map(\.time))], summary)
        case .channel:
            let profile = lab.latest?.profile ?? []
            let n = profile.count, t = lab.latest?.time ?? 0
            let exact: [Double?] = (0..<n).map { j in PhysicalPresets.channelFromRest(y: (Double(j) + 0.5) / Double(n), t: t, nu: lab.nu) }
            let summary = n == 0 ? "No samples yet." : "At t = \(String(format: "%.3f", t)) T the centre speed is \(String(format: "%.4f", profile[n / 2])) L/T; the exact solution gives \(String(format: "%.4f", exact[n / 2] ?? 0)) L/T."
            return (["bottom wall", "top wall"], [LabPlotSeries(name: "measured u(y)", values: profile.map { $0 }, linear: true),
                                                  LabPlotSeries(name: "exact u(y, t)", values: exact, dashed: true, linear: true)], summary)
        case .cylinder:
            let values = trace.map { $0.probeV as Double? }
            let summary = trace.last.map { "Wake v at (0.5, 0.2) L at \(trace.count) evenly spaced times to t = \(String(format: "%.2f", $0.time)) T; latest \(String(format: "%+.4f", $0.probeV)) L/T, range \(String(format: "%+.3f", trace.map(\.probeV).min() ?? 0)) to \(String(format: "%+.3f", trace.map(\.probeV).max() ?? 0)) L/T." } ?? "No samples yet."
            return (["t = 0", span], [LabPlotSeries(name: "wake v", values: values, linear: true, coordinates: trace.map(\.time))], summary)
        }
    }

    fileprivate static func comparison(_ state: SimulationState, enabled: Bool) -> LabPanelSection {
        let comparison = state.comparison
        var items: [LabPanelItem] = [
            .heading(id: "lab.compare.heading", text: ComparisonCopy.heading),
            .text(id: "lab.compare.question", text: ComparisonCopy.question, prominent: false),
            .toggle(id: "lab.compare.show", title: "Compare A and B", on: comparison.shows, enabled: enabled)
        ]
        if let failure = comparison.failure { items.append(.text(id: "lab.compare.failure", text: failure, prominent: false)) }
        if state.mode == .freePlay {
            items.append(.text(id: "lab.compare.swirl", text: "A: current swirl \(ComparisonCopy.fixed(Double(state.tuning.swirl), 2)). B: zero swirl. Run and drag to stir both. Reset restores the fork. Grid comparisons require physical time.", prominent: false))
            if state.comparing {
                let views: [ComparisonView] = [.a, .b, .difference]
                items.append(.choice(id: "lab.compare.view", label: "Canvas", titles: views.map(\.title),
                                     selected: views.firstIndex(of: comparison.effectiveView), compact: true))
            }
            return LabPanelSection(id: "lab.compare", items: items)
        }
        guard state.comparing, let lesson = state.mode.experiment else { return LabPanelSection(id: "lab.compare", items: items) }
        let offered = ComparisonVariable.offered(for: lesson)
        items += [
            .text(id: "lab.compare.help", text: ComparisonCopy.help, prominent: false),
            .choice(id: "lab.compare.variable", label: "Parameter that differs in B", titles: offered.map(\.title),
                    selected: offered.firstIndex(of: comparison.variable), compact: true),
            .text(id: "lab.compare.setup", text: ComparisonCopy.setup(state.comparisonSetup), prominent: false)
        ]
        let views = comparison.wide ? ComparisonView.allCases : [.a, .b, .difference]
        items += [
            .choice(id: "lab.compare.view", label: "Canvas", titles: views.map(\.title), selected: views.firstIndex(of: comparison.effectiveView), compact: true),
            .text(id: "lab.compare.layout", text: ComparisonCopy.layout(comparison, field: state.field), prominent: false),
            .text(id: "lab.compare.prompt", text: ComparisonCopy.prompt, prominent: true),
            .choice(id: "lab.compare.predict", label: "Prediction", titles: ComparisonPrediction.allCases.map(\.title),
                    selected: comparison.prediction?.rawValue, compact: false)
        ]
        guard comparison.prediction != nil else { return LabPanelSection(id: "lab.compare", items: items) }
        let history = comparison.history
        items.append(.text(id: "lab.compare.readout", text: ComparisonCopy.readout(comparison, step: state.stepCount), prominent: false))
        let feedback = ComparisonCopy.feedback(comparison)
        if !feedback.isEmpty { items.append(.text(id: "lab.compare.feedback", text: feedback, prominent: false)) }
        let atStart = comparison.cursor == 0 || history.count <= 1, atEnd = comparison.cursor == nil
        items.append(.buttons(id: "lab.compare.cursor", [
            LabPanelButton(id: "lab.compare.cursor.back50", title: "◀◀", accessibilityLabel: "History cursor back 50 steps", enabled: !atStart),
            LabPanelButton(id: "lab.compare.cursor.back", title: "◀", accessibilityLabel: "History cursor back one step", enabled: !atStart),
            LabPanelButton(id: "lab.compare.cursor.forward", title: "▶", accessibilityLabel: "History cursor forward one step", enabled: !atEnd),
            LabPanelButton(id: "lab.compare.cursor.forward50", title: "▶▶", accessibilityLabel: "History cursor forward 50 steps", enabled: !atEnd),
            LabPanelButton(id: "lab.compare.cursor.latest", title: "Latest", accessibilityLabel: "History cursor to the latest step", enabled: !atEnd)
        ]))
        items.append(.plot(id: "lab.compare.energyPlot", title: "Kinetic energy by step (logarithmic scale)", xLabels: ["0", "25", "…", "latest"],
                           series: ComparisonCopy.plotSeries(history) { $0.energy },
                           summary: ComparisonCopy.plotSummary(history, name: "Energy") { $0.energy }))
        items.append(.plot(id: "lab.compare.enstrophyPlot", title: "Enstrophy by step (logarithmic scale)", xLabels: ["0", "25", "…", "latest"],
                           series: ComparisonCopy.plotSeries(history) { $0.enstrophy },
                           summary: ComparisonCopy.plotSummary(history, name: "Enstrophy") { $0.enstrophy }))
        items.append(.toggle(id: "lab.compare.why", title: "Why?", on: comparison.showsWhy, enabled: true))
        if comparison.showsWhy { items.append(.text(id: "lab.compare.whyText", text: ComparisonCopy.why(state.comparisonSetup?.variable), prominent: false)) }
        items.append(.toggle(id: "lab.compare.calculation", title: "Show calculation", on: comparison.showsCalculation, enabled: true))
        if comparison.showsCalculation { items.append(.text(id: "lab.compare.calculationText", text: ComparisonCopy.calculation, prominent: false)) }
        return LabPanelSection(id: "lab.compare", items: items)
    }
}

extension ComparisonCopy {
    /// Every 25th step and the latest, so the plot stays legible; the summary lists every 100th.
    static func plotSeries(_ history: [ComparisonSample], _ value: (ComparisonSample) -> SIMD2<Double>) -> [LabPlotSeries] {
        let picked = history.filter { $0.step % 25 == 0 } + (history.last.map { $0.step % 25 == 0 ? [] : [$0] } ?? [])
        let steps = picked.map { Double($0.step) }
        return [LabPlotSeries(name: "A", values: picked.map { value($0).x }, coordinates: steps),
                LabPlotSeries(name: "B", values: picked.map { value($0).y }, dashed: true, coordinates: steps)]
    }
}

extension ExperimentAdjustment {
    var rotation: RotationPair? { if case .rotation(let pair) = self { return pair }; return nil }
}

extension Renderer {
    /// Applies one panel action. Unknown identifiers are ignored.
    func perform(_ action: LabPanelAction) {
        let state = self.state
        let prefix = "vision.prescribed."
        switch action {
        case let .edit(id,value): editExpression(id,value)
        case .toggle(let id, let on):
            if id.hasPrefix(prefix) { prescribedAction(String(id.dropFirst(prefix.count))); return }
            switch id {
            case "vision.operators.show": setMagnifying(on)
            case "vision.history.show": setHistoryShown(on)
            case "lab.grid.show": setGridShown(on)
            case "lab.grid.select": setSelectingCell(on)
            case "lab.grid.why": setShapeWhy(on)
            case "lab.grid.calculation": setShapeCalculation(on)
            case "lab.paths.streamline": setStreamlineShown(on)
            case "lab.paths.trail": setTrailShown(on)
            case "vision.streak.show": setStreakShown(on)
            case "lab.paths.place": setPlacingSeed(on)
            case "lab.paths.why": setPathWhy(on)
            case "lab.paths.calculation": setPathCalculation(on)
            case "lab.loop.show": setLoopShown(on)
            case "vision.polygon.show": setPolygon(on)
            case "lab.loop.why": setLoopWhy(on)
            case "lab.loop.calculation": setLoopCalculation(on)
            case "lab.loop.contours": setContours(on)
            case "vision.fields.show": setScience(on)
            case "vision.ink.show": setInks(on)
            case "vision.fields.preset": changeScience { s,_ in s.preset = nil }
            case "vision.fields.contours": changeScience { s,_ in s.contours = on }
            case "lab.projection.show": setProjectionShown(on)
            case "lab.projection.why": setProjectionWhy(on)
            case "lab.projection.calculation": setProjectionCalculation(on)
            case "lab.compare.show": setComparisonShown(on)
            case "lab.compare.why": setComparisonWhy(on)
            case "lab.compare.calculation": setComparisonCalculation(on)
            case "lab.physical.show": setPhysicalShown(on)
            case "vision.stream.show": setStreamShown(on)
            case "vision.spectrum.show": setSpectrumShown(on)
            case "lab.physical.why": setPhysicalWhy(on)
            case "lab.physical.calculation": setPhysicalCalculation(on)
            case "lab.physical.legacy": setPhysicalLegacy(on)
            default: break
            }
        case .choose(let id, let index):
            if id.hasPrefix(prefix) { prescribedAction(String(id.dropFirst(prefix.count)),index:index); return }
            switch id {
            case "vision.operators.glyph": selectGlyph(index)
            case "vision.history.metric": if let metric = HistoryMetric(rawValue: index) { chooseHistory(metric) }
            case "vision.fields.quantity":
                if let field = DisplayField(rawValue:index) { selectField(field) }
                else { changeScience { s,_ in s.anatomy = true } }
            case "vision.ink.channel": selectInk(index)
            case "vision.playback.rate": setPlayback([1,2,4][index])
            case "vision.ink.exposure": setExposure([0.5,1,2][index])
            case "vision.ink.bloom": setBloom([0,2,4][index])
            case "vision.ink.view": viewInk(index)
            case "vision.fields.range":
                changeScience { s,i in
                    if index != 0 && s.scales[i].mode == 0 {
                        guard let peak = s.peak else { return }
                        s.scales[i].extent = peak > 0 ? peak : 1
                    }
                    s.scales[i].mode = index
                }
            case "vision.fields.levels":
                changeScience { s,i in
                    if index == 3 {
                        let range = s.scales[i].fixed > 0 ? s.scales[i].fixed : (s.peak ?? 1)
                        s.scales[i].spacing = max(1e-12,range/8)
                    } else { s.scales[i].count = (index+1)*4; s.scales[i].spacing = 0 }
                }
            case "vision.operators.term": selectOperatorTerm(index)
            case "vision.operators.predict": predictOperator(index)
            case "lab.style.choice": if let value = DisplayStyle(rawValue: index) { setDisplayStyle(value) }
            case "lab.grid.predict": if let value = ShapePrediction(rawValue: index) { predictShape(value) }
            case "lab.paths.predict": if let value = PathPrediction(rawValue: index) { predictPath(value) }
            case "lab.loop.predict": if let value = LoopPrediction(rawValue: index) { predictLoop(value) }
            case "vision.learn.predict": if let value = ProbePrediction(rawValue: index) { predictLearn(value) }
            case "vision.input.owner":
                let owners = state.availableInputOwners
                if owners.indices.contains(index) { setInputOwner(owners[index]) }
            case "lab.loop.preset": if let value = LoopPreset(rawValue: index) { applyLoopPreset(value) }
            case "lab.loop.resolution": if let value = LoopResolution(rawValue: index) { setLoopResolution(value) }
            case "lab.projection.predict": if let value = ProjectionPrediction(rawValue: index) { predictProjection(value) }
            case "lab.projection.stage": selectProjectionStage(index == 0 ? nil : ProjectionStage(rawValue: index - 1))
            case "lab.projection.iteration": selectProjectionIteration(index)
            case "lab.compare.variable":
                if let lesson = state.mode.experiment, ComparisonVariable.offered(for: lesson).indices.contains(index) {
                    setComparisonVariable(ComparisonVariable.offered(for: lesson)[index])
                }
            case "lab.compare.view":
                let views: [ComparisonView] = state.comparison.wide ? ComparisonView.allCases : [.a, .b, .difference]
                if views.indices.contains(index) { setComparisonView(views[index]) }
            case "lab.compare.predict": if let value = ComparisonPrediction(rawValue: index) { predictComparison(value) }
            case "lab.physical.experiment": if let value = PhysicalExperiment(rawValue: index) { choosePhysicalExperiment(value) }
            case "lab.physical.more":
                if let value = PhysicalExperiment(rawValue: PhysicalExperiment.shear.rawValue+index) { choosePhysicalExperiment(value) }
            case "lab.physical.viscosity": choosePhysicalViscosity(index)
            case "lab.physical.resolution": choosePhysicalResolution(index)
            case "vision.physical.pair": choosePhysicalPair(index)
            case "lab.physical.predict": predictPhysical(index)
            default: break
            }
        case .press(let id):
            if id.hasPrefix(prefix) { prescribedAction(String(id.dropFirst(prefix.count))); return }
            if id.hasPrefix("vision.polygon.") {
                let action = String(id.dropFirst("vision.polygon.".count))
                switch action {
                case "rectangle": editPolygon(.rectangle)
                case "clear": editPolygon(.clear)
                case "undo": editPolygon(.undo)
                case "close": editPolygon(.close)
                case "next": editPolygon(.next)
                case "shrink": editPolygon(.scale(0.9))
                case "grow": editPolygon(.scale(1.1))
                default:
                    let directions: [String: SIMD2<Float>] = ["Left": SIMD2(-1,0), "Right": SIMD2(1,0), "Up": SIMD2(0,-1), "Down": SIMD2(0,1)]
                    if let key = directions.keys.first(where: { action.hasSuffix($0) }), let delta = directions[key] {
                        editPolygon(action.hasPrefix("move") ? .move(delta) : .nudge(delta))
                    }
                }
                return
            }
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
            case "vision.input.brush": setInputOwner(.brush)
            case "vision.history.previous": moveHistory(-1)
            case "vision.ink.ribbons": setInks(true,ribbons:true)
            case "vision.ink.clear": setInks(true)
            case "vision.fields.halve","vision.fields.double","vision.fields.finer","vision.fields.coarser":
                changeScience { s,i in
                    let factor: Float = id.hasSuffix("halve") || id.hasSuffix("finer") ? 0.5 : 2
                    if id.hasSuffix("er") {
                        s.scales[i].spacing = min(1e12,max(1e-12,s.scales[i].spacing*factor))
                    } else {
                        let range = s.scales[i].fixed > 0 ? s.scales[i].fixed : (s.peak ?? 1)
                        s.scales[i].extent = min(1e12,max(1e-12,(range > 0 ? range : 1)*factor))
                        s.scales[i].mode = 2
                    }
                }
            case "vision.history.next": moveHistory(1)
            case "vision.history.latest": moveHistory(nil)
            case "vision.history.baseline": markDyeBaseline()
            case "vision.grid.release": releaseGrid()
            case "lab.projection.capture.arm": armProjectionCapture()
            case "lab.projection.capture.clear": clearProjectionCapture()
            case "lab.compare.cursor.back50": moveComparisonCursor(by: -50)
            case "lab.compare.cursor.back": moveComparisonCursor(by: -1)
            case "lab.compare.cursor.forward": moveComparisonCursor(by: 1)
            case "lab.compare.cursor.forward50": moveComparisonCursor(by: 50)
            case "lab.compare.cursor.latest": showLatestComparisonSample()
            case "lab.physical.run": setPhysicalRunning(true)
            case "lab.physical.pause": setPhysicalRunning(false)
            case "lab.physical.step": stepPhysical()
            case "lab.physical.restart": restartPhysical()
            default: break
            }
        }
    }
}

/// Geometry and drawing for `.plot` items. Use measured coordinates when supplied, otherwise sample indices. The vertical
/// axis is log10 over whole decades that cover every finite positive value (nonpositive samples are gaps),
/// or, when any series is `linear`, linear over the finite values and zero, with gridlines at quarters.
struct LabPlotLayout: Equatable {
    let lowerDecade: Int
    let upperDecade: Int
    /// Linear range (nil for a logarithmic plot).
    let linearRange: ClosedRange<Double>?
    /// Per series, points in [0, 1]² with y up; nil for a missing value.
    let lines: [[SIMD2<Double>?]]
    let cursorX: Double?

    init(series: [LabPlotSeries]) {
        let xs = series.flatMap { $0.coordinates ?? [] }.filter(\.isFinite)
        let start = xs.min() ?? 0, span = max((xs.max() ?? 1)-start,1e-12)
        func x(_ line: LabPlotSeries, _ i: Int, _ count: Int) -> Double {
            guard let positions = line.coordinates, positions.indices.contains(i) else { return Double(i)/Double(count) }
            return (positions[i]-start)/span
        }
        cursorX = series.first?.cursor.map { ($0-start)/span }
        let finite = series.flatMap { $0.values.compactMap { $0 } }.filter(\.isFinite)
        if series.contains(where: \.linear) {
            var low = min(0, finite.min() ?? 0), high = max(0, finite.max() ?? 1)
            if high - low < 1e-12 { high = low + 1 }
            let margin = 0.05 * (high - low)
            if low < 0 { low -= margin }
            high += margin
            linearRange = low...high; lowerDecade = 0; upperDecade = 4
            lines = series.map { line in
                let count = max(1, line.values.count - 1)
                return line.values.enumerated().map { index, value in
                    guard let value, value.isFinite else { return nil }
                    return SIMD2(x(line,index,count), (value - low) / (high - low))
                }
            }
            return
        }
        linearRange = nil
        let positive = finite.filter { $0 > 0 }
        let low = Int((log10(positive.min() ?? 1e-6)).rounded(.down)), high = max(low + 1, Int((log10(positive.max() ?? 1)).rounded(.up)))
        lowerDecade = low; upperDecade = high
        lines = series.map { line in
            let count = max(1, line.values.count - 1)
            return line.values.enumerated().map { index, value in
                guard let value, value.isFinite else { return nil }
                guard value > 0 else { return nil }
                let y = (log10(value) - Double(low)) / Double(high - low)
                return SIMD2(x(line,index,count), min(1, max(0, y)))
            }
        }
    }
    var range: String {
        if let linearRange { return "\(PhysicalFormat.number(linearRange.lowerBound)) to \(PhysicalFormat.number(linearRange.upperBound)), linear" }
        return "10^\(lowerDecade) to 10^\(upperDecade)"
    }

    /// Draws axes, one gridline per decade, and each series (solid or dashed) with point markers.
    func draw(in context: CGContext, rect: CGRect, series: [LabPlotSeries], colors: [CGColor], axis: CGColor, flipped: Bool) {
        let inset = rect.insetBy(dx: 6, dy: 6)
        func point(_ p: SIMD2<Double>) -> CGPoint {
            let y = flipped ? inset.maxY - CGFloat(p.y) * inset.height : inset.minY + CGFloat(p.y) * inset.height
            return CGPoint(x: inset.minX + CGFloat(p.x) * inset.width, y: y)
        }
        context.saveGState()
        context.setStrokeColor(axis); context.setLineWidth(0.5)
        if let cursorX {
            context.move(to: point(SIMD2(cursorX,0))); context.addLine(to: point(SIMD2(cursorX,1)))
        }
        for decade in lowerDecade...upperDecade {
            let y = Double(decade - lowerDecade) / Double(max(1, upperDecade - lowerDecade))
            context.move(to: point(SIMD2(0, y))); context.addLine(to: point(SIMD2(1, y)))
        }
        context.strokePath()
        if let linearRange, linearRange.lowerBound < 0 {
            // The zero line of a signed plot, drawn heavier.
            let zero = -linearRange.lowerBound / (linearRange.upperBound - linearRange.lowerBound)
            context.setLineWidth(1.2)
            context.move(to: point(SIMD2(0, zero))); context.addLine(to: point(SIMD2(1, zero)))
            context.strokePath()
        }
        for (index, line) in lines.enumerated() {
            let color = colors[index % max(1, colors.count)]
            context.setStrokeColor(color); context.setFillColor(color); context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: index < series.count && series[index].dashed ? [5, 3] : [])
            var started = false
            for value in line {
                guard let value else { started = false; continue }
                if started { context.addLine(to: point(value)) } else { context.move(to: point(value)); started = true }
            }
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            // Long series (time histories) are drawn as lines only.
            for value in line.compactMap({ $0 }) where line.count <= 40 {
                let c = point(value)
                context.fillEllipse(in: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
            }
        }
        context.restoreGState()
    }
}

/// V1.4 Learn copy for Free Play.
enum LearnCopy {
    static let question = "Where does a vortex spin fastest: at its core or at its rim?"
    static let setup = "Start: in Explore, stir one small circle with the brush, then pause. One change: turn on Inspect, pin a cell at the vortex core (A), then choose a cell at its rim (B). Both readings come from the same step."
    static let choices = ["At the core", "At the rim"]
    static let progress = "Pause, turn on Inspect, click the core and Pin it (A), then click a rim cell (B). The answer appears when A and B come from the same step."
    static let why = "Why: speed measures how fast fluid passes a point; spin depends on how the velocity changes across it. The probe computes ω = ∂v/∂x − ∂u/∂y ≈ (v_right − v_left)/2 − (u_top − u_bottom)/2 with one-cell spacing; a tiny paddle wheel turns at ω/2. Units: ω per step, velocity in cells per step. Limitation: the differences span one cell on each side, so features smaller than a few cells are smoothed, and cells on the edge have no reading."
    static func answer(a: ProbeReading, b: ProbeReading, curlA: Float, curlB: Float, prediction: ProbePrediction) -> String {
        let fixed = { (v: Float) in LabToolCopy.fixed(Double(v), 3) }
        let observed: ProbePrediction = abs(curlA) >= abs(curlB) ? .core : .rim
        let verdict = observed == prediction ? "as you predicted." : "not where you predicted; compare the two readings."
        return "Step \(a.id.step): A cell (\(a.cell.x), \(a.cell.y)) |ω| = \(fixed(abs(curlA))) per step, speed \(fixed(a.speed)) cells/step; " +
            "B cell (\(b.cell.x), \(b.cell.y)) |ω| = \(fixed(abs(curlB))) per step, speed \(fixed(b.speed)) cells/step. " +
            "Spin is greater at \(observed == .core ? "A (your core cell)" : "B (your rim cell)") — \(verdict)"
    }
}
