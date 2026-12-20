import Cocoa

private final class OperatorView: NSView {
    var diagram: OperatorDiagram? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        if let c = NSGraphicsContext.current?.cgContext { diagram?.draw(c, in: bounds) }
    }
}

/// Renders the shared `LabPanelModel` with AppKit controls. Controls are reused while the panel's structure is
/// unchanged, so focus and VoiceOver position survive readout updates.
final class LabPanelView: NSStackView, NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let id = field.identifier else { return }
        perform?(.edit(id.rawValue,field.stringValue))
    }
    var perform: ((LabPanelAction) -> Void)?
    private var structure: [String] = []
    private var itemViews: [String: NSView] = [:]
    private var actions: [ObjectIdentifier: LabPanelAction] = [:]
    private var choices: [ObjectIdentifier: String] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .vertical; alignment = .leading; spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityIdentifier("lab.tools")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Returns true when the arranged views changed and the HUD should re-measure.
    @discardableResult func apply(_ model: LabPanelModel) -> Bool {
        let rebuilt = model.structure != structure
        if rebuilt { rebuild(model) }
        for section in model.sections { for item in section.items { update(item) } }
        isHidden = model.sections.isEmpty
        return rebuilt
    }

    private func rebuild(_ model: LabPanelModel) {
        for view in arrangedSubviews { removeArrangedSubview(view); view.removeFromSuperview() }
        itemViews = [:]; actions = [:]; choices = [:]
        structure = model.structure
        for section in model.sections {
            let group = NSStackView(); group.orientation = .vertical; group.alignment = .leading; group.spacing = 6
            group.setAccessibilityIdentifier(section.id)
            group.translatesAutoresizingMaskIntoConstraints = false
            addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            for item in section.items {
                let view = make(item)
                group.addArrangedSubview(view)
                if view is NSTextField || view is NSStackView || view is NSSegmentedControl || view is LabPlotView || view is OperatorView {
                    view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
                }
                itemViews[item.id] = view
            }
        }
    }

    private func make(_ item: LabPanelItem) -> NSView {
        switch item {
        case .expression(let id,let label,let value):
            let field = NSTextField(string:value)
            field.delegate = self; field.identifier = .init(id)
            field.setAccessibilityIdentifier(id); field.setAccessibilityLabel(label)
            field.placeholderString = label
            return field
        case .diagram:
            let view = OperatorView()
            view.setAccessibilityIdentifier(item.id)
            view.heightAnchor.constraint(equalToConstant: 150).isActive = true
            return view
        case .heading(let id, _):
            let field = NSTextField(labelWithString: "")
            field.font = .boldSystemFont(ofSize: NSFont.systemFontSize); field.setAccessibilityIdentifier(id)
            return field
        case .text(let id, _, let prominent):
            let field = NSTextField(wrappingLabelWithString: "")
            if prominent { field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium) }
            field.setAccessibilityIdentifier(id)
            return field
        case .toggle(let id, let title, _, _):
            let box = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggled(_:)))
            box.setAccessibilityIdentifier(id)
            actions[ObjectIdentifier(box)] = .toggle(id, false)
            return box
        case .choice(let id, let label, let titles, _, let compact):
            if compact {
                let control = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: self, action: #selector(segmented(_:)))
                control.setAccessibilityIdentifier(id); control.setAccessibilityLabel(label)
                choices[ObjectIdentifier(control)] = id
                return control
            }
            let column = NSStackView(); column.orientation = .vertical; column.alignment = .leading; column.spacing = 4
            column.setAccessibilityIdentifier(id)
            for (index, title) in titles.enumerated() {
                let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
                button.bezelStyle = .rounded; button.setAccessibilityIdentifier("\(id).\(index)")
                actions[ObjectIdentifier(button)] = .choose(id, index)
                column.addArrangedSubview(button)
            }
            return column
        case .buttons(let id, let buttons):
            let row = NSStackView(); row.orientation = .horizontal; row.spacing = 6
            row.setAccessibilityIdentifier(id)
            for spec in buttons {
                let button = NSButton(title: spec.title, target: self, action: #selector(pressed(_:)))
                button.bezelStyle = .rounded; button.setAccessibilityIdentifier(spec.id)
                if let label = spec.accessibilityLabel { button.setAccessibilityLabel(label); button.toolTip = label }
                actions[ObjectIdentifier(button)] = .press(spec.id)
                row.addArrangedSubview(button)
            }
            return row
        case .plot(let id, _, _, _, _):
            let plot = LabPlotView(); plot.setAccessibilityIdentifier(id)
            return plot
        }
    }

    private func update(_ item: LabPanelItem) {
        guard let view = itemViews[item.id] else { return }
        switch item {
        case .expression(_,_,let value):
            if let field = view as? NSTextField, field.stringValue != value { field.stringValue = value }
        case .diagram(let diagram): (view as? OperatorView)?.diagram = diagram
        case .heading(_, let text):
            (view as? NSTextField)?.stringValue = text
        case .text(_, let text, _):
            guard let field = view as? NSTextField, field.stringValue != text else { return }
            field.stringValue = text; field.setAccessibilityLabel(text)
        case .toggle(_, _, let on, let enabled):
            guard let box = view as? NSButton else { return }
            box.state = on ? .on : .off; box.isEnabled = enabled
        case .choice(_, _, let titles, let selected, let compact):
            if compact, let control = view as? NSSegmentedControl {
                control.selectedSegment = selected ?? -1
            } else if let column = view as? NSStackView {
                for (index, child) in column.arrangedSubviews.enumerated() {
                    guard let button = child as? NSButton, index < titles.count else { continue }
                    button.title = (index == selected ? "✓ " : "") + titles[index]
                    button.setAccessibilityValue(index == selected ? "selected" : nil)
                }
            }
        case .buttons(_, let specs):
            guard let row = view as? NSStackView else { return }
            for (child, spec) in zip(row.arrangedSubviews, specs) {
                guard let button = child as? NSButton else { continue }
                button.isEnabled = spec.enabled
                if button.title != spec.title { button.title = spec.title }
            }
        case .plot(_, let title, let xLabels, let series, let summary):
            (view as? LabPlotView)?.show(title: title, xLabels: xLabels, series: series, summary: summary)
        }
    }

    @objc private func toggled(_ sender: NSButton) {
        guard case .toggle(let id, _)? = actions[ObjectIdentifier(sender)] else { return }
        perform?(.toggle(id, sender.state == .on))
    }
    @objc private func pressed(_ sender: NSButton) {
        guard let action = actions[ObjectIdentifier(sender)] else { return }
        perform?(action)
    }
    @objc private func segmented(_ sender: NSSegmentedControl) {
        guard let id = choices[ObjectIdentifier(sender)], sender.selectedSegment >= 0 else { return }
        perform?(.choose(id, sender.selectedSegment))
    }
}

/// A `.plot` item: title, drawing and legend, read by VoiceOver as one element with the full text alternative.
final class LabPlotView: NSStackView {
    private let title = NSTextField(labelWithString: "")
    private let canvas = PlotCanvas()
    private let legend = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 4
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        legend.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for view in [title, canvas, legend] as [NSView] { addArrangedSubview(view); view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
        canvas.heightAnchor.constraint(equalToConstant: 110).isActive = true
        setAccessibilityElement(true); setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title text: String, xLabels: [String], series: [LabPlotSeries], summary: String) {
        let layout = LabPlotLayout(series: series)
        title.stringValue = text
        let styles = series.map { "\($0.dashed ? "dashed" : "solid") \($0.name)" }.joined(separator: ", ")
        legend.stringValue = "\(styles). Horizontal: \(xLabels.joined(separator: ", ")); vertical range \(layout.range)."
        canvas.series = series; canvas.layout = layout; canvas.needsDisplay = true
        setAccessibilityLabel(text); setAccessibilityValue(summary)
    }

    private final class PlotCanvas: NSView {
        var series: [LabPlotSeries] = []
        var layout: LabPlotLayout?
        override func draw(_ dirtyRect: NSRect) {
            guard let layout, let context = NSGraphicsContext.current?.cgContext else { return }
            NSColor.textBackgroundColor.withAlphaComponent(0.5).setFill(); bounds.fill()
            layout.draw(in: context, rect: bounds, series: series, colors: [NSColor.systemBlue.cgColor, NSColor.systemOrange.cgColor],
                        axis: NSColor.secondaryLabelColor.cgColor, flipped: isFlipped)
        }
    }
}
